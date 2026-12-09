import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/couple_api.dart';
import 'app_log.dart';
import 'auto_login.dart';
import 'home_widget.dart';
import 'local_cache.dart';

/// 登录后产生的本地数据清理。
///
/// [clearCachesAndDerived] 保留当前会话与自动登录凭据，供设置页手动清理；
/// [clearAll] 额外清掉学籍/账号与自动登录凭据，供退出确认或换号使用。
class AccountDataCleaner {
  AccountDataCleaner._();

  static const _favoriteKeys = ['fav_rooms_v2', 'fav_rooms_v1'];
  static const _identityKeys = ['jw.student', 'jw.username'];
  static const _sessionKeys = ['jw.session_expired_ack'];

  static Future<void> clearCachesAndDerived() async {
    await LocalCache.clearData();
    await HomeWidgetSync.clear();
    await CoupleApi.clearLocal();
    final p = await SharedPreferences.getInstance();
    for (final k in [..._favoriteKeys, ..._sessionKeys]) {
      await p.remove(k);
    }
    await AppLog.clear();
  }

  static Future<void> clearAll() async {
    await clearCachesAndDerived();
    final p = await SharedPreferences.getInstance();
    for (final k in _identityKeys) {
      await p.remove(k);
    }
    await AutoLoginVault.clear();
  }

  /// 仅清课表缓存，下次进课表自动重新下载
  static Future<void> clearTimetableCache() =>
      LocalCache.removeWhere((k) => k.startsWith('cache_timetable_'));

  /// 仅清成绩/考试等学业缓存
  static Future<void> clearAcademicCache() => LocalCache.removeWhere(
    (k) => k.startsWith('cache_') && !k.startsWith('cache_timetable_'),
  );

  /// 仅清收藏教室
  static Future<void> clearFavorites() async {
    final p = await SharedPreferences.getInstance();
    for (final k in _favoriteKeys) {
      await p.remove(k);
    }
  }

  /// 仅清情侣配对（本机配对信息与同步监听）
  static Future<void> clearPairing() => CoupleApi.clearLocal();

  /// 仅删除本地背景图片文件
  static Future<void> clearBackgroundImages() async {
    try {
      final support = await getApplicationSupportDirectory();
      final dir = Directory('${support.path}/backgrounds');
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
  }
}
