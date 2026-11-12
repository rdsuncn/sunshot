use windows_sys::Win32::Foundation::HWND;
use windows_sys::Win32::UI::WindowsAndMessaging::{
    FindWindowExW, GetWindowThreadProcessId,
};

/// UTF-8 -> NUL terminated UTF-16, for Win32 W APIs.
pub fn wide(text: &str) -> Vec<u16> {
    text.encode_utf16().chain(std::iter::once(0)).collect()
}

/// Escapes a string so it can be embedded in a JSON string literal.
pub fn json_escape(text: &str) -> String {
    let mut out = String::with_capacity(text.len() + 8);
    for ch in text.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => {
                out.push_str(&format!("\\u{:04x}", c as u32));
            }
            c => out.push(c),
        }
    }
    out
}

static FLUTTER_HWND: std::sync::OnceLock<isize> = std::sync::OnceLock::new();

/// The Flutter runner registers the class `FLUTTER_RUNNER_WIN32_WINDOW` and
/// main.cpp creates it with the title `Sunshot`.
///
/// FindWindowW alone is not enough: if two Sunshot instances are running (the
/// tray keeps the old one alive), it returns the *other* process's window and
/// every style / visibility change lands on the wrong instance. Walk the
/// matching windows and keep only the one owned by this process.
pub fn flutter_hwnd() -> HWND {
    if let Some(h) = FLUTTER_HWND.get() {
        return *h;
    }
    let class = wide("FLUTTER_RUNNER_WIN32_WINDOW");
    let title = wide("Sunshot");
    let me = std::process::id();
    let mut after: HWND = 0;
    loop {
        let found = unsafe {
            FindWindowExW(0, after, class.as_ptr(), title.as_ptr())
        };
        if found == 0 {
            return 0;
        }
        let mut pid: u32 = 0;
        unsafe { GetWindowThreadProcessId(found, &mut pid) };
        if pid == me {
            let _ = FLUTTER_HWND.set(found);
            return found;
        }
        after = found;
    }
}
