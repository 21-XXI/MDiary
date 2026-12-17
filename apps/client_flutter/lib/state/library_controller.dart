import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../core/app_logger.dart';
import '../core/app_paths.dart';
import '../data/attachment_repository.dart';
import '../data/attachment_store.dart';
import '../data/data_root_migration.dart';
import '../data/database.dart';
import '../data/entry_repository.dart';

/// 一次「合并库」的统计。
class LibraryMergeResult {
  const LibraryMergeResult({
    required this.added,
    required this.updated,
    required this.attachmentsAdded,
    required this.blobsAdded,
  });

  /// 新加入的日记数。
  final int added;

  /// 因源库更新而覆盖的日记数。
  final int updated;

  /// 新增的附件索引条数（同 sha 共用字节）。
  final int attachmentsAdded;

  /// 新写入的附件字节份数（内容去重后）。
  final int blobsAdded;
}

/// 一次「导入数据库」的结果。
class DatabaseImportResult {
  const DatabaseImportResult({
    required this.source,
    required this.backup,
    required this.entries,
  });

  /// 被导入的库文件路径。
  final String source;

  /// 覆盖前自动备份的旧库路径。
  final String backup;

  /// 导入后库里的日记篇数。
  final int entries;
}

/// 备份列表里的一行（只读元信息，不改备份文件）。
class BackupInfo {
  const BackupInfo({
    required this.path,
    required this.modifiedAt,
    required this.sizeBytes,
    required this.schemaVersion,
    required this.entries,
    required this.isBeforeRestore,
  });

  final String path;
  final DateTime modifiedAt;
  final int sizeBytes;

  /// 备份库的 `user_version`；打不开时为 0。
  final int schemaVersion;

  /// 库里的日记篇数（不含回收站）；打不开时为 -1。
  final int entries;

  /// 是否为「还原前自动备份」（文件名 `mdiary-before-restore-` 前缀）。
  final bool isBeforeRestore;

  String get name => p.basename(path);

  bool get readable => schemaVersion > 0 && entries >= 0;
}

/// 一次「还原备份」的结果。
class BackupRestoreResult {
  const BackupRestoreResult({
    required this.restoredFrom,
    required this.safetyBackup,
    required this.entries,
  });

  /// 被还原的备份文件。
  final String restoredFrom;

  /// 还原前自动另存的当前库。
  final String safetyBackup;

  /// 还原后库里的日记篇数（不含回收站）。
  final int entries;
}

/// 库管理需要的宿主能力（AppState 实现）：落稿、停定时器、关索引、换绑、重启界面态。
abstract class LibraryHost {
  String get dataRootPath;
  AppDatabase get db;
  AttachmentRepository get attachmentRepo;
  EntryRepository get entryRepo;
  AttachmentStore get store;
  Future<void> flushNow({bool forceSnapshot = false, bool snapshot = true});
  void cancelEditTimers();
  void closeRag();
  void rebind(String rootPath, AppDatabase database);
  Future<void> bootstrap();
  Future<void> refresh();

  /// 还原/切库后把最新一篇选中，别让右侧停在空白编辑器。
  Future<void> selectLatest();
}

/// 库管理：切换 / 导入 / 合并 / 备份 / 压缩 / 缓存。独立 ChangeNotifier。
///
/// 数据库连接与界面态复位仍归宿主（AppState）：本控制器编排流程，
/// 通过 [LibraryHost] 回调落稿 / 换绑 / 重启，避免把组装根搬进控制器。
class LibraryController extends ChangeNotifier {
  LibraryController(this.host);

  final LibraryHost host;

  /// 当前库目录（里面放着 `mdiary.sqlite`）。
  String get libraryPath => AppPaths.isInitialized
      ? AppPaths.libraryDir
      : p.join(host.dataRootPath, 'db');

  /// 最近用过的库目录（设置页快速切换）。
  List<String> get recentLibraries => AppPaths.isInitialized
      ? AppPaths.loadRecentLibraries()
      : const <String>[];

  /// 当前库的数据库文件路径（备份/压缩用）。
  String get databaseFilePath => AppPaths.isInitialized
      ? AppPaths.databaseFile
      : DataRootMigration.databaseFileIn(host.dataRootPath);

  /// 当前库的备份目录（`<库目录>/backups`）。
  String get backupDirectory => p.join(p.dirname(databaseFilePath), 'backups');

  /// 手动备份：`VACUUM INTO` 生成一致性快照，保留最近 7 份。返回备份文件路径。
  Future<String> backupDatabase() async {
    final source = File(databaseFilePath);
    if (!source.existsSync()) {
      throw const DataRootMigrationException('当前数据库不是磁盘库，无法备份');
    }
    await host.flushNow();
    final dir = Directory(backupDirectory)..createSync(recursive: true);
    final target = p.join(dir.path, 'mdiary-${_fileTimestamp()}.sqlite');
    host.db.backupTo(target);
    _pruneBackups(dir);
    return target;
  }

  /// 超过 24 小时没有备份就自动备份一份；不需要时返回 null。
  Future<String?> autoBackupIfDue() async {
    final source = File(databaseFilePath);
    if (!source.existsSync()) return null;
    final backups = listBackups();
    if (backups.isNotEmpty &&
        DateTime.now().difference(backups.first.lastModifiedSync()) <
            const Duration(hours: 24)) {
      return null;
    }
    try {
      return await backupDatabase();
    } on Object {
      return null; // 备份失败不能挡住启动
    }
  }

  /// 备份文件，最新的在前。
  List<File> listBackups() {
    final dir = Directory(backupDirectory);
    if (!dir.existsSync()) return const <File>[];
    final files =
        dir
            .listSync(followLinks: false)
            .whereType<File>()
            .where((file) => file.path.endsWith('.sqlite'))
            .toList()
          ..sort(
            (a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()),
          );
    return files;
  }

  void _pruneBackups(Directory dir, {int keep = 7}) {
    final files =
        dir
            .listSync(followLinks: false)
            .whereType<File>()
            .where((file) => file.path.endsWith('.sqlite'))
            .toList()
          ..sort(
            (a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()),
          );
    for (final file in files.skip(keep)) {
      try {
        file.deleteSync();
      } on Object {
        // 删不掉就留着，不影响使用
      }
    }
  }

  /// 备份列表的展示信息（时间倒序）。
  ///
  /// 只读 `user_version` 与篇数，不做完整 `integrity_check`：
  /// 列表要即时刷新，大库上跑一遍完整性检查会明显卡顿。
  List<BackupInfo> listBackupInfos() {
    return <BackupInfo>[
      for (final file in listBackups())
        () {
          final quick = _quickInfo(file.path);
          return BackupInfo(
            path: file.path,
            modifiedAt: file.lastModifiedSync(),
            sizeBytes: file.lengthSync(),
            schemaVersion: quick.$1,
            entries: quick.$2,
            isBeforeRestore: p
                .basename(file.path)
                .startsWith('mdiary-before-restore-'),
          );
        }(),
    ];
  }

  /// 用备份替换当前库。
  ///
  /// 步骤：落稿 → 关索引 → 校验备份 → 把当前库另存为
  /// `mdiary-before-restore-*.sqlite` → 关连接、清 WAL → 覆盖 → 重开并迁移。
  /// 覆盖后任何一步失败，都会用 safety 备份把当前库放回去，再抛错。
  Future<BackupRestoreResult> restoreBackup(String backupPath) async {
    final backup = File(backupPath);
    if (!backup.existsSync()) {
      throw const DataRootMigrationException('找不到这个备份文件');
    }
    if (!p.isWithin(
      p.canonicalize(backupDirectory),
      p.canonicalize(backup.path),
    )) {
      throw const DataRootMigrationException('只能还原 backups 目录里的备份');
    }
    final live = File(databaseFilePath);
    if (p.equals(p.canonicalize(backup.path), p.canonicalize(live.path))) {
      throw const DataRootMigrationException('不能把当前库当成备份来还原');
    }

    final info = AppDatabase.inspect(backup.path);
    if (!info.ok) {
      throw DataRootMigrationException('这份备份不可用：${info.integrity}');
    }
    if (info.version > AppDatabase.schemaVersion) {
      throw DataRootMigrationException(
        '这份备份来自更新的版本（schema v${info.version}），当前程序打不开',
      );
    }

    await host.flushNow(forceSnapshot: true);
    host.cancelEditTimers();
    host.closeRag();

    final dir = Directory(backupDirectory)..createSync(recursive: true);
    final safety = p.join(
      dir.path,
      'mdiary-before-restore-${_fileTimestamp()}.sqlite',
    );
    try {
      host.db.checkpoint();
      host.db.backupTo(safety);
    } on Object catch (error) {
      throw DataRootMigrationException('还原前备份当前库失败，已取消还原：$error');
    }

    host.db.dispose();
    _deleteSidecarFiles(live.path);

    try {
      backup.copySync(live.path);
      // 索引和旧正文强绑定：留着只会检索到已经不存在的段落，删掉让 RAG 重建。
      _clearRagIndex();
      final opened = await _openWithRetry(live.path);
      host.rebind(host.dataRootPath, opened);
      await host.store.backfillFromFiles();
      await host.bootstrap();
      await host.selectLatest();
      // 这里不裁剪：安全副本和刚用过的那份都别在还原瞬间被删，等下次备份时再按 7 份收敛。
      notifyListeners();
      return BackupRestoreResult(
        restoredFrom: backup.path,
        safetyBackup: safety,
        entries: _countEntries(live.path),
      );
    } catch (error, stack) {
      AppLogger(resolveLogFile(host.dataRootPath))
          .log('Library', '还原备份失败（备份：${backup.path}）：$error', stack);
      // 把还原前的库放回去，至少不能停在「库是坏的」状态。
      try {
        _deleteSidecarFiles(live.path);
        File(safety).copySync(live.path);
        final reopened = await _openWithRetry(live.path);
        host.rebind(host.dataRootPath, reopened);
        await host.bootstrap();
      } on Object {
        // 回滚也失败：错误信息里带上 safety 路径，用户还能手工救。
      }
      throw DataRootMigrationException('还原失败，已回到还原前的库（安全副本：$safety）：$error');
    }
  }

  /// 删掉 `-wal` / `-shm`：换库文件时旧 WAL 还会被回放，盖掉刚还原的内容。
  void _deleteSidecarFiles(String databasePath) {
    for (final suffix in const <String>['-wal', '-shm']) {
      final file = File('$databasePath$suffix');
      if (!file.existsSync()) continue;
      try {
        file.deleteSync();
      } on Object {
        // 删不掉交给 SQLite 自己处理
      }
    }
  }

  /// 删除 RAG 索引；`rag/reports/` 与 `soul.md` 是生成物，保留。
  void _clearRagIndex() {
    final ragDir = Directory(p.join(libraryPath, 'rag'));
    if (!ragDir.existsSync()) return;
    for (final name in const <String>[
      'index.sqlite',
      'index.sqlite-wal',
      'index.sqlite-shm',
    ]) {
      final file = File(p.join(ragDir.path, name));
      if (!file.existsSync()) continue;
      try {
        file.deleteSync();
      } on Object {
        // 删不掉时下次全量重建会覆盖内容
      }
    }
  }

  int _countEntries(String databasePath) {
    Database? handle;
    try {
      handle = sqlite3.open(databasePath, mode: OpenMode.readOnly);
      final row = handle.select(
        'SELECT COUNT(*) AS c FROM entries WHERE deleted_at IS NULL',
      );
      return (row.first['c'] as int?) ?? 0;
    } on Object {
      return -1;
    } finally {
      handle?.dispose();
    }
  }

  /// 轻量读取备份元信息：版本 + 篇数，不跑完整性检查。
  (int, int) _quickInfo(String databasePath) {
    Database? handle;
    try {
      handle = sqlite3.open(databasePath, mode: OpenMode.readOnly);
      final version =
          (handle.select('PRAGMA user_version').first['user_version']
              as int?) ??
          0;
      final row = handle.select(
        'SELECT COUNT(*) AS c FROM entries WHERE deleted_at IS NULL',
      );
      return (version, (row.first['c'] as int?) ?? 0);
    } on Object {
      return (0, -1);
    } finally {
      handle?.dispose();
    }
  }

  /// 压缩数据库，返回（压缩前, 压缩后）字节数。
  Future<(int, int)> compactDatabase() async {
    final file = File(databaseFilePath);
    if (!file.existsSync()) {
      throw const DataRootMigrationException('当前数据库不是磁盘库，无法压缩');
    }
    await host.flushNow();
    // 先合并 WAL，否则量到的主库文件大小是"假小"
    host.db.checkpoint();
    final before = file.lengthSync();
    host.db.compact();
    final after = file.lengthSync();
    notifyListeners();
    return (before, after);
  }

  /// 附件缓存占用的字节数。
  Future<int> attachmentCacheBytes() => host.store.cacheBytes();

  /// 清空附件缓存（字节在库里，下次预览/打开会自动重建），返回释放的字节数。
  Future<int> clearAttachmentCache() async {
    final freed = await host.store.clearCache();
    notifyListeners();
    return freed;
  }

  static String _fileTimestamp() {
    final now = DateTime.now();
    String two(int value) => value.toString().padLeft(2, '0');
    return '${now.year}${two(now.month)}${two(now.day)}'
        '-${two(now.hour)}${two(now.minute)}${two(now.second)}'
        '-${now.millisecond.toString().padLeft(3, '0')}';
  }

  /// 切换库：目录里已有 `mdiary.sqlite` 就用它，没有就新建一个空库。
  Future<void> switchLibrary(String dirPath) async {
    final oldDir = AppPaths.libraryDir;
    final normalized = p.canonicalize(dirPath);
    if (p.equals(normalized, p.canonicalize(oldDir))) {
      throw const DataRootMigrationException('这已经是当前库');
    }
    void logFailure(Object error, [StackTrace? stack]) {
      AppLogger(resolveLogFile(host.dataRootPath))
          .log('Library', '切换库失败（目标：$normalized）：$error', stack);
    }

    final target = File(AppPaths.libraryDatabaseFileIn(normalized));
    if (target.existsSync()) {
      final info = AppDatabase.inspect(target.path);
      if (!info.ok) {
        final message = '这个库不可用（$normalized）：${info.integrity}';
        logFailure(message);
        throw DataRootMigrationException(message);
      }
      if (info.version > AppDatabase.schemaVersion) {
        final message = '这个库来自更新的版本（$normalized，schema v${info.version}）';
        logFailure(message);
        throw DataRootMigrationException(message);
      }
    }
    try {
      Directory(normalized).createSync(recursive: true);
    } on Object catch (error) {
      final message = '目标目录不可写或不可创建（$normalized）：$error';
      logFailure(message);
      throw DataRootMigrationException(message);
    }

    // 预检可写性：别等拆掉当前连接才发现目标建不了文件
    // （沙箱只读目录、权限不足、同步盘占位等都会在这里提前报清楚）。
    final probe = File(p.join(normalized, '.mdiary-write-probe'));
    try {
      probe.writeAsBytesSync(const <int>[0], flush: true);
      probe.deleteSync();
    } on Object catch (error) {
      final message = '目标目录不可写（$normalized）：$error';
      logFailure(message);
      throw DataRootMigrationException(message);
    }

    await host.flushNow();
    host.cancelEditTimers();
    // 索引服务持有旧库仓储的引用：不关掉的话，切换后仍读旧索引、
    // 甚至碰已 dispose 的连接。置空后由 rag getter 按新库懒重建。
    host.closeRag();
    host.db.checkpoint();
    host.db.dispose();

    AppDatabase? opened;
    try {
      opened = await _openWithRetry(target.path);
      await AppPaths.adoptLibrary(normalized);
      host.rebind(host.dataRootPath, opened);
      opened = null;
      await host.store.backfillFromFiles();
      await host.bootstrap();
    } catch (error, stack) {
      opened?.dispose();
      // 切换失败必须留现场：目标路径 + 堆栈，否则只有一条横幅无从排查。
      logFailure(error, stack);
      try {
        await AppPaths.adoptLibrary(oldDir);
      } on Object {
        // 记不住也没关系，至少把数据连接切回去
      }
      host.rebind(
        host.dataRootPath,
        AppDatabase.open(AppPaths.libraryDatabaseFileIn(oldDir)),
      );
      await host.bootstrap();
      throw DataRootMigrationException('切换库失败（目标：$normalized），已回到原来的库：$error');
    }
  }

  /// 瞬时锁（杀毒/索引器独占扫描新文件等）会造成 CANTOPEN/BUSY：短重试。
  /// 持续性权限问题已被切换前的可写性预检挡下，不会走到这里空转。
  static Future<AppDatabase> _openWithRetry(String path) async {
    Object? last;
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        return AppDatabase.open(path);
      } on SqliteException catch (error) {
        last = error;
        if (error.resultCode != 14 && error.resultCode != 5) rethrow;
        await Future<void>.delayed(Duration(milliseconds: 250 * (attempt + 1)));
      }
    }
    throw last!;
  }

  /// 把一个外部 `.sqlite` 作为新库导入：复制到 `<数据目录>/libraries/<名字>/` 并切换过去。
  /// 返回新库目录。
  Future<String> importDatabaseAsLibrary(
    String sqlitePath, {
    String? folderName,
  }) async {
    final source = File(sqlitePath);
    if (!source.existsSync()) {
      throw const DataRootMigrationException('找不到数据库文件');
    }
    final info = AppDatabase.inspect(source.path);
    if (!info.ok) {
      throw DataRootMigrationException('这不是可用的 SQLite 数据库：${info.integrity}');
    }
    if (info.version > AppDatabase.schemaVersion) {
      throw DataRootMigrationException('这个库来自更新的版本（schema v${info.version}）');
    }

    final rawName = (folderName ?? p.basenameWithoutExtension(source.path))
        .trim();
    final base = safeFolderName(rawName.isEmpty ? '导入的库' : rawName);
    final parent = p.join(AppPaths.root.path, 'libraries');
    Directory(parent).createSync(recursive: true);
    final dir = uniqueDirectory(parent, base);
    Directory(dir).createSync(recursive: true);
    source.copySync(AppPaths.libraryDatabaseFileIn(dir));
    await switchLibrary(dir);
    return dir;
  }

  /// 把另一个库合并进当前库：按 id 去重，同 id 保留 `updated_at` 较新的；
  /// 附件按 sha256 去重（字节只存一份），标签按名字合并。
  Future<LibraryMergeResult> mergeLibrary(String sqlitePath) async {
    final source = File(
      File(sqlitePath).existsSync()
          ? sqlitePath
          : p.join(sqlitePath, AppPaths.databaseFileName),
    );
    if (!source.existsSync()) {
      throw const DataRootMigrationException('找不到要合并的库');
    }
    if (p.equals(
      p.canonicalize(source.path),
      p.canonicalize(AppPaths.databaseFile),
    )) {
      throw const DataRootMigrationException('不能把库和自己合并');
    }
    final info = AppDatabase.inspect(source.path);
    if (!info.ok) {
      throw DataRootMigrationException('要合并的库不可用：${info.integrity}');
    }
    if (info.version > AppDatabase.schemaVersion) {
      throw DataRootMigrationException('要合并的库来自更新的版本（schema v${info.version}）');
    }

    final db = host.db;
    final blobsBefore = host.attachmentRepo.blobCount();
    final escaped = source.path.replaceAll("'", "''");
    var added = 0;
    var updated = 0;
    var attachmentsAdded = 0;
    db.raw.execute("ATTACH DATABASE '$escaped' AS src");
    try {
      db.raw.execute('BEGIN');
      // 附件字节：按 sha 去重
      db.raw.execute(
        'INSERT OR IGNORE INTO attachment_blobs (sha256, size, bytes) '
        'SELECT sha256, size, bytes FROM src.attachment_blobs',
      );
      // 新条目
      db.raw.execute(
        'INSERT INTO entries '
        '(id, title, body_md, entry_date, created_at, updated_at, rev, pinned, device_id, deleted_at) '
        'SELECT id, title, body_md, entry_date, created_at, updated_at, rev, pinned, device_id, deleted_at '
        'FROM src.entries WHERE id NOT IN (SELECT id FROM entries)',
      );
      added = db.raw.updatedRows;
      // 同 id 且源库更新 -> 覆盖
      db.raw.execute(
        'UPDATE entries SET '
        'title = (SELECT s.title FROM src.entries s WHERE s.id = entries.id), '
        'body_md = (SELECT s.body_md FROM src.entries s WHERE s.id = entries.id), '
        'entry_date = (SELECT s.entry_date FROM src.entries s WHERE s.id = entries.id), '
        'updated_at = (SELECT s.updated_at FROM src.entries s WHERE s.id = entries.id), '
        'rev = (SELECT s.rev FROM src.entries s WHERE s.id = entries.id), '
        'pinned = (SELECT s.pinned FROM src.entries s WHERE s.id = entries.id), '
        'device_id = (SELECT s.device_id FROM src.entries s WHERE s.id = entries.id), '
        'deleted_at = (SELECT s.deleted_at FROM src.entries s WHERE s.id = entries.id) '
        'WHERE id IN (SELECT s.id FROM src.entries s WHERE s.updated_at > entries.updated_at)',
      );
      updated = db.raw.updatedRows;
      // 附件索引：同 (entry_id, sha) 不重复插
      db.raw.execute(
        'INSERT INTO attachments (id, entry_id, sha256, filename, mime, size_bytes, created_at) '
        'SELECT s.id, s.entry_id, s.sha256, s.filename, s.mime, s.size_bytes, s.created_at '
        'FROM src.attachments s '
        'WHERE EXISTS (SELECT 1 FROM entries e WHERE e.id = s.entry_id) '
        'AND NOT EXISTS (SELECT 1 FROM attachments a '
        'WHERE a.entry_id = s.entry_id AND a.sha256 = s.sha256)',
      );
      attachmentsAdded = db.raw.updatedRows;
      // 标签：按名字合并，再把 entry_tags 映射到本库的 tag id
      db.raw.execute(
        'INSERT OR IGNORE INTO tags (id, name) SELECT id, name FROM src.tags',
      );
      db.raw.execute(
        'INSERT OR IGNORE INTO entry_tags (entry_id, tag_id) '
        'SELECT et.entry_id, '
        '(SELECT t2.id FROM tags t2 WHERE t2.name = '
        '(SELECT st.name FROM src.tags st WHERE st.id = et.tag_id)) '
        'FROM src.entry_tags et '
        'WHERE EXISTS (SELECT 1 FROM entries e WHERE e.id = et.entry_id) '
        'AND (SELECT st.name FROM src.tags st WHERE st.id = et.tag_id) IS NOT NULL',
      );
      db.raw.execute('COMMIT');
    } catch (error) {
      db.raw.execute('ROLLBACK');
      rethrow;
    } finally {
      db.raw.execute('DETACH DATABASE src');
    }

    await host.store.backfillFromFiles();
    // 合并是裸 SQL 写入，索引跟不上，直接整体重建一次。
    host.entryRepo.searchIndex.rebuildAll();
    await host.refresh();
    return LibraryMergeResult(
      added: added,
      updated: updated,
      attachmentsAdded: attachmentsAdded,
      blobsAdded: host.attachmentRepo.blobCount() - blobsBefore,
    );
  }

  /// 用一个数据库文件覆盖当前库（先校验、先备份，失败自动回滚）。
  ///
  /// 只替换 `db/mdiary.sqlite`；如果被导入库的旁边还有 `attachments/`（老版本把附件
  /// 放在磁盘上），会先把它复制进当前缓存目录，再回填进数据库。
  Future<DatabaseImportResult> importDatabase(String sourcePath) async {
    final source = File(sourcePath);
    if (!source.existsSync()) {
      throw const DataRootMigrationException('找不到数据库文件');
    }
    final live = File(DataRootMigration.databaseFileIn(host.dataRootPath));
    if (p.equals(p.canonicalize(source.path), p.canonicalize(live.path))) {
      throw const DataRootMigrationException('这就是当前正在使用的数据库');
    }

    final info = AppDatabase.inspect(source.path);
    if (!info.ok) {
      throw DataRootMigrationException('这不是可用的 SQLite 数据库：${info.integrity}');
    }
    if (info.version > AppDatabase.schemaVersion) {
      throw DataRootMigrationException(
        '这个库来自更新的版本（schema v${info.version}），'
        '当前程序最高支持 v${AppDatabase.schemaVersion}',
      );
    }

    await host.flushNow();
    host.cancelEditTimers();
    host.db.checkpoint();
    host.db.dispose();

    Directory(live.parent.path).createSync(recursive: true);
    final stamp = DateTime.now()
        .toIso8601String()
        .replaceAll(RegExp(r'[-:]'), '')
        .split('.')
        .first;
    final backup = File('${live.path}.bak-$stamp');
    if (live.existsSync()) live.copySync(backup.path);

    void removeSidecars() {
      for (final suffix in <String>['-wal', '-shm']) {
        final file = File('${live.path}$suffix');
        if (file.existsSync()) file.deleteSync();
      }
    }

    AppDatabase? opened;
    try {
      removeSidecars();
      source.copySync(live.path);
      opened = AppDatabase.open(live.path);
      host.rebind(host.dataRootPath, opened);
      opened = null;
      await _importSiblingAttachments(source);
      await host.store.backfillFromFiles();
      await host.bootstrap();
      return DatabaseImportResult(
        source: source.path,
        backup: backup.path,
        entries:
            host.db.raw
                    .select(
                      'SELECT COUNT(*) AS c FROM entries WHERE deleted_at IS NULL',
                    )
                    .first['c']
                as int,
      );
    } catch (error) {
      opened?.dispose();
      // 回滚：把备份覆盖回去，重新打开旧库
      try {
        removeSidecars();
        if (backup.existsSync()) backup.copySync(live.path);
      } on Object {
        // 备份都写不回去时也没别的办法了，下面会用现有文件尽量恢复
      }
      host.rebind(host.dataRootPath, AppDatabase.open(live.path));
      await host.bootstrap();
      throw DataRootMigrationException('导入失败，已恢复原来的数据库：$error');
    }
  }

  /// 老版本把附件放在库旁边的 `attachments/`：复制进当前缓存目录，稍后回填进库。
  Future<void> _importSiblingAttachments(File sourceDb) async {
    final candidates = <Directory>[
      Directory(p.join(sourceDb.parent.path, 'attachments')),
      Directory(p.join(sourceDb.parent.parent.path, 'attachments')),
    ];
    final target = host.store.directory;
    await target.create(recursive: true);
    for (final dir in candidates) {
      if (!dir.existsSync()) continue;
      await for (final entity in dir.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is! File) continue;
        final relative = p.relative(entity.path, from: dir.path);
        final out = File(p.join(target.path, relative));
        if (out.existsSync()) continue;
        await out.parent.create(recursive: true);
        await entity.copy(out.path);
      }
    }
  }

  static String safeFolderName(String name) => name
      .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim()
      .replaceAll(RegExp(r'[. ]+$'), '');

  static String uniqueDirectory(String parent, String base) {
    var candidate = p.join(parent, base);
    if (!Directory(candidate).existsSync()) return candidate;
    for (var index = 2; index < 1000; index++) {
      candidate = p.join(parent, '$base ($index)');
      if (!Directory(candidate).existsSync()) return candidate;
    }
    return p.join(parent, '$base-${DateTime.now().millisecondsSinceEpoch}');
  }
}
