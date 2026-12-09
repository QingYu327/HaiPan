import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../theme/ink_tokens.dart';
import '../../util/notify_target.dart';
import '../exam/exam_page.dart';
import '../grade/grade_page.dart';
import '../widgets/common.dart';
import '../widgets/ink_page.dart';

/// 学业分段：0 成绩、1 考试。考试提醒点进来时自动落到考试段。
final studyTabProvider = StateProvider<int>((ref) => 0);

/// 学业：成绩与考试共用学期，用左上角紧凑切换器或左右滑动切换。
class StudyPage extends ConsumerStatefulWidget {
  const StudyPage({super.key});

  @override
  ConsumerState<StudyPage> createState() => _StudyPageState();
}

class _StudyPageState extends ConsumerState<StudyPage> {
  late final PageController _pageCtrl;
  late int _tab;

  // 手动驱动分页：只认「横向位移明显大于纵向」的手势
  double _dragFromOffset = 0;
  int _dragFromPage = 0;
  double _dragDx = 0;

  @override
  void initState() {
    super.initState();
    _tab = ref.read(studyTabProvider).clamp(0, 1);
    _pageCtrl = PageController(initialPage: _tab);
  }

  @override
  void dispose() {
    _pageCtrl.dispose();
    super.dispose();
  }

  void _onDragStart(DragStartDetails d) {
    _dragFromPage = _tab;
    _dragDx = 0;
    if (_pageCtrl.hasClients) _dragFromOffset = _pageCtrl.offset;
  }

  void _onDragUpdate(DragUpdateDetails d) {
    if (!_pageCtrl.hasClients) return;
    _dragDx += d.delta.dx;
    final pos = _pageCtrl.position;
    _pageCtrl.jumpTo(
      (_dragFromOffset - _dragDx).clamp(
        pos.minScrollExtent,
        pos.maxScrollExtent,
      ),
    );
  }

  void _onDragEnd(DragEndDetails d) {
    if (!_pageCtrl.hasClients) return;
    final vx = d.velocity.pixelsPerSecond.dx;
    final vw = _pageCtrl.position.viewportDimension;
    var target = _dragFromPage;
    if (vx < -220 || (vx < 220 && _dragDx < -vw * 0.24)) {
      target += 1;
    } else if (vx > 220 || (vx > -220 && _dragDx > vw * 0.24)) {
      target -= 1;
    }
    _pageCtrl.animateToPage(
      target.clamp(0, 1),
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
  }

  /// 分段器 / 通知跳转：同步分页位置并吸附到目标页
  void _select(int value) {
    final v = value.clamp(0, 1);
    if (v == _tab) return;
    ref.read(studyTabProvider.notifier).state = v;
    if (!_pageCtrl.hasClients) return;
    _pageCtrl.animateToPage(
      v,
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<int>(studyTabProvider, (prev, next) {
      final v = next.clamp(0, 1);
      if (v == _tab) return;
      _tab = v;
      if (_pageCtrl.hasClients) {
        _pageCtrl.animateToPage(
          v,
          duration: const Duration(milliseconds: 320),
          curve: Curves.easeOutCubic,
        );
      }
    });
    final notify = ref.watch(notifyTargetProvider);
    final tab = ref.watch(studyTabProvider).clamp(0, 1);
    if (notify != null && notify.isExam && tab != 1) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && ref.read(studyTabProvider) != 1) _select(1);
      });
    }
    return InkPageScaffold(
      title: '学业',
      showTitle: false,
      // 外层左右收到 8，页面内再留 8：静止时与其它 tab 一样是 16，
      // 滑动时两页之间有 16 的缝，卡片不再贴在一起。
      padding: inkPagePadding(context)
          .copyWith(left: InkSpacing.s, right: InkSpacing.s),
      headerLeading: Padding(
        padding: const EdgeInsets.only(left: InkSpacing.s),
        child: _SegmentToggle(value: tab, onChanged: _select),
      ),
      actions: [
        const TermPickerButton(scope: 'study'),
        const SizedBox(width: InkSpacing.xs),
        const SizedBox(width: InkSpacing.s),
      ],
      body: RawGestureDetector(
        behavior: HitTestBehavior.translucent,
        gestures: {
          _DominantHorizontalDrag:
              GestureRecognizerFactoryWithHandlers<_DominantHorizontalDrag>(
                () => _DominantHorizontalDrag(debugOwner: this),
                (r) => r
                  ..onStart = _onDragStart
                  ..onUpdate = _onDragUpdate
                  ..onEnd = _onDragEnd,
              ),
        },
        child: PageView(
          controller: _pageCtrl,
          // 分页完全由上面的手势识别器驱动；默认 Scrollable 只要横向
          // 超过 18 就开始抢手势，上滑时轻微斜移就会被判成左右滑。
          physics: const NeverScrollableScrollPhysics(),
          onPageChanged: (v) {
            _tab = v;
            if (ref.read(studyTabProvider) != v) {
              ref.read(studyTabProvider.notifier).state = v;
            }
          },
          children: [
            TickerMode(
              enabled: tab == 0,
              child: const _KeepAlivePage(
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: InkSpacing.s),
                  child: GradePage(
                    key: ValueKey('study-grade'),
                    embedded: true,
                  ),
                ),
              ),
            ),
            TickerMode(
              enabled: tab == 1,
              child: const _KeepAlivePage(
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: InkSpacing.s),
                  child: ExamPage(key: ValueKey('study-exam'), embedded: true),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 横向拖动只有在「横移明显压过竖移」时才接收，把斜向上的上滑手势
/// 留给内部的成绩/考试列表，避免翻页与滚动抢手势。
class _DominantHorizontalDrag extends HorizontalDragGestureRecognizer {
  _DominantHorizontalDrag({super.debugOwner});

  Offset _down = Offset.zero;
  double _maxDy = 0;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _down = event.position;
    _maxDy = 0;
    super.addAllowedPointer(event);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerMoveEvent) {
      final dy = (event.position.dy - _down.dy).abs();
      if (dy > _maxDy) _maxDy = dy;
    }
    super.handleEvent(event);
  }

  @override
  bool hasSufficientGlobalDistanceToAccept(
    PointerDeviceKind kind,
    double? deviceTouchSlop,
  ) {
    final dx = globalDistanceMoved.abs();
    final slop = deviceTouchSlop ?? computeHitSlop(kind, gestureSettings);
    return dx > slop && dx > _maxDy * 1.35;
  }
}

/// 分页切走后保留子页状态（滚动位置、展开项），来回滑动不重置。
class _KeepAlivePage extends StatefulWidget {
  const _KeepAlivePage({required this.child});

  final Widget child;

  @override
  State<_KeepAlivePage> createState() => _KeepAlivePageState();
}

class _KeepAlivePageState extends State<_KeepAlivePage>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

/// 左上角紧凑分段器：宽度只贴合文字，选中胶囊滑动切换。
class _SegmentToggle extends StatelessWidget {
  const _SegmentToggle({required this.value, required this.onChanged});

  final int value;
  final ValueChanged<int> onChanged;

  static const double _itemW = 66;
  static const double _height = 34;
  static const double _pad = 3;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final ink = context.ink;
    return Container(
      // 外层描边会挤压子级可用宽度，宽度需把 0.6×2 的边框算进来，
      // 否则两枚 66 宽的段会溢出约 1.2 物理像素。
      width: _itemW * 2 + _pad * 2 + InkStroke.hairline * 2,
      height: _height,
      padding: const EdgeInsets.all(_pad),
      decoration: BoxDecoration(
        color: ink.cardFill,
        borderRadius: BorderRadius.circular(_height / 2),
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
      child: Stack(
        children: [
          AnimatedAlign(
            duration: const Duration(milliseconds: 360),
            curve: InkMotion.floatSpring,
            alignment: value == 0
                ? Alignment.centerLeft
                : Alignment.centerRight,
            child: Container(
              width: _itemW,
              height: _height - _pad * 2,
              decoration: BoxDecoration(
                color: scheme.primary,
                borderRadius: BorderRadius.circular((_height - _pad * 2) / 2),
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
              for (final (i, label) in const [(0, '成绩'), (1, '考试')])
                _SegmentItem(
                  label: label,
                  selected: value == i,
                  onTap: () => onChanged(i),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SegmentItem extends StatelessWidget {
  const _SegmentItem({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: SizedBox(
        width: _SegmentToggle._itemW,
        child: Center(
          child: AnimatedDefaultTextStyle(
            duration: const Duration(milliseconds: 220),
            curve: InkMotion.standard,
            style: context.tsCaption.copyWith(
              color: selected ? scheme.onPrimary : scheme.onSurfaceVariant,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            ),
            child: Text(label),
          ),
        ),
      ),
    );
  }
}
