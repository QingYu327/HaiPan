import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design_system/design_system.dart';
import '../../models/models.dart';
import '../../providers/data_providers.dart';
import '../../providers/session_provider.dart';
import '../../providers/settings_provider.dart';
import '../../theme/ink_page_transition.dart';
import '../../theme/ink_tokens.dart';
import '../couple/couple_page.dart';
import '../login/login_page.dart';
import '../rank/rank_page.dart';
import '../widgets/app_icons.dart';
import '../widgets/ink_page.dart';
import '../widgets/ink_stagger.dart';
import '../widgets/logout_dialog.dart';
import 'about_page.dart';
import 'academic_record_page.dart';
import 'admin_page.dart';
import 'debug_page.dart';
import 'favorite_rooms_page.dart';
import 'feedback_page.dart';
import 'ge_credit_page.dart';
import 'settings_page.dart';
import 'update_page.dart';

class ProfilePage extends ConsumerWidget {
  const ProfilePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(sessionProvider);
    final settings = ref.watch(settingsProvider);
    // 演示模式下展示虚构身份，避免截图带出真实姓名/学号
    final student = ref.watch(displayStudentProvider);
    // 登录态只认真正的 loggedIn：会话过期后即使暂留缓存身份，
    // 也应显示登录入口，避免「弹了续期提示却仍是已登录」。
    final loggedIn =
        settings.demoMode || session.status == SessionStatus.loggedIn;

    void open(Widget page) =>
        Navigator.push(context, InkPageRoute(builder: (_) => page));

    return InkPageScaffold(
      title: '我的',
      showTitle: false,
      children: [
        InkStaggerIn(
          index: 0,
          child: _IdentityCard(
            student: student,
            loggedIn: loggedIn,
            onOpenRecord: () => open(const AcademicRecordPage()),
          ),
        ),
        const InkSectionHeader(
          title: '常用',
          padding: EdgeInsets.fromLTRB(
            AppSpace.xs,
            AppSpace.xxl,
            AppSpace.xs,
            AppSpace.sm,
          ),
        ),
        InkStaggerIn(
          index: 1,
          child: _FeatureGrid(
            features: [
              _Feature(
                icon: AppIcons.room,
                tone: InkTone.info,
                title: '空教室查询',
                onTap: () => open(const FavoriteRoomsPage()),
              ),
              _Feature(
                icon: AppIcons.partnerHeart,
                tone: InkTone.success,
                title: '情侣课表',
                onTap: () => open(const CouplePage()),
              ),
              _Feature(
                icon: AppIcons.leaderboard,
                tone: InkTone.warning,
                title: '排名',
                onTap: () => open(const RankPage()),
              ),
              _Feature(
                icon: AppIcons.book,
                tone: InkTone.neutral,
                title: '通识拓展学分',
                onTap: () => open(const GeCreditPage()),
              ),
            ],
          ),
        ),
        const InkSectionHeader(
          title: '配置',
          padding: EdgeInsets.fromLTRB(
            AppSpace.xs,
            AppSpace.xxl,
            AppSpace.xs,
            AppSpace.sm,
          ),
        ),
        InkStaggerIn(
          index: 2,
          child: _SettingsCard(
            entries: [
              _NavEntry(
                icon: AppIcons.settings,
                label: '设置',
                onTap: () => open(const SettingsPage()),
              ),
              _NavEntry(
                icon: AppIcons.update,
                label: '检查更新',
                onTap: () => open(const UpdatePage()),
              ),
              _NavEntry(
                icon: AppIcons.feedback,
                label: '意见反馈',
                onTap: () => open(const FeedbackPage()),
              ),
              // 隐藏入口：默认不展示，关于页连点版本 5 次后出现，再点 5 次关闭
              if (settings.showDebug)
                _NavEntry(
                  icon: AppIcons.debug,
                  label: '调试',
                  onTap: () => open(const DebugPage()),
                ),
              // 管理入口独立：关于页连点作者头像 5 次并通过服务端校验后才出现
              if (settings.showAdmin)
                _NavEntry(
                  icon: AppIcons.admin,
                  label: '管理',
                  onTap: () => open(const AdminPage()),
                ),
              _NavEntry(
                icon: AppIcons.info,
                label: '关于',
                onTap: () => open(const AboutPage()),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpace.md),
        InkStaggerIn(
          index: 3,
          child: _AccountAction(
            loggedIn: loggedIn,
            onLogout: () => confirmLogout(context, ref),
            onLogin: () => open(const LoginPage(showGuestButton: false)),
          ),
        ),
        const SizedBox(height: AppSpace.xxl),
        Center(
          child: Text(
            'Powered By XIUHONG',
            style: context.appType.labelSmall?.copyWith(
              letterSpacing: 0.6,
              color: context.scheme.onSurfaceVariant.withValues(alpha: 0.55),
            ),
          ),
        ),
        const SizedBox(height: AppSpace.xl),
      ],
    );
  }
}

/// 身份大卡：首字头像 + 姓名/性别 + 学号/班级，整卡进学籍档案。
class _IdentityCard extends StatelessWidget {
  const _IdentityCard({
    required this.student,
    required this.loggedIn,
    required this.onOpenRecord,
  });

  final StudentInfo student;
  final bool loggedIn;
  final VoidCallback onOpenRecord;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    final name = student.xm.isNotEmpty ? student.xm : '同学';
    final gender = student.xbLabel;
    final meta = student.xh;
    // 未登录且没有缓存学号：标题直接当提示用，不再补一行灰字。
    final needsLogin = !loggedIn && student.xh.isEmpty;

    return AppCard(
      color: appCardFill(context),
      padding: const EdgeInsets.all(AppSpace.lg),
      onTap: onOpenRecord,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 56,
                height: 56,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: scheme.primaryContainer,
                  shape: BoxShape.circle,
                ),
                child: Text(
                  needsLogin ? '你' : name.characters.first,
                  style: context.appType.titleLarge?.copyWith(
                    color: scheme.onPrimaryContainer,
                  ),
                ),
              ),
              const SizedBox(width: AppSpace.lg),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            needsLogin ? '你好同学，请登录后查看~' : name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: needsLogin
                                ? context.appType.titleMedium
                                : context.appType.titleLarge,
                          ),
                        ),
                        if (!needsLogin && gender.isNotEmpty) ...[
                          const SizedBox(width: AppSpace.sm),
                          InkTag(text: gender, tone: InkTone.info),
                        ],
                      ],
                    ),
                    if (!needsLogin) ...[
                      const SizedBox(height: AppSpace.xs),
                      Text(
                        loggedIn
                            ? (meta.isNotEmpty ? meta : '学籍信息待同步')
                            : '登录已失效，请重新登录',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.appType.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: AppSpace.sm),
              Icon(
                AppIcons.chevronRight,
                size: 20,
                color: scheme.onSurfaceVariant,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Feature {
  const _Feature({
    required this.icon,
    required this.tone,
    required this.title,
    required this.onTap,
  });

  final IconData icon;
  final InkTone tone;
  final String title;
  final VoidCallback onTap;
}

/// 2×2 大卡网格：Column + Row，行内等高，长文案换行不挤压隔壁。
class _FeatureGrid extends StatelessWidget {
  const _FeatureGrid({required this.features});

  final List<_Feature> features;

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[];
    for (var i = 0; i < features.length; i += 2) {
      if (rows.isNotEmpty) rows.add(const SizedBox(height: AppSpace.md));
      final right = i + 1 < features.length ? features[i + 1] : null;
      rows.add(
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: _FeatureCard(feature: features[i])),
              const SizedBox(width: AppSpace.md),
              Expanded(
                child: right == null
                    ? const SizedBox.shrink()
                    : _FeatureCard(feature: right),
              ),
            ],
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: rows,
    );
  }
}

class _FeatureCard extends StatelessWidget {
  const _FeatureCard({required this.feature});

  final _Feature feature;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      color: appCardFill(context),
      padding: const EdgeInsets.all(AppSpace.lg),
      onTap: feature.onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              InkIconBadge(icon: feature.icon, tone: feature.tone, size: 38),
            ],
          ),
          const SizedBox(height: AppSpace.lg),
          Text(
            feature.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: context.appType.titleSmall,
          ),
        ],
      ),
    );
  }
}

class _NavEntry {
  const _NavEntry({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
}

class _SettingsCard extends StatelessWidget {
  const _SettingsCard({required this.entries});

  final List<_NavEntry> entries;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      color: appCardFill(context),
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          for (var i = 0; i < entries.length; i++)
            _SettingsRow(
              entry: entries[i],
              showDivider: i < entries.length - 1,
            ),
        ],
      ),
    );
  }
}

class _SettingsRow extends StatelessWidget {
  const _SettingsRow({required this.entry, required this.showDivider});

  final _NavEntry entry;
  final bool showDivider;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return Column(
      children: [
        InkWell(
          onTap: entry.onTap,
          child: SizedBox(
            height: 60,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg),
              child: Row(
                children: [
                  Icon(entry.icon, size: 20, color: scheme.onSurfaceVariant),
                  const SizedBox(width: AppSpace.md),
                  Expanded(
                    child: Text(entry.label, style: context.appType.bodyMedium),
                  ),
                  Icon(
                    AppIcons.chevronRight,
                    size: 20,
                    color: scheme.onSurfaceVariant,
                  ),
                ],
              ),
            ),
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

/// 退出登录 / 去登录：独立低位卡，一行文字按钮，不进主列表。
class _AccountAction extends StatelessWidget {
  const _AccountAction({
    required this.loggedIn,
    required this.onLogout,
    required this.onLogin,
  });

  final bool loggedIn;
  final VoidCallback onLogout;
  final VoidCallback onLogin;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return AppCard(
      color: appCardFill(context),
      padding: EdgeInsets.zero,
      child: InkWell(
        onTap: loggedIn ? onLogout : onLogin,
        child: SizedBox(
          height: 56,
          child: Center(
            child: Text(
              loggedIn ? '退出登录' : '登录',
              style: context.appType.bodyLarge?.copyWith(
                color: loggedIn ? scheme.error : scheme.primary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
