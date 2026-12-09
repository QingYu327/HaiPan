/// v2 间距 / 圆角令牌。
///
/// 与现有 `InkSpacing` / `InkRadius` 数值一致，便于逐页替换时视觉不跳变；
/// 新页面只允许引用这里的令牌，不再出现裸数值。
abstract final class AppSpace {
  static const double xxs = 2;
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 20;
  static const double xxl = 24;
  static const double xxxl = 32;
  static const double huge = 40;
}

abstract final class AppRadius {
  static const double card = 22;
  static const double control = 12;
  static const double sheet = 28;
  static const double pill = 999;
}
