import 'dart:async';

import 'package:flutter/material.dart';
import 'package:nexus_ssh/src/mcp/mcp_models.dart';
import 'package:nexus_ssh/src/mcp/mcp_service.dart';
import 'package:nexus_ssh/src/ui/app_theme.dart';

/// Self-contained overlay widget mounted in [WorkspaceScreen]'s root Stack
/// when [McpService] is active. Renders:
/// 1. A subtle bottom-right emergency revoke pill when AI has active session trust.
/// 2. A non-blocking bottom-right weak-guidance confirmation card whenever an
///    MCP client requests a write/exec action that requires user approval, so
///    the user can finish typing/running their own terminal commands first or
///    click "清空输入并允许" to clear the current line and let MCP run.
class McpWorkspaceOverlay extends StatelessWidget {
  const McpWorkspaceOverlay({
    super.key,
    required this.service,
    required this.isAppLocked,
  });

  final McpService service;
  final bool isAppLocked;

  @override
  Widget build(BuildContext context) {
    if (isAppLocked) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: service,
      builder: (context, _) {
        final pending = service.nextApproval;
        final trustedCount = service.activeGrantCount;
        if (pending == null && trustedCount == 0 && !service.isRunning) {
          return const SizedBox.shrink();
        }
        return Stack(
          children: [
            if ((service.isRunning || trustedCount > 0) && pending == null)
              Positioned(
                right: 16,
                bottom: 16,
                child: Material(
                  color: NexusColors.bgCanvas.withValues(alpha: 0.94),
                  elevation: 6,
                  borderRadius: BorderRadius.circular(99),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(99),
                      border: Border.all(
                        color: NexusColors.emerald.withValues(alpha: 0.45),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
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
                        Text(
                          'MCP · 共享 ${service.sharedTerminalCount} · 命令授权 $trustedCount',
                          style: const TextStyle(
                            fontSize: 11.8,
                            fontWeight: FontWeight.w600,
                            color: NexusColors.textPrimary,
                          ),
                        ),
                        const SizedBox(width: 8),
                        InkWell(
                          borderRadius: BorderRadius.circular(99),
                          onTap: () =>
                              service.emergencyRevokeAll(stopServer: true),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: NexusColors.rose.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(99),
                            ),
                            child: const Text(
                              '立即停止',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: NexusColors.rose,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            if (pending != null)
              Positioned(
                right: 16,
                bottom: 16,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    if (service.isRunning) ...[
                      Material(
                        color: NexusColors.bgElevated,
                        elevation: 6,
                        borderRadius: BorderRadius.circular(999),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(999),
                          onTap: () =>
                              service.emergencyRevokeAll(stopServer: true),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 11,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: NexusColors.rose.withValues(alpha: 0.45),
                              ),
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.stop_circle_outlined,
                                  size: 14,
                                  color: NexusColors.rose,
                                ),
                                SizedBox(width: 5),
                                Text(
                                  '立即停止 MCP',
                                  style: TextStyle(
                                    fontSize: 11.4,
                                    fontWeight: FontWeight.w600,
                                    color: NexusColors.rose,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],
                    _McpApprovalCard(
                      key: ValueKey('mcp_approval_${pending.id}'),
                      request: pending,
                      pendingCount: service.pendingApprovals.length,
                      onDecision: (decision) =>
                          service.resolveApproval(pending.id, decision),
                    ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}

class _McpApprovalCard extends StatefulWidget {
  const _McpApprovalCard({
    super.key,
    required this.request,
    required this.pendingCount,
    required this.onDecision,
  });

  final McpApprovalRequest request;
  final int pendingCount;
  final ValueChanged<McpApprovalDecision> onDecision;

  @override
  State<_McpApprovalCard> createState() => _McpApprovalCardState();
}

class _McpApprovalCardState extends State<_McpApprovalCard> {
  Timer? _countdownTimer;
  late int _remainingSec;
  bool _collapsed = false;

  int _computeRemainingSec() {
    final diffMs = widget.request.expiresAt
        .difference(DateTime.now())
        .inMilliseconds;
    if (diffMs <= 0) return 0;
    return (diffMs / 1000).ceil();
  }

  @override
  void initState() {
    super.initState();
    _remainingSec = _computeRemainingSec();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final next = _computeRemainingSec();
      if (next != _remainingSec) {
        setState(() => _remainingSec = next);
      }
    });
  }

  @override
  void didUpdateWidget(covariant _McpApprovalCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.request.id != widget.request.id) {
      _remainingSec = _computeRemainingSec();
      _collapsed = false;
    }
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    super.dispose();
  }

  String _previewText(String raw, int maxLen) {
    final singleLine = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (singleLine.length <= maxLen) return singleLine;
    return '${singleLine.substring(0, maxLen)}…';
  }

  @override
  Widget build(BuildContext context) {
    final request = widget.request;
    final pendingCount = widget.pendingCount;
    final onDecision = widget.onDecision;
    final accent = request.isHighRisk
        ? NexusColors.rose
        : (request.hasPendingUserInput
              ? NexusColors.amber
              : NexusColors.emerald);
    final canTrustSession =
        request.canTrustExec &&
        !request.isHighRisk &&
        !request.alreadyAutoApproved &&
        request.sessionId != null &&
        request.sessionId!.isNotEmpty;
    final countdownColor = _remainingSec <= 10
        ? NexusColors.rose
        : (_remainingSec <= 25 ? NexusColors.amber : NexusColors.textSecondary);
    final maxCardWidth = (MediaQuery.sizeOf(context).width - 32).clamp(
      280.0,
      430.0,
    );

    if (_collapsed) {
      return Material(
        color: NexusColors.bgCanvas.withValues(alpha: 0.96),
        elevation: 10,
        shadowColor: Colors.black.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(14),
        child: Container(
          constraints: BoxConstraints(maxWidth: maxCardWidth),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: accent.withValues(alpha: 0.5)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                request.isHighRisk
                    ? Icons.warning_amber_rounded
                    : (request.hasPendingUserInput
                          ? Icons.edit_note_rounded
                          : Icons.hub_rounded),
                size: 16,
                color: accent,
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  'MCP 待确认 · ${_previewText(request.summary, 28)}',
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: NexusColors.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '${_remainingSec}s',
                style: TextStyle(
                  fontFamily: NexusTheme.monospaceFontFamily,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: countdownColor,
                ),
              ),
              const SizedBox(width: 8),
              InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () => setState(() => _collapsed = false),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '展开',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: accent,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxCardWidth),
      child: Material(
        color: NexusColors.bgCanvas.withValues(alpha: 0.97),
        elevation: 14,
        shadowColor: Colors.black.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: request.isHighRisk
                  ? NexusColors.rose.withValues(alpha: 0.6)
                  : (request.hasPendingUserInput
                        ? NexusColors.amber.withValues(alpha: 0.55)
                        : NexusColors.borderActive),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(
                      request.isHighRisk
                          ? Icons.warning_amber_rounded
                          : (request.hasPendingUserInput
                                ? Icons.edit_note_rounded
                                : Icons.hub_rounded),
                      color: accent,
                      size: 19,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          request.isHighRisk ? '高危操作确认（MCP）' : request.title,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: request.isHighRisk
                                ? NexusColors.rose
                                : NexusColors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 1),
                        Text(
                          [
                            if (request.clientName != null) request.clientName!,
                            request.toolName,
                            if (request.sessionTitle != null)
                              request.sessionTitle!,
                            if (pendingCount > 1) '还有 ${pendingCount - 1} 条待确认',
                          ].join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: NexusTheme.monospaceFontFamily,
                            fontSize: 11.2,
                            color: NexusColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: countdownColor.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(99),
                      border: Border.all(
                        color: countdownColor.withValues(alpha: 0.32),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.timer_outlined,
                          size: 11.5,
                          color: countdownColor,
                        ),
                        const SizedBox(width: 3),
                        Text(
                          '${_remainingSec}s',
                          style: TextStyle(
                            fontFamily: NexusTheme.monospaceFontFamily,
                            fontSize: 10.8,
                            fontWeight: FontWeight.w600,
                            color: countdownColor,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 2),
                  Tooltip(
                    message: '暂先收起到角落，不打断终端操作',
                    child: InkWell(
                      borderRadius: BorderRadius.circular(7),
                      onTap: () => setState(() => _collapsed = true),
                      child: const Padding(
                        padding: EdgeInsets.all(4),
                        child: Icon(
                          Icons.keyboard_arrow_down_rounded,
                          size: 18,
                          color: NexusColors.textSecondary,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              if (request.isHighRisk && request.riskReason != null) ...[
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: NexusColors.rose.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(9),
                    border: Border.all(
                      color: NexusColors.rose.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Text(
                    '风险提示：${request.riskReason}',
                    style: const TextStyle(
                      fontSize: 11.8,
                      fontWeight: FontWeight.w600,
                      color: NexusColors.rose,
                    ),
                  ),
                ),
              ],
              if (request.hasPendingUserInput) ...[
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: NexusColors.amber.withValues(alpha: 0.11),
                    borderRadius: BorderRadius.circular(9),
                    border: Border.all(
                      color: NexusColors.amber.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Text(
                    '当前行有未提交输入「${_previewText(request.pendingUserInput!, 48)}」\n草稿变更后需要重新请求。可拒绝本次请求，或确认清空后再写入。',
                    style: const TextStyle(
                      fontSize: 11.5,
                      height: 1.4,
                      color: NexusColors.amber,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                constraints: const BoxConstraints(maxHeight: 110),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: NexusColors.bgSurface,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: NexusColors.borderSubtle),
                ),
                child: SingleChildScrollView(
                  child: SelectableText(
                    request.detail.isNotEmpty
                        ? request.detail
                        : request.summary,
                    style: TextStyle(
                      fontFamily: NexusTheme.monospaceFontFamily,
                      fontSize: 11.8,
                      height: 1.42,
                      color: NexusColors.textPrimary,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton(
                    onPressed: () => onDecision(McpApprovalDecision.deny),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: NexusColors.rose,
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      side: BorderSide(
                        color: NexusColors.rose.withValues(alpha: 0.45),
                      ),
                    ),
                    child: const Text('拒绝', style: TextStyle(fontSize: 12.2)),
                  ),
                  if (canTrustSession)
                    TextButton(
                      onPressed: () =>
                          onDecision(McpApprovalDecision.allowSession),
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                      ),
                      child: const Text(
                        '本连接命令授权 5 分钟',
                        style: TextStyle(fontSize: 12),
                      ),
                    ),
                  if (request.canClearInput)
                    OutlinedButton(
                      onPressed: () => onDecision(
                        McpApprovalDecision.allowOnceAndClearInput,
                      ),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: request.hasPendingUserInput
                            ? NexusColors.amber
                            : NexusColors.cyan,
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 8,
                        ),
                        side: BorderSide(
                          color:
                              (request.hasPendingUserInput
                                      ? NexusColors.amber
                                      : NexusColors.cyan)
                                  .withValues(alpha: 0.55),
                        ),
                      ),
                      child: const Text(
                        '清空输入并允许',
                        style: TextStyle(fontSize: 12.2),
                      ),
                    ),
                  FilledButton(
                    onPressed: request.hasPendingUserInput
                        ? null
                        : () => onDecision(McpApprovalDecision.allowOnce),
                    style: FilledButton.styleFrom(
                      backgroundColor: request.isHighRisk
                          ? NexusColors.rose
                          : NexusColors.emerald,
                      foregroundColor: Colors.black,
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 13,
                        vertical: 8,
                      ),
                    ),
                    child: const Text(
                      '允许本次',
                      style: TextStyle(
                        fontSize: 12.2,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
