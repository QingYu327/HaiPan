import 'dart:io';

import 'package:dio/dio.dart';

import '../api/jw_client.dart';

/// 把底层网络 / 接口异常翻成一句用户能看懂的话。
///
/// 界面只展示这里的文案，原始异常与状态码统一进 AppLog 日志页排查，
/// 避免把 DioException、HTTP 状态码、堆栈直接甩到用户脸上。
String friendlyErrorText(Object e, {String action = '获取数据'}) {
  if (e is SessionExpiredException) {
    return '登录状态已失效，请重新登录后再试';
  }
  if (e is DioException) {
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.transformTimeout:
        return '连接教务系统超时，请检查网络后重试';
      case DioExceptionType.connectionError:
        return '无法连接教务系统，请确认已连校园网或通道正常';
      case DioExceptionType.badCertificate:
        return '网络证书校验失败，请切换网络后重试';
      case DioExceptionType.cancel:
        return '请求已取消';
      case DioExceptionType.badResponse:
        final status = e.response?.statusCode ?? 0;
        if (status == 401 || status == 403) {
          return '登录状态已失效，请重新登录后再试';
        }
        if (status == 404) return '教务系统未找到该功能，可能已调整';
        if (status >= 500) return '教务系统繁忙，请稍后重试';
        return '$action失败，请稍后重试';
      case DioExceptionType.unknown:
        if (e.error is SocketException) {
          return '无法连接教务系统，请检查网络';
        }
    }
    return '$action失败，请稍后重试';
  }
  return '$action失败，请稍后重试';
}
