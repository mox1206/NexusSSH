import 'package:flutter/material.dart';
import 'package:nexus_ssh/src/mcp/mcp_scope.dart';
import 'package:nexus_ssh/src/mcp/mcp_settings_panel.dart';
import 'package:nexus_ssh/src/state/app_controller.dart';
import 'package:nexus_ssh/src/ui/app_theme.dart';
import 'package:nexus_ssh/src/ui/settings/settings_general_section.dart';
import 'package:nexus_ssh/src/ui/settings/settings_shared.dart';
import 'package:nexus_ssh/src/ui/settings/settings_shortcuts_section.dart';
import 'package:nexus_ssh/src/ui/settings/settings_updates_section.dart';
import 'package:nexus_ssh/src/ui/settings/settings_webdav_section.dart';
import 'package:nexus_ssh/src/update/app_update_models.dart';

/// Full-screen mobile Settings home page using a grouped vertical list
/// (Termius / iOS Settings pattern) that pushes [MobileSettingsDetailPage]
/// for each section, avoiding cramped horizontal tab strips on narrow screens.
class MobileSettingsPage extends StatelessWidget {
  const MobileSettingsPage({super.key, required this.controller});

  final AppController controller;

  void _openSection(BuildContext context, SettingsSection section) {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => MobileSettingsDetailPage(
          controller: controller,
          section: section,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final mcpService = McpScope.maybeOf(context);
    final listenable = mcpService == null
        ? controller
        : Listenable.merge([controller, mcpService]);

    return Scaffold(
      backgroundColor: NexusColors.bgCanvas,
      appBar: AppBar(
        backgroundColor: NexusColors.bgCanvas,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        leading: IconButton(
          tooltip: '返回',
          onPressed: () => Navigator.of(context).pop(),
          icon: const Icon(
            Icons.arrow_back_rounded,
            color: NexusColors.textPrimary,
          ),
        ),
        title: const Text(
          '设置',
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w700,
            color: NexusColors.textPrimary,
          ),
        ),
        bottom: const PreferredSize(
          preferredSize: Size.fromHeight(1),
          child: Divider(
            height: 1,
            thickness: 0.8,
            color: NexusColors.borderSubtle,
          ),
        ),
      ),
      body: ListenableBuilder(
        listenable: listenable,
        builder: (context, _) {
          final isDesktop = controller.isDesktopTraySupported;
          final hasMcp = mcpService != null;
          final mcpRunning = mcpService?.isRunning ?? false;
          final webDavConfigured = controller.webDavConfig.isConfigured;
          final updateState = controller.updateState;
          final hasUpdate = controller.hasUnignoredUpdate;

          return SafeArea(
            top: false,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
              children: [
                _buildBrandHeaderCard(context, updateState, hasUpdate),
                const SizedBox(height: 20),

                const _MobileSettingsGroupLabel('偏好与会话'),
                const SizedBox(height: 8),
                _MobileSettingsGroupCard(
                  children: [
                    _MobileSettingsRow(
                      key: const ValueKey('mobile_settings_item_general'),
                      icon: SettingsSection.general.icon,
                      title: SettingsSection.general.label,
                      subtitle: '会话恢复与启动行为',
                      onTap: () =>
                          _openSection(context, SettingsSection.general),
                    ),
                    if (isDesktop)
                      _MobileSettingsRow(
                        key: const ValueKey('mobile_settings_item_shortcuts'),
                        icon: SettingsSection.shortcuts.icon,
                        title: SettingsSection.shortcuts.label,
                        subtitle: '快捷键预设与自定义键位',
                        onTap: () =>
                            _openSection(context, SettingsSection.shortcuts),
                      ),
                  ],
                ),

                const SizedBox(height: 18),
                const _MobileSettingsGroupLabel('数据与服务'),
                const SizedBox(height: 8),
                _MobileSettingsGroupCard(
                  children: [
                    _MobileSettingsRow(
                      key: const ValueKey('mobile_settings_item_sync'),
                      icon: SettingsSection.sync.icon,
                      title: SettingsSection.sync.label,
                      subtitle: webDavConfigured
                          ? controller.webDavConfig.url
                          : 'WebDAV 跨设备加密同步',
                      badgeText: webDavConfigured ? '已连接' : '未配置',
                      badgeHighlight: webDavConfigured,
                      onTap: () => _openSection(context, SettingsSection.sync),
                    ),
                    if (isDesktop && hasMcp)
                      _MobileSettingsRow(
                        key: const ValueKey('mobile_settings_item_mcp'),
                        icon: SettingsSection.mcp.icon,
                        title: SettingsSection.mcp.label,
                        subtitle: '本地 MCP 服务与共享权限',
                        badgeText: mcpRunning ? '运行中' : '已停止',
                        badgeHighlight: mcpRunning,
                        onTap: () =>
                            _openSection(context, SettingsSection.mcp),
                      ),
                  ],
                ),

                const SizedBox(height: 18),
                const _MobileSettingsGroupLabel('应用'),
                const SizedBox(height: 8),
                _MobileSettingsGroupCard(
                  children: [
                    _MobileSettingsRow(
                      key: const ValueKey('mobile_settings_item_updates'),
                      icon: SettingsSection.updates.icon,
                      title: SettingsSection.updates.label,
                      subtitle: '当前版本 ${updateState.currentVersion.displayLabel}',
                      badgeText: hasUpdate
                          ? 'v${updateState.manifest?.version ?? '新版本'}'
                          : null,
                      badgeHighlight: hasUpdate,
                      showDot: hasUpdate,
                      onTap: () =>
                          _openSection(context, SettingsSection.updates),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildBrandHeaderCard(
    BuildContext context,
    UpdateState updateState,
    bool hasUpdate,
  ) {
    return Material(
      color: NexusColors.bgSurface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: hasUpdate
              ? NexusColors.emerald.withValues(alpha: 0.42)
              : NexusColors.borderSubtle,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openSection(context, SettingsSection.updates),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(11),
                child: Image.asset(
                  'assets/icons/app_icon.png',
                  width: 42,
                  height: 42,
                  fit: BoxFit.cover,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Nexus SSH',
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w700,
                        color: NexusColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      hasUpdate
                          ? '发现新版本 v${updateState.manifest?.version ?? ''}'
                          : '当前版本 ${updateState.currentVersion.displayLabel} (Build ${updateState.currentVersion.buildNumber})',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: hasUpdate
                            ? null
                            : NexusTheme.monospaceFontFamily,
                        fontSize: 11.8,
                        fontWeight: hasUpdate
                            ? FontWeight.w600
                            : FontWeight.w400,
                        color: hasUpdate
                            ? NexusColors.emerald
                            : NexusColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              if (hasUpdate) ...[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: NexusColors.emerald.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(99),
                  ),
                  child: const Text(
                    '有更新',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: NexusColors.emerald,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
              ],
              const Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: NexusColors.textMuted,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Full-screen detail page rendering a single [SettingsSection] on mobile.
class MobileSettingsDetailPage extends StatefulWidget {
  const MobileSettingsDetailPage({
    super.key,
    required this.controller,
    required this.section,
  });

  final AppController controller;
  final SettingsSection section;

  @override
  State<MobileSettingsDetailPage> createState() =>
      _MobileSettingsDetailPageState();
}

class _MobileSettingsDetailPageState extends State<MobileSettingsDetailPage> {
  @override
  void initState() {
    super.initState();
    if (widget.section == SettingsSection.updates &&
        widget.controller.updateState.phase == UpdatePhase.idle) {
      widget.controller.checkForUpdates();
    }
  }

  Widget _buildBody(BuildContext context) {
    final mcpService = McpScope.maybeOf(context);
    return switch (widget.section) {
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

  @override
  Widget build(BuildContext context) {
    final mcpService = McpScope.maybeOf(context);
    final listenable = mcpService == null
        ? widget.controller
        : Listenable.merge([widget.controller, mcpService]);

    return Scaffold(
      backgroundColor: NexusColors.bgCanvas,
      appBar: AppBar(
        backgroundColor: NexusColors.bgCanvas,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        leading: IconButton(
          tooltip: '返回',
          onPressed: () => Navigator.of(context).pop(),
          icon: const Icon(
            Icons.arrow_back_rounded,
            color: NexusColors.textPrimary,
          ),
        ),
        titleSpacing: 4,
        title: Row(
          children: [
            Icon(widget.section.icon, size: 18, color: NexusColors.emerald),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                widget.section.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 16.5,
                  fontWeight: FontWeight.w700,
                  color: NexusColors.textPrimary,
                ),
              ),
            ),
          ],
        ),
        bottom: const PreferredSize(
          preferredSize: Size.fromHeight(1),
          child: Divider(
            height: 1,
            thickness: 0.8,
            color: NexusColors.borderSubtle,
          ),
        ),
      ),
      body: ListenableBuilder(
        listenable: listenable,
        builder: (context, _) {
          return SafeArea(
            top: false,
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
              child: _buildBody(context),
            ),
          );
        },
      ),
    );
  }
}

class _MobileSettingsGroupLabel extends StatelessWidget {
  const _MobileSettingsGroupLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: NexusColors.textMuted,
          letterSpacing: 0.3,
        ),
      ),
    );
  }
}

class _MobileSettingsGroupCard extends StatelessWidget {
  const _MobileSettingsGroupCard({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: NexusColors.bgSurface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: NexusColors.borderSubtle),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0)
              const Divider(
                height: 1,
                indent: 54,
                thickness: 0.7,
                color: NexusColors.borderSubtle,
              ),
            children[i],
          ],
        ],
      ),
    );
  }
}

class _MobileSettingsRow extends StatelessWidget {
  const _MobileSettingsRow({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.badgeText,
    this.badgeHighlight = false,
    this.showDot = false,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final String? badgeText;
  final bool badgeHighlight;
  final bool showDot;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: NexusColors.emerald.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(9),
              ),
              child: Icon(icon, size: 17.5, color: NexusColors.emerald),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: NexusColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11.8,
                      color: NexusColors.textMuted,
                    ),
                  ),
                ],
              ),
            ),
            if (badgeText != null) ...[
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: badgeHighlight
                      ? NexusColors.emerald.withValues(alpha: 0.14)
                      : NexusColors.bgCanvas,
                  borderRadius: BorderRadius.circular(99),
                  border: Border.all(
                    color: badgeHighlight
                        ? NexusColors.emerald.withValues(alpha: 0.35)
                        : NexusColors.borderSubtle,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (showDot) ...[
                      Container(
                        width: 6,
                        height: 6,
                        decoration: const BoxDecoration(
                          color: NexusColors.emerald,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 4),
                    ],
                    Text(
                      badgeText!,
                      style: TextStyle(
                        fontSize: 10.8,
                        fontWeight: FontWeight.w600,
                        color: badgeHighlight
                            ? NexusColors.emerald
                            : NexusColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(width: 4),
            const Icon(
              Icons.chevron_right_rounded,
              size: 19,
              color: NexusColors.textMuted,
            ),
          ],
        ),
      ),
    );
  }
}
