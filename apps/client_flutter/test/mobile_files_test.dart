import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/core/mobile_files.dart';

/// 平台中立：Android 文件通道（SAF 目录导出/导入 / FileProvider 系统分享）的参数与异常回落。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MobileFilesChannel.channel;

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('exportDirectory：传 sourceDir/title 并返回原生结果', () async {
    MethodCall? seen;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          seen = call;
          return true;
        });
    expect(
      await MobileFilesChannel.exportDirectory(
        '/data/app/tmp',
        title: '选择导出位置',
      ),
      isTrue,
    );
    expect(seen?.method, 'exportDirectory');
    expect(seen?.arguments, <String, Object?>{
      'sourceDir': '/data/app/tmp',
      'title': '选择导出位置',
    });
  });

  test('exportDirectory：原生异常 / 未实现时安静返回 false', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          throw PlatformException(code: 'BUSY', message: '选目录弹窗已打开');
        });
    expect(await MobileFilesChannel.exportDirectory('/tmp/x'), isFalse);

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    expect(await MobileFilesChannel.exportDirectory('/tmp/x'), isFalse);
  });

  test('importDirectory：传 targetDir/title 并静默异常 / 未实现', () async {
    MethodCall? seen;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          seen = call;
          return true;
        });
    expect(
      await MobileFilesChannel.importDirectory(
        '/data/app/.import_staging/library_1',
        title: '选择包含 .md 的目录',
      ),
      isTrue,
    );
    expect(seen?.method, 'importDirectory');
    expect(seen?.arguments, <String, Object?>{
      'targetDir': '/data/app/.import_staging/library_1',
      'title': '选择包含 .md 的目录',
    });

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          throw PlatformException(code: 'INVALID_TARGET');
        });
    expect(await MobileFilesChannel.importDirectory('/tmp/in'), isFalse);

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    expect(await MobileFilesChannel.importDirectory('/tmp/in'), isFalse);
  });

  test('shareFile：传 path/mimeType/subject 并静默异常', () async {
    MethodCall? seen;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          seen = call;
          return true;
        });
    expect(
      await MobileFilesChannel.shareFile(
        '/tmp/out.md',
        mimeType: 'text/markdown',
        subject: '标题',
      ),
      isTrue,
    );
    expect(seen?.method, 'shareFile');
    expect(seen?.arguments, <String, Object?>{
      'path': '/tmp/out.md',
      'mimeType': 'text/markdown',
      'subject': '标题',
    });

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          throw PlatformException(code: 'INVALID_FILE');
        });
    expect(await MobileFilesChannel.shareFile('/tmp/out.md'), isFalse);
  });
}
