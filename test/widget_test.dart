// The app depends on sunshot_native.dll (Win32) and cannot be instantiated in
// a headless widget test. Pure-Dart helpers are tested here instead.

import 'package:flutter_test/flutter_test.dart';

import 'package:sunshot/models.dart';

void main() {
  test('WindowEntry parses native JSON bounds', () {
    final w = WindowEntry.fromJson({
      'hwnd': 123,
      'title': 'Notepad',
      'class': 'Notepad',
      'l': -100,
      't': 10,
      'r': 500,
      'b': 400,
    });
    expect(w.title, 'Notepad');
    expect(w.rect.left, -100);
    expect(w.rect.width, 600);
  });

  test('ScreenInfo supports negative virtual screen origins', () {
    const s = ScreenInfo(-1920, -200, 3840, 1280);
    expect(s.rect.left, -1920);
    expect(s.rect.width, 3840);
  });
}
