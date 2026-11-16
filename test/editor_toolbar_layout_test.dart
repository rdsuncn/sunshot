import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:sunshot/editor.dart';

Future<ui.Image> _solidImage(int w, int h) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
    ui.Paint()..color = const ui.Color(0xFF336699),
  );
  return recorder.endRecording().toImage(w, h);
}

Widget _editor(ui.Image base, Rect area) => MaterialApp(
      home: SizedBox(
        width: 1400,
        height: 900,
        child: InlineEditor(
          base: base,
          area: area,
          pinPosition: const Offset(500, 300),
          view: const Size(1400, 900),
          copyClosesWindow: false,
          onClose: () {},
          onExit: () {},
          onPinnedDone: () {},
          onCopyDone: () {},
          onFinished: (_) {},
          onTextInputClosed: () {},
          onPinned: (int id, Uint8List png) {},
          onToast: (_) {},
        ),
      ),
    );

void main() {
  test('annotationToolbarOrigin sits below and right-aligns to the area',
      () {
    const view = Size(1400, 900);

    final normal = annotationToolbarOrigin(
        const Rect.fromLTWH(300, 100, 600, 250), view);
    expect(normal.dx, 170.0,
        reason: 'toolbar right edge must line up with the area right edge');
    expect(normal.dx + annotationToolbarSize.width, 900.0);
    expect(normal.dy, 362.0,
        reason: 'toolbar belongs 12px below the captured area');

    final bottom = annotationToolbarOrigin(
        const Rect.fromLTWH(300, 600, 600, 290), view);
    expect(bottom.dx, 170.0, reason: 'right alignment survives the flip');
    expect(bottom.dy, 496.0,
        reason: 'near the screen bottom the toolbar flips above the area');

    final full =
        annotationToolbarOrigin(const Rect.fromLTWH(0, 0, 1400, 900), view);
    expect(full.dx, 670.0,
        reason: 'a full-screen capture pins the toolbar to the bottom-right '
            'side of the screen');
    expect(full.dy, 8.0);
  });

  testWidgets('InlineEditor renders its toolbar below the area on the right',
      (WidgetTester tester) async {
    // flutter_test uses the much wider Ahem font; the fixed chrome overflows
    // harmlessly while the geometry under test stays exact.
    final previousOnError = FlutterError.onError;
    FlutterError.onError = (FlutterErrorDetails details) {
      if (details.exceptionAsString().contains('A RenderFlex overflowed')) {
        return;
      }
      previousOnError?.call(details);
    };
    addTearDown(() => FlutterError.onError = previousOnError);

    const area = Rect.fromLTWH(300, 100, 600, 250);
    final base = await _solidImage(600, 250);
    await tester.pumpWidget(_editor(base, area));
    await tester.pumpAndSettle();

    final toolbar = find.ancestor(
      of: find.byIcon(Icons.open_with),
      matching: find.byType(Positioned),
    ).first;
    final positioned = tester.widget<Positioned>(toolbar);
    expect(positioned.left, 170.0);
    expect(positioned.top, 362.0);
    expect(positioned.left! + annotationToolbarSize.width, area.right);
    expect(positioned.top!, greaterThan(area.bottom),
        reason: 'the annotation bar must hang below the screenshot area');

    while (tester.takeException() != null) {
      // Drain any residual Ahem-font overflow warnings.
    }
  });
}
