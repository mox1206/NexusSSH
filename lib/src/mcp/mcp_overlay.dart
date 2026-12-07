import 'dart:async';

import 'package:flutter/material.dart';
import 'package:nexus_ssh/src/mcp/mcp_models.dart';
import 'package:nexus_ssh/src/mcp/mcp_service.dart';
import 'package:nexus_ssh/src/ui/app_theme.dart';

/// Self-contained overlay widget mounted in [WorkspaceScreen]'s root Stack
/// when [McpService] is active. Renders:
/// 1. A subtle bottom-right emergency revoke pill when AI has active session trust.
/// 2. A confirmation modal overlay whenever an MCP client requests a write/exec
///    action that requires user approval.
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
        final trustedCount = service.trustedSessionIds.length;
        if (pending == null && trustedCount == 0) {
          return const SizedBox.shrink();
        }
        return Stack(
          children: [
            if (trustedCount > 0 && pending == null)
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
                          'MCP 已授权 $trustedCount 个会话',
                          style: const TextStyle(
                            fontSize: 11.8,
                            fontWeight: FontWeight.w600,
                            color: NexusColors.textPrimary,
                          ),
                        ),
                        const SizedBox(width: 8),
                        InkWell(
                          borderRadius: BorderRadius.circular(99),
                          onTap: () => service.emergencyRevokeAll(),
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
                              '撤销',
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
              Positioned.fill(
                child: _McpApprovalModal(
                  key: ValueKey('mcp_approval_${pending.id}'),
                  request: pending,
                  pendingCount: service.pendingApprovals.length,
                  onDecision: (decision) =>
                      service.resolveApproval(pending.id, decision),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _McpApprovalModal extends StatefulWidget {
  const _McpApprovalModal({
    super.key,
    required this.request,
    required this.pendingCount,
    required this.onDecision,
  });

  final McpApprovalRequest request;
  final int pendingCount;
  final ValueChanged<McpApprovalDecision> onDecision;

  @override
  State<_McpApprovalModal> createState() => _McpApprovalModalState();
}

class _McpApprovalModalState extends State<_McpApprovalModal> {
  Timer? _countdownTimer;
  late int _remainingSec;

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
  void didUpdateWidget(covariant _McpApprovalModal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.request.id != widget.request.id) {
      _remainingSec = _computeRemainingSec();
    }
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final request = widget.request;
    final pendingCount = widget.pendingCount;
    final onDecision = widget.onDecision;
    final accent = request.isHighRisk ? NexusColors.rose : NexusColors.amber;
    final canTrustSession =
        !request.isHighRisk &&
        request.sessionId != null &&
        request.sessionId!.isNotEmpty;
    final countdownColor = _remainingSec <= 10
        ? NexusColors.rose
        : (_remainingSec <= 25 ? NexusColors.amber : NexusColors.textSecondary);

    return ColoredBox(
      color: Colors.black.withValues(alpha: 0.62),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Material(
              color: NexusColors.bgCanvas,
              borderRadius: BorderRadius.circular(20),
              child: Container(
                padding: const EdgeInsets.all(22),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: request.isHighRisk
                        ? NexusColors.rose.withValues(alpha: 0.55)
                        : NexusColors.borderActive,
                  ),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: accent.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Icon(
                            request.isHighRisk
                                ? Icons.warning_amber_rounded
                                : Icons.hub_rounded,
                            color: accent,
                            size: 22,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                request.isHighRisk
                                    ? '高危操作确认（MCP）'
                                    : request.title,
                                style: TextStyle(
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w700,
                                  color: request.isHighRisk
                                      ? NexusColors.rose
                                      : NexusColors.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                [
                                  request.toolName,
                                  if (request.sessionTitle != null)
                                    request.sessionTitle!,
                                  if (pendingCount > 1) '还有 ${pendingCount - 1} 条待确认',
                                ].join(' · '),
                                style: TextStyle(
                                  fontFamily: NexusTheme.monospaceFontFamily,
                                  fontSize: 11.8,
                                  color: NexusColors.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3.5,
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
                                size: 12,
                                color: countdownColor,
                              ),
                              const SizedBox(width: 3),
                              Text(
                                '${_remainingSec}s',
                                style: TextStyle(
                                  fontFamily: NexusTheme.monospaceFontFamily,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: countdownColor,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    if (request.isHighRisk && request.riskReason != null) ...[
                      const SizedBox(height: 12),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: NexusColors.rose.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: NexusColors.rose.withValues(alpha: 0.35),
                          ),
                        ),
                        child: Text(
                          '风险提示：${request.riskReason}',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: NexusColors.rose,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 14),
                    Container(
                      width: double.infinity,
                      constraints: const BoxConstraints(maxHeight: 160),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: NexusColors.bgSurface,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: NexusColors.borderSubtle),
                      ),
                      child: SingleChildScrollView(
                        child: SelectableText(
                          request.detail.isNotEmpty
                              ? request.detail
                              : request.summary,
                          style: TextStyle(
                            fontFamily: NexusTheme.monospaceFontFamily,
                            fontSize: 12,
                            height: 1.45,
                            color: NexusColors.textPrimary,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 18),
                    Row(
                      children: [
                        OutlinedButton(
                          onPressed: () =>
                              onDecision(McpApprovalDecision.deny),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: NexusColors.rose,
                            side: BorderSide(
                              color: NexusColors.rose.withValues(alpha: 0.45),
                            ),
                          ),
                          child: const Text('拒绝'),
                        ),
                        const Spacer(),
                        if (canTrustSession) ...[
                          TextButton(
                            onPressed: () =>
                                onDecision(McpApprovalDecision.allowSession),
                            child: const Text(
                              '本会话自动放行',
                              style: TextStyle(fontSize: 12.2),
                            ),
                          ),
                          const SizedBox(width: 6),
                        ],
                        FilledButton(
                          onPressed: () =>
                              onDecision(McpApprovalDecision.allowOnce),
                          style: FilledButton.styleFrom(
                            backgroundColor: request.isHighRisk
                                ? NexusColors.rose
                                : NexusColors.emerald,
                            foregroundColor: Colors.black,
                          ),
                          child: const Text('允许本次'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
