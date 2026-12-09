import 'package:flutter/material.dart';

import '../../api/usage_api.dart';
import '../../theme/ink_tokens.dart';
import '../widgets/app_icons.dart';
import '../widgets/ink_dialog.dart';
import '../widgets/ink_notice.dart';
import '../widgets/ink_page.dart';

/// 公告下发（仅管理员）。
///
/// 两条互不干扰的通道，用顶部切换器切换后在同一個编辑区里操作：
/// - 全量公告：运维通知（维护、故障），所有用户看到，同一条只弹一次；
/// - 首次登录公告：新用户引导，只对该学号首次在本设备登录时弹一次。
class NoticePage extends StatefulWidget {
  const NoticePage({super.key});

  @override
  State<NoticePage> createState() => _NoticePageState();
}

class _NoticePageState extends State<NoticePage> {
  final _text = TextEditingController();
  final _first = TextEditingController();
  ({String text, int at})? _current;
  ({String text, int at})? _currentFirst;
  bool _loading = true;
  bool _busy = false;

  /// 0 = 全量公告，1 = 首次登录公告
  int _mode = 0;

  bool get _isFirst => _mode == 1;
  TextEditingController get _controller => _isFirst ? _first : _text;
  ({String text, int at})? get _activeCurrent =>
      _isFirst ? _currentFirst : _current;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final r = await UsageTracker.fetchNotices(UsageTracker.ownerXh);
    if (!mounted) return;
    setState(() {
      _loading = false;
      _current = r.notice;
      _currentFirst = r.first;
      if (r.notice != null) _text.text = r.notice!.text;
      if (r.first != null) _first.text = r.first!.text;
    });
  }

  Future<void> _publish() async {
    final first = _isFirst;
    final text = _controller.text.trim();
    if (text.isEmpty || _busy) return;
    final ok = await showInkDialog(
      context,
      title: first ? '确认下发首次登录公告' : '确认下发公告',
      message: first
          ? '该学号首次在这台设备登录时会看到这条提醒，老用户升级不会补弹。\n\n$text'
          : '全体现有用户下次打开 App 时会看到这条公告。\n\n$text',
      cancelText: '再改改',
      confirmText: '下发',
      messageAlign: TextAlign.start,
      width: 300,
    );
    if (!ok || !mounted) return;
    setState(() => _busy = true);
    final r = first
        ? await UsageTracker.publishFirstNotice(text)
        : await UsageTracker.publishNotice(text);
    if (!mounted) return;
    setState(() => _busy = false);
    if (!r.ok) {
      showInkToast(context, '下发失败：${r.error ?? '未知错误'}', error: true);
      return;
    }
    showInkToast(context, first ? '首次登录公告已下发' : '公告已下发');
    await _load();
  }

  Future<void> _withdraw() async {
    if (_busy) return;
    final first = _isFirst;
    final ok = await showInkDialog(
      context,
      title: first ? '撤下首次登录公告' : '撤下公告',
      message: first
          ? '撤下后，尚未首次登录的用户将不会再收到这条引导。'
          : '撤下后，尚未看到公告的用户将不会再收到这次提醒。',
      cancelText: '取消',
      confirmText: '撤下',
      danger: true,
    );
    if (!ok || !mounted) return;
    setState(() => _busy = true);
    final r = first
        ? await UsageTracker.publishFirstNotice('')
        : await UsageTracker.publishNotice('');
    if (!mounted) return;
    setState(() => _busy = false);
    if (!r.ok) {
      showInkToast(context, '撤下失败：${r.error ?? '未知错误'}', error: true);
      return;
    }
    _controller.clear();
    showInkToast(context, first ? '首次登录公告已撤下' : '公告已撤下');
    await _load();
  }

  String _fmt(int ms) {
    if (ms <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    String p(int v) => v.toString().padLeft(2, '0');
    return '${d.month}/${d.day} ${p(d.hour)}:${p(d.minute)}';
  }

  @override
  void dispose() {
    _text.dispose();
    _first.dispose();
    super.dispose();
  }

  Offset? _downPos;
  double _dragDx = 0;
  double _dragDy = 0;

  /// 整页左右滑动切换通道：左滑去「首次登录」，右滑回「全量公告」。
  /// 用 Listener 观察指针，避免被滚动容器的手势竞技场吃掉。
  void _switchMode(int next) {
    if (_busy || next == _mode) return;
    setState(() => _mode = next);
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
      _switchMode(_dragDx < 0 ? 1 : 0);
    }
    _downPos = null;
    _dragDx = 0;
    _dragDy = 0;
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onPointerDown,
      onPointerMove: _onPointerMove,
      onPointerUp: _onPointerUp,
      onPointerCancel: (_) => _downPos = null,
      child: InkPageScaffold(
        showBack: true,
        title: '公告下发',
        children: [
          _ModeToggle(
            value: _mode,
            onChanged: _busy
                ? null
                : (v) {
                    if (v == _mode) return;
                    setState(() => _mode = v);
                  },
          ),
          const SizedBox(height: InkSpacing.l),
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 260),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                transitionBuilder: (child, animation) => FadeTransition(
                  opacity: animation,
                  child: SlideTransition(
                    position: Tween<Offset>(
                      begin: const Offset(0.04, 0),
                      end: Offset.zero,
                    ).animate(animation),
                    child: child,
                  ),
                ),
                child: KeyedSubtree(
                  key: ValueKey(_mode),
                  child: _statusCard(context),
                ),
              ),
              const SizedBox(height: InkSpacing.m),
              _editorCard(context),
              const SizedBox(height: InkSpacing.l),
            ],
          ),
        ],
      ),
    );
  }

  /// 当前通道的状态摘要：适用范围、是否生效、已下发的内容。
  Widget _statusCard(BuildContext context) {
    final first = _isFirst;
    final tone = first ? InkTone.success : InkTone.info;
    final color = inkToneColor(context, tone);
    final current = _activeCurrent;
    return InkCard(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.all(InkSpacing.l),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                InkIconBadge(
                  icon: first ? AppIcons.profile : AppIcons.campaign,
                  tone: tone,
                ),
                const SizedBox(width: InkSpacing.m),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              first ? '首次登录公告' : '全量公告',
                              style: context.tsBodyStrong,
                            ),
                          ),
                          InkTag(
                            text: first ? '仅新用户' : '所有用户',
                            tone: tone,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Divider(
            height: InkStroke.hairline,
            thickness: InkStroke.hairline,
            color: context.ink.hairline,
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              InkSpacing.l,
              InkSpacing.m,
              InkSpacing.l,
              InkSpacing.l,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: current == null
                            ? context.ink.secondaryLabel.withValues(alpha: 0.5)
                            : color,
                      ),
                    ),
                    const SizedBox(width: InkSpacing.s),
                    Text(
                      current == null ? '当前未下发' : '当前已生效',
                      style: context.tsCaption.copyWith(
                        color: current == null
                            ? context.ink.secondaryLabel
                            : color,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const Spacer(),
                    if (current != null)
                      Text(_fmt(current.at), style: context.tsSecondary),
                  ],
                ),
                const SizedBox(height: InkSpacing.s),
                if (_loading)
                  Text('读取中…', style: context.tsSecondary)
                else if (current == null)
                  Text('暂无内容', style: context.tsSecondary)
                else
                  Container(
                    clipBehavior: Clip.antiAlias,
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.06),
                      borderRadius: BorderRadius.circular(InkRadius.control),
                    ),
                    child: IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Container(
                            width: 3,
                            color: color.withValues(alpha: 0.55),
                          ),
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsets.all(InkSpacing.m),
                              child: Text(
                                current.text,
                                style: context.tsBody.copyWith(height: 1.6),
                              ),
                            ),
                          ),
                        ],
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

  /// 唯一的编辑区：输入内容 → 下发 / 撤下。
  Widget _editorCard(BuildContext context) {
    final len = _controller.text.length;
    return InkCard(
      padding: const EdgeInsets.fromLTRB(
        InkSpacing.l,
        InkSpacing.m,
        InkSpacing.l,
        InkSpacing.m,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text('编辑内容', style: context.tsBodyStrong),
              const Spacer(),
              Text(
                '$len/500',
                style: context.tsSecondary.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          const SizedBox(height: InkSpacing.xs),
          TextField(
            key: ValueKey('notice-editor-$_mode'),
            controller: _controller,
            enabled: !_busy,
            maxLines: 6,
            minLines: 5,
            maxLength: 500,
            onChanged: (_) => setState(() {}),
            style: context.tsBody.copyWith(height: 1.6),
            decoration: InputDecoration(
              border: InputBorder.none,
              counterText: '',
              hintText: _isFirst
                  ? '新学期第一次登录时看到的引导，例如：课表在「学业」页导入'
                  : '例如：今晚 22:00 教务维护，课表可能拉取失败',
              hintStyle: context.tsSecondary,
            ),
          ),
          Divider(
            height: InkSpacing.l,
            thickness: InkStroke.hairline,
            color: context.ink.hairline,
          ),
          Row(
            children: [
              OutlinedButton.icon(
                onPressed: _busy || _activeCurrent == null ? null : _withdraw,
                icon: const Icon(AppIcons.delete, size: 18),
                label: const Text('撤下'),
              ),
              const Spacer(),
              FilledButton.icon(
                onPressed: _busy || _controller.text.trim().isEmpty
                    ? null
                    : _publish,
                icon: const Icon(AppIcons.upload, size: 18),
                label: Text(
                  _busy ? '下发中…' : (_isFirst ? '下发首次公告' : '下发全量公告'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 顶部通道切换器：整宽的选中胶囊滑动切换，与学业页分段器同一套观感。
class _ModeToggle extends StatelessWidget {
  const _ModeToggle({required this.value, required this.onChanged});

  final int value;

  /// 传 null 表示正在下发，禁止切换。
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
            color: const Color(0xFF2B3440).withValues(
              alpha: context.isDark ? 0.22 : 0.04,
            ),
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
                  _ModeItem(
                    icon: AppIcons.campaign,
                    label: '全量公告',
                    selected: value == 0,
                    onTap: onChanged == null
                        ? null
                        : () => onChanged!(0),
                  ),
                  _ModeItem(
                    icon: AppIcons.profile,
                    label: '首次登录',
                    selected: value == 1,
                    onTap: onChanged == null
                        ? null
                        : () => onChanged!(1),
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}

class _ModeItem extends StatelessWidget {
  const _ModeItem({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = selected ? scheme.onPrimary : scheme.onSurfaceVariant;
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          curve: InkMotion.standard,
          alignment: Alignment.center,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16, color: color),
              const SizedBox(width: 6),
              AnimatedDefaultTextStyle(
                duration: const Duration(milliseconds: 220),
                curve: InkMotion.standard,
                style: context.tsCaption.copyWith(
                  color: color,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                ),
                child: Text(label),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
