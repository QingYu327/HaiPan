import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design_system/design_system.dart';
import '../../providers/settings_provider.dart';
import '../../theme/ink_tokens.dart';
import '../../util/lesson_notifier.dart';
import '../widgets/app_icons.dart';
import '../widgets/ink_notice.dart';
import '../widgets/ink_page.dart';

/// 生活设置：电费余额告警线与 APP 通知开关
class LifeSettingsPage extends ConsumerWidget {
  const LifeSettingsPage({super.key});

  static const _presets = <double>[10, 20, 30, 50, 100];

  static String _money(double v) =>
      v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(1);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(settingsProvider);
    final ctrl = ref.read(settingsProvider.notifier);
    final amount = s.elecAlertAmount;
    // 自定义金额不在预设档位时，额外补一个选中态按钮，避免看不到当前值。
    final presets = [..._presets, if (!_presets.contains(amount)) amount]
      ..sort();

    return InkPageScaffold(
      title: '生活设置',
      showBack: true,
      children: [
        const InkSectionHeader(title: '余额告警'),
        InkCard(
          padding: EdgeInsets.zero,
          child: InkSettingTile(
            title: '低余额提醒',
            subtitle: '余额低于告警线时，通过 APP 通知提醒一次',
            icon: AppIcons.alarm,
            iconTone: InkTone.info,
            trailing: AppSwitch(
              value: s.elecAlertEnabled,
              onChanged: (v) async {
                await ctrl.setElecAlertEnabled(v);
                if (!context.mounted) return;
                // 灵动岛反馈：原来切开关没有任何提示，用户不知道是否生效
                showInkNotice(
                  context,
                  v ? '已开启低余额提醒' : '已关闭低余额提醒',
                );
              },
            ),
            showDivider: false,
          ),
        ),
        const SizedBox(height: AppSpace.md),
        InkCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('告警线', style: context.tsBodyStrong),
              const SizedBox(height: AppSpace.xs),
              Text(
                s.elecAlertEnabled
                    ? '余额低于 ¥${_money(amount)} 时提醒一次'
                    : '已关闭通知，仅用警示颜色标记低余额',
                style: context.tsCaption,
              ),
              const SizedBox(height: AppSpace.md),
              Wrap(
                spacing: AppSpace.sm,
                runSpacing: AppSpace.sm,
                children: [
                  for (final v in presets)
                    AppButton(
                      label: '¥${_money(v)}',
                      variant: amount == v
                          ? AppButtonVariant.tonal
                          : AppButtonVariant.outlined,
                      onPressed: () async {
                        await ctrl.setElecAlertAmount(v);
                        if (!context.mounted) return;
                        showInkNotice(context, '告警线已设为 ¥${_money(v)}');
                      },
                    ),
                  AppButton(
                    label: '自定义',
                    variant: _presets.contains(amount)
                        ? AppButtonVariant.outlined
                        : AppButtonVariant.tonal,
                    onPressed: () => _editAmount(context, ctrl, amount),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpace.md),
        InkCard(
          padding: EdgeInsets.zero,
          child: InkSettingTile(
            title: '发送测试通知',
            subtitle: '确认系统通知权限与通道正常',
            icon: AppIcons.bolt,
            iconTone: InkTone.warning,
            onTap: () async {
              await LessonNotifier.notifyNow(
                id: 904,
                title: '海畔电费提醒测试',
                body: 'APP 通知通道正常',
                page: 3,
              );
              if (context.mounted) {
                showInkNotice(context, '已发送测试通知');
              }
            },
            showDivider: false,
          ),
        ),
      ],
    );
  }

  Future<void> _editAmount(
    BuildContext context,
    SettingsController ctrl,
    double current,
  ) async {
    var draft = _money(current);
    final value = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('自定义告警线'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('余额低于该金额时提醒一次，可填 1~999 元。', style: ctx.tsCaption),
            const SizedBox(height: AppSpace.md),
            TextFormField(
              initialValue: draft,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              inputFormatters: [
                TextInputFormatter.withFunction((old, next) {
                  if (next.text.isEmpty) return next;
                  final ok = RegExp(r'^\d{0,3}(\.\d?)?$').hasMatch(next.text);
                  return ok ? next : old;
                }),
              ],
              decoration: const InputDecoration(
                prefixText: '¥ ',
                hintText: '20',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              onChanged: (v) => draft = v,
              onFieldSubmitted: (v) =>
                  Navigator.of(ctx).pop(double.tryParse(v.trim())),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(ctx).pop(double.tryParse(draft.trim())),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (value == null) return;
    if (value < 1 || value > 999) {
      if (context.mounted) showInkNotice(context, '请输入 1~999 元之间的金额');
      return;
    }
    await ctrl.setElecAlertAmount(value);
    if (context.mounted) {
      showInkNotice(context, '告警线已改为 ¥${_money(value)}');
    }
  }
}
