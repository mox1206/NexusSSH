import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:nexus_ssh/src/models/ssh_models.dart';
import 'package:nexus_ssh/src/terminal/command_autocomplete.dart';
import 'package:nexus_ssh/src/terminal/desktop_ime_backspace_guard.dart';
import 'package:xterm3/xterm.dart';

enum SessionDrawerTab { sftp, monitor, snippets }

/// Per-session state holder and [ChangeNotifier] so session-scoped UI updates
/// (status, sudo prompt, autocomplete, drawer state) can be observed granularly.
class TerminalSessionItem extends ChangeNotifier {
  static const int maxAutoReconnectAttempts = 5;
  static const List<Duration> defaultAutoReconnectBackoff = <Duration>[
    Duration(seconds: 2),
    Duration(seconds: 4),
    Duration(seconds: 6),
    Duration(seconds: 8),
    Duration(seconds: 10),
  ];

  int connectionRevision = 0;
  int inputRevision = 0;

  TerminalSessionItem({
    required this.id,
    required this.profile,
    required this.terminal,
    required this.controller,
    required ByteConversionSink utf8ByteSink,
    DesktopImeBackspaceGuard? imeBackspaceGuard,
    this.isLocal = false,
    this.localShellProgram = '',
    this.localShellName = '',
    this.localCwd = '',
    this.workingDirectory = '',
    this.pendingLazyConnect = false,
  }) : imeBackspaceGuard = imeBackspaceGuard ?? DesktopImeBackspaceGuard(),
       localShellReady = !isLocal {
    _utf8ByteSink = utf8ByteSink;
  }

  final String id;
  final HostProfile profile;
  final Terminal terminal;
  final TerminalController controller;
  final DesktopImeBackspaceGuard imeBackspaceGuard;
  final bool isLocal;
  final String localShellProgram;
  String localShellName;
  final String localCwd;
  String workingDirectory;
  bool pendingLazyConnect;
  bool pendingLocalConnect = false;
  bool localShellReady;
  Timer? localConnectFallbackTimer;
  Timer? startupCommandFallbackTimer;
  Timer? resizeDebounceTimer;
  Timer? autoReconnectTimer;
  String? pendingStartupCommand;
  bool closeOnStartupCommandExit = false;
  bool sawStartupOutput = false;
  ({int cols, int rows, int pixelWidth, int pixelHeight})? pendingResize;
  int lastSentCols = 0;
  int lastSentRows = 0;
  late ByteConversionSink _utf8ByteSink;
  bool _disposed = false;

  SessionPhase phase = SessionPhase.connecting;
  String statusMessage = '正在建立 SSH 连接...';
  bool hasConnectedOnce = false;
  bool userDisconnectRequested = false;
  DisconnectKind? lastDisconnectKind;
  bool showReconnectBanner = false;
  bool autoReconnecting = false;
  int autoReconnectAttempt = 0;
  int autoReconnectCountdownSeconds = 0;
  bool autoReconnectExhausted = false;
  bool autoReconnectPausedForInteraction = false;
  String autoReconnectReason = '';
  String? serverFingerprint;
  String? authUsed;
  int? latencyMs;
  int lastCols = 100;
  int lastRows = 30;
  String? remoteTitle;

  // Collapsible right-hand inspector drawer state (Desktop)
  SessionDrawerTab? desktopDrawerTab;

  // Cached SFTP current directory path per session so reopening SFTP stays where you were
  String currentSftpPath = '';

  // Termius-style sudo password autofill prompt state (never auto-sends without tap)
  String? sudoPromptLabel;
  BufferLine? sudoPromptIgnoredLine;
  int? sudoPromptIgnoredMonotonicY;

  // Tailscale SSH / ZeroTrust interactive browser authentication URL banner
  String? browserAuthUrl;
  String? dismissedBrowserAuthUrl;

  // Smart command autocomplete state (local history + remote history + snippets + builtin)
  final List<String> localHistory = [];
  List<String> remoteHistory = const [];
  List<AutocompleteSuggestion> autocompleteSuggestions = const [];
  int autocompleteSelectedIndex = 0;
  bool autocompleteNavigated = false;
  int? autocompleteSuppressedLineY;
  String? autocompleteSuppressedPrefix;
  bool remoteHistoryLoaded = false;

  AutocompleteShellKind get shellKind =>
      CommandAutocompleteEngine.detectShellKind(
        isLocal: isLocal,
        shellProgram: localShellProgram,
        shellName: localShellName,
      );

  /// True while the session is hosting a full-screen or mouse-capturing TUI
  /// (alternate screen buffer or active mouse reporting). Intentionally omits
  /// transient cursor-visibility toggles (`?25l`/`?25h`), which shells such as
  /// PowerShell/PSReadLine and zsh emit during normal line redraws.
  bool get isInteractiveTuiActive =>
      terminal.buffer.isAltBuffer || terminal.mouseMode != MouseMode.none;

  String get tabTitle {
    if (remoteTitle != null && remoteTitle!.trim().isNotEmpty) {
      return remoteTitle!.trim();
    }
    if (isLocal) {
      return localShellName.isNotEmpty ? localShellName : '本地终端';
    }
    return profile.name;
  }

  void appendRawBytes(Uint8List bytes) {
    _utf8ByteSink.add(bytes);
  }

  void resetDecoder(ByteConversionSink newSink) {
    _utf8ByteSink.close();
    _utf8ByteSink = newSink;
  }

  void notifySessionChanged() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    localConnectFallbackTimer?.cancel();
    localConnectFallbackTimer = null;
    startupCommandFallbackTimer?.cancel();
    startupCommandFallbackTimer = null;
    resizeDebounceTimer?.cancel();
    resizeDebounceTimer = null;
    autoReconnectTimer?.cancel();
    autoReconnectTimer = null;
    pendingResize = null;
    _utf8ByteSink.close();
    controller.dispose();
    super.dispose();
  }
}
