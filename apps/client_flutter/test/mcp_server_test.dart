@TestOn('windows')
library;

import 'dart:convert';
import 'dart:ffi' hide Size;
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/data/attachment_repository.dart';
import 'package:mdiary/data/attachment_store.dart';
import 'package:mdiary/data/database.dart';
import 'package:mdiary/data/entry_repository.dart';
import 'package:mdiary/data/tag_repository.dart';
import 'package:mdiary/rag/embedder.dart';
import 'package:mdiary/rag/mcp_server.dart';
import 'package:mdiary/rag/rag_service.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/open.dart';
import 'package:sqlite3/sqlite3.dart';

/// MCP server：协议握手、只读 6 工具、错误语义、只读边界。
void main() {
  final dll = _locateSqlite3();
  if (dll != null) {
    open.overrideFor(OperatingSystem.windows, () => DynamicLibrary.open(dll));
  }
  final skip = dll == null;

  late Directory sandbox;
  late String libraryRoot;
  late String dbPath;
  late AppDatabase setupDb;
  late EntryRepository setupEntries;
  late AttachmentRepository setupAttachments;
  late TagRepository setupTags;
  late AttachmentStore setupStore;
  RagService? setupRag;

  AppDatabase? roDb;
  RagService? roRag;

  setUp(() {
    sandbox = Directory.systemTemp.createTempSync('mdiary_mcp_');
    libraryRoot = p.join(sandbox.path, 'lib');
    Directory(p.join(libraryRoot, 'db')).createSync(recursive: true);
    dbPath = p.join(libraryRoot, 'db', 'mdiary.sqlite');
    setupDb = AppDatabase.open(dbPath);
    setupEntries = EntryRepository(setupDb);
    setupAttachments = AttachmentRepository(setupDb);
    setupTags = TagRepository(setupDb);
    setupStore = AttachmentStore(
      Directory(p.join(libraryRoot, 'attachments')),
      blobs: setupAttachments,
    );
  });

  tearDown(() {
    roRag?.close();
    roRag = null;
    roDb?.dispose();
    roDb = null;
    setupRag?.close();
    setupRag = null;
    setupDb.dispose();
    if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
  });

  /// 种数据并以只读连接构建 server（模拟 app 正在运行时 agent 接入）。
  Future<McpServer> buildServer({
    bool withRag = true,
    bool withSoul = false,
    bool reportFileOnly = false,
  }) async {
    final entry = setupEntries.create(
      deviceId: 'd',
      date: DateTime(2026, 11, 1),
      title: '杭州',
      body: '西湖边走了很久。',
    );
    setupTags.setTags(entry.id, <String>['旅行', '杭州']);
    final bytes = Uint8List.fromList(<int>[1, 2, 3]);
    final blob = await setupStore.storeBytes(bytes, '西湖.png');
    setupAttachments.insert(
      entryId: entry.id,
      sha256: blob.sha256,
      filename: '西湖.png',
      mime: 'image/png',
      sizeBytes: bytes.length,
    );

    final ragDir = Directory(p.join(libraryRoot, 'rag'))
      ..createSync(recursive: true);
    if (withRag) {
      setupRag = RagService.open(
        libraryRoot: libraryRoot,
        entries: setupEntries,
        attachments: setupAttachments,
        tags: setupTags,
        store: setupStore,
        embedder: HashingEmbedder(dimension: 32),
      );
      await setupRag!.reindex();
      if (!reportFileOnly) {
        setupRag!.database.upsertReport(
          date: '2026-11-01',
          markdown: '# 日报\n今天写了杭州。',
          model: 'fake',
        );
      }
    }
    if (reportFileOnly) {
      Directory(p.join(ragDir.path, 'reports')).createSync(recursive: true);
      File(p.join(ragDir.path, 'reports', '2026-11-01.md'))
          .writeAsStringSync('# 日报（文件）\n今天写了杭州。');
    }
    if (withSoul) {
      File(p.join(ragDir.path, 'soul.md')).writeAsStringSync('# soul\n这个人喜欢走路。');
    }

    roRag?.close();
    roRag = null;
    roDb?.dispose();
    roDb = null;
    roDb = AppDatabase(sqlite3.open(dbPath, mode: OpenMode.readOnly));
    final entries = EntryRepository(roDb!);
    final attachments = AttachmentRepository(roDb!);
    final tags = TagRepository(roDb!);
    final store = AttachmentStore(
      Directory(p.join(libraryRoot, 'attachments')),
      blobs: attachments,
    );
    roRag = withRag
        ? RagService.openReadOnly(
            libraryRoot: libraryRoot,
            entries: entries,
            attachments: attachments,
            tags: tags,
            store: store,
            embedder: HashingEmbedder(dimension: 32),
          )
        : null;
    return McpServer(
      libraryRoot: libraryRoot,
      entries: entries,
      attachments: attachments,
      tags: tags,
      store: store,
      rag: roRag,
    );
  }

  Future<Map<String, Object?>> call(
    McpServer server,
    String name, [
    Map<String, Object?> args = const <String, Object?>{},
  ]) async {
    final response = await server.handle(<String, Object?>{
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'tools/call',
      'params': <String, Object?>{'name': name, 'arguments': args},
    });
    return response!['result']! as Map<String, Object?>;
  }

  String textOf(Map<String, Object?> result) =>
      ((result['content']! as List<Object?>).first! as Map<String, Object?>)['text']!
          as String;

  test('initialize 握手：版本协商 / serverInfo / tools 能力；通知不回包', () async {
    final server = await buildServer();
    final response = await server.handle(<String, Object?>{
      'jsonrpc': '2.0',
      'id': 0,
      'method': 'initialize',
      'params': <String, Object?>{'protocolVersion': '2025-06-18'},
    });
    final result = response!['result']! as Map<String, Object?>;
    expect(result['protocolVersion'], '2025-06-18');
    expect(
      (result['serverInfo']! as Map<String, Object?>)['name'],
      'mdiary',
    );
    expect(result['capabilities'], isNotNull);

    final notification = await server.handle(<String, Object?>{
      'jsonrpc': '2.0',
      'method': 'notifications/initialized',
    });
    expect(notification, isNull);

    final unknown = await server.handle(<String, Object?>{
      'jsonrpc': '2.0',
      'id': 2,
      'method': 'resources/list',
    });
    expect(
      (unknown!['error']! as Map<String, Object?>)['code'],
      -32601,
    );
  }, skip: skip);

  test('tools/list：只读 6 工具，均带 inputSchema', () async {
    final server = await buildServer();
    final response = await server.handle(<String, Object?>{
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'tools/list',
    });
    final tools =
        (response!['result']! as Map<String, Object?>)['tools']! as List<Object?>;
    expect(tools.length, 6);
    for (final tool in tools.cast<Map<String, Object?>>()) {
      expect(tool['inputSchema'], isNotNull);
      expect(tool['description'], isNotEmpty);
    }
    expect(
      tools.cast<Map<String, Object?>>().map((t) => t['name']),
      containsAll(<String>[
        'search_diary',
        'get_entry',
        'get_attachment',
        'get_soul',
        'get_daily_report',
        'list_tags',
      ]),
    );
  }, skip: skip);

  test('search_diary：命中日记与附件；未知工具报 -32602', () async {
    final server = await buildServer();
    final result = await call(server, 'search_diary', <String, Object?>{
      'query': '西湖',
      'k': 5,
    });
    expect(result['isError'], isNull);
    final payload =
        jsonDecode(textOf(result)) as Map<String, Object?>;
    final hits = payload['hits']! as List<Object?>;
    expect(hits, isNotEmpty);
    expect(
      hits.cast<Map<String, Object?>>().map((h) => h['kind']),
      contains('entry'),
    );

    final unknown = await server.handle(<String, Object?>{
      'jsonrpc': '2.0',
      'id': 3,
      'method': 'tools/call',
      'params': <String, Object?>{'name': 'drop_table'},
    });
    expect(
      (unknown!['error']! as Map<String, Object?>)['code'],
      -32602,
    );
  }, skip: skip);

  test('search_diary：索引未建立 → isError 并给出重建指引', () async {
    final server = await buildServer(withRag: false);
    final result = await call(server, 'search_diary', <String, Object?>{
      'query': '西湖',
    });
    expect(result['isError'], true);
    expect(textOf(result), contains('重建索引'));
  }, skip: skip);

  test('get_entry：按 date / id 取全文；回收站与不存在 → isError', () async {
    final server = await buildServer();
    final byDate = await call(server, 'get_entry', <String, Object?>{
      'date': '2026-11-01',
    });
    final entry = jsonDecode(textOf(byDate)) as Map<String, Object?>;
    expect(entry['title'], '杭州');
    expect(entry['body_md'], contains('西湖'));
    expect(entry['tags'], containsAll(<String>['旅行', '杭州']));
    expect((entry['attachments']! as List<Object?>).length, 1);

    final byId = await call(server, 'get_entry', <String, Object?>{
      'id': entry['id'],
    });
    expect(
      (jsonDecode(textOf(byId)) as Map<String, Object?>)['id'],
      entry['id'],
    );

    setupEntries.softDelete(entry['id']! as String);
    final deleted = await call(server, 'get_entry', <String, Object?>{
      'id': entry['id'],
    });
    expect(deleted['isError'], true);

    final missing = await call(server, 'get_entry', <String, Object?>{
      'date': '1999-01-01',
    });
    expect(missing['isError'], true);

    final badDate = await call(server, 'get_entry', <String, Object?>{
      'date': '2026/11/01',
    });
    expect(badDate['isError'], true);
  }, skip: skip);

  test('get_attachment：返回元数据与可用缓存路径', () async {
    final server = await buildServer();
    final entry = jsonDecode(
      textOf(await call(server, 'get_entry', <String, Object?>{
        'date': '2026-11-01',
      })),
    ) as Map<String, Object?>;
    final attId =
        ((entry['attachments']! as List<Object?>).first! as Map<String, Object?>)['id'];
    final result = await call(server, 'get_attachment', <String, Object?>{
      'id': attId,
    });
    final att = jsonDecode(textOf(result)) as Map<String, Object?>;
    expect(att['filename'], '西湖.png');
    expect(att['mime'], 'image/png');
    final cachePath = att['cache_path']! as String;
    expect(File(cachePath).existsSync(), isTrue);

    final missing = await call(server, 'get_attachment', <String, Object?>{
      'id': 'nope',
    });
    expect(missing['isError'], true);
  }, skip: skip);

  test('get_soul：有文件返回全文', () async {
    final server = await buildServer(withSoul: true);
    final result = await call(server, 'get_soul');
    expect(textOf(result), contains('这个人喜欢走路'));
  }, skip: skip);

  test('get_soul：无文件 isError 并给出生成指引', () async {
    final server = await buildServer();
    final missing = await call(server, 'get_soul');
    expect(missing['isError'], true);
    expect(textOf(missing), contains('rag_soul'));
  }, skip: skip);

  test('get_daily_report：优先读 report 表', () async {
    final server = await buildServer();
    final fromTable = await call(server, 'get_daily_report', <String, Object?>{
      'date': '2026-11-01',
    });
    expect(textOf(fromTable), contains('今天写了杭州'));
  }, skip: skip);

  test('get_daily_report：表里没有时回落 reports/ 文件', () async {
    final server = await buildServer(reportFileOnly: true);
    final fromFile = await call(server, 'get_daily_report', <String, Object?>{
      'date': '2026-11-01',
    });
    expect(textOf(fromFile), contains('日报（文件）'));
  }, skip: skip);

  test('get_daily_report：缺失 isError', () async {
    final server = await buildServer();
    final missing = await call(server, 'get_daily_report', <String, Object?>{
      'date': '1999-01-01',
    });
    expect(missing['isError'], true);
  }, skip: skip);

  test('list_tags：按篇数降序', () async {
    final server = await buildServer();
    final payload =
        jsonDecode(textOf(await call(server, 'list_tags'))) as Map<String, Object?>;
    final tags = (payload['tags']! as List<Object?>).cast<Map<String, Object?>>();
    expect(tags.map((t) => t['name']), containsAll(<String>['旅行', '杭州']));
    expect(tags.first['count'], 1);
  }, skip: skip);

  test('只读边界：MCP 连接写库直接抛错', () async {
    await buildServer();
    expect(
      () => roDb!.raw.execute(
        "INSERT INTO app_meta (key, value) VALUES ('x', 'y')",
      ),
      throwsA(isA<SqliteException>()),
    );
  }, skip: skip);
}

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
