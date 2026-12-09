import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/usage_api.dart';
import '../../theme/ink_tokens.dart';
import '../widgets/app_icons.dart';
import '../widgets/ink_dialog.dart';
import '../widgets/ink_notice.dart';
import '../widgets/ink_page.dart';

/// 管理员反馈批阅：查看全部用户反馈，接受/不采纳并回复。
class FeedbackAdminPage extends ConsumerStatefulWidget {
  const FeedbackAdminPage({super.key});

  @override
  ConsumerState<FeedbackAdminPage> createState() => _FeedbackAdminPageState();
}

class _FeedbackAdminPageState extends ConsumerState<FeedbackAdminPage> {
  List<FeedbackThread> _list = const [];
  bool _loading = true;
  String _error = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = '';
    });
    final r = await UsageTracker.fetchFeedback(UsageTracker.ownerXh, all: true);
    if (!mounted) return;
    setState(() {
      _loading = false;
      _list = r.list;
      _error = r.ok ? '' : (r.error ?? '读取失败');
    });
  }

  /// 下拉刷新：保留当前列表，不再整页转圈。
  Future<void> _refresh() async {
    final r = await UsageTracker.fetchFeedback(UsageTracker.ownerXh, all: true);
    if (!mounted) return;
    setState(() {
      _list = r.list;
      _error = r.ok ? '' : (r.error ?? '读取失败');
    });
    if (!r.ok) {
      showInkToast(context, r.error ?? '刷新失败', error: true);
    }
  }

  Future<void> _review(FeedbackThread thread) async {
    final result = await showDialog<({String status, String reply})>(
      context: context,
      builder: (_) => _ReviewDialog(thread: thread),
    );
    if (result == null || !mounted) return;
    final r = await UsageTracker.reviewFeedback(
      id: thread.id,
      status: result.status,
      reply: result.reply,
    );
    if (!mounted) return;
    if (!r.ok) {
      showInkToast(context, r.error ?? '批阅失败', error: true);
      return;
    }
    showInkToast(
      context,
      result.status == 'accepted' ? '已接受并通知用户' : '已标记不采纳并通知用户',
    );
    await _load();
  }

  /// 多选删除：长按任意一条进入选择模式，再逐条勾选后删除
  bool _selecting = false;
  final Set<String> _selected = {};

  void _enterSelect(FeedbackThread t) {
    setState(() {
      _selecting = true;
      _selected
        ..clear()
        ..add(t.id);
    });
  }

  void _toggleSelect(FeedbackThread t) {
    setState(() {
      if (!_selected.remove(t.id)) _selected.add(t.id);
      if (_selected.isEmpty) _selecting = false;
    });
  }

  void _exitSelect() {
    setState(() {
      _selecting = false;
      _selected.clear();
    });
  }

  Future<void> _deleteSelected() async {
    if (_selected.isEmpty) return;
    final ok = await showInkDialog(
      context,
      title: '删除所选反馈？',
      message: '将删除 ${_selected.length} 条反馈，学生端的记录也会一并消失，不可撤销。',
      confirmText: '删除',
      danger: true,
    );
    if (!ok || !mounted) return;
    final r = await UsageTracker.deleteFeedback(_selected.toList());
    if (!mounted) return;
    if (!r.ok) {
      showInkToast(context, r.error ?? '删除失败', error: true);
      return;
    }
    showInkToast(context, '已删除 ${r.removed} 条');
    _exitSelect();
    await _load();
  }

  /// 0 = 待处理（pending），1 = 已处理（accepted/rejected/closed）
  int _filter = 0;
  Offset? _downPos;
  double _dragDx = 0;
  double _dragDy = 0;

  /// 左右滑动切换两栏：左滑去「已处理」，右滑回「待处理」。
  /// 用 Listener 观察指针位移，避免被列表的滚动手势竞技场吃掉。
  void _switchTo(int next) {
    if (next == _filter) return;
    setState(() => _filter = next);
  }

  void _onPointerDown(PointerDownEvent e) {
    _downPos = e.position;
    _dragDx = 0;
    _dragDy = 0;
  }

  void _onPointerMove(PointerMoveEvent e) {
    final d = _downPos;
    if (d == null) return;
    _dragDx = e.position.dx - d.dx;
    _dragDy = e.position.dy - d.dy;
  }

  void _onPointerUp(PointerUpEvent e) {
    if (_downPos != null &&
        _dragDx.abs() > 80 &&
        _dragDx.abs() > _dragDy.abs()) {
      _switchTo(_dragDx < 0 ? 1 : 0);
    }
    _downPos = null;
    _dragDx = 0;
    _dragDy = 0;
  }

  @override
  Widget build(BuildContext context) {
    final pending = _list.where((t) => t.status == 'pending').toList();
    final handled = _list.where((t) => t.status != 'pending').toList();
    final visible = _filter == 0 ? pending : handled;
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onPointerDown,
      onPointerMove: _onPointerMove,
      onPointerUp: _onPointerUp,
      onPointerCancel: (_) => _downPos = null,
      child: InkPageScaffold(
        showBack: true,
        title: _selecting ? '已选 ${_selected.length} 条' : '反馈批阅',
        onRefresh: _loading ? null : _refresh,
        actions: _selecting
            ? [
                IconButton(
                  onPressed: _selected.isEmpty ? null : _deleteSelected,
                  icon: const Icon(AppIcons.delete, size: 20),
                  tooltip: '删除所选',
                ),
                TextButton(onPressed: _exitSelect, child: const Text('取消')),
              ]
            : const [],
        children: [
          if (!_loading && _error.isEmpty) ...[
            _FilterToggle(
              value: _filter,
              pending: pending.length,
              handled: handled.length,
              onChanged: _selecting ? null : (v) => setState(() => _filter = v),
            ),
            const SizedBox(height: InkSpacing.m),
          ],
          if (_loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: InkSpacing.xl),
              child: Center(
                child: SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            )
          else if (_error.isNotEmpty)
            InkBanner(
              message: _error,
              tone: InkTone.warning,
              icon: AppIcons.warning,
              action: TextButton(onPressed: _load, child: const Text('重试')),
            )
          else if (visible.isEmpty)
            InkCard(child: Text(_filter == 0 ? '暂无待处理反馈' : '暂无已处理反馈'))
          else
            for (var i = 0; i < visible.length; i++) ...[
              if (i > 0) const SizedBox(height: InkSpacing.m),
              _AdminThreadCard(
                thread: visible[i],
                selecting: _selecting,
                selected: _selected.contains(visible[i].id),
                onTap: _selecting
                    ? () => _toggleSelect(visible[i])
                    : () => _review(visible[i]),
                onLongPress: () => _selecting
                    ? _toggleSelect(visible[i])
                    : _enterSelect(visible[i]),
              ),
            ],
          const SizedBox(height: InkSpacing.l),
        ],
      ),
    );
  }
}

/// 待处理 / 已处理切换：整宽胶囊分段器，滑块用和公告页一致的弹簧动画。
class _FilterToggle extends StatelessWidget {
  const _FilterToggle({
    required this.value,
    required this.pending,
    required this.handled,
    required this.onChanged,
  });

  final int value;
  final int pending;
  final int handled;
  final ValueChanged<int>? onChanged;

  static const double _outerHeight = 44;
  static const double _pad = 3;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final ink = context.ink;
    return Container(
      height: _outerHeight,
      padding: const EdgeInsets.all(_pad),
      decoration: BoxDecoration(
        color: ink.cardFill,
        borderRadius: BorderRadius.circular(_outerHeight / 2),
        border: Border.all(color: ink.hairline, width: InkStroke.hairline),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF2B3440)
                .withValues(alpha: context.isDark ? 0.22 : 0.04),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final itemWidth = constraints.maxWidth / 2;
          final pillHeight = _outerHeight - _pad * 2;
          return Stack(
            children: [
              AnimatedAlign(
                duration: const Duration(milliseconds: 340),
                curve: InkMotion.floatSpring,
                alignment: value == 0
                    ? Alignment.centerLeft
                    : Alignment.centerRight,
                child: Container(
                  width: itemWidth,
                  height: pillHeight,
                  decoration: BoxDecoration(
                    color: scheme.primary,
                    borderRadius: BorderRadius.circular(pillHeight / 2),
                    boxShadow: [
                      BoxShadow(
                        color: scheme.primary.withValues(alpha: 0.26),
                        blurRadius: 10,
                        offset: const Offset(0, 3),
                      ),
                    ],
                  ),
                ),
              ),
              Row(
                children: [
                  _item(context, 0, '待处理', pending, scheme),
                  _item(context, 1, '已处理', handled, scheme),
                ],
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _item(
    BuildContext context,
    int index,
    String label,
    int count,
    ColorScheme scheme,
  ) {
    final selected = value == index;
    final color = selected ? scheme.onPrimary : context.ink.secondaryLabel;
    final tap = onChanged;
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: tap == null ? null : () => tap(index),
        child: Center(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedDefaultTextStyle(
                duration: const Duration(milliseconds: 220),
                style: context.tsCaption.copyWith(
                  color: color,
                  fontWeight: FontWeight.w600,
                ),
                child: Text(label),
              ),
              const SizedBox(width: 6),
              AnimatedContainer(
                duration: const Duration(milliseconds: 220),
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: selected
                      ? scheme.onPrimary.withValues(alpha: 0.18)
                      : context.ink.groupedBackground,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '$count',
                  style: context.tsCaption.copyWith(
                    fontSize: 10,
                    color: color,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AdminThreadCard extends StatelessWidget {
  const _AdminThreadCard({
    required this.thread,
    required this.onTap,
    required this.onLongPress,
    this.selecting = false,
    this.selected = false,
  });

  final FeedbackThread thread;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final bool selecting;
  final bool selected;

  String _time(int ms) {
    if (ms <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${d.year}/${d.month}/${d.day} '
        '${d.hour.toString().padLeft(2, '0')}:'
        '${d.minute.toString().padLeft(2, '0')}';
  }

  InkTone get _tone => switch (thread.status) {
    'accepted' => InkTone.success,
    'rejected' => InkTone.danger,
    'closed' => InkTone.neutral,
    _ => InkTone.warning,
  };

  @override
  Widget build(BuildContext context) {
    return InkCard(
      padding: EdgeInsets.zero,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        borderRadius: BorderRadius.circular(InkRadius.card),
        child: Padding(
          padding: const EdgeInsets.all(InkSpacing.l),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  // 长按进入选择模式时，勾选圈从 0 宽度滑入，避免整行文字突然右移
                  AnimatedSize(
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeOutCubic,
                    alignment: Alignment.centerLeft,
                    child: AnimatedOpacity(
                      duration: const Duration(milliseconds: 180),
                      opacity: selecting ? 1 : 0,
                      child: selecting
                          ? Padding(
                              padding: const EdgeInsets.only(
                                right: InkSpacing.s,
                              ),
                              child: AnimatedSwitcher(
                                duration: const Duration(milliseconds: 200),
                                transitionBuilder: (child, anim) =>
                                    ScaleTransition(scale: anim, child: child),
                                child: Icon(
                                  selected
                                      ? Icons.check_circle_rounded
                                      : Icons.radio_button_unchecked_rounded,
                                  key: ValueKey(selected),
                                  size: 20,
                                  color: selected
                                      ? context.scheme.primary
                                      : context.ink.disabled,
                                ),
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                  ),
                  Text(thread.xh, style: context.tsBodyStrong),
                  const SizedBox(width: InkSpacing.s),
                  InkTag(text: thread.statusLabel, tone: _tone),
                  const Spacer(),
                  AnimatedOpacity(
                    duration: const Duration(milliseconds: 180),
                    opacity: selecting ? 0 : 1,
                    child: Icon(
                      AppIcons.chevronRight,
                      size: 18,
                      color: context.ink.disabled,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: InkSpacing.xs),
              Text(
                _time(thread.at),
                style: context.tsCaption.copyWith(color: context.ink.disabled),
              ),
              const SizedBox(height: InkSpacing.s),
              Text(
                thread.text,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: context.tsBody,
              ),
              if (thread.hasReply) ...[
                const SizedBox(height: InkSpacing.s),
                Text(
                  '已回复：${thread.reply}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: context.tsCaption.copyWith(
                    color: context.ink.secondaryLabel,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ReviewDialog extends StatefulWidget {
  const _ReviewDialog({required this.thread});

  final FeedbackThread thread;

  @override
  State<_ReviewDialog> createState() => _ReviewDialogState();
}

class _ReviewDialogState extends State<_ReviewDialog> {
  late final TextEditingController _reply = TextEditingController(
    text: widget.thread.reply,
  );

  @override
  void dispose() {
    _reply.dispose();
    super.dispose();
  }

  void _submit(String status) {
    Navigator.pop(context, (status: status, reply: _reply.text.trim()));
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.thread;
    return AlertDialog(
      title: Text('批阅 ${t.xh}', style: context.tsBodyStrong),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(t.text, style: context.tsBody),
            const SizedBox(height: InkSpacing.m),
            TextField(
              controller: _reply,
              minLines: 3,
              maxLines: 5,
              maxLength: 500,
              style: context.tsBody,
              decoration: const InputDecoration(hintText: '回复用户（可留空，仅通知处理结果）'),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        OutlinedButton(
          onPressed: () => _submit('rejected'),
          child: const Text('不采纳'),
        ),
        FilledButton(
          onPressed: () => _submit('accepted'),
          child: const Text('接受'),
        ),
      ],
    );
  }
}
