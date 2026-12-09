import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../util/build_info.dart';
import '../util/tls_pin.dart';
import '../util/update_config.dart';

/// 当前安装包的版本信息（以原生 appInfo 为准，避免与构建号漂移）
String get appVersion => BuildInfo.version;
int get appBuild => BuildInfo.build;
String get appVersionLabel => BuildInfo.label;

/// GitHub 加速前缀的默认值（云端可用 `updateMirror` 覆盖，见 [UpdateConfig.mirror]）
String get defaultGhMirror => UpdateConfig.mirror;

/// 一次更新检查的结果。
///
/// 把「是否有更新」和「Release 是否就是当前构建」显式分开：
/// 首页只根据 [hasUpdate] 决定弹窗，更新页用 [isCurrent] 展示发布说明。
class UpdateCheckResult {
  const UpdateCheckResult({
    required this.version,
    required this.notes,
    required this.releaseUrl,
    required this.downloadUrl,
    required this.downloadUrls,
    required this.hasUpdate,
    required this.isCurrent,
    this.sha256 = '',
  });

  /// Release tag 去掉 v 前缀，如 1.0.1+4145
  final String version;
  final String notes;
  final String releaseUrl;

  /// 首选下载地址（[downloadUrls] 的第一条）
  final String downloadUrl;

  /// 按顺序尝试的下载地址：GitHub 资产为「镜像 → 直连」，
  /// 自定义清单则使用清单里的 apk / mirror。
  final List<String> downloadUrls;

  /// 服务端存在比当前安装包更高的版本
  final bool hasUpdate;

  /// 服务端最新 Release 就是当前安装的构建
  final bool isCurrent;

  /// 更新包 sha256（来自 Release 资产的 digest 或自定义清单的 sha256）。
  /// 为空表示该源没有提供，下载后跳过校验。
  final String sha256;

  static const UpdateCheckResult none = UpdateCheckResult(
    version: '',
    notes: '',
    releaseUrl: '',
    downloadUrl: '',
    downloadUrls: <String>[],
    hasUpdate: false,
    isCurrent: false,
  );
}

/// 检查更新：按「更新源」页下发的顺序逐个尝试，兼容 GitHub Release
/// 接口和自定义清单（version / notes / apk / page）。
///
/// 注意不要在客户端嵌入 token，APK 可被反编译。
class UpdateApi {
  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 12),
      receiveTimeout: const Duration(seconds: 12),
      headers: {'Accept': 'application/vnd.github+json'},
    ),
  )..httpClientAdapter = IOHttpClientAdapter(createHttpClient: TlsPin.client);

  /// 返回 null 表示该源明确没有发布内容（HTTP 404）。
  Future<Map<String, dynamic>?> _fetchJson(String url) async {
    try {
      final resp = await _dio.getUri<dynamic>(Uri.parse(url));
      final data = resp.data;
      if (data is Map) return Map<String, dynamic>.from(data);
      throw const FormatException('检查更新返回了非 JSON 内容');
    } on DioException catch (e) {
      final status = e.response?.statusCode ?? 0;
      // 404：该源没有发布内容；403/429：匿名额度被限流。
      // 这些都只说明「拿不到发布信息」，不能当成登录失效去吓用户。
      if (status == 404 || status == 403 || status == 429) return null;
      rethrow;
    }
  }

  /// 测试单个更新源：可达且能读出有效版本号时返回耗时（毫秒）。
  Future<int?> testSource(UpdateSource source) async {
    final sw = Stopwatch()..start();
    if (source.isApkLink) return _probeApk(source.url, sw);
    try {
      final data = await _fetchJson(source.url);
      if (data == null || _versionOf(data).isEmpty) return null;
      return sw.elapsedMilliseconds;
    } catch (_) {
      return null;
    }
  }

  /// 直链测速：先 HEAD，服务器不支持时退化成只取首字节的 GET。
  Future<int?> _probeApk(String url, Stopwatch sw) async {
    final uri = Uri.parse(url);
    try {
      final resp = await _dio.headUri<dynamic>(
        uri,
        options: Options(validateStatus: (c) => c != null && c < 500),
      );
      final code = resp.statusCode ?? 0;
      if (code >= 200 && code < 400) return sw.elapsedMilliseconds;
    } catch (_) {
      // HEAD 被拒时继续用 Range GET
    }
    try {
      final resp = await _dio.getUri<dynamic>(
        uri,
        options: Options(
          responseType: ResponseType.stream,
          headers: {'Range': 'bytes=0-0'},
          validateStatus: (c) => c != null && c < 500,
        ),
      );
      final code = resp.statusCode ?? 0;
      return code >= 200 && code < 400 ? sw.elapsedMilliseconds : null;
    } catch (_) {
      return null;
    }
  }

  Future<UpdateCheckResult> checkLatest() async {
    // 运行版本从安装包读取；首次调用时等待读取完成
    await BuildInfo.ensureLoaded();
    final currentVersion = BuildInfo.version;
    final currentBuild = BuildInfo.build;

    final list = UpdateConfig.ordered;
    if (list.isEmpty) return UpdateCheckResult.none;

    Object? lastError;
    var sawMissing = false;
    for (final source in list) {
      try {
        // 安装包直链：没有清单可读，版本从文件名识别，直接给出下载地址
        if (source.isApkLink) {
          final version = UpdateConfig.apkVersionOf(source.url);
          if (version.isEmpty) {
            lastError = StateError('直链文件名缺少版本号：${source.url}');
            continue;
          }
          final direct = _resultFrom(
            {'version': version, 'apk': source.url},
            currentVersion,
            currentBuild,
          );
          if (direct != null) return direct;
          continue;
        }
        final data = await _fetchJson(source.url);
        if (data == null) {
          sawMissing = true;
          continue;
        }
        final result = _resultFrom(data, currentVersion, currentBuild);
        if (result != null) return result;
      } catch (e) {
        lastError = e;
      }
    }
    if (lastError == null && sawMissing) return UpdateCheckResult.none;
    throw lastError ?? Exception('检查更新失败');
  }

  UpdateCheckResult? _resultFrom(
    Map<String, dynamic> data,
    String currentVersion,
    int currentBuild,
  ) {
    final version = _versionOf(data);
    if (version.isEmpty) return null;

    // 版本比对：先只比主版本数字段（忽略 +构建号），主版本相同再比构建号
    final pa = _numbers(version.split('+').first);
    final pb = _numbers(currentVersion.split('+').first);
    var newer = false;
    for (var i = 0; i < pa.length || i < pb.length; i++) {
      final x = i < pa.length ? pa[i] : 0;
      final y = i < pb.length ? pb[i] : 0;
      if (x != y) {
        newer = x > y;
        break;
      }
    }
    if (!newer && _sameCore(version, currentVersion)) {
      newer = _buildOf(version) > currentBuild;
    }

    final notes = _notesOf(data);
    final urls = _downloadUrlsOf(data);

    if (!newer) {
      // 只有版本与安装包完全一致时才返回发布说明，供更新页置灰展示
      final sameBuild =
          _sameCore(version, currentVersion) &&
          _buildOf(version) == currentBuild;
      if (!sameBuild) return UpdateCheckResult.none;
      return UpdateCheckResult(
        version: version,
        notes: notes,
        releaseUrl: _pageOf(data),
        // 已是最新版也保留下载地址，更新页可重新下载当前安装包
        downloadUrl: urls.isEmpty ? '' : urls.first,
        downloadUrls: urls,
        hasUpdate: false,
        isCurrent: true,
        sha256: _sha256Of(data),
      );
    }

    return UpdateCheckResult(
      version: version,
      notes: notes,
      releaseUrl: _pageOf(data),
      downloadUrl: urls.isEmpty ? '' : urls.first,
      downloadUrls: urls,
      hasUpdate: true,
      isCurrent: false,
      sha256: _sha256Of(data),
    );
  }

  /// 取更新包的 sha256：GitHub Release 资产带 `digest`，自定义清单可写 `sha256`。
  String _sha256Of(Map<String, dynamic> data) {
    final assets = data['assets'];
    if (assets is List) {
      for (final a in assets) {
        if (a is! Map) continue;
        if (!'${a['name'] ?? ''}'.toLowerCase().endsWith('.apk')) continue;
        final digest = '${a['digest'] ?? ''}'.trim().toLowerCase();
        if (digest.startsWith('sha256:')) return digest.substring(7);
        break;
      }
    }
    final direct = '${data['sha256'] ?? ''}'.trim().toLowerCase();
    return RegExp(r'^[0-9a-f]{64}$').hasMatch(direct) ? direct : '';
  }

  String _versionOf(Map<String, dynamic> data) {
    final tag = '${data['tag_name'] ?? data['version'] ?? ''}'.trim();
    return tag.startsWith('v') ? tag.substring(1) : tag;
  }

  String _notesOf(Map<String, dynamic> data) {
    return '${data['body'] ?? data['notes'] ?? data['changelog'] ?? ''}'.trim();
  }

  String _pageOf(Map<String, dynamic> data) {
    return '${data['html_url'] ?? data['page'] ?? data['url'] ?? ''}'.trim();
  }

  /// GitHub Release 取 assets 里的第一个 APK；自定义清单取 apk / download_url。
  List<String> _downloadUrlsOf(Map<String, dynamic> data) {
    final out = <String>[];

    final assets = data['assets'];
    if (assets is List) {
      for (final a in assets) {
        if (a is! Map) continue;
        final name = '${a['name'] ?? ''}'.toLowerCase();
        if (!name.endsWith('.apk')) continue;
        final url = '${a['browser_download_url'] ?? ''}'.trim();
        if (url.startsWith('https://')) {
          // 前缀由云端下发（自建代理/加速），空串表示直连
          if (defaultGhMirror.isNotEmpty) out.add('$defaultGhMirror$url');
          out.add(url);
        }
        break;
      }
      return _dedupe(out);
    }

    String pick(String key) => '${data[key] ?? ''}'.trim();
    final mirror = pick('mirror').isEmpty
        ? pick('download_mirror')
        : pick('mirror');
    var direct = pick('apk');
    if (direct.isEmpty) direct = pick('download_url');
    if (direct.isEmpty) direct = pick('download');
    if (direct.isEmpty) {
      final page = pick('url');
      if (page.toLowerCase().contains('.apk')) direct = page;
    }
    if (mirror.startsWith('https://')) out.add(mirror);
    if (direct.startsWith('https://')) out.add(direct);
    return _dedupe(out);
  }

  /// 取版本号里的数字段（1.0.1+4143 → [1,0,1,4143]）
  List<int> _numbers(String v) =>
      RegExp(r'\d+').allMatches(v).map((m) => int.parse(m.group(0)!)).toList();

  /// 主版本是否相同（忽略构建号）
  bool _sameCore(String a, String b) {
    final pa = _numbers(a.split('+').first);
    final pb = _numbers(b.split('+').first);
    for (var i = 0; i < pa.length || i < pb.length; i++) {
      final x = i < pa.length ? pa[i] : 0;
      final y = i < pb.length ? pb[i] : 0;
      if (x != y) return false;
    }
    return true;
  }

  /// tag 里的构建号（v1.0.1+4143 → 4143），没有则 0
  int _buildOf(String v) {
    final m = RegExp(r'\+(\d+)').firstMatch(v);
    return m == null ? 0 : int.parse(m.group(1)!);
  }

  List<String> _dedupe(List<String> urls) {
    final seen = <String>{};
    return [
      for (final u in urls)
        if (u.isNotEmpty && seen.add(u)) u,
    ];
  }
}

final updateApiProvider = Provider<UpdateApi>((ref) => UpdateApi());
