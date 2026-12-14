import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:nexus_ssh/src/mcp/mcp_approval_notifier.dart';
import 'package:nexus_ssh/src/mcp/mcp_gateway.dart';
import 'package:nexus_ssh/src/mcp/mcp_models.dart';
import 'package:nexus_ssh/src/mcp/mcp_protocol.dart';
import 'package:nexus_ssh/src/mcp/mcp_server.dart';
import 'package:nexus_ssh/src/rust/ssh_bridge.dart';
import 'package:nexus_ssh/src/security/device_secrets.dart';

class McpSharedHostView {
  const McpSharedHostView({
    required this.host,
    required this.grant,
    required this.targetChanged,
    this.onlineSessionId,
    this.grantStatusText = '',
  });

  final McpHostSummary host;
  final McpHostGrant grant;
  final bool targetChanged;
  final String? onlineSessionId;
  final String grantStatusText;

  bool get isOnline => onlineSessionId != null;
}

class _ClientAccess {
  _ClientAccess(this.token);
  final String token;

  /// Memory-only temporary session shares (e.g. approved ad-hoc connections).
  final shares = <String, ({int revision, String? root})>{};

  /// Persistent host-level whitelist bound to `targetHash` (stored encrypted).
  final hostGrants = <String, McpHostGrant>{};

  /// Persistent toggle: when true, client can open & access local terminals directly.
  bool local = false;

  /// Persistent toggle: when true, client can list non-whitelisted hosts and request
  /// temporary connection approval (memory-only, never persisted to whitelist).
  bool hosts = false;

  bool sharesTempSession(McpSessionSummary? session) =>
      session != null &&
      session.phase == 'connected' &&
      shares[session.id]?.revision == session.connectionRevision;

  void resetTemporary() {
    shares.clear();
  }

  void reset() {
    shares.clear();
    hostGrants.clear();
    local = hosts = false;
  }
}

class _McpCall {
  _McpCall(this.epoch, this.source, this.access, this.sid);
  final int epoch;
  final McpClient source;
  final _ClientAccess access;
  final String? sid;
  String? get client => source.sessionId;
  String authorization = '共享范围';
  String get label =>
      '${source.name} · ${client == null ? "单次请求" : client!.substring(0, 8)}';
}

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
    String Function(String plaintext)? sealBlob,
    String Function(String ciphertext)? openBlob,
  }) : _approvalNotifier = approvalNotifier ?? const NoopMcpApprovalNotifier(),
       _approvalTimeoutOverride = approvalTimeout,
       _sealBlob = sealBlob ?? RustSshBackend.sealVaultBlob,
       _openBlob = openBlob ?? RustSshBackend.openVaultBlob {
    _protocol = McpProtocolHandler(
      onToolCall: _executeToolSafely,
      serverName: 'nexus-ssh',
      serverVersion: serverVersion,
    );
    _httpServer = McpHttpServer(
      protocolHandler: _protocol,
      tokenProvider: () => _tokens,
      onError: _recordInternalError,
    );
  }

  final McpTerminalGateway gateway;
  final McpApprovalNotifier _approvalNotifier;
  final Duration? _approvalTimeoutOverride;
  final String serverVersion;
  final String Function(String plaintext) _sealBlob;
  final String Function(String ciphertext) _openBlob;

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
  // Only credentials are persistent. Every client starts with an empty scope.
  static const defaultClient = '默认客户端';
  final _clients = {defaultClient: _ClientAccess('')};
  String _selectedName = defaultClient;
  String get selectedClient => _selectedName;
  List<String> get clientNames => List.unmodifiable(_clients.keys);
  _ClientAccess get _selected => _clients[_selectedName]!;
  Map<String, String> get _tokens => {
    for (final entry in _clients.entries)
      if (entry.value.token.isNotEmpty && entry.key != _revoking)
        entry.key: entry.value.token,
  };

  void selectClient(String name) {
    if (!_clients.containsKey(name) || _saving) return;
    _selectedName = name;
    _safeNotify();
  }

  bool get allowLocal => _selected.local;
  bool get allowHostList => _selected.hosts;
  void setDiscovery({bool? local, bool? hosts}) {
    if (gateway.isAppLocked) return;
    _selected.local = local ?? _selected.local;
    _selected.hosts = hosts ?? _selected.hosts;
    _invalidate();
    _saveAcl();
    _safeNotify();
  }

  static String computeHostTargetHash(McpHostSummary host) {
    final canonical =
        'nexus-mcp-host-v1|${host.host.trim().toLowerCase()}|${host.port}|${host.username.trim()}';
    return sha256.convert(utf8.encode(canonical)).toString();
  }

  static final RegExp _sha256HexRe = RegExp(r'^[0-9a-f]{64}$');

  McpHostSummary? _findHost(String hostId) =>
      gateway.listHosts().where((h) => h.id == hostId).firstOrNull;

  bool _hasValidHostGrant(_ClientAccess access, String hostId) {
    final grant = access.hostGrants[hostId];
    if (grant == null) return false;
    final host = _findHost(hostId);
    if (host == null) return false;
    return computeHostTargetHash(host) == grant.targetHash;
  }

  bool _canAccessSession(_ClientAccess access, McpSessionSummary? session) {
    if (session == null || session.phase != 'connected') return false;
    if (access.sharesTempSession(session)) return true;
    if (session.isLocal) return access.local;
    final hostId = session.hostId;
    if (hostId != null && hostId.isNotEmpty) {
      return _hasValidHostGrant(access, hostId);
    }
    return false;
  }

  String? _resolvedSftpRoot(_ClientAccess access, McpSessionSummary? session) {
    if (session == null || session.phase != 'connected' || session.isLocal) {
      return null;
    }
    if (access.sharesTempSession(session)) {
      final tempRoot = access.shares[session.id]?.root;
      if (tempRoot != null && tempRoot.isNotEmpty) return tempRoot;
    }
    final hostId = session.hostId;
    if (hostId != null &&
        hostId.isNotEmpty &&
        _hasValidHostGrant(access, hostId)) {
      return access.hostGrants[hostId]?.sftpRoot;
    }
    return null;
  }

  List<McpHostSummary> get savedHosts => gateway.listHosts();

  List<McpSharedHostView> get sharedHosts {
    final allHosts = {for (final h in gateway.listHosts()) h.id: h};
    final sessions = availableSessions;
    final result = <McpSharedHostView>[];
    for (final grant in _selected.hostGrants.values) {
      final host = allHosts[grant.hostId];
      if (host == null) continue;
      final targetChanged = computeHostTargetHash(host) != grant.targetHash;
      final online = targetChanged
          ? null
          : sessions
                .where((s) => !s.isLocal && s.hostId == host.id)
                .firstOrNull;
      result.add(
        McpSharedHostView(
          host: host,
          grant: grant,
          targetChanged: targetChanged,
          onlineSessionId: online?.id,
          grantStatusText: online != null ? grantStatus(online.id) : '',
        ),
      );
    }
    return result;
  }

  int get sharedHostCount => sharedHosts.where((h) => !h.targetChanged).length;

  List<McpSessionSummary> get tempSharedSessions => availableSessions
      .where(
        (s) =>
            _selected.sharesTempSession(s) &&
            !(s.isLocal && _selected.local) &&
            !(s.hostId != null && _hasValidHostGrant(_selected, s.hostId!)),
      )
      .toList(growable: false);

  void setSharedHosts(Set<String> hostIds) {
    if (gateway.isAppLocked) return;
    final allHosts = {for (final h in gateway.listHosts()) h.id: h};
    final next = <String, McpHostGrant>{};
    for (final id in hostIds) {
      final existing = _selected.hostGrants[id];
      final host = allHosts[id];
      if (host == null) continue;
      if (existing != null) {
        next[id] = existing;
      } else {
        next[id] = McpHostGrant(
          hostId: id,
          targetHash: computeHostTargetHash(host),
        );
      }
    }
    _selected.hostGrants
      ..clear()
      ..addAll(next);
    _invalidate();
    _saveAcl();
    _safeNotify();
  }

  void removeHostGrant(String hostId) {
    if (gateway.isAppLocked) return;
    if (_selected.hostGrants.remove(hostId) == null) return;
    _invalidate();
    _saveAcl();
    _safeNotify();
  }

  void setHostSftpRoot(String hostId, String? sftpRoot) {
    if (gateway.isAppLocked) return;
    final existing = _selected.hostGrants[hostId];
    if (existing == null) return;
    final trimmed = sftpRoot?.trim();
    if (trimmed != null && trimmed.isNotEmpty && !validPath(trimmed)) {
      throw ArgumentError('请选择绝对目录路径');
    }
    _selected.hostGrants[hostId] = existing.copyWith(
      sftpRoot: trimmed,
      clearSftpRoot: trimmed == null || trimmed.isEmpty,
    );
    _invalidate();
    _saveAcl();
    _safeNotify();
  }

  void reauthorizeHostGrant(String hostId) {
    if (gateway.isAppLocked) return;
    final existing = _selected.hostGrants[hostId];
    final host = _findHost(hostId);
    if (existing == null || host == null) return;
    _selected.hostGrants[hostId] = existing.copyWith(
      targetHash: computeHostTargetHash(host),
    );
    _invalidate();
    _saveAcl();
    _safeNotify();
  }

  void revokeTempSessions() {
    if (_selected.shares.isEmpty) return;
    _selected.shares.clear();
    _invalidate();
    _safeNotify();
  }

  int _epoch = 0;
  int _lifecycle = 0;
  final _grants = <({String client, String sid}), DateTime>{};
  final _writing = <String>{};
  Timer? _expiryTimer;
  List<McpSessionSummary> get availableSessions =>
      gateway.listSessions().where((s) => s.phase == 'connected').toList();
  int get sharedTerminalCount => availableSessions
      .where(
        (session) =>
            _clients.values.any((access) => _canAccessSession(access, session)),
      )
      .length;
  int get activeGrantCount =>
      _grants.keys.where((key) => _trusted(key.client, key.sid)).length;

  String grantStatus(String sid) {
    final active = _grants.entries.where(
      (g) =>
          g.key.sid == sid &&
          _httpServer.sessionOwner(g.key.client) == _selectedName &&
          _trusted(g.key.client, sid),
    );
    return active.map((g) {
      final remaining = g.value
          .difference(DateTime.now())
          .inSeconds
          .clamp(0, 300);
      return '\n命令授权 · ${g.key.client.substring(0, 8)} · 剩余 ${remaining ~/ 60} 分 ${remaining % 60} 秒';
    }).join();
  }

  Iterable<McpSessionSummary> _visibleSessions(_McpCall call) =>
      availableSessions.where(
        (s) => !s.sensitive && _canAccessSession(call.access, s),
      );
  bool isShared(String sid) =>
      _canAccessSession(_selected, gateway.findSession(sid));

  String? sharedRoot(String sid) =>
      _resolvedSftpRoot(_selected, gateway.findSession(sid));

  static bool validPath(String path) =>
      path == '/' ||
      (path.startsWith('/') &&
          !RegExp(r'[\\\x00-\x1f\x7f]').hasMatch(path) &&
          path
              .split('/')
              .skip(1)
              .every(
                (part) =>
                    part.isNotEmpty &&
                    part != '.' &&
                    part != '..' &&
                    part.trim() == part,
              ));

  void shareSession(String sid, bool enabled, {String? sftpRoot}) {
    if (enabled) {
      final session = gateway.findSession(sid);
      if (gateway.isAppLocked ||
          session == null ||
          session.phase != 'connected') {
        return;
      }
      if (sftpRoot != null && (session.isLocal || !validPath(sftpRoot))) {
        throw ArgumentError('请选择绝对目录路径');
      }
      _selected.shares[sid] = (
        revision: session.connectionRevision,
        root: sftpRoot,
      );
    } else {
      _selected.shares.remove(sid);
    }
    _invalidate(sid: sid);
    _safeNotify();
  }

  void _invalidate({
    String? sid,
    bool dropShares = false,
    bool dropPersistent = false,
  }) {
    _epoch++;
    _grants.removeWhere((key, _) => sid == null || key.sid == sid);
    if (_grants.isEmpty) _expiryTimer?.cancel();
    if (dropPersistent) {
      for (final access in _clients.values) {
        access.reset();
      }
    } else if (dropShares) {
      for (final access in _clients.values) {
        access.resetTemporary();
      }
    }
    _rejectAllPendingApprovals();
  }

  void onWorkspaceChanged() {
    if (gateway.isAppLocked) {
      if (_clients.values.any((a) => a.shares.isNotEmpty) ||
          _pendingApprovals.isNotEmpty ||
          _grants.isNotEmpty) {
        _invalidate(dropShares: true);
        _safeNotify();
      }
      return;
    }
    final stale = <String>{};
    for (final access in _clients.values) {
      access.shares.removeWhere((sid, _) {
        if (access.sharesTempSession(gateway.findSession(sid))) return false;
        stale.add(sid);
        return true;
      });
    }
    // Prune deleted hosts from persistent grants when host list is available.
    final hostIds = gateway.listHosts().map((h) => h.id).toSet();
    var prunedGrants = false;
    if (hostIds.isNotEmpty) {
      for (final access in _clients.values) {
        final before = access.hostGrants.length;
        access.hostGrants.removeWhere((hostId, _) => !hostIds.contains(hostId));
        if (access.hostGrants.length != before) prunedGrants = true;
      }
    }
    for (final sid in stale) {
      _invalidate(sid: sid);
    }
    if (prunedGrants) {
      _invalidate();
      _saveAcl();
    }
    if (stale.isNotEmpty || prunedGrants) _safeNotify();
  }

  bool _trusted(String? client, String sid) =>
      client != null &&
      (_clients[_httpServer.sessionOwner(client)] != null &&
          _canAccessSession(
            _clients[_httpServer.sessionOwner(client)]!,
            gateway.findSession(sid),
          )) &&
      (_grants[(client: client, sid: sid)]?.isAfter(DateTime.now()) ?? false);

  void _expireGrants() {
    _grants.removeWhere(
      (key, end) =>
          !end.isAfter(DateTime.now()) || !_trusted(key.client, key.sid),
    );
    if (_grants.isEmpty) _expiryTimer?.cancel();
    _safeNotify();
  }

  final List<McpAuditEntry> _auditLog = [];

  McpConfig get config => _config.copyWith(token: _tokens[_selectedName] ?? '');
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
  Set<String> get trustedSessionIds => Set<String>.unmodifiable(
    _grants.keys
        .where(
          (key) =>
              _httpServer.sessionOwner(key.client) == _selectedName &&
              _trusted(key.client, key.sid),
        )
        .map((key) => key.sid),
  );
  List<McpAuditEntry> get auditLog =>
      List<McpAuditEntry>.unmodifiable(_auditLog);

  File? get _configFile {
    if (_dataDir.trim().isEmpty) return null;
    return File('$_dataDir${Platform.pathSeparator}mcp_config_v1.json');
  }

  File? get _aclFile {
    if (_dataDir.trim().isEmpty) return null;
    return File('$_dataDir${Platform.pathSeparator}mcp_acl_v1.enc');
  }

  /// Safe initialization entry point: never throws to callers.
  Future<void> initialize(String dataDir) async {
    try {
      _dataDir = dataDir;
      _loadConfig();
      final saved = await DeviceSecrets.storage.read(key: _tokenKey);
      if (_disposed) return;
      final legacyToken = _config.token;
      _config = _config.copyWith(token: '');
      final tokens = saved == null
          ? {
              defaultClient: _validToken(legacyToken)
                  ? legacyToken
                  : generateSecureToken(),
            }
          : Map<String, String>.from(jsonDecode(saved) as Map);
      if (!tokens.containsKey(defaultClient) ||
          tokens.keys.any((name) => !_validName(name)) ||
          tokens.values.any((token) => !_validToken(token)) ||
          tokens.values.toSet().length != tokens.length) {
        throw const FormatException('MCP 凭据已损坏');
      }
      if (saved == null) await _storeTokens(tokens);
      if (_disposed) return;
      _saveConfig(requireSuccess: legacyToken.isNotEmpty);
      _clients
        ..clear()
        ..addAll(
          tokens.map((name, token) => MapEntry(name, _ClientAccess(token))),
        );
      _loadAcl();
      _selectedName = defaultClient;
      if (_config.enabled) {
        await start();
      } else {
        _safeNotify();
      }
    } catch (e) {
      _clients
        ..clear()
        ..[defaultClient] = _ClientAccess('');
      _selectedName = defaultClient;
      _config = _config.copyWith(enabled: false, token: '');
      await stop();
      _recordInternalError('无法访问系统安全存储，MCP 已停用');
    }
  }

  static String generateSecureToken() {
    final rng = Random.secure();
    final bytes = List<int>.generate(24, (_) => rng.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  Future<bool> start() async {
    if (_disposed || _tokens.isEmpty || _saving) return false;
    final generation = ++_lifecycle;
    _invalidate(dropShares: true);
    _status = McpServerStatus.starting;
    _lastError = null;
    _safeNotify();
    try {
      final port = await _httpServer.start(_config.port);
      if (_disposed || generation != _lifecycle) {
        await _httpServer.stop();
        return false;
      }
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
    ++_lifecycle;
    _status = McpServerStatus.stopped;
    _invalidate(dropShares: true);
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
    _invalidate();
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

  static const _tokenKey = 'nexus.mcp.clients.v1';
  static bool _validToken(String value) =>
      RegExp(r'^[0-9a-f]{48}$').hasMatch(value);
  static bool _validName(String value) =>
      value.isNotEmpty &&
      value.length <= 32 &&
      !RegExp(r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]').hasMatch(value);
  bool _saving = false;
  String? _revoking;
  bool get editingClients => _saving;
  Future<void> _storeTokens(Map<String, String> tokens) async {
    final encoded = jsonEncode(tokens);
    await DeviceSecrets.storage.write(key: _tokenKey, value: encoded);
    if (await DeviceSecrets.storage.read(key: _tokenKey) != encoded) {
      throw StateError('令牌保存失败');
    }
  }

  Future<bool> addClient(String name) {
    name = name.trim();
    if (!_validName(name) ||
        _clients.containsKey(name) ||
        _clients.length >= 16 ||
        _tokens.isEmpty) {
      return Future.value(false);
    }
    return _changeClient(name, generateSecureToken());
  }

  Future<bool> regenerateToken() =>
      _changeClient(_selectedName, generateSecureToken());

  Future<bool> removeClient() {
    if (_selectedName == defaultClient) return Future.value(false);
    return _changeClient(_selectedName, null);
  }

  Future<bool> _changeClient(String name, String? next) async {
    if (_saving ||
        _disposed ||
        gateway.isAppLocked ||
        (_dataDir.isNotEmpty && _tokens.isEmpty)) {
      return false;
    }
    _saving = true;
    if (_clients.containsKey(name)) {
      _revoking = name;
      if (next == null) {
        _clients[name]!.reset();
      } else {
        _clients[name]!.resetTemporary();
      }
      _grants.removeWhere(
        (key, _) => _httpServer.sessionOwner(key.client) == name,
      );
      _httpServer.revokeClient(name);
      for (final request in pendingApprovals.where(
        (r) => r.clientName == name,
      )) {
        resolveApproval(request.id, McpApprovalDecision.cancelled);
      }
    }
    _safeNotify();
    try {
      final tokens = _tokens;
      if (next != null) tokens[name] = next;
      if (_dataDir.isNotEmpty) await _storeTokens(tokens);
      if (_disposed) return false;
      if (next == null) {
        _clients.remove(name);
        _selectedName = defaultClient;
        _saveAcl();
      } else {
        final previous = _clients[name];
        final created = _ClientAccess(next);
        if (previous != null) {
          created.hostGrants.addAll(previous.hostGrants);
          created.local = previous.local;
          created.hosts = previous.hosts;
        }
        _clients[name] = created;
        _selectedName = name;
        _saveAcl();
      }
      return true;
    } catch (_) {
      await setEnabled(false);
      _clients
        ..clear()
        ..[defaultClient] = _ClientAccess('');
      _selectedName = defaultClient;
      _lastError = '令牌保存失败，MCP 已关闭。请检查安全存储后重试撤销。';
      return false;
    } finally {
      _revoking = null;
      _saving = false;
      _safeNotify();
    }
  }

  void resolveApproval(String requestId, McpApprovalDecision decision) {
    final idx = _pendingApprovals.indexWhere((r) => r.id == requestId);
    if (idx < 0) return;
    final req = _pendingApprovals.removeAt(idx);
    if (!req.completer.isCompleted) {
      if (!req.expiresAt.isAfter(DateTime.now())) {
        decision = McpApprovalDecision.timedOut;
      }
      req.completer.complete(decision);
    }
    unawaited(_approvalNotifier.syncPendingCount(_pendingApprovals.length));
    _safeNotify();
  }

  void revokeClientTrust() {
    _grants.removeWhere(
      (key, _) => _httpServer.sessionOwner(key.client) == _selectedName,
    );
    if (_grants.isEmpty) _expiryTimer?.cancel();
    _safeNotify();
  }

  void revokeSessionTrust(String sessionId) {
    _invalidate(sid: sessionId);
    _safeNotify();
  }

  void emergencyRevokeAll({bool stopServer = false}) {
    _invalidate(dropShares: true, dropPersistent: !stopServer);
    if (!stopServer) _saveAcl();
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
          'headers': {'Authorization': 'Bearer ${config.token}'},
        },
      },
    });
  }

  /// Generates the one-line CLI command for Claude Code.
  String buildClaudeCodeCliCommand() {
    return 'claude mcp add --transport http nexus-ssh $endpointUrl '
        '--header "Authorization: Bearer ${config.token}"';
  }

  /// Generates the project/user `.mcp.json` snippet for Claude Code.
  String buildClaudeCodeJsonConfig() {
    return const JsonEncoder.withIndent('  ').convert({
      'mcpServers': {
        'nexus-ssh': {
          'type': 'http',
          'url': endpointUrl,
          'headers': {'Authorization': 'Bearer ${config.token}'},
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
    return _executeToolSafely(toolName, args, null);
  }

  Future<McpToolResult> _executeToolSafely(
    String toolName,
    Map<String, dynamic> args,
    McpClient? client,
  ) async {
    final sw = Stopwatch()..start();
    final sessionIdArg = _optString(args, 'session_id')?.trim();
    final source = client ?? (name: _selectedName, sessionId: null);
    final access = _clients[source.name];
    if (access == null) return const McpToolResult.error('客户端授权已失效');
    final call = _McpCall(_epoch, source, access, sessionIdArg);
    final initialSessionTitle = sessionIdArg != null
        ? gateway.findSession(sessionIdArg)?.title
        : null;
    var summary = toolName;
    var detail = _fallbackAuditDetail(args);
    try {
      // Prune trust entries for sessions that have already been closed.
      onWorkspaceChanged();

      if (gateway.isAppLocked) {
        const msg = _lockedError;
        _appendAudit(
          call: call,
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

      _requireAccess(call);
      final (result, auditSummary, auditDetail) = await _dispatchTool(
        call,
        toolName,
        args,
      );
      if (!result.isError) _requireAccess(call);
      summary = auditSummary;
      detail = auditDetail;
      final resolvedSessionTitle =
          initialSessionTitle ??
          (sessionIdArg != null
              ? gateway.findSession(sessionIdArg)?.title
              : null);
      _appendAudit(
        call: call,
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
        call: call,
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

  String _sharedPath(_McpCall call, String raw) {
    final session = call.sid != null ? gateway.findSession(call.sid!) : null;
    final root = _resolvedSftpRoot(call.access, session);
    if (root == null) throw StateError('请先在 MCP 设置中授权 SFTP 目录');
    final path = raw.isEmpty ? root : raw;
    if (!validPath(path) ||
        !(root == '/' || path == root || path.startsWith('$root/'))) {
      throw StateError('路径必须是共享目录内的绝对路径，不能包含相对路径或链接');
    }
    return path;
  }

  // Never show a partial diff, or silently overwrite a file changed during approval.
  Future<String?> _originalText(
    _McpCall call,
    String path,
    bool createParents,
  ) async {
    final sid = call.sid!;
    final root = _resolvedSftpRoot(call.access, gateway.findSession(sid));
    if (root == null) throw StateError('请先在 MCP 设置中授权 SFTP 目录');
    var parent = root;
    if (path == parent) throw StateError('不能覆盖共享目录');
    final parts = path
        .substring(parent == '/' ? 1 : parent.length + 1)
        .split('/');
    for (var i = 0; i < parts.length; i++) {
      final listing = await gateway.sftpListDir(sid, path: parent);
      _requireAccess(call);
      if (listing.currentPath != parent) throw StateError('实际目录与申请路径不符');
      final entry = listing.entries
          .where((e) => e.name == parts[i])
          .firstOrNull;
      if (entry == null) {
        if (!createParents && i != parts.length - 1) throw StateError('父目录不存在');
        return null;
      }
      if (i == parts.length - 1) {
        if (entry.kind != 'file') throw StateError('仅允许覆盖普通文件');
      } else {
        if (!entry.isDir) throw StateError('不允许沿链接写入');
        parent = parent == '/' ? '/${parts[i]}' : '$parent/${parts[i]}';
      }
    }
    final file = await gateway.sftpReadFile(sid, path, maxBytes: 256 * 1024);
    _requireAccess(call);
    if (file.path != path ||
        file.truncated ||
        file.isBinary ||
        file.content.contains('\uFFFD')) {
      throw StateError('无法安全预览原文件，请使用 SFTP 手动确认');
    }
    return file.content;
  }

  static String _fileChanges(String? previous, String next) {
    if (previous == null) return '新建文件\n$next';
    final a = previous.split('\n'), b = next.split('\n');
    var first = 0, end = 0;
    final count = min(a.length, b.length);
    while (first < count && a[first] == b[first]) {
      first++;
    }
    while (first + end < count &&
        a[a.length - 1 - end] == b[b.length - 1 - end]) {
      end++;
    }
    if (first == a.length && first == b.length) return '文件内容未变化';
    return [
      '从第 ${first + 1} 行开始，减号为删除，加号为写入',
      for (final line in a.sublist(first, a.length - end)) '- $line',
      for (final line in b.sublist(first, b.length - end)) '+ $line',
    ].join('\n');
  }

  Future<(McpToolResult, String, String)> _dispatchTool(
    _McpCall call,
    String toolName,
    Map<String, dynamic> args,
  ) async {
    switch (toolName) {
      case 'list_sessions':
        final list = _visibleSessions(call)
            .map(
              (s) => {
                ...s.toJson(trustedForAutoApprove: _trusted(call.client, s.id)),
                'shared_sftp_root': ?call.access.shares[s.id]?.root,
              },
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
        if (!_writing.add(sid)) throw StateError('此终端已有待处理输入');
        try {
          final text = _optString(args, 'text') ?? '';
          final controlKey = _optString(args, 'control_key');
          final pressEnter = args['press_enter'] is bool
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
          final revision = gateway.findSession(sid)!.inputRevision;
          final inputState = gateway.inspectTerminalInput(sid);
          final hasInputConflict = inputState.hasPendingInput;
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
            call: call,
            toolName: toolName,
            sessionId: sid,
            title: hasInputConflict ? '终端有未提交输入，等待确认' : '允许向终端写入输入？',
            summary: desc,
            detail: fullWriteDetail,
            risk: risk,
            requireConfirmation: hasInputConflict,
            pendingUserInput: hasInputConflict ? inputState.pendingInput : null,
            canClearInput:
                isCommandWrite && hasInputConflict && !inputState.isAltBuffer,
          );
          if (auth.denial != null) {
            return (
              McpToolResult.error(auth.denial!),
              '已拒绝终端写入: $desc',
              fullWriteDetail,
            );
          }

          _requireAccess(call);
          final latest = gateway.inspectTerminalInput(sid);
          if (gateway.findSession(sid)!.inputRevision != revision ||
              latest.pendingInput != inputState.pendingInput ||
              latest.isAltBuffer != inputState.isAltBuffer) {
            throw StateError('审批时终端输入已经改变，操作已取消');
          }
          var clearedExistingInput = false;
          if (hasInputConflict) {
            if (!auth.clearInput ||
                !isCommandWrite ||
                latest.clearLineSequence.isEmpty) {
              throw StateError('请先处理未提交的输入，再发起请求');
            }
            gateway.writeTerminal(sid, latest.clearLineSequence);
            final afterClear = gateway.findSession(sid)!.inputRevision;
            for (var i = 0; i < 15; i++) {
              await Future<void>.delayed(const Duration(milliseconds: 40));
              _requireAccess(call);
              final state = gateway.inspectTerminalInput(sid);
              if (gateway.findSession(sid)!.inputRevision != afterClear ||
                  state.isAltBuffer) {
                break;
              }
              if (!state.hasPendingInput && state.atPrompt) {
                clearedExistingInput = true;
                break;
              }
              if (state.pendingInput != latest.pendingInput) break;
            }
            if (!clearedExistingInput) throw StateError('无法确认输入行已清空，已取消写入');
          }
          gateway.writeTerminal(sid, payload);
          Map<String, dynamic>? snapshot;
          if (waitMs > 0) {
            await Future<void>.delayed(Duration(milliseconds: waitMs));
            _requireAccess(call);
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
        } finally {
          _writing.remove(sid);
        }
      case 'exec_command':
        final sid = _requireString(args, 'session_id');
        final command = _requireString(args, 'command');
        final timeoutSecs =
            (_optInt(args, 'timeout_secs') ?? _config.defaultExecTimeoutSec)
                .clamp(1, 300);

        final risk = McpRiskAnalyzer.assessCommand(command);
        final denial = await _authorizeWrite(
          call: call,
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

        _requireAccess(call);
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
        final allowedHosts = _visibleSessions(call)
            .map((s) => s.hostId)
            .toSet();
        final hosts = gateway
            .listHosts()
            .where(
              (h) =>
                  call.access.hosts ||
                  _hasValidHostGrant(call.access, h.id) ||
                  allowedHosts.contains(h.id),
            )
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
        final host = gateway
            .listHosts()
            .where((h) => h.id == hostId || h.name == hostId)
            .firstOrNull;
        final isWhitelisted =
            host != null && _hasValidHostGrant(call.access, host.id);
        if (!isWhitelisted && !call.access.hosts) {
          throw StateError('该主机未加入共享列表，且未开启临时连接申请权限');
        }
        final hostDesc = host != null
            ? '${host.name} (${host.username}@${host.host}:${host.port})'
            : hostId;
        if (!isWhitelisted) {
          final denial = await _authorizeWrite(
            call: call,
            toolName: toolName,
            sessionId: null,
            title: '允许临时连接未授权主机？',
            summary: '临时建立 SSH 连接: $hostDesc（仅本次会话有效，不加入白名单）',
            detail: hostDesc,
            risk: McpRiskAssessment.safe,
          );
          if (denial != null) {
            return (
              McpToolResult.error(denial),
              '已拒绝临时连接主机: $hostDesc',
              '目标主机: $hostDesc',
            );
          }
          _requireAccess(call);
        }
        if (host == null ||
            !gateway.listHosts().any(
              (h) =>
                  h.id == host.id &&
                  h.host == host.host &&
                  h.port == host.port &&
                  h.username == host.username,
            )) {
          throw StateError('目标主机已变更，取消连接');
        }
        final session = await gateway.connectHost(
          host.id,
          waitTimeoutSecs: waitTimeout,
        );
        if (!isWhitelisted && session.phase == 'connected') {
          call.access.shares[session.id] = (
            revision: session.connectionRevision,
            root: null,
          );
          _safeNotify();
        }
        return (
          McpToolResult.ok(
            session.toJson(
              trustedForAutoApprove: _trusted(call.client, session.id),
            ),
          ),
          '连接主机 $hostDesc -> ${session.phase}',
          '目标主机: $hostDesc\n会话 ID: ${session.id}\n连接阶段: ${session.phase}',
        );

      case 'list_local_shells':
        if (!call.access.local) throw StateError('本地终端访问已禁用');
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
        if (!call.access.local) throw StateError('请先在 MCP 设置中开启「允许访问本地终端」');
        final shellId = _optString(args, 'shell_id');
        final cwd = _optString(args, 'cwd') ?? '';
        final label = (shellId != null && shellId.isNotEmpty)
            ? shellId
            : '默认本地终端';
        final localDetail = 'Shell: $label\n目录: ${cwd.isEmpty ? "默认" : cwd}';
        _requireAccess(call);
        final session = await gateway.openLocalTerminal(
          shellId: shellId,
          cwd: cwd,
        );
        return (
          McpToolResult.ok(
            session.toJson(
              trustedForAutoApprove: _trusted(call.client, session.id),
            ),
          ),
          '打开本地终端: ${session.title}',
          '$localDetail\n会话 ID: ${session.id}',
        );

      case 'sftp_list_dir':
        final sid = _requireString(args, 'session_id');
        final path = _sharedPath(call, _optString(args, 'path') ?? '');
        final listing = await gateway.sftpListDir(sid, path: path);
        if (listing.currentPath != path) throw StateError('实际目录与申请路径不符');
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
        final path = _sharedPath(call, _requireString(args, 'path'));
        final maxBytes = (_optInt(args, 'max_bytes') ?? _config.maxOutputBytes)
            .clamp(1024, 2 * 1024 * 1024);
        final file = await gateway.sftpReadFile(sid, path, maxBytes: maxBytes);
        if (file.path != path) throw StateError('实际文件与申请路径不符');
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
        final path = _sharedPath(call, _requireString(args, 'path'));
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
        if (byteCount > 256 * 1024) throw StateError('MCP 文件写入超过 256 KiB 审批上限');
        if (_config.policy == McpAccessPolicy.readOnly) {
          throw StateError('仅只读模式已禁止写入');
        }
        final previous = await _originalText(call, path, createParents);
        _requireAccess(call);
        final auditWriteDetail = 'SFTP 写入 $byteCount 字节';
        final denial = await _authorizeWrite(
          call: call,
          toolName: toolName,
          sessionId: sid,
          title: '允许通过 SFTP 写入远程文件？',
          summary: '写入 $path ($byteCount 字节)',
          detail:
              '目标路径: $path\n大小: $byteCount 字节\n创建父目录: $createParents\n--- 变更预览 ---\n${_fileChanges(previous, content)}',
          risk: risk,
        );
        if (denial != null) {
          return (
            McpToolResult.error(denial),
            '已拒绝 SFTP 写入: $path',
            auditWriteDetail,
          );
        }
        _requireAccess(call);
        if (await _originalText(call, path, createParents) != previous) {
          throw StateError('审批期间远端文件已改变，已取消写入');
        }
        _requireAccess(call);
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

  void _requireAccess(_McpCall call) {
    if (gateway.isAppLocked) throw StateError(_lockedError);
    if (_disposed ||
        call.source.name == _revoking ||
        _clients[call.source.name] != call.access ||
        call.epoch != _epoch ||
        (call.client != null && !_httpServer.hasClient(call.client!)) ||
        (_dataDir.isNotEmpty && !isRunning)) {
      throw StateError('MCP 授权已失效，请重新申请');
    }
    if (call.sid case final sid?) {
      final session = gateway.findSession(sid);
      if (!_canAccessSession(call.access, session) || session!.sensitive) {
        throw StateError('此连接未共享或正在验证身份');
      }
    }
  }

  void rejectPendingApprovals() {
    if (_pendingApprovals.isEmpty) return;
    _rejectAllPendingApprovals();
    _safeNotify();
  }

  /// Enforces [McpAccessPolicy] and [McpRiskAnalyzer].
  /// Returns `null` when allowed, or a user-facing denial reason string.
  Future<String?> _authorizeWrite({
    required _McpCall call,
    required String toolName,
    required String? sessionId,
    required String title,
    required String summary,
    required String detail,
    required McpRiskAssessment risk,
  }) async {
    final res = await _authorizeWriteDetailed(
      call: call,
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
    required _McpCall call,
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

    final canTrustExec =
        toolName == 'exec_command' &&
        sessionId != null &&
        call.client != null &&
        !risk.isHighRisk &&
        _config.policy == McpAccessPolicy.sessionAutoApprove;
    final alreadyAutoApproved =
        canTrustExec && _trusted(call.client, sessionId);
    if (alreadyAutoApproved && !requireConfirmation) {
      call.authorization = '限时授权';
      return (denial: null, clearInput: false);
    }
    call.authorization = '逐次确认';
    final sessionInfo = sessionId != null
        ? gateway.findSession(sessionId)
        : null;
    final timeout = effectiveApprovalTimeout;
    final now = DateTime.now();
    _approvalSeq += 1;
    final req = McpApprovalRequest(
      id: 'mcp_req_${now.millisecondsSinceEpoch}_$_approvalSeq',
      clientName: call.source.name,
      toolName: toolName,
      title: title,
      summary: summary,
      detail:
          '${call.label} · ${sessionInfo?.addressLabel ?? toolName}\n$detail',
      canTrustExec: canTrustExec,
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
      _requireAccess(call);
      if (decision == McpApprovalDecision.allowSession && canTrustExec) {
        _grants[(client: call.client!, sid: sessionId)] = DateTime.now().add(
          const Duration(minutes: 5),
        );
        if (_expiryTimer?.isActive != true) {
          _expiryTimer = Timer.periodic(
            const Duration(seconds: 10),
            (_) => _expireGrants(),
          );
        }
        _safeNotify();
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
    if (text.isNotEmpty) text = jsonEncode(text);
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

  void _appendAudit({
    required _McpCall call,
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
        summary: '${call.label} · ${call.authorization}',
        detail: '工具 $toolName · 耗时 ${durationMs}ms · 已隐藏请求内容',
        ok: ok,
        durationMs: durationMs,
        errorMessage: ok ? null : '请求未完成',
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

  void _loadAcl() {
    final file = _aclFile;
    if (file == null || !file.existsSync()) return;
    try {
      final cipher = file.readAsStringSync().trim();
      if (cipher.isEmpty) return;
      final plain = _openBlob(cipher);
      final decoded = jsonDecode(plain);
      if (decoded is! Map<String, dynamic>) return;
      final rawClients = decoded['clients'];
      if (rawClients is! Map) return;
      for (final entry in rawClients.entries) {
        final name = entry.key;
        final value = entry.value;
        if (name is! String || value is! Map) continue;
        final access = _clients[name];
        if (access == null) continue;
        access.local = value['allow_local'] == true;
        access.hosts = value['allow_hosts'] == true;
        access.hostGrants.clear();
        final rawGrants = value['host_grants'];
        if (rawGrants is List) {
          for (final item in rawGrants) {
            if (item is! Map) continue;
            final grant = McpHostGrant.fromJson(
              Map<String, dynamic>.from(item),
            );
            if (grant.hostId.isEmpty ||
                !_sha256HexRe.hasMatch(grant.targetHash)) {
              continue;
            }
            final root = grant.sftpRoot;
            if (root != null && !validPath(root)) continue;
            access.hostGrants[grant.hostId] = grant;
          }
        }
      }
    } catch (_) {
      // Tampered or unreadable encrypted ACL safely falls back to empty scope.
      for (final access in _clients.values) {
        access.hostGrants.clear();
        access.local = false;
        access.hosts = false;
      }
    }
  }

  void _saveAcl() {
    final file = _aclFile;
    if (file == null) return;
    try {
      if (!file.parent.existsSync()) {
        file.parent.createSync(recursive: true);
      }
      final payload = {
        'version': 1,
        'clients': {
          for (final entry in _clients.entries)
            entry.key: {
              'allow_local': entry.value.local,
              'allow_hosts': entry.value.hosts,
              'host_grants': [
                for (final grant in entry.value.hostGrants.values)
                  grant.toJson(),
              ],
            },
        },
      };
      final sealed = _sealBlob(jsonEncode(payload));
      final temp = File('${file.path}.tmp');
      temp.writeAsStringSync(sealed, flush: true);
      temp.renameSync(file.path);
    } catch (_) {
      // Never crash host app on ACL persistence failure.
    }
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

  void _saveConfig({bool requireSuccess = false}) {
    final file = _configFile;
    if (file == null) return;
    try {
      if (!file.parent.existsSync()) {
        file.parent.createSync(recursive: true);
      }
      file.writeAsStringSync(jsonEncode(_config.toJson()));
    } catch (_) {
      if (requireSuccess) rethrow;
    }
  }

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _lifecycle++;
    _invalidate(dropShares: true);
    _expiryTimer?.cancel();
    _approvalNotifier.dispose();
    unawaited(_httpServer.stop());
    super.dispose();
  }
}
