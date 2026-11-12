//! Sunshot native backend (Win32).
//!
//! Exposes a plain C ABI so that the Flutter side can use `dart:ffi`
//! without any code generator. All Win32 windows owned by this library live
//! on a single background thread which also owns the message loop.

mod capture;
mod clipboard;
mod pinwin;
mod tray;
mod util;
mod windowctl;

use std::collections::VecDeque;
use std::ffi::{c_char, CString};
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

/// JSON: {"x":..,"y":..,"w":..,"h":..,"dpr":..} describing the virtual screen.
#[no_mangle]
pub extern "C" fn sunshot_screen_info() -> *mut c_char {
    into_cstring(capture::screen_info_json())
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
            drop(Vec::from_raw_parts(boxed.data, boxed.len as usize, boxed.len as usize));
        }
    }
}

/// Legacy entry point: puts an RGBA8888 bitmap on the clipboard at 96 DPI.
/// Kept for callers that only have raw pixels; new code uses
/// `sunshot_copy_image`, which also publishes a lossless PNG and DPI metadata.
#[no_mangle]
pub extern "C" fn sunshot_copy_rgba(
    data: *const u8,
    len: u64,
    width: i32,
    height: i32,
) -> i32 {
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
