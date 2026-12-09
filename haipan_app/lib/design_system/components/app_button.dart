import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../tokens/app_space.dart';

enum AppButtonVariant { filled, tonal, outlined, text }

/// 标准按钮：使用 Material 原生水波，不叠加额外缩放，避免双重反馈。
class AppButton extends StatelessWidget {
  const AppButton({
    super.key,
    required this.label,
    this.onPressed,
    this.icon,
    this.variant = AppButtonVariant.filled,
    this.expand = false,
    this.haptic = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final AppButtonVariant variant;
  final bool expand;
  final bool haptic;

  @override
  Widget build(BuildContext context) {
    final content = Row(
      mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (icon != null) ...[
          Icon(icon, size: 18),
          const SizedBox(width: AppSpace.sm),
        ],
        Text(label),
      ],
    );
    final child = expand
        ? SizedBox(width: double.infinity, child: content)
        : content;
    final onTap = onPressed == null
        ? null
        : () {
            if (haptic) HapticFeedback.lightImpact();
            onPressed!();
          };

    return switch (variant) {
      AppButtonVariant.filled => FilledButton(onPressed: onTap, child: child),
      AppButtonVariant.tonal => FilledButton.tonal(
        onPressed: onTap,
        child: child,
      ),
      AppButtonVariant.outlined => OutlinedButton(
        onPressed: onTap,
        child: child,
      ),
      AppButtonVariant.text => TextButton(onPressed: onTap, child: child),
    };
  }
}
