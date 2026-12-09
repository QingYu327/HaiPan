import 'package:flutter/material.dart';

import '../tokens/app_motion.dart';

/// 数字滚动：值变化时从旧值补间到新值，用于成绩、绩点、倒计时等。
class AppNumberTicker extends StatelessWidget {
  const AppNumberTicker({
    super.key,
    required this.value,
    this.decimals = 0,
    this.style,
    this.prefix = '',
    this.suffix = '',
  });

  final num value;
  final int decimals;
  final TextStyle? style;
  final String prefix;
  final String suffix;

  @override
  Widget build(BuildContext context) {
    final reduce = AppMotion.reduced(context);
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: value.toDouble()),
      duration: reduce
          ? Duration.zero
          : AppMotion.scaled(context, AppMotion.long1),
      curve: AppMotion.curveOrLinear(context, AppMotion.emphasizedDecelerate),
      builder: (context, v, _) =>
          Text('$prefix${v.toStringAsFixed(decimals)}$suffix', style: style),
    );
  }
}
