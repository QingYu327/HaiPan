import 'package:flutter/widgets.dart';

/// 切页重播入场信号。
///
/// shell 每次把某个 tab 切到前台时递增该页的 [epoch]，页面里的
/// [InkStaggerIn] 会据此重播一次错峰入场；[active] 为 false 时
/// 后台页（Offstage）不参与重播，避免白跑动画。
class InkEntranceScope extends InheritedWidget {
  const InkEntranceScope({
    super.key,
    required this.epoch,
    required this.active,
    required super.child,
  });

  final int epoch;
  final bool active;

  static InkEntranceScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<InkEntranceScope>();

  @override
  bool updateShouldNotify(InkEntranceScope oldWidget) =>
      epoch != oldWidget.epoch || active != oldWidget.active;
}
