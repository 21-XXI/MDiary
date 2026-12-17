import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'answer.dart';
import 'resilience.dart';
import 'summarizer.dart';

/// 云端（OpenAI 兼容）模型配置。
class CloudConfig {
  const CloudConfig({
    required this.baseUrl,
    required this.model,
    required this.apiKey,
    this.temperature = 0.3,
    this.extraBody = const <String, Object?>{},
  });

  final String baseUrl;
  final String model;
  final String apiKey;
  final double temperature;

  /// 追加进请求体的额外字段（内置引擎用来关思考：`chat_template_kwargs`）。
  /// 不覆盖标准字段。
  final Map<String, Object?> extraBody;

  /// 去掉末尾斜杠，拼出 `/chat/completions`。
  Uri get chatUri {
    final base = baseUrl.endsWith('/')
        ? baseUrl.substring(0, baseUrl.length - 1)
        : baseUrl;
    return Uri.parse('$base/chat/completions');
  }

  Uri get modelsUri {
    final base = baseUrl.endsWith('/')
        ? baseUrl.substring(0, baseUrl.length - 1)
        : baseUrl;
    return Uri.parse('$base/models');
  }

  Map<String, String> get headers => <String, String>{
    'Authorization': 'Bearer $apiKey',
  };
}

class CloudUnavailable implements Exception {
  CloudUnavailable(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 云端返回的一条消息：正文 + 思考过程（思考型模型才有）+ 结束原因。
class CloudMessage {
  const CloudMessage({
    required this.content,
    this.reasoning = '',
    this.finishReason = '',
  });

  final String content;
  final String reasoning;
  final String finishReason;

  bool get isEmpty => content.trim().isEmpty;

  /// `finish_reason=length`：输出预算被吃完（思考型模型把预算花在 reasoning 上）。
  bool get truncated => finishReason == 'length';
}

/// 已确认「不认识 thinking 参数」的服务地址（严格 OpenAI 兼容会直接 400）。
final Set<String> _thinkingUnsupported = <String>{};

/// 发一次 chat/completions。
///
/// 默认带 `thinking: {type: disabled}`：思考型模型（混元 hy4-flash、deepseek-r1 等）
/// 会先把 max_tokens 全花在 `reasoning_content` 上，正文为空、`finish_reason=length`，
/// 上层只能看到「云端返回了空内容」。服务端不认这个参数（400）时自动退回不带参数的请求。
Future<HttpClientResponse> _postChat(
  HttpClient client,
  CloudConfig config,
  Map<String, Object?> body, {
  required Duration timeout,
}) async {
  final base = config.baseUrl;
  final withThinking = !_thinkingUnsupported.contains(base);

  Future<HttpClientResponse> send(bool disableThinking) async {
    final request = await client.postUrl(config.chatUri);
    config.headers.forEach(request.headers.set);
    request.headers.contentType = ContentType(
      'application',
      'json',
      charset: 'utf-8',
    );
    final payload = <String, Object?>{...config.extraBody, ...body};
    if (disableThinking) {
      payload['thinking'] = <String, Object?>{'type': 'disabled'};
    }
    request.write(jsonEncode(payload));
    return request.close().timeout(timeout);
  }

  final response = await send(withThinking);
  if (!withThinking || response.statusCode != 400) return response;

  // 先读掉错误体再重发，避免连接悬挂。
  await response.transform(utf8.decoder).join();
  _thinkingUnsupported.add(base);
  final retry = await send(false);
  if (retry.statusCode != 200) {
    final text = await retry.transform(utf8.decoder).join();
    throw CloudUnavailable(CloudAnswerer.httpError(retry.statusCode, text));
  }
  return retry;
}

/// 解析非流式响应体。
CloudMessage _parseMessage(String body) {
  Object? decoded;
  try {
    decoded = jsonDecode(body);
  } on FormatException {
    throw CloudUnavailable('云端返回的不是 JSON：${_short(body)}');
  }
  if (decoded is! Map) throw CloudUnavailable('云端响应格式不对：${_short(body)}');
  final error = decoded['error'];
  if (error is Map) {
    throw CloudUnavailable('云端报错：${error['message'] ?? _short(body)}');
  }
  final choices = decoded['choices'];
  if (choices is! List || choices.isEmpty) {
    throw CloudUnavailable('云端响应里没有 choices');
  }
  final choice = choices.first;
  final message = choice is Map ? choice['message'] : null;
  return CloudMessage(
    content: message is Map ? '${message['content'] ?? ''}' : '',
    reasoning: message is Map ? '${message['reasoning_content'] ?? ''}' : '',
    finishReason: choice is Map ? '${choice['finish_reason'] ?? ''}' : '',
  );
}

String _short(String text) =>
    text.length <= 200 ? text : '${text.substring(0, 200)}…';

/// 空正文时给出能直接照做的原因（区分「预算被思考吃掉」和「模型就是没说话」）。
String _explainEmpty(CloudMessage message, int budget) {
  if (message.reasoning.isNotEmpty) {
    final limit = budget > 0 ? '$budget tokens' : '输出预算';
    final finish = message.finishReason.isEmpty
        ? ''
        : '，finish_reason=${message.finishReason}';
    return '模型把$limit全用在思考上，没有输出正文$finish；'
        '已自动加大输出预算仍未成功。请到「模型」里换一个非思考模型，或减少材料后重试';
  }
  final finish = message.finishReason.isEmpty
      ? ''
      : '（finish_reason=${message.finishReason}）';
  return '云端返回了空内容$finish；请重试或换一个模型';
}

/// 云端流式问答（OpenAI `chat/completions`，`stream: true`）。
class CloudAnswerer implements Answerer {
  CloudAnswerer(this.config);

  final CloudConfig config;

  @override
  String get modelId => 'cloud:${config.model}';

  @override
  Future<bool> isAvailable() async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    try {
      final request = await client.getUrl(config.modelsUri);
      config.headers.forEach(request.headers.set);
      final response = await request.close();
      await response.drain<void>();
      return response.statusCode == 200;
    } on Object {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  @override
  Future<String> complete(String prompt) async =>
      CloudCompleter(config).complete(prompt, maxTokens: 400);

  @override
  Stream<String> streamAnswer({
    required String question,
    required List<AnswerSource> sources,
    List<AnswerTurn> history = const <AnswerTurn>[],
  }) async* {
    if (sources.isEmpty) {
      yield '没有在日记里找到相关内容。';
      return;
    }
    final prompt = buildAnswerPrompt(
      question: question,
      sources: sources,
      history: history,
    );
    yield* retryStreamBeforeFirstChunk(() => _streamChat(prompt));
  }

  @override
  Stream<String> streamPrompt(String prompt) =>
      retryStreamBeforeFirstChunk(() => _streamChat(prompt));

  Stream<String> _streamChat(String prompt) async* {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final response = await _postChat(
        client,
        config,
        <String, Object?>{
          'model': config.model,
          'stream': true,
          'temperature': config.temperature,
          'messages': <Map<String, String>>[
            <String, String>{'role': 'user', 'content': prompt},
          ],
        },
        timeout: const Duration(minutes: 3),
      );
      if (response.statusCode != 200) {
        final body = await response.transform(utf8.decoder).join();
        throw CloudUnavailable(httpError(response.statusCode, body));
      }
      final lines = response
          .transform(utf8.decoder)
          .transform(const LineSplitter());
      var yieldedText = false;
      var sawReasoning = false;
      await for (final line in lines) {
        final text = line.trim();
        if (!text.startsWith('data:')) continue;
        final payload = text.substring(5).trim();
        if (payload == '[DONE]') break;
        Map<String, dynamic>? chunk;
        try {
          final decoded = jsonDecode(payload);
          if (decoded is Map<String, dynamic>) chunk = decoded;
        } on FormatException {
          continue;
        }
        final choices = chunk?['choices'];
        if (choices is! List || choices.isEmpty) continue;
        final delta = choices.first is Map ? (choices.first as Map)['delta'] : null;
        if (delta is Map) {
          final reasoning = '${delta['reasoning_content'] ?? ''}';
          if (reasoning.isNotEmpty) sawReasoning = true;
          final content = '${delta['content'] ?? ''}';
          if (content.isNotEmpty) {
            yieldedText = true;
            yield content;
          }
        }
      }
      if (!yieldedText && sawReasoning) {
        throw CloudUnavailable(
          '模型只吐了思考过程、没有正文；已尝试关闭思考，仍失败请换一个非思考模型',
        );
      }
    } on SocketException catch (error) {
      throw CloudUnavailable('连不上云端服务：${error.message}');
    } on HttpException catch (error) {
      throw CloudUnavailable('云端请求失败：${error.message}');
    } finally {
      client.close(force: true);
    }
  }

  static String httpError(int status, String body) =>
      _httpError(status, body);

  static String _httpError(int status, String body) {
    final short = _short(body);
    if (status == 401 || status == 403) {
      return 'API Key 无效或没有权限（$status）：$short';
    }
    if (status == 404) {
      return '地址或模型不对（404）：$short';
    }
    if (status == 429) {
      return '请求太频繁或额度用完了（429）：$short';
    }
    return '云端返回 $status：$short';
  }
}

/// 云端摘要 / 日报 / soul.md（OpenAI 兼容，非流式）。
class CloudSummarizer implements Summarizer {
  CloudSummarizer(this.config);

  final CloudConfig config;

  @override
  String get modelId => 'cloud:${config.model}';

  @override
  Future<bool> isAvailable() async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    try {
      final request = await client.getUrl(config.modelsUri);
      config.headers.forEach(request.headers.set);
      final response = await request.close();
      await response.drain<void>();
      return response.statusCode == 200;
    } on Object {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  @override
  Future<EntrySummary> summarize({
    required String title,
    required DateTime date,
    required String body,
    required List<String> tags,
  }) async {
    final prompt = SummaryPrompts.buildPrompt(
      title: title,
      date: date,
      body: body,
      tags: tags,
    );
    final content = await _complete(prompt, jsonMode: true);
    return SummaryPrompts.parseSummary(content);
  }

  @override
  Future<String> generateReport({
    required DateTime date,
    required List<ReportInput> items,
    required List<String> attachments,
  }) async {
    final prompt = SummaryPrompts.buildReportPrompt(
      date: date,
      items: items,
      attachments: attachments,
    );
    final content = await _complete(prompt, jsonMode: false);
    final text = SummaryPrompts.stripFence(content);
    if (text.isEmpty) throw CloudUnavailable('云端返回了空日报');
    return text;
  }

  @override
  Future<SoulSections> generateSoul({required String digest}) async {
    final prompt = SummaryPrompts.buildSoulPrompt(digest);
    final content = await _complete(prompt, jsonMode: true);
    final decoded = SummaryPrompts.parseJsonObject(content);
    String pick(String key) {
      final value = '${decoded[key] ?? ''}'.trim();
      return value.isEmpty ? '（模型没有给出）' : value;
    }

    return SoulSections(
      person: pick('person'),
      themes: pick('themes'),
      peoplePlaces: pick('people_places'),
      style: pick('style'),
      recent: pick('recent'),
    );
  }

  Future<String> _complete(String prompt, {required bool jsonMode}) =>
      withAiRetry(() => _completeOnce(prompt, jsonMode: jsonMode));

  Future<String> _completeOnce(String prompt, {required bool jsonMode}) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final response = await _postChat(
        client,
        config,
        <String, Object?>{
          'model': config.model,
          'stream': false,
          'temperature': config.temperature,
          if (jsonMode) 'response_format': <String, String>{'type': 'json_object'},
          'messages': <Map<String, String>>[
            <String, String>{'role': 'user', 'content': prompt},
          ],
        },
        timeout: const Duration(minutes: 3),
      );
      final body = await response.transform(utf8.decoder).join();
      if (response.statusCode != 200) {
        throw CloudUnavailable(CloudAnswerer._httpError(response.statusCode, body));
      }
      final message = _parseMessage(body);
      if (message.isEmpty) throw CloudUnavailable(_explainEmpty(message, 0));
      return message.content;
    } on SocketException catch (error) {
      throw CloudUnavailable('连不上云端服务：${error.message}');
    } finally {
      client.close(force: true);
    }
  }
}

/// 通用的云端文本补全（蒸馏 skill / 学习计划 / 分词导入用）：一次请求、返回纯文本。
class CloudCompleter {
  CloudCompleter(
    this.config, {
    this.temperature = 0.4,
    this.timeout = const Duration(minutes: 5),
  });

  /// 非流式补全的默认输出预算。1500 对「7 天学习计划 JSON」都不够，更别说思考型模型。
  static const int defaultMaxTokens = 4096;

  /// 预算溢出的自动重发上限（预算 ×3 递增到这里）。
  static const int maxBudget = 12288;

  final CloudConfig config;
  final double temperature;
  final Duration timeout;

  String get modelId => 'cloud:${config.model}';

  Future<bool> isAvailable() async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    try {
      final request = await client.getUrl(config.modelsUri);
      config.headers.forEach(request.headers.set);
      final response = await request.close();
      await response.drain<void>();
      return response.statusCode == 200;
    } on Object {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  Future<String> complete(
    String prompt, {
    int maxTokens = defaultMaxTokens,
    bool jsonMode = false,
  }) => withAiRetry(() => _completeWithBudget(prompt, maxTokens, jsonMode));

  /// 正文为空且 `finish_reason=length`（思考把预算吃光）时，加大预算重发；
  /// 三次仍空就抛一个说清原因的错误，而不是笼统的「云端返回了空内容」。
  Future<String> _completeWithBudget(
    String prompt,
    int maxTokens,
    bool jsonMode,
  ) async {
    var budget = maxTokens;
    var message = const CloudMessage(content: '');
    for (var attempt = 0; attempt < 3; attempt++) {
      message = await _completeOnce(prompt, budget, jsonMode);
      if (!message.isEmpty) return message.content;
      if (!message.truncated) break;
      final next = budget * 3 > maxBudget ? maxBudget : budget * 3;
      if (next <= budget) break;
      budget = next;
    }
    throw CloudUnavailable(_explainEmpty(message, budget));
  }

  Future<CloudMessage> _completeOnce(
    String prompt,
    int maxTokens,
    bool jsonMode,
  ) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final response = await _postChat(
        client,
        config,
        <String, Object?>{
          'model': config.model,
          'stream': false,
          'temperature': temperature,
          'max_tokens': maxTokens,
          if (jsonMode) 'response_format': <String, String>{'type': 'json_object'},
          'messages': <Map<String, String>>[
            <String, String>{'role': 'user', 'content': prompt},
          ],
        },
        timeout: timeout,
      );
      final body = await response.transform(utf8.decoder).join();
      if (response.statusCode != 200) {
        throw CloudUnavailable(CloudAnswerer._httpError(response.statusCode, body));
      }
      return _parseMessage(body);
    } on SocketException catch (error) {
      throw CloudUnavailable('连不上云端服务：${error.message}');
    } finally {
      client.close(force: true);
    }
  }
}
