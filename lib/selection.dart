import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'annotations.dart';
import 'app_theme.dart';
import 'editor.dart';
import 'magnifier.dart';
import 'models.dart';
import 'shot_actions.dart';
import 'ui_policy.dart';

/// Fixed chrome size of the post-capture selection toolbar. Exposed so the
/// layout regression test does not duplicate the magic numbers.
const Size selectionToolbarSize = Size(474, 58);

/// Where the selection toolbar lands: directly below the captured area with
/// its RIGHT edge aligned to the area's right edge. When the area reaches the
/// bottom of the screen the bar flips above it, still right-aligned, and is
/// always clamped inside the virtual desktop.
Offset selectionToolbarOrigin(Rect area, Size view) {
  const margin = 8.0;
  const gap = 12.0;

  final maxLeft = view.width - selectionToolbarSize.width > margin
      ? view.width - selectionToolbarSize.width
      : margin;
  final left = (area.right - selectionToolbarSize.width)
      .clamp(margin, maxLeft)
      .toDouble();

  final maxTop = view.height - selectionToolbarSize.height > margin
      ? view.height - selectionToolbarSize.height
      : margin;
  var top = area.bottom + gap;
  if (top + selectionToolbarSize.height > view.height) {
    top = area.top - selectionToolbarSize.height - gap;
  }
  top = top.clamp(margin, maxTop).toDouble();
  return Offset(left, top);
}

/// Moves a confirmed selection by [delta] without changing its size and
/// without letting it leave [bounds]. Exposed for the layout regression test.
Rect moveSelectionRect(Rect rect, Offset delta, Rect bounds) {
  final maxLeft = bounds.right - rect.width;
  final maxTop = bounds.bottom - rect.height;
  final left = maxLeft >= bounds.left
      ? (rect.left + delta.dx).clamp(bounds.left, maxLeft).toDouble()
      : bounds.left;
  final top = maxTop >= bounds.top
      ? (rect.top + delta.dy).clamp(bounds.top, maxTop).toDouble()
      : bounds.top;
  return Rect.fromLTWH(left, top, rect.width, rect.height);
}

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
  /// Writes the confirmed selection to the clipboard automatically, without
  /// waiting for Enter / the toolbar. The overlay stays open so the other
  /// actions remain available.
  final bool autoCopyToClipboard;
  /// Enables the cursor-following pixel loupe.
  final bool showMagnifier;
  /// Raw straight-RGBA pixels of the frozen screen, used by the loupe's
  /// colour readout. Already owned by app.dart, so this is a zero-copy handoff.
  final Uint8List? pixels;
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
    required this.autoCopyToClipboard,
    required this.showMagnifier,
    required this.pixels,
    required this.onPinned,
    required this.onScaleChanged,
    required this.onToast,
  });

  @override
  State<SelectionScreen> createState() => _SelectionScreenState();
}

class _SelectionScreenState extends State<SelectionScreen> {
  /// Upper bound of the mode-switch/hint bar width in Segoe UI. Only used to
  /// decide whether a top-right toolbar can overlap the top-left mode switch
  /// on a very narrow virtual desktop.
  static const double _modeSwitchWidth = 760.0;

  /// Every floating panel resolves its colours from the effective theme, so a
  /// Windows theme switch (or a manual override) repaints the overlay live.
  OverlayColors get _chrome => OverlayColors.of(context);

  Size _view = const Size(1, 1);
  double _reportedScale = 0;
  Rect? _selection; // physical screen coordinates
  Offset? _dragStart;
  /// Set when a confirmed selection is being dragged to a new position.
  Offset? _moveStart;
  Rect? _moveOrigin;
  /// `onDoubleTap` carries no position, so remember it from `onDoubleTapDown`.
  Offset? _doubleTapLocal;
  bool _hoveringSelection = false;
  bool _confirmed = false;
  bool _busy = false;
  bool _editing = false;
  /// Fingerprint of the selection that has already been auto-copied, so a
  /// rebuild / hover does not trigger repeated clipboard writes.
  String? _autoCopyKey;
  late bool _windowMode;
  WindowEntry? _hovered;
  ui.Image? _cropped;
  /// Image with annotations burned in, used by the selection toolbar once the
  /// inline editor has finished.
  ui.Image? _annotated;

  /// The loupe follows the mouse without rebuilding the full-screen painter.
  final ValueNotifier<Offset?> _cursor = ValueNotifier<Offset?>(null);
  /// Single focus owner for the overlay chrome: SelectionScreen forwards
  /// annotation shortcuts to the inline editor through this key. The only
  /// other focusable widget is the annotation text field, which borrows the
  /// keyboard while open and hands it back through `onTextInputClosed`.
  final GlobalKey<InlineEditorState> _editorKey =
      GlobalKey<InlineEditorState>();
  final FocusNode _overlayFocus = FocusNode(debugLabel: 'captureOverlay');

  @override
  void dispose() {
    _cursor.dispose();
    _overlayFocus.dispose();
    super.dispose();
  }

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
        _maybeAutoCopy();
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

  void _clearCrop() {
    _cropped = null;
    _annotated = null;
  }

  /// One automatic clipboard write per distinct selection. Runs in a post
  /// frame callback so it never calls setState from inside a build/layout.
  void _maybeAutoCopy() {
    if (!widget.autoCopyToClipboard || !_confirmed || _busy || _editing) return;
    final s = _selection;
    if (s == null || s.width < 6 || s.height < 6) return;
    final key = '${s.left.round()},${s.top.round()},'
        '${s.width.round()},${s.height.round()},${_annotated == null ? 0 : 1}';
    if (_autoCopyKey == key) return;
    _autoCopyKey = key;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _confirmed && !_busy && !_editing) {
        _copy(automatic: true);
      }
    });
  }

  void _updateCursor(Offset local) {
    if (_cursor.value != local) _cursor.value = local;
  }

  void _onPanStart(Offset local) {
    if (_windowMode || _editing) return;
    _updateCursor(local);
    final p = _physical(local);
    final current = _selection;
    // A press inside an already confirmed selection moves the whole box
    // instead of starting a brand-new rubber band.
    if (_confirmed && current != null && current.contains(p)) {
      setState(() {
        _moveStart = p;
        _moveOrigin = current;
      });
      return;
    }
    setState(() {
      _moveStart = null;
      _moveOrigin = null;
      _hoveringSelection = false;
      _dragStart = p;
      _selection = Rect.fromPoints(p, p);
      _confirmed = false;
      _clearCrop();
    });
  }

  void _onPanUpdate(Offset local) {
    if (_windowMode || _editing) return;
    _updateCursor(local);
    final p = _physical(local);
    final start = _moveStart;
    final origin = _moveOrigin;
    if (start != null && origin != null) {
      final moved = moveSelectionRect(origin, p - start, widget.screen.rect);
      if (moved != _selection) {
        setState(() {
          _selection = moved;
          // The crop belongs to the old pixels; drop it and any annotations
          // so copy / pin / save always use the newly positioned area.
          _clearCrop();
        });
      }
      return;
    }
    final dragStart = _dragStart;
    if (dragStart == null) return;
    setState(() => _selection = Rect.fromPoints(dragStart, p));
  }

  void _onPanEnd() {
    if (_windowMode) return;
    if (_moveStart != null && _moveOrigin != null) {
      final moved = _selection != _moveOrigin;
      setState(() {
        _moveStart = null;
        _moveOrigin = null;
        // Let auto-copy write the picture under the new position once.
        if (moved) _autoCopyKey = null;
      });
      if (moved) _maybeAutoCopy();
      return;
    }
    final s = _selection;
    if (s == null || s.width < 6 || s.height < 6) {
      setState(() {
        _selection = null;
        _confirmed = false;
        _dragStart = null;
        _hoveringSelection = false;
      });
      return;
    }
    setState(() {
      _confirmed = true;
      _dragStart = null;
    });
    _maybeAutoCopy();
  }

  void _onTap(Offset local) {
    _updateCursor(local);
    if (!_windowMode) return;
    if (_hovered != null) {
      setState(() {
        _selection = _hovered!.rect;
        _confirmed = true;
        _clearCrop();
      });
      _maybeAutoCopy();
    }
  }

  /// Double-clicking a confirmed selection is a second, pointer-driven entry
  /// to the same action as the toolbar's Copy button. Presses that start a
  /// drag are handled by the pan callbacks and never reach this recognizer.
  void _onDoubleTap(Offset local) {
    _updateCursor(local);
    if (_editing || _busy || !_confirmed) return;
    final selection = _selection;
    if (selection == null || !selection.contains(_physical(local))) return;
    _copy();
  }

  void _onHover(Offset local) {
    _updateCursor(local);
    final p = _physical(local);
    final hovering = !_windowMode &&
        !_editing &&
        _confirmed &&
        _selection != null &&
        _selection!.contains(p);
    if (hovering != _hoveringSelection) {
      setState(() => _hoveringSelection = hovering);
    }
    if (!_windowMode || _confirmed) return;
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
      _moveStart = null;
      _moveOrigin = null;
      _hoveringSelection = false;
      _editing = false;
      _autoCopyKey = null;
      _clearCrop();
    });
  }

  Future<ui.Image> _finalImage() async {
    if (_selection == null) throw StateError('no selection');
    if (_annotated != null) return _annotated!;
    _cropped ??= await ShotActions.crop(widget.frozen, _selection!);
    return _cropped!;
  }

  Future<void> _run(Future<void> Function(ui.Image image) action) async {
    if (_busy || _selection == null) return;
    setState(() => _busy = true);
    try {
      await action(await _finalImage());
    } catch (e) {
      widget.onToast('操作失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _copy({bool automatic = false}) => _run((image) async {
        final ok = await ShotActions.copy(image);
        if (!ok) {
          widget.onToast('复制失败');
          return;
        }
        if (automatic) {
          // An automatic copy must NOT dismiss the overlay: the user still
          // needs the toolbar to annotate / pin / save. Only the explicit
          // Enter / "复制" action honours `copyClosesWindow`.
          widget.onToast('已自动复制图片到剪贴板');
        } else if (widget.copyClosesWindow) {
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
        if (path == null) return; // user cancelled the Save As dialog
        widget.onToast('已保存：$path');
      });

  /// "Annotate" no longer opens a page or a window: the cropped image is
  /// handed to [InlineEditor], which is layered directly on the selection
  /// rectangle inside this same frozen overlay.
  void _edit() => _run((image) async {
        setState(() {
          _cropped = image;
          _editing = true;
        });
      });

  void _onFinished(ui.Image image) {
    if (!mounted) return;
    setState(() {
      _annotated = image;
      _cropped = image;
      _editing = false;
      _autoCopyKey = null;
    });
    // When auto-copy is on, push the ANNOTATED result as well, not just the
    // original crop (the key includes the annotation state).
    _maybeAutoCopy();
  }

  bool get _modifiersHeld {
    final keyboard = HardwareKeyboard.instance;
    return keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed ||
        keyboard.isShiftPressed;
  }

  /// Inside a confirmed free selection the pointer advertises that a drag
  /// will move the box; everywhere else it stays a crosshair for drawing.
  MouseCursor get _pointerCursor => _hoveringSelection
      ? SystemMouseCursors.move
      : SystemMouseCursors.basic;

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: _overlayFocus,
      autofocus: true,
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent) {
          final editor = _editorKey.currentState;
          if (_editing) {
            final textEditing = editor?.isTextEditing ?? false;
            if (event.logicalKey == LogicalKeyboardKey.escape) {
              if (textEditing) {
                editor!.cancelText();
              } else {
                // Esc keeps the annotations: finishing burns them into the
                // crop and returns to the selection toolbar.
                editor?.finish();
              }
              return KeyEventResult.handled;
            }
            // While the annotation text box owns the keyboard, let Flutter's
            // own text-editing shortcuts handle Backspace / Delete / arrows /
            // Ctrl+A / Ctrl+Z. Swallowing them here used to make the input
            // box unable to delete characters AND silently delete the
            // selected annotation at the same time.
            if (textEditing) return KeyEventResult.ignored;
            final ctrl = HardwareKeyboard.instance.isControlPressed;
            // Single-key tool switch, same idea as the C/A/P/S/R shortcuts on
            // the selection toolbar. Never active with a modifier held.
            if (!ctrl && event.logicalKey == LogicalKeyboardKey.keyM) {
              editor?.selectTool(Tool.mosaic);
              return KeyEventResult.handled;
            }
            if (event.logicalKey == LogicalKeyboardKey.delete ||
                event.logicalKey == LogicalKeyboardKey.backspace) {
              editor?.deleteSelected();
              return KeyEventResult.handled;
            }
            if (ctrl && event.logicalKey == LogicalKeyboardKey.keyZ) {
              editor?.undo();
              return KeyEventResult.handled;
            }
            if (ctrl && event.logicalKey == LogicalKeyboardKey.keyY) {
              editor?.redo();
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          }
          if (event.logicalKey == LogicalKeyboardKey.escape) {
            widget.onClose();
            return KeyEventResult.handled;
          }
          if (event.logicalKey == LogicalKeyboardKey.enter && _confirmed) {
            _copy();
            return KeyEventResult.handled;
          }
          // Ctrl+C is the familiar clipboard shortcut and must do exactly what
          // the toolbar's Copy button does. Require a confirmed selection and
          // no other modifier, otherwise it could steal text copying inside
          // the inline editor or a system-wide hotkey.
          final keyboard = HardwareKeyboard.instance;
          if (_confirmed &&
              keyboard.isControlPressed &&
              !keyboard.isAltPressed &&
              !keyboard.isMetaPressed &&
              !keyboard.isShiftPressed &&
              event.logicalKey == LogicalKeyboardKey.keyC) {
            _copy();
            return KeyEventResult.handled;
          }
          // Snipaste-style one-key shortcuts for the toolbar. Only active
          // with a confirmed selection and no modifier held, so global
          // hotkeys and annotation text entry are never swallowed.
          if (_confirmed && !_modifiersHeld) {
            final key = event.logicalKey;
            if (key == LogicalKeyboardKey.keyC) {
              _copy();
              return KeyEventResult.handled;
            }
            if (key == LogicalKeyboardKey.keyA) {
              _edit();
              return KeyEventResult.handled;
            }
            if (key == LogicalKeyboardKey.keyP) {
              _pin();
              return KeyEventResult.handled;
            }
            if (key == LogicalKeyboardKey.keyS) {
              _save();
              return KeyEventResult.handled;
            }
            if (key == LogicalKeyboardKey.keyR) {
              _reset();
              return KeyEventResult.handled;
            }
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
            final scale = layoutExportScale(_view.width, widget.screen.w);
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
            final selectionSize = _selection == null
                ? null
                : Size(_selection!.width * _sx, _selection!.height * _sy);
            final toolbarOrigin = selectionLogical == null
                ? null
                : selectionToolbarOrigin(selectionLogical, _view);
            // The mode switch/hint bar hugs the top-left. A right-aligned
            // toolbar no longer collides with it on a normal desktop, so only
            // step the hint bar down on narrow screens where the two would
            // actually overlap.
            final switchTop = (_confirmed &&
                        toolbarOrigin != null &&
                        toolbarOrigin.dy < 74.0 &&
                        toolbarOrigin.dx < 16.0 + _modeSwitchWidth)
                    ? 78.0
                    : 16.0;
            // RenderStack sizes itself from its NON-positioned children. With
            // none, it uses constraints.biggest (the whole virtual screen);
            // a single stray SizedBox.shrink() collapses it to 0x0, which
            // makes every Positioned.fill child a 0x0 canvas and leaves only
            // Scaffold's black background on screen. Keep the Stack expanded
            // explicitly AND keep every child positioned (see the loupe), so
            // adding a widget later cannot silently black out the capture.
            return Stack(
              fit: StackFit.expand,
              children: [
                Positioned.fill(
                  // While annotating, disable the selector callbacks instead
                  // of wrapping the subtree in IgnorePointer: the inline
                  // editor sits above it in the Stack and wins hit testing,
                  // and keeping the MouseRegion alive preserves hover input.
                  child: MouseRegion(
                    cursor: _pointerCursor,
                    onHover: (e) => _onHover(e.localPosition),
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onPanStart: _editing
                          ? null
                          : (d) => _onPanStart(d.localPosition),
                      onPanUpdate: _editing
                          ? null
                          : (d) => _onPanUpdate(d.localPosition),
                      onPanEnd: _editing ? null : (_) => _onPanEnd(),
                      onPanCancel: _editing ? null : _onPanEnd,
                      onTapDown: _editing
                          ? null
                          : (d) => _onTap(d.localPosition),
                      onDoubleTapDown: _editing
                          ? null
                          : (d) => _doubleTapLocal = d.localPosition,
                      onDoubleTap: _editing
                          ? null
                          : () {
                              final local = _doubleTapLocal;
                              _doubleTapLocal = null;
                              if (local != null) _onDoubleTap(local);
                            },
                      onSecondaryTapDown:
                          _editing ? null : (_) => widget.onClose(),
                      child: CustomPaint(
                        painter: SelectionPainter(
                          frozen: widget.frozen,
                          selection: selectionLogical,
                          hovered: hoveredLogical,
                          hoveredTitle: _hovered?.title,
                          confirmed: _confirmed,
                          // Show the size the exported image will actually
                          // have (logical pixels), not the raw capture size.
                          displaySize: selectionSize,
                          // CustomPainter has no BuildContext: forward the
                          // resolved theme colours explicitly.
                          accent: _chrome.accent,
                          onAccent: _chrome.onAccent,
                          labelBackground: _chrome.labelBackground,
                          hoverFill: _chrome.hoverFill,
                        ),
                        child: const SizedBox.expand(),
                      ),
                    ),
                  ),
                ),
                if (!_editing)
                  ValueListenableBuilder<Offset?>(
                    valueListenable: _cursor,
                    builder: (context, cursor, _) {
                      if (!widget.showMagnifier || _busy || cursor == null) {
                        // Stay a positioned child even when hidden: a plain
                        // SizedBox.shrink() is a non-positioned child and would
                        // collapse the Stack's layout (see the comment above).
                        return const Positioned(
                          left: 0,
                          top: 0,
                          width: 0,
                          height: 0,
                          child: SizedBox.shrink(),
                        );
                      }
                      return PixelLoupe(
                        image: widget.frozen,
                        pixels: widget.pixels,
                        imageSize: Size(widget.frozen.width.toDouble(),
                            widget.frozen.height.toDouble()),
                        cursor: cursor,
                        sx: _sx,
                        sy: _sy,
                        view: _view,
                        selectionSize: selectionSize,
                        screenOriginX: widget.screen.x,
                        screenOriginY: widget.screen.y,
                      );
                    },
                  ),
                if (!_editing)
                  Positioned(
                    left: 16,
                    top: switchTop,
                    child: _buildModeSwitch(_chrome),
                  ),
                if (_editing && _cropped != null && selectionLogical != null)
                  Positioned.fill(
                    child: InlineEditor(
                      key: _editorKey,
                      base: _cropped!,
                      area: selectionLogical,
                      pinPosition:
                          Offset(_selection!.left, _selection!.top),
                      view: _view,
                      copyClosesWindow: widget.copyClosesWindow,
                      onClose: widget.onClose,
                      onExit: () => setState(() => _editing = false),
                      onPinnedDone: widget.onPinnedDone,
                      onCopyDone: widget.onCopyDone,
                      onFinished: _onFinished,
                      onTextInputClosed: () {
                        if (mounted) _overlayFocus.requestFocus();
                      },
                      onPinned: widget.onPinned,
                      onToast: widget.onToast,
                    ),
                  )
                else if (_confirmed && selectionLogical != null)
                  _buildToolbar(toolbarOrigin!, _chrome),
                if (_busy && !_editing)
                  Positioned.fill(
                    child: ColoredBox(
                      // The busy scrim is functional dimming, not chrome: it
                      // stays neutral in both themes.
                      color: const Color(0x33000000),
                      child: Center(
                        child: CircularProgressIndicator(color: _chrome.accent),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildModeSwitch(OverlayColors c) {
    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.border),
        boxShadow: [
          BoxShadow(
              color: c.shadow, blurRadius: 12, offset: const Offset(0, 3))
        ],
      ),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _ModeChip(
            label: '自由框选',
            icon: Icons.crop_free,
            active: !_windowMode,
            chrome: c,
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
            chrome: c,
            onTap: () => setState(() {
              _windowMode = true;
              _reset();
            }),
          ),
          const SizedBox(width: 12),
          Text(
            (widget.copyClosesWindow
                    ? 'Esc 取消 · 拖动框选 · 框选后拖动选区可移动 · 双击选区 / Enter / Ctrl+C / C 复制并关闭 · A 标注 · P 置顶 · S 保存 · R 重选'
                    : 'Esc 取消 · 拖动框选 · 框选后拖动选区可移动 · 双击选区 / Enter / Ctrl+C / C 复制 · A 标注 · P 置顶 · S 保存 · R 重选') +
                (widget.autoCopyToClipboard ? ' · 已自动复制' : ''),
            style: TextStyle(color: c.textMuted, fontSize: 12),
          ),
        ],
      ),
    );
  }

  Widget _buildToolbar(Offset origin, OverlayColors c) {
    return Positioned(
      left: origin.dx,
      top: origin.dy,
      child: Material(
        color: Colors.transparent,
        child: Container(
          width: selectionToolbarSize.width,
          height: selectionToolbarSize.height,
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
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _ActionButton(
                  icon: Icons.close,
                  label: '关闭',
                  chrome: c,
                  onTap: widget.onClose),
              _ActionButton(
                  icon: Icons.brush, label: '标注', chrome: c, onTap: _edit),
              _ActionButton(
                  icon: Icons.save_outlined,
                  label: '保存',
                  chrome: c,
                  onTap: _save),
              _ActionButton(
                  icon: Icons.refresh, label: '重选', chrome: c, onTap: _reset),
              _ActionButton(
                  icon: Icons.push_pin_outlined,
                  label: '置顶',
                  chrome: c,
                  onTap: _pin),
              _ActionButton(
                  icon: Icons.copy, label: '复制', chrome: c, onTap: () => _copy()),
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
  final OverlayColors chrome;
  final VoidCallback onTap;

  const _ModeChip({
    required this.label,
    required this.icon,
    required this.active,
    required this.chrome,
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
          color: active ? chrome.accent : chrome.chipIdle,
          borderRadius: BorderRadius.circular(7),
        ),
        child: Row(
          children: [
            Icon(icon,
                size: 15,
                color: active ? chrome.onAccent : chrome.textMuted),
            const SizedBox(width: 6),
            Text(label,
                style: TextStyle(
                    color: active ? chrome.onAccent : chrome.textMuted,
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
  final OverlayColors chrome;
  final VoidCallback onTap;

  const _ActionButton({
    required this.icon,
    required this.label,
    required this.chrome,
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
            Icon(icon, size: 19, color: chrome.text),
            const SizedBox(height: 3),
            Text(label,
                style: TextStyle(color: chrome.textMuted, fontSize: 11)),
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
  /// Theme colours forwarded by SelectionScreen (a CustomPainter has no
  /// BuildContext of its own).
  final Color accent;
  final Color onAccent;
  final Color labelBackground;
  final Color hoverFill;

  const SelectionPainter({
    required this.frozen,
    this.selection,
    this.hovered,
    this.hoveredTitle,
    this.confirmed = false,
    this.displaySize,
    required this.accent,
    required this.onAccent,
    required this.labelBackground,
    required this.hoverFill,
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
      canvas.drawRect(h, Paint()..color = hoverFill);
      canvas.drawRect(
        h,
        Paint()
          ..color = accent
          ..strokeWidth = 3
          ..style = PaintingStyle.stroke,
      );
      if (hoveredTitle != null && hoveredTitle!.isNotEmpty) {
        _label(canvas, hoveredTitle!, h.left + 6, h.top + 6,
            labelBackground, onAccent, 13);
      }
    }

    if (sel != null && !sel.isEmpty) {
      final c = sel.intersect(full);
      canvas.drawRect(
        c,
        Paint()
          ..color = accent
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
              ..color = accent
              ..strokeWidth = 1.5
              ..style = PaintingStyle.stroke,
          );
        }
      }
      if (displaySize != null) {
        final text =
            '${displaySize!.width.round()} × ${displaySize!.height.round()}';
        final y = c.top > 34 ? c.top - 28 : c.bottom + 8;
        _label(canvas, text, c.left, y, labelBackground, onAccent, 12);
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
