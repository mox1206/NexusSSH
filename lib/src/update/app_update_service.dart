import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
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
    HttpClient Function()? httpClientFactory,
    Future<Directory> Function()? tempDirProvider,
    MethodChannel? nativeChannel,
  }) : _httpClientFactory = httpClientFactory ?? HttpClient.new,
       _tempDirProvider = tempDirProvider ?? getTemporaryDirectory,
       _nativeChannel =
           nativeChannel ??
           const MethodChannel('dev.nexusssh.nexus_ssh/updater');

  final String manifestUrl;
  final HttpClient Function() _httpClientFactory;
  final Future<Directory> Function() _tempDirProvider;
  final MethodChannel _nativeChannel;

  static const Duration _connectTimeout = Duration(seconds: 15);
  static const Duration _requestTimeout = Duration(seconds: 25);

  /// Normalizes an optional mirror prefix and prepends it to GitHub URLs.
  /// Example: `https://gh-proxy.com/` + `https://github.com/a/b` -> `https://gh-proxy.com/https://github.com/a/b`.
  static String applyMirrorPrefix(String rawUrl, String mirrorPrefix) {
    final trimmedPrefix = mirrorPrefix.trim();
    if (trimmedPrefix.isEmpty) return rawUrl;
    final prefixUri = Uri.tryParse(trimmedPrefix);
    if (prefixUri == null ||
        (prefixUri.scheme != 'https' && prefixUri.scheme != 'http')) {
      return rawUrl;
    }
    final normalized = trimmedPrefix.endsWith('/')
        ? trimmedPrefix
        : '$trimmedPrefix/';
    return '$normalized$rawUrl';
  }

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

  /// Fetches and parses `latest.json` from GitHub Releases (or via optional mirror).
  Future<UpdateManifest> fetchLatestManifest({String mirrorPrefix = ''}) async {
    final targetUrl = applyMirrorPrefix(manifestUrl, mirrorPrefix);
    final uri = Uri.parse(targetUrl);
    final client = _httpClientFactory()..connectionTimeout = _connectTimeout;
    try {
      final request = await client.getUrl(uri).timeout(_requestTimeout);
      request.headers.set(HttpHeaders.userAgentHeader, 'NexusSSH-Updater/1.0');
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final response = await request.close().timeout(_requestTimeout);

      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        throw HttpException(
          '检查更新失败（HTTP ${response.statusCode}）',
          uri: uri,
        );
      }

      final body = await response
          .transform(utf8.decoder)
          .join()
          .timeout(_requestTimeout);
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('更新清单格式无效');
      }
      return UpdateManifest.fromJson(decoded);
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
    final safeName = p.basename(asset.fileName);
    if (safeName.isEmpty || safeName == '.' || safeName == '..') {
      throw const FormatException('更新包文件名非法');
    }

    final baseTemp = await _tempDirProvider();
    final updateDir = Directory(p.join(baseTemp.path, 'nexus_ssh_updates'));
    if (!updateDir.existsSync()) {
      await updateDir.create(recursive: true);
    }

    final finalFile = File(p.join(updateDir.path, safeName));
    final partFile = File(p.join(updateDir.path, '$safeName.part'));

    // Reuse an already downloaded file if its SHA-256 matches exactly.
    if (finalFile.existsSync() && asset.sha256.isNotEmpty) {
      onVerifying?.call();
      final existingHash = await computeFileSha256(finalFile);
      if (existingHash == asset.sha256.toLowerCase()) {
        final existingSize = await finalFile.length();
        onProgress?.call(existingSize, existingSize);
        return finalFile.path;
      }
      await finalFile.delete();
    }

    if (partFile.existsSync()) {
      await partFile.delete();
    }

    final targetUrl = applyMirrorPrefix(asset.url, mirrorPrefix);
    final uri = Uri.parse(targetUrl);
    final client = _httpClientFactory()..connectionTimeout = _connectTimeout;
    IOSink? sink;

    try {
      final request = await client.getUrl(uri).timeout(_requestTimeout);
      request.headers.set(HttpHeaders.userAgentHeader, 'NexusSSH-Updater/1.0');
      final response = await request.close().timeout(_requestTimeout);

      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        throw HttpException(
          '下载更新包失败（HTTP ${response.statusCode}）',
          uri: uri,
        );
      }

      final totalBytes = response.contentLength > 0
          ? response.contentLength
          : asset.size;
      var receivedBytes = 0;

      final digestSink = _SingleDigestSink();
      final shaInput = sha256.startChunkedConversion(digestSink);
      sink = partFile.openWrite();

      var lastReportMs = 0;
      await for (final chunk in response) {
        sink.add(chunk);
        shaInput.add(chunk);
        receivedBytes += chunk.length;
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
      final expectedHash = asset.sha256.trim().toLowerCase();
      if (expectedHash.isNotEmpty && actualHash != expectedHash) {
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
    required VoidCallback onRequestExit,
  }) async {
    if (kIsWeb || !Platform.isWindows) {
      throw UnsupportedError('Windows self-update is only supported on Windows');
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

    final scriptDir = zipFile.parent;
    final scriptFile = File(p.join(scriptDir.path, 'apply_nexus_update.ps1'));
    final vbsFile = File(p.join(scriptDir.path, 'launch_nexus_update.vbs'));
    final logFile = File(p.join(scriptDir.path, 'update.log'));
    final stagingDir = p.join(
      scriptDir.path,
      'staging_${DateTime.now().millisecondsSinceEpoch}',
    );

    // Write UTF-8 with BOM so Windows PowerShell 5.1 parses Unicode paths accurately
    final scriptContent = buildWindowsUpdaterScript(
      targetPid: pid,
      zipPath: zipFile.path,
      stagingDir: stagingDir,
      installDir: installDir,
      exePath: exePath,
      logPath: logFile.path,
      vbsPath: vbsFile.path,
    );
    await scriptFile.writeAsBytes(
      <int>[0xEF, 0xBB, 0xBF, ...utf8.encode(scriptContent)],
      flush: true,
    );

    // Use wscript.exe (GUI subsystem) so detached launch from Flutter GUI never
    // fails under DETACHED_PROCESS stdio rules and flashes zero console windows.
    // Explicitly set workingDirectory to scriptDir so the updater process never
    // inherits a directory handle on installDir.
    await vbsFile.writeAsString(buildWindowsVbsLauncher(), encoding: ascii);

    try {
      await Process.start(
        'wscript.exe',
        ['//B', '//Nologo', vbsFile.path, scriptFile.path],
        workingDirectory: scriptDir.path,
        mode: ProcessStartMode.detached,
      );
    } catch (_) {
      // Fallback when Windows Script Host is disabled by enterprise policy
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
          scriptFile.path,
        ],
        workingDirectory: scriptDir.path,
        mode: ProcessStartMode.detached,
        runInShell: true,
      );
    }

    onRequestExit();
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
  foreach (\$proc in @(Get-Process -Name \$processBaseName -ErrorAction SilentlyContinue)) {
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
  if (Test-Path \$stagingDir) {
    Remove-Item -Recurse -Force \$stagingDir
  }
  New-Item -ItemType Directory -Force -Path \$stagingDir | Out-Null
  Write-Log "Extracting \$zipPath"
  Expand-Archive -Path \$zipPath -DestinationPath \$stagingDir -Force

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
  Remove-Item -Recurse -Force \$stagingDir -ErrorAction SilentlyContinue
  if (\$updateSucceeded) {
    Remove-Item -Force \$zipPath -ErrorAction SilentlyContinue
  }
  if (\$vbsPath) {
    Remove-Item -Force \$vbsPath -ErrorAction SilentlyContinue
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
