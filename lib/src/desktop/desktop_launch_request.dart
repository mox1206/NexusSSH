import 'package:flutter/foundation.dart';
import 'package:nexus_ssh/src/desktop/desktop_context_menu_service.dart';
import 'package:nexus_ssh/src/terminal/command_autocomplete.dart';

/// Parsed desktop CLI launch intent shared by cold starts (`main(args)`) and
/// warm single-instance activations (e.g. Windows `WM_COPYDATA` forwarding).
///
/// Supported examples:
/// - `nexus-ssh -H "Prod API" -- /test/myshell.sh`
/// - `nexus-ssh --host prod --cwd /srv/app -c "bash /test/myshell.sh --env prod"`
/// - `nexus-ssh -H prod /test/myshell.sh --env prod -v`
/// - `nexus-ssh -H prod --snippet "重启服务"`
/// - `nexus-ssh --local --shell pwsh --cwd D:\work -- "python app.py"`
/// - `nexus-ssh --open-local D:\work` (legacy Explorer context-menu flag)
@immutable
class DesktopLaunchRequest {
  const DesktopLaunchRequest({
    this.host,
    this.openLocal = false,
    this.shell,
    this.cwd,
    this.command,
    this.commandArgs = const [],
    this.snippet,
    this.closeOnExit = false,
  });

  /// Saved host ID, saved host name, or quick-connect address (`user@host[:port]`).
  final String? host;

  /// True when explicitly opening a local terminal (`--local` or `--open-local`).
  final bool openLocal;

  /// Optional local shell selector (`pwsh`, `powershell`, `cmd`, `wsl`, etc.).
  final String? shell;

  /// Optional initial working directory (local path or remote POSIX path).
  final String? cwd;

  /// Explicit single command string (`-c` / `--cmd`) or default POSIX-formatted
  /// representation of [commandArgs].
  final String? command;

  /// Raw multi-argument command tokens captured from `-- <args...>` or trailing
  /// positional tokens, preserved so they can be quoted accurately for the
  /// target shell (POSIX, PowerShell, or CMD).
  final List<String> commandArgs;

  /// Optional saved snippet title or ID to execute once the interactive shell is ready.
  final String? snippet;

  /// When true, exits and closes the session tab automatically after [command]/[snippet] finishes.
  final bool closeOnExit;

  bool get isValidTarget =>
      openLocal || (host != null && host!.trim().isNotEmpty);

  /// Formats the startup command appropriately for [shellKind].
  String? formatCommandForShell(AutocompleteShellKind shellKind) {
    if (commandArgs.isNotEmpty) {
      return formatCommandTokens(commandArgs, shellKind: shellKind);
    }
    return command;
  }

  /// Parses raw CLI arguments into a [DesktopLaunchRequest], or returns `null`
  /// when no actionable session launch flags are present.
  static DesktopLaunchRequest? parseFromArgs(List<String> args) {
    if (args.isEmpty) return null;

    String? host;
    bool openLocal = false;
    String? shell;
    String? cwd;
    String? explicitCommand;
    String? snippet;
    bool closeOnExit = false;
    final trailingTokens = <String>[];

    bool afterDoubleDash = false;
    for (var i = 0; i < args.length; i++) {
      final arg = args[i];
      // Once `--` is seen, OR once a positional command has started after a
      // resolved target, every remaining token (including `-v` / `--env`) is
      // forwarded verbatim as part of the target command/script arguments.
      if (afterDoubleDash || trailingTokens.isNotEmpty) {
        trailingTokens.add(arg);
        continue;
      }
      if (arg == '--') {
        afterDoubleDash = true;
        continue;
      }

      if (arg == '--open-local' && i + 1 < args.length) {
        openLocal = true;
        cwd = DesktopContextMenuService.sanitizeLaunchDirectory(args[++i]);
        continue;
      }
      if (arg.startsWith('--open-local=')) {
        openLocal = true;
        cwd = DesktopContextMenuService.sanitizeLaunchDirectory(
          arg.substring('--open-local='.length),
        );
        continue;
      }
      if (arg == '--local' || arg == '-L') {
        openLocal = true;
        continue;
      }
      if ((arg == '--host' || arg == '-H' || arg == '--connect') &&
          i + 1 < args.length) {
        host = _sanitizeSingleLine(args[++i]);
        continue;
      }
      if (arg.startsWith('--host=')) {
        host = _sanitizeSingleLine(arg.substring('--host='.length));
        continue;
      }
      if (arg.startsWith('--connect=')) {
        host = _sanitizeSingleLine(arg.substring('--connect='.length));
        continue;
      }
      if ((arg == '--shell' || arg == '-s') && i + 1 < args.length) {
        shell = _sanitizeSingleLine(args[++i]);
        openLocal = true;
        continue;
      }
      if (arg.startsWith('--shell=')) {
        shell = _sanitizeSingleLine(arg.substring('--shell='.length));
        openLocal = true;
        continue;
      }
      if ((arg == '--cwd' || arg == '-d') && i + 1 < args.length) {
        cwd = DesktopContextMenuService.sanitizeLaunchDirectory(args[++i]);
        continue;
      }
      if (arg.startsWith('--cwd=')) {
        cwd = DesktopContextMenuService.sanitizeLaunchDirectory(
          arg.substring('--cwd='.length),
        );
        continue;
      }
      if ((arg == '--cmd' || arg == '--command' || arg == '-c') &&
          i + 1 < args.length) {
        explicitCommand = _sanitizeCommand(args[++i]);
        continue;
      }
      if (arg.startsWith('--cmd=')) {
        explicitCommand = _sanitizeCommand(arg.substring('--cmd='.length));
        continue;
      }
      if (arg.startsWith('--command=')) {
        explicitCommand = _sanitizeCommand(arg.substring('--command='.length));
        continue;
      }
      if (arg == '--snippet' && i + 1 < args.length) {
        snippet = _sanitizeSingleLine(args[++i]);
        continue;
      }
      if (arg.startsWith('--snippet=')) {
        snippet = _sanitizeSingleLine(arg.substring('--snippet='.length));
        continue;
      }
      if (arg == '--close-on-exit' || arg == '--exit-on-done') {
        closeOnExit = true;
        continue;
      }

      if (!arg.startsWith('-') && (host != null || openLocal)) {
        trailingTokens.add(arg);
      }
    }

    final cleanedTokens = <String>[];
    if (explicitCommand == null) {
      for (final token in trailingTokens) {
        final cleaned = _sanitizeCommand(token);
        if (cleaned == null) {
          // Reject the whole command if any token contains raw control chars.
          cleanedTokens.clear();
          break;
        }
        cleanedTokens.add(cleaned);
      }
    }

    final command =
        explicitCommand ??
        formatCommandTokens(
          cleanedTokens,
          shellKind: AutocompleteShellKind.linuxPosix,
        );

    final req = DesktopLaunchRequest(
      host: host,
      openLocal: openLocal && host == null,
      shell: shell,
      cwd: cwd,
      command: command,
      commandArgs: List.unmodifiable(cleanedTokens),
      snippet: snippet,
      closeOnExit: closeOnExit,
    );
    return req.isValidTarget ? req : null;
  }

  /// Formats [tokens] into a single executable line using shell-appropriate
  /// quoting so Windows CMD (`"..."`), PowerShell (`'...'` with `''`), and
  /// POSIX shells (`'...'` with `'\''`) all execute multi-argument scripts safely.
  static String? formatCommandTokens(
    List<String> tokens, {
    required AutocompleteShellKind shellKind,
  }) {
    if (tokens.isEmpty) return null;
    if (tokens.length == 1) {
      return _sanitizeCommand(tokens.first);
    }
    final out = <String>[];
    for (final raw in tokens) {
      final token = _sanitizeCommand(raw);
      if (token == null) return null;
      switch (shellKind) {
        case AutocompleteShellKind.cmd:
          if (RegExp(r'[\s"&|<>^()]').hasMatch(token)) {
            out.add('"${token.replaceAll('"', r'\"')}"');
          } else {
            out.add(token);
          }
        case AutocompleteShellKind.powershell:
          if (RegExp(r'''[\s"'`$&|;<>()\[\]{}*?!@#,]''').hasMatch(token)) {
            out.add("'${token.replaceAll("'", "''")}'");
          } else {
            out.add(token);
          }
        case AutocompleteShellKind.linuxPosix:
        case AutocompleteShellKind.unixPosix:
          if (RegExp(r'''[\s"'\\$`;&|<>()\[\]{}*?!]''').hasMatch(token)) {
            out.add("'${token.replaceAll("'", r"'\''")}'");
          } else {
            out.add(token);
          }
      }
    }
    return out.isEmpty ? null : out.join(' ');
  }

  static String? _sanitizeSingleLine(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    for (final code in trimmed.codeUnits) {
      if (code < 0x20 || code == 0x7f) return null;
    }
    return trimmed;
  }

  static String? _sanitizeCommand(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    // Disallow NUL / raw ESC / CR / LF injection in single-command CLI input
    for (final code in trimmed.codeUnits) {
      if (code < 0x20 || code == 0x7f) return null;
    }
    return trimmed;
  }

  @override
  bool operator ==(Object other) =>
      other is DesktopLaunchRequest &&
      other.host == host &&
      other.openLocal == openLocal &&
      other.shell == shell &&
      other.cwd == cwd &&
      other.command == command &&
      listEquals(other.commandArgs, commandArgs) &&
      other.snippet == snippet &&
      other.closeOnExit == closeOnExit;

  @override
  int get hashCode => Object.hash(
    host,
    openLocal,
    shell,
    cwd,
    command,
    Object.hashAll(commandArgs),
    snippet,
    closeOnExit,
  );

  @override
  String toString() =>
      'DesktopLaunchRequest(host: $host, openLocal: $openLocal, shell: $shell, cwd: $cwd, command: $command, commandArgs: $commandArgs, snippet: $snippet, closeOnExit: $closeOnExit)';
}
