import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/couple_api.dart';
import '../api/jw_apis.dart';
import '../api/jw_client.dart';
import '../api/usage_api.dart';
import '../models/couple_models.dart';
import '../models/models.dart';
import '../util/app_log.dart';
import '../util/campus_tunnel.dart';
import '../util/custom_course_store.dart';
import '../util/home_widget.dart';
import '../util/local_cache.dart';
import '../debug/demo_data.dart';
import '../util/refresh_gate.dart';
import '../util/term_utils.dart';
import 'session_provider.dart';
import 'settings_provider.dart';

/// 各页面独立学期（课表/学业/修读互不影响），
/// scope：timetable / study（成绩+考试共用）/ academic
final termProvider = StateProvider.family<Term, String>(
  (ref, scope) => TermUtils.currentTerm(),
);

/// 入学年份：按学号前 4 位判定（如 20241xxx → 2024），
/// 用于屏蔽入学前的学期选项；解析失败时回退到较宽松的 2020
final enrollmentYearProvider = Provider<int>((ref) {
  final xh = ref.watch(sessionProvider).student.xh;
  final y = xh.length >= 4 ? int.tryParse(xh.substring(0, 4)) : null;
  return (y != null && y >= 2000 && y <= 2100) ? y : 2020;
});

/// 当前展示的学生身份：演示模式下换成虚构身份，避免宣传截图暴露真实信息。
final displayStudentProvider = Provider<StudentInfo>((ref) {
  if (ref.watch(settingsProvider.select((s) => s.demoMode))) {
    return DemoData.student;
  }
  return ref.watch(sessionProvider).student;
});

/// 课表：磁盘缓存优先秒开，随后后台静默刷新
final timetableProvider = AsyncNotifierProvider<TimetableNotifier, Timetable>(
  TimetableNotifier.new,
);

/// 自定义课程（手动添加）：变更后课表自动重建并合并，无需重新拉教务
final customCoursesProvider =
    AsyncNotifierProvider<CustomCoursesNotifier, List<CourseEntry>>(
      CustomCoursesNotifier.new,
    );

class CustomCoursesNotifier extends AsyncNotifier<List<CourseEntry>> {
  @override
  Future<List<CourseEntry>> build() async {
    final term = ref.watch(termProvider('timetable'));
    return CustomCourseStore.load(term);
  }

  Future<void> add(CourseEntry entry) async {
    final term = ref.read(termProvider('timetable'));
    final list = [...(state.valueOrNull ?? const <CourseEntry>[]), entry];
    state = AsyncValue.data(list);
    await CustomCourseStore.save(term, list);
  }

  Future<void> remove(CourseEntry entry) async {
    final term = ref.read(termProvider('timetable'));
    final list = [...(state.valueOrNull ?? const <CourseEntry>[])]
      ..removeWhere((c) => isSameCustom(c, entry));
    state = AsyncValue.data(list);
    await CustomCourseStore.save(term, list);
  }

  /// 编辑已有自定义课程：按原记录定位后整体替换
  Future<void> replace(CourseEntry oldEntry, CourseEntry next) async {
    final term = ref.read(termProvider('timetable'));
    final list = [...(state.valueOrNull ?? const <CourseEntry>[])];
    final i = list.indexWhere((c) => isSameCustom(c, oldEntry));
    if (i >= 0) {
      list[i] = next;
    } else {
      list.add(next);
    }
    state = AsyncValue.data(list);
    await CustomCourseStore.save(term, list);
  }
}

class TimetableNotifier extends AsyncNotifier<Timetable> {
  String? _key;

  static String keyOf(Term term) => 'cache_timetable_${term.xnm}_${term.xqm}';

  /// 课表缓存结构版本：v2 起每行带课程代码/学分/课程类别（通识学分页依赖）。
  /// 老缓存缺这些字段，标记未就绪时后台静默重拉一次，不阻塞首屏。
  static const String _schemaKey = 'cache_timetable_schema';
  static const String _schemaVersion = '2';

  /// 把手动添加的课程并进教务课表：课表页、今日课程、桌面小组件共用同一份数据
  Timetable _merge(Timetable t, List<CourseEntry> custom) {
    if (custom.isEmpty) return t;
    var maxSection = t.maxSection;
    for (final c in custom) {
      if (c.endSection > maxSection) maxSection = c.endSection;
    }
    return Timetable(
      courses: [...t.courses, ...custom],
      sjk: t.sjk,
      student: t.student,
      maxSection: maxSection,
    );
  }

  @override
  Future<Timetable> build() async {
    if (ref.watch(settingsProvider.select((s) => s.demoMode))) {
      return DemoData.timetable();
    }
    final term = ref.watch(termProvider('timetable'));
    // 订阅自定义课程：增删后自动重建，无需重新拉教务
    final custom = await ref.watch(customCoursesProvider.future);
    final key = keyOf(term);
    _key = key;
    final cached = await LocalCache.read(key);
    if (cached != null) {
      try {
        final t = Timetable.fromJson(
          jsonDecode(cached) as Map<String, dynamic>,
        );
        AppLog.d('缓存', '课表 ${term.shortLabel} 缓存秒开 ${t.courses.length} 门');
        // 老版本缓存缺课程代码/学分/课程类别，直接后台重拉一次
        if (await LocalCache.read(_schemaKey) == _schemaVersion) {
          unawaited(_refreshIfStale(term, key));
        } else {
          unawaited(_silentRefresh(term, key));
        }
        return _merge(t, custom);
      } catch (_) {
        // 缓存损坏则走在线
      }
    }
    return _merge(await _fetch(term, key), custom);
  }

  Future<Timetable> _fetch(Term term, String key) async {
    final sw = Stopwatch()..start();
    final Timetable t;
    try {
      t = await ref.read(timetableApiProvider).fetch(term);
    } catch (e) {
      AppLog.feature(
        '课表加载',
        ok: false,
        ms: sw.elapsedMilliseconds,
        detail: '${term.shortLabel} ${AppLog.brief(e)}',
      );
      rethrow;
    }
    await LocalCache.write(key, jsonEncode(t.toJson()));
    await LocalCache.write(_schemaKey, _schemaVersion);
    AppLog.feature(
      '课表加载',
      ok: true,
      ms: sw.elapsedMilliseconds,
      detail: '${term.shortLabel} ${t.courses.length} 门',
    );
    // 课表自带学籍信息：登录时没取到的姓名/学号，在这里补全
    unawaited(ref.read(sessionProvider.notifier).mergeStudent(t.student));
    // 开学日随课表一起校准（成功后落盘，之后离线也能算准当前周）
    unawaited(_syncCalendar(term));
    return t;
  }

  /// 拉取教务校历，取第 1 周日期作为开学日；失败静默，保留原估算值。
  Future<void> _syncCalendar(Term term) async {
    try {
      final cal = await ref.read(timetableApiProvider).fetchCalendar(term);
      final start = cal?.startDate;
      if (start == null) return;
      await TermUtils.saveStart(term, start);
      AppLog.d('课表', '${term.shortLabel} 开学日校准为 $start');
    } catch (e) {
      AppLog.w('课表', '开学日校准失败：${AppLog.brief(e)}');
    }
  }

  /// 后台静默刷新：成功才替换页面数据，失败保留缓存
  Future<void> _silentRefresh(Term term, String key) async {
    try {
      // 自动刷新走闸门，避免与其它页面的自动刷新同时抢占公网通道
      final t = await RefreshGate.instance.run(() => _fetch(term, key));
      final custom =
          ref.read(customCoursesProvider).valueOrNull ?? const <CourseEntry>[];
      if (_key == key) state = AsyncValue.data(_merge(t, custom));
    } catch (e) {
      // 后台刷新失败有本地缓存兜底，用户看到的是旧数据，不算错误
      AppLog.w('课表', '${term.shortLabel} 后台刷新失败：${AppLog.brief(e)}');
    }
  }

  /// 缓存仍新鲜时不打网络：避免每次进页面都并发抢占公网通道
  Future<void> _refreshIfStale(Term term, String key) async {
    if (await LocalCache.isFresh(key)) return;
    await _silentRefresh(term, key);
  }

  /// 下拉刷新 / 重试：强制走在线
  Future<void> refresh() async {
    if (ref.read(settingsProvider).demoMode) {
      state = AsyncValue.data(DemoData.timetable());
      return;
    }
    final term = ref.read(termProvider('timetable'));
    final key = keyOf(term);
    _key = key;
    try {
      final t = await _fetch(term, key);
      final custom =
          ref.read(customCoursesProvider).valueOrNull ?? const <CourseEntry>[];
      state = AsyncValue.data(_merge(t, custom));
    } catch (e, st) {
      if (state.value == null) state = AsyncValue.error(e, st);
      rethrow;
    }
  }
}

/// 当前学期课表（不随课表页的学期选择变化），用于通识/学业等跨页校正。
/// 优先复用课表页已加载的数据；若课表页停在其他学期，则直接读本学期待缓存。
final currentTimetableProvider = FutureProvider<Timetable?>((ref) async {
  final current = TermUtils.currentTerm();
  final selected = ref.watch(termProvider('timetable'));
  final tt = ref.watch(timetableProvider);
  if (selected == current) return tt.valueOrNull;
  final raw = await LocalCache.read(TimetableNotifier.keyOf(current));
  if (raw == null || raw.isEmpty) return null;
  try {
    return Timetable.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  } catch (_) {
    return null;
  }
});

/// 本学期选课记录（含**自主选课**的通识选修）。
///
/// 学业接口只给修读计划内的课，自主选课拿不到；通识学分页用它补全「在修」。
/// 只在本学期、已登录时请求一次（不缓存：字段少、变动少、页面按需拉起）。
final courseSelectionProvider =
    FutureProvider.autoDispose<List<SelectedCourse>>((ref) async {
      if (ref.watch(settingsProvider.select((s) => s.demoMode))) {
        return const [];
      }
      if (ref.watch(sessionProvider).status != SessionStatus.loggedIn) {
        return const [];
      }
      final client = ref.watch(jwClientProvider);
      return CourseSelectionApi(client).fetch(TermUtils.currentTerm());
    });

/// 通识拓展课的七类归属（课程归属）：课表 kbList 只有课程类别，
/// 归属要到「课程信息」弹窗按 kch_id 查。静态数据，接口层已按 kch_id 缓存。
final geCourseBelongProvider =
    FutureProvider.autoDispose<Map<String, String>>((ref) async {
      if (ref.watch(settingsProvider.select((s) => s.demoMode))) {
        return const {};
      }
      if (ref.watch(sessionProvider).status != SessionStatus.loggedIn) {
        return const {};
      }
      final client = ref.watch(jwClientProvider);
      final tt = await ref.watch(currentTimetableProvider.future);
      if (tt == null) return const {};
      final ids = <String>{};
      for (final c in [...tt.courses, ...tt.sjk]) {
        if (c.kchId.isEmpty || !c.kclbmc.contains('通识')) continue;
        ids.add(c.kchId);
      }
      if (ids.isEmpty) return const {};
      final api = CourseInfoApi(client);
      final out = <String, String>{};
      for (final id in ids) {
        final belong = await api.fetchBelong(id);
        if (belong != null && belong.isNotEmpty) out[id] = belong;
      }
      return out;
    });

/// 成绩 + 汇总：缓存优先，进入页面后后台刷新
final gradesProvider =
    AsyncNotifierProvider<GradesNotifier, (List<Grade>, GradeSummary)>(
      GradesNotifier.new,
    );

class GradesNotifier extends AsyncNotifier<(List<Grade>, GradeSummary)> {
  String? _key;

  /// 同一学期的并发请求合并：学期自动回退时，回退触发的重建与页面刷新
  /// 会同时发起同一条查询，实测会让同一学期请求两次。
  static final Map<String, Future<(List<Grade>, GradeSummary)>> _inflight = {};

  static String keyOf(Term term) => 'cache_grade_${term.xnm}_${term.xqm}';

  @override
  Future<(List<Grade>, GradeSummary)> build() async {
    if (ref.watch(settingsProvider.select((s) => s.demoMode))) {
      final list = DemoData.grades();
      return (list, GradeSummary.of(list));
    }
    final term = ref.watch(termProvider('study'));
    final key = keyOf(term);
    _key = key;
    final cached = await LocalCache.read(key);
    if (cached != null) {
      try {
        final list = (jsonDecode(cached) as List)
            .map((e) => Grade.fromJson(e as Map<String, dynamic>))
            .toList();
        AppLog.d('缓存', '成绩 ${term.shortLabel} 缓存秒开 ${list.length} 条');
        unawaited(_refreshIfStale(term, key));
        return (list, GradeSummary.of(list));
      } catch (_) {}
    }
    return _fetch(term, key);
  }

  Future<(List<Grade>, GradeSummary)> _fetch(Term term, String key) {
    final running = _inflight[key];
    if (running != null) return running;
    final f = _fetchOnce(term, key);
    _inflight[key] = f;
    return f.whenComplete(() {
      if (identical(_inflight[key], f)) _inflight.remove(key);
    });
  }

  Future<(List<Grade>, GradeSummary)> _fetchOnce(Term term, String key) async {
    final sw = Stopwatch()..start();
    final List<Grade> list;
    try {
      list = await ref.read(gradeApiProvider).fetch(term);
    } catch (e) {
      AppLog.feature(
        '成绩加载',
        ok: false,
        ms: sw.elapsedMilliseconds,
        detail: '${term.shortLabel} ${AppLog.brief(e)}',
      );
      rethrow;
    }
    // 空结果不落盘，避免一次异常响应把「该学期没有成绩」缓存 10 分钟
    if (list.isNotEmpty) {
      await LocalCache.write(
        key,
        jsonEncode([for (final g in list) g.toJson()]),
      );
    }
    AppLog.feature(
      '成绩加载',
      ok: true,
      ms: sw.elapsedMilliseconds,
      detail: '${term.shortLabel} ${list.length} 条',
    );
    return (list, GradeSummary.of(list));
  }

  Future<void> _silentRefresh(Term term, String key) async {
    try {
      final d = await RefreshGate.instance.run(() => _fetch(term, key));
      if (_key == key) state = AsyncValue.data(d);
    } catch (e) {
      AppLog.w('成绩', '${term.shortLabel} 后台刷新失败：${AppLog.brief(e)}');
    }
  }

  /// 缓存仍新鲜时不打网络（手动下拉刷新不受限）
  Future<void> _refreshIfStale(Term term, String key) async {
    if (await LocalCache.isFresh(key)) return;
    await _silentRefresh(term, key);
  }

  Future<void> refresh() async {
    if (ref.read(settingsProvider).demoMode) {
      final list = DemoData.grades();
      state = AsyncValue.data((list, GradeSummary.of(list)));
      return;
    }
    final term = ref.read(termProvider('study'));
    final key = keyOf(term);
    _key = key;
    try {
      final d = await _fetch(term, key);
      state = AsyncValue.data(d);
      // 手动刷新承担"全部重新拉取"：顺带让成绩分项明细缓存失效
      await LocalCache.removeWhere((k) => k.startsWith('cache_grade_detail_'));
    } catch (e, st) {
      if (state.value == null) state = AsyncValue.error(e, st);
      rethrow;
    }
  }
}

/// 考试安排：缓存优先，进入页面后后台刷新
final examsProvider = AsyncNotifierProvider<ExamsNotifier, List<Exam>>(
  ExamsNotifier.new,
);

class ExamsNotifier extends AsyncNotifier<List<Exam>> {
  String? _key;

  static String keyOf(Term term) => 'cache_exam_${term.xnm}_${term.xqm}';

  @override
  Future<List<Exam>> build() async {
    if (ref.watch(settingsProvider.select((s) => s.demoMode))) {
      final list = DemoData.exams();
      _sortExams(list);
      return list;
    }
    final term = ref.watch(termProvider('study'));
    final key = keyOf(term);
    _key = key;
    final cached = await LocalCache.read(key);
    if (cached != null) {
      try {
        final list = (jsonDecode(cached) as List)
            .map((e) => Exam.fromJson(e as Map<String, dynamic>))
            .toList();
        _sortExams(list);
        AppLog.d('缓存', '考试 ${term.shortLabel} 缓存秒开 ${list.length} 场');
        unawaited(_refreshIfStale(term, key));
        return list;
      } catch (_) {}
    }
    return _fetch(term, key);
  }

  Future<List<Exam>> _fetch(Term term, String key) async {
    final sw = Stopwatch()..start();
    final List<Exam> list;
    try {
      list = await ref.read(examApiProvider).fetch(term);
    } catch (e) {
      AppLog.feature(
        '考试加载',
        ok: false,
        ms: sw.elapsedMilliseconds,
        detail: '${term.shortLabel} ${AppLog.brief(e)}',
      );
      rethrow;
    }
    _sortExams(list);
    // 空结果不落盘：万一是「首包落到登录页」被解析成空，缓存会让它粘 10 分钟，
    // 页面上就一直「该学期暂无考试」并回退学期。空结果只影响本次，下次重新拉。
    if (list.isNotEmpty) {
      await LocalCache.write(
        key,
        jsonEncode([for (final e in list) e.toJson()]),
      );
    }
    AppLog.feature(
      '考试加载',
      ok: true,
      ms: sw.elapsedMilliseconds,
      detail: '${term.shortLabel} ${list.length} 场',
    );
    return list;
  }

  Future<void> _silentRefresh(Term term, String key) async {
    try {
      final list = await RefreshGate.instance.run(() => _fetch(term, key));
      if (_key == key) state = AsyncValue.data(list);
    } catch (e) {
      AppLog.w('考试', '${term.shortLabel} 后台刷新失败：${AppLog.brief(e)}');
    }
  }

  /// 缓存仍新鲜时不打网络（手动下拉刷新不受限）
  Future<void> _refreshIfStale(Term term, String key) async {
    if (await LocalCache.isFresh(key)) return;
    await _silentRefresh(term, key);
  }

  Future<void> refresh() async {
    if (ref.read(settingsProvider).demoMode) {
      final list = DemoData.exams();
      _sortExams(list);
      state = AsyncValue.data(list);
      return;
    }
    final term = ref.read(termProvider('study'));
    final key = keyOf(term);
    _key = key;
    try {
      final list = await _fetch(term, key);
      state = AsyncValue.data(list);
    } catch (e, st) {
      if (state.value == null) state = AsyncValue.error(e, st);
      rethrow;
    }
  }
}

/// 未考的按时间正序在前，已结束的按时间倒序垫后，保证列表顶部的永远是“下一场”。
void _sortExams(List<Exam> list) {
  final today = DateTime.now();
  final startOfDay = DateTime(today.year, today.month, today.day);
  list.sort((a, b) {
    final da = a.startAt;
    final db = b.startAt;
    if (da == null || db == null) return a.kssj.compareTo(b.kssj);
    final endedA = da.isBefore(startOfDay);
    final endedB = db.isBefore(startOfDay);
    if (endedA != endedB) return endedA ? 1 : -1;
    return endedA ? db.compareTo(da) : da.compareTo(db);
  });
}

/// 学业数据：课程分类 + 修读总览
typedef AcademicData = ({
  List<AcademicCategory> categories,
  AcademicOverview overview,
});

/// 学业情况：磁盘缓存优先秒开（进入页面不卡加载），成功后后台静默刷新
final academicProvider =
    NotifierProvider<AcademicNotifier, AsyncValue<AcademicData>>(
      AcademicNotifier.new,
    );

class AcademicNotifier extends Notifier<AsyncValue<AcademicData>> {
  String? _activeKey; // 防止旧学期的慢请求覆盖新数据

  @override
  AsyncValue<AcademicData> build() {
    if (ref.watch(settingsProvider.select((s) => s.demoMode))) {
      return AsyncValue.data(DemoData.academic());
    }
    final term = ref.watch(termProvider('academic'));
    final xh = ref.watch(sessionProvider).student.xh;
    // 后台跑缓存优先 + 在线刷新（不阻塞 build）
    _load(term, xh);
    return const AsyncValue.loading();
  }

  /// v3 起把「本学期选课记录」补充进修读分类（选修/体育/英语等在读课），
  /// 旧缓存没有这部分，换 key 触发一次在线重建。
  static String keyOf(Term term) => 'cache_academic_v3_${term.xnm}_${term.xqm}';

  String _cacheKey(Term term) => AcademicNotifier.keyOf(term);

  /// 已有关键路径：读磁盘缓存即时展示，缓存过期才后台拉取更新
  Future<void> _load(Term term, String xh, {bool force = false}) async {
    final key = _cacheKey(term);
    _activeKey = key;
    // 1) 磁盘缓存优先（秒开，数据即当前正确口径）
    var hasCache = false;
    try {
      final cached = await LocalCache.read(key);
      if (cached != null) {
        hasCache = true;
        AppLog.d('缓存', '学业 ${term.shortLabel} 命中本地缓存');
        state = AsyncValue.data(
          _academicDecode(jsonDecode(cached) as Map<String, dynamic>),
        );
      }
    } catch (_) {
      // 缓存损坏则忽略，走在线拉取
    }
    // 学业数据一学期才变动几次：未登录 / 游客态直接展示离线缓存，
    // 不再发注定失败的在线请求；没有缓存才交给页面显示未登录空态。
    final loggedIn = ref.read(sessionProvider).status == SessionStatus.loggedIn;
    if (!loggedIn) {
      if (!hasCache) {
        state = AsyncValue.error(StateError('未登录且无本地缓存'), StackTrace.current);
      }
      return;
    }
    // 2) 缓存仍新鲜则跳过自动刷新（手动下拉/重试始终强制在线）
    // 学业需串行/多路拉取全部计划，公网高延迟下成本最高；口径变化很慢，
    // 因此自动刷新窗口放宽到 30 分钟，手动刷新仍立即走在线。
    if (!force &&
        hasCache &&
        await LocalCache.isFresh(key, const Duration(minutes: 30))) {
      return;
    }
    // 自动刷新走闸门（学业是多计划请求，最久，排到前两位即可）
    if (force) {
      await _refreshOnline(term, xh, key);
    } else {
      await RefreshGate.instance.run(() => _refreshOnline(term, xh, key));
    }
  }

  Future<void> _refreshOnline(Term term, String xh, String key) async {
    final sw = Stopwatch()..start();
    try {
      final fetched = await ref.read(academicApiProvider).fetch(xh, term);
      final d = await _withCurrentElectives(fetched, term);
      await LocalCache.write(key, _academicEncode(d));
      AppLog.feature(
        '学业加载',
        ok: true,
        ms: sw.elapsedMilliseconds,
        detail: '${term.shortLabel} ${d.overview.planCourses} 门',
      );
      if (state.value == null || _activeKey == key) {
        state = AsyncValue.data(d);
      }
    } catch (e) {
      AppLog.feature(
        '学业加载',
        ok: false,
        ms: sw.elapsedMilliseconds,
        detail: '${term.shortLabel} ${AppLog.brief(e)}',
      );
      if (state.value == null) {
        state = AsyncValue.error(e, StackTrace.current);
      }
    }
  }

  /// 手动刷新（下拉 / 重试按钮）：强制走在线
  Future<void> refresh() async {
    if (ref.read(settingsProvider).demoMode) {
      state = AsyncValue.data(DemoData.academic());
      return;
    }
    final term = ref.read(termProvider('academic'));
    final xh = ref.read(sessionProvider).student.xh;
    await _load(term, xh, force: true);
  }

  /// 把「本学期在读但不在修读计划里」的选课补进修读分类。
  ///
  /// 学业计划接口对选修课只返回「已修完且有成绩」的记录；通识选修、体育、
  /// 英语等仍在读的课程不会出现，导致修读页看不到、在读学分偏少。
  /// 因此用本学期选课记录（选课名单）补充，字段缺失时用本学期课表兜底。
  Future<AcademicData> _withCurrentElectives(
    AcademicData d,
    Term term,
  ) async {
    // 只有当前学期才有「在读」概念；历史学期的选课记录不含新信息，跳过。
    if (term != TermUtils.currentTerm()) return d;

    // 先收集本学期在修课程（选课名单优先，课表兜底），
    // 既用于把计划里「未修」的课校正为「在读」，也用于补充计划外选修。
    final selByName = <String, SelectedCourse>{};
    try {
      final selected = await CourseSelectionApi(
        ref.read(jwClientProvider),
      ).fetch(term);
      for (final s in selected) {
        final n = s.kcmc.trim();
        if (n.isNotEmpty) selByName.putIfAbsent(n, () => s);
      }
    } catch (e) {
      AppLog.w('学业', '选课记录补充失败：${AppLog.brief(e)}');
    }

    final ttByName = <String, CourseEntry>{};
    final tt = ref.read(currentTimetableProvider).valueOrNull;
    if (tt != null) {
      for (final c in [...tt.courses, ...tt.sjk]) {
        final n = c.kcmc.trim();
        if (n.isNotEmpty) ttByName.putIfAbsent(n, () => c);
      }
    }

    final currentNames = <String>{...selByName.keys, ...ttByName.keys};
    if (currentNames.isEmpty) return d;

    // 计划里已有但被标成「未修」的课：本学期实际在选就校正为「在读」，
    // 否则体育/英语这类计划内课程仍会显示在「未修」，修读页看不到。
    var corrected = 0;
    final existing = <String>{};
    final categories = <AcademicCategory>[];
    for (final cat in d.categories) {
      final courses = <AcademicCourse>[];
      for (final c in cat.courses) {
        final name = c.kcmc.trim();
        existing.add(name);
        final s = selByName[name];
        final t = ttByName[name];
        if (c.status == CourseStatus.planned && currentNames.contains(name)) {
          corrected++;
          courses.add(
            AcademicCourse(
              kcmc: c.kcmc,
              cj: c.cj,
              jd: c.jd,
              xf: c.xf > 0 ? c.xf : (s?.xf ?? t?.xf ?? 0),
              kclbmc: c.kclbmc.trim().isNotEmpty
                  ? c.kclbmc
                  : (s?.kclbmc ?? t?.kclbmc ?? ''),
              kcgsmc: c.kcgsmc.trim().isNotEmpty
                  ? c.kcgsmc
                  : (s?.belong ?? ''),
              kcXzmc: c.kcXzmc.trim().isNotEmpty
                  ? c.kcXzmc
                  : (s?.kcxzmc ?? ''),
              xnmc: c.xnmc,
              xqmmc: c.xqmmc,
              xdz: '1',
              status: CourseStatus.inProgress,
            ),
          );
        } else {
          courses.add(c);
        }
      }
      categories.add(AcademicCategory(name: cat.name, courses: courses));
    }

    // 计划里完全没有的选修/体育/英语，补进对应课程类别（缺失则归「其他」）。
    final grouped = <String, List<AcademicCourse>>{
      for (final cat in categories) cat.name: cat.courses,
    };
    var added = 0;
    void add(String name, double xf, String kclbmc, String belong, String kcxz) {
      final n = name.trim();
      if (n.isEmpty || existing.contains(n)) return;
      existing.add(n); // 同一门课可能同时在选课名单与课表里
      added++;
      final key = kclbmc.trim().isEmpty ? '其他' : kclbmc.trim();
      (grouped[key] ??= []).add(
        AcademicCourse(
          kcmc: n,
          xf: xf,
          kclbmc: kclbmc.trim(),
          kcgsmc: belong.trim(),
          kcXzmc: kcxz.trim(),
          xdz: '1',
          status: CourseStatus.inProgress,
        ),
      );
    }

    for (final e in selByName.entries) {
      add(e.key, e.value.xf, e.value.kclbmc, e.value.belong, e.value.kcxzmc);
    }
    for (final e in ttByName.entries) {
      add(e.key, e.value.xf, e.value.kclbmc, '', '');
    }

    if (corrected == 0 && added == 0) return d;

    final merged = grouped.entries
        .map((e) => AcademicCategory(name: e.key, courses: e.value))
        .toList()
      ..sort((a, b) => a.name.compareTo(b.name));

    final base = d.overview;
    final overview = AcademicOverview(
      gpa: base.gpa,
      planCourses: base.planCourses,
      passed: base.passed,
      failed: base.failed,
      // 被校正的课原本算在「未修」，同步扣掉，避免统计重复。
      notStarted: base.notStarted > corrected
          ? base.notStarted - corrected
          : 0,
      inProgress: base.inProgress + corrected + added,
      categories: base.categories,
    );
    AppLog.d('学业', '本学期在读补充：校正 $corrected 门、补录 $added 门');
    return (categories: merged, overview: overview);
  }
}

String _str(Object? v) => v?.toString() ?? '';

String _academicEncode(
  ({List<AcademicCategory> categories, AcademicOverview overview}) d,
) {
  return jsonEncode({
    'categories': [
      for (final c in d.categories)
        {
          'name': c.name,
          'courses': [
            for (final o in c.courses)
              {
                'kcmc': o.kcmc,
                'cj': o.cj,
                'jd': o.jd,
                'xf': o.xf,
                'kclbmc': o.kclbmc,
                'kcgsmc': o.kcgsmc,
                'kcXzmc': o.kcXzmc,
                'xnmc': o.xnmc,
                'xqmmc': o.xqmmc,
                'status': o.status.name,
              },
          ],
        },
    ],
    'overview': {
      'gpa': d.overview.gpa,
      'planCourses': d.overview.planCourses,
      'passed': d.overview.passed,
      'failed': d.overview.failed,
      'notStarted': d.overview.notStarted,
      'inProgress': d.overview.inProgress,
      'stats': [
        for (final s in d.overview.categories)
          {
            'name': s.name,
            'requireCredit': s.requireCredit,
            'earnedCredit': s.earnedCredit,
            'totalCourse': s.totalCourse,
            'passedCourse': s.passedCourse,
          },
      ],
    },
  });
}

({List<AcademicCategory> categories, AcademicOverview overview})
_academicDecode(Map<String, dynamic> json) {
  final cats = (json['categories'] as List? ?? [])
      .map(
        (c) => AcademicCategory(
          name: _str(c['name']),
          courses: ((c['courses'] as List?) ?? [])
              .map(
                (o) => AcademicCourse(
                  kcmc: _str(o['kcmc']),
                  cj: _str(o['cj']),
                  jd: _str(o['jd']),
                  xf: (o['xf'] as num?)?.toDouble() ?? 0,
                  kclbmc: _str(o['kclbmc']),
                  kcgsmc: _str(o['kcgsmc']),
                  kcXzmc: _str(o['kcXzmc']),
                  xnmc: _str(o['xnmc']),
                  xqmmc: _str(o['xqmmc']),
                  status: CourseStatus.values.firstWhere(
                    (v) => v.name == o['status'],
                    orElse: () => CourseStatus.planned,
                  ),
                ),
              )
              .toList(),
        ),
      )
      .toList();
  final ov = json['overview'] as Map<String, dynamic>? ?? {};
  final stats = (ov['stats'] as List? ?? [])
      .map(
        (s) => AcademicCategoryStat(
          name: _str(s['name']),
          requireCredit: (s['requireCredit'] as num?)?.toDouble() ?? 0,
          earnedCredit: (s['earnedCredit'] as num?)?.toDouble() ?? 0,
          totalCourse: (s['totalCourse'] as num?)?.toInt() ?? 0,
          passedCourse: (s['passedCourse'] as num?)?.toInt() ?? 0,
        ),
      )
      .toList();
  final overview = AcademicOverview(
    gpa: (ov['gpa'] as num?)?.toDouble(),
    planCourses: (ov['planCourses'] as num?)?.toInt() ?? 0,
    passed: (ov['passed'] as num?)?.toInt() ?? 0,
    failed: (ov['failed'] as num?)?.toInt() ?? 0,
    notStarted: (ov['notStarted'] as num?)?.toInt() ?? 0,
    inProgress: (ov['inProgress'] as num?)?.toInt() ?? 0,
    categories: stats,
  );
  return (categories: cats, overview: overview);
}

/// 排名页元信息（学年学期选项 + 成绩性质/统计范围筛选条件）
/// 筛选选项本地缓存：进页面先出表单，查询结果仍必须在线拉取。
final rankMetaProvider = FutureProvider<RankPageMeta>((ref) async {
  if (ref.watch(settingsProvider.select((s) => s.demoMode))) {
    return DemoData.rankMeta();
  }
  const key = 'cache_rank_meta_v1';
  final cached = await LocalCache.read(key);
  if (cached != null) {
    try {
      final m = jsonDecode(cached) as Map<String, dynamic>;
      List<RankOption> opts(Object? raw) => [
        for (final e in (raw as List? ?? const []))
          RankOption(
            value: '${(e as Map)['value'] ?? ''}',
            label: '${e['label'] ?? ''}',
          ),
      ];
      return RankPageMeta(
        xnqOptions: opts(m['xnq']),
        cjxzmOptions: opts(m['cjxzm']),
        tjfwOptions: opts(m['tjfw']),
        defCjxzm: '${m['defCjxzm'] ?? ''}',
        defTjfw: '${m['defTjfw'] ?? ''}',
      );
    } catch (_) {
      // 缓存损坏则走在线
    }
  }
  final meta = await ref.read(rankApiProvider).fetchPageMeta();
  await LocalCache.write(
    key,
    jsonEncode({
      'xnq': [
        for (final o in meta.xnqOptions) {'value': o.value, 'label': o.label},
      ],
      'cjxzm': [
        for (final o in meta.cjxzmOptions) {'value': o.value, 'label': o.label},
      ],
      'tjfw': [
        for (final o in meta.tjfwOptions) {'value': o.value, 'label': o.label},
      ],
      'defCjxzm': meta.defCjxzm,
      'defTjfw': meta.defTjfw,
    }),
  );
  return meta;
});

/// 排名查询（family：(起始学期, 终止学期, 成绩性质, 统计范围)）
final rankResultProvider = FutureProvider.autoDispose
    .family<RankResult, (String, String, String, String)>((ref, q) {
      if (ref.watch(settingsProvider.select((s) => s.demoMode))) {
        return DemoData.rank();
      }
      return () async {
        final sw = Stopwatch()..start();
        try {
          final r = await ref
              .watch(rankApiProvider)
              .query(qsXnxq: q.$1, zzXnxq: q.$2, cjxzm: q.$3, tjfw: q.$4);
          AppLog.feature(
            '绩点排名',
            ok: true,
            ms: sw.elapsedMilliseconds,
            detail: '${r.items.length} 条 · ${q.$1}~${q.$2}',
          );
          return r;
        } catch (e) {
          AppLog.feature(
            '绩点排名',
            ok: false,
            ms: sw.elapsedMilliseconds,
            detail: AppLog.brief(e),
          );
          rethrow;
        }
      }();
    });

/// 云端风控：当前登录学号在全部受控功能上的授权（调试/统计/更新）。
/// 返回 `Map<feature, allowed>`；开发者本人恒放行。
final featureGatesProvider = FutureProvider.autoDispose<Map<String, bool>>((
  ref,
) {
  final xh = ref.watch(sessionProvider).student.xh;
  return UsageTracker.fetchGates(xh);
});

/// APP 整体准入：仅在公网通道下校验名单，校园网直连不拦截。
/// 未登录/游客不在此拦截；开发者恒放行；离线回退上次成功结果。
final appAccessProvider = FutureProvider.autoDispose<bool>((ref) async {
  final session = ref.watch(sessionProvider);
  if (session.status != SessionStatus.loggedIn) return true;
  // 官方通道（学校 WebVPN）在校外同样可用，不依赖自建隧道，
  // 因此不走「公网通道白名单」这套只管自建隧道产物的校验。
  final client = ref.watch(jwClientProvider);
  await client.ready;
  if (client.wfwMode) {
    AppLog.d('准入', '官方通道已启用，跳过隧道公网名单校验');
    return true;
  }
  // 校园网直连（未启用公网通道）不做名单校验
  final tunnel = ref.watch(campusTunnelProvider);
  if (!tunnel.isPublicNetwork) {
    AppLog.d('准入', '校园网直连，跳过公网准入校验');
    return true;
  }
  // 名单未通过时现场复核一次校内直连：探测失败被误判成校外时不至于挡住校园网用户
  Future<bool> deny() async {
    if (await tunnel.probeCampusNow()) {
      AppLog.w('准入', '名单未通过，但校内直连可达，按校园网放行');
      return true;
    }
    return false;
  }

  final xh = session.student.xh.trim().isEmpty
      ? session.savedUsername.trim()
      : session.student.xh.trim();
  if (xh.isEmpty) return false; // 已登录却拿不到学号：默认拒绝

  // 秒开：命中上次结果立即放行，同时在后台复核并刷新缓存。
  // 冷启动不再等网络，避免公网入口下卡 5s；权限变化在下次启动生效。
  final cached = await UsageTracker.cachedAppAllowed(xh);
  if (cached != null) {
    AppLog.d('准入', '使用缓存结果 ${cached ? '通过' : '拒绝'}');
    unawaited(UsageTracker.fetchGates(xh).catchError((_) => <String, bool>{}));
    return cached ? true : await deny();
  }

  // 首次使用（无缓存）必须在线校验，超时按拒绝处理
  final sw = Stopwatch()..start();
  try {
    final gates = await UsageTracker.fetchGates(xh)
        .timeout(const Duration(seconds: 6));
    AppLog.d('准入', '在线校验 ${sw.elapsedMilliseconds}ms');
    if (gates[UsageTracker.gateApp] == true) return true;
    return await deny();
  } catch (_) {
    AppLog.w('准入', '在线校验失败 ${sw.elapsedMilliseconds}ms');
    return await deny();
  }
});

/// TA 课表本地快照：课表首页直接读取缓存，不主动发起网络同步。
/// 配对 / 手动同步 / 解绑后由 [CoupleApi.changes] 驱动刷新。
final partnerSnapshotProvider = StreamProvider<CouplePartner>((ref) async* {
  yield await CoupleApi.partnerSnapshot();
  await for (final _ in CoupleApi.changes) {
    yield await CoupleApi.partnerSnapshot();
  }
});

/// 桌面小组件数据同步：课表与考试任一就绪即写入快照（缺的一边沿用上次快照）。
/// 由首页常驻监听，登录后即使不打开课表/考试页也能更新小组件。
///
/// 考试接口冷启动偶发失败时，这里补拉两次：否则小组件会一直停在
/// 「没有考试」的旧快照上，直到用户手动打开考试页。
int _widgetExamRetryLeft = 2;

final homeWidgetSyncProvider = Provider<void>((ref) {
  final timetable = ref.watch(timetableProvider).valueOrNull;
  final examsState = ref.watch(examsProvider);
  final exams = examsState.valueOrNull;
  if (exams != null) {
    _widgetExamRetryLeft = 2;
  } else if (examsState.hasError && _widgetExamRetryLeft > 0) {
    _widgetExamRetryLeft--;
    Future<void>.delayed(const Duration(seconds: 3), () async {
      try {
        await ref.read(examsProvider.notifier).refresh();
      } catch (_) {
        // 仍失败就保持旧快照，下次进入首页再试
      }
    });
  }
  if (timetable == null && exams == null) return;
  unawaited(HomeWidgetSync.update(timetable: timetable, exams: exams));
});
