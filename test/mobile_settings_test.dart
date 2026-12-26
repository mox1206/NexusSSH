import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_ssh/src/models/ssh_models.dart';
import 'package:nexus_ssh/src/rust/ssh_bridge.dart';
import 'package:nexus_ssh/src/state/app_controller.dart';
import 'package:nexus_ssh/src/ui/app_theme.dart';
import 'package:nexus_ssh/src/ui/settings/mobile_settings_page.dart';
import 'package:nexus_ssh/src/ui/settings_dialog.dart';

class _MobileSettingsTestBackend implements SshBackend {
  final _outCtrl = StreamController<SessionOutputChunk>.broadcast();
  final _statusCtrl = StreamController<SessionStatusEvent>.broadcast();

  WebDavConfig webDav = const WebDavConfig();

  @override
  Stream<SessionOutputChunk> get outputStream => _outCtrl.stream;

  @override
  Stream<SessionStatusEvent> get statusStream => _statusCtrl.stream;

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
  Future<void> sftpMkdir(String sessionId, String path) =>
      throw UnimplementedError();

  @override
  Future<void> sftpRename(String sessionId, String oldPath, String newPath) =>
      throw UnimplementedError();

  @override
  Future<void> sftpDelete(
    String sessionId,
    String path, {
    required bool isDir,
  }) => throw UnimplementedError();

  @override
  Future<void> sftpChmod(String sessionId, String path, int modeOctal) =>
      throw UnimplementedError();

  @override
  Future<int> sftpDownload({
    required String sessionId,
    required String transferId,
    required String remotePath,
    required String localPath,
  }) => throw UnimplementedError();

  @override
  Future<int> sftpUpload({
    required String sessionId,
    required String transferId,
    required String localPath,
    required String remotePath,
  }) => throw UnimplementedError();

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
  Future<WebDavConfig> getWebDavConfig() async => webDav;

  @override
  Future<WebDavConfig> saveWebDavConfig(WebDavConfig config) async {
    webDav = config;
    return webDav;
  }

  @override
  Future<ConnectionTestResult> testWebDav(WebDavConfig config) =>
      throw UnimplementedError();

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
  }) => throw UnimplementedError();

  @override
  Future<void> connectSession({
    required String sessionId,
    required HostProfile profile,
    required int cols,
    required int rows,
    String initialCwd = '',
  }) async {}

  @override
  Future<List<LocalShellOption>> listLocalShells() async => const [];

  @override
  Future<String> connectLocalSession({
    required String sessionId,
    String shellProgram = '',
    String cwd = '',
    required int cols,
    required int rows,
  }) async => '';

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
  void dispose() {
    _outCtrl.close();
    _statusCtrl.close();
  }
}

void main() {
  testWidgets(
    'Mobile viewport opens full-screen grouped settings list and navigates to detail pages cleanly',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final tmpDir = Directory.systemTemp.createTempSync(
        'nexus_mobile_settings_',
      );
      addTearDown(() {
        if (tmpDir.existsSync()) {
          tmpDir.deleteSync(recursive: true);
        }
      });

      final backend = _MobileSettingsTestBackend()
        ..webDav = const WebDavConfig(
          url: 'https://dav.example.com/nexus',
          username: 'demo',
          hasPassword: true,
        );
      final controller = AppController(backend: backend);
      await controller.initialize(tmpDir.path);
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: NexusTheme.dark(),
          home: Scaffold(
            body: Builder(
              builder: (ctx) => Column(
                children: [
                  FilledButton(
                    onPressed: () =>
                        SettingsDialog.show(ctx, controller: controller),
                    child: const Text('打开设置'),
                  ),
                  FilledButton(
                    onPressed: () => SettingsDialog.show(
                      ctx,
                      controller: controller,
                      initialSection: SettingsSection.sync,
                    ),
                    child: const Text('直达云同步'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Open full-screen mobile settings home
      await tester.tap(find.text('打开设置'));
      await tester.pumpAndSettle();

      expect(find.byType(MobileSettingsPage), findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
      expect(find.text('常规'), findsOneWidget);
      expect(find.text('云同步'), findsOneWidget);
      expect(find.text('已连接'), findsOneWidget);
      expect(find.text('关于与更新'), findsOneWidget);

      // 2. Drill into General detail page and navigate back
      await tester.tap(find.byKey(const ValueKey('mobile_settings_item_general')));
      await tester.pumpAndSettle();

      expect(find.byType(MobileSettingsDetailPage), findsOneWidget);
      expect(find.text('启动时恢复上次会话与工作目录'), findsOneWidget);

      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      expect(find.byType(MobileSettingsPage), findsOneWidget);

      // 3. Return to root and verify direct initialSection launch
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('直达云同步'));
      await tester.pumpAndSettle();

      expect(find.byType(MobileSettingsDetailPage), findsOneWidget);
      expect(find.text('WebDAV 云同步'), findsOneWidget);
    },
  );

  testWidgets(
    'Desktop viewport continues to open classic dual-pane SettingsDialog',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final tmpDir = Directory.systemTemp.createTempSync(
        'nexus_desktop_settings_',
      );
      addTearDown(() {
        if (tmpDir.existsSync()) {
          tmpDir.deleteSync(recursive: true);
        }
      });

      final backend = _MobileSettingsTestBackend();
      final controller = AppController(backend: backend);
      await controller.initialize(tmpDir.path);
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: NexusTheme.dark(),
          home: Scaffold(
            body: Builder(
              builder: (ctx) => FilledButton(
                onPressed: () =>
                    SettingsDialog.show(ctx, controller: controller),
                child: const Text('打开设置'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('打开设置'));
      await tester.pumpAndSettle();

      expect(find.byType(SettingsDialog), findsOneWidget);
      expect(find.byType(MobileSettingsPage), findsNothing);
    },
  );
}
