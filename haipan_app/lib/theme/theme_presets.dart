import 'package:flutter/material.dart';

/// 内置主题：一张背景图 + 一套按图设计的品牌种子色。
///
/// 主题名直接取图片文件名；种子色从画面主色中挑一个在纸底/暗底上
/// 仍有足够辨识度的中间调，避免直接从亮部取色导致文字发虚。
class ThemePreset {
  const ThemePreset({
    required this.id,
    required this.name,
    required this.asset,
    required this.seed,
    required this.luminance,
  });

  final String id;
  final String name;
  final String asset;
  final Color seed;

  /// 图片平均亮度（0~1），供蒙层自适应浓度。
  final double luminance;
}

const List<ThemePreset> kThemePresets = [
  ThemePreset(
    id: 'damaobatiao',
    name: '呆猫八条',
    asset: 'assets/themes/呆猫八条.jpg',
    seed: Color(0xFF4F7E8C),
    luminance: 0.77,
  ),
  ThemePreset(
    id: 'dafeiyu',
    name: '大肥鱼',
    asset: 'assets/themes/大肥鱼.jpg',
    seed: Color(0xFF5A6DA6),
    luminance: 0.79,
  ),
  ThemePreset(
    id: 'naiwa',
    name: '奶蛙',
    asset: 'assets/themes/奶蛙.jpg',
    seed: Color(0xFF5F819B),
    luminance: 0.77,
  ),
  ThemePreset(
    id: 'shuitunlulu',
    name: '水豚噜噜',
    asset: 'assets/themes/水豚噜噜.jpg',
    seed: Color(0xFFA87444),
    luminance: 0.89,
  ),
  ThemePreset(
    id: 'tuyahei',
    name: '涂鸦小黑猫',
    asset: 'assets/themes/涂鸦小黑猫.jpg',
    seed: Color(0xFF55524D),
    luminance: 0.84,
  ),
  ThemePreset(
    id: 'morandihuahai',
    name: '莫兰迪花海',
    asset: 'assets/themes/莫兰迪花海.jpg',
    seed: Color(0xFFA57379),
    luminance: 0.67,
  ),
  ThemePreset(
    id: 'wulingshuying',
    name: '雾岭疏影图',
    asset: 'assets/themes/雾岭疏影图.jpg',
    seed: Color(0xFFA45E54),
    luminance: 0.91,
  ),
];

ThemePreset? themePresetById(String id) {
  for (final p in kThemePresets) {
    if (p.id == id) return p;
  }
  return null;
}
