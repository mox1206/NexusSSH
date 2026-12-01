import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_ssh/src/terminal/desktop_ime_backspace_guard.dart';
import 'package:xterm3/xterm.dart';

void main() {
  testWidgets(
    'DesktopImeBackspaceGuard blocks Windows IME WM_IME_STARTCOMPOSITION phantom backspace while preserving real Backspace',
    (tester) async {
      final outputs = <String>[];
      final guard = DesktopImeBackspaceGuard(enabled: true);
      final terminal = Terminal(
        platform: TerminalTargetPlatform.windows,
        inputHandler: guard,
        onOutput: outputs.add,
      );
      final focusNode = FocusNode();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TerminalView(
              terminal,
              focusNode: focusNode,
              autofocus: true,
              deleteDetection: false,
              onKeyEvent: (node, event) {
                if (event.logicalKey == LogicalKeyboardKey.backspace &&
                    (event is KeyDownEvent || event is KeyRepeatEvent)) {
                  guard.armForCurrentKeyEvent();
                }
                return KeyEventResult.ignored;
              },
            ),
          ),
        ),
      );
      await tester.pump();

      // 1. User types "cd "
      terminal.textInput('cd ');
      expect(outputs.join(), equals('cd '));

      // 2. Simulate Windows IME sequence for typing "来" (pinyin "lai"):
      //    (a) WM_IME_STARTCOMPOSITION -> empty text with collapsed composing 0..0
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: '',
          selection: TextSelection.collapsed(offset: 0),
          composing: TextRange(start: 0, end: 0),
        ),
      );
      await tester.pump();

      //    (b) WM_IME_COMPOSITION -> composing "lai"
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'lai',
          selection: TextSelection.collapsed(offset: 3),
          composing: TextRange(start: 0, end: 3),
        ),
      );
      await tester.pump();

      //    (c) WM_IME_COMPOSITION (GCS_RESULTSTR) -> commits "来"
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: '来',
          selection: TextSelection.collapsed(offset: 1),
          composing: TextRange.empty,
        ),
      );
      await tester.pump();

      //    (d) WM_IME_ENDCOMPOSITION -> empty state echo after reset
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: '',
          selection: TextSelection.collapsed(offset: 0),
          composing: TextRange.empty,
        ),
      );
      await tester.pump();

      // Space between "cd" and "来" must be intact with zero phantom backspaces.
      expect(outputs.join(), equals('cd 来'));

      // 3. Real hardware Backspace key still sends \x7f normally.
      outputs.clear();
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.pump();
      expect(outputs, equals(['\x7f']));

      // 4. Explicit virtual keybar Backspace via allowDuring still sends \x7f.
      outputs.clear();
      guard.allowDuring(() => terminal.keyInput(TerminalKey.backspace));
      expect(outputs, equals(['\x7f']));

      // 5. Unconsumed hardware permit expires after a microtask and cannot be
      //    stolen by a later asynchronous IME phantom update.
      outputs.clear();
      guard.armForCurrentKeyEvent();
      await tester.pump();
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: '',
          selection: TextSelection.collapsed(offset: 0),
          composing: TextRange(start: 0, end: 0),
        ),
      );
      await tester.pump();
      expect(outputs, isEmpty);

      focusNode.dispose();
    },
  );

  test('DesktopImeBackspaceGuard passes through all events when disabled', () {
    final outputs = <String>[];
    final guard = DesktopImeBackspaceGuard(enabled: false);
    final terminal = Terminal(
      platform: TerminalTargetPlatform.android,
      inputHandler: guard,
      onOutput: outputs.add,
    );

    terminal.keyInput(TerminalKey.backspace);
    expect(outputs, equals(['\x7f']));
  });
}
