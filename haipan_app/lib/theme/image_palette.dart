import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// 一张背景图的采样结果：主题种子色 + 平均亮度。
///
/// 背景图只按 48px 宽解码，统计「有色彩、非极亮/极暗」的像素并加权平均，
/// 最后压低饱和度与亮度，保持水墨莫兰迪的低饱和观感。结果按路径缓存。
class ImageSample {
  const ImageSample({required this.seed, required this.luminance});

  /// 用于生成主题色的种子；没有可用彩色像素时为 null。
  final Color? seed;

  /// 不透明像素的平均亮度（0~1）。背景蒙层按它自适应浓度，
  /// 亮图少压、暗图多补，避免所有照片都被同一层纱洗灰。
  final double luminance;
}

final Map<String, ImageSample?> _cache = {};

Future<ImageSample?> _loadSample(String path) async {
  if (path.isEmpty) return null;
  if (_cache.containsKey(path)) return _cache[path];
  try {
    final file = File(path);
    if (!await file.exists()) {
      _cache[path] = null;
      return null;
    }
    final bytes = await file.readAsBytes();
    final codec = await ui.instantiateImageCodec(bytes, targetWidth: 48);
    final frame = await codec.getNextFrame();
    final image = frame.image;
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    image.dispose();
    if (data == null) {
      _cache[path] = null;
      return null;
    }

    final p = data.buffer.asUint8List();
    // 主色簇取色：先按色相直方图找最「显眼」的簇（按饱和度×面积加权），
    // 再只在这个簇附近做加权平均。旧版对全图色相做圆平均，蓝天+黄玩偶+灰路
    // 会互相抵消成灰泥色，主题色与背景明显不符。
    final hs = <double>[];
    final ss = <double>[];
    final vs = <double>[];
    final ws = <double>[];
    var ar = 0.0, ag = 0.0, ab = 0.0, an = 0.0;
    for (var i = 0; i + 3 < p.length; i += 4) {
      if (p[i + 3] < 180) continue;
      final r = p[i].toDouble();
      final g = p[i + 1].toDouble();
      final b = p[i + 2].toDouble();
      ar += r;
      ag += g;
      ab += b;
      an++;
      final max = math.max(r, math.max(g, b));
      final min = math.min(r, math.min(g, b));
      final l = (max + min) / 510.0;
      final s = max <= 0 ? 0.0 : (max - min) / max;
      // 近白/近黑/灰阶像素不参与取色，避免种子被大面积背景底色拉灰。
      if (l < 0.10 || l > 0.94 || s < 0.12) continue;
      hs.add(
        HSVColor.fromColor(Color.fromARGB(255, r.round(), g.round(), b.round()))
            .hue,
      );
      ss.add(s);
      // 中间明度的颜色更像「主体」，过亮过暗的压低权重。
      vs.add(l);
      ws.add(s * s * (1 - (l - 0.62).abs()).clamp(0.15, 1.0));
    }

    final luminance = an > 0
        ? ((0.2126 * ar + 0.7152 * ag + 0.0722 * ab) / (255 * an))
              .clamp(0.0, 1.0)
              .toDouble()
        : 0.5;

    double hue, sat, val;
    if (hs.isNotEmpty) {
      final bins = List<double>.filled(24, 0);
      var total = 0.0;
      for (var i = 0; i < hs.length; i++) {
        bins[((hs[i] / 15).floor()) % 24] += ws[i];
        total += ws[i];
      }
      var peak = 0;
      for (var i = 1; i < 24; i++) {
        if (bins[i] > bins[peak]) peak = i;
      }
      final center = peak * 15.0 + 7.5;
      var hx = 0.0, hy = 0.0, sw = 0.0, vw = 0.0, wsum = 0.0;
      for (var i = 0; i < hs.length; i++) {
        final raw = (hs[i] - center).abs();
        final delta = math.min(raw, 360 - raw);
        if (delta > 45 || (bins[peak] < total * 0.04 && delta > 20)) continue;
        final rad = hs[i] * math.pi / 180;
        final w = ws[i] * (1 - delta / 60).clamp(0.15, 1.0);
        hx += math.cos(rad) * w;
        hy += math.sin(rad) * w;
        sw += ss[i] * w;
        vw += vs[i] * w;
        wsum += w;
      }
      hue = math.atan2(hy, hx) * 180 / math.pi;
      if (hue < 0) hue += 360;
      sat = wsum > 0 ? sw / wsum : 0.35;
      val = wsum > 0 ? vw / wsum : 0.5;
    } else if (an > 0) {
      final hsv = HSVColor.fromColor(
        Color.fromARGB(
          255,
          (ar / an).round(),
          (ag / an).round(),
          (ab / an).round(),
        ),
      );
      hue = hsv.hue;
      sat = hsv.saturation;
      val = hsv.value;
    } else {
      final sample = ImageSample(seed: null, luminance: luminance);
      _cache[path] = sample;
      return sample;
    }

    // 保留主色簇本身的色相，饱和度略提以贴近图片观感（但不放大到刺眼），
    // 明度收在中间区间，保证压在纸底/卡片上仍能看清文字。
    final seed = HSVColor.fromAHSV(
      1,
      hue,
      (sat * 1.18 + 0.06).clamp(0.34, 0.62).toDouble(),
      (val * 0.94 + 0.03).clamp(0.42, 0.60).toDouble(),
    ).toColor();
    final sample = ImageSample(seed: seed, luminance: luminance);
    _cache[path] = sample;
    return sample;
  } catch (_) {
    _cache[path] = null;
    return null;
  }
}

/// 从背景图片提取主题种子色。
Future<Color?> seedColorFromImage(String path) async =>
    (await _loadSample(path))?.seed;

/// 背景图平均亮度（0~1），供蒙层自适应使用。
Future<double?> imageLuminanceFromImage(String path) async =>
    (await _loadSample(path))?.luminance;

/// 一次性取回种子色与亮度，选中图片时预先算好并持久化，冷启动直接读值。
Future<ImageSample?> imageSampleFor(String path) => _loadSample(path);
