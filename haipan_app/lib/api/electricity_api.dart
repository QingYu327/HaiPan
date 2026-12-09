import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../debug/demo_data.dart';
import '../providers/settings_provider.dart';
import '../util/app_log.dart';
import '../util/local_cache.dart';
import '../util/school_config.dart';
import '../util/secure_store.dart';

const _viewCacheKey = 'elec_view';
const _usageCachePrefix = 'elec_usage_';
/// 广东海洋大学后勤电费（cz.gdou.edu.cn）查询。
///
/// 身份链路：姓名 + 学号 + 一卡通密码走 [xkplogin] 校验身份，
/// 再用学号查 [getMeterInfoallmatch] 拿到已绑定宿舍，最后查表状态。
/// 密码只用于本次校验，不落盘；查询令牌按有效期缓存在本机。
class ElectricityApi {
  ElectricityApi._();

  static const _base = SchoolConfig.electricityApiBase;

  /// 厂商 H5 前端内置的查询账号（与个人身份无关，仅用于调用电费接口）。
  /// 明文不放在 Dart 里：由原生侧按字节还原后通过通道交给这里，
  /// 反编译 libapp.so 搜不到整串。
  static const MethodChannel _crypto = MethodChannel('cn.gdou.xiuhong/crypto');
  static String _queryUser = '';
  static String _queryKey = '';
  static Future<void>? _credLoading;

  static Future<void> _ensureCredential() {
    if (_queryUser.isNotEmpty && _queryKey.isNotEmpty) {
      return Future<void>.value();
    }
    return _credLoading ??= _loadCredential().whenComplete(() {
      _credLoading = null;
    });
  }

  static Future<void> _loadCredential() async {
    try {
      final r = await _crypto.invokeMapMethod<String, String>('elecCredential');
      _queryUser = r?['user'] ?? '';
      _queryKey = r?['key'] ?? '';
    } catch (e) {
      AppLog.w('电费', '读取电费查询凭证失败：$e');
    }
    if (_queryUser.isEmpty || _queryKey.isEmpty) {
      throw ElectricityException('电费查询组件不可用，请更新到最新版本');
    }
    AppLog.d('电费', '查询凭证已就绪');
  }

  /// 刷新额度：切到生活页会自动刷一次（带间隔防抖），另有 5 次手动机会。
  static const int manualDailyLimit = 5;
  static const String _manualDayPref = 'elec_manual_day';
  static const String _manualCountPref = 'elec_manual_count';

  /// 自动刷新的最小间隔：快速来回切页签时不再重复打电表接口
  static const Duration autoRefreshGap = Duration(minutes: 5);

  static String _today() {
    final n = DateTime.now();
    final m = n.month.toString().padLeft(2, '0');
    final d = n.day.toString().padLeft(2, '0');
    return '${n.year}-$m-$d';
  }

  /// 今天还剩几次手动刷新
  static Future<int> manualLeft() async {
    final p = await SharedPreferences.getInstance();
    if (p.getString(_manualDayPref) != _today()) return manualDailyLimit;
    final used = p.getInt(_manualCountPref) ?? 0;
    final left = manualDailyLimit - used;
    return left < 0 ? 0 : left;
  }

  /// 消耗一次手动额度；用完返回 false
  static Future<bool> takeManualRefresh() async {
    final p = await SharedPreferences.getInstance();
    final day = _today();
    final used = p.getString(_manualDayPref) == day
        ? (p.getInt(_manualCountPref) ?? 0)
        : 0;
    if (used >= manualDailyLimit) return false;
    await p.setString(_manualDayPref, day);
    await p.setInt(_manualCountPref, used + 1);
    return true;
  }

  static final Dio _dio = Dio(
    BaseOptions(
      baseUrl: _base,
      connectTimeout: const Duration(seconds: 12),
      receiveTimeout: const Duration(seconds: 15),
      headers: const {'Referer': '${SchoolConfig.electricityBase}/'},
      responseType: ResponseType.plain,
    ),
  );

  static String _sign(String time, String num) {
    final raw = 'userName=$_queryUser&time=$time&num=$num&key=$_queryKey';
    return sha256.convert(utf8.encode(raw)).toString();
  }

  static String _mask(String phone) =>
      phone.length <= 4 ? '****' : '****${phone.substring(phone.length - 4)}';

  /// 校验一卡通身份：失败时抛出可读错误
  static Future<void> verifyIdentity({
    required String name,
    required String phone,
    required String password,
  }) async {
    final res = await _dio.post<dynamic>(
      '/app/xcx/xkplogin',
      data: jsonEncode({
        'outid': phone,
        'ecardPassword': password,
        'name': name,
      }),
      options: Options(contentType: Headers.jsonContentType),
    );
    final map = _asMap(res.data);
    if (_code(map) != 0) {
      final msg = _msg(map, '姓名、学号或一卡通密码不正确');
      AppLog.w('电费', '身份校验失败 ${_mask(phone)}：$msg');
      throw ElectricityException(msg);
    }
    AppLog.d('电费', '身份校验通过 ${_mask(phone)}');
  }

  /// 获取查询令牌；[force] 时忽略本机缓存
  static Future<(String, DateTime)> _token({bool force = false}) async {
    final p = await SharedPreferences.getInstance();
    if (!force) {
      final token = p.getString('elec_token') ?? '';
      final expire = p.getInt('elec_expire') ?? 0;
      if (token.isNotEmpty &&
          DateTime.now().millisecondsSinceEpoch < expire - 3600 * 1000) {
        return (token, DateTime.fromMillisecondsSinceEpoch(expire));
      }
    }
    final time = (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString();
    final nonce = (1000 + DateTime.now().microsecond % 9000).toString();
    await _ensureCredential();
    final res = await _dio.post<dynamic>(
      '/app/xcx/login',
      data: {
        'userName': _queryUser,
        'time': time,
        'num': nonce,
        'sign': _sign(time, nonce),
      },
      options: Options(contentType: Headers.formUrlEncodedContentType),
    );
    final map = _asMap(res.data);
    if (_code(map) != 0) {
      throw ElectricityException(_msg(map, '电费服务暂时不可用'));
    }
    final token = _str(map['token']);
    final expireSec = (map['expire'] as num?)?.toInt() ?? 604800;
    final expire = DateTime.now().add(Duration(seconds: expireSec));
    await p.setString('elec_token', token);
    await p.setInt('elec_expire', expire.millisecondsSinceEpoch);
    AppLog.d('电费', '查询令牌已刷新，有效期至 $expire');
    return (token, expire);
  }

  /// 预取查询令牌，供登录链路与身份校验并行执行。
  static Future<String> prefetchToken() async => (await _token()).$1;

  /// 用学号查已绑定宿舍；同时返回表状态。
  /// 宿舍号会按学号缓存，之后刷新只查一次表状态。
  static Future<ElectricityView> query({
    required String name,
    required String phone,
    bool force = false,
    String? prefetchedToken,
  }) async {
    final sw = Stopwatch()..start();
    AppLog.d('电费', '查询开始 ${_mask(phone)}${force ? '（强制）' : ''}');
    final token = prefetchedToken ?? (await _token(force: force)).$1;
    final p = await SharedPreferences.getInstance();
    var roomId = '';
    var roomName = '';
    var comAddress = '';
    var leftMoneyFallback = '';
    if (!force && p.getString('elec_room_phone') == phone) {
      roomId = p.getString('elec_room_id') ?? '';
      roomName = p.getString('elec_room_name') ?? '';
      comAddress = p.getString('elec_com_address') ?? '';
      leftMoneyFallback = p.getString('elec_room_money') ?? '';
      // 旧版本缓存没有 comaddress，必须重新取一次宿舍信息
      if (roomId.isEmpty || comAddress.isEmpty) {
        roomId = '';
        roomName = '';
        comAddress = '';
      }
    }
    if (roomId.isEmpty) {
      final rooms = await _dio.get<dynamic>(
        '/app/xcx/meterinfo/getMeterInfoallmatch',
        queryParameters: {'token': token, 'phone': phone, 'type': '0'},
      );
      final roomMap = _asMap(rooms.data);
      if (_code(roomMap) != 0) {
        throw ElectricityException(_msg(roomMap, '查询宿舍失败'));
      }
      final list = (roomMap['data'] as List?) ?? const [];
      if (list.isEmpty) {
        throw ElectricityException('该学号尚未绑定宿舍，请先在后勤大厅完成绑定');
      }
      final first = Map<String, dynamic>.from(list.first as Map);
      roomId = _str(first['roomID']);
      roomName = _str(first['piplineName']);
      if (roomName.isEmpty) roomName = _str(first['buildingName']);
      // 能耗/充值接口使用小写 comaddress
      comAddress = _str(first['comaddress']);
      leftMoneyFallback = _str(first['leftMoney']);
      await p.setString('elec_room_phone', phone);
      await p.setString('elec_room_id', roomId);
      await p.setString('elec_room_name', roomName);
      await p.setString('elec_com_address', comAddress);
      await p.setString('elec_room_money', leftMoneyFallback);
    }

    final status = await _dio.get<dynamic>(
      '/app/xcx/meterinfo/getMeterStatus1',
      queryParameters: {'token': token, 'buildingID': roomId},
    );
    final stMap = _asMap(status.data);
    if (_code(stMap) != 0) {
      throw ElectricityException(_msg(stMap, '读取电表状态失败'));
    }
    final stList = (stMap['data'] as List?) ?? const [];
    final st = stList.isEmpty
        ? const <String, dynamic>{}
        : Map<String, dynamic>.from(stList.first as Map);

    final view = ElectricityView(
      name: name,
      phone: phone,
      roomName: roomName,
      roomId: roomId,
      comAddress: comAddress,
      leftMoney: _str(st['leftMoney']).isEmpty
          ? leftMoneyFallback
          : _str(st['leftMoney']),
      remaining: _str(st['remaining']),
      price: _str(st['price']),
      meterData: _str(st['meterData']),
      preUseDay: _str(st['preUseDay']),
      meterStatus: _str(st['meterStatus']),
      onlineStatus: _str(st['onlineStatus']),
      updatedAt: _str(st['updateDateTime']),
    );
    AppLog.d(
      '电费',
      '查询完成（${sw.elapsedMilliseconds}ms）'
          '${view.roomName.isEmpty ? '' : ' ${view.roomName}'}'
          '${view.leftMoney.isEmpty ? '' : ' 余额 ¥${view.leftMoney}'}',
    );
    return view;
  }

  /// 近 [days] 天日用电（跨月自动多取一个月），以及今年的充值流水。
  static Future<ElectricityUsage> fetchUsage({
    required String buildingId,
    required String comAddress,
    int days = 14,
  }) async {
    if (buildingId.isEmpty || comAddress.isEmpty) {
      return const ElectricityUsage(days: [], recharges: []);
    }
    final (token, _) = await _token();
    final now = DateTime.now();
    final months = <DateTime>[DateTime(now.year, now.month)];
    if (now.day < days) {
      months.add(DateTime(now.year, now.month - 1));
    }
    final allDays = <ElecDayUse>[];
    for (final m in months) {
      final ym = '${m.year}-${m.month.toString().padLeft(2, '0')}';
      try {
        final res = await _dio.get<dynamic>(
          '/app/xcx/meterinfo/getDayUseEnergy1',
          queryParameters: {
            'token': token,
            'buildingID': buildingId,
            'comAddress': comAddress,
            'yearMonth': ym,
            'row': '50',
            'page': '1',
          },
        );
        final map = _asMap(res.data);
        for (final raw in (map['data'] as List?) ?? const []) {
          final x = Map<String, dynamic>.from(raw as Map);
          final day = _str(x['day']);
          if (day.length < 8) continue;
          allDays.add(
            ElecDayUse(
              date: day,
              kwh: double.tryParse(_str(x['useData'])) ?? 0,
              money: double.tryParse(_str(x['useMoney'])) ?? 0,
            ),
          );
        }
      } catch (_) {
        // 单月失败不阻塞其他数据
      }
    }
    allDays.sort((a, b) => a.date.compareTo(b.date));
    final recent = allDays.length > days
        ? allDays.sublist(allDays.length - days)
        : allDays;

    final recharges = <ElecRecharge>[];
    try {
      final res = await _dio.get<dynamic>(
        '/app/xcx/meterinfo/geRechargeRecord4gdhy',
        queryParameters: {
          'token': token,
          'buildingID': buildingId,
          'comaddress': comAddress,
          'year': '${now.year}',
          'row': '1000',
          'page': '1',
        },
      );
      final map = _asMap(res.data);
      for (final raw in (map['data'] as List?) ?? const []) {
        final x = Map<String, dynamic>.from(raw as Map);
        recharges.add(
          ElecRecharge(
            time: _str(x['rechargeTime']),
            mode: _str(x['rechargeMode']),
            type: _str(x['rechargeType']),
            no: _str(x['rechargeNo']),
            user: _str(x['rechargeUserName']),
            money: double.tryParse(_str(x['rechargeMoney'])) ?? 0,
            kwh: double.tryParse(_str(x['purchasedEnergyAmount'])),
          ),
        );
      }
    } catch (_) {}
    return ElectricityUsage(days: recent, recharges: recharges);
  }

  static Map<String, dynamic> _asMap(dynamic data) {
    try {
      final text = data is String ? data : jsonEncode(data);
      final decoded = jsonDecode(text);
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {}
    throw ElectricityException('电费服务返回异常，请稍后再试');
  }

  static int _code(Map<String, dynamic> map) =>
      (map['code'] as num?)?.toInt() ?? -1;

  static String _msg(Map<String, dynamic> map, String fallback) {
    final m = _str(map['msg']);
    return m.isEmpty || m == 'success' ? fallback : _cleanMsg(m);
  }

  /// 外包接口会拼「一卡通授权接口提示：WX_YKTQZ0104,认证失败…」，
  /// 去掉提示前缀与错误码，只留可读原因。
  static String _cleanMsg(String raw) {
    final s = raw.trim();
    final wrapped = RegExp(r'^.*?提示[：:]\s*[A-Za-z0-9_]+[,，]\s*').firstMatch(s);
    if (wrapped != null) {
      final rest = s.substring(wrapped.end).trim();
      if (rest.isNotEmpty) return rest;
    }
    return s;
  }

  static String _str(Object? v) => v == null ? '' : v.toString();

  static Future<(String, String)> savedAccount() async {
    final p = await SharedPreferences.getInstance();
    return (p.getString('elec_name') ?? '', p.getString('elec_phone') ?? '');
  }

  /// 保存账号；密码用 Keystore 加密存储，仅用于自动续登
  static Future<void> saveAccount(
    String name,
    String phone, {
    String password = '',
  }) async {
    final p = await SharedPreferences.getInstance();
    await p.setString('elec_name', name);
    await p.setString('elec_phone', phone);
    if (password.isNotEmpty) {
      await SecureStore.put('elec_password', password);
    }
  }

  /// 自动续登：本机加密保存过完整凭据时静默重新校验
  static Future<(String, String, String)?> restoreCredential() async {
    final (name, phone) = await savedAccount();
    if (name.isEmpty || phone.isEmpty) return null;
    final pwd = await SecureStore.get('elec_password') ?? '';
    if (pwd.isEmpty) return null;
    return (name, phone, pwd);
  }

  static Future<void> clearAccount() async {
    final p = await SharedPreferences.getInstance();
    for (final k in [
      'elec_name',
      'elec_phone',
      'elec_token',
      'elec_expire',
      'elec_room_phone',
      'elec_room_id',
      'elec_room_name',
      'elec_com_address',
      'elec_room_money',
    ]) {
      await p.remove(k);
    }
    await LocalCache.remove(_viewCacheKey);
    await LocalCache.removeWhere((k) => k.startsWith(_usageCachePrefix));
    await SecureStore.del('elec_password');
  }
}

class ElectricityException implements Exception {
  const ElectricityException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// 生活页电费卡片所需的数据
class ElectricityView {
  const ElectricityView({
    required this.name,
    required this.phone,
    required this.roomName,
    required this.leftMoney,
    required this.remaining,
    required this.price,
    required this.meterData,
    required this.preUseDay,
    required this.meterStatus,
    required this.onlineStatus,
    required this.updatedAt,
    this.roomId = '',
    this.comAddress = '',
  });

  final String name;
  final String phone;
  final String roomName;
  final String leftMoney;
  final String remaining;
  final String price;
  final String meterData;
  final String preUseDay;
  final String meterStatus;
  final String onlineStatus;
  final String updatedAt;
  final String roomId;
  final String comAddress;

  bool get needsLogin => phone.isEmpty;

  Map<String, dynamic> toJson() => {
    'name': name,
    'phone': phone,
    'roomName': roomName,
    'roomId': roomId,
    'comAddress': comAddress,
    'leftMoney': leftMoney,
    'remaining': remaining,
    'price': price,
    'meterData': meterData,
    'preUseDay': preUseDay,
    'meterStatus': meterStatus,
    'onlineStatus': onlineStatus,
    'updatedAt': updatedAt,
  };

  static ElectricityView fromJson(Map<String, dynamic>? j) => ElectricityView(
    name: '${j?['name'] ?? ''}',
    phone: '${j?['phone'] ?? ''}',
    roomName: '${j?['roomName'] ?? ''}',
    roomId: '${j?['roomId'] ?? ''}',
    comAddress: '${j?['comAddress'] ?? ''}',
    leftMoney: '${j?['leftMoney'] ?? ''}',
    remaining: '${j?['remaining'] ?? ''}',
    price: '${j?['price'] ?? ''}',
    meterData: '${j?['meterData'] ?? ''}',
    preUseDay: '${j?['preUseDay'] ?? ''}',
    meterStatus: '${j?['meterStatus'] ?? ''}',
    onlineStatus: '${j?['onlineStatus'] ?? ''}',
    updatedAt: '${j?['updatedAt'] ?? ''}',
  );

  double get leftMoneyValue => double.tryParse(leftMoney) ?? 0;

  /// 日均花费：余额 ÷ 预计可用天数
  double? get dayCost {
    final days = double.tryParse(preUseDay);
    if (days == null || days <= 0) return null;
    return leftMoneyValue / days;
  }
}

/// 某一天的用电量
class ElecDayUse {
  const ElecDayUse({
    required this.date,
    required this.kwh,
    required this.money,
  });

  /// yyyyMMdd
  final String date;
  final double kwh;
  final double money;

  /// 柱状图底部只显示「日」，月份统一在图上方标识。
  String get dayLabel {
    if (date.length < 8) return date;
    final day = int.tryParse(date.substring(6, 8));
    return day == null ? date.substring(6, 8) : '$day';
  }

  /// 「11」「12」形式的月份标识；跨月时由页面用 Ⅰ 分隔。
  String get monthLabel {
    if (date.length < 6) return '';
    final month = int.tryParse(date.substring(4, 6));
    return month == null ? '' : '$month';
  }

  Map<String, dynamic> toJson() => {'date': date, 'kwh': kwh, 'money': money};

  static ElecDayUse fromJson(Map<String, dynamic> j) => ElecDayUse(
    date: '${j['date'] ?? ''}',
    kwh: (j['kwh'] as num?)?.toDouble() ?? 0,
    money: (j['money'] as num?)?.toDouble() ?? 0,
  );
}

/// 一笔充值流水
class ElecRecharge {
  const ElecRecharge({
    required this.time,
    required this.mode,
    required this.type,
    required this.no,
    required this.user,
    required this.money,
    this.kwh,
  });

  final String time;
  final String mode;
  final String type;
  final String no;
  final String user;
  final double money;
  final double? kwh;

  Map<String, dynamic> toJson() => {
    'time': time,
    'mode': mode,
    'type': type,
    'no': no,
    'user': user,
    'money': money,
    'kwh': kwh,
  };

  static ElecRecharge fromJson(Map<String, dynamic> j) => ElecRecharge(
    time: '${j['time'] ?? ''}',
    mode: '${j['mode'] ?? ''}',
    type: '${j['type'] ?? ''}',
    no: '${j['no'] ?? ''}',
    user: '${j['user'] ?? ''}',
    money: (j['money'] as num?)?.toDouble() ?? 0,
    kwh: (j['kwh'] as num?)?.toDouble(),
  );
}

/// 用电详情：日用电曲线 + 充值流水
class ElectricityUsage {
  const ElectricityUsage({required this.days, required this.recharges});

  final List<ElecDayUse> days;
  final List<ElecRecharge> recharges;

  double get totalKwh => days.fold(0, (s, d) => s + d.kwh);
  double get totalCost => days.fold(0, (s, d) => s + d.money);
  double get totalRecharge =>
      recharges.fold(0, (s, r) => s + (r.type == '补助' ? 0 : r.money));

  Map<String, dynamic> toJson() => {
    'days': days.map((d) => d.toJson()).toList(),
    'recharges': recharges.map((r) => r.toJson()).toList(),
  };

  static ElectricityUsage fromJson(Map<String, dynamic> j) => ElectricityUsage(
    days: ((j['days'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => ElecDayUse.fromJson(Map<String, dynamic>.from(e)))
        .toList(),
    recharges: ((j['recharges'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => ElecRecharge.fromJson(Map<String, dynamic>.from(e)))
        .toList(),
  );
}

/// 当前电费状态：未登录时 [value] 为空或 needsLogin
class ElectricityNotifier extends AsyncNotifier<ElectricityView?> {
  @override
  Future<ElectricityView?> build() async {
    if (ref.watch(settingsProvider.select((s) => s.demoMode))) {
      return DemoData.electricity();
    }
    final (name, phone) = await ElectricityApi.savedAccount();
    if (phone.isEmpty) return null;
    // 缓存先秒开；是否补一次在线数据由页面切入时触发（带间隔防抖）。
    final cached = await LocalCache.read(_viewCacheKey);
    if (cached != null) {
      try {
        final view = ElectricityView.fromJson(
          jsonDecode(cached) as Map<String, dynamic>,
        );
        if (view.phone == phone && view.roomName.isNotEmpty) {
          AppLog.d('缓存', '电费缓存秒开 ${view.roomName}');
          return view;
        }
      } catch (_) {
        // 缓存损坏则走在线
      }
    }
    return _fetchOnline(name: name, phone: phone);
  }

  Future<ElectricityView> _fetchOnline({
    required String name,
    required String phone,
    bool force = false,
    String? prefetchedToken,
  }) async {
    final sw = Stopwatch()..start();
    try {
      final view = await ElectricityApi.query(
        name: name,
        phone: phone,
        force: force,
        prefetchedToken: prefetchedToken,
      );
      if (view.roomName.isNotEmpty) {
        await LocalCache.write(_viewCacheKey, jsonEncode(view.toJson()));
      }
      AppLog.feature(
        '电费查询',
        ok: true,
        ms: sw.elapsedMilliseconds,
        detail: view.roomName.isEmpty ? '无宿舍数据' : view.roomName,
      );
      return view;
    } catch (e) {
      // 查询失败时尝试用加密保存的密码静默续登一次（令牌/身份失效场景）
      final cred = await ElectricityApi.restoreCredential();
      if (cred != null) {
        try {
          await ElectricityApi.verifyIdentity(
            name: cred.$1,
            phone: cred.$2,
            password: cred.$3,
          );
          final view = await ElectricityApi.query(
            name: name,
            phone: phone,
            force: true,
          );
          if (view.roomName.isNotEmpty) {
            await LocalCache.write(_viewCacheKey, jsonEncode(view.toJson()));
          }
          AppLog.feature(
            '电费查询',
            ok: true,
            ms: sw.elapsedMilliseconds,
            detail: '自动续登 ${view.roomName}',
          );
          return view;
        } catch (_) {}
      }
      AppLog.feature(
        '电费查询',
        ok: false,
        ms: sw.elapsedMilliseconds,
        detail: '$e',
      );
      return ElectricityView(
        name: name,
        phone: phone,
        roomName: '',
        leftMoney: '',
        remaining: '',
        price: '',
        meterData: '',
        preUseDay: '',
        meterStatus: '',
        onlineStatus: '',
        updatedAt: '',
      );
    }
  }

  /// 切回生活页时自动刷新一次：间隔内不重复请求，避免快速切页签造成并发。
  DateTime? _lastAutoRefresh;

  Future<void> autoRefreshIfDue() async {
    final current = state.valueOrNull;
    if (current == null || current.phone.isEmpty) return;
    if (state.isLoading) return;
    final now = DateTime.now();
    final last = _lastAutoRefresh;
    if (last != null && now.difference(last) < ElectricityApi.autoRefreshGap) {
      return;
    }
    _lastAutoRefresh = now;
    AppLog.d('电费', '切回生活页，自动刷新');
    await refresh(consumeQuota: false);
  }

  Future<void> login({
    required String name,
    required String phone,
    required String password,
  }) async {
    final sw = Stopwatch()..start();
    AppLog.d('电费', '开始登录 ${ElectricityApi._mask(phone)}');
    // 登录期间不切全局 loading：生活页把「loading 且无数据」渲染成骨架屏，
    // 登录卡会被卸载，失败结果就回不到卡片上，只会静默跳回登录页。
    state = await AsyncValue.guard(() async {
      // 身份校验与查询令牌互不依赖，并行发起；令牌有效期内直接复用缓存，
      // 省掉一次登录往返。校验失败会立即抛出，不会等令牌请求。
      final auth = Future.wait<dynamic>([
        ElectricityApi.verifyIdentity(
          name: name,
          phone: phone,
          password: password,
        ),
        ElectricityApi.prefetchToken(),
      ], eagerError: true);
      final token = (await auth)[1] as String;
      await ElectricityApi.saveAccount(
        name.trim(),
        phone.trim(),
        password: password,
      );
      final view = await _fetchOnline(
        name: name.trim(),
        phone: phone.trim(),
        force: true,
        prefetchedToken: token,
      );
      AppLog.d('电费', '登录完成 ${view.roomName.isEmpty ? '未取到宿舍' : view.roomName}');
      return view;
    });
    final err = state.error;
    AppLog.feature(
      '电费登录',
      ok: err == null,
      ms: sw.elapsedMilliseconds,
      detail: err?.toString() ?? '成功',
    );
  }

  /// 手动刷新：每天 5 次额度；[consumeQuota] 为 false 时用于登录后的首次加载。
  /// 返回 false 表示额度已用完，调用方据此提示，不要静默失败。
  Future<bool> refresh({bool consumeQuota = true}) async {
    if (ref.read(settingsProvider).demoMode) {
      state = AsyncData(DemoData.electricity());
      return true;
    }
    final current = state.valueOrNull;
    if (current == null || current.phone.isEmpty) return false;
    if (consumeQuota && !await ElectricityApi.takeManualRefresh()) {
      AppLog.d('电费', '今日刷新额度已用完，跳过');
      return false;
    }
    if (consumeQuota) {
      AppLog.d('电费', '手动刷新，今日剩余 ${await ElectricityApi.manualLeft()} 次');
    }
    state = const AsyncLoading<ElectricityView?>().copyWithPrevious(state);
    final sw = Stopwatch()..start();
    state = await AsyncValue.guard(() async {
      final view = await ElectricityApi.query(
        name: current.name,
        phone: current.phone,
        force: true,
      );
      await LocalCache.write(_viewCacheKey, jsonEncode(view.toJson()));
      return view;
    });
    final err = state.error;
    AppLog.feature(
      '电费刷新',
      ok: err == null,
      ms: sw.elapsedMilliseconds,
      detail: err?.toString() ?? '成功',
    );
    return err == null;
  }

  Future<void> logout() async {
    await ElectricityApi.clearAccount();
    state = const AsyncData(null);
    AppLog.d('电费', '已退出电费账号');
  }
}

/// 用电详情（日曲线 + 充值流水）：缓存秒开，过期后静默刷新
class ElectricityUsageNotifier
    extends AutoDisposeAsyncNotifier<ElectricityUsage> {
  bool _disposed = false;

  @override
  Future<ElectricityUsage> build() async {
    _disposed = false;
    ref.onDispose(() => _disposed = true);
    final view = ref.watch(electricityProvider).valueOrNull;
    if (view == null || view.roomId.isEmpty) {
      return const ElectricityUsage(days: [], recharges: []);
    }
    final key = '$_usageCachePrefix${view.roomId}';
    final cached = await LocalCache.read(key);
    if (cached != null) {
      try {
        final usage = ElectricityUsage.fromJson(
          jsonDecode(cached) as Map<String, dynamic>,
        );
        AppLog.d('缓存', '用电详情缓存秒开 ${usage.days.length} 天');
        unawaited(_refreshIfStale(view, key));
        return usage;
      } catch (_) {}
    }
    return _fetch(view, key);
  }

  Future<ElectricityUsage> _fetch(ElectricityView view, String key) async {
    final sw = Stopwatch()..start();
    try {
      final usage = await ElectricityApi.fetchUsage(
        buildingId: view.roomId,
        comAddress: view.comAddress,
      );
      await LocalCache.write(key, jsonEncode(usage.toJson()));
      AppLog.feature(
        '用电详情',
        ok: true,
        ms: sw.elapsedMilliseconds,
        detail: '${usage.days.length} 天 / ${usage.recharges.length} 笔',
      );
      return usage;
    } catch (e) {
      AppLog.feature(
        '用电详情',
        ok: false,
        ms: sw.elapsedMilliseconds,
        detail: '$e',
      );
      rethrow;
    }
  }

  Future<void> _refreshIfStale(ElectricityView view, String key) async {
    if (await LocalCache.isFresh(key)) return;
    try {
      final usage = await _fetch(view, key);
      if (!_disposed) state = AsyncData(usage);
    } catch (e) {
      AppLog.w('电费', '用电详情后台刷新失败：$e');
    }
  }

  /// 下拉刷新：强制走在线
  Future<void> refresh() async {
    final view = ref.read(electricityProvider).valueOrNull;
    if (view == null || view.roomId.isEmpty) return;
    final key = '$_usageCachePrefix${view.roomId}';
    state = const AsyncLoading<ElectricityUsage>().copyWithPrevious(state);
    state = await AsyncValue.guard(() => _fetch(view, key));
  }
}

final electricityUsageProvider =
    AsyncNotifierProvider.autoDispose<
      ElectricityUsageNotifier,
      ElectricityUsage
    >(ElectricityUsageNotifier.new);

final electricityProvider =
    AsyncNotifierProvider<ElectricityNotifier, ElectricityView?>(
      ElectricityNotifier.new,
    );
