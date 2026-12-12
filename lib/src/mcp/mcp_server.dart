import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:nexus_ssh/src/mcp/mcp_protocol.dart';

typedef McpServerErrorCallback = void Function(String message);

/// Fault-isolated local HTTP server implementing the MCP Streamable HTTP
/// transport (`2025-03-26`) on `127.0.0.1:<port>/mcp`.
///
/// Every socket event and request handler runs inside a guarded zone so any
/// unexpected network, parsing, or runtime failure is contained within the MCP
/// subsystem and never propagates to the host application.
class McpHttpServer {
  McpHttpServer({
    required this.protocolHandler,
    required this.tokenProvider,
    this.onError,
    this.maxBodyBytes = 5 * 1024 * 1024,
    this.maxConcurrentRequests = 8,
  });

  final McpProtocolHandler protocolHandler;
  final Map<String, String> Function() tokenProvider;
  final McpServerErrorCallback? onError;
  final int maxBodyBytes;
  final int maxConcurrentRequests;

  HttpServer? _server;
  StreamSubscription<HttpRequest>? _sub;
  final _sessionOwners = <String, String>{};
  int _inFlight = 0;
  int _generation = 0;
  bool hasClient(String id) => _sessionOwners.containsKey(id);
  String? sessionOwner(String id) => _sessionOwners[id];
  void revokeClient(String name) {
    _sessionOwners.removeWhere((_, owner) => owner == name);
  }

  void invalidateClients() {
    _generation++;
    _sessionOwners.clear();
  }

  bool get isRunning => _server != null;
  int? get boundPort => _server?.port;

  Future<int> start(int port) async {
    await stop();
    final completer = Completer<int>();
    runZonedGuarded(
      () async {
        try {
          final server = await HttpServer.bind(
            InternetAddress.loopbackIPv4,
            port,
            shared: false,
          );
          _server = server;
          _sub = server.listen(
            (request) {
              unawaited(_handleRequestSafely(request));
            },
            onError: (Object error, StackTrace _) {
              onError?.call('HTTP 监听异常: $error');
            },
            cancelOnError: false,
          );
          if (!completer.isCompleted) {
            completer.complete(server.port);
          }
        } catch (e) {
          if (!completer.isCompleted) {
            completer.completeError(e);
          }
        }
      },
      (Object error, StackTrace _) {
        onError?.call('MCP 隔离区捕获未处理异常: $error');
        if (!completer.isCompleted) {
          completer.completeError(error);
        }
      },
    );
    return completer.future;
  }

  Future<void> stop() async {
    final sub = _sub;
    final server = _server;
    _sub = null;
    _server = null;
    invalidateClients();
    try {
      await sub?.cancel();
    } catch (_) {}
    try {
      await server?.close(force: true);
    } catch (_) {}
  }

  Future<void> _handleRequestSafely(HttpRequest request) async {
    try {
      await _handleRequest(request);
    } catch (e) {
      onError?.call('处理 MCP 请求失败: $e');
      await _writeJsonSafely(request.response, HttpStatus.internalServerError, {
        'error': 'Internal MCP server error',
      });
    }
  }

  Future<void> _handleRequest(HttpRequest request) async {
    final res = request.response;
    res.headers.set('Cache-Control', 'no-store');
    res.headers.set('X-Content-Type-Options', 'nosniff');

    // 1. DNS rebinding & cross-origin browser protection
    final hostHeader = request.headers.value(HttpHeaders.hostHeader);
    if (!_isLoopbackHostHeader(hostHeader)) {
      await _writeJsonSafely(res, HttpStatus.forbidden, {
        'error': 'Forbidden host header',
      });
      return;
    }
    final originHeader = request.headers.value('origin');
    if (originHeader != null &&
        originHeader.trim().isNotEmpty &&
        !_isLoopbackOrigin(originHeader)) {
      await _writeJsonSafely(res, HttpStatus.forbidden, {
        'error': 'Forbidden cross-origin request',
      });
      return;
    }

    final path = request.uri.path;

    // Lightweight local health probe (returns no sensitive info)
    if (path == '/health' && request.method == 'GET') {
      await _writeJsonSafely(res, HttpStatus.ok, {
        'ok': true,
        'service': protocolHandler.serverName,
        'protocol': McpProtocolHandler.latestProtocolVersion,
      });
      return;
    }

    if (path != '/mcp' && path != '/mcp/') {
      await _writeJsonSafely(res, HttpStatus.notFound, {
        'error': 'Not found. Use /mcp for Streamable HTTP MCP requests.',
      });
      return;
    }

    if (request.method == 'OPTIONS') {
      res.statusCode = HttpStatus.noContent;
      res.headers.set('Allow', 'POST, DELETE, OPTIONS');
      await _closeSafely(res);
      return;
    }

    // 2. Bearer token authentication (constant-time comparison)
    final generation = _generation;
    final tokens = tokenProvider();
    final owner = _identify(request, tokens);
    if (owner == null) {
      res.headers.set(
        HttpHeaders.wwwAuthenticateHeader,
        'Bearer realm="nexus-ssh-mcp"',
      );
      await _writeJsonSafely(res, HttpStatus.unauthorized, {
        'error': 'Unauthorized: valid Bearer token required',
      });
      return;
    }

    if (request.method == 'GET') {
      // Per MCP 2025-03-26 Streamable HTTP spec, returning 405 indicates
      // this server does not offer an unsolicited server-to-client SSE stream.
      res.statusCode = HttpStatus.methodNotAllowed;
      res.headers.set('Allow', 'POST, DELETE');
      await _writeJsonSafely(res, HttpStatus.methodNotAllowed, {
        'error': 'SSE stream not offered; use POST /mcp for JSON-RPC requests.',
      });
      return;
    }

    if (request.method == 'DELETE') {
      final sid = request.headers.value('mcp-session-id')?.trim();
      if (sid != null && _sessionOwners[sid] == owner) {
        _sessionOwners.remove(sid);
      }
      await _writeJsonSafely(res, HttpStatus.ok, {'ok': true});
      return;
    }

    if (request.method != 'POST') {
      res.headers.set('Allow', 'POST, DELETE');
      await _writeJsonSafely(res, HttpStatus.methodNotAllowed, {
        'error': 'Method not allowed',
      });
      return;
    }

    // 3. Concurrency cap so runaway clients cannot starve the app
    if (_inFlight >= maxConcurrentRequests) {
      await _writeJsonSafely(res, HttpStatus.tooManyRequests, {
        'error': 'Too many concurrent MCP requests',
      });
      return;
    }

    _inFlight += 1;
    try {
      final rawBytes = await _readBodyBounded(request, maxBodyBytes);
      if (rawBytes == null) {
        await _writeJsonSafely(res, HttpStatus.requestEntityTooLarge, {
          'error': 'Request body exceeds maximum allowed size',
        });
        return;
      }

      final Object? decoded;
      try {
        decoded = jsonDecode(utf8.decode(rawBytes));
      } catch (e) {
        await _writeJsonSafely(res, HttpStatus.badRequest, {
          'jsonrpc': '2.0',
          'id': null,
          'error': {'code': -32700, 'message': 'Parse error: $e'},
        });
        return;
      }

      bool authorized() =>
          generation == _generation &&
          isRunning &&
          tokenProvider()[owner] == tokens[owner];
      if (!authorized()) {
        await _writeJsonSafely(res, HttpStatus.unauthorized, {
          'error': 'Authorization expired',
        });
        return;
      }
      final incomingSessionId = request.headers.value('mcp-session-id')?.trim();
      final isInitialize = _containsInitialize(decoded);

      if (!isInitialize &&
          incomingSessionId != null &&
          incomingSessionId.isNotEmpty &&
          _sessionOwners[incomingSessionId] != owner) {
        // Per MCP Streamable HTTP spec, 404 prompts clients to re-initialize.
        await _writeJsonSafely(res, HttpStatus.notFound, {
          'jsonrpc': '2.0',
          'id': null,
          'error': {
            'code': -32001,
            'message': 'Unknown or expired MCP session. Please re-initialize.',
          },
        });
        return;
      }

      String? sessionIdForHeader = incomingSessionId == ''
          ? null
          : incomingSessionId;
      if (isInitialize) {
        sessionIdForHeader = _generateSessionId();
        if (_sessionOwners.length >= 64) {
          _sessionOwners.remove(_sessionOwners.keys.first);
        }
        _sessionOwners[sessionIdForHeader] = owner;
      }
      final client = (name: owner, sessionId: sessionIdForHeader);

      if (decoded is Map<String, dynamic>) {
        final responseObj = await protocolHandler.handleMessage(
          decoded,
          client: client,
        );
        if (sessionIdForHeader != null && sessionIdForHeader.isNotEmpty) {
          res.headers.set('Mcp-Session-Id', sessionIdForHeader);
        }
        if (responseObj == null) {
          res.statusCode = HttpStatus.accepted;
          await _closeSafely(res);
          return;
        }
        await _writeJsonSafely(res, HttpStatus.ok, responseObj);
        return;
      }

      if (decoded is List) {
        if (decoded.isEmpty) {
          await _writeJsonSafely(res, HttpStatus.badRequest, {
            'jsonrpc': '2.0',
            'id': null,
            'error': {'code': -32600, 'message': 'Empty batch request'},
          });
          return;
        }
        final responses = <Map<String, dynamic>>[];
        for (final entry in decoded) {
          if (!authorized()) {
            await _writeJsonSafely(res, HttpStatus.unauthorized, {
              'error': 'Authorization expired',
            });
            return;
          }
          if (entry is Map<String, dynamic>) {
            final r = await protocolHandler.handleMessage(
              entry,
              client: client,
            );
            if (r != null) responses.add(r);
          } else {
            responses.add({
              'jsonrpc': '2.0',
              'id': null,
              'error': {'code': -32600, 'message': 'Invalid Request'},
            });
          }
        }
        if (sessionIdForHeader != null && sessionIdForHeader.isNotEmpty) {
          res.headers.set('Mcp-Session-Id', sessionIdForHeader);
        }
        if (responses.isEmpty) {
          res.statusCode = HttpStatus.accepted;
          await _closeSafely(res);
          return;
        }
        await _writeJsonSafely(res, HttpStatus.ok, responses);
        return;
      }

      await _writeJsonSafely(res, HttpStatus.badRequest, {
        'jsonrpc': '2.0',
        'id': null,
        'error': {'code': -32600, 'message': 'Invalid JSON-RPC payload'},
      });
    } finally {
      _inFlight -= 1;
    }
  }

  static bool _containsInitialize(Object? decoded) {
    if (decoded is Map<String, dynamic>) {
      return decoded['method'] == 'initialize';
    }
    if (decoded is List) {
      for (final item in decoded) {
        if (item is Map<String, dynamic> && item['method'] == 'initialize') {
          return true;
        }
      }
    }
    return false;
  }

  static bool _isLoopbackHostHeader(String? hostHeader) {
    if (hostHeader == null || hostHeader.trim().isEmpty) return false;
    final lower = hostHeader.trim().toLowerCase();
    if (lower == 'localhost' ||
        lower.startsWith('localhost:') ||
        lower == '127.0.0.1' ||
        lower.startsWith('127.0.0.1:') ||
        lower == '[::1]' ||
        lower.startsWith('[::1]:')) {
      return true;
    }
    return false;
  }

  static bool _isLoopbackOrigin(String originHeader) {
    final uri = Uri.tryParse(originHeader.trim());
    if (uri == null) return false;
    final host = uri.host.toLowerCase();
    return host == '127.0.0.1' || host == 'localhost' || host == '::1';
  }

  static String? _identify(HttpRequest request, Map<String, String> tokens) {
    final auth = request.headers.value(HttpHeaders.authorizationHeader)?.trim();
    final candidate = auth == null
        ? request.headers.value('x-mcp-token')?.trim()
        : auth.toLowerCase().startsWith('bearer ')
        ? auth.substring(7).trim()
        : null;
    if (candidate == null || candidate.isEmpty || candidate.length > 256) {
      return null;
    }
    String? owner;
    for (final entry in tokens.entries) {
      if (_constantTimeEquals(candidate, entry.value)) owner = entry.key;
    }
    return owner;
  }

  static bool _constantTimeEquals(String a, String b) {
    final ab = utf8.encode(a);
    final bb = utf8.encode(b);
    if (ab.length != bb.length) return false;
    var diff = 0;
    for (var i = 0; i < ab.length; i++) {
      diff |= ab[i] ^ bb[i];
    }
    return diff == 0;
  }

  static Future<List<int>?> _readBodyBounded(
    HttpRequest request,
    int maxBytes,
  ) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in request) {
      if (builder.length + chunk.length > maxBytes) {
        return null;
      }
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  static String _generateSessionId() {
    final rng = Random.secure();
    final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  static Future<void> _writeJsonSafely(
    HttpResponse res,
    int statusCode,
    Object payload,
  ) async {
    try {
      res.statusCode = statusCode;
      res.headers.contentType = ContentType(
        'application',
        'json',
        charset: 'utf-8',
      );
      res.write(jsonEncode(payload));
      await res.close();
    } catch (_) {}
  }

  static Future<void> _closeSafely(HttpResponse res) async {
    try {
      await res.close();
    } catch (_) {}
  }
}
