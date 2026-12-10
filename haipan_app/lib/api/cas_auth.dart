import 'dart:async';
import 'dart:convert';
import 'dart:io' show HttpClient, Platform, SocketException;
import 'dart:math';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:dio_cookie_manager/dio_cookie_manager.dart';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../util/app_log.dart';
import '../util/school_config.dart';
import '../util/secure_cookie_storage.dart';
import '../util/wfw_url_heal.dart';
import 'auth_api.dart' show AuthException;

/// 密码正确，但学校安全策略要求先完成多因子验证（短信 / 企业微信）。
class MfaRequiredException extends AuthException {
  MfaRequiredException({required this.userId, required this.defaultType})
    : super('需要多因子验证');

  final String userId;

  /// '4' = 企业微信验证码，'3' = 短信验证码
  final String defaultType;
}

/// 学校统一身份认证（金智 authserver）原生登录。
///
/// 与原 WebView 流程等价，只是把「渲染页面 → 输入 → 提交」改成直接走接口：
/// 1. GET 登录页，保留 CAS 会话（service 参数存在会话里，POST 不能再丢）
/// 2. checkNeedCaptcha 判断是否需要验证码，需要则拉取验证码图片
/// 3. encrypt.js 同款 AES-CBC 加密密码（随机 64 位前缀 + 随机 IV）
/// 4. POST 登录，跟随 302 回到教务，取出 jw 域 Cookie 交给会话层
class CasAuthApi {
  static const _base = SchoolConfig.authBase;
  static const _directService = SchoolConfig.jwSsoService;
  static const _jw = SchoolConfig.jwBase;

  /// 官方 WebVPN 模式：认证根换成 wfw 域，但路径仍是 `/authserver/...`，
  /// 这样 `Path=/authserver` 的 `JSESSIONID`/`route` 才会被携带。
  static const _wfwBase = SchoolConfig.wfwBase;
  static const _wfwHost = SchoolConfig.wfwHost;
  String _authBase = _base;
  bool _wfwMode = false;

  static const _crypto = MethodChannel('cn.gdou.xiuhong/crypto');

  CookieJar? _jar;
  final Completer<void> _readyCompleter = Completer<void>();
  int? _proxyPort;

  CasAuthApi() {
    unawaited(_initJar());
  }

  /// 认证 Cookie 落盘：学校「信任此设备」靠的就是这套会话 Cookie，
  /// 落盘后重启 App 仍能被识别为同一设备，不必反复验证码 / 多因子。
  Future<void> _initJar() async {
    try {
      final dir = await getApplicationSupportDirectory();
      final path = '${dir.path}${Platform.pathSeparator}cas_cookies';
      _jar = PersistCookieJar(
        storage: SecureCookieStorage('cas', FileStorage(path)),
      );
    } catch (e) {
      _jar = CookieJar();
      AppLog.w('登录', '认证 Cookie 持久化失败，退回内存存储：${AppLog.brief(e)}');
    } finally {
      _resetDio();
      _readyCompleter.complete();
    }
  }

  Future<void> get ready => _readyCompleter.future;

  /// 通知学校统一身份认证注销会话，再清本地 Cookie。
  /// 只清本地会让服务端保留在线记录，重新登录时出现重复登录。
  Future<void> logout() async {
    await ready;
    try {
      final resp = await _dio.get(
        '/authserver/logout',
        queryParameters: {'service': _base},
        options: Options(
          responseType: ResponseType.plain,
          validateStatus: _acceptUnder500,
        ),
      );
      AppLog.d('登录', '已注销统一身份认证会话：HTTP ${resp.statusCode}');
    } catch (e) {
      AppLog.w('登录', '注销统一身份认证会话失败（继续本地清理）：${AppLog.brief(e)}');
    }
    await clearCookies();
  }

  /// 切换学号 / 退出登录时清空认证会话，避免复用上一个账号的 Cookie
  Future<void> clearCookies() async {
    await ready;
    // 作废旧登录页的在飞预检，并中断其请求：
    // 否则旧请求可能在清理后回写 Cookie / 登录页参数，导致重新登录时
    // 用上一会话的 execution、salt 提交，被认证中心判成「账号或密码错误」。
    _generation++;
    _prepareFuture = null;
    _resetDio();
    await _jar?.deleteAll();
    _prefetched = null;
    _prepared = false;
    _salt = '';
    _hidden.clear();
    _mfaPending = false;
    _mfaUser = '';
    _mfaType = '4';
    _mfaService = _directService;
    _mfaViewUrl = '';
    AppLog.d('登录', '已清空统一身份认证会话');
  }

  /// 认证会话代次：清理后递增，旧的异步结果不再回写状态。
  int _generation = 0;
  bool _dioInitialized = false;

  late Dio _dio = _build();

  Dio _build() {
    final d = Dio(
      BaseOptions(
        baseUrl: _authBase,
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 20),
        followRedirects: true,
        headers: {
          'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36 Edg/126.0.0.0',
          'Accept-Language': 'zh-CN,zh;q=0.9',
        },
      ),
    );
    d.httpClientAdapter = _adapterFor(_proxyPort);
    final jar = _jar;
    if (jar != null) d.interceptors.add(CookieManager(jar));
    if (kDebugMode) {
      // 仅调试版：记录统一身份认证请求的方法/路径/关键请求头与状态码，
      // 便于和网页抓包逐项比对。不记录 Cookie、密码与验证码正文。
      d.interceptors.add(
        InterceptorsWrapper(
          onRequest: (o, h) {
            if (o.uri.path.startsWith('/authserver')) {
              final ua = '${o.headers['User-Agent'] ?? ''}';
              AppLog.d(
                '登录',
                '→ ${o.method} ${o.uri.path}'
                '；Origin=${o.headers['Origin'] ?? '-'}'
                '；Referer=${o.headers['Referer'] ?? '-'}'
                '；UA=${ua.split(' ').last}',
              );
            }
            h.next(o);
          },
          onResponse: (r, h) {
            if (r.requestOptions.uri.path.startsWith('/authserver')) {
              AppLog.d(
                '登录',
                '← ${r.statusCode} ${r.requestOptions.uri.path}',
              );
            }
            h.next(r);
          },
          onError: (e, h) {
            if (e.requestOptions.uri.path.startsWith('/authserver')) {
              AppLog.w(
                '登录',
                '✕ ${e.requestOptions.uri.path}'
                ' ${e.type.name} HTTP ${e.response?.statusCode ?? '-'}',
              );
            }
            h.next(e);
          },
        ),
      );
    }
    _dioInitialized = true;
    return d;
  }

  /// 重建 Dio：强制断开旧的 keep-alive 连接并取消在飞请求。
  void _resetDio() {
    if (_dioInitialized) {
      try {
        _dio.close(force: true);
      } catch (_) {
        // 关闭失败不阻塞清理
      }
      _dioInitialized = false;
    }
    _dio = _build();
  }

  /// 校外环境由登录页在通道就绪后调用，后续请求经本地隧道访问认证中心。
  /// 传 null 表示改回直连（官方 WebVPN 模式走公网，不套隧道）。
  void setProxyPort(int? port, {bool force = false}) {
    if (_proxyPort == port && !force) return;
    _proxyPort = port;
    // 强制重建 adapter：隧道重启后旧连接池里的 socket 指向已关闭的本地端口，
    // 复用它们会直接 Connection refused（日志里 port=33408 那类失败）。
    _dio.httpClientAdapter = _adapterFor(port);
    AppLog.d('登录', port == null ? '认证请求改回直连' : '认证请求改走本地隧道 :$port');
  }

  /// 切换官方 WebVPN 认证模式：认证根由裸 authserver 改为 wfw 域。
  ///
  /// 路径保持 `/authserver/...` 不变，`Path=/authserver` 的会话 Cookie 才会带上；
  /// service 仍指向裸 `jw.gdou.edu.cn/sso/jziotlogin`（票据受众不可改）。
  void setWfwMode(bool on) {
    if (_wfwMode == on) return;
    _wfwMode = on;
    _authBase = on ? _wfwBase : _base;
    // 认证根变了，上一模式抓到的登录页参数（execution/lt/盐）不能复用
    _generation++;
    _prepareFuture = null;
    _prepared = false;
    _prefetched = null;
    _salt = '';
    _hidden.clear();
    AppLog.d('登录', on ? '认证根切换为官方通道 wfw.gdou.edu.cn' : '认证根恢复裸 authserver');
    _resetDio();
  }

  /// 当前认证根是否在官方通道（wfw）上，供会话层对齐通道使用。
  bool get wfwMode => _wfwMode;

  /// 当前模式下的"登录成功落点"。
  ///
  /// - 直连：落到 `jw.gdou.edu.cn` 即成功；
  /// - 官方通道：必须是**代理后的教务地址**，三种形态都算：
  ///   `/https://jw.gdou.edu.cn/...`、`/xtgl/...`、`/kbcx/...`；
  ///   落在 `/authserver` 一律不算（未登录时 GET login 会停在这里）。
  bool _isSessionLanding(Uri uri) {
    if (uri.host == _jwHost) return true;
    if (!_wfwMode || uri.host != _wfwHost) return false;
    final path = uri.path;
    if (path.startsWith('/authserver')) return false;
    if (path.startsWith('/${SchoolConfig.jwBase}')) return true;
    return path.startsWith('/xtgl/') || path.startsWith('/kbcx/');
  }

  /// 当前模式下取教务侧会话 Cookie：直连取 jw 域，官方通道取 wfw 域。
  ///
  /// 网关按路径作用域下发 Cookie，需要读全三份，否则会漏掉教务子会话：
  /// `/`（WFWSESSID）、`/authserver`（JSESSIONID/route）、
  /// `/https://jw.gdou.edu.cn`（代理教务后的会话）。
  Future<Map<String, String>> _sessionCookies() async {
    await ready;
    if (!_wfwMode) return _jwCookies();
    final root = await _cookiesAt(Uri.parse('$_wfwBase/'));
    final auth = await _cookiesAt(Uri.parse('$_wfwBase/authserver/'));
    // 直通形态：网关登录后会把教务会话种在 /xtgl 等真实路径上
    final xtgl = await _cookiesAt(
      Uri.parse('$_wfwBase/xtgl/index_initMenu.html'),
    );
    final kbcx = await _cookiesAt(
      Uri.parse('$_wfwBase/kbcx/xskbcx_cxXsgrkb.html'),
    );
    final jwProxy = await _cookiesAt(
      Uri.parse('$_wfwBase/${SchoolConfig.jwBase}/'),
    );
    return {...root, ...auth, ...xtgl, ...kbcx, ...jwProxy};
  }

  /// 认证请求固定直连 authserver（校外时经本地隧道），连接池参数与教务侧一致。
  IOHttpClientAdapter _adapterFor(int? port) => IOHttpClientAdapter(
    createHttpClient: () {
      final c = HttpClient()
        ..connectionTimeout = const Duration(seconds: 15)
        // 空闲保留 120s：登录链路多次跳转尽量复用同一条连接
        ..idleTimeout = const Duration(seconds: 120)
        ..maxConnectionsPerHost = 6;
      c.findProxy = (_) => port == null ? 'DIRECT' : 'PROXY 127.0.0.1:$port';
      return c;
    },
  );

  void dispose() => _dio.close(force: true);

  /// 登录页隐藏字段（execution / lt / dllt …）与密码盐
  final Map<String, String> _hidden = {};
  String _salt = '';
  bool _prepared = false;

  /// 当前这份登录页参数（execution/lt/盐）是否已经提交过一次。
  /// 认证中心的登录页参数是一次性的：复用上一次用过的参数提交，会被
  /// 直接 302 回登录页，表现为「密码正确却提示密码错误」——
  /// 续期失败后马上手动登录最容易踩到，必须重新拉一张登录页。
  bool _submittedSincePrepare = false;

  /// 多因子验证态：密码已通过，等验证码
  String _mfaUser = '';
  String _mfaType = '4';
  String _mfaService = _directService;

  /// 多因子页地址（提交验证码时作为 Referer，部分网关会校验）
  String _mfaViewUrl = '';

  /// prepare 阶段就遇到多因子页（上次验证未完成）
  bool _mfaPending = false;
  final Random _rand = Random.secure();
  String? _bfp;

  /// 认证会话仍然有效时，prepare 会直接拿到教务 Cookie，登录时直接复用
  Map<String, String>? _prefetched;

  static final _jwHost = Uri.parse(_jw).host;

  static bool _acceptUnder500(int? s) => s != null && s < 500;

  /// 多因子页面的公共判定（reAuthLoginView.do / 页面内 reAuthParams）
  static bool _isMfaPage(String url, String html) =>
      url.contains('reAuthLoginView.do') ||
      html.contains('reAuthParams') ||
      html.contains('多因子认证');

  /// 从多因子页解析验证参数并登记设备指纹
  Future<void> _captureMfa(String html, Uri uri, String fallbackUser) async {
    _mfaUser =
        RegExp(r'"reAuthUserId"\s*:\s*"([^"]+)"').firstMatch(html)?.group(1) ??
        fallbackUser;
    _mfaType =
        RegExp(r'"reAuthType"\s*:\s*"([34])"').firstMatch(html)?.group(1) ??
        '4';
    final service =
        RegExp(r'"serviceUrl"\s*:\s*"([^"]+)"').firstMatch(html)?.group(1) ??
        '';
    _mfaService = service.isEmpty ? _directService : _normalizeService(service);
    if (_mfaService.isEmpty) _mfaService = _directService;
    _mfaViewUrl = uri.toString();
    _mfaPending = true;
    await _sendBfp();
  }

  /// 登录页已解析且拿到密码盐才算可用（异常页面拿不到盐，需要重新拉取）
  bool get prepared => _prepared && _salt.isNotEmpty;

  /// 拉取认证登录页：建立 CAS 会话（service 绑定在会话上）并解析表单。
  ///
  /// 并发合并：登录页预检（_preload）和提交（_submit）可能同时触发 prepare，
  /// 隧道带宽有限，重复拉取会把首屏拖到 20 秒以上，这里只保留一个在飞请求。
  Future<void> prepare() {
    final running = _prepareFuture;
    if (running != null) return running;
    final f = _doPrepare();
    _prepareFuture = f;
    return f.whenComplete(() {
      if (identical(_prepareFuture, f)) _prepareFuture = null;
    });
  }

  Future<void>? _prepareFuture;

  Future<void> _doPrepare() async {
    await ready;
    final gen = _generation;
    final resp = await _dio.get(
      '/authserver/login',
      queryParameters: {'service': _directService},
      options: Options(
        responseType: ResponseType.plain,
        // 官方通道必须手动逐跳跟随：Dart 自动跟随时中间响应的 Set-Cookie 会丢，
        // 而教务的 JSESSIONID 正是在 sso/jziotlogin?ticket=... 这一跳下发的。
        followRedirects: !_wfwMode,
        validateStatus: (s) => s != null && s < 500,
      ),
    );
    if (gen != _generation) {
      AppLog.d('登录', '登录页预检结果已过期（会话已清理），丢弃');
      return;
    }
    var finalUri = resp.realUri;
    var html = resp.data is String ? resp.data as String : '';
    var status = resp.statusCode ?? 0;
    if (_wfwMode) {
      final (uri, text, code) = await _followRedirects(resp);
      if (gen != _generation) {
        AppLog.d('登录', '登录页预检结果已过期（会话已清理），丢弃');
        return;
      }
      AppLog.d(
        '登录',
        '官方通道预检逐跳落点：HTTP $code len=${text.length} @${_briefUri(uri.toString())}',
      );
      finalUri = uri;
      html = text;
      status = code;
    }
    // 认证中心会话未过期时，GET login 会直接带票据跳回教务。
    // 精确判定：必须是 200 的教务页面，且不含密码框/密码盐；
    // 官方通道下网关可能把请求 302 回同一地址（跳转环），这种情况不算已登录，
    // 否则会拿一份早已失效的网关 Cookie 去当有效会话。
    final landing =
        _isSessionLanding(finalUri) &&
        status == 200 &&
        html.isNotEmpty &&
        !html.contains('pwdEncryptSalt') &&
        !html.contains('id="pwdFromId"');
    if (landing) {
      _prefetched = await _sessionCookies();
      _salt = '';
      _hidden.clear();
      _prepared = false;
      AppLog.d(
        '登录',
        '认证会话仍然有效，直接复用教务 Cookie @${_briefUri(finalUri.toString())}',
      );
      return;
    }
    // 上一次多因子未完成时，GET login 会停在多因子页：直接把验证态接回来
    if (_isMfaPage(finalUri.toString(), html)) {
      _prefetched = null;
      await _captureMfa(html, finalUri, '');
      _prepared = false;
      _hidden.clear();
      _salt = '';
      AppLog.w('登录', '认证会话仍处于多因子验证态（type=$_mfaType）');
      return;
    }
    AppLog.d(
      '登录',
      '认证登录页解析前落点：${_briefUri(finalUri.toString())} len=${html.length}',
    );
    _parseLoginPage(html);
    _prepared = true;
    _submittedSincePrepare = false;
    AppLog.d(
      '登录',
      '认证登录页已解析：salt=${_salt.isEmpty ? '无' : '有(${_salt.trim().length}位)'}, '
          'execution=${_hidden['execution'] ?? '-'}, lt=${_hidden['lt'] ?? '-'}',
    );
  }

  void _parseLoginPage(String html) {
    _prefetched = null;
    _mfaPending = false;
    _hidden.clear();
    _salt = '';
    // 用户名密码表单之后的隐藏域：execution、lt、_eventId、cllt、dllt…
    final start = html.indexOf('id="pwdFromId"');
    final scope = start >= 0 ? html.substring(start) : html;
    final end = scope.indexOf('</form>');
    final form = end > 0 ? scope.substring(0, end) : scope;

    for (final m in RegExp(r'<input[^>]*>').allMatches(form)) {
      final tag = m.group(0)!;
      if (!tag.contains('type="hidden"')) continue;
      final name = _attr(tag, 'name');
      final value = _attr(tag, 'value') ?? '';
      if (name == null || name.isEmpty) continue;
      _hidden[name] = value;
    }
    _salt =
        RegExp(r'id="pwdEncryptSalt"[^>]*value="([^"]*)"')
            .firstMatch(form)
            ?.group(1) ??
        '';
  }

  static String? _attr(String tag, String key) {
    return RegExp('$key="([^"]*)"').firstMatch(tag)?.group(1);
  }

  /// 是否需要验证码（全新设备 / 密码错误多次后会出现）。
  Future<bool> checkNeedCaptcha(String username) async {
    await ready;
    // 登录页还在拉取时先等它，避免同时占用隧道再开一条连接
    final running = _prepareFuture;
    if (running != null) {
      try {
        await running;
      } catch (_) {}
    }
    final resp = await _dio.get(
      '/authserver/checkNeedCaptcha.htl',
      queryParameters: {
        'username': username,
        '_': DateTime.now().millisecondsSinceEpoch,
      },
      options: Options(
        responseType: ResponseType.json,
        validateStatus: (s) => s != null && s < 500,
      ),
    );
    final data = resp.data;
    if (data is Map) return data['isNeed'] == true;
    return false;
  }

  /// 图形码图片（JPEG/PNG 字节，直接给 Image.memory）。
  ///
  /// 它只在 CAS 判定「需要图形码」时才有意义（新设备 / 新网络 / 密码错多次），
  /// 且和登录表单共用同一个会话 Cookie，所以必须先 [prepare] 再取图。
  Future<Uint8List> captchaImage() async {
    await ready;
    final resp = await _dio.get<List<int>>(
      '/authserver/getCaptcha.htl',
      queryParameters: {'ts': DateTime.now().millisecondsSinceEpoch},
      options: Options(
        responseType: ResponseType.bytes,
        // 会话失效时 CAS 会 302 回登录页：自动跟随后拿到的是 HTML，
        // 塞给 Image.memory 只会得到一块空白，这里直接判定失败。
        followRedirects: false,
        validateStatus: (s) => s != null && s < 500,
      ),
    );
    final bytes = Uint8List.fromList(resp.data ?? const []);
    final isJpeg = bytes.length > 3 && bytes[0] == 0xFF && bytes[1] == 0xD8;
    final isPng = bytes.length > 8 && bytes[0] == 0x89 && bytes[1] == 0x50;
    if ((resp.statusCode ?? 0) != 200 || (!isJpeg && !isPng)) {
      AppLog.w(
        '登录',
        '图形码响应异常：HTTP ${resp.statusCode} len=${bytes.length}',
      );
      throw AuthException('图形码加载失败，请点击重试');
    }
    AppLog.d('登录', '图形码已加载（${bytes.length}B）');
    return bytes;
  }

  /// 激活 wfw 门户会话（代理权限）。
  ///
  /// 只用 `service=教务SSO` 换票时，网关只建了 SSO 会话、没有门户授权，
  /// 于是所有教务代理路径都会 302 回裸域（文件管理能进、教务不能进）。
  /// 参考实现会用 `service=https://wfw.gdou.edu.cn/` 再换一次票据来激活门户。
  Future<void> activateWfwPortal() async {
    await ready;
    if (!_wfwMode) return;
    try {
      final resp = await _dio.get(
        '/authserver/login',
        queryParameters: {'service': '$_wfwBase/'},
        options: Options(
          responseType: ResponseType.plain,
          followRedirects: false,
          validateStatus: (s) => s != null && s < 600,
        ),
      );
      final loc = resp.headers.value('location') ?? '-';
      AppLog.d('登录', '门户激活：HTTP ${resp.statusCode} → ${_briefUri(loc)}');
      final (uri, html, status) = await _followRedirects(resp);
      AppLog.d(
        '登录',
        '门户激活落点：HTTP $status len=${html.length} @${_briefUri(uri.toString())}',
      );
    } catch (e) {
      AppLog.w('登录', '门户激活失败（继续）：${AppLog.brief(e)}');
    }
  }

  /// 门户激活后再换一次教务票据。
  ///
  /// 网关按 realm 分开授权（日志里分别是 `urlss_file` 与 `urlss_jw`），
  /// 顺序反了（先换教务票、后激活门户）教务会话不会被建立。
  Future<void> _mintJwTicket() async {
    try {
      final resp = await _dio.get(
        '/authserver/login',
        queryParameters: {'service': _directService},
        options: Options(
          responseType: ResponseType.plain,
          followRedirects: false,
          validateStatus: (s) => s != null && s < 600,
        ),
      );
      final loc = resp.headers.value('location') ?? '-';
      AppLog.d('登录', '教务换票：HTTP ${resp.statusCode} → ${_briefUri(loc)}');
      final (uri, html, status) = await _followRedirects(resp);
      AppLog.d(
        '登录',
        '教务换票落点：HTTP $status len=${html.length} @${_briefUri(uri.toString())}',
      );
    } catch (e) {
      AppLog.w('登录', '教务换票失败（继续）：${AppLog.brief(e)}');
    }
  }

  /// 提交登录。成功返回 jw 域 Cookie；失败抛 [AuthException]（含服务端提示）。
  Future<Map<String, String>> login({
    required String username,
    required String password,
    String captcha = '',
  }) async {
    await ready;
    if (!prepared) await prepare();
    // 官方通道：先用门户 service 激活 WFWSESSID 的代理权限，否则教务路径必然 302
    await activateWfwPortal();
    // 门户籍活后再换教务票（顺序反了教务会话不会建立）；仅在会话复用时刷新
    if (_wfwMode && _prefetched != null) {
      await _mintJwTicket();
      _prefetched = await _sessionCookies();
    }
    final pre = _prefetched;
    if (pre != null) {
      _prefetched = null;
      _prepared = false;
      if (pre.isNotEmpty) {
        AppLog.d('登录', '复用已认证会话，跳过密码提交');
        return pre;
      }
    }
    if (_mfaPending) {
      _mfaPending = false;
      throw MfaRequiredException(userId: _mfaUser, defaultType: _mfaType);
    }
    if (_salt.isEmpty) {
      // 盐由登录页下发，取不到时无法加密，让用户退回网页登录
      throw AuthException('认证页未下发加密参数，请使用网页登录');
    }
    final encrypted = await _encrypt(password);
    final data = <String, String>{
      'username': username,
      'password': encrypted,
      'captcha': captcha,
      '_eventId': _hidden['_eventId'] ?? 'submit',
      'cllt': _hidden['cllt'] ?? 'userNameLogin',
      'dllt': _hidden['dllt'] ?? 'generalLogin',
      'lt': _hidden['lt'] ?? '',
      'execution': _hidden['execution'] ?? 'e1s1',
    };
    AppLog.d('登录', '提交统一身份认证：$username（验证码 ${captcha.isEmpty ? '无' : '有'}）');
    final bfpNow = _bfp;
    AppLog.d(
      '登录',
      '表单字段=${data.keys.join(',')}'
      '；execution=${data['execution']}'
      '；lt=${(data['lt'] ?? '').isEmpty ? '空' : '有'}'
      '；bfp=${bfpNow == null || bfpNow.isEmpty ? '无' : '${bfpNow.substring(0, 8)}…(${bfpNow.length})'}',
    );
    // 网页端每次提交密码前都会先上报设备指纹（bfp/info）。App 原先只在
    // 多因子阶段上报，普通登录缺这一步，容易被判成「新设备」反复要验证码。
    await _sendBfp();
    // 本次提交后参数即作废：无论成功进多因子还是失败，都不能再复用
    final reused = _submittedSincePrepare;
    _submittedSincePrepare = true;
    _prepared = false;

    // 必须带 service：认证中心按请求里的 service 生成票据，缺省会回到登录页
    final loginPath =
        '/authserver/login?service=${Uri.encodeComponent(_directService)}';
    late final Response<dynamic> resp;
    try {
      resp = await _dio.post(
        loginPath,
        data: data,
        options: Options(
          contentType: Headers.formUrlEncodedContentType,
          responseType: ResponseType.plain,
          validateStatus: (s) => s != null && s < 500,
          headers: {
            'Origin': _authBase,
            'Referer': '$_authBase$loginPath',
            'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8',
          },
        ),
      );
    } on DioException catch (e) {
      AppLog.w('登录', '提交认证请求失败：${AppLog.brief(e)}');
      throw AuthException(_networkMessage(e));
    }

    final raw = resp.data is String ? resp.data as String : '';
    AppLog.d(
      '登录',
      '认证回复：HTTP ${resp.statusCode} len=${raw.length} @${resp.realUri.path}'
          '${_locationOf(resp) == null ? '' : ' -> ${_briefUri(_locationOf(resp)!)}'}',
    );
    // Dart 的 HttpClient 不会为 POST 自动跟随 3xx，必须手动跟完再判断落点
    final (finalUri, html, status) = await _followRedirects(resp);
    final brief = html.replaceAll(RegExp(r'\s+'), ' ');
    AppLog.d(
      '登录',
      '认证落点：HTTP $status len=${html.length} @${finalUri.host}${finalUri.path}',
    );
    if (brief.isNotEmpty) {
      AppLog.d('登录', '认证回复片段：${brief.substring(0, min(160, brief.length))}');
    }
    // 密码正确，但学校要求多因子验证：把验证态留给登录页继续输入验证码
    if (_isMfaPage(finalUri.toString(), html)) {
      await _captureMfa(html, finalUri, username);
      AppLog.w(
        '登录',
        '账号密码已通过，需要多因子验证（type=$_mfaType, '
            'service=${_briefUri(_mfaService)}, view=${_briefUri(_mfaViewUrl)}）',
      );
      throw MfaRequiredException(userId: _mfaUser, defaultType: _mfaType);
    }
    if (_isSessionLanding(finalUri)) {
      final cookies = await _sessionCookies();
      if (cookies.isEmpty) {
        throw AuthException('认证成功但未获取到教务会话，请重试');
      }
      AppLog.d('登录', '统一身份认证成功，回跳 ${finalUri.path}');
      AppLog.d(
        '登录',
        '票据落点内容：密码框=${html.contains('type="password"')} len=${html.length}，'
            'Cookie=${cookies.keys.join(',')}',
      );
      return cookies;
    }
    final msg = _errorText(html, finalUri, status);
    AppLog.w('登录', '统一身份认证失败：$msg @${finalUri.path}');
    // 复用了已经提交过的登录页参数（典型场景：静默续期刚走过一次多因子，
    // 紧接着手动登录直接提交旧 execution），认证中心会跳回登录页。
    // 重新拉一张登录页再试一次，避免用户被迫杀掉 App 才能登录。
    if (reused) {
      AppLog.w('登录', '检测到复用了已消费的登录页参数，重新获取后重试一次');
      _prepareFuture = null;
      _prefetched = null;
      _salt = '';
      _hidden.clear();
      _mfaPending = false;
      await prepare();
      return login(username: username, password: password, captcha: captcha);
    }
    throw AuthException(msg);
  }

  /// 手动跟随 3xx（Dio/Dart 对 POST 302 不自动跳转），返回落点、正文与状态码。
  Future<(Uri, String, int)> _followRedirects(Response resp) async {
    var uri = resp.realUri;
    var status = resp.statusCode ?? 0;
    var html = resp.data is String ? resp.data as String : '';
    var location = _locationOf(resp);
    var hops = 0;
    while (status >= 300 &&
        status < 400 &&
        location != null &&
        location.isNotEmpty) {
      if (++hops > 8) break;
      AppLog.d(
        '登录',
        '跳转原始 Location：${_briefUri(uri.resolve(location).toString())}',
      );
      var next = _upgradeHttp(uri.resolve(location));
      // 官方通道：把泄漏到裸 authserver / 裸 jw 的跳转拉回网关内，
      // 并对 /authserver 路径做归一，保证 Path=/authserver 的会话 Cookie 附带。
      if (_wfwMode) {
        final raw = next.toString();
        final healed =
            healWfwWrongSsoUrl(raw, offCampusWfw: true) ??
            keepAuthInsideWfw(raw, offCampusWfw: true) ??
            normalizeWfwAuthUrl(raw);
        if (healed != null) next = Uri.parse(healed);
      }
      if (next.toString() == uri.toString()) {
        // 网关把同一地址反复 302 回自己：继续跟只是空耗，直接停下交给上层判定
        AppLog.w('登录', '跳转回到同一地址，停止跟随：${_briefUri(next.toString())}');
        break;
      }
      AppLog.d(
        '登录',
        '跟随认证跳转：${_briefUri(next.toString())}'
            '${next.queryParameters.containsKey('ticket') ? '[带ticket]' : ''}',
      );
      final r = await _dio.getUri(
        next,
        options: Options(
          responseType: ResponseType.plain,
          followRedirects: false,
          // 500 也要拿到落点，交给上层判断是否换下一个 service
          validateStatus: (s) => s != null && s < 600,
          headers: {'Referer': uri.toString()},
        ),
      );
      // 逐跳打出 Set-Cookie 名：官方通道下教务的 JSESSIONID 就藏在这些 3xx 里，
      // 一旦自动跟随就会丢，必须靠这条日志确认手动跟随是否救回来了。
      final hopCookies = (r.headers['set-cookie'] ?? const <String>[])
          .map((c) => c.split('=').first.trim())
          .where((n) => n.isNotEmpty)
          .toList();
      if (hopCookies.isNotEmpty) {
        AppLog.d('登录', '第$hops跳 Set-Cookie：${hopCookies.join(',')}');
      }
      uri = r.realUri;
      status = r.statusCode ?? 0;
      html = r.data is String ? r.data as String : '';
      location = _locationOf(r);
    }
    return (uri, html, status);
  }

  static String? _locationOf(Response r) => r.headers.value('location');

  /// 学校跳转有时下发 `http://` 明文地址：直接升到 https。
  /// 否则要多走一跳 80 端口（日志里 `authserver.gdou.edu.cn:80 #4`），
  /// 而且会把认证会话 Cookie 暴露在明文链路上。
  static Uri _upgradeHttp(Uri u) {
    if (u.scheme != 'http') return u;
    final root = SchoolConfig.rootDomain;
    if (!(u.host == root || u.host.endsWith('.$root'))) return u;
    return u.replace(scheme: 'https', port: u.port == 80 ? null : u.port);
  }

  /// 多因子页面里的 serviceUrl 可能带 `\/`、`\u0026` 转义或整段 URL 编码，
  /// 统一还原成可请求的地址；解析不出 http(s) 时返回空串。
  static String _normalizeService(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return '';
    s = s
        .replaceAll(r'\/', '/')
        .replaceAll(r'\u0026', '&')
        .replaceAll(r'\u003d', '=');
    if (s.startsWith('http%3A') || s.startsWith('https%3A')) {
      try {
        s = Uri.decodeComponent(s);
      } catch (_) {}
    }
    if (!s.startsWith('http://') && !s.startsWith('https://')) return '';
    return s;
  }

  /// 多因子相关接口是页面里的 AJAX 请求，补齐 XMLHttpRequest 头与 Referer
  Map<String, String> get _xhrHeaders => {
    'X-Requested-With': 'XMLHttpRequest',
    'Accept': 'application/json, text/javascript, */*; q=0.01',
    'Origin': _authBase,
    if (_mfaViewUrl.isNotEmpty) 'Referer': _mfaViewUrl,
  };

  static String _briefUri(String url) {
    final u = Uri.tryParse(url);
    if (u == null || u.host.isEmpty) return url;
    return '${u.host}${u.path}';
  }

  Future<String> _encrypt(String password) async {
    // 学校 encrypt.js 会先 trim 掉盐值空白，这里保持一致
    final salt = _salt.trim();
    if (salt.length < 16) {
      throw AuthException('认证页未下发有效加密参数，请使用官方通道登录');
    }
    final enc = await _crypto.invokeMethod<String>('aesEncrypt', {
      'text': password,
      'salt': salt,
    });
    if (enc == null || enc.isEmpty) {
      throw AuthException('密码加密失败，请重试');
    }
    return enc;
  }

  /// 设备指纹：多因子校验阶段认证中心会读取，失败不影响后续提交。
  Future<void> _sendBfp() async {
    _bfp ??= await _deviceFingerprint();
    try {
      await _dio.get(
        '/authserver/bfp/info',
        queryParameters: {'bfp': _bfp},
        options: Options(validateStatus: _acceptUnder500),
      );
    } catch (_) {}
  }

  /// 设备指纹固定化：随机生成后落盘复用。
  /// 每次启动都换新指纹会被认证中心当成「新设备」，从而反复要求验证码 / 多因子。
  Future<String> _deviceFingerprint() async {
    final prefs = await SharedPreferences.getInstance();
    var v = prefs.getString('cas.bfp') ?? '';
    if (!RegExp(r'^[0-9a-fA-F]{32}$').hasMatch(v)) {
      // 网页端 bfp 是 32 位大写十六进制，保持一致，避免被当成新设备。
      v = List.generate(
        32,
        (_) => _rand.nextInt(16).toRadixString(16),
      ).join().toUpperCase();
      await prefs.setString('cas.bfp', v);
    }
    return v;
  }

  /// 发送多因子验证码：[type] '4' 企业微信、'3' 短信。返回可读提示。
  Future<String> sendMfaCode(String type) async {
    await ready;
    if (_mfaUser.isEmpty) throw AuthException('验证会话已失效，请重新登录');
    _mfaType = type == '3' ? '3' : '4';
    // 切换验证方式失败不阻塞发码，部分会话沿用默认方式即可
    try {
      await _dio.post(
        '/authserver/reAuthCheck/changeReAuthType.do',
        data: {
          'isMultifactor': 'true',
          'reAuthType': _mfaType,
          'service': _mfaService,
        },
        options: Options(
          contentType: Headers.formUrlEncodedContentType,
          responseType: ResponseType.plain,
          validateStatus: _acceptUnder500,
          headers: _xhrHeaders,
        ),
      );
    } catch (e) {
      AppLog.d('登录', '切换验证方式忽略：${AppLog.brief(e)}');
    }
    final codeTypeName = _mfaType == '4'
        ? 'reAuthWChatDynamicCodeType'
        : 'reAuthDynamicCodeType';
    AppLog.d(
      '登录',
      '发送验证码字段：userName=${AppLog.mask(_mfaUser)}'
      '；authCodeTypeName=$codeTypeName；reAuthType=$_mfaType',
    );
    final resp = await _dio.post(
      '/authserver/dynamicCode/getDynamicCodeByReauth.do',
      data: {
        'userName': _mfaUser,
        'authCodeTypeName': codeTypeName,
      },
      options: Options(
        contentType: Headers.formUrlEncodedContentType,
        responseType: ResponseType.plain,
        validateStatus: _acceptUnder500,
        headers: _xhrHeaders,
      ),
    );
    final body = resp.data is String ? resp.data as String : '';
    final brief = body.replaceAll(RegExp(r'\s+'), ' ');
    AppLog.d(
      '登录',
      '发送验证码（type=$_mfaType）：HTTP ${resp.statusCode}'
          '${brief.isEmpty ? '' : ' ${brief.substring(0, min(120, brief.length))}'}',
    );
    final fallback = _mfaType == '4' ? '企业微信验证码已发送，请查收' : '短信验证码已发送，请查收';
    try {
      final data = jsonDecode(body);
      if (data is Map) {
        final ret = '${data['returnMessage'] ?? ''}'.trim();
        final mobile = '${data['mobile'] ?? ''}'.trim();
        if (ret.isNotEmpty) return mobile.isEmpty ? ret : '$ret $mobile';
      }
    } catch (_) {}
    if ((resp.statusCode ?? 200) >= 400) {
      throw AuthException('验证码发送失败，请稍后重试');
    }
    return fallback;
  }

  /// 提交多因子验证码，通过后换取教务 Cookie。
  Future<Map<String, String>> submitMfa(String code) async {
    await ready;
    if (_mfaUser.isEmpty) throw AuthException('验证会话已失效，请重新登录');
    final trimmed = code.trim();
    if (trimmed.isEmpty) throw AuthException('请输入验证码');
    AppLog.d(
      '登录',
      '提交多因子字段：service=${_briefUri(_mfaService)}'
      '；reAuthType=$_mfaType；dynamicCode=${trimmed.length}位',
    );
    await _sendBfp();
    late Response<dynamic> resp;
    // 网关 5xx 多为瞬时故障（实测偶发 502）。此时验证码还没被消费，
    // 直接重试即可，不必让用户重新发短信、重新填一次验证码。
    for (var attempt = 1; ; attempt++) {
      resp = await _dio.post(
        '/authserver/reAuthCheck/reAuthSubmit.do',
        data: {
          'service': _mfaService,
          'reAuthType': _mfaType,
          'isMultifactor': 'true',
          'password': '',
          'dynamicCode': trimmed,
          'uuid': '',
          'answer1': '',
          'answer2': '',
          'otpCode': '',
          'skipTmpReAuth': 'true',
        },
        options: Options(
          contentType: Headers.formUrlEncodedContentType,
          responseType: ResponseType.plain,
          // 响应是 AJAX JSON，不会自带 302；换票要自己发起
          followRedirects: false,
          validateStatus: (s) => s != null && s < 600,
          headers: _xhrHeaders,
        ),
      );
      final code = resp.statusCode ?? 0;
      if (code < 500 || attempt >= 3) break;
      AppLog.w('登录', '多因子提交遇到 HTTP $code，${400 * attempt}ms 后重试（第 $attempt 次）');
      await Future<void>.delayed(Duration(milliseconds: 400 * attempt));
    }
    final body = resp.data is String ? resp.data as String : '';
    final brief = body.replaceAll(RegExp(r'\s+'), ' ');
    AppLog.d(
      '登录',
      '多因子提交回复：HTTP ${resp.statusCode} len=${body.length}'
          '${brief.isEmpty ? '' : ' 片段=${brief.substring(0, min(220, brief.length))}'}',
    );
    var codeVal = '';
    var msg = '';
    var redirect = '';
    try {
      final data = jsonDecode(body);
      if (data is Map) {
        codeVal = '${data['code'] ?? ''}';
        msg = '${data['msg'] ?? data['message'] ?? ''}'.trim();
        for (final key in const [
          'url',
          'redirectUrl',
          'redirectURL',
          'redirectUri',
          'reAuthUrl',
          'serviceUrl',
        ]) {
          final v = data[key];
          if (v is String && _normalizeService(v).isNotEmpty) {
            redirect = _normalizeService(v);
            break;
          }
        }
      }
    } catch (_) {}
    if (codeVal == 'reAuth_failed' || codeVal == 'reAuth_unauthorized') {
      throw AuthException(msg.isNotEmpty ? msg : '验证码错误或已过期，请重新输入');
    }
    if ((resp.statusCode ?? 0) >= 400) {
      throw AuthException(msg.isNotEmpty ? msg : '多因子验证失败，请重试');
    }

    // MFA 通过后只做一次换票：票据受众固定为教务 sso（服务端若下发 redirect 则优先）。
    // 之前按候选 service 逐个探测，一次失败要把整条链路重走一遍，光重试就是 10s+。
    final redirectSvc = _normalizeService(redirect);
    final svc = redirectSvc.isNotEmpty ? redirectSvc : _directService;
    final url =
        '$_authBase/authserver/login?service=${Uri.encodeComponent(svc)}';
    var last = '';
    for (var attempt = 1; attempt <= 2; attempt++) {
      try {
        final r = await _dio.getUri(
          Uri.parse(url),
          options: Options(
            responseType: ResponseType.plain,
            followRedirects: false,
            validateStatus: (s) => s != null && s < 600,
            headers: {
              'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
              if (_mfaViewUrl.isNotEmpty) 'Referer': _mfaViewUrl,
            },
          ),
        );
        final (uri, html, status) = await _followRedirects(r);
        last = 'HTTP $status @${uri.host}${uri.path}';
        AppLog.d('登录', '多因子换票（第 $attempt 次）：→ $last');
        if (_isMfaPage(uri.toString(), html)) {
          last = '仍需多因子验证 @${uri.path}';
          break;
        }
        if (_isSessionLanding(uri)) {
          final cookies = await _sessionCookies();
          if (cookies.isNotEmpty) {
            _mfaPending = false;
            AppLog.d('登录', '多因子验证通过，统一身份认证成功');
            AppLog.d(
              '登录',
              '票据落点内容：密码框=${html.contains('type="password"')} '
                  'len=${html.length}，Cookie=${cookies.keys.join(',')}',
            );
            return cookies;
          }
          last = '教务会话为空 @${uri.path}';
        }
      } catch (e) {
        last = '$e';
        AppLog.w('登录', '多因子换票失败（第 $attempt 次）：${AppLog.brief(e)}');
      }
    }
    throw AuthException('多因子验证未生效（$last），请重新登录');
  }

  Future<Map<String, String>> _jwCookies() async {
    await ready;
    return _cookiesAt(Uri.parse('$_jw/'));
  }

  /// 读取指定域名的 Cookie（官方通道成功后会话落在 wfw 域）
  Future<Map<String, String>> _cookiesAt(Uri uri) async {
    await ready;
    final list = await _jar!.loadForRequest(uri);
    return {
      for (final c in list)
        if (c.name.isNotEmpty && c.value.isNotEmpty) c.name: c.value,
    };
  }

  /// 把 Dio 的网络异常翻译成用户能看懂的原因。
  /// 不再让上层统一落到「登录失败，请稍后重试」这种模糊提示。
  static String _networkMessage(DioException e) {
    final status = e.response?.statusCode;
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.transformTimeout:
        return '连接学校统一身份认证超时，请检查网络或切换连接方式';
      case DioExceptionType.badCertificate:
        return '认证服务证书校验失败，请检查系统时间或网络代理';
      case DioExceptionType.connectionError:
        return '无法连接学校统一身份认证，请检查网络或切换连接方式';
      case DioExceptionType.cancel:
        return '登录请求已取消';
      case DioExceptionType.badResponse:
        if (status != null && status >= 500) {
          return '统一身份认证服务暂时异常（HTTP $status），请稍后重试';
        }
        return '统一身份认证返回异常（HTTP ${status ?? '-'}），请稍后重试';
      case DioExceptionType.unknown:
        if (e.error is SocketException) {
          return '无法连接学校统一身份认证，请检查网络或切换连接方式';
        }
        return '登录网络请求失败，请检查网络后重试';
    }
  }

  /// 从失败页提取可读提示（认证中心主题把错误放在 #showErrorTip / #msg）。
  ///
  /// 登录页的协议勾选、版权声明、地址邮编有时也落在 errors/msg 容器里，
  /// 直接展示会变成「我已完成 Copyright © …」这类无意义提示，必须过滤。
  String _errorText(String html, Uri uri, [int status = 0]) {
    final patterns = [
      RegExp(r'id="showErrorTip"[^>]*>([\s\S]*?)</span>'),
      RegExp(r'id="msg"[^>]*>([\s\S]*?)</(?:div|span)>'),
      RegExp(r'class="errors"[^>]*>([\s\S]*?)</div>'),
    ];
    for (final p in patterns) {
      final m = p.firstMatch(html);
      if (m == null) continue;
      final text = _plainText(m.group(1)!);
      if (!_isRealError(text)) {
        if (text.isNotEmpty) {
          AppLog.d('登录', '忽略页面样板文字：${_briefText(text)}');
        }
        continue;
      }
      final shown = _maskSchool(text);
      // 实抓文案：「您提供的用户名或者密码有误」（HTTP 401）。
      if (shown.contains('用户名或者密码有误') ||
          shown.contains('用户名或者密码错误') ||
          shown.contains('用户名或密码错误') ||
          shown.contains('密码错误') ||
          shown.contains('密码有误')) {
        return '$shown（如密码已确认无误，请改用官方通道登录）';
      }
      return shown;
    }
    if (html.contains('非常用')) {
      return '该账号在当前网络不常用，请确认学号与密码，或改用官方通道';
    }
    if (html.contains('锁定') || html.contains('冻结')) {
      return '账号已被临时锁定，请等待 15 分钟后再试';
    }
    if (status >= 500) {
      return '统一身份认证服务暂时异常（HTTP $status），请稍后重试';
    }
    if (status == 401) {
      return '学号或密码不正确，或图形验证码已失效，请重试';
    }
    if (html.contains('captcha')) {
      return '学号或密码不正确，或验证码已失效，请重试';
    }
    if (uri.host == Uri.parse(_authBase).host) {
      return '登录失败，请检查学号与密码';
    }
    return '登录失败，请稍后重试';
  }

  /// 去标签、注释与多余空白，只保留纯文本
  static String _plainText(String raw) => raw
      .replaceAll(RegExp(r'<!--[\s\S]*?-->'), ' ')
      .replaceAll(RegExp(r'<[^>]+>'), ' ')
      .replaceAll(RegExp(r'&nbsp;?'), ' ')
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAllMapped(
        RegExp(r'&#(\d+);'),
        (m) => String.fromCharCode(int.tryParse(m.group(1)!) ?? 32),
      )
      .replaceAll(RegExp(r'[\u0000-\u0008\u000B\u000C\u000E-\u001F]'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  /// 是否是真正的登录错误文案。
  /// 真正的错误都很短，且一定带「密码/验证码/账号/失败」等关键词；
  /// 协议勾选、版权、地址等页面样板一律丢弃。
  static bool _isRealError(String text) {
    if (text.isEmpty || text.length > 60) return false;
    const boilerplate = [
      'copyright',
      '©',
      '联合研制',
      '版权所有',
      '我已阅读',
      '我已同意',
      '我已完成',
      '用户协议',
      '隐私政策',
      '地址：',
      '邮编',
      '技术支持',
    ];
    final lower = text.toLowerCase();
    if (boilerplate.any((w) => lower.contains(w.toLowerCase()))) return false;
    const hints = [
      '密码',
      '验证码',
      '账号',
      '用户名',
      '用户',
      '锁定',
      '冻结',
      '过期',
      '失败',
      '错误',
      '有误',
      '不正确',
      '不存在',
      '禁用',
      '停用',
      '未激活',
      '未绑定',
      '异常',
      '超时',
      '频繁',
      '拒绝',
    ];
    return hints.any(text.contains);
  }

  /// 提示文案统一去掉学校全称
  static String _maskSchool(String text) => text.replaceAll('广东海洋大学', '学校');

  /// 日志里截断过长的页面文字，避免刷屏
  static String _briefText(String text) =>
      text.length <= 40 ? text : '${text.substring(0, 40)}…';
}

final casAuthProvider = Provider<CasAuthApi>((ref) {
  final api = CasAuthApi();
  ref.onDispose(api.dispose);
  return api;
});
