import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:mdiary/rag/cloud_client.dart';
import 'package:mdiary/rag/model_registry.dart';
import 'package:mdiary/rag/model_runtime.dart';
import 'package:mdiary/rag/rag_settings.dart';

/// 起一个假的 OpenAI 兼容服务：返回指定状态码/正文，并记录命中次数。
class _FakeCloud {
  _FakeCloud._(this._server, this.status, this.body);

  final HttpServer _server;
  final int status;
  final String body;
  int hits = 0;

  String get baseUrl => 'http://127.0.0.1:${_server.port}';

  static Future<_FakeCloud> start({int status = 200, String? body}) async {
    late _FakeCloud cloud;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    cloud = _FakeCloud._(
      server,
      status,
      body ??
          jsonEncode(<String, Object?>{
            'choices': <Object?>[
              <String, Object?>{
                'message': <String, Object?>{'content': '备用回答'},
                'finish_reason': 'stop',
              },
            ],
          }),
    );
    server.listen((request) async {
      cloud.hits++;
      await request.drain<void>();
      request.response.statusCode = cloud.status;
      request.response.headers.contentType = ContentType.json;
      request.response.write(cloud.body);
      await request.response.close();
    });
    return cloud;
  }

  Future<void> close() => _server.close(force: true);
}

ModelProfile _cloudProfile(String id, String baseUrl) => ModelProfile(
  id: id,
  name: id,
  provider: 'openai',
  baseUrl: baseUrl,
  model: 'fake-model',
  apiKeyCipher: 'cipher',
);

void main() {
  group('ModelRuntime 降级链', () {
    late Directory dir;
    late String statsPath;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('mdiary_runtime_');
      statsPath = p.join(dir.path, 'model_stats.jsonl');
    });

    tearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    List<Map<String, Object?>> readStats() {
      final file = File(statsPath);
      if (!file.existsSync()) return const <Map<String, Object?>>[];
      return <Map<String, Object?>>[
        for (final line in file.readAsLinesSync())
          if (line.trim().isNotEmpty)
            jsonDecode(line) as Map<String, Object?>,
      ];
    }

    ModelRuntime runtimeFor(
      List<ModelProfile> profiles, {
      Map<ModelRole, String> roles = const <ModelRole, String>{},
      Map<ModelRole, String> fallbacks = const <ModelRole, String>{},
    }) => ModelRuntime(
      registry: ModelRegistry(
        profiles: profiles,
        roleProfiles: roles,
        fallbackRoles: fallbacks,
      ),
      settings: const RagSettings(),
      decrypt: (cipher) => cipher.isEmpty ? null : 'sk-test',
      statsPath: statsPath,
    );

    test('401 不降级：备用模型一次都不请求', () async {
      final primary = await _FakeCloud.start(status: 401, body: '{"error":{}}');
      final backup = await _FakeCloud.start();
      addTearDown(primary.close);
      addTearDown(backup.close);

      final runtime = runtimeFor(
        <ModelProfile>[
          _cloudProfile('p1', primary.baseUrl),
          _cloudProfile('p2', backup.baseUrl),
        ],
        roles: <ModelRole, String>{ModelRole.chat: 'p1'},
        fallbacks: <ModelRole, String>{ModelRole.chat: 'p2'},
      );

      await expectLater(
        runtime.complete(ModelRole.chat, '你好'),
        throwsA(isA<CloudUnavailable>()),
      );
      expect(primary.hits, 1);
      expect(backup.hits, 0, reason: '401 属于配置错误，换模型只会继续失败');
      final stats = readStats();
      expect(stats, hasLength(1));
      expect(stats.single['error_code'], 'E_AUTH');
    });

    test('5xx 降级：切到备用并记录 fallback 统计', () async {
      final primary = await _FakeCloud.start(status: 500, body: 'boom');
      final backup = await _FakeCloud.start();
      addTearDown(primary.close);
      addTearDown(backup.close);

      final runtime = runtimeFor(
        <ModelProfile>[
          _cloudProfile('p1', primary.baseUrl),
          _cloudProfile('p2', backup.baseUrl),
        ],
        roles: <ModelRole, String>{ModelRole.chat: 'p1'},
        fallbacks: <ModelRole, String>{ModelRole.chat: 'p2'},
      );

      final text = await runtime.complete(ModelRole.chat, '你好', tag: 'ask');
      expect(text, '备用回答');
      expect(primary.hits, greaterThanOrEqualTo(1), reason: '5xx 会先重试再降级');
      expect(backup.hits, 1);
      final stats = readStats();
      expect(stats, hasLength(2));
      expect(stats.first['ok'], isFalse);
      expect(stats.last['ok'], isTrue);
      expect('${stats.last['tag']}', contains('fallback:p2'));
      final health = runtime.health();
      expect(health.fold<int>(0, (sum, row) => sum + row.calls), 2);
      expect(health.fold<int>(0, (sum, row) => sum + row.failures), 1);
      expect(
        health.firstWhere((row) => row.profile == 'p2').failures,
        0,
        reason: '备用模型这一路是成功的',
      );
    });

    test('没配备用：直接抛出，只记一条失败', () async {
      final primary = await _FakeCloud.start(status: 500, body: 'boom');
      addTearDown(primary.close);

      final runtime = runtimeFor(
        <ModelProfile>[_cloudProfile('p1', primary.baseUrl)],
        roles: <ModelRole, String>{ModelRole.chat: 'p1'},
      );
      await expectLater(
        runtime.complete(ModelRole.chat, '你好'),
        throwsA(isA<CloudUnavailable>()),
      );
      expect(readStats(), hasLength(1));
    });

    test('备用是云端但没 Key：不进入降级链', () async {
      final runtime = ModelRuntime(
        registry: ModelRegistry(
          profiles: <ModelProfile>[
            const ModelProfile(
              id: 'p1',
              name: 'p1',
              provider: 'openai',
              baseUrl: 'http://127.0.0.1:1',
              model: 'm',
              apiKeyCipher: 'cipher',
            ),
            const ModelProfile(
              id: 'p2',
              name: 'p2',
              provider: 'openai',
              baseUrl: 'http://127.0.0.1:2',
              model: 'm',
            ),
          ],
          roleProfiles: const <ModelRole, String>{ModelRole.chat: 'p1'},
          fallbackRoles: const <ModelRole, String>{ModelRole.chat: 'p2'},
        ),
        settings: const RagSettings(),
        decrypt: (cipher) => cipher.isEmpty ? null : 'sk-test',
        statsPath: statsPath,
      );
      await expectLater(
        runtime.complete(ModelRole.chat, '你好'),
        throwsA(isA<Exception>()),
      );
      expect(readStats(), hasLength(1), reason: '备用不可用就不该尝试');
    });
  });
}
