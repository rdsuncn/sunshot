import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:sunshot/editor.dart';
import 'package:sunshot/models.dart';
import 'package:sunshot/selection.dart';

/// A tiny solid bitmap standing in for the frozen desktop. Cropping and
/// compositing are pure Dart, so the real SelectionScreen/InlineEditor can be
/// driven without loading sunshot_native.dll.
Future<ui.Image> _solidImage(int w, int h) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
    ui.Paint()..color = const ui.Color(0xFF336699),
  );
  return recorder.endRecording().toImage(w, h);
}

/// flutter_test renders with the Ahem test font, which is much wider than
/// Segoe UI and makes the fixed 690px annotation toolbar emit a harmless
/// RenderFlex overflow warning. Drain those (and only those) so the keyboard
/// assertions stay meaningful.
void _settle(WidgetTester tester) {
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

Future<void> _pump(WidgetTester tester) async {
  await tester.pumpAndSettle();
  _settle(tester);
}

Widget _harness(ui.Image image, ValueChanged<String> toast) => MaterialApp(
      home: SelectionScreen(
        frozen: image,
        screen: const ScreenInfo(0, 0, 800, 600),
        windows: const <WindowEntry>[],
        mode: 'full',
        onClose: () {},
        onPinnedDone: () {},
        onCopyDone: () {},
        copyClosesWindow: false,
        autoCopyToClipboard: false,
        showMagnifier: false,
        pixels: null,
        onPinned: (int id, Uint8List png) {},
        onScaleChanged: (double scale) {},
        onToast: toast,
      ),
    );

void main() {
  testWidgets('Backspace edits annotation text, then focus returns',
      (WidgetTester tester) async {
    // The Ahem test font makes the fixed-width toolbar overflow; that is a
    // rendering warning, not a keyboard failure, so keep it out of the test
    // binding's exception queue.
    final previousOnError = FlutterError.onError;
    FlutterError.onError = (FlutterErrorDetails details) {
      if (details.exceptionAsString().contains('A RenderFlex overflowed')) {
        return;
      }
      previousOnError?.call(details);
    };
    addTearDown(() => FlutterError.onError = previousOnError);

    final image = await _solidImage(800, 600);
    final toasts = <String>[];
    await tester.pumpWidget(_harness(image, toasts.add));
    await _pump(tester);

    // "A" opens the inline annotation editor on a confirmed full selection.
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await _pump(tester);
    expect(find.byType(InlineEditor), findsOneWidget,
        reason: 'A must open the inline annotation editor');

    // Choose the text tool, then click the canvas to open the input box.
    await tester.tap(find.byIcon(Icons.text_fields));
    await _pump(tester);
    await tester.tapAt(const Offset(400, 300));
    await _pump(tester);
    expect(find.byType(TextField), findsOneWidget);

    // Regression: EditableText.autofocus uses FocusScope.autofocus and is a
    // no-op when the overlay Focus is already focused. Without an explicit
    // requestFocus the field never owns the keyboard and Backspace is eaten
    // by the overlay's "delete selected annotation" shortcut.
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.focusNode?.hasFocus, isTrue,
        reason: 'annotation text box must own the keyboard');
    expect(FocusManager.instance.primaryFocus?.debugLabel,
        'annotationTextInput');

    await tester.enterText(find.byType(TextField), 'abc');
    await _pump(tester);
    expect(field.controller!.text, 'abc');

    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await _pump(tester);
    expect(field.controller!.text, 'ab',
        reason: 'Backspace must delete a character, not an annotation');

    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await _pump(tester);
    // Nothing after the caret, so Delete must be a harmless no-op. Crucially
    // the text must still be intact (the overlay must not consume the key).
    expect(field.controller!.text, 'ab');
    expect(toasts, isEmpty);

    // Esc cancels text entry and hands the keyboard back to the overlay.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _pump(tester);
    expect(find.byType(TextField), findsNothing);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'captureOverlay',
        reason: 'overlay shortcuts must keep working after closing the field');

    // A second Esc finishes annotations and returns to the selection toolbar.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _pump(tester);
    expect(find.byType(InlineEditor), findsNothing,
        reason: 'annotation shortcuts still work after focus is returned');
  });
}
