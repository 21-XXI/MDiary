import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

/// 内置引擎的官方模型目录：首次使用时按需下载（断点续传 + 镜像回退）。
class LlamaModelSpec {
  const LlamaModelSpec({
    required this.key,
    required this.fileName,
    required this.urls,
    required this.sizeBytes,
    required this.label,
  });

  /// 配置里填的模型名（也是 llama/models 下的落盘名，去掉 .gguf）。
  final String key;
  final String fileName;

  /// 下载源，按顺序尝试；国内 hf-mirror 兜底。
  final List<String> urls;

  /// 精确字节数（HEAD 实测）：进度显示 + 完整性校验。
  final int sizeBytes;
  final String label;

  String get sizeLabel => '${(sizeBytes / (1 << 30)).toStringAsFixed(1)} GB';
}

/// 与 README/docs 一致的默认模型：对话/生成 qwen3-8b，向量 bge-m3。
const Map<String, LlamaModelSpec> llamaModelCatalog = <String, LlamaModelSpec>{
  'qwen3-8b': LlamaModelSpec(
    key: 'qwen3-8b',
    fileName: 'qwen3-8b.gguf',
    urls: <String>[
      'https://huggingface.co/Qwen/Qwen3-8B-GGUF/resolve/main/Qwen3-8B-Q4_K_M.gguf',
      'https://hf-mirror.com/Qwen/Qwen3-8B-GGUF/resolve/main/Qwen3-8B-Q4_K_M.gguf',
    ],
    sizeBytes: 5027783488,
    label: 'Qwen3-8B Q4_K_M（对话/生成）',
  ),
  'bge-m3': LlamaModelSpec(
    key: 'bge-m3',
    fileName: 'bge-m3.gguf',
    urls: <String>[
      'https://huggingface.co/gpustack/bge-m3-GGUF/resolve/main/bge-m3-FP16.gguf',
      'https://hf-mirror.com/gpustack/bge-m3-GGUF/resolve/main/bge-m3-FP16.gguf',
    ],
    sizeBytes: 1157671200,
    label: 'BGE-M3 FP16（向量索引）',
  ),
};

/// 模型名 → 目录条目。容忍 `.gguf` 后缀与 `-latest` 尾巴（兼容旧导入文件命名）。
LlamaModelSpec? llamaModelSpecFor(String name) {
  var key = name.trim().toLowerCase();
  if (key.endsWith('.gguf')) key = key.substring(0, key.length - 5);
  if (key.endsWith('-latest')) key = key.substring(0, key.length - 7);
  return llamaModelCatalog[key];
}

/// 模型下载失败（全部源都不通 / 大小不符）。
class LlamaModelUnavailable implements Exception {
  const LlamaModelUnavailable(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 通用可续传单源下载：`Range` 续接（206 追加 / 200 重写）、停滞看门狗、进度日志。
/// 返回最终落盘字节数；源不支持续传时从头写。模型与 CUDA 增强包共用。
Future<int> downloadResumableFrom({
  required String url,
  required File part,
  required int expectedBytes,
  required Duration stallTimeout,
  required String logScope,
  required String label,
  required void Function(String line) log,
}) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
  IOSink? sink;
  Timer? watchdog;
  var received = part.existsSync() ? part.lengthSync() : 0;
  var lastReport = received;
  try {
    final request = await client.getUrl(Uri.parse(url));
    request.followRedirects = true;
    if (received > 0) {
      request.headers.set('Range', 'bytes=$received-');
    }
    final response = await request.close().timeout(const Duration(seconds: 60));
    if (response.statusCode == 200) {
      // 源不支持续传：从头来
      received = 0;
      sink = part.openWrite();
    } else if (response.statusCode == 206) {
      sink = part.openWrite(mode: FileMode.append);
    } else {
      await response.drain<void>();
      throw LlamaModelUnavailable('HTTP ${response.statusCode}');
    }
    final done = Completer<void>();
    void resetWatchdog() {
      watchdog?.cancel();
      watchdog = Timer(stallTimeout, () {
        if (!done.isCompleted) {
          done.completeError(
            LlamaModelUnavailable('下载停滞（${stallTimeout.inSeconds} 秒无数据）'),
          );
        }
      });
    }

    resetWatchdog();
    late StreamSubscription<List<int>> subscription;
    subscription = response.listen(
      (bytes) {
        sink!.add(bytes);
        received += bytes.length;
        resetWatchdog();
        if (received - lastReport >= 256 * 1024 * 1024) {
          lastReport = received;
          final total = expectedBytes > 0 ? expectedBytes : received;
          log(
            '$logScope: $label '
            '${(received * 100 / total).clamp(0, 100).toStringAsFixed(0)}% '
            '（${(received / (1 << 20)).toStringAsFixed(0)} MB）',
          );
        }
      },
      onDone: () {
        if (!done.isCompleted) done.complete();
      },
      onError: (Object error) {
        if (!done.isCompleted) done.completeError(error);
      },
      cancelOnError: true,
    );
    try {
      await done.future;
    } finally {
      watchdog?.cancel();
      await subscription.cancel();
    }
    await sink.flush();
    await sink.close();
    sink = null;
    return received;
  } finally {
    watchdog?.cancel();
    await sink?.close();
    client.close(force: true);
  }
}

/// GGUF 下载器：`.part` 断点续传，Range 续接，停滞看门狗，逐源回退。
class LlamaModelDownloader {
  LlamaModelDownloader({
    void Function(String line)? log,
    this.stallTimeout = const Duration(seconds: 90),
  }) : _log = log ?? _silent;

  /// 超过这么久没收到任何字节就判定停滞，换下一个源续传。
  final Duration stallTimeout;
  final void Function(String line) _log;

  Future<String> download(LlamaModelSpec spec, String modelsDir) async {
    final target = File(p.join(modelsDir, spec.fileName));
    if (target.existsSync()) return target.path;
    target.parent.createSync(recursive: true);
    final part = File('${target.path}.part');
    final failures = <String>[];
    for (final url in spec.urls) {
      try {
        await _downloadFrom(url, part, spec);
        final size = part.lengthSync();
        if (spec.sizeBytes > 0 && size != spec.sizeBytes) {
          throw LlamaModelUnavailable(
            '大小不符（$size ≠ ${spec.sizeBytes}），已保留 .part 可续传',
          );
        }
        part.renameSync(target.path);
        _log('llama-models: ${spec.fileName} 下载完成');
        return target.path;
      } on Object catch (error) {
        failures.add('${Uri.parse(url).host}：$error');
        _log(
          'llama-models: ${spec.fileName} 从 ${Uri.parse(url).host} 下载失败：$error',
        );
      }
    }
    throw LlamaModelUnavailable(
      '模型 ${spec.key}（${spec.sizeLabel}）下载失败：${failures.join('；')}。'
      '网络恢复后重试会自动续传；也可手动把 GGUF 放到 $modelsDir',
    );
  }

  Future<void> _downloadFrom(String url, File part, LlamaModelSpec spec) async {
    await downloadResumableFrom(
      url: url,
      part: part,
      expectedBytes: spec.sizeBytes,
      stallTimeout: stallTimeout,
      logScope: 'llama-models',
      label: spec.fileName,
      log: _log,
    );
  }

  static void _silent(String line) {}
}
