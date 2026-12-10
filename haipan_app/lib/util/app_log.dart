import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 轻量应用日志：区分模块/页面(tag)，支持按保留天数自动清理。
/// 内存最新在前 + 写入应用私有目录 app.log；捕获 Flutter/平台/未捕获异常。
class AppLog {
  AppLog._();

  static const int _max = 2000;
  static const String _retKey = 'log_retention_days';

  /// 保留天数（默认 7 天），超过的日志自动清理
  static int retentionDays = 7;

  // 最新在前（_entries[0] 最新）
  static final List<String> _entries = [];
  static File? _file;

  /// 初始化完成前禁止落盘，避免用仅含启动日志的短列表覆盖历史日志
  static bool _ready = false;
  static bool _dirty = false;

  /// 串行写入队列：并发写会让旧内容覆盖新内容
  static Future<void> _writes = Future<void>.value();

  /// 学号等长数字串脱敏：保留前 2 后 2，中间用 * 代替。
  /// 日志、导出、界面展示统一走这里，避免任何学号以明文落盘或外发。
  static String mask(String text) {
    if (text.isEmpty) return text;
    return text.replaceAllMapped(RegExp(r'(?<!\d)(\d{6,20})(?!\d)'), (m) {
      final s = m.group(1)!;
      if (s.length <= 4) return s;
      return '${s.substring(0, 2)}${'*' * (s.length - 4)}'
          '${s.substring(s.length - 2)}';
    });
  }

  /// 只脱敏正文，保留 `时间 [级别] [模块]` 前缀（时间里的微秒不能被误伤）
  static String _maskLine(String line) {
    final m = RegExp(r'^(\S+\s+\[[DWE]\]\s+\[[^\]]*\]\s*)([\s\S]*)$')
        .firstMatch(line);
    if (m == null) return mask(line);
    return '${m.group(1)}${mask(m.group(2) ?? '')}';
  }

  /// 在 runApp 前调用；读取保留天数、加载历史日志、捕获异常。
  static Future<void> init() async {
    try {
      final dir = await getApplicationSupportDirectory();
      final file = File('${dir.path}/app.log');
      if (file.existsSync()) {
        final s = await file.readAsString();
        if (s.isNotEmpty) {
          // 旧版本日志里可能已有明文，读取时统一脱敏一次
          _entries.addAll(
            s.split('\n').where((l) => l.trim().isNotEmpty).map(_maskLine),
          );
        }
      }
      _file = file;
    } catch (_) {
      // 目录不可用时仅保留内存日志
    }
    try {
      final p = await SharedPreferences.getInstance();
      retentionDays = p.getInt(_retKey) ?? 7;
    } catch (_) {}
    _prune();
    _ready = true;
    await _persist();

    FlutterError.onError = (details) {
      // details.context 会带上「出错控件 + 源码位置」，否则溢出日志只有
      // 一句「overflowed by N pixels」，根本定位不到页面。
      final ctx = details.context?.toDescription();
      e(
        'Flutter',
        '${details.exception}${ctx == null ? '' : '\n$ctx'}'
            '\n${details.stack ?? ''}',
      );
      FlutterError.presentError(details);
    };
    PlatformDispatcher.instance.onError = (err, st) {
      e('Platform', '$err\n$st');
      return true;
    };
  }

  static void d(String tag, String msg) => _add('D', tag, msg);
  static void w(String tag, String msg) => _add('W', tag, msg);
  static void e(String tag, String msg) => _add('E', tag, msg);

  /// 把异常压成一行可上报的摘要：DioException 只留「状态/类型 + 方法 + 路径」，
  /// 其余异常去掉换行并限长。云端日志用它，完整异常仍保留在本地日志。
  static String brief(Object error) {
    if (error is DioException) {
      final code = error.response?.statusCode;
      final state = code != null ? 'HTTP $code' : error.type.name;
      final opt = error.requestOptions;
      return '$state ${opt.method} ${opt.path}';
    }
    final text = '$error'.replaceAll(RegExp(r'\s+'), ' ').trim();
    return text.length <= 160 ? text : '${text.substring(0, 160)}…';
  }

  /// 功能埋点：只记关键功能的成功/失败与耗时，不记点击、翻页等流水。
  /// 成功走 D 级，失败走 W 级。
  static void feature(
    String name, {
    required bool ok,
    int? ms,
    String? detail,
  }) {
    final cost = ms == null ? '' : '（${ms}ms）';
    final extra = (detail == null || detail.trim().isEmpty)
        ? ''
        : ' · ${detail.trim()}';
    if (ok) {
      d('功能', '$name 完成$cost$extra');
    } else {
      w('功能', '$name 失败$cost$extra');
    }
  }

  /// W/E 级日志回调（故障上报用）。只传已脱敏的正文，回调内不得再写日志，
  /// 否则会形成「记录 → 上报 → 再记录」的递归。
  static void Function(String level, String tag, String msg)? onRecord;

  static void _add(String lvl, String tag, String msg) {
    final now = DateTime.now().toLocal();
    // 落盘前统一脱敏：任何调用方即使传入学号，也不会以明文写入日志
    final body = mask(msg);
    _entries.insert(0, '${now.toIso8601String()} [$lvl] [$tag] $body'.trim());
    _prune();
    _persist();
    if (lvl == 'E' || lvl == 'W') onRecord?.call(lvl, tag, body);
  }

  static DateTime _cutoff() =>
      DateTime.now().subtract(Duration(days: retentionDays));

  static void _prune() {
    _entries.removeWhere((l) {
      final t = DateTime.tryParse(l.split(' ').first);
      return t != null && t.isBefore(_cutoff());
    });
    if (_entries.length > _max) {
      _entries.removeRange(_max, _entries.length);
    }
  }

  static Future<void> _persist() async {
    if (!_ready) {
      _dirty = true;
      return;
    }
    final file = _file;
    if (file == null) return;
    _dirty = false;
    final text = _entries.isEmpty ? '' : '${_entries.join('\n')}\n';
    // 排队写入并等待前一次完成，避免并发截断历史日志
    _writes = _writes.then((_) async {
      try {
        await file.writeAsString(text, flush: true);
      } catch (_) {}
    });
    await _writes;
  }

  /// 立即把当前日志写入磁盘（退出登录、切后台前调用）
  static Future<void> flush() async {
    if (_dirty) await _persist();
    await _writes;
  }

  /// 设置日志保留天数并立即清理
  static Future<void> setRetention(int days) async {
    retentionDays = days < 1 ? 1 : days;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setInt(_retKey, retentionDays);
    } catch (_) {}
    final before = _entries.length;
    _prune();
    _persist();
    final removed = before - _entries.length;
    _add(
      'D',
      '日志',
      '保留天数 → $retentionDays 天${removed > 0 ? '（清理 $removed 条过期日志）' : ''}',
    );
  }

  /// 原始日志条目（最新在前），供页面解析为卡片展示
  static List<String> get entries => _entries;

  /// 导出反馈日志到应用私有目录，返回文件绝对路径（供 FileProvider 共享）。
  /// 导出内容仍是脱敏后的条目；[extraInfo] 为自动采集的机型/系统等信息，
  /// 写在文件头部，用户只需描述问题本身，不必再手填环境。
  static Future<String?> exportForFeedback({
    Map<String, String>? extraInfo,
  }) async {
    try {
      final dir = await getApplicationSupportDirectory();
      // 只保留最近一份导出，避免反复反馈堆积文件
      for (final f in dir.listSync()) {
        final name = f.path.split(Platform.pathSeparator).last;
        if (f is File && name.startsWith('haipan-feedback-')) {
          try {
            await f.delete();
          } catch (_) {}
        }
      }
      final now = DateTime.now();
      String two(int v) => v.toString().padLeft(2, '0');
      final name =
          'haipan-feedback-${now.year}${two(now.month)}${two(now.day)}'
          '-${two(now.hour)}${two(now.minute)}${two(now.second)}.txt';
      final file = File('${dir.path}/$name');
      final buf = StringBuffer()
        ..writeln('海畔 App 反馈日志')
        ..writeln('导出时间：${now.toIso8601String()}')
        ..writeln('日志条数：${_entries.length}');
      if (extraInfo != null && extraInfo.isNotEmpty) {
        buf
          ..writeln('--- 设备与环境（自动采集） ---')
          ..writeAll(extraInfo.entries.map((e) => '${e.key}：${e.value}\n'));
      }
      buf.writeln('---');
      // 内存里最新在前，落盘按时间正序便于阅读
      for (final line in _entries.reversed) {
        buf.writeln(line);
      }
      await file.writeAsString(buf.toString(), flush: true);
      return file.path;
    } catch (_) {
      return null;
    }
  }

  static Future<void> clear() async {
    _entries.clear();
    try {
      if (_file != null) await _file!.writeAsString('', flush: true);
    } catch (_) {}
    // 一并删除反馈导出的附件，避免「清除日志」后私有目录里仍残留
    try {
      final dir = await getApplicationSupportDirectory();
      for (final f in dir.listSync()) {
        final name = f.path.split(Platform.pathSeparator).last;
        if (f is File && name.startsWith('haipan-feedback-')) {
          try {
            await f.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }
}
