// Pure-Dart regression checks for live theme/DPI handling and the new
// settings fields. Run with: dart tools/verify_display_theme.dart
// ignore_for_file: avoid_print
import 'dart:convert';

import 'package:sunshot/settings.dart';
import 'package:sunshot/ui_policy.dart';

void check(bool ok, String message) {
  if (!ok) throw StateError('FAIL: $message');
  print('PASS: $message');
}

DisplaySnapshot snap({
  int w = 3840,
  int h = 2160,
  double dpr = 2.0,
  String sig = 'A',
}) =>
    DisplaySnapshot(x: 0, y: 0, w: w, h: h, dpr: dpr, signature: sig);

void main() {
  // 1. Theme mode parsing / labels / fallback.
  check(AppThemeMode.parse('dark') == AppThemeMode.dark, 'parse dark');
  check(AppThemeMode.parse('light') == AppThemeMode.light, 'parse light');
  check(AppThemeMode.parse('system') == AppThemeMode.system, 'parse system');
  check(AppThemeMode.parse('garbage') == AppThemeMode.system,
      'unknown theme falls back to system');
  check(AppThemeMode.parse(null) == AppThemeMode.system,
      'missing theme falls back to system');
  check(AppThemeMode.dark.storageName == 'dark', 'theme storage name');

  // 2. Effective brightness: system follows Windows, manual overrides win.
  check(resolveBrightness(AppThemeMode.system, true) == UiBrightness.dark,
      'system + Windows dark => dark');
  check(resolveBrightness(AppThemeMode.system, false) == UiBrightness.light,
      'system + Windows light => light');
  check(resolveBrightness(AppThemeMode.dark, false) == UiBrightness.dark,
      'manual dark overrides Windows light');
  check(resolveBrightness(AppThemeMode.light, true) == UiBrightness.light,
      'manual light overrides Windows dark');

  // 3. New settings fields: defaults, JSON round trip, corrupt fallback.
  final defaults = AppSettings.defaults();
  check(!defaults.autoCopyToClipboard, 'auto copy defaults to off');
  check(defaults.themeMode == AppThemeMode.system, 'theme defaults to system');
  final custom = defaults.copyWith(
      autoCopyToClipboard: true, themeMode: AppThemeMode.dark);
  final restored = AppSettings.fromJson(
      jsonDecode(jsonEncode(custom.toJson())) as Map<String, dynamic>);
  check(restored.autoCopyToClipboard, 'autoCopyToClipboard round trip');
  check(restored.themeMode == AppThemeMode.dark, 'themeMode round trip');
  final legacy = AppSettings.fromJson(<String, dynamic>{
    'copyClosesWindow': false,
    'hotkeys': <dynamic>[],
  });
  check(!legacy.autoCopyToClipboard,
      'old settings file keeps auto copy disabled');
  check(legacy.themeMode == AppThemeMode.system,
      'old settings file follows Windows theme');
  check(legacy.copyClosesWindow == false, 'old settings file keeps old flags');
  check(AppSettings.fromJson(<String, dynamic>{
        'autoCopyToClipboard': 'yes',
        'themeMode': 42,
      }).autoCopyToClipboard ==
      false,
      'invalid autoCopyToClipboard falls back to false');
  check(AppSettings.fromJson(<String, dynamic>{'themeMode': 42}).themeMode ==
      AppThemeMode.system,
      'invalid themeMode falls back to system');

  // 4. Display snapshots: every relevant dimension is compared.
  final a = snap();
  check(!a.differsFrom(snap()), 'identical display is not a change');
  check(a.differsFrom(null), 'first poll is a change');
  check(a.differsFrom(snap(w: 2560)), 'resolution change detected');
  check(a.differsFrom(snap(dpr: 1.5)), 'primary DPI change detected');
  check(a.differsFrom(snap(sig: 'B')),
      'secondary monitor DPI / hotplug detected via signature');
  check((a.dpr - 2.0).abs() < 1e-9, 'dpr kept as reported');
  check(a.exportScale == 0.5, '200% DPI => 0.5 export scale');
  check(snap(dpr: 1.0).exportScale == 1.0, '100% DPI => 1.0 export scale');
  check(a.resolutionLabel == '3840 × 2160', 'resolution label');
  check(a.scaleLabel == '200%', 'scale label');
  check(a.dpiLabel == '192 DPI', 'raw DPI label');

  // 5. The authoritative ratio comes from the real overlay layout.
  check(layoutExportScale(1920, 3840) == 0.5,
      'layout ratio at 200% DPI');
  check(layoutExportScale(1920, 1920) == 1.0,
      'layout ratio at 100% DPI');
  check(layoutExportScale(2560, 3840) > 0.66,
      'a new DPI is picked up from the fresh layout width');
  check(layoutExportScale(1, 0) == 1.0, 'zero physical width is safe');

  // 6. Reaction: no-op when nothing changed, refresh at home, re-capture
  //    while an overlay is frozen on the old desktop.
  check(classifyDisplayChange(a, snap(), false) == DisplayReaction.none,
      'no reaction on an unchanged display');
  check(classifyDisplayChange(a, snap(w: 2560), false) ==
      DisplayReaction.refresh,
      'resolution change at home only refreshes cached metrics');
  check(classifyDisplayChange(a, snap(dpr: 1.25), true) ==
      DisplayReaction.restartCapture,
      'DPI change during a capture restarts it with fresh bounds');
  check(classifyDisplayChange(null, a, true) ==
      DisplayReaction.restartCapture,
      'first poll during a capture seeds the watcher');

  // 7. Floating capture/annotation chrome follows the effective theme.
  //    Every panel (selection toolbar, mode switch, inline editor, pixel
  //    loupe readout, toast) shares these colours, so both variants must be
  //    legible: light panel + dark text, dark panel + light text.
  const lightChrome = OverlayPaletteSpec.light;
  const darkChrome = OverlayPaletteSpec.dark;
  check(OverlayPaletteSpec.forBrightness(UiBrightness.light) == lightChrome,
      'overlay palette resolves to light chrome');
  check(OverlayPaletteSpec.forBrightness(UiBrightness.dark) == darkChrome,
      'overlay palette resolves to dark chrome');
  final lightSurface = argbLuminance(lightChrome.surface);
  final darkSurface = argbLuminance(darkChrome.surface);
  check(lightSurface > 230 && darkSurface < 60,
      'light/dark toolbar surfaces are visibly different '
      '(${lightSurface.toStringAsFixed(0)} vs '
      '${darkSurface.toStringAsFixed(0)})');
  check(lightSurface - darkSurface > 180,
      'theme switch repaints the overlay chrome '
      '(delta ${(lightSurface - darkSurface).toStringAsFixed(0)})');
  for (final entry in <String, OverlayPaletteSpec>{
    'light': lightChrome,
    'dark': darkChrome,
  }.entries) {
    final p = entry.value;
    final contrast =
        (argbLuminance(p.surface) - argbLuminance(p.text)).abs();
    check(contrast > 120,
        '${entry.key} overlay: panel/text contrast '
        '${contrast.toStringAsFixed(0)}');
    check((argbLuminance(p.accent) - argbLuminance(p.onAccent)).abs() > 90,
        '${entry.key} overlay: accent/onAccent contrast is readable');
    check(argbAlpha(p.surface) >= 230,
        '${entry.key} overlay: panel is opaque enough over a dimmed screen');
    check(argbAlpha(p.surfaceStrong) >= 230,
        '${entry.key} overlay: toast / text field is opaque enough');
    check(p.border != p.borderSubtle && p.text != p.textMuted,
        '${entry.key} overlay: borders and text tiers are distinct');
  }
  check(argbLuminance(lightChrome.loupeBackdrop) >
          argbLuminance(darkChrome.loupeBackdrop) + 100,
      'loupe empty-area backdrop follows the theme');

  // 8. Native record shape used by both ScreenInfo and DisplaySnapshot.
  final nativeRecord = (
    x: -1920,
    y: 0,
    w: 3840,
    h: 2160,
    dpr: 2.0,
    sig: 'monitors',
  );
  final fromNative = DisplaySnapshot.fromNative(nativeRecord);
  check(fromNative.x == -1920 && fromNative.signature == 'monitors',
      'DisplaySnapshot reads the native screen_info record');

  print('\nALL THEME / DISPLAY / SETTINGS CHECKS PASSED');
}
