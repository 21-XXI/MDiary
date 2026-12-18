import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../data/attachment_repository.dart';
import '../data/attachment_store.dart';
import '../data/entry_repository.dart';
import '../data/models.dart';
import '../data/tag_repository.dart';
import 'agent_loop.dart';
import 'answer.dart';
import 'chat.dart';
import 'llama_client.dart';
import 'rag_service.dart';
import 'study_planner.dart';
import 'web_tools.dart' as web;

/// MCP server（JSON-RPC 2.0 over stdio）：把日记库以**只读工具**暴露给通用 agent。
///
/// 协议与工具逻辑在本文件（可单测）；stdin/stdout 接线在 `tool/mcp_server.dart`。
/// 只读边界：日记库与索引库都以只读连接打开；唯一副作用是 `get_attachment`
/// 可能重建附件磁盘缓存（缓存本就设计为可重建，不触碰数据库）。
/// 隐私：回收站条目不可见；错误消息不含日记正文。
class McpServer {
  McpServer({
    required this.libraryRoot,
    required this.entries,
    required this.attachments,
    required this.tags,
    required this.store,
    this.rag,
    this.allowWrite = false,
    this.allowWeb = false,
    this.answerer,
    this.completer,
    this.agentMaxSteps = 3,
  });

  final String libraryRoot;
  final EntryRepository entries;
  final AttachmentRepository attachments;
  final TagRepository tags;
  final AttachmentStore store;

  /// 索引不存在时为 null：search_diary / get_daily_report 的表路径降级或报错。
  final RagService? rag;

  /// 写入工具（create_entry/append_entry）默认关闭；CLI --allow-write 显式开启。
  final bool allowWrite;

  /// 联网搜索工具（web_search/save_material）默认关闭；agents.json allow_web_search。
  final bool allowWeb;

  /// ask_diary / agent_ask 用的模型（默认内置引擎）；测试可注入。
  final Answerer? answerer;
  final Future<String> Function(String prompt)? completer;

  /// agent_ask 工具循环步数上限。
  final int agentMaxSteps;

  static const String defaultProtocolVersion = '2024-11-05';
  static const Set<String> knownProtocolVersions = <String>{
    '2024-11-05',
    '2025-03-26',
    '2025-06-18',
  };

  /// MCP 接口自身的版本（与 app 版本独立）。
  static const String serverVersion = '1.0.0';

  /// 处理一条 JSON-RPC 消息。通知（无 id）返回 null，不产生响应。
  Future<Map<String, Object?>?> handle(Map<String, Object?> message) async {
    final id = message['id'];
    final method = message['method'];
    if (method is! String) {
      return id == null ? null : _error(id, -32600, 'Invalid Request');
    }
    final params = message['params'];
    final args = params is Map<String, Object?> ? params : <String, Object?>{};

    switch (method) {
      case 'initialize':
        final requested = args['protocolVersion'];
        final version =
            requested is String && knownProtocolVersions.contains(requested)
            ? requested
            : defaultProtocolVersion;
        return _result(id, <String, Object?>{
          'protocolVersion': version,
          'capabilities': <String, Object?>{'tools': <String, Object?>{}},
          'serverInfo': <String, Object?>{
            'name': 'mdiary',
            'version': serverVersion,
          },
          'instructions':
              'MDiary 日记库只读工具：混合检索日记与附件、取单篇全文、'
              '取附件本地路径、灵魂档案 soul.md、日报、标签表。数据全部留在本机。',
        });
      case 'notifications/initialized':
      case 'initialized':
        return null;
      case 'ping':
        return _result(id, <String, Object?>{});
      case 'tools/list':
        return _result(id, <String, Object?>{'tools': toolDescriptors});
      case 'tools/call':
        return _callTool(id, args);
      default:
        return id == null
            ? null
            : _error(id, -32601, 'Method not found: $method');
    }
  }

  Future<Map<String, Object?>?> _callTool(
    Object? id,
    Map<String, Object?> args,
  ) async {
    final name = args['name'];
    final rawArgs = args['arguments'];
    final toolArgs = rawArgs is Map<String, Object?>
        ? rawArgs
        : <String, Object?>{};
    if (name is! String || !_toolNames.contains(name)) {
      return _error(id, -32602, 'Unknown tool: $name');
    }
    try {
      final text = await _dispatch(name, toolArgs);
      return _result(id, <String, Object?>{
        'content': <Object?>[
          <String, Object?>{'type': 'text', 'text': text},
        ],
      });
    } on McpToolError catch (error) {
      return _result(id, <String, Object?>{
        'content': <Object?>[
          <String, Object?>{'type': 'text', 'text': error.message},
        ],
        'isError': true,
      });
    } on Object catch (error) {
      return _result(id, <String, Object?>{
        'content': <Object?>[
          <String, Object?>{'type': 'text', 'text': '工具执行失败：$error'},
        ],
        'isError': true,
      });
    }
  }

  Future<String> _dispatch(String name, Map<String, Object?> args) async {
    switch (name) {
      case 'search_diary':
        return _searchDiary(args);
      case 'get_entry':
        return _getEntry(args);
      case 'get_attachment':
        return _getAttachment(args);
      case 'get_soul':
        return _getSoul();
      case 'get_daily_report':
        return _getDailyReport(args);
      case 'list_tags':
        return _listTags();
      case 'ask_diary':
        return _askDiary(args);
      case 'agent_ask':
        return _agentAsk(args);
      case 'create_entry':
        return _createEntry(args);
      case 'append_entry':
        return _appendEntry(args);
      case 'plan_study':
        return _planStudy(args);
      case 'web_search':
        return _webSearch(args);
      case 'web_fetch':
        return _webFetch(args);
      case 'save_material':
        return _saveMaterial(args);
      case 'update_block':
        return _updateBlock(args);
    }
    throw McpToolError('Unknown tool: $name');
  }

  /// agent 改模块状态：替换第 index 个 ```lang 块内容（需 --allow-write）。
  String _updateBlock(Map<String, Object?> args) {
    if (!allowWrite) {
      throw McpToolError('写入未启用：MCP 启动加 --allow-write');
    }
    final id = args['entry_id'];
    final lang = args['lang'];
    final json = args['json'];
    var index = 0;
    if (args['index'] is num) index = (args['index']! as num).toInt();
    if (id is! String || lang is! String || json is! String) {
      throw McpToolError('entry_id / lang / json 必填');
    }
    final entry = entries.findById(id.trim());
    if (entry == null || entry.isDeleted) {
      throw McpToolError('条目不存在（或已在回收站）');
    }
    final body = entry.bodyMd;
    final lines = body.split('\n');
    var offset = 0;
    var seen = 0;
    int? start;
    int? end;
    for (var i = 0; i < lines.length; i++) {
      final trimmed = lines[i].trimLeft();
      if (trimmed.startsWith('```')) {
        final blockLang = trimmed.substring(3).trim();
        final blockStart = offset;
        var j = i + 1;
        var closed = false;
        while (j < lines.length) {
          if (lines[j].trimLeft().startsWith('```')) {
            closed = true;
            break;
          }
          j++;
        }
        if (closed) {
          var blockEnd = blockStart;
          for (var k = i; k <= j; k++) {
            blockEnd += lines[k].length + 1;
          }
          if (blockLang == lang) {
            if (seen == index) {
              start = blockStart;
              end = blockEnd > body.length ? body.length : blockEnd;
              break;
            }
            seen++;
          }
          offset = blockEnd;
          i = j;
          continue;
        }
      }
      offset += lines[i].length + 1;
    }
    if (start == null || end == null) {
      throw McpToolError('找不到第 $index 个 ```$lang 块');
    }
    final next = body.replaceRange(start, end, '```$lang\n$json\n```');
    entries.saveContent(entry.id, body: next);
    return jsonEncode(<String, Object?>{
      'id': entry.id,
      'lang': lang,
      'index': index,
    });
  }

  String get _dataRoot =>
      p.basename(libraryRoot) == 'db' ? p.dirname(libraryRoot) : libraryRoot;

  /// 联网搜索：与其它入口共用 `searchWeb`（Bing RSS → DDG 兜底），国内可达。
  Future<String> _webSearch(Map<String, Object?> args) async {
    if (!allowWeb) {
      throw McpToolError('联网搜索未启用：Agent 设置打开「联网搜索」');
    }
    final query = args['query'];
    if (query is! String || query.trim().isEmpty) {
      throw McpToolError('query 必填');
    }
    final k = args['k'] is num ? (args['k']! as num).toInt().clamp(1, 20) : 8;
    try {
      final hits = await web.searchWeb(query.trim(), k: k);
      final results = <Map<String, Object?>>[
        for (final hit in hits) hit.toJson(),
      ];
      if (args['with_text'] == true) {
        for (final result in results.take(3)) {
          final url = '${result['url'] ?? ''}';
          try {
            result['text'] = await web.fetchWebText(url, maxChars: 3000);
          } on Object catch (error) {
            result['text_error'] = '$error';
          }
        }
      }
      return jsonEncode(<String, Object?>{
        'query': query.trim(),
        'results': results,
      });
    } on web.WebUnavailable catch (error) {
      throw McpToolError('web_search 失败：${error.message}');
    }
  }

  /// 兼容旧调用：DuckDuckGo HTML 解析（现在委托 web_tools 的同一实现）。
  static List<Map<String, String>> parseDuckDuckGo(String html) =>
      <Map<String, String>>[
        for (final hit in web.parseDuckDuckGo(html))
          <String, String>{
            'url': hit.url,
            'title': hit.title,
            'snippet': hit.snippet,
          },
      ];

  /// 抓单页正文：与 `/资料` 组稿走同一套 `web.fetchWebText`（含反爬占位判定）。
  Future<String> _webFetch(Map<String, Object?> args) async {
    if (!allowWeb) {
      throw McpToolError('联网搜索未启用：Agent 设置打开「联网搜索」');
    }
    final url = args['url'];
    if (url is! String || url.trim().isEmpty) {
      throw McpToolError('缺少 url');
    }
    final raw = url.trim();
    if (!raw.startsWith('http://') && !raw.startsWith('https://')) {
      throw McpToolError('只支持 http/https 地址');
    }
    final maxChars = args['max_chars'] is num
        ? (args['max_chars']! as num).toInt().clamp(500, 20000)
        : 6000;
    try {
      final text = await web.fetchWebText(raw, maxChars: maxChars);
      return jsonEncode(<String, Object?>{
        'url': raw,
        'chars': text.length,
        'text': text,
      });
    } on web.WebUnavailable catch (error) {
      throw McpToolError('web_fetch 失败：${error.message}');
    }
  }

  /// 把搜到/整理的文本存成材料文件，返回所在文件夹（可直接喂 plan_study）。
  Future<String> _saveMaterial(Map<String, Object?> args) async {
    if (!allowWeb) {
      throw McpToolError('联网搜索未启用：Agent 设置打开「联网搜索」');
    }
    final name = args['name'];
    final text = args['text'];
    if (name is! String || text is! String || text.trim().isEmpty) {
      throw McpToolError('name 与 text 必填');
    }
    final safe = p.basename(name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '-'));
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final folder = Directory(p.join(_dataRoot, 'materials', '$stamp'));
    folder.createSync(recursive: true);
    final file = File(
      p.join(folder.path, safe.endsWith('.md') ? safe : '$safe.md'),
    );
    file.writeAsStringSync(text, flush: true);
    return jsonEncode(<String, Object?>{
      'path': file.path,
      'folder': folder.path,
    });
  }

  /// 学习资料 → 按日期的学习计划 → 导入**当前库**（需 --allow-write）。
  Future<String> _planStudy(Map<String, Object?> args) async {
    if (!allowWrite) {
      throw McpToolError('写入未启用：MCP 启动加 --allow-write');
    }
    final folder = args['folder'];
    final text = args['text'];
    final start = _parseDate(args['start_date'], 'start_date');
    var days = 7;
    if (args['days'] is num) days = (args['days']! as num).toInt();
    var hours = 2.0;
    if (args['hours_per_day'] is num) {
      hours = (args['hours_per_day']! as num).toDouble();
    }
    final planner = StudyPlanner(
      complete:
          completer ??
          (prompt) =>
              (answerer ?? LlamaAnswerer(model: 'qwen3-8b')).complete(prompt),
    );
    final plan = await planner.plan(
      directory: folder is String ? folder : null,
      text: text is String ? text : null,
      params: StudyPlanParams(
        startDate: start,
        days: days,
        hoursPerDay: hours,
        focus: args['focus'] is String ? args['focus']! as String : '',
      ),
    );
    final imported = <String>[];
    for (final day in plan.days) {
      final entry = entries.create(
        deviceId: 'mcp-plan',
        date: day.date,
        title: day.title,
        body: day.body,
      );
      tags.setTags(entry.id, day.tags);
      var body = day.body;
      for (final name in day.attachments) {
        final source = folder is String ? _findInFolder(folder, name) : null;
        if (source == null) continue;
        final blob = await store.storeFile(source.path);
        attachments.insert(
          entryId: entry.id,
          sha256: blob.sha256,
          filename: name,
          mime: 'application/octet-stream',
          sizeBytes: blob.sizeBytes,
        );
        // 图片才嵌入；非图片用链接，渲染端按文件卡片显示。
        final ref = 'assets/${blob.sha256}${blob.ext}';
        body = isImageFileName(name)
            ? '${body.trimRight()}\n\n![$name]($ref)'
            : '${body.trimRight()}\n\n[$name]($ref)';
      }
      for (final note in day.notes) {
        final blob = await store.storeBytes(
          Uint8List.fromList(utf8.encode(note.body)),
          note.filename,
        );
        attachments.insert(
          entryId: entry.id,
          sha256: blob.sha256,
          filename: note.filename,
          mime: 'text/x-mdiary-note',
          sizeBytes: blob.sizeBytes,
        );
        body =
            '${body.trimRight()}\n- [${note.filename}](assets/${blob.sha256}.md)';
      }
      if (body != day.body) entries.saveContent(entry.id, body: body);
      imported.add(ChunkerDate.format(day.date));
    }
    return jsonEncode(<String, Object?>{
      'imported': imported.length,
      'dates': imported,
      'warnings': plan.warnings,
    });
  }

  static File? _findInFolder(String folder, String name) {
    final root = Directory(folder);
    if (!root.existsSync()) return null;
    for (final entity in root.listSync(recursive: true, followLinks: false)) {
      if (entity is File && p.basename(entity.path) == name) return entity;
    }
    return null;
  }

  // ─────────────────────────── 综合回答 / agent 循环 / 写入 ───────────────────────────

  Future<String> _askDiary(Map<String, Object?> args) async {
    final question = args['question'];
    if (question is! String || question.trim().isEmpty) {
      throw McpToolError('question 必填（非空字符串）');
    }
    final service = rag;
    if (service == null) {
      throw McpToolError('RAG 索引未建立：先在应用里「重建索引」');
    }
    final reply = await RagChat(
      search: (query, k) => service.search(query, k: k),
      answerer: answerer ?? LlamaAnswerer(model: 'qwen3-8b'),
    ).ask(question: question.trim());
    final buffer = StringBuffer();
    await for (final chunk in reply.answer) {
      buffer.write(chunk);
    }
    return jsonEncode(<String, Object?>{
      'answer': buffer.toString(),
      'queries': reply.queries,
      'sources': <String>[for (final hit in reply.sources) hit.label],
    });
  }

  /// 受限工具循环（ReAct）：与应用内助手共用 [runAgentLoop]。
  Future<String> _agentAsk(Map<String, Object?> args) async {
    final question = args['question'];
    if (question is! String || question.trim().isEmpty) {
      throw McpToolError('question 必填（非空字符串）');
    }
    final complete =
        completer ??
        (prompt) =>
            (answerer ?? LlamaAnswerer(model: 'qwen3-8b')).complete(prompt);
    try {
      return await runAgentLoop(
        complete: complete,
        dispatch: (tool, toolArgs) => _dispatch(tool, toolArgs),
        allowedTools: _agentTools,
        question: question.trim(),
        maxSteps: agentMaxSteps,
        extraToolsProtocol: allowWeb
            ? ' / web_search{"query"} / save_material{"name","text"}'
            : '',
      );
    } on StateError catch (error) {
      throw McpToolError(error.message);
    }
  }

  String _createEntry(Map<String, Object?> args) {
    if (!allowWrite) {
      throw McpToolError('写入未启用：MCP 启动加 --allow-write');
    }
    final title = args['title'] is String ? args['title']! as String : '';
    final body = args['body'] is String ? args['body']! as String : '';
    final date = args['date'] == null
        ? DateTime.now()
        : _parseDate(args['date'], 'date');
    final entry = entries.create(
      deviceId: 'mcp',
      date: date,
      title: title,
      body: body,
    );
    return jsonEncode(<String, Object?>{
      'id': entry.id,
      'date': ChunkerDate.format(entry.entryDate),
    });
  }

  String _appendEntry(Map<String, Object?> args) {
    if (!allowWrite) {
      throw McpToolError('写入未启用：MCP 启动加 --allow-write');
    }
    final id = args['id'];
    final text = args['text'];
    if (id is! String || text is! String || text.trim().isEmpty) {
      throw McpToolError('id 与 text 必填');
    }
    final entry = entries.findById(id.trim());
    if (entry == null || entry.isDeleted) {
      throw McpToolError('条目不存在（或已在回收站）');
    }
    final saved = entries.saveContent(
      entry.id,
      body: '${entry.bodyMd.trimRight()}\n\n$text',
    );
    return jsonEncode(<String, Object?>{
      'id': saved.id,
      'updated_at': saved.updatedAt.toIso8601String(),
    });
  }

  // ─────────────────────────── 工具实现 ───────────────────────────

  Future<String> _searchDiary(Map<String, Object?> args) async {
    final query = args['query'];
    if (query is! String || query.trim().isEmpty) {
      throw McpToolError('query 必填（非空字符串）');
    }
    final service = rag;
    if (service == null) {
      throw McpToolError(
        'RAG 索引未建立：先在应用里「重建索引」，'
        '或 dart run tool/rag_search.dart --root <库目录> --reindex',
      );
    }
    var k = 5;
    final rawK = args['k'];
    if (rawK is num) k = rawK.toInt().clamp(1, 20);
    final hits = await service.search(query.trim(), k: k);
    return jsonEncode(<String, Object?>{
      'query': query.trim(),
      'hits': <Object?>[for (final hit in hits) hit.toJson()],
    });
  }

  String _getEntry(Map<String, Object?> args) {
    final id = args['id'];
    final date = args['date'];
    Entry? entry;
    if (id is String && id.trim().isNotEmpty) {
      entry = entries.findById(id.trim());
    } else if (date != null) {
      entry = entries.findLatestOn(_parseDate(date, 'date'));
    } else {
      throw McpToolError('id 与 date（YYYY-MM-DD）至少给一个');
    }
    if (entry == null || entry.isDeleted) {
      throw McpToolError('条目不存在（或已在回收站）');
    }
    final refs = attachments.listByEntry(entry.id);
    // 正文分页：默认 6000 字符，max_chars=0 取全文，offset 续读。
    final body = entry.bodyMd;
    final total = body.length;
    final maxChars = args['max_chars'] is num
        ? (args['max_chars'] as num).toInt().clamp(0, 1000000)
        : 6000;
    var offset = args['offset'] is num ? (args['offset'] as num).toInt() : 0;
    if (offset < 0) offset = 0;
    if (offset > total) offset = total;
    final end = maxChars == 0 || offset + maxChars >= total
        ? total
        : offset + maxChars;
    final truncated = end < total;
    return jsonEncode(<String, Object?>{
      'id': entry.id,
      'title': entry.title,
      'date': ChunkerDate.format(entry.entryDate),
      'body_md': body.substring(offset, end),
      'body_total_chars': total,
      'body_offset': offset,
      'body_truncated': truncated,
      if (truncated) 'body_next_offset': end,
      'tags': tags.tagsOf(entry.id),
      'pinned': entry.pinned,
      'rev': entry.rev,
      'created_at': entry.createdAt.toIso8601String(),
      'updated_at': entry.updatedAt.toIso8601String(),
      'attachments': <Object?>[
        for (final att in refs)
          <String, Object?>{
            'id': att.id,
            'filename': att.filename,
            'mime': att.mime,
            'size_bytes': att.sizeBytes,
            'ref': att.relativeRef,
          },
      ],
    });
  }

  String _getAttachment(Map<String, Object?> args) {
    final id = args['id'];
    if (id is! String || id.trim().isEmpty) {
      throw McpToolError('id 必填（附件 id，可从 get_entry / search_diary 获得）');
    }
    final att = attachments.findById(id.trim());
    if (att == null) throw McpToolError('附件不存在：$id');
    final ext = p.extension(att.filename).toLowerCase();
    String? cachePath;
    try {
      cachePath = store.pathFor(att.sha256, ext);
    } on Object {
      cachePath = null;
    }
    return jsonEncode(<String, Object?>{
      'id': att.id,
      'entry_id': att.entryId,
      'filename': att.filename,
      'mime': att.mime,
      'size_bytes': att.sizeBytes,
      'sha256': att.sha256,
      'ref': att.relativeRef,
      'cache_path': cachePath,
      if (cachePath == null) 'note': '缓存缺失且无法重建（字节缺失或目录不可写）',
    });
  }

  String _getSoul() {
    final file = File(p.join(libraryRoot, 'rag', 'soul.md'));
    if (!file.existsSync()) {
      throw McpToolError(
        'soul.md 尚未生成：在应用「档案」页生成，'
        '或 dart run tool/rag_soul.dart --root <库目录>',
      );
    }
    return file.readAsStringSync();
  }

  String _getDailyReport(Map<String, Object?> args) {
    final date = _parseDate(args['date'], 'date');
    final key = ChunkerDate.format(date);
    final fromTable = rag?.database.reportOf(key);
    if (fromTable != null && fromTable.isNotEmpty) return fromTable;
    final file = File(p.join(libraryRoot, 'rag', 'reports', '$key.md'));
    if (file.existsSync()) return file.readAsStringSync();
    throw McpToolError(
      '$key 没有日报：在应用「日报」页补全，'
      '或 dart run tool/rag_report.dart --root <库目录>',
    );
  }

  String _listTags() {
    final counts = tags.counts().entries.toList()
      ..sort((a, b) {
        final byCount = b.value.compareTo(a.value);
        return byCount != 0 ? byCount : a.key.compareTo(b.key);
      });
    return jsonEncode(<String, Object?>{
      'tags': <Object?>[
        for (final item in counts)
          <String, Object?>{'name': item.key, 'count': item.value},
      ],
    });
  }

  static DateTime _parseDate(Object? value, String field) {
    if (value is! String || !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value)) {
      throw McpToolError('$field 必须是 YYYY-MM-DD');
    }
    final parsed = DateTime.tryParse(value);
    if (parsed == null) throw McpToolError('$field 不是有效日期：$value');
    return DateTime(parsed.year, parsed.month, parsed.day);
  }

  // ─────────────────────────── 协议辅助 ───────────────────────────

  static Map<String, Object?> _result(
    Object? id,
    Map<String, Object?> result,
  ) => <String, Object?>{'jsonrpc': '2.0', 'id': id, 'result': result};

  static Map<String, Object?> _error(Object? id, int code, String message) =>
      <String, Object?>{
        'jsonrpc': '2.0',
        'id': id,
        'error': <String, Object?>{'code': code, 'message': message},
      };

  static const Set<String> _readToolNames = <String>{
    'search_diary',
    'get_entry',
    'get_attachment',
    'get_soul',
    'get_daily_report',
    'list_tags',
  };

  Set<String> get _toolNames => <String>{
    ..._readToolNames,
    'ask_diary',
    'agent_ask',
    if (allowWrite) ...<String>{
      'create_entry',
      'append_entry',
      'plan_study',
      'update_block',
    },
    if (allowWeb) ...<String>{'web_search', 'web_fetch', 'save_material'},
  };

  Set<String> get _agentTools => <String>{
    ..._readToolNames,
    if (allowWeb) ...<String>{'web_search', 'web_fetch', 'save_material'},
  };

  /// tools/list 的描述符（JSON Schema 入参）。
  List<Map<String, Object?>> get toolDescriptors => <Map<String, Object?>>[
    ..._readDescriptors,
    <String, Object?>{
      'name': 'ask_diary',
      'annotations': <String, Object?>{'readOnlyHint': true},
      'description':
          '综合回答：先混合检索再让模型带引用作答（JSON：answer/queries/sources）。'
          '需要内置引擎对话模型；比 search_diary 慢但直接给结论。',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'question': <String, Object?>{'type': 'string'},
        },
        'required': <String>['question'],
      },
    },
    <String, Object?>{
      'name': 'agent_ask',
      'annotations': <String, Object?>{'readOnlyHint': true},
      'description':
          '受限工具循环 agent：模型自主决定检索/取全文/读档案，最多 agentMaxSteps 步，'
          '返回最终中文回答。只允许只读工具。',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'question': <String, Object?>{'type': 'string'},
        },
        'required': <String>['question'],
      },
    },
    if (allowWrite) ...<Map<String, Object?>>[
      <String, Object?>{
        'name': 'create_entry',
        'annotations': <String, Object?>{'readOnlyHint': false},
        'description': '新建一篇日记（需 --allow-write）。返回 id 与日期。',
        'inputSchema': <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'title': <String, Object?>{'type': 'string'},
            'body': <String, Object?>{'type': 'string'},
            'date': <String, Object?>{
              'type': 'string',
              'description': 'YYYY-MM-DD',
            },
          },
        },
      },
      <String, Object?>{
        'name': 'append_entry',
        'annotations': <String, Object?>{'readOnlyHint': false},
        'description': '向已有日记正文追加一段（需 --allow-write）。',
        'inputSchema': <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'id': <String, Object?>{'type': 'string'},
            'text': <String, Object?>{'type': 'string'},
          },
          'required': <String>['id', 'text'],
        },
      },
      <String, Object?>{
        'name': 'plan_study',
        'annotations': <String, Object?>{'readOnlyHint': false},
        'description':
            '学习资料一键排成按日期的学习计划并导入当前库（需 --allow-write）。'
            'folder 与 text 二选一；返回导入日期列表与警告。',
        'inputSchema': <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'folder': <String, Object?>{
              'type': 'string',
              'description': '材料文件夹（多格式）',
            },
            'text': <String, Object?>{'type': 'string', 'description': '粘贴材料'},
            'start_date': <String, Object?>{
              'type': 'string',
              'description': 'YYYY-MM-DD',
            },
            'days': <String, Object?>{
              'type': 'integer',
              'description': '1–60，默认 7',
            },
            'hours_per_day': <String, Object?>{
              'type': 'number',
              'description': '0.5–8，默认 2',
            },
            'focus': <String, Object?>{'type': 'string'},
          },
          'required': <String>['start_date'],
        },
      },
      <String, Object?>{
        'name': 'update_block',
        'annotations': <String, Object?>{'readOnlyHint': false},
        'description':
            '替换日记正文第 index 个 ```lang 模块块内容（todo/记账/阅读状态），'
            '需 --allow-write。json 为模块状态 JSON 字符串。',
        'inputSchema': <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'entry_id': <String, Object?>{'type': 'string'},
            'lang': <String, Object?>{
              'type': 'string',
              'description': 'mdiary-todo / mdiary-ledger / mdiary-reading',
            },
            'index': <String, Object?>{
              'type': 'integer',
              'description': '默认 0',
            },
            'json': <String, Object?>{'type': 'string'},
          },
          'required': <String>['entry_id', 'lang', 'json'],
        },
      },
    ],
    if (allowWeb) ...<Map<String, Object?>>[
      <String, Object?>{
        'name': 'web_search',
        'annotations': <String, Object?>{'readOnlyHint': true},
        'description':
            '联网搜索（Bing RSS，DDG 兜底）：返回标题/直链/摘要，最多 20 条。'
            'with_text=true 时附前 3 条正文。需 Agent 设置开启「联网搜索」。',
        'inputSchema': <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'query': <String, Object?>{'type': 'string'},
            'k': <String, Object?>{
              'type': 'integer',
              'description': '1–20，默认 8',
            },
            'with_text': <String, Object?>{'type': 'boolean'},
          },
          'required': <String>['query'],
        },
      },
      <String, Object?>{
        'name': 'web_fetch',
        'annotations': <String, Object?>{'readOnlyHint': true},
        'description':
            '抓单个 http/https 页面正文（去脚本样式，超长截断）：返回 url/text/chars。'
            '正文太短或像反爬占位页会报错，需要的话改用 web_search 的摘要。',
        'inputSchema': <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'url': <String, Object?>{'type': 'string'},
            'max_chars': <String, Object?>{
              'type': 'integer',
              'description': '500–20000，默认 6000',
            },
          },
          'required': <String>['url'],
        },
      },
      <String, Object?>{
        'name': 'save_material',
        'annotations': <String, Object?>{'readOnlyHint': false},
        'description':
            '把文本存成材料文件（<数据目录>/materials/<时间戳>/），返回 folder '
            '可直接喂 plan_study。需开启「联网搜索」。',
        'inputSchema': <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'name': <String, Object?>{'type': 'string'},
            'text': <String, Object?>{'type': 'string'},
          },
          'required': <String>['name', 'text'],
        },
      },
    ],
  ];

  static const List<Map<String, Object?>> _readDescriptors =
      <Map<String, Object?>>[
        <String, Object?>{
          'name': 'search_diary',
          'annotations': <String, Object?>{'readOnlyHint': true},
          'description':
              '混合检索日记与附件（向量 + 关键词 RRF 融合）。返回命中切片：'
              '日期、标题、片段、分数、entryId/attachmentId。'
              '本地 embedding 模型不可用时自动退化为关键词检索。',
          'inputSchema': <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'query': <String, Object?>{
                'type': 'string',
                'description': '检索词（中文可用）',
              },
              'k': <String, Object?>{
                'type': 'integer',
                'description': '返回条数，默认 5，范围 1–20',
              },
            },
            'required': <String>['query'],
          },
        },
        <String, Object?>{
          'name': 'get_entry',
          'annotations': <String, Object?>{'readOnlyHint': true},
          'description':
              '取单篇日记（JSON：标题/正文 Markdown/日期/标签/附件列表）。'
              'id 与 date 二选一；date 返回当天最近更新的一篇（主文件）。回收站条目不可见。'
              '正文默认分页 6000 字符：body_truncated=true 时用 body_next_offset 续读，'
              'max_chars=0 取全文。',
          'inputSchema': <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'id': <String, Object?>{'type': 'string', 'description': '条目 id'},
              'date': <String, Object?>{
                'type': 'string',
                'description': '日记归属日，YYYY-MM-DD',
              },
              'max_chars': <String, Object?>{
                'type': 'integer',
                'description': '正文最大字符数，默认 6000；0 = 全文',
              },
              'offset': <String, Object?>{
                'type': 'integer',
                'description': '正文起始偏移（续读用），默认 0',
              },
            },
          },
        },
        <String, Object?>{
          'name': 'get_attachment',
          'annotations': <String, Object?>{'readOnlyHint': true},
          'description':
              '取附件元数据与本地缓存路径（JSON）。不返回字节；'
              'cache_path 可直接交给系统默认程序打开。缓存缺失时会从库内字节重建。',
          'inputSchema': <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'id': <String, Object?>{
                'type': 'string',
                'description': '附件 id（来自 get_entry / search_diary）',
              },
            },
            'required': <String>['id'],
          },
        },
        <String, Object?>{
          'name': 'get_soul',
          'annotations': <String, Object?>{'readOnlyHint': true},
          'description':
              '返回灵魂档案 rag/soul.md 全文（Markdown，≤8KB）：'
              '「这个人和这个库」的固定上下文，适合作为系统提示词。',
          'inputSchema': <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{},
          },
        },
        <String, Object?>{
          'name': 'get_daily_report',
          'annotations': <String, Object?>{'readOnlyHint': true},
          'description':
              '返回某天的日报全文（Markdown，三段式：今天写了什么/关键点待办/一句话总结）。'
              '优先读索引库 report 表，回落到 rag/reports/<date>.md 文件。',
          'inputSchema': <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'date': <String, Object?>{
                'type': 'string',
                'description': '日报日期，YYYY-MM-DD',
              },
            },
            'required': <String>['date'],
          },
        },
        <String, Object?>{
          'name': 'list_tags',
          'annotations': <String, Object?>{'readOnlyHint': true},
          'description': '返回全部标签及篇数（JSON，按篇数降序）。',
          'inputSchema': <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{},
          },
        },
      ];
}

/// 工具级错误：以 isError 结果返回给 agent（不是协议错误）。
class McpToolError implements Exception {
  McpToolError(this.message);
  final String message;

  @override
  String toString() => message;
}
