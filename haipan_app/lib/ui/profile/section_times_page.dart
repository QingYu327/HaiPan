import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/settings_provider.dart';
import '../../theme/ink_tokens.dart';
import '../../util/section_times.dart';
import '../widgets/app_icons.dart';
import '../widgets/ink_dialog.dart';
import '../widgets/ink_notice.dart';
import '../widgets/ink_page.dart';

/// 三级设置页：维护每一节的上课 / 下课时间。
///
/// 改动会同时作用于课表时间栏、上课提醒与桌面小组件。
class SectionTimesPage extends ConsumerWidget {
  const SectionTimesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(settingsProvider);
    final times = s.sectionTimes;
    return InkPageScaffold(
      showBack: true,
      title: '课程时间修改',
      children: [
        const InkSectionHeader(title: '节次时间'),
        InkCard(
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              for (var i = 0; i < times.length; i++) ...[
                _row(context, ref, times[i]),
                if (i != times.length - 1)
                  Container(
                    height: InkStroke.hairline,
                    margin: const EdgeInsets.only(left: 62),
                    color: context.ink.hairline,
                  ),
              ],
            ],
          ),
        ),
        const SizedBox(height: InkSpacing.s),
        Center(
          child: TextButton.icon(
            onPressed: () => _reset(context, ref),
            icon: const Icon(AppIcons.refresh, size: 17),
            label: const Text('恢复默认作息'),
          ),
        ),
        const SizedBox(height: InkSpacing.l),
      ],
    );
  }

  Widget _row(BuildContext context, WidgetRef ref, SectionTime t) {
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: InkSpacing.m,
        vertical: InkSpacing.s,
      ),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: context.scheme.primary.withValues(
                alpha: context.isDark ? 0.18 : 0.08,
              ),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              '${t.section}',
              style: context.tsBodyStrong.copyWith(
                color: context.scheme.primary,
              ),
            ),
          ),
          const SizedBox(width: InkSpacing.m),
          Expanded(
            child: _timeCell(
              context,
              label: '上课',
              value: t.isSet ? t.startLabel : '未设置',
              unset: !t.isSet,
              onTap: () => _pick(context, ref, t, true),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: InkSpacing.s),
            child: Icon(
              AppIcons.chevronRight,
              size: 14,
              color: context.ink.secondaryLabel,
            ),
          ),
          Expanded(
            child: _timeCell(
              context,
              label: '下课',
              value: t.isSet ? t.endLabel : '未设置',
              unset: !t.isSet,
              onTap: () => _pick(context, ref, t, false),
            ),
          ),
        ],
      ),
    );
  }

  Widget _timeCell(
    BuildContext context, {
    required String label,
    required String value,
    required bool unset,
    required VoidCallback onTap,
  }) {
    final cs = context.scheme;
    final valueColor = unset ? context.ink.secondaryLabel : cs.primary;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: unset
              ? context.ink.groupedBackground
              : cs.primary.withValues(alpha: context.isDark ? 0.18 : 0.08),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: context.tsCaption.copyWith(
                fontSize: 11,
                color: context.ink.secondaryLabel,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              value,
              style: context.tabular.copyWith(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: valueColor,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _pick(
    BuildContext context,
    WidgetRef ref,
    SectionTime t,
    bool start,
  ) async {
    final current = start ? t.startMinutes : t.endMinutes;
    final initial = current >= 0
        ? TimeOfDay(hour: current ~/ 60, minute: current % 60)
        : const TimeOfDay(hour: 8, minute: 0);
    final picked = await showTimePicker(
      context: context,
      initialTime: initial,
      helpText: '第 ${t.section} 节 ${start ? '上课' : '下课'}时间',
    );
    if (picked == null || !context.mounted) return;

    final minutes = picked.hour * 60 + picked.minute;
    var s = t.startMinutes;
    var e = t.endMinutes;
    if (start) {
      s = minutes;
      if (e < 0) e = (minutes + 45).clamp(0, 23 * 60 + 59).toInt();
    } else {
      e = minutes;
      if (s < 0) s = (minutes - 45).clamp(0, 23 * 60 + 59).toInt();
    }
    if (s < 0 || e <= s) {
      showInkToast(context, '下课时间需晚于上课时间', error: true);
      return;
    }

    final times = ref.read(settingsProvider).sectionTimes;
    final next = [
      for (final x in times)
        x.section == t.section ? SectionTime(t.section, s, e) : x,
    ];
    await ref.read(settingsProvider.notifier).setSectionTimes(next);
    if (context.mounted) {
      showInkToast(context, '第 ${t.section} 节时间已更新');
    }
  }

  Future<void> _reset(BuildContext context, WidgetRef ref) async {
    final ok = await showInkDialog(
      context,
      title: '恢复默认作息',
      message: '将把 1-10 节恢复为默认时间，11-12 节清空。',
      confirmText: '恢复',
      danger: true,
    );
    if (!ok || !context.mounted) return;
    await ref
        .read(settingsProvider.notifier)
        .setSectionTimes(kDefaultSectionTimes);
    if (context.mounted) showInkToast(context, '已恢复默认课程时间');
  }
}
