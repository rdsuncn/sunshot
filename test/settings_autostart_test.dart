import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sunshot/settings.dart';

void main() {
  test('launchAtStartup defaults to off and survives a JSON round trip', () {
    final defaults = AppSettings.defaults();
    expect(defaults.launchAtStartup, isFalse);
    expect(defaults.toJson()['launchAtStartup'], isFalse);

    final enabled = defaults.copyWith(launchAtStartup: true);
    expect(enabled.launchAtStartup, isTrue);
    // Unrelated fields must not be lost by copyWith.
    expect(enabled.themeMode, defaults.themeMode);
    expect(enabled.hotkeys.length, defaults.hotkeys.length);

    final decoded = jsonDecode(jsonEncode(enabled.toJson())) as Map<String, dynamic>;
    expect(AppSettings.fromJson(decoded).launchAtStartup, isTrue);
  });

  test('settings files from older builds fall back to autostart off', () {
    final legacy = AppSettings.fromJson(<String, dynamic>{
      'startMinimized': true,
      'copyClosesWindow': false,
      'hotkeys': <dynamic>[],
    });
    expect(legacy.launchAtStartup, isFalse);
    expect(legacy.copyClosesWindow, isFalse);

    final corrupt = AppSettings.fromJson(<String, dynamic>{
      'launchAtStartup': 'yes', // a bool is required
    });
    expect(corrupt.launchAtStartup, isFalse);
  });

  test('the development bundle is not in portable mode', () {
    // The marker lives only inside the generated portable archive; keeping
    // the build folder free of it is what lets the end-to-end scripts inject
    // their own settings via a temporary APPDATA.
    expect(AppSettings.isPortable, isFalse);
    expect(
        AppSettings.settingsFile()
            .path
            .replaceAll(r'\', '/')
            .toLowerCase(),
        endsWith('sunshot/settings.json'));
  });
}
