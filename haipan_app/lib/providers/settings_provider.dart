import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../theme/image_palette.dart';
import '../theme/theme_presets.dart';
import '../util/app_log.dart';
import '../util/auto_login.dart';
import '../util/home_widget.dart';
import '../util/lesson_notifier.dart';
import '../util/section_times.dart';
import '../util/term_utils.dart';

class AppSettings {
  /// 是否已从本地恢复（启动页据此等设置就绪，避免先露出默认主题再跳变）。
  final bool ready;
  final ThemeMode themeMode; // 明暗：system / light / dark
  final double fontSizeScale; // 字体缩放倍数
  final String locale; // zh / en
  final bool showDebug; // 「调试」隐藏入口开关（关于页连点版本 5 次）
  final bool showAdmin; // 「管理」面板入口（连点 10 次 + 服务端凭证）
  final bool onboardingDone; // 首启引导是否已看过
  final DateTime? semesterStart; // 自定义当前学期开学日（用于周数校准）
  final bool remindEnabled; // 上课提醒总开关
  final bool examRemindEnabled; // 考试提醒开关
  final int remindMinutes; // 上课提醒提前分钟数
  final int examRemindMinutes; // 考试提醒提前分钟数
  final List<SectionTime> sectionTimes; // 各节上课 / 下课时间
  final int partnerViewMode; // 首页课表视图：0 我 / 1 TA / 2 合看
  final int widgetOpacity; // 桌面小组件卡片不透明度 50~100（100 为实底）
  final int widgetRadius; // 桌面小组件圆角（dp）：14 小 / 26 标准 / 38 大
  final bool autoLogin; // 会话过期时使用本机加密凭据尝试自动登录
  final bool demoMode; // 演示模式：各页面显示虚构内容，不读写教务网络

  // 生活页电费余额提醒：剩余金额低于（或等于）告警线时弹 APP 通知
  final bool elecAlertEnabled;
  final double elecAlertAmount;

  // 自定义背景：ink=默认纯色，其余为预设渐变；image=图片
  final String backgroundStyle;
  final bool dynamicColor; // 从当前背景图片提取主题色
  final List<String> backgroundImages; // 已导入的本地图片，最新的在前
  final String backgroundImage; // 当前选中的图片路径
  final String backgroundPreset; // 当前内置主题 id（style=theme 时生效）
  final double backgroundBlur; // 图片模糊 0~30

  /// 当前图片的采样缓存：种子色与平均亮度在选中时算好并持久化，
  /// 冷启动直接读值，避免首屏后异步取色导致主题与蒙层跳变一次。
  final String bgSamplePath;
  final int? bgSampleSeed; // ARGB
  final double? bgSampleLuminance;

  const AppSettings({
    this.ready = false,
    this.themeMode = ThemeMode.system,
    this.fontSizeScale = 1.0,
    this.locale = 'zh',
    this.showDebug = false,
    this.showAdmin = false,
    this.onboardingDone = false,
    this.semesterStart,
    this.remindEnabled = true,
    this.examRemindEnabled = true,
    this.remindMinutes = 10,
    this.examRemindMinutes = 30,
    this.sectionTimes = kDefaultSectionTimes,
    this.partnerViewMode = 2,
    this.widgetOpacity = 100,
    this.widgetRadius = 26,
    this.autoLogin = false,
    this.demoMode = false,
    this.elecAlertEnabled = true,
    this.elecAlertAmount = 20,
    this.backgroundStyle = 'ink',
    this.dynamicColor = false,
    this.backgroundImages = const [],
    this.backgroundImage = '',
    this.backgroundPreset = '',
    this.backgroundBlur = 0,
    this.bgSamplePath = '',
    this.bgSampleSeed,
    this.bgSampleLuminance,
  });

  static const Object _unset = Object();

  AppSettings copyWith({
    bool? ready,
    ThemeMode? themeMode,
    double? fontSizeScale,
    String? locale,
    bool? showDebug,
    bool? showAdmin,
    bool? onboardingDone,
    Object? semesterStart = _unset,
    bool? remindEnabled,
    bool? examRemindEnabled,
    int? remindMinutes,
    int? examRemindMinutes,
    List<SectionTime>? sectionTimes,
    int? partnerViewMode,
    int? widgetOpacity,
    int? widgetRadius,
    bool? autoLogin,
    bool? demoMode,
    bool? elecAlertEnabled,
    double? elecAlertAmount,
    String? backgroundStyle,
    bool? dynamicColor,
    List<String>? backgroundImages,
    String? backgroundImage,
    String? backgroundPreset,
    double? backgroundBlur,
    String? bgSamplePath,
    Object? bgSampleSeed = _unset,
    Object? bgSampleLuminance = _unset,
  }) => AppSettings(
    ready: ready ?? this.ready,
    themeMode: themeMode ?? this.themeMode,
    fontSizeScale: fontSizeScale ?? this.fontSizeScale,
    locale: locale ?? this.locale,
    showDebug: showDebug ?? this.showDebug,
    showAdmin: showAdmin ?? this.showAdmin,
    onboardingDone: onboardingDone ?? this.onboardingDone,
    semesterStart: identical(semesterStart, _unset)
        ? this.semesterStart
        : semesterStart as DateTime?,
    remindEnabled: remindEnabled ?? this.remindEnabled,
    examRemindEnabled: examRemindEnabled ?? this.examRemindEnabled,
    remindMinutes: remindMinutes ?? this.remindMinutes,
    examRemindMinutes: examRemindMinutes ?? this.examRemindMinutes,
    sectionTimes: sectionTimes ?? this.sectionTimes,
    partnerViewMode: partnerViewMode ?? this.partnerViewMode,
    widgetOpacity: widgetOpacity ?? this.widgetOpacity,
    widgetRadius: widgetRadius ?? this.widgetRadius,
    autoLogin: autoLogin ?? this.autoLogin,
    demoMode: demoMode ?? this.demoMode,
    elecAlertEnabled: elecAlertEnabled ?? this.elecAlertEnabled,
    elecAlertAmount: elecAlertAmount ?? this.elecAlertAmount,
    backgroundStyle: backgroundStyle ?? this.backgroundStyle,
    dynamicColor: dynamicColor ?? this.dynamicColor,
    backgroundImages: backgroundImages ?? this.backgroundImages,
    backgroundImage: backgroundImage ?? this.backgroundImage,
    backgroundPreset: backgroundPreset ?? this.backgroundPreset,
    backgroundBlur: backgroundBlur ?? this.backgroundBlur,
    bgSamplePath: bgSamplePath ?? this.bgSamplePath,
    bgSampleSeed: identical(bgSampleSeed, _unset)
        ? this.bgSampleSeed
        : bgSampleSeed as int?,
    bgSampleLuminance: identical(bgSampleLuminance, _unset)
        ? this.bgSampleLuminance
        : bgSampleLuminance as double?,
  );
}

class SettingsController extends Notifier<AppSettings> {
  static const _kMode = 'settings_theme_mode';
  static const _kFont = 'settings_font_scale';
  static const _kLocale = 'settings_locale';
  // 沿用旧版键名，升级后已开启过的调试入口不会丢失
  static const _kShowDebug = 'settings_show_select';
  static const _kShowAdmin = 'settings_show_admin';
  static const _kSemStart = 'settings_sem_start';
  static const _kOnboarding = 'settings_onboarding_done';
  static const _kRemindOn = 'settings_remind_on';
  static const _kExamOn = 'settings_exam_on';
  static const _kRemindMin = 'settings_remind_min';
  static const _kExamMin = 'settings_exam_remind_min';
  static const _kSectionTimes = 'settings_section_times';
  static const _kPartnerView = 'settings_partner_view_mode';
  static const _kWidgetOpacity = 'settings_widget_opacity';
  static const _kWidgetRadius = 'settings_widget_radius';
  static const _kAutoLogin = 'settings_auto_login';
  static const _kDemoMode = 'settings_demo_mode';
  static const _kElecAlertOn = 'settings_elec_alert_on';
  static const _kElecAlertAmount = 'settings_elec_alert_amount';
  static const _kBgStyle = 'settings_bg_style';
  static const _kBgDynamic = 'settings_bg_dynamic';
  static const _kBgImages = 'settings_bg_images';
  static const _kBgImage = 'settings_bg_image';
  static const _kBgPreset = 'settings_bg_preset';
  static const _kBgBlur = 'settings_bg_blur';
  static const _kBgSamplePath = 'settings_bg_sample_path';
  static const _kBgSampleSeed = 'settings_bg_sample_seed';
  static const _kBgSampleLum = 'settings_bg_sample_lum';

  @override
  AppSettings build() {
    // 首次在异步前先用默认值，随后异步补齐
    return const AppSettings();
  }

  Future<void> _persist(AppSettings s) async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_kMode, switch (s.themeMode) {
      ThemeMode.system => 'system',
      ThemeMode.light => 'light',
      ThemeMode.dark => 'dark',
    });
    await p.setDouble(_kFont, s.fontSizeScale);
    await p.setString(_kLocale, s.locale);
    await p.setBool(_kShowDebug, s.showDebug);
    await p.setBool(_kShowAdmin, s.showAdmin);
    await p.setBool(_kOnboarding, s.onboardingDone);
    await p.setString(
      _kSemStart,
      s.semesterStart == null
          ? ''
          : s.semesterStart!.toIso8601String().split('T').first,
    );
    await p.setBool(_kRemindOn, s.remindEnabled);
    await p.setBool(_kExamOn, s.examRemindEnabled);
    await p.setInt(_kRemindMin, s.remindMinutes);
    await p.setInt(_kExamMin, s.examRemindMinutes);
    await p.setString(_kSectionTimes, SectionTimes.encode(s.sectionTimes));
    await p.setInt(_kPartnerView, s.partnerViewMode);
    await p.setInt(_kWidgetOpacity, s.widgetOpacity);
    await p.setInt(_kWidgetRadius, s.widgetRadius);
    await p.setBool(_kAutoLogin, s.autoLogin);
    await p.setBool(_kDemoMode, s.demoMode);
    await p.setBool(_kElecAlertOn, s.elecAlertEnabled);
    await p.setDouble(_kElecAlertAmount, s.elecAlertAmount);
    await p.setString(_kBgStyle, s.backgroundStyle);
    await p.setBool(_kBgDynamic, s.dynamicColor);
    await p.setString(_kBgImages, jsonEncode(s.backgroundImages));
    await p.setString(_kBgImage, s.backgroundImage);
    await p.setString(_kBgPreset, s.backgroundPreset);
    await p.setDouble(_kBgBlur, s.backgroundBlur);
    await p.setString(_kBgSamplePath, s.bgSamplePath);
    final seed = s.bgSampleSeed;
    if (seed == null) {
      await p.remove(_kBgSampleSeed);
    } else {
      await p.setInt(_kBgSampleSeed, seed);
    }
    final lum = s.bgSampleLuminance;
    if (lum == null) {
      await p.remove(_kBgSampleLum);
    } else {
      await p.setDouble(_kBgSampleLum, lum);
    }
  }

  /// 启动时从本地恢复设置（在 runApp 前调用）
  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    final mode = p.getString(_kMode) ?? 'system';
    final sem = p.getString(_kSemStart);
    final semesterStart = (sem == null || sem.isEmpty)
        ? null
        : DateTime.tryParse(sem);
    TermUtils.semesterStartOverride = semesterStart;
    final sectionTimes = SectionTimes.decode(p.getString(_kSectionTimes));
    SectionTimes.apply(sectionTimes);
    // 背景图列表：过滤已被系统清理的文件，旧版单图字段迁移为首项
    final legacyImage = _localOnly(p.getString(_kBgImage) ?? '');
    final bgImages = _decodeBackgroundImages(
      p.getString(_kBgImages),
      legacyImage,
    );
    final bgSelected = bgImages.contains(legacyImage)
        ? legacyImage
        : (bgImages.isEmpty ? '' : bgImages.first);
    final presetId = p.getString(_kBgPreset) ?? '';
    final presetOk = themePresetById(presetId) != null;
    final rawStyle = p.getString(_kBgStyle) ?? 'ink';
    final bgStyle = switch (rawStyle) {
      'theme' => presetOk ? 'theme' : 'ink',
      'image' => bgImages.isEmpty ? 'ink' : 'image',
      _ => 'ink',
    };
    final samplePath = p.getString(_kBgSamplePath) ?? '';
    final sampleMatches = bgSelected.isNotEmpty && samplePath == bgSelected;
    final s = AppSettings(
      ready: true,
      themeMode: switch (mode) {
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        _ => ThemeMode.system,
      },
      fontSizeScale: p.getDouble(_kFont) ?? 1.0,
      locale: p.getString(_kLocale) ?? 'zh',
      showDebug: p.getBool(_kShowDebug) ?? false,
      showAdmin: p.getBool(_kShowAdmin) ?? false,
      onboardingDone: p.getBool(_kOnboarding) ?? false,
      semesterStart: semesterStart,
      remindEnabled: p.getBool(_kRemindOn) ?? true,
      examRemindEnabled: p.getBool(_kExamOn) ?? true,
      remindMinutes: p.getInt(_kRemindMin) ?? 10,
      examRemindMinutes: p.getInt(_kExamMin) ?? 30,
      sectionTimes: sectionTimes,
      partnerViewMode: p.getInt(_kPartnerView) ?? 2,
      widgetOpacity: (p.getInt(_kWidgetOpacity) ?? 100).clamp(50, 100),
      widgetRadius: (p.getInt(_kWidgetRadius) ?? 26).clamp(14, 38),
      autoLogin: p.getBool(_kAutoLogin) ?? false,
      demoMode: p.getBool(_kDemoMode) ?? false,
      elecAlertEnabled: p.getBool(_kElecAlertOn) ?? true,
      elecAlertAmount: (p.getDouble(_kElecAlertAmount) ?? 20).clamp(1, 999),
      backgroundStyle: bgStyle,
      dynamicColor: p.getBool(_kBgDynamic) ?? false,
      backgroundImages: bgImages,
      // 旧版本可能存过在线链接，现已只支持本地图片，直接丢弃。
      backgroundImage: bgSelected,
      backgroundPreset: presetOk ? presetId : '',
      backgroundBlur: p.getDouble(_kBgBlur) ?? 0,
      bgSamplePath: sampleMatches ? samplePath : '',
      bgSampleSeed: sampleMatches ? p.getInt(_kBgSampleSeed) : null,
      bgSampleLuminance: sampleMatches ? p.getDouble(_kBgSampleLum) : null,
    );
    _syncNotifier(s);
    state = s;
    // 老版本没存采样值：先进入界面，再补算一次并落盘，后续启动直接读值。
    if (bgSelected.isNotEmpty && !sampleMatches) {
      unawaited(_refreshImageSample(bgSelected));
    }
  }

  /// 采样当前图片的种子色与亮度并写入设置，调用方保证图片已落盘。
  Future<void> _refreshImageSample(String path) async {
    final sample = await imageSampleFor(path);
    if (state.backgroundImage != path) return;
    final next = state.copyWith(
      bgSamplePath: path,
      bgSampleSeed: sample?.seed?.toARGB32(),
      bgSampleLuminance: sample?.luminance ?? 0.5,
    );
    state = next;
    await _persist(next);
  }

  Future<void> setThemeMode(ThemeMode m) async {
    state = state.copyWith(themeMode: m);
    AppLog.d('设置', '明暗模式改为 ${m.name}');
    await _persist(state);
  }

  Future<void> setFontSize(double v) async {
    state = state.copyWith(fontSizeScale: v);
    AppLog.d('设置', '字体缩放改为 ${v.toStringAsFixed(2)}×');
    await _persist(state);
  }

  Future<void> setOnboardingDone() async {
    state = state.copyWith(onboardingDone: true);
    await _persist(state);
  }

  /// 关于页连续点击版本号 10 次：开启管理面板入口（需服务端已下发凭证）
  Future<void> setAdminEntry(bool on) async {
    if (state.showAdmin == on) return;
    state = state.copyWith(showAdmin: on);
    AppLog.d('设置', '管理入口${on ? '开启' : '关闭'}');
    await _persist(state);
  }

  /// 关于页连续点击版本号：显示 / 隐藏「调试」入口
  Future<void> toggleDebugEntry() async {
    final on = !state.showDebug;
    state = state.copyWith(showDebug: on);
    AppLog.d('设置', '调试入口${on ? '开启' : '关闭'}');
    await _persist(state);
  }

  /// 自定义当前学期开学日（null = 清除，恢复系统估算）
  Future<void> setSemesterStart(DateTime? d) async {
    TermUtils.semesterStartOverride = d;
    state = state.copyWith(semesterStart: d);
    AppLog.d('设置', d == null ? '开学日恢复系统估算' : '开学日设为 $d');
    await _persist(state);
    // 周次映射变了，已排的上课提醒要按新周次重排
    await LessonNotifier.reschedule();
  }

  Future<void> setRemindEnabled(bool on) async {
    state = state.copyWith(remindEnabled: on);
    _syncNotifier(state);
    AppLog.d('提醒', '上课提醒${on ? '开启' : '关闭'}');
    await _persist(state);
    await LessonNotifier.reschedule();
  }

  Future<void> setExamRemindEnabled(bool on) async {
    state = state.copyWith(examRemindEnabled: on);
    _syncNotifier(state);
    AppLog.d('提醒', '考试提醒${on ? '开启' : '关闭'}');
    await _persist(state);
    await LessonNotifier.reschedule();
  }

  Future<void> setRemindMinutes(int m) async {
    state = state.copyWith(remindMinutes: m);
    _syncNotifier(state);
    AppLog.d('提醒', '上课提前 $m 分钟');
    await _persist(state);
    await LessonNotifier.reschedule();
  }

  Future<void> setExamRemindMinutes(int m) async {
    state = state.copyWith(examRemindMinutes: m);
    _syncNotifier(state);
    AppLog.d('提醒', '考试提前 $m 分钟');
    await _persist(state);
    await LessonNotifier.reschedule();
  }

  Future<void> setPartnerViewMode(int mode) async {
    final v = mode.clamp(0, 2);
    if (v == state.partnerViewMode) return;
    state = state.copyWith(partnerViewMode: v);
    AppLog.d('设置', '首页课表视图改为 ${const ['我', 'TA', '合看'][v]}');
    await _persist(state);
  }

  /// 桌面小组件不透明度：100 实底，50 轻微透出壁纸；只作用于卡片底色。
  Future<void> setWidgetOpacity(int v) async {
    final n = v.clamp(50, 100);
    if (n == state.widgetOpacity) return;
    state = state.copyWith(widgetOpacity: n);
    AppLog.d('设置', '小组件不透明度改为 $n%');
    await _persist(state);
    await HomeWidgetSync.refresh();
  }

  /// 桌面小组件圆角：14 小 / 26 标准 / 38 大（原生按这三档换 drawable）
  Future<void> setWidgetRadius(int v) async {
    final n = v.clamp(14, 38);
    if (n == state.widgetRadius) return;
    state = state.copyWith(widgetRadius: n);
    AppLog.d('设置', '小组件圆角改为 $n dp');
    await _persist(state);
    await HomeWidgetSync.refresh();
  }

  /// 演示模式：开启后各数据源改用 [DemoData] 的虚构内容，便于演示与截图。
  /// 关闭时不做额外清理：真实数据仍在本机缓存里，各 Provider 会重新读取。
  Future<void> setDemoMode(bool on) async {
    if (on == state.demoMode) return;
    state = state.copyWith(demoMode: on);
    AppLog.d('设置', '演示模式${on ? '开启' : '关闭'}');
    await _persist(state);
  }

  /// 自动登录：开启后账号密码写入系统加密存储，会话失效时静默续登；
  /// 关闭时立即删除已保存的凭据。
  Future<void> setAutoLogin(bool on) async {
    if (on == state.autoLogin) return;
    state = state.copyWith(autoLogin: on);
    AppLog.d('设置', '自动登录${on ? '开启' : '关闭'}');
    await _persist(state);
    if (!on) await AutoLoginVault.clear();
  }

  /// 生活页电费余额提醒：低于告警线时通过 APP 通知提醒一次
  Future<void> setElecAlertEnabled(bool on) async {
    if (state.elecAlertEnabled == on) return;
    state = state.copyWith(elecAlertEnabled: on);
    AppLog.d('生活', '电费余额提醒${on ? '开启' : '关闭'}');
    await _persist(state);
  }

  /// 余额告警线：低于该金额（元）时提醒，可取 1~999，保留一位小数。
  Future<void> setElecAlertAmount(double amount) async {
    final n = double.parse(amount.clamp(1, 999).toStringAsFixed(1));
    if (state.elecAlertAmount == n) return;
    state = state.copyWith(elecAlertAmount: n);
    AppLog.d('生活', '电费余额告警线改为 ¥$n');
    await _persist(state);
  }

  /// 用户自定义各节上课 / 下课时间
  Future<void> setSectionTimes(List<SectionTime> times) async {
    final list = [...times]..sort((a, b) => a.section.compareTo(b.section));
    SectionTimes.apply(list);
    state = state.copyWith(sectionTimes: List.unmodifiable(list));
    AppLog.d('设置', '课程时间已更新');
    await _persist(state);
    // 上课提醒按新时间重排，桌面小组件立即重绘
    await LessonNotifier.reschedule();
    await HomeWidgetSync.refresh();
  }

  /// 自定义背景（风格 / 动态取色 / 图片 / 模糊）
  Future<void> setBackgroundStyle(String style) async {
    state = state.copyWith(backgroundStyle: style);
    AppLog.d('设置', '背景风格改为 $style');
    await _persist(state);
  }

  /// 选内置主题：背景图与品牌种子色成套切换
  Future<void> setThemePreset(ThemePreset preset) async {
    if (state.backgroundStyle == 'theme' &&
        state.backgroundPreset == preset.id) {
      return;
    }
    state = state.copyWith(
      backgroundStyle: 'theme',
      backgroundPreset: preset.id,
    );
    AppLog.d('设置', '切换主题「${preset.name}」');
    await _persist(state);
  }

  Future<void> setDynamicColor(bool on) async {
    // 开启取色时先把采样算好，避免主题色在首屏后再跳一次。
    if (on &&
        state.backgroundStyle == 'image' &&
        state.backgroundImage.isNotEmpty &&
        state.bgSamplePath != state.backgroundImage) {
      await _refreshImageSample(state.backgroundImage);
    }
    state = state.copyWith(dynamicColor: on);
    AppLog.d('设置', '背景取色${on ? '开启' : '关闭'}');
    await _persist(state);
  }

  /// 最多保留的本地背景图数量，避免私有目录无限膨胀
  static const int maxBackgroundImages = 12;

  /// 导入一张新背景：插到列表最前并立即切换为图片背景
  Future<bool> addBackgroundImage(String path) async =>
      (await addBackgroundImages([path])) > 0;

  /// 批量导入（系统选择器多选）：保持用户选择顺序，首张设为当前背景；
  /// 去重并按 [maxBackgroundImages] 截断，返回实际新增张数。
  Future<int> addBackgroundImages(List<String> paths) async {
    final incoming = <String>[];
    for (final raw in paths) {
      final p = raw.trim();
      if (p.isEmpty || incoming.contains(p)) continue;
      incoming.add(p);
    }
    if (incoming.isEmpty) return 0;
    final list = [...state.backgroundImages];
    final added = <String>[];
    for (final p in incoming.reversed) {
      if (!list.contains(p) && list.length >= maxBackgroundImages) continue;
      list
        ..remove(p)
        ..insert(0, p);
      added.insert(0, p);
    }
    if (added.isEmpty) return 0;
    final sample = await imageSampleFor(added.first);
    state = state.copyWith(
      backgroundImages: List.unmodifiable(list),
      backgroundImage: added.first,
      backgroundStyle: 'image',
      bgSamplePath: added.first,
      bgSampleSeed: sample?.seed?.toARGB32(),
      bgSampleLuminance: sample?.luminance ?? 0.5,
    );
    AppLog.d('设置', '新增背景图片 ${added.length} 张，共 ${list.length} 张');
    await _persist(state);
    return added.length;
  }

  Future<void> selectBackgroundImage(String path) async {
    if (!state.backgroundImages.contains(path)) return;
    if (state.backgroundImage == path && state.backgroundStyle == 'image') {
      return;
    }
    final keepSample = state.bgSamplePath == path;
    state = keepSample
        ? state.copyWith(backgroundImage: path, backgroundStyle: 'image')
        : await _withImageSample(
            state.copyWith(backgroundImage: path, backgroundStyle: 'image'),
            path,
          );
    AppLog.d('设置', '切换背景图片');
    await _persist(state);
  }

  /// 计算 [path] 的采样值并写进 [base]，返回新设置。
  Future<AppSettings> _withImageSample(AppSettings base, String path) async {
    final sample = await imageSampleFor(path);
    return base.copyWith(
      bgSamplePath: path,
      bgSampleSeed: sample?.seed?.toARGB32(),
      bgSampleLuminance: sample?.luminance ?? 0.5,
    );
  }

  /// 移除一张背景：删除应用私有目录里的副本；若删的是当前图，
  /// 自动切到剩余第一张，全部删完则回到默认纯色底。
  Future<void> removeBackgroundImage(String path) async {
    if (!state.backgroundImages.contains(path)) return;
    final list = [...state.backgroundImages]..remove(path);
    var selected = state.backgroundImage;
    var style = state.backgroundStyle;
    if (selected == path) {
      selected = list.isEmpty ? '' : list.first;
      if (list.isEmpty) {
        style = 'ink';
      }
    }
    var next = state.copyWith(
      backgroundImages: List.unmodifiable(list),
      backgroundImage: selected,
      backgroundStyle: style,
    );
    if (selected.isEmpty) {
      next = next.copyWith(
        bgSamplePath: '',
        bgSampleSeed: null,
        bgSampleLuminance: null,
      );
    } else if (next.bgSamplePath != selected) {
      next = await _withImageSample(next, selected);
    }
    state = next;
    AppLog.d('设置', '移除背景图片，剩余 ${list.length} 张');
    await _persist(state);
    // 只删应用自己复制到 backgrounds/ 的副本，避免误删相册原图
    try {
      final f = File(path);
      if (f.parent.path.endsWith('backgrounds') && await f.exists()) {
        await f.delete();
      }
    } catch (_) {}
  }

  /// 清空全部背景图（存储页清理用）
  Future<void> clearBackgroundImages() async {
    state = state.copyWith(
      backgroundImages: const [],
      backgroundImage: '',
      backgroundStyle: 'ink',
      bgSamplePath: '',
      bgSampleSeed: null,
      bgSampleLuminance: null,
    );
    AppLog.d('设置', '清除全部背景图片');
    await _persist(state);
  }

  Future<void> setBackgroundBlur(double v) async {
    state = state.copyWith(backgroundBlur: v.clamp(0, 30));
    AppLog.d('设置', '背景模糊 ${v.toStringAsFixed(0)}');
    await _persist(state);
  }

  /// 仅保留本地文件路径；http(s) 链接视为无效。
  static String _localOnly(String v) =>
      v.startsWith('http://') || v.startsWith('https://') ? '' : v;

  /// 解析背景图列表：只留仍存在的本地文件，去重；列表为空时把旧版单图迁移进来。
  static List<String> _decodeBackgroundImages(String? raw, String legacy) {
    final list = <String>[];
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final v in decoded) {
            if (v is! String) continue;
            final p = _localOnly(v.trim());
            if (p.isEmpty || list.contains(p)) continue;
            if (File(p).existsSync()) list.add(p);
          }
        }
      } catch (_) {}
    }
    if (list.isEmpty && legacy.isNotEmpty && File(legacy).existsSync()) {
      list.add(legacy);
    }
    return List.unmodifiable(list);
  }

  /// 把提醒配置同步到通知模块（排程时使用）
  void _syncNotifier(AppSettings s) {
    LessonNotifier.lessonEnabled = s.remindEnabled;
    LessonNotifier.examEnabled = s.examRemindEnabled;
    LessonNotifier.remindMinutes = s.remindMinutes;
    LessonNotifier.examRemindMinutes = s.examRemindMinutes;
  }
}

final settingsProvider = NotifierProvider<SettingsController, AppSettings>(
  SettingsController.new,
);
