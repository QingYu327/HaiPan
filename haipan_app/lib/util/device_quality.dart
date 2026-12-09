import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../design_system/design_system.dart';

/// 读取 Android 原生设备分级；非 Android 或失败时按 standard 处理。
abstract final class DeviceQuality {
  static const MethodChannel _channel = MethodChannel('cn.gdou.xiuhong/device');

  static Future<AppQuality> detect() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return AppQuality.standard;
    }
    try {
      final info = await _channel.invokeMapMethod<String, dynamic>(
        'getQuality',
      );
      return switch (info?['tier']) {
        'low' => AppQuality.low,
        'high' => AppQuality.high,
        _ => AppQuality.standard,
      };
    } catch (_) {
      return AppQuality.standard;
    }
  }
}
