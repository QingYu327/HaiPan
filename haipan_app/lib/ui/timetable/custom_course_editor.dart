import 'package:flutter/material.dart';

import '../../design_system/components/app_sheet.dart';
import '../../design_system/tokens/app_space.dart';
import '../../design_system/tokens/app_type.dart';
import '../../models/models.dart';
import '../../theme/ink_page_transition.dart';
import '../../theme/ink_tokens.dart';
import '../widgets/app_icons.dart';
import '../widgets/ink_page.dart';

const _weekdayNames = ['', '一', '二', '三', '四', '五', '六', '日'];

/// 自定义课程的操作结果：保存（新增或改后）或删除
class CustomCourseResult {
  const CustomCourseResult.save(this.entry) : deleted = false;
  const CustomCourseResult.delete() : entry = null, deleted = true;

  final CourseEntry? entry;
  final bool deleted;
}

/// 打开「添加/编辑自定义课程」全屏页。
///
/// 交互约定（对齐原 APP 而非参考稿）：
/// - 星期不手选，由点到的课表格子决定；节数用滑块，周次点一下选、再点取消；
/// - 保存按钮固定在底部，全屏页面不再被键盘/软键盘挤成半窗。
Future<CustomCourseResult?> showCustomCourseEditor(
  BuildContext context, {
  CourseEntry? initial,
  required int weekday,
  required int startSection,
  required int endSection,
  int week = 1,
  int weekCount = 20,
}) {
  return Navigator.of(context).push<CustomCourseResult>(
    InkPageRoute(
      builder: (_) => _CourseEditorPage(
        initial: initial,
        weekday: weekday,
        startSection: startSection,
        endSection: endSection,
        week: week,
        weekCount: weekCount,
      ),
    ),
  );
}

/// 已添加的自定义课程：先弹信息半窗（与教务课程详情同一版式），
/// 底部「编辑」进入全屏编辑页；删除入口统一放在编辑页里。
Future<CustomCourseResult?> showCustomCourseInfo(
  BuildContext context,
  CourseEntry entry,
) async {
  final action = await showFitSheet<String>(
    context: context,
    builder: (_) => _InfoSheet(entry: entry),
  );
  if (action != 'edit' || !context.mounted) return null;
  return showCustomCourseEditor(
    context,
    initial: entry,
    weekday: entry.weekday,
    startSection: entry.startSection,
    endSection: entry.endSection,
    week: entry.weeks.isEmpty ? 1 : entry.weeks.first,
  );
}

/// 课程信息半窗：字段逐行右对齐，与教务课程详情保持一致
class _InfoSheet extends StatelessWidget {
  const _InfoSheet({required this.entry});

  final CourseEntry entry;

  @override
  Widget build(BuildContext context) {
    final time =
        '周${_weekdayNames[entry.weekday]} '
        '第${entry.startSection == entry.endSection ? '${entry.startSection}' : '${entry.startSection}-${entry.endSection}'}节';
    return Padding(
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
          // 课程名与编辑入口同一行，不再单独占底部按钮位
          Row(
            children: [
              Expanded(
                child: Text(
                  entry.kcmc,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              IconButton(
                onPressed: () => Navigator.pop(context, 'edit'),
                tooltip: '编辑',
                icon: const Icon(AppIcons.edit, size: 20),
              ),
            ],
          ),
          const SizedBox(height: AppSpace.xs),
          _infoRow(
            context,
            '教师',
            entry.teacher.trim().isEmpty ? '—' : entry.teacher.trim(),
          ),
          _infoRow(
            context,
            '地点',
            entry.room.trim().isEmpty ? '—' : entry.room.trim(),
          ),
          _infoRow(
            context,
            '周次',
            entry.weeks.isEmpty ? '—' : _weeksText(entry.weeks),
          ),
          _infoRow(context, '时间', time, divider: false),
        ],
      ),
    );
  }

  /// 详情行：左侧固定 72 的字段名，右侧值右对齐，底部一条发丝分隔线
  Widget _infoRow(
    BuildContext context,
    String label,
    String value, {
    bool divider = true,
  }) {
    final scheme = context.scheme;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpace.md),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 72,
                child: Text(
                  label,
                  style: context.appType.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(width: AppSpace.md),
              Expanded(
                child: Text(
                  value,
                  textAlign: TextAlign.end,
                  style: context.appType.bodyMedium?.copyWith(
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
        ),
        if (divider)
          Divider(
            height: 1,
            thickness: 0.6,
            color: scheme.outlineVariant.withValues(alpha: 0.6),
          ),
      ],
    );
  }
}

/// 竖向节数滚轮：中间高亮一行，上下滑动切换节次。
class _SectionWheel extends StatelessWidget {
  const _SectionWheel({
    required this.label,
    required this.controller,
    required this.min,
    required this.max,
    required this.onChanged,
  });

  final String label;
  final FixedExtentScrollController controller;
  final int min;
  final int max;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    const itemExtent = 44.0;
    return Column(
      children: [
        Text(label, style: context.tsCaption),
        const SizedBox(height: InkSpacing.s),
        SizedBox(
          height: itemExtent * 3,
          child: Stack(
            alignment: Alignment.center,
            children: [
              IgnorePointer(
                child: Container(
                  height: itemExtent,
                  margin: const EdgeInsets.symmetric(horizontal: 2),
                  decoration: BoxDecoration(
                    color: context.scheme.primary.withValues(
                      alpha: context.isDark ? 0.18 : 0.10,
                    ),
                    borderRadius: BorderRadius.circular(InkRadius.control),
                  ),
                ),
              ),
              ListWheelScrollView.useDelegate(
                controller: controller,
                itemExtent: itemExtent,
                diameterRatio: 1.5,
                perspective: 0.003,
                physics: const FixedExtentScrollPhysics(),
                overAndUnderCenterOpacity: 0.35,
                onSelectedItemChanged: (i) => onChanged(min + i),
                childDelegate: ListWheelChildBuilderDelegate(
                  childCount: max - min + 1,
                  builder: (context, i) => Center(
                    child: Text(
                      '${min + i}',
                      style: context.tsBodyStrong.copyWith(
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 半窗节数选择：两个滚轮 + 取消/确定
class _SectionPickerSheet extends StatefulWidget {
  const _SectionPickerSheet({
    required this.start,
    required this.end,
    required this.max,
  });

  final int start;
  final int end;
  final int max;

  @override
  State<_SectionPickerSheet> createState() => _SectionPickerSheetState();
}

class _SectionPickerSheetState extends State<_SectionPickerSheet> {
  late int _start = widget.start;
  late int _end = widget.end;
  late final FixedExtentScrollController _startCtrl =
      FixedExtentScrollController(initialItem: widget.start - 1);
  late final FixedExtentScrollController _endCtrl =
      FixedExtentScrollController(initialItem: widget.end - 1);

  @override
  void dispose() {
    _startCtrl.dispose();
    _endCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpace.xl,
        AppSpace.sm,
        AppSpace.xl,
        AppSpace.lg,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _SectionWheel(
                  label: '开始节',
                  controller: _startCtrl,
                  min: 1,
                  max: widget.max,
                  onChanged: (v) => setState(() {
                    _start = v;
                    if (_end < _start) {
                      _end = _start;
                      _endCtrl.jumpToItem(_end - 1);
                    }
                  }),
                ),
              ),
              const SizedBox(width: AppSpace.lg),
              Expanded(
                child: _SectionWheel(
                  label: '结束节',
                  controller: _endCtrl,
                  min: 1,
                  max: widget.max,
                  onChanged: (v) => setState(() {
                    _end = v;
                    if (_end < _start) {
                      _start = _end;
                      _startCtrl.jumpToItem(_start - 1);
                    }
                  }),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpace.lg),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () => Navigator.of(context).pop(),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(48),
                  ),
                  child: const Text('取消'),
                ),
              ),
              const SizedBox(width: AppSpace.md),
              Expanded(
                child: FilledButton(
                  onPressed: () =>
                      Navigator.of(context).pop((_start, _end)),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(48),
                  ),
                  child: const Text('确定'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 添加 / 编辑表单页（全屏）
class _CourseEditorPage extends StatefulWidget {
  const _CourseEditorPage({
    this.initial,
    required this.weekday,
    required this.startSection,
    required this.endSection,
    required this.week,
    required this.weekCount,
  });

  final CourseEntry? initial;
  final int weekday;
  final int startSection;
  final int endSection;

  /// 新增时默认选中的周次：跟随课表当前显示的周，而不是默认全选。
  final int week;
  final int weekCount;

  @override
  State<_CourseEditorPage> createState() => _CourseEditorPageState();
}

class _CourseEditorPageState extends State<_CourseEditorPage> {
  late final TextEditingController _name = TextEditingController(
    text: widget.initial?.kcmc ?? '',
  );
  late final TextEditingController _room = TextEditingController(
    text: widget.initial?.room ?? '',
  );
  late final TextEditingController _teacher = TextEditingController(
    text: widget.initial?.teacher ?? '',
  );

  /// 星期不可改：由打开的课表格子决定
  late final int _weekday = widget.initial?.weekday ?? widget.weekday;
  late double _start = (widget.initial?.startSection ?? widget.startSection)
      .toDouble();
  late double _end = (widget.initial?.endSection ?? widget.endSection)
      .toDouble();

  late int _color = widget.initial?.colorIndex ?? 0;

  /// 选中的周次；新增默认当前课表周，编辑沿用原值
  late Set<int> _weeks = widget.initial != null
      ? {...widget.initial!.weeks}
      : {widget.week.clamp(1, widget.weekCount)};

  @override
  void dispose() {
    _name.dispose();
    _room.dispose();
    _teacher.dispose();
    super.dispose();
  }

  bool get _canSave => _name.text.trim().isNotEmpty && _weeks.isNotEmpty;

  String get _sectionLabel {
    final s = _start.toInt();
    final e = _end.toInt();
    return s == e ? '第 $s 节' : '第 $s–$e 节';
  }

  /// 半窗选择节数：上下滚轮 + 取消/确定，与教务课程编辑一致
  Future<void> _pickSections() async {
    final picked = await showFitSheet<(int, int)>(
      context: context,
      title: '选择节数',
      maxHeightFactor: 0.5,
      builder: (_) => _SectionPickerSheet(
        start: _start.toInt(),
        end: _end.toInt(),
        max: 14,
      ),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _start = picked.$1.toDouble();
      _end = picked.$2.toDouble();
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = InkCourseTints.of(context);
    return InkPageScaffold(
      showBack: true,
      title: widget.initial != null ? '编辑课程' : '添加课程',
      children: [
        _formCard(context),
        const InkSectionHeader(title: '上课节数'),
        InkCard(
          padding: EdgeInsets.zero,
          child: InkSettingTile(
            title: _sectionLabel,
            showDivider: false,
            onTap: _pickSections,
          ),
        ),
        InkSectionHeader(title: '上课周数'),
        InkCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Text(
                    _weeks.isEmpty ? '至少选一周' : '已选 ${_weeks.length} 周',
                    style: context.tsCaption.copyWith(
                      color: _weeks.isEmpty
                          ? inkToneColor(context, InkTone.danger)
                          : context.ink.secondaryLabel,
                    ),
                  ),
                  const Spacer(),
                  ..._weekPresets(context),
                ],
              ),
              const SizedBox(height: InkSpacing.m),
              _weekChips(context),
            ],
          ),
        ),
        const InkSectionHeader(title: '颜色'),
        InkCard(child: _colorRow(context, palette)),
        const SizedBox(height: InkSpacing.l),
        // 与表单同一滚动面，不再悬浮在页面顶层
        _bottomBar(context),
        const SizedBox(height: InkSpacing.s),
      ],
    );
  }

  /// 底部操作条：删除（仅编辑态）+ 保存，固定在页面底部
  Widget _bottomBar(BuildContext context) {
    return Row(
      children: [
        if (widget.initial != null) ...[
          OutlinedButton(
            onPressed: _confirmDelete,
            style: OutlinedButton.styleFrom(
              foregroundColor: inkToneColor(context, InkTone.danger),
              side: BorderSide(
                color: inkToneColor(context, InkTone.danger).withValues(alpha: 0.4),
              ),
              padding: const EdgeInsets.symmetric(horizontal: InkSpacing.l),
            ),
            child: const Text('删除'),
          ),
          const SizedBox(width: InkSpacing.m),
        ],
        Expanded(
          child: FilledButton(
            onPressed: _canSave ? _save : null,
            child: const Text('保存'),
          ),
        ),
      ],
    );
  }

  /// 三个输入框合成一组：一张卡里的三行「固定宽度标签 + 无边框输入」，
  /// 行间用发丝线分隔。避免每行一张卡各自叠底色，出现「颜色 + 边框」双重描边。
  Widget _formCard(BuildContext context) {
    return InkCard(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _formRow(
            context,
            label: '课程名',
            controller: _name,
            hint: '请输入课程名',
            required: true,
            onChanged: (_) => setState(() {}),
          ),
          _formDivider(context),
          _formRow(context, label: '教室', controller: _room, hint: '选填'),
          _formDivider(context),
          _formRow(context, label: '老师', controller: _teacher, hint: '选填'),
        ],
      ),
    );
  }

  Widget _formDivider(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: InkSpacing.l + 64),
      child: Divider(height: 1, thickness: InkStroke.hairline),
    );
  }

  Widget _formRow(
    BuildContext context, {
    required String label,
    required TextEditingController controller,
    required String hint,
    bool required = false,
    ValueChanged<String>? onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: InkSpacing.l),
      child: Row(
        children: [
          SizedBox(
            width: 64,
            child: Row(
              children: [
                Text(
                  label,
                  style: context.tsBody.copyWith(
                    color: context.ink.secondaryLabel,
                  ),
                ),
                if (required)
                  Text(
                    ' *',
                    style: context.tsBody.copyWith(
                      color: inkToneColor(context, InkTone.danger),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: TextField(
              controller: controller,
              onChanged: onChanged,
              textInputAction: TextInputAction.next,
              style: context.tsBody,
              cursorColor: context.scheme.primary,
              decoration: InputDecoration(
                hintText: hint,
                // 主题默认 filled=true 会在卡片底色上再叠一层灰，显式关掉。
                filled: false,
                isDense: true,
                // 主题的 inputDecorationTheme 带聚焦描边，只写 border 不够：
                // enabled/focused/disabled 各状态都要显式置空，否则选中时会出现外框线。
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                disabledBorder: InputBorder.none,
                errorBorder: InputBorder.none,
                focusedErrorBorder: InputBorder.none,
                hintStyle: context.tsBody.copyWith(
                  color: context.ink.secondaryLabel.withValues(alpha: 0.7),
                ),
                contentPadding: const EdgeInsets.symmetric(
                  vertical: InkSpacing.m + 2,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _weekPresets(BuildContext context) {
    final oddSet = {for (var w = 1; w <= widget.weekCount; w += 2) w};
    final evenSet = {for (var w = 2; w <= widget.weekCount; w += 2) w};
    final allSet = {for (var w = 1; w <= widget.weekCount; w++) w};
    bool same(Set<int> t) =>
        _weeks.length == t.length && _weeks.containsAll(t);
    Widget preset(String label, Set<int> target) {
      final selected = same(target);
      return InkWell(
        borderRadius: BorderRadius.circular(999),
        // 再点一次已选中的预设就取消，支持「全选 → 单周 → 取消」来回切
        onTap: () => setState(() => _weeks = selected ? <int>{} : {...target}),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                selected
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_unchecked_rounded,
                size: 16,
                color: selected
                    ? context.scheme.primary
                    : context.ink.secondaryLabel,
              ),
              const SizedBox(width: 4),
              Text(
                label,
                style: context.tsCaption.copyWith(
                  color: selected
                      ? context.scheme.primary
                      : context.ink.secondaryLabel,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return [
      preset('单周', oddSet),
      preset('双周', evenSet),
      preset('全选', allSet),
    ];
  }

  Widget _weekChips(BuildContext context) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (var w = 1; w <= widget.weekCount; w++)
          _weekChip(context, w),
      ],
    );
  }

  Widget _weekChip(BuildContext context, int w) {
    final on = _weeks.contains(w);
    return Semantics(
      button: true,
      selected: on,
      label: '第 $w 周',
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        // 点一次选中，再点一次取消
        onTap: () => setState(() {
          if (!_weeks.remove(w)) _weeks.add(w);
        }),
        child: AnimatedContainer(
          duration: InkMotion.fast,
          width: 44,
          height: 36,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: on
                ? context.scheme.primary
                : context.scheme.surfaceContainerHighest.withValues(
                    alpha: 0.55,
                  ),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            '$w',
            style: context.tsCaption.copyWith(
              color: on ? context.scheme.onPrimary : context.ink.secondaryLabel,
              fontWeight: on ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ),
      ),
    );
  }

  Widget _colorRow(BuildContext context, List<(Color, Color)> palette) {
    return Wrap(
      spacing: 12,
      runSpacing: 12,
      children: [
        for (var i = 0; i < palette.length; i++)
          GestureDetector(
            onTap: () => setState(() => _color = i),
            child: Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: palette[i].$1,
                shape: BoxShape.circle,
                border: Border.all(
                  width: 2.5,
                  color: _color == i
                      ? context.scheme.primary
                      : Colors.transparent,
                ),
              ),
              child: _color == i
                  ? Icon(AppIcons.check, size: 18, color: palette[i].$2)
                  : null,
            ),
          ),
      ],
    );
  }

  Future<void> _confirmDelete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除课程'),
        content: Text('确定删除「${widget.initial?.kcmc ?? ''}」吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    Navigator.pop(context, const CustomCourseResult.delete());
  }

  void _save() {
    final entry = CourseEntry(
      kcmc: _name.text.trim(),
      room: _room.text.trim(),
      teacher: _teacher.text.trim(),
      weekday: _weekday,
      startSection: _start.toInt(),
      endSection: _end.toInt(),
      zcd: _weeksText(_weeks),
      weeks: {..._weeks},
      colorIndex: _color,
    );
    Navigator.pop(context, CustomCourseResult.save(entry));
  }
}

/// 周次集合转成教务风格文本：连续段合并，如 {1..16} → "1-16周"
String _weeksText(Set<int> weeks) {
  if (weeks.isEmpty) return '';
  final sorted = weeks.toList()..sort();
  final parts = <String>[];
  var start = sorted.first;
  var prev = start;
  for (var i = 1; i < sorted.length; i++) {
    final w = sorted[i];
    if (w == prev + 1) {
      prev = w;
      continue;
    }
    parts.add(start == prev ? '$start' : '$start-$prev');
    start = w;
    prev = w;
  }
  parts.add(start == prev ? '$start' : '$start-$prev');
  return '${parts.join(',')}周';
}
