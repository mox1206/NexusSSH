import 'package:flutter/material.dart';
import 'package:nexus_ssh/src/models/ssh_models.dart';
import 'package:nexus_ssh/src/state/app_controller.dart';
import 'package:nexus_ssh/src/ui/app_theme.dart';
import 'package:nexus_ssh/src/ui/settings/settings_shared.dart';
import 'package:nexus_ssh/src/ui/webdav_sync_dialog.dart';

class SettingsWebDavSection extends StatelessWidget {
  const SettingsWebDavSection({super.key, required this.controller});

  final AppController controller;

  Future<void> _quickSyncWebDav(BuildContext context, SyncMode mode) async {
    try {
      final res = await controller.syncWebDav(mode: mode);
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(res.message),
          backgroundColor: res.ok ? NexusColors.bgElevated : NexusColors.rose,
        ),
      );
    } catch (e) {
      if (!context.mounted) return;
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
    final cfg = controller.webDavConfig;
    final configured = cfg.isConfigured;
    final syncing = controller.syncingWebDav;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SettingsSectionHeading(
          title: 'WebDAV 云同步',
          subtitle: '跨设备加密同步主机资产与命令片段，兼容坚果云、Nextcloud、Alist / OpenList 等服务',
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
                      color:
                          (configured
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
                    SettingsStatusChip(
                      icon: Icons.sync_rounded,
                      label: '默认策略：${cfg.defaultSyncMode.label}',
                      accent: NexusColors.cyan,
                    ),
                    SettingsStatusChip(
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
                    SettingsStatusChip(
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
                    onPressed: () =>
                        WebDavSyncDialog.show(context, controller: controller),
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
                              : () =>
                                    _quickSyncWebDav(context, cfg.defaultSyncMode),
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
                          onSelected: (mode) => _quickSyncWebDav(context, mode),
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
}
