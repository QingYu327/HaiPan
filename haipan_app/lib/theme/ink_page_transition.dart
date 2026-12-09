import 'package:flutter/material.dart';

import 'ink_nav_visibility.dart';
import 'ink_tokens.dart';

/// 轻量页面转场：
///
/// - 新页面：淡入 + 轻微上浮，再叠一点弹簧缩放开区分层级；
/// - 去掉整页大量位移与底页压暗，减少真机上的全屏重绘与掉帧；
/// - 退场沿反向曲线快速收回。
///
/// 由 [AppTheme] 注入 `PageTransitionsTheme`，业务侧照常使用
/// `MaterialPageRoute`；iOS 保留系统横滑返回。
class InkPageTransitionsBuilder extends PageTransitionsBuilder {
  const InkPageTransitionsBuilder();

  /// 二级路由的不透明背景（启动时注入，与全局背景保持一致）。
  /// 有它之后新页面整体不透明，淡入过程不会透出底页内容形成残影。
  static Widget Function(BuildContext context)? backdropBuilder;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    return _InkRouteTransition(animation: animation, child: child);
  }
}

/// 二级页路由：入场/退场取 [InkMotion.pageIn] / [InkMotion.pageOut]。
///
/// 推入时立刻通知 shell 收起导航（向下滑出），退场动画走完、路由销毁后
/// 才恢复导航。页面自身的淡入会被推迟到导航基本让出位置之后。
class InkPageRoute<T> extends MaterialPageRoute<T> {
  InkPageRoute({required super.builder, super.settings});

  bool _navEntered = false;

  @override
  Duration get transitionDuration => InkMotion.pageIn;

  @override
  Duration get reverseTransitionDuration => InkMotion.pageOut;

  @override
  TickerFuture didPush() {
    _navEntered = true;
    InkNavVisibility.instance.enter();
    return super.didPush();
  }

  @override
  void dispose() {
    if (_navEntered) {
      _navEntered = false;
      InkNavVisibility.instance.leave();
    }
    super.dispose();
  }
}

class _InkRouteTransition extends StatelessWidget {
  const _InkRouteTransition({required this.animation, required this.child});

  final Animation<double> animation;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // 进场先让导航向下滑出（约 260ms），新页在 38% 之后才淡入；
    // 退场反过来：页面先消失，背景层最后收掉，路由销毁后导航再上浮。
    final fade = CurvedAnimation(
      parent: animation,
      curve: const Interval(0.38, 1, curve: Curves.easeOutCubic),
      reverseCurve: const Interval(0.55, 1, curve: Curves.easeInCubic),
    );
    // 入场：轻微缩放 + 阻尼弹簧上浮（先越过目标位一点再回落），
    // 比单纯缓动更有「弹」一下的手感；透明度不参与回弹，避免闪。
    final motion = CurvedAnimation(
      parent: animation,
      curve: const Interval(0.34, 1),
      reverseCurve: const Interval(0.55, 1, curve: Curves.easeInCubic),
    );
    final scale = Tween<double>(begin: 0.975, end: 1).animate(
      CurvedAnimation(
        parent: animation,
        curve: const Interval(0.34, 1, curve: Curves.easeOutCubic),
        reverseCurve: const Interval(0.55, 1, curve: Curves.easeInCubic),
      ),
    );
    final settle = TweenSequence<double>([
      TweenSequenceItem(
        tween: Tween(
          begin: 0.026,
          end: -0.0035,
        ).chain(CurveTween(curve: Curves.easeOutCubic)),
        weight: 60,
      ),
      TweenSequenceItem(
        tween: Tween(
          begin: -0.0035,
          end: 0.0012,
        ).chain(CurveTween(curve: Curves.easeInOut)),
        weight: 24,
      ),
      TweenSequenceItem(
        tween: Tween(
          begin: 0.0012,
          end: 0.0,
        ).chain(CurveTween(curve: Curves.easeOut)),
        weight: 16,
      ),
    ]).animate(motion);
    final settleOffset = settle.drive(
      Tween<Offset>(begin: Offset.zero, end: const Offset(0, 1)),
    );

    Widget content = ScaleTransition(
      scale: scale,
      child: SlideTransition(
        position: settleOffset,
        child: FadeTransition(
          opacity: fade,
          child: RepaintBoundary(child: child),
        ),
      ),
    );

    // 背景层不是「立即铺满」：先透明，等导航滑出后再快速盖实；
    // 返回时保持到页面退场结束，避免底页与导航提前露出来。
    final backdrop = InkPageTransitionsBuilder.backdropBuilder?.call(context);
    if (backdrop != null) {
      final backdropFade = CurvedAnimation(
        parent: animation,
        curve: const Interval(0.14, 0.55, curve: Curves.easeOut),
        reverseCurve: const Interval(0, 0.55, curve: Curves.easeIn),
      );
      content = Stack(
        fit: StackFit.expand,
        children: [
          FadeTransition(opacity: backdropFade, child: backdrop),
          content,
        ],
      );
    }
    return content;
  }
}
