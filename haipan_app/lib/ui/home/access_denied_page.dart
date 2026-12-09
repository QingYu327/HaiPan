import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show FilteringTextInputFormatter, LengthLimitingTextInputFormatter;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/usage_api.dart';
import '../../providers/data_providers.dart';
import '../../providers/session_provider.dart';
import '../../theme/ink_tokens.dart';
import '../widgets/app_icons.dart';
import '../widgets/ink_notice.dart';
import '../widgets/ink_page.dart';
import '../widgets/ink_panel.dart';
import '../widgets/logout_dialog.dart';

/// 云端准入未开放时的整页提示：默认拒绝，等待管理员在名单中开通。
class AccessDeniedPage extends ConsumerWidget {
  const AccessDeniedPage({super.key});

  Future<void> _recheck(BuildContext context, WidgetRef ref) async {
    ref.invalidate(appAccessProvider);
    try {
      final ok = await ref.read(appAccessProvider.future);
      if (!context.mounted) return;
      showInkToast(context, ok ? '权限已开通，欢迎使用' : '仍未开通，请联系管理员');
    } catch (_) {
      if (context.mounted) showInkToast(context, '校验失败，请检查网络', error: true);
    }
  }

  /// 邀请码兑换：成功后立即重查准入，不用退出重进
  Future<void> _redeem(BuildContext context, WidgetRef ref) async {
    final code = await showDialog<String>(
      context: context,
      builder: (_) => const _InviteDialog(),
    );
    if (code == null || !context.mounted) return;
    final xh = ref.read(sessionProvider).student.xh;
    if (xh.isEmpty) {
      showInkToast(context, '请先登录后再兑换', error: true);
      return;
    }
    final r = await UsageTracker.redeemInvite(code, xh: xh);
    if (!context.mounted) return;
    if (!r.ok) {
      showInkToast(context, r.error ?? '邀请码无效', error: true);
      return;
    }
    ref.invalidate(appAccessProvider);
    showInkToast(context, '已开通公网通道');
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cs = context.scheme;

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(InkSpacing.xl),
            child: InkGlassPanel(
              padding: const EdgeInsets.all(InkSpacing.xl),
              borderRadius: BorderRadius.circular(InkRadius.card),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 64,
                      height: 64,
                      decoration: BoxDecoration(
                        color: cs.errorContainer.withValues(alpha: 0.6),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(AppIcons.lock, size: 30, color: cs.error),
                    ),
                  ),
                  const SizedBox(height: InkSpacing.l),
                  Text(
                    '使用权限未开放',
                    textAlign: TextAlign.center,
                    style: context.tsBodyStrong.copyWith(
                      fontSize: InkTextStyles.title.fontSize,
                    ),
                  ),
                  const SizedBox(height: InkSpacing.m),
                  Text(
                    '当前账号未开通公网通道。\n校园网内可直接使用，校外请联系管理员开通。',
                    textAlign: TextAlign.center,
                    style: context.tsSecondary,
                  ),
                  const SizedBox(height: InkSpacing.xl),
                  FilledButton(
                    onPressed: () => _recheck(context, ref),
                    child: const Text('重新校验'),
                  ),
                  const SizedBox(height: InkSpacing.s),
                  FilledButton.tonal(
                    onPressed: () => _redeem(context, ref),
                    child: const Text('输入邀请码'),
                  ),
                  const SizedBox(height: InkSpacing.s),
                  OutlinedButton(
                    onPressed: () => confirmLogout(context, ref),
                    child: const Text('退出登录'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 邀请码输入弹窗：6 位小写字母 / 数字，确认后交给页面去兑换。
class _InviteDialog extends StatefulWidget {
  const _InviteDialog();

  @override
  State<_InviteDialog> createState() => _InviteDialogState();
}

class _InviteDialogState extends State<_InviteDialog> {
  final _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _submit() {
    final v = _ctrl.text.trim().toLowerCase();
    if (!RegExp(r'^[a-z0-9]{6}$').hasMatch(v)) {
      showInkToast(context, '邀请码是 6 位字母或数字', error: true);
      return;
    }
    Navigator.of(context).pop(v);
  }

  @override
  Widget build(BuildContext context) {
    final cs = context.scheme;
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: InkCard(
        padding: const EdgeInsets.all(InkSpacing.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('输入邀请码', style: context.tsBodyStrong),
            const SizedBox(height: InkSpacing.xs),
            Text('管理员发放的 6 位邀请码，兑换后自动开通', style: context.tsCaption),
            const SizedBox(height: InkSpacing.m),
            TextField(
              controller: _ctrl,
              autofocus: true,
              style: context.tsBody,
              onSubmitted: (_) => _submit(),
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'[a-zA-Z0-9]')),
                LengthLimitingTextInputFormatter(6),
              ],
              decoration: InputDecoration(
                hintText: '例如 a1b2c3',
                isDense: true,
                counterText: '',
                fillColor: cs.surfaceContainerHighest,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(InkRadius.control),
                ),
              ),
            ),
            const SizedBox(height: InkSpacing.l),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('取消'),
                  ),
                ),
                const SizedBox(width: InkSpacing.s),
                Expanded(
                  child: FilledButton(
                    onPressed: _submit,
                    child: const Text('兑换'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 准入校验中的占位：只显示一个轻量的进度指示。
class AccessChecking extends StatelessWidget {
  const AccessChecking({super.key});

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      backgroundColor: Colors.transparent,
      body: Center(
        child: SizedBox(
          width: 26,
          height: 26,
          child: CircularProgressIndicator(strokeWidth: 2.2),
        ),
      ),
    );
  }
}
