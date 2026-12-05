import 'package:nexus_ssh/src/terminal/command_autocomplete.dart';
import 'package:nexus_ssh/src/terminal/sudo_prompt_detector.dart';

/// Tracks and normalizes terminal working directories across OSC 7 / OSC 9;9,
/// OSC window titles, standard shell prompts, and explicit `cd` commands.
class WorkingDirectoryTracker {
  WorkingDirectoryTracker._();

  static final RegExp _windowsDrivePathRegex = RegExp(r'^[A-Za-z]:[\\/]');
  static final RegExp _oscWindowsUriPathRegex = RegExp(r'^/[A-Za-z]:/');
  static final RegExp _msysDrivePathRegex = RegExp(r'^/([A-Za-z])(?:/(.*))?$');

  /// Parses OSC 7 (`file://host/path`) or Windows OSC 9;9 (`D:\path`) values.
  static String? parseOscDirectory(
    String rawValue, {
    bool isWindowsLocal = false,
  }) {
    final trimmed = rawValue.trim();
    if (trimmed.isEmpty || _containsControlChars(trimmed)) return null;

    if (trimmed.toLowerCase().startsWith('file://')) {
      final uri = Uri.tryParse(trimmed);
      if (uri == null) return null;
      String decoded;
      try {
        decoded = Uri.decodeFull(uri.path);
      } catch (_) {
        decoded = uri.path;
      }
      if (decoded.isEmpty || _containsControlChars(decoded)) return null;
      if (_oscWindowsUriPathRegex.hasMatch(decoded)) {
        final win = decoded.substring(1).replaceAll('/', r'\');
        return _normalizeWindowsPath(win);
      }
      if (decoded.startsWith('/')) {
        return _normalizePosixPath(decoded);
      }
      return null;
    }

    if (_windowsDrivePathRegex.hasMatch(trimmed)) {
      return _normalizeWindowsPath(trimmed);
    }
    if (trimmed == '~' || trimmed.startsWith('~/')) {
      return _normalizePosixPath(trimmed);
    }
    if (trimmed.startsWith('/')) {
      if (isWindowsLocal) {
        final msys = _msysDrivePathRegex.firstMatch(trimmed);
        if (msys != null) {
          final drive = msys.group(1)!.toUpperCase();
          final rest = (msys.group(2) ?? '').replaceAll('/', r'\');
          return rest.isEmpty ? '$drive:\\' : _normalizeWindowsPath('$drive:\\$rest');
        }
      }
      return _normalizePosixPath(trimmed);
    }
    return null;
  }

  /// Extracts a full or home-relative directory from an OSC 0/2 terminal title,
  /// such as `ubuntu@prod: /var/log/nginx` or `root@srv: ~/app`.
  static String? parseFromTitle(
    String title, {
    required bool isLocal,
    bool isWindowsLocal = false,
  }) {
    final trimmed = title.trim();
    if (trimmed.isEmpty || trimmed.length > 260 || _containsControlChars(trimmed)) {
      return null;
    }

    // Standard Linux/macOS bash/zsh title: `user@host: /path` or `user@host: ~/path`
    final colonMatch = RegExp(
      r'^[^\s:@]+@[^\s:]+:\s*(~(?:/[^\r\n]*)?|/[^\r\n]*)$',
    ).firstMatch(trimmed);
    if (colonMatch != null) {
      return _normalizePosixPath(colonMatch.group(1)!.trim());
    }

    // Bare POSIX absolute or home-relative title (avoiding commands like `vim /etc/hosts`)
    if (trimmed == '~' ||
        trimmed.startsWith('~/') ||
        (trimmed.startsWith('/') && !trimmed.contains(' - '))) {
      return _normalizePosixPath(trimmed);
    }

    if (isLocal && isWindowsLocal) {
      // Windows Terminal / PowerShell / CMD titles sometimes contain a bare drive path
      final winMatch = RegExp(r'([A-Za-z]:\\[^\r\n"]*)$').firstMatch(trimmed);
      if (winMatch != null) {
        final candidate = winMatch.group(1)!.trim();
        // Reject executable paths like `C:\Windows\System32\cmd.exe`
        if (!RegExp(r'\.(exe|com|bat|cmd|ps1)$', caseSensitive: false)
            .hasMatch(candidate)) {
          return _normalizeWindowsPath(candidate);
        }
      }
    }

    return null;
  }

  /// Extracts an unambiguous working directory from the current shell prompt line.
  static String? parseFromPromptLine(
    String lineBeforeCursor, {
    required bool isLocal,
    required AutocompleteShellKind shellKind,
    bool isWindowsLocal = false,
  }) {
    final trimmed = lineBeforeCursor.trimRight();
    if (trimmed.isEmpty || trimmed.length > 320 || _containsControlChars(trimmed)) {
      return null;
    }
    if (SudoPromptDetector.matchLine(trimmed) != null) return null;

    if (shellKind == AutocompleteShellKind.powershell) {
      final ps = RegExp(
        r'^(?:\([^)]+\)\s*)*PS\s+([A-Za-z]:\\[^>\r\n]*|/(?:[^>\r\n]*)?)>(?:\s.*)?$',
      ).firstMatch(trimmed);
      if (ps != null) {
        final dir = ps.group(1)!.trim();
        if (_windowsDrivePathRegex.hasMatch(dir)) {
          return _normalizeWindowsPath(dir);
        }
        if (dir.startsWith('/')) {
          return _normalizePosixPath(dir);
        }
      }
      return null;
    }

    if (shellKind == AutocompleteShellKind.cmd) {
      final cmd = RegExp(
        r'^(?:\([^)]+\)\s*)*([A-Za-z]:\\[^>\r\n]*)>(?:\s.*)?$',
      ).firstMatch(trimmed);
      if (cmd != null) {
        return _normalizeWindowsPath(cmd.group(1)!.trim());
      }
      return null;
    }

    // POSIX / SSH / WSL / Git Bash prompts:
    // 1. `user@host:/var/log/nginx$ ...` or `(venv) user@host:~/app# ...`
    final userHostPosix = RegExp(
      r'^(?:\([^)]+\)\s*)*[\[\(\{]?[^\s@:/\\]+@[^\s:/\\]+:(~(?:/[^\s\$#%>\]\)]*)?|/(?:[^\s\$#%>\]\)]*)?)[\]\)\}]?[\$#%>](?:\s.*)?$',
    ).firstMatch(trimmed);
    if (userHostPosix != null) {
      final rawDir = userHostPosix.group(1)!.trim();
      if (isLocal && isWindowsLocal) {
        final msys = _msysDrivePathRegex.firstMatch(rawDir);
        if (msys != null) {
          final drive = msys.group(1)!.toUpperCase();
          final rest = (msys.group(2) ?? '').replaceAll('/', r'\');
          return rest.isEmpty ? '$drive:\\' : _normalizeWindowsPath('$drive:\\$rest');
        }
      }
      return _normalizePosixPath(rawDir);
    }

    // 2. Git Bash / MSYS2 style: `user@PC MINGW64 /d/git/ssh (main)`
    if (isLocal && isWindowsLocal) {
      final mingw = RegExp(
        r'^[^\s@]+@[^\s]+\s+(?:MINGW\d+|MSYS|UCRT\d+|CLANG\d+)\s+(~(?:/[^\s]*)?|/[^\s]*)',
      ).firstMatch(trimmed);
      if (mingw != null) {
        final rawDir = mingw.group(1)!.trim();
        final msys = _msysDrivePathRegex.firstMatch(rawDir);
        if (msys != null) {
          final drive = msys.group(1)!.toUpperCase();
          final rest = (msys.group(2) ?? '').replaceAll('/', r'\');
          return rest.isEmpty ? '$drive:\\' : _normalizeWindowsPath('$drive:\\$rest');
        }
        return _normalizePosixPath(rawDir);
      }
    }

    // 3. Bare full/home path prompt: `~/projects/app $` or `/etc/nginx #` or `~/app ❯`
    final barePosix = RegExp(
      r'^(?:\([^)]+\)\s*)*(~(?:/[^\s\$#%❯➜>]*)?|/(?:[^\s\$#%❯➜>]*)?)\s*(?:\([^)]+\)\s*)?[\$#%❯➜>](?:\s.*)?$',
    ).firstMatch(trimmed);
    if (barePosix != null) {
      return _normalizePosixPath(barePosix.group(1)!.trim());
    }

    return null;
  }

  /// Tracks simple interactive `cd` commands entered by the user when the shell
  /// does not emit OSC 7 or display full paths in its prompt (e.g. CentOS `[user@host dir]#`).
  static String? applyCdCommand({
    required String currentDir,
    required String command,
    required bool isLocal,
    required AutocompleteShellKind shellKind,
    bool isWindowsLocal = false,
  }) {
    final trimmed = command.trim();
    if (trimmed.isEmpty) return null;

    // Ignore compound commands, subshells, variables, globs, or pipes
    if (RegExp(r'[;&|`$*?<>]').hasMatch(trimmed)) return null;

    final lower = trimmed.toLowerCase();
    if (lower == 'cd' || lower == 'cd ~') {
      if (isLocal &&
          isWindowsLocal &&
          (shellKind == AutocompleteShellKind.powershell ||
              shellKind == AutocompleteShellKind.cmd)) {
        return null;
      }
      return '~';
    }

    final cdMatch = RegExp(r'^cd\s+(?:/d\s+)?(.+)$', caseSensitive: false)
        .firstMatch(trimmed);
    if (cdMatch == null) return null;

    var arg = cdMatch.group(1)!.trim();
    if (arg == '-' || arg.isEmpty) return null;
    if (arg.startsWith('-- ')) {
      arg = arg.substring(3).trim();
    }
    if (arg.startsWith('-')) return null;

    // Unquote single- or double-quoted single path argument
    if ((arg.startsWith('"') && arg.endsWith('"') && arg.length >= 2) ||
        (arg.startsWith("'") && arg.endsWith("'") && arg.length >= 2)) {
      arg = arg.substring(1, arg.length - 1);
    } else if (arg.contains(' ')) {
      // Unquoted multiple arguments (e.g. `cd foo bar`) — ignore
      return null;
    }

    if (arg.isEmpty || _containsControlChars(arg)) return null;

    if (isLocal &&
        isWindowsLocal &&
        (shellKind == AutocompleteShellKind.powershell ||
            shellKind == AutocompleteShellKind.cmd)) {
      if (_windowsDrivePathRegex.hasMatch(arg)) {
        return _normalizeWindowsPath(arg);
      }
      if (currentDir.isNotEmpty && _windowsDrivePathRegex.hasMatch(currentDir)) {
        return _joinWindowsPath(currentDir, arg);
      }
      return null;
    }

    // POSIX path resolution
    if (arg == '~' || arg.startsWith('~/')) {
      return _normalizePosixPath(arg);
    }
    if (arg.startsWith('/')) {
      return _normalizePosixPath(arg);
    }
    if (currentDir.startsWith('/') ||
        currentDir == '~' ||
        currentDir.startsWith('~/')) {
      return _joinPosixPath(currentDir, arg);
    }
    return null;
  }

  /// Returns true when the current line looks like an interactive shell prompt
  /// ready to accept a restored `cd` command.
  static bool looksLikeReadyShellPrompt(String lineBeforeCursor) {
    final trimmed = lineBeforeCursor.trim();
    if (trimmed.isEmpty || trimmed.length > 220) return false;
    if (SudoPromptDetector.matchLine(trimmed) != null) return false;

    final lower = trimmed.toLowerCase();
    if (lower.contains('password') ||
        lower.contains('passphrase') ||
        lower.contains('verification code') ||
        lower.contains('continue connecting') ||
        lower.contains('login:')) {
      return false;
    }

    // Common prompt endings: `$`, `#`, `%`, `>`, `❯`, `➜`
    return RegExp(r'[\$#%>❯➜]\s*$').hasMatch(lineBeforeCursor) &&
        !trimmed.startsWith('---') &&
        !trimmed.startsWith('===');
  }

  /// Builds a shell-safe POSIX `cd` command without clearing the terminal.
  /// Returns `null` when [remoteDir] is empty, home (`~`), or unsafe.
  static String? buildRemoteRestoreCdCommand(String remoteDir) {
    final dir = remoteDir.trim();
    if (dir.isEmpty || dir == '~' || dir == '.' || _containsControlChars(dir)) {
      return null;
    }

    if (dir.startsWith('~/')) {
      final suffix = dir.substring(2);
      if (suffix.isEmpty) return null;
      return 'cd -- "\$HOME"/${_posixSingleQuote(suffix)}';
    }
    if (dir.startsWith('/')) {
      return 'cd -- ${_posixSingleQuote(dir)}';
    }
    return null;
  }

  /// Validates a candidate remote path for SFTP initial navigation.
  static String? normalizeRemoteSftpPath(String rawPath) {
    final dir = rawPath.trim();
    if (dir.isEmpty || _containsControlChars(dir)) return null;
    if (dir == '~' || dir.startsWith('~/') || dir.startsWith('/')) {
      return _normalizePosixPath(dir);
    }
    return null;
  }

  static bool _containsControlChars(String value) {
    for (final code in value.codeUnits) {
      if (code < 0x20 || code == 0x7f) return true;
    }
    return false;
  }

  static String _posixSingleQuote(String value) {
    return "'${value.replaceAll("'", "'\\''")}'";
  }

  static String _normalizePosixPath(String raw) {
    var path = raw.trim();
    if (path == '~' || path == '~/') return '~';
    final isHome = path.startsWith('~/');
    final body = isHome ? path.substring(2) : path;
    final parts = <String>[];
    for (final seg in body.split('/')) {
      if (seg.isEmpty || seg == '.') continue;
      if (seg == '..') {
        if (parts.isNotEmpty) {
          parts.removeLast();
        } else if (isHome) {
          // Cannot resolve above `~` without knowing $HOME — stay safe
          return '~';
        }
      } else {
        parts.add(seg);
      }
    }
    if (isHome) {
      return parts.isEmpty ? '~' : '~/${parts.join('/')}';
    }
    return '/${parts.join('/')}';
  }

  static String _joinPosixPath(String base, String relative) {
    final cleanBase = base.endsWith('/') && base.length > 1
        ? base.substring(0, base.length - 1)
        : base;
    return _normalizePosixPath('$cleanBase/$relative');
  }

  static String _normalizeWindowsPath(String raw) {
    var path = raw.trim().replaceAll('/', r'\');
    if (path.length >= 2 && path[1] == ':') {
      path = path[0].toUpperCase() + path.substring(1);
    }
    final drive = path.substring(0, 2);
    final rest = path.length > 2 ? path.substring(2) : r'\';
    final parts = <String>[];
    for (final seg in rest.split(r'\')) {
      if (seg.isEmpty || seg == '.') continue;
      if (seg == '..') {
        if (parts.isNotEmpty) parts.removeLast();
      } else {
        parts.add(seg);
      }
    }
    return parts.isEmpty ? '$drive\\' : '$drive\\${parts.join(r'\')}';
  }

  static String _joinWindowsPath(String base, String relative) {
    final cleanRel = relative.replaceAll('/', r'\');
    if (cleanRel.startsWith(r'\')) {
      final drive = base.substring(0, 2);
      return _normalizeWindowsPath('$drive$cleanRel');
    }
    return _normalizeWindowsPath('$base\\$cleanRel');
  }
}
