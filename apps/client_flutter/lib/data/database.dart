import 'package:sqlite3/sqlite3.dart';

import '../core/app_paths.dart';

/// 极薄的 SQLite 封装：负责连接、PRAGMA 与版本迁移。
///
/// 不使用 ORM/代码生成：schema 很小且固定，手写 SQL 只需一个文件，
/// 也避免了 build_runner 代码生成在 CI/首编时的额外失败面。
class AppDatabase {
  AppDatabase(this.raw);
  final Database raw;

  static const int schemaVersion = 6;

  factory AppDatabase.open(String path) {
    final db = AppDatabase(sqlite3.open(path));
    db._applyPragmas();
    db._backupBeforeMigration(path);
    db._migrate();
    return db;
  }

  /// 单元测试用：内存库。
  factory AppDatabase.inMemory() {
    final db = AppDatabase(sqlite3.openInMemory());
    db._applyPragmas();
    db._migrate();
    return db;
  }

  factory AppDatabase.openDefault() => AppDatabase.open(AppPaths.databaseFile);

  /// 只读探测一个库文件：判断它是不是可用、schema 版本、有多少篇日记。
  /// 用于「导入数据库」时先校验，避免把坏文件/新版本文件覆盖到正在用的库上。
  static DatabaseInfo inspect(String path) {
    Database? handle;
    try {
      handle = sqlite3.open(path, mode: OpenMode.readOnly);
      final integrityRow = handle.select('PRAGMA integrity_check');
      final integrity = integrityRow.isEmpty
          ? 'unknown'
          : '${integrityRow.first.values.first}';
      final version =
          (handle.select('PRAGMA user_version').first['user_version']
              as int?) ??
          0;
      var entries = 0;
      try {
        entries =
            (handle.select('SELECT COUNT(*) AS c FROM entries').first['c']
                as int?) ??
            0;
      } on Object {
        entries = -1;
      }
      return DatabaseInfo(
        path: path,
        ok: integrity == 'ok',
        version: version,
        entries: entries,
        integrity: integrity,
      );
    } on Object catch (error) {
      return DatabaseInfo(
        path: path,
        ok: false,
        version: 0,
        entries: -1,
        integrity: '$error',
      );
    } finally {
      handle?.dispose();
    }
  }

  void _applyPragmas() {
    raw.execute('PRAGMA journal_mode = WAL');
    raw.execute('PRAGMA synchronous = NORMAL');
    raw.execute('PRAGMA foreign_keys = ON');
  }

  void _migrate() {
    final current =
        raw.select('PRAGMA user_version').first['user_version'] as int;
    if (current >= schemaVersion) return;
    raw.execute('BEGIN');
    try {
      if (current < 1) _createV1();
      if (current < 2) _createV2();
      if (current < 3) _createV3();
      if (current < 4) _createV4();
      if (current < 5) _createV5();
      if (current < 6) _createV6();
      raw.execute('PRAGMA user_version = $schemaVersion');
      raw.execute('COMMIT');
    } catch (error) {
      raw.execute('ROLLBACK');
      rethrow;
    }
  }

  /// 升级 schema 前先落一份一致性快照（`VACUUM INTO`，含 WAL 里的内容）。
  ///
  /// 只在「库里已有旧版本数据」时触发；备份失败直接抛错 —— 宁可打不开，
  /// 也不要让用户的数据在没有备份的情况下被迁移写坏。
  void _backupBeforeMigration(String path) {
    final current =
        raw.select('PRAGMA user_version').first['user_version'] as int;
    if (current >= schemaVersion) return;
    // 全新空库（没有 entries 表）没什么可备份的，跳过。
    final hasSchema = raw
        .select(
          "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'entries'",
        )
        .isNotEmpty;
    if (!hasSchema) return;
    final backup = '$path.v$current.bak';
    try {
      raw.execute("VACUUM INTO '${backup.replaceAll("'", "''")}'");
    } catch (error) {
      throw StateError('迁移前备份失败（$backup）：$error');
    }
  }

  void _createV1() {
    raw.execute('''
      CREATE TABLE IF NOT EXISTS entries (
        id         TEXT PRIMARY KEY,
        title      TEXT NOT NULL DEFAULT '',
        body_md    TEXT NOT NULL DEFAULT '',
        entry_date INTEGER NOT NULL,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        rev        INTEGER NOT NULL DEFAULT 1,
        deleted_at INTEGER,
        pinned     INTEGER NOT NULL DEFAULT 0,
        device_id  TEXT NOT NULL DEFAULT ''
      )
    ''');
    raw.execute(
      'CREATE INDEX IF NOT EXISTS idx_entries_date ON entries(entry_date DESC)',
    );
    raw.execute(
      'CREATE INDEX IF NOT EXISTS idx_entries_deleted ON entries(deleted_at)',
    );

    raw.execute('''
      CREATE TABLE IF NOT EXISTS attachments (
        id         TEXT PRIMARY KEY,
        entry_id   TEXT NOT NULL REFERENCES entries(id) ON DELETE CASCADE,
        sha256     TEXT NOT NULL,
        filename   TEXT NOT NULL,
        mime       TEXT NOT NULL,
        size_bytes INTEGER NOT NULL,
        created_at INTEGER NOT NULL
      )
    ''');
    raw.execute(
      'CREATE INDEX IF NOT EXISTS idx_attachments_entry ON attachments(entry_id)',
    );
    raw.execute(
      'CREATE INDEX IF NOT EXISTS idx_attachments_sha ON attachments(sha256)',
    );

    raw.execute('''
      CREATE TABLE IF NOT EXISTS tags (
        id   TEXT PRIMARY KEY,
        name TEXT NOT NULL UNIQUE
      )
    ''');
    raw.execute('''
      CREATE TABLE IF NOT EXISTS entry_tags (
        entry_id TEXT NOT NULL REFERENCES entries(id) ON DELETE CASCADE,
        tag_id   TEXT NOT NULL REFERENCES tags(id) ON DELETE CASCADE,
        PRIMARY KEY (entry_id, tag_id)
      )
    ''');
    raw.execute('''
      CREATE TABLE IF NOT EXISTS app_meta (
        key   TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');
  }

  /// v2：附件二进制进库。单独一张 `attachment_blobs`（按 sha256 主键）而不是
  /// 在 `attachments` 上加列：同一个附件被多篇日记索引时只存一份字节。
  void _createV2() {
    raw.execute('''
      CREATE TABLE IF NOT EXISTS attachment_blobs (
        sha256 TEXT PRIMARY KEY,
        size   INTEGER NOT NULL,
        bytes  BLOB NOT NULL
      )
    ''');
  }

  /// v3：大附件分块字节（1MB/行），流式入库/重建缓存时内存恒定；
  /// 小附件仍走 v2 的 `attachment_blobs.bytes` 单行。
  void _createV3() {
    raw.execute('''
      CREATE TABLE IF NOT EXISTS attachment_blob_chunks (
        sha256 TEXT NOT NULL,
        idx    INTEGER NOT NULL,
        bytes  BLOB NOT NULL,
        PRIMARY KEY (sha256, idx)
      )
    ''');
  }

  /// v4：单篇历史快照。正文快照与子笔记快照同表，用 `kind` 区分；
  /// 只存内容、不改 entries 的 rev，恢复由 AppState 负责。
  ///
  /// `entry_id` 带级联删除：回收站彻底删除一篇时，它的历史一起走，
  /// 不会留下还能被恢复、但日记已经不存在的孤儿版本。
  void _createV4() {
    raw.execute('''
      CREATE TABLE IF NOT EXISTS entry_revisions (
        id         TEXT PRIMARY KEY,
        entry_id   TEXT NOT NULL REFERENCES entries(id) ON DELETE CASCADE,
        kind       TEXT NOT NULL,
        target     TEXT NOT NULL DEFAULT '',
        title      TEXT NOT NULL DEFAULT '',
        body_md    TEXT NOT NULL DEFAULT '',
        tags       TEXT NOT NULL DEFAULT '',
        pinned     INTEGER NOT NULL DEFAULT 0,
        chars      INTEGER NOT NULL DEFAULT 0,
        reason     TEXT NOT NULL DEFAULT 'auto',
        content_hash TEXT NOT NULL DEFAULT '',
        created_at INTEGER NOT NULL
      )
    ''');
    raw.execute(
      'CREATE INDEX IF NOT EXISTS idx_revisions_target '
      'ON entry_revisions(entry_id, kind, target, created_at DESC)',
    );
  }

  /// v5：全文检索索引（FTS5）。
  ///
  /// 存的是**二元切分后的词元**而不是原文：SQLite 没有中文分词器，切分在 Dart
  /// 侧做（`lib/core/bigram.dart`），这里只负责存与查。`entry_id` 不参与倒排，
  /// 只用来回查出条目 id、再做 bm25 排序。
  ///
  /// 建不出来（编译期没带 FTS5）不阻断启动：搜索会退回 LIKE。
  void _createV5() {
    try {
      raw.execute('''
        CREATE VIRTUAL TABLE IF NOT EXISTS entry_fts USING fts5(
          entry_id UNINDEXED,
          title,
          body,
          tags,
          tokenize = 'unicode61 remove_diacritics 0'
        )
      ''');
    } on Object {
      // 没有 FTS5：留给 SearchIndex 判定为不可用。
    }
  }

  /// v6：附件组（复用标签语义）——`[[组:名]]` 在正文里引用一组附件，
  /// 点击弹列表选文件打开。逗号分隔，空串表示未分组。
  void _createV6() {
    raw.execute(
      "ALTER TABLE attachments ADD COLUMN tags TEXT NOT NULL DEFAULT ''",
    );
  }

  /// 关闭前把 WAL 合并回主库：迁移/备份时只需要复制一个 `mdiary.sqlite`。
  void checkpoint() {
    raw.execute('PRAGMA wal_checkpoint(TRUNCATE)');
  }

  /// 生成一份一致性快照（`VACUUM INTO`，包含 WAL 里已提交但未合并的内容）。
  void backupTo(String targetPath) {
    final escaped = targetPath.replaceAll("'", "''");
    raw.execute("VACUUM INTO '$escaped'");
  }

  /// 压缩数据库：删掉大量日记/附件后回收文件空间（`VACUUM`）。
  ///
  /// 需要独占：调用前不要有未提交事务或打开的结果集。
  void compact() {
    raw.execute('PRAGMA wal_checkpoint(TRUNCATE)');
    raw.execute('VACUUM');
  }

  void dispose() => raw.dispose();
}

/// 一份数据库文件的探测结果（见 [AppDatabase.inspect]）。
class DatabaseInfo {
  const DatabaseInfo({
    required this.path,
    required this.ok,
    required this.version,
    required this.entries,
    required this.integrity,
  });

  final String path;
  final bool ok;

  /// `PRAGMA user_version`；0 表示空库或不是本程序的库。
  final int version;

  /// 能读到 entries 表时是篇数，读不到是 -1。
  final int entries;

  /// `PRAGMA integrity_check` 的结果（正常是 `ok`）。
  final String integrity;
}
