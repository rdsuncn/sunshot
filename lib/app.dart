import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'home.dart';
import 'hotkeys.dart';
import 'models.dart';
import 'native.dart' as native;
import 'selection.dart';
import 'settings.dart';
import 'shot_actions.dart';
import 'ui_policy.dart';

enum Phase { home, selecting }

class SunshotApp extends StatefulWidget {
  const SunshotApp({super.key});

  @override
  State<SunshotApp> createState() => _SunshotAppState();
}

class _SunshotAppState extends State<SunshotApp>
    with WidgetsBindingObserver {
  Phase _phase = Phase.home;
  bool _nativeReady = false;
  bool _busy = false;
  int _session = 0;

  late AppSettings _settings;
  /// Prevents the delayed startup hide from closing a launcher the user has
  /// already opened from the tray in the first second after launch.
  bool _startupGuard = true;

  /// Live virtual-desktop metrics. Polled every second and re-read on the
  /// native `system` event / Flutter metrics change, so DPI, resolution and
  /// monitor hotplug take effect without restarting the process.
  late DisplaySnapshot _display;
  /// True when Windows asks apps to use a dark theme right now.
  bool _systemIsDark = false;
  Timer? _displayPump;
  Timer? _displayDebounce;

  ScreenInfo? _screen;
  ui.Image? _frozen;
  /// Straight-RGBA pixels of the frozen desktop, handed to the pixel loupe.
  Uint8List? _pixels;
  List<WindowEntry> _windows = <WindowEntry>[];
  String _mode = 'region';

  /// PNG bytes for pinned windows, keyed by the native window id.
  final Map<int, Uint8List> _pinPngs = <int, Uint8List>{};
  Uint8List? _lastPng;

  String? _toast;
  Timer? _eventPump;
  Timer? _toastTimer;

  @override
  void initState() {
    super.initState();
    _nativeReady = native.NativeApi.init();
    _settings = AppSettings.defaults();
    _display = _nativeReady
        ? _readDisplay()
        : const DisplaySnapshot(
            x: 0,
            y: 0,
            w: 1920,
            h: 1080,
            dpr: 1.0,
            signature: 'native-unavailable');
    _systemIsDark = _nativeReady ? _readSystemDark() : false;
    WidgetsBinding.instance.addObserver(this);
    _applyNativeSettings();
    _applyTitlebar();
    _applyStartupVisibility();
    _eventPump = Timer.periodic(
        const Duration(milliseconds: 60), (_) => _pumpEvents());
    // Fallback for changes that produce no broadcast (e.g. a secondary
    // monitor's DPI changing). The native watcher handles the immediate
    // WM_DISPLAYCHANGE / WM_DPICHANGED / WM_SETTINGCHANGE case.
    _displayPump = Timer.periodic(
        const Duration(seconds: 1), (_) => _checkForChanges());

    // The C++ runner reveals the window after the first rendered frame, so
    // hiding needs a couple of passes. Stop guarding shortly afterwards (and
    // immediately when the launcher is opened from the tray).
    Timer(const Duration(milliseconds: 900), () => _startupGuard = false);
    AppSettings.load().then((loaded) {
      if (!mounted) return;
      setState(() => _settings = loaded);
      _applyNativeSettings();
      _applyTitlebar();
      _applyStartupVisibility();
      _syncAutostart();
    });
  }

  /// Applies the persisted preference to HKCU\...\Run. Re-applying on every
  /// launch also refreshes the absolute exe path, which is essential for a
  /// portable install that was moved to a different folder after enabling it.
  /// A stale or externally removed entry is repaired / cleaned up here too.
  void _syncAutostart() {
    if (!_nativeReady) return;
    // A profile with no settings file is a fresh copy (or an isolated test
    // run). It must not silently delete a startup entry belonging to another
    // Sunshot install just because its own default is "off". Once the user
    // touches any preference, the file exists and the choice is enforced.
    if (!_settings.launchAtStartup &&
        !AppSettings.settingsFile().existsSync()) {
      return;
    }
    native.NativeApi.setLaunchAtStartup(_settings.launchAtStartup);
  }

  DisplaySnapshot _readDisplay() =>
      DisplaySnapshot.fromNative(native.NativeApi.screenInfo());

  bool _readSystemDark() {
    final value = native.NativeApi.systemTheme();
    if (value >= 0) return value == 0; // 1 = light, 0 = dark
    return ui.PlatformDispatcher.instance.platformBrightness ==
        ui.Brightness.dark;
  }

  UiBrightness get _brightness =>
      resolveBrightness(_settings.themeMode, _systemIsDark);

  bool get _darkUi => _brightness == UiBrightness.dark;

  /// Keeps the native (non-client) title bar in sync with the Flutter theme,
  /// including a manual light/dark override.
  void _applyTitlebar() {
    if (_nativeReady) native.NativeApi.setTitlebarDark(_darkUi);
  }

  /// Re-reads the OS state and applies everything that can change live:
  /// Windows theme, virtual-desktop bounds, DPI factor and cached native
  /// window geometry. A frozen overlay is re-captured with the new metrics.
  void _checkForChanges() {
    if (!_nativeReady || !mounted) return;
    final nextDisplay = _readDisplay();
    final nextDark = _readSystemDark();
    final reaction = classifyDisplayChange(
        _display, nextDisplay, _phase == Phase.selecting);
    final themeChanged = nextDark != _systemIsDark;
    if (reaction == DisplayReaction.none && !themeChanged) return;

    setState(() {
      _display = nextDisplay;
      _systemIsDark = nextDark;
    });
    if (themeChanged) _applyTitlebar();
    if (reaction == DisplayReaction.none) return;

    // Cached launcher geometry (saved in physical pixels the first time we
    // entered overlay mode) would restore a wrongly sized window at the new
    // DPI. Re-scale it now, then use the fresh bounds for the next capture.
    native.NativeApi.applyDisplayChange();
    ShotActions.outputScale = nextDisplay.exportScale;
    if (reaction == DisplayReaction.restartCapture) {
      _scheduleRecapture();
    } else {
      _toastMessage(
          '显示已更新：${nextDisplay.resolutionLabel} · ${nextDisplay.scaleLabel}（无需重启）');
    }
  }

  void _scheduleRecapture() {
    _displayDebounce?.cancel();
    final mode = _mode;
    // Windows sends a burst of display messages while the mode settles.
    // Debounce so we re-freeze the desktop once, with the final metrics.
    _displayDebounce = Timer(const Duration(milliseconds: 650), () {
      if (!mounted || _phase != Phase.selecting || _busy) return;
      _closeOverlay();
      _toastMessage('显示配置已变化，已按新分辨率重新截图');
      _startCapture(mode);
    });
  }

  @override
  void didChangeMetrics() {
    // Flutter reports a new devicePixelRatio / view size here. Re-checking
    // the native fingerprint avoids reacting to the overlay's own resize.
    _checkForChanges();
  }

  /// Pushes every persisted preference into the native side (and into the
  /// shared clipboard quality flag used by `ShotActions`).
  void _applyNativeSettings() {
    ShotActions.clipboardFullResolution = _settings.clipboardFullResolution;
    ShotActions.lastSaveDirectory = _settings.lastSaveDirectory;
    ShotActions.onSaveDirectoryChanged = _rememberSaveDirectory;
    if (!_nativeReady) return;
    native.NativeApi.setClipboardFullResolution(
        _settings.clipboardFullResolution);
    native.NativeApi.setHotkeys(_settings.hotkeys,
        printScreen: _settings.printScreenHotkey);
  }

  /// The Save As dialog reports the folder it last used; persist it so the
  /// next save (even after a restart) opens in the same place.
  void _rememberSaveDirectory(String directory) {
    final next = _settings.copyWith(lastSaveDirectory: directory);
    _settings = next;
    next.save();
    if (mounted) setState(() {});
  }

  bool get _canAutoHide =>
      mounted &&
      _startupGuard &&
      _nativeReady &&
      _settings.startMinimized &&
      _phase == Phase.home &&
      !_busy;

  /// "Minimise on startup" is implemented as hidden-to-tray (no taskbar
  /// button), which is what a tray-resident capture tool should do.
  void _applyStartupVisibility() {
    if (!_nativeReady) {
      // No native library => no tray either. Keep the C++-shown launcher
      // visible so the failure is diagnosable.
      return;
    }
    if (!_settings.startMinimized) {
      native.NativeApi.showNormal();
      return;
    }
    native.NativeApi.hideWindow();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_canAutoHide) native.NativeApi.hideWindow();
    });
    Timer(const Duration(milliseconds: 350), () {
      if (_canAutoHide) native.NativeApi.hideWindow();
    });
  }

  void _onSettingsChanged(AppSettings next) {
    final conflict = next.hotkeyConflict();
    if (conflict != null) {
      _toastMessage(conflict);
      return;
    }
    final previous = _settings;
    // The registry write is the source of truth for the toggle: if a policy
    // blocks HKCU\...\Run, keep the UI unchanged instead of pretending the
    // option was saved.
    final autostartChanged =
        previous.launchAtStartup != next.launchAtStartup;
    if (autostartChanged &&
        !native.NativeApi.setLaunchAtStartup(next.launchAtStartup)) {
      _toastMessage('开机自启设置失败：无法写入当前用户启动项（可能被系统策略阻止）');
      return;
    }
    setState(() => _settings = next);
    next.save();
    _applyNativeSettings();
    if (previous.themeMode != next.themeMode) {
      _applyTitlebar();
      _toastMessage(switch (next.themeMode) {
        AppThemeMode.system => '界面主题：跟随 Windows（自动切换）',
        AppThemeMode.light => '界面主题：浅色',
        AppThemeMode.dark => '界面主题：深色',
      });
    } else if (previous.autoCopyToClipboard != next.autoCopyToClipboard) {
      _toastMessage(next.autoCopyToClipboard
          ? '已开启：框选完成自动复制到剪贴板'
          : '已关闭：自动复制到剪贴板');
    } else if (autostartChanged) {
      _toastMessage(next.launchAtStartup
          ? '已开启：登录 Windows 后自动启动（便携版移动目录后启动一次会自动更新路径）'
          : '已关闭：开机自动启动');
    } else if (previous.startMinimized != next.startMinimized) {
      _toastMessage(next.startMinimized
          ? '已开启：启动时最小化到托盘（下次启动生效）'
          : '已关闭：启动时显示主界面');
    } else if (previous.copyClosesWindow != next.copyClosesWindow) {
      _toastMessage(next.copyClosesWindow
          ? '已开启：复制后关闭截图浮层'
          : '已关闭：复制后保留浮层');
    } else if (previous.clipboardFullResolution !=
        next.clipboardFullResolution) {
      _toastMessage(next.clipboardFullResolution
          ? '剪贴板：原始分辨率（画质优先）'
          : '剪贴板：屏幕尺寸（兼容优先）');
    } else if (!_sameHotkeys(previous.hotkeys, next.hotkeys) ||
        previous.printScreenHotkey != next.printScreenHotkey) {
      _toastMessage('快捷键已保存并立即生效');
    }
  }

  static bool _sameHotkeys(List<HotkeyBinding> a, List<HotkeyBinding> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  void dispose() {
    _eventPump?.cancel();
    _displayPump?.cancel();
    _displayDebounce?.cancel();
    _toastTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _pumpEvents() {
    if (!_nativeReady) return;
    for (var i = 0; i < 8; i++) {
      final event = native.NativeApi.pollEvent();
      if (event == null) break;
      _handleEvent(event);
    }
  }

  void _handleEvent(Map<String, dynamic> event) {
    switch (event['type']) {
      case 'capture':
        _startCapture(event['mode'] as String? ?? 'region');
        break;
      case 'show':
        _showHome();
        break;
      case 'system':
        // WM_DISPLAYCHANGE / WM_DPICHANGED / WM_SETTINGCHANGE: re-read
        // display metrics and the Windows theme immediately.
        _checkForChanges();
        break;
      case 'quit':
        native.NativeApi.unpinAll();
        exit(0);
      case 'pin_save':
        _savePinned((event['id'] as num?)?.toInt() ?? -1);
        break;
      case 'hotkey_failed':
        final slot = event['slot'] as String? ?? '';
        final label =
            (event['label'] as String? ?? '').replaceAll('\t', ' ').trim();
        final index = const <String, int>{
          'region': 0,
          'window': 1,
          'full': 2,
        }[slot];
        final name = index == null ? 'PrintScreen' : hotkeyActionNames[index];
        final detail = label.isEmpty ? '' : '（$label）';
        _toastMessage('$name 快捷键$detail 被其他程序占用，请换一个组合');
        break;
    }
  }

  void _showHome() {
    _startupGuard = false;
    native.NativeApi.showNormal();
    native.NativeApi.setPinsVisible(true);
    native.NativeApi.raisePins();
    if (mounted) setState(() => _phase = Phase.home);
  }

  void _toastMessage(String message) {
    if (!mounted) return;
    setState(() => _toast = message);
    _toastTimer?.cancel();
    _toastTimer = Timer(const Duration(milliseconds: 2400), () {
      if (mounted) setState(() => _toast = null);
    });
  }

  Future<void> _savePinned(int id) async {
    final bytes = _pinPngs[id] ?? _lastPng;
    if (bytes == null) {
      _toastMessage('没有可保存的图片');
      return;
    }
    try {
      final path = await ShotActions.saveBytes(bytes);
      if (path == null) return; // user cancelled the Save As dialog
      _toastMessage('已保存：$path');
    } catch (e) {
      _toastMessage('保存失败：$e');
    }
  }

  Future<void> _startCapture(String mode) async {
    if (_busy || !_nativeReady) return;
    _busy = true;
    try {
      // Hide ourselves AND every pinned image before freezing the desktop,
      // otherwise they would be baked into the next screenshot. The native
      // side hides them on its own message-loop thread, so give it a moment.
      native.NativeApi.setPinsVisible(false);
      native.NativeApi.hideWindow();
      await Future.delayed(const Duration(milliseconds: 180));

      final rawScreen = native.NativeApi.screenInfo();
      final screen = ScreenInfo.fromNative(rawScreen);
      // Keep the watcher's baseline in sync: the capture uses exactly these
      // bounds, so a later poll must not mistake them for a display change.
      _display = DisplaySnapshot.fromNative(rawScreen);
      // Captures are physical pixels, Flutter selection is logical pixels.
      // Seed the export scale from the platform DPI; SelectionScreen refines
      // it from its real layout ratio once the overlay has been laid out.
      final views = ui.PlatformDispatcher.instance.views;
      final dpr = views.isEmpty ? screen.dpr : views.first.devicePixelRatio;
      ShotActions.outputScale = dpr > 1.01 ? 1.0 / dpr : 1.0;
      final bmp = native.NativeApi.capture(screen.x, screen.y, screen.w, screen.h);
      if (bmp == null) {
        native.NativeApi.setPinsVisible(true);
        native.NativeApi.showNormal();
        _toastMessage('屏幕捕获失败');
        return;
      }
      final frozen =
          await ShotActions.decodeRgba(bmp.rgba, bmp.width, bmp.height);
      final windows = native.NativeApi.enumWindows()
          .map(WindowEntry.fromJson)
          .where((w) => w.rect.width > 0 && w.rect.height > 0)
          .toList();

      native.NativeApi.overlayMode(true, screen.x, screen.y, screen.w, screen.h);
      if (!mounted) return;
      setState(() {
        _session++;
        _screen = screen;
        _frozen = frozen;
        _pixels = bmp.rgba;
        _windows = windows;
        _mode = mode;
        _phase = Phase.selecting;
      });
    } catch (e) {
      native.NativeApi.setPinsVisible(true);
      native.NativeApi.showNormal();
      _toastMessage('截图失败：$e');
    } finally {
      _busy = false;
    }
  }

  void _closeOverlay() {
    final s = _screen;
    if (s != null) {
      native.NativeApi.overlayMode(false, s.x, s.y, s.w, s.h);
    } else {
      native.NativeApi.hideWindow();
    }
    // Leave the pinned images floating on the desktop.
    native.NativeApi.setPinsVisible(true);
    native.NativeApi.raisePins();
    if (mounted) {
      setState(() {
        _phase = Phase.home;
        _pixels = null;
      });
    }
  }

  void _hideToTray() {
    native.NativeApi.setPinsVisible(true);
    native.NativeApi.hideWindow();
    native.NativeApi.raisePins();
    setState(() => _phase = Phase.home);
  }

  /// Pin succeeded: leave only the floating image on the desktop. The native
  /// overlay exit deliberately does NOT restore the decorated launcher style,
  /// and we hide explicitly as a second guard so the "default window" can
  /// never pop back up. The launcher stays reachable from the tray only.
  void _afterPin() {
    final s = _screen;
    if (s != null) {
      native.NativeApi.overlayMode(false, s.x, s.y, s.w, s.h);
    }
    native.NativeApi.setPinsVisible(true);
    native.NativeApi.hideWindow();
    // Hiding the fullscreen overlay changes the foreground window, and Windows
    // reshuffles the Z order at that exact moment. The queued SetVisible(true)
    // may not have run yet, so re-assert the topmost band synchronously and
    // once more after the reshuffle settles.
    native.NativeApi.raisePins();
    Timer(const Duration(milliseconds: 320), () {
      if (mounted) native.NativeApi.raisePins();
    });
    if (mounted) {
      setState(() {
        _phase = Phase.home;
        _pixels = null;
      });
    }
  }

  /// "Copy then close": dismiss the frozen overlay / editor immediately after
  /// the clipboard write, restore pinned images, and go straight back to the
  /// tray. A tray balloon replaces the now-invisible Flutter toast.
  void _afterCopy() {
    final s = _screen;
    if (s != null) {
      native.NativeApi.overlayMode(false, s.x, s.y, s.w, s.h);
    }
    native.NativeApi.setPinsVisible(true);
    native.NativeApi.hideWindow();
    native.NativeApi.raisePins();
    native.NativeApi.notify('已复制图片到剪贴板');
    if (mounted) {
      setState(() {
        _phase = Phase.home;
        _pixels = null;
      });
    }
  }

  void _onPinned(int id, Uint8List png) {
    _lastPng = png;
    if (id >= 0) _pinPngs[id] = png;
  }

  @override
  Widget build(BuildContext context) {
    // This context sits ABOVE MaterialApp, so Theme.of() would always return
    // the ambient (light) theme. Resolve the toast chrome from the effective
    // brightness we already computed instead.
    final chrome = OverlayColors(
        OverlayPaletteSpec.forBrightness(_brightness));
    Widget page;
    switch (_phase) {
      case Phase.selecting:
        final frozen = _frozen;
        final screen = _screen;
        page = (frozen != null && screen != null)
            ? SelectionScreen(
                key: ValueKey('selection-$_session'),
                frozen: frozen,
                screen: screen,
                windows: _windows,
                mode: _mode,
                onClose: _closeOverlay,
                onPinnedDone: _afterPin,
                onCopyDone: _afterCopy,
                copyClosesWindow: _settings.copyClosesWindow,
                autoCopyToClipboard: _settings.autoCopyToClipboard,
                showMagnifier: _settings.magnifier,
                pixels: _pixels,
                onPinned: _onPinned,
                onScaleChanged: (s) => ShotActions.outputScale = s,
                onToast: _toastMessage,
              )
            : const SizedBox.shrink();
        break;
      case Phase.home:
        page = HomeScreen(
          nativeReady: _nativeReady,
          settings: _settings,
          display: _display,
          systemIsDark: _systemIsDark,
          onSettingsChanged: _onSettingsChanged,
          onCapture: _startCapture,
          onHide: _hideToTray,
          onUnpinAll: () {
            native.NativeApi.unpinAll();
            _pinPngs.clear();
            _toastMessage('已关闭全部置顶图片');
          },
        );
        break;
    }

    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: AppThemes.light(),
      darkTheme: AppThemes.dark(),
      themeMode: AppThemes.materialMode(_brightness),
      home: Stack(
        children: [
          page,
          if (_toast != null)
            Positioned(
              top: 22,
              left: 0,
              right: 0,
              child: IgnorePointer(
                child: Center(
                  child: Material(
                    color: Colors.transparent,
                    child: Container(
                      constraints: const BoxConstraints(maxWidth: 620),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 10),
                      decoration: BoxDecoration(
                        color: chrome.surfaceStrong,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: chrome.border),
                        boxShadow: [
                          BoxShadow(color: chrome.shadow, blurRadius: 12)
                        ],
                      ),
                      child: Text(
                        _toast!,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            color: chrome.text, fontSize: 12.5),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
