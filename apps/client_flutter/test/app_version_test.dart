import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/core/app_info.dart';

/// 版本号单一来源：`lib/core/app_info.dart` 必须和 `pubspec.yaml` 对齐。
/// 改了 pubspec 忘了改常量（或反过来），这里直接红，避免界面上显示旧版本。
void main() {
  test('app_info 里的版本号与 pubspec.yaml 一致', () {
    final pubspec = File('pubspec.yaml');
    expect(
      pubspec.existsSync(),
      isTrue,
      reason: '测试需在 apps/client_flutter 下运行',
    );

    String? version;
    for (final line in pubspec.readAsLinesSync()) {
      final trimmed = line.trim();
      if (trimmed.startsWith('version:')) {
        version = trimmed.substring('version:'.length).trim();
        break;
      }
    }
    expect(version, isNotNull, reason: 'pubspec.yaml 里应有 version 字段');

    final expected = '$appVersion+$appBuildNumber';
    expect(
      version,
      expected,
      reason: 'pubspec.yaml 的 version 与 lib/core/app_info.dart 不一致',
    );
    expect(appVersionLabel, 'v$appVersion');
    expect(appVersionFull, expected);
  });
}
