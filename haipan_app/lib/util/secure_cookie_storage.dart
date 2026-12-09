import 'package:cookie_jar/cookie_jar.dart';

import 'secure_store.dart';

/// 用 Android Keystore 加密保存 Cookie Jar。
///
/// 读取时优先读 Keystore；如果旧版本还留着明文文件，会顺手迁移到加密存储并删掉明文。
class SecureCookieStorage extends Storage {
  SecureCookieStorage(this.namespace, this._fallback);

  final String namespace;
  final FileStorage _fallback;

  String _key(String key) => 'cookie_${namespace}_$key';

  @override
  Future<void> init(bool persistSession, bool ignoreExpires) async {
    await _fallback.init(persistSession, ignoreExpires);
  }

  @override
  Future<String?> read(String key) async {
    final encrypted = await SecureStore.get(_key(key));
    if (encrypted != null && encrypted.isNotEmpty) return encrypted;
    final legacy = await _fallback.read(key);
    if (legacy == null || legacy.isEmpty) return null;
    // 旧明文迁移：先写加密，再删明文，避免下次继续落明文。
    await SecureStore.put(_key(key), legacy);
    await _fallback.delete(key);
    return legacy;
  }

  @override
  Future<void> write(String key, String value) async {
    await SecureStore.put(_key(key), value);
    // 确保同名明文文件不会残留
    await _fallback.delete(key);
  }

  @override
  Future<void> delete(String key) async {
    await SecureStore.del(_key(key));
    await _fallback.delete(key);
  }

  @override
  Future<void> deleteAll(List<String> keys) async {
    for (final key in keys) {
      await SecureStore.del(_key(key));
    }
    await _fallback.deleteAll(keys);
  }
}
