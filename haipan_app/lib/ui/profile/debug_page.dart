import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/settings_provider.dart';
import '../../theme/ink_page_transition.dart';
import '../../theme/ink_tokens.dart';
import '../../util/lesson_notifier.dart';
import '../widgets/app_icons.dart';
import '../widgets/ink_notice.dart';
import '../widgets/ink_page.dart';
import 'log_page.dart';
import 'mcp_page.dart';

/// 调试：提醒诊断 / 日志工具 / 管理员入口
class DebugPage extends ConsumerWidget {
  const DebugPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return InkPageScaffold(
      showBack: true,
      title: '调试',
      children: [
        const InkSectionHeader(title: '提醒'),
        const _ReminderDiag(),
        const InkSectionHeader(title: '演示'),
        InkCard(
          padding: EdgeInsets.zero,
          child: InkSettingTile(
            title: '演示模式',
            icon: Icons.slideshow_rounded,
            iconTone: InkTone.info,
            showDivider: false,
            trailing: Switch(
              value: ref.watch(settingsProvider).demoMode,
              onChanged: (v) => _toggleDemo(context, ref, v),
            ),
          ),
        ),
        const InkSectionHeader(title: 'Agent 调试'),
        InkCard(
          padding: EdgeInsets.zero,
          child: InkSettingTile(
            title: 'MCP 服务',
            icon: AppIcons.computer,
            iconTone: InkTone.info,
            showDivider: false,
            onTap: () => Navigator.push(
              context,
              InkPageRoute(builder: (_) => const McpPage()),
            ),
          ),
        ),
        const InkSectionHeader(title: '日志'),
        InkCard(
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              InkSettingTile(
                title: '运行日志',
                icon: AppIcons.description,
                iconTone: InkTone.info,
                onTap: () => Navigator.push(
                  context,
                  InkPageRoute(builder: (_) => const LogPage()),
                ),
              ),
              const LogRetentionRow(),
            ],
          ),
        ),
        const SizedBox(height: InkSpacing.l),
      ],
    );
  }

  Future<void> _toggleDemo(BuildContext context, WidgetRef ref, bool on) async {
    await ref.read(settingsProvider.notifier).setDemoMode(on);
    if (!context.mounted) return;
    showInkToast(context, on ? '演示模式已开启：全部为虚构内容' : '已恢复真实数据');
  }
}

/// 提醒诊断：通知权限 / 精确闹钟 / 已排条数 / 下一次触发
class _ReminderDiag extends StatefulWidget {
  const _ReminderDiag();

  @override
  State<_ReminderDiag> createState() => _ReminderDiagState();
}

class _ReminderDiagState extends State<_ReminderDiag> {
  ({
    bool enabled,
    bool exact,
    int pending,
    int? nextAt,
    int? lastAt,
    String lastTitle,
    bool batteryRestricted,
    int channelImportance,
    String lastError,
  })?
  _st;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final s = await LessonNotifier.status();
    if (mounted) setState(() => _st = s);
    await LessonNotifier.diagnose('调试页');
  }

  Future<void> _sendTest() async {
    try {
      await LessonNotifier.requestPerm();
      await LessonNotifier.triggerTest();
      if (mounted) showInkToast(context, '已发送测试通知，请留意通知栏');
    } catch (e) {
      if (mounted) showInkToast(context, '发送失败：$e', error: true);
    }
  }

  /// 走真实闹钟链路：60 秒后由系统广播弹出，验证后台/锁屏下也能收到
  Future<void> _alarmTest() async {
    await LessonNotifier.requestPerm();
    await LessonNotifier.triggerAlarmTest();
    if (!mounted) return;
    showInkToast(context, '已排程：60 秒后弹提醒，可切到后台或锁屏等待');
  }

  Future<void> _reschedule() async {
    setState(() => _busy = true);
    await LessonNotifier.requestPerm();
    await LessonNotifier.scheduleFromCache();
    await LessonNotifier.reschedule();
    final s = await LessonNotifier.status();
    if (!mounted) return;
    setState(() {
      _st = s;
      _busy = false;
    });
    showInkToast(context, '已重新排程：${s.pending} 条');
  }

  String _fmt(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    final now = DateTime.now();
    final hm =
        '${d.hour.toString().padLeft(2, '0')}:'
        '${d.minute.toString().padLeft(2, '0')}';
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(d.year, d.month, d.day);
    if (day == today) return '今天 $hm';
    if (day == today.add(const Duration(days: 1))) return '明天 $hm';
    return '${d.month}/${d.day} $hm';
  }

  @override
  Widget build(BuildContext context) {
    final s = _st;
    final cs = context.scheme;
    final healthy =
        s != null && s.enabled && s.channelImportance != 0 && s.exact;
    return InkCard(
      padding: const EdgeInsets.all(InkSpacing.l),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: cs.primary.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  AppIcons.alarm,
                  size: 20,
                  color: cs.primary,
                ),
              ),
              const SizedBox(width: InkSpacing.m),
              Expanded(
                child: Text('提醒诊断', style: context.tsBodyStrong),
              ),
              if (s != null)
                InkTag(
                  text: healthy ? '正常' : '需处理',
                  tone: healthy ? InkTone.success : InkTone.warning,
                ),
            ],
          ),
          const SizedBox(height: InkSpacing.m),
          if (s == null)
            Text('读取中…', style: context.tsCaption)
          else ...[
            Row(
              children: [
                Expanded(
                  child: _StatTile(
                    icon: AppIcons.shieldCheck,
                    label: '通知权限',
                    value: s.enabled ? '已开启' : '未开启',
                    ok: s.enabled,
                  ),
                ),
                const SizedBox(width: InkSpacing.s),
                Expanded(
                  child: _StatTile(
                    icon: AppIcons.notifications,
                    label: '通知渠道',
                    value: s.channelImportance == 0 ? '已关闭' : '正常',
                    ok: s.channelImportance != 0,
                  ),
                ),
              ],
            ),
            const SizedBox(height: InkSpacing.s),
            Row(
              children: [
                Expanded(
                  child: _StatTile(
                    icon: AppIcons.time,
                    label: '精确闹钟',
                    value: s.exact ? '已授权' : '未授权',
                    ok: s.exact,
                  ),
                ),
                const SizedBox(width: InkSpacing.s),
                Expanded(
                  child: _StatTile(
                    icon: AppIcons.timetable,
                    label: '待触发',
                    value: '${s.pending} 条',
                  ),
                ),
              ],
            ),
            const SizedBox(height: InkSpacing.s),
            _DiagRow(
              label: '下一次',
              value: s.nextAt == null ? '暂无' : _fmt(s.nextAt!),
            ),
            _DiagRow(
              label: '最近触发',
              value: s.lastAt == null
                  ? '无'
                  : '${_fmt(s.lastAt!)} ${s.lastTitle}',
            ),
          ],
          if (s != null && !s.enabled) ...[
            const SizedBox(height: InkSpacing.m),
            InkBanner(
              message: '通知权限未开启，提醒不会显示',
              tone: InkTone.danger,
              icon: AppIcons.warning,
              action: TextButton(
                onPressed: LessonNotifier.openNotificationSettings,
                child: const Text('去开启'),
              ),
            ),
          ],
          if (s != null && s.enabled && s.channelImportance == 0) ...[
            const SizedBox(height: InkSpacing.m),
            InkBanner(
              message: '「上课/考试提醒」通知渠道已被关闭，提醒不会弹出',
              tone: InkTone.danger,
              icon: AppIcons.warning,
              action: TextButton(
                onPressed: LessonNotifier.openNotificationSettings,
                child: const Text('去开启'),
              ),
            ),
          ],
          if (s != null && s.enabled && !s.exact) ...[
            const SizedBox(height: InkSpacing.m),
            const InkBanner(
              message: '当前系统未授予精确闹钟，提醒可能被系统延后（无需手动授权，仅作诊断）',
              tone: InkTone.warning,
              icon: AppIcons.warning,
            ),
          ],
          if (s != null && s.batteryRestricted) ...[
            const SizedBox(height: InkSpacing.m),
            InkBanner(
              message: '电池优化未白名单（仅诊断）。App 只在「通知 + 自启动」两项上请求授权',
              tone: InkTone.warning,
              icon: AppIcons.warning,
              action: TextButton(
                onPressed: LessonNotifier.openAutoStart,
                child: const Text('自启动'),
              ),
            ),
          ],
          if (s != null && s.lastError.isNotEmpty) ...[
            const SizedBox(height: InkSpacing.m),
            InkBanner(
              message: '上次弹通知失败：${s.lastError}',
              tone: InkTone.danger,
              icon: AppIcons.warning,
            ),
          ],
          if (s != null && s.enabled && s.exact && s.pending == 0) ...[
            const SizedBox(height: InkSpacing.m),
            const InkBanner(
              message: '当前没有待触发提醒，请打开课表页或点「重新排程」',
              tone: InkTone.info,
              icon: AppIcons.info,
            ),
          ],
          const SizedBox(height: InkSpacing.m),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _busy ? null : _sendTest,
                  icon: const Icon(AppIcons.notifications, size: 18),
                  label: const Text('发送测试通知'),
                ),
              ),
              const SizedBox(width: InkSpacing.m),
              Expanded(
                child: FilledButton.tonalIcon(
                  onPressed: _busy ? null : _alarmTest,
                  icon: const Icon(AppIcons.time, size: 18),
                  label: const Text('闹钟自测'),
                ),
              ),
            ],
          ),
          const SizedBox(height: InkSpacing.s),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: _busy ? null : _reschedule,
              icon: const Icon(AppIcons.refresh, size: 18),
              label: Text(_busy ? '处理中…' : '重新排程'),
            ),
          ),
        ],
      ),
    );
  }
}

/// 诊断状态小卡：图标 + 名称 + 结果，异常值用警示色。
class _StatTile extends StatelessWidget {
  const _StatTile({
    required this.icon,
    required this.label,
    required this.value,
    this.ok,
  });

  final IconData icon;
  final String label;
  final String value;
  final bool? ok;

  @override
  Widget build(BuildContext context) {
    final cs = context.scheme;
    final ink = context.ink;
    final color = ok == false
        ? cs.error
        : ok == true
        ? cs.primary
        : cs.onSurface;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: InkSpacing.m,
        vertical: InkSpacing.s + 2,
      ),
      decoration: BoxDecoration(
        color: ink.groupedBackground,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(icon, size: 17, color: ink.secondaryLabel),
          const SizedBox(width: InkSpacing.s),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: context.tsCaption.copyWith(color: ink.secondaryLabel),
                ),
                const SizedBox(height: 1),
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.tsBodyStrong.copyWith(color: color),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 局域网 MCP 调试桥：启停、地址/令牌展示、一键复制接入配置。
/// 诊断行：左标签右值
class _DiagRow extends StatelessWidget {
  const _DiagRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: InkSpacing.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Text(
            label,
            style: context.tsBody.copyWith(color: context.ink.secondaryLabel),
          ),
          const SizedBox(width: InkSpacing.m),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.tsBodyStrong,
            ),
          ),
        ],
      ),
    );
  }
}
