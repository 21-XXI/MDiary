@TestOn('windows')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/rag/embedder.dart';
import 'package:mdiary/rag/llama_cuda.dart';
import 'package:mdiary/rag/llama_engine.dart';
import 'package:mdiary/rag/model_registry.dart';
import 'package:mdiary/rag/model_runtime.dart';
import 'package:path/path.dart' as p;

/// 内置 llama.cpp 引擎：参数组装、模型解析、启动降级、OpenAI 兼容调用。
void main() {
  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('mdiary_llama_test');
  });

  tearDown(() {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  test('启动参数：GPU 后端全量 offload，CPU 归零，向量加 --embeddings', () {
    final cuda = buildLlamaServerArgs(
      modelPath: r'C:\m\a.gguf',
      alias: 'a',
      port: 1234,
      backend: LlamaBackend.cuda,
      ctxSize: 8192,
    );
    expect(cuda[cuda.indexOf('--n-gpu-layers') + 1], '999');
    expect(cuda[cuda.indexOf('--ctx-size') + 1], '8192');
    expect(cuda, isNot(contains('--embeddings')));
    expect(cuda, isNot(contains('--ubatch-size')));

    final cpu = buildLlamaServerArgs(
      modelPath: r'C:\m\a.gguf',
      alias: 'a',
      port: 1234,
      backend: LlamaBackend.cpu,
      embeddings: true,
    );
    expect(cpu[cpu.indexOf('--n-gpu-layers') + 1], '0');
    expect(cpu[cpu.indexOf('--ctx-size') + 1], '4096');
    expect(cpu, contains('--embeddings'));
    // 长切片 embedding 需要物理批次 ≥ 输入长度：批次对齐 ctx
    expect(cpu[cpu.indexOf('--batch-size') + 1], '4096');
    expect(cpu[cpu.indexOf('--ubatch-size') + 1], '4096');
  });

  test('模型解析：文件名可省略 .gguf，支持绝对路径；缺文件报可执行的提示', () {
    final root = temp.path;
    Directory(p.join(root, 'models')).createSync(recursive: true);
    File(p.join(root, 'models', 'bge-m3.gguf')).writeAsStringSync('x');
    final engine = LlamaEngine(
      root: root,
      hardwareProbe: () => [LlamaBackend.cpu],
    );

    expect(engine.resolveModelFile('bge-m3'), isNotNull);
    expect(engine.resolveModelFile('bge-m3.gguf'), isNotNull);
    expect(engine.resolveModelFile('不存在'), isNull);
    expect(engine.installedModels(), <String>['bge-m3.gguf']);

    // 没有二进制 → 提示跑下载脚本
    expect(engine.preflight('bge-m3'), contains('fetch-llama-server'));
    final binDir = Directory(p.join(root, 'bin', 'cpu'));
    binDir.createSync(recursive: true);
    File(p.join(binDir.path, 'llama-server.exe')).writeAsStringSync('x');
    // 有二进制没模型 → 提示放模型
    expect(engine.preflight('qwen3'), contains('models'));
    expect(engine.preflight('bge-m3'), isNull);
  });

  group('启动降级与实例管理', () {
    late List<HttpServer> servers;
    late Directory root;

    setUp(() {
      servers = <HttpServer>[];
      root = Directory(p.join(temp.path, 'engine'))..createSync();
      Directory(p.join(root.path, 'models')).createSync();
      File(p.join(root.path, 'models', 'm.gguf')).writeAsStringSync('x');
      for (final backend in <String>['cuda', 'vulkan', 'cpu']) {
        final dir = Directory(p.join(root.path, 'bin', backend))
          ..createSync(recursive: true);
        File(p.join(dir.path, 'llama-server.exe')).writeAsStringSync('x');
      }
    });

    tearDown(() async {
      for (final server in servers) {
        await server.close(force: true);
      }
    });

    // 成功后端：在引擎分配的端口上起一个真的 /health 服务。
    Future<Process> spawnOk(
      String exe,
      List<String> args,
      String workingDirectory,
    ) async {
      final port = int.parse(args[args.indexOf('--port') + 1]);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
      servers.add(server);
      server.listen((request) async {
        request.response.statusCode = request.uri.path == '/health' ? 200 : 404;
        await request.response.close();
      });
      return _FakeProcess();
    }

    // 失败后端：进程立刻退出（模拟缺 CUDA DLL）。
    Future<Process> spawnDead(
      String exe,
      List<String> args,
      String workingDirectory,
    ) async => _FakeProcess(exitImmediately: true);

    test('CUDA 起不来自动降级 Vulkan，并记住成功后端', () async {
      final calls = <String>[];
      final engine = LlamaEngine(
        root: root.path,
        hardwareProbe: () => [
          LlamaBackend.cuda,
          LlamaBackend.vulkan,
          LlamaBackend.cpu,
        ],
        readyTimeout: const Duration(seconds: 10),
        spawner: (exe, args, wd) {
          calls.add(p.basename(p.dirname(exe)));
          return p.basename(p.dirname(exe)) == 'cuda'
              ? spawnDead(exe, args, wd)
              : spawnOk(exe, args, wd);
        },
      );
      final handle = await engine.ensure('m');
      expect(handle.backend, LlamaBackend.vulkan);
      expect(handle.baseUrl, 'http://127.0.0.1:${handle.port}/v1');
      expect(calls, <String>['cuda', 'vulkan']);
      expect(engine.preferredBackend, LlamaBackend.vulkan);

      // 第二次直接用活着的实例，不再起进程
      final again = await engine.ensure('m');
      expect(again.port, handle.port);
      expect(calls.length, 2);
      await engine.stopAll();
    });

    test('全部后端失败 → 一次性说清各后端原因', () async {
      final engine = LlamaEngine(
        root: root.path,
        hardwareProbe: () => [LlamaBackend.cuda, LlamaBackend.cpu],
        readyTimeout: const Duration(seconds: 5),
        spawner: spawnDead,
      );
      await expectLater(
        engine.ensure('m'),
        throwsA(
          isA<LlamaUnavailable>().having(
            (e) => e.message,
            'message',
            allOf(contains('CUDA'), contains('CPU')),
          ),
        ),
      );
    });
  });

  group('CUDA 后端按需补全', () {
    late List<HttpServer> servers;
    late Directory root;

    setUp(() {
      servers = <HttpServer>[];
      root = Directory(p.join(temp.path, 'cuda_engine'))..createSync();
      Directory(p.join(root.path, 'models')).createSync();
      File(p.join(root.path, 'models', 'm.gguf')).writeAsStringSync('x');
      // 精简包：只有 vulkan + cpu，没有 cuda。
      for (final backend in <String>['vulkan', 'cpu']) {
        final dir = Directory(p.join(root.path, 'bin', backend))
          ..createSync(recursive: true);
        File(p.join(dir.path, 'llama-server.exe')).writeAsStringSync('x');
      }
    });

    tearDown(() async {
      for (final server in servers) {
        await server.close(force: true);
      }
    });

    Future<Process> spawnOk(
      String exe,
      List<String> args,
      String workingDirectory,
    ) async {
      final port = int.parse(args[args.indexOf('--port') + 1]);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
      servers.add(server);
      server.listen((request) async {
        request.response.statusCode = request.uri.path == '/health' ? 200 : 404;
        await request.response.close();
      });
      return _FakeProcess();
    }

    test('NVIDIA 显卡缺 CUDA 后端：先按需补全，再选中 CUDA', () async {
      var provisioned = 0;
      final engine = LlamaEngine(
        root: root.path,
        hardwareProbe: () => [
          LlamaBackend.cuda,
          LlamaBackend.vulkan,
          LlamaBackend.cpu,
        ],
        readyTimeout: const Duration(seconds: 10),
        cudaProvisioner: (e) async {
          provisioned++;
          final dir = Directory(p.join(e.root, 'bin', 'cuda'))
            ..createSync(recursive: true);
          File(p.join(dir.path, 'llama-server.exe')).writeAsStringSync('x');
        },
        spawner: spawnOk,
      );
      final handle = await engine.ensure('m');
      expect(provisioned, 1);
      expect(handle.backend, LlamaBackend.cuda);
      await engine.stopAll();
    });

    test('CUDA 补全失败：不阻断启动，降级 Vulkan', () async {
      final engine = LlamaEngine(
        root: root.path,
        hardwareProbe: () => [
          LlamaBackend.cuda,
          LlamaBackend.vulkan,
          LlamaBackend.cpu,
        ],
        readyTimeout: const Duration(seconds: 10),
        cudaProvisioner: (e) async =>
            throw const CudaAddonUnavailable('离线，下不到'),
        spawner: spawnOk,
      );
      final handle = await engine.ensure('m');
      expect(handle.backend, LlamaBackend.vulkan);
      await engine.stopAll();
    });
  });

  group('OpenAI 兼容调用（mock llama-server）', () {
    late HttpServer server;

    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        final path = request.uri.path;
        if (path == '/v1/chat/completions') {
          await request.drain<void>();
          request.response.headers.contentType = ContentType.json;
          request.response.write(
            jsonEncode(<String, Object?>{
              'choices': <Object?>[
                <String, Object?>{
                  'message': <String, String>{'content': '你好，内置引擎'},
                  'finish_reason': 'stop',
                },
              ],
            }),
          );
        } else if (path == '/v1/embeddings') {
          final body =
              jsonDecode(await utf8.decoder.bind(request).join()) as Map;
          final inputs = (body['input'] as List).cast<String>();
          request.response.headers.contentType = ContentType.json;
          request.response.write(
            jsonEncode(<String, Object?>{
              'data': <Object?>[
                for (var i = 0; i < inputs.length; i++)
                  <String, Object?>{
                    'index': i,
                    'embedding': <double>[3, 4, i.toDouble()],
                  },
              ],
            }),
          );
        } else {
          request.response.statusCode = 404;
        }
        await request.response.close();
      });
    });

    tearDown(() async {
      await server.close(force: true);
    });

    test('LlamaEmbedder：/v1/embeddings → L2 归一化向量', () async {
      final embedder = LlamaEmbedder(
        model: 'm',
        engine: _FakeEngine(server.port),
      );
      final vectors = await embedder.embed(<String>['甲', '乙']);
      expect(vectors.length, 2);
      expect(embedder.dimension, 3);
      expect(embedder.modelId, 'llama:m');
      // [3,4,0] 归一化 → [0.6,0.8,0]
      expect(vectors.first[0], closeTo(0.6, 1e-9));
      expect(vectors.first[1], closeTo(0.8, 1e-9));
      expect(await embedder.embed(<String>[]), isEmpty);
    });

    test('ModelRuntime：llama profile 走内置引擎并记统计', () async {
      final statsPath = p.join(temp.path, 'stats.jsonl');
      final runtime = ModelRuntime(
        registry: const ModelRegistry(
          profiles: <ModelProfile>[
            ModelProfile(
              id: 'b1',
              name: '内置',
              provider: 'llama',
              baseUrl: '',
              model: 'm',
            ),
          ],
          roleProfiles: <ModelRole, String>{ModelRole.chat: 'b1'},
        ),
        statsPath: statsPath,
        engine: _FakeEngine(server.port),
      );
      final text = await runtime.complete(ModelRole.chat, '打个招呼');
      expect(text, '你好，内置引擎');
      final stat = jsonDecode(File(statsPath).readAsLinesSync().last) as Map;
      expect(stat['ok'], true);
      expect(stat['profile'], 'b1');
    });
  });
}

/// 可控的假 llama-server 进程。
class _FakeProcess implements Process {
  _FakeProcess({bool exitImmediately = false}) {
    if (exitImmediately) {
      _exit.complete(1);
      _stderr.add(utf8.encode('missing cudart64_12.dll'));
    }
  }

  final Completer<int> _exit = Completer<int>();
  final StreamController<List<int>> _stdout = StreamController<List<int>>();
  final StreamController<List<int>> _stderr = StreamController<List<int>>();

  @override
  Future<int> get exitCode => _exit.future;

  @override
  Stream<List<int>> get stdout => _stdout.stream;

  @override
  Stream<List<int>> get stderr => _stderr.stream;

  @override
  IOSink get stdin => throw UnimplementedError();

  @override
  int get pid => 4242;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    if (!_exit.isCompleted) _exit.complete(-1);
    _stdout.close();
    _stderr.close();
    return true;
  }
}

/// 直接返回 mock 服务地址的假引擎（不起真进程）。
class _FakeEngine extends LlamaEngine {
  _FakeEngine(this.port);

  final int port;

  @override
  String? preflight(String model) => null;

  @override
  Future<LlamaServerHandle> ensure(
    String model, {
    bool embeddings = false,
    int ctxSize = 0,
  }) async =>
      LlamaServerHandle(backend: LlamaBackend.cpu, model: model, port: port);
}
