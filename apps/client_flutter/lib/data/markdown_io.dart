import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/zip_writer.dart';
import 'attachment_repository.dart';
import 'attachment_store.dart';
import 'entry_repository.dart';
import 'markdown_document.dart';
import 'models.dart';
import 'note_links.dart';
import 'tag_repository.dart';

class ExportResult {
  ExportResult({
    required this.directory,
    required this.entries,
    required this.attachments,
    required this.files,
    this.notes = 0,
    this.archivePath,
    this.archiveBytes = 0,
  });

  /// 落地目录；打包导出时是压缩包所在目录。
  final String directory;
  final int entries;
  final int attachments;
  final List<String> files;

  /// 导出的子笔记数量（`.md` 附件）。
  final int notes;

  /// 打包导出时的 `.zip` 完整路径；目录导出为 null。
  final String? archivePath;

  /// 压缩包字节数（目录导出为 0）。
  final int archiveBytes;
}

/// 导出树里的一项：归档内相对路径 + 内容。
class ExportFile {
  const ExportFile(this.relativePath, this.bytes, {this.modified});

  final String relativePath;
  final List<int> bytes;
  final DateTime? modified;

  bool get isMarkdown => relativePath.toLowerCase().endsWith('.md');
}

class ImportResult {
  ImportResult({
    required this.imported,
    required this.skipped,
    required this.errors,
  });

  final int imported;
  final int skipped;
  final List<String> errors;
}

/// .md 导入 / 导出。导出必须可被 Typora / VS Code 直接渲染，
/// 所以附件复制到 `assets/`，正文相对路径保持不变。
class MarkdownIo {
  MarkdownIo({
    required this.entries,
    required this.attachments,
    required this.store,
    this.tags,
  });

  final EntryRepository entries;
  final AttachmentRepository attachments;
  final AttachmentStore store;

  /// 单个 `.md` 的导入上限：超过就跳过（避免把一个超大文件整个读进内存）。
  static const int maxMarkdownBytes = 10 * 1024 * 1024;

  /// 标签仓储；为 null 时导出不写 tags、导入不落标签（老调用方兼容）。
  final TagRepository? tags;

  /// 导出单篇到 [targetDir]，返回写出的 .md 路径。
  Future<String> exportEntry(Entry entry, String targetDir) async {
    final dir = Directory(targetDir);
    await dir.create(recursive: true);
    final assets = await _copyAttachments(entry, dir);
    final content = buildMarkdownDocument(
      title: entry.title.trim().isEmpty ? '无标题' : entry.title.trim(),
      date: entry.entryDate,
      tags: tags?.tagsOf(entry.id) ?? const <String>[],
      body: rewriteAssetRefs(entry.bodyMd, assets.names),
    );
    final target = _uniquePath(dir, safeFileName(entry.entryDate, entry.title));
    final file = File(target);
    await _writeAtomic(file, content);
    return file.path;
  }

  /// 按「年/日期」导出整库的目录树：每篇一个 `.md`，当天附件进
  /// `<年>/<日期>/assets/`，子笔记进 `<年>/<日期>/notes/`，正文链接一并改写。
  ///
  /// 返回的是「相对路径 + 内容」，调用方决定落盘还是打 zip —— 这样压缩包导出
  /// 不需要先写临时目录再删，也不会因为磁盘权限出半套文件。
  List<ExportFile> buildDateTree() {
    final files = <ExportFile>[];
    final taken = <String>{};
    for (final entry in entries.query()) {
      final folder = _dayFolder(entry.entryDate);
      final relativeBySha = <String, String>{};
      var touched = false;
      for (final attachment in attachments.listByEntry(entry.id)) {
        final bytes = _attachmentBytes(attachment);
        if (bytes == null) continue;
        touched = true;
        final isNote = isNoteAttachment(attachment);
        final relative = isNote
            ? _notePath(folder, attachment, taken)
            : _assetPath(folder, attachment);
        relativeBySha[attachment.sha256] = relative;
        if (taken.add(relative)) {
          files.add(ExportFile(relative, bytes));
        }
      }
      final content = buildMarkdownDocument(
        title: entry.title.trim().isEmpty ? '无标题' : entry.title.trim(),
        date: entry.entryDate,
        tags: tags?.tagsOf(entry.id) ?? const <String>[],
        body: _rewriteRefPaths(entry.bodyMd, relativeBySha),
      );
      final name = safeFileName(entry.entryDate, entry.title);
      final relative = _uniqueRel('$folder/$name', taken);
      files.add(
        ExportFile(
          relative,
          utf8.encode(content),
          modified: touched ? null : entry.updatedAt,
        ),
      );
    }
    return files;
  }

  /// 整库导出（目录版）：按日期建好文件夹，落在 [targetDir] 下。
  Future<ExportResult> exportAll(String targetDir) async {
    final dir = Directory(targetDir);
    await dir.create(recursive: true);
    final tree = buildDateTree();
    final markdownFiles = <String>[];
    var entriesCount = 0;
    var attachments = 0;
    var notes = 0;
    for (final item in tree) {
      final target = File(
        p.join(dir.path, p.joinAll(item.relativePath.split('/'))),
      );
      await target.parent.create(recursive: true);
      await target.writeAsBytes(item.bytes, flush: true);
      if (!item.isMarkdown) {
        attachments++;
      } else if (item.relativePath.contains('/notes/')) {
        notes++;
      } else {
        entriesCount++;
        markdownFiles.add(target.path);
      }
    }
    return ExportResult(
      directory: dir.path,
      entries: entriesCount,
      attachments: attachments,
      notes: notes,
      files: markdownFiles,
    );
  }

  /// 整库导出（压缩包版）：同样的日期树，打成单个 `.zip`。
  ///
  /// 归档里带一个顶层目录（默认 `MDiary-导出-<时间戳>`），解压后是一棵干净的树。
  Future<ExportResult> exportZip(
    String targetDir, {
    String? fileName,
    String? rootFolder,
  }) async {
    final dir = Directory(targetDir);
    await dir.create(recursive: true);
    final stamp = _stamp(DateTime.now());
    final name = fileName ?? 'MDiary-导出-$stamp.zip';
    final archivePath = p.join(dir.path, name);
    final root = rootFolder ?? p.basenameWithoutExtension(name);

    final tree = buildDateTree();
    var entriesCount = 0;
    var notes = 0;
    var attachments = 0;
    for (final item in tree) {
      if (!item.isMarkdown) {
        attachments++;
      } else if (item.relativePath.contains('/notes/')) {
        notes++;
      } else {
        entriesCount++;
      }
    }
    final bytes = await ZipWriter.writeFile(
      archivePath,
      tree.map(
        (item) =>
            ZipEntry(item.relativePath, item.bytes, modified: item.modified),
      ),
      rootFolder: root,
    );
    return ExportResult(
      directory: dir.path,
      entries: entriesCount,
      attachments: attachments,
      notes: notes,
      files: <String>[archivePath],
      archivePath: archivePath,
      archiveBytes: bytes,
    );
  }

  /// 一天一个文件夹：`2026/2026-12-15`。
  static String _dayFolder(DateTime date) {
    final year = date.year.toString().padLeft(4, '0');
    final month = date.month.toString().padLeft(2, '0');
    final day = date.day.toString().padLeft(2, '0');
    return '$year/$year-$month-$day';
  }

  static String _assetPath(String folder, Attachment attachment) =>
      '$folder/assets/${readableAssetName(attachment.filename, attachment.sha256)}';

  /// 子笔记写进 `notes/`，文件名尽量保留原名；同一天两篇各带同名子笔记时带 sha 前缀区分。
  String _notePath(String folder, Attachment attachment, Set<String> taken) {
    final raw = p.basenameWithoutExtension(
      attachment.filename.replaceAll(RegExp(r'[\\/]'), '-'),
    );
    final cleaned = raw
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]'), '_')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final clipped = cleaned.length > 40
        ? cleaned.substring(0, 40).trim()
        : cleaned;
    final base = clipped.isEmpty ? '子笔记' : clipped;
    var candidate = '$folder/notes/$base.md';
    if (taken.contains(candidate)) {
      candidate = '$folder/notes/$base-${attachment.sha256.substring(0, 8)}.md';
    }
    return candidate;
  }

  static String _uniqueRel(String relative, Set<String> taken) {
    if (taken.add(relative)) return relative;
    final dot = relative.lastIndexOf('.');
    final stem = dot < 0 ? relative : relative.substring(0, dot);
    final ext = dot < 0 ? '' : relative.substring(dot);
    var index = 2;
    while (true) {
      final candidate = '$stem-$index$ext';
      if (taken.add(candidate)) return candidate;
      index++;
    }
  }

  /// 附件字节：v2 起在库里；老数据回落到磁盘缓存。
  List<int>? _attachmentBytes(Attachment attachment) {
    final fromDb = attachments.readBlob(attachment.sha256);
    if (fromDb != null) return fromDb;
    final path = store.pathFor(
      attachment.sha256,
      normalizeExtension(attachment.filename),
    );
    if (path == null) return null;
    final file = File(path);
    return file.existsSync() ? file.readAsBytesSync() : null;
  }

  /// 把正文里的 `assets/<sha><ext>` 换成导出树里的相对路径（可能是 `notes/x.md`）。
  static String _rewriteRefPaths(
    String body,
    Map<String, String> relativeBySha,
  ) {
    if (relativeBySha.isEmpty) return body;
    return body.replaceAllMapped(
      RegExp(r'assets/([0-9a-fA-F]{64})(\.[A-Za-z0-9]+)?'),
      (match) {
        final relative = relativeBySha[match.group(1)!.toLowerCase()];
        return relative ?? match.group(0)!;
      },
    );
  }

  static String _stamp(DateTime now) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${now.year}${two(now.month)}${two(now.day)}-'
        '${two(now.hour)}${two(now.minute)}${two(now.second)}';
  }

  /// 导出附件到 `assets/`，返回「sha256 → 导出文件名」映射，用来改写正文引用。
  ///
  /// 文件名是 `<原名>-<sha 前 8 位><扩展名>`：比纯哈希好认，又靠 sha 前缀避免重名。
  Future<_ExportAssets> _copyAttachments(Entry entry, Directory dir) async {
    final list = attachments.listByEntry(entry.id);
    final names = <String, String>{};
    var copied = 0;
    if (list.isEmpty) return _ExportAssets(names, 0);
    final assetsDir = Directory(p.join(dir.path, 'assets'));
    await assetsDir.create(recursive: true);
    for (final attachment in list) {
      final name = readableAssetName(attachment.filename, attachment.sha256);
      names[attachment.sha256] = name;
      final target = File(p.join(assetsDir.path, name));
      if (await target.exists()) continue;
      // 附件字节在库里（v2）；老数据还没有 blob 时回落到磁盘缓存。
      final bytes = attachments.readBlob(attachment.sha256);
      if (bytes != null) {
        await target.writeAsBytes(bytes, flush: true);
        copied++;
        continue;
      }
      final source = store.pathFor(
        attachment.sha256,
        normalizeExtension(attachment.filename),
      );
      if (source == null) continue;
      await File(source).copy(target.path);
      copied++;
    }
    return _ExportAssets(names, copied);
  }

  /// 导出用的附件文件名：`<原名>-<sha 前 8 位><扩展名>`。
  static String readableAssetName(String filename, String sha256) {
    final ext = normalizeExtension(filename);
    final raw = p.basenameWithoutExtension(filename).trim();
    final safe = raw
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]'), '_')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final clipped = safe.length > 40 ? safe.substring(0, 40) : safe;
    final prefix = clipped.isEmpty ? 'file' : clipped;
    return '$prefix-${sha256.substring(0, 8)}$ext';
  }

  /// 把正文里的 `assets/<sha><ext>` 换成导出后的可读文件名。
  static String rewriteAssetRefs(String body, Map<String, String> names) {
    if (names.isEmpty) return body;
    return body.replaceAllMapped(
      RegExp(r'assets/([0-9a-fA-F]{64})(\.[A-Za-z0-9]+)?'),
      (match) {
        final sha = match.group(1)!.toLowerCase();
        final name = names[sha];
        return name == null ? match.group(0)! : 'assets/$name';
      },
    );
  }

  /// 从目录递归导入 `.md`。已存在相同正文 + 同日期的条目会跳过（重复导入不产生副本）。
  Future<ImportResult> importDirectory(
    String sourceDir, {
    required String deviceId,
  }) async {
    final root = Directory(sourceDir);
    if (!await root.exists()) {
      return ImportResult(
        imported: 0,
        skipped: 0,
        errors: <String>['目录不存在：$sourceDir'],
      );
    }
    final errors = <String>[];
    var imported = 0;
    var skipped = 0;

    final files = <File>[];
    await for (final entity in root.list(recursive: true, followLinks: false)) {
      if (entity is File && entity.path.toLowerCase().endsWith('.md')) {
        files.add(entity);
      }
    }
    files.sort((a, b) => a.path.compareTo(b.path));

    for (final file in files) {
      try {
        final stat = await file.stat();
        if (stat.size > maxMarkdownBytes) {
          errors.add('${p.basename(file.path)}: 超过 10 MB，已跳过');
          continue;
        }
        final content = await file.readAsString();
        final doc = parseMarkdownDocument(content, debugName: file.path);
        // 与导出侧保持一致：尾部空行不影响内容判定，否则「导出再导入」会被当成新条目
        final body = doc.body.trimRight();
        // 支持「父文件夹/日期/当期.md」：没有 front matter 时用日期文件夹推日期。
        final folderDate = _dateFromFolder(file.parent.path);
        final date = doc.date ?? folderDate ?? stat.modified;
        if (entries.existsSameContent(body, date)) {
          skipped++;
          continue;
        }
        final fallbackTitle = p.basenameWithoutExtension(file.path);
        final entry = entries.create(
          deviceId: deviceId,
          date: date,
          title: doc.title ?? fallbackTitle,
          body: body,
        );
        if (doc.tags.isNotEmpty) tags?.setTags(entry.id, doc.tags);

        final storedRefs = <String, StoredBlob>{};
        for (final rawRef in extractLocalReferences(body)) {
          final relative = _decodeRef(rawRef);
          final resolved = p.normalize(p.join(file.parent.path, relative));
          // 只允许导入目录内的文件：`../../x.png`、`C:\Windows\...` 这类目录外引用
          // 一律不复制（否则「导入一个文件夹」会悄悄读走别处文件）
          if (!_isInsideImportRoot(root, resolved)) continue;
          final candidate = File(resolved);
          if (!await candidate.exists()) continue;
          try {
            storedRefs[rawRef] = await store.storeFile(candidate.path);
          } on AttachmentTooLargeException catch (error) {
            errors.add('${p.basename(file.path)}: ${error.toString()}');
          }
        }

        if (storedRefs.isNotEmpty) {
          final rewritten = rewriteLocalReferences(body, (ref) {
            final blob = storedRefs[ref];
            if (blob == null) return null;
            return '${blob.sha256}${blob.ext}';
          });
          entries.saveContent(entry.id, body: rewritten);
          final seen = <String>{};
          for (final blob in storedRefs.values) {
            if (!seen.add(blob.sha256)) continue;
            attachments.insert(
              entryId: entry.id,
              sha256: blob.sha256,
              filename: blob.filename,
              mime: mimeForFilename(blob.filename),
              sizeBytes: blob.sizeBytes,
            );
          }
        }
        // 「日期文件夹 + 附件」结构：把同目录里没被正文引用的文件也作为附件导入。
        if (folderDate != null) {
          final referenced = <String>{
            for (final blob in storedRefs.values) blob.filename,
          };
          final extras = await _importFolderAttachments(
            entry: entry,
            file: file,
            referencedNames: referenced,
            errors: errors,
          );
          if (extras.isNotEmpty) {
            final buffer = StringBuffer(body.trimRight())
              ..writeln()
              ..writeln()
              ..writeln('## 附件')
              ..writeln();
            for (final blob in extras) {
              buffer.writeln('- [${blob.filename}](${blob.relativeRef})');
            }
            entries.saveContent(entry.id, body: buffer.toString());
          }
        }
        imported++;
      } catch (error) {
        errors.add('${p.basename(file.path)}: $error');
      }
    }
    return ImportResult(imported: imported, skipped: skipped, errors: errors);
  }

  /// 从 `<日期>` 文件夹名解析日期：`2026-11-06`、`2026.11.06`、`2026年11月6日`、`20261106`。
  static final RegExp _folderDatePattern = RegExp(
    r'(\d{4})[-_.年](\d{1,2})[-_.月](\d{1,2})日?',
  );

  static DateTime? _dateFromFolder(String path) {
    final name = p.basename(path);
    final match = _folderDatePattern.firstMatch(name);
    if (match != null) {
      final year = int.parse(match.group(1)!);
      final month = int.parse(match.group(2)!);
      final day = int.parse(match.group(3)!);
      if (month >= 1 && month <= 12 && day >= 1 && day <= 31) {
        return DateTime(year, month, day);
      }
      return null;
    }
    final compact = RegExp(r'^(\d{4})(\d{2})(\d{2})$').firstMatch(name);
    if (compact != null) {
      final year = int.parse(compact.group(1)!);
      final month = int.parse(compact.group(2)!);
      final day = int.parse(compact.group(3)!);
      if (month >= 1 && month <= 12 && day >= 1 && day <= 31) {
        return DateTime(year, month, day);
      }
    }
    return null;
  }

  /// 把日期文件夹里「正文没引用」的文件导入为附件，返回导入的 blob。
  Future<List<StoredBlob>> _importFolderAttachments({
    required Entry entry,
    required File file,
    required Set<String> referencedNames,
    required List<String> errors,
  }) async {
    final result = <StoredBlob>[];
    final folder = Directory(file.parent.path);
    if (!await folder.exists()) return result;
    final entities = folder.listSync(followLinks: false);
    entities.sort((a, b) => a.path.compareTo(b.path));
    for (final entity in entities) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      if (name.toLowerCase().endsWith('.md')) continue;
      if (referencedNames.contains(name)) continue;
      try {
        final blob = await store.storeFile(entity.path);
        attachments.insert(
          entryId: entry.id,
          sha256: blob.sha256,
          filename: name,
          mime: mimeForFilename(name),
          sizeBytes: blob.sizeBytes,
        );
        result.add(blob);
      } on AttachmentTooLargeException catch (error) {
        errors.add('$name: $error');
      } on Object catch (error) {
        errors.add('$name: $error');
      }
    }
    return result;
  }

  /// 原子写：先写 `.tmp` 再改名，避免导出中途崩溃留下半截 .md。
  static Future<void> _writeAtomic(File file, String content) async {
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(content, flush: true);
    if (await file.exists()) await file.delete();
    await temp.rename(file.path);
  }

  static String _decodeRef(String rawRef) {
    var value = rawRef;
    if (value.startsWith('<') && value.endsWith('>')) {
      value = value.substring(1, value.length - 1);
    }
    try {
      return Uri.decodeComponent(value);
    } on ArgumentError {
      return value;
    }
  }

  /// 引用是否落在导入目录内。用于拦截 `../../x.png`、绝对路径等目录外读取。
  static bool _isInsideImportRoot(Directory root, String resolvedPath) {
    final rootPath = p.normalize(root.absolute.path);
    final candidate = p.normalize(p.absolute(resolvedPath));
    if (p.equals(rootPath, candidate)) return true;
    return p.isWithin(rootPath, candidate);
  }

  static String _uniquePath(Directory dir, String fileName) {
    final candidate = File(p.join(dir.path, fileName));
    if (!candidate.existsSync()) return candidate.path;
    final base = p.basenameWithoutExtension(fileName);
    final ext = p.extension(fileName);
    for (var i = 2; i < 1000; i++) {
      final next = File(p.join(dir.path, '$base ($i)$ext'));
      if (!next.existsSync()) return next.path;
    }
    return p.join(
      dir.path,
      '$base-${DateTime.now().millisecondsSinceEpoch}$ext',
    );
  }
}

/// 一次导出的附件结果：文件名映射 + 实际复制份数。
class _ExportAssets {
  const _ExportAssets(this.names, this.copied);

  final Map<String, String> names;
  final int copied;
}
