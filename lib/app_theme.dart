import 'package:flutter/material.dart';

import 'ui_policy.dart';

/// Light/dark Material themes plus the small hand-tuned palette used by the
/// launcher. The capture overlay keeps its own dark chrome (it sits on top of
/// a dimmed screenshot), so only the launcher follows Windows here.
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
