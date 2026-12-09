import 'package:path/path.dart' as p;

import 'models.dart';

/// 子笔记的稳定 slug：文件名去扩展名、空白/非法字符归一为 `-`（保留中文）。
/// wiki 链接 `[[slug]]` 与反链都用它，改名时 slug 随之变化（E3b 处理重接线）。
String noteSlug(String filename) {
  // 先归一分隔符再取 basename：Windows 上下文会把 '/' 当路径切掉前缀。
  final base = p.basenameWithoutExtension(
    filename.replaceAll(RegExp(r'[\\/]'), '-'),
  );
  final cleaned = base
      .trim()
      .replaceAll(RegExp(r'[\s\\/:*?"<>|]+'), '-')
      .replaceAll(RegExp(r'-{2,}'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  return cleaned.isEmpty ? 'note' : cleaned;
}

/// 从 `assets/<sha>.<ext>` 引用里取 sha；非该格式返回 null。
String? shaFromAssetsRef(String href) {
  final match = RegExp(r'assets/([0-9a-fA-F]{64})').firstMatch(href);
  return match?.group(1)?.toLowerCase();
}

/// 按 sha 找本篇的附件（子笔记导航用）。
Attachment? noteBySha(List<Attachment> attachments, String sha) {
  for (final attachment in attachments) {
    if (attachment.sha256 == sha) return attachment;
  }
  return null;
}

/// 按 slug 找子笔记（wiki 链接用）。
Attachment? noteBySlug(List<Attachment> attachments, String slug) {
  for (final attachment in attachments) {
    if (noteSlug(attachment.filename) == slug) return attachment;
  }
  return null;
}

bool isNoteAttachment(Attachment attachment) =>
    attachment.mime == 'text/x-mdiary-note' ||
    p.extension(attachment.filename).toLowerCase() == '.md';
