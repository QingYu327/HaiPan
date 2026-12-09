import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../tokens/app_motion.dart';
import '../tokens/app_space.dart';

/// 弹性开关：轨道颜色过渡 + 滑块中段拉伸，松手轻微超调。
class AppSwitch extends StatelessWidget {
  const AppSwitch({
    super.key,
    required this.value,
    this.onChanged,
    this.haptic = true,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final bool haptic;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = onChanged != null;
    final duration = AppMotion.scaled(context, AppMotion.medium2);
    final track = Color.lerp(
      scheme.surfaceContainerHighest,
      scheme.primary,
      value ? 1 : 0,
    );

    return Semantics(
      toggled: value,
      enabled: enabled,
      button: true,
      child: Opacity(
        opacity: enabled ? 1 : 0.45,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: enabled
              ? () {
                  if (haptic) HapticFeedback.selectionClick();
                  onChanged!(!value);
                }
              : null,
          child: AnimatedContainer(
            duration: duration,
            curve: AppMotion.curveOrLinear(
              context,
              AppMotion.emphasizedDecelerate,
            ),
            width: 52,
            height: 32,
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              color: track,
              borderRadius: BorderRadius.circular(AppRadius.pill),
            ),
            child: TweenAnimationBuilder<double>(
              tween: Tween<double>(end: value ? 1 : 0),
              duration: duration,
              curve: AppMotion.curveOrLinear(context, AppMotion.spring),
              builder: (context, t, _) {
                // 中段最宽，形成按下时的弹性拉伸。
                final stretch = 22 + 6 * (1 - (2 * t - 1).abs());
                return Align(
                  alignment: Alignment(-1 + 2 * t, 0),
                  child: Container(
                    width: stretch,
                    height: 22,
                    decoration: BoxDecoration(
                      color: value ? scheme.onPrimary : scheme.onSurfaceVariant,
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
