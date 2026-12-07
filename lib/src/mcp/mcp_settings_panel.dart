import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:nexus_ssh/src/mcp/mcp_models.dart';
import 'package:nexus_ssh/src/mcp/mcp_service.dart';
import 'package:nexus_ssh/src/ui/app_theme.dart';

enum _ClientConfigTab { antigravity, claudeCli, claudeJson }

/// Self-contained MCP configuration & diagnostics panel rendered inside
/// `SettingsDialog`.
class McpSettingsPanel extends StatefulWidget {
  const McpSettingsPanel({super.key, required this.service});

  final McpService service;

  @override
  State<McpSettingsPanel> createState() => _McpSettingsPanelState();
}

class _McpSettingsPanelState extends State<McpSettingsPanel> {
  late final TextEditingController _portCtrl;
  bool _revealToken = false;
  bool _applyingPort = false;
  bool _showNotificationSettings = false;
  bool _showClientConfig = false;
  bool _showAuditLog = false;
  final Set<String> _expandedAuditIds = <String>{};
  _ClientConfigTab _clientTab = _ClientConfigTab.antigravity;

  McpService get service => widget.service;

  @override
  void initState() {
    super.initState();
    _portCtrl = TextEditingController(text: '${service.config.port}');
  }

  @override
  void dispose() {
    _portCtrl.dispose();
    super.dispose();
  }

  Future<void> _copyText(String label, String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('已复制 $label'),
        backgroundColor: NexusColors.bgElevated,
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Future<void> _applyPort() async {
    final parsed = int.tryParse(_portCtrl.text.trim());
    if (parsed == null || parsed < 1024 || parsed > 65535) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('请输入 1024 ~ 65535 之间的有效端口号'),
          backgroundColor: NexusColors.rose,
        ),
      );
      return;
    }
    setState(() => _applyingPort = true);
    try {
      final ok = await service.updatePort(parsed);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            ok ? '已应用端口 127.0.0.1:$parsed' : (service.lastError ?? '端口绑定失败'),
          ),
          backgroundColor: ok ? NexusColors.bgElevated : NexusColors.rose,
        ),
      );
    } finally {
      if (mounted) setState(() => _applyingPort = false);
    }
  }

  String _maskedToken(String token) {
    if (token.length <= 12) return '••••••••••••';
    return '${token.substring(0, 6)}••••••••${token.substring(token.length - 6)}';
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: service,
      builder: (context, _) {
        final cfg = service.config;
        final status = service.status;
        final statusColor = switch (status) {
          McpServerStatus.running => NexusColors.emerald,
          McpServerStatus.starting => NexusColors.amber,
          McpServerStatus.error => NexusColors.rose,
          McpServerStatus.stopped => NexusColors.textMuted,
        };
        final statusBadge = switch (status) {
          McpServerStatus.running => '运行中',
          McpServerStatus.starting => '启动中',
          McpServerStatus.error => '异常',
          McpServerStatus.stopped => '已停止',
        };

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '本地 MCP 服务',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: NexusColors.textPrimary,
              ),
            ),
            const SizedBox(height: 4),
            const Text(
              '通过标准 Streamable HTTP 让 Antigravity / Claude Code 安全协作控制终端与 SFTP。仅监听 127.0.0.1 且故障与核心功能完全隔离。',
              style: TextStyle(
                fontSize: 11.8,
                height: 1.45,
                color: NexusColors.textSecondary,
              ),
            ),
            const SizedBox(height: 12),

            // Service status & credentials card
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: NexusColors.bgSurface,
                borderRadius: BorderRadius.circular(13),
                border: Border.all(
                  color: status == McpServerStatus.running
                      ? NexusColors.emerald.withValues(alpha: 0.4)
                      : NexusColors.borderSubtle,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          color: statusColor.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Icon(
                          Icons.hub_rounded,
                          size: 18,
                          color: statusColor,
                        ),
                      ),
                      const SizedBox(width: 11),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                const Text(
                                  '启用本地 MCP 服务',
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                    color: NexusColors.textPrimary,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7,
                                    vertical: 1.5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: statusColor.withValues(alpha: 0.14),
                                    borderRadius: BorderRadius.circular(99),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Container(
                                        width: 6,
                                        height: 6,
                                        decoration: BoxDecoration(
                                          shape: BoxShape.circle,
                                          color: statusColor,
                                        ),
                                      ),
                                      const SizedBox(width: 5),
                                      Text(
                                        statusBadge,
                                        style: TextStyle(
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w600,
                                          color: statusColor,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 2),
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    service.endpointUrl,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontFamily:
                                          NexusTheme.monospaceFontFamily,
                                      fontSize: 11.2,
                                      color: NexusColors.textMuted,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 4),
                                InkWell(
                                  borderRadius: BorderRadius.circular(5),
                                  onTap: () => _copyText(
                                    '端点地址',
                                    service.endpointUrl,
                                  ),
                                  child: const Padding(
                                    padding: EdgeInsets.all(2),
                                    child: Icon(
                                      Icons.copy_rounded,
                                      size: 12.5,
                                      color: NexusColors.textMuted,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      if (status == McpServerStatus.error)
                        TextButton(
                          onPressed: () => service.start(),
                          child: const Text('重试'),
                        ),
                      Switch(
                        value: cfg.enabled,
                        activeThumbColor: NexusColors.emerald,
                        onChanged: (v) => service.setEnabled(v),
                      ),
                    ],
                  ),
                  if (service.lastError != null) ...[
                    const SizedBox(height: 10),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: NexusColors.rose.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: NexusColors.rose.withValues(alpha: 0.35),
                        ),
                      ),
                      child: Text(
                        service.lastError!,
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: NexusColors.rose,
                        ),
                      ),
                    ),
                  ],
                  if (service.trustedSessionIds.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: NexusColors.amber.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(9),
                        border: Border.all(
                          color: NexusColors.amber.withValues(alpha: 0.35),
                        ),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.gpp_maybe_rounded,
                            size: 15,
                            color: NexusColors.amber,
                          ),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                              '当前已有 ${service.trustedSessionIds.length} 个会话处于 AI 自动放行状态',
                              style: const TextStyle(
                                fontSize: 11.5,
                                color: NexusColors.amber,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                          TextButton(
                            onPressed: () => service.emergencyRevokeAll(),
                            style: TextButton.styleFrom(
                              foregroundColor: NexusColors.rose,
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                              ),
                            ),
                            child: const Text(
                              '全部撤销',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  const Divider(
                    height: 1,
                    thickness: 0.7,
                    color: NexusColors.borderSubtle,
                  ),
                  const SizedBox(height: 11),
                  // Compact Port + Token configuration rows
                  Row(
                    children: [
                      const SizedBox(
                        width: 58,
                        child: Text(
                          '监听端口',
                          style: TextStyle(
                            fontSize: 11.8,
                            color: NexusColors.textSecondary,
                          ),
                        ),
                      ),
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
                        width: 82,
                        height: 30,
                        child: TextField(
                          controller: _portCtrl,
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
                        onPressed: _applyingPort ? null : _applyPort,
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 11),
                          minimumSize: const Size(0, 30),
                          side: const BorderSide(
                            color: NexusColors.borderActive,
                          ),
                        ),
                        child: const Text('应用', style: TextStyle(fontSize: 11.8)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 9),
                  Row(
                    children: [
                      const SizedBox(
                        width: 58,
                        child: Text(
                          '访问令牌',
                          style: TextStyle(
                            fontSize: 11.8,
                            color: NexusColors.textSecondary,
                          ),
                        ),
                      ),
                      Expanded(
                        child: Container(
                          height: 30,
                          alignment: Alignment.centerLeft,
                          padding: const EdgeInsets.symmetric(horizontal: 9),
                          decoration: BoxDecoration(
                            color: NexusColors.bgCanvas,
                            borderRadius: BorderRadius.circular(7),
                            border: Border.all(color: NexusColors.borderSubtle),
                          ),
                          child: Text(
                            _revealToken
                                ? cfg.token
                                : _maskedToken(cfg.token),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontFamily: NexusTheme.monospaceFontFamily,
                              fontSize: 11.4,
                              color: NexusColors.textPrimary,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 2),
                      IconButton(
                        tooltip: _revealToken ? '隐藏令牌' : '显示令牌',
                        visualDensity: VisualDensity.compact,
                        onPressed: () =>
                            setState(() => _revealToken = !_revealToken),
                        icon: Icon(
                          _revealToken
                              ? Icons.visibility_off_outlined
                              : Icons.visibility_outlined,
                          size: 15.5,
                          color: NexusColors.textSecondary,
                        ),
                      ),
                      IconButton(
                        tooltip: '复制令牌',
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _copyText('Bearer Token', cfg.token),
                        icon: const Icon(
                          Icons.copy_rounded,
                          size: 15.5,
                          color: NexusColors.textSecondary,
                        ),
                      ),
                      IconButton(
                        tooltip: '重新生成令牌（旧客户端将立即失效）',
                        visualDensity: VisualDensity.compact,
                        onPressed: () {
                          service.regenerateToken();
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('已重新生成访问令牌，请更新客户端配置'),
                              backgroundColor: NexusColors.bgElevated,
                            ),
                          );
                        },
                        icon: const Icon(
                          Icons.refresh_rounded,
                          size: 15.5,
                          color: NexusColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),

            const SizedBox(height: 16),
            const Text(
              '安全权限策略',
              style: TextStyle(
                fontSize: 13.2,
                fontWeight: FontWeight.w600,
                color: NexusColors.textPrimary,
              ),
            ),
            const SizedBox(height: 8),
            for (final policy in McpAccessPolicy.values) ...[
              _PolicyOptionCard(
                policy: policy,
                selected: cfg.policy == policy,
                onTap: () => service.setPolicy(policy),
              ),
              const SizedBox(height: 6),
            ],

            const SizedBox(height: 10),
            // Collapsible Approval Notification Settings Card
            _CollapsibleSectionCard(
              icon: Icons.notifications_active_outlined,
              title: '审批提醒设置',
              subtitle: cfg.notification.modeSummary,
              expanded: _showNotificationSettings,
              onToggle: () => setState(
                () => _showNotificationSettings = !_showNotificationSettings,
              ),
              child: _buildNotificationSettingsBody(cfg),
            ),

            const SizedBox(height: 10),
            // Collapsible Client Integration Config Card
            _CollapsibleSectionCard(
              icon: Icons.integration_instructions_outlined,
              title: '客户端接入配置',
              subtitle: 'Antigravity · Claude Code',
              expanded: _showClientConfig,
              onToggle: () =>
                  setState(() => _showClientConfig = !_showClientConfig),
              child: _buildClientConfigBody(),
            ),

            const SizedBox(height: 10),
            // Collapsible Audit Log Card
            _CollapsibleSectionCard(
              icon: Icons.receipt_long_outlined,
              title: '调用审计日志',
              subtitle: '${service.auditLog.length} 条记录 · 点击条目可展开详情',
              expanded: _showAuditLog,
              onToggle: () => setState(() => _showAuditLog = !_showAuditLog),
              trailing: service.auditLog.isNotEmpty
                  ? TextButton(
                      onPressed: () {
                        _expandedAuditIds.clear();
                        service.clearAuditLog();
                      },
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      child: const Text(
                        '清空',
                        style: TextStyle(fontSize: 11.2),
                      ),
                    )
                  : null,
              child: _buildAuditLogList(),
            ),
          ],
        );
      },
    );
  }

  Widget _buildNotificationSettingsBody(McpConfig cfg) {
    final notif = cfg.notification;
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
        const Text(
          '当窗口在后台、最小化或藏于托盘且触发 MCP 审批确认时，使用以下方式提醒，避免错过确认导致超时。',
          style: TextStyle(
            fontSize: 11.3,
            height: 1.4,
            color: NexusColors.textSecondary,
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _TabChip(
              label: '温和提醒（默认）',
              selected: isGentlePreset,
              onTap: () => service.updateNotificationConfig(
                const McpNotificationConfig(),
              ),
            ),
            _TabChip(
              label: '强提醒（自动弹窗）',
              selected: isStrongPreset,
              onTap: () => service.updateNotificationConfig(
                const McpNotificationConfig(autoFocusWindow: true),
              ),
            ),
            _TabChip(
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
            OutlinedButton.icon(
              onPressed: () async {
                await service.testApprovalNotification();
                if (!mounted) return;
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
                side: const BorderSide(color: NexusColors.borderActive),
              ),
              icon: const Icon(Icons.notifications_outlined, size: 13.5),
              label: const Text('测试提醒', style: TextStyle(fontSize: 11.4)),
            ),
          ],
        ),
        const SizedBox(height: 10),
        _NotificationToggleRow(
          title: '系统桌面通知',
          subtitle: '右下角弹出系统通知横幅，点击通知可直接唤起主窗口',
          value: notif.desktopNotification,
          onChanged: (v) => service.updateNotificationConfig(
            notif.copyWith(desktopNotification: v),
          ),
        ),
        _NotificationToggleRow(
          title: '任务栏高亮闪烁',
          subtitle: '窗口未聚焦时在任务栏持续闪烁提醒，切回窗口后自动停止',
          value: notif.taskbarFlash,
          onChanged: (v) =>
              service.updateNotificationConfig(notif.copyWith(taskbarFlash: v)),
        ),
        _NotificationToggleRow(
          title: '系统提示音',
          subtitle: '触发审批时播放系统提示音（高危操作将播放警告音）',
          value: notif.sound,
          onChanged: (v) =>
              service.updateNotificationConfig(notif.copyWith(sound: v)),
        ),
        _NotificationToggleRow(
          title: '后台自动将窗口置前弹出',
          subtitle: '自动还原并置前 Nexus SSH 窗口；默认关闭以避免打断当前打字',
          value: notif.autoFocusWindow,
          onChanged: (v) => service.updateNotificationConfig(
            notif.copyWith(autoFocusWindow: v),
          ),
        ),
        const SizedBox(height: 8),
        const Divider(
          height: 1,
          thickness: 0.7,
          color: NexusColors.borderSubtle,
        ),
        const SizedBox(height: 9),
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
                    _TabChip(
                      label: '${sec}s',
                      selected: cfg.approvalTimeoutSec == sec,
                      onTap: () => service.updateApprovalTimeoutSec(sec),
                    ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildClientConfigBody() {
    final String snippet;
    final String hint;
    final String copyLabel;

    switch (_clientTab) {
      case _ClientConfigTab.antigravity:
        snippet = service.buildAntigravityConfigJson();
        hint = '粘贴到 ~/.gemini/config/mcp_config.json 的 mcpServers 中';
        copyLabel = 'Antigravity MCP 配置';
      case _ClientConfigTab.claudeCli:
        snippet = service.buildClaudeCodeCliCommand();
        hint = '在终端执行此命令即可一键注册到 Claude Code';
        copyLabel = 'Claude Code CLI 命令';
      case _ClientConfigTab.claudeJson:
        snippet = service.buildClaudeCodeJsonConfig();
        hint = '粘贴到项目根目录 .mcp.json 或 ~/.claude.json 中';
        copyLabel = 'Claude Code JSON 配置';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _TabChip(
              label: 'Antigravity',
              selected: _clientTab == _ClientConfigTab.antigravity,
              onTap: () =>
                  setState(() => _clientTab = _ClientConfigTab.antigravity),
            ),
            _TabChip(
              label: 'Claude Code CLI',
              selected: _clientTab == _ClientConfigTab.claudeCli,
              onTap: () =>
                  setState(() => _clientTab = _ClientConfigTab.claudeCli),
            ),
            _TabChip(
              label: 'Claude .mcp.json',
              selected: _clientTab == _ClientConfigTab.claudeJson,
              onTap: () =>
                  setState(() => _clientTab = _ClientConfigTab.claudeJson),
            ),
            FilledButton.tonalIcon(
              onPressed: () => _copyText(copyLabel, snippet),
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
              ),
              icon: const Icon(Icons.copy_rounded, size: 13.5),
              label: const Text('一键复制', style: TextStyle(fontSize: 11.5)),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          hint,
          style: const TextStyle(
            fontSize: 11.2,
            color: NexusColors.textSecondary,
          ),
        ),
        const SizedBox(height: 8),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: NexusColors.bgCanvas,
            borderRadius: BorderRadius.circular(9),
            border: Border.all(color: NexusColors.borderSubtle),
          ),
          child: SelectableText(
            snippet,
            style: TextStyle(
              fontFamily: NexusTheme.monospaceFontFamily,
              fontSize: 11.2,
              height: 1.4,
              color: NexusColors.textPrimary,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildAuditLogList() {
    final entries = service.auditLog;
    if (entries.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 4),
        child: Text(
          '暂无 MCP 调用记录',
          style: TextStyle(fontSize: 11.8, color: NexusColors.textMuted),
        ),
      );
    }

    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 340),
      child: ListView.separated(
        shrinkWrap: true,
        itemCount: entries.length,
        separatorBuilder: (_, _) => const SizedBox(height: 6),
        itemBuilder: (_, index) {
          final e = entries[index];
          final entryKey = e.id.isNotEmpty
              ? e.id
              : '${e.timestamp.microsecondsSinceEpoch}_$index';
          final expanded = _expandedAuditIds.contains(entryKey);
          final ts =
              '${e.timestamp.hour.toString().padLeft(2, '0')}:'
              '${e.timestamp.minute.toString().padLeft(2, '0')}:'
              '${e.timestamp.second.toString().padLeft(2, '0')}';
          final fullDetail = e.detail.trim().isNotEmpty
              ? e.detail.trim()
              : e.summary;
          final copyPayload = [
            if (e.detail.trim().isNotEmpty) e.detail.trim() else e.summary,
            if (e.errorMessage != null && e.errorMessage!.trim().isNotEmpty)
              '\n--- 错误 / 拒绝原因 ---\n${e.errorMessage!.trim()}',
          ].join();

          return Material(
            color: expanded
                ? NexusColors.bgCanvas
                : NexusColors.bgCanvas.withValues(alpha: 0.45),
            borderRadius: BorderRadius.circular(10),
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: expanded
                      ? NexusColors.borderActive
                      : NexusColors.borderSubtle.withValues(alpha: 0.8),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  InkWell(
                    borderRadius: expanded
                        ? const BorderRadius.vertical(top: Radius.circular(10))
                        : BorderRadius.circular(10),
                    onTap: () {
                      setState(() {
                        if (expanded) {
                          _expandedAuditIds.remove(entryKey);
                        } else {
                          _expandedAuditIds.add(entryKey);
                        }
                      });
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(top: 1),
                            child: Icon(
                              e.ok
                                  ? Icons.check_circle_outline
                                  : Icons.error_outline,
                              size: 14,
                              color: e.ok
                                  ? NexusColors.emerald
                                  : NexusColors.rose,
                            ),
                          ),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Text(
                                      e.toolName,
                                      style: TextStyle(
                                        fontFamily:
                                            NexusTheme.monospaceFontFamily,
                                        fontSize: 11.2,
                                        fontWeight: FontWeight.w600,
                                        color: NexusColors.textPrimary,
                                      ),
                                    ),
                                    const SizedBox(width: 7),
                                    Expanded(
                                      child: Text(
                                        [
                                          '$ts · ${e.durationMs}ms',
                                          if (e.sessionTitle != null &&
                                              e.sessionTitle!.isNotEmpty)
                                            e.sessionTitle!,
                                        ].join(' · '),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 10.5,
                                          color: NexusColors.textMuted,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  e.summary,
                                  maxLines: expanded ? 1 : 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 11.2,
                                    color: NexusColors.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 4),
                          AnimatedRotation(
                            turns: expanded ? 0.5 : 0.0,
                            duration: const Duration(milliseconds: 160),
                            curve: Curves.easeOutCubic,
                            child: const Icon(
                              Icons.expand_more_rounded,
                              size: 16,
                              color: NexusColors.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (expanded) ...[
                    const Divider(
                      height: 1,
                      thickness: 0.7,
                      color: NexusColors.borderSubtle,
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  e.sessionId != null && e.sessionId!.isNotEmpty
                                      ? '会话: ${e.sessionTitle ?? e.sessionId} (${e.sessionId})'
                                      : '完整调用详情',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 10.6,
                                    color: NexusColors.textMuted,
                                  ),
                                ),
                              ),
                              InkWell(
                                borderRadius: BorderRadius.circular(6),
                                onTap: () => _copyText('审计详情', copyPayload),
                                child: const Padding(
                                  padding: EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 2,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.copy_rounded,
                                        size: 12,
                                        color: NexusColors.textSecondary,
                                      ),
                                      SizedBox(width: 4),
                                      Text(
                                        '复制',
                                        style: TextStyle(
                                          fontSize: 10.8,
                                          color: NexusColors.textSecondary,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Container(
                            width: double.infinity,
                            constraints: const BoxConstraints(maxHeight: 200),
                            padding: const EdgeInsets.all(9),
                            decoration: BoxDecoration(
                              color: NexusColors.bgSurface,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: NexusColors.borderSubtle,
                              ),
                            ),
                            child: SingleChildScrollView(
                              child: SelectableText(
                                fullDetail,
                                style: TextStyle(
                                  fontFamily: NexusTheme.monospaceFontFamily,
                                  fontSize: 11.2,
                                  height: 1.45,
                                  color: NexusColors.textPrimary,
                                ),
                              ),
                            ),
                          ),
                          if (e.errorMessage != null &&
                              e.errorMessage!.trim().isNotEmpty) ...[
                            const SizedBox(height: 7),
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                color: NexusColors.rose.withValues(alpha: 0.1),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: NexusColors.rose.withValues(
                                    alpha: 0.35,
                                  ),
                                ),
                              ),
                              child: SelectableText(
                                e.errorMessage!.trim(),
                                style: const TextStyle(
                                  fontSize: 11.2,
                                  height: 1.4,
                                  color: NexusColors.rose,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _CollapsibleSectionCard extends StatelessWidget {
  const _CollapsibleSectionCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.expanded,
    required this.onToggle,
    required this.child,
    this.trailing,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool expanded;
  final VoidCallback onToggle;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    const radius = BorderRadius.all(Radius.circular(12));
    return Material(
      color: NexusColors.bgSurface,
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: BorderSide(
          color: expanded
              ? NexusColors.borderActive
              : NexusColors.borderSubtle,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: expanded
                ? const BorderRadius.vertical(top: Radius.circular(12))
                : radius,
            onTap: onToggle,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
              child: Row(
                children: [
                  Icon(
                    icon,
                    size: 16,
                    color: expanded
                        ? NexusColors.emerald
                        : NexusColors.textSecondary,
                  ),
                  const SizedBox(width: 9),
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 12.6,
                      fontWeight: FontWeight.w600,
                      color: NexusColors.textPrimary,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11.2,
                        color: NexusColors.textMuted,
                      ),
                    ),
                  ),
                  ?trailing,
                  AnimatedRotation(
                    turns: expanded ? 0.5 : 0.0,
                    duration: const Duration(milliseconds: 180),
                    curve: Curves.easeOutCubic,
                    child: const Icon(
                      Icons.expand_more_rounded,
                      size: 18,
                      color: NexusColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
          ClipRect(
            child: AnimatedSize(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              alignment: Alignment.topCenter,
              child: expanded
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Divider(
                          height: 1,
                          thickness: 0.7,
                          color: NexusColors.borderSubtle,
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(13, 11, 13, 13),
                          child: child,
                        ),
                      ],
                    )
                  : const SizedBox(width: double.infinity, height: 0),
            ),
          ),
        ],
      ),
    );
  }
}

class _PolicyOptionCard extends StatelessWidget {
  const _PolicyOptionCard({
    required this.policy,
    required this.selected,
    required this.onTap,
  });

  final McpAccessPolicy policy;
  final bool selected;
  final VoidCallback onTap;

  IconData get _icon => switch (policy) {
    McpAccessPolicy.readOnly => Icons.visibility_outlined,
    McpAccessPolicy.confirmWrites => Icons.verified_user_outlined,
    McpAccessPolicy.sessionAutoApprove => Icons.shield_outlined,
  };

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected
          ? NexusColors.emerald.withValues(alpha: 0.09)
          : NexusColors.bgSurface,
      borderRadius: BorderRadius.circular(11),
      child: InkWell(
        borderRadius: BorderRadius.circular(11),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(11),
            border: Border.all(
              color: selected
                  ? NexusColors.emerald.withValues(alpha: 0.5)
                  : NexusColors.borderSubtle,
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1.5),
                child: Icon(
                  _icon,
                  size: 16,
                  color: selected
                      ? NexusColors.emerald
                      : NexusColors.textSecondary,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      policy.label,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: selected
                            ? NexusColors.emerald
                            : NexusColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      policy.description,
                      style: const TextStyle(
                        fontSize: 11.2,
                        height: 1.35,
                        color: NexusColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Padding(
                padding: const EdgeInsets.only(top: 1.5),
                child: Icon(
                  selected
                      ? Icons.radio_button_checked_rounded
                      : Icons.radio_button_unchecked_rounded,
                  size: 16,
                  color: selected ? NexusColors.emerald : NexusColors.textMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TabChip extends StatelessWidget {
  const _TabChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected
          ? NexusColors.emerald.withValues(alpha: 0.14)
          : NexusColors.bgCanvas,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: selected
                  ? NexusColors.emerald.withValues(alpha: 0.45)
                  : NexusColors.borderSubtle,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11.4,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              color: selected ? NexusColors.emerald : NexusColors.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

class _NotificationToggleRow extends StatelessWidget {
  const _NotificationToggleRow({
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 12.2,
                    fontWeight: FontWeight.w500,
                    color: NexusColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  subtitle,
                  style: const TextStyle(
                    fontSize: 10.9,
                    height: 1.3,
                    color: NexusColors.textMuted,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Transform.scale(
            scale: 0.85,
            alignment: Alignment.centerRight,
            child: Switch(
              value: value,
              activeThumbColor: NexusColors.emerald,
              onChanged: onChanged,
            ),
          ),
        ],
      ),
    );
  }
}
