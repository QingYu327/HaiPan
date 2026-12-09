import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/update_api.dart' show appVersion;
import '../../api/usage_api.dart';
import '../../providers/session_provider.dart';
import '../../theme/ink_tokens.dart';
import '../../util/app_log.dart';
import '../widgets/app_icons.dart';
import '../widgets/ink_dialog.dart';
import '../widgets/ink_notice.dart';
import '../widgets/ink_page.dart';

/// 意见反馈：在线提交（NAS 存储 + 管理员批阅）与邮件反馈双通道。
class FeedbackPage extends ConsumerStatefulWidget {
  const FeedbackPage({super.key});

  @override
  ConsumerState<FeedbackPage> createState() => _FeedbackPageState();
}

class _FeedbackPageState extends ConsumerState<FeedbackPage> {
  static const _appChannel = MethodChannel('cn.gdou.xiuhong/app');

  static const String email = 'feedback@example.com';
  static const String subjectTemplate = '【海畔反馈】问题简述';
  static const String bodyTemplate = '问题描述：\n';

  final _controller = TextEditingController();
  final _inputFocus = FocusNode();
  final _editorKey = GlobalKey();
  bool _sending = false;
  bool _loading = true;
  bool _mailBusy = false;
  List<FeedbackThread> _threads = const [];
  String _error = '';

  /// 与后端 `FEEDBACK_DAILY_LIMIT` 保持一致。
  static const int _dailyLimit = 5;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _controller.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  /// 今天已提交的条数（撤回后自动回退，可重新提交）。
  int get _todayCount {
    final now = DateTime.now();
    return _threads.where((t) {
      final d = t.time;
      return d.year == now.year && d.month == now.month && d.day == now.day;
    }).length;
  }

  String get _xh {
    final s = ref.read(sessionProvider);
    final xh = s.student.xh.trim();
    return xh.isNotEmpty ? xh : s.savedUsername.trim();
  }

  Future<void> _load() async {
    final xh = _xh;
    if (xh.isEmpty) {
      if (mounted) {
        setState(() {
          _loading = false;
          _threads = const [];
          _error = '登录后可查看反馈记录';
        });
      }
      return;
    }
    final r = await UsageTracker.fetchFeedback(xh);
    if (!mounted) return;
    setState(() {
      _loading = false;
      _threads = r.list;
      _error = r.ok ? '' : (r.error ?? '读取失败');
    });
    // 本次已看到回复：静默回执已读，下次启动不再重复提醒
    for (final t in r.list.where((t) => t.unread)) {
      unawaited(UsageTracker.markFeedbackRead(xh, t.id));
    }
  }

  Future<void> _submit() async {
    if (_sending) return;
    final text = _controller.text.trim();
    if (text.length < 2) {
      showInkToast(context, '请先填写反馈内容', error: true);
      return;
    }
    final xh = _xh;
    if (xh.isEmpty) {
      showInkToast(context, '请先登录后再提交反馈', error: true);
      return;
    }
    if (_todayCount >= _dailyLimit) {
      showInkToast(context, '今天已提交 $_dailyLimit 条反馈，请明天再试', error: true);
      return;
    }
    setState(() => _sending = true);
    final r = await UsageTracker.submitFeedback(xh, text);
    if (!mounted) return;
    setState(() => _sending = false);
    if (!r.ok) {
      showInkToast(context, r.error ?? '提交失败，请稍后再试', error: true);
      return;
    }
    _controller.clear();
    FocusScope.of(context).unfocus();
    showInkToast(context, '已提交，管理员处理后会通知你');
    final item = r.item;
    if (item != null) {
      setState(() => _threads = [item, ..._threads]);
    } else {
      await _load();
    }
  }

  /// 撤回尚未处理的反馈，把原文填回输入框方便修改后重新提交。
  Future<void> _withdraw(FeedbackThread thread) async {
    final confirmed = await showInkDialog(
      context,
      title: '撤回这条反馈？',
      message: '撤回后管理员将看不到这条内容，可修改后重新提交。',
      confirmText: '撤回并编辑',
    );
    if (!confirmed || !mounted) return;
    final r = await UsageTracker.withdrawFeedback(_xh, thread.id);
    if (!mounted) return;
    if (!r.ok) {
      showInkToast(context, r.error ?? '撤回失败，请稍后再试', error: true);
      return;
    }
    setState(() {
      _threads = _threads.where((t) => t.id != thread.id).toList();
      _controller.text = thread.text;
      _controller.selection = TextSelection.collapsed(
        offset: thread.text.length,
      );
    });
    showInkToast(context, '已撤回，修改后可重新提交');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final editor = _editorKey.currentContext;
      if (editor != null) {
        Scrollable.ensureVisible(
          editor,
          duration: InkMotion.normal,
          curve: InkMotion.standard,
        );
        _inputFocus.requestFocus();
      }
    });
  }

  Future<void> _copy(String text, String label) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    showInkToast(context, '$label已复制');
  }

  /// 自动采集设备/系统信息写进导出日志头部，用户不必手填机型、系统版本。
  Future<Map<String, String>> _collectDeviceInfo() async {
    final info = <String, String>{'App 版本': 'v$appVersion'};
    try {
      final d = await _appChannel.invokeMethod<Map>('deviceInfo');
      if (d != null) {
        void put(String label, String key) {
          final v = '${d[key] ?? ''}'.trim();
          if (v.isNotEmpty && v != 'null') info[label] = v;
        }

        put('厂商', 'manufacturer');
        put('品牌', 'brand');
        put('机型', 'model');
        put('设备代号', 'device');
        put('Android 版本', 'release');
        put('SDK', 'sdk');
        put('CPU 架构', 'abi');
        put('屏幕分辨率', 'screen');
        put('屏幕密度', 'density');
        put('应用版本号', 'version');
        put('构建号', 'build');
        put('语言', 'locale');
        put('时区', 'timezone');
      }
    } catch (_) {
      // 原生通道不可用时保留基础信息
    }
    final os = Platform.operatingSystem;
    if (os.isNotEmpty) info['系统'] = os;
    final osVersion = Platform.operatingSystemVersion;
    if (osVersion.isNotEmpty) info['系统版本'] = osVersion;
    return info;
  }

  /// 导出日志 → 调起邮件客户端并带上附件；失败时退回纯 mailto。
  Future<void> _sendWithLog() async {
    if (_mailBusy) return;
    AppLog.w('反馈', '点击「导出日志并发送邮件」');
    setState(() => _mailBusy = true);
    final deviceInfo = await _collectDeviceInfo();
    final logPath = await AppLog.exportForFeedback(extraInfo: deviceInfo);
    AppLog.w('反馈', '日志导出：${logPath ?? '失败'}');
    var ok = false;
    if (logPath != null) {
      try {
        ok =
            await _appChannel.invokeMethod<bool>('sendFeedbackMail', {
              'to': email,
              'subject': subjectTemplate,
              'body': '$bodyTemplate\n\n日志文件：见附件',
              'path': logPath,
            }) ??
            false;
      } catch (_) {
        // 通道不可用则走 mailto 兜底
      }
    }
    var fallback = false;
    if (!ok) {
      final uri =
          'mailto:$email'
          '?subject=${Uri.encodeComponent(subjectTemplate)}'
          '&body=${Uri.encodeComponent(bodyTemplate)}';
      try {
        fallback =
            await _appChannel.invokeMethod<bool>('openMailto', {'uri': uri}) ??
            false;
      } catch (_) {
        // 忽略，按失败提示
      }
    }
    if (!mounted) return;
    setState(() => _mailBusy = false);
    AppLog.w('反馈', '邮件拉起：附件=$ok 兜底=$fallback');
    if (!ok && fallback) {
      showInkToast(context, '日志导出失败，请在邮件中手动添加日志');
    } else if (!ok && !fallback) {
      showInkToast(context, '未找到邮件客户端，请复制邮箱后手动发送', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return InkPageScaffold(
      showBack: true,
      title: '意见反馈',
      children: [
        InkCard(
          padding: const EdgeInsets.all(InkSpacing.xl),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const InkIconBadge(
                    icon: AppIcons.edit,
                    tone: InkTone.info,
                    size: 44,
                  ),
                  const SizedBox(width: InkSpacing.m),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('功能建议与问题反馈', style: context.tsBodyStrong),
                        const SizedBox(height: 2),
                        Text('管理员处理后会回复并通知你', style: context.tsCaption),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: InkSpacing.l),
              TextField(
                key: _editorKey,
                controller: _controller,
                focusNode: _inputFocus,
                minLines: 4,
                maxLines: 8,
                maxLength: 1000,
                textInputAction: TextInputAction.newline,
                style: context.tsBody,
                decoration: const InputDecoration(hintText: '描述你希望优化的地方，越具体越好'),
              ),
              const SizedBox(height: InkSpacing.s),
              FilledButton.icon(
                onPressed: _sending ? null : _submit,
                icon: _sending
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(AppIcons.send, size: 20),

                label: Text(_sending ? '正在提交…' : '提交反馈'),
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(50),
                ),
              ),
              const SizedBox(height: InkSpacing.s),
              Text(
                _todayCount >= _dailyLimit
                    ? '今日 $_dailyLimit 条额度已用完，明天再来'
                    : '今日已提交 $_todayCount/$_dailyLimit 条，待处理的反馈可撤回重编',
                textAlign: TextAlign.center,
                style: context.tsCaption,
              ),
            ],
          ),
        ),
        const InkSectionHeader(title: '我的反馈'),
        _ThreadList(
          loading: _loading,
          error: _error,
          threads: _threads,
          retryable: _xh.isNotEmpty,
          onWithdraw: _withdraw,
          onRetry: () {
            setState(() {
              _loading = true;
              _error = '';
            });
            _load();
          },
        ),
        const InkSectionHeader(title: '其他反馈方式'),
        InkCard(
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              InkSettingTile(
                title: '反馈邮箱',
                icon: AppIcons.mail,
                iconTone: InkTone.info,
                trailing: _CopyTrailing(text: email),
                onTap: () => _copy(email, '邮箱'),
              ),
              InkSettingTile(
                title: '导出日志并发送邮件',
                icon: AppIcons.description,
                iconTone: InkTone.warning,
                trailing: _mailBusy
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(
                        AppIcons.chevronRight,
                        size: 18,
                        color: context.ink.disabled,
                      ),
                onTap: _mailBusy ? null : _sendWithLog,
                showDivider: false,
              ),
            ],
          ),
        ),
        const SizedBox(height: InkSpacing.l),
      ],
    );
  }
}

class _ThreadList extends StatelessWidget {
  const _ThreadList({
    required this.loading,
    required this.error,
    required this.threads,
    required this.retryable,
    required this.onRetry,
    required this.onWithdraw,
  });

  final bool loading;
  final String error;
  final List<FeedbackThread> threads;
  final bool retryable;
  final VoidCallback onRetry;
  final ValueChanged<FeedbackThread> onWithdraw;

  @override
  Widget build(BuildContext context) {
    if (loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: InkSpacing.xl),
        child: Center(
          child: SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    if (error.isNotEmpty && threads.isEmpty) {
      return InkBanner(
        message: error,
        tone: retryable ? InkTone.warning : InkTone.info,
        icon: retryable ? AppIcons.warning : AppIcons.info,
        action: retryable
            ? TextButton(onPressed: onRetry, child: const Text('重试'))
            : null,
      );
    }
    if (threads.isEmpty) {
      return const InkCard(child: Text('还没有提交过反馈'));
    }
    return Column(
      children: [
        for (var i = 0; i < threads.length; i++) ...[
          if (i > 0) const SizedBox(height: InkSpacing.m),
          _ThreadCard(thread: threads[i], onWithdraw: onWithdraw),
        ],
      ],
    );
  }
}

class _ThreadCard extends StatelessWidget {
  const _ThreadCard({required this.thread, required this.onWithdraw});

  final FeedbackThread thread;
  final ValueChanged<FeedbackThread> onWithdraw;

  String _time(int ms) {
    if (ms <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    final now = DateTime.now();
    final hm =
        '${d.hour.toString().padLeft(2, '0')}:'
        '${d.minute.toString().padLeft(2, '0')}';
    if (d.year == now.year && d.month == now.month && d.day == now.day) {
      return '今天 $hm';
    }
    return '${d.year}/${d.month}/${d.day} $hm';
  }

  InkTone get _tone => switch (thread.status) {
    'accepted' => InkTone.success,
    'rejected' => InkTone.danger,
    'closed' => InkTone.neutral,
    _ => InkTone.info,
  };

  /// 管理员尚未处理时才允许撤回重编。
  bool get _withdrawable => thread.status == 'pending' && thread.replyAt == 0;

  @override
  Widget build(BuildContext context) {
    final at = _time(thread.at);
    return InkCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              // 采纳情况始终可见，有新回复时再叠一枚提醒标签。
              InkTag(text: thread.statusLabel, tone: _tone),
              if (thread.unread) ...[
                const SizedBox(width: InkSpacing.xs),
                const InkTag(text: '有新回复', tone: InkTone.warning),
              ],
              const Spacer(),
              if (at.isNotEmpty)
                Text(
                  at,
                  style: context.tsCaption.copyWith(
                    color: context.ink.disabled,
                  ),
                ),
            ],
          ),
          const SizedBox(height: InkSpacing.s),
          Text(thread.text, style: context.tsBody),
          if (thread.hasReply || thread.replyAt > 0) ...[
            const SizedBox(height: InkSpacing.m),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(InkSpacing.m),
              decoration: BoxDecoration(
                color: context.ink.groupedBackground,
                borderRadius: BorderRadius.circular(InkRadius.control),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        AppIcons.chat,
                        size: 15,
                        color: context.ink.secondaryLabel,
                      ),
                      const SizedBox(width: InkSpacing.xs),
                      Text(
                        '管理员回复',
                        style: context.tsCaption.copyWith(
                          color: context.ink.secondaryLabel,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: InkSpacing.xs),
                  Text(
                    thread.hasReply
                        ? thread.reply
                        : switch (thread.status) {
                            'accepted' => '你的建议已被接受，感谢反馈。',
                            'rejected' => '该建议暂未采纳，感谢反馈。',
                            _ => '管理员已处理。',
                          },
                    style: context.tsBody,
                  ),
                ],
              ),
            ),
          ],
          if (_withdrawable) ...[
            const SizedBox(height: InkSpacing.xs),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () => onWithdraw(thread),
                icon: const Icon(AppIcons.edit, size: 16),
                label: const Text('撤回重编'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: InkSpacing.s),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 右侧值 + 复制图标：提示该行可点按复制。
class _CopyTrailing extends StatelessWidget {
  const _CopyTrailing({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(text, style: context.tsSecondary),
        const SizedBox(width: InkSpacing.xs),
        Icon(AppIcons.copy, size: 15, color: context.ink.secondaryLabel),
      ],
    );
  }
}
