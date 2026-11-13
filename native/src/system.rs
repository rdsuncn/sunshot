//! Windows app theme and live display / DPI / theme notifications.
//!
//! A hidden (but *real*, not `HWND_MESSAGE`) top-level window lives on the
//! native message-loop thread. Message-only windows are excluded from
//! `HWND_BROADCAST`, so they cannot see `WM_DISPLAYCHANGE` /
//! `WM_SETTINGCHANGE`; this one can. Every notification is collapsed into a
//! single `{"type":"system"}` event and Dart re-queries the authoritative
//! values (`sunshot_screen_info`, `sunshot_system_theme`).

use std::ffi::c_void;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::OnceLock;
use std::time::Instant;

use windows_sys::Win32::Graphics::Dwm::{
    DwmSetWindowAttribute, DWMWA_USE_IMMERSIVE_DARK_MODE,
};
use windows_sys::Win32::System::LibraryLoader::GetModuleHandleW;
use windows_sys::Win32::System::Registry::{
    RegGetValueW, HKEY_CURRENT_USER, RRF_RT_REG_DWORD,
};
use windows_sys::Win32::UI::WindowsAndMessaging::{
    CreateWindowExW, DefWindowProcW, LoadCursorW, RegisterClassExW, ShowWindow,
    WM_DESTROY, WM_DEVICECHANGE, WM_DISPLAYCHANGE, WM_DPICHANGED, WM_SETTINGCHANGE,
    WM_THEMECHANGED, CS_HREDRAW, IDC_ARROW, SW_HIDE, WNDCLASSEXW, WS_EX_TOOLWINDOW,
    WS_POPUP,
};

use crate::push_event;
use crate::util::{flutter_hwnd, wide};

const REG_SUBKEY: &str =
    "Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize";
const REG_VALUE: &str = "AppsUseLightTheme";
const WM_DWMCOLORIZATIONCOLORCHANGED: u32 = 0x0320;

static CLOCK: OnceLock<Instant> = OnceLock::new();
static LAST_EMIT_MS: AtomicU64 = AtomicU64::new(0);

/// Collapses the storm of WM_SETTINGCHANGE messages Windows sends for a
/// single theme toggle into one event.
fn emit_system() {
    let now = CLOCK.get_or_init(Instant::now).elapsed().as_millis() as u64;
    let last = LAST_EMIT_MS.load(Ordering::Relaxed);
    if last != 0 && now.saturating_sub(last) < 150 {
        return;
    }
    LAST_EMIT_MS.store(now, Ordering::Relaxed);
    push_event("{\"type\":\"system\"}".to_string());
}

/// 1 = light apps, 0 = dark apps, -1 = registry unavailable.
/// Dart polls this every second and re-reads it on the `system` event, so
/// switching the Windows theme never needs an application restart.
pub fn system_theme() -> i32 {
    let subkey = wide(REG_SUBKEY);
    let value = wide(REG_VALUE);
    let mut data: u32 = 1;
    let mut size = std::mem::size_of::<u32>() as u32;
    let status = unsafe {
        RegGetValueW(
            HKEY_CURRENT_USER,
            subkey.as_ptr(),
            value.as_ptr(),
            RRF_RT_REG_DWORD,
            std::ptr::null_mut(),
            &mut data as *mut u32 as *mut c_void,
            &mut size,
        )
    };
    if status != 0 {
        return -1;
    }
    if data == 0 { 0 } else { 1 }
}

/// Applies the immersive dark/light title bar. Attribute 20 is the documented
/// Windows 10 1903+ value; 19 is the older equivalent kept as a fallback.
pub fn set_titlebar_dark(dark: bool) -> i32 {
    let hwnd = flutter_hwnd();
    if hwnd == 0 {
        return 0;
    }
    let value: i32 = if dark { 1 } else { 0 };
    for attribute in [DWMWA_USE_IMMERSIVE_DARK_MODE, 19] {
        let hr = unsafe {
            DwmSetWindowAttribute(
                hwnd,
                attribute,
                &value as *const i32 as *const c_void,
                std::mem::size_of::<i32>() as u32,
            )
        };
        if hr == 0 {
            return 1;
        }
    }
    0
}

unsafe extern "system" fn watcher_proc(
    hwnd: isize,
    msg: u32,
    wparam: usize,
    lparam: isize,
) -> isize {
    match msg {
        // Resolution / colour depth, per-monitor DPI and monitor hot-plug.
        WM_DISPLAYCHANGE | WM_DPICHANGED | WM_DEVICECHANGE => emit_system(),
        // "ImmersiveColorSet" (light/dark), "WindowMetrics" (DPI), accent
        // colour and high-contrast changes all arrive here.
        WM_SETTINGCHANGE | WM_THEMECHANGED | WM_DWMCOLORIZATIONCOLORCHANGED => {
            emit_system()
        }
        WM_DESTROY => return 0,
        _ => {}
    }
    DefWindowProcW(hwnd, msg, wparam, lparam)
}

/// Creates the hidden watcher on the native thread. Must be called from the
/// thread that owns the message loop (see `tray::native_loop`).
pub fn create_watcher() -> isize {
    unsafe {
        let class_name = wide("SunshotSystemWatcher");
        let title = wide("Sunshot System Watcher");
        let wc = WNDCLASSEXW {
            cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
            style: CS_HREDRAW,
            lpfnWndProc: Some(watcher_proc),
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
            WS_EX_TOOLWINDOW,
            class_name.as_ptr(),
            title.as_ptr(),
            WS_POPUP,
            0,
            0,
            1,
            1,
            0,
            0,
            GetModuleHandleW(std::ptr::null()),
            std::ptr::null(),
        );
        if hwnd != 0 {
            ShowWindow(hwnd, SW_HIDE);
        }
        hwnd
    }
}
