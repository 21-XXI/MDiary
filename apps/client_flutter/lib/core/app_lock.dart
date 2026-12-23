import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

/// 应用锁密码的加盐哈希（仅用于门锁校验，不是数据库加密）。
///
/// 用随机盐 + 单轮 SHA-256：门锁只防「别人拿到已解锁手机顺手翻日记」，
/// 真正的库加密（SQLCipher）留到 v1.1；这里不存明文密码。
String generateLockSalt() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  return base64UrlEncode(bytes);
}

String hashLockPassword(String password, String salt) {
  final digest = sha256.convert(utf8.encode('$salt:$password'));
  return base64UrlEncode(digest.bytes);
}

/// 定长比较，避免逐字符早退。
bool verifyLockPassword(String password, String salt, String expectedHash) {
  final actual = hashLockPassword(password, salt);
  if (actual.length != expectedHash.length) return false;
  var diff = 0;
  for (var i = 0; i < actual.length; i++) {
    diff |= actual.codeUnitAt(i) ^ expectedHash.codeUnitAt(i);
  }
  return diff == 0;
}
