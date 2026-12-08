import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'hotkeys.dart';

/// Mirrors `RawImage` in native/src/lib.rs.
final class RawImage extends Struct {
  external Pointer<Uint8> data;

  @Uint64()
  external int len;

  @Int32()
  external int width;

  @Int32()
  external int height;

  @Int32()
  external int ok;
}

class CapturedBitmap {
  final Uint8List rgba;
  final int width;
  final int height;

  const CapturedBitmap(this.rgba, this.width, this.height);
}

// Native (C ABI) signatures.
typedef _InitN = Int32 Function();
typedef _PtrN = Pointer<Uint8> Function();
typedef _FreeStrN = Void Function(Pointer<Uint8>);
typedef _CaptureN = Pointer<RawImage> Function(Int32, Int32, Int32, Int32);
typedef _FreeImageN = Void Function(Pointer<RawImage>);
typedef _CopyN = Int32 Function(Pointer<Uint8>, Uint64, Int32, Int32);
typedef _CopyImageN = Int32 Function(Pointer<Uint8>, Uint64, Int32, Int32,
    Pointer<Uint8>, Uint64, Double);
typedef _SetClipboardModeN = Void Function(Int32);
typedef _PinN = Int32 Function(
    Pointer<Uint8>, Uint64, Int32, Int32, Int32, Int32, Double);
typedef _UnpinN = Void Function(Int32);
typedef _UnpinAllN = Void Function();
typedef _SetPinsVisibleN = Void Function(Int32);
typedef _OverlayN = Int32 Function(Int32, Int32, Int32, Int32, Int32);
typedef _SimpleN = Int32 Function();
typedef _SetHotkeysN = Int32 Function(
    Int32, Int32, Int32, Int32, Int32, Int32, Int32, Pointer<Uint8>);
typedef _NotifyN = Int32 Function(Pointer<Uint8>);
typedef _SetTitlebarN = Int32 Function(Int32);
typedef _SetAutostartN = Int32 Function(Int32, Pointer<Uint8>);
typedef _SaveDialogN = Pointer<Uint8> Function(
    Pointer<Uint8>, Pointer<Uint8>);

// Dart-facing signatures.
typedef _InitD = int Function();
typedef _PtrD = Pointer<Uint8> Function();
typedef _FreeStrD = void Function(Pointer<Uint8>);
typedef _CaptureD = Pointer<RawImage> Function(int, int, int, int);
typedef _FreeImageD = void Function(Pointer<RawImage>);
typedef _CopyD = int Function(Pointer<Uint8>, int, int, int);
typedef _CopyImageD = int Function(
    Pointer<Uint8>, int, int, int, Pointer<Uint8>, int, double);
typedef _SetClipboardModeD = void Function(int);
typedef _PinD = int Function(
    Pointer<Uint8>, int, int, int, int, int, double);
typedef _UnpinD = void Function(int);
typedef _UnpinAllD = void Function();
typedef _SetPinsVisibleD = void Function(int);
typedef _OverlayD = int Function(int, int, int, int, int);
typedef _SimpleD = int Function();
typedef _SetHotkeysD = int Function(
    int, int, int, int, int, int, int, Pointer<Uint8>);
typedef _NotifyD = int Function(Pointer<Uint8>);
typedef _SetTitlebarD = int Function(int);
typedef _SetAutostartD = int Function(int, Pointer<Uint8>);
typedef _SaveDialogD = Pointer<Uint8> Function(
    Pointer<Uint8>, Pointer<Uint8>);

class NativeApi {
  NativeApi._();

  static late final DynamicLibrary _lib;
  static late final int Function() _init;
  static late final Pointer<Uint8> Function() _pollEvent;
  static late final void Function(Pointer<Uint8>) _freeString;
  static late final Pointer<Uint8> Function() _screenInfo;
  static late final Pointer<Uint8> Function() _enumWindows;
  static late final Pointer<RawImage> Function(int, int, int, int) _capture;
  static late final void Function(Pointer<RawImage>) _freeImage;
  static late final int Function(Pointer<Uint8>, int, int, int) _copyRgba;
  static late final int Function(
      Pointer<Uint8>, int, int, int, Pointer<Uint8>, int, double) _copyImage;
  static late final void Function(int) _setClipboardFullResolution;
  static late final int Function(
      Pointer<Uint8>, int, int, int, int, int, double) _pinRgba;
  static late final void Function(int) _unpin;
  static late final void Function() _unpinAll;
  static late final void Function(int) _setPinsVisible;
  static late final void Function() _raisePins;
  static late final int Function(int, int, int, int, int) _overlayMode;
  static late final int Function() _hideWindow;
  static late final int Function() _showNormal;
  static late final int Function() _activate;
  static late final _SetHotkeysD _setHotkeys;
  static late final _NotifyD _notify;
  // Live display / theme support. These exports are optional so an older DLL
  // held by a tray-resident process cannot break startup.
  static late final _SimpleD _systemTheme;
  static late final _SetTitlebarD _setTitlebarTheme;
  static late final _SimpleD _applyDisplayChange;
  static late final _SimpleD _autostartEnabled;
  static late final _SetAutostartD _setAutostart;
  static late final _SaveDialogD _saveDialog;
  static bool _saveDialogAvailable = false;
  static bool get saveDialogAvailable => _saveDialogAvailable;

  static bool _ready = false;
  static bool get ready => _ready;

  static bool init() {
    if (_ready) return true;
    try {
      _lib = DynamicLibrary.open('sunshot_native.dll');
    } catch (_) {
      return false;
    }
    _init = _lib.lookupFunction<_InitN, _InitD>('sunshot_init');
    _pollEvent = _lib.lookupFunction<_PtrN, _PtrD>('sunshot_poll_event');
    _freeString =
        _lib.lookupFunction<_FreeStrN, _FreeStrD>('sunshot_free_string');
    _screenInfo = _lib.lookupFunction<_PtrN, _PtrD>('sunshot_screen_info');
    _enumWindows = _lib.lookupFunction<_PtrN, _PtrD>('sunshot_enum_windows');
    _capture = _lib.lookupFunction<_CaptureN, _CaptureD>('sunshot_capture');
    _freeImage =
        _lib.lookupFunction<_FreeImageN, _FreeImageD>('sunshot_free_image');
    _copyRgba = _lib.lookupFunction<_CopyN, _CopyD>('sunshot_copy_rgba');
    // An older DLL (still loaded by a tray-resident process) lacks the new
    // exports. Fall back to the legacy raw-pixel writer instead of letting a
    // failed lookup abort startup.
    try {
      _copyImage =
          _lib.lookupFunction<_CopyImageN, _CopyImageD>('sunshot_copy_image');
      _setClipboardFullResolution = _lib.lookupFunction<
          _SetClipboardModeN, _SetClipboardModeD>(
          'sunshot_set_clipboard_full_resolution');
    } catch (_) {
      _copyImage =
          (rp, len, w, h, pp, plen, dpi) => _copyRgba(rp, len, w, h);
      _setClipboardFullResolution = (int value) {};
    }
    _pinRgba = _lib.lookupFunction<_PinN, _PinD>('sunshot_pin_rgba');
    _unpin = _lib.lookupFunction<_UnpinN, _UnpinD>('sunshot_unpin');
    _unpinAll =
        _lib.lookupFunction<_UnpinAllN, _UnpinAllD>('sunshot_unpin_all');
    _setPinsVisible = _lib
        .lookupFunction<_SetPinsVisibleN, _SetPinsVisibleD>(
            'sunshot_set_pins_visible');
    _raisePins =
        _lib.lookupFunction<_UnpinAllN, _UnpinAllD>('sunshot_raise_pins');
    _overlayMode =
        _lib.lookupFunction<_OverlayN, _OverlayD>('sunshot_overlay_mode');
    _hideWindow =
        _lib.lookupFunction<_SimpleN, _SimpleD>('sunshot_hide_window');
    _showNormal =
        _lib.lookupFunction<_SimpleN, _SimpleD>('sunshot_show_normal');
    _activate = _lib.lookupFunction<_SimpleN, _SimpleD>('sunshot_activate');
    // A tray-resident old process may still hold a DLL without the hotkey /
    // notification exports. Keep startup working with no-op fallbacks.
    try {
      _setHotkeys = _lib.lookupFunction<_SetHotkeysN, _SetHotkeysD>(
          'sunshot_set_hotkeys');
      _notify = _lib.lookupFunction<_NotifyN, _NotifyD>('sunshot_notify');
    } catch (_) {
      _setHotkeys = (int a, int b, int c, int d, int e, int f, int g,
          Pointer<Uint8> labels) =>
          0;
      _notify = (Pointer<Uint8> text) => 0;
    }
    try {
      _systemTheme =
          _lib.lookupFunction<_SimpleN, _SimpleD>('sunshot_system_theme');
      _setTitlebarTheme = _lib.lookupFunction<_SetTitlebarN, _SetTitlebarD>(
          'sunshot_set_titlebar_theme');
      _applyDisplayChange = _lib.lookupFunction<_SimpleN, _SimpleD>(
          'sunshot_apply_display_change');
    } catch (_) {
      // -1 = "unknown" so the Dart side falls back to the platform brightness.
      _systemTheme = () => -1;
      _setTitlebarTheme = (int dark) => 0;
      _applyDisplayChange = () => 0;
    }
    try {
      _autostartEnabled = _lib.lookupFunction<_SimpleN, _SimpleD>(
          'sunshot_autostart_enabled');
      _setAutostart = _lib.lookupFunction<_SetAutostartN, _SetAutostartD>(
          'sunshot_set_autostart');
    } catch (_) {
      // Older DLL: report "unknown" and refuse the toggle instead of writing
      // a Run entry we cannot remove later.
      _autostartEnabled = () => -1;
      _setAutostart = (int enabled, Pointer<Uint8> path) => 0;
    }
    try {
      _saveDialog = _lib.lookupFunction<_SaveDialogN, _SaveDialogD>(
          'sunshot_save_dialog');
      _saveDialogAvailable = true;
    } catch (_) {
      // An older DLL has no save dialog: callers fall back to the previous
      // silent Pictures\Sunshot export instead of crashing.
      _saveDialog = (_, __) => nullptr;
      _saveDialogAvailable = false;
    }
    _init();
    _ready = true;
    return true;
  }

  static String? _takeString(Pointer<Uint8> ptr) {
    if (ptr.address == 0) return null;
    final bytes = <int>[];
    for (var i = 0; i < 1 << 20; i++) {
      final b = ptr[i];
      if (b == 0) break;
      bytes.add(b);
    }
    final text = utf8.decode(bytes, allowMalformed: true);
    _freeString(ptr);
    return text;
  }

  /// Opens the Windows "Save As" dialog. Returns the full path or `null`
  /// when the user cancels (or the loaded DLL is too old).
  static String? pickSavePath({
    String initialDirectory = '',
    String defaultName = '',
  }) {
    if (!_ready || !_saveDialogAvailable) return null;
    final dir = initialDirectory.toNativeUtf8();
    final name = defaultName.toNativeUtf8();
    try {
      return _takeString(
          _saveDialog(dir.cast<Uint8>(), name.cast<Uint8>()));
    } finally {
      malloc.free(dir);
      malloc.free(name);
    }
  }

  /// Pops one native event (JSON) or null.
  static Map<String, dynamic>? pollEvent() {
    if (!_ready) return null;
    final raw = _takeString(_pollEvent());
    if (raw == null || raw.isEmpty) return null;
    try {
      return jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// Virtual desktop bounds in physical pixels plus the physical->logical
  /// DPI factor (`dpr` = 2.0 on a 200% display, 1.0 at 100%).
  ///
  /// `sig` fingerprints every monitor rectangle, its effective DPI and the
  /// monitor count. Polling this string is what lets the app notice a DPI /
  /// resolution / hotplug change without a restart.
  static ({int x, int y, int w, int h, double dpr, String sig}) screenInfo() {
    final raw = _takeString(_screenInfo()) ?? '{}';
    Map<String, dynamic> m;
    try {
      m = jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      m = <String, dynamic>{};
    }
    return (
      x: (m['x'] as num?)?.toInt() ?? 0,
      y: (m['y'] as num?)?.toInt() ?? 0,
      w: (m['w'] as num?)?.toInt() ?? 1920,
      h: (m['h'] as num?)?.toInt() ?? 1080,
      dpr: (m['dpr'] as num?)?.toDouble() ?? 1.0,
      sig: m['sig'] as String? ?? '',
    );
  }

  /// Windows app theme: 1 = light, 0 = dark, -1 = registry unavailable.
  /// Always read fresh; it is polled every second and re-read on the native
  /// `WM_SETTINGCHANGE` event so a theme switch needs no restart.
  static int systemTheme() => _ready ? _systemTheme() : -1;

  /// Applies the immersive dark/light title bar to the Flutter window.
  static bool setTitlebarDark(bool dark) =>
      _ready && _setTitlebarTheme(dark ? 1 : 0) != 0;

  /// Raw HKCU\...\Run state: 1 = registered, 0 = absent, -1 = unavailable.
  static int autostartEnabled() => _ready ? _autostartEnabled() : -1;

  /// Registers / removes the per-user startup entry. The native side quotes
  /// and canonicalises [Platform.resolvedExecutable], so this also repairs a
  /// stale path after a portable install has been moved to a new folder.
  static bool setLaunchAtStartup(bool enabled) {
    if (!_ready) return false;
    final path = Platform.resolvedExecutable.toNativeUtf8();
    final ok = _setAutostart(enabled ? 1 : 0, path.cast<Uint8>());
    malloc.free(path);
    return ok != 0;
  }

  /// Tells the native side to discard DPI-dependent cached window geometry.
  static bool applyDisplayChange() =>
      _ready && _applyDisplayChange() != 0;

  static List<Map<String, dynamic>> enumWindows() {
    final raw = _takeString(_enumWindows()) ?? '[]';
    try {
      return (jsonDecode(raw) as List).cast<Map<String, dynamic>>();
    } catch (_) {
      return <Map<String, dynamic>>[];
    }
  }

  static CapturedBitmap? capture(int x, int y, int w, int h) {
    final ptr = _capture(x, y, w, h);
    if (ptr.address == 0) return null;
    final ref = ptr.ref;
    if (ref.ok == 0 || ref.data.address == 0 || ref.len == 0) {
      _freeImage(ptr);
      return null;
    }
    final bytes = Uint8List.fromList(ref.data.asTypedList(ref.len));
    _freeImage(ptr);
    return CapturedBitmap(bytes, ref.width, ref.height);
  }

  /// Legacy raw-pixel clipboard write (96 DPI, no PNG).
  static bool copyRgba(Uint8List rgba, int width, int height) {
    final ptr = malloc.allocate<Uint8>(rgba.length);
    ptr.asTypedList(rgba.length).setAll(0, rgba);
    final ok = _copyRgba(ptr, rgba.length, width, height);
    malloc.free(ptr);
    return ok != 0;
  }

  /// Full-quality clipboard write. Publishes the raw physical pixels, a
  /// lossless PNG (with `pHYs` DPI metadata), `CF_DIBV5`, `CF_DIB` and
  /// `CF_BITMAP` in one transaction. [dpiScale] is 2.0 on a 200% display.
  static bool copyImage(Uint8List rgba, Uint8List png, int width, int height,
      double dpiScale) {
    final rp = malloc.allocate<Uint8>(rgba.length);
    rp.asTypedList(rgba.length).setAll(0, rgba);
    final pp = png.isEmpty
        ? Pointer<Uint8>.fromAddress(0)
        : malloc.allocate<Uint8>(png.length);
    if (png.isNotEmpty) {
      pp.asTypedList(png.length).setAll(0, png);
    }
    final ok = _copyImage(
        rp, rgba.length, width, height, pp, png.length, dpiScale);
    malloc.free(rp);
    if (png.isNotEmpty) malloc.free(pp);
    return ok != 0;
  }

  /// Applies the clipboard quality mode to both copy paths (Dart toolbar and
  /// the native pinned-window context menu).
  static void setClipboardFullResolution(bool value) =>
      _setClipboardFullResolution(value ? 1 : 0);

  /// Returns the id of the new always-on-top image window, or -1.
  /// The window itself keeps the full physical-pixel bitmap (1:1 on screen);
  /// [contentScale] is the DPI factor used for clipboard copies from its menu.
  static int pinRgba(Uint8List rgba, int width, int height, int x, int y,
      double contentScale) {
    final ptr = malloc.allocate<Uint8>(rgba.length);
    ptr.asTypedList(rgba.length).setAll(0, rgba);
    final id =
        _pinRgba(ptr, rgba.length, width, height, x, y, contentScale);
    malloc.free(ptr);
    return id;
  }

  static void unpin(int id) => _unpin(id);
  static void unpinAll() => _unpinAll();

  /// Hide pinned images while capturing; restore them when the overlay closes.
  static void setPinsVisible(bool visible) => _setPinsVisible(visible ? 1 : 0);

  /// Synchronously push every pinned image to the top of the topmost band.
  static void raisePins() => _raisePins();

  static void overlayMode(bool on, int x, int y, int w, int h) =>
      _overlayMode(on ? 1 : 0, x, y, w, h);

  static void hideWindow() => _hideWindow();
  static void showNormal() => _showNormal();
  static void activate() => _activate();

  /// Pushes the user's global shortcuts to the native tray thread. The tray
  /// menu labels are rebuilt from the same strings so both stay in sync.
  /// Returns false with an older DLL that lacks the export.
  static bool setHotkeys(List<HotkeyBinding> bindings,
      {required bool printScreen}) {
    if (!_ready || bindings.length < 3) return false;
    final labels = bindings
        .take(3)
        .map((h) => h.label.replaceAll('\t', ' '))
        .join('\t')
        .toNativeUtf8();
    final result = _setHotkeys(
      bindings[0].mods,
      bindings[0].vk,
      bindings[1].mods,
      bindings[1].vk,
      bindings[2].mods,
      bindings[2].vk,
      printScreen ? 1 : 0,
      labels.cast<Uint8>(),
    );
    malloc.free(labels);
    return result != 0;
  }

  /// Tray balloon. Used after an action that dismisses the capture overlay,
  /// when there is no visible Flutter window left to host a toast.
  static bool notify(String message) {
    if (!_ready) return false;
    final text = message.toNativeUtf8();
    final result = _notify(text.cast<Uint8>());
    malloc.free(text);
    return result != 0;
  }
}
