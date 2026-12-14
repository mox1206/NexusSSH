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

class McpSharedHostRow extends StatelessWidget {
  const McpSharedHostRow({
    super.key,
    required this.item,
    required this.onPickRoot,
    required this.onReauthorize,
    required this.onRemove,
  });

  final McpSharedHostView item;
  final VoidCallback onPickRoot;
  final VoidCallback onReauthorize;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final host = item.host;
    final root = item.grant.sftpRoot;
    final hasRoot = root != null && root.isNotEmpty;
    final cleanGrant = item.grantStatusText
        .replaceFirst(RegExp(r'^\s*·\s*'), '')
        .trim();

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
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        '${host.username}@${host.host}:${host.port}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: NexusTheme.monospaceFontFamily,
                          fontSize: 10.6,
                          color: NexusColors.textMuted,
                        ),
                      ),
                    ),
                    if (cleanGrant.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      Text(
                        cleanGrant,
                        style: const TextStyle(
                          fontSize: 10.2,
                          fontWeight: FontWeight.w600,
                          color: NexusColors.amber,
                        ),
                      ),
                    ],
                  ],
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
            Tooltip(
              message: hasRoot ? '点击修改或取消 SFTP 共享目录' : '为该主机授权 SFTP 读取目录',
              child: Material(
                color: hasRoot
                    ? NexusColors.emerald.withValues(alpha: 0.12)
                    : NexusColors.bgSurface,
                borderRadius: BorderRadius.circular(7),
                child: InkWell(
                  borderRadius: BorderRadius.circular(7),
                  onTap: onPickRoot,
                  child: Container(
                    constraints: const BoxConstraints(maxWidth: 155),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(7),
                      border: Border.all(
                        color: hasRoot
                            ? NexusColors.emerald.withValues(alpha: 0.4)
                            : NexusColors.borderActive,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          hasRoot
                              ? Icons.folder_open_rounded
                              : Icons.create_new_folder_outlined,
                          size: 13,
                          color: hasRoot
                              ? NexusColors.emerald
                              : NexusColors.textSecondary,
                        ),
                        const SizedBox(width: 5),
                        Flexible(
                          child: Text(
                            hasRoot ? root : 'SFTP 目录',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontFamily: hasRoot
                                  ? NexusTheme.monospaceFontFamily
                                  : null,
                              fontSize: 10.8,
                              fontWeight: FontWeight.w500,
                              color: hasRoot
                                  ? NexusColors.emerald
                                  : NexusColors.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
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

class McpCompactPolicyTile extends StatelessWidget {
  const McpCompactPolicyTile({
    super.key,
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
          ? NexusColors.emerald.withValues(alpha: 0.12)
          : NexusColors.bgCanvas,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected
                  ? NexusColors.emerald.withValues(alpha: 0.5)
                  : NexusColors.borderSubtle,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    _icon,
                    size: 15.5,
                    color: selected
                        ? NexusColors.emerald
                        : NexusColors.textSecondary,
                  ),
                  const Spacer(),
                  Icon(
                    selected
                        ? Icons.radio_button_checked_rounded
                        : Icons.radio_button_unchecked_rounded,
                    size: 15,
                    color: selected
                        ? NexusColors.emerald
                        : NexusColors.textMuted,
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                policy.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: selected
                      ? NexusColors.emerald
                      : NexusColors.textPrimary,
                ),
              ),
            ],
          ),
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
