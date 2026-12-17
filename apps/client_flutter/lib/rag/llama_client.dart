import 'dart:async';

import 'answer.dart';
import 'cloud_client.dart';
import 'llama_engine.dart';
import 'resilience.dart';
import 'summarizer.dart';

/// 内置引擎统一关思考：qwen3 等思考型模型默认先写一大段思考，
/// 会把输出预算吃光（排期/切分/探测这类结构化任务尤其致命）。
/// llama-server 把该字段透传给 chat 模板；不支持的模板会忽略，安全。
const Map<String, Object?> llamaDisableThinking = <String, Object?>{
  'chat_template_kwargs': <String, Object?>{'enable_thinking': false},
};

/// 内置引擎的流式问答：懒启动 llama-server，再走 OpenAI 兼容客户端。
///
/// 提示词与云端共用 [buildAnswerPrompt]，RAG 上层完全无感。
/// 后端降级（CUDA→Vulkan→CPU）由 [LlamaEngine] 负责。
class LlamaAnswerer implements Answerer {
  LlamaAnswerer({
    required this.model,
    LlamaEngine? engine,
    this.temperature = 0.3,
    this.numCtx = 0,
  }) : _engine = engine ?? LlamaEngine.shared;

  final String model;
  final double temperature;
  final int numCtx;
  final LlamaEngine _engine;

  @override
  String get modelId => 'llama:$model';

  @override
  Future<bool> isAvailable() async => _engine.preflight(model) == null;

  Future<CloudConfig> _config() async {
    final handle = await _engine.ensure(model, ctxSize: numCtx);
    return CloudConfig(
      baseUrl: handle.baseUrl,
      model: model,
      // llama-server 默认不校验 Key；给个占位值满足 Authorization 头。
      apiKey: 'local',
      temperature: temperature,
      extraBody: llamaDisableThinking,
    );
  }

  @override
  Future<String> complete(String prompt) async =>
      CloudCompleter(await _config()).complete(prompt);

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
    yield* streamPrompt(prompt);
  }

  @override
  Stream<String> streamPrompt(String prompt) =>
      retryStreamBeforeFirstChunk(() async* {
        final config = await _config();
        yield* CloudAnswerer(config).streamPrompt(prompt);
      });
}

/// 内置引擎的摘要 / 日报 / soul：提示词与解析全部复用云端实现，
/// 只是地址换成随程序启动的 llama-server。
class LlamaSummarizer implements Summarizer {
  LlamaSummarizer({
    required this.model,
    LlamaEngine? engine,
    this.temperature = 0.3,
    this.numCtx = 0,
    this.maxTokens = 0,
  }) : _engine = engine ?? LlamaEngine.shared;

  final String model;
  final double temperature;
  final int numCtx;
  final int maxTokens;
  final LlamaEngine _engine;

  @override
  String get modelId => 'llama:$model';

  @override
  Future<bool> isAvailable() async => _engine.preflight(model) == null;

  Future<CloudSummarizer> _delegate() async {
    final handle = await _engine.ensure(model, ctxSize: numCtx);
    return CloudSummarizer(
      CloudConfig(
        baseUrl: handle.baseUrl,
        model: model,
        apiKey: 'local',
        temperature: temperature,
        extraBody: llamaDisableThinking,
      ),
    );
  }

  @override
  Future<EntrySummary> summarize({
    required String title,
    required DateTime date,
    required String body,
    required List<String> tags,
  }) async => (await _delegate()).summarize(
    title: title,
    date: date,
    body: body,
    tags: tags,
  );

  @override
  Future<String> generateReport({
    required DateTime date,
    required List<ReportInput> items,
    required List<String> attachments,
  }) async => (await _delegate()).generateReport(
    date: date,
    items: items,
    attachments: attachments,
  );

  @override
  Future<SoulSections> generateSoul({required String digest}) async =>
      (await _delegate()).generateSoul(digest: digest);
}