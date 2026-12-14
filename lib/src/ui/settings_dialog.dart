import 'package:flutter/material.dart';
import 'package:nexus_ssh/src/mcp/mcp_scope.dart';
import 'package:nexus_ssh/src/mcp/mcp_settings_panel.dart';
import 'package:nexus_ssh/src/state/app_controller.dart';
import 'package:nexus_ssh/src/ui/app_theme.dart';
import 'package:nexus_ssh/src/ui/settings/settings_general_section.dart';
import 'package:nexus_ssh/src/ui/settings/settings_shortcuts_section.dart';
import 'package:nexus_ssh/src/ui/settings/settings_updates_section.dart';
import 'package:nexus_ssh/src/ui/settings/settings_webdav_section.dart';
import 'package:nexus_ssh/src/update/app_update_models.dart';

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

/// Unified Termius-style Settings Center consolidating window close behavior,
/// keyboard shortcuts, MCP server, WebDAV cloud sync, and software updates.
class SettingsDialog extends StatefulWidget {
  const SettingsDialog({
    super.key,
    required this.controller,
    this.initialSection,
    this.isBottomSheet = false,
  });

  final AppController controller;
  final SettingsSection? initialSection;
  final bool isBottomSheet;

  static Future<void> show(
    BuildContext context, {
    required AppController controller,
    SettingsSection? initialSection,
  }) {
    final isMobile = MediaQuery.sizeOf(context).width < 680;
    if (isMobile) {
      return showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: Colors.transparent,
        builder: (_) => SettingsDialog(
          controller: controller,
          initialSection: initialSection,
          isBottomSheet: true,
        ),
      );
    }
    return showDialog<void>(
      context: context,
      builder: (_) => SettingsDialog(
        controller: controller,
        initialSection: initialSection,
      ),
    );
  }

  @override
  State<SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<SettingsDialog> {
  late SettingsSection _section;

  List<SettingsSection> get _availableSections {
    final isDesktop = widget.controller.isDesktopTraySupported;
    final hasMcp = McpScope.peekOf(context) != null;
    return [
      SettingsSection.general,
      if (isDesktop) SettingsSection.shortcuts,
      if (isDesktop && hasMcp) SettingsSection.mcp,
      SettingsSection.sync,
      SettingsSection.updates,
    ];
  }

  @override
  void initState() {
    super.initState();
    final sections = _availableSections;
    if (widget.initialSection != null &&
        sections.contains(widget.initialSection)) {
      _section = widget.initialSection!;
    } else {
      _section = sections.first;
    }
    if (_section == SettingsSection.updates &&
        widget.controller.updateState.phase == UpdatePhase.idle) {
      widget.controller.checkForUpdates();
    }
  }

  void _selectSection(SettingsSection next) {
    if (_section == next) return;
    setState(() => _section = next);
    if (next == SettingsSection.updates &&
        widget.controller.updateState.phase == UpdatePhase.idle) {
      widget.controller.checkForUpdates();
    }
  }

  @override
  Widget build(BuildContext context) {
    final mcpService = McpScope.maybeOf(context);
    return ListenableBuilder(
      listenable: mcpService == null
          ? widget.controller
          : Listenable.merge([widget.controller, mcpService]),
      builder: (context, _) {
        if (widget.isBottomSheet) {
          return _buildMobileSheet(context);
        }
        return _buildDesktopDialog(context);
      },
    );
  }

  Widget _buildDesktopDialog(BuildContext context) {
    final sections = _availableSections;
    final hasUpdate = widget.controller.hasUnignoredUpdate;

    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 740, maxHeight: 540),
        child: Material(
          color: NexusColors.bgCanvas,
          borderRadius: BorderRadius.circular(20),
          clipBehavior: Clip.antiAlias,
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: NexusColors.borderActive),
            ),
            child: Row(
              children: [
                // Left navigation rail
                Container(
                  width: 196,
                  decoration: const BoxDecoration(
                    color: NexusColors.bgSidebar,
                    border: Border(
                      right: BorderSide(
                        color: NexusColors.borderSubtle,
                        width: 0.9,
                      ),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(18, 18, 14, 14),
                        child: Row(
                          children: [
                            Container(
                              width: 28,
                              height: 28,
                              decoration: BoxDecoration(
                                color: NexusColors.emerald.withValues(
                                  alpha: 0.14,
                                ),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: NexusColors.emerald.withValues(
                                    alpha: 0.35,
                                  ),
                                ),
                              ),
                              child: const Icon(
                                Icons.settings_rounded,
                                size: 15.5,
                                color: NexusColors.emerald,
                              ),
                            ),
                            const SizedBox(width: 9),
                            const Text(
                              '设置',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                                color: NexusColors.textPrimary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Divider(
                        height: 1,
                        thickness: 0.8,
                        color: NexusColors.borderSubtle,
                      ),
                      const SizedBox(height: 10),
                      for (final item in sections)
                        _buildNavTile(
                          item,
                          selected: _section == item,
                          showDot: item == SettingsSection.updates && hasUpdate,
                          subtitleBadge:
                              item == SettingsSection.sync &&
                                  widget.controller.webDavConfig.isConfigured
                              ? '已连接'
                              : (item == SettingsSection.mcp &&
                                    (McpScope.maybeOf(context)?.isRunning ??
                                        false))
                              ? '运行中'
                              : null,
                        ),
                      const Spacer(),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
                        child: Text(
                          'Nexus SSH ${widget.controller.updateState.currentVersion.displayLabel}',
                          style: TextStyle(
                            fontFamily: NexusTheme.monospaceFontFamily,
                            fontSize: 11,
                            color: NexusColors.textMuted,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                // Right content area
                Expanded(
                  child: Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(22, 16, 14, 12),
                        child: Row(
                          children: [
                            Icon(
                              _section.icon,
                              size: 18,
                              color: NexusColors.emerald,
                            ),
                            const SizedBox(width: 9),
                            Text(
                              _section.label,
                              style: const TextStyle(
                                fontSize: 15.5,
                                fontWeight: FontWeight.w700,
                                color: NexusColors.textPrimary,
                              ),
                            ),
                            const Spacer(),
                            IconButton(
                              tooltip: '关闭',
                              visualDensity: VisualDensity.compact,
                              onPressed: () => Navigator.of(context).pop(),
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
                        thickness: 0.8,
                        color: NexusColors.borderSubtle,
                      ),
                      Expanded(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.fromLTRB(22, 18, 22, 22),
                          child: _buildSectionContent(context),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMobileSheet(BuildContext context) {
    final sections = _availableSections;
    final hasUpdate = widget.controller.hasUnignoredUpdate;

    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.86,
      ),
      decoration: const BoxDecoration(
        color: NexusColors.bgCanvas,
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
        border: Border(top: BorderSide(color: NexusColors.borderActive)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 36,
            height: 4,
            margin: const EdgeInsets.only(top: 10, bottom: 8),
            decoration: BoxDecoration(
              color: NexusColors.borderActive,
              borderRadius: BorderRadius.circular(99),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 2, 12, 10),
            child: Row(
              children: [
                const Text(
                  '设置',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: NexusColors.textPrimary,
                  ),
                ),
                const Spacer(),
                IconButton(
                  tooltip: '关闭',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(
                    Icons.close_rounded,
                    size: 19,
                    color: NexusColors.textMuted,
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Row(
              children: [
                for (var i = 0; i < sections.length; i++) ...[
                  if (i > 0) const SizedBox(width: 8),
                  Expanded(
                    child: _buildMobileTabChip(
                      sections[i],
                      selected: _section == sections[i],
                      showDot:
                          sections[i] == SettingsSection.updates && hasUpdate,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const Divider(
            height: 1,
            thickness: 0.8,
            color: NexusColors.borderSubtle,
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 24),
              child: _buildSectionContent(context),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNavTile(
    SettingsSection item, {
    required bool selected,
    bool showDot = false,
    String? subtitleBadge,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
      child: Material(
        color: selected
            ? NexusColors.emerald.withValues(alpha: 0.12)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () => _selectSection(item),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
            child: Row(
              children: [
                Icon(
                  item.icon,
                  size: 16.5,
                  color: selected
                      ? NexusColors.emerald
                      : NexusColors.textSecondary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    item.label,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                      color: selected
                          ? NexusColors.emerald
                          : NexusColors.textPrimary,
                    ),
                  ),
                ),
                if (showDot)
                  Container(
                    width: 7,
                    height: 7,
                    decoration: const BoxDecoration(
                      color: NexusColors.emerald,
                      shape: BoxShape.circle,
                    ),
                  )
                else if (subtitleBadge != null)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 1.5,
                    ),
                    decoration: BoxDecoration(
                      color: NexusColors.emerald.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(99),
                    ),
                    child: Text(
                      subtitleBadge,
                      style: const TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        color: NexusColors.emerald,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMobileTabChip(
    SettingsSection item, {
    required bool selected,
    bool showDot = false,
  }) {
    return Material(
      color: selected
          ? NexusColors.emerald.withValues(alpha: 0.14)
          : NexusColors.bgSurface,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => _selectSection(item),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected
                  ? NexusColors.emerald.withValues(alpha: 0.45)
                  : NexusColors.borderSubtle,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                item.icon,
                size: 15,
                color: selected
                    ? NexusColors.emerald
                    : NexusColors.textSecondary,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  item.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: selected
                        ? NexusColors.emerald
                        : NexusColors.textPrimary,
                  ),
                ),
              ),
              if (showDot) ...[
                const SizedBox(width: 5),
                Container(
                  width: 6,
                  height: 6,
                  decoration: const BoxDecoration(
                    color: NexusColors.emerald,
                    shape: BoxShape.circle,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSectionContent(BuildContext context) {
    final mcpService = McpScope.maybeOf(context);
    return switch (_section) {
      SettingsSection.general => SettingsGeneralSection(
        controller: widget.controller,
      ),
      SettingsSection.shortcuts => SettingsShortcutsSection(
        controller: widget.controller,
      ),
      SettingsSection.mcp =>
        mcpService != null
            ? McpSettingsPanel(service: mcpService)
            : const SizedBox.shrink(),
      SettingsSection.sync => SettingsWebDavSection(
        controller: widget.controller,
      ),
      SettingsSection.updates => SettingsUpdatesSection(
        controller: widget.controller,
      ),
    };
  }
}
