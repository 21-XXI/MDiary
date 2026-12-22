import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mdiary/core/secret_store.dart';

/// Linux 真机 libsecret（gnome-keyring）往返：**要跑两次**。
///
/// 前置（WSL / 无桌面登录管理器时）：先让 gnome-keyring 在会话总线上就位并解锁：
///   echo -n "<登录密码>" | gnome-keyring-daemon --daemonize --unlock --components=secrets
/// 第一次：protect 写入 keyring，并把 `fss:` 引用存到临时文件；
/// 第二次（新进程）：只靠 SecretStore.init() 从 keyring readAll 载入缓存后 unprotect，
/// 再 release 清掉条目。
const String _plain = 'sk-linux-libsecret-测试-123';

final File _refFile = File('${Directory.systemTemp.path}/mdiary_secret_test_ref.txt');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('SecretStore 真实 libsecret 往返（跨进程）', (tester) async {
    await tester.runAsync(() async {
      await SecretStore.init();
      expect(SecretStore.isSecure, isTrue, reason: 'gnome-keyring 必须已启动并解锁');

      if (!_refFile.existsSync()) {
        final ref = await SecretStore.protect(_plain);
        expect(ref, startsWith('fss:'));
        _refFile.writeAsStringSync(ref);
        final raw = await const FlutterSecureStorage().read(
          key: 'mdiary.secret.${ref.substring(4)}',
        );
        expect(raw, _plain, reason: 'protect 后 keyring 里应有明文值');
      } else {
        final ref = _refFile.readAsStringSync().trim();
        expect(
          SecretStore.unprotect(ref),
          _plain,
          reason: '新进程只能从 keyring 读回，证明跨进程持久',
        );
        await SecretStore.release(ref);
        final raw = await const FlutterSecureStorage().read(
          key: 'mdiary.secret.${ref.substring(4)}',
        );
        expect(raw, isNull, reason: 'release 应删掉 keyring 里的条目');
        _refFile.deleteSync();
      }
    });
  });
}