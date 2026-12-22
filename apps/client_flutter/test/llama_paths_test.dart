import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/rag/llama_engine.dart';
import 'package:path/path.dart' as p;

/// 内置引擎的目录解析与二进制探测（平台中立）：Windows 绿色版跟 exe 走；
/// Linux/macOS（AppImage 只读 mount）模型落可写数据目录、二进制可随包。
void main() {
  group('resolveLlamaPaths', () {
    const temp = '/var/tmp/mdiary-test';

    test('override（构造参数 root / MDIARY_LLAMA_HOME）优先，二进制与数据同根', () {
      for (final platform in <String>['windows', 'linux', 'macos']) {
        final paths = resolveLlamaPaths(
          platformKey: platform,
          override: '/custom/llama',
          exeDirectory: '/exe',
          appDataRoot: '/data',
          tempDir: temp,
        );
        expect(paths.binRoots, <String>['/custom/llama']);
        expect(paths.dataRoot, '/custom/llama');
      }
    });

    test('Windows：跟 exe 走，二进制与数据同一个根；缺目录逐级回退', () {
      final portable = resolveLlamaPaths(
        platformKey: 'windows',
        exeDirectory: '/exe',
        appDataRoot: '/data',
        tempDir: temp,
      );
      expect(portable.binRoots, <String>[p.join('/exe', 'llama')]);
      expect(portable.dataRoot, p.join('/exe', 'llama'));

      final appData = resolveLlamaPaths(
        platformKey: 'windows',
        appDataRoot: '/data',
        tempDir: temp,
      );
      expect(appData.binRoots, <String>[p.join('/data', 'llama')]);
      expect(appData.dataRoot, p.join('/data', 'llama'));

      final fallback = resolveLlamaPaths(
        platformKey: 'windows',
        tempDir: temp,
      );
      expect(fallback.binRoots, <String>[p.join(temp, 'mdiary-llama')]);
      expect(fallback.dataRoot, p.join(temp, 'mdiary-llama'));
    });

    test('Linux：数据落可写应用目录；二进制先程序目录旁（只读 mount 可执行）再数据目录', () {
      final bundled = resolveLlamaPaths(
        platformKey: 'linux',
        exeDirectory: '/tmp/.mount_X/usr/mdiary',
        appDataRoot: '/home/u/.local/share/MDiary',
        tempDir: temp,
      );
      expect(bundled.dataRoot, p.join('/home/u/.local/share/MDiary', 'llama'));
      expect(bundled.binRoots, <String>[
        p.join('/tmp/.mount_X/usr/mdiary', 'llama'),
        p.join('/home/u/.local/share/MDiary', 'llama'),
      ]);

      // 没有程序目录（测试宿主 / 未打包）：只在数据目录找二进制
      final noExe = resolveLlamaPaths(
        platformKey: 'linux',
        appDataRoot: '/home/u/.local/share/MDiary',
        tempDir: temp,
      );
      expect(noExe.binRoots, <String>[
        p.join('/home/u/.local/share/MDiary', 'llama'),
      ]);
      expect(noExe.dataRoot, p.join('/home/u/.local/share/MDiary', 'llama'));

      // 数据目录也没有：数据回退临时目录
      final noData = resolveLlamaPaths(
        platformKey: 'linux',
        exeDirectory: '/exe',
        tempDir: temp,
      );
      expect(noData.dataRoot, p.join(temp, 'mdiary-llama'));
      expect(noData.binRoots, <String>[
        p.join('/exe', 'llama'),
        p.join(temp, 'mdiary-llama'),
      ]);
    });

    test('macOS 与 Linux 同一套布局', () {
      final mac = resolveLlamaPaths(
        platformKey: 'macos',
        exeDirectory: '/Applications/MDiary.app/Contents/MacOS',
        appDataRoot: '/Users/u/Library/Application Support/MDiary',
        tempDir: temp,
      );
      expect(
        mac.dataRoot,
        p.join('/Users/u/Library/Application Support/MDiary', 'llama'),
      );
      expect(mac.binRoots.first, p.join('/Applications/MDiary.app/Contents/MacOS', 'llama'));
    });
  });

  group('LlamaEngine 二进制探测（按平台文件名）', () {
    late Directory temp;

    setUp(() {
      temp = Directory.systemTemp.createTempSync('mdiary_llama_paths');
    });

    tearDown(() {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });

    File placeBinary(String root, String backend, String name) {
      final dir = Directory(p.join(root, 'bin', backend))
        ..createSync(recursive: true);
      final file = File(p.join(dir.path, name))..writeAsStringSync('x');
      return file;
    }

    test('Linux：找 llama-server（无 .exe），缺二进制提示 fetch-llama-server.sh', () {
      final engine = LlamaEngine(
        root: temp.path,
        platformKey: 'linux',
        hardwareProbe: () => [LlamaBackend.vulkan, LlamaBackend.cpu],
      );
      expect(engine.binaryRoots, <String>[temp.path]);
      expect(engine.availableBackends(), isEmpty);
      final missing = engine.preflight('m');
      expect(missing, contains('fetch-llama-server.sh'));
      expect(missing, contains(p.join(temp.path, 'bin')));

      // 只放 CPU；vulkan 缺二进制被过滤
      final cpu = placeBinary(temp.path, 'cpu', 'llama-server');
      expect(engine.availableBackends(), <LlamaBackend>[LlamaBackend.cpu]);
      expect(engine.findBinary(LlamaBackend.cpu), cpu.path);
      expect(engine.findBinary(LlamaBackend.vulkan), isNull);
      expect(
        engine.binaryPath(LlamaBackend.vulkan),
        p.join(temp.path, 'bin', 'vulkan', 'llama-server'),
      );
      // Windows 的 llama-server.exe 不算
      final win = Directory(p.join(temp.path, 'winroot'))
        ..createSync(recursive: true);
     placeBinary(win.path, 'cpu', 'llama-server.exe');
      final winEngine = LlamaEngine(
        root: win.path,
        platformKey: 'linux',
        hardwareProbe: () => [LlamaBackend.cpu],
      );
      expect(winEngine.availableBackends(), isEmpty);
    });

    test('Windows 平台键仍找 llama-server.exe，缺二进制提示 fetch-llama-server.ps1', () {
      final engine = LlamaEngine(
        root: temp.path,
        platformKey: 'windows',
        hardwareProbe: () => [LlamaBackend.cpu],
      );
      expect(engine.preflight('m'), contains('fetch-llama-server.ps1'));
      final exe = placeBinary(temp.path, 'cpu', 'llama-server.exe');
      expect(engine.availableBackends(), <LlamaBackend>[LlamaBackend.cpu]);
      expect(engine.findBinary(LlamaBackend.cpu), exe.path);
      // Linux 的无后缀文件在 Windows 平台键下不算
      placeBinary(temp.path, 'vulkan', 'llama-server');
      expect(engine.findBinary(LlamaBackend.vulkan), isNull);
    });

    test('macOS 平台键缺二进制提示 fetch-llama-server-macos.sh 与 metal/cpu', () {
      final engine = LlamaEngine(
        root: temp.path,
        platformKey: 'macos',
        hardwareProbe: () => llamaBackendOrder(platformKey: 'macos'),
      );
      final missing = engine.preflight('m');
      expect(missing, isNotNull);
      expect(missing, contains('fetch-llama-server-macos.sh'));
      expect(missing, contains('metal/cpu'));
      final bin = placeBinary(temp.path, 'metal', 'llama-server');
      expect(engine.availableBackends(), <LlamaBackend>[LlamaBackend.metal]);
      expect(engine.findBinary(LlamaBackend.metal), bin.path);
    });

    test('Linux：ensure 以 bin/cpu/llama-server 拉起进程（工作目录为其所在目录）', () async {
      Directory(p.join(temp.path, 'models')).createSync();
      File(p.join(temp.path, 'models', 'm.gguf')).writeAsStringSync('x');
      final exe = placeBinary(temp.path, 'cpu', 'llama-server');
      final servers = <HttpServer>[];
      String? spawnedExe;
      String? spawnedWd;
      final engine = LlamaEngine(
        root: temp.path,
        platformKey: 'linux',
        hardwareProbe: () => [LlamaBackend.cpu],
        readyTimeout: const Duration(seconds: 10),
        spawner: (path, args, wd) async {
          spawnedExe = path;
          spawnedWd = wd;
          final port = int.parse(args[args.indexOf('--port') + 1]);
          final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
          servers.add(server);
          server.listen((request) async {
            request.response.statusCode =
                request.uri.path == '/health' ? 200 : 404;
            await request.response.close();
          });
          return _FakeProcess();
        },
      );
      try {
        final handle = await engine.ensure('m');
        expect(handle.backend, LlamaBackend.cpu);
        expect(spawnedExe, exe.path);
        expect(spawnedWd, p.dirname(exe.path));
        await engine.stopAll();
      } finally {
        for (final server in servers) {
          await server.close(force: true);
        }
      }
    });

    test('llamaBackendOrder：Windows 按 DLL 探测、macOS 走 Metal、Linux 有 Vulkan 才加', () {
      expect(
        llamaBackendOrder(
          platformKey: 'windows',
          hasCuda: true,
          hasVulkan: true,
        ),
        <LlamaBackend>[LlamaBackend.cuda, LlamaBackend.vulkan, LlamaBackend.cpu],
      );
      expect(
        llamaBackendOrder(platformKey: 'windows'),
        <LlamaBackend>[LlamaBackend.cpu],
      );
      // macOS 不看 Vulkan 探测结果，固定 Metal → CPU
      expect(
        llamaBackendOrder(platformKey: 'macos', hasVulkan: true),
        <LlamaBackend>[LlamaBackend.metal, LlamaBackend.cpu],
      );
      expect(
        llamaBackendOrder(platformKey: 'linux'),
        <LlamaBackend>[LlamaBackend.cpu],
      );
      expect(
        llamaBackendOrder(platformKey: 'linux', hasVulkan: true),
        <LlamaBackend>[LlamaBackend.vulkan, LlamaBackend.cpu],
      );
    });

    test('设置页引擎说明文案按平台区分（Windows / macOS / Linux）', () {
      expect(llamaBackendChainLabel('windows'), contains('CUDA'));
      expect(llamaBackendChainLabel('macos'), 'Metal → CPU');
      expect(llamaBackendChainLabel('linux'), 'Vulkan → CPU');
      expect(llamaBackendPlatformNote('windows'), contains('915 MB'));
      expect(llamaBackendPlatformNote('macos'), contains('Metal'));
      expect(llamaBackendPlatformNote('macos'), isNot(contains('AppImage')));
      expect(llamaBackendPlatformNote('linux'), contains('AppImage'));
    });

    test('macOS：Metal 后端找 bin/metal/llama-server 并全量 offload；起不来降级 CPU', () async {
      Directory(p.join(temp.path, 'models')).createSync();
      File(p.join(temp.path, 'models', 'm.gguf')).writeAsStringSync('x');
      final metal = placeBinary(temp.path, 'metal', 'llama-server');
      placeBinary(temp.path, 'cpu', 'llama-server');
      final servers = <HttpServer>[];
      final called = <String>[];
      final argsSeen = <String, List<String>>{};
      final engine = LlamaEngine(
        root: temp.path,
        platformKey: 'macos',
        hardwareProbe: () => llamaBackendOrder(platformKey: 'macos'),
        readyTimeout: const Duration(seconds: 10),
        spawner: (path, args, wd) async {
          final backend = p.basename(p.dirname(path));
          called.add(backend);
          argsSeen[backend] = args;
          if (backend == 'metal') {
            // 模拟 Metal 初始化失败（进程立刻退出）
            return _FakeProcess(exitImmediately: true);
          }
          final port = int.parse(args[args.indexOf('--port') + 1]);
          final server = await HttpServer.bind(
            InternetAddress.loopbackIPv4,
            port,
          );
          servers.add(server);
          server.listen((request) async {
            request.response.statusCode =
                request.uri.path == '/health' ? 200 : 404;
            await request.response.close();
          });
          return _FakeProcess();
        },
      );
      try {
        expect(engine.binaryRoots, <String>[temp.path]);
        expect(engine.findBinary(LlamaBackend.metal), metal.path);
        expect(engine.availableBackends(), <LlamaBackend>[
          LlamaBackend.metal,
          LlamaBackend.cpu,
        ]);
        final handle = await engine.ensure('m');
        expect(called, <String>['metal', 'cpu']);
        expect(handle.backend, LlamaBackend.cpu);
        final metalArgs = argsSeen['metal']!;
        expect(metalArgs[metalArgs.indexOf('--n-gpu-layers') + 1], '999');
        await engine.stopAll();
      } finally {
        for (final server in servers) {
          await server.close(force: true);
        }
      }
    });

    test('stopAll：kill 后残余输出不再写入已关闭日志，不产生未捕获异常', () async {
      Directory(p.join(temp.path, 'models')).createSync();
      File(p.join(temp.path, 'models', 'm.gguf')).writeAsStringSync('x');
      placeBinary(temp.path, 'cpu', 'llama-server');
      final fake = _FakeProcess();
      final servers = <HttpServer>[];
      final engine = LlamaEngine(
        root: temp.path,
        platformKey: 'linux',
        hardwareProbe: () => [LlamaBackend.cpu],
        readyTimeout: const Duration(seconds: 10),
        spawner: (path, args, wd) async {
          final port = int.parse(args[args.indexOf('--port') + 1]);
          final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
          servers.add(server);
          server.listen((request) async {
            request.response.statusCode =
                request.uri.path == '/health' ? 200 : 404;
            await request.response.close();
          });
          return fake;
        },
      );
      try {
        await engine.ensure('m');
        fake.emitStdout('loading…\n');
        await engine.stopAll();
        // 进程被杀后管道里可能还有残余输出：退了订就不能再写已关闭的日志 sink
        fake.emitStdout('late output after close\n');
        await Future<void>.delayed(const Duration(milliseconds: 30));
      } finally {
        await fake.closeStreams();
        for (final server in servers) {
          await server.close(force: true);
        }
      }
    });
  });
}

/// 可控的假 llama-server 进程。
class _FakeProcess implements Process {
  _FakeProcess({bool exitImmediately = false}) {
    if (exitImmediately) {
      _stderr.add(utf8.encode('metal device init failed'));
      _exit.complete(1);
    }
  }

  final Completer<int> _exit = Completer<int>();
  final StreamController<List<int>> _stdout = StreamController<List<int>>();
  final StreamController<List<int>> _stderr = StreamController<List<int>>();

  void emitStdout(String text) => _stdout.add(utf8.encode(text));

  Future<void> closeStreams() async {
    await _stdout.close();
    await _stderr.close();
  }

  @override
  Future<int> get exitCode => _exit.future;

  @override
  Stream<List<int>> get stdout => _stdout.stream;

  @override
  Stream<List<int>> get stderr => _stderr.stream;

  @override
  IOSink get stdin => throw UnimplementedError();

  @override
  int get pid => 4243;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    if (!_exit.isCompleted) _exit.complete(-1);
    return true;
  }
}