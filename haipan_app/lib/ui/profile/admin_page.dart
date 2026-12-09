import 'package:flutter/material.dart';

import '../../theme/ink_page_transition.dart';
import '../../theme/ink_tokens.dart';
import '../widgets/app_icons.dart';
import '../widgets/ink_page.dart';
import 'feedback_admin_page.dart';
import 'notice_page.dart';
import 'ops_dashboard_page.dart';
import 'tunnel_page.dart';
import 'usage_page.dart';

/// 管理员面板：入口由「关于」页连点作者头像 5 次开关，
/// 与调试入口完全分开；真正的权限校验在服务端逐次进行。
class AdminPage extends StatelessWidget {
  const AdminPage({super.key});

  @override
  Widget build(BuildContext context) {
    return InkPageScaffold(
      showBack: true,
      title: '管理',
      children: [
        const InkSectionHeader(title: '概览'),
        InkCard(
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              InkSettingTile(
                title: '数据屏',
                icon: AppIcons.dashboard,
                iconTone: InkTone.info,
                onTap: () => Navigator.push(
                  context,
                  InkPageRoute(builder: (_) => const OpsDashboardPage()),
                ),
              ),
              InkSettingTile(
                title: '用户统计',
                icon: AppIcons.users,
                iconTone: InkTone.info,
                onTap: () => Navigator.push(
                  context,
                  InkPageRoute(builder: (_) => const UsagePage()),
                ),
                showDivider: false,
              ),
            ],
          ),
        ),
        const InkSectionHeader(title: '运营'),
        InkCard(
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              InkSettingTile(
                title: '公告下发',
                icon: AppIcons.campaign,
                iconTone: InkTone.info,
                onTap: () => Navigator.push(
                  context,
                  InkPageRoute(builder: (_) => const NoticePage()),
                ),
              ),
              InkSettingTile(
                title: '反馈批阅',
                icon: AppIcons.reviews,
                iconTone: InkTone.info,
                onTap: () => Navigator.push(
                  context,
                  InkPageRoute(builder: (_) => const FeedbackAdminPage()),
                ),
              ),
              InkSettingTile(
                title: '更新与通道',
                icon: AppIcons.route,
                iconTone: InkTone.info,
                onTap: () => Navigator.push(
                  context,
                  InkPageRoute(builder: (_) => const TunnelPage()),
                ),
                showDivider: false,
              ),
            ],
          ),
        ),
        const SizedBox(height: InkSpacing.l),
      ],
    );
  }
}
