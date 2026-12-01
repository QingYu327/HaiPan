import 'dart:io';

import 'package:flutter/services.dart';

/// 当前网络类型（Android 原生读取 ConnectivityManager）
class NetworkInfo {
  NetworkInfo._();

  static const _channel = MethodChannel('cn.gdou.xiuhong/net');

  /// 是否仅移动数据（没有 Wi-Fi/有线）。
  /// 取不到网络信息时返回 false，让调用方按“可直连”处理。
  static Future<bool> isCellularOnly() async {
    try {
      final type = await _channel.invokeMethod<String>('networkType');
      return type == 'cellular';
    } catch (_) {
      return false;
    }
  }

  /// 是否有外网（离线时 DNS 直接失败）。
  /// 用于区分「离开校园网但仍有网」和「飞行模式 / 断网」：
  /// 前者要引导用户改用 WEBVPN，后者不该弹任何提示。
  static Future<bool> hasInternet() async {
    try {
      final list = await InternetAddress.lookup(
        'wfw.gdou.edu.cn',
      ).timeout(const Duration(seconds: 3));
      return list.isNotEmpty;
    } catch (_) {
      return false;
    }
  }
}

