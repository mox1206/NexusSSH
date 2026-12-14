import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:nexus_ssh/src/mcp/mcp_models.dart';
import 'package:nexus_ssh/src/mcp/mcp_service.dart';
import 'package:nexus_ssh/src/mcp/ui/mcp_audit_tab.dart';
import 'package:nexus_ssh/src/mcp/ui/mcp_clients_tab.dart';
import 'package:nexus_ssh/src/mcp/ui/mcp_security_tab.dart';
import 'package:nexus_ssh/src/mcp/ui/mcp_settings_dialogs.dart';
import 'package:nexus_ssh/src/mcp/ui/mcp_settings_widgets.dart';
import 'package:nexus_ssh/src/ui/app_theme.dart';

enum _McpPanelTab { clients, security, audit }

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
  _McpPanelTab _activeTab = _McpPanelTab.clients;
  bool _applyingPort = false;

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
    Future<void>.delayed(const Duration(seconds: 30), () async {
      try {
        if ((await Clipboard.getData(Clipboard.kTextPlain))?.text == text) {
          await Clipboard.setData(const ClipboardData(text: ''));
        }
      } catch (_) {}
    });
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('已复制 $label'),
        backgroundColor: NexusColors.bgElevated,
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Future<void> _addClient() async {
    final existing = service.clientNames
        .map((e) => e.trim().toLowerCase())
        .toSet();
    final presets = const [
      'Claude Code',
      'Antigravity',
      'Cursor',
      'Codex',
    ].where((p) => !existing.contains(p.toLowerCase())).toList(growable: false);

    final value = await showDialog<String>(
      context: context,
      builder: (ctx) => AddMcpClientDialog(presets: presets),
    );
    if (!mounted || value == null) return;
    final ok = await service.addClient(value);
    if (!mounted || ok) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(service.lastError ?? '请使用唯一的客户端名称，最多可添加 16 个客户端'),
        backgroundColor: NexusColors.bgElevated,
      ),
    );
  }

  Future<void> _removeClient() async {
    final name = service.selectedClient;
    final confirm = await showRevokeMcpClientDialog(context, clientName: name);
    if (!mounted || confirm != true || name != service.selectedClient) return;
    await service.removeClient();
  }

  Future<void> _chooseHostRoot(McpSharedHostView item) async {
    final name = service.selectedClient;
    final initialPath = item.grant.sftpRoot ?? '';
    final onlineSession = item.onlineSessionId != null
        ? service.gateway.findSession(item.onlineSessionId!)
        : null;
    final currentSftp = onlineSession?.currentSftpPath.trim() ?? '';
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => ShareRemoteDirDialog(
        clientName: name,
        sessionTitle: item.host.name,
        initialPath: initialPath,
        currentSftpPath: McpService.validPath(currentSftp) ? currentSftp : null,
      ),
    );
    if (!mounted || result == null || name != service.selectedClient) {
      return;
    }
    if (result.isNotEmpty && !McpService.validPath(result)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('请输入规范的绝对路径，例如 /app'),
          backgroundColor: NexusColors.bgElevated,
        ),
      );
      return;
    }
    service.setHostSftpRoot(item.host.id, result.isEmpty ? null : result);
  }

  Future<void> _pickSharedHosts() async {
    final name = service.selectedClient;
    final allHosts = service.savedHosts;
    final onlineHostIds = service.availableSessions
        .where((s) => !s.isLocal && s.hostId != null)
        .map((s) => s.hostId!)
        .toSet();
    final initialSelected = service.sharedHosts.map((h) => h.host.id).toSet();
    final picked = await showDialog<Set<String>>(
      context: context,
      builder: (ctx) => SelectSharedHostsDialog(
        clientName: name,
        hosts: allHosts,
        initialSelectedIds: initialSelected,
        onlineHostIds: onlineHostIds,
      ),
    );
    if (!mounted || picked == null || name != service.selectedClient) return;
    service.setSharedHosts(picked);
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

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: service,
      builder: (context, _) {
        final cfg = service.config;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildServiceHeaderBar(cfg),
            const SizedBox(height: 12),
            _buildSegmentedNav(),
            const SizedBox(height: 14),
            switch (_activeTab) {
              _McpPanelTab.clients => McpClientsTab(
                  service: service,
                  config: cfg,
                  onCopyText: _copyText,
                  onAddClient: _addClient,
                  onRemoveClient: _removeClient,
                  onChooseHostRoot: _chooseHostRoot,
                  onPickSharedHosts: _pickSharedHosts,
                ),
              _McpPanelTab.security => McpSecurityTab(
                  service: service,
                  config: cfg,
                  portController: _portCtrl,
                  applyingPort: _applyingPort,
                  onApplyPort: _applyPort,
                ),
              _McpPanelTab.audit => McpAuditTab(
                  service: service,
                  onCopyText: _copyText,
                ),
            },
          ],
        );
      },
    );
  }

  Widget _buildServiceHeaderBar(McpConfig cfg) {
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

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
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
                          '本地 MCP 服务',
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
                    InkWell(
                      borderRadius: BorderRadius.circular(5),
                      onTap: () => _copyText('端点地址', service.endpointUrl),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 1),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: Text(
                                service.endpointUrl,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontFamily: NexusTheme.monospaceFontFamily,
                                  fontSize: 11.2,
                                  color: NexusColors.textMuted,
                                ),
                              ),
                            ),
                            const SizedBox(width: 5),
                            const Icon(
                              Icons.copy_rounded,
                              size: 12,
                              color: NexusColors.textMuted,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (status == McpServerStatus.error) ...[
                TextButton(
                  onPressed: () => service.start(),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  child: const Text('重试', style: TextStyle(fontSize: 12)),
                ),
                const SizedBox(width: 2),
              ],
              Switch(
                value: cfg.enabled,
                activeThumbColor: NexusColors.emerald,
                onChanged: (v) => service.setEnabled(v),
              ),
            ],
          ),
          if (service.lastError != null) ...[
            const SizedBox(height: 9),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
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
                  fontSize: 11.4,
                  color: NexusColors.rose,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSegmentedNav() {
    final sharedCount = service.sharedHostCount;
    final auditCount = service.auditLog.length;

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: NexusColors.bgSurface,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: NexusColors.borderSubtle),
      ),
      child: Row(
        children: [
          Expanded(
            child: McpSegmentNavButton(
              icon: Icons.devices_other_rounded,
              label: '客户端与共享',
              badge: sharedCount > 0 ? '$sharedCount' : null,
              badgeHighlight: true,
              selected: _activeTab == _McpPanelTab.clients,
              onTap: () => setState(() => _activeTab = _McpPanelTab.clients),
            ),
          ),
          const SizedBox(width: 3),
          Expanded(
            child: McpSegmentNavButton(
              icon: Icons.shield_outlined,
              label: '安全与提醒',
              selected: _activeTab == _McpPanelTab.security,
              onTap: () => setState(() => _activeTab = _McpPanelTab.security),
            ),
          ),
          const SizedBox(width: 3),
          Expanded(
            child: McpSegmentNavButton(
              icon: Icons.receipt_long_outlined,
              label: '审计日志',
              badge: auditCount > 0 ? '$auditCount' : null,
              selected: _activeTab == _McpPanelTab.audit,
              onTap: () => setState(() => _activeTab = _McpPanelTab.audit),
            ),
          ),
        ],
      ),
    );
  }
}
