import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:xterm3/xterm.dart';

/// Guards against a Windows/Linux IME bug in `xterm3`'s `CustomTextEdit`:
///
/// On Windows, `WM_IME_STARTCOMPOSITION` (and occasionally `WM_IME_ENDCOMPOSITION`)
/// causes Flutter's `TextInputPlugin` to push an editing-state update with empty
/// text (`""`) and a collapsed composing range (`TextRange(0, 0)`). Because
/// `deleteDetection` is `false` on Windows/Linux, `CustomTextEdit.updateEditingValue`
/// mistakes that empty-to-empty update for a mobile soft-keyboard Backspace press
/// and emits a phantom `TerminalKey.backspace`, eating the character immediately
/// before the cursor (e.g. turning `cd 来` into `cd来`).
///
/// Wrapping [defaultInputHandler] with this guard suppresses bare, unpermitted
/// `TerminalKey.backspace` press events on Windows/Linux while allowing:
/// - Real hardware keyboard `Backspace` (`KeyDownEvent` / `KeyRepeatEvent`),
///   which synchronously arm a microtask-scoped permit via
///   [armForCurrentKeyEvent] inside `TerminalView.onKeyEvent`;
/// - Explicit virtual extra-key bar taps via [allowDuring];
/// - Modified Backspace chords (`Ctrl/Alt/Shift/Super+Backspace`) and key releases;
/// - All events unchanged on mobile (Android/iOS), macOS, and web.
class DesktopImeBackspaceGuard implements TerminalInputHandler {
  DesktopImeBackspaceGuard({
    TerminalInputHandler? inner,
    bool? enabled,
  }) : _inner = inner ?? defaultInputHandler,
       enabled =
           enabled ?? (!kIsWeb && (Platform.isWindows || Platform.isLinux));

  final TerminalInputHandler _inner;
  final bool enabled;

  int _syncScopeDepth = 0;
  int _permitEpoch = 0;
  bool _hasEventPermit = false;

  /// Arms a one-shot permit for a hardware `Backspace` `KeyEvent` that is about
  /// to be forwarded synchronously into `Terminal.keyInput` by `TerminalView`.
  /// Automatically expires on the next microtask so an unconsumed permit can
  /// never be stolen by a subsequent asynchronous IME `updateEditingValue`.
  void armForCurrentKeyEvent() {
    if (!enabled) return;
    _hasEventPermit = true;
    final epoch = ++_permitEpoch;
    scheduleMicrotask(() {
      if (_permitEpoch == epoch) {
        _hasEventPermit = false;
      }
    });
  }

  /// Runs [action] with Backspace permitted (used by explicit virtual key buttons).
  T allowDuring<T>(T Function() action) {
    _syncScopeDepth++;
    try {
      return action();
    } finally {
      _syncScopeDepth--;
    }
  }

  @override
  String? call(TerminalKeyboardEvent event) {
    if (enabled && _isBareImePhantomBackspaceCandidate(event)) {
      if (_syncScopeDepth > 0) {
        return _inner(event);
      }
      if (_hasEventPermit) {
        _hasEventPermit = false;
        return _inner(event);
      }
      return null;
    }
    return _inner(event);
  }

  bool _isBareImePhantomBackspaceCandidate(TerminalKeyboardEvent event) {
    return event.key == TerminalKey.backspace &&
        event.type == TerminalKeyEventType.press &&
        !event.ctrl &&
        !event.alt &&
        !event.shift &&
        !event.superKey &&
        event.text == null;
  }
}
