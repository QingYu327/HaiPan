import 'dart:async';

import 'package:flutter/material.dart';

import '../../api/update_api.dart';
import '../../api/usage_api.dart';
import '../../theme/ink_tokens.dart';
import '../../util/app_log.dart';
import '../../util/server_config.dart';
import '../../util/update_config.dart';
import '../widgets/app_icons.dart';
import '../widgets/ink_dialog.dart';
import '../widgets/ink_notice.dart';
import '../widgets/ink_page.dart';

/// 更新源与登录通道管理：切换、测速、编辑，并可下发到云端供所有客户端同步。
class TunnelPage extends StatefulWidget {
  const TunnelPage({super.key});

  @override
  State<TunnelPage> createState() => _TunnelPageState();
}

class _TunnelPageState extends State<TunnelPage> {
  late List<TunnelEndpoint> _list;
  late String _active;
  late String _default;

  /// 数据专用入口：客户端自己的云端接口固定走这条（空串=跟随当前入口）
  late String _data;
  late List<UpdateSource> _updates;
  late String _updateDefault;
  final Map<String, int?> _latency = {};
  final Set<String> _testing = {};
  final Map<String, int?> _updateLatency = {};
  final Set<String> _updateTesting = {};
  final UpdateApi _updateApi = UpdateApi();
  bool _busy = false;
  bool _testingAll = false;

  @override
  void initState() {
    super.initState();
    _list = List.of(ServerConfig.endpoints);
    _active = ServerConfig.activeBase;
    _default = _cloudDefaultOf(_list);
    _data = _cloudDataOf(_list);
    _updates = List.of(UpdateConfig.sources);
    _updateDefault = UpdateConfig.defaultUrl;
    WidgetsBinding.instance.addPostFrameCallback((_) => _testAll());
  }

  /// 云端默认入口：优先用同步下来的标记，未同步过则取列表第一条
  String _cloudDefaultOf(List<TunnelEndpoint> list) {
    for (final e in list) {
      if (e.isDefault) return e.base;
    }
    return list.isEmpty ? '' : list.first.base;
  }

  /// 云端指定的数据专用入口（没有则为空）
  String _cloudDataOf(List<TunnelEndpoint> list) {
    for (final e in list) {
      if (e.isData) return e.base;
    }
    return '';
  }

  /// 指定/取消数据专用入口：App 的云端接口固定走这条，教务隧道不受影响
  void _setData(TunnelEndpoint e) {
    final next = _data == e.base ? '' : e.base;
    setState(() {
      _data = next;
      // 同步更新本地 data 标记，避免下次同步被旧的专用线路覆盖
      _list = [
        for (final x in _list)
          TunnelEndpoint(
            name: x.name,
            base: x.base,
            isDefault: x.isDefault,
            isData: next.isNotEmpty && x.base == next,
          ),
      ];
    });
    showInkToast(
      context,
      next.isEmpty ? '已取消数据专用入口，数据将跟随当前通道' : '已设为数据专用：${e.name}，记得「保存到云端」',
    );
  }

  bool _isWorkerEntry(TunnelEndpoint e) =>
      e.host.toLowerCase().endsWith('workers.dev');

  /// 云端分发线路：Cloudflare Worker、腾讯云，以及被指定为数据专用的入口。
  bool _isCloudEntry(TunnelEndpoint e) =>
      _isWorkerEntry(e) ||
      e.host.toLowerCase().endsWith('tcloudbaseapp.com') ||
      e.isData;

  /// 登录通道：排除云端分发与数据专用入口。
  List<TunnelEndpoint> get _loginEntries =>
      _list
          .where((e) => !_isCloudEntry(e) && e.base != _data)
          .toList();

  /// 云端分发：Cloudflare Worker + 腾讯云数据线路，均提供云端业务接口。
  List<TunnelEndpoint> get _cloudEntries =>
      _list.where(_isCloudEntry).toList();

  /// 登录通道内部排序；云端分发线路保持原顺序放到末尾。
  void _moveLogin(int from, int to) {
    final login = List.of(_loginEntries);
    if (from < 0 || from >= login.length || to < 0 || to >= login.length) {
      return;
    }
    final item = login.removeAt(from);
    login.insert(to, item);
    final bases = login.map((e) => e.base).toSet();
    final rest = _list.where((e) => !bases.contains(e.base)).toList();
    setState(() => _list = [...login, ...rest]);
    showInkToast(context, '顺序已调整，记得「保存到云端」');
  }

  Future<void> _testAll({bool silent = false}) async {
    if (_testingAll) return;
    _testingAll = true;
    final logins = List.of(_list);
    final updates = List.of(_updates);
    setState(() {
      for (final e in logins) {
        _testing.add(e.base);
      }
      for (final e in updates) {
        _updateTesting.add(e.url);
      }
    });
    await Future.wait([
      for (final e in logins)
        ServerConfig.ping(e).then((ms) {
          if (!mounted) return;
          setState(() {
            _latency[e.base] = ms;
            _testing.remove(e.base);
          });
        }),
      for (final e in updates)
        _updateApi.testSource(e).then((ms) {
          if (!mounted) return;
          setState(() {
            _updateLatency[e.url] = ms;
            _updateTesting.remove(e.url);
          });
        }),
    ]);
    _testingAll = false;
    AppLog.d(
      '更新',
      '配置测速完成：登录 ${_latency.length} 个，更新源 ${_updateLatency.length} 个',
    );
    if (silent || !mounted) return;
    final okLogin = _list.where((e) => _latency[e.base] != null).length;
    final okUpdate = _updates
        .where((e) => _updateLatency[e.url] != null)
        .length;
    showInkToast(
      context,
      '测速完成：登录通道 $okLogin/${_list.length}，更新源 $okUpdate/${_updates.length}',
    );
  }

  Future<void> _activate(TunnelEndpoint e) async {
    await ServerConfig.setActive(e.base, byUser: true);
    if (!mounted) return;
    setState(() => _active = e.base);
    showInkToast(context, '已切换到 ${e.name}');
  }

  /// 选择云端默认入口：新装/清数据的客户端首次同步后自动使用该入口，
  /// 后续更换线路只需在这里改，不必重新发版。
  void _setDefault(TunnelEndpoint e) {
    setState(() => _default = e.base);
    showInkToast(context, '已设为云端默认：${e.name}，记得「保存到云端」');
  }

  /// 选择云端默认更新源：检查更新时优先尝试，失败再按列表回退。
  void _setUpdateDefault(UpdateSource e) {
    setState(() => _updateDefault = e.url);
    showInkToast(context, '已设为默认更新源：${e.name}，记得「保存到云端」');
  }

  Future<void> _edit([TunnelEndpoint? initial]) async {
    final result = await _editDialog(initial);
    if (result == null) return;
    final next = List.of(_list);
    if (initial == null) {
      next.add(result);
    } else {
      final i = next.indexWhere((e) => e.base == initial.base);
      if (i >= 0) next[i] = result;
      if (_default == initial.base) _default = result.base;
    }
    await ServerConfig.saveLocal(next);
    if (!mounted) return;
    setState(() {
      _list = List.of(ServerConfig.endpoints);
      _active = ServerConfig.activeBase;
      if (!_list.any((x) => x.base == _data)) _data = '';
      _latency.removeWhere((k, _) => !_list.any((e) => e.base == k));
    });
    await _testOne(result);
  }

  Future<void> _testOne(TunnelEndpoint e) async {
    setState(() => _testing.add(e.base));
    final ms = await ServerConfig.ping(e);
    if (!mounted) return;
    setState(() {
      _latency[e.base] = ms;
      _testing.remove(e.base);
    });
  }

  Future<void> _editUpdate([UpdateSource? initial]) async {
    final result = await _editUpdateDialog(initial);
    if (result == null) return;
    final next = List.of(_updates);
    if (initial == null) {
      next.add(result);
    } else {
      final i = next.indexWhere((e) => e.url == initial.url);
      if (i >= 0) next[i] = result;
      if (_updateDefault == initial.url) _updateDefault = result.url;
    }
    await UpdateConfig.saveLocal(next, defaultUrl: _updateDefault);
    if (!mounted) return;
    setState(() {
      _updates = List.of(UpdateConfig.sources);
      _updateDefault = UpdateConfig.defaultUrl;
      _updateLatency.removeWhere((k, _) => !_updates.any((e) => e.url == k));
    });
    await _testOneUpdate(result);
  }

  Future<void> _testOneUpdate(UpdateSource e) async {
    setState(() => _updateTesting.add(e.url));
    final ms = await _updateApi.testSource(e);
    if (!mounted) return;
    setState(() {
      _updateLatency[e.url] = ms;
      _updateTesting.remove(e.url);
    });
  }

  Future<void> _delete(TunnelEndpoint e) async {
    if (_list.length <= 1) {
      showInkToast(context, '至少保留一个入口', error: true);
      return;
    }
    final ok = await showInkDialog(
      context,
      title: '删除入口',
      message: '确定删除「${e.name}」？',
      confirmText: '删除',
      danger: true,
    );
    if (!ok) return;
    final next = _list.where((x) => x.base != e.base).toList();
    await ServerConfig.saveLocal(next);
    if (!mounted) return;
    setState(() {
      _list = List.of(ServerConfig.endpoints);
      _active = ServerConfig.activeBase;
      if (_default == e.base) _default = _cloudDefaultOf(_list);
      if (_data == e.base) _data = '';
    });
  }

  Future<void> _deleteUpdate(UpdateSource e) async {
    if (_updates.length <= 1) {
      showInkToast(context, '至少保留一个更新源', error: true);
      return;
    }
    final ok = await showInkDialog(
      context,
      title: '删除更新源',
      message: '确定删除「${e.name}」？',
      confirmText: '删除',
      danger: true,
    );
    if (!ok) return;
    final next = _updates.where((x) => x.url != e.url).toList();
    var def = _updateDefault;
    if (def == e.url) def = next.first.url;
    await UpdateConfig.saveLocal(next, defaultUrl: def);
    if (!mounted) return;
    setState(() {
      _updates = List.of(UpdateConfig.sources);
      _updateDefault = UpdateConfig.defaultUrl;
    });
  }

  Future<void> _saveCloud() async {
    if (_busy) return;
    setState(() => _busy = true);
    final r = await UsageTracker.saveTunnelEndpoints(
      [
        for (final e in _list) {'name': e.name, 'url': e.base},
      ],
      defaultUrl: _default,
      dataUrl: _data,
      updateSources: [
        for (final e in _updates) {'name': e.name, 'url': e.url},
      ],
      defaultUpdate: _updateDefault,
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (!r.ok) {
      showInkToast(context, '下发失败：${r.error}', error: true);
      return;
    }
    if (!r.updateSynced) {
      showInkToast(context, '登录通道已下发；服务端尚未支持更新源分发，更新源仅本机生效', error: true);
      return;
    }
    showInkToast(context, '已下发到云端：更新源与登录通道');
  }

  Future<void> _syncCloud() async {
    if (_busy) return;
    setState(() => _busy = true);
    await Future.wait([ServerConfig.refresh(), UpdateConfig.refresh()]);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _list = List.of(ServerConfig.endpoints);
      _active = ServerConfig.activeBase;
      _default = _cloudDefaultOf(_list);
      _data = _cloudDataOf(_list);
      _updates = List.of(UpdateConfig.sources);
      _updateDefault = UpdateConfig.defaultUrl;
    });
    showInkToast(
      context,
      '已从云端同步：更新源 ${_updates.length} 个，登录通道 ${_list.length} 个',
    );
    await _testAll(silent: true);
  }

  /// 分区标题行收紧上下留白，减少整页空白
  static const EdgeInsets _headerPadding = EdgeInsets.fromLTRB(
    InkSpacing.xs,
    InkSpacing.l,
    InkSpacing.xs,
    InkSpacing.s,
  );

  /// 分区标题右侧的「添加」圆角卡片按钮
  Widget _addButton({required String tooltip, required VoidCallback onTap}) {
    final scheme = context.scheme;
    return Tooltip(
      message: tooltip,
      child: Material(
        color: scheme.primary.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(InkRadius.control),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: InkSpacing.m - 2,
              vertical: 5,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(AppIcons.add, size: 15, color: scheme.primary),
                const SizedBox(width: 3),
                Text(
                  '添加',
                  style: InkTextStyles.label.copyWith(
                    color: scheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _latencyLabel(String base) {
    final ms = _latency[base];
    if (ms == null) return '不可达';
    return '$ms ms';
  }

  InkTone _latencyTone(String base) {
    final ms = _latency[base];
    if (ms == null) return InkTone.danger;
    if (ms < 300) return InkTone.success;
    return InkTone.warning;
  }

  String _updateLatencyLabel(String url) {
    final ms = _updateLatency[url];
    if (ms == null) return '不可达';
    return '$ms ms';
  }

  InkTone _updateLatencyTone(String url) {
    final ms = _updateLatency[url];
    if (ms == null) return InkTone.danger;
    if (ms < 400) return InkTone.success;
    return InkTone.warning;
  }

  @override
  Widget build(BuildContext context) {
    return InkPageScaffold(
      showBack: true,
      title: '更新与通道',
      // 下拉即从云端同步并重新测速，与其余数据页交互一致
      onRefresh: _syncCloud,
      children: [
        InkSectionHeader(
          title: '更新源',
          padding: _headerPadding,
          trailing: _addButton(tooltip: '添加更新源', onTap: () => _editUpdate()),
        ),
        InkCard(
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              for (var i = 0; i < _updates.length; i++)
                _UpdateRow(
                  entry: _updates[i],
                  isDefault: _updates[i].url == _updateDefault,
                  testing: _updateTesting.contains(_updates[i].url),
                  latency: _updateLatency.containsKey(_updates[i].url)
                      ? (
                          _updateLatencyLabel(_updates[i].url),
                          _updateLatencyTone(_updates[i].url),
                        )
                      : null,
                  showDivider: i < _updates.length - 1,
                  onTest: () => _testOneUpdate(_updates[i]),
                  onSetDefault: () => _setUpdateDefault(_updates[i]),
                  onEdit: () => _editUpdate(_updates[i]),
                  onDelete: () => _deleteUpdate(_updates[i]),
                ),
            ],
          ),
        ),
        InkSectionHeader(
          title: '登录通道',
          padding: _headerPadding,
          trailing: _addButton(tooltip: '添加入口', onTap: () => _edit()),
        ),
        InkCard(
          padding: EdgeInsets.zero,
          child: ReorderableListView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            buildDefaultDragHandles: false,
            itemCount: _loginEntries.length,
            onReorderItem: (oldIndex, newIndex) {
              if (oldIndex == newIndex) return;
              _moveLogin(oldIndex, newIndex);
            },
            // 拖动中的卡片抬起来一点，避免和下面的行糊在一起
            proxyDecorator: (child, index, animation) => Material(
              color: context.ink.cardFill,
              elevation: 6,
              borderRadius: BorderRadius.circular(InkRadius.card),
              clipBehavior: Clip.antiAlias,
              child: child,
            ),
            itemBuilder: (context, i) {
              final e = _loginEntries[i];
              return _EndpointRow(
                key: ValueKey(e.base),
                entry: e,
                active: e.base == _active,
                isDefault: e.base == _default,
                isData: false,
                testing: _testing.contains(e.base),
                latency: _latency.containsKey(e.base)
                    ? (_latencyLabel(e.base), _latencyTone(e.base))
                    : null,
                showDivider: i < _loginEntries.length - 1,
                onTap: () => _activate(e),
                onTest: () => _testOne(e),
                onSetDefault: () => _setDefault(e),
                onSetData: () => _setData(e),
                onEdit: () => _edit(e),
                onDelete: () => _delete(e),
                onMoveUp: i > 0 ? () => _moveLogin(i, i - 1) : null,
                onMoveDown: i < _loginEntries.length - 1
                    ? () => _moveLogin(i, i + 1)
                    : null,
                dragHandle: ReorderableDragStartListener(
                  index: i,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 2,
                      vertical: 6,
                    ),
                    child: Icon(
                      Icons.drag_handle_rounded,
                      size: 18,
                      color: context.ink.secondaryLabel,
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        InkSectionHeader(title: '云端分发', padding: _headerPadding),
        if (_cloudEntries.isNotEmpty)
          InkCard(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                for (var i = 0; i < _cloudEntries.length; i++)
                  _EndpointRow(
                    key: ValueKey(_cloudEntries[i].base),
                    entry: _cloudEntries[i],
                    active: false,
                    isDefault: _cloudEntries[i].base == _default,
                    isData: _cloudEntries[i].isData,
                    testing: _testing.contains(_cloudEntries[i].base),
                    latency: _latency.containsKey(_cloudEntries[i].base)
                        ? (
                            _latencyLabel(_cloudEntries[i].base),
                            _latencyTone(_cloudEntries[i].base),
                          )
                        : null,
                    showDivider: i < _cloudEntries.length - 1,
                    onTap: () => _activate(_cloudEntries[i]),
                    onTest: () => _testOne(_cloudEntries[i]),
                    onSetDefault: () => _setDefault(_cloudEntries[i]),
                    onSetData: () => _setData(_cloudEntries[i]),
                    onEdit: () => _edit(_cloudEntries[i]),
                    onDelete: () => _delete(_cloudEntries[i]),
                  ),
              ],
            ),
          ),
        if (_cloudEntries.isNotEmpty) const SizedBox(height: InkSpacing.s),
        InkCard(
          padding: const EdgeInsets.all(InkSpacing.m),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FilledButton.icon(
                onPressed: _busy ? null : _saveCloud,
                icon: const Icon(AppIcons.upload, size: 18),
                label: Text(_busy ? '处理中' : '保存到云端'),
              ),
              const SizedBox(height: InkSpacing.s),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _testingAll ? null : _testAll,
                      icon: const Icon(AppIcons.refresh, size: 18),
                      label: const Text('全部测速'),
                    ),
                  ),
                  const SizedBox(width: InkSpacing.s),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _busy ? null : _syncCloud,
                      icon: const Icon(AppIcons.download, size: 18),
                      label: const Text('从云端同步'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<TunnelEndpoint?> _editDialog(TunnelEndpoint? initial) async {
    // 不持有外部 controller：弹窗退场动画期间输入框仍在 build，
    // 若在 await 返回后立即 dispose 会触发依赖断言崩溃。
    var name = initial?.name ?? '';
    var url = initial?.base ?? 'https://';
    return showDialog<TunnelEndpoint>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(initial == null ? '添加入口' : '编辑入口'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              initialValue: name,
              onChanged: (v) => name = v,
              decoration: const InputDecoration(
                labelText: '名称',
                hintText: '如：备用通道',
              ),
            ),
            const SizedBox(height: InkSpacing.m),
            TextFormField(
              initialValue: url,
              onChanged: (v) => url = v,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: '地址',
                hintText: 'https://api.example.com',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () {
              final base = ServerConfig.parseBase(url);
              if (base == null) {
                showInkToast(ctx, '地址需为 https:// 开头', error: true);
                return;
              }
              final entry = TunnelEndpoint(
                name: name.trim().isEmpty ? Uri.parse(base).host : name.trim(),
                base: base,
              );
              if (!entry.isTcpLink) {
                showInkToast(ctx, '登录通道只支持 TCP 直连地址', error: true);
                return;
              }
              Navigator.pop(ctx, entry);
            },
            child: const Text('保存'),
          ),
        ],
      ),
    );
  }

  Future<UpdateSource?> _editUpdateDialog(UpdateSource? initial) async {
    var name = initial?.name ?? '';
    var url = initial?.url ?? 'https://';
    return showDialog<UpdateSource>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(initial == null ? '添加更新源' : '编辑更新源'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextFormField(
              initialValue: name,
              onChanged: (v) => name = v,
              decoration: const InputDecoration(
                labelText: '名称',
                hintText: '如：自建下载',
              ),
            ),
            const SizedBox(height: InkSpacing.m),
            TextFormField(
              initialValue: url,
              onChanged: (v) => url = v,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: '地址',
                hintText: 'https://example.com/HaiPan-2.0.1+4204.apk',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () {
              final target = UpdateConfig.parseUrl(url);
              if (target == null) {
                showInkToast(ctx, '请填写 https:// 开头的完整地址', error: true);
                return;
              }
              if (target.toLowerCase().contains('.apk') &&
                  UpdateConfig.apkVersionOf(target).isEmpty) {
                showInkToast(
                  ctx,
                  '直链文件名需带版本号，如 HaiPan-2.0.1+4204-arm64.apk',
                  error: true,
                );
                return;
              }
              final entry = UpdateSource(
                name: name.trim().isEmpty
                    ? Uri.parse(target).host
                    : name.trim(),
                url: target,
              );
              Navigator.pop(ctx, entry);
            },
            child: const Text('保存'),
          ),
        ],
      ),
    );
  }
}

/// 更新源行：显示默认标记、延迟与更多操作。
class _UpdateRow extends StatelessWidget {
  const _UpdateRow({
    required this.entry,
    required this.isDefault,
    required this.testing,
    required this.latency,
    required this.showDivider,
    required this.onTest,
    required this.onSetDefault,
    required this.onEdit,
    required this.onDelete,
  });

  final UpdateSource entry;
  final bool isDefault;
  final bool testing;
  final (String, InkTone)? latency;
  final bool showDivider;
  final VoidCallback onTest;
  final VoidCallback onSetDefault;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    final ink = context.ink;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            InkSpacing.l,
            InkSpacing.m,
            InkSpacing.xs,
            InkSpacing.m,
          ),
          child: Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(InkRadius.control),
                ),
                child: Icon(AppIcons.update, size: 18, color: scheme.primary),
              ),
              const SizedBox(width: InkSpacing.m),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            entry.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: context.tsBodyStrong,
                          ),
                        ),
                        if (entry.isApkLink) ...[
                          const SizedBox(width: InkSpacing.xs),
                          const InkTag(text: '直链', tone: InkTone.info),
                        ],
                        if (isDefault) ...[
                          const SizedBox(width: InkSpacing.xs),
                          const InkTag(text: '默认', tone: InkTone.neutral),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      entry.url,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.tsSecondary,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: InkSpacing.xs),
              if (testing)
                SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: scheme.primary,
                  ),
                )
              else if (latency != null)
                InkTag(text: latency!.$1, tone: latency!.$2),
              PopupMenuButton<String>(
                icon: Icon(AppIcons.more, size: 20, color: ink.secondaryLabel),
                onSelected: (v) {
                  if (v == 'test') onTest();
                  if (v == 'default') onSetDefault();
                  if (v == 'edit') onEdit();
                  if (v == 'delete') onDelete();
                },
                itemBuilder: (_) => [
                  const PopupMenuItem(value: 'test', child: Text('测速')),
                  if (!isDefault)
                    const PopupMenuItem(value: 'default', child: Text('设为默认')),
                  const PopupMenuItem(value: 'edit', child: Text('编辑')),
                  const PopupMenuItem(value: 'delete', child: Text('删除')),
                ],
              ),
            ],
          ),
        ),
        if (showDivider)
          Padding(
            padding: const EdgeInsets.only(
              left: InkSpacing.l + 34 + InkSpacing.m,
              right: InkSpacing.l,
            ),
            child: Divider(
              height: 1,
              thickness: InkStroke.hairline,
              color: ink.hairline,
            ),
          ),
      ],
    );
  }
}

/// 入口行：整行可点切换，右侧显示延迟与更多操作。
class _EndpointRow extends StatelessWidget {
  const _EndpointRow({
    super.key,
    required this.entry,
    required this.active,
    required this.isDefault,
    required this.isData,
    required this.testing,
    required this.latency,
    required this.showDivider,
    required this.onTap,
    required this.onTest,
    required this.onSetDefault,
    required this.onSetData,
    required this.onEdit,
    required this.onDelete,
    this.onMoveUp,
    this.onMoveDown,
    this.dragHandle,
  });

  final TunnelEndpoint entry;
  final bool active;
  final bool isDefault;
  final bool isData;
  final bool testing;
  final (String, InkTone)? latency;
  final bool showDivider;
  final VoidCallback onTap;
  final VoidCallback onTest;
  final VoidCallback onSetDefault;
  final VoidCallback onSetData;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final VoidCallback? onMoveUp;
  final VoidCallback? onMoveDown;

  /// 拖拽手柄：按住它直接调整线路优先级。
  final Widget? dragHandle;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    final ink = context.ink;
    final accent = active ? ink.success : scheme.primary;
    return Column(
      children: [
        Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onTap,
            child: ColoredBox(
              color: active
                  ? scheme.primary.withValues(alpha: 0.06)
                  : Colors.transparent,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  InkSpacing.l,
                  InkSpacing.m,
                  InkSpacing.xs,
                  InkSpacing.m,
                ),
                child: Row(
                  children: [
                    Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(InkRadius.control),
                      ),
                      child: Icon(AppIcons.bolt, size: 18, color: accent),
                    ),
                    const SizedBox(width: InkSpacing.m),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  entry.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: context.tsBodyStrong,
                                ),
                              ),
                              if (active) ...[
                                const SizedBox(width: InkSpacing.xs),
                                Icon(
                                  AppIcons.check,
                                  size: 16,
                                  color: ink.success,
                                ),
                              ],
                              if (isDefault) ...[
                                const SizedBox(width: InkSpacing.xs),
                                const InkTag(text: '默认', tone: InkTone.neutral),
                              ],
                              if (isData) ...[
                                const SizedBox(width: InkSpacing.xs),
                                const InkTag(text: '数据', tone: InkTone.info),
                              ],
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            entry.base,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: context.tsSecondary,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: InkSpacing.xs),
                    if (testing)
                      SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: scheme.primary,
                        ),
                      )
                    else if (latency != null)
                      InkTag(text: latency!.$1, tone: latency!.$2),
                    ?dragHandle,
                    PopupMenuButton<String>(
                      icon: Icon(
                        AppIcons.more,
                        size: 20,
                        color: ink.secondaryLabel,
                      ),
                      onSelected: (v) {
                        if (v == 'test') onTest();
                        if (v == 'default') onSetDefault();
                        if (v == 'data') onSetData();
                        if (v == 'edit') onEdit();
                        if (v == 'delete') onDelete();
                        if (v == 'up') onMoveUp?.call();
                        if (v == 'down') onMoveDown?.call();
                      },
                      itemBuilder: (_) => [
                        const PopupMenuItem(value: 'test', child: Text('测速')),
                        if (onMoveUp != null)
                          const PopupMenuItem(value: 'up', child: Text('上移')),
                        if (onMoveDown != null)
                          const PopupMenuItem(value: 'down', child: Text('下移')),
                        if (!isDefault)
                          const PopupMenuItem(
                            value: 'default',
                            child: Text('设为云端默认'),
                          ),
                        PopupMenuItem(
                          value: 'data',
                          child: Text(isData ? '取消数据专用' : '设为数据专用'),
                        ),
                        const PopupMenuItem(value: 'edit', child: Text('编辑')),
                        const PopupMenuItem(value: 'delete', child: Text('删除')),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (showDivider)
          Padding(
            padding: const EdgeInsets.only(
              left: InkSpacing.l + 34 + InkSpacing.m,
              right: InkSpacing.l,
            ),
            child: Divider(
              height: 1,
              thickness: InkStroke.hairline,
              color: ink.hairline,
            ),
          ),
      ],
    );
  }
}
