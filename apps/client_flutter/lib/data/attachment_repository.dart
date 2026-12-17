import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';

import '../core/ids.dart';
import 'attachment_store.dart' show normalizeExtension;
import 'database.dart';
import 'models.dart';

class AttachmentRepository {
  AttachmentRepository(this._db);

  final AppDatabase _db;

  Database get _raw => _db.raw;

  List<Attachment> listByEntry(String entryId) {
    final rows = _raw.select(
      'SELECT * FROM attachments WHERE entry_id = ? ORDER BY created_at ASC',
      <Object?>[entryId],
    );
    return rows
        .map((row) => Attachment.fromMap(Map<String, Object?>.from(row)))
        .toList(growable: false);
  }

  Attachment insert({
    required String entryId,
    required String sha256,
    required String filename,
    required String mime,
    required int sizeBytes,
  }) {
    final attachment = Attachment(
      id: newId(),
      entryId: entryId,
      sha256: sha256,
      filename: filename,
      mime: mime,
      sizeBytes: sizeBytes,
      createdAt: DateTime.now(),
    );
    _raw.execute(
      'INSERT INTO attachments (id, entry_id, sha256, filename, mime, size_bytes, created_at) '
      'VALUES (?, ?, ?, ?, ?, ?, ?)',
      <Object?>[
        attachment.id,
        attachment.entryId,
        attachment.sha256,
        attachment.filename,
        attachment.mime,
        attachment.sizeBytes,
        attachment.createdAt.millisecondsSinceEpoch,
      ],
    );
    return attachment;
  }

  Attachment? findById(String id) {
    final rows = _raw.select(
      'SELECT * FROM attachments WHERE id = ?',
      <Object?>[id],
    );
    if (rows.isEmpty) return null;
    return Attachment.fromMap(Map<String, Object?>.from(rows.first));
  }

  /// 全库附件（星图用：一次拿到所有「日记 -> 附件」索引关系）。
  List<Attachment> all() {
    final rows = _raw.select(
      'SELECT * FROM attachments ORDER BY created_at ASC',
    );
    return rows
        .map((row) => Attachment.fromMap(Map<String, Object?>.from(row)))
        .toList(growable: false);
  }

  /// 每个条目的附件数（列表页角标一次查完，避免按行 N 次查询）。
  Map<String, int> countsByEntry() {
    final rows = _raw.select(
      'SELECT entry_id, COUNT(*) AS c FROM attachments GROUP BY entry_id',
    );
    return <String, int>{
      for (final row in rows)
        row['entry_id']! as String: (row['c'] as int?) ?? 0,
    };
  }

  void deleteById(String id) {
    _raw.execute('DELETE FROM attachments WHERE id = ?', <Object?>[id]);
  }

  void deleteByEntry(String entryId) {
    _raw.execute('DELETE FROM attachments WHERE entry_id = ?', <Object?>[
      entryId,
    ]);
  }

  /// 库中仍被引用的全部附件哈希（GC 依据）。
  Set<String> referencedHashes() {
    final rows = _raw.select('SELECT DISTINCT sha256 FROM attachments');
    return rows.map((row) => row['sha256']! as String).toSet();
  }

  /// 未被任何条目引用的哈希（回收站条目仍算引用，避免恢复时丢失）。
  Set<String> orphanHashesFrom(Set<String> existingOnDisk) {
    final referenced = referencedHashes();
    return existingOnDisk.difference(referenced);
  }

  // ───────────────────── 附件字节（v2：存进数据库） ─────────────────────

  /// 分块大小：1MB/行（流式入库内存恒定）。
  static const int chunkSize = 1024 * 1024;

  /// 写入/覆盖一份附件字节（同 sha 只存一份）。
  void putBlob(String sha256, Uint8List bytes) {
    _raw.execute(
      'INSERT INTO attachment_blobs (sha256, size, bytes) VALUES (?, ?, ?) '
      'ON CONFLICT(sha256) DO UPDATE SET size = excluded.size, bytes = excluded.bytes',
      <Object?>[sha256, bytes.length, bytes],
    );
    _raw.execute(
      'DELETE FROM attachment_blob_chunks WHERE sha256 = ?',
      <Object?>[sha256],
    );
  }

  /// 流式写入大附件：1MB/行入 `attachment_blob_chunks`，全程内存恒定。
  /// `attachment_blobs` 留一行空字节作存在标记（size 记录总长）。
  Future<void> putBlobStream(
    String sha256,
    Stream<List<int>> input,
    int size,
  ) async {
    _raw.execute('BEGIN');
    try {
      _raw.execute(
        'DELETE FROM attachment_blob_chunks WHERE sha256 = ?',
        <Object?>[sha256],
      );
      _raw.execute(
        'INSERT INTO attachment_blobs (sha256, size, bytes) VALUES (?, ?, ?) '
        'ON CONFLICT(sha256) DO UPDATE SET size = excluded.size, bytes = excluded.bytes',
        <Object?>[sha256, size, Uint8List(0)],
      );
      var idx = 0;
      // 攒满 1MB 再落行：openRead 给 64KB 小块，避免行数爆炸。
      final pending = BytesBuilder(copy: false);
      await for (final chunk in input) {
        pending.add(chunk);
        while (pending.length >= chunkSize) {
          final full = pending.takeBytes();
          var offset = 0;
          while (offset < full.length) {
            final end = offset + chunkSize < full.length
                ? offset + chunkSize
                : full.length;
            _raw.execute(
              'INSERT INTO attachment_blob_chunks (sha256, idx, bytes) VALUES (?, ?, ?)',
              <Object?>[
                sha256,
                idx++,
                Uint8List.sublistView(full, offset, end),
              ],
            );
            offset = end;
          }
        }
      }
      final tail = pending.takeBytes();
      if (tail.isNotEmpty) {
        _raw.execute(
          'INSERT INTO attachment_blob_chunks (sha256, idx, bytes) VALUES (?, ?, ?)',
          <Object?>[sha256, idx, tail],
        );
      }
      _raw.execute('COMMIT');
    } on Object {
      _raw.execute('ROLLBACK');
      rethrow;
    }
  }

  int chunkCount(String sha256) {
    final rows = _raw.select(
      'SELECT COUNT(*) AS c FROM attachment_blob_chunks WHERE sha256 = ?',
      <Object?>[sha256],
    );
    return (rows.first['c'] as int?) ?? 0;
  }

  Uint8List? chunkAt(String sha256, int idx) {
    final rows = _raw.select(
      'SELECT bytes FROM attachment_blob_chunks WHERE sha256 = ? AND idx = ?',
      <Object?>[sha256, idx],
    );
    if (rows.isEmpty) return null;
    final value = rows.first['bytes'];
    if (value is Uint8List) return value;
    if (value is List<int>) return Uint8List.fromList(value);
    return null;
  }

  /// 读回附件字节；库里没有返回 null。
  /// 替换附件内容（编辑 md 附件时用）。
  void updateContent({
    required String id,
    required String sha256,
    required int sizeBytes,
    required String mime,
    required String filename,
  }) {
    _raw.execute(
      'UPDATE attachments SET sha256 = ?, size_bytes = ?, mime = ?, filename = ? WHERE id = ?',
      <Object?>[sha256, sizeBytes, mime, filename, id],
    );
  }

  /// 只改显示文件名，不动字节指针（子笔记改名用）。
  void renameFilename({required String id, required String filename}) {
    _raw.execute('UPDATE attachments SET filename = ? WHERE id = ?', <Object?>[
      filename,
      id,
    ]);
  }

  /// 设置附件组（标签）：去空白、去重、逗号拼接；空列表清空分组。
  void setTags({required String id, required List<String> tags}) {
    final clean = <String>{
      for (final tag in tags)
        if (tag.trim().isNotEmpty) tag.trim(),
    }.toList();
    _raw.execute('UPDATE attachments SET tags = ? WHERE id = ?', <Object?>[
      clean.join(','),
      id,
    ]);
  }

  /// 读回附件字节；库里没有返回 null。
  /// 分块存储的大附件按需重组（上限 32MB，更大请走 [chunkAt] 流式重建缓存）。
  Uint8List? readBlob(String sha256) {
    final rows = _raw.select(
      'SELECT bytes FROM attachment_blobs WHERE sha256 = ?',
      <Object?>[sha256],
    );
    if (rows.isEmpty) return null;
    final value = rows.first['bytes'];
    if (value is Uint8List && value.isNotEmpty) return value;
    if (value is List<int> && value.isNotEmpty) {
      return Uint8List.fromList(value);
    }
    final count = chunkCount(sha256);
    if (count == 0) return null;
    if (count * chunkSize > 32 * 1024 * 1024) return null;
    final builder = BytesBuilder(copy: false);
    for (var i = 0; i < count; i++) {
      final chunk = chunkAt(sha256, i);
      if (chunk == null) return null;
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  bool hasBlob(String sha256) {
    final rows = _raw.select(
      'SELECT 1 FROM attachment_blobs WHERE sha256 = ? LIMIT 1',
      <Object?>[sha256],
    );
    return rows.isNotEmpty;
  }

  /// 附件索引里有、但库里还没有字节的哈希（老版本升级时用来回填）。
  Set<String> shasWithoutBlob() {
    final rows = _raw.select(
      'SELECT DISTINCT a.sha256 AS sha256 FROM attachments a '
      'LEFT JOIN attachment_blobs b ON b.sha256 = a.sha256 '
      'WHERE b.sha256 IS NULL',
    );
    return rows.map((row) => row['sha256']! as String).toSet();
  }

  /// 某份附件在索引里的扩展名（回填老文件时拼路径用）。
  String extensionOf(String sha256) {
    final rows = _raw.select(
      'SELECT filename FROM attachments WHERE sha256 = ? LIMIT 1',
      <Object?>[sha256],
    );
    if (rows.isEmpty) return '';
    return normalizeExtension(rows.first['filename']! as String);
  }

  /// 删掉没有任何索引引用的附件字节；返回删除条数。
  int deleteUnreferencedBlobs() {
    final before = blobCount();
    _raw.execute(
      'DELETE FROM attachment_blobs '
      'WHERE sha256 NOT IN (SELECT sha256 FROM attachments)',
    );
    _raw.execute(
      'DELETE FROM attachment_blob_chunks '
      'WHERE sha256 NOT IN (SELECT sha256 FROM attachments)',
    );
    return before - blobCount();
  }

  int blobCount() {
    final rows = _raw.select('SELECT COUNT(*) AS c FROM attachment_blobs');
    return (rows.first['c'] as int?) ?? 0;
  }
}
