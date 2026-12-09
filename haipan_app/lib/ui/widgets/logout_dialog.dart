import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/session_provider.dart';
import 'ink_dialog.dart';

/// 主动退出：先确认退出，再让用户选择是否清除登录后产生的本地数据。
/// 默认「保留缓存」以支持游客离线浏览。
Future<void> confirmLogout(BuildContext context, WidgetRef ref) async {
  final confirmed = await showInkDialog(
    context,
    title: '退出登录',
    message: '确定要退出当前账号吗？',
    confirmText: '退出',
    danger: true,
  );
  if (!confirmed) return;
  if (!context.mounted) return;

  final clear = await showInkDialog(
    context,
    title: '清除本地数据？',
    message:
        '保留缓存时，退出后仍可用游客模式离线查看课表。\n\n'
        '是否同时清除登录后产生的全部本地数据？\n'
        '包括课表/成绩/考试缓存、桌面小组件、情侣配对、收藏教室、'
        '运行日志与自动登录凭据。',
    cancelText: '保留缓存',
    confirmText: '全部清除',
    danger: true,
  );
  await ref.read(sessionProvider.notifier).logout(clearCache: clear);
}
