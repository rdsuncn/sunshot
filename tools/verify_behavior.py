"""End-to-end checks for the three startup/copy/hotkey behaviours.

  * the new C ABI exports exist and can be called safely
  * Sunshot starts hidden in the tray (minimise-on-startup)
  * tray "show main window" still works
  * copying a full-screen capture closes the overlay and returns to the tray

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
k.GlobalLock.argtypes = [ctypes.c_void_p]
k.GlobalLock.restype = ctypes.c_void_p
k.GlobalUnlock.argtypes = [ctypes.c_void_p]

HWND_MESSAGE = ctypes.c_void_p((1 << 64) - 3)
LEFTDOWN, LEFTUP = 0x0002, 0x0004
WM_COMMAND = 0x0111
CMD_FULL, CMD_SHOW, CMD_QUIT = 102, 103, 105
KEYUP, VK_ESCAPE, VK_CONTROL, VK_MENU, VK_F9 = 0x0002, 0x1B, 0x11, 0x12, 0x78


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


def click(x, y):
    u.SetCursorPos(x, y)
    time.sleep(0.18)
    u.mouse_event(LEFTDOWN, 0, 0, 0, 0)
    time.sleep(0.10)
    u.mouse_event(LEFTUP, 0, 0, 0, 0)


def press_combo(virtual_keys):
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


def verify_abi():
    print("\n--- C ABI ---")
    check(os.path.isfile(DLL), "delivery DLL exists: " + DLL)
    lib = ctypes.CDLL(DLL)
    for name in ("sunshot_set_hotkeys", "sunshot_notify",
                 "sunshot_raise_pins", "sunshot_copy_image"):
        check(hasattr(lib, name), "export " + name)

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
        press_combo([VK_ESCAPE])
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

        # Toolbar in 'full' mode is pinned to logical (8, 8); the copy button
        # centre is around (46, 37) logical -> (92, 74) physical at 200% DPI.
        click(92, 74)
        time.sleep(1.5)
        seq_after_click = u.GetClipboardSequenceNumber()
        print("  clipboard seq: before=%d after_click=%d visible=%s"
              % (seq_before, seq_after_click, visible(main)))
        if seq_after_click != seq_before:
            print("  PASS: toolbar 'copy' button was clicked")
        else:
            # On a different DPI / multi-monitor layout the hard-coded point
            # may miss. Enter goes through the exact same _copy() path.
            print("  toolbar click missed; using Enter shortcut")
            u.keybd_event(0x0D, 0, 0, 0)
            u.keybd_event(0x0D, 0, 0x0002, 0)  # KEYEVENTF_KEYUP
        check(wait_until(lambda: not visible(main), 10.0,
                         "overlay closes after copy"),
              "copy closes the capture window and returns to the tray")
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


def main():
    verify_abi()
    verify_exe()
    print("\nALL BEHAVIOUR CHECKS PASSED")


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:  # noqa: BLE001
        print("VERIFICATION FAILED:", exc)
        sys.exit(1)
