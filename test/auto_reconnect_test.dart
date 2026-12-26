import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_ssh/src/models/ssh_models.dart';
import 'package:nexus_ssh/src/rust/ssh_bridge.dart';
import 'package:nexus_ssh/src/state/app_controller.dart';
import 'package:nexus_ssh/src/ui/workspace_screen.dart';

class _AutoReconnectBackend implements SshBackend {
  final _outputCtrl = StreamController<SessionOutputChunk>.broadcast();
  final _statusCtrl = StreamController<SessionStatusEvent>.broadcast();

  final List<String> connectCalls = [];
  final List<String> disconnectCalls = [];
  void Function(String sessionId, int callIndex)? onConnect;
  void Function(String sessionId)? onDisconnect;

  @override
  Stream<SessionOutputChunk> get outputStream => _outputCtrl.stream;

  @override
  Stream<SessionStatusEvent> get statusStream => _statusCtrl.stream;

  void emitStatus(SessionStatusEvent event) {
    _statusCtrl.add(event);
  }

  @override
  Future<List<HostProfile>> init(String dataDir) async => const [];

  @override
  Future<List<HostProfile>> listHosts() async => const [];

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
  Future<AppLockConfig> getAppLockConfig() async => const AppLockConfig();

  @override
  Future<AppLockConfig> setAppLockPasscode({
    required String passcode,
    required bool biometricsEnabled,
    required bool lockOnStartup,
    required int autoLockMinutes,
  }) async => const AppLockConfig();

  @override
  Future<bool> verifyAppLockPasscode(String passcode) async => true;

  @override
  Future<AppLockConfig> updateAppLockSettings({
    required bool biometricsEnabled,
    required bool lockOnStartup,
    required int autoLockMinutes,
  }) async => const AppLockConfig();

  @override
  Future<AppLockConfig> disableAppLock({
    String currentPasscode = '',
    bool bypassVerified = false,
  }) async => const AppLockConfig();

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
  }) => throw UnimplementedError();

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
    connectCalls.add(sessionId);
    onConnect?.call(sessionId, connectCalls.length);
  }

  @override
  Future<List<LocalShellOption>> listLocalShells() async => const [];

  @override
  Future<String> connectLocalSession({
    required String sessionId,
    String shellProgram = '',
    String cwd = '',
    required int cols,
    required int rows,
  }) async => 'sh';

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
  void disconnectSession(String sessionId) {
    disconnectCalls.add(sessionId);
    onDisconnect?.call(sessionId);
  }

  @override
  void prepareShutdown() {}

  @override
  void dispose() {
    _outputCtrl.close();
    _statusCtrl.close();
  }
}

const _sampleHostA = HostProfile(
  id: 'host-a',
  name: 'Prod API',
  host: '10.0.1.10',
  username: 'ops',
  hasPassword: true,
);

const _sampleHostB = HostProfile(
  id: 'host-b',
  name: 'Staging Web',
  host: '10.0.1.20',
  username: 'ops',
  hasPassword: true,
);

void main() {
  test('SessionStatusEvent parses disconnect kind and error retryability', () {
    final disc = SessionStatusEvent.fromJson({
      'type': 'disconnected',
      'session_id': 's1',
      'reason': '连接心跳超时',
      'kind': 'network_or_server',
    });
    expect(disc.phase, SessionPhase.disconnected);
    expect(disc.disconnectKind, DisconnectKind.networkOrServer);

    final shellExit = SessionStatusEvent.fromJson({
      'type': 'disconnected',
      'session_id': 's1',
      'exit_code': 0,
      'reason': '远程会话已结束',
      'kind': 'shell_exited',
    });
    expect(shellExit.disconnectKind, DisconnectKind.shellExited);

    final authErr = SessionStatusEvent.fromJson({
      'type': 'error',
      'session_id': 's1',
      'message': '认证被拒绝',
      'retryable': false,
      'error_kind': 'authentication',
    });
    expect(authErr.phase, SessionPhase.error);
    expect(authErr.retryable, isFalse);
    expect(authErr.errorKind, ConnectErrorKind.authentication);

    final netErr = SessionStatusEvent.fromJson({
      'type': 'error',
      'session_id': 's1',
      'message': '连接超时',
      'retryable': true,
      'error_kind': 'network_or_server',
    });
    expect(netErr.retryable, isTrue);
    expect(netErr.errorKind, ConnectErrorKind.networkOrServer);
  });

  testWidgets(
    'User disconnect and clean shell exit keep tab without bottom reconnect banner',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final backend = _AutoReconnectBackend();
      backend.onDisconnect = (sid) {
        backend.emitStatus(
          SessionStatusEvent(
            sessionId: sid,
            phase: SessionPhase.disconnected,
            disconnectKind: DisconnectKind.userInitiated,
            message: '已主动断开连接',
          ),
        );
      };

      final controller = AppController(
        backend: backend,
        autoReconnectBackoff: const [
          Duration(milliseconds: 20),
          Duration(milliseconds: 20),
          Duration(milliseconds: 20),
          Duration(milliseconds: 20),
          Duration(milliseconds: 20),
        ],
        autoReconnectTickInterval: const Duration(milliseconds: 20),
      );
      addTearDown(controller.dispose);
      await controller.initialize('');

      final sid = await controller.openSession(_sampleHostA);
      backend.emitStatus(
        SessionStatusEvent(
          sessionId: sid,
          phase: SessionPhase.connected,
          message: '已连接',
        ),
      );

      await tester.pumpWidget(
        MaterialApp(home: WorkspaceScreen(controller: controller)),
      );
      await tester.pumpAndSettle();

      // 1. User clicks disconnect -> stays on tab, no auto-reconnect, no bottom banner
      controller.disconnectSession(sid);
      await tester.pump(const Duration(milliseconds: 100));

      final session = controller.sessions.single;
      expect(session.phase, SessionPhase.disconnected);
      expect(session.autoReconnecting, isFalse);
      expect(session.showReconnectBanner, isFalse);
      expect(backend.connectCalls.length, 1);

      // Top bar still has '重连' button, but bottom floating banner is NOT shown
      expect(find.text('重连'), findsOneWidget);
      expect(find.text('SSH 会话已断开'), findsNothing);
      expect(find.text('已主动断开连接'), findsNothing);

      // 2. Manual reconnect from top bar works, then clean remote `exit` also suppresses banner
      await tester.tap(find.text('重连'));
      await tester.pump();
      expect(backend.connectCalls.length, 2);

      backend.emitStatus(
        SessionStatusEvent(
          sessionId: sid,
          phase: SessionPhase.connected,
          message: '已连接',
        ),
      );
      await tester.pump();

      backend.emitStatus(
        SessionStatusEvent(
          sessionId: sid,
          phase: SessionPhase.disconnected,
          exitCode: 0,
          disconnectKind: DisconnectKind.shellExited,
          message: '远程会话已结束',
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      expect(session.phase, SessionPhase.disconnected);
      expect(session.autoReconnecting, isFalse);
      expect(session.showReconnectBanner, isFalse);
      expect(backend.connectCalls.length, 2);
      expect(find.text('重连'), findsOneWidget);
      expect(find.text('SSH 会话已断开'), findsNothing);
    },
  );

  testWidgets(
    'Unexpected network disconnect retries up to 5 times then shows per-tab failure banner',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final backend = _AutoReconnectBackend();
      var retryFailCount = 0;

      final controller = AppController(
        backend: backend,
        autoReconnectBackoff: const [
          Duration(milliseconds: 30),
          Duration(milliseconds: 30),
          Duration(milliseconds: 30),
          Duration(milliseconds: 30),
          Duration(milliseconds: 30),
        ],
        autoReconnectTickInterval: const Duration(milliseconds: 15),
      );
      addTearDown(controller.dispose);
      await controller.initialize('');

      final sidA = await controller.openSession(_sampleHostA);
      backend.emitStatus(
        SessionStatusEvent(
          sessionId: sidA,
          phase: SessionPhase.connected,
          message: '已连接',
        ),
      );
      final sidB = await controller.openSession(_sampleHostB);
      backend.emitStatus(
        SessionStatusEvent(
          sessionId: sidB,
          phase: SessionPhase.connected,
          message: '已连接',
        ),
      );
      // Focus Tab A
      controller.selectSession(sidA);

      backend.onConnect = (sid, _) {
        if (sid != sidA) return;
        retryFailCount++;
        final attemptNum = retryFailCount;
        scheduleMicrotask(() {
          backend.emitStatus(
            SessionStatusEvent(
              sessionId: sid,
              phase: SessionPhase.error,
              retryable: true,
              errorKind: ConnectErrorKind.networkOrServer,
              message: '网络连接超时（第 $attemptNum 次）',
            ),
          );
        });
      };

      await tester.pumpWidget(
        MaterialApp(home: WorkspaceScreen(controller: controller)),
      );
      await tester.pumpAndSettle();

      // Trigger network drop on Tab A
      backend.emitStatus(
        SessionStatusEvent(
          sessionId: sidA,
          phase: SessionPhase.disconnected,
          disconnectKind: DisconnectKind.networkOrServer,
          message: '连接心跳超时（服务器可能已关机或网络中断）',
        ),
      );
      await tester.pump();
      await tester.pump();

      final sessionA = controller.sessions.firstWhere((s) => s.id == sidA);
      expect(sessionA.autoReconnecting, isTrue);
      expect(sessionA.autoReconnectAttempt, 1);
      expect(sessionA.phase, SessionPhase.connecting);
      expect(find.text('立即重试'), findsOneWidget);
      expect(find.text('取消'), findsOneWidget);

      // Wait for all 5 retry attempts to run and fail
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 35));
      }

      // 1 initial connect (A) + 1 initial connect (B) + 5 auto-retries (A) = 7 total
      expect(backend.connectCalls.where((id) => id == sidA).length, 6);
      expect(sessionA.autoReconnecting, isFalse);
      expect(sessionA.autoReconnectExhausted, isTrue);
      expect(sessionA.phase, SessionPhase.error);
      expect(sessionA.showReconnectBanner, isTrue);

      // Banner displays 5-retry failure summary, last error reason, and retry button
      expect(find.text('连接已断开（已自动重试 5 次）'), findsOneWidget);
      expect(find.text('网络连接超时（第 5 次）'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);

      // Switching to Tab B hides Tab A's banner (per-tab isolation)
      controller.selectSession(sidB);
      await tester.pumpAndSettle();
      expect(find.text('连接已断开（已自动重试 5 次）'), findsNothing);

      // Switching back to Tab A restores Tab A's banner
      controller.selectSession(sidA);
      await tester.pumpAndSettle();
      expect(find.text('连接已断开（已自动重试 5 次）'), findsOneWidget);
    },
  );

  test(
    'Auto-reconnect recovers cleanly on retry success and resets retry counter',
    () async {
      final backend = _AutoReconnectBackend();
      var attemptSeen = 0;
      backend.onConnect = (sid, _) {
        attemptSeen++;
        if (attemptSeen == 1) return;
        scheduleMicrotask(() {
          if (attemptSeen == 2) {
            backend.emitStatus(
              SessionStatusEvent(
                sessionId: sid,
                phase: SessionPhase.error,
                retryable: true,
                errorKind: ConnectErrorKind.networkOrServer,
                message: '服务器正在重启',
              ),
            );
          } else {
            backend.emitStatus(
              SessionStatusEvent(
                sessionId: sid,
                phase: SessionPhase.connected,
                message: '已连接',
              ),
            );
          }
        });
      };

      final controller = AppController(
        backend: backend,
        autoReconnectBackoff: const [
          Duration(milliseconds: 10),
          Duration(milliseconds: 10),
          Duration(milliseconds: 10),
          Duration(milliseconds: 10),
          Duration(milliseconds: 10),
        ],
        autoReconnectTickInterval: const Duration(milliseconds: 10),
      );
      addTearDown(controller.dispose);
      await controller.initialize('');

      final sid = await controller.openSession(_sampleHostA);
      backend.emitStatus(
        SessionStatusEvent(
          sessionId: sid,
          phase: SessionPhase.connected,
          message: '已连接',
        ),
      );

      backend.emitStatus(
        SessionStatusEvent(
          sessionId: sid,
          phase: SessionPhase.disconnected,
          disconnectKind: DisconnectKind.networkOrServer,
          message: '远程连接已重置',
        ),
      );

      await Future<void>.delayed(const Duration(milliseconds: 120));

      final session = controller.sessions.single;
      expect(session.phase, SessionPhase.connected);
      expect(session.autoReconnecting, isFalse);
      expect(session.autoReconnectAttempt, 0);
      expect(session.autoReconnectExhausted, isFalse);
      expect(session.showReconnectBanner, isFalse);
      expect(backend.connectCalls.length, 3);
    },
  );

  test(
    'Non-retryable auth error stops auto-reconnect immediately and cancel stops countdown',
    () async {
      final backend = _AutoReconnectBackend();
      backend.onConnect = (sid, callIndex) {
        if (callIndex == 1) return;
        scheduleMicrotask(() {
          backend.emitStatus(
            SessionStatusEvent(
              sessionId: sid,
              phase: SessionPhase.error,
              retryable: false,
              errorKind: ConnectErrorKind.authentication,
              message: '认证被拒绝：用户名或密码错误',
            ),
          );
        });
      };

      final controller = AppController(
        backend: backend,
        autoReconnectBackoff: const [
          Duration(milliseconds: 20),
          Duration(milliseconds: 20),
          Duration(milliseconds: 20),
          Duration(milliseconds: 20),
          Duration(milliseconds: 20),
        ],
        autoReconnectTickInterval: const Duration(milliseconds: 10),
      );
      addTearDown(controller.dispose);
      await controller.initialize('');

      final sid = await controller.openSession(_sampleHostA);
      backend.emitStatus(
        SessionStatusEvent(
          sessionId: sid,
          phase: SessionPhase.connected,
          message: '已连接',
        ),
      );

      // Unexpected drop -> retry #1 immediately hits non-retryable auth error
      backend.emitStatus(
        SessionStatusEvent(
          sessionId: sid,
          phase: SessionPhase.disconnected,
          disconnectKind: DisconnectKind.networkOrServer,
          message: '连接心跳超时',
        ),
      );
      await Future<void>.delayed(Duration.zero);

      // Clicking retryNow skips countdown immediately
      final session = controller.sessions.single;
      expect(session.autoReconnecting, isTrue);
      controller.retryAutoReconnectNow(sid);
      await Future<void>.delayed(const Duration(milliseconds: 60));

      // Stopped after 1 attempt (not 5!) to avoid triggering server fail2ban
      expect(backend.connectCalls.length, 2);
      expect(session.autoReconnecting, isFalse);
      expect(session.autoReconnectExhausted, isFalse);
      expect(session.phase, SessionPhase.error);
      expect(session.showReconnectBanner, isTrue);
      expect(session.statusMessage, '认证被拒绝：用户名或密码错误');

      // Reconnect succeeds, then drops again, then user cancels during countdown
      backend.onConnect = null;
      await controller.reconnectSession(sid);
      backend.emitStatus(
        SessionStatusEvent(
          sessionId: sid,
          phase: SessionPhase.connected,
          message: '已连接',
        ),
      );
      backend.emitStatus(
        SessionStatusEvent(
          sessionId: sid,
          phase: SessionPhase.disconnected,
          disconnectKind: DisconnectKind.networkOrServer,
          message: '网络中断',
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(session.autoReconnecting, isTrue);
      controller.cancelAutoReconnect(sid);
      await Future<void>.delayed(const Duration(milliseconds: 60));

      expect(session.autoReconnecting, isFalse);
      expect(session.phase, SessionPhase.disconnected);
      expect(session.showReconnectBanner, isFalse);
      expect(backend.connectCalls.length, 3);
    },
  );

  test('Initial connect failure shows error banner without auto-retrying', () async {
    final backend = _AutoReconnectBackend();
    final controller = AppController(
      backend: backend,
      autoReconnectBackoff: const [
        Duration(milliseconds: 10),
        Duration(milliseconds: 10),
        Duration(milliseconds: 10),
        Duration(milliseconds: 10),
        Duration(milliseconds: 10),
      ],
    );
    addTearDown(controller.dispose);
    await controller.initialize('');

    final sid = await controller.openSession(_sampleHostA);
    backend.emitStatus(
      SessionStatusEvent(
        sessionId: sid,
        phase: SessionPhase.error,
        retryable: true,
        errorKind: ConnectErrorKind.networkOrServer,
        message: '无法连接到 10.0.1.10:22',
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));

    final session = controller.sessions.single;
    expect(session.hasConnectedOnce, isFalse);
    expect(session.autoReconnecting, isFalse);
    expect(session.phase, SessionPhase.error);
    expect(session.showReconnectBanner, isTrue);
    expect(backend.connectCalls.length, 1);
  });
}
