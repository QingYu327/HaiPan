import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/session_provider.dart';
import '../../providers/settings_provider.dart';
import '../../theme/ink_page_transition.dart';
import '../../theme/ink_tokens.dart';
import '../../util/lesson_notifier.dart';
import '../../util/storage_usage.dart';
import '../../util/term_utils.dart';
import '../widgets/app_icons.dart';
import '../widgets/ink_dialog.dart';
import '../widgets/ink_notice.dart';
import '../widgets/ink_page.dart';
import '../widgets/ink_panel.dart';
import '../widgets/permission_prompt.dart';
import '../widgets/pet_picker_dialog.dart';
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
  int? _dragWidgetOpacity;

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
        const InkSectionHeader(title: '存储'),
        const _StorageSection(),
        const InkSectionHeader(title: '维护'),
        InkCard(
          padding: EdgeInsets.zero,
          child: InkSettingTile(
            title: '错误修复',
            icon: AppIcons.shieldCheck,
            iconTone: InkTone.info,
            onTap: () => _clearCache(context, ref),
            showDivider: false,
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
              _themeOption(context, ref, s, ThemeMode.system, '跟随系统',
                  Icons.brightness_auto_rounded),
              const SizedBox(width: InkSpacing.s),
              _themeOption(
                  context, ref, s, ThemeMode.light, '浅色', Icons.light_mode_rounded),
              const SizedBox(width: InkSpacing.s),
              _themeOption(
                  context, ref, s, ThemeMode.dark, '深色', Icons.dark_mode_rounded),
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
        onTap: () {
          ref.read(settingsProvider.notifier).setThemeMode(mode);
          final name = switch (mode) {
            ThemeMode.light => '浅色',
            ThemeMode.dark => '深色',
            _ => '跟随系统',
          };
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
              Icon(icon,
                  size: 20,
                  color: selected ? cs.primary : ink.secondaryLabel),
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
                child: Text('标准',
                    textAlign: TextAlign.center, style: context.tsCaption),
              ),
              Expanded(
                child: Text('大',
                    textAlign: TextAlign.end, style: context.tsCaption),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 小组件外观：不透明度 + 桌面宠物 + 每分钟动作
  Widget _widgetCard(BuildContext context, WidgetRef ref, AppSettings s) {
    final cs = context.scheme;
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
                    Text('不透明度', style: context.tsBody),
                    const Spacer(),
                    Text(
                      '${_dragWidgetOpacity ?? s.widgetOpacity}%',
                      style: context.tsBodyStrong.copyWith(color: cs.primary),
                    ),
                  ],
                ),
                const SizedBox(height: InkSpacing.xs),
                // 通透 / 厚实与滑块同一行，减少一行空白
                Row(
                  children: [
                    Text('通透', style: context.tsCaption),
                    Expanded(
                      child: Slider(
                        value: (_dragWidgetOpacity ?? s.widgetOpacity)
                            .toDouble(),
                        min: 0,
                        max: 100,
                        divisions: 20,
                        label: '${_dragWidgetOpacity ?? s.widgetOpacity}',
                        onChanged: (v) =>
                            setState(() => _dragWidgetOpacity = v.round()),
                        onChangeEnd: (v) {
                          final n = v.round();
                          _dragWidgetOpacity = null;
                          ref
                              .read(settingsProvider.notifier)
                              .setWidgetOpacity(n);
                          if (mounted) {
                            showInkToast(context, '小组件不透明度已设为 $n%');
                          }
                        },
                      ),
                    ),
                    Text('厚实', style: context.tsCaption),
                  ],
                ),
              ],
            ),
          ),
          InkSettingTile(
            title: '桌面宠物',
            subtitle: s.petEnabled
                ? '${petNameOf(s.petType)} · 点击更换'
                : '已关闭 · 点击选择',
            icon: AppIcons.pets,
            iconTone: InkTone.info,
            onTap: () => _pickPet(context, ref, s),
          ),
          InkSettingTile(
            title: '桌面宠物动画',
            icon: AppIcons.bolt,
            trailing: Switch(
              value: s.petMotion,
              onChanged: s.petEnabled
                  ? (v) async {
                      final notifier = ref.read(settingsProvider.notifier);
                      if (!v) {
                        await notifier.setPetMotion(false);
                        return;
                      }
                      final ok = await showInkDialog(
                        context,
                        title: '开启桌面宠物动画？',
                        message: '开启后，宠物会在桌面小组件里每 15 秒播放一次动作。'
                            '需要知道的代价：\n\n'
                            '· 会增加少量耗电：亮屏时每 15 秒唤醒一次应用来刷新动画；\n'
                            '· 部分手机的省电策略会限制后台刷新，动画可能变慢或偶尔停住；\n'
                            '· 熄屏后不再播放，电量消耗随之停止。\n\n'
                            '介意耗电可以保持关闭，宠物仍会以静态形象显示。',
                        confirmText: '开启',
                        width: 300,
                        messageAlign: TextAlign.left,
                      );
                      if (ok) await notifier.setPetMotion(true);
                    }
                  : null,
            ),
            showDivider: false,
          ),
        ],
      ),
    );
  }

  /// 弹窗选择宠物开关与形象，带大图预览
  Future<void> _pickPet(
      BuildContext context, WidgetRef ref, AppSettings s) async {
    final picked = await showPetPickerDialog(
      context,
      enabled: s.petEnabled,
      selected: s.petType,
    );
    if (picked == null) return;
    await ref
        .read(settingsProvider.notifier)
        .setPet(enabled: picked.enabled, type: picked.type);
    if (context.mounted) {
      showInkToast(
        context,
        picked.enabled ? '桌面宠物：${petNameOf(picked.type)}' : '已关闭桌面宠物',
      );
    }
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
      BuildContext context, WidgetRef ref, bool on) async {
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
      message: '开启后，账号和密码会用系统加密存储（Android Keystore）保存在本机，'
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
      BuildContext context, WidgetRef ref, DateTime? current) async {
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

  Widget _remindSection(BuildContext context, WidgetRef ref, AppSettings s) {
    final cs = context.scheme;
    return InkCard(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          InkSettingTile(
            title: '上课提醒',
            icon: AppIcons.notifications,
            iconTone: InkTone.info,
            trailing: Switch(
              value: s.remindEnabled,
              onChanged: (v) {
                if (v) LessonNotifier.requestPerm();
                ref.read(settingsProvider.notifier).setRemindEnabled(v);
                showInkToast(context, v ? '已开启上课提醒' : '已关闭上课提醒');
              },
            ),
          ),
          InkSettingTile(
            title: '考试提醒',
            icon: AppIcons.examEvent,
            iconTone: InkTone.info,
            trailing: Switch(
              value: s.examRemindEnabled,
              onChanged: (v) {
                if (v) LessonNotifier.requestPerm();
                ref.read(settingsProvider.notifier).setExamRemindEnabled(v);
                showInkToast(context, v ? '已开启考试提醒' : '已关闭考试提醒');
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
                    Text(
                      '${_dragRemind ?? s.remindMinutes} 分钟',
                      style:
                          context.tsBodyStrong.copyWith(color: cs.primary),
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
                            showInkToast(
                                context, '上课提前提醒已改为 $mins 分钟');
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
                    Text(
                      '${_dragExam ?? s.examRemindMinutes} 分钟',
                      style:
                          context.tsBodyStrong.copyWith(color: cs.primary),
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
                        onChanged: (v) =>
                            setState(() => _dragExam = v.round()),
                        onChangeEnd: (v) {
                          final mins = v.round();
                          _dragExam = null;
                          ref
                              .read(settingsProvider.notifier)
                              .setExamRemindMinutes(mins);
                          if (mounted) {
                            showInkToast(
                                context, '考试提前提醒已改为 $mins 分钟');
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
            subtitle: '通知、精确闹钟、电池优化白名单',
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

  static const List<int> _bgColors = [
    0xFFF7F9FA, // 宣纸白
    0xFFEDF4F8, // 雾蓝
    0xFFF8EEE8, // 暖粉
    0xFFEEF4EB, // 竹绿
    0xFFFCF4E7, // 暖黄
    0xFFE9EFF7, // 夜蓝
    0xFF33506A, // 深蓝
    0xFF1B272E, // 墨黑
  ];

  static const List<(String, String)> _bgStyles = [
    ('ink', '宣纸'),
    ('mist', '晨雾'),
    ('dusk', '暮色'),
    ('bamboo', '竹影'),
    ('sunrise', '暖阳'),
    ('night', '夜墨'),
    ('solid', '纯色'),
    ('image', '图片'),
  ];

  Widget _backgroundSection(
      BuildContext context, WidgetRef ref, AppSettings s) {
    final cs = context.scheme;
    final isDark = context.isDark;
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
              for (final it in _bgStyles)
                _bgTile(context, ref, s, it.$1, it.$2, isDark),
            ],
          ),
          if (s.backgroundStyle == 'solid') ...[
            const SizedBox(height: InkSpacing.l),
            Text('纯色色板', style: context.tsLabel),
            const SizedBox(height: InkSpacing.s),
            Wrap(
              spacing: InkSpacing.s,
              runSpacing: InkSpacing.s,
              children: [
                for (final c in _bgColors)
                  GestureDetector(
                    onTap: () {
                      ref
                          .read(settingsProvider.notifier)
                          .setBackgroundSeed(c);
                      showInkToast(context, '背景色已更新');
                    },
                    child: Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: Color(c),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: s.backgroundSeed == c
                              ? cs.primary
                              : context.ink.hairline,
                          width: s.backgroundSeed == c ? 2.4 : InkStroke.hairline,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
          if (s.backgroundStyle == 'image') ...[
            const SizedBox(height: InkSpacing.l),
            Row(
              children: [
                Expanded(
                  child: Text(
                    s.backgroundImage.isEmpty ? '尚未选择图片' : '已选择本地图片',
                    style: context.tsBody,
                  ),
                ),
                TextButton(
                  onPressed: () => _pickLocalImage(ref),
                  child: Text(s.backgroundImage.isEmpty ? '选择图片' : '重新选择'),
                ),
              ],
            ),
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
                      ref
                          .read(settingsProvider.notifier)
                          .setBackgroundBlur(v);
                      showInkToast(context, '背景模糊已调整');
                    },
                  ),
                ),
                Text((_dragBgBlur ?? s.backgroundBlur).toStringAsFixed(0),
                    style: context.tsCaption),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _bgTile(
    BuildContext context,
    WidgetRef ref,
    AppSettings s,
    String style,
    String label,
    bool isDark,
  ) {
    final cs = context.scheme;
    final selected = s.backgroundStyle == style;
    return GestureDetector(
      onTap: () async {
        await ref.read(settingsProvider.notifier).setBackgroundStyle(style);
        if (!context.mounted) return;
        showInkToast(context, '背景已切换为「$label」');
        if (style == 'image' &&
            ref.read(settingsProvider).backgroundImage.isEmpty) {
          await _pickLocalImage(ref);
        }
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AnimatedContainer(
            duration: InkMotion.fast,
            width: 58,
            height: 46,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: selected ? cs.primary : context.ink.hairline,
                width: selected ? 2.2 : InkStroke.hairline,
              ),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: _bgPreview(context, s, style, isDark),
            ),
          ),
          const SizedBox(height: InkSpacing.xs),
          Text(
            label,
            style: InkTextStyles.label.copyWith(
              color: selected ? cs.primary : context.ink.secondaryLabel,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }

  Widget _bgPreview(
      BuildContext context, AppSettings s, String style, bool isDark) {
    if (style == 'solid') return ColoredBox(color: Color(s.backgroundSeed));
    if (style == 'image') {
      if (s.backgroundImage.isEmpty) {
        return ColoredBox(
          color: context.ink.groupedBackground,
          child: Icon(AppIcons.palette,
              size: 18, color: context.ink.secondaryLabel),
        );
      }
      // 这里只是几十像素的选择卡预览，按缩略图尺寸解码即可
      return Image.file(File(s.backgroundImage),
          cacheWidth: 240,
          fit: BoxFit.cover, errorBuilder: (_, _, _) => const SizedBox());
    }
    if (style == 'ink') {
      return ColoredBox(color: context.scheme.surface);
    }
    final preset = inkBgPresets[style];
    if (preset == null) return ColoredBox(color: context.scheme.surface);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: isDark ? preset.$2 : preset.$1,
        ),
      ),
    );
  }

  static const MethodChannel _pickChannel =
      MethodChannel('cn.gdou.xiuhong/pick');

  /// 从相册选择本地图片，原生侧会压缩并复制到应用私有目录。
  Future<void> _pickLocalImage(WidgetRef ref) async {
    try {
      final path = await _pickChannel.invokeMethod<String>('pickImage');
      if (path == null || path.isEmpty) return;
      await ref.read(settingsProvider.notifier).setBackgroundImage(path);
      if (!mounted) return;
      showInkToast(context, '已应用本地背景');
    } catch (e) {
      if (!mounted) return;
      showInkToast(context, '选择图片失败：$e', error: true);
    }
  }

  /// 清理缓存：清 Cookie/学籍缓存并回到登录页
  Future<void> _clearCache(BuildContext context, WidgetRef ref) async {
    final confirmed = await showInkDialog(
      context,
      title: '清理缓存',
      message: '将清除登录会话与本地缓存数据，并返回登录页（学号会保留）。'
          '遇到数据异常、加载失败等问题时可尝试此操作修复。',
      confirmText: '清理',
      danger: true,
    );
    if (!confirmed) return;
    await ref.read(sessionProvider.notifier).resetForRepair();
    if (context.mounted) {
      showInkToast(context, '已清理缓存，请重新登录');
    }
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
    return InkCard(
      padding: EdgeInsets.zero,
      child: InkSettingTile(
        title: '本地占用',
        subtitle: _fmt(_bytes),
        icon: AppIcons.storage,
        iconTone: InkTone.info,
        onTap: () async {
          await Navigator.push(context,
              InkPageRoute(builder: (_) => const StoragePage()));
          // 详情页可能清理了数据，返回后重新统计入口大小
          if (mounted) _compute();
        },
        showDivider: false,
      ),
    );
  }
}
