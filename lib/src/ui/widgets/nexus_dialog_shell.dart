import 'package:flutter/material.dart';
import 'package:nexus_ssh/src/ui/app_theme.dart';

/// Shared dark-card modal dialog shell with a standard icon header, divider,
/// body slot, and optional footer slot.
class NexusDialogShell extends StatelessWidget {
  const NexusDialogShell({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.iconColor = NexusColors.emerald,
    this.maxWidth = 440,
    required this.body,
    this.footer,
    this.onClose,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final Color iconColor;
  final double maxWidth;
  final Widget body;
  final Widget? footer;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      child: Container(
        constraints: BoxConstraints(maxWidth: maxWidth),
        decoration: BoxDecoration(
          color: NexusColors.bgCanvas,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: NexusColors.borderActive),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.45),
              blurRadius: 24,
              offset: const Offset(0, 12),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 16, 12, 13),
              child: Row(
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: iconColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(icon, size: 17.5, color: iconColor),
                  ),
                  const SizedBox(width: 11),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: const TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                            color: NexusColors.textPrimary,
                          ),
                        ),
                        if (subtitle != null && subtitle!.isNotEmpty) ...[
                          const SizedBox(height: 1.5),
                          Text(
                            subtitle!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11.3,
                              color: NexusColors.textMuted,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    visualDensity: VisualDensity.compact,
                    onPressed: onClose ?? () => Navigator.of(context).pop(),
                    icon: const Icon(
                      Icons.close_rounded,
                      size: 18,
                      color: NexusColors.textMuted,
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
            body,
            ?footer,
          ],
        ),
      ),
    );
  }
}
