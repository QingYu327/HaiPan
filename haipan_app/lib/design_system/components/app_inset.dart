import 'package:flutter/material.dart';

import '../../theme/ink_tokens.dart';
import '../tokens/app_space.dart';

/// 卡内嵌板：比白卡低一层的淡色底，用来把一组指标/摘要收在一起。
///
/// 参考健康类应用的「白色大卡 + 浅色内层」组合；颜色取主色的极低透明度，
/// 与纸面背景形成一层很轻的冷暖过渡，不另起第三种灰。
class AppInset extends StatelessWidget {
  const AppInset({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(AppSpace.md),
    this.radius = 16,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    final tint = Color.alphaBlend(
      scheme.primary.withValues(alpha: context.isDark ? 0.12 : 0.055),
      context.ink.cardFill,
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: tint,
        borderRadius: BorderRadius.circular(radius),
      ),
      child: Padding(padding: padding, child: child),
    );
  }
}
