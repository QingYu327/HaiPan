import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design_system/design_system.dart';
import '../../models/models.dart';
import '../../providers/data_providers.dart';
import '../../providers/session_provider.dart';
import '../../theme/ink_tokens.dart';
import '../widgets/app_icons.dart';
import '../widgets/common.dart';
import '../widgets/ink_notice.dart';
import '../widgets/ink_page.dart';
import '../widgets/ink_stagger.dart';
import 'grade_detail_page.dart';

class GradePage extends ConsumerWidget {
  const GradePage({super.key, this.embedded = false});

  /// 内嵌到「学业」分段页时不再自带头部与学期选择。
  final bool embedded;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final grades = ref.watch(gradesProvider);
    Future<void> refresh() => ref.read(gradesProvider.notifier).refresh();
    final body = grades.when(
      loading: () => const _GradeSkeleton(),
      error: (e, _) => InkRefresh(
        fill: true,
        onRefresh: refresh,
        child: ref.read(sessionProvider).browsing
            ? const GuestEmptyView()
            : RetryLoadView(onRetry: refresh),
      ),
      data: (data) {
        final (list, summary) = data;
        if (list.isEmpty) {
          // 考试还没加载完时先不回退，避免「成绩先回 0 条」抢跑换学期
          final examsEmpty =
              ref.watch(examsProvider).valueOrNull?.isEmpty ?? false;
          autoFallbackStudyTerm(
            ref,
            gradesEmpty: true,
            examsEmpty: examsEmpty,
            // 与考试页一致：自动换学期时给一条提示，避免被当成数据丢失
            onFallback: (from, to) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (!context.mounted) return;
                showInkToast(
                  context,
                  '${from.shortLabel} 暂无成绩与考试数据，已自动切到 ${to.shortLabel}',
                );
              });
            },
          );
          return InkRefresh(
            fill: true,
            onRefresh: refresh,
            child: const EmptyView('该学期暂无成绩'),
          );
        }
        resetAutoFallback('study');
        return InkRefresh(
          onRefresh: refresh,
          successMessage: '成绩已刷新，共 ${list.length} 门',
          child: ListView(
            primary: false,
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.fromLTRB(
              0,
              AppSpace.xs,
              0,
              inkPagePadding(context).bottom,
            ),
            children: [
              _SummaryCard(summary: summary),
              const SizedBox(height: AppSpace.md),
              _GradeAnalysisCard(grades: list),
              const SizedBox(height: AppSpace.xl),
              _SectionHeader(title: '课程明细', trailing: '共 ${list.length} 门'),
              const SizedBox(height: AppSpace.sm),
              for (final (i, g) in list.indexed)
                InkStaggerIn(
                  index: i,
                  child: _GradeCard(grade: g),
                ),
            ],
          ),
        );
      },
    );
    if (embedded) return body;
    return InkPageScaffold(
      title: '成绩',
      actions: [
        const TermPickerButton(scope: 'study'),
        const SizedBox(width: InkSpacing.xs),
      ],
      body: body,
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title, required this.trailing});

  final String title;
  final String trailing;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Text(title, style: context.appType.titleLarge),
        const Spacer(),
        Text(
          trailing,
          style: context.appType.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

/// 绩点结果卡：纯白卡片，主数字（学分绩点）用灰蓝强调。
class _SummaryCard extends StatelessWidget {
  const _SummaryCard({required this.summary});

  final GradeSummary summary;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final ink = context.ink;
    final valueColor = cs.onSurface;
    final labelColor = cs.onSurfaceVariant;

    return AppCard(
      padding: const EdgeInsets.fromLTRB(
        AppSpace.xl,
        AppSpace.xl,
        AppSpace.xl,
        AppSpace.lg,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '学分绩点',
                      style: context.appType.labelSmall?.copyWith(
                        color: labelColor,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: AppSpace.xxs),
                    AppNumberTicker(
                      value: summary.gpa,
                      decimals: 2,
                      style: context.appType.displayLarge?.copyWith(
                        fontSize: 38,
                        height: 1.05,
                        color: cs.primary,
                        letterSpacing: -0.8,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    '加权平均',
                    style: context.appType.labelSmall?.copyWith(
                      color: labelColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: AppSpace.xxs),
                  AppNumberTicker(
                    value: summary.weightedAvg,
                    decimals: 1,
                    style: context.appType.displaySmall?.copyWith(
                      fontSize: 24,
                      height: 1.1,
                      color: valueColor,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: AppSpace.lg),
          AppInset(
            padding: const EdgeInsets.symmetric(vertical: AppSpace.md),
            child: Row(
              children: [
                _Metric(
                  label: '获得学分',
                  value: summary.totalCredit,
                  decimals: 1,
                  color: valueColor,
                  labelColor: labelColor,
                ),
                Container(width: 1, height: 26, color: ink.hairline),
                _Metric(
                  label: '课程门数',
                  value: summary.courseCount,
                  decimals: 0,
                  color: valueColor,
                  labelColor: labelColor,
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpace.sm),
          Text(
            '学分绩点＝Σ(绩点×学分)÷Σ学分；加权平均＝Σ(成绩×学分)÷Σ学分，仅统计百分制成绩。',
            style: context.appType.labelSmall?.copyWith(
              color: labelColor.withValues(alpha: 0.8),
              height: 1.4,
            ),
          ),
        ],
      ),
    );
  }
}

class _Metric extends StatelessWidget {
  const _Metric({
    required this.label,
    required this.value,
    required this.decimals,
    required this.color,
    required this.labelColor,
  });

  final String label;
  final num value;
  final int decimals;
  final Color color;
  final Color labelColor;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          AppNumberTicker(
            value: value,
            decimals: decimals,
            style: context.appType.titleMedium?.copyWith(
              color: color,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(width: AppSpace.xs + 2),
          Text(
            label,
            style: context.appType.labelSmall?.copyWith(color: labelColor),
          ),
        ],
      ),
    );
  }
}

/// 分数分布直方图（<60 / 60-69 / 70-79 / 80-89 / 90+）。
class _GradeAnalysisCard extends StatelessWidget {
  const _GradeAnalysisCard({required this.grades});

  final List<Grade> grades;

  static const _labels = ['<60', '60-69', '70-79', '80-89', '90+'];

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final counts = List<int>.filled(_labels.length, 0);
    for (final g in grades) {
      final v = double.tryParse(g.cj);
      if (v == null) continue;
      if (v < 60) {
        counts[0]++;
      } else if (v < 70) {
        counts[1]++;
      } else if (v < 80) {
        counts[2]++;
      } else if (v < 90) {
        counts[3]++;
      } else {
        counts[4]++;
      }
    }
    var maxV = 1;
    var sum = 0;
    for (final n in counts) {
      if (n > maxV) maxV = n;
      sum += n;
    }
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(AppIcons.chartBar, size: 18, color: cs.primary),
              const SizedBox(width: AppSpace.sm),
              Text('分数分布', style: context.appType.titleSmall),
              const Spacer(),
              Text(
                '共 $sum 门',
                style: context.appType.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpace.md),
          SizedBox(
            height: 92,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (var i = 0; i < counts.length; i++)
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        Text(
                          '${counts[i]}',
                          style: context.appType.labelSmall?.copyWith(
                            fontSize: 10,
                            color: counts[i] > 0
                                ? cs.onSurfaceVariant
                                : cs.onSurfaceVariant.withValues(alpha: 0.38),
                          ),
                        ),
                        const SizedBox(height: AppSpace.xs),
                        Container(
                          height: counts[i] == 0 ? 4 : 40 * counts[i] / maxV,
                          width: 20,
                          decoration: BoxDecoration(
                            color: i == 0 ? cs.error : cs.primary,
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          _labels[i],
                          style: context.appType.labelSmall?.copyWith(
                            fontSize: 9.5,
                            color: cs.onSurfaceVariant.withValues(alpha: 0.7),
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
    );
  }
}

class _GradeCard extends ConsumerWidget {
  const _GradeCard({required this.grade});

  final Grade grade;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cs = Theme.of(context).colorScheme;
    final cj = grade.cjNum;
    // 及格线着色：>=90 绿 / 60-89 主色 / <60 朱砂 / 等级制（非数字）中性。
    final valueColor = cj == null
        ? cs.onSurface
        : cj >= 90
        ? context.ink.success
        : cj >= 60
        ? cs.primary
        : cs.error;
    final meta = [
      if (grade.termLabel.isNotEmpty) grade.termLabel,
      if (grade.xf.isNotEmpty) '${grade.xf} 学分',
      if (grade.jd.isNotEmpty) '绩点 ${grade.jd}',
    ].join('，');

    Widget content(VoidCallback? onTap) => AppCard(
      onTap: onTap,
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpace.lg,
        vertical: AppSpace.md,
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  grade.kcmc,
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
            grade.cj.isEmpty ? '—' : grade.cj,
            style: context.appType.titleLarge?.copyWith(
              fontSize: 21,
              color: valueColor,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          if (grade.canQueryDetail) ...[
            const SizedBox(width: AppSpace.xs),
            Icon(AppIcons.chevronRight, size: 18, color: cs.onSurfaceVariant),
          ],
        ],
      ),
    );

    final card = grade.canQueryDetail
        ? AppOpenContainer(
            closedColor: appCardFill(context),
            openColor: cs.surface,
            middleColor: appCardFill(context),
            closedBuilder: (context, open) => content(open),
            openBuilder: (context, close) =>
                GradeDetailPage(grade: grade, onClose: close),
          )
        : content(null);

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpace.sm),
      child: card,
    );
  }
}

class _GradeSkeleton extends StatelessWidget {
  const _GradeSkeleton();

  @override
  Widget build(BuildContext context) {
    return ListView(
      primary: false,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(
        0,
        AppSpace.xs,
        0,
        inkPagePadding(context).bottom,
      ),
      children: [
        const AppSkeleton(
          height: 152,
          borderRadius: BorderRadius.all(Radius.circular(AppRadius.card)),
        ),
        const SizedBox(height: AppSpace.md),
        const AppSkeleton(
          height: 140,
          borderRadius: BorderRadius.all(Radius.circular(AppRadius.card)),
        ),
        const SizedBox(height: AppSpace.xl),
        const AppSkeleton(width: 110, height: 20),
        const SizedBox(height: AppSpace.sm),
        for (var i = 0; i < 5; i++) ...[
          const AppSkeleton(
            height: 72,
            borderRadius: BorderRadius.all(Radius.circular(AppRadius.card)),
          ),
          const SizedBox(height: AppSpace.sm),
        ],
      ],
    );
  }
}
