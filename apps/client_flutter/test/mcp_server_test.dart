@TestOn('windows')
library;

import 'dart:convert';
import 'dart:ffi' hide Size;
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/agent/tool_registry.dart';
import 'package:mdiary/data/attachment_repository.dart';
import 'package:mdiary/data/attachment_store.dart';
import 'package:mdiary/data/database.dart';
import 'package:mdiary/data/entry_repository.dart';
import 'package:mdiary/data/tag_repository.dart';
import 'package:mdiary/rag/answer.dart';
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
    bool allowWrite = false,
    bool allowWeb = false,
    Answerer? answerer,
    Future<String> Function(String)? completer,
    int agentMaxSteps = 3,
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
      setupRag?.close();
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
      allowWrite: allowWrite,
      allowWeb: allowWeb,
      answerer: answerer,
      completer: completer,
      agentMaxSteps: agentMaxSteps,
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
    expect(tools.length, 8, reason: '只读 6 + ask_diary + agent_ask');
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

  test('get_entry：正文默认分页 6000，offset 续读，max_chars=0 全文', () async {
    final server = await buildServer();
    final long = setupEntries.create(
      deviceId: 'd',
      date: DateTime(2026, 11, 2),
      title: '长文',
      body: '字' * 15000,
    );
    final first = jsonDecode(
      textOf(await call(server, 'get_entry', <String, Object?>{'id': long.id})),
    ) as Map<String, Object?>;
    expect((first['body_md']! as String).length, 6000);
    expect(first['body_total_chars'], 15000);
    expect(first['body_offset'], 0);
    expect(first['body_truncated'], true);
    expect(first['body_next_offset'], 6000);

    final second = jsonDecode(
      textOf(await call(server, 'get_entry', <String, Object?>{
        'id': long.id,
        'offset': first['body_next_offset'],
      })),
    ) as Map<String, Object?>;
    expect((second['body_md']! as String).length, 6000);
    expect(second['body_offset'], 6000);
    expect(second['body_next_offset'], 12000);

    final last = jsonDecode(
      textOf(await call(server, 'get_entry', <String, Object?>{
        'id': long.id,
        'offset': 12000,
      })),
    ) as Map<String, Object?>;
    expect((last['body_md']! as String).length, 3000);
    expect(last['body_truncated'], false);
    expect(last.containsKey('body_next_offset'), false);

    final full = jsonDecode(
      textOf(await call(server, 'get_entry', <String, Object?>{
        'id': long.id,
        'max_chars': 0,
      })),
    ) as Map<String, Object?>;
    expect((full['body_md']! as String).length, 15000);
    expect(full['body_truncated'], false);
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

  test('tools/list：默认含 ask_diary/agent_ask，不含写入；--allow-write 才含', () async {
    final readOnly = await buildServer();
    final names = (await readOnly.handle(<String, Object?>{
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'tools/list',
        }))!['result']! as Map<String, Object?>;
    final list = (names['tools']! as List<Object?>)
        .cast<Map<String, Object?>>()
        .map((t) => t['name'])
        .toList();
    expect(list, containsAll(<String>['ask_diary', 'agent_ask']));
    expect(list, isNot(contains('create_entry')));

    final writable = await buildServer(allowWrite: true);
    final list2 = ((await writable.handle(<String, Object?>{
              'jsonrpc': '2.0',
              'id': 2,
              'method': 'tools/list',
            }))!['result']! as Map<String, Object?>)['tools']! as List<Object?>;
    expect(
      list2.cast<Map<String, Object?>>().map((t) => t['name']),
      containsAll(<String>['create_entry', 'append_entry']),
    );
  }, skip: skip);

  test('ask_diary：检索+模型综合回答（stub 模型）', () async {
    final server = await buildServer(answerer: _StubAnswerer());
    final result = await call(server, 'ask_diary', <String, Object?>{
      'question': '去了哪里',
    });
    expect(result['isError'], isNull);
    final payload = jsonDecode(textOf(result)) as Map<String, Object?>;
    expect(payload['answer'], contains('西湖'));
    expect(payload['sources'], isNotEmpty);
  }, skip: skip);

  test('agent_ask：工具循环两步后给最终回答；越权工具报错', () async {
    var step = 0;
    final server = await buildServer(
      completer: (prompt) async {
        step++;
        return step == 1
            ? '{"tool":"search_diary","args":{"query":"西湖"}}'
            : '{"answer":"最终回答"}';
      },
    );
    final result = await call(server, 'agent_ask', <String, Object?>{
      'question': '去了哪里',
    });
    expect(textOf(result), '最终回答');
    expect(step, 2);

    final bad = await buildServer(
      completer: (prompt) async => '{"tool":"create_entry","args":{}}',
    );
    final denied = await call(bad, 'agent_ask', <String, Object?>{
      'question': '写一篇',
    });
    expect(denied['isError'], true);
  }, skip: skip);

  test('写入工具：默认拒绝；allowWrite + 读写连接才落库', () async {
    final gated = await buildServer();
    final denied = await gated.handle(<String, Object?>{
      'jsonrpc': '2.0',
      'id': 9,
      'method': 'tools/call',
      'params': <String, Object?>{
        'name': 'create_entry',
        'arguments': <String, Object?>{'title': 't', 'body': 'b'},
      },
    });
    expect(denied!['error'], isNotNull, reason: '未开启写入时工具不存在');
    expect(
      (denied['error']! as Map<String, Object?>)['code'],
      -32602,
    );

    final writable = McpServer(
      libraryRoot: libraryRoot,
      entries: setupEntries,
      attachments: setupAttachments,
      tags: setupTags,
      store: setupStore,
      allowWrite: true,
    );
    final created = await call(writable, 'create_entry', <String, Object?>{
      'title': 'MCP 写的',
      'body': '正文',
      'date': '2026-12-08',
    });
    final id = (jsonDecode(textOf(created)) as Map<String, Object?>)['id']! as String;
    expect(setupEntries.findById(id)?.title, 'MCP 写的');
    final appended = await call(writable, 'append_entry', <String, Object?>{
      'id': id,
      'text': '追加一段',
    });
    expect(appended['isError'], isNull);
    expect(setupEntries.findById(id)?.bodyMd, contains('追加一段'));
  }, skip: skip);

  test('web 工具：默认门禁；开启后 save_material 落材料文件夹', () async {
    final gated = await buildServer();
    final denied = await gated.handle(<String, Object?>{
      'jsonrpc': '2.0',
      'id': 5,
      'method': 'tools/call',
      'params': <String, Object?>{
        'name': 'web_search',
        'arguments': <String, Object?>{'query': 'x'},
      },
    });
    expect(denied!['error'], isNotNull);

    final db = AppDatabase.open(p.join(sandbox.path, 'web.sqlite'));
    final entries = EntryRepository(db);
    final attachments = AttachmentRepository(db);
    final tags = TagRepository(db);
    final store = AttachmentStore(
      Directory(p.join(sandbox.path, 'att-web')),
      blobs: attachments,
    );
    final server = McpServer(
      libraryRoot: sandbox.path,
      entries: entries,
      attachments: attachments,
      tags: tags,
      store: store,
      allowWeb: true,
    );
    final saved = await call(server, 'save_material', <String, Object?>{
      'name': 'dart 教程',
      'text': '# Dart\n异步基础',
    });
    expect(saved['isError'], isNull);
    final payload = jsonDecode(textOf(saved)) as Map<String, Object?>;
    expect(File(payload['path']! as String).existsSync(), isTrue);
    expect(payload['folder'], contains('materials'));
    db.dispose();
  }, skip: skip);

  test('update_block：门禁 + 替换第 n 个模块块', () async {
    final db = AppDatabase.open(p.join(sandbox.path, 'blk.sqlite'));
    final entries = EntryRepository(db);
    final attachments = AttachmentRepository(db);
    final tags = TagRepository(db);
    final store = AttachmentStore(
      Directory(p.join(sandbox.path, 'att-blk')),
      blobs: attachments,
    );
    final entry = entries.create(deviceId: 'd', title: '导览');
    entries.saveContent(
      entry.id,
      body: '```mdiary-todo\n{"items":[]}\n```\n中段\n'
          '```mdiary-todo\n{"items":[{"id":"1","text":"旧"}]}\n```\n',
    );
    final gated = McpServer(
      libraryRoot: sandbox.path,
      entries: entries,
      attachments: attachments,
      tags: tags,
      store: store,
    );
    final denied = await gated.handle(<String, Object?>{
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'tools/call',
      'params': <String, Object?>{
        'name': 'update_block',
        'arguments': <String, Object?>{
          'entry_id': entry.id,
          'lang': 'mdiary-todo',
          'json': '{"items":[]}',
        },
      },
    });
    expect(denied!['error'], isNotNull);

    final server = McpServer(
      libraryRoot: sandbox.path,
      entries: entries,
      attachments: attachments,
      tags: tags,
      store: store,
      allowWrite: true,
    );
    final result = await call(server, 'update_block', <String, Object?>{
      'entry_id': entry.id,
      'lang': 'mdiary-todo',
      'index': 1,
      'json': '{"items":[{"id":"1","text":"新","done":true}]}',
    });
    expect(result['isError'], isNull);
    final body = entries.findById(entry.id)!.bodyMd;
    expect(body, contains('"text":"新"'));
    expect(body, contains('中段'));
    expect(body.indexOf('"items":[]'), lessThan(body.indexOf('中段')));
    db.dispose();
  }, skip: skip);

  test('parseDuckDuckGo：标题/直链/摘要与 uddg 解码', () {
    const html =
        '<a rel="nofollow" class="result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fexample.com%2Fa&amp;rut=x">Title <b>A</b></a>'
        '<a class="result__snippet" href="#">Snippet <b>one</b></a>';
    final results = McpServer.parseDuckDuckGo(html);
    expect(results.length, 1);
    expect(results.single['url'], 'https://example.com/a');
    expect(results.single['title'], 'Title A');
    expect(results.single['snippet'], 'Snippet one');
  });

  test('只读边界：MCP 连接写库直接抛错', () async {
    await buildServer();
    expect(
      () => roDb!.raw.execute(
        "INSERT INTO app_meta (key, value) VALUES ('x', 'y')",
      ),
      throwsA(isA<SqliteException>()),
    );
  }, skip: skip);

  test('工具目录与注册表同源：注册表里的工具 MCP 全都能列出', () async {
    final server = await buildServer(allowWrite: true, allowWeb: true);
    final list = await server.handle(<String, Object?>{
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'tools/list',
    });
    final tools =
        ((list!['result']! as Map<String, Object?>)['tools']! as List)
            .cast<Map<String, Object?>>();
    final names = tools.map((tool) => tool['name']).toList();
    expect(names.toSet().length, names.length, reason: '工具名不应重复');
    // app_* 与技能执行都依赖应用内会话（询问单/确认），MCP 进程故意不暴露。
    final sharedNames = ToolRegistry.standard().mcpNames;
    expect(names, containsAll(sharedNames));
    expect(names.where((name) => '$name'.startsWith('app_')), isEmpty);
    for (final tool in tools) {
      expect(tool['inputSchema'], isNotNull, reason: '${tool['name']} 缺 schema');
      expect('${tool['description'] ?? ''}', isNotEmpty);
    }

    // 新增的 web_fetch：schema 与注册表一致（required url）。
    final fetch = tools.firstWhere((tool) => tool['name'] == 'web_fetch');
    final fetchSchema = fetch['inputSchema']! as Map<String, Object?>;
    expect(fetchSchema['required'], <String>['url']);
    expect(
      (fetchSchema['properties']! as Map<String, Object?>).keys,
      containsAll(<String>['url', 'max_chars']),
    );

    // app_* 分支已移除：MCP 进程里没有命令宿主，这些名字不再出现。
    expect(names, isNot(contains('app_status')));
    final closedCall = await server.handle(<String, Object?>{
      'jsonrpc': '2.0',
      'id': 2,
      'method': 'tools/call',
      'params': <String, Object?>{
        'name': 'app_status',
        'arguments': <String, Object?>{},
      },
    });
    expect(
      (closedCall!['error']! as Map<String, Object?>)['message'],
      contains('Unknown tool'),
    );
  }, skip: skip);

  test('tools/list：update_block 只在 --allow-write 下出现', () async {
    Future<Iterable<Object?>> listNames(McpServer server) async {
      final response = await server.handle(<String, Object?>{
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/list',
      });
      return ((response!['result']! as Map<String, Object?>)['tools']! as List)
          .cast<Map<String, Object?>>()
          .map((tool) => tool['name']);
    }

    expect(await listNames(await buildServer()), isNot(contains('update_block')));
    expect(
      await listNames(await buildServer(allowWrite: true)),
      contains('update_block'),
    );
  }, skip: skip);
}

class _StubAnswerer implements Answerer {
  @override
  String get modelId => 'stub';

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<String> complete(String prompt) async => '{"queries":["西湖"]}';

  @override
  Stream<String> streamAnswer({
    required String question,
    required List<AnswerSource> sources,
    List<AnswerTurn> history = const <AnswerTurn>[],
  }) async* {
    yield '去了西湖边散步。[2026-11-01-杭州]';
  }

  @override
  Stream<String> streamPrompt(String prompt) async* {
    yield 'stub';
  }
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
