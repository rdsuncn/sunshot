import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:sunshot/annotations.dart';
import 'package:sunshot/editor.dart';
import 'package:sunshot/mosaic.dart';
import 'package:sunshot/models.dart';
import 'package:sunshot/selection.dart';
import 'package:sunshot/shot_actions.dart';

/// A 64x64 bitmap of alternating black/white columns. Mosaicking part of it
/// must replace those high-frequency stripes with flat mid-grey cells while
/// leaving the untouched half striped.
Future<ui.Image> _stripedImage(int w, int h) {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  for (var x = 0; x < w; x++) {
    canvas.drawRect(
      ui.Rect.fromLTWH(x.toDouble(), 0, 1, h.toDouble()),
      ui.Paint()
        ..color = x.isEven
            ? const ui.Color(0xFF000000)
            : const ui.Color(0xFFFFFFFF),
    );
  }
  return recorder.endRecording().toImage(w, h);
}

Future<ui.Image> _solidImage(int w, int h) {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
    ui.Paint()..color = const ui.Color(0xFF336699),
  );
  return recorder.endRecording().toImage(w, h);
}

/// The Ahem test font is much wider than Segoe UI and makes the fixed-width
/// annotation toolbar emit harmless RenderFlex overflow warnings.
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

Widget _harness(ui.Image image) => MaterialApp(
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
        onToast: (String message) {},
      ),
    );

void _ignoreOverflow(WidgetTester tester) {
  final previous = FlutterError.onError;
  FlutterError.onError = (FlutterErrorDetails details) {
    if (details.exceptionAsString().contains('A RenderFlex overflowed')) return;
    previous?.call(details);
  };
  addTearDown(() => FlutterError.onError = previous);
}

void main() {
  testWidgets('mosaic tool draws a grid-snapped annotation with undo/redo',
      (WidgetTester tester) async {
    _ignoreOverflow(tester);
    final image = await _solidImage(800, 600);
    await tester.pumpWidget(_harness(image));
    await _pump(tester);

    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await _pump(tester);
    expect(find.byType(InlineEditor), findsOneWidget);
    expect(find.byIcon(Icons.grid_on), findsOneWidget,
        reason: 'the mosaic tool must be in the annotation toolbar');

    final state = tester.state<InlineEditorState>(find.byType(InlineEditor));
    await tester.tap(find.byIcon(Icons.grid_on));
    await _pump(tester);
    expect(state.currentTool, Tool.mosaic);
    expect(state.mosaicLevel, 1, reason: '16px is the default cell size');
    expect(mosaicBlocks[state.mosaicLevel], 16);

    await tester.dragFrom(const Offset(210, 205), const Offset(120, 90));
    await _pump(tester);
    expect(state.annotations.length, 1);
    final mosaic = state.annotations.single;
    expect(mosaic, isA<MosaicAnnotation>());
    final rect = (mosaic as MosaicAnnotation).rect;
    expect(rect.width % 16, 0, reason: 'width snaps to whole cells');
    expect(rect.height % 16, 0, reason: 'height snaps to whole cells');
    expect(rect.left % 16, 0, reason: 'left edge snaps to the grid');
    expect(rect.top % 16, 0, reason: 'top edge snaps to the grid');
    expect(rect.left, greaterThanOrEqualTo(0));
    expect(rect.top, greaterThanOrEqualTo(0));
    expect(rect.right, lessThanOrEqualTo(800));
    expect(rect.bottom, lessThanOrEqualTo(600));
    expect(rect.width, greaterThanOrEqualTo(16));
    expect(rect.height, greaterThanOrEqualTo(16));
    expect(mosaic.level, 1);
    expect(mosaic.hit(rect.center), isTrue);

    state.undo();
    await _pump(tester);
    expect(state.annotations, isEmpty);
    state.redo();
    await _pump(tester);
    expect(state.annotations.length, 1);
    expect(state.annotations.single, isA<MosaicAnnotation>());

    // Moving a mosaic keeps it on the cell grid and preserves its level.
    final moved = mosaic.shifted(const Offset(7, 9));
    expect(moved, isA<MosaicAnnotation>());
    final m = moved as MosaicAnnotation;
    expect(m.level, 1);
    expect(m.rect.left % 16, 0);
    expect(m.rect.top % 16, 0);
  });

  testWidgets('M switches to mosaic but is ignored while typing text',
      (WidgetTester tester) async {
    _ignoreOverflow(tester);
    final image = await _solidImage(800, 600);
    await tester.pumpWidget(_harness(image));
    await _pump(tester);

    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await _pump(tester);
    final state = tester.state<InlineEditorState>(find.byType(InlineEditor));
    expect(state.currentTool, Tool.rect);

    await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
    await _pump(tester);
    expect(state.currentTool, Tool.mosaic,
        reason: 'single-key shortcut selects the mosaic tool');

    await tester.tap(find.byIcon(Icons.text_fields));
    await _pump(tester);
    await tester.tapAt(const Offset(400, 300));
    await _pump(tester);
    expect(find.byType(TextField), findsOneWidget);
    // flutter_test's sendKeyEvent does not synthesise WM_CHAR, so a letter
    // does not insert text here. What matters is that the overlay returns
    // `ignored` instead of consuming M as a tool switch.
    await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
    await _pump(tester);
    expect(state.currentTool, Tool.text,
        reason: 'M must not switch tools while the text box owns the keyboard');
    expect(state.isTextEditing, isTrue);
    expect(find.byType(TextField), findsOneWidget);
    expect(FocusManager.instance.primaryFocus?.debugLabel,
        'annotationTextInput');
  });

  testWidgets('all three cell sizes decode into an addressable MosaicSource',
      (WidgetTester tester) async {
    // InlineEditor.prepareMosaics() is started from initState inside
    // flutter_test's fake-async zone, whose continuations cannot be resumed by
    // runAsync(). Build the exact same three-bitmap chain here on the real
    // event loop instead; the composite test below proves the resulting
    // MosaicSource is what MosaicAnnotation.draw actually consumes.
    final images = <ui.Image?>[];
    await tester.runAsync(() async {
      final base = await _stripedImage(64, 64);
      final data = await base.toByteData(
          format: ui.ImageByteFormat.rawStraightRgba);
      final src =
          data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      for (final block in mosaicBlocks) {
        final raster = buildMosaicRaster(src, 64, 64, block);
        images.add(await ShotActions.decodeRgba(
            raster.rgba, raster.width, raster.height));
      }
    });

    final source = MosaicSource(images);
    expect(source.levels.length, mosaicBlocks.length);
    for (var i = 0; i < mosaicBlocks.length; i++) {
      final bitmap = source.imageAt(i);
      expect(bitmap, isNotNull, reason: 'level $i bitmap exists');
      expect(bitmap!.width, (64 / mosaicBlocks[i]).ceil());
      expect(bitmap.height, (64 / mosaicBlocks[i]).ceil());
    }
    expect(source.imageAt(-1), isNull);
    expect(source.imageAt(mosaicBlocks.length), isNull);
    source.dispose();
  });

  testWidgets('composite bakes real mosaic pixels into the exported image',
      (WidgetTester tester) async {
    // Pixel decoding needs the real engine event loop, not fake async.
    Uint8List? result;
    await tester.runAsync(() async {
      final base = await _stripedImage(64, 64);
      final data = await base.toByteData(
          format: ui.ImageByteFormat.rawStraightRgba);
      final src =
          data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      final raster = buildMosaicRaster(src, 64, 64, 16);
      final small = await ShotActions.decodeRgba(
          raster.rgba, raster.width, raster.height);
      final mosaics = MosaicSource([null, small, null]);
      try {
        final annotation = MosaicAnnotation(
            1, Colors.transparent, 1, const ui.Rect.fromLTWH(0, 0, 32, 32), 1);
        final composed = await ShotActions.composite(
            base, <Annotation>[annotation],
            mosaics: mosaics);
        final out = await composed.toByteData(
            format: ui.ImageByteFormat.rawStraightRgba);
        result = Uint8List.fromList(
            out!.buffer.asUint8List(out.offsetInBytes, out.lengthInBytes));
      } finally {
        mosaics.dispose();
      }
    });
    expect(result, isNotNull, reason: 'composite must produce readable pixels');
    final rgba = result!;
    List<int> pixel(int x, int y) {
      final o = (y * 64 + x) * 4;
      return [rgba[o], rgba[o + 1], rgba[o + 2], rgba[o + 3]];
    }

    // Inside the masked half: fine stripes are gone (adjacent pixels equal)
    // and the flat colour is the average grey, NOT the original black/white.
    final a = pixel(0, 0);
    final b = pixel(1, 0);
    expect(b[0], a[0], reason: 'masked stripes must collapse to flat cells');
    expect(a[0], inInclusiveRange(120, 135),
        reason: 'cell colour is the block average (~127), got ${a[0]}');
    expect(pixel(16, 16)[0], a[0],
        reason: 'the second cell is flat too');
    expect(a[3], 255, reason: 'mosaic stays fully opaque');

    // Outside the masked half the original detail is untouched (even x is
    // black, odd x is white in the source bitmap).
    expect(pixel(33, 0)[0], 255);
    expect(pixel(34, 0)[0], 0);
    expect(pixel(40, 40)[0], 0);
    expect(pixel(41, 40)[0], 255);
  });
}
