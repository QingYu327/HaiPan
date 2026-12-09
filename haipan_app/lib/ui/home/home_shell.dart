import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../api/update_api.dart';
import '../../api/usage_api.dart';
import '../../providers/data_providers.dart';
import '../../providers/session_provider.dart';
import '../../providers/settings_provider.dart';
import '../../theme/ink_page_transition.dart';
import '../../util/app_log.dart';
import '../../util/lesson_notifier.dart';
import '../../util/notify_target.dart';
import '../../util/startup_gate.dart';
import '../../theme/ink_tokens.dart';
import '../academic/academic_page.dart';
import '../life/life_page.dart';
import '../profile/profile_page.dart';
import '../study/study_page.dart';
import '../profile/update_page.dart';
import '../timetable/timetable_page.dart';
import '../widgets/app_icons.dart';
import '../widgets/ink_dialog.dart';
import '../widgets/ink_page.dart';
import '../widgets/ink_shell.dart';
import '../widgets/permission_prompt.dart';
import 'access_denied_page.dart';

/// 主壳：水墨悬浮胶囊导航 + 5 个页面（含云端准入校验）。
class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key});

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell>
    with WidgetsBindingObserver {
  final _shellKey = GlobalKey<InkAppShellState>();

  static const List<Widget> _pages = [
    TimetablePage(),
    StudyPage(),
    AcademicPage(),
    LifePage(),
    ProfilePage(),
  ];

  // 通知点击跳转：从原生读取目标 tab 与课程/考试标识
  static const _navCh = MethodChannel('cn.gdou.xiuhong/nav');
  int? _pendingPage;

  Timer? _importTimer;
  bool _importBusy = false;
  bool _importOpen = false;
  bool _permScheduled = false;
  bool _updateChecked = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncPage();
      // 公告、反馈批阅与更新提示串行，避免多个弹窗叠在一起
      StartupGate.run(_checkNoticeOnLaunch)
          .then((_) => StartupGate.run(_checkFeedbackOnLaunch))
          .then((_) {
            if (mounted) StartupGate.run(_checkUpdateOnLaunch);
          });
    });
  }

  @override
  void dispose() {
    _importTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _syncPage();
  }

  /// 读取通知点击带来的目标：切到对应 tab，并记录课程/考试标识供页面直达详情
  Future<void> _syncPage() async {
    try {
      final raw = await _navCh.invokeMethod<Map>('getLaunchTarget');
      if (!mounted) return;
      if (raw != null) {
        final target = NotifyTarget.fromMap(raw);
        AppLog.d('提醒诊断', '通知点击 → ${target.logText}');
        // 真正的空 intent（没有 kind/id、也没有页码）不是点通知；
        // 但桌面小组件只带 page（如考试区 page=1 + studyTab=1），不能拦掉。
        if (target.kind.isEmpty &&
            target.id == 0 &&
            target.studyTab < 0 &&
            target.page <= 0) {
          AppLog.d('提醒诊断', '空的通知目标，忽略');
          return;
        }
        ref.read(notifyTargetProvider.notifier).state = target;
        // 考试提醒直达合并后的「学业」页；page=2 现在是「修读」，不再纠正
        if (target.isExam || target.studyTab == 1) {
          ref.read(studyTabProvider.notifier).state = 1;
          _pendingPage = 1;
        } else {
          _pendingPage = target.page;
        }
        _tryGo();
        return;
      }
      // 兼容仅带 page 的旧通知
      final page = await _navCh.invokeMethod<int>('getLaunchPage') ?? -1;
      if (page < 0 || page > 4 || !mounted) return;
      _pendingPage = page;
      _tryGo();
    } catch (_) {
      // 原生方法不可用时忽略
    }
  }

  /// shell 尚未构建（准入校验中/启动页）时保留目标，构建完成后补跳
  void _tryGo() {
    final page = _pendingPage;
    if (page == null) return;
    final state = _shellKey.currentState;
    if (state == null) return;
    state.goTo(page);
    _pendingPage = null;
  }

  @override
  Widget build(BuildContext context) {
    // APP 准入：默认禁止，管理员开通后可用；未登录/游客不拦截。
    final access = ref.watch(appAccessProvider);
    final session = ref.watch(sessionProvider);
    final timetable = ref.watch(timetableProvider);
    // 常驻同步桌面小组件（今日课表 + 考试倒计时）
    ref.watch(homeWidgetSyncProvider);
    // 登录后首屏导入：权限校验与课表拉取期间弹出步骤明确的进度，避免只剩角落转圈
    final importing =
        session.status == SessionStatus.loggedIn &&
        (access.isLoading ||
            (timetable.isLoading && timetable.valueOrNull == null));
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncImport(importing));
    // 导入结束（或缓存命中直接进入）后再弹权限引导，避免两个弹窗撞在一起。
    if (!importing && session.status == SessionStatus.loggedIn) {
      _schedulePermissionAfterImport();
    }
    return access.when(
      loading: () => const AccessChecking(),
      error: (_, _) => const AccessDeniedPage(),
      data: (allowed) => allowed ? _buildShell() : const AccessDeniedPage(),
    );
  }

  /// 启动后静默检查更新：等首屏导入结束再问，避免和进度弹窗抢同一层。
  Future<void> _checkUpdateOnLaunch() async {
    if (_updateChecked) return;
    if (!mounted) return;
    if (ref.read(settingsProvider).demoMode) return;
    _updateChecked = true;
    await Future<void>.delayed(const Duration(seconds: 2));
    // 首屏导入（含登录态拉课表）期间先让路，最多等 10 秒
    for (var i = 0; i < 20 && _importBusy; i++) {
      if (!mounted) return;
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    if (!mounted) return;
    try {
      final gates = await ref.read(featureGatesProvider.future);
      if (gates[UsageTracker.gateUpdateBlock] == true) return;
    } catch (_) {
      // 门控查询失败不影响检查
    }
    try {
      final r = await ref.read(updateApiProvider).checkLatest();
      if (!mounted || !r.hasUpdate || r.downloadUrl.isEmpty) return;
      AppLog.d('更新', '启动检测到新版本 v${r.version}（当前 v$appVersionLabel）');
      final go = await showInkDialog(
        context,
        title: '发现新版本 v${r.version}',
        message: '修复问题并改进使用体验，是否前往更新？',
        cancelText: '稍后',
        confirmText: '去更新',
      );
      if (!go || !mounted) return;
      await Navigator.of(
        context,
        rootNavigator: true,
      ).push(InkPageRoute(builder: (_) => const UpdatePage()));
    } catch (e) {
      AppLog.d('更新', '启动检查更新跳过：$e');
    }
  }

  /// 启动后拉取云端公告：同一条公告（时间 + 内容）只弹一次。
  /// 首次登录公告（新用户引导）单独一条通道，只对首次在本设备登录的学号弹一次。
  Future<void> _checkNoticeOnLaunch() async {
    if (!mounted) return;
    if (ref.read(settingsProvider).demoMode) return;
    final session = ref.read(sessionProvider);
    final xh = session.student.xh.trim().isNotEmpty
        ? session.student.xh.trim()
        : session.savedUsername.trim();
    if (xh.isEmpty) return;
    await Future<void>.delayed(const Duration(seconds: 1));
    // 首屏导入弹窗期间让路，避免两个弹层叠在一起
    for (var i = 0; i < 20 && _importBusy; i++) {
      if (!mounted) return;
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    final notices = await UsageTracker.fetchNotices(xh);
    if (!mounted) return;
    final prefs = await SharedPreferences.getInstance();

    // 1) 首次登录公告：服务端在该学号首次登记本设备时打过标记
    final first = notices.first;
    if (first != null && await UsageTracker.takeFirstLoginPending(xh)) {
      if (!mounted) return;
      AppLog.d('公告', '展示首次登录公告（${first.text.length} 字）');
      await showInkDialog(
        context,
        title: '欢迎使用海畔',
        message: first.text,
        confirmText: '开始使用',
        showCancel: false,
        messageAlign: TextAlign.start,
        width: 300,
      );
      if (!mounted) return;
    }

    // 2) 全量公告：同一条只弹一次
    final notice = notices.notice;
    if (notice == null || !mounted) return;
    final key = '${notice.at}:${notice.text.hashCode}';
    if (prefs.getString('notice.seen') == key) return;
    AppLog.d('公告', '展示公告（${notice.text.length} 字）');
    await showInkDialog(
      context,
      title: '公告',
      message: notice.text,
      confirmText: '我知道了',
      showCancel: false,
      messageAlign: TextAlign.start,
      width: 300,
    );
    await prefs.setString('notice.seen', key);
    AppLog.d('公告', '公告已读，不再重复展示');
  }

  /// 启动后拉取自己的反馈批阅结果：有未读回复时弹窗 + 本地通知，
  /// 展示后立即回执已读，避免每次启动重复提醒。
  Future<void> _checkFeedbackOnLaunch() async {
    // 启动串行队列可能在首页已销毁后才轮到这一步
    if (!mounted) return;
    if (ref.read(settingsProvider).demoMode) return;
    final session = ref.read(sessionProvider);
    final xh = session.student.xh.trim().isNotEmpty
        ? session.student.xh.trim()
        : session.savedUsername.trim();
    if (xh.isEmpty) return;
    final r = await UsageTracker.fetchFeedback(xh);
    if (!r.ok || !mounted) return;
    final unread = r.list.where((t) => t.unread).toList();
    if (unread.isEmpty || !mounted) return;
    String line(FeedbackThread t) {
      final text = t.text.replaceAll('\n', ' ');
      final brief = text.length > 18 ? '${text.substring(0, 18)}…' : text;
      final reply = t.hasReply
          ? t.reply
          : switch (t.status) {
              'accepted' => '你的建议已被接受',
              'rejected' => '该建议暂未采纳',
              _ => '管理员已处理',
            };
      return '「$brief」\n$reply';
    }

    final body = line(unread.first);
    AppLog.d('反馈', '展示 ${unread.length} 条批阅结果');
    try {
      await LessonNotifier.notifyNow(
        id: 905,
        title: '你的反馈有新回复',
        body: body.replaceAll('\n', ' '),
        page: 4,
      );
    } catch (_) {
      // 通知权限不可用时仍保留应用内弹窗
    }
    if (!mounted) return;
    await showInkDialog(
      context,
      title: '反馈有新回复',
      message: unread.take(3).map(line).join('\n\n'),
      confirmText: '我知道了',
      showCancel: false,
      messageAlign: TextAlign.start,
      width: 300,
    );
    for (final t in unread) {
      await UsageTracker.markFeedbackRead(xh, t.id);
    }
  }

  /// 导入进度弹窗：延迟 400ms 再弹出，避免缓存命中时一闪而过。
  void _syncImport(bool busy) {
    if (busy == _importBusy) return;
    _importBusy = busy;
    if (busy) {
      _importTimer ??= Timer(const Duration(milliseconds: 400), () {
        _importTimer = null;
        if (!mounted || !_importBusy || _importOpen) return;
        _importOpen = true;
        showDialog<void>(
          context: context,
          barrierDismissible: false,
          useRootNavigator: true,
          builder: (_) => const _ImportDialog(),
        ).whenComplete(() => _importOpen = false);
      });
    } else {
      _importTimer?.cancel();
      _importTimer = null;
      if (_importOpen) {
        _importOpen = false;
        final nav = Navigator.of(context, rootNavigator: true);
        if (nav.canPop()) nav.pop();
      }
      _schedulePermissionAfterImport();
    }
  }

  /// 导入弹窗关闭后，再延迟一点弹权限引导；导入重新开始时取消本轮。
  void _schedulePermissionAfterImport() {
    if (_permScheduled) return;
    _permScheduled = true;
    Future<void>.delayed(const Duration(milliseconds: 500), () async {
      if (!mounted) return;
      if (_importBusy) {
        _permScheduled = false;
        return;
      }
      if (ref.read(sessionProvider).status != SessionStatus.loggedIn) return;
      if (await permissionPrompted()) return;
      if (!mounted) return;
      await StartupGate.run(() => showPermissionPrompt(context));
    });
  }

  Widget _buildShell() {
    // 准入校验/启动页期间收到通知跳转时，shell 就绪后补跳目标 tab
    WidgetsBinding.instance.addPostFrameCallback((_) => _tryGo());
    return InkAppShell(
      key: _shellKey,
      items: const [
        InkNavItem(
          label: '课表',
          icon: AppIcons.timetable,
          selectedIcon: AppIcons.timetableActive,
        ),
        InkNavItem(
          label: '学业',
          icon: AppIcons.grade,
          selectedIcon: AppIcons.gradeActive,
        ),
        InkNavItem(
          label: '修读',
          icon: AppIcons.academic,
          selectedIcon: AppIcons.academicActive,
        ),
        InkNavItem(
          label: '生活',
          icon: AppIcons.bolt,
          selectedIcon: AppIcons.bolt,
        ),
        InkNavItem(
          label: '我的',
          icon: AppIcons.profile,
          selectedIcon: AppIcons.profileActive,
        ),
      ],
      pages: _pages,
      onChanged: (i) => ref.read(shellTabProvider.notifier).state = i,
    );
  }
}

/// 登录后首屏导入进度：把"权限校验 → 课表 → 其他数据"显式列出来，
/// 完成时由 HomeShell 自动关闭，不阻断操作。
class _ImportDialog extends ConsumerWidget {
  const _ImportDialog();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final access = ref.watch(appAccessProvider);
    final timetable = ref.watch(timetableProvider);
    final accessDone = access.hasValue || access.hasError;
    final timetableDone = timetable.hasValue || timetable.hasError;
    final info = context.ink.info;
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: InkCard(
        padding: EdgeInsets.zero,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.all(InkSpacing.xl),
              decoration: BoxDecoration(
                color: info.withValues(alpha: 0.08),
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(InkRadius.card),
                ),
              ),
              child: Row(
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: info.withValues(alpha: 0.14),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(Icons.sync_rounded, color: info, size: 22),
                  ),
                  const SizedBox(width: InkSpacing.m),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('正在导入', style: context.tsTitle),
                        const SizedBox(height: 4),
                        Text(
                          '首次登录需要同步课表与学期信息',
                          style: context.tsCaption,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                InkSpacing.xl,
                InkSpacing.l,
                InkSpacing.xl,
                InkSpacing.xl,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _step(
                    context,
                    '校验访问权限',
                    '确认当前账号可以使用海畔',
                    accessDone ? 1 : 0,
                  ),
                  const SizedBox(height: InkSpacing.m),
                  _step(
                    context,
                    '导入课表与学期信息',
                    '同步本学期课程、周次与开学日',
                    timetableDone ? 1 : (accessDone ? 0 : -1),
                  ),
                  const SizedBox(height: InkSpacing.l),
                  Text(
                    '成绩与考试会在后台继续加载，完成后自动进入',
                    style: context.tsSecondary,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// state：-1 等待、0 进行中、1 完成
  Widget _step(
    BuildContext context,
    String title,
    String subtitle,
    int state,
  ) {
    final done = state == 1;
    final active = state == 0;
    final color = done
        ? context.ink.success
        : active
        ? context.ink.info
        : context.ink.secondaryLabel;
    final Widget leading;
    if (done) {
      leading = Icon(Icons.check_circle_rounded, size: 20, color: color);
    } else if (active) {
      leading = SizedBox(
        width: 16,
        height: 16,
        child: CircularProgressIndicator(strokeWidth: 2, color: color),
      );
    } else {
      leading = Icon(Icons.radio_button_unchecked, size: 20, color: color);
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(width: 20, height: 20, child: Center(child: leading)),
        const SizedBox(width: InkSpacing.s),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: context.tsBodyStrong.copyWith(
                  color: done || active ? null : context.ink.secondaryLabel,
                ),
              ),
              const SizedBox(height: 2),
              Text(subtitle, style: context.tsSecondary),
            ],
          ),
        ),
      ],
    );
  }
}
