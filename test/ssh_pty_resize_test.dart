import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_ssh/src/models/ssh_models.dart';
import 'package:nexus_ssh/src/rust/ssh_bridge.dart';
import 'package:nexus_ssh/src/state/app_controller.dart';

class _RecordingSshBackend implements SshBackend {
  final _outputCtrl = StreamController<SessionOutputChunk>.broadcast();
  final _statusCtrl = StreamController<SessionStatusEvent>.broadcast();

  final List<({String sessionId, int cols, int rows})> connectCalls = [];
  final List<({String sessionId, int cols, int rows})> resizeCalls = [];
  final List<
      ({
        String sessionId,
        int cols,
        int rows,
        int pixelWidth,
        int pixelHeight,
      })
  > detailedResizeCalls = [];
  final List<({String sessionId, String text})> writes = [];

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
    connectCalls.add((sessionId: sessionId, cols: cols, rows: rows));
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
  void writeSession(String sessionId, Uint8List data) {
    writes.add((sessionId: sessionId, text: utf8.decode(data, allowMalformed: true)));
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
  }) {
    resizeCalls.add((sessionId: sessionId, cols: cols, rows: rows));
    detailedResizeCalls.add((
      sessionId: sessionId,
      cols: cols,
      rows: rows,
      pixelWidth: pixelWidth,
      pixelHeight: pixelHeight,
    ));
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
}

void main() {
  test(
    'SSH session initializes with terminal grid size and syncs post-layout/reconnect dimensions',
    () async {
      final backend = _RecordingSshBackend();
      final controller = AppController(backend: backend);
      addTearDown(controller.dispose);

      final profile = HostProfile(
        id: 'host-ubuntu-1',
        name: 'Ubuntu App',
        host: '10.0.0.10',
        username: 'ubuntu',
      );

      final sid = await controller.openSession(profile);
      final session = controller.sessions.single;

      // Must match Terminal's real initial grid (80x24) rather than a mismatched 100x30
      expect(backend.connectCalls, hasLength(1));
      expect(backend.connectCalls.single.cols, session.terminal.viewWidth);
      expect(backend.connectCalls.single.rows, session.terminal.viewHeight);
      expect(session.lastCols, session.terminal.viewWidth);
      expect(session.lastRows, session.terminal.viewHeight);

      // Post-layout notification pushes real dimensions even if onResize was not re-fired
      controller.notifyTerminalViewLaidOut(sid, cols: 142, rows: 38);
      expect(
        backend.resizeCalls,
        contains((sessionId: sid, cols: 142, rows: 38)),
      );
      expect(session.lastCols, 142);
      expect(session.lastRows, 38);

      // When Connected arrives and Terminal's actual grid differs from lastCols/lastRows,
      // controller reconciles with an immediate resizeSession call.
      session.terminal.resize(154, 42);
      backend.resizeCalls.clear();
      session.lastCols = 100;
      session.lastRows = 30;
      backend.emitStatus(
        SessionStatusEvent(
          sessionId: sid,
          phase: SessionPhase.connected,
          message: 'connected',
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(
        backend.resizeCalls,
        contains((sessionId: sid, cols: 154, rows: 42)),
      );
      expect(session.lastCols, 154);
      expect(session.lastRows, 42);

      // Reconnecting uses the current laid-out Terminal dimensions
      await controller.reconnectSession(sid);
      expect(backend.connectCalls, hasLength(2));
      expect(backend.connectCalls.last.cols, 154);
      expect(backend.connectCalls.last.rows, 42);
    },
  );

  test(
    'Local session answers ConPTY DA1 handshake and isolates alt-screen Ink redraws from scrollback',
    () async {
      final backend = _RecordingSshBackend();
      final controller = AppController(backend: backend);
      addTearDown(controller.dispose);

      final sid = await controller.openLocalSession();
      final session = controller.sessions.single;
      controller.notifyTerminalViewLaidOut(sid, cols: 80, rows: 10);
      session.terminal.resize(80, 10);

      // Modern OpenConsole.exe startup handshake + shell prompt in main buffer
      backend.emitOutput(sid, '\x1b[1t\x1b[c\x1b[?1004h\x1b[?9001hPS C:\\work> qwen\r\n');
      await Future<void>.delayed(Duration.zero);

      expect(
        backend.writes.any((w) => w.sessionId == sid && w.text == '\x1b[?6c'),
        isTrue,
        reason: 'Terminal must reply to DA1 so OpenConsole.exe proceeds immediately',
      );
      expect(session.terminal.isUsingAltBuffer, isFalse);
      expect(session.terminal.mainBuffer.scrollBack, 0);

      // Qwen Code enters alt-screen (?1049h) + SGR mouse (?1002h/?1006h) and redraws 5 full-height frames
      backend.emitOutput(sid, '\x1b[?1049h\x1b[2J\x1b[3J\x1b[H\x1b[?1002h\x1b[?1006h');
      for (var frame = 1; frame <= 5; frame++) {
        final lines = List.generate(10, (i) => 'Frame $frame Line $i').join('\r\n');
        final erase = frame == 1
            ? ''
            : '\x1b[10A${'\x1b[2K\x1b[1B' * 10}\x1b[2K\x1b[10A\x1b[G';
        backend.emitOutput(sid, '\x1b[?2026h$erase$lines\r\n\x1b[?2026l');
      }
      await Future<void>.delayed(Duration.zero);

      expect(session.terminal.isUsingAltBuffer, isTrue);
      expect(session.terminal.mouseMode.reportScroll, isTrue);
      expect(
        session.terminal.mainBuffer.scrollBack,
        0,
        reason: 'Alt-screen redraws must never leak duplicate lines into main scrollback',
      );

      // Exiting TUI restores main screen and disables mouse tracking cleanly
      backend.emitOutput(sid, '\x1b[?1006l\x1b[?1002l\x1b[?1049l');
      await Future<void>.delayed(Duration.zero);

      expect(session.terminal.isUsingAltBuffer, isFalse);
      expect(session.terminal.mouseMode.reportScroll, isFalse);
      expect(session.terminal.mainBuffer.scrollBack, 0);
      expect(
        session.terminal.mainBuffer.getText(),
        contains('PS C:\\work> qwen'),
      );
      expect(
        session.terminal.mainBuffer.getText(),
        isNot(contains('Frame 1 Line 0')),
      );
    },
  );

  test(
    'Rapid interactive resizes coalesce into a single backend resize with total viewport pixels',
    () async {
      final backend = _RecordingSshBackend();
      final controller = AppController(
        backend: backend,
        resizeDebounceDuration: const Duration(milliseconds: 40),
      );
      addTearDown(controller.dispose);

      final profile = HostProfile(
        id: 'host-resize-burst',
        name: 'Burst Test',
        host: '10.0.0.22',
        username: 'dev',
      );
      final sid = await controller.openSession(profile);
      final session = controller.sessions.single;
      backend.resizeCalls.clear();
      backend.detailedResizeCalls.clear();

      // Simulate dragging the window / animating sidebar across many intermediate widths
      for (var cols = 82; cols <= 120; cols += 4) {
        session.terminal.resize(cols, 32, 8, 17);
      }
      // Nothing dispatched synchronously mid-drag
      expect(backend.resizeCalls, isEmpty);

      await Future<void>.delayed(const Duration(milliseconds: 70));

      expect(backend.detailedResizeCalls, hasLength(1));
      final sent = backend.detailedResizeCalls.single;
      expect(sent.sessionId, sid);
      expect(sent.cols, 118);
      expect(sent.rows, 32);
      // Total viewport pixel dimensions (cols * cellWidth, rows * cellHeight)
      expect(sent.pixelWidth, 118 * 8);
      expect(sent.pixelHeight, 32 * 17);

      // Toggling away and quickly back to the same size sends no redundant resize
      backend.detailedResizeCalls.clear();
      session.terminal.resize(84, 32, 8, 17);
      session.terminal.resize(118, 32, 8, 17);
      await Future<void>.delayed(const Duration(milliseconds: 70));
      expect(backend.detailedResizeCalls, isEmpty);
    },
  );
}
