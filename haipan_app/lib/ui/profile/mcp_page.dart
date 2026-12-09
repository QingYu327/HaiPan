import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../debug/debug_bridge.dart';
import '../../theme/ink_tokens.dart';
import '../widgets/app_icons.dart';
import '../widgets/ink_notice.dart';
import '../widgets/ink_page.dart';

/// 局域网 MCP 服务：启停、连接信息、一键复制的 Agent 配置与能力说明。
class McpPage extends StatelessWidget {
  const McpPage({super.key});

  @override
  Widget build(BuildContext context) {
    return InkPageScaffold(
      showBack: true,
      title: 'MCP 服务',
      children: const [
        _IntroCard(),
        InkSectionHeader(title: '运行状态'),
        _StatusCard(),
        InkSectionHeader(title: 'Agent 配置'),
        _ConfigCard(),
        InkSectionHeader(title: '可用能力'),
        _CapabilityCard(),
        SizedBox(height: InkSpacing.xl),
      ],
    );
  }
}

class _IntroCard extends StatelessWidget {
  const _IntroCard();

  @override
  Widget build(BuildContext context) {
    return InkCard(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const InkIconBadge(icon: AppIcons.computer, tone: InkTone.info),
          const SizedBox(width: InkSpacing.l),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('把海畔交给本机 Agent 调试', style: context.tsBodyStrong),
                const SizedBox(height: InkSpacing.xs),
                Text(
                  '同一局域网内的 Agent 可读取状态、调整设置、切换页面、'
                  '截图与刷新数据。',
                  style: context.tsCaption.copyWith(
                    color: context.ink.secondaryLabel,
                    height: 1.55,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _StatusCard extends StatelessWidget {
  const _StatusCard();

  Future<void> _toggle(BuildContext context, bool on) async {
    try {
      if (on) {
        await DebugBridge.instance.start();
        if (context.mounted) showInkToast(context, 'MCP 服务已启动');
      } else {
        await DebugBridge.instance.stop();
      }
    } catch (e) {
      if (context.mounted) showInkToast(context, '启动失败：$e', error: true);
    }
  }

  Future<void> _copy(BuildContext context, String text, String name) async {
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (context.mounted) showInkToast(context, '$name已复制');
  }

  @override
  Widget build(BuildContext context) {
    final bridge = DebugBridge.instance;
    return AnimatedBuilder(
      animation: Listenable.merge([
        bridge.running,
        bridge.address,
        bridge.tokenValue,
        bridge.lastError,
      ]),
      builder: (context, _) {
        final running = bridge.running.value;
        return InkCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(child: Text('局域网服务', style: context.tsBodyStrong)),
                  InkTag(
                    text: running ? '运行中' : '已停止',
                    tone: running ? InkTone.success : InkTone.neutral,
                  ),
                  const SizedBox(width: InkSpacing.s),
                  Switch(value: running, onChanged: (v) => _toggle(context, v)),
                ],
              ),
              if (running) ...[
                const SizedBox(height: InkSpacing.l),
                _CopyField(
                  label: '服务地址',
                  value: bridge.address.value,
                  onCopy: () => _copy(context, bridge.address.value, '地址'),
                ),
                _CopyField(
                  label: '访问令牌（每次启动轮换）',
                  value: bridge.tokenValue.value,
                  onCopy: () => _copy(context, bridge.tokenValue.value, '令牌'),
                ),
              ],
              if (bridge.lastError.value.isNotEmpty) ...[
                const SizedBox(height: InkSpacing.m),
                InkBanner(
                  message: bridge.lastError.value,
                  tone: InkTone.danger,
                  icon: AppIcons.warning,
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _ConfigCard extends StatelessWidget {
  const _ConfigCard();

  String _config() {
    final bridge = DebugBridge.instance;
    if (!bridge.isRunning) return '';
    return const JsonEncoder.withIndent('  ').convert({
      'mcpServers': {
        'haipan-debug': {
          'type': 'http',
          'url': bridge.address.value,
          'headers': {'Authorization': 'Bearer ${bridge.tokenValue.value}'},
        },
      },
    });
  }

  Future<void> _copyConfig(BuildContext context) async {
    final text = _config();
    if (text.isEmpty) {
      showInkToast(context, '请先启动服务', error: true);
      return;
    }
    await Clipboard.setData(ClipboardData(text: text));
    if (context.mounted) {
      showInkToast(context, '配置已复制，粘贴到 MCP 设置即可');
    }
  }

  @override
  Widget build(BuildContext context) {
    final bridge = DebugBridge.instance;
    return AnimatedBuilder(
      animation: bridge.running,
      builder: (context, _) {
        final config = _config();
        return InkCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text('写入 MCP 客户端配置', style: context.tsBodyStrong),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: config.isEmpty
                        ? null
                        : () => _copyConfig(context),
                    icon: const Icon(AppIcons.copy, size: 18),
                    label: const Text('一键复制'),
                  ),
                ],
              ),
              const SizedBox(height: InkSpacing.m),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(InkSpacing.m),
                decoration: BoxDecoration(
                  color: context.ink.groupedBackground,
                  borderRadius: BorderRadius.circular(InkRadius.control),
                  border: Border.all(color: context.ink.hairline),
                ),
                child: SelectableText(
                  config.isEmpty ? '启动服务后生成配置。' : config,
                  style: context.tsCaption.copyWith(
                    fontFamily: 'monospace',
                    height: 1.55,
                    color: config.isEmpty
                        ? context.ink.secondaryLabel
                        : context.scheme.onSurface,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _CapabilityCard extends StatelessWidget {
  const _CapabilityCard();

  static const _tools = [
    ('app_state', '版本、设备、登录态、当前页面、设置与提醒'),
    ('app_logs', '最近日志（已脱敏，可按级别/模块过滤）'),
    ('app_settings_get', '完整设置快照'),
    ('app_settings_set', '修改主题、字号、提醒、背景等字段'),
    ('app_theme_presets', '内置主题列表与当前项'),
    ('app_navigate', '切换底部 Tab 或返回上一页'),
    ('app_screenshot', '截取当前画面（PNG）'),
    ('app_reminders', '通知权限、精确闹钟、待触发提醒'),
    ('app_refresh', '刷新教务数据（需 confirm）'),
  ];

  @override
  Widget build(BuildContext context) {
    final ink = context.ink;
    return InkCard(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          for (var i = 0; i < _tools.length; i++) ...[
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: InkSpacing.l,
                vertical: InkSpacing.m,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 118,
                    child: Text(
                      _tools[i].$1,
                      style: context.tsCaption.copyWith(
                        fontFamily: 'monospace',
                        color: context.scheme.primary,
                      ),
                    ),
                  ),
                  const SizedBox(width: InkSpacing.s),
                  Expanded(
                    child: Text(
                      _tools[i].$2,
                      style: context.tsCaption.copyWith(
                        color: ink.secondaryLabel,
                        height: 1.5,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (i != _tools.length - 1)
              Divider(
                height: 1,
                thickness: InkStroke.hairline,
                color: ink.hairline.withValues(alpha: 0.6),
              ),
          ],
          Padding(
            padding: const EdgeInsets.fromLTRB(
              InkSpacing.l,
              InkSpacing.s,
              InkSpacing.l,
              InkSpacing.l,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(AppIcons.shieldCheck, size: 16, color: ink.success),
                const SizedBox(width: InkSpacing.s),
                Expanded(
                  child: Text(
                    '边界：不能执行任意代码或 shell，不读取账号密码与 Cookie，'
                    '仅限局域网内访问，启动令牌每次轮换。',
                    style: context.tsCaption.copyWith(
                      color: ink.secondaryLabel,
                      height: 1.5,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _CopyField extends StatelessWidget {
  const _CopyField({
    required this.label,
    required this.value,
    required this.onCopy,
  });

  final String label;
  final String value;
  final VoidCallback onCopy;

  @override
  Widget build(BuildContext context) {
    final ink = context.ink;
    return Padding(
      padding: const EdgeInsets.only(bottom: InkSpacing.m),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            label,
            style: context.tsCaption.copyWith(color: ink.secondaryLabel),
          ),
          const SizedBox(height: InkSpacing.xs),
          // 值框与复制按钮同排、左对齐，标签单独占一行，
          // 避免令牌换行后整体视觉错位。
          Container(
            padding: const EdgeInsets.only(
              left: InkSpacing.m,
              right: InkSpacing.xs,
              top: InkSpacing.xs,
              bottom: InkSpacing.xs,
            ),
            decoration: BoxDecoration(
              color: ink.groupedBackground,
              borderRadius: BorderRadius.circular(InkRadius.control),
              border: Border.all(color: ink.hairline),
            ),
            child: Row(
              children: [
                Expanded(
                  child: SelectableText(
                    value,
                    maxLines: 1,
                    style: context.tsCaption.copyWith(
                      fontFamily: 'monospace',
                      height: 1.45,
                    ),
                  ),
                ),
                const SizedBox(width: InkSpacing.xs),
                IconButton(
                  onPressed: onCopy,
                  tooltip: '复制',
                  visualDensity: VisualDensity.compact,
                  iconSize: 18,
                  color: context.scheme.primary,
                  icon: const Icon(AppIcons.copy),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
