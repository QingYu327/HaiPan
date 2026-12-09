import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/jw_apis.dart';
import '../../debug/demo_data.dart';
import '../../design_system/design_system.dart';
import '../../models/models.dart';
import '../../providers/settings_provider.dart';
import '../../theme/ink_tokens.dart';
import '../widgets/app_icons.dart';
import '../widgets/ink_panel.dart';
import '../widgets/ink_stagger.dart';

/// 成绩构成详情页：由成绩卡片经 container transform 展开。
class GradeDetailPage extends ConsumerStatefulWidget {
  const GradeDetailPage({
    super.key,
    required this.grade,
    required this.onClose,
  });

  final Grade grade;
  final VoidCallback onClose;

  @override
  ConsumerState<GradeDetailPage> createState() => _GradeDetailPageState();
}

class _GradeDetailPageState extends ConsumerState<GradeDetailPage> {
  late Future<List<GradeComponent>> _future;
  bool _reveal = false;
  bool _scheduled = false;
  Timer? _revealTimer;

  @override
  void initState() {
    super.initState();
    _future = _fetch();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_scheduled) return;
    _scheduled = true;
    // 与修读类别页一致：先等 container transform 铺开，再让内容逐块入场，
    // 避免展开动画和入场动画抢同一帧。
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

  Future<List<GradeComponent>> _fetch({bool force = false}) {
    if (ref.read(settingsProvider).demoMode) {
      return Future.value(DemoData.gradeComponents(widget.grade));
    }
    return ref.read(gradeApiProvider).fetchDetails(widget.grade, force: force);
  }

  void _retry() => setState(() => _future = _fetch(force: true));

  @override
  Widget build(BuildContext context) {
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
        title: Text('成绩构成', style: context.appType.titleLarge),
      ),
      body: InkBackground(
        animate: false,
        child: !_reveal
            ? const SizedBox.expand()
            : ListView(
                padding: EdgeInsets.fromLTRB(
                  AppSpace.xl,
                  kToolbarHeight +
                      MediaQuery.paddingOf(context).top +
                      AppSpace.sm,
                  AppSpace.xl,
                  AppSpace.huge,
                ),
                children: [
                  InkStaggerIn(index: 0, child: _HeroCard(grade: widget.grade)),
                  const SizedBox(height: AppSpace.md),
                  InkStaggerIn(index: 1, child: _MetaCard(grade: widget.grade)),
                  const SizedBox(height: AppSpace.xxl),
                  InkStaggerIn(
                    index: 2,
                    child: Text('分项明细', style: context.appType.titleLarge),
                  ),
                  const SizedBox(height: AppSpace.sm),
                  InkStaggerIn(
                    index: 3,
                    child: _ComponentsSection(
                      future: _future,
                      grade: widget.grade,
                      onRetry: _retry,
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

class _HeroCard extends StatelessWidget {
  const _HeroCard({required this.grade});

  final Grade grade;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final onTint = scheme.onSurface;
    final secondary = scheme.onSurfaceVariant;
    final score = grade.cjNum;
    final scoreColor = score == null
        ? onTint
        : score >= 90
        ? context.ink.success
        : score >= 60
        ? scheme.primary
        : scheme.error;
    final sub = [
      if (grade.termLabel.isNotEmpty) grade.termLabel,
      if (grade.kcxzmc.isNotEmpty) grade.kcxzmc,
    ].join('，');

    return AppCard(
      padding: const EdgeInsets.fromLTRB(
        AppSpace.xl,
        AppSpace.xl,
        AppSpace.xl,
        AppSpace.lg,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            grade.kcmc,
            style: context.appType.titleLarge?.copyWith(color: onTint),
          ),
          if (sub.isNotEmpty) ...[
            const SizedBox(height: AppSpace.xs),
            Text(
              sub,
              style: context.appType.bodySmall?.copyWith(color: secondary),
            ),
          ],
          const SizedBox(height: AppSpace.lg),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (score == null)
                Text(
                  grade.cj.isEmpty ? '—' : grade.cj,
                  style: context.appType.displayLarge?.copyWith(
                    fontSize: 44,
                    height: 1,
                    color: onTint,
                  ),
                )
              else
                AppNumberTicker(
                  value: score,
                  decimals: score == score.roundToDouble() ? 0 : 1,
                  style: context.appType.displayLarge?.copyWith(
                    fontSize: 44,
                    height: 1,
                    color: scoreColor,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              // 等级制成绩（良好/优秀等）没有数字分，不附加「分」
              if (score != null) ...[
                const SizedBox(width: AppSpace.xs),
                Padding(
                  padding: const EdgeInsets.only(bottom: 5),
                  child: Text(
                    '分',
                    style: context.appType.bodyMedium?.copyWith(
                      color: secondary,
                    ),
                  ),
                ),
              ],
              const Spacer(),
              Text(
                grade.isPassed ? '已通过' : '未通过',
                style: context.appType.labelMedium?.copyWith(
                  color: grade.isPassed ? scoreColor : scheme.error,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MetaCard extends StatelessWidget {
  const _MetaCard({required this.grade});

  final Grade grade;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AppCard(
      padding: const EdgeInsets.fromLTRB(
        AppSpace.lg,
        AppSpace.lg,
        AppSpace.lg,
        AppSpace.lg,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              _MetaItem(label: '学分', value: grade.xf.isEmpty ? '—' : grade.xf),
              _MetaDivider(color: scheme.outlineVariant),
              _MetaItem(label: '绩点', value: grade.jd.isEmpty ? '—' : grade.jd),
            ],
          ),
          const SizedBox(height: AppSpace.md),
          Divider(
            height: 1,
            color: scheme.outlineVariant.withValues(alpha: 0.6),
          ),
          const SizedBox(height: AppSpace.md),
          // 课程类别名称可能较长，单独占一行放在学分/绩点下方，仍属同一卡片。
          _MetaLine(
            label: '课程类别',
            value: grade.kclbmc.isEmpty ? '—' : grade.kclbmc,
          ),
        ],
      ),
    );
  }
}

class _MetaLine extends StatelessWidget {
  const _MetaLine({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: context.appType.labelMedium?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(width: AppSpace.md),
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.right,
            style: context.appType.titleSmall?.copyWith(height: 1.3),
          ),
        ),
      ],
    );
  }
}

class _MetaItem extends StatelessWidget {
  const _MetaItem({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Expanded(
      child: Column(
        children: [
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: context.appType.titleMedium?.copyWith(height: 1.25),
          ),
          const SizedBox(height: AppSpace.xxs),
          Text(
            label,
            style: context.appType.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _MetaDivider extends StatelessWidget {
  const _MetaDivider({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(width: 1, height: 28, color: color.withValues(alpha: 0.6));
  }
}

class _ComponentsSection extends StatelessWidget {
  const _ComponentsSection({
    required this.future,
    required this.grade,
    required this.onRetry,
  });

  final Future<List<GradeComponent>> future;
  final Grade grade;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<GradeComponent>>(
      future: future,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const _DetailSkeleton();
        }
        if (snap.hasError) {
          return _ErrorCard(onRetry: onRetry);
        }
        final comps = (snap.data ?? [])
            .where((c) => !c.name.contains('总评'))
            .toList();
        if (comps.isEmpty) {
          return AppCard(
            child: Text(
              '暂无成绩构成明细',
              style: context.appType.bodyMedium?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          );
        }
        return AppCard(
          padding: const EdgeInsets.fromLTRB(
            AppSpace.lg,
            AppSpace.sm,
            AppSpace.lg,
            AppSpace.md,
          ),
          child: Column(
            children: [
              for (var i = 0; i < comps.length; i++)
                _ComponentRow(item: comps[i], showDivider: i > 0),
              Divider(
                height: AppSpace.xl,
                color: Theme.of(context).colorScheme.outlineVariant,
              ),
              _TotalRow(grade: grade),
            ],
          ),
        );
      },
    );
  }
}

class _ComponentRow extends StatelessWidget {
  const _ComponentRow({required this.item, required this.showDivider});

  final GradeComponent item;
  final bool showDivider;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final score = double.tryParse(item.score);
    final progress = score == null ? null : (score / 100).clamp(0.0, 1.0);
    return Column(
      children: [
        if (showDivider)
          Divider(height: AppSpace.lg, color: scheme.outlineVariant),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpace.sm),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(item.name, style: context.appType.titleSmall),
                        if (item.ratio.isNotEmpty) ...[
                          const SizedBox(width: AppSpace.sm),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: AppSpace.sm,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: scheme.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(
                                AppRadius.pill,
                              ),
                            ),
                            child: Text(
                              '占比 ${item.ratio}',
                              style: context.appType.labelSmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (progress != null) ...[
                      const SizedBox(height: AppSpace.sm),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(AppRadius.pill),
                        child: LinearProgressIndicator(
                          value: progress,
                          minHeight: 4,
                          color: scheme.primary,
                          backgroundColor: scheme.surfaceContainerHighest,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: AppSpace.lg),
              Text(
                item.score.isEmpty ? '—' : item.score,
                style: context.appType.titleLarge?.copyWith(
                  color: scheme.primary,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _TotalRow extends StatelessWidget {
  const _TotalRow({required this.grade});

  final Grade grade;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpace.lg,
        vertical: AppSpace.md,
      ),
      decoration: BoxDecoration(
        color: scheme.primaryContainer.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(AppRadius.control),
      ),
      child: Row(
        children: [
          Text('总评', style: context.appType.titleSmall),
          const Spacer(),
          Text(
            grade.cj.isEmpty ? '—' : grade.cj,
            style: context.appType.titleLarge?.copyWith(
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          if (grade.cjNum != null) ...[
            const SizedBox(width: AppSpace.xs),
            Text(
              '分',
              style: context.appType.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _ErrorCard extends StatelessWidget {
  const _ErrorCard({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AppCard(
      child: Column(
        children: [
          Icon(AppIcons.cloudOff, size: 36, color: scheme.onSurfaceVariant),
          const SizedBox(height: AppSpace.md),
          Text(
            '暂时无法获取成绩构成',
            textAlign: TextAlign.center,
            style: context.appType.bodyMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: AppSpace.md),
          AppButton(
            label: '重试',
            icon: Icons.refresh_rounded,
            variant: AppButtonVariant.outlined,
            onPressed: onRetry,
          ),
        ],
      ),
    );
  }
}

class _DetailSkeleton extends StatelessWidget {
  const _DetailSkeleton();

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpace.lg,
        vertical: AppSpace.md,
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpace.sm),
            child: Text(
              '正在加载分项成绩…',
              style: InkTextStyles.caption.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          for (var i = 0; i < 3; i++)
            Padding(
              padding: const EdgeInsets.only(
                top: AppSpace.sm,
                bottom: AppSpace.sm,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: const [
                        AppSkeleton(width: 96, height: 16),
                        SizedBox(height: AppSpace.sm),
                        AppSkeleton(height: 4),
                      ],
                    ),
                  ),
                  const SizedBox(width: AppSpace.lg),
                  const AppSkeleton(width: 40, height: 22),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
