// Regression check for lib/png_dpi.dart. Pure Dart, no Flutter engine needed.
//
//   dart run tools/verify_png_dpi.dart
//
// Builds a tiny PNG, injects pHYs for 200% DPI, verifies every chunk CRC and
// that IDAT (the pixels) is byte-identical, then writes the result to %TEMP%
// so tools/verify_clipboard.py can cross-check it with Python's zlib.crc32.

import 'dart:io';
import 'dart:typed_data';

import 'package:sunshot/png_dpi.dart';

int _crc32(List<int> bytes) {
  var crc = 0xFFFFFFFF;
  for (final byte in bytes) {
    crc ^= byte;
    for (var i = 0; i < 8; i++) {
      crc = (crc >> 1) ^ ((crc & 1) == 1 ? 0xEDB88320 : 0);
    }
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

Uint8List _chunk(String type, Uint8List data) {
  final builder = BytesBuilder();
  final length = Uint8List(4);
  ByteData.sublistView(length).setUint32(0, data.length, Endian.big);
  final typeBytes = Uint8List.fromList(type.codeUnits);
  final crcInput = Uint8List(4 + data.length);
  crcInput.setRange(0, 4, typeBytes);
  crcInput.setRange(4, crcInput.length, data);
  final crc = Uint8List(4);
  ByteData.sublistView(crc).setUint32(0, _crc32(crcInput), Endian.big);
  builder.add(length);
  builder.add(typeBytes);
  builder.add(data);
  builder.add(crc);
  return builder.takeBytes();
}

Uint8List _makePng() {
  final signature = <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
  final ihdr = Uint8List(13);
  final view = ByteData.sublistView(ihdr);
  view.setUint32(0, 2); // width
  view.setUint32(4, 1); // height
  ihdr[8] = 8; // bit depth
  ihdr[9] = 6; // colour type: RGBA
  // One row: filter byte + two RGBA pixels (red, green).
  final scanlines = Uint8List.fromList(<int>[
    0, 255, 0, 0, 255, 0, 255, 0, 255,
  ]);
  final idat = Uint8List.fromList(ZLibCodec().encode(scanlines));
  final builder = BytesBuilder()
    ..add(signature)
    ..add(_chunk('IHDR', ihdr))
    ..add(_chunk('IDAT', idat))
    ..add(_chunk('IEND', Uint8List(0)));
  return builder.takeBytes();
}

class _ChunkInfo {
  final String type;
  final Uint8List data;
  final bool crcOk;

  const _ChunkInfo(this.type, this.data, this.crcOk);
}

List<_ChunkInfo> _parse(Uint8List png) {
  final result = <_ChunkInfo>[];
  var offset = 8;
  while (offset + 12 <= png.length) {
    final length =
        ByteData.sublistView(png, offset).getUint32(0, Endian.big);
    final type = String.fromCharCodes(png.sublist(offset + 4, offset + 8));
    final typeBytes = Uint8List.sublistView(png, offset + 4, offset + 8);
    final data = Uint8List.sublistView(png, offset + 8, offset + 8 + length);
    final stored = ByteData.sublistView(png, offset + 8 + length)
        .getUint32(0, Endian.big);
    final crcInput = Uint8List(4 + length);
    crcInput.setRange(0, 4, typeBytes);
    crcInput.setRange(4, crcInput.length, data);
    result.add(_ChunkInfo(type, data, _crc32(crcInput) == stored));
    offset += 12 + length;
    if (type == 'IEND') break;
  }
  return result;
}

Uint8List _dataOf(List<_ChunkInfo> chunks, String type) {
  for (final chunk in chunks) {
    if (chunk.type == type) return chunk.data;
  }
  return Uint8List(0);
}

bool _same(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

void _check(bool ok, String message) {
  if (!ok) {
    stderr.writeln('FAIL: $message');
    exit(1);
  }
  stdout.writeln('PASS: $message');
}

void main() {
  final original = _makePng();
  final idat = _dataOf(_parse(original), 'IDAT');

  final withDpi = pngWithDpi(original, 2.0);
  final chunks = _parse(withDpi);
  _check(chunks.every((c) => c.crcOk), 'all PNG chunk CRCs are valid');
  _check(
      chunks.where((c) => c.type == 'pHYs').length == 1,
      'exactly one pHYs chunk');
  final phys = _dataOf(chunks, 'pHYs');
  final physView = ByteData.sublistView(phys);
  _check(phys.length == 9 && phys[8] == 1, 'pHYs uses meters');
  _check(physView.getUint32(0, Endian.big) == 7559 &&
      physView.getUint32(4, Endian.big) == 7559,
      'pHYs = 7559 px/m (192 DPI at 200%)');
  _check(_same(_dataOf(chunks, 'IDAT'), idat), 'IDAT pixels unchanged');
  _check(
      chunks[0].type == 'IHDR' &&
          chunks.indexWhere((c) => c.type == 'pHYs') <
              chunks.indexWhere((c) => c.type == 'IDAT'),
      'pHYs sits after IHDR and before IDAT');

  // Re-applying must replace, not duplicate, and must not touch pixels.
  final replaced = _parse(pngWithDpi(withDpi, 1.0));
  _check(replaced.where((c) => c.type == 'pHYs').length == 1,
      're-applying replaces pHYs');
  _check(
      ByteData.sublistView(_dataOf(replaced, 'pHYs'))
              .getUint32(0, Endian.big) ==
          3780,
      'new pHYs = 3780 px/m (96 DPI)');
  _check(_same(_dataOf(replaced, 'IDAT'), idat),
      'IDAT pixels unchanged after replacement');

  final temp = Platform.environment['TEMP'] ?? '.';
  final output = File('$temp/sunshot_phys_test.png');
  output.writeAsBytesSync(withDpi);
  stdout.writeln('WROTE: ${output.path}');
}
