import 'package:flutter_test/flutter_test.dart';

import 'package:sunshot/settings.dart';

void main() {
  test('last save directory survives settings JSON round-trip', () {
    final defaults = AppSettings.defaults();
    expect(defaults.lastSaveDirectory, isNull);

    final chosen = defaults.copyWith(lastSaveDirectory: r'D:\Shots\2026');
    final json = chosen.toJson();
    expect(json['lastSaveDirectory'], r'D:\Shots\2026');

    final restored = AppSettings.fromJson(json);
    expect(restored.lastSaveDirectory, r'D:\Shots\2026');
    expect(restored.copyClosesWindow, defaults.copyClosesWindow);
    expect(restored.hotkeys.length, defaults.hotkeys.length);
  });

  test('missing or invalid saved directory falls back to null', () {
    final json = AppSettings.defaults().toJson();
    json.remove('lastSaveDirectory');
    expect(AppSettings.fromJson(json).lastSaveDirectory, isNull);

    json['lastSaveDirectory'] = 42;
    expect(AppSettings.fromJson(json).lastSaveDirectory, isNull);
  });
}
