import 'package:flutter/foundation.dart';

/// 二级路由深度 → 底部导航可见性。
///
/// 每推入一个 [InkPageRoute] 就隐藏一次（导航向下滑出）；最后一个二级页
/// 退场、路由被销毁后才恢复（导航快速上浮）。用深度计数而不是布尔值，
/// 是为了「详情页里再开详情页」时，返回上一层不会提前把导航带回来。
class InkNavVisibility {
  InkNavVisibility._();

  static final InkNavVisibility instance = InkNavVisibility._();

  final ValueNotifier<bool> hidden = ValueNotifier<bool>(false);

  int _depth = 0;

  void enter() {
    _depth++;
    if (!hidden.value) hidden.value = true;
  }

  void leave() {
    if (_depth > 0) _depth--;
    if (_depth == 0 && hidden.value) hidden.value = false;
  }
}
