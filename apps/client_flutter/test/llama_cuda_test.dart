@TestOn('windows')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/rag/llama_cuda.dart';
import 'package:path/path.dart' as p;

/// CUDA 后端按需下载：资产挑选、下载解压到 llama 根目录。
void main() {
  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('mdiary_cuda_test');
  });

  tearDown(() {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  test('资产挑选：只认 *-llama-cuda-addon.zip，不误选主包', () {
    final info = pickCudaAddonAsset(<String, dynamic>{
      'assets': <Object?>[
        <String, Object?>{
          'name': 'MDiary-1.0.0-windows-x64.zip',
          'browser_download_url': 'https://example.com/main.zip',
          'size': 100,
        },
        <String, Object?>{
          'name': 'MDiary-1.0.0-llama-cuda-addon.zip',
          'browser_download_url': 'https://example.com/cuda.zip',
          'size': 200,
        },
      ],
    });
    expect(info, isNotNull);
    expect(info!.url, 'https://example.com/cuda.zip');
    expect(info.name, 'MDiary-1.0.0-llama-cuda-addon.zip');
    expect(info.sizeBytes, 200);

    expect(
      pickCudaAddonAsset(<String, dynamic>{
        'assets': <Object?>[
          <String, Object?>{
            'name': 'MDiary-1.0.0-windows-x64.zip',
            'browser_download_url': 'https://example.com/main.zip',
          },
        ],
      }),
      isNull,
    );
  });

  test('下载并解压：zip 里的 llama/bin/cuda 落到根目录父级，zip 用完即删', () async {
    final stage = Directory(p.join(temp.path, 'stage'))..createSync();
    final cudaDir = Directory(p.join(stage.path, 'llama', 'bin', 'cuda'))
      ..createSync(recursive: true);
    File(p.join(cudaDir.path, 'llama-server.exe'))
        .writeAsStringSync('fake-server');
    File(p.join(cudaDir.path, 'payload.bin')).writeAsBytesSync(<int>[1, 2, 3]);
    final zipPath = p.join(temp.path, 'addon.zip');
    final tar = await Process.run('tar.exe', <String>[
      '-a',
      '-c',
      '-f',
      zipPath,
      '-C',
      stage.path,
      'llama',
    ]);
    expect(tar.exitCode, 0, reason: '${tar.stderr}');
    final payload = File(zipPath).readAsBytesSync();

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      request.response.headers.contentType = ContentType.binary;
      request.response.add(payload);
      await request.response.close();
    });

    final installRoot = p.join(temp.path, 'installed');
    Directory(installRoot).createSync();
    final llamaRoot = p.join(installRoot, 'llama');
    await CudaBackendDownloader(
      urlOverride:
          'http://127.0.0.1:${server.port}/MDiary-1.0.0-llama-cuda-addon.zip',
    ).downloadAndInstall(llamaRoot);

    expect(
      File(p.join(llamaRoot, 'bin', 'cuda', 'llama-server.exe')).existsSync(),
      isTrue,
    );
    expect(
      File(p.join(llamaRoot, 'bin', 'cuda', 'payload.bin')).existsSync(),
      isTrue,
    );
    expect(File(p.join(llamaRoot, 'cuda-addon.zip')).existsSync(), isFalse);
    expect(
      File('${p.join(llamaRoot, 'cuda-addon.zip')}.part').existsSync(),
      isFalse,
    );
  });
}
