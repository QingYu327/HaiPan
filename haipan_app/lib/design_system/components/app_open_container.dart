import 'package:animations/animations.dart';
import 'package:flutter/material.dart';

import '../tokens/app_motion.dart';
import '../tokens/app_space.dart';

typedef AppOpenContainerClosedBuilder = Widget Function(
  BuildContext context,
  VoidCallback open,
);

typedef AppOpenContainerOpenBuilder = Widget Function(
  BuildContext context,
  VoidCallback close,
);

/// 卡片 → 详情页的共享元素转场（Material container transform）。
///
/// 要求 closedBuilder 与 openBuilder 的根节点视觉连续（同圆角/同背景），
/// 且详情必须是独立路由；bottom sheet / dialog 无法参与该转场。
class AppOpenContainer extends StatelessWidget {
  const AppOpenContainer({
    super.key,
    required this.closedBuilder,
    required this.openBuilder,
    this.closedColor,
    this.openColor,
    this.middleColor,
    this.transitionType = ContainerTransitionType.fade,
    this.useRootNavigator = false,
    this.onClosed,
  });

  final AppOpenContainerClosedBuilder closedBuilder;
  final AppOpenContainerOpenBuilder openBuilder;
  final Color? closedColor;
  final Color? openColor;
  final Color? middleColor;
  final ContainerTransitionType transitionType;
  final bool useRootNavigator;
  final VoidCallback? onClosed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final scaled = AppMotion.scaled(context, AppMotion.container);
    // animations 3.0.0：零时长关闭时 didPop 的延迟测量跑在 dismissed 恢复之后，
    // 源卡片会被永久盖成占位块。减弱动效时用 1ms 近似瞬时切换。
    final duration = scaled == Duration.zero
        ? const Duration(milliseconds: 1)
        : scaled;
    return OpenContainer<void>(
      closedColor: closedColor ?? Colors.transparent,
      openColor: openColor ?? scheme.surface,
      middleColor: middleColor ?? scheme.surface,
      closedElevation: 0,
      openElevation: 0,
      closedShape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.card),
      ),
      openShape: const RoundedRectangleBorder(),
      transitionDuration: duration,
      transitionType: transitionType,
      useRootNavigator: useRootNavigator,
      onClosed: (_) => onClosed?.call(),
      closedBuilder: closedBuilder,
      // 详情页内容较多时，转场期间整页参与缩放/淡入；单独分层可避免
      // 与底下的列表反复重绘，减少打开/收回时的掉帧。
      openBuilder: (context, action) =>
          RepaintBoundary(child: openBuilder(context, () => action())),
    );
  }
}
