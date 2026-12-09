import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/usage_api.dart';
import '../../theme/ink_tokens.dart';
import '../widgets/app_icons.dart';
import '../widgets/common.dart';
import '../widgets/ink_dialog.dart';
import '../widgets/ink_notice.dart';
import '../widgets/ink_page.dart';
import '../widgets/ink_stagger.dart';

/// 名单行高：用于「只显示 5 条」的固定滚动区
const double _kRowHeight = 64;

/// 使用人数统计页（仅开发者账号可见入口）：显示人数 + 用户学号列表
class UsagePage extends ConsumerStatefulWidget {  const UsagePage({super.key});

  @override
  ConsumerState<UsagePage> createState() => _UsagePageState();
}

class _UsagePageState extends ConsumerState<UsagePage> {
  // 下拉刷新时同时重建名单区块，让它们重新拉取。
  int _refreshToken = 0;
  // 学号备注：管理员可见完整学号，备注用于区分同号段用户
  Map<String, String> _notes = const {};

  @override
  void initState() {
    super.initState();
    _loadNotes();
  }

  Future<void> _loadNotes() async {
    final r = await UsageTracker.fetchNotes();
    if (!mounted) return;
    setState(() => _notes = r.notes);
  }

  /// 编辑/清空某学号的备注；空内容表示删除备注。
  Future<void> _editNote(String xh) async {
    final text = await _promptNote(xh, _notes[xh] ?? '');
    if (text == null || !mounted) return;
    final ok = await UsageTracker.setNote(xh, text);
    if (!mounted) return;
    if (!ok) {
      showInkToast(context, '备注保存失败，请稍后重试', error: true);
      return;
    }
    setState(() {
      final next = Map<String, String>.from(_notes);
      if (text.isEmpty) {
        next.remove(xh);
      } else {
        next[xh] = text;
      }
      _notes = next;
    });
    showInkToast(context, text.isEmpty ? '备注已清除' : '备注已保存');
  }

  Future<String?> _promptNote(String xh, String current) async {
    // 不用外部 controller：弹窗退场动画期间输入框仍会引用它，
    // 若在 await 返回后立即 dispose，返回键退出时会触发依赖断言崩溃。
    var text = current;
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('备注 $xh', style: const TextStyle(fontSize: 16)),
        content: TextFormField(
          initialValue: current,
          autofocus: true,
          maxLength: 40,
          textInputAction: TextInputAction.done,
          decoration: const InputDecoration(hintText: '例如：张三', isDense: true),
          onChanged: (v) => text = v,
          onFieldSubmitted: (v) => Navigator.pop(ctx, v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
  }

  Future<void> _refresh() async {
    setState(() => _refreshToken++);
    ref.invalidate(usageCountProvider);
    await Future.wait([ref.read(usageCountProvider.future), _loadNotes()]);
  }

  @override
  Widget build(BuildContext context) {
    final count = ref.watch(usageCountProvider);
    return InkPageScaffold(
      showBack: true,
      title: '用户统计',
      body: count.when(
        loading: () => loadingView,
        error: (e, _) => ErrorView(error: e, onRetry: _refresh),
        data: (d) {
          final now = DateTime.now();
          int joinedSince(Duration span) =>
              _joinedSince(d.joined, now.subtract(span));

          return InkRefresh(
            onRefresh: _refresh,
            successMessage: '统计数据已刷新',
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: EdgeInsets.fromLTRB(
                0,
                InkSpacing.xs,
                0,
                inkPagePadding(context).bottom,
              ),
              children: [
                _SummaryCard(
                  total: d.count,
                  today: _joinedSince(
                    d.joined,
                    DateTime(now.year, now.month, now.day),
                  ),
                  week: joinedSince(const Duration(days: 7)),
                  month: joinedSince(const Duration(days: 30)),
                  placeholder: d.placeholder,
                ),
                InkSectionHeader(title: '运行配置'),
                const _RebindSwitch(),
                InkSectionHeader(title: '公网通道'),
                _ChannelSection(notes: _notes, onEditNote: _editNote),
                InkSectionHeader(title: '更新'),
                _PermListSection(
                  key: ValueKey('perm-update-$_refreshToken'),
                  title: '更新黑名单',
                  hint: '名单内学号屏蔽更新',
                  feature: UsageTracker.featureUpdate,
                  block: true,
                  notes: _notes,
                  onEditNote: _editNote,
                ),
                InkSectionHeader(
                  title: '登录用户',
                  trailing: InkTag(text: '共 ${d.ids.length} 人'),
                ),
                if (d.ids.isEmpty)
                  InkCard(
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: InkSpacing.s,
                        ),
                        child: Text('暂无登录用户', style: context.tsSecondary),
                      ),
                    ),
                  )
                else
                  _UserList(
                    ids: d.ids,
                    joined: d.joined,
                    active: d.active,
                    notes: _notes,
                    onEdit: _editNote,
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// 统计页顶部总览：一个大数字 + 三段新增趋势。
class _SummaryCard extends StatelessWidget {
  const _SummaryCard({
    required this.total,
    required this.today,
    required this.week,
    required this.month,
    required this.placeholder,
  });

  final int total;
  final int today;
  final int week;
  final int month;
  final bool placeholder;

  @override
  Widget build(BuildContext context) {
    final cs = context.scheme;
    final ink = context.ink;
    return InkCard(
      padding: const EdgeInsets.fromLTRB(
        InkSpacing.xl,
        InkSpacing.l,
        InkSpacing.xl,
        InkSpacing.l,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('累计登录使用人数', style: context.tsCaption),
                    const SizedBox(height: InkSpacing.s - 2),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          '$total',
                          style: context.tabular.copyWith(
                            fontSize: 42,
                            height: 1,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -1,
                            color: cs.onSurface,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Padding(
                          padding: const EdgeInsets.only(bottom: 5),
                          child: Text('人', style: context.tsSecondary),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              _IconTile(
                icon: AppIcons.leaderboard,
                color: cs.primary,
                background: cs.surfaceContainerHighest,
                size: 44,
              ),
            ],
          ),
          if (placeholder) ...[
            const SizedBox(height: InkSpacing.s),
            const InkTag(text: '云端暂不可达，本地占位（0）', tone: InkTone.warning),
          ],
          const SizedBox(height: InkSpacing.l),
          Divider(
            height: 1,
            thickness: InkStroke.hairline,
            color: ink.hairline,
          ),
          const SizedBox(height: InkSpacing.m),
          Row(
            children: [
              _MiniMetric(value: today, label: '今日新增'),
              _MiniDivider(),
              _MiniMetric(value: week, label: '近 7 天'),
              _MiniDivider(),
              _MiniMetric(value: month, label: '近 30 天'),
            ],
          ),
        ],
      ),
    );
  }
}

class _MiniMetric extends StatelessWidget {
  const _MiniMetric({required this.value, required this.label});

  final int value;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Column(
        children: [
          Text(
            '$value',
            style: context.tabular.copyWith(
              fontSize: 18,
              height: 1.1,
              fontWeight: FontWeight.w700,
              color: context.scheme.onSurface,
            ),
          ),
          const SizedBox(height: 3),
          Text(label, style: context.tsSecondary),
        ],
      ),
    );
  }
}

class _MiniDivider extends StatelessWidget {
  const _MiniDivider();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: InkStroke.hairline,
      height: 26,
      color: context.ink.hairline,
    );
  }
}

/// 圆角图标底：设置行、名单区块、总览卡共用。
class _IconTile extends StatelessWidget {
  const _IconTile({
    required this.icon,
    required this.color,
    required this.background,
    this.size = 40,
  });

  final IconData icon;
  final Color color;
  final Color background;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(InkRadius.control),
      ),
      child: Icon(icon, size: size * 0.5, color: color),
    );
  }
}

int _joinedSince(Map<String, int> joined, DateTime cutoff) {
  var n = 0;
  for (final ms in joined.values) {
    if (ms <= 0) continue;
    if (DateTime.fromMillisecondsSinceEpoch(ms).isAfter(cutoff)) n++;
  }
  return n;
}

/// 管理员运行开关：设备自动换绑（默认开启，改完立即下发到云端）。
class _RebindSwitch extends StatefulWidget {
  const _RebindSwitch();

  @override
  State<_RebindSwitch> createState() => _RebindSwitchState();
}

class _RebindSwitchState extends State<_RebindSwitch> {
  bool _loading = true;
  bool _saving = false;
  bool _enabled = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final r = await UsageTracker.fetchSettings();
    if (!mounted) return;
    setState(() {
      _loading = false;
      _enabled = r.allowRebind;
    });
  }

  Future<void> _toggle(bool value) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _enabled = value; // 先跟手，失败再回滚
    });
    final r = await UsageTracker.setAllowRebind(value);
    if (!mounted) return;
    setState(() {
      _saving = false;
      _enabled = r.ok ? r.allowRebind : !value;
    });
    showInkToast(
      context,
      r.ok
          ? (r.allowRebind ? '已开启设备自动换绑' : '已关闭设备自动换绑')
          : '保存失败：${r.error ?? '请联系管理员检查云端'}',
      error: !r.ok,
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = context.scheme;
    return InkCard(
      child: Row(
        children: [
          _IconTile(
            icon: AppIcons.bolt,
            color: cs.primary,
            background: cs.surfaceContainerHighest,
          ),
          const SizedBox(width: InkSpacing.m),
          Expanded(child: Text('设备自动换绑', style: context.tsBodyStrong)),
          const SizedBox(width: InkSpacing.s),
          if (_loading)
            const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          else
            Switch(value: _enabled, onChanged: _saving ? null : _toggle),
        ],
      ),
    );
  }
}

class _PermListSection extends ConsumerStatefulWidget {
  /// 名单区块：title 标题 / hint 说明 / feature 功能名 / block 是否黑名单
  final String title;
  final String hint;
  final String feature;
  final bool block;
  final Map<String, String> notes;
  final ValueChanged<String> onEditNote;
  const _PermListSection({
    super.key,
    required this.title,
    required this.hint,
    required this.feature,
    required this.block,
    required this.notes,
    required this.onEditNote,
  });

  @override
  ConsumerState<_PermListSection> createState() => _PermListSectionState();
}

class _PermListSectionState extends ConsumerState<_PermListSection> {
  final _xhCtrl = TextEditingController();
  bool _loading = true;
  String? _error;
  List<String> _list = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _xhCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final r = await UsageTracker.fetchPermList(
      widget.feature,
      block: widget.block,
    );
    if (!mounted) return;
    setState(() {
      _loading = false;
      _error = r.error;
      _list = r.list;
    });
  }

  Future<void> _add() async {
    final xh = _xhCtrl.text.trim();
    if (xh.isEmpty) {
      showInkToast(context, '请输入学号');
      return;
    }
    final r = await UsageTracker.managePermList(
      feature: widget.feature,
      block: widget.block,
      action: 'add',
      xh: xh,
    );
    if (!mounted) return;
    setState(() {
      if (r.ok) _list = r.list;
      _error = r.error;
    });
    if (r.ok) _xhCtrl.clear();
    showInkToast(context, r.ok ? '已添加 $xh' : '添加失败：${r.error}', error: !r.ok);
  }

  Future<void> _remove(String xh) async {
    final title = widget.block ? '移出黑名单' : '取消公网权限';
    final message = widget.block
        ? '确认将 $xh 移出黑名单？移出后该学号可正常检查更新。'
        : '确认取消 $xh 的公网使用权限？取消后该学号只能在校内网使用 APP。';
    final ok = await showInkDialog(
      context,
      title: title,
      message: message,
      confirmText: '移出',
      danger: true,
    );
    if (!ok) return;
    final r = await UsageTracker.managePermList(
      feature: widget.feature,
      block: widget.block,
      action: 'remove',
      xh: xh,
    );
    if (!mounted) return;
    setState(() {
      if (r.ok) _list = r.list;
      _error = r.error;
    });
    showInkToast(context, r.ok ? '已移出 $xh' : '移出失败：${r.error}', error: !r.ok);
  }

  @override
  Widget build(BuildContext context) {
    final ink = context.ink;
    final cs = context.scheme;
    final tone = widget.block ? ink.danger : ink.success;
    return InkCard(
      margin: const EdgeInsets.only(bottom: InkSpacing.m),
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              InkSpacing.l,
              InkSpacing.l,
              InkSpacing.s,
              InkSpacing.s,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _IconTile(
                  icon: widget.block ? AppIcons.lock : AppIcons.shield,
                  color: tone,
                  background: cs.surfaceContainerHighest,
                ),
                const SizedBox(width: InkSpacing.m),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(widget.title, style: context.tsBodyStrong),
                          const SizedBox(width: InkSpacing.s),
                          InkTag(
                            text: '${_list.length} 个',
                            tone: widget.block
                                ? InkTone.danger
                                : InkTone.success,
                          ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(widget.hint, style: context.tsCaption),
                    ],
                  ),
                ),
                if (_loading)
                  const Padding(
                    padding: EdgeInsets.all(InkSpacing.m),
                    child: SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              InkSpacing.l,
              0,
              InkSpacing.l,
              InkSpacing.s,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_error != null) ...[
                  InkBanner(message: '云端不可达：$_error', tone: InkTone.danger),
                  const SizedBox(height: InkSpacing.s),
                ],
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _xhCtrl,
                        keyboardType: TextInputType.number,
                        maxLength: 20,
                        style: context.tsBody,
                        onSubmitted: (_) => _add(),
                        decoration: InputDecoration(
                          counterText: '',
                          hintText: '输入学号后添加',
                          isDense: true,
                          fillColor: cs.surfaceContainerHighest,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(
                              InkRadius.control,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: InkSpacing.s),
                    SizedBox(
                      height: 44,
                      child: FilledButton.icon(
                        onPressed: _add,
                        icon: const Icon(AppIcons.add, size: 18),
                        label: const Text('添加'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (_list.isEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: InkSpacing.l),
              child: Center(
                child: Text(
                  _loading ? '加载中…' : '暂无名单成员',
                  style: context.tsSecondary,
                ),
              ),
            )
          else ...[
            Divider(
              height: 1,
              thickness: InkStroke.hairline,
              color: ink.hairline,
            ),
            for (var i = 0; i < _list.length; i++) ...[
              if (i > 0)
                Divider(
                  height: 1,
                  thickness: InkStroke.hairline,
                  indent: InkSpacing.l + 36 + InkSpacing.m,
                  endIndent: InkSpacing.l,
                  color: ink.hairline,
                ),
              InkStaggerIn(
                index: i,
                child: _PermTile(
                  xh: _list[i],
                  note: widget.notes[_list[i]] ?? '',
                  onEdit: () => widget.onEditNote(_list[i]),
                  onRemove: () => _remove(_list[i]),
                ),
              ),
            ],
            const SizedBox(height: InkSpacing.xs),
          ],
        ],
      ),
    );
  }
}

/// 公网通道：邀请码发放与已开通账号合并成一张卡。
/// 邀请码一次性绑定学号，兑换后自动开通；已开通账号可加备注、可移除。
class _ChannelSection extends ConsumerStatefulWidget {
  const _ChannelSection({required this.notes, required this.onEditNote});

  final Map<String, String> notes;
  final ValueChanged<String> onEditNote;

  @override
  ConsumerState<_ChannelSection> createState() => _ChannelSectionState();
}

class _ChannelSectionState extends ConsumerState<_ChannelSection> {
  final _xhCtrl = TextEditingController();
  bool _loading = true;
  bool _busy = false;
  String? _error;
  List<InviteRecord> _items = const [];
  List<String> _allow = const [];
  Map<String, int> _stats = const {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _xhCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final r = await UsageTracker.fetchInvites();
    final p = await UsageTracker.fetchPermList(
      UsageTracker.featureApp,
      block: false,
    );
    if (!mounted) return;
    setState(() {
      _loading = false;
      _error = r.error ?? p.error;
      _items = r.items;
      _allow = p.list;
      _stats = r.stats;
    });
  }

  Future<void> _issue() async {
    final xh = _xhCtrl.text.trim();
    if (xh.isEmpty) {
      showInkToast(context, '请输入学号');
      return;
    }
    setState(() => _busy = true);
    final r = await UsageTracker.issueInvite(xh);
    if (!mounted) return;
    setState(() => _busy = false);
    if (!r.ok) {
      showInkToast(context, r.error ?? '发放失败', error: true);
      return;
    }
    _xhCtrl.clear();
    await _load();
    if (!mounted) return;
    showInkToast(context, '已生成 ${r.code}');
  }

  Future<void> _revoke(InviteRecord item) async {
    final ok = await showInkDialog(
      context,
      title: '作废邀请码',
      message: '作废后 ${item.code} 立即失效，${item.xh} 需重新发放才能开通。',
      confirmText: '作废',
      danger: true,
    );
    if (!ok) return;
    final done = await UsageTracker.revokeInvite(item.code);
    if (!mounted) return;
    if (done) await _load();
    if (!mounted) return;
    showInkToast(context, done ? '已作废' : '作废失败', error: !done);
  }

  /// 取消某学号的公网权限
  Future<void> _remove(String xh) async {
    final ok = await showInkDialog(
      context,
      title: '取消公网权限',
      message: '取消后 $xh 只能在校内网使用。',
      confirmText: '取消权限',
      danger: true,
    );
    if (!ok) return;
    final r = await UsageTracker.managePermList(
      feature: UsageTracker.featureApp,
      block: false,
      action: 'remove',
      xh: xh,
    );
    if (!mounted) return;
    if (r.ok) await _load();
    if (!mounted) return;
    showInkToast(context, r.ok ? '已取消' : '操作失败', error: !r.ok);
  }

  /// 重置某学号的设备绑定：换机/重装后管理员放行用
  Future<void> _resetDevice(String xh) async {
    final ok = await showInkDialog(
      context,
      title: '重置设备',
      message: '重置后 $xh 需在新设备上重新登录；原设备会立即失效。',
      confirmText: '重置',
      danger: true,
    );
    if (!ok) return;
    final r = await UsageTracker.managePermList(
      feature: UsageTracker.featureApp,
      block: false,
      action: 'resetDevice',
      xh: xh,
    );
    if (!mounted) return;
    if (r.ok) await _load();
    if (!mounted) return;
    showInkToast(context, r.ok ? '设备已重置' : '重置失败', error: !r.ok);
  }

  /// 待用码在前、已开通账号在后
  List<Widget> get _rows {
    final rows = <Widget>[];
    for (final item in _items.where((e) => e.state == 'unused')) {
      rows.add(
        _InviteTile(
          record: item,
          onRevoke: () => _revoke(item),
          onCopy: () {
            Clipboard.setData(ClipboardData(text: item.code));
            showInkToast(context, '已复制 ${item.code}');
          },
        ),
      );
    }
    for (final xh in _allow) {
      rows.add(
        _GrantedTile(
          xh: xh,
          note: widget.notes[xh] ?? '',
          onEdit: () => widget.onEditNote(xh),
          onRemove: () => _remove(xh),
          onResetDevice: () => _resetDevice(xh),
        ),
      );
    }
    return rows;
  }

  @override
  Widget build(BuildContext context) {
    final ink = context.ink;
    final cs = context.scheme;
    final unused = _stats['unused'] ?? 0;

    return InkCard(
      margin: const EdgeInsets.only(bottom: InkSpacing.m),
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              InkSpacing.l,
              InkSpacing.l,
              InkSpacing.s,
              InkSpacing.s,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _IconTile(
                  icon: AppIcons.shield,
                  color: ink.success,
                  background: cs.surfaceContainerHighest,
                ),
                const SizedBox(width: InkSpacing.m),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text('公网通道', style: context.tsBodyStrong),
                          const SizedBox(width: InkSpacing.s),
                          InkTag(text: '${_allow.length} 人'),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text('邀请码绑定学号，兑换后自动开通', style: context.tsCaption),
                    ],
                  ),
                ),
                if (_loading)
                  const Padding(
                    padding: EdgeInsets.all(InkSpacing.m),
                    child: SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              InkSpacing.l,
              0,
              InkSpacing.l,
              InkSpacing.s,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_error != null) ...[
                  InkBanner(message: '云端不可达：$_error', tone: InkTone.danger),
                  const SizedBox(height: InkSpacing.s),
                ],
                Row(
                  children: [
                    InkTag(text: '已开通 ${_allow.length}', tone: InkTone.success),
                    const SizedBox(width: InkSpacing.xs),
                    InkTag(text: '待用码 $unused', tone: InkTone.info),
                  ],
                ),
                const SizedBox(height: InkSpacing.s),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _xhCtrl,
                        keyboardType: TextInputType.number,
                        maxLength: 20,
                        style: context.tsBody,
                        onSubmitted: (_) => _issue(),
                        decoration: InputDecoration(
                          counterText: '',
                          hintText: '输入学号后发码',
                          isDense: true,
                          fillColor: cs.surfaceContainerHighest,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(
                              InkRadius.control,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: InkSpacing.s),
                    SizedBox(
                      height: 44,
                      child: FilledButton.icon(
                        onPressed: _busy ? null : _issue,
                        icon: const Icon(AppIcons.add, size: 18),
                        label: const Text('发码'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (_rows.isEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: InkSpacing.l),
              child: Center(
                child: Text(
                  _loading ? '加载中…' : '还没有开通记录',
                  style: context.tsSecondary,
                ),
              ),
            )
          else ...[
            Divider(
              height: 1,
              thickness: InkStroke.hairline,
              color: ink.hairline,
            ),
            // 超过 5 条收进固定高度滚动区，卡片不会被拉长
            if (_rows.length > 5)
              SizedBox(
                height: _kRowHeight * 5,
                child: ListView(
                  padding: EdgeInsets.zero,
                  children: _rows,
                ),
              )
            else
              Column(children: _rows),
            const SizedBox(height: InkSpacing.xs),
          ],
        ],
      ),
    );
  }
}

/// 已开通公网权限的账号：学号 + 备注，点整行改备注，右侧菜单可重置设备/取消权限。
class _GrantedTile extends StatelessWidget {
  const _GrantedTile({
    required this.xh,
    required this.note,
    required this.onEdit,
    required this.onRemove,
    required this.onResetDevice,
  });

  final String xh;
  final String note;
  final VoidCallback onEdit;
  final VoidCallback onRemove;
  final VoidCallback onResetDevice;

  @override
  Widget build(BuildContext context) {
    final ink = context.ink;
    return InkWell(
      onTap: onEdit,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          InkSpacing.l,
          InkSpacing.s,
          InkSpacing.xs,
          InkSpacing.s,
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(xh, style: context.tsBody),
                      const SizedBox(width: InkSpacing.s),
                      InkTag(text: '已开通', tone: InkTone.success),
                    ],
                  ),
                  if (note.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(note, style: context.tsCaption),
                  ],
                ],
              ),
            ),
            PopupMenuButton<String>(
              tooltip: '',
              icon: Icon(AppIcons.more, size: 20, color: ink.secondaryLabel),
              onSelected: (v) {
                if (v == 'reset') onResetDevice();
                if (v == 'remove') onRemove();
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'reset', child: Text('重置设备')),
                PopupMenuItem(value: 'remove', child: Text('取消权限')),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 单条邀请码：码、绑定学号、状态、发放时间，待用的可直接作废。
class _InviteTile extends StatelessWidget {
  const _InviteTile({
    required this.record,
    required this.onRevoke,
    required this.onCopy,
  });

  final InviteRecord record;
  final VoidCallback onRevoke;
  final VoidCallback onCopy;

  @override
  Widget build(BuildContext context) {
    final ink = context.ink;
    final alive = record.state == 'unused';
    final tone = switch (record.state) {
      'used' => InkTone.info,
      'unused' => InkTone.success,
      _ => InkTone.danger,
    };
    final at = record.at > 0
        ? DateTime.fromMillisecondsSinceEpoch(record.at)
        : null;
    final dayText = at == null
        ? ''
        : '${at.year}-${at.month.toString().padLeft(2, '0')}-'
              '${at.day.toString().padLeft(2, '0')}';

    return InkWell(
      onTap: alive ? onCopy : null,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          InkSpacing.l,
          InkSpacing.s,
          InkSpacing.xs,
          InkSpacing.s,
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        record.code,
                        style: context.tsBodyStrong.copyWith(
                          letterSpacing: 1.2,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      const SizedBox(width: InkSpacing.s),
                      InkTag(text: record.stateText, tone: tone),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${record.xh}${dayText.isEmpty ? '' : ' · $dayText'}',
                    style: context.tsCaption,
                  ),
                ],
              ),
            ),
            if (alive)
              IconButton(
                onPressed: onRevoke,
                icon: Icon(AppIcons.delete, size: 18, color: ink.danger),
              )
            else
              const SizedBox(width: InkSpacing.l),
          ],
        ),
      ),
    );
  }
}

class _PermTile extends StatelessWidget {
  final String xh;
  final String note;
  final VoidCallback onEdit;
  final VoidCallback onRemove;
  const _PermTile({
    required this.xh,
    required this.note,
    required this.onEdit,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    final cs = context.scheme;
    return InkWell(
      onTap: onEdit,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          InkSpacing.l,
          InkSpacing.s,
          InkSpacing.s,
          InkSpacing.s,
        ),
        child: Row(
          children: [
            // 与「登录用户」列表一致：左侧圆圈放学号首位数字
            Container(
              width: 36,
              height: 36,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: cs.surfaceContainerHighest,
                shape: BoxShape.circle,
              ),
              child: Text(
                xh.isEmpty ? '?' : xh.characters.first,
                style: context.tsBodyStrong.copyWith(
                  fontWeight: FontWeight.w700,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ),
            const SizedBox(width: InkSpacing.m),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(xh, style: context.tsBodyStrong),
                  if (note.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      note,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.tsCaption,
                    ),
                  ],
                ],
              ),
            ),
            IconButton(
              tooltip: '移出',
              visualDensity: VisualDensity.compact,
              icon: Icon(
                AppIcons.close,
                size: 20,
                color: context.ink.secondaryLabel,
              ),
              onPressed: onRemove,
            ),
          ],
        ),
      ),
    );
  }
}

/// 登录用户：一张卡里按行排列，避免一长串独立卡片把页面撑散。
class _UserList extends StatelessWidget {
  final List<String> ids;
  final Map<String, int> joined;
  final Map<String, ({int seen, String ver})> active;
  final Map<String, String> notes;
  final ValueChanged<String> onEdit;
  const _UserList({
    required this.ids,
    required this.joined,
    required this.active,
    required this.notes,
    required this.onEdit,
  });

  @override
  Widget build(BuildContext context) {
    final ink = context.ink;
    final rows = <Widget>[];
    for (var i = 0; i < ids.length; i++) {
      if (i > 0) {
        rows.add(
          Divider(
            height: 1,
            thickness: InkStroke.hairline,
            indent: InkSpacing.l + 36 + InkSpacing.m,
            endIndent: InkSpacing.l,
            color: ink.hairline,
          ),
        );
      }
      rows.add(
        InkStaggerIn(
          index: i,
          child: _UserRow(
            xh: ids[i],
            isOwner: ids[i] == UsageTracker.ownerXh,
            note: notes[ids[i]] ?? '',
            joinedAt: () {
              final ms = joined[ids[i]];
              return ms == null || ms <= 0
                  ? null
                  : DateTime.fromMillisecondsSinceEpoch(ms);
            }(),
            activeSeen: active[ids[i]]?.seen == null
                ? null
                : DateTime.fromMillisecondsSinceEpoch(active[ids[i]]!.seen),
            appVer: active[ids[i]]?.ver ?? '',
            onEdit: () => onEdit(ids[i]),
          ),
        ),
      );
    }
    // 平铺展示：数量不多，不再收进固定高度滚动区
    return InkCard(padding: EdgeInsets.zero, child: Column(children: rows));
  }
}

class _UserRow extends StatelessWidget {
  final String xh;
  final bool isOwner;
  final String note;

  /// 首次上报（加入）时间；老数据没有时间戳时为 null
  final DateTime? joinedAt;

  /// 最近一次带会话请求的时间（服务端搭车记录，非额外请求）
  final DateTime? activeSeen;

  /// 最近一次上报的客户端版本，形如 `2.0.0+4203`
  final String appVer;
  final VoidCallback onEdit;
  const _UserRow({
    required this.xh,
    required this.isOwner,
    required this.note,
    required this.onEdit,
    this.joinedAt,
    this.activeSeen,
    this.appVer = '',
  });

  @override
  Widget build(BuildContext context) {
    final cs = context.scheme;
    return InkWell(
      onTap: onEdit,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: InkSpacing.l,
          vertical: InkSpacing.s + 2,
        ),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: cs.surfaceContainerHighest,
                shape: BoxShape.circle,
              ),
              child: Text(
                xh.isEmpty ? '?' : xh.characters.first,
                style: context.tsBodyStrong.copyWith(
                  fontWeight: FontWeight.w700,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ),
            const SizedBox(width: InkSpacing.m),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          xh,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.tsBodyStrong,
                        ),
                      ),
                      if (isOwner) ...[
                        const SizedBox(width: InkSpacing.s),
                        const InkTag(text: '管理员', tone: InkTone.info),
                      ],
                    ],
                  ),
                  if (note.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      note,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.tsCaption,
                    ),
                  ],
                  if (appVer.isNotEmpty || activeSeen != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      [
                        if (appVer.isNotEmpty) 'v$appVer',
                        if (activeSeen != null) _activeLabel(activeSeen!),
                      ].join(' · '),
                      style: context.tsCaption,
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: InkSpacing.s),
            Text(
              joinedAt == null
                  ? '—'
                  : '${joinedAt!.month.toString().padLeft(2, '0')}-'
                        '${joinedAt!.day.toString().padLeft(2, '0')}',
              style: context.tsSecondary,
            ),
          ],
        ),
      ),
    );
  }
}

/// 活跃时间的相对描述：优先"刚刚/N 分钟前"，超过今天则显示日期
String _activeLabel(DateTime seen) {
  final now = DateTime.now();
  final gap = now.difference(seen);
  if (gap.inMinutes < 2) return '刚刚活跃';
  if (gap.inMinutes < 60) return '${gap.inMinutes} 分钟前活跃';
  if (gap.inHours < 6) return '${gap.inHours} 小时前活跃';
  final sameDay =
      seen.year == now.year && seen.month == now.month && seen.day == now.day;
  if (sameDay) {
    return '今天 ${seen.hour.toString().padLeft(2, '0')}:'
        '${seen.minute.toString().padLeft(2, '0')}';
  }
  return '${seen.month.toString().padLeft(2, '0')}-'
      '${seen.day.toString().padLeft(2, '0')} 活跃';
}
