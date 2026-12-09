import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/electricity_api.dart';
import '../../design_system/design_system.dart';
import '../../providers/settings_provider.dart';
import '../../theme/ink_page_transition.dart';
import '../../theme/ink_tokens.dart';
import '../../util/elec_alert.dart';
import '../../util/error_text.dart';
import '../widgets/app_icons.dart';
import '../widgets/ink_dialog.dart';
import '../widgets/ink_notice.dart';
import '../widgets/ink_page.dart';
import '../widgets/ink_shell.dart';
import '../widgets/ink_stagger.dart';
import 'life_settings_page.dart';

/// 生活：电费查询（学号登录后自动读取已绑定宿舍）
class LifePage extends ConsumerStatefulWidget {
  const LifePage({super.key});

  @override
  ConsumerState<LifePage> createState() => _LifePageState();
}

class _LifePageState extends ConsumerState<LifePage> {
  bool _alerting = false;

  @override
  void initState() {
    super.initState();
    // 首次进入生活页补一次在线数据（内部带间隔防抖，不会和切页签重复请求）
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(electricityProvider.notifier).autoRefreshIfDue();
    });
  }

  Future<void> _maybeAlert(ElectricityView view, AppSettings settings) async {
    if (_alerting || !mounted) return;
    _alerting = true;
    try {
      final fired = await ElecAlert.check(settings: settings, view: view);
      if (fired && mounted) {
        showInkNotice(
          context,
          '预计还可用 ${view.preUseDay} 天，建议及时充值',
          title: '电费余额提醒',
          tone: InkTone.warning,
        );
      }
    } finally {
      _alerting = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    // 切回生活页签自动刷新一次，间隔由 autoRefreshGap 控制
    ref.listen<int>(shellTabProvider, (prev, next) {
      if (next == 3 && prev != 3) {
        ref.read(electricityProvider.notifier).autoRefreshIfDue();
      }
    });
    final state = ref.watch(electricityProvider);
    final settings = ref.watch(settingsProvider);
    final data = state.valueOrNull;
    if (data != null && !data.needsLogin && data.roomName.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _maybeAlert(data, settings),
      );
    }
    if (state.isLoading && data == null) {
      return const InkPageScaffold(
        title: '生活',
        showTitle: false,
        // 登录卡里有姓名/学号/密码输入框，保留键盘避让
        avoidKeyboard: true,
        body: _LifeSkeleton(),
      );
    }
    if (data == null || data.needsLogin) {
      // 登录卡上下居中，避免贴顶后大片留白
      return InkPageScaffold(
        title: '生活',
        showTitle: false,
        avoidKeyboard: true,
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: const SingleChildScrollView(child: _LoginCard()),
          ),
        ),
      );
    }
    return InkPageScaffold(
      title: '生活',
      showTitle: false,
      avoidKeyboard: true,
      // 与修读页一致：内容滚到状态栏下方，首卡顶部留 status + 12。
      bodyUnderStatus: true,
      padding: inkPagePadding(context).copyWith(
        top: MediaQuery.paddingOf(context).top + AppSpace.sm + InkSpacing.xs,
      ),
      onRefresh: () async {
        final ok = await ref.read(electricityProvider.notifier).refresh();
        if (!context.mounted) return;
        final err = ref.read(electricityProvider).error;
        if (err != null) {
          showInkToast(context, friendlyErrorText(err, action: '电费刷新'), error: true);
          return;
        }
        if (!ok) {
          showInkToast(context, '刷新次数已用完');
          return;
        }
        await ref.read(electricityUsageProvider.notifier).refresh();
        if (!context.mounted) return;
        showInkToast(context, '电费已更新');
      },
      children: [
        if (data.roomName.isEmpty)
          InkStaggerIn(
            index: 0,
            child: _RetryCard(view: data, error: state.error),
          )
        else ...[
          InkStaggerIn(
            index: 0,
            child: _MeterCard(view: data, refreshing: state.isLoading),
          ),
          const SizedBox(height: AppSpace.lg),
          const InkStaggerIn(index: 1, child: _UsageSection()),
        ],
        const SizedBox(height: AppSpace.lg),
        InkStaggerIn(
          index: 2,
          child: _SettingsCard(
            onTap: () => Navigator.push(
              context,
              InkPageRoute(builder: (_) => const LifeSettingsPage()),
            ),
          ),
        ),
        const SizedBox(height: AppSpace.md),
        const InkStaggerIn(index: 3, child: _LogoutCard()),
        const SizedBox(height: AppSpace.xl),
      ],
    );
  }
}

/// 首屏加载：按生活页真实结构铺骨架，避免单个转圈在宽卡里偏左。
class _LifeSkeleton extends StatelessWidget {
  const _LifeSkeleton();

  static const _cardRadius = BorderRadius.all(Radius.circular(AppRadius.card));

  @override
  Widget build(BuildContext context) {
    return ListView(
      primary: false,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(
        0,
        AppSpace.sm,
        0,
        inkPagePadding(context).bottom,
      ),
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: AppSpace.sm),
          child: Center(
            child: Text(
              '正在加载生活服务…',
              style: InkTextStyles.caption.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
        AppSkeleton(height: 310, borderRadius: _cardRadius),
        SizedBox(height: AppSpace.md),
        AppSkeleton(height: 196, borderRadius: _cardRadius),
        SizedBox(height: AppSpace.md),
        AppSkeleton(height: 200, borderRadius: _cardRadius),
      ],
    );
  }
}

class _LoginCard extends ConsumerStatefulWidget {
  const _LoginCard();

  @override
  ConsumerState<_LoginCard> createState() => _LoginCardState();
}

class _LoginCardState extends ConsumerState<_LoginCard> {
  final _name = TextEditingController();
  final _phone = TextEditingController();
  final _password = TextEditingController();
  bool _obscure = true;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    ElectricityApi.savedAccount().then((v) {
      if (!mounted) return;
      if (_name.text.isEmpty) _name.text = v.$1;
      if (_phone.text.isEmpty) _phone.text = v.$2;
    });
  }

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final name = _name.text.trim();
    final phone = _phone.text.trim();
    final password = _password.text;
    if (name.isEmpty || phone.isEmpty || password.isEmpty) {
      showInkToast(context, '请填写姓名、学号和一卡通密码', error: true);
      return;
    }
    setState(() => _submitting = true);
    await ref
        .read(electricityProvider.notifier)
        .login(name: name, phone: phone, password: password);
    if (!mounted) return;
    setState(() => _submitting = false);
    final err = ref.read(electricityProvider).error;
    if (err == null) return;
    // 电费接口会返回「密码错误」等具体原因，保留原文；网络类错误再翻译
    final msg = err is ElectricityException
        ? err.message
        : friendlyErrorText(err, action: '登录');
    showInkToast(context, msg, error: true);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AppCard(
      padding: const EdgeInsets.all(AppSpace.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  color: Color.alphaBlend(
                    scheme.primary.withValues(alpha: 0.12),
                    context.ink.cardFill,
                  ),
                  borderRadius: BorderRadius.circular(15),
                ),
                child: Icon(AppIcons.bolt, size: 24, color: scheme.primary),
              ),
              const SizedBox(width: AppSpace.md),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('电费查询', style: context.appType.titleLarge),
                  Text(
                    '登录后自动读取已绑定宿舍',
                    style: context.appType.labelMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: AppSpace.lg),
          TextField(
            controller: _name,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(hintText: '姓名'),
          ),
          const SizedBox(height: AppSpace.sm),
          TextField(
            controller: _phone,
            textInputAction: TextInputAction.next,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(hintText: '学号'),
          ),
          const SizedBox(height: AppSpace.sm),
          TextField(
            controller: _password,
            obscureText: _obscure,
            autocorrect: false,
            enableSuggestions: false,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _submit(),
            decoration: InputDecoration(
              hintText: '一卡通密码',
              suffixIcon: IconButton(
                icon: Icon(
                  _obscure
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                  size: 20,
                ),
                onPressed: () => setState(() => _obscure = !_obscure),
              ),
            ),
          ),
          const SizedBox(height: AppSpace.lg),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: _submitting ? null : _submit,
              child: _submitting
                  ? const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                        SizedBox(width: AppSpace.sm),
                        Text('登录中…'),
                      ],
                    )
                  : const Text('登录并查询'),
            ),
          ),
        ],
      ),
    );
  }
}

class _RetryCard extends ConsumerWidget {
  const _RetryCard({required this.view, this.error});

  final ElectricityView view;
  final Object? error;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return AppCard(
      padding: const EdgeInsets.all(AppSpace.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            view.name.isEmpty ? '电费查询' : '${view.name}，${view.phone}',
            style: context.appType.titleMedium,
          ),
          const SizedBox(height: AppSpace.sm),
          Text(
            error?.toString() ?? '暂时无法读取电表数据',
            style: context.appType.bodyMedium?.copyWith(
              color: Theme.of(context).colorScheme.error,
            ),
          ),
          const SizedBox(height: AppSpace.lg),
          FilledButton.tonal(
            onPressed: () async {
              final ok = await ref.read(electricityProvider.notifier).refresh();
              if (!ok && context.mounted) {
                showInkToast(context, '刷新次数已用完');
              }
            },
            child: const Text('重试'),
          ),
        ],
      ),
    );
  }
}

class _MeterCard extends ConsumerWidget {
  const _MeterCard({required this.view, required this.refreshing});

  final ElectricityView view;
  final bool refreshing;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final settings = ref.watch(settingsProvider);
    // 低余额标红与告警线一致；关闭提醒时退回 20 元的固定参考线。
    final threshold = settings.elecAlertEnabled
        ? settings.elecAlertAmount
        : 20.0;
    final low = view.leftMoneyValue < threshold;
    final days = double.tryParse(view.preUseDay);
    final warnDays = days != null && days > 0 && days <= 7;
    // 电费接口在「未上报具体闸位」时返回的是 "-" 占位符，不是真实状态。
    // 有时会拼在真实状态后面（如「合闸-」），所以既要判纯占位符，也要剥掉尾部占位符。
    final meterStatus = RegExp(r'^\s*[-—–－]+\s*$').hasMatch(view.meterStatus)
        ? ''
        : view.meterStatus.replaceAll(RegExp(r'[\s\-—–－]+$'), '').trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppCard(
          padding: const EdgeInsets.all(AppSpace.xl),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(AppIcons.room, size: 18, color: scheme.onSurfaceVariant),
                  const SizedBox(width: AppSpace.sm),
                  Expanded(
                    child: Text(
                      view.roomName,
                      style: context.appType.titleMedium,
                    ),
                  ),
                  InkTag(
                    text: view.onlineStatus.isEmpty ? '离线' : view.onlineStatus,
                    tone: view.onlineStatus == '在线'
                        ? InkTone.success
                        : InkTone.warning,
                  ),
                ],
              ),
              const SizedBox(height: AppSpace.lg),
              Text(
                '电费余额',
                style: context.appType.labelMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: AppSpace.xs),
              Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Text(
                    '¥ ',
                    style: context.appType.titleMedium?.copyWith(
                      color: scheme.primary,
                    ),
                  ),
                  Text(
                    view.leftMoney.isEmpty ? '—' : view.leftMoney,
                    style: context.appType.displayMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: low ? scheme.error : scheme.primary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    onPressed: refreshing
                        ? null
                        : () async {
                            final ok = await ref
                                .read(electricityProvider.notifier)
                                .refresh();
                            if (!ok && context.mounted) {
                              showInkToast(context, '刷新次数已用完');
                            }
                          },
                    icon: refreshing
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.refresh_rounded, size: 20),
                  ),
                ],
              ),
              if (meterStatus.isNotEmpty) ...[
                const SizedBox(height: AppSpace.md),
                AppInset(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpace.md,
                    vertical: AppSpace.sm,
                  ),
                  child: _InfoRow(label: '闸位状态', value: meterStatus),
                ),
              ],
              if (view.updatedAt.isNotEmpty) ...[
                const SizedBox(height: AppSpace.md),
                Text(
                  '更新于 ${view.updatedAt}',
                  style: context.appType.labelMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: AppSpace.sm),
        Row(
          children: [
            Expanded(
              child: _MetricCard(
                label: '剩余电量',
                value: view.remaining.isEmpty ? '—' : view.remaining,
                unit: '度',
              ),
            ),
            const SizedBox(width: AppSpace.sm),
            Expanded(
              child: _MetricCard(
                label: '预计可用',
                value: view.preUseDay.isEmpty ? '—' : view.preUseDay,
                unit: '天',
                valueColor: warnDays ? context.ink.warning : null,
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpace.sm),
        Row(
          children: [
            Expanded(
              child: _MetricCard(
                label: '日均花费',
                value: view.dayCost == null
                    ? '—'
                    : view.dayCost!.toStringAsFixed(2),
                unit: view.dayCost == null ? '' : '元/天',
              ),
            ),
            const SizedBox(width: AppSpace.sm),
            Expanded(
              child: _MetricCard(
                label: '电价',
                value: view.price.isEmpty ? '—' : view.price,
                unit: '元/度',
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Text(
          label,
          style: context.appType.bodyMedium?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        const Spacer(),
        Text(
          value,
          style: context.appType.bodyMedium?.copyWith(
            fontWeight: FontWeight.w600,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}

/// 2×2 数据小卡：标签 + 大字数值 + 单位，高度统一，四张并排时不会高低不齐。
class _MetricCard extends StatelessWidget {
  const _MetricCard({
    required this.label,
    required this.value,
    required this.unit,
    this.valueColor,
  });

  final String label;
  final String value;
  final String unit;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: 88,
      child: AppCard(
        padding: const EdgeInsets.fromLTRB(
          AppSpace.md,
          AppSpace.md,
          AppSpace.md,
          AppSpace.md,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.appType.labelMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Flexible(
                  child: Text(
                    value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.appType.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: valueColor ?? scheme.onSurface,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                if (unit.isNotEmpty) ...[
                  const SizedBox(width: 3),
                  Text(
                    unit,
                    style: context.appType.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 用电详情：近 14 天曲线 + 今年充值流水，懒加载，不拖慢主余额
class _UsageSection extends ConsumerWidget {
  const _UsageSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final usage = ref.watch(electricityUsageProvider);
    return usage.when(
      loading: () => AppCard(
        child: Row(
          children: [
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: AppSpace.md),
            Text('正在加载用电详情…', style: context.appType.bodyMedium),
          ],
        ),
      ),
      error: (e, _) => AppCard(
        child: Row(
          children: [
            Expanded(
              child: Text('用电详情暂时无法加载', style: context.appType.bodyMedium),
            ),
            TextButton(
              onPressed: () =>
                  ref.read(electricityUsageProvider.notifier).refresh(),
              child: const Text('重试'),
            ),
          ],
        ),
      ),
      data: (u) => Column(
        children: [
          _DailyChartCard(
            days: u.days,
            totalKwh: u.totalKwh,
            cost: u.totalCost,
          ),
          if (u.recharges.isNotEmpty) ...[
            const SizedBox(height: AppSpace.md),
            _RechargeCard(recharges: u.recharges),
          ],
        ],
      ),
    );
  }
}

class _DailyChartCard extends StatelessWidget {
  const _DailyChartCard({
    required this.days,
    required this.totalKwh,
    required this.cost,
  });

  final List<ElecDayUse> days;
  final double totalKwh;
  final double cost;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final maxKwh = days.fold<double>(0.1, (m, d) => d.kwh > m ? d.kwh : m);
    // 跨月时把月份收拢到图上方，柱下只留「日」，避免两位日期被挤断。
    final months = <String>[];
    for (final d in days) {
      final m = d.monthLabel;
      if (m.isNotEmpty && (months.isEmpty || months.last != m)) months.add(m);
    }
    return AppCard(
      padding: const EdgeInsets.all(AppSpace.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '近 ${days.length} 天用电',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.appType.titleSmall,
                ),
              ),
              const SizedBox(width: AppSpace.sm),
              Flexible(
                child: Text(
                  '${totalKwh.toStringAsFixed(1)} 度，¥${cost.toStringAsFixed(2)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: context.appType.labelMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpace.lg),
          if (days.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpace.lg),
              child: Center(
                child: Text(
                  '暂无用电记录',
                  style: context.appType.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            )
          else ...[
            if (months.isNotEmpty) ...[
              const SizedBox(height: AppSpace.sm),
              _MonthBoundaryLabel(
                months: months,
                boundary: months.length < 2
                    ? -1
                    : days.indexWhere((d) => d.monthLabel == months[1]),
                dayCount: days.length,
              ),
              const SizedBox(height: 4),
            ],
            SizedBox(
              height: 120,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  for (var i = 0; i < days.length; i++)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 2),
                        child: Column(
                          children: [
                            // 固定柱区高度，柱底始终共用同一基线
                            SizedBox(
                              height: 100,
                              child: Align(
                                alignment: Alignment.bottomCenter,
                                child: Container(
                                  width: double.infinity,
                                  height: (100 * days[i].kwh / maxKwh).clamp(
                                    4.0,
                                    100.0,
                                  ),
                                  decoration: BoxDecoration(
                                    color: i == days.length - 1
                                        ? scheme.primary
                                        : scheme.primary.withValues(
                                            alpha: 0.32,
                                          ),
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(height: 6),
                            // 标签区固定高度，缺省也占位，避免柱体上下错位
                            SizedBox(
                              height: 14,
                              child: i % 3 == 0 || i == days.length - 1
                                  ? Align(
                                      alignment: Alignment.topCenter,
                                      child: Text(
                                        days[i].dayLabel,
                                        maxLines: 1,
                                        style: context.appType.labelSmall
                                            ?.copyWith(
                                              fontSize: 9,
                                              height: 1.0,
                                              color: scheme.onSurfaceVariant,
                                              fontFeatures: const [
                                                FontFeature.tabularFigures(),
                                              ],
                                            ),
                                      ),
                                    )
                                  : null,
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 图表顶部的月份牌：把「11月Ⅰ12月」压在实际的月份交界处，
/// 而不是永远贴在左端；只有一个月份时保持左对齐。
class _MonthBoundaryLabel extends StatelessWidget {
  const _MonthBoundaryLabel({
    required this.months,
    required this.boundary,
    required this.dayCount,
  });

  final List<String> months;

  /// 新月份第一根柱子的下标；-1 表示整段只有一个月。
  final int boundary;
  final int dayCount;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final style = context.appType.labelSmall?.copyWith(
      fontSize: 10,
      height: 1.2,
      color: scheme.onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final text = months.map((m) => '$m月').join('Ⅰ');
    return SizedBox(
      height: 12,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final painter = TextPainter(
            text: TextSpan(text: text, style: style),
            textDirection: TextDirection.ltr,
            textScaler: MediaQuery.textScalerOf(context),
          )..layout();
          final center = boundary <= 0 || dayCount == 0
              ? painter.width / 2
              : width * boundary / dayCount;
          final left = (center - painter.width / 2).clamp(
            0.0,
            (width - painter.width).clamp(0.0, double.infinity),
          );
          return Stack(
            children: [
              Positioned(
                left: left,
                top: 0,
                child: Text(text, maxLines: 1, style: style),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _RechargeCard extends StatelessWidget {
  const _RechargeCard({required this.recharges});

  final List<ElecRecharge> recharges;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final total = recharges
        .where((r) => r.type != '补助')
        .fold<double>(0, (s, r) => s + r.money);
    final preview = recharges.take(4).toList();
    return AppCard(
      padding: const EdgeInsets.fromLTRB(
        AppSpace.lg,
        AppSpace.lg,
        AppSpace.lg,
        AppSpace.sm,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('充值流水', style: context.appType.titleSmall),
              const Spacer(),
              Text(
                '今年 ¥${total.toStringAsFixed(2)}',
                style: context.appType.labelMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpace.sm),
          for (var i = 0; i < preview.length; i++) ...[
            if (i > 0)
              Divider(
                height: 1,
                thickness: InkStroke.hairline,
                color: context.ink.hairline.withValues(alpha: 0.6),
              ),
            _RechargeRow(item: preview[i]),
          ],
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: () => _showAll(context),
              child: Text('查看全部 ${recharges.length} 笔'),
            ),
          ),
        ],
      ),
    );
  }

  void _showAll(BuildContext context) {
    showAppSheet<void>(
      context: context,
      title: '充值流水',
      opaque: true,
      initialSize: 0.7,
      builder: (context, controller) => ListView.separated(
        controller: controller,
        padding: const EdgeInsets.fromLTRB(
          AppSpace.xl,
          0,
          AppSpace.xl,
          AppSpace.xxl,
        ),
        itemCount: recharges.length,
        separatorBuilder: (_, _) => Divider(
          height: 1,
          thickness: InkStroke.hairline,
          color: context.ink.hairline.withValues(alpha: 0.6),
        ),
        itemBuilder: (_, i) => _RechargeRow(item: recharges[i]),
      ),
    );
  }
}

class _RechargeRow extends StatelessWidget {
  const _RechargeRow({required this.item});

  final ElecRecharge item;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final time = item.time.length >= 16
        ? item.time.substring(0, 16)
        : item.time;
    // type 只有「充值 / 补助」这类粗分类；mode 才是「第三方充值 / 每月补助」，
    // 直接展示更具体的一条，避免同一条流水出现两个近义标签。
    final kind = item.mode.isNotEmpty ? item.mode : item.type;
    final isSubsidy = item.type == '补助' || item.mode.contains('补助');
    final meta = [
      if (time.isNotEmpty) time,
      if (item.user.isNotEmpty) '充值人 ${item.user}',
      if (item.kwh != null && item.kwh! > 0)
        '${item.kwh!.toStringAsFixed(1)} 度',
    ].join('，');

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpace.sm + 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 第一行：左侧分类与右侧金额同一基线；金额不再单独占行。
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Expanded(
                child: Text(
                  kind.isEmpty ? '充值' : kind,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.appType.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: isSubsidy ? scheme.primary : scheme.onSurface,
                  ),
                ),
              ),
              const SizedBox(width: AppSpace.md),
              Text(
                '+¥${item.money.toStringAsFixed(2)}',
                style: context.appType.titleSmall?.copyWith(
                  color: isSubsidy ? scheme.primary : context.ink.success,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          // 第二行：时间 · 充值人 · 度数压成一行，超长省略，不再折行。
          if (meta.isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(
              meta,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.appType.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 生活设置入口：余额告警线与 APP 通知开关
class _SettingsCard extends StatelessWidget {
  const _SettingsCard({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AppCard(
      onTap: onTap,
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpace.lg,
        vertical: AppSpace.md,
      ),
      child: Row(
        children: [
          Icon(AppIcons.settings, size: 20, color: scheme.primary),
          const SizedBox(width: AppSpace.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('生活设置', style: context.appType.titleSmall),
                const SizedBox(height: 2),
                Text(
                  '余额告警线与通知开关',
                  style: context.appType.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          Icon(AppIcons.chevronRight, size: 18, color: scheme.onSurfaceVariant),
        ],
      ),
    );
  }
}

/// 退出登录：独立圆角卡片，避免和刷新/重试混在一起
class _LogoutCard extends ConsumerWidget {
  const _LogoutCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    return AppCard(
      onTap: () => _confirm(context, ref),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpace.lg,
        vertical: AppSpace.md,
      ),
      child: Row(
        children: [
          Icon(AppIcons.logout, size: 20, color: scheme.error),
          const SizedBox(width: AppSpace.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('退出登录', style: context.appType.titleSmall),
                const SizedBox(height: 2),
                Text(
                  '清除本机保存的电费账号与加密凭据',
                  style: context.appType.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          Icon(AppIcons.chevronRight, size: 18, color: scheme.onSurfaceVariant),
        ],
      ),
    );
  }

  Future<void> _confirm(BuildContext context, WidgetRef ref) async {
    final ok = await showInkDialog(
      context,
      title: '退出电费登录？',
      message: '会清除本机保存的账号与加密密码，下次需要重新登录。',
      confirmText: '退出登录',
      danger: true,
    );
    if (!ok) return;
    await ref.read(electricityProvider.notifier).logout();
  }
}
