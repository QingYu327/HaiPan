import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'app_log.dart';
import 'server_config.dart';
import 'tls_pin.dart';

/// 一个更新源：返回版本清单 JSON 的地址，或安装包直链。
///
/// 两种写法都只占一个输入框，不再单独维护「下载前缀」：
/// - 清单：`https://example.com/latest.json`（version / notes / apk / sha256）
/// - 直链：`https://example.com/HaiPan-2.0.1+4204-arm64.apk`（版本从文件名识别）
class UpdateSource {
  const UpdateSource({required this.name, required this.url});

  final String name;
  final String url;

  String get host => Uri.parse(url).host;

  /// 安装包直链：URL 路径以 .apk 结尾
  bool get isApkLink => Uri.parse(url).path.toLowerCase().endsWith('.apk');

  bool get valid {
    final u = Uri.tryParse(url);
    return u != null && u.scheme == 'https' && u.host.isNotEmpty;
  }

  Map<String, dynamic> toJson() => {'name': name, 'url': url};

  factory UpdateSource.fromJson(Map<String, dynamic> j) => UpdateSource(
    name: (j['name'] ?? '').toString().trim(),
    url: (j['url'] ?? '').toString().trim(),
  );

  @override
  bool operator ==(Object other) => other is UpdateSource && other.url == url;

  @override
  int get hashCode => url.hashCode;
}

/// 更新源配置：本地缓存 + 云端下发。
///
/// 默认仍指向 GitHub Release；管理员在「更新源」页填清单地址或安装包直链后
/// 下发到云端，客户端启动同步即可换源，不必为了换源重新发版。
class UpdateConfig {
  UpdateConfig._();

  static const _kList = 'update.sources';
  static const _kDefault = 'update.default';
  static const _kMirror = 'update.mirror';

  /// 内置兜底：GitHub 镜像优先，直连其次。
  static const List<UpdateSource> builtin = [
    UpdateSource(
      name: 'GitHub 镜像',
      url: 'https://v6.gh-proxy.org/https://api.github.com/repos/QingYu327/HaiPan/releases/latest',
    ),
    UpdateSource(
      name: 'GitHub 直连',
      url: 'https://api.github.com/repos/QingYu327/HaiPan/releases/latest',
    ),
  ];

  /// GitHub 资产的默认加速前缀（可用云端下发的 [mirror] 覆盖，空串=直连）。
  static const String ghMirror = 'https://v6.gh-proxy.org/';

  static List<UpdateSource> sources = List.of(builtin);

  /// APK 下载地址的前缀：只作用于 GitHub Release 资产，
  /// 自建下载服务器直接填安装包直链即可，不用管这里。
  /// 界面不再单独配置，仍可被服务端下发的 `updateMirror` 覆盖。
  static String mirror = ghMirror;

  /// 优先尝试的更新源（云端默认 > 本地默认 > 列表第一条）
  static String defaultUrl = builtin.first.url;

  /// 检查更新时的尝试顺序
  static List<UpdateSource> get ordered {
    final def = sources.where((e) => e.url == defaultUrl).firstOrNull;
    return [?def, ...sources.where((e) => e.url != def?.url)];
  }

  /// 启动时读本地缓存，再异步从云端同步（失败静默）。
  static Future<void> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_kList);
      if (raw != null && raw.isNotEmpty) {
        final list = (jsonDecode(raw) as List)
            .map((e) => UpdateSource.fromJson(e as Map<String, dynamic>))
            .where((e) => e.valid && e.name.isNotEmpty)
            .toList();
        if (list.isNotEmpty) sources = list;
      }
      final saved = p.getString(_kDefault) ?? '';
      defaultUrl = sources.any((e) => e.url == saved)
          ? saved
          : sources.first.url;
      final savedMirror = p.getString(_kMirror);
      if (savedMirror != null) mirror = normalizeMirror(savedMirror) ?? mirror;
    } catch (_) {
      // 缓存损坏时继续用内置源
    }
    unawaited(refresh());
  }

  /// 从任意可达入口拉取云端更新源；未配置时保留本地/内置列表。
  static Future<void> refresh() async {
    // 与 ServerConfig.refresh 保持同一优先级：数据专用入口（腾讯云）优先，
    // 避免读到一个还没同步的 D1 副本把刚保存的顺序覆盖回去。
    final seen = <String>{};
    final order = [
      ...ServerConfig.ordered.where((e) => e.isData),
      ...ServerConfig.ordered,
    ];
    for (final e in order) {
      if (!seen.add(e.base)) continue;
      try {
        final data = await _getJson('${e.base}/tunnel/endpoints');
        // 下载前缀（GitHub 资产加速）跟着一起下发，空串表示直连
        final remoteMirror = data['updateMirror'];
        if (remoteMirror is String) {
          final m = normalizeMirror(remoteMirror);
          if (m != null && m != mirror) {
            mirror = m;
            await _persist();
            AppLog.d('更新', '下载前缀已同步：${mirror.isEmpty ? '直连' : mirror}');
          }
        }
        final raw = data['updateSources'];
        if (raw is! List) continue;
        final list = <UpdateSource>[];
        var defUrl = '';
        for (final item in raw) {
          if (item is! Map) continue;
          final source = UpdateSource.fromJson(Map<String, dynamic>.from(item));
          if (!source.valid) continue;
          final name = source.name.isEmpty ? source.host : source.name;
          list.add(UpdateSource(name: name, url: source.url));
          if (item['default'] == true) defUrl = source.url;
          if (list.length >= 8) break;
        }
        if (list.isEmpty) continue;
        sources = list;
        defaultUrl = list.any((e) => e.url == defUrl) ? defUrl : list.first.url;
        await _persist();
        AppLog.d('更新', '更新源已同步：${sources.length} 个');
        return;
      } catch (_) {
        // 换下一个入口继续尝试
      }
    }
  }

  /// 保存本地更新源列表（云端下发成功后也会落到这里）。
  static Future<void> saveLocal(
    List<UpdateSource> list, {
    String? defaultUrl,
  }) async {
    final seen = <String>{};
    final clean = <UpdateSource>[];
    for (final e in list) {
      if (!e.valid || !seen.add(e.url)) continue;
      clean.add(
        UpdateSource(
          name: e.name.trim().isEmpty ? e.host : e.name.trim(),
          url: e.url,
        ),
      );
    }
    if (clean.isEmpty) return;
    sources = clean;
    final wanted = defaultUrl ?? UpdateConfig.defaultUrl;
    UpdateConfig.defaultUrl = clean.any((e) => e.url == wanted)
        ? wanted
        : clean.first.url;
    await _persist();
  }

  /// 把用户输入统一成 https 地址（保留路径和查询串）。
  static String? parseUrl(String input) {
    final s = input.trim();
    if (s.isEmpty || s.contains(' ')) return null;
    final u = Uri.tryParse(s);
    if (u == null || u.scheme != 'https' || u.host.isEmpty) return null;
    return s;
  }

  /// 规范化下载前缀：空串=不加前缀（直连），否则必须是 https 且以 / 结尾。
  static String? normalizeMirror(String input) {
    final s = input.trim();
    if (s.isEmpty) return '';
    final u = Uri.tryParse(s);
    if (u == null || u.scheme != 'https' || u.host.isEmpty) return null;
    return s.endsWith('/') ? s : '$s/';
  }

  /// 从安装包直链的文件名里取版本号，统一成 `x.y.z+构建号`：
  /// - `HaiPan-2.0.1+4204-arm64.apk` → `2.0.1+4204`
  /// - `haipan-app-release-2.0.0-4203.apk` → `2.0.0+4203`
  /// - `HaiPan-2.0.2.apk` → `2.0.2`
  ///
  /// 取不到返回空串（客户端无法判断新旧，添加时会直接拦下）。
  static String apkVersionOf(String url) {
    final path = Uri.tryParse(url)?.path ?? '';
    if (path.isEmpty) return '';
    final name = path.split('/').last;
    final withBuild = RegExp(
      r'(\d+\.\d+(?:\.\d+)*)[-+_](\d{2,})',
    ).firstMatch(name);
    if (withBuild != null) {
      return '${withBuild.group(1)}+${withBuild.group(2)}';
    }
    final plain = RegExp(r'(\d+\.\d+(?:\.\d+)*)').firstMatch(name);
    return plain == null ? '' : plain.group(1)!;
  }

  static Future<void> _persist() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(
        _kList,
        jsonEncode([for (final e in sources) e.toJson()]),
      );
      await p.setString(_kDefault, defaultUrl);
      await p.setString(_kMirror, mirror);
    } catch (_) {}
  }

  static Future<Map<String, dynamic>> _getJson(String url) async {
    final client = TlsPin.client()
      ..connectionTimeout = const Duration(seconds: 5);
    try {
      final req = await client
          .getUrl(Uri.parse(url))
          .timeout(const Duration(seconds: 5));
      final res = await req.close().timeout(const Duration(seconds: 6));
      final body = await res
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 6));
      if (res.statusCode != 200) throw StateError('HTTP ${res.statusCode}');
      final data = jsonDecode(body);
      if (data is Map<String, dynamic>) return data;
      if (data is Map) return Map<String, dynamic>.from(data);
      throw StateError('bad json');
    } finally {
      client.close(force: true);
    }
  }
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
