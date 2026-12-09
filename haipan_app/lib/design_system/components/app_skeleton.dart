import 'package:flutter/material.dart';

import '../tokens/app_motion.dart';
import '../tokens/app_space.dart';

/// 骨架占位：低对比呼吸，加载完成后由调用方替换。
class AppSkeleton extends StatefulWidget {
  const AppSkeleton({
    super.key,
    this.width,
    this.height = 14,
    this.borderRadius,
  });

  final double? width;
  final double height;
  final BorderRadius? borderRadius;

  @override
  State<AppSkeleton> createState() => _AppSkeletonState();
}

class _AppSkeletonState extends State<AppSkeleton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  );

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduce = AppMotion.reduced(context);
    if (reduce) {
      if (_pulse.isAnimating) _pulse.stop();
    } else if (!_pulse.isAnimating) {
      _pulse.repeat(reverse: true);
    }
    final scheme = Theme.of(context).colorScheme;
    final radius = widget.borderRadius ?? BorderRadius.circular(AppSpace.xs);

    return SizedBox(
      width: widget.width ?? double.infinity,
      height: widget.height,
      child: AnimatedBuilder(
        animation: _pulse,
        builder: (context, _) {
          final t = reduce ? 0.45 : 0.25 + 0.35 * _pulse.value;
          return DecoratedBox(
            decoration: BoxDecoration(
              color: scheme.onSurface.withValues(alpha: t * 0.18),
              borderRadius: radius,
            ),
          );
        },
      ),
    );
  }
}
