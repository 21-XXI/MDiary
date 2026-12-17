import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'llama_engine.dart';
import 'resilience.dart';

/// 文本向量化。
///
/// 默认走内置 llama.cpp 引擎（`/v1/embeddings`）；[HashingEmbedder] 只用于离线自检与单元测试。
abstract class Embedder {
  /// 写进索引元数据的模型标识；变了就整库重建。
  String get modelId;

  /// 向量维度；第一次调用 [embed] 之前可能未知（由响应决定）。
  int? get dimension;

  Future<List<List<double>>> embed(List<String> texts);
}

/// 本地模型不可用（缺二进制、缺模型、连接失败）。
class EmbedderUnavailable implements Exception {
  EmbedderUnavailable(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 内置 llama.cpp 引擎的 embedding（OpenAI `/v1/embeddings`）。
///
/// 实例由 [LlamaEngine] 懒启动（`--embeddings`），向量不出本机；
/// 模型换实现后 `modelId` 变化，索引按既有规则提示整库重建。
class LlamaEmbedder implements Embedder {
  LlamaEmbedder({
    this.model = 'bge-m3',
    LlamaEngine? engine,
    this.timeout = const Duration(minutes: 2),
  }) : _engine = engine ?? LlamaEngine.shared;

  final String model;
  final Duration timeout;
  final LlamaEngine _engine;

  int? _dimension;

  @override
  String get modelId => 'llama:$model';

  @override
  int? get dimension => _dimension;

  /// 二进制与模型文件是否就位（不真启动）。
  Future<bool> isAvailable() async => _engine.preflight(model) == null;

  @override
  Future<List<List<double>>> embed(List<String> texts) async {
    if (texts.isEmpty) return const <List<double>>[];
    return withAiRetry(() => _embedOnce(texts));
  }

  Future<List<List<double>>> _embedOnce(List<String> texts) async {
    final handle = await _engine.ensure(model, embeddings: true);
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 5);
    try {
      final request = await client.postUrl(
        Uri.parse('${handle.baseUrl}/embeddings'),
      );
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(<String, Object>{'model': model, 'input': texts}));
      final response = await request.close().timeout(timeout);
      final body = await response.transform(utf8.decoder).join();
      if (response.statusCode != 200) {
        throw EmbedderUnavailable(
          '内置引擎返回 ${response.statusCode}：${_short(body)}',
        );
      }
      final decoded = jsonDecode(body);
      final raw = decoded is Map ? decoded['data'] : null;
      if (raw is! List || raw.length != texts.length) {
        throw EmbedderUnavailable('内置引擎响应异常：embedding 数量不匹配');
      }
      final result = <List<double>>[];
      for (final item in raw) {
        final vector = item is Map ? item['embedding'] : null;
        if (vector is! List || vector.isEmpty) {
          throw EmbedderUnavailable('内置引擎返回了空向量');
        }
        result.add(normalize(vector.map((v) => (v as num).toDouble()).toList()));
      }
      _dimension = result.first.length;
      return result;
    } on SocketException catch (error) {
      throw EmbedderUnavailable('连不上内置引擎（${handle.baseUrl}）：${error.message}');
    } on HttpException catch (error) {
      throw EmbedderUnavailable('内置引擎请求失败：${error.message}');
    } on FormatException {
      throw EmbedderUnavailable('内置引擎响应不是合法 JSON');
    } finally {
      client.close(force: true);
    }
  }

  static String _short(String text) =>
      text.length <= 160 ? text : '${text.substring(0, 160)}…';
}

/// 确定性哈希向量：离线自检/测试用，不联网、不需要模型。
///
/// 语义质量远不如真模型，只保证「同样文本 → 同样向量」。
class HashingEmbedder implements Embedder {
  HashingEmbedder({this.dimension = 256, this.model = 'hash'});

  @override
  final int dimension;
  final String model;

  @override
  String get modelId => '$model:$dimension';

  @override
  Future<List<List<double>>> embed(List<String> texts) async =>
      texts.map(_embedOne).toList(growable: false);

  List<double> _embedOne(String text) {
    final vector = List<double>.filled(dimension, 0);
    final lower = text.toLowerCase();
    for (var i = 0; i + 1 < lower.length; i++) {
      final bigram = lower.substring(i, i + 2);
      final bucket = _fnv1a(bigram) % dimension;
      vector[bucket] += 1;
    }
    for (final word in lower.split(RegExp(r'\s+'))) {
      if (word.length < 2) continue;
      vector[_fnv1a(word) % dimension] += 0.5;
    }
    return normalize(vector);
  }

  static int _fnv1a(String text) {
    var hash = 0x811c9dc5;
    for (final unit in text.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return hash;
  }
}

/// L2 归一化：检索用余弦相似度，归一化后点积就是余弦。
List<double> normalize(List<double> vector) {
  var sum = 0.0;
  for (final value in vector) {
    sum += value * value;
  }
  if (sum == 0) return vector;
  final norm = math.sqrt(sum);
  return <double>[for (final value in vector) value / norm];
}