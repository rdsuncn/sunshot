import 'dart:math' as math;

import 'package:flutter/material.dart';

enum Tool { move, rect, line, arrow, pen, text }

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

  void draw(Canvas canvas);

  Rect bounds();

  Annotation shifted(Offset delta);

  bool hit(Offset point) => bounds().inflate(8 + stroke).contains(point);
}

class RectAnnotation extends Annotation {
  final Rect rect;

  const RectAnnotation(super.id, super.color, super.stroke, this.rect);

  @override
  void draw(Canvas canvas) => canvas.drawRect(rect, brush);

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
  void draw(Canvas canvas) {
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
  void draw(Canvas canvas) {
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

  const TextAnnotation(super.id, super.color, super.stroke, this.position,
      this.text, this.fontSize);

  TextPainter painter() => TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            color: color,
            fontSize: fontSize,
            fontWeight: FontWeight.w700,
            shadows: const [
              Shadow(color: Colors.black54, blurRadius: 3, offset: Offset(1, 1))
            ],
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();

  @override
  void draw(Canvas canvas) => painter().paint(canvas, position);

  @override
  Rect bounds() {
    final tp = painter();
    return Rect.fromLTWH(position.dx, position.dy, tp.width, tp.height);
  }

  @override
  Annotation shifted(Offset delta) =>
      TextAnnotation(id, color, stroke, position + delta, text, fontSize);
}

class AnnotationPainter extends CustomPainter {
  final List<Annotation> annotations;
  final Annotation? draft;
  final int? selectedId;

  /// Logical pixels per image pixel. Annotations are stored in image-space
  /// coordinates, so the canvas is scaled before they are drawn.
  final double scale;

  const AnnotationPainter({
    required this.annotations,
    this.draft,
    this.selectedId,
    this.scale = 1.0,
  });

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    if (scale != 1.0) canvas.scale(scale);
    for (final a in annotations) {
      a.draw(canvas);
    }
    draft?.draw(canvas);
    final selected = annotations.where((a) => a.id == selectedId);
    for (final a in selected) {
      canvas.drawRect(
        a.bounds().inflate(4),
        Paint()
          ..color = const Color(0x992563EB)
          ..strokeWidth = 1.5
          ..style = PaintingStyle.stroke,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant AnnotationPainter old) => true;
}
