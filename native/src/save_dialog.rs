//! Native Windows "Save As" dialog used by every Sunshot save action.
//!
//! The capture overlay is a fullscreen, always-on-top window. A common dialog
//! is only a normal window, so with the overlay left in place it is created
//! but completely hidden behind the frozen screenshot. Before opening the
//! dialog we temporarily hide and demote that overlay, and restore it once the
//! dialog closes. A small helper thread also promotes the dialog into the
//! topmost band so it is never buried under another always-on-top window.

use std::mem::zeroed;
use std::sync::atomic::{AtomicBool, Ordering};
use std::thread;
use std::time::Duration;

use windows_sys::Win32::Foundation::{HWND, RECT};
use windows_sys::Win32::UI::Controls::Dialogs::{
    GetSaveFileNameW, OFN_EXPLORER, OFN_HIDEREADONLY, OFN_OVERWRITEPROMPT, OFN_PATHMUSTEXIST,
    OPENFILENAMEW,
};
use windows_sys::Win32::UI::WindowsAndMessaging::{
    BringWindowToTop, FindWindowExW, GetWindowLongPtrW, GetWindowRect, GetWindowThreadProcessId,
    IsWindowVisible, SetForegroundWindow, SetWindowLongPtrW, SetWindowPos, ShowWindow,
    SwitchToThisWindow, GWL_EXSTYLE, SWP_NOACTIVATE, SWP_NOMOVE, SWP_NOSIZE, SWP_SHOWWINDOW,
    SW_HIDE, SW_SHOW, WS_EX_TOPMOST,
};

use crate::util::{flutter_hwnd, wide};

const HWND_NOTOPMOST: isize = -2;
const HWND_TOPMOST: isize = -1;

struct OverlayState {
    hwnd: HWND,
    ex_style: isize,
    rect: RECT,
}

/// Hide only a live, topmost Flutter overlay. The normal launcher is not
/// topmost and must not be touched here.
fn suspend_overlay() -> Option<OverlayState> {
    let hwnd = flutter_hwnd();
    if hwnd == 0 {
        return None;
    }
    unsafe {
        if IsWindowVisible(hwnd) == 0 {
            return None;
        }
        let ex_style = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
        if ex_style as u32 & WS_EX_TOPMOST == 0 {
            return None;
        }
        let mut rect: RECT = zeroed();
        GetWindowRect(hwnd, &mut rect);

        SetWindowLongPtrW(
            hwnd,
            GWL_EXSTYLE,
            (ex_style as u32 & !WS_EX_TOPMOST) as isize,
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
        ShowWindow(hwnd, SW_HIDE);
        Some(OverlayState {
            hwnd,
            ex_style,
            rect,
        })
    }
}

/// Put the frozen capture screen back exactly where it was, including its
/// style bit, geometry and topmost Z order.
fn resume_overlay(state: Option<OverlayState>) {
    let Some(state) = state else {
        return;
    };
    unsafe {
        SetWindowLongPtrW(state.hwnd, GWL_EXSTYLE, state.ex_style);
        SetWindowPos(
            state.hwnd,
            HWND_TOPMOST,
            state.rect.left,
            state.rect.top,
            state.rect.right - state.rect.left,
            state.rect.bottom - state.rect.top,
            SWP_SHOWWINDOW | SWP_NOACTIVATE,
        );
        ShowWindow(state.hwnd, SW_SHOW);
        SetWindowPos(
            state.hwnd,
            HWND_TOPMOST,
            0,
            0,
            0,
            0,
            SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE,
        );
        SetForegroundWindow(state.hwnd);
        BringWindowToTop(state.hwnd);
        SwitchToThisWindow(state.hwnd, 1);
    }
}

/// `GetSaveFileNameW` only shows the dialog a moment after it is created, and
/// the common dialog resets its own Z order during that window. Polling for a
/// few milliseconds is more reliable than a WM_INITDIALOG hook.
fn promote_dialog(stop: &AtomicBool) {
    let class = wide("#32770");
    let title = wide("另存为");
    let me = std::process::id();
    while !stop.load(Ordering::Relaxed) {
        thread::sleep(Duration::from_millis(40));
        unsafe {
            let mut after: HWND = 0;
            loop {
                let hwnd = FindWindowExW(0, after, class.as_ptr(), title.as_ptr());
                if hwnd == 0 {
                    break;
                }
                let mut pid: u32 = 0;
                GetWindowThreadProcessId(hwnd, &mut pid);
                if pid == me && IsWindowVisible(hwnd) != 0 {
                    let ex = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
                    if ex as u32 & WS_EX_TOPMOST == 0 {
                        SetWindowLongPtrW(hwnd, GWL_EXSTYLE, (ex as u32 | WS_EX_TOPMOST) as isize);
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
                    SetForegroundWindow(hwnd);
                    BringWindowToTop(hwnd);
                    SwitchToThisWindow(hwnd, 1);
                }
                after = hwnd;
            }
        }
    }
}

/// Returns the full path chosen by the user, or `None` when cancelled.
pub fn pick(initial_dir: &str, default_name: &str) -> Option<String> {
    // lpstrFile is an in/out buffer: preload the suggested filename so the
    // user only has to pick a folder (or can rename it in place).
    let mut file = vec![0u16; 4096];
    let name = wide(default_name);
    let copy = name.len().saturating_sub(1).min(file.len() - 1);
    file[..copy].copy_from_slice(&name[..copy]);

    let filter = wide("PNG 图片 (*.png)\0*.png\0所有文件 (*.*)\0*.*\0\0");
    let title = wide("另存为");
    let ext = wide("png");
    let dir = if initial_dir.is_empty() {
        Vec::new()
    } else {
        wide(initial_dir)
    };

    let mut ofn: OPENFILENAMEW = unsafe { zeroed() };
    ofn.lStructSize = std::mem::size_of::<OPENFILENAMEW>() as u32;
    ofn.lpstrFilter = filter.as_ptr();
    ofn.lpstrFile = file.as_mut_ptr();
    ofn.nMaxFile = file.len() as u32;
    ofn.lpstrInitialDir = if dir.is_empty() {
        std::ptr::null()
    } else {
        dir.as_ptr()
    };
    ofn.lpstrTitle = title.as_ptr();
    ofn.Flags = OFN_EXPLORER | OFN_HIDEREADONLY | OFN_OVERWRITEPROMPT | OFN_PATHMUSTEXIST;
    ofn.lpstrDefExt = ext.as_ptr();

    let overlay = suspend_overlay();
    let stop = std::sync::Arc::new(AtomicBool::new(false));
    let promoter = thread::spawn({
        let stop = std::sync::Arc::clone(&stop);
        move || promote_dialog(&stop)
    });

    let accepted = unsafe { GetSaveFileNameW(&mut ofn) } != 0;
    stop.store(true, Ordering::Relaxed);
    let _ = promoter.join();
    resume_overlay(overlay);

    if !accepted {
        return None;
    }
    let len = file.iter().position(|&c| c == 0).unwrap_or(file.len());
    Some(String::from_utf16_lossy(&file[..len]))
}
