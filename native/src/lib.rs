//! Sunshot native backend (Win32).
//!
//! Exposes a plain C ABI so that the Flutter side can use `dart:ffi`
//! without any code generator. All Win32 windows owned by this library live
//! on a single background thread which also owns the message loop.

mod autostart;
mod capture;
mod clipboard;
mod hotkeys;
mod pinwin;
mod save_dialog;
mod system;
mod tray;
mod tray_icon;
mod util;
mod windowctl;

use std::collections::VecDeque;
use std::ffi::{c_char, CStr, CString};
use std::sync::{Mutex, OnceLock};

/// A captured RGBA8888 image handed out to Dart.
#[repr(C)]
pub struct RawImage {
    pub data: *mut u8,
    pub len: u64,
    pub width: i32,
    pub height: i32,
    pub ok: i32,
}

static EVENTS: OnceLock<Mutex<VecDeque<String>>> = OnceLock::new();

pub(crate) fn event_queue() -> &'static Mutex<VecDeque<String>> {
    EVENTS.get_or_init(|| Mutex::new(VecDeque::new()))
}

pub(crate) fn push_event(event: impl Into<String>) {
    if let Ok(mut q) = event_queue().lock() {
        q.push_back(event.into());
        // Keep the queue bounded in case the Dart side is not pumping.
        while q.len() > 64 {
            q.pop_front();
        }
    }
}

fn into_cstring(text: String) -> *mut c_char {
    CString::new(text)
        .unwrap_or_else(|_| CString::new("{}").unwrap())
        .into_raw()
}

/// Starts the tray icon, global hotkeys and the native message loop.
/// Returns 1 on success.
#[no_mangle]
pub extern "C" fn sunshot_init() -> i32 {
    tray::start()
}

/// Pops the next pending event as a UTF-8 JSON string, or NULL.
/// The returned pointer must be released with `sunshot_free_string`.
#[no_mangle]
pub extern "C" fn sunshot_poll_event() -> *mut c_char {
    let next = event_queue().lock().ok().and_then(|mut q| q.pop_front());
    match next {
        Some(s) => into_cstring(s),
        None => std::ptr::null_mut(),
    }
}

#[no_mangle]
pub extern "C" fn sunshot_free_string(ptr: *mut c_char) {
    if !ptr.is_null() {
        unsafe {
            drop(CString::from_raw(ptr));
        }
    }
}

/// Opens the Windows "Save As" dialog. `initial_dir` / `default_name` are
/// UTF-8. Returns a newly allocated UTF-8 path that must be freed with
/// `sunshot_free_string`, or NULL when the user cancels.
#[no_mangle]
pub extern "C" fn sunshot_save_dialog(
    initial_dir: *const c_char,
    default_name: *const c_char,
) -> *mut c_char {
    let dir = if initial_dir.is_null() {
        String::new()
    } else {
        unsafe { CStr::from_ptr(initial_dir) }
            .to_string_lossy()
            .into_owned()
    };
    let name = if default_name.is_null() {
        String::new()
    } else {
        unsafe { CStr::from_ptr(default_name) }
            .to_string_lossy()
            .into_owned()
    };
    // GetSaveFileNameW relies on COM. The Dart UI thread never initialises
    // it, so do it here and only uninitialise when we were the one that
    // succeeded (RPC_E_CHANGED_MODE means another apartment owns this thread).
    use windows_sys::Win32::System::Com::{
        CoInitializeEx, CoUninitialize, COINIT_APARTMENTTHREADED,
    };
    let hr = unsafe { CoInitializeEx(std::ptr::null(), COINIT_APARTMENTTHREADED) };
    let owns_apartment = hr >= 0;
    let result = save_dialog::pick(&dir, &name);
    if owns_apartment {
        unsafe { CoUninitialize() };
    }
    match result {
        Some(path) => into_cstring(path),
        None => std::ptr::null_mut(),
    }
}

/// JSON: {"x":..,"y":..,"w":..,"h":..,"dpr":..,"sig":".."} describing the
/// virtual screen. `sig` fingerprints monitor rectangles + per-monitor DPI,
/// so a live DPI/resolution/hotplug change is detectable without a restart.
#[no_mangle]
pub extern "C" fn sunshot_screen_info() -> *mut c_char {
    into_cstring(capture::screen_info_json())
}

/// Windows app theme from HKCU\...\Themes\Personalize\AppsUseLightTheme.
/// 1 = light, 0 = dark, -1 = unavailable. Dart polls this on a timer and
/// on the native `system` event, so following Windows needs no restart.
#[no_mangle]
pub extern "C" fn sunshot_system_theme() -> i32 {
    system::system_theme()
}

/// Applies the immersive dark/light title bar to the Flutter window.
/// `dark` is 1 for a dark title bar, 0 for the default light one.
#[no_mangle]
pub extern "C" fn sunshot_set_titlebar_theme(dark: i32) -> i32 {
    system::set_titlebar_dark(dark != 0)
}

/// Invalidates DPI-dependent cached window geometry after a display change.
#[no_mangle]
pub extern "C" fn sunshot_apply_display_change() -> i32 {
    windowctl::on_display_change();
    1
}

/// Reads the per-user "launch at startup" state.
/// 1 = registered in HKCU\...\Run, 0 = absent, -1 = registry unavailable.
#[no_mangle]
pub extern "C" fn sunshot_autostart_enabled() -> i32 {
    autostart::is_enabled()
}

/// Enables / disables launch at startup. `exe_path` is a NUL-terminated UTF-8
/// absolute path to the executable (ignored when disabling). Dart passes
/// `Platform.resolvedExecutable` so a portable install can be moved and the
/// Run command is refreshed on the next launch. Returns 1 on success.
#[no_mangle]
pub extern "C" fn sunshot_set_autostart(enabled: i32, exe_path: *const c_char) -> i32 {
    autostart::set_enabled(enabled != 0, exe_path)
}

/// JSON array of selectable top level windows (physical screen coordinates).
#[no_mangle]
pub extern "C" fn sunshot_enum_windows() -> *mut c_char {
    into_cstring(capture::enum_windows_json())
}

/// Captures a rectangle of the virtual screen. Returns a pointer to a
/// heap allocated `RawImage` which must be released by `sunshot_free_image`.
#[no_mangle]
pub extern "C" fn sunshot_capture(x: i32, y: i32, w: i32, h: i32) -> *mut RawImage {
    let result = capture::capture_rect(x, y, w, h);
    match result {
        Some(mut pixels) => {
            let len = pixels.len() as u64;
            let data = pixels.as_mut_ptr();
            std::mem::forget(pixels);
            Box::into_raw(Box::new(RawImage {
                data,
                len,
                width: w,
                height: h,
                ok: 1,
            }))
        }
        None => Box::into_raw(Box::new(RawImage {
            data: std::ptr::null_mut(),
            len: 0,
            width: 0,
            height: 0,
            ok: 0,
        })),
    }
}

#[no_mangle]
pub extern "C" fn sunshot_free_image(ptr: *mut RawImage) {
    if ptr.is_null() {
        return;
    }
    unsafe {
        let boxed = Box::from_raw(ptr);
        if !boxed.data.is_null() {
            drop(Vec::from_raw_parts(
                boxed.data,
                boxed.len as usize,
                boxed.len as usize,
            ));
        }
    }
}

/// Legacy entry point: puts an RGBA8888 bitmap on the clipboard at 96 DPI.
/// Kept for callers that only have raw pixels; new code uses
/// `sunshot_copy_image`, which also publishes a lossless PNG and DPI metadata.
#[no_mangle]
pub extern "C" fn sunshot_copy_rgba(data: *const u8, len: u64, width: i32, height: i32) -> i32 {
    if data.is_null() || width <= 0 || height <= 0 {
        return 0;
    }
    let expected = (width as u64) * (height as u64) * 4;
    if len < expected {
        return 0;
    }
    let slice = unsafe { std::slice::from_raw_parts(data, expected as usize) };
    clipboard::copy_rgba(slice, width, height) as i32
}

/// Full-quality clipboard write. Publishes, in one transaction:
/// `PNG` + `image/png` (lossless bytes from Dart), `CF_DIBV5`, `CF_DIB`,
/// `CF_BITMAP`. `dpi_scale` is the physical->logical DPI factor (2.0 at 200%)
/// and is written to the DIB headers; `png` may be NULL (pinned-window
/// context menu has no PNG encoder on the Rust side).
#[no_mangle]
pub extern "C" fn sunshot_copy_image(
    rgba: *const u8,
    rgba_len: u64,
    width: i32,
    height: i32,
    png: *const u8,
    png_len: u64,
    dpi_scale: f64,
) -> i32 {
    if rgba.is_null() || width <= 0 || height <= 0 {
        return 0;
    }
    let expected = (width as u64) * (height as u64) * 4;
    if rgba_len < expected {
        return 0;
    }
    let rgba_slice = unsafe { std::slice::from_raw_parts(rgba, expected as usize) };
    let png_slice = if png.is_null() || png_len == 0 || png_len > (256u64 << 20) {
        None
    } else {
        Some(unsafe { std::slice::from_raw_parts(png, png_len as usize) })
    };
    clipboard::copy_image(rgba_slice, width, height, png_slice, dpi_scale) as i32
}

/// Switches the clipboard quality mode for BOTH copy paths (toolbar and
/// pinned-window context menu). `1` = full physical resolution with DPI
/// metadata (default, sharpest); `0` = normalise to the on-screen logical
/// size before copying, for apps that ignore DPI metadata.
#[no_mangle]
pub extern "C" fn sunshot_set_clipboard_full_resolution(value: i32) {
    clipboard::set_full_resolution(value != 0);
}

/// Creates an always-on-top image window. Returns its id (or -1).
///
/// `width`/`height`/`x`/`y` are physical screen pixels, so the window covers
/// exactly the region the user selected. `content_scale` is the
/// physical->logical DPI factor: the window keeps full physical detail and
/// "copy" from its context menu declares that DPI in the clipboard DIB
/// headers (or downscales by it in the optional "screen size" mode).
#[no_mangle]
pub extern "C" fn sunshot_pin_rgba(
    data: *const u8,
    len: u64,
    width: i32,
    height: i32,
    x: i32,
    y: i32,
    content_scale: f64,
) -> i32 {
    if data.is_null() || width <= 0 || height <= 0 {
        return -1;
    }
    let expected = (width as u64) * (height as u64) * 4;
    if len < expected {
        return -1;
    }
    let slice = unsafe { std::slice::from_raw_parts(data, expected as usize) };
    let content_scale = if content_scale.is_finite() && content_scale > 1.0 {
        content_scale.min(8.0)
    } else {
        1.0
    };
    pinwin::request_create(slice.to_vec(), width, height, x, y, content_scale)
}

#[no_mangle]
pub extern "C" fn sunshot_unpin_all() {
    pinwin::request_close_all();
}

#[no_mangle]
pub extern "C" fn sunshot_unpin(id: i32) {
    pinwin::request_close(id);
}

/// Hides (0) or restores (1) all pinned images. Screenshot sessions hide them
/// so they are not baked into the frozen desktop, then restore them on exit.
#[no_mangle]
pub extern "C" fn sunshot_set_pins_visible(visible: i32) {
    pinwin::request_visible(visible != 0);
}

/// Synchronously pushes every pinned image back to the top of the topmost
/// band. Call this after hiding the overlay / launcher: Windows reshuffles the
/// Z order when the foreground window changes, and the queued timer command
/// may run too late to keep the image visible immediately.
#[no_mangle]
pub extern "C" fn sunshot_raise_pins() {
    pinwin::raise_all();
}

/// Switches the Flutter window into (or out of) the fullscreen, frameless,
/// topmost overlay used to freeze the screen and pick a region.
#[no_mangle]
pub extern "C" fn sunshot_overlay_mode(on: i32, x: i32, y: i32, w: i32, h: i32) -> i32 {
    windowctl::overlay_mode(on != 0, x, y, w, h)
}

#[no_mangle]
pub extern "C" fn sunshot_hide_window() -> i32 {
    windowctl::hide()
}

#[no_mangle]
pub extern "C" fn sunshot_show_normal() -> i32 {
    windowctl::show_normal()
}

/// Brings the main window back and gives it focus.
#[no_mangle]
pub extern "C" fn sunshot_activate() -> i32 {
    windowctl::activate()
}

fn normalized_mods(value: i32) -> u32 {
    (value.max(0) as u32) & 0x0F
}

fn normalized_vk(value: i32) -> u32 {
    if (1..=0xFF).contains(&value) {
        value as u32
    } else {
        0 // disabled
    }
}

/// Three tab-separated labels (UTF-8) shown in the tray menu, e.g.
/// `"Ctrl + Shift + A\tCtrl + Shift + W\tCtrl + Shift + S"`.
fn parse_hotkey_labels(ptr: *const c_char) -> [String; 3] {
    let raw = if ptr.is_null() {
        String::new()
    } else {
        unsafe { CStr::from_ptr(ptr) }
            .to_string_lossy()
            .into_owned()
    };
    let mut parts = raw.split('\t');
    std::array::from_fn(|_| parts.next().unwrap_or("").trim().to_string())
}

/// Replaces the global hotkeys at runtime. `*_mods` are Win32 MOD_* bits
/// (Alt=1, Ctrl=2, Shift=4, Win=8); `*_vk` are virtual-key codes, 0 disables
/// that action. `printscreen` keeps the extra PrtSc -> region shortcut.
///
/// Registration itself is deferred to the tray thread via a posted message.
/// Failures (e.g. a shortcut owned by another app) are reported as
/// `{"type":"hotkey_failed", ...}` events.
#[no_mangle]
pub extern "C" fn sunshot_set_hotkeys(
    region_mods: i32,
    region_vk: i32,
    window_mods: i32,
    window_vk: i32,
    full_mods: i32,
    full_vk: i32,
    printscreen: i32,
    labels: *const c_char,
) -> i32 {
    let mut keys = [hotkeys::RawHotkey::off(); hotkeys::SLOT_COUNT];
    keys[0] = hotkeys::RawHotkey {
        mods: normalized_mods(region_mods),
        vk: normalized_vk(region_vk),
    };
    keys[1] = hotkeys::RawHotkey {
        mods: normalized_mods(window_mods),
        vk: normalized_vk(window_vk),
    };
    keys[2] = hotkeys::RawHotkey {
        mods: normalized_mods(full_mods),
        vk: normalized_vk(full_vk),
    };
    keys[3] = if printscreen != 0 {
        hotkeys::RawHotkey {
            mods: 0,
            vk: 0x2C, // VK_SNAPSHOT
        }
    } else {
        hotkeys::RawHotkey::off()
    };
    hotkeys::configure(keys, parse_hotkey_labels(labels));
    1
}

/// Shows a tray notification balloon. Used to confirm a copy after the
/// capture overlay has already closed itself.
#[no_mangle]
pub extern "C" fn sunshot_notify(text: *const c_char) -> i32 {
    if text.is_null() {
        return 0;
    }
    let message = unsafe { CStr::from_ptr(text) }
        .to_string_lossy()
        .into_owned();
    tray::show_balloon("Sunshot", &message)
}
