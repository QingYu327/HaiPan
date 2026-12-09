import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design_system/design_system.dart';
import '../../models/models.dart';
import '../../providers/data_providers.dart';
import '../../providers/session_provider.dart';
import '../../theme/ink_tokens.dart';
import '../../util/app_log.dart';
import '../../util/lesson_notifier.dart';
import '../../util/notify_target.dart';
import '../../util/term_utils.dart';
import '../widgets/app_icons.dart';
import '../widgets/common.dart';
import '../widgets/ink_notice.dart';
import '../widgets/ink_page.dart';
import '../widgets/ink_stagger.dart';

class ExamPage extends ConsumerStatefulWidget {
  const ExamPage({super.key, this.embedded = false});

  /// 内嵌到「学业」分段页时不再自带头部与学期选择。
  final bool embedded;

  @override
  ConsumerState<ExamPage> createState() => _ExamPageState();
}

class _ExamPageState extends ConsumerState<ExamPage> {
  int? _handledNotifyId; // 已消费的通知目标，避免重复弹详情

  @override
  Widget build(BuildContext context) {
    final exams = ref.watch(examsProvider);
    final notify = ref.watch(notifyTargetProvider);
    Future<void> refresh() => ref.read(examsProvider.notifier).refresh();
    final body = exams.when(
      loading: () => const _ExamSkeleton(),
      error: (e, _) => InkRefresh(
        fill: true,
        onRefresh: refresh,
        child: ref.read(sessionProvider).browsing
            ? const GuestEmptyView()
            : RetryLoadView(onRetry: refresh),
      ),
      data: (list) {
        // 依据今天的考试排定时提醒（内部判空/时间）；
        // 仅当前学期生效，避免自动回退学期时清掉本学期提醒
        if (ref.watch(termProvider('study')) == TermUtils.currentTerm()) {
          LessonNotifier.scheduleExams(list);
        }
        _maybeOpenNotify(list, notify);
        if (list.isEmpty) {
          // 成绩还没加载完时先不回退，避免「考试先回 0 条」抢跑换学期
          final gradesEmpty =
              ref.watch(gradesProvider).valueOrNull?.$1.isEmpty ?? false;
          autoFallbackStudyTerm(
            ref,
            gradesEmpty: gradesEmpty,
            examsEmpty: true,
            // 自动换学期必须让用户看见，否则「数据空白 + 学期变了」很像丢数据
            onFallback: (from, to) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (!mounted) return;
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
            child: const EmptyView('该学期暂无考试安排'),
          );
        }
        resetAutoFallback('study');
        return InkRefresh(
          onRefresh: refresh,
          successMessage: '考试安排已刷新，共 ${list.length} 场',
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
              _NextExamCard(exam: _nextExam(list)),
              const SizedBox(height: AppSpace.xl),
              _SectionHeader(title: '考试安排', trailing: '共 ${list.length} 场'),
              const SizedBox(height: AppSpace.sm),
              for (final (i, e) in list.indexed)
                InkStaggerIn(
                  index: i,
                  child: _ExamCard(
                    exam: e,
                    onTap: () => showExamDetail(context, e),
                  ),
                ),
            ],
          ),
        );
      },
    );
    if (widget.embedded) return body;
    return InkPageScaffold(
      title: '考试',
      actions: [
        const TermPickerButton(scope: 'study'),
        const SizedBox(width: AppSpace.xs),
      ],
      body: body,
    );
  }

  /// 最近一场还没开考的考试；列表按时间升序，第一个未过期的就是最近一场。
  static Exam? _nextExam(List<Exam> list) {
    for (final e in list) {
      final days = e.daysLeft;
      if (days != null && days >= 0) return e;
    }
    return null;
  }

  /// 通知点击直达：定位到提醒对应的考试并弹出详情
  void _maybeOpenNotify(List<Exam> list, NotifyTarget? target) {
    if (target == null || !target.isExam) return;
    if (target.id == _handledNotifyId) return;
    _handledNotifyId = target.id;
    Exam? found;
    for (final e in list) {
      if (target.name.isNotEmpty && e.kcmc != target.name) continue;
      if (target.time.isNotEmpty && e.kssj != target.time) continue;
      found = e;
      break;
    }
    // 同名但时间字段格式不同（如只差括号）时放宽到课程名
    if (found == null && target.name.isNotEmpty) {
      for (final e in list) {
        if (e.kcmc == target.name) {
          found = e;
          break;
        }
      }
    }
    AppLog.d(
      '提醒诊断',
      '考试定位${found == null ? '未找到' : '成功：${found.kcmc}'}'
          '（${target.logText}）',
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(notifyTargetProvider.notifier).state = null;
      if (found != null) showExamDetail(context, found);
    });
  }
}

/// 顶部大卡：最近一场考试 + 大号倒计时。
/// 考试加载骨架：下一场考试大卡 + 考试列表卡，与数据页保持同一节奏。
class _ExamSkeleton extends StatelessWidget {
  const _ExamSkeleton();

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(AppRadius.card);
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
        Padding(
          padding: const EdgeInsets.only(bottom: AppSpace.sm),
          child: Center(
            child: Text(
              '正在加载考试…',
              style: InkTextStyles.caption.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
        AppSkeleton(height: 148, borderRadius: radius),
        const SizedBox(height: AppSpace.xl),
        const AppSkeleton(width: 96, height: 18),
        const SizedBox(height: AppSpace.sm),
        for (var i = 0; i < 4; i++) ...[
          AppSkeleton(height: 104, borderRadius: radius),
          const SizedBox(height: AppSpace.md),
        ],
      ],
    );
  }
}

class _NextExamCard extends StatelessWidget {
  const _NextExamCard({required this.exam});

  final Exam? exam;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final e = exam;
    final place = e == null
        ? ''
        : [e.cdxqmc, e.cdmc].where((s) => s.isNotEmpty).join('，');
    return AppCard(
      padding: const EdgeInsets.all(AppSpace.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '最近一场考试',
            style: context.appType.labelMedium?.copyWith(
              color: scheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: AppSpace.sm),
          if (e == null)
            Text(
              '暂无考试安排',
              style: context.appType.titleMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            )
          else ...[
            Text(
              e.kcmc,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: context.appType.titleLarge,
            ),
            const SizedBox(height: AppSpace.lg),
            _HeroCountdown(days: e.daysLeft),
            const SizedBox(height: AppSpace.lg),
            AppInset(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpace.md,
                vertical: AppSpace.md,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _InfoLine(
                    icon: AppIcons.time,
                    text: e.kssj.isEmpty ? '时间待公布' : e.kssj,
                  ),
                  if (place.isNotEmpty) ...[
                    const SizedBox(height: AppSpace.sm),
                    _InfoLine(icon: AppIcons.location, text: place),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _HeroCountdown extends StatelessWidget {
  const _HeroCountdown({required this.days});

  final int? days;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final d = days;
    if (d == null) {
      return Text(
        '时间待公布',
        style: context.appType.titleMedium?.copyWith(
          color: scheme.onSurfaceVariant,
        ),
      );
    }
    if (d < 0) {
      return Text(
        '已结束',
        style: context.appType.titleLarge?.copyWith(
          color: scheme.onSurfaceVariant,
        ),
      );
    }
    final tone = _countdownTone(context, d);
    if (d == 0) {
      return Text(
        '今天',
        style: context.appType.displayLarge?.copyWith(
          fontSize: 40,
          height: 1.05,
          color: tone,
        ),
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        AppNumberTicker(
          value: d,
          style: context.appType.displayLarge?.copyWith(
            fontSize: 40,
            height: 1.05,
            color: tone,
            letterSpacing: -1,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(width: AppSpace.xs),
        Padding(
          padding: const EdgeInsets.only(bottom: 5),
          child: Text(
            '天',
            style: context.appType.titleMedium?.copyWith(color: tone),
          ),
        ),
      ],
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

class _ExamCard extends StatelessWidget {
  const _ExamCard({required this.exam, required this.onTap});

  final Exam exam;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final days = exam.daysLeft;
    final ended = days != null && days < 0;
    final place = [exam.cdxqmc, exam.cdmc].where((s) => s.isNotEmpty).join('，');
    final tag = exam.ksfs.isNotEmpty
        ? exam.ksfs
        : (exam.ksmc.isNotEmpty ? exam.ksmc : '');

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpace.sm),
      child: Opacity(
        // 已结束的考试整卡置灰，弱化视觉优先级
        opacity: ended ? 0.55 : 1,
        child: AppCard(
          onTap: onTap,
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpace.lg,
            vertical: AppSpace.md,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(
                            exam.kcmc,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: context.appType.titleSmall,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpace.xs),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            exam.kssj.isEmpty ? '时间待公布' : exam.kssj,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: context.appType.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                        if (tag.isNotEmpty) ...[
                          const SizedBox(width: AppSpace.sm),
                          _FormTag(text: tag),
                        ],
                      ],
                    ),
                    if (place.isNotEmpty) ...[
                      const SizedBox(height: AppSpace.xxs),
                      Row(
                        children: [
                          Icon(
                            AppIcons.location,
                            size: 13,
                            color: scheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: AppSpace.xs),
                          Expanded(
                            child: Text(
                              place,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: context.appType.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: AppSpace.md),
              _DaysPill(days: days),
            ],
          ),
        ),
      ),
    );
  }
}

/// 考试形式小标签（闭卷 / 开卷 / 机考…）
class _FormTag extends StatelessWidget {
  const _FormTag({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: AppSpace.sm, vertical: 2),
      decoration: BoxDecoration(
        color: primary.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: context.appType.labelSmall?.copyWith(
          color: primary,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// 剩余天数胶囊：临期用语义色，已结束 / 未公布走中性。
class _DaysPill extends StatelessWidget {
  const _DaysPill({required this.days});

  final int? days;

  @override
  Widget build(BuildContext context) {
    final d = days;
    final tone = _countdownTone(context, d);
    final text = d == null
        ? '未公布'
        : d < 0
        ? '已结束'
        : d == 0
        ? '今天'
        : '剩 $d 天';
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpace.sm,
        vertical: AppSpace.xs,
      ),
      decoration: BoxDecoration(
        color: tone.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Text(
        text,
        style: context.appType.labelSmall?.copyWith(
          color: tone,
          fontWeight: FontWeight.w600,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
  }
}

class _InfoLine extends StatelessWidget {
  const _InfoLine({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Icon(icon, size: 16, color: scheme.onSurfaceVariant),
        const SizedBox(width: AppSpace.sm),
        Expanded(
          child: Text(
            text,
            style: context.appType.bodyMedium?.copyWith(
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }
}

/// 考试详情底部抽屉（点击考试卡或通知直达时复用）
Future<void> showExamDetail(BuildContext context, Exam exam) {
  final days = exam.daysLeft;
  final place = [exam.cdxqmc, exam.cdmc].where((s) => s.isNotEmpty).join('，');
  // 高度贴合内容：字段少时不会在下方留一大块空白。
  return showFitSheet<void>(
    context: context,
    title: exam.kcmc,
    builder: (context) => Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpace.xl,
        AppSpace.sm,
        AppSpace.xl,
        AppSpace.lg,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _SheetRow(label: '时间', value: exam.kssj.isEmpty ? '待公布' : exam.kssj),
          if (place.isNotEmpty) _SheetRow(label: '地点', value: place),
          if (exam.ksfs.isNotEmpty) _SheetRow(label: '考试方式', value: exam.ksfs),
          _SheetRow(
            label: '剩余天数',
            trailing: _DaysPill(days: days),
            divider: false,
          ),
        ],
      ),
    ),
  );
}

class _SheetRow extends StatelessWidget {
  const _SheetRow({
    required this.label,
    this.value,
    this.trailing,
    this.divider = true,
  });

  final String label;
  final String? value;
  final Widget? trailing;
  final bool divider;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final content = value == null
        ? trailing
        : Text(
            value!,
            textAlign: TextAlign.end,
            style: context.appType.bodyMedium?.copyWith(
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          );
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
                child: Align(
                  alignment: Alignment.centerRight,
                  child: content ?? const SizedBox.shrink(),
                ),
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
}

/// 剩余天数配色：一周内危险，一个月内警示，其余用主色。
Color _countdownTone(BuildContext context, int? days) {
  final scheme = Theme.of(context).colorScheme;
  if (days == null || days < 0) return scheme.onSurfaceVariant;
  if (days <= 7) return context.ink.danger;
  if (days <= 30) return context.ink.warning;
  return scheme.primary;
}
