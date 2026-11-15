// Pure-Dart regression checks for the mosaic downsampler and grid snapping.
//
//   dart tools/verify_mosaic.dart
// ignore_for_file: avoid_print
import 'dart:typed_data';

import 'package:sunshot/mosaic.dart';

void check(bool ok, String message) {
  if (!ok) throw StateError('FAIL: $message');
  print('PASS: $message');
}

Uint8List bitmap(
    int w, int h, List<int> Function(int x, int y) pixel) {
  final out = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final rgba = pixel(x, y);
      final o = (y * w + x) * 4;
      for (var c = 0; c < 4; c++) {
        out[o + c] = rgba[c];
      }
    }
  }
  return out;
}

List<int> at(Uint8List data, int width, int x, int y) {
  final o = (y * width + x) * 4;
  return [data[o], data[o + 1], data[o + 2], data[o + 3]];
}

void main() {
  // 1. A single flat colour must survive every level unchanged.
  final flat = bitmap(33, 17, (x, y) => [12, 34, 56, 255]);
  for (final block in mosaicBlocks) {
    final r = buildMosaicRaster(flat, 33, 17, block);
    check(r.rgba.length == r.width * r.height * 4,
        'block=$block buffer matches the declared raster size');
    var same = true;
    for (var y = 0; y < r.height; y++) {
      for (var x = 0; x < r.width; x++) {
        final p = at(r.rgba, r.width, x, y);
        if (p[0] != 12 || p[1] != 34 || p[2] != 56 || p[3] != 255) {
          same = false;
        }
      }
    }
    check(same, 'block=$block preserves a flat colour in every cell');
  }
  check(mosaicBlocks.length == 3 &&
          mosaicBlocks[0] < mosaicBlocks[1] &&
          mosaicBlocks[1] < mosaicBlocks[2],
      'three increasing cell sizes are offered');

  // 2. Exact arithmetic mean of a 2x2 cell across all four channels.
  final mixed = Uint8List(2 * 2 * 4);
  void put(int x, int y, int r, int g, int b, int a) {
    final o = (y * 2 + x) * 4;
    mixed[o] = r;
    mixed[o + 1] = g;
    mixed[o + 2] = b;
    mixed[o + 3] = a;
  }

  put(0, 0, 0, 0, 0, 255);
  put(1, 0, 100, 200, 50, 255);
  put(0, 1, 50, 50, 50, 255);
  put(1, 1, 50, 50, 50, 255);
  final averaged = buildMosaicRaster(mixed, 2, 2, 2);
  check(averaged.width == 1 && averaged.height == 1,
      '2x2 source / 2px block produces a 1x1 raster');
  final px = at(averaged.rgba, 1, 0, 0);
  check(px[0] == 50 && px[1] == 75 && px[2] == 37 && px[3] == 255,
      'cell colour is the arithmetic mean, not a sampled pixel ($px)');

  // 3. Partial cells at the right/bottom edge average only existing pixels.
  // R = x*10, A = y*100, so a 5x3 source with 2px blocks yields 3x2 cells.
  final partial = bitmap(5, 3, (x, y) => [x * 10, 0, 0, y * 100]);
  final p = buildMosaicRaster(partial, 5, 3, 2);
  check(p.width == 3 && p.height == 2,
      'non-divisible dimensions round up to 3x2 cells');
  check(at(p.rgba, p.width, 0, 0)[0] == 5 &&
        at(p.rgba, p.width, 1, 0)[0] == 25 &&
        at(p.rgba, p.width, 2, 0)[0] == 40,
      'partial right-edge cell averages 1 pixel (40), not 2');
  check(at(p.rgba, p.width, 0, 0)[3] == 50 &&
        at(p.rgba, p.width, 0, 1)[3] == 200,
      'partial bottom-edge cell averages one row (alpha 200)');

  // 4. Raster dimensions for a realistic full-screen capture.
  final big = buildMosaicRaster(Uint8List(1920 * 1080 * 4), 1920, 1080, 16);
  check(big.width == 120 && big.height == 68,
      '1920x1080 at 16px yields 120x68 (no off-by-one at the edges)');
  final small = buildMosaicRaster(Uint8List(40 * 30 * 4), 40, 30, 28);
  check(small.width == 2 && small.height == 2,
      '40x30 at 28px yields 2x2');

  // 5. Fine detail is destroyed: alternating black/white columns become one
  // mid-grey cell. This is the actual privacy property of the tool.
  final stripes = bitmap(8, 8, (x, y) => [x.isEven ? 0 : 255, 0, 0, 255]);
  final blurred = buildMosaicRaster(stripes, 8, 8, 8);
  final grey = at(blurred.rgba, blurred.width, 0, 0)[0];
  check(blurred.width == 1 && blurred.height == 1 && grey >= 120 && grey <= 135,
      'high-frequency stripes collapse to one mid-grey cell ($grey)');

  // 6. Grid snapping always grows the rectangle outwards, handles a reverse
  // drag, and is a no-op for rectangles already on the grid.
  final g1 = snapRectToGrid(3, 5, 19, 23, 8);
  check(g1.left == 0 && g1.top == 0 && g1.right == 24 && g1.bottom == 24,
      'drag is snapped outwards to whole cells');
  final g2 = snapRectToGrid(19, 23, 3, 5, 8);
  check(g2.left == 0 && g2.top == 0 && g2.right == 24 && g2.bottom == 24,
      'reverse drag produces the same normalised rectangle');
  final g3 = snapRectToGrid(8, 16, 24, 32, 8);
  check(g3.left == 8 && g3.top == 16 && g3.right == 24 && g3.bottom == 32,
      'already-aligned rectangle is unchanged');
  final g4 = snapRectToGrid(1, 1, 2, 2, 28);
  check(g4.left == 0 && g4.top == 0 && g4.right == 28 && g4.bottom == 28,
      'a tiny drag still covers at least one full cell');

  print('ALL PASS: mosaic maths');
}
