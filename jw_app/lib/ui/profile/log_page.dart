import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../theme/ink_tokens.dart';
import '../../util/app_log.dart';
import '../widgets/app_icons.dart';
import '../widgets/common.dart';
import '../widgets/ink_dialog.dart';
import '../widgets/ink_notice.dart';
import '../widgets/ink_page.dart';

/// 解析出的单条日志
class _LogEntry {
  final DateTime time;
  final String level; // D / W / E
  final String tag;
  final String message;
  const _LogEntry({
    required this.time,
    required this.level,
    required this.tag,
    required this.message,
  });
}

/// 日志级别 → 文案与语义色：错误 danger / 警告 warning / 调试 info
(String, InkTone) _levelMeta(String level) => switch (level) {
  'E' => ('错误', InkTone.danger),
  'W' => ('警告', InkTone.warning),
  _ => ('调试', InkTone.info),
};

/// 运行日志页：按级别分区展示逐条卡片，支持级别过滤、关键词搜索、
/// 详情报收、单条/全部复制与清空。
class LogPage extends StatefulWidget {
  const LogPage({super.key});

  @override
  State<LogPage> createState() => _LogPageState();
}

class _LogPageState extends State<LogPage> {
  static const _fileCh = MethodChannel('cn.gdou.xiuhong/file');
  final _filter = TextEditingController();
  final _scroll = ScrollController();
  String _level = 'ALL'; // ALL / E / W / D
  List<_LogEntry> _entries = [];
  bool _scrolled = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _reload();
  }

  /// 只在跨越阈值时重建，避免滚动过程中反复 setState
  void _onScroll() {
    final down = _scroll.hasClients && _scroll.offset > 240;
    if (down != _scrolled) setState(() => _scrolled = down);
  }

  /// 一键回到最新（日志倒序，最新在顶部）
  void _toTop() {
    if (!_scroll.hasClients) return;
    _scroll.animateTo(
      0,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
  }

  void _reload() => setState(() => _entries = _parseEntries());

  Future<void> _refresh() async => _reload();

  /// 把原始日志行解析为条目（含多行堆栈合并），最新在前
  List<_LogEntry> _parseEntries() {
    final headerRe = RegExp(r'^(\S+)\s+\[(D|W|E)\]\s+\[([^\]]*)\]\s?(.*)$');
    final out = <_LogEntry>[];
    _LogEntry? cur;
    for (final raw in AppLog.entries) {
      for (final line in raw.split('\n')) {
        final m = headerRe.firstMatch(line);
        if (m != null) {
          if (cur != null) out.add(cur);
          cur = _LogEntry(
            time: DateTime.tryParse(m.group(1)!) ?? DateTime(0),
            level: m.group(2)!,
            tag: m.group(3)!,
            message: m.group(4)?.trim() ?? '',
          );
        } else if (cur != null && line.trim().isNotEmpty) {
          // 堆栈等续行并入上一条消息，保留完整上下文
          cur = _LogEntry(
            time: cur.time,
            level: cur.level,
            tag: cur.tag,
            message: '${cur.message}\n${line.trim()}',
          );
        }
      }
    }
    if (cur != null) out.add(cur);
    return out;
  }

  /// 各大类的条数：全部 / 错误 / 警告 / 调试
  ({int all, int e, int w, int d}) get _counts {
    var e = 0, w = 0, d = 0;
    for (final x in _entries) {
      switch (x.level) {
        case 'E':
          e++;
        case 'W':
          w++;
        default:
          d++;
      }
    }
    return (all: _entries.length, e: e, w: w, d: d);
  }

  List<_LogEntry> get _visible {
    final q = _filter.text.trim().toLowerCase();
    return _entries.where((e) {
      if (_level != 'ALL' && e.level != _level) return false;
      if (q.isNotEmpty &&
          !e.tag.toLowerCase().contains(q) &&
          !e.message.toLowerCase().contains(q)) {
        return false;
      }
      return true;
    }).toList();
  }

  Future<void> _copyText(String text, {String hint = '已复制到剪贴板'}) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) showInkToast(context, hint);
  }

  /// 导出当前筛选的日志为 .log 文件（用户自选保存路径）
  Future<void> _exportLog() async {
    final visible = _visible;
    final buf = StringBuffer('海畔运行日志 ${DateTime.now()}\n');
    buf.write('---\n');
    for (final e in visible) {
      buf.writeln('${_fmtTime(e.time)} [${e.level}] ${e.tag}: ${e.message}');
    }
    try {
      await _fileCh.invokeMethod('saveLog', {'text': buf.toString()});
      AppLog.d('日志', '导出 ${visible.length} 条日志');
      if (mounted) showInkToast(context, '已打开保存面板，选择位置即可导出');
    } catch (e) {
      if (mounted) {
        showInkToast(context, '导出失败：$e', error: true);
      }
    }
  }

  Future<void> _clear() async {
    final ok = await showInkDialog(
      context,
      title: '清空日志',
      message: '确定清空全部日志吗？',
      confirmText: '清空',
      danger: true,
    );
    if (ok) {
      await AppLog.clear();
      _filter.clear();
      _reload();
      if (mounted) showInkToast(context, '日志已清空');
    }
  }

  /// 详情报收：完整消息 + 复制
  void _showDetail(_LogEntry e) {
    final (label, tone) = _levelMeta(e.level);
    showInkSheet(
      context,
      title: '日志详情',
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              InkTag(text: label, tone: tone),
              const SizedBox(width: InkSpacing.s),
              Expanded(
                child: Text(
                  e.tag,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.tsBodyStrong,
                ),
              ),
              Text(_fmtTime(e.time), style: context.tsSecondary),
              const SizedBox(width: InkSpacing.xs),
              IconButton(
                tooltip: '复制',
                visualDensity: VisualDensity.compact,
                onPressed: () => _copyText(e.message, hint: '该条日志已复制'),
                icon: const Icon(AppIcons.copy, size: 20),
              ),
            ],
          ),
          const SizedBox(height: InkSpacing.xs),
          Divider(
            height: 1,
            thickness: InkStroke.hairline,
            color: context.ink.hairline,
          ),
          const SizedBox(height: InkSpacing.m),
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.5,
            ),
            child: SingleChildScrollView(
              child: SelectableText(
                e.message.isEmpty ? '（无消息内容）' : e.message,
                style: context.tsCaption.copyWith(
                  fontFamily: 'monospace',
                  height: 1.5,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _fmtTime(DateTime t) {
    String p(int v) => v.toString().padLeft(2, '0');
    return '${p(t.hour)}:${p(t.minute)}:${p(t.second)}';
  }

  @override
  void dispose() {
    _filter.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final visible = _visible;
    final counts = _counts;
    return InkPageScaffold(
      showBack: true,
      title: '运行日志',
      fab: _scrolled
          ? Padding(
              // 右下角再往左收一点，避免和小胶囊导航/手势区贴边
              padding: const EdgeInsets.only(right: 10),
              child: FloatingActionButton.small(
                tooltip: '回到最新',
                heroTag: null,
                onPressed: _toTop,
                backgroundColor: context.ink.cardFill,
                foregroundColor: context.scheme.onSurface,
                elevation: 2,
                child: const Icon(AppIcons.arrowUp, size: 20),
              ),
            )
          : null,
      fabLocation: FloatingActionButtonLocation.endFloat,
      actions: [
        IconButton(
          tooltip: '清空日志',
          icon: const Icon(AppIcons.delete, size: 20),
          onPressed: _clear,
        ),
        IconButton(
          tooltip: '导出日志',
          icon: const Icon(AppIcons.upload, size: 20),
          onPressed: _exportLog,
        ),
        const SizedBox(width: InkSpacing.xs),
      ],
      body: Column(
        children: [
          const SizedBox(height: InkSpacing.xs),
          // 级别分区：圆角卡片，一张卡一个级别（全部 / 错误 / 警告 / 调试）
          Row(
            children: [
              _LevelCard(
                label: '全部',
                count: counts.all,
                selected: _level == 'ALL',
                tone: null,
                onTap: () => setState(() => _level = 'ALL'),
              ),
              _LevelCard(
                label: '错误',
                count: counts.e,
                selected: _level == 'E',
                tone: InkTone.danger,
                icon: AppIcons.error,
                onTap: () => setState(() => _level = 'E'),
              ),
              _LevelCard(
                label: '警告',
                count: counts.w,
                selected: _level == 'W',
                tone: InkTone.warning,
                icon: AppIcons.warning,
                onTap: () => setState(() => _level = 'W'),
              ),
              _LevelCard(
                label: '调试',
                count: counts.d,
                selected: _level == 'D',
                tone: InkTone.info,
                icon: AppIcons.info,
                onTap: () => setState(() => _level = 'D'),
              ),
            ],
          ),
          const SizedBox(height: InkSpacing.s),
          TextField(
            controller: _filter,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              isDense: true,
              hintText: '搜索模块或内容',
              prefixIcon: Icon(AppIcons.search),
            ),
          ),
          const SizedBox(height: InkSpacing.s),
          Expanded(
            child: visible.isEmpty
                ? InkRefresh(
                    fill: true,
                    onRefresh: _refresh,
                    child: Center(
                      child: Text('暂无日志', style: context.tsSecondary),
                    ),
                  )
                : InkRefresh(
                    onRefresh: _refresh,
                    child: ListView.builder(
                      controller: _scroll,
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: EdgeInsets.only(
                        bottom: inkPagePadding(context).bottom + 56,
                      ),
                      itemCount: visible.length,
                      itemBuilder: (context, i) => _LogCard(
                        entry: visible[i],
                        onTap: () => _showDetail(visible[i]),
                        onLongPress: () =>
                            _copyText(visible[i].message, hint: '该条日志已复制'),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

/// 级别筛选卡：一张圆角卡片对应一个大类，选中时用该级别的语义色描边着色
class _LevelCard extends StatelessWidget {
  const _LevelCard({
    required this.label,
    required this.count,
    required this.selected,
    required this.onTap,
    this.tone,
    this.icon,
  });

  final String label;
  final int count;
  final bool selected;
  final VoidCallback onTap;
  final InkTone? tone;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final ink = context.ink;
    final accent = tone == null
        ? context.scheme.primary
        : inkToneColor(context, tone!);
    // 文字按级别固定配色：错误红、警告黄（琥珀），调试/全部用正文色
    final levelColor = switch (tone) {
      InkTone.danger => ink.danger,
      InkTone.warning => ink.warning,
      _ => context.scheme.onSurface,
    };
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 3),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(InkRadius.card),
            onTap: onTap,
            child: AnimatedContainer(
              duration: InkMotion.fast,
              curve: InkMotion.standard,
              padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
              decoration: BoxDecoration(
                color: selected
                    ? Color.alphaBlend(
                        accent.withValues(alpha: 0.14), ink.cardFill)
                    : ink.cardFill,
                borderRadius: BorderRadius.circular(InkRadius.card),
                border: Border.all(
                  color: selected
                      ? accent.withValues(alpha: 0.55)
                      : ink.hairline,
                  width: selected ? 1 : InkStroke.hairline,
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (icon != null) ...[
                        Icon(icon, size: 13, color: levelColor),
                        const SizedBox(width: 3),
                      ],
                      Text(
                        label,
                        style: context.tsCaption.copyWith(
                          color: levelColor,
                          fontWeight:
                              selected ? FontWeight.w600 : FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '$count',
                    style: context.tsBodyStrong.copyWith(
                      fontSize: 17,
                      color: levelColor,
                    ),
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

/// 单条日志卡片：级别徽标 + 模块 + 关键消息 + 时间
class _LogCard extends StatelessWidget {
  final _LogEntry entry;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  const _LogCard({
    required this.entry,
    required this.onTap,
    required this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final (label, tone) = _levelMeta(entry.level);
    return GestureDetector(
      onLongPress: onLongPress,
      child: InkCard(
        margin: const EdgeInsets.only(bottom: InkSpacing.s),
        padding: const EdgeInsets.symmetric(
          horizontal: InkSpacing.m,
          vertical: InkSpacing.s + 2,
        ),
        onTap: onTap,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InkTag(text: label, tone: tone),
            const SizedBox(width: InkSpacing.m),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          entry.tag,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.tsBodyStrong,
                        ),
                      ),
                      const SizedBox(width: InkSpacing.s),
                      Text(_time(entry.time), style: context.tsSecondary),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    entry.message.isEmpty ? '（无消息内容）' : entry.message,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: context.tsCaption,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _time(DateTime t) {
    String p(int v) => v.toString().padLeft(2, '0');
    return '${p(t.hour)}:${p(t.minute)}:${p(t.second)}';
  }
}

/// 输出详细日志开关：关闭=查看级（仅 W/E），打开=调试级（含 D 级细节）。
class LogDetailRow extends StatefulWidget {
  const LogDetailRow({super.key});

  @override
  State<LogDetailRow> createState() => _LogDetailRowState();
}

class _LogDetailRowState extends State<LogDetailRow> {
  @override
  Widget build(BuildContext context) {
    return InkSettingTile(
      title: '输出详细日志',
      icon: AppIcons.tune,
      iconTone: InkTone.info,
      trailing: Switch(
        value: AppLog.debugDetail,
        onChanged: (on) async {
          await AppLog.setDetail(on);
          if (!context.mounted) return;
          setState(() {});
          showInkToast(
            context,
            on ? '已开启详细日志（调试级）' : '已关闭详细日志（仅警告与错误）',
          );
        },
      ),
    );
  }
}

/// 日志保留天数选择（超过的天数自动清理）。
class LogRetentionRow extends StatefulWidget {
  const LogRetentionRow({super.key});

  @override
  State<LogRetentionRow> createState() => _LogRetentionRowState();
}

class _LogRetentionRowState extends State<LogRetentionRow> {
  @override
  Widget build(BuildContext context) {
    return InkSettingTile(
      title: '日志保留',
      icon: AppIcons.time,
      iconTone: InkTone.info,
      trailing: SegmentedButton<int>(
        showSelectedIcon: false,
        style: const ButtonStyle(
          visualDensity: VisualDensity.compact,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          minimumSize: WidgetStatePropertyAll(Size(0, 32)),
          padding: WidgetStatePropertyAll(
            EdgeInsets.symmetric(horizontal: 8),
          ),
          textStyle: WidgetStatePropertyAll(TextStyle(fontSize: 12)),
        ),
        segments: const [
          ButtonSegment(value: 3, label: Text('3 天')),
          ButtonSegment(value: 7, label: Text('7 天')),
          ButtonSegment(value: 30, label: Text('30 天')),
        ],
        selected: {AppLog.retentionDays},
        onSelectionChanged: (sel) async {
          await AppLog.setRetention(sel.first);
          if (!context.mounted) return;
          setState(() {});
          showInkToast(context, '日志保留已设为 ${sel.first} 天');
        },
      ),
    );
  }
}
