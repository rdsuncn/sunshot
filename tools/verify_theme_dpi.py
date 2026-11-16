"""End-to-end checks for the three live-adaptation features.

  * Windows light/dark theme is followed live (no restart) and can be
    overridden manually; the native title bar follows too
  * "auto copy to clipboard" writes the clipboard on selection confirm and
    keeps the overlay open; with the switch off nothing is written
  * the capture toolbar AND the inline annotation editor chrome follow the
    UI theme live (a Windows theme switch repaints the frozen overlay)
  * a display/DPI change notification is handled while an overlay is frozen,
    and the overlay still renders the desktop afterwards

The real exe is launched with an isolated APPDATA. The Windows theme value
HKCU\\...\\Themes\\Personalize\\AppsUseLightTheme is temporarily toggled and
ALWAYS restored in a finally block, then broadcast back so other apps settle.

Run: python tools/verify_theme_dpi.py
Requires: no other sunshot.exe running (single-instance mutex).
"""

import ctypes
import json
import os
import shutil
import subprocess
import tempfile
import time
import winreg
from ctypes import wintypes

ROOT = os.path.join(
    os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
    "build", "windows", "manual", "runner",
)
EXE = os.path.join(ROOT, "sunshot.exe")
DLL = os.path.join(ROOT, "sunshot_native.dll")

u = ctypes.WinDLL("user32", use_last_error=True)
k = ctypes.WinDLL("kernel32", use_last_error=True)
dwm = ctypes.WinDLL("dwmapi", use_last_error=True)

try:
    u.SetProcessDPIAware()
except (AttributeError, OSError):
    pass


class RECT(ctypes.Structure):
    _fields_ = [("left", wintypes.LONG), ("top", wintypes.LONG),
                ("right", wintypes.LONG), ("bottom", wintypes.LONG)]


class POINT(ctypes.Structure):
    _fields_ = [("x", wintypes.LONG), ("y", wintypes.LONG)]


class _RawImage(ctypes.Structure):
    _fields_ = [("data", ctypes.POINTER(ctypes.c_ubyte)),
                ("len", ctypes.c_uint64),
                ("width", ctypes.c_int),
                ("height", ctypes.c_int),
                ("ok", ctypes.c_int)]


u.FindWindowExW.argtypes = [ctypes.c_void_p, ctypes.c_void_p,
                            ctypes.c_wchar_p, ctypes.c_wchar_p]
u.FindWindowExW.restype = ctypes.c_void_p
u.GetWindowThreadProcessId.argtypes = [ctypes.c_void_p,
                                       ctypes.POINTER(wintypes.DWORD)]
u.IsWindowVisible.argtypes = [ctypes.c_void_p]
u.IsWindowVisible.restype = ctypes.c_int
u.GetWindowRect.argtypes = [ctypes.c_void_p, ctypes.POINTER(RECT)]
u.GetWindowRect.restype = ctypes.c_int
u.PostMessageW.argtypes = [ctypes.c_void_p, ctypes.c_uint,
                           ctypes.c_size_t, ctypes.c_ssize_t]
u.PostMessageW.restype = ctypes.c_int
u.SetForegroundWindow.argtypes = [ctypes.c_void_p]
u.BringWindowToTop.argtypes = [ctypes.c_void_p]
u.SetWindowPos.argtypes = [ctypes.c_void_p, ctypes.c_void_p,
                           ctypes.c_int, ctypes.c_int, ctypes.c_int,
                           ctypes.c_int, ctypes.c_uint]
u.SetWindowPos.restype = ctypes.c_int
u.GetForegroundWindow.restype = ctypes.c_void_p
u.GetWindowThreadProcessId.restype = wintypes.DWORD
u.AttachThreadInput.argtypes = [wintypes.DWORD, wintypes.DWORD,
                                wintypes.BOOL]
u.AttachThreadInput.restype = wintypes.BOOL
k.GetCurrentThreadId.restype = wintypes.DWORD
u.SetCursorPos.argtypes = [ctypes.c_int, ctypes.c_int]
u.GetSystemMetrics.argtypes = [ctypes.c_int]
u.GetSystemMetrics.restype = ctypes.c_int
u.SwitchToThisWindow.argtypes = [ctypes.c_void_p, ctypes.c_int]
u.GetClipboardSequenceNumber.restype = ctypes.c_uint32
u.keybd_event.argtypes = [ctypes.c_ubyte, ctypes.c_ubyte,
                          ctypes.c_uint32, ctypes.c_size_t]
dwm.DwmGetWindowAttribute.argtypes = [ctypes.c_void_p, ctypes.c_uint32,
                                      ctypes.c_void_p, ctypes.c_uint32]

HWND_MESSAGE = ctypes.c_void_p((1 << 64) - 3)
WM_COMMAND, WM_SETTINGCHANGE, WM_DISPLAYCHANGE = 0x0111, 0x001A, 0x007E
CMD_FULL, CMD_QUIT = 102, 105
KEYUP, VK_ESCAPE, VK_A = 0x0002, 0x1B, 0x41
DWMWA_USE_IMMERSIVE_DARK_MODE = 20
HWND_TOPMOST = ctypes.c_void_p((1 << 64) - 1)
HWND_NOTOPMOST = ctypes.c_void_p((1 << 64) - 2)
SWP_NOSIZE, SWP_NOMOVE, SWP_NOACTIVATE = 0x0001, 0x0002, 0x0010
THEME_KEY = r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"
THEME_VALUE = "AppsUseLightTheme"


def check(ok, message):
    print(("PASS: " if ok else "FAIL: ") + message, flush=True)
    if not ok:
        raise AssertionError(message)


def find_window(parent, cls, title, pid=None):
    after = 0
    for _ in range(80):
        h = u.FindWindowExW(parent, ctypes.c_void_p(after), cls, title)
        if not h:
            return 0
        if pid is None:
            return h
        p = wintypes.DWORD()
        u.GetWindowThreadProcessId(ctypes.c_void_p(h), ctypes.byref(p))
        if p.value == pid:
            return h
        after = h
    return 0


def wait_until(predicate, timeout, label):
    deadline = time.time() + timeout
    while time.time() < deadline:
        if predicate():
            return True
        time.sleep(0.1)
    print("  timeout waiting for:", label, flush=True)
    return False


def press_key(vk):
    u.keybd_event(vk, 0, 0, 0)
    time.sleep(0.05)
    u.keybd_event(vk, 0, KEYUP, 0)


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
    # A synthetic ALT press unlocks the foreground-window restriction.
    u.keybd_event(0x12, 0, 0, 0)  # VK_MENU
    u.keybd_event(0x12, 0, KEYUP, 0)
    u.BringWindowToTop(target)
    u.SetForegroundWindow(target)
    u.SwitchToThisWindow(target, 1)
    if attached:
        u.AttachThreadInput(cur_tid, fg_tid, False)
    return u.GetForegroundWindow() == hwnd


def focus_and_press(hwnd, vk):
    """keybd_event goes to the FOREGROUND window. A theme broadcast can hand
    focus to another app, so re-activate the (already topmost) test window
    before every shortcut."""
    if not force_foreground(hwnd):
        print("  [focus] WARNING: foreground window is still another app",
              flush=True)
    time.sleep(0.3)
    press_key(vk)


# --------------------------------------------------------------------------
# Windows theme registry (saved and restored no matter what happens below).
# --------------------------------------------------------------------------
def read_theme_registry():
    try:
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, THEME_KEY, 0,
                            winreg.KEY_READ) as key:
            value, _ = winreg.QueryValueEx(key, THEME_VALUE)
            return int(value)
    except FileNotFoundError:
        return None
    except OSError:
        return None


def write_theme_registry(value):
    with winreg.CreateKeyEx(winreg.HKEY_CURRENT_USER, THEME_KEY, 0,
                            winreg.KEY_WRITE) as key:
        if value is None:
            try:
                winreg.DeleteValue(key, THEME_VALUE)
            except FileNotFoundError:
                pass
        else:
            winreg.SetValueEx(key, THEME_VALUE, 0, winreg.REG_DWORD,
                              int(value))


def nudge_app(reason="theme"):
    """Post directly to Sunshot's hidden top-level watcher window. Message
    delivery is immediate; the 1-second poll is the fallback."""
    watcher = find_window(None, "SunshotSystemWatcher",
                          "Sunshot System Watcher")
    if watcher:
        msg = WM_SETTINGCHANGE if reason == "theme" else WM_DISPLAYCHANGE
        u.PostMessageW(ctypes.c_void_p(watcher), msg, 0, 0)
    return bool(watcher)


# --------------------------------------------------------------------------
# Screen pixel helpers (same BitBlt path as the product).
# --------------------------------------------------------------------------
def capture_region(x, y, w, h):
    lib = ctypes.CDLL(DLL)
    lib.sunshot_capture.argtypes = [ctypes.c_int] * 4
    lib.sunshot_capture.restype = ctypes.POINTER(_RawImage)
    lib.sunshot_free_image.argtypes = [ctypes.POINTER(_RawImage)]
    p = lib.sunshot_capture(x, y, w, h)
    if not p:
        return None
    r = p.contents
    if not r.ok:
        lib.sunshot_free_image(p)
        return None
    buf = ctypes.string_at(r.data, r.len)
    lib.sunshot_free_image(p)
    return buf


def mean_brightness(buf, w, h):
    if buf is None:
        return -1.0
    total, count = 0.0, 0
    step = 8
    for sy in range(0, h, step):
        base = sy * w * 4
        for sx in range(0, w, step):
            o = base + sx * 4
            if o + 2 >= len(buf):
                continue
            total += (buf[o] * 0.299 + buf[o + 1] * 0.587 +
                      buf[o + 2] * 0.114)
            count += 1
    return total / count if count else -1.0


def launcher_brightness(hwnd):
    """Average luminance of the launcher's list area (below the blue header,
    above the footer). Light theme ~250, dark theme ~25."""
    rect = RECT()
    if not u.GetWindowRect(ctypes.c_void_p(hwnd), ctypes.byref(rect)):
        return -1.0
    w = rect.right - rect.left
    h = rect.bottom - rect.top
    x = rect.left + max(20, w // 20)
    y = rect.top + int(h * 0.25)
    rw = w - 2 * max(20, w // 20)
    rh = int(h * 0.55)
    if rw <= 0 or rh <= 0:
        return -1.0
    return mean_brightness(capture_region(x, y, rw, rh), rw, rh)


def screen_dpr():
    """Physical pixels per logical pixel, from the product's own C ABI."""
    lib = ctypes.CDLL(DLL)
    lib.sunshot_screen_info.restype = ctypes.c_void_p
    lib.sunshot_free_string.argtypes = [ctypes.c_void_p]
    ptr = lib.sunshot_screen_info()
    if not ptr:
        return 1.0
    raw = ctypes.string_at(ptr).decode("utf-8")
    lib.sunshot_free_string(ctypes.c_void_p(ptr))
    return float(json.loads(raw).get("dpr", 1.0))


def move_cursor_away():
    """Keep the pixel loupe clear of the toolbar probe area."""
    u.SetCursorPos(u.GetSystemMetrics(76) + 1200,
                   u.GetSystemMetrics(77) + 900)
    time.sleep(0.4)


def overlay_panel_brightness(hwnd, x_logical=12.0, width_logical=420.0):
    """Average luminance of a horizontal strip near the top of the overlay.

    Callers pick `x_logical` to target a specific floating panel. Light
    chrome ~250, dark chrome ~40.
    """
    rect = RECT()
    if not u.GetWindowRect(ctypes.c_void_p(hwnd), ctypes.byref(rect)):
        return -1.0
    dpr = screen_dpr()
    x = rect.left + int(x_logical * dpr)
    y = rect.top + int(12 * dpr)
    w = min(int(width_logical * dpr),
            rect.right - rect.left - int(x_logical * dpr) - int(20 * dpr))
    h = min(int(36 * dpr),
            rect.bottom - rect.top - int(20 * dpr))
    if w <= 0 or h <= 0:
        return -1.0
    return mean_brightness(capture_region(x, y, w, h), w, h)


def selection_panel_brightness(hwnd, inset_logical=300.0,
                               width_logical=150.0):
    """Sample the right-aligned 474x58 selection toolbar."""
    rect = RECT()
    if not u.GetWindowRect(ctypes.c_void_p(hwnd), ctypes.byref(rect)):
        return -1.0
    dpr = screen_dpr()
    view_width = (rect.right - rect.left) / dpr
    x_logical = max(8.0, view_width - inset_logical)
    return overlay_panel_brightness(hwnd, x_logical, width_logical)


def editor_panel_brightness(hwnd, inset_logical=600.0, width_logical=150.0):
    """Sample the right-aligned 730x92 inline annotation toolbar.

    Both floating toolbars now sit on the RIGHT edge of a full-screen
    selection. Sampling from the right avoids measuring the left-hand mode
    switch / hint bar or the bare desktop underneath.
    """
    rect = RECT()
    if not u.GetWindowRect(ctypes.c_void_p(hwnd), ctypes.byref(rect)):
        return -1.0
    dpr = screen_dpr()
    view_width = (rect.right - rect.left) / dpr
    x_logical = max(8.0, view_width - inset_logical)
    return overlay_panel_brightness(hwnd, x_logical, width_logical)


def screen_nonblack_ratio():
    x, y = u.GetSystemMetrics(76), u.GetSystemMetrics(77)
    w, h = u.GetSystemMetrics(78), u.GetSystemMetrics(79)
    buf = capture_region(x, y, w, h)
    if buf is None:
        return 0.0
    nonblack, total = 0, 0
    step = 16
    for sy in range(0, h, step):
        base = sy * w * 4
        for sx in range(0, w, step):
            o = base + sx * 4
            if o + 2 >= len(buf):
                continue
            total += 1
            if max(buf[o], buf[o + 1], buf[o + 2]) > 24:
                nonblack += 1
    return nonblack / total if total else 0.0


def titlebar_dark(hwnd):
    value = ctypes.c_int(-1)
    hr = dwm.DwmGetWindowAttribute(
        ctypes.c_void_p(hwnd), DWMWA_USE_IMMERSIVE_DARK_MODE,
        ctypes.byref(value), ctypes.sizeof(value))
    return bool(value.value) if hr == 0 else None


# --------------------------------------------------------------------------
def verify_abi():
    print("\n--- live theme / DPI C ABI ---", flush=True)
    lib = ctypes.CDLL(DLL)
    for name in ("sunshot_screen_info", "sunshot_system_theme",
                 "sunshot_set_titlebar_theme", "sunshot_apply_display_change"):
        check(hasattr(lib, name), "export " + name)

    lib.sunshot_screen_info.restype = ctypes.c_void_p
    lib.sunshot_free_string.argtypes = [ctypes.c_void_p]
    ptr = lib.sunshot_screen_info()
    raw = ctypes.string_at(ptr).decode("utf-8")
    lib.sunshot_free_string(ctypes.c_void_p(ptr))
    info = json.loads(raw)
    check(bool(info.get("sig")),
          "screen_info reports a monitor/DPI signature: " +
          str(info.get("sig")))
    check(info["w"] > 0 and info["h"] > 0 and info["dpr"] >= 1.0,
          "screen_info reports live bounds + DPI: "
          "%sx%s @ %s" % (info["w"], info["h"], info["dpr"]))

    lib.sunshot_system_theme.restype = ctypes.c_int
    theme = lib.sunshot_system_theme()
    check(theme in (0, 1, -1), "system_theme returns a valid code (%d)" % theme)
    reg = read_theme_registry()
    if reg is not None and theme >= 0:
        check(theme == (1 if reg else 0),
              "system_theme matches the Windows registry value")

    lib.sunshot_apply_display_change.restype = ctypes.c_int
    check(lib.sunshot_apply_display_change() == 1,
          "apply_display_change is callable without a crash")


def launch(settings, tag):
    tmp = tempfile.mkdtemp(prefix="sunshot-" + tag + "-")
    cfg = os.path.join(tmp, "Sunshot")
    os.makedirs(cfg, exist_ok=True)
    with open(os.path.join(cfg, "settings.json"), "w",
              encoding="utf-8") as fp:
        json.dump(settings, fp)
    env = dict(os.environ)
    env["APPDATA"] = tmp
    proc = subprocess.Popen([EXE], cwd=ROOT, env=env)
    return proc, tmp


def open_instance(settings, tag):
    proc, tmp = launch(settings, tag)
    tray = main = 0
    for _ in range(160):
        tray = find_window(HWND_MESSAGE, "SunshotTrayWindow",
                           "Sunshot Tray", proc.pid)
        main = find_window(None, "FLUTTER_RUNNER_WIN32_WINDOW",
                           "Sunshot", proc.pid)
        if tray and main:
            break
        time.sleep(0.1)
    check(bool(tray and main), "%s: tray + Flutter window created" % tag)
    check(wait_until(lambda: bool(u.IsWindowVisible(ctypes.c_void_p(main))),
                     10.0, tag + " launcher visible"),
          "%s: launcher is visible (startMinimized=false)" % tag)
    u.SwitchToThisWindow(ctypes.c_void_p(main), 1)
    u.BringWindowToTop(ctypes.c_void_p(main))
    # A background automation process is often refused foreground activation,
    # so an unrelated window (e.g. a browser) can cover the launcher and its
    # screenshot would be sampled instead. Pin the TEST window above it for
    # the duration of the run; close_instance() reverts this.
    u.SetWindowPos(ctypes.c_void_p(main), HWND_TOPMOST, 0, 0, 0, 0,
                   SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE)
    time.sleep(1.2)
    return proc, tmp, tray, main


def close_instance(proc, tmp, tray):
    main = find_window(None, "FLUTTER_RUNNER_WIN32_WINDOW", "Sunshot", proc.pid)
    if main:
        u.SetWindowPos(ctypes.c_void_p(main), HWND_NOTOPMOST, 0, 0, 0, 0,
                       SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE)
    if tray:
        u.PostMessageW(ctypes.c_void_p(tray), WM_COMMAND, CMD_QUIT, 0)
    time.sleep(1.2)
    if proc.poll() is None:
        proc.terminate()
        print("  (forced terminate)", flush=True)
    shutil.rmtree(tmp, ignore_errors=True)


def main():
    verify_abi()
    original = read_theme_registry()
    print("\n  original AppsUseLightTheme = %r (restored at the end)" %
          original, flush=True)

    base = {
        "copyClosesWindow": True,
        "startMinimized": False,
        "clipboardFullResolution": True,
        "printScreenHotkey": False,
        "magnifier": True,
        "hotkeys": [{"mods": 3, "vk": 0x78},
                    {"mods": 6, "vk": 0x57},
                    {"mods": 6, "vk": 0x53}],
    }

    first = None
    second = None
    try:
        # ---- FEATURE 2: follow Windows theme live -------------------------
        print("\n--- Windows theme: follow system (no restart) ---", flush=True)
        write_theme_registry(0)  # dark
        first_settings = dict(base, themeMode="system",
                              autoCopyToClipboard=True)
        proc1, tmp1, tray1, main1 = open_instance(first_settings, "theme")
        first = (proc1, tmp1, tray1)
        check(bool(find_window(None, "SunshotSystemWatcher",
                               "Sunshot System Watcher")),
              "native hidden top-level system watcher exists")
        dark_level = launcher_brightness(main1)
        print("  [theme] registry=%r titlebar_dark=%r launcher=%.1f" %
              (read_theme_registry(), titlebar_dark(main1), dark_level),
              flush=True)
        check(dark_level < 110,
              "following Windows dark theme renders a dark launcher "
              "(luminance %.1f)" % dark_level)
        check(titlebar_dark(main1) is True,
              "native title bar switched to immersive dark")

        write_theme_registry(1)  # light
        check(nudge_app("theme"),
              "WM_SETTINGCHANGE delivered to the native watcher")
        time.sleep(2.8)  # event + 1s poll + repaint
        light_level = launcher_brightness(main1)
        check(light_level > 170,
              "same process repaints light after Windows switches "
              "(luminance %.1f)" % light_level)
        check(titlebar_dark(main1) is False,
              "native title bar switched back to light")
        check(light_level - dark_level > 80,
              "theme change is a real UI repaint, not a no-op "
              "(delta %.1f)" % (light_level - dark_level))

        # ---- FEATURE 3: auto copy to clipboard ---------------------------
        print("\n--- auto copy to clipboard (switch ON) ---", flush=True)
        seq_before = u.GetClipboardSequenceNumber()
        u.PostMessageW(ctypes.c_void_p(tray1), WM_COMMAND, CMD_FULL, 0)
        check(wait_until(
            lambda: bool(u.IsWindowVisible(ctypes.c_void_p(main1))),
            12.0, "full overlay"), "full-screen overlay appears")
        # A 3840x2160 crop + PNG encode takes a couple of seconds.
        check(wait_until(
            lambda: u.GetClipboardSequenceNumber() != seq_before,
            20.0, "automatic clipboard write"),
            "clipboard written automatically with NO key press")
        check(bool(u.IsWindowVisible(ctypes.c_void_p(main1))),
              "auto copy keeps the overlay open for annotate/pin/save")

        # ---- BUG FIX: floating panels must follow the UI theme -----------
        # These panels used to be hard-coded dark slate + white text, so the
        # launcher changed theme while the capture/annotation UI never did.
        print("\n--- capture / annotation panels follow the theme ---",
              flush=True)
        move_cursor_away()  # keep the pixel loupe out of the probe rectangle
        time.sleep(1.5)  # let the automatic copy's busy flag clear
        light_selection = selection_panel_brightness(main1)
        check(light_selection > 170,
              "selection toolbar renders LIGHT chrome under Windows light "
              "(luminance %.1f)" % light_selection)

        focus_and_press(main1, VK_A)  # same callback as the toolbar button
        time.sleep(4.0)  # full-screen crop + GPU texture upload
        light_editor = editor_panel_brightness(main1)
        check(light_editor > 170,
              "inline annotation editor renders LIGHT chrome "
              "(luminance %.1f)" % light_editor)

        # Switch Windows to dark WHILE the frozen overlay is open: both the
        # editor and (after Esc) the selection toolbar must repaint live.
        write_theme_registry(0)
        check(nudge_app("theme"),
              "WM_SETTINGCHANGE delivered while the overlay is frozen")
        time.sleep(2.8)
        dark_editor = editor_panel_brightness(main1)
        check(dark_editor < 110,
              "annotation editor repaints DARK chrome live "
              "(luminance %.1f)" % dark_editor)
        check(light_editor - dark_editor > 80,
              "theme switch is a real editor-panel repaint "
              "(delta %.1f)" % (light_editor - dark_editor))
        # Sample a second strip inside the 730px right-aligned annotation
        # toolbar: a dark reading proves the editor chrome itself changed,
        # not just a neighbouring panel.
        editor_strip = editor_panel_brightness(main1, 400.0, 150.0)
        check(editor_strip < 110,
              "the annotation editor's wide toolbar (not the selection "
              "toolbar) repaints DARK (luminance %.1f)" % editor_strip)

        focus_and_press(main1, VK_ESCAPE)  # finish annotation, keep overlay
        # Burning a 3840x2160 annotation layer into the crop is asynchronous;
        # a second Esc sent while `_busy` is still true would be swallowed.
        time.sleep(3.5)
        dark_selection = selection_panel_brightness(main1)
        check(dark_selection < 110,
              "selection toolbar also repaints DARK chrome "
              "(luminance %.1f)" % dark_selection)

        focus_and_press(main1, VK_ESCAPE)
        closed = wait_until(
            lambda: not u.IsWindowVisible(ctypes.c_void_p(main1)),
            5.0, "overlay closes on Esc")
        if not closed:
            focus_and_press(main1, VK_ESCAPE)
            closed = wait_until(
                lambda: not u.IsWindowVisible(ctypes.c_void_p(main1)),
                6.0, "overlay closes on retry Esc")
        check(closed, "Esc closes the overlay")
        close_instance(*first)
        first = None

        # ---- FEATURE 2b: manual override + FEATURE 3b: switch OFF --------
        print("\n--- manual light override + auto copy OFF ---", flush=True)
        write_theme_registry(0)  # Windows dark again
        second_settings = dict(base, themeMode="light",
                               autoCopyToClipboard=False)
        proc2, tmp2, tray2, main2 = open_instance(second_settings, "override")
        second = (proc2, tmp2, tray2)
        override_level = launcher_brightness(main2)
        check(override_level > 170,
              "manual light override wins over dark Windows "
              "(luminance %.1f)" % override_level)
        check(titlebar_dark(main2) is False,
              "title bar honours the manual light override")

        seq_off = u.GetClipboardSequenceNumber()
        u.PostMessageW(ctypes.c_void_p(tray2), WM_COMMAND, CMD_FULL, 0)
        check(wait_until(
            lambda: bool(u.IsWindowVisible(ctypes.c_void_p(main2))),
            12.0, "second overlay"), "full-screen overlay appears")
        time.sleep(4.0)
        check(u.GetClipboardSequenceNumber() == seq_off,
              "with the switch off, confirming a selection writes nothing")

        # ---- FEATURE 1: display/DPI notification during a capture --------
        print("\n--- live display/DPI notification ---", flush=True)
        check(nudge_app("display"),
              "WM_DISPLAYCHANGE delivered to the native watcher")
        time.sleep(2.2)
        check(bool(u.IsWindowVisible(ctypes.c_void_p(main2))),
              "overlay survives a display-change notification")
        ratio = screen_nonblack_ratio()
        check(ratio > 0.25,
              "overlay still renders the desktop after the notification "
              "(non-black %.1f%%)" % (ratio * 100.0))
        focus_and_press(main2, VK_ESCAPE)
        check(wait_until(
            lambda: not u.IsWindowVisible(ctypes.c_void_p(main2)),
            8.0, "final overlay close"), "final Esc closes the overlay")
        check(proc2.poll() is None, "process stays alive in the tray")
        close_instance(*second)
        second = None
    finally:
        if first:
            close_instance(*first)
        if second:
            close_instance(*second)
        write_theme_registry(original)
        nudge_app("theme")
        print("\n  restored AppsUseLightTheme = %r" %
              read_theme_registry(), flush=True)

    print("\nALL THEME / DPI / AUTO-COPY CHECKS PASSED")


if __name__ == "__main__":
    main()
