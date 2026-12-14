import 'package:flutter/material.dart';
import 'package:nexus_ssh/src/desktop/desktop_tray_service.dart';
import 'package:nexus_ssh/src/state/app_controller.dart';
import 'package:nexus_ssh/src/ui/app_theme.dart';
import 'package:nexus_ssh/src/ui/settings/settings_shared.dart';

class SettingsGeneralSection extends StatelessWidget {
  const SettingsGeneralSection({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final current = controller.closeBehavior;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SettingsSectionHeading(
          title: '会话与工作目录恢复',
          subtitle: '退出或更新重启后保留上次打开的标签页与工作目录（懒加载按需重连）',
        ),
        const SizedBox(height: 10),
        Material(
          color: NexusColors.bgSurface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: const BorderSide(color: NexusColors.borderSubtle),
          ),
          clipBehavior: Clip.antiAlias,
          child: SwitchListTile(
            dense: true,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 13,
              vertical: 4,
            ),
            title: const Text(
              '启动时恢复上次会话与工作目录',
              style: TextStyle(
                fontSize: 13.2,
                fontWeight: FontWeight.w600,
                color: NexusColors.textPrimary,
              ),
            ),
            subtitle: const Text(
              '重新打开时默认自动连接第一个页签（有锁屏则解锁后连接），其余页签点击切换时再自动连接',
              style: TextStyle(fontSize: 11.4, color: NexusColors.textMuted),
            ),
            value: controller.restoreSessionsOnStartup,
            onChanged: controller.setRestoreSessionsOnStartup,
          ),
        ),
        if (controller.isExplorerContextMenuSupported) ...[
          const SizedBox(height: 20),
          const SettingsSectionHeading(
            title: '系统右键菜单集成',
            subtitle: '在系统文件管理器中右键任意文件夹即可直接打开该目录的本地终端',
          ),
          const SizedBox(height: 10),
          Material(
            color: NexusColors.bgSurface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: const BorderSide(color: NexusColors.borderSubtle),
            ),
            clipBehavior: Clip.antiAlias,
            child: SwitchListTile(
              dense: true,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 13,
                vertical: 4,
              ),
              title: const Text(
                '在资源管理器右键菜单中打开终端',
                style: TextStyle(
                  fontSize: 13.2,
                  fontWeight: FontWeight.w600,
                  color: NexusColors.textPrimary,
                ),
              ),
              subtitle: Text(
                controller.explorerContextMenuHint,
                style: const TextStyle(
                  fontSize: 11.4,
                  color: NexusColors.textMuted,
                ),
              ),
              value: controller.explorerContextMenuEnabled,
              onChanged: controller.updatingExplorerContextMenu
                  ? null
                  : (enabled) async {
                      final err = await controller
                          .setExplorerContextMenuEnabled(enabled);
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            err != null
                                ? '设置系统右键菜单失败: $err'
                                : (enabled
                                      ? '已添加到资源管理器右键菜单（在 Nexus SSH 中打开终端）'
                                      : '已从资源管理器右键菜单移除'),
                          ),
                        ),
                      );
                    },
            ),
          ),
        ],
        if (controller.isDesktopTraySupported) ...[
          const SizedBox(height: 20),
          const SettingsSectionHeading(
            title: '关闭窗口行为',
            subtitle: '设置点击桌面端主窗口关闭按钮时的默认动作',
          ),
          const SizedBox(height: 12),
          _closeOptionTile(
            selected: current == DesktopCloseBehavior.ask,
            icon: Icons.help_outline_rounded,
            title: '每次询问',
            subtitle: '点击关闭按钮时弹窗选择退出或退到系统托盘',
            onTap: () => controller.setCloseBehavior(DesktopCloseBehavior.ask),
          ),
          const SizedBox(height: 8),
          _closeOptionTile(
            selected: current == DesktopCloseBehavior.minimizeToTray,
            icon: Icons.south_east_rounded,
            title: '退到系统托盘',
            subtitle: '隐藏主窗口并保持 SSH 与本地终端会话后台在线',
            onTap: () =>
                controller.setCloseBehavior(DesktopCloseBehavior.minimizeToTray),
          ),
          const SizedBox(height: 8),
          _closeOptionTile(
            selected: current == DesktopCloseBehavior.exit,
            icon: Icons.power_settings_new_rounded,
            title: '直接退出',
            subtitle: '断开所有会话并彻底关闭应用程序',
            onTap: () => controller.setCloseBehavior(DesktopCloseBehavior.exit),
          ),
        ],
      ],
    );
  }

  Widget _closeOptionTile({
    required bool selected,
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return Material(
      color: selected
          ? NexusColors.emerald.withValues(alpha: 0.13)
          : NexusColors.bgSurface,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected
                  ? NexusColors.emerald.withValues(alpha: 0.5)
                  : NexusColors.borderSubtle,
            ),
          ),
          child: Row(
            children: [
              Icon(
                icon,
                size: 18,
                color: selected
                    ? NexusColors.emerald
                    : NexusColors.textSecondary,
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: selected
                            ? NexusColors.emerald
                            : NexusColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: NexusColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              if (selected)
                const Icon(
                  Icons.check_circle_rounded,
                  size: 18,
                  color: NexusColors.emerald,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
