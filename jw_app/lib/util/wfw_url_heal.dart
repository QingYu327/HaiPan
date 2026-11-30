/// 广东海洋大学官方 WebVPN（wfw）地址修复工具。
///
/// 口径对齐：
/// - `shiguang_warehouse/resources/GDOU/gdou2.js`
/// - `GDOU-haida-schedule/src/constants/gdouEndpoints.ts`（normalize / keep / heal 三个函数）
///
/// 只做纯字符串处理，不依赖 Flutter，便于单测。
library;

const String kGdouWfwOrigin = 'https://wfw.gdou.edu.cn';
const String kGdouAuthOrigin = 'https://authserver.gdou.edu.cn';
const String kGdouJwOrigin = 'https://jw.gdou.edu.cn';

/// 网关代理后的教务根（推荐形态，实测未登录时返回经代理的 CAS 页）
const String kGdouJwWfwBase = '$kGdouWfwOrigin/https://jw.gdou.edu.cn';

/// 教务 SSO 的 service 值：票据受众固定为裸 jw 域，**不可**改写成 wfw 形态
const String kGdouJwSsoService = 'https://jw.gdou.edu.cn/sso/jziotlogin';

/// 网关内的教务 SSO 入口（用于修复 wfw/sso/jziotlogin 这类 500/404 的错误路径）
const String kGdouJwWfwSsoService = '$kGdouJwWfwBase/sso/jziotlogin';

/// `wfw/https://authserver|jw.gdou.edu.cn/authserver/...` 形态
final RegExp _proxiedAuthRe = RegExp(
  r'^https?://wfw\.gdou\.edu\.cn/https?://(?:authserver|jw)\.gdou\.edu\.cn(/authserver/.*)$',
  caseSensitive: false,
);

/// 裸 `authserver.gdou.edu.cn/authserver/...` 形态
final RegExp _bareAuthRe = RegExp(
  r'^https?://authserver\.gdou\.edu\.cn(?::(?:80|443))?(/authserver/.*)$',
  caseSensitive: false,
);

/// 错误的 SSO 路径：`wfw/sso/jziotlogin` 或 `wfw/https://authserver.../sso/jziotlogin`
final RegExp _wrongSsoRe = RegExp(
  r'^https?://wfw\.gdou\.edu\.cn(?:/https?://authserver\.gdou\.edu\.cn)?/sso/jziotlogin([?#].*)?$',
  caseSensitive: false,
);

/// 裸 `jw.gdou.edu.cn/...` 回调
final RegExp _bareJwRe = RegExp(
  r'^https?://jw\.gdou\.edu\.cn(?::(?:80|443))?([/?#].*)?$',
  caseSensitive: false,
);

/// 显式指向 wfw 门户根的 service 参数：这类 URL 不能被改写
const String _wfwPortalServiceEncoded = 'https%3A%2F%2Fwfw.gdou.edu.cn%2F';

/// 把网关转发前缀形式的认证地址归一为 `wfw/authserver/...`。
///
/// 原因：`wfw.gdou.edu.cn` 下发的 `JSESSIONID`、`route` 都带 `Path=/authserver`，
/// 走 `/https://authserver.gdou.edu.cn/authserver/...` 这类前缀时 Cookie 不会附带，
/// 验证码 / 动态码 / 多因子会话会丢失。
/// 命中返回归一后的地址，未命中返回 null（表示按原样放行）。
String? normalizeWfwAuthUrl(String rawUrl) {
  final url = rawUrl.trim();
  if (url.isEmpty) return null;
  final m = _proxiedAuthRe.firstMatch(url);
  if (m == null) return null;
  return '$kGdouWfwOrigin${m.group(1)}';
}

/// 校外 wfw 模式下，把裸 `authserver.gdou.edu.cn/authserver/...` 的跳转留在网关内，
/// 保证 `WFWSESSID` 与 `Path=/authserver` 的会话 Cookie 全程附带。
///
/// 显式写成 `?service=https%3A%2F%2Fwfw.gdou.edu.cn%2F` 的门户票据请求不改写。
String? keepAuthInsideWfw(String rawUrl, {required bool offCampusWfw}) {
  if (!offCampusWfw) return null;
  final url = rawUrl.trim();
  if (url.isEmpty) return null;
  if (url.contains(_wfwPortalServiceEncoded)) return null;
  final m = _bareAuthRe.firstMatch(url);
  if (m == null) return null;
  return '$kGdouWfwOrigin${m.group(1)}';
}

/// 修复官方通道下的 SSO 回跳：
/// 1. `wfw/sso/jziotlogin*`（网关内 500/404）→ `wfw/https://jw.gdou.edu.cn/sso/jziotlogin*`
/// 2. 校外模式下裸 `jw.gdou.edu.cn/...`（例如带 `?ticket=ST-...` 的回调）
///    → `wfw/https://jw.gdou.edu.cn/...`，让票据在网关会话内兑换。
///
/// 注意：只改地址形态，**不能**把 `?service=https://jw.gdou.edu.cn/sso/jziotlogin` 的值改掉，
/// 否则 jw 侧会因票据受众不匹配而拒绝（见 gdouEndpoints.ts:296-297）。
String? healWfwWrongSsoUrl(String rawUrl, {required bool offCampusWfw}) {
  final url = rawUrl.trim();
  if (url.isEmpty) return null;
  final wrongSso = _wrongSsoRe.firstMatch(url);
  if (wrongSso != null) {
    return '$kGdouJwWfwSsoService${wrongSso.group(1) ?? ''}';
  }
  if (!offCampusWfw) return null;
  final bareJw = _bareJwRe.firstMatch(url);
  if (bareJw == null) return null;
  final rest = bareJw.group(1) ?? '';
  final normalized = rest.isEmpty || rest.startsWith('/') ? rest : '/$rest';
  return '$kGdouJwWfwBase$normalized';
}
