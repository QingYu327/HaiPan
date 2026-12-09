import 'dart:async';

import 'package:flutter/material.dart';

import '../../design_system/design_system.dart';
import '../../models/models.dart';
import '../../theme/ink_tokens.dart';
import '../widgets/app_icons.dart';
import '../widgets/ink_panel.dart';
import '../widgets/ink_stagger.dart';

/// 课程类别详情：由学业页的类别大卡经 container transform 展开。
class AcademicCategoryPage extends StatefulWidget {
  const AcademicCategoryPage({
    super.key,
    required this.category,
    required this.requireCredit,
    required this.onClose,
  });

  final AcademicCategory category;
  final double requireCredit;
  final VoidCallback onClose;

  @override
  State<AcademicCategoryPage> createState() => _AcademicCategoryPageState();
}

class _AcademicCategoryPageState extends State<AcademicCategoryPage> {
  /// 已修 → 在修 → 未修；同状态保持教务原顺序。
  static List<AcademicCourse> _sorted(List<AcademicCourse> courses) {
    int rank(CourseStatus s) => switch (s) {
      CourseStatus.done => 0,
      CourseStatus.inProgress => 1,
      CourseStatus.planned => 2,
    };
    final indexed = courses.indexed.toList()
      ..sort((a, b) {
        final r = rank(a.$2.status).compareTo(rank(b.$2.status));
        return r != 0 ? r : a.$1.compareTo(b.$1);
      });
    return [for (final e in indexed) e.$2];
  }

  bool _reveal = false;
  bool _scheduled = false;
  Timer? _revealTimer;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_scheduled) return;
    _scheduled = true;
    // 先等 container transform 把整页铺开，再让内容卡片逐张滑入。
    // 展开期间不构建课程列表，转场与入场动画不再抢同一帧。
    final wait =
        AppMotion.scaled(context, AppMotion.container) +
        const Duration(milliseconds: 60);
    _revealTimer = Timer(wait, () {
      if (mounted) setState(() => _reveal = true);
    });
  }

  @override
  void dispose() {
    _revealTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final category = widget.category;
    final courses = _sorted(category.courses);
    return Scaffold(
      backgroundColor: Colors.transparent,
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        centerTitle: true,
        leading: IconButton(
          tooltip: '返回',
          icon: const Icon(AppIcons.back, size: 22),
          onPressed: widget.onClose,
        ),
        title: Text(
          category.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: context.appType.titleLarge,
        ),
      ),
      // 背景图/光晕只画一次并隔离重绘，container transform 期间不跟着整页重画。
      body: RepaintBoundary(
        child: InkBackground(
          animate: false,
          // 课程行改成惰性 Sliver：展开/收回时只构建屏幕内可见的几行，
          // 不再一次性排布整个类别的数十门课程，消除卡片动画的掉帧。
          child: CustomScrollView(
            slivers: !_reveal
                ? const [SliverToBoxAdapter(child: SizedBox.shrink())]
                : [
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                        AppSpace.xl,
                        kToolbarHeight +
                            MediaQuery.paddingOf(context).top +
                            AppSpace.sm,
                        AppSpace.xl,
                        0,
                      ),
                      sliver: SliverList(
                        delegate: SliverChildListDelegate([
                          InkStaggerIn(
                            index: 0,
                            child: RepaintBoundary(
                              child: _SummaryCard(
                                category: category,
                                requireCredit: widget.requireCredit,
                              ),
                            ),
                          ),
                          const SizedBox(height: AppSpace.xxl),
                          InkStaggerIn(
                            index: 1,
                            child: Text(
                              '全部课程',
                              style: context.appType.titleLarge,
                            ),
                          ),
                          const SizedBox(height: AppSpace.sm),
                        ]),
                      ),
                    ),
                    SliverPadding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpace.xl,
                      ),
                      sliver: DecoratedSliver(
                        decoration: BoxDecoration(
                          color: appCardFill(context),
                          borderRadius: BorderRadius.circular(AppRadius.card),
                        ),
                        sliver: courses.isEmpty
                            ? SliverToBoxAdapter(
                                child: Padding(
                                  padding: const EdgeInsets.all(AppSpace.lg),
                                  child: Text(
                                    '该类别暂无课程',
                                    style: context.appType.bodyMedium?.copyWith(
                                      color: Theme.of(context)
                                          .colorScheme
                                          .onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              )
                            : SliverList.separated(
                                itemCount: courses.length,
                                itemBuilder: (context, i) => InkStaggerIn(
                                  index: 2 + i,
                                  child: Padding(
                                    padding: EdgeInsets.fromLTRB(
                                      AppSpace.lg,
                                      i == 0 ? AppSpace.xs : 0,
                                      AppSpace.lg,
                                      i == courses.length - 1 ? AppSpace.xs : 0,
                                    ),
                                    child: _CourseRow(course: courses[i]),
                                  ),
                                ),
                                separatorBuilder: (context, i) => Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: AppSpace.lg,
                                  ),
                                  child: Divider(
                                    height: 1,
                                    color: Theme.of(context)
                                        .colorScheme
                                        .outlineVariant,
                                  ),
                                ),
                              ),
                      ),
                    ),
                    const SliverToBoxAdapter(
                      child: SizedBox(height: AppSpace.huge),
                    ),
                  ],
          ),
        ),
      ),
    );
  }
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({required this.category, required this.requireCredit});

  final AcademicCategory category;
  final double requireCredit;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final rate = requireCredit > 0
        ? (category.earnedCredit / requireCredit).clamp(0.0, 1.0)
        : 0.0;
    final passedCount = category.courses.where((c) => c.passed).length;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              _Metric(
                label: '已修学分',
                value: category.earnedCredit.toStringAsFixed(1),
                color: cs.primary,
              ),
              _MetricDivider(color: cs.outlineVariant),
              _Metric(label: '要求学分', value: requireCredit.toStringAsFixed(1)),
              _MetricDivider(color: cs.outlineVariant),
              _Metric(label: '课程门数', value: '${category.courses.length}'),
            ],
          ),
          const SizedBox(height: AppSpace.lg),
          ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.pill),
            child: LinearProgressIndicator(
              value: rate,
              minHeight: 6,
              color: cs.primary,
              backgroundColor: cs.surfaceContainerHighest,
            ),
          ),
          const SizedBox(height: AppSpace.sm),
          Row(
            children: [
              Text(
                '已通过 $passedCount 门',
                style: context.appType.labelSmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
              const Spacer(),
              Text(
                '完成度 ${(rate * 100).toStringAsFixed(1)}%',
                style: context.appType.labelSmall?.copyWith(
                  color: cs.onSurfaceVariant,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Metric extends StatelessWidget {
  const _Metric({required this.label, required this.value, this.color});

  final String label;
  final String value;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Expanded(
      child: Column(
        children: [
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: context.appType.titleMedium?.copyWith(
              color: color ?? cs.onSurface,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: AppSpace.xxs),
          Text(
            label,
            style: context.appType.labelSmall?.copyWith(
              color: cs.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _MetricDivider extends StatelessWidget {
  const _MetricDivider({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(width: 1, height: 28, color: color);
  }
}

class _CourseRow extends StatelessWidget {
  const _CourseRow({required this.course});

  final AcademicCourse course;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final meta = course.status == CourseStatus.done
        ? [
            if (course.cj.isNotEmpty) '成绩 ${course.cj}',
            if (course.jd.isNotEmpty) '绩点 ${course.jd}',
          ].join('，')
        : '';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpace.md),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  course.kcmc,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: context.appType.titleSmall,
                ),
                if (meta.isNotEmpty) ...[
                  const SizedBox(height: AppSpace.xs),
                  Text(
                    meta,
                    style: context.appType.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: AppSpace.md),
          Text(
            '${course.xf.toStringAsFixed(1)} 学分',
            style: context.appType.labelSmall?.copyWith(
              color: cs.onSurfaceVariant,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(width: AppSpace.sm),
          _StatusTag(status: course.status),
        ],
      ),
    );
  }
}

class _StatusTag extends StatelessWidget {
  const _StatusTag({required this.status});

  final CourseStatus status;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final ink = context.ink;
    final (text, color) = switch (status) {
      CourseStatus.done => ('已修', ink.success),
      CourseStatus.inProgress => ('在修', ink.warning),
      CourseStatus.planned => ('未修', cs.onSurfaceVariant),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: AppSpace.sm, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Text(
        text,
        style: context.appType.labelSmall?.copyWith(
          color: color,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
