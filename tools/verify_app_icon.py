#!/usr/bin/env python3
"""Verify that the app icon and the tray icon share one source of truth."""

from __future__ import annotations

import ctypes
import re
import struct
import sys
import zlib
from ctypes import wintypes
from pathlib import Path

import make_app_icon as maker

ROOT = Path(__file__).resolve().parent.parent
ICO = ROOT / "windows" / "runner" / "resources" / "app_icon.ico"
RUST_ICON = ROOT / "native" / "src" / "tray_icon.rs"
TRAY_RS = ROOT / "native" / "src" / "tray.rs"
LIB_RS = ROOT / "native" / "src" / "lib.rs"
RUNNER_RC = ROOT / "windows" / "runner" / "Runner.rc"
RUNNER_CMAKE = ROOT / "windows" / "runner" / "CMakeLists.txt"
WIN32_WINDOW = ROOT / "windows" / "runner" / "win32_window.cpp"
EXE = ROOT / "build" / "windows" / "manual" / "runner" / "sunshot.exe"

N = 32
BLUE = (37, 99, 235)
WHITE = (255, 255, 255)
CORNERS = ((7, 7), (24, 7), (7, 24), (24, 24))
PNG_SIG = b"\x89PNG\r\n\x1a\n"

failures = 0


def check(ok: bool, label: str) -> None:
    global failures
    if ok:
        print(f"PASS {label}")
    else:
        failures += 1
        print(f"FAIL {label}")


def tray_pixel(x: int, y: int) -> tuple[int, int, int, int]:
    inside = 2 <= x < 30 and 2 <= y < 30
    corner = min(abs(x - 2), abs(29 - x)) + min(abs(y - 2), abs(29 - y))
    rounded = inside and (
        corner >= 5
        or any((x - cx) ** 2 + (y - cy) ** 2 <= 36 for cx, cy in CORNERS)
    )
    if not rounded:
        return (0, 0, 0, 0)
    bracket = ((9 <= x <= 23) and y in (10, 21)) or (
        (10 <= y <= 21) and x in (9, 23)
    )
    return (*WHITE, 255) if bracket else (*BLUE, 255)


EXPECTED_RGBA = bytes(
    component for y in range(N) for x in range(N) for component in tray_pixel(x, y)
)
EXPECTED_BGRA = bytes(
    component
    for y in range(N)
    for x in range(N)
    for component in (tray_pixel(x, y)[2], tray_pixel(x, y)[1],
                      tray_pixel(x, y)[0], tray_pixel(x, y)[3])
)


def paeth(a: int, b: int, c: int) -> int:
    p = a + b - c
    pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
    if pa <= pb and pa <= pc:
        return a
    return b if pb <= pc else c


def decode_png(data: bytes) -> tuple[int, int, bytes]:
    if not data.startswith(PNG_SIG):
        raise ValueError("not a PNG")
    pos = 8
    width = height = 0
    idat = bytearray()
    while pos + 8 <= len(data):
        length = struct.unpack_from(">I", data, pos)[0]
        kind = data[pos + 4 : pos + 8]
        payload = data[pos + 8 : pos + 8 + length]
        pos += 12 + length
        if kind == b"IHDR":
            width, height, depth, color, _, _, _ = struct.unpack(">IIBBBBB", payload)
            if depth != 8 or color != 6:
                raise ValueError(f"unexpected PNG format depth={depth} color={color}")
        elif kind == b"IDAT":
            idat.extend(payload)
        elif kind == b"IEND":
            break
    raw = zlib.decompress(bytes(idat))
    stride = width * 4
    rows: list[bytearray] = []
    previous = bytearray(stride)
    offset = 0
    for _ in range(height):
        filter_type = raw[offset]
        offset += 1
        row = bytearray(raw[offset : offset + stride])
        offset += stride
        for i in range(stride):
            left = row[i - 4] if i >= 4 else 0
            up = previous[i]
            upper_left = previous[i - 4] if i >= 4 else 0
            if filter_type == 1:
                row[i] = (row[i] + left) & 0xFF
            elif filter_type == 2:
                row[i] = (row[i] + up) & 0xFF
            elif filter_type == 3:
                row[i] = (row[i] + ((left + up) // 2)) & 0xFF
            elif filter_type == 4:
                row[i] = (row[i] + paeth(left, up, upper_left)) & 0xFF
            elif filter_type != 0:
                raise ValueError(f"unsupported PNG filter {filter_type}")
        rows.append(row)
        previous = row
    return width, height, bytes(b for row in rows for b in row)


def parse_ico() -> dict[int, bytes]:
    data = ICO.read_bytes()
    reserved, kind, count = struct.unpack_from("<HHH", data, 0)
    if reserved != 0 or kind != 1:
        raise ValueError("bad ICO header")
    frames: dict[int, bytes] = {}
    for index in range(count):
        width, height, _, _, planes, bpp, size, offset = struct.unpack_from(
            "<BBBBHHII", data, 6 + 16 * index
        )
        dim = width or 256
        if (height or 256) != dim or planes != 1 or bpp != 32:
            raise ValueError(f"bad ICO frame {dim}")
        w, h, rgba = decode_png(data[offset : offset + size])
        if (w, h) != (dim, dim):
            raise ValueError(f"ICO frame size mismatch {dim} != {w}x{h}")
        frames[dim] = rgba
    return frames


class ICONINFO(ctypes.Structure):
    _fields_ = [
        ("fIcon", wintypes.BOOL),
        ("xHotspot", wintypes.DWORD),
        ("yHotspot", wintypes.DWORD),
        ("hbmMask", wintypes.HBITMAP),
        ("hbmColor", wintypes.HBITMAP),
    ]


class BITMAP(ctypes.Structure):
    _fields_ = [
        ("bmType", ctypes.c_long),
        ("bmWidth", ctypes.c_long),
        ("bmHeight", ctypes.c_long),
        ("bmWidthBytes", ctypes.c_long),
        ("bmPlanes", wintypes.WORD),
        ("bmBitsPixel", wintypes.WORD),
        ("bmBits", ctypes.c_void_p),
    ]


class BITMAPINFOHEADER(ctypes.Structure):
    _fields_ = [
        ("biSize", wintypes.DWORD),
        ("biWidth", ctypes.c_long),
        ("biHeight", ctypes.c_long),
        ("biPlanes", wintypes.WORD),
        ("biBitCount", wintypes.WORD),
        ("biCompression", wintypes.DWORD),
        ("biSizeImage", wintypes.DWORD),
        ("biXPelsPerMeter", ctypes.c_long),
        ("biYPelsPerMeter", ctypes.c_long),
        ("biClrUsed", wintypes.DWORD),
        ("biClrImportant", wintypes.DWORD),
    ]


class BITMAPINFO(ctypes.Structure):
    _fields_ = [("bmiHeader", BITMAPINFOHEADER), ("bmiColors", wintypes.DWORD * 3)]


def extract_exe_icon(exe: Path) -> tuple[int, bytes] | None:
    if not sys.platform.startswith("win"):
        return None
    shell32 = ctypes.WinDLL("shell32", use_last_error=True)
    user32 = ctypes.WinDLL("user32", use_last_error=True)
    gdi32 = ctypes.WinDLL("gdi32", use_last_error=True)
    shell32.ExtractIconExW.argtypes = [
        wintypes.LPCWSTR, ctypes.c_int, ctypes.POINTER(wintypes.HICON),
        ctypes.POINTER(wintypes.HICON), wintypes.UINT,
    ]
    shell32.ExtractIconExW.restype = wintypes.UINT
    user32.GetIconInfo.argtypes = [wintypes.HICON, ctypes.POINTER(ICONINFO)]
    user32.GetIconInfo.restype = wintypes.BOOL
    user32.DestroyIcon.argtypes = [wintypes.HICON]
    gdi32.CreateCompatibleDC.argtypes = [wintypes.HDC]
    gdi32.CreateCompatibleDC.restype = wintypes.HDC
    gdi32.DeleteDC.argtypes = [wintypes.HDC]
    gdi32.GetObjectW.argtypes = [wintypes.HGDIOBJ, ctypes.c_int, ctypes.c_void_p]
    gdi32.GetDIBits.argtypes = [
        wintypes.HDC, wintypes.HBITMAP, wintypes.UINT, wintypes.UINT,
        ctypes.c_void_p, ctypes.POINTER(BITMAPINFO), wintypes.UINT,
    ]
    gdi32.GetDIBits.restype = ctypes.c_int
    gdi32.DeleteObject.argtypes = [wintypes.HGDIOBJ]

    large = (wintypes.HICON * 1)()
    small = (wintypes.HICON * 1)()
    if shell32.ExtractIconExW(str(exe), 0, large, small, 1) == 0:
        return None
    hicon = large[0] or small[0]
    if not hicon:
        return None

    info = ICONINFO()
    if not user32.GetIconInfo(hicon, ctypes.byref(info)) or info.hbmColor == 0:
        user32.DestroyIcon(hicon)
        return None
    bitmap = BITMAP()
    gdi32.GetObjectW(info.hbmColor, ctypes.sizeof(bitmap), ctypes.byref(bitmap))
    width, height = bitmap.bmWidth, bitmap.bmHeight
    if width <= 0 or height <= 0:
        user32.DestroyIcon(hicon)
        return None

    hdc = gdi32.CreateCompatibleDC(0)
    bmi = BITMAPINFO()
    ctypes.memset(ctypes.byref(bmi), 0, ctypes.sizeof(bmi))
    bmi.bmiHeader.biSize = ctypes.sizeof(BITMAPINFOHEADER)
    bmi.bmiHeader.biWidth = width
    bmi.bmiHeader.biHeight = height
    bmi.bmiHeader.biPlanes = 1
    bmi.bmiHeader.biBitCount = 32
    bmi.bmiHeader.biCompression = 0  # BI_RGB
    buffer = (ctypes.c_ubyte * (width * height * 4))()
    gdi32.GetDIBits(
        hdc, info.hbmColor, 0, height, buffer, ctypes.byref(bmi), 0
    )

    rgba = bytearray(width * height * 4)
    for y in range(height):
        src = (height - 1 - y) * width * 4
        dst = y * width * 4
        for x in range(width):
            s, d = src + x * 4, dst + x * 4
            rgba[d] = buffer[s + 2]
            rgba[d + 1] = buffer[s + 1]
            rgba[d + 2] = buffer[s]
            rgba[d + 3] = buffer[s + 3]

    gdi32.DeleteDC(hdc)
    gdi32.DeleteObject(info.hbmColor)
    if info.hbmMask:
        gdi32.DeleteObject(info.hbmMask)
    user32.DestroyIcon(hicon)
    return width, bytes(rgba)


def main() -> int:
    print("--- app icon / tray icon consistency ---")
    check(ICO.exists(), "app_icon.ico exists")
    if not ICO.exists():
        return 1

    expected_ico = maker.ico_bytes(
        [(size, maker.png_bytes(size, maker.render(size))) for size in maker.ICO_SIZES]
    )
    check(ICO.read_bytes() == expected_ico, "app_icon.ico is up to date with generator")
    # rustfmt reflows the generated byte array; compare the token stream so a
    # formatting pass does not look like the icon pixels changed.
    compact = lambda data: re.sub(rb"\s+", b"", data)
    check(compact(RUST_ICON.read_bytes()) == compact(maker.rust_bytes()),
          "tray_icon.rs is up to date with generator")

    try:
        frames = parse_ico()
    except Exception as exc:  # noqa: BLE001
        check(False, f"parse ICO: {exc}")
        return 1

    expected_sizes = {16, 20, 24, 32, 48, 64, 128, 256}
    check(set(frames) == expected_sizes, f"ICO contains all sizes {sorted(expected_sizes)}")
    check(32 in frames and frames[32] == EXPECTED_RGBA,
          "32x32 app icon pixels equal tray icon pixels")

    rust = RUST_ICON.read_text(encoding="utf-8")
    match = re.search(r"TRAY_ICON_BGRA:\s*\[u8;\s*4096\]\s*=\s*\[(.*?)\];", rust, re.S)
    parsed = [int(v) for v in re.findall(r"\d+", match.group(1))] if match else []
    check(bytes(parsed) == EXPECTED_BGRA, "generated Rust tray pixels equal tray icon pixels")
    check("pub const TRAY_ICON_SIZE: usize = 32;" in rust, "Rust declares 32px tray icon")

    check("mod tray_icon;" in LIB_RS.read_text(encoding="utf-8"),
          "native module declares tray_icon")
    tray_source = TRAY_RS.read_text(encoding="utf-8")
    check("TRAY_ICON_BGRA" in tray_source and "TRAY_ICON_SIZE" in tray_source,
          "tray HICON uses generated pixels")
    check("Rounded blue tile" not in tray_source,
          "old procedural tray pixel drawing removed")
    check("resources\\\\app_icon.ico" in RUNNER_RC.read_text(encoding="utf-8"),
          "Runner.rc embeds app_icon.ico")
    cmake = RUNNER_CMAKE.read_text(encoding="utf-8")
    check("OBJECT_DEPENDS" in cmake and "app_icon.ico" in cmake,
          "CMake tracks app_icon.ico as a resource dependency")
    check("IDI_APP_ICON" in WIN32_WINDOW.read_text(encoding="utf-8"),
          "Win32 window class uses IDI_APP_ICON")

    if EXE.exists():
        try:
            extracted = extract_exe_icon(EXE)
        except Exception as exc:  # noqa: BLE001
            check(False, f"extract exe icon: {exc}")
            extracted = None
        if extracted is None:
            check(False, "could not extract icon from delivery exe")
        else:
            dim, rgba = extracted
            source = frames.get(dim)
            check(source is not None, f"exe icon size {dim} exists in ICO")
            if source is not None:
                check(rgba == source, f"delivery exe icon matches ICO {dim}x{dim}")
    else:
        print(f"NOTE {EXE.relative_to(ROOT).as_posix()} not built yet; skipped exe extraction")

    print()
    if failures:
        print(f"{failures} check(s) failed")
        return 1
    print("all checks passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
