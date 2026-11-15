"""End-to-end check for the "launch at startup" option.

Loads the *delivered* native DLL, writes the real HKCU\\...\\Run\\Sunshot
value, reads it back with winreg, and always restores whatever was there
before. Run from the repository root:

    python tools\\verify_autostart.py

No elevation is required (HKCU only). The script never starts Sunshot.
"""

import ctypes
import json
import os
import subprocess
import sys
import tempfile
import time
import winreg

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DLL = os.path.join(ROOT, "build", "windows", "manual", "runner", "sunshot_native.dll")
EXE = os.path.join(ROOT, "build", "windows", "manual", "runner", "sunshot.exe")
SUBKEY = r"Software\Microsoft\Windows\CurrentVersion\Run"
VALUE = "Sunshot"

PASSES = 0
FAILURES = 0


def check(condition, label):
    global PASSES, FAILURES
    if condition:
        PASSES += 1
        print("PASS " + label)
    else:
        FAILURES += 1
        print("FAIL " + label)


def read_value():
    """Returns (data, type) or None when the value is absent."""
    try:
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, SUBKEY, 0, winreg.KEY_READ) as key:
            return winreg.QueryValueEx(key, VALUE)
    except OSError:
        return None


def restore(original):
    with winreg.CreateKeyEx(winreg.HKEY_CURRENT_USER, SUBKEY, 0, winreg.KEY_SET_VALUE) as key:
        if original is None:
            try:
                winreg.DeleteValue(key, VALUE)
            except FileNotFoundError:
                pass
        else:
            data, kind = original
            winreg.SetValueEx(key, VALUE, 0, kind, data)


def tray_window():
    """HWND of the running instance's tray window, or 0."""
    user32 = ctypes.WinDLL("user32", use_last_error=True)
    user32.FindWindowExW.argtypes = [ctypes.c_void_p, ctypes.c_void_p,
                                     ctypes.c_wchar_p, ctypes.c_wchar_p]
    user32.FindWindowExW.restype = ctypes.c_void_p
    message_only = ctypes.c_void_p((1 << 64) - 3)  # HWND_MESSAGE
    return user32.FindWindowExW(message_only, None,
                                "SunshotTrayWindow", "Sunshot Tray") or 0


def quit_exe(proc):
    user32 = ctypes.WinDLL("user32", use_last_error=True)
    user32.PostMessageW.argtypes = [ctypes.c_void_p, ctypes.c_uint,
                                    ctypes.c_size_t, ctypes.c_ssize_t]
    hwnd = tray_window()
    if hwnd:
        user32.PostMessageW(ctypes.c_void_p(hwnd), 0x0111, 105, 0)
    for _ in range(30):
        if proc.poll() is not None:
            return True
        time.sleep(0.2)
    proc.terminate()
    return False


def launch_with_preference(launch_at_startup, settings_dir):
    """Starts the real exe with an isolated APPDATA and waits for its tray."""
    os.makedirs(os.path.join(settings_dir, "Sunshot"), exist_ok=True)
    with open(os.path.join(settings_dir, "Sunshot", "settings.json"),
              "w", encoding="utf-8") as handle:
        json.dump({"launchAtStartup": launch_at_startup,
                   "startMinimized": True,
                   "printScreenHotkey": False}, handle)
    env = dict(os.environ)
    env["APPDATA"] = settings_dir
    proc = subprocess.Popen([EXE], cwd=os.path.dirname(EXE), env=env,
                            stdout=subprocess.DEVNULL,
                            stderr=subprocess.DEVNULL)
    for _ in range(100):
        if tray_window() and proc.poll() is None:
            return proc
        time.sleep(0.1)
    return proc


def verify_real_exe(lib):
    """Dart -> FFI -> Rust -> HKCU integration, using the delivered exe."""
    print("\n--- real executable ---")
    if tray_window():
        print("NOTE a Sunshot instance is already running; skipped exe test"
              " (single-instance mutex)")
        return
    expected = '"%s"' % os.path.abspath(EXE)
    tmp = tempfile.mkdtemp(prefix="sunshot-autostart-")
    try:
        # 1. A persisted "on" preference must register the *portable* exe.
        proc = launch_with_preference(True, tmp)
        try:
            observed = None
            for _ in range(60):
                entry = read_value()
                if entry:
                    observed = entry[0]
                    if isinstance(observed, str) and observed.lower() == expected.lower():
                        break
                time.sleep(0.2)
            check(observed is not None and observed.lower() == expected.lower(),
                  "launching with launchAtStartup=true writes the Run value (%r)" % observed)
            check(lib.sunshot_autostart_enabled() == 1,
                  "native state agrees after real exe startup")
        finally:
            check(quit_exe(proc), "exe exits gracefully via tray quit")
        time.sleep(0.5)

        # 2. A persisted "off" preference must clean the entry on startup.
        lib.sunshot_set_autostart(1, os.path.abspath(EXE).encode("utf-8"))
        check(read_value() is not None, "precondition: Run entry present before disabling")
        proc = launch_with_preference(False, tmp)
        try:
            gone = False
            for _ in range(60):
                if read_value() is None:
                    gone = True
                    break
                time.sleep(0.2)
            check(gone, "launching with launchAtStartup=false removes the Run value")
        finally:
            check(quit_exe(proc), "second exe exits gracefully via tray quit")
    finally:
        # The app may have written crashpad logs into the isolated APPDATA.
        try:
            for base, dirs, files in os.walk(tmp, topdown=False):
                for name in files:
                    os.unlink(os.path.join(base, name))
                for name in dirs:
                    os.rmdir(os.path.join(base, name))
            os.rmdir(tmp)
        except OSError:
            pass


def main():
    check(os.path.isfile(DLL), "delivered sunshot_native.dll exists")
    check(os.path.isfile(EXE), "delivered sunshot.exe exists")
    if not (os.path.isfile(DLL) and os.path.isfile(EXE)):
        return 1

    lib = ctypes.CDLL(DLL)
    lib.sunshot_autostart_enabled.argtypes = []
    lib.sunshot_autostart_enabled.restype = ctypes.c_int32
    lib.sunshot_set_autostart.argtypes = [ctypes.c_int32, ctypes.c_char_p]
    lib.sunshot_set_autostart.restype = ctypes.c_int32

    original = read_value()
    try:
        # Enable with the real delivery executable.
        ok = lib.sunshot_set_autostart(1, os.path.abspath(EXE).encode("utf-8"))
        check(ok == 1, "set_autostart(1, exe) succeeds")
        entry = read_value()
        expected = '"%s"' % os.path.abspath(EXE)
        check(entry is not None and entry[1] == winreg.REG_SZ,
              "Run value is REG_SZ")
        data = entry[0] if entry else None
        check(isinstance(data, str) and data.lower() == expected.lower(),
              "Run command is the quoted absolute exe path (%r)" % data)
        check(lib.sunshot_autostart_enabled() == 1,
              "autostart_enabled() reports registered")

        # A missing exe path must fail rather than write a broken command.
        ok = lib.sunshot_set_autostart(1, None)
        check(ok == 0, "set_autostart(1, NULL) refuses a missing path")
        check(read_value() == entry, "a rejected write leaves the value intact")

        # Portable installs may live in a folder with spaces / non-ASCII.
        folder = tempfile.mkdtemp(prefix="Sunshot portable ")
        try:
            moved_exe = os.path.join(folder, "sunshot.exe")
            with open(moved_exe, "wb") as handle:
                handle.write(b"MZ")
            ok = lib.sunshot_set_autostart(1, moved_exe.encode("utf-8"))
            check(ok == 1, "re-applying with a moved portable path succeeds")
            moved_entry = read_value()
            moved_value = moved_entry[0] if moved_entry else None
            check(moved_value == '"%s"' % os.path.abspath(moved_exe),
                  "path with spaces is quoted and canonicalised (%r)" % moved_value)
            check(isinstance(moved_value, str)
                  and not moved_value.startswith('"\\\\?\\'),
                  "the \\\\?\\ prefix from canonicalize is stripped")
        finally:
            try:
                os.unlink(moved_exe)
                os.rmdir(folder)
            except OSError:
                pass

        # Disable restores the previous state; disabling twice is harmless.
        check(lib.sunshot_set_autostart(0, None) == 1,
              "set_autostart(0) removes the Run value")
        check(read_value() is None, "Run value is gone after disabling")
        check(lib.sunshot_autostart_enabled() == 0,
              "autostart_enabled() reports absent")
        check(lib.sunshot_set_autostart(0, None) == 1,
              "disabling is idempotent")

        verify_real_exe(lib)
    finally:
        restore(original)
        check(read_value() == original,
              "original Run value restored (no lasting registry change)")

    print("\n%d passed, %d failed" % (PASSES, FAILURES))
    return 1 if FAILURES else 0


if __name__ == "__main__":
    sys.exit(main())
