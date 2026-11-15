import 'dart:math' as math;
import 'dart:typed_data';

/// Physical-pixel cell sizes (in crop/image space) offered by the mosaic tool.
/// Three levels are pre-computed once per editor session, so switching the
/// brush size never invalidates annotations that were already drawn.
const List<int> mosaicBlocks = <int>[8, 16, 28];

/// A straight-RGBA downsampled copy of the captured image: every output pixel
/// is the arithmetic mean of one `block x block` cell. Drawing this small
/// image back over the original area with `FilterQuality.none` produces a real
/// mosaic (each cell becomes one flat square) at the cost of a single
/// `drawImageRect`, no matter how large the selected area is.
class MosaicRaster {
  final int width;
  final int height;
  final Uint8List rgba;

  const MosaicRaster(this.width, this.height, this.rgba);
}

/// Averages each `block x block` cell of a straight-RGBA bitmap into one
/// pixel. Rows/columns at the right/bottom edge may be partial; those cells
/// average only the pixels that actually exist, so a 1920x1080 image at a
/// 16px block yields 120x68 pixels without ever reading out of bounds.
///
/// Deliberately free of `dart:ui` and Flutter so the maths can be verified on
/// the plain Dart VM in `tools/verify_mosaic.dart`.
MosaicRaster buildMosaicRaster(
    Uint8List src, int srcWidth, int srcHeight, int block) {
  assert(block > 0, 'mosaic block must be positive');
  assert(src.length >= srcWidth * srcHeight * 4,
      'source buffer is smaller than the declared bitmap');
  final width = (srcWidth + block - 1) ~/ block;
  final height = (srcHeight + block - 1) ~/ block;
  final out = Uint8List(width * height * 4);

  for (var gy = 0; gy < height; gy++) {
    final y0 = gy * block;
    final y1 = math.min(y0 + block, srcHeight);
    for (var gx = 0; gx < width; gx++) {
      final x0 = gx * block;
      final x1 = math.min(x0 + block, srcWidth);
      var r = 0;
      var g = 0;
      var b = 0;
      var a = 0;
      var count = 0;
      for (var y = y0; y < y1; y++) {
        var i = (y * srcWidth + x0) * 4;
        for (var x = x0; x < x1; x++) {
          r += src[i];
          g += src[i + 1];
          b += src[i + 2];
          a += src[i + 3];
          i += 4;
          count++;
        }
      }
      if (count == 0) continue;
      final o = (gy * width + gx) * 4;
      out[o] = r ~/ count;
      out[o + 1] = g ~/ count;
      out[o + 2] = b ~/ count;
      out[o + 3] = a ~/ count;
    }
  }
  return MosaicRaster(width, height, out);
}

/// Snaps a dragged rectangle outwards to whole mosaic cells. Keeping both the
/// source lookup rectangle and the destination rectangle on the same integer
/// grid is what makes the enlarged small image line up exactly with the cell
/// boundaries - a fractional source offset would shift every square by up to
/// half a block. Snapping outwards also errs on the side of covering more of
/// the sensitive region than the user selected.
({double left, double top, double right, double bottom}) snapRectToGrid(
    double left, double top, double right, double bottom, int block) {
  final l = (math.min(left, right) / block).floor() * block;
  final t = (math.min(top, bottom) / block).floor() * block;
  final r = (math.max(left, right) / block).ceil() * block;
  final b = (math.max(top, bottom) / block).ceil() * block;
  return (
    left: l.toDouble(),
    top: t.toDouble(),
    right: r.toDouble(),
    bottom: b.toDouble(),
  );
}
