import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design_system/design_system.dart';
import '../../models/models.dart';
import '../../providers/data_providers.dart';
import '../../providers/session_provider.dart';
import '../../theme/ink_tokens.dart';
import '../widgets/app_icons.dart';
import '../widgets/common.dart';
import '../widgets/ink_page.dart';
import '../widgets/ink_stagger.dart';
import 'academic_category_page.dart';

class AcademicPage extends ConsumerWidget {
  const AcademicPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final academic = ref.watch(academicProvider);
    Future<void> refresh() => ref.read(academicProvider.notifier).refresh();
    return InkPageScaffold(
      title: '修读',
      showTitle: false,
      // 与「我的」一致：内容滚到状态栏下方，顶部不留固定色带
      bodyUnderStatus: true,
      body: academic.when(
        loading: () => const _AcademicSkeleton(),
        error: (e, _) => InkRefresh(
          fill: true,
          onRefresh: refresh,
          child: ref.read(sessionProvider).browsing
              ? const GuestEmptyView()
              : RetryLoadView(onRetry: refresh),
        ),
        data: (d) {
          final session = ref.read(sessionProvider);
          if (d.categories.isEmpty && d.overview.categories.isEmpty) {
            return InkRefresh(
              fill: true,
              onRefresh: refresh,
              child: const EmptyView('暂无修读数据'),
            );
          }
          return InkRefresh(
            onRefresh: refresh,
            successMessage: '修读数据已刷新',
            child: ListView(
              primary: false,
              physics: const AlwaysScrollableScrollPhysics(),
              padding: EdgeInsets.fromLTRB(
                0,
                MediaQuery.paddingOf(context).top + AppSpace.sm,
                0,
                inkPagePadding(context).bottom,
              ),
              children: [
                if (session.browsing) ...[
                  InkBanner(
                    message: session.guest
                        ? '未登录，当前显示上次同步的离线数据，登录后可刷新'
                        : '离线模式，当前显示上次同步的数据，联网后下拉刷新',
                    icon: AppIcons.cloudOff,
                  ),
                  const SizedBox(height: AppSpace.sm),
                ],
                InkStaggerIn(
                  index: 0,
                  child: _ProgressCard(overview: d.overview),
                ),
                if (d.categories.isNotEmpty) ...[
                  const SizedBox(height: AppSpace.md),
                  InkStaggerIn(
                    index: 1,
                    child: _CreditCompositionCard(categories: d.categories),
                  ),
                ],
                InkStaggerIn(index: 2, child: _WarnCard(overview: d.overview)),
                if (d.categories.isNotEmpty) ...[
                  const SizedBox(height: AppSpace.xxl),
                  _SectionHeader(
                    title: '课程类别',
                    trailing: '共 ${d.categories.length} 类',
                  ),
                  const SizedBox(height: AppSpace.sm),
                  for (var i = 0; i < d.categories.length; i++)
                    InkStaggerIn(
                      index: 3 + i,
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: AppSpace.sm),
                        child: _CategoryCard(
                          category: d.categories[i],
                          requireCredit: _requireCreditOf(
                            d.categories[i],
                            d.overview,
                          ),
                        ),
                      ),
                    ),
                ],
              ],
            ),
          );
        },
      ),
    );
  }
}

/// 在线数据只有「修读学分」一条汇总，分类要求学分得按同名统计回退到计划学分。
double _requireCreditOf(AcademicCategory category, AcademicOverview overview) {
  for (final stat in overview.categories) {
    if (stat.name == category.name && stat.requireCredit > 0) {
      return stat.requireCredit;
    }
  }
  return category.totalCredit;
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title, required this.trailing});

  final String title;
  final String trailing;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Row(
      children: [
        Text(title, style: context.appType.titleLarge),
        const Spacer(),
        Text(
          trailing,
          style: context.appType.bodySmall?.copyWith(
            color: cs.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

class _ProgressCard extends StatelessWidget {
  const _ProgressCard({required this.overview});

  final AcademicOverview overview;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final gpa = overview.gpa;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text('修读进度', style: context.appType.titleSmall),
              const Spacer(),
              if (gpa != null) ...[
                Text(
                  'GPA',
                  style: context.appType.labelSmall?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: AppSpace.xs + 2),
                Text(
                  gpa.toStringAsFixed(2),
                  style: context.appType.titleSmall?.copyWith(
                    color: cs.primary,
                    fontWeight: FontWeight.w700,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: AppSpace.xl),
          Row(
            children: [
              _ProgressRing(progress: overview.progress),
              const SizedBox(width: AppSpace.xl),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '已修学分',
                      style: context.appType.labelSmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: AppSpace.xs),
                    // 数值与单位放在同一段文本里，基线自然对齐。
                    Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: overview.earnedCredit.toStringAsFixed(1),
                            style: context.appType.displaySmall?.copyWith(
                              fontSize: 30,
                              height: 1.0,
                              fontWeight: FontWeight.w700,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                          TextSpan(
                            text:
                                ' / ${overview.requireCredit.toStringAsFixed(1)} 学分',
                            style: context.appType.bodySmall?.copyWith(
                              color: cs.onSurfaceVariant,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpace.lg),
          AppInset(
            padding: const EdgeInsets.symmetric(vertical: AppSpace.md),
            child: _StatsRow(overview: overview),
          ),
        ],
      ),
    );
  }
}

class _ProgressRing extends StatelessWidget {
  const _ProgressRing({required this.progress});

  final double progress;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final percent = progress * 100;
    return SizedBox(
      width: 96,
      height: 96,
      child: Stack(
        alignment: Alignment.center,
        children: [
          SizedBox.expand(
            child: CircularProgressIndicator(
              value: progress,
              strokeWidth: 9,
              strokeCap: StrokeCap.round,
              color: cs.primary,
              backgroundColor: cs.surfaceContainerHighest,
            ),
          ),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '${percent.toStringAsFixed(percent >= 99.95 ? 0 : 1)}%',
                style: context.appType.titleMedium?.copyWith(
                  height: 1.1,
                  fontSize: 16,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(height: AppSpace.xxs),
              Text(
                '已修',
                style: context.appType.labelSmall?.copyWith(
                  fontSize: 10,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _StatsRow extends StatelessWidget {
  const _StatsRow({required this.overview});

  final AcademicOverview overview;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final ink = context.ink;
    final items = <(String, String, Color?)>[
      ('${overview.planCourses}', '计划', null),
      ('${overview.passed}', '通过', ink.success),
      ('${overview.failed}', '未通过', ink.danger),
      ('${overview.notStarted}', '未修', null),
      ('${overview.inProgress}', '在读', cs.primary),
    ];
    return Row(
      children: [
        for (var i = 0; i < items.length; i++) ...[
          if (i > 0) Container(width: 1, height: 26, color: cs.outlineVariant),
          Expanded(
            child: Column(
              children: [
                Text(
                  items[i].$1,
                  maxLines: 1,
                  style: context.appType.titleSmall?.copyWith(
                    fontSize: 16,
                    height: 1.1,
                    color: items[i].$3 ?? cs.onSurface,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(height: AppSpace.xxs + 1),
                Text(
                  items[i].$2,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.appType.labelSmall?.copyWith(
                    fontSize: 10.5,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _CreditCompositionCard extends StatelessWidget {
  const _CreditCompositionCard({required this.categories});

  final List<AcademicCategory> categories;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final ink = context.ink;
    // outlineVariant 自带 65% 透明，直接铺在卡片上几乎看不见，这里取同色不透明版。
    final unfilled = cs.outlineVariant.withValues(alpha: 1);

    var passed = 0.0, failed = 0.0, inProgress = 0.0, planned = 0.0;
    for (final c in categories) {
      for (final course in c.courses) {
        if (course.status == CourseStatus.done) {
          if (course.passed) {
            passed += course.xf;
          } else {
            failed += course.xf;
          }
        } else if (course.status == CourseStatus.inProgress) {
          inProgress += course.xf;
        } else {
          planned += course.xf;
        }
      }
    }
    final total = passed + failed + inProgress + planned;
    if (total <= 0) return const SizedBox.shrink();
    final segments = <(String, double, Color)>[
      ('通过', passed, ink.success),
      ('未通过', failed, ink.danger),
      ('在读', inProgress, cs.primary),
      ('未修', planned, unfilled),
    ];

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('学分构成', style: context.appType.titleSmall),
          const SizedBox(height: AppSpace.md),
          LayoutBuilder(
            builder: (context, box) => ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.pill),
              child: SizedBox(
                height: 10,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final s in segments)
                      if (s.$2 > 0)
                        SizedBox(
                          width: box.maxWidth * s.$2 / total,
                          child: ColoredBox(color: s.$3),
                        ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: AppSpace.md),
          Wrap(
            spacing: AppSpace.md,
            runSpacing: AppSpace.xs + 2,
            children: [
              for (final s in segments)
                _LegendItem(label: s.$1, value: s.$2, color: s.$3),
            ],
          ),
          const SizedBox(height: AppSpace.sm),
          Text(
            '按本学期修读计划统计：通过=已获学分，在读/未修按计划学分计入；'
            '顶部已修/要求学分以教务「学分完成情况」为准。',
            style: context.appType.labelSmall?.copyWith(
              color: cs.onSurfaceVariant,
              height: 1.4,
            ),
          ),
        ],
      ),
    );
  }
}

class _LegendItem extends StatelessWidget {
  const _LegendItem({
    required this.label,
    required this.value,
    required this.color,
  });

  final String label;
  final double value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: AppSpace.xs + 2),
        Text(
          '$label ${value.toStringAsFixed(1)}',
          style: context.appType.labelSmall?.copyWith(
            color: cs.onSurfaceVariant,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}

/// 挂科预警 / 修读学分缺口提示（无预警时隐藏）。
class _WarnCard extends StatelessWidget {
  const _WarnCard({required this.overview});

  final AcademicOverview overview;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final ink = context.ink;
    final msgs = <String>[];
    if (overview.failed > 0) msgs.add('有 ${overview.failed} 门课程未通过');
    final gap = overview.requireCredit - overview.earnedCredit;
    if (gap > 0.001) msgs.add('距最低修读要求还差 ${gap.toStringAsFixed(1)} 学分');
    if (msgs.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: AppSpace.md),
      child: AppCard(
        color: Color.alphaBlend(
          ink.danger.withValues(alpha: 0.06),
          cs.surfaceContainerLow,
        ),
        child: Row(
          children: [
            Icon(AppIcons.warningAmber, size: 18, color: ink.danger),
            const SizedBox(width: AppSpace.sm),
            Expanded(
              child: Text(
                msgs.join('；'),
                style: context.appType.bodySmall?.copyWith(
                  color: ink.danger,
                  height: 1.4,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CategoryCard extends StatelessWidget {
  const _CategoryCard({required this.category, required this.requireCredit});

  final AcademicCategory category;
  final double requireCredit;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final rate = requireCredit > 0
        ? (category.earnedCredit / requireCredit).clamp(0.0, 1.0)
        : 0.0;

    return AppOpenContainer(
      closedColor: appCardFill(context),
      openColor: cs.surface,
      middleColor: appCardFill(context),
      closedBuilder: (context, open) => RepaintBoundary(
        child: AppCard(
          onTap: open,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      category.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.appType.titleSmall,
                    ),
                  ),
                  const SizedBox(width: AppSpace.md),
                  Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: category.earnedCredit.toStringAsFixed(1),
                          style: context.appType.titleSmall?.copyWith(
                            color: cs.primary,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                        TextSpan(
                          text: ' / ${requireCredit.toStringAsFixed(1)} 学分',
                          style: context.appType.labelSmall?.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                    maxLines: 1,
                  ),
                ],
              ),
              const SizedBox(height: AppSpace.sm),
              ClipRRect(
                borderRadius: BorderRadius.circular(AppRadius.pill),
                child: LinearProgressIndicator(
                  value: rate,
                  minHeight: 5,
                  color: cs.primary,
                  backgroundColor: cs.surfaceContainerHighest,
                ),
              ),
              const SizedBox(height: AppSpace.sm),
              Row(
                children: [
                  Text(
                    '共 ${category.courses.length} 门课程',
                    style: context.appType.labelSmall?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                  const Spacer(),
                  Icon(
                    AppIcons.chevronRight,
                    size: 18,
                    color: cs.onSurfaceVariant,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
      openBuilder: (context, close) => AcademicCategoryPage(
        category: category,
        requireCredit: requireCredit,
        onClose: close,
      ),
    );
  }
}

class _AcademicSkeleton extends StatelessWidget {
  const _AcademicSkeleton();

  static const _cardRadius = BorderRadius.all(Radius.circular(AppRadius.card));

  @override
  Widget build(BuildContext context) {
    return ListView(
      primary: false,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(
        0,
        MediaQuery.paddingOf(context).top + AppSpace.sm,
        0,
        inkPagePadding(context).bottom,
      ),
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: AppSpace.sm),
          child: Center(
            child: Text(
              '正在加载学业数据…',
              style: InkTextStyles.caption.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
        const AppSkeleton(height: 210, borderRadius: _cardRadius),
        const SizedBox(height: AppSpace.md),
        const AppSkeleton(height: 128, borderRadius: _cardRadius),
        const SizedBox(height: AppSpace.xxl),
        const AppSkeleton(width: 96, height: 18),
        const SizedBox(height: AppSpace.sm),
        for (var i = 0; i < 4; i++) ...[
          const AppSkeleton(height: 108, borderRadius: _cardRadius),
          const SizedBox(height: AppSpace.sm),
        ],
      ],
    );
  }
}
