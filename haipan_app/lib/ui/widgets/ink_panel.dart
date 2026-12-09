import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/settings_provider.dart';
import '../../providers/theme_color_provider.dart';
import '../../theme/background_preload.dart';
import '../../theme/ink_tokens.dart';
import '../../theme/theme_presets.dart';

/// 背景：纯白 / 近黑底，或用户自选的图片、内置主题图。
class InkBackground extends ConsumerWidget {
  const InkBackground({super.key, this.child, this.animate = true});

  final Widget? child;

  /// 兼容旧调用：默认底已不再绘制呼吸光晕，此参数保留但不生效。
  final bool animate;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = scheme.brightness == Brightness.dark;
    final settings = ref.watch(settingsProvider);
    final base = scheme.surface;
    // 图片亮度未知时按中间调处理，蒙层取折中浓度。
    final luminance = ref.watch(backgroundLuminanceProvider) ?? 0.5;

    final style = settings.backgroundStyle;
    final preset = style == 'theme'
        ? themePresetById(settings.backgroundPreset)
        : null;
    Widget background;
    if (style == 'image' || preset != null) {
      // 不再整屏平铺一层纱：只留薄的中部底雾，上下两端用定向渐变
      // 压住状态栏/大标题和底部导航，图片主体保持通透。
      // 浅色模式亮图少压；深色模式是浅色文字压在亮图上，亮图必须
      // 明显加重，否则小字（课表节次、日期）会糊在云层里。
      // 浅色模式遇到很深的本地壁纸：按深色壁纸处理——压一层黑纱保证
      // 卡面与文字可读，同时压图文字改用浅色（见 InkPageScaffold）。
      final darkImage = !isDark && style == 'image' && luminance < 0.35;
      final scrim = (isDark || darkImage) ? Colors.black : Colors.white;
      final baseAlpha = isDark
          ? (0.24 + luminance * 0.36).clamp(0.24, 0.62).toDouble()
          : darkImage
          ? 0.38
          : (0.08 + (1 - luminance) * 0.24).clamp(0.08, 0.32).toDouble();
      final media = MediaQuery.maybeOf(context);
      final dpr = media?.devicePixelRatio ?? 2;
      // 与启动期预解码共用同一尺寸，保证命中同一 ImageCache 条目。
      final (w, h) = BackgroundPreload.cacheExtent(
        media?.size ?? const Size(1080, 2400),
        dpr,
      );
      Widget? image;
      if (preset != null) {
        image = Image.asset(
          preset.asset,
          cacheWidth: w,
          cacheHeight: h,
          fit: BoxFit.cover,
          width: double.infinity,
          height: double.infinity,
          errorBuilder: (_, _, _) => const SizedBox.shrink(),
        );
      } else if (settings.backgroundImage.isNotEmpty) {
        image = Image.file(
          File(settings.backgroundImage),
          cacheWidth: w,
          cacheHeight: h,
          fit: BoxFit.cover,
          width: double.infinity,
          height: double.infinity,
          errorBuilder: (_, _, _) => const SizedBox.shrink(),
        );
      }
      if (image != null && settings.backgroundBlur > 0.1) {
        image = ImageFiltered(
          imageFilter: ui.ImageFilter.blur(
            sigmaX: settings.backgroundBlur,
            sigmaY: settings.backgroundBlur,
          ),
          child: image,
        );
      }
      background = _ImageBackdrop(
        image: image,
        fallback: base,
        scrim: scrim,
        baseAlpha: baseAlpha,
      );
    } else {
      // 默认背景：浅色用极浅中性灰；深色跟随澎湃式的纯黑，
      // 让 #1C1C1E 卡面靠一层明度差浮起来，而不是靠描边。
      background = ColoredBox(
        color: isDark ? Colors.black : scheme.surfaceContainer,
      );
    }

    if (child == null) return background;
    return Stack(
      children: [
        Positioned.fill(child: background),
        Positioned.fill(child: child!),
      ],
    );
  }
}

/// 图片背景：仅使用本地图片，模糊按设置叠加。
///
/// 可读性只留一层很薄的中部底雾（[baseAlpha]），不再在上下端叠渐变纱：
/// 整屏压暗容易在深色模式顶部形成一块明显的晕染，文字对比交给卡面与字色。
class _ImageBackdrop extends StatelessWidget {
  const _ImageBackdrop({
    required this.image,
    required this.fallback,
    required this.scrim,
    required this.baseAlpha,
  });

  final Widget? image;
  final Color fallback;
  final Color scrim;
  final double baseAlpha;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        ColoredBox(color: fallback),
        ?image,
        ColoredBox(color: scrim.withValues(alpha: baseAlpha)),
      ],
    );
  }
}

/// 半透明面板：导航胶囊、浮层、需要透出背景的容器。
///
/// 默认 `blur: 0`：只靠半透明 + 描边 + 顶边高光，不做毛玻璃。
class InkGlassPanel extends StatelessWidget {
  const InkGlassPanel({
    super.key,
    required this.child,
    this.fill,
    this.borderRadius,
    this.blur = 0,
    this.borderColor,
    this.shadows,
    this.padding,
    this.liquid = false,
  });

  final Widget child;
  final Color? fill;
  final BorderRadius? borderRadius;
  final double blur;
  final Color? borderColor;
  final List<BoxShadow>? shadows;
  final EdgeInsetsGeometry? padding;

  /// 透明液体玻璃：不做毛玻璃，用高透明底 + 斜向高光 + 白色内描边，
  /// 让背景从面板中直接透出。导航胶囊使用该模式。
  final bool liquid;

  @override
  Widget build(BuildContext context) {
    final ink = context.ink;
    final radius = borderRadius ?? BorderRadius.circular(InkRadius.card);
    final isDark = context.isDark;
    final edge =
        borderColor ??
        (liquid
            ? Colors.white.withValues(alpha: isDark ? 0.26 : 0.85)
            : ink.hairline);

    Widget panel = DecoratedBox(
      decoration: BoxDecoration(
        color: fill ?? ink.cardFill,
        borderRadius: radius,
        border: Border.all(
          color: edge,
          width: liquid ? InkStroke.emphasized : InkStroke.hairline,
        ),
      ),
      child: Stack(
        children: [
          // 液体玻璃的斜向高光：左上更亮，向右下淡出。
          if (liquid)
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: radius,
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        Colors.white.withValues(alpha: isDark ? 0.08 : 0.20),
                        Colors.white.withValues(alpha: isDark ? 0.02 : 0.03),
                        Colors.white.withValues(alpha: isDark ? 0.05 : 0.08),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          // 顶边高光：只留最上面一条，中间亮、两端透明。
          Positioned(
            top: 0,
            left: 12,
            right: 12,
            child: Container(
              height: 1,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(1),
                gradient: LinearGradient(
                  colors: [
                    Colors.white.withValues(alpha: 0),
                    Colors.white.withValues(alpha: isDark ? 0.18 : 0.85),
                    Colors.white.withValues(alpha: 0),
                  ],
                ),
              ),
            ),
          ),
          Padding(padding: padding ?? EdgeInsets.zero, child: child),
        ],
      ),
    );

    if (blur > 0) {
      panel = ClipRRect(
        borderRadius: radius,
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur),
          child: panel,
        ),
      );
    } else {
      panel = ClipRRect(borderRadius: radius, child: panel);
    }
    // 投影必须画在裁剪层外面，否则会被 ClipRRect 一起裁掉。
    if (shadows != null && shadows!.isNotEmpty) {
      panel = DecoratedBox(
        decoration: BoxDecoration(borderRadius: radius, boxShadow: shadows),
        child: panel,
      );
    }
    return panel;
  }
}
