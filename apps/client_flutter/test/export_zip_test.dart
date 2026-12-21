@TestOn('windows')
library;

import 'dart:convert';
import 'dart:ffi' hide Size;
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/core/zip_writer.dart';
import 'package:mdiary/data/attachment_repository.dart';
import 'package:mdiary/data/attachment_store.dart';
import 'package:mdiary/data/database.dart';
import 'package:mdiary/data/entry_repository.dart';
import 'package:mdiary/data/markdown_io.dart';
import 'package:mdiary/data/tag_repository.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/open.dart';

/// 整库导出：年/日期 目录树 + 附件 assets/ + 子笔记 notes/，并打成 zip。
void main() {
  final dll = _locateSqlite3();
  if (dll != null) {
    open.overrideFor(OperatingSystem.windows, () => DynamicLibrary.open(dll));
  }
  final skip = dll == null;

  late Directory temp;
  late AppDatabase db;
  late EntryRepository entries;
  late AttachmentRepository attachments;
  late TagRepository tags;
  late AttachmentStore store;
  late MarkdownIo io;

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('mdiary_export_');
    db = AppDatabase.inMemory();
    entries = EntryRepository(db);
    attachments = AttachmentRepository(db);
    tags = TagRepository(db);
    store = AttachmentStore(Directory(p.join(temp.path, 'attachments')));
    io = MarkdownIo(
      entries: entries,
      attachments: attachments,
      store: store,
      tags: tags,
    );
  });

  tearDown(() {
    db.dispose();
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  test('日期树：年/日期/篇.md，附件进 assets，子笔记进 notes 且链接被改写', () async {
    final entry = entries.create(
      deviceId: 'd',
      date: DateTime(2026, 12, 15),
      title: '杭州下雨',
      body: '正文',
    );
    tags.setTags(entry.id, <String>['旅行', '雨']);

    final image = await store.storeBytes(
      Uint8List.fromList(<int>[1, 2, 3, 4]),
      '窗外的雨.png',
    );
    attachments.insert(
      entryId: entry.id,
      sha256: image.sha256,
      filename: '窗外的雨.png',
      mime: 'image/png',
      sizeBytes: image.sizeBytes,
    );

    final note = await store.storeBytes(
      Uint8List.fromList(utf8.encode('# 子笔记\n细节')),
      '出行清单.md',
    );
    attachments.insert(
      entryId: entry.id,
      sha256: note.sha256,
      filename: '出行清单.md',
      mime: 'text/markdown',
      sizeBytes: note.sizeBytes,
    );
    entries.saveContent(
      entry.id,
      body:
          '正文\n\n![雨](assets/${image.sha256}${image.ext})\n'
          '- [出行清单.md](assets/${note.sha256}.md)',
    );

    final out = Directory(p.join(temp.path, 'tree'));
    final result = await io.exportAll(out.path);
    expect(result.entries, 1);
    expect(result.attachments, 1);
    expect(result.notes, 1);

    final dayDir = Directory(p.join(out.path, '2026', '2026-12-15'));
    expect(dayDir.existsSync(), isTrue, reason: '年/日期 两级目录');

    final md = File(p.join(dayDir.path, '2026-12-15-杭州下雨.md'));
    expect(md.existsSync(), isTrue);
    final body = md.readAsStringSync();
    expect(body, contains('title: 杭州下雨'));
    expect(body, contains('tags: [旅行, 雨]'));
    expect(body, contains('assets/窗外的雨-'));
    expect(body, contains('notes/出行清单.md'), reason: '子笔记链接指向 notes/');
    expect(File(p.join(dayDir.path, 'notes', '出行清单.md')).existsSync(), isTrue);
    final assets = Directory(p.join(dayDir.path, 'assets')).listSync();
    expect(assets, hasLength(1));
  }, skip: skip);

  test('zip：一条归档、顶层目录包裹，解压后结构与目录版一致', () async {
    entries.create(
      deviceId: 'd',
      date: DateTime(2026, 1, 2),
      title: '第一天',
      body: '内容一',
    );
    entries.create(
      deviceId: 'd',
      date: DateTime(2026, 1, 3),
      title: '第二天',
      body: '内容二',
    );

    final out = Directory(p.join(temp.path, 'zip_out'));
    final result = await io.exportZip(out.path, fileName: 'MDiary-导出-测试.zip');
    expect(result.entries, 2);
    final archive = File(result.archivePath!);
    expect(archive.existsSync(), isTrue);
    expect(result.archiveBytes, archive.lengthSync());

    final names = _zipNames(archive.readAsBytesSync());
    expect(
      names,
      containsAll(<String>[
        'MDiary-导出-测试/2026/2026-01-02/2026-01-02-第一天.md',
        'MDiary-导出-测试/2026/2026-01-03/2026-01-03-第二天.md',
      ]),
      reason: '归档内带顶层目录，按年/日期分层',
    );
  }, skip: skip);

  test('zip 里的正文能被读回，中文文件名用 UTF-8', () async {
    final entry = entries.create(
      deviceId: 'd',
      date: DateTime(2026, 2, 4),
      title: '春天的雨',
      body: '窗外下雨了，很安静。',
    );
    final blob = await store.storeBytes(
      Uint8List.fromList(utf8.encode('图片字节')),
      '窗.png',
    );
    attachments.insert(
      entryId: entry.id,
      sha256: blob.sha256,
      filename: '窗.png',
      mime: 'image/png',
      sizeBytes: blob.sizeBytes,
    );
    entries.saveContent(
      entry.id,
      body: '窗外下雨了。\n\n![](assets/${blob.sha256}${blob.ext})',
    );

    final out = Directory(p.join(temp.path, 'zip_read'));
    final result = await io.exportZip(out.path, fileName: '读回.zip');
    final archive = _readZip(File(result.archivePath!).readAsBytesSync());

    final mdPath = archive.keys.firstWhere(
      (name) => name.endsWith('2026-02-04-春天的雨.md'),
    );
    final mdBody = utf8.decode(archive[mdPath]!);
    expect(mdBody, contains('窗外下雨了'));
    expect(mdBody, contains('assets/窗-'));

    final imagePath = archive.keys.firstWhere(
      (name) => name.endsWith('.png') && name.contains('assets/'),
    );
    expect(utf8.decode(archive[imagePath]!), '图片字节');
  }, skip: skip);

  test('Windows 自带解压能展开我们写的 zip（真实兼容性）', () async {
    entries.create(
      deviceId: 'd',
      date: DateTime(2026, 5, 6),
      title: '兼容性检查',
      body: '中文正文，用来验证压缩包结构。',
    );
    final out = Directory(p.join(temp.path, 'compat'));
    final result = await io.exportZip(out.path, fileName: '兼容性.zip');

    final dest = Directory(p.join(temp.path, 'unzipped'));
    final extracted = await _expandArchive(result.archivePath!, dest);
    if (extracted == null) return; // 本机没有 powershell，已标记跳过
    expect(
      extracted.any((path) => path.endsWith('2026-05-06-兼容性检查.md')),
      isTrue,
      reason: '解压后应有正文：$extracted',
    );
    final md = dest
        .listSync(recursive: true)
        .whereType<File>()
        .firstWhere((file) => file.path.endsWith('.md'));
    expect(md.readAsStringSync(), contains('中文正文'));
  }, skip: skip);

  test('ZIP64：超过经典字段上限时自动改写 ZIP64 记录，Windows 也能解压', () async {
    // 把触发阈值调小，让普通小文件也走 ZIP64 分支（逻辑与 >4GB / >65535 条相同）。
    ZipWriter.debugSetZip64Limits(fieldLimit: 16, countLimit: 1);
    addTearDown(() => ZipWriter.debugSetZip64Limits());
    entries.create(
      deviceId: 'd',
      date: DateTime(2026, 6, 1),
      title: '第一篇',
      body: '第一篇的内容足够长，超过十六字节的阈值。',
    );
    entries.create(
      deviceId: 'd',
      date: DateTime(2026, 6, 2),
      title: '第二篇',
      body: '第二篇的内容也足够长，用来触发偏移量的 ZIP64。',
    );
    final out = Directory(p.join(temp.path, 'zip64'));
    final result = await io.exportZip(out.path, fileName: 'zip64.zip');
    final bytes = File(result.archivePath!).readAsBytesSync();
    final view = ByteData.sublistView(bytes);
    // EOCD 里是哨兵值：条目数 0xFFFF、目录大小与偏移 0xFFFFFFFF。
    final eocd = bytes.length - 22;
    expect(view.getUint32(eocd, Endian.little), 0x06054b50);
    expect(view.getUint16(eocd + 10, Endian.little), 0xFFFF);
    expect(view.getUint32(eocd + 16, Endian.little), 0xFFFFFFFF);
    // ZIP64 EOCD 记录与 locator 紧挨在 EOCD 前面。
    expect(view.getUint32(eocd - 20, Endian.little), 0x07064b50);
    expect(view.getUint32(eocd - 20 - 56, Endian.little), 0x06064b50);
    final archive = _readZip(bytes);
    expect(archive.keys, hasLength(2));
    final md = archive.entries.firstWhere(
      (e) => e.key.endsWith('2026-06-01-第一篇.md'),
    );
    expect(utf8.decode(md.value), contains('第一篇的内容足够长'));

    final dest = Directory(p.join(temp.path, 'unzipped64'));
    final extracted = await _expandArchive(result.archivePath!, dest);
    if (extracted == null) return; // 本机没有 powershell，已标记跳过
    expect(
      extracted.any((path) => path.endsWith('2026-06-02-第二篇.md')),
      isTrue,
      reason: '解压后应有正文：$extracted',
    );
  }, skip: skip);

  test('回收站里的日记不导出', () async {
    final kept = entries.create(
      deviceId: 'd',
      date: DateTime(2026, 3, 1),
      title: '保留',
      body: '保留内容',
    );
    final trashed = entries.create(
      deviceId: 'd',
      date: DateTime(2026, 3, 2),
      title: '删掉',
      body: '删掉内容',
    );
    entries.softDelete(trashed.id);

    final tree = io.buildDateTree();
    final mdPaths = tree
        .where((item) => item.isMarkdown)
        .map((i) => i.relativePath);
    expect(mdPaths.any((path) => path.contains('保留')), isTrue);
    expect(mdPaths.any((path) => path.contains('删掉')), isFalse);
    expect(entries.count(deleted: true), 1);
    expect(kept.deletedAt, isNull);
  }, skip: skip);
}

/// 用 Windows 自带 Expand-Archive 真实解压，返回解压出的文件相对路径。
/// 本机没有 powershell 时标记跳过并返回 null。
///
/// 2026-12-21 定位：从 pwsh 7 经 cmd（flutter.bat）启动时，5.1 会继承被
/// pwsh 7 前置的 PSModulePath，优先加载 pwsh 7 版 Microsoft.PowerShell.Archive，
/// 其 ExtractToDirectory 三参重载在 .NET Framework 不存在 → 非终止错误、
/// 退出码仍为 0 但一个文件都解不出。这里显式传系统默认 PSModulePath，
/// 保证用的就是「Windows 自带」模块；另留重试与 stdout/stderr 诊断兜底。
Future<List<String>?> _expandArchive(String archivePath, Directory dest) async {
  final windir = Platform.environment['windir'] ?? r'C:\Windows';
  final programFiles =
      Platform.environment['ProgramFiles'] ?? r'C:\Program Files';
  final systemModulePath =
      '$programFiles\\WindowsPowerShell\\Modules;'
      '$windir\\system32\\WindowsPowerShell\\v1.0\\Modules';
  ProcessResult? last;
  var files = <String>[];
  for (var attempt = 1; attempt <= 3; attempt++) {
    try {
      last = await Process.run(
        'powershell',
        <String>[
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          "Expand-Archive -LiteralPath '$archivePath' "
              "-DestinationPath '${dest.path}' -Force",
        ],
        environment: <String, String>{'PSModulePath': systemModulePath},
      );
    } on ProcessException {
      markTestSkipped('本机没有 powershell，跳过真实解压校验');
      return null;
    }
    files = dest.existsSync()
        ? dest
            .listSync(recursive: true)
            .whereType<File>()
            .map((file) => p.relative(file.path, from: dest.path))
            .toList()
        : <String>[];
    if (last.exitCode == 0 && files.isNotEmpty) return files;
    printOnFailure(
      'Expand-Archive 第 $attempt 次：exit=${last.exitCode} '
      'files=${files.length}\nstdout: ${last.stdout}\nstderr: ${last.stderr}',
    );
    await Future<void>.delayed(Duration(milliseconds: 300 * attempt));
  }
  if (last!.exitCode != 0) {
    fail('Expand-Archive 退出码 ${last.exitCode}：${last.stderr}');
  }
  fail(
    'Expand-Archive 返回 0 但解压为空（已重试 3 次）。\n'
    'stdout: ${last.stdout}\nstderr: ${last.stderr}',
  );
}

/// 极简 ZIP 解析：顺序读本地文件头，只为在测试里核对内容（支持读 ZIP64 extra）。
Map<String, Uint8List> _readZip(Uint8List bytes) {
  final result = <String, Uint8List>{};
  final view = ByteData.sublistView(bytes);
  var offset = 0;
  while (offset + 4 <= bytes.length) {
    final signature = view.getUint32(offset, Endian.little);
    if (signature != 0x04034b50) break;
    final method = view.getUint16(offset + 8, Endian.little);
    var compSize = view.getUint32(offset + 18, Endian.little);
    var size = view.getUint32(offset + 22, Endian.little);
    final nameLength = view.getUint16(offset + 26, Endian.little);
    final extraLength = view.getUint16(offset + 28, Endian.little);
    final name = utf8.decode(
      bytes.sublist(offset + 30, offset + 30 + nameLength),
    );
    if (compSize == 0xFFFFFFFF || size == 0xFFFFFFFF) {
      final extraStart = offset + 30 + nameLength;
      var pos = extraStart;
      final extraEnd = extraStart + extraLength;
      while (pos + 4 <= extraEnd) {
        final id = view.getUint16(pos, Endian.little);
        final len = view.getUint16(pos + 2, Endian.little);
        if (id == 0x0001 && len >= 16) {
          size = view.getUint64(pos + 4, Endian.little);
          compSize = view.getUint64(pos + 12, Endian.little);
          break;
        }
        pos += 4 + len;
      }
    }
    final dataStart = offset + 30 + nameLength + extraLength;
    final payload = bytes.sublist(dataStart, dataStart + compSize);
    result[name] = method == 0
        ? Uint8List.fromList(payload)
        : Uint8List.fromList(ZLibDecoder(raw: true).convert(payload));
    offset = dataStart + compSize;
  }
  return result;
}

List<String> _zipNames(Uint8List bytes) => _readZip(bytes).keys.toList();

String? _locateSqlite3() {
  final fromEnv = Platform.environment['MDIARY_SQLITE_DLL'];
  if (fromEnv != null && File(fromEnv).existsSync()) return fromEnv;
  for (final candidate in <String>[
    'build/windows/x64/runner/Release/sqlite3.dll',
    'build/windows/x64/runner/Debug/sqlite3.dll',
  ]) {
    final file = File(candidate);
    if (file.existsSync()) return file.absolute.path;
  }
  return null;
}
