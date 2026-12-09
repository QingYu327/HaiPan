import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../util/app_log.dart';

/// 明暗切换动画：旧画面整屏柔和淡出，新主题在下方同步显现。
///
/// 旧版圆形开洞会把背景与卡片分先后露出，观感生硬；改为交叉淡入后
/// 整页（背景、卡片、文字）按同一节奏过渡。截图固定 1× 降低开销。
class ThemeRevealHost extends StatefulWidget {
  const ThemeRevealHost({super.key, required this.child});

  final Widget child;

  static ThemeRevealHostState? _state;

  /// 在 [origin]（全局坐标，预留）处揭示由 [apply] 带来的主题变化。
  static Future<void> reveal(
    Offset origin,
    Future<void> Function() apply,
  ) async {
    final s = _state;
    if (s == null || !s.mounted) {
      await apply();
      return;
    }
    await s._reveal(origin, apply);
  }

  @override
  State<ThemeRevealHost> createState() => ThemeRevealHostState();
}

class ThemeRevealHostState extends State<ThemeRevealHost>
    with SingleTickerProviderStateMixin {
  static const Duration _duration = Duration(milliseconds: 260);
  static const Curve _curve = Curves.easeInOutCubic;

  final GlobalKey _boundaryKey = GlobalKey();
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: _duration,
  );
  ui.Image? _snapshot;
  bool _active = false;

  @override
  void initState() {
    super.initState();
    ThemeRevealHost._state = this;
  }

  @override
  void dispose() {
    if (ThemeRevealHost._state == this) ThemeRevealHost._state = null;
    _controller.dispose();
    _snapshot?.dispose();
    super.dispose();
  }

  Future<void> _reveal(Offset origin, Future<void> Function() apply) async {
    if (_active || MediaQuery.disableAnimationsOf(context)) {
      await apply();
      return;
    }
    final boundary =
        _boundaryKey.currentContext?.findRenderObject()
            as RenderRepaintBoundary?;
    ui.Image? shot;
    if (boundary != null && !boundary.debugNeedsPaint) {
      try {
        // 必须按物理像素截图：1× 截图放大到全屏会把发丝边框和圆角拉成
        // 半透明毛边，与下层新主题叠出彩色杂边（周数胶囊尤其明显）。
        final dpr = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 3.0);
        shot = await boundary.toImage(pixelRatio: dpr);
      } catch (_) {
        // 截图失败就退回无动画切换，不影响功能。
      }
    }
    if (shot == null) {
      await apply();
      return;
    }
    // 先盖住旧画面，再应用新主题，避免切换瞬间露底或闪烁。
    setState(() {
      _snapshot = shot;
      _active = true;
      // 上一轮淡出结束后 controller 停在 1.0（对应不透明度 0）。不在这里
      // 归零的话，封面帧会以全透明渲染，新主题先裸闪一帧、再被截图盖回，
      // 观感就是「切换时闪两下」。
      _controller.value = 0;
    });
    try {
      await WidgetsBinding.instance.endOfFrame;
      await apply();
      if (!mounted) return;
      AppLog.d('外观', '明暗切换柔和过渡 @$origin');
      await _controller.forward(from: 0);
    } finally {
      if (mounted && _active) {
        final old = _snapshot;
        setState(() {
          _active = false;
          _snapshot = null;
        });
        old?.dispose();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(key: _boundaryKey, child: widget.child),
        if (_active && _snapshot != null)
          IgnorePointer(
            child: AnimatedBuilder(
              animation: _controller,
              builder: (context, _) {
                final opacity =
                    1 - _curve.transform(_controller.value.clamp(0.0, 1.0));
                return Opacity(
                  opacity: opacity,
                  child: RawImage(image: _snapshot, fit: BoxFit.fill),
                );
              },
            ),
          ),
      ],
    );
  }
}
