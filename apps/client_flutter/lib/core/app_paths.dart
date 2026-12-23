import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 数据根目录的来源。
enum DataRootSource {
  /// `MDIARY_HOME` 环境变量（测试 / 便携模式，显式指定）。
  envOverride,

  /// 用户在设置页选择并记住的目录。
  userChosen,

  /// 默认：可执行文件同目录下的 `MDiaryData`（绿色版，不写系统目录）。
  portableDefault,

  /// 可执行文件目录不可写时退回 `%APPDATA%\MDiary`。
  appDataFallback,

  /// 移动端（Android/iOS）：应用沙箱里的固定数据目录（`path_provider` 的
  /// Application Support 目录 + `MDiary`），不提供换目录/多库。
  appSandbox,

  /// 再不可写时退回系统临时目录（重启后可能被清理）。
  tempFallback,
}

/// 一次目录解析的结果。
class DataRoot {
  const DataRoot({
    required this.path,
    required this.source,
    this.fallbackReason,
  });

  final String path;
  final DataRootSource source;

  /// 仅在实际跳过了更优先的候选时非空：原计划目录 + 失败原因。
  final String? fallbackReason;

  /// 是否没落在首选位置上（设置页 / 首页要提示）。
  bool get isFallback => fallbackReason != null;
}

/// 所有候选目录都不可用时抛出，消息直接面向用户。
class DataRootUnavailable implements Exception {
  const DataRootUnavailable(this.message);

  final String message;

  @override
  String toString() => message;
}

/// `mdiary-location.txt` 的读写：记住用户选过的数据目录。
///
/// 存放位置见 [AppPaths.locationDirectory]：Windows 放程序目录旁（绿色版跟着 exe 走，
/// 搬走整个目录即可）；macOS/Linux 放用户可写的应用数据目录（AppImage 的程序目录是
/// 只读 mount，写不进去）。
/// [directoryPath] 为 null 表示当前环境没有稳定的程序目录（flutter_tester / dart run）。
class DataLocationStore {
  const DataLocationStore(this.directoryPath);

  final String? directoryPath;

  /// 生产环境：按平台选位置（见 [AppPaths.locationDirectory]）。
  factory DataLocationStore.portable() => DataLocationStore(
    AppPaths.locationDirectory(
      env: Platform.environment,
      platformKey: AppPaths._platformKey(),
      resolvedExecutable: Platform.resolvedExecutable,
    ),
  );

  String? get filePath => directoryPath == null
      ? null
      : p.join(directoryPath!, AppPaths.locationFileName);

  /// 读不到 / 空文件都当作「没设置过」。
  String? read() {
    final path = filePath;
    if (path == null) return null;
    final file = File(path);
    if (!file.existsSync()) return null;
    final text = file.readAsStringSync().trim();
    return text.isEmpty ? null : text;
  }

  /// 写入并读回校验；写不了（exe 目录只读）直接抛错，
  /// 避免「换了目录但下次启动又回去」。
  Future<void> write(String dataRoot) async {
    final path = filePath;
    if (path == null) {
      throw const DataRootUnavailable('当前运行环境没有可用的程序目录，无法记住新的数据目录');
    }
    final file = File(path);
    await file.parent.create(recursive: true);
    await file.writeAsString(dataRoot, flush: true);
    final readBack = file.readAsStringSync().trim();
    if (readBack != dataRoot) {
      throw DataRootUnavailable('无法写入 $path（读回内容不一致），新的数据目录没有被记住');
    }
  }
}

/// 应用数据目录解析。
///
/// 解析顺序：
/// 1. `MDIARY_HOME` 环境变量（显式指定，只有它一个候选，写不了就报错）；
/// 2. `mdiary-location.txt` 里记住的目录（设置页改过路径）；
/// 3. 程序目录旁的 `MDiaryData`（默认，Windows 绿色版；AppImage 等只读 mount 下探针失败跳过）；
/// 4. 用户应用数据目录下的 `MDiary`（Windows `%APPDATA%\MDiary`、macOS
///    `~/Library/Application Support/MDiary`、Linux `$XDG_DATA_HOME/MDiary`）；
/// 5. 系统临时目录。
///
/// 每个候选都真写一次探针文件才认定可用：`create` 对已存在的只读目录不会报错，
/// 只靠它会把问题推迟到打开数据库时才暴露。
class AppPaths {
  AppPaths._();

  static const String dataDirName = 'MDiary';
  static const String portableDirName = 'MDiaryData';
  static const String locationFileName = 'mdiary-location.txt';
  static const String probeFileName = '.write_probe';

  /// 数据库单独放一个子目录：备份/导入时一眼能认出，不和缓存、日志混在一起。
  static const String databaseDirName = 'db';
  static const String databaseFileName = 'mdiary.sqlite';

  /// 库列表记录（当前库 + 最近用过的库）。
  static const String librariesFileName = 'libraries.json';

  /// 没有稳定「程序目录」的宿主进程（单测 / dart run），不能拿它做便携目录。
  static const List<String> _testHosts = <String>[
    'flutter_tester',
    'dart',
    'flutter',
  ];

  static late Directory root;

  /// 位置指针的存放处；测试可替换成临时目录。
  static DataLocationStore? locationStore;

  static DataRoot? _resolution;
  static bool _initialized = false;

  /// 当前数据根目录的解析结果（未 init 时为 null）。
  static DataRoot? get resolution => _resolution;

  /// 是否退到了首选位置以外。
  static bool get isFallback => _resolution?.isFallback ?? false;

  /// 回退原因；未回退时为 null。
  static String? get fallbackReason => _resolution?.fallbackReason;

  /// 可执行文件所在目录；flutter_tester / dart 宿主下为 null。
  ///
  /// 移动端（Android/iOS）的「可执行文件目录」是系统只读目录，没有绿色便携版概念，
  /// 一律返回 null。
  static String? get exeDirectory =>
      isMobileHost ? null : _exeDirectoryOf(Platform.resolvedExecutable);

  /// 当前是否运行在移动端（Android / iOS）。
  static bool get isMobileHost => Platform.isAndroid || Platform.isIOS;

  /// `mdiary-location.txt` 该放在哪。
  ///
  /// - Windows：程序目录旁（绿色版；flutter_tester 等测试宿主下为 null）；
  /// - macOS / Linux：用户可写的应用数据目录 `<platformBase>/MDiary`
  ///   （macOS `~/Library/Application Support/MDiary`，Linux `$XDG_DATA_HOME/MDiary`
  ///   或 `~/.local/share/MDiary`）。AppImage 的程序目录是只读 mount，
  ///   存在那里会导致「更改数据目录」写记忆文件失败；
  /// - Android / iOS：不提供换目录（沙箱内固定库），返回 null（无位置指针文件）。
  static String? locationDirectory({
    required Map<String, String> env,
    required String platformKey,
    required String? resolvedExecutable,
  }) {
    if (platformKey == 'windows') return _exeDirectoryOf(resolvedExecutable);
    if (platformKey == 'android' || platformKey == 'ios') return null;
    return p.join(_platformBase(env, platformKey), dataDirName);
  }

  /// 移动端沙箱根：`getApplicationSupportDirectory()`（Android 为应用私有
  /// `files` 目录，iOS 为 `Library/Application Support`）。
  static Future<String> _mobileSandboxBase() async {
    final dir = await getApplicationSupportDirectory();
    return dir.path;
  }

  /// 解析并采用数据根目录。
  ///
  /// 桌面端（Windows/macOS/Linux）走既有候选链（`MDIARY_HOME` → 记忆目录 →
  /// exe 旁 `MDiaryData` → 平台应用数据目录 → 临时目录）；
  /// 移动端（Android/iOS）只认 `MDIARY_HOME`（测试/调试）→ 应用沙箱
  /// `<getApplicationSupportDirectory()>/MDiary` → 临时目录，不读位置指针、
  /// 不看 exe 目录（系统只读）。
  static Future<void> init() async {
    if (_initialized) return;
    final platformKey = _platformKey();
    if (platformKey == 'android' || platformKey == 'ios') {
      locationStore ??= const DataLocationStore(null);
      final resolved = await resolve(
        env: Platform.environment,
        platformKey: platformKey,
        resolvedExecutable: null,
        tempDir: Directory.systemTemp.path,
        sandboxBase: await _mobileSandboxBase(),
      );
      adopt(resolved);
      return;
    }
    locationStore ??= DataLocationStore.portable();
    final resolved = await resolve(
      env: Platform.environment,
      platformKey: platformKey,
      resolvedExecutable: Platform.resolvedExecutable,
      tempDir: Directory.systemTemp.path,
      storedLocation: locationStore?.read(),
    );
    adopt(resolved);
  }

  /// 直接采用一个解析结果（切换目录时也走这里）。
  static void adopt(DataRoot resolved) {
    root = Directory(resolved.path);
    _resolution = resolved;
    _initialized = true;
  }

  /// 迁移到用户选择的目录：先写位置指针再切换，保证重启后还在新位置。
  static Future<void> switchTo(String dataRoot) async {
    final normalized = p.canonicalize(dataRoot);
    await prepare(normalized);
    final store = locationStore ?? DataLocationStore.portable();
    await store.write(normalized);
    locationStore = store;
    adopt(DataRoot(path: normalized, source: DataRootSource.userChosen));
  }

  /// 默认库目录：`<数据目录>/db`（首次启动用）。
  static String get defaultLibraryDir => p.join(root.path, databaseDirName);

  /// 是否已经初始化过（UI 在 init 之前读取路径时要先判断）。
  static bool get isInitialized => _initialized;

  /// 当前库目录。用户可以在设置里换到任意目录（就是一个普通文件夹，里面放 `mdiary.sqlite`）。
  static String get libraryDir =>
      _libraryDir.isEmpty ? defaultLibraryDir : _libraryDir;

  static String _libraryDir = '';

  /// 库列表/当前库的记录文件（放在程序数据目录里，跟着数据目录走）。
  static File get librariesFile => File(p.join(root.path, librariesFileName));

  /// 启动时读回上次选中的库目录；没记录过就用默认 `db/`。
  static void loadLibrary() {
    _libraryDir = '';
    final file = librariesFile;
    if (!file.existsSync()) return;
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map<String, dynamic>) return;
      final current = (decoded['current'] as String?)?.trim() ?? '';
      if (current.isNotEmpty) _libraryDir = p.canonicalize(current);
    } on Object {
      _libraryDir = '';
    }
  }

  /// 最近用过的库目录（最多 8 个），供设置页快速切换。
  ///
  /// 已经被删/移走的目录会被自动过滤掉，避免点进去才报错。
  static List<String> loadRecentLibraries() {
    final file = librariesFile;
    if (!file.existsSync()) return const <String>[];
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map<String, dynamic>) return const <String>[];
      final list = decoded['recent'];
      if (list is! List) return const <String>[];
      return list
          .whereType<String>()
          .where((item) => Directory(item).existsSync())
          .take(8)
          .toList(growable: false);
    } on Object {
      return const <String>[];
    }
  }

  /// 从最近库列表里移除一条记录（目录被删/不再需要时用）。
  static Future<void> removeRecentLibrary(String dirPath) async {
    final recent = loadRecentLibraries()
        .where((item) => !p.equals(item, dirPath))
        .toList(growable: false);
    await _writeLibraries(libraryDir, recent);
  }

  /// 切换库目录并记住（目录不存在时创建）。
  static Future<void> adoptLibrary(String dirPath) async {
    final normalized = p.canonicalize(dirPath);
    Directory(normalized).createSync(recursive: true);
    _libraryDir = normalized;
    final recent = <String>[
      normalized,
      ...loadRecentLibraries().where(
        (item) => !p.equals(item, normalized),
      ),
    ].take(8).toList(growable: false);
    await _writeLibraries(normalized, recent);
  }

  static Future<void> _writeLibraries(
    String current,
    List<String> recent,
  ) async {
    final file = librariesFile;
    file.parent.createSync(recursive: true);
    await file.writeAsString(
      jsonEncode(<String, Object>{'current': current, 'recent': recent}),
      flush: true,
    );
  }

  /// 当前库的备份目录（`<库目录>/backups`）。
  static String backupsDirIn(String dirPath) => p.join(dirPath, 'backups');

  /// 库目录里的数据库文件路径。
  static String libraryDatabaseFileIn(String dirPath) =>
      p.join(dirPath, databaseFileName);

  /// 当前库的数据库文件。
  static String get databaseFile => libraryDatabaseFileIn(libraryDir);

  /// 默认布局下（`<数据目录>/db/mdiary.sqlite`）的路径；迁移/测试用。
  static String databaseFileIn(String rootPath) =>
      p.join(rootPath, databaseDirName, databaseFileName);

  static String get databaseDirectory => libraryDir;

  /// 老版本把 `mdiary.sqlite` 直接放在数据目录根：升级到 `db/` 子目录（幂等）。
  ///
  /// 只在用默认库目录时执行；用户已经指定了自定义库目录就跳过。
  /// 在打开数据库之前调用；WAL/SHM 一起搬，避免丢事务。
  static void migrateLegacyDatabaseLayout() {
    if (_libraryDir.isNotEmpty &&
        !p.equals(p.canonicalize(_libraryDir), p.canonicalize(defaultLibraryDir))) {
      return;
    }
    final target = File(databaseFileIn(root.path));
    if (target.existsSync()) return;
    final legacy = File(p.join(root.path, databaseFileName));
    if (!legacy.existsSync()) return;
    Directory(target.parent.path).createSync(recursive: true);
    for (final suffix in <String>['', '-wal', '-shm']) {
      final file = File('${legacy.path}$suffix');
      if (!file.existsSync()) continue;
      file.renameSync('${target.path}$suffix');
    }
  }

  static String get attachmentsPath => p.join(root.path, 'attachments');

  static Directory get attachmentsDir => Directory(attachmentsPath);

  static String get logsPath => p.join(root.path, 'logs');

  static String get settingsFile => p.join(root.path, 'settings.json');

  /// 按优先级探测可写的数据目录。所有参数显式传入，便于在单测里替换环境。
  ///
  /// - 桌面端：`MDIARY_HOME` → 记忆目录 → exe 旁 `MDiaryData` → 平台数据目录 → 临时目录；
  /// - 移动端（`platformKey` 为 `android`/`ios`）：`MDIARY_HOME` → `sandboxBase/MDiary`
  ///   （来源 [DataRootSource.appSandbox]）→ 临时目录；忽略 [storedLocation] 与
  ///   [resolvedExecutable]（沙箱内固定库，不提供换目录）。
  ///
  /// [prepare] 默认是「建目录 + 写探针文件」，测试可注入抛异常的版本模拟只读目录。
  static Future<DataRoot> resolve({
    required Map<String, String> env,
    required String platformKey,
    required String tempDir,
    String? resolvedExecutable,
    String? storedLocation,
    String? sandboxBase,
    Future<void> Function(String path)? prepare,
  }) async {
    final preparePath = prepare ?? AppPaths.prepare;
    final override = (env['MDIARY_HOME'] ?? '').trim();
    final mobile = platformKey == 'android' || platformKey == 'ios';
    final candidates = <_Candidate>[];

    if (override.isNotEmpty) {
      // 用户显式指定就只认它：不静默换目录，否则数据会跑到意想不到的地方。
      candidates.add(
        _Candidate(p.join(override, dataDirName), DataRootSource.envOverride),
      );
    } else if (mobile) {
      final sandbox = (sandboxBase ?? '').trim();
      if (sandbox.isNotEmpty) {
        candidates.add(
          _Candidate(
            p.join(sandbox, dataDirName),
            DataRootSource.appSandbox,
          ),
        );
      }
      candidates.add(
        _Candidate(p.join(tempDir, dataDirName), DataRootSource.tempFallback),
      );
    } else {
      final remembered = (storedLocation ?? '').trim();
      if (remembered.isNotEmpty) {
        candidates.add(
          _Candidate(p.canonicalize(remembered), DataRootSource.userChosen),
        );
      }
      final exeDir = _exeDirectoryOf(resolvedExecutable);
      if (exeDir != null) {
        candidates.add(
          _Candidate(
            p.join(exeDir, portableDirName),
            DataRootSource.portableDefault,
          ),
        );
      }
      candidates.add(
        _Candidate(
          p.join(_platformBase(env, platformKey), dataDirName),
          DataRootSource.appDataFallback,
        ),
      );
      candidates.add(
        _Candidate(p.join(tempDir, dataDirName), DataRootSource.tempFallback),
      );
    }

    final failures = <String>[];
    for (final candidate in candidates) {
      try {
        await preparePath(candidate.path);
        return DataRoot(
          path: candidate.path,
          source: candidate.source,
          fallbackReason: failures.isEmpty ? null : failures.join('；'),
        );
      } catch (error) {
        failures.add('${candidate.path}（$error）');
      }
    }

    throw DataRootUnavailable(
      '没有可写的数据目录：${failures.join('；')}。'
      '请检查目录权限，或用环境变量 MDIARY_HOME 指定一个可写目录。',
    );
  }

  /// 建目录并真写一次探针文件：只有真能写才算可用。
  static Future<void> prepare(String path) async {
    final dir = Directory(path);
    await dir.create(recursive: true);
    final probe = File(p.join(path, probeFileName));
    await probe.writeAsString('ok', flush: true);
    try {
      await probe.delete();
    } catch (_) {
      // 探针删不掉不影响可用性，只是个残留小文件。
    }
  }

  static String _platformKey() {
    if (Platform.isWindows) return 'windows';
    if (Platform.isMacOS) return 'macos';
    if (Platform.isAndroid) return 'android';
    if (Platform.isIOS) return 'ios';
    return 'linux';
  }

  static String? _exeDirectoryOf(String? resolvedExecutable) {
    if (resolvedExecutable == null || resolvedExecutable.trim().isEmpty) {
      return null;
    }
    final name = p.basenameWithoutExtension(resolvedExecutable).toLowerCase();
    if (_testHosts.contains(name)) return null;
    return p.dirname(resolvedExecutable);
  }

  /// 当前平台的默认应用数据目录（Windows `%APPDATA%\MDiary`、macOS
  /// `~/Library/Application Support/MDiary`、Linux `$XDG_DATA_HOME/MDiary`）。
  ///
  /// 移动端（Android/iOS）的沙箱路径来自 `path_provider`，同步函数拿不到：
  /// 传了 [sandboxBase] 就拼 `<sandboxBase>/MDiary`，否则只返回目录名 `MDiary`
  /// 作为诊断提示（启动失败页用）。
  ///
  /// 只拼路径、不探测不创建：给启动失败诊断页等兜底文案用（[init] 抛错时 [root]
  /// 还没赋值，也能显示出正确的平台路径，不再写死 Windows 的反斜杠路径）。
  static String platformDataDir({
    Map<String, String>? env,
    String? platformKey,
    String? sandboxBase,
  }) {
    final key = platformKey ?? _platformKey();
    if (key == 'android' || key == 'ios') {
      final base = (sandboxBase ?? '').trim();
      return base.isEmpty ? dataDirName : p.join(base, dataDirName);
    }
    return p.join(_platformBase(env ?? Platform.environment, key), dataDirName);
  }

  static String _platformBase(Map<String, String> env, String platformKey) {
    switch (platformKey) {
      case 'windows':
        return env['APPDATA'] ??
            p.join(env['USERPROFILE'] ?? '.', 'AppData', 'Roaming');
      case 'macos':
        return p.join(env['HOME'] ?? '.', 'Library', 'Application Support');
      default:
        final xdg = env['XDG_DATA_HOME'];
        return (xdg != null && xdg.isNotEmpty)
            ? xdg
            : p.join(env['HOME'] ?? '.', '.local', 'share');
    }
  }
}

class _Candidate {
  const _Candidate(this.path, this.source);

  final String path;
  final DataRootSource source;
}
