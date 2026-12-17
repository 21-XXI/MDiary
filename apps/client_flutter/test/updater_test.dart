import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/core/updater.dart';

void main() {
  test('版本号比较：按数字段逐段比，前缀 v 与构建号忽略', () {
    expect(compareVersions('2.17.0', '2.16.2'), 1);
    expect(compareVersions('v2.16.2', '2.16.2'), 0);
    expect(compareVersions('2.16.10', '2.16.2'), 1);
    expect(compareVersions('2.9', '2.10.0'), -1);
    expect(compareVersions('2.17', '2.17.0'), 0);
  });

  test('解析 latest release：只认更新的正式版，优先 Windows zip', () {
    Map<String, dynamic> release({
      required String tag,
      List<Map<String, Object?>>? assets,
      String body = '更新说明',
    }) => <String, dynamic>{
      'tag_name': tag,
      'body': body,
      'assets':
          assets ??
          <Map<String, Object?>>[
            <String, Object?>{
              'name': 'MDiary-2.17.0-windows-x64.zip',
              'browser_download_url':
                  'https://github.com/21-XXI/MDiary/releases/download/v2.17.0/MDiary-2.17.0-windows-x64.zip',
              'size': 12345,
              'digest': 'sha256:abc123',
            },
          ],
    };

    // 固定一个旧基线版本，避免应用升版后夹具失效。
    UpdateInfo? parseRelease(Map<String, dynamic> json) =>
        parseLatestRelease(json, currentVersion: '2.16.0');

    final info = parseRelease(release(tag: 'v2.17.0'));
    expect(info, isNotNull);
    expect(info!.version, '2.17.0');
    expect(info.tag, 'v2.17.0');
    expect(info.notes, '更新说明');
    expect(info.sha256, 'abc123');
    expect(info.assetName, 'MDiary-2.17.0-windows-x64.zip');

    expect(
      parseRelease(release(tag: 'v2.16.0')),
      isNull,
      reason: '同版本不算更新',
    );
    expect(parseRelease(release(tag: 'v2.15.9')), isNull);
    expect(
      parseRelease(release(tag: 'v2.17.0-beta.1')),
      isNull,
      reason: '预发布跳过',
    );
    expect(
      parseRelease(
        release(
          tag: 'v2.17.0',
          assets: <Map<String, Object?>>[
            <String, Object?>{
              'name': 'source.tar.gz',
              'browser_download_url': 'https://example.com/source.tar.gz',
            },
          ],
        ),
      ),
      isNull,
      reason: '没有 zip 资产不算可更新',
    );
    final multi = parseRelease(
      release(
        tag: 'v2.17.0',
        assets: <Map<String, Object?>>[
          <String, Object?>{
            'name': 'MDiary-2.17.0-linux.tar.gz',
            'browser_download_url': 'https://example.com/linux.tar.gz',
          },
          <String, Object?>{
            'name': 'MDiary-2.17.0-windows-x64.zip',
            'browser_download_url': 'https://example.com/win.zip',
          },
          <String, Object?>{
            'name': 'md5.txt',
            'browser_download_url': 'https://example.com/md5.txt',
          },
        ],
      ),
    );
    expect(multi!.downloadUrl, 'https://example.com/win.zip');
  });

  test('安装脚本：带等进程退出、解压、覆盖、重启，路径单引号被转义', () {
    final script = buildInstallScript(
      zipPath: r"C:\Users\O'Brien\AppData\Local\Temp\update.zip",
      installDir: r'C:\MDiary',
      exePath: r'C:\MDiary\mdiary.exe',
      pid: 4321,
    );
    expect(script, contains('Wait-Process -Id 4321'));
    expect(script, contains("Expand-Archive -LiteralPath 'C:\\Users\\O''Brien"));
    expect(script, contains("-Destination 'C:\\MDiary' -Recurse -Force"));
    expect(script, contains("Start-Process -FilePath 'C:\\MDiary\\mdiary.exe'"));
    expect(script, contains(r'$tmp = Join-Path $env:TEMP'));
  });

  test('下载更新包：本地 HTTP 服务返回 zip，sha256 对得上才落盘', () async {
    final payload = utf8.encode('fake-zip-bytes');
    final digest = sha256.convert(payload).toString();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      request.response.add(payload);
      await request.response.close();
    });
    final url = 'http://127.0.0.1:${server.port}/MDiary-2.17.0-windows-x64.zip';
    final cache = Directory.systemTemp.createTempSync('mdiary_update_test_');
    addTearDown(() {
      if (cache.existsSync()) cache.deleteSync(recursive: true);
    });

    final info = UpdateInfo(
      version: '2.17.0',
      tag: 'v2.17.0',
      notes: '',
      downloadUrl: url,
      assetName: 'MDiary-2.17.0-windows-x64.zip',
      sizeBytes: payload.length,
      sha256: digest,
    );
    var progressed = 0;
    final file = await downloadUpdateZip(
      info,
      cacheDir: cache,
      onProgress: (received, total) => progressed = received,
    );
    expect(file.existsSync(), isTrue);
    expect(file.readAsBytesSync(), payload);
    expect(progressed, payload.length);
    expect(
      File('${file.path}.part').existsSync(),
      isFalse,
      reason: '临时 .part 应改名而不是残留',
    );

    final bad = UpdateInfo(
      version: '2.17.0',
      tag: 'v2.17.0',
      notes: '',
      downloadUrl: url,
      assetName: 'bad.zip',
      sizeBytes: payload.length,
      sha256: '0' * 64,
    );
    await expectLater(
      downloadUpdateZip(bad, cacheDir: cache),
      throwsA(isA<UpdateException>()),
    );
    expect(File('${cache.path}/bad.zip').existsSync(), isFalse);
  });
}