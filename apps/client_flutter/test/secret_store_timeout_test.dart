import 'dart:async';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/core/secret_store.dart';

/// 可控的假平台存储：模拟正常返回 / 永不返回（keyring 锁死）。
class _FakeStorage extends FlutterSecureStorage {
  _FakeStorage({
    this.readAllResult = const <String, String>{},
    this.hangRead = false,
    this.hangWrite = false,
    this.hangDelete = false,
  });

  final Map<String, String> readAllResult;
  final bool hangRead;
  final bool hangWrite;
  final bool hangDelete;
  final Map<String, String?> written = <String, String?>{};
  final List<String> deleted = <String>[];
  int readAllCalls = 0;

  @override
  Future<Map<String, String>> readAll({
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) {
    readAllCalls++;
    return hangRead
        ? Completer<Map<String, String>>().future
        : Future<Map<String, String>>.value(readAllResult);
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) {
    if (hangWrite) return Completer<void>().future;
    written[key] = value;
    return Future<void>.value();
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) {
    if (hangDelete) return Completer<void>().future;
    deleted.add(key);
    return Future<void>.value();
  }
}

void main() {
  tearDown(() {
    SecretStore.storageTimeout = const Duration(seconds: 3);
  });

  test('readAll 正常：只装载 mdiary.secret. 前缀的条目，可同步解密', () async {
    final fake = _FakeStorage(
      readAllResult: const <String, String>{
        'mdiary.secret.a1': 'sk-a',
        'someone.else': 'x',
      },
    );
    await SecretStore.init(
      storage: fake,
      timeout: const Duration(seconds: 1),
      isLinux: false,
    );
    expect(SecretStore.isSecure, isTrue);
    expect(SecretStore.unprotect('fss:a1'), 'sk-a');
    expect(SecretStore.unprotect('fss:someone.else'), isNull);
  });

  test('Linux 预检：总线没有 org.freedesktop.secrets 属主时直接降级，不碰插件', () async {
    final fake = _FakeStorage();
    await SecretStore.init(
      storage: fake,
      isLinux: true,
      linuxProbe: () async => false,
    );
    expect(SecretStore.isSecure, isFalse);
    expect(fake.readAllCalls, 0, reason: '预检不过绝不能调用 libsecret（会触发激活并卡死）');
    final ref = await SecretStore.protect('sk-mem');
    expect(SecretStore.unprotect(ref), 'sk-mem');
  });

  test('Linux 预检：总线有属主时正常装载 keyring 内容', () async {
    final fake = _FakeStorage(
      readAllResult: const <String, String>{'mdiary.secret.l1': 'sk-linux'},
    );
    await SecretStore.init(
      storage: fake,
      isLinux: true,
      linuxProbe: () async => true,
    );
    expect(SecretStore.isSecure, isTrue);
    expect(fake.readAllCalls, 1);
    expect(SecretStore.unprotect('fss:l1'), 'sk-linux');
  });

  test('readAll 永不返回：init 按超时降级为内存后端，不挂起启动', () async {
    final fake = _FakeStorage(hangRead: true);
    final sw = Stopwatch()..start();
    await SecretStore.init(
      storage: fake,
      timeout: const Duration(milliseconds: 50),
      isLinux: false,
    );
    sw.stop();
    expect(SecretStore.isSecure, isFalse);
    expect(sw.elapsedMilliseconds, lessThan(2000));

    // 降级后 protect 仍可往返（纯内存）
    final ref = await SecretStore.protect('sk-memory');
    expect(ref, startsWith('fss:'));
    expect(SecretStore.unprotect(ref), 'sk-memory');
  });

  test('write 卡死：protect 在超时后抛错（界面可提示），不写缓存', () async {
    SecretStore.storageTimeout = const Duration(milliseconds: 50);
    final fake = _FakeStorage(hangWrite: true, hangDelete: true);
    await SecretStore.init(
      storage: fake,
      timeout: const Duration(seconds: 1),
      isLinux: false,
    );
    expect(SecretStore.isSecure, isTrue);

    await expectLater(
      SecretStore.protect('sk-stuck'),
      throwsA(isA<TimeoutException>()),
    );

    // release 超时被吞掉（只影响存储卫生，不影响功能）
    await SecretStore.release('fss:nope').timeout(const Duration(seconds: 2));
    expect(SecretStore.unprotect('fss:nope'), isNull);
  });
}