// Pure-Dart regression checks for the pixel loupe maths and the new setting.
//
//   dart tools/verify_magnifier.dart
// ignore_for_file: avoid_print
import 'dart:typed_data';

import 'package:sunshot/loupe_math.dart';
import 'package:sunshot/settings.dart';

void check(bool ok, String message) {
  if (!ok) throw StateError('FAIL: $message');
  print('PASS: $message');
}

bool near(double a, double b) => (a - b).abs() < 0.0001;

void main() {
  // 4x3 straight-RGBA test screen: pixel (2,1) is a known light blue.
  final pixels = Uint8List(4 * 3 * 4);
  for (var y = 0; y < 3; y++) {
    for (var x = 0; x < 4; x++) {
      final o = (y * 4 + x) * 4;
      pixels[o] = x * 30;
      pixels[o + 1] = y * 40;
      pixels[o + 2] = 200;
      pixels[o + 3] = 255;
    }
  }
  pixels[(1 * 4 + 2) * 4] = 0x9A;
  pixels[(1 * 4 + 2) * 4 + 1] = 0xD5;
  pixels[(1 * 4 + 2) * 4 + 2] = 0xFF;

  final centre = samplePixel(pixels, 4, 3, 2, 1);
  check(centre != null, 'samplePixel returns a pixel');
  check(centre!.r == 0x9A && centre.g == 0xD5 && centre.b == 0xFF,
      'samplePixel reads the exact cursor pixel');
  check(hexColor(centre.r, centre.g, centre.b) == '#9AD5FF',
      'hexColor formats the readout (${hexColor(centre.r, centre.g, centre.b)})');
  check(samplePixel(pixels, 4, 3, -7, 99)!.b == 200,
      'samplePixel clamps out-of-range coordinates');
  check(samplePixel(Uint8List(8), 4, 3, 2, 1) == null,
      'samplePixel rejects a truncated buffer');

  // Loupe centred well inside the image: full source, destination fills box.
  final mid = loupeSource(100, 100, 20, 20, 400, 300);
  check(near(mid.left, 90) && near(mid.top, 90) &&
      near(mid.width, 20) && near(mid.height, 20),
      'loupeSource is centred and unclipped inside the image');
  final midDest = loupeDest(mid, 90, 90, 8, 8);
  check(near(midDest.left, 0) && near(midDest.top, 0) &&
      near(midDest.width, 160) && near(midDest.height, 160),
      'loupeDest maps the source to the zoomed box');

  // Top-left corner: source is clipped, destination starts at an offset so
  // the visible pixels are not stretched to fill the loupe.
  final corner = loupeSource(2, 3, 20, 20, 400, 300);
  check(near(corner.left, 0) && near(corner.top, 0) &&
      near(corner.width, 12) && near(corner.height, 13),
      'loupeSource clips at the top-left screen edge');
  final cornerDest = loupeDest(corner, -8, -7, 8, 8);
  check(near(cornerDest.left, 64) && near(cornerDest.top, 56),
      'loupeDest keeps clipped pixels aligned with the cursor');
  final outside = loupeSource(450, 350, 20, 20, 400, 300);
  check(outside.width == 0 && outside.height == 0,
      'loupeSource yields an empty rect fully outside the image');

  // The new "magnifier" preference must round-trip through JSON.
  final defaults = AppSettings.defaults();
  check(defaults.magnifier, 'magnifier is on by default');
  final off = defaults.copyWith(magnifier: false);
  check(!off.magnifier && !AppSettings.fromJson(off.toJson()).magnifier,
      'magnifier setting survives the JSON round trip');
  final legacy = AppSettings.fromJson(<String, dynamic>{
    'copyClosesWindow': true,
  });
  check(legacy.magnifier, 'older settings files fall back to magnifier on');

  print('\nALL MAGNIFIER CHECKS PASSED');
}
