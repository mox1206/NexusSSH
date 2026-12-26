import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_ssh/src/desktop/desktop_context_menu_service.dart';
import 'package:nexus_ssh/src/desktop/desktop_launch_request.dart';
import 'package:nexus_ssh/src/models/ssh_models.dart';
import 'package:nexus_ssh/src/rust/ssh_bridge.dart';
import 'package:nexus_ssh/src/state/app_controller.dart';
import 'package:nexus_ssh/src/ui/app_theme.dart';
import 'package:nexus_ssh/src/ui/settings_dialog.dart';

class _MockContextMenuService implements DesktopContextMenuService {
  bool enabledState = false;
  int setEnabledCalls = 0;
  void Function(String cwd)? _handler;
  void Function(DesktopLaunchRequest request)? _launchHandler;

  @override
  bool get isSupported => true;

  @override
  String get platformHint => '在 Windows 资源管理器右键直接打开本地终端';

  @override
  Future<bool> isEnabled() async => enabledState;

  @override
  Future<bool> setEnabled(bool enabled) async {
    setEnabledCalls++;
    enabledState = enabled;
    return enabledState;
  }

  @override
  void setExternalOpenLocalHandler(void Function(String cwd)? handler) {
    _handler = handler;
  }

  @override
  void setExternalLaunchHandler(
    void Function(DesktopLaunchRequest request)? handler,
  ) {
    _launchHandler = handler;
  }

  void simulateExternalOpenLocal(String rawCwd) {
    final cleaned = DesktopContextMenuService.sanitizeLaunchDirectory(rawCwd);
    if (cleaned != null) {
      _handler?.call(cleaned);
    }
  }

  void simulateExternalLaunch(DesktopLaunchRequest request) {
    _launchHandler?.call(request);
  }

  @override
  void dispose() {
    _handler = null;
    _launchHandler = null;
  }
}

class _ContextMenuTestBackend implements SshBackend {
  final _outCtrl = StreamController<SessionOutputChunk>.broadcast();
  final _statusCtrl = StreamController<SessionStatusEvent>.broadcast();

  final List<HostProfile> hosts = [
    const HostProfile(
      id: 'host-1',
      name: 'Prod Server',
      host: '10.0.2.10',
      username: 'ubuntu',
      password: 'mock-password',
      hasPassword: true,
    ),
  ];

  final List<String> sshConnectedHostIds = [];
  final List<({String sessionId, String cwd})> localConnectCalls = [];
  AppLockConfig appLock = const AppLockConfig();
  String appLockPin = '';

  @override
  Stream<SessionOutputChunk> get outputStream => _outCtrl.stream;

  @override
  Stream<SessionStatusEvent> get statusStream => _statusCtrl.stream;

  @override
  Future<List<HostProfile>> init(String dataDir) async => List.of(hosts);

  @override
  Future<List<HostProfile>> listHosts() async => List.of(hosts);

  @override
  Future<HostProfile> upsertHost(HostProfile profile) async => profile;

  @override
  Future<bool> deleteHost(String hostId) async => true;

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
  }) async => appLock;

  @override
  Future<AppLockConfig> disableAppLock({
    String currentPasscode = '',
    bool bypassVerified = false,
  }) async => const AppLockConfig();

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
    String initialCwd = '',
  }) async {
    sshConnectedHostIds.add(profile.id);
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
    localConnectCalls.add((sessionId: sessionId, cwd: cwd));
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
  void writeSession(String sessionId, Uint8List data) {}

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
  Future<SftpDirListing> sftpListDir(String sessionId, {String path = ''}) =>
      throw UnimplementedError();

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
  }) => throw UnimplementedError();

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
  }) => throw UnimplementedError();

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
    'DesktopContextMenuService parses --open-local CLI args and fixes Windows root-drive trailing quote quirk',
    () {
      expect(
        DesktopContextMenuService.parseOpenLocalCwdFromArgs([
          '--open-local',
          r'D:\Projects\nexus_ssh',
        ]),
        equals(r'D:\Projects\nexus_ssh'),
      );
      expect(
        DesktopContextMenuService.parseOpenLocalCwdFromArgs([
          r'--open-local=D:\My Projects\demo',
        ]),
        equals(r'D:\My Projects\demo'),
      );
      // Windows Explorer `"%V"` on `D:\` arrives as `D:"` from CommandLineToArgvW
      expect(
        DesktopContextMenuService.parseOpenLocalCwdFromArgs([
          '--open-local',
          'D:"',
        ]),
        equals(r'D:\'),
      );
      expect(
        DesktopContextMenuService.sanitizeLaunchDirectory('c:'),
        equals(r'C:\'),
      );
      expect(
        DesktopContextMenuService.sanitizeLaunchDirectory('/home/demo/my app'),
        equals('/home/demo/my app'),
      );
      expect(
        DesktopContextMenuService.sanitizeLaunchDirectory('bad\npath'),
        isNull,
      );
    },
  );

  test(
    'Cold and warm Explorer launches open local terminal at target directory while preserving lazy restored tabs and App Lock',
    () async {
      final tempDir = Directory.systemTemp.createTempSync('nexus_ctx_menu_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      // Seed a saved SSH session first
      final b1 = _ContextMenuTestBackend();
      final c1 = AppController(backend: b1);
      await c1.initialize(tempDir.path);
      await c1.openSession(c1.allHosts.first);
      c1.exitApplication();
      c1.dispose();

      // 1. Cold launch with --open-local keeps saved SSH tab lazy and opens local terminal directly
      final b2 = _ContextMenuTestBackend();
      final ctxSvc = _MockContextMenuService();
      final c2 = AppController(backend: b2, contextMenuService: ctxSvc);
      await c2.initialize(tempDir.path, initialLocalCwd: 'D:"');
      await Future<void>.delayed(const Duration(milliseconds: 160));

      expect(c2.sessions.length, equals(2));
      expect(c2.sessions[0].pendingLazyConnect, isTrue);
      expect(b2.sshConnectedHostIds, isEmpty);
      expect(c2.activeSession!.isLocal, isTrue);
      expect(b2.localConnectCalls.single.cwd, equals(r'D:\'));

      // 2. Warm single-instance IPC forwards another directory to the already-running instance
      ctxSvc.simulateExternalOpenLocal(r'F:\git\ssh');
      await Future<void>.delayed(const Duration(milliseconds: 160));
      expect(c2.sessions.length, equals(3));
      expect(b2.localConnectCalls.last.cwd, equals(r'F:\git\ssh'));
      c2.dispose();

      // 3. When App Lock is active, external launch waits until unlocked
      final b3 = _ContextMenuTestBackend();
      await b3.setAppLockPasscode(
        passcode: '4321',
        biometricsEnabled: false,
        lockOnStartup: true,
        autoLockMinutes: 5,
      );
      final ctxSvc3 = _MockContextMenuService();
      final c3 = AppController(backend: b3, contextMenuService: ctxSvc3);
      addTearDown(c3.dispose);
      await c3.initialize(tempDir.path, initialLocalCwd: r'D:\work\locked');
      await Future<void>.delayed(const Duration(milliseconds: 160));

      expect(c3.isAppLocked, isTrue);
      expect(b3.localConnectCalls, isEmpty);

      expect(await c3.unlockWithPasscode('4321'), isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 160));
      expect(b3.localConnectCalls.length, equals(1));
      expect(b3.localConnectCalls.single.cwd, equals(r'D:\work\locked'));
    },
  );

  testWidgets(
    'SettingsDialog General tab toggles Explorer context menu integration cleanly',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final backend = _ContextMenuTestBackend();
      final ctxSvc = _MockContextMenuService();
      final controller = AppController(
        backend: backend,
        contextMenuService: ctxSvc,
      );
      await controller.initialize('');
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: NexusTheme.dark(),
          home: Scaffold(
            body: Builder(
              builder: (ctx) => Center(
                child: FilledButton(
                  onPressed: () =>
                      SettingsDialog.show(ctx, controller: controller),
                  child: const Text('Open Settings'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Settings'));
      await tester.pumpAndSettle();

      expect(find.text('系统右键菜单集成'), findsOneWidget);
      expect(find.text('在资源管理器右键菜单中打开终端'), findsOneWidget);
      expect(controller.explorerContextMenuEnabled, isFalse);

      await tester.tap(find.text('在资源管理器右键菜单中打开终端'));
      await tester.pumpAndSettle();

      expect(controller.explorerContextMenuEnabled, isTrue);
      expect(ctxSvc.enabledState, isTrue);
      expect(ctxSvc.setEnabledCalls, equals(1));
      expect(find.textContaining('已添加到资源管理器右键菜单'), findsOneWidget);
    },
  );
}
