import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/models.dart';
import 'app_log.dart';
import 'term_utils.dart';

/// 自定义课程（手动添加，不来自教务）。
///
/// 按「学期」存 SharedPreferences，模型直接复用 [CourseEntry]，
/// 合并进课表数据后，课表页 / 今日课程 / 桌面小组件看到的都是同一份。
class CustomCourseStore {
  CustomCourseStore._();

  static String keyOf(Term term) => 'custom_courses_${term.xnm}_${term.xqm}';

  static Future<List<CourseEntry>> load(Term term) async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(keyOf(term));
      if (raw == null || raw.isEmpty) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final out = <CourseEntry>[];
      for (final x in decoded) {
        if (x is! Map) continue;
        final c = CourseEntry.fromJson(Map<String, dynamic>.from(x));
        if (c.kcmc.isEmpty || !c.isScheduled) continue;
        out.add(c);
      }
      return out;
    } catch (e) {
      AppLog.w('课表', '读取自定义课程失败：${AppLog.brief(e)}');
      return const [];
    }
  }

  static Future<void> save(Term term, List<CourseEntry> items) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(
        keyOf(term),
        jsonEncode([for (final c in items) c.toJson()]),
      );
      AppLog.d('课表', '自定义课程已保存 ${items.length} 门');
    } catch (e) {
      AppLog.w('课表', '保存自定义课程失败：${AppLog.brief(e)}');
    }
  }
}

/// 判断两门课是否指向同一条自定义记录（用于点卡片时识别“这是我手动加的”）
bool isSameCustom(CourseEntry a, CourseEntry b) =>
    a.kcmc == b.kcmc &&
    a.weekday == b.weekday &&
    a.startSection == b.startSection &&
    a.endSection == b.endSection;
