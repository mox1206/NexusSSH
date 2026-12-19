import 'package:flutter/material.dart';
import 'package:nexus_ssh/src/mcp/mcp_models.dart';
import 'package:nexus_ssh/src/mcp/mcp_service.dart';
import 'package:nexus_ssh/src/ui/app_theme.dart';

class McpEmptyBox extends StatelessWidget {
  const McpEmptyBox({super.key, required this.icon, required this.message});

  final IconData icon;
  final String message;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 16, color: NexusColors.textMuted),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              message,
              style: const TextStyle(
                fontSize: 11.6,
                height: 1.4,
                color: NexusColors.textMuted,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class McpSegmentNavButton extends StatelessWidget {
  const McpSegmentNavButton({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.badge,
    this.badgeHighlight = false,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final String? badge;
  final bool badgeHighlight;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected
          ? NexusColors.emerald.withValues(alpha: 0.14)
          : Colors.transparent,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Container(
          height: 33,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: selected
                  ? NexusColors.emerald.withValues(alpha: 0.4)
                  : Colors.transparent,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 14.5,
                color: selected
                    ? NexusColors.emerald
                    : NexusColors.textSecondary,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: selected
                        ? NexusColors.emerald
                        : NexusColors.textSecondary,
                  ),
                ),
              ),
              if (badge != null) ...[
                const SizedBox(width: 5),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5.5,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: (selected || badgeHighlight)
                        ? NexusColors.emerald.withValues(alpha: 0.18)
                        : NexusColors.bgCanvas,
                    borderRadius: BorderRadius.circular(99),
                  ),
                  child: Text(
                    badge!,
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                      color: (selected || badgeHighlight)
                          ? NexusColors.emerald
                          : NexusColors.textMuted,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class McpClientPill extends StatelessWidget {
  const McpClientPill({
    super.key,
    required this.label,
    required this.selected,
    required this.disabled,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final bool disabled;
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
        onTap: disabled ? null : onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5.5),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: selected
                  ? NexusColors.emerald.withValues(alpha: 0.5)
                  : NexusColors.borderSubtle,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (selected) ...[
                Container(
                  width: 6,
                  height: 6,
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    color: NexusColors.emerald,
                  ),
                ),
                const SizedBox(width: 6),
              ],
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 160),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.8,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: selected
                        ? NexusColors.emerald
                        : NexusColors.textPrimary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class McpCompactIconAction extends StatelessWidget {
  const McpCompactIconAction({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onTap,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(4.5),
          child: Icon(
            icon,
            size: 14.5,
            color: onTap == null
                ? NexusColors.textMuted.withValues(alpha: 0.45)
                : NexusColors.textSecondary,
          ),
        ),
      ),
    );
  }
}

Color mcpPolicyColor(McpAccessPolicy policy) => switch (policy) {
  McpAccessPolicy.readOnly => NexusColors.cyan,
  McpAccessPolicy.confirmHighRisk => NexusColors.emerald,
  McpAccessPolicy.allowAll => NexusColors.amber,
};

IconData mcpPolicyIcon(McpAccessPolicy policy) => switch (policy) {
  McpAccessPolicy.readOnly => Icons.visibility_outlined,
  McpAccessPolicy.confirmHighRisk => Icons.shield_outlined,
  McpAccessPolicy.allowAll => Icons.bolt_rounded,
};

class McpPolicyDropdownButton extends StatelessWidget {
  const McpPolicyDropdownButton({
    super.key,
    required this.policy,
    required this.onChanged,
  });

  final McpAccessPolicy policy;
  final ValueChanged<McpAccessPolicy> onChanged;

  @override
  Widget build(BuildContext context) {
    final color = mcpPolicyColor(policy);
    return Tooltip(
      message: '${policy.label}：${policy.description}',
      child: PopupMenuButton<McpAccessPolicy>(
        padding: EdgeInsets.zero,
        popUpAnimationStyle: NexusTheme.crispMenuAnimationStyle,
        color: NexusColors.bgElevated,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(11),
          side: const BorderSide(color: NexusColors.borderActive),
        ),
        onSelected: onChanged,
        itemBuilder: (_) => [
          for (final p in McpAccessPolicy.values)
            PopupMenuItem<McpAccessPolicy>(
              value: p,
              height: 46,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Icon(mcpPolicyIcon(p), size: 15, color: mcpPolicyColor(p)),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          p.label,
                          style: TextStyle(
                            fontSize: 12.2,
                            fontWeight: p == policy
                                ? FontWeight.w700
                                : FontWeight.w600,
                            color: p == policy
                                ? mcpPolicyColor(p)
                                : NexusColors.textPrimary,
                          ),
                        ),
                        Text(
                          switch (p) {
                            McpAccessPolicy.readOnly => '仅查看终端与读取文件，禁止执行与写入',
                            McpAccessPolicy.confirmHighRisk =>
                              '常规操作与文件写入放行，高危命令或冲突弹窗',
                            McpAccessPolicy.allowAll => '全部直接放行（仅保护未提交终端草稿）',
                          },
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 10.4,
                            color: NexusColors.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (p == policy) ...[
                    const SizedBox(width: 6),
                    Icon(
                      Icons.check_rounded,
                      size: 15,
                      color: mcpPolicyColor(p),
                    ),
                  ],
                ],
              ),
            ),
        ],
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7.5, vertical: 4),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(7),
            border: Border.all(color: color.withValues(alpha: 0.4)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(mcpPolicyIcon(policy), size: 12.5, color: color),
              const SizedBox(width: 4),
              Text(
                policy.label,
                style: TextStyle(
                  fontSize: 10.8,
                  fontWeight: FontWeight.w600,
                  color: color,
                ),
              ),
              const SizedBox(width: 2),
              Icon(
                Icons.arrow_drop_down_rounded,
                size: 14,
                color: color.withValues(alpha: 0.85),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class McpSharedHostRow extends StatelessWidget {
  const McpSharedHostRow({
    super.key,
    required this.item,
    required this.onPolicyChanged,
    required this.onReauthorize,
    required this.onRemove,
  });

  final McpSharedHostView item;
  final ValueChanged<McpAccessPolicy> onPolicyChanged;
  final VoidCallback onReauthorize;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final host = item.host;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
      child: Row(
        children: [
          if (item.targetChanged)
            const Icon(
              Icons.warning_amber_rounded,
              size: 16,
              color: NexusColors.amber,
            )
          else
            Container(
              width: 8,
              height: 8,
              margin: const EdgeInsets.symmetric(horizontal: 4),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: item.isOnline
                    ? NexusColors.emerald
                    : NexusColors.textMuted.withValues(alpha: 0.35),
              ),
            ),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        host.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.2,
                          fontWeight: FontWeight.w600,
                          color: item.targetChanged
                              ? NexusColors.amber
                              : NexusColors.textPrimary,
                        ),
                      ),
                    ),
                    if (item.targetChanged) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: NexusColors.amber.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(99),
                        ),
                        child: const Text(
                          '目标已变更 · 已暂停',
                          style: TextStyle(
                            fontSize: 9.8,
                            fontWeight: FontWeight.w600,
                            color: NexusColors.amber,
                          ),
                        ),
                      ),
                    ] else if (item.isOnline) ...[
                      const SizedBox(width: 6),
                      const Text(
                        '在线',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          color: NexusColors.emerald,
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 1.5),
                Text(
                  '${host.username}@${host.host}:${host.port}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: NexusTheme.monospaceFontFamily,
                    fontSize: 10.6,
                    color: NexusColors.textMuted,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (item.targetChanged)
            FilledButton.tonal(
              onPressed: onReauthorize,
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                backgroundColor: NexusColors.emerald.withValues(alpha: 0.15),
                foregroundColor: NexusColors.emerald,
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                minimumSize: const Size(0, 26),
              ),
              child: const Text(
                '重新授权',
                style: TextStyle(fontSize: 10.8, fontWeight: FontWeight.w600),
              ),
            )
          else
            McpPolicyDropdownButton(
              policy: item.grant.policy,
              onChanged: onPolicyChanged,
            ),
          const SizedBox(width: 4),
          Tooltip(
            message: '移出共享白名单',
            child: InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: onRemove,
              child: const Padding(
                padding: EdgeInsets.all(4),
                child: Icon(
                  Icons.close_rounded,
                  size: 14.5,
                  color: NexusColors.textMuted,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class McpCompactSwitchTile extends StatelessWidget {
  const McpCompactSwitchTile({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: () => onChanged(!value),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
        child: Row(
          children: [
            Icon(
              icon,
              size: 16,
              color: value ? NexusColors.emerald : NexusColors.textSecondary,
            ),
            const SizedBox(width: 10),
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
                      color: NexusColors.textMuted,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Transform.scale(
              scale: 0.82,
              child: Switch(
                value: value,
                activeThumbColor: NexusColors.emerald,
                onChanged: onChanged,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class McpTabChip extends StatelessWidget {
  const McpTabChip({
    super.key,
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
          height: 26,
          padding: const EdgeInsets.symmetric(horizontal: 9),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: selected
                  ? NexusColors.emerald.withValues(alpha: 0.45)
                  : NexusColors.borderSubtle,
            ),
          ),
          child: Center(
            widthFactor: 1,
            child: Text(
              label,
              strutStyle: const StrutStyle(
                fontSize: 11.4,
                height: 1.2,
                forceStrutHeight: true,
              ),
              style: TextStyle(
                fontSize: 11.4,
                height: 1.2,
                fontWeight: FontWeight.w600,
                color: selected
                    ? NexusColors.emerald
                    : NexusColors.textSecondary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class McpNotificationToggleRow extends StatelessWidget {
  const McpNotificationToggleRow({
    super.key,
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
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: NexusColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  subtitle,
                  style: const TextStyle(
                    fontSize: 10.8,
                    color: NexusColors.textMuted,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Transform.scale(
            scale: 0.82,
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
