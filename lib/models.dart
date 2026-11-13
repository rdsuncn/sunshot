import 'dart:ui';

/// Virtual desktop bounds in physical screen pixels (may have negative x/y).
/// [dpr] is the physical->logical Windows DPI factor: 2.0 at 200% scaling.
class ScreenInfo {
  final int x;
  final int y;
  final int w;
  final int h;
  final double dpr;
  /// Native fingerprint of monitors + per-monitor DPI. Used by the live DPI
  /// watcher to detect a layout change without restarting the process.
  final String displaySignature;

  const ScreenInfo(this.x, this.y, this.w, this.h,
      [this.dpr = 1.0, this.displaySignature = '']);

  Rect get rect =>
      Rect.fromLTWH(x.toDouble(), y.toDouble(), w.toDouble(), h.toDouble());

  /// Factor applied to captured bitmaps so exported images keep the size the
  /// user selected on screen, regardless of the display's DPI scaling.
  double get outputScale => dpr > 1.01 ? 1.0 / dpr : 1.0;

  factory ScreenInfo.fromNative(
          ({int x, int y, int w, int h, double dpr, String sig}) r) =>
      ScreenInfo(r.x, r.y, r.w, r.h, r.dpr, r.sig);
}

/// A selectable top level window, rectangle in physical screen pixels.
class WindowEntry {
  final int hwnd;
  final String title;
  final String className;
  final Rect rect;

  const WindowEntry(this.hwnd, this.title, this.className, this.rect);

  factory WindowEntry.fromJson(Map<String, dynamic> m) {
    final l = (m['l'] as num).toDouble();
    final t = (m['t'] as num).toDouble();
    final r = (m['r'] as num).toDouble();
    final b = (m['b'] as num).toDouble();
    return WindowEntry(
      (m['hwnd'] as num).toInt(),
      m['title'] as String? ?? '',
      m['class'] as String? ?? '',
      Rect.fromLTRB(l, t, r, b),
    );
  }
}
