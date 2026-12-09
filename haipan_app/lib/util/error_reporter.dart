import 'dart:async';
import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/usage_api.dart';
import 'app_log.dart';

/// 故障日志汇总上报。
///
/// 只收 W/E 级日志（不含点击、页面切换等流水），本地去重聚合后整包上报到
/// Cloudflare Worker 与 NAS 各一份（双端备份）。Worker 侧日志优先落 D1
/// （10 万行写/天），未绑定 D1 时回落 KV（1000 次写入/天），因此：
/// - 每台设备每天最多上报 1 次，超过后当天不再发送；
/// - 单包最多 20 条，只记模块 + 脱敏正文；
/// - 发送失败保留在内存，等下一次窗口再试，不占用当天的次数。
class ErrorReporter with WidgetsBindingObserver {
  ErrorReporter._();

  static final ErrorReporter instance = ErrorReporter._();

  static const int _maxPerDay = 1;
  static const int _maxPending = 20;
  static const String _kDay = 'report.day';
  static const String _kCount = 'report.count';
  static const String _kDevice = 'report.device';

  /// 诊断类日志只在本地看，不参与上报：它们量大，会挤掉真正的错误
  static const Set<String> _skipTags = {'提醒诊断', '学期回退'};

  final List<({int t, String level, String tag, String msg})> _pending = [];
  final Set<String> _pendingKeys = {};
  Timer? _timer;
  bool _attached = false;
  bool _sending = false;
  int _fails = 0;

  /// 在 AppLog.init 之后调用一次：接管 W/E 日志并注册前后台监听。
  void attach() {
    if (_attached) return;
    _attached = true;
    WidgetsBinding.instance.addObserver(this);
    AppLog.onRecord = _collect;
  }

  void _collect(String level, String tag, String msg) {
    if (_skipTags.contains(tag)) return;
    var text = msg.trim();
    if (text.isEmpty) return;
    // 单条日志限长，避免异常对象把整包撑大
    if (text.length > 800) text = '${text.substring(0, 800)}…';
    // 同一模块同一内容只留一条。指纹会抹掉时间、耗时、ID 等易变数字，
    // 这样「请求失败：123ms」和「请求失败：456ms」不会各占一条名额。
    final key = _fingerprint(level, tag, text);
    if (!_pendingKeys.add(key)) return;
    if (_pending.length >= _maxPending) {
      final removed = _pending.removeAt(0);
      _pendingKeys.remove(_fingerprint(removed.level, removed.tag, removed.msg));
    }
    _pending.add((
      t: DateTime.now().millisecondsSinceEpoch,
      level: level,
      tag: tag,
      msg: text,
    ));
    // 首个错误后静置 25 秒再打包，让同一次故障的相关日志落进同一包
    _timer ??= Timer(const Duration(seconds: 25), flush);
  }

  /// 去重指纹：抹掉时间戳、耗时、长 ID / 十六进制串，保留故障语义。
  static String _fingerprint(String level, String tag, String msg) {
    final norm = msg
        .replaceAll(RegExp(r'\b\d+(?:\.\d+)?(?:ms|s)?\b'), '#')
        .replaceAll(RegExp(r'[0-9a-fA-F]{8,}'), '#')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return '$level|$tag|$norm';
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) unawaited(flush());
  }

  /// 立即打包上报（切后台、退出时也会调用）。
  Future<void> flush() async {
    _timer?.cancel();
    _timer = null;
    if (_sending || _pending.isEmpty) return;
    _sending = true;
    try {
      final p = await SharedPreferences.getInstance();
      final today = _dayKey(DateTime.now());
      var used = p.getString(_kDay) == today ? (p.getInt(_kCount) ?? 0) : 0;
      if (used >= _maxPerDay) {
        _pending.clear();
        _pendingKeys.clear();
        return;
      }
      var device = p.getString(_kDevice) ?? '';
      if (device.isEmpty) {
        device = _randomId();
        await p.setString(_kDevice, device);
      }
      final batch = _pending.take(_maxPending).toList();
      final ok = await UsageTracker.reportFaults(
        device: device,
        bundle: [
          for (final e in batch)
            {'t': e.t, 'lv': e.level, 'm': e.msg, 's': e.tag},
        ],
      );
      if (!ok) {
        // 连续失败 3 次就放弃本轮，等下次冷启动再试，避免无意义的定时重试
        _fails += 1;
        if (_fails >= 3) {
          _pending.clear();
          _pendingKeys.clear();
        }
        return;
      }
      _fails = 0;
      _pending.removeRange(0, batch.length);
      for (final e in batch) {
        _pendingKeys.remove(_fingerprint(e.level, e.tag, e.msg));
      }
      used += 1;
      await p.setString(_kDay, today);
      await p.setInt(_kCount, used);
      AppLog.d('上报', '故障日志已上报 ${batch.length} 条（今日第 $used 次）');
    } finally {
      _sending = false;
      // 还有积压且当天仍有额度时才继续等窗口，避免无谓的定时器空转
      if (_pending.isNotEmpty) {
        _timer ??= Timer(const Duration(minutes: 5), flush);
      }
    }
  }

  static String _dayKey(DateTime d) {
    String p(int v) => v.toString().padLeft(2, '0');
    return '${d.year}${p(d.month)}${p(d.day)}';
  }

  /// 匿名设备标识：只用于服务端区分「同一台设备」，不含任何账号信息
  static String _randomId() {
    final r = Random.secure();
    return List.generate(8, (_) => r.nextInt(16).toRadixString(16)).join();
  }
}
