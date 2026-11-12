import 'dart:typed_data';

/// Adds DPI metadata to a PNG without touching a single pixel.
///
/// Flutter's PNG encoder emits no `pHYs` chunk. A full-resolution screenshot
/// from a 200% display therefore has no size hint for paste targets, and DPI
/// aware ones would show it twice as large. This injects (or replaces) a
/// `pHYs` chunk declaring `96 * dpiScale` DPI, so the physical size stays the
/// one the user selected while every captured pixel is preserved.
const List<int> _pngSignature = <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
];

/// Returns [png] with a `pHYs` chunk for [dpiScale] (1.0 -> 96 DPI,
/// 2.0 -> 192 DPI). Malformed input is returned unchanged.
Uint8List pngWithDpi(Uint8List png, double dpiScale) {
  if (png.length < 33) return png;
  for (var i = 0; i < 8; i++) {
    if (png[i] != _pngSignature[i]) return png;
  }

  final scale = dpiScale.isFinite ? dpiScale.clamp(0.25, 16.0) : 1.0;
  final ppu = (96.0 * scale / 0.0254).round().clamp(1, 0xFFFFFFFF);
  final physData = Uint8List(9);
  final physView = ByteData.sublistView(physData);
  physView.setUint32(0, ppu, Endian.big); // pixels per unit, X
  physView.setUint32(4, ppu, Endian.big); // pixels per unit, Y
  physData[8] = 1; // unit = meter

  // Parse the chunk stream: an existing pHYs must be replaced, not duplicated.
  final chunks = <_Chunk>[];
  var offset = 8;
  var firstIdat = -1;
  while (offset + 12 <= png.length) {
    final length = _be32(png, offset);
    if (length > png.length - offset - 12) return png; // truncated / corrupt
    final type = String.fromCharCodes(png.sublist(offset + 4, offset + 8));
    if (type == 'IDAT' && firstIdat < 0) firstIdat = chunks.length;
    chunks.add(_Chunk(
        type, Uint8List.sublistView(png, offset + 8, offset + 8 + length)));
    offset += 12 + length;
    if (type == 'IEND') break;
  }
  if (chunks.isEmpty || chunks.first.type != 'IHDR' || firstIdat < 0) {
    return png;
  }

  final phys = _Chunk('pHYs', physData);
  final existing = chunks.indexWhere((c) => c.type == 'pHYs');
  if (existing >= 0) {
    chunks[existing] = phys;
  } else {
    // pHYs must appear after IHDR and before the first IDAT.
    chunks.insert(1, phys);
  }

  final out = BytesBuilder(copy: false);
  out.add(_pngSignature);
  for (final chunk in chunks) {
    final head = Uint8List(8);
    ByteData.sublistView(head).setUint32(0, chunk.data.length, Endian.big);
    for (var i = 0; i < 4; i++) {
      head[4 + i] = chunk.type.codeUnitAt(i);
    }
    final crcInput = Uint8List(4 + chunk.data.length);
    for (var i = 0; i < 4; i++) {
      crcInput[i] = chunk.type.codeUnitAt(i);
    }
    crcInput.setRange(4, crcInput.length, chunk.data);
    final crc = Uint8List(4);
    ByteData.sublistView(crc).setUint32(0, _crc32(crcInput), Endian.big);
    out.add(head);
    out.add(chunk.data);
    out.add(crc);
  }
  return out.takeBytes();
}

class _Chunk {
  final String type;
  final Uint8List data;

  const _Chunk(this.type, this.data);
}

int _be32(Uint8List bytes, int offset) =>
    (bytes[offset] << 24) |
    (bytes[offset + 1] << 16) |
    (bytes[offset + 2] << 8) |
    bytes[offset + 3];

/// CRC-32 (IEEE 802.3) over the chunk type + data, as required by PNG.
int _crc32(Uint8List bytes) {
  var crc = 0xFFFFFFFF;
  for (final byte in bytes) {
    crc ^= byte;
    for (var i = 0; i < 8; i++) {
      crc = (crc >> 1) ^ ((crc & 1) == 1 ? 0xEDB88320 : 0);
    }
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}
