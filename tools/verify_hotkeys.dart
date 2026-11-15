// Pure-Dart regression checks for the hotkey model and settings persistence.
// Run with: dart tools/verify_hotkeys.dart
// ignore_for_file: avoid_print
import 'dart:convert';

import 'package:sunshot/hotkeys.dart';
import 'package:sunshot/settings.dart';

void check(bool ok, String message) {
  if (!ok) throw StateError('FAIL: $message');
  print('PASS: $message');
}

void main() {
  // 1. Defaults and label rendering.
  check(HotkeyBinding.defaults.length == 3, 'three hotkey slots');
  check(HotkeyBinding.regionDefault.label == 'Ctrl + Shift + A',
      'default region label (${HotkeyBinding.regionDefault.label})');
  check(HotkeyBinding.windowDefault.label == 'Ctrl + Shift + W',
      'default window label');
  check(HotkeyBinding.fullDefault.label == 'Ctrl + Shift + S',
      'default full label');
  check(
      const HotkeyBinding(modControl | modAlt | modShift, 0x70).label ==
          'Ctrl + Alt + Shift + F1',
      'mixed modifiers + function key label');
  check(const HotkeyBinding(0, 0).label == '未设置', 'disabled label');
  check(HotkeyBinding.disabled.identity.isEmpty, 'disabled has no identity');

  // 2. Flutter LogicalKeyboardKey -> Win32 VK mapping.
  check(vkFromLogicalKey(0x61, 'a') == 0x41, 'letter a -> VK 0x41');
  check(vkFromLogicalKey(0x41, 'A') == 0x41, 'shifted letter A -> VK 0x41');
  check(vkFromLogicalKey(0x31, '1') == 0x31, 'digit 1 -> VK 0x31');
  check(vkFromLogicalKey(0x00100000801, 'F1') == 0x70, 'F1 -> VK 0x70');
  check(vkFromLogicalKey(0x0010000080C, 'F12') == 0x7B, 'F12 -> VK 0x7B');
  check(vkFromLogicalKey(0x00100000608, 'Print Screen') == 0x2C,
      'Print Screen -> VK 0x2C');
  check(vkFromLogicalKey(0x00100000304, 'Arrow Up') == 0x26,
      'Arrow Up -> VK 0x26');
  check(vkFromLogicalKey(0x00000000020, ' ') == 0x20, 'Space -> VK 0x20');
  check(vkFromLogicalKey(0x3B, ';') == 0xBA, 'semicolon -> VK 0xBA');
  check(vkFromLogicalKey(0x00100000104, 'Caps Lock') == 0,
      'lock keys cannot be hotkeys');

  // 3. Modifier detection (Flutter uses a separate 0x00200000xxx plane).
  check(isModifierKey(0x00200000100, 'Control Left'), 'Control Left ignored');
  check(isModifierKey(0x00200000102, 'Shift Left'), 'Shift Left ignored');
  check(isModifierKey(0x00200000106, 'Meta Left'), 'Meta Left ignored');
  check(!isModifierKey(0x61, 'a'), 'letter is not a modifier');

  // 4. Conflict detection.
  final defaults = AppSettings.defaults();
  check(defaults.hotkeyConflict() == null, 'defaults have no conflict');
  final duplicated = defaults.copyWith(hotkeys: <HotkeyBinding>[
    HotkeyBinding.regionDefault,
    HotkeyBinding.regionDefault,
    HotkeyBinding.fullDefault,
  ]);
  check(duplicated.hotkeyConflict() != null, 'duplicate shortcut rejected');
  final winL = defaults.copyWith(hotkeys: <HotkeyBinding>[
    const HotkeyBinding(modWin, 0x4C),
    HotkeyBinding.windowDefault,
    HotkeyBinding.fullDefault,
  ]);
  check(winL.hotkeyConflict() != null, 'Win+L rejected');

  // 4b. PrintScreen combinations. Windows delivers no WM_KEYDOWN for this
  // key, so it is recorded via the explicit modifier picker / key-up capture.
  check(isPrintScreenKey(0x00100000608, 'Print Screen'),
      'Print Screen recognised by Flutter logical id');
  check(isPrintScreenKey(0x00100000509, ''),
      'Print Screen recognised by alternate embedder id');
  check(!isPrintScreenKey(0x61, 'a'), 'a letter is not Print Screen');
  check(const HotkeyBinding(modControl, vkPrintScreen).label ==
      'Ctrl + Print Screen', 'Ctrl + Print Screen label');
  check(
      const HotkeyBinding(modControl | modShift, vkPrintScreen).label ==
          'Ctrl + Shift + Print Screen',
      'multi-modifier Print Screen label');
  check(systemReservedHotkeyReason(modWin, vkPrintScreen) != null,
      'Win + Print Screen is reserved by Windows');
  check(systemReservedHotkeyReason(modWin, 0x4C) != null,
      'Win + L is reserved by Windows');
  check(systemReservedHotkeyReason(modControl, vkPrintScreen) == null,
      'Ctrl + Print Screen is registerable');
  check(systemReservedHotkeyReason(modControl | modWin, vkPrintScreen) == null,
      'Ctrl + Win + Print Screen is registerable');
  final prtsc = defaults.copyWith(hotkeys: <HotkeyBinding>[
    const HotkeyBinding(modControl, vkPrintScreen),
    HotkeyBinding.windowDefault,
    HotkeyBinding.fullDefault,
  ]);
  check(prtsc.hotkeyConflict() == null,
      'Ctrl + Print Screen can be assigned to an action');
  final prtscRestored = AppSettings.fromJson(
      jsonDecode(jsonEncode(prtsc.toJson())) as Map<String, dynamic>);
  check(prtscRestored.hotkeys[0].label == 'Ctrl + Print Screen',
      'Ctrl + Print Screen survives JSON round trip');
  final winPrtSc = defaults.copyWith(hotkeys: <HotkeyBinding>[
    const HotkeyBinding(modWin, vkPrintScreen),
    HotkeyBinding.windowDefault,
    HotkeyBinding.fullDefault,
  ]);
  check(winPrtSc.hotkeyConflict() != null,
      'Win + Print Screen is rejected by settings validation');
  final duplicatePrtSc = defaults.copyWith(hotkeys: <HotkeyBinding>[
    const HotkeyBinding(modControl, vkPrintScreen),
    const HotkeyBinding(modControl, vkPrintScreen),
    HotkeyBinding.fullDefault,
  ]);
  check(duplicatePrtSc.hotkeyConflict() != null,
      'two actions cannot both claim Ctrl + Print Screen');

  // 5. JSON round trip, including a disabled binding and toggled flags.
  final custom = defaults.copyWith(
    startMinimized: false,
    copyClosesWindow: false,
    clipboardFullResolution: false,
    printScreenHotkey: false,
    hotkeys: <HotkeyBinding>[
      const HotkeyBinding(modAlt | modControl, 0x70), // Ctrl+Alt+F1
      HotkeyBinding.disabled,
      const HotkeyBinding(modWin | modShift, 0x34),
    ],
  );
  final restored = AppSettings.fromJson(
      jsonDecode(jsonEncode(custom.toJson())) as Map<String, dynamic>);
  check(restored.startMinimized == false, 'startMinimized round trip');
  check(restored.copyClosesWindow == false, 'copyClosesWindow round trip');
  check(restored.clipboardFullResolution == false,
      'clipboardFullResolution round trip');
  check(restored.printScreenHotkey == false, 'printScreenHotkey round trip');
  check(restored.hotkeys[0] == custom.hotkeys[0], 'custom hotkey round trip');
  check(!restored.hotkeys[1].enabled, 'disabled hotkey round trip');
  check(restored.hotkeys[2].label == 'Shift + Win + 4',
      'Win+Shift+4 label round trip');
  check(AppSettings.settingsFile().path.endsWith('settings.json'),
      'settings file path: ${AppSettings.settingsFile().path}');

  // 6. Corrupt / partial settings must fall back to sane defaults.
  final partial = AppSettings.fromJson(<String, dynamic>{
    'startMinimized': 'not a bool',
    'hotkeys': <dynamic>[<String, dynamic>{'mods': 999, 'vk': 999}],
  });
  check(partial.startMinimized, 'invalid flag falls back to default true');
  check(partial.hotkeys.length == 3, 'short hotkey list is padded');
  check(!partial.hotkeys[0].enabled, 'out-of-range vk is discarded');
  check(partial.hotkeys[1] == HotkeyBinding.windowDefault,
      'missing slots use defaults');

  print('\nALL HOTKEY / SETTINGS CHECKS PASSED');
}
