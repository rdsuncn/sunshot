//! Configurable global hotkeys.
//!
//! `RegisterHotKey(NULL, ...)` binds the hotkey to the **calling thread's**
//! message queue, so registration and unregistration must happen on the tray
//! thread. Dart only updates a shared snapshot via `sunshot_set_hotkeys` and
//! posts `WM_APP+2`; the tray window procedure calls `apply()` from its own
//! message loop.

use std::sync::{Mutex, OnceLock};

use windows_sys::Win32::UI::Input::KeyboardAndMouse::{
    RegisterHotKey, UnregisterHotKey, MOD_NOREPEAT,
};

use crate::tray;
use crate::util::json_escape;
use crate::push_event;

/// Custom message posted to the tray window to trigger re-registration.
pub const APPLY_MESSAGE: u32 = 0x8000 + 2;

/// Three configurable actions plus a fourth fixed slot for PrintScreen
/// (which maps to the same "region" action, see `tray::handle_hotkey`).
pub const SLOT_COUNT: usize = 4;

#[derive(Clone, Copy)]
pub struct RawHotkey {
    pub mods: u32,
    pub vk: u32,
}

impl RawHotkey {
    pub const fn off() -> Self {
        Self { mods: 0, vk: 0 }
    }

    const fn enabled(&self) -> bool {
        self.vk > 0 && self.vk <= 0xFF
    }
}

pub struct HotkeyState {
    pub keys: [RawHotkey; SLOT_COUNT],
    pub labels: [String; 3],
}

impl Default for HotkeyState {
    fn default() -> Self {
        Self {
            keys: [
                RawHotkey { mods: 6, vk: 0x41 }, // Ctrl+Shift+A -> region
                RawHotkey { mods: 6, vk: 0x57 }, // Ctrl+Shift+W -> window
                RawHotkey { mods: 6, vk: 0x53 }, // Ctrl+Shift+S -> full
                RawHotkey { mods: 0, vk: 0x2C }, // PrintScreen  -> region
            ],
            labels: [
                "Ctrl + Shift + A".to_string(),
                "Ctrl + Shift + W".to_string(),
                "Ctrl + Shift + S".to_string(),
            ],
        }
    }
}

static STATE: OnceLock<Mutex<HotkeyState>> = OnceLock::new();

fn state() -> &'static Mutex<HotkeyState> {
    STATE.get_or_init(|| Mutex::new(HotkeyState::default()))
}

/// Dart -> native. Safe to call before the tray thread has created its window:
/// the stored snapshot is applied as soon as that window exists.
pub fn configure(keys: [RawHotkey; SLOT_COUNT], labels: [String; 3]) {
    if let Ok(mut s) = state().lock() {
        s.keys = keys;
        s.labels = labels;
    }
    tray::post_hotkey_apply();
}

/// Full tray menu text for one action, e.g. `区域截图\tCtrl + Shift + A`.
pub fn menu_label(index: usize) -> String {
    const NAMES: [&str; 3] = ["区域截图", "窗口截图", "全屏截图"];
    if index >= 3 {
        return String::new();
    }
    let label = match state().lock() {
        Ok(s) => s.labels[index].clone(),
        Err(_) => String::new(),
    };
    if label.is_empty() || label == "未设置" {
        NAMES[index].to_string()
    } else {
        format!("{}\t{}", NAMES[index], label)
    }
}

/// Short label used in the startup balloon.
pub fn short_label(index: usize) -> String {
    match state().lock() {
        Ok(s) => s.labels[index].clone(),
        Err(_) => String::new(),
    }
}

/// Re-registers all four hotkeys. MUST run on the tray thread.
pub fn apply() {
    let keys = match state().lock() {
        Ok(s) => s.keys,
        Err(_) => return,
    };
    unsafe {
        for id in 1..=SLOT_COUNT as i32 {
            UnregisterHotKey(0, id);
        }
        for (i, k) in keys.iter().enumerate() {
            if !k.enabled() {
                continue;
            }
            let id = (i + 1) as i32;
            let ok = RegisterHotKey(0, id, k.mods | MOD_NOREPEAT, k.vk);
            if ok == 0 {
                let slot = match i {
                    0 => "region",
                    1 => "window",
                    2 => "full",
                    _ => "printscreen",
                };
                let label = if i < 3 {
                    menu_label(i)
                } else {
                    "PrintScreen".to_string()
                };
                push_event(format!(
                    "{{\"type\":\"hotkey_failed\",\"slot\":\"{}\",\"label\":\"{}\"}}",
                    slot,
                    json_escape(&label)
                ));
            }
        }
    }
}
