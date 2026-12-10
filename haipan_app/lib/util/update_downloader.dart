import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_log.dart';

enum UpdateDownloadStatus { idle, running, success, failed }

/// 下载状态：页面只读，真正的下载由系统 DownloadManager 执行，
/// 因此退出更新页、切后台都不会中断，通知栏会持续显示进度。
class UpdateDownloadState {
  const UpdateDownloadState({
    this.status = UpdateDownloadStatus.idle,
    this.version = '',
    this.downloaded = 0,
    this.total = 0,
    this.error,
    this.fromCache = false,
  });

  final UpdateDownloadStatus status;
  final String version;
  final int downloaded;
  final int total;
  final String? error;

  /// 是否为恢复上一次未完成的下载（仅用于提示文案）
  final bool fromCache;

  double get progress {
    if (total > 0) return (downloaded / total).clamp(0.0, 1.0);
    return 0;
  }

  bool get active => status == UpdateDownloadStatus.running;
}

class UpdateDownloader {
  UpdateDownloader._();

  static final UpdateDownloader instance = UpdateDownloader._();

  static const MethodChannel _ch = MethodChannel('cn.gdou.xiuhong/install');
  static const String _kId = 'update.download_id';
  static const String _kVersion = 'update.download_version';
  static const String _kSha = 'update.download_sha';

  final ValueNotifier<UpdateDownloadState> state = ValueNotifier(
    const UpdateDownloadState(),
  );

  int? _id;
  Timer? _timer;
  List<String> _candidates = const [];
  int _candidateIndex = 0;
  String _version = '';
  String _sha256 = '';
  bool _resumed = false;

  /// 页面进入时调用：若上次下载仍在系统队列里，恢复进度与安装入口。
  Future<void> resume() async {
    if (_resumed) return;
    _resumed = true;
    final p = await SharedPreferences.getInstance();
    final id = p.getInt(_kId) ?? 0;
    if (id <= 0) return;
    final version = p.getString(_kVersion) ?? '';
    _id = id;
    _version = version;
    _sha256 = p.getString(_kSha) ?? '';
    final q = await _query(id);
    if (q == null) {
      await _clearStored();
      return;
    }
    if (q.status == _statusSuccessful) {
      await _finishSuccess(q.total, q.downloaded, fromCache: true);
    } else if (q.status == _statusRunning || q.status == _statusPending) {
      state.value = UpdateDownloadState(
        status: UpdateDownloadStatus.running,
        version: version,
        downloaded: q.downloaded,
        total: q.total,
        fromCache: true,
      );
      _startPolling();
    } else if (q.status == _statusFailed) {
      await _clearStored();
    }
  }

  /// 开始下载，按顺序尝试候选地址（镜像优先，失败回退直连）。
  /// [sha256] 为更新包指纹，下载完成后立即校验，不一致直接作废。
  Future<void> start(
    String version,
    List<String> urls, {
    String sha256 = '',
  }) async {
    final list = urls.where((u) => u.isNotEmpty).toList();
    if (list.isEmpty) return;
    if (state.value.status == UpdateDownloadStatus.running) return;
    _candidates = list;
    _candidateIndex = 0;
    _version = version;
    _sha256 = sha256;
    state.value = UpdateDownloadState(
      status: UpdateDownloadStatus.running,
      version: version,
    );
    _resumed = true;
    await _enqueueCurrent();
  }

  Future<void> _enqueueCurrent() async {
    final url = _candidates[_candidateIndex];
    try {
      AppLog.d('更新', '系统下载开始：$url');
      final id = await _ch.invokeMethod<int>('startUpdateDownload', {
        'url': url,
        'filename': 'haipan_update.apk',
        'title': '海畔 v$_version',
      });
      if (id == null || id <= 0) throw StateError('下载任务创建失败');
      _id = id;
      final p = await SharedPreferences.getInstance();
      await p.setInt(_kId, id);
      await p.setString(_kVersion, _version);
      await p.setString(_kSha, _sha256);
      _startPolling();
    } catch (e) {
      AppLog.w('更新', '$url 启动失败：${AppLog.brief(e)}');
      await _tryNext('下载启动失败');
    }
  }

  Future<void> _tryNext(String reason) async {
    _candidateIndex++;
    if (_candidateIndex < _candidates.length) {
      await _enqueueCurrent();
      return;
    }
    _timer?.cancel();
    state.value = UpdateDownloadState(
      status: UpdateDownloadStatus.failed,
      version: _version,
      error: reason,
    );
    await _clearStored();
  }

  void _startPolling() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(milliseconds: 600), (_) async {
      final id = _id;
      if (id == null) return;
      final q = await _query(id);
      if (q == null) {
        await _tryNext('下载任务已丢失');
        return;
      }
      final cur = state.value;
      if (q.status == _statusSuccessful) {
        _timer?.cancel();
        await _finishSuccess(q.total, q.downloaded, fromCache: cur.fromCache);
        return;
      }
      if (q.status == _statusFailed) {
        _timer?.cancel();
        await _tryNext('下载失败');
        return;
      }
      state.value = UpdateDownloadState(
        status: UpdateDownloadStatus.running,
        version: _version,
        downloaded: q.downloaded,
        total: q.total,
        fromCache: cur.fromCache,
      );
    });
  }

  /// 下载成功后的收尾：先校验指纹，通过才允许拉起安装。
  Future<void> _finishSuccess(
    int total,
    int downloaded, {
    bool fromCache = false,
  }) async {
    final ok = await _verifyDigest();
    if (!ok) {
      state.value = UpdateDownloadState(
        status: UpdateDownloadStatus.failed,
        version: _version,
        error: '更新包校验失败，请重新下载',
      );
      await _clearStored();
      return;
    }
    state.value = UpdateDownloadState(
      status: UpdateDownloadStatus.success,
      version: _version,
      downloaded: total > 0 ? total : downloaded,
      total: total,
      fromCache: fromCache,
    );
    AppLog.d('更新', '下载完成 v$_version');
  }

  /// 校验下载好的安装包；源没给指纹时跳过（老清单没有 sha256）。
  Future<bool> _verifyDigest() async {
    final id = _id;
    final expected = _sha256;
    if (id == null || expected.isEmpty) return true;
    try {
      final ok = await _ch.invokeMethod<bool>('verifyUpdateDownload', {
        'id': id,
        'sha256': expected,
      });
      if (ok != true) AppLog.w('更新', '更新包指纹不符，已删除下载');
      return ok == true;
    } on MissingPluginException {
      // 旧原生实现没有该方法：按可用性优先，放行但留痕
      AppLog.w('更新', '原生侧不支持指纹校验，已跳过');
      return true;
    } catch (e) {
      AppLog.w('更新', '更新包校验异常：${AppLog.brief(e)}');
      return false;
    }
  }

  /// 下载完成后拉起系统安装器
  Future<bool> install() async {
    final id = _id;
    if (id == null) return false;
    try {
      final ok = await _ch.invokeMethod<bool>('installDownloaded', {'id': id});
      return ok == true;
    } catch (e) {
      AppLog.w('更新', '拉起安装失败：${AppLog.brief(e)}');
      return false;
    }
  }

  Future<void> cancel() async {
    final id = _id;
    _timer?.cancel();
    if (id != null) {
      try {
        await _ch.invokeMethod('cancelUpdateDownload', {'id': id});
      } catch (_) {}
    }
    _id = null;
    state.value = const UpdateDownloadState();
    await _clearStored();
    AppLog.d('更新', '下载已取消');
  }

  Future<void> _clearStored() async {
    _id = null;
    final p = await SharedPreferences.getInstance();
    await p.remove(_kId);
    await p.remove(_kVersion);
    await p.remove(_kSha);
  }

  Future<_DownloadQuery?> _query(int id) async {
    try {
      final r = await _ch.invokeMapMethod<String, dynamic>(
        'queryUpdateDownload',
        {'id': id},
      );
      if (r == null) return null;
      final status = (r['status'] as num?)?.toInt() ?? -1;
      if (status < 0) return null;
      return _DownloadQuery(
        status: status,
        downloaded: (r['downloaded'] as num?)?.toInt() ?? 0,
        total: (r['total'] as num?)?.toInt() ?? 0,
      );
    } catch (_) {
      return null;
    }
  }
}

class _DownloadQuery {
  const _DownloadQuery({
    required this.status,
    required this.downloaded,
    required this.total,
  });

  final int status;
  final int downloaded;
  final int total;
}

// DownloadManager 状态常量
const int _statusPending = 1;
const int _statusRunning = 2;
const int _statusSuccessful = 8;
const int _statusFailed = 16;
