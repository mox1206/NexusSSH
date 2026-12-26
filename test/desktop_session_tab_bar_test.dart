import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_ssh/src/desktop/desktop_tray_service.dart';
import 'package:nexus_ssh/src/models/ssh_models.dart';
import 'package:nexus_ssh/src/rust/ssh_bridge.dart';
import 'package:nexus_ssh/src/state/app_controller.dart';
import 'package:nexus_ssh/src/ui/app_theme.dart';
import 'package:nexus_ssh/src/ui/desktop_session_tab_bar.dart';

class _TabBarTestBackend implements SshBackend {
  @override
  Stream<SessionOutputChunk> get outputStream => const Stream.empty();

  @override
  Stream<SessionStatusEvent> get statusStream => const Stream.empty();

  @override
  Future<List<HostProfile>> init(String dataDir) async => const [];

  @override
  Future<List<SnippetItem>> listSnippets() async => const [];

  @override
  Future<WebDavConfig> getWebDavConfig() async => const WebDavConfig();

  @override
  Future<AppLockConfig> getAppLockConfig() async => const AppLockConfig();

  @override
  Future<List<LocalShellOption>> listLocalShells() async => const [];

  @override
  Future<void> connectSession({
    required String sessionId,
    required HostProfile profile,
    required int cols,
    required int rows,
    String initialCwd = '',
  }) async {}

  @override
  void resizeSession(
    String sessionId, {
    required int cols,
    required int rows,
    int pixelWidth = 0,
    int pixelHeight = 0,
  }) {}

  @override
  void writeSession(String sessionId, Uint8List data) {}

  @override
  void disconnectSession(String sessionId) {}

  @override
  void prepareShutdown() {}

  @override
  void dispose() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeDesktopAdapter implements DesktopWindowAdapter {
  @override
  bool get isSupported => true;

  @override
  void initialize({
    required VoidCallback onCloseRequested,
    required VoidCallback onTrayShow,
    required VoidCallback onTrayExit,
  }) {}

  @override
  void showAndFocusWindow() {}

  @override
  void hideToTray() {}

  @override
  void setTrayTooltip(String tooltip) {}

  @override
  void exitApp() {}

  @override
  void dispose() {}
}

HostProfile _host(int i) => HostProfile(
  id: 'host-$i',
  name: 'prod-node-${i.toString().padLeft(2, '0')}',
  host: '10.0.1.$i',
  port: 22,
  username: 'ops',
  password: 'secret',
);

Future<AppController> _createController(Directory dir) async {
  final controller = AppController(
    backend: _TabBarTestBackend(),
    desktopAdapter: _FakeDesktopAdapter(),
  );
  await controller.initialize(dir.path);
  return controller;
}

Widget _wrapTabBar(AppController controller, {double width = 760}) {
  return MaterialApp(
    theme: NexusTheme.dark(),
    home: Scaffold(
      body: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: width,
          child: DesktopSessionTabBar(
            controller: controller,
            phaseDotColor: (_) => NexusColors.emerald,
            onSessionContextMenu: (_, _, _) {},
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets(
    'DesktopSessionTabBar hides overflow controls when few tabs fit',
    (tester) async {
      final dir = Directory.systemTemp.createTempSync('nexus_tabbar_fit_');
      addTearDown(() {
        if (dir.existsSync()) {
          dir.deleteSync(recursive: true);
        }
      });

      final controller = await _createController(dir);
      addTearDown(controller.dispose);

      await controller.openSession(_host(1));
      await controller.openSession(_host(2));

      await tester.pumpWidget(_wrapTabBar(controller, width: 900));
      await tester.pumpAndSettle();

      expect(find.text('Hosts'), findsOneWidget);
      expect(find.text('prod-node-01'), findsOneWidget);
      expect(find.text('prod-node-02'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('tab_bar_scroll_left_btn')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('tab_bar_scroll_right_btn')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('tab_bar_overflow_menu_btn')),
        findsNothing,
      );

      await tester.pump(const Duration(milliseconds: 600));
    },
  );

  testWidgets(
    'DesktopSessionTabBar supports mouse wheel scroll, arrow scroll, overflow dropdown, and middle-click close',
    (tester) async {
      final dir = Directory.systemTemp.createTempSync(
        'nexus_tabbar_overflow_',
      );
      addTearDown(() {
        if (dir.existsSync()) {
          dir.deleteSync(recursive: true);
        }
      });

      final controller = await _createController(dir);
      addTearDown(controller.dispose);

      for (var i = 1; i <= 12; i++) {
        await controller.openSession(_host(i));
      }

      await tester.pumpWidget(_wrapTabBar(controller, width: 720));
      await tester.pumpAndSettle();

      // Overflow controls + count badge appear
      expect(
        find.byKey(const ValueKey('tab_bar_scroll_left_btn')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('tab_bar_scroll_right_btn')),
        findsOneWidget,
      );
      final overflowBtn = find.byKey(const ValueKey('tab_bar_overflow_menu_btn'));
      expect(overflowBtn, findsOneWidget);
      expect(
        find.descendant(of: overflowBtn, matching: find.text('12')),
        findsOneWidget,
      );

      final scrollViewFinder = find.byKey(
        const ValueKey('desktop_tab_scroll_view'),
      );
      final scrollController = tester
          .widget<SingleChildScrollView>(scrollViewFinder)
          .controller!;

      // Latest opened session (#12) should have auto-scrolled near the right end
      expect(scrollController.offset, greaterThan(0));
      final offsetAtEnd = scrollController.offset;

      // Vertical mouse wheel negative dy should scroll left
      final scrollCenter = tester.getCenter(scrollViewFinder);
      final mouse = TestPointer(1, PointerDeviceKind.mouse);
      tester.binding.handlePointerEvent(mouse.hover(scrollCenter));
      tester.binding.handlePointerEvent(mouse.scroll(const Offset(0, -240)));
      await tester.pumpAndSettle();
      expect(scrollController.offset, lessThan(offsetAtEnd));

      // Vertical mouse wheel positive dy should scroll right again
      final offsetAfterLeftWheel = scrollController.offset;
      tester.binding.handlePointerEvent(mouse.scroll(const Offset(0, 180)));
      await tester.pumpAndSettle();
      expect(scrollController.offset, greaterThan(offsetAfterLeftWheel));

      // Primary mouse drag horizontally scrolls tabs without switching active session
      final activeBeforeDrag = controller.activeSessionId;
      final offsetBeforeDrag = scrollController.offset;
      final dragPointer = TestPointer(3, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(
        dragPointer.down(scrollCenter, buttons: kPrimaryMouseButton),
      );
      await tester.sendEventToBinding(
        dragPointer.move(scrollCenter + const Offset(160, 0)),
      );
      await tester.sendEventToBinding(dragPointer.up());
      await tester.pumpAndSettle();
      expect(scrollController.offset, lessThan(offsetBeforeDrag));
      expect(controller.activeSessionId, equals(activeBeforeDrag));

      // Click left arrow button to scroll left
      final beforeArrow = scrollController.offset;
      await tester.tap(find.byKey(const ValueKey('tab_bar_scroll_left_btn')));
      await tester.pumpAndSettle();
      expect(scrollController.offset, lessThan(beforeArrow));

      // Open overflow dropdown menu
      await tester.tap(overflowBtn);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('tab_bar_overflow_menu')),
        findsOneWidget,
      );

      // Search inside overflow menu (>= 6 sessions shows search input)
      final searchField = find.byKey(const ValueKey('tab_overflow_search_field'));
      expect(searchField, findsOneWidget);
      await tester.enterText(searchField, 'node-01');
      await tester.pumpAndSettle();

      final firstSessionId = controller.sessions.first.id;
      final firstMenuItem = find.byKey(
        ValueKey('tab_overflow_item_$firstSessionId'),
      );
      expect(firstMenuItem, findsOneWidget);

      // Select first session from dropdown -> closes menu & scrolls tab into view
      await tester.tap(firstMenuItem);
      await tester.pumpAndSettle();
      expect(controller.activeSessionId, equals(firstSessionId));
      expect(
        find.byKey(const ValueKey('tab_bar_overflow_menu')),
        findsNothing,
      );
      expect(scrollController.offset, lessThanOrEqualTo(16.0));

      // Re-open dropdown and close session #2 live from inside the menu
      await tester.tap(overflowBtn);
      await tester.pumpAndSettle();
      final secondSessionId = controller.sessions[1].id;
      await tester.tap(
        find.byKey(ValueKey('tab_overflow_close_$secondSessionId')),
      );
      await tester.pumpAndSettle();
      expect(controller.sessions.length, equals(11));
      expect(
        controller.sessions.any((s) => s.id == secondSessionId),
        isFalse,
      );

      // Dismiss dropdown by tapping outside
      await tester.tapAt(const Offset(10, 300));
      await tester.pumpAndSettle();

      // Middle-click on active visible tab (#1) closes it
      final firstTabCenter = tester.getCenter(find.text('prod-node-01'));
      final middlePointer = TestPointer(2, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(
        middlePointer.down(firstTabCenter, buttons: kMiddleMouseButton),
      );
      await tester.sendEventToBinding(middlePointer.up());
      await tester.pumpAndSettle();

      expect(controller.sessions.length, equals(10));
      expect(controller.sessions.any((s) => s.id == firstSessionId), isFalse);

      // Closing tabs back down to a fitting count immediately hides overflow controls
      while (controller.sessions.length > 2) {
        controller.closeSessionTab(controller.sessions.last.id);
      }
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('tab_bar_scroll_left_btn')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('tab_bar_scroll_right_btn')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('tab_bar_overflow_menu_btn')),
        findsNothing,
      );

      await tester.pump(const Duration(milliseconds: 600));
    },
  );
}
