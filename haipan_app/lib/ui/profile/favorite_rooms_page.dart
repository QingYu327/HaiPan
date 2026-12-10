import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../api/jw_apis.dart';
import '../../design_system/components/app_sheet.dart';
import '../../design_system/tokens/app_space.dart';
import '../../providers/session_provider.dart';
import '../../theme/ink_tokens.dart';
import '../../util/app_log.dart';
import '../../util/error_text.dart';
import '../../util/section_times.dart';
import '../../util/term_utils.dart';
import '../widgets/app_icons.dart';
import '../widgets/common.dart';
import '../widgets/ink_notice.dart';
import '../widgets/ink_page.dart';
import '../widgets/ink_stagger.dart';

/// 空教室查询（支持校区/楼号/类别下拉、周/星期/节次多选）+ 常用教室收藏
///
/// 收藏以卡片展示，点击查看使用情况，左滑删除；收藏按钮点一次收藏、再点一次取消。
class FavoriteRoomsPage extends ConsumerStatefulWidget {
  const FavoriteRoomsPage({super.key});

  @override
  ConsumerState<FavoriteRoomsPage> createState() => _FavoriteRoomsPageState();
}

class _FavoriteRoomsPageState extends ConsumerState<FavoriteRoomsPage> {
  static const _favKey = 'fav_rooms_v2';
  static const _favLegacyKey = 'fav_rooms_v1';

  // 下拉选项（抓自教务页面）
  static const _xqhOptions = <(String, String)>[
    ('1', '湖光校区'),
    ('2', '海滨校区'),
    ('3', '霞山校区'),
    ('BBF8A51ACEA2144EE053768926D2788B', '阳江校区'),
  ];
  static const _lhOptions = <(String, String)>[
    ('', '全部'),
    ('1', '明德楼'),
    ('2', '望海楼'),
    ('3', '动物医院'),
    ('4', '工厂'),
    ('5', '图海楼'),
    ('6', '林果楼'),
    ('7', '轮机实验楼'),
    ('8', '艺海楼A'),
    ('9', '水产科技楼'),
    ('10', '体育场'),
    ('11', '图书馆（东区）'),
    ('12', '艺海楼B'),
    ('13', '兴海楼'),
    ('14', '兴教楼'),
    ('15', '兴农楼'),
    ('16', '艺海楼C'),
    ('17', '钟海楼'),
    ('18', '广学楼'),
    ('25', '体育馆'),
    ('26', '海科楼'),
    ('27', '海博楼'),
    ('28', '工程训练中心'),
    ('29', '动物科学基地'),
    ('30', '林学后山基地'),
    ('41', '博文楼'),
    ('55', '学生活动中心'),
    ('56', '海创楼'),
    ('00', '线上教学'),
    ('wlh', '无楼号'),
  ];
  static const _cdlbOptions = <(String, String)>[
    ('', '全部'),
    ('01', '多媒体教室'),
    ('02', '语音室'),
    ('03', '实验室'),
    ('04', '计算机房'),
    ('05', '普通教室'),
    ('09', '其它'),
    ('10', '画室'),
    ('11', '绘图教室'),
    ('12', '设计教室'),
    ('13', '声乐教室'),
    ('14', '键盘教室'),
    ('15', '琴房'),
    ('16', '舞蹈教室'),
    ('17', '操场'),
    ('18', '艺术类'),
    ('19', '录像'),
    ('20', '运动场'),
    ('C131816DD14314F1E053768926D2105C', '网络教室'),
    ('BECD43BC8A0C5B3EE053778926D27281', '智慧教室'),
  ];

  // 条件
  String _xqhId = '1';
  String _lh = '';
  String _categoryId = '01';
  final Set<int> _weeks = {};
  final Set<int> _weekdays = {};
  final Set<int> _jcds = {1};
  int _currentWeek = 1;
  final _nameCtrl = TextEditingController();

  // 结果
  List<EmptyRoom>? _rooms;
  bool _loading = false;
  bool _unionUsed = false; // 是否走了"合并多时段"回退
  // 结果内快速筛选（不发请求，纯本地过滤）
  bool _onlyFree = false;
  String _buildingFilter = ''; // '' = 全部楼栋
  final _resultCtrl = TextEditingController();

  static String _buildingOf(EmptyRoom r) =>
      r.jxlmc.trim().isEmpty ? '未标注教学楼' : r.jxlmc.trim();

  List<EmptyRoom> get _filteredRooms {
    final kw = _resultCtrl.text.trim().toLowerCase();
    return [
      for (final r in _rooms ?? const <EmptyRoom>[])
        if ((!_onlyFree || r.available) &&
            (_buildingFilter.isEmpty || _buildingOf(r) == _buildingFilter) &&
            (kw.isEmpty ||
                r.cdmc.toLowerCase().contains(kw) ||
                r.jxlmc.toLowerCase().contains(kw) ||
                r.cdlbmc.toLowerCase().contains(kw)))
          r,
    ];
  }

  /// 楼栋 → 间数：用于结果上方的快捷筛选胶囊（不随筛选变化，避免选项跳动）
  Map<String, int> get _buildingCounts {
    final map = <String, int>{};
    for (final r in _rooms ?? const <EmptyRoom>[]) {
      final key = _buildingOf(r);
      map[key] = (map[key] ?? 0) + 1;
    }
    final entries = map.entries.toList()
      ..sort((a, b) => _naturalCompare(a.key, b.key));
    return Map.fromEntries(entries);
  }

  /// 按教学楼分组，组内按教室名自然排序（102 在 99 之后）
  Map<String, List<EmptyRoom>> get _groupedRooms {
    final map = <String, List<EmptyRoom>>{};
    for (final r in _filteredRooms) {
      (map[_buildingOf(r)] ??= []).add(r);
    }
    for (final list in map.values) {
      list.sort((a, b) => _naturalCompare(a.cdmc, b.cdmc));
    }
    return Map.fromEntries(
      map.entries.toList()..sort((a, b) => _naturalCompare(a.key, b.key)),
    );
  }

  // 收藏
  final _favCtrl = TextEditingController();
  List<EmptyRoom> _favRooms = [];

  @override
  void initState() {
    super.initState();
    // 进页面即按「现在」预选：当前教学周 + 今天 + 此刻所在（或紧接着的）节次
    final now = DateTime.now();
    _currentWeek = TermUtils.estimatedCurrentWeek(TermUtils.currentTerm()) ?? 1;
    _weeks.add(_currentWeek);
    _weekdays.add(now.weekday);
    _jcds
      ..clear()
      ..add(_sectionAt(now));
    _loadFav();
  }

  /// 当前时间对应的节次：落在某节内（或该节开始前的课间）就取这一节，
  /// 今天的课都上完了则取最后一节；作息表为空时回退第 1 节。
  int _sectionAt(DateTime now) {
    final mins = now.hour * 60 + now.minute;
    final times = SectionTimes.current.where((t) => t.isSet).toList()
      ..sort((a, b) => a.section.compareTo(b.section));
    if (times.isEmpty) return 1;
    for (final t in times) {
      if (mins <= t.endMinutes) return t.section;
    }
    return times.last.section;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _favCtrl.dispose();
    _resultCtrl.dispose();
    super.dispose();
  }

  // ---------------- 收藏读写（迁移旧版纯字符串） ----------------
  Future<void> _loadFav() async {
    final p = await SharedPreferences.getInstance();
    final raw = p.getString(_favKey);
    var fav = <EmptyRoom>[];
    if (raw != null && raw.trim().isNotEmpty) {
      try {
        final list = (jsonDecode(raw) as List);
        fav = [
          for (final e in list)
            EmptyRoom.fromMap(Map<String, dynamic>.from(e as Map)),
        ];
      } catch (_) {
        fav = const [];
      }
    }
    // 旧版（纯字符串列表）迁移
    if (fav.isEmpty) {
      final legacy = p.getStringList(_favLegacyKey) ?? const [];
      if (legacy.isNotEmpty) {
        fav = [
          for (final s in legacy) EmptyRoom.fromMap({'cdmc': s}),
        ];
        await p.remove(_favLegacyKey);
        await _saveFav(fav);
      }
    }
    if (mounted) setState(() => _favRooms = fav);
  }

  Future<void> _saveFav(List<EmptyRoom> fav) async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_favKey, jsonEncode([for (final r in fav) r.toMap()]));
  }

  bool _sameRoom(EmptyRoom a, EmptyRoom b) =>
      (a.cdbh.isNotEmpty && b.cdbh.isNotEmpty && a.cdbh == b.cdbh) ||
      a.cdmc == b.cdmc;

  /// 收藏开关：点一次收藏，再点一次取消
  Future<void> _toggleFav(EmptyRoom r) async {
    final wasFav = _favRooms.any((f) => _sameRoom(f, r));
    setState(() {
      if (wasFav) {
        _favRooms = _favRooms.where((f) => !_sameRoom(f, r)).toList();
        AppLog.d('空教室', '取消收藏 ${r.cdmc}');
      } else {
        _favRooms = [..._favRooms, r];
        AppLog.d('空教室', '收藏 ${r.cdmc}');
      }
    });
    await _saveFav(_favRooms);
    if (!mounted) return;
    showInkToast(context, wasFav ? '已取消收藏 ${r.cdmc}' : '已收藏 ${r.cdmc}');
  }

  Future<void> _removeFav(EmptyRoom r) async {
    final before = _favRooms.length;
    setState(
      () => _favRooms = _favRooms.where((f) => !_sameRoom(f, r)).toList(),
    );
    await _saveFav(_favRooms);
    AppLog.d('空教室', '删除收藏 ${r.cdmc}（${before - _favRooms.length}>0）');
    if (mounted) showInkToast(context, '已删除收藏 ${r.cdmc}');
  }

  Future<void> _addFavByInput() async {
    final name = _favCtrl.text.trim();
    if (name.isEmpty) {
      showInkToast(context, '请输入教室名称');
      return;
    }
    _favCtrl.clear();
    await _toggleFav(EmptyRoom.fromMap({'cdmc': name}));
  }

  /// 多选 chip：点一次选中、再点一次取消
  void _toggle(Set<int> set, int v) {
    setState(() {
      if (set.contains(v)) {
        set.remove(v);
      } else {
        set.add(v);
      }
    });
  }

  // ---------------- 查询 ----------------
  /// 查询代号：用户连续改条件时，旧查询的结果直接丢弃，避免覆盖新结果
  int _searchGen = 0;

  // 极端情况收紧：多时段回退最多 12 组、每组只取 1 页、总耗时不超过 20 秒
  static const int _unionMaxCombos = 12;
  static const Duration _unionBudget = Duration(seconds: 20);
  static const int _unionConcurrency = 4;

  Future<void> _search() async {
    if (_weeks.isEmpty || _weekdays.isEmpty || _jcds.isEmpty) {
      showInkToast(context, '请至少选择周次、星期和节次各一项');
      return;
    }
    // 空教室走的是教务登录态接口，未登录时只会返回登录页，直接提示更清楚
    if (ref.read(sessionProvider).status != SessionStatus.loggedIn) {
      showInkToast(context, '未登录，请先登录后再查询空教室', error: true);
      return;
    }
    final gen = ++_searchGen;
    setState(() {
      _loading = true;
      _rooms = null;
      _unionUsed = false;
      // 新一批结果沿用旧的楼栋筛选会让人以为「没结果」，一并复位
      _buildingFilter = '';
    });
    final sw = Stopwatch()..start();
    try {
      var list = await ref
          .read(emptyRoomApiProvider)
          .query(
            weeks: _weeks.toList()..sort(),
            weekdays: _weekdays.toList()..sort(),
            jcds: _jcds.toList()..sort(),
            categoryId: _categoryId,
            building: _lh,
            name: _nameCtrl.text.trim(),
            xqhId: _xqhId,
          );
      if (!mounted || gen != _searchGen) return;

      // 多条件（周/星期/节次任一项多选）且直接查询为空时：
      // 教务端按 "同时空闲(AND)" 判定，多选会让结果趋空。此时按单时段分别查询后合并（OR），
      // 只要在任意所选时段空闲即返回，解决"扩大筛选反而无数据"。
      if (list.isEmpty &&
          (_weeks.length > 1 || _weekdays.length > 1 || _jcds.length > 1)) {
        final merged = await _unionBroad();
        if (!mounted || gen != _searchGen) return;
        if (merged.isNotEmpty) {
          list = merged;
          _unionUsed = true;
        }
      }

      // 可用（可借）优先，其余在后
      final sorted = [...list]
        ..sort((a, b) {
          if (a.available == b.available) return 0;
          return a.available ? -1 : 1;
        });
      setState(() {
        _loading = false;
        _rooms = sorted;
      });
      if (list.isEmpty) {
        showInkToast(context, '未查到空闲教室');
      } else {
        showInkToast(
          context,
          _unionUsed
              ? '查到 ${sorted.length} 间空闲教室（已按所选时段合并）'
              : '查到 ${sorted.length} 间空闲教室',
        );
      }
      AppLog.feature(
        '空教室查询',
        ok: true,
        ms: sw.elapsedMilliseconds,
        detail: '${sorted.length} 间${_unionUsed ? '（合并查询）' : ''}',
      );
    } catch (e) {
      if (!mounted || gen != _searchGen) return;
      AppLog.feature(
        '空教室查询',
        ok: false,
        ms: sw.elapsedMilliseconds,
        detail: AppLog.brief(e),
      );
      // 原始异常只进日志页，界面统一给一句可读原因
      setState(() => _loading = false);
      showInkToast(context, friendlyErrorText(e, action: '查询空教室'), error: true);
    }
  }

  /// 均匀抽样：组合过多时也覆盖到后面的周次/时段，而不是只查前几个
  static List<T> _sampleEven<T>(List<T> src, int cap) {
    if (src.length <= cap) return src;
    final out = <T>[];
    for (var i = 0; i < cap; i++) {
      out.add(src[((i + 0.5) * src.length / cap).floor()]);
    }
    return out;
  }

  /// 按单时段组合查询后并集。
  /// 极端情况：所有维度全选会产生上千种组合，这里做三重收紧
  /// （最多 12 组、每组 1 页 100 间、总预算 20 秒）；
  /// 组间最多 4 路并发，兼顾速度与教务端压力。
  Future<List<EmptyRoom>> _unionBroad() async {
    AppLog.d('空教室', '多选查询为空，尝试按单时段合并（并发限 4）');
    final all = <String, EmptyRoom>{};
    // 周次优先当前周，最多取 2 个，避免跨 20 周乱查
    final weeks = (_weeks.toList()..sort()).take(2).toList();
    final weekdays = _weekdays.toList()..sort();
    final jcds = _jcds.toList()..sort();
    final combos = <(int, int, int)>[
      for (final w in weeks)
        for (final d in weekdays)
          for (final s in jcds) (w, d, s),
    ];
    final picked = _sampleEven(combos, _unionMaxCombos);
    final deadline = DateTime.now().add(_unionBudget);
    var next = 0;

    Future<void> runOne((int, int, int) combo) async {
      final (w, d, s) = combo;
      try {
        final r = await ref
            .read(emptyRoomApiProvider)
            .query(
              weeks: [w],
              weekdays: [d],
              jcds: [s],
              categoryId: _categoryId,
              building: _lh,
              name: _nameCtrl.text.trim(),
              xqhId: _xqhId,
              maxPages: 1,
              budget: const Duration(seconds: 8),
            );
        for (final e in r) {
          if (e.cdbh.isNotEmpty) all[e.cdbh] = e;
        }
      } catch (_) {
        // 单个时段失败不阻塞整体
      }
    }

    Future<void> worker() async {
      while (next < picked.length && DateTime.now().isBefore(deadline)) {
        await runOne(picked[next++]);
      }
    }

    await Future.wait([for (var i = 0; i < _unionConcurrency; i++) worker()]);
    AppLog.d(
      '空教室',
      '单时段合并得到 ${all.length} 间（${picked.length}/${combos.length} 组）',
    );
    return all.values.toList();
  }

  // ---------------- 收藏使用情况弹层 ----------------
  void _showFavDetail(EmptyRoom r) {
    showFitSheet<void>(
      context: context,
      title: r.cdmc,
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpace.xl,
          AppSpace.sm,
          AppSpace.xl,
          AppSpace.lg,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FilledButton.icon(
              onPressed: () async {
                Navigator.pop(ctx);
                await _checkFavUsage(r);
              },
              icon: const Icon(AppIcons.examEvent, size: 18),
              label: const Text('查看使用情况'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _checkFavUsage(EmptyRoom r) async {
    if (_weeks.isEmpty || _weekdays.isEmpty || _jcds.isEmpty) {
      showInkToast(context, '请先选择查询条件（周次/星期/节次各一项）');
      return;
    }
    AppLog.d('空教室', '查收藏使用情况 ${r.cdmc}');
    // 查询需 1~2s，先给转圈占位，避免"点了没反应"
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const _LoadingOverlay(message: '正在查询该教室使用情况…'),
    );
    try {
      final res = await ref
          .read(emptyRoomApiProvider)
          .query(
            weeks: _weeks.toList()..sort(),
            weekdays: _weekdays.toList()..sort(),
            jcds: _jcds.toList()..sort(),
            categoryId: _categoryId,
            building: _lh,
            name: r.cdmc,
            xqhId: _xqhId,
            maxPages: 3,
            budget: const Duration(seconds: 12),
          );
      if (!mounted) return;
      _dismissLoading();
      final free = res.any((e) => _sameRoom(e, r));
      _showFavUsageResult(r, free: free);
    } catch (e) {
      AppLog.e('空教室', '使用情况查询失败：${AppLog.brief(e)}');
      if (!mounted) return;
      _dismissLoading();
      showInkToast(
        context,
        friendlyErrorText(e, action: '查询教室使用情况'),
        error: true,
      );
    }
  }

  void _dismissLoading() {
    try {
      Navigator.of(context, rootNavigator: true).pop();
    } catch (_) {
      // 对话框已被关闭时忽略
    }
  }

  void _showFavUsageResult(EmptyRoom r, {required bool free}) {
    final tone = free ? context.ink.success : context.ink.danger;
    showFitSheet<void>(
      context: context,
      title: '「${r.cdmc}」使用情况',
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpace.xl,
          AppSpace.sm,
          AppSpace.xl,
          AppSpace.lg,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(
                horizontal: InkSpacing.m,
                vertical: InkSpacing.xl,
              ),
              decoration: BoxDecoration(
                color: tone.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(InkRadius.control),
                border: Border.all(
                  color: tone.withValues(alpha: 0.22),
                  width: InkStroke.hairline,
                ),
              ),
              child: Column(
                children: [
                  Icon(
                    free ? AppIcons.examEvent : AppIcons.error,
                    size: 30,
                    color: tone,
                  ),
                  const SizedBox(height: InkSpacing.s),
                  Text(
                    free ? '该时段空闲' : '该时段已被占用',
                    style: context.tsBodyStrong.copyWith(color: tone),
                  ),
                  const SizedBox(height: InkSpacing.xs),
                  Text(
                    '查询时间：周${_weeks.join(',')}'
                    ' 星期${_weekdays.join(',')}'
                    ' 节次${_jcds.join(',')}',
                    textAlign: TextAlign.center,
                    style: context.tsSecondary,
                  ),
                ],
              ),
            ),
            const InkSectionHeader(
              title: '基本信息',
              padding: EdgeInsets.only(top: InkSpacing.l, bottom: InkSpacing.s),
            ),
            _infoRow('场地类别', r.cdlbmc),
            _infoRow('教学楼', r.jxlmc),
            _infoRow('座位数', r.zws),
            _infoRow('校区', r.xqmc),
            _infoRow('使用部门', r.sybm),
            _infoRow('备注', r.bz),
          ],
        ),
      ),
    );
  }

  Widget _infoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 72, child: Text(label, style: context.tsSecondary)),
          Expanded(
            child: Text(value.isEmpty ? '—' : value, style: context.tsBody),
          ),
        ],
      ),
    );
  }

  // ---------------- UI ----------------
  /// 周次摘要：一行说完「选了几周」，点击才展开弹层。
  String _weeksLabel() {
    final list = _weeks.toList()..sort();
    if (list.isEmpty) return '未选择';
    if (list.length == 1) {
      final w = list.first;
      return w == _currentWeek ? '第 $w 周（本周）' : '第 $w 周';
    }
    final contiguous = [
      for (var i = 0; i < list.length - 1; i++) list[i + 1] - list[i] == 1,
    ].every((x) => x);
    if (contiguous) return '第 ${list.first}–${list.last} 周';
    return '已选 ${list.length} 周（${list.take(3).join('、')}${list.length > 3 ? '…' : ''}）';
  }

  Widget _pickerRow(String label, String value, VoidCallback onTap) {
    final ink = context.ink;
    // 与 InkSelect(field) 完全同构：浅底 Material + 3dp 内缩涟漪 + 44 高，
    // 否则周次这一行会显得像另一套控件（此前是 40 高 + 描边）。
    return Row(
      children: [
        SizedBox(width: 76, child: Text(label, style: context.tsLabel)),
        Expanded(
          child: Material(
            color: ink.groupedBackground,
            borderRadius: BorderRadius.circular(InkRadius.control),
            clipBehavior: Clip.antiAlias,
            child: SizedBox(
              height: 44,
              child: Padding(
                padding: const EdgeInsets.all(3),
                child: InkWell(
                  borderRadius: BorderRadius.circular(InkRadius.control - 2),
                  onTap: onTap,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: InkSpacing.m - 3,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            value,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: context.tsBody,
                          ),
                        ),
                        const SizedBox(width: InkSpacing.xs),
                        Icon(
                          AppIcons.expandMore,
                          size: 18,
                          color: ink.secondaryLabel,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// 一行等分格子：星期 7 格、节次 10 格，点到即选，不再换行铺满。
  Widget _segRow(String label, List<String> names, Set<int> set) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _label(label),
        const SizedBox(height: InkSpacing.s),
        Row(
          children: [
            for (var i = 0; i < names.length; i++) ...[
              if (i > 0) const SizedBox(width: 5),
              Expanded(
                child: _SegCell(
                  label: names[i],
                  selected: set.contains(i + 1),
                  onTap: () => _toggle(set, i + 1),
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }

  /// 周次弹层：4×5 网格多选 + 本周/单双周快捷；确认后才写回页面状态。
  Future<void> _pickWeeks() async {
    final temp = <int>{..._weeks};
    var confirmed = false;
    await showAppSheet<void>(
      context: context,
      title: '选择周次',
      // 与课表的周次半窗保持一致的高度与最小档位
      initialSize: 0.56,
      minSize: 0.3,
      opaque: true,
      builder: (sheetContext, controller) => StatefulBuilder(
        builder: (sheetCtx, setSheet) {
          void apply(void Function() fn) => setSheet(fn);
          final allSingle =
              temp.length == 10 &&
              List.generate(10, (i) => i * 2 + 1).every(temp.contains);
          final allDouble =
              temp.length == 10 &&
              List.generate(10, (i) => i * 2 + 2).every(temp.contains);
          return ListView(
            controller: controller,
            padding: const EdgeInsets.fromLTRB(
              InkSpacing.xl,
              InkSpacing.s,
              InkSpacing.xl,
              InkSpacing.l,
            ),
            children: [
              Wrap(
                spacing: InkSpacing.s,
                runSpacing: InkSpacing.s,
                children: [
                  _FilterPill(
                    label: '本周',
                    selected: temp.length == 1 && temp.contains(_currentWeek),
                    onTap: () => apply(() {
                      temp
                        ..clear()
                        ..add(_currentWeek);
                    }),
                  ),
                  _FilterPill(
                    label: '单周',
                    selected: allSingle,
                    onTap: () => apply(() {
                      temp
                        ..clear()
                        ..addAll([for (var i = 1; i <= 20; i += 2) i]);
                    }),
                  ),
                  _FilterPill(
                    label: '双周',
                    selected: allDouble,
                    onTap: () => apply(() {
                      temp
                        ..clear()
                        ..addAll([for (var i = 2; i <= 20; i += 2) i]);
                    }),
                  ),
                  _FilterPill(
                    label: '全部',
                    selected: temp.length == 20,
                    onTap: () => apply(() {
                      temp
                        ..clear()
                        ..addAll([for (var i = 1; i <= 20; i++) i]);
                    }),
                  ),
                ],
              ),
              const SizedBox(height: InkSpacing.l),
              for (var row = 0; row < 4; row++) ...[
                if (row > 0) const SizedBox(height: InkSpacing.s),
                Row(
                  children: [
                    for (var col = 0; col < 5; col++) ...[
                      if (col > 0) const SizedBox(width: InkSpacing.s),
                      Expanded(
                        child: _WeekCell(
                          week: row * 5 + col + 1,
                          selected: temp.contains(row * 5 + col + 1),
                          isCurrent: row * 5 + col + 1 == _currentWeek,
                          onTap: () => apply(() {
                            final w = row * 5 + col + 1;
                            if (!temp.remove(w)) temp.add(w);
                          }),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
              const SizedBox(height: InkSpacing.l),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.of(sheetCtx).pop(),
                      child: const Text('取消'),
                    ),
                  ),
                  const SizedBox(width: InkSpacing.m),
                  Expanded(
                    child: FilledButton(
                      onPressed: () {
                        confirmed = true;
                        Navigator.of(sheetCtx).pop();
                      },
                      child: Text('确定（${temp.length} 周）'),
                    ),
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
    if (confirmed && mounted) {
      setState(
        () => _weeks
          ..clear()
          ..addAll(temp),
      );
    }
  }

  Widget _label(String text) => Text(text, style: context.tsLabel);

  @override
  Widget build(BuildContext context) {
    final filtered = _filteredRooms;
    final grouped = _groupedRooms;
    final buildings = _buildingCounts;
    final totalRooms = _rooms?.length ?? 0;
    final freeRooms = (_rooms ?? const <EmptyRoom>[])
        .where((r) => r.available)
        .length;
    return InkPageScaffold(
      showBack: true,
      title: '空教室',
      // 标题固定，仅内容滚动。用 ListView 而不是 SingleChildScrollView：
      // 筛选切换时只构建视口内的楼栋卡，避免一次同步排布上百行教室造成卡顿。
      body: ListView(
        padding: EdgeInsets.only(bottom: inkPagePadding(context).bottom),
        children: [
          const InkSectionHeader(title: '查询条件'),
          InkCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _dropdown(
                  '校区',
                  _xqhOptions,
                  _xqhId,
                  (v) => setState(() => _xqhId = v),
                ),
                const SizedBox(height: InkSpacing.m),
                _dropdown(
                  '场地类别',
                  _cdlbOptions,
                  _categoryId,
                  (v) => setState(() => _categoryId = v),
                ),
                const SizedBox(height: InkSpacing.m),
                _dropdown(
                  '楼号',
                  _lhOptions,
                  _lh,
                  (v) => setState(() => _lh = v),
                ),
                const SizedBox(height: InkSpacing.l),
                // 周次 20 项平铺要占 4 行，收成一行摘要 + 弹层多选；
                // 星期/节次项数少，各用一行等分格子，点到即选。
                _pickerRow('周次', _weeksLabel(), _pickWeeks),
                const SizedBox(height: InkSpacing.m),
                _segRow('星期', const [
                  '一',
                  '二',
                  '三',
                  '四',
                  '五',
                  '六',
                  '日',
                ], _weekdays),
                const SizedBox(height: InkSpacing.m),
                _segRow('节次', [for (var i = 1; i <= 10; i++) '$i'], _jcds),
                const SizedBox(height: InkSpacing.l),
                TextField(
                  controller: _nameCtrl,
                  decoration: const InputDecoration(
                    labelText: '场地名/编号（可选）',
                    isDense: true,
                  ),
                ),
                const SizedBox(height: InkSpacing.m),
                FilledButton.icon(
                  onPressed: _loading ? null : _search,
                  icon: _loading
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(AppIcons.search, size: 18),
                  label: Text(_loading ? '查询中…' : '查询空闲教室'),
                ),
              ],
            ),
          ),
          if (_rooms != null) ...[
            if (_rooms!.isEmpty) ...[
              const SizedBox(height: InkSpacing.l),
              InkCard(
                child: Column(
                  children: [
                    Icon(
                      AppIcons.inbox,
                      size: 30,
                      color: context.ink.secondaryLabel,
                    ),
                    const SizedBox(height: InkSpacing.s),
                    Text('该时段暂无空闲教室', style: context.tsBodyStrong),
                    const SizedBox(height: InkSpacing.xs),
                    Text(
                      '试试把周次、星期、节次各只选一项',
                      textAlign: TextAlign.center,
                      style: context.tsSecondary,
                    ),
                  ],
                ),
              ),
            ] else ...[
              InkSectionHeader(
                title: '空闲教室',
                trailing: InkTag(
                  text: '可借 $freeRooms / 共 $totalRooms 间',
                  tone: InkTone.success,
                ),
              ),
              // 结果内快速筛选：本地过滤，不重新请求教务
              InkCard(
                padding: const EdgeInsets.fromLTRB(
                  InkSpacing.m,
                  InkSpacing.m,
                  InkSpacing.m,
                  InkSpacing.m,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextField(
                      controller: _resultCtrl,
                      onChanged: (_) => setState(() {}),
                      textInputAction: TextInputAction.search,
                      decoration: const InputDecoration(
                        hintText: '筛选教室名 / 楼栋',
                        prefixIcon: Icon(AppIcons.search, size: 18),
                        isDense: true,
                        border: InputBorder.none,
                      ),
                    ),
                    const SizedBox(height: InkSpacing.s),
                    _OnlyFreeToggle(
                      value: _onlyFree,
                      freeCount: freeRooms,
                      totalCount: totalRooms,
                      onChanged: (v) {
                        setState(() => _onlyFree = v);
                        AppLog.d(
                          '空教室',
                          v ? '只看可借：$freeRooms/$totalRooms 间' : '显示全部',
                        );
                        showInkToast(
                          context,
                          v ? '只看可借：$freeRooms 间' : '已显示全部 $totalRooms 间',
                        );
                      },
                    ),
                    // 楼栋快捷筛选：225 间教室时先点楼，比逐栋展开快得多
                    if (buildings.length > 1) ...[
                      const SizedBox(height: InkSpacing.m),
                      Wrap(
                        spacing: InkSpacing.s,
                        runSpacing: InkSpacing.s,
                        children: [
                          _FilterPill(
                            label: '全部 ${filtered.length}',
                            selected: _buildingFilter.isEmpty,
                            onTap: () => setState(() => _buildingFilter = ''),
                          ),
                          for (final e in buildings.entries)
                            _FilterPill(
                              label: '${e.key} ${e.value}',
                              selected: _buildingFilter == e.key,
                              onTap: () => setState(
                                () => _buildingFilter = _buildingFilter == e.key
                                    ? ''
                                    : e.key,
                              ),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: InkSpacing.s),
              if (filtered.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: InkSpacing.l),
                  child: Center(
                    child: Text('没有符合筛选条件的教室', style: context.tsSecondary),
                  ),
                )
              else
                for (var i = 0; i < grouped.length; i++)
                  InkStaggerIn(
                    key: ValueKey('b-${grouped.keys.elementAt(i)}'),
                    index: i,
                    child: _BuildingGroup(
                      // 键只跟楼栋走：筛选开关不会重建/重挂载整栋卡，
                      // 既保留用户手动展开的状态，也避免一次渲染上百行。
                      key: ValueKey(grouped.keys.elementAt(i)),
                      name: grouped.keys.elementAt(i),
                      rooms: grouped.values.elementAt(i),
                      initiallyExpanded: false,
                      isFav: (r) => _favRooms.any((f) => _sameRoom(f, r)),
                      onFav: _toggleFav,
                    ),
                  ),
              const SizedBox(height: InkSpacing.xs),
            ],
          ],
          InkSectionHeader(
            title: '我的收藏',
            trailing: InkTag(text: '${_favRooms.length} 间'),
          ),
          // 简洁搜索框：一个输入框 + 一个添加按钮，少装饰、突出功能
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _favCtrl,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _addFavByInput(),
                  decoration: const InputDecoration(
                    hintText: '输入教室名',
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: InkSpacing.s),
              FilledButton(
                onPressed: _addFavByInput,
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: InkSpacing.l),
                ),
                child: const Text('添加'),
              ),
            ],
          ),
          const SizedBox(height: InkSpacing.s),
          if (_favRooms.isEmpty)
            InkCard(
              child: Column(
                children: [
                  Icon(
                    AppIcons.star,
                    size: 26,
                    color: context.ink.secondaryLabel,
                  ),
                  const SizedBox(height: InkSpacing.s),
                  Text('暂无收藏', style: context.tsBodyStrong),
                ],
              ),
            )
          else
            for (final r in _favRooms)
              Dismissible(
                key: ValueKey('fav_${r.cdbh.isNotEmpty ? r.cdbh : r.cdmc}'),
                direction: DismissDirection.endToStart,
                background: Container(
                  alignment: Alignment.centerRight,
                  padding: const EdgeInsets.only(right: InkSpacing.xl),
                  margin: const EdgeInsets.only(bottom: InkSpacing.s),
                  decoration: BoxDecoration(
                    color: context.ink.danger.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(InkRadius.card),
                  ),
                  child: Icon(AppIcons.delete, color: context.ink.danger),
                ),
                onDismissed: (_) => _removeFav(r),
                child: _FavCard(room: r, onTap: () => _showFavDetail(r)),
              ),
          const SizedBox(height: InkSpacing.l),
        ],
      ),
    );
  }

  /// 下拉：菜单高度限制约 5 项，超出部分上下滑动浏览
  Widget _dropdown(
    String label,
    List<(String, String)> options,
    String value,
    ValueChanged<String> onChanged,
  ) {
    return Row(
      children: [
        SizedBox(width: 76, child: Text(label, style: context.tsLabel)),
        Expanded(
          child: InkSelect<String>(
            value: value,
            options: [
              for (final (v, t) in options) InkSelectOption(value: v, label: t),
            ],
            onChanged: onChanged,
          ),
        ),
      ],
    );
  }
}

/// 按教学楼分组的结果卡：默认收起，由用户按需展开，避免一次渲染上百条
class _BuildingGroup extends StatefulWidget {
  const _BuildingGroup({
    super.key,
    required this.name,
    required this.rooms,
    required this.initiallyExpanded,
    required this.isFav,
    required this.onFav,
  });

  final String name;
  final List<EmptyRoom> rooms;
  final bool initiallyExpanded;
  final bool Function(EmptyRoom) isFav;
  final void Function(EmptyRoom) onFav;

  @override
  State<_BuildingGroup> createState() => _BuildingGroupState();
}

class _BuildingGroupState extends State<_BuildingGroup> {
  /// 每帧挂载的行数：225 间的楼一次建完会卡 1~2 秒，
  /// 分批挂载让列表逐条出现，也把解析/布局压力摊到多帧。
  /// 按 60fps 节拍每次只建 4 行，单帧工作量更小，长列表尾部也不掉帧。
  static const int _rowsPerTick = 4;
  static const Duration _tick = Duration(milliseconds: 16);

  late bool _expanded = widget.initiallyExpanded;
  late int _freeCount;
  int _visible = 0;
  Timer? _pump;

  /// 已挂载行的缓存：每个 tick 只构建新增的几行，
  /// 旧行复用同一 Widget 实例，Element 会直接跳过重建（避免 O(n²) 重排）。
  final List<Widget> _rows = <Widget>[];
  int _builtCount = 0;

  @override
  void initState() {
    super.initState();
    _freeCount = widget.rooms.where((r) => r.available).length;
    if (_expanded) _startPump(from: 0);
  }

  @override
  void didUpdateWidget(covariant _BuildingGroup oldWidget) {
    super.didUpdateWidget(oldWidget);
    _freeCount = widget.rooms.where((r) => r.available).length;
    // 收藏开关会让父级重建并生成新的列表实例，但教室内容没变；
    // 只按实例判断会误判成「换了一批结果」，重新分批挂载导致整组闪一下。
    final roomsChanged =
        oldWidget.name != widget.name ||
        !_sameRooms(oldWidget.rooms, widget.rooms);
    if (roomsChanged) {
      if (_expanded) {
        _startPump(from: 0);
      } else {
        _pump?.cancel();
        _rows.clear();
        _builtCount = 0;
        _visible = 0;
      }
    } else if (_expanded) {
      // 父级重建可能带来新的收藏状态：原地刷新已出现行，不重播分批动画
      _rows.clear();
      _builtCount = 0;
      _fillTo(_visible);
    }
  }

  static bool _sameRooms(List<EmptyRoom> a, List<EmptyRoom> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].cdbh != b[i].cdbh || a[i].cdmc != b[i].cdmc) return false;
    }
    return true;
  }

  void _fillTo(int target) {
    for (var i = _builtCount; i < target; i++) {
      if (i > 0) {
        _rows.add(
          RepaintBoundary(
            child: Divider(
              height: 1,
              thickness: InkStroke.hairline,
              color: context.ink.hairline,
            ),
          ),
        );
      }
      final room = widget.rooms[i];
      _rows.add(
        RepaintBoundary(
          child: _RoomRow(
            key: ValueKey('room_${room.cdbh}_${room.cdmc}'),
            room: room,
            // 组标题已经是楼名，行内去掉重复前缀，扫读更快
            building: widget.name,
            isFav: widget.isFav(room),
            onFav: () => widget.onFav(room),
          ),
        ),
      );
    }
    if (target > _builtCount) _builtCount = target;
  }

  void _startPump({required int from}) {
    _pump?.cancel();
    _visible = from.clamp(0, widget.rooms.length);
    _rows.clear();
    _builtCount = 0;
    _fillTo(_visible);
    _pump = Timer.periodic(_tick, (t) {
      if (!mounted || !_expanded) {
        t.cancel();
        return;
      }
      final next = (_visible + _rowsPerTick).clamp(0, widget.rooms.length);
      _fillTo(next);
      setState(() => _visible = next);
      if (next >= widget.rooms.length) t.cancel();
    });
  }

  void _onExpanded(bool v) {
    if (v) {
      _startPump(from: 0);
    } else {
      _pump?.cancel();
      _rows.clear();
      _builtCount = 0;
      _visible = 0;
    }
    setState(() => _expanded = v);
  }

  @override
  void dispose() {
    _pump?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ink = context.ink;
    final rooms = widget.rooms;
    return InkCard(
      margin: const EdgeInsets.only(bottom: InkSpacing.s),
      padding: EdgeInsets.zero,
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          initiallyExpanded: widget.initiallyExpanded,
          onExpansionChanged: _onExpanded,
          tilePadding: const EdgeInsets.symmetric(horizontal: InkSpacing.l),
          childrenPadding: const EdgeInsets.fromLTRB(
            InkSpacing.l,
            0,
            InkSpacing.l,
            InkSpacing.s,
          ),
          shape: const Border(),
          collapsedShape: const Border(),
          iconColor: ink.secondaryLabel,
          collapsedIconColor: ink.secondaryLabel,
          title: Text(
            widget.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: context.tsBodyStrong,
          ),
          subtitle: Text(
            '${rooms.length} 间，可借 $_freeCount',
            style: context.tsSecondary,
          ),
          // ExpansionTile 默认会把 children 全部挂载成零高度，
          // 225 间教室一次全建完会卡 1~2 秒；展开后按帧分批挂载。
          children: [if (_expanded) ..._rows],
        ),
      ),
    );
  }
}

/// 自然排序：逐段比较数字/文本，让 102 排在 99 之后
int _naturalCompare(String a, String b) {
  final re = RegExp(r'\d+|\D+');
  final ta = re.allMatches(a).map((m) => m.group(0)!).toList();
  final tb = re.allMatches(b).map((m) => m.group(0)!).toList();
  for (var i = 0; i < ta.length && i < tb.length; i++) {
    final na = int.tryParse(ta[i]);
    final nb = int.tryParse(tb[i]);
    final c = (na != null && nb != null)
        ? na.compareTo(nb)
        : ta[i].compareTo(tb[i]);
    if (c != 0) return c;
  }
  return ta.length.compareTo(tb.length);
}

/// 单行等分格子（星期 / 节次）：选中填充主色，未选中用浅底 + 发丝线
class _SegCell extends StatelessWidget {
  const _SegCell({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = context.scheme;
    final ink = context.ink;
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: AnimatedContainer(
        duration: InkMotion.fast,
        curve: InkMotion.standard,
        height: 38,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? cs.primary : ink.groupedBackground,
          borderRadius: BorderRadius.circular(InkRadius.control),
          border: Border.all(
            color: selected ? cs.primary : ink.hairline,
            width: InkStroke.hairline,
          ),
        ),
        child: Text(
          label,
          maxLines: 1,
          style: InkTextStyles.label.copyWith(
            fontWeight: FontWeight.w600,
            color: selected ? cs.onPrimary : ink.secondaryLabel,
          ),
        ),
      ),
    );
  }
}

/// 周次弹层里的方格：当前周描边标「本周」，选中填充主色
class _WeekCell extends StatelessWidget {
  const _WeekCell({
    required this.week,
    required this.selected,
    required this.isCurrent,
    required this.onTap,
  });

  final int week;
  final bool selected;
  final bool isCurrent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = context.scheme;
    final ink = context.ink;
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: AnimatedContainer(
        duration: InkMotion.fast,
        curve: InkMotion.standard,
        height: 48,
        decoration: BoxDecoration(
          color: selected ? cs.primary : ink.groupedBackground,
          borderRadius: BorderRadius.circular(InkRadius.control),
          border: Border.all(
            color: selected || isCurrent ? cs.primary : ink.hairline,
            width: selected || isCurrent
                ? InkStroke.emphasized
                : InkStroke.hairline,
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              '$week',
              style: InkTextStyles.label.copyWith(
                fontWeight: FontWeight.w700,
                color: selected ? cs.onPrimary : cs.onSurface,
              ),
            ),
            Text(
              isCurrent ? '本周' : '',
              style: TextStyle(
                fontSize: 9,
                height: 1.2,
                color: selected ? cs.onPrimary : cs.primary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 「只看可借」开关卡：整卡可点，选中后实心主色，一眼可见。
class _OnlyFreeToggle extends StatelessWidget {
  const _OnlyFreeToggle({
    required this.value,
    required this.freeCount,
    required this.totalCount,
    required this.onChanged,
  });

  final bool value;
  final int freeCount;
  final int totalCount;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final cs = context.scheme;
    final ink = context.ink;
    final fg = value ? cs.onPrimary : cs.primary;
    final bg = value
        ? cs.primary
        : Color.alphaBlend(
            cs.primaryContainer.withValues(alpha: 0.5),
            ink.cardFill,
          );
    return Semantics(
      button: true,
      toggled: value,
      label: '只看可借',
      child: InkWell(
        onTap: () => onChanged(!value),
        borderRadius: BorderRadius.circular(InkRadius.control),
        child: AnimatedContainer(
          duration: InkMotion.fast,
          curve: InkMotion.standard,
          padding: const EdgeInsets.symmetric(
            horizontal: InkSpacing.m,
            vertical: InkSpacing.s + 2,
          ),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(InkRadius.control),
            border: Border.all(
              color: value ? cs.primary : cs.primary.withValues(alpha: 0.30),
              width: InkStroke.hairline,
            ),
          ),
          child: Row(
            children: [
              Icon(AppIcons.check, size: 18, color: fg),
              const SizedBox(width: InkSpacing.s),
              Text('只看可借', style: context.tsBodyStrong.copyWith(color: fg)),
              const Spacer(),
              Text(
                '$freeCount / $totalCount 间',
                style: context.tsSecondary.copyWith(
                  color: value
                      ? cs.onPrimary.withValues(alpha: 0.9)
                      : cs.onSurfaceVariant,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(width: InkSpacing.s),
              Icon(
                value
                    ? Icons.radio_button_checked
                    : Icons.radio_button_unchecked,
                size: 18,
                color: fg,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 筛选胶囊：圆角 + 主色选中态
class _FilterPill extends StatelessWidget {
  const _FilterPill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = context.scheme;
    final ink = context.ink;
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: AnimatedContainer(
        duration: InkMotion.fast,
        curve: InkMotion.standard,
        padding: const EdgeInsets.symmetric(
          horizontal: InkSpacing.m,
          vertical: 7,
        ),
        decoration: BoxDecoration(
          color: selected ? cs.primary : ink.groupedBackground,
          borderRadius: BorderRadius.circular(InkRadius.pill),
          border: Border.all(
            color: selected ? cs.primary : ink.hairline,
            width: InkStroke.hairline,
          ),
        ),
        child: Text(
          label,
          maxLines: 1,
          style: InkTextStyles.label.copyWith(
            fontWeight: FontWeight.w600,
            color: selected ? cs.onPrimary : ink.secondaryLabel,
          ),
        ),
      ),
    );
  }
}

/// 分组内的教室行（收藏按钮：再点取消）
class _RoomRow extends StatelessWidget {
  final EmptyRoom room;
  final String building;
  final bool isFav;
  final VoidCallback onFav;
  const _RoomRow({
    super.key,
    required this.room,
    required this.building,
    required this.isFav,
    required this.onFav,
  });

  @override
  Widget build(BuildContext context) {
    final ink = context.ink;
    // 「明德楼A1103」在明德楼分组里只显示「A1103」
    final stripped = building.isNotEmpty && room.cdmc.startsWith(building)
        ? room.cdmc.substring(building.length).trim()
        : room.cdmc;
    final title = stripped.isEmpty ? room.cdmc : stripped;
    // 列表本身来自「空闲教室」查询，能出现在结果里就说明所选时段空闲；
    // sfkjy=否 只代表教务标记为不可借用，并不等于被占用（此前误显示为“占用”）。
    final borrowable = room.sfkjy != '否';
    final meta = [
      if (room.cdlbmc.isNotEmpty) room.cdlbmc,
      if (room.zws.isNotEmpty) '${room.zws}座',
      if (room.xqmc.isNotEmpty) room.xqmc,
    ].join('，');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: InkSpacing.s),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.tsBodyStrong,
                ),
                if (meta.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    meta,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.tsSecondary,
                  ),
                ],
                if (room.bz.isNotEmpty || room.sybm.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    [
                      if (room.sybm.isNotEmpty) '${room.sybm}使用',
                      if (room.bz.isNotEmpty) room.bz,
                    ].join('，'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.tsSecondary,
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: InkSpacing.s),
          Column(
            children: [
              InkTag(
                text: borrowable ? '空闲' : '不可借用',
                tone: borrowable ? InkTone.success : InkTone.warning,
              ),
              // 星标按钮压到 34dp：一屏能多看两行教室，点击热区仍够用
              IconButton(
                tooltip: isFav ? '取消收藏' : '收藏',
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(
                  width: 34,
                  height: 30,
                ),
                iconSize: 19,
                icon: Icon(
                  isFav ? AppIcons.starFilled : AppIcons.star,
                  color: isFav ? context.scheme.primary : ink.secondaryLabel,
                ),
                onPressed: onFav,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 收藏卡片：点击查看使用情况，左滑删除
class _FavCard extends StatelessWidget {
  final EmptyRoom room;
  final VoidCallback onTap;
  const _FavCard({required this.room, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final meta = [
      if (room.jxlmc.isNotEmpty) room.jxlmc,
      if (room.cdlbmc.isNotEmpty) room.cdlbmc,
      if (room.zws.isNotEmpty) '${room.zws}座',
      if (room.sybm.isNotEmpty) '${room.sybm}使用',
    ].join('，');
    return InkCard(
      margin: const EdgeInsets.only(bottom: InkSpacing.s),
      padding: const EdgeInsets.symmetric(
        horizontal: InkSpacing.l,
        vertical: InkSpacing.m,
      ),
      onTap: onTap,
      child: Row(
        children: [
          InkIconBadge(icon: AppIcons.room, tone: InkTone.info),
          const SizedBox(width: InkSpacing.m),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  room.cdmc,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.tsBodyStrong,
                ),
                if (meta.isNotEmpty) ...[
                  const SizedBox(height: InkSpacing.xs),
                  Text(
                    meta,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.tsSecondary,
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: InkSpacing.s),
          Icon(
            AppIcons.chevronRight,
            size: 18,
            color: context.ink.secondaryLabel,
          ),
        ],
      ),
    );
  }
}

/// 查询加载占位：转圈 + 提示文字
class _LoadingOverlay extends StatelessWidget {
  final String message;
  const _LoadingOverlay({required this.message});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: InkCard(
        padding: const EdgeInsets.symmetric(
          horizontal: InkSpacing.xxl,
          vertical: InkSpacing.xl,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(strokeWidth: 2.6),
            ),
            const SizedBox(width: InkSpacing.m),
            Text(message, style: context.tsBodyStrong),
          ],
        ),
      ),
    );
  }
}
