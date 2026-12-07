import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:nexus_ssh/src/desktop/desktop_tray_service.dart';
import 'package:nexus_ssh/src/mcp/mcp_models.dart';
import 'package:window_manager/window_manager.dart';

/// Abstraction for alerting the user when an MCP write/connect approval arrives.
/// Fault-isolated and injectable so [McpService] remains cleanly unit-testable.
abstract class McpApprovalNotifier {
  Future<void> notifyApprovalPending({
    required McpApprovalRequest request,
    required int pendingCount,
    required McpNotificationConfig config,
    bool forceShowWhenFocused = false,
  });

  Future<void> syncPendingCount(int pendingCount);

  void dispose();
}

class NoopMcpApprovalNotifier implements McpApprovalNotifier {
  const NoopMcpApprovalNotifier();

  @override
  Future<void> notifyApprovalPending({
    required McpApprovalRequest request,
    required int pendingCount,
    required McpNotificationConfig config,
    bool forceShowWhenFocused = false,
  }) async {}

  @override
  Future<void> syncPendingCount(int pendingCount) async {}

  @override
  void dispose() {}
}

/// Cross-platform desktop notifier for MCP approval prompts.
///
/// On Windows, uses the native `dev.nexusssh/desktop_alerts` channel backed by
/// Win32 APIs (`Shell_NotifyIconW` toast/balloon with click-to-focus,
/// `FlashWindowEx`, `MessageBeep`, and reliable `HWND_TOPMOST` bounce).
/// On macOS/Linux, uses `window_manager`, `osascript`/`notify-send`, and
/// `SystemSound.play`.
class DesktopMcpApprovalNotifier implements McpApprovalNotifier {
  DesktopMcpApprovalNotifier({required this.desktopAdapter});

  static const MethodChannel _alertsChannel = MethodChannel(
    'dev.nexusssh/desktop_alerts',
  );

  final DesktopWindowAdapter desktopAdapter;

  Future<bool> _isWindowForeground() async {
    if (kIsWeb) return true;
    if (Platform.isWindows) {
      try {
        final result = await _alertsChannel.invokeMethod<bool>(
          'isWindowForeground',
        );
        if (result != null) return result;
      } catch (_) {}
    }
    try {
      final win = WindowManager.instance.getCurrent();
      if (win != null) {
        return win.isVisible && !win.isMinimized && win.isFocused;
      }
    } catch (_) {}
    return false;
  }

  Future<void> _bringWindowToFront() async {
    if (kIsWeb) return;
    if (Platform.isWindows) {
      try {
        await _alertsChannel.invokeMethod<bool>('bringWindowToFront');
        return;
      } catch (_) {}
    }
    desktopAdapter.showAndFocusWindow();
  }

  Future<void> _setTaskbarFlashing(bool active) async {
    if (kIsWeb || !Platform.isWindows) return;
    try {
      await _alertsChannel.invokeMethod<bool>('setTaskbarFlashing', active);
    } catch (_) {}
  }

  Future<void> _playSound({required bool isHighRisk}) async {
    if (kIsWeb) return;
    if (Platform.isWindows) {
      try {
        await _alertsChannel.invokeMethod<bool>('playAlertSound', isHighRisk);
        return;
      } catch (_) {}
    }
    try {
      await SystemSound.play(SystemSoundType.alert);
    } catch (_) {}
  }

  Future<void> _showDesktopNotification({
    required String title,
    required String body,
    required bool isHighRisk,
  }) async {
    if (kIsWeb) return;
    if (Platform.isWindows) {
      try {
        await _alertsChannel.invokeMethod<bool>('showDesktopNotification', {
          'title': title,
          'body': body,
          'isHighRisk': isHighRisk,
        });
      } catch (_) {}
      return;
    }
    if (Platform.isLinux) {
      try {
        await Process.run('notify-send', [
          '-a',
          'Nexus SSH',
          '-u',
          isHighRisk ? 'critical' : 'normal',
          title,
          body,
        ]);
      } catch (_) {}
      return;
    }
    if (Platform.isMacOS) {
      try {
        final safeTitle = _escapeAppleScriptString(title);
        final safeBody = _escapeAppleScriptString(body);
        await Process.run('osascript', [
          '-e',
          'display notification "$safeBody" with title "$safeTitle"',
        ]);
      } catch (_) {}
    }
  }

  Future<void> _dismissDesktopNotification() async {
    if (kIsWeb || !Platform.isWindows) return;
    try {
      await _alertsChannel.invokeMethod<bool>('dismissDesktopNotification');
    } catch (_) {}
  }

  static String _escapeAppleScriptString(String raw) {
    return raw
        .replaceAll('\\', '\\\\')
        .replaceAll('"', '\\"')
        .replaceAll('\r', ' ')
        .replaceAll('\n', ' ');
  }

  static String buildNotificationTitle(McpApprovalRequest request) {
    return request.isHighRisk
        ? 'Nexus SSH · MCP 高危操作待确认'
        : 'Nexus SSH · MCP 操作待确认';
  }

  static String buildNotificationBody(
    McpApprovalRequest request, {
    required int pendingCount,
  }) {
    final header = [
      request.toolName,
      if (request.sessionTitle != null && request.sessionTitle!.isNotEmpty)
        request.sessionTitle!,
      if (pendingCount > 1) '共 $pendingCount 条待确认',
    ].join(' · ');
    final summary = request.summary.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (summary.isEmpty) return header;
    return '$header\n$summary';
  }

  @override
  Future<void> notifyApprovalPending({
    required McpApprovalRequest request,
    required int pendingCount,
    required McpNotificationConfig config,
    bool forceShowWhenFocused = false,
  }) async {
    try {
      if (pendingCount > 0) {
        desktopAdapter.setTrayTooltip('Nexus SSH · 待确认 ($pendingCount)');
      }

      if (!config.hasAnyAlertEnabled) {
        return;
      }

      final isForeground = await _isWindowForeground();
      if (isForeground && !forceShowWhenFocused) {
        return;
      }

      if (config.sound) {
        await _playSound(isHighRisk: request.isHighRisk);
      }

      if (config.taskbarFlash && !isForeground) {
        await _setTaskbarFlashing(true);
      }

      if (config.desktopNotification) {
        await _showDesktopNotification(
          title: buildNotificationTitle(request),
          body: buildNotificationBody(request, pendingCount: pendingCount),
          isHighRisk: request.isHighRisk,
        );
      }

      if (config.autoFocusWindow && !isForeground) {
        await _bringWindowToFront();
      }
    } catch (e) {
      debugPrint('MCP approval notification error ignored: $e');
    }
  }

  @override
  Future<void> syncPendingCount(int pendingCount) async {
    try {
      if (pendingCount <= 0) {
        desktopAdapter.setTrayTooltip('Nexus SSH');
        await _dismissDesktopNotification();
      } else {
        desktopAdapter.setTrayTooltip('Nexus SSH · 待确认 ($pendingCount)');
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    unawaited(syncPendingCount(0));
  }
}
