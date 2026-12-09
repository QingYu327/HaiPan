import 'package:shared_preferences/shared_preferences.dart';

import '../api/electricity_api.dart';
import '../providers/settings_provider.dart';
import 'app_log.dart';
import 'lesson_notifier.dart';

/// 电费余额告警：剩余金额低于（或等于）用户设定值时，每天提醒一次。
abstract final class ElecAlert {
  static const _kLastDay = 'elec_alert_last_day';

  /// 返回 true 表示本次触发了提醒（系统通知 + 调用方展示灵动岛）。
  static Future<bool> check({
    required AppSettings settings,
    required ElectricityView view,
  }) async {
    if (!settings.elecAlertEnabled) return false;
    // 读数缺失时 leftMoneyValue 为 0，不要把「没取到」当成「欠费」天天提醒。
    if (view.leftMoney.isEmpty) return false;
    final money = view.leftMoneyValue;
    final threshold = settings.elecAlertAmount;
    if (money <= 0 || money > threshold) return false;

    final today =
        '${DateTime.now().year}-${DateTime.now().month}-${DateTime.now().day}';
    final p = await SharedPreferences.getInstance();
    if (p.getString(_kLastDay) == today) return false;
    await p.setString(_kLastDay, today);

    AppLog.d(
      '生活',
      '电费余额告警：余额 ¥${money.toStringAsFixed(2)}'
          '（告警线 ¥${threshold.toStringAsFixed(1)}），'
          '预计可用 ${view.preUseDay} 天',
    );
    await LessonNotifier.notifyNow(
      id: 903,
      title: '电费余额不足',
      body:
          '余额 ¥${money.toStringAsFixed(2)}，已低于告警线 '
          '¥${threshold.toStringAsFixed(1)}，建议及时充值',
      page: 3,
    );
    return true;
  }
}
