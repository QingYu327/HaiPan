import 'package:flutter/material.dart';

import '../../api/usage_api.dart';
import '../../theme/ink_tokens.dart';
import '../widgets/app_icons.dart';
import '../widgets/ink_dialog.dart';
import '../widgets/ink_notice.dart';
import '../widgets/ink_page.dart';

/// 公告下发（仅管理员）：编辑一条全员公告，客户端下次启动时弹窗展示一次。
class NoticePage extends StatefulWidget {
  const NoticePage({super.key});

  @override
  State<NoticePage> createState() => _NoticePageState();
}

class _NoticePageState extends State<NoticePage> {
  final _text = TextEditingController();
  ({String text, int at})? _current;
  bool _loading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final n = await UsageTracker.fetchNotice(UsageTracker.ownerXh);
    if (!mounted) return;
    setState(() {
      _loading = false;
      _current = n;
      if (n != null) _text.text = n.text;
    });
  }

  Future<void> _publish() async {
    final text = _text.text.trim();
    if (text.isEmpty || _busy) return;
    final ok = await showInkDialog(
      context,
      title: '确认下发公告',
      message: '全体现有用户下次打开 App 时会看到这条公告。\n\n$text',
      cancelText: '再改改',
      confirmText: '下发',
      messageAlign: TextAlign.start,
      width: 300,
    );
    if (!ok || !mounted) return;
    setState(() => _busy = true);
    final r = await UsageTracker.publishNotice(text);
    if (!mounted) return;
    setState(() => _busy = false);
    if (!r.ok) {
      showInkToast(context, '下发失败：${r.error ?? '未知错误'}', error: true);
      return;
    }
    showInkToast(context, '公告已下发');
    await _load();
  }

  Future<void> _withdraw() async {
    if (_busy) return;
    final ok = await showInkDialog(
      context,
      title: '撤下公告',
      message: '撤下后，尚未看到公告的用户将不会再收到这次提醒。',
      cancelText: '取消',
      confirmText: '撤下',
      danger: true,
    );
    if (!ok || !mounted) return;
    setState(() => _busy = true);
    final r = await UsageTracker.publishNotice('');
    if (!mounted) return;
    setState(() => _busy = false);
    if (!r.ok) {
      showInkToast(context, '撤下失败：${r.error ?? '未知错误'}', error: true);
      return;
    }
    _text.clear();
    showInkToast(context, '公告已撤下');
    await _load();
  }

  String _fmt(int ms) {
    if (ms <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    String p(int v) => v.toString().padLeft(2, '0');
    return '${d.month}/${d.day} ${p(d.hour)}:${p(d.minute)}';
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final current = _current;
    return InkPageScaffold(
      showBack: true,
      title: '公告',
      children: [
        InkCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(AppIcons.notifications, size: 18, color: context.ink.info),
                  const SizedBox(width: InkSpacing.s),
                  Text('当前公告', style: context.tsBodyStrong),
                  const Spacer(),
                  if (current != null)
                    Text(_fmt(current.at), style: context.tsSecondary),
                ],
              ),
              const SizedBox(height: InkSpacing.s),
              if (_loading)
                Text('读取中…', style: context.tsSecondary)
              else if (current == null)
                Text('暂无公告', style: context.tsSecondary)
              else
                Text(
                  current.text,
                  style: context.tsCaption.copyWith(height: 1.6),
                ),
            ],
          ),
        ),
        const SizedBox(height: InkSpacing.l),
        InkCard(
          padding: const EdgeInsets.symmetric(
            horizontal: InkSpacing.m,
            vertical: InkSpacing.s,
          ),
          child: TextField(
            controller: _text,
            maxLines: 7,
            minLines: 5,
            maxLength: 500,
            enabled: !_busy,
            onChanged: (_) => setState(() {}),
            style: context.tsBody.copyWith(height: 1.6),
            decoration: const InputDecoration(
              border: InputBorder.none,
              hintText: '输入公告内容，例如：今晚 22:00 教务维护，课表可能拉取失败',
            ),
          ),
        ),
        const SizedBox(height: InkSpacing.l),
        Row(
          children: [
            OutlinedButton.icon(
              onPressed: _busy || current == null ? null : _withdraw,
              icon: const Icon(AppIcons.delete, size: 18),
              label: const Text('撤下公告'),
            ),
            const Spacer(),
            FilledButton.icon(
              onPressed: _busy || _text.text.trim().isEmpty ? null : _publish,
              icon: const Icon(AppIcons.upload, size: 18),
              label: Text(_busy ? '下发中…' : '下发公告'),
            ),
          ],
        ),
      ],
    );
  }
}
