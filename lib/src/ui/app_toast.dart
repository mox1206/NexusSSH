import 'dart:async';

import 'package:flutter/material.dart';
import 'package:nexus_ssh/src/ui/app_theme.dart';

/// Semantic tone for [AppToast] notifications.
enum AppToastTone {
  success,
  info,
  warning,
  error,
}

/// Top-center floating toast notification system anchored just below the
/// desktop tab bar / mobile top bar so it never obscures the sidebar buttons,
/// terminal input row, mobile keyboard toolbar, or bottom-right MCP overlay.
class AppToast {
  AppToast._();

  static const int maxVisible = 2;
  static const double topOffset = 52;

  static final List<_ToastEntry> _entries = <_ToastEntry>[];
  static final ValueNotifier<int> _revision = ValueNotifier<int>(0);
  static OverlayEntry? _overlayEntry;
  static OverlayState? _hostOverlay;
  static int _nextId = 1;

  static Duration defaultDuration(AppToastTone tone, String message) {
    final base = switch (tone) {
      AppToastTone.success => const Duration(milliseconds: 2400),
      AppToastTone.info => const Duration(milliseconds: 2400),
      AppToastTone.warning => const Duration(milliseconds: 3200),
      AppToastTone.error => const Duration(milliseconds: 4500),
    };
    if (message.length > 48 && base < const Duration(milliseconds: 4000)) {
      return const Duration(milliseconds: 4000);
    }
    return base;
  }

  static void show(
    BuildContext context,
    String message, {
    AppToastTone tone = AppToastTone.info,
    Duration? duration,
  }) {
    final trimmed = message.trim();
    if (trimmed.isEmpty) return;

    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;

    final effectiveDuration = duration ?? defaultDuration(tone, trimmed);
    _ensureOverlay(overlay);

    // Deduplicate identical visible toast by refreshing its countdown.
    for (final existing in _entries) {
      if (existing.message == trimmed && existing.tone == tone) {
        existing.resetTimer(effectiveDuration);
        _revision.value++;
        return;
      }
    }

    // Keep stack compact: drop oldest when exceeding maxVisible.
    while (_entries.length >= maxVisible) {
      final oldest = _entries.removeAt(0);
      oldest.dispose();
    }

    late final _ToastEntry entry;
    entry = _ToastEntry(
      id: _nextId++,
      message: trimmed,
      tone: tone,
      duration: effectiveDuration,
      onExpired: () => _removeById(entry.id),
    );
    _entries.add(entry);
    _revision.value++;
  }

  static void success(
    BuildContext context,
    String message, {
    Duration? duration,
  }) => show(
    context,
    message,
    tone: AppToastTone.success,
    duration: duration,
  );

  static void info(
    BuildContext context,
    String message, {
    Duration? duration,
  }) => show(
    context,
    message,
    tone: AppToastTone.info,
    duration: duration,
  );

  static void warning(
    BuildContext context,
    String message, {
    Duration? duration,
  }) => show(
    context,
    message,
    tone: AppToastTone.warning,
    duration: duration,
  );

  static void error(
    BuildContext context,
    String message, {
    Duration? duration,
  }) => show(
    context,
    message,
    tone: AppToastTone.error,
    duration: duration,
  );

  /// Dismisses all active toasts and removes the overlay entry.
  static void dismissAll() {
    for (final entry in _entries) {
      entry.dispose();
    }
    _entries.clear();
    _removeOverlayIfMounted();
    _revision.value++;
  }

  static void _ensureOverlay(OverlayState overlay) {
    final sameOverlay =
        _overlayEntry != null &&
        identical(_hostOverlay, overlay) &&
        overlay.mounted;
    if (sameOverlay) return;

    _removeOverlayIfMounted();
    _hostOverlay = overlay;
    late final OverlayEntry created;
    created = OverlayEntry(
      builder: (_) => _AppToastHost(entry: created),
    );
    _overlayEntry = created;
    overlay.insert(created);
  }

  static void _onHostDisposed(OverlayEntry entry) {
    if (!identical(_overlayEntry, entry)) return;
    _overlayEntry = null;
    _hostOverlay = null;
    for (final item in _entries) {
      item.dispose();
    }
    _entries.clear();
  }

  static void _removeById(int id) {
    final index = _entries.indexWhere((e) => e.id == id);
    if (index == -1) return;
    final removed = _entries.removeAt(index);
    removed.dispose();
    if (_entries.isEmpty) {
      _removeOverlayIfMounted();
    }
    _revision.value++;
  }

  static void _removeOverlayIfMounted() {
    final entry = _overlayEntry;
    _overlayEntry = null;
    _hostOverlay = null;
    if (entry != null && entry.mounted) {
      entry.remove();
    }
  }
}

class _ToastEntry {
  _ToastEntry({
    required this.id,
    required this.message,
    required this.tone,
    required Duration duration,
    required this.onExpired,
  }) : _remaining = duration {
    _startTimer(_remaining);
  }

  final int id;
  final String message;
  final AppToastTone tone;
  final VoidCallback onExpired;
  VoidCallback? onRequestFadeOut;

  Timer? _timer;
  DateTime? _startedAt;
  Duration _remaining;
  bool _paused = false;
  bool _disposed = false;

  void _startTimer(Duration duration) {
    _timer?.cancel();
    if (_disposed) return;
    _remaining = duration;
    _startedAt = DateTime.now();
    _timer = Timer(duration, () {
      if (!_disposed && !_paused) {
        final fadeOut = onRequestFadeOut;
        if (fadeOut != null) {
          fadeOut();
        } else {
          onExpired();
        }
      }
    });
  }

  void resetTimer(Duration duration) {
    _paused = false;
    _startTimer(duration);
  }

  void pause() {
    if (_paused || _disposed) return;
    _paused = true;
    _timer?.cancel();
    _timer = null;
    final startedAt = _startedAt;
    if (startedAt != null) {
      final elapsed = DateTime.now().difference(startedAt);
      final left = _remaining - elapsed;
      _remaining = left > const Duration(milliseconds: 1200)
          ? left
          : const Duration(milliseconds: 1200);
    }
  }

  void resume() {
    if (!_paused || _disposed) return;
    _paused = false;
    _startTimer(_remaining);
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
  }
}

class _AppToastHost extends StatefulWidget {
  const _AppToastHost({required this.entry});

  final OverlayEntry entry;

  @override
  State<_AppToastHost> createState() => _AppToastHostState();
}

class _AppToastHostState extends State<_AppToastHost> {
  @override
  void dispose() {
    AppToast._onHostDisposed(widget.entry);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, AppToast.topOffset, 16, 0),
          child: ValueListenableBuilder<int>(
            valueListenable: AppToast._revision,
            builder: (context, _, _) {
              final items = List<_ToastEntry>.unmodifiable(AppToast._entries);
              if (items.isEmpty) return const SizedBox.shrink();
              return Align(
                alignment: Alignment.topCenter,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    for (var i = 0; i < items.length; i++) ...[
                      if (i > 0) const SizedBox(height: 8),
                      _AppToastCard(
                        key: ValueKey('app_toast_${items[i].id}'),
                        entry: items[i],
                        onDismiss: () => AppToast._removeById(items[i].id),
                      ),
                    ],
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _AppToastCard extends StatefulWidget {
  const _AppToastCard({
    super.key,
    required this.entry,
    required this.onDismiss,
  });

  final _ToastEntry entry;
  final VoidCallback onDismiss;

  @override
  State<_AppToastCard> createState() => _AppToastCardState();
}

class _AppToastCardState extends State<_AppToastCard>
    with SingleTickerProviderStateMixin {
  late final AnimationController _anim;
  late final Animation<double> _opacity;
  late final Animation<Offset> _slide;
  late final Animation<double> _scale;
  bool _dismissing = false;

  @override
  void initState() {
    super.initState();
    widget.entry.onRequestFadeOut = _handleDismiss;
    _anim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 210),
      reverseDuration: const Duration(milliseconds: 140),
    );
    _opacity = CurvedAnimation(
      parent: _anim,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeIn,
    );
    _slide = Tween<Offset>(
      begin: const Offset(0, -0.28),
      end: Offset.zero,
    ).animate(CurvedAnimation(parent: _anim, curve: Curves.easeOutCubic));
    _scale = Tween<double>(
      begin: 0.96,
      end: 1.0,
    ).animate(CurvedAnimation(parent: _anim, curve: Curves.easeOutCubic));
    _anim.forward();
  }

  @override
  void dispose() {
    if (identical(widget.entry.onRequestFadeOut, _handleDismiss)) {
      widget.entry.onRequestFadeOut = null;
    }
    _anim.dispose();
    super.dispose();
  }

  Future<void> _handleDismiss() async {
    if (_dismissing || !mounted) return;
    _dismissing = true;
    try {
      await _anim.reverse();
    } catch (_) {
      // Ignore if disposed mid-animation.
    }
    widget.onDismiss();
  }

  (Color, IconData) _toneVisuals(AppToastTone tone) {
    return switch (tone) {
      AppToastTone.success => (NexusColors.emerald, Icons.check_circle_rounded),
      AppToastTone.info => (NexusColors.cyan, Icons.info_rounded),
      AppToastTone.warning => (NexusColors.amber, Icons.warning_amber_rounded),
      AppToastTone.error => (NexusColors.rose, Icons.error_rounded),
    };
  }

  @override
  Widget build(BuildContext context) {
    final (accent, icon) = _toneVisuals(widget.entry.tone);

    return FadeTransition(
      opacity: _opacity,
      child: SlideTransition(
        position: _slide,
        child: ScaleTransition(
          scale: _scale,
          child: Dismissible(
            key: ValueKey('app_toast_dismiss_${widget.entry.id}'),
            direction: DismissDirection.up,
            onDismissed: (_) => widget.onDismiss(),
            child: MouseRegion(
              onEnter: (_) => widget.entry.pause(),
              onExit: (_) => widget.entry.resume(),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Material(
                  color: Colors.transparent,
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
                    decoration: BoxDecoration(
                      color: NexusColors.bgElevated.withValues(alpha: 0.97),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: accent.withValues(alpha: 0.42),
                        width: 1,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.38),
                          blurRadius: 20,
                          offset: const Offset(0, 8),
                        ),
                      ],
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Container(
                          width: 24,
                          height: 24,
                          decoration: BoxDecoration(
                            color: accent.withValues(alpha: 0.14),
                            shape: BoxShape.circle,
                          ),
                          alignment: Alignment.center,
                          child: Icon(icon, size: 15, color: accent),
                        ),
                        const SizedBox(width: 9),
                        Flexible(
                          child: Text(
                            widget.entry.message,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: NexusColors.textPrimary,
                              fontSize: 13,
                              height: 1.35,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        InkWell(
                          borderRadius: BorderRadius.circular(8),
                          onTap: _handleDismiss,
                          child: const Padding(
                            padding: EdgeInsets.all(4),
                            child: Icon(
                              Icons.close_rounded,
                              size: 15,
                              color: NexusColors.textMuted,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
