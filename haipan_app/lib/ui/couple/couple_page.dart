import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../api/couple_api.dart';
import '../../models/couple_models.dart';
import '../../providers/data_providers.dart';
import '../../providers/session_provider.dart';
import '../../design_system/components/app_sheet.dart';
import '../../theme/ink_tokens.dart';
import '../../util/app_log.dart';
import '../widgets/app_icons.dart';
import '../widgets/common.dart';
import '../widgets/ink_dialog.dart';
import '../widgets/ink_notice.dart';
import '../widgets/ink_page.dart';
import '../widgets/ink_stagger.dart';

/// 情侣课表：6 位配对码建立一对一绑定，仅同步课名/时间/地点/周次。
class CouplePage extends ConsumerStatefulWidget {
  const CouplePage({super.key});

  @override
  ConsumerState<CouplePage> createState() => _CouplePageState();
}

class _CouplePageState extends ConsumerState<CouplePage> {
  static const _nickKey = kCoupleNicknameKey;

  final _codeCtrl = TextEditingController();
  bool _loading = true;
  bool _busy = false;
  CoupleStatus? _status;
  String _nickname = 'TA';
  String? _code;
  Timer? _codeTimer;
  Timer? _pairPoll;
  int _codeLeft = 0;
  bool _codeDialogOpen = false; // 配对码弹窗是否仍在前台

  @override
  void initState() {
    super.initState();
    _loadNickname();
    // 首帧后再刷新：_refresh 失败时会弹提示，直接放在 initState
    // 会在构建期插入 Overlay，触发 setState during build。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _refresh();
    });
  }

  @override
  void dispose() {
    _codeTimer?.cancel();
    _pairPoll?.cancel();
    CoupleApi.stopAll();
    _codeCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadNickname() async {
    final p = await SharedPreferences.getInstance();
    final name = p.getString(_nickKey);
    if (mounted && name != null && name.trim().isNotEmpty) {
      setState(() => _nickname = name.trim());
    }
  }

  String get _xh => ref.read(sessionProvider).student.xh.trim();

  Future<bool> _refresh({bool forceSync = false, bool fromPull = false}) async {
    if (_busy) return false;
    setState(() => _busy = true);
    try {
      if (_xh.isEmpty) throw const CoupleException('no_login', '请先登录后再使用情侣课表');
      var status = await CoupleApi.status(_xh);
      if (status.paired) {
        final timetable = await ref.read(timetableProvider.future);
        final mine = coupleCoursesOf(timetable.courses);
        await CoupleApi.setMyCourses(mine);
        await CoupleApi.startSyncListener();
        if (forceSync) {
          await CoupleApi.sync(_xh, mine);
          AppLog.d('情侣课表', '已同步我的课表 ${mine.length} 门');
          // 同步会写入新的更新时刻，重读状态让页面上的时间戳立即刷新
          status = await CoupleApi.status(_xh);
        }
      } else {
        await CoupleApi.stopSyncListener();
      }
      if (!mounted) return false;
      setState(() {
        _status = status;
        _loading = false;
      });
      return true;
    } on CoupleException catch (e) {
      if (!mounted) return false;
      setState(() => _loading = false);
      if (fromPull) rethrow;
      showInkToast(context, e.message, error: true);
      return false;
    } catch (e) {
      AppLog.e('情侣课表', '刷新失败：${AppLog.brief(e)}');
      if (!mounted) return false;
      setState(() => _loading = false);
      if (fromPull) rethrow;
      showInkToast(context, '局域网操作失败，请检查双方网络后重试', error: true);
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _syncNow() async {
    final ok = await _refresh(forceSync: true);
    if (ok && mounted) showInkToast(context, '课表已同步');
  }

  Future<void> _createCode() async {
    if (_busy) return;
    if (_xh.isEmpty) {
      showInkToast(context, '请先登录后再使用情侣课表');
      return;
    }
    setState(() => _busy = true);
    final sw = Stopwatch()..start();
    try {
      final timetable = await ref.read(timetableProvider.future);
      final mine = coupleCoursesOf(timetable.courses);
      final code = await CoupleApi.createCode(_xh, mine);
      AppLog.feature(
        '情侣配对',
        ok: true,
        ms: sw.elapsedMilliseconds,
        detail: '发起配对码 ${mine.length} 门课',
      );
      if (!mounted) return;
      setState(() {
        _code = code;
        _codeLeft = 600;
      });
      _startCodeTimer();
      _startPairPoll();
      await _showCodeDialog(code);
    } on CoupleException catch (e) {
      AppLog.feature(
        '情侣配对',
        ok: false,
        ms: sw.elapsedMilliseconds,
        detail: e.message,
      );
      if (mounted) showInkToast(context, e.message, error: true);
    } catch (e) {
      AppLog.feature(
        '情侣配对',
        ok: false,
        ms: sw.elapsedMilliseconds,
        detail: AppLog.brief(e),
      );
      if (mounted) showInkToast(context, '发起失败，请检查网络后重试', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _startPairPoll() {
    _pairPoll?.cancel();
    _pairPoll = Timer.periodic(const Duration(seconds: 2), (t) async {
      if (!mounted) return t.cancel();
      final s = await CoupleApi.status(_xh);
      if (!s.paired) return;
      t.cancel();
      _codeTimer?.cancel();
      if (!mounted) return;
      setState(() {
        _code = null;
        _codeLeft = 0;
      });
      // 对方已完成配对：自动收起仍在展示的配对码弹窗
      if (_codeDialogOpen && mounted) {
        _codeDialogOpen = false;
        Navigator.of(context).pop();
      }
      showInkToast(context, '配对成功');
      setState(() => _busy = false);
      await _refresh();
    });
  }

  void _startCodeTimer() {
    _codeTimer?.cancel();
    _codeTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return t.cancel();
      if (_codeLeft <= 1) {
        t.cancel();
        _pairPoll?.cancel();
        CoupleApi.cancelPairing();
        setState(() {
          _code = null;
          _codeLeft = 0;
        });
      } else {
        setState(() => _codeLeft -= 1);
      }
    });
  }

  /// 取消配对：停止轮询与倒计时，并通知服务端作废配对码。
  /// 之前只能退出页面才能停止配对服务，这里给一个显式出口。
  Future<void> _cancelPairing() async {
    _pairPoll?.cancel();
    _codeTimer?.cancel();
    unawaited(CoupleApi.cancelPairing());
    if (!mounted) return;
    setState(() {
      _code = null;
      _codeLeft = 0;
    });
    showInkToast(context, '已取消配对');
  }

  Future<void> _showCodeDialog(String code) async {
    _codeDialogOpen = true;
    try {
      await showFitSheet<void>(
        context: context,
        title: '配对码',
        builder: (ctx) => Padding(
          padding: const EdgeInsets.fromLTRB(
            InkSpacing.xl,
            0,
            InkSpacing.xl,
            InkSpacing.xl,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // 大号等宽数字是这张半弹窗的主体，左右留白交给外层 padding
              SelectableText(
                code,
                style: context.tabular.copyWith(
                  fontSize: 38,
                  letterSpacing: 10,
                  fontWeight: FontWeight.w700,
                  color: context.scheme.primary,
                ),
              ),
              const SizedBox(height: InkSpacing.m),
              Text(
                '10 分钟内有效。请让对方连接同一 Wi-Fi 或热点，'
                '在情侣课表页输入配对码。',
                textAlign: TextAlign.center,
                style: context.tsSecondary,
              ),
              const SizedBox(height: InkSpacing.xl),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () {
                        Navigator.pop(ctx);
                        _cancelPairing();
                      },
                      child: const Text('取消配对'),
                    ),
                  ),
                  const SizedBox(width: InkSpacing.m),
                  Expanded(
                    child: FilledButton(
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: code));
                        if (ctx.mounted) Navigator.pop(ctx);
                        if (mounted) showInkToast(context, '配对码已复制');
                      },
                      child: const Text('复制'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    } finally {
      _codeDialogOpen = false;
    }
  }

  Future<void> _bind() async {
    if (_xh.isEmpty) {
      showInkToast(context, '请先登录后再使用情侣课表');
      return;
    }
    final code = _codeCtrl.text.trim();
    if (!RegExp(r'^\d{6}$').hasMatch(code)) {
      showInkToast(context, '请输入 6 位数字配对码');
      return;
    }
    if (_busy) return;
    setState(() => _busy = true);
    final sw = Stopwatch()..start();
    try {
      final timetable = await ref.read(timetableProvider.future);
      final mine = coupleCoursesOf(timetable.courses);
      await CoupleApi.bind(_xh, code, mine);
      AppLog.feature(
        '情侣配对',
        ok: true,
        ms: sw.elapsedMilliseconds,
        detail: '加入配对码 ${mine.length} 门课',
      );
      _codeCtrl.clear();
      if (!mounted) return;
      showInkToast(context, '配对成功');
      // 先结束忙碌态，否则 _refresh 会被 _busy 守卫直接跳过，
      // 导致绑定成功后页面仍停留在未配对状态。
      setState(() => _busy = false);
      await _refresh();
    } on CoupleException catch (e) {
      AppLog.feature(
        '情侣配对',
        ok: false,
        ms: sw.elapsedMilliseconds,
        detail: e.message,
      );
      if (mounted) showInkToast(context, e.message, error: true);
    } catch (e) {
      AppLog.feature(
        '情侣配对',
        ok: false,
        ms: sw.elapsedMilliseconds,
        detail: AppLog.brief(e),
      );
      if (mounted) showInkToast(context, '加入失败，请确认双方在同一网络', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _unbind() async {
    final ok = await showInkDialog(
      context,
      title: '解除配对',
      message: '解除后本机将清除对方课表，需要重新配对才能继续同步。',
      confirmText: '解除',
      danger: true,
    );
    if (!ok || _busy) return;
    setState(() => _busy = true);
    try {
      await CoupleApi.unbind(_xh);
      if (!mounted) return;
      showInkToast(context, '已解除配对');
      setState(() {
        _status = const CoupleStatus(paired: false);
        _code = null;
      });
    } on CoupleException catch (e) {
      if (mounted) showInkToast(context, e.message, error: true);
    } catch (e) {
      AppLog.e('情侣课表', '解除配对失败：${AppLog.brief(e)}');
      if (mounted) showInkToast(context, '解除失败，请稍后重试', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _editNickname() async {
    // 输入框不持有外部 controller：弹窗退场动画期间仍会 build，
    // await 返回后立即 dispose 会触发依赖断言崩溃。
    var text = _nickname;
    final name = await showFitSheet<String>(
      context: context,
      title: '对方昵称',
      builder: (ctx) => Padding(
        // 半弹窗自身不随键盘上移，用 viewInsets 补足底部，避免按钮被遮住
        padding: EdgeInsets.fromLTRB(
          InkSpacing.xl,
          0,
          InkSpacing.xl,
          InkSpacing.xl + MediaQuery.viewInsetsOf(ctx).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextFormField(
              initialValue: _nickname,
              maxLength: 12,
              autofocus: true,
              textInputAction: TextInputAction.done,
              onChanged: (v) => text = v,
              onFieldSubmitted: (v) => Navigator.pop(ctx, v.trim()),
              decoration: const InputDecoration(
                hintText: '仅保存在本机，默认 TA',
                counterText: '',
                isDense: true,
              ),
            ),
            const SizedBox(height: InkSpacing.l),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('取消'),
                  ),
                ),
                const SizedBox(width: InkSpacing.m),
                Expanded(
                  child: FilledButton(
                    onPressed: () => Navigator.pop(ctx, text.trim()),
                    child: const Text('保存'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    if (name == null || name.isEmpty || name == _nickname) return;
    final p = await SharedPreferences.getInstance();
    await p.setString(_nickKey, name);
    if (mounted) {
      setState(() => _nickname = name);
      showInkToast(context, '昵称已保存');
    }
  }

  @override
  Widget build(BuildContext context) {
    return InkPageScaffold(
      showBack: true,
      title: '情侣课表',
      body: _loading
          ? const Padding(
              padding: EdgeInsets.all(InkSpacing.xxl),
              child: Center(child: CircularProgressIndicator()),
            )
          : InkRefresh(
              onRefresh: () async {
                await _refresh(forceSync: true, fromPull: true);
              },
              successMessage: '情侣课表已刷新',
              child: ListView(
                primary: false,
                physics: const AlwaysScrollableScrollPhysics(),
                padding: EdgeInsets.fromLTRB(
                  0,
                  0,
                  0,
                  inkPagePadding(context).bottom,
                ),
                children: [
                  if (_status?.paired != true) ...[
                    InkStaggerIn(index: 0, child: _introCard(context)),
                    const InkStaggerIn(
                      index: 1,
                      child: InkSectionHeader(title: '使用对方的配对码'),
                    ),
                    InkStaggerIn(index: 2, child: _bindCard(context)),
                  ] else ...[
                    InkStaggerIn(index: 0, child: _pairCard(context)),
                    if (_status!.partnerStale)
                      InkStaggerIn(index: 1, child: _staleNote(context)),
                    const SizedBox(height: InkSpacing.l),
                  ],
                ],
              ),
            ),
    );
  }

  Widget _introCard(BuildContext context) {
    final cs = context.scheme;
    return InkCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _roundIcon(context, AppIcons.partnerHeart),
              const SizedBox(width: InkSpacing.m),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [Text('和 TA 的课表放在一起', style: context.tsBodyStrong)],
                ),
              ),
            ],
          ),
          const SizedBox(height: InkSpacing.l),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Row(
              children: [
                _stepPill(context, '1', '生成配对码'),
                const _StepArrow(),
                _stepPill(context, '2', '对方输入'),
                const _StepArrow(),
                _stepPill(context, '3', '自动同步'),
              ],
            ),
          ),
          const SizedBox(height: InkSpacing.l),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: _busy ? null : _createCode,
              icon: const Icon(Icons.link_rounded, size: 18),
              label: Text(_code == null ? '生成配对码' : '重新生成配对码'),
            ),
          ),
          if (_code != null) ...[
            const SizedBox(height: InkSpacing.m),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(16, 12, 6, 12),
              decoration: BoxDecoration(
                color: cs.primary.withValues(
                  alpha: context.isDark ? 0.16 : 0.06,
                ),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Column(
                children: [
                  Text('配对码', style: context.tsCaption),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        _code!,
                        style: context.tabular.copyWith(
                          fontSize: 32,
                          letterSpacing: 7,
                          fontWeight: FontWeight.w700,
                          color: cs.primary,
                        ),
                      ),
                      IconButton(
                        tooltip: '复制',
                        onPressed: () async {
                          await Clipboard.setData(ClipboardData(text: _code!));
                          if (context.mounted) {
                            showInkToast(context, '配对码已复制');
                          }
                        },
                        icon: const Icon(AppIcons.copy, size: 19),
                      ),
                    ],
                  ),
                  Text(
                    '剩余 ${(_codeLeft ~/ 60)}:${(_codeLeft % 60).toString().padLeft(2, '0')}',
                    style: context.tsCaption,
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _bindCard(BuildContext context) {
    return InkCard(
      child: Column(
        children: [
          TextField(
            controller: _codeCtrl,
            keyboardType: TextInputType.number,
            maxLength: 6,
            textAlign: TextAlign.center,
            style: context.tabular.copyWith(
              fontSize: 22,
              letterSpacing: 8,
              fontWeight: FontWeight.w600,
            ),
            onSubmitted: (_) => _bind(),
            decoration: const InputDecoration(
              hintText: '6 位数字',
              counterText: '',
            ),
          ),
          const SizedBox(height: InkSpacing.m),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: _busy ? null : _bind,
              child: Text(_busy ? '处理中…' : '加入配对'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _pairCard(BuildContext context) {
    final cs = context.scheme;
    return InkCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _roundIcon(context, AppIcons.partnerHeart),
              const SizedBox(width: InkSpacing.m),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('与 $_nickname 已配对', style: context.tsBodyStrong),
                  ],
                ),
              ),
              IconButton(
                tooltip: '修改昵称',
                onPressed: _editNickname,
                icon: const Icon(AppIcons.edit, size: 19),
              ),
            ],
          ),
          const SizedBox(height: InkSpacing.m),
          Row(
            children: [
              Expanded(
                child: _syncStamp(
                  context,
                  icon: AppIcons.timetable,
                  label: '我',
                  time: _fmtUpdated(_status!.myUpdatedAt),
                ),
              ),
              const SizedBox(width: InkSpacing.s),
              Expanded(
                child: _syncStamp(
                  context,
                  icon: AppIcons.partnerHeart,
                  label: _nickname,
                  time: _fmtUpdated(_status!.partnerUpdatedAt),
                ),
              ),
            ],
          ),
          const SizedBox(height: InkSpacing.m),
          Row(
            children: [
              Expanded(
                child: FilledButton.tonalIcon(
                  onPressed: _busy ? null : _syncNow,
                  icon: const Icon(AppIcons.refresh, size: 17),
                  label: Text(_busy ? '同步中…' : '同步课表'),
                ),
              ),
              const SizedBox(width: InkSpacing.s),
              OutlinedButton(
                onPressed: _busy ? null : _unbind,
                style: OutlinedButton.styleFrom(
                  foregroundColor: cs.error,
                  side: BorderSide(color: cs.error.withValues(alpha: 0.4)),
                ),
                child: const Text('解除配对'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _roundIcon(BuildContext context, IconData icon) {
    final cs = context.scheme;
    return Container(
      width: 38,
      height: 38,
      decoration: BoxDecoration(
        color: cs.primary.withValues(alpha: context.isDark ? 0.18 : 0.09),
        shape: BoxShape.circle,
      ),
      child: Icon(icon, size: 20, color: cs.primary),
    );
  }

  Widget _stepPill(BuildContext context, String number, String label) {
    final cs = context.scheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
      decoration: BoxDecoration(
        color: context.ink.groupedBackground,
        borderRadius: BorderRadius.circular(InkRadius.pill),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 16,
            height: 16,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: cs.primary.withValues(alpha: context.isDark ? 0.22 : 0.12),
              shape: BoxShape.circle,
            ),
            child: Text(
              number,
              style: context.tsCaption.copyWith(
                fontSize: 10,
                height: 1,
                fontWeight: FontWeight.w700,
                color: cs.primary,
              ),
            ),
          ),
          const SizedBox(width: 5),
          Text(label, style: context.tsCaption.copyWith(fontSize: 11)),
        ],
      ),
    );
  }

  Widget _syncStamp(
    BuildContext context, {
    required IconData icon,
    required String label,
    required String time,
  }) {
    final cs = context.scheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: context.ink.groupedBackground,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 14, color: cs.primary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.tsCaption.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            time,
            style: context.tsCaption.copyWith(
              fontSize: 11.5,
              color: context.ink.secondaryLabel,
            ),
          ),
        ],
      ),
    );
  }

  Widget _staleNote(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: InkSpacing.s),
      child: InkCard(
        tone: InkTone.warning,
        child: Text(
          '对方课表超过 7 天未同步，首页的 TA 课程可能不是最新。',
          style: context.tsSecondary.copyWith(height: 1.5),
        ),
      ),
    );
  }

  String _fmtUpdated(int ms) {
    if (ms <= 0) return '尚未同步';
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final hm = '${two(d.hour)}:${two(d.minute)}';
    if (d.year == now.year && d.month == now.month && d.day == now.day) {
      return '今天 $hm';
    }
    return '${d.month}/${d.day} $hm';
  }
}

class _StepArrow extends StatelessWidget {
  const _StepArrow();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Icon(
        AppIcons.chevronRight,
        size: 13,
        color: context.ink.secondaryLabel,
      ),
    );
  }
}
