// 真机验证模型按需下载：从 HF/镜像拉 bge-m3 到临时目录，校验大小与哈希。
// 用法：dart run tool/verify_model_download.dart [目标目录]
import 'dart:io';

import 'package:mdiary/rag/llama_models.dart';

Future<void> main(List<String> args) async {
  final dir = args.isNotEmpty
      ? args.first
      : '${Directory.systemTemp.path}\\mdiary_dl_verify';
  final spec = llamaModelSpecFor('bge-m3')!;
  stdout.writeln('下载 ${spec.label}（${spec.sizeLabel}）→ $dir');
  final sw = Stopwatch()..start();
  final path = await LlamaModelDownloader(log: stdout.writeln).download(
    spec,
    dir,
  );
  sw.stop();
  final size = File(path).lengthSync();
  stdout.writeln(
    '完成：$size 字节 / ${sw.elapsed.inSeconds} 秒 '
    '（${(size / (1 << 20) / sw.elapsed.inSeconds).toStringAsFixed(1)} MB/s）',
  );
}