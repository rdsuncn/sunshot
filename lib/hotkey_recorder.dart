import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'hotkeys.dart';

/// Opens the "press a key combination" recorder. Returns null when cancelled,
/// `HotkeyBinding.disabled` when the user clears the binding.
Future<HotkeyBinding?> showHotkeyRecorder(
  BuildContext context, {
  required String title,
  required String current,
}) {
  return showDialog<HotkeyBinding>(
    context: context,
    builder: (_) => HotkeyRecorderDialog(title: title, current: current),
  );
}

class HotkeyRecorderDialog extends StatefulWidget {
  final String title;
  final String current;

  const HotkeyRecorderDialog({
    super.key,
    required this.title,
    required this.current,
  });

  @override
  State<HotkeyRecorderDialog> createState() => _HotkeyRecorderDialogState();
}

class _HotkeyRecorderDialogState extends State<HotkeyRecorderDialog> {
  final FocusNode _focus = FocusNode();
  String _hint = '请按下新的组合键…';
  String _pressed = '';
  bool _error = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  String _modifierText() {
    final hw = HardwareKeyboard.instance;
    final parts = <String>[];
    if (hw.isControlPressed) parts.add('Ctrl');
    if (hw.isAltPressed) parts.add('Alt');
    if (hw.isShiftPressed) parts.add('Shift');
    if (hw.isMetaPressed) parts.add('Win');
    return parts.join(' + ');
  }

  void _say(String message, {bool error = false}) {
    setState(() {
      _hint = message;
      _error = error;
    });
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final label = key.keyLabel;

    if (isModifierKey(key.keyId, label)) {
      setState(() {
        _pressed = _modifierText();
        _hint = '继续按住，再点击一个主键…';
        _error = false;
      });
      return KeyEventResult.handled;
    }

    final hw = HardwareKeyboard.instance;
    var mods = 0;
    if (hw.isControlPressed) mods |= modControl;
    if (hw.isAltPressed) mods |= modAlt;
    if (hw.isShiftPressed) mods |= modShift;
    if (hw.isMetaPressed) mods |= modWin;

    // A bare Escape cancels the dialog (Escape with modifiers can still be a
    // perfectly valid global hotkey).
    if (key == LogicalKeyboardKey.escape && mods == 0) {
      Navigator.pop(context);
      return KeyEventResult.handled;
    }

    final vk = vkFromLogicalKey(key.keyId, label);
    if (vk == 0) {
      _say('这个按键不能用作全局快捷键，请换一个', error: true);
      return KeyEventResult.handled;
    }
    if (mods == 0) {
      _say('请至少按住一个 Ctrl / Alt / Shift / Win', error: true);
      return KeyEventResult.handled;
    }
    final binding = HotkeyBinding(mods, vk);
    setState(() => _pressed = binding.label);
    Navigator.pop(context, binding);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: _focus,
      autofocus: true,
      descendantsAreFocusable: false,
      onKeyEvent: _onKey,
      child: AlertDialog(
        title: Text('设置「${widget.title}」快捷键'),
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('当前：${widget.current}',
                  style: const TextStyle(fontSize: 12, color: Color(0xFF64748B))),
              const SizedBox(height: 14),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 18),
                decoration: BoxDecoration(
                  color: const Color(0xFFEFF4FF),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                      color: _error
                          ? const Color(0xFFEF4444)
                          : const Color(0xFF2563EB),
                      width: 1.5),
                ),
                child: Text(
                  _pressed.isEmpty ? '等待按键…' : _pressed,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF1E3A8A),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Text(
                _hint,
                style: TextStyle(
                  fontSize: 12,
                  color: _error
                      ? const Color(0xFFB91C1C)
                      : const Color(0xFF475569),
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                '支持 A–Z、0–9、F1–F12、Print Screen、方向键等；'
                '单独按 Esc 取消，带修饰键的 Esc 可设为快捷键。',
                style: TextStyle(fontSize: 10.5, color: Color(0xFF94A3B8)),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, HotkeyBinding.disabled),
            child: const Text('清除'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
        ],
      ),
    );
  }
}
