import 'package:flutter/material.dart';

import '../../theme/ink_tokens.dart';

/// 桌面宠物形象编号与素材：0 随机 / 1 海鸥 / 2 橘猫 / 3 鲸鱼 / 4 寄居蟹。
///
/// 素材来自同一套像素图，预览时用 [FilterQuality.none] 放大，保持像素颗粒。
const List<String> kPetAssets = [
  '',
  'assets/pets/gull.png',
  'assets/pets/cat.png',
  'assets/pets/whale.png',
  'assets/pets/crab.png',
];

/// 弹窗选择结果：是否显示宠物 + 形象编号。
class PetChoice {
  const PetChoice({required this.enabled, required this.type});

  final bool enabled;
  final int type;
}

String petNameOf(int type) => switch (type) {
      1 => '海鸥「小海」',
      2 => '橘猫「小橘」',
      3 => '鲸鱼「泡泡」',
      4 => '寄居蟹「壳壳」',
      _ => '随机形象',
    };

/// 选择桌面宠物：上方大图预览，下方「关闭 / 随机 / 四只宠物」大图选项。
///
/// 返回选中的开关与形象；用户直接关闭弹窗时返回 null（保持原设置）。
Future<PetChoice?> showPetPickerDialog(
  BuildContext context, {
  required bool enabled,
  required int selected,
}) {
  return showGeneralDialog<PetChoice>(
    context: context,
    barrierDismissible: true,
    barrierLabel: '关闭',
    barrierColor: Colors.black.withValues(alpha: 0.32),
    transitionDuration: InkMotion.normal,
    pageBuilder: (ctx, _, _) =>
        _PetPickerDialog(enabled: enabled, selected: selected),
    transitionBuilder: (ctx, animation, _, child) {
      final fade = CurvedAnimation(
        parent: animation,
        curve: InkMotion.standard,
        reverseCurve: Curves.easeInCubic,
      );
      final spring = CurvedAnimation(
        parent: animation,
        curve: InkMotion.spring,
        reverseCurve: Curves.easeInCubic,
      );
      return FadeTransition(
        opacity: fade,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.92, end: 1).animate(spring),
          child: child,
        ),
      );
    },
  );
}

class _PetPickerDialog extends StatefulWidget {
  const _PetPickerDialog({required this.enabled, required this.selected});

  final bool enabled;
  final int selected;

  @override
  State<_PetPickerDialog> createState() => _PetPickerDialogState();
}

class _PetPickerDialogState extends State<_PetPickerDialog> {
  /// null 表示关闭；0 表示随机；1~4 为具体形象
  late int? _selected = widget.enabled ? widget.selected.clamp(0, 4) : null;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final ink = context.ink;

    return Center(
      child: Dialog(
        backgroundColor: scheme.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        insetPadding: const EdgeInsets.symmetric(horizontal: 24),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        child: Container(
          width: 326,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: ink.hairline, width: InkStroke.hairline),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 10),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '选择桌面宠物',
                      style: InkTextStyles.section.copyWith(
                        color: scheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '宠物会在小组件里走动、跳跃和打盹',
                      style: InkTextStyles.caption.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                height: 140,
                margin: const EdgeInsets.symmetric(horizontal: 20),
                decoration: BoxDecoration(
                  color: ink.groupedBackground,
                  borderRadius: BorderRadius.circular(14),
                ),
                alignment: Alignment.center,
                child: _preview(),
              ),
              const SizedBox(height: InkSpacing.m),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Column(
                  children: [
                    Row(
                      children: [
                        _option(null, '关闭', Icons.power_settings_new_rounded),
                        const SizedBox(width: InkSpacing.s),
                        _option(0, '随机', null),
                        const SizedBox(width: InkSpacing.s),
                        _option(1, '小海', null),
                      ],
                    ),
                    const SizedBox(height: InkSpacing.s),
                    Row(
                      children: [
                        _option(2, '小橘', null),
                        const SizedBox(width: InkSpacing.s),
                        _option(3, '泡泡', null),
                        const SizedBox(width: InkSpacing.s),
                        _option(4, '壳壳', null),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: InkSpacing.m),
              Text(
                _caption(),
                style: InkTextStyles.label.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: InkSpacing.m),
              Divider(
                height: InkStroke.hairline,
                thickness: InkStroke.hairline,
              ),
              SizedBox(
                height: 46,
                child: Row(
                  children: [
                    Expanded(
                      child: _action(
                        '取消',
                        scheme.onSurfaceVariant,
                        () => Navigator.pop(context),
                      ),
                    ),
                    SizedBox(
                      height: 24,
                      child: VerticalDivider(
                        width: InkStroke.hairline,
                        thickness: InkStroke.hairline,
                      ),
                    ),
                    Expanded(
                      child: _action(
                        '确定',
                        scheme.primary,
                        () => Navigator.pop(
                          context,
                          PetChoice(
                            enabled: _selected != null,
                            type: _selected ?? widget.selected.clamp(0, 4),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _caption() {
    if (_selected == null) return '已关闭，小组件不显示宠物';
    if (_selected == 0) return '每天随机出现一只';
    return petNameOf(_selected!);
  }

  Widget _preview() {
    if (_selected == null) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.visibility_off_rounded,
            size: 42,
            color: context.ink.secondaryLabel,
          ),
          const SizedBox(height: 6),
          Text(
            '已关闭',
            style: InkTextStyles.caption.copyWith(
              color: context.ink.secondaryLabel,
            ),
          ),
        ],
      );
    }
    if (_selected == 0) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var type = 1; type <= 4; type++)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Image.asset(
                kPetAssets[type],
                width: 46,
                height: 46,
                filterQuality: FilterQuality.none,
              ),
            ),
        ],
      );
    }
    return Image.asset(
      kPetAssets[_selected!],
      width: 116,
      height: 116,
      filterQuality: FilterQuality.none,
    );
  }

  /// 大图选择块：关闭 / 随机用图标或四只拼图，其余用宠物大图。
  Widget _option(int? type, String label, IconData? icon) {
    final scheme = Theme.of(context).colorScheme;
    final ink = context.ink;
    final on = _selected == type;
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => setState(() => _selected = type),
        child: AnimatedContainer(
          duration: InkMotion.fast,
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
          decoration: BoxDecoration(
            color: on
                ? scheme.primary.withValues(alpha: 0.10)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: on ? scheme.primary : ink.hairline,
              width: on ? 1.6 : InkStroke.hairline,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                height: 58,
                child: _optionArt(type, icon, on),
              ),
              const SizedBox(height: 5),
              Text(
                label,
                style: InkTextStyles.nano.copyWith(
                  color: on ? scheme.primary : ink.secondaryLabel,
                  fontWeight: on ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _optionArt(int? type, IconData? icon, bool on) {
    final scheme = Theme.of(context).colorScheme;
    final ink = context.ink;
    if (type == null) {
      return Icon(
        icon,
        size: 30,
        color: on ? scheme.primary : ink.secondaryLabel,
      );
    }
    if (type == 0) {
      // 随机：四只拼成 2×2，直观表示「随机形象」
      return SizedBox(
        width: 54,
        height: 54,
        child: Column(
          children: [
            Row(
              children: [
                _mini(kPetAssets[1]),
                _mini(kPetAssets[2]),
              ],
            ),
            Row(
              children: [
                _mini(kPetAssets[3]),
                _mini(kPetAssets[4]),
              ],
            ),
          ],
        ),
      );
    }
    return Image.asset(
      kPetAssets[type],
      width: 56,
      height: 56,
      filterQuality: FilterQuality.none,
    );
  }

  Widget _mini(String asset) {
    return Expanded(
      child: Image.asset(
        asset,
        width: 27,
        height: 27,
        filterQuality: FilterQuality.none,
      ),
    );
  }

  Widget _action(String label, Color color, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      child: Center(
        child: Text(
          label,
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: color,
          ),
        ),
      ),
    );
  }
}
