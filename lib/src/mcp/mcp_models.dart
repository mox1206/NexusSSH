import 'dart:async';

/// Permission policy controlling what MCP clients are allowed to do.
enum McpAccessPolicy {
  /// Only read-only tools are permitted (list sessions/hosts, read terminal, SFTP list/read).
  readOnly('read_only', '仅只读（最安全）', '只允许查询会话、读取终端屏幕和读取 SFTP 文件，禁止执行命令或修改文件'),

  /// Every write/exec/connect action requires an explicit in-app confirmation prompt.
  confirmWrites(
    'confirm_writes',
    '写入与执行需确认（推荐）',
    '只读操作直接放行；执行命令、终端输入、建连与写入文件会弹出确认卡片（可临时授权单个会话）',
  ),

  /// Normal writes proceed automatically on user-trusted sessions; untrusted sessions & high-risk commands still prompt.
  sessionAutoApprove(
    'session_auto_approve',
    '高危拦截（非高危自动放行）',
    '普通命令与写入自动执行；高危命令（rm -rf / reboot / sudo / 写系统敏感路径等）仍会强制弹窗确认',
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

class McpConfig {
  const McpConfig({
    this.enabled = false,
    this.port = 47321,
    this.token = '',
    this.policy = McpAccessPolicy.confirmWrites,
    this.defaultExecTimeoutSec = 30,
    this.maxOutputBytes = 262144,
  });

  final bool enabled;
  final int port;
  final String token;
  final McpAccessPolicy policy;
  final int defaultExecTimeoutSec;
  final int maxOutputBytes;

  String get endpointUrl => 'http://127.0.0.1:$port/mcp';

  McpConfig copyWith({
    bool? enabled,
    int? port,
    String? token,
    McpAccessPolicy? policy,
    int? defaultExecTimeoutSec,
    int? maxOutputBytes,
  }) {
    return McpConfig(
      enabled: enabled ?? this.enabled,
      port: port ?? this.port,
      token: token ?? this.token,
      policy: policy ?? this.policy,
      defaultExecTimeoutSec:
          defaultExecTimeoutSec ?? this.defaultExecTimeoutSec,
      maxOutputBytes: maxOutputBytes ?? this.maxOutputBytes,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'enabled': enabled,
      'port': port,
      'token': token,
      'policy': policy.storageValue,
      'default_exec_timeout_sec': defaultExecTimeoutSec,
      'max_output_bytes': maxOutputBytes,
    };
  }

  factory McpConfig.fromJson(Map<String, dynamic> json) {
    final rawPort = (json['port'] as num?)?.toInt() ?? 47321;
    final rawTimeout = (json['default_exec_timeout_sec'] as num?)?.toInt() ?? 30;
    final rawMaxBytes = (json['max_output_bytes'] as num?)?.toInt() ?? 262144;
    return McpConfig(
      enabled: json['enabled'] == true,
      port: rawPort.clamp(1024, 65535),
      token: (json['token'] as String? ?? '').trim(),
      policy: McpAccessPolicy.fromStorage(json['policy'] as String?),
      defaultExecTimeoutSec: rawTimeout.clamp(3, 300),
      maxOutputBytes: rawMaxBytes.clamp(8192, 1024 * 1024),
    );
  }
}

enum McpApprovalDecision { deny, allowOnce, allowSession }

class McpApprovalRequest {
  McpApprovalRequest({
    required this.id,
    required this.toolName,
    required this.title,
    required this.summary,
    this.detail = '',
    this.sessionId,
    this.sessionTitle,
    this.isHighRisk = false,
    this.riskReason,
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now(),
       completer = Completer<McpApprovalDecision>();

  final String id;
  final String toolName;
  final String title;
  final String summary;
  final String detail;
  final String? sessionId;
  final String? sessionTitle;
  final bool isHighRisk;
  final String? riskReason;
  final DateTime createdAt;
  final Completer<McpApprovalDecision> completer;
}

class McpAuditEntry {
  const McpAuditEntry({
    required this.timestamp,
    required this.toolName,
    required this.summary,
    required this.ok,
    required this.durationMs,
    this.sessionId,
    this.errorMessage,
  });

  final DateTime timestamp;
  final String toolName;
  final String summary;
  final bool ok;
  final int durationMs;
  final String? sessionId;
  final String? errorMessage;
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
    (
      RegExp(r'\bdd\s+[^\n]*\bof\s*=\s*/dev/'),
      '直接向块设备写入数据 (dd of=/dev/...)',
    ),
    (
      RegExp(r'\b(?:shutdown|reboot|poweroff|halt|init\s+[06])\b'),
      '包含系统关机或重启指令',
    ),
    (
      RegExp(r'\b(?:chmod|chown)\s+[^\n]*-R\b'),
      '包含递归权限/属主变更',
    ),
    (
      RegExp(r'\b(?:curl|wget)\b[^\n]*\|\s*(?:sudo\s+)?(?:ba|z|da)?sh\b'),
      '包含从网络直接管道执行脚本',
    ),
    (
      RegExp(r'\bsudo\b'),
      '包含提权操作 (sudo)',
    ),
    (
      RegExp(r'\b(?:passwd|userdel|visudo|iptables\s+-F|ufw\s+disable)\b'),
      '包含账户/防火墙敏感变更',
    ),
    (
      RegExp(r'>\s*/dev/(?:sd|nvme|vd|hd|xvd)'),
      '直接重定向写入物理设备节点',
    ),
    (
      RegExp(r':\(\)\s*\{\s*:\s*\|\s*:\s*&\s*\}\s*;\s*:'),
      '检测到 Fork 炸弹特征',
    ),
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
