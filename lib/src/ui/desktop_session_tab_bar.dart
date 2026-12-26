import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:nexus_ssh/src/models/ssh_models.dart';
import 'package:nexus_ssh/src/state/app_controller.dart';
import 'package:nexus_ssh/src/ui/app_theme.dart';

typedef SessionContextMenuCallback =
    void Function(
      BuildContext context,
      TerminalSessionItem session,
      Offset globalPosition,
    );

class _DesktopTabScrollBehavior extends MaterialScrollBehavior {
  const _DesktopTabScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => const {
    PointerDeviceKind.touch,
    PointerDeviceKind.trackpad,
    PointerDeviceKind.stylus,
  };

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    return child;
  }
}

/// Desktop session tab bar with pinned Hosts tab, mouse-wheel horizontal
/// scrolling, overflow scroll chevrons + edge fades, auto-scroll to active
/// session, middle-click close, and a far-right all-sessions dropdown menu.
class DesktopSessionTabBar extends StatefulWidget {
  const DesktopSessionTabBar({
    super.key,
    required this.controller,
    required this.phaseDotColor,
    required this.onSessionContextMenu,
  });

  final AppController controller;
  final Color Function(SessionPhase phase) phaseDotColor;
  final SessionContextMenuCallback onSessionContextMenu;

  @override
  State<DesktopSessionTabBar> createState() => _DesktopSessionTabBarState();
}

class _DesktopSessionTabBarState extends State<DesktopSessionTabBar> {
  final ScrollController _scrollController = ScrollController();
  final GlobalKey _viewportKey = GlobalKey();
  final GlobalKey _overflowButtonKey = GlobalKey();
  final Map<String, GlobalKey> _tabKeys = <String, GlobalKey>{};

  bool _hasOverflow = false;
  bool _canScrollLeft = false;
  bool _canScrollRight = false;
  double _fullStripWidth = 0;
  bool _metricsSyncScheduled = false;
  bool _autoScrollScheduled = false;

  int? _mouseDragPointer;
  double _mouseDragStartX = 0;
  double _mouseDragLastX = 0;
  bool _isMouseDragging = false;
  bool _suppressTabTap = false;

  String? _lastActiveSessionId;
  int _lastSessionCount = 0;

  @override
  void initState() {
    super.initState();
    _lastActiveSessionId = widget.controller.activeSessionId;
    _lastSessionCount = widget.controller.sessions.length;
    _scrollController.addListener(_onScrollChanged);
    widget.controller.addListener(_onControllerChanged);
    _scheduleMetricsSync();
    if (_lastActiveSessionId != null) {
      _scheduleScrollActiveIntoView();
    }
  }

  @override
  void didUpdateWidget(covariant DesktopSessionTabBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
      _lastActiveSessionId = widget.controller.activeSessionId;
      _lastSessionCount = widget.controller.sessions.length;
    }
    _checkSessionChanges();
    _scheduleMetricsSync();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _scrollController.removeListener(_onScrollChanged);
    _scrollController.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    _checkSessionChanges();
    _scheduleMetricsSync();
  }

  void _checkSessionChanges() {
    final activeId = widget.controller.activeSessionId;
    final sessionCount = widget.controller.sessions.length;
    final activeChanged = activeId != _lastActiveSessionId;
    final countAdded = sessionCount > _lastSessionCount;

    _lastActiveSessionId = activeId;
    _lastSessionCount = sessionCount;

    if ((activeChanged || countAdded) && activeId != null) {
      _scheduleScrollActiveIntoView();
    }
  }

  void _onScrollChanged() {
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.idle) {
      _syncScrollMetrics();
    } else {
      _scheduleMetricsSync();
    }
  }

  void _scheduleMetricsSync() {
    if (_metricsSyncScheduled) return;
    _metricsSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _metricsSyncScheduled = false;
      if (!mounted) return;
      _syncScrollMetrics();
    });
  }

  void _syncScrollMetrics() {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (!pos.hasContentDimensions || !pos.hasViewportDimension) return;

    const epsilon = 1.0;
    final contentWidth = pos.viewportDimension + pos.maxScrollExtent;
    final hasOverflow = _fullStripWidth > 0
        ? contentWidth > _fullStripWidth + epsilon
        : pos.maxScrollExtent > epsilon;
    final canLeft = hasOverflow && pos.pixels > pos.minScrollExtent + epsilon;
    final canRight = hasOverflow && pos.pixels < pos.maxScrollExtent - epsilon;

    if (hasOverflow != _hasOverflow ||
        canLeft != _canScrollLeft ||
        canRight != _canScrollRight) {
      final becameOverflowing = hasOverflow && !_hasOverflow;
      setState(() {
        _hasOverflow = hasOverflow;
        _canScrollLeft = canLeft;
        _canScrollRight = canRight;
      });
      if (becameOverflowing && widget.controller.activeSessionId != null) {
        _scheduleScrollActiveIntoView();
      }
    }
  }

  void _scheduleScrollActiveIntoView() {
    if (_autoScrollScheduled) return;
    _autoScrollScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _autoScrollScheduled = false;
      if (!mounted) return;
      _scrollActiveTabIntoView();
    });
  }

  void _scrollActiveTabIntoView() {
    final activeId = widget.controller.activeSessionId;
    if (activeId == null || !_scrollController.hasClients) return;

    final tabContext = _tabKeys[activeId]?.currentContext;
    final viewportContext = _viewportKey.currentContext;
    if (tabContext == null || viewportContext == null) return;

    final tabBox = tabContext.findRenderObject() as RenderBox?;
    final viewportBox = viewportContext.findRenderObject() as RenderBox?;
    if (tabBox == null ||
        viewportBox == null ||
        !tabBox.attached ||
        !viewportBox.attached) {
      return;
    }

    final pos = _scrollController.position;
    if (!pos.hasContentDimensions || pos.maxScrollExtent <= 0.5) return;

    final tabLeft = viewportBox
        .globalToLocal(tabBox.localToGlobal(Offset.zero))
        .dx;
    final tabRight = tabLeft + tabBox.size.width;
    final viewportWidth = viewportBox.size.width;
    const edgePadding = 16.0;

    double? target;
    if (tabLeft < edgePadding) {
      target = (pos.pixels + tabLeft - edgePadding).clamp(
        pos.minScrollExtent,
        pos.maxScrollExtent,
      );
    } else if (tabRight > viewportWidth - edgePadding) {
      target = (pos.pixels + (tabRight - (viewportWidth - edgePadding))).clamp(
        pos.minScrollExtent,
        pos.maxScrollExtent,
      );
    }

    if (target != null && (target - pos.pixels).abs() > 1.0) {
      unawaited(
        _scrollController.animateTo(
          target,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
        ),
      );
    }
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || !_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (!pos.hasContentDimensions || pos.maxScrollExtent <= 0.5) return;

    final delta = event.scrollDelta.dx.abs() > event.scrollDelta.dy.abs()
        ? event.scrollDelta.dx
        : event.scrollDelta.dy;
    if (delta == 0) return;

    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      if (!mounted || !_scrollController.hasClients) return;
      final currentPos = _scrollController.position;
      final target = (currentPos.pixels + delta).clamp(
        currentPos.minScrollExtent,
        currentPos.maxScrollExtent,
      );
      if ((target - currentPos.pixels).abs() > 0.2) {
        _scrollController.jumpTo(target);
      }
    });
  }

  void _handleMouseDragDown(PointerDownEvent event) {
    if (event.kind != PointerDeviceKind.mouse ||
        (event.buttons & kPrimaryMouseButton) == 0 ||
        !_hasOverflow ||
        !_scrollController.hasClients) {
      return;
    }
    _mouseDragPointer = event.pointer;
    _mouseDragStartX = event.position.dx;
    _mouseDragLastX = event.position.dx;
    _isMouseDragging = false;
    _suppressTabTap = false;
  }

  void _handleMouseDragMove(PointerMoveEvent event) {
    if (event.pointer != _mouseDragPointer || !_scrollController.hasClients) {
      return;
    }
    if ((event.buttons & kPrimaryMouseButton) == 0) {
      _handleMouseDragEnd(event.pointer);
      return;
    }
    final pos = _scrollController.position;
    if (!pos.hasContentDimensions || pos.maxScrollExtent <= 0.5) return;

    if (!_isMouseDragging) {
      if ((event.position.dx - _mouseDragStartX).abs() < 6.0) {
        return;
      }
      _suppressTabTap = true;
      setState(() => _isMouseDragging = true);
    }

    final delta = _mouseDragLastX - event.position.dx;
    _mouseDragLastX = event.position.dx;
    if (delta == 0) return;

    final target = (pos.pixels + delta).clamp(
      pos.minScrollExtent,
      pos.maxScrollExtent,
    );
    if ((target - pos.pixels).abs() > 0.2) {
      _scrollController.jumpTo(target);
    }
  }

  void _handleMouseDragEnd(int pointer) {
    if (pointer != _mouseDragPointer) return;
    _mouseDragPointer = null;
    if (_isMouseDragging) {
      setState(() => _isMouseDragging = false);
      scheduleMicrotask(() => _suppressTabTap = false);
    } else {
      _suppressTabTap = false;
    }
  }

  void _scrollByStep(int direction) {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (!pos.hasContentDimensions || !pos.hasViewportDimension) return;

    final step = (pos.viewportDimension * 0.65).clamp(140.0, 320.0);
    final target = (pos.pixels + direction * step).clamp(
      pos.minScrollExtent,
      pos.maxScrollExtent,
    );
    if ((target - pos.pixels).abs() > 0.5) {
      unawaited(
        _scrollController.animateTo(
          target,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
        ),
      );
    }
  }

  Future<void> _openOverflowDropdown() async {
    final buttonContext = _overflowButtonKey.currentContext;
    if (buttonContext == null) return;
    final box = buttonContext.findRenderObject() as RenderBox?;
    if (box == null || !box.attached) return;

    final bottomRight = box.localToGlobal(box.size.bottomRight(Offset.zero));
    await Navigator.of(context).push<void>(
      _SessionOverflowPopupRoute(
        anchorRight: bottomRight.dx,
        anchorTop: bottomRight.dy + 6,
        barrierLabel: MaterialLocalizations.of(
          context,
        ).modalBarrierDismissLabel,
        menuChild: _SessionOverflowMenu(
          controller: widget.controller,
          phaseDotColor: widget.phaseDotColor,
          onSelectSession: (sessionId) {
            widget.controller.selectSession(sessionId);
            _scheduleScrollActiveIntoView();
          },
        ),
      ),
    );
  }

  GlobalKey _keyForSession(String sessionId) {
    return _tabKeys.putIfAbsent(sessionId, GlobalKey.new);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final controller = widget.controller;
        final sessions = controller.sessions;
        final inVault = controller.activeSessionId == null;

        final liveIds = sessions.map((s) => s.id).toSet();
        _tabKeys.removeWhere((id, _) => !liveIds.contains(id));

        return Container(
          height: 42,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: const BoxDecoration(
            color: NexusColors.bgSidebar,
            border: Border(
              bottom: BorderSide(color: NexusColors.borderSubtle, width: 0.8),
            ),
          ),
          child: Row(
            children: [
              _TabPill(
                icon: Icons.dns_rounded,
                label: 'Hosts',
                active: inVault,
                onTap: controller.showHostsVault,
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 7),
                child: Container(
                  width: 1,
                  height: 18,
                  color: NexusColors.borderSubtle.withValues(alpha: 0.75),
                ),
              ),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    if ((constraints.maxWidth - _fullStripWidth).abs() > 0.5) {
                      _fullStripWidth = constraints.maxWidth;
                      _scheduleMetricsSync();
                    }
                    return Row(
                      children: [
                        if (_hasOverflow) ...[
                          _TabScrollButton(
                            key: const ValueKey('tab_bar_scroll_left_btn'),
                            tooltip: '向左滚动标签',
                            icon: Icons.chevron_left_rounded,
                            enabled: _canScrollLeft,
                            onTap: () => _scrollByStep(-1),
                          ),
                          const SizedBox(width: 2),
                        ],
                        Expanded(
                          child: NotificationListener<ScrollMetricsNotification>(
                            onNotification: (_) {
                              _scheduleMetricsSync();
                              return false;
                            },
                            child: MouseRegion(
                              cursor: _isMouseDragging
                                  ? SystemMouseCursors.grabbing
                                  : MouseCursor.defer,
                              child: Listener(
                                behavior: HitTestBehavior.opaque,
                                onPointerSignal: _handlePointerSignal,
                                onPointerDown: _handleMouseDragDown,
                                onPointerMove: _handleMouseDragMove,
                                onPointerUp: (e) =>
                                    _handleMouseDragEnd(e.pointer),
                                onPointerCancel: (e) =>
                                    _handleMouseDragEnd(e.pointer),
                                child: Stack(
                                  children: [
                                    KeyedSubtree(
                                      key: _viewportKey,
                                      child: ScrollConfiguration(
                                        behavior:
                                            const _DesktopTabScrollBehavior(),
                                        child: SingleChildScrollView(
                                          key: const ValueKey(
                                            'desktop_tab_scroll_view',
                                          ),
                                          controller: _scrollController,
                                          scrollDirection: Axis.horizontal,
                                          physics:
                                              const ClampingScrollPhysics(),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              for (
                                                var i = 0;
                                                i < sessions.length;
                                                i++
                                              ) ...[
                                                if (i > 0)
                                                  const SizedBox(width: 6),
                                                Center(
                                                  key: _keyForSession(
                                                    sessions[i].id,
                                                  ),
                                                  child: _TabPill(
                                                    icon: sessions[i].isLocal
                                                        ? Icons.terminal_rounded
                                                        : null,
                                                    statusColor:
                                                        sessions[i].isLocal
                                                        ? null
                                                        : widget.phaseDotColor(
                                                            sessions[i].phase,
                                                          ),
                                                    label: sessions[i].tabTitle,
                                                    tooltip:
                                                        '${sessions[i].tabTitle} · ${sessions[i].isLocal ? '本地终端' : sessions[i].profile.addressLabel}',
                                                    active:
                                                        controller
                                                            .activeSessionId ==
                                                        sessions[i].id,
                                                    onTap: () {
                                                      if (_suppressTabTap) {
                                                        return;
                                                      }
                                                      controller.selectSession(
                                                        sessions[i].id,
                                                      );
                                                    },
                                                    onClose: () {
                                                      if (_suppressTabTap) {
                                                        return;
                                                      }
                                                      controller
                                                          .closeSessionTab(
                                                            sessions[i].id,
                                                          );
                                                    },
                                                    onSecondaryTapUp:
                                                        (details) => widget
                                                            .onSessionContextMenu(
                                                              context,
                                                              sessions[i],
                                                              details
                                                                  .globalPosition,
                                                            ),
                                                  ),
                                                ),
                                              ],
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                    if (_canScrollLeft)
                                      Positioned(
                                        left: 0,
                                        top: 0,
                                        bottom: 0,
                                        width: 22,
                                        child: IgnorePointer(
                                          child: DecoratedBox(
                                            decoration: BoxDecoration(
                                              gradient: LinearGradient(
                                                begin: Alignment.centerLeft,
                                                end: Alignment.centerRight,
                                                colors: [
                                                  NexusColors.bgSidebar,
                                                  NexusColors.bgSidebar
                                                      .withValues(alpha: 0),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    if (_canScrollRight)
                                      Positioned(
                                        right: 0,
                                        top: 0,
                                        bottom: 0,
                                        width: 22,
                                        child: IgnorePointer(
                                          child: DecoratedBox(
                                            decoration: BoxDecoration(
                                              gradient: LinearGradient(
                                                begin: Alignment.centerLeft,
                                                end: Alignment.centerRight,
                                                colors: [
                                                  NexusColors.bgSidebar
                                                      .withValues(alpha: 0),
                                                  NexusColors.bgSidebar,
                                                ],
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                        if (_hasOverflow) ...[
                          const SizedBox(width: 2),
                          _TabScrollButton(
                            key: const ValueKey('tab_bar_scroll_right_btn'),
                            tooltip: '向右滚动标签',
                            icon: Icons.chevron_right_rounded,
                            enabled: _canScrollRight,
                            onTap: () => _scrollByStep(1),
                          ),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            child: Container(
                              width: 1,
                              height: 18,
                              color: NexusColors.borderSubtle.withValues(
                                alpha: 0.75,
                              ),
                            ),
                          ),
                          _OverflowDropdownButton(
                            key: _overflowButtonKey,
                            count: sessions.length,
                            onTap: _openOverflowDropdown,
                          ),
                        ],
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _TabScrollButton extends StatelessWidget {
  const _TabScrollButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.enabled,
    required this.onTap,
  });

  final String tooltip;
  final IconData icon;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(7),
        child: InkWell(
          borderRadius: BorderRadius.circular(7),
          onTap: enabled ? onTap : null,
          hoverColor: NexusColors.bgSurface.withValues(alpha: 0.8),
          child: SizedBox(
            width: 24,
            height: 28,
            child: Icon(
              icon,
              size: 17,
              color: enabled
                  ? NexusColors.textSecondary
                  : NexusColors.textMuted.withValues(alpha: 0.32),
            ),
          ),
        ),
      ),
    );
  }
}

class _OverflowDropdownButton extends StatelessWidget {
  const _OverflowDropdownButton({
    super.key,
    required this.count,
    required this.onTap,
  });

  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: '全部活动会话 ($count)',
      child: Material(
        key: const ValueKey('tab_bar_overflow_menu_btn'),
        color: NexusColors.bgSurface.withValues(alpha: 0.72),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(
            color: NexusColors.borderSubtle.withValues(alpha: 0.9),
            width: 0.8,
          ),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          hoverColor: NexusColors.bgElevated.withValues(alpha: 0.85),
          onTap: onTap,
          child: Container(
            height: 28,
            padding: const EdgeInsets.only(left: 8, right: 5),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '$count',
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: NexusColors.textPrimary,
                  ),
                ),
                const SizedBox(width: 2),
                const Icon(
                  Icons.keyboard_arrow_down_rounded,
                  size: 15,
                  color: NexusColors.textSecondary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TabPill extends StatefulWidget {
  const _TabPill({
    this.icon,
    this.statusColor,
    required this.label,
    this.tooltip,
    required this.active,
    required this.onTap,
    this.onClose,
    this.onSecondaryTapUp,
  });

  final IconData? icon;
  final Color? statusColor;
  final String label;
  final String? tooltip;
  final bool active;
  final VoidCallback onTap;
  final VoidCallback? onClose;
  final GestureTapUpCallback? onSecondaryTapUp;

  @override
  State<_TabPill> createState() => _TabPillState();
}

class _TabPillState extends State<_TabPill> {
  bool _hovered = false;
  int? _middlePointer;

  @override
  Widget build(BuildContext context) {
    final bgColor = widget.active
        ? NexusColors.bgSurface
        : (_hovered
              ? NexusColors.bgSurface.withValues(alpha: 0.48)
              : Colors.transparent);

    final pill = Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (event) {
        if (widget.onClose != null &&
            (event.buttons & kMiddleMouseButton) != 0) {
          _middlePointer = event.pointer;
        }
      },
      onPointerUp: (event) {
        if (_middlePointer == event.pointer) {
          _middlePointer = null;
          final box = context.findRenderObject() as RenderBox?;
          if (box != null &&
              box.attached &&
              (Offset.zero & box.size).contains(event.localPosition)) {
            widget.onClose?.call();
          }
        }
      },
      onPointerCancel: (event) {
        if (_middlePointer == event.pointer) {
          _middlePointer = null;
        }
      },
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onSecondaryTapUp: widget.onSecondaryTapUp,
          child: Material(
            color: bgColor,
            borderRadius: BorderRadius.circular(9),
            child: InkWell(
              borderRadius: BorderRadius.circular(9),
              onTap: widget.onTap,
              child: Container(
                height: 30,
                constraints: const BoxConstraints(maxWidth: 190),
                padding: const EdgeInsets.symmetric(horizontal: 11),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (widget.icon != null) ...[
                      Icon(
                        widget.icon,
                        size: 14,
                        color: widget.active
                            ? NexusColors.emerald
                            : NexusColors.textSecondary,
                      ),
                      const SizedBox(width: 6),
                    ] else if (widget.statusColor != null) ...[
                      Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: widget.statusColor,
                        ),
                      ),
                      const SizedBox(width: 7),
                    ],
                    Flexible(
                      child: Text(
                        widget.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.2,
                          fontWeight: widget.active
                              ? FontWeight.w600
                              : FontWeight.w400,
                          color: widget.active
                              ? NexusColors.textPrimary
                              : NexusColors.textSecondary,
                        ),
                      ),
                    ),
                    if (widget.onClose != null) ...[
                      const SizedBox(width: 6),
                      InkWell(
                        borderRadius: BorderRadius.circular(4),
                        onTap: widget.onClose,
                        child: Padding(
                          padding: const EdgeInsets.all(2),
                          child: Icon(
                            Icons.close_rounded,
                            size: 13,
                            color: _hovered || widget.active
                                ? NexusColors.textSecondary
                                : NexusColors.textMuted,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );

    if (widget.tooltip == null) return pill;
    return Tooltip(
      message: widget.tooltip!,
      waitDuration: const Duration(milliseconds: 500),
      child: pill,
    );
  }
}

class _OverflowMenuPositionDelegate extends SingleChildLayoutDelegate {
  const _OverflowMenuPositionDelegate({
    required this.anchorRight,
    required this.anchorTop,
  });

  static const double _screenPadding = 8.0;

  final double anchorRight;
  final double anchorTop;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    return BoxConstraints.loose(
      Size(
        (constraints.maxWidth - _screenPadding * 2).clamp(0.0, double.infinity),
        (constraints.maxHeight - _screenPadding * 2).clamp(
          0.0,
          double.infinity,
        ),
      ),
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final maxDx = (size.width - childSize.width - _screenPadding).clamp(
      _screenPadding,
      double.infinity,
    );
    final dx = (anchorRight - childSize.width).clamp(_screenPadding, maxDx);

    final maxDy = (size.height - childSize.height - _screenPadding).clamp(
      _screenPadding,
      double.infinity,
    );
    final dy = anchorTop.clamp(_screenPadding, maxDy);
    return Offset(dx, dy);
  }

  @override
  bool shouldRelayout(_OverflowMenuPositionDelegate oldDelegate) {
    return anchorRight != oldDelegate.anchorRight ||
        anchorTop != oldDelegate.anchorTop;
  }
}

class _SessionOverflowPopupRoute extends PopupRoute<void> {
  _SessionOverflowPopupRoute({
    required this.anchorRight,
    required this.anchorTop,
    required this.menuChild,
    required this.barrierLabel,
  });

  final double anchorRight;
  final double anchorTop;
  final Widget menuChild;

  @override
  final String barrierLabel;

  @override
  Color? get barrierColor => Colors.transparent;

  @override
  bool get barrierDismissible => true;

  @override
  Duration get transitionDuration => const Duration(milliseconds: 95);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 60);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final fade = animation.drive(CurveTween(curve: Curves.easeOut));
    final scale = animation.drive(
      Tween<double>(
        begin: 0.96,
        end: 1.0,
      ).chain(CurveTween(curve: Curves.easeOutCubic)),
    );
    return MediaQuery.removePadding(
      context: context,
      removeTop: true,
      removeBottom: true,
      removeLeft: true,
      removeRight: true,
      child: CustomSingleChildLayout(
        delegate: _OverflowMenuPositionDelegate(
          anchorRight: anchorRight,
          anchorTop: anchorTop,
        ),
        child: FadeTransition(
          opacity: fade,
          child: ScaleTransition(
            scale: scale,
            alignment: Alignment.topRight,
            child: menuChild,
          ),
        ),
      ),
    );
  }
}

class _SessionOverflowMenu extends StatefulWidget {
  const _SessionOverflowMenu({
    required this.controller,
    required this.phaseDotColor,
    required this.onSelectSession,
  });

  final AppController controller;
  final Color Function(SessionPhase phase) phaseDotColor;
  final ValueChanged<String> onSelectSession;

  @override
  State<_SessionOverflowMenu> createState() => _SessionOverflowMenuState();
}

class _SessionOverflowMenuState extends State<_SessionOverflowMenu> {
  final TextEditingController _searchController = TextEditingController();
  String _query = '';
  bool _popScheduled = false;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final controller = widget.controller;
        final sessions = controller.sessions;
        if (sessions.isEmpty) {
          if (!_popScheduled) {
            _popScheduled = true;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) {
                Navigator.of(context).maybePop();
              }
            });
          }
          return const SizedBox.shrink();
        }

        final showSearch = sessions.length >= 6 || _query.isNotEmpty;
        final normalizedQuery = _query.trim().toLowerCase();
        final filtered = normalizedQuery.isEmpty
            ? sessions
            : sessions.where((s) {
                final title = s.tabTitle.toLowerCase();
                final addr = s.isLocal
                    ? '本地终端'
                    : s.profile.addressLabel.toLowerCase();
                return title.contains(normalizedQuery) ||
                    addr.contains(normalizedQuery);
              }).toList();

        return ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 310, maxHeight: 430),
          child: SizedBox(
            width: 300,
            child: Material(
              key: const ValueKey('tab_bar_overflow_menu'),
              color: NexusColors.bgElevated,
              surfaceTintColor: Colors.transparent,
              elevation: 12,
              shadowColor: Colors.black.withValues(alpha: 0.48),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: BorderSide(
                  color: NexusColors.borderActive.withValues(alpha: 0.8),
                  width: 0.8,
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 10, 8, 8),
                    child: Row(
                      children: [
                        const Text(
                          '活动会话',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: NexusColors.textPrimary,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: NexusColors.emerald.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(99),
                          ),
                          child: Text(
                            '${sessions.length}',
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: NexusColors.emerald,
                            ),
                          ),
                        ),
                        const Spacer(),
                        if (sessions.length > 1 &&
                            controller.activeSessionId != null)
                          TextButton(
                            onPressed: () {
                              final activeId = controller.activeSessionId;
                              if (activeId != null) {
                                controller.closeOtherSessionTabs(activeId);
                                Navigator.of(context).pop();
                              }
                            },
                            style: TextButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 4,
                              ),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              foregroundColor: NexusColors.textSecondary,
                              textStyle: const TextStyle(fontSize: 11.5),
                            ),
                            child: const Text('关闭其他'),
                          ),
                      ],
                    ),
                  ),
                  if (showSearch)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
                      child: TextField(
                        key: const ValueKey('tab_overflow_search_field'),
                        controller: _searchController,
                        onChanged: (value) => setState(() => _query = value),
                        onSubmitted: (_) {
                          if (filtered.isNotEmpty) {
                            Navigator.of(context).pop();
                            widget.onSelectSession(filtered.first.id);
                          }
                        },
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: NexusColors.textPrimary,
                        ),
                        decoration: InputDecoration(
                          hintText: '筛选会话名称或地址...',
                          hintStyle: const TextStyle(
                            fontSize: 12,
                            color: NexusColors.textMuted,
                          ),
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                          prefixIcon: const Icon(
                            Icons.search_rounded,
                            size: 15,
                            color: NexusColors.textMuted,
                          ),
                          prefixIconConstraints: const BoxConstraints(
                            minWidth: 32,
                            minHeight: 30,
                          ),
                          suffixIcon: _query.isEmpty
                              ? null
                              : IconButton(
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(
                                    minWidth: 28,
                                    minHeight: 28,
                                  ),
                                  icon: const Icon(
                                    Icons.close_rounded,
                                    size: 14,
                                    color: NexusColors.textMuted,
                                  ),
                                  onPressed: () {
                                    _searchController.clear();
                                    setState(() => _query = '');
                                  },
                                ),
                          filled: true,
                          fillColor: NexusColors.bgCanvas,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(9),
                            borderSide: const BorderSide(
                              color: NexusColors.borderSubtle,
                              width: 0.8,
                            ),
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(9),
                            borderSide: const BorderSide(
                              color: NexusColors.borderSubtle,
                              width: 0.8,
                            ),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(9),
                            borderSide: const BorderSide(
                              color: NexusColors.emerald,
                              width: 1,
                            ),
                          ),
                        ),
                      ),
                    ),
                  const Divider(
                    height: 1,
                    thickness: 0.6,
                    color: NexusColors.dividerHairline,
                  ),
                  if (filtered.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(
                        vertical: 20,
                        horizontal: 14,
                      ),
                      child: Text(
                        '没有匹配的会话',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: NexusColors.textMuted,
                        ),
                      ),
                    )
                  else
                    Flexible(
                      child: ListView.separated(
                        shrinkWrap: true,
                        padding: const EdgeInsets.all(6),
                        itemCount: filtered.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 2),
                        itemBuilder: (context, index) {
                          final session = filtered[index];
                          final active =
                              controller.activeSessionId == session.id;
                          return _OverflowSessionRow(
                            session: session,
                            active: active,
                            dotColor: widget.phaseDotColor(session.phase),
                            onTap: () {
                              Navigator.of(context).pop();
                              widget.onSelectSession(session.id);
                            },
                            onClose: () =>
                                controller.closeSessionTab(session.id),
                          );
                        },
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _OverflowSessionRow extends StatelessWidget {
  const _OverflowSessionRow({
    required this.session,
    required this.active,
    required this.dotColor,
    required this.onTap,
    required this.onClose,
  });

  final TerminalSessionItem session;
  final bool active;
  final Color dotColor;
  final VoidCallback onTap;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: active ? NexusColors.bgSurface : Colors.transparent,
      borderRadius: BorderRadius.circular(9),
      child: InkWell(
        key: ValueKey('tab_overflow_item_${session.id}'),
        borderRadius: BorderRadius.circular(9),
        hoverColor: NexusColors.bgSurface.withValues(alpha: 0.72),
        onTap: onTap,
        child: Stack(
          alignment: Alignment.centerLeft,
          children: [
            if (active)
              Positioned(
                left: 3,
                child: Container(
                  width: 2.5,
                  height: 18,
                  decoration: BoxDecoration(
                    color: NexusColors.emerald,
                    borderRadius: BorderRadius.circular(99),
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 7, 6, 7),
              child: Row(
                children: [
                  SizedBox(
                    width: 16,
                    child: Center(
                      child: session.isLocal
                          ? Icon(
                              Icons.terminal_rounded,
                              size: 14.5,
                              color: active
                                  ? NexusColors.emerald
                                  : NexusColors.cyan,
                            )
                          : Container(
                              width: 7.5,
                              height: 7.5,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: dotColor,
                              ),
                            ),
                    ),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          session.tabTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.6,
                            fontWeight: active
                                ? FontWeight.w600
                                : FontWeight.w500,
                            color: active
                                ? NexusColors.textPrimary
                                : NexusColors.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 1),
                        Text(
                          session.isLocal
                              ? '本地终端'
                              : session.profile.addressLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: NexusTheme.monospaceFontFamily,
                            fontSize: 10.8,
                            color: NexusColors.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Tooltip(
                    message: '关闭会话',
                    child: InkWell(
                      key: ValueKey('tab_overflow_close_${session.id}'),
                      borderRadius: BorderRadius.circular(6),
                      onTap: onClose,
                      child: const Padding(
                        padding: EdgeInsets.all(5),
                        child: Icon(
                          Icons.close_rounded,
                          size: 14,
                          color: NexusColors.textMuted,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
