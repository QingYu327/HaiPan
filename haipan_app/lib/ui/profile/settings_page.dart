import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/settings_provider.dart';
import '../../theme/image_palette.dart';
import '../../theme/ink_page_transition.dart';
import '../../theme/ink_tokens.dart';
import '../../theme/theme_presets.dart';
import '../../theme/theme_reveal.dart';
import '../../util/app_log.dart';
import '../../util/lesson_notifier.dart';
import '../../util/storage_usage.dart';
import '../../util/term_utils.dart';
import '../widgets/app_icons.dart';
import '../widgets/ink_dialog.dart';
import '../widgets/ink_notice.dart';
import '../widgets/ink_page.dart';
import '../widgets/permission_prompt.dart';
import 'section_times_page.dart';
import 'storage_page.dart';

class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  // 滑条拖动中的临时值：拖动过程仅更新本地 UI，松手再真正生效，避免即时排程卡顿
  double? _dragFont;
  int? _dragRemind;
  int? _dragExam;
  double? _dragBgBlur;

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(settingsProvider);
    return InkPageScaffold(
      showBack: true,
      title: '设置',
      children: [
        const InkSectionHeader(title: '账号与安全'),
        _securitySection(context, ref, s),
        const InkSectionHeader(title: '外观'),
        _themeCard(context, ref, s),
        const SizedBox(height: InkSpacing.m),
        _fontCard(context, ref, s),
        const SizedBox(height: InkSpacing.m),
        _widgetCard(context, ref, s),
        const InkSectionHeader(title: '背景'),
        _backgroundSection(context, ref, s),
        const InkSectionHeader(title: '提醒'),
        _remindSection(context, ref, s),
        const InkSectionHeader(title: '课表'),
        InkCard(
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              _semesterStartRow(context, ref),
              InkSettingTile(
                title: '课程时间修改',
                icon: AppIcons.time,
                iconTone: InkTone.info,
                trailing: Text(
                  '编辑',
                  style: context.tsBodyStrong.copyWith(
                    color: context.scheme.primary,
                  ),
                ),
                onTap: () => Navigator.push(
                  context,
                  InkPageRoute(builder: (_) => const SectionTimesPage()),
                ),
                showDivider: false,
              ),
            ],
          ),
        ),
        const InkSectionHeader(title: '清理与维护'),
        InkCard(
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              const _StorageSection(),
              InkSettingTile(
                title: '错误修复',
                icon: AppIcons.repair,
                iconTone: InkTone.info,
                onTap: () => _factoryReset(context),
                showDivider: false,
              ),
            ],
          ),
        ),
        const SizedBox(height: InkSpacing.l),
      ],
    );
  }

  /// 明暗模式：三张圆角卡片，选中项强调色描边 + 浅色底
  Widget _themeCard(BuildContext context, WidgetRef ref, AppSettings s) {
    return InkCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('明暗模式', style: context.tsBodyStrong),
          const SizedBox(height: InkSpacing.m),
          Row(
            children: [
              _themeOption(
                context,
                ref,
                s,
                ThemeMode.system,
                '跟随系统',
                Icons.brightness_auto_rounded,
              ),
              const SizedBox(width: InkSpacing.s),
              _themeOption(
                context,
                ref,
                s,
                ThemeMode.light,
                '浅色',
                Icons.light_mode_rounded,
              ),
              const SizedBox(width: InkSpacing.s),
              _themeOption(
                context,
                ref,
                s,
                ThemeMode.dark,
                '深色',
                Icons.dark_mode_rounded,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _themeOption(
    BuildContext context,
    WidgetRef ref,
    AppSettings s,
    ThemeMode mode,
    String label,
    IconData icon,
  ) {
    final cs = context.scheme;
    final ink = context.ink;
    final selected = s.themeMode == mode;
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: selected
            ? null
            : (details) async {
                final name = switch (mode) {
                  ThemeMode.light => '浅色',
                  ThemeMode.dark => '深色',
                  _ => '跟随系统',
                };
                final target = switch (mode) {
                  ThemeMode.light => Brightness.light,
                  ThemeMode.dark => Brightness.dark,
                  _ => MediaQuery.platformBrightnessOf(context),
                };
                // 明暗没有实际变化（如深色下选了跟随系统）就不做圆形揭示。
                if (target == Theme.of(context).brightness) {
                  await ref.read(settingsProvider.notifier).setThemeMode(mode);
                } else {
                  await ThemeRevealHost.reveal(
                    details.globalPosition,
                    () =>
                        ref.read(settingsProvider.notifier).setThemeMode(mode),
                  );
                }
                if (!context.mounted) return;
                showInkToast(context, '外观已改为 $name');
              },
        child: AnimatedContainer(
          duration: InkMotion.fast,
          padding: const EdgeInsets.symmetric(vertical: 12),
          decoration: BoxDecoration(
            color: selected
                ? cs.primary.withValues(alpha: 0.10)
                : ink.groupedBackground,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected ? cs.primary : Colors.transparent,
              width: 1.4,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 20,
                color: selected ? cs.primary : ink.secondaryLabel,
              ),
              const SizedBox(height: 6),
              Text(
                label,
                style: InkTextStyles.label.copyWith(
                  color: selected ? cs.primary : ink.secondaryLabel,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 字体大小：拖动过程只更新本地显示，松手生效
  Widget _fontCard(BuildContext context, WidgetRef ref, AppSettings s) {
    final cs = context.scheme;
    return InkCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('字体大小', style: context.tsBodyStrong),
              const Spacer(),
              Text(
                '${(_dragFont ?? s.fontSizeScale).toStringAsFixed(2)}×',
                style: context.tsBodyStrong.copyWith(color: cs.primary),
              ),
            ],
          ),
          const SizedBox(height: InkSpacing.s),
          Slider(
            value: (_dragFont ?? s.fontSizeScale).clamp(0.8, 1.4),
            min: 0.8,
            max: 1.4,
            divisions: 12,
            label: '${(_dragFont ?? s.fontSizeScale).toStringAsFixed(2)}×',
            onChanged: (v) => setState(() => _dragFont = v),
            onChangeEnd: (v) {
              _dragFont = null;
              final n = ref.read(settingsProvider.notifier);
              n.setFontSize(v);
              if (mounted) {
                showInkToast(context, '字体大小已设为 ${v.toStringAsFixed(2)}×');
              }
            },
          ),
          Row(
            children: [
              Expanded(child: Text('小', style: context.tsCaption)),
              Expanded(
                child: Text(
                  '标准',
                  textAlign: TextAlign.center,
                  style: context.tsCaption,
                ),
              ),
              Expanded(
                child: Text(
                  '大',
                  textAlign: TextAlign.end,
                  style: context.tsCaption,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 小组件外观：实底卡片跟随系统深浅色，圆角与底色透明度可调
  Widget _widgetCard(BuildContext context, WidgetRef ref, AppSettings s) {
    return InkCard(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              InkSpacing.l,
              InkSpacing.l,
              InkSpacing.l,
              InkSpacing.s,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('小组件外观', style: context.tsBodyStrong),
                const SizedBox(height: InkSpacing.m),
                Row(
                  children: [
                    Text('圆角', style: context.tsBody),
                    const Spacer(),
                    _WidgetRadiusField(
                      value: s.widgetRadius,
                      onCommit: (v) {
                        ref.read(settingsProvider.notifier).setWidgetRadius(v);
                        showInkToast(context, '小组件圆角已设为 $v dp');
                      },
                    ),
                  ],
                ),
                const SizedBox(height: InkSpacing.s),
                // 圆角与不透明度是两件事：中间加一条发丝线分区，
                // 让「形状」和「底色透明度」不再挤成一团。
                Divider(
                  height: InkSpacing.l,
                  thickness: InkStroke.hairline,
                  color: context.ink.hairline,
                ),
                _WidgetOpacitySlider(initial: s.widgetOpacity),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _securitySection(BuildContext context, WidgetRef ref, AppSettings s) {
    return InkCard(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          InkSettingTile(
            title: '自动登录',
            subtitle: '会话失效时用本机加密凭据自动续登',
            icon: AppIcons.lock,
            iconTone: InkTone.info,
            trailing: Switch(
              value: s.autoLogin,
              onChanged: (v) => _toggleAutoLogin(context, ref, v),
            ),
            showDivider: false,
          ),
        ],
      ),
    );
  }

  Future<void> _toggleAutoLogin(
    BuildContext context,
    WidgetRef ref,
    bool on,
  ) async {
    final notifier = ref.read(settingsProvider.notifier);
    if (!on) {
      await notifier.setAutoLogin(false);
      if (context.mounted) {
        showInkToast(context, '已关闭自动登录，并删除本机保存的密码');
      }
      return;
    }
    final ok = await showInkDialog(
      context,
      title: '开启自动登录？',
      message:
          '开启后，账号和密码会用系统加密存储（Android Keystore）保存在本机，'
          '仅用于会话失效时自动续登。\n\n'
          '请注意：\n'
          '• 共用设备或手机可能借给他人时，不建议开启；\n'
          '• 学校要求验证码或多因子认证时，仍需手动登录；\n'
          '• 卸载 App 或清除应用数据会一并删除已保存的凭据；\n'
          '• 关闭开关会立即删除本机保存的密码。',
      confirmText: '同意并开启',
      danger: true,
      width: 320,
      messageAlign: TextAlign.start,
    );
    if (!ok) return;
    await notifier.setAutoLogin(true);
    if (context.mounted) {
      showInkToast(context, '已开启自动登录，下次手动登录后开始保存凭据');
    }
  }

  /// 当前学期开学日（用于校准周数）：手动设置优先，其次教务校历同步值
  Widget _semesterStartRow(BuildContext context, WidgetRef ref) {
    final term = TermUtils.currentTerm();
    final override = ref.watch(settingsProvider).semesterStart;
    final synced = TermUtils.syncedStart(term);
    final start = override ?? synced;
    final txt = start == null
        ? '系统估算（${term.xqm == "3" ? "9月" : "3月"}）'
        : '${start.year}-${start.month.toString().padLeft(2, "0")}-${start.day.toString().padLeft(2, "0")}'
              '${override == null ? '（校历）' : ''}';
    return InkSettingTile(
      title: '开学周起始日期',
      icon: AppIcons.week,
      iconTone: InkTone.info,
      trailing: Text(
        txt,
        style: context.tsBodyStrong.copyWith(color: context.scheme.primary),
      ),
      onTap: () => _pickSemesterStart(context, ref, start),
      showDivider: true,
    );
  }

  Future<void> _pickSemesterStart(
    BuildContext context,
    WidgetRef ref,
    DateTime? current,
  ) async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: current ?? now,
      firstDate: DateTime(now.year - 1, 8, 1),
      lastDate: now.add(const Duration(days: 60)),
      helpText: '选择当前学期开学日',
    );
    if (picked == null) return;
    await ref.read(settingsProvider.notifier).setSemesterStart(picked);
    if (context.mounted) showInkToast(context, '已设置开学日，周数将按此校准');
  }

  // 滑条之外的精确输入：点右侧“X 分钟”弹数字框，确认后按上下限收敛
  Future<void> _askMinutes({
    required String title,
    required int current,
    required int min,
    required int max,
    required ValueChanged<int> onSet,
  }) async {
    var input = '$current';
    void submit(BuildContext dialogContext) {
      final v = int.tryParse(input.trim());
      if (v == null) {
        showInkToast(dialogContext, '请输入数字');
        return;
      }
      Navigator.pop(dialogContext, v.clamp(min, max));
    }

    final result = await showDialog<int>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: TextFormField(
          initialValue: input,
          autofocus: true,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: InputDecoration(
            suffixText: '分钟',
            hintText: '$min - $max',
          ),
          onChanged: (v) => input = v,
          onFieldSubmitted: (_) => submit(dialogContext),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => submit(dialogContext),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    if (result == null || !mounted) return;
    onSet(result);
    showInkToast(context, '$title已改为 $result 分钟');
  }

  Widget _remindSection(BuildContext context, WidgetRef ref, AppSettings s) {
    final cs = context.scheme;
    return InkCard(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          InkSettingTile(
            title: '上课与考试提醒',
            icon: AppIcons.alarm,
            iconTone: InkTone.info,
            trailing: Switch(
              // 一个开关统管两类提醒：任一类开着即视为开
              value: s.remindEnabled || s.examRemindEnabled,
              onChanged: (v) {
                if (v) LessonNotifier.requestPerm();
                final n = ref.read(settingsProvider.notifier);
                n.setRemindEnabled(v);
                n.setExamRemindEnabled(v);
                showInkToast(context, v ? '已开启提醒' : '已关闭提醒');
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              InkSpacing.l,
              InkSpacing.s,
              InkSpacing.l,
              InkSpacing.m,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text('上课提前提醒', style: context.tsBody),
                    const Spacer(),
                    InkWell(
                      onTap: () => _askMinutes(
                        title: '上课提前提醒',
                        current: _dragRemind ?? s.remindMinutes,
                        min: 5,
                        max: 60,
                        onSet: (mins) => ref
                            .read(settingsProvider.notifier)
                            .setRemindMinutes(mins),
                      ),
                      borderRadius: BorderRadius.circular(8),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '${_dragRemind ?? s.remindMinutes} 分钟',
                              style: context.tsBodyStrong.copyWith(
                                color: cs.primary,
                              ),
                            ),
                            const SizedBox(width: 3),
                            Icon(
                              Icons.edit_outlined,
                              size: 14,
                              color: cs.primary,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                Row(
                  children: [
                    Text('5', style: context.tsCaption),
                    Expanded(
                      child: Slider(
                        value: (_dragRemind ?? s.remindMinutes).toDouble(),
                        min: 5,
                        max: 60,
                        divisions: 11,
                        label: '${_dragRemind ?? s.remindMinutes}',
                        // 拖动只更新本地显示，松手才真正生效，避免即时重置提醒造成卡顿
                        onChanged: (v) =>
                            setState(() => _dragRemind = v.round()),
                        onChangeEnd: (v) {
                          final mins = v.round();
                          _dragRemind = null;
                          ref
                              .read(settingsProvider.notifier)
                              .setRemindMinutes(mins);
                          if (mounted) {
                            showInkToast(context, '上课提前提醒已改为 $mins 分钟');
                          }
                        },
                      ),
                    ),
                    Text('60', style: context.tsCaption),
                  ],
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              InkSpacing.l,
              0,
              InkSpacing.l,
              InkSpacing.m,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text('考试提前提醒', style: context.tsBody),
                    const Spacer(),
                    InkWell(
                      onTap: () => _askMinutes(
                        title: '考试提前提醒',
                        current: _dragExam ?? s.examRemindMinutes,
                        min: 5,
                        max: 120,
                        onSet: (mins) => ref
                            .read(settingsProvider.notifier)
                            .setExamRemindMinutes(mins),
                      ),
                      borderRadius: BorderRadius.circular(8),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '${_dragExam ?? s.examRemindMinutes} 分钟',
                              style: context.tsBodyStrong.copyWith(
                                color: cs.primary,
                              ),
                            ),
                            const SizedBox(width: 3),
                            Icon(
                              Icons.edit_outlined,
                              size: 14,
                              color: cs.primary,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                Row(
                  children: [
                    Text('5', style: context.tsCaption),
                    Expanded(
                      child: Slider(
                        value: (_dragExam ?? s.examRemindMinutes).toDouble(),
                        min: 5,
                        max: 120,
                        divisions: 23,
                        label: '${_dragExam ?? s.examRemindMinutes}',
                        onChanged: (v) => setState(() => _dragExam = v.round()),
                        onChangeEnd: (v) {
                          final mins = v.round();
                          _dragExam = null;
                          ref
                              .read(settingsProvider.notifier)
                              .setExamRemindMinutes(mins);
                          if (mounted) {
                            showInkToast(context, '考试提前提醒已改为 $mins 分钟');
                          }
                        },
                      ),
                    ),
                    Text('120', style: context.tsCaption),
                  ],
                ),
              ],
            ),
          ),
          // 权限被跳过/误关时可以在这里重新走一遍一键授权
          InkSettingTile(
            title: '权限与后台运行',
            icon: AppIcons.shieldCheck,
            iconTone: InkTone.info,
            trailing: Text(
              '去授权',
              style: context.tsBodyStrong.copyWith(color: cs.primary),
            ),
            onTap: () => showPermissionPrompt(context),
            showDivider: false,
          ),
        ],
      ),
    );
  }

  /// 全部背景入口收成一排小框：默认 + 内置主题 + 用户图片。
  /// 图片不再平铺成三列网格，点小框弹全屏画廊，添加 / 删除都在画廊里完成。
  Widget _backgroundSection(
    BuildContext context,
    WidgetRef ref,
    AppSettings s,
  ) {
    final presetId = s.backgroundStyle == 'theme' ? s.backgroundPreset : '';
    final showBlur =
        s.backgroundStyle == 'image' || s.backgroundStyle == 'theme';
    return InkCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('背景风格', style: context.tsBodyStrong),
          const SizedBox(height: InkSpacing.m),
          Wrap(
            spacing: InkSpacing.s,
            runSpacing: InkSpacing.s,
            children: [
              _bgTile(
                context,
                selected: s.backgroundStyle == 'ink',
                label: '默认',
                onTap: () => _chooseStyle(ref, 'ink', '默认'),
                preview: ColoredBox(color: context.scheme.surface),
              ),
              for (final preset in kThemePresets)
                _bgTile(
                  context,
                  selected: presetId == preset.id,
                  label: preset.name,
                  onTap: () => _choosePreset(ref, preset),
                  preview: Image.asset(
                    preset.asset,
                    cacheWidth: 200,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) =>
                        ColoredBox(color: context.ink.groupedBackground),
                  ),
                ),
              _bgTile(
                context,
                selected: s.backgroundStyle == 'image',
                label: '图片',
                badge: s.backgroundImages.length > 1
                    ? '${s.backgroundImages.length}'
                    : null,
                onTap: () => _openImageEntry(ref, s),
                preview: _imageEntryPreview(context, s),
              ),
            ],
          ),
          if (s.backgroundStyle == 'image') ...[
            const SizedBox(height: InkSpacing.m),
            Row(
              children: [
                Expanded(child: Text('背景取色', style: context.tsBody)),
                Switch(
                  value: s.dynamicColor,
                  onChanged: (v) {
                    ref.read(settingsProvider.notifier).setDynamicColor(v);
                    AppLog.d('设置', '背景取色 ${v ? '开' : '关'}');
                    showInkToast(context, !v ? '已恢复内置配色' : '已从背景图提取主题色');
                  },
                ),
              ],
            ),
          ],
          if (showBlur) ...[
            const SizedBox(height: InkSpacing.s),
            Row(
              children: [
                Text('模糊', style: context.tsBody),
                Expanded(
                  child: Slider(
                    value: _dragBgBlur ?? s.backgroundBlur.clamp(0, 24),
                    min: 0,
                    max: 24,
                    divisions: 12,
                    label: (_dragBgBlur ?? s.backgroundBlur).toStringAsFixed(0),
                    onChanged: (v) => setState(() => _dragBgBlur = v),
                    onChangeEnd: (v) {
                      setState(() => _dragBgBlur = null);
                      ref.read(settingsProvider.notifier).setBackgroundBlur(v);
                      AppLog.d('设置', '背景模糊调整为 ${v.toStringAsFixed(0)}');
                      showInkToast(context, '背景模糊已调整');
                    },
                  ),
                ),
                Text(
                  (_dragBgBlur ?? s.backgroundBlur).toStringAsFixed(0),
                  style: context.tsCaption,
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _chooseStyle(WidgetRef ref, String style, String label) async {
    await ref.read(settingsProvider.notifier).setBackgroundStyle(style);
    if (!mounted) return;
    showInkToast(context, '背景已切换为「$label」');
  }

  Future<void> _choosePreset(WidgetRef ref, ThemePreset preset) async {
    await ref.read(settingsProvider.notifier).setThemePreset(preset);
    if (!mounted) return;
    showInkToast(context, '已应用主题「${preset.name}」');
  }

  /// 图片小框：有图就用当前/最近一张做缩略，没有则显示调色盘提示。
  Widget _imageEntryPreview(BuildContext context, AppSettings s) {
    final path = s.backgroundImage.isNotEmpty
        ? s.backgroundImage
        : (s.backgroundImages.isEmpty ? '' : s.backgroundImages.first);
    if (path.isEmpty) {
      return ColoredBox(
        color: context.ink.groupedBackground,
        child: Icon(
          AppIcons.palette,
          size: 17,
          color: context.ink.secondaryLabel,
        ),
      );
    }
    return Image.file(
      File(path),
      cacheWidth: 200,
      fit: BoxFit.cover,
      errorBuilder: (_, _, _) => ColoredBox(
        color: context.ink.groupedBackground,
        child: Icon(
          AppIcons.palette,
          size: 17,
          color: context.ink.secondaryLabel,
        ),
      ),
    );
  }

  Widget _bgTile(
    BuildContext context, {
    required bool selected,
    required String label,
    required Widget preview,
    required VoidCallback onTap,
    String? badge,
  }) {
    final cs = context.scheme;
    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AnimatedContainer(
            duration: InkMotion.fast,
            width: 54,
            height: 44,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: selected ? cs.primary : context.ink.hairline,
                width: selected ? 2.2 : InkStroke.hairline,
              ),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  preview,
                  if (badge != null)
                    Positioned(
                      top: 2,
                      right: 2,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        height: 14,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.55),
                          borderRadius: BorderRadius.circular(7),
                        ),
                        child: Text(
                          badge,
                          style: const TextStyle(
                            fontSize: 9,
                            height: 1,
                            fontWeight: FontWeight.w600,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: InkSpacing.xs),
          SizedBox(
            width: 54,
            child: Text(
              label,
              maxLines: 1,
              softWrap: false,
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              style: InkTextStyles.label.copyWith(
                fontSize: 10.5,
                color: selected ? cs.primary : context.ink.secondaryLabel,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 点「图片」小框：没有图就直接拉起系统选择器，有图则弹全屏画廊。
  Future<void> _openImageEntry(WidgetRef ref, AppSettings s) async {
    final images = ref.read(settingsProvider).backgroundImages;
    if (images.isEmpty) {
      await _pickLocalImages(ref);
      return;
    }
    final st = ref.read(settingsProvider);
    final start = st.backgroundStyle == 'image'
        ? images.indexOf(st.backgroundImage)
        : 0;
    await _openWallpaperPicker(ref, start < 0 ? 0 : start);
  }

  /// 壁纸画廊：点缩略图展开，左右滑动预览，确认后才真正切换。
  Future<void> _openWallpaperPicker(WidgetRef ref, int initialIndex) async {
    final s = ref.read(settingsProvider);
    if (s.backgroundImages.isEmpty) return;
    final picked = await showGeneralDialog<String>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '选择壁纸',
      barrierColor: Colors.black.withValues(alpha: 0.66),
      transitionDuration: InkMotion.normal,
      pageBuilder: (_, _, _) => _WallpaperPicker(
        initialIndex: initialIndex,
        currentPath: s.backgroundImage,
      ),
      transitionBuilder: (_, anim, _, child) => FadeTransition(
        opacity: CurvedAnimation(parent: anim, curve: InkMotion.standard),
        child: child,
      ),
    );
    if (picked == null || !mounted) return;
    // 必须同时是「图片背景」且路径相同才算正在使用。
    // 之前只比路径：用着内置背景时，导入过的那张图被当成正在使用，
    // 点了只会提示「正在使用这张背景」而切不过去。
    final cur = ref.read(settingsProvider);
    if (cur.backgroundStyle == 'image' && picked == cur.backgroundImage) {
      showInkToast(context, '正在使用这张背景');
      return;
    }
    if (!await _confirmDarkWallpaper(picked)) return;
    await ref.read(settingsProvider.notifier).selectBackgroundImage(picked);
    if (!mounted) return;
    showInkToast(context, '已切换背景');
  }

  /// 深色壁纸会触发深色文字处理：应用前明确告知，用户确认后再切换。
  Future<bool> _confirmDarkWallpaper(String path) async {
    final sample = await imageSampleFor(path);
    if (!mounted || sample == null || sample.luminance >= 0.35) return true;
    return showInkDialog(
      context,
      title: '深色壁纸',
      message: '壁纸偏暗，App 会自动改用浅色文字和暗色蒙层，无法保持纯浅色。',
      confirmText: '继续使用',
    );
  }

  static const MethodChannel _pickChannel = MethodChannel(
    'cn.gdou.xiuhong/pick',
  );

  static const MethodChannel _appChannel = MethodChannel('cn.gdou.xiuhong/app');

  /// 从相册选择本地图片（支持多选），原生侧会压缩并复制到应用私有目录。
  Future<void> _pickLocalImages(WidgetRef ref) async {
    if (ref.read(settingsProvider).backgroundImages.length >=
        SettingsController.maxBackgroundImages) {
      showInkToast(
        context,
        '最多保存 ${SettingsController.maxBackgroundImages} 张背景，请先移除一些',
      );
      return;
    }
    try {
      final res = await _pickChannel.invokeMethod<dynamic>('pickImage');
      final paths = _decodePickResult(res);
      if (paths.isEmpty) return;
      // 导入即应用首张：先让用户知晓深色壁纸会切到深色文字处理
      if (!await _confirmDarkWallpaper(paths.first)) return;
      final n = await ref
          .read(settingsProvider.notifier)
          .addBackgroundImages(paths);
      if (!mounted) return;
      if (n <= 0) {
        showInkToast(context, '背景数量已达上限', error: true);
        return;
      }
      showInkToast(context, n == 1 ? '已添加并应用背景' : '已添加 $n 张背景');
    } catch (e) {
      AppLog.e('设置', '选择背景图片失败：${AppLog.brief(e)}');
      if (!mounted) return;
      showInkToast(context, '选择图片失败：$e', error: true);
    }
  }

  /// 原生返回单选 String 或多选 List，这里统一成路径列表并去空。
  static List<String> _decodePickResult(dynamic res) {
    final out = <String>[];
    if (res is String) {
      if (res.trim().isNotEmpty) out.add(res.trim());
    } else if (res is List) {
      for (final v in res) {
        if (v is String && v.trim().isNotEmpty) out.add(v.trim());
      }
    }
    return out;
  }

  /// 错误修复：清空应用内置数据并重启，相当于恢复出厂设置
  Future<void> _factoryReset(BuildContext context) async {
    final confirmed = await showInkDialog(
      context,
      title: '错误修复？',
      message:
          '将清空全部内置数据并重启，不可撤销：\n\n'
          '退出账号，需重新登录\n'
          '删除课程成绩等缓存\n'
          '设置恢复默认，含背景\n'
          '清空小组件数据与日志',
      confirmText: '清空并重启',
      danger: true,
    );
    if (!confirmed) return;
    try {
      await _appChannel.invokeMethod('factoryReset');
    } catch (e) {
      if (context.mounted) {
        showInkToast(context, '还原失败：$e', error: true);
      }
    }
  }
}

/// 壁纸画廊：左右滑动预览，可删除当前张、继续导入，确认后应用。
///
/// 自带增删能力，所以设置页里只留一个「图片」小框，不再平铺所有缩略图。
class _WallpaperPicker extends ConsumerStatefulWidget {
  const _WallpaperPicker({
    required this.initialIndex,
    required this.currentPath,
  });

  final int initialIndex;
  final String currentPath;

  @override
  ConsumerState<_WallpaperPicker> createState() => _WallpaperPickerState();
}

class _WallpaperPickerState extends ConsumerState<_WallpaperPicker> {
  static const MethodChannel _channel = MethodChannel('cn.gdou.xiuhong/pick');

  late final PageController _page;
  late List<String> _images;
  late int _index;
  late String _current;
  bool _busy = false;
  // 顶部按钮与灵动岛提示重叠时会挡住连续删除/添加；这里改用标题下方
  // 的短提示行反馈结果，1.8s 后自动恢复为张数说明。
  String? _hint;
  Timer? _hintTimer;

  @override
  void initState() {
    super.initState();
    _images = [...ref.read(settingsProvider).backgroundImages];
    _current = widget.currentPath;
    _index = _images.isEmpty
        ? 0
        : widget.initialIndex.clamp(0, _images.length - 1);
    _page = PageController(initialPage: _index);
  }

  @override
  void dispose() {
    _hintTimer?.cancel();
    _page.dispose();
    super.dispose();
  }

  void _showHint(String text) {
    _hintTimer?.cancel();
    setState(() => _hint = text);
    _hintTimer = Timer(const Duration(milliseconds: 1800), () {
      if (mounted) setState(() => _hint = null);
    });
  }

  void _syncFromProvider() {
    final st = ref.read(settingsProvider);
    _images = [...st.backgroundImages];
    _current = st.backgroundImage;
    final found = _images.indexOf(_current);
    _index = _images.isEmpty ? 0 : (found < 0 ? 0 : found);
    if (_page.hasClients && _images.isNotEmpty) _page.jumpToPage(_index);
  }

  Future<void> _removeCurrent() async {
    if (_images.isEmpty) return;
    final path = _images[_index];
    final ok = await showInkDialog(
      context,
      title: '移除这张背景？',
      message: '只会移除应用内保存的副本，不影响相册里的原图。',
      confirmText: '移除',
      danger: true,
    );
    if (!ok || !mounted) return;
    await ref.read(settingsProvider.notifier).removeBackgroundImage(path);
    if (!mounted) return;
    final left = ref.read(settingsProvider).backgroundImages;
    setState(_syncFromProvider);
    if (left.isEmpty) {
      Navigator.of(context).pop();
      return;
    }
    _showHint('已移除这张背景');
  }

  Future<void> _addMore() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final res = await _channel.invokeMethod<dynamic>('pickImage');
      final paths = <String>[];
      if (res is String && res.trim().isNotEmpty) {
        paths.add(res.trim());
      } else if (res is List) {
        for (final v in res) {
          if (v is String && v.trim().isNotEmpty) paths.add(v.trim());
        }
      }
      if (paths.isEmpty || !mounted) return;
      final n = await ref
          .read(settingsProvider.notifier)
          .addBackgroundImages(paths);
      if (!mounted) return;
      if (n <= 0) {
        showInkToast(context, '背景数量已达上限', error: true);
        return;
      }
      setState(_syncFromProvider);
      _showHint(n == 1 ? '已添加并应用背景' : '已添加 $n 张背景');
    } catch (e) {
      AppLog.e('设置', '画廊内添加背景失败：${AppLog.brief(e)}');
      if (mounted) showInkToast(context, '选择图片失败：$e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_images.isEmpty) return const SizedBox.shrink();
    final style = ref.watch(settingsProvider.select((s) => s.backgroundStyle));
    final current = _images[_index.clamp(0, _images.length - 1)];
    final inUse = style == 'image' && current == _current;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final maxW = (MediaQuery.sizeOf(context).width * dpr * 0.9).round();
    return Material(
      type: MaterialType.transparency,
      child: Stack(
        children: [
          // 上下压暗，让标题与按钮压住身后的列表文字，同时不产生任何光晕
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.black.withValues(alpha: 0.45),
                      Colors.black.withValues(alpha: 0.18),
                      Colors.black.withValues(alpha: 0.18),
                      Colors.black.withValues(alpha: 0.6),
                    ],
                    stops: const [0, 0.16, 0.76, 1],
                  ),
                ),
              ),
            ),
          ),
          SafeArea(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    InkSpacing.xl,
                    InkSpacing.m,
                    InkSpacing.xs,
                    0,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '选择壁纸',
                              style: context.tsTitle.copyWith(
                                color: Colors.white,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              _hint ??
                                  '左右滑动挑选 · 第 ${_index + 1}/${_images.length} 张',
                              style: InkTextStyles.caption.copyWith(
                                color: _hint == null
                                    ? Colors.white70
                                    : Colors.white,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: '删除这张',
                        onPressed: _removeCurrent,
                        icon: const Icon(AppIcons.delete, color: Colors.white),
                      ),
                      IconButton(
                        tooltip: '继续添加图片',
                        onPressed: _busy ? null : _addMore,
                        icon: _busy
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(AppIcons.add, color: Colors.white),
                      ),
                      IconButton(
                        tooltip: '关闭',
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(AppIcons.close, color: Colors.white),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: PageView.builder(
                    controller: _page,
                    itemCount: _images.length,
                    onPageChanged: (i) => setState(() => _index = i),
                    itemBuilder: (_, i) => Padding(
                      padding: const EdgeInsets.fromLTRB(
                        30,
                        InkSpacing.l,
                        30,
                        InkSpacing.m,
                      ),
                      child: Center(
                        child: AspectRatio(
                          aspectRatio: 9 / 16,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(
                                InkRadius.sheet + 4,
                              ),
                              border: Border.all(
                                color: Colors.white.withValues(
                                  alpha: i == _index ? 0.5 : 0.16,
                                ),
                              ),
                            ),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(
                                InkRadius.sheet + 3,
                              ),
                              child: Image.file(
                                File(_images[i]),
                                fit: BoxFit.cover,
                                cacheWidth: maxW,
                                errorBuilder: (_, _, _) => const ColoredBox(
                                  color: Colors.black26,
                                  child: Icon(
                                    Icons.image_outlined,
                                    color: Colors.white54,
                                    size: 32,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    InkSpacing.xl,
                    0,
                    InkSpacing.xl,
                    InkSpacing.xl,
                  ),
                  child: Column(
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          for (var i = 0; i < _images.length; i++)
                            AnimatedContainer(
                              duration: InkMotion.fast,
                              width: i == _index ? 18 : 6,
                              height: 6,
                              margin: const EdgeInsets.symmetric(horizontal: 3),
                              decoration: BoxDecoration(
                                color: i == _index
                                    ? Colors.white
                                    : Colors.white.withValues(alpha: 0.35),
                                borderRadius: BorderRadius.circular(3),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: InkSpacing.m),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton(
                          onPressed: inUse
                              ? null
                              : () => Navigator.of(context).pop(current),
                          child: Text(inUse ? '当前使用中' : '使用这张壁纸'),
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

/// 本地占用入口：显示占用大小，点击进入存储占用详情页
class _StorageSection extends ConsumerStatefulWidget {
  const _StorageSection();
  @override
  ConsumerState<_StorageSection> createState() => _StorageSectionState();
}

class _StorageSectionState extends ConsumerState<_StorageSection> {
  int _bytes = -1;

  @override
  void initState() {
    super.initState();
    _compute();
  }

  Future<void> _compute() async {
    final report = await computeStorageUsage();
    if (mounted) setState(() => _bytes = report.total);
  }

  String _fmt(int b) {
    if (b < 0) return '计算中…';
    if (b < 1024) return '$b B';
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(1)} KB';
    return '${(b / 1024 / 1024).toStringAsFixed(2)} MB';
  }

  @override
  Widget build(BuildContext context) {
    return InkSettingTile(
      title: '储存和占用',
      subtitle: _fmt(_bytes),
      icon: AppIcons.storage,
      iconTone: InkTone.info,
      onTap: () async {
        await Navigator.push(
          context,
          InkPageRoute(builder: (_) => const StoragePage()),
        );
        // 详情页可能清理了数据，返回后重新统计入口大小
        if (mounted) _compute();
      },
      showDivider: true,
    );
  }
}

/// 小组件圆角入口：点击后在居中弹窗里输入，点「确定」才保存。
/// 不透明度滑条：只重建自身，避免每个拖动帧都 setState 整页造成卡顿。
/// 滑动即生效：防抖 150ms 写入设置并刷新桌面小组件，松手立即落盘并弹灵动岛反馈。
class _WidgetOpacitySlider extends ConsumerStatefulWidget {
  const _WidgetOpacitySlider({required this.initial});

  final int initial;

  @override
  ConsumerState<_WidgetOpacitySlider> createState() =>
      _WidgetOpacitySliderState();
}

class _WidgetOpacitySliderState extends ConsumerState<_WidgetOpacitySlider> {
  double? _drag;
  Timer? _saveTimer;
  int _lastCommitted = -1;

  static const Duration _liveSaveDelay = Duration(milliseconds: 150);

  int get _value => (_drag ?? widget.initial.toDouble()).round().clamp(50, 100);

  Future<void> _commit() async {
    final v = _value;
    if (v == _lastCommitted) return;
    _lastCommitted = v;
    await ref.read(settingsProvider.notifier).setWidgetOpacity(v);
  }

  void _onChanged(double v) {
    setState(() => _drag = v);
    _saveTimer?.cancel();
    _saveTimer = Timer(_liveSaveDelay, _commit);
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text('不透明度', style: context.tsBody),
            const Spacer(),
            Text(
              '$_value%',
              style: context.tsBodyStrong.copyWith(
                color: context.scheme.primary,
              ),
            ),
          ],
        ),
        Slider(
          value: _value.toDouble(),
          min: 50,
          max: 100,
          divisions: 10,
          label: '$_value%',
          onChanged: _onChanged,
          onChangeEnd: (v) async {
            _saveTimer?.cancel();
            setState(() => _drag = v);
            await _commit();
            if (!context.mounted) return;
            showInkToast(context, '小组件不透明度已设为 $_value%');
            setState(() => _drag = null);
          },
        ),
      ],
    );
  }
}

class _WidgetRadiusField extends StatelessWidget {
  const _WidgetRadiusField({required this.value, required this.onCommit});

  final int value;
  final ValueChanged<int> onCommit;

  Future<void> _edit(BuildContext context) async {
    final v = await showInkContentDialog<int>(
      context,
      builder: (_) => _RadiusInputDialog(initial: value),
    );
    if (v != null && v != value) onCommit(v);
  }

  @override
  Widget build(BuildContext context) {
    final cs = context.scheme;
    return InkWell(
      borderRadius: BorderRadius.circular(InkRadius.control),
      onTap: () => _edit(context),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: InkSpacing.s,
          vertical: InkSpacing.s,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '$value dp',
              style: context.tsBodyStrong.copyWith(color: cs.primary),
            ),
            const SizedBox(width: 2),
            Icon(
              AppIcons.chevronRight,
              size: 18,
              color: context.ink.secondaryLabel,
            ),
          ],
        ),
      ),
    );
  }
}

/// 圆角输入弹窗：居中确认框，范围 14~38dp，恢复默认只改输入值，仍需点确定保存。
class _RadiusInputDialog extends StatefulWidget {
  const _RadiusInputDialog({required this.initial});

  final int initial;

  @override
  State<_RadiusInputDialog> createState() => _RadiusInputDialogState();
}

class _RadiusInputDialogState extends State<_RadiusInputDialog> {
  static const int _defaultRadius = 26;
  static const int _minRadius = 14;
  static const int _maxRadius = 38;

  late final TextEditingController _controller = TextEditingController(
    text: '${widget.initial}',
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _restoreDefault() {
    setState(() {
      _controller.text = '$_defaultRadius';
      _controller.selection = TextSelection.collapsed(
        offset: _controller.text.length,
      );
    });
  }

  void _submit() {
    final raw = int.tryParse(_controller.text.trim());
    final v = (raw ?? widget.initial).clamp(_minRadius, _maxRadius);
    Navigator.pop(context, v);
  }

  @override
  Widget build(BuildContext context) {
    final cs = context.scheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '小组件圆角',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 17,
                  height: 1.3,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _controller,
                autofocus: true,
                enableInteractiveSelection: false,
                keyboardType: TextInputType.number,
                textAlign: TextAlign.center,
                textInputAction: TextInputAction.done,
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(2),
                ],
                onSubmitted: (_) => _submit(),
                style: context.tabular.copyWith(
                  fontSize: 24,
                  fontWeight: FontWeight.w700,
                ),
                decoration: InputDecoration(
                  isDense: true,
                  filled: true,
                  fillColor: cs.surfaceContainerHighest.withValues(alpha: 0.4),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 12,
                  ),
                  suffixText: 'dp',
                  suffixStyle: context.tsCaption,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(InkRadius.control),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: _restoreDefault,
                  icon: const Icon(Icons.restart_alt_rounded, size: 18),
                  label: const Text('恢复默认'),
                ),
              ),
            ],
          ),
        ),
        Divider(height: InkStroke.hairline, thickness: InkStroke.hairline),
        SizedBox(
          height: 44,
          child: Row(
            children: [
              Expanded(
                child: _RadiusDialogAction(
                  label: '取消',
                  color: context.scheme.onSurfaceVariant,
                  onTap: () => Navigator.pop(context),
                ),
              ),
              SizedBox(
                height: 24,
                child: VerticalDivider(
                  width: InkStroke.hairline,
                  thickness: InkStroke.hairline,
                ),
              ),
              Expanded(
                child: _RadiusDialogAction(
                  label: '确定',
                  color: context.scheme.primary,
                  onTap: _submit,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _RadiusDialogAction extends StatelessWidget {
  const _RadiusDialogAction({
    required this.label,
    required this.color,
    required this.onTap,
  });

  final String label;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Center(
        child: Text(
          label,
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: color,
          ),
        ),
      ),
    );
  }
}
