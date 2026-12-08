import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:sunshot/annotations.dart';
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

Widget _editor(ui.Image base) => MaterialApp(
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
          onFinished: (_) {},
          onTextInputClosed: () {},
          onPinned: (int id, Uint8List png) {},
          onToast: (_) {},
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
  testWidgets('text tool typography settings are stored on the annotation',
      (WidgetTester tester) async {
    // flutter_test's Ahem font makes the fixed-width toolbar overflow; that is
    // a rendering warning, not a typography failure.
    final previousOnError = FlutterError.onError;
    FlutterError.onError = (FlutterErrorDetails details) {
      if (details.exceptionAsString().contains('A RenderFlex overflowed')) {
        return;
      }
      previousOnError?.call(details);
    };
    addTearDown(() => FlutterError.onError = previousOnError);

    final base = await _solidImage(600, 250);
    await tester.pumpWidget(_editor(base));
    await tester.pumpAndSettle();
    _drainOverflow(tester);
    final state = tester.state<InlineEditorState>(find.byType(InlineEditor));

    await tester.tap(find.byIcon(Icons.text_fields));
    await tester.pumpAndSettle();
    _drainOverflow(tester);

    // Defaults match the previous hard-coded bold 28px text.
    expect(state.fontFamily, 'Segoe UI');
    expect(state.fontSize, 28.0);
    expect(state.bold, isTrue);
    expect(state.italic, isFalse);
    expect(state.textColor, const Color(0xFFFF3B30));

    // Bold / italic are independent toggles.
    await tester.tap(find.byIcon(Icons.format_bold));
    await tester.pumpAndSettle();
    expect(state.bold, isFalse);
    await tester.tap(find.byIcon(Icons.format_italic));
    await tester.pumpAndSettle();
    expect(state.italic, isTrue);

    // Font family.
    await tester.tap(find.byType(DropdownButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Consolas').last);
    await tester.pumpAndSettle();
    expect(state.fontFamily, 'Consolas');

    // Font size.
    await tester.tap(find.byType(DropdownButton<double>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('40 px').last);
    await tester.pumpAndSettle();
    expect(state.fontSize, 40.0);

    // Text colour is separate from the drawing palette.
    await tester.tap(find.byIcon(Icons.palette));
    await tester.pumpAndSettle();
    await tester.tap(find.text('蓝色').last);
    await tester.pumpAndSettle();
    expect(state.textColor, const Color(0xFF2563EB));

    // Place a text annotation with the chosen style.
    await tester.tapAt(const Offset(450, 180));
    await tester.pumpAndSettle();
    _drainOverflow(tester);
    await tester.enterText(find.byType(TextField), 'Sunshot');
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '确定'));
    await tester.pumpAndSettle();
    _drainOverflow(tester);

    final anno = state.annotations.single as TextAnnotation;
    expect(anno.text, 'Sunshot');
    expect(anno.fontSize, 40.0);
    expect(anno.fontFamily, 'Consolas');
    expect(anno.fontWeight, FontWeight.w400);
    expect(anno.fontStyle, FontStyle.italic);
    expect(anno.color, const Color(0xFF2563EB));

    // The painter actually uses those fields, not just the data model.
    final style = (anno.painter().text as TextSpan).style!;
    expect(style.fontFamily, 'Consolas');
    expect(style.fontSize, 40.0);
    expect(style.fontWeight, FontWeight.w400);
    expect(style.fontStyle, FontStyle.italic);
    expect(style.color, const Color(0xFF2563EB));

    // Moving the annotation preserves its typography.
    final moved = anno.shifted(const Offset(12, 8)) as TextAnnotation;
    expect(moved.fontFamily, 'Consolas');
    expect(moved.fontSize, 40.0);
    expect(moved.fontWeight, FontWeight.w400);
    expect(moved.fontStyle, FontStyle.italic);
    expect(moved.color, const Color(0xFF2563EB));

    // Switching back to a drawing tool restores the ink palette.
    await tester.tap(find.byIcon(Icons.crop_square));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.format_bold), findsNothing);
    expect(find.byIcon(Icons.palette), findsNothing);
  });
}
