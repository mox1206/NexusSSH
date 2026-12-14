import 'package:flutter/material.dart';
import 'package:nexus_ssh/src/mcp/mcp_models.dart';
import 'package:nexus_ssh/src/mcp/mcp_service.dart';
import 'package:nexus_ssh/src/mcp/ui/mcp_settings_widgets.dart';
import 'package:nexus_ssh/src/ui/app_theme.dart';

class McpAuditTab extends StatefulWidget {
  const McpAuditTab({
    super.key,
    required this.service,
    required this.onCopyText,
  });

  final McpService service;
  final Future<void> Function(String label, String text) onCopyText;

  @override
  State<McpAuditTab> createState() => _McpAuditTabState();
}

class _McpAuditTabState extends State<McpAuditTab> {
  bool _auditOnlyFailed = false;
  final Set<String> _expandedAuditIds = <String>{};

  @override
  Widget build(BuildContext context) {
    final allEntries = widget.service.auditLog;
    final failedCount = allEntries.where((e) => !e.ok).length;
    final entries = _auditOnlyFailed
        ? allEntries.where((e) => !e.ok).toList(growable: false)
        : allEntries;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            McpTabChip(
              label: '全部 (${allEntries.length})',
              selected: !_auditOnlyFailed,
              onTap: () => setState(() => _auditOnlyFailed = false),
            ),
            const SizedBox(width: 6),
            McpTabChip(
              label: '仅失败 ($failedCount)',
              selected: _auditOnlyFailed,
              onTap: () => setState(() => _auditOnlyFailed = true),
            ),
            const Spacer(),
            if (allEntries.isNotEmpty)
              TextButton.icon(
                onPressed: () {
                  _expandedAuditIds.clear();
                  widget.service.clearAuditLog();
                },
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                icon: const Icon(Icons.delete_sweep_outlined, size: 15),
                label: const Text('清空', style: TextStyle(fontSize: 11.6)),
              ),
          ],
        ),
        const SizedBox(height: 10),
        if (entries.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 24),
            decoration: BoxDecoration(
              color: NexusColors.bgSurface,
              borderRadius: BorderRadius.circular(13),
              border: Border.all(color: NexusColors.borderSubtle),
            ),
            child: McpEmptyBox(
              icon: Icons.receipt_long_outlined,
              message: _auditOnlyFailed ? '暂无失败的 MCP 调用记录' : '暂无 MCP 调用记录',
            ),
          )
        else
          ListView.separated(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: entries.length,
            separatorBuilder: (_, _) => const SizedBox(height: 7),
            itemBuilder: (_, index) =>
                _buildAuditEntryCard(entries[index], index),
          ),
      ],
    );
  }

  Widget _buildAuditEntryCard(McpAuditEntry e, int index) {
    final entryKey = e.id.isNotEmpty
        ? e.id
        : '${e.timestamp.microsecondsSinceEpoch}_$index';
    final expanded = _expandedAuditIds.contains(entryKey);
    final ts =
        '${e.timestamp.hour.toString().padLeft(2, '0')}:'
        '${e.timestamp.minute.toString().padLeft(2, '0')}:'
        '${e.timestamp.second.toString().padLeft(2, '0')}';
    final fullDetail = e.detail.trim().isNotEmpty ? e.detail.trim() : e.summary;
    final copyPayload = [
      if (e.detail.trim().isNotEmpty) e.detail.trim() else e.summary,
      if (e.errorMessage != null && e.errorMessage!.trim().isNotEmpty)
        '\n--- 错误 / 拒绝原因 ---\n${e.errorMessage!.trim()}',
    ].join();

    return Material(
      color: NexusColors.bgSurface,
      borderRadius: BorderRadius.circular(11),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(11),
          border: Border.all(
            color: expanded
                ? NexusColors.borderActive
                : NexusColors.borderSubtle.withValues(alpha: 0.85),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InkWell(
              borderRadius: expanded
                  ? const BorderRadius.vertical(top: Radius.circular(11))
                  : BorderRadius.circular(11),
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
                  horizontal: 11,
                  vertical: 9,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 1.5),
                      child: Icon(
                        e.ok
                            ? Icons.check_circle_outline
                            : Icons.error_outline,
                        size: 14.5,
                        color: e.ok ? NexusColors.emerald : NexusColors.rose,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Text(
                                e.toolName,
                                style: TextStyle(
                                  fontFamily: NexusTheme.monospaceFontFamily,
                                  fontSize: 11.4,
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
                                    fontSize: 10.6,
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
                              fontSize: 11.3,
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
                        size: 16.5,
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
                padding: const EdgeInsets.fromLTRB(11, 8, 11, 10),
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
                          onTap: () => widget.onCopyText('审计详情', copyPayload),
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
                        color: NexusColors.bgCanvas,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: NexusColors.borderSubtle),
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
                            color: NexusColors.rose.withValues(alpha: 0.35),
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
  }
}
