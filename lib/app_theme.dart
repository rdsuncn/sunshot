import 'package:flutter/material.dart';

import 'ui_policy.dart';

/// Light/dark Material themes plus the small hand-tuned palettes used by the
/// launcher and by the floating capture/annotation chrome. Both follow the
/// effective Windows theme; the overlay needs its own (more opaque) surfaces
/// because it is drawn over a dimmed screenshot.
const Color brandBlue = Color(0xFF2563EB);

class AppThemes {
  AppThemes._();

  static ThemeData light() => _base(Brightness.light);
  static ThemeData dark() => _base(Brightness.dark);

  static ThemeData _base(Brightness brightness) {
    final isDark = brightness == Brightness.dark;
    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: ColorScheme.fromSeed(
        seedColor: brandBlue,
        brightness: brightness,
      ),
      scaffoldBackgroundColor:
          isDark ? const Color(0xFF0F172A) : const Color(0xFFF6F8FC),
      dividerColor: isDark ? const Color(0xFF334155) : const Color(0xFFE2E8F0),
    );
  }

  static ThemeMode materialMode(UiBrightness brightness) =>
      brightness == UiBrightness.dark ? ThemeMode.dark : ThemeMode.light;
}

/// Theme-aware replacements for the hard-coded slate colours the launcher
/// originally used. Getters (rather than constants) so a Windows theme
/// switch repaints instantly.
extension SunshotPalette on BuildContext {
  bool get ssDark => Theme.of(this).brightness == Brightness.dark;

  Color get ssBackground =>
      ssDark ? const Color(0xFF0F172A) : const Color(0xFFF6F8FC);
  Color get ssSurface =>
      ssDark ? const Color(0xFF1B2537) : Colors.white;
  Color get ssBorder =>
      ssDark ? const Color(0xFF334155) : const Color(0xFFE2E8F0);
  Color get ssText =>
      ssDark ? const Color(0xFFE8EDF5) : const Color(0xFF1E293B);
  Color get ssMuted =>
      ssDark ? const Color(0xFF9AA9BD) : const Color(0xFF64748B);
  Color get ssFaint =>
      ssDark ? const Color(0xFF6B7C93) : const Color(0xFF94A3B8);
  Color get ssChip =>
      ssDark ? const Color(0xFF27374F) : const Color(0xFFF1F5F9);
  Color get ssChipText =>
      ssDark ? const Color(0xFFD5DFEC) : const Color(0xFF475569);
  Color get ssSection =>
      ssDark ? const Color(0xFFE2E8F0) : const Color(0xFF334155);
  Color get ssAccent =>
      ssDark ? const Color(0xFF7CAAFF) : brandBlue;
  Color get ssAccentInk =>
      ssDark ? const Color(0xFFBFDBFE) : const Color(0xFF1E3A8A);
  Color get ssAccentSurface =>
      ssDark ? const Color(0xFF1E3358) : const Color(0xFFEFF4FF);
  Color get ssError =>
      ssDark ? const Color(0xFFFCA5A5) : const Color(0xFFB91C1C);
}

/// Theme-aware colours for every panel drawn on top of the frozen screenshot:
/// the selection toolbar, mode switch, inline annotation editor, pixel loupe
/// readout and the in-app toast. CustomPainters cannot read `BuildContext`, so
/// the relevant colours are also forwarded as constructor arguments.
class OverlayColors {
  final OverlayPaletteSpec spec;

  const OverlayColors(this.spec);

  static OverlayColors of(BuildContext context) => OverlayColors(
        OverlayPaletteSpec.forBrightness(
          Theme.of(context).brightness == Brightness.dark
              ? UiBrightness.dark
              : UiBrightness.light,
        ),
      );

  Color get surface => Color(spec.surface);
  Color get surfaceStrong => Color(spec.surfaceStrong);
  Color get border => Color(spec.border);
  Color get borderSubtle => Color(spec.borderSubtle);
  Color get text => Color(spec.text);
  Color get textMuted => Color(spec.textMuted);
  Color get textFaint => Color(spec.textFaint);
  Color get chipIdle => Color(spec.chipIdle);
  Color get accent => Color(spec.accent);
  Color get onAccent => Color(spec.onAccent);
  Color get accentSurface => Color(spec.accentSurface);
  Color get shadow => Color(spec.shadow);
  Color get fieldFill => Color(spec.fieldFill);
  Color get loupeBackdrop => Color(spec.loupeBackdrop);

  /// Badge / size label background: accent with a little transparency.
  Color get labelBackground => accent.withValues(alpha: 0.90);

  /// Translucent accent used for the hovered-window highlight.
  Color get hoverFill => accent.withValues(alpha: 0.13);
}
