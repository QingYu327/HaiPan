import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../design_system/design_system.dart';
import '../../models/couple_models.dart';
import '../../models/models.dart';
import '../../providers/data_providers.dart';
import '../../providers/session_provider.dart';
import '../../providers/settings_provider.dart';
import '../../providers/theme_color_provider.dart';
import '../../theme/ink_tokens.dart';
import '../../util/app_log.dart';
import '../../util/custom_course_store.dart';
import '../../util/lesson_notifier.dart';
import '../../util/local_cache.dart';
import '../../util/notify_target.dart';
import '../../util/section_times.dart';
import '../../util/term_utils.dart';
import '../widgets/app_icons.dart';
import '../widgets/common.dart';
import '../widgets/ink_notice.dart';
import '../widgets/ink_page.dart';
import '../widgets/ink_stagger.dart';
import 'custom_course_editor.dart';

const _dayNames = ['', '一', '二', '三', '四', '五', '六', '日'];

/// TA 课程与爱心标记的强调色（爱心 / TA 切换按钮）
const _taPink = Color(0xFFA96F74);

/// TA 课程卡片的藕粉填充：低饱和，与莫兰迪课表色统一
(Color, Color) _partnerTint(BuildContext context) => context.isDark
    ? (const Color(0xFF3A2F2C), const Color(0xFFD4B7B2))
    : (const Color(0xFFECDDD9), const Color(0xFF6B4E4A));

/// 首页课表视图：只看我 / 只看 TA / 合看
enum _TtView { mine, ta, both }

const _ttViewLabels = ['我', 'TA', '合看'];

/// 节次时间来自用户设置（默认按教务处课表原文逐节设置）。
String? _sectionStartTime(int section) {
  final t = SectionTimes.of(section);
  return (t != null && t.isSet) ? t.startLabel : null;
}

String? _sectionEndTime(int section) {
  final t = SectionTimes.of(section);
  return (t != null && t.isSet) ? t.endLabel : null;
}

/// 课程起止时间文本，如 "08:10-09:45"（按所在大节区间）
String _courseTime(CourseEntry c) {
  final s = _sectionStartTime(c.startSection);
  final e = _sectionEndTime(c.endSection);
  if (s == null && e == null) return '';
  if (s == null) return e!;
  if (e == null) return s;
  return '$s-$e';
}

class TimetablePage extends ConsumerStatefulWidget {
  const TimetablePage({super.key});

  @override
  ConsumerState<TimetablePage> createState() => _TimetablePageState();
}

class _TimetablePageState extends ConsumerState<TimetablePage> {
  int _week = 1;
  int? _estimatedWeek;
  bool _weekInited = false;
  double _dragDx = 0; // 横向滑动累计位移，用于切周
  DateTime? _appliedSemStart; // 已应用的开学日，用于在设置变更后重算周数/日期
  Term? _appliedTerm; // 已应用的学期，切换学期时复位周数
  bool _isCurrentTerm = true;
  int? _handledNotifyId; // 已消费的通知目标，避免重复弹详情
  DateTime? _lastViewSwitch; // 三态切换节流，避免快速点击产生残影
  /// 空白格「+」的位置：点一次空白格出现，再点加号进入添加
  ({int day, int section})? _plusAt;

  @override
  Widget build(BuildContext context) {
    // 监听开学日等设置，变更后重新计算当前周与星期栏日期
    ref.watch(settingsProvider);
    final notify = ref.watch(notifyTargetProvider);
    final ttTerm = ref.watch(termProvider('timetable'));
    final examTerm = ref.watch(termProvider('study'));
    _isCurrentTerm = ttTerm == TermUtils.currentTerm();
    // 考试数据就绪后即排考试提醒，不必先打开考试 tab；
    // 必须限定当前学期，否则考试页自动回退到上学期会清空/打乱本学期提醒
    final examList = ref.watch(examsProvider).valueOrNull;
    if (_isCurrentTerm &&
        examTerm == TermUtils.currentTerm() &&
        examList != null) {
      LessonNotifier.scheduleExams(examList);
    }
    final timetable = ref.watch(timetableProvider);
    return Scaffold(
      backgroundColor: Colors.transparent,
      extendBody: true,
      body: SafeArea(
        top: false,
        bottom: false,
        child: timetable.when(
          loading: () => const _TimetableSkeleton(),
          error: (e, _) => ref.read(sessionProvider).browsing
              ? const GuestEmptyView()
              : RetryLoadView(
                  onRetry: () => ref.read(timetableProvider.notifier).refresh(),
                ),
          data: (t) {
            // 首次、开学日变化或切换学期时重算「估算当前周」并复位显示周。
            // 只比对开学日会漏掉学期切换：切回当前学期时周数停在旧学期的值。
            final semStart = ref.read(settingsProvider).semesterStart;
            final termChanged = ttTerm != _appliedTerm;
            if (!_weekInited || semStart != _appliedSemStart || termChanged) {
              _weekInited = true;
              _appliedSemStart = semStart;
              _appliedTerm = ttTerm;
              final est = TermUtils.estimatedCurrentWeek(ttTerm);
              _estimatedWeek = est;
              if (est != null) {
                _week = est;
              } else if (termChanged && !_isCurrentTerm) {
                // 历史学期没有「本周」，统一从第 1 周看起。
                _week = 1;
              }
            }
            // 依据当天课程排定时课提醒（内部按天/周去重）；
            // 浏览历史学期时不排，否则会把旧课程按"本学期第 N 周"排出错误提醒
            if (_isCurrentTerm) LessonNotifier.scheduleLessons(t);
            _maybeOpenNotify(t, notify);
            return _buildBody(t);
          },
        ),
      ),
    );
  }

  Widget _buildBody(Timetable t) {
    final settings = ref.watch(settingsProvider);
    final partner = ref.watch(partnerSnapshotProvider).valueOrNull;
    final partnerOn =
        _isCurrentTerm && partner != null && partner.courses.isNotEmpty;
    final view = partnerOn
        ? _TtView.values[settings.partnerViewMode.clamp(0, 2)]
        : _TtView.mine;
    // 三态切换同样让课程卡按单人课表的弹性节奏逐块落定。
    const animateCards = true;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragStart: (_) => _dragDx = 0,
      onHorizontalDragUpdate: (d) => _dragDx += d.delta.dx,
      onHorizontalDragEnd: (_) {
        if (_dragDx.abs() < 48) return;
        // 向右滑 → 上一周；向左滑 → 下一周
        _setWeek(_dragDx > 0 ? _week - 1 : _week + 1);
      },
      child: Column(
        children: [
          Padding(
            // 透字：内容从状态栏下方开始，但初始位置仍避开状态栏。
            padding: EdgeInsets.fromLTRB(
              InkSpacing.l,
              MediaQuery.paddingOf(context).top + InkSpacing.s,
              InkSpacing.l,
              InkSpacing.xs,
            ),
            // 情侣切换必须严格居中；学期下拉靠右，两者分层摆放，
            // 不再用 Row 分配空间，避免任何一侧挤压或覆盖。
            child: SizedBox(
              height: 36,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  // 左上角原先留白，现在放日期与时间：一眼知道今天几号、
                  // 当前是星期几，也让顶部两端不再一头重一头轻。
                  Align(
                    alignment: Alignment.centerLeft,
                    child: const _ClockBadge(),
                  ),
                  if (partnerOn)
                    Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 164),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: _buildViewBar(view),
                        ),
                      ),
                    ),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TermPickerButton(scope: 'timetable'),
                  ),
                ],
              ),
            ),
          ),
          _buildWeekBar(),
          Expanded(
            // 空课表与正常网格之间不做整页交叉淡入；网格内部的切换动画
            // 在 _buildTimetable 里只作用于课程区（见下方 AnimatedSwitcher）。
            child: t.courses.isEmpty && t.sjk.isEmpty && !partnerOn
                ? InkRefresh(
                    fill: true,
                    onRefresh: () =>
                        ref.read(timetableProvider.notifier).refresh(),
                    child: const EmptyView('该学期暂无课程'),
                  )
                : _buildTimetable(t, animateCards: animateCards),
          ),
        ],
      ),
    );
  }

  /// 首页三态切换：我 / TA / 合看（仅已配对时出现）
  Widget _buildViewBar(_TtView view) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: context.ink.groupedBackground,
        borderRadius: BorderRadius.circular(InkRadius.pill),
        border: Border.all(
          color: context.ink.hairline,
          width: InkStroke.hairline,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < _TtView.values.length; i++)
            GestureDetector(
              onTap: () {
                // 节流：动画/重建期间忽略连点，防止旧网格残影
                final now = DateTime.now();
                final last = _lastViewSwitch;
                if (last != null &&
                    now.difference(last) < const Duration(milliseconds: 220)) {
                  return;
                }
                _lastViewSwitch = now;
                ref.read(settingsProvider.notifier).setPartnerViewMode(i);
              },
              child: AnimatedContainer(
                duration: InkMotion.fast,
                curve: InkMotion.standard,
                padding: const EdgeInsets.symmetric(
                  horizontal: 13,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: view.index == i
                      ? (i == _TtView.ta.index ? _taPink : cs.primaryContainer)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(InkRadius.pill),
                ),
                child: Text(
                  _ttViewLabels[i],
                  style: InkTextStyles.caption.copyWith(
                    fontWeight: FontWeight.w600,
                    color: view.index == i
                        ? (i == _TtView.ta.index
                              ? Colors.white
                              : cs.onPrimaryContainer)
                        : cs.onSurfaceVariant,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  void _setWeek(int w) {
    if (w == _week || w < 1 || w > 25) return;
    setState(() => _week = w);
  }

  /// 通知点击直达：定位到提醒对应的课程并弹出详情
  void _maybeOpenNotify(Timetable t, NotifyTarget? target) {
    if (target == null || !target.isLesson) return;
    if (target.id == _handledNotifyId) return;
    _handledNotifyId = target.id;
    CourseEntry? found;
    for (final c in t.courses) {
      if (target.name.isNotEmpty && c.kcmc != target.name) continue;
      if (target.weekday > 0 && c.weekday != target.weekday) continue;
      if (target.startSection > 0 && c.startSection != target.startSection) {
        continue;
      }
      found = c;
      break;
    }
    AppLog.d(
      '提醒诊断',
      '课表定位${found == null ? '未找到' : '成功：${found.kcmc}'}'
          '（${target.logText}）',
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (target.week > 0 && _isCurrentTerm && target.week != _week) {
        setState(() => _week = target.week);
      }
      ref.read(notifyTargetProvider.notifier).state = null;
      if (found != null) showCourseDetail(context, found);
    });
  }

  Widget _buildWeekBar() {
    final cs = Theme.of(context).colorScheme;
    final isCurrent = _week == _estimatedWeek;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        InkSpacing.m,
        InkSpacing.xs,
        InkSpacing.m,
        InkSpacing.s,
      ),
      child: Row(
        children: [
          _iconButton(
            AppIcons.chevronLeft,
            _week > 1,
            () => _setWeek(_week - 1),
          ),
          Expanded(
            child: Center(
              child: GestureDetector(
                onTap: _pickWeek,
                child: AnimatedContainer(
                  duration: InkMotion.fast,
                  curve: InkMotion.standard,
                  padding: const EdgeInsets.symmetric(
                    horizontal: InkSpacing.m + 2,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: isCurrent
                        ? cs.primaryContainer
                        : context.ink.groupedBackground,
                    borderRadius: BorderRadius.circular(InkRadius.pill),
                    // 与学期切换胶囊一致：只换底色，不描边，颜色自然过渡。
                  ),
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 140),
                    switchInCurve: InkMotion.standard,
                    switchOutCurve: Curves.easeInCubic,
                    layoutBuilder: (current, previous) =>
                        current ?? const SizedBox.shrink(),
                    transitionBuilder: (child, anim) =>
                        FadeTransition(opacity: anim, child: child),
                    child: Text(
                      isCurrent ? '第 $_week 周（本周）' : '第 $_week 周',
                      key: ValueKey('wk-$_week-$isCurrent'),
                      style: InkTextStyles.caption.copyWith(
                        fontWeight: FontWeight.w600,
                        color: isCurrent ? cs.onPrimaryContainer : cs.onSurface,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          _iconButton(
            AppIcons.chevronRight,
            _week < 25,
            () => _setWeek(_week + 1),
          ),
        ],
      ),
    );
  }

  /// TA 快照超过 7 天视为过期，展示时整体降低不透明度
  bool _partnerStale(int updatedAt) {
    if (updatedAt <= 0) return true;
    final at = DateTime.fromMillisecondsSinceEpoch(updatedAt);
    return DateTime.now().difference(at) > const Duration(days: 7);
  }

  Widget _iconButton(IconData icon, bool enabled, VoidCallback onTap) {
    return IconButton(
      onPressed: enabled ? onTap : null,
      icon: Icon(icon),
      visualDensity: VisualDensity.compact,
    );
  }

  void _pickWeek() {
    final ttTerm = ref.read(termProvider('timetable'));
    final studyTerm = ref.read(termProvider('study'));
    final exams = studyTerm == ttTerm
        ? ref.read(examsProvider).valueOrNull
        : null;
    // 开学日尚未从校历同步时，按 9 月 1 日 / 3 月 1 日兜底，保证考试周仍可标记
    final start =
        TermUtils.startOf(ttTerm) ??
        (ttTerm.xqm == TermCode.first
            ? DateTime(int.tryParse(ttTerm.xnm) ?? DateTime.now().year, 9, 1)
            : DateTime(
                (int.tryParse(ttTerm.xnm) ?? DateTime.now().year) + 1,
                3,
                1,
              ));
    final examWeeks = <int>{};
    if (exams != null) {
      for (final e in exams) {
        final dt = e.startAt;
        if (dt == null) continue;
        final w = dt.difference(start).inDays ~/ 7 + 1;
        if (w >= 1 && w <= 25) examWeeks.add(w);
      }
    }
    final est = _estimatedWeek;
    showFitSheet<void>(
      context: context,
      title: '选择周次',
      builder: (sheetContext) => Padding(
        padding: const EdgeInsets.fromLTRB(
          InkSpacing.xl,
          0,
          InkSpacing.xl,
          InkSpacing.l,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    est == null ? '共 25 周' : '本周为第 $est 周',
                    style: context.tsBodyStrong,
                  ),
                ),
                if (est != null && _week != est)
                  TextButton(
                    onPressed: () {
                      setState(() => _week = est);
                      Navigator.pop(sheetContext);
                    },
                    child: const Text('回到本周'),
                  ),
              ],
            ),
            const SizedBox(height: InkSpacing.s),
            GridView.count(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              crossAxisCount: 5,
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
              childAspectRatio: 1.25,
              children: [
                for (var w = 1; w <= 25; w++)
                  _weekCell(
                    w,
                    selected: w == _week,
                    hasExam: examWeeks.contains(w),
                  ),
              ],
            ),
            if (examWeeks.isNotEmpty) ...[
              const SizedBox(height: InkSpacing.m),
              Row(
                children: [
                  Container(
                    width: 5,
                    height: 5,
                    decoration: BoxDecoration(
                      color: context.ink.warning,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    '考试周',
                    style: context.tsCaption.copyWith(
                      color: context.scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// 空白格「+」进入自定义课程全屏编辑页（与教务课表合并，今日/小组件同步）
  Future<void> _addCustom({required int day, required int section}) async {
    final result = await showCustomCourseEditor(
      context,
      weekday: day,
      startSection: section,
      endSection: section,
      week: _week,
    );
    if (!mounted) return;
    setState(() => _plusAt = null);
    final entry = result?.entry;
    if (result == null || result.deleted || entry == null) return;
    await ref.read(customCoursesProvider.notifier).add(entry);
    if (mounted) showInkToast(context, '已添加「${entry.kcmc}」');
  }

  /// 我的课程卡点击：自定义课程先弹信息半窗（再编辑/删除），教务课程看详情
  Future<void> _openCourse(CourseEntry c) async {
    final custom =
        ref.read(customCoursesProvider).valueOrNull ?? const <CourseEntry>[];
    final hit = custom.where((x) => isSameCustom(x, c)).toList();
    if (hit.isEmpty) {
      showCourseDetail(context, c);
      return;
    }
    final old = hit.first;
    final result = await showCustomCourseInfo(context, old);
    if (!mounted || result == null) return;
    final notifier = ref.read(customCoursesProvider.notifier);
    if (result.deleted) {
      await notifier.remove(old);
      if (mounted) showInkToast(context, '已删除「${old.kcmc}」');
      return;
    }
    final next = result.entry;
    if (next != null) {
      await notifier.replace(old, next);
      if (mounted) showInkToast(context, '已保存');
    }
  }
  Widget _weekCell(int w, {required bool selected, required bool hasExam}) {
    final cs = context.scheme;
    final isNow = w == _estimatedWeek;
    final fg = selected
        ? cs.onPrimary
        : isNow
        ? cs.primary
        : cs.onSurface;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        setState(() => _week = w);
        Navigator.pop(context);
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        decoration: BoxDecoration(
          color: selected
              ? cs.primary
              : isNow
              ? Color.alphaBlend(
                  cs.primary.withValues(alpha: 0.10),
                  context.ink.cardFill,
                )
              : context.ink.groupedBackground.withValues(
                  alpha: context.isDark ? 0.55 : 0.7,
                ),
          borderRadius: BorderRadius.circular(12),
          border: selected
              ? null
              : Border.all(
                  color: isNow
                      ? cs.primary.withValues(alpha: 0.45)
                      : context.ink.hairline.withValues(alpha: 0.6),
                  width: InkStroke.hairline,
                ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              '$w',
              style: context.tsBody.copyWith(
                color: fg,
                fontWeight: selected || isNow
                    ? FontWeight.w600
                    : FontWeight.w500,
              ),
            ),
            const SizedBox(height: 3),
            Container(
              width: 4,
              height: 4,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: hasExam
                    ? (selected
                          ? cs.onPrimary.withValues(alpha: 0.85)
                          : context.ink.warning)
                    : Colors.transparent,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 课表主体：星期表头吸顶，只让课程网格上下滚动。
  Widget _buildTimetable(Timetable t, {required bool animateCards}) {
    final term = ref.read(termProvider('timetable'));
    final termIsCurrent = term == TermUtils.currentTerm();

    // 本周有课的课程（按课程名分配固定颜色）
    // 无论当前学期还是历史学期，都按所选周次过滤，避免旧学期把所有课程堆到同一周。
    final courses = t.courses
        .where((c) => c.isScheduled)
        .where((c) => c.weeks.isEmpty || c.weeks.contains(_week))
        .toList();

    // 每个星期几对应的日期（仅当前学期按估算开学日计算，历史学期不显示）
    final weekStart = TermUtils.weekStartDate(term, _week);
    final now = DateTime.now();
    // 用"日历日"（仅年月日）计算今天相对本周一差几天，避免时间分量导致 ±1 偏差。
    final wsDay = weekStart == null
        ? null
        : DateTime(weekStart.year, weekStart.month, weekStart.day);
    final nowDay = DateTime(now.year, now.month, now.day);
    final todayCol = wsDay == null ? -1 : nowDay.difference(wsDay).inDays;
    final hasToday = termIsCurrent && todayCol >= 0 && todayCol < 7;

    final palette = InkCourseTints.of(context);
    final colorMap = <String, int>{};
    for (final c in courses) {
      // 按课程名哈希固定取色：不同周次、不同排序下同一门课颜色不变。
      colorMap.putIfAbsent(
        c.kcmc,
        () => _stableTintIndex(c.kcmc, palette.length),
      );
    }
    // 自定义课程允许手动指定颜色：覆盖按名字哈希得到的默认色
    for (final c in courses) {
      if (c.colorIndex >= 0 && c.colorIndex < palette.length) {
        colorMap[c.kcmc] = c.colorIndex;
      }
    }

    // TA 课表：仅当前学期读取本地快照；视图由首页三态切换控制
    final settings = ref.watch(settingsProvider);
    final partner = ref.watch(partnerSnapshotProvider).valueOrNull;
    final partnerOn =
        termIsCurrent && partner != null && partner.courses.isNotEmpty;
    final view = partnerOn
        ? _TtView.values[settings.partnerViewMode.clamp(0, 2)]
        : _TtView.mine;
    final partnerCourses = partnerOn
        ? partner.courses.where((c) => c.activeInWeek(_week)).toList()
        : const <CoupleCourse>[];
    final partnerStale = partnerOn && _partnerStale(partner.updatedAt);
    final partnerSig = partner == null
        ? 0
        : Object.hash(partner.updatedAt, partner.courses.length);
    // 只有课程网格进 key、进切换动画：星期表头、顶部时钟与周条都不参与重绘。
    final gridKey = ValueKey('tt-$_week-${view.name}-$partnerSig');

    return Column(
      children: [
        // 星期表头固定在滚动区外，上下滑动课表时保持不动。
        _buildDayHeader(
          weekStart: weekStart,
          todayCol: todayCol,
          hasToday: hasToday,
        ),
        Expanded(
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 200),
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeInCubic,
            layoutBuilder: (current, previous) =>
                Stack(fit: StackFit.expand, children: [...previous, ?current]),
            // 只做短淡入淡出：横向弹性交给每张课程卡自己的 InkStaggerIn，
            // 避免整层滑动 + 卡片回弹两套动画互相打架。
            transitionBuilder: (child, anim) =>
                FadeTransition(opacity: anim, child: child),
            child: KeyedSubtree(
              key: gridKey,
              child: InkRefresh(
                onRefresh: () => ref.read(timetableProvider.notifier).refresh(),
                successMessage: '课表已刷新',
                child: SingleChildScrollView(
                  primary: false,
                  physics: const AlwaysScrollableScrollPhysics(),
                  child: Column(
                    children: [
                      _buildGrid(
                        t,
                        courses: courses,
                        colorMap: colorMap,
                        palette: palette,
                        todayCol: todayCol,
                        hasToday: hasToday,
                        partnerCourses: partnerCourses,
                        partnerStale: partnerStale,
                        view: view,
                        animateCards: animateCards,
                      ),
                      if (t.sjk.isNotEmpty) ...[
                        InkSectionHeader(
                          title: '实践课程',
                          padding: const EdgeInsets.fromLTRB(
                            InkSpacing.l,
                            InkSpacing.l,
                            InkSpacing.l,
                            InkSpacing.s,
                          ),
                        ),
                        ...t.sjk.map(_buildSjkCard),
                      ],
                      SizedBox(height: inkPagePadding(context).bottom),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildDayHeader({
    required DateTime? weekStart,
    required int todayCol,
    required bool hasToday,
  }) {
    const leftW = 48.0;
    final dayW = (MediaQuery.sizeOf(context).width - leftW) / 7;
    final cs = Theme.of(context).colorScheme;
    return Row(
      children: [
        const SizedBox(width: leftW),
        for (var d = 1; d <= 7; d++)
          SizedBox(
            width: dayW,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CircleAvatar(
                    radius: 14,
                    backgroundColor: hasToday && (d - 1) == todayCol
                        ? cs.primary.withValues(
                            alpha: context.isDark ? 0.26 : 0.12,
                          )
                        : Colors.transparent,
                    child: Text(
                      _dayNames[d],
                      style: InkTextStyles.caption.copyWith(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: hasToday && (d - 1) == todayCol
                            ? cs.primary
                            : cs.onSurface,
                      ),
                    ),
                  ),
                  if (weekStart != null) ...[
                    const SizedBox(height: 2),
                    _DayDateChip(
                      date: weekStart.add(Duration(days: d - 1)),
                      emphasized: hasToday && (d - 1) == todayCol,
                    ),
                  ],
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildGrid(
    Timetable t, {
    required List<CourseEntry> courses,
    required Map<String, int> colorMap,
    required List<(Color, Color)> palette,
    required int todayCol,
    required bool hasToday,
    required List<CoupleCourse> partnerCourses,
    required bool partnerStale,
    required _TtView view,
    required bool animateCards,
  }) {
    // 卡片高度与字号同步放大，二号字重/行距保证小格内仍可读。
    const rowH = 66.0;
    const leftW = 48.0;
    // TA 课程可能排到比本课表更晚的节次，网格行数取两者最大值，避免被裁切
    var sections = t.maxSection;
    for (final c in partnerCourses) {
      if (c.endSection > sections) sections = c.endSection;
    }
    final gridH = sections * rowH;
    final dayW = (MediaQuery.sizeOf(context).width - leftW) / 7;
    // 左侧作息与顶部星期使用固定的默认字色，不再随背景图片明暗变化：
    // 之前贴在亮图上会自动变浅，反而读不清。
    final timeStrong = context.scheme.onSurface;
    final timeSoft = context.scheme.onSurface.withValues(alpha: 0.78);

    // 每分钟的「当前节次」刷新只重绘这一层，网格与课程卡不再整屏重绘
    return RepaintBoundary(
      child: SizedBox(
        width: MediaQuery.sizeOf(context).width,
        height: gridH,
        child: Stack(
          children: [
            // 节次号 + 网格线
            Row(
              children: [
                SizedBox(
                  width: leftW,
                  child: Column(
                    children: [
                      // 逐节显示：节次号 + 该节的起止时间（与教务处课表一致）
                      for (var s = 1; s <= sections; s++)
                        SizedBox(
                          height: rowH,
                          // 未设置作息的节次不显示时间标签
                          child: _sectionStartTime(s) == null
                              ? null
                              : Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Text(
                                      '$s',
                                      style: InkTextStyles.label.copyWith(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700,
                                        color: timeStrong,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      _sectionStartTime(s)!,
                                      style: InkTextStyles.micro.copyWith(
                                        fontSize: 10.5,
                                        color: timeSoft,
                                      ),
                                    ),
                                    Text(
                                      _sectionEndTime(s)!,
                                      style: InkTextStyles.micro.copyWith(
                                        fontSize: 10.5,
                                        color: timeSoft,
                                      ),
                                    ),
                                  ],
                                ),
                        ),
                    ],
                  ),
                ),
                Expanded(
                  child: Column(
                    children: [
                      for (var s = 0; s < sections; s++)
                        Container(
                          height: rowH,
                          decoration: BoxDecoration(
                            border: Border(
                              bottom: BorderSide(
                                color: Theme.of(context).dividerTheme.color!,
                                width: InkStroke.hairline,
                              ),
                              right: s < 6
                                  ? BorderSide(
                                      color: Theme.of(context)
                                          .dividerTheme
                                          .color!,
                                      width: InkStroke.hairline,
                                    )
                                  : BorderSide.none,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            // 今日列高亮：极淡白底 + 圆角，四周与网格线留 3dp 间隙，
            // 避免和竖线/横线贴在一起显得毛糙。
            if (hasToday)
              Positioned(
                left: leftW + dayW * todayCol + 3,
                top: 3,
                width: dayW - 6,
                height: gridH - 6,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      // 深色模式纯黑底上 3.5% 白几乎看不见，改用雾蓝填充，
                      // 当天列在暗色下也能一眼找到。
                      color: context.isDark
                          ? const Color(0xFFB8CAD6).withValues(alpha: 0.12)
                          : Colors.white.withValues(alpha: 0.62),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: context.isDark
                            ? const Color(0xFFB8CAD6).withValues(alpha: 0.30)
                            : context.ink.hairline.withValues(alpha: 0.7),
                        width: InkStroke.hairline,
                      ),
                    ),
                  ),
                ),
              ),
            // 空白格点击层：点一次出现「+」，再点「+」进入自定义添加。
            // 放在课程卡之前，卡片仍能盖在上面正常点开详情。
            Positioned(
              left: leftW,
              top: 0,
              width: dayW * 7,
              height: gridH,
              child: Column(
                children: [
                  for (var s = 1; s <= sections; s++)
                    Row(
                      children: [
                        for (var d = 1; d <= 7; d++)
                          SizedBox(
                            width: dayW,
                            height: rowH,
                            child: _EmptySlotTap(
                              showPlus:
                                  _plusAt?.day == d && _plusAt?.section == s,
                              onTapCell: () => setState(
                                () => _plusAt = (day: d, section: s),
                              ),
                              onTapPlus: () => _addCustom(day: d, section: s),
                            ),
                          ),
                      ],
                    ),
                ],
              ),
            ),
            // 课程卡片：不切分色块；TA 课程在底层，我的课程在上层
            for (var d = 1; d <= 7; d++)
              ..._buildDayCards(
                weekday: d,
                mine: [
                  for (final c in courses)
                    if (c.weekday == d) c,
                ],
                partner: [
                  for (final c in partnerCourses)
                    if (c.weekday == d) c,
                ],
                colorMap: colorMap,
                palette: palette,
                leftW: leftW,
                dayW: dayW,
                stale: partnerStale,
                view: view,
                animateCards: animateCards,
              ),
          ],
        ),
      ),
    );
  }

  /// 单天课程卡。
  /// 不再把课程切成上下两半：TA 课程先画在底层，我的课程叠在上层，
  /// 重叠部分由我的卡片自然遮住；我的卡片有 TA 同段时间课时加爱心标记。
  List<Widget> _buildDayCards({
    required int weekday,
    required List<CourseEntry> mine,
    required List<CoupleCourse> partner,
    required Map<String, int> colorMap,
    required List<(Color, Color)> palette,
    required double leftW,
    required double dayW,
    required bool stale,
    required _TtView view,
    required bool animateCards,
  }) {
    const rowH = 66.0;
    final left = leftW + dayW * (weekday - 1) + 2;
    final width = dayW - 4;
    final out = <Widget>[];

    Widget place(int start, int end, Widget child) => Positioned(
      left: left,
      top: (start - 1) * rowH + 2,
      width: width,
      height: (end - start + 1) * rowH - 4,
      // 按「星期 + 节次」排一个小斜向的入场顺序，切换周次时整面卡片
      // 带轻微回弹陆续落定，而不是整屏硬闪。
      child: InkStaggerIn(
        index: (weekday - 1) * 2 + start - 1,
        enabled: animateCards,
        child: child,
      ),
    );

    Widget mineCard(CourseEntry c, {bool heart = false, VoidCallback? onTap}) {
      return _CourseCard(
        title: c.kcmc,
        room: c.room,
        color: palette[colorMap[c.kcmc] ?? 0],
        heart: heart,
        onTap: onTap ?? () => _openCourse(c),
      );
    }

    Widget taCard(CoupleCourse c, {String? badge, VoidCallback? onTap}) {
      final (bg, fg) = _partnerTint(context);
      return _CourseCard(
        title: c.name,
        room: c.room,
        color: (bg, fg),
        heart: true,
        badge: badge,
        dim: stale,
        onTap: onTap ?? () => showCourseDetail(context, _coupleToEntry(c)),
      );
    }

    if (view == _TtView.mine) {
      for (final c in mine) {
        out.add(place(c.startSection, c.endSection, mineCard(c)));
      }
      return out;
    }

    final tas = _dedupeCourses(partner);
    if (view == _TtView.ta) {
      final drawn = <CoupleCourse>[];
      for (final c in tas) {
        final behind = drawn
            .where(
              (d) => _overlaps(
                d.startSection,
                d.endSection,
                c.startSection,
                c.endSection,
              ),
            )
            .toList();
        out.add(
          place(
            c.startSection,
            c.endSection,
            taCard(
              c,
              badge: behind.isEmpty ? null : '+${behind.length}',
              onTap: () => _showSameTime(
                mine: mine,
                partner: partner,
                start: c.startSection,
                end: c.endSection,
              ),
            ),
          ),
        );
        drawn.add(c);
      }
      return out;
    }

    // 合看：TA 先画在底层；同名同节次的完全重复项由我的卡片 + 爱心代表
    final taDraw = <CoupleCourse>[
      for (final c in tas)
        if (!mine.any(
          (m) =>
              m.kcmc.trim() == c.name.trim() &&
              m.startSection == c.startSection &&
              m.endSection == c.endSection,
        ))
          c,
    ];
    final drawnTa = <CoupleCourse>[];
    for (final c in taDraw) {
      final behind = drawnTa
          .where(
            (d) => _overlaps(
              d.startSection,
              d.endSection,
              c.startSection,
              c.endSection,
            ),
          )
          .toList();
      out.add(
        place(
          c.startSection,
          c.endSection,
          taCard(
            c,
            badge: behind.isEmpty ? null : '+${behind.length}',
            onTap: () => _showSameTime(
              mine: mine,
              partner: partner,
              start: c.startSection,
              end: c.endSection,
            ),
          ),
        ),
      );
      drawnTa.add(c);
    }

    // 我的课程叠在上层；同一时间段有 TA 的课就加爱心
    for (final c in mine) {
      final sameTime = partner
          .where(
            (p) => _overlaps(
              p.startSection,
              p.endSection,
              c.startSection,
              c.endSection,
            ),
          )
          .toList();
      out.add(
        place(
          c.startSection,
          c.endSection,
          mineCard(
            c,
            heart: sameTime.isNotEmpty,
            onTap: sameTime.isEmpty
                ? null
                : () => _showSameTime(
                    mine: mine,
                    partner: partner,
                    start: c.startSection,
                    end: c.endSection,
                  ),
          ),
        ),
      );
    }
    return out;
  }

  /// TA 课程按 课名 + 节次 去重，避免同一门课重复叠卡
  List<CoupleCourse> _dedupeCourses(List<CoupleCourse> list) {
    final seen = <String>{};
    final out = <CoupleCourse>[];
    for (final c in list) {
      final key = '${c.name.trim()}|${c.startSection}|${c.endSection}';
      if (seen.add(key)) out.add(c);
    }
    out.sort((a, b) => a.startSection.compareTo(b.startSection));
    return out;
  }

  static bool _overlaps(int s1, int e1, int s2, int e2) => s1 <= e2 && s2 <= e1;

  CourseEntry _coupleToEntry(CoupleCourse c) => CourseEntry(
    kcmc: c.name,
    room: c.room,
    weekday: c.weekday,
    startSection: c.startSection,
    endSection: c.endSection,
    zcd: _weeksText(c.weeks),
    weeks: c.weeks,
  );

  /// 同一时段的课程清单：点爱心卡片或带 +N 的 TA 卡片时打开，
  /// 同时列出我和对方的节次、钟点、地点，便于对比。
  Future<void> _showSameTime({
    required List<CourseEntry> mine,
    required List<CoupleCourse> partner,
    required int start,
    required int end,
  }) async {
    // 昵称在情侣课表页可改，这里每次打开都读取最新值
    final nick = await _partnerNickname();
    if (!mounted) return;
    final lines = <_CourseLine>[];
    final seen = <String>{};
    for (final c in mine) {
      if (!_overlaps(c.startSection, c.endSection, start, end)) continue;
      final key = 'M|${c.kcmc}|${c.startSection}|${c.endSection}';
      if (seen.add(key)) lines.add(_CourseLine.mine(c));
    }
    for (final c in partner) {
      if (!_overlaps(c.startSection, c.endSection, start, end)) continue;
      final key = 'T|${c.name}|${c.startSection}|${c.endSection}';
      if (seen.add(key)) lines.add(_CourseLine.ta(c));
    }
    lines.sort((a, b) {
      final s = a.start.compareTo(b.start);
      if (s != 0) return s;
      if (a.ta == b.ta) return 0;
      return a.ta ? 1 : -1;
    });
    showFitSheet<void>(
      context: context,
      title: '同一时段，共 ${lines.length} 门',
      builder: (sheetContext) => Padding(
        padding: const EdgeInsets.fromLTRB(
          InkSpacing.l,
          0,
          InkSpacing.l,
          InkSpacing.l,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final l in lines)
              // 不用 ListTile：fit sheet 的 Material 会被它判为透明，
              // 调试日志里会持续报「ink splashes may be invisible」。
              InkWell(
                borderRadius: BorderRadius.circular(InkRadius.control),
                onTap: () => showCourseDetail(context, l.detail()),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: InkSpacing.s + 2,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Icon(
                          l.ta ? Icons.favorite_rounded : AppIcons.book,
                          size: 20,
                          color: l.ta ? _taPink : context.scheme.primary,
                        ),
                      ),
                      const SizedBox(width: InkSpacing.m),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(l.name, style: context.tsBodyStrong),
                            const SizedBox(height: InkSpacing.xs),
                            Text(
                              [
                                '第${l.start}-${l.end}节',
                                _clockRange(l.start, l.end),
                                if (l.room.isNotEmpty) l.room,
                                l.ta ? nick : '我',
                              ].where((e) => e.isNotEmpty).join('，'),
                              style: context.tsSecondary,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: InkSpacing.s),
                      Icon(
                        AppIcons.chevronRight,
                        size: 18,
                        color: context.ink.disabled,
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 对方昵称：读取情侣课表页保存的名称，未设置时回退为「TA」。
  Future<String> _partnerNickname() async {
    try {
      final p = await SharedPreferences.getInstance();
      final name = p.getString(kCoupleNicknameKey)?.trim() ?? '';
      return name.isEmpty ? 'TA' : name;
    } catch (_) {
      return 'TA';
    }
  }

  /// 节次对应的钟点范围，如 10:15-11:00；未配置时返回空串
  String _clockRange(int start, int end) {
    final s = _sectionStartTime(start);
    final e = _sectionEndTime(end);
    if (s == null && e == null) return '';
    if (s == null) return e!;
    if (e == null) return s;
    return '$s-$e';
  }

  Widget _buildSjkCard(CourseEntry c) {
    return InkCard(
      margin: const EdgeInsets.fromLTRB(
        InkSpacing.l,
        0,
        InkSpacing.l,
        InkSpacing.s + 2,
      ),
      onTap: () => showCourseDetail(context, c),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(c.kcmc, style: context.tsBodyStrong),
                const SizedBox(height: InkSpacing.xs),
                Text(
                  [
                    if (c.teacher.isNotEmpty) c.teacher,
                    if (c.room.isNotEmpty) c.room,
                    if (c.zcd.isNotEmpty) c.zcd,
                  ].join('，'),
                  style: context.tsCaption,
                ),
              ],
            ),
          ),
          const SizedBox(width: InkSpacing.s),
          Icon(AppIcons.chevronRight, size: 18, color: context.ink.disabled),
        ],
      ),
    );
  }
}

/// 课表加载骨架：顶部工具条 + 星期栏 + 课程块，保持首屏结构与真实页一致。
class _TimetableSkeleton extends StatelessWidget {
  const _TimetableSkeleton();

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(InkRadius.card);
    return ListView(
      primary: false,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(
        InkSpacing.l,
        MediaQuery.paddingOf(context).top + InkSpacing.s,
        InkSpacing.l,
        inkPagePadding(context).bottom,
      ),
      children: [
        Row(
          children: const [
            AppSkeleton(
              width: 120,
              height: 36,
              borderRadius: BorderRadius.all(Radius.circular(InkRadius.pill)),
            ),
            Spacer(),
            AppSkeleton(
              width: 88,
              height: 36,
              borderRadius: BorderRadius.all(Radius.circular(InkRadius.pill)),
            ),
          ],
        ),
        const SizedBox(height: InkSpacing.m),
        const AppSkeleton(
          height: 48,
          borderRadius: BorderRadius.all(Radius.circular(InkRadius.control)),
        ),
        const SizedBox(height: InkSpacing.m),
        for (var i = 0; i < 4; i++) ...[
          AppSkeleton(height: i.isOdd ? 118 : 94, borderRadius: radius),
          const SizedBox(height: InkSpacing.s),
        ],
      ],
    );
  }
}

/// 课表星期栏下方的日期小标签，如 "9/1"；今天用主色强调
/// 课表左上角的日期时间：大号等宽时间 + 小字日期与星期。
///
/// 只在新的一分钟到来时重建，平时挂在页面上几乎不耗电；情侣三态切换时
/// 由收窄到 164 的分段器让位，这里始终显示日期行。
class _ClockBadge extends ConsumerStatefulWidget {
  const _ClockBadge();

  @override
  ConsumerState<_ClockBadge> createState() => _ClockBadgeState();
}

class _ClockBadgeState extends ConsumerState<_ClockBadge> {
  DateTime _now = DateTime.now();
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 10), (_) {
      final now = DateTime.now();
      if (now.minute != _now.minute) {
        setState(() => _now = now);
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = context.scheme;
    // 壁纸上压深色时改用白字，否则默认墨色在暗图上会消失。
    final overPhoto = ref.watch(settingsProvider).backgroundStyle != 'ink';
    final luminance = ref.watch(backgroundLuminanceProvider) ?? 0.5;
    final lightOnPhoto = overPhoto && luminance < 0.55;
    final clockColor = lightOnPhoto ? Colors.white : cs.onSurface;
    final dateColor = lightOnPhoto
        ? Colors.white.withValues(alpha: 0.82)
        : context.ink.secondaryLabel;
    final hh = _now.hour.toString().padLeft(2, '0');
    final mm = _now.minute.toString().padLeft(2, '0');
    final date = '${_now.month}月${_now.day}日 周${_dayNames[_now.weekday]}';
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text.rich(
          TextSpan(
            children: [
              TextSpan(text: hh),
              TextSpan(
                text: ':',
                style: TextStyle(color: cs.primary),
              ),
              TextSpan(text: mm),
            ],
          ),
          key: ValueKey('clock-$hh$mm'),
          style: InkTextStyles.bodyStrong.copyWith(
            fontSize: 20,
            height: 1.05,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.2,
            fontFeatures: const [FontFeature.tabularFigures()],
            color: clockColor,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          date,
          style: InkTextStyles.micro.copyWith(
            fontSize: 10,
            fontWeight: FontWeight.w500,
            letterSpacing: 0.1,
            color: dateColor,
          ),
        ),
      ],
    );
  }
}

class _DayDateChip extends StatelessWidget {
  final DateTime date;
  final bool emphasized;
  const _DayDateChip({required this.date, required this.emphasized});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 1),
      decoration: emphasized
          ? BoxDecoration(
              color: cs.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(6),
            )
          : null,
      child: Text(
        '${date.month}/${date.day}',
        style: InkTextStyles.micro.copyWith(
          fontWeight: emphasized ? FontWeight.w700 : FontWeight.w500,
          color: emphasized ? cs.primary : cs.onSurface.withValues(alpha: 0.72),
        ),
      ),
    );
  }
}

class _CourseCard extends StatelessWidget {
  final String title;
  final String room;
  final (Color, Color) color;
  final bool heart; // 双方都上的课程，标粉色爱心
  final String? badge; // 三门以上重叠时的 "+N"
  final bool dim; // TA 快照过期时整体淡化
  final VoidCallback onTap;

  const _CourseCard({
    required this.title,
    required this.room,
    required this.color,
    required this.onTap,
    this.heart = false,
    this.badge,
    this.dim = false,
  });

  @override
  Widget build(BuildContext context) {
    final bg = dim ? color.$1.withValues(alpha: 0.5) : color.$1;
    final fg = dim ? color.$2.withValues(alpha: 0.68) : color.$2;
    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(InkRadius.control),
      child: InkWell(
        borderRadius: BorderRadius.circular(InkRadius.control),
        onTap: onTap,
        child: LayoutBuilder(
          builder: (context, box) {
            // 带爱心时顶部多一行，单节卡片收紧为一行课名
            final tight = box.maxHeight < (heart ? 80 : 54);
            return Padding(
              padding: EdgeInsets.fromLTRB(6, tight ? 2 : 5, 5, tight ? 2 : 5),
              child: Stack(
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: tight
                        ? MainAxisAlignment.center
                        : MainAxisAlignment.start,
                    children: [
                      // 爱心单独放顶部，不占课名排版宽度
                      if (heart)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 2),
                          child: Align(
                            alignment: Alignment.center,
                            child: Icon(
                              Icons.favorite_rounded,
                              size: 11,
                              color: _taPink,
                            ),
                          ),
                        ),
                      Text(
                        title,
                        maxLines: tight ? 1 : 4,
                        overflow: TextOverflow.ellipsis,
                        style: InkTextStyles.micro.copyWith(
                          fontSize: tight ? 10.5 : 11.5,
                          height: 1.18,
                          letterSpacing: -0.1,
                          fontWeight: FontWeight.w600,
                          color: fg,
                        ),
                      ),
                      if (!tight && room.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            room,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: InkTextStyles.micro.copyWith(
                              fontSize: 10,
                              height: 1.1,
                              color: fg.withValues(alpha: 0.82),
                            ),
                          ),
                        ),
                    ],
                  ),
                  if (badge != null)
                    Positioned(
                      right: 0,
                      bottom: 0,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 3,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: fg.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: Text(
                          badge!,
                          style: InkTextStyles.micro.copyWith(
                            fontSize: 9,
                            fontWeight: FontWeight.w700,
                            color: fg,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

/// 同一时段清单里的一行（我的 / TA）
class _CourseLine {
  final String name;
  final String room;
  final int start;
  final int end;
  final bool ta;
  final CourseEntry? mine;
  final CoupleCourse? partner;

  const _CourseLine({
    required this.name,
    required this.room,
    required this.start,
    required this.end,
    required this.ta,
    this.mine,
    this.partner,
  });

  factory _CourseLine.mine(CourseEntry c) => _CourseLine(
    name: c.kcmc,
    room: c.room,
    start: c.startSection,
    end: c.endSection,
    ta: false,
    mine: c,
  );

  factory _CourseLine.ta(CoupleCourse c) => _CourseLine(
    name: c.name,
    room: c.room,
    start: c.startSection,
    end: c.endSection,
    ta: true,
    partner: c,
  );

  CourseEntry detail() {
    final m = mine;
    if (m != null) return m;
    final t = partner!;
    return CourseEntry(
      kcmc: t.name,
      room: t.room,
      weekday: t.weekday,
      startSection: t.startSection,
      endSection: t.endSection,
      zcd: _weeksText(t.weeks),
      weeks: t.weeks,
    );
  }
}

String _weeksText(Set<int> weeks) {
  if (weeks.isEmpty) return '';
  final sorted = weeks.toList()..sort();
  return '${sorted.first}-${sorted.last}周';
}

/// 课程详情底部抽屉（点击课程卡片或通知直达时复用）。
/// 与考试详情同一套版式：顶部拖拽把手 + 实底卡面 + 标题，字段逐行右对齐。
void showCourseDetail(BuildContext context, CourseEntry course) {
  final timeText = course.weekday >= 1 && course.startSection > 0
      ? '星期${_dayNames[course.weekday]} '
            '第${course.startSection}-${course.endSection}节'
            '${_courseTime(course).isEmpty ? '' : '，${_courseTime(course)}'}'
      : '实践课程，无固定节次';
  // 高度贴合内容：字段少时不会在下方留一大块空白。
  showFitSheet<void>(
    context: context,
    title: course.kcmc,
    builder: (context) => Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpace.xl,
        AppSpace.sm,
        AppSpace.xl,
        AppSpace.lg,
      ),
      child: Consumer(
        builder: (context, ref, _) {
          final credit = _creditOf(ref, course.kcmc);
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _courseSheetRow(
                context,
                '学分',
                credit != null
                    ? _sheetValueText(context, '$credit 学分')
                    : FutureBuilder<String?>(
                        future: _creditFromCache(ref, course.kcmc),
                        builder: (context, snap) {
                          final text =
                              snap.connectionState == ConnectionState.waiting
                              ? '读取中…'
                              : (snap.data == null
                                    ? '暂未同步'
                                    : '${snap.data} 学分');
                          return _sheetValueText(context, text);
                        },
                      ),
              ),
              _courseSheetRow(
                context,
                '教师',
                _sheetValueText(
                  context,
                  course.teacher.isEmpty ? '—' : course.teacher,
                ),
              ),
              _courseSheetRow(
                context,
                '地点',
                _sheetValueText(
                  context,
                  course.room.isEmpty ? '—' : course.room,
                ),
              ),
              _courseSheetRow(
                context,
                '周次',
                _sheetValueText(context, course.zcd.isEmpty ? '—' : course.zcd),
              ),
              _courseSheetRow(
                context,
                '时间',
                _sheetValueText(context, timeText),
                divider: false,
              ),
            ],
          );
        },
      ),
    ),
  );
}

Widget _sheetValueText(BuildContext context, String text) {
  return Text(
    text,
    textAlign: TextAlign.end,
    style: context.appType.bodyMedium?.copyWith(
      fontFeatures: const [FontFeature.tabularFigures()],
    ),
  );
}

/// 详情行：左侧固定 72 的字段名，右侧值右对齐，底部一条发丝分隔线。
Widget _courseSheetRow(
  BuildContext context,
  String label,
  Widget value, {
  bool divider = true,
}) {
  final scheme = context.scheme;
  return Column(
    children: [
      Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpace.md),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 72,
              child: Text(
                label,
                style: context.appType.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
            const SizedBox(width: AppSpace.md),
            Expanded(
              child: Align(alignment: Alignment.centerRight, child: value),
            ),
          ],
        ),
      ),
      if (divider)
        Divider(
          height: 1,
          thickness: 0.6,
          color: scheme.outlineVariant.withValues(alpha: 0.6),
        ),
    ],
  );
}

String? _creditOf(WidgetRef ref, String kcmc) {
  // 只在修读数据已加载时读内存，避免打开详情就触发一轮修读网络请求
  if (!ref.exists(academicProvider)) return null;
  final data = ref.read(academicProvider).valueOrNull;
  if (data == null) return null;
  final key = kcmc.trim();
  for (final cat in data.categories) {
    for (final c in cat.courses) {
      if (c.kcmc.trim() == key) return _fmtCredit(c.xf);
    }
  }
  // 培养计划缺课或学分为 0 时，用已加载的成绩补一次
  if (ref.exists(gradesProvider)) {
    final grades = ref.read(gradesProvider).valueOrNull?.$1;
    if (grades != null) {
      final norm = _normCourse(kcmc);
      for (final g in grades) {
        if (_normCourse(g.kcmc) != norm) continue;
        final xf = g.xfNum ?? 0;
        if (g.xf.trim().isNotEmpty) {
          AppLog.d('课表', '学分回退成绩 $kcmc ${_fmtCredit(xf)}');
          return _fmtCredit(xf);
        }
      }
    }
  }
  return null;
}

Future<String?> _creditFromCache(WidgetRef ref, String kcmc) async {
  final term = ref.read(termProvider('academic'));
  final raw = await LocalCache.read(AcademicNotifier.keyOf(term));
  if (raw != null) {
    try {
      final data = jsonDecode(raw) as Map<String, dynamic>;
      final key = kcmc.trim();
      for (final cat in (data['categories'] as List? ?? [])) {
        for (final o in ((cat as Map)['courses'] as List? ?? [])) {
          final m = o as Map;
          if ('${m['kcmc'] ?? ''}'.trim() != key) continue;
          final xf = (m['xf'] as num?)?.toDouble() ?? 0;
          if ('${m['xf'] ?? ''}'.trim().isNotEmpty) return _fmtCredit(xf);
        }
      }
    } catch (_) {
      // 缓存损坏按未同步处理
    }
  }
  // 成绩记录兜底：体育/实践类常不在培养计划里，但成绩里有学分
  final gradeKey = GradesNotifier.keyOf(ref.read(termProvider('study')));
  final gradeRaw = await LocalCache.read(gradeKey);
  if (gradeRaw != null) {
    try {
      final norm = _normCourse(kcmc);
      for (final e in jsonDecode(gradeRaw) as List) {
        final m = e as Map;
        if (_normCourse('${m['kcmc'] ?? ''}') != norm) continue;
        final xf = double.tryParse('${m['xf'] ?? ''}') ?? 0;
        if ('${m['xf'] ?? ''}'.trim().isNotEmpty) {
          AppLog.d('课表', '学分回退成绩缓存 $kcmc ${_fmtCredit(xf)}');
          return _fmtCredit(xf);
        }
      }
    } catch (_) {}
  }
  return null;
}

/// 课名归一：忽略空格、括号与连接符，避免「体育（一）」与「体育(一)」错配。
String _normCourse(String name) =>
    name.replaceAll(RegExp(r'[\s（）()·\-—_]'), '').toLowerCase();

String _fmtCredit(double xf) =>
    xf == xf.roundToDouble() ? xf.toInt().toString() : xf.toString();

int _stableTintIndex(String name, int mod) {
  var h = 0;
  for (final unit in name.codeUnits) {
    h = (h * 31 + unit) & 0x7fffffff;
  }
  return h % mod;
}

/// 空白格的点击热区：第一次点出现「+」，再点「+」进入添加。
/// 只有被选中的格子才渲染加号，避免整面课表都是小图标；
/// 加号出现时用弹性曲线做一次缩放回弹，避免生硬闪现。
class _EmptySlotTap extends StatefulWidget {
  const _EmptySlotTap({
    required this.showPlus,
    required this.onTapCell,
    required this.onTapPlus,
  });

  final bool showPlus;
  final VoidCallback onTapCell;
  final VoidCallback onTapPlus;

  @override
  State<_EmptySlotTap> createState() => _EmptySlotTapState();
}

class _EmptySlotTapState extends State<_EmptySlotTap>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
  );
  late final Animation<double> _scale = Tween<double>(begin: 0.5, end: 1)
      .animate(
        CurvedAnimation(parent: _controller, curve: Curves.elasticOut),
      );
  late final Animation<double> _fade = CurvedAnimation(
    parent: _controller,
    curve: const Interval(0, 0.35, curve: Curves.easeOut),
  );

  @override
  void initState() {
    super.initState();
    if (widget.showPlus) _controller.value = 1;
  }

  @override
  void didUpdateWidget(covariant _EmptySlotTap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.showPlus && !oldWidget.showPlus) {
      _controller.forward(from: 0);
    } else if (!widget.showPlus && oldWidget.showPlus) {
      _controller.value = 0;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: widget.showPlus ? null : widget.onTapCell,
      child: widget.showPlus
          ? Center(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: widget.onTapPlus,
                child: FadeTransition(
                  opacity: _fade,
                  child: ScaleTransition(
                    scale: _scale,
                    child: Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: context.scheme.primary.withValues(alpha: 0.16),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.add_rounded,
                        size: 20,
                        color: context.scheme.primary,
                      ),
                    ),
                  ),
                ),
              ),
            )
          : const SizedBox.shrink(),
    );
  }
}
