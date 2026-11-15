"""End-to-end checks for startup, copy, hotkeys, loupe, inline annotation
and single-instance behaviour.

  * the new C ABI exports exist and can be called safely
  * Sunshot starts hidden in the tray (minimise-on-startup)
  * tray "show main window" still works
  * copying a full-screen capture closes the overlay and returns to the tray
  * the capture overlay *actually renders* the frozen desktop (screen pixels,
    not just IsWindowVisible) and stays rendered while the loupe is active
  * hovering the frozen overlay (pixel loupe) keeps it healthy
  * annotating stays in the SAME overlay: no second window, Esc finishes the
    annotation and only a second Esc closes the overlay
  * a second launch exits immediately and does not create a second tray icon

NOTE on input injection: Flutter's Windows engine consumes pointer-input
messages. In this automated session SendInput / mouse_event / even a posted
WM_LBUTTONDOWN produce no Flutter gesture callback at all, while keyboard
events work perfectly. Toolbar actions are therefore driven through the
single-key shortcuts (C/A/P/S/R, Enter, Esc) that share the exact same Dart
callbacks as the buttons. Hover (SetCursorPos) does reach Flutter and is used
to exercise the loupe.

The real exe is launched with a temporary APPDATA so the user's real
%APPDATA%/Sunshot/settings.json is never touched (default settings apply).
Run: python tools/verify_behavior.py
"""

import ctypes
import json
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import time
from ctypes import wintypes

ROOT = os.path.join(
    os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
    "build", "windows", "manual", "runner",
)
EXE = os.path.join(ROOT, "sunshot.exe")
DLL = os.path.join(ROOT, "sunshot_native.dll")

u = ctypes.WinDLL("user32", use_last_error=True)
k = ctypes.WinDLL("kernel32", use_last_error=True)

# Critical on a 200%-scaled display: a DPI-unaware process sees virtualised
# mouse coordinates, so an injected click at (92, 74) lands nowhere near the
# Flutter toolbar. Declare awareness before any window API is used.
try:
    u.SetProcessDPIAware()
except (AttributeError, OSError):
    pass

u.FindWindowExW.argtypes = [ctypes.c_void_p, ctypes.c_void_p,
                            ctypes.c_wchar_p, ctypes.c_wchar_p]
u.FindWindowExW.restype = ctypes.c_void_p
u.GetWindowThreadProcessId.argtypes = [ctypes.c_void_p,
                                       ctypes.POINTER(wintypes.DWORD)]
u.IsWindowVisible.argtypes = [ctypes.c_void_p]
u.IsWindowVisible.restype = ctypes.c_int
u.PostMessageW.argtypes = [ctypes.c_void_p, ctypes.c_uint,
                           ctypes.c_size_t, ctypes.c_ssize_t]
u.PostMessageW.restype = ctypes.c_int
u.SetCursorPos.argtypes = [ctypes.c_int, ctypes.c_int]
u.mouse_event.argtypes = [ctypes.c_uint32, ctypes.c_uint32,
                          ctypes.c_uint32, ctypes.c_uint32, ctypes.c_size_t]
u.keybd_event.argtypes = [ctypes.c_ubyte, ctypes.c_ubyte,
                          ctypes.c_uint32, ctypes.c_size_t]
u.GetClipboardSequenceNumber.restype = ctypes.c_uint32
u.GetClipboardData.argtypes = [ctypes.c_uint32]
u.GetClipboardData.restype = ctypes.c_void_p
u.OpenClipboard.argtypes = [ctypes.c_void_p]
u.OpenClipboard.restype = ctypes.c_int
u.CloseClipboard.restype = ctypes.c_int
u.GetForegroundWindow.restype = ctypes.c_void_p
u.GetWindowThreadProcessId.restype = wintypes.DWORD
u.AttachThreadInput.argtypes = [wintypes.DWORD, wintypes.DWORD,
                                wintypes.BOOL]
u.AttachThreadInput.restype = wintypes.BOOL
u.BringWindowToTop.argtypes = [ctypes.c_void_p]
u.SetForegroundWindow.argtypes = [ctypes.c_void_p]
u.SwitchToThisWindow.argtypes = [ctypes.c_void_p, ctypes.c_int]
k.GetCurrentThreadId.restype = wintypes.DWORD
k.GlobalLock.argtypes = [ctypes.c_void_p]
k.GlobalLock.restype = ctypes.c_void_p
k.GlobalUnlock.argtypes = [ctypes.c_void_p]

HWND_MESSAGE = ctypes.c_void_p((1 << 64) - 3)
LEFTDOWN, LEFTUP = 0x0002, 0x0004
WM_COMMAND = 0x0111
CMD_FULL, CMD_SHOW, CMD_QUIT = 102, 103, 105
KEYUP, VK_ESCAPE, VK_CONTROL, VK_MENU, VK_F9 = 0x0002, 0x1B, 0x11, 0x12, 0x78
VK_A, VK_RETURN, VK_BACK, VK_M = 0x41, 0x0D, 0x08, 0x4D


def check(ok, message):
    print(("PASS: " if ok else "FAIL: ") + message)
    if not ok:
        raise AssertionError(message)


def find_window(parent, cls, title, pid, message_only=False):
    after = 0
    for _ in range(60):
        h = u.FindWindowExW(parent, ctypes.c_void_p(after), cls, title)
        if not h:
            return 0
        p = wintypes.DWORD()
        u.GetWindowThreadProcessId(ctypes.c_void_p(h), ctypes.byref(p))
        if p.value == pid:
            return h
        after = h
    return 0


def find_tray(pid):
    return find_window(HWND_MESSAGE, "SunshotTrayWindow", "Sunshot Tray",
                       pid, message_only=True)


def find_main(pid):
    return find_window(None, "FLUTTER_RUNNER_WIN32_WINDOW", "Sunshot", pid)


def visible(hwnd):
    return bool(hwnd and u.IsWindowVisible(ctypes.c_void_p(hwnd)))


def count_main_windows(pid):
    """Inline annotation must not spawn a second OS window."""
    count, after = 0, 0
    for _ in range(60):
        hwnd = u.FindWindowExW(None, ctypes.c_void_p(after),
                               "FLUTTER_RUNNER_WIN32_WINDOW", "Sunshot")
        if not hwnd:
            break
        owner = wintypes.DWORD()
        u.GetWindowThreadProcessId(ctypes.c_void_p(hwnd), ctypes.byref(owner))
        if owner.value == pid:
            count += 1
        after = hwnd
    return count


def force_foreground(hwnd):
    """Windows refuses SetForegroundWindow from a background process unless
    it shares an input queue with the current foreground thread (or the user
    just pressed ALT). Do both so keybd_event actually reaches Flutter."""
    target = ctypes.c_void_p(hwnd)
    fg = u.GetForegroundWindow()
    if fg == hwnd:
        return True
    cur_tid = k.GetCurrentThreadId()
    fg_tid = u.GetWindowThreadProcessId(ctypes.c_void_p(fg), None) if fg else 0
    attached = False
    if fg_tid and fg_tid != cur_tid:
        attached = bool(u.AttachThreadInput(cur_tid, fg_tid, True))
    u.keybd_event(0x12, 0, 0, 0)  # synthetic ALT unlocks the restriction
    u.keybd_event(0x12, 0, KEYUP, 0)
    u.BringWindowToTop(target)
    u.SetForegroundWindow(target)
    u.SwitchToThisWindow(target, 1)
    if attached:
        u.AttachThreadInput(cur_tid, fg_tid, False)
    return u.GetForegroundWindow() == hwnd


def press_combo(virtual_keys, hwnd=0):
    # Global hotkeys are delivered by the native hook regardless of focus, but
    # Escape / Enter / A are window keys and go to the FOREGROUND window. An
    # unrelated app (e.g. a browser) can otherwise swallow every shortcut.
    if hwnd:
        force_foreground(hwnd)
        time.sleep(0.25)
    for vk in virtual_keys:
        u.keybd_event(vk, 0, 0, 0)
        time.sleep(0.05)
    for vk in reversed(virtual_keys):
        u.keybd_event(vk, 0, KEYUP, 0)
        time.sleep(0.05)


def wait_until(predicate, timeout, label):
    deadline = time.time() + timeout
    while time.time() < deadline:
        if predicate():
            return True
        time.sleep(0.1)
    print("  timeout waiting for:", label)
    return False


def count_tray_windows():
    count = 0
    after = 0
    for _ in range(60):
        hwnd = u.FindWindowExW(HWND_MESSAGE, ctypes.c_void_p(after),
                               "SunshotTrayWindow", "Sunshot Tray")
        if not hwnd:
            break
        count += 1
        after = hwnd
    return count


def clipboard_dib_size():
    for _ in range(40):
        if u.OpenClipboard(None):
            break
        time.sleep(0.05)
    else:
        return None
    try:
        h = u.GetClipboardData(8)  # CF_DIB
        if not h:
            return None
        p = k.GlobalLock(h)
        try:
            head = ctypes.string_at(p, 40)
        finally:
            k.GlobalUnlock(h)
        values = struct.unpack_from("<IiiHHIIiiII", head, 0)
        return values[1], abs(values[2]), values[7]
    finally:
        u.CloseClipboard()


class _RawImage(ctypes.Structure):
    """Mirrors RawImage in native/src/lib.rs (pure C ABI)."""
    _fields_ = [("data", ctypes.POINTER(ctypes.c_ubyte)),
                ("len", ctypes.c_uint64),
                ("width", ctypes.c_int),
                ("height", ctypes.c_int),
                ("ok", ctypes.c_int)]


def screen_nonblack_ratio():
    """Samples the real screen through the product's own BitBlt capture path.

    The capture overlay paints the frozen desktop under a translucent dim
    layer, so a large share of sampled pixels stays clearly non-black. A
    collapsed RenderStack (a stray non-positioned Stack child) yields a 0x0
    CustomPaint canvas and shows ONLY Scaffold's black background: ~2% or 0%.
    IsWindowVisible() remains True in that state, so this pixel check is the
    only thing that catches a blacked-out capture.
    """
    lib = ctypes.CDLL(DLL)
    lib.sunshot_capture.argtypes = [ctypes.c_int] * 4
    lib.sunshot_capture.restype = ctypes.POINTER(_RawImage)
    lib.sunshot_free_image.argtypes = [ctypes.POINTER(_RawImage)]
    x, y = u.GetSystemMetrics(76), u.GetSystemMetrics(77)
    w, h = u.GetSystemMetrics(78), u.GetSystemMetrics(79)
    best = 0.0
    for _ in range(3):
        p = lib.sunshot_capture(x, y, w, h)
        if not p:
            time.sleep(0.2)
            continue
        r = p.contents
        if not r.ok:
            lib.sunshot_free_image(p)
            time.sleep(0.2)
            continue
        buf = ctypes.string_at(r.data, r.len)
        lib.sunshot_free_image(p)
        step = 16
        nonblack, total = 0, 0
        for sy in range(0, h, step):
            base = sy * w * 4
            for sx in range(0, w, step):
                o = base + sx * 4
                if o + 2 >= len(buf):
                    continue
                total += 1
                if max(buf[o], buf[o + 1], buf[o + 2]) > 24:
                    nonblack += 1
        if total:
            best = max(best, nonblack / total)
        if best > 0.25:
            break
        time.sleep(0.25)
    return best


def verify_abi():
    print("\n--- C ABI ---")
    check(os.path.isfile(DLL), "delivery DLL exists: " + DLL)
    lib = ctypes.CDLL(DLL)
    for name in ("sunshot_set_hotkeys", "sunshot_notify",
                 "sunshot_raise_pins", "sunshot_copy_image",
                 "sunshot_screen_info", "sunshot_system_theme",
                 "sunshot_set_titlebar_theme",
                 "sunshot_apply_display_change",
                 "sunshot_autostart_enabled", "sunshot_set_autostart"):
        check(hasattr(lib, name), "export " + name)

    lib.sunshot_autostart_enabled.argtypes = []
    lib.sunshot_autostart_enabled.restype = ctypes.c_int
    state = lib.sunshot_autostart_enabled()
    check(state in (-1, 0, 1),
          "sunshot_autostart_enabled is read-only smoke safe (state=%d)" % state)

    lib.sunshot_set_hotkeys.argtypes = [ctypes.c_int] * 7 + [ctypes.c_char_p]
    lib.sunshot_set_hotkeys.restype = ctypes.c_int
    labels = b"Ctrl + Alt + F9\tCtrl + Shift + W\tCtrl + Shift + S"
    rc = lib.sunshot_set_hotkeys(3, 0x78, 6, 0x57, 6, 0x53, 1, labels)
    check(rc == 1, "sunshot_set_hotkeys accepts custom bindings (rc=%d)" % rc)

    lib.sunshot_notify.argtypes = [ctypes.c_char_p]
    lib.sunshot_notify.restype = ctypes.c_int
    # No tray window in this process: the call must simply return 0, not crash.
    rc = lib.sunshot_notify("ABI smoke test".encode("utf-8"))
    check(rc == 0, "sunshot_notify is safe without a tray window (rc=%d)" % rc)


def verify_exe():
    print("\n--- real sunshot.exe ---")
    check(os.path.isfile(EXE), "delivery exe exists: " + EXE)
    existing = subprocess.run(
        ["tasklist", "/FI", "IMAGENAME eq sunshot.exe"],
        capture_output=True, text=True, errors="replace", check=False).stdout
    check("sunshot.exe" not in existing.lower(),
          "no leftover sunshot.exe before the test")

    tmp_appdata = tempfile.mkdtemp(prefix="sunshot-verify-")
    # Seed a custom hotkey in an isolated APPDATA: region capture becomes
    # Ctrl+Alt+F9 instead of the default Ctrl+Shift+A, and PrtSc is disabled.
    config_dir = os.path.join(tmp_appdata, "Sunshot")
    os.makedirs(config_dir, exist_ok=True)
    with open(os.path.join(config_dir, "settings.json"), "w",
              encoding="utf-8") as fp:
        json.dump({
            "copyClosesWindow": True,
            "startMinimized": True,
            "clipboardFullResolution": True,
            "printScreenHotkey": False,
            "hotkeys": [
                {"mods": 3, "vk": VK_F9},            # Ctrl+Alt+F9
                {"mods": 6, "vk": 0x57},            # Ctrl+Shift+W
                {"mods": 6, "vk": 0x53},            # Ctrl+Shift+S
            ],
        }, fp)
    env = dict(os.environ)
    env["APPDATA"] = tmp_appdata
    proc = subprocess.Popen([EXE], cwd=ROOT, env=env)
    tray = 0
    try:
        tray = 0
        for _ in range(100):
            tray = find_tray(proc.pid)
            if tray:
                break
            time.sleep(0.1)
        check(bool(tray), "tray window created (pid %d)" % proc.pid)

        main = 0
        for _ in range(100):
            main = find_main(proc.pid)
            if main:
                break
            time.sleep(0.1)
        check(bool(main), "flutter main window exists")

        # Minimise on startup: the C++ runner shows the window after its first
        # frame, Dart hides it from initState. Allow time for both passes.
        time.sleep(2.5)
        check(not visible(main),
              "launcher is hidden at startup (minimised to tray)")

        # The persisted custom shortcut must be re-registered by the tray
        # thread and start a real capture session.
        press_combo([VK_CONTROL, VK_MENU, VK_F9])
        check(wait_until(lambda: visible(main), 12.0,
                         "custom hotkey overlay"),
              "custom Ctrl+Alt+F9 starts a region capture")
        time.sleep(0.6)
        press_combo([VK_ESCAPE], main)
        check(wait_until(lambda: not visible(main), 6.0,
                         "Escape closes the overlay"),
              "Escape closes the overlay and hides the launcher again")

        u.PostMessageW(ctypes.c_void_p(tray), WM_COMMAND, CMD_SHOW, 0)
        check(wait_until(lambda: visible(main), 5.0, "show main window"),
              "tray 'show main interface' restores the launcher")
        time.sleep(0.5)

        seq_before = u.GetClipboardSequenceNumber()
        u.PostMessageW(ctypes.c_void_p(tray), WM_COMMAND, CMD_FULL, 0)
        check(wait_until(lambda: visible(main), 12.0, "full-screen overlay"),
              "full-screen selection overlay appears")
        time.sleep(1.2)

        # --- frozen overlay really renders ---------------------------------
        # A visible-but-black overlay is invisible to IsWindowVisible(). Read
        # back the actual screen pixels: the frozen desktop must be painted.
        ratio = screen_nonblack_ratio()
        check(ratio > 0.25,
              "capture overlay renders the frozen desktop (non-black %.1f%%)"
              % (ratio * 100.0))

        # --- pixel loupe --------------------------------------------------
        # The loupe geometry / colour maths is covered by
        # tools/verify_magnifier.dart; here the hover path must not break the
        # overlay's layout (a non-positioned Stack child would collapse it).
        for mx, my in [(520, 520), (560, 560), (600, 600), (640, 620)]:
            u.SetCursorPos(mx, my)
            time.sleep(0.12)
        time.sleep(0.5)
        check(visible(main),
              "pixel loupe hover path keeps the capture overlay alive")
        ratio_hover = screen_nonblack_ratio()
        check(ratio_hover > 0.25,
              "loupe does not black out the overlay (non-black %.1f%%)"
              % (ratio_hover * 100.0))

        # --- inline annotation -------------------------------------------
        # 'A' is the toolbar shortcut for 标注. The old editor switched to a
        # full-screen page whose Esc closed the overlay. The inline editor
        # keeps the SAME overlay alive: its Esc finishes the annotation and
        # returns to the selection toolbar; only a second Esc closes it.
        windows_before = count_main_windows(proc.pid)
        press_combo([VK_A], main)
        # A full-screen crop is a 3840x2160 GPU texture allocation; allow the
        # asynchronous _edit() to finish before probing Escape.
        time.sleep(4.0)
        check(visible(main), "annotate keeps the frozen overlay visible")
        check(windows_before == 1 and count_main_windows(proc.pid) == 1,
              "inline annotation creates no second window")
        # Outside the text box Backspace is the "delete selected annotation"
        # shortcut. It must stay handled by the overlay and leave the capture
        # alive; Backspace INSIDE the text box cannot be driven by synthetic
        # mouse clicks here, so it is covered by the real widget tree in
        # test/annotation_text_backspace_test.dart.
        press_combo([VK_BACK], main)
        time.sleep(0.4)
        check(visible(main) and count_main_windows(proc.pid) == 1,
              "Backspace in annotation mode keeps the overlay healthy")
        # 'M' switches to the mosaic tool. Entering the editor pre-builds
        # three block-averaged bitmaps of the whole 3840x2160 crop, so this
        # also exercises that preparation on a real full-screen capture.
        press_combo([VK_M], main)
        time.sleep(1.5)
        check(visible(main) and count_main_windows(proc.pid) == 1,
              "M selects the mosaic tool without killing the overlay")
        press_combo([VK_ESCAPE], main)
        # Esc burns the annotations into the crop (another full-size GPU
        # composite) before returning to the toolbar; wait for it to settle.
        time.sleep(3.0)
        check(visible(main),
              "Esc finishes inline annotation without closing the overlay")
        press_combo([VK_ESCAPE], main)
        check(wait_until(lambda: not visible(main), 6.0,
                         "second Esc closes the overlay"),
              "second Esc returns the overlay to the tray")

        u.PostMessageW(ctypes.c_void_p(tray), WM_COMMAND, CMD_FULL, 0)
        check(wait_until(lambda: visible(main), 12.0, "second overlay"),
              "a fresh capture can start after inline annotation")
        time.sleep(1.2)

        # Enter / C both invoke the exact same _copy() callback as the 复制
        # button. Synthetic mouse clicks never reach Flutter's pointer
        # pipeline in this session (see module docstring), so drive it by key.
        press_combo([VK_RETURN], main)
        check(wait_until(lambda: not visible(main), 10.0,
                         "overlay closes after copy"),
              "copy closes the capture window and returns to the tray")
        print("  clipboard seq: before=%d after=%d" %
              (seq_before, u.GetClipboardSequenceNumber()), flush=True)
        time.sleep(1.0)
        check(not visible(main), "launcher stays hidden after copy")

        check(u.GetClipboardSequenceNumber() != seq_before,
              "clipboard was actually written by the copy action")
        dib = clipboard_dib_size()
        check(dib is not None, "CF_DIB present on the clipboard")
        if dib:
            width, height, ppm = dib
            check(width >= 3000 and height >= 1500,
                  "full resolution preserved (%d x %d)" % (width, height))
            check(ppm == 7559, "DPI metadata preserved (ppm=%d)" % ppm)

        # The process must still be alive: the copy action hides, not quits.
        check(proc.poll() is None, "process is still tray-resident")
    finally:
        if tray:
            u.PostMessageW(ctypes.c_void_p(tray), WM_COMMAND, CMD_QUIT, 0)
        time.sleep(1.2)
        if proc.poll() is None:
            proc.terminate()
            print("  (forced terminate)")
        shutil.rmtree(tmp_appdata, ignore_errors=True)


def verify_single_instance():
    print("\n--- single instance / one tray icon ---")
    check(count_tray_windows() == 0,
          "no tray window left from the previous verification")
    tmp_appdata = tempfile.mkdtemp(prefix="sunshot-single-")
    env = dict(os.environ)
    env["APPDATA"] = tmp_appdata
    first = subprocess.Popen([EXE], cwd=ROOT, env=env)
    tray, main = 0, 0
    try:
        for _ in range(100):
            tray = find_tray(first.pid)
            if tray:
                break
            time.sleep(0.1)
        check(bool(tray), "first instance created the tray window")
        for _ in range(100):
            main = find_main(first.pid)
            if main:
                break
            time.sleep(0.1)
        check(bool(main), "first instance created the Flutter window")
        time.sleep(2.0)
        check(not visible(main), "first instance starts hidden")
        check(count_tray_windows() == 1, "exactly one tray icon before relaunch")

        second = subprocess.Popen([EXE], cwd=ROOT, env=env)
        try:
            second.wait(timeout=15)
        except subprocess.TimeoutExpired:
            second.kill()
            second.wait(timeout=5)
        check(second.poll() is not None,
              "second launch exits immediately (named mutex)")
        check(count_tray_windows() == 1,
              "no duplicate tray icon appears on a second launch")
        check(wait_until(lambda: visible(main), 6.0, "existing instance activated"),
              "second launch activates the existing instance's launcher")
        check(first.poll() is None, "first instance stays tray-resident")
    finally:
        if tray:
            u.PostMessageW(ctypes.c_void_p(tray), WM_COMMAND, CMD_QUIT, 0)
        time.sleep(1.2)
        if first.poll() is None:
            first.terminate()
            print("  (forced terminate)")
        shutil.rmtree(tmp_appdata, ignore_errors=True)


def main():
    verify_abi()
    verify_exe()
    time.sleep(0.8)
    verify_single_instance()
    print("\nALL BEHAVIOUR CHECKS PASSED")


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:  # noqa: BLE001
        print("VERIFICATION FAILED:", exc)
        sys.exit(1)
