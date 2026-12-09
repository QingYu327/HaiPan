import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../theme/ink_nav_visibility.dart';
import '../../theme/ink_tokens.dart';
import 'ink_entrance.dart';

/// 主壳当前选中的页签（0 课表、1 学业、2 修读、3 生活、4 我的）。
/// 页面据此感知「被切回来」，按需做一次带防抖的刷新。
final shellTabProvider = StateProvider<int>((ref) => 0);

/// 一个底部导航项。
class InkNavItem {
  const InkNavItem({
    required this.label,
    required this.icon,
    required this.selectedIcon,
  });

  final String label;
  final IconData icon;
  final IconData selectedIcon;
}

/// 悬浮胶囊导航外壳。
///
/// - `extendBody`：内容铺到底边，胶囊浮在上面；
/// - 胶囊放在 `bottomNavigationBar` 槽位（不是 Stack 浮层），避免键盘/系统栏变化留残影；
/// - 高模糊毛玻璃条 + 上方轻投影，内容卡片从条下透出柔和色块；
/// - 选中项是一块磨砂灰半透明「玻璃胶囊」，图标与标签始终保持墨色实体，
///   不靠主色填充区分，贴近澎湃 OS 式导航的克制观感；
/// - 切 tab：分段 fade-through——旧页先淡出到纸面，新页再淡入，
///   两页永不同时可见，避免复杂页面叠在一起出现残影。
class InkAppShell extends StatefulWidget {
  const InkAppShell({
    super.key,
    required this.items,
    required this.pages,
    this.initialIndex = 0,
    this.onChanged,
    this.secondaryPage,
    this.background,
  }) : assert(items.length == pages.length, '导航项与页面数量必须一致');

  final List<InkNavItem> items;
  final List<Widget> pages;
  final int initialIndex;
  final ValueChanged<int>? onChanged;

  /// 二级页覆盖层（例如详情页）。非空时导航收起。
  final Widget? secondaryPage;

  /// 自定义背景（默认由全局外壳提供，一般不用传）。
  final Widget? background;

  @override
  State<InkAppShell> createState() => InkAppShellState();
}

class InkAppShellState extends State<InkAppShell>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  /// 当前挂载的壳实例，供调试桥等无 context 的入口切页。
  static InkAppShellState? current;

  late int _index = widget.initialIndex;

  /// 正在淡出的上一页：动画结束前保持可见，避免切页瞬间露背景闪一下。
  int? _prevIndex;

  /// 淡出段结束时新页才开始进场：0~0.36 旧页 1→0，0.36~1 新页 0→1。
  static const double _outEnd = 0.36;

  late final AnimationController _tabAnim = AnimationController(
    vsync: this,
    duration: InkMotion.tabSwitch,
    value: 1,
  )..addStatusListener(_onTabAnimStatus);
  late final CurvedAnimation _outCurve = CurvedAnimation(
    parent: _tabAnim,
    // 淡出走加速，迅速让位给新页
    curve: const Interval(0, _outEnd, curve: Curves.easeInCubic),
  );
  late final CurvedAnimation _inCurve = CurvedAnimation(
    parent: _tabAnim,
    curve: const Interval(_outEnd, 1, curve: InkMotion.standard),
  );

  /// 旧页 1→0（仅淡出段有效，之后恒为 0）。
  late final Animation<double> _outFade = Tween<double>(
    begin: 1,
    end: 0,
  ).animate(_outCurve);

  /// 新页 0→1（淡出段内恒为 0，保证两页不重叠）。
  late final Animation<double> _inFade = Tween<double>(
    begin: 0,
    end: 1,
  ).animate(_inCurve);

  /// 新页同时轻轻上浮 + 微缩放，避免整页内容一瞬间「硬闪」出来。
  /// 只做变换不触发布局，局部 RepaintBoundary 负责隔离重绘。
  late final Animation<Offset> _inSlide = Tween<Offset>(
    begin: const Offset(0, 0.016),
    end: Offset.zero,
  ).animate(_inCurve);
  late final Animation<double> _inScale = Tween<double>(
    begin: 0.994,
    end: 1,
  ).animate(_inCurve);

  /// 已挂载过的页面。首次进入才构建，避免冷启动时 5 个页面同时拉数据。
  final Set<int> _visited = {};

  /// 每个 tab 的「切到前台」次数，供卡片错峰入场重播。
  final Map<int, int> _entranceEpoch = {};

  int get index => _index;

  /// 供页面调用，例如「去设置」：`InkAppShell.of(context).goTo(2)`。
  static InkAppShellState of(BuildContext context) {
    final state = context.findAncestorStateOfType<InkAppShellState>();
    assert(state != null, '未找到 InkAppShell，请确认页面在 shell 内');
    return state!;
  }

  @override
  void initState() {
    super.initState();
    _visited.add(_index);
    current = this;
    WidgetsBinding.instance.addObserver(this);
  }

  /// 切后台会把转场动画挂在中间帧：回前台直接落定，
  /// 否则旧页会停在半透明状态压在当前页上（看起来像一块灰影）。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    if (_prevIndex != null || !_tabAnim.isCompleted) {
      _tabAnim.value = 1;
    }
  }

  void _onTabAnimStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && _prevIndex != null) {
      setState(() => _prevIndex = null);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (identical(current, this)) current = null;
    _outCurve.dispose();
    _inCurve.dispose();
    _tabAnim.dispose();
    super.dispose();
  }

  void goTo(int index) {
    if (index == _index || index < 0 || index >= widget.pages.length) {
      return;
    }
    // 切页先收键盘：页面是按键盘高度收缩布局的，切换后键盘再收起，
    // 偶尔会留下一条没重排的空白区（表现为底部被灰色挡住）。
    FocusManager.instance.primaryFocus?.unfocus();
    // 上一段切换还没走完就又点了：跳过淡出段直接淡入新页。
    // 否则半透明的旧页会先跳回不透明再淡出，看起来闪一下。
    final from = _tabAnim.isAnimating ? _outEnd : 0.0;
    // 直接切页并让新页进场：导航选中态与内容同步更新。
    setState(() {
      _prevIndex = _index;
      _index = index;
      _visited.add(index);
      _entranceEpoch[index] = (_entranceEpoch[index] ?? 0) + 1;
    });
    widget.onChanged?.call(index);
    _tabAnim.forward(from: from);
  }

  int? _navKey;
  Widget? _navBarCache;

  /// 缓存导航栏子树：相同外观与选中项时复用同一 Widget 实例，
  /// 转场动画期间只移动/淡出缓存层，不触发导航内部重建。
  Widget _navBar(BuildContext context, double navBottom) {
    final key = Object.hash(
      _index,
      context.isDark,
      navBottom,
      context.scheme.primary,
      widget.items.length,
    );
    final cached = _navBarCache;
    if (cached != null && key == _navKey) return cached;
    _navKey = key;
    return _navBarCache = Padding(
      padding: EdgeInsets.fromLTRB(
        InkGlass.navMargin,
        0,
        InkGlass.navMargin,
        navBottom,
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(InkGlass.navRadius),
          // 只留柔和投影，不画描边：白底上任何一圈线都像「绘制痕迹」。
          boxShadow: InkGlass.navShadows(context.isDark),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(InkGlass.navRadius),
          child: BackdropFilter(
            filter: ImageFilter.blur(
              sigmaX: InkGlass.navBlur,
              sigmaY: InkGlass.navBlur,
            ),
            child: ColoredBox(
              color: InkGlass.navGlassFill(context.isDark),
              child: DecoratedBox(
                // 深色页已纯黑，补一圈极淡的白描边，
                // 让胶囊边界像澎湃的悬浮栏一样可辨；浅色仍不画线。
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(InkGlass.navRadius),
                  border: context.isDark
                      ? Border.all(
                          color: Colors.white.withValues(alpha: 0.07),
                          width: InkStroke.hairline,
                        )
                      : null,
                ),
                child: SizedBox(
                  height: InkGlass.navHeight,
                  child: Material(
                    type: MaterialType.transparency,
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final itemW =
                            constraints.maxWidth / widget.items.length;
                        // 选中块是导航条本身的等比缩放：四周只留 3dp，
                        // 比上一版更贴边；圆角按剩余高度同比例缩小。
                        const inset = 3.0;
                        final pillW = itemW - inset * 2;
                        final pillH = InkGlass.navHeight - inset * 2;
                        final pillRadius =
                            InkGlass.navRadius * pillH / InkGlass.navHeight;
                        return Stack(
                          children: [
                            // 选中胶囊在整条导航间滑动，阴影随之移动，
                            // 比逐个 tab 原地淡入更有「一个整体在浮动」的连贯感。
                            AnimatedPositioned(
                              duration: InkMotion.tabSwitch,
                              curve: InkMotion.standard,
                              left: itemW * _index + inset,
                              top: inset,
                              width: pillW,
                              height: pillH,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment.topLeft,
                                    end: Alignment.bottomRight,
                                    colors: InkGlass.navPillGradient(
                                      context.isDark,
                                      context.scheme.primary,
                                    ),
                                  ),
                                  borderRadius: BorderRadius.circular(
                                    pillRadius,
                                  ),
                                  boxShadow: InkGlass.navPillShadows(
                                    context.isDark,
                                  ),
                                ),
                              ),
                            ),
                            Row(
                              children: [
                                for (var i = 0; i < widget.items.length; i++)
                                  _NavItem(
                                    item: widget.items[i],
                                    selected: i == _index,
                                    onTap: () => goTo(i),
                                  ),
                              ],
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final safeBottom = MediaQuery.viewPaddingOf(context).bottom;
    final navBottom = safeBottom > InkGlass.navBottomMargin
        ? safeBottom
        : InkGlass.navBottomMargin;
    final navInset = InkGlass.navHeight + navBottom;

    return ValueListenableBuilder<bool>(
      valueListenable: InkNavVisibility.instance.hidden,
      builder: (context, navHidden, _) {
        final navVisible = widget.secondaryPage == null && !navHidden;
        return InkNavMetrics(
          bottomInset: navInset,
          // 二级路由覆盖时内容页仍保留导航避让，避免返回时底部跳动。
          visible: widget.secondaryPage == null,
          child: Scaffold(
            backgroundColor: Colors.transparent,
            extendBody: true,
            resizeToAvoidBottomInset: false,
            bottomNavigationBar: AnimatedSlide(
              // 收起与二级页淡入同步，恢复时稍慢地浮回；曲线不用回弹，
              // 避免设置等长页面出现弹簧感。时长比页面转场略长，观感更缓。
              duration: navVisible
                  ? const Duration(milliseconds: 380)
                  : const Duration(milliseconds: 320),
              curve: navVisible ? InkMotion.decelerate : Curves.easeInOutCubic,
              offset: navVisible ? Offset.zero : const Offset(0, 1.4),
              child: AnimatedOpacity(
                duration: navVisible
                    ? const Duration(milliseconds: 320)
                    : const Duration(milliseconds: 280),
                opacity: navVisible ? 1 : 0,
                child: IgnorePointer(
                  ignoring: !navVisible,
                  child: RepaintBoundary(
                    // 导航子树只在外观/选中项变化时重建，滑入滑出只做位移，
                    // 避免每次转场都重算 BackdropFilter 与整条导航布局。
                    child: _navBar(context, navBottom),
                  ),
                ),
              ),
            ),
            body: Stack(
              children: [
                if (widget.background != null)
                  Positioned.fill(child: widget.background!),
                Positioned.fill(
                  child: Stack(
                    children: [
                      for (var i = 0; i < widget.pages.length; i++)
                        Positioned.fill(
                          child: Offstage(
                            // 正在淡出的上一页继续显示，避免新旧页之间露一帧背景。
                            offstage: i != _index && i != _prevIndex,
                            child: TickerMode(
                              enabled: i == _index,
                              child: InkEntranceScope(
                                epoch: _entranceEpoch[i] ?? 0,
                                active: i == _index,
                                // 仅当前页挂载进场动画，非当前页按淡出段退场。
                                child: !_visited.contains(i)
                                    // 未访问过的页面先不构建，避免首屏并发拉取全部数据
                                    ? const SizedBox.shrink()
                                    : i == _index
                                    ? FadeTransition(
                                        opacity: _inFade,
                                        child: SlideTransition(
                                          position: _inSlide,
                                          child: ScaleTransition(
                                            scale: _inScale,
                                            child: RepaintBoundary(
                                              child: widget.pages[i],
                                            ),
                                          ),
                                        ),
                                      )
                                    : FadeTransition(
                                        opacity: _outFade,
                                        child: RepaintBoundary(
                                          child: widget.pages[i],
                                        ),
                                      ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                if (widget.secondaryPage != null)
                  Positioned.fill(
                    child: AnimatedSwitcher(
                      duration: InkMotion.normal,
                      switchInCurve: InkMotion.standard,
                      child: widget.secondaryPage,
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.item,
    required this.selected,
    required this.onTap,
  });

  final InkNavItem item;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    // 澎湃式：选中与否都用墨色实体图标/文字，选中靠玻璃胶囊与字重区分。
    final color = selected
        ? scheme.onSurface
        : scheme.onSurface.withValues(alpha: 0.88);
    final iconColor = selected
        ? scheme.onSurface
        : scheme.onSurface.withValues(alpha: 0.80);

    return Expanded(
      child: Semantics(
        button: true,
        selected: selected,
        label: item.label,
        child: InkWell(
          onTap: onTap,
          customBorder: const StadiumBorder(),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  height: 22,
                  child: AnimatedSwitcher(
                    duration: InkMotion.fast,
                    // 快速连点 tab 时只保留当前图标，避免新旧图标叠影
                    layoutBuilder: (current, previous) =>
                        current ?? const SizedBox.shrink(),
                    transitionBuilder: (child, animation) => ScaleTransition(
                      // 只做很轻的收放，带一点点回弹就够，避免图标「弹一下」
                      scale: Tween<double>(begin: 0.88, end: 1).animate(
                        CurvedAnimation(
                          parent: animation,
                          curve: InkMotion.standard,
                        ),
                      ),
                      child: FadeTransition(
                        opacity: CurvedAnimation(
                          parent: animation,
                          curve: InkMotion.standard,
                        ),
                        child: child,
                      ),
                    ),
                    child: Icon(
                      selected ? item.selectedIcon : item.icon,
                      key: ValueKey<bool>(selected),
                      size: 21,
                      color: iconColor,
                    ),
                  ),
                ),
                const SizedBox(height: 3),
                AnimatedDefaultTextStyle(
                  duration: const Duration(milliseconds: 260),
                  curve: InkMotion.standard,
                  style: context.tsLabel.copyWith(
                    color: color,
                    height: 1.15,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  ),
                  child: Text(item.label),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
