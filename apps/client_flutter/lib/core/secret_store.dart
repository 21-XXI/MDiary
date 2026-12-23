import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'ids.dart';

/// 本机密钥存储的展示名称（设置页文案按平台区分，不再写死「Windows DPAPI」）。
String secretStorageLabel(String platformKey) {
  switch (platformKey) {
    case 'macos':
      return 'macOS 钥匙串（Keychain）';
    case 'linux':
      return '系统密钥环（libsecret）';
    case 'android':
      return 'Android Keystore';
    case 'ios':
      return 'iOS 钥匙串（Keychain）';
    default:
      return 'Windows DPAPI';
  }
}

/// 本机密钥存储（平台抽象层 §11.2）。
///
/// 新写入一律走 flutter_secure_storage：Windows DPAPI / macOS·iOS Keychain /
/// Linux libsecret / Android Keystore，全平台覆盖，不再有非 Windows 明文回落。
/// `settings.json` / `models.json` 里只存 `fss:<id>` 引用，明文不落配置文件。
///
/// 读路径保留旧格式兼容：
/// - `dpapi:`：旧版自写 ffi DPAPI 密文（仅 Windows 可解，带 "MDIA" 熵）；
/// - `b64:`：旧版非 Windows 的 base64 回落（历史遗留，只读）。
/// 存量旧密文由 [ModelSettingsController] 启动时迁移为 `fss:`。
///
/// [unprotect] 保持同步（内存缓存，启动时 [init] 装载），调用方无感知；
/// [protect] 为异步：必须等平台安全存储写入成功才返回引用，避免重启丢 Key。
class SecretStore {
  SecretStore._();

  static const String _fssPrefix = 'fss:';
  static const String _legacyDpapiPrefix = 'dpapi:';
  static const String _legacyB64Prefix = 'b64:';
  static const String _keyNamespace = 'mdiary.secret.';

  static const int _entropySeed = 0x4d444941; // "MDIA"（旧密文兼容）

  /// 平台安全存储调用的超时上限（测试可调短）。
  ///
  /// Linux 下 keyring 锁着 / 桌面环境没自动解锁时，libsecret 的 D-Bus 调用会一直阻塞
  /// （D-Bus 自动拉起 `gnome-keyring-daemon --start --foreground` 后卡在解锁提示上，
  /// WSL/无交互会话里没有人能应答）。所以读写都要限时：`init` 超时按设计降级为内存后端，
  /// 写入超时向调用方报错，不能把启动或设置页卡死。
  static Duration storageTimeout = const Duration(seconds: 3);

  static final Map<String, String> _cache = <String, String>{};
  static FlutterSecureStorage? _storage;
  static bool _secureReady = false;

  /// 启动时调用：把平台安全存储里的全部密钥载入内存缓存。
  ///
  /// 失败或超时（[storageTimeout]）不挡启动：退化为纯内存后端（Key 仅本次会话有效，
  /// 重启需重填），[isSecure] 为 false。不做任何明文落盘回落。
  /// 测试可注入 [storage] 替换平台实现；不调用本方法即为纯内存后端，protect/unprotect 照常往返。
  ///
  /// Linux 先做一次 [linuxProbe] 预检（默认查 D-Bus 上 `org.freedesktop.secrets` 的属主）：
  /// keyring 没起来时直接降级。原因：D-Bus 会自动拉起 `gnome-keyring-daemon --start`
  /// 等解锁，libsecret 的同步调用会把平台线程和整个 Dart 事件循环一起卡死，
  /// 调用之后连 `Future.timeout` 都不会触发（2026-12-22 Arch WSL 实测）。
  static Future<void> init({
    FlutterSecureStorage? storage,
    Duration? timeout,
    Future<bool> Function()? linuxProbe,
    bool? isLinux,
  }) async {
    try {
      final limit = timeout ?? storageTimeout;
      if (isLinux ?? Platform.isLinux) {
        final ready = await (linuxProbe ?? _linuxSecretServiceReady)()
            .timeout(limit, onTimeout: () => false);
        if (!ready) {
          _storage = null;
          _secureReady = false;
          return;
        }
      }
      final s = storage ?? const FlutterSecureStorage();
      final all = await s.readAll().timeout(limit);
      for (final entry in all.entries) {
        if (entry.key.startsWith(_keyNamespace)) {
          _cache[entry.key.substring(_keyNamespace.length)] = entry.value;
        }
      }
      _storage = s;
      _secureReady = true;
    } on Object {
      _storage = null;
      _secureReady = false;
    }
  }

  /// Linux 预检：D-Bus 会话总线上有没有 `org.freedesktop.secrets` 的属主。
  ///
  /// 只查总线名，**不会触发 D-Bus 激活**。真桌面（GNOME/KDE）登录后 keyring 已持有该名字；
  /// WSL/无桌面会话里没手动起 keyring 时没有属主，此时若直接调 libsecret，
  /// D-Bus 会拉起等解锁的 gnome-keyring 并卡死整个进程。
  /// 需要 `gdbus`（glib2，GTK 桌面应用系统必有）；拿不到结果一律按不可用处理。
  static Future<bool> _linuxSecretServiceReady() async {
    try {
      final result = await Process.run('gdbus', <String>[
        'call',
        '--session',
        '--dest',
        'org.freedesktop.DBus',
        '--object-path',
        '/org/freedesktop/DBus',
        '--method',
        'org.freedesktop.DBus.GetNameOwner',
        'org.freedesktop.secrets',
      ], stdoutEncoding: utf8, stderrEncoding: utf8).timeout(const Duration(seconds: 2));
      return result.exitCode == 0;
    } on Object {
      return false;
    }
  }

  /// 平台安全存储是否就绪（false 时 Key 只存内存，重启丢失）。
  static bool get isSecure => _secureReady;

  /// 加密成可直接写进 JSON 的引用串（`fss:<id>`，不含明文）。
  /// 平台写入失败时抛出，由调用方提示用户，绝不静默丢 Key。
  static Future<String> protect(String plain) async {
    if (plain.isEmpty) return '';
    final id = newId();
    final storage = _storage;
    if (storage != null) {
      await storage
          .write(key: '$_keyNamespace$id', value: plain)
          .timeout(storageTimeout);
    }
    _cache[id] = plain;
    return '$_fssPrefix$id';
  }

  /// 解密；失败或格式不认识返回 null。同步：fss 走内存缓存，旧格式就地解。
  static String? unprotect(String stored) {
    if (stored.isEmpty) return null;
    if (stored.startsWith(_fssPrefix)) {
      return _cache[stored.substring(_fssPrefix.length)];
    }
    if (stored.startsWith(_legacyB64Prefix)) {
      try {
        return utf8.decode(
          base64Url.decode(stored.substring(_legacyB64Prefix.length)),
        );
      } on Object {
        return null;
      }
    }
    if (!stored.startsWith(_legacyDpapiPrefix)) return null;
    if (!Platform.isWindows) return null;
    try {
      final bytes = base64.decode(stored.substring(_legacyDpapiPrefix.length));
      return utf8.decode(_legacyDpapiUnprotect(bytes));
    } on Object {
      return null;
    }
  }

  /// 释放密文引用的密钥（删除模型配置 / 更换 Key 时调用，防止孤儿密钥滞留）。
  /// 旧格式（dpapi:/b64:）无独立存储，忽略。
  static Future<void> release(String stored) async {
    if (!stored.startsWith(_fssPrefix)) return;
    final id = stored.substring(_fssPrefix.length);
    _cache.remove(id);
    final storage = _storage;
    if (storage == null) return;
    try {
      await storage.delete(key: '$_keyNamespace$id').timeout(storageTimeout);
    } on Object {
      // 平台删除失败/超时只影响存储卫生，不影响功能。
    }
  }

  /// 旧版自写 DPAPI 密文的只读解密（CryptUnprotectData，带 "MDIA" 熵）。
  /// 仅用于存量迁移；新写入不再走这条路径。
  static Uint8List _legacyDpapiUnprotect(List<int> input) {
    final crypt32 = DynamicLibrary.open('crypt32.dll');
    final kernel32 = DynamicLibrary.open('kernel32.dll');

    final unprotect = crypt32.lookupFunction<
        Int32 Function(
          Pointer<_DataBlob>,
          Pointer<Utf16>,
          Pointer<_DataBlob>,
          Pointer<Void>,
          Pointer<Void>,
          Uint32,
          Pointer<_DataBlob>,
        ),
        int Function(
          Pointer<_DataBlob>,
          Pointer<Utf16>,
          Pointer<_DataBlob>,
          Pointer<Void>,
          Pointer<Void>,
          int,
          Pointer<_DataBlob>,
        )>('CryptUnprotectData');
    final localFree = kernel32.lookupFunction<
        Pointer<Void> Function(Pointer<Void>),
        Pointer<Void> Function(Pointer<Void>)>('LocalFree');

    final inputPtr = calloc<Uint8>(input.length);
    inputPtr.asTypedList(input.length).setAll(0, input);
    final inputBlob = calloc<_DataBlob>()
      ..ref.cbData = input.length
      ..ref.pbData = inputPtr;

    final entropyPtr = calloc<Uint8>(4);
    entropyPtr.asTypedList(4).setAll(0, <int>[
      _entropySeed >> 24 & 0xff,
      _entropySeed >> 16 & 0xff,
      _entropySeed >> 8 & 0xff,
      _entropySeed & 0xff,
    ]);
    final entropyBlob = calloc<_DataBlob>()
      ..ref.cbData = 4
      ..ref.pbData = entropyPtr;

    final outBlob = calloc<_DataBlob>();
    try {
      final ok = unprotect(
        inputBlob,
        nullptr,
        entropyBlob,
        nullptr,
        nullptr,
        0x1, // CRYPTPROTECT_UI_FORBIDDEN
        outBlob,
      );
      if (ok == 0) {
        throw StateError('DPAPI 旧密文解密失败');
      }
      final length = outBlob.ref.cbData;
      return Uint8List.fromList(outBlob.ref.pbData.asTypedList(length));
    } finally {
      if (outBlob.ref.pbData != nullptr) localFree(outBlob.ref.pbData.cast());
      calloc.free(outBlob);
      calloc.free(entropyBlob);
      calloc.free(entropyPtr);
      calloc.free(inputBlob);
      calloc.free(inputPtr);
    }
  }
}

final class _DataBlob extends Struct {
  @Uint32()
  external int cbData;

  external Pointer<Uint8> pbData;
}