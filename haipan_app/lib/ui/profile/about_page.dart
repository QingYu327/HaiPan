import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/update_api.dart';
import '../../api/usage_api.dart';
import '../../providers/session_provider.dart';
import '../../providers/settings_provider.dart';
import '../../theme/ink_page_transition.dart';
import '../../theme/ink_tokens.dart';
import '../widgets/app_icons.dart';
import '../widgets/ink_notice.dart';
import '../widgets/ink_page.dart';
import 'licenses_page.dart';

/// 应用级原生通道：读取安装包版本名与构建号
const _appChannel = MethodChannel('cn.gdou.xiuhong/app');

/// 关于页面：开发者信息
class AboutPage extends ConsumerStatefulWidget {
  const AboutPage({super.key});

  @override
  ConsumerState<AboutPage> createState() => _AboutPageState();
}

class _AboutPageState extends ConsumerState<AboutPage> {
  String? _build;
  int _taps = 0;
  int _adminTaps = 0;

  /// 构建号（原生读取失败时显示占位）
  String get _buildLabel => _build ?? '—';

  @override
  void initState() {
    super.initState();
    _loadAppInfo();
  }

  Future<void> _loadAppInfo() async {
    try {
      final info = await _appChannel.invokeMapMethod<String, dynamic>(
        'appInfo',
      );
      final build = info?['build'] as String?;
      if (mounted && build != null && build.isNotEmpty) {
        setState(() => _build = build);
      }
    } catch (_) {
      // 非 Android 或通道不可用时静默降级
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = context.scheme;
    return InkPageScaffold(
      showBack: true,
      title: '关于',
      children: [
        // 应用展示卡：左侧图标，右侧名称与版本，底部一行能力入口
        InkCard(
          padding: const EdgeInsets.all(InkSpacing.l),
          child: Column(
            children: [
              Row(
                children: [
                  // 图标为透明底矢量稿，浅色/深色各一套，直接落在卡片上。
                  SizedBox(
                    width: 48,
                    height: 48,
                    child: Image.asset(
                      context.isDark
                          ? 'assets/brand_app_dark.png'
                          : 'assets/brand_app_light.png',
                      fit: BoxFit.contain,
                    ),
                  ),
                  const SizedBox(width: InkSpacing.xl),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('海畔', style: context.tsSection),
                        const SizedBox(height: 2),
                        Text('一款功能齐全的课表APP', style: context.tsSecondary),
                        const SizedBox(height: InkSpacing.s),
                        Wrap(
                          spacing: InkSpacing.xs,
                          runSpacing: InkSpacing.xs,
                          children: [
                            InkTag(text: 'v$appVersion', tone: InkTone.info),
                            if (_build != null && _build!.isNotEmpty)
                              InkTag(
                                text: '构建 $_buildLabel',
                                tone: InkTone.neutral,
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: InkSpacing.l),
              Container(
                height: InkStroke.hairline,
                color: context.ink.hairline,
              ),
              const SizedBox(height: InkSpacing.m),
              const Row(
                children: [
                  _HeroCapability(icon: AppIcons.timetable, label: '课表同步'),
                  _HeroCapability(icon: AppIcons.grade, label: '成绩考试'),
                  _HeroCapability(icon: AppIcons.academic, label: '修读学分'),
                  _HeroCapability(icon: AppIcons.room, label: '空教室'),
                ],
              ),
            ],
          ),
        ),
        const InkSectionHeader(title: '开发者'),
        // 作者信息卡
        InkCard(
          child: Row(
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _onAvatarTap,
                child: const CircleAvatar(
                  radius: 26,
                  backgroundImage: AssetImage('assets/author_avatar.png'),
                ),
              ),
              const SizedBox(width: InkSpacing.l),
              Text('睡醒的夜猫子', style: context.tsBodyStrong),
            ],
          ),
        ),
        const InkSectionHeader(title: '应用信息'),
        InkCard(
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              InkSettingTile(
                title: '应用名称',
                trailing: Text('海畔', style: context.tsBodyStrong),
              ),
              InkSettingTile(
                title: '应用版本',
                trailing: Text('v$appVersion', style: context.tsBodyStrong),
                onTap: _onVersionTap,
              ),
              InkSettingTile(
                title: '构建版本',
                trailing: Text(_buildLabel, style: context.tsBodyStrong),
              ),
              InkSettingTile(
                title: '开源许可',
                trailing: Icon(
                  AppIcons.chevronRight,
                  size: 20,
                  color: cs.onSurfaceVariant,
                ),
                onTap: () => Navigator.push(
                  context,
                  InkPageRoute(builder: (_) => const LicensesPage()),
                ),
                showDivider: false,
              ),
            ],
          ),
        ),
        const InkSectionHeader(title: '技术栈'),
        InkCard(
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              InkSettingTile(
                title: '开发框架',
                trailing: Text('Flutter / Dart', style: context.tsBodyStrong),
              ),
              InkSettingTile(
                title: '状态管理',
                trailing: Text('Riverpod', style: context.tsBodyStrong),
              ),
              InkSettingTile(
                title: '网络与会话',
                trailing: Text('Dio / Cookie', style: context.tsBodyStrong),
              ),
              InkSettingTile(
                title: '系统能力',
                trailing: Text(
                  'Kotlin 原生通道 / WebView',
                  style: context.tsBodyStrong,
                  textAlign: TextAlign.right,
                ),
              ),
              InkSettingTile(
                title: '桌面小组件',
                trailing: Text(
                  'AppWidget / AlarmManager',
                  style: context.tsBodyStrong,
                  textAlign: TextAlign.right,
                ),
                showDivider: false,
              ),
            ],
          ),
        ),
        const InkSectionHeader(title: '免责声明'),
        InkCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(AppIcons.shield, size: 18, color: cs.primary),
                  const SizedBox(width: InkSpacing.s),
                  Text('数据与隐私', style: context.tsBodyStrong),
                ],
              ),
              const SizedBox(height: InkSpacing.m),
              Text(
                '本应用不会将任何账号、密码、成绩或个人信息存储到服务器，'
                '仅在设备本地缓存登录状态与教务数据；登录通过学校'
                '统一身份认证完成，本应用仅提供登录链接入口。',
                style: context.tsSecondary.copyWith(height: 1.65),
              ),
              const SizedBox(height: InkSpacing.s),
              Text(
                '所有教务数据均来自学校系统，展示结果仅供参考，'
                '请以学校官方发布为准。',
                style: context.tsSecondary.copyWith(height: 1.65),
              ),
            ],
          ),
        ),
        const SizedBox(height: InkSpacing.l),
      ],
    );
  }

  /// 连点版本号 5 次：只开关「调试」入口。
  /// 管理入口已拆到作者头像，二者互不影响。
  Future<void> _onVersionTap() async {
    _taps++;
    if (_taps < 5) return;
    _taps = 0;
    final wasOn = ref.read(settingsProvider).showDebug;
    await ref.read(settingsProvider.notifier).toggleDebugEntry();
    if (!mounted) return;
    showInkToast(context, wasOn ? '已关闭调试入口' : '已开启调试入口');
  }

  /// 连点作者头像 5 次：开关「管理」入口；开启前必须拿到服务端签发的管理凭证。
  Future<void> _onAvatarTap() async {
    _adminTaps++;
    if (_adminTaps < 5) return;
    _adminTaps = 0;
    if (ref.read(settingsProvider).showAdmin) {
      await ref.read(settingsProvider.notifier).setAdminEntry(false);
      if (!mounted) return;
      showInkToast(context, '已关闭管理入口');
      return;
    }
    final ready = await UsageTracker.ensureAdminReady(
      ref.read(sessionProvider).student.xh,
    );
    if (!mounted) return;
    if (!ready) {
      showInkToast(context, '无权限');
      return;
    }
    await ref.read(settingsProvider.notifier).setAdminEntry(true);
    if (!mounted) return;
    showInkToast(context, '已开启管理入口');
  }
}

/// Hero 卡底部能力入口：图标 + 单行名称
class _HeroCapability extends StatelessWidget {
  const _HeroCapability({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final cs = context.scheme;
    return Expanded(
      child: Column(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: cs.primary.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(InkRadius.control),
            ),
            child: Icon(icon, size: 18, color: cs.primary),
          ),
          const SizedBox(height: 6),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: context.tsCaption,
          ),
        ],
      ),
    );
  }
}
