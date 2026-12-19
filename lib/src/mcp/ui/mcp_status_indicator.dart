import 'package:flutter/material.dart';
import 'package:nexus_ssh/src/mcp/mcp_scope.dart';
import 'package:nexus_ssh/src/mcp/mcp_service.dart';
import 'package:nexus_ssh/src/state/app_controller.dart';
import 'package:nexus_ssh/src/ui/app_theme.dart';
import 'package:nexus_ssh/src/ui/settings_dialog.dart';

enum _McpQuickAction { openSettings, stop }

/// Compact status banner docked inside the expanded desktop sidebar (above the
/// footer utility dock) so MCP status and one-click emergency stop never
/// obscure the terminal canvas or command input area.
class McpSidebarStatusBanner extends StatelessWidget {
  const McpSidebarStatusBanner({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final service = McpScope.maybeOf(context);
    if (service == null) return const SizedBox.shrink();

    return ListenableBuilder(
      listenable: service,
      builder: (context, _) {
        if (!service.isRunning) {
          return const SizedBox.shrink();
        }
        return Padding(
          padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
          child: Material(
            color: NexusColors.bgSurface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
              side: BorderSide(
                color: NexusColors.emerald.withValues(alpha: 0.35),
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => SettingsDialog.show(
                context,
                controller: controller,
                initialSection: SettingsSection.mcp,
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(9, 7, 6, 7),
                child: Row(
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: const BoxDecoration(
                        shape: BoxShape.circle,
                        color: NexusColors.emerald,
                      ),
                    ),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text(
                            'MCP 运行中',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.4,
                              fontWeight: FontWeight.w600,
                              color: NexusColors.textPrimary,
                            ),
                          ),
                          Text(
                            '已共享 ${service.sharedTerminalCount} 个终端',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 10.3,
                              color: NexusColors.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                    _SidebarStopPill(
                      key: const ValueKey('mcp_sidebar_stop_btn'),
                      onTap: () =>
                          service.emergencyRevokeAll(stopServer: true),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Compact MCP status button with a quick action popover menu, used in the
/// collapsed desktop sidebar rail and narrow-screen top bars so MCP controls
/// never float over the terminal input area.
class McpCompactStatusButton extends StatelessWidget {
  const McpCompactStatusButton({
    super.key,
    required this.controller,
    this.size = 34,
    this.filledBackground = false,
    this.margin = EdgeInsets.zero,
  });

  final AppController controller;
  final double size;
  final bool filledBackground;
  final EdgeInsetsGeometry margin;

  @override
  Widget build(BuildContext context) {
    final service = McpScope.maybeOf(context);
    if (service == null) return const SizedBox.shrink();

    return ListenableBuilder(
      listenable: service,
      builder: (context, _) {
        if (!service.isRunning) {
          return const SizedBox.shrink();
        }
        return Padding(
          padding: margin,
          child: PopupMenuButton<_McpQuickAction>(
          tooltip: 'MCP 运行中 · 已共享 ${service.sharedTerminalCount} 个终端',
          popUpAnimationStyle: NexusTheme.crispMenuAnimationStyle,
          color: NexusColors.bgElevated,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: const BorderSide(color: NexusColors.borderActive),
          ),
          onSelected: (action) => _handleAction(context, service, action),
          itemBuilder: (_) => [
            PopupMenuItem<_McpQuickAction>(
              enabled: false,
              height: 36,
              child: Row(
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: const BoxDecoration(
                      shape: BoxShape.circle,
                      color: NexusColors.emerald,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'MCP · 已共享 ${service.sharedTerminalCount} 个终端',
                    style: const TextStyle(
                      fontSize: 11.8,
                      fontWeight: FontWeight.w600,
                      color: NexusColors.textPrimary,
                    ),
                  ),
                ],
              ),
            ),
            const PopupMenuDivider(height: 8),
            const PopupMenuItem<_McpQuickAction>(
              value: _McpQuickAction.openSettings,
              height: 36,
              child: Row(
                children: [
                  Icon(
                    Icons.tune_rounded,
                    size: 16,
                    color: NexusColors.textSecondary,
                  ),
                  SizedBox(width: 9),
                  Text(
                    '打开 MCP 设置',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: NexusColors.textPrimary,
                    ),
                  ),
                ],
              ),
            ),
            const PopupMenuItem<_McpQuickAction>(
              value: _McpQuickAction.stop,
              height: 36,
              child: Row(
                children: [
                  Icon(
                    Icons.stop_circle_outlined,
                    size: 16,
                    color: NexusColors.rose,
                  ),
                  SizedBox(width: 9),
                  Text(
                    '立即停止 MCP',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: NexusColors.rose,
                    ),
                  ),
                ],
              ),
            ),
          ],
          child: Container(
            width: size,
            height: size,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: filledBackground
                  ? NexusColors.bgSurface
                  : NexusColors.emerald.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(filledBackground ? 10 : 8),
              border: Border.all(
                color: NexusColors.emerald.withValues(alpha: 0.35),
              ),
            ),
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                const Icon(
                  Icons.hub_rounded,
                  size: 16.5,
                  color: NexusColors.emerald,
                ),
                Positioned(
                  right: -2,
                  top: -2,
                  child: Container(
                    width: 6.5,
                    height: 6.5,
                    decoration: const BoxDecoration(
                      color: NexusColors.emerald,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        );
      },
    );
  }

  void _handleAction(
    BuildContext context,
    McpService service,
    _McpQuickAction action,
  ) {
    switch (action) {
      case _McpQuickAction.openSettings:
        SettingsDialog.show(
          context,
          controller: controller,
          initialSection: SettingsSection.mcp,
        );
      case _McpQuickAction.stop:
        service.emergencyRevokeAll(stopServer: true);
    }
  }
}

class _SidebarStopPill extends StatefulWidget {
  const _SidebarStopPill({super.key, required this.onTap});

  final VoidCallback onTap;

  @override
  State<_SidebarStopPill> createState() => _SidebarStopPillState();
}

class _SidebarStopPillState extends State<_SidebarStopPill> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: '立即停止 MCP 服务并撤销授权',
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        cursor: SystemMouseCursors.click,
        child: Material(
          color: _hovered
              ? NexusColors.rose.withValues(alpha: 0.16)
              : NexusColors.bgCanvas,
          borderRadius: BorderRadius.circular(7),
          child: InkWell(
            borderRadius: BorderRadius.circular(7),
            onTap: widget.onTap,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(7),
                border: Border.all(
                  color: _hovered
                      ? NexusColors.rose.withValues(alpha: 0.5)
                      : NexusColors.borderActive,
                ),
              ),
              child: Text(
                '停止',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: _hovered
                      ? NexusColors.rose
                      : NexusColors.textSecondary,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
