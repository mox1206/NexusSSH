import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:nexus_ssh/src/desktop/desktop_context_menu_service.dart';
import 'package:nexus_ssh/src/desktop/desktop_tray_service.dart';
import 'package:nexus_ssh/src/mcp/mcp_approval_notifier.dart';
import 'package:nexus_ssh/src/mcp/mcp_gateway.dart';
import 'package:nexus_ssh/src/mcp/mcp_scope.dart';
import 'package:nexus_ssh/src/mcp/mcp_service.dart';
import 'package:nexus_ssh/src/rust/ssh_bridge.dart';
import 'package:nexus_ssh/src/security/biometric_auth_service.dart';
import 'package:nexus_ssh/src/state/app_controller.dart';
import 'package:nexus_ssh/src/ui/app_theme.dart';
import 'package:nexus_ssh/src/ui/workspace_screen.dart';
import 'package:nexus_ssh/src/update/app_update_models.dart';
import 'package:path_provider/path_provider.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();

  final backend = RustSshBackend();
  final desktopAdapter = isDesktopHostPlatform
      ? NativeDesktopWindowAdapter()
      : const NoopDesktopWindowAdapter();
  final contextMenuService = isDesktopHostPlatform
      ? NativeDesktopContextMenuService()
      : const NoopDesktopContextMenuService();
  final controller = AppController(
    backend: backend,
    desktopAdapter: desktopAdapter,
    contextMenuService: contextMenuService,
    biometricService: LocalBiometricAuthService(),
  );

  final supportDir = await _resolveAppDataDir();
  final initialLocalCwd = DesktopContextMenuService.parseOpenLocalCwdFromArgs(
    args,
  );
  await controller.initialize(supportDir, initialLocalCwd: initialLocalCwd);

  McpService? mcpService;
  if (isDesktopHostPlatform) {
    try {
      mcpService = McpService(
        gateway: AppControllerMcpGateway(controller),
        approvalNotifier: DesktopMcpApprovalNotifier(
          desktopAdapter: desktopAdapter,
        ),
        serverVersion: AppUpdateConfig.fallbackVersion,
      );
      controller.addShutdownHook(() {
        try {
          mcpService?.dispose();
        } catch (_) {}
      });
    } catch (_) {
      mcpService = null;
    }
  }

  runApp(NexusSshApp(controller: controller, mcpService: mcpService));
  WidgetsBinding.instance.addPostFrameCallback((_) {
    controller.initDesktopTray();
    controller.scheduleStartupUpdateCheck();
    if (mcpService != null) {
      unawaited(mcpService.initialize(supportDir));
    }
  });
}

Future<String> _resolveAppDataDir() async {
  try {
    final dir = await getApplicationSupportDirectory();
    return dir.path;
  } catch (_) {
    final fallback = Directory(
      '${Directory.systemTemp.path}${Platform.pathSeparator}nexus_ssh',
    );
    if (!fallback.existsSync()) {
      fallback.createSync(recursive: true);
    }
    return fallback.path;
  }
}

class NexusSshApp extends StatelessWidget {
  const NexusSshApp({
    super.key,
    required this.controller,
    this.mcpService,
  });

  final AppController controller;
  final McpService? mcpService;

  @override
  Widget build(BuildContext context) {
    return McpScope(
      service: mcpService,
      child: MaterialApp(
        title: 'Nexus SSH',
        debugShowCheckedModeBanner: false,
        theme: NexusTheme.dark(),
        home: WorkspaceScreen(controller: controller),
      ),
    );
  }
}
