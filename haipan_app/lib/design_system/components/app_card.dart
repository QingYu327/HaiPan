import 'package:flutter/material.dart';

import '../../theme/ink_tokens.dart';
import '../tokens/app_space.dart';

/// 卡片实底纸面：半透明 cardFill 叠到页面底色上，得到不受壁纸影响的近白/近黑卡面。
Color appCardFill(BuildContext context) =>
    Color.alphaBlend(context.ink.cardFill, context.scheme.surface);

/// v2 标准卡片：一个功能 / 一组信息的容器。
///
/// 卡片只承载 1~2 行摘要和一个主操作；高密度详情放进详情页。
class AppCard extends StatelessWidget {
  const AppCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(AppSpace.lg),
    this.onTap,
    this.color,
    this.borderRadius,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;
  final Color? color;
  final BorderRadius? borderRadius;

  @override
  Widget build(BuildContext context) {
    final ink = context.ink;
    final radius = borderRadius ?? BorderRadius.circular(AppRadius.card);
    final content = Padding(padding: padding, child: child);
    return DecoratedBox(
      // 卡片靠一层冷灰柔影浮起，描边只做轻微收边，避免纸面背景上发虚。
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF2B3440)
                .withValues(alpha: context.isDark ? 0.30 : 0.045),
            blurRadius: 22,
            spreadRadius: -6,
            offset: const Offset(0, 10),
          ),
          BoxShadow(
            color: const Color(0xFF2B3440)
                .withValues(alpha: context.isDark ? 0.16 : 0.02),
            blurRadius: 4,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: Material(
        color: color ?? appCardFill(context),
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(
            color: ink.hairline.withValues(alpha: 0.55),
            width: 0.8,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: onTap == null
            ? content
            : InkWell(onTap: onTap, borderRadius: radius, child: content),
      ),
    );
  }
}
