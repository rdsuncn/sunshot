import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'annotations.dart';
import 'native.dart' as native;
import 'png_dpi.dart';

/// Shared image plumbing: crop, composite annotations, encode, copy, pin, save.
class ShotActions {
  ShotActions._();

  /// Physical -> logical scale for exported *files* (PNG saved to disk and the
  /// PNG kept for a pinned window's "save as PNG" action). Set once per capture
  /// from the screen's DPI factor: 1.0 at 100% DPI, 0.5 at 200%.
  ///
  /// Windows captures in physical pixels while Flutter lays out the selection
  /// overlay in logical pixels. Without this, a 400x300 selection on a 200%
  /// display produces an 800x600 PNG. The clipboard deliberately does NOT use
  /// this scale by default: downsampling there destroys small text, and paste
  /// targets then enlarge the low-resolution bitmap again.
  static double outputScale = 1.0;

  /// Clipboard quality mode. `true` (default) keeps every captured physical
  /// pixel and publishes DPI metadata so the pasted size still matches the
  /// selection; `false` normalises to the logical on-screen size, for apps
  /// that ignore DPI metadata and would otherwise show a 2x larger image.
  static bool clipboardFullResolution = true;

  /// Downscales a captured bitmap to the size the user selected on screen.
  static Future<ui.Image> _outputImage(ui.Image image) async {
    final s = outputScale;
    if (s >= 0.999) return image;
    final w = (image.width * s).round().clamp(1, 16384).toInt();
    final h = (image.height * s).round().clamp(1, 16384).toInt();
    if (w == image.width && h == image.height) return image;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
      Paint()..filterQuality = FilterQuality.high,
    );
    return recorder.endRecording().toImage(w, h);
  }

  static Future<ui.Image> decodeRgba(Uint8List bytes, int width, int height) {
    final completer = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      bytes,
      width,
      height,
      ui.PixelFormat.rgba8888,
      completer.complete,
    );
    return completer.future;
  }

  /// Crops a rectangle (physical px) out of the frozen full-screen image.
  static Future<ui.Image> crop(ui.Image full, Rect area) async {
    final w = area.width.round().clamp(1, 8192);
    final h = area.height.round().clamp(1, 8192);
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawImageRect(
      full,
      Rect.fromLTWH(0, 0, full.width.toDouble(), full.height.toDouble()),
      Rect.fromLTWH(
          -area.left, -area.top, full.width.toDouble(), full.height.toDouble()),
      Paint(),
    );
    return recorder.endRecording().toImage(w, h);
  }

  /// Burns annotations into a copy of the cropped image. [mosaics] supplies
  /// the downsampled bitmaps that mosaic annotations paint from; it is owned
  /// (and disposed) by the inline editor, which stays alive until after the
  /// composited image has been produced.
  static Future<ui.Image> composite(ui.Image base, List<Annotation> annotations,
      {MosaicSource? mosaics}) async {
    if (annotations.isEmpty) return base;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawImage(base, Offset.zero, Paint());
    for (final a in annotations) {
      a.draw(canvas, mosaics: mosaics);
    }
    return recorder.endRecording().toImage(base.width, base.height);
  }

  static Future<Uint8List> rgba(ui.Image image) async {
    final data =
        await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
    return data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  }

  static Future<Uint8List> png(ui.Image image) async {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  }

  /// The clipboard is a data-exchange channel, not an export file: it keeps
  /// the full physical-pixel bitmap so fine text survives the round trip.
  /// `dpiScale` plus a PNG `pHYs` chunk tell paste targets what physical size
  /// those pixels represent. Only the optional "screen size" mode normalises
  /// to logical pixels (for apps that ignore DPI metadata).
  static Future<bool> copy(ui.Image image) async {
    final full = clipboardFullResolution;
    final out = full ? image : await _outputImage(image);
    final dpiScale = full ? 1.0 / outputScale : 1.0;
    final rgbaBytes = await rgba(out);
    final pngBytes = pngWithDpi(await png(out), dpiScale);
    return native.NativeApi.copyImage(
      rgbaBytes,
      pngBytes,
      out.width,
      out.height,
      dpiScale,
    );
  }

  /// Creates a native always-on-top window and returns its id plus PNG bytes.
  /// The floating window keeps the full physical-pixel bitmap so it covers the
  /// selected rectangle 1:1 and stays sharp; only the PNG cached for its
  /// "save as PNG" menu item is normalised to the logical size. Clipboard
  /// copies from the context menu stay full resolution (see
  /// `clipboardFullResolution`).
  static Future<({int id, Uint8List png})> pin(
      ui.Image image, int x, int y) async {
    final bytes = await rgba(image);
    final logical = await _outputImage(image);
    final pngBytes = await png(logical);
    final id = native.NativeApi.pinRgba(
      bytes,
      image.width,
      image.height,
      x,
      y,
      1.0 / outputScale,
    );
    return (id: id, png: pngBytes);
  }

  /// Directory shown when the native Save As dialog opens. Persisted through
  /// [onSaveDirectoryChanged] by the app shell.
  static String? lastSaveDirectory;
  static void Function(String directory)? onSaveDirectoryChanged;

  static String get defaultSaveDirectory {
    final root = Platform.environment['USERPROFILE'] ?? Directory.current.path;
    return '$root${Platform.pathSeparator}Pictures${Platform.pathSeparator}Sunshot';
  }

  static String _stamp() {
    final now = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${now.year}${two(now.month)}${two(now.day)}_'
        '${two(now.hour)}${two(now.minute)}${two(now.second)}';
  }

  static void _rememberSaveDirectory(String path) {
    final dir = File(path).parent.path;
    if (dir.isEmpty || dir == lastSaveDirectory) return;
    lastSaveDirectory = dir;
    onSaveDirectoryChanged?.call(dir);
  }

  static Future<String?> save(ui.Image image) async {
    final out = await _outputImage(image);
    return saveBytes(await png(out));
  }

  /// Writes [bytes] to the path chosen in a Windows Save As dialog.
  /// Returns `null` when the user cancels. When the loaded native DLL is too
  /// old to expose the dialog, falls back to the legacy auto-named export.
  static Future<String?> saveBytes(Uint8List bytes, {String? name}) async {
    final suggested = name ?? 'Sunshot_${_stamp()}.png';
    final String path;
    if (native.NativeApi.saveDialogAvailable) {
      final picked = native.NativeApi.pickSavePath(
        initialDirectory: lastSaveDirectory ?? defaultSaveDirectory,
        defaultName: suggested,
      );
      if (picked == null) return null;
      path = picked;
    } else {
      final dir = Directory(lastSaveDirectory ?? defaultSaveDirectory);
      await dir.create(recursive: true);
      path = '${dir.path}${Platform.pathSeparator}$suggested';
    }
    final file = File(path);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes, flush: true);
    _rememberSaveDirectory(file.path);
    return file.path;
  }
}
