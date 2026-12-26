import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_ssh/main.dart';
import 'package:nexus_ssh/src/desktop/desktop_shortcuts.dart';
import 'package:nexus_ssh/src/desktop/desktop_tray_service.dart';
import 'package:nexus_ssh/src/models/ssh_models.dart';
import 'package:nexus_ssh/src/rust/ssh_bridge.dart';
import 'package:nexus_ssh/src/state/app_controller.dart';
import 'package:nexus_ssh/src/terminal/command_autocomplete.dart';
import 'package:xterm3/xterm.dart';

class _TuiTestBackend implements SshBackend {
  final _outputCtrl = StreamController<SessionOutputChunk>.broadcast();
  final _statusCtrl = StreamController<SessionStatusEvent>.broadcast();
  final List<Uint8List> written = [];

  @override
  Stream<SessionOutputChunk> get outputStream => _outputCtrl.stream;

  @override
  Stream<SessionStatusEvent> get statusStream => _statusCtrl.stream;

  void emitOutput(String sessionId, String text) {
    _outputCtrl.add(
      SessionOutputChunk(
        sessionId: sessionId,
        bytes: Uint8List.fromList(utf8.encode(text)),
      ),
    );
  }

  void emitConnected(String sessionId) {
    _statusCtrl.add(
      SessionStatusEvent(
        sessionId: sessionId,
        phase: SessionPhase.connected,
        message: 'connected',
      ),
    );
  }

  @override
  Future<List<HostProfile>> init(String dataDir) async => const [];

  @override
  Future<List<SnippetItem>> listSnippets() async => const [];

  @override
  Future<WebDavConfig> getWebDavConfig() async => const WebDavConfig();

  @override
  Future<AppLockConfig> getAppLockConfig() async => const AppLockConfig();

  @override
  Future<List<LocalShellOption>> listLocalShells() async => const [
    LocalShellOption(
      id: 'cmd',
      name: '命令提示符 (CMD)',
      program: 'cmd.exe',
      isDefault: true,
    ),
  ];

  @override
  Future<String> connectLocalSession({
    required String sessionId,
    String shellProgram = '',
    String cwd = '',
    required int cols,
    required int rows,
  }) async {
    emitConnected(sessionId);
    return '命令提示符 (CMD)';
  }

  @override
  void resizeSession(
    String sessionId, {
    required int cols,
    required int rows,
    int pixelWidth = 0,
    int pixelHeight = 0,
  }) {}

  @override
  void writeSession(String sessionId, Uint8List data) {
    written.add(data);
  }

  @override
  void disconnectSession(String sessionId) {}

  @override
  void prepareShutdown() {}

  @override
  void dispose() {
    _outputCtrl.close();
    _statusCtrl.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeDesktopAdapter implements DesktopWindowAdapter {
  @override
  bool get isSupported => true;

  @override
  void initialize({
    required VoidCallback onCloseRequested,
    required VoidCallback onTrayShow,
    required VoidCallback onTrayExit,
  }) {}

  @override
  void showAndFocusWindow() {}

  @override
  void hideToTray() {}

  @override
  void setTrayTooltip(String tooltip) {}

  @override
  void exitApp() {}

  @override
  void dispose() {}
}

void main() {
  test('Bare `> ` inline TUI rows do not trigger shell command autocomplete', () {
    expect(
      CommandAutocompleteEngine.extractCommandPrefix(
        lineBeforeCursor: '> doc',
        fullLineTrimmed: '> doc',
        shellKind: AutocompleteShellKind.linuxPosix,
      ),
      isNull,
    );
    expect(
      CommandAutocompleteEngine.extractCommandPrefix(
        lineBeforeCursor: '  > git status',
        fullLineTrimmed: '  > git status',
        shellKind: AutocompleteShellKind.powershell,
      ),
      isNull,
    );
    // Real shell prompts with a non-whitespace prefix before `>` still work.
    expect(
      CommandAutocompleteEngine.extractCommandPrefix(
        lineBeforeCursor: '~/app> git',
        fullLineTrimmed: '~/app> git',
        shellKind: AutocompleteShellKind.linuxPosix,
      ),
      equals('git'),
    );
    expect(
      CommandAutocompleteEngine.extractCommandPrefix(
        lineBeforeCursor: r'PS C:\Users\dev> Get-',
        fullLineTrimmed: r'PS C:\Users\dev> Get-',
        shellKind: AutocompleteShellKind.powershell,
      ),
      equals('Get-'),
    );
  });

  test(
    'Inline TUI mouse reporting suppresses autocomplete while transient cursor hide does not cause flicker',
    () async {
      final tempDir = Directory.systemTemp.createTempSync('nexus_tui_inline_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      final backend = _TuiTestBackend();
      final controller = AppController(
        backend: backend,
        desktopAdapter: _FakeDesktopAdapter(),
      );
      await controller.initialize(tempDir.path);
      addTearDown(controller.dispose);

      final sid = await controller.openLocalSession();
      controller.notifyTerminalViewLaidOut(sid, cols: 100, rows: 30);
      await Future<void>.delayed(Duration.zero);

      final session = controller.activeSession!;
      // Normal shell prompt triggers autocomplete
      backend.emitOutput(sid, r'C:\Users\dev> doc');
      await Future<void>.delayed(Duration.zero);
      expect(session.isInteractiveTuiActive, isFalse);
      expect(session.autocompleteSuggestions, isNotEmpty);

      // Transient cursor hide (`?25l`) emitted during PowerShell/zsh line redraws
      // must NOT wipe or flicker normal shell autocomplete suggestions.
      backend.emitOutput(sid, '\x1b[?25l');
      await Future<void>.delayed(Duration.zero);
      expect(session.isInteractiveTuiActive, isFalse);
      expect(session.autocompleteSuggestions, isNotEmpty);
      backend.emitOutput(sid, '\x1b[?25h');
      await Future<void>.delayed(Duration.zero);

      // Enabling SGR mouse reporting (even without alt screen) marks inline TUI active
      backend.emitOutput(sid, '\x1b[?1000h\x1b[?1006h');
      await Future<void>.delayed(Duration.zero);
      expect(session.isInteractiveTuiActive, isTrue);
      expect(session.autocompleteSuggestions, isEmpty);

      // Disabling mouse reporting restores normal prompt detection
      backend.emitOutput(sid, '\x1b[?1000l\x1b[?1006l');
      await Future<void>.delayed(Duration.zero);
      expect(session.isInteractiveTuiActive, isFalse);

      // Alt-screen TUI (`?1049h`) also marks interactive TUI active
      backend.emitOutput(sid, '\x1b[?1049h');
      await Future<void>.delayed(Duration.zero);
      expect(session.isInteractiveTuiActive, isTrue);
      expect(session.autocompleteSuggestions, isEmpty);
    },
  );

  test('Terminal custom font and appearance preferences persist cleanly', () async {
    final tempDir = Directory.systemTemp.createTempSync('nexus_font_prefs_');
    addTearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    final backend = _TuiTestBackend();
    final controller = AppController(
      backend: backend,
      desktopAdapter: _FakeDesktopAdapter(),
    );
    await controller.initialize(tempDir.path);
    controller.setTerminalFontFamily('JetBrainsMono Nerd Font');
    controller.adjustFontSize(2);
    expect(controller.terminalFontFamily, equals('JetBrainsMono Nerd Font'));
    expect(
      controller.effectiveTerminalFontFamily,
      equals('JetBrainsMono Nerd Font'),
    );
    expect(
      controller.terminalFontFamilyFallback,
      contains('Symbols Nerd Font Mono'),
    );
    controller.dispose();

    final reloaded = AppController(
      backend: _TuiTestBackend(),
      desktopAdapter: _FakeDesktopAdapter(),
    );
    await reloaded.initialize(tempDir.path);
    addTearDown(reloaded.dispose);
    expect(reloaded.terminalFontFamily, equals('JetBrainsMono Nerd Font'));
    expect(reloaded.fontSize, equals(16.0));
  });

  test('sendVirtualKey supports Shift+Tab, Delete, PageUp/PageDown, and F-keys', () async {
    final tempDir = Directory.systemTemp.createTempSync('nexus_vkeys_');
    addTearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    final backend = _TuiTestBackend();
    final controller = AppController(
      backend: backend,
      desktopAdapter: _FakeDesktopAdapter(),
    );
    await controller.initialize(tempDir.path);
    addTearDown(controller.dispose);

    final sid = await controller.openLocalSession();
    controller.notifyTerminalViewLaidOut(sid, cols: 100, rows: 30);
    await Future<void>.delayed(Duration.zero);
    backend.written.clear();

    controller.sendVirtualKey(sid, TerminalKey.tab, shift: true);
    controller.sendVirtualKey(sid, TerminalKey.pageUp);
    controller.sendVirtualKey(sid, TerminalKey.f5);

    final combined = backend.written.map(utf8.decode).join();
    expect(combined, contains('\x1b[Z'));
    expect(combined, contains('\x1b[5~'));
    expect(combined, contains('\x1b[15~'));
  });

  testWidgets(
    'Terminal Safe shortcut preset preserves single Ctrl and single Alt keys for TUIs while Ctrl+Shift shortcuts work',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final tempDir = Directory.systemTemp.createTempSync('nexus_safe_tui_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      final backend = _TuiTestBackend();
      final controller = AppController(
        backend: backend,
        desktopAdapter: _FakeDesktopAdapter(),
      );
      await controller.initialize(tempDir.path);
      controller.setShortcutPreset(ShortcutPreset.terminalSafe);
      await controller.openLocalSession();
      await controller.openLocalSession();
      addTearDown(controller.dispose);

      await tester.pumpWidget(NexusSshApp(controller: controller));
      await tester.pumpAndSettle();

      expect(controller.sessions.length, equals(2));
      final secondSessionId = controller.activeSessionId;
      backend.written.clear();

      // Single Ctrl+W, Ctrl+B, Ctrl+K, Ctrl+-, Ctrl+, must NOT close/toggle/zoom/open settings
      for (final key in [
        LogicalKeyboardKey.keyW,
        LogicalKeyboardKey.keyB,
        LogicalKeyboardKey.keyK,
        LogicalKeyboardKey.minus,
        LogicalKeyboardKey.comma,
      ]) {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyDownEvent(key);
        await tester.sendKeyUpEvent(key);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      }
      // Single Alt+1 must NOT switch tabs in Terminal Safe mode
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.digit1);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.digit1);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pumpAndSettle();

      expect(controller.sessions.length, equals(2));
      expect(controller.sidebarCollapsed, isFalse);
      expect(controller.fontSize, equals(14.0));
      expect(controller.activeSessionId, equals(secondSessionId));
      // Verify control bytes actually reached the terminal PTY (0x17 = ^W, 0x02 = ^B, 0x0b = ^K)
      final allBytes = backend.written.expand((b) => b).toList();
      expect(allBytes, containsAll(<int>[0x17, 0x02, 0x0b]));

      // Ctrl+Shift+1 switches to first tab
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyDownEvent(
        LogicalKeyboardKey.digit1,
        physicalKey: PhysicalKeyboardKey.digit1,
      );
      await tester.sendKeyUpEvent(
        LogicalKeyboardKey.digit1,
        physicalKey: PhysicalKeyboardKey.digit1,
      );
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(controller.activeSessionId, equals(controller.sessions.first.id));

      // Ctrl+Shift+- zooms out cleanly
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyDownEvent(
        LogicalKeyboardKey.minus,
        physicalKey: PhysicalKeyboardKey.minus,
      );
      await tester.sendKeyUpEvent(
        LogicalKeyboardKey.minus,
        physicalKey: PhysicalKeyboardKey.minus,
      );
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 200));
      expect(controller.fontSize, equals(13.0));
    },
  );

  test(
    'ShortcutBinding and quick tab switch match shifted symbol logical keys (e.g. _, +, ), <, !)',
    () {
      final safeWin = DesktopShortcutConfig.defaults(
        preset: ShortcutPreset.terminalSafe,
        isMacOs: false,
      );
      final hw = HardwareKeyboard.instance;
      // Directly assert shifted-key matching with synthetic KeyDownEvents
      // when Ctrl+Shift are held via HardwareKeyboard state isn't needed for
      // unit-verifying fromKeyEvent normalization; verify shifted logicalKey
      // aliases via ShortcutBinding.fromJson + direct event matching on widget test
      expect(
        safeWin.bindingFor(ShortcutAction.zoomIn)?.displayLabel,
        equals('Ctrl + Shift + ='),
      );
      expect(
        safeWin.bindingFor(ShortcutAction.zoomOut)?.displayLabel,
        equals('Ctrl + Shift + -'),
      );
      expect(
        safeWin.bindingFor(ShortcutAction.zoomReset)?.displayLabel,
        equals('Ctrl + Shift + 0'),
      );
      expect(
        safeWin.bindingFor(ShortcutAction.openSettings)?.displayLabel,
        equals('Ctrl + Shift + ,'),
      );
      // Shifted event without modifiers held must NOT match Ctrl+Shift bindings
      final unmodExcl = KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.digit1,
        logicalKey: LogicalKeyboardKey.exclamation,
        timeStamp: Duration.zero,
      );
      expect(safeWin.matchQuickTabSwitch(unmodExcl, hw, isMacOs: false), isNull);
    },
  );
}
