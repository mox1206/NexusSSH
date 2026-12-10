import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_ssh/main.dart';
import 'package:nexus_ssh/src/models/ssh_models.dart';
import 'package:nexus_ssh/src/rust/ssh_bridge.dart';
import 'package:nexus_ssh/src/state/app_controller.dart';
import 'package:nexus_ssh/src/terminal/command_autocomplete.dart';
import 'package:nexus_ssh/src/terminal/working_directory_tracker.dart';

class _RestoreTestBackend implements SshBackend {
  final _outCtrl = StreamController<SessionOutputChunk>.broadcast();
  final _statusCtrl = StreamController<SessionStatusEvent>.broadcast();

  final List<HostProfile> hosts = [
    const HostProfile(
      id: 'host-a',
      name: 'Prod API',
      host: '10.0.1.10',
      username: 'ubuntu',
      password: 'super-secret-password',
      hasPassword: true,
    ),
    const HostProfile(
      id: 'host-b',
      name: 'Build Node',
      host: '10.0.1.20',
      username: 'ops',
      password: 'another-secret-password',
      hasPassword: true,
    ),
  ];

  final List<({String sessionId, String hostId})> sshConnectCalls = [];
  final List<({String sessionId, String program, String cwd})> localConnectCalls =
      [];
  final List<({String sessionId, String data})> writtenInputs = [];
  final List<({String sessionId, String path})> sftpListCalls = [];
  final Set<String> failingSftpPaths = {};

  AppLockConfig appLock = const AppLockConfig();
  String appLockPin = '';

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

  @override
  Future<List<HostProfile>> init(String dataDir) async => List.of(hosts);

  @override
  Future<List<HostProfile>> listHosts() async => List.of(hosts);

  @override
  Future<HostProfile> upsertHost(HostProfile profile) async {
    hosts.removeWhere((h) => h.id == profile.id);
    hosts.add(profile);
    return profile;
  }

  @override
  Future<bool> deleteHost(String hostId) async {
    hosts.removeWhere((h) => h.id == hostId);
    return true;
  }

  @override
  Future<List<SnippetItem>> listSnippets() async => const [];

  @override
  Future<SnippetItem> upsertSnippet(SnippetItem snippet) async => snippet;

  @override
  Future<bool> deleteSnippet(String snippetId) async => true;

  @override
  Future<bool> respondHostKey({
    required String requestId,
    required bool accept,
    bool persist = true,
  }) async => true;

  @override
  Future<List<KnownHostEntry>> listKnownHosts() async => const [];

  @override
  Future<bool> deleteKnownHost(String hostKey) async => true;

  @override
  Future<AppLockConfig> getAppLockConfig() async => appLock;

  @override
  Future<AppLockConfig> setAppLockPasscode({
    required String passcode,
    required bool biometricsEnabled,
    required bool lockOnStartup,
    required int autoLockMinutes,
  }) async {
    appLockPin = passcode;
    appLock = AppLockConfig(
      enabled: true,
      biometricsEnabled: biometricsEnabled,
      lockOnStartup: lockOnStartup,
      autoLockMinutes: autoLockMinutes,
      hasPasscode: true,
    );
    return appLock;
  }

  @override
  Future<bool> verifyAppLockPasscode(String passcode) async =>
      appLock.enabled && passcode == appLockPin;

  @override
  Future<AppLockConfig> updateAppLockSettings({
    required bool biometricsEnabled,
    required bool lockOnStartup,
    required int autoLockMinutes,
  }) async {
    appLock = AppLockConfig(
      enabled: appLock.enabled,
      biometricsEnabled: biometricsEnabled,
      lockOnStartup: lockOnStartup,
      autoLockMinutes: autoLockMinutes,
      hasPasscode: appLock.hasPasscode,
    );
    return appLock;
  }

  @override
  Future<AppLockConfig> disableAppLock({
    String currentPasscode = '',
    bool bypassVerified = false,
  }) async {
    appLock = const AppLockConfig();
    appLockPin = '';
    return appLock;
  }

  @override
  Future<WebDavConfig> getWebDavConfig() async => const WebDavConfig();

  @override
  Future<WebDavConfig> saveWebDavConfig(WebDavConfig config) async => config;

  @override
  Future<ConnectionTestResult> testWebDav(WebDavConfig config) async =>
      const ConnectionTestResult(ok: true, latencyMs: 1, message: 'ok');

  @override
  Future<WebDavSyncResult> syncWebDav({
    WebDavConfig? config,
    SyncMode mode = SyncMode.merge,
    bool background = false,
  }) => throw UnimplementedError();

  @override
  Future<QuickConnectTarget> parseQuickConnect(String expr) =>
      throw UnimplementedError();

  @override
  Future<KeyInspectionResult> inspectPrivateKey({
    String pemContent = '',
    String filePath = '',
    String passphrase = '',
  }) => throw UnimplementedError();

  @override
  Future<List<DiscoveredSshKey>> discoverLocalKeys() async => const [];

  @override
  Future<ConnectionTestResult> testConnection(
    HostProfile profile, {
    int timeoutSecs = 10,
  }) async => const ConnectionTestResult(ok: true, latencyMs: 1, message: 'ok');

  @override
  Future<void> connectSession({
    required String sessionId,
    required HostProfile profile,
    required int cols,
    required int rows,
  }) async {
    sshConnectCalls.add((sessionId: sessionId, hostId: profile.id));
    _statusCtrl.add(
      SessionStatusEvent(
        sessionId: sessionId,
        phase: SessionPhase.connected,
        authUsed: 'password',
        latencyMs: 12,
        message: 'connected',
      ),
    );
  }

  @override
  Future<List<LocalShellOption>> listLocalShells() async => const [
    LocalShellOption(
      id: 'pwsh',
      name: 'PowerShell 7',
      program: 'pwsh.exe',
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
    localConnectCalls.add((
      sessionId: sessionId,
      program: shellProgram,
      cwd: cwd,
    ));
    _statusCtrl.add(
      SessionStatusEvent(
        sessionId: sessionId,
        phase: SessionPhase.connected,
        authUsed: 'local-pty',
        latencyMs: 0,
        message: 'connected',
      ),
    );
    return 'PowerShell 7';
  }

  @override
  void writeSession(String sessionId, Uint8List data) {
    final text = utf8.decode(data, allowMalformed: true);
    writtenInputs.add((sessionId: sessionId, data: text));
  }

  @override
  bool fillSudoPassword(String sessionId) => false;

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
  void prepareShutdown() {}

  @override
  Future<SftpDirListing> sftpListDir(
    String sessionId, {
    String path = '',
  }) async {
    sftpListCalls.add((sessionId: sessionId, path: path));
    if (failingSftpPaths.contains(path)) {
      throw Exception('Permission denied: $path');
    }
    final resolved = path.isEmpty || path == '~'
        ? '/home/ubuntu'
        : (path.startsWith('~/')
              ? '/home/ubuntu/${path.substring(2)}'
              : path);
    return SftpDirListing(
      currentPath: resolved,
      entries: const [
        SftpEntry(
          name: 'app.conf',
          path: '/var/log/nginx/app.conf',
          kind: 'file',
          size: 512,
          permissionsOctal: 0x1a4,
          permissionsRwx: '-rw-r--r--',
        ),
      ],
    );
  }

  @override
  Future<void> sftpMkdir(String sessionId, String path) async {}

  @override
  Future<void> sftpRename(
    String sessionId,
    String oldPath,
    String newPath,
  ) async {}

  @override
  Future<void> sftpDelete(
    String sessionId,
    String path, {
    required bool isDir,
  }) async {}

  @override
  Future<void> sftpChmod(String sessionId, String path, int modeOctal) async {}

  @override
  Future<int> sftpDownload({
    required String sessionId,
    required String transferId,
    required String remotePath,
    required String localPath,
  }) async => 0;

  @override
  Future<int> sftpUpload({
    required String sessionId,
    required String transferId,
    required String localPath,
    required String remotePath,
  }) async => 0;

  @override
  Future<SftpTextFile> sftpReadText(
    String sessionId,
    String remotePath, {
    int maxBytes = 262144,
  }) async => SftpTextFile(
    path: remotePath,
    content: '',
    size: 0,
    truncated: false,
  );

  @override
  Future<int> sftpWriteText(
    String sessionId,
    String remotePath,
    String content, {
    bool createParents = false,
  }) async => 0;

  @override
  Future<SshExecResult> execCommand(
    String sessionId,
    String command, {
    int timeoutSecs = 30,
    int maxOutputBytes = 262144,
  }) async => const SshExecResult(
    stdout: '',
    stderr: '',
    exitCode: 0,
    timedOut: false,
    truncated: false,
  );

  @override
  Future<ServerMetrics> fetchServerMetrics(String sessionId) =>
      throw UnimplementedError();

  @override
  Future<List<String>> fetchRemoteHistory(
    String sessionId, {
    int maxEntries = 250,
  }) async => const [];

  @override
  void dispose() {
    _outCtrl.close();
    _statusCtrl.close();
  }
}

void main() {
  test(
    'WorkingDirectoryTracker parses OSC 7, titles, prompts, cd commands, and builds safe restore cd without clear',
    () {
      expect(
        WorkingDirectoryTracker.parseOscDirectory(
          'file://prod-01/var/log/my%20app',
        ),
        equals('/var/log/my app'),
      );
      expect(
        WorkingDirectoryTracker.parseOscDirectory(
          'file://PC/D:/code/nexus_ssh',
          isWindowsLocal: true,
        ),
        equals(r'D:\code\nexus_ssh'),
      );
      expect(
        WorkingDirectoryTracker.parseFromTitle(
          'ubuntu@prod-01: /etc/nginx/sites-enabled',
          isLocal: false,
        ),
        equals('/etc/nginx/sites-enabled'),
      );
      expect(
        WorkingDirectoryTracker.parseFromPromptLine(
          'ubuntu@prod-01:~/services/api\$ ',
          isLocal: false,
          shellKind: AutocompleteShellKind.linuxPosix,
        ),
        equals('~/services/api'),
      );
      expect(
        WorkingDirectoryTracker.parseFromPromptLine(
          r'PS D:\work\project> ',
          isLocal: true,
          shellKind: AutocompleteShellKind.powershell,
          isWindowsLocal: true,
        ),
        equals(r'D:\work\project'),
      );
      expect(
        WorkingDirectoryTracker.applyCdCommand(
          currentDir: '/var/log',
          command: 'cd nginx/access',
          isLocal: false,
          shellKind: AutocompleteShellKind.linuxPosix,
        ),
        equals('/var/log/nginx/access'),
      );
      expect(
        WorkingDirectoryTracker.applyCdCommand(
          currentDir: '/var/log/nginx',
          command: 'cd ..',
          isLocal: false,
          shellKind: AutocompleteShellKind.linuxPosix,
        ),
        equals('/var/log'),
      );
      expect(
        WorkingDirectoryTracker.applyCdCommand(
          currentDir: '/var/log',
          command: 'cd /tmp && rm -rf x',
          isLocal: false,
          shellKind: AutocompleteShellKind.linuxPosix,
        ),
        isNull,
      );

      final cdAbs = WorkingDirectoryTracker.buildRemoteRestoreCdCommand(
        "/var/www/it's here",
      );
      expect(cdAbs, equals("cd -- '/var/www/it'\\''s here'"));
      expect(cdAbs!.contains('clear'), isFalse);

      final cdHome = WorkingDirectoryTracker.buildRemoteRestoreCdCommand(
        '~/projects/my app',
      );
      expect(cdHome, equals('cd -- "\$HOME"/\'projects/my app\''));
      expect(cdHome!.contains('clear'), isFalse);

      expect(WorkingDirectoryTracker.buildRemoteRestoreCdCommand('~'), isNull);
    },
  );

  test(
    'Sessions and working directories persist on exit and lazy-restore with first tab active',
    () async {
      final tempDir = Directory.systemTemp.createTempSync('nexus_restore_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      final backend1 = _RestoreTestBackend();
      final ctrl1 = AppController(backend: backend1);
      await ctrl1.initialize(tempDir.path);

      final sid1 = await ctrl1.openSession(ctrl1.allHosts[0]);
      final sid2 = await ctrl1.openSession(ctrl1.allHosts[1]);
      final localId = await ctrl1.openLocalSession(
        shell: ctrl1.localShells.first,
        cwd: r'D:\work\demo',
      );
      await Future<void>.delayed(const Duration(milliseconds: 160));

      // Update working directories via OSC 7 and shell prompt
      backend1.emitOutput(sid1, '\x1b]7;file://prod/var/log/nginx\x07');
      backend1.emitOutput(sid2, 'ops@build:~/deploy/app\$ ');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Select tab #2 before exit to confirm restore still defaults to tab #1
      ctrl1.selectSession(sid2);
      expect(ctrl1.sessions[0].workingDirectory, equals('/var/log/nginx'));
      expect(ctrl1.sessions[1].workingDirectory, equals('~/deploy/app'));
      expect(ctrl1.sessions[2].workingDirectory, equals(r'D:\work\demo'));
      expect(localId, isNotEmpty);

      // Simulate exit / update restart
      ctrl1.exitApplication();

      final snapshotFile = File(
        '${tempDir.path}${Platform.pathSeparator}workspace_sessions_v1.json',
      );
      expect(snapshotFile.existsSync(), isTrue);
      final rawJson = snapshotFile.readAsStringSync();
      // Never persist credentials or SFTP paths
      expect(rawJson.contains('super-secret-password'), isFalse);
      expect(rawJson.contains('another-secret-password'), isFalse);
      ctrl1.dispose();

      // Reopen app with a fresh controller
      final backend2 = _RestoreTestBackend();
      final ctrl2 = AppController(backend: backend2);
      addTearDown(ctrl2.dispose);
      await ctrl2.initialize(tempDir.path);
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // All 3 tabs restored in order; tab 0 is active and ONLY tab 0 connected
      expect(ctrl2.sessions.length, equals(3));
      expect(ctrl2.activeSessionId, equals(ctrl2.sessions[0].id));
      expect(ctrl2.sessions[0].pendingLazyConnect, isFalse);
      expect(ctrl2.sessions[1].pendingLazyConnect, isTrue);
      expect(ctrl2.sessions[2].pendingLazyConnect, isTrue);
      expect(backend2.sshConnectCalls.length, equals(1));
      expect(backend2.sshConnectCalls.single.hostId, equals('host-a'));
      expect(backend2.localConnectCalls, isEmpty);

      // Once tab 0 receives its initial shell prompt, it sends `cd` (without `clear`)
      backend2.emitOutput(ctrl2.sessions[0].id, 'ubuntu@prod:~\$ ');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(
        backend2.writtenInputs.any(
          (w) =>
              w.sessionId == ctrl2.sessions[0].id &&
              w.data == "cd -- '/var/log/nginx'\r",
        ),
        isTrue,
      );
      expect(
        backend2.writtenInputs.any((w) => w.data.contains('clear')),
        isFalse,
      );

      // Switching to lazy tab #2 triggers SSH connect & restores ~/deploy/app
      ctrl2.selectSession(ctrl2.sessions[1].id);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(backend2.sshConnectCalls.length, equals(2));
      expect(backend2.sshConnectCalls.last.hostId, equals('host-b'));
      backend2.emitOutput(ctrl2.sessions[1].id, 'ops@build:~\$ ');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(
        backend2.writtenInputs.any(
          (w) =>
              w.sessionId == ctrl2.sessions[1].id &&
              w.data == 'cd -- "\$HOME"/\'deploy/app\'\r',
        ),
        isTrue,
      );

      // Switching to lazy tab #3 spawns local shell in saved cwd
      ctrl2.selectSession(ctrl2.sessions[2].id);
      await Future<void>.delayed(const Duration(milliseconds: 160));
      expect(backend2.localConnectCalls.length, equals(1));
      expect(backend2.localConnectCalls.single.cwd, equals(r'D:\work\demo'));
    },
  );

  test(
    'App Lock defers auto-connecting the first restored tab until unlocked',
    () async {
      final tempDir = Directory.systemTemp.createTempSync('nexus_lock_restore_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      final backend1 = _RestoreTestBackend();
      final ctrl1 = AppController(backend: backend1);
      await ctrl1.initialize(tempDir.path);
      await ctrl1.openSession(ctrl1.allHosts[0]);
      await ctrl1.openSession(ctrl1.allHosts[1]);
      ctrl1.exitApplication();
      ctrl1.dispose();

      final backend2 = _RestoreTestBackend();
      await backend2.setAppLockPasscode(
        passcode: '1234',
        biometricsEnabled: false,
        lockOnStartup: true,
        autoLockMinutes: 5,
      );
      final ctrl2 = AppController(backend: backend2);
      addTearDown(ctrl2.dispose);
      await ctrl2.initialize(tempDir.path);
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // Locked: tabs are restored, first tab is selected, but ZERO connections started
      expect(ctrl2.isAppLocked, isTrue);
      expect(ctrl2.sessions.length, equals(2));
      expect(ctrl2.activeSessionId, equals(ctrl2.sessions[0].id));
      expect(ctrl2.sessions[0].pendingLazyConnect, isTrue);
      expect(backend2.sshConnectCalls, isEmpty);

      // Unlocking immediately connects ONLY the first tab; second remains lazy
      final unlocked = await ctrl2.unlockWithPasscode('1234');
      expect(unlocked, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(backend2.sshConnectCalls.length, equals(1));
      expect(backend2.sshConnectCalls.single.hostId, equals('host-a'));
      expect(ctrl2.sessions[0].pendingLazyConnect, isFalse);
      expect(ctrl2.sessions[1].pendingLazyConnect, isTrue);
    },
  );

  testWidgets(
    'SFTP panel automatically opens at the active terminal working directory and falls back to home on error',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final backend = _RestoreTestBackend();
      final controller = AppController(backend: backend);
      await controller.initialize('');
      addTearDown(controller.dispose);

      await tester.pumpWidget(NexusSshApp(controller: controller));
      await tester.pumpAndSettle();

      final sid = await controller.openSession(controller.allHosts[0]);
      await tester.pumpAndSettle();

      // Terminal moves into /var/log/nginx
      backend.emitOutput(sid, 'ubuntu@prod:/var/log/nginx\$ ');
      await tester.pump();
      expect(controller.activeSession!.workingDirectory, '/var/log/nginx');

      // Open SFTP drawer -> immediately loads /var/log/nginx instead of home
      await tester.tap(find.byTooltip('SFTP 文件管理'));
      await tester.pumpAndSettle();
      expect(backend.sftpListCalls.last.path, equals('/var/log/nginx'));
      expect(find.text('/var/log/nginx'), findsOneWidget);

      // Close drawer, cd in terminal to ~/projects/api, reopen SFTP -> loads ~/projects/api
      await tester.tap(find.byTooltip('收起面板'));
      await tester.pumpAndSettle();
      backend.emitOutput(sid, '\r\nubuntu@prod:~/projects/api\$ ');
      await tester.pump();

      await tester.tap(find.byTooltip('SFTP 文件管理'));
      await tester.pumpAndSettle();
      expect(backend.sftpListCalls.last.path, equals('~/projects/api'));
      expect(find.text('/home/ubuntu/projects/api'), findsOneWidget);

      // Close drawer, cd to unreadable /root, reopen SFTP -> falls back cleanly to home
      await tester.tap(find.byTooltip('收起面板'));
      await tester.pumpAndSettle();
      backend.failingSftpPaths.add('/root');
      backend.emitOutput(sid, '\r\nroot@prod:/root# ');
      await tester.pump();

      await tester.tap(find.byTooltip('SFTP 文件管理'));
      await tester.pumpAndSettle();
      expect(
        backend.sftpListCalls
            .skip(backend.sftpListCalls.length - 2)
            .map((c) => c.path)
            .toList(),
        equals(['/root', '']),
      );
      expect(find.text('/home/ubuntu'), findsOneWidget);
    },
  );
}
