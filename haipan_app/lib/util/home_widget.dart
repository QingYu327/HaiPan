import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/models.dart';
import '../theme/ink_tokens.dart';
import 'app_log.dart';
import 'term_utils.dart';

/// 桌面小组件数据同步：4×2 宽版与 2×2 紧凑版共用。
///
/// 把渲染所需的最小快照写入 SharedPreferences（原生小组件读取
/// `flutter.widget.payload`），再通知原生立即刷新。
/// 快照包含当前周次与本周周一日期，小组件据此自行推算跨天后的周次。
class HomeWidgetSync {
  HomeWidgetSync._();

  static const _ch = MethodChannel('cn.gdou.xiuhong/widget');
  static const _key = 'widget.payload';

  /// 仅请求原生重绘（作息时间等配置变化时使用，不需要重写数据快照）
  static Future<void> refresh() async {
    if (!Platform.isAndroid) return;
    try {
      await _ch.invokeMethod('refresh');
    } catch (e) {
      AppLog.w('小组件', '刷新失败：${AppLog.brief(e)}');
    }
  }

  /// 退出/换号时清除快照并让组件重绘为空态
  static Future<void> clear() async {
    if (!Platform.isAndroid) return;
    try {
      final p = await SharedPreferences.getInstance();
      await p.remove(_key);
      await _ch.invokeMethod('refresh');
    } catch (e) {
      AppLog.w('小组件', '清除快照失败：${AppLog.brief(e)}');
    }
  }

  static Future<void> update({Timetable? timetable, List<Exam>? exams}) async {
    if (!Platform.isAndroid) return;
    if (timetable == null && exams == null) return;
    try {
      final now = DateTime.now();
      final week = TermUtils.estimatedCurrentWeek(TermUtils.currentTerm()) ?? 0;
      final monday = DateTime(
        now.year,
        now.month,
        now.day,
      ).subtract(Duration(days: now.weekday - 1));
      final p = await SharedPreferences.getInstance();
      // 上一次的快照：某一边数据还没到时沿用它，不要把已有内容写成空。
      // 冷启动时考试比课表慢，若先把 exams 写成空数组，小组件会一直显示
      // 「没有考试」，直到用户手动打开考试页触发一次刷新。
      Map<String, dynamic>? previous;
      final raw = p.getString(_key);
      if (raw != null) {
        try {
          previous = jsonDecode(raw) as Map<String, dynamic>;
        } catch (_) {
          previous = null;
        }
      }
      final fallbackCourses = <Map<String, Object>>[
        for (final e in (previous?['courses'] as List? ?? const []))
          Map<String, Object>.from(e as Map),
      ];
      final fallbackExams = <Map<String, Object>>[
        for (final e in (previous?['exams'] as List? ?? const []))
          Map<String, Object>.from(e as Map),
      ];

      List<Map<String, Object>> courses;
      if (timetable != null) {
        // 课程色条：与课表页一致，按课程首次出现的顺序分配色板，同一门课同色
        final colorIndex = <String, int>{};
        for (final c in timetable.courses) {
          if (!c.isScheduled) continue;
          colorIndex.putIfAbsent(
            c.kcmc,
            () => colorIndex.length % InkCourseTints.light.length,
          );
        }
        courses = <Map<String, Object>>[
          for (final c in timetable.courses)
            if (c.isScheduled)
              {
                'w': c.weekday,
                's': c.startSection,
                'e': c.endSection,
                'n': c.kcmc,
                'r': c.room,
                'ws': c.weeks.toList()..sort(),
                // 浅色 / 深色玻璃各自取强调色，供 2×2 组件的课程色条使用
                'cl': InkCourseTints.light[colorIndex[c.kcmc] ?? 0].$2
                    .toARGB32(),
                'cd': InkCourseTints.dark[colorIndex[c.kcmc] ?? 0].$2
                    .toARGB32(),
              },
        ];
      } else {
        courses = fallbackCourses;
      }

      List<Map<String, Object>> upcoming;
      if (exams != null && exams.isNotEmpty) {
        upcoming = <Map<String, Object>>[
          for (final e in exams)
            if (e.startAt != null)
              {
                'n': e.kcmc,
                'at': e.startAt!.millisecondsSinceEpoch,
                'p': e.cdmc,
              },
        ]..sort((a, b) => (a['at'] as int).compareTo(b['at'] as int));
      } else {
        // 空列表也沿用上次：过一次接口异常就把考试区清空太伤；
        // 真正过期的考试会由原生端按时间过滤掉，不会一直挂着。
        upcoming = fallbackExams;
      }

      final payload = jsonEncode({
        'at': now.millisecondsSinceEpoch,
        'week': week,
        'monday': monday.millisecondsSinceEpoch,
        'courses': courses,
        'exams': upcoming,
      });
      await p.setString(_key, payload);
      await _ch.invokeMethod('refresh');
      AppLog.d('小组件', '已同步 ${courses.length} 门课 / ${upcoming.length} 场考试');
    } catch (e) {
      AppLog.w('小组件', '同步失败：${AppLog.brief(e)}');
    }
  }
}
