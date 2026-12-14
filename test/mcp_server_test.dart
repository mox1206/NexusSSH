import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_ssh/src/mcp/mcp_approval_notifier.dart';
import 'package:nexus_ssh/src/mcp/mcp_gateway.dart';
import 'package:nexus_ssh/src/mcp/mcp_models.dart';
import 'package:nexus_ssh/src/mcp/mcp_overlay.dart';
import 'package:nexus_ssh/src/mcp/mcp_protocol.dart';
import 'package:nexus_ssh/src/mcp/mcp_service.dart';
import 'package:nexus_ssh/src/mcp/mcp_settings_panel.dart';
import 'package:nexus_ssh/src/models/ssh_models.dart';
import 'package:nexus_ssh/src/terminal/command_autocomplete.dart';
import 'package:nexus_ssh/src/ui/app_theme.dart';
import 'package:xterm3/xterm.dart';

class _FakeMcpApprovalNotifier implements McpApprovalNotifier {
  final List<
    ({
      McpApprovalRequest request,
      int pendingCount,
      McpNotificationConfig config,
      bool forceShowWhenFocused,
    })
  >
  notifications = [];
  final List<int> syncedPendingCounts = [];
  int disposeCount = 0;

  @override
  Future<void> notifyApprovalPending({
    required McpApprovalRequest request,
    required int pendingCount,
    required McpNotificationConfig config,
    bool forceShowWhenFocused = false,
  }) async {
    notifications.add((
      request: request,
      pendingCount: pendingCount,
      config: config,
      forceShowWhenFocused: forceShowWhenFocused,
    ));
  }

  @override
  Future<void> syncPendingCount(int pendingCount) async {
    syncedPendingCounts.add(pendingCount);
  }

  @override
  void dispose() {
    disposeCount += 1;
  }
}

class _FakeMcpGateway implements McpTerminalGateway {
  _FakeMcpGateway() {
    terminal.write('\x1b[32muser@demo:~\$\x1b[0m ls -la\r\n');
    terminal.write('app.conf\r\n');
    terminal.write('README.md\r\n');
  }

  final Terminal terminal = Terminal(maxLines: 500);
  bool locked = false;
  bool throwOnExec = false;
  final List<String> writtenPayloads = [];
  final List<String> executedCommands = [];
  final Map<String, String> remoteFiles = {
    '/app/config.yaml': 'port: 8080\nmode: prod\n',
  };

  final List<McpSessionSummary> sessions = [
    const McpSessionSummary(
      id: 'sess-ssh-1',
      title: 'Demo Node',
      isLocal: false,
      phase: 'connected',
      statusMessage: 'connected',
      addressLabel: 'demo@10.0.0.10:22',
      isActive: true,
      cols: 80,
      rows: 24,
      hostId: 'host-1',
    ),
    const McpSessionSummary(
      id: 'local-1',
      title: 'PowerShell',
      isLocal: true,
      phase: 'connected',
      statusMessage: 'connected',
      addressLabel: 'PowerShell',
      isActive: false,
      cols: 80,
      rows: 24,
    ),
  ];

  final List<McpHostSummary> hosts = [
    const McpHostSummary(
      id: 'host-1',
      name: 'Demo Node',
      host: '10.0.0.10',
      port: 22,
      username: 'demo',
      group: 'Lab',
      authMethod: 'password',
      usesProxyJump: false,
    ),
  ];

  @override
  bool get isAppLocked => locked;

  @override
  List<McpSessionSummary> listSessions() => List.unmodifiable(sessions);

  @override
  McpSessionSummary? findSession(String sessionId) {
    for (final s in sessions) {
      if (s.id == sessionId) return s;
    }
    return null;
  }

  @override
  McpTerminalSnapshot readTerminal(
    String sessionId, {
    String mode = 'tail',
    int maxLines = 120,
  }) {
    if (findSession(sessionId) == null) {
      throw StateError('未找到会话: $sessionId');
    }
    return extractTerminalSnapshot(
      sessionId,
      terminal,
      mode: mode,
      maxLines: maxLines,
    );
  }

  @override
  McpTerminalInputState inspectTerminalInput(String sessionId) {
    final session = findSession(sessionId);
    if (session == null) {
      throw StateError('未找到会话: $sessionId');
    }
    final kind = CommandAutocompleteEngine.detectShellKind(
      isLocal: session.isLocal,
      shellName: session.title,
    );
    return inspectTerminalPendingInput(terminal, shellKind: kind);
  }

  @override
  void writeTerminal(String sessionId, String rawData) {
    if (findSession(sessionId) == null) {
      throw StateError('未找到会话: $sessionId');
    }
    writtenPayloads.add(rawData);
    if (rawData == '\x05\x15') {
      terminal.write('\r\x1b[2Kuser@demo:~\$ ');
      return;
    }
    terminal.write(rawData.replaceAll('\r', '\r\n'));
  }

  @override
  Future<SshExecResult> execCommand(
    String sessionId,
    String command, {
    int timeoutSecs = 30,
    int maxOutputBytes = 262144,
  }) async {
    if (throwOnExec) {
      throw StateError('simulated rust transport crash');
    }
    executedCommands.add(command);
    return SshExecResult(stdout: 'ok:$command\n', stderr: '', exitCode: 0);
  }

  @override
  List<McpHostSummary> listHosts() => hosts;

  @override
  Future<McpSessionSummary> connectHost(
    String hostId, {
    int waitTimeoutSecs = 15,
  }) async {
    final created = McpSessionSummary(
      id: 'sess-new-${sessions.length + 1}',
      title: 'Connected $hostId',
      isLocal: false,
      phase: 'connected',
      statusMessage: 'connected',
      addressLabel: 'demo@10.0.0.10:22',
      isActive: true,
      cols: 80,
      rows: 24,
      hostId: hostId,
    );
    sessions.add(created);
    return created;
  }

  @override
  List<LocalShellOption> listLocalShells() => const [
    LocalShellOption(
      id: 'pwsh',
      name: 'PowerShell',
      program: 'powershell.exe',
      isDefault: true,
    ),
  ];

  @override
  Future<McpSessionSummary> openLocalTerminal({
    String? shellId,
    String cwd = '',
    int waitTimeoutSecs = 8,
  }) async {
    final created = McpSessionSummary(
      id: 'local-new-${sessions.length + 1}',
      title: shellId ?? 'PowerShell',
      isLocal: true,
      phase: 'connected',
      statusMessage: 'connected',
      addressLabel: shellId ?? 'PowerShell',
      isActive: true,
      cols: 80,
      rows: 24,
    );
    sessions.add(created);
    return created;
  }

  @override
  Future<SftpDirListing> sftpListDir(
    String sessionId, {
    String path = '',
  }) async {
    return SftpDirListing(
      currentPath: path.isEmpty ? '/app' : path,
      entries: const [
        SftpEntry(
          name: 'config.yaml',
          path: '/app/config.yaml',
          kind: 'file',
          size: 22,
          permissionsOctal: 420,
          permissionsRwx: '-rw-r--r--',
          modifiedSec: 1700000000,
        ),
      ],
    );
  }

  @override
  Future<SftpTextFile> sftpReadFile(
    String sessionId,
    String remotePath, {
    int maxBytes = 262144,
  }) async {
    final content = remoteFiles[remotePath] ?? '';
    return SftpTextFile(
      path: remotePath,
      content: content,
      size: utf8.encode(content).length,
    );
  }

  @override
  Future<int> sftpWriteFile(
    String sessionId,
    String remotePath,
    String content, {
    bool createParents = false,
  }) async {
    remoteFiles[remotePath] = content;
    return utf8.encode(content).length;
  }
}

Future<({int status, Map<String, String> headers, String body})> _rawPost(
  int port,
  String path, {
  String? token,
  String? sessionId,
  String? hostHeader,
  String? originHeader,
  Object? body,
}) async {
  final client = HttpClient();
  try {
    final req = await client.post('127.0.0.1', port, path);
    if (hostHeader != null) {
      req.headers.set(HttpHeaders.hostHeader, hostHeader);
    }
    if (originHeader != null) {
      req.headers.set('origin', originHeader);
    }
    if (token != null) {
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    }
    if (sessionId != null) {
      req.headers.set('mcp-session-id', sessionId);
    }
    req.headers.contentType = ContentType.json;
    if (body != null) {
      req.write(body is String ? body : jsonEncode(body));
    }
    final res = await req.close();
    final text = await utf8.decoder.bind(res).join();
    final headers = <String, String>{};
    res.headers.forEach((name, values) {
      headers[name.toLowerCase()] = values.join(', ');
    });
    return (status: res.statusCode, headers: headers, body: text);
  } finally {
    client.close(force: true);
  }
}

Future<int> _pickFreeLoopbackPort() async {
  final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = s.port;
  await s.close();
  return port;
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));
  group('McpService & Streamable HTTP integration', () {
    late Directory tempDir;
    late _FakeMcpGateway gateway;
    late _FakeMcpApprovalNotifier notifier;
    late McpService service;
    late int port;
    HttpOverrides? previousHttpOverrides;

    setUp(() async {
      previousHttpOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      tempDir = await Directory.systemTemp.createTemp('nexus_mcp_test_');
      gateway = _FakeMcpGateway();
      notifier = _FakeMcpApprovalNotifier();
      service = McpService(
        gateway: gateway,
        approvalNotifier: notifier,
        approvalTimeout: const Duration(seconds: 5),
        serverVersion: '1.0.7',
      );
      port = await _pickFreeLoopbackPort();
      await service.initialize(tempDir.path);
      await service.updatePort(port);
      await service.setEnabled(true);
      service.shareSession('sess-ssh-1', true);
    });

    tearDown(() async {
      service.dispose();
      HttpOverrides.global = previousHttpOverrides;
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('independent credentials isolate visibility, HTTP sessions and revocation', () async {
      const sid = 'sess-ssh-1';
      final first = service.config.token;
      const initialize = {'jsonrpc': '2.0', 'id': 1, 'method': 'initialize'};
      final session = (await _rawPost(
        port,
        '/mcp',
        token: first,
        body: initialize,
      )).headers['mcp-session-id']!;
      service.setDiscovery(hosts: true, local: true);
      service.shareSession(sid, true, sftpRoot: '/app');
      expect(await service.addClient('Editor'), isTrue);
      expect(await service.addClient('Editor'), isFalse);
      final second = service.config.token;
      expect(second, isNot(first));
      expect(service.allowHostList, isFalse);
      expect(service.allowLocal, isFalse);
      expect(service.isShared(sid), isFalse);
      expect(service.buildClaudeCodeJsonConfig(), contains(second));

      const list = {
        'jsonrpc': '2.0',
        'id': 2,
        'method': 'tools/call',
        'params': {'name': 'list_sessions', 'arguments': {}},
      };
      Future<int> visibleCount(String token) async {
        final response = await _rawPost(port, '/mcp', token: token, body: list);
        final rpc = jsonDecode(response.body);
        return jsonDecode(rpc['result']['content'].first['text'])['count']
            as int;
      }

      // First client has sess-ssh-1 shared + allowLocal enabled (local-1), second has neither.
      expect(await visibleCount(first), 2);
      expect(await visibleCount(second), 0);
      expect(
        (await _rawPost(
          port,
          '/mcp',
          token: second,
          sessionId: session,
          body: list,
        )).status,
        HttpStatus.notFound,
      );
      service.shareSession(sid, true);
      expect(service.sharedRoot(sid), isNull);
      const read = {
        'jsonrpc': '2.0',
        'id': 3,
        'method': 'tools/call',
        'params': {
          'name': 'sftp_read_file',
          'arguments': {'session_id': sid, 'path': '/app/config.yaml'},
        },
      };
      final denied = await _rawPost(port, '/mcp', token: second, body: read);
      expect(jsonDecode(denied.body)['result']['isError'], isTrue);
      final allowed = await _rawPost(port, '/mcp', token: first, body: read);
      expect(jsonDecode(allowed.body)['result']['isError'], isFalse);
      final pending = service.callToolForTesting('exec_command', {
        'session_id': sid,
        'command': 'pwd',
      });
      expect(service.nextApproval!.clientName, 'Editor');
      expect(await service.removeClient(), isTrue);
      expect((await pending).isError, isTrue);
      expect(
        (await _rawPost(port, '/mcp', token: second, body: list)).status,
        HttpStatus.unauthorized,
      );
      expect(
        (await _rawPost(
          port,
          '/mcp',
          token: first,
          sessionId: session,
          body: list,
        )).status,
        HttpStatus.ok,
      );
      expect(service.sharedRoot(sid), '/app');
      expect(service.allowHostList, isTrue);
      expect(service.config.token, first);
      expect(gateway.executedCommands, isEmpty);
    });

    test('old token migrates to secure storage and revoked credentials stay revoked', () async {
      await service.setEnabled(false);
      FlutterSecureStorage.setMockInitialValues({});
      final legacy = McpService.generateSecureToken();
      final file = File('${tempDir.path}/mcp_config_v1.json');
      await file.writeAsString(jsonEncode({'token': legacy}));
      final migrated = McpService(gateway: gateway);
      addTearDown(migrated.dispose);
      await migrated.initialize(tempDir.path);
      expect(migrated.config.token, legacy);
      expect(await migrated.addClient('Editor'), isTrue);
      final second = migrated.config.token;
      expect(await migrated.regenerateToken(), isTrue);
      final renewed = migrated.config.token;
      expect(renewed, isNot(second));
      final reloaded = McpService(gateway: gateway);
      addTearDown(reloaded.dispose);
      await reloaded.initialize(tempDir.path);
      expect(reloaded.config.token, legacy);
      reloaded.selectClient('Editor');
      expect(reloaded.config.token, renewed);
      expect(reloaded.isShared('sess-ssh-1'), isFalse);
      final plain = await file.readAsString();
      for (final value in [legacy, second, renewed]) {
        expect(plain.contains(value), isFalse);
      }
    });

    test('enforces auth, DNS rebinding guard, and Streamable HTTP lifecycle', () async {
      expect(service.isRunning, isTrue);
      final token = service.config.token;
      expect(token.length, greaterThanOrEqualTo(32));

      // Missing auth -> 401
      final unauth = await _rawPost(
        port,
        '/mcp',
        body: {'jsonrpc': '2.0', 'id': 1, 'method': 'ping'},
      );
      expect(unauth.status, HttpStatus.unauthorized);

      // DNS rebinding Host -> 403
      final badHost = await _rawPost(
        port,
        '/mcp',
        token: token,
        hostHeader: 'evil.example.com:$port',
        body: {'jsonrpc': '2.0', 'id': 1, 'method': 'ping'},
      );
      expect(badHost.status, HttpStatus.forbidden);

      // Cross-origin Origin -> 403
      final badOrigin = await _rawPost(
        port,
        '/mcp',
        token: token,
        originHeader: 'https://evil.example.com',
        body: {'jsonrpc': '2.0', 'id': 1, 'method': 'ping'},
      );
      expect(badOrigin.status, HttpStatus.forbidden);

      // GET /mcp -> 405 Method Not Allowed per MCP 2025-03-26 spec
      final client = HttpClient();
      try {
        final getReq = await client.get('127.0.0.1', port, '/mcp');
        getReq.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
        final getRes = await getReq.close();
        expect(getRes.statusCode, HttpStatus.methodNotAllowed);
        await getRes.drain<void>();
      } finally {
        client.close(force: true);
      }

      // initialize -> 200 + Mcp-Session-Id
      final initRes = await _rawPost(
        port,
        '/mcp',
        token: token,
        body: {
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'initialize',
          'params': {
            'protocolVersion': '2025-03-26',
            'clientInfo': {'name': 'test-client', 'version': '1.0'},
          },
        },
      );
      expect(initRes.status, HttpStatus.ok);
      final mcpSid = initRes.headers['mcp-session-id'];
      expect(mcpSid, isNotNull);
      expect(mcpSid, isNotEmpty);
      final initJson = jsonDecode(initRes.body) as Map<String, dynamic>;
      expect(
        (initJson['result'] as Map)['protocolVersion'],
        McpProtocolHandler.latestProtocolVersion,
      );

      // notifications/initialized -> 202 Accepted
      final notifRes = await _rawPost(
        port,
        '/mcp',
        token: token,
        sessionId: mcpSid,
        body: {'jsonrpc': '2.0', 'method': 'notifications/initialized'},
      );
      expect(notifRes.status, HttpStatus.accepted);

      // Unknown session ID -> 404 (tells Claude Code / Antigravity to re-init)
      final badSid = await _rawPost(
        port,
        '/mcp',
        token: token,
        sessionId: 'expired-session-id',
        body: {'jsonrpc': '2.0', 'id': 2, 'method': 'tools/list'},
      );
      expect(badSid.status, HttpStatus.notFound);

      // tools/list -> 11 tools
      final toolsRes = await _rawPost(
        port,
        '/mcp',
        token: token,
        sessionId: mcpSid,
        body: {'jsonrpc': '2.0', 'id': 3, 'method': 'tools/list'},
      );
      expect(toolsRes.status, HttpStatus.ok);
      final toolsJson = jsonDecode(toolsRes.body) as Map<String, dynamic>;
      final tools = (toolsJson['result'] as Map)['tools'] as List;
      expect(tools.length, 11);
    });

    test('shared terminal and SFTP roots are opt-in, separate, and revoked on lock', () async {
      const sid = 'sess-ssh-1';
      Future<McpToolResult> read(String path) => service.callToolForTesting(
        'sftp_read_file',
        {'session_id': sid, 'path': path},
      );
      service.setPolicy(McpAccessPolicy.readOnly);
      service.shareSession(sid, false);
      final list = await service.callToolForTesting('list_sessions', {});
      expect((list.data as Map)['sessions'], isEmpty);
      expect(
        (await service.callToolForTesting('read_terminal', {
          'session_id': sid,
        })).isError,
        isTrue,
      );
      service.shareSession(sid, true);
      expect((await read('/app/config.yaml')).isError, isTrue);
      service.shareSession(sid, true, sftpRoot: '/app');
      final shared = await service.callToolForTesting('list_sessions', {});
      expect(
        ((shared.data as Map)['sessions'] as List).single['shared_sftp_root'],
        '/app',
      );
      expect((await read('/app/config.yaml')).isError, isFalse);
      expect((await read('/app2/config.yaml')).isError, isTrue);
      expect((await read('/app/../config.yaml')).isError, isTrue);
      gateway.locked = true;
      service.onWorkspaceChanged();
      gateway.locked = false;
      expect(service.isShared(sid), isFalse);
    });

    test('rotation cancels pending requests and emergency revoke cannot auto-run anything', () async {
      const sid = 'sess-ssh-1';
      const args = {'session_id': sid, 'command': 'pwd'};
      service.setPolicy(McpAccessPolicy.sessionAutoApprove);
      final pending = service.callToolForTesting('exec_command', args);
      final request = service.nextApproval!;
      expect(request.canTrustExec, isFalse);
      final previous = service.config.token;
      await service.regenerateToken();
      expect(service.config.token, isNot(previous));
      expect((await pending).isError, isTrue);
      expect(service.nextApproval, isNull);
      service.resolveApproval(request.id, McpApprovalDecision.allowSession);
      service.shareSession(sid, true);
      service.emergencyRevokeAll();
      expect(
        (await service.callToolForTesting('exec_command', args)).isError,
        isTrue,
      );
      expect(gateway.executedCommands, isEmpty);
      expect(
        (await service.callToolForTesting('open_local_terminal', {})).isError,
        isTrue,
      );
    });

    test(
      'Enter and new user input during approval never submit a draft',
      () async {
        const sid = 'sess-ssh-1';
        gateway.terminal.write(r'user@demo:~$ ');
        final pending = service.callToolForTesting('write_terminal', {
          'session_id': sid,
          'text': 'pwd',
          'wait_ms': 0,
        });
        final request = service.nextApproval!;
        gateway.terminal.write('echo');
        service.resolveApproval(request.id, McpApprovalDecision.allowOnce);
        expect((await pending).isError, isTrue);
        final enter = service.callToolForTesting('write_terminal', {
          'session_id': sid,
          'control_key': 'enter',
          'wait_ms': 0,
        });
        expect(service.nextApproval!.hasPendingUserInput, isTrue);
        service.resolveApproval(
          service.nextApproval!.id,
          McpApprovalDecision.allowOnce,
        );
        expect((await enter).isError, isTrue);
        expect(gateway.writtenPayloads, isEmpty);
      },
    );

    test('SFTP approval previews changes and rejects a stale file', () async {
      const sid = 'sess-ssh-1', path = '/app/config.yaml';
      service.shareSession(sid, true, sftpRoot: '/app');
      final write = service.callToolForTesting('sftp_write_file', {
        'session_id': sid,
        'path': path,
        'content': 'port: 1234\nmode: prod\n',
      });
      await Future<void>.delayed(Duration.zero);
      final request = service.nextApproval!;
      expect(request.detail, contains('- port: 8080'));
      expect(request.detail, contains('+ port: 1234'));
      gateway.remoteFiles[path] = 'other change';
      service.resolveApproval(request.id, McpApprovalDecision.allowOnce);
      expect((await write).isError, isTrue);
      expect(gateway.remoteFiles[path], 'other change');
    });

    test('read-only tools work cleanly and redact host credentials', () async {
      final token = service.config.token;
      service.setPolicy(McpAccessPolicy.readOnly);

      final readRes = await _rawPost(
        port,
        '/mcp',
        token: token,
        body: {
          'jsonrpc': '2.0',
          'id': 10,
          'method': 'tools/call',
          'params': {
            'name': 'read_terminal',
            'arguments': {'session_id': 'sess-ssh-1', 'mode': 'tail'},
          },
        },
      );
      expect(readRes.status, HttpStatus.ok);
      final readPayload = jsonDecode(readRes.body) as Map<String, dynamic>;
      final contentText =
          (((readPayload['result'] as Map)['content'] as List).first
                  as Map)['text']
              as String;
      expect(contentText, contains('app.conf'));
      expect(contentText, contains('README.md'));
      expect(contentText, isNot(contains('\x1b[')));

      // list_hosts never contains passwords or private keys
      final hostsRes = await _rawPost(
        port,
        '/mcp',
        token: token,
        body: {
          'jsonrpc': '2.0',
          'id': 11,
          'method': 'tools/call',
          'params': {'name': 'list_hosts', 'arguments': <String, dynamic>{}},
        },
      );
      expect(hostsRes.body, contains('Demo Node'));
      expect(hostsRes.body, isNot(contains('password_value')));
      expect(hostsRes.body, isNot(contains('private_key')));

      // Write tool blocked in readOnly mode
      final execRes = await _rawPost(
        port,
        '/mcp',
        token: token,
        body: {
          'jsonrpc': '2.0',
          'id': 12,
          'method': 'tools/call',
          'params': {
            'name': 'exec_command',
            'arguments': {'session_id': 'sess-ssh-1', 'command': 'uptime'},
          },
        },
      );
      final execJson = jsonDecode(execRes.body) as Map<String, dynamic>;
      expect((execJson['result'] as Map)['isError'], isTrue);
      expect(gateway.executedCommands, isEmpty);
    });

    test(
      'approval queue, session trust, and high-risk interception work',
      () async {
        final token = service.config.token;
        service.setPolicy(McpAccessPolicy.sessionAutoApprove);
        service.shareSession('sess-ssh-1', true, sftpRoot: '/app');
        Future<String> initializeClient() async {
          final response = await _rawPost(
            port,
            '/mcp',
            token: token,
            body: {
              'jsonrpc': '2.0',
              'id': 1,
              'method': 'initialize',
              'params': {},
            },
          );
          return response.headers['mcp-session-id']!;
        }

        final firstClient = await initializeClient();

        // 1. Trigger exec_command -> waits for approval
        final firstFuture = _rawPost(
          port,
          '/mcp',
          token: token,
          sessionId: firstClient,
          body: {
            'jsonrpc': '2.0',
            'id': 20,
            'method': 'tools/call',
            'params': {
              'name': 'exec_command',
              'arguments': {'session_id': 'sess-ssh-1', 'command': 'uname -a'},
            },
          },
        );

        // Wait for approval request to appear
        for (var i = 0; i < 30 && service.nextApproval == null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        final req1 = service.nextApproval;
        expect(req1, isNotNull);
        expect(req1!.isHighRisk, isFalse);

        // Approve for entire session
        service.resolveApproval(req1.id, McpApprovalDecision.allowSession);
        final firstRes = await firstFuture;
        final firstJson = jsonDecode(firstRes.body) as Map<String, dynamic>;
        expect((firstJson['result'] as Map)['isError'], isFalse);
        expect(gateway.executedCommands, contains('uname -a'));
        expect(service.trustedSessionIds, contains('sess-ssh-1'));

        // 2. Subsequent safe command auto-approves without prompting!
        final secondRes = await _rawPost(
          port,
          '/mcp',
          token: token,
          sessionId: firstClient,
          body: {
            'jsonrpc': '2.0',
            'id': 21,
            'method': 'tools/call',
            'params': {
              'name': 'exec_command',
              'arguments': {'session_id': 'sess-ssh-1', 'command': 'df -h'},
            },
          },
        );
        final secondJson = jsonDecode(secondRes.body) as Map<String, dynamic>;
        expect((secondJson['result'] as Map)['isError'], isFalse);
        final otherClient = await initializeClient();
        Future<void> expectSeparateApproval(
          String client,
          String name,
          Map<String, dynamic> arguments,
        ) async {
          final call = _rawPost(
            port,
            '/mcp',
            token: token,
            sessionId: client,
            body: {
              'jsonrpc': '2.0',
              'id': 24,
              'method': 'tools/call',
              'params': {'name': name, 'arguments': arguments},
            },
          );
          for (var i = 0; i < 40 && service.nextApproval == null; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          final req = service.nextApproval!;
          expect(req.toolName, name);
          service.resolveApproval(req.id, McpApprovalDecision.deny);
          await call;
        }

        await expectSeparateApproval(otherClient, 'exec_command', {
          'session_id': 'sess-ssh-1',
          'command': 'pwd',
        });
        await expectSeparateApproval(firstClient, 'sftp_write_file', {
          'session_id': 'sess-ssh-1',
          'path': '/app/note',
          'content': 'demo',
        });
        expect(gateway.remoteFiles.containsKey('/app/note'), isFalse);
        expect(gateway.executedCommands, contains('df -h'));

        // 3. High-risk command STILL prompts even on a trusted session!
        final riskyFuture = _rawPost(
          port,
          '/mcp',
          token: token,
          sessionId: firstClient,
          body: {
            'jsonrpc': '2.0',
            'id': 22,
            'method': 'tools/call',
            'params': {
              'name': 'exec_command',
              'arguments': {
                'session_id': 'sess-ssh-1',
                'command': 'rm -rf /tmp/demo',
              },
            },
          },
        );
        for (var i = 0; i < 30 && service.nextApproval == null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        final riskyReq = service.nextApproval;
        expect(riskyReq, isNotNull);
        expect(riskyReq!.isHighRisk, isTrue);

        // Reject high-risk command
        service.resolveApproval(riskyReq.id, McpApprovalDecision.deny);
        final riskyRes = await riskyFuture;
        final riskyJson = jsonDecode(riskyRes.body) as Map<String, dynamic>;
        expect((riskyJson['result'] as Map)['isError'], isTrue);
        final riskyText =
            ((riskyJson['result'] as Map)['content'] as List).first['text']
                as String;
        expect(riskyText, contains('用户已拒绝'));
        expect(riskyText, isNot(contains('超时')));
        expect(gateway.executedCommands, isNot(contains('rm -rf /tmp/demo')));
      },
    );

    test(
      'rejects all tool calls when app is locked & isolates crashes',
      () async {
        final token = service.config.token;
        service.setPolicy(McpAccessPolicy.sessionAutoApprove);

        // App locked -> rejected
        gateway.locked = true;
        final lockedRes = await _rawPost(
          port,
          '/mcp',
          token: token,
          body: {
            'jsonrpc': '2.0',
            'id': 30,
            'method': 'tools/call',
            'params': {
              'name': 'list_sessions',
              'arguments': <String, dynamic>{},
            },
          },
        );
        final lockedJson = jsonDecode(lockedRes.body) as Map<String, dynamic>;
        expect((lockedJson['result'] as Map)['isError'], isTrue);
        gateway.locked = false;
        service.shareSession('sess-ssh-1', true);

        // Crashing gateway call is isolated; subsequent requests still succeed
        gateway.throwOnExec = true;
        final crashFuture = _rawPost(
          port,
          '/mcp',
          token: token,
          body: {
            'jsonrpc': '2.0',
            'id': 31,
            'method': 'tools/call',
            'params': {
              'name': 'exec_command',
              'arguments': {'session_id': 'sess-ssh-1', 'command': 'boom'},
            },
          },
        );
        for (var i = 0; i < 40 && service.nextApproval == null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        service.resolveApproval(
          service.nextApproval!.id,
          McpApprovalDecision.allowOnce,
        );
        final crashRes = await crashFuture;
        expect(crashRes.status, HttpStatus.ok);
        final crashJson = jsonDecode(crashRes.body) as Map<String, dynamic>;
        expect((crashJson['result'] as Map)['isError'], isTrue);
        expect(service.isRunning, isTrue);

        gateway.throwOnExec = false;
        final healthRes = await _rawPost(
          port,
          '/mcp',
          token: token,
          body: {'jsonrpc': '2.0', 'id': 32, 'method': 'ping'},
        );
        expect(healthRes.status, HttpStatus.ok);

        // Port bind conflict is cleanly contained without throwing
        final conflictService = McpService(gateway: gateway);
        await conflictService.initialize(
          '${tempDir.path}${Platform.pathSeparator}conflict',
        );
        final started = await conflictService.updatePort(port);
        expect(started, isTrue); // still disabled, hasn't bound yet
        await conflictService.setEnabled(true);
        expect(conflictService.status, McpServerStatus.error);
        expect(conflictService.lastError, isNotNull);
        conflictService.dispose();
      },
    );

    test('generates valid Antigravity and Claude Code client configs', () {
      final agy = jsonDecode(
        service.buildAntigravityConfigJson(),
      ) as Map<String, dynamic>;
      final agyEntry =
          (agy['mcpServers'] as Map)['nexus-ssh'] as Map<String, dynamic>;
      expect(agyEntry['url'], 'http://127.0.0.1:$port/mcp');
      expect(
        (agyEntry['headers'] as Map)['Authorization'],
        'Bearer ${service.config.token}',
      );

      final claudeCli = service.buildClaudeCodeCliCommand();
      expect(claudeCli, contains('claude mcp add --transport http nexus-ssh'));
      expect(claudeCli, contains('http://127.0.0.1:$port/mcp'));
      expect(claudeCli, contains(service.config.token));

      final claudeJson = jsonDecode(
        service.buildClaudeCodeJsonConfig(),
      ) as Map<String, dynamic>;
      final claudeEntry =
          (claudeJson['mcpServers'] as Map)['nexus-ssh']
              as Map<String, dynamic>;
      expect(claudeEntry['type'], 'http');
      expect(claudeEntry['url'], 'http://127.0.0.1:$port/mcp');
    });

    test('triggers gentle approval notifications by default, syncs cleanup, persists config, and removes sensitive audit detail', () async {
      final token = service.config.token;
      expect(service.config.notification.desktopNotification, isTrue);
      expect(service.config.notification.taskbarFlash, isTrue);
      expect(service.config.notification.sound, isTrue);
      expect(service.config.notification.autoFocusWindow, isFalse);
      expect(service.config.approvalTimeoutSec, 90);

      service.setPolicy(McpAccessPolicy.confirmWrites);
      const longCmd =
          'journalctl -u nginx.service --since "2026-01-01 00:00:00" --no-pager '
          '| grep -E "error|warn|upstream timed out" | tail -n 120 --verbose-end-marker';

      final execFuture = _rawPost(
        port,
        '/mcp',
        token: token,
        body: {
          'jsonrpc': '2.0',
          'id': 40,
          'method': 'tools/call',
          'params': {
            'name': 'exec_command',
            'arguments': {'session_id': 'sess-ssh-1', 'command': longCmd},
          },
        },
      );

      for (var i = 0; i < 30 && service.nextApproval == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      final req = service.nextApproval;
      expect(req, isNotNull);
      expect(notifier.notifications.length, 1);
      expect(notifier.notifications.single.pendingCount, 1);
      expect(notifier.notifications.single.config.autoFocusWindow, isFalse);
      expect(notifier.notifications.single.forceShowWhenFocused, isFalse);

      service.resolveApproval(req!.id, McpApprovalDecision.allowOnce);
      final execRes = await execFuture;
      expect(execRes.status, HttpStatus.ok);
      expect(notifier.syncedPendingCounts, contains(0));

      // No command body is retained in audit history.
      expect(service.auditLog, isNotEmpty);
      final latestAudit = service.auditLog.first;
      expect(latestAudit.toolName, 'exec_command');
      expect(latestAudit.sessionTitle, 'Demo Node');
      expect(latestAudit.detail, isNot(contains(longCmd)));
      expect(latestAudit.summary, isNot(contains('--verbose-end-marker')));

      // Test notification uses forceShowWhenFocused
      await service.testApprovalNotification();
      expect(notifier.notifications.last.forceShowWhenFocused, isTrue);

      // Notification & timeout settings persist across restarts
      service.updateNotificationConfig(
        const McpNotificationConfig(
          desktopNotification: true,
          taskbarFlash: false,
          sound: false,
          autoFocusWindow: true,
        ),
      );
      service.updateApprovalTimeoutSec(180);

      final reloaded = McpService(gateway: gateway);
      addTearDown(reloaded.dispose);
      // Do not start HTTP server on same port during reload check; just read config
      final savedFile = File(
        '${tempDir.path}${Platform.pathSeparator}mcp_config_v1.json',
      );
      final savedJson =
          jsonDecode(savedFile.readAsStringSync()) as Map<String, dynamic>;
      expect(savedJson.containsKey('token'), isFalse);
      final parsed = McpConfig.fromJson(savedJson);
      expect(parsed.approvalTimeoutSec, 180);
      expect(parsed.notification.desktopNotification, isTrue);
      expect(parsed.notification.taskbarFlash, isFalse);
      expect(parsed.notification.sound, isFalse);
      expect(parsed.notification.autoFocusWindow, isTrue);
    });
  });

  group('MCP UI widgets', () {
    testWidgets(
      'renders McpSettingsPanel notification controls, expandable audit log, and approval countdown',
      (tester) async {
        final gateway = _FakeMcpGateway();
        final notifier = _FakeMcpApprovalNotifier();
        final service = McpService(
          gateway: gateway,
          approvalNotifier: notifier,
          approvalTimeout: const Duration(seconds: 60),
        );
        addTearDown(service.dispose);

        const longCommand = 'find /app --unique-tail-sentinel';
        service.shareSession('sess-ssh-1', true);
        final call = service.callToolForTesting('exec_command', {
          'session_id': 'sess-ssh-1',
          'command': longCommand,
        });
        service.resolveApproval(
          service.nextApproval!.id,
          McpApprovalDecision.allowOnce,
        );
        await call;

        await tester.pumpWidget(
          MaterialApp(
            theme: NexusTheme.dark(),
            home: Scaffold(
              body: Stack(
                children: [
                  SingleChildScrollView(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: McpSettingsPanel(service: service),
                    ),
                  ),
                  Positioned.fill(
                    child: McpWorkspaceOverlay(
                      service: service,
                      isAppLocked: false,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );

        expect(find.text('本地 MCP 服务'), findsOneWidget);
        expect(find.text('客户端与共享'), findsOneWidget);
        expect(find.text('安全与提醒'), findsOneWidget);
        expect(find.text('审计日志'), findsOneWidget);

        // Expand inline client integration config on the default Clients tab
        await tester.ensureVisible(find.text('接入配置'));
        await tester.tap(find.text('接入配置'));
        await tester.pumpAndSettle();
        expect(find.text('Antigravity'), findsOneWidget);
        expect(find.text('Claude Code CLI'), findsOneWidget);

        // Switch to Security & Notifications tab and toggle auto-focus window
        await tester.ensureVisible(find.text('安全与提醒'));
        await tester.tap(find.text('安全与提醒'));
        await tester.pumpAndSettle();
        expect(find.text('审批提醒设置'), findsOneWidget);
        expect(find.text('温和提醒（默认）'), findsOneWidget);
        expect(find.text('强提醒（自动弹窗）'), findsOneWidget);
        expect(service.config.notification.autoFocusWindow, isFalse);

        await tester.ensureVisible(find.text('强提醒（自动弹窗）'));
        await tester.tap(find.text('强提醒（自动弹窗）'));
        await tester.pumpAndSettle();
        expect(service.config.notification.autoFocusWindow, isTrue);

        // Switch to Audit Log tab and expand a sanitized audit record.
        await tester.ensureVisible(find.text('审计日志'));
        await tester.tap(find.text('审计日志'));
        await tester.pumpAndSettle();
        expect(find.text('exec_command'), findsOneWidget);
        // Full command is not visible until expanded
        expect(find.text(longCommand), findsNothing);

        await tester.ensureVisible(find.text('exec_command'));
        await tester.tap(find.text('exec_command'));
        await tester.pumpAndSettle();
        expect(find.text(longCommand), findsNothing);
        expect(find.textContaining('已隐藏请求内容'), findsWidgets);
        expect(find.text('复制'), findsOneWidget);

        // Tap again to collapse
        await tester.tap(find.text('exec_command'));
        await tester.pumpAndSettle();
        expect(find.text(longCommand), findsNothing);
      },
    );

    test('inspectTerminalPendingInput detects uncommitted user input across shells and ignores idle/alt-screen', () {
      final posixIdle = Terminal(maxLines: 100);
      posixIdle.write('user@ubuntu:~\$ ');
      final idleState = inspectTerminalPendingInput(
        posixIdle,
        shellKind: AutocompleteShellKind.linuxPosix,
      );
      expect(idleState.hasPendingInput, isFalse);
      expect(idleState.atPrompt, isTrue);
      expect(idleState.clearLineSequence, equals('\x05\x15'));

      final posixTyping = Terminal(maxLines: 100);
      posixTyping.write('user@ubuntu:~\$ git sta');
      final typingState = inspectTerminalPendingInput(
        posixTyping,
        shellKind: AutocompleteShellKind.linuxPosix,
      );
      expect(typingState.hasPendingInput, isTrue);
      expect(typingState.atPrompt, isFalse);
      expect(typingState.pendingInput, equals('git sta'));

      final psTyping = Terminal(maxLines: 100);
      psTyping.write(r'PS C:\work> dir /w');
      final psState = inspectTerminalPendingInput(
        psTyping,
        shellKind: AutocompleteShellKind.powershell,
      );
      expect(psState.hasPendingInput, isTrue);
      expect(psState.pendingInput, equals('dir /w'));
      expect(psState.clearLineSequence, equals('\x1b'));

      final altScreen = Terminal(maxLines: 100);
      altScreen.write('\x1b[?1049huser@ubuntu:~\$ vim');
      final altState = inspectTerminalPendingInput(
        altScreen,
        shellKind: AutocompleteShellKind.linuxPosix,
      );
      expect(altState.isAltBuffer, isTrue);
      expect(altState.hasPendingInput, isFalse);
    });

    test('interactive write_terminal pauses on user input conflict and clears line when requested', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'nexus_mcp_input_conflict_',
      );
      final gateway = _FakeMcpGateway();
      // Simulate the user typing a partial command at the prompt
      gateway.terminal.write('user@demo:~\$ docker comp');
      final service = McpService(
        gateway: gateway,
        approvalNotifier: _FakeMcpApprovalNotifier(),
        approvalTimeout: const Duration(seconds: 5),
      );
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      try {
        final port = await _pickFreeLoopbackPort();
        await service.initialize(tempDir.path);
        await service.updatePort(port);
        service.setPolicy(McpAccessPolicy.sessionAutoApprove);
        await service.setEnabled(true);
        service.shareSession('sess-ssh-1', true);

        final writeFuture = _rawPost(
          port,
          '/mcp',
          token: service.config.token,
          body: {
            'jsonrpc': '2.0',
            'id': 91,
            'method': 'tools/call',
            'params': {
              'name': 'write_terminal',
              'arguments': {
                'session_id': 'sess-ssh-1',
                'text': 'uname -a',
                'press_enter': true,
                'wait_ms': 0,
              },
            },
          },
        );

        // Even in sessionAutoApprove, uncommitted user input pauses with a weak-guidance approval
        McpApprovalRequest? req;
        for (var i = 0; i < 40 && req == null; i++) {
          req = service.nextApproval;
          if (req == null) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
        }
        expect(req, isNotNull);
        expect(req!.hasPendingUserInput, isTrue);
        expect(req.pendingUserInput, equals('docker comp'));
        expect(req.canClearInput, isTrue);
        expect(req.alreadyAutoApproved, isFalse);

        // User chooses to clear current input and run MCP's command
        service.resolveApproval(
          req.id,
          McpApprovalDecision.allowOnceAndClearInput,
        );
        final res = await writeFuture;
        expect(res.status, HttpStatus.ok);
        final body = jsonDecode(res.body) as Map<String, dynamic>;
        final toolResult = jsonDecode(
          ((body['result'] as Map)['content'] as List).first['text'] as String,
        ) as Map<String, dynamic>;
        expect(toolResult['cleared_existing_input'], isTrue);
        expect(gateway.writtenPayloads, equals(['\x05\x15', 'uname -a\r']));
      } finally {
        service.dispose();
        HttpOverrides.global = prevOverrides;
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      }
    });

    test('approval timeout and system cancellation return distinct messages from user denial', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'nexus_mcp_timeout_',
      );
      final gateway = _FakeMcpGateway();
      final service = McpService(
        gateway: gateway,
        approvalNotifier: _FakeMcpApprovalNotifier(),
        approvalTimeout: const Duration(milliseconds: 300),
      );
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      try {
        final port = await _pickFreeLoopbackPort();
        await service.initialize(tempDir.path);
        await service.updatePort(port);
        service.setPolicy(McpAccessPolicy.confirmWrites);
        await service.setEnabled(true);
        service.shareSession('sess-ssh-1', true);

        Future<String> callExec(int id, String command) async {
          final res = await _rawPost(
            port,
            '/mcp',
            token: service.config.token,
            body: {
              'jsonrpc': '2.0',
              'id': id,
              'method': 'tools/call',
              'params': {
                'name': 'exec_command',
                'arguments': {'session_id': 'sess-ssh-1', 'command': command},
              },
            },
          );
          final json = jsonDecode(res.body) as Map<String, dynamic>;
          expect((json['result'] as Map)['isError'], isTrue);
          return ((json['result'] as Map)['content'] as List).first['text']
              as String;
        }

        // Nobody answers -> timeout message
        final timeoutText = await callExec(101, 'echo timeout-case');
        expect(timeoutText, contains('确认超时'));
        expect(timeoutText, isNot(contains('用户已拒绝')));
        expect(service.pendingApprovals, isEmpty);

        // Service stopped while pending -> cancellation message
        final cancelFuture = callExec(102, 'echo cancel-case');
        for (var i = 0; i < 40 && service.nextApproval == null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        expect(service.nextApproval, isNotNull);
        service.setPolicy(McpAccessPolicy.readOnly);
        final cancelText = await cancelFuture;
        expect(cancelText, contains('已被取消'));
        expect(gateway.executedCommands, isEmpty);
      } finally {
        service.dispose();
        HttpOverrides.global = prevOverrides;
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      }
    });

    testWidgets(
      'McpWorkspaceOverlay weak-guidance card is non-blocking, collapsible, and supports clear-and-allow',
      (tester) async {
        final gateway = _FakeMcpGateway();
        gateway.terminal.write('user@demo:~\$ git stat');
        final service = McpService(
          gateway: gateway,
          approvalNotifier: _FakeMcpApprovalNotifier(),
          approvalTimeout: const Duration(seconds: 60),
        );
        addTearDown(service.dispose);
        service.setPolicy(McpAccessPolicy.sessionAutoApprove);
        service.shareSession('sess-ssh-1', true);

        int underlyingClicks = 0;
        final pendingCall = service.callToolForTesting('write_terminal', {
          'session_id': 'sess-ssh-1',
          'text': 'ls -la',
          'press_enter': true,
          'wait_ms': 0,
        });
        await tester.pump();
        expect(service.nextApproval, isNotNull);

        await tester.pumpWidget(
          MaterialApp(
            theme: NexusTheme.dark(),
            home: Scaffold(
              body: Stack(
                children: [
                  Positioned(
                    top: 24,
                    left: 24,
                    child: ElevatedButton(
                      onPressed: () => underlyingClicks += 1,
                      child: const Text('继续终端操作'),
                    ),
                  ),
                  Positioned.fill(
                    child: McpWorkspaceOverlay(
                      service: service,
                      isAppLocked: false,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pump();

        // Underlying workspace stays fully interactive while approval card is shown
        await tester.tap(find.text('继续终端操作'));
        await tester.pump();
        expect(underlyingClicks, equals(1));
        expect(find.textContaining('git stat'), findsOneWidget);
        expect(find.text('清空输入并允许'), findsOneWidget);
        expect(find.text('允许本次'), findsOneWidget);
        // Already auto-approved session hides redundant '本会话自动放行'
        expect(find.text('本会话自动放行'), findsNothing);

        // Collapse to corner pill and expand back
        await tester.tap(find.byIcon(Icons.keyboard_arrow_down_rounded));
        await tester.pump();
        expect(find.text('展开'), findsOneWidget);
        expect(find.text('清空输入并允许'), findsNothing);

        await tester.tap(find.text('展开'));
        await tester.pump();
        expect(find.text('清空输入并允许'), findsOneWidget);

        // Click '清空输入并允许' and verify MCP clears line then writes command
        await tester.tap(find.text('清空输入并允许'));
        await tester.pump(const Duration(milliseconds: 100));
        final result = await pendingCall;
        expect(result.isError, isFalse);
        expect(gateway.writtenPayloads, equals(['\x05\x15', 'ls -la\r']));
      },
    );

    test(
      'persistent encrypted host ACL suspends on target hash change, allows whitelisted connect and direct local open',
      () async {
        final dir = await Directory.systemTemp.createTemp('nexus_mcp_acl_');
        addTearDown(() => dir.delete(recursive: true));
        final gateway = _FakeMcpGateway();
        String mockSeal(String plain) => 'ENC:${base64Encode(utf8.encode(plain))}';
        String mockOpen(String cipher) {
          if (!cipher.startsWith('ENC:')) throw const FormatException('tampered');
          return utf8.decode(base64Decode(cipher.substring(4)));
        }

        final service = McpService(
          gateway: gateway,
          sealBlob: mockSeal,
          openBlob: mockOpen,
          approvalTimeout: const Duration(seconds: 5),
        );
        final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        final freePort = probe.port;
        await probe.close();
        await service.initialize(dir.path);
        await service.updatePort(freePort);
        await service.setEnabled(true);

        // Configure persistent host whitelist + SFTP root + direct local access
        service.setSharedHosts({'host-1'});
        service.setHostSftpRoot('host-1', '/app');
        service.setDiscovery(local: true, hosts: false);

        // Encrypted file exists and does not contain plaintext host/path
        final aclFile = File('${dir.path}${Platform.pathSeparator}mcp_acl_v1.enc');
        expect(aclFile.existsSync(), isTrue);
        final rawCipher = aclFile.readAsStringSync();
        expect(rawCipher.startsWith('ENC:'), isTrue);
        expect(rawCipher.contains('10.0.0.10'), isFalse);
        expect(rawCipher.contains('/app'), isFalse);

        // Whitelisted connect_host and local open proceed without approval popup
        final connectRes = await service.callToolForTesting('connect_host', {
          'host_id': 'host-1',
        });
        expect(connectRes.isError, isFalse);
        expect(service.nextApproval, isNull);

        final localRes = await service.callToolForTesting('open_local_terminal', {});
        expect(localRes.isError, isFalse);
        expect(service.nextApproval, isNull);

        // Reload in a fresh McpService instance -> persistent ACL survives restart
        service.dispose();
        final reloaded = McpService(
          gateway: gateway,
          sealBlob: mockSeal,
          openBlob: mockOpen,
          approvalTimeout: const Duration(seconds: 5),
        );
        addTearDown(reloaded.dispose);
        await reloaded.initialize(dir.path);
        expect(reloaded.sharedHostCount, equals(1));
        expect(reloaded.allowLocal, isTrue);
        expect(reloaded.sharedHosts.first.grant.sftpRoot, equals('/app'));

        // Mutating host IP changes targetHash -> immediately suspends access
        gateway.hosts[0] = const McpHostSummary(
          id: 'host-1',
          name: 'Demo Node',
          host: '10.0.0.99',
          port: 22,
          username: 'demo',
          group: 'Lab',
          authMethod: 'password',
          usesProxyJump: false,
        );
        expect(reloaded.sharedHosts.first.targetChanged, isTrue);
        expect(reloaded.sharedHostCount, equals(0));
        expect(
          (await reloaded.callToolForTesting('read_terminal', {
            'session_id': 'sess-ssh-1',
          })).isError,
          isTrue,
        );

        // Reauthorizing restores access and preserves SFTP root
        reloaded.reauthorizeHostGrant('host-1');
        expect(reloaded.sharedHosts.first.targetChanged, isFalse);
        expect(reloaded.sharedHosts.first.grant.sftpRoot, equals('/app'));
        expect(
          (await reloaded.callToolForTesting('read_terminal', {
            'session_id': 'sess-ssh-1',
          })).isError,
          isFalse,
        );

        // Tampered encrypted file safely falls back to empty ACL
        aclFile.writeAsStringSync('CORRUPTED_DATA');
        final tampered = McpService(
          gateway: gateway,
          sealBlob: mockSeal,
          openBlob: mockOpen,
        );
        addTearDown(tampered.dispose);
        await tampered.initialize(dir.path);
        expect(tampered.sharedHosts, isEmpty);
        expect(tampered.allowLocal, isFalse);
      },
    );
  });
}
