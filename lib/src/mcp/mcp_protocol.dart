import 'dart:async';
import 'dart:convert';

class McpToolResult {
  const McpToolResult.ok(this.data) : isError = false;
  const McpToolResult.error(String message) : data = message, isError = true;

  final Object data;
  final bool isError;

  Map<String, dynamic> toRpcResult() {
    final text = data is String
        ? data as String
        : const JsonEncoder.withIndent('  ').convert(data);
    return {
      'content': [
        {'type': 'text', 'text': text},
      ],
      'isError': isError,
    };
  }
}

/// Identity is assigned by the HTTP transport after authenticating the Bearer token.
typedef McpClient = ({String name, String? sessionId});

typedef McpToolExecutor = Future<McpToolResult> Function(
  String toolName,
  Map<String, dynamic> args,
  McpClient? client,
);

/// Pure MCP JSON-RPC 2.0 protocol handler supporting Streamable HTTP
/// (`2025-03-26`, backward-compatible with `2024-11-05`).
class McpProtocolHandler {
  McpProtocolHandler({
    required this.onToolCall,
    this.serverName = 'nexus-ssh',
    this.serverVersion = '1.0.0',
  });

  static const String latestProtocolVersion = '2025-03-26';
  static const Set<String> supportedProtocolVersions = {
    '2025-03-26',
    '2025-06-18',
    '2024-11-05',
  };

  final McpToolExecutor onToolCall;
  final String serverName;
  final String serverVersion;

  static const String serverInstructions =
      'Nexus SSH local MCP server. '
      'Call list_sessions first. Only explicitly shared terminals are visible. '
      'SFTP requires a separately shared absolute directory. Do not request credentials. '
      'For connected SSH sessions, prefer exec_command to run non-interactive commands '
      'with exact stdout, stderr, and exit_code without disturbing the visible terminal. '
      'Use write_terminal only with user approval. Authentication prompts are private. '
      'Use sftp_list_dir, sftp_read_file, and sftp_write_file to inspect or edit remote files reliably.';

  static final List<Map<String, dynamic>> toolDefinitions = [
    {
      'name': 'list_sessions',
      'description': 'List explicitly shared terminals, including session_id, phase, any shared_sftp_root and the command approval state.',
      'inputSchema': {
        'type': 'object',
        'properties': <String, dynamic>{},
        'additionalProperties': false,
      },
      'annotations': {'readOnlyHint': true},
    },
    {
      'name': 'read_terminal',
      'description': 'Read clean plain-text content from a terminal session screen/scrollback buffer (ANSI sequences already rendered by xterm3).',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'session_id': {
            'type': 'string',
            'description': 'Target session_id from list_sessions.',
          },
          'mode': {
            'type': 'string',
            'enum': ['tail', 'viewport'],
            'description': 'tail reads the latest N non-empty lines from scrollback (default); viewport reads the current visible screen (ideal for top/vim/TUI).',
          },
          'lines': {
            'type': 'integer',
            'minimum': 1,
            'maximum': 1000,
            'description':
                'Number of lines to return in tail mode (default 120).',
          },
        },
        'required': ['session_id'],
        'additionalProperties': false,
      },
      'annotations': {'readOnlyHint': true},
    },
    {
      'name': 'write_terminal',
      'description': 'Write text, a command, or a control key to an open visible terminal PTY (works for both SSH and local/WSL terminals). Optionally waits briefly and returns the updated terminal output.',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'session_id': {
            'type': 'string',
            'description': 'Target session_id from list_sessions.',
          },
          'text': {
            'type': 'string',
            'description': 'Text or command to send to the terminal.',
          },
          'press_enter': {
            'type': 'boolean',
            'description': 'Whether to append Enter (CR) after text (default true when text is non-empty and control_key is omitted).',
          },
          'control_key': {
            'type': 'string',
            'enum': [
              'ctrl_c',
              'ctrl_d',
              'ctrl_z',
              'ctrl_l',
              'tab',
              'esc',
              'enter',
            ],
            'description':
                'Optional control key to send instead of or after text.',
          },
          'wait_ms': {
            'type': 'integer',
            'minimum': 0,
            'maximum': 5000,
            'description': 'Optional milliseconds to wait after writing before returning a terminal tail snapshot (default 300, set 0 to skip snapshot).',
          },
          'read_lines': {
            'type': 'integer',
            'minimum': 1,
            'maximum': 400,
            'description': 'Number of tail lines to include when wait_ms > 0 (default 60).',
          },
        },
        'required': ['session_id'],
        'additionalProperties': false,
      },
      'annotations': {'readOnlyHint': false, 'destructiveHint': true},
    },
    {
      'name': 'exec_command',
      'description': 'Execute a command on a connected SSH session over an independent SSH exec channel, returning exact stdout, stderr, exit_code, timed_out, and truncated flags without disturbing the interactive terminal UI.',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'session_id': {
            'type': 'string',
            'description': 'Connected SSH session_id from list_sessions.',
          },
          'command': {
            'type': 'string',
            'description': 'Shell command to execute remotely.',
          },
          'timeout_secs': {
            'type': 'integer',
            'minimum': 1,
            'maximum': 300,
            'description': 'Execution timeout in seconds (default 30).',
          },
        },
        'required': ['session_id', 'command'],
        'additionalProperties': false,
      },
      'annotations': {'readOnlyHint': false, 'destructiveHint': true},
    },
    {
      'name': 'list_hosts',
      'description': 'List saved SSH hosts in Nexus SSH vault. Credentials (passwords, private keys, passphrases) are strictly redacted and never returned.',
      'inputSchema': {
        'type': 'object',
        'properties': <String, dynamic>{},
        'additionalProperties': false,
      },
      'annotations': {'readOnlyHint': true},
    },
    {
      'name': 'connect_host',
      'description': 'Open a new SSH terminal session tab for a saved host_id (or host name) from list_hosts. If host key verification (TOFU) or browser SSO auth is needed, returns the status so the user can approve in Nexus SSH.',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'host_id': {
            'type': 'string',
            'description':
                'Saved host_id (or exact host name) from list_hosts.',
          },
          'wait_timeout_secs': {
            'type': 'integer',
            'minimum': 2,
            'maximum': 60,
            'description':
                'How long to wait for connection handshake (default 15).',
          },
        },
        'required': ['host_id'],
        'additionalProperties': false,
      },
      'annotations': {'readOnlyHint': false},
    },
    {
      'name': 'list_local_shells',
      'description': 'List available local shells and WSL distributions detected by Nexus SSH on this machine.',
      'inputSchema': {
        'type': 'object',
        'properties': <String, dynamic>{},
        'additionalProperties': false,
      },
      'annotations': {'readOnlyHint': true},
    },
    {
      'name': 'open_local_terminal',
      'description': 'Open a new local terminal or WSL tab in Nexus SSH and return its session_id.',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'shell_id': {
            'type': 'string',
            'description': 'Optional shell_id or name from list_local_shells (defaults to preferred local shell).',
          },
          'cwd': {
            'type': 'string',
            'description': 'Optional starting working directory.',
          },
        },
        'additionalProperties': false,
      },
      'annotations': {'readOnlyHint': false},
    },
    {
      'name': 'sftp_list_dir',
      'description':
          'List files and directories on a connected SSH session via SFTP.',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'session_id': {
            'type': 'string',
            'description': 'Connected SSH session_id from list_sessions.',
          },
          'path': {
            'type': 'string',
            'description': 'Absolute directory within shared_sftp_root. Omit to list the shared directory.',
          },
        },
        'required': ['session_id'],
        'additionalProperties': false,
      },
      'annotations': {'readOnlyHint': true},
    },
    {
      'name': 'sftp_read_file',
      'description': 'Read a remote text file over SFTP (with size limit and binary detection). Ideal for inspecting configs and logs.',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'session_id': {
            'type': 'string',
            'description': 'Connected SSH session_id from list_sessions.',
          },
          'path': {
            'type': 'string',
            'description': 'Absolute file path within shared_sftp_root.',
          },
          'max_bytes': {
            'type': 'integer',
            'minimum': 1024,
            'maximum': 2097152,
            'description': 'Maximum bytes to read (default 262144).',
          },
        },
        'required': ['session_id', 'path'],
        'additionalProperties': false,
      },
      'annotations': {'readOnlyHint': true},
    },
    {
      'name': 'sftp_write_file',
      'description': 'Create or overwrite a remote UTF-8 text file over SFTP.',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'session_id': {
            'type': 'string',
            'description': 'Connected SSH session_id from list_sessions.',
          },
          'path': {
            'type': 'string',
            'description': 'Absolute destination within shared_sftp_root.',
          },
          'content': {
            'type': 'string',
            'description': 'UTF-8 text content to write.',
          },
          'create_parents': {
            'type': 'boolean',
            'description': 'Whether to create missing parent directories first (default false).',
          },
        },
        'required': ['session_id', 'path', 'content'],
        'additionalProperties': false,
      },
      'annotations': {'readOnlyHint': false, 'destructiveHint': true},
    },
  ];

  /// Handles a single JSON-RPC 2.0 message object.
  /// Returns `null` for notifications (requests without an `id`).
  Future<Map<String, dynamic>?> handleMessage(
    Map<String, dynamic> message, {
    McpClient? client,
  }) async {
    final hasId = message.containsKey('id');
    final id = message['id'];
    final method = message['method'];

    if (message['jsonrpc'] != '2.0' || method is! String || method.isEmpty) {
      if (!hasId) return null;
      return _errorResponse(id, -32600, 'Invalid JSON-RPC 2.0 request');
    }

    final rawParams = message['params'];
    final params = rawParams is Map<String, dynamic>
        ? rawParams
        : rawParams is Map
        ? rawParams.cast<String, dynamic>()
        : const <String, dynamic>{};

    // Notifications (no `id`) receive no JSON-RPC response body.
    if (!hasId) {
      return null;
    }

    try {
      switch (method) {
        case 'initialize':
          final requestedVersion = params['protocolVersion'] as String?;
          final negotiated =
              (requestedVersion != null &&
                  supportedProtocolVersions.contains(requestedVersion))
              ? requestedVersion
              : latestProtocolVersion;
          return _okResponse(id, {
            'protocolVersion': negotiated,
            'capabilities': {
              'tools': {'listChanged': false},
            },
            'serverInfo': {'name': serverName, 'version': serverVersion},
            'instructions': serverInstructions,
          });

        case 'ping':
          return _okResponse(id, const <String, dynamic>{});

        case 'tools/list':
          return _okResponse(id, {'tools': toolDefinitions});

        case 'tools/call':
          final toolName = params['name'];
          if (toolName is! String || toolName.trim().isEmpty) {
            return _errorResponse(id, -32602, 'Missing required tool name');
          }
          final rawArgs = params['arguments'];
          final args = rawArgs is Map<String, dynamic>
              ? rawArgs
              : rawArgs is Map
              ? rawArgs.cast<String, dynamic>()
              : const <String, dynamic>{};
          final result = await onToolCall(toolName.trim(), args, client);
          return _okResponse(id, result.toRpcResult());

        case 'resources/list':
          return _okResponse(id, {'resources': const <dynamic>[]});

        case 'prompts/list':
          return _okResponse(id, {'prompts': const <dynamic>[]});

        default:
          return _errorResponse(id, -32601, 'Method not found: $method');
      }
    } catch (e) {
      return _errorResponse(id, -32603, 'Internal server error: $e');
    }
  }

  static Map<String, dynamic> _okResponse(
    Object? id,
    Map<String, dynamic> result,
  ) {
    return {'jsonrpc': '2.0', 'id': id, 'result': result};
  }

  static Map<String, dynamic> _errorResponse(
    Object? id,
    int code,
    String message,
  ) {
    return {
      'jsonrpc': '2.0',
      'id': id,
      'error': {'code': code, 'message': message},
    };
  }
}
