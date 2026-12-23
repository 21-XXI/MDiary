import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import 'agent/headless.dart';
import 'app.dart';
import 'core/app_logger.dart';
import 'core/app_paths.dart';
import 'core/platform_keys.dart';
import 'core/secret_store.dart';
import 'data/attachment_repository.dart';
import 'data/attachment_store.dart';
import 'data/database.dart';
import 'data/entry_repository.dart';
import 'data/markdown_io.dart';
import 'data/meta_repository.dart';
import 'data/tag_repository.dart';
import 'modules/builtin.dart';
import 'rag/daily_job.dart';
import 'rag/rag_settings.dart';
import 'state/app_state.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  registerBuiltinModules();
  final headless = HeadlessRequest.parse(args);
  AppLogger? logger;
  try {
    await AppPaths.init();
    // 读回上次选中的库目录（默认 `<数据目录>/db`）。
    AppPaths.loadLibrary();
    logger = AppLogger(resolveLogFile(AppPaths.root.path))..install();
    final resolution = AppPaths.resolution;
    if (resolution != null && resolution.isFallback) {
      // 数据目录被换过位置，日志里必须留痕，否则用户会以为日记丢了。
      logger.log(
        'Startup',
        '默认数据目录不可写，本次改用 ${resolution.path}\n'
        '原因：${resolution.fallbackReason}',
      );
    }

    // 数据库放在 `<数据目录>/db/`；老版本在根目录的库先搬进来（幂等）。
    AppPaths.migrateLegacyDatabaseLayout();
    Directory(AppPaths.databaseDirectory).createSync(recursive: true);

    // 平台安全存储（API Key）：先于 AppState 装载，unprotect 同步读缓存。
    await SecretStore.init();
    if (!SecretStore.isSecure) {
      logger.log('Startup', '系统安全存储不可用：本次会话的 API Key 仅存内存，重启需重填');
    }
    final db = AppDatabase.openDefault();
    final entryRepo = EntryRepository(db);
    final attachmentRepo = AttachmentRepository(db);
    final store = AttachmentStore(
      AppPaths.attachmentsDir,
      blobs: attachmentRepo,
      maxFileBytes:
          RagSettingsStore().load().attachmentMaxMb * 1024 * 1024,
    );
    await store.directory.create(recursive: true);
    // 老版本把附件放在磁盘上：第一次用 v2 打开时搬进数据库（幂等）。
    final migratedBlobs = await store.backfillFromFiles();
    if (migratedBlobs > 0) {
      logger.log('Startup', '已把 $migratedBlobs 份磁盘附件迁移进数据库');
    }

    final metaRepo = MetaRepository(db);
    final tagRepo = TagRepository(db);

    final state = AppState(
      db: db,
      entryRepo: entryRepo,
      attachmentRepo: attachmentRepo,
      metaRepo: metaRepo,
      store: store,
      markdownIo: MarkdownIo(
        entries: entryRepo,
        attachments: attachmentRepo,
        store: store,
        tags: tagRepo,
      ),
      tagRepository: tagRepo,
      dataRootPath: AppPaths.root.path,
      dataRootNotice: AppPaths.fallbackReason,
    );
    await state.bootstrap();
    // headless：`mdiary.exe --run-command app_daily --json`，不开窗口直接跑软件命令。
    if (headless != null) {
      await _runHeadless(state, headless);
      return;
    }
    // 每天第一次启动时留一份一致性快照（失败不挡启动）。
    final autoBackup = await state.autoBackupIfDue();
    if (autoBackup != null) {
      logger.log('Startup', '已自动备份数据库：$autoBackup');
    }
    final app = MDiaryApp(state: state);
    if (isMobilePlatform()) {
      // 移动端无桌面拖拽：不包 DropTarget，拖拽导入由后续分享接收替代（§11.4）。
      runApp(app);
    } else {
      runApp(
        // 拖拽导入：资源管理器 -> 窗口，文件挂到当前日记上。
        // desktop_drop 覆盖 Windows/macOS/Linux 三桌面端。
        DropTarget(
          onDragDone: (detail) async {
            final paths = detail.files
                .map((file) => file.path)
                .where((path) => path.isNotEmpty)
                .toList(growable: false);
            if (paths.isEmpty) return;
            final attached = await state.attachDroppedFiles(paths);
            state.notifyUser(
              attached == 0 ? '没有可用的文件（超限或被占用）' : '已把 $attached 个文件加到当前日记',
            );
          },
          child: app,
        ),
      );
    }

    // v2.0.4：每天第一次启动时后台做「增量索引 + 摘要」；本地模型不可用就跳过。
    // 移动端隐藏 RAG/蒸馏/日报/档案（§11.3），不启后台任务。
    if (!isMobilePlatform()) {
      unawaited(
        Future<void>(() async {
          await Future<void>.delayed(const Duration(seconds: 5));
          try {
            final summarizer = state.ragSummarizer;
            final job = DailySemanticJob(
              rag: state.rag.database,
              entries: entryRepo,
              tags: tagRepo,
              summarizer: summarizer,
            );
            await runDailyInBackground(
              job: job,
              reindex: state.rag.reindex,
              summarizer: summarizer,
              log: (message) => logger?.log('RAG', message),
            );

            // v2.0.5：补齐日报（空日也写，不依赖模型）。
            final reportRun = await state.reportJob.runIfDue();
            logger?.log('RAG', reportRun.toString());
            for (final error in reportRun.errors.take(3)) {
              logger?.log('RAG', '  日报失败：$error');
            }

            // v2.0.6：到期时更新灵魂档案（模型不可用则写统计版）。
            final soulRun = await state.soulJob.runIfDue();
            logger?.log('RAG', soulRun.toString());
          } on Object catch (error, stack) {
            logger?.log('RAG', error, stack);
          }
        }),
      );
    }
  } catch (error, stack) {
    // 启动阶段的异常也要落盘，否则用户只能看到「打不开」
    final fallback = logger ?? AppLogger(resolveLogFile(''));
    fallback.log('Startup', error, stack);
    fallback.install();
    runApp(_StartupFailureApp(message: '$error', details: '$stack'));
  }
}

/// 跑一条软件命令，把结果写到 `<数据目录>/agent/cmd-<时间戳>.json` 后退出。
/// Windows 的 GUI 子系统没有稳定 stdout，所以文件是主通道、控制台尽力而为。
Future<void> _runHeadless(AppState state, HeadlessRequest request) async {
  final startedAt = DateTime.now();
  Map<String, Object?> payload;
  var code = 0;
  try {
    final result = await state.runAppCommand(request.name, request.args);
    payload = <String, Object?>{
      ...result.toJson(),
      'elapsed_ms': DateTime.now().difference(startedAt).inMilliseconds,
      'data_root': AppPaths.root.path,
      'at': startedAt.toIso8601String(),
    };
    if (!result.ok) code = 1;
  } on Object catch (error) {
    payload = <String, Object?>{
      'command': request.name,
      'ok': false,
      'summary': '$error',
      'data_root': AppPaths.root.path,
      'at': startedAt.toIso8601String(),
    };
    code = 1;
  }
  var written = '';
  try {
    final dir = Directory(p.join(AppPaths.root.path, 'agent'))
      ..createSync(recursive: true);
    final file = File(
      p.join(dir.path, 'cmd-${startedAt.millisecondsSinceEpoch}.json'),
    );
    file.writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert(payload),
      flush: true,
    );
    written = file.path;
    // 只保留最近 50 份命令输出，防止 agent/ 目录无限增长。
    final cmds = dir
        .listSync()
        .whereType<File>()
        .where((f) {
          final name = p.basename(f.path);
          return name.startsWith('cmd-') && name.endsWith('.json');
        })
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    if (cmds.length > 50) {
      for (final old in cmds.take(cmds.length - 50)) {
        try {
          old.deleteSync();
        } on Object {
          // 被占用就跳过，不影响本次命令。
        }
      }
    }
  } on Object catch (error) {
    payload['write_error'] = '$error';
  }
  final text = const JsonEncoder.withIndent('  ').convert(payload);
  try {
    stdout.writeln(text);
  } on Object {
    // 无控制台时忽略。
  }
  final logger = AppLogger(resolveLogFile(''));
  logger.log(
    'Agent',
    'headless ${request.name} ok=${payload['ok']} => $written',
  );
  state.dispose();
  exit(code);
}

/// 启动失败时也要有窗口，告诉用户数据目录在哪、怎么救。
class _StartupFailureApp extends StatelessWidget {
  const _StartupFailureApp({required this.message, required this.details});

  final String message;
  final String details;

  @override
  Widget build(BuildContext context) {
    final mobile = isMobilePlatform();
    final exeDir = AppPaths.exeDirectory;
    final dataPath = mobile
        ? (AppPaths.isInitialized
              ? AppPaths.root.path
              : AppPaths.platformDataDir())
        : exeDir != null
        ? p.join(exeDir, AppPaths.portableDirName)
        : AppPaths.platformDataDir();
    final logPath = AppPaths.isInitialized
        ? p.join(AppPaths.root.path, 'logs', 'error.log')
        : p.join(dataPath, 'logs', 'error.log');
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorSchemeSeed: const Color(0xFF4C6A92),
        useMaterial3: true,
      ),
      home: Scaffold(
        body: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              const Text(
                'MDiary 启动失败',
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 12),
              SelectableText('原因：$message'),
              const SizedBox(height: 8),
              SelectableText('数据目录：$dataPath'),
              const SizedBox(height: 8),
              SelectableText('错误日志：$logPath'),
              const SizedBox(height: 12),
              if (mobile)
                const Text('可尝试：杀掉应用后重新打开；若仍失败，请检查设备存储空间或在系统设置中清除应用数据后重试。')
              else
                const Text('可尝试：确认该目录可写、数据库文件未被其他程序占用（例如同时开了两个实例），再重新启动。'),
              if (!mobile) ...<Widget>[
                const SizedBox(height: 8),
                const Text('若所在环境不允许写该目录（沙箱、漫游配置异常等），可设置环境变量 MDIARY_HOME 指向任意可写目录后重启。'),
              ],
              const SizedBox(height: 16),
              const Text(
                '技术详情：',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 4),
              Expanded(
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF2F2F2),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: SingleChildScrollView(
                    child: SelectableText(
                      details,
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
