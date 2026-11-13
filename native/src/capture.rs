use std::ffi::c_void;

use windows_sys::Win32::Foundation::{HWND, LPARAM, RECT};
use windows_sys::Win32::Graphics::Dwm::{
    DwmGetWindowAttribute, DWMWA_CLOAKED, DWMWA_EXTENDED_FRAME_BOUNDS,
};
use windows_sys::Win32::Graphics::Gdi::{
    BitBlt, CreateCompatibleBitmap, CreateCompatibleDC, DeleteDC, DeleteObject,
    EnumDisplayMonitors, GetDC, GetDIBits, GetDeviceCaps, ReleaseDC, SelectObject,
    BI_RGB, BITMAPINFO, BITMAPINFOHEADER, CAPTUREBLT, DIB_RGB_COLORS, HDC, HMONITOR,
    LOGPIXELSX, SRCCOPY,
};
use windows_sys::Win32::UI::HiDpi::{GetDpiForMonitor, MDT_EFFECTIVE_DPI};
use windows_sys::Win32::UI::WindowsAndMessaging::{
    EnumWindows, GetClassNameW, GetSystemMetrics, GetWindowLongPtrW, GetWindowRect,
    GetWindowTextW, IsIconic, IsWindowVisible, GWL_EXSTYLE, SM_CMONITORS,
    SM_CXVIRTUALSCREEN, SM_CYVIRTUALSCREEN, SM_XVIRTUALSCREEN, SM_YVIRTUALSCREEN,
    WS_EX_TOOLWINDOW,
};

use crate::util::json_escape;

/// Primary display's physical->logical DPI factor (2.0 at 200%).
/// Called on every poll and whenever a display change is reported, so the
/// cached launcher geometry can be rescaled without restarting the process.
pub fn primary_dpr() -> f64 {
    unsafe {
        let dc = GetDC(0);
        let dpi = if dc == 0 {
            96
        } else {
            GetDeviceCaps(dc, LOGPIXELSX)
        };
        if dc != 0 {
            ReleaseDC(0, dc);
        }
        ((dpi.max(48) as f64) / 96.0).max(1.0)
    }
}

unsafe extern "system" fn monitor_proc(
    hmonitor: HMONITOR,
    _hdc: HDC,
    rect: *mut RECT,
    data: LPARAM,
) -> i32 {
    if rect.is_null() {
        return 1;
    }
    let list = &mut *(data as *mut Vec<String>);
    let r = &*rect;
    let mut dpi_x = 0u32;
    let mut dpi_y = 0u32;
    let dpi = if GetDpiForMonitor(
        hmonitor,
        MDT_EFFECTIVE_DPI,
        &mut dpi_x,
        &mut dpi_y,
    ) == 0
    {
        dpi_x
    } else {
        96
    };
    list.push(format!(
        "{},{},{},{},{}",
        r.left, r.top, r.right, r.bottom, dpi
    ));
    1
}

/// Fingerprint of the current monitor layout: count, every monitor rectangle
/// and every monitor's effective DPI. A secondary monitor's scaling change
/// leaves the virtual bounds untouched, so bounds alone are not enough to
/// detect "the DPI changed" on a mixed-DPI desktop.
pub fn display_signature() -> String {
    let mut monitors: Vec<String> = Vec::new();
    unsafe {
        EnumDisplayMonitors(
            0,
            std::ptr::null(),
            Some(monitor_proc),
            &mut monitors as *mut _ as LPARAM,
        );
    }
    monitors.sort();
    let count = unsafe { GetSystemMetrics(SM_CMONITORS) };
    format!("{}/{}", count, monitors.join(";"))
}

pub fn screen_info_json() -> String {
    unsafe {
        let x = GetSystemMetrics(SM_XVIRTUALSCREEN);
        let y = GetSystemMetrics(SM_YVIRTUALSCREEN);
        let w = GetSystemMetrics(SM_CXVIRTUALSCREEN);
        let h = GetSystemMetrics(SM_CYVIRTUALSCREEN);

        // The runner declares PerMonitorV2 DPI awareness, so GetSystemMetrics
        // and BitBlt both operate in *physical* pixels. Flutter lays out the
        // overlay in logical pixels, so on a 200% display a 400x300 logical
        // selection becomes an 800x600 captured bitmap. Report the exact
        // physical->logical factor so every exported image can be normalised
        // back to the size the user actually selected.
        let dpr = primary_dpr();
        let sig = display_signature();

        format!(
            "{{\"x\":{},\"y\":{},\"w\":{},\"h\":{},\"dpr\":{:.4},\"sig\":\"{}\"}}",
            x,
            y,
            w.max(1),
            h.max(1),
            dpr,
            json_escape(&sig)
        )
    }
}

/// Grabs a rectangle of the virtual desktop as straight RGBA8888 (top-down).
pub fn capture_rect(x: i32, y: i32, w: i32, h: i32) -> Option<Vec<u8>> {
    if w <= 0 || h <= 0 || w > 20000 || h > 20000 {
        return None;
    }
    let pixels = (w as usize).checked_mul(h as usize)?.checked_mul(4)?;

    unsafe {
        let screen_dc = GetDC(0);
        if screen_dc == 0 {
            return None;
        }
        let mem_dc = CreateCompatibleDC(screen_dc);
        let bitmap = CreateCompatibleBitmap(screen_dc, w, h);
        if mem_dc == 0 || bitmap == 0 {
            if bitmap != 0 {
                DeleteObject(bitmap);
            }
            if mem_dc != 0 {
                DeleteDC(mem_dc);
            }
            ReleaseDC(0, screen_dc);
            return None;
        }
        let old = SelectObject(mem_dc, bitmap);
        // CAPTUREBLT includes layered / DirectComposition windows.
        BitBlt(mem_dc, 0, 0, w, h, screen_dc, x, y, SRCCOPY | CAPTUREBLT);

        let mut bmi: BITMAPINFO = std::mem::zeroed();
        bmi.bmiHeader = BITMAPINFOHEADER {
            biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
            biWidth: w,
            biHeight: -h, // negative => top-down rows
            biPlanes: 1,
            biBitCount: 32,
            biCompression: BI_RGB as u32,
            biSizeImage: 0,
            biXPelsPerMeter: 0,
            biYPelsPerMeter: 0,
            biClrUsed: 0,
            biClrImportant: 0,
        };

        let mut buf = vec![0u8; pixels];
        let ok = GetDIBits(
            mem_dc,
            bitmap,
            0,
            h as u32,
            buf.as_mut_ptr() as *mut c_void,
            &mut bmi,
            DIB_RGB_COLORS,
        );

        SelectObject(mem_dc, old);
        DeleteObject(bitmap);
        DeleteDC(mem_dc);
        ReleaseDC(0, screen_dc);

        if ok == 0 {
            return None;
        }
        // GDI gives us BGRA (alpha undefined for BI_RGB). Normalise to RGBA.
        for px in buf.chunks_exact_mut(4) {
            px.swap(0, 2);
            px[3] = 255;
        }
        Some(buf)
    }
}

struct WindowInfo {
    hwnd: isize,
    title: String,
    class: String,
    rect: RECT,
}

unsafe extern "system" fn enum_windows_proc(hwnd: HWND, lparam: LPARAM) -> i32 {
    let list = &mut *(lparam as *mut Vec<WindowInfo>);

    if IsWindowVisible(hwnd) == 0 || IsIconic(hwnd) != 0 {
        return 1;
    }

    let ex_style = GetWindowLongPtrW(hwnd, GWL_EXSTYLE) as u32;
    if ex_style & WS_EX_TOOLWINDOW != 0 {
        return 1;
    }

    // Skip cloaked (UWP / virtual desktop) windows.
    let mut cloaked: u32 = 0;
    let hr = DwmGetWindowAttribute(
        hwnd,
        DWMWA_CLOAKED,
        &mut cloaked as *mut _ as *mut c_void,
        std::mem::size_of::<u32>() as u32,
    );
    if hr == 0 && cloaked != 0 {
        return 1;
    }

    let mut title_buf = [0u16; 512];
    let title_len =
        GetWindowTextW(hwnd, title_buf.as_mut_ptr(), title_buf.len() as i32);
    let title = if title_len > 0 {
        String::from_utf16_lossy(&title_buf[..title_len as usize])
    } else {
        String::new()
    };
    if title.trim().is_empty() {
        return 1;
    }

    let mut class_buf = [0u16; 256];
    let class_len =
        GetClassNameW(hwnd, class_buf.as_mut_ptr(), class_buf.len() as i32);
    let class = if class_len > 0 {
        String::from_utf16_lossy(&class_buf[..class_len as usize])
    } else {
        String::new()
    };

    // The selection overlay itself and our own main window must not be pickable.
    if class.contains("FLUTTER_RUNNER") || title.eq_ignore_ascii_case("Sunshot") {
        return 1;
    }

    let mut rect: RECT = std::mem::zeroed();
    let hr = DwmGetWindowAttribute(
        hwnd,
        DWMWA_EXTENDED_FRAME_BOUNDS,
        &mut rect as *mut _ as *mut c_void,
        std::mem::size_of::<RECT>() as u32,
    );
    if hr != 0 && GetWindowRect(hwnd, &mut rect) == 0 {
        return 1;
    }
    let width = rect.right - rect.left;
    let height = rect.bottom - rect.top;
    if width < 32 || height < 32 {
        return 1;
    }
    if title == "Program Manager" || class == "Progman" || class == "WorkerW" {
        return 1;
    }

    list.push(WindowInfo {
        hwnd,
        title,
        class,
        rect,
    });
    1
}

pub fn enum_windows_json() -> String {
    let mut list: Vec<WindowInfo> = Vec::new();
    unsafe {
        EnumWindows(
            Some(enum_windows_proc),
            &mut list as *mut _ as LPARAM,
        );
    }
    // EnumWindows returns top-most first; keep that natural z-order.
    let mut out = String::from("[");
    for (i, w) in list.iter().enumerate() {
        if i > 0 {
            out.push(',');
        }
        out.push_str(&format!(
            "{{\"hwnd\":{},\"title\":\"{}\",\"class\":\"{}\",\"l\":{},\"t\":{},\"r\":{},\"b\":{}}}",
            w.hwnd,
            json_escape(&w.title),
            json_escape(&w.class),
            w.rect.left,
            w.rect.top,
            w.rect.right,
            w.rect.bottom
        ));
    }
    out.push(']');
    out
}
