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

Widget _editor(
  ui.Image base,
  List<ui.Image> finished,
  List<String> toasts,
) =>
    MaterialApp(
      home: SizedBox(
        width: 1400,
        height: 900,
        child: InlineEditor(
          base: base,
          area: const Rect.fromLTWH(300, 100, 600, 250),
          pinPosition: const Offset(500, 300),
          view: const Size(1400, 900),
          copyClosesWindow: false,
          onClose: () {},
          onExit: () {},
          onPinnedDone: () {},
          onCopyDone: () {},
          onFinished: finished.add,
          onTextInputClosed: () {},
          onPinned: (int id, Uint8List png) {},
          onToast: toasts.add,
        ),
      ),
    );

void _drainOverflow(WidgetTester tester) {
  Object? error;
  while ((error = tester.takeException()) != null) {
    final text = error.toString();
    if (!text.contains('overflowed') &&
        !text.contains('RenderFlex') &&
        !text.contains('Multiple exceptions')) {
      fail('unexpected exception while pumping: $error');
    }
  }
}

void main() {
  testWidgets('annotation Done copies and the separate Copy button is gone',
      (WidgetTester tester) async {
    final previousOnError = FlutterError.onError;
    FlutterError.onError = (FlutterErrorDetails details) {
      if (details.exceptionAsString().contains('A RenderFlex overflowed')) {
        return;
      }
      previousOnError?.call(details);
    };
    addTearDown(() => FlutterError.onError = previousOnError);

    final base = await _solidImage(600, 250);
    final finished = <ui.Image>[];
    final toasts = <String>[];
    await tester.pumpWidget(_editor(base, finished, toasts));
    await tester.pumpAndSettle();
    _drainOverflow(tester);

    expect(find.byIcon(Icons.copy), findsNothing,
        reason: 'the annotation toolbar must not keep a second Copy button');
    final done = find.byIcon(Icons.check);
    expect(done, findsOneWidget);

    await tester.tap(done);
    await tester.pumpAndSettle();
    // Clipboard export crosses several async image-encoding gaps; let the
    // real event loop flush them before asserting on the toast.
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump();
    _drainOverflow(tester);

    expect(finished, isEmpty,
        reason: 'Done must take the copy path, not just return to selection');
    expect(toasts, isNotEmpty,
        reason: 'widget tests have no native DLL, so the copy path reports '
            'a failure toast; the old finish path would stay silent');
    expect(toasts.first, contains('操作失败'));

    // The keyboard-driven finish path (Esc in SelectionScreen) is unchanged.
    final state = tester.state<InlineEditorState>(find.byType(InlineEditor));
    await state.finish();
    await tester.pumpAndSettle();
    _drainOverflow(tester);
    expect(finished, hasLength(1));
  });
}
