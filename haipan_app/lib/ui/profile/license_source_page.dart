import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../theme/ink_page_transition.dart';
import '../../theme/ink_tokens.dart';
import '../widgets/app_icons.dart';
import '../widgets/ink_page.dart';

/// 一个组件名下的全部许可证条目
class _PackageLicense {
  _PackageLicense(this.name, this.entries);

  final String name;
  final List<LicenseEntry> entries;
}

/// 许可原文：按组件字母分组展示全部依赖，点开查看许可证文本。
///
/// 数据来自 Flutter 的 [LicenseRegistry]，包含传递依赖；不使用 Material
/// 自带的 LicensePage，以便排版与应用其余页面保持一致。
class LicenseSourcePage extends StatefulWidget {
  const LicenseSourcePage({super.key});

  @override
  State<LicenseSourcePage> createState() => _LicenseSourcePageState();
}

class _LicenseSourcePageState extends State<LicenseSourcePage> {
  final TextEditingController _search = TextEditingController();
  List<_PackageLicense>? _all;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final byName = <String, List<LicenseEntry>>{};
    await for (final entry in LicenseRegistry.licenses) {
      for (final name in entry.packages) {
        byName.putIfAbsent(name, () => []).add(entry);
      }
    }
    final list = [
      for (final e in byName.entries) _PackageLicense(e.key, e.value),
    ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    if (mounted) setState(() => _all = list);
  }

  /// 分组键：A~Z 按首字母，# 收纳数字与符号开头的包名
  static String _groupKey(String name) {
    final c = name.isEmpty ? '#' : name[0].toUpperCase();
    return RegExp(r'^[A-Z]$').hasMatch(c) ? c : '#';
  }

  @override
  Widget build(BuildContext context) {
    final all = _all;
    return InkPageScaffold(
      showBack: true,
      title: '许可原文',
      body: all == null
          ? const Center(child: CircularProgressIndicator())
          : _body(context, all),
    );
  }

  Widget _body(BuildContext context, List<_PackageLicense> all) {
    final q = _query.trim().toLowerCase();
    final visible = q.isEmpty
        ? all
        : [
            for (final p in all)
              if (p.name.toLowerCase().contains(q)) p,
          ];
    final groups = <String, List<_PackageLicense>>{};
    for (final p in visible) {
      groups.putIfAbsent(_groupKey(p.name), () => []).add(p);
    }
    final keys = groups.keys.toList()
      ..sort(
        (a, b) => a == '#'
            ? 1
            : b == '#'
            ? -1
            : a.compareTo(b),
      );
    final pad = inkPagePadding(context);

    return Column(
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            pad.left,
            InkSpacing.s,
            pad.right,
            InkSpacing.xs,
          ),
          child: TextField(
            controller: _search,
            onChanged: (v) => setState(() => _query = v),
            decoration: const InputDecoration(
              isDense: true,
              hintText: '搜索组件名称',
              prefixIcon: Icon(AppIcons.search),
            ),
          ),
        ),
        Expanded(
          child: visible.isEmpty
              ? Center(child: Text('没有匹配的组件', style: context.tsSecondary))
              : ListView.builder(
                  padding: EdgeInsets.fromLTRB(
                    pad.left,
                    InkSpacing.xs,
                    pad.right,
                    pad.bottom,
                  ),
                  itemCount: keys.length,
                  itemBuilder: (context, i) {
                    final key = keys[i];
                    final list = groups[key]!;
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(
                            InkSpacing.xs,
                            InkSpacing.s,
                            InkSpacing.xs,
                            InkSpacing.xs,
                          ),
                          child: Text(key, style: context.tsCaption),
                        ),
                        InkCard(
                          padding: EdgeInsets.zero,
                          child: Column(
                            children: [
                              for (var j = 0; j < list.length; j++)
                                InkSettingTile(
                                  title: list[j].name,
                                  subtitle: '${list[j].entries.length} 份许可证',
                                  trailing: Icon(
                                    AppIcons.chevronRight,
                                    size: 18,
                                    color: context.ink.secondaryLabel,
                                  ),
                                  onTap: () => Navigator.push(
                                    context,
                                    InkPageRoute(
                                      builder: (_) =>
                                          _LicenseTextPage(pkg: list[j]),
                                    ),
                                  ),
                                  showDivider: j < list.length - 1,
                                ),
                            ],
                          ),
                        ),
                      ],
                    );
                  },
                ),
        ),
      ],
    );
  }
}

/// 单个组件的许可证文本页
class _LicenseTextPage extends StatelessWidget {
  const _LicenseTextPage({required this.pkg});

  final _PackageLicense pkg;

  @override
  Widget build(BuildContext context) {
    return InkPageScaffold(
      showBack: true,
      title: '许可原文',
      children: [
        InkCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: context.scheme.primary.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(InkRadius.control),
                    ),
                    child: Icon(
                      AppIcons.book,
                      size: 20,
                      color: context.scheme.primary,
                    ),
                  ),
                  const SizedBox(width: InkSpacing.m),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(pkg.name, style: context.tsBodyStrong),
                        const SizedBox(height: 2),
                        Text(
                          '${pkg.entries.length} 份许可证',
                          style: context.tsCaption,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              for (var i = 0; i < pkg.entries.length; i++) ...[
                const SizedBox(height: InkSpacing.m),
                Container(
                  height: InkStroke.hairline,
                  color: context.ink.hairline,
                ),
                const SizedBox(height: InkSpacing.m),
                for (final p in pkg.entries[i].paragraphs)
                  _LicenseParagraphView(paragraph: p),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _LicenseParagraphView extends StatelessWidget {
  const _LicenseParagraphView({required this.paragraph});

  final LicenseParagraph paragraph;

  @override
  Widget build(BuildContext context) {
    final centered = paragraph.indent == LicenseParagraph.centeredIndent;
    final indent = centered
        ? 0.0
        : paragraph.indent.clamp(0, 6).toDouble() * 16.0;
    return Padding(
      padding: EdgeInsets.only(left: indent, bottom: InkSpacing.s),
      child: SelectableText(
        paragraph.text,
        textAlign: centered ? TextAlign.center : TextAlign.start,
        style: centered
            ? context.tsBodyStrong.copyWith(height: 1.5)
            : context.tsSecondary.copyWith(height: 1.7),
      ),
    );
  }
}
