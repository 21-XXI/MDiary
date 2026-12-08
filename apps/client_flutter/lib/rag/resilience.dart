import 'dart:async';
import 'dart:io';

/// AI 请求的瞬时失败判定：Ollama llama-server 间歇崩溃（500 / 0xc0000409）、
/// 连接抖动、超时、云端 429/5xx。模型未拉取（404）等持久错误不重试。
bool isTransientAiError(Object error) {
  if (error is SocketException || error is HttpException || error is TimeoutException) {
    return true;
  }
  final text = error.toString();
  for (final marker in <String>[
    '返回 500',
    '返回 502',
    '返回 503',
    '返回 504',
    '返回 429',
    'terminated',
    '连不上',
    '请求失败',
    'Connection',
    'timed out',
  ]) {
    if (text.contains(marker)) return true;
  }
  return false;
}

/// 请求级重试：指数退避（0.5s / 1s / 2s）。非瞬时错误立即抛。
Future<T> withAiRetry<T>(
  Future<T> Function() op, {
  int attempts = 3,
  void Function(int attempt, Object error)? onRetry,
}) async {
  Object? last;
  for (var attempt = 0; attempt < attempts; attempt++) {
    try {
      return await op();
    } on Object catch (error) {
      last = error;
      if (!isTransientAiError(error) || attempt == attempts - 1) rethrow;
      onRetry?.call(attempt, error);
      await Future<void>.delayed(
        Duration(milliseconds: 500 * (1 << attempt)),
      );
    }
  }
  throw last!;
}

/// 流式重试：**只在还没吐出任何 chunk 前**允许重开（崩溃/连接失败常发生在首 chunk 前）；
/// 已经吐字后失败则抛错，避免回答重复拼接。
Stream<String> retryStreamBeforeFirstChunk(
  Stream<String> Function() open, {
  int attempts = 3,
}) async* {
  var yielded = false;
  for (var attempt = 0; attempt < attempts; attempt++) {
    try {
      await for (final chunk in open()) {
        yielded = true;
        yield chunk;
      }
      return;
    } on Object catch (error) {
      if (yielded || !isTransientAiError(error) || attempt == attempts - 1) {
        rethrow;
      }
      await Future<void>.delayed(
        Duration(milliseconds: 500 * (1 << attempt)),
      );
    }
  }
}
