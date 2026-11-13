//! System tray, global hotkeys and the native message loop.
//!
//! The message loop on this thread dispatches:
//!   * the hidden tray window (tray callbacks / menu commands / hotkeys / timer)
//!   * every always-on-top image window created by `pinwin`.

use std::ffi::c_void;
use std::sync::atomic::{AtomicIsize, AtomicU32, Ordering};
use std::sync::Once;

use windows_sys::Win32::Foundation::POINT;
use windows_sys::Win32::Graphics::Gdi::{
    CreateBitmap, CreateCompatibleDC, CreateDIBSection, DeleteDC, DeleteObject, GetDC,
    ReleaseDC, BI_RGB, BITMAPINFO, BITMAPINFOHEADER, DIB_RGB_COLORS,
};
use windows_sys::Win32::System::LibraryLoader::GetModuleHandleW;
use windows_sys::Win32::UI::Shell::{
    Shell_NotifyIconW, NIF_ICON, NIF_INFO, NIF_MESSAGE, NIF_TIP, NIIF_INFO, NIM_ADD,
    NIM_DELETE, NIM_MODIFY, NOTIFYICONDATAW,
};
use windows_sys::Win32::UI::WindowsAndMessaging::{
    AppendMenuW, CreatePopupMenu, CreateWindowExW, DefWindowProcW, DestroyMenu, DispatchMessageW,
    GetCursorPos, GetMessageW, LoadCursorW, PostMessageW, PostQuitMessage, RegisterClassExW,
    SetForegroundWindow, SetTimer, TrackPopupMenu, TranslateMessage, CS_HREDRAW, HWND_MESSAGE,
    IDC_ARROW, MF_SEPARATOR, MF_STRING, MSG, SW_HIDE, TPM_RETURNCMD, TPM_RIGHTBUTTON, WM_APP,
    WM_COMMAND, WM_DESTROY, WM_HOTKEY, WM_LBUTTONDBLCLK, WM_LBUTTONUP, WM_RBUTTONUP, WM_TIMER,
    WNDCLASSEXW,
};

use crate::util::wide;
use crate::{hotkeys, pinwin, push_event, system, windowctl};

const TRAY_CALLBACK: u32 = WM_APP + 1;
const TRAY_ICON_ID: u32 = 1;
const TIMER_ID: usize = 1;

/// Sent by a second `sunshot.exe` process (see windows/runner/main.cpp). The
/// named mutex makes that process exit immediately; this message lets it hand
/// over to the tray-resident first instance instead of appearing to do nothing.
pub const SECOND_INSTANCE_MESSAGE: u32 = WM_APP + 3;

const CMD_REGION: usize = 100;
const CMD_WINDOW: usize = 101;
const CMD_FULL: usize = 102;
const CMD_SHOW: usize = 103;
const CMD_UNPIN_ALL: usize = 104;
const CMD_QUIT: usize = 105;

static START_ONCE: Once = Once::new();
static TIMER_TICKS: AtomicU32 = AtomicU32::new(0);
static TRAY_HWND: AtomicIsize = AtomicIsize::new(0);

pub fn tray_hwnd() -> isize {
    TRAY_HWND.load(Ordering::Relaxed)
}

/// Schedules hotkey re-registration on the tray thread (the only thread whose
/// message queue owns the hotkeys). Safe to call from any Dart/FFI thread.
pub fn post_hotkey_apply() {
    let hwnd = tray_hwnd();
    if hwnd != 0 {
        unsafe {
            PostMessageW(hwnd, hotkeys::APPLY_MESSAGE, 0, 0);
        }
    }
}

/// Shows a notification balloon. Used for feedback after the capture overlay
/// closes itself (there is no visible window left to show a Flutter toast).
pub fn show_balloon(title: &str, text: &str) -> i32 {
    let hwnd = tray_hwnd();
    if hwnd == 0 {
        return 0;
    }
    unsafe {
        let mut nid: NOTIFYICONDATAW = std::mem::zeroed();
        nid.cbSize = std::mem::size_of::<NOTIFYICONDATAW>() as u32;
        nid.hWnd = hwnd;
        nid.uID = TRAY_ICON_ID;
        nid.uFlags = NIF_INFO;
        nid.dwInfoFlags = NIIF_INFO;
        let t = wide(title);
        let n = t.len().min(nid.szInfoTitle.len());
        nid.szInfoTitle[..n].copy_from_slice(&t[..n]);
        let s = wide(text);
        let n = s.len().min(nid.szInfo.len());
        nid.szInfo[..n].copy_from_slice(&s[..n]);
        Shell_NotifyIconW(NIM_MODIFY, &nid)
    }
}

pub fn start() -> i32 {
    START_ONCE.call_once(|| {
        // The thread owns the tray icon, all hotkeys and every pinned window.
        // It is intentionally detached: it lives as long as the process.
        std::thread::Builder::new()
            .name("sunshot-native-loop".to_string())
            .spawn(native_loop)
            .ok();
    });
    1
}

/// Draws a small tray icon procedurally so the app needs no .ico at runtime.
unsafe fn make_icon() -> isize {
    let n = 32i32;
    let screen_dc = GetDC(0);
    let mem_dc = CreateCompatibleDC(screen_dc);
    let mut bmi: BITMAPINFO = std::mem::zeroed();
    bmi.bmiHeader = BITMAPINFOHEADER {
        biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
        biWidth: n,
        biHeight: -n,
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
    let color = CreateDIBSection(mem_dc, &bmi, DIB_RGB_COLORS, &mut bits, 0, 0);
    if color == 0 || bits.is_null() {
        return 0;
    }
    let pixels = bits as *mut u8;
    for y in 0..n {
        for x in 0..n {
            let o = ((y * n + x) * 4) as isize;
            // Rounded blue tile + white selection brackets.
            let inside = x >= 2 && x < 30 && y >= 2 && y < 30;
            let corner = (x - 2).abs().min((29 - x).abs()) + (y - 2).abs().min((29 - y).abs());
            let rounded = inside && (corner >= 5 || {
                let cx = if x < 16 { 7 } else { 24 };
                let cy = if y < 16 { 7 } else { 24 };
                ((x - cx).pow(2) + (y - cy).pow(2)) <= 36
            });
            let (r, g, b, a) = if rounded {
                // White frame corners: horizontal / vertical strokes.
                let bracket = ((x >= 9 && x <= 23) && (y == 10 || y == 21))
                    || ((y >= 10 && y <= 21) && (x == 9 || x == 23));
                if bracket {
                    (255u8, 255u8, 255u8, 255u8)
                } else {
                    (37u8, 99u8, 235u8, 255u8)
                }
            } else {
                (0u8, 0u8, 0u8, 0u8)
            };
            *pixels.offset(o) = b;
            *pixels.offset(o + 1) = g;
            *pixels.offset(o + 2) = r;
            *pixels.offset(o + 3) = a;
        }
    }
    let mask = CreateBitmap(n, n, 1, 1, std::ptr::null());
    let info = windows_sys::Win32::UI::WindowsAndMessaging::ICONINFO {
        fIcon: 1,
        xHotspot: 16,
        yHotspot: 16,
        hbmMask: mask,
        hbmColor: color,
    };
    let icon = windows_sys::Win32::UI::WindowsAndMessaging::CreateIconIndirect(&info);
    DeleteObject(color);
    DeleteObject(mask);
    DeleteDC(mem_dc);
    ReleaseDC(0, screen_dc);
    icon
}

fn emit_capture(mode: &str) {
    push_event(format!("{{\"type\":\"capture\",\"mode\":\"{}\"}}", mode));
}

fn show_tray_menu(hwnd: isize) {
    unsafe {
        let menu = CreatePopupMenu();
        // Labels carry the user's customised shortcuts, so the tray menu and
        // the settings page never disagree about what a hotkey does.
        let items: [(u32, usize, String); 9] = [
            (MF_STRING, CMD_REGION, hotkeys::menu_label(0)),
            (MF_STRING, CMD_WINDOW, hotkeys::menu_label(1)),
            (MF_STRING, CMD_FULL, hotkeys::menu_label(2)),
            (MF_SEPARATOR, 0, String::new()),
            (MF_STRING, CMD_SHOW, "显示主界面".to_string()),
            (MF_STRING, CMD_UNPIN_ALL, "关闭全部置顶图片".to_string()),
            (MF_SEPARATOR, 0, String::new()),
            (MF_STRING, CMD_QUIT, "退出 Sunshot".to_string()),
            (MF_SEPARATOR, 0, String::new()),
        ];
        for (flags, cmd, label) in items {
            let text = wide(&label);
            AppendMenuW(menu, flags, cmd, text.as_ptr());
        }
        let mut pt: POINT = std::mem::zeroed();
        GetCursorPos(&mut pt);
        SetForegroundWindow(hwnd);
        let choice = TrackPopupMenu(
            menu,
            TPM_RETURNCMD | TPM_RIGHTBUTTON,
            pt.x,
            pt.y,
            0,
            hwnd,
            std::ptr::null(),
        );
        DestroyMenu(menu);
        handle_command(choice);
    }
}

/// RegisterHotKey(NULL, ...) posts WM_HOTKEY straight to the thread queue
/// (msg.hwnd == 0), so DispatchMessage will never reach a window procedure.
fn handle_hotkey(id: usize) {
    match id {
        1 | 4 => emit_capture("region"),
        2 => emit_capture("window"),
        3 => emit_capture("full"),
        _ => {}
    }
}

fn handle_command(cmd: i32) {
    match cmd as usize {
        CMD_REGION => emit_capture("region"),
        CMD_WINDOW => emit_capture("window"),
        CMD_FULL => emit_capture("full"),
        CMD_SHOW => {
            windowctl::show_normal();
            push_event("{\"type\":\"show\"}".to_string());
        }
        CMD_UNPIN_ALL => pinwin::request_close_all(),
        CMD_QUIT => push_event("{\"type\":\"quit\"}".to_string()),
        _ => {}
    }
}

unsafe extern "system" fn tray_proc(
    hwnd: isize,
    msg: u32,
    wparam: usize,
    lparam: isize,
) -> isize {
    match msg {
        TRAY_CALLBACK => {
            let mouse = (lparam as u32) & 0xffff;
            match mouse {
                WM_LBUTTONUP | WM_LBUTTONDBLCLK => {
                    windowctl::show_normal();
                    push_event("{\"type\":\"show\"}".to_string());
                }
                WM_RBUTTONUP => show_tray_menu(hwnd),
                _ => {}
            }
            return 0;
        }
        WM_COMMAND => {
            handle_command((wparam & 0xffff) as i32);
            return 0;
        }
        SECOND_INSTANCE_MESSAGE => {
            // A second launch was blocked by the named mutex. Bring the
            // existing launcher forward so the user sees something happen,
            // and explain why no second tray icon appeared.
            windowctl::show_normal();
            push_event("{\"type\":\"show\"}".to_string());
            show_balloon("Sunshot", "Sunshot 已在运行，已为你打开主界面");
            return 0;
        }
        hotkeys::APPLY_MESSAGE => {
            // RegisterHotKey(NULL, ...) is bound to this thread's queue.
            hotkeys::apply();
            return 0;
        }
        WM_TIMER => {
            if wparam == TIMER_ID {
                pinwin::drain_commands();
                // 50ms timer -> re-assert topmost every 100ms. Other
                // always-on-top windows (taskbar helpers, IM popups, screen
                // recorders) continuously compete for the top of the band,
                // so a slow watchdog lets the image visibly sink to the back.
                if TIMER_TICKS.fetch_add(1, Ordering::Relaxed) % 2 == 0 {
                    pinwin::enforce_topmost();
                }
            }
            return 0;
        }
        WM_DESTROY => {
            let mut nid: NOTIFYICONDATAW = std::mem::zeroed();
            nid.cbSize = std::mem::size_of::<NOTIFYICONDATAW>() as u32;
            nid.hWnd = hwnd;
            nid.uID = TRAY_ICON_ID;
            Shell_NotifyIconW(NIM_DELETE, &nid);
            TRAY_HWND.store(0, Ordering::Relaxed);
            PostQuitMessage(0);
            return 0;
        }
        _ => {}
    }
    DefWindowProcW(hwnd, msg, wparam, lparam)
}

fn native_loop() {
    unsafe {
        let class_name = wide("SunshotTrayWindow");
        let title = wide("Sunshot Tray");
        let wc = WNDCLASSEXW {
            cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
            style: CS_HREDRAW,
            lpfnWndProc: Some(tray_proc),
            cbClsExtra: 0,
            cbWndExtra: 0,
            hInstance: GetModuleHandleW(std::ptr::null()),
            hIcon: 0,
            hCursor: LoadCursorW(0, IDC_ARROW),
            hbrBackground: 0,
            lpszMenuName: std::ptr::null(),
            lpszClassName: class_name.as_ptr(),
            hIconSm: 0,
        };
        RegisterClassExW(&wc);

        let hwnd = CreateWindowExW(
            0,
            class_name.as_ptr(),
            title.as_ptr(),
            0,
            0,
            0,
            0,
            0,
            HWND_MESSAGE,
            0,
            GetModuleHandleW(std::ptr::null()),
            std::ptr::null(),
        );
        if hwnd == 0 {
            return;
        }
        TRAY_HWND.store(hwnd, Ordering::Relaxed);
        // A hidden normal window is more reliable than a message-only window
        // for SetForegroundWindow before TrackPopupMenu.
        let _ = SW_HIDE;

        // Separate hidden TOP-LEVEL window: message-only windows do not
        // receive HWND_BROADCAST notifications (WM_DISPLAYCHANGE /
        // WM_SETTINGCHANGE), which is exactly what the live DPI + theme
        // watcher needs. Same thread, so it shares this message loop.
        system::create_watcher();

        let icon = make_icon();
        let mut nid: NOTIFYICONDATAW = std::mem::zeroed();
        nid.cbSize = std::mem::size_of::<NOTIFYICONDATAW>() as u32;
        nid.hWnd = hwnd;
        nid.uID = TRAY_ICON_ID;
        nid.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
        nid.uCallbackMessage = TRAY_CALLBACK;
        nid.hIcon = icon;
        let tip = wide("Sunshot 截图 · 右键打开菜单");
        nid.szTip[..tip.len().min(128)].copy_from_slice(&tip[..tip.len().min(128)]);
        Shell_NotifyIconW(NIM_ADD, &nid);

        // Startup balloon so a user who closed the window can still find us.
        // It reflects the currently configured region-capture shortcut.
        let region = hotkeys::short_label(0);
        let startup_hint = if region.is_empty() || region == "未设置" {
            "已在托盘常驻：右键图标可打开主界面与设置".to_string()
        } else {
            format!("已在托盘常驻：{region} 区域截图，右键图标可打开设置")
        };
        show_balloon("Sunshot", &startup_hint);

        // Applies whatever snapshot Dart pushed before the tray window existed.
        // This must run on this thread: RegisterHotKey(NULL, ...) binds the
        // hotkey to the calling thread's message queue.
        hotkeys::apply();

        SetTimer(hwnd, TIMER_ID, 50, None);

        let mut msg: MSG = std::mem::zeroed();
        loop {
            let result = GetMessageW(&mut msg, 0, 0, 0);
            if result <= 0 {
                break;
            }
            if msg.message == WM_HOTKEY {
                handle_hotkey(msg.wParam);
                continue;
            }
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
    }
}
