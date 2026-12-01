import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../util/app_log.dart';
import '../../util/lesson_notifier.dart';
import 'ink_dialog.dart';
import 'ink_notice.dart';

/// 首次启动权限引导是否已弹过（跳过也算，避免每次启动打扰）。
const String _kPrompted = 'settings_perm_prompted';

Future<bool> permissionPrompted() async {
  final p = await SharedPreferences.getInstance();
  return p.getBool(_kPrompted) ?? false;
}

Future<void> markPermissionPrompted() async {
  final p = await SharedPreferences.getInstance();
  await p.setBool(_kPrompted, true);
}

/// 权限引导：**逐项授权**。
///
/// 国产 ROM 上连续拉起多个系统页面会互相打断（后一个把前一个顶掉，甚至直接
/// 回到 App），所以改成一次只弹一个：授权完成并返回 App 后，再问下一项。
/// 顺序：通知 → 精确闹钟 → 电池优化 →（MIUI）自启动。
Future<void> showPermissionPrompt(BuildContext context) async {
  final go = await showInkDialog(
    context,
    title: '开启必要权限',
    message: '为了准点提醒上课与考试，需要以下授权：\n'
        '· 通知：显示提醒\n'
        '· 精确闹钟：到点准时触发\n'
        '· 电池优化白名单：后台不被系统拦截\n\n'
        '会一项一项来：完成当前授权并返回 App 后，再继续下一项。'
        '也可以稍后在「设置 → 权限与后台运行」中重新授权。',
    cancelText: '稍后',
    confirmText: '开始授权',
  );
  await markPermissionPrompted();
  if (!go || !context.mounted) return;
  final sw = Stopwatch()..start();

  final result = <String, bool>{};

  // 1) 通知
  var st = await LessonNotifier.status();
  if (!context.mounted) return;
  if (st.enabled) {
    result['notifications'] = true;
  } else {
    final open = await showInkDialog(
      context,
      title: '第 1 步 · 通知',
      message: '上课/考试提醒通过系统通知展示，关闭后将收不到任何提醒。',
      cancelText: '跳过',
      confirmText: '去开启',
    );
    if (open) {
      await LessonNotifier.requestPerm();
      // 系统权限弹窗没有回调，这里轮询到用户做出选择
      result['notifications'] = await _poll(
        () async => (await LessonNotifier.status()).enabled,
        timeout: const Duration(seconds: 30),
      );
    }
    if (!context.mounted) return;
  }

  // 2) 精确闹钟
  st = await LessonNotifier.status();
  if (!context.mounted) return;
  if (st.exact) {
    result['exact'] = true;
  } else {
    final open = await showInkDialog(
      context,
      title: '第 2 步 · 精确闹钟',
      message: '未授予时，系统会把提醒延后到省电窗口，可能错过上课时间。',
      cancelText: '跳过',
      confirmText: '去授权',
    );
    if (open) {
      await LessonNotifier.requestExactAlarm();
      await _awaitReturn();
      if (!context.mounted) return;
      result['exact'] = await _poll(
        () async => (await LessonNotifier.status()).exact,
        timeout: const Duration(seconds: 8),
      );
    }
  }

  // 3) 电池优化白名单
  st = await LessonNotifier.status();
  if (!context.mounted) return;
  if (!st.batteryRestricted) {
    result['battery'] = true;
  } else {
    final open = await showInkDialog(
      context,
      title: '第 3 步 · 电池优化',
      message: '把「海畔」加入电池优化白名单，切到后台后提醒才不会被系统冻结。',
      cancelText: '跳过',
      confirmText: '去设置',
    );
    if (open) {
      final opened = await LessonNotifier.requestBatteryOpt();
      if (!opened && context.mounted) {
        // 系统页面没打开时不能假装进行中，直接给出可照做的路径
        showInkToast(
          context,
          '没能打开系统页面：请到「设置 → 省电与电池 → 应用省电策略」把「海畔」设为「无限制」',
          error: true,
        );
      }
      await _awaitReturn();
      if (!context.mounted) return;
      result['battery'] = await _poll(
        () async => !(await LessonNotifier.status()).batteryRestricted,
        timeout: const Duration(seconds: 8),
      );
    }
  }

  // 4) 自启动（仅 MIUI 有稳定的独立入口）
  if (await LessonNotifier.autoStartSupported() && context.mounted) {
    final open = await showInkDialog(
      context,
      title: '第 4 步 · 自启动',
      message: '小米/红米需要在「自启动」里允许「海畔」，否则清理后台后提醒会失效。',
      cancelText: '跳过',
      confirmText: '去设置',
    );
    if (open) {
      await LessonNotifier.openAutoStart();
      await _awaitReturn();
    }
  }

  if (!context.mounted) return;
  final missing = [
    if (result['notifications'] == false) '通知',
    if (result['exact'] == false) '精确闹钟',
    if (result['battery'] == false) '电池优化',
  ];
  AppLog.d('权限', '分步授权结果 $result');
  AppLog.feature(
    '权限引导',
    ok: missing.isEmpty,
    ms: sw.elapsedMilliseconds,
    detail: missing.isEmpty ? '全部就绪' : '缺 ${missing.join('/')}',
  );
  showInkToast(
    context,
    missing.isEmpty
        ? '权限已就绪，提醒可以准点触发'
        : '未开启：${missing.join('、')}，可稍后在设置中重新授权',
    error: missing.isNotEmpty,
  );
}

/// 轮询直到条件成立或超时（系统设置页没有返回值，只能回读状态）
Future<bool> _poll(
  Future<bool> Function() test, {
  required Duration timeout,
}) async {
  final end = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(end)) {
    try {
      if (await test()) return true;
    } catch (_) {
      // 原生通道不可用时按未授权处理
    }
    await Future<void>.delayed(const Duration(milliseconds: 600));
  }
  return false;
}

/// 等待从系统设置页回到 App：离开过才等恢复；2 秒内没离开说明页面没打开。
Future<void> _awaitReturn({Duration maxWait = const Duration(minutes: 3)}) async {
  final done = Completer<void>();
  var paused = false;
  final listener = AppLifecycleListener(
    onPause: () => paused = true,
    onResume: () {
      if (paused && !done.isCompleted) done.complete();
    },
  );
  final hard = Timer(maxWait, () {
    if (!done.isCompleted) done.complete();
  });
  final soft = Timer(const Duration(seconds: 2), () {
    if (!paused && !done.isCompleted) done.complete();
  });
  await done.future;
  hard.cancel();
  soft.cancel();
  listener.dispose();
  // 回前台后给系统一点时间落盘权限状态
  await Future<void>.delayed(const Duration(milliseconds: 400));
}
