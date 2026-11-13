import 'dart:typed_data';

/// Pure, Flutter-independent maths for the pixel loupe. Keeping this in a
/// separate file lets `tools/verify_magnifier.dart` run on the plain Dart VM
/// (the widget layer needs dart:ui, which the standalone VM does not provide).

/// A rectangle described by plain numbers (no dart:ui dependency).
typedef LoupeRect = ({
  double left,
  double top,
  double width,
  double height
});

/// Reads one straight-RGBA pixel from the frozen screen bitmap.
/// Returns null for out-of-range coordinates or truncated buffers.
({int r, int g, int b, int a})? samplePixel(
    Uint8List pixels, int width, int height, int x, int y) {
  if (width <= 0 || height <= 0) return null;
  final px = x.clamp(0, width - 1);
  final py = y.clamp(0, height - 1);
  final offset = (py * width + px) * 4;
  if (offset + 3 >= pixels.length) return null;
  return (
    r: pixels[offset],
    g: pixels[offset + 1],
    b: pixels[offset + 2],
    a: pixels[offset + 3],
  );
}

/// Source rectangle in frozen-image physical pixels, centred on the cursor
/// and clipped to the image bounds. Clipping is essential near screen edges:
/// without it drawImageRect would stretch the last row/column.
LoupeRect loupeSource(double cx, double cy, double srcW, double srcH,
    double imageW, double imageH) {
  final left = (cx - srcW / 2).clamp(0.0, imageW);
  final top = (cy - srcH / 2).clamp(0.0, imageH);
  final right = (cx + srcW / 2).clamp(0.0, imageW);
  final bottom = (cy + srcH / 2).clamp(0.0, imageH);
  return (
    left: left,
    top: top,
    width: (right - left).clamp(0.0, srcW),
    height: (bottom - top).clamp(0.0, srcH),
  );
}

/// Maps the (possibly clipped) source rectangle into the loupe box.
LoupeRect loupeDest(LoupeRect source, double fullLeft, double fullTop,
    double cellX, double cellY) =>
    (
      left: (source.left - fullLeft) * cellX,
      top: (source.top - fullTop) * cellY,
      width: source.width * cellX,
      height: source.height * cellY,
    );

String hexColor(int r, int g, int b) {
  final value = '${r.toRadixString(16).padLeft(2, '0')}'
      '${g.toRadixString(16).padLeft(2, '0')}'
      '${b.toRadixString(16).padLeft(2, '0')}';
  return '#${value.toUpperCase()}';
}
