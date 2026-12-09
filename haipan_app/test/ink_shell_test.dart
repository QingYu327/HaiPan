import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jw_app/theme/app_theme.dart';
import 'package:jw_app/ui/widgets/ink_shell.dart';

void main() {
  const items = [
    InkNavItem(
      label: '一',
      icon: Icons.circle_outlined,
      selectedIcon: Icons.circle,
    ),
    InkNavItem(
      label: '二',
      icon: Icons.square_outlined,
      selectedIcon: Icons.square,
    ),
    InkNavItem(label: '三', icon: Icons.star_outline, selectedIcon: Icons.star),
  ];

  Widget host() => MaterialApp(
    theme: AppTheme.lightWith(null),
    home: InkAppShell(
      items: items,
      pages: const [
        Text('PAGE-A', key: ValueKey('p0')),
        Text('PAGE-B', key: ValueKey('p1')),
        Text('PAGE-C', key: ValueKey('p2')),
      ],
    ),
  );

  // 必须带 skipOffstage: false，否则动画结束后旧页进入 Offstage，
  // 页面自身的 FadeTransition 会被跳过，误取到路由层恒为 1 的 fade。
  double pageOpacity(WidgetTester tester, String text) {
    final fade = find.ancestor(
      of: find.text(text, skipOffstage: false),
      matching: find.byType(FadeTransition, skipOffstage: false),
    );
    return tester.widgetList<FadeTransition>(fade).first.opacity.value;
  }

  testWidgets('切 tab 时旧页先淡出、新页再淡入，两页永不同时可见', (tester) async {
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();
    expect(pageOpacity(tester, 'PAGE-A'), 1);

    await tester.tap(find.text('二'));
    var overlap = false;
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      final aVisible = pageOpacity(tester, 'PAGE-A') > 0.01;
      final bVisible = pageOpacity(tester, 'PAGE-B') > 0.01;
      if (aVisible && bVisible) overlap = true;
    }
    expect(overlap, isFalse, reason: '新旧页同时可见会产生残影');
    await tester.pumpAndSettle();
    expect(pageOpacity(tester, 'PAGE-B'), 1);
  });

  testWidgets('连点 tab 不会把半透明旧页跳回不透明', (tester) async {
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();

    await tester.tap(find.text('二'));
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tap(find.text('三'));
    // 切换后旧页（B）不应短暂出现不透明闪烁，新页（C）正常淡入
    await tester.pump(const Duration(milliseconds: 16));
    expect(pageOpacity(tester, 'PAGE-B'), lessThan(0.01));
    await tester.pumpAndSettle();
    expect(pageOpacity(tester, 'PAGE-C'), 1);
  });
}
