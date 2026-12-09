import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jw_app/api/usage_api.dart';
import 'package:jw_app/ui/profile/usage_page.dart';

void main() {
  testWidgets('备注弹窗按返回键关闭不抛异常', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          usageCountProvider.overrideWith(
            (ref) async => (
              count: 1,
              placeholder: false,
              ids: const ['100000000'],
              joined: const {'100000000': 1700000000000},
              active: const {
                '100000000': (seen: 1700000000000, ver: '2.0.0+4203'),
              },
            ),
          ),
        ],
        child: const MaterialApp(home: UsagePage()),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));

    await tester.tap(find.text('100000000'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('备注 100000000'), findsOneWidget);

    // 弹窗退场动画期间返回：旧实现持有外部 controller 会在此崩溃
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    expect(find.text('备注 100000000'), findsNothing);
  });
}
