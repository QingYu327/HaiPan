import 'package:flutter/material.dart';

import '../../theme/ink_page_transition.dart';
import '../../theme/ink_tokens.dart';
import '../../util/app_log.dart';
import '../widgets/ink_page.dart';
import 'license_source_page.dart';

/// 开源许可：集中收纳本应用与依赖组件的许可信息。
///
/// 这里只列主要直接依赖；「完整许可清单」会汇总 pub 依赖树中
/// 每个包的许可证原文（含传递依赖）。
class LicensesPage extends StatelessWidget {
  const LicensesPage({super.key});

  static const _sections = <(String, List<(String, String)>)>[
    (
      '应用与框架',
      [
        ('HaiPan', 'GPL-3.0'),
        ('Flutter SDK / Engine', 'BSD-3-Clause'),
        ('Dart', 'BSD-3-Clause'),
        ('flutter_localizations / intl', 'BSD-3-Clause'),
        ('animations', 'BSD-3-Clause'),
      ],
    ),
    (
      '状态与数据',
      [
        ('flutter_riverpod / riverpod', 'MIT'),
        ('shared_preferences', 'BSD-3-Clause'),
        ('path_provider', 'BSD-3-Clause'),
        ('collection / meta / async', 'BSD-3-Clause'),
        ('vector_math', 'BSD-3-Clause'),
        ('material_color_utilities', 'Apache-2.0'),
      ],
    ),
    (
      '网络与登录',
      [
        ('dio / dio_web_adapter', 'MIT'),
        ('dio_cookie_manager / cookie_jar', 'MIT'),
        ('webview_flutter', 'BSD-3-Clause'),
        ('uuid', 'MIT'),
      ],
    ),
    (
      '安全与系统能力',
      [
        ('cryptography', 'Apache-2.0'),
        ('pointycastle', 'Bouncy Castle'),
        ('crypto', 'BSD-3-Clause'),
        ('flutter_secure_storage', 'BSD-3-Clause'),
      ],
    ),
    (
      '平台运行时',
      [
        ('AndroidX / Jetpack', 'Apache-2.0'),
        ('Kotlin / KotlinX Coroutines', 'Apache-2.0'),
        ('Gradle / Android Gradle Plugin', 'Apache-2.0'),
      ],
    ),
  ];

  @override
  Widget build(BuildContext context) {
    return InkPageScaffold(
      showBack: true,
      title: '开源许可',
      children: [
        for (final section in _sections) ...[
          InkSectionHeader(title: section.$1),
          InkCard(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                for (var i = 0; i < section.$2.length; i++)
                  InkSettingTile(
                    title: section.$2[i].$1,
                    trailing: Text(
                      section.$2[i].$2,
                      style: context.tsSecondary,
                    ),
                    showDivider: i < section.$2.length - 1,
                  ),
              ],
            ),
          ),
        ],
        InkSectionHeader(title: '许可原文'),
        InkCard(
          padding: EdgeInsets.zero,
          child: InkSettingTile(
            title: '完整许可清单',
            icon: Icons.article_outlined,
            onTap: () {
              AppLog.d('关于', '打开完整许可清单');
              Navigator.push(
                context,
                InkPageRoute(builder: (_) => const LicenseSourcePage()),
              );
            },
            showDivider: false,
          ),
        ),
        const SizedBox(height: InkSpacing.l),
      ],
    );
  }
}
