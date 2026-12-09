// MCP server（stdio）：把日记库以只读工具暴露给通用 agent（Qwen Code / Claude / DSH）。
//
// 用法：
//   dart run tool/mcp_server.dart --root <库目录> [--model bge-m3] [--base-url <url>]
//
// `--root` 可以是库目录（含 mdiary.sqlite）或数据目录（含 db/mdiary.sqlite）。
// stdout 只走 JSON-RPC（换行分隔），日志一律 stderr。
// agent 侧配置与工具说明见 docs/agent-integration.md。
import 'dart:convert';
import 'dart:ffi' hide Size;
import 'dart:io';

import 'package:mdiary/data/attachment_repository.dart';
import 'package:mdiary/data/attachment_store.dart';
import 'package:mdiary/data/database.dart';
import 'package:mdiary/data/entry_repository.dart';
import 'package:mdiary/data/tag_repository.dart';
import 'package:mdiary/rag/agent_config.dart';
import 'package:mdiary/rag/answer.dart';
import 'package:mdiary/rag/embedder.dart';
import 'package:mdiary/rag/mcp_server.dart';
import 'package:mdiary/rag/model_registry.dart';
import 'package:mdiary/rag/rag_service.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/open.dart';
import 'package:sqlite3/sqlite3.dart';

Future<void> main(List<String> args) async {
  String? root;
  var model = 'bge-m3';
  var baseUrl = 'http://127.0.0.1:11434';
  var fakeEmbedder = false;
  var allowWrite = false;
  for (var i = 0; i < args.length; i++) {
    String next() {
      if (i + 1 >= args.length) {
        stderr.writeln('${args[i]} 缺少参数');
        exit(1);
      }
      return args[++i];
    }

    switch (args[i]) {
      case '--root':
        root = next();
      case '--model':
        model = next();
      case '--base-url':
        baseUrl = next();
      case '--fake-embedder':
        fakeEmbedder = true;
      case '--allow-write':
        allowWrite = true;
      case '--help':
      case '-h':
        stderr.writeln(_usage);
        exit(0);
      default:
        stderr.writeln('未知参数：${args[i]}\n$_usage');
        exit(1);
    }
  }
  if (root == null) {
    stderr.writeln(_usage);
    exit(1);
  }

  _loadSqlite3();
  final dbFile = _locateDatabase(p.canonicalize(root));
  if (dbFile == null) {
    stderr.writeln('找不到数据库：$root 下没有 mdiary.sqlite 或 db/mdiary.sqlite');
    exit(1);
  }
  final libraryRoot = p.dirname(dbFile);

  // 默认只读打开：不迁移、不写 PRAGMA；app 在写时 WAL 允许并发读。
  // --allow-write 时才用读写连接（create_entry/append_entry）。
  final db = AppDatabase(
    sqlite3.open(
      dbFile,
      mode: allowWrite ? OpenMode.readWrite : OpenMode.readOnly,
    ),
  );
  final entries = EntryRepository(db);
  final attachmentRepo = AttachmentRepository(db);
  final tags = TagRepository(db);
  final store = AttachmentStore(
    Directory(p.join(libraryRoot, 'attachments')),
    blobs: attachmentRepo,
  );
  final rag = RagService.openReadOnly(
    libraryRoot: libraryRoot,
    entries: entries,
    attachments: attachmentRepo,
    tags: tags,
    store: store,
    embedder: fakeEmbedder
        ? HashingEmbedder()
        : OllamaEmbedder(baseUrl: baseUrl, model: model),
  );
  // models.json / agents.json 在数据根（库目录的上一层，若库目录叫 db）。
  final dataRoot = p.basename(libraryRoot) == 'db'
      ? p.dirname(libraryRoot)
      : libraryRoot;
  final registry = ModelRegistryStore(
    path: p.join(dataRoot, 'models.json'),
  ).load();
  final chatProfile = registry.profileFor(ModelRole.chat);
  final answerer = (chatProfile != null && !chatProfile.isCloud)
      ? OllamaAnswerer(
          model: chatProfile.model,
          baseUrl: chatProfile.baseUrl,
          temperature: chatProfile.temperature,
          numCtx: chatProfile.numCtx,
        )
      : OllamaAnswerer(baseUrl: baseUrl);
  final agentConfig = AgentConfigStore(
    path: p.join(dataRoot, 'agents.json'),
  ).load();
  final server = McpServer(
    libraryRoot: libraryRoot,
    entries: entries,
    attachments: attachmentRepo,
    tags: tags,
    store: store,
    rag: rag,
    allowWrite: allowWrite,
    allowWeb: agentConfig.allowWebSearch,
    answerer: answerer,
    completer: answerer.complete,
    agentMaxSteps: agentConfig.maxSteps,
  );
  stderr.writeln(
    'mdiary-mcp ready: $libraryRoot（${allowWrite ? '读写' : '只读'}；'
    'RAG 索引${rag == null ? '未建立' : '就绪'}）',
  );

  await for (final line
      in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
    if (line.trim().isEmpty) continue;
    Object? id;
    try {
      final decoded = jsonDecode(line);
      if (decoded is! Map<String, Object?>) {
        stdout.writeln(
          jsonEncode(<String, Object?>{
            'jsonrpc': '2.0',
            'id': null,
            'error': <String, Object?>{
              'code': -32700,
              'message': 'Parse error',
            },
          }),
        );
        continue;
      }
      id = decoded['id'];
      final response = await server.handle(decoded);
      if (response != null) stdout.writeln(jsonEncode(response));
    } on Object catch (error) {
      stdout.writeln(
        jsonEncode(<String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'error': <String, Object?>{
            'code': -32603,
            'message': 'Internal error: $error',
          },
        }),
      );
    }
  }

  rag?.close();
  db.dispose();
}

String? _locateDatabase(String root) {
  final direct = File(p.join(root, 'mdiary.sqlite'));
  if (direct.existsSync()) return direct.path;
  final nested = File(p.join(root, 'db', 'mdiary.sqlite'));
  if (nested.existsSync()) return nested.path;
  return null;
}

void _loadSqlite3() {
  if (!Platform.isWindows) return;
  final fromEnv = Platform.environment['MDIARY_SQLITE_DLL'];
  final candidates = <String>[
    ?fromEnv,
    'sqlite3.dll',
    'build/windows/x64/runner/Release/sqlite3.dll',
    'build/windows/x64/runner/Debug/sqlite3.dll',
  ];
  for (final candidate in candidates) {
    if (File(candidate).existsSync()) {
      open.overrideFor(
        OperatingSystem.windows,
        () => DynamicLibrary.open(File(candidate).absolute.path),
      );
      return;
    }
  }
}

const String _usage = '''
MDiary MCP server（stdio，只读）

  dart run tool/mcp_server.dart --root <库目录> [--model bge-m3] [--base-url <url>]

参数：
  --root <dir>        库目录（含 mdiary.sqlite）或数据目录（含 db/mdiary.sqlite）
  --model <name>      检索用 Ollama embedding 模型，默认 bge-m3
  --base-url <url>    Ollama 地址，默认 http://127.0.0.1:11434
  --fake-embedder     哈希向量自检（不联网，语义质量差）
  --allow-write       启用 create_entry / append_entry（默认只读）

stdout 只输出 JSON-RPC；日志在 stderr。工具：search_diary / get_entry /
get_attachment / get_soul / get_daily_report / list_tags / ask_diary /
agent_ask（+ --allow-write 时 create_entry / append_entry）。
''';
