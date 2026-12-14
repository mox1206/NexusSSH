import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:nexus_ssh/src/update/app_update_models.dart';
import 'package:nexus_ssh/src/update/app_update_service.dart';

/// Dedicated controller for in-app update checks, downloads, SHA-256
/// verification, and platform-specific installer launching.
class AppUpdateController extends ChangeNotifier {
  AppUpdateController({
    required this.updateService,
    required this.onPersistPrefs,
    required this.onRequestExit,
    required this.onOpenExternalUrl,
  });

  final AppUpdateService updateService;
  final VoidCallback onPersistPrefs;
  final VoidCallback onRequestExit;
  final Future<bool> Function(String rawUrl) onOpenExternalUrl;

  UpdateState _state = const UpdateState();
  Timer? _startupUpdateTimer;
  bool _disposed = false;

  UpdateState get state => _state;
  bool get hasUnignoredUpdate => _state.hasUnignoredUpdate;
  bool get supportsInAppInstall => updateService.supportsInAppInstall;

  void restorePreferences({
    required String ignoredVersion,
    required String mirrorPrefix,
  }) {
    if (ignoredVersion.isEmpty && mirrorPrefix.isEmpty) return;
    _state = _state.copyWith(
      ignoredVersion: ignoredVersion,
      mirrorPrefix: mirrorPrefix,
    );
  }

  void scheduleStartupCheck({Duration delay = const Duration(seconds: 3)}) {
    _startupUpdateTimer?.cancel();
    _startupUpdateTimer = Timer(delay, () {
      unawaited(checkForUpdates(silent: true));
    });
  }

  Future<void> checkForUpdates({bool silent = false}) async {
    if (_state.isBusy) return;
    final previousPhase = _state.phase;
    final mirrorPrefix = _state.mirrorPrefix;
    var current = _state.currentVersion;
    _state = _state.copyWith(
      phase: UpdatePhase.checking,
      clearErrorMessage: !silent,
      clearStatusMessage: !silent,
    );
    if (!silent) _safeNotify();

    try {
      current = await updateService.getCurrentVersion();
      final manifest = await updateService.fetchLatestManifest(
        mirrorPrefix: mirrorPrefix,
      );
      final asset = await updateService.selectAssetForCurrentPlatform(
        manifest,
      );
      if (_disposed) return;
      final isNewer = manifest.versionInfo.isNewerThan(current);

      _state = _state.copyWith(
        phase: isNewer ? UpdatePhase.available : UpdatePhase.upToDate,
        currentVersion: current,
        manifest: manifest,
        matchedAsset: asset,
        clearMatchedAsset: asset == null,
        clearDownloadedFilePath: true,
        downloadedBytes: 0,
        totalBytes: asset?.size ?? 0,
        clearErrorMessage: true,
        statusMessage: isNewer
            ? '发现新版本 v${manifest.version}'
            : '当前已是最新版本 (${current.displayLabel})',
        lastCheckedAt: DateTime.now(),
      );
      _safeNotify();
    } catch (e) {
      if (_disposed) return;
      if (silent) {
        _state = _state.copyWith(
          phase: previousPhase,
          currentVersion: current,
        );
        _safeNotify();
        return;
      }
      _state = _state.copyWith(
        phase: UpdatePhase.error,
        currentVersion: current,
        errorMessage: _formatUpdateError(e),
        clearStatusMessage: true,
        lastCheckedAt: DateTime.now(),
      );
      _safeNotify();
    }
  }

  Future<void> downloadAvailableUpdate() async {
    final asset = _state.matchedAsset;
    if (asset == null || _state.isBusy || !_state.hasAvailableUpdate) {
      return;
    }

    _state = _state.copyWith(
      phase: UpdatePhase.downloading,
      downloadedBytes: 0,
      totalBytes: asset.size,
      clearErrorMessage: true,
      statusMessage: '正在下载 ${asset.fileName}...',
    );
    _safeNotify();

    try {
      final filePath = await updateService.downloadAndVerifyAsset(
        asset,
        mirrorPrefix: _state.mirrorPrefix,
        onProgress: (received, total) {
          _state = _state.copyWith(
            phase: UpdatePhase.downloading,
            downloadedBytes: received,
            totalBytes: total > 0 ? total : asset.size,
          );
          _safeNotify();
        },
        onVerifying: () {
          _state = _state.copyWith(
            phase: UpdatePhase.verifying,
            statusMessage: '正在校验 SHA-256 完整性...',
          );
          _safeNotify();
        },
      );

      _state = _state.copyWith(
        phase: UpdatePhase.readyToInstall,
        downloadedFilePath: filePath,
        downloadedBytes: asset.size > 0 ? asset.size : _state.downloadedBytes,
        totalBytes: asset.size > 0 ? asset.size : _state.totalBytes,
        clearErrorMessage: true,
        statusMessage: 'SHA-256 校验通过，已准备就绪',
      );
      _safeNotify();
    } catch (e) {
      _state = _state.copyWith(
        phase: UpdatePhase.error,
        errorMessage: _formatUpdateError(e),
        clearStatusMessage: true,
      );
      _safeNotify();
    }
  }

  Future<String?> installDownloadedUpdate() async {
    if (_state.isBusy) return null;
    final filePath = _state.downloadedFilePath;
    final asset = _state.matchedAsset;
    if (filePath == null || filePath.isEmpty || asset == null) {
      return '请先下载更新包';
    }

    _state = _state.copyWith(
      phase: UpdatePhase.installing,
      clearErrorMessage: true,
      statusMessage: '正在启动更新安装...',
    );
    _safeNotify();

    try {
      await updateService.verifyDownloadedAsset(filePath, asset);
      if (!kIsWeb && Platform.isWindows) {
        await updateService.launchWindowsSelfUpdate(
          zipFilePath: filePath,
          expectedSha256: asset.sha256.trim(),
          onRequestExit: onRequestExit,
        );
        return '正在退出并自动应用更新...';
      }
      if (!kIsWeb && Platform.isAndroid) {
        final outcome = await updateService.launchAndroidApkInstall(filePath);
        _state = _state.copyWith(
          phase: UpdatePhase.readyToInstall,
          statusMessage: outcome == 'permission_required'
              ? '请允许「安装未知应用」权限后再次点击安装'
              : '已拉起系统安装器',
        );
        _safeNotify();
        return _state.statusMessage;
      }
      await openReleasePage();
      _state = _state.copyWith(
        phase: UpdatePhase.readyToInstall,
        statusMessage: '已打开 GitHub Release 页面',
      );
      _safeNotify();
      return _state.statusMessage;
    } catch (e) {
      _state = _state.copyWith(
        phase: UpdatePhase.error,
        errorMessage: _formatUpdateError(e),
        clearStatusMessage: true,
      );
      _safeNotify();
      return _state.errorMessage;
    }
  }

  void ignoreAvailableUpdate() {
    final version = _state.manifest?.version ?? '';
    if (version.isEmpty) return;
    _state = _state.copyWith(ignoredVersion: version);
    onPersistPrefs();
    _safeNotify();
  }

  void setMirrorPrefix(String prefix) {
    if (_state.isBusy) return;
    final cleaned = AppUpdateService.normalizeMirrorPrefix(prefix);
    if (cleaned == _state.mirrorPrefix) return;
    _state = UpdateState(
      currentVersion: _state.currentVersion,
      ignoredVersion: _state.ignoredVersion,
      mirrorPrefix: cleaned,
    );
    onPersistPrefs();
    _safeNotify();
  }

  Future<bool> openReleasePage() {
    final releases = AppUpdateConfig.defaultReleasesPageUrl;
    final tag = _state.manifest?.tag ?? '';
    final isVersionTag = RegExp(
      r'^v\d+\.\d+\.\d+(?:-[a-zA-Z0-9.-]+)?$',
    ).hasMatch(tag);
    return onOpenExternalUrl(isVersionTag ? '$releases/tag/$tag' : releases);
  }

  String _formatUpdateError(Object e) {
    if (e is FormatException) return e.message;
    final raw = e.toString();
    if (raw.startsWith('Bad state: ')) {
      return raw.substring('Bad state: '.length);
    }
    if (raw.startsWith('HttpException: ')) {
      return raw.substring('HttpException: '.length).split(',').first.trim();
    }
    if (raw.contains('SocketException') ||
        raw.contains('TimeoutException') ||
        raw.contains('HandshakeException')) {
      return _state.mirrorPrefix.isEmpty
          ? '无法连接 GitHub Releases，可配置更新镜像后重试'
          : '无法连接当前更新镜像，请检查镜像地址后重试';
    }
    return raw;
  }

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _startupUpdateTimer?.cancel();
    _startupUpdateTimer = null;
    super.dispose();
  }
}
