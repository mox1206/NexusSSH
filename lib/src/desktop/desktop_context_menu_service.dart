import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:nexus_ssh/src/desktop/desktop_launch_request.dart';

/// Abstraction for desktop file-manager context menu integration and
/// single-instance external launch forwarding (`--open-local <dir>` and CLI args).
abstract class DesktopContextMenuService {
  bool get isSupported;
  String get platformHint;

  Future<bool> isEnabled();
  Future<bool> setEnabled(bool enabled);

  /// Registers a callback invoked when a secondary launch forwards a directory
  /// to open a local terminal tab in the already-running desktop window.
  void setExternalOpenLocalHandler(void Function(String cwd)? handler);

  /// Registers a callback invoked when a secondary launch forwards arbitrary
  /// CLI launch arguments (e.g. `-H prod -- /test/myshell.sh`) to the running window.
  void setExternalLaunchHandler(
    void Function(DesktopLaunchRequest request)? handler,
  );

  void dispose();

  /// Parses `--open-local <path>` or `--open-local=<path>` from CLI arguments.
  static String? parseOpenLocalCwdFromArgs(List<String> args) {
    const prefix = '--open-local=';
    for (var i = 0; i < args.length; i++) {
      final arg = args[i];
      if (arg == '--open-local' && i + 1 < args.length) {
        return sanitizeLaunchDirectory(args[i + 1]);
      }
      if (arg.startsWith(prefix)) {
        return sanitizeLaunchDirectory(arg.substring(prefix.length));
      }
    }
    return null;
  }

  /// Normalizes directory paths passed from Windows File Explorer (`%V` / `%1`)
  /// or Linux file managers.
  ///
  /// Specifically fixes the classic Windows `CommandLineToArgvW` quirk where a
  /// root drive token like `"D:\"` at the end of a command line is parsed as
  /// `D:"` because `\"` is interpreted as an escaped quote.
  static String? sanitizeLaunchDirectory(String raw) {
    var value = raw.trim();
    if (value.isEmpty) return null;

    // Handle Windows root drive quirk: `"D:\"` -> `D:"`
    if (RegExp(r'^[A-Za-z]:"$').hasMatch(value)) {
      return '${value[0].toUpperCase()}:\\';
    }

    // Strip paired outer quotes if present
    if (value.length >= 2 &&
        ((value.startsWith('"') && value.endsWith('"')) ||
            (value.startsWith("'") && value.endsWith("'")))) {
      value = value.substring(1, value.length - 1).trim();
    }

    // Handle trailing stray quote caused by `\"` at end of a directory path
    if (value.endsWith('"') && !value.startsWith('"')) {
      value = '${value.substring(0, value.length - 1)}\\';
    }

    if (RegExp(r'^[A-Za-z]:$').hasMatch(value)) {
      value = '${value[0].toUpperCase()}:\\';
    }

    if (value.isEmpty) return null;
    for (final code in value.codeUnits) {
      if (code < 0x20 || code == 0x7f) return null;
    }
    return value;
  }
}

class NoopDesktopContextMenuService implements DesktopContextMenuService {
  const NoopDesktopContextMenuService();

  @override
  bool get isSupported => false;

  @override
  String get platformHint => '';

  @override
  Future<bool> isEnabled() async => false;

  @override
  Future<bool> setEnabled(bool enabled) async => false;

  @override
  void setExternalOpenLocalHandler(void Function(String cwd)? handler) {}

  @override
  void setExternalLaunchHandler(
    void Function(DesktopLaunchRequest request)? handler,
  ) {}

  @override
  void dispose() {}
}

class NativeDesktopContextMenuService implements DesktopContextMenuService {
  static const MethodChannel _channel = MethodChannel(
    'dev.nexusssh/desktop_launch',
  );

  void Function(String cwd)? _openLocalHandler;
  void Function(DesktopLaunchRequest request)? _launchHandler;
  bool _handlerBound = false;

  @override
  bool get isSupported =>
      !kIsWeb && (Platform.isWindows || Platform.isLinux);

  @override
  String get platformHint {
    if (!kIsWeb && Platform.isWindows) {
      return '在 Windows 资源管理器文件夹、磁盘或空白处右键直接打开当前目录的本地终端（写入当前用户注册表，无需管理员权限）';
    }
    if (!kIsWeb && Platform.isLinux) {
      return '为 Dolphin (KDE) 与 Nautilus (GNOME) 添加右键菜单入口，直接打开当前目录的本地终端';
    }
    return '';
  }

  @override
  void setExternalOpenLocalHandler(void Function(String cwd)? handler) {
    _openLocalHandler = handler;
    _syncMethodCallHandler();
  }

  @override
  void setExternalLaunchHandler(
    void Function(DesktopLaunchRequest request)? handler,
  ) {
    _launchHandler = handler;
    _syncMethodCallHandler();
  }

  void _syncMethodCallHandler() {
    if (kIsWeb || !Platform.isWindows) return;
    if (_openLocalHandler == null && _launchHandler == null) {
      if (_handlerBound) {
        _channel.setMethodCallHandler(null);
        _handlerBound = false;
      }
      return;
    }
    if (_handlerBound) return;
    _handlerBound = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'openLocalTerminal') {
        final raw = call.arguments as String? ?? '';
        final cleaned = DesktopContextMenuService.sanitizeLaunchDirectory(raw);
        if (cleaned != null) {
          if (_launchHandler != null) {
            _launchHandler!.call(
              DesktopLaunchRequest(openLocal: true, cwd: cleaned),
            );
          } else {
            _openLocalHandler?.call(cleaned);
          }
        }
      } else if (call.method == 'handleLaunchArgs') {
        final rawList = call.arguments;
        if (rawList is List) {
          final args = rawList.map((e) => e.toString()).toList();
          final req = DesktopLaunchRequest.parseFromArgs(args);
          if (req != null) {
            if (_launchHandler != null) {
              _launchHandler!.call(req);
            } else if (req.openLocal && req.cwd != null) {
              _openLocalHandler?.call(req.cwd!);
            }
          }
        }
      }
      return null;
    });
  }

  @override
  Future<bool> isEnabled() async {
    if (!isSupported) return false;
    if (Platform.isWindows) {
      try {
        final result = await _channel.invokeMethod<bool>(
          'getExplorerContextMenuEnabled',
        );
        return result ?? false;
      } catch (_) {
        return false;
      }
    }
    if (Platform.isLinux) {
      return _isLinuxContextMenuEnabled();
    }
    return false;
  }

  @override
  Future<bool> setEnabled(bool enabled) async {
    if (!isSupported) return false;
    if (Platform.isWindows) {
      final result = await _channel.invokeMethod<bool>(
        'setExplorerContextMenuEnabled',
        enabled,
      );
      return result ?? false;
    }
    if (Platform.isLinux) {
      return _setLinuxContextMenuEnabled(enabled);
    }
    return false;
  }

  File? _linuxDolphinFile() {
    final home = Platform.environment['HOME']?.trim() ?? '';
    if (home.isEmpty) return null;
    return File(
      '$home/.local/share/kio/servicemenus/nexus-ssh-terminal.desktop',
    );
  }

  File? _linuxNautilusScriptFile() {
    final home = Platform.environment['HOME']?.trim() ?? '';
    if (home.isEmpty) return null;
    return File(
      '$home/.local/share/nautilus/scripts/在 Nexus SSH 中打开终端',
    );
  }

  bool _isLinuxContextMenuEnabled() {
    final dolphin = _linuxDolphinFile();
    final nautilus = _linuxNautilusScriptFile();
    return (dolphin != null && dolphin.existsSync()) ||
        (nautilus != null && nautilus.existsSync());
  }

  Future<bool> _setLinuxContextMenuEnabled(bool enabled) async {
    final dolphin = _linuxDolphinFile();
    final nautilus = _linuxNautilusScriptFile();
    if (!enabled) {
      try {
        if (dolphin != null && dolphin.existsSync()) dolphin.deleteSync();
      } catch (_) {}
      try {
        if (nautilus != null && nautilus.existsSync()) nautilus.deleteSync();
      } catch (_) {}
      return false;
    }

    final exe = Platform.resolvedExecutable;
    final quotedExe = "'${exe.replaceAll("'", "'\\''")}'";
    if (dolphin != null) {
      dolphin.parent.createSync(recursive: true);
      dolphin.writeAsStringSync(
        '[Desktop Entry]\n'
        'Type=Service\n'
        'MimeType=inode/directory;\n'
        'Actions=OpenNexusSshTerminal;\n'
        'Icon=utilities-terminal\n\n'
        '[Desktop Action OpenNexusSshTerminal]\n'
        'Name=Open Terminal in Nexus SSH\n'
        'Name[zh_CN]=在 Nexus SSH 中打开终端\n'
        'Icon=utilities-terminal\n'
        'Exec=$quotedExe --open-local "%f"\n',
      );
    }
    if (nautilus != null) {
      nautilus.parent.createSync(recursive: true);
      nautilus.writeAsStringSync(
        '#!/usr/bin/env sh\n'
        'TARGET="\${NAUTILUS_SCRIPT_CURRENT_URI#file://}"\n'
        'if [ -z "\$TARGET" ]; then TARGET="\$PWD"; fi\n'
        'exec $quotedExe --open-local "\$TARGET" &\n',
      );
      try {
        await Process.run('chmod', ['+x', nautilus.path]);
      } catch (_) {}
    }
    return true;
  }

  @override
  void dispose() {
    setExternalOpenLocalHandler(null);
  }
}
