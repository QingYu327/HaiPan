import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api/jw_client.dart';
import 'providers/session_provider.dart';
import 'providers/settings_provider.dart';
import 'theme/app_theme.dart';
import 'theme/ink_page_transition.dart';
import 'theme/ink_tokens.dart';
import 'ui/home/home_shell.dart';
import 'ui/login/login_page.dart';
import 'ui/onboarding/onboarding_page.dart';
import 'ui/widgets/ink_dialog.dart';
import 'ui/widgets/ink_notice.dart';
import 'ui/widgets/ink_panel.dart';
import 'ui/widgets/permission_prompt.dart';
import 'util/app_log.dart';
import 'util/auto_login.dart';
import 'util/build_info.dart';
import 'util/campus_tunnel.dart';
import 'util/error_reporter.dart';
import 'util/lesson_notifier.dart';
import 'util/server_config.dart';
import 'util/startup_gate.dart';
import 'util/term_utils.dart';

void main() {
  // 将初始化和 runApp 放在同一个 zone 内，避免 Binding 初始化 zone 不一致告警
  runZonedGuarded(_bootstrap, (e, st) => AppLog.e('Zone', '$e\n$st'));
}

Future<void> _bootstrap() async {
  WidgetsFlutterBinding.ensureInitialized();
  // 二级路由使用与全局一致的不透明背景，消除推入/返回时的页面残影。
  InkPageTransitionsBuilder.backdropBuilder = (_) =>
      const InkBackground(animate: false);
  final container = ProviderContainer();
  // 立即渲染首帧（先展示启动页），无需等待初始化
  runApp(UncontrolledProviderScope(container: container, child: const JwApp()));
  // 后台完成初始化（日志、通知权限、设置恢复），完成后各 Provider 自动重建生效
  unawaited(_warmup(container));
}

Future<void> _warmup(ProviderContainer container) async {
  final sw = Stopwatch()..start();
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
    // 课表同步过的开学日先读回内存，冷启动算周次才不依赖网络
    TermUtils.loadStarts(),
  ]);
  AppLog.d('启动', '基础初始化 ${sw.elapsedMilliseconds}ms');
  // 读回上次选择的连接方式：只有「公网通道」才允许校外自动建隧道
  try {
    final p = await SharedPreferences.getInstance();
    tunnel.allowTunnel = p.getString('login.channel') == 'tunnel';
  } catch (_) {
    // 读取失败按「不允许隧道」处理，交给官方 WEBVPN
  }
  // 故障上报：只聚合 W/E 级日志，按设备每日限次，避免打满云端 KV 写入额度
  ErrorReporter.instance.attach();
  // 冷启动也按缓存课表重排一次，避免没打开课表页就漏掉提醒
  await LessonNotifier.scheduleFromCache();
}

final GlobalKey<NavigatorState> _navKey = GlobalKey<NavigatorState>();

class JwApp extends ConsumerStatefulWidget {
  const JwApp({super.key});

  @override
  ConsumerState<JwApp> createState() => _JwAppState();
}

class _JwAppState extends ConsumerState<JwApp> {
  static const _nav = MethodChannel('cn.gdou.xiuhong/nav');
  bool _guideOpen = false;
  // 首次启动权限引导只尝试一次
  bool _permPromptTried = false;

  @override
  void initState() {
    super.initState();
    // 原生桌面不支持一键固定小组件时，由 MainActivity 请求这里展示引导弹窗，
    // 保证弹窗视觉与 App 内保持一致。
    _nav.setMethodCallHandler(_onNavCall);
    // 首次启动且会话状态已确定时，弹出一次性权限授权引导
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (ref.read(sessionProvider).status != SessionStatus.unknown) {
        _maybePromptPermissions();
      }
    });
  }

  /// 首次启动引导：通知 / 精确闹钟 / 电池优化（MIUI 含自启动）一次性授权。
  /// 跳过会记录已提示，之后可在「设置 → 权限与后台运行」重新授权。
  Future<void> _maybePromptPermissions() async {
    if (_permPromptTried) return;
    // 只在真正登录后引导：首次启动的引导页/登录页上弹「开启必要权限」会互相打架，
    // 且未登录时提醒也用不上。
    if (ref.read(sessionProvider).status != SessionStatus.loggedIn) return;
    _permPromptTried = true;
    if (await permissionPrompted()) return;
    if (!mounted) return;
    final ctx = _navKey.currentState?.overlay?.context;
    if (ctx == null || !ctx.mounted) return;
    // 与公告/更新提示共用启动弹窗队列，避免三层弹窗叠在一起
    await StartupGate.run(() => showPermissionPrompt(ctx));
  }

  @override
  void dispose() {
    _nav.setMethodCallHandler(null);
    super.dispose();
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

    // 会话状态确定后再弹首次权限引导，避免盖在启动页上
    ref.listen(sessionProvider, (prev, next) {
      if (next.status != SessionStatus.unknown) _maybePromptPermissions();
    });

    // 会话失效提醒：用户点过「稍后」后本次失效不再重复提醒
    ref.listen<int>(sessionExpiredSignalProvider, (prev, next) {
      if (next == 0 || next == prev) return;
      _handleSessionExpired();
      ref.read(sessionExpiredSignalProvider.notifier).state = 0;
    });

    return MaterialApp(
      title: '海畔',
      debugShowCheckedModeBanner: false,
      navigatorKey: _navKey,
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: settings.themeMode,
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
        return Material(
          type: MaterialType.transparency,
          child: InkBackground(
            child: MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(settings.fontSizeScale)),
              child: child!,
            ),
          ),
        );
      },
      // 会话状态切换（启动页/登录/主页）平滑过渡
      home: AnimatedSwitcher(
        duration: InkMotion.normal,
        switchInCurve: InkMotion.standard,
        switchOutCurve: Curves.easeInCubic,
        transitionBuilder: (child, anim) => FadeTransition(
          opacity: anim,
          child: SlideTransition(
            position: Tween(
              begin: const Offset(0, 0.02),
              end: Offset.zero,
            ).animate(anim),
            child: child,
          ),
        ),
        child: switch (session.status) {
          SessionStatus.unknown => const KeyedSubtree(
            key: ValueKey('splash'),
            child: _SplashPage(),
          ),
          // 游客或会话失效暂留 → 一直停留主页面；真正退出登录才回登录页
          SessionStatus.loggedOut =>
            session.browsing
                ? const KeyedSubtree(key: ValueKey('home'), child: HomeShell())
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

class _SplashPage extends StatelessWidget {
  const _SplashPage();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(22),
              child: Image.asset(
                'assets/app_icon.png',
                width: 76,
                height: 76,
                fit: BoxFit.cover,
              ),
            ),
            const SizedBox(height: InkSpacing.xl),
            Text('海畔', style: context.tsTitle),
            const SizedBox(height: InkSpacing.xl),
            SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: Theme.of(context).colorScheme.primary,
              ),
            ),
          ],
        ),
      ),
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
