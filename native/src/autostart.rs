//! "Launch at startup" for the current Windows user.
//!
//! Implemented as a single `HKCU\Software\Microsoft\Windows\CurrentVersion\Run`
//! value named `Sunshot`. HKCU needs no elevation, works for a portable app,
//! and is the same mechanism Task Manager's "Startup apps" tab displays.
//!
//! The command is built from the executable path supplied by Dart
//! (`Platform.resolvedExecutable`), not from `GetModuleFileNameW(NULL)`: the
//! DLL can also be loaded by the verification scripts / other hosts, and a
//! portable install may be moved to a different folder. Re-applying the
//! setting at every startup refreshes the path after such a move.

use std::ffi::{c_char, CStr};
use std::path::PathBuf;

use windows_sys::Win32::Foundation::{ERROR_FILE_NOT_FOUND, ERROR_SUCCESS};
use windows_sys::Win32::System::Registry::{
    RegCloseKey, RegDeleteValueW, RegOpenKeyExW, RegQueryValueExW, RegSetValueExW, HKEY,
    HKEY_CURRENT_USER, KEY_QUERY_VALUE, KEY_SET_VALUE, REG_SZ,
};

use crate::util::wide;

const RUN_SUBKEY: &str = "Software\\Microsoft\\Windows\\CurrentVersion\\Run";
const VALUE_NAME: &str = "Sunshot";

struct RunKey(HKEY);

impl Drop for RunKey {
    fn drop(&mut self) {
        unsafe { RegCloseKey(self.0) };
    }
}

fn open_run(write: bool) -> Option<RunKey> {
    let desired = KEY_QUERY_VALUE | if write { KEY_SET_VALUE } else { 0 };
    let subkey = wide(RUN_SUBKEY);
    let mut handle: HKEY = 0;
    let status = unsafe {
        RegOpenKeyExW(
            HKEY_CURRENT_USER,
            subkey.as_ptr(),
            0,
            desired,
            &mut handle,
        )
    };
    if status == ERROR_SUCCESS {
        Some(RunKey(handle))
    } else {
        None
    }
}

/// 1 = registered, 0 = absent, -1 = registry unavailable.
pub fn is_enabled() -> i32 {
    let Some(key) = open_run(false) else {
        return -1;
    };
    let name = wide(VALUE_NAME);
    let mut size: u32 = 0;
    let status = unsafe {
        RegQueryValueExW(
            key.0,
            name.as_ptr(),
            std::ptr::null(),
            std::ptr::null_mut(),
            std::ptr::null_mut(),
            &mut size,
        )
    };
    match status {
        ERROR_SUCCESS => 1,
        ERROR_FILE_NOT_FOUND => 0,
        _ => -1,
    }
}

/// Turns an absolute exe path into a quoted Run command. `canonicalize`
/// prepends a `\\?\` prefix which Windows' Run parser does not accept, so it
/// is stripped. Quotes inside the path are rejected rather than escaped.
pub fn command_for(exe: &str) -> Option<String> {
    let trimmed = exe.trim().trim_matches('"');
    if trimmed.is_empty() {
        return None;
    }
    let canonical = std::fs::canonicalize(trimmed).unwrap_or_else(|_| PathBuf::from(trimmed));
    let mut path = canonical.to_string_lossy().into_owned();
    if let Some(stripped) = path.strip_prefix(r"\\?\") {
        path = stripped.to_string();
    }
    path = path.replace('/', "\\");
    if path.is_empty() || path.contains('"') {
        return None;
    }
    Some(format!("\"{path}\""))
}

/// `exe_path` is a NUL-terminated UTF-8 absolute path. Returns 1 on success.
/// Disabling is idempotent (a missing value counts as success).
pub fn set_enabled(enabled: bool, exe_path: *const c_char) -> i32 {
    let Some(key) = open_run(true) else {
        return 0;
    };
    let name = wide(VALUE_NAME);
    if !enabled {
        let status = unsafe { RegDeleteValueW(key.0, name.as_ptr()) };
        return i32::from(status == ERROR_SUCCESS || status == ERROR_FILE_NOT_FOUND);
    }
    if exe_path.is_null() {
        return 0;
    }
    let raw = unsafe { CStr::from_ptr(exe_path) }.to_string_lossy().into_owned();
    let Some(command) = command_for(&raw) else {
        return 0;
    };
    let value = wide(&command);
    // REG_SZ payload is UTF-16 including the terminating NUL.
    let byte_len = (value.len() * std::mem::size_of::<u16>()) as u32;
    let status = unsafe {
        RegSetValueExW(
            key.0,
            name.as_ptr(),
            0,
            REG_SZ,
            value.as_ptr() as *const u8,
            byte_len,
        )
    };
    i32::from(status == ERROR_SUCCESS)
}
