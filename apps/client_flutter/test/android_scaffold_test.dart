import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 静态守卫：Android 脚手架（android/）关键配置不回退（平台中立，Windows 与 Arch 都跑）。
///
/// 无 Android SDK 也能跑（直接读仓库文件）。防止以后重新 `flutter create --platforms=android`
/// 把应用名改回 mdiary、把 INTERNET 权限冲掉、把 gradle wrapper 又忽略掉，或把 .metadata 里的
/// 其它平台条目覆盖掉（首次生成时就发生过，见 docs/reviews/2026-12-23-android-scaffold.md）。
void main() {
  String read(String path) => File(path).readAsStringSync();

  test('AndroidManifest：应用名 MDiary、INTERNET/生物识别权限、分享目标与 MainActivity', () {
    final manifest = read('android/app/src/main/AndroidManifest.xml');
    expect(manifest, contains('android:label="MDiary"'));
    expect(
      manifest,
      contains('<uses-permission android:name="android.permission.INTERNET"/>'),
    );
    expect(
      manifest,
      contains(
        '<uses-permission android:name="android.permission.USE_BIOMETRIC"/>',
      ),
    );
    expect(manifest, contains('android:name=".MainActivity"'));
    expect(manifest, contains('android:launchMode="singleTop"'));
    expect(manifest, contains('android:name="flutterEmbedding"'));
    expect(manifest, contains('android:value="2"'));
    expect(manifest, contains('android.intent.action.MAIN'));
    expect(manifest, contains('android.intent.category.LAUNCHER'));
    expect(manifest, contains('android.intent.action.SEND'));
    expect(manifest, contains('android.intent.action.SEND_MULTIPLE'));
    expect(manifest, contains('android:mimeType="*/*"'));
    expect(manifest, contains('android.intent.category.DEFAULT'));
    expect(manifest, contains('androidx.core.content.FileProvider'));
    expect(
      manifest,
      contains('android:authorities="\${applicationId}.fileprovider"'),
    );
    expect(manifest, contains('@xml/file_paths'));
    final filePaths = read('android/app/src/main/res/xml/file_paths.xml');
    expect(
      filePaths,
      contains('<cache-path name="share_out" path="share_out/"'),
    );
  });

  test('Gradle：包名与 macOS Bundle ID 一致，版本号来自 pubspec，Kotlin/JVM 17', () {
    final app = read('android/app/build.gradle.kts');
    expect(app, contains('namespace = "com.mdiary.mdiary"'));
    expect(app, contains('applicationId = "com.mdiary.mdiary"'));
    expect(app, contains('minSdk = flutter.minSdkVersion'));
    expect(app, contains('targetSdk = flutter.targetSdkVersion'));
    expect(app, contains('versionCode = flutter.versionCode'));
    expect(app, contains('versionName = flutter.versionName'));
    expect(app, contains('JavaVersion.VERSION_17'));
    expect(app, contains('JvmTarget.JVM_17'));
    final settings = read('android/settings.gradle.kts');
    expect(settings, contains('include(":app")'));
    // Flutter 3.50 起要求 AGP ≥ 9.1.1（模板生成的 9.1.0 会直接报错），见 reviews/2026-12-23-android-build-env.md。
    expect(
      settings,
      contains('id("com.android.application") version "9.1.1" apply false'),
    );
    final properties = read('android/gradle.properties');
    // 8GB 内存的 Arch WSL 下 8G/4G 会把 Gradle/Kotlin daemon 顶爆；锁住 4G/1G 与对应 JVM 参数。
    expect(
      properties,
      contains(
        'org.gradle.jvmargs=-Xmx4G -XX:MaxMetaspaceSize=1G -XX:ReservedCodeCacheSize=256m '
        '-XX:+HeapDumpOnOutOfMemoryError',
      ),
    );
    expect(read('android/build.gradle.kts'), contains('google()'));
    expect(read('android/build.gradle.kts'), contains('mavenCentral()'));
    final activity = read(
      'android/app/src/main/kotlin/com/mdiary/mdiary/MainActivity.kt',
    );
    expect(activity, contains('package com.mdiary.mdiary'));
    expect(activity, contains('FlutterFragmentActivity'));
    expect(activity, contains('mdiary/share'));
    expect(activity, contains('getInitialShare'));
    expect(activity, contains('onShare'));
    expect(activity, contains('onNewIntent'));
    expect(activity, contains('ACTION_SEND_MULTIPLE'));
    expect(activity, contains('mdiary/files'));
    expect(activity, contains('ACTION_OPEN_DOCUMENT_TREE'));
    expect(activity, contains('DocumentsContract.createDocument'));
    expect(activity, contains('FileProvider.getUriForFile'));
    expect(activity, contains('exportDirectory'));
    expect(activity, contains('importDirectory'));
    expect(activity, contains('copyTreeToDirectory'));
    expect(activity, contains('buildChildDocumentsUriUsingTree'));
    expect(activity, contains('sanitizeFileName'));
    expect(activity, contains('shareFile'));
    final styles = read('android/app/src/main/res/values/styles.xml');
    expect(styles, contains('Theme.AppCompat.DayNight.NoActionBar'));
    final nightStyles = read(
      'android/app/src/main/res/values-night/styles.xml',
    );
    expect(nightStyles, contains('Theme.AppCompat.DayNight.NoActionBar'));
    expect(app, contains('androidx.appcompat:appcompat'));
    expect(app, contains('androidx.core:core'));
    expect(app, contains('android/key.properties'));
    expect(app, contains('signingConfigs'));
    expect(app, contains('hasReleaseSigning'));
    expect(app, contains('signingConfigs.getByName("debug")'));
  });

  test('Android 出包脚本：release 构建、签名开关、apksigner/aapt2 校验与 SHA256', () {
    final script = read('../../scripts/package_android.sh');
    expect(script, startsWith('#!/usr/bin/env bash'));
    expect(script, contains('set -euo pipefail'));
    expect(
      script,
      contains('flutter build apk --release --no-tree-shake-icons'),
    );
    expect(
      script,
      contains('flutter build appbundle --release --no-tree-shake-icons'),
    );
    expect(script, contains('--no-aab'));
    expect(script, contains('--require-signing'));
    expect(script, contains('android/key.properties'));
    expect(script, contains('apksigner'));
    expect(script, contains('aapt2'));
    expect(script, contains('SHA256SUMS.txt'));
    expect(script, contains('NAME="MDiary-\$VERSION-android"'));
  });

  test('Gradle wrapper 入库（不再被 android/.gitignore 忽略）', () {
    final ignore = read('android/.gitignore');
    final lines = ignore
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty && !line.startsWith('#'))
        .toSet();
    expect(lines.contains('/gradlew'), isFalse, reason: 'gradlew 不应被忽略');
    expect(
      lines.contains('/gradlew.bat'),
      isFalse,
      reason: 'gradlew.bat 不应被忽略',
    );
    expect(
      lines.contains('gradle-wrapper.jar'),
      isFalse,
      reason: 'wrapper jar 不应被忽略',
    );
    expect(lines.contains('/local.properties'), isTrue);
    expect(lines.contains('key.properties'), isTrue);
    for (final file in <String>[
      'android/gradlew',
      'android/gradlew.bat',
      'android/gradle/wrapper/gradle-wrapper.jar',
      'android/gradle/wrapper/gradle-wrapper.properties',
    ]) {
      expect(File(file).existsSync(), isTrue, reason: file);
    }
  });

  test('.metadata 保留既有平台并新增 android（create 不会覆盖掉 macos/linux/web）', () {
    final meta = read('.metadata');
    for (final platform in <String>[
      'root',
      'web',
      'linux',
      'macos',
      'android',
    ]) {
      expect(meta, contains('- platform: $platform'), reason: platform);
    }
  });
}
