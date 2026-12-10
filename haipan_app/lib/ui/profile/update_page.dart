import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/update_api.dart';
import '../../api/usage_api.dart';
import '../../providers/data_providers.dart';
import '../../theme/ink_tokens.dart';
import '../../util/app_log.dart';
import '../../util/error_text.dart';
import '../../util/update_downloader.dart';
import '../widgets/app_icons.dart';
import '../widgets/ink_notice.dart';
import '../widgets/ink_page.dart';

/// 检查更新独立页：显示更新日志，提供下载安装按钮；装机后自动清除安装包
class UpdatePage extends ConsumerStatefulWidget {
  const UpdatePage({super.key});

  @override
  ConsumerState<UpdatePage> createState() => _UpdatePageState();
}

class _UpdatePageState extends ConsumerState<UpdatePage> {
  bool _done = false;
  String? _error;
  UpdateCheckResult? _result;

  @override
  void initState() {
    super.initState();
    // 恢复上次未完成/已完成的下载状态（系统 DownloadManager 仍在后台跑）
    UpdateDownloader.instance.resume();
    _check();
  }

  Future<void> _check() async {
    // 更新黑名单用户：直接视为无更新
    try {
      final gates = await ref.read(featureGatesProvider.future);
      if (gates[UsageTracker.gateUpdateBlock] == true) {
        AppLog.d('更新', '当前学号被列入更新黑名单，屏蔽更新');
        if (mounted) {
          setState(() {
            _done = true;
            _result = null;
          });
        }
        return;
      }
    } catch (_) {
      // 门控查询失败不阻塞正常检查
    }
    final api = ref.read(updateApiProvider);
    try {
      final r = await api.checkLatest();
      if (!mounted) return;
      AppLog.d(
        '更新',
        r.hasUpdate
            ? '检查更新：发现新版 v${r.version}（当前 v$appVersionLabel）'
            : '检查更新：已是最新 v$appVersionLabel',
      );
      setState(() {
        _done = true;
        _result = r;
      });
      showInkToast(context, r.hasUpdate ? '发现新版本 v${r.version}' : '当前已是最新版本');
    } catch (e) {
      if (!mounted) return;
      AppLog.e('更新', '检查更新失败：${AppLog.brief(e)}');
      setState(() {
        _done = true;
        _error = friendlyErrorText(e, action: '检查更新');
      });
    }
  }

  Future<void> _download() async {
    final r = _result;
    if (r == null) return;
    final version = r.version;
    final downloadUrl = r.downloadUrl;
    if (downloadUrl.isEmpty) {
      showInkToast(context, '未找到 APK 下载链接', error: true);
      return;
    }
    AppLog.d('更新', '开始下载 v$version（按更新源给出的顺序回退）');
    InkNotice.showDownloadIsland(context);
    final urls = r.downloadUrls.isEmpty ? [downloadUrl] : r.downloadUrls;
    await UpdateDownloader.instance.start(version, urls, sha256: r.sha256);
  }

  /// 取消进行中的下载
  void _cancelDownload() {
    UpdateDownloader.instance.cancel();
  }

  Future<void> _install() async {
    final ok = await UpdateDownloader.instance.install();
    if (!ok && mounted) {
      showInkToast(context, '无法拉起安装器，请从通知栏点击更新包安装', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = context.scheme;
    final ink = context.ink;

    Widget content;

    if (!_done) {
      content = Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(strokeWidth: 2.5),
            const SizedBox(height: InkSpacing.m),
            Text('正在检查更新…', style: context.tsSecondary),
          ],
        ),
      );
    } else if (_error != null) {
      content = Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: InkSpacing.xxl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(AppIcons.cloudOff, size: 42, color: ink.secondaryLabel),
              const SizedBox(height: InkSpacing.m),
              Text('检查失败', style: context.tsBodyStrong),
              const SizedBox(height: InkSpacing.xs),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: context.tsCaption,
              ),
              const SizedBox(height: InkSpacing.l),
              FilledButton.tonalIcon(
                onPressed: _retry,
                icon: const Icon(AppIcons.refresh, size: 18),
                label: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    } else {
      final r = _result;
      if (r == null || r.version.isEmpty) {
        content = Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(AppIcons.success, size: 52, color: cs.primary),
              const SizedBox(height: InkSpacing.m),
              Text('当前已是最新版本', style: context.tsBodyStrong),
              const SizedBox(height: InkSpacing.xs),
              Text('v$appVersionLabel', style: context.tsSecondary),
            ],
          ),
        );
      } else if (r.isCurrent) {
        content = _VersionNotes(
          icon: AppIcons.success,
          iconTone: InkTone.success,
          title: '当前已是最新版本',
          versionText: 'v$appVersionLabel',
          notes: r.notes,
          // 已是最新版本时不再提供任何下载入口，按钮置灰不可点
          action: _CardAction(
            icon: AppIcons.check,
            label: '已是最新版本',
            onTap: null,
          ),
        );
      } else {
        final version = r.version;
        final notes = r.notes;
        final downloadUrl = r.downloadUrl;
        content = _VersionNotes(
          icon: AppIcons.update,
          iconTone: InkTone.info,
          title: '发现新版本',
          versionText: 'v$version',
          notes: notes,
          action: _downloadAction(context, downloadUrl),
        );
      }
    }

    return InkPageScaffold(showBack: true, title: '检查更新', body: content);
  }

  /// 按钮/进度放在更新日志最后，随内容一起滚动，不做固定底栏。
  Widget _downloadAction(
    BuildContext context,
    String downloadUrl, {
    String idleLabel = '下载并安装',
  }) {
    return ValueListenableBuilder<UpdateDownloadState>(
      valueListenable: UpdateDownloader.instance.state,
      builder: (context, st, _) {
        if (st.active) {
          // 页面重建（如从后台回来）时确保顶部灵动岛仍在
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (context.mounted) InkNotice.showDownloadIsland(context);
          });
          final scheme = Theme.of(context).colorScheme;
          final pct = (st.progress.clamp(0.0, 1.0) * 100).round();
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: 16,
                child: _WaveProgressBar(
                  progress: st.progress,
                  color: scheme.primary,
                ),
              ),
              const SizedBox(height: InkSpacing.s),
              Row(
                children: [
                  Text(
                    '正在下载',
                    style: context.tsBodyStrong.copyWith(
                      color: scheme.primary,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    '$pct%',
                    style: context.tsBodyStrong.copyWith(
                      color: scheme.primary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: InkSpacing.m),
              _CardAction(
                icon: AppIcons.close,
                label: '取消下载',
                onTap: _cancelDownload,
                secondary: true,
              ),
            ],
          );
        }
        if (st.status == UpdateDownloadStatus.success) {
          return _CardAction(
            icon: AppIcons.download,
            label: '立即安装',
            onTap: _install,
          );
        }
        final failed = st.status == UpdateDownloadStatus.failed;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (failed) ...[
              Text(
                '下载失败：${st.error ?? '请检查网络后重试'}',
                style: context.tsCaption.copyWith(
                  color: inkToneColor(context, InkTone.danger),
                ),
              ),
              const SizedBox(height: InkSpacing.s),
            ],
            _CardAction(
              icon: AppIcons.download,
              label: failed ? '重新下载' : idleLabel,
              onTap: downloadUrl.isEmpty ? null : _download,
            ),
          ],
        );
      },
    );
  }

  void _retry() {
    setState(() {
      _done = false;
      _error = null;
      _result = null;
    });
    _check();
  }
}

/// 版本信息 + 更新日志卡
class _VersionNotes extends StatelessWidget {
  const _VersionNotes({
    required this.icon,
    required this.iconTone,
    required this.title,
    required this.versionText,
    required this.notes,
    this.action,
  });

  final IconData icon;
  final InkTone iconTone;
  final String title;
  final String versionText;
  final String notes;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.only(top: InkSpacing.s, bottom: InkSpacing.xl),
      children: [
        InkCard(
          child: Row(
            children: [
              InkIconBadge(icon: icon, tone: iconTone),
              const SizedBox(width: InkSpacing.l),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: context.tsBodyStrong),
                    const SizedBox(height: 3),
                    Text(versionText, style: context.tsSecondary),
                  ],
                ),
              ),
            ],
          ),
        ),
        if (notes.isNotEmpty) ...[
          const InkSectionHeader(title: '更新日志'),
          InkCard(child: _ReleaseNotes(notes: notes)),
        ],
        if (action != null) ...[const SizedBox(height: InkSpacing.l), action!],
      ],
    );
  }
}

/// 圆角卡片式操作按钮：整块可点，主操作实底、次操作浅底
class _CardAction extends StatelessWidget {
  const _CardAction({
    required this.icon,
    required this.label,
    required this.onTap,
    this.secondary = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool secondary;

  @override
  Widget build(BuildContext context) {
    final cs = context.scheme;
    final enabled = onTap != null;
    final fg = secondary ? cs.onSurface : cs.onPrimary;
    final bg = secondary
        ? cs.surfaceContainerHighest
        : cs.primary.withValues(alpha: enabled ? 1 : 0.5);
    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(InkRadius.card),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: SizedBox(
          height: 54,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 20, color: fg),
              const SizedBox(width: InkSpacing.s),
              Text(
                label,
                style: context.tsBodyStrong.copyWith(color: fg),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 轻量 Markdown 渲染：标题 / 列表 / 引用 / 代码块 / 行内加粗与代码，
/// 不引入额外依赖，风格跟随水墨主题。
class _ReleaseNotes extends StatelessWidget {
  const _ReleaseNotes({required this.notes});

  final String notes;

  @override
  Widget build(BuildContext context) {
    final base = context.tsCaption.copyWith(height: 1.65);
    final blocks = <Widget>[];
    final code = <String>[];
    var inCode = false;

    void flushCode() {
      if (code.isEmpty) return;
      blocks.add(
        Container(
          width: double.infinity,
          margin: const EdgeInsets.only(bottom: InkSpacing.s),
          padding: const EdgeInsets.all(InkSpacing.m),
          decoration: BoxDecoration(
            color: context.ink.cardFill,
            borderRadius: BorderRadius.circular(InkRadius.control),
            border: Border.all(color: context.ink.hairline),
          ),
          child: Text(
            code.join('\n'),
            style: base.copyWith(
              fontFamily: 'monospace',
              height: 1.5,
              color: context.ink.secondaryLabel,
            ),
          ),
        ),
      );
      code.clear();
    }

    for (final raw in notes.split('\n')) {
      final line = raw.trimRight();
      if (line.trimLeft().startsWith('```')) {
        if (inCode) {
          inCode = false;
          flushCode();
        } else {
          inCode = true;
        }
        continue;
      }
      if (inCode) {
        code.add(line);
        continue;
      }
      final text = line.trim();
      if (text.isEmpty) {
        if (blocks.isNotEmpty) {
          blocks.add(const SizedBox(height: InkSpacing.s));
        }
        continue;
      }
      // 发布说明支持 Markdown 图片与常见 HTML <img>：GitHub Release 里
      // 拖入的截图会以这两种形式出现。
      final image =
          RegExp(r'^!\[([^\]]*)\]\((\S+?)(?:\s+"[^"]*")?\)$')
              .firstMatch(text) ??
          RegExp(
            r'<img[^>]*\ssrc="([^"]+)"[^>]*>',
            caseSensitive: false,
          ).firstMatch(text);
      if (image != null) {
        final url = image.groupCount >= 2 ? image.group(2)! : image.group(1)!;
        if (url.startsWith('http')) {
          blocks.add(_NoteImage(url: url));
          continue;
        }
      }
      if (RegExp(r'^-{3,}$').hasMatch(text)) {
        blocks.add(
          Padding(
            padding: const EdgeInsets.symmetric(vertical: InkSpacing.s),
            child: Divider(height: 1, color: context.ink.hairline),
          ),
        );
        continue;
      }
      final heading = RegExp(r'^(#{1,6})\s+(.*)$').firstMatch(text);
      if (heading != null) {
        final level = heading.group(1)!.length;
        blocks.add(
          Padding(
            padding: EdgeInsets.only(
              top: blocks.isEmpty ? 0 : InkSpacing.s,
              bottom: 4,
            ),
            child: _inline(
              context,
              heading.group(2)!,
              context.tsBodyStrong.copyWith(fontSize: level <= 2 ? 17 : 15),
              base,
            ),
          ),
        );
        continue;
      }
      final bullet = RegExp(r'^([-*+])\s+(.*)$').firstMatch(text);
      if (bullet != null) {
        blocks.add(
          _NoteRow(
            marker: '•',
            child: _inline(context, bullet.group(2)!, base, base),
          ),
        );
        continue;
      }
      final number = RegExp(r'^(\d+)[.)]\s+(.*)$').firstMatch(text);
      if (number != null) {
        blocks.add(
          _NoteRow(
            marker: '${number.group(1)}.',
            child: _inline(context, number.group(2)!, base, base),
          ),
        );
        continue;
      }
      if (text.startsWith('>')) {
        blocks.add(
          Container(
            margin: const EdgeInsets.symmetric(vertical: 4),
            padding: const EdgeInsets.fromLTRB(
              InkSpacing.m,
              InkSpacing.s,
              InkSpacing.m,
              InkSpacing.s,
            ),
            decoration: BoxDecoration(
              color: context.ink.cardFill,
              border: Border(
                left: BorderSide(color: context.scheme.primary, width: 2.5),
              ),
              borderRadius: BorderRadius.circular(InkRadius.control),
            ),
            child: _inline(
              context,
              text.replaceFirst(RegExp(r'^>\s?'), ''),
              base.copyWith(color: context.ink.secondaryLabel),
              base,
            ),
          ),
        );
        continue;
      }
      blocks.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: _inline(context, text, base, base),
        ),
      );
    }
    flushCode();

    return SelectionArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: blocks,
      ),
    );
  }

  /// 行内样式：**加粗**、`代码`、[链接](url)（链接仅显示文字，点击交给系统浏览器有风险，故不跳转）。
  Widget _inline(
    BuildContext context,
    String text,
    TextStyle style,
    TextStyle base,
  ) {
    final spans = <InlineSpan>[];
    final pattern = RegExp(r'(\*\*[^*]+\*\*|`[^`]+`|\[[^\]]+\]\([^)]+\))');
    var index = 0;
    for (final m in pattern.allMatches(text)) {
      if (m.start > index) {
        spans.add(TextSpan(text: text.substring(index, m.start)));
      }
      final token = m.group(0)!;
      if (token.startsWith('**')) {
        spans.add(
          TextSpan(
            text: token.substring(2, token.length - 2),
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
        );
      } else if (token.startsWith('`')) {
        spans.add(
          TextSpan(
            text: token.substring(1, token.length - 1),
            style: base.copyWith(
              fontFamily: 'monospace',
              color: context.ink.secondaryLabel,
            ),
          ),
        );
      } else {
        final label = RegExp(r'^\[([^\]]+)\]').firstMatch(token)?.group(1);
        spans.add(
          TextSpan(
            text: label ?? token,
            style: TextStyle(color: context.scheme.primary),
          ),
        );
      }
      index = m.end;
    }
    if (index < text.length) {
      spans.add(TextSpan(text: text.substring(index)));
    }
    return Text.rich(TextSpan(style: style, children: spans));
  }
}

/// 发布说明里的图片：按卡片宽度铺满，加载中给固定占位，失败不撑破布局。
class _NoteImage extends StatelessWidget {
  const _NoteImage({required this.url});

  final String url;

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.sizeOf(context).height;
    return Padding(
      padding: const EdgeInsets.only(bottom: InkSpacing.m),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(InkRadius.control),
        child: Image.network(
          url,
          width: double.infinity,
          fit: BoxFit.fitWidth,
          loadingBuilder: (context, child, progress) {
            if (progress == null) return child;
            return Container(
              height: (height * 0.18).clamp(80.0, 180.0).toDouble(),
              color: context.ink.groupedBackground,
              alignment: Alignment.center,
              child: const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            );
          },
          errorBuilder: (context, error, stack) => Container(
            height: 88,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: context.ink.groupedBackground,
              borderRadius: BorderRadius.circular(InkRadius.control),
            ),
            child: Icon(
              AppIcons.cloudOff,
              size: 22,
              color: context.ink.secondaryLabel,
            ),
          ),
        ),
      ),
    );
  }
}

class _NoteRow extends StatelessWidget {
  const _NoteRow({required this.marker, required this.child});

  final String marker;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 18,
            child: Text(
              marker,
              style: context.tsCaption.copyWith(height: 1.65),
            ),
          ),
          Expanded(child: child),
        ],
      ),
    );
  }
}

/// 波浪进度条：随下载进度从左向右填充，浪线缓慢流动
class _WaveProgressBar extends StatefulWidget {
  final double progress; // 0..1
  final Color color;
  const _WaveProgressBar({required this.progress, required this.color});

  @override
  State<_WaveProgressBar> createState() => _WaveProgressBarState();
}

class _WaveProgressBarState extends State<_WaveProgressBar>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1500),
  )..repeat();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (_, _) => CustomPaint(
        size: const Size(double.infinity, 16),
        painter: _WavePainter(
          progress: widget.progress.clamp(0.0, 1.0).toDouble(),
          phase: _ctrl.value * 40,
          color: widget.color,
        ),
      ),
    );
  }
}

class _WavePainter extends CustomPainter {
  final double progress;
  final double phase;
  final Color color;

  _WavePainter({
    required this.progress,
    required this.phase,
    required this.color,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final mid = h / 2;
    final rect = RRect.fromRectAndRadius(
      Rect.fromLTWH(0, 0, w, h),
      Radius.circular(h / 2),
    );
    canvas.save();
    canvas.clipRRect(rect);
    final fill = w * progress;
    if (fill <= 0) {
      canvas.restore();
      return;
    }
    // 波浪填充（半透明）
    final wavePaint = Paint()..color = color.withValues(alpha: 0.32);
    final fillPath = Path()
      ..moveTo(0, h)
      ..lineTo(0, mid);
    for (double x = 0; x <= fill; x += 2) {
      fillPath.lineTo(x, mid + 3.2 * math.sin((x - phase) * 0.12));
    }
    fillPath
      ..lineTo(fill, h)
      ..close();
    canvas.drawPath(fillPath, wavePaint);
    // 顶部浪线（实色）
    final linePaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.2
      ..strokeCap = StrokeCap.round;
    final linePath = Path();
    var first = true;
    for (double x = 0; x <= fill; x += 3) {
      final y = mid + 3.0 * math.sin((x - phase) * 0.12);
      if (first) {
        linePath.moveTo(x, y);
        first = false;
      } else {
        linePath.lineTo(x, y);
      }
    }
    canvas.drawPath(linePath, linePaint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_WavePainter old) =>
      old.progress != progress || old.phase != phase;
}
