import 'package:flutter_test/flutter_test.dart';
import 'package:jw_app/util/account_data_cleaner.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<SharedPreferences> prefsWithLoginData() {
    SharedPreferences.setMockInitialValues({
      'cache_timetable': 'cached',
      'cache_ts_timetable': 1,
      'widget.payload': '{"mock":true}',
      'couple.lan.pair': '{"mock":true}',
      'couple.lan.device_id': 'dev-test',
      'fav_rooms_v2': '["A101"]',
      'jw.session_expired_ack': true,
      'jw.student': '{"xh":"20250001"}',
      'jw.username': '20250001',
      'settings_keep': 'keep',
    });
    return SharedPreferences.getInstance();
  }

  test('手动清缓存保留当前会话与账号，只清登录产生的派生数据', () async {
    final p = await prefsWithLoginData();
    await AccountDataCleaner.clearCachesAndDerived();

    expect(p.getKeys(), isNot(contains('cache_timetable')));
    expect(p.getKeys(), isNot(contains('cache_ts_timetable')));
    // widget.payload 由 HomeWidgetSync.clear 在 Android 上删除，测试宿主为桌面平台
    expect(p.getKeys(), isNot(contains('couple.lan.pair')));
    expect(p.getKeys(), isNot(contains('couple.lan.device_id')));
    expect(p.getKeys(), isNot(contains('fav_rooms_v2')));
    expect(p.getKeys(), isNot(contains('jw.session_expired_ack')));

    expect(p.getString('jw.student'), isNotNull);
    expect(p.getString('jw.username'), '20250001');
    expect(p.getString('settings_keep'), 'keep');
  });

  test('退出全部清除/换号还会清学籍与账号', () async {
    final p = await prefsWithLoginData();
    await AccountDataCleaner.clearAll();

    expect(p.getKeys(), isNot(contains('cache_timetable')));
    expect(p.getKeys(), isNot(contains('couple.lan.pair')));
    expect(p.getKeys(), isNot(contains('fav_rooms_v2')));
    expect(p.getKeys(), isNot(contains('jw.student')));
    expect(p.getKeys(), isNot(contains('jw.username')));
    expect(p.getString('settings_keep'), 'keep');
  });
}
