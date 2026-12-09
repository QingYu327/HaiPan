import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';

import '../providers/settings_provider.dart';
import 'theme_presets.dart';

/// 启动期背景预解码。
///
/// 以前是首帧之后才开始解码壁纸、开屏再等它完成，冷启动因此多出
/// 一个「帧 + 解码」的串行等待。这里在设置恢复后立刻开解码，
/// 并与 [InkBackground] 共用同一份 cache 尺寸，命中同一 ImageCache 条目，
/// 开屏结束时图片已经在缓存里，等待时间压到最短。
abstract final class BackgroundPreload {
  static String _key = '';
  static Future<void> _future = Future<void>.value();

  static bool usesImage(AppSettings s) {
    if (s.backgroundStyle == 'theme') {
      return themePresetById(s.backgroundPreset) != null;
    }
    return s.backgroundStyle == 'image' && s.backgroundImage.isNotEmpty;
  }

  /// 与 InkBackground 完全一致的解码尺寸：按 0.9 倍物理像素取整，
  /// 上限 1280×2600，比全分辨率少约两成解码量，观感几乎无差。
  static (int, int) cacheExtent(Size size, double dpr) {
    final w = (size.width * dpr * 0.9).round().clamp(360, 1280);
    final h = (size.height * dpr * 0.9).round().clamp(720, 2600);
    return (w, h);
  }

  static ImageProvider? providerFor(AppSettings s, Size size, double dpr) {
    final (w, h) = cacheExtent(size, dpr);
    final preset = s.backgroundStyle == 'theme'
        ? themePresetById(s.backgroundPreset)
        : null;
    if (preset != null) {
      return ResizeImage(AssetImage(preset.asset), width: w, height: h);
    }
    if (s.backgroundStyle == 'image' && s.backgroundImage.isNotEmpty) {
      return ResizeImage(
        FileImage(File(s.backgroundImage)),
        width: w,
        height: h,
      );
    }
    return null;
  }

  /// 幂等：同一背景只解码一次，重复调用直接复用同一个 Future。
  static Future<void> ensure(AppSettings s, Size size, double dpr) {
    final key =
        '${s.backgroundStyle}|${s.backgroundPreset}|${s.backgroundImage}'
        '|${size.width}x${size.height}@$dpr';
    if (key == _key) return _future;
    _key = key;
    final provider = providerFor(s, size, dpr);
    if (provider == null) return _future = Future<void>.value();
    final completer = Completer<void>();
    final stream = provider.resolve(ImageConfiguration(devicePixelRatio: dpr));
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (_, _) {
        if (!completer.isCompleted) completer.complete();
      },
      onError: (_, _) {
        if (!completer.isCompleted) completer.complete();
      },
    );
    stream.addListener(listener);
    _future = completer.future.whenComplete(
      () => stream.removeListener(listener),
    );
    return _future;
  }
}
