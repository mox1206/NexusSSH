import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:nexus_ssh/src/mcp/mcp_approval_notifier.dart';
import 'package:nexus_ssh/src/mcp/mcp_gateway.dart';
import 'package:nexus_ssh/src/mcp/mcp_models.dart';
import 'package:nexus_ssh/src/mcp/mcp_protocol.dart';
import 'package:nexus_ssh/src/mcp/mcp_server.dart';

/// Independent, crash-isolated MCP subsystem service.
///
/// Design guarantees:
/// 1. Stores its own configuration in `<dataDir>/mcp_config_v1.json`, separate
///    from core app preferences and the encrypted host vault.
/// 2. Depends only on the narrow [McpTerminalGateway] adapter; `AppController`
///    and core SSH/SFTP modules have zero dependency on MCP.
/// 3. All lifecycle operations and tool executions are fault-isolated so any
///    MCP error or port bind failure never impacts normal app operation.
class McpService extends ChangeNotifier {
  McpService({
    required this.gateway,
    McpApprovalNotifier? approvalNotifier,
    Duration? approvalTimeout,
    this.serverVersion = '1.0.0',
  }) : _approvalNotifier = approvalNotifier ?? const NoopMcpApprovalNotifier(),
       _approvalTimeoutOverride = approvalTimeout {
    _protocol = McpProtocolHandler(
      onToolCall: _executeToolSafely,
      serverName: 'nexus-ssh',
      serverVersion: serverVersion,
    );
    _httpServer = McpHttpServer(
      protocolHandler: _protocol,
      tokenProvider: () => _config.token,
      onError: _recordInternalError,
    );
  }

  final McpTerminalGateway gateway;
  final McpApprovalNotifier _approvalNotifier;
  final Duration? _approvalTimeoutOverride;
  final String serverVersion;

  late final McpProtocolHandler _protocol;
  late final McpHttpServer _httpServer;

  String _dataDir = '';
  McpConfig _config = const McpConfig();
  McpServerStatus _status = McpServerStatus.stopped;
  int? _boundPort;
  String? _lastError;
  bool _disposed = false;
  int _approvalSeq = 0;
  int _auditSeq = 0;

  final List<McpApprovalRequest> _pendingApprovals = [];
  final Set<String> _trustedSessionIds = <String>{};
  final List<McpAuditEntry> _auditLog = [];

  McpConfig get config => _config;
  Duration get effectiveApprovalTimeout =>
      _approvalTimeoutOverride ?? Duration(seconds: _config.approvalTimeoutSec);
  McpServerStatus get status => _status;
  bool get isRunning => _status == McpServerStatus.running;
  int get activePort => _boundPort ?? _config.port;
  String get endpointUrl => 'http://127.0.0.1:$activePort/mcp';
  String? get lastError => _lastError;
  List<McpApprovalRequest> get pendingApprovals =>
      List<McpApprovalRequest>.unmodifiable(_pendingApprovals);
  McpApprovalRequest? get nextApproval => _pendingApprovals.firstOrNull;
  Set<String> get trustedSessionIds =>
      Set<String>.unmodifiable(_trustedSessionIds);
  List<McpAuditEntry> get auditLog => List<McpAuditEntry>.unmodifiable(_auditLog);

  File? get _configFile {
    if (_dataDir.trim().isEmpty) return null;
    return File('$_dataDir${Platform.pathSeparator}mcp_config_v1.json');
  }

  /// Safe initialization entry point: never throws to callers.
  Future<void> initialize(String dataDir) async {
    try {
      _dataDir = dataDir;
      _loadConfig();
      if (_config.token.isEmpty) {
        _config = _config.copyWith(token: generateSecureToken());
        _saveConfig();
      }
      if (_config.enabled) {
        await start();
      } else {
        _safeNotify();
      }
    } catch (e) {
      _recordInternalError('MCP 初始化失败: $e');
    }
  }

  static String generateSecureToken() {
    final rng = Random.secure();
    final bytes = List<int>.generate(24, (_) => rng.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  Future<bool> start() async {
    if (_disposed) return false;
    if (_config.token.isEmpty) {
      _config = _config.copyWith(token: generateSecureToken());
      _saveConfig();
    }
    _status = McpServerStatus.starting;
    _lastError = null;
    _safeNotify();
    try {
      final port = await _httpServer.start(_config.port);
      _boundPort = port;
      _status = McpServerStatus.running;
      _lastError = null;
      _safeNotify();
      return true;
    } catch (e) {
      _boundPort = null;
      _status = McpServerStatus.error;
      _lastError = '启动 MCP 服务失败 (127.0.0.1:${_config.port}): $e';
      _safeNotify();
      return false;
    }
  }

  Future<void> stop() async {
    _rejectAllPendingApprovals();
    try {
      await _httpServer.stop();
    } catch (_) {}
    _boundPort = null;
    _status = McpServerStatus.stopped;
    _safeNotify();
  }

  Future<void> setEnabled(bool enabled) async {
    _config = _config.copyWith(enabled: enabled);
    _saveConfig();
    if (enabled) {
      await start();
    } else {
      _lastError = null;
      await stop();
    }
  }

  Future<bool> updatePort(int port) async {
    final clamped = port.clamp(1024, 65535);
    if (_config.port == clamped && isRunning) return true;
    _config = _config.copyWith(port: clamped);
    _saveConfig();
    if (_config.enabled || isRunning) {
      return start();
    }
    _safeNotify();
    return true;
  }

  void setPolicy(McpAccessPolicy policy) {
    if (_config.policy == policy) return;
    _config = _config.copyWith(policy: policy);
    if (policy == McpAccessPolicy.readOnly) {
      _trustedSessionIds.clear();
      _rejectAllPendingApprovals();
    }
    _saveConfig();
    _safeNotify();
  }

  void updateNotificationConfig(McpNotificationConfig notification) {
    if (_config.notification == notification) return;
    _config = _config.copyWith(notification: notification);
    _saveConfig();
    _safeNotify();
  }

  void updateApprovalTimeoutSec(int seconds) {
    final clamped = seconds.clamp(15, 600);
    if (_config.approvalTimeoutSec == clamped) return;
    _config = _config.copyWith(approvalTimeoutSec: clamped);
    _saveConfig();
    _safeNotify();
  }

  Future<void> testApprovalNotification() async {
    final now = DateTime.now();
    final sample = McpApprovalRequest(
      id: 'mcp_test_notification',
      toolName: 'exec_command',
      title: '测试 MCP 审批提醒',
      summary: '这是一条测试通知，点击可唤起 Nexus SSH 主窗口',
      detail: 'echo "MCP notification test"',
      createdAt: now,
      expiresAt: now.add(effectiveApprovalTimeout),
    );
    await _approvalNotifier.notifyApprovalPending(
      request: sample,
      pendingCount: _pendingApprovals.length,
      config: _config.notification,
      forceShowWhenFocused: true,
    );
  }

  void regenerateToken() {
    _config = _config.copyWith(token: generateSecureToken());
    _saveConfig();
    _safeNotify();
  }

  void resolveApproval(String requestId, McpApprovalDecision decision) {
    final idx = _pendingApprovals.indexWhere((r) => r.id == requestId);
    if (idx < 0) return;
    final req = _pendingApprovals.removeAt(idx);
    if (decision == McpApprovalDecision.allowSession &&
        req.sessionId != null &&
        req.sessionId!.isNotEmpty &&
        !req.isHighRisk) {
      _trustedSessionIds.add(req.sessionId!);
    }
    if (!req.completer.isCompleted) {
      req.completer.complete(decision);
    }
    unawaited(_approvalNotifier.syncPendingCount(_pendingApprovals.length));
    _safeNotify();
  }

  void revokeSessionTrust(String sessionId) {
    if (_trustedSessionIds.remove(sessionId)) {
      _safeNotify();
    }
  }

  void emergencyRevokeAll({bool stopServer = false}) {
    _trustedSessionIds.clear();
    _rejectAllPendingApprovals();
    _safeNotify();
    if (stopServer) {
      unawaited(setEnabled(false));
    }
  }

  void clearAuditLog() {
    if (_auditLog.isEmpty) return;
    _auditLog.clear();
    _safeNotify();
  }

  // --- Client Configuration Generators (Antigravity & Claude Code) ---

  /// Generates the `mcp_config.json` snippet for Antigravity
  /// (`~/.gemini/config/mcp_config.json`).
  String buildAntigravityConfigJson() {
    return const JsonEncoder.withIndent('  ').convert({
      'mcpServers': {
        'nexus-ssh': {
          'url': endpointUrl,
          'headers': {'Authorization': 'Bearer ${_config.token}'},
        },
      },
    });
  }

  /// Generates the one-line CLI command for Claude Code.
  String buildClaudeCodeCliCommand() {
    return 'claude mcp add --transport http nexus-ssh $endpointUrl '
        '--header "Authorization: Bearer ${_config.token}"';
  }

  /// Generates the project/user `.mcp.json` snippet for Claude Code.
  String buildClaudeCodeJsonConfig() {
    return const JsonEncoder.withIndent('  ').convert({
      'mcpServers': {
        'nexus-ssh': {
          'type': 'http',
          'url': endpointUrl,
          'headers': {'Authorization': 'Bearer ${_config.token}'},
        },
      },
    });
  }

  // --- Tool Execution & Security Enforcement ---

  @visibleForTesting
  Future<McpToolResult> callToolForTesting(
    String toolName,
    Map<String, dynamic> args,
  ) {
    return _executeToolSafely(toolName, args);
  }

  Future<McpToolResult> _executeToolSafely(
    String toolName,
    Map<String, dynamic> args,
  ) async {
    final sw = Stopwatch()..start();
    final sessionIdArg = _optString(args, 'session_id');
    final initialSessionTitle = sessionIdArg != null
        ? gateway.findSession(sessionIdArg)?.title
        : null;
    var summary = toolName;
    var detail = _fallbackAuditDetail(args);
    try {
      // Prune trust entries for sessions that have already been closed.
      _pruneClosedTrustedSessions();

      if (gateway.isAppLocked) {
        const msg = _lockedError;
        _appendAudit(
          toolName: toolName,
          sessionId: sessionIdArg,
          sessionTitle: initialSessionTitle,
          summary: '应用已锁定，已拒绝调用',
          detail: detail,
          ok: false,
          durationMs: sw.elapsedMilliseconds,
          errorMessage: msg,
        );
        return const McpToolResult.error(msg);
      }

      final (result, auditSummary, auditDetail) = await _dispatchTool(
        toolName,
        args,
      );
      _requireUnlocked();
      summary = auditSummary;
      detail = auditDetail;
      final resolvedSessionTitle =
          initialSessionTitle ??
          (sessionIdArg != null
              ? gateway.findSession(sessionIdArg)?.title
              : null);
      _appendAudit(
        toolName: toolName,
        sessionId: sessionIdArg,
        sessionTitle: resolvedSessionTitle,
        summary: summary,
        detail: detail,
        ok: !result.isError,
        durationMs: sw.elapsedMilliseconds,
        errorMessage: result.isError ? result.data.toString() : null,
      );
      return result;
    } catch (e) {
      final err = e.toString();
      _appendAudit(
        toolName: toolName,
        sessionId: sessionIdArg,
        sessionTitle: initialSessionTitle,
        summary: summary,
        detail: detail,
        ok: false,
        durationMs: sw.elapsedMilliseconds,
        errorMessage: err,
      );
      return McpToolResult.error(err);
    }
  }

  static String _fallbackAuditDetail(Map<String, dynamic> args) {
    final cmd = args['command'];
    if (cmd is String && cmd.trim().isNotEmpty) return cmd;
    final text = args['text'];
    if (text is String && text.trim().isNotEmpty) return text;
    final path = args['path'];
    if (path is String && path.trim().isNotEmpty) return '路径: $path';
    return '';
  }

  Future<(McpToolResult, String, String)> _dispatchTool(
    String toolName,
    Map<String, dynamic> args,
  ) async {
    switch (toolName) {
      case 'list_sessions':
        final list = gateway
            .listSessions()
            .map(
              (s) => s.toJson(
                trustedForAutoApprove: _trustedSessionIds.contains(s.id),
              ),
            )
            .toList(growable: false);
        return (
          McpToolResult.ok({'sessions': list, 'count': list.length}),
          '列出 ${list.length} 个终端会话',
          '',
        );

      case 'read_terminal':
        final sid = _requireString(args, 'session_id');
        final mode = _optString(args, 'mode') ?? 'tail';
        final lines = _optInt(args, 'lines') ?? 120;
        final snap = gateway.readTerminal(
          sid,
          mode: mode == 'viewport' ? 'viewport' : 'tail',
          maxLines: lines,
        );
        return (
          McpToolResult.ok(snap.toJson()),
          '读取终端 ($mode, ${snap.lineCount} 行)',
          '模式: $mode\n请求行数: $lines\n返回行数: ${snap.lineCount}',
        );

      case 'write_terminal':
        final sid = _requireString(args, 'session_id');
        final text = _optString(args, 'text') ?? '';
        final controlKey = _optString(args, 'control_key');
        final pressEnter =
            args['press_enter'] is bool
                ? args['press_enter'] as bool
                : (text.isNotEmpty && controlKey == null);
        final waitMs = (_optInt(args, 'wait_ms') ?? 300).clamp(0, 5000);
        final readLines = (_optInt(args, 'read_lines') ?? 60).clamp(1, 400);

        final payload = _composeTerminalPayload(
          text: text,
          pressEnter: pressEnter,
          controlKey: controlKey,
        );
        if (payload.isEmpty) {
          return (
            const McpToolResult.error('text 与 control_key 不能同时为空'),
            '空输入被拒绝',
            '',
          );
        }

        final risk = McpRiskAnalyzer.assessCommand(text);
        final isCommandWrite = text.isNotEmpty && controlKey == null;
        final inputState = isCommandWrite
            ? gateway.inspectTerminalInput(sid)
            : const McpTerminalInputState();
        final hasInputConflict = isCommandWrite && inputState.hasPendingInput;
        final desc = _describeTerminalWrite(
          text: text,
          pressEnter: pressEnter,
          controlKey: controlKey,
        );
        final fullWriteDetail = _formatTerminalWriteDetail(
          text: text,
          pressEnter: pressEnter,
          controlKey: controlKey,
        );
        final auth = await _authorizeWriteDetailed(
          toolName: toolName,
          sessionId: sid,
          title: hasInputConflict ? '终端有未提交输入，等待确认' : '允许向终端写入输入？',
          summary: desc,
          detail: text.isNotEmpty ? text : desc,
          risk: risk,
          requireConfirmation: hasInputConflict,
          pendingUserInput: hasInputConflict ? inputState.pendingInput : null,
          canClearInput: isCommandWrite && !inputState.isAltBuffer,
        );
        if (auth.denial != null) {
          return (
            McpToolResult.error(auth.denial!),
            '已拒绝终端写入: $desc',
            fullWriteDetail,
          );
        }

        _requireUnlocked();
        var clearedExistingInput = false;
        if (auth.clearInput) {
          final latestInput = gateway.inspectTerminalInput(sid);
          if (!latestInput.isAltBuffer &&
              latestInput.clearLineSequence.isNotEmpty) {
            gateway.writeTerminal(sid, latestInput.clearLineSequence);
            clearedExistingInput = true;
            await Future<void>.delayed(const Duration(milliseconds: 40));
            _requireUnlocked();
          }
        }
        gateway.writeTerminal(sid, payload);
        Map<String, dynamic>? snapshot;
        if (waitMs > 0) {
          await Future<void>.delayed(Duration(milliseconds: waitMs));
          _requireUnlocked();
          try {
            snapshot = gateway
                .readTerminal(sid, mode: 'tail', maxLines: readLines)
                .toJson();
          } catch (_) {}
        }
        return (
          McpToolResult.ok({
            'ok': true,
            'session_id': sid,
            'bytes_sent': utf8.encode(payload).length,
            if (clearedExistingInput) 'cleared_existing_input': true,
            'terminal': ?snapshot,
          }),
          clearedExistingInput ? '清空当前行并写入终端: $desc' : '写入终端: $desc',
          fullWriteDetail,
        );

      case 'exec_command':
        final sid = _requireString(args, 'session_id');
        final command = _requireString(args, 'command');
        final timeoutSecs =
            (_optInt(args, 'timeout_secs') ?? _config.defaultExecTimeoutSec)
                .clamp(1, 300);

        final risk = McpRiskAnalyzer.assessCommand(command);
        final denial = await _authorizeWrite(
          toolName: toolName,
          sessionId: sid,
          title: '允许在远程 SSH 执行命令？',
          summary: _truncate(command, 120),
          detail: command,
          risk: risk,
        );
        if (denial != null) {
          return (
            McpToolResult.error(denial),
            '已拒绝执行命令: ${_truncate(command, 60)}',
            command,
          );
        }

        _requireUnlocked();
        final execRes = await gateway.execCommand(
          sid,
          command,
          timeoutSecs: timeoutSecs,
          maxOutputBytes: _config.maxOutputBytes,
        );
        return (
          McpToolResult.ok({
            'session_id': sid,
            'exit_code': execRes.exitCode,
            'stdout': execRes.stdout,
            'stderr': execRes.stderr,
            'timed_out': execRes.timedOut,
            'truncated': execRes.truncated,
          }),
          'SSH exec (exit=${execRes.exitCode ?? "?"}): ${_truncate(command, 60)}',
          command,
        );

      case 'list_hosts':
        final hosts = gateway
            .listHosts()
            .map((h) => h.toJson())
            .toList(growable: false);
        return (
          McpToolResult.ok({'hosts': hosts, 'count': hosts.length}),
          '列出 ${hosts.length} 台脱敏主机',
          '',
        );

      case 'connect_host':
        final hostId = _requireString(args, 'host_id');
        final waitTimeout = (_optInt(args, 'wait_timeout_secs') ?? 15).clamp(
          2,
          60,
        );
        final host = gateway.listHosts().where(
          (h) => h.id == hostId || h.name == hostId,
        ).firstOrNull;
        final hostDesc = host != null
            ? '${host.name} (${host.username}@${host.host}:${host.port})'
            : hostId;
        final denial = await _authorizeWrite(
          toolName: toolName,
          sessionId: null,
          title: '允许连接已保存主机？',
          summary: '建立 SSH 连接: $hostDesc',
          detail: hostDesc,
          risk: McpRiskAssessment.safe,
        );
        if (denial != null) {
          return (
            McpToolResult.error(denial),
            '已拒绝连接主机: $hostDesc',
            '目标主机: $hostDesc',
          );
        }
        _requireUnlocked();
        final session = await gateway.connectHost(
          hostId,
          waitTimeoutSecs: waitTimeout,
        );
        return (
          McpToolResult.ok(
            session.toJson(
              trustedForAutoApprove: _trustedSessionIds.contains(session.id),
            ),
          ),
          '连接主机 $hostDesc -> ${session.phase}',
          '目标主机: $hostDesc\n会话 ID: ${session.id}\n连接阶段: ${session.phase}',
        );

      case 'list_local_shells':
        final shells = gateway
            .listLocalShells()
            .map(
              (s) => {
                'shell_id': s.id,
                'name': s.name,
                'program': s.program,
                'is_default': s.isDefault,
              },
            )
            .toList(growable: false);
        return (
          McpToolResult.ok({'shells': shells, 'count': shells.length}),
          '列出 ${shells.length} 个本地 Shell',
          '',
        );

      case 'open_local_terminal':
        final shellId = _optString(args, 'shell_id');
        final cwd = _optString(args, 'cwd') ?? '';
        final label = (shellId != null && shellId.isNotEmpty)
            ? shellId
            : '默认本地终端';
        final localDetail = 'Shell: $label\n目录: ${cwd.isEmpty ? "默认" : cwd}';
        final denial = await _authorizeWrite(
          toolName: toolName,
          sessionId: null,
          title: '允许打开本地终端？',
          summary: '启动本地终端: $label${cwd.isNotEmpty ? " ($cwd)" : ""}',
          detail: localDetail,
          risk: McpRiskAssessment.safe,
        );
        if (denial != null) {
          return (
            McpToolResult.error(denial),
            '已拒绝打开本地终端: $label',
            localDetail,
          );
        }
        _requireUnlocked();
        final session = await gateway.openLocalTerminal(
          shellId: shellId,
          cwd: cwd,
        );
        return (
          McpToolResult.ok(
            session.toJson(
              trustedForAutoApprove: _trustedSessionIds.contains(session.id),
            ),
          ),
          '打开本地终端: ${session.title}',
          '$localDetail\n会话 ID: ${session.id}',
        );

      case 'sftp_list_dir':
        final sid = _requireString(args, 'session_id');
        final path = _optString(args, 'path') ?? '';
        final listing = await gateway.sftpListDir(sid, path: path);
        return (
          McpToolResult.ok({
            'session_id': sid,
            'current_path': listing.currentPath,
            'entries': listing.entries
                .map(
                  (e) => {
                    'name': e.name,
                    'path': e.path,
                    'kind': e.kind,
                    'size': e.size,
                    'permissions': e.permissionsRwx,
                    'modified_sec': e.modifiedSec,
                  },
                )
                .toList(growable: false),
          }),
          'SFTP 列目录: ${listing.currentPath} (${listing.entries.length} 项)',
          '目录: ${listing.currentPath}\n条目数: ${listing.entries.length}',
        );

      case 'sftp_read_file':
        final sid = _requireString(args, 'session_id');
        final path = _requireString(args, 'path');
        final maxBytes = (_optInt(args, 'max_bytes') ?? _config.maxOutputBytes)
            .clamp(1024, 2 * 1024 * 1024);
        final file = await gateway.sftpReadFile(sid, path, maxBytes: maxBytes);
        return (
          McpToolResult.ok({
            'session_id': sid,
            'path': file.path,
            'size': file.size,
            'truncated': file.truncated,
            'is_binary': file.isBinary,
            'content': file.content,
          }),
          'SFTP 读文件: ${file.path} (${file.size} B)',
          '文件路径: ${file.path}\n大小: ${file.size} 字节${file.truncated ? "（已截断）" : ""}${file.isBinary ? "（二进制）" : ""}',
        );

      case 'sftp_write_file':
        final sid = _requireString(args, 'session_id');
        final path = _requireString(args, 'path');
        final content = args['content'];
        if (content is! String) {
          return (
            const McpToolResult.error('参数 content 必须是字符串'),
            '缺少写入内容',
            '目标路径: $path',
          );
        }
        final createParents = args['create_parents'] == true;
        final risk = McpRiskAnalyzer.assessWritePath(path);
        final byteCount = utf8.encode(content).length;
        final auditWriteDetail =
            '目标路径: $path\n大小: $byteCount 字节${createParents ? "\n自动创建父目录: 是" : ""}\n--- 写入内容 ---\n${_truncate(content, 8000)}';
        final denial = await _authorizeWrite(
          toolName: toolName,
          sessionId: sid,
          title: '允许通过 SFTP 写入远程文件？',
          summary: '写入 $path ($byteCount 字节)',
          detail:
              '目标路径: $path\n大小: $byteCount 字节\n--- 内容预览 ---\n${_truncate(content, 400)}',
          risk: risk,
        );
        if (denial != null) {
          return (
            McpToolResult.error(denial),
            '已拒绝 SFTP 写入: $path',
            auditWriteDetail,
          );
        }
        _requireUnlocked();
        final written = await gateway.sftpWriteFile(
          sid,
          path,
          content,
          createParents: createParents,
        );
        return (
          McpToolResult.ok({
            'ok': true,
            'session_id': sid,
            'path': path,
            'bytes_written': written,
          }),
          'SFTP 写文件: $path ($written B)',
          auditWriteDetail,
        );

      default:
        return (
          McpToolResult.error('未知 MCP 工具: $toolName'),
          '未知工具: $toolName',
          '',
        );
    }
  }

  static const _lockedError = 'Nexus SSH 当前处于锁定状态，请先在应用内解锁后再调用 MCP 工具。';

  void _requireUnlocked() {
    if (gateway.isAppLocked) throw StateError(_lockedError);
  }

  void rejectPendingApprovals() {
    if (_pendingApprovals.isEmpty) return;
    _rejectAllPendingApprovals();
    _safeNotify();
  }

  /// Enforces [McpAccessPolicy] and [McpRiskAnalyzer].
  /// Returns `null` when allowed, or a user-facing denial reason string.
  Future<String?> _authorizeWrite({
    required String toolName,
    required String? sessionId,
    required String title,
    required String summary,
    required String detail,
    required McpRiskAssessment risk,
  }) async {
    final res = await _authorizeWriteDetailed(
      toolName: toolName,
      sessionId: sessionId,
      title: title,
      summary: summary,
      detail: detail,
      risk: risk,
    );
    return res.denial;
  }

  /// Extended authorization flow supporting non-blocking input-conflict pauses
  /// and optional shell line-clearing before writing MCP input.
  Future<({String? denial, bool clearInput})> _authorizeWriteDetailed({
    required String toolName,
    required String? sessionId,
    required String title,
    required String summary,
    required String detail,
    required McpRiskAssessment risk,
    bool requireConfirmation = false,
    String? pendingUserInput,
    bool canClearInput = false,
  }) async {
    if (_config.policy == McpAccessPolicy.readOnly) {
      return (
        denial:
            '当前 MCP 处于「仅只读模式」，已禁止执行写入或控制操作（$toolName）。如需放行，请在 Nexus SSH 设置 → MCP 服务中切换权限策略。',
        clearInput: false,
      );
    }

    // High-risk actions and active user input conflicts ALWAYS require explicit confirmation!
    final autoApprovedByPolicy =
        _config.policy == McpAccessPolicy.sessionAutoApprove &&
        !risk.isHighRisk;
    final autoApprovedBySession =
        sessionId != null &&
        _trustedSessionIds.contains(sessionId) &&
        !risk.isHighRisk;
    final alreadyAutoApproved = autoApprovedByPolicy || autoApprovedBySession;

    if (alreadyAutoApproved && !requireConfirmation) {
      return (denial: null, clearInput: false);
    }

    final sessionInfo = sessionId != null
        ? gateway.findSession(sessionId)
        : null;
    final timeout = effectiveApprovalTimeout;
    final now = DateTime.now();
    _approvalSeq += 1;
    final req = McpApprovalRequest(
      id: 'mcp_req_${now.millisecondsSinceEpoch}_$_approvalSeq',
      toolName: toolName,
      title: title,
      summary: summary,
      detail: detail,
      sessionId: sessionId,
      sessionTitle: sessionInfo?.title,
      isHighRisk: risk.isHighRisk,
      riskReason: risk.reason,
      pendingUserInput: pendingUserInput,
      canClearInput: canClearInput,
      alreadyAutoApproved: alreadyAutoApproved,
      createdAt: now,
      expiresAt: now.add(timeout),
    );

    _pendingApprovals.add(req);
    _safeNotify();
    unawaited(
      _approvalNotifier.notifyApprovalPending(
        request: req,
        pendingCount: _pendingApprovals.length,
        config: _config.notification,
      ),
    );

    try {
      final decision = await req.completer.future.timeout(
        timeout,
        onTimeout: () {
          _pendingApprovals.removeWhere((r) => r.id == req.id);
          unawaited(
            _approvalNotifier.syncPendingCount(_pendingApprovals.length),
          );
          _safeNotify();
          return McpApprovalDecision.timedOut;
        },
      );
      if (gateway.isAppLocked) {
        return (denial: _lockedError, clearInput: false);
      }
      switch (decision) {
        case McpApprovalDecision.deny:
          return (
            denial: '用户已拒绝该操作（$toolName），请勿自动重试，如有需要请先征得用户同意',
            clearInput: false,
          );
        case McpApprovalDecision.timedOut:
          return (
            denial:
                '确认超时：用户在 ${timeout.inSeconds} 秒内未确认该操作（$toolName），可能不在电脑前，操作未执行',
            clearInput: false,
          );
        case McpApprovalDecision.cancelled:
          return (
            denial: '确认请求已被取消（MCP 服务停止或访问策略变更），操作未执行（$toolName）',
            clearInput: false,
          );
        case McpApprovalDecision.allowOnce:
        case McpApprovalDecision.allowOnceAndClearInput:
        case McpApprovalDecision.allowSession:
          break;
      }
      return (
        denial: null,
        clearInput: decision == McpApprovalDecision.allowOnceAndClearInput,
      );
    } catch (_) {
      _pendingApprovals.removeWhere((r) => r.id == req.id);
      unawaited(_approvalNotifier.syncPendingCount(_pendingApprovals.length));
      _safeNotify();
      return (denial: '操作确认流程已中断', clearInput: false);
    }
  }

  static String _composeTerminalPayload({
    required String text,
    required bool pressEnter,
    String? controlKey,
  }) {
    final buf = StringBuffer();
    if (text.isNotEmpty) {
      buf.write(text);
      if (pressEnter) {
        buf.write('\r');
      }
    }
    if (controlKey != null) {
      switch (controlKey) {
        case 'ctrl_c':
          buf.write('\x03');
        case 'ctrl_d':
          buf.write('\x04');
        case 'ctrl_z':
          buf.write('\x1a');
        case 'ctrl_l':
          buf.write('\x0c');
        case 'tab':
          buf.write('\t');
        case 'esc':
          buf.write('\x1b');
        case 'enter':
          buf.write('\r');
      }
    }
    return buf.toString();
  }

  static String _describeTerminalWrite({
    required String text,
    required bool pressEnter,
    String? controlKey,
  }) {
    final parts = <String>[];
    if (text.isNotEmpty) {
      parts.add(_truncate(text.replaceAll('\n', '\\n'), 80));
      if (pressEnter) parts.add('[Enter]');
    }
    if (controlKey != null) {
      parts.add('[$controlKey]');
    }
    return parts.join(' ');
  }

  static String _formatTerminalWriteDetail({
    required String text,
    required bool pressEnter,
    String? controlKey,
  }) {
    if (text.isNotEmpty && controlKey == null) {
      return pressEnter ? '$text\n[Enter]' : text;
    }
    final parts = <String>[];
    if (text.isNotEmpty) {
      parts.add(text);
      if (pressEnter) parts.add('[Enter]');
    }
    if (controlKey != null) {
      parts.add('[$controlKey]');
    }
    return parts.join('\n');
  }

  static String _requireString(Map<String, dynamic> args, String key) {
    final v = args[key];
    if (v is! String || v.trim().isEmpty) {
      throw ArgumentError('缺少必填字符串参数: $key');
    }
    return v.trim();
  }

  static String? _optString(Map<String, dynamic> args, String key) {
    final v = args[key];
    return v is String ? v : null;
  }

  static int? _optInt(Map<String, dynamic> args, String key) {
    final v = args[key];
    if (v is int) return v;
    if (v is num) return v.toInt();
    return null;
  }

  static String _truncate(String value, int maxLen) {
    if (value.length <= maxLen) return value;
    return '${value.substring(0, maxLen)}…';
  }

  void _pruneClosedTrustedSessions() {
    if (_trustedSessionIds.isEmpty) return;
    final openIds = gateway.listSessions().map((s) => s.id).toSet();
    final before = _trustedSessionIds.length;
    _trustedSessionIds.removeWhere((id) => !openIds.contains(id));
    if (_trustedSessionIds.length != before) {
      _safeNotify();
    }
  }

  void _appendAudit({
    required String toolName,
    required String summary,
    required bool ok,
    required int durationMs,
    String? sessionId,
    String? sessionTitle,
    String detail = '',
    String? errorMessage,
  }) {
    _auditSeq += 1;
    _auditLog.insert(
      0,
      McpAuditEntry(
        id: 'audit_$_auditSeq',
        timestamp: DateTime.now(),
        toolName: toolName,
        sessionId: sessionId,
        sessionTitle: sessionTitle,
        summary: summary,
        detail: detail,
        ok: ok,
        durationMs: durationMs,
        errorMessage: errorMessage,
      ),
    );
    if (_auditLog.length > 100) {
      _auditLog.removeRange(100, _auditLog.length);
    }
    _safeNotify();
  }

  void _recordInternalError(String message) {
    _lastError = message;
    _safeNotify();
  }

  void _rejectAllPendingApprovals() {
    if (_pendingApprovals.isEmpty) return;
    final pending = List<McpApprovalRequest>.from(_pendingApprovals);
    _pendingApprovals.clear();
    for (final req in pending) {
      if (!req.completer.isCompleted) {
        req.completer.complete(McpApprovalDecision.cancelled);
      }
    }
    unawaited(_approvalNotifier.syncPendingCount(0));
  }

  void _loadConfig() {
    final file = _configFile;
    if (file == null || !file.existsSync()) return;
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is Map<String, dynamic>) {
        _config = McpConfig.fromJson(decoded);
      }
    } catch (_) {
      // Corrupted MCP config must never crash or affect the host app.
    }
  }

  void _saveConfig() {
    final file = _configFile;
    if (file == null) return;
    try {
      if (!file.parent.existsSync()) {
        file.parent.createSync(recursive: true);
      }
      file.writeAsStringSync(jsonEncode(_config.toJson()));
    } catch (_) {}
  }

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _rejectAllPendingApprovals();
    _approvalNotifier.dispose();
    unawaited(_httpServer.stop());
    super.dispose();
  }
}
