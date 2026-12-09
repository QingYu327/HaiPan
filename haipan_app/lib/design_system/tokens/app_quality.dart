import 'package:flutter/widgets.dart';

/// 设备视觉质量档。由应用层探测设备后通过 [AppQualityScope] 注入。
enum AppQuality { low, standard, high }

/// 每一档对应的效果开关。低端机不是「少一点动画」，而是直接关掉高成本效果。
@immutable
class AppQualityConfig {
  const AppQualityConfig({
    required this.quality,
    required this.blur,
    required this.shadows,
    required this.stagger,
    required this.particles,
    required this.animationScale,
    required this.imageCacheMb,
  });

  final AppQuality quality;
  final bool blur;
  final bool shadows;
  final bool stagger;
  final bool particles;

  /// 时长缩放，low 档缩短动画，减少等待与掉帧窗口。
  final double animationScale;

  /// 图片解码缓存上限，low 档收紧。
  final int imageCacheMb;

  static const AppQualityConfig low = AppQualityConfig(
    quality: AppQuality.low,
    blur: false,
    shadows: false,
    stagger: false,
    particles: false,
    animationScale: 0.7,
    imageCacheMb: 50,
  );

  static const AppQualityConfig standard = AppQualityConfig(
    quality: AppQuality.standard,
    blur: true,
    shadows: true,
    stagger: true,
    particles: false,
    animationScale: 1.0,
    imageCacheMb: 100,
  );

  static const AppQualityConfig high = AppQualityConfig(
    quality: AppQuality.high,
    blur: true,
    shadows: true,
    stagger: true,
    particles: true,
    animationScale: 1.0,
    imageCacheMb: 160,
  );

  static AppQualityConfig of(AppQuality quality) => switch (quality) {
    AppQuality.low => low,
    AppQuality.standard => standard,
    AppQuality.high => high,
  };
}

/// 把质量档挂到树上；未挂载时一律按 standard 处理。
class AppQualityScope extends InheritedWidget {
  const AppQualityScope({
    super.key,
    required this.quality,
    required super.child,
  });

  final AppQuality quality;

  static AppQuality? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppQualityScope>()?.quality;

  static AppQuality of(BuildContext context) =>
      maybeOf(context) ?? AppQuality.standard;

  static AppQualityConfig configOf(BuildContext context) =>
      AppQualityConfig.of(of(context));

  @override
  bool updateShouldNotify(AppQualityScope oldWidget) =>
      quality != oldWidget.quality;
}
