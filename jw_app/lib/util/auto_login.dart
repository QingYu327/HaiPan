import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// 自动登录凭据：账号密码保存在系统加密存储（Android Keystore）中，
/// 仅在用户开启「自动登录」时写入，关闭后立即删除。
class AutoLoginVault {
  AutoLoginVault._();

  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(),
  );
  static const _kUser = 'haipan_auto_user';
  static const _kPass = 'haipan_auto_pass';

  static Future<void> save(String username, String password) async {
    if (username.isEmpty || password.isEmpty) return;
    await _storage.write(key: _kUser, value: username);
    await _storage.write(key: _kPass, value: password);
  }

  static Future<({String username, String password})?> read() async {
    try {
      final username = await _storage.read(key: _kUser);
      final password = await _storage.read(key: _kPass);
      if (username == null ||
          username.isEmpty ||
          password == null ||
          password.isEmpty) {
        return null;
      }
      return (username: username, password: password);
    } catch (_) {
      return null;
    }
  }

  static Future<void> clear() async {
    try {
      await _storage.delete(key: _kUser);
      await _storage.delete(key: _kPass);
    } catch (_) {}
  }
}
