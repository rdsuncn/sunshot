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

Widget _harness(ui.Image image, String mode) => MaterialApp(
      home: SelectionScreen(
        frozen: image,
        screen: const ScreenInfo(0, 0, 1400, 900),
        windows: const <WindowEntry>[],
        mode: mode,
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

Positioned _toolbarPosition(WidgetTester tester) => tester.widget<Positioned>(
      find.ancestor(
        of: find.byIcon(Icons.close),
        matching: find.byType(Positioned),
      ).first,
    );

void main() {
  test('selectionToolbarOrigin sits below and right-aligns to the area', () {
    const view = Size(1400, 900);

    final normal = selectionToolbarOrigin(
        const Rect.fromLTWH(300, 100, 600, 250), view);
    expect(normal.dx, 426.0,
        reason: 'toolbar right edge must line up with the area right edge');
    expect(normal.dx + selectionToolbarSize.width, 900.0);
    expect(normal.dy, 362.0,
        reason: 'toolbar belongs 12px below the captured area');

    final bottom = selectionToolbarOrigin(
        const Rect.fromLTWH(300, 600, 600, 290), view);
    expect(bottom.dx, 426.0, reason: 'right alignment survives the flip');
    expect(bottom.dy, 530.0,
        reason: 'near the screen bottom the toolbar flips above the area');

    final full =
        selectionToolbarOrigin(const Rect.fromLTWH(0, 0, 1400, 900), view);
    expect(full.dx, 926.0);
    expect(full.dy, 8.0);
  });

  testWidgets('SelectionScreen toolbar renders below the area on the right',
      (WidgetTester tester) async {
    _ignoreAhemOverflow();
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final base = await _solidImage(1400, 900);
    await tester.pumpWidget(_harness(base, 'region'));
    await tester.pumpAndSettle();

    // Drag a 600x250 logical rectangle: (300,100) -> (900,350).
    await tester.dragFrom(const Offset(300, 100), const Offset(600, 250));
    await tester.pumpAndSettle();

    final toolbar = _toolbarPosition(tester);
    expect(toolbar.left, 426.0);
    expect(toolbar.top, 362.0);
    expect(toolbar.left! + selectionToolbarSize.width, 900.0);
    expect(toolbar.top!, greaterThan(350.0));

    while (tester.takeException() != null) {
      // Drain residual Ahem-font overflow warnings.
    }
  });

  testWidgets('wide full-screen capture leaves the mode switch at top-left',
      (WidgetTester tester) async {
    _ignoreAhemOverflow();
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final base = await _solidImage(1400, 900);
    await tester.pumpWidget(_harness(base, 'full'));
    await tester.pumpAndSettle();

    final toolbar = _toolbarPosition(tester);
    expect(toolbar.left, 926.0);
    expect(toolbar.top, 8.0);

    final modeSwitch = tester.widget<Positioned>(
      find.ancestor(
        of: find.byIcon(Icons.crop_free),
        matching: find.byType(Positioned),
      ).first,
    );
    expect(modeSwitch.top, 16.0,
        reason: 'a right-aligned toolbar must not push the hint bar down');

    while (tester.takeException() != null) {
      // Drain residual Ahem-font overflow warnings.
    }
  });
}
