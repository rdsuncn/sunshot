import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'loupe_math.dart';

/// A Snipaste-style loupe that follows the cursor while picking a region:
/// nearest-neighbour pixel zoom, a per-pixel grid, a crosshair, the centre
/// pixel highlight and a coordinate / colour / selection-size readout.
///
/// This widget returns a [Positioned] and must be placed directly in the
/// selection overlay's [Stack].
class PixelLoupe extends StatelessWidget {
  final ui.Image image;
  final Uint8List? pixels;
  final Size imageSize;
  final Offset cursor; // logical overlay coordinates
  final double sx; // logical px per physical px (horizontal)
  final double sy; // logical px per physical px (vertical)
  final Size view; // logical overlay size
  final Size? selectionSize; // logical size of the current selection
  final int screenOriginX; // physical virtual-screen origin
  final int screenOriginY;
  final double zoom;

  static const double boxSize = 136.0;
  static const double infoWidth = 196.0;
  static const double infoHeight = 56.0;

  const PixelLoupe({
    super.key,
    required this.image,
    required this.pixels,
    required this.imageSize,
    required this.cursor,
    required this.sx,
    required this.sy,
    required this.view,
    required this.selectionSize,
    required this.screenOriginX,
    required this.screenOriginY,
    this.zoom = 8.0,
  });

  @override
  Widget build(BuildContext context) {
    final c = OverlayColors.of(context);
    // Zoom is relative to what the user sees, so one captured physical pixel
    // occupies `zoom * sx` logical pixels in the loupe (8x at 100% DPI means
    // 8 logical px; at 200% DPI the same physical pixel is 4 logical px).
    final cellX = zoom * sx;
    final cellY = zoom * sy;
    final srcW = boxSize / cellX;
    final srcH = boxSize / cellY;
    final imagePixel = Offset(cursor.dx / sx, cursor.dy / sy);
    final fullSource =
        Rect.fromCenter(center: imagePixel, width: srcW, height: srcH);
    final rawSource = loupeSource(imagePixel.dx, imagePixel.dy, srcW, srcH,
        imageSize.width, imageSize.height);
    final source = Rect.fromLTWH(
        rawSource.left, rawSource.top, rawSource.width, rawSource.height);
    final rawDest = loupeDest(
        rawSource, fullSource.left, fullSource.top, cellX, cellY);
    final destination = Rect.fromLTWH(
        rawDest.left, rawDest.top, rawDest.width, rawDest.height);

    // Keep the loupe beside the cursor, flipping it before it would cover the
    // point being inspected or run off the screen.
    final totalW = math.max(boxSize, infoWidth);
    final totalH = boxSize + infoHeight + 6;
    var left = cursor.dx + 22;
    if (left + totalW > view.width) left = cursor.dx - 22 - totalW;
    left = left.clamp(6.0, math.max(6.0, view.width - totalW));
    var top = cursor.dy + 22;
    if (top + totalH > view.height) top = cursor.dy - 22 - totalH;
    top = top.clamp(6.0, math.max(6.0, view.height - totalH));

    final width = math.max(1, imageSize.width.toInt());
    final height = math.max(1, imageSize.height.toInt());
    final px = imagePixel.dx.round().clamp(0, width - 1);
    final py = imagePixel.dy.round().clamp(0, height - 1);
    final sample = pixels == null
        ? null
        : samplePixel(pixels!, width, height, px, py);
    final coordinate =
        'X ${screenOriginX + px}  Y ${screenOriginY + py}';
    final colorText = sample == null
        ? '放大镜 ${zoom.round()}×'
        : 'RGB ${sample.r}, ${sample.g}, ${sample.b}   '
            '${hexColor(sample.r, sample.g, sample.b)}';
    final sizeText = selectionSize == null
        ? '拖动框选区域'
        : '选区 ${selectionSize!.width.round()} × '
            '${selectionSize!.height.round()}';

    return Positioned(
      left: left,
      top: top,
      child: IgnorePointer(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: boxSize,
              height: boxSize,
              decoration: BoxDecoration(
                boxShadow: [
                  BoxShadow(
                      color: c.shadow,
                      blurRadius: 10,
                      offset: const Offset(0, 4))
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(3),
                child: CustomPaint(
                  painter: PixelLoupePainter(
                    image: image,
                    source: source,
                    destination: destination,
                    cellX: cellX,
                    cellY: cellY,
                    backdrop: c.loupeBackdrop,
                    border: c.accent,
                  ),
                  size: const Size(boxSize, boxSize),
                ),
              ),
            ),
            const SizedBox(height: 6),
            Container(
              width: infoWidth,
              height: infoHeight,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              decoration: BoxDecoration(
                color: c.surface,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: c.border),
                boxShadow: [
                  BoxShadow(
                      color: c.shadow,
                      blurRadius: 10,
                      offset: const Offset(0, 4))
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  _infoLine(coordinate, c.text),
                  _infoLine(colorText, c.textMuted),
                  _infoLine(sizeText, c.textFaint),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _infoLine(String text, Color color) => Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
            color: color,
            fontSize: 10.5,
            fontWeight: FontWeight.w600,
            fontFeatures: const [FontFeature.tabularFigures()]),
      );
}

class PixelLoupePainter extends CustomPainter {
  final ui.Image image;
  final Rect source;
  final Rect destination;
  final double cellX;
  final double cellY;
  /// Theme colours forwarded by PixelLoupe (a CustomPainter has no context).
  final Color backdrop;
  final Color border;

  const PixelLoupePainter({
    required this.image,
    required this.source,
    required this.destination,
    required this.cellX,
    required this.cellY,
    required this.backdrop,
    required this.border,
  });

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = backdrop);
    if (!source.isEmpty && !destination.isEmpty) {
      canvas.drawImageRect(
        image,
        source,
        destination,
        // Nearest-neighbour keeps individual screen pixels crisp. Bilinear
        // filtering would defeat the whole point of a pixel loupe.
        Paint()..filterQuality = FilterQuality.none,
      );
    }

    final grid = Paint()
      ..color = const Color(0x33000000)
      ..strokeWidth = 0.7
      ..style = PaintingStyle.stroke;
    if (cellX >= 7) {
      for (var i = 0; i <= source.width.ceil(); i++) {
        final x = destination.left + i * cellX;
        if (x > size.width) break;
        canvas.drawLine(Offset(x, 0), Offset(x, size.height), grid);
      }
    }
    if (cellY >= 7) {
      for (var i = 0; i <= source.height.ceil(); i++) {
        final y = destination.top + i * cellY;
        if (y > size.height) break;
        canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
      }
    }

    final centre = Offset(size.width / 2, size.height / 2);
    // One captured pixel under the cursor.
    canvas.drawRect(
      Rect.fromCenter(center: centre, width: cellX, height: cellY),
      Paint()
        ..color = const Color(0xFFFF3B30)
        ..strokeWidth = 1.4
        ..style = PaintingStyle.stroke,
    );
    // Crosshair: dark outline + bright line so it stays visible on any colour.
    for (final paint in <Paint>[
      Paint()
        ..color = const Color(0x99000000)
        ..strokeWidth = 2.4,
      Paint()
        ..color = const Color(0xE6FFFFFF)
        ..strokeWidth = 1.0,
    ]) {
      canvas.drawLine(
          Offset(centre.dx, 0), Offset(centre.dx, size.height), paint);
      canvas.drawLine(
          Offset(0, centre.dy), Offset(size.width, centre.dy), paint);
    }

    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..color = border
        ..strokeWidth = 2
        ..style = PaintingStyle.stroke,
    );
  }

  @override
  bool shouldRepaint(covariant PixelLoupePainter old) => true;
}
