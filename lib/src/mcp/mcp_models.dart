import 'dart:async';

/// Permission policy controlling what MCP clients are allowed to do.
enum McpAccessPolicy {
  /// Only read-only tools are permitted (list sessions/hosts, read terminal, SFTP list/read).
  readOnly('read_only', '仅只读', '只允许查看手动共享的终端和已授权的 SFTP 目录，禁止执行命令或修改文件'),

  /// Every write/exec/connect action requires an explicit in-app confirmation prompt.
  confirmWrites(
    'confirm_writes',
    '写入与执行需确认（推荐）',
    '仅开放手动共享的内容，所有执行、交互、建连与文件写入均逐次确认',
  ),

  /// Normal writes proceed automatically on user-trusted sessions; untrusted sessions & high-risk commands still prompt.
  sessionAutoApprove(
    'session_auto_approve',
    '限时授权 SSH 命令',
    '可对当前客户端和连接授权 5 分钟的独立 SSH 命令。高危命令、终端输入、建连和文件写入仍逐次确认',
  );

  const McpAccessPolicy(this.storageValue, this.label, this.description);

  final String storageValue;
  final String label;
  final String description;

  static McpAccessPolicy fromStorage(String? raw) {
    for (final p in values) {
      if (p.storageValue == raw) return p;
    }
    return McpAccessPolicy.confirmWrites;
  }
}

enum McpServerStatus { stopped, starting, running, error }

/// Controls how Nexus SSH alerts the user when an MCP approval prompt arrives
/// while the window is unfocused, minimized, or hidden in the system tray.
///
/// Defaults to gentle mode: desktop notification banner + taskbar flash +
/// system alert sound, without forcibly stealing keyboard focus.
class McpNotificationConfig {
  const McpNotificationConfig({
    this.desktopNotification = true,
    this.taskbarFlash = true,
    this.sound = true,
    this.autoFocusWindow = false,
  });

  final bool desktopNotification;
  final bool taskbarFlash;
  final bool sound;
  final bool autoFocusWindow;

  bool get hasAnyAlertEnabled =>
      desktopNotification || taskbarFlash || sound || autoFocusWindow;

  String get modeSummary {
    if (!hasAnyAlertEnabled) return '已静音（仅应用内弹窗）';
    final parts = <String>[
      if (autoFocusWindow) '自动置前',
      if (desktopNotification) '桌面通知',
      if (taskbarFlash) '任务栏闪烁',
      if (sound) '提示音',
    ];
    final prefix = autoFocusWindow ? '强提醒' : '温和提醒';
    return '$prefix · ${parts.join(' + ')}';
  }

  McpNotificationConfig copyWith({
    bool? desktopNotification,
    bool? taskbarFlash,
    bool? sound,
    bool? autoFocusWindow,
  }) {
    return McpNotificationConfig(
      desktopNotification: desktopNotification ?? this.desktopNotification,
      taskbarFlash: taskbarFlash ?? this.taskbarFlash,
      sound: sound ?? this.sound,
      autoFocusWindow: autoFocusWindow ?? this.autoFocusWindow,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'desktop_notification': desktopNotification,
      'taskbar_flash': taskbarFlash,
      'sound': sound,
      'auto_focus_window': autoFocusWindow,
    };
  }

  factory McpNotificationConfig.fromJson(Object? raw) {
    if (raw is! Map) return const McpNotificationConfig();
    return McpNotificationConfig(
      desktopNotification: raw['desktop_notification'] is bool
          ? raw['desktop_notification'] as bool
          : true,
      taskbarFlash: raw['taskbar_flash'] is bool
          ? raw['taskbar_flash'] as bool
          : true,
      sound: raw['sound'] is bool ? raw['sound'] as bool : true,
      autoFocusWindow: raw['auto_focus_window'] == true,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is McpNotificationConfig &&
        other.desktopNotification == desktopNotification &&
        other.taskbarFlash == taskbarFlash &&
        other.sound == sound &&
        other.autoFocusWindow == autoFocusWindow;
  }

  @override
  int get hashCode =>
      Object.hash(desktopNotification, taskbarFlash, sound, autoFocusWindow);
}

class McpConfig {
  const McpConfig({
    this.enabled = false,
    this.port = 47321,
    this.token = '',
    this.policy = McpAccessPolicy.confirmWrites,
    this.defaultExecTimeoutSec = 30,
    this.maxOutputBytes = 262144,
    this.approvalTimeoutSec = 90,
    this.notification = const McpNotificationConfig(),
  });

  final bool enabled;
  final int port;
  final String token;
  final McpAccessPolicy policy;
  final int defaultExecTimeoutSec;
  final int maxOutputBytes;
  final int approvalTimeoutSec;
  final McpNotificationConfig notification;

  String get endpointUrl => 'http://127.0.0.1:$port/mcp';

  McpConfig copyWith({
    bool? enabled,
    int? port,
    String? token,
    McpAccessPolicy? policy,
    int? defaultExecTimeoutSec,
    int? maxOutputBytes,
    int? approvalTimeoutSec,
    McpNotificationConfig? notification,
  }) {
    return McpConfig(
      enabled: enabled ?? this.enabled,
      port: port ?? this.port,
      token: token ?? this.token,
      policy: policy ?? this.policy,
      defaultExecTimeoutSec:
          defaultExecTimeoutSec ?? this.defaultExecTimeoutSec,
      maxOutputBytes: maxOutputBytes ?? this.maxOutputBytes,
      approvalTimeoutSec: approvalTimeoutSec ?? this.approvalTimeoutSec,
      notification: notification ?? this.notification,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'enabled': enabled,
      'port': port,
      'policy': policy.storageValue,
      'default_exec_timeout_sec': defaultExecTimeoutSec,
      'max_output_bytes': maxOutputBytes,
      'approval_timeout_sec': approvalTimeoutSec,
      'notification': notification.toJson(),
    };
  }

  factory McpConfig.fromJson(Map<String, dynamic> json) {
    final rawPort = (json['port'] as num?)?.toInt() ?? 47321;
    final rawTimeout =
        (json['default_exec_timeout_sec'] as num?)?.toInt() ?? 30;
    final rawMaxBytes = (json['max_output_bytes'] as num?)?.toInt() ?? 262144;
    final rawApprovalTimeout =
        (json['approval_timeout_sec'] as num?)?.toInt() ?? 90;
    return McpConfig(
      enabled: json['enabled'] == true,
      port: rawPort.clamp(1024, 65535),
      token: (json['token'] as String? ?? '').trim(),
      policy: McpAccessPolicy.fromStorage(json['policy'] as String?),
      defaultExecTimeoutSec: rawTimeout.clamp(3, 300),
      maxOutputBytes: rawMaxBytes.clamp(8192, 1024 * 1024),
      approvalTimeoutSec: rawApprovalTimeout.clamp(15, 600),
      notification: McpNotificationConfig.fromJson(json['notification']),
    );
  }
}

enum McpApprovalDecision {
  deny,
  allowOnce,
  allowOnceAndClearInput,
  allowSession,

  /// 内部结果：用户在超时时间内未做任何确认。
  timedOut,

  /// 内部结果：确认请求被系统取消（如 MCP 服务停止、策略变更或应用锁定）。
  cancelled,
}

class McpApprovalRequest {
  McpApprovalRequest({
    this.clientName,
    required this.id,
    required this.toolName,
    required this.title,
    required this.summary,
    this.detail = '',
    this.sessionId,
    this.sessionTitle,
    this.isHighRisk = false,
    this.riskReason,
    this.pendingUserInput,
    this.canClearInput = false,
    this.alreadyAutoApproved = false,
    this.canTrustExec = false,
    DateTime? createdAt,
    DateTime? expiresAt,
  }) : createdAt = createdAt ?? DateTime.now(),
       expiresAt =
           expiresAt ??
           (createdAt ?? DateTime.now()).add(const Duration(seconds: 90)),
       completer = Completer<McpApprovalDecision>();

  final String id;
  final String? clientName;
  final String toolName;
  final String title;
  final String summary;
  final String detail;
  final String? sessionId;
  final String? sessionTitle;
  final bool isHighRisk;
  final String? riskReason;

  /// Non-empty when the target terminal prompt held uncommitted user input
  /// at the moment MCP requested `write_terminal`.
  final String? pendingUserInput;

  /// True when clearing the current shell input line before writing MCP input
  /// is supported (command write on non-alt-screen terminal).
  final bool canClearInput;

  /// True when the request would normally have been auto-approved by policy or
  /// session trust, and was paused specifically to avoid colliding with user input.
  final bool alreadyAutoApproved;
  final bool canTrustExec;

  final DateTime createdAt;
  final DateTime expiresAt;
  final Completer<McpApprovalDecision> completer;

  bool get hasPendingUserInput =>
      pendingUserInput != null && pendingUserInput!.trim().isNotEmpty;
}

class McpAuditEntry {
  const McpAuditEntry({
    this.id = '',
    required this.timestamp,
    required this.toolName,
    required this.summary,
    required this.ok,
    required this.durationMs,
    this.sessionId,
    this.sessionTitle,
    this.detail = '',
    this.errorMessage,
  });

  final String id;
  final DateTime timestamp;
  final String toolName;
  final String summary;
  final bool ok;
  final int durationMs;
  final String? sessionId;
  final String? sessionTitle;
  final String detail;
  final String? errorMessage;

  bool get hasExpandableDetail =>
      detail.trim().isNotEmpty ||
      (errorMessage != null && errorMessage!.trim().isNotEmpty) ||
      (sessionId != null && sessionId!.trim().isNotEmpty);
}

class McpRiskAssessment {
  const McpRiskAssessment({required this.isHighRisk, this.reason});

  final bool isHighRisk;
  final String? reason;

  static const safe = McpRiskAssessment(isHighRisk: false);
}

/// Heuristic high-risk command / path guard. High-risk operations ALWAYS require
/// explicit user confirmation, even on sessions trusted for auto-approve.
class McpRiskAnalyzer {
  McpRiskAnalyzer._();

  static final List<(RegExp, String)> _commandRules = [
    (
      RegExp(r'\brm\s+[^\n]*-[a-zA-Z]*[rRfF][a-zA-Z]*\b', caseSensitive: false),
      '包含递归/强制删除命令 (rm -rf)',
    ),
    (
      RegExp(r'\b(?:mkfs(?:\.\w+)?|fdisk|parted|wipefs|shred)\b'),
      '包含磁盘格式化或分区破坏命令',
    ),
    (RegExp(r'\bdd\s+[^\n]*\bof\s*=\s*/dev/'), '直接向块设备写入数据 (dd of=/dev/...)'),
    (
      RegExp(r'\b(?:shutdown|reboot|poweroff|halt|init\s+[06])\b'),
      '包含系统关机或重启指令',
    ),
    (RegExp(r'\b(?:chmod|chown)\s+[^\n]*-R\b'), '包含递归权限/属主变更'),
    (
      RegExp(r'\b(?:curl|wget)\b[^\n]*\|\s*(?:sudo\s+)?(?:ba|z|da)?sh\b'),
      '包含从网络直接管道执行脚本',
    ),
    (RegExp(r'\bsudo\b'), '包含提权操作 (sudo)'),
    (
      RegExp(r'\b(?:passwd|userdel|visudo|iptables\s+-F|ufw\s+disable)\b'),
      '包含账户/防火墙敏感变更',
    ),
    (RegExp(r'>\s*/dev/(?:sd|nvme|vd|hd|xvd)'), '直接重定向写入物理设备节点'),
    (RegExp(r':\(\)\s*\{\s*:\s*\|\s*:\s*&\s*\}\s*;\s*:'), '检测到 Fork 炸弹特征'),
  ];

  static final List<(RegExp, String)> _sensitiveWritePathRules = [
    (RegExp(r'^/etc/'), '修改系统配置目录 (/etc/)'),
    (RegExp(r'^/boot/'), '修改引导目录 (/boot/)'),
    (RegExp(r'^/(?:usr|bin|sbin|lib|lib64)/'), '修改系统二进制/库目录'),
    (RegExp(r'(?:^|/)\.ssh/authorized_keys$'), '修改 SSH 授权密钥 (authorized_keys)'),
    (RegExp(r'(?:^|/)\.ssh/id_'), '修改 SSH 私钥文件'),
    (RegExp(r'^/etc/sudoers'), '修改 sudoers 权限配置'),
  ];

  static McpRiskAssessment assessCommand(String command) {
    final trimmed = command.trim();
    if (trimmed.isEmpty) return McpRiskAssessment.safe;
    for (final (pattern, reason) in _commandRules) {
      if (pattern.hasMatch(trimmed)) {
        return McpRiskAssessment(isHighRisk: true, reason: reason);
      }
    }
    return McpRiskAssessment.safe;
  }

  static McpRiskAssessment assessWritePath(String remotePath) {
    final normalized = remotePath.trim().replaceAll('\\', '/');
    if (normalized.isEmpty) return McpRiskAssessment.safe;
    for (final (pattern, reason) in _sensitiveWritePathRules) {
      if (pattern.hasMatch(normalized)) {
        return McpRiskAssessment(isHighRisk: true, reason: reason);
      }
    }
    return McpRiskAssessment.safe;
  }
}

/// Persistent host-level MCP authorization entry, bound to a SHA-256 hash of
/// the host's `(host, port, username)` target so target edits automatically
/// suspend access until reauthorized.
class McpHostGrant {
  const McpHostGrant({
    required this.hostId,
    required this.targetHash,
    this.sftpRoot,
  });

  final String hostId;
  final String targetHash;
  final String? sftpRoot;

  McpHostGrant copyWith({
    String? targetHash,
    String? sftpRoot,
    bool clearSftpRoot = false,
  }) {
    return McpHostGrant(
      hostId: hostId,
      targetHash: targetHash ?? this.targetHash,
      sftpRoot: clearSftpRoot ? null : (sftpRoot ?? this.sftpRoot),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'host_id': hostId,
      'target_hash': targetHash,
      if (sftpRoot != null && sftpRoot!.isNotEmpty) 'sftp_root': sftpRoot,
    };
  }

  factory McpHostGrant.fromJson(Map<String, dynamic> json) {
    final rawRoot = (json['sftp_root'] as String?)?.trim();
    return McpHostGrant(
      hostId: (json['host_id'] as String? ?? '').trim(),
      targetHash: (json['target_hash'] as String? ?? '').trim(),
      sftpRoot: (rawRoot != null && rawRoot.isNotEmpty) ? rawRoot : null,
    );
  }
}
