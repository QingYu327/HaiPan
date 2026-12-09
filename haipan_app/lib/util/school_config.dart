/// 学校部署相关常量（广东海洋大学）。
///
/// 这些地址是「学校专用」而非正方产品通用值：教务域名、统一身份认证、
/// 官方 WebVPN、后勤电费都随学校变化。集中在此，便于将来替换/适配，
/// 也避免在认证、隧道、网络探测等代码里散落域名硬编码。
///
/// 注意：`wfw_url_heal.dart` 里的 WebVPN 跳转修复正则仍是广海专属实现，
/// 换学校时需要一并替换。
class SchoolConfig {
  SchoolConfig._();

  /// 学校根域（用于判断跳转是否仍在校内）
  static const rootDomain = 'gdou.edu.cn';

  /// 教务系统（正方 V9）
  static const jwBase = 'https://jw.gdou.edu.cn';
  static const jwHost = 'jw.gdou.edu.cn';

  /// 统一身份认证（金智 authserver）
  static const authBase = 'https://authserver.gdou.edu.cn';
  static const authHost = 'authserver.gdou.edu.cn';

  /// 学校官方 WebVPN 网关
  static const wfwBase = 'https://wfw.gdou.edu.cn';
  static const wfwHost = 'wfw.gdou.edu.cn';

  /// 教务 SSO 的 service 值：票据受众固定为裸 jw 域，不可改成 wfw 形态。
  static const jwSsoService = '$jwBase/sso/jziotlogin';

  /// 后勤电费查询（厂商接口）
  static const electricityBase = 'https://cz.gdou.edu.cn';
  static const electricityApiBase = '$electricityBase/APIXCX';
}
