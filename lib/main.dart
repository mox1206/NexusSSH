import 'dart:async';

import 'package:flutter/material.dart';
import 'package:nexus_ssh/src/desktop/desktop_context_menu_service.dart';
import 'package:nexus_ssh/src/desktop/desktop_launch_request.dart';
import 'package:nexus_ssh/src/desktop/desktop_tray_service.dart';
import 'package:nexus_ssh/src/mcp/mcp_approval_notifier.dart';
import 'package:nexus_ssh/src/mcp/mcp_gateway.dart';
import 'package:nexus_ssh/src/mcp/mcp_scope.dart';
import 'package:nexus_ssh/src/mcp/mcp_service.dart';
import 'package:nexus_ssh/src/rust/ssh_bridge.dart';
import 'package:nexus_ssh/src/security/biometric_auth_service.dart';
import 'package:nexus_ssh/src/state/app_controller.dart';
import 'package:nexus_ssh/src/ui/app_lock_overlay.dart';
import 'package:nexus_ssh/src/ui/app_theme.dart';
import 'package:nexus_ssh/src/ui/desktop_close_dialog.dart';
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

  final String supportDir;
  try {
    supportDir = await _resolveAppDataDir();
  } catch (_) {
    runApp(
      const MaterialApp(
        home: Scaffold(body: Center(child: Text('无法访问应用数据目录，请检查权限后重试'))),
      ),
    );
    return;
  }
  final initialLaunchRequest = DesktopLaunchRequest.parseFromArgs(args);
  await controller.initialize(
    supportDir,
    initialLaunchRequest: initialLaunchRequest,
  );

  McpService? mcpService;
  if (isDesktopHostPlatform && controller.initError == null) {
    try {
      final service = McpService(
        gateway: AppControllerMcpGateway(controller),
        approvalNotifier: DesktopMcpApprovalNotifier(
          desktopAdapter: desktopAdapter,
        ),
        serverVersion: AppUpdateConfig.fallbackVersion,
      );
      mcpService = service;
      controller.addListener(service.onWorkspaceChanged);
      controller.addShutdownHook(() {
        controller.removeListener(service.onWorkspaceChanged);
        service.dispose();
      });
    } catch (_) {
      mcpService = null;
    }
  }

  runApp(NexusSshApp(controller: controller, mcpService: mcpService));
  WidgetsBinding.instance.addPostFrameCallback((_) {
    controller.initDesktopTray();
    if (controller.initError != null) return;
    controller.scheduleStartupUpdateCheck();
    if (mcpService != null) {
      unawaited(mcpService.initialize(supportDir));
    }
  });
}

Future<String> _resolveAppDataDir() async {
  return (await getApplicationSupportDirectory()).path;
}

class NexusSshApp extends StatelessWidget {
  const NexusSshApp({super.key, required this.controller, this.mcpService});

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
        builder: (context, navigator) => ListenableBuilder(
          listenable: Listenable.merge([
            controller.appLockController,
            controller.closePromptListenable,
          ]),
          child: navigator,
          builder: (context, child) {
            final locked = controller.isAppLocked;
            final shielded = controller.privacyShieldActive;
            final closing = controller.closePromptPending;
            final covered = locked || shielded || closing;
            return Stack(
              fit: StackFit.expand,
              children: [
                ExcludeSemantics(
                  excluding: covered,
                  child: ExcludeFocus(
                    excluding: covered,
                    child: IgnorePointer(ignoring: covered, child: child),
                  ),
                ),
                if (locked || shielded)
                  ExcludeSemantics(
                    key: const ValueKey('privacyLayer'),
                    excluding: closing,
                    child: ExcludeFocus(
                      excluding: closing,
                      child: IgnorePointer(
                        ignoring: closing,
                        child: Overlay.wrap(
                          child: locked
                              ? AppLockOverlay(controller: controller)
                              : const PrivacyShieldOverlay(),
                        ),
                      ),
                    ),
                  ),
                if (closing)
                  FocusScope(
                    key: const ValueKey('desktopCloseLayer'),
                    autofocus: true,
                    child: Overlay.wrap(
                      child: DesktopCloseActionOverlay(controller: controller),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
