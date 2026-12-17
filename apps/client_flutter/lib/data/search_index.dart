import 'dart:convert' show utf8;
import 'dart:typed_data' show BytesBuilder;

import 'package:sqlite3/sqlite3.dart';

import '../core/bigram.dart';
import 'database.dart';

/// 全文检索索引（FTS5 + 二元切分）的维护与查询。
///
/// 设计要点：
/// - 索引内容是"切分后的词元串"（见 `core/bigram.dart`），不是原文；
/// - 写入入口统一走 [indexEntry]，由 `EntryRepository` / `TagRepository` 在改动
///   同一事务内调用，避免列表与检索不一致；
/// - 索引坏了可以自愈：[ensureFresh] 比较行数，不一致就整体重建；
///   迁移、导入旧库、还原备份之后都会命中这条路径。
class SearchIndex {
  SearchIndex(this._db);

  final AppDatabase _db;

  Database get _raw => _db.raw;

  /// 索引分代：v2 起把当天子笔记正文也并进 body 列。
  /// 旧库升级后索引行数不变、光比行数发现不了，所以用 app_meta 记一版分代，
  /// 升级后首启整体重建一次。
  static const String _ftsGenerationKey = 'entry_fts_generation';
  static const String _ftsGeneration = '2';

  /// 单篇子笔记进索引的字节上限，与 `AttachmentRepository.readBlob` 对齐。
  static const int _noteByteLimit = 32 * 1024 * 1024;

  bool _ready = false;

  /// FTS5 是否可用（编译期没带 FTS5 时为 false，搜索退回 LIKE）。
  bool get ready => _ready;

  /// 建表并探测可用性；可重复调用。
  void ensureSchema() {
    if (_ready) return;
    try {
      _raw.execute('''
        CREATE VIRTUAL TABLE IF NOT EXISTS entry_fts USING fts5(
          entry_id UNINDEXED,
          title,
          body,
          tags,
          tokenize = 'unicode61 remove_diacritics 0'
        )
      ''');
      _ready = true;
    } on Object {
      _ready = false;
    }
  }

  /// 单篇重建：先删后插，幂等。
  void indexEntry(String id) {
    ensureSchema();
    if (!_ready) return;
    final rows = _raw.select(
      'SELECT title, body_md FROM entries WHERE id = ?',
      <Object?>[id],
    );
    _raw.execute('DELETE FROM entry_fts WHERE entry_id = ?', <Object?>[id]);
    if (rows.isEmpty) return;
    final row = rows.first;
    final tags = _raw
        .select(
          'SELECT t.name FROM tags t JOIN entry_tags et ON et.tag_id = t.id '
          'WHERE et.entry_id = ?',
          <Object?>[id],
        )
        .map((tagRow) => tagRow['name'] as String)
        .join(' ');
    _raw.execute(
      'INSERT INTO entry_fts (entry_id, title, body, tags) VALUES (?, ?, ?, ?)',
      <Object?>[
        id,
        bigramIndexText(row['title'] as String? ?? ''),
        bigramIndexText(
          '${row['body_md'] as String? ?? ''}\n${_noteBodiesOf(id)}',
        ),
        bigramIndexText(tags),
      ],
    );
  }

  /// 当天子笔记（`text/x-mdiary-note` / `.md` 附件）的纯文本，按附件顺序拼接。
  String _noteBodiesOf(String entryId, [Map<String, String>? shaCache]) {
    final rows = _raw.select(
      'SELECT sha256, filename, mime FROM attachments WHERE entry_id = ? '
      'ORDER BY created_at, id',
      <Object?>[entryId],
    );
    if (rows.isEmpty) return '';
    final out = <String>[];
    for (final row in rows) {
      final filename = row['filename'] as String? ?? '';
      final mime = row['mime'] as String? ?? '';
      if (!_isNoteAttachment(mime, filename)) continue;
      final sha = row['sha256'] as String? ?? '';
      final text = shaCache != null
          ? shaCache.putIfAbsent(sha, () => _blobText(sha))
          : _blobText(sha);
      if (text.isNotEmpty) out.add(text);
    }
    return out.join('\n');
  }

  static bool _isNoteAttachment(String mime, String filename) {
    if (mime == 'text/x-mdiary-note') return true;
    final lower = filename.toLowerCase();
    return lower.endsWith('.md');
  }

  /// 按 sha 读出附件字节并解码成文本；大附件可能分块存在 `attachment_blob_chunks`。
  String _blobText(String sha) {
    if (sha.isEmpty) return '';
    List<int>? bytes;
    final blob = _raw.select(
      'SELECT bytes FROM attachment_blobs WHERE sha256 = ?',
      <Object?>[sha],
    );
    if (blob.isNotEmpty) {
      bytes = blob.first['bytes'] as List<int>?;
    } else {
      final builder = BytesBuilder(copy: false);
      for (final chunk in _raw.select(
        'SELECT bytes FROM attachment_blob_chunks WHERE sha256 = ? ORDER BY idx',
        <Object?>[sha],
      )) {
        final part = chunk['bytes'] as List<int>?;
        if (part != null) builder.add(part);
      }
      if (builder.isEmpty) return '';
      bytes = builder.takeBytes();
    }
    if (bytes == null || bytes.isEmpty) return '';
    final capped = bytes.length > _noteByteLimit
        ? bytes.sublist(0, _noteByteLimit)
        : bytes;
    return utf8.decode(capped, allowMalformed: true);
  }

  void removeEntry(String id) {
    ensureSchema();
    if (!_ready) return;
    _raw.execute('DELETE FROM entry_fts WHERE entry_id = ?', <Object?>[id]);
  }

  /// 全量重建。整库量级下也只是一次顺序扫表 + 批量插入。
  void rebuildAll() {
    ensureSchema();
    if (!_ready) return;
    _raw.execute('DELETE FROM entry_fts');
    final rows = _raw.select('SELECT id, title, body_md FROM entries');
    if (rows.isEmpty) return;
    final tagsByEntry = <String, String>{};
    for (final tagRow in _raw.select(
      'SELECT et.entry_id AS entry_id, t.name AS name FROM entry_tags et '
      'JOIN tags t ON t.id = et.tag_id',
    )) {
      final entryId = tagRow['entry_id'] as String;
      final name = tagRow['name'] as String;
      tagsByEntry[entryId] = tagsByEntry.containsKey(entryId)
          ? '${tagsByEntry[entryId]} $name'
          : name;
    }
    _raw.execute('BEGIN');
    try {
      final noteCache = <String, String>{};
      final statement = _raw.prepare(
        'INSERT INTO entry_fts (entry_id, title, body, tags) VALUES (?, ?, ?, ?)',
      );
      try {
        for (final row in rows) {
          final id = row['id'] as String;
          statement.execute(<Object?>[
            id,
            bigramIndexText(row['title'] as String? ?? ''),
            bigramIndexText(
              '${row['body_md'] as String? ?? ''}\n'
              '${_noteBodiesOf(id, noteCache)}',
            ),
            bigramIndexText(tagsByEntry[id] ?? ''),
          ]);
        }
      } finally {
        statement.dispose();
      }
      _raw.execute('COMMIT');
    } on Object {
      _raw.execute('ROLLBACK');
      rethrow;
    }
  }

  /// 索引行数与条目数不一致、或还是旧分代索引时整体重建
  /// （迁移、导入旧库、还原备份、升级到含子笔记索引后的自愈路径）。
  void ensureFresh() {
    ensureSchema();
    if (!_ready) return;
    final entries =
        (_raw.select('SELECT COUNT(*) AS c FROM entries').first['c'] as int?) ??
        0;
    final indexed =
        (_raw.select('SELECT COUNT(*) AS c FROM entry_fts').first['c']
            as int?) ??
        0;
    final genRows = _raw.select(
      'SELECT value FROM app_meta WHERE key = ?',
      <Object?>[_ftsGenerationKey],
    );
    final gen = genRows.isEmpty ? '' : genRows.first['value'] as String? ?? '';
    if (entries != indexed || gen != _ftsGeneration) {
      rebuildAll();
      _raw.execute(
        'INSERT INTO app_meta (key, value) VALUES (?, ?) '
        'ON CONFLICT(key) DO UPDATE SET value = excluded.value',
        <Object?>[_ftsGenerationKey, _ftsGeneration],
      );
    }
  }

  /// 按相关度（bm25）+ 时间返回命中的条目 id。
  ///
  /// 没有可用词元（空查询、全标点）时返回 null，让调用方决定是否退回 LIKE。
  List<String>? searchIds(String query, {int limit = 500}) {
    ensureSchema();
    if (!_ready) return null;
    final match = buildFtsMatchExpression(query);
    if (match == null) return null;
    // 置顶的日记仍然优先（和列表排序保持一致），组内按 bm25 相关度，
// 同分再按日期新的在前。bm25 越小越相关。
    // 回收站过滤交给调用方的 SQL（同一个索引既要服务正常列表，也要服务回收站搜索）。
    final rows = _raw.select(
      'SELECT f.entry_id AS id FROM entry_fts f '
      'JOIN entries e ON e.id = f.entry_id '
      'WHERE entry_fts MATCH ? '
      'ORDER BY e.pinned DESC, bm25(entry_fts), e.entry_date DESC LIMIT ?',
      <Object?>[match, limit],
    );
    return rows.map((row) => row['id'] as String).toList(growable: false);
  }
}
