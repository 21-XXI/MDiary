import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/core/app_paths.dart';
import 'package:mdiary/core/platform_keys.dart';
import 'package:mdiary/core/secret_store.dart';
import 'package:mdiary/core/updater.dart';
import 'package:path/path.dart' as p;

/// macOS 站平台分支复查（平台中立，Windows 与 Arch 都跑）：
/// - `hostPlatformKey` 三端映射（设置页统一走它，不再散落内联三元表达式）；
/// - `secretStorageLabel` 三端密钥存储名称（设置页文案不再写死「Windows DPAPI」）；
/// - `supportsInPlaceUpdate` 只有 Windows 走应用内覆盖更新（macOS/Linux 不弹 Windows 包）；
/// - `AppPaths.platformDataDir` 三端默认数据目录（启动失败页不再拼 Windows 反斜杠路径）。
void main() {
  test('hostPlatformKey：三端映射', () {
    expect(hostPlatformKey(platform: TargetPlatform.windows), 'windows');
    expect(hostPlatformKey(platform: TargetPlatform.macOS), 'macos');
    expect(hostPlatformKey(platform: TargetPlatform.linux), 'linux');
  });

  test('secretStorageLabel：三端密钥存储名称', () {
    expect(secretStorageLabel('windows'), 'Windows DPAPI');
    expect(secretStorageLabel('macos'), 'macOS 钥匙串（Keychain）');
    expect(secretStorageLabel('linux'), '系统密钥环（libsecret）');
  });

  test('supportsInPlaceUpdate：仅 Windows 支持应用内覆盖更新', () {
    expect(supportsInPlaceUpdate(platform: TargetPlatform.windows), isTrue);
    expect(supportsInPlaceUpdate(platform: TargetPlatform.macOS), isFalse);
    expect(supportsInPlaceUpdate(platform: TargetPlatform.linux), isFalse);
  });

  test('platformDataDir：三端默认应用数据目录', () {
    final mac = AppPaths.platformDataDir(
      env: <String, String>{'HOME': '/Users/me'},
      platformKey: 'macos',
    );
    expect(
      mac,
      p.join('/Users/me', 'Library', 'Application Support', 'MDiary'),
    );

    final linux = AppPaths.platformDataDir(
      env: <String, String>{'HOME': '/home/me'},
      platformKey: 'linux',
    );
    expect(linux, p.join('/home/me', '.local', 'share', 'MDiary'));

    final linuxXdg = AppPaths.platformDataDir(
      env: <String, String>{'HOME': '/home/me', 'XDG_DATA_HOME': '/data/xdg'},
      platformKey: 'linux',
    );
    expect(linuxXdg, p.join('/data/xdg', 'MDiary'));

    final win = AppPaths.platformDataDir(
      env: <String, String>{'APPDATA': r'C:\Users\me\AppData\Roaming'},
      platformKey: 'windows',
    );
    expect(win, p.join(r'C:\Users\me\AppData\Roaming', 'MDiary'));
  });
}