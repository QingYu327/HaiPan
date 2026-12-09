import 'package:flutter/material.dart';

import 'app_quality.dart';

/// v2 动效令牌：对齐 Material 3 的时长与曲线。
///
/// 所有组件必须通过 [scaled] / [curveOrLinear] 取值，确保系统
/// 「减弱动态效果」开启时动画归零。
abstract final class AppMotion {
  static const Duration short1 = Duration(milliseconds: 100);
  static const Duration short2 = Duration(milliseconds: 150);
  static const Duration medium1 = Duration(milliseconds: 200);
  static const Duration medium2 = Duration(milliseconds: 300);
  static const Duration long1 = Duration(milliseconds: 400);
  static const Duration long2 = Duration(milliseconds: 500);

  /// 卡片展开 / 页面转场：修读类别这类整卡展开需要更从容的节奏，
  /// 400ms 让卡片铺开与收回都看得清，又不会拖成慢动作。
  static const Duration container = Duration(milliseconds: 400);

  /// M3 emphasized 减速：进入、展开。
  static const Curve emphasizedDecelerate = Cubic(0.05, 0.7, 0.1, 1.0);

  /// M3 emphasized 加速：退出、收起。
  static const Curve emphasizedAccelerate = Cubic(0.3, 0.0, 0.8, 0.15);

  /// M3 standard：尺寸、位置等常规变化。
  static const Curve standard = Cubic(0.2, 0.0, 0.0, 1.0);

  /// 轻微超调，仅用于缩放/位移，不用于透明度。
  static const Curve spring = Curves.easeOutBack;

  static bool reduced(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context);

  static Duration scaled(BuildContext context, Duration duration) {
    if (reduced(context)) return Duration.zero;
    final scale = AppQualityConfig.of(AppQualityScope.of(context))
        .animationScale;
    return duration * scale;
  }

  static Curve curveOrLinear(BuildContext context, Curve curve) =>
      reduced(context) ? Curves.linear : curve;
}
