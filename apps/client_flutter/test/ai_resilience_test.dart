import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/rag/model_registry.dart';
import 'package:mdiary/rag/prompt_budget.dart';
import 'package:mdiary/rag/resilience.dart';

/// P0 稳定性：瞬时失败重试 / 流式首 chunk 前重试 / 提示词预算 / 备用模型配置。
void main() {
  test('withAiRetry：瞬时错误退避重试后成功', () async {
    var calls = 0;
    final result = await withAiRetry(() async {
      calls++;
      if (calls < 3) throw const SocketException('connection reset');
      return 'ok';
    });
    expect(result, 'ok');
    expect(calls, 3);
  });

  test('withAiRetry：非瞬时错误立即抛，不重试', () async {
    var calls = 0;
    await expectLater(
      withAiRetry(() async {
        calls++;
        throw StateError('模型没有返回合法 JSON');
      }),
      throwsA(isA<StateError>()),
    );
    expect(calls, 1);
  });

  test('withAiRetry：llama-server 崩溃（500 terminated）会重试', () async {
    var calls = 0;
    final result = await withAiRetry(() async {
      calls++;
      if (calls == 1) {
        throw Exception(
          'Ollama 返回 500：llama-server process has terminated: exit status 0xc0000409',
        );
      }
      return 'recovered';
    });
    expect(result, 'recovered');
    expect(calls, 2);
  });

  test('withAiRetry：重试耗尽抛最后一次错误', () async {
    var calls = 0;
    await expectLater(
      withAiRetry(() async {
        calls++;
        throw const SocketException('down');
      }, attempts: 2),
      throwsA(isA<SocketException>()),
    );
    expect(calls, 2);
  });

  test('流式：首 chunk 前失败可重开，吐字后失败不重开', () async {
    var opens = 0;
    final chunks = <String>[];
    await for (final chunk in retryStreamBeforeFirstChunk(() async* {
      opens++;
      if (opens < 3) throw const SocketException('early crash');
      yield 'a';
      yield 'b';
    })) {
      chunks.add(chunk);
    }
    expect(chunks, <String>['a', 'b']);
    expect(opens, 3);

    var lateOpens = 0;
    await expectLater(
      retryStreamBeforeFirstChunk(() async* {
        lateOpens++;
        yield 'partial';
        throw const SocketException('mid crash');
      }).drain<void>(),
      throwsA(isA<SocketException>()),
    );
    expect(lateOpens, 1, reason: '已吐字后不允许重开，避免回答重复');
  });

  test('estimateTokens：CJK 一字一 token，ASCII 四字符一 token', () {
    expect(estimateTokens('你好世界'), 4);
    expect(estimateTokens('abcd'), 1);
    expect(estimateTokens('abc'), 1);
  });

  test('budgetPrompt：超预算保留头尾且落在预算内', () {
    final long = '头' * 4000 + '中' * 4000 + '尾' * 2000;
    final budgeted = budgetPrompt(long, 3000);
    expect(estimateTokens(budgeted), lessThanOrEqualTo(3000));
    expect(budgeted.startsWith('头'), isTrue);
    expect(budgeted.endsWith('尾'), isTrue);
    expect(budgeted, contains('省略'));
    expect(budgetPrompt('短提示', 3000), '短提示');
  });

  test('ModelRegistry：roles_fallback 往返 / 设置 / 删 profile 清理', () {
    const primary = ModelProfile(
      id: 'p1',
      name: '主',
      provider: 'ollama',
      baseUrl: 'http://127.0.0.1:11434',
      model: 'qwen3:8b',
    );
    const backup = ModelProfile(
      id: 'p2',
      name: '备',
      provider: 'ollama',
      baseUrl: 'http://127.0.0.1:11434',
      model: 'qwen3:4b',
    );
    final registry = ModelRegistry(profiles: <ModelProfile>[primary, backup])
        .withRole(ModelRole.chat, 'p1')
        .withFallback(ModelRole.chat, 'p2');
    expect(registry.fallbackFor(ModelRole.chat)?.model, 'qwen3:4b');

    final round = ModelRegistry.fromJson(registry.toJson());
    expect(round.fallbackFor(ModelRole.chat)?.id, 'p2');

    final removed = round.withoutProfile('p2');
    expect(removed.fallbackFor(ModelRole.chat), isNull);
    expect(removed.profileFor(ModelRole.chat)?.id, 'p1');
  });
}
