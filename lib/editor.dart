import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'annotations.dart';
import 'app_theme.dart';
import 'mosaic.dart';
import 'shot_actions.dart';

/// Ink colours offered to the user. These are painted INTO the screenshot, so
/// they are intentionally theme-independent (white and near-black must remain
/// available on both light and dark UI themes).
const List<Color> _palette = [
  Color(0xFFFF3B30),
  Color(0xFF2563EB),
  Color(0xFF22C55E),
  Color(0xFFFFC107),
  Colors.white,
  Color(0xFF111827),
];

/// Short labels used by the text-colour popup menu.
const List<String> _paletteNames = ['红色', '蓝色', '绿色', '黄色', '白色', '黑色'];

/// Fixed chrome size of the inline annotation toolbar. Exposed so the layout
/// regression test does not have to duplicate the magic numbers.
const Size annotationToolbarSize = Size(730, 92);

/// Where the inline annotation toolbar lands: directly below the captured
/// area with its RIGHT edge aligned to the area's right edge. If the area
/// reaches the bottom of the screen, fall back above it (same rule as the
/// selection toolbar), then clamp inside the virtual desktop.
Offset annotationToolbarOrigin(Rect area, Size view) {
  const margin = 8.0;
  const gap = 12.0;

  final maxLeft = view.width - annotationToolbarSize.width > margin
      ? view.width - annotationToolbarSize.width
      : margin;
  final left = (area.right - annotationToolbarSize.width)
      .clamp(margin, maxLeft)
      .toDouble();

  final maxTop = view.height - annotationToolbarSize.height > margin
      ? view.height - annotationToolbarSize.height
      : margin;
  var top = area.bottom + gap;
  if (top + annotationToolbarSize.height > view.height) {
    top = area.top - annotationToolbarSize.height - gap;
  }
  top = top.clamp(margin, maxTop).toDouble();
  return Offset(left, top);
}

/// Annotation editor drawn **inside the frozen capture overlay**, exactly on
/// top of the rectangle the user selected.
///
/// There is deliberately no page switch and no second OS window: the dimmed
/// desktop, the selection border and the original screenshot stay where they
/// are, and only the selected area becomes an editable canvas. Annotation
/// shortcuts are owned by [SelectionScreen] and forwarded here through an
/// [InlineEditorState] key. The annotation text input is the ONE exception:
/// it owns its own focus node while open, otherwise it never receives
/// Backspace / Delete / Ctrl+Z (see [_startText]).
class InlineEditor extends StatefulWidget {
  final ui.Image base;
  /// Logical rectangle of the selection, relative to the overlay.
  final Rect area;
  /// Physical screen coordinates used when pinning the annotated result.
  final Offset pinPosition;
  /// Logical size of the whole overlay (for toolbar placement).
  final Size view;
  final bool copyClosesWindow;

  final VoidCallback onClose;
  /// Return to the selection toolbar without dismissing the overlay.
  final VoidCallback onExit;
  final VoidCallback onPinnedDone;
  final VoidCallback onCopyDone;
  /// Burns the annotations into the crop so the selection toolbar's own
  /// copy / pin / save actions keep using the annotated image.
  final ValueChanged<ui.Image> onFinished;
  /// Gives the keyboard back to the overlay when the text box closes, so the
  /// annotation shortcuts (Del / Ctrl+Z / Ctrl+Y / Esc) keep working.
  final VoidCallback onTextInputClosed;
  final void Function(int id, Uint8List png) onPinned;
  final ValueChanged<String> onToast;

  const InlineEditor({
    super.key,
    required this.base,
    required this.area,
    required this.pinPosition,
    required this.view,
    required this.copyClosesWindow,
    required this.onClose,
    required this.onExit,
    required this.onPinnedDone,
    required this.onCopyDone,
    required this.onFinished,
    required this.onTextInputClosed,
    required this.onPinned,
    required this.onToast,
  });

  @override
  State<InlineEditor> createState() => InlineEditorState();
}

class InlineEditorState extends State<InlineEditor> {
  Tool _tool = Tool.rect;
  Color _color = _palette[0];
  double _stroke = 4;
  double _fontSize = 28;
  String _fontFamily = defaultAnnotationFontFamily;
  bool _bold = true;
  bool _italic = false;
  /// Text ink is independent from the brush colour: picking a text colour
  /// must not silently change the colour of existing pen/rect annotations.
  Color _textColor = _palette[0];
  /// Index into [mosaicBlocks]; 1 == 16px cells.
  int _mosaicLevel = 1;
  MosaicSource? _mosaics;

  List<Annotation> _annos = <Annotation>[];
  final List<List<Annotation>> _undoStack = <List<Annotation>>[];
  final List<List<Annotation>> _redoStack = <List<Annotation>>[];

  Annotation? _draft;
  Annotation? _movingOriginal;
  Offset? _start;
  Offset? _moveStart;
  List<Offset> _penPoints = <Offset>[];
  int? _selectedId;
  bool _busy = false;

  final TextEditingController _textController = TextEditingController();
  /// The overlay's Focus is created BEFORE this widget, so EditableText's
  /// `autofocus` (which calls `FocusScope.autofocus`) is a no-op: the scope
  /// already has a focused child and the field never gets the keyboard.
  /// Claiming it explicitly is what makes Backspace / Delete / Ctrl+Z etc.
  /// reach Flutter's built-in text-editing shortcuts.
  final FocusNode _textFocus = FocusNode(debugLabel: 'annotationTextInput');
  Offset? _textAnchor;

  double get _scale =>
      widget.base.width <= 0 ? 1.0 : widget.area.width / widget.base.width;

  bool get isTextEditing => _textAnchor != null;

  /// Read-only views used by the `M` shortcut and by widget tests.
  Tool get currentTool => _tool;
  int get mosaicLevel => _mosaicLevel;
  MosaicSource? get mosaicSource => _mosaics;
  List<Annotation> get annotations => List<Annotation>.unmodifiable(_annos);
  double get fontSize => _fontSize;
  String get fontFamily => _fontFamily;
  bool get bold => _bold;
  bool get italic => _italic;
  Color get textColor => _textColor;

  Offset _toImage(Offset local) => Offset(local.dx / _scale, local.dy / _scale);

  @override
  void initState() {
    super.initState();
    _prepareMosaics();
  }

  /// Builds one downsampled copy of the crop per mosaic cell size. The bitmaps
  /// are tiny (a 3840x2160 capture becomes at most 480x270) and the whole
  /// chain runs off the engine's image callbacks, so entering the editor only
  /// costs one short synchronous pixel loop over a static frozen frame.
  Future<void> _prepareMosaics() async {
    try {
      final data = await widget.base
          .toByteData(format: ui.ImageByteFormat.rawStraightRgba);
      if (data == null || !mounted) return;
      final src =
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      final images = <ui.Image?>[];
      for (final block in mosaicBlocks) {
        if (!mounted) break;
        final raster = buildMosaicRaster(
            src, widget.base.width, widget.base.height, block);
        images.add(await ShotActions.decodeRgba(
            raster.rgba, raster.width, raster.height));
      }
      if (!mounted) {
        for (final image in images) {
          image?.dispose();
        }
        return;
      }
      setState(() => _mosaics = MosaicSource(images));
    } catch (_) {
      // MosaicAnnotation.draw fails closed (an opaque block) when no source
      // is available, so a failed preparation never exposes raw pixels.
    }
  }

  @override
  void dispose() {
    _textController.dispose();
    _textFocus.dispose();
    _mosaics?.dispose();
    super.dispose();
  }

  void selectTool(Tool tool) {
    if (!mounted) return;
    setState(() => _tool = tool);
  }

  // ---- Keyboard-forwarded commands (called by SelectionScreen) ----

  void undo() {
    if (_undoStack.isEmpty) return;
    setState(() {
      _redoStack.add(List<Annotation>.of(_annos));
      _annos = _undoStack.removeLast();
      _selectedId = null;
    });
  }

  void redo() {
    if (_redoStack.isEmpty) return;
    setState(() {
      _undoStack.add(List<Annotation>.of(_annos));
      _annos = _redoStack.removeLast();
      _selectedId = null;
    });
  }

  void deleteSelected() {
    if (_selectedId == null) return;
    _pushUndo();
    setState(() {
      _annos.removeWhere((a) => a.id == _selectedId);
      _selectedId = null;
    });
  }

  void clearAnnotations() {
    if (_annos.isEmpty) return;
    _pushUndo();
    setState(() {
      _annos = <Annotation>[];
      _selectedId = null;
    });
  }

  void cancelText() {
    if (_textAnchor == null) return;
    setState(() {
      _textAnchor = null;
      _textController.clear();
    });
    widget.onTextInputClosed();
  }

  /// Burns the annotations into the crop and returns to the selection toolbar.
  /// Called by the "完成" button and by Esc in the owning [SelectionScreen].
  Future<void> finish() => _finish();

  void _pushUndo() {
    _undoStack.add(List<Annotation>.of(_annos));
    if (_undoStack.length > 60) _undoStack.removeAt(0);
    _redoStack.clear();
  }

  // ---- Gestures ----

  void _onPanStart(Offset local) {
    final p = _toImage(local);
    _start = p;
    if (_tool == Tool.move) {
      Annotation? hit;
      for (final a in _annos.reversed) {
        if (a.hit(p)) {
          hit = a;
          break;
        }
      }
      if (hit != null) {
        _pushUndo();
        _selectedId = hit.id;
        _movingOriginal = hit;
        _moveStart = p;
      } else {
        _selectedId = null;
      }
      setState(() {});
      return;
    }
    _penPoints = <Offset>[p];
    setState(() {});
  }

  void _onPanUpdate(Offset local) {
    final p = _toImage(local);
    final start = _start;
    if (start == null) return;
    setState(() {
      switch (_tool) {
        case Tool.move:
          if (_movingOriginal != null && _moveStart != null) {
            final moved = _movingOriginal!.shifted(p - _moveStart!);
            final i = _annos.indexWhere((a) => a.id == moved.id);
            if (i >= 0) _annos[i] = moved;
          }
          break;
        case Tool.rect:
          _draft = RectAnnotation(
              0, _color, _stroke, Rect.fromPoints(start, p));
          break;
        case Tool.line:
          _draft = LineAnnotation(0, _color, _stroke, start, p, false);
          break;
        case Tool.arrow:
          _draft = LineAnnotation(0, _color, _stroke, start, p, true);
          break;
        case Tool.pen:
          _penPoints.add(p);
          _draft = PenAnnotation(
              0, _color, _stroke, List<Offset>.of(_penPoints));
          break;
        case Tool.mosaic:
          _draft = _mosaicDraft(start, p);
          break;
        case Tool.text:
          break;
      }
    });
  }

  /// Snaps the dragged box to the current cell grid (outwards, so a little
  /// more of the sensitive area is always covered) and clamps it to the crop.
  MosaicAnnotation _mosaicDraft(Offset from, Offset to) {
    final block = mosaicBlocks[_mosaicLevel];
    final grid = snapRectToGrid(from.dx, from.dy, to.dx, to.dy, block);
    final w = widget.base.width.toDouble();
    final h = widget.base.height.toDouble();
    return MosaicAnnotation(
      0,
      Colors.transparent,
      1,
      Rect.fromLTRB(
        grid.left.clamp(0.0, w),
        grid.top.clamp(0.0, h),
        grid.right.clamp(0.0, w),
        grid.bottom.clamp(0.0, h),
      ),
      _mosaicLevel,
    );
  }

  void _onPanEnd() {
    if (_tool == Tool.move) {
      _movingOriginal = null;
      _moveStart = null;
      setState(() {});
      return;
    }
    final draft = _draft;
    if (draft != null) {
      var valid = true;
      Annotation? rebuilt;
      if (draft is RectAnnotation) {
        valid = draft.rect.width > 3 && draft.rect.height > 3;
        rebuilt = RectAnnotation(
            nextAnnotationId(), draft.color, draft.stroke, draft.rect);
      } else if (draft is LineAnnotation) {
        valid = (draft.to - draft.from).distance > 4;
        rebuilt = LineAnnotation(nextAnnotationId(), draft.color, draft.stroke,
            draft.from, draft.to, draft.arrow);
      } else if (draft is PenAnnotation) {
        valid = draft.points.length > 1;
        rebuilt = PenAnnotation(
            nextAnnotationId(), draft.color, draft.stroke, draft.points);
      } else if (draft is MosaicAnnotation) {
        valid = draft.rect.width >= draft.block &&
            draft.rect.height >= draft.block;
        rebuilt = MosaicAnnotation(nextAnnotationId(), draft.color,
            draft.stroke, draft.rect, draft.level);
      }
      if (valid && rebuilt != null) {
        _pushUndo();
        _annos.add(rebuilt);
      }
    }
    _draft = null;
    _start = null;
    _penPoints = <Offset>[];
    setState(() {});
  }

  void _startText(Offset local) {
    _textAnchor = _toImage(local);
    _textController.clear();
    setState(() {});
    // The field is only mounted by the rebuild above, so wait for the next
    // frame before asking for focus. Without this the capture overlay keeps
    // the keyboard and swallows Backspace as "delete selected annotation".
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && isTextEditing) _textFocus.requestFocus();
    });
  }

  void _commitText() {
    final anchor = _textAnchor;
    if (anchor == null) return;
    final text = _textController.text.trim();
    if (text.isNotEmpty) {
      _pushUndo();
      _annos.add(TextAnnotation(
        nextAnnotationId(),
        _textColor,
        1,
        anchor,
        text,
        _fontSize,
        fontFamily: _fontFamily,
        fontWeight: _bold ? FontWeight.w700 : FontWeight.w400,
        fontStyle: _italic ? FontStyle.italic : FontStyle.normal,
      ));
    }
    _textAnchor = null;
    _textController.clear();
    setState(() {});
    widget.onTextInputClosed();
  }

  // ---- Export actions ----

  Future<ui.Image> _finalImage() =>
      ShotActions.composite(widget.base, _annos, mosaics: _mosaics);

  Future<void> _run(Future<void> Function(ui.Image image) action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action(await _finalImage());
    } catch (e) {
      widget.onToast('操作失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _copy() => _run((image) async {
        final ok = await ShotActions.copy(image);
        if (!ok) {
          widget.onToast('复制失败');
          return;
        }
        if (widget.copyClosesWindow) {
          widget.onCopyDone();
        } else {
          widget.onToast('标注后的图片已复制到剪切板');
        }
      });

  void _pin() => _run((image) async {
        final result = await ShotActions.pin(image,
            widget.pinPosition.dx.round(), widget.pinPosition.dy.round());
        widget.onPinned(result.id, result.png);
        if (result.id >= 0) {
          widget.onPinnedDone();
        } else {
          widget.onToast('置顶失败');
        }
      });

  void _save() => _run((image) async {
        final path = await ShotActions.save(image);
        if (path == null) return; // user cancelled the Save As dialog
        widget.onToast('已保存：$path');
      });

  Future<void> _finish() async {
    if (_busy || isTextEditing) return;
    setState(() => _busy = true);
    try {
      widget.onFinished(await _finalImage());
    } catch (e) {
      widget.onToast('完成标注失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ---- UI ----

  @override
  Widget build(BuildContext context) {
    // Resolve the chrome once per frame and pass it down: the annotation
    // toolbar, badge and text field all follow the effective UI theme.
    final c = OverlayColors.of(context);
    return Stack(
      children: [
        Positioned.fromRect(rect: widget.area, child: _buildCanvas(c)),
        _buildBadge(c),
        if (_textAnchor != null) _buildTextInput(c),
        _buildToolbar(c),
        if (_busy)
          Positioned.fromRect(
            rect: widget.area,
            child: const IgnorePointer(
              child: ColoredBox(color: Color(0x33000000)),
            ),
          ),
      ],
    );
  }

  Widget _buildCanvas(OverlayColors c) {
    return Stack(
      children: [
        Positioned.fill(
          child: RawImage(
            image: widget.base,
            fit: BoxFit.fill,
            filterQuality: FilterQuality.none,
          ),
        ),
        Positioned.fill(
          child: CustomPaint(
            painter: AnnotationPainter(
              annotations: _annos,
              draft: _draft,
              selectedId: _selectedId,
              scale: _scale,
              mosaics: _mosaics,
              accent: c.accent,
            ),
          ),
        ),
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanStart: (d) => _onPanStart(d.localPosition),
            onPanUpdate: (d) => _onPanUpdate(d.localPosition),
            onPanEnd: (_) => _onPanEnd(),
            onTapDown: _tool == Tool.text
                ? (d) => _startText(d.localPosition)
                : (d) {
                    final p = _toImage(d.localPosition);
                    Annotation? hit;
                    for (final a in _annos.reversed) {
                      if (a.hit(p)) {
                        hit = a;
                        break;
                      }
                    }
                    setState(() => _selectedId = hit?.id);
                  },
          ),
        ),
      ],
    );
  }

  Widget _buildBadge(OverlayColors c) {
    final top = widget.area.top > 32
        ? widget.area.top - 28
        : widget.area.top + 6;
    return Positioned(
      left: widget.area.left
          .clamp(4.0, (widget.view.width - 220).clamp(4.0, widget.view.width)),
      top: top.clamp(4.0, widget.view.height - 26),
      child: IgnorePointer(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
          decoration: BoxDecoration(
            color: c.labelBackground,
            borderRadius: BorderRadius.circular(4),
          ),
          child: Text(
            '标注中 · 拖动绘制 · 完成即复制 · Esc 返回选区',
            style: TextStyle(
                color: c.onAccent, fontSize: 11, fontWeight: FontWeight.w600),
          ),
        ),
      ),
    );
  }

  Widget _buildTextInput(OverlayColors c) {
    final anchor = _textAnchor!;
    final left = (widget.area.left + anchor.dx * _scale - 4)
        .clamp(6.0, (widget.view.width - 254).clamp(6.0, widget.view.width));
    final top = (widget.area.top + anchor.dy * _scale - 4)
        .clamp(6.0, (widget.view.height - 96).clamp(6.0, widget.view.height));
    return Positioned(
      left: left,
      top: top,
      child: Material(
        color: Colors.transparent,
        child: Container(
          width: 248,
          height: 90,
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 4),
          decoration: BoxDecoration(
            color: c.surfaceStrong,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: c.accent, width: 1.5),
            boxShadow: [
              BoxShadow(color: c.shadow, blurRadius: 12)
            ],
          ),
          child: Column(
            children: [
              SizedBox(
                height: 38,
                child: TextField(
                  controller: _textController,
                  // Focus is claimed explicitly in _startText; EditableText's
                  // autofocus is a no-op while the overlay already owns one.
                  focusNode: _textFocus,
                  maxLines: 1,
                  cursorColor: c.accent,
                  // Live preview of the settings that will be burned into
                  // the screenshot. Cap the on-screen size so a 64px stroke
                  // does not blow up the 90px input bubble.
                  style: TextStyle(
                    color: _textColor,
                    fontSize: _fontSize.clamp(11.0, 22.0),
                    fontFamily: _fontFamily,
                    fontWeight: _bold ? FontWeight.w700 : FontWeight.w400,
                    fontStyle: _italic ? FontStyle.italic : FontStyle.normal,
                  ),
                  decoration: InputDecoration(
                    hintText: '输入文字后回车',
                    hintStyle:
                        TextStyle(color: c.textFaint, fontSize: 11),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                    filled: true,
                    fillColor: c.fieldFill,
                    border:
                        OutlineInputBorder(borderSide: BorderSide(color: c.border)),
                    enabledBorder:
                        OutlineInputBorder(borderSide: BorderSide(color: c.border)),
                    focusedBorder: OutlineInputBorder(
                        borderSide: BorderSide(color: c.accent, width: 1.5)),
                    isDense: true,
                  ),
                  onSubmitted: (_) => _commitText(),
                ),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: cancelText,
                    style: TextButton.styleFrom(
                        minimumSize: const Size(48, 28),
                        padding: EdgeInsets.zero),
                    child: Text('取消',
                        style: TextStyle(color: c.textMuted, fontSize: 11)),
                  ),
                  const SizedBox(width: 4),
                  FilledButton(
                    onPressed: _commitText,
                    style: FilledButton.styleFrom(
                        backgroundColor: c.accent,
                        foregroundColor: c.onAccent,
                        minimumSize: const Size(52, 28),
                        padding: EdgeInsets.zero),
                    child: const Text('确定',
                        style: TextStyle(fontSize: 11)),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildToolbar(OverlayColors c) {
    // Seven tool buttons need a little more room than the original 690px.
    // The bar sits below the selection, flush with its RIGHT edge.
    final origin = annotationToolbarOrigin(widget.area, widget.view);

    return Positioned(
      left: origin.dx,
      top: origin.dy,
      child: Material(
        color: Colors.transparent,
        child: Container(
          width: annotationToolbarSize.width,
          height: annotationToolbarSize.height,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: c.border),
            boxShadow: [
              BoxShadow(
                  color: c.shadow,
                  blurRadius: 18,
                  offset: const Offset(0, 6))
            ],
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              SizedBox(
                height: 40,
                child: Row(
                  children: [
                    _toolButton(Tool.move, Icons.open_with, '选择', c),
                    _toolButton(Tool.rect, Icons.crop_square, '线框', c),
                    _toolButton(Tool.line, Icons.remove, '直线', c),
                    _toolButton(Tool.arrow, Icons.arrow_forward, '箭头', c),
                    _toolButton(Tool.pen, Icons.draw, '画笔', c),
                    _toolButton(Tool.text, Icons.text_fields, '文字', c),
                    _toolButton(Tool.mosaic, Icons.grid_on, '马赛克', c),
                    const SizedBox(width: 8),
                    VerticalDivider(color: c.borderSubtle, width: 1),
                    const SizedBox(width: 8),
                    // Text gets its own typography controls in the same slot
                    // the ink palette / stroke slider occupy for drawing.
                    if (_tool == Tool.text) _textStyleControls(c),
                    if (_tool != Tool.text) ...[
                      // `ink` is a drawing colour, `c` is the UI chrome palette.
                      ..._palette.map((ink) => Padding(
                            padding: const EdgeInsets.only(right: 5),
                            child: GestureDetector(
                              onTap: () => setState(() => _color = ink),
                              child: Container(
                                width: 20,
                                height: 20,
                                decoration: BoxDecoration(
                                  color: ink,
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: _color == ink ? c.accent : c.border,
                                    width: _color == ink ? 2.5 : 1,
                                  ),
                                ),
                              ),
                            ),
                          )),
                      const SizedBox(width: 4),
                      _sizeControl(c),
                    ],
                    _iconButton(Icons.undo, '撤销 (Ctrl+Z)', undo, c),
                    _iconButton(Icons.redo, '重做 (Ctrl+Y)', redo, c),
                    _iconButton(Icons.delete_outline, '删除选中 (Del)',
                        deleteSelected, c),
                    _iconButton(
                        Icons.layers_clear, '清空标注', clearAnnotations, c),
                  ],
                ),
              ),
              SizedBox(
                height: 36,
                child: Row(
                  children: [
                    Text(
                      _tool == Tool.mosaic
                          ? '马赛克 · 块 ${mosaicBlocks[_mosaicLevel]}px · '
                              '拖动打码 · M 切换 · 完成即复制 · Esc 返回选区'
                          : _tool == Tool.text
                              ? '文字 · 字体 / 字号 / 粗斜体 / 颜色 · '
                                  '点击画面输入 · 完成即复制 · Esc 返回选区'
                              : '就地标注 · 完成即复制 · Esc 返回选区 · Del 删除选中',
                      style: TextStyle(color: c.textFaint, fontSize: 10.5),
                    ),
                    const Spacer(),
                    _action(Icons.push_pin_outlined, '置顶', _pin, c),
                    _action(Icons.save_outlined, '保存', _save, c),
                    // "Done" is the single primary copy action. The old
                    // separate Copy button was removed; Esc still finishes
                    // back to the selection toolbar via [finish].
                    _action(Icons.check, '完成', _copy, c, filled: true),
                    _action(Icons.arrow_back, '返回', widget.onExit, c),
                    _action(Icons.close, '关闭', widget.onClose, c),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Compact typography strip shown while the text tool is active. It reuses
  /// the palette/slider slot so the 730x92 chrome - and therefore the toolbar
  /// placement rules - stay exactly the same as for the drawing tools.
  Widget _textStyleControls(OverlayColors c) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _fontFamilyControl(c),
          const SizedBox(width: 4),
          _fontSizeControl(c),
          const SizedBox(width: 2),
          _styleToggle(Icons.format_bold, '粗体', _bold, c,
              () => setState(() => _bold = !_bold)),
          const SizedBox(width: 2),
          _styleToggle(Icons.format_italic, '斜体', _italic, c,
              () => setState(() => _italic = !_italic)),
          const SizedBox(width: 2),
          _fontColorControl(c),
        ],
      );

  Widget _fontFamilyControl(OverlayColors c) => SizedBox(
        width: 76,
        height: 32,
        child: DropdownButton<String>(
          value: _fontFamily,
          isDense: true,
          iconSize: 13,
          underline: const SizedBox(),
          dropdownColor: c.surfaceStrong,
          style: TextStyle(color: c.text, fontSize: 10.5),
          items: annotationFontFamilies
              .map((font) => DropdownMenuItem<String>(
                    value: font.key,
                    child: Text(font.value,
                        style: TextStyle(color: c.text, fontSize: 10.5)),
                  ))
              .toList(),
          onChanged: (v) {
            if (v != null) setState(() => _fontFamily = v);
          },
        ),
      );

  Widget _fontSizeControl(OverlayColors c) => SizedBox(
        width: 58,
        height: 32,
        child: DropdownButton<double>(
          value: _fontSize,
          isDense: true,
          iconSize: 13,
          underline: const SizedBox(),
          dropdownColor: c.surfaceStrong,
          style: TextStyle(color: c.text, fontSize: 10.5),
          items: annotationFontSizes
              .map((size) => DropdownMenuItem<double>(
                    value: size,
                    child: Text('${size.toInt()} px',
                        style: TextStyle(color: c.text, fontSize: 10.5)),
                  ))
              .toList(),
          onChanged: (v) {
            if (v != null) setState(() => _fontSize = v);
          },
        ),
      );

  Widget _styleToggle(IconData icon, String tooltip, bool active,
          OverlayColors c, VoidCallback onTap) =>
      SizedBox(
        width: 26,
        height: 30,
        child: IconButton(
          padding: EdgeInsets.zero,
          tooltip: tooltip,
          onPressed: onTap,
          icon: Icon(icon, size: 16, color: active ? c.accent : c.textMuted),
        ),
      );

  Widget _fontColorControl(OverlayColors c) => PopupMenuButton<Color>(
        tooltip: '文字颜色',
        color: c.surfaceStrong,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(minWidth: 0),
        icon: Icon(Icons.palette, size: 17, color: _textColor),
        onSelected: (ink) => setState(() => _textColor = ink),
        itemBuilder: (_) => [
          for (var i = 0; i < _palette.length; i++)
            PopupMenuItem<Color>(
              value: _palette[i],
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 14,
                    height: 14,
                    decoration: BoxDecoration(
                      color: _palette[i],
                      shape: BoxShape.circle,
                      border: Border.all(color: c.border),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(_paletteNames[i],
                      style: TextStyle(color: c.text, fontSize: 11)),
                ],
              ),
            ),
        ],
      );

  /// The single slider controls brush thickness for ink tools and cell size
  /// for the mosaic tool. Three discrete levels keep every previously drawn
  /// mosaic valid: each annotation remembers its own level and all three
  /// downsampled bitmaps stay cached for the lifetime of the editor.
  Widget _sizeControl(OverlayColors c) {
    final mosaic = _tool == Tool.mosaic;
    final lastLevel = mosaicBlocks.length - 1;
    return SizedBox(
      width: 86,
      child: Slider(
        value: mosaic ? _mosaicLevel.toDouble() : _stroke,
        min: mosaic ? 0 : 1,
        max: mosaic ? lastLevel.toDouble() : 14,
        divisions: mosaic ? lastLevel : 13,
        label: mosaic
            ? '${mosaicBlocks[_mosaicLevel]} px'
            : '${_stroke.round()}',
        activeColor: c.accent,
        inactiveColor: c.borderSubtle,
        onChanged: (v) => setState(() {
          if (mosaic) {
            _mosaicLevel = v.round().clamp(0, lastLevel);
          } else {
            _stroke = v;
          }
        }),
      ),
    );
  }

  Widget _toolButton(
      Tool tool, IconData icon, String label, OverlayColors c) {
    final active = _tool == tool;
    return Padding(
      padding: const EdgeInsets.only(right: 3),
      child: InkWell(
        onTap: () => setState(() => _tool = tool),
        borderRadius: BorderRadius.circular(7),
        child: Container(
          width: 45,
          height: 38,
          decoration: BoxDecoration(
            color: active ? c.accent : c.chipIdle,
            borderRadius: BorderRadius.circular(7),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon,
                  size: 15,
                  color: active ? c.onAccent : c.textMuted),
              Text(label,
                  style: TextStyle(
                      fontSize: 9,
                      color: active ? c.onAccent : c.textFaint)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _iconButton(
          IconData icon, String tooltip, VoidCallback onTap, OverlayColors c) =>
      SizedBox(
        width: 30,
        height: 34,
        child: IconButton(
          padding: EdgeInsets.zero,
          tooltip: tooltip,
          onPressed: onTap,
          icon: Icon(icon, color: c.textMuted, size: 17),
        ),
      );

  Widget _action(IconData icon, String label, VoidCallback onTap,
          OverlayColors c,
          {bool filled = false}) =>
      Padding(
        padding: const EdgeInsets.only(left: 4),
        child: SizedBox(
          height: 30,
          child: OutlinedButton.icon(
            onPressed: _busy ? null : onTap,
            icon: Icon(icon, size: 13),
            label: Text(label),
            style: OutlinedButton.styleFrom(
              foregroundColor: filled ? c.onAccent : c.textMuted,
              disabledForegroundColor: c.textFaint,
              backgroundColor: filled ? c.accent : c.chipIdle,
              side: BorderSide(color: filled ? c.accent : c.border),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              textStyle: const TextStyle(fontSize: 10.5),
            ),
          ),
        ),
      );
}
