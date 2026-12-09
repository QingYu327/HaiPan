import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../design_system/design_system.dart';
import '../../models/models.dart';
import '../../providers/data_providers.dart';
import '../../providers/session_provider.dart';
import '../../theme/ink_tokens.dart';
import '../../util/app_log.dart';
import '../widgets/app_icons.dart';
import '../widgets/common.dart';
import '../widgets/ink_notice.dart';
import '../widgets/ink_page.dart';
import '../widgets/ink_stagger.dart';

/// 通识教育拓展课学分统计：按子分类（KCGSMC）汇总已修学分，
/// 每个分类的最低要求可在页面内单独调整并持久化。
class GeCreditPage extends ConsumerStatefulWidget {
  const GeCreditPage({super.key});

  @override
  ConsumerState<GeCreditPage> createState() => _GeCreditPageState();
}

class _GeCreditPageState extends ConsumerState<GeCreditPage> {
  static const _prefsKey = 'ge_min_credits';
  static const double _defaultMin = 2.0;

  /// 分类名 → 最低学分要求（本地配置，默认 2.0）
  Map<String, double> _mins = {};

  @override
  void initState() {
    super.initState();
    _loadMins();
  }

  Future<void> _loadMins() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_prefsKey);
      if (raw == null || raw.isEmpty) return;
      final m = jsonDecode(raw) as Map<String, dynamic>;
      final parsed = <String, double>{
        for (final e in m.entries)
          if (e.value is num) e.key: (e.value as num).toDouble(),
      };
      if (mounted) setState(() => _mins = parsed);
    } catch (_) {
      // 配置损坏则按默认值处理
    }
  }

  Future<void> _saveMin(String category, double value) async {
    setState(() => _mins = {..._mins, category: value});
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_prefsKey, jsonEncode(_mins));
    } catch (_) {}
  }

  double _minOf(String category) => _mins[category] ?? _defaultMin;

  /// 是否为通识教育拓展课。
  /// 唯一可靠标识是 KCLBMC=「通识教育拓展课」：
  /// 「通识教育课」（大学英语、体育等）和专业课（如专业导论）也带 KCGSMC，
  /// 不能仅凭子分类或关键词判断，否则会把非拓展课混进统计。
  /// 个别在修课程类别字段为空，仅在类别为空时按子分类名精确兜底。
  static bool _isGe(AcademicCourse c) {
    final lb = c.kclbmc.trim();
    if (lb.isNotEmpty) return lb.contains('通识教育拓展');
    final gs = c.kcgsmc.trim();
    if (gs.isEmpty) return false;
    return _categories.any(gs.contains);
  }

  /// 通识拓展课的七个固定分类（顺序即展示顺序）
  static const List<String> _categories = [
    '人文艺术类',
    '大数据及信息技术类',
    '外语拓展类',
    '科研与创新教育类',
    '科技文明与海洋科学类',
    '农业发展与生态文明类',
    '道德法律与经济管理类',
  ];

  /// 按课程标识中的关键词兜底归类
  static const Map<String, List<String>> _keywords = {
    '人文艺术类': ['人文', '艺术'],
    '大数据及信息技术类': ['大数据', '信息技术', '计算机'],
    '外语拓展类': ['外语'],
    '科技文明与海洋科学类': ['科技文明', '海洋科学', '科技', '海洋'],
    '农业发展与生态文明类': ['农业', '生态文明', '生态'],
    '道德法律与经济管理类': ['道德', '法律', '经济', '管理'],
    // 教务实际归属：能源中国 → 科研与创新教育类
    '科研与创新教育类': ['科研', '创新', '能源'],
  };

  /// 优先按子分类（KCGSMC）精确归类，其次用课程名关键词兜底。
  /// 不能用 KCLBMC 参与关键词匹配：拓展课该字段统一是「通识教育拓展课」，
  /// 参与匹配反而会把「管理」「信息技术」等误当成类别依据。
  static String _categoryOf(AcademicCourse c) {
    final gs = c.kcgsmc;
    for (final name in _categories) {
      if (gs.contains(name)) return name;
    }
    if (gs.contains('信息技术')) return '大数据及信息技术类';
    for (final e in _keywords.entries) {
      for (final k in e.value) {
        if (c.kcmc.contains(k)) return e.key;
      }
    }
    return '其他';
  }

  /// 学业接口对部分在修通识课仍标记为「未修」，
  /// 用本学期课表的课程名把对应记录校正为「在修」，避免在修学分与计数缺失。
  static AcademicCourse _syncInProgress(
    AcademicCourse c,
    Set<String> currentNames,
  ) {
    if (c.status != CourseStatus.planned) return c;
    if (!currentNames.contains(c.kcmc.trim())) return c;
    return AcademicCourse(
      kcmc: c.kcmc,
      cj: c.cj,
      jd: c.jd,
      xf: c.xf,
      kclbmc: c.kclbmc,
      kcgsmc: c.kcgsmc,
      kcXzmc: c.kcXzmc,
      xnmc: c.xnmc,
      xqmmc: c.xqmmc,
      xdz: '1',
      status: CourseStatus.inProgress,
    );
  }

  /// 用选课名单补全学业记录缺失的类别/归属/学分（学业接口不返回时）。
  static AcademicCourse _withSelection(AcademicCourse c, SelectedCourse? s) {
    if (s == null) return c;
    return AcademicCourse(
      kcmc: c.kcmc,
      cj: c.cj,
      jd: c.jd,
      xf: c.xf > 0 ? c.xf : s.xf,
      kclbmc: c.kclbmc.trim().isNotEmpty ? c.kclbmc : s.kclbmc,
      kcgsmc: c.kcgsmc.trim().isNotEmpty ? c.kcgsmc : s.belong,
      kcXzmc: c.kcXzmc.trim().isNotEmpty ? c.kcXzmc : s.kcxzmc,
      xnmc: c.xnmc,
      xqmmc: c.xqmmc,
      xdz: c.xdz,
      status: c.status,
    );
  }

  @override
  Widget build(BuildContext context) {
    final academic = ref.watch(academicProvider);
    // 必须用"当前学期"课表校正，不能用课表页当前选中的历史学期
    final timetable = ref.watch(currentTimetableProvider).valueOrNull;
    // 选课记录里的课名也要算进「本学期在修」，学业接口标的「未修」才能被纠正
    final selectedNow = ref.watch(courseSelectionProvider).valueOrNull;
    final currentNames = <String>{
      for (final c in timetable?.courses ?? const <CourseEntry>[])
        c.kcmc.trim(),
      for (final c in timetable?.sjk ?? const <CourseEntry>[]) c.kcmc.trim(),
      for (final c in selectedNow ?? const <SelectedCourse>[]) c.kcmc.trim(),
    }..remove('');
    // 刷新时把选课记录/课表一起拉新：910 会话失效修复后，
    // 自主选修的通识课会随选课记录补进统计，而不是永远留在「未归类」。
    Future<void> refresh() async {
      ref.invalidate(courseSelectionProvider);
      // 强制在线刷新课表：老缓存没有课程代码/学分/课程类别，
      // 通识拓展（自主选修）就补不进统计。失败不影响其余数据。
      unawaited(
        ref
            .read(timetableProvider.notifier)
            .refresh()
            .catchError((_) {}),
      );
      ref.invalidate(currentTimetableProvider);
      ref.invalidate(geCourseBelongProvider);
      await ref.read(academicProvider.notifier).refresh();
    }
    return InkPageScaffold(
      showBack: true,
      title: '通识拓展学分',
      body: academic.when(
        loading: () => const _GeCreditSkeleton(),
        error: (e, _) => InkRefresh(
          fill: true,
          onRefresh: refresh,
          child: ref.read(sessionProvider).browsing
              ? const GuestEmptyView()
              : ErrorView(error: e, onRetry: refresh),
        ),
        data: (d) {
          // 自主选课（通识选修）不在修读计划里，学业接口拿不到，用选课记录补几门：
          // 开课类型含「通识」且学业里没有同名记录的，按「在修」计入。
          final selected =
              ref.watch(courseSelectionProvider).valueOrNull ??
              const <SelectedCourse>[];
          // 学业接口对自主选修的网络课常缺「课程类别/课程归属/学分」，
          // 用选课名单里的同名字段补全（能源中国：通识教育拓展课 / 科研与创新教育类 / 1.5）。
          final selectedByName = <String, SelectedCourse>{
            for (final s in selected) s.kcmc.trim(): s,
          };
          final academicNames = <String>{
            for (final cat in d.categories)
              for (final c in cat.courses) c.kcmc.trim(),
          };
          // 课程归属（七类）来自「课程信息」弹窗，按 kch_id 查；
          // 选课名单接口不可用时，课表 kbList 自带的课程类别/学分也能兜底。
          final belongByKchId =
              ref.watch(geCourseBelongProvider).valueOrNull ??
              const <String, String>{};
          // 课表里同一门课有多行（多个上课时段），按课程代码去重
          final timetableGe = <String, CourseEntry>{};
          for (final c in [
            ...?timetable?.courses,
            ...?timetable?.sjk,
          ]) {
            final name = c.kcmc.trim();
            if (name.isEmpty) continue;
            if (!c.kclbmc.contains('通识')) continue;
            if (academicNames.contains(name)) continue;
            timetableGe.putIfAbsent(c.kch.isNotEmpty ? c.kch : name, () => c);
          }
          final extra = <AcademicCourse>[];
          final extraNames = <String>{};
          void addExtra(AcademicCourse c) {
            if (extraNames.add(c.kcmc.trim())) extra.add(c);
          }

          for (final s in selected) {
            if ((!s.isGeneralExpand && !s.isGeneral) ||
                academicNames.contains(s.kcmc.trim())) {
              continue;
            }
            addExtra(
              AcademicCourse(
                kcmc: s.kcmc.trim(),
                xf: s.xf,
                // 选课名单里带课程类别（通识教育拓展课）与七类归属，
                // 直接沿用学业接口同一套字段，_isGe / _categoryOf 即可正确归类
                kclbmc: s.kclbmc,
                kcgsmc: s.belong,
                kcXzmc: s.kcxzmc,
                xdz: '1',
                status: CourseStatus.inProgress,
              ),
            );
          }
          for (final c in timetableGe.values) {
            addExtra(
              AcademicCourse(
                kcmc: c.kcmc.trim(),
                xf: c.xf,
                kclbmc: c.kclbmc,
                kcgsmc: belongByKchId[c.kchId] ?? '',
                xdz: '1',
                status: CourseStatus.inProgress,
              ),
            );
          }
          final before = <AcademicCourse>[];
          for (final cat in d.categories) {
            for (final c in cat.courses) {
              final enriched = _withSelection(c, selectedByName[c.kcmc.trim()]);
              if (_isGe(enriched)) {
                before.add(_syncInProgress(enriched, currentNames));
              }
            }
          }
          before.addAll(extra);
          final courses = before;
          if (courses.isEmpty) {
            return InkRefresh(
              fill: true,
              onRefresh: refresh,
              child: const EmptyView('暂无通识教育拓展课记录'),
            );
          }
          final groups = <String, List<AcademicCourse>>{
            for (final name in _categories) name: <AcademicCourse>[],
          };
          final others = <AcademicCourse>[];
          for (final c in courses) {
            final key = _categoryOf(c);
            if (groups.containsKey(key)) {
              groups[key]!.add(c);
            } else {
              others.add(c);
            }
          }
          // 七个固定分类始终展示，未归类的课程追加在最后
          final cats = <MapEntry<String, List<AcademicCourse>>>[
            for (final name in _categories) MapEntry(name, groups[name]!),
            if (others.isNotEmpty) MapEntry('其他', others),
          ];
          // 自主选课产生的课程可能不在修读计划里，学业接口不会返回它们的
          // 课程类别，无法归入七类；这里单独列出来，至少让用户看得到在修。
          final known = <String>{
            for (final cat in d.categories)
              for (final c in cat.courses) c.kcmc.trim(),
            for (final c in extra) c.kcmc,
          };
          final orphans = currentNames
              .where((n) => !known.contains(n))
              .toList()
            ..sort();
          return InkRefresh(
            onRefresh: refresh,
            successMessage: '通识拓展学分已刷新',
            child: ListView(
              primary: false,
              physics: const AlwaysScrollableScrollPhysics(),
              padding: EdgeInsets.fromLTRB(
                0,
                InkSpacing.xs,
                0,
                inkPagePadding(context).bottom,
              ),
              children: [
                _SummaryCard(
                  entries: [
                    for (final e in cats)
                      (
                        name: e.key,
                        earned: _earned(e.value),
                        inProgress: _inProgress(e.value),
                        min: _minOf(e.key),
                      ),
                  ],
                ),
                const InkSectionHeader(title: '分类明细'),
                for (final (i, e) in cats.indexed)
                  InkStaggerIn(
                    index: i,
                    child: _CategoryCard(
                      name: e.key,
                      courses: e.value,
                      min: _minOf(e.key),
                      onEditMin: () => _editMin(e.key),
                    ),
                  ),
                if (orphans.isNotEmpty) ...[
                  const InkSectionHeader(title: '课表中未归类的课程'),
                  InkCard(
                    padding: const EdgeInsets.symmetric(
                      horizontal: InkSpacing.l,
                      vertical: InkSpacing.s,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final name in orphans)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    name,
                                    style: context.tsBodyStrong,
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: InkSpacing.xl,
                    vertical: InkSpacing.s,
                  ),
                  child: Text(
                    '分类依据教务系统中的课程标识自动归类，'
                    '最低学分按学校对各专业通识拓展分类的要求手动设置。',
                    style: context.tsCaption,
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  /// 调整某个分类的最低学分要求
  Future<void> _editMin(String name) async {
    var value = _minOf(name);
    final saved = await showDialog<double>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('最低学分要求'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(name, style: context.tsSecondary),
              const SizedBox(height: InkSpacing.m),
              Row(
                children: [
                  Text(value.toStringAsFixed(1), style: context.tsBodyStrong),
                  Expanded(
                    child: Slider(
                      value: value,
                      min: 0,
                      max: 10,
                      divisions: 20,
                      label: value.toStringAsFixed(1),
                      onChanged: (v) =>
                          setLocal(() => value = (v * 2).round() / 2),
                    ),
                  ),
                ],
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, value),
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    if (saved != null) {
      await _saveMin(name, saved);
      AppLog.d('通识学分', '$name 最低要求改为 ${saved.toStringAsFixed(1)}');
      if (mounted) {
        showInkToast(context, '$name 最低要求已设为 ${saved.toStringAsFixed(1)} 学分');
      }
    }
  }

  double _earned(List<AcademicCourse> list) =>
      list.where((c) => c.passed).fold(0.0, (s, c) => s + c.xf);

  double _inProgress(List<AcademicCourse> list) => list
      .where((c) => c.status == CourseStatus.inProgress)
      .fold(0.0, (s, c) => s + c.xf);
}

String _fmt(double v) => v.toStringAsFixed(1);

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({required this.entries});

  final List<({String name, double earned, double inProgress, double min})>
  entries;

  @override
  Widget build(BuildContext context) {
    final cs = context.scheme;
    final ink = context.ink;
    final earned = entries.fold(0.0, (s, e) => s + e.earned);
    final inProgress = entries.fold(0.0, (s, e) => s + e.inProgress);
    final require = entries.fold(0.0, (s, e) => s + e.min);
    final passed = entries.where((e) => e.earned + 0.001 >= e.min).length;
    // 分类达标不能互相抵扣：某一类多修不能掩盖另一类未修。
    // 进度按每类「min(已修, 最低要求)」累计，避免总学分够了就误判全部达标。
    final met = entries.fold(
      0.0,
      (s, e) => s + (e.earned > e.min ? e.min : e.earned),
    );
    final progress = require <= 0 ? 1.0 : (met / require).clamp(0.0, 1.0);
    final done = entries.isNotEmpty && passed == entries.length;
    return InkCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text('通识拓展学分', style: context.tsBodyStrong),
              const Spacer(),
              InkTag(
                text: done ? '已全部达标' : '还有 ${entries.length - passed} 类未达标',
                tone: done ? InkTone.success : InkTone.warning,
              ),
            ],
          ),
          const SizedBox(height: InkSpacing.l),
          Row(
            children: [
              SizedBox(
                width: 88,
                height: 88,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    SizedBox.expand(
                      child: CircularProgressIndicator(
                        value: progress,
                        strokeWidth: 8,
                        strokeCap: StrokeCap.round,
                        color: cs.primary,
                        backgroundColor: ink.groupedBackground,
                      ),
                    ),
                    Text(
                      '${(progress * 100).toStringAsFixed(0)}%',
                      style: context.tabular.copyWith(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        color: cs.primary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: InkSpacing.l),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('已修学分', style: context.tsCaption),
                    const SizedBox(height: 2),
                    Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: _fmt(earned),
                            style: context.tabular.copyWith(
                              fontSize: 30,
                              height: 1.05,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          TextSpan(
                            text: ' / ${_fmt(require)} 学分',
                            style: context.tsCaption,
                          ),
                        ],
                      ),
                    ),
                    if (inProgress > 0.001) ...[
                      const SizedBox(height: 4),
                      Text(
                        '在修 ${_fmt(inProgress)} 学分，通过后计入',
                        style: context.tsCaption,
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: InkSpacing.l),
          Divider(
            height: 1,
            thickness: InkStroke.hairline,
            color: ink.hairline,
          ),
          const SizedBox(height: InkSpacing.m),
          InkStatsRow(
            valueSize: 18,
            stats: [
              InkStat('${entries.length}', '分类'),
              InkStat('$passed', '已达标', tone: InkTone.success),
              InkStat(
                '${entries.length - passed}',
                '待补齐',
                tone: entries.length - passed > 0
                    ? InkTone.warning
                    : InkTone.neutral,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 通识学分加载骨架：汇总卡 + 分类卡。
class _GeCreditSkeleton extends StatelessWidget {
  const _GeCreditSkeleton();

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(AppRadius.card);
    return ListView(
      primary: false,
      padding: EdgeInsets.only(bottom: inkPagePadding(context).bottom),
      children: [
        AppSkeleton(height: 196, borderRadius: radius),
        const SizedBox(height: AppSpace.lg),
        for (var i = 0; i < 4; i++) ...[
          AppSkeleton(height: 96, borderRadius: radius),
          const SizedBox(height: AppSpace.md),
        ],
      ],
    );
  }
}

class _CategoryCard extends StatefulWidget {
  const _CategoryCard({
    required this.name,
    required this.courses,
    required this.min,
    required this.onEditMin,
  });

  final String name;
  final List<AcademicCourse> courses;
  final double min;
  final VoidCallback onEditMin;

  @override
  State<_CategoryCard> createState() => _CategoryCardState();
}

class _CategoryCardState extends State<_CategoryCard> {
  bool _open = false;

  double get _earned =>
      widget.courses.where((c) => c.passed).fold(0.0, (s, c) => s + c.xf);

  double get _inProgress => widget.courses
      .where((c) => c.status == CourseStatus.inProgress)
      .fold(0.0, (s, c) => s + c.xf);

  @override
  Widget build(BuildContext context) {
    final cs = context.scheme;
    final ink = context.ink;
    final earned = _earned;
    final inProgress = _inProgress;
    final passed = earned + 0.001 >= widget.min;
    final rate = widget.min <= 0 ? 1.0 : (earned / widget.min).clamp(0.0, 1.0);
    final hasCourses = widget.courses.isNotEmpty;

    return InkCard(
      margin: const EdgeInsets.only(bottom: InkSpacing.m),
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(InkRadius.card),
            onTap: hasCourses ? () => setState(() => _open = !_open) : null,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                InkSpacing.l,
                InkSpacing.m,
                InkSpacing.m,
                InkSpacing.m,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(widget.name, style: context.tsBodyStrong),
                      ),
                      const SizedBox(width: InkSpacing.s),
                      InkTag(
                        text: passed
                            ? '已达标'
                            : '还差 ${_fmt(widget.min - earned)}',
                        tone: passed ? InkTone.success : InkTone.warning,
                      ),
                      const SizedBox(width: InkSpacing.s),
                      GestureDetector(
                        onTap: widget.onEditMin,
                        child: Text(
                          '调整要求',
                          style: InkTextStyles.label.copyWith(
                            color: cs.primary,
                          ),
                        ),
                      ),
                      if (hasCourses) ...[
                        const SizedBox(width: 2),
                        AnimatedRotation(
                          turns: _open ? 0.5 : 0,
                          duration: const Duration(milliseconds: 220),
                          curve: InkMotion.standard,
                          child: Icon(
                            AppIcons.expandMore,
                            size: 20,
                            color: ink.secondaryLabel,
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: InkSpacing.s),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(3),
                    child: LinearProgressIndicator(
                      value: rate,
                      minHeight: 5,
                      backgroundColor: ink.groupedBackground,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '已修 ${_fmt(earned)} / 最低 ${_fmt(widget.min)} 学分'
                    '${inProgress > 0 ? '，在修 ${_fmt(inProgress)}' : ''}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.tsCaption,
                  ),
                ],
              ),
            ),
          ),
          if (hasCourses)
            AnimatedSize(
              duration: const Duration(milliseconds: 240),
              curve: InkMotion.standard,
              alignment: Alignment.topCenter,
              child: _open
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(
                        InkSpacing.l,
                        0,
                        InkSpacing.l,
                        InkSpacing.m,
                      ),
                      child: Column(
                        children: [
                          for (var i = 0; i < widget.courses.length; i++) ...[
                            if (i > 0)
                              Divider(
                                height: 1,
                                thickness: InkStroke.hairline,
                                color: ink.hairline,
                              ),
                            _CourseRow(course: widget.courses[i]),
                          ],
                        ],
                      ),
                    )
                  : const SizedBox(width: double.infinity),
            ),
        ],
      ),
    );
  }
}

class _CourseRow extends StatelessWidget {
  const _CourseRow({required this.course});

  final AcademicCourse course;

  @override
  Widget build(BuildContext context) {
    final ink = context.ink;
    final (statusText, tone) = switch (course.status) {
      CourseStatus.done =>
        course.failed ? ('未通过', InkTone.danger) : ('已修', InkTone.success),
      CourseStatus.inProgress => ('在修', InkTone.warning),
      CourseStatus.planned => ('未修', InkTone.neutral),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: InkSpacing.s + 2),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  course.kcmc,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.tsBody,
                ),
                if (course.status == CourseStatus.done && course.cj.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      '成绩 ${course.cj}，绩点 ${course.jd}',
                      style: context.tsSecondary,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: InkSpacing.s),
          Text(
            '${course.xf.toStringAsFixed(1)} 学分',
            style: InkTextStyles.label.copyWith(color: ink.secondaryLabel),
          ),
          const SizedBox(width: InkSpacing.s),
          InkTag(text: statusText, tone: tone),
        ],
      ),
    );
  }
}
