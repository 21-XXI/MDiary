import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:sqlite3/sqlite3.dart';

import '../core/formatters.dart';
import '../core/ids.dart';
import 'database.dart';
import 'models.dart';

/// 历史快照仓储：按「目标」分组（主笔记 / 某条子笔记）存正文与元数据。
///
/// 写入策略（时间桶、去重）在 AppState 里，这里只负责存、取、按保留策略裁剪。
class RevisionRepository {
  RevisionRepository(this._db);

  final AppDatabase _db;

  Database get _raw => _db.raw;

  /// 默认每篇保留的最近版本数。
  static const int keepRecent = 30;

  /// 远期「每天一版」保留的天数。
  static const int dailyKeepDays = 90;

  /// 内容指纹：标题 + 正文 + 标签 + 置顶。只用于「和上一版比是否变了」。
  static String hashOf({
    required String title,
    required String body,
    required List<String> tags,
    required bool pinned,
  }) {
    final payload = '$title\u0000$body\u0000${tags.join(',')}\u0000${pinned ? 1 : 0}';
    return sha256.convert(utf8.encode(payload)).toString();
  }

  /// 写一版。内容去重由调用方判断（这里只管落库）。
  EntryRevision insert({
    required String entryId,
    required String kind,
    String target = '',
    required String title,
    required String body,
    required List<String> tags,
    required bool pinned,
    required String reason,
    DateTime? at,
  }) {
    final createdAt = at ?? DateTime.now();
    final id = newId();
    final chars = countCharacters(body);
    final hash = hashOf(
      title: title,
      body: body,
      tags: tags,
      pinned: pinned,
    );
    _raw.execute(
      'INSERT INTO entry_revisions '
      '(id, entry_id, kind, target, title, body_md, tags, pinned, chars, reason, content_hash, created_at) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      <Object?>[
        id,
        entryId,
        kind,
        target,
        title,
        body,
        tags.join(','),
        pinned ? 1 : 0,
        chars,
        reason,
        hash,
        createdAt.millisecondsSinceEpoch,
      ],
    );
    return EntryRevision(
      id: id,
      entryId: entryId,
      kind: kind,
      target: target,
      title: title,
      tags: List<String>.unmodifiable(tags),
      pinned: pinned,
      chars: chars,
      reason: reason,
      createdAt: createdAt,
      contentHash: hash,
      body: body,
    );
  }

  /// 某个目标的历史（新 → 旧），不带正文。
  List<EntryRevision> list(
    String entryId, {
    String kind = EntryRevision.kindEntry,
    String target = '',
    int limit = 200,
  }) {
    final rows = _raw.select(
      'SELECT id, entry_id, kind, target, title, tags, pinned, chars, reason, content_hash, created_at '
      'FROM entry_revisions '
      'WHERE entry_id = ? AND kind = ? AND target = ? '
      'ORDER BY created_at DESC, rowid DESC LIMIT ?',
      <Object?>[entryId, kind, target, limit],
    );
    return rows
        .map((row) => EntryRevision.fromMap(Map<String, Object?>.from(row)))
        .toList();
  }

  /// 最近一版（用于去重和时间桶判断）。
  EntryRevision? latest(
    String entryId, {
    String kind = EntryRevision.kindEntry,
    String target = '',
  }) {
    final rows = _raw.select(
      'SELECT id, entry_id, kind, target, title, tags, pinned, chars, reason, content_hash, created_at '
      'FROM entry_revisions '
      'WHERE entry_id = ? AND kind = ? AND target = ? '
      'ORDER BY created_at DESC, rowid DESC LIMIT 1',
      <Object?>[entryId, kind, target],
    );
    if (rows.isEmpty) return null;
    return EntryRevision.fromMap(Map<String, Object?>.from(rows.first));
  }

  EntryRevision? byId(String id) {
    final rows = _raw.select(
      'SELECT * FROM entry_revisions WHERE id = ?',
      <Object?>[id],
    );
    if (rows.isEmpty) return null;
    return EntryRevision.fromMap(Map<String, Object?>.from(rows.first));
  }

  String? bodyOf(String id) {
    final rows = _raw.select(
      'SELECT body_md FROM entry_revisions WHERE id = ?',
      <Object?>[id],
    );
    if (rows.isEmpty) return null;
    return (rows.first['body_md'] as String?) ?? '';
  }

  int countFor(
    String entryId, {
    String kind = EntryRevision.kindEntry,
    String target = '',
  }) {
    final rows = _raw.select(
      'SELECT COUNT(*) AS c FROM entry_revisions '
      'WHERE entry_id = ? AND kind = ? AND target = ?',
      <Object?>[entryId, kind, target],
    );
    return (rows.first['c'] as int?) ?? 0;
  }

  /// 按保留策略裁剪：最近 [keepRecent] 版必留；更早的只留「每天一版」，
  /// 且只保留 [dailyKeepDays] 天内的。
  ///
  /// 「每天一版」取当天最后一版而不是最早一版：快照存的是当时的完整内容，
  /// 当天最后一版才是那天真正写成的样子；当天第一版往往还很空。
  int prune(
    String entryId, {
    String kind = EntryRevision.kindEntry,
    String target = '',
    int keep = keepRecent,
    int dailyDays = dailyKeepDays,
    DateTime? now,
  }) {
    final rows = _raw.select(
      'SELECT id, created_at FROM entry_revisions '
      'WHERE entry_id = ? AND kind = ? AND target = ? '
      'ORDER BY created_at DESC, rowid DESC',
      <Object?>[entryId, kind, target],
    );
    if (rows.length <= keep) return 0;

    final current = now ?? DateTime.now();
    final cutoff = DateTime(
      current.year,
      current.month,
      current.day,
    ).subtract(Duration(days: dailyDays));
    final keepIds = <String>{};
    for (var i = 0; i < keep && i < rows.length; i++) {
      keepIds.add(rows[i]['id']! as String);
    }
    final seenDays = <String>{};
    for (var i = keep; i < rows.length; i++) {
      final row = rows[i];
      final at = DateTime.fromMillisecondsSinceEpoch(row['created_at']! as int);
      final day = DateTime(at.year, at.month, at.day);
      if (day.isBefore(cutoff)) continue;
      if (!seenDays.add('${at.year}-${at.month}-${at.day}')) continue;
      keepIds.add(row['id']! as String);
    }

    final drop = <String>[
      for (final row in rows)
        if (!keepIds.contains(row['id'])) row['id']! as String,
    ];
    if (drop.isEmpty) return 0;
    _raw.execute('BEGIN');
    try {
      final statement = _raw.prepare(
        'DELETE FROM entry_revisions WHERE id = ?',
      );
      try {
        for (final id in drop) {
          statement.execute(<Object?>[id]);
        }
      } finally {
        statement.dispose();
      }
      _raw.execute('COMMIT');
    } on Object {
      _raw.execute('ROLLBACK');
      rethrow;
    }
    return drop.length;
  }

  /// 彻底删除一篇日记时清空它的历史（外键级联之外再兜一层，
  /// 兼容导入来的旧库可能没开外键的情况）。
  int deleteByEntry(String entryId) {
    _raw.execute('DELETE FROM entry_revisions WHERE entry_id = ?', <Object?>[
      entryId,
    ]);
    return _raw.updatedRows;
  }
}