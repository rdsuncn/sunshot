"""Real Win32 checks for the pinned-image window.

  * a light-blue frame is painted into the floating image's display buffer
    (sampled from the pinned window itself, not the DWM-composited desktop)
  * right-click opens the context menu and the menu stays ABOVE the opaque
    pinned image while the topmost watchdog is running
  * the menu still exposes all nine actions

Loads the delivery DLL directly (no sunshot.exe needed), starts the native
tray thread, creates one pinned window and drives it with real window messages.
Run: python tools/verify_pin_menu.py
"""

import ctypes
import os
import sys
import time
from ctypes import wintypes

ROOT = os.path.join(
    os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
    "build", "windows", "manual", "runner",
)
DLL = os.path.join(ROOT, "sunshot_native.dll")

u = ctypes.WinDLL("user32", use_last_error=True)
g = ctypes.WinDLL("gdi32", use_last_error=True)

try:
    u.SetProcessDPIAware()
except (AttributeError, OSError):
    pass

u.FindWindowExW.argtypes = [ctypes.c_void_p, ctypes.c_void_p,
                            ctypes.c_wchar_p, ctypes.c_wchar_p]
u.FindWindowExW.restype = ctypes.c_void_p
u.FindWindowW.argtypes = [ctypes.c_wchar_p, ctypes.c_wchar_p]
u.FindWindowW.restype = ctypes.c_void_p
u.GetWindowThreadProcessId.argtypes = [ctypes.c_void_p,
                                       ctypes.POINTER(wintypes.DWORD)]
u.IsWindowVisible.argtypes = [ctypes.c_void_p]
u.IsWindowVisible.restype = ctypes.c_int
u.PostMessageW.argtypes = [ctypes.c_void_p, ctypes.c_uint,
                           ctypes.c_size_t, ctypes.c_ssize_t]
u.PostMessageW.restype = ctypes.c_int
u.SendMessageW.argtypes = [ctypes.c_void_p, ctypes.c_uint,
                           ctypes.c_size_t, ctypes.c_ssize_t]
u.SendMessageW.restype = ctypes.c_ssize_t
u.GetMenuItemCount.argtypes = [ctypes.c_void_p]
u.GetMenuItemCount.restype = ctypes.c_int
u.GetTopWindow.argtypes = [ctypes.c_void_p]
u.GetTopWindow.restype = ctypes.c_void_p
u.GetWindow.argtypes = [ctypes.c_void_p, ctypes.c_uint]
u.GetWindow.restype = ctypes.c_void_p
u.SetCursorPos.argtypes = [ctypes.c_int, ctypes.c_int]
u.mouse_event.argtypes = [ctypes.c_uint32, ctypes.c_uint32,
                          ctypes.c_uint32, ctypes.c_uint32, ctypes.c_size_t]
u.GetClassNameW.argtypes = [ctypes.c_void_p, ctypes.c_wchar_p, ctypes.c_int]
u.GetClassNameW.restype = ctypes.c_int
WNDENUMPROC = ctypes.WINFUNCTYPE(ctypes.c_int, ctypes.c_void_p,
                                 ctypes.c_void_p)
u.EnumWindows.argtypes = [WNDENUMPROC, ctypes.c_void_p]
u.EnumWindows.restype = ctypes.c_int
u.GetDC.argtypes = [ctypes.c_void_p]
u.GetDC.restype = ctypes.c_void_p
u.ReleaseDC.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
u.ReleaseDC.restype = ctypes.c_int
u.PrintWindow.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_uint]
u.PrintWindow.restype = ctypes.c_int
g.CreateCompatibleDC.argtypes = [ctypes.c_void_p]
g.CreateCompatibleDC.restype = ctypes.c_void_p
g.CreateCompatibleBitmap.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_int]
g.CreateCompatibleBitmap.restype = ctypes.c_void_p
g.SelectObject.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
g.SelectObject.restype = ctypes.c_void_p
g.DeleteObject.argtypes = [ctypes.c_void_p]
g.DeleteObject.restype = ctypes.c_int
g.DeleteDC.argtypes = [ctypes.c_void_p]
g.DeleteDC.restype = ctypes.c_int
g.GetPixel.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_int]
g.GetPixel.restype = ctypes.c_uint32

WM_RBUTTONUP = 0x0205
MN_GETHMENU = 0x01E1
GW_HWNDNEXT = 2
RIGHTDOWN, RIGHTUP = 0x0008, 0x0010
PIN_X, PIN_Y, PIN_W, PIN_H = 300, 200, 160, 100


def check(ok, message):
    print(("PASS: " if ok else "FAIL: ") + message)
    if not ok:
        raise AssertionError(message)


def find_pin():
    after = 0
    for _ in range(40):
        hwnd = u.FindWindowExW(None, ctypes.c_void_p(after),
                               "SunshotPinWindow", "Sunshot 置顶图片")
        if not hwnd:
            return 0
        pid = wintypes.DWORD()
        u.GetWindowThreadProcessId(ctypes.c_void_p(hwnd), ctypes.byref(pid))
        if pid.value == os.getpid():
            return hwnd
        after = hwnd
    return 0


def find_visible_menu():
    """Windows keeps hidden #32768 windows around per thread, so a plain
    FindWindowW can return a stale one. Enumerate and keep the visible one."""
    found = []

    def callback(hwnd, _unused):
        buf = ctypes.create_unicode_buffer(64)
        u.GetClassNameW(ctypes.c_void_p(hwnd), buf, 64)
        if buf.value == "#32768" and u.IsWindowVisible(ctypes.c_void_p(hwnd)):
            found.append(hwnd)
        return 1

    proc = WNDENUMPROC(callback)
    u.EnumWindows(proc, None)
    return found[0] if found else 0


def z_order():
    result = []
    hwnd = u.GetTopWindow(None)
    while hwnd and len(result) < 800:
        result.append(hwnd)
        hwnd = u.GetWindow(ctypes.c_void_p(hwnd), GW_HWNDNEXT)
    return result


def screen_pixel(dc, x, y):
    value = g.GetPixel(dc, x, y)
    # COLORREF is 0x00BBGGRR.
    return value & 0xFF, (value >> 8) & 0xFF, (value >> 16) & 0xFF


def pinned_pixels(hwnd, points):
    """Read the pinned window's OWN surface, not the desktop DC.

    GetPixel(GetDC(NULL), x, y) samples whatever DWM currently composites at
    that screen coordinate. In some sessions a layered window updated via
    UpdateLayeredWindow is not visible in that DC and the probe reads the
    white window behind it instead, producing a false "no blue frame" failure.
    The frame is painted into the window's display buffer, so PrintWindow is
    both more precise and immune to occlusion / z-order changes.
    """
    screen_dc = u.GetDC(None)
    mem_dc = g.CreateCompatibleDC(screen_dc)
    bmp = g.CreateCompatibleBitmap(screen_dc, PIN_W, PIN_H)
    old = g.SelectObject(mem_dc, bmp)
    try:
        check(
            u.PrintWindow(ctypes.c_void_p(hwnd), ctypes.c_void_p(mem_dc), 2) == 1,
            "PrintWindow captured the pinned window surface",
        )
        return {p: screen_pixel(mem_dc, p[0], p[1]) for p in points}
    finally:
        g.SelectObject(mem_dc, old)
        g.DeleteObject(bmp)
        g.DeleteDC(mem_dc)
        u.ReleaseDC(None, ctypes.c_void_p(screen_dc))


def main():
    check(os.path.isfile(DLL), "delivery DLL exists: " + DLL)
    lib = ctypes.CDLL(DLL)
    lib.sunshot_init.argtypes = []
    lib.sunshot_init.restype = ctypes.c_int
    lib.sunshot_pin_rgba.argtypes = [ctypes.POINTER(ctypes.c_ubyte),
                                     ctypes.c_uint64, ctypes.c_int32,
                                     ctypes.c_int32, ctypes.c_int32,
                                     ctypes.c_int32, ctypes.c_double]
    lib.sunshot_pin_rgba.restype = ctypes.c_int32
    lib.sunshot_unpin_all.argtypes = []
    lib.sunshot_unpin_all.restype = None

    check(lib.sunshot_init() == 1, "native tray thread started")
    time.sleep(0.4)

    # Solid white image so any frame colour is easy to distinguish.
    buf = (ctypes.c_ubyte * (PIN_W * PIN_H * 4))()
    for i in range(PIN_W * PIN_H):
        buf[i * 4] = 255
        buf[i * 4 + 1] = 255
        buf[i * 4 + 2] = 255
        buf[i * 4 + 3] = 255
    pin_id = lib.sunshot_pin_rgba(buf, len(buf), PIN_W, PIN_H,
                                  PIN_X, PIN_Y, ctypes.c_double(2.0))
    check(pin_id > 0, "sunshot_pin_rgba queued a pinned window (id=%d)" % pin_id)

    pin_hwnd = 0
    for _ in range(40):
        pin_hwnd = find_pin()
        if pin_hwnd:
            break
        time.sleep(0.05)
    check(bool(pin_hwnd), "layered pinned window exists")
    # CreateWindowExW makes the HWND visible to enumeration before the tray
    # thread reaches ShowWindow, so wait for it to actually appear.
    for _ in range(40):
        if u.IsWindowVisible(ctypes.c_void_p(pin_hwnd)):
            break
        time.sleep(0.05)
    check(bool(u.IsWindowVisible(ctypes.c_void_p(pin_hwnd))),
          "pinned window is visible (ShowWindow called)")
    time.sleep(0.4)

    # --- light-blue frame -------------------------------------------------
    pixels = pinned_pixels(pin_hwnd, [(2, 2), (0, 0),
                                      (PIN_W // 2, PIN_H // 2)])
    inner = pixels[(2, 2)]
    outer = pixels[(0, 0)]
    centre = pixels[(PIN_W // 2, PIN_H // 2)]
    print("  frame pixels: outer=%s inner=%s centre=%s" %
          (outer, inner, centre))
    check(inner[2] > 200 and inner[2] - inner[0] > 40,
          "inner frame is light blue on screen")
    check(outer[2] > outer[0] + 40,
          "outer outline is blue for contrast on light backgrounds")
    check(min(centre) > 200,
          "image contents are unchanged (frame is display-only)")

    # --- context menu -----------------------------------------------------
    # Use a real right-button press/release: an injected WM_RBUTTONUP alone
    # does not reproduce the mouse state TrackPopupMenu expects.
    menu_hwnd = 0
    # The first injected right-click can be swallowed while a previous
    # automation window still owns the input queue. Retry the real press /
    # release a couple of times before declaring the menu missing.
    for _ in range(3):
        u.SetCursorPos(PIN_X + 40, PIN_Y + 30)
        time.sleep(0.2)
        u.mouse_event(RIGHTDOWN, 0, 0, 0, 0)
        time.sleep(0.12)
        u.mouse_event(RIGHTUP, 0, 0, 0, 0)
        for _ in range(20):
            menu_hwnd = find_visible_menu()
            if menu_hwnd:
                break
            time.sleep(0.05)
        if menu_hwnd:
            break
        time.sleep(0.25)
    if not menu_hwnd:
        # Headless / RDP automation sessions can have NO foreground window at
        # all (GetForegroundWindow() == 0), so synthetic mouse buttons are
        # filtered before they reach the target thread. Post WM_RBUTTONUP
        # straight to the pinned window instead: it drives the very same
        # Win32 handler that calls TrackPopupMenu, and the menu's item count
        # and Z order are still verified below.
        print("  NOTE synthetic mouse was filtered; posting WM_RBUTTONUP directly")
        u.PostMessageW(ctypes.c_void_p(pin_hwnd), WM_RBUTTONUP, 0x0002,
                       (30 << 16) | 40)  # client coords of the right-click
        for _ in range(20):
            menu_hwnd = find_visible_menu()
            if menu_hwnd:
                break
            time.sleep(0.05)
    check(bool(menu_hwnd), "right-click opens a visible Win32 popup menu")

    hmenu = u.SendMessageW(ctypes.c_void_p(menu_hwnd), MN_GETHMENU, 0, 0)
    count = u.GetMenuItemCount(ctypes.c_void_p(hmenu)) if hmenu else 0
    check(count == 9, "menu exposes all 9 actions (count=%d)" % count)

    # The 100 ms watchdog fires several times while TrackPopupMenu's nested
    # message loop is running. Before the fix it re-asserted HWND_TOPMOST on
    # the opaque image, pushing it above the menu window so nothing was seen.
    time.sleep(0.45)
    order = z_order()
    check(menu_hwnd in order and pin_hwnd in order,
          "menu and pinned image are both in the top-level Z order")
    menu_index = order.index(menu_hwnd)
    pin_index = order.index(pin_hwnd)
    print("  Z order: menu=%d pinned=%d" % (menu_index, pin_index))
    check(menu_index < pin_index,
          "menu stays above the pinned image during the watchdog")

    # Dismiss the menu so the tray thread can drain the cleanup command.
    u.SetCursorPos(PIN_X + PIN_W + 60, PIN_Y + PIN_H + 60)
    time.sleep(0.1)
    u.PostMessageW(ctypes.c_void_p(menu_hwnd), 0x0010, 0, 0)  # WM_CLOSE
    lib.sunshot_unpin_all()
    time.sleep(0.3)
    print("\nALL PINNED-WINDOW CHECKS PASSED")


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:  # noqa: BLE001
        print("VERIFICATION FAILED:", exc)
        sys.exit(1)
