import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/electricity_api.dart';
import '../providers/data_providers.dart';
import '../providers/session_provider.dart';
import '../providers/settings_provider.dart';
import '../theme/theme_presets.dart';
import '../ui/widgets/ink_shell.dart';
import '../util/app_log.dart';
import '../util/build_info.dart';
import '../util/lesson_notifier.dart';

/// 局域网 MCP 调试桥：在设备上监听一个 HTTP 端口，把 App 的运行状态、
/// 设置修改、页面切换与截图暴露成 MCP 工具。
///
/// 安全边界：
/// - 仅调试 / 性能构建可用（release 直接拒绝启动）；
/// - 每次启动随机生成令牌，所有请求必须携带；
/// - 默认只读；会访问教务网络的刷新需显式 `confirm: true` 且必须已登录；
/// - 不暴露学号明文、登录凭据与本地文件路径。
class DebugBridge {
  DebugBridge._();

  static final DebugBridge instance = DebugBridge._();

  static const int defaultPort = 8790;

  /// 根帧边界：由 main.dart 的 MaterialApp.builder 挂载，截图工具从这里取图。
  static final GlobalKey frameKey = GlobalKey(debugLabel: 'debug-bridge-frame');

  ProviderContainer? _container;
  GlobalKey<NavigatorState>? _navKey;

  HttpServer? _server;
  int _port = defaultPort;
  String _token = '';
  int _calls = 0;
  DateTime? _startedAt;

  final ValueNotifier<bool> running = ValueNotifier<bool>(false);
  final ValueNotifier<String> address = ValueNotifier<String>('');
  final ValueNotifier<String> tokenValue = ValueNotifier<String>('');
  final ValueNotifier<int> callCount = ValueNotifier<int>(0);
  final ValueNotifier<String> lastError = ValueNotifier<String>('');

  /// 在 runApp 之后调用，绑定状态容器与根 Navigator。
  void attach({
    required ProviderContainer container,
    GlobalKey<NavigatorState>? navigatorKey,
  }) {
    _container = container;
    _navKey = navigatorKey;
  }

  bool get isRunning => _server != null;

  int get toolCount => _tools.length;

  Future<String> start({int port = defaultPort}) async {
    if (_server != null) return address.value;
    final c = _container;
    if (c == null) throw StateError('调试桥尚未挂载 App 容器');
    lastError.value = '';
    final server = await HttpServer.bind(InternetAddress.anyIPv4, port);
    _server = server;
    _port = server.port;
    _token = _newToken();
    _calls = 0;
    callCount.value = 0;
    _startedAt = DateTime.now();
    final ip = await _lanIp();
    address.value = 'http://$ip:$_port/mcp';
    tokenValue.value = _token;
    running.value = true;
    server.listen(
      _serve,
      onError: (Object e) {
        lastError.value = '监听异常：${_short(e)}';
        AppLog.w('调试桥', '监听异常：$e');
      },
    );
    AppLog.d('调试桥', '服务已启动 ${address.value}');
    // 令牌只留在内存与调试日志里，方便本机 Agent 取用；正式包同样可用，令牌在页面展示。
    if (kDebugMode) debugPrint('[DebugBridge] ${address.value} token=$_token');
    return address.value;
  }

  Future<void> stop() async {
    final server = _server;
    _server = null;
    running.value = false;
    address.value = '';
    tokenValue.value = '';
    _startedAt = null;
    if (server != null) {
      await server.close(force: true);
      AppLog.d('调试桥', '服务已停止');
    }
  }

  // ---------------------------------------------------------------- 传输层

  Future<void> _serve(HttpRequest req) async {
    final res = req.response;
    res.headers.set('Content-Type', 'application/json; charset=utf-8');
    res.headers.set('Cache-Control', 'no-store');
    res.headers.set('Access-Control-Allow-Origin', '*');
    res.headers.set(
      'Access-Control-Allow-Headers',
      'Content-Type, Authorization, X-Debug-Token',
    );
    res.headers.set('Access-Control-Allow-Methods', 'POST, DELETE, OPTIONS');
    try {
      if (req.method == 'OPTIONS') {
        res.statusCode = 204;
        await res.close();
        return;
      }
      if (req.uri.path != '/mcp' && req.uri.path != '/mcp/') {
        res.statusCode = 404;
        res.write(jsonEncode({'error': 'not found'}));
        await res.close();
        return;
      }
      if (!_authorized(req)) {
        res.statusCode = 401;
        res.write(
          jsonEncode({
            'jsonrpc': '2.0',
            'id': null,
            'error': {'code': -32001, 'message': 'unauthorized'},
          }),
        );
        await res.close();
        return;
      }
      if (req.method == 'DELETE') {
        res.statusCode = 204;
        await res.close();
        return;
      }
      if (req.method != 'POST') {
        res.statusCode = 405;
        res.headers.set('Allow', 'POST, DELETE, OPTIONS');
        await res.close();
        return;
      }
      final raw = await _readBody(req);
      dynamic msg;
      try {
        msg = jsonDecode(raw);
      } catch (_) {
        res.statusCode = 400;
        res.write(
          jsonEncode({
            'jsonrpc': '2.0',
            'id': null,
            'error': {'code': -32700, 'message': 'parse error'},
          }),
        );
        await res.close();
        return;
      }
      if (msg is List) {
        final out = <Map<String, dynamic>>[];
        for (final item in msg) {
          final r = await _handleMessage(item);
          if (r != null) out.add(r);
        }
        if (out.isEmpty) {
          res.statusCode = 202;
        } else {
          _writeMessage(req, res, out);
        }
        await res.close();
        return;
      }
      final r = await _handleMessage(msg);
      if (r == null) {
        res.statusCode = 202;
      } else {
        _writeMessage(req, res, r);
      }
      await res.close();
    } catch (e) {
      AppLog.w('调试桥', '请求处理失败：$e');
      try {
        res.statusCode = 500;
        res.write(
          jsonEncode({
            'jsonrpc': '2.0',
            'id': null,
            'error': {'code': -32603, 'message': _short(e)},
          }),
        );
        await res.close();
      } catch (_) {}
    }
  }

  /// 客户端只接受 SSE 时按单条 SSE 事件回包，其余情况回 JSON。
  void _writeMessage(HttpRequest req, HttpResponse res, Object body) {
    final accept = (req.headers.value(HttpHeaders.acceptHeader) ?? '')
        .toLowerCase();
    final sseOnly =
        accept.contains('text/event-stream') &&
        !accept.contains('application/json');
    if (sseOnly) {
      res.headers.set('Content-Type', 'text/event-stream; charset=utf-8');
      res.write('event: message\ndata: ${jsonEncode(body)}\n\n');
    } else {
      res.write(jsonEncode(body));
    }
  }

  Future<String> _readBody(HttpRequest req) async {
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in req) {
      bytes.add(chunk);
      if (bytes.length > 4 * 1024 * 1024) {
        throw const FormatException('request body too large');
      }
    }
    return utf8.decode(bytes.takeBytes(), allowMalformed: true);
  }

  bool _authorized(HttpRequest req) {
    final auth = req.headers.value(HttpHeaders.authorizationHeader) ?? '';
    final bearer = auth.toLowerCase().startsWith('bearer ')
        ? auth.substring(7).trim()
        : '';
    final x = req.headers.value('x-debug-token') ?? '';
    final q = req.uri.queryParameters['token'] ?? '';
    return _secureEq(bearer, _token) ||
        _secureEq(x, _token) ||
        _secureEq(q, _token);
  }

  static bool _secureEq(String a, String b) {
    if (a.isEmpty || b.isEmpty || a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  Future<Map<String, dynamic>?> _handleMessage(dynamic raw) async {
    if (raw is! Map) {
      return _rpcError(null, -32600, 'invalid request');
    }
    final msg = Map<String, dynamic>.from(raw);
    final id = msg['id'];
    final isNotification = !msg.containsKey('id');
    final method = msg['method'];
    if (method is! String) {
      return isNotification ? null : _rpcError(id, -32600, 'invalid request');
    }
    final params = msg['params'];
    try {
      final result = await _dispatch(
        method,
        params is Map ? Map<String, dynamic>.from(params) : const {},
      );
      if (isNotification) return null;
      return {'jsonrpc': '2.0', 'id': id, 'result': result};
    } on _RpcException catch (e) {
      if (isNotification) return null;
      return _rpcError(id, e.code, e.message);
    } catch (e) {
      AppLog.w('调试桥', '$method 失败：$e');
      if (isNotification) return null;
      return _rpcError(id, -32603, _short(e));
    }
  }

  Future<Object?> _dispatch(String method, Map<String, dynamic> params) async {
    switch (method) {
      case 'initialize':
        return _initialize(params);
      case 'ping':
        return <String, Object?>{};
      case 'tools/list':
        return {'tools': _tools};
      case 'tools/call':
        return _callTool(params);
      case 'resources/list':
        return {'resources': <Object?>[]};
      case 'prompts/list':
        return {'prompts': <Object?>[]};
      default:
        throw _RpcException(-32601, 'method not found: $method');
    }
  }

  Map<String, Object?> _initialize(Map<String, dynamic> params) {
    const supported = {'2024-11-05', '2025-03-26', '2025-06-18', '2025-11-25'};
    final asked = params['protocolVersion'];
    return {
      'protocolVersion': asked is String && supported.contains(asked)
          ? asked
          : '2025-06-18',
      'capabilities': {
        'tools': {'listChanged': false},
      },
      'serverInfo': {
        'name': 'haipan-debug',
        'title': '海畔调试桥',
        'version': BuildInfo.label,
      },
      'instructions':
          '海畔 App 的运行时调试桥。app_state / app_logs / app_settings_get / '
          'app_theme_presets / app_reminders 只读；app_settings_set 修改设置；'
          'app_navigate 切换页面；app_screenshot 截图；app_refresh 会访问教务'
          '网络，必须传 confirm=true。',
    };
  }

  Map<String, Object?> _rpcError(Object? id, int code, String message) => {
    'jsonrpc': '2.0',
    'id': id,
    'error': {'code': code, 'message': message},
  };

  // ------------------------------------------------------------------ 工具

  Future<Map<String, Object?>> _callTool(Map<String, dynamic> params) async {
    final name = params['name'];
    if (name is! String || name.isEmpty) {
      throw const _RpcException(-32602, 'missing tool name');
    }
    if (!_tools.any((t) => t['name'] == name)) {
      throw _RpcException(-32602, 'unknown tool: $name');
    }
    final rawArgs = params['arguments'];
    final args = rawArgs is Map
        ? Map<String, dynamic>.from(rawArgs)
        : <String, dynamic>{};
    _calls++;
    callCount.value = _calls;
    AppLog.d('调试桥', '调用工具 $name');
    try {
      return await _runTool(name, args);
    } catch (e) {
      AppLog.w('调试桥', '工具 $name 失败：$e');
      return _textError('执行失败：${_short(e)}');
    }
  }

  Future<Map<String, Object?>> _runTool(
    String name,
    Map<String, dynamic> args,
  ) async {
    switch (name) {
      case 'app_state':
        return _ok(await _toolState());
      case 'app_logs':
        return _ok(_toolLogs(args));
      case 'app_settings_get':
        return _ok(_settingsMap(_container!.read(settingsProvider)));
      case 'app_settings_set':
        return _ok(await _toolSettingsSet(args));
      case 'app_theme_presets':
        return _ok(_toolPresets());
      case 'app_navigate':
        return _ok(await _toolNavigate(args));
      case 'app_screenshot':
        return await _toolScreenshot(args);
      case 'app_reminders':
        return _ok(await _toolReminders());
      case 'app_refresh':
        return _ok(await _toolRefresh(args));
      default:
        throw _RpcException(-32602, 'unknown tool: $name');
    }
  }

  Map<String, Object?> _ok(Object? data) => {
    'content': [
      {'type': 'text', 'text': _pretty(data)},
    ],
    'isError': false,
  };

  Map<String, Object?> _textError(String message) => {
    'content': [
      {'type': 'text', 'text': message},
    ],
    'isError': true,
  };

  Future<Map<String, Object?>> _toolState() async {
    final c = _container!;
    final settings = c.read(settingsProvider);
    final session = c.read(sessionProvider);
    final shell = InkAppShellState.current;
    final st = shell?.index;
    const tabNames = ['课表', '学业', '修读', '生活', '我的'];
    final view = WidgetsBinding.instance.platformDispatcher.views.firstOrNull;
    return {
      'app': {
        'version': BuildInfo.version,
        'build': BuildInfo.build,
        'mode': kReleaseMode ? 'release' : (kProfileMode ? 'profile' : 'debug'),
        'uptimeSec': _startedAt == null
            ? null
            : DateTime.now().difference(_startedAt!).inSeconds,
      },
      'device': {
        'os': Platform.operatingSystem,
        'osVersion': Platform.operatingSystemVersion,
        'screen': view == null
            ? null
            : '${(view.physicalSize.width / view.devicePixelRatio).toStringAsFixed(0)}'
                  'x'
                  '${(view.physicalSize.height / view.devicePixelRatio).toStringAsFixed(0)}',
        'devicePixelRatio': view?.devicePixelRatio,
      },
      'session': {
        'status': session.status.name,
        'guest': session.guest,
        'stayHome': session.stayHome,
        'xh': _maskXh(session.student.xh),
        'name': _maskName(session.student.xm),
        'term': session.student.xnmc,
      },
      'ui': {
        'tabIndex': st,
        'tabLabel': st != null && st >= 0 && st < tabNames.length
            ? tabNames[st]
            : null,
      },
      'bridge': {
        'running': isRunning,
        'address': address.value,
        'tools': _tools.length,
        'calls': _calls,
      },
      'settings': _settingsMap(settings),
      'data': {
        'timetable': _timetableInfo(),
        'exams': _examInfo(),
        'grades': _gradeInfo(),
        'electricity': _electricityInfo(),
      },
      'reminders': await _remindersInfo(),
    };
  }

  Map<String, Object?> _toolLogs(Map<String, dynamic> args) {
    final level = '${args['level'] ?? 'all'}'.toUpperCase();
    final tag = '${args['tag'] ?? ''}'.trim().toLowerCase();
    final keyword = '${args['keyword'] ?? ''}'.trim().toLowerCase();
    var limit = (args['limit'] as num?)?.toInt() ?? 100;
    limit = limit.clamp(1, 500).toInt();
    final re = RegExp(r'^(\S+) \[([DWE])\] \[([^\]]*)\] ([\s\S]*)$');
    final out = <Map<String, Object?>>[];
    for (final line in AppLog.entries) {
      final m = re.firstMatch(line);
      final lv = m?.group(2) ?? '?';
      final tg = m?.group(3) ?? '';
      final body = m?.group(4) ?? line;
      if (level != 'ALL' && level != lv) continue;
      if (tag.isNotEmpty && !tg.toLowerCase().contains(tag)) continue;
      if (keyword.isNotEmpty && !line.toLowerCase().contains(keyword)) {
        continue;
      }
      out.add({
        'time': m?.group(1) ?? '',
        'level': lv,
        'tag': tg,
        'message': body,
      });
      if (out.length >= limit) break;
    }
    return {
      'total': AppLog.entries.length,
      'returned': out.length,
      'entries': out,
    };
  }

  Future<Map<String, Object?>> _toolSettingsSet(
    Map<String, dynamic> args,
  ) async {
    final c = _container!;
    final n = c.read(settingsProvider.notifier);
    final applied = <String>[];

    final themeMode = args['themeMode'];
    if (themeMode is String) {
      final m = switch (themeMode) {
        'system' => ThemeMode.system,
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        _ => null,
      };
      if (m == null) {
        throw ArgumentError('themeMode 只能是 system / light / dark');
      }
      await n.setThemeMode(m);
      applied.add('themeMode');
    }

    final font = (args['fontSizeScale'] as num?)?.toDouble();
    if (font != null) {
      await n.setFontSize(font.clamp(0.8, 1.5).toDouble());
      applied.add('fontSizeScale');
    }

    final presetId = args['backgroundPreset'];
    if (presetId is String && presetId.isNotEmpty) {
      final preset = themePresetById(presetId);
      if (preset == null) {
        throw ArgumentError('未知主题：$presetId（可先用 app_theme_presets 查询）');
      }
      await n.setThemePreset(preset);
      applied.add('backgroundPreset');
    }

    final bgStyle = args['backgroundStyle'];
    if (bgStyle is String) {
      if (bgStyle != 'ink' && bgStyle != 'theme') {
        throw ArgumentError('backgroundStyle 仅支持 ink / theme');
      }
      if (bgStyle == 'theme' &&
          c.read(settingsProvider).backgroundPreset.isEmpty) {
        throw ArgumentError('切到 theme 前请先传 backgroundPreset');
      }
      await n.setBackgroundStyle(bgStyle);
      applied.add('backgroundStyle');
    }

    final blur = (args['backgroundBlur'] as num?)?.toDouble();
    if (blur != null) {
      await n.setBackgroundBlur(blur);
      applied.add('backgroundBlur');
    }

    final dynamicColor = args['dynamicColor'];
    if (dynamicColor is bool) {
      await n.setDynamicColor(dynamicColor);
      applied.add('dynamicColor');
    }

    final partnerView = (args['partnerViewMode'] as num?)?.toInt();
    if (partnerView != null) {
      await n.setPartnerViewMode(partnerView);
      applied.add('partnerViewMode');
    }

    final opacity = (args['widgetOpacity'] as num?)?.toInt();
    if (opacity != null) {
      await n.setWidgetOpacity(opacity);
      applied.add('widgetOpacity');
    }

    final radius = (args['widgetRadius'] as num?)?.toInt();
    if (radius != null) {
      await n.setWidgetRadius(radius);
      applied.add('widgetRadius');
    }

    final remind = args['remindEnabled'];
    if (remind is bool) {
      await n.setRemindEnabled(remind);
      applied.add('remindEnabled');
    }

    final examRemind = args['examRemindEnabled'];
    if (examRemind is bool) {
      await n.setExamRemindEnabled(examRemind);
      applied.add('examRemindEnabled');
    }

    final remindMin = (args['remindMinutes'] as num?)?.toInt();
    if (remindMin != null) {
      await n.setRemindMinutes(remindMin);
      applied.add('remindMinutes');
    }

    final examMin = (args['examRemindMinutes'] as num?)?.toInt();
    if (examMin != null) {
      await n.setExamRemindMinutes(examMin);
      applied.add('examRemindMinutes');
    }

    final elecAlert = args['elecAlertEnabled'];
    if (elecAlert is bool) {
      await n.setElecAlertEnabled(elecAlert);
      applied.add('elecAlertEnabled');
    }

    final demo = args['demoMode'];
    if (demo is bool) {
      await n.setDemoMode(demo);
      applied.add('demoMode');
    }

    final elecAmount = (args['elecAlertAmount'] as num?)?.toDouble();
    if (elecAmount != null) {
      await n.setElecAlertAmount(elecAmount);
      applied.add('elecAlertAmount');
    }

    return {
      'applied': applied,
      'settings': _settingsMap(c.read(settingsProvider)),
    };
  }

  Map<String, Object?> _toolPresets() {
    final current = _container!.read(settingsProvider);
    return {
      'presets': [
        for (final p in kThemePresets)
          {
            'id': p.id,
            'name': p.name,
            'selected':
                current.backgroundStyle == 'theme' &&
                current.backgroundPreset == p.id,
          },
      ],
    };
  }

  Future<Map<String, Object?>> _toolNavigate(Map<String, dynamic> args) async {
    final nav = _navKey?.currentState;
    if (args['back'] == true) {
      if (nav == null) throw StateError('导航器尚未就绪');
      final popped = await nav.maybePop();
      return {'popped': popped};
    }
    const names = {
      'timetable': 0,
      '课表': 0,
      'study': 1,
      'grades': 1,
      '学业': 1,
      'academic': 2,
      '修读': 2,
      'life': 3,
      '生活': 3,
      'profile': 4,
      '我的': 4,
    };
    final raw = args['tab'];
    int? index;
    if (raw is num) {
      index = raw.toInt();
    } else if (raw is String) {
      index = names[raw] ?? int.tryParse(raw);
    }
    if (index == null || index < 0 || index > 4) {
      throw ArgumentError('tab 需为 0~4 或 timetable/study/academic/life/profile');
    }
    final shell = InkAppShellState.current;
    if (shell == null) throw StateError('底部导航尚未挂载（可能还在启动页/登录页）');
    // 二级页（如调试页）先退出，保证切 tab 立即可见。
    nav?.popUntil((r) => r.isFirst);
    shell.goTo(index);
    await Future<void>.delayed(const Duration(milliseconds: 420));
    return {
      'tabIndex': shell.index,
      'label': const ['课表', '学业', '修读', '生活', '我的'][shell.index],
    };
  }

  Future<Map<String, Object?>> _toolScreenshot(
    Map<String, dynamic> args,
  ) async {
    await WidgetsBinding.instance.endOfFrame;
    final boundary = frameKey.currentContext?.findRenderObject();
    if (boundary is! RenderRepaintBoundary) {
      throw StateError('根帧边界尚未挂载，无法截图');
    }
    final size = boundary.size;
    if (size.isEmpty) throw StateError('当前帧尺寸为 0，稍后重试');
    var ratio = (args['pixelRatio'] as num?)?.toDouble() ?? 1.0;
    ratio = ratio.clamp(0.25, 3.0).toDouble();
    final maxWidth = (args['maxWidth'] as num?)?.toInt() ?? 720;
    if (maxWidth > 0) {
      ratio = math.min(ratio, maxWidth / size.width);
    }
    ratio = ratio.clamp(0.05, 3.0).toDouble();
    final image = await boundary.toImage(pixelRatio: ratio);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    final width = image.width;
    final height = image.height;
    image.dispose();
    if (data == null) throw StateError('PNG 编码失败');
    final png = data.buffer.asUint8List();
    return {
      'content': [
        {
          'type': 'text',
          'text': _pretty({
            'width': width,
            'height': height,
            'bytes': png.length,
            'pixelRatio': double.parse(ratio.toStringAsFixed(3)),
          }),
        },
        {'type': 'image', 'data': base64Encode(png), 'mimeType': 'image/png'},
      ],
      'isError': false,
    };
  }

  Future<Map<String, Object?>> _toolReminders() async {
    final info = await _remindersInfo();
    return {'reminders': info, 'now': DateTime.now().toIso8601String()};
  }

  Future<Map<String, Object?>> _toolRefresh(Map<String, dynamic> args) async {
    final c = _container!;
    final target = '${args['target'] ?? ''}';
    const allowed = {'timetable', 'exams', 'grades', 'electricity'};
    if (!allowed.contains(target)) {
      throw ArgumentError(
        'target 仅支持 timetable / exams / grades / electricity',
      );
    }
    if (args['confirm'] != true) {
      return {'skipped': true, 'reason': '刷新会访问教务 / 电费网络，需显式传 confirm=true'};
    }
    final session = c.read(sessionProvider);
    if (session.status != SessionStatus.loggedIn) {
      return {
        'skipped': true,
        'reason': '当前未登录（${session.status.name}），已跳过刷新，未发起网络请求',
      };
    }
    final sw = Stopwatch()..start();
    switch (target) {
      case 'timetable':
        await c.read(timetableProvider.notifier).refresh();
      case 'exams':
        await c.read(examsProvider.notifier).refresh();
      case 'grades':
        await c.read(gradesProvider.notifier).refresh();
      case 'electricity':
        await c.read(electricityProvider.notifier).refresh();
    }
    return {
      'target': target,
      'ms': sw.elapsedMilliseconds,
      'summary': switch (target) {
        'timetable' => _timetableInfo(),
        'exams' => _examInfo(),
        'grades' => _gradeInfo(),
        _ => _electricityInfo(),
      },
    };
  }

  // ------------------------------------------------------------- 状态采集

  Map<String, Object?> _settingsMap(AppSettings s) => {
    'themeMode': s.themeMode.name,
    'fontSizeScale': s.fontSizeScale,
    'locale': s.locale,
    'onboardingDone': s.onboardingDone,
    'semesterStart': s.semesterStart?.toIso8601String().split('T').first,
    'remindEnabled': s.remindEnabled,
    'examRemindEnabled': s.examRemindEnabled,
    'remindMinutes': s.remindMinutes,
    'examRemindMinutes': s.examRemindMinutes,
    'partnerViewMode': s.partnerViewMode,
    'widgetOpacity': s.widgetOpacity,
    'widgetRadius': s.widgetRadius,
    'elecAlertEnabled': s.elecAlertEnabled,
    'elecAlertAmount': s.elecAlertAmount,
    'backgroundStyle': s.backgroundStyle,
    'backgroundPreset': s.backgroundPreset,
    'backgroundImageCount': s.backgroundImages.length,
    'backgroundBlur': s.backgroundBlur,
    'dynamicColor': s.dynamicColor,
    'demoMode': s.demoMode,
  };

  Map<String, Object?> _timetableInfo() {
    final c = _container!;
    if (!c.exists(timetableProvider)) {
      return {'loaded': false};
    }
    final v = c.read(timetableProvider);
    final t = v.valueOrNull;
    return {
      'loaded': true,
      'state': v.hasError
          ? 'error'
          : (t != null ? 'data' : (v.isLoading ? 'loading' : 'idle')),
      if (v.hasError) 'error': _short(v.error!),
      if (t != null) 'courses': t.courses.length,
      if (t != null) 'practice': t.sjk.length,
      if (t != null) 'maxSection': t.maxSection,
      if (t != null && t.student.xnmc.isNotEmpty) 'studentTerm': t.student.xnmc,
    };
  }

  Map<String, Object?> _examInfo() {
    final c = _container!;
    if (!c.exists(examsProvider)) {
      return {'loaded': false};
    }
    final v = c.read(examsProvider);
    final list = v.valueOrNull;
    return {
      'loaded': true,
      'state': v.hasError
          ? 'error'
          : (list != null ? 'data' : (v.isLoading ? 'loading' : 'idle')),
      if (v.hasError) 'error': _short(v.error!),
      if (list != null) 'count': list.length,
    };
  }

  Map<String, Object?> _gradeInfo() {
    final c = _container!;
    if (!c.exists(gradesProvider)) {
      return {'loaded': false};
    }
    final v = c.read(gradesProvider);
    final data = v.valueOrNull;
    return {
      'loaded': true,
      'state': v.hasError
          ? 'error'
          : (data != null ? 'data' : (v.isLoading ? 'loading' : 'idle')),
      if (v.hasError) 'error': _short(v.error!),
      if (data != null) 'count': data.$1.length,
      if (data != null) 'gpa': data.$2.gpa,
      if (data != null) 'weightedAvg': data.$2.weightedAvg,
      if (data != null) 'credits': data.$2.totalCredit,
    };
  }

  Map<String, Object?> _electricityInfo() {
    final c = _container!;
    if (!c.exists(electricityProvider)) {
      return {'loaded': false};
    }
    final v = c.read(electricityProvider);
    final view = v.valueOrNull;
    return {
      'loaded': true,
      'state': v.hasError
          ? 'error'
          : (view != null ? 'data' : (v.isLoading ? 'loading' : 'idle')),
      if (v.hasError) 'error': _short(v.error!),
      if (view != null) 'room': view.roomName,
      if (view != null) 'balance': view.leftMoney,
      if (view != null) 'remaining': view.remaining,
      if (view != null) 'updatedAt': view.updatedAt,
    };
  }

  Future<Map<String, Object?>> _remindersInfo() async {
    try {
      final s = await LessonNotifier.status().timeout(
        const Duration(milliseconds: 1500),
      );
      return {
        'available': true,
        'enabled': s.enabled,
        'exactAlarm': s.exact,
        'pending': s.pending,
        'nextAt': s.nextAt,
        'lastAt': s.lastAt,
        'lastTitle': s.lastTitle,
        'channelImportance': s.channelImportance,
        'batteryRestricted': s.batteryRestricted,
        if (s.lastError.isNotEmpty) 'lastError': s.lastError,
      };
    } catch (e) {
      return {'available': false, 'error': _short(e)};
    }
  }

  // ----------------------------------------------------------------- 工具表

  List<Map<String, Object?>> get _tools => [
    {
      'name': 'app_state',
      'title': '运行状态',
      'description': '读取版本、设备、登录态（学号脱敏）、当前 Tab、设置摘要、已加载的数据源和提醒状态。不会发起网络请求。',
      'inputSchema': {
        'type': 'object',
        'properties': <String, Object?>{},
        'additionalProperties': false,
      },
    },
    {
      'name': 'app_logs',
      'title': '运行日志',
      'description': '按级别 / 模块 / 关键字过滤最近的 App 日志（已脱敏）。',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'level': {
            'type': 'string',
            'enum': ['all', 'D', 'W', 'E'],
            'description': '日志级别，默认 all',
          },
          'tag': {'type': 'string', 'description': '模块名包含匹配，如 课表'},
          'keyword': {'type': 'string', 'description': '正文关键字包含匹配'},
          'limit': {
            'type': 'integer',
            'minimum': 1,
            'maximum': 500,
            'description': '最多返回条数，默认 100',
          },
        },
        'additionalProperties': false,
      },
    },
    {
      'name': 'app_settings_get',
      'title': '读取设置',
      'description': '返回完整用户设置快照（不含凭据与本地图片路径）。',
      'inputSchema': {
        'type': 'object',
        'properties': <String, Object?>{},
        'additionalProperties': false,
      },
    },
    {
      'name': 'app_settings_set',
      'title': '修改设置',
      'description':
          '修改用户设置并立即持久化。只支持下列字段，未传的保持不变；'
          '主题切换需先传 backgroundPreset（用 app_theme_presets 取 id）。',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'themeMode': {
            'type': 'string',
            'enum': ['system', 'light', 'dark'],
          },
          'fontSizeScale': {'type': 'number', 'minimum': 0.8, 'maximum': 1.5},
          'backgroundPreset': {'type': 'string'},
          'backgroundStyle': {
            'type': 'string',
            'enum': ['ink', 'theme'],
          },
          'backgroundBlur': {'type': 'number', 'minimum': 0, 'maximum': 30},
          'dynamicColor': {'type': 'boolean'},
          'demoMode': {'type': 'boolean'},
          'partnerViewMode': {'type': 'integer', 'minimum': 0, 'maximum': 2},
          'widgetOpacity': {'type': 'integer', 'minimum': 50, 'maximum': 100},
          'widgetRadius': {'type': 'integer', 'minimum': 14, 'maximum': 38},
          'remindEnabled': {'type': 'boolean'},
          'examRemindEnabled': {'type': 'boolean'},
          'remindMinutes': {'type': 'integer'},
          'examRemindMinutes': {'type': 'integer'},
          'elecAlertEnabled': {'type': 'boolean'},
          'elecAlertAmount': {'type': 'number', 'minimum': 1, 'maximum': 999},
        },
        'additionalProperties': false,
      },
    },
    {
      'name': 'app_theme_presets',
      'title': '内置主题',
      'description': '列出内置主题 id / 名称，并标记当前选中项。',
      'inputSchema': {
        'type': 'object',
        'properties': <String, Object?>{},
        'additionalProperties': false,
      },
    },
    {
      'name': 'app_navigate',
      'title': '页面切换',
      'description':
          '切换底部 Tab（0~4 或 timetable/study/academic/life/profile），'
          '会先退出当前二级页；传 back=true 则返回上一页。',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'tab': {
            'oneOf': [
              {'type': 'integer', 'minimum': 0, 'maximum': 4},
              {
                'type': 'string',
                'enum': [
                  'timetable',
                  'study',
                  'academic',
                  'life',
                  'profile',
                  '课表',
                  '学业',
                  '修读',
                  '生活',
                  '我的',
                ],
              },
            ],
            'description': '目标 Tab',
          },
          'back': {'type': 'boolean', 'description': '为 true 时返回上一页（忽略 tab）'},
        },
        'additionalProperties': false,
      },
    },
    {
      'name': 'app_screenshot',
      'title': '应用截图',
      'description':
          '截取当前 App 画面（PNG，base64 图片内容）。默认宽度 720，可调 maxWidth / pixelRatio。',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'maxWidth': {
            'type': 'integer',
            'minimum': 120,
            'maximum': 1440,
            'description': '输出最大像素宽度，默认 720',
          },
          'pixelRatio': {
            'type': 'number',
            'minimum': 0.25,
            'maximum': 3,
            'description': '逻辑像素倍率，默认 1',
          },
        },
        'additionalProperties': false,
      },
    },
    {
      'name': 'app_reminders',
      'title': '提醒状态',
      'description': '读取上课 / 考试提醒的通知权限、渠道、精确闹钟、待触发条数与下一次时间。',
      'inputSchema': {
        'type': 'object',
        'properties': <String, Object?>{},
        'additionalProperties': false,
      },
    },
    {
      'name': 'app_refresh',
      'title': '刷新数据',
      'description':
          '强制刷新课表 / 考试 / 成绩 / 电费。会访问对应网络，必须传 confirm=true；'
          '未登录时直接跳过，不会发请求。',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'target': {
            'type': 'string',
            'enum': ['timetable', 'exams', 'grades', 'electricity'],
          },
          'confirm': {'type': 'boolean', 'description': '确认发起网络请求'},
        },
        'required': ['target', 'confirm'],
        'additionalProperties': false,
      },
    },
  ];

  // ------------------------------------------------------------------ 工具

  static String _newToken() {
    final rnd = math.Random.secure();
    final bytes = Uint8List(18);
    for (var i = 0; i < bytes.length; i++) {
      bytes[i] = rnd.nextInt(256);
    }
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  Future<String> _lanIp() async {
    try {
      final list = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      final preferred = <String>[];
      final fallback = <String>[];
      for (final iface in list) {
        final name = iface.name.toLowerCase();
        final wifi = name.contains('wlan') || name.contains('wifi');
        for (final addr in iface.addresses) {
          final ip = addr.address;
          if (!_isPrivateV4(ip)) continue;
          (wifi ? preferred : fallback).add(ip);
        }
      }
      if (preferred.isNotEmpty) return preferred.first;
      if (fallback.isNotEmpty) return fallback.first;
    } catch (_) {}
    return '127.0.0.1';
  }

  static bool _isPrivateV4(String ip) {
    if (ip.startsWith('10.') || ip.startsWith('192.168.')) return true;
    if (ip.startsWith('172.')) {
      final second = int.tryParse(ip.split('.').elementAt(1)) ?? 0;
      return second >= 16 && second <= 31;
    }
    return false;
  }

  static String _maskXh(String xh) => AppLog.mask(xh);

  static String _maskName(String name) {
    if (name.isEmpty) return '';
    return '${name.substring(0, 1)}${'*' * (name.length - 1)}';
  }

  static String _pretty(Object? data) =>
      const JsonEncoder.withIndent('  ').convert(data);

  static String _short(Object e) {
    final text = AppLog.mask('$e').replaceAll('\n', ' ').trim();
    return text.length <= 300 ? text : '${text.substring(0, 300)}…';
  }
}

class _RpcException implements Exception {
  const _RpcException(this.code, this.message);

  final int code;
  final String message;

  @override
  String toString() => message;
}
