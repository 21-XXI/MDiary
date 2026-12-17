@TestOn('windows')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/rag/llama_models.dart';
import 'package:path/path.dart' as p;

/// 模型按需下载：目录解析、断点续传、镜像回退、完整性校验。
void main() {
  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('mdiary_llama_dl');
  });

  tearDown(() {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  test('模型名容忍 .gguf 后缀与 -latest 尾巴', () {
    expect(llamaModelSpecFor('qwen3-8b')?.fileName, 'qwen3-8b.gguf');
    expect(llamaModelSpecFor('qwen3-8b.gguf')?.key, 'qwen3-8b');
    expect(llamaModelSpecFor('bge-m3-latest')?.key, 'bge-m3');
    expect(llamaModelSpecFor('随便什么'), isNull);
  });

  group('下载器（mock 源）', () {
    late List<int> payload;
    late HttpServer good;
    late HttpServer bad;
    int goodHits = 0;
    String? lastRange;

    setUp(() async {
      payload = List<int>.generate(4096, (i) => i % 256);
      goodHits = 0;
      lastRange = null;
      good = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      good.listen((request) async {
        goodHits++;
        lastRange = request.headers.value('range');
        var start = 0;
        if (lastRange != null) {
          start = int.parse(
            RegExp(r'bytes=(\d+)-').firstMatch(lastRange!)!.group(1)!,
          );
          request.response.statusCode = 206;
        }
        request.response.headers.contentType = ContentType.binary;
        request.response.add(payload.sublist(start));
        await request.response.close();
      });
      bad = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      bad.listen((request) async {
        request.response.statusCode = 500;
        await request.response.close();
      });
    });

    tearDown(() async {
      await good.close(force: true);
      await bad.close(force: true);
    });

    LlamaModelSpec specFor(List<String> urls, {int? size}) => LlamaModelSpec(
      key: 'test-model',
      fileName: 'test-model.gguf',
      urls: urls,
      sizeBytes: size ?? payload.length,
      label: '测试模型',
    );

    test('全新下载：落盘改名，大小校验通过', () async {
      final spec = specFor(<String>['http://127.0.0.1:${good.port}/m.gguf']);
      final path = await LlamaModelDownloader().download(spec, temp.path);
      expect(File(path).readAsBytesSync(), payload);
      expect(p.basename(path), 'test-model.gguf');
      expect(File('$path.part').existsSync(), isFalse);
      // 已存在直接返回，不再请求
      final before = goodHits;
      await LlamaModelDownloader().download(spec, temp.path);
      expect(goodHits, before);
    });

    test('断点续传：.part 已有前一半，Range 续接', () async {
      final part = File(p.join(temp.path, 'test-model.gguf.part'));
      part.writeAsBytesSync(payload.sublist(0, 1024));
      final spec = specFor(<String>['http://127.0.0.1:${good.port}/m.gguf']);
      final path = await LlamaModelDownloader().download(spec, temp.path);
      expect(lastRange, 'bytes=1024-');
      expect(File(path).readAsBytesSync(), payload);
    });

    test('第一个源 500 → 自动换镜像', () async {
      final spec = specFor(<String>[
        'http://127.0.0.1:${bad.port}/m.gguf',
        'http://127.0.0.1:${good.port}/m.gguf',
      ]);
      final path = await LlamaModelDownloader().download(spec, temp.path);
      expect(File(path).readAsBytesSync(), payload);
    });

    test('大小不符 → 报错并保留 .part 供续传', () async {
      final spec = specFor(
        <String>['http://127.0.0.1:${good.port}/m.gguf'],
        size: payload.length + 1,
      );
      await expectLater(
        LlamaModelDownloader().download(spec, temp.path),
        throwsA(isA<LlamaModelUnavailable>()),
      );
      expect(
        File(p.join(temp.path, 'test-model.gguf.part')).existsSync(),
        isTrue,
      );
    });

    test('全部源不通 → 说清模型名与手动放置路径', () async {
      final spec = specFor(<String>['http://127.0.0.1:${bad.port}/m.gguf']);
      await expectLater(
        LlamaModelDownloader().download(spec, temp.path),
        throwsA(
          isA<LlamaModelUnavailable>().having(
            (e) => e.message,
            'message',
            allOf(contains('test-model'), contains(temp.path)),
          ),
        ),
      );
    });
  });
}