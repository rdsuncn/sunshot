import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_theme.dart';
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

/// Modifier chips offered for PrintScreen. Windows does not deliver a
/// key-down for that key, so it cannot be recorded by pressing it alone.
const List<(int flag, String name)> _printScreenModifiers =
    <(int flag, String name)>[
  (modControl, 'Ctrl'),
  (modAlt, 'Alt'),
  (modShift, 'Shift'),
  (modWin, 'Win'),
];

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
  bool _finished = false;
  int _printScreenMods = modControl;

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

  int _currentMods() {
    final hw = HardwareKeyboard.instance;
    var mods = 0;
    if (hw.isControlPressed) mods |= modControl;
    if (hw.isAltPressed) mods |= modAlt;
    if (hw.isShiftPressed) mods |= modShift;
    if (hw.isMetaPressed) mods |= modWin;
    return mods;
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

  void _commit(HotkeyBinding binding) {
    // Some embedders synthesise a key-down for PrintScreen as well, so both
    // the key-up path and the normal key-down path can reach this dialog.
    if (_finished) return;
    _finished = true;
    setState(() => _pressed = binding.label);
    Navigator.pop(context, binding);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    final label = key.keyLabel;

    // PrintScreen has no WM_KEYDOWN on Windows; only the key-up reaches the
    // window. Modifiers are still held at that moment, so the combination can
    // be reconstructed from HardwareKeyboard.
    if (event is KeyUpEvent && isPrintScreenKey(key.keyId, label)) {
      final mods = _currentMods();
      if (mods != 0 &&
          systemReservedHotkeyReason(mods, vkPrintScreen) == null) {
        _commit(HotkeyBinding(mods, vkPrintScreen));
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    if (event is! KeyDownEvent) return KeyEventResult.ignored;

    if (isModifierKey(key.keyId, label)) {
      setState(() {
        _pressed = _modifierText();
        _hint = '继续按住，再点击一个主键…';
        _error = false;
      });
      return KeyEventResult.handled;
    }

    final mods = _currentMods();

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
    final reserved = systemReservedHotkeyReason(mods, vk);
    if (reserved != null) {
      _say(reserved, error: true);
      return KeyEventResult.handled;
    }
    _commit(HotkeyBinding(mods, vk));
    return KeyEventResult.handled;
  }

  String? get _printScreenReason =>
      systemReservedHotkeyReason(_printScreenMods, vkPrintScreen);

  String get _printScreenButtonLabel => _printScreenMods == 0
      ? '请先勾选修饰键'
      : '使用 ${hotkeyLabel(_printScreenMods, vkPrintScreen)}';

  void _commitPrintScreen() {
    if (_printScreenMods == 0 || _printScreenReason != null) return;
    _commit(HotkeyBinding(_printScreenMods, vkPrintScreen));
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
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('当前：${widget.current}',
                    style: TextStyle(fontSize: 12, color: context.ssMuted)),
                const SizedBox(height: 14),
                Container(
                  width: double.infinity,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 18),
                  decoration: BoxDecoration(
                    color: context.ssAccentSurface,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                        color: _error ? context.ssError : context.ssAccent,
                        width: 1.5),
                  ),
                  child: Text(
                    _pressed.isEmpty ? '等待按键…' : _pressed,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      color: context.ssAccentInk,
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  _hint,
                  style: TextStyle(
                    fontSize: 12,
                    color: _error ? context.ssError : context.ssText,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  '支持 A–Z、0–9、F1–F12、方向键等；单独按 Esc 取消，'
                  '带修饰键的 Esc 可设为快捷键。',
                  style: TextStyle(fontSize: 10.5, color: context.ssFaint),
                ),
                const Divider(height: 22),
                Text('Print Screen 组合',
                    style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: context.ssText)),
                const SizedBox(height: 5),
                Text(
                  'Windows 不向应用发送该键的「按下」消息，无法像普通键那样录制。'
                  '请勾选修饰键后点击按钮；也可以直接按住组合键、再松开 Print Screen。',
                  style: TextStyle(fontSize: 10, color: context.ssFaint),
                ),
                const SizedBox(height: 9),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (final item in _printScreenModifiers)
                      FilterChip(
                        label: Text(item.$2,
                            style: const TextStyle(fontSize: 11)),
                        selected: (_printScreenMods & item.$1) != 0,
                        onSelected: (on) => setState(() {
                          _printScreenMods = on
                              ? _printScreenMods | item.$1
                              : _printScreenMods & ~item.$1;
                        }),
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize:
                            MaterialTapTargetSize.shrinkWrap,
                      ),
                  ],
                ),
                const SizedBox(height: 9),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    key: const Key('printScreenCommit'),
                    onPressed: (_printScreenMods == 0 ||
                            _printScreenReason != null)
                        ? null
                        : _commitPrintScreen,
                    icon: const Icon(Icons.add_photo_alternate_outlined,
                        size: 16),
                    label: Text(_printScreenButtonLabel,
                        style: const TextStyle(fontSize: 12)),
                  ),
                ),
                if (_printScreenReason != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      _printScreenReason!,
                      style:
                          TextStyle(fontSize: 10.5, color: context.ssError),
                    ),
                  ),
              ],
            ),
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
