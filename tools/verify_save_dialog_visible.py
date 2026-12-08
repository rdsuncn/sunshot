"""Reproduce the fullscreen overlay and verify the native Save As dialog.

The earlier save-dialog code created a real Windows dialog, but the capture
overlay is a topmost fullscreen window, so the dialog was rendered underneath
it and looked like nothing popped up. This check recreates that exact Z-order
situation with a synthetic topmost window that has the Flutter runner class
and title, then asserts:

1. the Save As dialog exists, is visible and is promoted to the topmost band;
2. the synthetic overlay is temporarily hidden and demoted while it is open;
3. after the dialog closes, the overlay is visible, topmost and back at its
   original geometry.
"""

import ctypes
import sys
import threading
import time
from ctypes import wintypes
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DLL = ROOT / "build" / "windows" / "manual" / "runner" / "sunshot_native.dll"

user32 = ctypes.WinDLL("user32", use_last_error=True)
kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)

WS_POPUP = 0x80000000
WS_VISIBLE = 0x10000000
WS_EX_TOOLWINDOW = 0x00000080
WS_EX_TOPMOST = 0x00000008
GWL_EXSTYLE = -20
WM_CLOSE = 0x0010
WM_QUIT = 0x0012
PM_REMOVE = 0x0001
GW_OWNER = 4

class WNDCLASSW(ctypes.Structure):
    _fields_ = [
        ("style", wintypes.UINT),
        ("lpfnWndProc", ctypes.c_void_p),
        ("cbClsExtra", ctypes.c_int),
        ("cbWndExtra", ctypes.c_int),
        ("hInstance", wintypes.HINSTANCE),
        ("hIcon", ctypes.c_void_p),
        ("hCursor", ctypes.c_void_p),
        ("hbrBackground", ctypes.c_void_p),
        ("lpszMenuName", wintypes.LPCWSTR),
        ("lpszClassName", wintypes.LPCWSTR),
    ]

class MSG(ctypes.Structure):
    _fields_ = [
        ("hwnd", wintypes.HWND),
        ("message", wintypes.UINT),
        ("wParam", wintypes.WPARAM),
        ("lParam", wintypes.LPARAM),
        ("time", wintypes.DWORD),
        ("pt", wintypes.POINT),
    ]

WNDPROC = ctypes.WINFUNCTYPE(
    ctypes.c_ssize_t, wintypes.HWND, wintypes.UINT, wintypes.WPARAM, wintypes.LPARAM
)
ENUM = ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HWND, wintypes.LPARAM)

user32.RegisterClassW.argtypes = [ctypes.POINTER(WNDCLASSW)]
user32.RegisterClassW.restype = ctypes.c_uint16
user32.CreateWindowExW.argtypes = [
    wintypes.DWORD, wintypes.LPCWSTR, wintypes.LPCWSTR, wintypes.DWORD,
    ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int,
    wintypes.HWND, wintypes.HMENU, wintypes.HINSTANCE, ctypes.c_void_p,
]
user32.CreateWindowExW.restype = wintypes.HWND
user32.GetWindowLongW.argtypes = [wintypes.HWND, ctypes.c_int]
user32.GetWindowLongW.restype = ctypes.c_long
user32.SetWindowLongW.argtypes = [wintypes.HWND, ctypes.c_int, ctypes.c_long]
user32.PostMessageW.argtypes = [wintypes.HWND, wintypes.UINT, wintypes.WPARAM, wintypes.LPARAM]
user32.PeekMessageW.argtypes = [ctypes.POINTER(MSG), wintypes.HWND, wintypes.UINT, wintypes.UINT, wintypes.UINT]
user32.EnumWindows.argtypes = [ENUM, wintypes.LPARAM]
user32.GetWindowTextLengthW.argtypes = [wintypes.HWND]
user32.GetWindowTextW.argtypes = [wintypes.HWND, wintypes.LPWSTR, ctypes.c_int]
user32.IsWindowVisible.argtypes = [wintypes.HWND]
user32.GetWindowRect.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.RECT)]
user32.GetWindowThreadProcessId.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.DWORD)]
user32.BringWindowToTop.argtypes = [wintypes.HWND]
user32.DefWindowProcW.argtypes = [
    wintypes.HWND, wintypes.UINT, wintypes.WPARAM, wintypes.LPARAM
]
user32.DefWindowProcW.restype = ctypes.c_ssize_t
user32.TranslateMessage.argtypes = [ctypes.POINTER(MSG)]
user32.DispatchMessageW.argtypes = [ctypes.POINTER(MSG)]

@WNDPROC
def wndproc(hwnd, msg, wparam, lparam):
    return user32.DefWindowProcW(hwnd, msg, wparam, lparam)


def pump():
    msg = MSG()
    while user32.PeekMessageW(ctypes.byref(msg), None, 0, 0, PM_REMOVE):
        if msg.message == WM_QUIT:
            return False
        user32.TranslateMessage(ctypes.byref(msg))
        user32.DispatchMessageW(ctypes.byref(msg))
    return True


def topmost(hwnd):
    return bool(user32.GetWindowLongW(hwnd, GWL_EXSTYLE) & WS_EX_TOPMOST)


def visible(hwnd):
    return bool(user32.IsWindowVisible(hwnd))


def rect(hwnd):
    r = wintypes.RECT()
    user32.GetWindowRect(hwnd, ctypes.byref(r))
    return (r.left, r.top, r.right, r.bottom)


def find_windows(title):
    found = []

    @ENUM
    def cb(hwnd, _):
        n = user32.GetWindowTextLengthW(hwnd)
        if n:
            buf = ctypes.create_unicode_buffer(n + 1)
            user32.GetWindowTextW(hwnd, buf, n + 1)
            if title in buf.value:
                found.append(hwnd)
        return True

    user32.EnumWindows(cb, 0)
    return found


def main():
    if not DLL.exists():
        print("FAIL", DLL, "does not exist")
        return 1

    native = ctypes.WinDLL(str(DLL), use_last_error=True)
    save_dialog = native.sunshot_save_dialog
    save_dialog.argtypes = [ctypes.c_char_p, ctypes.c_char_p]
    save_dialog.restype = ctypes.c_void_p
    free_string = native.sunshot_free_string
    free_string.argtypes = [ctypes.c_void_p]

    cls = WNDCLASSW()
    cls.style = 0
    cls.lpfnWndProc = ctypes.cast(wndproc, ctypes.c_void_p)
    cls.hInstance = kernel32.GetModuleHandleW(None)
    cls.hbrBackground = wintypes.HBRUSH(0)
    cls.lpszClassName = "FLUTTER_RUNNER_WIN32_WINDOW"
    atom = user32.RegisterClassW(ctypes.byref(cls))
    if atom == 0 and ctypes.get_last_error() != 1410:  # ERROR_CLASS_ALREADY_EXISTS
        print("FAIL RegisterClassW", ctypes.get_last_error())
        return 1

    hwnd = user32.CreateWindowExW(
        WS_EX_TOOLWINDOW | WS_EX_TOPMOST,
        "FLUTTER_RUNNER_WIN32_WINDOW",
        "Sunshot",
        WS_POPUP | WS_VISIBLE,
        10, 20, 800, 600,
        None, None, cls.hInstance, None,
    )
    if not hwnd:
        print("FAIL CreateWindowExW", ctypes.get_last_error())
        return 1
    user32.BringWindowToTop(hwnd)
    original_rect = rect(hwnd)
    assert visible(hwnd) and topmost(hwnd), "synthetic overlay must start visible+topmost"

    result = {}
    def call():
        result["ptr"] = save_dialog(b"C:\\Temp", b"Sunshot_verify.png")

    thread = threading.Thread(target=call, daemon=True)
    thread.start()

    dialog = None
    suspended = False
    for _ in range(60):
        pump()
        time.sleep(0.05)
        dialogs = [h for h in find_windows("另存为") if visible(h)]
        if dialogs:
            dialog = dialogs[0]
            # The common dialog becomes visible a moment before the promoter
            # thread lifts it into the topmost band.
            time.sleep(0.3)
            pump()
            suspended = not visible(hwnd) and not topmost(hwnd)
            break
    if dialog is None:
        print("FAIL native Save As dialog never became visible")
        user32.PostMessageW(hwnd, WM_CLOSE, 0, 0)
        return 1

    promoted = topmost(dialog)
    print("dialog visible =", visible(dialog))
    print("dialog topmost =", promoted)
    print("overlay suspended =", suspended)

    user32.PostMessageW(dialog, WM_CLOSE, 0, 0)
    for _ in range(60):
        pump()
        time.sleep(0.05)
        if "ptr" in result:
            break
    thread.join(timeout=3)

    restored = visible(hwnd) and topmost(hwnd) and rect(hwnd) == original_rect
    print("overlay restored =", restored, rect(hwnd), original_rect)
    if result.get("ptr"):
        free_string(ctypes.c_void_p(result["ptr"]))

    user32.PostMessageW(hwnd, WM_CLOSE, 0, 0)
    ok = visible(dialog) is False and promoted and suspended and restored
    print("PASS verify_save_dialog_visible" if ok else "FAIL verify_save_dialog_visible")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
