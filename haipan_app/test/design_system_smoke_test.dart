import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jw_app/design_system/design_system.dart';

void main() {
  testWidgets('AppCard 渲染内容并响应点击', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AppCard(onTap: () => taps++, child: const Text('卡片内容')),
        ),
      ),
    );

    expect(find.text('卡片内容'), findsOneWidget);
    await tester.tap(find.text('卡片内容'));
    await tester.pump();
    expect(taps, 1);
  });

  testWidgets('AppPressable 点击触发回调且回到原始缩放', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: AppPressable(
              onTap: () => taps++,
              child: const SizedBox(width: 40, height: 40),
            ),
          ),
        ),
      ),
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(AppPressable)),
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(
      tester.widget<AnimatedScale>(find.byType(AnimatedScale)).scale,
      lessThan(1),
    );

    await gesture.up();
    await tester.pumpAndSettle();
    expect(taps, 1);
    expect(tester.widget<AnimatedScale>(find.byType(AnimatedScale)).scale, 1);
  });

  testWidgets('AppSwitch 切换并回传新值', (tester) async {
    bool? changed;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: AppSwitch(
              value: false,
              haptic: false,
              onChanged: (v) => changed = v,
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byType(AppSwitch));
    await tester.pump(const Duration(milliseconds: 400));
    expect(changed, true);
  });

  testWidgets('AppSuccessCheck 绘制勾选路径', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: Center(child: AppSuccessCheck(checked: true))),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));

    expect(
      find.descendant(
        of: find.byType(AppSuccessCheck),
        matching: find.byType(CustomPaint),
      ),
      findsOneWidget,
    );
  });

  testWidgets('AppNumberTicker 滚动到目标值', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: AppNumberTicker(value: 3.75, decimals: 2, suffix: ' 分'),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 600));

    expect(find.text('3.75 分'), findsOneWidget);
  });

  testWidgets('AppButton 点击触发回调', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AppButton(label: '保存', onPressed: () => taps++),
        ),
      ),
    );

    await tester.tap(find.text('保存'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(taps, 1);
  });

  testWidgets('AppSkeleton 渲染呼吸占位', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: AppSkeleton(height: 20))),
    );
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(AppSkeleton), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AppSkeleton),
        matching: find.byType(DecoratedBox),
      ),
      findsOneWidget,
    );
  });

  testWidgets('showAppSheet 弹出标题与内容', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showAppSheet<void>(
                context: context,
                title: '选择学期',
                builder: (context, controller) => ListView(
                  controller: controller,
                  children: const [ListTile(title: Text('2026 秋季'))],
                ),
              ),
              child: const Text('打开抽屉'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开抽屉'));
    await tester.pumpAndSettle();

    expect(find.text('选择学期'), findsOneWidget);
    expect(find.text('2026 秋季'), findsOneWidget);
  });

  testWidgets('AppOpenContainer 展开详情并可关闭', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: AppOpenContainer(
              closedBuilder: (context, open) => AppCard(
                onTap: open,
                child: const SizedBox(
                  width: 160,
                  height: 64,
                  child: Center(child: Text('课程卡片')),
                ),
              ),
              openBuilder: (context, close) => Scaffold(
                body: Center(
                  child: TextButton(
                    onPressed: close,
                    child: const Text('详情内容'),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('课程卡片'));
    await tester.pumpAndSettle();
    expect(find.text('详情内容'), findsOneWidget);

    await tester.tap(find.text('详情内容'));
    await tester.pumpAndSettle();
    expect(find.text('课程卡片'), findsOneWidget);
  });

  testWidgets('AppOpenContainer 减弱动效下关闭后卡片语义仍可读', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: Center(
                child: AppOpenContainer(
                  closedBuilder: (context, open) => AppCard(
                    onTap: open,
                    child: const SizedBox(
                      width: 160,
                      height: 64,
                      child: Center(child: Text('课程卡片')),
                    ),
                  ),
                  openBuilder: (context, close) => Scaffold(
                    body: Center(
                      child: TextButton(
                        onPressed: close,
                        child: const Text('详情内容'),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('课程卡片'));
    await tester.pumpAndSettle();
    expect(find.text('详情内容'), findsOneWidget);

    await tester.tap(find.text('详情内容'));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel(RegExp('课程卡片')), findsOneWidget);
    semantics.dispose();
  });
}
