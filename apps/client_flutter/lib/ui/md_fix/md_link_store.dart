import 'package:sqlite3/sqlite3.dart';

import 'md_links.dart';

/// `note_link` 表的读写（库级 wiki 链接索引）。
///
/// 设计取舍：
/// - **不动 `user_version`**：`ensureSchema()` 全是 `CREATE TABLE IF NOT EXISTS`，
///   老库新库都能直接跑，不需要写迁移分支，也不会触发迁移前备份/回滚逻辑；
/// - **调用时机由宿主决定**：保存日记后 `reindexEntry`，子笔记保存后 `reindexNote`；
///   首次启用时跑一次 `reindexAll`；
/// - 表可以随时删掉重建（`DROP TABLE note_link` + `reindexAll`），不承载真源数据。
///
/// 表结构：
/// ```sql
/// note_link(
///   id INTEGER PRIMARY KEY,
///   src_entry_id TEXT NOT NULL,   -- 引用方的日记
///   src_kind TEXT NOT NULL,       -- 'body' 主笔记正文 / 'note' 子笔记
///   src_ref TEXT,                 -- 子笔记时为附件 sha256 / id；主笔记为 NULL
///   target_slug TEXT NOT NULL,
///   target_heading TEXT,
///   link_kind TEXT NOT NULL,      -- wiki / embed / note
///   ordinal INTEGER NOT NULL,
///   excerpt TEXT
/// )
/// ```
class MdLinkStore {
  MdLinkStore(this._db);

  final Database _db;

  static const String createTable = '''
CREATE TABLE IF NOT EXISTS note_link (
  id INTEGER PRIMARY KEY,
  src_entry_id TEXT NOT NULL,
  src_kind TEXT NOT NULL,
  src_ref TEXT,
  target_slug TEXT NOT NULL,
  target_heading TEXT,
  link_kind TEXT NOT NULL,
  ordinal INTEGER NOT NULL,
  excerpt TEXT
)''';

  static const List<String> createIndexes = <String>[
    'CREATE INDEX IF NOT EXISTS note_link_target ON note_link(target_slug)',
    'CREATE INDEX IF NOT EXISTS note_link_src ON note_link(src_entry_id, src_kind, src_ref)',
  ];

  /// 幂等建表：可在启动时无条件调用。
  void ensureSchema() {
    _db.execute(createTable);
    for (final statement in createIndexes) {
      _db.execute(statement);
    }
  }

  /// 主笔记正文重新索引（先删后插，同一事务）。
  void reindexEntry({required String entryId, required String body}) {
    ensureSchema();
    _db.execute('BEGIN');
    try {
      _db.execute(
        "DELETE FROM note_link WHERE src_entry_id = ? AND src_kind = 'body'",
        <Object?>[entryId],
      );
      _insert(entryId: entryId, kind: 'body', ref: null, body: body);
      _db.execute('COMMIT');
    } catch (error) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  /// 子笔记（附件里的 .md）重新索引。
  void reindexNote({
    required String entryId,
    required String noteRef,
    required String body,
  }) {
    ensureSchema();
    _db.execute('BEGIN');
    try {
      _db.execute(
        "DELETE FROM note_link WHERE src_entry_id = ? AND src_kind = 'note' AND src_ref = ?",
        <Object?>[entryId, noteRef],
      );
      _insert(entryId: entryId, kind: 'note', ref: noteRef, body: body);
      _db.execute('COMMIT');
    } catch (error) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  /// 全量重建（首次启用 / 修索引）。传入所有日记正文与所有子笔记。
  void reindexAll({
    required Iterable<({String entryId, String body})> entries,
    Iterable<({String entryId, String noteRef, String body})> notes =
        const <({String entryId, String noteRef, String body})>[],
  }) {
    ensureSchema();
    _db.execute('BEGIN');
    try {
      _db.execute('DELETE FROM note_link');
      for (final entry in entries) {
        _insert(entryId: entry.entryId, kind: 'body', ref: null, body: entry.body);
      }
      for (final note in notes) {
        _insert(
          entryId: note.entryId,
          kind: 'note',
          ref: note.noteRef,
          body: note.body,
        );
      }
      _db.execute('COMMIT');
    } catch (error) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  void _insert({
    required String entryId,
    required String kind,
    required String? ref,
    required String body,
  }) {
    final statement = _db.prepare(
      'INSERT INTO note_link '
      '(src_entry_id, src_kind, src_ref, target_slug, target_heading, link_kind, ordinal, excerpt) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
    );
    try {
      for (final link in extractMdLinks(body)) {
        if (link.isInternal) continue;
        statement.execute(<Object?>[
          entryId,
          kind,
          ref,
          link.target,
          link.heading,
          link.kind.name,
          link.ordinal,
          link.excerpt,
        ]);
      }
    } finally {
      statement.dispose();
    }
  }

  /// 谁引用了 [slug]：按引用方日记聚合（同一篇多处引用只回一行，带条数）。
  List<MdBacklinkRow> backlinksOf(String slug, {String? excludeEntryId}) {
    ensureSchema();
    final rows = _db.select(
      '''
SELECT l.src_entry_id, l.src_kind, l.src_ref,
       COUNT(*) AS hits,
       MIN(l.excerpt) AS excerpt,
       MAX(l.target_heading) AS heading,
       COALESCE(e.title, '') AS title,
       COALESCE(e.entry_date, 0) AS entry_date,
       COALESCE(a.filename, '') AS filename
FROM note_link l
LEFT JOIN entries e ON e.id = l.src_entry_id
LEFT JOIN attachments a ON a.entry_id = l.src_entry_id AND a.sha256 = l.src_ref
WHERE l.target_slug = ?
GROUP BY l.src_entry_id, l.src_kind, l.src_ref
ORDER BY entry_date DESC
''',
      <Object?>[normalizeSlug(slug)],
    );
    return <MdBacklinkRow>[
      for (final row in rows)
        if ((row['src_entry_id'] as String?) != excludeEntryId)
          MdBacklinkRow(
            entryId: (row['src_entry_id'] as String?) ?? '',
            entryTitle: (row['title'] as String?) ?? '',
            entryDate: (row['entry_date'] as int?) ?? 0,
            fromNote: (row['src_kind'] as String?) == 'note',
            noteFilename: (row['filename'] as String?) ?? '',
            heading: row['heading'] as String?,
            excerpt: (row['excerpt'] as String?) ?? '',
            hits: (row['hits'] as int?) ?? 0,
          ),
    ];
  }

  /// 某篇日记（含它的子笔记）往外指的链接，用于「出链」列表。
  List<MdLinkRef> outgoingOf(String entryId) {
    ensureSchema();
    final rows = _db.select(
      'SELECT target_slug, target_heading, link_kind, ordinal, excerpt '
      'FROM note_link WHERE src_entry_id = ? ORDER BY ordinal',
      <Object?>[entryId],
    );
    return <MdLinkRef>[
      for (final row in rows)
        MdLinkRef(
          kind: MdLinkKind.values.firstWhere(
            (value) => value.name == (row['link_kind'] as String?),
            orElse: () => MdLinkKind.wiki,
          ),
          target: (row['target_slug'] as String?) ?? '',
          heading: row['target_heading'] as String?,
          ordinal: (row['ordinal'] as int?) ?? 0,
          excerpt: (row['excerpt'] as String?) ?? '',
        ),
    ];
  }

  /// slug → 目标（子笔记优先，其次日记标题）。
  MdSlugTarget? resolveSlug(String slug) {
    ensureSchema();
    final normalized = normalizeSlug(slug);
    final notes = _db.select(
      "SELECT id, entry_id, filename FROM attachments WHERE lower(filename) LIKE '%.md'",
    );
    for (final row in notes) {
      final filename = (row['filename'] as String?) ?? '';
      if (noteSlugOf(filename) != normalized) continue;
      return MdSlugTarget(
        entryId: (row['entry_id'] as String?) ?? '',
        attachmentId: (row['id'] as String?) ?? '',
        title: filename,
        isNote: true,
      );
    }
    final entries = _db.select('SELECT id, title FROM entries');
    for (final row in entries) {
      final title = (row['title'] as String?) ?? '';
      if (normalizeSlug(title) != normalized) continue;
      return MdSlugTarget(
        entryId: (row['id'] as String?) ?? '',
        title: title,
        isNote: false,
      );
    }
    return null;
  }

  /// 改名后把索引里的目标一起改（正文改写用 [rewriteMdSlugRefs]）。
  int renameSlug(String oldSlug, String newSlug) {
    ensureSchema();
    _db.execute(
      'UPDATE note_link SET target_slug = ? WHERE target_slug = ?',
      <Object?>[normalizeSlug(newSlug), normalizeSlug(oldSlug)],
    );
    return _db.updatedRows;
  }

  /// 删除日记时清掉它作为引用方的行（附件 sha 指向它的那些会被外键/回收逻辑另行处理）。
  void deleteEntry(String entryId) {
    ensureSchema();
    _db.execute('DELETE FROM note_link WHERE src_entry_id = ?', <Object?>[entryId]);
  }

  /// 引用某 slug 的日记 id 集合（改名重接线的批处理入口）。
  Set<String> referrerEntryIds(String slug) {
    ensureSchema();
    final rows = _db.select(
      'SELECT DISTINCT src_entry_id FROM note_link WHERE target_slug = ?',
      <Object?>[normalizeSlug(slug)],
    );
    return <String>{
      for (final row in rows) (row['src_entry_id'] as String?) ?? '',
    }..remove('');
  }

  /// 断链清单：目标在库里找不到的 slug（Obsidian 里显示为「待创建」）。
  List<String> brokenSlugs() {
    ensureSchema();
    final rows = _db.select(
      'SELECT DISTINCT target_slug FROM note_link ORDER BY target_slug',
    );
    final broken = <String>[];
    for (final row in rows) {
      final slug = (row['target_slug'] as String?) ?? '';
      if (slug.isEmpty) continue;
      if (resolveSlug(slug) == null) broken.add(slug);
    }
    return broken;
  }
}

/// 反链面板的一行。
class MdBacklinkRow {
  const MdBacklinkRow({
    required this.entryId,
    required this.entryTitle,
    required this.entryDate,
    required this.fromNote,
    required this.noteFilename,
    required this.excerpt,
    required this.hits,
    this.heading,
  });

  final String entryId;
  final String entryTitle;
  final int entryDate;

  /// 引用来自子笔记（true）还是主笔记正文（false）。
  final bool fromNote;
  final String noteFilename;
  final String? heading;
  final String excerpt;
  final int hits;

  String get label => fromNote
      ? (noteFilename.isEmpty ? '子笔记' : noteFilename)
      : (entryTitle.isEmpty ? '未命名日记' : entryTitle);
}

/// slug 解析结果。
class MdSlugTarget {
  const MdSlugTarget({
    required this.entryId,
    required this.title,
    required this.isNote,
    this.attachmentId,
  });

  final String entryId;
  final String title;
  final bool isNote;
  final String? attachmentId;
}
