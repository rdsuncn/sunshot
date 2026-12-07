import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:sunshot/models.dart';
import 'package:sunshot/selection.dart';

Future<ui.Image> _solidImage(int w, int h) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
    ui.Paint()..color = const ui.Color(0xFF336699),
  );
  return recorder.endRecording().toImage(w, h);
}

void _ignoreAhemOverflow() {
  final previousOnError = FlutterError.onError;
  FlutterError.onError = (FlutterErrorDetails details) {
    if (details.exceptionAsString().contains('A RenderFlex overflowed')) {
      return;
    }
    previousOnError?.call(details);
  };
  addTearDown(() => FlutterError.onError = previousOnError);
}

Widget _harness(ui.Image image) => MaterialApp(
      home: SelectionScreen(
        frozen: image,
        screen: const ScreenInfo(0, 0, 1400, 900),
        windows: const <WindowEntry>[],
        mode: 'region',
        onClose: () {},
        onPinnedDone: () {},
        onCopyDone: () {},
        copyClosesWindow: false,
        autoCopyToClipboard: false,
        showMagnifier: false,
        pixels: null,
        onPinned: (int id, Uint8List png) {},
        onScaleChanged: (_) {},
        onToast: (_) {},
      ),
    );

Rect _painterSelection(WidgetTester tester) {
  final paint = tester.widget<CustomPaint>(find.byWidgetPredicate(
    (w) => w is CustomPaint && w.painter is SelectionPainter,
  ));
  return (paint.painter as SelectionPainter).selection!;
}

void main() {
  test('moveSelectionRect keeps size and clamps to the desktop', () {
    const bounds = Rect.fromLTWH(0, 0, 1400, 900);
    const rect = Rect.fromLTWH(300, 100, 600, 250);

    expect(moveSelectionRect(rect, const Offset(150, 80), bounds),
        const Rect.fromLTWH(450, 180, 600, 250));
    expect(moveSelectionRect(rect, const Offset(-999, -999), bounds),
        const Rect.fromLTWH(0, 0, 600, 250));
    expect(moveSelectionRect(rect, const Offset(999, 999), bounds),
        const Rect.fromLTWH(800, 650, 600, 250));
  });

  testWidgets('drag inside a confirmed selection moves the whole box',
      (WidgetTester tester) async {
    _ignoreAhemOverflow();
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final base = await _solidImage(1400, 900);
    await tester.pumpWidget(_harness(base));
    await tester.pumpAndSettle();

    // Draw roughly (300,100) -> (900,350). Flutter's pan recogniser consumes
    // a few pixels of touch slop, so only the end corner is exact here.
    await tester.dragFrom(const Offset(300, 100), const Offset(600, 250));
    await tester.pumpAndSettle();
    final first = _painterSelection(tester);
    expect(first.right, 900.0);
    expect(first.bottom, 350.0);

    // Drag from inside the box: the rectangle moves, size must not change.
    await tester.dragFrom(const Offset(450, 200), const Offset(150, 80));
    await tester.pumpAndSettle();
    final moved = _painterSelection(tester);
    // Flutter's pan recogniser eats a few pixels of touch slop at each drag,
    // so assert the invariants rather than a hard-coded pixel delta.
    expect(moved.left, greaterThan(first.left));
    expect(moved.top, greaterThan(first.top));
    expect(moved.right, greaterThan(first.right));
    expect(moved.bottom, greaterThan(first.bottom));
    expect(moved.width, first.width);
    expect(moved.height, first.height);

    // The toolbar follows the moved selection's right edge.
    final toolbar = tester.widget<Positioned>(find.ancestor(
      of: find.byIcon(Icons.close),
      matching: find.byType(Positioned),
    ).first);
    expect(toolbar.left! + selectionToolbarSize.width, moved.right);
    expect(toolbar.top, moved.bottom + 12.0);

    while (tester.takeException() != null) {
      // Drain residual Ahem-font overflow warnings.
    }
  });
}
