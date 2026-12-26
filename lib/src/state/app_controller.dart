import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:nexus_ssh/src/desktop/desktop_context_menu_service.dart';
import 'package:nexus_ssh/src/desktop/desktop_launch_request.dart';
import 'package:nexus_ssh/src/desktop/desktop_shortcuts.dart';
import 'package:nexus_ssh/src/desktop/desktop_tray_service.dart';
import 'package:nexus_ssh/src/models/snippet_template.dart';
import 'package:nexus_ssh/src/models/ssh_models.dart';
import 'package:nexus_ssh/src/models/workspace_snapshot.dart';
import 'package:nexus_ssh/src/rust/ssh_bridge.dart';
import 'package:nexus_ssh/src/security/biometric_auth_service.dart';
import 'package:nexus_ssh/src/state/app_lock_controller.dart';
import 'package:nexus_ssh/src/state/app_update_controller.dart';
import 'package:nexus_ssh/src/state/terminal_session_item.dart';
import 'package:nexus_ssh/src/terminal/command_autocomplete.dart';
import 'package:nexus_ssh/src/terminal/desktop_ime_backspace_guard.dart';
import 'package:nexus_ssh/src/terminal/sudo_prompt_detector.dart';
import 'package:nexus_ssh/src/terminal/working_directory_tracker.dart';
import 'package:nexus_ssh/src/ui/app_theme.dart';
import 'package:nexus_ssh/src/ui/terminal_palettes.dart';
import 'package:nexus_ssh/src/update/app_update_models.dart';
import 'package:nexus_ssh/src/update/app_update_service.dart';
import 'package:xterm3/xterm.dart';

export 'package:nexus_ssh/src/state/app_lock_controller.dart';
export 'package:nexus_ssh/src/state/app_update_controller.dart';
export 'package:nexus_ssh/src/state/terminal_session_item.dart';

class AppController extends ChangeNotifier {
  AppController({
    required this.backend,
    DesktopWindowAdapter? desktopAdapter,
    DesktopContextMenuService? contextMenuService,
    BiometricAuthService? biometricService,
    AppUpdateService? updateService,
    this.autoAcceptHostKeys = false,
    this.resizeDebounceDuration = const Duration(milliseconds: 100),
    List<Duration>? autoReconnectBackoff,
    this.autoReconnectTickInterval = const Duration(seconds: 1),
    this.startupCommandFallbackDelay = const Duration(milliseconds: 4000),
  }) : _desktopAdapter = desktopAdapter ?? const NoopDesktopWindowAdapter(),
       _contextMenuService =
           contextMenuService ?? const NoopDesktopContextMenuService(),
       _autoReconnectBackoff =
           (autoReconnectBackoff == null || autoReconnectBackoff.isEmpty)
               ? TerminalSessionItem.defaultAutoReconnectBackoff
               : List<Duration>.unmodifiable(autoReconnectBackoff) {
    appLockController = AppLockController(
      backend: backend,
      biometricService: biometricService ?? const NoopBiometricAuthService(),
      onUnlocked: _activateCurrentLazySessionIfNeeded,
    );
    appLockController.addListener(notifyListeners);

    updateController = AppUpdateController(
      updateService: updateService ?? AppUpdateService(),
      onPersistPrefs: _saveDesktopPrefs,
      onRequestExit: exitApplication,
      onOpenExternalUrl: openExternalUrl,
    );
    updateController.addListener(notifyListeners);

    _outputSub = backend.outputStream.listen(_handleOutputChunk);
    _statusSub = backend.statusStream.listen(_handleStatusEvent);
    _showVirtualKeys = !kIsWeb && (Platform.isAndroid || Platform.isIOS);
  }

  final SshBackend backend;
  final DesktopWindowAdapter _desktopAdapter;
  final DesktopContextMenuService _contextMenuService;
  late final AppLockController appLockController;
  late final AppUpdateController updateController;
  final bool autoAcceptHostKeys;
  final Duration resizeDebounceDuration;
  final List<Duration> _autoReconnectBackoff;
  final Duration autoReconnectTickInterval;
  final Duration startupCommandFallbackDelay;

  int get maxAutoReconnectAttempts => _autoReconnectBackoff.length;

  DesktopShortcutConfig _shortcutConfig = DesktopShortcutConfig.defaults();
  int _searchFocusRevision = 0;
  bool _shortcutRecordingActive = false;

  late final StreamSubscription<SessionOutputChunk> _outputSub;
  late final StreamSubscription<SessionStatusEvent> _statusSub;

  String _dataDir = '';
  bool _initialized = false;
  bool _disposed = false;
  String? _initError;
  DesktopCloseBehavior _closeBehavior = DesktopCloseBehavior.ask;
  final ValueNotifier<bool> closePromptListenable = ValueNotifier<bool>(false);
  bool _sidebarCollapsed = false;
  bool _sidebarGroupsCollapsed = false;
  bool _sidebarTerminalsCollapsed = false;
  bool _sessionDrawerDocked = false;
  bool _restoreSessionsOnStartup = true;
  bool _explorerContextMenuEnabled = false;
  bool _updatingExplorerContextMenu = false;
  DesktopLaunchRequest? _pendingExternalLaunchRequest;
  Timer? _workspaceSaveDebounceTimer;
  String? _preferredLocalShellId;
  List<HostProfile> _hosts = const [];
  List<SnippetItem> _snippets = const [];
  List<LocalShellOption> _localShells = const [];
  String _searchQuery = '';
  String _selectedGroup = 'All';

  final List<TerminalSessionItem> _sessions = [];
  String? _activeSessionId;

  final List<HostKeyPromptEvent> _pendingHostKeyPrompts = [];
  final List<AuthChallenge> _challenges = [];
  AuthChallenge? get authChallenge => _challenges.firstOrNull;
  bool _foreground = true;
  ({String sessionId, String value, bool link})? remoteAction;

  void answerChallenge(AuthChallenge challenge, List<String>? answers) {
    if (!_challenges.remove(challenge)) return;
    final item = _sessions
        .where((s) => s.id == challenge.sessionId)
        .firstOrNull;
    if (item != null &&
        !_challenges.any((c) => c.sessionId == item.id) &&
        !_pendingHostKeyPrompts.any((p) => p.sessionId == item.id)) {
      item.autoReconnectPausedForInteraction = false;
    }
    final responder = backend;
    if (responder is InteractiveAuthBackend) {
      (responder as InteractiveAuthBackend).answerAuth(
        challenge.id,
        isAppLocked ? null : answers,
      );
    }
    notifyListeners();
  }

  void _requestRemoteAction(String id, String value, {required bool link}) {
    if (!_foreground ||
        isAppLocked ||
        privacyShieldActive ||
        id != activeSessionId ||
        remoteAction != null ||
        value.isEmpty ||
        value.length > (link ? 2048 : 65536)) {
      return;
    }
    final uri = link ? Uri.tryParse(value) : null;
    if (link &&
        (uri == null ||
            !['http', 'https'].contains(uri.scheme) ||
            uri.host.isEmpty ||
            uri.userInfo.isNotEmpty)) {
      return;
    }
    remoteAction = (sessionId: id, value: value, link: link);
    notifyListeners();
  }

  void resolveRemoteAction(bool allow) {
    final request = remoteAction;
    remoteAction = null;
    notifyListeners();
    if (!allow ||
        request == null ||
        !_foreground ||
        isAppLocked ||
        privacyShieldActive ||
        request.sessionId != activeSessionId) {
      return;
    }
    if (request.link) {
      unawaited(openExternalUrl(request.value));
    } else {
      unawaited(copySensitiveText(request.value));
    }
  }

  @override
  void notifyListeners() {
    if (isAppLocked || remoteAction?.sessionId != _activeSessionId) {
      remoteAction = null;
    }
    if (isAppLocked && _challenges.isNotEmpty) {
      final responder = backend;
      if (responder is InteractiveAuthBackend) {
        for (final c in _challenges) {
          (responder as InteractiveAuthBackend).answerAuth(c.id, null);
        }
      }
      _challenges.clear();
    }
    super.notifyListeners();
  }

  final Map<String, SftpTransferProgress> _sftpTransfers = {};
  final Map<String, Map<String, String>> _lastSnippetVariables = {};

  String _paletteId = NexusTerminalPalettes.all.first.id;
  double _fontSize = 14.0;
  String _terminalFontFamily = '';
  bool _showVirtualKeys = false;
  bool _autocompleteEnabled = true;
  bool _ctrlArmed = false;
  bool _altArmed = false;
  int _sessionSeq = 0;
  int _transferSeq = 0;

  WebDavConfig _webDavConfig = const WebDavConfig();
  bool _syncingWebDav = false;
  bool _pendingWebDavAutoSync = false;

  bool _clipboardAutoClearEnabled = true;
  Timer? _clipboardClearTimer;
  String? _lastCopiedSensitiveText;

  bool get initialized => _initialized;
  String? get initError => _initError;
  bool get isDesktopTraySupported => _desktopAdapter.isSupported;
  DesktopCloseBehavior get closeBehavior => _closeBehavior;
  bool get closePromptPending => closePromptListenable.value;
  bool get sidebarCollapsed => _sidebarCollapsed;
  bool get sidebarGroupsCollapsed => _sidebarGroupsCollapsed;
  bool get sidebarTerminalsCollapsed => _sidebarTerminalsCollapsed;
  bool get sessionDrawerDocked => _sessionDrawerDocked;
  bool get restoreSessionsOnStartup => _restoreSessionsOnStartup;
  bool get isExplorerContextMenuSupported => _contextMenuService.isSupported;
  String get explorerContextMenuHint => _contextMenuService.platformHint;
  bool get explorerContextMenuEnabled => _explorerContextMenuEnabled;
  bool get updatingExplorerContextMenu => _updatingExplorerContextMenu;
  AppLockConfig get appLockConfig => appLockController.config;
  BiometricCapability get biometricCapability =>
      appLockController.biometricCapability;
  bool get isAppLocked => appLockController.isLocked;
  bool get privacyShieldActive => appLockController.privacyShieldActive;
  bool get clipboardAutoClearEnabled => _clipboardAutoClearEnabled;
  bool get canUseBiometricsForUnlock =>
      appLockController.canUseBiometricsForUnlock;
  List<HostProfile> get allHosts => _hosts;
  List<SnippetItem> get snippets => _snippets;
  List<LocalShellOption> get localShells => _localShells;
  bool get isLocalTerminalSupported => _localShells.isNotEmpty;
  LocalShellOption? get preferredLocalShell {
    final pref = _preferredLocalShellId?.trim();
    if (pref != null && pref.isNotEmpty) {
      for (final sh in _localShells) {
        if (sh.id == pref || sh.program.toLowerCase() == pref.toLowerCase()) {
          return sh;
        }
      }
    }
    for (final sh in _localShells) {
      if (sh.isDefault) return sh;
    }
    return _localShells.firstOrNull;
  }

  String get searchQuery => _searchQuery;
  String get selectedGroup => _selectedGroup;
  List<TerminalSessionItem> get sessions => List.unmodifiable(_sessions);
  String? get activeSessionId => _activeSessionId;
  TerminalPalettePreset get palette => NexusTerminalPalettes.byId(_paletteId);
  double get fontSize => _fontSize;
  String get terminalFontFamily => _terminalFontFamily;
  String get effectiveTerminalFontFamily => _terminalFontFamily.trim().isEmpty
      ? NexusTheme.monospaceFontFamily
      : _terminalFontFamily.trim();
  List<String> get terminalFontFamilyFallback =>
      NexusTheme.terminalFontFallbackFor(_terminalFontFamily);
  bool get showVirtualKeys => _showVirtualKeys;
  bool get autocompleteEnabled => _autocompleteEnabled;
  bool get ctrlArmed => _ctrlArmed;
  bool get altArmed => _altArmed;
  WebDavConfig get webDavConfig => _webDavConfig;
  bool get syncingWebDav => _syncingWebDav;

  HostKeyPromptEvent? get nextHostKeyPrompt =>
      _pendingHostKeyPrompts.firstOrNull;

  List<SftpTransferProgress> transfersForSession(String sessionId) {
    return _sftpTransfers.values
        .where((t) => t.sessionId == sessionId)
        .toList();
  }

  TerminalSessionItem? get activeSession {
    final id = _activeSessionId;
    if (id == null) return null;
    for (final s in _sessions) {
      if (s.id == id) return s;
    }
    return null;
  }

  List<String> get groups {
    final set = <String>{};
    for (final h in _hosts) {
      final g = h.group.trim();
      if (g.isNotEmpty) set.add(g);
    }
    final sorted = set.toList()..sort();
    return ['All', ...sorted];
  }

  List<HostProfile> get filteredHosts {
    final q = _searchQuery.trim().toLowerCase();
    return _hosts.where((h) {
      if (_selectedGroup != 'All' && h.group != _selectedGroup) {
        return false;
      }
      if (q.isEmpty) return true;
      return h.name.toLowerCase().contains(q) ||
          h.host.toLowerCase().contains(q) ||
          h.username.toLowerCase().contains(q) ||
          h.group.toLowerCase().contains(q);
    }).toList();
  }

  Future<void> initialize(
    String dataDir, {
    String? initialLocalCwd,
    DesktopLaunchRequest? initialLaunchRequest,
  }) async {
    _dataDir = dataDir;
    _loadDesktopPrefs();
    _contextMenuService.setExternalOpenLocalHandler(
      handleExternalOpenLocalTerminal,
    );
    _contextMenuService.setExternalLaunchHandler(handleExternalLaunchRequest);
    final cleanedInitialCwd = initialLocalCwd != null
        ? DesktopContextMenuService.sanitizeLaunchDirectory(initialLocalCwd)
        : null;
    final effectiveLaunch =
        initialLaunchRequest ??
        (cleanedInitialCwd != null
            ? DesktopLaunchRequest(openLocal: true, cwd: cleanedInitialCwd)
            : null);
    try {
      _hosts = await backend.init(dataDir);
      _snippets = await backend.listSnippets();
      _webDavConfig = await backend.getWebDavConfig();
      await appLockController.initialize();
      try {
        _localShells = await backend.listLocalShells();
      } catch (_) {
        _localShells = const [];
      }
      if (_contextMenuService.isSupported) {
        try {
          _explorerContextMenuEnabled = await _contextMenuService.isEnabled();
          if (_explorerContextMenuEnabled) {
            // Keep registered executable path fresh if the portable app folder was moved
            unawaited(
              _contextMenuService.setEnabled(true).catchError((_) => true),
            );
          }
        } catch (_) {
          _explorerContextMenuEnabled = false;
        }
      }
      _initError = null;
      if (_restoreSessionsOnStartup) {
        _restoreSavedWorkspaceSessions(
          autoConnectFirst: effectiveLaunch == null,
        );
      }
      if (effectiveLaunch != null) {
        if (isAppLocked) {
          _pendingExternalLaunchRequest = effectiveLaunch;
        } else {
          try {
            await _executeLaunchRequest(effectiveLaunch);
          } catch (_) {}
        }
      }
      if (_webDavConfig.isConfigured && _webDavConfig.autoSync) {
        unawaited(_triggerBackgroundAutoSync(isStartup: true));
      }
    } catch (e) {
      _initError = e.toString();
    } finally {
      _initialized = true;
      notifyListeners();
    }
  }

  /// Handles an external desktop launch request (e.g. File Explorer right-click
  /// menu) to open a local terminal tab directly in [rawCwd].
  void handleExternalOpenLocalTerminal(String rawCwd) {
    final cleaned = DesktopContextMenuService.sanitizeLaunchDirectory(rawCwd);
    if (cleaned == null || cleaned.isEmpty) return;
    handleExternalLaunchRequest(
      DesktopLaunchRequest(openLocal: true, cwd: cleaned),
    );
  }

  /// Handles a structured CLI launch request from either a cold start or a
  /// warm single-instance activation (e.g. `nexus-ssh -H prod -- /test/run.sh`).
  void handleExternalLaunchRequest(DesktopLaunchRequest request) {
    if (_disposed || !_initialized || _initError != null) {
      return;
    }
    if (!request.isValidTarget) return;
    appLockController.checkAutoLockOnResume();
    if (isAppLocked) {
      _pendingExternalLaunchRequest = request;
      notifyListeners();
      return;
    }
    unawaited(_executeLaunchRequest(request));
  }

  String? _resolveLaunchCommand(
    DesktopLaunchRequest request, {
    required AutocompleteShellKind shellKind,
  }) {
    final explicit = request.formatCommandForShell(shellKind)?.trim();
    if (explicit != null && explicit.isNotEmpty) {
      return explicit;
    }
    final snippetQuery = request.snippet?.trim();
    if (snippetQuery == null || snippetQuery.isEmpty) return null;
    final lower = snippetQuery.toLowerCase();
    SnippetItem? matched;
    for (final s in _snippets) {
      if (s.id == snippetQuery || s.title == snippetQuery) {
        matched = s;
        break;
      }
    }
    matched ??= _snippets
        .where((s) => s.title.toLowerCase() == lower)
        .firstOrNull;
    if (matched == null) return null;
    final cmd = matched.command.trim();
    if (cmd.isEmpty || SnippetTemplate.hasVariables(cmd)) {
      return null;
    }
    return cmd;
  }

  LocalShellOption? _resolveLocalShellSelector(String? selector) {
    final raw = selector?.trim();
    if (raw == null || raw.isEmpty) return null;
    final lower = raw.toLowerCase();
    for (final sh in _localShells) {
      if (sh.id.toLowerCase() == lower ||
          sh.name.toLowerCase() == lower ||
          sh.program.toLowerCase() == lower) {
        return sh;
      }
    }
    for (final sh in _localShells) {
      if (sh.name.toLowerCase().contains(lower) ||
          sh.program.toLowerCase().endsWith(lower)) {
        return sh;
      }
    }
    return null;
  }

  Future<HostProfile?> _resolveLaunchHostProfile(String rawHost) async {
    final query = rawHost.trim();
    if (query.isEmpty) return null;
    final lower = query.toLowerCase();

    // 1. Exact ID or exact name
    for (final h in _hosts) {
      if (h.id == query || h.name == query) return h;
    }
    // 2. Case-insensitive name or addressLabel (`user@host:port`)
    for (final h in _hosts) {
      if (h.name.toLowerCase() == lower ||
          h.addressLabel.toLowerCase() == lower ||
          '${h.username}@${h.host}'.toLowerCase() == lower ||
          h.host.toLowerCase() == lower) {
        return h;
      }
    }
    // 3. Fallback to quick-connect expression (`user@host[:port]`, `ssh ...`)
    try {
      final target = await parseQuickConnect(query);
      for (final h in _hosts) {
        if (h.host.toLowerCase() == target.host.toLowerCase() &&
            h.port == target.port &&
            h.username.toLowerCase() == target.username.toLowerCase()) {
          return h;
        }
      }
      return HostProfile(
        id: 'cli_${DateTime.now().millisecondsSinceEpoch}',
        name: '${target.username}@${target.host}',
        host: target.host,
        port: target.port,
        username: target.username,
      );
    } catch (_) {
      return null;
    }
  }

  Future<String?> _executeLaunchRequest(DesktopLaunchRequest request) async {
    if (_disposed) return null;

    if (request.openLocal) {
      if (!isLocalTerminalSupported) return null;
      final shell = _resolveLocalShellSelector(request.shell);
      final chosen = shell ?? preferredLocalShell;
      final localKind = CommandAutocompleteEngine.detectShellKind(
        isLocal: true,
        shellProgram: chosen?.program ?? '',
        shellName: chosen?.name ?? '',
      );
      final startupCmd = _resolveLaunchCommand(request, shellKind: localKind);
      return openLocalSession(
        shell: shell,
        cwd: request.cwd ?? '',
        startupCommand: startupCmd,
        closeOnStartupCommandExit: request.closeOnExit && startupCmd != null,
      );
    }

    final rawHost = request.host?.trim();
    if (rawHost == null || rawHost.isEmpty) return null;
    final profile = await _resolveLaunchHostProfile(rawHost);
    if (profile == null || _disposed) return null;

    final startupCmd = _resolveLaunchCommand(
      request,
      shellKind: AutocompleteShellKind.linuxPosix,
    );
    final normalizedCwd = request.cwd != null
        ? (WorkingDirectoryTracker.normalizeRemoteSftpPath(request.cwd!) ?? '')
        : '';
    return openSession(
      profile,
      initialCwd: normalizedCwd == '~' ? '' : normalizedCwd,
      startupCommand: startupCmd,
      closeOnStartupCommandExit: request.closeOnExit && startupCmd != null,
    );
  }

  Future<String?> setExplorerContextMenuEnabled(bool enabled) async {
    if (!_contextMenuService.isSupported || _updatingExplorerContextMenu) {
      return null;
    }
    _updatingExplorerContextMenu = true;
    notifyListeners();
    try {
      final result = await _contextMenuService.setEnabled(enabled);
      if (_disposed) return null;
      _explorerContextMenuEnabled = result;
      return null;
    } catch (e) {
      return e.toString();
    } finally {
      if (!_disposed) {
        _updatingExplorerContextMenu = false;
        notifyListeners();
      }
    }
  }

  void initDesktopTray() {
    if (!_desktopAdapter.isSupported) return;
    _desktopAdapter.initialize(
      onCloseRequested: handleDesktopCloseRequest,
      onTrayShow: () {
        onAppLifecycleChanged(AppLifecycleState.resumed);
        _desktopAdapter.showAndFocusWindow();
      },
      onTrayExit: exitApplication,
    );
  }

  // --- App Lock, Biometrics & Privacy Shield ---

  void onAppLifecycleChanged(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground && remoteAction != null) resolveRemoteAction(false);
    appLockController.onAppLifecycleChanged(state);
  }

  void lockNow() => appLockController.lockNow();

  Future<bool> unlockWithPasscode(String passcode) =>
      appLockController.unlockWithPasscode(passcode);

  Future<BiometricAuthOutcome> unlockWithBiometrics({
    String reason = '验证身份以解锁 Nexus SSH',
  }) => appLockController.unlockWithBiometrics(reason: reason);

  Future<BiometricAuthOutcome> verifyBiometricsForSensitiveAction(
    String reason,
  ) => appLockController.verifyBiometricsForSensitiveAction(reason);

  Future<AppLockConfig> enableOrChangeAppLock({
    required String passcode,
    required bool biometricsEnabled,
    required bool lockOnStartup,
    required int autoLockMinutes,
  }) => appLockController.enableOrChangeAppLock(
    passcode: passcode,
    biometricsEnabled: biometricsEnabled,
    lockOnStartup: lockOnStartup,
    autoLockMinutes: autoLockMinutes,
  );

  Future<AppLockConfig> updateAppLockSettings({
    required bool biometricsEnabled,
    required bool lockOnStartup,
    required int autoLockMinutes,
  }) => appLockController.updateSettings(
    biometricsEnabled: biometricsEnabled,
    lockOnStartup: lockOnStartup,
    autoLockMinutes: autoLockMinutes,
  );

  Future<AppLockConfig> disableAppLock({
    String currentPasscode = '',
    bool bypassVerified = false,
  }) => appLockController.disable(
    currentPasscode: currentPasscode,
    bypassVerified: bypassVerified,
  );

  void handleDesktopCloseRequest() {
    switch (_closeBehavior) {
      case DesktopCloseBehavior.minimizeToTray:
        minimizeToTray();
      case DesktopCloseBehavior.exit:
        exitApplication();
      case DesktopCloseBehavior.ask:
        if (!closePromptListenable.value) {
          closePromptListenable.value = true;
          notifyListeners();
        }
    }
  }

  void resolveClosePrompt({
    required DesktopCloseBehavior action,
    required bool remember,
  }) {
    if (!closePromptListenable.value) return;
    if (remember) setCloseBehavior(action);
    switch (action) {
      case DesktopCloseBehavior.minimizeToTray:
        closePromptListenable.value = false;
        minimizeToTray();
        notifyListeners();
      case DesktopCloseBehavior.exit:
        exitApplication();
      case DesktopCloseBehavior.ask:
        cancelClosePrompt();
    }
  }

  void cancelClosePrompt() {
    if (!closePromptListenable.value) return;
    closePromptListenable.value = false;
    notifyListeners();
  }

  void setCloseBehavior(DesktopCloseBehavior behavior) {
    _closeBehavior = behavior;
    _saveDesktopPrefs();
    notifyListeners();
  }

  void setSidebarCollapsed(bool collapsed) {
    if (_sidebarCollapsed == collapsed) return;
    _sidebarCollapsed = collapsed;
    _saveDesktopPrefs();
    notifyListeners();
  }

  void toggleSidebarCollapsed() => setSidebarCollapsed(!_sidebarCollapsed);

  void toggleSidebarGroupsCollapsed() {
    _sidebarGroupsCollapsed = !_sidebarGroupsCollapsed;
    _saveDesktopPrefs();
    notifyListeners();
  }

  void toggleSidebarTerminalsCollapsed() {
    _sidebarTerminalsCollapsed = !_sidebarTerminalsCollapsed;
    _saveDesktopPrefs();
    notifyListeners();
  }

  void setSessionDrawerDocked(bool docked) {
    if (_sessionDrawerDocked == docked) return;
    _sessionDrawerDocked = docked;
    _saveDesktopPrefs();
    notifyListeners();
  }

  void toggleSessionDrawerDocked() =>
      setSessionDrawerDocked(!_sessionDrawerDocked);

  void setClipboardAutoClearEnabled(bool enabled) {
    if (_clipboardAutoClearEnabled == enabled) return;
    _clipboardAutoClearEnabled = enabled;
    if (!enabled) {
      _clipboardClearTimer?.cancel();
      _clipboardClearTimer = null;
      _lastCopiedSensitiveText = null;
    }
    _saveDesktopPrefs();
    notifyListeners();
  }

  /// Copies [text] to the system clipboard and, when [clipboardAutoClearEnabled]
  /// is enabled, automatically clears the clipboard after [clearAfter] only if
  /// the clipboard still holds the exact copied text.
  Future<void> copySensitiveText(
    String text, {
    Duration clearAfter = const Duration(seconds: 30),
  }) async {
    await Clipboard.setData(ClipboardData(text: text));
    _clipboardClearTimer?.cancel();
    _clipboardClearTimer = null;
    if (!_clipboardAutoClearEnabled || text.isEmpty) {
      _lastCopiedSensitiveText = null;
      return;
    }
    _lastCopiedSensitiveText = text;
    _clipboardClearTimer = Timer(clearAfter, () async {
      final expected = _lastCopiedSensitiveText;
      _lastCopiedSensitiveText = null;
      if (expected == null) return;
      try {
        final current = await Clipboard.getData(Clipboard.kTextPlain);
        if (current?.text == expected) {
          await Clipboard.setData(const ClipboardData(text: ''));
        }
      } catch (_) {}
    });
  }

  void minimizeToTray() {
    _foreground = false;
    if (remoteAction != null) resolveRemoteAction(false);
    appLockController.enterBackground();
    _desktopAdapter.hideToTray();
  }

  final List<VoidCallback> _shutdownHooks = [];

  void addShutdownHook(VoidCallback hook) {
    if (!_shutdownHooks.contains(hook)) {
      _shutdownHooks.add(hook);
    }
  }

  void removeShutdownHook(VoidCallback hook) {
    _shutdownHooks.remove(hook);
  }

  void exitApplication() {
    closePromptListenable.value = false;
    saveWorkspaceSnapshotNow();
    for (final hook in List<VoidCallback>.from(_shutdownHooks)) {
      try {
        hook();
      } catch (_) {}
    }
    backend.prepareShutdown();
    _desktopAdapter.exitApp();
  }

  void setRestoreSessionsOnStartup(bool value) {
    if (_restoreSessionsOnStartup == value) return;
    _restoreSessionsOnStartup = value;
    _saveDesktopPrefs();
    if (!value) {
      _clearWorkspaceSnapshotFile();
    } else {
      saveWorkspaceSnapshotNow();
    }
    notifyListeners();
  }

  File? get _desktopPrefsFile {
    if (_dataDir.trim().isEmpty) return null;
    return File('$_dataDir${Platform.pathSeparator}desktop_prefs_v1.json');
  }

  File? get _workspaceSnapshotFile {
    if (_dataDir.trim().isEmpty) return null;
    return File('$_dataDir${Platform.pathSeparator}workspace_sessions_v1.json');
  }

  void _clearWorkspaceSnapshotFile() {
    _workspaceSaveDebounceTimer?.cancel();
    _workspaceSaveDebounceTimer = null;
    final file = _workspaceSnapshotFile;
    if (file == null) return;
    try {
      if (file.existsSync()) {
        file.deleteSync();
      }
    } catch (_) {}
  }

  void _scheduleWorkspaceSnapshotSave() {
    if (!_restoreSessionsOnStartup || _workspaceSnapshotFile == null) return;
    _workspaceSaveDebounceTimer?.cancel();
    _workspaceSaveDebounceTimer = Timer(
      const Duration(milliseconds: 500),
      saveWorkspaceSnapshotNow,
    );
  }

  void saveWorkspaceSnapshotNow() {
    _workspaceSaveDebounceTimer?.cancel();
    _workspaceSaveDebounceTimer = null;
    if (!_restoreSessionsOnStartup) return;
    final file = _workspaceSnapshotFile;
    if (file == null) return;
    try {
      final entries = <SavedSessionSnapshot>[];
      for (final s in _sessions) {
        if (s.isLocal) {
          final cwd = s.workingDirectory.isNotEmpty
              ? s.workingDirectory
              : s.localCwd;
          entries.add(
            SavedSessionSnapshot(
              kind: SavedSessionKind.local,
              localShellProgram: s.localShellProgram,
              localShellName: s.localShellName,
              workingDirectory: cwd,
            ),
          );
        } else if (s.profile.id.trim().isNotEmpty &&
            findHostById(s.profile.id) != null) {
          entries.add(
            SavedSessionSnapshot(
              kind: SavedSessionKind.ssh,
              hostId: s.profile.id,
              workingDirectory: s.workingDirectory,
            ),
          );
        }
      }
      if (!file.parent.existsSync()) {
        file.parent.createSync(recursive: true);
      }
      final snapshot = WorkspaceSessionSnapshot(sessions: entries);
      file.writeAsStringSync(jsonEncode(snapshot.toJson()));
    } catch (_) {}
  }

  void _restoreSavedWorkspaceSessions({bool autoConnectFirst = true}) {
    final file = _workspaceSnapshotFile;
    if (file == null || !file.existsSync()) return;
    try {
      final raw = jsonDecode(file.readAsStringSync());
      final snapshot = WorkspaceSessionSnapshot.fromJson(raw);
      if (snapshot.sessions.isEmpty) return;

      for (final saved in snapshot.sessions) {
        if (saved.kind == SavedSessionKind.ssh) {
          final host = findHostById(saved.hostId);
          if (host == null) continue;
          final item = _createSshSessionItem(
            profile: host,
            initialWorkingDirectory: saved.workingDirectory,
            pendingLazyConnect: true,
          );
          _sessions.add(item);
        } else if (saved.kind == SavedSessionKind.local &&
            isLocalTerminalSupported) {
          LocalShellOption? matchedShell;
          if (saved.localShellProgram.isNotEmpty) {
            matchedShell = _localShells
                .where(
                  (sh) =>
                      sh.program.toLowerCase() ==
                      saved.localShellProgram.toLowerCase(),
                )
                .firstOrNull;
          }
          if (matchedShell == null && saved.localShellName.isNotEmpty) {
            matchedShell = _localShells
                .where((sh) => sh.name == saved.localShellName)
                .firstOrNull;
          }
          final item = _createLocalSessionItem(
            shellProgram:
                matchedShell?.program ??
                (saved.localShellProgram.isNotEmpty
                    ? saved.localShellProgram
                    : (preferredLocalShell?.program ?? '')),
            shellName:
                matchedShell?.name ??
                (saved.localShellName.isNotEmpty
                    ? saved.localShellName
                    : (preferredLocalShell?.name ?? '本地终端')),
            cwd: saved.workingDirectory,
            pendingLazyConnect: true,
          );
          _sessions.add(item);
        }
      }

      if (_sessions.isNotEmpty) {
        // Always focus the first restored tab; connect immediately unless App Lock
        // is active or an explicit external local-terminal launch takes precedence.
        _activeSessionId = _sessions.first.id;
        if (autoConnectFirst && !isAppLocked) {
          unawaited(_activateLazySessionIfNeeded(_sessions.first));
        }
      }
    } catch (_) {}
  }

  void _activateCurrentLazySessionIfNeeded() {
    if (isAppLocked) return;
    if (_pendingExternalLaunchRequest != null) {
      final req = _pendingExternalLaunchRequest!;
      _pendingExternalLaunchRequest = null;
      unawaited(_executeLaunchRequest(req));
      return;
    }
    final active = activeSession;
    if (active != null && active.pendingLazyConnect) {
      unawaited(_activateLazySessionIfNeeded(active));
    }
  }

  void _loadDesktopPrefs() {
    final file = _desktopPrefsFile;
    if (file == null || !file.existsSync()) return;
    try {
      final raw = jsonDecode(file.readAsStringSync());
      if (raw is Map<String, dynamic>) {
        _closeBehavior = DesktopCloseBehavior.fromStorage(
          raw['close_behavior'] as String?,
        );
        if (raw['clipboard_auto_clear'] is bool) {
          _clipboardAutoClearEnabled = raw['clipboard_auto_clear'] as bool;
        }
        if (raw['sidebar_collapsed'] is bool) {
          _sidebarCollapsed = raw['sidebar_collapsed'] as bool;
        }
        if (raw['sidebar_groups_collapsed'] is bool) {
          _sidebarGroupsCollapsed = raw['sidebar_groups_collapsed'] as bool;
        }
        if (raw['sidebar_terminals_collapsed'] is bool) {
          _sidebarTerminalsCollapsed =
              raw['sidebar_terminals_collapsed'] as bool;
        }
        if (raw['session_drawer_docked'] is bool) {
          _sessionDrawerDocked = raw['session_drawer_docked'] as bool;
        }
        if (raw['restore_sessions_on_startup'] is bool) {
          _restoreSessionsOnStartup =
              raw['restore_sessions_on_startup'] as bool;
        }
        if (raw['preferred_local_shell_id'] is String &&
            (raw['preferred_local_shell_id'] as String).trim().isNotEmpty) {
          _preferredLocalShellId = (raw['preferred_local_shell_id'] as String)
              .trim();
        }
        if (raw['terminal_palette_id'] is String &&
            (raw['terminal_palette_id'] as String).trim().isNotEmpty) {
          _paletteId = (raw['terminal_palette_id'] as String).trim();
        }
        if (raw['terminal_font_size'] is num) {
          _fontSize = (raw['terminal_font_size'] as num).toDouble().clamp(
            10.0,
            26.0,
          );
        }
        if (raw['terminal_font_family'] is String) {
          _terminalFontFamily = (raw['terminal_font_family'] as String).trim();
        }
        final savedIgnoredVersion = raw['ignored_update_version'] is String
            ? (raw['ignored_update_version'] as String).trim()
            : '';
        final savedMirrorPrefix = raw['update_mirror_prefix'] is String
            ? (raw['update_mirror_prefix'] as String).trim()
            : '';
        updateController.restorePreferences(
          ignoredVersion: savedIgnoredVersion,
          mirrorPrefix: savedMirrorPrefix,
        );
        if (raw['shortcuts'] is Map) {
          _shortcutConfig = DesktopShortcutConfig.fromJson(raw['shortcuts']);
        }
      }
    } catch (_) {}
  }

  void _saveDesktopPrefs() {
    final file = _desktopPrefsFile;
    if (file == null) return;
    try {
      if (!file.parent.existsSync()) {
        file.parent.createSync(recursive: true);
      }
      file.writeAsStringSync(
        jsonEncode({
          'close_behavior': _closeBehavior.storageValue,
          'clipboard_auto_clear': _clipboardAutoClearEnabled,
          'sidebar_collapsed': _sidebarCollapsed,
          'sidebar_groups_collapsed': _sidebarGroupsCollapsed,
          'sidebar_terminals_collapsed': _sidebarTerminalsCollapsed,
          'session_drawer_docked': _sessionDrawerDocked,
          'restore_sessions_on_startup': _restoreSessionsOnStartup,
          if (_preferredLocalShellId != null &&
              _preferredLocalShellId!.isNotEmpty)
            'preferred_local_shell_id': _preferredLocalShellId,
          'terminal_palette_id': _paletteId,
          'terminal_font_size': _fontSize,
          if (_terminalFontFamily.isNotEmpty)
            'terminal_font_family': _terminalFontFamily,
          if (updateController.state.ignoredVersion.isNotEmpty)
            'ignored_update_version': updateController.state.ignoredVersion,
          if (updateController.state.mirrorPrefix.isNotEmpty)
            'update_mirror_prefix': updateController.state.mirrorPrefix,
          'shortcuts': _shortcutConfig.toJson(),
        }),
      );
    } catch (_) {}
  }

  // --- Desktop Keyboard Shortcuts ---

  DesktopShortcutConfig get shortcutConfig => _shortcutConfig;
  int get searchFocusRevision => _searchFocusRevision;
  bool get shortcutRecordingActive => _shortcutRecordingActive;

  void setShortcutRecordingActive(bool active) {
    if (_shortcutRecordingActive == active) return;
    _shortcutRecordingActive = active;
  }

  void setShortcutPreset(ShortcutPreset preset) {
    final base = DesktopShortcutConfig.defaults(preset: preset);
    _shortcutConfig = base.copyWith(
      smartCtrlCCopy: _shortcutConfig.smartCtrlCCopy,
      rightClickQuickPaste: _shortcutConfig.rightClickQuickPaste,
    );
    _saveDesktopPrefs();
    notifyListeners();
  }

  void setShortcutBinding(
    ShortcutAction action,
    ShortcutBinding? binding, {
    bool clearConflicting = true,
  }) {
    final updated = Map<ShortcutAction, ShortcutBinding?>.from(
      _shortcutConfig.bindings,
    );
    if (binding != null && clearConflicting) {
      for (final entry in _shortcutConfig.bindings.entries) {
        if (entry.key != action && entry.value == binding) {
          updated[entry.key] = null;
        }
      }
    }
    updated[action] = binding;
    _shortcutConfig = _shortcutConfig.copyWith(
      bindings: Map.unmodifiable(updated),
    );
    _saveDesktopPrefs();
    notifyListeners();
  }

  void resetShortcuts() {
    _shortcutConfig = DesktopShortcutConfig.defaults(
      preset: _shortcutConfig.preset,
    );
    _saveDesktopPrefs();
    notifyListeners();
  }

  void setSmartCtrlCCopy(bool enabled) {
    if (_shortcutConfig.smartCtrlCCopy == enabled) return;
    _shortcutConfig = _shortcutConfig.copyWith(smartCtrlCCopy: enabled);
    _saveDesktopPrefs();
    notifyListeners();
  }

  void setRightClickQuickPaste(bool enabled) {
    if (_shortcutConfig.rightClickQuickPaste == enabled) return;
    _shortcutConfig = _shortcutConfig.copyWith(rightClickQuickPaste: enabled);
    _saveDesktopPrefs();
    notifyListeners();
  }

  void requestSearchFocus() {
    _activeSessionId = null;
    _searchFocusRevision++;
    notifyListeners();
  }

  void selectNextSession() {
    if (_sessions.isEmpty) return;
    final idx = _sessions.indexWhere((s) => s.id == _activeSessionId);
    final nextIdx = idx < 0 ? 0 : (idx + 1) % _sessions.length;
    selectSession(_sessions[nextIdx].id);
  }

  void selectPreviousSession() {
    if (_sessions.isEmpty) return;
    final idx = _sessions.indexWhere((s) => s.id == _activeSessionId);
    final prevIdx = idx < 0
        ? _sessions.length - 1
        : (idx - 1 + _sessions.length) % _sessions.length;
    selectSession(_sessions[prevIdx].id);
  }

  void selectSessionByIndex(int index) {
    if (index < 0 || index >= _sessions.length) return;
    selectSession(_sessions[index].id);
  }

  // --- App Auto-Update ---

  UpdateState get updateState => updateController.state;
  bool get hasUnignoredUpdate => updateController.hasUnignoredUpdate;
  bool get supportsInAppUpdateInstall => updateController.supportsInAppInstall;

  void scheduleStartupUpdateCheck({
    Duration delay = const Duration(seconds: 3),
  }) => updateController.scheduleStartupCheck(delay: delay);

  Future<void> checkForUpdates({bool silent = false}) =>
      updateController.checkForUpdates(silent: silent);

  Future<void> downloadAvailableUpdate() =>
      updateController.downloadAvailableUpdate();

  Future<String?> installDownloadedUpdate() =>
      updateController.installDownloadedUpdate();

  void ignoreAvailableUpdate() => updateController.ignoreAvailableUpdate();

  void setUpdateMirrorPrefix(String prefix) =>
      updateController.setMirrorPrefix(prefix);

  Future<bool> openUpdateReleasePage() => updateController.openReleasePage();

  Future<void> refreshHosts() async {
    _hosts = await backend.listHosts();
    if (_disposed) return;
    notifyListeners();
  }

  HostProfile? findHostById(String? hostId) {
    final trimmed = hostId?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    for (final h in _hosts) {
      if (h.id == trimmed) return h;
    }
    return null;
  }

  /// Resolves the ordered ProxyJump chain from outermost bastion to immediate
  /// jump host (excluding [profile] itself). Cycle-safe.
  List<HostProfile> resolveProxyJumpChain(HostProfile profile) {
    final first = profile.jumpHostId?.trim();
    if (first == null || first.isEmpty) return const [];
    final visited = <String>{
      if (profile.id.trim().isNotEmpty) profile.id.trim(),
    };
    final reversed = <HostProfile>[];
    String? cursor = first;
    while (cursor != null && cursor.isNotEmpty && reversed.length < 5) {
      if (!visited.add(cursor)) break;
      final hop = findHostById(cursor);
      if (hop == null) break;
      reversed.add(hop);
      cursor = hop.jumpHostId?.trim();
    }
    return reversed.reversed.toList();
  }

  /// Returns saved hosts that can safely act as a ProxyJump host for [selfId]
  /// without creating self-references or routing loops.
  List<HostProfile> eligibleProxyJumpHostsFor(String selfId) {
    final trimmedSelf = selfId.trim();
    final eligible = <HostProfile>[];
    for (final candidate in _hosts) {
      if (candidate.id.isEmpty) continue;
      if (trimmedSelf.isNotEmpty && candidate.id == trimmedSelf) continue;
      if (trimmedSelf.isNotEmpty) {
        final chain = resolveProxyJumpChain(candidate);
        if (chain.any((h) => h.id == trimmedSelf)) continue;
        if (chain.length >= 4) continue;
      }
      eligible.add(candidate);
    }
    return eligible;
  }

  Future<void> refreshSnippets() async {
    _snippets = await backend.listSnippets();
    notifyListeners();
  }

  void setSearchQuery(String query) {
    if (_searchQuery == query) return;
    _searchQuery = query;
    notifyListeners();
  }

  void setSelectedGroup(String group) {
    if (_selectedGroup == group) return;
    _selectedGroup = group;
    notifyListeners();
  }

  void showHostsVault() {
    if (_activeSessionId == null) return;
    _activeSessionId = null;
    notifyListeners();
  }

  void selectSession(String sessionId) {
    final target = _sessions.where((s) => s.id == sessionId).firstOrNull;
    if (target == null) return;
    final changed = _activeSessionId != sessionId;
    _activeSessionId = sessionId;
    if (!isAppLocked && target.pendingLazyConnect) {
      unawaited(_activateLazySessionIfNeeded(target));
      return;
    }
    if (changed) {
      notifyListeners();
    }
  }

  void toggleSessionDrawer(String sessionId, SessionDrawerTab tab) {
    final item = _sessions.where((s) => s.id == sessionId).firstOrNull;
    if (item == null) return;
    if (item.desktopDrawerTab == tab) {
      item.desktopDrawerTab = null;
    } else {
      item.desktopDrawerTab = tab;
    }
    notifyListeners();
  }

  void closeSessionDrawer(String sessionId) {
    final item = _sessions.where((s) => s.id == sessionId).firstOrNull;
    if (item == null || item.desktopDrawerTab == null) return;
    item.desktopDrawerTab = null;
    notifyListeners();
  }

  void setPalette(String id) {
    _paletteId = id;
    _saveDesktopPrefs();
    notifyListeners();
  }

  void setTerminalFontFamily(String family) {
    final cleaned = family.trim();
    if (_terminalFontFamily == cleaned) return;
    _terminalFontFamily = cleaned;
    _saveDesktopPrefs();
    notifyListeners();
  }

  void adjustFontSize(double delta) {
    _fontSize = (_fontSize + delta).clamp(10.0, 26.0);
    _saveDesktopPrefs();
    notifyListeners();
  }

  void resetFontSize() {
    if (_fontSize == 14.0) return;
    _fontSize = 14.0;
    _saveDesktopPrefs();
    notifyListeners();
  }

  void toggleVirtualKeys() {
    _showVirtualKeys = !_showVirtualKeys;
    notifyListeners();
  }

  void toggleAutocomplete() {
    _autocompleteEnabled = !_autocompleteEnabled;
    if (!_autocompleteEnabled) {
      for (final s in _sessions) {
        s.autocompleteSuggestions = const [];
      }
    } else {
      for (final s in _sessions) {
        _refreshAutocompleteSuggestions(s, notify: false);
      }
    }
    notifyListeners();
  }

  void toggleCtrlArmed() {
    _ctrlArmed = !_ctrlArmed;
    notifyListeners();
  }

  void toggleAltArmed() {
    _altArmed = !_altArmed;
    notifyListeners();
  }

  Future<HostProfile> saveHost(HostProfile profile) async {
    final saved = await backend.upsertHost(profile);
    await refreshHosts();
    if (_webDavConfig.isConfigured && _webDavConfig.autoSync) {
      unawaited(_triggerBackgroundAutoSync(isStartup: false));
    }
    return saved;
  }

  Future<void> removeHost(String hostId) async {
    await backend.deleteHost(hostId);
    await refreshHosts();
    if (_selectedGroup != 'All' && !groups.contains(_selectedGroup)) {
      _selectedGroup = 'All';
      notifyListeners();
    }
    // Intentionally do NOT auto-sync deletions to cloud so a local removal
    // never silently wipes cloud backups when the user intends to re-pull.
  }

  // --- Snippets Actions ---

  Future<SnippetItem> saveSnippet(SnippetItem snippet) async {
    final saved = await backend.upsertSnippet(snippet);
    await refreshSnippets();
    if (_webDavConfig.isConfigured && _webDavConfig.autoSync) {
      unawaited(_triggerBackgroundAutoSync(isStartup: false));
    }
    return saved;
  }

  Future<void> removeSnippet(String snippetId) async {
    await backend.deleteSnippet(snippetId);
    await refreshSnippets();
    // Intentionally do NOT auto-sync deletions to cloud.
  }

  void executeSnippetInSession(String sessionId, SnippetItem snippet) {
    executeCommandInSession(
      sessionId,
      snippet.command,
      autoEnter: snippet.autoEnter,
    );
  }

  void executeCommandInSession(
    String sessionId,
    String command, {
    bool autoEnter = true,
  }) {
    final payload = autoEnter ? '$command\r' : command;
    final receiver = _sessions.where((s) => s.id == sessionId).firstOrNull;
    if (receiver != null) receiver.inputRevision++;
    backend.writeSession(sessionId, Uint8List.fromList(utf8.encode(payload)));
  }

  Map<String, String> getLastSnippetVariables(String snippetId) {
    return Map<String, String>.from(
      _lastSnippetVariables[snippetId] ?? const {},
    );
  }

  void rememberSnippetVariables(String snippetId, Map<String, String> values) {
    if (snippetId.isEmpty) return;
    _lastSnippetVariables[snippetId] = Map<String, String>.from(values);
  }

  // --- Known Hosts (TOFU) ---

  Future<void> respondHostKeyPrompt(
    String requestId, {
    required bool accept,
    bool persist = true,
  }) async {
    final removed = _pendingHostKeyPrompts
        .where((p) => p.requestId == requestId)
        .firstOrNull;
    _pendingHostKeyPrompts.removeWhere((p) => p.requestId == requestId);
    if (removed != null) {
      final item = _sessions
          .where((s) => s.id == removed.sessionId)
          .firstOrNull;
      if (item != null &&
          !_pendingHostKeyPrompts.any((p) => p.sessionId == item.id) &&
          !_challenges.any((c) => c.sessionId == item.id)) {
        item.autoReconnectPausedForInteraction = false;
      }
    }
    notifyListeners();
    try {
      await backend.respondHostKey(
        requestId: requestId,
        accept: accept,
        persist: persist,
      );
    } catch (error) {
      final item = activeSession;
      if (item != null) {
        _writeBannerLine(item.terminal, '无法保存主机指纹，已取消连接：$error');
      }
    }
  }

  Future<List<KnownHostEntry>> listKnownHosts() => backend.listKnownHosts();
  Future<bool> deleteKnownHost(String hostKey) =>
      backend.deleteKnownHost(hostKey);

  // --- SFTP & Server Telemetry ---

  /// Resolves the initial remote directory when opening the SFTP panel so SFTP
  /// opens directly at the active terminal's current working directory.
  String resolveInitialSftpPathForSession(String sessionId) {
    final item = _sessions.where((s) => s.id == sessionId).firstOrNull;
    if (item == null || item.isLocal) return '';
    return WorkingDirectoryTracker.normalizeRemoteSftpPath(
          item.workingDirectory,
        ) ??
        '';
  }

  Future<SftpDirListing> sftpListDir(
    String sessionId, {
    String path = '',
  }) async {
    final listing = await backend.sftpListDir(sessionId, path: path);
    final item = _sessions.where((s) => s.id == sessionId).firstOrNull;
    if (item != null) {
      item.currentSftpPath = listing.currentPath;
    }
    return listing;
  }

  Future<void> sftpMkdir(String sessionId, String path) =>
      backend.sftpMkdir(sessionId, path);

  Future<void> sftpRename(String sessionId, String oldPath, String newPath) =>
      backend.sftpRename(sessionId, oldPath, newPath);

  Future<void> sftpDelete(
    String sessionId,
    String path, {
    required bool isDir,
  }) => backend.sftpDelete(sessionId, path, isDir: isDir);

  Future<void> sftpChmod(String sessionId, String path, int modeOctal) =>
      backend.sftpChmod(sessionId, path, modeOctal);

  Future<int> sftpDownload({
    required String sessionId,
    required String remotePath,
    required String localPath,
  }) {
    _transferSeq += 1;
    final tid = 'dl_${DateTime.now().millisecondsSinceEpoch}_$_transferSeq';
    return backend.sftpDownload(
      sessionId: sessionId,
      transferId: tid,
      remotePath: remotePath,
      localPath: localPath,
    );
  }

  Future<int> sftpUpload({
    required String sessionId,
    required String localPath,
    required String remotePath,
  }) {
    _transferSeq += 1;
    final tid = 'ul_${DateTime.now().millisecondsSinceEpoch}_$_transferSeq';
    return backend.sftpUpload(
      sessionId: sessionId,
      transferId: tid,
      localPath: localPath,
      remotePath: remotePath,
    );
  }

  Future<SftpTextFile> sftpReadText(
    String sessionId,
    String remotePath, {
    int maxBytes = 262144,
  }) => backend.sftpReadText(sessionId, remotePath, maxBytes: maxBytes);

  Future<int> sftpWriteText(
    String sessionId,
    String remotePath,
    String content, {
    bool createParents = false,
  }) => backend.sftpWriteText(
    sessionId,
    remotePath,
    content,
    createParents: createParents,
  );

  Future<SshExecResult> execCommand(
    String sessionId,
    String command, {
    int timeoutSecs = 30,
    int maxOutputBytes = 262144,
  }) => backend.execCommand(
    sessionId,
    command,
    timeoutSecs: timeoutSecs,
    maxOutputBytes: maxOutputBytes,
  );

  Future<ServerMetrics> fetchServerMetrics(String sessionId) =>
      backend.fetchServerMetrics(sessionId);

  // --- WebDAV & Helpers ---

  Future<WebDavConfig> saveWebDavConfig(WebDavConfig config) async {
    _webDavConfig = await backend.saveWebDavConfig(config);
    notifyListeners();
    return _webDavConfig;
  }

  Future<ConnectionTestResult> testWebDav(WebDavConfig config) {
    return backend.testWebDav(config);
  }

  Future<WebDavSyncResult> syncWebDav({
    WebDavConfig? config,
    SyncMode? mode,
    bool background = false,
  }) async {
    final effectiveMode =
        mode ?? config?.defaultSyncMode ?? _webDavConfig.defaultSyncMode;
    if (_syncingWebDav) throw StateError('已有 WebDAV 同步正在进行');
    _syncingWebDav = true;
    notifyListeners();
    try {
      final res = await backend.syncWebDav(
        config: config,
        mode: effectiveMode,
        background: background,
      );
      _hosts = res.hosts;
      _snippets = res.snippets.isNotEmpty
          ? res.snippets
          : await backend.listSnippets();
      _webDavConfig = await backend.getWebDavConfig();
      if (_selectedGroup != 'All' && !groups.contains(_selectedGroup)) {
        _selectedGroup = 'All';
      }
      return res;
    } finally {
      _syncingWebDav = false;
      notifyListeners();
      if (_pendingWebDavAutoSync) {
        _pendingWebDavAutoSync = false;
        unawaited(_triggerBackgroundAutoSync(isStartup: false));
      }
    }
  }

  Future<void> _triggerBackgroundAutoSync({required bool isStartup}) async {
    if (!_webDavConfig.isConfigured || !_webDavConfig.autoSync || _disposed) {
      return;
    }
    final mode = _webDavConfig.defaultSyncMode;
    // Never overwrite cloud blindly on startup, and never clobber a freshly
    // edited local record when configured in pull-only mode.
    if (isStartup && mode == SyncMode.pushOverwrite) return;
    if (!isStartup && mode == SyncMode.pullOverwrite) return;
    if (mode != SyncMode.pullOverwrite &&
        !_webDavConfig.hasStoredEncryptionPassword) {
      return;
    }
    if (_syncingWebDav) {
      _pendingWebDavAutoSync = !isStartup;
      return;
    }
    try {
      await syncWebDav(mode: mode, background: true);
    } catch (_) {}
  }

  Future<QuickConnectTarget> parseQuickConnect(String expr) {
    return backend.parseQuickConnect(expr);
  }

  Future<KeyInspectionResult> inspectPrivateKey({
    String pemContent = '',
    String filePath = '',
    String passphrase = '',
  }) {
    return backend.inspectPrivateKey(
      pemContent: pemContent,
      filePath: filePath,
      passphrase: passphrase,
    );
  }

  Future<List<DiscoveredSshKey>> discoverLocalKeys() {
    return backend.discoverLocalKeys();
  }

  Future<ConnectionTestResult> testConnection(HostProfile profile) {
    return backend.testConnection(profile);
  }

  ByteConversionSink _buildUtf8SinkForTerminal(Terminal terminal) {
    return const Utf8Decoder(allowMalformed: true).startChunkedConversion(
      _ImmediateTerminalStringSink((decoded) {
        if (decoded.isNotEmpty) {
          terminal.write(decoded);
        }
      }),
    );
  }

  TerminalTargetPlatform _hostTerminalPlatform() {
    if (kIsWeb) return TerminalTargetPlatform.web;
    if (Platform.isWindows) return TerminalTargetPlatform.windows;
    if (Platform.isMacOS) return TerminalTargetPlatform.macos;
    if (Platform.isLinux) return TerminalTargetPlatform.linux;
    if (Platform.isAndroid) return TerminalTargetPlatform.android;
    if (Platform.isIOS) return TerminalTargetPlatform.ios;
    return TerminalTargetPlatform.unknown;
  }

  bool get _isWindowsHost => !kIsWeb && Platform.isWindows;

  void _updateSessionWorkingDirectory(
    TerminalSessionItem item,
    String? candidate,
  ) {
    final cleaned = candidate?.trim() ?? '';
    if (cleaned.isEmpty) return;
    if (item.workingDirectory == cleaned) return;
    item.workingDirectory = cleaned;
    _scheduleWorkspaceSnapshotSave();
  }

  TerminalSessionItem _createSshSessionItem({
    required HostProfile profile,
    String initialWorkingDirectory = '',
    bool pendingLazyConnect = false,
  }) {
    _sessionSeq += 1;
    final sessionId =
        'sess_${DateTime.now().millisecondsSinceEpoch}_$_sessionSeq';

    late final TerminalSessionItem sessionItem;
    final imeBackspaceGuard = DesktopImeBackspaceGuard();
    final terminal = Terminal(
      maxLines: 5000,
      platform: _hostTerminalPlatform(),
      inputHandler: imeBackspaceGuard,
      onTitleChange: (title) {
        sessionItem.remoteTitle = title;
        final parsedDir = WorkingDirectoryTracker.parseFromTitle(
          title,
          isLocal: false,
        );
        if (parsedDir != null) {
          _updateSessionWorkingDirectory(sessionItem, parsedDir);
        }
        notifyListeners();
      },
      onClipboardStore: (_, text) =>
          _requestRemoteAction(sessionId, text, link: false),
      onOpenUrl: (url) => _requestRemoteAction(sessionId, url, link: true),
      onOutput: (String data) {
        _sendTerminalInput(sessionId, data);
      },
      onResize: (int cols, int rows, int pixW, int pixH) {
        _scheduleBackendResize(
          sessionItem,
          cols: cols,
          rows: rows,
          cellPixelWidth: pixW,
          cellPixelHeight: pixH,
        );
      },
    );
    terminal.onCurrentDirectoryChange = (String uri) {
      final parsedDir = WorkingDirectoryTracker.parseOscDirectory(uri);
      if (parsedDir != null) {
        _updateSessionWorkingDirectory(sessionItem, parsedDir);
      }
    };
    terminal.onReply = (String data) {
      if (data.isEmpty) return;
      backend.writeSession(sessionId, Uint8List.fromList(utf8.encode(data)));
    };

    sessionItem = TerminalSessionItem(
      id: sessionId,
      profile: profile,
      terminal: terminal,
      controller: TerminalController(),
      utf8ByteSink: _buildUtf8SinkForTerminal(terminal),
      imeBackspaceGuard: imeBackspaceGuard,
      workingDirectory: initialWorkingDirectory,
      pendingLazyConnect: pendingLazyConnect,
    );
    sessionItem.lastCols = terminal.viewWidth;
    sessionItem.lastRows = terminal.viewHeight;
    if (pendingLazyConnect) {
      sessionItem.phase = SessionPhase.disconnected;
      sessionItem.statusMessage = initialWorkingDirectory.isNotEmpty
          ? '待恢复连接 · $initialWorkingDirectory'
          : '待恢复连接（切换至此页签时自动连接）';
      _writeBannerLine(
        terminal,
        '\x1b[38;5;244m╭─ 上次会话已恢复（懒加载）· ${profile.addressLabel}\x1b[0m',
      );
      if (initialWorkingDirectory.isNotEmpty) {
        _writeBannerLine(
          terminal,
          '\x1b[38;5;244m╰─ 上次目录: \x1b[36m$initialWorkingDirectory\x1b[0m',
        );
      }
    }
    return sessionItem;
  }

  TerminalSessionItem _createLocalSessionItem({
    required String shellProgram,
    required String shellName,
    String cwd = '',
    bool pendingLazyConnect = false,
  }) {
    _sessionSeq += 1;
    final sessionId =
        'local_${DateTime.now().millisecondsSinceEpoch}_$_sessionSeq';

    late final TerminalSessionItem sessionItem;
    final imeBackspaceGuard = DesktopImeBackspaceGuard();
    final terminal = Terminal(
      maxLines: 5000,
      platform: _hostTerminalPlatform(),
      inputHandler: imeBackspaceGuard,
      // Windows ConPTY performs its own reflow and repaints the visible buffer
      // on ResizePseudoConsole; disabling client-side reflow avoids double
      // reflow and duplicated scrollback lines on Windows local terminals.
      reflowEnabled: !_isWindowsHost,
      onTitleChange: (title) {
        sessionItem.remoteTitle = title;
        final parsedDir = WorkingDirectoryTracker.parseFromTitle(
          title,
          isLocal: true,
          isWindowsLocal: _isWindowsHost,
        );
        if (parsedDir != null) {
          _updateSessionWorkingDirectory(sessionItem, parsedDir);
        }
        notifyListeners();
      },
      onClipboardStore: (_, text) {
        copySensitiveText(text);
      },
      onOpenUrl: (url) {
        unawaited(openExternalUrl(url));
      },
      onOutput: (String data) {
        _sendTerminalInput(sessionId, data);
      },
      onResize: (int cols, int rows, int pixW, int pixH) {
        if (sessionItem.pendingLazyConnect) {
          sessionItem.lastCols = cols;
          sessionItem.lastRows = rows;
          return;
        }
        if (sessionItem.pendingLocalConnect) {
          sessionItem.lastCols = cols;
          sessionItem.lastRows = rows;
          unawaited(_startPendingLocalSession(sessionItem, cols, rows));
          return;
        }
        _scheduleBackendResize(
          sessionItem,
          cols: cols,
          rows: rows,
          cellPixelWidth: pixW,
          cellPixelHeight: pixH,
        );
      },
    );
    terminal.onCurrentDirectoryChange = (String uri) {
      final parsedDir = WorkingDirectoryTracker.parseOscDirectory(
        uri,
        isWindowsLocal: _isWindowsHost,
      );
      if (parsedDir != null) {
        _updateSessionWorkingDirectory(sessionItem, parsedDir);
      }
    };
    terminal.onReply = (String data) {
      if (data.isEmpty) return;
      backend.writeSession(sessionId, Uint8List.fromList(utf8.encode(data)));
    };

    sessionItem = TerminalSessionItem(
      id: sessionId,
      profile: HostProfile(
        id: 'local',
        name: shellName,
        host: 'localhost',
        username: 'local',
      ),
      terminal: terminal,
      controller: TerminalController(),
      utf8ByteSink: _buildUtf8SinkForTerminal(terminal),
      imeBackspaceGuard: imeBackspaceGuard,
      isLocal: true,
      localShellProgram: shellProgram,
      localShellName: shellName,
      localCwd: cwd,
      workingDirectory: cwd,
      pendingLazyConnect: pendingLazyConnect,
    );
    sessionItem.lastCols = terminal.viewWidth;
    sessionItem.lastRows = terminal.viewHeight;
    if (pendingLazyConnect) {
      sessionItem.phase = SessionPhase.disconnected;
      sessionItem.statusMessage = cwd.isNotEmpty
          ? '待恢复本地终端 · $cwd'
          : '待恢复本地终端（切换至此页签时自动启动）';
    }
    return sessionItem;
  }

  Future<void> _activateLazySessionIfNeeded(TerminalSessionItem item) async {
    if (!item.pendingLazyConnect) return;
    item.pendingLazyConnect = false;
    item.phase = SessionPhase.connecting;
    item.statusMessage = item.isLocal ? '正在恢复本地终端...' : '正在恢复 SSH 连接...';
    notifyListeners();

    if (item.isLocal) {
      item.pendingLocalConnect = true;
      item.localConnectFallbackTimer = Timer(
        const Duration(milliseconds: 120),
        () {
          if (item.pendingLocalConnect &&
              _sessions.any((s) => s.id == item.id)) {
            unawaited(
              _startPendingLocalSession(
                item,
                item.terminal.viewWidth,
                item.terminal.viewHeight,
              ),
            );
          }
        },
      );
      return;
    }

    final restoreDir = WorkingDirectoryTracker.normalizeRemoteSftpPath(
      item.workingDirectory,
    );
    final initialCwd = (restoreDir != null && restoreDir != '~')
        ? restoreDir
        : '';
    if (item.profile.usesProxyJump) {
      final chain = resolveProxyJumpChain(item.profile);
      final hopNames = chain.isEmpty
          ? 'ProxyJump'
          : chain.map((h) => h.name).join(' → ');
      _writeBannerLine(
        item.terminal,
        '\x1b[38;5;244m├─ ProxyJump: \x1b[36m$hopNames\x1b[0;38;5;244m → \x1b[1;36m${item.profile.addressLabel}\x1b[0m',
      );
    } else {
      _writeBannerLine(
        item.terminal,
        '\x1b[38;5;244m↻ 正在恢复连接 \x1b[1;36m${item.profile.addressLabel}\x1b[0;38;5;244m ...\x1b[0m',
      );
    }

    item.resizeDebounceTimer?.cancel();
    item.resizeDebounceTimer = null;
    item.pendingResize = null;
    item.lastSentCols = item.lastCols;
    item.lastSentRows = item.lastRows;

    try {
      await backend.connectSession(
        sessionId: item.id,
        profile: item.profile,
        cols: item.lastCols,
        rows: item.lastRows,
        initialCwd: initialCwd,
      );
    } catch (e) {
      item.phase = SessionPhase.error;
      item.statusMessage = e.toString();
      item.showReconnectBanner = true;
      _writeBannerLine(item.terminal, '\x1b[1;31m✖ 恢复连接失败: $e\x1b[0m');
      notifyListeners();
    }
  }

  Future<String> openSession(
    HostProfile profile, {
    int? insertIndex,
    String initialCwd = '',
    String? startupCommand,
    bool closeOnStartupCommandExit = false,
  }) async {
    final sessionItem = _createSshSessionItem(
      profile: profile,
      initialWorkingDirectory: initialCwd,
    );
    final trimmedStartup = startupCommand?.trim();
    if (trimmedStartup != null && trimmedStartup.isNotEmpty) {
      sessionItem.pendingStartupCommand = trimmedStartup;
      sessionItem.closeOnStartupCommandExit = closeOnStartupCommandExit;
    }
    final sessionId = sessionItem.id;
    final terminal = sessionItem.terminal;

    if (insertIndex != null) {
      final idx = insertIndex.clamp(0, _sessions.length);
      _sessions.insert(idx, sessionItem);
    } else {
      _sessions.add(sessionItem);
    }
    _activeSessionId = sessionId;
    _scheduleWorkspaceSnapshotSave();
    notifyListeners();

    _writeBannerLine(
      terminal,
      '\x1b[38;5;244m╭─ Nexus SSH · Powered by Rust (russh)\x1b[0m',
    );
    if (profile.usesProxyJump) {
      final chain = resolveProxyJumpChain(profile);
      final hopNames = chain.isEmpty
          ? 'ProxyJump'
          : chain.map((h) => h.name).join(' → ');
      _writeBannerLine(
        terminal,
        '\x1b[38;5;244m├─ ProxyJump: \x1b[36m$hopNames\x1b[0;38;5;244m → \x1b[1;36m${profile.addressLabel}\x1b[0m',
      );
    } else {
      _writeBannerLine(
        terminal,
        '\x1b[38;5;244m╰─ 正在连接 \x1b[1;36m${profile.addressLabel}\x1b[0;38;5;244m ...\x1b[0m',
      );
    }

    sessionItem.lastSentCols = sessionItem.lastCols;
    sessionItem.lastSentRows = sessionItem.lastRows;

    try {
      await backend.connectSession(
        sessionId: sessionId,
        profile: profile,
        cols: sessionItem.lastCols,
        rows: sessionItem.lastRows,
        initialCwd: initialCwd,
      );
    } catch (e) {
      _cancelPendingStartupCommand(sessionItem);
      sessionItem.phase = SessionPhase.error;
      sessionItem.statusMessage = e.toString();
      sessionItem.showReconnectBanner = true;
      _writeBannerLine(terminal, '\x1b[1;31m✖ 启动连接失败: $e\x1b[0m');
      notifyListeners();
    }

    return sessionId;
  }

  Future<String> openLocalSession({
    LocalShellOption? shell,
    String cwd = '',
    int? insertIndex,
    String? startupCommand,
    bool closeOnStartupCommandExit = false,
  }) async {
    final chosen = shell ?? preferredLocalShell;
    if (shell != null) {
      final prefKey = shell.id.trim().isNotEmpty
          ? shell.id.trim()
          : shell.program.trim();
      if (prefKey.isNotEmpty && _preferredLocalShellId != prefKey) {
        _preferredLocalShellId = prefKey;
        _saveDesktopPrefs();
      }
    }
    final shellName = chosen?.name ?? '本地终端';
    final shellProgram = chosen?.program ?? '';

    final sessionItem = _createLocalSessionItem(
      shellProgram: shellProgram,
      shellName: shellName,
      cwd: cwd,
    );
    final trimmedStartup = startupCommand?.trim();
    if (trimmedStartup != null && trimmedStartup.isNotEmpty) {
      sessionItem.pendingStartupCommand = trimmedStartup;
      sessionItem.closeOnStartupCommandExit = closeOnStartupCommandExit;
    }
    final sessionId = sessionItem.id;
    sessionItem.pendingLocalConnect = true;

    if (insertIndex != null) {
      final idx = insertIndex.clamp(0, _sessions.length);
      _sessions.insert(idx, sessionItem);
    } else {
      _sessions.add(sessionItem);
    }
    _activeSessionId = sessionId;
    _scheduleWorkspaceSnapshotSave();
    notifyListeners();

    // Defer spawning the local ConPTY until TerminalView reports its real
    // laid-out (cols, rows) on the next frame so Windows PowerShell never
    // suffers a startup ResizePseudoConsole race. Fallback timer ensures
    // headless tests without a mounted TerminalView still connect promptly.
    sessionItem.localConnectFallbackTimer = Timer(
      const Duration(milliseconds: 120),
      () {
        if (sessionItem.pendingLocalConnect &&
            _sessions.any((s) => s.id == sessionId)) {
          unawaited(
            _startPendingLocalSession(
              sessionItem,
              sessionItem.terminal.viewWidth,
              sessionItem.terminal.viewHeight,
            ),
          );
        }
      },
    );

    return sessionId;
  }

  /// Coalesces rapid terminal layout resizes (window drag, sidebar animation,
  /// drawer toggles) so remote SSH shells and Windows ConPTY do not receive a
  /// storm of intermediate SIGWINCH/ResizePseudoConsole events that delay
  /// redraws and pollute scrollback with duplicated lines.
  void _scheduleBackendResize(
    TerminalSessionItem item, {
    required int cols,
    required int rows,
    int cellPixelWidth = 0,
    int cellPixelHeight = 0,
    bool immediate = false,
    bool force = false,
  }) {
    if (cols <= 0 || rows <= 0) return;
    item.lastCols = cols;
    item.lastRows = rows;
    if (item.pendingLazyConnect) return;

    // xterm3 reports single-cell pixel dimensions in onResize; convert to
    // total viewport pixel dimensions expected by SSH window-change / ConPTY.
    final totalPixelWidth = cellPixelWidth > 0 ? cols * cellPixelWidth : 0;
    final totalPixelHeight = cellPixelHeight > 0 ? rows * cellPixelHeight : 0;

    if (immediate || resizeDebounceDuration <= Duration.zero) {
      item.resizeDebounceTimer?.cancel();
      item.resizeDebounceTimer = null;
      item.pendingResize = null;
      if (!force && cols == item.lastSentCols && rows == item.lastSentRows) {
        return;
      }
      item.lastSentCols = cols;
      item.lastSentRows = rows;
      backend.resizeSession(
        item.id,
        cols: cols,
        rows: rows,
        pixelWidth: totalPixelWidth,
        pixelHeight: totalPixelHeight,
      );
      return;
    }

    item.pendingResize = (
      cols: cols,
      rows: rows,
      pixelWidth: totalPixelWidth,
      pixelHeight: totalPixelHeight,
    );
    item.resizeDebounceTimer?.cancel();
    item.resizeDebounceTimer = Timer(resizeDebounceDuration, () {
      item.resizeDebounceTimer = null;
      final pending = item.pendingResize;
      item.pendingResize = null;
      if (_disposed || pending == null || item.pendingLazyConnect) return;
      if (!_sessions.any((s) => s.id == item.id)) return;
      if (pending.cols == item.lastSentCols &&
          pending.rows == item.lastSentRows) {
        return;
      }
      item.lastSentCols = pending.cols;
      item.lastSentRows = pending.rows;
      backend.resizeSession(
        item.id,
        cols: pending.cols,
        rows: pending.rows,
        pixelWidth: pending.pixelWidth,
        pixelHeight: pending.pixelHeight,
      );
    });
  }

  /// Called by [TerminalSessionView] immediately after its first layout frame
  /// so pending local PTY sessions spawn with the exact measured grid size
  /// (even when the measured size happens to equal Terminal's default 80x24),
  /// and remote SSH sessions sync if their laid-out grid differs from the
  /// initially reported size.
  void notifyTerminalViewLaidOut(
    String sessionId, {
    required int cols,
    required int rows,
  }) {
    final item = _sessions.where((s) => s.id == sessionId).firstOrNull;
    if (item == null) return;
    if (item.pendingLazyConnect) return;
    if (item.pendingLocalConnect) {
      unawaited(_startPendingLocalSession(item, cols, rows));
      return;
    }
    if (cols > 0 &&
        rows > 0 &&
        (cols != item.lastCols ||
            rows != item.lastRows ||
            cols != item.lastSentCols ||
            rows != item.lastSentRows)) {
      _scheduleBackendResize(
        item,
        cols: cols,
        rows: rows,
        immediate: true,
        force: true,
      );
    }
  }

  Future<void> _startPendingLocalSession(
    TerminalSessionItem sessionItem,
    int cols,
    int rows,
  ) async {
    if (!sessionItem.pendingLocalConnect) return;
    sessionItem.pendingLocalConnect = false;
    sessionItem.localConnectFallbackTimer?.cancel();
    sessionItem.localConnectFallbackTimer = null;
    sessionItem.resizeDebounceTimer?.cancel();
    sessionItem.resizeDebounceTimer = null;
    sessionItem.pendingResize = null;
    sessionItem.lastCols = cols;
    sessionItem.lastRows = rows;
    sessionItem.lastSentCols = cols;
    sessionItem.lastSentRows = rows;

    try {
      final effectiveCwd = sessionItem.workingDirectory.isNotEmpty
          ? sessionItem.workingDirectory
          : sessionItem.localCwd;
      final resolvedName = await backend.connectLocalSession(
        sessionId: sessionItem.id,
        shellProgram: sessionItem.localShellProgram,
        cwd: effectiveCwd,
        cols: cols,
        rows: rows,
      );
      if (_disposed) return;
      if (resolvedName.trim().isNotEmpty &&
          sessionItem.localShellName != resolvedName.trim()) {
        sessionItem.localShellName = resolvedName.trim();
        notifyListeners();
      }
    } catch (e) {
      if (_disposed) return;
      sessionItem.phase = SessionPhase.error;
      sessionItem.statusMessage = e.toString();
      sessionItem.showReconnectBanner = true;
      _writeBannerLine(sessionItem.terminal, '\x1b[1;31m✖ 启动本地终端失败: $e\x1b[0m');
      notifyListeners();
    }
  }

  void _clearAutoReconnectState(
    TerminalSessionItem item, {
    bool clearExhausted = true,
  }) {
    item.autoReconnectTimer?.cancel();
    item.autoReconnectTimer = null;
    item.autoReconnecting = false;
    item.autoReconnectAttempt = 0;
    item.autoReconnectCountdownSeconds = 0;
    item.autoReconnectPausedForInteraction = false;
    item.autoReconnectReason = '';
    if (clearExhausted) {
      item.autoReconnectExhausted = false;
    }
  }

  bool _isUnexpectedDisconnect(
    TerminalSessionItem item,
    SessionStatusEvent event,
  ) {
    if (item.isLocal ||
        item.pendingLazyConnect ||
        item.userDisconnectRequested) {
      return false;
    }
    return switch (event.disconnectKind) {
      DisconnectKind.userInitiated || DisconnectKind.shellExited => false,
      DisconnectKind.networkOrServer => true,
      null => event.exitCode == null,
    };
  }

  void _prepareSessionForDial(TerminalSessionItem item) {
    item.resetDecoder(_buildUtf8SinkForTerminal(item.terminal));
    item.resizeDebounceTimer?.cancel();
    item.resizeDebounceTimer = null;
    item.pendingResize = null;
    if (item.terminal.viewWidth > 0 && item.terminal.viewHeight > 0) {
      item.lastCols = item.terminal.viewWidth;
      item.lastRows = item.terminal.viewHeight;
    }
    item.lastSentCols = item.lastCols;
    item.lastSentRows = item.lastRows;
    item.sudoPromptLabel = null;
    item.sudoPromptIgnoredLine = null;
    item.sudoPromptIgnoredMonotonicY = null;
    item.connectionRevision++;
    _pendingHostKeyPrompts.removeWhere((p) => p.sessionId == item.id);
    _challenges.removeWhere((c) => c.sessionId == item.id);
    if (remoteAction?.sessionId == item.id) {
      remoteAction = null;
    }
  }

  void _scheduleAutoReconnect(
    TerminalSessionItem item, {
    required int attempt,
    required String reason,
  }) {
    if (_disposed ||
        !_sessions.any((s) => s.id == item.id) ||
        item.userDisconnectRequested ||
        item.isLocal) {
      return;
    }

    item.autoReconnectTimer?.cancel();
    item.autoReconnectTimer = null;

    final delay =
        _autoReconnectBackoff[(attempt - 1).clamp(
          0,
          _autoReconnectBackoff.length - 1,
        )];
    item.autoReconnecting = true;
    item.autoReconnectAttempt = attempt;
    item.autoReconnectExhausted = false;
    item.autoReconnectPausedForInteraction = false;
    item.autoReconnectReason = reason;
    item.showReconnectBanner = true;
    item.phase = SessionPhase.connecting;
    item.statusMessage = reason;

    if (delay <= Duration.zero) {
      item.autoReconnectCountdownSeconds = 0;
      notifyListeners();
      unawaited(_executeAutoReconnectAttempt(item, attempt));
      return;
    }

    var remaining = delay;
    item.autoReconnectCountdownSeconds = (remaining.inMilliseconds / 1000)
        .ceil();
    notifyListeners();

    final step = autoReconnectTickInterval <= Duration.zero
        ? delay
        : (delay < autoReconnectTickInterval
              ? delay
              : autoReconnectTickInterval);
    item.autoReconnectTimer = Timer.periodic(step, (timer) {
      if (_disposed ||
          !_sessions.any((s) => s.id == item.id) ||
          !item.autoReconnecting ||
          item.userDisconnectRequested) {
        timer.cancel();
        if (identical(item.autoReconnectTimer, timer)) {
          item.autoReconnectTimer = null;
        }
        return;
      }
      remaining -= step;
      if (remaining <= Duration.zero) {
        timer.cancel();
        if (identical(item.autoReconnectTimer, timer)) {
          item.autoReconnectTimer = null;
        }
        item.autoReconnectCountdownSeconds = 0;
        notifyListeners();
        unawaited(_executeAutoReconnectAttempt(item, attempt));
      } else {
        final nextSeconds = (remaining.inMilliseconds / 1000).ceil();
        if (item.autoReconnectCountdownSeconds != nextSeconds) {
          item.autoReconnectCountdownSeconds = nextSeconds;
          notifyListeners();
        }
      }
    });
  }

  Future<void> _executeAutoReconnectAttempt(
    TerminalSessionItem item,
    int attempt,
  ) async {
    if (_disposed ||
        !_sessions.any((s) => s.id == item.id) ||
        !item.autoReconnecting ||
        item.userDisconnectRequested) {
      return;
    }

    item.autoReconnectTimer?.cancel();
    item.autoReconnectTimer = null;
    item.autoReconnectCountdownSeconds = 0;
    item.autoReconnectPausedForInteraction = false;
    _prepareSessionForDial(item);
    item.phase = SessionPhase.connecting;
    item.statusMessage = '正在自动重连 ($attempt/$maxAutoReconnectAttempts)...';
    _writeBannerLine(
      item.terminal,
      '\x1b[38;5;244m↻ 正在自动重连 ($attempt/$maxAutoReconnectAttempts) \x1b[1;36m${item.profile.addressLabel}\x1b[0m',
    );
    notifyListeners();

    try {
      await backend.connectSession(
        sessionId: item.id,
        profile: item.profile,
        cols: item.lastCols,
        rows: item.lastRows,
      );
    } catch (e) {
      backend.disconnectSession(item.id);
      if (_disposed ||
          !_sessions.any((s) => s.id == item.id) ||
          item.userDisconnectRequested ||
          !item.autoReconnecting) {
        return;
      }
      _handleAutoReconnectFailure(item, message: e.toString(), retryable: true);
    }
  }

  void _handleAutoReconnectFailure(
    TerminalSessionItem item, {
    required String message,
    required bool retryable,
  }) {
    if (!retryable) {
      _clearAutoReconnectState(item, clearExhausted: true);
      item.phase = SessionPhase.error;
      item.statusMessage = message;
      item.showReconnectBanner = true;
      _writeBannerLine(item.terminal, '\r\n\x1b[1;31m✖ 连接错误: $message\x1b[0m');
      notifyListeners();
      return;
    }

    if (item.autoReconnectAttempt < maxAutoReconnectAttempts) {
      final nextAttempt = item.autoReconnectAttempt + 1;
      final nextDelay =
          _autoReconnectBackoff[(nextAttempt - 1).clamp(
            0,
            _autoReconnectBackoff.length - 1,
          )];
      final waitSec = (nextDelay.inMilliseconds / 1000).ceil();
      final waitLabel = waitSec > 0 ? '${waitSec}s 后' : '即将';
      _writeBannerLine(
        item.terminal,
        '\x1b[38;5;244m   第 ${item.autoReconnectAttempt}/$maxAutoReconnectAttempts 次重连失败: $message（$waitLabel重试）\x1b[0m',
      );
      _scheduleAutoReconnect(item, attempt: nextAttempt, reason: message);
      return;
    }

    _clearAutoReconnectState(item, clearExhausted: false);
    item.autoReconnectExhausted = true;
    item.phase = SessionPhase.error;
    item.statusMessage = message;
    item.showReconnectBanner = true;
    _writeBannerLine(
      item.terminal,
      '\r\n\x1b[1;31m✖ 自动重连失败（已重试 $maxAutoReconnectAttempts 次）: $message\x1b[0m',
    );
    notifyListeners();
  }

  void retryAutoReconnectNow(String sessionId) {
    final item = _sessions.where((s) => s.id == sessionId).firstOrNull;
    if (item == null ||
        !item.autoReconnecting ||
        item.autoReconnectCountdownSeconds <= 0) {
      return;
    }
    item.autoReconnectTimer?.cancel();
    item.autoReconnectTimer = null;
    item.autoReconnectCountdownSeconds = 0;
    notifyListeners();
    unawaited(_executeAutoReconnectAttempt(item, item.autoReconnectAttempt));
  }

  void cancelAutoReconnect(String sessionId) {
    final item = _sessions.where((s) => s.id == sessionId).firstOrNull;
    if (item == null) return;
    final wasDialing =
        item.autoReconnecting && item.autoReconnectCountdownSeconds == 0;
    _clearAutoReconnectState(item, clearExhausted: true);
    item.userDisconnectRequested = true;
    item.lastDisconnectKind = DisconnectKind.userInitiated;
    item.showReconnectBanner = false;
    item.phase = SessionPhase.disconnected;
    item.statusMessage = '已取消自动重连';
    _pendingHostKeyPrompts.removeWhere((p) => p.sessionId == sessionId);
    _challenges.removeWhere((c) => c.sessionId == sessionId);
    if (wasDialing) {
      backend.disconnectSession(sessionId);
    }
    _writeBannerLine(item.terminal, '\r\n\x1b[38;5;244m[已取消自动重连]\x1b[0m');
    notifyListeners();
  }

  Future<void> reconnectSession(String sessionId) async {
    final item = _sessions.where((s) => s.id == sessionId).firstOrNull;
    if (item == null) return;
    if (item.pendingLazyConnect) {
      await _activateLazySessionIfNeeded(item);
      return;
    }

    _clearAutoReconnectState(item, clearExhausted: true);
    item.userDisconnectRequested = false;
    item.lastDisconnectKind = null;
    item.showReconnectBanner = false;
    _prepareSessionForDial(item);
    item.phase = SessionPhase.connecting;
    item.statusMessage = item.isLocal ? '正在重新启动本地终端...' : '正在重新连接...';
    notifyListeners();

    if (item.isLocal) {
      item.localShellReady = false;
      _writeBannerLine(item.terminal, '');
      try {
        final effectiveCwd = item.workingDirectory.isNotEmpty
            ? item.workingDirectory
            : item.localCwd;
        await backend.connectLocalSession(
          sessionId: sessionId,
          shellProgram: item.localShellProgram,
          cwd: effectiveCwd,
          cols: item.lastCols,
          rows: item.lastRows,
        );
      } catch (e) {
        backend.disconnectSession(sessionId);
        item.phase = SessionPhase.error;
        item.statusMessage = e.toString();
        item.showReconnectBanner = true;
        _writeBannerLine(item.terminal, '\x1b[1;31m✖ 重启本地终端失败: $e\x1b[0m');
        notifyListeners();
      }
      return;
    }

    _writeBannerLine(item.terminal, '');
    _writeBannerLine(
      item.terminal,
      '\x1b[38;5;244m↻ 正在重新连接 \x1b[1;36m${item.profile.addressLabel}\x1b[0m',
    );

    try {
      await backend.connectSession(
        sessionId: sessionId,
        profile: item.profile,
        cols: item.lastCols,
        rows: item.lastRows,
      );
    } catch (e) {
      backend.disconnectSession(sessionId);
      item.phase = SessionPhase.error;
      item.statusMessage = e.toString();
      item.showReconnectBanner = true;
      _writeBannerLine(item.terminal, '\x1b[1;31m✖ 重连失败: $e\x1b[0m');
      notifyListeners();
    }
  }

  void disconnectSession(String sessionId) {
    final item = _sessions.where((s) => s.id == sessionId).firstOrNull;
    if (item != null) {
      final wasWaitingAutoReconnect =
          item.autoReconnecting && item.autoReconnectCountdownSeconds > 0;
      _clearAutoReconnectState(item, clearExhausted: true);
      item.userDisconnectRequested = true;
      item.lastDisconnectKind = DisconnectKind.userInitiated;
      item.showReconnectBanner = false;
      _pendingHostKeyPrompts.removeWhere((p) => p.sessionId == sessionId);
      _challenges.removeWhere((c) => c.sessionId == sessionId);
      if (wasWaitingAutoReconnect) {
        item.phase = SessionPhase.disconnected;
        item.statusMessage = '已主动断开连接';
        _writeBannerLine(
          item.terminal,
          '\r\n\x1b[38;5;244m[会话已断开: 已主动断开连接]\x1b[0m',
        );
        notifyListeners();
        backend.disconnectSession(sessionId);
        return;
      }
      if (item.phase == SessionPhase.connected ||
          item.phase == SessionPhase.connecting) {
        item.statusMessage = '正在断开连接...';
        notifyListeners();
      }
    }
    backend.disconnectSession(sessionId);
  }

  Future<String?> duplicateSession(String sessionId) async {
    final idx = _sessions.indexWhere((s) => s.id == sessionId);
    if (idx < 0) return null;
    final source = _sessions[idx];
    final targetIndex = idx + 1;

    if (source.isLocal) {
      LocalShellOption? shell;
      if (source.localShellProgram.trim().isNotEmpty) {
        shell = _localShells
            .where((sh) => sh.program == source.localShellProgram)
            .firstOrNull;
        shell ??= LocalShellOption(
          id: source.localShellProgram,
          name: source.localShellName.isNotEmpty
              ? source.localShellName
              : source.localShellProgram,
          program: source.localShellProgram,
        );
      } else if (source.localShellName.trim().isNotEmpty) {
        shell = _localShells
            .where((sh) => sh.name == source.localShellName)
            .firstOrNull;
      }
      return openLocalSession(
        shell: shell,
        cwd: source.workingDirectory.isNotEmpty
            ? source.workingDirectory
            : source.localCwd,
        insertIndex: targetIndex,
      );
    }

    final savedProfile = source.profile.id.isNotEmpty
        ? _hosts.where((h) => h.id == source.profile.id).firstOrNull
        : null;
    return openSession(
      savedProfile ?? source.profile,
      insertIndex: targetIndex,
    );
  }

  void closeOtherSessionTabs(String keepSessionId) {
    final hasTarget = _sessions.any((s) => s.id == keepSessionId);
    if (!hasTarget) return;
    final toClose = _sessions
        .where((s) => s.id != keepSessionId)
        .map((s) => s.id)
        .toList();
    if (toClose.isEmpty) return;

    for (final sid in toClose) {
      backend.disconnectSession(sid);
      _pendingHostKeyPrompts.removeWhere((p) => p.sessionId == sid);
      _challenges.removeWhere((c) => c.sessionId == sid);
      _sftpTransfers.removeWhere((_, t) => t.sessionId == sid);
    }
    _sessions.removeWhere((s) {
      if (s.id == keepSessionId) return false;
      s.dispose();
      return true;
    });
    _activeSessionId = keepSessionId;
    _scheduleWorkspaceSnapshotSave();
    notifyListeners();
    _activateCurrentLazySessionIfNeeded();
  }

  void closeSessionTab(String sessionId) {
    final idx = _sessions.indexWhere((s) => s.id == sessionId);
    if (idx < 0) return;

    backend.disconnectSession(sessionId);
    _pendingHostKeyPrompts.removeWhere((p) => p.sessionId == sessionId);
    _challenges.removeWhere((c) => c.sessionId == sessionId);
    _sftpTransfers.removeWhere((_, t) => t.sessionId == sessionId);
    final removed = _sessions.removeAt(idx);
    removed.dispose();

    if (_activeSessionId == sessionId) {
      if (_sessions.isEmpty) {
        _activeSessionId = null;
      } else {
        final nextIdx = idx >= _sessions.length ? _sessions.length - 1 : idx;
        _activeSessionId = _sessions[nextIdx].id;
      }
    }
    _scheduleWorkspaceSnapshotSave();
    notifyListeners();
    _activateCurrentLazySessionIfNeeded();
  }

  void sendVirtualKey(
    String sessionId,
    TerminalKey key, {
    bool shift = false,
  }) {
    final item = _sessions.where((s) => s.id == sessionId).firstOrNull;
    if (item == null) return;
    final ctrl = _ctrlArmed;
    final alt = _altArmed;
    if (ctrl || alt) {
      _ctrlArmed = false;
      _altArmed = false;
      notifyListeners();
    }

    final popupVisible =
        !ctrl &&
        !shift &&
        item.phase == SessionPhase.connected &&
        _autocompleteEnabled &&
        item.sudoPromptLabel == null &&
        !item.isInteractiveTuiActive &&
        item.autocompleteSuggestions.isNotEmpty;

    if (popupVisible) {
      if (alt && (key == TerminalKey.arrowDown || key == TerminalKey.arrowUp)) {
        moveAutocompleteSelection(
          sessionId,
          key == TerminalKey.arrowDown ? 1 : -1,
        );
        return;
      }
      if (!alt) {
        if (item.autocompleteNavigated && key == TerminalKey.arrowDown) {
          moveAutocompleteSelection(sessionId, 1);
          return;
        }
        if (item.autocompleteNavigated && key == TerminalKey.arrowUp) {
          moveAutocompleteSelection(sessionId, -1);
          return;
        }
        if (key == TerminalKey.arrowRight &&
            isAutocompleteCursorAtLineEnd(sessionId)) {
          acceptSelectedAutocomplete(sessionId);
          return;
        }
        if (key == TerminalKey.tab) {
          // Return Tab directly to the shell for native path/argument completion
          _clearAutocompleteForSession(item);
        } else if (key == TerminalKey.escape) {
          dismissAutocomplete(sessionId);
          return;
        } else if ((key == TerminalKey.enter ||
                key == TerminalKey.numpadEnter) &&
            item.autocompleteNavigated) {
          acceptSelectedAutocomplete(sessionId);
          return;
        }
      }
    }

    if (key == TerminalKey.enter ||
        key == TerminalKey.numpadEnter ||
        key == TerminalKey.escape ||
        (ctrl && (key == TerminalKey.keyC || key == TerminalKey.keyD))) {
      if (key == TerminalKey.enter || key == TerminalKey.numpadEnter) {
        _recordCurrentCommandIfAny(item);
      }
      if (key != TerminalKey.escape) {
        _clearSudoPromptForSession(
          item,
          ignoreCurrentLine: item.sudoPromptLabel != null,
        );
      }
      _clearAutocompleteForSession(item);
    }
    if (key == TerminalKey.backspace) {
      item.imeBackspaceGuard.allowDuring(() {
        item.terminal.keyInput(key, ctrl: ctrl, alt: alt, shift: shift);
      });
    } else {
      item.terminal.keyInput(key, ctrl: ctrl, alt: alt, shift: shift);
    }
  }

  void sendRawSequence(String sessionId, List<int> bytes) {
    if (_ctrlArmed || _altArmed) {
      _ctrlArmed = false;
      _altArmed = false;
      notifyListeners();
    }
    if (bytes.contains(0x03) ||
        bytes.contains(0x04) ||
        bytes.contains(0x0d) ||
        bytes.contains(0x0a)) {
      final item = _sessions.where((s) => s.id == sessionId).firstOrNull;
      if (item != null) {
        if (bytes.contains(0x0d) || bytes.contains(0x0a)) {
          _recordCurrentCommandIfAny(item);
        }
        _clearSudoPromptForSession(
          item,
          ignoreCurrentLine: item.sudoPromptLabel != null,
        );
        _clearAutocompleteForSession(item);
      }
    }
    final receiver = _sessions.where((s) => s.id == sessionId).firstOrNull;
    if (receiver != null) receiver.inputRevision++;
    backend.writeSession(sessionId, Uint8List.fromList(bytes));
  }

  void acceptAutocompleteSuggestion(
    String sessionId,
    AutocompleteSuggestion suggestion,
  ) {
    if (suggestion.insertSuffix.isEmpty) return;
    final item = _sessions.where((s) => s.id == sessionId).firstOrNull;
    if (item != null) {
      item.autocompleteSuggestions = const [];
      item.autocompleteSelectedIndex = 0;
      item.autocompleteNavigated = false;
      item.autocompleteSuppressedLineY = _monotonicCursorY(
        item.terminal.buffer,
      );
      item.autocompleteSuppressedPrefix = suggestion.fullText.trim();
      notifyListeners();
    }
    backend.writeSession(
      sessionId,
      Uint8List.fromList(utf8.encode(suggestion.insertSuffix)),
    );
  }

  bool isAutocompleteCursorAtLineEnd(String sessionId) {
    final item = _sessions.where((s) => s.id == sessionId).firstOrNull;
    if (item == null || item.isInteractiveTuiActive) return false;
    final buf = item.terminal.buffer;
    final y = buf.absoluteCursorY;
    if (y < 0 || y >= buf.lines.length) return false;
    final line = buf.lines[y];
    final fullTrimmed = line.getText().trimRight();
    final beforeCursor = line.getText(0, buf.cursorX).trimRight();
    return beforeCursor == fullTrimmed;
  }

  void moveAutocompleteSelection(String sessionId, int delta) {
    final item = _sessions.where((s) => s.id == sessionId).firstOrNull;
    if (item == null || item.autocompleteSuggestions.isEmpty) return;
    final len = item.autocompleteSuggestions.length;
    if (!item.autocompleteNavigated) {
      item.autocompleteSelectedIndex = delta >= 0 ? 0 : (len - 1);
      item.autocompleteNavigated = true;
    } else {
      item.autocompleteSelectedIndex =
          ((item.autocompleteSelectedIndex + delta) % len + len) % len;
    }
    notifyListeners();
  }

  void acceptSelectedAutocomplete(String sessionId) {
    final item = _sessions.where((s) => s.id == sessionId).firstOrNull;
    if (item == null || item.autocompleteSuggestions.isEmpty) return;
    final idx = item.autocompleteSelectedIndex.clamp(
      0,
      item.autocompleteSuggestions.length - 1,
    );
    acceptAutocompleteSuggestion(sessionId, item.autocompleteSuggestions[idx]);
  }

  void dismissAutocomplete(String sessionId) {
    final item = _sessions.where((s) => s.id == sessionId).firstOrNull;
    if (item == null) return;
    _clearAutocompleteForSession(item);
  }

  void _clearAutocompleteForSession(TerminalSessionItem item) {
    if (item.autocompleteSuggestions.isNotEmpty ||
        item.autocompleteSelectedIndex != 0 ||
        item.autocompleteNavigated) {
      item.autocompleteSuggestions = const [];
      item.autocompleteSelectedIndex = 0;
      item.autocompleteNavigated = false;
      notifyListeners();
    }
  }

  void _recordCurrentCommandIfAny(TerminalSessionItem item) {
    if (item.phase != SessionPhase.connected ||
        item.sudoPromptLabel != null ||
        item.isInteractiveTuiActive) {
      return;
    }
    final buf = item.terminal.buffer;
    final y = buf.absoluteCursorY;
    if (y < 0 || y >= buf.lines.length) return;
    final line = buf.lines[y];
    final prefix = CommandAutocompleteEngine.extractCommandPrefix(
      lineBeforeCursor: line.getText(0, buf.cursorX),
      fullLineTrimmed: line.getText().trimRight(),
      shellKind: item.shellKind,
    );
    if (prefix == null ||
        !CommandAutocompleteEngine.shouldRecordInHistory(prefix)) {
      return;
    }
    final clean = prefix.trim();
    final nextDir = WorkingDirectoryTracker.applyCdCommand(
      currentDir: item.workingDirectory,
      command: clean,
      isLocal: item.isLocal,
      shellKind: item.shellKind,
      isWindowsLocal: _isWindowsHost,
    );
    if (nextDir != null) {
      _updateSessionWorkingDirectory(item, nextDir);
    }
    item.localHistory.remove(clean);
    item.localHistory.insert(0, clean);
    if (item.localHistory.length > 120) {
      item.localHistory.removeRange(120, item.localHistory.length);
    }
  }

  void _refreshAutocompleteSuggestions(
    TerminalSessionItem item, {
    bool notify = true,
  }) {
    List<AutocompleteSuggestion> next = const [];
    if (_autocompleteEnabled &&
        item.phase == SessionPhase.connected &&
        item.sudoPromptLabel == null &&
        !item.isInteractiveTuiActive) {
      final buf = item.terminal.buffer;
      final y = buf.absoluteCursorY;
      final monotonicY = _monotonicCursorY(buf);
      if (y >= 0 && y < buf.lines.length) {
        final line = buf.lines[y];
        final prefix = CommandAutocompleteEngine.extractCommandPrefix(
          lineBeforeCursor: line.getText(0, buf.cursorX),
          fullLineTrimmed: line.getText().trimRight(),
          shellKind: item.shellKind,
        );
        if (item.autocompleteSuppressedLineY != null &&
            item.autocompleteSuppressedLineY != monotonicY) {
          item.autocompleteSuppressedLineY = null;
          item.autocompleteSuppressedPrefix = null;
        }
        final suppressed =
            item.autocompleteSuppressedLineY == monotonicY &&
            prefix != null &&
            prefix.trim() == item.autocompleteSuppressedPrefix;
        if (!suppressed && item.autocompleteSuppressedPrefix != null) {
          // Clear suppression once the user edits past the accepted command
          if (prefix == null ||
              !item.autocompleteSuppressedPrefix!.startsWith(prefix.trim())) {
            item.autocompleteSuppressedLineY = null;
            item.autocompleteSuppressedPrefix = null;
          }
        }
        if (!suppressed && prefix != null && prefix.trimLeft().length >= 2) {
          next = CommandAutocompleteEngine.suggest(
            rawPrefix: prefix,
            localHistory: item.localHistory,
            remoteHistory: item.remoteHistory,
            snippets: _snippets,
            shellKind: item.shellKind,
          );
        }
      }
    }

    final prev = item.autocompleteSuggestions;
    var changed = prev.length != next.length;
    if (!changed) {
      for (var i = 0; i < prev.length; i++) {
        if (prev[i].fullText != next[i].fullText ||
            prev[i].insertSuffix != next[i].insertSuffix) {
          changed = true;
          break;
        }
      }
    }
    if (changed) {
      item.autocompleteSuggestions = next;
      item.autocompleteSelectedIndex = 0;
      item.autocompleteNavigated = false;
      if (notify) {
        notifyListeners();
      }
    }
  }

  Future<void> _loadRemoteHistoryInBackground(TerminalSessionItem item) async {
    if (item.remoteHistoryLoaded) return;
    item.remoteHistoryLoaded = true;
    try {
      final history = await backend.fetchRemoteHistory(item.id);
      if (_sessions.any((s) => s.id == item.id)) {
        item.remoteHistory = history;
        _refreshAutocompleteSuggestions(item);
      }
    } catch (_) {
      // Silently ignore on servers without standard shell history files
    }
  }

  void fillSudoPassword(String sessionId) {
    final item = _sessions.where((s) => s.id == sessionId).firstOrNull;
    if (item == null || !item.profile.hasStoredPassword) return;
    _clearSudoPromptForSession(item, ignoreCurrentLine: true);
    if (!backend.fillSudoPassword(sessionId) &&
        item.profile.password.isNotEmpty) {
      // Fallback for non-persisted mock/in-memory profiles
      backend.writeSession(
        sessionId,
        Uint8List.fromList(utf8.encode('${item.profile.password}\r')),
      );
    }
  }

  void dismissSudoPrompt(String sessionId) {
    final item = _sessions.where((s) => s.id == sessionId).firstOrNull;
    if (item == null) return;
    _clearSudoPromptForSession(item, ignoreCurrentLine: true);
  }

  int _monotonicCursorY(Buffer buf) =>
      buf.lines.absoluteStartIndex + buf.absoluteCursorY;

  void _clearSudoPromptForSession(
    TerminalSessionItem item, {
    bool ignoreCurrentLine = false,
  }) {
    if (ignoreCurrentLine) {
      final buf = item.terminal.buffer;
      final y = buf.absoluteCursorY;
      if (y >= 0 && y < buf.lines.length) {
        item.sudoPromptIgnoredLine = buf.lines[y];
        item.sudoPromptIgnoredMonotonicY = _monotonicCursorY(buf);
      }
    }
    if (item.sudoPromptLabel != null) {
      item.sudoPromptLabel = null;
      notifyListeners();
    }
  }

  void _inspectSudoPrompt(TerminalSessionItem item) {
    if (item.isLocal ||
        item.phase != SessionPhase.connected ||
        !item.profile.hasStoredPassword ||
        item.isInteractiveTuiActive) {
      if (item.sudoPromptLabel != null) {
        item.sudoPromptLabel = null;
        notifyListeners();
      }
      return;
    }

    final buf = item.terminal.buffer;
    final y = buf.absoluteCursorY;
    if (y < 0 || y >= buf.lines.length) return;

    final currentLine = buf.lines[y];
    final monotonicY = _monotonicCursorY(buf);
    final lineText = currentLine.getText(0, buf.cursorX);
    final match = SudoPromptDetector.matchLine(lineText);

    if (item.sudoPromptIgnoredLine != null &&
        (match == null ||
            item.sudoPromptIgnoredMonotonicY != monotonicY ||
            !identical(item.sudoPromptIgnoredLine, currentLine))) {
      item.sudoPromptIgnoredLine = null;
      item.sudoPromptIgnoredMonotonicY = null;
    }

    final isIgnored =
        item.sudoPromptIgnoredLine != null &&
        item.sudoPromptIgnoredMonotonicY == monotonicY &&
        identical(item.sudoPromptIgnoredLine, currentLine);
    final nextLabel = (match != null && !isIgnored) ? match.label : null;

    if (item.sudoPromptLabel != nextLabel) {
      item.sudoPromptLabel = nextLabel;
      notifyListeners();
    }
  }

  void _sendTerminalInput(String sessionId, String data) {
    if (data.isEmpty) return;

    final item = _sessions.where((s) => s.id == sessionId).firstOrNull;
    if (item != null &&
        (item.phase == SessionPhase.disconnected ||
            item.phase == SessionPhase.error)) {
      return;
    }
    if (item != null) {
      item.inputRevision++;
      if (item.pendingStartupCommand != null) {
        _cancelPendingStartupCommand(item);
      }
    }

    if (data == '\x1b' ||
        data.contains('\r') ||
        data.contains('\n') ||
        data.contains('\x03') ||
        data.contains('\x04')) {
      if (item != null) {
        if (data.contains('\r') || data.contains('\n')) {
          _recordCurrentCommandIfAny(item);
        }
        if (data != '\x1b') {
          _clearSudoPromptForSession(
            item,
            ignoreCurrentLine: item.sudoPromptLabel != null,
          );
        }
        _clearAutocompleteForSession(item);
      }
    } else if (item != null && item.autocompleteNavigated) {
      // Typing any regular character or Backspace drops popup activation so
      // subsequent Up/Down arrows return to native shell history navigation.
      item.autocompleteNavigated = false;
      item.autocompleteSelectedIndex = 0;
      notifyListeners();
    }

    if ((_ctrlArmed || _altArmed) && data.length == 1) {
      final code = data.codeUnitAt(0);
      final useCtrl = _ctrlArmed;
      final useAlt = _altArmed;
      _ctrlArmed = false;
      _altArmed = false;
      notifyListeners();

      final out = <int>[];
      if (useAlt) out.add(0x1b);
      if (useCtrl && code >= 0x40 && code <= 0x7f) {
        final ctrlByte = code & 0x1f;
        if (ctrlByte == 0x03 || ctrlByte == 0x04) {
          final item = _sessions.where((s) => s.id == sessionId).firstOrNull;
          if (item != null) {
            _clearSudoPromptForSession(
              item,
              ignoreCurrentLine: item.sudoPromptLabel != null,
            );
          }
        }
        out.add(ctrlByte);
      } else {
        out.addAll(utf8.encode(data));
      }
      backend.writeSession(sessionId, Uint8List.fromList(out));
      return;
    }

    backend.writeSession(sessionId, Uint8List.fromList(utf8.encode(data)));
  }

  static final RegExp _tailscaleUrlRegex = RegExp(
    r'https://login\.tailscale\.com/[^\s\r\n"<>'
    "'"
    r'\)]+',
  );
  static final RegExp _genericAuthUrlRegex = RegExp(
    r'(?:To authenticate|authenticate|verify)[^\r\n]{0,80}?(https://[^\s\r\n"<>'
    "'"
    r'\)]+)',
    caseSensitive: false,
  );

  static String? extractBrowserAuthUrl(String text) {
    final ts = _tailscaleUrlRegex.firstMatch(text);
    if (ts != null) return ts.group(0);
    final gen = _genericAuthUrlRegex.firstMatch(text);
    return gen?.group(1);
  }

  void dismissBrowserAuthUrl(String sessionId) {
    final item = _sessions.where((s) => s.id == sessionId).firstOrNull;
    if (item == null || item.browserAuthUrl == null) return;
    item.dismissedBrowserAuthUrl = item.browserAuthUrl;
    item.browserAuthUrl = null;
    notifyListeners();
  }

  /// Opens an `http(s)` URL in the OS default browser on desktop, or copies it
  /// to the clipboard on mobile. Returns `true` if a browser process was started.
  Future<bool> openExternalUrl(String rawUrl) async {
    final trimmed = rawUrl.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) {
      return false;
    }
    try {
      if (!kIsWeb && Platform.isWindows) {
        // Explicitly set workingDirectory to systemTemp and detach so the
        // spawned rundll32 / browser process never inherits the app install
        // directory as its CWD and locks the folder after Nexus SSH exits.
        await Process.start(
          'rundll32.exe',
          ['url.dll,FileProtocolHandler', trimmed],
          workingDirectory: Directory.systemTemp.path,
          runInShell: false,
          mode: ProcessStartMode.detached,
        );
        return true;
      }
      if (!kIsWeb && Platform.isMacOS) {
        await Process.start('open', [trimmed]);
        return true;
      }
      if (!kIsWeb && Platform.isLinux) {
        await Process.start('xdg-open', [trimmed]);
        return true;
      }
    } catch (_) {}
    await Clipboard.setData(ClipboardData(text: trimmed));
    return false;
  }

  void _inspectBrowserAuthPrompt(TerminalSessionItem item, String decoded) {
    final url = extractBrowserAuthUrl(decoded);
    if (url != null) {
      if (url != item.dismissedBrowserAuthUrl && item.browserAuthUrl != url) {
        item.browserAuthUrl = url;
        notifyListeners();
      }
      return;
    }
    // Auto-dismiss once the remote shell prompt appears after browser verification succeeds
    if (item.browserAuthUrl != null &&
        item.phase == SessionPhase.connected &&
        !decoded.contains('Tailscale') &&
        (decoded.contains(r'$ ') || decoded.contains('# '))) {
      item.browserAuthUrl = null;
      notifyListeners();
    }
  }

  void _cancelPendingStartupCommand(TerminalSessionItem item) {
    item.pendingStartupCommand = null;
    item.startupCommandFallbackTimer?.cancel();
    item.startupCommandFallbackTimer = null;
  }

  void _scheduleStartupCommandFallback(TerminalSessionItem item) {
    if (item.pendingStartupCommand == null) return;
    item.startupCommandFallbackTimer?.cancel();
    item.startupCommandFallbackTimer = Timer(
      startupCommandFallbackDelay,
      () {
        item.startupCommandFallbackTimer = null;
        if (_disposed ||
            item.pendingStartupCommand == null ||
            item.phase != SessionPhase.connected ||
            !item.sawStartupOutput ||
            item.isInteractiveTuiActive ||
            item.sudoPromptLabel != null ||
            item.browserAuthUrl != null ||
            _challenges.any((c) => c.sessionId == item.id) ||
            !_sessions.any((s) => s.id == item.id)) {
          return;
        }
        _dispatchPendingStartupCommand(item);
      },
    );
  }

  void _dispatchPendingStartupCommand(TerminalSessionItem item) {
    final rawCmd = item.pendingStartupCommand?.trim();
    _cancelPendingStartupCommand(item);
    if (rawCmd == null || rawCmd.isEmpty) return;

    final line = item.closeOnStartupCommandExit
        ? (item.shellKind == AutocompleteShellKind.cmd
              ? '$rawCmd & exit\r'
              : '$rawCmd; exit\r')
        : '$rawCmd\r';
    backend.writeSession(item.id, Uint8List.fromList(utf8.encode(line)));
  }

  void _inspectWorkingDirectoryAndRestore(TerminalSessionItem item) {
    if (item.phase != SessionPhase.connected ||
        item.isInteractiveTuiActive) {
      return;
    }
    final buf = item.terminal.buffer;
    final y = buf.absoluteCursorY;
    if (y < 0 || y >= buf.lines.length) return;
    final lineText = buf.lines[y].getText(0, buf.cursorX);

    // 1. If a CLI-launched session has a startup command waiting, send it as
    // soon as the first ready interactive shell prompt appears (Mode B).
    if (item.pendingStartupCommand != null &&
        item.sudoPromptLabel == null &&
        item.browserAuthUrl == null &&
        WorkingDirectoryTracker.looksLikeReadyShellPrompt(lineText)) {
      _dispatchPendingStartupCommand(item);
      return;
    }

    // 2. Passively extract unambiguous working directories from prompts.
    final parsedDir = WorkingDirectoryTracker.parseFromPromptLine(
      lineText,
      isLocal: item.isLocal,
      shellKind: item.shellKind,
      isWindowsLocal: _isWindowsHost,
    );
    if (parsedDir != null) {
      _updateSessionWorkingDirectory(item, parsedDir);
    }
  }

  static bool _containsVisibleTerminalOutput(Uint8List bytes) {
    var i = 0;
    while (i < bytes.length) {
      final b = bytes[i];
      if (b == 0x1B) {
        i++;
        if (i >= bytes.length) break;
        final next = bytes[i];
        if (next == 0x5B) {
          // CSI: ESC [ ... final byte 0x40..0x7E
          i++;
          while (i < bytes.length && (bytes[i] < 0x40 || bytes[i] > 0x7E)) {
            i++;
          }
          if (i < bytes.length) i++;
        } else if (next == 0x5D ||
            next == 0x50 ||
            next == 0x5E ||
            next == 0x5F) {
          // OSC / DCS / PM / APC: terminated by BEL (0x07) or ST (ESC \)
          i++;
          while (i < bytes.length) {
            if (bytes[i] == 0x07) {
              i++;
              break;
            }
            if (bytes[i] == 0x1B &&
                i + 1 < bytes.length &&
                bytes[i + 1] == 0x5C) {
              i += 2;
              break;
            }
            i++;
          }
        } else {
          i++;
        }
        continue;
      }
      if (b >= 0x21 && b != 0x7F) {
        return true;
      }
      i++;
    }
    return false;
  }

  void _handleOutputChunk(SessionOutputChunk chunk) {
    for (final s in _sessions) {
      if (s.id == chunk.sessionId) {
        s.appendRawBytes(chunk.bytes);
        final hasVisible =
            (!s.sawStartupOutput || (s.isLocal && !s.localShellReady)) &&
            _containsVisibleTerminalOutput(chunk.bytes);
        if (hasVisible) {
          s.sawStartupOutput = true;
          if (s.isLocal && !s.localShellReady) {
            s.localShellReady = true;
            notifyListeners();
          }
        }
        if (!s.isLocal &&
            (!s.terminal.buffer.isAltBuffer || s.browserAuthUrl != null)) {
          final text = utf8.decode(chunk.bytes, allowMalformed: true);
          _inspectBrowserAuthPrompt(s, text);
        }
        _inspectSudoPrompt(s);
        _inspectWorkingDirectoryAndRestore(s);
        _refreshAutocompleteSuggestions(s);
        return;
      }
    }
  }

  void _handleStatusEvent(SessionStatusEvent event) {
    if (event.phase == SessionPhase.verifyHostKey &&
        event.hostKeyPrompt != null) {
      final prompt = event.hostKeyPrompt!;
      if (autoAcceptHostKeys) {
        unawaited(
          backend.respondHostKey(
            requestId: prompt.requestId,
            accept: true,
            persist: true,
          ),
        );
        return;
      }
      final targetSession = _sessions
          .where((s) => s.id == prompt.sessionId)
          .firstOrNull;
      if (targetSession != null && targetSession.autoReconnecting) {
        targetSession.autoReconnectPausedForInteraction = true;
      }
      _pendingHostKeyPrompts.add(prompt);
      notifyListeners();
      return;
    }

    if (event.phase == SessionPhase.sftpProgress &&
        event.sftpProgress != null) {
      final prog = event.sftpProgress!;
      _sftpTransfers[prog.transferId] = prog;
      notifyListeners();
      if (prog.done) {
        Timer(const Duration(seconds: 3), () {
          if (_sftpTransfers.remove(prog.transferId) != null) {
            notifyListeners();
          }
        });
      }
      return;
    }

    final item = _sessions.where((s) => s.id == event.sessionId).firstOrNull;
    if (item == null) return;

    if (event.authChallenge case final challenge?) {
      _challenges.add(challenge);
      if (item.autoReconnecting) {
        item.autoReconnectPausedForInteraction = true;
      }
    } else if (event.phase != SessionPhase.connecting) {
      _challenges.removeWhere((c) => c.sessionId == item.id);
    }
    if (event.phase == SessionPhase.disconnected ||
        event.phase == SessionPhase.error) {
      item.connectionRevision++;
      if (remoteAction?.sessionId == item.id) remoteAction = null;
    }
    if (event.serverFingerprint != null) {
      item.serverFingerprint = event.serverFingerprint;
    }
    if (event.authUsed != null) {
      item.authUsed = event.authUsed;
    }
    if (event.latencyMs != null) {
      item.latencyMs = event.latencyMs;
    }

    switch (event.phase) {
      case SessionPhase.connecting:
      case SessionPhase.verifyHostKey:
      case SessionPhase.sftpProgress:
        item.phase = event.phase;
        item.statusMessage = event.message;
      case SessionPhase.connected:
        _clearAutoReconnectState(item, clearExhausted: true);
        item.hasConnectedOnce = true;
        item.userDisconnectRequested = false;
        item.lastDisconnectKind = null;
        item.showReconnectBanner = false;
        item.phase = SessionPhase.connected;
        item.sawStartupOutput = false;
        item.statusMessage = event.message;
        final curCols = item.terminal.viewWidth;
        final curRows = item.terminal.viewHeight;
        if (curCols > 0 &&
            curRows > 0 &&
            (curCols != item.lastCols ||
                curRows != item.lastRows ||
                curCols != item.lastSentCols ||
                curRows != item.lastSentRows)) {
          _scheduleBackendResize(
            item,
            cols: curCols,
            rows: curRows,
            immediate: true,
            force: true,
          );
        }
        if (!item.isLocal) {
          _writeBannerLine(
            item.terminal,
            '\x1b[1;32m✔ 已连接\x1b[0;38;5;244m · ${event.authUsed ?? 'ssh'} · ${event.latencyMs ?? 0}ms · ${event.serverFingerprint ?? ''}\x1b[0m\r\n',
          );
          unawaited(refreshHosts());
          unawaited(_loadRemoteHistoryInBackground(item));
        }
        if (item.pendingStartupCommand != null) {
          _scheduleStartupCommandFallback(item);
        }
      case SessionPhase.disconnected:
        _cancelPendingStartupCommand(item);
        if ((item.isLocal ||
                (item.closeOnStartupCommandExit &&
                    event.disconnectKind == DisconnectKind.shellExited)) &&
            !item.pendingLazyConnect) {
          closeSessionTab(item.id);
          return;
        }
        item.sudoPromptLabel = null;
        item.sudoPromptIgnoredLine = null;
        item.sudoPromptIgnoredMonotonicY = null;
        item.browserAuthUrl = null;
        item.autocompleteSuggestions = const [];
        item.remoteHistoryLoaded = false;
        item.lastDisconnectKind = event.disconnectKind;

        if (item.autoReconnecting) {
          if (item.userDisconnectRequested ||
              event.disconnectKind == DisconnectKind.userInitiated) {
            _clearAutoReconnectState(item, clearExhausted: true);
            item.phase = SessionPhase.disconnected;
            item.statusMessage = event.message;
            item.showReconnectBanner = false;
            _writeBannerLine(
              item.terminal,
              '\r\n\x1b[38;5;244m[会话已断开: ${event.message}]\x1b[0m',
            );
          } else {
            _handleAutoReconnectFailure(
              item,
              message: event.message,
              retryable: true,
            );
            return;
          }
        } else if (item.hasConnectedOnce &&
            _isUnexpectedDisconnect(item, event)) {
          _writeBannerLine(
            item.terminal,
            '\r\n\x1b[38;5;244m[连接中断: ${event.message}，准备自动重连...]\x1b[0m',
          );
          _scheduleAutoReconnect(item, attempt: 1, reason: event.message);
          return;
        } else {
          _clearAutoReconnectState(item, clearExhausted: true);
          item.phase = SessionPhase.disconnected;
          item.statusMessage = event.message;
          item.showReconnectBanner = false;
          final codeSuffix = event.exitCode != null
              ? ' (exit ${event.exitCode})'
              : '';
          _writeBannerLine(
            item.terminal,
            '\r\n\x1b[38;5;244m[会话已断开: ${event.message}$codeSuffix]\x1b[0m',
          );
        }
      case SessionPhase.error:
        _cancelPendingStartupCommand(item);
        item.sudoPromptLabel = null;
        item.sudoPromptIgnoredLine = null;
        item.sudoPromptIgnoredMonotonicY = null;
        item.browserAuthUrl = null;
        item.autocompleteSuggestions = const [];
        item.remoteHistoryLoaded = false;
        if (item.autoReconnecting) {
          if (item.userDisconnectRequested) {
            _clearAutoReconnectState(item, clearExhausted: true);
            item.phase = SessionPhase.disconnected;
            item.statusMessage = '已主动断开连接';
            item.showReconnectBanner = false;
          } else {
            _handleAutoReconnectFailure(
              item,
              message: event.message,
              retryable: event.retryable,
            );
            return;
          }
        } else {
          _clearAutoReconnectState(item, clearExhausted: true);
          item.phase = SessionPhase.error;
          item.statusMessage = event.message;
          item.showReconnectBanner = true;
          _writeBannerLine(
            item.terminal,
            '\r\n\x1b[1;31m✖ 连接错误: ${event.message}\x1b[0m',
          );
        }
    }

    notifyListeners();
  }

  void _writeBannerLine(Terminal terminal, String text) {
    terminal.write('$text\r\n');
  }

  @override
  void dispose() {
    _disposed = true;
    appLockController.removeListener(notifyListeners);
    appLockController.dispose();
    updateController.removeListener(notifyListeners);
    updateController.dispose();
    closePromptListenable.dispose();
    _workspaceSaveDebounceTimer?.cancel();
    _clipboardClearTimer?.cancel();
    _contextMenuService.dispose();
    _desktopAdapter.dispose();
    _outputSub.cancel();
    _statusSub.cancel();
    for (final s in _sessions) {
      backend.disconnectSession(s.id);
      s.dispose();
    }
    backend.dispose();
    super.dispose();
  }
}

class _ImmediateTerminalStringSink extends StringConversionSinkBase {
  _ImmediateTerminalStringSink(this._onChunk);

  final void Function(String chunk) _onChunk;

  @override
  void add(String str) {
    if (str.isNotEmpty) {
      _onChunk(str);
    }
  }

  @override
  void addSlice(String str, int start, int end, bool isLast) {
    if (end > start) {
      _onChunk(str.substring(start, end));
    }
  }

  @override
  void close() {}
}
