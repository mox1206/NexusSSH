import 'dart:async';
import 'dart:convert';

import 'package:nexus_ssh/src/models/ssh_models.dart';
import 'package:nexus_ssh/src/state/app_controller.dart';
import 'package:nexus_ssh/src/terminal/command_autocomplete.dart';
import 'package:xterm3/xterm.dart';

class McpSessionSummary {
  const McpSessionSummary({
    required this.id,
    required this.title,
    required this.isLocal,
    required this.phase,
    required this.statusMessage,
    required this.addressLabel,
    required this.isActive,
    required this.cols,
    required this.rows,
    this.connectionRevision = 0,
    this.inputRevision = 0,
    this.sensitive = false,
    this.hostId,
    this.currentSftpPath = '',
    this.browserAuthUrl,
    this.hasPendingHostKeyPrompt = false,
  });

  final String id;
  final String title;
  final bool isLocal;
  final String phase;
  final String statusMessage;
  final String addressLabel;
  final bool isActive;
  final int cols;
  final int rows;
  final int connectionRevision;
  final int inputRevision;
  final bool sensitive;
  final String? hostId;
  final String currentSftpPath;
  final String? browserAuthUrl;
  final bool hasPendingHostKeyPrompt;

  Map<String, dynamic> toJson({required String accessPolicy}) {
    return {
      'session_id': id,
      'title': title,
      'type': isLocal ? 'local' : 'ssh',
      'phase': phase,
      'status_message': phase,
      'address': addressLabel,
      'is_active': isActive,
      'cols': cols,
      'rows': rows,
      if (hostId != null && hostId!.isNotEmpty) 'host_id': hostId,
      if (hasPendingHostKeyPrompt) 'waiting_host_key_confirmation': true,
      'access_policy': accessPolicy,
    };
  }
}

class McpTerminalSnapshot {
  const McpTerminalSnapshot({
    required this.sessionId,
    required this.mode,
    required this.content,
    required this.lineCount,
    required this.totalBufferLines,
    required this.cols,
    required this.rows,
    required this.cursorX,
    required this.cursorY,
    required this.isAltBuffer,
  });

  final String sessionId;
  final String mode;
  final String content;
  final int lineCount;
  final int totalBufferLines;
  final int cols;
  final int rows;
  final int cursorX;
  final int cursorY;
  final bool isAltBuffer;

  Map<String, dynamic> toJson() {
    return {
      'session_id': sessionId,
      'mode': mode,
      'content': content,
      'line_count': lineCount,
      'total_buffer_lines': totalBufferLines,
      'cols': cols,
      'rows': rows,
      'cursor_x': cursorX,
      'cursor_y': cursorY,
      'is_alt_buffer': isAltBuffer,
    };
  }
}

/// Redacted host entry exposed to MCP clients (NEVER includes passwords,
/// private keys, passphrases, or key file contents).
class McpHostSummary {
  const McpHostSummary({
    required this.id,
    required this.name,
    required this.host,
    required this.port,
    required this.username,
    required this.group,
    required this.authMethod,
    required this.usesProxyJump,
  });

  final String id;
  final String name;
  final String host;
  final int port;
  final String username;
  final String group;
  final String authMethod;
  final bool usesProxyJump;

  Map<String, dynamic> toJson() {
    return {
      'host_id': id,
      'name': name,
      'host': host,
      'port': port,
      'username': username,
      'group': group,
      'auth_method': authMethod,
      'uses_proxy_jump': usesProxyJump,
    };
  }
}

/// Snapshot of whether the target terminal prompt currently holds uncommitted
/// user input, along with the shell-appropriate sequence to clear that line.
class McpTerminalInputState {
  const McpTerminalInputState({
    this.atPrompt = false,
    this.pendingInput = '',
    this.isAltBuffer = false,
    this.clearLineSequence = '\x05\x15',
  });

  final bool atPrompt;
  final String pendingInput;
  final bool isAltBuffer;

  /// Escape / control sequence that clears the current command line without
  /// executing it:
  /// - Windows PowerShell (PSReadLine) & CMD: ESC (`\x1b`)
  /// - POSIX shells (bash / zsh / fish / WSL / Git Bash): Ctrl+E + Ctrl+U (`\x05\x15`)
  final String clearLineSequence;

  bool get hasPendingInput => !isAltBuffer && pendingInput.trim().isNotEmpty;
}

/// Snapshot marker captured immediately before sending foreground terminal
/// input so incremental command output can be extracted cleanly afterwards.
class McpTerminalMarker {
  const McpTerminalMarker({
    required this.absY,
    required this.cursorX,
    required this.totalLines,
    required this.isAltBuffer,
    required this.signature,
    this.anchorLines = const [],
  });

  final int absY;
  final int cursorX;
  final int totalLines;
  final bool isAltBuffer;
  final String signature;
  final List<String> anchorLines;
}

/// Incremental rendered plain-text output extracted from `xterm3` relative to
/// a pre-command [McpTerminalMarker].
class McpTerminalDelta {
  const McpTerminalDelta({
    required this.output,
    required this.lineCount,
    required this.truncated,
    required this.signature,
    required this.absY,
    required this.totalLines,
    required this.isAltBuffer,
  });

  final String output;
  final int lineCount;
  final bool truncated;
  final String signature;
  final int absY;
  final int totalLines;
  final bool isAltBuffer;
}

/// Narrow, decoupled boundary between the MCP subsystem and the host app.
/// `AppController` has zero knowledge of MCP; `AppControllerMcpGateway` adapts
/// it from the outside.
abstract class McpTerminalGateway {
  bool get isAppLocked;
  List<McpSessionSummary> listSessions();
  McpSessionSummary? findSession(String sessionId);
  McpTerminalSnapshot readTerminal(
    String sessionId, {
    String mode = 'tail',
    int maxLines = 120,
  });
  McpTerminalInputState inspectTerminalInput(String sessionId);
  McpTerminalMarker captureTerminalMarker(String sessionId);
  McpTerminalDelta readTerminalDelta(
    String sessionId,
    McpTerminalMarker marker, {
    int maxBytes = 262144,
    bool trimTrailingPrompt = false,
  });
  void writeTerminal(String sessionId, String rawData);
  List<McpHostSummary> listHosts();
  Future<McpSessionSummary> connectHost(
    String hostId, {
    int waitTimeoutSecs = 15,
  });
  List<LocalShellOption> listLocalShells();
  Future<McpSessionSummary> openLocalTerminal({
    String? shellId,
    String cwd = '',
    int waitTimeoutSecs = 8,
  });
  Future<SftpDirListing> sftpListDir(String sessionId, {String path = ''});
  Future<SftpTextFile> sftpReadFile(
    String sessionId,
    String remotePath, {
    int maxBytes = 262144,
  });
  Future<int> sftpWriteFile(
    String sessionId,
    String remotePath,
    String content, {
    bool createParents = false,
  });
}

/// Reads clean plain text from an `xterm3` [Terminal] buffer without mutating
/// terminal state.
McpTerminalSnapshot extractTerminalSnapshot(
  String sessionId,
  Terminal terminal, {
  String mode = 'tail',
  int maxLines = 120,
}) {
  final buf = terminal.buffer;
  final total = buf.lines.length;
  final clampedMax = maxLines.clamp(1, 1000);
  final viewH = terminal.viewHeight > 0 ? terminal.viewHeight : 24;

  final int startLine;
  final int endLine;
  final String effectiveMode;

  if (mode == 'viewport' || buf.isAltBuffer) {
    effectiveMode = buf.isAltBuffer ? 'viewport' : 'viewport';
    endLine = total;
    startLine = (total - viewH).clamp(0, total);
  } else {
    effectiveMode = 'tail';
    // Trim trailing completely blank lines below the cursor so output is concise.
    var lastNonEmpty = buf.absoluteCursorY.clamp(0, total > 0 ? total - 1 : 0);
    for (var i = total - 1; i > lastNonEmpty; i--) {
      if (buf.lines[i].getText().trimRight().isNotEmpty) {
        lastNonEmpty = i;
        break;
      }
    }
    endLine = total == 0 ? 0 : (lastNonEmpty + 1).clamp(0, total);
    startLine = (endLine - clampedMax).clamp(0, endLine);
  }

  final outLines = <String>[];
  for (var i = startLine; i < endLine; i++) {
    outLines.add(buf.lines[i].getText().trimRight());
  }

  return McpTerminalSnapshot(
    sessionId: sessionId,
    mode: effectiveMode,
    content: outLines.join('\n'),
    lineCount: outLines.length,
    totalBufferLines: total,
    cols: terminal.viewWidth,
    rows: terminal.viewHeight,
    cursorX: buf.cursorX,
    cursorY: buf.cursorY,
    isAltBuffer: buf.isAltBuffer,
  );
}

final RegExp _mcpPosixPromptRegex = RegExp(r'^.*?(?:(?<!\d)[#%]|\$|[❯λ➜])\s+');
final RegExp _mcpPsPromptRegex = RegExp(r'^PS\s+[^>]*>\s+');
final RegExp _mcpCmdPromptRegex = RegExp(r'^[A-Za-z]:\\[^>]*>\s*');
final RegExp _mcpAnglePromptRegex = RegExp(r'^[^|&;]*?>\s+');

/// Inspects the active cursor line of [terminal] to detect whether the user
/// currently has uncommitted text typed at a shell prompt.
McpTerminalInputState inspectTerminalPendingInput(
  Terminal terminal, {
  AutocompleteShellKind shellKind = AutocompleteShellKind.linuxPosix,
}) {
  final clearSeq =
      (shellKind == AutocompleteShellKind.powershell ||
          shellKind == AutocompleteShellKind.cmd)
      ? '\x1b'
      : '\x05\x15';
  final buf = terminal.buffer;
  if (buf.isAltBuffer) {
    return McpTerminalInputState(
      isAltBuffer: true,
      clearLineSequence: clearSeq,
    );
  }
  final absY = buf.absoluteCursorY;
  final cursorX = buf.cursorX;
  if (absY < 0 || absY >= buf.lines.length || cursorX <= 0) {
    return McpTerminalInputState(clearLineSequence: clearSeq);
  }

  final fullLine = buf.lines[absY].getText().trimRight();
  final visible = buf.lines[absY].getText(0, cursorX);
  final promptOnly =
      RegExp(r'(?:(?<!\d)[#%]|[\$❯λ➜>])\s*$').hasMatch(visible) &&
      fullLine == visible.trimRight();
  if (fullLine.isEmpty) {
    return McpTerminalInputState(clearLineSequence: clearSeq);
  }

  RegExpMatch? match;
  if (shellKind == AutocompleteShellKind.cmd) {
    match =
        _mcpCmdPromptRegex.firstMatch(fullLine) ??
        _mcpAnglePromptRegex.firstMatch(fullLine);
  } else if (shellKind == AutocompleteShellKind.powershell) {
    match =
        _mcpPsPromptRegex.firstMatch(fullLine) ??
        _mcpAnglePromptRegex.firstMatch(fullLine);
  } else {
    match =
        _mcpPosixPromptRegex.firstMatch(fullLine) ??
        _mcpAnglePromptRegex.firstMatch(fullLine);
  }

  if (match == null || cursorX < match.end || match.end >= fullLine.length) {
    return McpTerminalInputState(
      atPrompt: promptOnly,
      clearLineSequence: clearSeq,
    );
  }

  final pending = fullLine.substring(match.end).trimRight();
  return McpTerminalInputState(
    pendingInput: pending,
    isAltBuffer: false,
    clearLineSequence: clearSeq,
  );
}

String _terminalStateSignature(Terminal terminal) {
  final buf = terminal.buffer;
  final total = buf.lines.length;
  final absY = total == 0 ? 0 : buf.absoluteCursorY.clamp(0, total - 1);
  final curLine = total == 0 ? '' : buf.lines[absY].getText().trimRight();
  final prevLine = absY > 0 ? buf.lines[absY - 1].getText().trimRight() : '';
  return '${buf.isAltBuffer}|$total|$absY|${buf.cursorX}|$prevLine|$curLine';
}

/// Captures a lightweight position marker before writing to [terminal].
McpTerminalMarker captureTerminalStateMarker(Terminal terminal) {
  final buf = terminal.buffer;
  final total = buf.lines.length;
  final absY = total == 0 ? 0 : buf.absoluteCursorY.clamp(0, total - 1);
  final anchorStart = (absY - 3).clamp(0, absY);
  final anchors = <String>[
    for (var i = anchorStart; i < absY; i++)
      buf.lines[i].getText().trimRight(),
  ];
  return McpTerminalMarker(
    absY: absY,
    cursorX: buf.cursorX,
    totalLines: total,
    isAltBuffer: buf.isAltBuffer,
    signature: _terminalStateSignature(terminal),
    anchorLines: anchors,
  );
}

/// Extracts clean rendered plain text written to [terminal] since [marker].
McpTerminalDelta extractTerminalDelta(
  Terminal terminal,
  McpTerminalMarker marker, {
  int maxBytes = 262144,
  bool trimTrailingPrompt = false,
}) {
  final buf = terminal.buffer;
  final total = buf.lines.length;
  final absY = total == 0 ? 0 : buf.absoluteCursorY.clamp(0, total - 1);
  final sig = _terminalStateSignature(terminal);

  if (total == 0) {
    return McpTerminalDelta(
      output: '',
      lineCount: 0,
      truncated: false,
      signature: sig,
      absY: 0,
      totalLines: 0,
      isAltBuffer: buf.isAltBuffer,
    );
  }

  var startIdx = marker.absY.clamp(0, total - 1);
  var truncated = false;

  // If the scrollback ring buffer reached maxLines and evicted older lines,
  // relocate the command start line via anchor lines captured before writing.
  if (!buf.isAltBuffer && marker.anchorLines.isNotEmpty) {
    final anchorLen = marker.anchorLines.length;
    bool matchesAt(int start) {
      if (start < 0 || start + anchorLen > total) return false;
      for (var j = 0; j < anchorLen; j++) {
        if (buf.lines[start + j].getText().trimRight() !=
            marker.anchorLines[j]) {
          return false;
        }
      }
      return true;
    }

    final expectedAnchorStart = marker.absY - anchorLen;
    if (!matchesAt(expectedAnchorStart)) {
      var found = -1;
      for (var s = (expectedAnchorStart - 1).clamp(0, total - anchorLen);
          s >= 0;
          s--) {
        if (matchesAt(s)) {
          found = s;
          break;
        }
      }
      if (found >= 0) {
        startIdx = (found + anchorLen).clamp(0, total - 1);
      } else {
        startIdx = 0;
        truncated = true;
      }
    }
  }

  var lastNonEmpty = absY;
  for (var i = total - 1; i > lastNonEmpty; i--) {
    if (buf.lines[i].getText().trimRight().isNotEmpty) {
      lastNonEmpty = i;
      break;
    }
  }
  final endExclusive = (lastNonEmpty + 1).clamp(startIdx, total);
  final lines = <String>[
    for (var i = startIdx; i < endExclusive; i++)
      buf.lines[i].getText().trimRight(),
  ];

  if (trimTrailingPrompt && lines.length >= 2) {
    lines.removeLast();
  }
  while (lines.isNotEmpty && lines.last.isEmpty) {
    lines.removeLast();
  }

  var text = lines.join('\n');
  final encoded = utf8.encode(text);
  if (encoded.length > maxBytes) {
    truncated = true;
    // Keep the tail bytes (most recent output / error summary) without splitting UTF-8.
    var startByte = encoded.length - maxBytes;
    while (startByte < encoded.length && (encoded[startByte] & 0xC0) == 0x80) {
      startByte++;
    }
    text = utf8.decode(encoded.sublist(startByte), allowMalformed: true);
  }

  return McpTerminalDelta(
    output: text,
    lineCount: text.isEmpty ? 0 : text.split('\n').length,
    truncated: truncated,
    signature: sig,
    absY: absY,
    totalLines: total,
    isAltBuffer: buf.isAltBuffer,
  );
}

class AppControllerMcpGateway implements McpTerminalGateway {
  AppControllerMcpGateway(this._controller);

  final AppController _controller;

  @override
  bool get isAppLocked =>
      _controller.isAppLocked ||
      !_controller.initialized ||
      _controller.initError != null;

  McpSessionSummary _toSummary(TerminalSessionItem s) {
    final pendingTofu = _controller.nextHostKeyPrompt?.sessionId == s.id;
    return McpSessionSummary(
      id: s.id,
      title: s.tabTitle,
      isLocal: s.isLocal,
      phase: s.phase.name,
      statusMessage: s.statusMessage,
      addressLabel: s.isLocal ? s.localShellName : s.profile.addressLabel,
      isActive: _controller.activeSessionId == s.id,
      cols: s.lastCols,
      rows: s.lastRows,
      hostId: s.isLocal ? null : s.profile.id,
      currentSftpPath: s.currentSftpPath,
      connectionRevision: s.connectionRevision,
      inputRevision: s.inputRevision,
      sensitive:
          s.sudoPromptLabel != null ||
          s.browserAuthUrl != null ||
          pendingTofu ||
          _controller.authChallenge?.sessionId == s.id,
      hasPendingHostKeyPrompt: pendingTofu,
    );
  }

  TerminalSessionItem _requireSession(String sessionId) {
    for (final s in _controller.sessions) {
      if (s.id == sessionId) return s;
    }
    throw StateError('未找到会话: $sessionId（请先调用 list_sessions 获取有效 session_id）');
  }

  @override
  List<McpSessionSummary> listSessions() {
    return _controller.sessions.map(_toSummary).toList(growable: false);
  }

  @override
  McpSessionSummary? findSession(String sessionId) {
    for (final s in _controller.sessions) {
      if (s.id == sessionId) return _toSummary(s);
    }
    return null;
  }

  @override
  McpTerminalSnapshot readTerminal(
    String sessionId, {
    String mode = 'tail',
    int maxLines = 120,
  }) {
    final item = _requireSession(sessionId);
    return extractTerminalSnapshot(
      item.id,
      item.terminal,
      mode: mode,
      maxLines: maxLines,
    );
  }

  @override
  McpTerminalInputState inspectTerminalInput(String sessionId) {
    final item = _requireSession(sessionId);
    final shellKind = CommandAutocompleteEngine.detectShellKind(
      isLocal: item.isLocal,
      shellProgram: item.localShellProgram,
      shellName: item.localShellName,
    );
    return inspectTerminalPendingInput(item.terminal, shellKind: shellKind);
  }

  @override
  McpTerminalMarker captureTerminalMarker(String sessionId) {
    final item = _requireSession(sessionId);
    return captureTerminalStateMarker(item.terminal);
  }

  @override
  McpTerminalDelta readTerminalDelta(
    String sessionId,
    McpTerminalMarker marker, {
    int maxBytes = 262144,
    bool trimTrailingPrompt = false,
  }) {
    final item = _requireSession(sessionId);
    return extractTerminalDelta(
      item.terminal,
      marker,
      maxBytes: maxBytes,
      trimTrailingPrompt: trimTrailingPrompt,
    );
  }

  @override
  void writeTerminal(String sessionId, String rawData) {
    final item = _requireSession(sessionId);
    if (item.phase == SessionPhase.disconnected ||
        item.phase == SessionPhase.error) {
      throw StateError('会话 ${item.id} 当前未连接 (${item.phase.name})，无法写入');
    }
    _controller.executeCommandInSession(sessionId, rawData, autoEnter: false);
  }

  @override
  List<McpHostSummary> listHosts() {
    return _controller.allHosts
        .map(
          (h) => McpHostSummary(
            id: h.id,
            name: h.name,
            host: h.host,
            port: h.port,
            username: h.username,
            group: h.group,
            authMethod: h.authMethod.wireValue,
            usesProxyJump: h.usesProxyJump,
          ),
        )
        .toList(growable: false);
  }

  @override
  Future<McpSessionSummary> connectHost(
    String hostId, {
    int waitTimeoutSecs = 15,
  }) async {
    final trimmed = hostId.trim();
    HostProfile? target;
    for (final h in _controller.allHosts) {
      if (h.id == trimmed) {
        target = h;
        break;
      }
    }
    if (target == null) {
      throw StateError('未找到主机: $hostId（请先调用 list_hosts 查看可用 host_id）');
    }

    final sessionId = await _controller.openSession(target);
    return _waitForSessionSettled(
      sessionId,
      timeout: Duration(seconds: waitTimeoutSecs.clamp(2, 60)),
    );
  }

  @override
  List<LocalShellOption> listLocalShells() {
    return List<LocalShellOption>.unmodifiable(_controller.localShells);
  }

  @override
  Future<McpSessionSummary> openLocalTerminal({
    String? shellId,
    String cwd = '',
    int waitTimeoutSecs = 8,
  }) async {
    if (!_controller.isLocalTerminalSupported) {
      throw StateError('当前平台不支持本地终端');
    }
    LocalShellOption? chosen;
    final wanted = shellId?.trim() ?? '';
    if (wanted.isNotEmpty) {
      for (final sh in _controller.localShells) {
        if (sh.id == wanted ||
            sh.name.toLowerCase() == wanted.toLowerCase() ||
            sh.program.toLowerCase() == wanted.toLowerCase()) {
          chosen = sh;
          break;
        }
      }
      if (chosen == null) {
        throw StateError(
          '未找到本地 Shell: $wanted（请先调用 list_local_shells 查看可用 shell_id）',
        );
      }
    }

    final sessionId = await _controller.openLocalSession(
      shell: chosen,
      cwd: cwd.trim(),
    );
    return _waitForSessionSettled(
      sessionId,
      timeout: Duration(seconds: waitTimeoutSecs.clamp(2, 20)),
    );
  }

  Future<McpSessionSummary> _waitForSessionSettled(
    String sessionId, {
    required Duration timeout,
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      final summary = findSession(sessionId);
      if (summary == null) {
        throw StateError('会话 $sessionId 已被关闭');
      }
      if (summary.phase == SessionPhase.connected.name ||
          summary.phase == SessionPhase.error.name ||
          summary.phase == SessionPhase.disconnected.name ||
          summary.hasPendingHostKeyPrompt ||
          summary.browserAuthUrl != null) {
        return summary;
      }
      await Future<void>.delayed(const Duration(milliseconds: 180));
    }
    final latest = findSession(sessionId);
    if (latest == null) {
      throw StateError('会话 $sessionId 已被关闭');
    }
    return latest;
  }

  @override
  Future<SftpDirListing> sftpListDir(String sessionId, {String path = ''}) {
    final item = _requireSession(sessionId);
    if (item.isLocal) {
      throw StateError('本地终端不支持 SFTP 操作');
    }
    return _controller.backend.sftpListDir(sessionId, path: path);
  }

  @override
  Future<SftpTextFile> sftpReadFile(
    String sessionId,
    String remotePath, {
    int maxBytes = 262144,
  }) {
    final item = _requireSession(sessionId);
    if (item.isLocal) {
      throw StateError('本地终端不支持 SFTP 操作');
    }
    return _controller.sftpReadText(sessionId, remotePath, maxBytes: maxBytes);
  }

  @override
  Future<int> sftpWriteFile(
    String sessionId,
    String remotePath,
    String content, {
    bool createParents = false,
  }) {
    final item = _requireSession(sessionId);
    if (item.isLocal) {
      throw StateError('本地终端不支持 SFTP 操作');
    }
    return _controller.sftpWriteText(
      sessionId,
      remotePath,
      content,
      createParents: createParents,
    );
  }
}
