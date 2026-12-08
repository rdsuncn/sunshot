import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'mosaic.dart';

enum Tool { move, rect, line, arrow, pen, text, mosaic }

/// Text annotations remember their own typography so changing the toolbar
/// style never rewrites text that was already placed on the screenshot.
const String defaultAnnotationFontFamily = 'Segoe UI';

/// (family, short label) pairs offered by the annotation text toolbar.
const List<MapEntry<String, String>> annotationFontFamilies = [
  MapEntry('Segoe UI', 'Segoe UI'),
  MapEntry('Microsoft YaHei', 'YaHei'),
  MapEntry('SimHei', 'SimHei'),
  MapEntry('Consolas', 'Consolas'),
  MapEntry('Times New Roman', 'Times'),
  MapEntry('Arial', 'Arial'),
  MapEntry('Verdana', 'Verdana'),
  MapEntry('Georgia', 'Georgia'),
  MapEntry('Courier New', 'Courier'),
  MapEntry('Impact', 'Impact'),
];

const List<double> annotationFontSizes = [
  12,
  16,
  20,
  24,
  28,
  32,
  40,
  48,
  64,
];

/// The three downsampled copies of the frozen crop, one per [mosaicBlocks]
/// level. A [MosaicAnnotation] only stores its rectangle and level index, so
/// every mosaic - including the in-progress draft - is painted with a single
/// `drawImageRect` and stays crisp at any selection size.
class MosaicSource {
  final List<ui.Image?> levels;

  const MosaicSource(this.levels);

  ui.Image? imageAt(int level) =>
      (level >= 0 && level < levels.length) ? levels[level] : null;

  void dispose() {
    for (final image in levels) {
      image?.dispose();
    }
  }
}

int _annotationId = 1;
int nextAnnotationId() => _annotationId++;

/// All annotation coordinates are in crop-local *physical* pixels.
abstract class Annotation {
  final int id;
  final Color color;
  final double stroke;

  const Annotation(this.id, this.color, this.stroke);

  Paint get brush => Paint()
    ..color = color
    ..strokeWidth = stroke
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round
    ..isAntiAlias = true;

  /// [mosaics] is only used by [MosaicAnnotation]; keeping the shared
  /// signature lets `ShotActions.composite` and `AnnotationPainter` stay
  /// agnostic about which annotations need pixel data.
  void draw(Canvas canvas, {MosaicSource? mosaics});

  Rect bounds();

  Annotation shifted(Offset delta);

  bool hit(Offset point) => bounds().inflate(8 + stroke).contains(point);
}

class RectAnnotation extends Annotation {
  final Rect rect;

  const RectAnnotation(super.id, super.color, super.stroke, this.rect);

  @override
  void draw(Canvas canvas, {MosaicSource? mosaics}) =>
      canvas.drawRect(rect, brush);

  @override
  Rect bounds() => rect.inflate(stroke / 2);

  @override
  Annotation shifted(Offset delta) =>
      RectAnnotation(id, color, stroke, rect.shift(delta));
}

class LineAnnotation extends Annotation {
  final Offset from;
  final Offset to;
  final bool arrow;

  const LineAnnotation(
      super.id, super.color, super.stroke, this.from, this.to, this.arrow);

  @override
  void draw(Canvas canvas, {MosaicSource? mosaics}) {
    canvas.drawLine(from, to, brush);
    if (!arrow) return;
    final angle = math.atan2(to.dy - from.dy, to.dx - from.dx);
    const length = 16.0;
    const spread = 0.52;
    final p1 = Offset(
      to.dx - math.cos(angle - spread) * length,
      to.dy - math.sin(angle - spread) * length,
    );
    final p2 = Offset(
      to.dx - math.cos(angle + spread) * length,
      to.dy - math.sin(angle + spread) * length,
    );
    canvas.drawLine(to, p1, brush);
    canvas.drawLine(to, p2, brush);
  }

  @override
  Rect bounds() => Rect.fromPoints(from, to).inflate(stroke + 16);

  @override
  Annotation shifted(Offset delta) =>
      LineAnnotation(id, color, stroke, from + delta, to + delta, arrow);
}

class PenAnnotation extends Annotation {
  final List<Offset> points;

  const PenAnnotation(super.id, super.color, super.stroke, this.points);

  @override
  void draw(Canvas canvas, {MosaicSource? mosaics}) {
    if (points.isEmpty) return;
    final path = Path()..moveTo(points.first.dx, points.first.dy);
    for (var i = 1; i < points.length; i++) {
      path.lineTo(points[i].dx, points[i].dy);
    }
    canvas.drawPath(path, brush);
  }

  @override
  Rect bounds() {
    if (points.isEmpty) return Rect.zero;
    var l = points.first.dx;
    var t = points.first.dy;
    var r = l;
    var b = t;
    for (final p in points) {
      l = math.min(l, p.dx);
      t = math.min(t, p.dy);
      r = math.max(r, p.dx);
      b = math.max(b, p.dy);
    }
    return Rect.fromLTRB(l, t, r, b).inflate(stroke + 8);
  }

  @override
  Annotation shifted(Offset delta) => PenAnnotation(
      id,
      color,
      stroke,
      points.map((p) => p + delta).toList(growable: false));
}

class TextAnnotation extends Annotation {
  final Offset position;
  final String text;
  final double fontSize;
  final String fontFamily;
  final FontWeight fontWeight;
  final FontStyle fontStyle;

  const TextAnnotation(
    super.id,
    super.color,
    super.stroke,
    this.position,
    this.text,
    this.fontSize, {
    this.fontFamily = defaultAnnotationFontFamily,
    this.fontWeight = FontWeight.w700,
    this.fontStyle = FontStyle.normal,
  });

  TextPainter painter() => TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            color: color,
            fontSize: fontSize,
            fontFamily: fontFamily,
            fontWeight: fontWeight,
            fontStyle: fontStyle,
            shadows: const [
              Shadow(color: Colors.black54, blurRadius: 3, offset: Offset(1, 1))
            ],
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();

  @override
  void draw(Canvas canvas, {MosaicSource? mosaics}) =>
      painter().paint(canvas, position);

  @override
  Rect bounds() {
    final tp = painter();
    return Rect.fromLTWH(position.dx, position.dy, tp.width, tp.height);
  }

  @override
  Annotation shifted(Offset delta) => TextAnnotation(
        id,
        color,
        stroke,
        position + delta,
        text,
        fontSize,
        fontFamily: fontFamily,
        fontWeight: fontWeight,
        fontStyle: fontStyle,
      );
}

/// A rectangle of the underlying screenshot replaced by flat block-average
/// colours. The rectangle is snapped to the chosen level's cell grid so that
/// the downsampled source and the destination align exactly.
class MosaicAnnotation extends Annotation {
  final Rect rect;
  final int level;

  const MosaicAnnotation(
      super.id, super.color, super.stroke, this.rect, this.level);

  int get block => mosaicBlocks[level];

  @override
  void draw(Canvas canvas, {MosaicSource? mosaics}) {
    final image = mosaics?.imageAt(level);
    if (image == null || image.width == 0 || image.height == 0) {
      // Source images are built asynchronously. Never leave the sensitive
      // pixels unmasked in the meantime - fail closed with an opaque block.
      canvas.drawRect(
        rect,
        Paint()
          ..color = const Color(0xFF64748B)
          ..isAntiAlias = false,
      );
      return;
    }
    final b = block.toDouble();
    final src = Rect.fromLTRB(
      (rect.left / b).clamp(0.0, image.width.toDouble()),
      (rect.top / b).clamp(0.0, image.height.toDouble()),
      (rect.right / b).clamp(0.0, image.width.toDouble()),
      (rect.bottom / b).clamp(0.0, image.height.toDouble()),
    );
    if (src.width <= 0 || src.height <= 0) return;
    canvas.drawImageRect(
      image,
      src,
      rect,
      Paint()
        ..filterQuality = FilterQuality.none
        ..isAntiAlias = false,
    );
  }

  @override
  Rect bounds() => rect;

  @override
  Annotation shifted(Offset delta) {
    final moved = rect.shift(delta);
    final snapped = snapRectToGrid(
        moved.left, moved.top, moved.right, moved.bottom, block);
    return MosaicAnnotation(
      id,
      color,
      stroke,
      Rect.fromLTRB(
          snapped.left, snapped.top, snapped.right, snapped.bottom),
      level,
    );
  }
}

class AnnotationPainter extends CustomPainter {
  final List<Annotation> annotations;
  final Annotation? draft;
  final int? selectedId;

  /// Logical pixels per image pixel. Annotations are stored in image-space
  /// coordinates, so the canvas is scaled before they are drawn.
  final double scale;

  /// Pre-computed downsampled copies of the crop, needed by mosaics.
  final MosaicSource? mosaics;
  final Color accent;

  const AnnotationPainter({
    required this.annotations,
    this.draft,
    this.selectedId,
    this.scale = 1.0,
    this.mosaics,
    this.accent = const Color(0xFF2563EB),
  });

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    if (scale != 1.0) canvas.scale(scale);
    for (final a in annotations) {
      a.draw(canvas, mosaics: mosaics);
    }
    draft?.draw(canvas, mosaics: mosaics);
    final selected = annotations.where((a) => a.id == selectedId);
    for (final a in selected) {
      canvas.drawRect(
        a.bounds().inflate(4),
        Paint()
          ..color = accent.withValues(alpha: 0.60)
          ..strokeWidth = 1.5
          ..style = PaintingStyle.stroke,
      );
    }
    final d = draft;
    if (d is MosaicAnnotation) {
      canvas.drawRect(
        d.rect,
        Paint()
          ..color = accent
          ..strokeWidth = 1.5
          ..style = PaintingStyle.stroke,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant AnnotationPainter old) => true;
}
