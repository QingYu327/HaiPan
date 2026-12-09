import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design_system/design_system.dart';
import '../../providers/data_providers.dart';
import '../../providers/session_provider.dart';
import '../../theme/ink_page_transition.dart';
import '../../theme/ink_tokens.dart';
import '../login/login_page.dart';
import '../widgets/app_icons.dart';
import '../widgets/ink_page.dart';

/// 学籍档案：院系 / 专业 / 年级 / 班级 / 性别 / 当前学年，
/// 仅展示非敏感学籍字段，数据来自会话里的 StudentInfo。
class AcademicRecordPage extends ConsumerWidget {
  const AcademicRecordPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(sessionProvider);
    final s = ref.watch(displayStudentProvider);
    final loggedIn =
        session.status == SessionStatus.loggedIn ||
        (!session.guest && s.xh.isNotEmpty);

    // 年级：优先接口返回（接口给 "2024"，补成 "2024级"），否则按学号前 4 位推断
    String withGradeSuffix(String v) =>
        RegExp(r'^\d{4}$').hasMatch(v) ? '$v级' : v;
    final gradeLabel = s.njmc.isNotEmpty
        ? withGradeSuffix(s.njmc)
        : (s.xh.length >= 4 && int.tryParse(s.xh.substring(0, 4)) != null
              ? '${s.xh.substring(0, 4)}级'
              : '');
    // 学院：接口直取；缺失时取班级前缀中的"xx学院"
    var collegeLabel = s.jgmc;
    if (collegeLabel.isEmpty && s.bjmc.contains('学院')) {
      final idx = s.bjmc.indexOf('学院');
      // 班级名可能不足 4 个字：截断前夹一下，避免 RangeError 把整页打崩
      collegeLabel = s.bjmc.substring(0, (idx + 2).clamp(0, s.bjmc.length));
    }

    final rows = <(String, String)>[
      if (collegeLabel.isNotEmpty) ('院系', collegeLabel),
      if (s.zymc.isNotEmpty) ('专业', s.zymc),
      if (gradeLabel.isNotEmpty) ('年级', gradeLabel),
      if (s.bjmc.isNotEmpty) ('班级', s.bjmc),
      if (s.xbLabel.isNotEmpty) ('性别', s.xbLabel),
      if (s.xnmc.isNotEmpty) ('当前学年', s.xnmc),
    ];
    return InkPageScaffold(
      title: '学籍档案',
      showBack: true,
      children: [
        const SizedBox(height: AppSpace.xs),
        if (rows.isNotEmpty)
          _RecordCard(rows: rows)
        else if (session.status == SessionStatus.unknown)
          const _RecordSkeleton()
        else
          _EmptyRecord(
            loggedIn: loggedIn,
            onLogin: () => Navigator.push(
              context,
              InkPageRoute(
                builder: (_) => const LoginPage(showGuestButton: false),
              ),
            ),
          ),
        const SizedBox(height: AppSpace.xl),
      ],
    );
  }
}

class _RecordCard extends StatelessWidget {
  const _RecordCard({required this.rows});

  final List<(String, String)> rows;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      color: appCardFill(context),
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          for (var i = 0; i < rows.length; i++)
            _RecordRow(
              label: rows[i].$1,
              value: rows[i].$2,
              showDivider: i < rows.length - 1,
            ),
        ],
      ),
    );
  }
}

class _RecordRow extends StatelessWidget {
  const _RecordRow({
    required this.label,
    required this.value,
    required this.showDivider,
  });

  final String label;
  final String value;
  final bool showDivider;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpace.lg,
            vertical: AppSpace.lg,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 64,
                child: Text(
                  label,
                  style: context.appType.bodyMedium?.copyWith(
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
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
        if (showDivider)
          Padding(
            padding: const EdgeInsets.only(left: AppSpace.lg),
            child: Divider(
              height: InkStroke.hairline,
              thickness: InkStroke.hairline,
            ),
          ),
      ],
    );
  }
}

class _EmptyRecord extends StatelessWidget {
  const _EmptyRecord({required this.loggedIn, required this.onLogin});

  final bool loggedIn;
  final VoidCallback onLogin;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return AppCard(
      color: appCardFill(context),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpace.lg,
        vertical: AppSpace.xxl,
      ),
      child: Column(
        children: [
          Icon(AppIcons.academic, size: 36, color: scheme.onSurfaceVariant),
          const SizedBox(height: AppSpace.md),
          Text('暂无学籍信息', style: context.appType.titleSmall),
          if (!loggedIn) ...[
            const SizedBox(height: AppSpace.lg),
            AppButton(label: '登录', icon: AppIcons.login, onPressed: onLogin),
          ],
        ],
      ),
    );
  }
}

class _RecordSkeleton extends StatelessWidget {
  const _RecordSkeleton();

  @override
  Widget build(BuildContext context) {
    return AppCard(
      color: appCardFill(context),
      padding: const EdgeInsets.all(AppSpace.lg),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpace.sm),
            child: Text(
              '正在加载学籍…',
              style: InkTextStyles.caption.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          for (var i = 0; i < 4; i++) ...[
            if (i > 0) const SizedBox(height: AppSpace.xl),
            const Row(
              children: [
                AppSkeleton(width: 36, height: 14),
                Spacer(),
                AppSkeleton(width: 148, height: 14),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
