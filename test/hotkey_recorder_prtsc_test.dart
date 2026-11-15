import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:sunshot/hotkey_recorder.dart';
import 'package:sunshot/hotkeys.dart';

const _commitKey = Key('printScreenCommit');

/// Opens the real recorder dialog through [showHotkeyRecorder] so its
/// returned Future can be asserted, exactly like HomeScreen does.
class _Launcher extends StatefulWidget {
  const _Launcher({required this.onReady});

  final ValueChanged<Future<HotkeyBinding?>> onReady;

  @override
  State<_Launcher> createState() => _LauncherState();
}

class _LauncherState extends State<_Launcher> {
  bool _launched = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_launched || !mounted) return;
      _launched = true;
      widget.onReady(showHotkeyRecorder(
        context,
        title: '区域截图',
        current: '未设置',
      ));
    });
  }

  @override
  Widget build(BuildContext context) =>
      const Scaffold(body: SizedBox.shrink());
}

Future<Future<HotkeyBinding?>> _openRecorder(WidgetTester tester) async {
  final ready = Completer<Future<HotkeyBinding?>>();
  await tester.pumpWidget(MaterialApp(
    home: _Launcher(onReady: (future) {
      if (!ready.isCompleted) ready.complete(future);
    }),
  ));
  await tester.pumpAndSettle();
  return ready.future;
}

/// `OutlinedButton.icon` builds a private subclass, so find it by key.
bool _commitEnabled(WidgetTester tester) =>
    tester.widget<OutlinedButton>(find.byKey(_commitKey)).onPressed != null;

void main() {
  testWidgets('Ctrl + Print Screen can be picked without a key-down event',
      (WidgetTester tester) async {
    final dialog = await _openRecorder(tester);

    expect(find.text('使用 Ctrl + Print Screen'), findsOneWidget);
    expect(_commitEnabled(tester), isTrue);
    await tester.tap(find.text('使用 Ctrl + Print Screen'));
    await tester.pumpAndSettle();

    expect(await dialog, const HotkeyBinding(modControl, vkPrintScreen));
  });

  testWidgets('modifier chips build the combination; Win+PrtSc is refused',
      (WidgetTester tester) async {
    final dialog = await _openRecorder(tester);

    await tester.tap(find.widgetWithText(FilterChip, 'Shift'));
    await tester.pumpAndSettle();
    expect(find.text('使用 Ctrl + Shift + Print Screen'), findsOneWidget);

    // Win alone is the system-reserved combination; a combined
    // Ctrl+Shift+Win+PrintScreen is still registerable.
    await tester.tap(find.widgetWithText(FilterChip, 'Ctrl'));
    await tester.tap(find.widgetWithText(FilterChip, 'Shift'));
    await tester.tap(find.widgetWithText(FilterChip, 'Win'));
    await tester.pumpAndSettle();
    expect(find.textContaining('由 Windows 保留'), findsOneWidget);
    expect(_commitEnabled(tester), isFalse,
        reason: 'Win + Print Screen must not be selectable');

    await tester.tap(find.widgetWithText(FilterChip, 'Win'));
    await tester.tap(find.widgetWithText(FilterChip, 'Ctrl'));
    await tester.tap(find.widgetWithText(FilterChip, 'Shift'));
    await tester.pumpAndSettle();
    expect(find.text('使用 Ctrl + Shift + Print Screen'), findsOneWidget);

    await tester.tap(find.text('使用 Ctrl + Shift + Print Screen'));
    await tester.pumpAndSettle();
    expect(await dialog,
        const HotkeyBinding(modControl | modShift, vkPrintScreen));
  });

  testWidgets('clearing every modifier disables the Print Screen button',
      (WidgetTester tester) async {
    await _openRecorder(tester);

    await tester.tap(find.widgetWithText(FilterChip, 'Ctrl'));
    await tester.pumpAndSettle();
    expect(find.text('请先勾选修饰键'), findsOneWidget);
    expect(_commitEnabled(tester), isFalse);
  });

  testWidgets('normal key-down recording still works',
      (WidgetTester tester) async {
    final dialog = await _openRecorder(tester);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyA);
    await tester.pumpAndSettle();

    expect(await dialog, const HotkeyBinding(modControl, 0x41));
  });

  testWidgets('Print Screen key-up is captured while Ctrl is held',
      (WidgetTester tester) async {
    final dialog = await _openRecorder(tester);

    // Windows only sends WM_KEYUP for VK_SNAPSHOT. flutter_test requires a
    // matching key-down in its event model, so press PrintScreen first with
    // no modifiers (the recorder only warns), then hold Ctrl and release it.
    // The key-up path must reconstruct the combination from the live
    // modifier state.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.printScreen);
    await tester.pumpAndSettle();
    expect(find.textContaining('请至少按住一个'), findsOneWidget);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.printScreen);
    await tester.pumpAndSettle();

    expect(await dialog, const HotkeyBinding(modControl, vkPrintScreen));
  });
}
