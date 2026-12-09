import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../theme/theme_presets.dart';
import 'settings_provider.dart';

/// 主题种子色（同步读取，启动首帧即为最终值，不再异步跳变）：
/// - 内置主题直接使用按图设计的种子色；
/// - 开启「背景取色」且当前是本地图片背景时，用选中图片时算好的采样值；
/// - 其余返回 null，使用内置莫兰迪配色。
final backgroundSeedProvider = Provider<Color?>((ref) {
  final s = ref.watch(settingsProvider);
  if (s.backgroundStyle == 'theme') {
    return themePresetById(s.backgroundPreset)?.seed;
  }
  if (!s.dynamicColor ||
      s.backgroundStyle != 'image' ||
      s.backgroundImage.isEmpty ||
      s.bgSamplePath != s.backgroundImage) {
    return null;
  }
  final argb = s.bgSampleSeed;
  return argb == null ? null : Color(argb);
});

/// 当前背景图的平均亮度（0~1），用于自适应上下蒙层浓度：
/// 亮图少压、暗图多补，图片本身不必被同一层纱整体洗灰。
final backgroundLuminanceProvider = Provider<double?>((ref) {
  final s = ref.watch(settingsProvider);
  if (s.backgroundStyle == 'theme') {
    return themePresetById(s.backgroundPreset)?.luminance;
  }
  if (s.backgroundStyle != 'image' ||
      s.backgroundImage.isEmpty ||
      s.bgSamplePath != s.backgroundImage) {
    return null;
  }
  return s.bgSampleLuminance;
});

/// 自定义壁纸是否明显偏深。浅色模式下压图文字改用浅色，
/// 背景侧同步换成深色纱，避免黑字糊在暗图上。
///
/// 只针对本地导入的图片：内置主题的配色由预设自行保证。
final backgroundIsDarkProvider = Provider<bool>((ref) {
  final s = ref.watch(settingsProvider);
  if (s.backgroundStyle != 'image' || s.backgroundImage.isEmpty) return false;
  final lum = ref.watch(backgroundLuminanceProvider);
  return lum != null && lum < 0.35;
});
