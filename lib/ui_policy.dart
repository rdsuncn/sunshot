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
