import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/data_providers.dart';
import '../../providers/settings_provider.dart';
import '../../theme/ink_tokens.dart';
import '../../util/account_data_cleaner.dart';
import '../../util/app_log.dart';
import '../../util/storage_usage.dart';
import '../widgets/ink_dialog.dart';
import '../widgets/ink_notice.dart';
import '../widgets/ink_page.dart';

/// 存储占用页：饼状图展示各项占用 + 清除入口（二次确认）
class StoragePage extends ConsumerStatefulWidget {
  const StoragePage({super.key});

  @override
  ConsumerState<StoragePage> createState() => _StoragePageState();
}

class _Cat {
  final String name;
  final int bytes;
  const _Cat(this.name, this.bytes);
}

class _StoragePageState extends ConsumerState<StoragePage> {
  List<_Cat> _cats = [];
  int _total = 0;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _compute();
  }

  Future<void> _compute() async {
    setState(() => _loading = true);
    final report = await computeStorageUsage();
    if (!mounted) return;
    setState(() {
      _cats = [for (final b in report.buckets) _Cat(b.name, b.bytes)];
      _total = report.total;
      _loading = false;
    });
  }

  String _fmt(int b) {
    if (b < 1024) return '$b B';
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(1)} KB';
    return '${(b / 1024 / 1024).toStringAsFixed(2)} MB';
  }

  /// 圆环中心：不足 1 MB 时精确到 KB，避免小体积显示成 0
  String _ringLabel(int b) {
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(1)} KB';
    return '${(b / 1024 / 1024).toStringAsFixed(1)} MB';
  }

  Future<void> _confirm(
    String title,
    String msg,
    Future<void> Function() act,
    String doneMsg, {
    VoidCallback? invalidate,
  }) async {
    final ok = await showInkDialog(
      context,
      title: title,
      message: msg,
      confirmText: '清理',
      danger: true,
    );
    if (!ok) return;
    await act();
    invalidate?.call();
    AppLog.d('存储', '$title：$doneMsg');
    if (mounted) {
      showInkToast(context, doneMsg);
      _compute();
    }
  }

  Future<void> _clearTimetable() => _confirm(
    '清理课表缓存',
    '只删除本机缓存的课表，下次进入课表会自动重新下载，不影响账号与成绩。',
    () => AccountDataCleaner.clearTimetableCache(),
    '课表缓存已清理',
    invalidate: () => ref.invalidate(timetableProvider),
  );

  Future<void> _clearAcademic() => _confirm(
    '清理学业缓存',
    '只删除本机缓存的成绩与考试数据，下次进入学业页会自动重新下载。',
    () => AccountDataCleaner.clearAcademicCache(),
    '学业缓存已清理',
    invalidate: () {
      ref.invalidate(gradesProvider);
      ref.invalidate(examsProvider);
      ref.invalidate(academicProvider);
    },
  );

  Future<void> _clearLogs() => _confirm(
    '清理运行日志',
    '只删除本机运行日志，用于排查问题的记录会被清空，不影响任何数据。',
    AppLog.clear,
    '运行日志已清理',
  );

  Future<void> _clearBackgrounds() =>
      _confirm('清理背景图片', '会删除本机保存的全部背景图片，并把背景恢复为默认。', () async {
        await AccountDataCleaner.clearBackgroundImages();
        await ref.read(settingsProvider.notifier).clearBackgroundImages();
      }, '背景图片已清理');

  Future<void> _clearFavorites() => _confirm(
    '清理收藏教室',
    '会清空收藏的教室列表，之后可以在自习室页面重新收藏。',
    () => AccountDataCleaner.clearFavorites(),
    '收藏教室已清理',
  );

  Future<void> _clearPairing() => _confirm(
    '清理情侣配对',
    '会解除本机保存的情侣配对，合看课表将不可用，需要对方重新配对。',
    () => AccountDataCleaner.clearPairing(),
    '情侣配对已清理',
  );

  Future<void> _clearSafeBatch() => _confirm(
    '清理缓存与日志',
    '将清理课表缓存、成绩/考试缓存和运行日志；账号、设置与背景图片保留。',
    () async {
      await AccountDataCleaner.clearTimetableCache();
      await AccountDataCleaner.clearAcademicCache();
      await AppLog.clear();
    },
    '缓存与日志已清理',
    invalidate: () {
      ref.invalidate(timetableProvider);
      ref.invalidate(gradesProvider);
      ref.invalidate(examsProvider);
      ref.invalidate(academicProvider);
    },
  );

  /// 分组：把占用按「用户能理解的对象」归类，可清理项才给操作
  static const List<(String, List<String>)> _groups = [
    ('学习数据', ['课表缓存', '成绩/考试缓存']),
    ('个人内容', ['背景图片', '收藏教室', '情侣配对', '设置与配对']),
    ('运行记录', ['日志']),
    ('会话与网页', ['登录会话', '网页数据']),
    ('系统文件', ['系统缓存', '其他文件']),
  ];

  VoidCallback? _actionOf(String name) => switch (name) {
    '课表缓存' => _clearTimetable,
    '成绩/考试缓存' => _clearAcademic,
    '日志' => _clearLogs,
    '背景图片' => _clearBackgrounds,
    '收藏教室' => _clearFavorites,
    '情侣配对' => _clearPairing,
    _ => null,
  };

  @override
  Widget build(BuildContext context) {
    final palette = <Color>[
      for (final t in InkCourseTints.of(context)) t.$2,
      const Color(0xFF6B7280),
    ];
    final colors = [
      for (var i = 0; i < _cats.length; i++) palette[i % palette.length],
    ];
    final byName = {for (final c in _cats) c.name: c.bytes};
    return InkPageScaffold(
      showBack: true,
      title: '储存和占用',
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.only(
                top: InkSpacing.xs,
                bottom: InkSpacing.l,
              ),
              children: [
                InkCard(
                  child: Column(
                    children: [
                      SizedBox(
                        height: 160,
                        width: 160,
                        child: _PieChart(
                          cats: _cats,
                          total: _total,
                          colors: colors,
                          label: _ringLabel(_total),
                        ),
                      ),
                      const SizedBox(height: InkSpacing.s),
                      Text('共 ${_fmt(_total)}', style: context.tsSecondary),
                      const SizedBox(height: InkSpacing.m),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.tonal(
                          onPressed: _clearSafeBatch,
                          child: const Text('清理缓存与日志'),
                        ),
                      ),
                    ],
                  ),
                ),
                for (final g in _groups)
                  _groupCard(context, colors, byName, g.$1, g.$2),
              ],
            ),
    );
  }

  Widget _groupCard(
    BuildContext context,
    List<Color> colors,
    Map<String, int> byName,
    String title,
    List<String> names,
  ) {
    final rows = <Widget>[];
    for (final name in names) {
      final bytes = byName[name];
      final i = _cats.indexWhere((c) => c.name == name);
      final action = _actionOf(name);
      final color = i < 0
          ? context.ink.secondaryLabel
          : colors[i % colors.length];
      if (rows.isNotEmpty) {
        rows.add(const Divider(height: 1, indent: InkSpacing.l));
      }
      rows.add(
        SizedBox(
          // 所有条目统一行高，有无按钮都不改变卡片高度
          height: 56,
          child: Padding(
            padding: const EdgeInsets.only(
              left: InkSpacing.l,
              right: InkSpacing.s,
            ),
            child: Row(
              children: [
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    color: color,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: InkSpacing.m),
                Expanded(child: Text(name, style: context.tsBody)),
                Text(
                  bytes == null ? '—' : _fmt(bytes),
                  style: context.tsSecondary,
                ),
                // 没数据（或统计不到）的条目不给清理入口
                if (action != null && (bytes ?? 0) > 0)
                  TextButton(
                    onPressed: action,
                    style: TextButton.styleFrom(
                      foregroundColor: context.scheme.primary,
                      minimumSize: const Size(0, 36),
                      padding: const EdgeInsets.symmetric(
                        horizontal: InkSpacing.s,
                      ),
                    ),
                    child: const Text('清理'),
                  )
                else
                  const SizedBox(width: InkSpacing.s),
              ],
            ),
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            InkSpacing.xs,
            InkSpacing.s,
            InkSpacing.xs,
            InkSpacing.xs,
          ),
          child: Text(title, style: context.tsCaption),
        ),
        InkCard(
          padding: EdgeInsets.zero,
          child: Column(children: rows),
        ),
      ],
    );
  }
}

/// 简单饼状图（使用 CustomPainter，无第三方依赖）
class _PieChart extends StatelessWidget {
  final List<_Cat> cats;
  final int total;
  final List<Color> colors;
  final String label;
  const _PieChart({
    required this.cats,
    required this.total,
    required this.colors,
    required this.label,
  });

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: _PiePainter(
        cats: cats,
        total: total,
        colors: colors,
        label: label,
        emptyColor: context.ink.hairline,
        labelStyle: context.tsBodyStrong,
      ),
      child: const SizedBox.expand(),
    );
  }
}

class _PiePainter extends CustomPainter {
  final List<_Cat> cats;
  final int total;
  final List<Color> colors;
  final String label;
  final Color emptyColor;
  final TextStyle labelStyle;
  _PiePainter({
    required this.cats,
    required this.total,
    required this.colors,
    required this.label,
    required this.emptyColor,
    required this.labelStyle,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.shortestSide * 0.34;
    final rect = Rect.fromCircle(center: center, radius: radius);
    if (total <= 0) {
      final p = Paint()
        ..color = emptyColor
        ..strokeWidth = 14
        ..style = PaintingStyle.stroke;
      canvas.drawCircle(rect.center, rect.width / 2, p);
    } else {
      final p = Paint()
        ..strokeWidth = 14
        ..style = PaintingStyle.stroke;
      var start = -3.14159265 / 2;
      for (var i = 0; i < cats.length; i++) {
        final c = cats[i];
        final sweep = 2 * 3.14159265 * c.bytes / total;
        p.color = colors[i];
        canvas.drawArc(rect, start, sweep, false, p);
        start += sweep;
      }
    }
    // 中心文字：不足 1 MB 时按 KB 显示
    final tp = TextPainter(
      text: TextSpan(text: label, style: labelStyle),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout(maxWidth: rect.width);
    tp.paint(
      canvas,
      Offset(rect.center.dx - tp.width / 2, rect.center.dy - tp.height / 2),
    );
  }

  @override
  bool shouldRepaint(covariant _PiePainter old) =>
      old.total != total ||
      old.label != label ||
      old.cats != cats ||
      old.colors != colors;
}
