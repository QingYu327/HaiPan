import 'package:flutter_test/flutter_test.dart';
import 'package:jw_app/models/models.dart';

void main() {
  test('加权平均只统计百分制成绩的学分', () {
    const grades = [
      Grade(kcmc: 'A', cj: '90', xf: '2', jd: '4.0'),
      Grade(kcmc: 'B', cj: '80', xf: '4', jd: '3.0'),
      Grade(kcmc: 'C', cj: '良好', xf: '2', jd: '3.5'),
    ];
    final s = GradeSummary.of(grades);
    expect(s.weightedAvg, closeTo(500 / 6, 1e-9));
    expect(s.gpa, closeTo(27 / 8, 1e-9));
    expect(s.totalCredit, 8);
    expect(s.courseCount, 3);
  });

  test('没有任何百分制成绩时加权平均为 0', () {
    const grades = [Grade(kcmc: 'A', cj: '合格', xf: '1', jd: '3.0')];
    expect(GradeSummary.of(grades).weightedAvg, 0);
  });
}
