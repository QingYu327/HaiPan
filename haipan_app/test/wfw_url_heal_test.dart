import 'package:flutter_test/flutter_test.dart';
import 'package:jw_app/util/wfw_url_heal.dart';

/// 官方通道 URL 修复的单测，用例对齐：
/// - shiguang_warehouse/resources/GDOU/gdou2.js（getScheduleBase / normalizeWfwPageHtml）
/// - GDOU-haida-schedule/src/constants/gdouEndpoints.ts:254-320
/// - GDOU-haida-schedule/scripts/verify.ts:336-347、827-842
void main() {
  group('normalizeWfwAuthUrl', () {
    test('把 wfw 转发前缀的 authserver 地址归一为 wfw/authserver', () {
      expect(
        normalizeWfwAuthUrl(
          'https://wfw.gdou.edu.cn/https://authserver.gdou.edu.cn/authserver/login',
        ),
        'https://wfw.gdou.edu.cn/authserver/login',
      );
    });

    test('已经是 wfw/authserver 形态则不改写', () {
      expect(
        normalizeWfwAuthUrl('https://wfw.gdou.edu.cn/authserver/login'),
        isNull,
      );
    });

    test('jw 域前缀的 authserver 地址同样归一', () {
      expect(
        normalizeWfwAuthUrl(
          'https://wfw.gdou.edu.cn/https://jw.gdou.edu.cn/authserver/checkNeedCaptcha.htl',
        ),
        'https://wfw.gdou.edu.cn/authserver/checkNeedCaptcha.htl',
      );
    });
  });

  group('keepAuthInsideWfw', () {
    test('裸 authserver 的动态码登录页留在 wfw 域', () {
      expect(
        keepAuthInsideWfw(
          'https://authserver.gdou.edu.cn/authserver/login?type=dynamicLogin',
          offCampusWfw: true,
        ),
        'https://wfw.gdou.edu.cn/authserver/login?type=dynamicLogin',
      );
    });

    test('裸 authserver 的多因子页留在 wfw 域（http 也升 https）', () {
      expect(
        keepAuthInsideWfw(
          'http://authserver.gdou.edu.cn/authserver/reAuthCheck/reAuthLoginView.do?t=1',
          offCampusWfw: true,
        ),
        'https://wfw.gdou.edu.cn/authserver/reAuthCheck/reAuthLoginView.do?t=1',
      );
    });

    test('显式指向 wfw 门户根的 service 参数不改写', () {
      expect(
        keepAuthInsideWfw(
          'https://authserver.gdou.edu.cn/authserver/login'
          '?service=https%3A%2F%2Fwfw.gdou.edu.cn%2F',
          offCampusWfw: true,
        ),
        isNull,
      );
    });

    test('非校外 wfw 模式不改写', () {
      expect(
        keepAuthInsideWfw(
          'https://authserver.gdou.edu.cn/authserver/login?type=dynamicLogin',
          offCampusWfw: false,
        ),
        isNull,
      );
    });
  });

  group('healWfwWrongSsoUrl', () {
    test('wfw/sso/jziotlogin 修复为网关内教务 SSO', () {
      expect(
        healWfwWrongSsoUrl(
          'https://wfw.gdou.edu.cn/sso/jziotlogin',
          offCampusWfw: true,
        ),
        'https://wfw.gdou.edu.cn/https://jw.gdou.edu.cn/sso/jziotlogin',
      );
    });

    test('保留 ticket 查询串', () {
      expect(
        healWfwWrongSsoUrl(
          'https://wfw.gdou.edu.cn/sso/jziotlogin?ticket=ST-123',
          offCampusWfw: true,
        ),
        'https://wfw.gdou.edu.cn/https://jw.gdou.edu.cn/sso/jziotlogin?ticket=ST-123',
      );
    });

    test('裸 jw 回调包进 wfw，保留路径与查询串', () {
      expect(
        healWfwWrongSsoUrl(
          'https://jw.gdou.edu.cn/sso/jziotlogin?ticket=ST-9',
          offCampusWfw: true,
        ),
        'https://wfw.gdou.edu.cn/https://jw.gdou.edu.cn/sso/jziotlogin?ticket=ST-9',
      );
    });

    test('非校外模式不包裸 jw 回调', () {
      expect(
        healWfwWrongSsoUrl(
          'https://jw.gdou.edu.cn/xtgl/index_initMenu.html',
          offCampusWfw: false,
        ),
        isNull,
      );
    });

    test('非本校域名一律不改写（防钓鱼）', () {
      expect(
        healWfwWrongSsoUrl(
          'https://evil.com/sso/jziotlogin',
          offCampusWfw: true,
        ),
        isNull,
      );
      expect(normalizeWfwAuthUrl('https://evil.com/authserver/login'), isNull);
      expect(
        keepAuthInsideWfw(
          'https://evil.com/authserver/login',
          offCampusWfw: true,
        ),
        isNull,
      );
    });
  });
}
