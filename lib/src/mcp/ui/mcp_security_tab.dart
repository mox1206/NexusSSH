import 'package:flutter/material.dart';
import 'package:nexus_ssh/src/mcp/mcp_models.dart';
import 'package:nexus_ssh/src/mcp/mcp_service.dart';
import 'package:nexus_ssh/src/mcp/ui/mcp_settings_widgets.dart';
import 'package:nexus_ssh/src/ui/app_theme.dart';

class McpSecurityTab extends StatelessWidget {
  const McpSecurityTab({
    super.key,
    required this.service,
    required this.config,
    required this.portController,
    required this.applyingPort,
    required this.onApplyPort,
  });

  final McpService service;
  final McpConfig config;
  final TextEditingController portController;
  final bool applyingPort;
  final VoidCallback onApplyPort;

  @override
  Widget build(BuildContext context) {
    final notif = config.notification;
    final isGentlePreset =
        notif.desktopNotification &&
        notif.taskbarFlash &&
        notif.sound &&
        !notif.autoFocusWindow;
    final isStrongPreset =
        notif.desktopNotification &&
        notif.taskbarFlash &&
        notif.sound &&
        notif.autoFocusWindow;
    final isSilentPreset = !notif.hasAnyAlertEnabled;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
          decoration: BoxDecoration(
            color: NexusColors.bgSurface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: NexusColors.borderSubtle),
          ),
          child: const Row(
            children: [
              Icon(
                Icons.info_outline_rounded,
                size: 14.5,
                color: NexusColors.textSecondary,
              ),
              SizedBox(width: 7),
              Expanded(
                child: Text(
                  '以下安全策略、提醒方式与监听端口为全局配置，对所有 MCP 客户端统一生效。',
                  style: TextStyle(
                    fontSize: 11.3,
                    color: NexusColors.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // 1. Access Policy
        Container(
          padding: const EdgeInsets.all(13),
          decoration: BoxDecoration(
            color: NexusColors.bgSurface,
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: NexusColors.borderSubtle),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '安全权限策略',
                style: TextStyle(
                  fontSize: 12.6,
                  fontWeight: FontWeight.w600,
                  color: NexusColors.textPrimary,
                ),
              ),
              const SizedBox(height: 9),
              Row(
                children: [
                  for (var i = 0; i < McpAccessPolicy.values.length; i++) ...[
                    if (i > 0) const SizedBox(width: 7),
                    Expanded(
                      child: McpCompactPolicyTile(
                        policy: McpAccessPolicy.values[i],
                        selected: config.policy == McpAccessPolicy.values[i],
                        onTap: () =>
                            service.setPolicy(McpAccessPolicy.values[i]),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 9),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 7,
                ),
                decoration: BoxDecoration(
                  color: NexusColors.bgCanvas,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: NexusColors.borderSubtle),
                ),
                child: Text(
                  config.policy.description,
                  style: const TextStyle(
                    fontSize: 11.3,
                    height: 1.4,
                    color: NexusColors.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ),

        const SizedBox(height: 12),

        // 2. Approval Notifications & Timeout
        Container(
          padding: const EdgeInsets.all(13),
          decoration: BoxDecoration(
            color: NexusColors.bgSurface,
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: NexusColors.borderSubtle),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Text(
                    '审批提醒设置',
                    style: TextStyle(
                      fontSize: 12.6,
                      fontWeight: FontWeight.w600,
                      color: NexusColors.textPrimary,
                    ),
                  ),
                  const Spacer(),
                  OutlinedButton.icon(
                    onPressed: () async {
                      await service.testApprovalNotification();
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            notif.hasAnyAlertEnabled
                                ? '已发送测试提醒（当前：${notif.modeSummary}）'
                                : '当前已关闭所有后台提醒，请先开启至少一项提醒方式',
                          ),
                          backgroundColor: NexusColors.bgElevated,
                          duration: const Duration(seconds: 2),
                        ),
                      );
                    },
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      minimumSize: const Size(0, 28),
                      side: const BorderSide(color: NexusColors.borderActive),
                    ),
                    icon: const Icon(Icons.notifications_outlined, size: 13.5),
                    label: const Text(
                      '测试提醒',
                      style: TextStyle(fontSize: 11.4),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  McpTabChip(
                    label: '温和提醒（默认）',
                    selected: isGentlePreset,
                    onTap: () => service.updateNotificationConfig(
                      const McpNotificationConfig(),
                    ),
                  ),
                  McpTabChip(
                    label: '强提醒（自动弹窗）',
                    selected: isStrongPreset,
                    onTap: () => service.updateNotificationConfig(
                      const McpNotificationConfig(autoFocusWindow: true),
                    ),
                  ),
                  McpTabChip(
                    label: '仅应用内弹窗',
                    selected: isSilentPreset,
                    onTap: () => service.updateNotificationConfig(
                      const McpNotificationConfig(
                        desktopNotification: false,
                        taskbarFlash: false,
                        sound: false,
                        autoFocusWindow: false,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Container(
                decoration: BoxDecoration(
                  color: NexusColors.bgCanvas,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: NexusColors.borderSubtle),
                ),
                child: Column(
                  children: [
                    McpNotificationToggleRow(
                      title: '系统桌面通知',
                      subtitle: '右下角弹出系统通知横幅，点击通知可直接唤起主窗口',
                      value: notif.desktopNotification,
                      onChanged: (v) => service.updateNotificationConfig(
                        notif.copyWith(desktopNotification: v),
                      ),
                    ),
                    const Divider(
                      height: 1,
                      thickness: 0.7,
                      color: NexusColors.borderSubtle,
                    ),
                    McpNotificationToggleRow(
                      title: '任务栏高亮闪烁',
                      subtitle: '窗口未聚焦时在任务栏持续闪烁提醒，切回窗口后自动停止',
                      value: notif.taskbarFlash,
                      onChanged: (v) => service.updateNotificationConfig(
                        notif.copyWith(taskbarFlash: v),
                      ),
                    ),
                    const Divider(
                      height: 1,
                      thickness: 0.7,
                      color: NexusColors.borderSubtle,
                    ),
                    McpNotificationToggleRow(
                      title: '系统提示音',
                      subtitle: '触发审批时播放系统提示音（高危操作将播放警告音）',
                      value: notif.sound,
                      onChanged: (v) => service.updateNotificationConfig(
                        notif.copyWith(sound: v),
                      ),
                    ),
                    const Divider(
                      height: 1,
                      thickness: 0.7,
                      color: NexusColors.borderSubtle,
                    ),
                    McpNotificationToggleRow(
                      title: '后台自动将窗口置前弹出',
                      subtitle: '自动还原并置前 Nexus SSH 窗口；默认关闭以避免打断当前打字',
                      value: notif.autoFocusWindow,
                      onChanged: (v) => service.updateNotificationConfig(
                        notif.copyWith(autoFocusWindow: v),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 11),
              Row(
                children: [
                  const Text(
                    '审批超时时间',
                    style: TextStyle(
                      fontSize: 11.8,
                      color: NexusColors.textSecondary,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final sec in const [60, 90, 180, 300])
                          McpTabChip(
                            label: '${sec}s',
                            selected: config.approvalTimeoutSec == sec,
                            onTap: () => service.updateApprovalTimeoutSec(sec),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),

        const SizedBox(height: 12),

        // 3. Network Port Configuration
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
          decoration: BoxDecoration(
            color: NexusColors.bgSurface,
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: NexusColors.borderSubtle),
          ),
          child: Row(
            children: [
              const Icon(
                Icons.lan_outlined,
                size: 16,
                color: NexusColors.textSecondary,
              ),
              const SizedBox(width: 8),
              const Text(
                '本地监听端口',
                style: TextStyle(
                  fontSize: 12.2,
                  fontWeight: FontWeight.w600,
                  color: NexusColors.textPrimary,
                ),
              ),
              const Spacer(),
              Text(
                '127.0.0.1 :',
                style: TextStyle(
                  fontFamily: NexusTheme.monospaceFontFamily,
                  fontSize: 11.8,
                  color: NexusColors.textMuted,
                ),
              ),
              const SizedBox(width: 6),
              SizedBox(
                width: 80,
                height: 30,
                child: TextField(
                  controller: portController,
                  keyboardType: TextInputType.number,
                  style: TextStyle(
                    fontFamily: NexusTheme.monospaceFontFamily,
                    fontSize: 12,
                    color: NexusColors.textPrimary,
                  ),
                  decoration: InputDecoration(
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 6,
                    ),
                    filled: true,
                    fillColor: NexusColors.bgCanvas,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(7),
                      borderSide: const BorderSide(
                        color: NexusColors.borderSubtle,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed: applyingPort ? null : onApplyPort,
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 11),
                  minimumSize: const Size(0, 30),
                  side: const BorderSide(color: NexusColors.borderActive),
                ),
                child: const Text('应用', style: TextStyle(fontSize: 11.8)),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
