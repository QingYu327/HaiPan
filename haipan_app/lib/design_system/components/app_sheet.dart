import 'package:flutter/material.dart';

import '../../theme/ink_tokens.dart';
import '../tokens/app_motion.dart';
import '../tokens/app_space.dart';

/// 详情类底部抽屉：高度贴合内容，内容再多时在 [maxHeightFactor] 内滚动。
///
/// 不按屏幕比例估高度，字段少时不会在下方留一大块空白；
/// 仍支持下拉关闭，但不可上拉撑高（详情内容本身是定长的）。
Future<T?> showFitSheet<T>({
  required BuildContext context,
  required Widget Function(BuildContext context) builder,
  String? title,
  double maxHeightFactor = 0.92,
  bool isDismissible = true,
  bool opaque = true,
}) {
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: false,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.42),
    isDismissible: isDismissible,
    enableDrag: isDismissible,
    sheetAnimationStyle: AnimationStyle(
      duration: AppMotion.scaled(context, AppMotion.medium2),
      reverseDuration: AppMotion.scaled(context, AppMotion.medium1),
      curve: AppMotion.emphasizedDecelerate,
      reverseCurve: AppMotion.emphasizedAccelerate,
    ),
    builder: (sheetContext) {
      final scheme = Theme.of(sheetContext).colorScheme;
      final maxHeight =
          MediaQuery.sizeOf(sheetContext).height * maxHeightFactor;
      return ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Material(
          color: opaque
              ? Color.alphaBlend(sheetContext.ink.cardFill, scheme.surface)
              : sheetContext.ink.cardFill,
          clipBehavior: Clip.antiAlias,
          borderRadius: const BorderRadius.vertical(
            top: Radius.circular(AppRadius.sheet),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: AppSpace.sm),
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.35),
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                ),
              ),
              if (title != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpace.xl,
                    AppSpace.md,
                    AppSpace.xl,
                    AppSpace.sm,
                  ),
                  child: Text(
                    title,
                    style: Theme.of(sheetContext).textTheme.titleLarge,
                  ),
                )
              else
                const SizedBox(height: AppSpace.sm),
              Flexible(
                child: SingleChildScrollView(
                  padding: EdgeInsets.only(
                    bottom: MediaQuery.viewPaddingOf(sheetContext).bottom,
                  ),
                  child: builder(sheetContext),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

/// 标准底部抽屉：圆角顶面 + 拖拽把手 + 分档吸附，内容自行滚动手柄。
///
/// 内容构建器收到的 ScrollController 必须交给滚动组件，才能与拖拽联动。
Future<T?> showAppSheet<T>({
  required BuildContext context,
  required Widget Function(BuildContext context, ScrollController controller)
  builder,
  String? title,
  double initialSize = 0.55,
  double minSize = 0.3,
  double maxSize = 0.92,
  List<double>? snapSizes,
  bool isDismissible = true,

  /// 不透明纸面：详情类弹窗用实白底，与课程卡一致，避免透出下层内容。
  bool opaque = false,
}) {
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    // 抽屉自己画拖把手；主题里的 showDragHandle 会在透明背景上方
    // 再飘一条把手，出现「两条小横条」。
    showDragHandle: false,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.42),
    isDismissible: isDismissible,
    enableDrag: isDismissible,
    sheetAnimationStyle: AnimationStyle(
      duration: AppMotion.scaled(context, AppMotion.medium2),
      reverseDuration: AppMotion.scaled(context, AppMotion.medium1),
      curve: AppMotion.emphasizedDecelerate,
      reverseCurve: AppMotion.emphasizedAccelerate,
    ),
    builder: (sheetContext) {
      final scheme = Theme.of(sheetContext).colorScheme;
      return DraggableScrollableSheet(
        initialChildSize: initialSize,
        minChildSize: minSize,
        maxChildSize: maxSize,
        snap: true,
        snapSizes: snapSizes,
        expand: false,
        builder: (context, controller) => Material(
          color: opaque
              ? Color.alphaBlend(
                  sheetContext.ink.cardFill,
                  sheetContext.scheme.surface,
                )
              : sheetContext.ink.cardFill,
          clipBehavior: Clip.antiAlias,
          borderRadius: const BorderRadius.vertical(
            top: Radius.circular(AppRadius.sheet),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: AppSpace.sm),
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.35),
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                ),
              ),
              if (title != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpace.xl,
                    AppSpace.md,
                    AppSpace.xl,
                    AppSpace.sm,
                  ),
                  child: Text(
                    title,
                    style: Theme.of(sheetContext).textTheme.titleLarge,
                  ),
                )
              else
                const SizedBox(height: AppSpace.sm),
              Expanded(child: builder(context, controller)),
            ],
          ),
        ),
      );
    },
  );
}
