import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'editor.dart';
import 'home.dart';
import 'models.dart';
import 'native.dart' as native;
import 'selection.dart';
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
    if (_nativeReady) {
      // The native side owns the same flag for the pinned-window context menu.
      native.NativeApi.setClipboardFullResolution(
          ShotActions.clipboardFullResolution);
    }
    _eventPump = Timer.periodic(
        const Duration(milliseconds: 60), (_) => _pumpEvents());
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
    }
  }

  void _showHome() {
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
                onPinned: _onPinned,
                onToast: _toastMessage,
              )
            : const SizedBox.shrink();
        break;
      case Phase.home:
        page = HomeScreen(
          nativeReady: _nativeReady,
          clipboardFullResolution: ShotActions.clipboardFullResolution,
          onClipboardFullResolutionChanged: (value) {
            setState(() => ShotActions.clipboardFullResolution = value);
            native.NativeApi.setClipboardFullResolution(value);
            _toastMessage(value
                ? '剪贴板：原始分辨率（画质优先）'
                : '剪贴板：屏幕尺寸（兼容优先）');
          },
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
