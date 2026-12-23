import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/core/app_paths.dart';
import 'package:mdiary/rag/llama_engine.dart';
import 'package:path/path.dart' as p;

/// Android/iOS 移动端平台回落层（平台中立，Windows 与 Arch 都跑）：
/// - 数据目录：沙箱固定目录（`sandboxBase/MDiary`，来源 `appSandbox`），不读位置记忆、
///   不看 exe 目录、不提供换目录；沙箱不可写才退临时目录；`MDIARY_HOME` 仍最高优先；
/// - `locationDirectory` 移动端为 null（没有 `mdiary-location.txt`），`DataLocationStore(null)`
///   读为空、写抛 `DataRootUnavailable`；
/// - 内置 llama 引擎移动端明确不支持（`preflight` 直接拒绝、后端链文案说明不支持）。
void main() {
  const tempDir = '/tmp/mdiary-mobile-test';
  const sandboxBase = '/data/user/0/com.mdiary.mdiary/files';

  test('Android/iOS 默认落应用沙箱：sandboxBase/MDiary，来源 appSandbox', () async {
    for (final key in <String>['android', 'ios']) {
      final tried = <String>[];
      final resolved = await AppPaths.resolve(
        env: const <String, String>{},
        platformKey: key,
        tempDir: tempDir,
        // 移动端的 exe 路径是系统只读目录、位置记忆也不该被采用：两者都应被忽略。
        resolvedExecutable: '/system/bin/app_process64',
        storedLocation: '/somewhere/else',
        sandboxBase: sandboxBase,
        prepare: (path) async => tried.add(path),
      );
      expect(tried, <String>[p.join(sandboxBase, AppPaths.dataDirName)]);
      expect(resolved.path, p.join(sandboxBase, AppPaths.dataDirName));
      expect(resolved.source, DataRootSource.appSandbox, reason: key);
      expect(resolved.isFallback, isFalse, reason: key);
    }
  });

  test('移动端沙箱不可写时才退临时目录，并带原因', () async {
    final resolved = await AppPaths.resolve(
      env: const <String, String>{},
      platformKey: 'android',
      tempDir: tempDir,
      sandboxBase: sandboxBase,
      prepare: (path) async {
        if (path == p.join(sandboxBase, AppPaths.dataDirName)) {
          throw const FileSystemException('只读沙箱');
        }
      },
    );
    expect(resolved.path, p.join(tempDir, AppPaths.dataDirName));
    expect(resolved.source, DataRootSource.tempFallback);
    expect(resolved.isFallback, isTrue);
    expect(resolved.fallbackReason, contains('只读沙箱'));
  });

  test('MDIARY_HOME 在移动端仍最高优先，且是唯一候选', () async {
    const override = '/data/local/tmp/mdiary-home';
    final tried = <String>[];
    final resolved = await AppPaths.resolve(
      env: const <String, String>{'MDIARY_HOME': override},
      platformKey: 'ios',
      tempDir: tempDir,
      storedLocation: '/somewhere/else',
      sandboxBase: sandboxBase,
      prepare: (path) async => tried.add(path),
    );
    expect(tried, <String>[p.join(override, AppPaths.dataDirName)]);
    expect(resolved.source, DataRootSource.envOverride);
  });

  test('移动端位置指针不存在：locationDirectory 为 null，读写语义正确', () async {
    for (final key in <String>['android', 'ios']) {
      expect(
        AppPaths.locationDirectory(
          env: const <String, String>{'HOME': '/home/me'},
          platformKey: key,
          resolvedExecutable: '/system/bin/app_process64',
        ),
        isNull,
        reason: key,
      );
    }
    const store = DataLocationStore(null);
    expect(store.filePath, isNull);
    expect(store.read(), isNull);
    await expectLater(
      store.write('/data/user/0/com.mdiary.mdiary/files/MDiary'),
      throwsA(isA<DataRootUnavailable>()),
    );
  });

  test('platformDataDir：移动端只认 sandboxBase（未提供时给出目录名提示）', () {
    expect(
      AppPaths.platformDataDir(platformKey: 'android', sandboxBase: sandboxBase),
      p.join(sandboxBase, AppPaths.dataDirName),
    );
    expect(AppPaths.platformDataDir(platformKey: 'ios'), AppPaths.dataDirName);
  });

  test('内置 llama 引擎：移动端不支持（preflight 拒绝 + 文案说明）', () {
    expect(llamaEngineSupportedOnPlatform('windows'), isTrue);
    expect(llamaEngineSupportedOnPlatform('macos'), isTrue);
    expect(llamaEngineSupportedOnPlatform('linux'), isTrue);
    expect(llamaEngineSupportedOnPlatform('android'), isFalse);
    expect(llamaEngineSupportedOnPlatform('ios'), isFalse);

    for (final key in <String>['android', 'ios']) {
      final engine = LlamaEngine(
        platformKey: key,
        root: p.join(tempDir, 'llama-$key'),
        hardwareProbe: () => const <LlamaBackend>[LlamaBackend.cpu],
      );
      final problem = engine.preflight('qwen3-8b');
      expect(problem, isNotNull, reason: key);
      expect(problem, contains('不提供内置'), reason: key);
      expect(problem, contains('移动端'), reason: key);
      expect(llamaBackendChainLabel(key), contains('不提供'));
      expect(llamaBackendPlatformNote(key), contains('移动端'));
    }
  });
}