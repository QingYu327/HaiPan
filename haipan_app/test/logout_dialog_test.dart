import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jw_app/providers/session_provider.dart';
import 'package:jw_app/theme/app_theme.dart';
import 'package:jw_app/ui/widgets/logout_dialog.dart';

class _FakeSession extends SessionNotifier {
  final calls = <bool>[];

  @override
  SessionState build() =>
      const SessionState(status: SessionStatus.loggedIn, savedUsername: 'x');

  @override
  Future<void> logout({bool clearCache = false}) async {
    calls.add(clearCache);
    state = const SessionState(status: SessionStatus.loggedOut);
  }
}

void main() {
  testWidgets('退出确认后默认保留缓存，选全部清除才传 clearCache=true', (tester) async {
    final fake = _FakeSession();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sessionProvider.overrideWith(() => fake)],
        child: MaterialApp(
          theme: AppTheme.light,
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => Center(
                child: TextButton(
                  onPressed: () => confirmLogout(context, ref),
                  child: const Text('退出登录'),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    // 取消第一层确认：不发请求
    await tester.tap(find.text('退出登录'));
    await tester.pumpAndSettle();
    expect(find.text('确定要退出当前账号吗？'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(fake.calls, isEmpty);

    // 保留缓存
    await tester.tap(find.text('退出登录'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('退出'));
    await tester.pumpAndSettle();
    expect(find.text('清除本地数据？'), findsOneWidget);
    await tester.tap(find.text('保留缓存'));
    await tester.pumpAndSettle();
    expect(fake.calls, [false]);

    // 全部清除
    await tester.tap(find.text('退出登录'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('退出'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('全部清除'));
    await tester.pumpAndSettle();
    expect(fake.calls, [false, true]);
  });
}
