import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:nexus_ssh/src/desktop/desktop_shortcuts.dart';
import 'package:nexus_ssh/src/desktop/desktop_tray_service.dart';
import 'package:nexus_ssh/src/mcp/mcp_scope.dart';
import 'package:nexus_ssh/src/mcp/mcp_settings_panel.dart';
import 'package:nexus_ssh/src/models/ssh_models.dart';
import 'package:nexus_ssh/src/state/app_controller.dart';
import 'package:nexus_ssh/src/ui/app_theme.dart';
import 'package:nexus_ssh/src/ui/app_update_dialog.dart';
import 'package:nexus_ssh/src/ui/webdav_sync_dialog.dart';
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
/// keyboard shortcuts (ready for Windows custom bindings), WebDAV cloud sync,
/// and GitHub Releases software updates.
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
  ShortcutAction? _recordingAction;
  String? _shortcutHint;
  bool _shortcutHintIsWarning = false;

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
    HardwareKeyboard.instance.addHandler(_handleRecorderKeyEvent);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleRecorderKeyEvent);
    widget.controller.setShortcutRecordingActive(false);
    super.dispose();
  }

  void _startRecording(ShortcutAction action) {
    setState(() {
      _recordingAction = action;
      _shortcutHint = '请按下新的快捷键组合（Esc 取消，Backspace 清除绑定）';
      _shortcutHintIsWarning = false;
    });
    widget.controller.setShortcutRecordingActive(true);
  }

  void _stopRecording({String? hint, bool isWarning = false}) {
    widget.controller.setShortcutRecordingActive(false);
    setState(() {
      _recordingAction = null;
      _shortcutHint = hint;
      _shortcutHintIsWarning = isWarning;
    });
  }

  bool _handleRecorderKeyEvent(KeyEvent event) {
    final target = _recordingAction;
    if (target == null || !mounted) return false;
    if (event is! KeyDownEvent) return true;

    final key = event.logicalKey;
    final hw = HardwareKeyboard.instance;

    if (key == LogicalKeyboardKey.escape) {
      _stopRecording();
      return true;
    }
    if ((key == LogicalKeyboardKey.backspace ||
            key == LogicalKeyboardKey.delete) &&
        !hw.isControlPressed &&
        !hw.isAltPressed &&
        !hw.isMetaPressed &&
        !hw.isShiftPressed) {
      widget.controller.setShortcutBinding(target, null);
      _stopRecording(hint: '已清除「${target.title}」的快捷键绑定');
      return true;
    }

    final captured = ShortcutBinding.fromKeyEvent(event, hw);
    if (captured == null) {
      // Ignore bare modifier presses until a full key combo is pressed
      return true;
    }

    final conflict = widget.controller.shortcutConfig.findConflict(
      captured,
      excluding: target,
    );
    widget.controller.setShortcutBinding(
      target,
      captured,
      clearConflicting: true,
    );

    if (conflict != null) {
      _stopRecording(
        hint: '已绑定为 ${captured.displayLabel}，并自动解除了原「${conflict.title}」的冲突绑定',
        isWarning: true,
      );
    } else if (captured.overlapsUnixTerminalControlKey) {
      _stopRecording(
        hint: '已绑定为 ${captured.displayLabel}（提示：单 Ctrl+字母在部分 Linux Shell/Vim 中有原生用途）',
        isWarning: true,
      );
    } else {
      _stopRecording(hint: '已将「${target.title}」更新为 ${captured.displayLabel}');
    }
    return true;
  }

  void _selectSection(SettingsSection next) {
    if (_section == next) return;
    if (_recordingAction != null) {
      _stopRecording();
    }
    setState(() => _section = next);
    if (next == SettingsSection.updates &&
        widget.controller.updateState.phase == UpdatePhase.idle) {
      widget.controller.checkForUpdates();
    }
  }

  Future<void> _quickSyncWebDav(SyncMode mode) async {
    try {
      final res = await widget.controller.syncWebDav(mode: mode);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(res.message),
          backgroundColor: res.ok ? NexusColors.bgElevated : NexusColors.rose,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('同步失败: $e'),
          backgroundColor: NexusColors.rose,
        ),
      );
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
      SettingsSection.general => _buildGeneralSection(),
      SettingsSection.shortcuts => _buildShortcutsSection(),
      SettingsSection.mcp =>
        mcpService != null
            ? McpSettingsPanel(service: mcpService)
            : const SizedBox.shrink(),
      SettingsSection.sync => _buildWebDavSection(context),
      SettingsSection.updates => _buildUpdatesSection(),
    };
  }

  Widget _buildGeneralSection() {
    final current = widget.controller.closeBehavior;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionHeading(
          '会话与工作目录恢复',
          '退出或更新重启后保留上次打开的标签页与工作目录（懒加载按需重连）',
        ),
        const SizedBox(height: 10),
        Material(
          color: NexusColors.bgSurface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: const BorderSide(color: NexusColors.borderSubtle),
          ),
          clipBehavior: Clip.antiAlias,
          child: SwitchListTile(
            dense: true,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 13,
              vertical: 4,
            ),
            title: const Text(
              '启动时恢复上次会话与工作目录',
              style: TextStyle(
                fontSize: 13.2,
                fontWeight: FontWeight.w600,
                color: NexusColors.textPrimary,
              ),
            ),
            subtitle: const Text(
              '重新打开时默认自动连接第一个页签（有锁屏则解锁后连接），其余页签点击切换时再自动连接',
              style: TextStyle(fontSize: 11.4, color: NexusColors.textMuted),
            ),
            value: widget.controller.restoreSessionsOnStartup,
            onChanged: widget.controller.setRestoreSessionsOnStartup,
          ),
        ),
        if (widget.controller.isExplorerContextMenuSupported) ...[
          const SizedBox(height: 20),
          _sectionHeading(
            '系统右键菜单集成',
            '在系统文件管理器中右键任意文件夹即可直接打开该目录的本地终端',
          ),
          const SizedBox(height: 10),
          Material(
            color: NexusColors.bgSurface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: const BorderSide(color: NexusColors.borderSubtle),
            ),
            clipBehavior: Clip.antiAlias,
            child: SwitchListTile(
              dense: true,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 13,
                vertical: 4,
              ),
              title: const Text(
                '在资源管理器右键菜单中打开终端',
                style: TextStyle(
                  fontSize: 13.2,
                  fontWeight: FontWeight.w600,
                  color: NexusColors.textPrimary,
                ),
              ),
              subtitle: Text(
                widget.controller.explorerContextMenuHint,
                style: const TextStyle(
                  fontSize: 11.4,
                  color: NexusColors.textMuted,
                ),
              ),
              value: widget.controller.explorerContextMenuEnabled,
              onChanged: widget.controller.updatingExplorerContextMenu
                  ? null
                  : (enabled) async {
                      final err = await widget.controller
                          .setExplorerContextMenuEnabled(enabled);
                      if (!mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            err != null
                                ? '设置系统右键菜单失败: $err'
                                : (enabled
                                      ? '已添加到资源管理器右键菜单（在 Nexus SSH 中打开终端）'
                                      : '已从资源管理器右键菜单移除'),
                          ),
                        ),
                      );
                    },
            ),
          ),
        ],
        if (widget.controller.isDesktopTraySupported) ...[
          const SizedBox(height: 20),
          _sectionHeading(
            '关闭窗口行为',
            '设置点击桌面端主窗口关闭按钮时的默认动作',
          ),
          const SizedBox(height: 12),
          _closeOptionTile(
            selected: current == DesktopCloseBehavior.ask,
            icon: Icons.help_outline_rounded,
            title: '每次询问',
            subtitle: '点击关闭按钮时弹窗选择退出或退到系统托盘',
            onTap: () =>
                widget.controller.setCloseBehavior(DesktopCloseBehavior.ask),
          ),
          const SizedBox(height: 8),
          _closeOptionTile(
            selected: current == DesktopCloseBehavior.minimizeToTray,
            icon: Icons.south_east_rounded,
            title: '退到系统托盘',
            subtitle: '隐藏主窗口并保持 SSH 与本地终端会话后台在线',
            onTap: () => widget.controller.setCloseBehavior(
              DesktopCloseBehavior.minimizeToTray,
            ),
          ),
          const SizedBox(height: 8),
          _closeOptionTile(
            selected: current == DesktopCloseBehavior.exit,
            icon: Icons.power_settings_new_rounded,
            title: '直接退出',
            subtitle: '断开所有会话并彻底关闭应用程序',
            onTap: () =>
                widget.controller.setCloseBehavior(DesktopCloseBehavior.exit),
          ),
        ],
      ],
    );
  }

  Widget _buildShortcutsSection() {
    final cfg = widget.controller.shortcutConfig;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: _sectionHeading(
                '桌面快捷键',
                '默认采用零学习成本的 Windows 常规习惯，点击任意键位胶囊即可自定义录制',
              ),
            ),
            const SizedBox(width: 8),
            TextButton.icon(
              onPressed: () {
                _stopRecording();
                widget.controller.resetShortcuts();
                setState(() {
                  _shortcutHint = '已恢复当前预设的默认快捷键';
                  _shortcutHintIsWarning = false;
                });
              },
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                foregroundColor: NexusColors.textSecondary,
              ),
              icon: const Icon(Icons.restart_alt_rounded, size: 15.5),
              label: const Text('恢复默认', style: TextStyle(fontSize: 12)),
            ),
          ],
        ),
        const SizedBox(height: 12),

        // 1. One-click Preset Switcher
        Row(
          children: [
            for (var i = 0; i < ShortcutPreset.values.length; i++) ...[
              if (i > 0) const SizedBox(width: 8),
              Expanded(
                child: _presetOptionCard(
                  preset: ShortcutPreset.values[i],
                  selected: cfg.preset == ShortcutPreset.values[i],
                  onTap: () {
                    _stopRecording();
                    widget.controller.setShortcutPreset(
                      ShortcutPreset.values[i],
                    );
                    setState(() {
                      _shortcutHint =
                          '已切换为「${ShortcutPreset.values[i].label}」预设';
                      _shortcutHintIsWarning = false;
                    });
                  },
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 12),

        // 2. Terminal Ergonomic Toggles (enabled by default)
        Material(
          color: NexusColors.bgSurface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: const BorderSide(color: NexusColors.borderSubtle),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              SwitchListTile(
                dense: true,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 13,
                  vertical: 2,
                ),
                title: const Text(
                  '智能 Ctrl + C 复制',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: NexusColors.textPrimary,
                  ),
                ),
                subtitle: const Text(
                  '选中文本时按 Ctrl+C 复制，无选区时照常发送 ^C 中断命令',
                  style: TextStyle(fontSize: 11.3, color: NexusColors.textMuted),
                ),
                value: cfg.smartCtrlCCopy,
                onChanged: widget.controller.setSmartCtrlCCopy,
              ),
              const Divider(
                height: 1,
                thickness: 0.7,
                color: NexusColors.borderSubtle,
              ),
              SwitchListTile(
                dense: true,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 13,
                  vertical: 2,
                ),
                title: const Text(
                  '终端内鼠标右键快速粘贴',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: NexusColors.textPrimary,
                  ),
                ),
                subtitle: const Text(
                  '有选区时右键复制，无选区时右键直接粘贴剪贴板内容',
                  style: TextStyle(fontSize: 11.3, color: NexusColors.textMuted),
                ),
                value: cfg.rightClickQuickPaste,
                onChanged: widget.controller.setRightClickQuickPaste,
              ),
            ],
          ),
        ),

        if (_shortcutHint != null && _shortcutHint!.isNotEmpty) ...[
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
            decoration: BoxDecoration(
              color: (_shortcutHintIsWarning
                      ? NexusColors.amber
                      : NexusColors.emerald)
                  .withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(9),
              border: Border.all(
                color: (_shortcutHintIsWarning
                        ? NexusColors.amber
                        : NexusColors.emerald)
                    .withValues(alpha: 0.32),
              ),
            ),
            child: Row(
              children: [
                Icon(
                  _recordingAction != null
                      ? Icons.radio_button_checked_rounded
                      : (_shortcutHintIsWarning
                            ? Icons.info_outline_rounded
                            : Icons.check_circle_outline_rounded),
                  size: 15,
                  color: _shortcutHintIsWarning
                      ? NexusColors.amber
                      : NexusColors.emerald,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _shortcutHint!,
                    style: const TextStyle(
                      fontSize: 11.8,
                      color: NexusColors.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],

        const SizedBox(height: 12),

        // 3. Customizable Core Bindings
        Container(
          decoration: BoxDecoration(
            color: NexusColors.bgSurface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: NexusColors.borderSubtle),
          ),
          child: Column(
            children: [
              for (var i = 0; i < ShortcutAction.values.length; i++) ...[
                if (i > 0)
                  const Divider(
                    height: 1,
                    thickness: 0.7,
                    color: NexusColors.borderSubtle,
                  ),
                _buildShortcutBindingRow(
                  ShortcutAction.values[i],
                  cfg.bindingFor(ShortcutAction.values[i]),
                ),
              ],
            ],
          ),
        ),

        const SizedBox(height: 12),

        // 4. Built-in Terminal & Quick Tab Hints
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: NexusColors.bgSurface.withValues(alpha: 0.55),
            borderRadius: BorderRadius.circular(11),
            border: Border.all(color: NexusColors.borderSubtle),
          ),
          child: Wrap(
            spacing: 12,
            runSpacing: 6,
            children: [
              _miniShortcutTag('直达标签页', cfg.quickTabSwitchLabel()),
              _miniShortcutTag('终端复制 / 粘贴', 'Ctrl + Shift + C / V'),
              _miniShortcutTag('Shell 原生补全', 'Tab'),
              _miniShortcutTag('采纳行尾联想', '→'),
            ],
          ),
        ),
      ],
    );
  }

  Widget _presetOptionCard({
    required ShortcutPreset preset,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Material(
      color: selected
          ? NexusColors.emerald.withValues(alpha: 0.12)
          : NexusColors.bgSurface,
      borderRadius: BorderRadius.circular(11),
      child: InkWell(
        borderRadius: BorderRadius.circular(11),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(11),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(11),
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
                  Expanded(
                    child: Text(
                      preset.label,
                      style: TextStyle(
                        fontSize: 12.8,
                        fontWeight: FontWeight.w700,
                        color: selected
                            ? NexusColors.emerald
                            : NexusColors.textPrimary,
                      ),
                    ),
                  ),
                  if (selected)
                    const Icon(
                      Icons.check_circle_rounded,
                      size: 15.5,
                      color: NexusColors.emerald,
                    ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                preset.description,
                style: const TextStyle(
                  fontSize: 11,
                  height: 1.35,
                  color: NexusColors.textMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildShortcutBindingRow(
    ShortcutAction action,
    ShortcutBinding? binding,
  ) {
    final recording = _recordingAction == action;
    final label = recording
        ? '请按键...'
        : (binding?.displayLabel ?? '未设置');

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  action.title,
                  style: const TextStyle(
                    fontSize: 12.8,
                    fontWeight: FontWeight.w600,
                    color: NexusColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 1.5),
                Text(
                  action.subtitle,
                  style: const TextStyle(
                    fontSize: 11.2,
                    color: NexusColors.textMuted,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Tooltip(
            message: recording ? '按下组合键绑定，Esc 取消' : '点击录制新快捷键',
            child: Material(
              color: recording
                  ? NexusColors.emerald.withValues(alpha: 0.16)
                  : NexusColors.bgCanvas,
              borderRadius: BorderRadius.circular(8),
              child: InkWell(
                key: ValueKey('shortcut_keycap_${action.id}'),
                borderRadius: BorderRadius.circular(8),
                onTap: () =>
                    recording ? _stopRecording() : _startRecording(action),
                child: Container(
                  constraints: const BoxConstraints(minWidth: 76),
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: recording
                          ? NexusColors.emerald
                          : NexusColors.borderActive,
                    ),
                  ),
                  child: Text(
                    label,
                    style: TextStyle(
                      fontFamily: NexusTheme.monospaceFontFamily,
                      fontSize: 11.2,
                      fontWeight: FontWeight.w600,
                      color: recording
                          ? NexusColors.emerald
                          : (binding == null
                                ? NexusColors.textMuted
                                : NexusColors.textPrimary),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _miniShortcutTag(String name, String keys) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '$name ',
          style: const TextStyle(fontSize: 11, color: NexusColors.textMuted),
        ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            color: NexusColors.bgCanvas,
            borderRadius: BorderRadius.circular(5),
            border: Border.all(color: NexusColors.borderSubtle),
          ),
          child: Text(
            keys,
            style: TextStyle(
              fontFamily: NexusTheme.monospaceFontFamily,
              fontSize: 10.5,
              color: NexusColors.textSecondary,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildWebDavSection(BuildContext context) {
    final cfg = widget.controller.webDavConfig;
    final configured = cfg.isConfigured;
    final syncing = widget.controller.syncingWebDav;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionHeading(
          'WebDAV 云同步',
          '跨设备加密同步主机资产与命令片段，兼容坚果云、Nextcloud、Alist / OpenList 等服务',
        ),
        const SizedBox(height: 12),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: NexusColors.bgSurface,
            borderRadius: BorderRadius.circular(13),
            border: Border.all(
              color: configured
                  ? NexusColors.emerald.withValues(alpha: 0.38)
                  : NexusColors.borderSubtle,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: (configured
                              ? NexusColors.emerald
                              : NexusColors.textMuted)
                          .withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(
                      configured
                          ? Icons.cloud_done_rounded
                          : Icons.cloud_off_outlined,
                      size: 19,
                      color: configured
                          ? NexusColors.emerald
                          : NexusColors.textSecondary,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          configured ? 'WebDAV 已连接' : '尚未配置 WebDAV',
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: NexusColors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          configured
                              ? cfg.url
                              : '配置后可在多设备间安全合并主机配置与命令片段',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: configured
                                ? NexusTheme.monospaceFontFamily
                                : null,
                            fontSize: 11.5,
                            color: NexusColors.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              if (configured) ...[
                const SizedBox(height: 12),
                const Divider(
                  height: 1,
                  thickness: 0.7,
                  color: NexusColors.borderSubtle,
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _statusChip(
                      icon: Icons.sync_rounded,
                      label: '默认策略：${cfg.defaultSyncMode.label}',
                      accent: NexusColors.cyan,
                    ),
                    _statusChip(
                      icon: cfg.hasStoredEncryptionPassword
                          ? Icons.enhanced_encryption_outlined
                          : Icons.warning_amber_rounded,
                      label: cfg.hasStoredEncryptionPassword
                          ? 'AES-256-GCM 端到端加密'
                          : '未开启端到端加密',
                      accent: cfg.hasStoredEncryptionPassword
                          ? NexusColors.emerald
                          : NexusColors.amber,
                    ),
                    _statusChip(
                      icon: cfg.autoSync
                          ? Icons.bolt_rounded
                          : Icons.pan_tool_alt_outlined,
                      label: cfg.autoSync ? '自动同步已开启' : '仅手动同步',
                      accent: NexusColors.textSecondary,
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  FilledButton.icon(
                    onPressed: () => WebDavSyncDialog.show(
                      context,
                      controller: widget.controller,
                    ),
                    icon: const Icon(Icons.tune_rounded, size: 16.5),
                    label: Text(configured ? '修改 WebDAV 配置' : '配置 WebDAV 云同步'),
                  ),
                  if (configured)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        OutlinedButton.icon(
                          onPressed: syncing
                              ? null
                              : () => _quickSyncWebDav(cfg.defaultSyncMode),
                          style: OutlinedButton.styleFrom(
                            side: const BorderSide(
                              color: NexusColors.borderActive,
                            ),
                          ),
                          icon: syncing
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : Icon(
                                  switch (cfg.defaultSyncMode) {
                                    SyncMode.merge => Icons.sync_rounded,
                                    SyncMode.pullOverwrite =>
                                      Icons.cloud_download_outlined,
                                    SyncMode.pushOverwrite =>
                                      Icons.cloud_upload_outlined,
                                  },
                                  size: 16.5,
                                  color: NexusColors.emerald,
                                ),
                          label: Text(
                            syncing
                                ? '正在同步...'
                                : '立即同步（${cfg.defaultSyncMode.label}）',
                          ),
                        ),
                        const SizedBox(width: 6),
                        PopupMenuButton<SyncMode>(
                          enabled: !syncing,
                          tooltip: '选择其他方式执行一次同步',
                          popUpAnimationStyle:
                              NexusTheme.crispMenuAnimationStyle,
                          color: NexusColors.bgElevated,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                            side: const BorderSide(
                              color: NexusColors.borderActive,
                            ),
                          ),
                          onSelected: _quickSyncWebDav,
                          itemBuilder: (_) => [
                            for (final mode in SyncMode.values)
                              PopupMenuItem<SyncMode>(
                                value: mode,
                                child: Row(
                                  children: [
                                    Icon(
                                      switch (mode) {
                                        SyncMode.merge => Icons.sync_rounded,
                                        SyncMode.pullOverwrite =>
                                          Icons.cloud_download_outlined,
                                        SyncMode.pushOverwrite =>
                                          Icons.cloud_upload_outlined,
                                      },
                                      size: 16,
                                      color: mode == SyncMode.merge
                                          ? NexusColors.emerald
                                          : NexusColors.amber,
                                    ),
                                    const SizedBox(width: 10),
                                    Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Row(
                                          children: [
                                            Text(
                                              mode.label,
                                              style: const TextStyle(
                                                fontSize: 12.8,
                                                fontWeight: FontWeight.w600,
                                                color: NexusColors.textPrimary,
                                              ),
                                            ),
                                            if (mode == cfg.defaultSyncMode) ...[
                                              const SizedBox(width: 6),
                                              const Text(
                                                '默认',
                                                style: TextStyle(
                                                  fontSize: 10.5,
                                                  color: NexusColors.emerald,
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                        Text(
                                          switch (mode) {
                                            SyncMode.merge =>
                                              '智能合并本地与云端（仅本次）',
                                            SyncMode.pullOverwrite =>
                                              '以云端覆盖本机（仅本次）',
                                            SyncMode.pushOverwrite =>
                                              '以本机覆盖云端（仅本次）',
                                          },
                                          style: const TextStyle(
                                            fontSize: 11,
                                            color: NexusColors.textSecondary,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                          ],
                          child: Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: NexusColors.borderActive,
                              ),
                            ),
                            child: Icon(
                              Icons.more_horiz_rounded,
                              size: 18,
                              color: syncing
                                  ? NexusColors.textMuted
                                  : NexusColors.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildUpdatesSection() {
    final state = widget.controller.updateState;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Brand & version header card
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: NexusColors.bgSurface,
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: NexusColors.borderSubtle),
          ),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Image.asset(
                  'assets/icons/app_icon.png',
                  width: 40,
                  height: 40,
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
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: NexusColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '当前版本 ${state.currentVersion.displayLabel} (Build ${state.currentVersion.buildNumber}) · MIT Open Source',
                      style: TextStyle(
                        fontFamily: NexusTheme.monospaceFontFamily,
                        fontSize: 11.2,
                        color: NexusColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              OutlinedButton.icon(
                onPressed: widget.controller.openUpdateReleasePage,
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  side: const BorderSide(color: NexusColors.borderActive),
                ),
                icon: const Icon(Icons.open_in_new_rounded, size: 14.5),
                label: const Text('GitHub', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        AppUpdatePanel(controller: widget.controller),
      ],
    );
  }

  Widget _sectionHeading(String title, String subtitle) {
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

  Widget _statusChip({
    required IconData icon,
    required String label,
    required Color accent,
  }) {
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

  Widget _closeOptionTile({
    required bool selected,
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return Material(
      color: selected
          ? NexusColors.emerald.withValues(alpha: 0.13)
          : NexusColors.bgSurface,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected
                  ? NexusColors.emerald.withValues(alpha: 0.5)
                  : NexusColors.borderSubtle,
            ),
          ),
          child: Row(
            children: [
              Icon(
                icon,
                size: 18,
                color: selected
                    ? NexusColors.emerald
                    : NexusColors.textSecondary,
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: selected
                            ? NexusColors.emerald
                            : NexusColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: NexusColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              if (selected)
                const Icon(
                  Icons.check_circle_rounded,
                  size: 18,
                  color: NexusColors.emerald,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
