import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:nexus_ssh/src/rust/nexus_ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:nexus_ssh/src/update/app_update_models.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

typedef UpdateDownloadProgressCallback = void Function(
  int receivedBytes,
  int totalBytes,
);

/// Handles GitHub Releases `latest.json` lookup, SHA-256 verified downloads,
/// and platform-specific install handoff (Windows portable self-replace & Android APK).
class AppUpdateService {
  AppUpdateService({
    this.manifestUrl = AppUpdateConfig.defaultManifestUrl,
    this.publicKey = const String.fromEnvironment('NEXUS_UPDATE_PUBLIC_KEY'),
    HttpClient Function()? httpClientFactory,
    Future<Directory> Function()? tempDirProvider,
    MethodChannel? nativeChannel,
  }) : _httpClientFactory = httpClientFactory ?? HttpClient.new,
       _tempDirProvider = tempDirProvider ?? getTemporaryDirectory,
       _nativeChannel =
           nativeChannel ??
           const MethodChannel('dev.nexusssh.nexus_ssh/updater');

  final String manifestUrl;
  final String publicKey;

  UpdateManifest verifyManifest(Map<String, dynamic> envelope) {
    final payload = envelope['signedPayload'];
    final signature = envelope['signature'];
    if (publicKey.isEmpty) throw const FormatException('当前构建未配置更新验签公钥，已暂停自动更新');
    if (payload is! String ||
        signature is! String ||
        payload.isEmpty ||
        signature.length != 88 ||
        payload.contains('\u0000') ||
        signature.contains('\u0000')) {
      throw const FormatException('更新清单缺少有效签名');
    }
    final verified = using(
      (arena) => nexus_verify_manifest(
        publicKey.toNativeUtf8(allocator: arena),
        payload.toNativeUtf8(allocator: arena),
        signature.toNativeUtf8(allocator: arena),
      ),
    );
    if (verified != 1) throw const FormatException('更新清单签名验证失败');
    final signed = jsonDecode(utf8.decode(base64Decode(payload)));
    if (signed is! Map<String, dynamic>) {
      throw const FormatException('更新清单格式无效');
    }
    final manifest = UpdateManifest.fromJson(signed);
    if (manifest.schemaVersion != 1 || manifest.tag != 'v${manifest.version}') {
      throw const FormatException('更新清单版本不一致');
    }
    return manifest;
  }

  final HttpClient Function() _httpClientFactory;
  final Future<Directory> Function() _tempDirProvider;
  final MethodChannel _nativeChannel;

  static const Duration _connectTimeout = Duration(seconds: 15);
  static const Duration _requestTimeout = Duration(seconds: 25);

  /// Validates the explicitly configured HTTPS mirror for release requests.
  static String normalizeMirrorPrefix(String mirrorPrefix) {
    final trimmedPrefix = mirrorPrefix.trim();
    if (trimmedPrefix.isEmpty) return '';
    final prefixUri = Uri.tryParse(trimmedPrefix);
    if (prefixUri == null ||
        prefixUri.scheme != 'https' ||
        prefixUri.host.isEmpty ||
        prefixUri.userInfo.isNotEmpty ||
        prefixUri.hasQuery ||
        prefixUri.hasFragment) {
      throw const FormatException('请输入有效的 HTTPS 镜像前缀');
    }
    return trimmedPrefix.endsWith('/') ? trimmedPrefix : '$trimmedPrefix/';
  }

  static String applyMirrorPrefix(String rawUrl, String mirrorPrefix) =>
      '${normalizeMirrorPrefix(mirrorPrefix)}$rawUrl';

  /// Resolves the running application's version & build number.
  Future<AppVersionInfo> getCurrentVersion() async {
    if (!kIsWeb && Platform.isAndroid) {
      try {
        final raw = await _nativeChannel.invokeMapMethod<String, dynamic>(
          'getAppVersion',
        );
        if (raw != null) {
          final version = (raw['version'] as String? ?? '').trim();
          final buildNumber = (raw['buildNumber'] as num?)?.toInt() ?? 0;
          if (version.isNotEmpty) {
            return AppVersionInfo(
              version: version,
              buildNumber: buildNumber > 0
                  ? buildNumber
                  : AppUpdateConfig.fallbackBuildNumber,
            );
          }
        }
      } catch (_) {}
    }
    return const AppVersionInfo(
      version: AppUpdateConfig.fallbackVersion,
      buildNumber: AppUpdateConfig.fallbackBuildNumber,
    );
  }

  /// Whether the current platform supports automated in-app download & install handoff.
  bool get supportsInAppInstall =>
      !kIsWeb && (Platform.isWindows || Platform.isAndroid);

  bool get _usesOfficialManifest =>
      manifestUrl == AppUpdateConfig.defaultManifestUrl;

  void _validateUpdateUri(Uri uri, {required bool officialRelease}) {
    final origin = Uri.parse(manifestUrl);
    final loopbackFixture =
        origin.scheme == 'http' &&
        const {'127.0.0.1', '::1', 'localhost'}.contains(origin.host) &&
        uri.scheme == 'http' &&
        uri.host == origin.host &&
        uri.port == origin.port;
    if ((uri.scheme != 'https' && !loopbackFixture) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      throw const FormatException('更新请求需要使用有效的 HTTPS 地址');
    }
    if (officialRelease &&
        (uri.port != 443 ||
            !const {
              'github.com',
              'release-assets.githubusercontent.com',
              'objects.githubusercontent.com',
            }.contains(uri.host))) {
      throw const FormatException('更新地址超出 GitHub Releases 范围');
    }
  }

  Future<HttpClientResponse> _get(
    HttpClient client,
    Uri uri, {
    required bool officialRelease,
    String? accept,
  }) async {
    for (var redirects = 0; redirects <= 5; redirects++) {
      _validateUpdateUri(uri, officialRelease: officialRelease);
      final request = await client.getUrl(uri).timeout(_requestTimeout);
      request.followRedirects = false;
      request.headers.set(HttpHeaders.userAgentHeader, 'NexusSSH-Updater/1.0');
      if (accept != null) request.headers.set(HttpHeaders.acceptHeader, accept);
      final response = await request.close().timeout(_requestTimeout);
      final location = response.headers.value(HttpHeaders.locationHeader);
      if (location == null ||
          !const {301, 302, 303, 307, 308}.contains(response.statusCode)) {
        return response;
      }
      await response.drain<void>().timeout(_requestTimeout);
      uri = uri.resolve(location);
    }
    throw const FormatException('更新地址重定向次数过多');
  }

  /// Fetches the GitHub Releases manifest using the configured transport.
  Future<UpdateManifest> fetchLatestManifest({String mirrorPrefix = ''}) async {
    final targetUrl = applyMirrorPrefix(manifestUrl, mirrorPrefix);
    final uri = Uri.parse(targetUrl);
    final client = _httpClientFactory()..connectionTimeout = _connectTimeout;
    try {
      final response = await _get(
        client,
        uri,
        officialRelease: _usesOfficialManifest && targetUrl == manifestUrl,
        accept: 'application/json',
      );

      if (response.statusCode != HttpStatus.ok) {
        throw HttpException('检查更新失败（HTTP ${response.statusCode}）', uri: uri);
      }

      const maxLength = 2 * 1024 * 1024;
      final bytes = await response
          .fold<List<int>>(<int>[], (bytes, chunk) {
            if (bytes.length + chunk.length > maxLength) {
              throw const FormatException('更新清单过大');
            }
            return bytes..addAll(chunk);
          })
          .timeout(_requestTimeout);
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('更新清单格式无效');
      }
      return verifyManifest(decoded);
    } finally {
      client.close(force: true);
    }
  }

  /// Picks the best matching artifact for the current OS / CPU architecture.
  Future<UpdateAsset?> selectAssetForCurrentPlatform(
    UpdateManifest manifest,
  ) async {
    if (kIsWeb) return null;
    if (Platform.isWindows) {
      return manifest.platforms['windows-x64'];
    }
    if (Platform.isLinux) {
      return manifest.platforms['linux-x64'];
    }
    if (Platform.isMacOS) {
      return manifest.platforms['macos-universal'];
    }
    if (Platform.isAndroid) {
      final abis = await _getAndroidSupportedAbis();
      for (final abi in abis) {
        final match = manifest.platforms['android-$abi'];
        if (match != null) return match;
      }
      return manifest.platforms['android-arm64-v8a'] ??
          manifest.platforms['android-armeabi-v7a'] ??
          manifest.platforms['android-x86_64'];
    }
    return null;
  }

  Future<List<String>> _getAndroidSupportedAbis() async {
    try {
      final raw = await _nativeChannel.invokeListMethod<String>(
        'getSupportedAbis',
      );
      if (raw != null && raw.isNotEmpty) {
        return raw;
      }
    } catch (_) {}
    return const ['arm64-v8a', 'armeabi-v7a', 'x86_64'];
  }

  /// Downloads [asset] to `<tempDir>/nexus_ssh_updates/<fileName>` while streaming
  /// progress and verifying its SHA-256 digest before returning the final path.
  Future<String> downloadAndVerifyAsset(
    UpdateAsset asset, {
    String mirrorPrefix = '',
    UpdateDownloadProgressCallback? onProgress,
    VoidCallback? onVerifying,
  }) async {
    final expectedHash = _expectedHash(asset);
    final safeName = asset.fileName;
    if (!RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9._-]*$').hasMatch(safeName) ||
        safeName.endsWith('.')) {
      throw const FormatException('更新包文件名非法');
    }
    final assetUri = Uri.parse(asset.url);
    _validateUpdateUri(assetUri, officialRelease: _usesOfficialManifest);
    if (_usesOfficialManifest) {
      final segments = assetUri.pathSegments;
      final repo = AppUpdateConfig.githubRepo.split('/');
      if (assetUri.host != 'github.com' ||
          segments.length != 6 ||
          segments[0] != repo[0] ||
          segments[1] != repo[1] ||
          segments[2] != 'releases' ||
          segments[3] != 'download' ||
          segments.last != safeName) {
        throw const FormatException('更新包必须来自该项目的 GitHub Releases');
      }
    }

    final targetUrl = applyMirrorPrefix(asset.url, mirrorPrefix);
    final uri = Uri.parse(targetUrl);
    final baseTemp = await _tempDirProvider();
    final updateDir = Directory(p.join(baseTemp.path, 'nexus_ssh_updates'));
    if (!updateDir.existsSync()) {
      await updateDir.create(recursive: true);
    }

    final finalFile = File(p.join(updateDir.path, safeName));
    final partFile = File(p.join(updateDir.path, '$safeName.part'));

    // Reuse an already downloaded file if its SHA-256 matches exactly.
    if (finalFile.existsSync()) {
      onVerifying?.call();
      final existingHash = await computeFileSha256(finalFile);
      if (existingHash == expectedHash) {
        final existingSize = await finalFile.length();
        onProgress?.call(existingSize, existingSize);
        return finalFile.path;
      }
    }

    if (partFile.existsSync()) {
      await partFile.delete();
    }

    final client = _httpClientFactory()..connectionTimeout = _connectTimeout;
    IOSink? sink;

    try {
      final response = await _get(
        client,
        uri,
        officialRelease: _usesOfficialManifest && targetUrl == asset.url,
      );

      if (response.statusCode != HttpStatus.ok) {
        throw HttpException('下载更新包失败（HTTP ${response.statusCode}）', uri: uri);
      }

      final totalBytes = response.contentLength > 0
          ? response.contentLength
          : asset.size;
      var receivedBytes = 0;

      final digestSink = _SingleDigestSink();
      final shaInput = sha256.startChunkedConversion(digestSink);
      sink = partFile.openWrite();

      var lastReportMs = 0;
      await for (final chunk in response.timeout(_requestTimeout)) {
        sink.add(chunk);
        shaInput.add(chunk);
        receivedBytes += chunk.length;
        if (asset.size > 0 && receivedBytes > asset.size) {
          throw const FormatException('更新包大小超出清单声明');
        }
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        if (nowMs - lastReportMs >= 80 ||
            (totalBytes > 0 && receivedBytes >= totalBytes)) {
          lastReportMs = nowMs;
          onProgress?.call(receivedBytes, totalBytes);
        }
      }

      await sink.flush();
      await sink.close();
      sink = null;
      shaInput.close();

      onVerifying?.call();
      final actualHash = digestSink.digest.toString().toLowerCase();
      if (actualHash != expectedHash) {
        if (partFile.existsSync()) {
          await partFile.delete();
        }
        throw StateError(
          '更新包 SHA-256 校验失败，已自动丢弃（预期 ${expectedHash.substring(0, 12)}...，实际 ${actualHash.substring(0, 12)}...）',
        );
      }

      if (finalFile.existsSync()) {
        await finalFile.delete();
      }
      await partFile.rename(finalFile.path);
      return finalFile.path;
    } catch (_) {
      try {
        await sink?.close();
      } catch (_) {}
      try {
        if (partFile.existsSync()) {
          await partFile.delete();
        }
      } catch (_) {}
      rethrow;
    } finally {
      client.close(force: true);
    }
  }

  static String _expectedHash(UpdateAsset asset) {
    final hash = asset.sha256.trim().toLowerCase();
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(hash)) {
      throw const FormatException('更新清单缺少有效的 SHA-256');
    }
    return hash;
  }

  Future<void> verifyDownloadedAsset(String path, UpdateAsset asset) async {
    final expected = _expectedHash(asset);
    final digest = await computeFileSha256(File(path));
    if (digest != expected) {
      throw StateError('本地更新包已变化，请重新下载');
    }
  }

  /// Computes the lowercase hex SHA-256 digest of [file] using streaming chunks.
  static Future<String> computeFileSha256(File file) async {
    final digestSink = _SingleDigestSink();
    final shaInput = sha256.startChunkedConversion(digestSink);
    await for (final chunk in file.openRead()) {
      shaInput.add(chunk);
    }
    shaInput.close();
    return digestSink.digest.toString().toLowerCase();
  }

  /// Verifies that [installDir] is writable before exiting the app for
  /// self-update. Throws a user-facing [StateError] when the directory is
  /// read-only or UAC-protected (e.g., `C:\Program Files`).
  @visibleForTesting
  static Future<void> ensureInstallDirWritable(String installDir) async {
    final probePath = p.join(
      installDir,
      '.nexus_update_write_test_${pid}_${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    final probeFile = File(probePath);
    try {
      await probeFile.writeAsString('ok', flush: true);
      if (probeFile.existsSync()) {
        await probeFile.delete();
      }
    } on FileSystemException catch (e) {
      final detail = e.osError?.message.trim().isNotEmpty == true
          ? e.osError!.message.trim()
          : e.message;
      throw StateError(
        '当前安装目录（$installDir）没有写入权限，无法自动覆盖更新。'
        '请将 Nexus SSH 移动到普通可写目录，或点击「浏览器打开」手动下载替换。（$detail）',
      );
    }
  }

  /// Launches the Windows detached updater script that waits for the current
  /// `nexus_ssh.exe` PID (and any other instances in the same folder) to exit,
  /// extracts the verified ZIP into the app folder via `robocopy`, and
  /// relaunches the new binary.
  Future<void> launchWindowsSelfUpdate({
    required String zipFilePath,
    required String expectedSha256,
    required VoidCallback onRequestExit,
  }) async {
    if (kIsWeb || !Platform.isWindows) {
      throw UnsupportedError(
        'Windows self-update is only supported on Windows',
      );
    }
    if (!RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(expectedSha256)) {
      throw const FormatException('更新清单缺少有效的 SHA-256');
    }
    final zipFile = File(zipFilePath);
    if (!zipFile.existsSync()) {
      throw StateError('未找到已下载的更新压缩包');
    }

    final exePath = Platform.resolvedExecutable;
    final installDir = File(exePath).parent.path;
    final exeName = p.basename(exePath);
    if (!exeName.toLowerCase().endsWith('.exe')) {
      throw StateError('当前运行路径不支持自动覆盖更新');
    }

    await ensureInstallDirWritable(installDir);

    // Best-effort cleanup of stale script directories from earlier updates.
    try {
      for (final entity in zipFile.parent.listSync()) {
        if (entity is Directory &&
            p.basename(entity.path).startsWith('windows_update_')) {
          try {
            entity.deleteSync(recursive: true);
          } catch (_) {}
        }
      }
    } catch (_) {}

    final scriptDir = await zipFile.parent.createTemp('windows_update_');
    final scriptFile = File(p.join(scriptDir.path, 'apply_nexus_update.ps1'));
    final vbsFile = File(p.join(scriptDir.path, 'launch_nexus_update.vbs'));
    final readyFile = File(p.join(scriptDir.path, 'ready'));
    final proceedFile = File(p.join(scriptDir.path, 'proceed'));
    final logFile = File(p.join(zipFile.parent.path, 'update.log'));
    final scriptContent = buildWindowsUpdaterScript(
      targetPid: pid,
      zipPath: zipFile.path,
      stagingDir: p.join(scriptDir.path, 'staging'),
      installDir: installDir,
      exePath: exePath,
      logPath: logFile.path,
      vbsPath: vbsFile.path,
      expectedSha256: expectedSha256,
    );
    await scriptFile.writeAsBytes(<int>[
      0xEF,
      0xBB,
      0xBF,
      ...utf8.encode(scriptContent),
    ], flush: true);

    await vbsFile.writeAsString(buildWindowsVbsLauncher(), encoding: ascii);

    var launcherStarted = false;
    try {
      await Process.start(
        'wscript.exe',
        ['//B', '//Nologo', vbsFile.path, scriptFile.path],
        workingDirectory: scriptDir.path,
        mode: ProcessStartMode.detached,
      );
      launcherStarted = true;
    } on ProcessException {
      // Use the shell fallback when Windows Script Host is unavailable.
    }
    if (!launcherStarted || !await _waitForUpdater(readyFile)) {
      await Process.start(
        'powershell.exe',
        [
          '-NoProfile',
          '-NonInteractive',
          '-ExecutionPolicy',
          'Bypass',
          '-WindowStyle',
          'Hidden',
          '-File',
          p.basename(scriptFile.path),
        ],
        workingDirectory: scriptDir.path,
        mode: ProcessStartMode.detached,
        runInShell: true,
      );
      if (!await _waitForUpdater(readyFile)) {
        throw StateError('更新脚本未能启动，应用仍可继续使用');
      }
    }

    await proceedFile.writeAsString('ok', flush: true);
    onRequestExit();
  }

  static Future<bool> _waitForUpdater(File readyFile) async {
    final timer = Stopwatch()..start();
    do {
      if (await readyFile.exists()) return true;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    } while (timer.elapsed < const Duration(seconds: 4));
    return false;
  }

  /// Generates the hidden VBScript shim that spawns PowerShell cleanly without a console flash.
  @visibleForTesting
  static String buildWindowsVbsLauncher() {
    return 'Set sh = CreateObject("WScript.Shell")\r\n'
        'ps1 = WScript.Arguments(0)\r\n'
        'sh.Run "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & ps1 & """", 0, False\r\n';
  }

  /// Generates the PowerShell self-update script for Windows portable releases.
  @visibleForTesting
  static String buildWindowsUpdaterScript({
    required int targetPid,
    required String zipPath,
    required String stagingDir,
    required String installDir,
    required String exePath,
    String logPath = '',
    String vbsPath = '',
    String expectedSha256 = '',
  }) {
    String psQuote(String value) => "'${value.replaceAll("'", "''")}'";
    final resolvedLog = logPath.isNotEmpty
        ? logPath
        : p.join(p.dirname(zipPath), 'update.log');
    return '''
\$ErrorActionPreference = 'Stop'
\$targetPid = $targetPid
\$zipPath = ${psQuote(zipPath)}
\$stagingDir = ${psQuote(stagingDir)}
\$installDir = ${psQuote(installDir)}
\$exePath = ${psQuote(exePath)}
\$logPath = ${psQuote(resolvedLog)}
\$vbsPath = ${psQuote(vbsPath)}
\$expectedSha256 = ${psQuote(expectedSha256)}
\$readyPath = Join-Path \$PSScriptRoot 'ready'
\$proceedPath = Join-Path \$PSScriptRoot 'proceed'
\$processBaseName = [System.IO.Path]::GetFileNameWithoutExtension(\$exePath)
\$updateSucceeded = \$false

# Ensure the updater itself never holds a working-directory handle on \$installDir
Set-Location -LiteralPath \$env:TEMP -ErrorAction SilentlyContinue

function Write-Log([string]\$msg) {
  try {
    "[\$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] \$msg" | Out-File -FilePath \$logPath -Append -Encoding UTF8
  } catch {}
}

function Show-UpdateError([string]\$message) {
  try {
    Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
    [void][System.Windows.Forms.MessageBox]::Show(
      \$message,
      'Nexus SSH 更新失败',
      [System.Windows.Forms.MessageBoxButtons]::OK,
      [System.Windows.Forms.MessageBoxIcon]::Error
    )
  } catch {
    try {
      \$wshell = New-Object -ComObject WScript.Shell
      \$null = \$wshell.Popup(\$message, 0, 'Nexus SSH 更新失败', 16)
    } catch {}
  }
}

function Get-LockingAppProcesses {
  \$normalizedInstall = \$installDir.TrimEnd('\\') + '\\'
  \$matched = @()
  \$candidateNames = @(\$processBaseName, 'OpenConsole') | Select-Object -Unique
  foreach (\$proc in @(Get-Process -Name \$candidateNames -ErrorAction SilentlyContinue)) {
    if (\$proc.Id -eq \$targetPid) {
      \$matched += \$proc
      continue
    }
    \$procPath = \$null
    try { \$procPath = \$proc.Path } catch {}
    if (-not \$procPath) {
      try {
        \$cim = Get-CimInstance Win32_Process -Filter "ProcessId=\$(\$proc.Id)" -ErrorAction SilentlyContinue
        if (\$cim) { \$procPath = \$cim.ExecutablePath }
      } catch {}
    }
    if (\$procPath) {
      if (\$procPath.Equals(\$exePath, [System.StringComparison]::OrdinalIgnoreCase) -or
          \$procPath.StartsWith(\$normalizedInstall, [System.StringComparison]::OrdinalIgnoreCase)) {
        \$matched += \$proc
      }
    }
  }
  return \$matched
}

# Both launchers can start PowerShell. Only the first process can create this file.
try {
  \$claim = [System.IO.File]::Open(\$readyPath, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::Read)
  \$claim.Dispose()
} catch [System.IO.IOException] {
  if (Test-Path -LiteralPath \$readyPath) { return }
  throw
}

# A delayed launcher must never proceed if the app kept running after a timeout.
\$deadline = [DateTime]::UtcNow.AddSeconds(30)
while (-not (Test-Path -LiteralPath \$proceedPath)) {
  if ([DateTime]::UtcNow -ge \$deadline) { return }
  Start-Sleep -Milliseconds 100
}

Write-Log "Updater started (targetPid=\$targetPid, installDir=\$installDir)"

# Phase 1: Wait up to 15 seconds for the launching Nexus SSH process to exit cleanly
for (\$i = 0; \$i -lt 60; \$i++) {
  if (-not (Get-Process -Id \$targetPid -ErrorAction SilentlyContinue)) {
    break
  }
  Start-Sleep -Milliseconds 250
}

# Phase 2: Ensure any other Nexus SSH instances running from the same installDir also exit
\$remaining = @(Get-LockingAppProcesses)
if (\$remaining.Count -gt 0) {
  \$pids = (\$remaining | ForEach-Object { \$_.Id }) -join ', '
  Write-Log "Found remaining same-directory processes: \$pids; requesting graceful close"
  foreach (\$proc in \$remaining) {
    try { [void]\$proc.CloseMainWindow() } catch {}
  }
  for (\$i = 0; \$i -lt 16; \$i++) {
    \$remaining = @(Get-LockingAppProcesses)
    if (\$remaining.Count -eq 0) { break }
    Start-Sleep -Milliseconds 250
  }
}

\$remaining = @(Get-LockingAppProcesses)
if (\$remaining.Count -gt 0) {
  \$pids = (\$remaining | ForEach-Object { \$_.Id }) -join ', '
  Write-Log "Force-stopping lingering same-directory processes: \$pids"
  foreach (\$proc in \$remaining) {
    try { Stop-Process -Id \$proc.Id -Force -ErrorAction SilentlyContinue } catch {}
  }
  for (\$i = 0; \$i -lt 20; \$i++) {
    \$remaining = @(Get-LockingAppProcesses)
    if (\$remaining.Count -eq 0) { break }
    Start-Sleep -Milliseconds 250
  }
}

Start-Sleep -Milliseconds 400

try {
  if (Test-Path -LiteralPath \$stagingDir) {
    Remove-Item -LiteralPath \$stagingDir -Recurse -Force
  }
  New-Item -ItemType Directory -Force -Path \$stagingDir | Out-Null
  Write-Log "Extracting \$zipPath"
  if (\$expectedSha256) {
    \$currentHash = (Get-FileHash -LiteralPath \$zipPath -Algorithm SHA256).Hash
    if (\$currentHash -ne \$expectedSha256) {
      throw '更新包已变化，请重新下载。'
    }
  }
  Expand-Archive -LiteralPath \$zipPath -DestinationPath \$stagingDir -Force

  # Use robocopy /E (never /MIR) so nested folders merge cleanly while preserving extra user files
  Write-Log "Syncing files to \$installDir via robocopy"
  \$prevEap = \$ErrorActionPreference
  \$ErrorActionPreference = 'Continue'
  try {
    \$roboOut = & robocopy.exe \$stagingDir \$installDir /E /IS /IT /R:10 /W:1 /NFL /NDL /NJH /NJS /NC /NS 2>&1
    \$rc = \$LASTEXITCODE
  } finally {
    \$ErrorActionPreference = \$prevEap
  }
  Write-Log "robocopy exit code=\$rc"
  if (\$rc -ge 8) {
    \$errorLines = @(\$roboOut | ForEach-Object { "\$_".Trim() } | Where-Object { \$_.Length -gt 0 })
    foreach (\$line in \$errorLines) {
      Write-Log "robocopy: \$line"
    }
    \$detail = if (\$errorLines.Count -gt 0) { (\$errorLines | Select-Object -First 3) -join ' | ' } else { "exit code \$rc" }
    throw "文件覆盖失败（robocopy exit code=\$rc）：\$detail"
  }

  Write-Log "Launching updated \$exePath"
  Start-Process -FilePath \$exePath -WorkingDirectory \$installDir
  \$updateSucceeded = \$true
  Write-Log "Update completed successfully"
} catch {
  \$errText = "\$_"
  Write-Log "ERROR: \$errText"
  \$dialogMsg = "Nexus SSH 自动更新未能完成，可能是安装目录被其他程序占用或缺少写入权限。`r`n`r`n详细信息：\$errText`r`n更新日志：\$logPath`r`n`r`n请关闭占用安装目录的程序后重新打开应用重试，或手动下载安装包替换。"
  Show-UpdateError \$dialogMsg
  throw
} finally {
  Remove-Item -LiteralPath \$stagingDir -Recurse -Force -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath \$readyPath -Force -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath \$proceedPath -Force -ErrorAction SilentlyContinue
  if (\$updateSucceeded) {
    Remove-Item -LiteralPath \$zipPath -Force -ErrorAction SilentlyContinue
  }
  if (\$vbsPath) {
    Remove-Item -LiteralPath \$vbsPath -Force -ErrorAction SilentlyContinue
  }
  if ((Split-Path -Leaf \$PSScriptRoot) -like 'windows_update_*') {
    Remove-Item -LiteralPath \$PSScriptRoot -Recurse -Force -ErrorAction SilentlyContinue
  }
}
''';
  }

  /// Hands off a verified Android APK file to the system package installer.
  /// Returns `'launched'` or `'permission_required'`.
  Future<String> launchAndroidApkInstall(String apkFilePath) async {
    if (kIsWeb || !Platform.isAndroid) {
      throw UnsupportedError('APK install is only supported on Android');
    }
    final result = await _nativeChannel.invokeMethod<String>('installApk', {
      'path': apkFilePath,
    });
    return result ?? 'launched';
  }
}

class _SingleDigestSink implements Sink<Digest> {
  Digest? _digest;

  Digest get digest => _digest!;

  @override
  void add(Digest data) {
    _digest = data;
  }

  @override
  void close() {}
}
