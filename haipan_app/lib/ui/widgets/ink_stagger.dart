import 'dart:async';

import 'package:flutter/material.dart';

import '../../design_system/tokens/app_quality.dart';
import '../../theme/ink_tokens.dart';
import 'ink_entrance.dart';

/// 卡片弹性入场（课表同款，v4 统一规格）：
///
/// - 时长 340ms，先上浮 5% + 从 0.88 缩放回 1；
/// - 缩放与位移用 [InkMotion.spring]（easeOutBack，越界约 10%），
///   透明度单独走 easeOutCubic，避免越界时整块闪一下；
/// - 按 [index] 错峰 24ms，最多前 10 项参与，长列表后续项直接落定；
/// - 低端机 / 系统关闭动画 / 列表已滚动时不播放，直接呈现终态；
/// - [enabled] 为 false 时直接呈现终态，用于原地换内容；
/// - 位于 [InkEntranceScope] 内时，每次切回该 tab 会重播一次。
///
/// 这组参数以课表课程卡为基准，改动请同步 CHANGELOG 与
/// `agent_qodercn/docs/ink-motion.md`。
class InkStaggerIn extends StatefulWidget {
  const InkStaggerIn({
    super.key,
    required this.index,
    required this.child,
    this.enabled = true,
  });

  final int index;
  final Widget child;

  /// 为 false 时直接呈现终态，用于「只换内容」的原地刷新（如情侣三态切换）。
  final bool enabled;

  @override
  State<InkStaggerIn> createState() => _InkStaggerInState();
}

class _InkStaggerInState extends State<InkStaggerIn>
    with SingleTickerProviderStateMixin {
  static const int _maxAnimated = 10;
  static const Duration _duration = Duration(milliseconds: 340);
  static const Duration _step = Duration(milliseconds: 24);

  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: _duration,
  );
  late final Animation<double> _fade = CurvedAnimation(
    parent: _ctrl,
    curve: Curves.easeOutCubic,
  );
  late final Animation<double> _scale = Tween<double>(
    begin: 0.88,
    end: 1,
  ).animate(CurvedAnimation(parent: _ctrl, curve: InkMotion.spring));
  late final Animation<Offset> _slide = Tween<Offset>(
    begin: const Offset(0, 0.05),
    end: Offset.zero,
  ).animate(CurvedAnimation(parent: _ctrl, curve: InkMotion.spring));

  bool _started = false;
  int? _epoch;
  Timer? _delay;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scope = InkEntranceScope.maybeOf(context);
    final epoch = scope != null && scope.active ? scope.epoch : null;
    if (!_started) {
      _started = true;
      _epoch = epoch;
      _play(initial: true);
    } else if (epoch != null && epoch != _epoch) {
      _epoch = epoch;
      _play(initial: false);
    }
  }

  @override
  void didUpdateWidget(covariant InkStaggerIn oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled && oldWidget.enabled) {
      _delay?.cancel();
      _ctrl.value = 1;
    }
  }

  bool _isScrolled() {
    final position = Scrollable.maybeOf(context)?.position;
    return position != null &&
        position.hasPixels &&
        position.pixels.abs() > 0.5;
  }

  void _play({required bool initial}) {
    _delay?.cancel();
    if (!widget.enabled) {
      _ctrl.value = 1;
      return;
    }
    final enabled =
        widget.index < _maxAnimated &&
        AppQualityScope.configOf(context).stagger &&
        !MediaQuery.disableAnimationsOf(context) &&
        (!initial || !_isScrolled());
    if (!enabled) {
      _ctrl.value = 1;
      return;
    }
    if (!initial) _ctrl.value = 0;
    // 前 9 张按顺序错峰，后面的卡片同时落定，避免满屏一起抢帧。
    _delay = Timer(_step * widget.index.clamp(0, 8), () {
      if (mounted) _ctrl.forward();
    });
  }

  @override
  void dispose() {
    _delay?.cancel();
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _fade,
      child: SlideTransition(
        position: _slide,
        child: ScaleTransition(scale: _scale, child: widget.child),
      ),
    );
  }
}
