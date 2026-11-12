"""Regression check for Sunshot's clipboard writer.

    python tools/verify_clipboard.py [--dll PATH]

Loads sunshot_native.dll directly (no GUI needed), calls sunshot_copy_image
with a full-resolution test bitmap, then reads the real Windows clipboard and
verifies:

  * CF_DIB / CF_DIBV5 keep the original physical dimensions (no downscale)
  * every pixel is byte-identical to the source after RGBA -> BGRA conversion
  * the DIB headers advertise 192 DPI at 200% scaling (7559 px/m)
  * registered "PNG" / "image/png" formats carry the lossless PNG verbatim
  * CF_BITMAP is still published for legacy paste targets
  * the Dart-generated PNG from tools/verify_png_dpi.dart has valid CRCs and
    a matching pHYs chunk (cross-checked with Python's zlib.crc32)

NOTE: this overwrites the current clipboard contents with a test pattern.
"""

import argparse
import ctypes
import os
import struct
import sys
import zlib

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_DLL = os.path.join(
    ROOT, "build", "windows", "manual", "runner", "sunshot_native.dll"
)
FALLBACK_DLL = os.path.join(ROOT, "native", "target", "release", "sunshot_native.dll")

CF_BITMAP = 2
CF_DIB = 8
CF_DIBV5 = 17
PPM_96 = 3780
PPM_192 = 7559
LCS_SRGB = 0x73524742

user32 = ctypes.WinDLL("user32", use_last_error=True)
kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
user32.OpenClipboard.argtypes = [ctypes.c_void_p]
user32.OpenClipboard.restype = ctypes.c_int
user32.CloseClipboard.argtypes = []
user32.CloseClipboard.restype = ctypes.c_int
user32.GetClipboardData.argtypes = [ctypes.c_uint32]
user32.GetClipboardData.restype = ctypes.c_void_p
user32.EnumClipboardFormats.argtypes = [ctypes.c_uint32]
user32.EnumClipboardFormats.restype = ctypes.c_uint32
user32.GetClipboardFormatNameW.argtypes = [
    ctypes.c_uint32,
    ctypes.c_wchar_p,
    ctypes.c_int,
]
user32.GetClipboardFormatNameW.restype = ctypes.c_int
user32.IsClipboardFormatAvailable.argtypes = [ctypes.c_uint32]
user32.IsClipboardFormatAvailable.restype = ctypes.c_int
kernel32.GlobalLock.argtypes = [ctypes.c_void_p]
kernel32.GlobalLock.restype = ctypes.c_void_p
kernel32.GlobalUnlock.argtypes = [ctypes.c_void_p]
kernel32.GlobalUnlock.restype = ctypes.c_int
kernel32.GlobalSize.argtypes = [ctypes.c_void_p]
kernel32.GlobalSize.restype = ctypes.c_size_t


def check(ok, message):
    print(("PASS: " if ok else "FAIL: ") + message)
    if not ok:
        raise AssertionError(message)


def open_clipboard(label):
    # Clipboard listeners (cloud sync, IM apps) can hold it briefly right
    # after it changes. Retry exactly like the native writer does.
    import time

    for _ in range(40):
        if user32.OpenClipboard(None) != 0:
            return
        time.sleep(0.05)
    check(False, label)


def png_chunk(kind, data):
    return (
        struct.pack(">I", len(data))
        + kind
        + data
        + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
    )


def make_png(width, height, rgba, ppm):
    signature = b"\x89PNG\r\n\x1a\n"
    ihdr = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
    raw = bytearray()
    for y in range(height):
        raw.append(0)  # filter: none
        raw.extend(rgba[y * width * 4 : (y + 1) * width * 4])
    return (
        signature
        + png_chunk(b"IHDR", ihdr)
        + png_chunk(b"pHYs", struct.pack(">IIB", ppm, ppm, 1))
        + png_chunk(b"IDAT", zlib.compress(bytes(raw), 9))
        + png_chunk(b"IEND", b"")
    )


def parse_png(data):
    check(data[:8] == b"\x89PNG\r\n\x1a\n", "PNG signature")
    chunks = []
    offset = 8
    while offset + 12 <= len(data):
        length = struct.unpack_from(">I", data, offset)[0]
        kind = data[offset + 4 : offset + 8]
        payload = data[offset + 8 : offset + 8 + length]
        stored = struct.unpack_from(">I", data, offset + 8 + length)[0]
        check(
            zlib.crc32(kind + payload) & 0xFFFFFFFF == stored,
            "valid CRC for %s chunk" % kind.decode("ascii", "replace"),
        )
        chunks.append((kind, payload))
        offset += 12 + length
        if kind == b"IEND":
            break
    return chunks


def clipboard_bytes(fmt):
    handle = user32.GetClipboardData(fmt)
    if not handle:
        return None
    ptr = kernel32.GlobalLock(handle)
    if not ptr:
        return None
    try:
        size = kernel32.GlobalSize(handle)
        return ctypes.string_at(ptr, size)
    finally:
        kernel32.GlobalUnlock(handle)


def clipboard_formats():
    names = {}
    fmt = 0
    while True:
        fmt = user32.EnumClipboardFormats(fmt)
        if not fmt:
            break
        buf = ctypes.create_unicode_buffer(256)
        count = user32.GetClipboardFormatNameW(fmt, buf, 256)
        # Standard formats share an empty name; give them distinct keys so
        # none of them is lost when enumerating.
        names[buf.value if count else "#%d" % fmt] = fmt
    return names


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--dll", default=None)
    args = parser.parse_args()
    dll_path = args.dll or (
        DEFAULT_DLL if os.path.exists(DEFAULT_DLL) else FALLBACK_DLL
    )
    check(os.path.exists(dll_path), "DLL exists: %s" % dll_path)
    lib = ctypes.CDLL(dll_path)
    copy_image = lib.sunshot_copy_image
    copy_image.argtypes = [
        ctypes.POINTER(ctypes.c_ubyte),
        ctypes.c_uint64,
        ctypes.c_int32,
        ctypes.c_int32,
        ctypes.POINTER(ctypes.c_ubyte),
        ctypes.c_uint64,
        ctypes.c_double,
    ]
    copy_image.restype = ctypes.c_int32

    width, height = 320, 200
    source = bytearray(width * height * 4)
    for y in range(height):
        for x in range(width):
            i = (y * width + x) * 4
            source[i] = (x * 7 + y * 3) & 0xFF
            source[i + 1] = (y * 5) & 0xFF
            source[i + 2] = (x * 11) & 0xFF
            source[i + 3] = 255
    rgba = bytes(source)
    png = make_png(width, height, rgba, PPM_192)

    rgba_buf = (ctypes.c_ubyte * len(rgba)).from_buffer_copy(rgba)
    png_buf = (ctypes.c_ubyte * len(png)).from_buffer_copy(png)
    print("Note: clipboard will be replaced by a %dx%d test pattern." % (width, height))
    result = copy_image(
        rgba_buf, len(rgba), width, height, png_buf, len(png), 2.0
    )
    check(result == 1, "sunshot_copy_image returned success")

    # Build the expected bottom-up BGRA payload.
    expected = bytearray()
    for y in range(height):
        row_start = (height - 1 - y) * width * 4
        for x in range(width):
            s = row_start + x * 4
            expected += bytes((rgba[s + 2], rgba[s + 1], rgba[s], 255))

    open_clipboard("OpenClipboard")
    try:
        formats = clipboard_formats()
        for fmt, name in sorted(formats.items(), key=lambda kv: kv[1]):
            print("  format %5d  %s" % (name, fmt or "(standard)"))
        check("PNG" in formats, 'registered "PNG" format present')
        check("image/png" in formats, 'registered "image/png" format present')
        check(
            user32.IsClipboardFormatAvailable(CF_BITMAP) != 0,
            "CF_BITMAP available for legacy targets",
        )

        dib = clipboard_bytes(CF_DIB)
        check(dib is not None and len(dib) >= 40 + len(expected), "CF_DIB payload")
        header = struct.unpack_from("<IiiHHIIiiII", dib, 0)
        check(header[0] == 40, "CF_DIB BITMAPINFOHEADER size = 40")
        check(header[1] == width and header[2] == height,
              "CF_DIB keeps full resolution %dx%d" % (width, height))
        check(header[4] == 32, "CF_DIB is 32bpp")
        check(header[7] == PPM_192 and header[8] == PPM_192,
              "CF_DIB advertises 192 DPI (7559 px/m)")
        check(dib[40 : 40 + len(expected)] == bytes(expected),
              "CF_DIB pixels are byte-identical to the capture")

        dib5 = clipboard_bytes(CF_DIBV5)
        check(dib5 is not None and len(dib5) >= 124 + len(expected),
              "CF_DIBV5 payload")
        check(struct.unpack_from("<I", dib5, 0)[0] == 124,
              "CF_DIBV5 header size = 124")
        check(struct.unpack_from("<ii", dib5, 4) == (width, height),
              "CF_DIBV5 keeps full resolution")
        check(struct.unpack_from("<ii", dib5, 24) == (PPM_192, PPM_192),
              "CF_DIBV5 advertises 192 DPI")
        check(struct.unpack_from("<I", dib5, 56)[0] == LCS_SRGB,
              "CF_DIBV5 declares sRGB colour space")
        check(dib5[124 : 124 + len(expected)] == bytes(expected),
              "CF_DIBV5 pixels are byte-identical")

        clip_png = clipboard_bytes(formats["PNG"])
        check(clip_png is not None, 'clipboard "PNG" payload')
        check(clip_png[: len(png)] == png,
              'clipboard "PNG" is the lossless PNG verbatim')
        chunks = parse_png(clip_png[: len(png)])
        phys = [payload for kind, payload in chunks if kind == b"pHYs"]
        check(len(phys) == 1 and struct.unpack(">IIB", phys[0])[:2] ==
              (PPM_192, PPM_192), "clipboard PNG carries 192 DPI pHYs")

        # Cross-check the PNG produced by the Dart pHYs injector.
        temp = os.environ.get("TEMP", ".")
        dart_path = os.path.join(temp, "sunshot_phys_test.png")
        check(os.path.exists(dart_path),
              "Dart pHYs test file exists (run tools/verify_png_dpi.dart)")
        with open(dart_path, "rb") as handle:
            dart_png = handle.read()
        dart_chunks = parse_png(dart_png)
        dart_phys = [payload for kind, payload in dart_chunks if kind == b"pHYs"]
        check(len(dart_phys) == 1 and
              struct.unpack(">IIB", dart_phys[0])[:2] == (PPM_192, PPM_192),
              "Dart-generated PNG pHYs = 192 DPI")
        idat = b"".join(p for k, p in dart_chunks if k == b"IDAT")
        row = zlib.decompress(idat)
        check(row == bytes((0, 255, 0, 0, 255, 0, 255, 0, 255)),
              "Dart-generated PNG pixels unchanged")
    finally:
        user32.CloseClipboard()

    # The "screen size" mode passes an already-normalised bitmap at 96 DPI;
    # the clipboard writer must not invent a 2x DPI for it.
    small = (ctypes.c_ubyte * len(expected)).from_buffer_copy(bytes(expected))
    null_ptr = ctypes.POINTER(ctypes.c_ubyte)()
    ok = copy_image(small, len(expected), width, height, null_ptr, 0, 1.0)
    check(ok == 1, "96 DPI mode write succeeded")
    open_clipboard("OpenClipboard (96 DPI check)")
    try:
        dib96 = clipboard_bytes(CF_DIB)
        check(struct.unpack_from("<ii", dib96, 24) == (PPM_96, PPM_96),
              "96 DPI mode advertises 96 DPI (3780 px/m)")
        check("PNG" not in clipboard_formats(),
              "96 DPI mode without PNG does not publish a stale PNG")
    finally:
        user32.CloseClipboard()

    print("\nALL CLIPBOARD CHECKS PASSED")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (AssertionError, OSError) as error:
        print("\nFAILED: %s" % error)
        sys.exit(1)
