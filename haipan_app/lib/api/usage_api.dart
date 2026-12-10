import 'dart:async';
import 'dart:convert';
import 'dart:math' show Random;

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart' show kDebugMode, kProfileMode;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../util/app_log.dart';
import '../util/build_info.dart';
import '../util/secure_store.dart';
import '../util/server_config.dart';
import '../util/tls_pin.dart';

/// 服务端明确拒绝（白名单未放行 / 设备换绑）：属于业务结果，不能当网络错误处理。
class AccessDeniedException implements Exception {
  AccessDeniedException(this.code, this.message);

  /// `not_allowed` 或 `device_mismatch`
  final String code;
  final String message;

  @override
  String toString() => message;
}

/// 使用人数与访问控制（开发者账号可见统计入口）
class UsageTracker {
  UsageTracker._();

  /// 开发者学号：构建时注入
  /// `--dart-define=HAIPAN_ADMIN_XH=<学号>`；默认空，分发给其他用户的
  /// 安装包不含任何个人学号，管理员入口随之隐藏。
  static const String _injectedOwnerXh = String.fromEnvironment(
    'HAIPAN_ADMIN_XH',
    defaultValue: '',
  );

  /// 最近一次通过接口确认过的登录学号，供未注入时回落到当前账号
  static String _currentXh = '';

  /// 服务端签发过管理凭证的学号；release 包没有注入学号时靠它识别管理员
  static String _verifiedOwner = '';

  /// 管理员学号：注入 > 服务端验证过 > 调试包当前账号。
  /// release 包不注入学号，连点 5 次后由服务端校验并回填 [ _verifiedOwner ]。
  static String get ownerXh {
    if (_injectedOwnerXh.isNotEmpty) return _injectedOwnerXh;
    if (_verifiedOwner.isNotEmpty &&
        (_currentXh.isEmpty || _currentXh == _verifiedOwner)) {
      return _verifiedOwner;
    }
    if (kDebugMode || kProfileMode) return _currentXh;
    return '';
  }

  /// Cloudflare Worker 备用线路（统计上报 + 更新黑名单 + 故障上报 + 公告）。
  /// 构建时可用 `--dart-define=HAIPAN_WORKER=https://xxx.workers.dev` 覆盖，
  /// 默认走与传输相同的域名（同一 Worker 提供 /gates、/report、/notice）。
  /// 未配置时自动关闭，主线路（NAS）不受影响。
  static const String workerBase = String.fromEnvironment(
    'HAIPAN_WORKER',
    defaultValue: 'https://example.workers.dev',
  );

  /// 所有客户端请求统一带版本号：服务端按会话/设备记录版本分布，
  /// 数据屏的「版本分布」才能覆盖全部用户，而不是只有个别接口。
  static final Interceptor _appVer = InterceptorsWrapper(
    onRequest: (options, handler) {
      options.headers.putIfAbsent('x-app-ver', () => BuildInfo.label);
      handler.next(options);
    },
  );

  /// Worker 走标准 TLS，不能复用 NAS 的自签证书指纹客户端。
  /// 它是备用线路，超时必须短于自建隧道，避免主线路失败后整体卡住。
  static final Dio _worker =
      Dio(
          BaseOptions(
            connectTimeout: const Duration(seconds: 4),
            receiveTimeout: const Duration(seconds: 5),
          ),
        )
        ..interceptors.add(_appVer);

  // 云端受控功能（与 Worker/服务端一致）：
  // 更新用黑名单（update，名单内屏蔽更新）
  // APP 准入用白名单（app，默认禁止，仅名单内可完整使用）
  static const String featureUpdate = 'update';
  static const String featureApp = 'app';
  // /gates 返回的键
  static const String gateUpdateBlock = 'updateBlock';
  static const String gateApp = 'app';

  /// 上次成功查询到的 APP 准入结果（按学号缓存，离线时回退，默认禁止）。
  /// 必须按学号隔离，否则 A 允许、B 未允许时离线会继承 A 的权限。
  static String _appCacheKey(String xh) => 'usage.app_allowed.${xh.trim()}';

  static Future<bool?> _readAppCache(String xh) async {
    final p = await SharedPreferences.getInstance();
    final key = _appCacheKey(xh);
    return p.containsKey(key) ? p.getBool(key) : null;
  }

  static Future<void> _writeAppCache(String xh, bool allowed) async {
    final p = await SharedPreferences.getInstance();
    await p.setBool(_appCacheKey(xh), allowed);
  }

  /// 供 UI 快速放行：有缓存值时直接返回，从未查询过返回 null
  static Future<bool?> cachedAppAllowed(String xh) => _readAppCache(xh);

  /// 计数器后端（GET 返回 {"count":N,"ids":[...]}）
  /// 入口可在调试页维护，默认取本地/云端下发的当前通道。
  /// 云端指定了「数据专用入口」时固定走它，不与教务隧道抢通道。
  static String get _backendUrl => ServerConfig.dataApiBase;

  /// 引导请求（注册/挑战/验签）不携带会话
  static final Dio _plain =
      Dio(
          BaseOptions(
            connectTimeout: const Duration(seconds: 10),
            receiveTimeout: const Duration(seconds: 10),
          ),
        )
        // 入口可能是 IP + 自签证书，用固定指纹放行
        ..httpClientAdapter = IOHttpClientAdapter(
          createHttpClient: TlsPin.client,
        )
        ..interceptors.add(_appVer);

  static String? _token;
  static String? _tokenXh;
  static DateTime? _tokenExpiry;
  static Future<void>? _authFuture;
  static bool _restoreTried = false;

  // 会话令牌持久化：冷启动时直接复用，省去 注册/挑战/验签 三次往返
  static const _kToken = 'usage.token';
  static const _kTokenXh = 'usage.token_xh';
  static const _kTokenExp = 'usage.token_exp';

  static bool _fresh(String xh) =>
      _token != null &&
      _tokenXh == xh &&
      _tokenExpiry != null &&
      DateTime.now().isBefore(_tokenExpiry!);

  static void _clearSession() {
    _token = null;
    _tokenXh = null;
    _tokenExpiry = null;
    _restoreTried = false;
    SecureStore.del(_kToken);
    SecureStore.del(_kTokenXh);
    SecureStore.del(_kTokenExp);
  }

  /// 从安全存储恢复上次的会话（仅在内存中没有会话时尝试一次）
  static Future<void> _restoreSession(String xh) async {
    if (_restoreTried) return;
    _restoreTried = true;
    final savedXh = await SecureStore.get(_kTokenXh);
    final token = await SecureStore.get(_kToken);
    final exp = int.tryParse(await SecureStore.get(_kTokenExp) ?? '');
    if (savedXh != xh || token == null || token.isEmpty || exp == null) return;
    final expiry = DateTime.fromMillisecondsSinceEpoch(exp);
    if (!DateTime.now().isBefore(expiry)) return;
    _token = token;
    _tokenXh = xh;
    _tokenExpiry = expiry;
    AppLog.d(
      '认证',
      '复用本地会话（剩余 ${expiry.difference(DateTime.now()).inSeconds}s）',
    );
  }

  /// 确保拿到该学号的会话：注册设备 → 取挑战码 → Keystore 签名 → 换会话令牌。
  static Future<void> _ensureSession(String xh) async {
    if (xh.isNotEmpty) _currentXh = xh;
    if (_fresh(xh)) return;
    await _restoreSession(xh);
    if (_fresh(xh)) return;
    final pending = _authFuture;
    if (pending != null) {
      await pending;
      if (_fresh(xh)) return;
    }
    final future = _authenticate(xh);
    _authFuture = future;
    try {
      await future;
    } finally {
      if (identical(_authFuture, future)) _authFuture = null;
    }
  }

  static Future<void> _authenticate(String xh) async {
    AppLog.d('认证', '开始设备认证：$xh');
    final pub = await DeviceAuth.publicKey();
    if (pub.isEmpty) throw StateError('设备密钥不可用');
    Object? last;
    // 线路顺序：自建隧道（数据入口/当前通道）优先 → Worker 备用；
    // 会话令牌两端共享签名密钥，在任一入口签发后另一入口也认。
    Future<bool> attempt(String base) async {
      final isWorker = _isWorker(base);
      if (!isWorker) {
        // 刚被限流或探测不通的 NAS 入口先跳过，避免每条都等超时
        if (ServerConfig.isCooling(base)) return false;
        final alive =
            base == ServerConfig.activeBase ||
            ServerConfig.latencyOf(base) != null;
        if (!alive && base != ServerConfig.dataApiBase) return false;
      }
      try {
        await _authenticateAt(base, xh, pub, _clientFor(base));
        if (!isWorker && base != ServerConfig.activeBase) {
          final ms = ServerConfig.latencyOf(base);
          AppLog.w(
            '认证',
            '当前入口不可达，已切换到 ${Uri.parse(base).host}'
                '${ms == null ? '' : '（$ms ms）'}',
          );
          await ServerConfig.setActive(base);
        }
        AppLog.d('认证', '设备认证成功：$xh');
        return true;
      } catch (err) {
        // 业务拒绝（白名单/换绑）换入口也没用，直接抛给界面
        if (err is AccessDeniedException) rethrow;
        if (err is DioException &&
            err.response?.statusCode == 429 &&
            !isWorker) {
          ServerConfig.coolDown(base);
        }
        // 数据专用线路网络失败：进入 60 秒冷却，后续请求改走当前隧道入口，
        // 避免腾讯云短暂抖动时整块接口都被卡在这条线上。
        if (base == ServerConfig.dataBase &&
            (err is! DioException ||
                err.response == null ||
                (err.response?.statusCode ?? 0) >= 500)) {
          ServerConfig.noteDataFailure();
        }
        final ms = isWorker ? null : ServerConfig.latencyOf(base);
        AppLog.w(
          '认证',
          '入口 ${Uri.parse(base).host}'
              '${ms == null ? '' : ' $ms ms'} 认证失败：$err',
        );
        last = err;
        return false;
      }
    }

    for (final base in _dataBases) {
      if (await attempt(base)) return;
    }
    // Worker 与当前数据入口都不可达时，才花时间探测其余 NAS 入口；
    // 假期 NAS 停机时不会在这里空等测速。
    for (final e in await ServerConfig.failoverOrder()) {
      if (_dataBases.contains(e.base)) continue;
      if (await attempt(e.base)) return;
    }
    // 保留服务端的原始错误（如 409 device_mismatch），便于界面区分验证失败与网络失败
    if (last != null) throw last!;
    throw StateError('设备认证失败');
  }

  /// 从服务端响应里取业务错误码（403 not_allowed / 409 device_mismatch）
  static AccessDeniedException? _deniedOf(Response<dynamic> r) {
    final d = r.data;
    if (d is! Map) return null;
    final code = '${d['error'] ?? d['code'] ?? ''}';
    if (code == 'not_allowed') {
      return AccessDeniedException('not_allowed', '未开通公网通道，请使用校园网连接或联系管理员开通');
    }
    if (code == 'device_mismatch') {
      return AccessDeniedException(
        'device_mismatch',
        '该学号已绑定其他设备，请先在网页登录或联系管理员重置',
      );
    }
    return null;
  }

  static Future<void> _authenticateAt(
    String base,
    String xh,
    String pub,
    Dio client,
  ) async {
    // 幂等注册；已注册且公钥一致时服务端返回 200
    Response<dynamic> reg;
    try {
      reg = await client.post<dynamic>(
        '$base/device/register',
        data: {'xh': xh, 'publicKey': pub},
      );
    } on DioException catch (e) {
      final denied = e.response == null ? null : _deniedOf(e.response!);
      if (denied != null) throw denied;
      // 只看服务端明确给出的业务错误码；网关/限流返回的裸 403 不能当成名单拒绝，
      // 否则校园网或代理链路上的拦截会被误报成「未开通公网通道」。
      rethrow;
    }
    // 有的入口用 200 + error 字段表示拒绝
    final denied = _deniedOf(reg);
    if (denied != null) throw denied;
    // 服务端在「该学号首次在这台设备登记」时返回 first=true：
    // 记一个待展示标记，启动时弹一次「首次登录公告」。
    if (reg.data is Map && (reg.data as Map)['first'] == true) {
      await _markFirstLogin(xh);
    }
    final ch = await client.post<dynamic>(
      '$base/auth/challenge',
      data: {'xh': xh},
    );
    final challenge = ch.data is Map
        ? '${(ch.data as Map)['challenge'] ?? ''}'
        : '';
    if (challenge.isEmpty) throw StateError('未获取到挑战码');
    final signature = await DeviceAuth.sign(challenge);
    final verify = await client.post<dynamic>(
      '$base/auth/verify',
      data: {'xh': xh, 'challenge': challenge, 'signature': signature},
    );
    final data = verify.data;
    final token = data is Map ? '${data['token'] ?? ''}' : '';
    if (token.isEmpty) throw StateError('认证失败');
    final ttl = data is Map && data['expiresIn'] is num
        ? (data['expiresIn'] as num).toInt()
        : 1500;
    _token = token;
    _tokenXh = xh;
    // 提前 1 分钟过期，避免请求边界踩点
    _tokenExpiry = DateTime.now().add(
      Duration(seconds: ttl > 90 ? ttl - 60 : ttl),
    );
    // 持久化会话，冷启动直接复用，避免每次启动都做三次认证握手
    await SecureStore.put(_kToken, token);
    await SecureStore.put(_kTokenXh, xh);
    await SecureStore.put(
      _kTokenExp,
      '${_tokenExpiry!.millisecondsSinceEpoch}',
    );
  }

  /// 数据接口线路：自建隧道优先，Worker 仅作备用（两者读写同一个 D1）。
  /// Cloudflare 自定义域在国内链路会被间歇性 TLS 重置，若放在首位会让所有
  /// 数据请求先白等一轮超时，表现为「加载慢」和「接口有时通有时不通」。
  static List<String> get _dataBases {
    final out = <String>[];
    final d = ServerConfig.dataApiBase.trim();
    if (d.isNotEmpty) out.add(d);
    final w = workerBase.trim();
    if (w.isNotEmpty && !out.contains(w)) out.add(w);
    return out;
  }

  static bool _isWorker(String base) {
    final w = workerBase.trim();
    if (w.isNotEmpty && base == w) return true;
    // Worker 与腾讯云都是公有证书域名，统一走标准 TLS。
    final host = Uri.tryParse(base)?.host.toLowerCase() ?? '';
    return host.endsWith('workers.dev') || host.endsWith('tcloudbaseapp.com');
  }

  static Dio _clientFor(String base) => _isWorker(base) ? _worker : _plain;

  /// 携带会话的请求：Worker 优先，NAS 兜底；401 清空会话重试一次。
  /// path 既可以是相对路径（/gates），也可以是某个入口的绝对 URL（入口管理）。
  static Future<Response<dynamic>> _authed(
    String method,
    String path, {
    required String xh,
    Map<String, dynamic>? query,
    Object? data,
  }) async {
    // 管理凭证与 owner 只在「登录上报 / 连点」时加载，冷启动直接进管理面板
    // 会拿不到 x-admin-token（release 没有编译期学号，ownerXh 也为空）。
    // 这里统一前置恢复，保证任何鉴权请求都带上已有的 a1 凭证。
    await _loadAdminToken();
    final id = xh.trim().isEmpty ? ownerXh : xh.trim();
    final absolute =
        path.startsWith('http://') || path.startsWith('https://');
    late final List<String> bases;
    late final String suffix;
    if (absolute) {
      final u = Uri.parse(path);
      final origin = '${u.scheme}://${u.authority}';
      bases = [origin];
      suffix = path.substring(origin.length);
    } else {
      bases = _dataBases;
      suffix = path.startsWith('/') ? path : '/$path';
    }
    Object? last;
    for (final base in bases) {
      for (var attempt = 0; attempt < 2; attempt++) {
        try {
          await _ensureSession(id);
          // 只把 a1 发给申领它的账号：同设备切换账号后，
          // 旧管理凭证不能再跟着新账号的会话发出去。
          final isOwner = _verifiedOwner.isNotEmpty && _verifiedOwner == id;
          final hasA = isOwner && hasAdminToken;
          // 面板凭证按设备绑定：某些入口没有同步到设备记录时，服务端用
          // a1 + 设备号独立校验管理身份，不再依赖该入口的会话。
          final adminDev = hasA ? await _adminDevice() : '';
          final res = await _clientFor(base).request<dynamic>(
            '$base$suffix',
            data: data,
            queryParameters: query,
            options: Options(
              method: method,
              headers: {
                'authorization': 'Bearer $_token',
                // 版本搭车上报：服务端只用来统计活跃版本，不额外发请求
                'x-app-ver': BuildInfo.label,
                // 管理接口还要这张服务端签发的面板凭证；普通接口会忽略它
                if (hasA) 'x-admin-token': _adminToken,
                if (adminDev.isNotEmpty) 'x-admin-device': adminDev,
              },
            ),
          );
          // 记住这枚 a1 是哪个入口签发的：只有它能判定凭证是否真的失效
          if (suffix.contains('/admin/claim')) {
            _adminTokenBase = base;
            final p = await SharedPreferences.getInstance();
            await p.setString(_kAdminBase, base);
          }
          return res;
        } on DioException catch (e) {
          final code = e.response?.statusCode ?? 0;
          // 面板请求会并发打到腾讯云 / NAS / Worker，它们分属两套数据面：
          // 腾讯云用 PG，NAS 与 Worker 共用 D1，设备记录互不可见。非签发
          // 入口的 403 只代表"这个入口不认"，不能拿它反过来作废本地凭证，
          // 否则并发请求会互相清空 a1，导致整页全部失败。
          if (code == 403) {
            final sameIssuer = _sameEntry(base, _adminTokenBase);
            if (sameIssuer &&
                (_adminToken.isNotEmpty || _verifiedOwner.isNotEmpty) &&
                _adminRejected(e) &&
                !suffix.contains('/admin/claim') &&
                attempt == 0) {
              AppLog.w('风控', '管理凭证已失效，重新申领后重试');
              await _clearAdminToken();
              await claimAdminToken(id, force: true);
              if (hasAdminToken) continue;
            } else {
              AppLog.d(
                '风控',
                '${Uri.parse(base).host} 拒绝管理请求（403），仅该入口失败',
              );
            }
            last = e;
            break;
          }
          if (code == 401) {
            if (attempt == 0) {
              _clearSession();
              continue;
            }
            // 该入口不认这张令牌（两端密钥不一致时），换下一条线路
            last = e;
            break;
          }
          // 对端已关空闲连接（Node keepAliveTimeout / 隧道中转回收）：
          // 换一条新连接重试一次，这是 /settings 偶发「Loading…失败」的根因。
          if (_isConnClosed(e) && attempt == 0) {
            AppLog.d('网络', '连接被对端关闭，换新连接重试一次');
            continue;
          }
          // 网络错误 / 5xx：换下一条线路；4xx 业务错误直接抛出
          if (e.response == null || code >= 500) {
            // 数据专线抖动时先冷却，下一次请求自动退回当前隧道入口
            if (base == ServerConfig.dataBase) {
              ServerConfig.noteDataFailure();
            }
            last = e;
            break;
          }
          rethrow;
        }
      }
    }
    if (last != null) throw last;
    throw StateError('云端接口不可达');
  }

  /// 同一入口判定：base 可能带 /api 前缀，绝对 URL 只取 origin，
  /// 统一按 host 比较，避免同一台服务器被当成两个入口。
  static bool _sameEntry(String a, String b) {
    if (a.isEmpty || b.isEmpty) return true;
    final ha = Uri.tryParse(a)?.host.toLowerCase() ?? '';
    final hb = Uri.tryParse(b)?.host.toLowerCase() ?? '';
    return ha.isNotEmpty && ha == hb;
  }

  /// 服务端是否在拒绝管理凭证（而不是业务性 403，如 not_allowed）
  static bool _adminRejected(DioException e) {
    final d = e.response?.data;
    if (d is! Map) return true;
    final err = '${d['error'] ?? d['code'] ?? ''}';
    if (err.isEmpty) return true;
    return err == 'forbidden' ||
        err == 'unauthorized' ||
        err == 'not_admin' ||
        err == 'bad_admin';
  }

  /// 连接在收到响应头之前被对端关闭（复用到了已失效的 socket）
  static bool _isConnClosed(DioException e) {
    if (e.response != null) return false;
    final text = '${e.message ?? ''} ${e.error ?? ''}'.toLowerCase();
    return text.contains('connection closed') ||
        text.contains('connection reset') ||
        text.contains('connection terminated') ||
        text.contains('socketexception') ||
        text.contains('broken pipe');
  }

  /// 是否为可查看统计数据的开发者账号
  static bool isOwner(String xh) {
    final id = xh.trim();
    return id.isNotEmpty && ownerXh.isNotEmpty && id == ownerXh;
  }

  // ---------------- 管理面板凭证 ----------------
  // 由服务端认定管理员身份后签发（7 天有效，同设备续期）。
  // 本地只用于「入口是否显示 / 请求要不要带」，真正的权限判断全在服务端。

  static const String _kAdminToken = 'admin.token';
  static const String _kAdminExp = 'admin.exp';
  static const String _kAdminDevice = 'admin.device';
  static const String _kAdminOwner = 'admin.owner';
  static const String _kAdminBase = 'admin.base';
  static String _adminToken = '';
  static int _adminExp = 0;

  /// 签发当前 a1 凭证的入口。面板请求会并发打到多个入口，
  /// 其他入口（不同数据面/密钥）拒收时不能反过来作废这张有效凭证。
  static String _adminTokenBase = '';

  static bool get hasAdminToken =>
      _adminToken.isNotEmpty &&
      DateTime.now().millisecondsSinceEpoch < _adminExp;

  /// 供 UI 判断入口用：先把本地凭证读出来；没有就当场向服务端申领一次
  static Future<bool> ensureAdminReady([String? xh]) async {
    await _loadAdminToken();
    if (hasAdminToken) return true;
    final id = (xh ?? _currentXh).trim();
    if (id.isNotEmpty) await claimAdminToken(id, force: true);
    return hasAdminToken;
  }

  /// 登录后调用：向服务端申领面板凭证（非管理员会被拒，静默忽略）
  static Future<void>? _adminClaimFuture;

  static Future<void> claimAdminToken(String xh, {bool force = false}) async {
    final id = xh.trim();
    if (id.isEmpty) return;
    await _loadAdminToken();
    if (hasAdminToken) return;
    // 自动申领只对已确认的管理员发起，避免普通账号每次启动多打一次 403；
    // 手动连点头像走 force，由服务端做最终判断。
    if (!force && (ownerXh.isEmpty || id != ownerXh)) return;
    // 并发请求同时 403 时会一起走到这里：只允许一个在途申领，
    // 其余等它结束，避免互相覆盖刚签发的 a1。
    final pending = _adminClaimFuture;
    if (pending != null) {
      await pending;
      return;
    }
    final future = _doClaimAdmin(id);
    _adminClaimFuture = future;
    try {
      await future;
    } finally {
      if (identical(_adminClaimFuture, future)) _adminClaimFuture = null;
    }
  }

  static Future<void> _doClaimAdmin(String id) async {
    try {
      final dev = await _adminDevice();
      final r = await _authed(
        'POST',
        '/admin/claim',
        xh: id,
        data: {'device': dev},
      );
      final d = r.data;
      if (d is Map && d['ok'] == true) {
        _adminToken = '${d['token'] ?? ''}';
        _adminExp = (d['exp'] as num?)?.toInt() ?? 0;
        _verifiedOwner = id;
        final p = await SharedPreferences.getInstance();
        await p.setString(_kAdminToken, _adminToken);
        await p.setInt(_kAdminExp, _adminExp);
        await p.setString(_kAdminOwner, id);
        AppLog.d('风控', '已获得管理面板凭证');
      }
    } catch (e) {
      AppLog.d('风控', '申领管理凭证失败：${AppLog.brief(e)}');
    }
  }

  /// 退出登录 / 异常修复：清掉管理身份，避免同设备换号后仍携带旧 a1。
  static Future<void> clearAdminCredentials() async {
    _adminToken = '';
    _adminExp = 0;
    _verifiedOwner = '';
    _adminTokenBase = '';
    try {
      final p = await SharedPreferences.getInstance();
      await p.remove(_kAdminToken);
      await p.remove(_kAdminExp);
      await p.remove(_kAdminOwner);
      await p.remove(_kAdminBase);
    } catch (_) {}
  }

  /// 启动时恢复管理凭证与 owner：release 包没有编译期学号，
  /// 冷启动直接进管理面板时若未加载，请求会缺少 x-admin-token。
  static Future<void> warmAdmin() => _loadAdminToken();

  /// 只从本地读一次；普通用户没有管理凭证，不能每个请求都去翻一次 prefs。
  static bool _adminLoaded = false;
  static Future<void>? _adminLoading;

  static Future<void> _loadAdminToken() async {
    if (_adminLoaded) return;
    // 冷启动时多个请求会同时进来，必须共用同一个读取 Future，
    // 否则先返回的那个会带着空凭证发出请求。
    final pending = _adminLoading;
    if (pending != null) {
      await pending;
      return;
    }
    final future = _readAdminPrefs();
    _adminLoading = future;
    try {
      await future;
      _adminLoaded = true;
    } finally {
      if (identical(_adminLoading, future)) _adminLoading = null;
    }
  }

  static Future<void> _readAdminPrefs() async {
    final p = await SharedPreferences.getInstance();
    _adminToken = p.getString(_kAdminToken) ?? '';
    _adminExp = p.getInt(_kAdminExp) ?? 0;
    final owner = p.getString(_kAdminOwner) ?? '';
    if (owner.isNotEmpty) _verifiedOwner = owner;
    final base = p.getString(_kAdminBase) ?? '';
    if (base.isNotEmpty) _adminTokenBase = base;
  }

  /// 作废本地面板凭证（服务端已不认时调用，随后重新申领）
  static Future<void> _clearAdminToken() async {
    _adminToken = '';
    _adminExp = 0;
    try {
      final p = await SharedPreferences.getInstance();
      await p.remove(_kAdminToken);
      await p.remove(_kAdminExp);
    } catch (_) {}
  }

  /// 稳定的设备标识：凭证按设备续期，重装后需要重新申领
  static String _adminDeviceCache = '';
  static Future<String> _adminDevice() async {
    if (_adminDeviceCache.isNotEmpty) return _adminDeviceCache;
    final p = await SharedPreferences.getInstance();
    var v = p.getString(_kAdminDevice) ?? '';
    if (v.isEmpty) {
      final rnd = Random.secure();
      v = List.generate(16, (_) => rnd.nextInt(16).toRadixString(16)).join();
      await p.setString(_kAdminDevice, v);
    }
    _adminDeviceCache = v;
    return v;
  }

  /// 取当前会话令牌：校外隧道建连时使用，必要时自动完成设备认证。
  static Future<String> tokenFor(String xh) async {
    final id = xh.trim();
    if (id.isEmpty) throw StateError('缺少学号');
    await _ensureSession(id);
    final t = _token;
    if (t == null || t.isEmpty) throw StateError('会话不可用');
    return t;
  }

  /// 主动作废会话（隧道握手 401 时调用，下次会重新认证）。
  static void invalidateSession() => _clearSession();

  /// 上报一次该学号登录（去重由后端处理，失败静默）
  static Future<void> reportLogin(String xh) async {
    final id = xh.trim();
    if (id.isEmpty) return;
    _currentXh = id;
    // 管理员凭证挂在登录这一跳上：校内网会跳过准入校验，不能只靠 checkAllowed
    unawaited(claimAdminToken(id));
    AppLog.d('统计', '上报登录学号 $xh');
    try {
      // 学号由会话令牌标识，不再重复放在请求体里外发
      final r = await _authed('POST', '/', xh: xh.trim(), data: const {});
      AppLog.d(
        '统计',
        '上报成功 status=${r.statusCode} 返回=${r.data is Map ? r.data : ''}',
      );
    } catch (e) {
      AppLog.e('统计', '上报失败：${AppLog.brief(e)}');
    }
  }

  /// Worker 侧鉴权头：用设备私钥（Android Keystore）对请求签名，
  /// APK 里不再放任何共享密钥。签名内容与 worker.js 的 requireAuth 一致：
  ///   `${ts}\n${path}\n${sha256hex(body)}`
  static Future<Options> _workerOptions(String path, String body) async {
    final ts = DateTime.now().millisecondsSinceEpoch;
    final digest = sha256.convert(utf8.encode(body)).toString();
    final headers = <String, String>{
      'x-ts': '$ts',
      'x-pub': await DeviceAuth.publicKey(),
      'x-sig': await DeviceAuth.sign('$ts\n$path\n$digest'),
    };
    final xh = _currentXh.isNotEmpty ? _currentXh : ownerXh;
    if (xh.isNotEmpty) headers['x-xh'] = xh;
    return Options(contentType: Headers.jsonContentType, headers: headers);
  }

  /// Worker 线路的门控查询（NAS 不可达时兜底）
  static Future<Map<String, bool>> _fetchGatesFromWorker(String xh) async {
    final r = await _worker.get<dynamic>(
      '$workerBase/gates',
      queryParameters: {'xh': xh},
      options: await _workerOptions('/gates', ''),
    );
    final d = r.data;
    if (d is! Map) return const {};
    return {
      if (d['updateBlock'] is bool) 'updateBlock': d['updateBlock'] as bool,
      if (d['app'] is bool) 'app': d['app'] as bool,
    };
  }

  /// 读取统计：count 为用户数，ids 为按加入时间升序的用户学号列表，
  /// joined 为「学号 → 首次上报时间戳」，active 为「学号 → 最近活跃/版本」。
  static Future<
    ({
      int count,
      bool placeholder,
      List<String> ids,
      Map<String, int> joined,
      Map<String, ({int seen, String ver})> active,
    })
  >
  fetchCount() async {
    if (_dataBases.isNotEmpty && ownerXh.isNotEmpty) {
      try {
        final r = await _authed('GET', '/', xh: ownerXh);
        final d = r.data;
        if (d is Map && d['ids'] is List) {
          final ids = [
            for (final x in d['ids'] as List)
              if (x != null && x.toString().isNotEmpty) x.toString(),
          ];
          final joined = <String, int>{};
          final raw = d['joined'];
          if (raw is Map) {
            raw.forEach((k, v) {
              final ms = v is num ? v.toInt() : int.tryParse('$v');
              if (ms != null && ms > 0) joined['$k'] = ms;
            });
          }
          final active = <String, ({int seen, String ver})>{};
          final rawActive = d['active'];
          if (rawActive is Map) {
            rawActive.forEach((k, v) {
              if (v is! Map) return;
              final seen = v['seen'] is num ? (v['seen'] as num).toInt() : 0;
              if (seen > 0) {
                active['$k'] = (seen: seen, ver: '${v['ver'] ?? ''}');
              }
            });
          }
          AppLog.d('统计', '读取成功 count=${ids.length}');
          return (
            count: ids.length,
            placeholder: false,
            ids: ids,
            joined: joined,
            active: active,
          );
        }
        AppLog.w('统计', '读取返回异常结构 $d');
      } catch (e) {
        AppLog.e('统计', '读取失败：${AppLog.brief(e)}');
      }
    }
    return (
      count: 0,
      placeholder: true,
      ids: const <String>[],
      joined: const <String, int>{},
      active: const <String, ({int seen, String ver})>{},
    );
  }

  /// 只按学号校验 APP 准入：会话令牌已绑定学号，请求体不携带任何登录态。
  /// 明确未放行时抛 [AccessDeniedException]；网络异常照常抛出，由调用方决定是否放行。
  static Future<bool> checkAllowed(String xh) async {
    final id = xh.trim();
    if (id.isEmpty) return false;
    _currentXh = id;
    unawaited(claimAdminToken(id));
    if (ownerXh.isNotEmpty && id == ownerXh) return true;
    Response<dynamic> r;
    try {
      r = await _authed('GET', '/gates', xh: id);
    } on DioException catch (e) {
      // 只有服务端明确返回业务错误码才算拒绝，其余按网络异常上抛
      final denied = e.response == null ? null : _deniedOf(e.response!);
      if (denied != null) throw denied;
      rethrow;
    }
    final denied = _deniedOf(r);
    if (denied != null) throw denied;
    final d = r.data;
    if (d is Map && d.containsKey(gateApp)) {
      if (d[gateApp] == true) return true;
      throw AccessDeniedException('not_allowed', '未开通公网通道，请使用校园网连接或联系管理员开通');
    }
    // 结构不认识时不拦，交给后续真实请求判断
    return true;
  }

  /// 一次查询某学号的云端门控：
  /// 更新黑名单屏蔽 + APP 准入（默认禁止）。
  /// 网络失败时 APP 准入回退到上次成功结果（默认禁止），避免离线绕过。
  static Future<Map<String, bool>> fetchGates(String xh) async {
    final xh0 = xh.trim();
    final result = {gateUpdateBlock: false, gateApp: false};
    if (xh0.isEmpty) return result;
    // 开发者恒有 APP 权限，且不受更新黑名单影响
    if (ownerXh.isNotEmpty && xh0 == ownerXh) {
      return {gateUpdateBlock: false, gateApp: true};
    }
    try {
      // 会话已绑定学号，不再用 URL 查询参数传学号（避免出现在访问日志里）
      final r = await _authed('GET', '/gates', xh: xh0);
      final d = r.data;
      if (d is Map) {
        result[gateUpdateBlock] = d[gateUpdateBlock] == true;
        result[gateApp] = d[gateApp] == true;
        await _writeAppCache(xh0, result[gateApp]!);
        AppLog.d('风控', '学号$xh0 门控 $result');
        return result;
      }
    } catch (e) {
      AppLog.e('风控', '学号$xh0 门控查询失败：${AppLog.brief(e)}');
      // 双线路：NAS 不可达时用 Worker 兜底（更新黑名单 + APP 准入）
      if (workerBase.isNotEmpty) {
        try {
          final w = await _fetchGatesFromWorker(xh0);
          if (w.isNotEmpty) {
            result[gateUpdateBlock] = w[gateUpdateBlock] ?? false;
            result[gateApp] = w[gateApp] ?? false;
            AppLog.d('风控', 'Worker 兜底门控 $result');
            return result;
          }
        } catch (we) {
          AppLog.w('风控', 'Worker 门控也失败：$we');
        }
      }
    }
    result[gateApp] = await _readAppCache(xh0) ?? false;
    return result;
  }

  /// 数据屏（仅管理员）：从指定入口读取运维指标。
  /// 返回 `{ok, ts, days, users, devices, versions, feedback, gates, logs}`，
  /// 失败直接抛出，由调用方按线路标记不可达。
  static Future<Map<String, dynamic>> fetchOpsMetrics(
    String base, {
    int days = 7,
  }) async {
    final r = await _authed(
      'GET',
      '$base/admin/metrics',
      xh: ownerXh,
      query: {'days': '$days'},
    );
    final d = r.data;
    if (d is Map && d['ok'] == true) return Map<String, dynamic>.from(d);
    throw StateError('读取失败');
  }

  /// 数据屏：清理某个入口最近 [days] 天的故障日志，返回删除条数。
  static Future<int> clearOpsLogs(String base, {int days = 7}) async {
    final r = await _authed(
      'POST',
      '$base/admin/logs/clear',
      xh: ownerXh,
      data: {'days': days},
    );
    final d = r.data;
    if (d is! Map || d['ok'] != true) throw StateError('清理失败');
    final v = d['removed'];
    return v is num ? v.toInt() : int.tryParse('$v') ?? 0;
  }

  /// 云端名单管理（仅管理员）：查询某功能某类型名单的学号列表。
  /// [block] 为 true 表示黑名单（更新），false 表示白名单（APP 准入）。
  static Future<({bool ok, List<String> list, String? error})> fetchPermList(
    String feature, {
    required bool block,
  }) async {
    try {
      final r = await _authed(
        'GET',
        '/perm',
        xh: ownerXh,
        query: {'feature': feature, 'type': block ? 'block' : 'allow'},
      );
      final d = r.data;
      if (d is Map && d['ok'] == true && d['list'] is List) {
        return (
          ok: true,
          list: [for (final x in d['list'] as List) x.toString()],
          error: null,
        );
      }
      return (
        ok: false,
        list: const <String>[],
        error: d is Map ? '${d['error'] ?? '查询失败'}' : '查询失败',
      );
    } catch (e) {
      AppLog.e('风控', '名单查询失败：${AppLog.brief(e)}');
      return (ok: false, list: const <String>[], error: '$e');
    }
  }

  /// 运行设置（仅管理员）：设备自动换绑开关，默认开启。
  static Future<({bool ok, bool allowRebind, String? error})>
  fetchSettings() async {
    try {
      final r = await _authed('GET', '/settings', xh: ownerXh);
      final d = r.data;
      if (d is Map && d['ok'] == true) {
        return (ok: true, allowRebind: d['allowRebind'] != false, error: null);
      }
      return (ok: false, allowRebind: true, error: '读取失败');
    } catch (e) {
      AppLog.e('设置', '运行设置读取失败：${AppLog.brief(e)}');
      return (ok: false, allowRebind: true, error: '$e');
    }
  }

  /// 运行设置（仅管理员）：修改自动换绑开关。
  static Future<({bool ok, bool allowRebind, String? error})> setAllowRebind(
    bool allow,
  ) async {
    try {
      final r = await _authed(
        'POST',
        '/settings',
        xh: ownerXh,
        data: {'allowRebind': allow},
      );
      final d = r.data;
      if (d is Map && d['ok'] == true) {
        AppLog.d('设置', '自动换绑 = ${d['allowRebind'] != false}');
        return (ok: true, allowRebind: d['allowRebind'] != false, error: null);
      }
      return (ok: false, allowRebind: !allow, error: '保存失败');
    } catch (e) {
      AppLog.e('设置', '运行设置保存失败：${AppLog.brief(e)}');
      return (ok: false, allowRebind: !allow, error: '$e');
    }
  }

  /// 学号备注（仅管理员）：一次拉取全部备注，key 为完整学号。
  static Future<({bool ok, Map<String, String> notes, String? error})>
  fetchNotes() async {
    try {
      final r = await _authed('GET', '/notes', xh: ownerXh);
      final d = r.data;
      if (d is Map && d['ok'] == true && d['notes'] is Map) {
        final notes = <String, String>{};
        (d['notes'] as Map).forEach((k, v) {
          if (v is String && v.trim().isNotEmpty) notes['$k'] = v.trim();
        });
        return (ok: true, notes: notes, error: null);
      }
      return (ok: true, notes: const <String, String>{}, error: null);
    } catch (e) {
      AppLog.e('统计', '备注读取失败：${AppLog.brief(e)}');
      return (ok: false, notes: const <String, String>{}, error: '$e');
    }
  }

  /// 学号备注（仅管理员）：写入或清空（空字符串表示删除）。
  static Future<bool> setNote(String xh, String note) async {
    try {
      final r = await _authed(
        'POST',
        '/notes',
        xh: ownerXh,
        data: {'xh': xh.trim(), 'note': note.trim()},
      );
      final d = r.data;
      return d is Map && d['ok'] == true;
    } catch (e) {
      AppLog.e('统计', '备注保存失败：${AppLog.brief(e)}');
      return false;
    }
  }

  /// 云端名单管理（仅管理员）：对某功能某类型名单添加 / 移除学号。
  static Future<({bool ok, List<String> list, String? error})> managePermList({
    required String feature,
    required bool block,
    required String action,
    required String xh,
  }) async {
    if (!RegExp(r'^\d{6,20}$').hasMatch(xh)) {
      return (ok: false, list: const <String>[], error: '学号格式不正确');
    }
    try {
      final r = await _authed(
        'POST',
        '/perm',
        xh: ownerXh,
        data: {
          'feature': feature,
          'type': block ? 'block' : 'allow',
          'action': action,
          'xh': xh.trim(),
        },
      );
      final d = r.data;
      if (d is Map && d['ok'] == true && d['list'] is List) {
        final list = [for (final x in d['list'] as List) x.toString()];
        AppLog.d(
          '风控',
          '${block ? '黑名单' : '白名单'} $feature $action ${xh.trim()} 成功，当前共 ${list.length} 人',
        );
        return (ok: true, list: list, error: null);
      }
      return (
        ok: false,
        list: const <String>[],
        error: d is Map ? '${d['error'] ?? '操作失败'}' : '操作失败',
      );
    } catch (e) {
      AppLog.e('风控', '名单操作失败：${AppLog.brief(e)}');
      return (ok: false, list: const <String>[], error: '$e');
    }
  }

  /// 邀请码兑换（普通用户）：只提交码本身，服务端按档案里绑定的学号开通。
  static Future<({bool ok, String? error})> redeemInvite(
    String code, {
    required String xh,
  }) async {
    final c = code.trim().toLowerCase();
    if (!RegExp(r'^[a-z0-9]{6}$').hasMatch(c)) {
      return (ok: false, error: '邀请码是 6 位字母或数字');
    }
    try {
      final r = await _authed(
        'POST',
        '/invite/redeem',
        xh: xh,
        data: {'code': c},
      );
      final d = r.data;
      if (d is Map && d['ok'] == true) {
        AppLog.d('风控', '邀请码兑换成功');
        return (ok: true, error: null);
      }
      final err = d is Map ? '${d['error'] ?? ''}' : '';
      return (ok: false, error: _inviteErrorText(err));
    } catch (e) {
      AppLog.e('风控', '邀请码兑换失败：${AppLog.brief(e)}');
      return (ok: false, error: '网络异常，请稍后重试');
    }
  }

  static String _inviteErrorText(String code) => switch (code) {
    'wrong_account' => '这个邀请码不属于当前账号',
    'revoked' => '邀请码已失效',
    'expired' => '邀请码已过期',
    'bad_code' => '邀请码是 6 位字母或数字',
    'rate_limited' => '尝试过于频繁，请稍后再试',
    _ => '邀请码无效',
  };

  /// 邀请码台账（仅管理员）：码、绑定学号、状态与发放时间。
  static Future<
    ({
      bool ok,
      List<InviteRecord> items,
      Map<String, int> stats,
      String? error,
    })
  >
  fetchInvites() async {
    try {
      final r = await _authed('GET', '/admin/invites', xh: ownerXh);
      final d = r.data;
      if (d is Map && d['ok'] == true) {
        final items = <InviteRecord>[
          for (final x in (d['items'] as List? ?? const []))
            if (x is Map) InviteRecord.fromJson(Map<String, dynamic>.from(x)),
        ];
        final stats = <String, int>{};
        if (d['stats'] is Map) {
          for (final e in (d['stats'] as Map).entries) {
            stats['${e.key}'] = e.value is num ? (e.value as num).toInt() : 0;
          }
        }
        return (ok: true, items: items, stats: stats, error: null);
      }
      return (
        ok: false,
        items: const <InviteRecord>[],
        stats: const <String, int>{},
        error: '查询失败',
      );
    } catch (e) {
      AppLog.e('风控', '邀请码台账查询失败：${AppLog.brief(e)}');
      return (
        ok: false,
        items: const <InviteRecord>[],
        stats: const <String, int>{},
        error: '$e',
      );
    }
  }

  /// 发放邀请码（仅管理员）：[days] 为 0 表示永久有效。
  static Future<({bool ok, String code, String? error})> issueInvite(
    String xh, {
    int days = 0,
  }) async {
    if (!RegExp(r'^\d{6,20}$').hasMatch(xh.trim())) {
      return (ok: false, code: '', error: '学号格式不正确');
    }
    try {
      final r = await _authed(
        'POST',
        '/admin/invites',
        xh: ownerXh,
        data: {'xh': xh.trim(), 'days': days},
      );
      final d = r.data;
      if (d is Map && d['ok'] == true) {
        final code = '${d['code'] ?? ''}';
        AppLog.d('风控', '已发码 ${xh.trim()}');
        return (ok: true, code: code, error: null);
      }
      return (
        ok: false,
        code: '',
        error: d is Map ? '${d['error'] ?? '发放失败'}' : '发放失败',
      );
    } catch (e) {
      AppLog.e('风控', '发放邀请码失败：${AppLog.brief(e)}');
      return (ok: false, code: '', error: '$e');
    }
  }

  /// 作废邀请码（仅管理员）
  static Future<bool> revokeInvite(String code) async {
    try {
      final r = await _authed(
        'POST',
        '/admin/invites/revoke',
        xh: ownerXh,
        data: {'code': code.trim().toLowerCase()},
      );
      final d = r.data;
      return d is Map && d['ok'] == true;
    } catch (e) {
      AppLog.e('风控', '作废邀请码失败：${AppLog.brief(e)}');
      return false;
    }
  }

  /// 云端公告（登录用户可读）：一次取回「全量公告」与「首次登录公告」。
  ///
  /// 两者用途不同：全量公告是运维通知（维护、故障），首次登录公告只对新用户
  /// 弹一次（见 [takeFirstLoginPending]），分开发送避免互相顶掉。
  static Future<
    ({
      ({String text, int at})? notice,
      ({String text, int at})? first,
    })
  >
  fetchNotices(String xh) async {
    const empty = (notice: null, first: null);
    final id = xh.trim();
    if (id.isEmpty) return empty;
    try {
      final r = await _authed('GET', '/notice', xh: id);
      final d = r.data;
      if (d is Map) {
        ({String text, int at})? one(Object? raw) {
          if (raw is! Map) return null;
          final text = '${raw['text'] ?? ''}'.trim();
          if (text.isEmpty) return null;
          final at = raw['at'] is num ? (raw['at'] as num).toInt() : 0;
          return (text: text, at: at);
        }

        return (notice: one(d['notice']), first: one(d['firstNotice']));
      }
    } catch (e) {
      AppLog.w('公告', '读取失败：${AppLog.brief(e)}');
    }
    return empty;
  }

  /// 首次登录公告的「待展示」标记：服务端在设备首次登记时下发 `first:true`，
  /// 这里落一个本地标记，启动检查时取走并清除 —— 只弹一次，且老用户升级不补弹。
  static String _firstKey(String xh) => 'notice.first_pending.${xh.trim()}';

  static Future<void> _markFirstLogin(String xh) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setBool(_firstKey(xh), true);
    } catch (_) {}
  }

  /// 读取并清除待展示标记（没有则返回 false）
  static Future<bool> takeFirstLoginPending(String xh) async {
    try {
      final p = await SharedPreferences.getInstance();
      final key = _firstKey(xh);
      if (p.getBool(key) != true) return false;
      await p.remove(key);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 公告下发 / 清空（仅管理员，空文本表示撤下公告）。
  static Future<({bool ok, String? error})> publishNotice(String text) =>
      _postNotice('text', text, name: text.trim().isEmpty ? '公告撤下' : '公告下发');

  /// 首次登录公告下发 / 清空（仅管理员，只对新用户弹一次）。
  static Future<({bool ok, String? error})> publishFirstNotice(String text) =>
      _postNotice(
        'firstText',
        text,
        name: text.trim().isEmpty ? '首登公告撤下' : '首登公告下发',
      );

  static Future<({bool ok, String? error})> _postNotice(
    String field,
    String text, {
    required String name,
  }) async {
    final sw = Stopwatch()..start();
    final n = text.trim().length;
    try {
      final r = await _authed(
        'POST',
        '/notice',
        xh: ownerXh,
        data: {field: text.trim()},
      );
      final d = r.data;
      if (d is Map && d['ok'] == true) {
        AppLog.feature(
          name,
          ok: true,
          ms: sw.elapsedMilliseconds,
          detail: n == 0 ? '已清空' : '$n 字',
        );
        return (ok: true, error: null);
      }
      final err = d is Map ? '${d['error'] ?? '下发失败'}' : '下发失败';
      AppLog.feature(name, ok: false, ms: sw.elapsedMilliseconds, detail: err);
      return (ok: false, error: err);
    } catch (e) {
      AppLog.feature(
        name,
        ok: false,
        ms: sw.elapsedMilliseconds,
        detail: AppLog.brief(e),
      );
      return (ok: false, error: '$e');
    }
  }

  /// 提交意见反馈（需已登录会话）。内容由服务端落盘到 NAS。
  static Future<({bool ok, FeedbackThread? item, String? error})>
  submitFeedback(String xh, String text) async {
    final id = xh.trim();
    final body = text.trim();
    if (id.isEmpty) {
      return (ok: false, item: null, error: '请先登录后再提交反馈');
    }
    if (body.isEmpty) {
      return (ok: false, item: null, error: '请填写反馈内容');
    }
    final sw = Stopwatch()..start();
    try {
      final r = await _authed(
        'POST',
        '/feedback',
        xh: id,
        data: {'text': body},
      );
      final d = r.data;
      if (d is Map && d['ok'] == true) {
        AppLog.feature(
          '提交反馈',
          ok: true,
          ms: sw.elapsedMilliseconds,
          detail: '${body.length} 字',
        );
        final raw = d['item'];
        final item = raw is Map
            ? FeedbackThread.fromMap(Map<String, dynamic>.from(raw))
            : null;
        return (ok: true, item: item, error: null);
      }
      final err = d is Map ? '${d['error'] ?? '提交失败'}' : '提交失败';
      AppLog.feature(
        '提交反馈',
        ok: false,
        ms: sw.elapsedMilliseconds,
        detail: err,
      );
      return (ok: false, item: null, error: err);
    } catch (e) {
      AppLog.feature(
        '提交反馈',
        ok: false,
        ms: sw.elapsedMilliseconds,
        detail: AppLog.brief(e),
      );
      final d = e is DioException ? e.response?.data : null;
      final msg = d is Map ? '${d['error'] ?? ''}'.trim() : '';
      return (ok: false, item: null, error: msg.isNotEmpty ? msg : '$e');
    }
  }

  /// 我的反馈（[all] 仅管理员可用，返回全部用户的反馈）。
  static Future<({bool ok, List<FeedbackThread> list, String? error})>
  fetchFeedback(String xh, {bool all = false}) async {
    final id = xh.trim();
    if (!all && id.isEmpty) {
      return (ok: false, list: const <FeedbackThread>[], error: '请先登录');
    }
    try {
      final r = await _authed(
        'GET',
        '/feedback',
        xh: all ? ownerXh : id,
        query: all ? const {'all': '1'} : null,
      );
      final d = r.data;
      if (d is Map && d['ok'] == true && d['list'] is List) {
        final list = [
          for (final x in d['list'] as List)
            if (x is Map) FeedbackThread.fromMap(Map<String, dynamic>.from(x)),
        ];
        return (ok: true, list: list, error: null);
      }
      return (
        ok: false,
        list: const <FeedbackThread>[],
        error: d is Map ? '${d['error'] ?? '读取失败'}' : '读取失败',
      );
    } catch (e) {
      AppLog.w('反馈', '读取反馈失败：${AppLog.brief(e)}');
      return (ok: false, list: const <FeedbackThread>[], error: '$e');
    }
  }

  /// 已读回执：管理员回复后客户端展示过即标记，避免每次启动重复提醒。
  static Future<bool> markFeedbackRead(String xh, String id) async {
    final who = xh.trim();
    if (who.isEmpty || id.isEmpty) return false;
    try {
      final r = await _authed(
        'POST',
        '/feedback',
        xh: who,
        data: {'action': 'read', 'id': id},
      );
      final d = r.data;
      return d is Map && d['ok'] == true;
    } catch (e) {
      AppLog.w('反馈', '标记已读失败：${AppLog.brief(e)}');
      return false;
    }
  }

  /// 撤回一条尚未处理的反馈；撤回后可修改内容重新提交。
  static Future<({bool ok, String? error})> withdrawFeedback(
    String xh,
    String id,
  ) async {
    final who = xh.trim();
    if (who.isEmpty || id.isEmpty) {
      return (ok: false, error: '请先登录');
    }
    try {
      final r = await _authed(
        'POST',
        '/feedback',
        xh: who,
        data: {'action': 'withdraw', 'id': id},
      );
      final d = r.data;
      if (d is Map && d['ok'] == true) {
        AppLog.feature('撤回反馈', ok: true, detail: id);
        return (ok: true, error: null);
      }
      final err = d is Map ? '${d['error'] ?? '撤回失败'}' : '撤回失败';
      AppLog.feature('撤回反馈', ok: false, detail: err);
      return (ok: false, error: err);
    } catch (e) {
      AppLog.w('反馈', '撤回失败：${AppLog.brief(e)}');
      return (ok: false, error: '$e');
    }
  }

  /// 管理员手动清理已处理（已批阅/已回复）的反馈，返回删除条数。
  static Future<({bool ok, int removed, String? error})> purgeFeedback() async {
    final sw = Stopwatch()..start();
    try {
      final r = await _authed(
        'POST',
        '/feedback',
        xh: ownerXh,
        data: const {'action': 'purge'},
      );
      final d = r.data;
      if (d is Map && d['ok'] == true) {
        final removed = d['removed'] is num ? (d['removed'] as num).toInt() : 0;
        AppLog.feature(
          '清理反馈',
          ok: true,
          ms: sw.elapsedMilliseconds,
          detail: '删除 $removed 条',
        );
        return (ok: true, removed: removed, error: null);
      }
      final err = d is Map ? '${d['error'] ?? '清理失败'}' : '清理失败';
      AppLog.feature(
        '清理反馈',
        ok: false,
        ms: sw.elapsedMilliseconds,
        detail: err,
      );
      return (ok: false, removed: 0, error: err);
    } catch (e) {
      AppLog.feature(
        '清理反馈',
        ok: false,
        ms: sw.elapsedMilliseconds,
        detail: AppLog.brief(e),
      );
      return (ok: false, removed: 0, error: '$e');
    }
  }

  /// 管理员按条删除反馈（长按多选后提交）
  static Future<({bool ok, int removed, String? error})> deleteFeedback(
    List<String> ids,
  ) async {
    if (ids.isEmpty) return (ok: false, removed: 0, error: '未选择反馈');
    try {
      final r = await _authed(
        'POST',
        '/feedback',
        xh: ownerXh,
        data: {'action': 'delete', 'ids': ids},
      );
      final d = r.data;
      if (d is Map && d['ok'] == true) {
        final removed = d['removed'] is num ? (d['removed'] as num).toInt() : 0;
        AppLog.d('反馈', '按条删除 $removed 条');
        return (ok: true, removed: removed, error: null);
      }
      return (
        ok: false,
        removed: 0,
        error: d is Map ? '${d['error'] ?? '删除失败'}' : '删除失败',
      );
    } catch (e) {
      AppLog.w('反馈', '按条删除失败：${AppLog.brief(e)}');
      return (ok: false, removed: 0, error: '$e');
    }
  }

  /// 管理员批阅：accept / reject / close，可附回复正文。
  static Future<({bool ok, FeedbackThread? item, String? error})>
  reviewFeedback({
    required String id,
    required String status,
    String reply = '',
  }) async {
    final sw = Stopwatch()..start();
    try {
      final r = await _authed(
        'POST',
        '/feedback',
        xh: ownerXh,
        data: {'action': status, 'id': id, 'reply': reply.trim()},
      );
      final d = r.data;
      if (d is Map && d['ok'] == true) {
        final raw = d['item'];
        final item = raw is Map
            ? FeedbackThread.fromMap(Map<String, dynamic>.from(raw))
            : null;
        AppLog.feature(
          '批阅反馈',
          ok: true,
          ms: sw.elapsedMilliseconds,
          detail: '$status${reply.trim().isEmpty ? '' : ' · 含回复'}',
        );
        return (ok: true, item: item, error: null);
      }
      final err = d is Map ? '${d['error'] ?? '批阅失败'}' : '批阅失败';
      AppLog.feature(
        '批阅反馈',
        ok: false,
        ms: sw.elapsedMilliseconds,
        detail: err,
      );
      return (ok: false, item: null, error: err);
    } catch (e) {
      AppLog.feature(
        '批阅反馈',
        ok: false,
        ms: sw.elapsedMilliseconds,
        detail: AppLog.brief(e),
      );
      return (ok: false, item: null, error: '$e');
    }
  }

  /// 故障日志上报：Cloudflare Worker 与本机（NAS）**各写一份**。
  /// 任一端成功即视为已上报；两端都失败才留在内存等下一次窗口。
  /// 只上报已脱敏的 W/E 级日志，且由调用方控制「每设备每天 ≤1 次」。
  static Future<bool> reportFaults({
    required String device,
    required List<Map<String, dynamic>> bundle,
  }) async {
    if (bundle.isEmpty) return false;
    final payload = <String, dynamic>{
      'version': BuildInfo.label,
      'device': device,
      if (_currentXh.isNotEmpty) 'xh': _currentXh,
      'bundle': bundle,
    };
    final results = await Future.wait([
      _postFaultsWorker(payload),
      _postFaultsNas(payload),
    ]);
    return results.contains(true);
  }

  /// 本机（NAS）侧：用设备私钥签名上报。
  /// 不要求登录态——登录失败（图形码/密码错）才是最需要日志的场景。
  static Future<bool> _postFaultsNas(Map<String, dynamic> payload) async {
    final base = _backendUrl.trim();
    if (base.isEmpty) return false;
    try {
      final body = jsonEncode(payload);
      final r = await _plain.post<dynamic>(
        '$base/report',
        data: body,
        options: await _workerOptions('/report', body),
      );
      final d = r.data;
      return d is Map && d['ok'] == true;
    } catch (e) {
      AppLog.d('上报', '故障日志写入本机失败：${AppLog.brief(e)}');
      return false;
    }
  }

  /// Worker 侧故障上报：同样要求设备签名（未登录也必须有设备密钥）。
  static Future<bool> _postFaultsWorker(Map<String, dynamic> payload) async {
    final base = workerBase.trim();
    if (base.isEmpty) return false;
    try {
      final body = jsonEncode(payload);
      final r = await _worker.post<dynamic>(
        '$base/report',
        data: body,
        options: await _workerOptions('/report', body),
      );
      final d = r.data;
      return d is Map && d['ok'] == true;
    } catch (e) {
      // 只能用 D 级：W/E 会被 ErrorReporter 再收一次，变成上报回环
      AppLog.d('上报', '故障日志写入 $base 失败：${AppLog.brief(e)}');
      return false;
    }
  }

  /// 云端下发公网入口与更新源（仅管理员）。逐个入口尝试，任一成功即止。
  /// [defaultUrl] / [defaultUpdate] 指定客户端的默认登录入口与默认更新源。
  ///
  /// [updateSynced] 表示服务端是否确认保存了更新源；旧版服务端会忽略该字段，
  /// 此时更新源只在本机生效，需要升级后端后才能云端分发。
  static Future<({bool ok, bool updateSynced, String? error})>
  saveTunnelEndpoints(
    List<Map<String, String>> endpoints, {
    String? defaultUrl,
    String? dataUrl,
    List<Map<String, String>>? updateSources,
    String? defaultUpdate,
  }) async {
    // 必须同时落两条数据面：
    //  - 腾讯云（PG）是客户端 refresh() 的优先读取源；
    //  - Worker / NAS 共用 D1，是 NAS 停机时的兜底。
    // 只写其中一边会出现「提示保存成功，刷新后又变回旧顺序」。
    final pgBase = ServerConfig.dataApiBase.trim();
    final d1Bases = <String>[];
    final w = workerBase.trim();
    if (w.isNotEmpty) d1Bases.add(w);
    for (final e in ServerConfig.ordered) {
      if (e.base != pgBase && !d1Bases.contains(e.base)) d1Bases.add(e.base);
    }

    Future<({bool ok, bool synced, String? error})> writeTo(String base) async {
      try {
        final r = await _authed(
          'POST',
          '$base/tunnel/endpoints',
          xh: ownerXh,
          data: {
            'endpoints': endpoints,
            if (defaultUrl != null && defaultUrl.isNotEmpty)
              'default': defaultUrl,
            // 空串表示取消数据专用入口；不传则服务端保留原值
            'dataTunnel': ?dataUrl,
            'updateSources': ?updateSources,
            if (defaultUpdate != null && defaultUpdate.isNotEmpty)
              'defaultUpdate': defaultUpdate,
          },
        );
        final d = r.data;
        if (d is Map && d['ok'] == true) {
          AppLog.d('通道', '入口配置已写入 $base');
          return (ok: true, synced: d['updateSources'] is List, error: null);
        }
        return (
          ok: false,
          synced: false,
          error: d is Map ? '${d['error'] ?? '保存失败'}' : '保存失败',
        );
      } catch (err) {
        return (ok: false, synced: false, error: '$err');
      }
    }

    ({bool ok, bool synced, String? error}) pg = (
      ok: false,
      synced: false,
      error: null,
    );
    if (pgBase.isNotEmpty) pg = await writeTo(pgBase);
    // D1 是同一份数据，Worker 成功就不再重复写 NAS。
    ({bool ok, bool synced, String? error}) d1 = (
      ok: false,
      synced: false,
      error: null,
    );
    for (final base in d1Bases) {
      d1 = await writeTo(base);
      if (d1.ok) break;
    }
    final ok = pg.ok || d1.ok;
    return (
      ok: ok,
      updateSynced: pg.synced || d1.synced,
      error: ok ? null : (pg.error ?? d1.error),
    );
  }
}

/// 一条意见反馈（含管理员批阅结果与回复）。
class FeedbackThread {
  const FeedbackThread({
    required this.id,
    required this.xh,
    required this.text,
    required this.at,
    required this.status,
    required this.reply,
    required this.replyAt,
    required this.readAt,
  });

  final String id;
  final String xh;
  final String text;
  final int at;

  /// pending / accepted / rejected / closed
  final String status;
  final String reply;
  final int replyAt;
  final int readAt;

  bool get hasReply => reply.trim().isNotEmpty && replyAt > 0;

  /// 管理员批阅/回复过且用户尚未查看。
  bool get unread => replyAt > 0 && readAt < replyAt;

  String get statusLabel => switch (status) {
    'accepted' => '已接受',
    'rejected' => '未采纳',
    'closed' => '已结束',
    _ => '待处理',
  };

  DateTime get time => DateTime.fromMillisecondsSinceEpoch(at);

  factory FeedbackThread.fromMap(Map<String, dynamic> map) {
    int numOf(String key) {
      final v = map[key];
      return v is num ? v.toInt() : int.tryParse('$v') ?? 0;
    }

    return FeedbackThread(
      id: '${map['id'] ?? ''}',
      xh: '${map['xh'] ?? ''}',
      text: '${map['text'] ?? ''}',
      at: numOf('at'),
      status: '${map['status'] ?? 'pending'}',
      reply: '${map['reply'] ?? ''}',
      replyAt: numOf('replyAt'),
      readAt: numOf('readAt'),
    );
  }
}

/// 设备密钥：私钥常驻 Android Keystore，Flutter 侧只能读取公钥和请求签名。
class DeviceAuth {
  DeviceAuth._();

  static const MethodChannel _ch = MethodChannel('cn.gdou.xiuhong/auth');
  static String? _publicKey;

  static Future<String> publicKey() async {
    final cached = _publicKey;
    if (cached != null) return cached;
    final value = await _ch.invokeMethod<String>('publicKey');
    _publicKey = value ?? '';
    return _publicKey!;
  }

  static Future<String> sign(String data) async {
    final value = await _ch.invokeMethod<String>('sign', {'data': data});
    return value ?? '';
  }
}

/// 邀请码档案：一个码绑一个学号，管理员据此核对发放与使用情况。
class InviteRecord {
  const InviteRecord({
    required this.code,
    required this.xh,
    required this.at,
    required this.exp,
    required this.usedAt,
    required this.state,
  });

  final String code;
  final String xh;
  final int at;
  final int exp;
  final int usedAt;

  /// unused / used / revoked / expired
  final String state;

  factory InviteRecord.fromJson(Map<String, dynamic> j) => InviteRecord(
    code: '${j['code'] ?? ''}',
    xh: '${j['xh'] ?? ''}',
    at: (j['at'] as num?)?.toInt() ?? 0,
    exp: (j['exp'] as num?)?.toInt() ?? 0,
    usedAt: (j['usedAt'] as num?)?.toInt() ?? 0,
    state: '${j['state'] ?? ''}',
  );

  String get stateText => switch (state) {
    'used' => '已使用',
    'revoked' => '已作废',
    'expired' => '已过期',
    _ => '待使用',
  };
}

/// 读取使用人数与用户列表（placeholder=true 表示云端不可达，回退本地）
final usageCountProvider =
    FutureProvider<
      ({
        int count,
        bool placeholder,
        List<String> ids,
        Map<String, int> joined,
        Map<String, ({int seen, String ver})> active,
      })
    >((ref) {
      return UsageTracker.fetchCount();
    });
