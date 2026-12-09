import 'dart:async';

import 'package:dio/dio.dart';

import '../util/server_config.dart';
import '../util/tls_pin.dart';
import 'usage_api.dart';

/// 一个云端入口的健康探测结果。
class OpsEndpointHealth {
  const OpsEndpointHealth({
    required this.name,
    required this.base,
    required this.role,
    required this.ok,
    required this.ms,
    this.note = '',
  });

  final String name;
  final String base;

  /// 主线路 / 当前通道 / 数据入口 / 备用
  final String role;
  final bool ok;
  final int ms;
  final String note;

  String get host => Uri.tryParse(base)?.host ?? base;
}

/// 一条客户端故障日志（Worker D1 与 NAS 本机副本合并后去重）。
class OpsLogItem {
  const OpsLogItem({
    required this.t,
    required this.level,
    required this.msg,
    required this.tag,
    required this.ver,
    required this.dev,
    required this.source,
  });

  final int t;
  final String level;
  final String msg;
  final String tag;
  final String ver;
  final String dev;

  /// 来源线路：Worker / NAS
  final String source;

  DateTime get time => DateTime.fromMillisecondsSinceEpoch(t);
}

/// 数据屏聚合结果。
class OpsSnapshot {
  const OpsSnapshot({
    required this.endpoints,
    required this.usersTotal,
    required this.active1d,
    required this.active7d,
    required this.active30d,
    required this.new7d,
    required this.devices,
    required this.feedbackPending,
    required this.updateBlock,
    required this.appAllow,
    required this.versions,
    required this.enroll,
    required this.byDay,
    required this.days,
    required this.byLevel,
    required this.logTotal,
    required this.recent,
    required this.sources,
  });

  final List<OpsEndpointHealth> endpoints;
  final int usersTotal;
  final int active1d;
  final int active7d;
  final int active30d;
  final int new7d;
  final int devices;
  final int feedbackPending;
  final int updateBlock;
  final int appAllow;

  /// 版本号 → 在线设备数
  final Map<String, int> versions;

  /// 入学年份（学号前四位）→ 人数
  final Map<String, int> enroll;

  /// 'YYYY-MM-DD' → 当日日志条数
  final Map<String, int> byDay;

  /// 服务端统计的日期窗口（旧→新，含无日志的日期）
  final List<String> days;

  /// 级别 → 条数
  final Map<String, int> byLevel;
  final int logTotal;
  final List<OpsLogItem> recent;

  /// 成功返回指标的数据源（Worker / NAS）
  final List<String> sources;

  bool get allHealthy => endpoints.every((e) => e.ok);

  /// 备用线路（Worker）受国内链路影响会间歇不可达，不能据此判定整体异常
  bool get mainHealthy =>
      endpoints.where((e) => e.role != '备用线路').every((e) => e.ok);

  int get reachable => endpoints.where((e) => e.ok).length;
}

/// 数据屏数据源：入口健康探测 + Worker/NAS 指标合并。
abstract final class OpsApi {
  static Future<OpsSnapshot> load({int days = 7}) async {
    // 健康探测与指标读取并行，任一端失败都不影响另一端出数。
    final healthFuture = _pingAll();
    final metricsFuture = _metricsAll(days);
    final endpoints = await healthFuture;
    final metrics = await metricsFuture;
    return _merge(endpoints, metrics);
  }

  // ---------------- 入口健康 ----------------

  static Future<List<OpsEndpointHealth>> _pingAll() async {
    final data = ServerConfig.dataApiBase;
    final seen = <String>{};
    final targets = <({String name, String base, String role})>[];
    for (final e in ServerConfig.endpoints) {
      if (!seen.add(e.base)) continue;
      final worker = e.host.toLowerCase().endsWith('workers.dev');
      final role = worker
          ? '备用线路'
          : (e.base == data
                ? '数据入口'
                : (e.base == ServerConfig.activeBase ? '当前通道' : '备用'));
      targets.add((name: e.name, base: e.base, role: role));
    }
    final w = UsageTracker.workerBase.trim();
    if (w.isNotEmpty && seen.add(w)) {
      targets.add((name: 'Cloudflare Worker', base: w, role: '备用线路'));
    }
    return Future.wait([
      for (final t in targets) _ping(t.name, t.base, t.role),
    ]);
  }

  static Future<OpsEndpointHealth> _ping(
    String name,
    String base,
    String role,
  ) async {
    final sw = Stopwatch()..start();
    // Cloudflare 线路在国内首次握手经常要 5~6 秒，1.5 秒/4.5 秒预算都会把
    // 真实可用的线路误判成不可达（真机浏览器能打开，数据屏却永远红点）。
    final budget = Duration(
      milliseconds: role == '备用线路' ? 8000 : 5000,
    );
    // Worker/腾讯云是标准公有证书，用系统 CA 的 Dio 探测；
    // NAS/自建节点仍用自签指纹客户端。混用会让证书链判定走错分支。
    final host = Uri.tryParse(base)?.host.toLowerCase() ?? '';
    if (host.endsWith('workers.dev') || host.endsWith('tcloudbaseapp.com')) {
      final dio = Dio(
        BaseOptions(
          connectTimeout: budget,
          receiveTimeout: budget,
        ),
      );
      try {
        final res = await dio.get<dynamic>('$base/health');
        final ok = (res.statusCode ?? 0) < 500;
        return OpsEndpointHealth(
          name: name,
          base: base,
          role: role,
          ok: ok,
          ms: sw.elapsedMilliseconds,
          note: ok ? '' : 'HTTP ${res.statusCode}',
        );
      } catch (_) {
        return OpsEndpointHealth(
          name: name,
          base: base,
          role: role,
          ok: false,
          ms: 0,
          note: '不可达',
        );
      } finally {
        dio.close(force: true);
      }
    }
    final client = TlsPin.client()..connectionTimeout = budget;
    try {
      final req = await client
          .getUrl(Uri.parse('$base/health'))
          .timeout(budget);
      final res = await req.close().timeout(budget);
      await res.drain<void>().timeout(budget);
      final ok = res.statusCode < 500;
      return OpsEndpointHealth(
        name: name,
        base: base,
        role: role,
        ok: ok,
        ms: sw.elapsedMilliseconds,
        note: ok ? '' : 'HTTP ${res.statusCode}',
      );
    } catch (_) {
      return OpsEndpointHealth(
        name: name,
        base: base,
        role: role,
        ok: false,
        ms: 0,
        note: '不可达',
      );
    } finally {
      client.close(force: true);
    }
  }

  // ---------------- 指标读取 ----------------

  static Future<List<({String label, Map<String, dynamic>? data})>>
  _metricsAll(int days) async {
    // 自建隧道与 Worker 读写同一个 D1，只取先成功的一条即可；
    // 若并行等待备用线路，Worker 偶发 TLS 卡顿会把整页拖慢到十几秒。
    // 顺序即通道页里云端下发的优先级：数据专用入口 → 各入口列表顺序 → Worker。
    final candidates = <({String label, String base})>[];
    void add(String label, String base) {
      final b = base.trim();
      if (b.isEmpty || candidates.any((c) => c.base == b)) return;
      candidates.add((label: label, base: b));
    }

    // 云端下发的数据专用入口优先；标签用真实入口名。
    // 以前固定写成 NAS，实际取数可能来自东莞/深圳等云端节点，容易让人以为
    // 数据屏只能读 NAS、且不能切换。
    final dataBase = ServerConfig.dataApiBase;
    var dataName = '数据入口';
    for (final e in ServerConfig.endpoints) {
      if (e.base == dataBase) {
        dataName = e.name;
        break;
      }
    }
    add(dataName, dataBase);
    for (final e in ServerConfig.endpoints) {
      add(e.name, e.base);
    }
    add('Worker', UsageTracker.workerBase);

    // 入口并发竞速：谁先返回有效数据就用谁，避免第一个入口超时 6 秒后
    // 才顺序尝试下一条，导致管理页要等十几秒。失败/超时的请求在后台自然结束。
    final futures = <Future<({String label, Map<String, dynamic>? data})>>[];
    for (final c in candidates) {
      futures.add(
        UsageTracker.fetchOpsMetrics(c.base, days: days)
            .timeout(const Duration(seconds: 5))
            .then<({String label, Map<String, dynamic>? data})>(
              (j) => (label: c.label, data: j),
            )
            .catchError((_) => (label: c.label, data: null)),
      );
    }
    if (futures.isEmpty) return const [];
    // 数据专用入口优先：它的故障日志来自共享 D1，是完整副本；NAS 的本机
    // 副本可能为空。若直接竞速，NAS 会带着「0 条日志」抢先返回，日志图
    // 就会时有时无。数据入口 4 秒内没结果时再退回竞速。
    final primaryIdx = candidates.indexWhere((c) => c.base == dataBase);
    if (primaryIdx >= 0) {
      final primary = await futures[primaryIdx].timeout(
        const Duration(seconds: 4),
        onTimeout: () => (label: candidates[primaryIdx].label, data: null),
      );
      if (primary.data != null) return [primary];
    }
    final first = Completer<({String label, Map<String, dynamic>? data})>();
    var remaining = futures.length;
    for (final f in futures) {
      unawaited(
        f.then((r) {
          if (r.data != null) {
            if (!first.isCompleted) first.complete(r);
          } else {
            remaining -= 1;
            if (remaining == 0 && !first.isCompleted) first.complete(r);
          }
        }),
      );
    }
    return [await first.future];
  }

  static OpsSnapshot _merge(
    List<OpsEndpointHealth> endpoints,
    List<({String label, Map<String, dynamic>? data})> metrics,
  ) {
    final ok = metrics.where((m) => m.data != null).toList();
    if (ok.isEmpty) throw StateError('云端接口不可达');

    // 业务数据统一存 D1，任一端返回即可，取第一个成功的。
    final first = ok.first.data!;
    final users = first['users'] is Map
        ? first['users'] as Map
        : const <dynamic, dynamic>{};
    final feedback = first['feedback'] is Map
        ? first['feedback'] as Map
        : const <dynamic, dynamic>{};
    final gates = first['gates'] is Map
        ? first['gates'] as Map
        : const <dynamic, dynamic>{};

    final versions = <String, int>{};
    final enroll = <String, int>{};
    final byDay = <String, int>{};
    final days = <String>[];
    final byLevel = <String, int>{};
    var logTotal = 0;
    final recent = <OpsLogItem>[];
    final seenLog = <String>{};

    // 服务端的统计窗口（新→旧），图表按它补齐没有日志的日期。
    final rawDays = first['days'];
    if (rawDays is List) {
      for (final d in rawDays) {
        final s = '$d'.trim();
        if (RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(s) && !days.contains(s)) {
          days.add(s);
        }
      }
      days.sort();
    }

    final rawEnroll = first['enroll'];
    if (rawEnroll is Map) {
      rawEnroll.forEach((k, v) {
        final year = '$k';
        if (!RegExp(r'^(19|20)\d{2}$').hasMatch(year)) return;
        final n = _num(v);
        if (n > 0) enroll[year] = n;
      });
    }

    for (final m in ok) {
      final j = m.data!;
      final vs = j['versions'];
      if (vs is Map) {
        vs.forEach((k, v) {
          final n = _num(v);
          if (n > (versions['$k'] ?? 0)) versions['$k'] = n;
        });
      }
      final logs = j['logs'];
      if (logs is! Map) continue;
      final total = _num(logs['total']);
      if (total > logTotal) logTotal = total;
      final bd = logs['byDay'];
      if (bd is Map) {
        bd.forEach((k, v) {
          final key = '$k';
          final n = _num(v);
          // 保留 0 值日期：否则柱状图只画「有日志的那一天」，
          // 看不出这一周整体是安静的还是数据缺失。
          final old = byDay[key];
          if (old == null || n > old) byDay[key] = n;
        });
      }
      final bl = logs['byLevel'];
      if (bl is Map) {
        bl.forEach((k, v) {
          final n = _num(v);
          if (n > (byLevel['$k'] ?? 0)) byLevel['$k'] = n;
        });
      }
      final raw = logs['recent'];
      if (raw is List) {
        for (final x in raw) {
          if (x is! Map) continue;
          final t = _num(x['t']);
          final lv = '${x['lv'] ?? 'E'}'.toUpperCase();
          final msg = '${x['m'] ?? ''}'.trim();
          if (msg.isEmpty) continue;
          // Worker 与 NAS 存的是同一批客户端日志，按 时间+级别+内容 去重
          if (!seenLog.add('$t|$lv|$msg')) continue;
          recent.add(
            OpsLogItem(
              t: t,
              level: lv,
              msg: msg,
              tag: '${x['s'] ?? ''}',
              ver: '${x['v'] ?? ''}',
              dev: '${x['d'] ?? ''}',
              source: m.label,
            ),
          );
        }
      }
    }
    recent.sort((a, b) => b.t.compareTo(a.t));

    return OpsSnapshot(
      endpoints: endpoints,
      usersTotal: _num(users['total']),
      active1d: _num(users['active1d']),
      active7d: _num(users['active7d']),
      active30d: _num(users['active30d']),
      new7d: _num(users['new7d']),
      devices: _num(first['devices']),
      feedbackPending: _num(feedback['pending']),
      updateBlock: _num(gates['updateBlock']),
      appAllow: _num(gates['appAllow']),
      versions: versions,
      enroll: enroll,
      byDay: byDay,
      days: days,
      byLevel: byLevel,
      logTotal: logTotal,
      recent: recent.take(50).toList(),
      sources: [for (final m in ok) m.label],
    );
  }

  /// 数据屏：清理各线路最近 [days] 天的故障日志。
  /// 并行通知每个入口，返回成功清理的入口数与删除总条数。
  static Future<({int endpoints, int removed})> clearLogs({
    int days = 7,
  }) async {
    final bases = <String>{};
    for (final e in ServerConfig.endpoints) {
      bases.add(e.base);
    }
    final w = UsageTracker.workerBase.trim();
    if (w.isNotEmpty) bases.add(w);
    var okCount = 0;
    var removed = 0;
    await Future.wait([
      for (final b in bases)
        UsageTracker.clearOpsLogs(b, days: days).then((n) {
          okCount += 1;
          removed += n;
        }).catchError((_) {}),
    ]);
    return (endpoints: okCount, removed: removed);
  }

  static int _num(dynamic v) =>
      v is num ? v.toInt() : int.tryParse('$v') ?? 0;
}
