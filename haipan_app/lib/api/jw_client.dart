import 'dart:async';
import 'dart:io' show HttpClient, Platform;

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:dio_cookie_manager/dio_cookie_manager.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../util/app_log.dart';
import '../util/school_config.dart';
import '../util/secure_cookie_storage.dart';
import '../util/wfw_url_heal.dart'
    show healWfwWrongSsoUrl, keepAuthInsideWfw, normalizeWfwAuthUrl;
import 'jw_endpoints.dart';

/// 会话过期异常：任何数据接口返回登录页 HTML / 302 时抛出
class SessionExpiredException implements Exception {
  final String message;
  SessionExpiredException([this.message = '登录已过期，请重新登录']);
  @override
  String toString() => message;
}

/// 教务通道暂时不可用（隧道未就绪 901 / 网关 5xx）。
/// 属于可重试的预期情况，调用方按 W 记录，不要当成故障级错误刷屏。
class JwUnavailableException implements Exception {
  final int code;
  JwUnavailableException(this.code);
  @override
  String toString() => '教务接口暂时不可用（HTTP $code）';
}

/// Dio + 持久化 Cookie 会话（正方教务：纯 Cookie 鉴权，无 token/CSRF）
class JwClient {
  static const base = SchoolConfig.jwBase;

  /// 学校官方 WebVPN（wfw）网关：按原路径直通教务（`wfw/xtgl/...` → jw）
  static const wfwHost = SchoolConfig.wfwHost;
  static const wfwBase = SchoolConfig.wfwBase;
  static const wfwJwBase = wfwBase;

  /// 官方通道下教务请求的前缀（网关会话 Cookie 的作用域）。
  ///
  /// 旧版网关用 `/https://jw.gdou.edu.cn` 拼接式前缀，新版零信任会改成
  /// `/http/<哈希>` 形态，所以这里改成运行期从门户页里抓取并持久化。
  String _wfwPrefix = defaultWfwPrefix;

  /// 兼容老网关的默认前缀（抓不到新前缀时继续用它）
  static const defaultWfwPrefix = '/${SchoolConfig.jwBase}';

  static const _kPrefWfwPrefix = 'jw.wfw_prefix';

  /// 是否已切到官方通道（持久化，冷启动时在 _init 里恢复）
  bool _wfw = false;
  bool get wfwMode => _wfw;

  /// 上一次「复用另一条通道会话」失败的原因，用于日志定位是没会话还是探测失败。
  String? lastChannelProbeError;

  /// 上一次登录态探测是否因网络问题失败（超时/连接失败），
  /// 而不是服务端明确回了「未登录」。会话层据此区分「真的过期」与「网络抖动」。
  bool lastProbeNetworkError = false;
  static const _kPrefWfw = 'jw.wfw';

  /// 桌面 UA：正方页面与学校零信任网关在移动端 UA 下会降级渲染甚至拿不到数据，
  /// 因此 Dio 与 WebView 统一使用同一串桌面 UA。
  static const desktopUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36 Edg/126.0.0.0';

  final Dio dio = Dio(
    BaseOptions(
      baseUrl: base,
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 20),
      followRedirects: true,
      // 桌面 UA，避免服务端按移动端降级
      headers: {'User-Agent': desktopUserAgent},
    ),
  );

  PersistCookieJar? _jar;
  final _ready = Completer<void>();

  /// 会话过期回调（由 sessionProvider 注入，负责跳登录页）
  void Function()? onSessionExpired;

  /// 连接失败兜底：启用校外通道后重试一次（由启动流程注入）
  Future<bool> Function()? onConnectionError;

  /// 等待隧道真正可用（本地监听 + 上游就绪），用于 901 重试前的等待
  Future<void> Function()? onTunnelWarm;

  JwClient() {
    dio.interceptors.add(
      InterceptorsWrapper(
        // 官方通道：网关把会话 Cookie 绑在代理前缀路径上，
        // 所有教务请求都要带上同一个前缀，否则探测会被判为未登录
        onRequest: (o, handler) {
          if (_wfw) {
            final p = o.path;
            if (p.startsWith('/') && !p.startsWith(_wfwPrefix)) {
              o.path = '$_wfwPrefix$p';
            }
            o.baseUrl = wfwBase;
          }
          handler.next(o);
        },
        onResponse: _detectSessionExpired,
        onError: (e, handler) async {
          // 302 被拦截时（followRedirects=false 的探针除外）也视为会话过期
          if (e.response?.statusCode == 302) {
            final path = e.requestOptions.path;
            // 探针的 302 本身就是「待判定」的结果，交给 probeLoggedIn 给结论。
            // 在这里触发自愈的话，网关一次正常的换票跳转就会弹出「登录已过期」
            // ——实测 18:29 就是这样误判的（20 秒后同一份 Cookie 仍然有效）。
            if (e.requestOptions.extra[_kHop] == true) {
              return handler.next(e);
            }
            if (!path.contains('login')) {
              // 先让会话层尝试自愈（换通道 / 静默续期），失败才会提示用户
              onSessionExpired?.call();
              return handler.reject(
                DioException(
                  requestOptions: e.requestOptions,
                  error: SessionExpiredException(),
                ),
              );
            }
          }
          // 校外直连失败：试着切到通道后再请求一次
          final fallback = onConnectionError;
          final connectionFailed =
              e.type == DioExceptionType.connectionError ||
              e.type == DioExceptionType.connectionTimeout;
          if (fallback != null &&
              connectionFailed &&
              e.requestOptions.extra['tunnelRetry'] != true) {
            try {
              e.requestOptions.extra['tunnelRetry'] = true;
              if (await fallback()) {
                final resp = await dio.fetch<dynamic>(e.requestOptions);
                return handler.resolve(resp);
              }
            } catch (err) {
              AppLog.w('通道', '连接失败兜底未成功：${AppLog.brief(err)}');
              // 隧道刚建立时上游还没就绪，本地代理会回 901。
              // 移动网络首连要 2~3s，固定 900ms 不够：改为等隧道真正就绪后重试。
              var st = err is DioException ? err.response?.statusCode ?? 0 : 0;
              for (var i = 0; st == 901 && i < 3; i++) {
                final warm = onTunnelWarm;
                if (warm != null) {
                  try {
                    await warm();
                  } catch (_) {
                    // 预热失败不影响重试
                  }
                }
                await Future<void>.delayed(
                  Duration(milliseconds: 600 * (i + 1)),
                );
                try {
                  final resp = await dio.fetch<dynamic>(e.requestOptions);
                  AppLog.d('通道', '隧道就绪后重试成功（第 ${i + 1} 次）');
                  return handler.resolve(resp);
                } catch (e2) {
                  st = e2 is DioException ? e2.response?.statusCode ?? 0 : 0;
                  AppLog.w('通道', '隧道就绪后重试仍失败（第 ${i + 1} 次）：${AppLog.brief(e2)}');
                }
              }
            }
          }
          handler.next(e);
        },
      ),
    );
    _init();
  }

  Future<void> _init() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _wfw = prefs.getBool(_kPrefWfw) ?? false;
      _wfwPrefix = prefs.getString(_kPrefWfwPrefix) ?? defaultWfwPrefix;
      if (_wfw) {
        dio.options.baseUrl = wfwJwBase;
        AppLog.d('通道', '恢复官方 WebVPN 通道（前缀 $_wfwPrefix）');
      }
      final dir = await getApplicationSupportDirectory();
      _jar = PersistCookieJar(
        storage: SecureCookieStorage(
          'jw',
          FileStorage('${dir.path}${Platform.pathSeparator}cookies'),
        ),
      );
      dio.interceptors.add(CookieManager(_jar!));
      // 直连与隧道共用同一套连接池参数，避免每次冷启动回到默认 15s 空闲超时
      dio.httpClientAdapter = _adapter(_proxyPort);
    } finally {
      _ready.complete();
    }
  }

  /// 自适应 HttpClient：直连和隧道只差一个 findProxy。
  /// - 空闲连接保留 120s：翻页/切页间隙不断开，省掉重复 TCP + TLS 握手
  /// - 单域并发 6：方案抓取与当前页面并行时不互相排队
  IOHttpClientAdapter _adapter(int? proxyPort) => IOHttpClientAdapter(
    createHttpClient: () {
      final c = HttpClient()
        ..connectionTimeout = const Duration(seconds: 10)
        ..idleTimeout = const Duration(seconds: 120)
        ..maxConnectionsPerHost = 8;
      c.findProxy = (_) =>
          proxyPort == null ? 'DIRECT' : 'PROXY 127.0.0.1:$proxyPort';
      return c;
    },
  );

  Future<void> get ready => _ready.future;

  /// 响应为登录页 HTML 即会话过期（Dio 默认跟随 302，最终拿到登录页 200）
  void _detectSessionExpired(
    Response response,
    ResponseInterceptorHandler handler,
  ) async {
    if (response.requestOptions.extra[_kWarmUp] == true) {
      return handler.next(response);
    }
    // 手动跟随的中间跳转：可能是登录页/跳转页，不能在这里直接判会话过期
    if (response.requestOptions.extra[_kHop] == true) {
      return handler.next(response);
    }
    final path = response.requestOptions.path;
    final isLoginPage = path.contains('login') || path.contains('slogin');
    final data = response.data;
    if (!isLoginPage && data is String && data.contains('login_slogin')) {
      AppLog.w('网络', '会话过期，路径：$path');
      // 先让会话层尝试自愈（换通道 / 静默续期），失败才会提示用户
      onSessionExpired?.call();
      return handler.reject(
        DioException(
          requestOptions: response.requestOptions,
          error: SessionExpiredException(),
        ),
      );
    }
    handler.next(response);
  }

  /// 把包装了 SessionExpiredException 的 DioException 解包重抛
  Never _rethrowUnwrapped(DioException e) {
    final err = e.error;
    if (err is SessionExpiredException) throw err;
    throw e;
  }

  /// 预期内的网络噪声：隧道未就绪（901）、校园网直连断开等。
  /// 这些已有重试/通道兜底，按 W 记录，不再当作故障级错误上报。
  static bool _expectedNoise(DioException e) {
    final code = e.response?.statusCode;
    return code == 901 ||
        e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.receiveTimeout;
  }

  /// 数据 POST：正方 $.post 自动带 X-Requested-With + Referer
  Future<Response> postData(
    String path,
    Map<String, dynamic> data, {
    String? referer,
    ResponseType? responseType,
    /// 910 是否按「登录过期」处理。选课名单这类带浏览器判定的接口
    /// 也会返回 910，但它只代表该次查询被拒，不能踢掉全局会话。
    bool sessionExpiryOn910 = true,
  }) async {
    await ready;
    final sw = Stopwatch()..start();
    try {
      final refHeader = _absoluteReferer(referer);
      var resp = await dio.post(
        path,
        data: data,
        options: Options(
          contentType: Headers.formUrlEncodedContentType,
          responseType: responseType,
          // 官方通道必须手动逐跳跟随，否则中间 Set-Cookie 会丢
          followRedirects: !_wfw,
          validateStatus: _wfw ? (_) => true : null,
          headers: {
            'X-Requested-With': 'XMLHttpRequest',
            'Referer': ?refHeader,
          },
        ),
      );
      if (_wfw) {
        resp = await _followHealed(resp);
        final code = resp.statusCode ?? 0;
        // 逐跳跟随结束后仍是 3xx：网关把请求弹回了同一地址，
        // 本质是会话不可用，不能当成数据让业务层报「格式异常」。
        if (code >= 300 && code < 400) {
          AppLog.w('网络', 'POST $path → $code（官方通道跳转未闭合，按会话失效处理）');
          onSessionExpired?.call();
          throw SessionExpiredException();
        }
        // 910 是教务网关的「会话失效/需重新登录」，不是数据错误；
        // 之前被当成普通失败，导致选课/通识课程整块读不到。
        if (code == 910) {
          if (!sessionExpiryOn910) throw JwUnavailableException(910);
          AppLog.w('网络', 'POST $path → 910（会话失效，重新认证）');
          onSessionExpired?.call();
          throw SessionExpiredException();
        }
        // 官方通道放行了所有状态码，网关 5xx 会原样返回错误页。
        // 提前拦下来，避免错误页被业务层当成数据解析、报成「格式异常」。
        if (code >= 400) {
          AppLog.w('网络', 'POST $path → $code（官方通道）');
          throw JwUnavailableException(code);
        }
      }
      AppLog.d(
        '网络',
        'POST $path → ${resp.statusCode}（${sw.elapsedMilliseconds}ms）',
      );
      return resp;
    } on DioException catch (e) {
      final code = e.response?.statusCode;
      // 直连通道 910 = 会话失效，走重新认证而不是记一条失败
      if (code == 910) {
        if (!sessionExpiryOn910) throw JwUnavailableException(910);
        AppLog.w('网络', 'POST $path → 910（会话失效，重新认证）');
        onSessionExpired?.call();
        throw SessionExpiredException();
      }
      if (_expectedNoise(e)) {
        AppLog.w('网络', 'POST $path 未完成（${code ?? e.type.name}），交由通道兜底');
        _rethrowUnwrapped(e);
      }
      final body = e.response?.data;
      var snippet = body is String
          ? body.replaceAll(RegExp(r'\s+'), ' ').trim()
          : '';
      if (snippet.length > 180) snippet = snippet.substring(0, 180);
      AppLog.e(
        '网络',
        'POST $path 失败：${AppLog.brief(e)}'
            '${code != null ? ' [HTTP $code] $snippet' : ''}',
      );
      _rethrowUnwrapped(e);
    }
  }

  /// 相对 Referer 补成绝对地址：HTTP 规范要求绝对 URI，
  /// 网关 WAF 会因 `/kbcx/...` 这种相对 Referer 直接回 403。
  String? _absoluteReferer(String? referer) {
    if (referer == null || referer.isEmpty) return null;
    if (referer.startsWith('http://') || referer.startsWith('https://')) {
      return referer;
    }
    final path = referer.startsWith('/') ? referer : '/$referer';
    if (_wfw) return '$wfwBase$_wfwPrefix$path';
    return '$base$path';
  }

  Future<Response> getHtml(
    String path, {
    Map<String, dynamic>? query,
    bool followRedirects = true,
  }) async {
    await ready;
    final sw = Stopwatch()..start();
    try {
      var resp = await dio.get(
        path,
        queryParameters: query,
        options: Options(
          responseType: ResponseType.plain,
          // 官方通道统一手动逐跳跟随：自动跟随会丢中间 Set-Cookie、跳出 wfw
          followRedirects: followRedirects && !_wfw,
          validateStatus: (s) => s != null && s < 400 || s == 302,
        ),
      );
      if (_wfw) resp = await _followHealed(resp);
      AppLog.d(
        '网络',
        'GET $path → ${resp.statusCode}（${sw.elapsedMilliseconds}ms）',
      );
      return resp;
    } on DioException catch (e) {
      if (_expectedNoise(e)) {
        AppLog.w(
          '网络',
          'GET $path 未完成（${e.response?.statusCode ?? e.type.name}），交由通道兜底',
        );
        _rethrowUnwrapped(e);
      }
      AppLog.e('网络', 'GET $path 失败：${AppLog.brief(e)}');
      _rethrowUnwrapped(e);
    }
  }

  /// 登录态探针：请求一个需要登录的页面，302 → 未登录。
  ///
  /// 网关与网络都可能瞬时抽风（实测网关偶发 502、移动网络首包超时）。
  /// 这类失败**不能**当成「未登录」：一旦误判，界面就会弹「登录已过期」，
  /// 而同一时刻业务请求其实还能正常返回。所以 5xx / 超时会快速重试一次，
  /// 仍失败则标记 `lastProbeNetworkError` 并抛出，由会话层按「未知」处理。
  Future<bool> probeLoggedIn() async {
    await ready;
    lastProbeNetworkError = false;
    for (var attempt = 1; ; attempt++) {
      try {
        return await _probeOnce();
      } on DioException catch (e) {
        final code = e.response?.statusCode ?? 0;
        // 探针用 followRedirects=false 判定 302：官方通道下往往只是网关换票，
        // 不代表真的掉登录，直接按「未登录」返回，交给自愈重走跳转链。
        if (code == 302) {
          AppLog.d(
            '网络',
            '登录态探针：302 → ${e.response?.headers.value('location') ?? '-'}',
          );
          return false;
        }
        final transient =
            code >= 500 ||
            // 本地隧道代理回 901 表示「上游未就绪」，属于通道故障而不是
            // 会话失效；官方通道的 901 来自网关，仍按未登录处理。
            (code == 901 && !wfwMode) ||
            e.type == DioExceptionType.connectionTimeout ||
            e.type == DioExceptionType.connectionError ||
            e.type == DioExceptionType.receiveTimeout ||
            e.type == DioExceptionType.sendTimeout;
        if (!transient) {
          // 302 已在上面单独处理；其余 4xx / 未知异常同样判「未登录」，
          // 但要留痕，否则线上只看到「未建立会话」，查不出是哪个状态码。
          AppLog.d(
            '网络',
            '登录态探针：${code > 0 ? 'HTTP $code' : e.type.name} → 判定未登录',
          );
          return false;
        }
        if (attempt < 2) {
          AppLog.d(
            '网络',
            '登录态探针暂时失败（${code > 0 ? 'HTTP $code' : e.type.name}），500ms 后重试',
          );
          await Future<void>.delayed(const Duration(milliseconds: 500));
          continue;
        }
        lastProbeNetworkError = true;
        AppLog.w(
          '网络',
          '登录态探针失败（${code > 0 ? 'HTTP $code' : e.type.name}），按网络异常处理',
        );
        rethrow;
      }
    }
  }

  Future<bool> _probeOnce() async {
    final resp = await dio.get(
      JwPaths.timetablePage,
      queryParameters: {'gnmkdm': JwGnmkdm.timetable, 'layout': 'default'},
      options: Options(
        responseType: ResponseType.plain,
        followRedirects: false,
        validateStatus: (s) => s != null && s < 400,
        // 探测本身就是「确认是否失效」，不再回调会话层触发自愈，否则会递归
        extra: {_kHop: true},
      ),
    );
    // 302 → 登录页；200 且内容是登录页（历史 cookie 残留场景）
    if (resp.statusCode == 302) {
      AppLog.d(
        '网络',
        '登录态探针：302 未登录 → ${resp.headers.value('location') ?? '-'}',
      );
      return false;
    }
    final data = resp.data;
    if (data is String && data.contains('login_slogin')) {
      AppLog.d('网络', '登录态探针：返回登录页');
      return false;
    }
    // wfw 会把统一认证登录页直接渲染在教务路径上（200 + 密码表单）
    if (data is String &&
        (data.contains('pwdEncryptSalt') || data.contains('id="pwdFromId"'))) {
      AppLog.d('网络', '登录态探针：返回统一认证页');
      return false;
    }
    AppLog.d('网络', '登录态探针：已登录');
    return true;
  }

  /// 尝试复用「另一条通道」的既有会话。
  ///
  /// 校园网直连的会话 Cookie 落在 jw.gdou.edu.cn，教务 WEBVPN 的落在
  /// wfw.gdou.edu.cn，两者互不通用：用户从校内走到校外（或反过来）时，
  /// 当前通道的会话会失效，但另一条通道此前登录留下的会话往往仍然有效。
  /// 这里用独立请求探测，只有确认有效才切过去并持久化，失败完全不影响当前连接。
  Future<bool> switchToOtherChannelIfAlive() async {
    await ready;
    lastChannelProbeError = null;
    final jar = _jar;
    if (jar == null) {
      lastChannelProbeError = 'Cookie 容器未就绪';
      return false;
    }
    final nextWfw = !_wfw;
    // 从未登录过目标通道（jar 里没有该域 Cookie）就不必白探一轮
    try {
      final target = Uri.parse(nextWfw ? wfwBase : base);
      final existing = await jar.loadForRequest(target);
      if (existing.isEmpty) {
        lastChannelProbeError = '目标通道没有会话';
        return false;
      }
    } catch (_) {
      // 读取失败按可探测处理
    }
    final prevProxy = _proxyPort;
    // 独立 Dio：探测失败不会污染主连接的 baseUrl / 连接池
    final probe =
        Dio(
            BaseOptions(
              baseUrl: nextWfw ? wfwBase : base,
              connectTimeout: const Duration(seconds: 6),
              receiveTimeout: const Duration(seconds: 8),
              responseType: ResponseType.plain,
              followRedirects: false,
              validateStatus: (s) => s != null && s < 400,
              headers: {'User-Agent': desktopUserAgent},
            ),
          )
          ..httpClientAdapter = _adapter(nextWfw ? null : prevProxy)
          ..interceptors.add(CookieManager(jar));
    var ok = false;
    try {
      final resp = await probe.get<dynamic>(
        nextWfw
            ? '$_wfwPrefix${JwPaths.timetablePage}'
            : JwPaths.timetablePage,
        queryParameters: {'gnmkdm': JwGnmkdm.timetable, 'layout': 'default'},
      );
      final text = resp.data is String ? resp.data as String : '';
      ok =
          resp.statusCode == 200 &&
          !text.contains('login_slogin') &&
          !text.contains('pwdEncryptSalt') &&
          !text.contains('id="pwdFromId"');
      if (!ok) lastChannelProbeError = '会话已失效（HTTP ${resp.statusCode}）';
    } catch (e) {
      ok = false;
      lastChannelProbeError = '探测异常：$e';
    } finally {
      probe.close(force: true);
    }
    if (!ok) return false;
    _wfw = nextWfw;
    dio.options.baseUrl = nextWfw ? wfwJwBase : base;
    dio.httpClientAdapter = _adapter(nextWfw ? null : prevProxy);
    try {
      final prefs = await SharedPreferences.getInstance();
      if (nextWfw) {
        await prefs.setBool(_kPrefWfw, true);
      } else {
        await prefs.remove(_kPrefWfw);
      }
    } catch (_) {}
    AppLog.d('通道', '复用${nextWfw ? '教务 WEBVPN' : '校园网直连'}通道的既有会话');
    return true;
  }

  /// 更新官方通道的代理前缀（从门户页里抓到的真实形态），并持久化。
  /// 形如 `/http/<hash>` 或 `/https://jw.gdou.edu.cn`。
  Future<void> setWfwPrefix(String prefix) async {
    var p = prefix.trim();
    while (p.endsWith('/')) {
      p = p.substring(0, p.length - 1);
    }
    if (p.isEmpty || p == _wfwPrefix) return;
    _wfwPrefix = p;
    AppLog.d('通道', '官方通道前缀更新为 $p');
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kPrefWfwPrefix, p);
    } catch (_) {}
  }

  /// 官方通道预热：完整跟随一次重定向链，让网关把「教务子会话」建起来。
  ///
  /// 只拿门户 Cookie 时，请求教务一律 302；先按网关的跳转走一遍，
  /// 往往会先落到带 ticket 的 sso 再回跳，之后教务才认可会话。
  Future<void> warmWfwSession() async {
    try {
      final r = await dio.get<dynamic>(
        '$_wfwPrefix/',
        options: Options(
          responseType: ResponseType.plain,
          followRedirects: true,
          validateStatus: (_) => true,
          headers: {'Referer': '${SchoolConfig.wfwBase}/'},
        ),
      );
      AppLog.d('通道', '官方通道预热 ${r.statusCode} ${_briefPath(r)}');
    } catch (e) {
      AppLog.w('通道', '官方通道预热失败：${AppLog.brief(e)}');
    }
  }

  /// 官方通道「重新入站」：用网关门户页走一遍完整跳转链，
  /// 在不重新输入密码 / 短信验证码的前提下换回一个可用的教务子会话。
  ///
  /// 场景：门户会话（WFWSESSID 等）还在，但教务侧 JSESSIONID 已过期，
  /// 现象是「用一会儿就提示登录过期，杀掉后台重进又好了」——
  /// 冷启动时重新走门户跳转链即可自愈，运行期却没人做这一步。
  /// 返回结束时是否已确认登录。
  Future<bool> reenterWfw() async {
    await ready;
    if (!_wfw) return false;
    try {
      final r = await dio.get<dynamic>(
        '$_wfwPrefix/',
        options: Options(
          responseType: ResponseType.plain,
          followRedirects: false,
          validateStatus: (_) => true,
          headers: {'Referer': '$wfwBase/'},
          // 重新入站过程中的中间页可能是登录页，这里不判定会话过期，
          // 交给后面的探测给结论，避免触发递归自愈。
          extra: {_kWarmUp: true, _kHop: true},
        ),
      );
      AppLog.d('通道', '官方通道重新入站 ${r.statusCode} ${_briefPath(r)}');
      await _followHealed(r);
    } catch (e) {
      AppLog.w('通道', '官方通道重新入站失败：${AppLog.brief(e)}');
      return false;
    }
    return probeLoggedIn();
  }

  /// 诊断日志用：请求最终落点（去掉查询串，避免 ticket 进日志）
  static String _briefPath(Response r) {
    final p = r.requestOptions.path;
    final q = p.indexOf('?');
    return q < 0 ? p : p.substring(0, q);
  }

  /// 官方通道下手动逐跳跟随跳转。
  ///
  /// 必须手动跟随的两个原因：
  /// 1. Dart 的 HttpClient 自动跟随时，中间每一跳的 `Set-Cookie` 都会丢，
  ///    而教务的 `JSESSIONID` 正是在 `sso/jziotlogin?ticket=...` 这一跳下发的；
  /// 2. 网关会把相对 Location 按后端主机解析后吐成裸域地址，自动跟随会直接跳出 wfw。
  /// 这里逐跳重写 Location 再重新请求，让 CookieManager 能保存每一跳的 Cookie。
  Future<Response<dynamic>> _followHealed(Response<dynamic> first) async {
    var resp = first;
    var current = resp.requestOptions.uri.toString();
    for (var hop = 0; hop < 6; hop++) {
      final status = resp.statusCode ?? 0;
      final loc = resp.headers.value('location');
      if (status < 300 || status >= 400 || loc == null || loc.isEmpty) break;
      final next = _healLocation(loc, current);
      if (next == current) {
        AppLog.w('网络', '跳转回到同一地址，停止跟随：${_briefUrlText(next)}');
        break;
      }
      AppLog.d('网络', '跟随跳转：${_briefUrlText(next)}');
      resp = await dio.getUri<dynamic>(
        Uri.parse(next),
        options: Options(
          responseType: resp.requestOptions.responseType,
          followRedirects: false,
          validateStatus: (_) => true,
          headers: {'Referer': current},
          extra: {_kHop: true},
        ),
      );
      current = resp.requestOptions.uri.toString();
    }
    // 中间跳转不能判会话，但最终响应就是业务结果：这里补一次判定，
    // 否则官方通道下会话失效时只会得到一个认不出来的登录页。
    final data = resp.data;
    if (data is String && data.contains('login_slogin')) {
      final path = resp.requestOptions.path;
      if (!path.contains('login') &&
          first.requestOptions.extra[_kWarmUp] != true) {
        AppLog.w('网络', '官方通道返回登录页，会话已失效');
        onSessionExpired?.call();
      }
    }
    return resp;
  }

  /// 按 RN 的六条规则重写 Location，把跳转留在网关内
  String _healLocation(String loc, String reqUrl) {
    final abs = Uri.tryParse(loc);
    if (abs != null && abs.hasScheme) {
      return healWfwWrongSsoUrl(loc, offCampusWfw: true) ??
          keepAuthInsideWfw(loc, offCampusWfw: true) ??
          normalizeWfwAuthUrl(loc) ??
          loc;
    }
    if (loc.startsWith('/')) {
      if (reqUrl.contains('/${SchoolConfig.jwBase}')) {
        return '$wfwBase/${SchoolConfig.jwBase}$loc';
      }
      if (reqUrl.contains('/${SchoolConfig.authBase}')) {
        return '$wfwBase$loc';
      }
      // 直通形态（`wfw/xtgl/...`）下的相对跳转仍留在直通路径
      if (reqUrl.startsWith(wfwBase)) return '$wfwBase$loc';
    }
    return loc;
  }

  /// 日志用：URL 去查询串（可能含 ticket）
  static String _briefUrlText(String url) {
    final q = url.indexOf('?');
    return q < 0 ? url : url.substring(0, q);
  }

  Future<void> clearCookies() async {
    await ready;
    await _jar?.deleteAll();
    if (_wfw) {
      // 回落到校内直连，避免下次启动仍走 wfw
      _wfw = false;
      dio.options.baseUrl = base;
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_kPrefWfw);
    }
  }

  /// 只清某一条通道的会话 Cookie（另一条通道保留）。
  ///
  /// 直连与官方 WebVPN 的会话分别落在 jw / wfw 域，重新登录时只应清掉
  /// 当前通道的旧会话：另一条通道的会话在换网络环境后还能直接复用。
  Future<void> clearChannelCookies({required bool wfw}) async {
    await ready;
    try {
      await _jar?.delete(Uri.parse(wfw ? '$wfwBase/' : '$base/'));
      AppLog.d('通道', '已清理${wfw ? '教务 WEBVPN' : '校园网直连'}通道的旧会话');
    } catch (e) {
      AppLog.w('通道', '清理通道会话失败：${AppLog.brief(e)}');
    }
  }

  /// 注入外部登录（统一身份认证 WebView）拿到的 Cookie。
  Future<void> saveCookies(Map<String, String> cookies) async {
    await saveCookiesFor(Uri.parse(base), cookies);
  }

  /// 切到学校官方 WebVPN（wfw）通道。
  ///
  /// 校外镜像的正方教务会拒绝直连票据，经 wfw 反代后所有请求都带
  /// `https://wfw.gdou.edu.cn/https://jw.gdou.edu.cn/...` 前缀，Cookie
  /// 也落在 wfw 域上，所以这里同时切换 baseUrl 与 Cookie 域。
  Future<void> enableWfw(Map<String, String> cookies) async {
    await ready;
    _wfw = true;
    _proxyPort = null;
    dio.httpClientAdapter = _adapter(null);
    dio.options.baseUrl = wfwJwBase;
    await saveCookiesFor(Uri.parse(wfwBase), cookies);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kPrefWfw, true);
    AppLog.d('通道', '已切换到官方 WebVPN 通道（${cookies.length} 个 Cookie）');
  }

  /// 从官方 WebVPN 切回教务直连（保留 Cookie，只切 baseUrl 与持久化标记）。
  Future<void> disableWfw() async {
    await ready;
    if (!_wfw) return;
    _wfw = false;
    dio.options.baseUrl = base;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kPrefWfw);
    AppLog.d('通道', '已切回教务直连');
  }

  /// 撤销本地隧道代理，教务请求恢复直连（连接池一并重建）。
  void clearProxy() {
    if (_proxyPort == null) return;
    _proxyPort = null;
    dio.httpClientAdapter = _adapter(null);
    AppLog.d('通道', '教务请求改回直连');
  }

  /// 把 Cookie 落到指定域名（wfw 与 jw 域各自独立）
  Future<void> saveCookiesFor(Uri uri, Map<String, String> cookies) async {
    await ready;
    // 学校下发的是会话 Cookie（无 expires）；显式给 30 天有效期，
    // 保证进程被杀/重启后 JSESSIONID 仍能从本地恢复。
    final expires = DateTime.now().add(const Duration(days: 30));
    final list = cookies.entries
        .where((e) => e.key.trim().isNotEmpty)
        .map(
          (e) => Cookie(e.key, e.value)
            ..domain = uri.host
            ..path = '/'
            ..expires = expires,
        )
        .toList();
    await _jar?.saveFromResponse(uri, list);
  }

  int? _proxyPort;
  DateTime? _warmAt;

  /// 校外通道启用后，教务请求改走本地 CONNECT 代理（127.0.0.1:port）。
  ///
  /// 端口未变时直接返回：重建 adapter 会丢掉整个连接池，而公网隧道下每条
  /// 连接都要重新做 TCP + TLS + WebSocket 握手（RTT 1s 时非常明显）。
  void setProxyPort(int port, {bool force = false}) {
    if (_wfw) return; // 官方通道直连，不能再套本地隧道
    if (_proxyPort == port && !force) return;
    _proxyPort = port;
    // force=true（隧道刚重建）时即使端口号碰巧相同也要换新 adapter：
    // 旧池里的 socket 指向已关闭的监听端口，复用会直接 Connection refused。
    dio.httpClientAdapter = _adapter(port);
    AppLog.d('通道', '教务请求改走本地隧道 :$port');
  }

  /// 预热：经本地代理对教务首页发一次轻量请求，让 TCP + TLS + 隧道
  /// WebSocket 提前建好并留在连接池里（90s 空闲期），用户翻页时不用再等握手。
  /// 失败静默；30s 内不重复预热，避免兜底重试时反复触发。
  Future<void> warmUp() async {
    final at = _warmAt;
    if (at != null &&
        DateTime.now().difference(at) < const Duration(seconds: 30)) {
      return;
    }
    _warmAt = DateTime.now();
    final sw = Stopwatch()..start();
    try {
      await dio
          .get<dynamic>(
            '/',
            options: Options(
              responseType: ResponseType.plain,
              followRedirects: true,
              // 预热不关心内容，任何状态码都算成功连接
              validateStatus: (_) => true,
              extra: {_kWarmUp: true},
            ),
          )
          .timeout(const Duration(seconds: 20));
      AppLog.d('通道', '通道预热完成 ${sw.elapsedMilliseconds}ms');
    } catch (e) {
      AppLog.d('通道', '通道预热失败（忽略）${sw.elapsedMilliseconds}ms：${AppLog.brief(e)}');
    }
  }

  /// 预热请求的标记：跳过会话过期判定，避免把登录页响应误判为掉登录。
  static const String _kWarmUp = 'warmUp';

  /// 手动跟随的中间跳转标记：跳过会话过期判定，交给最终响应判断。
  static const String _kHop = 'wfwHop';
}

final jwClientProvider = Provider<JwClient>((ref) {
  final client = JwClient();
  ref.onDispose(client.dio.close);
  return client;
});
