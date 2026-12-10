import 'dart:async';
import 'dart:io' show SocketException;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../api/auth_api.dart';
import '../../api/cas_auth.dart';
import '../../api/jw_client.dart';
import '../../api/usage_api.dart';
import '../../design_system/components/app_sheet.dart';
import '../../design_system/tokens/app_space.dart';
import '../../providers/session_provider.dart';
import '../../providers/settings_provider.dart';
import '../../theme/ink_tokens.dart';
import '../../util/app_log.dart';
import '../../util/auto_login.dart';
import '../../util/campus_tunnel.dart';
import '../../util/network_info.dart';
import '../../util/school_config.dart';
import '../../util/server_config.dart';
import '../../util/webview_proxy.dart';
import '../widgets/app_icons.dart';
import '../widgets/ink_notice.dart';
import '../widgets/ink_page.dart';

/// 登录用的三种连接方式，由用户在弹窗里显式选择
enum LoginChannel {
  direct('校园网直连', '校园网内直连，速度最快'),
  wfw('教务 WEBVPN', '学校官方 WebVPN，校外可用'),
  tunnel('公网通道', '仅白名单用户可用');

  const LoginChannel(this.label, this.hint);

  final String label;
  final String hint;
}

/// 单个通道的连通性探测结果；[ok] 为 null 表示正在检测
class _Probe {
  const _Probe(this.ok, this.ms, this.note);

  final bool? ok;
  final int? ms;
  final String? note;
}

/// 登录页：自建原生表单直连学校统一身份认证接口，不再先渲染网页。
/// 认证失败或需要特殊验证方式时，可退回内嵌网页登录。
class LoginPage extends ConsumerStatefulWidget {
  const LoginPage({super.key, this.showGuestButton = true, this.prefill});

  /// 从页面内「去登录」进入时不再显示游客按钮。
  final bool showGuestButton;

  /// 静默续期失败后主界面回填的账号密码。有值时只填表不再自动提交，
  /// 让用户补验证码/多因子后手动确认，避免连续撞登录接口。
  final ({String username, String password})? prefill;

  @override
  ConsumerState<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends ConsumerState<LoginPage>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  /// 入场动画压到 200ms：登录页是用户最急着操作的界面，先给可点击的稳定画面，
  /// 再用极轻的上浮淡入补一点质感，不做慢速铺陈。
  late final AnimationController _entrance = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 200),
  )..forward();

  final _userCtrl = TextEditingController();
  final _pwdCtrl = TextEditingController();
  final _codeCtrl = TextEditingController();
  final _mfaCtrl = TextEditingController();
  final _codeFocus = FocusNode();

  bool _busy = false;

  /// 官方通道（账号密码经 wfw 域认证）开关：由所选连接方式决定。
  bool _useWfw = false;

  /// 用户选择的连接方式；null 表示还没选（此时禁止登录）
  LoginChannel? _channel;
  final Map<LoginChannel, _Probe> _probe = {};
  bool _probing = false;

  /// 弹窗内容不复用页面 setState，用它通知弹窗内重新构建
  final ValueNotifier<int> _probeTick = ValueNotifier<int>(0);
  Future<void>? _probeFuture;
  DateTime? _probeAt;

  /// 网络环境监听：Wi-Fi/移动数据切换、换 Wi-Fi、重新联网时自动重测通道
  Timer? _netWatch;
  String? _netSig;
  bool _netChecking = false;
  Future<void>? _channelLoad;
  static const String _kChannel = 'login.channel';
  static final Dio _probeDio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 5),
      receiveTimeout: const Duration(seconds: 6),
    ),
  );

  /// 本次登录是否已经用自建通道兜底重试过，避免反复重试。
  bool _triedTunnel = false;

  /// 隐私说明横幅是否已被关闭（仅本次登录页有效）
  bool _bannerClosed = false;

  /// 横幅自身高度：顶部留出同样的空白，把横幅整体下移一个横幅高度
  final GlobalKey _bannerKey = GlobalKey();
  double _bannerHeight = 0;
  bool _obscure = true;
  bool _networkReady = false;
  bool _needCaptcha = false;
  bool _captchaLoading = false;
  Uint8List? _captchaBytes;

  /// 图形码图片加载失败的原因；非空时输入框右侧显示「点此重试」
  String? _captchaError;

  /// 提示统一走灵动岛：赋值即弹通知，页面内不再用小字承载错误/提示。
  /// 只保留 setter，传 null 表示清空（页面已无小字错误位）。
  set _error(String? v) {
    if (v == null || v.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      showInkNotice(context, v, title: '登录', tone: InkTone.danger);
    });
  }

  /// 多因子验证：密码已通过，等短信 / 企业微信验证码
  bool _needMfa = false;
  bool _mfaSending = false;
  bool _mfaSent = false;
  String _mfaType = '4';

  /// 验证码预检结果缓存：同一学号 2 分钟内不重复请求，省一次往返

  /// 自动登录本次启动只尝试一次，避免失败后反复提交
  bool _autoTried = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_startNetworkWatch());
    final prefill = widget.prefill;
    _userCtrl.text =
        prefill?.username ?? ref.read(sessionProvider).savedUsername;
    if (prefill != null && prefill.password.isNotEmpty) {
      _pwdCtrl.text = prefill.password;
    }
    _channelLoad = _loadSavedChannel();
    WidgetsBinding.instance.addPostFrameCallback((_) => _bootstrap());
  }

  /// 读取上一次用过的连接方式（没有则留空，强制用户先选一次）
  Future<void> _loadSavedChannel() async {
    try {
      final p = await SharedPreferences.getInstance();
      final name = p.getString(_kChannel) ?? '';
      final saved = LoginChannel.values
          .where((c) => c.name == name)
          .cast<LoginChannel?>()
          .firstWhere((_) => true, orElse: () => null);
      if (!mounted) return;
      if (saved != null) {
        ref.read(campusTunnelProvider).allowTunnel =
            saved == LoginChannel.tunnel;
        setState(() => _channel = saved);
        AppLog.d('登录', '沿用上次连接方式：${saved.label}');
      }
    } catch (_) {
      // 读取失败则让用户重新选择
    }
    unawaited(_probeChannels(force: true));
  }

  /// 三个通道并行探测：校园网 443 / wfw 门户 / 当前公网入口
  ///
  /// 结果 10 秒内有效：这段时间里重复调用直接返回，不再整轮重测，
  /// 避免登录页被重复构建时连着跑好几轮探测（每轮在校外要 1 秒左右）。
  Future<void> _probeChannels({bool force = false}) {
    // 同一时刻只跑一轮：并发调用直接复用进行中的 Future，
    // 避免「点开弹窗时上一轮还在跑 → 弹窗拿不到结果一直转圈」
    final running = _probeFuture;
    if (running != null) return running;
    final at = _probeAt;
    if (!force &&
        at != null &&
        DateTime.now().difference(at) < const Duration(seconds: 10)) {
      return Future<void>.value();
    }
    final f = _runProbes();
    _probeFuture = f.whenComplete(() => _probeFuture = null);
    return _probeFuture!;
  }

  Future<void> _runProbes() async {
    if (!mounted) return;
    setState(() {
      _probing = true;
      for (final c in LoginChannel.values) {
        _probe[c] = const _Probe(null, null, null);
      }
    });
    _probeTick.value++;
    await Future.wait([
      _probeChannel(LoginChannel.direct, () async {
        // 移动数据下教务 443 必然不可达：直接判不可用，
        // 不必为一次注定超时的探测等满 1.8 秒。
        if (await NetworkInfo.isCellularOnly()) {
          return (false, null, '移动数据不可直连');
        }
        final sw = Stopwatch()..start();
        final ok = await ref.read(campusTunnelProvider).probeCampusNow();
        return (ok, ok ? sw.elapsedMilliseconds : null, ok ? null : '教务不可达');
      }),
      _probeChannel(LoginChannel.wfw, () async {
        final sw = Stopwatch()..start();
        try {
          final r = await _probeDio.get<dynamic>(
            '${SchoolConfig.wfwBase}/',
            options: Options(
              responseType: ResponseType.plain,
              followRedirects: true,
              validateStatus: (_) => true,
            ),
          );
          final code = r.statusCode ?? 0;
          final ok = code > 0 && code < 500;
          return (ok, sw.elapsedMilliseconds, ok ? null : '网关 $code');
        } catch (e) {
          return (false, null, '不可达');
        }
      }),
      _probeChannel(LoginChannel.tunnel, () async {
        final e = ServerConfig.active;
        final ms = await ServerConfig.ping(e);
        return (ms != null, ms, ms == null ? '入口不可达' : e.name);
      }),
    ]);
    if (!mounted) return;
    // 通道与网络环境互斥：
    // - 校园网内直连可达：WEBVPN 无法代理教务，标为不可用；
    // - 校外直连不可达：自动切到学校官方 WEBVPN（用户多半刚走出校园网）。
    final directProbe = _probe[LoginChannel.direct];
    final campus = directProbe?.ok == true && ((directProbe?.ms ?? 0) < 2000);
    final wfwOk = _probe[LoginChannel.wfw]?.ok == true;
    LoginChannel? auto;
    if (campus) {
      _probe[LoginChannel.wfw] = const _Probe(false, null, '校园网内不可用');
      if (_channel == LoginChannel.wfw) auto = LoginChannel.direct;
    } else if (wfwOk) {
      _probe[LoginChannel.direct] = const _Probe(false, null, '校园网外不可用');
      if (_channel == LoginChannel.direct) auto = LoginChannel.wfw;
    }
    _probeAt = DateTime.now();
    setState(() {
      _probing = false;
      if (auto != null) {
        _channel = auto;
        _useWfw = auto == LoginChannel.wfw;
        _networkReady = false;
      }
    });
    if (auto != null) {
      unawaited(_persistChannel(auto));
      ref.read(campusTunnelProvider).allowTunnel = auto == LoginChannel.tunnel;
      AppLog.d('登录', '连接方式随网络自动切换到：${auto.label}');
      final msg = auto == LoginChannel.wfw
          ? '当前不在校园网，连接方式已切到「教务 WEBVPN」'
          : '检测到校园网，连接方式已切回「校园网直连」';
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        showInkNotice(context, msg, title: '连接方式', tone: InkTone.info);
      });
    }
    _probeTick.value++;
    AppLog.d(
      '登录',
      '连通性：直连=${_probe[LoginChannel.direct]?.ok} '
          'wfw=${_probe[LoginChannel.wfw]?.ok} '
          '通道=${_probe[LoginChannel.tunnel]?.ok}',
    );
  }

  Future<void> _probeChannel(
    LoginChannel c,
    Future<(bool, int?, String?)> Function() run,
  ) async {
    (bool, int?, String?) r;
    try {
      r = await run();
    } catch (_) {
      r = (false, null, '不可达');
    }
    if (!mounted) return;
    setState(() => _probe[c] = _Probe(r.$1, r.$2, r.$3));
    _probeTick.value++;
  }

  /// 监听网络环境：切换 Wi-Fi/移动数据、换 Wi-Fi、重新联网时自动重测。
  /// 只做本地网络类型与 IPv4 签名判断，不发外网请求，开销很小。
  Future<void> _startNetworkWatch() async {
    _netSig = await _readNetSig();
    _netWatch = Timer.periodic(const Duration(seconds: 3), (_) {
      unawaited(_checkNetworkChange());
    });
  }

  Future<String> _readNetSig() async {
    final cellular = await NetworkInfo.isCellularOnly();
    final ip = await NetworkInfo.localIpSignature();
    return '$cellular|$ip';
  }

  Future<void> _checkNetworkChange({bool force = false}) async {
    if (!mounted || _busy || _netChecking) return;
    _netChecking = true;
    try {
      final sig = await _readNetSig();
      final changed = _netSig != null && sig != _netSig;
      _netSig = sig;
      if (!changed && !force) return;
      AppLog.d('登录', '网络环境变化，重新检测连接方式');
      await _forceReprobe(notify: false);
      if (!mounted || !changed) return;
      showInkNotice(
        context,
        '网络已切换，连接方式已重新检测',
        title: '网络变化',
        tone: InkTone.info,
      );
    } finally {
      _netChecking = false;
    }
  }

  /// 强制重测，并给用户一个明确的结果反馈。
  Future<void> _forceReprobe({bool notify = true}) async {
    await _probeChannels(force: true);
    if (!mounted || !notify) return;
    final ch = _channel;
    final p = ch == null ? null : _probe[ch];
    final String text;
    if (ch == null) {
      text = '检测完成，请选择连接方式';
    } else if (p == null || p.ok == null) {
      text = '检测完成';
    } else if (p.ok == true) {
      text = '检测完成：${ch.label} 可用（${p.ms}ms）';
    } else {
      text = '检测完成：${ch.label} 不可用';
    }
    showInkNotice(
      context,
      text,
      title: '连接方式',
      tone: p?.ok == false ? InkTone.warning : InkTone.info,
    );
  }

  void _setChannel(LoginChannel c) {
    setState(() {
      _channel = c;
      _networkReady = false;
      _triedTunnel = false;
      _useWfw = c == LoginChannel.wfw;
    });
    // 选了官方通道或直连就把隧道停掉：两条通道不同时跑，避免流量与端口互扰
    if (c != LoginChannel.tunnel) {
      unawaited(ref.read(campusTunnelProvider).stop());
    }
    // 只有选中「公网通道」才允许校外自动建隧道（隧道需白名单）
    ref.read(campusTunnelProvider).allowTunnel = c == LoginChannel.tunnel;
    // 记住选择，下次进入默认沿用（仍可随时改）
    unawaited(_persistChannel(c));
    AppLog.d('登录', '连接方式：${c.label}');
  }

  Future<void> _persistChannel(LoginChannel c) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_kChannel, c.name);
    } catch (_) {
      // 持久化失败不影响本次选择
    }
  }

  Future<void> _bootstrap() async {
    // 等连接方式从本地读完，再决定能不能自动续登
    await _channelLoad;
    if (!mounted) return;
    // 等一轮连通性探测：网络环境可能变了（离开校园网 / 回到校园网），
    // 自动登录必须用当前网络真正可用的通道，避免拿直连去撞校外。
    try {
      await _probeChannels();
    } catch (_) {
      // 探测失败按当前选择继续，提交时还会再复核一次
    }
    if (!mounted) return;
    if (await _maybeAutoLogin()) return;
    await _preload();
  }

  /// 开启自动登录且本机存有加密凭据时，自动填表并提交一次。
  /// 需要验证码 / 多因子时交给用户手动完成，不反复重试。
  Future<bool> _maybeAutoLogin() async {
    if (!mounted || _autoTried) return false;
    _autoTried = true;
    // 静默续期刚试过（主界面已回填账号密码），这里不再重复提交
    if (widget.prefill != null) return false;
    if (!ref.read(settingsProvider).autoLogin) return false;
    final cred = await AutoLoginVault.read();
    if (cred == null || !mounted) return false;
    // 主动退出登录后不自动登录，尊重用户明确的选择
    if (!await ref.read(sessionProvider.notifier).canSilentSso()) return false;
    if (await SessionNotifier.autoLoginRecentlyFailed()) {
      AppLog.d('登录', '自动登录刚失败过，跳过本次尝试');
      return false;
    }
    AppLog.d('登录', '自动登录：使用本机加密凭据续登 ${cred.username}');
    _userCtrl.text = cred.username;
    _pwdCtrl.text = cred.password;
    if (mounted) setState(() {});
    // 连接方式必须由用户手选：没选过就不自动提交，避免和手动选择冲突
    if (_channel == null) {
      AppLog.d('登录', '自动登录跳过：尚未选择连接方式');
      return false;
    }
    await _submit();
    return true;
  }

  /// 预检：之前登录过时提前建立通道并判断该设备是否需要验证码，
  /// 让「全新设备第一次登录」的验证码输入框在第一屏就出现。
  Future<void> _preload() async {
    if (!mounted) return;
    final username = _userCtrl.text.trim();
    if (username.isEmpty) return;
    // 还没选连接方式时不做预检：通道未定，预检只会白跑一趟
    if (_channel == null) return;
    final cas = ref.read(casAuthProvider);
    final sw = Stopwatch()..start();
    try {
      // 认证中心公网可达：直连拉登录页与「探测校内/校外 + 建隧道」并行，
      // 校外时不用先等 4s 直连探测超时。
      Object? netError;
      await (_networkReady ? Future<void>.value() : _applyChannel(username))
          .catchError((Object e) {
            netError = e;
          });
      if (netError != null) throw netError!;
      if (!cas.prepared) await _ensurePrepare(cas);
      final need = await cas.checkNeedCaptcha(username);
      AppLog.d('登录', '登录预检完成 ${sw.elapsedMilliseconds}ms（需验证码=$need）');
      if (need && mounted && !_needCaptcha) {
        setState(() => _needCaptcha = true);
        await _loadCaptcha();
        _codeFocus.requestFocus();
      } else if (!need && _needCaptcha && mounted) {
        setState(() {
          _needCaptcha = false;
          _captchaBytes = null;
          _codeCtrl.clear();
        });
      }
    } catch (e) {
      // 预检失败不打扰用户，提交时会再次判断并给出明确提示
      AppLog.d('登录', '验证码预检跳过：${AppLog.brief(e)}');
    }
  }

  /// 按用户选择的连接方式准备网络：
  /// 校园网直连 / 教务 WEBVPN（wfw）/ 自建公网通道。
  Future<void> _applyChannel(String xh) async {
    final cas = ref.read(casAuthProvider);
    final tunnel = ref.read(campusTunnelProvider);
    final client = ref.read(jwClientProvider);
    if (xh.isNotEmpty) tunnel.setFallbackXh(xh);
    final ch = _channel;
    if (ch == null) throw AuthException('请先选择连接方式');
    switch (ch) {
      case LoginChannel.direct:
        // 每次提交前复核一次；刚刚探测过（60s 内）且可用时不再重复等 1.8s
        final p = _probe[LoginChannel.direct];
        final fresh =
            _probeAt != null &&
            DateTime.now().difference(_probeAt!) < const Duration(seconds: 60);
        if (!(fresh && p?.ok == true) && !await tunnel.probeCampusNow()) {
          // 校园网直连不可用（多半是刚走出校园网、或在校园网边缘）：
          // 官方 WEBVPN 可用时直接接管，不要让用户退回去手选通道。
          if (_probe[LoginChannel.wfw]?.ok == true) {
            _channel = LoginChannel.wfw;
            _useWfw = true;
            cas.setWfwMode(true);
            cas.setProxyPort(null);
            client.clearProxy();
            await tunnel.stop();
            await WebViewProxy.clear();
            _networkReady = true;
            unawaited(_persistChannel(LoginChannel.wfw));
            AppLog.w('登录', '校园网直连不可用，已自动切换到教务 WEBVPN');
            if (mounted) {
              setState(() => _error = '校园网直连不可用，已自动切换到「教务 WEBVPN」');
            }
            return;
          }
          // 云端日志里出现过这条：用户被迫手动重选通道
          AppLog.w('登录', '登录失败：校园网直连不可用，请切换连接方式');
          throw AuthException('校园网直连不可用，请切换连接方式');
        }
        _useWfw = false;
        cas.setWfwMode(false);
        cas.setProxyPort(null);
        client.clearProxy();
        // 校园网直连不需要隧道：把可能已经跑起来的隧道停掉，省流量与电量
        await tunnel.stop();
        await client.disableWfw();
        await WebViewProxy.clear();
        _networkReady = true;
        AppLog.d('登录', '通道选择：校园网直连');
      case LoginChannel.wfw:
        // 校园网内网关不代理教务，选了也登不上：直接引导换直连。
        // 移动数据下必然不在校园网，省掉这次注定超时的 1.8s 探测。
        if (!await NetworkInfo.isCellularOnly() &&
            await tunnel.probeCampusNow()) {
          throw AuthException('校园网内请使用「校园网直连」，教务 WEBVPN 仅在校园网外可用');
        }
        _useWfw = true;
        cas.setWfwMode(true);
        cas.setProxyPort(null);
        client.clearProxy();
        // 官方通道全程走 wfw 反代，不再保留本地隧道（两条通道不并存）
        await tunnel.stop();
        await WebViewProxy.clear();
        _networkReady = true;
        AppLog.d('登录', '通道选择：教务 WEBVPN');
      case LoginChannel.tunnel:
        _useWfw = false;
        cas.setWfwMode(false);
        await client.disableWfw();
        await _configureTunnel(xh);
        _networkReady = true;
    }
  }

  /// 自建公网通道（兜底）：官方通道失败时才走，含准入校验。
  Future<void> _configureTunnel(String xh) async {
    final tunnel = ref.read(campusTunnelProvider);
    if (xh.isNotEmpty) tunnel.setFallbackXh(xh);
    final sw = Stopwatch()..start();
    try {
      final used = await tunnel.adapt(
        ref.read(jwClientProvider),
        xh: xh,
        warm: false,
      );
      final port = tunnel.port;
      if (used) {
        // 只截取学号做一次轻量准入校验：不传账号密码、不建完整登录态，
        // 服务端按学号返回放行结果。网络异常时不拦，交给后续真实请求判断。
        final authXh = xh.trim().isNotEmpty
            ? xh.trim()
            : ref.read(sessionProvider).savedUsername.trim();
        if (authXh.isNotEmpty) {
          try {
            await UsageTracker.checkAllowed(authXh);
          } on AccessDeniedException catch (e) {
            // 校内探测偶发失败会误建通道：先现场复核直连，确实在校内就放行
            if (e.code == 'not_allowed' && await tunnel.probeCampusNow()) {
              AppLog.w('登录', '准入拒绝但校内直连可达，按校园网放行');
            } else {
              throw AuthException(e.message);
            }
          } on DioException catch (e) {
            // 校验接口不可达时不拦登录，交给后续真实请求判断
            AppLog.w('登录', '准入校验跳过：${AppLog.brief(e)}');
          } catch (e) {
            AppLog.w('登录', '准入校验跳过：${AppLog.brief(e)}');
          }
        }
        if (port != null) {
          ref.read(casAuthProvider).setProxyPort(port, force: true);
        }
      }
      _networkReady = true;
      AppLog.d('登录', '自建通道就绪 ${sw.elapsedMilliseconds}ms（隧道=$used）');
    } on AccessDeniedException catch (e) {
      throw AuthException(e.message);
    } on AuthException {
      // 业务错误（未授权/换绑）原样上抛，不能被下面统一改写成“网络失败”
      rethrow;
    } catch (e) {
      AppLog.e('登录', '自建通道准备失败：${AppLog.brief(e)}');
      throw AuthException(_tunnelError(e));
    }
  }

  /// 认证登录页直连失败时补建通道再重试一次。
  Future<void> _ensurePrepare(CasAuthApi cas) async {
    if (cas.prepared) return;
    try {
      await cas.prepare();
    } on DioException catch (e) {
      if (!_isNetwork(e)) rethrow;
      AppLog.w('登录', '认证页直连失败，启用校外通道后重试：${e.message}');
      final xh = _userCtrl.text.trim();
      final tunnel = ref.read(campusTunnelProvider);
      if (xh.isNotEmpty) tunnel.setFallbackXh(xh);
      final port = await tunnel.ensureStarted();
      await WebViewProxy.set(port);
      ref.read(jwClientProvider).setProxyPort(port);
      cas.setProxyPort(port);
      _networkReady = true;
      await cas.prepare();
    }
  }

  /// 拉取/刷新图形码。学校图形码是图片（字母+数字混排），
  /// 只在 CAS 判定需要时出现；加载失败要明确提示，不能让用户对着空框猜。
  Future<void> _loadCaptcha() async {
    final cas = ref.read(casAuthProvider);
    if (mounted) {
      setState(() {
        _captchaLoading = true;
        _captchaError = null;
        _codeCtrl.clear();
      });
    }
    try {
      if (!cas.prepared) await _ensurePrepare(cas);
      final bytes = await cas.captchaImage();
      if (!mounted) return;
      setState(() {
        _captchaBytes = bytes;
        _captchaLoading = false;
      });
    } catch (e) {
      AppLog.w('登录', '图形码加载失败：${AppLog.brief(e)}');
      if (!mounted) return;
      setState(() {
        _captchaLoading = false;
        _captchaBytes = null;
        _captchaError = '点此重试';
      });
    }
  }

  Future<void> _submit() async {
    if (_busy) return;
    if (_needMfa) {
      await _verifyMfa();
      return;
    }
    final username = _userCtrl.text.trim();
    final password = _pwdCtrl.text;
    if (username.isEmpty) {
      setState(() => _error = '请输入学号');
      return;
    }
    if (password.isEmpty) {
      setState(() => _error = '请输入密码');
      return;
    }
    if (_needCaptcha && _codeCtrl.text.trim().isEmpty) {
      setState(() => _error = '请输入验证码');
      return;
    }
    // 连接方式必须由用户确认：不同网络环境下走错通道会直接登录失败
    if (_channel == null) {
      _error = '请先选择连接方式';
      unawaited(_pickChannel());
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });

    final cas = ref.read(casAuthProvider);
    try {
      // 换了学号才清认证会话：同一设备同一账号保留「已信任」Cookie
      final savedUser = ref.read(sessionProvider).savedUsername;
      if (savedUser.isNotEmpty && savedUser != username) {
        await cas.clearCookies();
      }
      final sw = Stopwatch()..start();
      // 先把通道定下来再拉认证页：隧道未就绪时并发拉取必然失败重试，
      // 反而在高延迟链路上多开几条连接（日志里五条并发、21 秒才就绪）。
      Object? netError;
      await (_networkReady ? Future<void>.value() : _applyChannel(username))
          .catchError((Object e) {
            netError = e;
          });
      if (netError != null) throw netError!;
      await _ensurePrepare(cas);
      AppLog.d('登录', '通道+认证页就绪 ${sw.elapsedMilliseconds}ms');
      // 与网页端一致：每次提交前都重新检查是否要验证码。
      // 密码错几次后服务端会突然要求图形码，缓存「2 分钟内查过」会漏掉这一步。
      if (!_needCaptcha) {
        var need = false;
        try {
          need = await cas.checkNeedCaptcha(username);
        } catch (e) {
          AppLog.d('登录', '验证码检查失败（忽略）：${AppLog.brief(e)}');
        }
        if (need) {
          if (mounted) {
            setState(() {
              _needCaptcha = true;
              _busy = false;
              _error = '该设备首次登录需要验证码，请填写后重试';
            });
          }
          await _loadCaptcha();
          if (mounted) _codeFocus.requestFocus();
          return;
        }
        // 服务端已不再要求验证码（设备已被信任）：收起验证码输入
        if (!need && _needCaptcha && mounted) {
          setState(() {
            _needCaptcha = false;
            _captchaBytes = null;
            _codeCtrl.clear();
          });
          AppLog.d('登录', '服务端已信任此设备，无需验证码');
        }
      }

      final swLogin = Stopwatch()..start();
      var cookies = await cas.login(
        username: username,
        password: password,
        captcha: _needCaptcha ? _codeCtrl.text.trim() : '',
      );
      AppLog.d('登录', '密码校验 ${swLogin.elapsedMilliseconds}ms');
      if (_useWfw) {
        try {
          await ref.read(sessionProvider.notifier).loginWithWfw(cookies);
          AppLog.d('登录', '官方通道登录成功，总耗时 ${sw.elapsedMilliseconds}ms');
        } on MfaRequiredException {
          rethrow; // 多因子是正常分支，不触发兜底
        } on AuthException catch (e) {
          // 官方通道建不起教务会话 → 自建公网通道兜底重试一次
          if (_triedTunnel) rethrow;
          _triedTunnel = true;
          AppLog.w('登录', '官方通道失败，切换自建通道兜底：${e.message}');
          if (!mounted) rethrow;
          showInkNotice(
            context,
            '官方通道不可用，正在切换自建通道重试',
            title: '通道切换',
            tone: InkTone.warning,
          );
          _useWfw = false;
          cas.setWfwMode(false);
          await cas.clearCookies();
          await _configureTunnel(username);
          cookies = await cas.login(
            username: username,
            password: password,
            captcha: _needCaptcha ? _codeCtrl.text.trim() : '',
          );
          await ref.read(sessionProvider.notifier).loginWithSso(cookies);
          AppLog.d('登录', '自建通道兜底登录成功，总耗时 ${sw.elapsedMilliseconds}ms');
        }
      } else {
        await ref.read(sessionProvider.notifier).loginWithSso(cookies);
        AppLog.d('登录', '原生统一身份认证登录成功，总耗时 ${sw.elapsedMilliseconds}ms');
      }
      // 用户开启了「自动登录」时才把凭据写入系统加密存储
      if (ref.read(settingsProvider).autoLogin) {
        await AutoLoginVault.save(username, password);
        AppLog.d('登录', '自动登录凭据已加密保存');
      }
      if (!mounted) return;
      if (Navigator.of(context).canPop()) {
        Navigator.of(context).pop(true);
      }
    } on MfaRequiredException catch (e) {
      AppLog.w('登录', '账号密码通过，需要多因子验证：${e.userId}');
      if (!mounted) return;
      setState(() {
        _needMfa = true;
        _mfaType = e.defaultType;
        _mfaSent = false;
        _mfaCtrl.clear();
        _needCaptcha = false;
        _captchaBytes = null;
        _error = null;
      });
      showInkNotice(
        context,
        '账号密码已验证，请选择验证方式后获取验证码',
        title: '多因子验证',
        tone: InkTone.info,
      );
      // 不再自动发码：由用户选验证方式后手动点击「获取验证码」
    } on AuthException catch (e) {
      AppLog.w('登录', '登录失败：${e.message}');
      if (!mounted) return;
      if (_isNoPermission(e.message)) {
        _handleNoPermission();
        return;
      }
      setState(() => _error = e.message);
      if (_isCaptchaError(e.message)) {
        // CAS 临时要求图形码（新网络 / 密码错误多次）时补出图片，
        // 否则用户只看到一个输入框，根本不知道该输什么。
        setState(() => _needCaptcha = true);
        unawaited(_loadCaptcha());
      } else if (_needCaptcha) {
        unawaited(_loadCaptcha());
      }
    } catch (e) {
      AppLog.e('登录', '登录异常：${AppLog.brief(e)}');
      if (!mounted) return;
      final msg = _friendly(e);
      if (_isNoPermission(msg)) {
        _handleNoPermission();
        return;
      }
      setState(() => _error = msg);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 服务端拒绝：学号不在 APP 准入白名单（403 not_allowed）
  static bool _isNoPermission(String msg) =>
      msg.contains('白名单') ||
      msg.contains('公网通道') ||
      msg.contains('无权限') ||
      msg.contains('not_allowed');

  /// 图形码（图片验证码）相关失败：金智 CAS 的 captchaError 会原样返回
  /// 「图形码验证错误」，此时必须把输入框和图片一起亮出来。
  static bool _isCaptchaError(String msg) =>
      msg.contains('图形') ||
      msg.contains('验证码错误') ||
      msg.contains('验证码已失效') ||
      msg.toLowerCase().contains('captcha');

  /// 非白名单：自建页只提示失败，不弹学号窗口。
  /// 学号窗口只在认证网页里、没有任何其他拦截手段时才使用。
  void _handleNoPermission() {
    showInkNotice(
      context,
      '未开通公网通道，请使用校园网连接或联系管理员开通',
      title: '无权限登录',
      tone: InkTone.danger,
    );
  }

  /// 发送多因子验证码（企业微信 / 短信）
  Future<void> _sendMfaCode() async {
    if (_mfaSending) return;
    setState(() {
      _mfaSending = true;
      _error = null;
    });
    try {
      final msg = await ref.read(casAuthProvider).sendMfaCode(_mfaType);
      if (!mounted) return;
      setState(() => _mfaSent = true);
      showInkNotice(context, msg, title: '多因子验证', tone: InkTone.info);
    } on AuthException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      AppLog.e('登录', '发送验证码失败：${AppLog.brief(e)}');
      if (mounted) setState(() => _error = '验证码发送失败，请检查网络后重试');
    } finally {
      if (mounted) setState(() => _mfaSending = false);
    }
  }

  /// 提交多因子验证码并完成登录
  Future<void> _verifyMfa() async {
    if (!_mfaSent) {
      setState(() => _error = '请先选择验证方式并点击「获取验证码」');
      return;
    }
    final code = _mfaCtrl.text.trim();
    if (code.isEmpty) {
      setState(() => _error = '请输入验证码');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final cas = ref.read(casAuthProvider);
      final cookies = await cas.submitMfa(code);
      // 多因子是登录的另一条出口：官方通道下同样要走 wfw 回填，否则 Cookie 会落到 jw 域
      if (_useWfw) {
        await ref.read(sessionProvider.notifier).loginWithWfw(cookies);
        AppLog.d('登录', '多因子验证登录成功（官方通道）');
      } else {
        await ref.read(sessionProvider.notifier).loginWithSso(cookies);
        AppLog.d('登录', '多因子验证登录成功');
      }
      if (!mounted) return;
      // 多因子也是完整登录：开启自动登录时同样保存凭据，
      // 否则这类账号永远无法自动续期，每次都要手填密码。
      if (ref.read(settingsProvider).autoLogin) {
        final user = _userCtrl.text.trim();
        final pwd = _pwdCtrl.text;
        if (user.isNotEmpty && pwd.isNotEmpty) {
          await AutoLoginVault.save(user, pwd);
          AppLog.d('登录', '自动登录凭据已加密保存（多因子）');
        }
      }
      if (!mounted) return;
      if (Navigator.of(context).canPop()) {
        Navigator.of(context).pop(true);
      }
    } on AuthException catch (e) {
      AppLog.w('登录', '多因子验证失败：${e.message}');
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      AppLog.e('登录', '多因子验证异常：${AppLog.brief(e)}');
      if (mounted) setState(() => _error = _friendly(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  static bool _isNetwork(DioException e) {
    return e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.receiveTimeout ||
        e.type == DioExceptionType.sendTimeout ||
        (e.type == DioExceptionType.unknown && e.error is SocketException);
  }

  /// 通道设备认证失败时给可读文案（409 换绑 / 403 白名单）
  String _tunnelError(Object e) {
    if (e is DioException) {
      final status = e.response?.statusCode;
      final body = e.response?.data;
      final code = body is Map ? '${body['error'] ?? ''}' : '';
      if (code == 'device_mismatch' || status == 409) {
        return '该学号已绑定其他设备，请先在网页登录或联系管理员重置';
      }
      if (code == 'not_allowed' || status == 403) {
        return '认证失败，请使用校园网登录或联系管理员';
      }
      if (_isNetwork(e)) return '网络连接失败，请检查网络后重试';
      if (status != null) return '登录通道异常（$status），请稍后重试';
    }
    return '网络连接失败，请检查网络后重试';
  }

  String _friendly(Object e) {
    if (e is AuthException) return e.message;
    if (e is AccessDeniedException) return e.message;
    if (e is DioException) return _tunnelError(e);
    return '登录失败，请稍后重试';
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 用户去系统设置切完网络再回来时，立即复核一次，不等 3 秒轮询。
    if (state == AppLifecycleState.resumed) {
      unawaited(_checkNetworkChange(force: true));
    }
  }

  @override
  void dispose() {
    _netWatch?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _entrance.dispose();
    _userCtrl.dispose();
    _pwdCtrl.dispose();
    _codeCtrl.dispose();
    _mfaCtrl.dispose();
    _codeFocus.dispose();
    _probeTick.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final entrance = CurvedAnimation(
      parent: _entrance,
      curve: InkMotion.standard,
    );
    if (!_bannerClosed) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final box = _bannerKey.currentContext?.findRenderObject() as RenderBox?;
        if (box == null) return;
        final h = box.size.height;
        if ((h - _bannerHeight).abs() > 0.5) {
          setState(() => _bannerHeight = h);
        }
      });
    }
    // 登录页固定纸面底色，不随壁纸 / 主题图片变化，保证表单可读。
    return Scaffold(
      backgroundColor: Theme.of(context).colorScheme.surface,
      body: SafeArea(
        child: Column(
          children: [
            // 隐私说明固定在顶部，为主体让出垂直居中的空间。
            if (!_bannerClosed) ...[
              SizedBox(height: _bannerHeight),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  InkSpacing.xxl,
                  InkSpacing.s,
                  InkSpacing.xxl,
                  0,
                ),
                child: FadeTransition(
                  opacity: entrance,
                  child: KeyedSubtree(key: _bannerKey, child: _campusBanner()),
                ),
              ),
            ],
            Expanded(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(
                    horizontal: InkSpacing.xxl,
                    vertical: InkSpacing.l,
                  ),
                  child: FadeTransition(
                    opacity: entrance,
                    child: SlideTransition(
                      position: Tween(
                        begin: const Offset(0, 0.02),
                        end: Offset.zero,
                      ).animate(entrance),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Center(child: _brandMark()),
                          const SizedBox(height: InkSpacing.l),
                          Text(
                            '海畔',
                            textAlign: TextAlign.center,
                            style: context.tsDisplay,
                          ),
                          const SizedBox(height: InkSpacing.xxxl),
                          _formCard(),
                          if (widget.showGuestButton) ...[
                            const SizedBox(height: InkSpacing.s),
                            OutlinedButton(
                              onPressed: () => ref
                                  .read(sessionProvider.notifier)
                                  .enterGuest(),
                              child: const Text('以游客身份浏览'),
                            ),
                          ],
                          const SizedBox(height: InkSpacing.l),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 品牌插画：浅色/深色各一张透明底稿，深色不垫底色。
  Widget _brandMark() {
    const art = 96.0;
    return Image.asset(
      context.isDark
          ? 'assets/brand_login_dark.png'
          : 'assets/brand_login_light.png',
      width: art,
      height: art,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.medium,
    );
  }

  /// 多因子验证方式：圆角卡片二选一
  Widget _mfaChoice(String value, String label, IconData icon) {
    final scheme = Theme.of(context).colorScheme;
    final selected = _mfaType == value;
    final disabled = _mfaSending || _busy;
    return InkWell(
      borderRadius: BorderRadius.circular(InkRadius.control),
      onTap: disabled
          ? null
          : () => setState(() {
              // 只切换方式，验证码由用户主动点击发送
              _mfaType = value;
              _mfaSent = false;
              _error = null;
            }),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
        padding: const EdgeInsets.symmetric(
          vertical: InkSpacing.s,
          horizontal: InkSpacing.m,
        ),
        decoration: BoxDecoration(
          color: selected
              ? scheme.primaryContainer
              : scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(InkRadius.control),
          border: Border.all(
            color: selected ? scheme.primary : scheme.outlineVariant,
            width: selected ? 1.4 : 1,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              icon,
              size: 16,
              color: selected
                  ? scheme.onPrimaryContainer
                  : scheme.onSurfaceVariant,
            ),
            const SizedBox(width: InkSpacing.xs),
            Text(
              label,
              style: context.tsBodyStrong.copyWith(
                color: selected
                    ? scheme.onPrimaryContainer
                    : scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 连接方式选择入口：一行摘要（当前通道 + 连通性），点击弹窗切换
  Widget _channelSelector() {
    final cs = Theme.of(context).colorScheme;
    final ch = _channel;
    final p = ch == null ? null : _probe[ch];
    final warn = inkToneColor(context, InkTone.warning);
    return InkWell(
      borderRadius: BorderRadius.circular(InkRadius.control),
      onTap: _busy ? null : _pickChannel,
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: InkSpacing.m,
          vertical: InkSpacing.s + 2,
        ),
        decoration: BoxDecoration(
          color: cs.surfaceContainerHighest.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(InkRadius.control),
          border: Border.all(
            color: ch == null
                ? warn.withValues(alpha: 0.55)
                : cs.outlineVariant,
          ),
        ),
        child: Row(
          children: [
            Icon(AppIcons.bolt, size: 16, color: cs.onSurfaceVariant),
            const SizedBox(width: InkSpacing.s),
            Text('连接方式', style: context.tsSecondary),
            const Spacer(),
            if (ch == null)
              Text('请选择', style: context.tsBodyStrong.copyWith(color: warn))
            else ...[
              _statusDot(p?.ok),
              const SizedBox(width: 6),
              Text(ch.label, style: context.tsBodyStrong),
              if (p?.ok != null) ...[
                const SizedBox(width: 6),
                Text(
                  _probeText(p),
                  style: context.tsCaption.copyWith(
                    color: _probeColor(p),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ],
            const SizedBox(width: InkSpacing.xs),
            Icon(AppIcons.chevronRight, size: 18, color: cs.onSurfaceVariant),
          ],
        ),
      ),
    );
  }

  /// 连通性状态点：绿色可用 / 红色不可用 / 灰色检测中
  Widget _statusDot(bool? ok) {
    final cs = Theme.of(context).colorScheme;
    final color = ok == null
        ? cs.outline
        : (ok ? context.ink.success : context.ink.danger);
    return Container(
      width: 8,
      height: 8,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }

  /// 延迟分级配色：快=绿、一般=琥珀、慢=红
  Color _latencyColor(int ms) {
    if (ms <= 200) return context.ink.success;
    if (ms <= 600) return inkToneColor(context, InkTone.warning);
    return context.ink.danger;
  }

  /// 连通性文案：能连通只显示延迟，连不上显示“不可用”
  String _probeText(_Probe? p) {
    if (p == null || p.ok == null) return '检测中…';
    if (p.ok == false) return '不可用';
    return '${p.ms}ms';
  }

  Color _probeColor(_Probe? p) {
    if (p == null || p.ok == null) {
      return Theme.of(context).colorScheme.onSurfaceVariant;
    }
    if (p.ok == false) return context.ink.danger;
    return _latencyColor(p.ms ?? 99999);
  }

  /// 弹窗选择连接方式：三选一，选择后立即生效并可登录
  Future<void> _pickChannel() async {
    if (_busy) return;
    // 结果超过 10 秒就重新探测；否则直接展示上一轮结果，避免每次都转圈
    final stale =
        _probeAt == null ||
        DateTime.now().difference(_probeAt!) > const Duration(seconds: 10);
    if (stale) unawaited(_probeChannels(force: true));
    await showFitSheet<void>(
      context: context,
      title: '选择连接方式',
      builder: (_) => ValueListenableBuilder<int>(
        valueListenable: _probeTick,
        builder: (_, _, _) => Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpace.xl,
            AppSpace.sm,
            AppSpace.xl,
            AppSpace.lg,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final c in LoginChannel.values) _channelSheetRow(c),
              const SizedBox(height: AppSpace.sm),
              TextButton.icon(
                onPressed: _probing ? null : () => _forceReprobe(),
                icon: _probing
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(AppIcons.refresh, size: 18),
                label: Text(_probing ? '检测中…' : '重新检测'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 与课表详情一致的行式布局：左侧通道说明，右侧连通性与选中态。
  Widget _channelSheetRow(LoginChannel c) {
    final cs = Theme.of(context).colorScheme;
    final p = _probe[c];
    final selected = _channel == c;
    return Column(
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(InkRadius.control),
          onTap: () {
            // 已探测为不可用的通道直接拦下，避免白输账号密码 / 验证码
            if (p?.ok == false) {
              showInkNotice(
                context,
                '${p?.note ?? '当前不可用'}，请选择其他连接方式',
                title: c.label,
                tone: InkTone.warning,
              );
              return;
            }
            _setChannel(c);
            Navigator.pop(context);
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpace.md),
            child: Row(
              children: [
                _statusDot(p?.ok),
                const SizedBox(width: AppSpace.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(c.label, style: context.tsBodyStrong),
                      const SizedBox(height: 2),
                      Text(c.hint, style: context.tsSecondary),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpace.md),
                Text(
                  _probeText(p),
                  style: context.tsCaption.copyWith(
                    color: _probeColor(p),
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: AppSpace.xs),
                Icon(
                  selected ? AppIcons.success : AppIcons.chevronRight,
                  size: 16,
                  color: selected ? cs.primary : cs.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
        if (c != LoginChannel.values.last)
          Divider(
            height: 1,
            thickness: 0.6,
            color: cs.outlineVariant.withValues(alpha: 0.6),
          ),
      ],
    );
  }

  /// 隐私说明横幅：可关闭，只在本次登录页展示，不打断操作。
  Widget _campusBanner() {
    return InkCard(
      tone: InkTone.info,
      padding: const EdgeInsets.fromLTRB(
        InkSpacing.m,
        InkSpacing.xs,
        InkSpacing.xs,
        InkSpacing.xs,
      ),
      child: Row(
        children: [
          Icon(
            AppIcons.shield,
            size: 16,
            color: inkToneColor(context, InkTone.info),
          ),
          const SizedBox(width: InkSpacing.s),
          Expanded(
            child: Text(
              '本软件不会获取和上传用户的任何敏感信息，'
              '数据均由APP从教务系统获取并缓存到本地',
              style: context.tsSecondary,
            ),
          ),
          IconButton(
            onPressed: () => setState(() => _bannerClosed = true),
            icon: const Icon(AppIcons.close, size: 16),
            visualDensity: VisualDensity.compact,
            tooltip: '关闭',
          ),
        ],
      ),
    );
  }

  Widget _formCard() {
    return InkCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              InkIconBadge(icon: AppIcons.shield, tone: InkTone.info),
              const SizedBox(width: InkSpacing.m),
              Expanded(child: Text('统一身份认证', style: context.tsBodyStrong)),
            ],
          ),
          const SizedBox(height: InkSpacing.m),
          _channelSelector(),
          const SizedBox(height: InkSpacing.m),
          TextField(
            controller: _userCtrl,
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.next,
            autofillHints: const [AutofillHints.username],
            decoration: const InputDecoration(
              labelText: '学号',
              prefixIcon: Icon(Icons.person_outline_rounded),
            ),
            onEditingComplete: () => FocusScope.of(context).nextFocus(),
            onTapOutside: (_) {
              FocusScope.of(context).unfocus();
            },
          ),
          const SizedBox(height: InkSpacing.m),
          TextField(
            controller: _pwdCtrl,
            obscureText: _obscure,
            textInputAction: _needCaptcha
                ? TextInputAction.next
                : TextInputAction.done,
            autofillHints: const [AutofillHints.password],
            decoration: InputDecoration(
              labelText: '密码',
              prefixIcon: const Icon(Icons.lock_outline_rounded),
              suffixIcon: IconButton(
                tooltip: _obscure ? '显示密码' : '隐藏密码',
                icon: Icon(
                  _obscure
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                ),
                onPressed: () => setState(() => _obscure = !_obscure),
              ),
            ),
            onSubmitted: (_) {
              if (_needCaptcha) {
                _codeFocus.requestFocus();
              } else {
                _submit();
              }
            },
          ),
          if (_needMfa) ...[
            const SizedBox(height: InkSpacing.m),
            // 验证方式：圆角卡片式二选一，选中项高亮描边
            Row(
              children: [
                Expanded(child: _mfaChoice('4', '企业微信', AppIcons.wechat)),
                const SizedBox(width: InkSpacing.s),
                Expanded(child: _mfaChoice('3', '短信', AppIcons.sms)),
              ],
            ),
            const SizedBox(height: InkSpacing.m),
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: TextField(
                    controller: _mfaCtrl,
                    keyboardType: TextInputType.number,
                    textInputAction: TextInputAction.done,
                    maxLength: 8,
                    decoration: const InputDecoration(
                      labelText: '验证码',
                      counterText: '',
                    ),
                    onSubmitted: (_) => _verifyMfa(),
                  ),
                ),
                const SizedBox(width: InkSpacing.m),
                SizedBox(
                  width: 104,
                  height: 52,
                  child: OutlinedButton(
                    onPressed: (_mfaSending || _busy)
                        ? null
                        : () => _sendMfaCode(),
                    child: _mfaSending
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Text(
                            _mfaSent ? '重新发送' : '获取验证码',
                            style: const TextStyle(fontSize: 12.5),
                          ),
                  ),
                ),
              ],
            ),
          ],
          if (_needCaptcha) ...[
            const SizedBox(height: InkSpacing.m),
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: TextField(
                    controller: _codeCtrl,
                    focusNode: _codeFocus,
                    // 学校图形码是「字母 + 数字」混排（实测如 T6yX），
                    // 用数字键盘会根本打不出字母，只能一直报「图形码验证错误」。
                    keyboardType: TextInputType.visiblePassword,
                    autocorrect: false,
                    enableSuggestions: false,
                    textCapitalization: TextCapitalization.none,
                    textInputAction: TextInputAction.done,
                    maxLength: 8,
                    inputFormatters: [
                      FilteringTextInputFormatter.allow(RegExp(r'[0-9a-zA-Z]')),
                    ],
                    decoration: const InputDecoration(
                      labelText: '验证码',
                      counterText: '',
                    ),
                    onSubmitted: (_) => _submit(),
                  ),
                ),
                const SizedBox(width: InkSpacing.m),
                _captchaBox(),
              ],
            ),
          ],
          const SizedBox(height: InkSpacing.l),
          FilledButton(
            onPressed: (_busy || _channel == null) ? null : _submit,
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(48),
            ),
            child: _busy
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(_needMfa ? '验证并登录' : '登录'),
          ),
        ],
      ),
    );
  }

  Widget _captchaBox() {
    final empty = _captchaBytes == null || _captchaBytes!.isEmpty;
    return GestureDetector(
      onTap: _captchaLoading ? null : _loadCaptcha,
      child: Container(
        width: 104,
        height: 52,
        clipBehavior: Clip.antiAlias,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: context.ink.cardFill,
          borderRadius: BorderRadius.circular(InkRadius.control),
          border: Border.all(color: context.ink.hairline),
        ),
        child: empty
            ? (_captchaLoading
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(
                      _captchaError ?? '点击获取',
                      style: context.tsCaption,
                    ))
            : Image.memory(
                _captchaBytes!,
                fit: BoxFit.contain,
                gaplessPlayback: true,
                // 极少数情况下 CAS 返回的不是图片（会话失效时是 HTML），
                // 这里兜底成可点击重试，而不是留一块空白。
                errorBuilder: (_, _, _) => Text(
                  '点此重试',
                  style: context.tsCaption,
                ),
              ),
      ),
    );
  }
}
