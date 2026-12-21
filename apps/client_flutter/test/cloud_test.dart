@TestOn('windows')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/core/secret_store.dart';
import 'package:mdiary/rag/answer.dart';
import 'package:mdiary/rag/cloud_client.dart';
import 'package:mdiary/rag/model_registry.dart';
import 'package:mdiary/rag/rag_settings.dart';
import 'package:mdiary/state/model_settings.dart';
import 'package:path/path.dart' as p;

/// 2.0.3：云端开关、API Key 加密、云端问答/摘要客户端。
void main() {
  test('API Key 加密：fss 往返，引用串不含明文', () async {
    const plain = 'sk-test-1234567890';
    final cipher = await SecretStore.protect(plain);
    expect(cipher, isNotEmpty);
    expect(cipher.contains(plain), isFalse);
    expect(cipher, startsWith('fss:'));
    expect(SecretStore.unprotect(cipher), plain);
    expect(SecretStore.unprotect('fss:不存在'), isNull);
    expect(SecretStore.unprotect('dpapi:not-base64'), isNull);
    expect(SecretStore.unprotect(''), isNull);
  });

  test('云端开关与字段：默认关闭，Key 加密存储', () async {
    const settings = RagSettings();
    expect(settings.cloudEnabled, isFalse);
    expect(settings.hasCloudKey, isFalse);

    final enabled = settings.copyWith(
      cloudEnabled: true,
      cloudModel: 'gpt-4o-mini',
      cloudBaseUrl: 'https://api.openai.com/v1',
      cloudApiKeyCipher: await SecretStore.protect('sk-abc'),
    );
    final json = const JsonEncoder.withIndent('  ').convert(enabled.toJson());
    expect(json.contains('sk-abc'), isFalse, reason: '落盘不能是明文');
    final reloaded = RagSettings.fromJson(
      jsonDecode(json) as Map<String, Object?>,
    );
    expect(reloaded.cloudEnabled, isTrue);
    expect(SecretStore.unprotect(reloaded.cloudApiKeyCipher), 'sk-abc');
  });

  group('平台抽象层：密钥存储', () {
    test('旧 b64 密文只读兼容（历史非 Windows 回落）', () {
      final legacy = 'b64:${base64Url.encode(utf8.encode('sk-old'))}';
      expect(SecretStore.unprotect(legacy), 'sk-old');
    });

    test('release 后引用失效，密钥不滞留', () async {
      final cipher = await SecretStore.protect('sk-temp');
      expect(SecretStore.unprotect(cipher), 'sk-temp');
      await SecretStore.release(cipher);
      expect(SecretStore.unprotect(cipher), isNull);
    });

    test('控制器启动把旧密文迁移为 fss 并落盘', () async {
      final dir = Directory.systemTemp.createTempSync('mdiary_secret_mig_');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final legacy = 'b64:${base64Url.encode(utf8.encode('sk-legacy'))}';
      final ragStore = RagSettingsStore(path: p.join(dir.path, 'settings.json'));
      ragStore.save(
        const RagSettings().copyWith(
          cloudEnabled: true,
          cloudApiKeyCipher: legacy,
        ),
      );
      final regStore = ModelRegistryStore(path: p.join(dir.path, 'models.json'));
      final controller = ModelSettingsController(
        ragSettingsStore: ragStore,
        modelRegistryStore: regStore,
      );
      addTearDown(controller.dispose);
      // 迁移是构造时发起的异步任务：等事件队列跑完。
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final profile = controller.modelRegistry.byId('cloud-generate');
      expect(profile, isNotNull);
      expect(profile!.apiKeyCipher, startsWith('fss:'));
      expect(SecretStore.unprotect(profile.apiKeyCipher), 'sk-legacy');
      // 落盘的也是 fss 引用，旧密文不再出现在 models.json。
      final reloaded = regStore.load().byId('cloud-generate');
      expect(reloaded!.apiKeyCipher, startsWith('fss:'));
      expect(regStore.load().toJson().toString().contains('b64:'), isFalse);
    });
  });

  group('云端客户端（本地假服务）', () {
    late HttpServer server;
    late CloudConfig config;
    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        if (request.uri.path.endsWith('/models')) {
          request.response.statusCode = 200;
          request.response.write('{"data":[]}');
          await request.response.close();
          return;
        }
        final body = await utf8.decoder.bind(request).join();
        final payload = jsonDecode(body) as Map<String, dynamic>;
        final response = request.response;
        if (payload['stream'] == true) {
          response.headers.contentType = ContentType(
            'text',
            'event-stream',
            charset: 'utf-8',
          );
          for (final part in <String>['你', '好', '世界']) {
            response.write(
              'data: ${jsonEncode(<String, Object>{
                    'choices': <Object>[
                      <String, Object>{
                        'delta': <String, String>{'content': part},
                      },
                    ],
                  })}\n\n',
            );
          }
          response.write('data: [DONE]\n\n');
        } else {
          response.headers.contentType = ContentType.json;
          final content = jsonEncode(<String, Object>{
            'summary': '云端摘要',
            'tags': <String>['工作'],
          });
          response.write(
            jsonEncode(<String, Object>{
              'choices': <Object>[
                <String, Object>{
                  'message': <String, String>{'content': content},
                },
              ],
            }),
          );
        }
        await response.close();
      });
      config = CloudConfig(
        baseUrl: 'http://127.0.0.1:${server.port}/v1',
        model: 'test-model',
        apiKey: 'sk-test',
      );
    });

    tearDown(() async {
      await server.close(force: true);
    });

    test('流式问答拼接分片', () async {
      final answerer = CloudAnswerer(config);
      expect(await answerer.isAvailable(), isTrue);
      final chunks = await answerer
          .streamAnswer(
            question: '去年做了什么？',
            sources: <AnswerSource>[
              AnswerSource(
                label: '杭州',
                date: DateTime(2026, 11, 1),
                text: '去了西湖。',
                kind: 'entry',
              ),
            ],
          )
          .toList();
      expect(chunks.join(), '你好世界');
    });

    test('非流式摘要解析 JSON', () async {
      final summarizer = CloudSummarizer(config);
      final result = await summarizer.summarize(
        title: '报销',
        date: DateTime(2026, 11, 3),
        body: '住宿费 380 元。',
        tags: const <String>[],
      );
      expect(result.summary, '云端摘要');
      expect(result.tags, <String>['工作']);
    });
  });

  group('思考型模型（v2.9.2）', () {
    HttpServer? server;
    var requests = <Map<String, dynamic>>[];

    Future<CloudConfig> start(
      Future<void> Function(HttpRequest, Map<String, dynamic>) handler,
    ) async {
      requests = <Map<String, dynamic>>[];
      final http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server = http;
      http.listen((request) async {
        if (request.uri.path.endsWith('/models')) {
          request.response.statusCode = 200;
          request.response.write('{"data":[]}');
          await request.response.close();
          return;
        }
        final body = await utf8.decoder.bind(request).join();
        final payload = jsonDecode(body) as Map<String, dynamic>;
        requests.add(payload);
        await handler(request, payload);
      });
      return CloudConfig(
        baseUrl: 'http://127.0.0.1:${http.port}/v1',
        model: 'reasoning-test',
        apiKey: 'sk-test',
      );
    }

    tearDown(() async {
      await server?.close(force: true);
      server = null;
    });

    void reply(HttpRequest request, Map<String, Object?> message, String finish) {
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode(<String, Object>{
          'choices': <Object>[
            <String, Object>{'message': message, 'finish_reason': finish},
          ],
        }),
      );
    }

    test('默认带 thinking:disabled，正文直接可读', () async {
      final config = await start((request, payload) async {
        reply(request, <String, Object?>{
          'content': '计划好了',
          'reasoning_content': '',
        }, 'stop');
        await request.response.close();
      });
      final text = await CloudCompleter(config).complete('排个计划');
      expect(text, '计划好了');
      expect(requests.single['max_tokens'], CloudCompleter.defaultMaxTokens);
      expect(
        requests.single['thinking'],
        <String, String>{'type': 'disabled'},
        reason: '思考型模型必须关掉 thinking 才有正文',
      );
    });

    test('正文为空且 finish_reason=length：自动加大预算重发', () async {
      final config = await start((request, payload) async {
        final maxTokens = payload['max_tokens'] as int? ?? 0;
        if (maxTokens < 12000) {
          reply(request, <String, Object?>{
            'content': '',
            'reasoning_content': '先想想材料怎么排…',
          }, 'length');
        } else {
          reply(request, <String, Object?>{'content': '{"days":[]}'}, 'stop');
        }
        await request.response.close();
      });
      final text = await CloudCompleter(config).complete('排个计划');
      expect(text, '{"days":[]}');
      expect(requests, hasLength(2));
      expect(requests.first['max_tokens'], CloudCompleter.defaultMaxTokens);
      expect(requests.last['max_tokens'], CloudCompleter.maxBudget);
    });

    test('服务端不认 thinking（400）→ 退回不带参数的请求', () async {
      var rejected = 0;
      final config = await start((request, payload) async {
        if (payload.containsKey('thinking')) {
          rejected++;
          request.response.statusCode = 400;
          request.response.write(
            jsonEncode(<String, Object>{
              'error': <String, String>{'message': 'Unrecognized field: thinking'},
            }),
          );
        } else {
          reply(request, <String, Object?>{'content': '退回后正常'}, 'stop');
        }
        await request.response.close();
      });
      final text = await CloudCompleter(config).complete('你好');
      expect(text, '退回后正常');
      expect(rejected, 1);
      expect(requests.first.containsKey('thinking'), isTrue);
      expect(requests.last.containsKey('thinking'), isFalse);
    });

    test('空正文且没有截断：报清楚原因，不再只说「空内容」', () async {
      final config = await start((request, payload) async {
        reply(request, <String, Object?>{'content': '  '}, 'stop');
        await request.response.close();
      });
      await expectLater(
        CloudCompleter(config).complete('你好'),
        throwsA(
          isA<CloudUnavailable>().having(
            (error) => error.message,
            'message',
            contains('空内容'),
          ),
        ),
      );
      expect(requests, hasLength(1), reason: '不是预算问题就不要重发');
    });
  });
}
