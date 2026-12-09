import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jw_app/main.dart';
import 'package:jw_app/theme/app_theme.dart';

void main() {
  Widget host({bool disableAnimations = false}) => MaterialApp(
    theme: AppTheme.lightWith(null),
    home: MediaQuery(
      data: MediaQueryData(disableAnimations: disableAnimations),
      child: const SplashPage(),
    ),
  );

  testWidgets('开屏页：图标居中，标题与加载指示器在图标下方', (tester) async {
    await tester.pumpWidget(host());
    await tester.pump(const Duration(milliseconds: 600));

    expect(find.byType(Image), findsOneWidget);
    expect(find.text('海畔'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    final icon = tester.getCenter(find.byType(Image));
    final title = tester.getCenter(find.text('海畔'));
    final load = tester.getCenter(find.byType(CircularProgressIndicator));
    expect(title.dy, greaterThan(icon.dy));
    expect(load.dy, greaterThan(title.dy));
  });

  testWidgets('系统关闭动画时直接呈现最终状态', (tester) async {
    await tester.pumpWidget(host(disableAnimations: true));
    await tester.pump(const Duration(milliseconds: 16));

    final title = tester.widget<FadeTransition>(
      find
          .ancestor(of: find.text('海畔'), matching: find.byType(FadeTransition))
          .first,
    );
    expect(title.opacity.value, 1);
  });
}
