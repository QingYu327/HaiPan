import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design_system/components/app_card.dart';
import '../../providers/theme_color_provider.dart';
import '../../theme/ink_tokens.dart';
import 'app_icons.dart';
import 'ink_panel.dart';
import 'ink_stagger.dart';

/// 标准页面骨架：透明底（由 InkBackground 画），大标题 + 可选副标题，
/// 内容滚动、底部自动避让悬浮胶囊导航。
class InkPageScaffold extends ConsumerWidget {
  const InkPageScaffold({
    super.key,
    required this.title,
    this.subtitle,
    this.showTitle = true,
    this.actions = const [],
    this.children = const [],
    this.body,
    this.fab,
    this.fabLocation = FloatingActionButtonLocation.endFloat,
    this.showBack = false,
    this.scrollable = true,
    this.padding,
    this.bottom,
    this.headerLeading,
    this.bodyUnderStatus = false,
    this.onRefresh,
    this.onHorizontalDragEnd,
    bool? avoidKeyboard,
  }) : avoidKeyboard = avoidKeyboard ?? showBack;

  final String title;

  /// 主 tab 已用底部导航标名，不再重复左上角大标题。
  final bool showTitle;
  final String? subtitle;
  final List<Widget> actions;
  final List<Widget> children;

  /// 填充标题下方剩余高度的主体（与 [children] 二选一，异步页面用）。
  final Widget? body;
  final Widget? fab;

  /// 悬浮按钮停靠位置（默认右下；日志等需要「回顶」的页面放左下角）。
  final FloatingActionButtonLocation fabLocation;

  /// 二级页标记：显示返回按钮（左缘手势返回仍保留）。
  final bool showBack;
  final bool scrollable;
  final EdgeInsetsGeometry? padding;

  /// 固定在底部的操作条（会叠在导航之上）。
  final Widget? bottom;

  /// 与大标题同一行、靠左的控件（如学业分段器），右侧仍放 [actions]。
  final Widget? headerLeading;

  /// 内容自绘顶部安全区：不渲染标题行，也不给状态栏留白，
  /// 让列表可以滚到状态栏下方（修读等纯内容页用）。
  final bool bodyUnderStatus;

  /// 下拉刷新回调（仅 children 滚动模式生效），传 null 不启用。
  final Future<void> Function()? onRefresh;

  /// 整页水平滑动回调：用于左右滑动切换分栏，不传则不拦截。
  final GestureDragEndCallback? onHorizontalDragEnd;

  /// 是否让页面随键盘上移（Scaffold 的 resizeToAvoidBottomInset）。
  ///
  /// 底部 tab 页默认不跟随：外壳的 Scaffold 已经 `resizeToAvoidBottomInset: false`，
  /// 页面自己再收缩会只让内容区变矮、导航条不动，键盘收起后一旦外界的
  /// viewInsets 没及时归零，页面下半截就整块留白，看起来像被灰色挡住。
  /// 页面内有输入框的 tab（生活页）显式传 true 保持原有避让。
  final bool avoidKeyboard;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // 浅色模式 + 深色自定义壁纸：背景已按暗色压暗，压图文字同步转浅。
    final overDark =
        Theme.of(context).brightness == Brightness.light &&
        ref.watch(backgroundIsDarkProvider);
    // 二级页统一用左上角大标题，操作按钮与标题同一行右侧，
    // 不再额外保留一条只有按钮的空 AppBar。
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!bodyUnderStatus)
          _Header(
            title: title,
            showTitle: showTitle,
            subtitle: subtitle,
            actions: actions,
            overDark: overDark,
            // 小窗/分屏/自由窗口下系统返回手势可能被窗口管理器占用，
            // 始终给二级页一个可见的返回按钮兜底。
            leading: showBack
                ? IconButton(
                    tooltip: '返回',
                    icon: const Icon(AppIcons.back, size: 22),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => Navigator.of(context).maybePop(),
                  )
                : null,
            headerLeading: headerLeading,
          ),
        if (body != null) Expanded(child: body!) else ..._staggered(children),
      ],
    );
    final fixed = body != null || !scrollable;

    // 透字：内容区延伸到状态栏下方，滚动时可以从显示边缘消失。
    // 初始位置仍避开状态栏，由内边距把内容压回可读区域。
    final statusTop = MediaQuery.paddingOf(context).top;
    EdgeInsets resolvedPadding() {
      final base = (padding ?? inkPagePadding(context)).resolve(
        Directionality.of(context),
      );
      return base.copyWith(
        top: bodyUnderStatus ? base.top : base.top + statusTop,
      );
    }

    Widget scrollBody = SingleChildScrollView(
      primary: false,
      physics: onRefresh == null ? null : const AlwaysScrollableScrollPhysics(),
      padding: resolvedPadding(),
      child: content,
    );
    if (onRefresh != null) {
      scrollBody = RefreshIndicator(onRefresh: onRefresh!, child: scrollBody);
    }

    final bodyChild = fixed
        ? Padding(
            padding: resolvedPadding().copyWith(bottom: 0),
            child: content,
          )
        : scrollBody;

    final scaffold = Scaffold(
      backgroundColor: Colors.transparent,
      resizeToAvoidBottomInset: avoidKeyboard,
      // 有底部操作条时不延伸 body，避免列表最后一项被按钮压住；
      // 无底部条时铺到底，让内容从悬浮胶囊底下穿过。
      extendBody: bottom == null,
      body: SafeArea(
        top: false,
        bottom: false,
        child: onHorizontalDragEnd == null
            ? bodyChild
            : GestureDetector(
                behavior: HitTestBehavior.translucent,
                onHorizontalDragEnd: onHorizontalDragEnd,
                child: bodyChild,
              ),
      ),
      floatingActionButton: fab == null
          ? null
          : Padding(
              padding: EdgeInsets.only(bottom: _navSpace(context)),
              child: fab,
            ),
      floatingActionButtonLocation: fabLocation,
      bottomNavigationBar: bottom == null
          ? null
          : DecoratedBox(
              // 底部操作条铺满屏宽并压到手势条，避免透出背景纹理显得零碎
              decoration: BoxDecoration(
                color: Color.alphaBlend(
                  context.ink.cardFill,
                  context.scheme.surface,
                ),
                border: Border(
                  top: BorderSide(
                    color: context.ink.hairline,
                    width: InkStroke.hairline,
                  ),
                ),
              ),
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(
                    InkSpacing.l,
                    InkSpacing.s,
                    InkSpacing.l,
                    InkSpacing.l,
                  ),
                  child: bottom,
                ),
              ),
            ),
    );

    return showBack ? _EdgeBackSwipe(child: scaffold) : scaffold;
  }

  /// 二级页内容逐行错峰入场，避免整页所有卡片同一帧一起出现。
  ///
  /// 纯占位 / 依赖 Flex 父级的组件和已自带错峰的组件不重复包裹；
  /// 标题行保持即时呈现。
  List<Widget> _staggered(List<Widget> items) {
    if (!showBack) return items;
    var index = 0;
    return [
      for (final item in items)
        if (item is SizedBox ||
            item is Spacer ||
            item is Expanded ||
            item is Flexible ||
            item is InkStaggerIn)
          item
        else
          InkStaggerIn(index: index++, child: item),
    ];
  }

  static double _navSpace(BuildContext context) {
    final metrics = InkNavMetrics.maybeOf(context);
    if (metrics != null && metrics.visible) return metrics.bottomInset;
    return MediaQuery.paddingOf(context).bottom + InkSpacing.l;
  }
}

/// 左缘横滑返回：从屏幕左侧 32dp 内起手，右滑超过屏宽 22%
/// 或快速甩动即返回，拖拽时页面跟手轻微位移。
class _EdgeBackSwipe extends StatefulWidget {
  const _EdgeBackSwipe({required this.child});

  final Widget child;

  @override
  State<_EdgeBackSwipe> createState() => _EdgeBackSwipeState();
}

class _EdgeBackSwipeState extends State<_EdgeBackSwipe> {
  static const double _edgeWidth = 32;
  bool _fromEdge = false;
  double _dx = 0;

  void _reset() {
    if (_dx == 0 && !_fromEdge) return;
    setState(() {
      _fromEdge = false;
      _dx = 0;
    });
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragStart: (details) {
        _fromEdge = details.globalPosition.dx <= _edgeWidth;
        if (_fromEdge) setState(() => _dx = 0);
      },
      onHorizontalDragUpdate: (details) {
        if (!_fromEdge) return;
        setState(() => _dx = (_dx + details.delta.dx).clamp(0.0, width));
      },
      onHorizontalDragEnd: (details) {
        if (!_fromEdge) return;
        final velocity = details.primaryVelocity ?? 0;
        final shouldPop = _dx > width * 0.22 || (velocity > 700 && _dx > 24);
        _reset();
        if (shouldPop) Navigator.of(context).maybePop();
      },
      onHorizontalDragCancel: _reset,
      child: Transform.translate(
        offset: Offset(_dx * 0.3, 0),
        child: widget.child,
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.title,
    this.showTitle = true,
    this.subtitle,
    this.actions = const [],
    this.leading,
    this.headerLeading,
    this.overDark = false,
  });

  final String title;
  final bool showTitle;
  final String? subtitle;
  final List<Widget> actions;
  final Widget? leading;
  final Widget? headerLeading;
  final bool overDark;

  @override
  Widget build(BuildContext context) {
    final fg = overDark ? Colors.white : context.scheme.onSurface;
    final subFg = overDark ? Colors.white.withValues(alpha: 0.85) : null;
    return Padding(
      padding: const EdgeInsets.only(top: InkSpacing.m, bottom: InkSpacing.l),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              if (leading != null) ...[
                IconTheme(
                  data: IconThemeData(color: fg),
                  child: leading!,
                ),
                const SizedBox(width: InkSpacing.xs),
              ],
              ?headerLeading,
              Expanded(
                child: showTitle
                    ? Text(
                        title,
                        style: InkTextStyles.display.copyWith(color: fg),
                      )
                    : const SizedBox.shrink(),
              ),
              if (actions.isNotEmpty)
                IconTheme(
                  data: IconThemeData(color: fg),
                  child: Row(mainAxisSize: MainAxisSize.min, children: actions),
                ),
            ],
          ),
          if (subtitle != null) ...[
            const SizedBox(height: InkSpacing.s),
            Text(
              subtitle!,
              style: subFg == null
                  ? context.tsCaption
                  : context.tsCaption.copyWith(color: subFg),
            ),
          ],
        ],
      ),
    );
  }
}

/// 区块标题：小号标签 + 可选右侧动作。标题在卡片外，卡内不放标题栏。
class InkSectionHeader extends ConsumerWidget {
  const InkSectionHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.trailing,
    this.padding = const EdgeInsets.fromLTRB(
      InkSpacing.xs,
      InkSpacing.xxl,
      InkSpacing.xs,
      InkSpacing.s + 2,
    ),
  });

  final String title;
  final String? subtitle;
  final Widget? trailing;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // 浅色模式压深色壁纸时，分区标题直接落在图上，转浅色才看得清。
    final overDark =
        Theme.of(context).brightness == Brightness.light &&
        ref.watch(backgroundIsDarkProvider);
    return Padding(
      padding: padding,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: overDark
                      ? context.tsSection.copyWith(color: Colors.white)
                      : context.tsSection,
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle!,
                    style: overDark
                        ? context.tsCaption.copyWith(
                            color: Colors.white.withValues(alpha: 0.85),
                          )
                        : context.tsCaption,
                  ),
                ],
              ],
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// 内容卡片：实底纸面 + 轻微收边 + 柔影，圆角 16（统一到 v3 卡片外观）。
class InkCard extends StatelessWidget {
  const InkCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(InkSpacing.l),
    this.onTap,
    this.tone,
    this.margin = EdgeInsets.zero,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;

  /// 仅用于「提示卡」着色，普通内容卡留 null。
  final InkTone? tone;
  final EdgeInsetsGeometry margin;

  @override
  Widget build(BuildContext context) {
    final tint = tone == null ? null : inkToneColor(context, tone!);
    final base = appCardFill(context);

    return Padding(
      padding: margin,
      child: AppCard(
        color: tint == null
            ? base
            : Color.alphaBlend(tint.withValues(alpha: 0.08), base),
        padding: padding,
        onTap: onTap,
        borderRadius: BorderRadius.circular(InkRadius.card),
        child: child,
      ),
    );
  }
}

/// 统一的图标徽标：36 圆角方块 + 10% 色调底 + 20 图标。
/// 信息卡、入口行、状态卡都用它，避免各处图标大小/底色不一致。
class InkIconBadge extends StatelessWidget {
  const InkIconBadge({
    super.key,
    required this.icon,
    this.tone,
    this.size = 36,
  });

  final IconData icon;
  final InkTone? tone;
  final double size;

  @override
  Widget build(BuildContext context) {
    final tint = tone == null
        ? context.scheme.onSurfaceVariant
        : inkToneColor(context, tone!);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: tint.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Icon(icon, size: size * 0.56, color: tint),
    );
  }
}

/// 设置项：图标 + 标题 + 可选副标题 + 右侧控件；组内自动画分隔线。
class InkSettingTile extends StatelessWidget {
  const InkSettingTile({
    super.key,
    required this.title,
    this.subtitle,
    this.icon,
    this.iconTone,
    this.titleTone,
    this.trailing,
    this.onTap,
    this.showDivider = true,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;
  final InkTone? iconTone;

  /// 仅用于危险项（退出登录等）的标题着色。
  final InkTone? titleTone;
  final Widget? trailing;
  final VoidCallback? onTap;

  /// 组内最后一项传 false。
  final bool showDivider;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: InkSpacing.l,
                vertical: InkSpacing.m,
              ),
              child: Row(
                children: [
                  if (icon != null) ...[
                    InkIconBadge(icon: icon!, tone: iconTone),
                    const SizedBox(width: InkSpacing.m),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: titleTone == null
                              ? context.tsBody
                              : context.tsBody.copyWith(
                                  color: inkToneColor(context, titleTone!),
                                ),
                        ),
                        if (subtitle != null) ...[
                          const SizedBox(height: 2),
                          Text(subtitle!, style: context.tsCaption),
                        ],
                      ],
                    ),
                  ),
                  if (trailing != null) ...[
                    const SizedBox(width: InkSpacing.m),
                    trailing!,
                  ] else if (onTap != null)
                    Icon(
                      AppIcons.chevronRight,
                      size: 20,
                      color: context.ink.secondaryLabel,
                    ),
                ],
              ),
            ),
          ),
        ),
        if (showDivider)
          Padding(
            padding: EdgeInsets.only(
              left: icon == null ? InkSpacing.l : InkSpacing.l + 48,
              right: InkSpacing.l,
            ),
            child: Divider(height: 1, thickness: InkStroke.hairline),
          ),
      ],
    );
  }
}

/// 行内提示条：说明 / 风险 / 成功反馈。
class InkBanner extends StatelessWidget {
  const InkBanner({
    super.key,
    required this.message,
    this.tone = InkTone.info,
    this.icon,
    this.action,
  });

  final String message;
  final InkTone tone;
  final IconData? icon;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final color = inkToneColor(context, tone);
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: InkSpacing.m,
        vertical: InkSpacing.s + 2,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(InkRadius.control),
        border: Border.all(
          color: color.withValues(alpha: 0.22),
          width: InkStroke.hairline,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon ?? AppIcons.info, size: 18, color: color),
          const SizedBox(width: InkSpacing.s),
          Expanded(
            child: Text(
              message,
              style: context.tsCaption.copyWith(color: color),
            ),
          ),
          if (action != null) ...[const SizedBox(width: InkSpacing.s), action!],
        ],
      ),
    );
  }
}

/// 单个统计值：数值 + 说明。
class InkStat {
  const InkStat(this.value, this.label, {this.tone});

  final String value;
  final String label;
  final InkTone? tone;
}

/// 一行统计卡：所有格子等高（IntrinsicHeight + stretch），禁止一高一矮。
class InkStatsRow extends StatelessWidget {
  const InkStatsRow({
    super.key,
    required this.stats,
    this.showDividers = true,
    this.valueSize = 20,
  });

  final List<InkStat> stats;
  final bool showDividers;
  final double valueSize;

  @override
  Widget build(BuildContext context) {
    final ink = context.ink;
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < stats.length; i++) ...[
            if (i > 0 && showDividers)
              VerticalDivider(
                width: 1,
                thickness: InkStroke.hairline,
                color: ink.hairline,
              ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: InkSpacing.xs,
                  vertical: InkSpacing.xs,
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      stats[i].value,
                      maxLines: 1,
                      style: context.tabular.copyWith(
                        fontSize: valueSize,
                        height: 1.1,
                        fontWeight: FontWeight.w700,
                        color: stats[i].tone == null
                            ? context.scheme.onSurface
                            : inkToneColor(context, stats[i].tone!),
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      stats[i].label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: InkTextStyles.label.copyWith(
                        color: ink.secondaryLabel,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 小标签：低饱和底 + 语义色字，圆角胶囊。入口行、状态、倒计时统一用它。
class InkTag extends StatelessWidget {
  const InkTag({super.key, required this.text, this.tone = InkTone.neutral});

  final String text;
  final InkTone tone;

  @override
  Widget build(BuildContext context) {
    final color = inkToneColor(context, tone);
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: InkSpacing.s,
        vertical: 3,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(InkRadius.pill),
      ),
      child: Text(
        text,
        maxLines: 1,
        style: InkTextStyles.label.copyWith(
          color: color,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// 底部弹层（圆角 20 + 顶部拖把手）。
Future<void> showInkSheet(
  BuildContext context, {
  required String title,
  required Widget child,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    // 弹层进出：安卓 17 式长尾减速，收起时更快，避免拖沓。
    sheetAnimationStyle: const AnimationStyle(
      duration: InkMotion.sheet,
      reverseDuration: InkMotion.fast,
      curve: InkMotion.decelerate,
      reverseCurve: Curves.easeInCubic,
    ),
    builder: (context) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: InkGlassPanel(
        fill: context.ink.cardFill,
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(InkRadius.sheet + 4),
        ),
        padding: const EdgeInsets.fromLTRB(
          InkSpacing.l,
          InkSpacing.s,
          InkSpacing.l,
          InkSpacing.xxl,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: context.tsSection),
            const SizedBox(height: InkSpacing.l),
            child,
          ],
        ),
      ),
    ),
  );
}
