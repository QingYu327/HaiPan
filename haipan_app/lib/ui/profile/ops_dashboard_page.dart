import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/ops_api.dart';
import '../../theme/ink_tokens.dart';
import '../widgets/app_icons.dart';
import '../widgets/common.dart';
import '../widgets/ink_dialog.dart';
import '../widgets/ink_notice.dart';
import '../widgets/ink_page.dart';

/// 数据屏（仅管理员）：接口健康、业务概况、近 7 天日志与最近错误。
class OpsDashboardPage extends ConsumerStatefulWidget {
  const OpsDashboardPage({super.key});

  @override
  ConsumerState<OpsDashboardPage> createState() => _OpsDashboardPageState();
}

class _OpsDashboardPageState extends ConsumerState<OpsDashboardPage> {
  static const int _days = 7;

  OpsSnapshot? _data;
  Object? _error;
  bool _loading = true;
  bool _clearing = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final d = await OpsApi.load(days: _days);
      if (!mounted) return;
      setState(() {
        _data = d;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  /// 下拉刷新：保留旧数据静默替换，避免整页闪回 loading。
  Future<void> _refresh() async {
    final d = await OpsApi.load(days: _days);
    if (!mounted) return;
    setState(() {
      _data = d;
      _error = null;
      _loading = false;
    });
  }

  /// 清理各线路最近 N 天故障日志：确认后直接删除，再刷新数据屏。
  Future<void> _clearLogs() async {
    final ok = await showInkDialog(
      context,
      title: '清理云端错误日志？',
      message: '将删除各线路最近 $_days 天的故障日志，删除后不可恢复。',
      confirmText: '清理',
      danger: true,
    );
    if (!ok || !mounted) return;
    setState(() => _clearing = true);
    final r = await OpsApi.clearLogs(days: _days);
    if (!mounted) return;
    setState(() => _clearing = false);
    if (r.endpoints == 0) {
      showInkToast(context, '清理失败：线路不可达', error: true);
      return;
    }
    showInkToast(context, '已清理 ${r.removed} 条（${r.endpoints} 个入口）');
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    return InkPageScaffold(showBack: true, title: '数据屏', body: _buildBody());
  }

  Widget _buildBody() {
    final data = _data;
    if (data == null && _loading) return loadingView;
    if (data == null) {
      return ErrorView(error: _error ?? StateError('加载失败'), onRetry: _load);
    }
    return InkRefresh(
      onRefresh: _refresh,
      successMessage: '数据已刷新',
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          0,
          InkSpacing.xs,
          0,
          inkPagePadding(context).bottom,
        ),
        children: [
          _HealthSummary(data: data),
          InkSectionHeader(
            title: '接口健康',
            trailing: InkTag(
              text: '${data.reachable}/${data.endpoints.length} 可达',
              tone: data.allHealthy ? InkTone.success : InkTone.warning,
            ),
          ),
          _EndpointList(items: data.endpoints),
          InkSectionHeader(
            title: '业务概况',
            trailing: InkTag(text: '数据源 ${data.sources.join(' + ')}'),
          ),
          _KpiCard(data: data),
          InkSectionHeader(title: '使用年级分布'),
          _EnrollmentChart(data: data),
          InkSectionHeader(title: '版本分布'),
          _VersionChart(data: data),
          InkSectionHeader(title: '活跃程度'),
          _ActivityChart(data: data),
          InkSectionHeader(title: '近 $_days 天日志'),
          _LogChart(data: data),
          InkSectionHeader(
            title: '最近错误',
            trailing: SizedBox(
              height: 24,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  InkTag(
                    text: data.recent.isEmpty ? '无' : '${data.recent.length} 条',
                    tone: data.recent.isEmpty
                        ? InkTone.neutral
                        : InkTone.warning,
                  ),
                  const SizedBox(width: InkSpacing.xs),
                  IconButton(
                    onPressed: _clearing ? null : _clearLogs,
                    tooltip: '清理日志',
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints.tightFor(
                      width: 22,
                      height: 22,
                    ),
                    visualDensity: VisualDensity.compact,
                    iconSize: 16,
                    icon: const Icon(AppIcons.delete),
                  ),
                ],
              ),
            ),
          ),
          _RecentLogs(items: data.recent),
          const SizedBox(height: InkSpacing.l),
        ],
      ),
    );
  }
}

// ---------------- 总览 ----------------

class _HealthSummary extends StatelessWidget {
  const _HealthSummary({required this.data});

  final OpsSnapshot data;

  @override
  Widget build(BuildContext context) {
    final healthy = data.allHealthy;
    final mainOk = data.mainHealthy;
    return InkCard(
      padding: const EdgeInsets.all(InkSpacing.l),
      child: Row(
        children: [
          InkIconBadge(
            icon: mainOk ? AppIcons.shieldCheck : AppIcons.warning,
            tone: mainOk ? InkTone.success : InkTone.danger,
          ),
          const SizedBox(width: InkSpacing.m),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  mainOk ? (healthy ? '全部入口在线' : '主入口正常') : '部分入口异常',
                  style: context.tsBodyStrong,
                ),
              ],
            ),
          ),
          InkTag(
            text: '${data.logTotal} 条日志',
            tone: data.logTotal > 0 ? InkTone.info : InkTone.neutral,
          ),
        ],
      ),
    );
  }
}

// ---------------- 接口健康 ----------------

class _EndpointList extends StatelessWidget {
  const _EndpointList({required this.items});

  final List<OpsEndpointHealth> items;

  @override
  Widget build(BuildContext context) {
    return InkCard(
      padding: const EdgeInsets.symmetric(
        horizontal: InkSpacing.l,
        vertical: InkSpacing.xs,
      ),
      child: Column(
        children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0)
              Divider(
                height: 1,
                thickness: InkStroke.hairline,
                color: context.ink.hairline,
              ),
            _EndpointRow(item: items[i]),
          ],
        ],
      ),
    );
  }
}

class _EndpointRow extends StatelessWidget {
  const _EndpointRow({required this.item});

  final OpsEndpointHealth item;

  @override
  Widget build(BuildContext context) {
    final cs = context.scheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: InkSpacing.s + 2),
      child: Row(
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: item.ok ? cs.primary : cs.error,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: InkSpacing.m),
          Expanded(
            child: Text(
              item.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.tsBodyStrong,
            ),
          ),
          const SizedBox(width: InkSpacing.s),
          item.ok
              ? InkTag(text: '${item.ms} ms', tone: InkTone.success)
              : InkTag(
                  text: item.note.isEmpty ? '不可达' : item.note,
                  tone: InkTone.danger,
                ),
        ],
      ),
    );
  }
}

// ---------------- 业务概况 ----------------

class _KpiCard extends StatelessWidget {
  const _KpiCard({required this.data});

  final OpsSnapshot data;

  @override
  Widget build(BuildContext context) {
    return InkCard(
      padding: const EdgeInsets.all(InkSpacing.l),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: _KpiTile(label: '用户总数', value: '${data.usersTotal}'),
              ),
              const SizedBox(width: InkSpacing.s),
              Expanded(
                child: _KpiTile(label: '7 日活跃', value: '${data.active7d}'),
              ),
            ],
          ),
          const SizedBox(height: InkSpacing.s),
          Row(
            children: [
              Expanded(
                child: _KpiTile(label: '今日活跃', value: '${data.active1d}'),
              ),
              const SizedBox(width: InkSpacing.s),
              Expanded(
                child: _KpiTile(
                  label: '反馈待处理',
                  value: '${data.feedbackPending}',
                ),
              ),
            ],
          ),
          const SizedBox(height: InkSpacing.m),
          Row(
            children: [
              _MiniStat(label: '更新黑名单', value: '${data.updateBlock}'),
              _MiniStat(label: 'APP 白名单', value: '${data.appAllow}'),
              _MiniStat(label: '版本数', value: '${data.versions.length}'),
            ],
          ),
        ],
      ),
    );
  }
}

class _KpiTile extends StatelessWidget {
  const _KpiTile({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: InkSpacing.m,
        vertical: InkSpacing.s + 2,
      ),
      decoration: BoxDecoration(
        color: context.ink.groupedBackground,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: context.tsCaption.copyWith(
              color: context.ink.secondaryLabel,
            ),
          ),
          const SizedBox(height: 2),
          Text(value, style: context.tsBodyStrong),
        ],
      ),
    );
  }
}

class _MiniStat extends StatelessWidget {
  const _MiniStat({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Column(
        children: [
          Text(value, style: context.tsBodyStrong),
          const SizedBox(height: 1),
          Text(
            label,
            style: context.tsCaption.copyWith(
              color: context.ink.secondaryLabel,
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------- 用户画像图表 ----------------

/// 入学年份分布：学号前四位为入学年份。
class _EnrollmentChart extends StatelessWidget {
  const _EnrollmentChart({required this.data});

  final OpsSnapshot data;

  @override
  Widget build(BuildContext context) {
    final entries = data.enroll.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    if (entries.isEmpty) {
      return const _EmptyChart(text: '还没有可统计的学号');
    }
    final maxV = entries.fold<int>(0, (m, e) => e.value > m ? e.value : m);
    final color = context.scheme.primary;
    return InkCard(
      padding: const EdgeInsets.all(InkSpacing.l),
      child: Column(
        children: [
          for (var i = 0; i < entries.length; i++) ...[
            if (i > 0) const SizedBox(height: InkSpacing.s),
            _HBar(
              label: '${entries[i].key} 级',
              value: entries[i].value,
              max: maxV,
              color: color.withValues(alpha: 0.82),
              labelWidth: 58,
            ),
          ],
        ],
      ),
    );
  }
}

/// 版本分布：按在线设备数从高到低取前 8 个版本。
class _VersionChart extends StatelessWidget {
  const _VersionChart({required this.data});

  final OpsSnapshot data;

  @override
  Widget build(BuildContext context) {
    final entries = data.versions.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    if (entries.isEmpty) {
      return const _EmptyChart(text: '还没有版本上报');
    }
    final shown = entries.take(8).toList();
    final maxV = shown.first.value;
    final color = context.scheme.primary;
    return InkCard(
      padding: const EdgeInsets.all(InkSpacing.l),
      child: Column(
        children: [
          for (var i = 0; i < shown.length; i++) ...[
            if (i > 0) const SizedBox(height: InkSpacing.s),
            _HBar(
              label: shown[i].key,
              value: shown[i].value,
              max: maxV,
              color: color.withValues(alpha: i == 0 ? 0.82 : 0.55),
              labelWidth: 126,
            ),
          ],
        ],
      ),
    );
  }
}

/// 活跃程度：今日 / 近 7 日 / 近 30 日 / 更久未活跃。
class _ActivityChart extends StatelessWidget {
  const _ActivityChart({required this.data});

  final OpsSnapshot data;

  @override
  Widget build(BuildContext context) {
    final total = data.usersTotal;
    if (total <= 0) {
      return const _EmptyChart(text: '还没有用户数据');
    }
    final today = data.active1d.clamp(0, total).toInt();
    final week = (data.active7d - data.active1d).clamp(0, total).toInt();
    final month = (data.active30d - data.active7d).clamp(0, total).toInt();
    final stale = (total - data.active30d).clamp(0, total).toInt();
    final parts = [
      (label: '今日活跃', value: today, color: context.scheme.primary),
      (label: '近 7 日', value: week, color: inkToneColor(context, InkTone.info)),
      (
        label: '近 30 日',
        value: month,
        color: inkToneColor(context, InkTone.warning),
      ),
      (
        label: '更久/沉睡',
        value: stale,
        color: context.ink.secondaryLabel.withValues(alpha: 0.32),
      ),
    ];
    return InkCard(
      padding: const EdgeInsets.all(InkSpacing.l),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: SizedBox(
              height: 16,
              child: Row(
                children: [
                  for (final p in parts)
                    if (p.value > 0)
                      Expanded(
                        flex: p.value,
                        child: Container(color: p.color),
                      ),
                ],
              ),
            ),
          ),
          const SizedBox(height: InkSpacing.m),
          Wrap(
            spacing: InkSpacing.m,
            runSpacing: InkSpacing.s,
            children: [
              for (final p in parts)
                _Legend(
                  color: p.color,
                  label: p.label,
                  value: p.value,
                  total: total,
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _HBar extends StatelessWidget {
  const _HBar({
    required this.label,
    required this.value,
    required this.max,
    required this.color,
    required this.labelWidth,
  });

  final String label;
  final int value;
  final int max;
  final Color color;
  final double labelWidth;

  @override
  Widget build(BuildContext context) {
    final ratio = max <= 0 ? 0.0 : (value / max).clamp(0.0, 1.0);
    return Row(
      children: [
        SizedBox(
          width: labelWidth,
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: context.tsCaption.copyWith(
              color: context.ink.secondaryLabel,
            ),
          ),
        ),
        const SizedBox(width: InkSpacing.s),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(5),
            child: Container(
              height: 10,
              color: context.ink.groupedBackground,
              alignment: Alignment.centerLeft,
              child: FractionallySizedBox(
                widthFactor: ratio,
                heightFactor: 1,
                child: Container(color: color),
              ),
            ),
          ),
        ),
        const SizedBox(width: InkSpacing.s),
        SizedBox(
          width: 34,
          child: Text(
            '$value',
            textAlign: TextAlign.right,
            style: context.tsCaption.copyWith(
              fontFeatures: const [FontFeature.tabularFigures()],
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}

class _Legend extends StatelessWidget {
  const _Legend({
    required this.color,
    required this.label,
    required this.value,
    required this.total,
  });

  final Color color;
  final String label;
  final int value;
  final int total;

  @override
  Widget build(BuildContext context) {
    final pct = total <= 0 ? 0 : (value * 100 / total).round();
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Text('$label $pct%', style: context.tsCaption),
      ],
    );
  }
}

class _EmptyChart extends StatelessWidget {
  const _EmptyChart({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return InkCard(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: InkSpacing.s),
          child: Text(text, style: context.tsSecondary),
        ),
      ),
    );
  }
}

// ---------------- 日志图表与列表 ----------------

class _LogChart extends StatelessWidget {
  const _LogChart({required this.data});

  final OpsSnapshot data;

  @override
  Widget build(BuildContext context) {
    final cs = context.scheme;
    // 优先用服务端返回的统计窗口（含无日志日期），旧服务端缺该字段时退回 byDay。
    final all = data.days.isNotEmpty
        ? data.days
        : (data.byDay.keys.toList()..sort());
    final shown = all.length > 7 ? all.sublist(all.length - 7) : all;
    var maxV = 0;
    for (final d in shown) {
      final v = data.byDay[d] ?? 0;
      if (v > maxV) maxV = v;
    }
    final levels = data.byLevel.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    return InkCard(
      padding: const EdgeInsets.all(InkSpacing.l),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (shown.isEmpty)
            Text(
              '近 7 天暂无日志',
              style: context.tsCaption.copyWith(
                color: context.ink.secondaryLabel,
              ),
            )
          else
            SizedBox(
              height: 130,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  for (final d in shown)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 3),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            Text(
                              '${data.byDay[d] ?? 0}',
                              style: context.tsCaption.copyWith(
                                fontSize: 10,
                                color: context.ink.secondaryLabel,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Container(
                              height: _barHeight(data.byDay[d] ?? 0, maxV),
                              decoration: BoxDecoration(
                                color: cs.primary.withValues(alpha: 0.82),
                                borderRadius: BorderRadius.circular(4),
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              _shortDay(d),
                              style: context.tsCaption.copyWith(
                                fontSize: 10,
                                color: context.ink.secondaryLabel,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          if (levels.isNotEmpty) ...[
            const SizedBox(height: InkSpacing.m),
            Wrap(
              spacing: InkSpacing.s,
              runSpacing: InkSpacing.s,
              children: [
                for (final e in levels)
                  InkTag(text: '${e.key} ${e.value}', tone: _levelTone(e.key)),
              ],
            ),
          ],
        ],
      ),
    );
  }

  double _barHeight(int v, int maxV) {
    if (maxV <= 0 || v <= 0) return 4;
    return 6 + 64 * (v / maxV);
  }

  String _shortDay(String day) {
    final parts = day.split('-');
    if (parts.length == 3) return '${parts[1]}-${parts[2]}';
    return day;
  }

  InkTone _levelTone(String level) {
    switch (level) {
      case 'E':
      case 'F':
      case 'ERROR':
        return InkTone.danger;
      case 'W':
      case 'WARN':
        return InkTone.warning;
      default:
        return InkTone.neutral;
    }
  }
}

class _RecentLogs extends StatelessWidget {
  const _RecentLogs({required this.items});

  final List<OpsLogItem> items;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) {
      return InkCard(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: InkSpacing.s),
            child: Text('近期没有错误日志', style: context.tsSecondary),
          ),
        ),
      );
    }
    return InkCard(
      padding: const EdgeInsets.symmetric(
        horizontal: InkSpacing.l,
        vertical: InkSpacing.xs,
      ),
      child: Column(
        children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0)
              Divider(
                height: 1,
                thickness: InkStroke.hairline,
                color: context.ink.hairline,
              ),
            _LogRow(item: items[i]),
          ],
        ],
      ),
    );
  }
}

class _LogRow extends StatelessWidget {
  const _LogRow({required this.item});

  final OpsLogItem item;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: InkSpacing.s + 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                _fmt(item.time),
                style: context.tsCaption.copyWith(
                  color: context.ink.secondaryLabel,
                ),
              ),
              const SizedBox(width: InkSpacing.s),
              InkTag(text: item.level, tone: _tone(item.level)),
              const SizedBox(width: InkSpacing.xs),
              InkTag(
                text: item.source,
                tone: item.source == 'Worker' ? InkTone.info : InkTone.neutral,
              ),
              const SizedBox(width: InkSpacing.s),
              Expanded(
                child: Text(
                  item.ver,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: context.tsCaption.copyWith(
                    color: context.ink.secondaryLabel,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: InkSpacing.xs),
          Text(
            item.msg,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: context.tsBody,
          ),
          if (item.tag.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              item.tag,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.tsCaption.copyWith(
                color: context.ink.secondaryLabel,
              ),
            ),
          ],
        ],
      ),
    );
  }

  String _fmt(DateTime t) {
    String p(int n) => n.toString().padLeft(2, '0');
    return '${p(t.month)}-${p(t.day)} ${p(t.hour)}:${p(t.minute)}';
  }

  InkTone _tone(String level) {
    switch (level) {
      case 'E':
      case 'F':
      case 'ERROR':
        return InkTone.danger;
      case 'W':
      case 'WARN':
        return InkTone.warning;
      default:
        return InkTone.neutral;
    }
  }
}
