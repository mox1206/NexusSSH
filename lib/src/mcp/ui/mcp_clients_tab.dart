import 'package:flutter/material.dart';
import 'package:nexus_ssh/src/mcp/mcp_models.dart';
import 'package:nexus_ssh/src/mcp/mcp_service.dart';
import 'package:nexus_ssh/src/mcp/ui/mcp_settings_widgets.dart';
import 'package:nexus_ssh/src/ui/app_theme.dart';
import 'package:nexus_ssh/src/ui/app_toast.dart';

enum _ClientConfigTab { antigravity, claudeCli, claudeJson }

class McpClientsTab extends StatefulWidget {
  const McpClientsTab({
    super.key,
    required this.service,
    required this.config,
    required this.onCopyText,
    required this.onAddClient,
    required this.onRemoveClient,
    required this.onPickSharedHosts,
  });

  final McpService service;
  final McpConfig config;
  final Future<void> Function(String label, String text) onCopyText;
  final Future<void> Function() onAddClient;
  final Future<void> Function() onRemoveClient;
  final Future<void> Function() onPickSharedHosts;

  @override
  State<McpClientsTab> createState() => _McpClientsTabState();
}

class _McpClientsTabState extends State<McpClientsTab> {
  _ClientConfigTab _clientTab = _ClientConfigTab.antigravity;
  bool _revealToken = false;
  bool _showClientConfig = false;
  String _lastClientName = '';

  McpService get service => widget.service;

  @override
  void initState() {
    super.initState();
    _lastClientName = widget.service.selectedClient;
  }

  @override
  void didUpdateWidget(covariant McpClientsTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.service.selectedClient != _lastClientName) {
      _lastClientName = widget.service.selectedClient;
      _revealToken = false;
    }
  }

  String _maskedToken(String token) {
    if (token.isEmpty) return '未生成';
    if (token.length <= 12) return '••••••••••••';
    return '${token.substring(0, 6)}••••••••${token.substring(token.length - 6)}';
  }

  @override
  Widget build(BuildContext context) {
    final cfg = widget.config;
    final isDefaultClient = service.selectedClient == McpService.defaultClient;
    final sharedHosts = service.sharedHosts;
    final validHostCount = sharedHosts.where((h) => !h.targetChanged).length;
    final tempSessions = service.tempSharedSessions;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Card 1: Client selector + token + inline integration config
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
                    '客户端身份',
                    style: TextStyle(
                      fontSize: 12.6,
                      fontWeight: FontWeight.w600,
                      color: NexusColors.textPrimary,
                    ),
                  ),
                  const SizedBox(width: 7),
                  const Expanded(
                    child: Text(
                      '每个客户端独立令牌与共享范围',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.2,
                        color: NexusColors.textMuted,
                      ),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: service.editingClients || cfg.token.isEmpty
                        ? null
                        : () async {
                            setState(() => _revealToken = false);
                            await widget.onAddClient();
                          },
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      minimumSize: const Size(0, 28),
                    ),
                    icon: const Icon(Icons.add_rounded, size: 15),
                    label: const Text(
                      '新增客户端',
                      style: TextStyle(fontSize: 11.6),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final name in service.clientNames)
                    McpClientPill(
                      label: name,
                      selected: name == service.selectedClient,
                      disabled: service.editingClients,
                      onTap: () {
                        setState(() => _revealToken = false);
                        service.selectClient(name);
                      },
                    ),
                ],
              ),
              const SizedBox(height: 11),
              const Divider(
                height: 1,
                thickness: 0.7,
                color: NexusColors.borderSubtle,
              ),
              const SizedBox(height: 10),
              // Compact Token + Integration Config action row
              Row(
                children: [
                  Expanded(
                    child: Container(
                      height: 32,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      decoration: BoxDecoration(
                        color: NexusColors.bgCanvas,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: NexusColors.borderSubtle),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.key_rounded,
                            size: 13.5,
                            color: NexusColors.textMuted,
                          ),
                          const SizedBox(width: 7),
                          Expanded(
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
                          McpCompactIconAction(
                            tooltip: _revealToken ? '隐藏令牌' : '显示令牌',
                            icon: _revealToken
                                ? Icons.visibility_off_outlined
                                : Icons.visibility_outlined,
                            onTap: () =>
                                setState(() => _revealToken = !_revealToken),
                          ),
                          McpCompactIconAction(
                            tooltip: '复制令牌',
                            icon: Icons.copy_rounded,
                            onTap: cfg.token.isEmpty
                                ? null
                                : () => widget.onCopyText(
                                      'Bearer Token',
                                      cfg.token,
                                    ),
                          ),
                          McpCompactIconAction(
                            tooltip: '重新生成此客户端令牌（旧令牌立即失效）',
                            icon: Icons.refresh_rounded,
                            onTap: service.editingClients || cfg.token.isEmpty
                                ? null
                                : () async {
                                    setState(() => _revealToken = false);
                                    final ok = await service.regenerateToken();
                                    if (!context.mounted || !ok) return;
                                    AppToast.success(
                                      context,
                                      '已重新生成访问令牌，请更新客户端配置',
                                    );
                                  },
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 7),
                  Material(
                    color: _showClientConfig
                        ? NexusColors.emerald.withValues(alpha: 0.14)
                        : NexusColors.bgCanvas,
                    borderRadius: BorderRadius.circular(8),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => setState(
                        () => _showClientConfig = !_showClientConfig,
                      ),
                      child: Container(
                        height: 32,
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: _showClientConfig
                                ? NexusColors.emerald.withValues(alpha: 0.45)
                                : NexusColors.borderSubtle,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.code_rounded,
                              size: 14,
                              color: _showClientConfig
                                  ? NexusColors.emerald
                                  : NexusColors.textSecondary,
                            ),
                            const SizedBox(width: 5),
                            Text(
                              '接入配置',
                              style: TextStyle(
                                fontSize: 11.6,
                                fontWeight: FontWeight.w600,
                                color: _showClientConfig
                                    ? NexusColors.emerald
                                    : NexusColors.textPrimary,
                              ),
                            ),
                            const SizedBox(width: 2),
                            Icon(
                              _showClientConfig
                                  ? Icons.expand_less_rounded
                                  : Icons.expand_more_rounded,
                              size: 15,
                              color: _showClientConfig
                                  ? NexusColors.emerald
                                  : NexusColors.textMuted,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (!isDefaultClient) ...[
                    const SizedBox(width: 4),
                    Tooltip(
                      message: '撤销并删除此客户端',
                      child: InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: service.editingClients
                            ? null
                            : () async {
                                setState(() => _revealToken = false);
                                await widget.onRemoveClient();
                              },
                        child: Container(
                          width: 32,
                          height: 32,
                          decoration: BoxDecoration(
                            color: NexusColors.rose.withValues(alpha: 0.08),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: NexusColors.rose.withValues(alpha: 0.3),
                            ),
                          ),
                          child: const Icon(
                            Icons.delete_outline_rounded,
                            size: 15.5,
                            color: NexusColors.rose,
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              ClipRect(
                child: AnimatedSize(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  alignment: Alignment.topCenter,
                  child: _showClientConfig
                      ? Padding(
                          padding: const EdgeInsets.only(top: 11),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Divider(
                                height: 1,
                                thickness: 0.7,
                                color: NexusColors.borderSubtle,
                              ),
                              const SizedBox(height: 10),
                              _buildClientConfigBody(),
                            ],
                          ),
                        )
                      : const SizedBox(width: double.infinity, height: 0),
                ),
              ),
            ],
          ),
        ),

        const SizedBox(height: 12),

        // Card 2: Persistent Shared Hosts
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
                    '共享主机白名单',
                    style: TextStyle(
                      fontSize: 12.6,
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
                      color: validHostCount > 0
                          ? NexusColors.emerald.withValues(alpha: 0.14)
                          : NexusColors.bgCanvas,
                      borderRadius: BorderRadius.circular(99),
                      border: Border.all(
                        color: validHostCount > 0
                            ? NexusColors.emerald.withValues(alpha: 0.35)
                            : NexusColors.borderSubtle,
                      ),
                    ),
                    child: Text(
                      '$validHostCount 台',
                      style: TextStyle(
                        fontSize: 10.6,
                        fontWeight: FontWeight.w600,
                        color: validHostCount > 0
                            ? NexusColors.emerald
                            : NexusColors.textMuted,
                      ),
                    ),
                  ),
                  const Spacer(),
                  TextButton.icon(
                    onPressed: service.savedHosts.isEmpty
                        ? null
                        : widget.onPickSharedHosts,
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      minimumSize: const Size(0, 28),
                    ),
                    icon: const Icon(Icons.add_rounded, size: 15),
                    label: const Text(
                      '添加主机',
                      style: TextStyle(fontSize: 11.6),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (sharedHosts.isEmpty)
                McpEmptyBox(
                  icon: Icons.dns_outlined,
                  message: service.savedHosts.isEmpty
                      ? '暂无已保存主机，请先在主界面添加 SSH 主机。'
                      : '尚未为「${service.selectedClient}」配置共享主机，点击右上角「添加主机」选择。',
                )
              else
                Material(
                  color: NexusColors.bgCanvas,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                    side: const BorderSide(color: NexusColors.borderSubtle),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 230),
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: sharedHosts.length,
                      separatorBuilder: (_, _) => const Divider(
                        height: 1,
                        thickness: 0.7,
                        color: NexusColors.borderSubtle,
                      ),
                      itemBuilder: (_, index) {
                        final item = sharedHosts[index];
                        return McpSharedHostRow(
                          item: item,
                          onPolicyChanged: (policy) =>
                              service.setHostPolicy(item.host.id, policy),
                          onReauthorize: () =>
                              service.reauthorizeHostGrant(item.host.id),
                          onRemove: () =>
                              service.removeHostGrant(item.host.id),
                        );
                      },
                    ),
                  ),
                ),
              if (tempSessions.isNotEmpty) ...[
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: NexusColors.amber.withValues(alpha: 0.09),
                    borderRadius: BorderRadius.circular(9),
                    border: Border.all(
                      color: NexusColors.amber.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.bolt_rounded,
                        size: 14.5,
                        color: NexusColors.amber,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '当前有 ${tempSessions.length} 个临时授权会话（仅本次有效，按高危弹窗执行）',
                          style: const TextStyle(
                            fontSize: 11.1,
                            color: NexusColors.amber,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: service.revokeTempSessions,
                        style: TextButton.styleFrom(
                          foregroundColor: NexusColors.rose,
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 7),
                          minimumSize: const Size(0, 24),
                        ),
                        child: const Text(
                          '撤销',
                          style: TextStyle(
                            fontSize: 11.2,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 7),
              const Text(
                '每个客户端可为每台白名单主机独立设置权限（仅只读 / 高危弹窗 / 完全放行），白名单主机直连无需弹窗；修改主机地址、端口或用户名后将自动暂停授权。',
                style: TextStyle(fontSize: 11, color: NexusColors.textMuted),
              ),
            ],
          ),
        ),

        const SizedBox(height: 12),
        // Card 3: Local terminal & ad-hoc discovery permissions for selected client
        Material(
          color: NexusColors.bgSurface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(13),
            side: const BorderSide(color: NexusColors.borderSubtle),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              McpCompactSwitchTile(
                icon: Icons.terminal_outlined,
                title: '允许访问本地终端',
                subtitle: service.allowLocal
                    ? '「${service.selectedClient}」可直接打开并访问本地终端，按下方权限级别控制执行'
                    : '开启后可为「${service.selectedClient}」单独配置本地终端权限',
                value: service.allowLocal,
                onChanged: (v) => service.setDiscovery(local: v),
              ),
              if (service.allowLocal)
                Padding(
                  padding: const EdgeInsets.fromLTRB(39, 0, 13, 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        alignment: WrapAlignment.start,
                        spacing: 6,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          const Text(
                            '本地终端权限：',
                            style: TextStyle(
                              fontSize: 11.2,
                              color: NexusColors.textSecondary,
                            ),
                          ),
                          for (final p in McpAccessPolicy.values)
                            McpTabChip(
                              label: p.label,
                              selected: service.localPolicy == p,
                              onTap: () => service.setLocalPolicy(p),
                            ),
                        ],
                      ),
                      const SizedBox(height: 5),
                      SizedBox(
                        height: 18,
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            service.localPolicy.description,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            strutStyle: const StrutStyle(
                              fontSize: 10.6,
                              height: 1.35,
                              forceStrutHeight: true,
                            ),
                            style: const TextStyle(
                              fontSize: 10.6,
                              height: 1.35,
                              color: NexusColors.textMuted,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              const Divider(
                height: 1,
                thickness: 0.7,
                color: NexusColors.borderSubtle,
              ),
              McpCompactSwitchTile(
                icon: Icons.dns_outlined,
                title: '允许申请临时连接未授权主机',
                subtitle: '开启后可查询非白名单主机并弹窗申请连接，同意后仅本次会话有效（按高危弹窗执行）',
                value: service.allowHostList,
                onChanged: (v) => service.setDiscovery(hosts: v),
              ),
            ],
          ),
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
        hint = '命令包含访问令牌，注意终端历史记录。优先使用个人配置文件。';
        copyLabel = 'Claude Code CLI 命令';
      case _ClientConfigTab.claudeJson:
        snippet = service.buildClaudeCodeJsonConfig();
        hint = '粘贴到个人 ~/.claude.json，避免把令牌提交到项目仓库。';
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
            McpTabChip(
              label: 'Antigravity',
              selected: _clientTab == _ClientConfigTab.antigravity,
              onTap: () =>
                  setState(() => _clientTab = _ClientConfigTab.antigravity),
            ),
            McpTabChip(
              label: 'Claude Code CLI',
              selected: _clientTab == _ClientConfigTab.claudeCli,
              onTap: () =>
                  setState(() => _clientTab = _ClientConfigTab.claudeCli),
            ),
            McpTabChip(
              label: 'Claude .mcp.json',
              selected: _clientTab == _ClientConfigTab.claudeJson,
              onTap: () =>
                  setState(() => _clientTab = _ClientConfigTab.claudeJson),
            ),
            FilledButton.tonalIcon(
              onPressed: service.config.token.isEmpty
                  ? null
                  : () => widget.onCopyText(copyLabel, snippet),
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
        const SizedBox(height: 7),
        Text(
          hint,
          style: const TextStyle(
            fontSize: 11.1,
            color: NexusColors.textSecondary,
          ),
        ),
        const SizedBox(height: 7),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: NexusColors.bgCanvas,
            borderRadius: BorderRadius.circular(9),
            border: Border.all(color: NexusColors.borderSubtle),
          ),
          child: SelectableText(
            _revealToken
                ? snippet
                : snippet.replaceFirst(
                    'Bearer ${service.config.token}',
                    'Bearer ••••••••',
                  ),
            style: TextStyle(
              fontFamily: NexusTheme.monospaceFontFamily,
              fontSize: 11.1,
              height: 1.4,
              color: NexusColors.textPrimary,
            ),
          ),
        ),
      ],
    );
  }
}
