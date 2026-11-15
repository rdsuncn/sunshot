// Win32 global-hotkey model shared by the settings UI, persistence and the
// FFI bridge.
//
// This file intentionally has **no Flutter imports**: it is pure Dart so the
// regression script `tools/verify_hotkeys.dart` can run on the plain Dart VM.
// The keyboard capture widget lives in `hotkey_recorder.dart`.

// ---------------------------------------------------------------------------
// Win32 constants (windows-sys 0.48, Win32::UI::Input::KeyboardAndMouse)
// ---------------------------------------------------------------------------

const int modAlt = 1;
const int modControl = 2;
const int modShift = 4;
const int modWin = 8;
const int modMask = modAlt | modControl | modShift | modWin;

const int vkPrintScreen = 0x2C;

/// Slot order is part of the ABI: native hotkey ids are `index + 1`.
/// Keep in sync with `native/src/hotkeys.rs` and `native/src/tray.rs`.
const List<String> hotkeyActionNames = <String>[
  '区域截图',
  '窗口截图',
  '全屏截图',
];

/// A single global hotkey. `vk == 0` means "disabled".
class HotkeyBinding {
  final int mods;
  final int vk;

  const HotkeyBinding(this.mods, this.vk);

  static const HotkeyBinding disabled = HotkeyBinding(0, 0);
  static const HotkeyBinding regionDefault =
      HotkeyBinding(modControl | modShift, 0x41); // Ctrl+Shift+A
  static const HotkeyBinding windowDefault =
      HotkeyBinding(modControl | modShift, 0x57); // Ctrl+Shift+W
  static const HotkeyBinding fullDefault =
      HotkeyBinding(modControl | modShift, 0x53); // Ctrl+Shift+S

  static const List<HotkeyBinding> defaults = <HotkeyBinding>[
    regionDefault,
    windowDefault,
    fullDefault,
  ];

  factory HotkeyBinding.fromJson(Object? json) {
    if (json is Map) {
      final mods = (json['mods'] as num?)?.toInt() ?? 0;
      final vk = (json['vk'] as num?)?.toInt() ?? 0;
      return HotkeyBinding(
        mods < 0 || mods > modMask ? 0 : mods & modMask,
        vk < 0 || vk > 0xFF ? 0 : vk,
      );
    }
    return HotkeyBinding.disabled;
  }

  Map<String, int> toJson() => <String, int>{
        'mods': enabled ? (mods & modMask) : 0,
        'vk': enabled ? vk : 0,
      };

  bool get enabled => vk > 0 && vk <= 0xFF;
  String get label => enabled ? hotkeyLabel(mods, vk) : '未设置';

  /// Identity used for duplicate detection.
  String get identity => enabled ? '$mods:$vk' : '';

  @override
  bool operator ==(Object other) =>
      other is HotkeyBinding && other.mods == mods && other.vk == vk;

  @override
  int get hashCode => Object.hash(mods, vk);

  @override
  String toString() => label;
}

/// Human readable label, e.g. `Ctrl + Shift + A`.
String hotkeyLabel(int mods, int vk) {
  if (vk <= 0 || vk > 0xFF) return '未设置';
  final parts = <String>[];
  if ((mods & modControl) != 0) parts.add('Ctrl');
  if ((mods & modAlt) != 0) parts.add('Alt');
  if ((mods & modShift) != 0) parts.add('Shift');
  if ((mods & modWin) != 0) parts.add('Win');
  parts.add(vkName(vk));
  return parts.join(' + ');
}

/// Win32 virtual-key code -> display name.
String vkName(int vk) {
  if (vk >= 0x41 && vk <= 0x5A) return String.fromCharCode(vk);
  if (vk >= 0x30 && vk <= 0x39) return String.fromCharCode(vk);
  if (vk >= 0x70 && vk <= 0x87) return 'F${vk - 0x70 + 1}';
  if (vk >= 0x60 && vk <= 0x69) return 'Num ${vk - 0x60}';
  const named = <int, String>{
    0x08: 'Backspace',
    0x09: 'Tab',
    0x0D: 'Enter',
    0x13: 'Pause',
    0x1B: 'Esc',
    0x20: 'Space',
    0x21: 'Page Up',
    0x22: 'Page Down',
    0x23: 'End',
    0x24: 'Home',
    0x25: 'Left',
    0x26: 'Up',
    0x27: 'Right',
    0x28: 'Down',
    0x2C: 'Print Screen',
    0x2D: 'Insert',
    0x2E: 'Delete',
    0x6A: 'Num *',
    0x6B: 'Num +',
    0x6D: 'Num -',
    0x6E: 'Num .',
    0x6F: 'Num /',
    0xBA: ';',
    0xBB: '=',
    0xBC: ',',
    0xBD: '-',
    0xBE: '.',
    0xBF: '/',
    0xC0: '`',
    0xDB: '[',
    0xDC: '\\',
    0xDD: ']',
    0xDE: "'",
  };
  return named[vk] ?? '0x${vk.toRadixString(16).toUpperCase()}';
}

// ---------------------------------------------------------------------------
// Flutter LogicalKeyboardKey -> Win32 VK
// ---------------------------------------------------------------------------

/// Maps a Flutter `LogicalKeyboardKey.keyId` / `.keyLabel` pair onto a Win32
/// virtual-key code. Returns 0 for keys that cannot be registered as a global
/// hotkey (modifiers, locks, multimedia keys, ...).
///
/// Keeping the inputs as plain values (instead of a `LogicalKeyboardKey`)
/// lets this stay free of Flutter imports and makes the mapping testable.
int vkFromLogicalKey(int keyId, String keyLabel) {
  // Printable characters: Flutter uses the Unicode code point as keyId and
  // the (lower-case) character as keyLabel.
  if (keyLabel.length == 1) {
    final c = keyLabel.toUpperCase().codeUnitAt(0);
    if (c >= 0x41 && c <= 0x5A) return c;
    if (c >= 0x30 && c <= 0x39) return c;
    const punctuation = <int, int>{
      0x3B: 0xBA, // ;
      0x3D: 0xBB, // =
      0x2C: 0xBC, // ,
      0x2D: 0xBD, // -
      0x2E: 0xBE, // .
      0x2F: 0xBF, // /
      0x60: 0xC0, // `
      0x5B: 0xDB, // [
      0x5C: 0xDC, // backslash
      0x5D: 0xDD, // ]
      0x27: 0xDE, // '
      0x20: 0x20, // space
    };
    final mapped = punctuation[c];
    if (mapped != null) return mapped;
  }

  // Function keys F1..F24 occupy a contiguous Flutter id block.
  const f1Id = 0x00100000801;
  const f24Id = 0x00100000818;
  if (keyId >= f1Id && keyId <= f24Id) {
    return (0x70 + keyId - f1Id).clamp(0x70, 0x87);
  }

  // Non-printable keys identified by their Flutter logical key id.
  const special = <int, int>{
    0x00100000008: 0x08, // Backspace
    0x00100000009: 0x09, // Tab
    0x0010000000D: 0x0D, // Enter
    0x0010000001B: 0x1B, // Escape
    0x0010000007F: 0x2E, // Delete
    0x00100000301: 0x28, // Arrow Down
    0x00100000302: 0x25, // Arrow Left
    0x00100000303: 0x27, // Arrow Right
    0x00100000304: 0x26, // Arrow Up
    0x00100000305: 0x23, // End
    0x00100000306: 0x24, // Home
    0x00100000307: 0x22, // Page Down
    0x00100000308: 0x21, // Page Up
    0x00100000407: 0x2D, // Insert
    0x00100000509: 0x13, // Pause
    0x00100000608: 0x2C, // Print Screen
    0x00100000750: 0x2C, // Print Screen (alternate id)
  };
  final byId = special[keyId];
  if (byId != null) return byId;

  // Fallback for keys whose label is descriptive rather than a character.
  const byLabel = <String, int>{
    'Print Screen': 0x2C,
    'Enter': 0x0D,
    'Escape': 0x1B,
    'Backspace': 0x08,
    'Tab': 0x09,
    'Delete': 0x2E,
    'Insert': 0x2D,
    'Home': 0x24,
    'End': 0x23,
    'Page Up': 0x21,
    'Page Down': 0x22,
    'Arrow Up': 0x26,
    'Arrow Down': 0x28,
    'Arrow Left': 0x25,
    'Arrow Right': 0x27,
    'Space': 0x20,
    'Pause': 0x13,
  };
  return byLabel[keyLabel] ?? 0;
}

/// Windows never delivers a `WM_KEYDOWN` for `VK_SNAPSHOT`: the shell owns
/// PrintScreen as a predefined hotkey (`IDHOT_SNAPDESKTOP` /
/// `IDHOT_SNAPWINDOW`) and only a `WM_KEYUP` reaches ordinary windows.
/// Flutter therefore sees a `KeyUpEvent` with no matching `KeyDownEvent`,
/// which is why a recorder that only listens for key-down cannot capture
/// Ctrl+PrintScreen. `RegisterHotKey` is the only way to intercept the key.
bool isPrintScreenKey(int keyId, String keyLabel) =>
    keyId == 0x00100000608 || // LogicalKeyboardKey.printScreen
    keyId == 0x00100000509 || // alternate embedder id
    keyLabel == 'Print Screen';

/// Returns why Windows will refuse to register this combination, or null when
/// it is usable. Verified against Win32 `RegisterHotKey` on Windows 11:
/// `Win + PrintScreen` is owned by the OS ("save screenshot to Pictures") and
/// always fails with ERROR_HOTKEY_ALREADY_REGISTERED (1409); `Win + L` is the
/// lock-screen shortcut. Combinations such as Ctrl+Win+PrintScreen are not
/// reserved and register normally.
String? systemReservedHotkeyReason(int mods, int vk) {
  if (mods == modWin && vk == 0x4C) {
    return 'Win + L 由系统锁定，请换一个组合';
  }
  if (mods == modWin && vk == vkPrintScreen) {
    return 'Win + Print Screen 由 Windows 保留（保存屏幕截图），请换一个组合';
  }
  return null;
}

/// True for keys that only act as modifiers (pressing one alone must not
/// finish hotkey recording). Both the id and the label are checked because
/// Flutter uses a separate id plane for physical modifier keys.
bool isModifierKey(int keyId, String keyLabel) {
  const modifiers = <int>{
    0x00200000100, // Control Left
    0x00200000101, // Control Right
    0x00200000102, // Shift Left
    0x00200000103, // Shift Right
    0x00200000104, // Alt Left
    0x00200000105, // Alt Right
    0x00200000106, // Meta Left
    0x00200000107, // Meta Right
    0x00100000103, // Alt Graph
    0x00100000104, // Caps Lock
    0x0010000010A, // Num Lock
    0x0010000010C, // Scroll Lock
    0x0010000010B, // Fn
  };
  if (modifiers.contains(keyId)) return true;
  const prefix = <String>[
    'Shift',
    'Control',
    'Alt',
    'Meta',
    'Caps Lock',
    'Num Lock',
    'Scroll Lock',
    'Fn',
  ];
  return prefix.any((p) => keyLabel.startsWith(p));
}
