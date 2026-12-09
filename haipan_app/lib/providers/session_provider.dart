import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/auth_api.dart';
import '../api/cas_auth.dart';
import '../api/jw_client.dart';
import '../api/jw_apis.dart';
import '../api/jw_endpoints.dart';
import '../api/usage_api.dart';
import '../models/models.dart';
import '../util/account_data_cleaner.dart';
import '../util/app_log.dart';
import '../util/auto_login.dart';
import '../util/campus_tunnel.dart';
import '../util/lesson_notifier.dart';
import '../util/network_info.dart';
import '../util/term_utils.dart';
import '../util/webview_proxy.dart';
import 'data_providers.dart';
import 'settings_provider.dart';

enum SessionStatus { unknown, loggedIn, loggedOut }

/// 静默续期结果：界面据此决定是直接恢复，还是回落到登录页补齐验证。
enum RenewOutcome { success, needCaptcha, needMfa, noCredentials, failed }

class SessionState {
  final SessionStatus status;
  final StudentInfo student;
  final String savedUsername;
  final bool guest; // 未登录进入浏览（游客模式）
  final bool stayHome; // 会话失效但暂留主页面（不弹登录页，仅提示）

  const SessionState({
    this.status = SessionStatus.unknown,
    this.student = const StudentInfo(),
    this.savedUsername = '',
    this.guest = false,
    this.stayHome = false,
  });

  /// 是否处于"可在应用内浏览"的未登录态（游客 / 会话失效暂留主页）
  bool get browsing => guest || stayHome;

  SessionState copyWith({
    SessionStatus? status,
    StudentInfo? student,
    String? savedUsername,
    bool? guest,
    bool? stayHome,
  }) => SessionState(
    status: status ?? this.status,
    student: student ?? this.student,
    savedUsername: savedUsername ?? this.savedUsername,
    guest: guest ?? this.guest,
    stayHome: stayHome ?? this.stayHome,
  );
}

/// 会话失效提醒信号：SessionNotifier 每次失效自增，main 监听后弹出提示
final sessionExpiredSignalProvider = StateProvider<int>((ref) => 0);

/// 用户点过「稍后」后记住，避免每次打开 App 都重复提醒；
/// 成功登录后清除，下一次新的失效仍会提示。
const String kSessionExpiredAck = 'jw.session_expired_ack';

/// 会话：启动时用历史 Cookie 探测登录态；登录成功后拉课表拿学籍信息
class SessionNotifier extends Notifier<SessionState> {
  static const _kStudent = 'jw.student';
  static const _kUsername = 'jw.username';
  static const _kLoggedOut = 'jw.logged_out';

  /// 上次 SSO 登录成功标记：下次冷启动会话过期时，静默打开认证页续期
  static const _kAutoSso = 'jw.auto_sso';

  /// 保持在线心跳：定期回访教务页面刷新会话活跃度，延长空闲超时
  Timer? _heartbeat;

  @override
  SessionState build() {
    final client = ref.watch(jwClientProvider);
    client.onSessionExpired = () {
      if (state.status != SessionStatus.loggedIn) return;
      // 业务请求撞到登录页时先在后台自愈（换通道 / 静默续期），
      // 只有两条通道都失效才置为「暂留主页」并提示用户续期。
      unawaited(_recoverAfterExpired());
    };
    ref.onDispose(() {
      client.onSessionExpired = null;
      _heartbeat?.cancel();
    });
    _startHeartbeat();
    _restore();
    return const SessionState();
  }

  /// 每隔 5 分钟在已登录时刷新一次会话，尽量延续服务端活跃态。
  /// 退到后台就停表（息屏不发请求），回前台再补一次。
  void _startHeartbeat() {
    _heartbeat?.cancel();
    _heartbeat = Timer.periodic(const Duration(minutes: 5), (_) => _tick());
    _lifecycle?.dispose();
    _lifecycle = AppLifecycleListener(
      onPause: () => _heartbeat?.cancel(),
      onResume: () {
        _startHeartbeat();
        unawaited(_tick());
      },
    );
  }

  AppLifecycleListener? _lifecycle;

  /// 会话恢复进行中的 Future：多个请求同时撞到登录页时只跑一次。
  Future<bool>? _recovering;

  Future<void> _tick() async {
    if (state.status != SessionStatus.loggedIn) return;
    try {
      final client = ref.read(jwClientProvider);
      if (await client.probeLoggedIn()) return;
      // 心跳发现会话失效：先自愈，避免用户回到 App 只看到续期弹窗
      await _recoverAfterExpired();
    } catch (_) {
      // 网络波动忽略，不打断在线状态
    }
  }

  /// 会话失效后的自愈入口：先尝试恢复，失败才提示用户续期。
  Future<void> _recoverAfterExpired() async {
    if (state.status != SessionStatus.loggedIn) return;
    var ok = false;
    try {
      ok = await _recoverSession();
    } catch (e) {
      AppLog.w('会话', '会话自愈异常：$e');
    }
    if (ok) {
      _netFailStreak = 0;
      AppLog.d('会话', '会话已自动恢复，无需用户重新登录');
      return;
    }
    if (state.status != SessionStatus.loggedIn) return;
    // 探测本身因超时/网关 5xx 失败时，先别急着判「登录过期」：
    // 这时弹续期只会把用户赶去走多因子，而网络恢复后心跳多半能自己接上。
    if (!await _expiredConfirmed()) return;
    AppLog.w('会话', '两条通道的会话都已失效，保留主页面并提示续期');
    state = state.copyWith(status: SessionStatus.loggedOut, stayHome: true);
    ref.read(sessionExpiredSignalProvider.notifier).state++;
  }

  /// 会话探测连续因网络异常失败的次数（判定「过期」前的容忍窗口）
  int _netFailStreak = 0;

  /// 连接层发现「教务根本连不上」时的入口（例如刚走出校园网）。
  ///
  /// 业务请求遇到 connectionError 不会走 onSessionExpired，界面只会显示
  /// 「加载失败」，用户不知道要换通道。这里统一转成一次自愈：
  /// 能复用别的通道就静默恢复，不能就提示改用 WEBVPN。
  DateTime? _lastChannelIssueAt;

  Future<void> handleChannelUnavailable() async {
    final at = _lastChannelIssueAt;
    if (at != null &&
        DateTime.now().difference(at) < const Duration(seconds: 30)) {
      return;
    }
    _lastChannelIssueAt = DateTime.now();
    await _recoverAfterExpired();
  }

  /// 是否确认「真的过期」。
  ///
  /// 探针失败可能是网关瞬时 5xx 或移动网络抖动（实测网关会偶发 502，
  /// 同一时刻业务请求仍能 200）。这类情况只累计次数，连续 3 次
  /// （心跳 5 分钟一轮，约 15 分钟）才认定过期，避免误弹「登录已过期」。
  /// 例外：移动数据下走的是校园直连时，教务 443 本来就不可达——
  /// 那是「需要换 WEBVPN」，不是网络抖动，必须立刻提示用户。
  Future<bool> _expiredConfirmed() async {
    final client = ref.read(jwClientProvider);
    if (!client.lastProbeNetworkError) {
      _netFailStreak = 0;
      return true;
    }
    if (!client.wfwMode) {
      var cellular = false;
      try {
        cellular = await NetworkInfo.isCellularOnly();
      } catch (_) {
        // 判断失败按抖动处理
      }
      if (cellular) {
        _netFailStreak = 0;
        return true;
      }
    }
    _netFailStreak += 1;
    AppLog.w('会话', '会话探测网络异常（连续 $_netFailStreak 次），暂不判定过期');
    return _netFailStreak >= 3;
  }

  /// 网络环境切换后的会话自愈。
  ///
  /// 校园网直连与教务 WEBVPN 的会话 Cookie 分别落在 jw / wfw 域，互不通用：
  /// 用户从校内走到校外（或反过来）时，原通道的会话会失效，但另一条通道
  /// 此前登录留下的会话往往仍然有效。因此按「当前通道 → 另一条通道 →
  /// 静默续期」的顺序尝试，尽量避免直接弹「登录已失效」打断用户。
  Future<bool> _recoverSession() {
    final running = _recovering;
    if (running != null) return running;
    final f = _doRecoverSession();
    _recovering = f;
    return f.whenComplete(() {
      if (identical(_recovering, f)) _recovering = null;
    });
  }

  Future<bool> _doRecoverSession() async {
    final client = ref.read(jwClientProvider);
    final tunnel = ref.read(campusTunnelProvider);
    final username = state.savedUsername;

    // 先判定身处哪种网络：校园网内直连最快，校外则优先学校官方 WEBVPN，
    // 两者都不可用时才建自建隧道（用户要求：先 WEBVPN，不行再隧道）。
    var campus = false;
    try {
      // 移动数据下不可能在校园网，省掉一次注定超时的 1.8s 探测
      campus =
          !await NetworkInfo.isCellularOnly() && await tunnel.probeCampusNow();
    } catch (e) {
      AppLog.d('会话', '校园网探测异常：$e');
    }

    if (!campus) {
      // 隧道已经跑起来且不是官方通道模式：先确认现有会话，能续上就不用切换
      if (tunnel.isRunning && !client.wfwMode) {
        try {
          if (await client.probeLoggedIn()) return true;
        } catch (_) {
          // 继续按 WEBVPN → 隧道的顺序恢复
        }
      }
      // 校外：当前已经挂在 WEBVPN 上时先确认会话是否还有效
      if (client.wfwMode) {
        try {
          if (await client.probeLoggedIn()) return true;
        } catch (_) {
          // 网络异常继续往下走
        }
        // 教务子会话过期、但网关门户仍然在线：重新走一遍门户跳转链，
        // 多数情况不需要用户再输密码或短信验证码就能换回会话。
        try {
          if (await client.reenterWfw()) {
            AppLog.d('会话', '官方通道重新入站成功，会话已恢复');
            _invalidateData();
            return true;
          }
          AppLog.w('会话', '官方通道重新入站后仍未登录，门户会话可能也已过期');
        } catch (e) {
          AppLog.w('会话', '官方通道重新入站异常：$e');
        }
      }
      // 另一条通道是校园直连：移动数据下教务 443 必然不可达，
      // 探一轮只会白等 6 秒超时，直接跳过。
      var skipOther = false;
      if (client.wfwMode) {
        try {
          skipOther = await NetworkInfo.isCellularOnly();
        } catch (_) {
          // 判断失败就照常探测
        }
        if (skipOther) {
          AppLog.d('会话', '移动数据下无法直连教务，跳过另一条通道探测');
        }
      }
      // 优先复用 WEBVPN 通道的既有会话（wfw 域的 Cookie 跨网络仍然有效）
      try {
        if (!skipOther && await client.switchToOtherChannelIfAlive()) {
          client.clearProxy();
          await tunnel.stop();
          await WebViewProxy.clear();
          await _syncLoginChannel();
          _invalidateData();
          AppLog.d('会话', '校外优先复用教务 WEBVPN 会话，保持在线');
          return true;
        }
        // WEBVPN 曾经登录过但会话已失效：这是需要修的问题，不能因为后面
        // 还有隧道兜底就静默略过——公网通道会在后续版本下线。
        final why = client.lastChannelProbeError ?? '';
        if (why != '目标通道没有会话') {
          AppLog.w('会话', '教务 WEBVPN 会话不可用（$why）');
        }
      } catch (e) {
        AppLog.w('会话', 'WEBVPN 会话探测失败：$e');
      }
      // 隧道要白名单：只有用户显式选过「公网通道」才建。
      // 其他用户校外一律走学校官方 WEBVPN，没有会话就回落到重新登录。
      if (tunnel.allowTunnel) {
        try {
          await tunnel.adapt(client, xh: username);
          if (await client.probeLoggedIn()) {
            await _syncLoginChannel();
            _invalidateData();
            // 兜底成功也要留痕：WEBVPN 走不通是根因，隧道只是临时替代
            AppLog.w('会话', 'WEBVPN 不可用，暂由公网通道兜底（该通道将下线）');
            return true;
          }
        } catch (e) {
          AppLog.w('会话', '切换公网通道失败：$e');
        }
      } else {
        AppLog.d('会话', '校外未开通公网通道，改用教务 WEBVPN 续期');
      }
      return _tryAutoRelogin(username);
    }

    // 校园网内：直连优先，同时把可能残留的隧道与官方通道模式清掉
    try {
      await tunnel.stop();
      client.clearProxy();
      await client.disableWfw();
      await WebViewProxy.clear();
      if (await client.probeLoggedIn()) {
        await _syncLoginChannel();
        _invalidateData();
        AppLog.d('会话', '已回到校园网，会话改走直连');
        return true;
      }
    } catch (e) {
      AppLog.w('会话', '会话切回直连失败：$e');
    }
    // 直连也不可用（教务故障等）：最后再看官方通道的会话
    try {
      if (await client.switchToOtherChannelIfAlive()) {
        await WebViewProxy.clear();
        await _syncLoginChannel();
        _invalidateData();
        AppLog.d('会话', '已复用另一条通道的会话，保持在线');
        return true;
      }
    } catch (e) {
      AppLog.w('会话', '另一条通道会话探测失败：$e');
    }
    // 两条通道都失效：用已保存的账号密码静默续期
    return _tryAutoRelogin(username);
  }

  /// 通道变化后同步登录页记住的连接方式，避免下次打开登录页显示的通道与实际不符。
  Future<void> _syncLoginChannel() async {
    final client = ref.read(jwClientProvider);
    final tunnel = ref.read(campusTunnelProvider);
    final name = client.wfwMode
        ? 'wfw'
        : (tunnel.isRunning ? 'tunnel' : 'direct');
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('login.channel', name);
    } catch (_) {
      // 同步失败不影响会话
    }
  }

  Future<void> _restore() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_kStudent);
    final username = prefs.getString(_kUsername) ?? '';
    // 主动退出登录过的账号：保留学号用于登录页回填，但冷启动不得凭
    // 缓存学号直接进主页（否则退出后重启又显示在线并弹「登录失效」）。
    if (prefs.getBool(_kLoggedOut) ?? false) {
      AppLog.d('会话', '上次已主动退出登录，冷启动进入登录页');
      LessonNotifier.setSessionActive(false);
      state = SessionState(
        status: SessionStatus.loggedOut,
        savedUsername: username,
      );
      return;
    }
    final cachedStudent = saved != null
        ? StudentInfo.fromJson(jsonDecode(saved) as Map<String, dynamic>)
        : StudentInfo(xh: username);

    // 缓存优先：本地有登录记录时立即进入主页（页面先读离线缓存展示），
    // 通道握手与在线探测放到后台进行。成功则全程无感；握手失败/会话失效
    // 再保留主页面并弹一次续期提示，不再让用户盯着启动页等网络。
    if (saved != null || username.isNotEmpty) {
      AppLog.d('会话', '缓存优先进入主页 学号=$username');
      LessonNotifier.setSessionActive(true);
      state = SessionState(
        status: SessionStatus.loggedIn,
        student: cachedStudent,
        savedUsername: username,
      );
      if (username.isNotEmpty) UsageTracker.reportLogin(username);
      unawaited(_probeInBackground(username));
      return;
    }

    // 无本地登录记录：先按未登录进入界面，通道探测放后台；
    // 命中残留在线会话时自动升级为主页，不再让开屏等网络。
    state = SessionState(
      status: SessionStatus.loggedOut,
      savedUsername: username,
    );
    unawaited(_probeWithoutCache(username));
  }

  /// 首次使用 / 清数据后的后台探测：确认在线则直接进主页。
  Future<void> _probeWithoutCache(String username) async {
    final client = ref.read(jwClientProvider);
    try {
      await ref.read(campusTunnelProvider).adapt(client, xh: username);
    } catch (e) {
      AppLog.w('通道', '通道自适应失败：$e');
    }
    try {
      final ok =
          await client.probeLoggedIn() ||
          await client.switchToOtherChannelIfAlive();
      if (!ok) {
        await client.clearCookies();
        return;
      }
      if (state.status == SessionStatus.loggedIn) return;
      AppLog.d('会话', '在线会话可用（无本地学籍缓存）');
      LessonNotifier.setSessionActive(true);
      state = SessionState(
        status: SessionStatus.loggedIn,
        student: StudentInfo(xh: username),
        savedUsername: username,
      );
    } catch (_) {
      // 无任何本地登录记录：保持未登录态，用户可手动重试
    }
  }

  /// 后台握手：先自适应校外通道，再探测会话。
  /// 成功保持无感；失败且当前仍在主页时置为「暂留主页」并触发续期提示；
  /// 网络异常按离线模式继续，不打扰用户。
  Future<void> _probeInBackground(String username) async {
    final client = ref.read(jwClientProvider);
    try {
      await ref.read(campusTunnelProvider).adapt(client, xh: username);
    } catch (e) {
      AppLog.w('通道', '后台通道自适应失败：$e');
    }
    try {
      if (await client.probeLoggedIn()) {
        AppLog.d('会话', '后台握手成功，保持在线');
        return;
      }
    } catch (e) {
      AppLog.w('会话', '后台握手异常：$e');
      // 有网但直连不通（多半是刚走出校园网）：走恢复链路，
      // 没有 WEBVPN 会话时提示重新登录；真正离线（飞行模式）不打扰。
      if (await NetworkInfo.hasInternet()) {
        if (await _recoverSession()) {
          AppLog.d('会话', '后台握手异常，但已切到可用通道');
          return;
        }
        if (state.status == SessionStatus.loggedIn &&
            await _expiredConfirmed()) {
          AppLog.w('会话', '离开校园网且无可复用会话，提示改用 WEBVPN 登录');
          state = state.copyWith(
            status: SessionStatus.loggedOut,
            stayHome: true,
          );
          ref.read(sessionExpiredSignalProvider.notifier).state++;
        }
        return;
      }
      AppLog.d('会话', '当前离线，保持离线模式');
      return;
    }
    // 会话失效：先换通道 / 静默续期自愈，都失败才提示。
    // 这里不能清 Cookie：另一条通道的会话在换回原网络后往往还能用。
    if (await _recoverSession()) {
      AppLog.d('会话', '后台握手失败，但会话已自动恢复');
      return;
    }
    if (state.status == SessionStatus.loggedIn && await _expiredConfirmed()) {
      AppLog.w('会话', '两条通道都无法恢复，保留主页面并提示续期');
      state = state.copyWith(status: SessionStatus.loggedOut, stayHome: true);
      ref.read(sessionExpiredSignalProvider.notifier).state++;
    }
  }

  /// 新版统一身份认证：WebView 登录后把 jw 域 Cookie 注入 Dio 会话。
  Future<void> loginWithSso(Map<String, String> cookies) async {
    final sw = Stopwatch()..start();
    AppLog.d('会话', '统一身份认证回填 Cookie：${cookies.length} 个');
    final client = ref.read(jwClientProvider);
    // 只清直连通道的旧会话：官方通道的会话留着，换网络环境时可以直接复用
    await client.disableWfw();
    await client.clearChannelCookies(wfw: false);
    // 换票成功 ≠ 教务子会话已就绪：校园网下教务偶发要 1~2 秒才把票落成会话，
    // 紧接着探针会拿到 302/异常，被误判成「未建立会话」，用户只能重发验证码。
    // 按 1s、2s 退避重试两次，仍失败才判失败（与官方通道的处理保持一致）。
    var ok = false;
    Object? last;
    for (var attempt = 0; attempt < 3; attempt++) {
      await client.saveCookies(cookies);
      try {
        ok = await client.probeLoggedIn();
        last = null;
      } catch (e) {
        // 网络异常不等于未登录，先记下来，重试仍失败再判
        last = e;
        ok = false;
      }
      if (ok) break;
      if (attempt < 2) {
        AppLog.w(
          '会话',
          '统一身份认证后教务会话未就绪，${attempt + 1}s 后重试（第 ${attempt + 1} 次）',
        );
        await Future<void>.delayed(Duration(seconds: attempt + 1));
      }
    }
    if (!ok) {
      await client.clearChannelCookies(wfw: false);
      AppLog.feature(
        '登录',
        ok: false,
        ms: sw.elapsedMilliseconds,
        detail: last == null ? '统一身份认证' : '统一身份认证 · $last',
      );
      throw AuthException('统一身份认证未建立会话，请重试');
    }
    AppLog.feature(
      '登录',
      ok: true,
      ms: sw.elapsedMilliseconds,
      detail: '统一身份认证',
    );
    await _completeLogin(state.savedUsername);
  }

  /// 官方通道（学校 WebVPN / wfw）登录：Cookie 落在 wfw 域，
  /// 之后所有教务请求自动改走 `wfw.gdou.edu.cn/https://jw.gdou.edu.cn`。
  Future<void> loginWithWfw(Map<String, String> cookies) async {
    final sw = Stopwatch()..start();
    AppLog.d('会话', '官方通道回填 Cookie：${cookies.length} 个');
    final client = ref.read(jwClientProvider);
    // 只清官方通道的旧会话，保留直连会话以便换网络环境后复用
    await client.clearChannelCookies(wfw: true);
    // 网关偶发 502 / 教务子会话未建立：短暂重试两次再判失败。
    // 多因子登录时重试尤其重要——失败就意味着用户要重新发一条短信验证码。
    for (var attempt = 0; attempt < 3; attempt++) {
      await client.enableWfw(cookies);
      // 先跟随一次网关跳转建立教务子会话，再判定登录态
      await client.warmWfwSession();
      if (await client.probeLoggedIn()) {
        // 记录一次端到端耗时，用于对比自建隧道，判断官方通道是否值得长期启用
        AppLog.feature(
          '登录',
          ok: true,
          ms: sw.elapsedMilliseconds,
          detail: attempt == 0 ? '官方通道' : '官方通道（重试 ${attempt + 1} 次）',
        );
        await _completeLogin(state.savedUsername);
        return;
      }
      if (attempt < 2) {
        AppLog.w(
          '会话',
          '官方通道未建立教务会话，${(attempt + 1) * 2}s 后重试（第 ${attempt + 1} 次）',
        );
        await Future<void>.delayed(Duration(seconds: (attempt + 1) * 2));
      }
    }
    // 只清官方通道的失效会话并回落到直连，直连通道的会话保留
    await client.clearChannelCookies(wfw: true);
    await client.disableWfw();
    AppLog.feature(
      '登录',
      ok: false,
      ms: sw.elapsedMilliseconds,
      detail: '官方通道未建立教务会话',
    );
    // 校园网下网关不代理教务（302 回裸域），此时已自动回落直连
    if (await ref.read(campusTunnelProvider).probeCampusNow()) {
      throw AuthException('检测到校园网，已切回直连，请重新登录');
    }
    throw AuthException('官方通道未建立教务会话，请重试');
  }

  /// 是否允许下次冷启动时静默打开认证页续期（主动退出后为 false）。
  Future<bool> canSilentSso() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_kAutoSso) ?? false;
  }

  /// 最近一次自动登录失败的毫秒时间戳键：用于避免会话侧刚失败、
  /// 登录页又立刻重试，短时间内连续撞密码错误。
  static const _kAutoFail = 'jw.auto_login_fail_at';

  /// 两分钟内自动登录失败过则不再重试，交给用户手动登录。
  static Future<bool> autoLoginRecentlyFailed() async {
    final prefs = await SharedPreferences.getInstance();
    final ts = prefs.getInt(_kAutoFail) ?? 0;
    if (ts == 0) return false;
    return DateTime.now().millisecondsSinceEpoch - ts < 120000;
  }

  /// 用本机加密凭据静默重新登录（仅在「自动登录」开关开启且未主动退出时）。
  /// 需要验证码或多因子认证时放弃，交由用户手动完成。
  Future<bool> _tryAutoRelogin(String username) async {
    if (!await canSilentSso()) return false;
    if (await autoLoginRecentlyFailed()) return false;
    final outcome = await _silentLogin(username);
    return outcome == RenewOutcome.success;
  }

  /// 用户点「立即续期」时的静默续期：不弹登录页，直接后台提交账号密码。
  /// 需要验证码 / 多因子 / 无凭据时返回对应结果，由界面回落到登录页补齐。
  Future<RenewOutcome> renewSilently() => _silentLogin(state.savedUsername);

  /// 真正的静默登录：建通道 → 预检验证码 → 提交密码 → 注入 Cookie 完成登录。
  Future<RenewOutcome> _silentLogin(String fallbackUser) async {
    if (!ref.read(settingsProvider).autoLogin) {
      return RenewOutcome.noCredentials;
    }
    final cred = await AutoLoginVault.read();
    if (cred == null) return RenewOutcome.noCredentials;
    final prefs = await SharedPreferences.getInstance();
    final user = cred.username.isNotEmpty ? cred.username : fallbackUser;
    final sw = Stopwatch()..start();
    try {
      final client = ref.read(jwClientProvider);
      final tunnel = ref.read(campusTunnelProvider);
      final cellular = await NetworkInfo.isCellularOnly();
      final campus = !cellular && await tunnel.probeCampusNow();
      // 校园网内一律直连；校外默认学校官方 WEBVPN，只有显式选过
      // 「公网通道」的用户才走自建隧道（隧道需要白名单）。
      var useWfw = campus ? false : client.wfwMode;
      if (!campus && !useWfw) {
        // 先看 WEBVPN 有没有既有会话（有 Cookie 才会真正探测）
        try {
          if (await client.switchToOtherChannelIfAlive()) {
            client.clearProxy();
            useWfw = true;
          } else {
            final why = client.lastChannelProbeError ?? '';
            if (why != '目标通道没有会话') {
              AppLog.w('会话', '续期前 WEBVPN 会话不可用（$why）');
            }
          }
        } catch (e) {
          AppLog.w('会话', '续期前 WEBVPN 会话探测异常：$e');
        }
        if (!useWfw && !tunnel.allowTunnel) useWfw = true;
      }
      var used = false;
      if (!useWfw) {
        used = await tunnel.adapt(client, xh: user);
        useWfw = client.wfwMode;
      }
      final cas = ref.read(casAuthProvider);
      // 认证根必须与当前通道一致：官方通道用 wfw 域，直连/隧道用裸 authserver。
      // 否则会拿 wfw 域的 Cookie 去建直连会话，续期完仍然判为未登录。
      cas.setWfwMode(useWfw);
      if (useWfw) {
        cas.setProxyPort(null);
      } else if (used && tunnel.port != null) {
        cas.setProxyPort(tunnel.port, force: true);
      }
      if (!cas.prepared) await cas.prepare();
      if (await cas.checkNeedCaptcha(user)) {
        AppLog.w('会话', '静默登录需要验证码，转为手动登录');
        AppLog.feature(
          '登录',
          ok: false,
          ms: sw.elapsedMilliseconds,
          detail: '静默登录需验证码',
        );
        await prefs.setInt(_kAutoFail, DateTime.now().millisecondsSinceEpoch);
        return RenewOutcome.needCaptcha;
      }
      final cookies = await cas.login(
        username: user,
        password: cred.password,
        captcha: '',
      );
      if (useWfw) {
        await loginWithWfw(cookies);
      } else {
        await loginWithSso(cookies);
      }
      AppLog.d('会话', '静默登录成功 ${sw.elapsedMilliseconds}ms');
      await prefs.remove(_kAutoFail);
      return RenewOutcome.success;
    } on MfaRequiredException {
      AppLog.w('会话', '静默登录需要多因子验证，转为手动登录');
      AppLog.feature(
        '登录',
        ok: false,
        ms: sw.elapsedMilliseconds,
        detail: '静默登录需多因子',
      );
      await prefs.setInt(_kAutoFail, DateTime.now().millisecondsSinceEpoch);
      return RenewOutcome.needMfa;
    } catch (e) {
      AppLog.w('会话', '静默登录失败：$e');
      AppLog.feature(
        '登录',
        ok: false,
        ms: sw.elapsedMilliseconds,
        detail: '静默登录 $e',
      );
      await prefs.setInt(_kAutoFail, DateTime.now().millisecondsSinceEpoch);
      return RenewOutcome.failed;
    }
  }

  /// 登录成功后：拉课表取学籍、补学院/性别、落盘并刷新数据。
  Future<void> _completeLogin(String username) async {
    // 登录成功：清除「稍后」记忆，下次再失效仍会提醒
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(kSessionExpiredAck);
    // 登录成功：拉一次课表取学籍信息（xsxx）
    // 课表与「个人基本信息」互不依赖，并行发出：串行等于把两个往返叠加，
    // 实测校外每个请求 0.8~0.9s，合并后可省掉近一个来回。
    final client = ref.read(jwClientProvider);
    Future<String> loadProfileHtml() async {
      try {
        final resp = await client.getHtml(
          JwPaths.personalInfo,
          query: {'gnmkdm': JwGnmkdm.personalInfo, 'layout': 'default'},
        );
        return resp.data is String ? resp.data as String : '';
      } catch (_) {
        return '';
      }
    }

    final profileFuture = loadProfileHtml();
    StudentInfo student;
    try {
      final timetable = await ref
          .read(timetableApiProvider)
          .fetch(TermUtils.currentTerm());
      student = timetable.student.xh.isEmpty
          ? StudentInfo(xh: username)
          : timetable.student;
    } catch (_) {
      student = StudentInfo(xh: username);
    }
    // 课表接口(xsxx)不含学院/性别；从"个人基本信息"页补全（若有）
    if (student.jgmc.isEmpty) {
      try {
        final html = await profileFuture;
        // 学院值在 id="col_jg_id" 的 <p class="form-control-static">xx学院</p>
        final m = RegExp(
          r'id="col_jg_id"[\s\S]*?<p[^>]*>\s*(?:<[^>]+>\s*)?([^<]+?)\s*</p>',
        ).firstMatch(html);
        final college = m?.group(1)?.trim() ?? '';
        // 性别同理在 id="col_xbm"（页面是"男"/"女"文本）
        final mb = RegExp(
          r'id="col_xbm"[\s\S]*?<p[^>]*>\s*(?:<[^>]+>\s*)?([^<]+?)\s*</p>',
        ).firstMatch(html);
        final sex = mb?.group(1)?.trim() ?? '';
        final xb = sex.contains('男') ? '1' : (sex.contains('女') ? '2' : '');
        final jgmc = college.contains('学院') ? college : '';
        // 姓名同在基本信息页（课表接口失败时靠这里兜底）
        final mn = RegExp(
          r'id="col_xm[^"]*"[\s\S]*?<p[^>]*>\s*(?:<[^>]+>\s*)?([^<]+?)\s*</p>',
        ).firstMatch(html);
        final xm = mn?.group(1)?.trim() ?? '';
        if (jgmc.isNotEmpty || xb.isNotEmpty || xm.isNotEmpty) {
          student = student.merge(StudentInfo(xm: xm, jgmc: jgmc, xb: xb));
        }
      } catch (_) {
        // 学院/性别补全失败不阻塞登录
      }
    }
    // 以课表实际学号为准；只有拿不到时才回退到传入值（可能是上一个账号）
    final effectiveUser = student.xh.isNotEmpty ? student.xh : username;
    final prevUser = prefs.getString(_kUsername) ?? '';
    if (prevUser.isNotEmpty && prevUser != effectiveUser) {
      // 切换账号：清掉上一账号的全部本地数据与已排提醒，避免串号
      await AccountDataCleaner.clearAll();
      await LessonNotifier.setSessionActive(false);
      AppLog.w('会话', '切换账号 $prevUser → $effectiveUser，已清理上一账号本地数据');
      // 另一条通道里可能还留着上一账号的会话，清掉，避免换网络时被复用成串号
      final client = ref.read(jwClientProvider);
      await client.clearChannelCookies(wfw: !client.wfwMode);
    }
    await prefs.setString(_kStudent, jsonEncode(student.toJson()));
    await prefs.setString(_kUsername, effectiveUser);
    // 标记：下次冷启动若会话过期，自动打开认证页静默续期
    await prefs.setBool(_kAutoSso, true);
    await prefs.setBool(_kLoggedOut, false);
    LessonNotifier.setSessionActive(true);
    _invalidateData();
    state = SessionState(
      status: SessionStatus.loggedIn,
      student: student,
      savedUsername: effectiveUser,
      guest: false,
      stayHome: false,
    );
    // 登录后匿名上报一次学号（用于统计使用人数，失败静默）
    UsageTracker.reportLogin(effectiveUser);
    // 顺手校准开学日：登录后即使没进课表页，也能算准当前周次
    unawaited(_syncSemesterStart());
  }

  /// 用课表返回的学籍信息补全本地档案。
  ///
  /// 登录时若教务数据接口失败（例如官方通道刚建立），姓名/学号会缺失，
  /// 之后任意一次课表拉取成功后都应把档案补上，而不是等下次重新登录。
  Future<void> mergeStudent(StudentInfo info) async {
    if (state.status != SessionStatus.loggedIn) return;
    final merged = state.student.merge(info);
    final same =
        merged.xh == state.student.xh &&
        merged.xm == state.student.xm &&
        merged.bjmc == state.student.bjmc &&
        merged.zymc == state.student.zymc &&
        merged.jgmc == state.student.jgmc &&
        merged.njmc == state.student.njmc &&
        merged.xb == state.student.xb &&
        merged.xnmc == state.student.xnmc;
    if (same) return;
    state = state.copyWith(student: merged);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kStudent, jsonEncode(merged.toJson()));
    AppLog.d('会话', '学籍信息已补全：${merged.xm} ${merged.xh}'.trim());
  }

  /// 拉一次教务校历，取第 1 周日期作为开学日并落盘（失败静默）
  Future<void> _syncSemesterStart() async {
    try {
      final term = TermUtils.currentTerm();
      final cal = await ref.read(timetableApiProvider).fetchCalendar(term);
      final start = cal?.startDate;
      if (start == null) return;
      await TermUtils.saveStart(term, start);
      AppLog.d('会话', '开学日校准为 $start');
    } catch (e) {
      AppLog.w('会话', '开学日校准失败：$e');
    }
  }

  /// 游客模式：不登录直接进入浏览（离线缓存可看）
  void enterGuest() {
    state = state.copyWith(guest: true, stayHome: false);
  }

  Future<void> logout({bool clearCache = false}) async {
    AppLog.d('会话', '退出登录${clearCache ? '（清除本地数据）' : ''}');
    // 退出前后可能伴随进程被系统回收：先把日志落盘，避免历史日志丢失
    await AppLog.flush();
    // 先注销教务会话（/logout 依赖当前 jw Cookie），再注销统一身份认证；
    // 反过来先清 CAS 会话会让教务侧判定失效，/logout 拿不到会话就不生效，
    // 只清本地则会让服务端保留在线记录，重新登录时出现重复登录
    await ref.read(authApiProvider).logout();
    await ref.read(casAuthProvider).logout();
    await LessonNotifier.setSessionActive(false);
    // 管理身份随账号退出一起作废：同设备换号后不能继续携带旧 a1。
    await UsageTracker.clearAdminCredentials();
    await ref.read(settingsProvider.notifier).setAdminEntry(false);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kAutoSso, false);
    // 记录主动退出：冷启动据此直接进登录页，而不是凭残留学号回到主页
    await prefs.setBool(_kLoggedOut, true);
    if (clearCache) {
      // 连自动登录开关一起关掉，避免“已清空凭据但设置仍显示开启”
      await ref.read(settingsProvider.notifier).setAutoLogin(false);
      await AccountDataCleaner.clearAll();
    } else {
      await _clearLocal();
    }
    _invalidateData();
    state = SessionState(
      status: SessionStatus.loggedOut,
      savedUsername: clearCache ? '' : state.savedUsername,
      guest: false,
      stayHome: false,
    );
  }

  Future<void> _clearLocal() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kStudent);
  }

  void _invalidateData() {
    // 注意：academicProvider watch 了本 provider（会随 state 变化自动重建），
    // 在这里 invalidate 它会被 Riverpod 判定为循环依赖（CircularDependencyError）
    ref.invalidate(timetableProvider);
    ref.invalidate(gradesProvider);
    ref.invalidate(examsProvider);
  }
}

final sessionProvider = NotifierProvider<SessionNotifier, SessionState>(
  SessionNotifier.new,
);
