import 'package:sqlite3/sqlite3.dart';

import '../core/ids.dart';
import 'database.dart';
import 'models.dart';
import 'search_index.dart';

/// 条目仓储：唯一写入路径（UI 不直接写 SQL）。
class EntryRepository {
  EntryRepository(this._db) : searchIndex = SearchIndex(_db);

  final AppDatabase _db;

  /// 全文检索索引：写入时同步维护，查询时走它（不可用时退回 LIKE）。
  final SearchIndex searchIndex;

  Database get _raw => _db.raw;

  /// 列表查询。[deleted] 为 true 时查回收站。
  ///
  /// 筛选维度：关键词（FTS/LIKE）、标签、日期范围（含首尾两天，按 entry_date）、
  /// 只看置顶、只看有附件、只看有子笔记。
  List<Entry> query({
    String keyword = '',
    bool deleted = false,
    String? tag,
    bool byDeletedAt = true,
    DateTime? dateFrom,
    DateTime? dateTo,
    bool pinnedOnly = false,
    bool withAttachments = false,
    bool withNotes = false,
  }) {
    final kw = keyword.trim();
    // 搜索优先走 FTS5（相关度排序）；索引不可用、没有可用词元、或一条没命中时
    // 退回 LIKE —— 后者兜住"只输标点/下划线"这类字面查询，行为与升级前一致。
    // 只取前 5000 条命中：正常日记量级下等于"全命中"，同时挡住病态查询把
    // 几十万个 id 塞进 IN 子句。列表仍按相关度排序，多出来的结果本来也翻不到。
    final ranked = kw.isEmpty ? null : searchIndex.searchIds(kw, limit: 5000);
    final List<String>? rankedIds = (ranked != null && ranked.isNotEmpty)
        ? ranked
        : null;

    final sql = StringBuffer('SELECT * FROM entries WHERE ');
    sql.write(deleted ? 'deleted_at IS NOT NULL' : 'deleted_at IS NULL');
    final params = <Object?>[];
    if (tag != null && tag.isNotEmpty) {
      sql.write(
        ' AND id IN (SELECT et.entry_id FROM entry_tags et'
        ' JOIN tags tg ON tg.id = et.tag_id WHERE tg.name = ?)',
      );
      params.add(tag);
    }
    if (dateFrom != null) {
      final start = DateTime(dateFrom.year, dateFrom.month, dateFrom.day);
      sql.write(' AND entry_date >= ?');
      params.add(start.millisecondsSinceEpoch);
    }
    if (dateTo != null) {
      // 含 dateTo 当天：用「次日零点之前」表达上界。
      final end = DateTime(dateTo.year, dateTo.month, dateTo.day + 1);
      sql.write(' AND entry_date < ?');
      params.add(end.millisecondsSinceEpoch);
    }
    if (pinnedOnly) {
      sql.write(' AND pinned = 1');
    }
    if (withAttachments) {
      sql.write(' AND id IN (SELECT DISTINCT entry_id FROM attachments)');
    }
    if (withNotes) {
      sql.write(
        ' AND id IN (SELECT DISTINCT entry_id FROM attachments'
        " WHERE mime = 'text/x-mdiary-note' OR lower(filename) LIKE '%.md')",
      );
    }
    if (kw.isNotEmpty) {
      if (rankedIds != null) {
        sql.write(
          ' AND id IN (${List<String>.filled(rankedIds.length, '?').join(',')})',
        );
        params.addAll(rankedIds);
      } else {
        final pattern = '%${_escapeLike(kw)}%';
        sql.write(
          " AND (title LIKE ? ESCAPE '\\' OR body_md LIKE ? ESCAPE '\\'"
          ' OR id IN (SELECT et.entry_id FROM entry_tags et'
          " JOIN tags t ON t.id = et.tag_id WHERE t.name LIKE ? ESCAPE '\\'))",
        );
        params
          ..add(pattern)
          ..add(pattern)
          ..add(pattern);
      }
    }
    if (rankedIds != null) {
      // FTS 命中按相关度排；同一条目不会重复出现，直接取回后按 rank 重排。
      final rows = _raw.select(sql.toString(), params);
      final order = <String, int>{
        for (var i = 0; i < rankedIds.length; i++) rankedIds[i]: i,
      };
      final entries = rows
          .map((row) => Entry.fromMap(Map<String, Object?>.from(row)))
          .toList();
      entries.sort(
        (a, b) => (order[a.id] ?? 1 << 30).compareTo(order[b.id] ?? 1 << 30),
      );
      return entries;
    }
    if (deleted) {
      sql.write(
        byDeletedAt
            ? ' ORDER BY deleted_at DESC'
            : ' ORDER BY entry_date DESC, deleted_at DESC',
      );
    } else {
      sql.write(' ORDER BY pinned DESC, entry_date DESC, updated_at DESC');
    }
    final rows = _raw.select(sql.toString(), params);
    return rows
        .map((row) => Entry.fromMap(Map<String, Object?>.from(row)))
        .toList();
  }

  Entry? findById(String id) {
    final rows = _raw.select('SELECT * FROM entries WHERE id = ?', <Object?>[
      id,
    ]);
    if (rows.isEmpty) return null;
    return Entry.fromMap(Map<String, Object?>.from(rows.first));
  }

  Entry create({
    required String deviceId,
    DateTime? date,
    String title = '',
    String body = '',
  }) {
    final now = DateTime.now();
    final base = date ?? now;
    final entry = Entry(
      id: newId(),
      title: title,
      bodyMd: body,
      entryDate: DateTime(base.year, base.month, base.day),
      createdAt: now,
      updatedAt: now,
      rev: 1,
      pinned: false,
      deviceId: deviceId,
    );
    _raw.execute(
      'INSERT INTO entries (id, title, body_md, entry_date, created_at, updated_at, rev, pinned, device_id) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
      <Object?>[
        entry.id,
        entry.title,
        entry.bodyMd,
        entry.entryDate.millisecondsSinceEpoch,
        entry.createdAt.millisecondsSinceEpoch,
        entry.updatedAt.millisecondsSinceEpoch,
        entry.rev,
        0,
        entry.deviceId,
      ],
    );
    searchIndex.indexEntry(entry.id);
    return entry;
  }

  /// 保存正文与标题；返回写入后的条目。
  Entry saveContent(String id, {String? title, String? body}) {
    final current = findById(id);
    if (current == null) {
      throw StateError('条目不存在: $id');
    }
    final nextTitle = title ?? current.title;
    final nextBody = body ?? current.bodyMd;
    if (nextTitle == current.title && nextBody == current.bodyMd) {
      return current;
    }
    final updatedAt = DateTime.now();
    _raw.execute(
      'UPDATE entries SET title = ?, body_md = ?, updated_at = ?, rev = rev + 1 WHERE id = ?',
      <Object?>[nextTitle, nextBody, updatedAt.millisecondsSinceEpoch, id],
    );
    searchIndex.indexEntry(id);
    return current.copyWith(
      title: nextTitle,
      bodyMd: nextBody,
      updatedAt: updatedAt,
      rev: current.rev + 1,
    );
  }

  void setPinned(String id, bool pinned) {
    _raw.execute(
      'UPDATE entries SET pinned = ?, updated_at = ? WHERE id = ?',
      <Object?>[pinned ? 1 : 0, DateTime.now().millisecondsSinceEpoch, id],
    );
  }

  void softDelete(String id) {
    _raw.execute(
      'UPDATE entries SET deleted_at = ?, updated_at = ? WHERE id = ?',
      <Object?>[
        DateTime.now().millisecondsSinceEpoch,
        DateTime.now().millisecondsSinceEpoch,
        id,
      ],
    );
  }

  void restore(String id) {
    _raw.execute('UPDATE entries SET deleted_at = NULL WHERE id = ?', <Object?>[
      id,
    ]);
  }

  /// 物理删除（回收站彻底删除时调用）。
  void purge(String id) {
    _raw.execute('DELETE FROM entries WHERE id = ?', <Object?>[id]);
    searchIndex.removeEntry(id);
  }

  /// 导入去重：同一天 + 完全相同的正文视为同一条。
  bool existsSameContent(String bodyMd, DateTime entryDate) {
    final day = DateTime(entryDate.year, entryDate.month, entryDate.day);
    final rows = _raw.select(
      'SELECT id FROM entries WHERE body_md = ? AND entry_date = ? LIMIT 1',
      <Object?>[bodyMd, day.millisecondsSinceEpoch],
    );
    return rows.isNotEmpty;
  }

  int count({bool deleted = false}) {
    final rows = _raw.select(
      deleted
          ? 'SELECT COUNT(*) AS c FROM entries WHERE deleted_at IS NOT NULL'
          : 'SELECT COUNT(*) AS c FROM entries WHERE deleted_at IS NULL',
    );
    return (rows.first['c'] as int?) ?? 0;
  }

  /// 某一天最近更新的一篇（日历点选时用：那天已有日记就打开它）。
  Entry? findLatestOn(DateTime day) {
    final start = DateTime(day.year, day.month, day.day);
    final rows = _raw.select(
      'SELECT * FROM entries WHERE deleted_at IS NULL AND entry_date = ? '
      'ORDER BY updated_at DESC LIMIT 1',
      <Object?>[start.millisecondsSinceEpoch],
    );
    if (rows.isEmpty) return null;
    return Entry.fromMap(Map<String, Object?>.from(rows.first));
  }

  /// 有日记的日期集合（日历上的小圆点）。
  Set<DateTime> datesWithEntries() {
    final rows = _raw.select(
      'SELECT DISTINCT entry_date FROM entries WHERE deleted_at IS NULL',
    );
    return rows
        .map(
          (row) =>
              DateTime.fromMillisecondsSinceEpoch(row['entry_date'] as int),
        )
        .map((date) => DateTime(date.year, date.month, date.day))
        .toSet();
  }

  static String _escapeLike(String input) => input
      .replaceAll('\\', '\\\\')
      .replaceAll('%', '\\%')
      .replaceAll('_', '\\_');
}
