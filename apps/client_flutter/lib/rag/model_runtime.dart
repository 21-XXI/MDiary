import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/app_paths.dart';
import 'answer.dart';
import 'cloud_client.dart';
import 'model_registry.dart';
import 'rag_settings.dart';
import 'resilience.dart';

/// 一次模型调用的统计（写 `model_stats.jsonl`）。
class ModelCallStat {
  const ModelCallStat({
    required this.at,
    required this.role,
    required this.profile,
    required this.model,
    required this.ms,
    required this.ok,
    this.charsIn = 0,
    this.charsOut = 0,
    this.errorCode = '',
    this.tag = '',
  });

  final DateTime at;
  final String role;
  final String profile;
  final String model;
  final int ms;
  final bool ok;
  final int charsIn;
  final int charsOut;
  final String errorCode;
  final String tag;

  Map<String, Object?> toJson() => <String, Object?>{
    'at': at.toIso8601String(),
    'role': role,
    'profile': profile,
    'model': model,
    'ms': ms,
    'ok': ok,
    'chars_in': charsIn,
    'chars_out': charsOut,
    if (errorCode.isNotEmpty) 'error_code': errorCode,
    if (tag.isNotEmpty) 'tag': tag,
  };
}

/// 角色健康度（近 N 天聚合）。
class ModelHealth {
  const ModelHealth({
    required this.role,
    required this.profile,
    required this.calls,
    required this.failures,
    required this.avgMs,
  });

  final String role;
  final String profile;
  final int calls;
  final int failures;
  final int avgMs;

  bool get healthy => calls > 0 && failures * 5 <= calls;

  String get label =>
      '${(100 - failures * 100 / (calls == 0 ? 1 : calls)).round()}% · '
      '${avgMs}ms · $calls 次';
}

/// 模型探测结论。
class ModelProbe {
  const ModelProbe(this.code, this.message);

  /// ok / auth_failed / model_missing / unreachable / empty_content / json_unsupported
  final String code;
  final String message;

  bool get ok => code == 'ok';
}

/// 角色 → 模型运行时：参数、降级、统计、探测都收在这里。
///
/// 之前 `completeForRole` / `streamForRole` / `ragAnswerer` / `ragSummarizer`
/// 各写一遍，profile 的 temperature/max_tokens/超时在非流式路径上会被丢掉。
class ModelRuntime {
  ModelRuntime({
    required this.registry,
    required this.settings,
    String? Function(String cipher)? decrypt,
    String? statsPath,
    DateTime Function()? clock,
  }) : _decrypt = decrypt ?? _noDecrypt,
       _statsOverride = statsPath,
       _clock = clock ?? DateTime.now;

  final ModelRegistry registry;
  final RagSettings settings;
  final String? Function(String cipher) _decrypt;
  final String? _statsOverride;
  final DateTime Function() _clock;

  static const int defaultMaxTokens = 4096;
  static const int defaultTimeoutMs = 180000;

  ModelProfile? profileFor(ModelRole role) => registry.profileFor(role);

  String? _keyOf(ModelProfile profile) {
    if (!profile.isCloud) return null;
    final key = _decrypt(profile.apiKeyCipher);
    if (key == null || key.trim().isEmpty) return null;
    return key.trim();
  }

  /// 非流式补全：所有角色共用。主模型失败时按 `roles_fallback` 降级
  /// （401/403 不降，避免拿错 Key 反复打备用模型）。
  Future<String> complete(
    ModelRole role,
    String prompt, {
    int? maxTokens,
    bool json = false,
    String tag = '',
  }) async {
    final profile = profileFor(role);
    if (profile == null) {
      final watch = Stopwatch()..start();
      try {
        final text = await _localComplete(
          settings.generateModel,
          settings.baseUrl,
          prompt,
          json: json,
          maxTokens: maxTokens,
          temperature: 0.3,
          numCtx: 0,
        );
        watch.stop();
        _record(
          role,
          null,
          watch.elapsedMilliseconds,
          true,
          prompt,
          text,
          tag,
        );
        return text;
      } on Object catch (error) {
        watch.stop();
        _record(
          role,
          null,
          watch.elapsedMilliseconds,
          false,
          prompt,
          '',
          tag,
          errorCode: _codeOf(error),
        );
        rethrow;
      }
    }

    final chain = _chainFor(role, profile);
    Object? lastError;
    for (var index = 0; index < chain.length; index++) {
      final current = chain[index];
      final watch = Stopwatch()..start();
      try {
        final text = await _completeWith(current, prompt, maxTokens, json);
        watch.stop();
        _record(
          role,
          current,
          watch.elapsedMilliseconds,
          true,
          prompt,
          text,
          index == 0 ? tag : '$tag(fallback:${current.id})',
        );
        return text;
      } on Object catch (error) {
        watch.stop();
        _record(
          role,
          current,
          watch.elapsedMilliseconds,
          false,
          prompt,
          '',
          index == 0 ? tag : '$tag(fallback:${current.id})',
          errorCode: _codeOf(error),
        );
        lastError = error;
        if (!_canFallback(error)) rethrow;
      }
    }
    throw lastError!;
  }

  /// 主模型 + `roles_fallback`（最多两个），云端备用必须有可用 Key。
  List<ModelProfile> _chainFor(ModelRole role, ModelProfile primary) {
    final chain = <ModelProfile>[primary];
    final fallback = registry.fallbackFor(role);
    if (fallback == null || fallback.id == primary.id) return chain;
    if (fallback.isCloud && _keyOf(fallback) == null) return chain;
    // 同一地址的本地备用已由 _completeWith 内部处理，这里不重复。
    if (!fallback.isCloud &&
        !primary.isCloud &&
        fallback.baseUrl == primary.baseUrl) {
      return chain;
    }
    chain.add(fallback);
    return chain;
  }

  bool _canFallback(Object error) => _codeOf(error) != 'E_AUTH';

  Future<String> _completeWith(
    ModelProfile profile,
    String prompt,
    int? maxTokens,
    bool json,
  ) async {
    final budget = maxTokens ??
        (profile.maxTokens > 0 ? profile.maxTokens : defaultMaxTokens);
    final timeout = Duration(
      milliseconds: profile.timeoutMs > 0 ? profile.timeoutMs : defaultTimeoutMs,
    );
    if (profile.isCloud) {
      final key = _keyOf(profile);
      if (key == null) {
        throw CloudUnavailable('云端模型没有可用的 API Key');
      }
      return CloudCompleter(
        CloudConfig(
          baseUrl: profile.baseUrl,
          model: profile.model,
          apiKey: key,
          temperature: profile.temperature,
        ),
        temperature: profile.temperature,
        timeout: timeout,
      ).complete(prompt, maxTokens: budget, jsonMode: json);
    }
    final fallback = _localFallback(profile);
    try {
      return await _localComplete(
        profile.model,
        profile.baseUrl,
        prompt,
        json: json,
        maxTokens: budget,
        temperature: profile.temperature,
        numCtx: profile.numCtx,
      );
    } on ModelTransportError {
      if (fallback == null) rethrow;
      return _localComplete(
        fallback,
        profile.baseUrl,
        prompt,
        json: json,
        maxTokens: budget,
        temperature: profile.temperature,
        numCtx: profile.numCtx,
      );
    }
  }

  /// 仅同地址、非云端的备用模型（沿用旧降级规则）。
  String? _localFallback(ModelProfile primary) {
    ModelRole? role;
    for (final entry in registry.roleProfiles.entries) {
      if (entry.value == primary.id) {
        role = entry.key;
        break;
      }
    }
    if (role == null) return null;
    final fallback = registry.fallbackFor(role);
    if (fallback == null ||
        fallback.isCloud ||
        fallback.id == primary.id ||
        fallback.baseUrl != primary.baseUrl) {
      return null;
    }
    return fallback.model;
  }

  /// 流式补全：聊天/记忆用；同样吃 profile 的温度与上下文设置。
  Stream<String> stream(ModelRole role, String prompt, {String tag = ''}) {
    final profile = profileFor(role);
    final watch = Stopwatch()..start();
    Stream<String> source;
    if (profile == null) {
      source = OllamaAnswerer(
        model: settings.generateModel,
        baseUrl: settings.baseUrl,
      ).streamPrompt(prompt);
    } else if (profile.isCloud) {
      final key = _keyOf(profile);
      if (key == null) {
        return Stream<String>.error(
          CloudUnavailable('云端模型没有可用的 API Key'),
        );
      }
      source = CloudAnswerer(
        CloudConfig(
          baseUrl: profile.baseUrl,
          model: profile.model,
          apiKey: key,
          temperature: profile.temperature,
        ),
      ).streamPrompt(prompt);
    } else {
      source = OllamaAnswerer(
        model: profile.model,
        baseUrl: profile.baseUrl,
        temperature: profile.temperature,
        numCtx: profile.numCtx,
        fallbackModel: _localFallback(profile),
      ).streamPrompt(prompt);
    }
    final buffer = StringBuffer();
    Stream<String> relay() async* {
      try {
        await for (final chunk in source) {
          buffer.write(chunk);
          yield chunk;
        }
        watch.stop();
        _record(
          role,
          profile,
          watch.elapsedMilliseconds,
          true,
          prompt,
          buffer.toString(),
          tag,
        );
      } on Object catch (error) {
        watch.stop();
        _record(
          role,
          profile,
          watch.elapsedMilliseconds,
          false,
          prompt,
          buffer.toString(),
          tag,
          errorCode: _codeOf(error),
        );
        rethrow;
      }
    }

    return relay();
  }

  // ───────────────────────────── 统计 ─────────────────────────────

  String? get statsPath {
    if (_statsOverride != null) return _statsOverride;
    if (!AppPaths.isInitialized) return null;
    return p.join(AppPaths.root.path, 'model_stats.jsonl');
  }

  void _record(
    ModelRole role,
    ModelProfile? profile,
    int ms,
    bool ok,
    String prompt,
    String output,
    String tag, {
    String errorCode = '',
  }) {
    final path = statsPath;
    if (path == null) return;
    final stat = ModelCallStat(
      at: _clock(),
      role: role.name,
      profile: profile?.id ?? 'settings',
      model: profile?.model ?? settings.generateModel,
      ms: ms,
      ok: ok,
      charsIn: prompt.length,
      charsOut: output.length,
      errorCode: errorCode,
      tag: tag,
    );
    try {
      final file = File(path);
      file.parent.createSync(recursive: true);
      rotateStatsIfHuge(path);
      file.writeAsStringSync(
        '${jsonEncode(stat.toJson())}\n',
        mode: FileMode.append,
        flush: true,
      );
    } on Object {
      // 统计写失败不影响主流程
    }
  }

  /// 统计只追加，超过 [statsRotateBytes] 就滚一份 `.1`（只留一代，够排查用）。
  static void rotateStatsIfHuge(String path, {int limitBytes = statsRotateBytes}) {
    final file = File(path);
    if (!file.existsSync()) return;
    if (file.lengthSync() < limitBytes) return;
    final archive = File('$path.1');
    if (archive.existsSync()) archive.deleteSync();
    file.renameSync(archive.path);
  }

  /// 单份统计文件的上限：约 2 MB（几万次调用），超了就滚一份。
  static const int statsRotateBytes = 2 * 1024 * 1024;

  /// 近 [days] 天按角色聚合（只读最后 3000 行）。
  List<ModelHealth> health({int days = 7}) {
    final path = statsPath;
    if (path == null) return const <ModelHealth>[];
    final file = File(path);
    if (!file.existsSync()) return const <ModelHealth>[];
    final since = _clock().subtract(Duration(days: days));
    final buckets = <String, List<ModelCallStat>>{};
    final lines = file.readAsLinesSync();
    for (final line in lines.length > 3000
        ? lines.sublist(lines.length - 3000)
        : lines) {
      if (line.trim().isEmpty) continue;
      try {
        final raw = jsonDecode(line);
        if (raw is! Map<String, dynamic>) continue;
        final at = DateTime.tryParse('${raw['at'] ?? ''}');
        if (at == null || at.isBefore(since)) continue;
        final stat = ModelCallStat(
          at: at,
          role: '${raw['role'] ?? ''}',
          profile: '${raw['profile'] ?? ''}',
          model: '${raw['model'] ?? ''}',
          ms: raw['ms'] is num ? (raw['ms']! as num).toInt() : 0,
          ok: raw['ok'] == true,
          errorCode: '${raw['error_code'] ?? ''}',
        );
        buckets.putIfAbsent('${stat.role}/${stat.profile}', () => <ModelCallStat>[]).add(stat);
      } on FormatException {
        continue;
      }
    }
    final out = <ModelHealth>[];
    for (final entry in buckets.entries) {
      final list = entry.value;
      final failures = list.where((item) => !item.ok).length;
      final avg = list.isEmpty
          ? 0
          : (list.fold<int>(0, (sum, item) => sum + item.ms) / list.length).round();
      final parts = entry.key.split('/');
      out.add(
        ModelHealth(
          role: parts.first,
          profile: parts.length > 1 ? parts[1] : '',
          calls: list.length,
          failures: failures,
          avgMs: avg,
        ),
      );
    }
    out.sort((a, b) => b.calls.compareTo(a.calls));
    return out;
  }

  // ───────────────────────────── 探测 ─────────────────────────────

  /// 真探测：拉一次模型列表 + 发一条 1 token 的补全，能区分 Key/模型/空正文/JSON。
  Future<ModelProbe> probe(ModelProfile profile) async {
    if (!profile.isCloud) return _probeOllama(profile);
    final key = _keyOf(profile);
    if (key == null) return const ModelProbe('auth_failed', '还没有配置 API Key');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final listUri = Uri.parse(
        '${profile.baseUrl.replaceAll(RegExp(r'/$'), '')}/models',
      );
      final list = await client.getUrl(listUri);
      list.headers.set('Authorization', 'Bearer $key');
      final listResponse = await list.close().timeout(const Duration(seconds: 20));
      await listResponse.transform(utf8.decoder).join();
      if (listResponse.statusCode == 401 || listResponse.statusCode == 403) {
        return const ModelProbe('auth_failed', 'API Key 无效或没有权限');
      }
      if (listResponse.statusCode == 404) {
        return const ModelProbe('model_missing', '地址或模型不存在（404）');
      }
      if (listResponse.statusCode != 200) {
        return ModelProbe('unreachable', '连不上：HTTP ${listResponse.statusCode}');
      }

      try {
        final text = await CloudCompleter(
          CloudConfig(
            baseUrl: profile.baseUrl,
            model: profile.model,
            apiKey: key,
            temperature: 0,
          ),
          timeout: const Duration(seconds: 30),
        ).complete('只回复 JSON：{"ok":true}', maxTokens: 64, jsonMode: true);
        if (text.trim().isEmpty) {
          return const ModelProbe('empty_content', '模型返回空正文（思考型模型把预算吃光了）');
        }
        try {
          jsonDecode(text.substring(text.indexOf('{'), text.lastIndexOf('}') + 1));
        } on Object {
          return const ModelProbe('json_unsupported', '模型可用，但不保证 JSON 输出');
        }
        return const ModelProbe('ok', '可用');
      } on CloudUnavailable catch (error) {
        return ModelProbe('unreachable', error.message);
      }
    } on Object catch (error) {
      return ModelProbe('unreachable', '连不上：$error');
    } finally {
      client.close(force: true);
    }
  }

  Future<ModelProbe> _probeOllama(ModelProfile profile) async {
    try {
      final models = await listOllamaModels(baseUrl: profile.baseUrl);
      final found = models.any(
        (name) => name == profile.model || name.startsWith('${profile.model}:'),
      );
      if (!found) {
        return ModelProbe('model_missing', '本机没有模型 ${profile.model}');
      }
      final text = await withAiRetry(
        () => _localComplete(
          profile.model,
          profile.baseUrl,
          '只回复：OK',
          json: false,
          maxTokens: 8,
          temperature: 0,
          numCtx: 0,
          timeoutMs: 30000,
        ),
      );
      if (text.trim().isEmpty) {
        return const ModelProbe('empty_content', '模型返回空正文');
      }
      return const ModelProbe('ok', '可用');
    } on Object catch (error) {
      return ModelProbe('unreachable', '连不上：$error');
    }
  }

  /// 本地 Ollama 非流式补全（带 num_ctx / num_predict / format=json）。
  Future<String> _localComplete(
    String model,
    String baseUrl,
    String prompt, {
    required bool json,
    required int? maxTokens,
    required double temperature,
    required int numCtx,
    int timeoutMs = 0,
  }) async {
    final base = baseUrl.endsWith('/')
        ? baseUrl.substring(0, baseUrl.length - 1)
        : baseUrl;
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 8);
    try {
      final request = await client.postUrl(Uri.parse('$base/api/chat'));
      request.headers.contentType = ContentType('application', 'json', charset: 'utf-8');
      final options = <String, Object?>{
        'temperature': temperature,
        if (numCtx > 0) 'num_ctx': numCtx,
        if (maxTokens != null && maxTokens > 0) 'num_predict': maxTokens,
      };
      request.write(
        jsonEncode(<String, Object?>{
          'model': model,
          'stream': false,
          if (json) 'format': 'json',
          'options': options,
          'messages': <Map<String, String>>[
            <String, String>{'role': 'user', 'content': prompt},
          ],
        }),
      );
      final response = await request.close().timeout(
        Duration(
          milliseconds: timeoutMs > 0 ? timeoutMs : defaultTimeoutMs,
        ),
      );
      final body = await response.transform(utf8.decoder).join();
      if (response.statusCode != 200) {
        throw ModelTransportError('本地模型返回 ${response.statusCode}：$body');
      }
      final decoded = jsonDecode(body);
      if (decoded is! Map) throw ModelTransportError('本地模型响应格式不对');
      final message = decoded['message'];
      final content = message is Map ? '${message['content'] ?? ''}' : '';
      if (content.trim().isEmpty) {
        throw const ModelTransportError('本地模型返回空正文');
      }
      return content;
    } on SocketException catch (error) {
      throw ModelTransportError('连不上本地模型：${error.message}');
    } on FormatException {
      throw const ModelTransportError('本地模型返回的不是 JSON');
    } finally {
      client.close(force: true);
    }
  }

  static String _codeOf(Object error) {
    if (error is CloudUnavailable) {
      final text = error.message;
      if (text.contains('401') || text.contains('403')) return 'E_AUTH';
      if (text.contains('429')) return 'E_RATE';
      if (text.contains('空内容')) return 'E_MODEL_EMPTY';
      if (text.contains('连不上')) return 'E_UNREACHABLE';
      return 'E_CLOUD';
    }
    if (error is ModelTransportError) return 'E_LOCAL';
    return 'E_MODEL';
  }

  static String? _noDecrypt(String cipher) => null;
}

/// 本地模型传输层错误（可降级）。
class ModelTransportError implements Exception {
  const ModelTransportError(this.message);

  final String message;

  @override
  String toString() => message;
}
