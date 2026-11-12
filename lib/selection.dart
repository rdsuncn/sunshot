import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'models.dart';
import 'shot_actions.dart';

const Color _accent = Color(0xFF2563EB);

class SelectionScreen extends StatefulWidget {
  final ui.Image frozen;
  final ScreenInfo screen;
  final List<WindowEntry> windows;
  final String mode;
  final VoidCallback onClose;
  /// Called after a successful pin: dismiss the launcher without ever
  /// showing the default (decorated) main window again.
  final VoidCallback onPinnedDone;
  /// Called after a successful copy when "close after copy" is enabled. The
  /// overlay dismisses itself and returns straight to the tray.
  final VoidCallback onCopyDone;
  final bool copyClosesWindow;
  final void Function(ui.Image cropped, Rect area) onEdit;
  final void Function(int id, Uint8List png) onPinned;
  /// Reports the overlay's real logical/physical pixel ratio. Exported images
  /// are scaled by this so their size matches the on-screen selection even
  /// when Windows applies DPI scaling (or monitors have mixed DPI).
  final ValueChanged<double> onScaleChanged;
  final ValueChanged<String> onToast;

  const SelectionScreen({
    super.key,
    required this.frozen,
    required this.screen,
    required this.windows,
    required this.mode,
    required this.onClose,
    required this.onPinnedDone,
    required this.onCopyDone,
    required this.copyClosesWindow,
    required this.onEdit,
    required this.onPinned,
    required this.onScaleChanged,
    required this.onToast,
  });

  @override
  State<SelectionScreen> createState() => _SelectionScreenState();
}

class _SelectionScreenState extends State<SelectionScreen> {
  Size _view = const Size(1, 1);
  double _reportedScale = 0;
  Rect? _selection; // physical screen coordinates
  Offset? _dragStart;
  bool _confirmed = false;
  bool _busy = false;
  late bool _windowMode;
  WindowEntry? _hovered;
  ui.Image? _cropped;

  @override
  void initState() {
    super.initState();
    _windowMode = widget.mode == 'window';
    if (widget.mode == 'full') {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() {
          _selection = widget.screen.rect;
          _confirmed = true;
        });
      });
    }
  }

  double get _sx => _view.width / widget.screen.w;
  double get _sy => _view.height / widget.screen.h;

  Offset _physical(Offset local) => Offset(
        widget.screen.x + local.dx / _sx,
        widget.screen.y + local.dy / _sy,
      );

  Rect _logical(Rect physical) => Rect.fromLTRB(
        (physical.left - widget.screen.x) * _sx,
        (physical.top - widget.screen.y) * _sy,
        (physical.right - widget.screen.x) * _sx,
        (physical.bottom - widget.screen.y) * _sy,
      );

  void _clearCrop() => _cropped = null;

  void _onPanStart(Offset local) {
    if (_windowMode) return;
    final p = _physical(local);
    setState(() {
      _dragStart = p;
      _selection = Rect.fromPoints(p, p);
      _confirmed = false;
      _clearCrop();
    });
  }

  void _onPanUpdate(Offset local) {
    if (_windowMode || _dragStart == null) return;
    setState(() => _selection = Rect.fromPoints(_dragStart!, _physical(local)));
  }

  void _onPanEnd() {
    if (_windowMode) return;
    final s = _selection;
    if (s == null || s.width < 6 || s.height < 6) {
      setState(() {
        _selection = null;
        _confirmed = false;
      });
      return;
    }
    setState(() => _confirmed = true);
  }

  void _onTap(Offset local) {
    if (!_windowMode) return;
    if (_hovered != null) {
      setState(() {
        _selection = _hovered!.rect;
        _confirmed = true;
        _clearCrop();
      });
    }
  }

  void _onHover(Offset local) {
    if (!_windowMode || _confirmed) return;
    final p = _physical(local);
    WindowEntry? found;
    for (final w in widget.windows) {
      if (w.rect.contains(p)) {
        found = w;
        break;
      }
    }
    if (found?.hwnd != _hovered?.hwnd) {
      setState(() {
        _hovered = found;
        if (found != null) {
          _selection = found.rect;
          _clearCrop();
        }
      });
    }
  }

  void _reset() {
    setState(() {
      _selection = null;
      _hovered = null;
      _confirmed = false;
      _dragStart = null;
      _clearCrop();
    });
  }

  Future<ui.Image> _finalImage() async {
    if (_selection == null) throw StateError('no selection');
    _cropped ??= await ShotActions.crop(widget.frozen, _selection!);
    return _cropped!;
  }

  Future<void> _run(Future<void> Function(ui.Image image) action) async {
    if (_busy || _selection == null) return;
    setState(() => _busy = true);
    try {
      final image = await _finalImage();
      await action(image);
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
          // The overlay is gone a moment later; app.dart shows a tray balloon
          // instead of an invisible in-window toast.
          widget.onCopyDone();
        } else {
          widget.onToast('已复制图片到剪切板');
        }
      });

  void _pin() => _run((image) async {
        final result = await ShotActions.pin(
          image,
          _selection!.left.round(),
          _selection!.top.round(),
        );
        widget.onPinned(result.id, result.png);
        if (result.id >= 0) {
          // Only the pinned image should remain on the desktop; the
          // launcher goes straight back to the tray.
          widget.onPinnedDone();
        } else {
          widget.onToast('置顶失败');
        }
      });

  void _save() => _run((image) async {
        final path = await ShotActions.save(image);
        widget.onToast('已保存：$path');
      });

  void _edit() => _run((image) async {
        widget.onEdit(image, _selection!);
      });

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
          if (event.logicalKey == LogicalKeyboardKey.enter && _confirmed) {
            _copy();
            return KeyEventResult.handled;
          }
        }
        return KeyEventResult.ignored;
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: LayoutBuilder(
          builder: (context, constraints) {
            _view = Size(constraints.maxWidth, constraints.maxHeight);
            // The overlay is laid out in logical pixels while `screen.w` is
            // physical. This ratio is the authoritative DPI factor; report it
            // once per change so exported images are sized as selected.
            final scale = (_view.width / widget.screen.w).clamp(0.05, 1.0);
            if ((scale - _reportedScale).abs() > 0.0005) {
              _reportedScale = scale;
              final value = scale.toDouble();
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) widget.onScaleChanged(value);
              });
            }
            final selectionLogical =
                _selection == null ? null : _logical(_selection!);
            final hoveredLogical =
                _hovered == null ? null : _logical(_hovered!.rect);
            return Stack(
              children: [
                Positioned.fill(
                  child: MouseRegion(
                    onHover: (e) => _onHover(e.localPosition),
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onPanStart: (d) => _onPanStart(d.localPosition),
                      onPanUpdate: (d) => _onPanUpdate(d.localPosition),
                      onPanEnd: (_) => _onPanEnd(),
                      onTapDown: (d) => _onTap(d.localPosition),
                      onSecondaryTapDown: (_) => widget.onClose(),
                      child: CustomPaint(
                        painter: SelectionPainter(
                          frozen: widget.frozen,
                          selection: selectionLogical,
                          hovered: hoveredLogical,
                          hoveredTitle: _hovered?.title,
                          confirmed: _confirmed,
                          // Show the size the exported image will actually
                          // have (logical pixels), not the raw capture size.
                          displaySize: _selection == null
                              ? null
                              : Size(_selection!.width * _sx,
                                  _selection!.height * _sy),
                        ),
                        child: const SizedBox.expand(),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: 16,
                  top: 16,
                  child: _buildModeSwitch(),
                ),
                if (_confirmed && selectionLogical != null)
                  _buildToolbar(selectionLogical),
                if (_busy)
                  const Positioned.fill(
                    child: ColoredBox(
                      color: Color(0x33000000),
                      child: Center(child: CircularProgressIndicator()),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildModeSwitch() {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xE61B2230),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.white24),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _ModeChip(
            label: '自由框选',
            icon: Icons.crop_free,
            active: !_windowMode,
            onTap: () => setState(() {
              _windowMode = false;
              _reset();
            }),
          ),
          const SizedBox(width: 6),
          _ModeChip(
            label: '窗口选取',
            icon: Icons.window_outlined,
            active: _windowMode,
            onTap: () => setState(() {
              _windowMode = true;
              _reset();
            }),
          ),
          const SizedBox(width: 12),
          Text(
            widget.copyClosesWindow
                ? 'Esc 取消 · 拖动选择区域 · Enter 复制并关闭'
                : 'Esc 取消 · 拖动选择区域 · Enter 复制',
            style: const TextStyle(color: Colors.white60, fontSize: 12),
          ),
        ],
      ),
    );
  }

  Widget _buildToolbar(Rect sel) {
    const toolbarWidth = 474.0;
    const toolbarHeight = 58.0;
    final maxLeft = _view.width - toolbarWidth > 8.0
        ? _view.width - toolbarWidth
        : 8.0;
    final maxTop = _view.height - toolbarHeight > 8.0
        ? _view.height - toolbarHeight
        : 8.0;
    var left = sel.left;
    var top = sel.bottom + 12;
    if (top + toolbarHeight > _view.height) {
      top = (sel.top - toolbarHeight - 12).clamp(8.0, maxTop).toDouble();
    }
    left = left.clamp(8.0, maxLeft).toDouble();
    top = top.clamp(8.0, maxTop).toDouble();

    return Positioned(
      left: left,
      top: top,
      child: Material(
        color: Colors.transparent,
        child: Container(
          width: toolbarWidth,
          height: toolbarHeight,
          decoration: BoxDecoration(
            color: const Color(0xF21B2230),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.white24),
            boxShadow: const [
              BoxShadow(color: Colors.black54, blurRadius: 18, offset: Offset(0, 6))
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _ActionButton(icon: Icons.copy, label: '复制', onTap: _copy),
              _ActionButton(icon: Icons.push_pin_outlined, label: '置顶', onTap: _pin),
              _ActionButton(icon: Icons.brush, label: '标注', onTap: _edit),
              _ActionButton(icon: Icons.save_outlined, label: '保存', onTap: _save),
              _ActionButton(icon: Icons.refresh, label: '重选', onTap: _reset),
              _ActionButton(icon: Icons.close, label: '关闭', onTap: widget.onClose),
            ],
          ),
        ),
      ),
    );
  }
}

class _ModeChip extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool active;
  final VoidCallback onTap;

  const _ModeChip({
    required this.label,
    required this.icon,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(7),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: active ? _accent : Colors.white10,
          borderRadius: BorderRadius.circular(7),
        ),
        child: Row(
          children: [
            Icon(icon, size: 15, color: active ? Colors.white : Colors.white70),
            const SizedBox(width: 6),
            Text(label,
                style: TextStyle(
                    color: active ? Colors.white : Colors.white70,
                    fontSize: 12,
                    fontWeight: FontWeight.w600)),
          ],
        ),
      ),
    );
  }
}

class _ActionButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _ActionButton({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: SizedBox(
        width: 76,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 19, color: Colors.white),
            const SizedBox(height: 3),
            Text(label,
                style: const TextStyle(color: Colors.white70, fontSize: 11)),
          ],
        ),
      ),
    );
  }
}

class SelectionPainter extends CustomPainter {
  final ui.Image frozen;
  final Rect? selection;
  final Rect? hovered;
  final String? hoveredTitle;
  final bool confirmed;
  final Size? displaySize;

  const SelectionPainter({
    required this.frozen,
    this.selection,
    this.hovered,
    this.hoveredTitle,
    this.confirmed = false,
    this.displaySize,
  });

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawImageRect(
      frozen,
      Rect.fromLTWH(0, 0, frozen.width.toDouble(), frozen.height.toDouble()),
      Offset.zero & size,
      Paint()..filterQuality = FilterQuality.none,
    );

    final full = Offset.zero & size;
    final dim = Paint()..color = const Color(0x88000000);
    final sel = selection;

    if (sel == null || sel.isEmpty) {
      canvas.drawRect(full, dim);
    } else {
      final clipped = sel.intersect(full);
      canvas.drawRect(Rect.fromLTRB(0, 0, size.width, clipped.top), dim);
      canvas.drawRect(
          Rect.fromLTRB(0, clipped.bottom, size.width, size.height), dim);
      canvas.drawRect(
          Rect.fromLTRB(0, clipped.top, clipped.left, clipped.bottom), dim);
      canvas.drawRect(
          Rect.fromLTRB(clipped.right, clipped.top, size.width, clipped.bottom),
          dim);
    }

    if (hovered != null && !confirmed) {
      final h = hovered!.intersect(full);
      canvas.drawRect(h, Paint()..color = const Color(0x222563EB));
      canvas.drawRect(
        h,
        Paint()
          ..color = _accent
          ..strokeWidth = 3
          ..style = PaintingStyle.stroke,
      );
      if (hoveredTitle != null && hoveredTitle!.isNotEmpty) {
        _label(canvas, hoveredTitle!, h.left + 6, h.top + 6,
            const Color(0xDD2563EB), Colors.white, 13);
      }
    }

    if (sel != null && !sel.isEmpty) {
      final c = sel.intersect(full);
      canvas.drawRect(
        c,
        Paint()
          ..color = _accent
          ..strokeWidth = 2
          ..style = PaintingStyle.stroke,
      );
      if (confirmed) {
        for (final corner in [
          c.topLeft,
          c.topRight,
          c.bottomLeft,
          c.bottomRight
        ]) {
          canvas.drawRect(
            Rect.fromCenter(center: corner, width: 8, height: 8),
            Paint()..color = Colors.white,
          );
          canvas.drawRect(
            Rect.fromCenter(center: corner, width: 8, height: 8),
            Paint()
              ..color = _accent
              ..strokeWidth = 1.5
              ..style = PaintingStyle.stroke,
          );
        }
      }
      if (displaySize != null) {
        final text =
            '${displaySize!.width.round()} × ${displaySize!.height.round()}';
        final y = c.top > 34 ? c.top - 28 : c.bottom + 8;
        _label(canvas, text, c.left, y, const Color(0xE62563EB), Colors.white, 12);
      }
    }
  }

  void _label(Canvas canvas, String text, double x, double y, Color background,
      Color foreground, double fontSize) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
            color: foreground, fontSize: fontSize, fontWeight: FontWeight.w600),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: 420);
    final box = Rect.fromLTWH(x, y, tp.width + 12, tp.height + 8);
    canvas.drawRRect(
      RRect.fromRectAndRadius(box, const Radius.circular(4)),
      Paint()..color = background,
    );
    tp.paint(canvas, Offset(x + 6, y + 4));
  }

  @override
  bool shouldRepaint(covariant SelectionPainter old) => true;
}
