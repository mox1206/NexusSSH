import 'package:flutter/material.dart';
import 'package:nexus_ssh/src/mcp/mcp_gateway.dart';
import 'package:nexus_ssh/src/mcp/mcp_service.dart';
import 'package:nexus_ssh/src/mcp/ui/mcp_settings_widgets.dart';
import 'package:nexus_ssh/src/ui/app_theme.dart';
import 'package:nexus_ssh/src/ui/widgets/nexus_dialog_shell.dart';

Future<bool?> showRevokeMcpClientDialog(
  BuildContext context, {
  required String clientName,
}) {
  return showDialog<bool>(
    context: context,
    builder: (ctx) => NexusDialogShell(
      icon: Icons.delete_outline_rounded,
      iconColor: NexusColors.rose,
      title: '撤销客户端令牌',
      maxWidth: 390,
      body: Padding(
        padding: const EdgeInsets.fromLTRB(18, 14, 18, 16),
        child: Text(
          '将删除「$clientName」及其终端与目录共享权限，使用旧令牌的配置将立即无法连接。',
          style: const TextStyle(
            fontSize: 12.5,
            height: 1.5,
            color: NexusColors.textSecondary,
          ),
        ),
      ),
      footer: Padding(
        padding: const EdgeInsets.fromLTRB(18, 0, 18, 16),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            const SizedBox(width: 8),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: NexusColors.rose,
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('确认撤销'),
            ),
          ],
        ),
      ),
    ),
  );
}

class SelectSharedHostsDialog extends StatefulWidget {
  const SelectSharedHostsDialog({
    super.key,
    required this.clientName,
    required this.hosts,
    required this.initialSelectedIds,
    required this.onlineHostIds,
  });

  final String clientName;
  final List<McpHostSummary> hosts;
  final Set<String> initialSelectedIds;
  final Set<String> onlineHostIds;

  @override
  State<SelectSharedHostsDialog> createState() =>
      _SelectSharedHostsDialogState();
}

class _SelectSharedHostsDialogState extends State<SelectSharedHostsDialog> {
  final TextEditingController _searchCtrl = TextEditingController();
  late final Set<String> _selected;

  @override
  void initState() {
    super.initState();
    _selected = Set<String>.from(widget.initialSelectedIds);
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  List<McpHostSummary> get _filtered {
    final q = _searchCtrl.text.trim().toLowerCase();
    if (q.isEmpty) return widget.hosts;
    return widget.hosts
        .where((h) {
          return h.name.toLowerCase().contains(q) ||
              h.host.toLowerCase().contains(q) ||
              h.username.toLowerCase().contains(q) ||
              h.group.toLowerCase().contains(q);
        })
        .toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final items = _filtered;

    return NexusDialogShell(
      icon: Icons.dns_rounded,
      title: '选择共享主机',
      subtitle: '为「${widget.clientName}」配置持久化共享白名单',
      maxWidth: 460,
      body: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _searchCtrl,
                    onChanged: (_) => setState(() {}),
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: NexusColors.textPrimary,
                    ),
                    decoration: InputDecoration(
                      hintText: '搜索主机名称、地址或分组...',
                      hintStyle: const TextStyle(
                        fontSize: 12,
                        color: NexusColors.textMuted,
                      ),
                      prefixIcon: const Icon(
                        Icons.search_rounded,
                        size: 16,
                        color: NexusColors.textMuted,
                      ),
                      prefixIconConstraints: const BoxConstraints(
                        minWidth: 36,
                        minHeight: 34,
                      ),
                      filled: true,
                      fillColor: NexusColors.bgSurface,
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 9,
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(9),
                        borderSide: const BorderSide(
                          color: NexusColors.borderSubtle,
                        ),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(9),
                        borderSide: BorderSide(
                          color: NexusColors.emerald.withValues(alpha: 0.7),
                        ),
                      ),
                    ),
                  ),
                ),
                if (_selected.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: () => setState(() => _selected.clear()),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    child: const Text('清空', style: TextStyle(fontSize: 11.5)),
                  ),
                ],
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Material(
              color: NexusColors.bgSurface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(11),
                side: const BorderSide(color: NexusColors.borderSubtle),
              ),
              clipBehavior: Clip.antiAlias,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 300),
                child: items.isEmpty
                    ? const Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 28,
                        ),
                        child: Center(
                          child: Text(
                            '没有匹配的已保存主机',
                            style: TextStyle(
                              fontSize: 12,
                              color: NexusColors.textMuted,
                            ),
                          ),
                        ),
                      )
                    : ListView.separated(
                        shrinkWrap: true,
                        itemCount: items.length,
                        separatorBuilder: (_, _) => const Divider(
                          height: 1,
                          thickness: 0.7,
                          color: NexusColors.borderSubtle,
                        ),
                        itemBuilder: (_, index) {
                          final h = items[index];
                          final checked = _selected.contains(h.id);
                          final online = widget.onlineHostIds.contains(h.id);
                          return InkWell(
                            onTap: () {
                              setState(() {
                                if (checked) {
                                  _selected.remove(h.id);
                                } else {
                                  _selected.add(h.id);
                                }
                              });
                            },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 9,
                              ),
                              child: Row(
                                children: [
                                  Container(
                                    width: 18,
                                    height: 18,
                                    decoration: BoxDecoration(
                                      color: checked
                                          ? NexusColors.emerald
                                          : Colors.transparent,
                                      borderRadius: BorderRadius.circular(5),
                                      border: Border.all(
                                        color: checked
                                            ? NexusColors.emerald
                                            : NexusColors.borderActive,
                                        width: 1.4,
                                      ),
                                    ),
                                    child: checked
                                        ? const Icon(
                                            Icons.check_rounded,
                                            size: 13,
                                            color: NexusColors.bgCanvas,
                                          )
                                        : null,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Flexible(
                                              child: Text(
                                                h.name,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: 12.4,
                                                  fontWeight: FontWeight.w600,
                                                  color: checked
                                                      ? NexusColors.textPrimary
                                                      : NexusColors
                                                            .textSecondary,
                                                ),
                                              ),
                                            ),
                                            if (online) ...[
                                              const SizedBox(width: 6),
                                              Container(
                                                width: 6,
                                                height: 6,
                                                decoration: const BoxDecoration(
                                                  shape: BoxShape.circle,
                                                  color: NexusColors.emerald,
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                        const SizedBox(height: 1.5),
                                        Text(
                                          '${h.username}@${h.host}:${h.port}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontFamily:
                                                NexusTheme.monospaceFontFamily,
                                            fontSize: 10.8,
                                            color: NexusColors.textMuted,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  if (h.group.trim().isNotEmpty) ...[
                                    const SizedBox(width: 8),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 7,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: NexusColors.bgCanvas,
                                        borderRadius: BorderRadius.circular(6),
                                        border: Border.all(
                                          color: NexusColors.borderSubtle,
                                        ),
                                      ),
                                      child: Text(
                                        h.group,
                                        style: const TextStyle(
                                          fontSize: 10.2,
                                          color: NexusColors.textMuted,
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ),
          ),
        ],
      ),
      footer: Padding(
        padding: const EdgeInsets.fromLTRB(18, 14, 18, 16),
        child: Row(
          children: [
            Text(
              '已选 ${_selected.length} / ${widget.hosts.length} 台',
              style: const TextStyle(
                fontSize: 11.4,
                color: NexusColors.textMuted,
              ),
            ),
            const Spacer(),
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('取消'),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(_selected),
              style: FilledButton.styleFrom(
                backgroundColor: NexusColors.emerald,
                foregroundColor: NexusColors.bgCanvas,
              ),
              child: const Text(
                '保存白名单',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class AddMcpClientDialog extends StatefulWidget {
  const AddMcpClientDialog({super.key, required this.presets});

  final List<String> presets;

  @override
  State<AddMcpClientDialog> createState() => _AddMcpClientDialogState();
}

class _AddMcpClientDialogState extends State<AddMcpClientDialog> {
  final TextEditingController _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _submit() {
    final trimmed = _ctrl.text.trim();
    if (trimmed.isEmpty) return;
    Navigator.of(context).pop(trimmed);
  }

  @override
  Widget build(BuildContext context) {
    final canSubmit = _ctrl.text.trim().isNotEmpty;

    return NexusDialogShell(
      icon: Icons.person_add_alt_1_rounded,
      title: '新增 MCP 客户端',
      subtitle: '为不同 AI 客户端分配独立令牌与共享范围',
      maxWidth: 420,
      body: Padding(
        padding: const EdgeInsets.fromLTRB(18, 15, 18, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '客户端名称',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: NexusColors.textSecondary,
              ),
            ),
            const SizedBox(height: 7),
            TextField(
              controller: _ctrl,
              autofocus: true,
              maxLength: 32,
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _submit(),
              style: const TextStyle(
                fontSize: 13,
                color: NexusColors.textPrimary,
              ),
              decoration: InputDecoration(
                hintText: '例如 Claude Code、Antigravity、Cursor',
                hintStyle: const TextStyle(
                  fontSize: 12.2,
                  color: NexusColors.textMuted,
                ),
                counterStyle: const TextStyle(
                  fontSize: 10.5,
                  color: NexusColors.textMuted,
                ),
                filled: true,
                fillColor: NexusColors.bgSurface,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 11,
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: const BorderSide(color: NexusColors.borderSubtle),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide(
                    color: NexusColors.emerald.withValues(alpha: 0.7),
                    width: 1.2,
                  ),
                ),
              ),
            ),
            if (widget.presets.isNotEmpty) ...[
              const SizedBox(height: 6),
              Row(
                children: [
                  const Text(
                    '快速填入',
                    style: TextStyle(
                      fontSize: 11,
                      color: NexusColors.textMuted,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final preset in widget.presets)
                          McpTabChip(
                            label: preset,
                            selected: _ctrl.text.trim() == preset,
                            onTap: () {
                              setState(() {
                                _ctrl.text = preset;
                                _ctrl.selection = TextSelection.collapsed(
                                  offset: preset.length,
                                );
                              });
                            },
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: NexusColors.bgSurface,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(color: NexusColors.borderSubtle),
              ),
              child: const Row(
                children: [
                  Icon(
                    Icons.lock_outline_rounded,
                    size: 14,
                    color: NexusColors.textSecondary,
                  ),
                  SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      '创建后自动生成专属 Bearer 令牌，默认不共享任何终端与目录。',
                      style: TextStyle(
                        fontSize: 11.2,
                        height: 1.35,
                        color: NexusColors.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      footer: Padding(
        padding: const EdgeInsets.fromLTRB(18, 2, 18, 16),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('取消'),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: canSubmit ? _submit : null,
              style: FilledButton.styleFrom(
                backgroundColor: NexusColors.emerald,
                foregroundColor: NexusColors.bgCanvas,
                disabledBackgroundColor: NexusColors.bgSurface,
                disabledForegroundColor: NexusColors.textMuted,
              ),
              child: const Text(
                '创建客户端',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class ShareRemoteDirDialog extends StatefulWidget {
  const ShareRemoteDirDialog({
    super.key,
    required this.clientName,
    required this.sessionTitle,
    required this.initialPath,
    this.currentSftpPath,
  });

  final String clientName;
  final String sessionTitle;
  final String initialPath;
  final String? currentSftpPath;

  @override
  State<ShareRemoteDirDialog> createState() => _ShareRemoteDirDialogState();
}

class _ShareRemoteDirDialogState extends State<ShareRemoteDirDialog> {
  late final TextEditingController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.initialPath);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  String get _trimmed => _ctrl.text.trim();
  bool get _isValid => _trimmed.isNotEmpty && McpService.validPath(_trimmed);
  bool get _showInvalidHint =>
      _trimmed.isNotEmpty && !McpService.validPath(_trimmed);

  void _submit() {
    if (!_isValid) return;
    Navigator.of(context).pop(_trimmed);
  }

  void _fillPath(String path) {
    setState(() {
      _ctrl.text = path;
      _ctrl.selection = TextSelection.collapsed(offset: path.length);
    });
  }

  @override
  Widget build(BuildContext context) {
    final quickPaths = <String>[
      if (widget.currentSftpPath != null && widget.currentSftpPath!.isNotEmpty)
        widget.currentSftpPath!,
      for (final p in const ['/app', '/srv', '/var/www', '/home', '/tmp'])
        if (p != widget.currentSftpPath) p,
    ];
    final hadInitialShare = widget.initialPath.trim().isNotEmpty;

    return NexusDialogShell(
      icon: Icons.folder_shared_outlined,
      title: '共享远程目录',
      subtitle: '「${widget.clientName}」· ${widget.sessionTitle}',
      maxWidth: 430,
      body: Padding(
        padding: const EdgeInsets.fromLTRB(18, 15, 18, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '远程绝对路径',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: NexusColors.textSecondary,
              ),
            ),
            const SizedBox(height: 7),
            TextField(
              controller: _ctrl,
              autofocus: true,
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _submit(),
              style: TextStyle(
                fontFamily: NexusTheme.monospaceFontFamily,
                fontSize: 12.8,
                color: NexusColors.textPrimary,
              ),
              decoration: InputDecoration(
                hintText: '/app',
                hintStyle: TextStyle(
                  fontFamily: NexusTheme.monospaceFontFamily,
                  fontSize: 12.4,
                  color: NexusColors.textMuted,
                ),
                prefixIcon: const Icon(
                  Icons.folder_open_rounded,
                  size: 16,
                  color: NexusColors.textMuted,
                ),
                prefixIconConstraints: const BoxConstraints(
                  minWidth: 36,
                  minHeight: 36,
                ),
                filled: true,
                fillColor: NexusColors.bgSurface,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 11,
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide(
                    color: _showInvalidHint
                        ? NexusColors.rose.withValues(alpha: 0.65)
                        : NexusColors.borderSubtle,
                  ),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide(
                    color: _showInvalidHint
                        ? NexusColors.rose
                        : NexusColors.emerald.withValues(alpha: 0.7),
                    width: 1.2,
                  ),
                ),
              ),
            ),
            if (_showInvalidHint) ...[
              const SizedBox(height: 5),
              const Text(
                '请输入以 / 开头的规范绝对路径，且不包含 .. 等相对段',
                style: TextStyle(fontSize: 11, color: NexusColors.rose),
              ),
            ],
            const SizedBox(height: 10),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.only(top: 5),
                  child: Text(
                    '快捷路径',
                    style: TextStyle(
                      fontSize: 11,
                      color: NexusColors.textMuted,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final path in quickPaths)
                        McpTabChip(
                          label: path == widget.currentSftpPath
                              ? '当前: $path'
                              : path,
                          selected: _trimmed == path,
                          onTap: () => _fillPath(path),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: NexusColors.bgSurface,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(color: NexusColors.borderSubtle),
              ),
              child: const Row(
                children: [
                  Icon(
                    Icons.verified_user_outlined,
                    size: 14,
                    color: NexusColors.textSecondary,
                  ),
                  SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      '授权后可直接读取此目录及子目录内容，任何文件写入操作仍需审批确认。',
                      style: TextStyle(
                        fontSize: 11.2,
                        height: 1.35,
                        color: NexusColors.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      footer: Padding(
        padding: const EdgeInsets.fromLTRB(18, 2, 18, 16),
        child: Row(
          children: [
            if (hadInitialShare)
              TextButton.icon(
                onPressed: () => Navigator.of(context).pop(''),
                style: TextButton.styleFrom(
                  foregroundColor: NexusColors.rose,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                icon: const Icon(Icons.link_off_rounded, size: 15),
                label: const Text('取消共享'),
              ),
            const Spacer(),
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('取消'),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: _isValid ? _submit : null,
              style: FilledButton.styleFrom(
                backgroundColor: NexusColors.emerald,
                foregroundColor: NexusColors.bgCanvas,
                disabledBackgroundColor: NexusColors.bgSurface,
                disabledForegroundColor: NexusColors.textMuted,
              ),
              child: const Text(
                '确认授权',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
