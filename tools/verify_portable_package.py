"""Extracts the generated portable archive and runs it for real.

Checks that:
  * the archive contains a clean Sunshot/ folder (no build intermediates)
  * `portable.txt` makes the app read settings from the program directory
    instead of %APPDATA%
  * launching that copy registers its OWN exe path for startup

The HKCU Run value is always restored. Run: python tools\\verify_portable_package.py
"""

import ctypes
import glob
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import winreg
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DIST = os.path.join(ROOT, "dist")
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
    user32 = ctypes.WinDLL("user32", use_last_error=True)
    user32.FindWindowExW.argtypes = [ctypes.c_void_p, ctypes.c_void_p,
                                     ctypes.c_wchar_p, ctypes.c_wchar_p]
    user32.FindWindowExW.restype = ctypes.c_void_p
    return user32.FindWindowExW(ctypes.c_void_p((1 << 64) - 3), None,
                                "SunshotTrayWindow", "Sunshot Tray") or 0


def quit_exe(proc):
    user32 = ctypes.WinDLL("user32", use_last_error=True)
    user32.PostMessageW.argtypes = [ctypes.c_void_p, ctypes.c_uint,
                                    ctypes.c_size_t, ctypes.c_ssize_t]
    hwnd = tray_window()
    if hwnd:
        user32.PostMessageW(ctypes.c_void_p(hwnd), 0x0111, 105, 0)
    for _ in range(40):
        if proc.poll() is not None:
            return True
        time.sleep(0.2)
    proc.terminate()
    return False


def main():
    archives = sorted(glob.glob(os.path.join(DIST, "Sunshot-*-portable-win-x64.zip")),
                      key=os.path.getmtime)
    check(bool(archives), "portable zip exists in dist/")
    if not archives:
        return 1
    archive_path = archives[-1]
    print("  archive: " + archive_path)

    if tray_window():
        print("NOTE a Sunshot instance is running; the executable check is skipped")
        print("\n%d passed, %d failed" % (PASSES, FAILURES))
        return 1 if FAILURES else 0

    work = tempfile.mkdtemp(prefix="sunshot-portable-check-")
    appdata = tempfile.mkdtemp(prefix="sunshot-portable-appdata-")
    original = read_value()
    proc = None
    try:
        with zipfile.ZipFile(archive_path) as archive:
            check(archive.testzip() is None, "zip passes CRC check")
            names = archive.namelist()
            archive.extractall(work)
        package = os.path.join(work, "Sunshot")
        needed = {"Sunshot/sunshot.exe", "Sunshot/flutter_windows.dll",
                  "Sunshot/sunshot_native.dll", "Sunshot/data/app.so",
                  "Sunshot/data/icudtl.dat", "Sunshot/portable.txt",
                  "Sunshot/README.txt",
                  "Sunshot/data/flutter_assets/fonts/MaterialIcons-Regular.otf"}
        check(needed.issubset(set(names)), "archive contains all runtime files")
        check(not any(n.endswith((".7z", ".pdb", ".log", "cmake_install.cmake"))
                      for n in names),
              "archive has no build leftovers")
        check(all(n.startswith("Sunshot/") for n in names),
              "archive extracts into a single Sunshot/ folder")

        exe = os.path.join(package, "sunshot.exe")
        with open(os.path.join(package, "settings.json"), "w", encoding="utf-8") as handle:
            json.dump({"launchAtStartup": True, "startMinimized": True,
                       "printScreenHotkey": False}, handle)

        env = dict(os.environ)
        env["APPDATA"] = appdata  # deliberately empty on the user-profile side
        proc = subprocess.Popen([exe], cwd=package, env=env,
                                stdout=subprocess.DEVNULL,
                                stderr=subprocess.DEVNULL)
        for _ in range(120):
            if tray_window() and proc.poll() is None:
                break
            time.sleep(0.1)
        check(bool(tray_window()), "extracted portable exe starts and creates the tray")

        expected = '"%s"' % os.path.abspath(exe)
        observed = None
        for _ in range(60):
            entry = read_value()
            if entry:
                observed = entry[0]
                if isinstance(observed, str) and observed.lower() == expected.lower():
                    break
            time.sleep(0.2)
        check(observed is not None and observed.lower() == expected.lower(),
              "portable settings.json is honoured and registers the extracted exe (%r)"
              % observed)
        check(not os.path.exists(os.path.join(appdata, "Sunshot", "settings.json")),
              "no settings.json is written into the isolated %APPDATA%")
    finally:
        if proc is not None and proc.poll() is None:
            check(quit_exe(proc), "portable exe exits gracefully via tray quit")
        restore(original)
        check(read_value() == original,
              "original Run value restored (no lasting registry change)")
        shutil.rmtree(work, ignore_errors=True)
        shutil.rmtree(appdata, ignore_errors=True)

    print("\n%d passed, %d failed" % (PASSES, FAILURES))
    return 1 if FAILURES else 0


if __name__ == "__main__":
    sys.exit(main())
