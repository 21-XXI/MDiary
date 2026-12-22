import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mdiary/core/secret_store.dart';

/// 前置：gnome-keyring 没运行（但 login.keyring 文件在磁盘上，D-Bus 可激活一个等解锁的 daemon）。
/// 期望：init 的 D-Bus 预检发现总线没有 org.freedesktop.secrets 属主 → 直接降级为内存后端，
/// 不调用 libsecret（否则会触发激活并把平台线程连同 Dart 事件循环一起卡死）。
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('keyring 未启动：预检降级为内存后端，不卡死', (tester) async {
    await tester.runAsync(() async {
      final sw = Stopwatch()..start();
      await SecretStore.init();
      final elapsed = sw.elapsedMilliseconds;
      expect(SecretStore.isSecure, isFalse, reason: '总线没有属主必须直接降级');
      expect(elapsed, lessThan(5000), reason: '预检不过应立刻返回，不能等插件卡住');

      final ref = await SecretStore.protect('sk-memory-only');
      expect(SecretStore.unprotect(ref), 'sk-memory-only');
      await SecretStore.release(ref);
      expect(SecretStore.unprotect(ref), isNull);
    });
  });

  testWidgets('降级后不残留 D-Bus 拉起的 gnome-keyring', (tester) async {
    final result = await tester.runAsync(
      () => Process.run('pgrep', <String>['-f', 'gnome-keyring-daemon']),
    );
    expect(
      result!.exitCode,
      isNonZero,
      reason: 'pgrep 无结果 = 没有 gnome-keyring 进程（预检没触碰 libsecret，未触发激活）',
    );
  });
}