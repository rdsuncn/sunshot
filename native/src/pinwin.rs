//! Always-on-top floating screenshot windows (Win32 layered windows).
//!
//! All creation / mutation is executed on the tray thread's message loop,
//! because a window's messages are delivered to the thread that created it.

use std::collections::{HashMap, VecDeque};
use std::ffi::c_void;
use std::sync::atomic::{AtomicBool, AtomicI32, Ordering};
use std::sync::{Mutex, Once, OnceLock};

use windows_sys::Win32::Foundation::{POINT, RECT, SIZE};
use windows_sys::Win32::Graphics::Gdi::{
    CreateCompatibleDC, CreateDIBSection, DeleteDC, DeleteObject, GetDC, ReleaseDC,
    SelectObject, AC_SRC_ALPHA, AC_SRC_OVER, BI_RGB, BITMAPINFO, BITMAPINFOHEADER,
    BLENDFUNCTION, DIB_RGB_COLORS,
};
use windows_sys::Win32::System::LibraryLoader::GetModuleHandleW;
use windows_sys::Win32::UI::Input::KeyboardAndMouse::{ReleaseCapture, SetCapture, VK_ESCAPE};
use windows_sys::Win32::UI::WindowsAndMessaging::{
    AppendMenuW, BringWindowToTop, CreatePopupMenu, CreateWindowExW, DefWindowProcW, DestroyMenu,
    DestroyWindow, GetCursorPos, GetForegroundWindow, GetSystemMetrics, GetWindowLongPtrW,
    GetWindowRect, LoadCursorW, PostMessageW, RegisterClassExW, SetForegroundWindow,
    SetWindowLongPtrW, SetWindowPos, ShowWindow, TrackPopupMenu, UpdateLayeredWindow,
    CS_HREDRAW, CS_VREDRAW, GWL_EXSTYLE, GWLP_USERDATA, HTCLIENT,
    IDC_ARROW, MF_SEPARATOR, MF_STRING, SM_CXVIRTUALSCREEN, SM_CYVIRTUALSCREEN,
    SM_XVIRTUALSCREEN, SM_YVIRTUALSCREEN, SW_HIDE, SW_SHOWNOACTIVATE, SWP_NOACTIVATE,
    SWP_NOMOVE, SWP_NOSIZE, SWP_NOZORDER, TPM_NONOTIFY, TPM_RETURNCMD, TPM_RIGHTBUTTON,
    ULW_ALPHA, WM_CAPTURECHANGED, WM_COMMAND, WM_DESTROY, WM_KEYDOWN, WM_LBUTTONDBLCLK,
    WM_LBUTTONDOWN, WM_LBUTTONUP, WM_MOUSEMOVE, WM_MOUSEWHEEL, WM_NCHITTEST, WM_NULL,
    WM_RBUTTONUP, WM_WINDOWPOSCHANGED, WNDCLASSEXW, WINDOWPOS, WS_EX_LAYERED,
    WS_EX_TOOLWINDOW, WS_EX_TOPMOST, WS_POPUP,
};

use crate::util::wide;
use crate::{clipboard, push_event};

const HWND_TOPMOST: isize = -1;
const HWND_NOTOPMOST: isize = -2;
const MK_LBUTTON: usize = 0x0001;

/// Pinned images must not be visible while the desktop is being frozen,
/// otherwise they get baked into the next screenshot.
static CAPTURE_HIDDEN: AtomicBool = AtomicBool::new(false);

/// A Win32 popup menu is a *separate* topmost window stacked above its owner.
/// While it is open, both the 100 ms watchdog and the event-driven
/// WM_WINDOWPOSCHANGED self-healing must stay quiet: SetWindowPos(HWND_TOPMOST)
/// would re-insert the opaque pinned image above the menu, so the menu appears
/// never to open (or vanishes instantly). This was the root cause of the
/// "right-click menu doesn't pop up" bug.
static MENU_OPEN: AtomicBool = AtomicBool::new(false);

#[allow(dead_code)]
pub(crate) enum PinCommand {
    Create {
        id: i32,
        rgba: Vec<u8>,
        w: i32,
        h: i32,
        x: i32,
        y: i32,
        /// Physical->logical DPI factor advertised on clipboard copies.
        content_scale: f64,
    },
    Close(i32),
    CloseAll,
    Copy(i32),
    ToggleTop(i32),
    Zoom(i32, f64),
    SetVisible(bool),
}

static COMMANDS: OnceLock<Mutex<VecDeque<PinCommand>>> = OnceLock::new();
static PINS: OnceLock<Mutex<HashMap<i32, PinWindow>>> = OnceLock::new();
static NEXT_ID: AtomicI32 = AtomicI32::new(1);

fn commands() -> &'static Mutex<VecDeque<PinCommand>> {
    COMMANDS.get_or_init(|| Mutex::new(VecDeque::new()))
}

fn pins() -> &'static Mutex<HashMap<i32, PinWindow>> {
    PINS.get_or_init(|| Mutex::new(HashMap::new()))
}

struct PinWindow {
    hwnd: isize,
    /// Original, unscaled straight RGBA (physical pixels, full detail).
    rgba: Vec<u8>,
    w: i32,
    h: i32,
    scale: f64,
    /// Physical->logical DPI factor written into clipboard DIB headers so
    /// DPI-aware paste targets keep the size the user selected. In the
    /// optional "screen size" mode copies are downsampled by this amount.
    content_scale: f64,
    topmost: bool,
    /// Currently displayed (possibly resampled) straight RGBA.
    shown: Vec<u8>,
    sw: i32,
    sh: i32,
}

#[derive(Clone, Copy)]
struct DragState {
    hwnd: isize,
    dx: i32,
    dy: i32,
}

/// A Mutex (rather than `static mut`) keeps drag state free of data races and
/// avoids creating shared references to mutable statics.
static DRAG: Mutex<Option<DragState>> = Mutex::new(None);
static CLASS_ONCE: Once = Once::new();

fn enqueue(cmd: PinCommand) {
    if let Ok(mut q) = commands().lock() {
        q.push_back(cmd);
    }
}

pub fn request_create(
    rgba: Vec<u8>,
    w: i32,
    h: i32,
    x: i32,
    y: i32,
    content_scale: f64,
) -> i32 {
    let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
    enqueue(PinCommand::Create {
        id,
        rgba,
        w,
        h,
        x,
        y,
        content_scale,
    });
    id
}

pub fn request_close_all() {
    enqueue(PinCommand::CloseAll);
}

pub fn request_close(id: i32) {
    enqueue(PinCommand::Close(id));
}

/// Hides / restores every pinned image (used around screen capture).
pub fn request_visible(visible: bool) {
    enqueue(PinCommand::SetVisible(visible));
}

/// Called from the tray thread's timer; executes queued operations there.
pub(crate) fn drain_commands() {
    loop {
        let cmd = commands().lock().ok().and_then(|mut q| q.pop_front());
        match cmd {
            None => break,
            Some(PinCommand::Create {
                id,
                rgba,
                w,
                h,
                x,
                y,
                content_scale,
            }) => unsafe { create_window(id, rgba, w, h, x, y, content_scale) },
            Some(PinCommand::Close(id)) => close_one(id),
            Some(PinCommand::CloseAll) => {
                let ids: Vec<i32> = pins().lock().unwrap().keys().copied().collect();
                for id in ids {
                    close_one(id);
                }
            }
            Some(PinCommand::Copy(id)) => copy_one(id),
            Some(PinCommand::ToggleTop(id)) => toggle_top(id),
            Some(PinCommand::Zoom(id, factor)) => apply_zoom(id, factor),
            Some(PinCommand::SetVisible(visible)) => unsafe { set_visible(visible) },
        }
    }
}

/// Re-asserts the WS_EX_TOPMOST band without moving or activating the window.
/// Both halves matter: the style bit keeps the window in the topmost group,
/// SetWindowPos(HWND_TOPMOST) moves it to the *top of that group* (other
/// always-on-top windows would otherwise sit above the pinned image).
unsafe fn assert_topmost(hwnd: isize) {
    // Always write the style bit back. SetWindowPos(HWND_TOPMOST) alone does
    // move the window to the top of the topmost band, but a hidden launcher
    // that still owns WS_EX_TOPMOST can be re-inserted by Windows above the
    // image on the next Z-order reshuffle. Keeping the bit authoritative makes
    // the following SetWindowPos effective even after such a reshuffle.
    let ex = GetWindowLongPtrW(hwnd, GWL_EXSTYLE) as u32;
    if ex & WS_EX_TOPMOST == 0 {
        SetWindowLongPtrW(hwnd, GWL_EXSTYLE, (ex | WS_EX_TOPMOST) as isize);
    }
    SetWindowPos(
        hwnd,
        HWND_TOPMOST,
        0,
        0,
        0,
        0,
        SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE,
    );
}

/// Synchronously re-asserts the topmost band for every pinned image. Unlike
/// the queued PinCommands this does not wait for the 50ms tray timer, so Dart
/// can call it immediately after hiding the overlay / launcher (the moment
/// Windows reshuffles the Z order because the foreground window changed).
pub fn raise_all() {
    let windows: Vec<isize> = pins()
        .lock()
        .unwrap()
        .values()
        .filter(|p| p.topmost)
        .map(|p| p.hwnd)
        .collect();
    unsafe {
        for hwnd in windows {
            assert_topmost(hwnd);
        }
    }
}

unsafe fn set_visible(visible: bool) {
    CAPTURE_HIDDEN.store(!visible, Ordering::Relaxed);
    let windows: Vec<(isize, bool)> = pins()
        .lock()
        .unwrap()
        .values()
        .map(|p| (p.hwnd, p.topmost))
        .collect();
    for (hwnd, _) in &windows {
        if visible {
            ShowWindow(*hwnd, SW_SHOWNOACTIVATE);
        } else {
            ShowWindow(*hwnd, SW_HIDE);
        }
    }
    if visible {
        for (hwnd, topmost) in windows {
            if topmost {
                assert_topmost(hwnd);
            } else {
                // A window the user explicitly un-pinned must not be dragged
                // back into the topmost band just because ShowWindow reinserted
                // it into the Z order.
                SetWindowPos(
                    hwnd,
                    HWND_NOTOPMOST,
                    0,
                    0,
                    0,
                    0,
                    SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE,
                );
            }
        }
    }
}

unsafe fn register_class() {
    CLASS_ONCE.call_once(|| {
        let name = wide("SunshotPinWindow");
        let class = WNDCLASSEXW {
            cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
            style: CS_HREDRAW | CS_VREDRAW,
            lpfnWndProc: Some(pin_proc),
            cbClsExtra: 0,
            cbWndExtra: 0,
            hInstance: GetModuleHandleW(std::ptr::null()),
            hIcon: 0,
            hCursor: LoadCursorW(0, IDC_ARROW),
            hbrBackground: 0,
            lpszMenuName: std::ptr::null(),
            lpszClassName: name.as_ptr(),
            hIconSm: 0,
        };
        RegisterClassExW(&class);
        // The class name is stored by Windows; keep `name` alive long enough.
        std::mem::forget(name);
    });
}

fn resample(src: &[u8], sw: i32, sh: i32, dw: i32, dh: i32) -> Vec<u8> {
    let mut out = vec![0u8; (dw as usize) * (dh as usize) * 4];
    for y in 0..dh {
        let sy = ((y as i64 * sh as i64) / dh as i64).clamp(0, sh as i64 - 1) as i32;
        for x in 0..dw {
            let sx = ((x as i64 * sw as i64) / dw as i64).clamp(0, sw as i64 - 1) as i32;
            let s = ((sy as usize) * sw as usize + sx as usize) * 4;
            let d = ((y as usize) * dw as usize + x as usize) * 4;
            out[d..d + 4].copy_from_slice(&src[s..s + 4]);
        }
    }
    out
}

/// Box-filter downsample used only by the optional "screen size" clipboard
/// mode (see `clipboard::full_resolution`). Averaging the source block instead
/// of nearest-neighbour picking keeps text and thin lines readable at half
/// size. The default mode never calls this: it keeps every physical pixel.
fn downsample(src: &[u8], sw: i32, sh: i32, dw: i32, dh: i32) -> Vec<u8> {
    let mut out = vec![0u8; (dw as usize) * (dh as usize) * 4];
    for y in 0..dh {
        let y0 = (y as i64 * sh as i64 / dh as i64) as i32;
        let y1 = (((y + 1) as i64 * sh as i64 / dh as i64) as i32)
            .max(y0 + 1)
            .min(sh);
        for x in 0..dw {
            let x0 = (x as i64 * sw as i64 / dw as i64) as i32;
            let x1 = (((x + 1) as i64 * sw as i64 / dw as i64) as i32)
                .max(x0 + 1)
                .min(sw);
            let (mut r, mut g, mut b, mut a, mut n) = (0u64, 0u64, 0u64, 0u64, 0u64);
            for sy in y0..y1 {
                for sx in x0..x1 {
                    let s = ((sy as usize) * sw as usize + sx as usize) * 4;
                    r += src[s] as u64;
                    g += src[s + 1] as u64;
                    b += src[s + 2] as u64;
                    a += src[s + 3] as u64;
                    n += 1;
                }
            }
            let d = ((y as usize) * dw as usize + x as usize) * 4;
            out[d] = (r / n) as u8;
            out[d + 1] = (g / n) as u8;
            out[d + 2] = (b / n) as u8;
            out[d + 3] = (a / n) as u8;
        }
    }
    out
}

/// Paints a thin light-blue frame onto the *display* buffer. Applied after
/// resampling, so the frame keeps a constant on-screen thickness at any zoom
/// level. `PinWindow.rgba` (clipboard copies / saved PNG) is never modified.
fn draw_border(buf: &mut [u8], w: i32, h: i32, thickness: i32) {
    if w <= 0 || h <= 0 {
        return;
    }
    let (wu, hu) = (w as usize, h as usize);
    let t = thickness.clamp(1, w.min(h)) as usize;
    for y in 0..hu {
        let band = y.min(hu - 1 - y);
        // Top / bottom bands span the whole width; middle rows only need the
        // left / right strips. This keeps the work O((w + h) * t), which
        // matters when a full-screen 4K capture is pinned.
        let ranges: [(usize, usize); 2] = if band < t {
            [(0, wu), (0, 0)]
        } else {
            [(0, t), (wu - t, wu)]
        };
        for (start, end) in ranges {
            for x in start..end {
                let edge = band.min(x).min(wu - 1 - x);
                let (r, g, b) = if edge == 0 {
                    (0x3Bu8, 0x82u8, 0xC4u8) // darker outline for contrast
                } else {
                    (0x9Au8, 0xD5u8, 0xFFu8) // light blue
                };
                let o = (y * wu + x) * 4;
                if o + 3 < buf.len() {
                    buf[o] = r;
                    buf[o + 1] = g;
                    buf[o + 2] = b;
                    buf[o + 3] = 255;
                }
            }
        }
    }
}

unsafe fn render(pin: &mut PinWindow) {
    let nw = ((pin.w as f64 * pin.scale).round() as i32).clamp(16, 8192);
    let nh = ((pin.h as f64 * pin.scale).round() as i32).clamp(16, 8192);
    pin.shown = if nw == pin.w && nh == pin.h {
        pin.rgba.clone()
    } else {
        resample(&pin.rgba, pin.w, pin.h, nw, nh)
    };
    pin.sw = nw;
    pin.sh = nh;
    // A light-blue frame makes the floating image's bounds visible on both
    // light and dark backgrounds (Snipaste-style). Thickness follows the DPI
    // factor so it stays ~2 logical pixels on a 200% display.
    let border = (2.0 * pin.content_scale).round().clamp(2.0, 6.0) as i32;
    draw_border(&mut pin.shown, nw, nh, border);

    let screen_dc = GetDC(0);
    let mem_dc = CreateCompatibleDC(screen_dc);
    let mut bmi: BITMAPINFO = std::mem::zeroed();
    bmi.bmiHeader = BITMAPINFOHEADER {
        biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
        biWidth: nw,
        biHeight: -nh,
        biPlanes: 1,
        biBitCount: 32,
        biCompression: BI_RGB as u32,
        biSizeImage: 0,
        biXPelsPerMeter: 0,
        biYPelsPerMeter: 0,
        biClrUsed: 0,
        biClrImportant: 0,
    };
    let mut bits: *mut c_void = std::ptr::null_mut();
    let bitmap = CreateDIBSection(
        mem_dc,
        &bmi,
        DIB_RGB_COLORS,
        &mut bits,
        0,
        0,
    );
    if bitmap == 0 || bits.is_null() {
        if bitmap != 0 {
            DeleteObject(bitmap);
        }
        DeleteDC(mem_dc);
        ReleaseDC(0, screen_dc);
        return;
    }
    let old = SelectObject(mem_dc, bitmap);
    let dst = bits as *mut u8;

    // UpdateLayeredWindow requires premultiplied BGRA.
    for (i, px) in pin.shown.chunks_exact(4).enumerate() {
        let a = px[3] as u32;
        let o = i * 4;
        *dst.add(o) = ((px[2] as u32 * a) / 255) as u8;
        *dst.add(o + 1) = ((px[1] as u32 * a) / 255) as u8;
        *dst.add(o + 2) = ((px[0] as u32 * a) / 255) as u8;
        *dst.add(o + 3) = a as u8;
    }

    let size = SIZE { cx: nw, cy: nh };
    let origin = POINT { x: 0, y: 0 };
    let blend = BLENDFUNCTION {
        BlendOp: AC_SRC_OVER as u8,
        BlendFlags: 0,
        SourceConstantAlpha: 255,
        AlphaFormat: AC_SRC_ALPHA as u8,
    };
    UpdateLayeredWindow(
        pin.hwnd,
        0,
        std::ptr::null(),
        &size,
        mem_dc,
        &origin,
        0,
        &blend,
        ULW_ALPHA,
    );

    let after = if pin.topmost {
        HWND_TOPMOST
    } else {
        HWND_NOTOPMOST
    };
    SetWindowPos(
        pin.hwnd,
        after,
        0,
        0,
        nw,
        nh,
        SWP_NOMOVE | SWP_NOACTIVATE,
    );

    SelectObject(mem_dc, old);
    DeleteObject(bitmap);
    DeleteDC(mem_dc);
    ReleaseDC(0, screen_dc);
}

/// Keeps a freshly pinned image inside the virtual desktop (which may start
/// at a negative x/y on a secondary monitor) with at least 80px on screen.
unsafe fn clamp_position(x: i32, y: i32, w: i32, h: i32) -> (i32, i32) {
    let vx = GetSystemMetrics(SM_XVIRTUALSCREEN);
    let vy = GetSystemMetrics(SM_YVIRTUALSCREEN);
    let vw = GetSystemMetrics(SM_CXVIRTUALSCREEN).max(1);
    let vh = GetSystemMetrics(SM_CYVIRTUALSCREEN).max(1);
    let keep = 80.min(w.max(1)).min(h.max(1));
    let cx = x.max(vx - w + keep).min(vx + vw - keep);
    let cy = y.max(vy - h + keep).min(vy + vh - keep);
    (cx, cy)
}

unsafe fn create_window(
    id: i32,
    rgba: Vec<u8>,
    w: i32,
    h: i32,
    x: i32,
    y: i32,
    content_scale: f64,
) {
    register_class();
    let (px, py) = clamp_position(x, y, w, h);
    let class = wide("SunshotPinWindow");
    let title = wide("Sunshot 置顶图片");
    let hwnd = CreateWindowExW(
        WS_EX_LAYERED | WS_EX_TOPMOST | WS_EX_TOOLWINDOW,
        class.as_ptr(),
        title.as_ptr(),
        WS_POPUP,
        px,
        py,
        w,
        h,
        0,
        0,
        GetModuleHandleW(std::ptr::null()),
        std::ptr::null(),
    );
    if hwnd == 0 {
        return;
    }
    SetWindowLongPtrW(hwnd, GWLP_USERDATA, id as isize);
    let mut pin = PinWindow {
        hwnd,
        rgba,
        w,
        h,
        scale: 1.0,
        content_scale,
        topmost: true,
        shown: Vec::new(),
        sw: w,
        sh: h,
    };
    render(&mut pin);
    // A pin is only created *after* the desktop has already been frozen, so it
    // can never be baked into that capture. Showing it unconditionally avoids
    // a race where the SetVisible(true) queued by Dart is lost/delayed while
    // CAPTURE_HIDDEN is still set (which used to leave an invisible window).
    // UpdateLayeredWindow only paints the surface: ShowWindow is what actually
    // puts the window on the desktop.
    ShowWindow(hwnd, SW_SHOWNOACTIVATE);
    // ShowWindow reinserts the window into the Z order, so claim the top of
    // the topmost band again *after* showing it.
    assert_topmost(hwnd);
    pins().lock().unwrap().insert(id, pin);
}

/// High-frequency watchdog: another topmost window (task manager, a fullscreen
/// app, a "show desktop" tool, the hidden launcher) can push a pinned image
/// down the Z band. Re-asserting several times a second brings it back.
/// Skipped only while a capture is in progress. Dragging is NOT skipped: the
/// watchdog only changes Z order (SWP_NOMOVE/NOSIZE), and a lost WM_LBUTTONUP
/// used to leave DRAG set forever, which permanently disabled the watchdog.
pub(crate) fn enforce_topmost() {
    // A popup menu is a separate topmost window. Re-asserting our own Z order
    // while it is open would cover the menu with the opaque pinned image.
    if CAPTURE_HIDDEN.load(Ordering::Relaxed) || MENU_OPEN.load(Ordering::Relaxed) {
        return;
    }
    let mut windows: Vec<isize> = pins()
        .lock()
        .unwrap()
        .values()
        .filter(|p| p.topmost)
        .map(|p| p.hwnd)
        .collect();
    windows.sort_unstable();
    unsafe {
        for hwnd in windows {
            assert_topmost(hwnd);
        }
    }
}

fn close_one(id: i32) {
    let hwnd = pins().lock().unwrap().get(&id).map(|p| p.hwnd);
    if let Some(h) = hwnd {
        unsafe {
            DestroyWindow(h);
        }
    }
}

fn copy_one(id: i32) {
    // Copy the original full-detail bitmap. `shown` is the (possibly zoomed)
    // on-screen surface and would make the pasted size depend on how far the
    // user scrolled. The default mode keeps every physical pixel and declares
    // the DPI in the DIB headers; only the optional "screen size" mode
    // downscales to logical pixels (for apps that ignore DPI metadata).
    let data = pins()
        .lock()
        .unwrap()
        .get(&id)
        .map(|p| (p.rgba.clone(), p.w, p.h, p.content_scale));
    if let Some((buf, w, h, cs)) = data {
        let cs = if cs.is_finite() && cs > 1.0 { cs.min(8.0) } else { 1.0 };
        if clipboard::full_resolution() {
            clipboard::copy_image(&buf, w, h, None, cs);
        } else if cs > 1.01 {
            let cw = ((w as f64 / cs).round() as i32).max(1);
            let ch = ((h as f64 / cs).round() as i32).max(1);
            let small = downsample(&buf, w, h, cw, ch);
            clipboard::copy_image(&small, cw, ch, None, 1.0);
        } else {
            clipboard::copy_image(&buf, w, h, None, 1.0);
        }
    }
}

fn toggle_top(id: i32) {
    let mut map = pins().lock().unwrap();
    if let Some(pin) = map.get_mut(&id) {
        pin.topmost = !pin.topmost;
        let hwnd = pin.hwnd;
        let after = if pin.topmost {
            HWND_TOPMOST
        } else {
            HWND_NOTOPMOST
        };
        drop(map);
        unsafe {
            SetWindowPos(hwnd, after, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
        }
    }
}

fn apply_zoom(id: i32, factor: f64) {
    if let Ok(mut map) = pins().lock() {
        if let Some(pin) = map.get_mut(&id) {
            pin.scale = (pin.scale * factor).clamp(0.2, 4.0);
            unsafe { render(pin) };
        }
    }
}

fn show_context_menu(hwnd: isize, id: i32) {
    unsafe {
        // A previous drag may still own the mouse capture, which would eat the
        // menu's mouse messages. Clear it before entering TrackPopupMenu.
        ReleaseCapture();
        *DRAG.lock().unwrap() = None;

        // TrackPopupMenu runs a nested message loop on this thread. The 50 ms
        // timer keeps firing during it, so without this flag the watchdog
        // would push the pinned image above the (separate) menu window.
        MENU_OPEN.store(true, Ordering::Relaxed);

        let menu = CreatePopupMenu();
        let items: [(u32, usize, &str); 9] = [
            (MF_STRING, 200, "复制到剪切板"),
            (MF_STRING, 201, "保存为 PNG..."),
            (MF_STRING, 202, "切换置顶"),
            (MF_SEPARATOR, 0, ""),
            (MF_STRING, 204, "放大 +"),
            (MF_STRING, 205, "缩小 -"),
            (MF_STRING, 206, "原始尺寸"),
            (MF_SEPARATOR, 0, ""),
            (MF_STRING, 207, "关闭此图片"),
        ];
        for (flags, cmd, label) in items {
            let text = wide(label);
            AppendMenuW(menu, flags, cmd, text.as_ptr());
        }
        let mut pt: POINT = std::mem::zeroed();
        GetCursorPos(&mut pt);
        // Windows only lets a menu belong to the foreground window; a layered
        // WS_EX_TOOLWINDOW can lose that status when the user clicks another
        // app. Claim it explicitly (and bring it to the top of its band).
        if GetForegroundWindow() != hwnd {
            SetForegroundWindow(hwnd);
            BringWindowToTop(hwnd);
        }
        let choice = TrackPopupMenu(
            menu,
            TPM_RETURNCMD | TPM_RIGHTBUTTON | TPM_NONOTIFY,
            pt.x,
            pt.y,
            0,
            hwnd,
            std::ptr::null(),
        );
        // The documented workaround for a notification-icon style menu: post a
        // benign message so the menu dismisses on the first click outside.
        PostMessageW(hwnd, WM_NULL, 0, 0);
        DestroyMenu(menu);
        MENU_OPEN.store(false, Ordering::Relaxed);
        match choice {
            200 => copy_one(id),
            201 => push_event(format!("{{\"type\":\"pin_save\",\"id\":{}}}", id)),
            202 => toggle_top(id),
            204 => apply_zoom(id, 1.25),
            205 => apply_zoom(id, 0.8),
            206 => {
                if let Ok(mut map) = pins().lock() {
                    if let Some(pin) = map.get_mut(&id) {
                        pin.scale = 1.0;
                        render(pin);
                    }
                }
            }
            207 => close_one(id),
            _ => {}
        }
    }
}

unsafe extern "system" fn pin_proc(
    hwnd: isize,
    msg: u32,
    wparam: usize,
    lparam: isize,
) -> isize {
    let id = GetWindowLongPtrW(hwnd, GWLP_USERDATA) as i32;
    match msg {
        // A layered window normally hit-tests per-pixel alpha, which would let
        // clicks fall through transparent pixels. Claim the whole rectangle so
        // the image can be grabbed and dragged from anywhere on its surface.
        WM_NCHITTEST => return HTCLIENT as isize,
        WM_WINDOWPOSCHANGED => {
            // Event-driven self-healing: when another topmost window demotes
            // us, restore immediately instead of waiting up to 100ms for the
            // watchdog. Our own assert_topmost passes HWND_TOPMOST (-1) as
            // hwndInsertAfter, so this branch cannot recurse into itself.
            let pos = lparam as *const WINDOWPOS;
            if !pos.is_null() {
                let p = &*pos;
                if p.flags & SWP_NOZORDER == 0
                    && p.hwndInsertAfter != HWND_TOPMOST
                    && !CAPTURE_HIDDEN.load(Ordering::Relaxed)
                    && !MENU_OPEN.load(Ordering::Relaxed)
                {
                    let keep_top = pins()
                        .lock()
                        .unwrap()
                        .get(&id)
                        .map(|pin| pin.topmost)
                        .unwrap_or(false);
                    if keep_top {
                        assert_topmost(hwnd);
                    }
                }
            }
        }
        WM_KEYDOWN => {
            if (wparam as u16) == VK_ESCAPE {
                close_one(id);
            }
            return 0;
        }
        WM_LBUTTONDOWN => {
            let mut pt: POINT = std::mem::zeroed();
            let mut rect: RECT = std::mem::zeroed();
            GetCursorPos(&mut pt);
            GetWindowRect(hwnd, &mut rect);
            SetCapture(hwnd);
            *DRAG.lock().unwrap() = Some(DragState {
                hwnd,
                dx: pt.x - rect.left,
                dy: pt.y - rect.top,
            });
            return 0;
        }
        WM_MOUSEMOVE => {
            let drag = *DRAG.lock().unwrap();
            if let Some(drag) = drag {
                if drag.hwnd == hwnd {
                    if wparam & MK_LBUTTON != 0 {
                        let mut pt: POINT = std::mem::zeroed();
                        GetCursorPos(&mut pt);
                        // SWP_NOZORDER keeps the topmost band intact while the
                        // window follows the cursor across the whole desktop.
                        SetWindowPos(
                            hwnd,
                            0,
                            pt.x - drag.dx,
                            pt.y - drag.dy,
                            0,
                            0,
                            SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE,
                        );
                    } else {
                        // The button-up was lost (e.g. focus switched mid-drag).
                        ReleaseCapture();
                        *DRAG.lock().unwrap() = None;
                    }
                }
            }
            return 0;
        }
        WM_LBUTTONUP => {
            let was_dragging = DRAG.lock().unwrap().take().is_some();
            if was_dragging {
                ReleaseCapture();
                let keep_top = pins()
                    .lock()
                    .unwrap()
                    .get(&id)
                    .map(|p| p.topmost)
                    .unwrap_or(false);
                if keep_top {
                    assert_topmost(hwnd);
                }
            }
            return 0;
        }
        WM_CAPTURECHANGED => {
            *DRAG.lock().unwrap() = None;
            return 0;
        }
        WM_RBUTTONUP => {
            show_context_menu(hwnd, id);
            return 0;
        }
        WM_LBUTTONDBLCLK => {
            close_one(id);
            return 0;
        }
        WM_MOUSEWHEEL => {
            let delta = ((wparam >> 16) as u16) as i16;
            apply_zoom(id, if delta > 0 { 1.125 } else { 0.889 });
            return 0;
        }
        WM_COMMAND => {
            let cmd = wparam & 0xffff;
            match cmd {
                200 => copy_one(id),
                202 => toggle_top(id),
                204 => apply_zoom(id, 1.25),
                205 => apply_zoom(id, 0.8),
                207 => close_one(id),
                _ => {}
            }
            return 0;
        }
        WM_DESTROY => {
            pins().lock().unwrap().remove(&id);
            *DRAG.lock().unwrap() = None;
            return 0;
        }
        _ => {}
    }
    DefWindowProcW(hwnd, msg, wparam, lparam)
}
