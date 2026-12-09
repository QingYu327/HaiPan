/// 水墨淡雅设计令牌（自建副本）
///
/// 数值取自个人 ink_kit 1.1.0，单调一处出口：颜色、间距、圆角、描边、
/// 动效只允许从这里取，业务页面不再写十六进制与手写 fontSize。
library;

import 'package:flutter/material.dart';

/// 固定色板（不做 Material You 动态取色）。
///
/// v4：暖纸底 + 莫兰迪雾蓝 + 暖灰文字；关键正文/次要文字均按纸底
/// 与白卡两种背景校准对比度，图片背景另有薄纱垫底。
abstract final class InkColors {
  // ---- 基色 ----
  static const Color inkBlueDeep = Color(0xFF333B42);
  static const Color inkSky = Color(0xFF94AABA);
  static const Color inkMist = Color(0xFFE9EDF0);

  /// 品牌主色：莫兰迪雾蓝，冷调、低饱和；比 v3 略深一档，纸底上可读。
  static const Color primary = Color(0xFF567082);
  static const Color primaryDark = Color(0xFFA9BECD);

  static const Color accent = inkSky;
  static const Color accentDark = Color(0xFFB8CAD6);

  static const LinearGradient brandGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFF6E8899), Color(0xFFA9BCC8)],
  );

  static const LinearGradient brandGradientDark = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFF3C515E), Color(0xFF6B828F)],
  );

  // ---- 语义色（低饱和，不随品牌色变化）----
  static const Color success = Color(0xFF5E7A62);
  static const Color successDark = Color(0xFF9DBFA1);
  static const Color warning = Color(0xFFA0794C);
  static const Color warningDark = Color(0xFFD8B486);
  static const Color danger = Color(0xFFA4635B);
  static const Color dangerDark = Color(0xFFD79B93);
  static const Color info = primary;
  static const Color infoDark = primaryDark;
  static const Color disabled = Color(0xFFA7ACB0);
  static const Color disabledDark = Color(0xFF5E686F);

  // ---- 浅色：纯白底 + 中性灰阶，配雾蓝主色与墨黑文字 ----
  static const Color lightBackground = Color(0xFFFFFFFF);
  static const Color lightSurface = Color(0xFFFFFFFF);
  // 页面底比卡片低一档：白卡浮在浅灰纸上，边界不靠描边也看得清。
  static const Color lightSurfaceContainer = Color(0xFFEFEFF2);
  static const Color lightSurfaceVariant = Color(0xFFE6E7EA);
  static const Color lightPrimaryContainer = Color(0xFFE9EEF2);
  static const Color lightOnPrimaryContainer = Color(0xFF2C3B44);
  static const Color lightOnPrimary = Color(0xFFFFFFFF);
  static const Color lightOnSecondary = Color(0xFFFFFFFF);
  static const Color lightOnSurface = Color(0xFF1B1B1D);
  static const Color lightOnSurfaceVariant = Color(0xFF6B6B70);
  static const Color lightOutline = Color(0xFFDDDDDF);
  static const Color lightOutlineVariant = Color(0xFFECECEE);

  // ---- 深色：中性墨夜 ----
  // 底与卡拉开约 1.5 个明度台阶：底不用纯黑，卡面也不再贴着底色。
  static const Color darkBackground = Color(0xFF141417);
  static const Color darkSurface = Color(0xFF1C1C20);
  static const Color darkSurfaceContainer = Color(0xFF26262A);
  static const Color darkSurfaceVariant = Color(0xFF303035);
  static const Color darkPrimaryContainer = Color(0xFF2C3B45);
  static const Color darkOnPrimaryContainer = Color(0xFFD9E4EB);
  static const Color darkOnPrimary = Color(0xFF0F1A20);
  static const Color darkOnSecondary = Color(0xFF0F1A20);
  static const Color darkOnSurface = Color(0xFFEDEDEE);
  static const Color darkOnSurfaceVariant = Color(0xFFB9B9BE);
  static const Color darkOutline = Color(0xFF3A3A3C);
  static const Color darkOutlineVariant = Color(0xFF262628);
}

/// 间距阶梯（只用 4 的倍数，页面左右统一 16）。
abstract final class InkSpacing {
  static const double xs = 4;
  static const double s = 8;
  static const double m = 12;
  static const double l = 16;
  static const double xl = 20;
  static const double xxl = 24;
  static const double xxxl = 32;

  static const EdgeInsets page = EdgeInsets.symmetric(horizontal: l);
}

abstract final class InkRadius {
  static const double card = 16;
  static const double control = 12;
  static const double sheet = 16;
  static const double fab = 18;
  static const double pill = 999;
}

abstract final class InkStroke {
  /// 0.6dp 在高 dpi 上落成 1~2 物理像素，避免换色后出现硬线。
  static const double hairline = 0.6;
  static const double emphasized = 1.0;
}

abstract final class InkMotion {
  static const Duration fast = Duration(milliseconds: 160);
  static const Duration normal = Duration(milliseconds: 300);
  static const Duration tabSwitch = Duration(milliseconds: 320);
  static const Duration slow = Duration(milliseconds: 520);
  static const Duration noticeExpand = Duration(milliseconds: 220);
  static const Duration noticeCollapse = Duration(milliseconds: 180);

  /// 页面转场：进场略长、退场更短，节奏平缓不拖沓。
  /// 与 [InkPageRoute] 的实际取值保持一致。
  static const Duration pageIn = Duration(milliseconds: 320);
  static const Duration pageOut = Duration(milliseconds: 220);

  /// 底部弹层：比普通页面稍长一点，收尾更有「落定」感。
  static const Duration sheet = Duration(milliseconds: 340);

  static const Curve standard = Curves.easeOutCubic;
  static const Curve emphasized = Curves.fastOutSlowIn;

  /// 安卓 17 式弹性：只用于缩放/位移，不用于透明度，避免越界。
  static const Curve spring = Curves.easeOutBack;

  /// 安卓 17 式减速：长尾收束，适合大面积页面进场。
  static const Curve decelerate = Curves.easeOutQuint;

  /// 更明显的落定回弹，仅用于导航胶囊等小面积位移。
  static const Curve floatSpring = _FloatSpringCurve();
}

/// easeOutBack 的柔和版：越界约 6%，大面积移动也不晃。
class _FloatSpringCurve extends Curve {
  const _FloatSpringCurve();

  @override
  double transformInternal(double t) {
    const overshoot = 1.08;
    final u = t - 1;
    return 1 + u * u * ((overshoot + 1) * u + overshoot);
  }
}

abstract final class InkGlass {
  static const double cardFillLight = 0.84;
  static const double cardFillDark = 0.76;

  static const double navHeight = 56;

  /// 左右取 16，与页面卡片内边距一致；底部留白 26，
  /// 既避开手势条，又不会让悬浮胶囊悬得太高。
  static const double navMargin = 16;
  static const double navBottomMargin = 26;

  /// 参考图是圆角方形（连续曲率感），不是全胶囊：半径约为栏高的 0.38。
  static const double navRadius = 21;

  /// 悬浮胶囊：高模糊毛玻璃，内容与卡片从条下透出柔和色块。
  static const double navBlur = 26;

  /// 毛玻璃底色：浅色为半透明白，深色为半透明中性灰。
  /// 深色不再用接近纯黑的填充：页面底已是纯黑，过暗的胶囊会融进背景。
  static Color navGlassFill(bool isDark) => isDark
      ? const Color(0xFF2E2E33).withValues(alpha: 0.62)
      : Colors.white.withValues(alpha: 0.36);

  /// 选中胶囊：澎湃 OS 4 同款磨砂灰——中性灰半透明，不掺主色。
  /// 浅色模式灰重一档才压得住白玻璃条，深色模式反过来用浅灰提亮。
  static List<Color> navPillGradient(bool isDark, Color primary) => isDark
      ? [
          const Color(0xFFC7CDD4).withValues(alpha: 0.22),
          const Color(0xFFC7CDD4).withValues(alpha: 0.13),
        ]
      : [
          const Color(0xFF6B7480).withValues(alpha: 0.14),
          const Color(0xFF6B7480).withValues(alpha: 0.09),
        ];

  static List<BoxShadow> navPillShadows(bool isDark) => [
    BoxShadow(
      color: Colors.black.withValues(alpha: isDark ? 0.28 : 0.05),
      blurRadius: 24,
      spreadRadius: -6,
      offset: const Offset(0, 7),
    ),
  ];

  /// 纯白导航条的投影：范围大、浓度低，冷灰调，只留一层轻柔悬浮感。
  static List<BoxShadow> navShadows(bool isDark) => [
    BoxShadow(
      color: Color(0xFF2B3440).withValues(alpha: isDark ? 0.32 : 0.08),
      blurRadius: 28,
      spreadRadius: -6,
      offset: const Offset(0, 12),
    ),
    BoxShadow(
      color: Color(0xFF2B3440).withValues(alpha: isDark ? 0.18 : 0.03),
      blurRadius: 8,
      offset: const Offset(0, 3),
    ),
  ];

}

/// 外壳把「底部导航实际占用高度」下发下来，内容页统一从这里取避让值。
class InkNavMetrics extends InheritedWidget {
  const InkNavMetrics({
    super.key,
    required this.bottomInset,
    required this.visible,
    required super.child,
  });

  final double bottomInset;
  final bool visible;

  static InkNavMetrics? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<InkNavMetrics>();

  @override
  bool updateShouldNotify(InkNavMetrics oldWidget) =>
      bottomInset != oldWidget.bottomInset || visible != oldWidget.visible;
}

/// 内容页底部避让：胶囊 + 手势条 + 呼吸间距。
EdgeInsets inkPagePadding(
  BuildContext context, {
  double top = 4,
  double extraBottom = 0,
}) {
  final metrics = InkNavMetrics.maybeOf(context);
  final media = MediaQuery.paddingOf(context).bottom;
  // 在 shell 内：避让胶囊（其高度已含手势条）；独立路由：只避让手势条。
  final navSpace = metrics != null && metrics.visible
      ? metrics.bottomInset
      : media;
  return EdgeInsets.fromLTRB(
    InkSpacing.l,
    top,
    InkSpacing.l,
    navSpace + 24 + extraBottom,
  );
}

/// 课表课程色（莫兰迪低饱和底 + 深色字），按课程名固定分配。
/// 网格里唯一允许出现的多彩颜色，集中到这里方便统一调。
abstract final class InkCourseTints {
  static const List<(Color, Color)> light = [
    (Color(0xFFDDE6EA), Color(0xFF40565F)), // 雾蓝
    (Color(0xFFE0E7DC), Color(0xFF4A5C4C)), // 鼠尾草
    (Color(0xFFECDDD9), Color(0xFF6B4E4A)), // 藕粉
    (Color(0xFFEADFD3), Color(0xFF66513F)), // 陶土
    (Color(0xFFE5E1E9), Color(0xFF534C60)), // 灰紫
    (Color(0xFFDEE7E3), Color(0xFF405C57)), // 青灰
    (Color(0xFFE9E2D6), Color(0xFF5A5040)), // 沙褐
    (Color(0xFFE3E5E2), Color(0xFF4B514E)), // 烟灰
  ];

  static const List<(Color, Color)> dark = [
    (Color(0xFF26343A), Color(0xFFB1C5CE)),
    (Color(0xFF26352A), Color(0xFFB2C7B4)),
    (Color(0xFF3A2F2C), Color(0xFFD4B7B2)),
    (Color(0xFF38312A), Color(0xFFD3C1AA)),
    (Color(0xFF322F3A), Color(0xFFC0B8D0)),
    (Color(0xFF263533), Color(0xFFACC7C0)),
    (Color(0xFF353027), Color(0xFFCCC0A8)),
    (Color(0xFF2C3030), Color(0xFFB8C1BD)),
  ];

  static List<(Color, Color)> of(BuildContext context) =>
      context.isDark ? dark : light;
}

/// 语义色调。低饱和，避免抢走品牌色。
enum InkTone { neutral, info, success, warning, danger }

Color inkToneColor(BuildContext context, InkTone tone) {
  final ink = context.ink;
  return switch (tone) {
    InkTone.neutral => context.scheme.onSurfaceVariant,
    InkTone.info => ink.info,
    InkTone.success => ink.success,
    InkTone.warning => ink.warning,
    InkTone.danger => ink.danger,
  };
}

/// 挂在 ThemeData 上的扩展色板：ColorScheme 表达不了的语义色放这里。
@immutable
class InkPalette extends ThemeExtension<InkPalette> {
  const InkPalette({
    required this.isDark,
    required this.success,
    required this.warning,
    required this.danger,
    required this.info,
    required this.disabled,
    required this.cardFill,
    required this.glassNavFill,
    required this.hairline,
    required this.brandGradient,
    required this.secondaryLabel,
    required this.groupedBackground,
    required this.pressedTint,
    required this.skeleton,
  });

  final bool isDark;
  final Color success;
  final Color warning;
  final Color danger;
  final Color info;
  final Color disabled;
  final Color cardFill;
  final Color glassNavFill;
  final Color hairline;
  final LinearGradient brandGradient;
  final Color secondaryLabel;
  final Color groupedBackground;
  final Color pressedTint;
  final Color skeleton;

  static const InkPalette light = InkPalette(
    isDark: false,
    success: InkColors.success,
    warning: InkColors.warning,
    danger: InkColors.danger,
    info: InkColors.info,
    disabled: InkColors.disabled,
    // 半透明纸面：保留一点壁纸呼吸感，但 95% 白保证卡片与浅灰页面
    // 有明确边界，不再依赖描边区分。
    cardFill: Color(0xF2FFFFFF),
    // 导航会压住滚动内容，半透会让「退出登录」等字影从胶囊下透出来；
    // 胶囊本身保持实底，通透感交给胶囊之间的背景。
    glassNavFill: Color(0xFFFFFFFF),
    hairline: Color(0xFFE6E6E8),
    brandGradient: InkColors.brandGradient,
    secondaryLabel: Color(0xFF6E6E73),
    groupedBackground: Color(0xFFEFEFF2),
    pressedTint: Color(0x0D000000),
    skeleton: Color(0xFFEDEDEF),
  );

  static const InkPalette dark = InkPalette(
    isDark: true,
    success: InkColors.successDark,
    warning: InkColors.warningDark,
    danger: InkColors.dangerDark,
    info: InkColors.infoDark,
    disabled: InkColors.disabledDark,
    // 深色模式浅字压在亮图上最吃亏，卡面保留 95% 厚实度；
    // 页面已是纯黑，卡面取澎湃式的 #1C1C1E，只提亮一档而不发暖。
    cardFill: Color(0xF21C1C1E),
    glassNavFill: Color(0xFF202024),
    hairline: Color(0xFF3B3B40),
    brandGradient: InkColors.brandGradientDark,
    secondaryLabel: Color(0xFFB5B5BA),
    groupedBackground: Color(0xFF1D1D21),
    pressedTint: Color(0x14FFFFFF),
    skeleton: Color(0xFF2A2A2C),
  );

  static InkPalette of(BuildContext context) =>
      Theme.of(context).extension<InkPalette>() ??
      (Theme.of(context).brightness == Brightness.dark ? dark : light);

  @override
  InkPalette copyWith({
    bool? isDark,
    Color? success,
    Color? warning,
    Color? danger,
    Color? info,
    Color? disabled,
    Color? cardFill,
    Color? glassNavFill,
    Color? hairline,
    LinearGradient? brandGradient,
    Color? secondaryLabel,
    Color? groupedBackground,
    Color? pressedTint,
    Color? skeleton,
  }) {
    return InkPalette(
      isDark: isDark ?? this.isDark,
      success: success ?? this.success,
      warning: warning ?? this.warning,
      danger: danger ?? this.danger,
      info: info ?? this.info,
      disabled: disabled ?? this.disabled,
      cardFill: cardFill ?? this.cardFill,
      glassNavFill: glassNavFill ?? this.glassNavFill,
      hairline: hairline ?? this.hairline,
      brandGradient: brandGradient ?? this.brandGradient,
      secondaryLabel: secondaryLabel ?? this.secondaryLabel,
      groupedBackground: groupedBackground ?? this.groupedBackground,
      pressedTint: pressedTint ?? this.pressedTint,
      skeleton: skeleton ?? this.skeleton,
    );
  }

  @override
  InkPalette lerp(ThemeExtension<InkPalette>? other, double t) {
    if (other is! InkPalette) return this;
    return InkPalette(
      isDark: t < 0.5 ? isDark : other.isDark,
      success: Color.lerp(success, other.success, t)!,
      warning: Color.lerp(warning, other.warning, t)!,
      danger: Color.lerp(danger, other.danger, t)!,
      info: Color.lerp(info, other.info, t)!,
      disabled: Color.lerp(disabled, other.disabled, t)!,
      cardFill: Color.lerp(cardFill, other.cardFill, t)!,
      glassNavFill: Color.lerp(glassNavFill, other.glassNavFill, t)!,
      hairline: Color.lerp(hairline, other.hairline, t)!,
      brandGradient: t < 0.5 ? brandGradient : other.brandGradient,
      secondaryLabel: Color.lerp(secondaryLabel, other.secondaryLabel, t)!,
      groupedBackground: Color.lerp(
        groupedBackground,
        other.groupedBackground,
        t,
      )!,
      pressedTint: Color.lerp(pressedTint, other.pressedTint, t)!,
      skeleton: Color.lerp(skeleton, other.skeleton, t)!,
    );
  }
}

/// 组件里最常用的取值，收成 extension。
extension InkContext on BuildContext {
  ColorScheme get scheme => Theme.of(this).colorScheme;
  InkPalette get ink => InkPalette.of(this);
  bool get isDark => Theme.of(this).brightness == Brightness.dark;

  /// 中文/金额类等宽数字。
  TextStyle get tabular =>
      const TextStyle(fontFeatures: [FontFeature.tabularFigures()]);
}

/// 排版阶梯：只用 30 / 22 / 17 / 15 / 13 / 11 六档。
abstract final class InkTextStyles {
  static const TextStyle display = TextStyle(
    fontSize: 30,
    height: 1.2,
    fontWeight: FontWeight.w600,
    letterSpacing: -0.4,
  );

  static const TextStyle title = TextStyle(
    fontSize: 22,
    height: 1.25,
    fontWeight: FontWeight.w600,
    letterSpacing: -0.3,
  );

  static const TextStyle section = TextStyle(
    fontSize: 17,
    height: 1.3,
    fontWeight: FontWeight.w600,
    letterSpacing: -0.2,
  );

  static const TextStyle body = TextStyle(
    fontSize: 15,
    height: 1.45,
    fontWeight: FontWeight.w400,
  );

  static const TextStyle bodyStrong = TextStyle(
    fontSize: 15,
    height: 1.45,
    fontWeight: FontWeight.w500,
  );

  static const TextStyle caption = TextStyle(
    fontSize: 13,
    height: 1.35,
    fontWeight: FontWeight.w400,
  );

  static const TextStyle label = TextStyle(
    fontSize: 11,
    height: 1.25,
    fontWeight: FontWeight.w500,
    letterSpacing: 0.1,
  );

  /// 课表网格等紧凑场景。
  static const TextStyle micro = TextStyle(
    fontSize: 10,
    height: 1.2,
    fontWeight: FontWeight.w500,
  );

  static const TextStyle nano = TextStyle(
    fontSize: 9,
    height: 1.1,
    fontWeight: FontWeight.w500,
  );

  static const TextStyle number = TextStyle(
    fontSize: 28,
    height: 1.1,
    fontWeight: FontWeight.w600,
    letterSpacing: -0.2,
    fontFeatures: [FontFeature.tabularFigures()],
  );
}

/// 把 [InkTextStyles] 落成 ColorScheme 的 TextTheme。
TextTheme buildInkTextTheme(ColorScheme scheme) {
  TextStyle withColor(TextStyle base, Color color) =>
      base.copyWith(color: color);

  final onSurface = scheme.onSurface;
  final variant = scheme.onSurfaceVariant;

  return TextTheme(
    displaySmall: withColor(InkTextStyles.display, onSurface),
    headlineMedium: withColor(InkTextStyles.title, onSurface),
    headlineSmall: withColor(InkTextStyles.section, onSurface),
    titleMedium: withColor(InkTextStyles.bodyStrong, onSurface),
    bodyLarge: withColor(InkTextStyles.body, onSurface),
    bodyMedium: withColor(InkTextStyles.body, onSurface),
    bodySmall: withColor(InkTextStyles.caption, variant),
    labelLarge: withColor(InkTextStyles.bodyStrong, onSurface),
    labelMedium: withColor(InkTextStyles.caption, variant),
    labelSmall: withColor(InkTextStyles.label, variant),
  );
}

extension InkTextContext on BuildContext {
  TextStyle get tsDisplay =>
      InkTextStyles.display.copyWith(color: scheme.onSurface);
  TextStyle get tsTitle =>
      InkTextStyles.title.copyWith(color: scheme.onSurface);
  TextStyle get tsSection =>
      InkTextStyles.section.copyWith(color: scheme.onSurface);
  TextStyle get tsBody => InkTextStyles.body.copyWith(color: scheme.onSurface);
  TextStyle get tsBodyStrong =>
      InkTextStyles.bodyStrong.copyWith(color: scheme.onSurface);
  TextStyle get tsCaption =>
      InkTextStyles.caption.copyWith(color: scheme.onSurfaceVariant);
  TextStyle get tsSecondary =>
      InkTextStyles.caption.copyWith(color: ink.secondaryLabel);
  TextStyle get tsLabel =>
      InkTextStyles.label.copyWith(color: scheme.onSurfaceVariant);
}
