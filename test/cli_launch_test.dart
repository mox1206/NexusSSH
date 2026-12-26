import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_ssh/src/desktop/desktop_context_menu_service.dart';
import 'package:nexus_ssh/src/desktop/desktop_launch_request.dart';
import 'package:nexus_ssh/src/models/ssh_models.dart';
import 'package:nexus_ssh/src/rust/ssh_bridge.dart';
import 'package:nexus_ssh/src/state/app_controller.dart';
import 'package:nexus_ssh/src/terminal/command_autocomplete.dart';

class _CliMockContextMenuService implements DesktopContextMenuService {
  void Function(DesktopLaunchRequest request)? _launchHandler;

  @override
  bool get isSupported => true;

  @override
  String get platformHint => '';

  @override
  Future<bool> isEnabled() async => false;

  @override
  Future<bool> setEnabled(bool enabled) async => enabled;

  @override
  void setExternalOpenLocalHandler(void Function(String cwd)? handler) {}

  @override
  void setExternalLaunchHandler(
    void Function(DesktopLaunchRequest request)? handler,
  ) {
    _launchHandler = handler;
  }

  void forwardArgs(List<String> args) {
    final req = DesktopLaunchRequest.parseFromArgs(args);
    if (req != null) {
      _launchHandler?.call(req);
    }
  }

  @override
  void dispose() {
    _launchHandler = null;
  }
}

class _CliTestBackend implements SshBackend {
  final _outCtrl = StreamController<SessionOutputChunk>.broadcast();
  final _statusCtrl = StreamController<SessionStatusEvent>.broadcast();

  final List<HostProfile> hosts = [
    const HostProfile(
      id: 'host-prod',
      name: 'Prod API',
      host: '10.0.1.10',
      port: 22,
      username: 'ubuntu',
    ),
  ];

  final List<SnippetItem> snippets = [
    const SnippetItem(
      id: 'snip-restart',
      title: '重启服务',
      command: 'sudo systemctl restart nginx',
    ),
  ];

  final List<LocalShellOption> shells = const [
    LocalShellOption(
      id: 'pwsh',
      name: 'PowerShell 7',
      program: 'pwsh.exe',
      isDefault: true,
    ),
    LocalShellOption(
      id: 'cmd',
      name: '命令提示符 (CMD)',
      program: 'cmd.exe',
    ),
  ];

  final List<({String sessionId, String hostId, String initialCwd})>
      sshConnects = [];
  final List<({String sessionId, String program, String cwd})> localConnects =
      [];
  final List<({String sessionId, String data})> writes = [];

  AppLockConfig lockConfig = const AppLockConfig();
  String lockPin = '';

  @override
  Stream<SessionOutputChunk> get outputStream => _outCtrl.stream;

  @override
  Stream<SessionStatusEvent> get statusStream => _statusCtrl.stream;

  void emitOutput(String sessionId, String text) {
    _outCtrl.add(
      SessionOutputChunk(
        sessionId: sessionId,
        bytes: Uint8List.fromList(utf8.encode(text)),
      ),
    );
  }

  void emitDisconnected(String sessionId, DisconnectKind kind) {
    _statusCtrl.add(
      SessionStatusEvent(
        sessionId: sessionId,
        phase: SessionPhase.disconnected,
        message: 'exit',
        exitCode: 0,
        disconnectKind: kind,
      ),
    );
  }

  @override
  Future<List<HostProfile>> init(String dataDir) async => hosts;

  @override
  Future<List<HostProfile>> listHosts() async => hosts;

  @override
  Future<List<SnippetItem>> listSnippets() async => snippets;

  @override
  Future<List<LocalShellOption>> listLocalShells() async => shells;

  @override
  Future<WebDavConfig> getWebDavConfig() async => const WebDavConfig();

  @override
  Future<AppLockConfig> getAppLockConfig() async => lockConfig;

  @override
  Future<AppLockConfig> setAppLockPasscode({
    required String passcode,
    required bool biometricsEnabled,
    required bool lockOnStartup,
    required int autoLockMinutes,
  }) async {
    lockPin = passcode;
    lockConfig = AppLockConfig(
      enabled: true,
      biometricsEnabled: biometricsEnabled,
      lockOnStartup: lockOnStartup,
      autoLockMinutes: autoLockMinutes,
    );
    return lockConfig;
  }

  @override
  Future<bool> verifyAppLockPasscode(String passcode) async =>
      passcode == lockPin;

  @override
  Future<QuickConnectTarget> parseQuickConnect(String expr) async {
    final parts = expr.split('@');
    if (parts.length == 2) {
      return QuickConnectTarget(
        username: parts[0],
        host: parts[1],
        port: 22,
        displayName: expr,
      );
    }
    throw Exception('invalid quick connect');
  }

  @override
  Future<void> connectSession({
    required String sessionId,
    required HostProfile profile,
    required int cols,
    required int rows,
    String initialCwd = '',
  }) async {
    sshConnects.add((
      sessionId: sessionId,
      hostId: profile.id,
      initialCwd: initialCwd,
    ));
    _statusCtrl.add(
      SessionStatusEvent(
        sessionId: sessionId,
        phase: SessionPhase.connected,
        authUsed: 'password',
        latencyMs: 5,
        message: 'connected',
      ),
    );
  }

  @override
  Future<String> connectLocalSession({
    required String sessionId,
    String shellProgram = '',
    String cwd = '',
    required int cols,
    required int rows,
  }) async {
    localConnects.add((sessionId: sessionId, program: shellProgram, cwd: cwd));
    _statusCtrl.add(
      SessionStatusEvent(
        sessionId: sessionId,
        phase: SessionPhase.connected,
        authUsed: 'local-pty',
        latencyMs: 0,
        message: 'connected',
      ),
    );
    return shellProgram;
  }

  @override
  void writeSession(String sessionId, Uint8List data) {
    writes.add((sessionId: sessionId, data: utf8.decode(data)));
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
  void disconnectSession(String sessionId) {}

  @override
  Future<List<String>> fetchRemoteHistory(
    String sessionId, {
    int maxEntries = 250,
  }) async => const [];

  @override
  void prepareShutdown() {}

  @override
  void dispose() {
    _outCtrl.close();
    _statusCtrl.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('DesktopLaunchRequest parses SSH, local, script, snippet, and legacy flags', () {
    final r1 = DesktopLaunchRequest.parseFromArgs([
      '-H',
      'Prod API',
      '--',
      '/test/myshell.sh',
    ]);
    expect(r1?.host, equals('Prod API'));
    expect(r1?.command, equals('/test/myshell.sh'));
    expect(r1?.closeOnExit, isFalse);

    final r2 = DesktopLaunchRequest.parseFromArgs([
      '--host=Prod API',
      '--cwd=/srv/app',
      '--close-on-exit',
      '--',
      '/test/myshell.sh',
      '--env',
      'prod env',
    ]);
    expect(r2?.host, equals('Prod API'));
    expect(r2?.cwd, equals('/srv/app'));
    expect(r2?.closeOnExit, isTrue);
    expect(r2?.command, equals("/test/myshell.sh --env 'prod env'"));

    // Positional script path with its own flags directly after `-H <host>` without `--`
    final r3 = DesktopLaunchRequest.parseFromArgs([
      '-H',
      'Prod API',
      '/test/myshell.sh',
      '-v',
      '--env',
      'staging',
    ]);
    expect(r3?.host, equals('Prod API'));
    expect(r3?.command, equals('/test/myshell.sh -v --env staging'));

    // Multi-arg commands quote accurately per target shell (CMD vs PowerShell vs POSIX)
    final rWin = DesktopLaunchRequest.parseFromArgs([
      '--local',
      '--shell',
      'cmd',
      '--',
      'python',
      r'C:\My Scripts\run.py',
      "it's ok",
    ]);
    expect(
      rWin?.formatCommandForShell(AutocompleteShellKind.cmd),
      equals(r'''python "C:\My Scripts\run.py" "it's ok"'''),
    );
    expect(
      rWin?.formatCommandForShell(AutocompleteShellKind.powershell),
      equals(r"python 'C:\My Scripts\run.py' 'it''s ok'"),
    );
    expect(
      rWin?.formatCommandForShell(AutocompleteShellKind.linuxPosix),
      equals(r"python 'C:\My Scripts\run.py' 'it'\''s ok'"),
    );

    final r4 = DesktopLaunchRequest.parseFromArgs([
      '--local',
      '--shell',
      'cmd',
      '--cwd',
      r'D:\work',
      '-c',
      'dir /b',
    ]);
    expect(r4?.openLocal, isTrue);
    expect(r4?.shell, equals('cmd'));
    expect(r4?.cwd, equals(r'D:\work'));
    expect(r4?.command, equals('dir /b'));

    final r5 = DesktopLaunchRequest.parseFromArgs([
      '--open-local',
      r'D:\projects',
    ]);
    expect(r5?.openLocal, isTrue);
    expect(r5?.cwd, equals(r'D:\projects'));

    final r6 = DesktopLaunchRequest.parseFromArgs([
      '-H',
      'Prod API',
      '--snippet',
      '重启服务',
    ]);
    expect(r6?.snippet, equals('重启服务'));

    // Reject control-character command injection
    final bad = DesktopLaunchRequest.parseFromArgs([
      '-H',
      'Prod API',
      '-c',
      '/test/a.sh\nrm -rf /',
    ]);
    expect(bad?.command, isNull);
  });

  test(
    'Cold & warm CLI launches open target SSH/local sessions and run startup commands on ready prompt',
    () async {
      final tempDir = Directory.systemTemp.createTempSync('nexus_cli_launch_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      final backend = _CliTestBackend();
      final ctxMenu = _CliMockContextMenuService();
      final controller = AppController(
        backend: backend,
        contextMenuService: ctxMenu,
        startupCommandFallbackDelay: const Duration(milliseconds: 80),
      );
      addTearDown(controller.dispose);

      // 1. Cold start: `-H "Prod API" --cwd /srv/app -- /test/myshell.sh`
      final coldReq = DesktopLaunchRequest.parseFromArgs([
        '-H',
        'Prod API',
        '--cwd',
        '/srv/app',
        '--',
        '/test/myshell.sh',
      ]);
      await controller.initialize(tempDir.path, initialLaunchRequest: coldReq);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(backend.sshConnects.length, equals(1));
      expect(backend.sshConnects.single.hostId, equals('host-prod'));
      expect(backend.sshConnects.single.initialCwd, equals('/srv/app'));

      final sid1 = controller.sessions.first.id;
      // Mode B: sends command with Enter once the interactive prompt is ready
      backend.emitOutput(sid1, 'ubuntu@prod:/srv/app\$ ');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(
        backend.writes.any(
          (w) => w.sessionId == sid1 && w.data == '/test/myshell.sh\r',
        ),
        isTrue,
      );

      // 2. Warm single-instance launch with `--close-on-exit` & `--snippet`
      ctxMenu.forwardArgs([
        '-H',
        'Prod API',
        '--snippet',
        '重启服务',
        '--close-on-exit',
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(controller.sessions.length, equals(2));
      final sid2 = controller.activeSessionId!;
      backend.emitOutput(sid2, 'ubuntu@prod:~\$ ');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(
        backend.writes.any(
          (w) =>
              w.sessionId == sid2 &&
              w.data == 'sudo systemctl restart nginx; exit\r',
        ),
        isTrue,
      );

      // When the remote shell exits cleanly after `; exit`, the tab auto-closes
      backend.emitDisconnected(sid2, DisconnectKind.shellExited);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(controller.sessions.any((s) => s.id == sid2), isFalse);

      // 3. Warm launch of local CMD terminal with `--close-on-exit`
      ctxMenu.forwardArgs([
        '--local',
        '--shell',
        'cmd',
        '--cwd',
        r'D:\work',
        '--close-on-exit',
        '--',
        'echo ok',
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 160));
      expect(backend.localConnects.length, equals(1));
      expect(backend.localConnects.single.program, equals('cmd.exe'));
      expect(backend.localConnects.single.cwd, equals(r'D:\work'));
      final localSid = controller.activeSessionId!;
      backend.emitOutput(localSid, r'D:\work>');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(
        backend.writes.any(
          (w) => w.sessionId == localSid && w.data == 'echo ok & exit\r',
        ),
        isTrue,
      );
    },
  );

  test(
    'CLI launch respects App Lock and defers execution until unlocked, and fallback timer handles custom prompts',
    () async {
      final tempDir = Directory.systemTemp.createTempSync('nexus_cli_lock_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      final backend = _CliTestBackend();
      await backend.setAppLockPasscode(
        passcode: '1234',
        biometricsEnabled: false,
        lockOnStartup: true,
        autoLockMinutes: 5,
      );
      final controller = AppController(
        backend: backend,
        startupCommandFallbackDelay: const Duration(milliseconds: 60),
      );
      addTearDown(controller.dispose);

      final req = DesktopLaunchRequest.parseFromArgs([
        '-H',
        'Prod API',
        '--',
        '/test/myshell.sh',
      ]);
      await controller.initialize(tempDir.path, initialLaunchRequest: req);
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // Locked: must not connect or execute yet
      expect(controller.isAppLocked, isTrue);
      expect(backend.sshConnects, isEmpty);

      // Unlocking immediately launches the deferred CLI request
      final unlocked = await controller.unlockWithPasscode('1234');
      expect(unlocked, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(backend.sshConnects.length, equals(1));

      // Custom prompt without standard `$#%>❯➜` ending still triggers after fallback delay
      final sid = controller.activeSessionId!;
      backend.emitOutput(sid, 'READY ');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(
        backend.writes.any(
          (w) => w.sessionId == sid && w.data == '/test/myshell.sh\r',
        ),
        isTrue,
      );
    },
  );
}
