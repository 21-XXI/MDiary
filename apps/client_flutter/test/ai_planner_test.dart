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
import 'package:mdiary/data/markdown_io.dart';
import 'package:mdiary/data/meta_repository.dart';
import 'package:mdiary/data/tag_repository.dart';
import 'package:mdiary/state/app_state.dart';
import 'package:mdiary/rag/diary_segmenter.dart';
import 'package:mdiary/rag/material_reader.dart';
import 'package:mdiary/rag/mcp_server.dart';
import 'package:mdiary/rag/model_registry.dart';
import 'package:mdiary/rag/study_planner.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/open.dart';

/// 增量 1：多格式材料读取 / StudyPlanner / plan 角色回退 / MCP plan_study。
void main() {
  final dll = _locateSqlite3();
  if (dll != null) {
    open.overrideFor(OperatingSystem.windows, () => DynamicLibrary.open(dll));
  }
  final skip = dll == null;

  late Directory sandbox;

  setUp(() {
    sandbox = Directory.systemTemp.createTempSync('mdiary_planner_');
  });

  tearDown(() {
    if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
  });

  /// 最小 ZIP（store 方式）包一个 word/document.xml。
  Uint8List docxWith(String xml) {
    final name = utf8.encode('word/document.xml');
    final data = utf8.encode(xml);
    final b = BytesBuilder();
    // local header
    b.add(<int>[0x50, 0x4b, 0x03, 0x04]);
    b.add(_u16(20)); // version
    b.add(_u16(0)); // flags
    b.add(_u16(0)); // method store
    b.add(_u16(0)); // time
    b.add(_u16(0)); // date
    b.add(_u32(0)); // crc
    b.add(_u32(data.length)); // comp size
    b.add(_u32(data.length)); // uncomp size
    b.add(_u16(name.length));
    b.add(_u16(0)); // extra len
    b.add(name);
    b.add(data);
    // central directory
    final centralStart = b.length;
    b.add(<int>[0x50, 0x4b, 0x01, 0x02]);
    b.add(_u16(20)); // version made by
    b.add(_u16(20)); // version needed
    b.add(_u16(0)); // flags
    b.add(_u16(0)); // method
    b.add(_u16(0)); // time
    b.add(_u16(0)); // date
    b.add(_u32(0)); // crc
    b.add(_u32(data.length));
    b.add(_u32(data.length));
    b.add(_u16(name.length));
    b.add(_u16(0)); // extra
    b.add(_u16(0)); // comment
    b.add(_u16(0)); // disk
    b.add(_u16(0)); // int attrs
    b.add(_u32(0)); // ext attrs
    b.add(_u32(0)); // local offset
    b.add(name);
    final centralSize = b.length - centralStart;
    // end of central
    b.add(<int>[0x50, 0x4b, 0x05, 0x06]);
    b.add(_u16(0));
    b.add(_u16(0));
    b.add(_u16(1));
    b.add(_u16(1));
    b.add(_u32(centralSize));
    b.add(_u32(centralStart));
    b.add(_u16(0));
    return b.takeBytes();
  }

  test('readMaterials：md/pdf/html/docx/二进制混合', () async {
    File(p.join(sandbox.path, 'a.md')).writeAsStringSync('# 标题\n正文甲');
    File(p.join(sandbox.path, 'b.html')).writeAsStringSync(
      '<html><body><p>网页乙</p><script>var x=1;</script></body></html>',
    );
    File(p.join(sandbox.path, 'c.docx')).writeAsBytesSync(
      docxWith('<w:document><w:p><w:t>文档丙</w:t></w:p></w:document>'),
    );
    File(p.join(sandbox.path, 'd.png')).writeAsBytesSync(<int>[1, 2, 3]);
    final read = await readMaterials(sandbox.path);
    expect(read.text, contains('正文甲'));
    expect(read.text, contains('网页乙'));
    expect(read.text, isNot(contains('var x')));
    expect(read.text, contains('文档丙'));
    expect(read.text, contains('[二进制附件] d.png'));
    expect(read.names, containsAll(<String>['a.md', 'd.png']));
  });

  test('readMaterials：maxChars 是硬上限（v2.9.2）', () async {
    File(p.join(sandbox.path, 'a.md')).writeAsStringSync('甲' * 300);
    File(p.join(sandbox.path, 'b.md')).writeAsStringSync('乙' * 300);
    final read = await readMaterials(sandbox.path, maxChars: 200);
    expect(read.text.length, lessThan(300), reason: '不能因为一份文件就顶穿预算');
    expect(read.warnings.join(), contains('材料超过 200 字符'));
    // 单份文件预算：一份大教材不吃掉全部额度
    final capped = await readMaterials(
      sandbox.path,
      maxChars: 2000,
      maxCharsPerFile: 50,
    );
    expect(capped.text, contains('本文件超长'));
    expect(capped.warnings.join(), contains('只取了前面部分'));
  });

  test('StudyPlanner：参数校验 + 排期解析 + 警告合并', () async {
    final planner = StudyPlanner(
      complete: (prompt) async {
        expect(prompt, contains('start_date=2026-12-09'));
        expect(prompt, contains('days=2'));
        return jsonEncode(<String, Object?>{
          'days': <Object?>[
            <String, Object?>{
              'date': '2026-12-09',
              'title': 'D1',
              'body': '## 目标\n学 A\n## 任务\n- [ ] 读 a.md',
              'tags': <String>['学习计划'],
              'attachments': <String>['a.md'],
            },
            <String, Object?>{
              'date': '2026-12-10',
              'title': 'D2',
              'body': '## 目标\n学 B',
              'tags': <String>['学习计划'],
            },
          ],
        });
      },
    );
    File(p.join(sandbox.path, 'a.md')).writeAsStringSync('材料 A');
    final plan = await planner.plan(
      directory: sandbox.path,
      params: StudyPlanParams(startDate: DateTime(2026, 12, 9), days: 2),
    );
    expect(plan.days.length, 2);
    expect(plan.days.first.body, contains('- [ ]'));

    await expectLater(
      planner.plan(
        text: 'x',
        params: StudyPlanParams(startDate: DateTime(2026, 12, 9), days: 61),
      ),
      throwsA(isA<SegmenterException>()),
    );
  });

  test('plan 角色未配置时回退 segment', () {
    const registry = ModelRegistry(
      profiles: <ModelProfile>[
        ModelProfile(
          id: 'seg',
          name: 'seg',
          provider: 'llama',
          baseUrl: '',
          model: 'qwen3-8b',
        ),
      ],
      roleProfiles: <ModelRole, String>{ModelRole.segment: 'seg'},
    );
    expect(registry.profileFor(ModelRole.plan)?.id, 'seg');
    expect(registry.profileFor(ModelRole.memory), isNull);
  });

  test('planStudy + importPlanDays：编辑后导入当前库', () async {
    final db = AppDatabase.open(p.join(sandbox.path, 'mdiary.sqlite'));
    final entries = EntryRepository(db);
    final attachments = AttachmentRepository(db);
    final tags = TagRepository(db);
    final store = AttachmentStore(
      Directory(p.join(sandbox.path, 'attachments')),
      blobs: attachments,
    );
    File(p.join(sandbox.path, 'a.md')).writeAsStringSync('材料 A');
    final state = AppState(
      db: db,
      entryRepo: entries,
      attachmentRepo: attachments,
      metaRepo: MetaRepository(db),
      tagRepository: tags,
      store: store,
      markdownIo: MarkdownIo(
        entries: entries,
        attachments: attachments,
        store: store,
      ),
      filePicker: () async => null,
      directoryPicker: (title) async => null,
      dataRootPath: sandbox.path,
      planCompleterOverride: (prompt) async => jsonEncode(<String, Object?>{
        'days': <Object?>[
          <String, Object?>{
            'date': '2026-12-09',
            'title': 'D1',
            'body': '## 任务\n- [ ] 读 a.md',
            'tags': <String>['学习计划'],
            'attachments': <String>['a.md'],
          },
        ],
      }),
    );
    await state.bootstrap();
    final plan = await state.planStudy(
      sandbox.path,
      StudyPlanParams(startDate: DateTime(2026, 12, 9), days: 1),
    );
    expect(plan.days.length, 1);
    final edited = SegmentDay(
      date: plan.days.first.date,
      title: 'D1 · 改过的标题',
      body: plan.days.first.body,
      tags: plan.days.first.tags,
      attachments: plan.days.first.attachments,
    );
    final imported = await state.importPlanDays(<SegmentDay>[
      edited,
    ], sourceDirectory: sandbox.path);
    expect(imported, 1);
    final created = entries.query();
    expect(created.single.title, 'D1 · 改过的标题');
    expect(attachments.listByEntry(created.single.id).length, 1);
    state.dispose();
    db.dispose();
  }, skip: skip);

  test('importPlanDays：非图片附件用链接语法，不追加图片嵌入', () async {
    final db = AppDatabase.open(p.join(sandbox.path, 'mdiary.sqlite'));
    final entries = EntryRepository(db);
    final attachments = AttachmentRepository(db);
    final tags = TagRepository(db);
    final store = AttachmentStore(
      Directory(p.join(sandbox.path, 'attachments')),
      blobs: attachments,
    );
    File(p.join(sandbox.path, 'a.pdf'))
        .writeAsBytesSync(<int>[0x25, 0x50, 0x44, 0x46]);
    final state = AppState(
      db: db,
      entryRepo: entries,
      attachmentRepo: attachments,
      metaRepo: MetaRepository(db),
      tagRepository: tags,
      store: store,
      markdownIo: MarkdownIo(
        entries: entries,
        attachments: attachments,
        store: store,
      ),
      filePicker: () async => null,
      directoryPicker: (title) async => null,
      dataRootPath: sandbox.path,
    );
    await state.bootstrap();
    final imported = await state.importPlanDays(<SegmentDay>[
      SegmentDay(
        date: DateTime(2026, 12, 9),
        title: 'D1',
        body: '## 任务\n- [ ] 读 a.pdf 第 1 章',
        tags: const <String>['学习计划'],
        attachments: const <String>['a.pdf'],
      ),
    ], sourceDirectory: sandbox.path);
    expect(imported, 1);
    final created = entries.query().single;
    expect(created.bodyMd, contains('[a.pdf](assets/'));
    expect(created.bodyMd, isNot(contains('![a.pdf]')));
    expect(attachments.listByEntry(created.id).length, 1);
    state.dispose();
    db.dispose();
  }, skip: skip);

  test('MCP plan_study：门禁 + 导入当前库（fake 模型）', () async {
    final db = AppDatabase.open(p.join(sandbox.path, 'mdiary.sqlite'));
    final entries = EntryRepository(db);
    final attachments = AttachmentRepository(db);
    final tags = TagRepository(db);
    final store = AttachmentStore(
      Directory(p.join(sandbox.path, 'attachments')),
      blobs: attachments,
    );
    File(p.join(sandbox.path, 'a.md')).writeAsStringSync('材料 A');
    final server = McpServer(
      libraryRoot: sandbox.path,
      entries: entries,
      attachments: attachments,
      tags: tags,
      store: store,
      allowWrite: true,
      completer: (prompt) async => jsonEncode(<String, Object?>{
        'days': <Object?>[
          <String, Object?>{
            'date': '2026-12-09',
            'title': 'D1 · 学 A',
            'body': '## 任务\n- [ ] 读 a.md',
            'tags': <String>['学习计划'],
            'attachments': <String>['a.md'],
            'notes': <Object?>[
              <String, Object?>{'filename': '讲义.md', 'body': '补充讲义'},
            ],
          },
        ],
      }),
    );
    final response = await server.handle(<String, Object?>{
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'tools/call',
      'params': <String, Object?>{
        'name': 'plan_study',
        'arguments': <String, Object?>{
          'folder': sandbox.path,
          'start_date': '2026-12-09',
          'days': 1,
        },
      },
    });
    final result = response!['result']! as Map<String, Object?>;
    expect(result['isError'], isNull);
    final payload = jsonDecode(
      ((result['content']! as List<Object?>).first!
              as Map<String, Object?>)['text']!
          as String,
    ) as Map<String, Object?>;
    expect(payload['imported'], 1);
    final created = entries.query();
    expect(created.length, 1);
    expect(created.single.title, 'D1 · 学 A');
    expect(created.single.bodyMd, contains('讲义.md'));
    expect(attachments.listByEntry(created.single.id).length, 2);
    expect(tags.tagsOf(created.single.id), contains('学习计划'));
    db.dispose();
  }, skip: skip);
}

List<int> _u16(int v) => <int>[v & 0xff, (v >> 8) & 0xff];
List<int> _u32(int v) => <int>[
  v & 0xff,
  (v >> 8) & 0xff,
  (v >> 16) & 0xff,
  (v >> 24) & 0xff,
];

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
