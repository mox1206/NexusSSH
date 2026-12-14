import 'package:flutter/material.dart';
import 'package:nexus_ssh/src/ui/app_theme.dart';

enum SettingsSection {
  general('常规', Icons.tune_rounded),
  shortcuts('快捷键', Icons.keyboard_rounded),
  mcp('MCP 服务', Icons.hub_rounded),
  sync('云同步', Icons.cloud_outlined),
  updates('关于与更新', Icons.system_update_alt_rounded);

  const SettingsSection(this.label, this.icon);

  final String label;
  final IconData icon;
}

class SettingsSectionHeading extends StatelessWidget {
  const SettingsSectionHeading({
    super.key,
    required this.title,
    required this.subtitle,
  });

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w700,
            color: NexusColors.textPrimary,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          subtitle,
          style: const TextStyle(
            fontSize: 12,
            height: 1.4,
            color: NexusColors.textMuted,
          ),
        ),
      ],
    );
  }
}

class SettingsStatusChip extends StatelessWidget {
  const SettingsStatusChip({
    super.key,
    required this.icon,
    required this.label,
    required this.accent,
  });

  final IconData icon;
  final String label;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: accent.withValues(alpha: 0.28)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13.5, color: accent),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w500,
              color: accent == NexusColors.textSecondary
                  ? NexusColors.textSecondary
                  : accent,
            ),
          ),
        ],
      ),
    );
  }
}
