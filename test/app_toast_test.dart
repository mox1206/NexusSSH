import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_ssh/src/ui/app_theme.dart';
import 'package:nexus_ssh/src/ui/app_toast.dart';

void main() {
  tearDown(AppToast.dismissAll);

  Widget wrapHost({required void Function(BuildContext) onTrigger}) {
    return MaterialApp(
      theme: NexusTheme.dark(),
      home: Scaffold(
        body: Center(
          child: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => onTrigger(context),
              child: const Text('Trigger'),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('renders top-center below desktop tab bar and auto-dismisses', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      wrapHost(
        onTrigger: (ctx) => AppToast.success(
          ctx,
          '已复制到剪贴板',
          duration: const Duration(milliseconds: 500),
        ),
      ),
    );

    await tester.tap(find.text('Trigger'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));

    expect(find.text('已复制到剪贴板'), findsOneWidget);
    expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);

    final toastRect = tester.getRect(find.text('已复制到剪贴板'));
    // Must sit below the 42px desktop tab bar and near horizontal center.
    expect(toastRect.top, greaterThanOrEqualTo(AppToast.topOffset));
    expect(toastRect.bottom, lessThan(140));
    expect((toastRect.center.dx - 640).abs(), lessThan(40));

    // Wait for timer + fade-out animation.
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(find.text('已复制到剪贴板'), findsNothing);
  });

  testWidgets('caps visible stack at 2 and deduplicates identical toasts', (
    tester,
  ) async {
    late BuildContext captured;
    await tester.pumpWidget(
      wrapHost(
        onTrigger: (ctx) => captured = ctx,
      ),
    );
    await tester.tap(find.text('Trigger'));
    await tester.pump();

    AppToast.info(captured, '消息一', duration: const Duration(seconds: 5));
    AppToast.info(captured, '消息一', duration: const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.text('消息一'), findsOneWidget);

    AppToast.warning(captured, '消息二', duration: const Duration(seconds: 5));
    AppToast.error(captured, '消息三', duration: const Duration(seconds: 5));
    await tester.pumpAndSettle();

    expect(find.text('消息一'), findsNothing);
    expect(find.text('消息二'), findsOneWidget);
    expect(find.text('消息三'), findsOneWidget);
    expect(find.byIcon(Icons.warning_amber_rounded), findsOneWidget);
    expect(find.byIcon(Icons.error_rounded), findsOneWidget);
  });

  testWidgets('close button dismisses toast immediately', (tester) async {
    await tester.pumpWidget(
      wrapHost(
        onTrigger: (ctx) => AppToast.error(
          ctx,
          '同步失败',
          duration: const Duration(seconds: 10),
        ),
      ),
    );

    await tester.tap(find.text('Trigger'));
    await tester.pumpAndSettle();
    expect(find.text('同步失败'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pumpAndSettle();
    expect(find.text('同步失败'), findsNothing);
  });

  testWidgets('hovering pauses auto-dismiss until pointer leaves', (
    tester,
  ) async {
    await tester.pumpWidget(
      wrapHost(
        onTrigger: (ctx) => AppToast.info(
          ctx,
          '悬停测试提示',
          duration: const Duration(milliseconds: 600),
        ),
      ),
    );

    await tester.tap(find.text('Trigger'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    expect(find.text('悬停测试提示'), findsOneWidget);

    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);

    await gesture.moveTo(tester.getCenter(find.text('悬停测试提示')));
    await tester.pump(const Duration(milliseconds: 1000));
    expect(find.text('悬停测试提示'), findsOneWidget);

    await gesture.moveTo(const Offset(10, 500));
    await tester.pump(const Duration(milliseconds: 1400));
    await tester.pumpAndSettle();
    expect(find.text('悬停测试提示'), findsNothing);
  });

  testWidgets('appears above modal dialogs via root overlay', (tester) async {
    await tester.pumpWidget(
      wrapHost(
        onTrigger: (ctx) {
          showDialog<void>(
            context: ctx,
            builder: (dialogCtx) => AlertDialog(
              content: ElevatedButton(
                onPressed: () => AppToast.success(
                  dialogCtx,
                  '弹窗内保存成功',
                  duration: const Duration(seconds: 3),
                ),
                child: const Text('SaveInDialog'),
              ),
            ),
          );
        },
      ),
    );

    await tester.tap(find.text('Trigger'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('SaveInDialog'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    expect(find.text('弹窗内保存成功'), findsOneWidget);
  });
}
