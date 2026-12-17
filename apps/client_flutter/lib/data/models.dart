/// 领域模型：与数据库行一一对应的不可变对象。
library;

class Entry {
  const Entry({
    required this.id,
    required this.title,
    required this.bodyMd,
    required this.entryDate,
    required this.createdAt,
    required this.updatedAt,
    required this.rev,
    required this.pinned,
    required this.deviceId,
    this.deletedAt,
  });

  final String id;
  final String title;
  final String bodyMd;

  /// 日记归属日（当天 00:00 本地时间）
  final DateTime entryDate;
  final DateTime createdAt;
  final DateTime updatedAt;

  /// 同步预留：每次写入 +1
  final int rev;
  final bool pinned;
  final String deviceId;
  final DateTime? deletedAt;

  bool get isDeleted => deletedAt != null;
  bool get isBlank => title.trim().isEmpty && bodyMd.trim().isEmpty;

  Entry copyWith({
    String? title,
    String? bodyMd,
    DateTime? entryDate,
    DateTime? updatedAt,
    int? rev,
    bool? pinned,
    DateTime? deletedAt,
    bool clearDeletedAt = false,
  }) {
    return Entry(
      id: id,
      title: title ?? this.title,
      bodyMd: bodyMd ?? this.bodyMd,
      entryDate: entryDate ?? this.entryDate,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      rev: rev ?? this.rev,
      pinned: pinned ?? this.pinned,
      deviceId: deviceId,
      deletedAt: clearDeletedAt ? null : (deletedAt ?? this.deletedAt),
    );
  }

  factory Entry.fromMap(Map<String, Object?> map) {
    return Entry(
      id: map['id']! as String,
      title: (map['title'] as String?) ?? '',
      bodyMd: (map['body_md'] as String?) ?? '',
      entryDate: DateTime.fromMillisecondsSinceEpoch(map['entry_date']! as int),
      createdAt: DateTime.fromMillisecondsSinceEpoch(map['created_at']! as int),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(map['updated_at']! as int),
      rev: (map['rev'] as int?) ?? 1,
      pinned: ((map['pinned'] as int?) ?? 0) != 0,
      deviceId: (map['device_id'] as String?) ?? '',
      deletedAt: map['deleted_at'] == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(map['deleted_at']! as int),
    );
  }
}

class Attachment {
  const Attachment({
    required this.id,
    required this.entryId,
    required this.sha256,
    required this.filename,
    required this.mime,
    required this.sizeBytes,
    required this.createdAt,
    this.tags = const <String>[],
  });

  final String id;
  final String entryId;
  final String sha256;
  final String filename;
  final String mime;
  final int sizeBytes;
  final DateTime createdAt;

  /// 附件组（逗号分隔存储）：正文 `[[组:名]]` 引用，点击选文件打开。
  final List<String> tags;

  /// 正文中的相对引用：`assets/<sha256>.<ext>`
  String get relativeRef => 'assets/$sha256${_extOf(filename)}';

  factory Attachment.fromMap(Map<String, Object?> map) {
    final rawTags = (map['tags'] as String?) ?? '';
    return Attachment(
      id: map['id']! as String,
      entryId: map['entry_id']! as String,
      sha256: map['sha256']! as String,
      filename: (map['filename'] as String?) ?? '',
      mime: (map['mime'] as String?) ?? 'application/octet-stream',
      sizeBytes: (map['size_bytes'] as int?) ?? 0,
      createdAt: DateTime.fromMillisecondsSinceEpoch(map['created_at']! as int),
      tags: rawTags.isEmpty
          ? const <String>[]
          : rawTags.split(',').where((t) => t.trim().isNotEmpty).toList(),
    );
  }

  static String _extOf(String filename) {
    final dot = filename.lastIndexOf('.');
    if (dot <= 0 || dot == filename.length - 1) return '';
    final ext = filename.substring(dot + 1).toLowerCase();
    if (ext.length > 8) return '';
    final valid = RegExp(r'^[a-z0-9]+$').hasMatch(ext);
    return valid ? '.$ext' : '';
  }
}

/// 一条历史快照：只读记录「那一刻的内容」。
///
/// 列表查询不带 [body]（正文可能很大，一屏几十条没必要全读）；
/// 预览时再按 id 取一次。
class EntryRevision {
  const EntryRevision({
    required this.id,
    required this.entryId,
    required this.kind,
    required this.target,
    required this.title,
    required this.tags,
    required this.pinned,
    required this.chars,
    required this.reason,
    required this.createdAt,
    this.contentHash = '',
    this.body,
  });

  /// 主笔记正文快照。
  static const String kindEntry = 'entry';

  /// 子笔记（附加 md）快照。
  static const String kindNote = 'note';

  final String id;
  final String entryId;
  final String kind;

  /// 子笔记的文件名；主笔记为空串。
  final String target;
  final String title;
  final List<String> tags;
  final bool pinned;

  /// 正文字符数（与页脚同口径：不计空白）。
  final int chars;
  final String reason;
  final DateTime createdAt;

  /// 内容指纹（标题/正文/标签/置顶），用于判断「这一版和上一版是否一样」。
  final String contentHash;

  /// 正文；列表查询时为 null。
  final String? body;

  bool get isNote => kind == kindNote;

  EntryRevision withBody(String content) => EntryRevision(
    id: id,
    entryId: entryId,
    kind: kind,
    target: target,
    title: title,
    tags: tags,
    pinned: pinned,
    chars: chars,
    reason: reason,
    createdAt: createdAt,
    contentHash: contentHash,
    body: content,
  );

  factory EntryRevision.fromMap(Map<String, Object?> map) {
    final rawTags = (map['tags'] as String?) ?? '';
    return EntryRevision(
      id: map['id']! as String,
      entryId: map['entry_id']! as String,
      kind: (map['kind'] as String?) ?? kindEntry,
      target: (map['target'] as String?) ?? '',
      title: (map['title'] as String?) ?? '',
      tags: rawTags.isEmpty ? const <String>[] : rawTags.split(','),
      pinned: ((map['pinned'] as int?) ?? 0) != 0,
      chars: (map['chars'] as int?) ?? 0,
      reason: (map['reason'] as String?) ?? 'auto',
      createdAt: DateTime.fromMillisecondsSinceEpoch(map['created_at']! as int),
      contentHash: (map['content_hash'] as String?) ?? '',
      body: map['body_md'] as String?,
    );
  }
}
