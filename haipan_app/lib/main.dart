import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api/jw_client.dart';
import 'api/usage_api.dart';
import 'debug/debug_bridge.dart';
import 'design_system/design_system.dart';
import 'providers/session_provider.dart';
import 'providers/settings_provider.dart';
import 'providers/theme_color_provider.dart';
import 'theme/app_theme.dart';
import 'theme/background_preload.dart';
import 'theme/ink_page_transition.dart';
import 'theme/ink_tokens.dart';
import 'theme/theme_reveal.dart';
import 'ui/home/home_shell.dart';
import 'ui/login/login_page.dart';
import 'ui/onboarding/onboarding_page.dart';
import 'ui/widgets/ink_dialog.dart';
import 'ui/widgets/ink_notice.dart';
import 'ui/widgets/ink_panel.dart';
import 'util/app_log.dart';
import 'util/auto_login.dart';
import 'util/build_info.dart';
import 'util/campus_tunnel.dart';
import 'util/device_quality.dart';
import 'util/error_reporter.dart';
import 'util/lesson_notifier.dart';
import 'util/server_config.dart';
import 'util/update_config.dart';
import 'util/term_utils.dart';

void main() {
  // 将初始化和 runApp 放在同一个 zone 内，避免 Binding 初始化 zone 不一致告警
  runZonedGuarded(_bootstrap, (e, st) {
    // 隧道未就绪 / 网关 5xx 属于预期内的可重试情况，记 W 即可，
    // 否则每次短暂断线都会往错误日志里塞一条带堆栈的 E。
    if (e is JwUnavailableException) {
      AppLog.w('Zone', AppLog.brief(e));
      return;
    }
    AppLog.e('Zone', '$e\n$st');
  });
}

Future<void> _bootstrap() async {
  WidgetsFlutterBinding.ensureInitialized();
  // 边到边：状态栏/手势条透明，内容可以滚到显示边缘。
  // 不等待平台回执，避免阻塞首帧；Insets 会在首帧后生效。
  unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
  // 二级路由使用与全局一致的不透明背景，消除推入/返回时的页面残影。
  InkPageTransitionsBuilder.backdropBuilder = (_) =>
      const InkBackground(animate: false);
  final container = ProviderContainer();
  // 立即渲染首帧（先展示启动页），无需等待初始化
  runApp(UncontrolledProviderScope(container: container, child: const JwApp()));
  // 局域网调试桥：只做挂载，默认不启动；headless 调试可用 dart-define 自动开启。
  DebugBridge.instance.attach(container: container, navigatorKey: _navKey);
  if (!kReleaseMode && const bool.fromEnvironment('DEBUG_BRIDGE_AUTOSTART')) {
    unawaited(DebugBridge.instance.start());
  }
  // 后台完成初始化（日志、通知权限、设置恢复），完成后各 Provider 自动重建生效
  unawaited(_warmup(container));
}

Future<void> _warmup(ProviderContainer container) async {
  final sw = Stopwatch()..start();
  // 提前恢复管理凭证与 owner，避免冷启动直接进管理面板时缺少 x-admin-token。
  unawaited(UsageTracker.warmAdmin());
  // 移动数据下教务直连会失败：抓到连接错误就先启用校外通道再重试一次，
  // 覆盖「校内启动后切到移动数据」这类运行期切换。
  final client = container.read(jwClientProvider);
  final tunnel = container.read(campusTunnelProvider);
  client.onConnectionError = () async {
    var xh = '';
    try {
      final s = container.read(sessionProvider);
      xh = s.student.xh.trim().isNotEmpty
          ? s.student.xh.trim()
          : s.savedUsername.trim();
    } catch (_) {
      // 会话 Provider 仍在构建时忽略，交给启动期自适应处理
    }
    // 隧道需要白名单：只有用户在登录页显式选择「公网通道」时才启用。
    // 其他情况返回 false，由会话层引导改用学校官方 WEBVPN 重新登录。
    if (!tunnel.allowTunnel) {
      // 直连都连不上（多半是刚走出校园网）：交给会话层判定是否该提示换 WEBVPN，
      // 否则用户只会看到「加载失败」而不知道该切通道。
      if (!client.wfwMode) {
        unawaited(
          container.read(sessionProvider.notifier).handleChannelUnavailable(),
        );
      }
      return false;
    }
    return tunnel.adapt(client, xh: xh);
  };
  // 901（隧道未就绪）重试前先等复用连接建好，移动网络首连不再直接报错
  client.onTunnelWarm = () => tunnel.waitReady();
  await Future.wait([
    AppLog.init(),
    BuildInfo.ensureLoaded(),
    LessonNotifier.init(),
    container.read(settingsProvider.notifier).load(),
    ServerConfig.load(),
    UpdateConfig.load(),
    // 课表同步过的开学日先读回内存，冷启动算周次才不依赖网络
    TermUtils.loadStarts(),
  ]);
  AppLog.d('启动', '基础初始化 ${sw.elapsedMilliseconds}ms');
  // 背景预解码：设置刚恢复就开始，不再等首帧后的回调再串行解码。
  // 纯色背景直接跳过；开屏只等这一个 Future，通常首帧画完时已解码完成。
  final restored = container.read(settingsProvider);
  if (BackgroundPreload.usesImage(restored)) {
    final view = WidgetsBinding.instance.platformDispatcher.views.firstOrNull;
    if (view != null) {
      unawaited(
        BackgroundPreload.ensure(
          restored,
          view.physicalSize / view.devicePixelRatio,
          view.devicePixelRatio,
        ),
      );
    }
  }
  // 读回上次选择的连接方式：只有「公网通道」才允许校外自动建隧道
  try {
    final p = await SharedPreferences.getInstance();
    tunnel.allowTunnel = p.getString('login.channel') == 'tunnel';
  } catch (_) {
    // 读取失败按「不允许隧道」处理，交给官方 WEBVPN
  }
  // 故障上报：只聚合 W/E 级日志，按设备每日限次，避免打满云端 KV 写入额度
  ErrorReporter.instance.attach();
  // 冷启动也按缓存课表重排一次，避免没打开课表页就漏掉提醒。
  // 让出 600ms 先渲染首屏，提醒排程不参与冷启动的关键路径。
  unawaited(
    Future<void>.delayed(
      const Duration(milliseconds: 600),
      LessonNotifier.scheduleFromCache,
    ),
  );
}

final GlobalKey<NavigatorState> _navKey = GlobalKey<NavigatorState>();

class JwApp extends ConsumerStatefulWidget {
  const JwApp({super.key});

  @override
  ConsumerState<JwApp> createState() => _JwAppState();
}

class _JwAppState extends ConsumerState<JwApp> with WidgetsBindingObserver {
  static const _nav = MethodChannel('cn.gdou.xiuhong/nav');
  bool _guideOpen = false;
  // 首次启动权限引导只尝试一次

  // 上一帧是否还停在开屏：用于区分「开屏揭幕」与「登录/退出」转场
  bool _lastSplash = true;
  AppQuality _quality = AppQuality.standard;
  // 诊断用：模拟器常被原生分级判为 low（内存 <3GB），错峰入场会被关闭；
  // 验证动画时用 --dart-define=HAIPAN_FORCE_QUALITY=high 强制档位。
  static const _forceQuality = String.fromEnvironment('HAIPAN_FORCE_QUALITY');
  Brightness _platformBrightness =
      WidgetsBinding.instance.platformDispatcher.platformBrightness;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (_forceQuality.isNotEmpty) {
      _quality = switch (_forceQuality) {
        'low' => AppQuality.low,
        'high' => AppQuality.high,
        _ => AppQuality.standard,
      };
    } else {
      DeviceQuality.detect().then((quality) {
        if (mounted && quality != _quality) {
          setState(() => _quality = quality);
        }
      });
    }
    // 原生桌面不支持一键固定小组件时，由 MainActivity 请求这里展示引导弹窗，
    // 保证弹窗视觉与 App 内保持一致。
    _nav.setMethodCallHandler(_onNavCall);
    // 权限引导改由 HomeShell 在首屏导入结束后触发，避免和导入弹窗叠在一起。
  }

  @override
  void dispose() {
    _nav.setMethodCallHandler(null);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangePlatformBrightness() {
    final b = WidgetsBinding.instance.platformDispatcher.platformBrightness;
    if (b != _platformBrightness) {
      setState(() => _platformBrightness = b);
    }
  }

  Future<void> _onNavCall(MethodCall call) async {
    if (call.method != 'showWidgetGuide') return;
    final ctx = _navKey.currentContext;
    if (ctx == null) {
      // 首帧未就绪：抛错让原生侧稍后重试
      throw PlatformException(code: 'not_ready', message: 'UI not ready');
    }
    if (_guideOpen) return;
    _guideOpen = true;
    final goHome = await showInkGuideDialog(
      ctx,
      title: '添加「海畔」桌面小组件',
      message: '当前桌面不支持一键添加，请手动完成',
      steps: const [
        '回到桌面，长按空白处',
        '点「小组件」或「添加工具」',
        '找到「海畔」',
        '选「课表 + 考试」（4×2）或「课表 2×2」拖到桌面',
      ],
      confirmText: '回到桌面',
    );
    _guideOpen = false;
    if (goHome) {
      try {
        await _nav.invokeMethod('moveToBack');
      } catch (_) {
        // 原生侧不可用时忽略，用户可自行返回桌面
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(sessionProvider);
    final settings = ref.watch(settingsProvider);

    // 开屏只等「会话缓存 + 设置缓存」两件事；壁纸解码不再卡开屏，
    // 先在缓存数据上进入主页，图片解码完成后自行淡入。
    final showSplash =
        session.status == SessionStatus.unknown || !settings.ready;
    // 记录本次是否刚从开屏落到主界面，切换后立即置回 false
    final fromSplash = _lastSplash;
    _lastSplash = showSplash;

    // 会话失效提醒：用户点过「稍后」后本次失效不再重复提醒
    ref.listen<int>(sessionExpiredSignalProvider, (prev, next) {
      if (next == 0 || next == prev) return;
      _handleSessionExpired();
      ref.read(sessionExpiredSignalProvider.notifier).state = 0;
    });

    // 背景取色：从所选的本地背景图提取种子色；未开启或无图时用内置配色。
    // 采样值在选中图片时已算好并持久化，首帧即拿到最终值，不会启动后跳色。
    final seed = ref.watch(backgroundSeedProvider);
    // 自定义导入的深色壁纸：即使系统/设置是浅色，也套用暗色主题的字体与卡面，
    // 否则深底上的深色字（课表节次、页面标题）几乎看不清。
    final wallpaperLum =
        settings.backgroundStyle == 'image' &&
            settings.backgroundImage.isNotEmpty
        ? settings.bgSampleLuminance
        : null;
    final darkWallpaper = wallpaperLum != null && wallpaperLum < 0.42;
    final systemDark = _platformBrightness == Brightness.dark;
    final effectiveMode =
        darkWallpaper &&
            (settings.themeMode == ThemeMode.light ||
                (settings.themeMode == ThemeMode.system && !systemDark))
        ? ThemeMode.dark
        : settings.themeMode;
    return MaterialApp(
      title: '海畔',
      debugShowCheckedModeBanner: false,
      navigatorKey: _navKey,
      theme: AppTheme.lightWith(
        seed == null ? null : ColorScheme.fromSeed(seedColor: seed),
      ),
      darkTheme: AppTheme.darkWith(
        seed == null
            ? null
            : ColorScheme.fromSeed(
                seedColor: seed,
                brightness: Brightness.dark,
              ),
      ),
      themeMode: effectiveMode,
      // 主题切换由 ThemeRevealHost 的截图淡出完成；若 MaterialApp 再叠一层
      // 隐式主题动画，深色→浅色会先播一半再被截图覆盖，表现为卡一下。
      themeAnimationDuration: Duration.zero,
      locale: Locale(settings.locale),
      supportedLocales: const [Locale('zh'), Locale('en')],
      // 中文本地化支持（缺少会导致 AppBar 报 No MaterialLocalizations found）
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      builder: (context, child) {
        // 全局字体缩放 + 宣纸底。
        // builder 里必须包一层 Material，否则 TextField 会出现双下划线。
        //
        // 这里刻意**不**叠加系统文字缩放：课表是固定行高网格，实测系统 1.3x
        // 会让课程卡文字被截成两三行、并与底部导航重叠。字号统一由
        // 「设置 → 字体大小」控制，既能放大，也不会破坏密集布局。
        return ThemeRevealHost(
          child: AppQualityScope(
            quality: _quality,
            child: Material(
              type: MaterialType.transparency,
              child: AnnotatedRegion<SystemUiOverlayStyle>(
                value: _overlayStyle(context),
                child: InkBackground(
                  child: MediaQuery(
                    data: MediaQuery.of(context).copyWith(
                      textScaler: TextScaler.linear(settings.fontSizeScale),
                    ),
                    // 根帧边界：调试桥截图从这里取当前画面。
                    child: RepaintBoundary(
                      key: DebugBridge.frameKey,
                      child: child!,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
      // 会话状态切换：开屏 → 主界面用圆形扩散揭示（官网明暗切换同款），
      // 登录 ↔ 主界面用带轻微位移与缩放的交叉淡入，退出与进入都不再硬切。
      home: AnimatedSwitcher(
        duration: MediaQuery.disableAnimationsOf(context)
            ? const Duration(milliseconds: 1)
            : AppMotion.scaled(context, AppMotion.long1),
        switchInCurve: Curves.linear,
        switchOutCurve: Curves.linear,
        // 旧页放在上层：开屏通过圆形开洞让主页现身，登录页则淡出露出主页，
        // 新页永远不是半透明叠在旧页上，不会产生双曝光。
        layoutBuilder: (current, previous) =>
            Stack(fit: StackFit.expand, children: [?current, ...previous]),
        transitionBuilder: (child, anim) {
          if (child.key == const ValueKey('splash')) {
            return _SplashExit(animation: anim, child: child);
          }
          if (child.key == const ValueKey('home')) {
            // 主页在开屏下方：快速补齐透明度，由圆形开洞负责「打开」；
            // 之后作为旧页退出时仍会走完整的登录转场。
            return _AuthEnter(
              animation: anim,
              fastOnEnter: fromSplash,
              child: child,
            );
          }
          if (child.key == const ValueKey('login') ||
              child.key == const ValueKey('onboarding')) {
            return _AuthEnter(animation: anim, child: child);
          }
          return FadeTransition(opacity: anim, child: child);
        },
        child: showSplash
            ? const KeyedSubtree(key: ValueKey('splash'), child: SplashPage())
            : switch (session.status) {
                SessionStatus.unknown => const KeyedSubtree(
                  key: ValueKey('splash'),
                  child: SplashPage(),
                ),
                // 游客或会话失效暂留 → 一直停留主页面；真正退出登录才回登录页
                SessionStatus.loggedOut =>
                  session.browsing
                      ? const KeyedSubtree(
                          key: ValueKey('home'),
                          child: HomeShell(),
                        )
                      : (settings.onboardingDone
                            ? const KeyedSubtree(
                                key: ValueKey('login'),
                                child: LoginPage(),
                              )
                            : const KeyedSubtree(
                                key: ValueKey('onboarding'),
                                child: OnboardingPage(),
                              )),
                SessionStatus.loggedIn => const KeyedSubtree(
                  key: ValueKey('home'),
                  child: HomeShell(),
                ),
              },
      ),
    );
  }

  /// 登录失效提醒：点「稍后」后写入本地标记，本次失效周期内不再反复弹。
  /// 用户成功登录后（SessionNotifier._completeLogin）会清除该标记。
  Future<void> _handleSessionExpired() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(kSessionExpiredAck) == true) return;
    if (!mounted) return;
    // 等当前帧结束再取 Navigator context，避免在 build 期间弹窗
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    final ctx = _navKey.currentContext;
    if (ctx == null || !ctx.mounted) return;
    final renew = await showInkDialog(
      ctx,
      title: '登录已失效',
      message: '点「立即续期」会用已保存的账号密码在后台自动重新登录，无需手动输入。',
      cancelText: '稍后',
      confirmText: '立即续期',
    );
    if (!ctx.mounted) return;
    if (!renew) {
      // 记住「稍后」，下次打开 App 不再重复提醒，直到重新登录成功
      await prefs.setBool(kSessionExpiredAck, true);
      return;
    }
    await _renewInBackground();
  }

  /// 后台静默续期：先弹不可关闭的加载卡片，成功直接回主页；
  /// 需要验证码 / 多因子 / 没存密码时才回落到登录页，并把账号密码填好。
  Future<void> _renewInBackground() async {
    final nav = _navKey.currentState;
    final dialogCtx = nav?.overlay?.context;
    if (nav == null || dialogCtx == null) return;
    var dialogOpen = true;
    unawaited(
      showDialog<void>(
        context: dialogCtx,
        barrierDismissible: false,
        useRootNavigator: true,
        builder: (_) => const _RenewingDialog(),
      ).whenComplete(() => dialogOpen = false),
    );
    var outcome = RenewOutcome.failed;
    try {
      outcome = await ref.read(sessionProvider.notifier).renewSilently();
    } finally {
      if (dialogOpen && nav.mounted) nav.pop();
    }
    if (!mounted) return;
    final ctx = _navKey.currentContext;
    if (ctx == null || !ctx.mounted) return;
    if (outcome == RenewOutcome.success) {
      // 用户知情权：明确告知「过期 → 已自动续期」，而不是只弹一句“登录已恢复”
      showInkNotice(ctx, '登录已过期，已完成自动续期', title: '续期');
      return;
    }
    final cred = await AutoLoginVault.read();
    final hint = switch (outcome) {
      RenewOutcome.needCaptcha => '需要输入验证码，账号密码已填好',
      RenewOutcome.needMfa => '需要多因子验证，账号密码已填好',
      RenewOutcome.noCredentials => '未保存账号密码，请手动登录',
      _ => '自动续期失败，请确认密码后重试',
    };
    if (!ctx.mounted) return;
    showInkNotice(ctx, hint, title: '续期');
    _navKey.currentState?.push(
      InkPageRoute(
        builder: (_) => LoginPage(showGuestButton: false, prefill: cred),
      ),
    );
  }
}

SystemUiOverlayStyle _overlayStyle(BuildContext context) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  return SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
    statusBarBrightness: dark ? Brightness.dark : Brightness.light,
    systemNavigationBarColor: Colors.transparent,
    systemNavigationBarIconBrightness: dark
        ? Brightness.light
        : Brightness.dark,
    systemNavigationBarContrastEnforced: false,
  );
}

/// 开屏：实底不透明，背景解码完成后再揭示主页；
/// 图标字形约 72dp（比系统闪屏小一档），title 与转圈只做一次安静的淡入。
class SplashPage extends StatefulWidget {
  const SplashPage({super.key});

  @override
  State<SplashPage> createState() => _SplashPageState();
}

class _SplashPageState extends State<SplashPage>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: InkMotion.normal,
  );
  late final Animation<double> _title = CurvedAnimation(
    parent: _controller,
    curve: const Interval(0, 0.42, curve: InkMotion.standard),
  );
  late final Animation<double> _loader = CurvedAnimation(
    parent: _controller,
    curve: const Interval(0.16, 0.58, curve: InkMotion.standard),
  );

  @override
  void initState() {
    super.initState();
    _controller.forward();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) _controller.value = 1;
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 开屏使用带学士帽与书页的插画；浅色直接落在纸面上。
    final icon = Image.asset(
      'assets/splash_icon.png',
      width: 132,
      height: 132,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.medium,
    );
    return Scaffold(
      // 与原生启动图同色：纸白 / 墨夜，遮住背景图加载完成的瞬间变化。
      backgroundColor: context.scheme.surface,
      body: Stack(
        children: [
          Center(
            child: context.isDark
                // 深色底上黑色描边不可见，垫一块纸白圆角底（等同桌面图标底色）
                ? Container(
                    width: 156,
                    height: 156,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: const Color(0xFFF4F5F6),
                      borderRadius: BorderRadius.circular(40),
                    ),
                    child: icon,
                  )
                : icon,
          ),
          Align(
            alignment: const Alignment(0, 0.26),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                FadeTransition(
                  opacity: _title,
                  child: SlideTransition(
                    position: Tween(
                      begin: const Offset(0, 0.14),
                      end: Offset.zero,
                    ).animate(_title),
                    child: Text('海畔', style: context.tsTitle),
                  ),
                ),
                const SizedBox(height: InkSpacing.xl),
                FadeTransition(
                  opacity: _loader,
                  child: SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: context.scheme.primary.withValues(alpha: 0.6),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 开屏退场：以图标中心为圆心开一个不断扩大的圆洞，露出下面的主页。
/// 曲线与官网明暗切换一致（cubic-bezier(.22,.68,.16,1)，520ms）。
class _SplashExit extends StatelessWidget {
  const _SplashExit({required this.animation, required this.child});

  final Animation<double> animation;
  final Widget child;

  static const Curve _reveal = Cubic(0.22, 0.68, 0.16, 1.0);

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: animation,
      builder: (context, child) {
        final progress = (1 - animation.value).clamp(0.0, 1.0);
        final size = MediaQuery.sizeOf(context);
        final maxR =
            math.sqrt(size.width * size.width + size.height * size.height) / 2;
        final radius = maxR * _reveal.transform(progress);
        return ClipPath(
          clipper: _SplashHoleClipper(
            radius: radius,
            center: size.center(Offset.zero),
          ),
          child: child,
        );
      },
      child: child,
    );
  }
}

/// 整个画面减去圆形洞口：洞口透明，其余仍是开屏。
class _SplashHoleClipper extends CustomClipper<Path> {
  const _SplashHoleClipper({required this.radius, required this.center});

  final double radius;
  final Offset center;

  @override
  Path getClip(Size size) {
    final full = Path()..addRect(Offset.zero & size);
    if (radius <= 0) return full;
    final hole = Path()
      ..addOval(Rect.fromCircle(center: center, radius: radius));
    return Path.combine(PathOperation.difference, full, hole);
  }

  @override
  bool shouldReclip(covariant _SplashHoleClipper oldClipper) =>
      oldClipper.radius != radius || oldClipper.center != center;
}

/// 登录 / 退出转场：淡入淡出叠加极轻的上移与缩放，避免整屏突然切换。
/// 反向播放时（旧页退出）自然变成轻微下坠缩小，节奏与进入对称。
class _AuthEnter extends StatelessWidget {
  const _AuthEnter({
    required this.animation,
    required this.child,
    this.fastOnEnter = false,
  });

  final Animation<double> animation;
  final Widget child;

  /// 开屏揭幕时主页要快速补齐不透明，避免圆形洞口里露出半透明页面。
  /// 反向播放（作为旧页退出）时仍走完整的登录转场。
  final bool fastOnEnter;

  static const Curve _fast = Interval(0, 0.22, curve: Curves.easeOut);

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: animation,
      child: child,
      builder: (context, child) {
        final t = animation.value.clamp(0.0, 1.0);
        if (fastOnEnter && animation.status != AnimationStatus.reverse) {
          return Opacity(opacity: _fast.transform(t), child: child);
        }
        final reverse = animation.status == AnimationStatus.reverse;
        final eased =
            (reverse
                    ? AppMotion.emphasizedAccelerate
                    : AppMotion.emphasizedDecelerate)
                .transform(t);
        return Opacity(
          opacity: eased,
          child: Transform.translate(
            offset: Offset(0, (1 - eased) * 10),
            child: Transform.scale(scale: 0.988 + 0.012 * eased, child: child),
          ),
        );
      },
    );
  }
}

/// 静默续期加载卡片：不可点掉，由 [_JwAppState._renewInBackground] 结束后关闭。
class _RenewingDialog extends StatelessWidget {
  const _RenewingDialog();

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(InkRadius.card),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: InkSpacing.xl,
          vertical: InkSpacing.l,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: InkSpacing.m),
            Text('正在自动续期…', style: Theme.of(context).textTheme.bodyMedium),
          ],
        ),
      ),
    );
  }
}
