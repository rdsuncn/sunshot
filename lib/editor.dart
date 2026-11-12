import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'annotations.dart';
import 'shot_actions.dart';

const Color _accent = Color(0xFF2563EB);
const List<Color> _palette = [
  Color(0xFFFF3B30),
  Color(0xFF2563EB),
  Color(0xFF22C55E),
  Color(0xFFFFC107),
  Colors.white,
  Color(0xFF111827),
];

class EditorScreen extends StatefulWidget {
  final ui.Image base;
  final Offset pinPosition; // physical screen coordinates
  final VoidCallback onClose;
  /// Called after a successful pin: dismiss the launcher without ever
  /// showing the default (decorated) main window again.
  final VoidCallback onPinnedDone;
  /// Called after a successful copy when "close after copy" is enabled.
  final VoidCallback onCopyDone;
  final bool copyClosesWindow;
  final void Function(int id, Uint8List png) onPinned;
  final ValueChanged<String> onToast;

  const EditorScreen({
    super.key,
    required this.base,
    required this.pinPosition,
    required this.onClose,
    required this.onPinnedDone,
    required this.onCopyDone,
    required this.copyClosesWindow,
    required this.onPinned,
    required this.onToast,
  });

  @override
  State<EditorScreen> createState() => _EditorScreenState();
}

class _EditorScreenState extends State<EditorScreen> {
  Tool _tool = Tool.rect;
  Color _color = _palette[0];
  double _stroke = 4;
  final double _fontSize = 28;
  double _scale = 1;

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

  Offset _toImage(Offset local) => Offset(local.dx / _scale, local.dy / _scale);

  void _pushUndo() {
    _undoStack.add(List<Annotation>.of(_annos));
    if (_undoStack.length > 60) _undoStack.removeAt(0);
    _redoStack.clear();
  }

  void _undo() {
    if (_undoStack.isEmpty) return;
    setState(() {
      _redoStack.add(List<Annotation>.of(_annos));
      _annos = _undoStack.removeLast();
      _selectedId = null;
    });
  }

  void _redo() {
    if (_redoStack.isEmpty) return;
    setState(() {
      _undoStack.add(List<Annotation>.of(_annos));
      _annos = _redoStack.removeLast();
      _selectedId = null;
    });
  }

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
        case Tool.text:
          break;
      }
    });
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
      bool valid = true;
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

  Future<void> _addText(Offset local) async {
    final p = _toImage(local);
    final controller = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      barrierColor: Colors.black54,
      builder: (ctx) => AlertDialog(
        title: const Text('添加文字'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLines: 3,
          decoration: const InputDecoration(
            hintText: '输入要标注的文字',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, controller.text),
              child: const Text('确定')),
        ],
      ),
    );
    controller.dispose();
    if (text == null || text.trim().isEmpty) return;
    _pushUndo();
    setState(() {
      _annos.add(TextAnnotation(
          nextAnnotationId(), _color, 1, p, text.trim(), _fontSize));
    });
  }

  Future<ui.Image> _finalImage() =>
      ShotActions.composite(widget.base, _annos);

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
          // Only the pinned image stays on the desktop.
          widget.onPinnedDone();
        } else {
          widget.onToast('置顶失败');
        }
      });

  void _save() => _run((image) async {
        final path = await ShotActions.save(image);
        widget.onToast('已保存：$path');
      });

  void _clear() {
    if (_annos.isEmpty) return;
    _pushUndo();
    setState(() {
      _annos = <Annotation>[];
      _selectedId = null;
    });
  }

  void _deleteSelected() {
    if (_selectedId == null) return;
    _pushUndo();
    setState(() {
      _annos.removeWhere((a) => a.id == _selectedId);
      _selectedId = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      autofocus: true,
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent) {
          if (event.logicalKey == LogicalKeyboardKey.escape) {
            widget.onClose();
            return KeyEventResult.handled;
          }
          if (event.logicalKey == LogicalKeyboardKey.delete ||
              event.logicalKey == LogicalKeyboardKey.backspace) {
            _deleteSelected();
            return KeyEventResult.handled;
          }
        }
        return KeyEventResult.ignored;
      },
      child: Scaffold(
        backgroundColor: const Color(0xFF141821),
        body: Column(
          children: [
            _buildHeader(),
            Expanded(
              child: LayoutBuilder(builder: (context, constraints) {
                final availW = (constraints.maxWidth - 64).clamp(64.0, 100000.0);
                final availH = (constraints.maxHeight - 32).clamp(64.0, 100000.0);
                _scale = (availW / widget.base.width).clamp(0.02, 4.0).toDouble();
                _scale = _scale
                    .clamp(0.02, (availH / widget.base.height).clamp(0.02, 4.0))
                    .toDouble();
                final dispW = widget.base.width * _scale;
                final dispH = widget.base.height * _scale;
                return Center(
                  child: Stack(
                    children: [
                      Container(
                        width: dispW + 2,
                        height: dispH + 2,
                        decoration: BoxDecoration(
                          border: Border.all(color: Colors.white24),
                          boxShadow: const [
                            BoxShadow(
                                color: Colors.black54,
                                blurRadius: 24,
                                offset: Offset(0, 8))
                          ],
                        ),
                        child: SizedBox(
                          width: dispW,
                          height: dispH,
                          child: Stack(
                            children: [
                              Positioned.fill(
                                child: RawImage(
                                  image: widget.base,
                                  width: dispW,
                                  height: dispH,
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
                                  ),
                                ),
                              ),
                              Positioned.fill(
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onPanStart: (d) =>
                                      _onPanStart(d.localPosition),
                                  onPanUpdate: (d) =>
                                      _onPanUpdate(d.localPosition),
                                  onPanEnd: (_) => _onPanEnd(),
                                  onTapDown: _tool == Tool.text
                                      ? (d) => _addText(d.localPosition)
                                      : (d) {
                                          final p = _toImage(d.localPosition);
                                          Annotation? hit;
                                          for (final a in _annos.reversed) {
                                            if (a.hit(p)) {
                                              hit = a;
                                              break;
                                            }
                                          }
                                          setState(() =>
                                              _selectedId = hit?.id);
                                        },
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              }),
            ),
            _buildToolbar(),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader() {
    return Container(
      height: 52,
      padding: const EdgeInsets.symmetric(horizontal: 18),
      color: const Color(0xFF1B2230),
      child: Row(
        children: [
          const Icon(Icons.brush, color: _accent, size: 20),
          const SizedBox(width: 10),
          const Text('标注编辑',
              style: TextStyle(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.w700)),
          const SizedBox(width: 16),
          Text('${widget.base.width} × ${widget.base.height} px',
              style: const TextStyle(color: Colors.white54, fontSize: 12)),
          const Spacer(),
          const Text('拖动绘制 · 选择工具可移动/删除 · Esc 完成',
              style: TextStyle(color: Colors.white38, fontSize: 12)),
          const SizedBox(width: 16),
          IconButton(
            tooltip: '完成并关闭',
            onPressed: widget.onClose,
            icon: const Icon(Icons.close, color: Colors.white70),
          ),
        ],
      ),
    );
  }

  Widget _buildToolbar() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: const BoxDecoration(
        color: Color(0xFF1B2230),
        border: Border(top: BorderSide(color: Colors.white12)),
      ),
      child: Row(
        children: [
          _toolButton(Tool.move, Icons.open_with, '选择'),
          _toolButton(Tool.rect, Icons.crop_square, '线框'),
          _toolButton(Tool.line, Icons.remove, '直线'),
          _toolButton(Tool.arrow, Icons.arrow_forward, '箭头'),
          _toolButton(Tool.pen, Icons.draw, '画笔'),
          _toolButton(Tool.text, Icons.text_fields, '文字'),
          const SizedBox(width: 12),
          const VerticalDivider(color: Colors.white12, width: 1),
          const SizedBox(width: 12),
          ..._palette.map((c) => Padding(
                padding: const EdgeInsets.only(right: 6),
                child: GestureDetector(
                  onTap: () => setState(() => _color = c),
                  child: Container(
                    width: 24,
                    height: 24,
                    decoration: BoxDecoration(
                      color: c,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: _color == c ? Colors.white : Colors.white24,
                        width: _color == c ? 2.5 : 1,
                      ),
                    ),
                  ),
                ),
              )),
          const SizedBox(width: 8),
          SizedBox(
            width: 96,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('粗细 ${_stroke.round()}',
                    style:
                        const TextStyle(color: Colors.white54, fontSize: 11)),
                Slider(
                  value: _stroke,
                  min: 1,
                  max: 14,
                  divisions: 13,
                  onChanged: (v) => setState(() => _stroke = v),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          IconButton(
              tooltip: '撤销',
              onPressed: _undo,
              icon: const Icon(Icons.undo, color: Colors.white70, size: 20)),
          IconButton(
              tooltip: '重做',
              onPressed: _redo,
              icon: const Icon(Icons.redo, color: Colors.white70, size: 20)),
          IconButton(
              tooltip: '删除选中',
              onPressed: _deleteSelected,
              icon: const Icon(Icons.delete_outline,
                  color: Colors.white70, size: 20)),
          IconButton(
              tooltip: '清空标注',
              onPressed: _clear,
              icon: const Icon(Icons.layers_clear,
                  color: Colors.white70, size: 20)),
          const Spacer(),
          _wideButton(Icons.copy, '复制', _copy),
          const SizedBox(width: 8),
          _wideButton(Icons.push_pin_outlined, '置顶', _pin),
          const SizedBox(width: 8),
          _wideButton(Icons.save_outlined, '保存', _save),
          const SizedBox(width: 8),
          _wideButton(Icons.check, '完成', widget.onClose, filled: true),
        ],
      ),
    );
  }

  Widget _toolButton(Tool tool, IconData icon, String label) {
    final active = _tool == tool;
    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: InkWell(
        onTap: () => setState(() => _tool = tool),
        borderRadius: BorderRadius.circular(8),
        child: Container(
          width: 58,
          height: 46,
          decoration: BoxDecoration(
            color: active ? _accent : Colors.white10,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 18, color: active ? Colors.white : Colors.white70),
              const SizedBox(height: 2),
              Text(label,
                  style: TextStyle(
                      fontSize: 10,
                      color: active ? Colors.white : Colors.white60)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _wideButton(IconData icon, String label, VoidCallback onTap,
      {bool filled = false}) {
    return OutlinedButton.icon(
      onPressed: _busy ? null : onTap,
      icon: Icon(icon, size: 16),
      label: Text(label),
      style: OutlinedButton.styleFrom(
        foregroundColor: filled ? Colors.white : Colors.white70,
        backgroundColor: filled ? _accent : Colors.white10,
        side: BorderSide(color: filled ? _accent : Colors.white24),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        textStyle: const TextStyle(fontSize: 12),
      ),
    );
  }
}
