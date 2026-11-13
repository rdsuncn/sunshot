import 'settings.dart';

/// Pure-Dart decisions (no Flutter imports) for theme and live DPI handling.
/// Keeping them here lets `tools/verify_display_theme.dart` exercise every
/// branch without a running window.

enum UiBrightness { light, dark }

/// [systemIsDark] comes from the Windows "AppsUseLightTheme" registry value.
UiBrightness resolveBrightness(AppThemeMode mode, bool systemIsDark) =>
    switch (mode) {
      AppThemeMode.light => UiBrightness.light,
      AppThemeMode.dark => UiBrightness.dark,
      AppThemeMode.system =>
        systemIsDark ? UiBrightness.dark : UiBrightness.light,
    };

/// A point-in-time view of the virtual desktop.
///
/// [signature] is produced on the native side from the monitor rectangles,
/// per-monitor effective DPI and the monitor count. It catches changes that
/// leave the virtual bounds unchanged (e.g. a secondary monitor's scaling).
class DisplaySnapshot {
  final int x;
  final int y;
  final int w;
  final int h;
  final double dpr;
  final String signature;

  const DisplaySnapshot({
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    required this.dpr,
    required this.signature,
  });

  factory DisplaySnapshot.fromNative(
          ({int x, int y, int w, int h, double dpr, String sig}) r) =>
      DisplaySnapshot(
        x: r.x,
        y: r.y,
        w: r.w,
        h: r.h,
        dpr: r.dpr,
        signature: r.sig,
      );

  bool sameAs(DisplaySnapshot other) =>
      x == other.x &&
      y == other.y &&
      w == other.w &&
      h == other.h &&
      (dpr - other.dpr).abs() < 0.001 &&
      signature == other.signature;

  bool differsFrom(DisplaySnapshot? other) =>
      other == null || !sameAs(other);

  /// Physical -> logical factor used for exported files. This is only a seed:
  /// the overlay refines it from its real layout ratio once measured.
  double get exportScale => dpr > 1.01 ? 1.0 / dpr : 1.0;

  String get resolutionLabel => '$w × $h';
  String get scaleLabel => '${(dpr * 100).round()}%';
  String get dpiLabel => '${(dpr * 96).round()} DPI';

  @override
  String toString() =>
      'DisplaySnapshot($resolutionLabel, $scaleLabel, sig=$signature)';
}

/// The authoritative physical->logical factor comes from the actual overlay
/// layout, not from a cached DPI value. This is what makes a DPI change live:
/// Windows resizes the window, the LayoutBuilder sees the new logical width,
/// and the next capture/export uses the fresh ratio.
double layoutExportScale(double logicalWidth, int physicalWidth) {
  if (physicalWidth <= 0) return 1.0;
  return (logicalWidth / physicalWidth).clamp(0.05, 1.0);
}

/// What the app must do when a display/DPI change is observed.
enum DisplayReaction { none, refresh, restartCapture }

DisplayReaction classifyDisplayChange(
        DisplaySnapshot? previous, DisplaySnapshot current, bool captureActive) {
  if (!current.differsFrom(previous)) return DisplayReaction.none;
  // A frozen overlay is a bitmap of the OLD desktop. Keeping it would show
  // stretched / cropped content, so re-capture with the new metrics instead.
  return captureActive
      ? DisplayReaction.restartCapture
      : DisplayReaction.refresh;
}

/// Pure-Dart ARGB values for the floating capture/annotation chrome.
///
/// These panels sit on top of a dimmed screenshot, so they need their own
/// palette rather than the launcher's `ThemeData` surfaces — but they MUST
/// still follow the effective light/dark theme. Keeping the raw integers here
/// (instead of `dart:ui.Color`) lets `tools/verify_display_theme.dart` assert
/// the contrast of both variants without starting a Flutter engine.
class OverlayPaletteSpec {
  /// Toolbar / info-box background (slightly translucent).
  final int surface;

  /// Opaque-ish background for text fields and toasts.
  final int surfaceStrong;
  final int border;
  final int borderSubtle;
  final int text;
  final int textMuted;
  final int textFaint;
  final int chipIdle;
  final int accent;
  final int onAccent;
  final int accentSurface;
  final int shadow;
  final int fieldFill;
  /// Empty-area background behind the magnified pixels.
  final int loupeBackdrop;

  const OverlayPaletteSpec({
    required this.surface,
    required this.surfaceStrong,
    required this.border,
    required this.borderSubtle,
    required this.text,
    required this.textMuted,
    required this.textFaint,
    required this.chipIdle,
    required this.accent,
    required this.onAccent,
    required this.accentSurface,
    required this.shadow,
    required this.fieldFill,
    required this.loupeBackdrop,
  });

  factory OverlayPaletteSpec.forBrightness(UiBrightness brightness) =>
      brightness == UiBrightness.dark ? dark : light;

  static const light = OverlayPaletteSpec(
    surface: 0xF6FFFFFF,
    surfaceStrong: 0xFFF8FAFD,
    border: 0x330F172A,
    borderSubtle: 0x1F0F172A,
    text: 0xFF1E293B,
    textMuted: 0xFF475569,
    textFaint: 0xFF64748B,
    chipIdle: 0x140F172A,
    accent: 0xFF2563EB,
    onAccent: 0xFFFFFFFF,
    accentSurface: 0xFFEFF4FF,
    shadow: 0x33000000,
    fieldFill: 0x0D0F172A,
    loupeBackdrop: 0xFFE8EDF5,
  );

  static const dark = OverlayPaletteSpec(
    surface: 0xF21B2230,
    surfaceStrong: 0xF815202C,
    border: 0x3DFFFFFF,
    borderSubtle: 0x1FFFFFFF,
    text: 0xFFFFFFFF,
    textMuted: 0xB3FFFFFF,
    textFaint: 0x99FFFFFF,
    chipIdle: 0x1AFFFFFF,
    accent: 0xFF7CAAFF,
    onAccent: 0xFF0B1626,
    accentSurface: 0xFF1E3358,
    shadow: 0x59000000,
    fieldFill: 0x1AFFFFFF,
    loupeBackdrop: 0xFF101720,
  );
}

/// Relative luminance of a packed ARGB colour (0..255). Used by the pure-Dart
/// regression to prove the two palettes are actually different and readable.
double argbLuminance(int argb) {
  final r = (argb >> 16) & 0xFF;
  final g = (argb >> 8) & 0xFF;
  final b = argb & 0xFF;
  return r * 0.299 + g * 0.587 + b * 0.114;
}

int argbAlpha(int argb) => (argb >> 24) & 0xFF;
