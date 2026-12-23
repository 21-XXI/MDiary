import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/app_paths.dart';
import 'llama_cuda.dart';
import 'llama_models.dart';

/// 内置推理后端：按硬件自动挑，启动失败逐级降级
/// （Windows：CUDA → Vulkan → CPU；macOS：Metal → CPU；Linux：Vulkan → CPU）。
enum LlamaBackend { cuda, vulkan, metal, cpu }

extension LlamaBackendInfo on LlamaBackend {
  String get label => switch (this) {
    LlamaBackend.cuda => 'CUDA（NVIDIA GPU）',
    LlamaBackend.vulkan => 'Vulkan（通用 GPU）',
    LlamaBackend.metal => 'Metal（Apple GPU）',
    LlamaBackend.cpu => 'CPU',
  };

  String get dirName => name;

  bool get usesGpu => this != LlamaBackend.cpu;
}

/// 按平台与硬件探测定出后端优先级（CPU 永远兜底；平台中立，便于单测）。
///
/// - Windows：有 NVIDIA 驱动（nvcuda.dll）→ CUDA，有 Vulkan 运行库（vulkan-1.dll）→ Vulkan；
/// - macOS：llama.cpp 的 macOS 预编译版自带 Metal，走 Metal offload
///   （没有独立的 CUDA/Vulkan 后端目录）；
/// - Linux 等：有 `libvulkan.so.1` → Vulkan。
List<LlamaBackend> llamaBackendOrder({
  required String platformKey,
  bool hasCuda = false,
  bool hasVulkan = false,
}) {
  final order = <LlamaBackend>[];
  if (platformKey == 'windows') {
    if (hasCuda) order.add(LlamaBackend.cuda);
    if (hasVulkan) order.add(LlamaBackend.vulkan);
  } else if (platformKey == 'macos') {
    order.add(LlamaBackend.metal);
  } else if (hasVulkan) {
    order.add(LlamaBackend.vulkan);
  }
  order.add(LlamaBackend.cpu);
  return order;
}

/// 内置 llama 引擎只在桌面端提供；Android/iOS 隐藏 AI 入口（§11.3），
/// 若被误调用直接明确拒绝而不是去拼一个不存在的二进制路径。
bool llamaEngineSupportedOnPlatform(String platformKey) =>
    platformKey != 'android' && platformKey != 'ios';

/// 设置页「内置引擎」说明里的后端链文案（按平台，便于单测）。
String llamaBackendChainLabel(String platformKey) => switch (platformKey) {
  'windows' => 'CUDA → Vulkan → CPU',
  'macos' => 'Metal → CPU',
  'android' || 'ios' => '移动端不提供内置引擎',
  _ => 'Vulkan → CPU',
};

/// 设置页「内置引擎」说明里的平台补充说明（按平台，便于单测）。
String llamaBackendPlatformNote(String platformKey) => switch (platformKey) {
  'windows' =>
    'NVIDIA 显卡的 CUDA 后端首次使用 AI 时自动下载（约 915 MB，断点续传；失败降级 Vulkan/CPU）。\n',
  'macos' => 'macOS（Apple Silicon）版的推理引擎走 Metal，Metal 起不来自动用 CPU。\n',
  'android' || 'ios' => '移动端暂不提供内置推理引擎，AI 入口已隐藏。\n',
  _ => 'Linux 版的推理引擎随 AppImage 分发，显卡加速走 Vulkan（无 Vulkan 时自动用 CPU）。\n',
};

/// 按本机硬件给出后端优先级（见 [llamaBackendOrder]）。只看运行库是否存在，
/// 不真跑推理——真正的可用性由启动降级链验证。
List<LlamaBackend> detectLlamaBackends() {
  var hasCuda = false;
  var hasVulkan = false;
  if (Platform.isWindows) {
    final sysRoot = Platform.environment['SystemRoot'] ?? r'C:\Windows';
    final system32 = p.join(sysRoot, 'System32');
    hasCuda = File(p.join(system32, 'nvcuda.dll')).existsSync();
    hasVulkan = File(p.join(system32, 'vulkan-1.dll')).existsSync();
  } else if (!Platform.isMacOS) {
    for (final dir in const <String>[
      '/usr/lib/x86_64-linux-gnu',
      '/usr/lib64',
      '/usr/lib',
    ]) {
      if (File(p.join(dir, 'libvulkan.so.1')).existsSync()) {
        hasVulkan = true;
        break;
      }
    }
  }
  return llamaBackendOrder(
    platformKey: _hostPlatformKey(),
    hasCuda: hasCuda,
    hasVulkan: hasVulkan,
  );
}

/// 内置引擎不可用（缺二进制 / 缺模型 / 全部后端启动失败）。
/// 消息面向用户、说清下一步；不含「连不上」等瞬时错误标记，避免被无谓重试。
class LlamaUnavailable implements Exception {
  const LlamaUnavailable(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 一个已就绪的 llama-server 实例。
class LlamaServerHandle {
  const LlamaServerHandle({
    required this.backend,
    required this.model,
    required this.port,
  });

  final LlamaBackend backend;
  final String model;
  final int port;

  /// OpenAI 兼容地址（chat/completions、embeddings、models 都在这下面）。
  String get baseUrl => 'http://127.0.0.1:$port/v1';
}

/// 组装 llama-server 启动参数（独立成函数便于单测）。
List<String> buildLlamaServerArgs({
  required String modelPath,
  required String alias,
  required int port,
  required LlamaBackend backend,
  bool embeddings = false,
  int ctxSize = 0,
}) {
  final ctx = ctxSize > 0 ? ctxSize : 4096;
  return <String>[
    '--model',
    modelPath,
    '--host',
    '127.0.0.1',
    '--port',
    '$port',
    '--alias',
    alias,
    '--ctx-size',
    '$ctx',
    '--n-gpu-layers',
    backend.usesGpu ? '999' : '0',
    '--no-webui',
    if (embeddings) ...<String>[
      '--embeddings',
      // embedding 要求整段输入落进一个物理批次：默认 ubatch 512 会把
      // 长切片直接拒掉（input too large）。批次对齐 ctx，保证 ctx 内任意切片可向量化。
      '--batch-size', '$ctx',
      '--ubatch-size', '$ctx',
    ],
  ];
}

typedef LlamaProcessSpawner = Future<Process> Function(
  String executable,
  List<String> arguments,
  String workingDirectory,
);

/// CUDA 后端按需补全：默认从 GitHub Releases 下载增强包并解压；
/// 测试可注入假实现。抛错表示这次补全失败（引擎随后继续用 Vulkan/CPU）。
typedef CudaBackendProvisioner = Future<void> Function(LlamaEngine engine);

/// 当前宿主平台键（与 AppPaths / AppTheme 的平台分支约定一致）。
String _hostPlatformKey() {
  if (Platform.isWindows) return 'windows';
  if (Platform.isMacOS) return 'macos';
  if (Platform.isAndroid) return 'android';
  if (Platform.isIOS) return 'ios';
  return 'linux';
}

/// llama-server 可执行文件名（按平台）。
String llamaServerBinaryName(String platformKey) =>
    platformKey == 'windows' ? 'llama-server.exe' : 'llama-server';

/// 内置引擎的目录解析结果。
class LlamaPaths {
  const LlamaPaths({required this.binRoots, required this.dataRoot});

  /// 按顺序查找 `bin/<backend>/llama-server` 的根目录。
  final List<String> binRoots;

  /// 放 `models/` 的可写根目录。
  final String dataRoot;
}

/// 解析内置引擎目录（平台中立，便于单测）。
///
/// - `override`（构造参数 root / `MDIARY_LLAMA_HOME`）：二进制与数据都用它；
/// - Windows：绿色版跟 exe 走 `<exeDir>/llama`（没有程序目录时退应用数据目录 /
///   临时目录），二进制与数据同一个根（原行为不变）；
/// - macOS / Linux：AppImage 的 `/tmp/.mount_*` 是只读 mount，**数据必须可写**——
///   [LlamaPaths.dataRoot] 固定取应用数据目录 `<AppPaths.root>/llama`（模型下载/放置）；
///   二进制先找程序目录旁 `<exeDir>/llama`（随包，只读 mount 也能执行），
///   再找数据目录（用户把 fetch-llama-server.sh 的输出放到那里）。
LlamaPaths resolveLlamaPaths({
  required String platformKey,
  String? override,
  String? exeDirectory,
  String? appDataRoot,
  String? tempDir,
}) {
  final forced = override?.trim() ?? '';
  if (forced.isNotEmpty) {
    return LlamaPaths(binRoots: <String>[forced], dataRoot: forced);
  }
  final temp = tempDir ?? Directory.systemTemp.path;
  final fallback = p.join(temp, 'mdiary-llama');
  final exe = exeDirectory?.trim() ?? '';
  final data = appDataRoot?.trim() ?? '';
  if (platformKey == 'windows') {
    final base = exe.isNotEmpty
        ? p.join(exe, 'llama')
        : data.isNotEmpty
        ? p.join(data, 'llama')
        : fallback;
    return LlamaPaths(binRoots: <String>[base], dataRoot: base);
  }
  final dataRoot = data.isNotEmpty ? p.join(data, 'llama') : fallback;
  final exeLlama = exe.isNotEmpty ? p.join(exe, 'llama') : null;
  return LlamaPaths(
    binRoots: <String>[
      if (exeLlama != null && !p.equals(exeLlama, dataRoot)) exeLlama,
      dataRoot,
    ],
    dataRoot: dataRoot,
  );
}

/// 内置 llama.cpp 引擎：管理随程序分发的 llama-server 子进程。
///
/// 目录约定（绿色版，跟 exe 走；macOS/Linux 见 [resolveLlamaPaths]）：
/// ```
/// <程序目录>/llama/
///   bin/cuda/llama-server.exe   （fetch-llama-server.ps1 下载）
///   bin/vulkan/llama-server.exe
///   bin/cpu/llama-server.exe
///   models/qwen3-8b-q4_k_m.gguf
/// ```
/// Linux 用 `bin/<backend>/llama-server`（`scripts/fetch-llama-server.sh` 下载，可随
/// AppImage 打包，只读 mount 里也能执行）；macOS 用 `bin/metal/llama-server`
/// （`scripts/fetch-llama-server-macos.sh`，apple-arm64 预编译版自带 Metal）；
/// 模型固定落可写数据目录：Linux `~/.local/share/MDiary/llama/models/`、
/// macOS `~/Library/Application Support/MDiary/llama/models/`。开发/测试可用环境变量
/// `MDIARY_LLAMA_HOME` 或构造参数 [root] 指到别处。
///
/// 每个模型一个实例（对话与向量分开进程、各占一个空闲端口），懒启动：
/// 第一次调用才拉起，进程退出后下次调用自动重启。应用退出时 [stopAll]。
class LlamaEngine {
  LlamaEngine({
    List<LlamaBackend> Function()? hardwareProbe,
    LlamaProcessSpawner? spawner,
    CudaBackendProvisioner? cudaProvisioner,
    String? root,
    Duration? readyTimeout,
    String? platformKey,
    void Function(String line)? log,
  }) : _hardwareProbe = hardwareProbe ?? detectLlamaBackends,
       _spawner = spawner ?? _spawn,
       _cudaProvisioner = cudaProvisioner ?? _provisionCudaFromRelease,
       _rootOverride = root,
       _readyTimeout = readyTimeout ?? const Duration(seconds: 240),
       _platformKey = platformKey ?? _hostPlatformKey(),
       _log = log ?? _silent;

  /// 进程内共享实例：ModelRuntime / Embedder / 设置页都用它。
  static final LlamaEngine shared = LlamaEngine();

  final List<LlamaBackend> Function() _hardwareProbe;
  final LlamaProcessSpawner _spawner;
  final CudaBackendProvisioner _cudaProvisioner;
  final String? _rootOverride;
  final Duration _readyTimeout;
  final String _platformKey;
  final void Function(String line) _log;

  final Map<String, _RunningServer> _servers = <String, _RunningServer>{};

  /// 同一模型的并发下载去重（对话与向量同时首启时只下一份）。
  final Map<String, Future<String>> _downloads = <String, Future<String>>{};

  /// CUDA 增强包并发补全去重（对话与向量同时首启只下一份）。
  Future<void>? _cudaProvisioning;

  static Future<void> _provisionCudaFromRelease(LlamaEngine engine) =>
      CudaBackendDownloader(log: engine._log).downloadAndInstall(engine.root);

  /// 检测到 NVIDIA 显卡（有 nvcuda.dll）但缺 CUDA 后端时，像模型一样按需下载
  /// 增强包（约 915 MB，断点续传）。失败不阻断：继续用 Vulkan/CPU。
  Future<void> _ensureCudaBackend() async {
    if (!Platform.isWindows) return;
    if (!_hardwareProbe().contains(LlamaBackend.cuda)) return;
    if (findBinary(LlamaBackend.cuda) != null) return;
    final pending = _cudaProvisioning ??= () async {
      _log('llama-engine: 检测到 NVIDIA 显卡但缺 CUDA 后端，开始按需下载增强包…');
      try {
        await _cudaProvisioner(this);
      } on Object catch (error) {
        _log('llama-engine: CUDA 后端按需下载失败（$error），本次使用 Vulkan/CPU');
      } finally {
        _cudaProvisioning = null;
      }
    }();
    await pending;
  }

  /// 模型文件就位：已有直接用；目录内的走按需下载（.part 续传）。
  Future<String> _ensureModelFile(String model) {
    final existing = resolveModelFile(model);
    if (existing != null) return Future<String>.value(existing);
    final spec = llamaModelSpecFor(model)!; // preflight 已保证目录内
    return _downloads.putIfAbsent(spec.fileName, () async {
      _log(
        'llama-engine: 首次使用 ${spec.key}，按需下载 ${spec.label}'
        '（约 ${spec.sizeLabel}）…',
      );
      try {
        return await LlamaModelDownloader(log: _log).download(spec, modelsDir);
      } on LlamaModelUnavailable catch (error) {
        throw LlamaUnavailable(error.message);
      } finally {
        _downloads.remove(spec.fileName);
      }
    });
  }

  /// 上次启动成功的后端：下次优先，避免每次都从 CUDA 试错。
  LlamaBackend? _preferred;

  LlamaBackend? get preferredBackend => _preferred;

  /// 本次解析出的二进制根与数据根（见 [resolveLlamaPaths]）。
  LlamaPaths get paths {
    final own = _rootOverride?.trim() ?? '';
    final override = own.isNotEmpty
        ? own
        : Platform.environment['MDIARY_LLAMA_HOME'];
    return resolveLlamaPaths(
      platformKey: _platformKey,
      override: override,
      exeDirectory: AppPaths.exeDirectory,
      appDataRoot: AppPaths.isInitialized ? AppPaths.root.path : null,
      tempDir: Directory.systemTemp.path,
    );
  }

  /// 数据根目录（`models/` 所在，必须可写）。Windows 即 `<exeDir>/llama`；
  /// Linux/macOS 是 `<应用数据目录>/llama`（AppImage 只读 mount 不会落这里）。
  String get root => paths.dataRoot;

  /// 查找二进制的根目录顺序（见 [resolveLlamaPaths]）。
  List<String> get binaryRoots => paths.binRoots;

  String get modelsDir => p.join(root, 'models');

  /// 按 [binaryRoots] 顺序找到的后端可执行文件；没有就 null。
  String? findBinary(LlamaBackend backend) {
    final name = llamaServerBinaryName(_platformKey);
    for (final rootDir in binaryRoots) {
      final candidate = p.join(rootDir, 'bin', backend.dirName, name);
      if (File(candidate).existsSync()) return candidate;
    }
    return null;
  }

  /// 后端的期望路径（不存在时给出首选根下的路径，供提示用）。
  String binaryPath(LlamaBackend backend) =>
      findBinary(backend) ??
      p.join(
        binaryRoots.first,
        'bin',
        backend.dirName,
        llamaServerBinaryName(_platformKey),
      );

  /// 硬件探测顺序里，本机真的有二进制的后端。
  List<LlamaBackend> availableBackends() => <LlamaBackend>[
    for (final backend in _hardwareProbe())
      if (findBinary(backend) != null) backend,
  ];

  /// 模型名 → GGUF 文件。支持绝对路径、带/不带 `.gguf` 后缀的文件名。
  String? resolveModelFile(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return null;
    if (p.isAbsolute(trimmed)) {
      return File(trimmed).existsSync() ? trimmed : null;
    }
    final candidates = <String>[
      trimmed,
      if (!trimmed.toLowerCase().endsWith('.gguf')) '$trimmed.gguf',
    ];
    for (final candidate in candidates) {
      final file = File(p.join(modelsDir, candidate));
      if (file.existsSync()) return file.path;
    }
    return null;
  }

  /// `llama/models` 下已就位的 GGUF（设置页下拉用）。
  List<String> installedModels() {
    final dir = Directory(modelsDir);
    if (!dir.existsSync()) return const <String>[];
    final names = <String>[
      for (final entity in dir.listSync())
        if (entity is File && entity.path.toLowerCase().endsWith('.gguf'))
          p.basename(entity.path),
    ];
    names.sort();
    return names;
  }

  /// 启动前体检：缺什么直接说清；null 表示可以启动。
  /// 目录内的模型（qwen3-8b / bge-m3）缺文件不算错——首次使用按需下载。
  /// 移动端（Android/iOS）不提供内置引擎，直接返回不支持说明（入口本应已隐藏）。
  String? preflight(String model) {
    if (!llamaEngineSupportedOnPlatform(_platformKey)) {
      return '移动端（$_platformKey）不提供内置 llama 引擎，AI 相关入口已隐藏';
    }
    if (availableBackends().isEmpty) {
      final script = switch (_platformKey) {
        'windows' => 'scripts/fetch-llama-server.ps1',
        'macos' => 'scripts/fetch-llama-server-macos.sh',
        _ => 'scripts/fetch-llama-server.sh',
      };
      final backends = switch (_platformKey) {
        'windows' => 'cuda/vulkan/cpu',
        'macos' => 'metal/cpu',
        _ => 'vulkan/cpu',
      };
      final dirs = binaryRoots.map((r) => p.join(r, 'bin')).join(' 或 ');
      return '没有找到 llama-server 可执行文件（期望 $dirs '
          '下有 $backends 任一后端）。先运行 $script';
    }
    if (resolveModelFile(model) == null && llamaModelSpecFor(model) == null) {
      return '缺少模型文件 $model：请把 GGUF 放到 $modelsDir';
    }
    return null;
  }

  /// 确保 `model` 的实例已就绪，返回 OpenAI 兼容地址。
  ///
  /// [embeddings] 为 true 时以 `--embeddings` 启动（向量专用实例，与对话分开）。
  /// 按 CUDA → Vulkan → CPU（上次成功的优先）逐个尝试，全部失败才抛错。
  Future<LlamaServerHandle> ensure(
    String model, {
    bool embeddings = false,
    int ctxSize = 0,
  }) async {
    final key = '${embeddings ? 'embed' : 'chat'}:$model';
    final existing = _servers[key];
    if (existing != null) {
      if (existing.alive) return existing.handle;
      _servers.remove(key);
      await existing.dispose();
    }
    final problem = preflight(model);
    if (problem != null) throw LlamaUnavailable(problem);
    final modelFile = await _ensureModelFile(model);
    await _ensureCudaBackend();

    final backends = availableBackends();
    final preferred = _preferred;
    final ordered = <LlamaBackend>[
      if (preferred != null && backends.contains(preferred)) preferred,
      ...backends.where((backend) => backend != preferred),
    ];
    final failures = <String>[];
    for (final backend in ordered) {
      try {
        final running = await _start(
          backend,
          model,
          modelFile,
          embeddings: embeddings,
          ctxSize: ctxSize,
        );
        _servers[key] = running;
        _preferred = backend;
        _log(
          'llama-engine: $model 已就绪（${backend.label}，端口 ${running.handle.port}）',
        );
        return running.handle;
      } on Object catch (error) {
        failures.add('${backend.label}：$error');
        _log('llama-engine: ${backend.name} 启动 $model 失败：$error');
      }
    }
    throw LlamaUnavailable(
      '内置引擎启动失败（已按 CUDA→Vulkan→CPU 依次尝试）：${failures.join('；')}',
    );
  }

  Future<_RunningServer> _start(
    LlamaBackend backend,
    String model,
    String modelFile, {
    required bool embeddings,
    required int ctxSize,
  }) async {
    final port = await _freePort();
    final exe = findBinary(backend) ?? binaryPath(backend);
    final args = buildLlamaServerArgs(
      modelPath: modelFile,
      alias: model,
      port: port,
      backend: backend,
      embeddings: embeddings,
      ctxSize: ctxSize,
    );
    final process = await _spawner(exe, args, p.dirname(exe));

    final logFile = _logFileFor(model, backend);
    logFile.parent.createSync(recursive: true);
    final sink = logFile.openWrite(mode: FileMode.append);
    final tail = _TailBuffer();
    var alive = true;
    final stdoutSub = process.stdout.listen(
      (bytes) {
        sink.add(bytes);
        tail.add(bytes);
      },
      onError: (Object _) {},
      cancelOnError: false,
    );
    final stderrSub = process.stderr.listen(
      (bytes) {
        sink.add(bytes);
        tail.add(bytes);
      },
      onError: (Object _) {},
      cancelOnError: false,
    );
    // 先退订再关日志：kill 之后管道里残余的数据不能再写进已关闭的 sink
    // （否则抛 Bad state: StreamSink is closed，真机 stopAll 实测踩到）。
    final subs = <StreamSubscription<List<int>>>[stdoutSub, stderrSub];
    Future<void> closeLog() async {
      for (final sub in subs) {
        await sub.cancel();
      }
      try {
        await sink.close();
      } on Object {
        // 日志关闭失败不影响退出
      }
    }

    unawaited(
      process.exitCode.then((code) {
        alive = false;
        _log('llama-engine: $model（${backend.name}）进程退出，code=$code');
      }),
    );

    try {
      await _waitReady(port, isAlive: () => alive, tail: tail);
    } on Object catch (error) {
      process.kill();
      await closeLog();
      throw LlamaUnavailable('$error（日志：${logFile.path}）');
    }

    final handle = LlamaServerHandle(
      backend: backend,
      model: model,
      port: port,
    );
    return _RunningServer(handle, process, closeLog, () => alive);
  }

  /// 轮询 `/health`：200 = 模型加载完成；503 = 还在加载。
  /// 进程中途退出立即失败，并带上 stderr 尾巴方便定位（缺 DLL / 显存不足等）。
  Future<void> _waitReady(
    int port, {
    required bool Function() isAlive,
    required _TailBuffer tail,
  }) async {
    final deadline = DateTime.now().add(_readyTimeout);
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 2);
    try {
      while (DateTime.now().isBefore(deadline)) {
        if (!isAlive()) {
          throw LlamaUnavailable('llama-server 进程提前退出').withTail(tail);
        }
        try {
          final request = await client.getUrl(
            Uri.parse('http://127.0.0.1:$port/health'),
          );
          final response = await request.close().timeout(
            const Duration(seconds: 3),
          );
          await response.drain<void>();
          if (response.statusCode == 200) return;
        } on Object {
          // 还没监听 / 加载中：继续等
        }
        await Future<void>.delayed(const Duration(milliseconds: 400));
      }
      throw LlamaUnavailable('等待模型加载超时（${_readyTimeout.inSeconds} 秒）');
    } finally {
      client.close(force: true);
    }
  }

  File _logFileFor(String model, LlamaBackend backend) {
    final safe = model.replaceAll(RegExp(r'[^\w.\-]'), '_');
    final dir = AppPaths.isInitialized
        ? AppPaths.logsPath
        : p.join(Directory.systemTemp.path, 'mdiary-llama');
    return File(p.join(dir, 'llama-$safe-${backend.dirName}.log'));
  }

  static Future<int> _freePort() async {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = socket.port;
    await socket.close();
    return port;
  }

  static Future<Process> _spawn(
    String executable,
    List<String> arguments,
    String workingDirectory,
  ) => Process.start(
    executable,
    arguments,
    workingDirectory: workingDirectory,
    // Windows 上不弹控制台窗口
    mode: ProcessStartMode.normal,
    runInShell: false,
  );

  /// 应用退出时调用：杀掉全部子进程、关日志。
  Future<void> stopAll() async {
    final servers = _servers.values.toList();
    _servers.clear();
    for (final server in servers) {
      await server.dispose();
    }
  }

  static void _silent(String line) {}
}

extension on LlamaUnavailable {
  LlamaUnavailable withTail(_TailBuffer tail) {
    final text = tail.text.trim();
    if (text.isEmpty) return this;
    return LlamaUnavailable('$message；输出尾部：$text');
  }
}

class _RunningServer {
  _RunningServer(this.handle, this._process, this._closeLog, this._isAlive);

  final LlamaServerHandle handle;
  final Process _process;
  final Future<void> Function() _closeLog;
  final bool Function() _isAlive;

  bool get alive => _isAlive();

  Future<void> dispose() async {
    _process.kill();
    await _closeLog();
  }
}

/// 只保留输出尾部（约 2KB），进程启动失败时给用户看原因。
class _TailBuffer {
  final StringBuffer _buffer = StringBuffer();

  void add(List<int> bytes) {
    _buffer.write(utf8.decode(bytes, allowMalformed: true));
    final text = _buffer.toString();
    if (text.length > 4096) {
      _buffer.clear();
      _buffer.write(text.substring(text.length - 2048));
    }
  }

  String get text {
    final value = _buffer.toString();
    return value.length <= 600 ? value : value.substring(value.length - 600);
  }
}
