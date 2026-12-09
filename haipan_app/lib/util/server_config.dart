import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_log.dart';
import 'tls_pin.dart';

/// 一个公网入口（API + 隧道同源，换域名只改这里）。
class TunnelEndpoint {
  const TunnelEndpoint({
    required this.name,
    required this.base,
    this.isDefault = false,
    this.isData = false,
  });

  final String name;

  /// 形如 https://api.example.com（不带路径和斜杠）
  final String base;

  /// 由云端下发的默认入口标记（仅管理端指定，本地缓存不参与判断）
  final bool isDefault;

  /// 数据专用入口：客户端自己的接口固定走这条，不参与登录隧道抢路
  final bool isData;

  String get host => Uri.parse(base).host;

  /// wss://host/tunnel
  String get wsBase {
    final u = Uri.parse(base);
    return 'wss://${u.host}${u.hasPort ? ':${u.port}' : ''}/tunnel';
  }

  bool get valid =>
      RegExp(r'^https://[A-Za-z0-9.\-]+(:\d+)?(/[A-Za-z0-9._\-/]*)?$')
          .hasMatch(base);

  /// 只接受干净的 TCP 直连入口；Worker 这类公有证书域名也允许加入，
  /// 由 ping/请求层按域名切换 TLS 客户端。顺序即客户端故障切换优先级。
  bool get isTcpLink => valid;

  Map<String, dynamic> toJson() => {'name': name, 'base': base};

  factory TunnelEndpoint.fromJson(Map<String, dynamic> j) => TunnelEndpoint(
    name: (j['name'] ?? '').toString().trim(),
    base: (j['base'] ?? '').toString().trim().replaceFirst(RegExp(r'/+$'), ''),
    isDefault: j['default'] == true,
    isData: j['data'] == true,
  );

  @override
  bool operator ==(Object other) =>
      other is TunnelEndpoint && other.base == base;

  @override
  int get hashCode => base.hashCode;
}

/// 通道配置：本地缓存 + 云端下发 + 延迟探测。
///
/// 只保留 TCP 直连入口（自签 TLS 的 IP/高位端口），Cloudflare HTTPS
/// 公网通道已彻底下线；云端即使下发旧域名也会在客户端被过滤。
/// 默认入口只是兜底；管理员在调试页维护入口列表后，客户端启动会从任意
/// 可达入口拉取配置并缓存，因此更换节点不再需要重新发版。
class ServerConfig {
  ServerConfig._();

  static const String defaultBase = 'https://api.example.com';
  static const _kList = 'server.endpoints';
  static const _kActive = 'server.active';
  static const _kAutoAt = 'server.auto_at';
  static const _kUserChoice = 'server.user_choice';
  static const _kMs = 'server.ms';
  static const _kData = 'server.data';

  /// 云端下发的默认入口（管理端统一调度；新装的启动入口不再写死在代码里）
  static String cloudDefault = '';

  /// 云端指定的数据专用入口：客户端自己的云端接口（注册/门控/上报/管理）
  /// 固定走这条，教务隧道仍按延迟选路，两者互不抢带宽。
  static String dataBase = '';

  /// 用户是否在通道页手动选过入口（手动选择优先于云端默认）
  static bool _userChoice = false;
  // 自动选路节流：10 分钟内不重复测速，避免频繁请求
  static const _autoIntervalMs = 10 * 60 * 1000;
  static bool _selecting = false;

  /// 内置兜底：腾讯云做主数据线路，自建节点负责教务隧道，Worker 作备用。
  static const String cloudBase =
      'https://api.example.com';
  static List<TunnelEndpoint> endpoints = const [
    TunnelEndpoint(name: '默认线路', base: cloudBase, isData: true),
    TunnelEndpoint(name: 'Cloudflare Worker', base: 'https://example.workers.dev'),
  ];

  static String activeBase = defaultBase;

  static TunnelEndpoint get active {
    for (final e in endpoints) {
      if (e.base == activeBase) return e;
    }
    return endpoints.first;
  }

  /// 当前入口优先，其余入口作为故障切换候选。
  /// 数据专用线路不参与教务隧道，这里直接排除。
  static List<TunnelEndpoint> get ordered {
    final pool = endpoints.where((e) => !e.isData).toList();
    if (pool.isEmpty) return endpoints;
    final act = pool.firstWhere(
      (e) => e.base == activeBase,
      orElse: () => pool.first,
    );
    return [act, ...pool.where((e) => e.base != act.base)];
  }

  /// 各入口最近一次实测延迟（base → ms），随选路结果持久化。
  /// 故障切换要按延迟挑，而不是按云端列表顺序挑。
  static final Map<String, int> _lastMs = {};

  static int? latencyOf(String base) => _lastMs[base];

  /// 触发 429 限流后的冷却截止时间（base → epoch ms）。
  /// 多个自建节点在服务端看到的来源 IP 相同、共用同一个限流桶，
  /// 被限流的节点短时间内再试只会继续吃 429，直接跳过等冷却结束。
  static final Map<String, int> _coolUntil = {};
  static const int _coolMs = 5 * 60 * 1000;

  static bool isCooling(String base) {
    final until = _coolUntil[base];
    if (until == null) return false;
    if (DateTime.now().millisecondsSinceEpoch >= until) {
      _coolUntil.remove(base);
      return false;
    }
    return true;
  }

  static void coolDown(String base) {
    _coolUntil[base] = DateTime.now().millisecondsSinceEpoch + _coolMs;
  }

  /// 故障切换顺序：当前入口优先，其余按实测延迟从快到慢，
  /// 没测过的排在最后（同样没测过时保持云端顺序）。
  static List<TunnelEndpoint> get orderedByLatency {
    final pool = endpoints.where((e) => !e.isData).toList();
    if (pool.isEmpty) return endpoints;
    final act = pool.firstWhere(
      (e) => e.base == activeBase,
      orElse: () => pool.first,
    );
    final rest = pool.where((e) => e.base != act.base).toList()
      ..sort((a, b) {
        final x = _lastMs[a.base] ?? 1 << 30;
        final y = _lastMs[b.base] ?? 1 << 30;
        return x.compareTo(y);
      });
    return [act, ...rest];
  }

  /// 认证失败兜底用的顺序：先把所有候选入口重新测一轮再排序，
  /// 保证「下一个试谁」是最快的那个，而不是云端列表里的下一个。
  /// 缓存可能已经过时（节点刚恢复/刚故障），所以这里不挑「未知」的，全测。
  static Future<List<TunnelEndpoint>> failoverOrder() async {
    final rest = endpoints
        .where((e) => !e.isData && e.base != active.base)
        .toList();
    if (rest.isEmpty) return ordered;
    await Future.wait([for (final e in rest) ping(e)]);
    await _persistMs();
    return orderedByLatency;
  }

  static String get apiBase => active.base;

  /// 数据专用入口失联后的冷却截止时间：期间退回当前通道，避免整块接口不可用
  static int _dataFailAt = 0;
  static const int _dataCoolMs = 60 * 1000;

  /// 记录数据专用入口不可达，短时间内不再优先用它
  static void noteDataFailure() {
    _dataFailAt = DateTime.now().millisecondsSinceEpoch;
  }

  /// 客户端自己的云端接口走这里：优先数据专用入口，未指定/刚失败时跟随当前入口。
  static String get dataApiBase {
    final data = dataBase;
    if (data.isEmpty || !endpoints.any((e) => e.base == data)) {
      return active.base;
    }
    if (DateTime.now().millisecondsSinceEpoch - _dataFailAt < _dataCoolMs) {
      return active.base;
    }
    return data;
  }

  /// 启动时先读本地缓存，再异步从云端同步（失败静默）。
  static Future<void> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_kList);
      if (raw != null && raw.isNotEmpty) {
        final list = (jsonDecode(raw) as List)
            .map((e) => TunnelEndpoint.fromJson(e as Map<String, dynamic>))
            .where((e) => e.isTcpLink && e.name.isNotEmpty)
            .toList();
        if (list.isNotEmpty) endpoints = list;
      }
      // 老版本缓存里没有腾讯云：补上内置数据线路，保证主数据线可用。
      if (!endpoints.any(
        (e) => e.host.toLowerCase().endsWith('tcloudbaseapp.com'),
      )) {
        endpoints = [
          ...endpoints,
          const TunnelEndpoint(name: '默认线路', base: cloudBase, isData: true),
        ];
      }
      final saved = p.getString(_kActive) ?? '';
      activeBase = endpoints.any((e) => e.base == saved)
          ? saved
          : endpoints
                .firstWhere(
                  (e) => !e.isData,
                  orElse: () => endpoints.first,
                )
                .base;
      final savedData = p.getString(_kData) ?? '';
      final flagged = endpoints.where((e) => e.isData).toList();
      dataBase = flagged.isNotEmpty
          ? flagged.first.base
          : (endpoints.any((e) => e.base == savedData) ? savedData : '');
      _userChoice = p.getBool(_kUserChoice) ?? false;
      final ms = p.getString(_kMs);
      if (ms != null && ms.isNotEmpty) {
        final map = jsonDecode(ms);
        if (map is Map) {
          for (final e in map.entries) {
            final v = e.value;
            if (v is num) _lastMs['${e.key}'] = v.toInt();
          }
        }
      }
    } catch (_) {
      // 缓存损坏时继续用默认入口
    }
    // 云端同步与自动选路都放后台，避免入口不可达时拖慢启动
    unawaited(refresh());
    unawaited(autoSelect());
  }

  /// 并行测速所有入口，自动切到最快的一条。
  ///
  /// 只有明显更优（当前不可达，或快 200ms 以上 / 快过 1.5 倍）才切换，
  /// 避免在延迟接近的入口之间来回抖动；手动切换的选择会尽量保留。
  static Future<void> autoSelect({bool force = false}) async {
    if (_selecting || endpoints.length < 2) return;
    _selecting = true;
    try {
      final p = await SharedPreferences.getInstance();
      final last = p.getInt(_kAutoAt) ?? 0;
      final now = DateTime.now().millisecondsSinceEpoch;
      if (!force && now - last < _autoIntervalMs) return;

      final results = await Future.wait([
        for (final e in endpoints.where((e) => !e.isData))
          ping(e).then((ms) => (e, ms)),
      ]);
      final reachable = results.where((r) => r.$2 != null).toList()
        ..sort((a, b) => a.$2!.compareTo(b.$2!));
      if (reachable.isEmpty) return;

      final best = reachable.first;
      final current = results.firstWhere(
        (r) => r.$1.base == activeBase,
        orElse: () => (ordered.first, null),
      );
      final curMs = current.$2;
      // 云端指定的默认入口可达时保持不动，避免覆盖管理端的统一调度
      if (cloudDefault.isNotEmpty &&
          activeBase == cloudDefault &&
          curMs != null) {
        await p.setInt(_kAutoAt, now);
        return;
      }
      final bestMs = best.$2!;
      final better =
          curMs == null || bestMs + 200 < curMs || bestMs * 3 < curMs * 2;
      if (better && best.$1.base != activeBase) {
        await setActive(best.$1.base);
        AppLog.d(
          '通道',
          '自动选路：${best.$1.name} ${bestMs}ms 最优'
              '（原 ${current.$1.name} ${curMs ?? '不可达'}ms）',
        );
      }
      await p.setInt(_kAutoAt, now);
      await _persistMs(p);
    } catch (_) {
      // 测速失败时保持当前入口
    } finally {
      _selecting = false;
    }
  }

  /// 从任意可达入口拉取最新配置；全部失败则保留本地配置。
  /// 数据专用线路（腾讯云）优先，因为它是云端配置的主来源。
  static Future<void> refresh() async {
    final sources = <TunnelEndpoint>[];
    final seen = <String>{};
    for (final e in [...endpoints.where((e) => e.isData), ...ordered]) {
      if (seen.add(e.base)) sources.add(e);
    }
    for (final e in sources) {
      try {
        final data = await _getJson('${e.base}/tunnel/endpoints');
        final raw = data['endpoints'];
        if (raw is! List) continue;
        final list = <TunnelEndpoint>[];
        var defBase = '';
        var dataEntry = '';
        for (final item in raw) {
          if (item is! Map) continue;
          final base = parseBase('${item['url'] ?? ''}');
          if (base == null) continue;
          final name = '${item['name'] ?? ''}'.trim();
          final entry = TunnelEndpoint(
            name: name.isEmpty ? Uri.parse(base).host : name,
            base: base,
            isDefault: item['default'] == true,
            isData: item['data'] == true,
          );
          if (!entry.isTcpLink) continue;
          list.add(entry);
          if (item['default'] == true) defBase = base;
          if (item['data'] == true) dataEntry = base;
          if (list.length >= 6) break;
        }
        if (list.isEmpty) continue;
        // 云端还没保存 Worker 备用线路时，保留本机已有的 Worker 条目，
        // 否则每次启动同步都会被云端列表覆盖掉，通道页里刚加的线路就消失。
        for (final e in endpoints) {
          if (list.length >= 8) break;
          final h = e.host.toLowerCase();
          if (!h.endsWith('workers.dev') && !h.endsWith('tcloudbaseapp.com')) {
            continue;
          }
          if (list.any((x) => x.base == e.base)) continue;
          list.add(e);
        }
        endpoints = list;
        if (defBase.isNotEmpty) cloudDefault = defBase;
        // 数据专用入口：优先用列表里标记了 data 的线路（腾讯云），
        // 云端未标记时回落到跟随当前入口。
        final flaggedData = list.where((e) => e.isData).toList();
        dataBase = flaggedData.isNotEmpty ? flaggedData.first.base : dataEntry;
        if (!endpoints.any((x) => x.base == activeBase)) {
          activeBase = endpoints
              .firstWhere(
                (e) => !e.isData,
                orElse: () => endpoints.first,
              )
              .base;
        }
        // 未手动选过入口时，采用云端指定的默认入口
        if (!_userChoice &&
            cloudDefault.isNotEmpty &&
            endpoints.any((e) => e.base == cloudDefault) &&
            activeBase != cloudDefault) {
          await setActive(cloudDefault);
        }
        await _persist();
        AppLog.d('通道', '入口配置已同步：${endpoints.length} 条');
        // 入口列表可能变化，按新列表重新选一次最快入口
        unawaited(autoSelect(force: true));
        return;
      } catch (_) {
        // 换下一个入口继续尝试
      }
    }
  }

  /// 公有证书域名（Cloudflare / 腾讯云）：标准 TLS，不走自签指纹校验。
  static bool _isPublicHost(String host) {
    final h = host.toLowerCase();
    return h.endsWith('workers.dev') || h.endsWith('tcloudbaseapp.com');
  }

  /// 探测入口可达性与延迟（毫秒，失败为 null）。
  static Future<int?> ping(TunnelEndpoint e) async {
    // Worker 走 Cloudflare、腾讯云走公有证书，TlsPin 的指纹校验不适用，
    // 且国内握手更慢，单独给 8 秒预算，避免把可用线路误判成不可达。
    if (_isPublicHost(e.host)) return _pingPublic(e);
    final sw = Stopwatch()..start();
    final client = TlsPin.client()
      ..connectionTimeout = const Duration(seconds: 4);
    try {
      final req = await client
          .getUrl(Uri.parse('${e.base}/health'))
          .timeout(const Duration(seconds: 4));
      final res = await req.close().timeout(const Duration(seconds: 6));
      await res.drain<void>().timeout(const Duration(seconds: 6));
      // 只要能拿到 HTTP 响应就说明入口可达；5xx 视为异常
      if (res.statusCode >= 500) {
        _lastMs.remove(e.base);
        return null;
      }
      final ms = sw.elapsedMilliseconds;
      _lastMs[e.base] = ms;
      return ms;
    } catch (_) {
      // 探测失败要清掉旧延迟，否则不可达的入口会带着历史快值一直排在候选首位
      _lastMs.remove(e.base);
      return null;
    } finally {
      client.close(force: true);
    }
  }

  /// 公有证书域名用标准 TLS，其余自建入口用固定指纹客户端。
  static HttpClient _clientForBase(String base) {
    final host = Uri.tryParse(base)?.host ?? '';
    if (_isPublicHost(host)) return HttpClient();
    return TlsPin.client();
  }

  /// 公有证书线路（Cloudflare）：用标准 TLS 探测，不校验自签指纹。
  static Future<int?> _pingPublic(TunnelEndpoint e) async {
    final sw = Stopwatch()..start();
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 8),
        receiveTimeout: const Duration(seconds: 8),
      ),
    );
    try {
      final res = await dio.get<dynamic>('${e.base}/health');
      if ((res.statusCode ?? 0) >= 500) {
        _lastMs.remove(e.base);
        return null;
      }
      final ms = sw.elapsedMilliseconds;
      _lastMs[e.base] = ms;
      return ms;
    } catch (_) {
      _lastMs.remove(e.base);
      return null;
    } finally {
      dio.close(force: true);
    }
  }

  static Future<void> setActive(String base, {bool byUser = false}) async {
    if (!endpoints.any((e) => e.base == base)) return;
    activeBase = base;
    if (byUser) _userChoice = true;
    final p = await SharedPreferences.getInstance();
    await p.setString(_kActive, base);
    if (byUser) await p.setBool(_kUserChoice, true);
    AppLog.d('通道', '当前入口切换为 $base');
  }

  /// 保存本地入口列表（云端下发成功后也会落到这里）。
  static Future<void> saveLocal(List<TunnelEndpoint> list) async {
    final seen = <String>{};
    final clean = <TunnelEndpoint>[];
    for (final e in list) {
      if (!e.isTcpLink || !seen.add(e.base)) continue;
      clean.add(e);
    }
    if (clean.isEmpty) return;
    endpoints = clean;
    if (!endpoints.any((e) => e.base == activeBase)) {
      activeBase = endpoints.first.base;
    }
    await _persist();
  }

  /// 把用户输入统一成 https://host[:port]。
  static String? parseBase(String input) {
    var s = input.trim();
    if (s.isEmpty) return null;
    if (!s.contains('://')) s = 'https://$s';
    s = s
        .replaceFirst(RegExp(r'^wss://', caseSensitive: false), 'https://')
        .replaceFirst(RegExp(r'^ws://', caseSensitive: false), 'http://');
    final u = Uri.tryParse(s);
    if (u == null || u.scheme != 'https' || u.host.isEmpty) return null;
    // 保留路径（腾讯云等网关按 /api 前缀分发），仅去掉末尾斜杠
    final path = u.path == '/' ? '' : u.path.replaceFirst(RegExp(r'/+$'), '');
    return 'https://${u.host}${u.hasPort ? ':${u.port}' : ''}$path';
  }

  static Future<void> _persist() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(
        _kList,
        jsonEncode([for (final e in endpoints) e.toJson()]),
      );
      await p.setString(_kActive, activeBase);
      await p.setString(_kData, dataBase);
      await _persistMs(p);
    } catch (_) {}
  }

  static Future<void> _persistMs([SharedPreferences? prefs]) async {
    try {
      final p = prefs ?? await SharedPreferences.getInstance();
      await p.setString(_kMs, jsonEncode(_lastMs));
    } catch (_) {}
  }

  static Future<Map<String, dynamic>> _getJson(String url) async {
    final client = _clientForBase(url)
      ..connectionTimeout = const Duration(seconds: 8);
    try {
      final req = await client
          .getUrl(Uri.parse(url))
          .timeout(const Duration(seconds: 5));
      final res = await req.close().timeout(const Duration(seconds: 6));
      final body = await res
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 6));
      if (res.statusCode != 200) throw StateError('HTTP ${res.statusCode}');
      final data = jsonDecode(body);
      if (data is Map<String, dynamic>) return data;
      throw StateError('bad json');
    } finally {
      client.close(force: true);
    }
  }
}
