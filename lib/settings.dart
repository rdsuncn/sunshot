import 'dart:convert';
import 'dart:io';

import 'hotkeys.dart';

/// How the launcher UI picks its colours. `system` follows the Windows
/// "AppsUseLightTheme" preference live (no restart required).
enum AppThemeMode {
  system,
  light,
  dark;

  String get storageName => name;

  String get label => switch (this) {
        AppThemeMode.system => '跟随 Windows',
        AppThemeMode.light => '浅色',
        AppThemeMode.dark => '深色',
      };

  /// Unknown / missing / corrupt values fall back to following Windows.
  static AppThemeMode parse(Object? value) {
    if (value is String) {
      for (final mode in AppThemeMode.values) {
        if (mode.name == value) return mode;
      }
    }
    return AppThemeMode.system;
  }
}

/// User preferences persisted as JSON next to the app data, with no plugin
/// dependency (`package:shared_preferences` is deliberately not used).
///
/// Defaults implement the behaviour requested for Sunshot: copying a capture
/// dismisses the overlay, the launcher starts hidden in the tray, clipboard
/// copies keep full resolution, and `PrintScreen` triggers a region capture.
class AppSettings {
  bool copyClosesWindow;
  bool startMinimized;
  bool clipboardFullResolution;
  bool printScreenHotkey;
  bool magnifier;
  /// Copies the finished selection to the clipboard as soon as it is
  /// confirmed, without waiting for Enter / the toolbar button. The overlay
  /// deliberately stays open so annotations / pin / save are still possible.
  bool autoCopyToClipboard;
  AppThemeMode themeMode;
  List<HotkeyBinding> hotkeys;

  AppSettings({
    required this.copyClosesWindow,
    required this.startMinimized,
    required this.clipboardFullResolution,
    required this.printScreenHotkey,
    required this.magnifier,
    required this.autoCopyToClipboard,
    required this.themeMode,
    required this.hotkeys,
  });

  factory AppSettings.defaults() => AppSettings(
        copyClosesWindow: true,
        startMinimized: true,
        clipboardFullResolution: true,
        printScreenHotkey: true,
        magnifier: true,
        autoCopyToClipboard: false,
        themeMode: AppThemeMode.system,
        hotkeys: List<HotkeyBinding>.of(HotkeyBinding.defaults),
      );

  AppSettings copyWith({
    bool? copyClosesWindow,
    bool? startMinimized,
    bool? clipboardFullResolution,
    bool? printScreenHotkey,
    bool? magnifier,
    bool? autoCopyToClipboard,
    AppThemeMode? themeMode,
    List<HotkeyBinding>? hotkeys,
  }) =>
      AppSettings(
        copyClosesWindow: copyClosesWindow ?? this.copyClosesWindow,
        startMinimized: startMinimized ?? this.startMinimized,
        clipboardFullResolution:
            clipboardFullResolution ?? this.clipboardFullResolution,
        printScreenHotkey: printScreenHotkey ?? this.printScreenHotkey,
        magnifier: magnifier ?? this.magnifier,
        autoCopyToClipboard:
            autoCopyToClipboard ?? this.autoCopyToClipboard,
        themeMode: themeMode ?? this.themeMode,
        hotkeys: hotkeys == null
            ? List<HotkeyBinding>.of(this.hotkeys)
            : List<HotkeyBinding>.of(hotkeys),
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'copyClosesWindow': copyClosesWindow,
        'startMinimized': startMinimized,
        'clipboardFullResolution': clipboardFullResolution,
        'printScreenHotkey': printScreenHotkey,
        'magnifier': magnifier,
        'autoCopyToClipboard': autoCopyToClipboard,
        'themeMode': themeMode.storageName,
        'hotkeys': hotkeys.map((h) => h.toJson()).toList(),
      };

  factory AppSettings.fromJson(Map<String, dynamic> json) {
    bool flag(String key, bool fallback) {
      final v = json[key];
      return v is bool ? v : fallback;
    }

    final raw = json['hotkeys'];
    final parsed = <HotkeyBinding>[];
    if (raw is List) {
      for (var i = 0; i < hotkeyActionNames.length; i++) {
        parsed.add(i < raw.length
            ? HotkeyBinding.fromJson(raw[i])
            : HotkeyBinding.defaults[i]);
      }
    } else {
      parsed.addAll(HotkeyBinding.defaults);
    }
    return AppSettings(
      copyClosesWindow: flag('copyClosesWindow', true),
      startMinimized: flag('startMinimized', true),
      clipboardFullResolution: flag('clipboardFullResolution', true),
      printScreenHotkey: flag('printScreenHotkey', true),
      magnifier: flag('magnifier', true),
      autoCopyToClipboard: flag('autoCopyToClipboard', false),
      themeMode: AppThemeMode.parse(json['themeMode']),
      hotkeys: parsed,
    );
  }

  /// Returns a human-readable reason when two actions would claim the same
  /// global hotkey, or null when the configuration is usable.
  String? hotkeyConflict() {
    final seen = <String, int>{};
    for (var i = 0; i < hotkeys.length; i++) {
      final h = hotkeys[i];
      if (!h.enabled) continue;
      final previous = seen[h.identity];
      if (previous != null) {
        return '「${hotkeyActionNames[previous]}」与「${hotkeyActionNames[i]}」'
            ' 不能使用相同的 ${h.label}';
      }
      seen[h.identity] = i;
      // Win+L is grabbed by Windows itself and can never be registered.
      if (h.mods == modWin && h.vk == 0x4C) {
        return 'Win + L 由系统锁定，请换一个组合';
      }
    }
    return null;
  }

  static File settingsFile() {
    final appData = Platform.environment['APPDATA'];
    final base = (appData != null && appData.isNotEmpty)
        ? appData
        : (Platform.environment['USERPROFILE'] ?? Directory.current.path);
    return File('$base/Sunshot/settings.json');
  }

  static Future<AppSettings> load() async {
    try {
      final file = settingsFile();
      if (!await file.exists()) return AppSettings.defaults();
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map<String, dynamic>) {
        return AppSettings.fromJson(decoded);
      }
    } catch (_) {
      // A corrupt / unreadable settings file must never stop startup.
    }
    return AppSettings.defaults();
  }

  Future<void> save() async {
    try {
      final file = settingsFile();
      await file.parent.create(recursive: true);
      await file.writeAsString(
          const JsonEncoder.withIndent('  ').convert(toJson()),
          flush: true);
    } catch (_) {
      // Running from a read-only directory: keep in-memory settings.
    }
  }
}
