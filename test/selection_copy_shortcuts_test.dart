import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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

void _ignoreOverflow() {
  final previous = FlutterError.onError;
  FlutterError.onError = (FlutterErrorDetails details) {
    if (details.exceptionAsString().contains('A RenderFlex overflowed')) return;
    previous?.call(details);
  };
  addTearDown(() => FlutterError.onError = previous);
}

Widget _harness(ui.Image image, List<String> toasts) => MaterialApp(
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
        onToast: toasts.add,
      ),
    );

Future<void> _drawSelection(WidgetTester tester) async {
  await tester.dragFrom(const Offset(300, 100), const Offset(600, 250));
  await tester.pumpAndSettle();
}

Future<void> _doubleTapAt(WidgetTester tester, Offset at) async {
  await tester.tapAt(at);
  await tester.pump(const Duration(milliseconds: 60));
  await tester.tapAt(at);
  // Do not pumpAndSettle here: a successful copy path shows an indeterminate
  // progress indicator, which never settles.
  await tester.pump(const Duration(milliseconds: 100));
}

Future<void> _flushCopy(WidgetTester tester) async {
  await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 120)));
  await tester.pump();
}

void _drain(WidgetTester tester) {
  while (tester.takeException() != null) {
    // Ahem font metrics make the fixed-width hint bar overflow in tests.
  }
}

void main() {
  setUpAll(() => TestWidgetsFlutterBinding.ensureInitialized());

  testWidgets('double click inside a confirmed selection copies',
      (WidgetTester tester) async {
    _ignoreOverflow();
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final toasts = <String>[];
    final base = await _solidImage(1400, 900);
    await tester.pumpWidget(_harness(base, toasts));
    await tester.pumpAndSettle();
    await _drawSelection(tester);

    await _doubleTapAt(tester, const Offset(500, 200));
    await _flushCopy(tester);
    _drain(tester);

    expect(toasts, isNotEmpty,
        reason: 'widget tests have no native DLL, so the copy path reports '
            'a failure toast; a missed gesture would stay silent');
    expect(toasts.first, contains('操作失败'));
  });

  testWidgets('double click outside the selection does not copy',
      (WidgetTester tester) async {
    _ignoreOverflow();
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final toasts = <String>[];
    final base = await _solidImage(1400, 900);
    await tester.pumpWidget(_harness(base, toasts));
    await tester.pumpAndSettle();
    await _drawSelection(tester);

    await _doubleTapAt(tester, const Offset(150, 700));
    await _flushCopy(tester);
    _drain(tester);

    expect(toasts, isEmpty);
  });

  testWidgets('Ctrl+C copies a confirmed selection',
      (WidgetTester tester) async {
    _ignoreOverflow();
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final toasts = <String>[];
    final base = await _solidImage(1400, 900);
    await tester.pumpWidget(_harness(base, toasts));
    await tester.pumpAndSettle();
    await _drawSelection(tester);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.control);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.control);
    await tester.pump(const Duration(milliseconds: 100));
    await _flushCopy(tester);
    _drain(tester);

    expect(toasts, isNotEmpty);
    expect(toasts.first, contains('操作失败'));
  });

  testWidgets('Ctrl+C before a selection is confirmed does nothing',
      (WidgetTester tester) async {
    _ignoreOverflow();
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final toasts = <String>[];
    final base = await _solidImage(1400, 900);
    await tester.pumpWidget(_harness(base, toasts));
    await tester.pumpAndSettle();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.control);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.control);
    await tester.pump(const Duration(milliseconds: 100));
    await _flushCopy(tester);
    _drain(tester);

    expect(toasts, isEmpty);
  });
}
