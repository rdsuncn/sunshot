//! Clipboard writer.
//!
//! A screenshot is captured in *physical* pixels. On a 200% display that is
//! 2x the size the user selected in logical pixels. Downscaling before putting
//! it on the clipboard throws away exactly the detail that makes small text
//! readable, and paste targets then blow the low-resolution bitmap back up.
//!
//! So the clipboard always receives the full-resolution bitmap. Its DPI is
//! advertised through three complementary channels:
//!
//! * `CF_DIB` / `CF_DIBV5` headers carry `biXPelsPerMeter` / `biYPelsPerMeter`
//!   (= 96 * dpiScale / 0.0254), so DPI-aware targets render it at the size
//!   the user actually selected instead of showing it twice as large.
//! * An explicit `PNG` / `image/png` format carries a lossless PNG with a
//!   `pHYs` chunk holding the same DPI. Chrome, WeCom, WeChat, QQ and most
//!   modern apps prefer this format and get byte-identical pixels.
//! * `CF_BITMAP` stays for legacy targets that only understand DDBs.
//!
//! All formats are set in a single OpenClipboard / EmptyClipboard transaction:
//! a second call would wipe the formats written by the first one.

use std::ffi::c_void;
use std::sync::atomic::{AtomicBool, Ordering};

use windows_sys::Win32::Graphics::Gdi::{
    CreateDIBitmap, DeleteObject, GetDC, ReleaseDC, BITMAPINFO, BITMAPINFOHEADER, BI_RGB, CBM_INIT,
    DIB_RGB_COLORS,
};
use windows_sys::Win32::System::DataExchange::{
    CloseClipboard, EmptyClipboard, OpenClipboard, RegisterClipboardFormatW, SetClipboardData,
};
use windows_sys::Win32::System::Memory::{
    GlobalAlloc, GlobalFree, GlobalLock, GlobalUnlock, GMEM_MOVEABLE,
};

use crate::util::wide;

// Defined in Win32_System_Ole; keeping them local avoids pulling in that module.
const CF_BITMAP: u32 = 2;
const CF_DIB: u32 = 8;
const CF_DIBV5: u32 = 17;
/// 'sRGB' as a little-endian FOURCC (LCS_sRGB).
const LCS_SRGB: u32 = 0x7352_4742;
/// LCS_GM_IMAGES: perceptual intent, appropriate for photos / screenshots.
const LCS_GM_IMAGES: u32 = 4;

/// Shared by the toolbar copy (Dart) and the pinned-window context menu
/// (Rust), so both always produce the same quality / size trade-off.
static FULL_RESOLUTION: AtomicBool = AtomicBool::new(true);

pub fn set_full_resolution(value: bool) {
    FULL_RESOLUTION.store(value, Ordering::Relaxed);
}

pub fn full_resolution() -> bool {
    FULL_RESOLUTION.load(Ordering::Relaxed)
}

/// 96 DPI == 3779.5276 pixels per meter. `dpi_scale` is 2.0 at 200% scaling.
fn pixels_per_meter(dpi_scale: f64) -> i32 {
    let scale = if dpi_scale.is_finite() {
        dpi_scale.clamp(0.25, 16.0)
    } else {
        1.0
    };
    ((96.0 * scale / 0.0254).round() as i64).clamp(1, i32::MAX as i64) as i32
}

fn put_u16(b: &mut [u8], o: usize, v: u16) {
    b[o..o + 2].copy_from_slice(&v.to_le_bytes());
}
fn put_u32(b: &mut [u8], o: usize, v: u32) {
    b[o..o + 4].copy_from_slice(&v.to_le_bytes());
}
fn put_i32(b: &mut [u8], o: usize, v: i32) {
    b[o..o + 4].copy_from_slice(&v.to_le_bytes());
}

/// BITMAPINFOHEADER (40 bytes), 32bpp BI_RGB, bottom-up, with DPI metadata.
fn dib_header(w: i32, h: i32, ppm: i32) -> [u8; 40] {
    let mut b = [0u8; 40];
    put_u32(&mut b, 0, 40);
    put_i32(&mut b, 4, w);
    put_i32(&mut b, 8, h);
    put_u16(&mut b, 12, 1); // biPlanes
    put_u16(&mut b, 14, 32); // biBitCount
                             // 16: biCompression = BI_RGB(0); 20: biSizeImage = 0
    put_i32(&mut b, 24, ppm);
    put_i32(&mut b, 28, ppm);
    // 32: biClrUsed = 0; 36: biClrImportant = 0
    b
}

/// BITMAPV5HEADER (124 bytes): same DPI plus an explicit sRGB colour space,
/// which lets Office / GIMP avoid an implicit (and lossy) palette conversion.
fn dib5_header(w: i32, h: i32, ppm: i32) -> [u8; 124] {
    let mut b = [0u8; 124];
    put_u32(&mut b, 0, 124);
    put_i32(&mut b, 4, w);
    put_i32(&mut b, 8, h);
    put_u16(&mut b, 12, 1);
    put_u16(&mut b, 14, 32);
    // 16: BI_RGB; 20: biSizeImage; 40..52: channel masks (unused for BI_RGB)
    put_i32(&mut b, 24, ppm);
    put_i32(&mut b, 28, ppm);
    put_u32(&mut b, 56, LCS_SRGB); // bV5CSType
                                   // 60..96: endpoints (zeroed, ignored for sRGB); 96..108: gamma (zeroed)
    put_u32(&mut b, 108, LCS_GM_IMAGES); // bV5Intent
    b
}

/// Straight RGBA (top-down) -> BGRA (bottom-up). The 4th byte of a 32bpp
/// BI_RGB DIB is reserved, not alpha, so it is forced to 255; treating it as
/// alpha made some paste targets render the whole image transparent.
fn bgra_bottom_up(rgba: &[u8], w: usize, h: usize) -> Vec<u8> {
    let row = w * 4;
    let mut out = vec![0u8; row * h];
    for y in 0..h {
        let src = (h - 1 - y) * row;
        let dst = y * row;
        for x in 0..w {
            let s = src + x * 4;
            let d = dst + x * 4;
            out[d] = rgba[s + 2]; // B
            out[d + 1] = rgba[s + 1]; // G
            out[d + 2] = rgba[s]; // R
            out[d + 3] = 255;
        }
    }
    out
}

/// Allocates a movable HGLOBAL and fills it. On success ownership is still
/// ours until SetClipboardData takes it.
unsafe fn alloc_global(bytes: &[u8]) -> isize {
    if bytes.is_empty() {
        return 0;
    }
    let handle = GlobalAlloc(GMEM_MOVEABLE, bytes.len());
    if handle == 0 {
        return 0;
    }
    let base = GlobalLock(handle) as *mut u8;
    if base.is_null() {
        GlobalFree(handle);
        return 0;
    }
    std::ptr::copy_nonoverlapping(bytes.as_ptr(), base, bytes.len());
    GlobalUnlock(handle);
    handle
}

/// Transfers an HGLOBAL to the clipboard, freeing it if the transfer failed.
unsafe fn put_global(format: u32, handle: isize) -> bool {
    if handle == 0 {
        return false;
    }
    if SetClipboardData(format, handle) != 0 {
        true
    } else {
        GlobalFree(handle);
        false
    }
}

unsafe fn put_bitmap(format: u32, handle: isize) -> bool {
    if handle == 0 {
        return false;
    }
    if SetClipboardData(format, handle) != 0 {
        true
    } else {
        DeleteObject(handle);
        false
    }
}

/// Places a full-resolution image on the clipboard.
///
/// `rgba` is straight RGBA8888 in physical pixels. `png` is optional lossless
/// PNG bytes for the same image (ideally with a matching `pHYs` chunk).
/// `dpi_scale` is the physical->logical DPI factor (2.0 at 200% scaling);
/// pass 1.0 when the bitmap has already been normalised to logical pixels.
pub fn copy_image(
    rgba: &[u8],
    width: i32,
    height: i32,
    png: Option<&[u8]>,
    dpi_scale: f64,
) -> bool {
    if width <= 0 || height <= 0 {
        return false;
    }
    let w = width as usize;
    let h = height as usize;
    let Some(pixel_bytes) = w.checked_mul(h).and_then(|n| n.checked_mul(4)) else {
        return false;
    };
    if rgba.len() < pixel_bytes {
        return false;
    }

    let ppm = pixels_per_meter(dpi_scale);
    let pixels = bgra_bottom_up(rgba, w, h);

    let mut dib = Vec::with_capacity(40 + pixels.len());
    dib.extend_from_slice(&dib_header(width, height, ppm));
    dib.extend_from_slice(&pixels);

    let mut dib5 = Vec::with_capacity(124 + pixels.len());
    dib5.extend_from_slice(&dib5_header(width, height, ppm));
    dib5.extend_from_slice(&pixels);

    unsafe {
        let h_dib = alloc_global(&dib);
        let h_dib5 = alloc_global(&dib5);

        // Legacy DDB. Built from the very same DIB bytes, so no colour-depth
        // conversion happens before the clipboard sees it.
        let header = BITMAPINFOHEADER {
            biSize: 40,
            biWidth: width,
            biHeight: height,
            biPlanes: 1,
            biBitCount: 32,
            biCompression: BI_RGB as u32,
            biSizeImage: 0,
            biXPelsPerMeter: ppm,
            biYPelsPerMeter: ppm,
            biClrUsed: 0,
            biClrImportant: 0,
        };
        let mut bmi: BITMAPINFO = std::mem::zeroed();
        bmi.bmiHeader = header;
        let screen_dc = GetDC(0);
        let hbitmap = CreateDIBitmap(
            screen_dc,
            &header as *const BITMAPINFOHEADER,
            CBM_INIT as u32,
            pixels.as_ptr() as *const c_void,
            &bmi as *const BITMAPINFO,
            DIB_RGB_COLORS,
        );
        if screen_dc != 0 {
            ReleaseDC(0, screen_dc);
        }

        // Each format needs its own HGLOBAL: after SetClipboardData the system
        // owns the handle and will free it, so sharing one would double-free.
        let mut png_handles: Vec<(u32, isize)> = Vec::new();
        if let Some(bytes) = png {
            if bytes.len() > 8 {
                for name in ["PNG", "image/png"] {
                    let wide_name = wide(name);
                    let fmt = RegisterClipboardFormatW(wide_name.as_ptr());
                    if fmt == 0 {
                        continue;
                    }
                    let handle = alloc_global(bytes);
                    if handle != 0 {
                        png_handles.push((fmt, handle));
                    }
                }
            }
        }

        // The clipboard is a shared resource; retry briefly if another app owns it.
        let mut opened = false;
        for _ in 0..12 {
            if OpenClipboard(0) != 0 {
                opened = true;
                break;
            }
            std::thread::sleep(std::time::Duration::from_millis(20));
        }
        if !opened {
            if h_dib != 0 {
                GlobalFree(h_dib);
            }
            if h_dib5 != 0 {
                GlobalFree(h_dib5);
            }
            for (_, handle) in png_handles {
                GlobalFree(handle);
            }
            if hbitmap != 0 {
                DeleteObject(hbitmap);
            }
            return false;
        }

        EmptyClipboard();
        let dib_ok = put_global(CF_DIB, h_dib);
        let _ = put_global(CF_DIBV5, h_dib5);
        for (fmt, handle) in png_handles {
            let _ = put_global(fmt, handle);
        }
        let _ = put_bitmap(CF_BITMAP, hbitmap);
        CloseClipboard();
        dib_ok
    }
}

/// Backwards-compatible entry point used by the old FFI export.
pub fn copy_rgba(rgba: &[u8], width: i32, height: i32) -> bool {
    copy_image(rgba, width, height, None, 1.0)
}
