import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/models.dart';

/// 临时调课用的自定义课程：只存本机，按学期分开，不上传教务系统。
class CustomCourseStore {
  CustomCourseStore._();

  static String _key(String term) => 'custom.courses.$term';

  static Future<List<CourseEntry>> load(String term) async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_key(term));
      if (raw == null || raw.isEmpty) return const [];
      final list = jsonDecode(raw) as List;
      return [
        for (final e in list)
          CourseEntry.fromJson(e as Map<String, dynamic>),
      ];
    } catch (_) {
      return const [];
    }
  }

  static Future<List<CourseEntry>> add(String term, CourseEntry c) async {
    final list = [...await load(term), c];
    await _save(term, list);
    return list;
  }

  static Future<List<CourseEntry>> removeAt(String term, int index) async {
    final list = [...await load(term)];
    if (index >= 0 && index < list.length) list.removeAt(index);
    await _save(term, list);
    return list;
  }

  static Future<void> _save(String term, List<CourseEntry> list) async {
    final p = await SharedPreferences.getInstance();
    await p.setString(
      _key(term),
      jsonEncode([for (final c in list) c.toJson()]),
    );
  }
}
