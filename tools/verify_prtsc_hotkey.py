"""Ctrl+PrintScreen regression against real Win32, the delivered DLL and exe.

Windows never sends WM_KEYDOWN for VK_SNAPSHOT, so the recorder offers an
explicit modifier picker. This script proves the *registration* half without
needing any keyboard injection:

  1. RegisterHotKey accepts Ctrl / Alt / Shift / ... + VK_SNAPSHOT, while
     Win + PrintScreen is owned by Windows (1409).
  2. Real sunshot.exe + a temporary APPDATA whose settings.json assigns
     Ctrl+PrintScreen to the region action. A second RegisterHotKey of the
     same combination from this process must fail with 1409, proving the exe
     loaded the setting and registered it.
  3. sunshot_set_hotkeys(2, VK_SNAPSHOT, ...) through the delivered DLL is
     likewise really registered; a refused combination is surfaced as a
     `hotkey_failed` event for Dart.

An existing Sunshot instance is gracefully quit via the tray first (a fresh
AOT must be loaded by restarting anyway). The HKCU Run value is backed up and
restored because the isolated test profile also exercises startup sync.

Run: python tools/verify_prtsc_hotkey.py
"""

import ctypes
import json
import os
import shutil
import subprocess
import tempfile
import time
import winreg

ROOT = os.path.join(
    os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
    "build", "windows", "manual", "runner",
)
DLL = os.path.join(ROOT, "sunshot_native.dll")
EXE = os.path.join(ROOT, "sunshot.exe")
RUN_KEY = r"Software\Microsoft\Windows\CurrentVersion\Run"
RUN_VALUE = "Sunshot"

MOD_ALT, MOD_CONTROL, MOD_SHIFT, MOD_WIN = 1, 2, 4, 8
MOD_NOREPEAT = 0x4000
VK_SNAPSHOT = 0x2C
ERROR_HOTKEY_ALREADY_REGISTERED = 1409
WM_COMMAND = 0x0111
CMD_QUIT = 105
HWND_MESSAGE = ctypes.c_void_p(
    (1 << (8 * ctypes.sizeof(ctypes.c_void_p))) - 3
)

u = ctypes.WinDLL("user32", use_last_error=True)
u.RegisterHotKey.argtypes = [ctypes.c_void_p, ctypes.c_int,
                             ctypes.c_uint32, ctypes.c_uint32]
u.RegisterHotKey.restype = ctypes.c_int
u.UnregisterHotKey.argtypes = [ctypes.c_void_p, ctypes.c_int]
u.UnregisterHotKey.restype = ctypes.c_int
u.FindWindowExW.argtypes = [ctypes.c_void_p, ctypes.c_void_p,
                            ctypes.c_wchar_p, ctypes.c_wchar_p]
u.FindWindowExW.restype = ctypes.c_void_p
u.PostMessageW.argtypes = [ctypes.c_void_p, ctypes.c_uint,
                           ctypes.c_size_t, ctypes.c_ssize_t]
u.PostMessageW.restype = ctypes.c_int

PASS = 0


def check(ok, message):
    global PASS
    if not ok:
        raise AssertionError("FAIL: " + message)
    PASS += 1
    print("PASS: " + message)


def try_register(ident, mods, vk):
    ctypes.set_last_error(0)
    ok = u.RegisterHotKey(None, ident, mods | MOD_NOREPEAT, vk)
    err = ctypes.get_last_error()
    if ok:
        u.UnregisterHotKey(None, ident)
    return bool(ok), err


def owned_by_someone(mods, vk, ident):
    ok, err = try_register(ident, mods, vk)
    return not ok and err == ERROR_HOTKEY_ALREADY_REGISTERED


def running_sunshot():
    try:
        out = subprocess.check_output(
            ["tasklist", "/FI", "IMAGENAME eq sunshot.exe", "/NH"],
            stderr=subprocess.DEVNULL)
        return b"sunshot.exe" in out.lower()
    except Exception:
        return False


def quit_via_tray():
    hwnd = u.FindWindowExW(HWND_MESSAGE, None,
                           "SunshotTrayWindow", "Sunshot Tray")
    if not hwnd:
        return False
    return bool(u.PostMessageW(ctypes.c_void_p(hwnd), WM_COMMAND, CMD_QUIT, 0))


def read_run_value():
    try:
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, RUN_KEY, 0,
                            winreg.KEY_READ) as key:
            return winreg.QueryValueEx(key, RUN_VALUE)
    except OSError:
        return None


def restore_run_value(original):
    try:
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, RUN_KEY, 0,
                            winreg.KEY_SET_VALUE) as key:
            if original is None:
                try:
                    winreg.DeleteValue(key, RUN_VALUE)
                except OSError:
                    pass
            else:
                winreg.SetValueEx(key, RUN_VALUE, 0, original[1], original[0])
    except OSError:
        pass


def real_exe_check():
    """settings.json -> Dart -> FFI -> Rust -> RegisterHotKey."""
    check(os.path.isfile(EXE), "delivered sunshot.exe exists")

    if running_sunshot():
        check(quit_via_tray(),
              "existing Sunshot instance told to exit via the tray")
        for _ in range(25):
            if not running_sunshot():
                break
            time.sleep(0.2)
        check(not running_sunshot(),
              "old instance exited (restart required to load the new AOT)")

    original = read_run_value()
    tmp = tempfile.mkdtemp(prefix="sunshot-prtsc-")
    proc = None
    try:
        appdata = os.path.join(tmp, "APPDATA")
        os.makedirs(os.path.join(appdata, "Sunshot"))
        settings = {
            "copyClosesWindow": True,
            "startMinimized": True,
            "clipboardFullResolution": True,
            "printScreenHotkey": False,
            "magnifier": True,
            "autoCopyToClipboard": False,
            "launchAtStartup": False,
            "themeMode": "system",
            "hotkeys": [
                {"mods": MOD_CONTROL, "vk": VK_SNAPSHOT},
                {"mods": MOD_CONTROL | MOD_ALT, "vk": 0x78},
                {"mods": MOD_CONTROL | MOD_ALT, "vk": 0x79},
            ],
        }
        with open(os.path.join(appdata, "Sunshot", "settings.json"), "w",
                  encoding="utf-8") as handle:
            json.dump(settings, handle)

        env = dict(os.environ)
        env["APPDATA"] = appdata
        proc = subprocess.Popen([EXE], cwd=ROOT, env=env)

        owned = False
        for _ in range(60):
            time.sleep(0.25)
            if owned_by_someone(MOD_CONTROL, VK_SNAPSHOT, 800):
                owned = True
                break
        check(owned,
              "real exe loaded Ctrl+PrintScreen from settings.json and "
              "registered it as a global hotkey")
        check(proc.poll() is None, "real exe stayed alive after registration")
    finally:
        if proc is not None:
            quit_via_tray()
            for _ in range(20):
                if proc.poll() is not None:
                    break
                time.sleep(0.2)
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    proc.kill()
        restore_run_value(original)
        shutil.rmtree(tmp, ignore_errors=True)


def dll_check():
    """Configure the delivered DLL and prove it owns / reports the hotkey."""
    lib = ctypes.CDLL(DLL)
    lib.sunshot_init.argtypes = []
    lib.sunshot_init.restype = ctypes.c_int32
    lib.sunshot_set_hotkeys.argtypes = [ctypes.c_int32] * 7 + [ctypes.c_char_p]
    lib.sunshot_set_hotkeys.restype = ctypes.c_int32
    lib.sunshot_poll_event.argtypes = []
    lib.sunshot_poll_event.restype = ctypes.c_void_p
    lib.sunshot_free_string.argtypes = [ctypes.c_void_p]
    lib.sunshot_free_string.restype = None

    check(lib.sunshot_init() != 0, "native tray / hotkey thread started")

    labels = ("Ctrl + Print Screen\tCtrl + Alt + F9\tCtrl + Alt + F10"
              ).encode("utf-8")

    def configure(region_mods, region_vk):
        # Slots 1/2 use combinations that never collide with Sunshot's
        # defaults (Ctrl+Shift+A/W/S).
        return lib.sunshot_set_hotkeys(region_mods, region_vk,
                                       3, 0x78, 3, 0x79, 0, labels)

    def drain():
        out = []
        for _ in range(64):
            ptr = lib.sunshot_poll_event()
            if not ptr:
                break
            try:
                out.append(ctypes.string_at(ptr).decode("utf-8", "replace"))
            finally:
                lib.sunshot_free_string(ctypes.c_void_p(ptr))
        return out

    time.sleep(1.0)
    drain()  # discard startup hotkey_failed events from default registrations

    check(configure(MOD_CONTROL, VK_SNAPSHOT) != 0,
          "sunshot_set_hotkeys accepts Ctrl+PrintScreen")
    owned = False
    for _ in range(12):
        time.sleep(0.3)
        if owned_by_someone(MOD_CONTROL, VK_SNAPSHOT, 700):
            owned = True
            break
        configure(MOD_CONTROL, VK_SNAPSHOT)
    check(owned,
          "delivered DLL owns Ctrl+PrintScreen (re-registering fails with 1409)")

    events = [json.loads(e) for e in drain() if e.strip().startswith("{")]
    failures = [e for e in events if e.get("type") == "hotkey_failed"]
    check(not any(e.get("slot") == "region" for e in failures),
          "no hotkey_failed for the region slot (%r)" % failures)

    check(configure(MOD_WIN, VK_SNAPSHOT) != 0,
          "sunshot_set_hotkeys accepts the Win+PrintScreen request")
    reported = False
    for _ in range(12):
        time.sleep(0.3)
        events = [json.loads(e) for e in drain()
                  if e.strip().startswith("{")]
        if any(e.get("type") == "hotkey_failed" and
               e.get("slot") == "region" for e in events):
            reported = True
            break
        configure(MOD_WIN, VK_SNAPSHOT)
    check(reported, "Win+PrintScreen failure is reported as hotkey_failed")

    configure(MOD_CONTROL | MOD_SHIFT, 0x41)


def main():
    check(os.path.isfile(DLL), "delivered sunshot_native.dll exists")

    # --- 1. Raw Win32 registration matrix ---------------------------------
    for ident, (mods, name) in enumerate(
        [
            (MOD_CONTROL, "Ctrl + Print Screen"),
            (MOD_ALT, "Alt + Print Screen"),
            (MOD_SHIFT, "Shift + Print Screen"),
            (MOD_CONTROL | MOD_SHIFT, "Ctrl + Shift + Print Screen"),
            (MOD_CONTROL | MOD_ALT, "Ctrl + Alt + Print Screen"),
            (MOD_CONTROL | MOD_WIN, "Ctrl + Win + Print Screen"),
        ],
        start=500,
    ):
        ok, err = try_register(ident, mods, VK_SNAPSHOT)
        check(ok, "%s is registerable (err=%d)" % (name, err))

    ok, err = try_register(599, MOD_WIN, VK_SNAPSHOT)
    check(not ok and err == ERROR_HOTKEY_ALREADY_REGISTERED,
          "Win + Print Screen is reserved by Windows (err=%d)" % err)

    # A bare PrintScreen may already be owned by the OS / another Sunshot;
    # the modifier combinations above deliberately avoid that slot.
    real_exe_check()
    dll_check()
    print("\nALL PRINT SCREEN HOTKEY CHECKS PASSED (%d)" % PASS)


if __name__ == "__main__":
    main()
