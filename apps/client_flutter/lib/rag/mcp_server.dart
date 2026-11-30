import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../data/attachment_repository.dart';
import '../data/attachment_store.dart';
import '../data/entry_repository.dart';
import '../data/models.dart';
import '../data/tag_repository.dart';
import 'rag_service.dart';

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
  });

  final String libraryRoot;
  final EntryRepository entries;
  final AttachmentRepository attachments;
  final TagRepository tags;
  final AttachmentStore store;

  /// 索引不存在时为 null：search_diary / get_daily_report 的表路径降级或报错。
  final RagService? rag;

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
    final args = params is Map<String, Object?>
        ? params
        : <String, Object?>{};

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
        return id == null ? null : _error(id, -32601, 'Method not found: $method');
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
    }
    throw McpToolError('Unknown tool: $name');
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
    if (rawK is num) k = rawK.toInt().clamp(1, 50);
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
    return jsonEncode(<String, Object?>{
      'id': entry.id,
      'title': entry.title,
      'date': ChunkerDate.format(entry.entryDate),
      'body_md': entry.bodyMd,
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
      if (cachePath == null)
        'note': '缓存缺失且无法重建（字节缺失或目录不可写）',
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
    if (value is! String ||
        !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value)) {
      throw McpToolError('$field 必须是 YYYY-MM-DD');
    }
    final parsed = DateTime.tryParse(value);
    if (parsed == null) throw McpToolError('$field 不是有效日期：$value');
    return DateTime(parsed.year, parsed.month, parsed.day);
  }

  // ─────────────────────────── 协议辅助 ───────────────────────────

  static Map<String, Object?> _result(Object? id, Map<String, Object?> result) =>
      <String, Object?>{'jsonrpc': '2.0', 'id': id, 'result': result};

  static Map<String, Object?> _error(Object? id, int code, String message) =>
      <String, Object?>{
        'jsonrpc': '2.0',
        'id': id,
        'error': <String, Object?>{'code': code, 'message': message},
      };

  static const Set<String> _toolNames = <String>{
    'search_diary',
    'get_entry',
    'get_attachment',
    'get_soul',
    'get_daily_report',
    'list_tags',
  };

  /// tools/list 的描述符（JSON Schema 入参）。
  static const List<Map<String, Object?>> toolDescriptors = <Map<String, Object?>>[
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
            'description': '返回条数，默认 5，范围 1–50',
          },
        },
        'required': <String>['query'],
      },
    },
    <String, Object?>{
      'name': 'get_entry',
      'annotations': <String, Object?>{'readOnlyHint': true},
      'description':
          '取单篇日记全文（JSON：标题/正文 Markdown/日期/标签/附件列表）。'
          'id 与 date 二选一；date 返回当天最近更新的一篇（主文件）。回收站条目不可见。',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'id': <String, Object?>{'type': 'string', 'description': '条目 id'},
          'date': <String, Object?>{
            'type': 'string',
            'description': '日记归属日，YYYY-MM-DD',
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
      'inputSchema': <String, Object?>{'type': 'object', 'properties': <String, Object?>{}},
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
      'inputSchema': <String, Object?>{'type': 'object', 'properties': <String, Object?>{}},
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
