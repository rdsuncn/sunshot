import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'editor.dart';
import 'home.dart';
import 'hotkeys.dart';
import 'models.dart';
import 'native.dart' as native;
import 'selection.dart';
import 'settings.dart';
import 'shot_actions.dart';

enum Phase { home, selecting, editing }

class SunshotApp extends StatefulWidget {
  const SunshotApp({super.key});

  @override
  State<SunshotApp> createState() => _SunshotAppState();
}

class _SunshotAppState extends State<SunshotApp> {
  Phase _phase = Phase.home;
  bool _nativeReady = false;
  bool _busy = false;
  int _session = 0;

  late AppSettings _settings;
  /// Prevents the delayed startup hide from closing a launcher the user has
  /// already opened from the tray in the first second after launch.
  bool _startupGuard = true;

  ScreenInfo? _screen;
  ui.Image? _frozen;
  List<WindowEntry> _windows = <WindowEntry>[];
  String _mode = 'region';

  ui.Image? _cropped;
  Rect? _area;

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
    _applyNativeSettings();
    _applyStartupVisibility();
    _eventPump = Timer.periodic(
        const Duration(milliseconds: 60), (_) => _pumpEvents());

    // The C++ runner reveals the window after the first rendered frame, so
    // hiding needs a couple of passes. Stop guarding shortly afterwards (and
    // immediately when the launcher is opened from the tray).
    Timer(const Duration(milliseconds: 900), () => _startupGuard = false);
    AppSettings.load().then((loaded) {
      if (!mounted) return;
      setState(() => _settings = loaded);
      _applyNativeSettings();
      _applyStartupVisibility();
    });
  }

  /// Pushes every persisted preference into the native side (and into the
  /// shared clipboard quality flag used by `ShotActions`).
  void _applyNativeSettings() {
    ShotActions.clipboardFullResolution = _settings.clipboardFullResolution;
    if (!_nativeReady) return;
    native.NativeApi.setClipboardFullResolution(
        _settings.clipboardFullResolution);
    native.NativeApi.setHotkeys(_settings.hotkeys,
        printScreen: _settings.printScreenHotkey);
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
    setState(() => _settings = next);
    next.save();
    _applyNativeSettings();
    if (previous.startMinimized != next.startMinimized) {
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
    _toastTimer?.cancel();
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
    if (mounted) {
      setState(() {
        _phase = Phase.home;
        _cropped = null;
        _area = null;
      });
    }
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
      await ShotActions.saveBytes(bytes);
      _toastMessage('置顶图片已保存到 图片/Sunshot');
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

      final screen = ScreenInfo.fromNative(native.NativeApi.screenInfo());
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
        _windows = windows;
        _mode = mode;
        _cropped = null;
        _area = null;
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
        _cropped = null;
        _area = null;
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
        _cropped = null;
        _area = null;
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
        _cropped = null;
        _area = null;
      });
    }
  }

  void _onPinned(int id, Uint8List png) {
    _lastPng = png;
    if (id >= 0) _pinPngs[id] = png;
  }

  void _onEdit(ui.Image cropped, Rect area) {
    setState(() {
      _cropped = cropped;
      _area = area;
      _phase = Phase.editing;
    });
  }

  @override
  Widget build(BuildContext context) {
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
                onEdit: _onEdit,
                onPinned: _onPinned,
                onScaleChanged: (s) => ShotActions.outputScale = s,
                onToast: _toastMessage,
              )
            : const SizedBox.shrink();
        break;
      case Phase.editing:
        final cropped = _cropped;
        final area = _area;
        page = (cropped != null && area != null)
            ? EditorScreen(
                key: const ValueKey('editor'),
                base: cropped,
                pinPosition: Offset(area.left, area.top),
                onClose: _closeOverlay,
                onPinnedDone: _afterPin,
                onCopyDone: _afterCopy,
                copyClosesWindow: _settings.copyClosesWindow,
                onPinned: _onPinned,
                onToast: _toastMessage,
              )
            : const SizedBox.shrink();
        break;
      case Phase.home:
        page = HomeScreen(
          nativeReady: _nativeReady,
          settings: _settings,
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
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2563EB)),
      ),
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
                        color: const Color(0xEE1B2230),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.white24),
                      ),
                      child: Text(
                        _toast!,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                            color: Colors.white, fontSize: 12.5),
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
