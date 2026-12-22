// 真机验证内置 llama.cpp 引擎：硬件探测 → 懒启动 → embedding → 补全 → 清理。
//
// 用法（client_flutter 目录下）：
//   dart run tool/verify_llama_engine.dart [llama根目录]
// 默认根目录：Windows 为 ..\..\dist\llama（fetch-llama-server.ps1 的默认输出），
// Linux/macOS 为 ../../dist/llama-linux（fetch-llama-server.sh 的默认输出）。
import 'dart:io';

import 'package:mdiary/rag/embedder.dart';
import 'package:mdiary/rag/llama_engine.dart';
import 'package:mdiary/rag/model_registry.dart';
import 'package:mdiary/rag/model_runtime.dart';
import 'package:path/path.dart' as p;

Future<void> main(List<String> args) async {
  final root = args.isNotEmpty
      ? args.first
      : p.canonicalize(
          p.join(
            p.current,
            '..',
            '..',
            'dist',
            Platform.isWindows ? 'llama' : 'llama-linux',
          ),
        );
  final engine = LlamaEngine(root: root, log: stdout.writeln);
  stdout.writeln('引擎根目录：$root');
  stdout.writeln(
    '硬件探测顺序：${detectLlamaBackends().map((b) => b.name).join(' → ')}',
  );
  stdout.writeln(
    '已就位后端：${engine.availableBackends().map((b) => b.name).join(', ')}',
  );
  stdout.writeln('模型：${engine.installedModels().join(', ')}');

  final sw = Stopwatch()..start();
  final embedder = LlamaEmbedder(model: 'bge-m3', engine: engine);
  final vectors = await embedder.embed(<String>[
    '今天调试了嵌入式板卡，联调很顺利',
    '周末打算去橘子洲骑车',
  ]);
  stdout.writeln(
    'embedding：${vectors.length} 条 / 维度 ${embedder.dimension} / '
    '含首次加载 ${sw.elapsedMilliseconds}ms',
  );
  sw.reset();
  await embedder.embed(<String>['第二次调用（热实例）']);
  stdout.writeln('embedding 热调用：${sw.elapsedMilliseconds}ms');

  final runtime = ModelRuntime(
    registry: const ModelRegistry(
      profiles: <ModelProfile>[
        ModelProfile(
          id: 'verify',
          name: '验证',
          provider: 'llama',
          baseUrl: '',
          model: 'qwen3-8b',
        ),
      ],
      roleProfiles: <ModelRole, String>{ModelRole.chat: 'verify'},
    ),
    engine: engine,
    statsPath: p.join(Directory.systemTemp.path, 'verify_llama_stats.jsonl'),
  );
  sw.reset();
  final text = await runtime.complete(
    ModelRole.chat,
    '用一句话介绍长沙。/no_think',
    maxTokens: 512,
  );
  stdout.writeln('补全（含首次加载 ${sw.elapsedMilliseconds}ms）：$text');

  final probe = await runtime.probe(runtime.registry.profiles.first);
  stdout.writeln('探测：${probe.code} · ${probe.message}');

  await engine.stopAll();
  stdout.writeln('已清理全部子进程');
}