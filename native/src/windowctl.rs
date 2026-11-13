use std::sync::{Mutex, OnceLock};

use windows_sys::Win32::Foundation::RECT;
use windows_sys::Win32::UI::WindowsAndMessaging::{
    BringWindowToTop, GetWindowLongPtrW, GetWindowRect, SetForegroundWindow,
    SetWindowLongPtrW, SetWindowPos, ShowWindow, SwitchToThisWindow, GWL_EXSTYLE, GWL_STYLE,
    HWND_TOPMOST, SW_HIDE, SW_SHOW, SWP_FRAMECHANGED,
    SWP_NOACTIVATE, SWP_NOMOVE, SWP_NOSIZE, SWP_SHOWWINDOW, WS_CAPTION,
    WS_EX_TOOLWINDOW, WS_EX_TOPMOST, WS_MAXIMIZEBOX, WS_MINIMIZEBOX, WS_POPUP, WS_SYSMENU,
    WS_THICKFRAME,
};

use crate::util::flutter_hwnd;

const HWND_NOTOPMOST: isize = -2;

struct SavedState {
    style: isize,
    ex_style: isize,
    /// Launcher geometry in physical pixels at the DPI that was active when
    /// we entered overlay mode. `show_normal()` restores this rectangle.
    rect: RECT,
    /// Same rectangle in DPI-independent logical pixels, so a display/DPI
    /// change can recompute `rect` instead of restoring a stale, wrongly
    /// sized launcher (the old reason a restart was needed).
    logical: (f64, f64, f64, f64),
}

static SAVED: OnceLock<Mutex<Option<SavedState>>> = OnceLock::new();

fn saved() -> &'static Mutex<Option<SavedState>> {
    SAVED.get_or_init(|| Mutex::new(None))
}

fn remember_if_needed(hwnd: isize) {
    unsafe {
        let mut slot = saved().lock().unwrap();
        if slot.is_none() {
            let mut rect: RECT = std::mem::zeroed();
            GetWindowRect(hwnd, &mut rect);
            let dpr = crate::capture::primary_dpr();
            *slot = Some(SavedState {
                style: GetWindowLongPtrW(hwnd, GWL_STYLE),
                ex_style: GetWindowLongPtrW(hwnd, GWL_EXSTYLE),
                rect,
                logical: (
                    rect.left as f64 / dpr,
                    rect.top as f64 / dpr,
                    rect.right as f64 / dpr,
                    rect.bottom as f64 / dpr,
                ),
            });
        }
    }
}

/// Called whenever the virtual desktop resolution, monitor layout or DPI
/// changes. Re-scales the cached launcher rectangle to the new DPI so the
/// next "show main window" restores a correctly sized window. The overlay
/// itself is re-created by the Dart side with fresh physical bounds.
pub fn on_display_change() {
    let dpr = crate::capture::primary_dpr();
    if let Ok(mut slot) = saved().lock() {
        if let Some(state) = slot.as_mut() {
            let (l, t, r, b) = state.logical;
            state.rect = RECT {
                left: (l * dpr).round() as i32,
                top: (t * dpr).round() as i32,
                right: (r * dpr).round() as i32,
                bottom: (b * dpr).round() as i32,
            };
        }
    }
}

/// Windows restricts SetForegroundWindow; SwitchToThisWindow is the pragmatic
/// way to reliably steal focus for a fullscreen capture overlay.
unsafe fn force_foreground(hwnd: isize) {
    SetForegroundWindow(hwnd);
    BringWindowToTop(hwnd);
    SwitchToThisWindow(hwnd, 1);
}

fn restore_style(hwnd: isize) -> Option<RECT> {
    let slot = saved().lock().unwrap();
    let state = slot.as_ref()?;
    unsafe {
        SetWindowLongPtrW(hwnd, GWL_STYLE, state.style);
        SetWindowLongPtrW(hwnd, GWL_EXSTYLE, state.ex_style);
        let r = state.rect;
        SetWindowPos(
            hwnd,
            HWND_NOTOPMOST,
            r.left,
            r.top,
            r.right - r.left,
            r.bottom - r.top,
            SWP_FRAMECHANGED | SWP_NOACTIVATE,
        );
        Some(r)
    }
}

/// Hides the launcher AND removes it from the topmost band. A hidden
/// WS_EX_TOPMOST window still owns a slot there; Windows can re-insert it
/// above a pinned image on the next Z-order reshuffle (which happens as soon
/// as the foreground window changes after the overlay closes).
unsafe fn hide_and_demote(hwnd: isize) {
    ShowWindow(hwnd, SW_HIDE);
    let ex = GetWindowLongPtrW(hwnd, GWL_EXSTYLE) as u32;
    SetWindowLongPtrW(hwnd, GWL_EXSTYLE, (ex & !WS_EX_TOPMOST) as isize);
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

pub fn overlay_mode(on: bool, x: i32, y: i32, w: i32, h: i32) -> i32 {
    let hwnd = flutter_hwnd();
    if hwnd == 0 {
        return 0;
    }
    unsafe {
        if on {
            remember_if_needed(hwnd);
            let style = GetWindowLongPtrW(hwnd, GWL_STYLE) as u32;
            let decorations = WS_CAPTION
                | WS_THICKFRAME
                | WS_SYSMENU
                | WS_MINIMIZEBOX
                | WS_MAXIMIZEBOX;
            let frameless = (style & !decorations) | WS_POPUP;
            SetWindowLongPtrW(hwnd, GWL_STYLE, frameless as isize);

            let ex_style = GetWindowLongPtrW(hwnd, GWL_EXSTYLE) as u32;
            SetWindowLongPtrW(hwnd, GWL_EXSTYLE, (ex_style | WS_EX_TOOLWINDOW) as isize);

            SetWindowPos(
                hwnd,
                HWND_TOPMOST,
                x,
                y,
                w,
                h,
                SWP_FRAMECHANGED | SWP_SHOWWINDOW,
            );
            ShowWindow(hwnd, SW_SHOW);
            force_foreground(hwnd);
            // Other always-on-top windows (or a leftover overlay from an
            // earlier instance) can rank above us inside the topmost band.
            // Re-assert both the style bit and the Z position so the frozen
            // desktop really covers every window on screen.
            let ex = GetWindowLongPtrW(hwnd, GWL_EXSTYLE) as u32;
            SetWindowLongPtrW(hwnd, GWL_EXSTYLE, (ex | WS_EX_TOPMOST) as isize);
            SetWindowPos(
                hwnd,
                HWND_TOPMOST,
                0,
                0,
                0,
                0,
                SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE,
            );
        } else {
            // Leave the window hidden in its overlay geometry. Restoring the
            // decorated style + original rect here repaints the *default*
            // launcher window for a frame (and can even bring it back) right
            // after the user pins an image. show_normal()/activate() restore
            // the saved style when the launcher is actually opened again.
            hide_and_demote(hwnd);
        }
    }
    1
}

pub fn hide() -> i32 {
    let hwnd = flutter_hwnd();
    if hwnd == 0 {
        return 0;
    }
    unsafe {
        hide_and_demote(hwnd);
    }
    1
}

pub fn show_normal() -> i32 {
    let hwnd = flutter_hwnd();
    if hwnd == 0 {
        return 0;
    }
    unsafe {
        restore_style(hwnd);
        ShowWindow(hwnd, SW_SHOW);
        force_foreground(hwnd);
    }
    1
}

pub fn activate() -> i32 {
    let hwnd = flutter_hwnd();
    if hwnd == 0 {
        return 0;
    }
    unsafe {
        // The overlay exit path leaves the window frameless and hidden, so
        // restore the normal decorations before showing it again.
        restore_style(hwnd);
        ShowWindow(hwnd, SW_SHOW);
        SetWindowPos(
            hwnd,
            HWND_TOPMOST,
            0,
            0,
            0,
            0,
            SWP_NOMOVE | SWP_NOSIZE | SWP_SHOWWINDOW | SWP_NOACTIVATE,
        );
        SetWindowPos(
            hwnd,
            HWND_NOTOPMOST,
            0,
            0,
            0,
            0,
            SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE,
        );
        force_foreground(hwnd);
    }
    1
}
