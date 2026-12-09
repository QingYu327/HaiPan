import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jw_app/api/jw_apis.dart';
import 'package:jw_app/api/jw_client.dart';
import 'package:jw_app/models/models.dart';
import 'package:jw_app/ui/grade/grade_detail_page.dart';

class _FakeGradeApi extends GradeApi {
  _FakeGradeApi() : super(JwClient());

  @override
  Future<List<GradeComponent>> fetchDetails(
    Grade grade, {
    bool force = false,
  }) async => const [
    GradeComponent(name: '平时', ratio: '30%', score: '84'),
    GradeComponent(name: '期末', ratio: '70%', score: '91'),
    GradeComponent(name: '总评', score: '89'),
  ];
}

void main() {
  testWidgets('成绩详情展示分项与总评', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [gradeApiProvider.overrideWithValue(_FakeGradeApi())],
        child: MaterialApp(
          home: GradeDetailPage(
            grade: const Grade(
              kcmc: '高等数学',
              cj: '89',
              xf: '4.0',
              jd: '3.5',
              xqmmc: '第一学期',
              kcxzmc: '必修',
            ),
            onClose: () {},
          ),
        ),
      ),
    );
    // 页面先等容器展开动画结束再让内容入场，测试需推进计时器
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();

    expect(find.text('高等数学'), findsWidgets);
    expect(find.text('平时'), findsOneWidget);
    expect(find.text('期末'), findsOneWidget);
    expect(find.text('占比 30%'), findsOneWidget);
    expect(find.text('总评'), findsOneWidget);
    expect(find.text('89'), findsNWidgets(2));
  });
}
