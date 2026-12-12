import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

abstract final class DeviceSecrets {
  static const storage = FlutterSecureStorage(
    aOptions: AndroidOptions(resetOnError: false),
    mOptions: MacOsOptions(usesDataProtectionKeychain: false),
  );

  static Future<Uint8List> vaultKey(String dataDir) async {
    const name = 'nexus.vault.wrap.v1';
    var encoded = await storage.read(key: name);
    if (encoded == null) {
      final file = File('$dataDir/.vault_master_v1.bin');
      if (await file.exists() && (await file.length()) != 32) {
        throw StateError('系统密钥不可用，已保留原凭据');
      }
      final rng = Random.secure();
      encoded = base64Encode(List.generate(32, (_) => rng.nextInt(256)));
      await storage.write(key: name, value: encoded);
      if (await storage.read(key: name) != encoded) {
        throw StateError('系统安全存储验证失败');
      }
    }
    final key = base64Decode(encoded);
    if (key.length != 32) throw StateError('系统密钥长度无效');
    return key;
  }
}
