import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:nexus_ssh/src/desktop/desktop_shortcuts.dart';
import 'package:nexus_ssh/src/state/app_controller.dart';
import 'package:nexus_ssh/src/ui/app_theme.dart';
import 'package:nexus_ssh/src/ui/settings/settings_shared.dart';

class SettingsShortcutsSection extends StatefulWidget {
  const SettingsShortcutsSection({super.key, required this.controller});

  final AppController controller;

  @override
  State<SettingsShortcutsSection> createState() =>
      _SettingsShortcutsSectionState();
}

class _SettingsShortcutsSectionState extends State<SettingsShortcutsSection> {
  ShortcutAction? _recordingAction;
  String? _shortcutHint;
  bool _shortcutHintIsWarning = false;

  @override
  void initState() {
    super.initState();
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
        hint:
            '已绑定为 ${captured.displayLabel}（提示：单 Ctrl+字母在部分 Linux Shell/Vim 中有原生用途）',
        isWarning: true,
      );
    } else {
      _stopRecording(hint: '已将「${target.title}」更新为 ${captured.displayLabel}');
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final cfg = widget.controller.shortcutConfig;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Expanded(
              child: SettingsSectionHeading(
                title: '桌面快捷键',
                subtitle: '默认采用零学习成本的 Windows 常规习惯，点击任意键位胶囊即可自定义录制',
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

        // 2. Terminal Ergonomic Toggles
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
              color:
                  (_shortcutHintIsWarning
                          ? NexusColors.amber
                          : NexusColors.emerald)
                      .withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(9),
              border: Border.all(
                color:
                    (_shortcutHintIsWarning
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
    final label = recording ? '请按键...' : (binding?.displayLabel ?? '未设置');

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
}
