@TestOn('windows')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/core/bigram.dart';
import 'package:mdiary/data/attachment_repository.dart';
import 'package:mdiary/data/attachment_store.dart';
import 'package:mdiary/data/database.dart';
import 'package:mdiary/data/entry_repository.dart';
import 'package:mdiary/data/markdown_io.dart';
import 'package:mdiary/data/meta_repository.dart';
import 'package:mdiary/data/tag_repository.dart';
import 'package:mdiary/state/app_state.dart';
import 'package:path/path.dart' as p;

/// v2.8：附加 md 笔记（可编辑、链接回主文件）。
void main() {
  late Directory sandbox;
  late AppDatabase db;
  late AppState state;

  setUp(() async {
    sandbox = Directory.systemTemp.createTempSync('mdiary_note_');
    db = AppDatabase.inMemory();
    state = _stateFor(db, sandbox);
    await state.bootstrap();
  });

  tearDown(() {
    state.dispose();
    db.dispose();
    if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
  });

  test('新建附加笔记：写 blob、插链接、可读回', () async {
    final entry = state.entryRepo.create(
      deviceId: 'd',
      date: DateTime(2026, 11, 10),
      title: '主文件',
      body: '正文',
    );
    final note = await state.saveMarkdownNote(
      entry,
      filename: '详细行程.md',
      text: '# 详细\n\n第一天。',
    );
    expect(note.filename, '详细行程.md');
    expect(note.mime, 'text/x-mdiary-note');
    expect(state.attachmentText(note), contains('第一天'));

    final updated = state.entryRepo.findById(entry.id)!;
    expect(updated.bodyMd, contains('assets/${note.sha256}.md'));
    expect(updated.bodyMd, contains('详细行程.md'));
  });

  test('编辑附加笔记：新 blob、旧引用被替换', () async {
    final entry = state.entryRepo.create(
      deviceId: 'd',
      date: DateTime(2026, 11, 10),
      title: '主文件',
      body: '正文',
    );
    final note = await state.saveMarkdownNote(
      entry,
      filename: 'note.md',
      text: 'old',
    );
    final edited = await state.saveMarkdownNote(
      entry,
      filename: 'note.md',
      text: 'new content',
      existing: note,
    );
    expect(edited.id, note.id);
    expect(edited.sha256, isNot(note.sha256));
    expect(state.attachmentText(edited), 'new content');
    final updated = state.entryRepo.findById(entry.id)!;
    expect(updated.bodyMd, contains('assets/${edited.sha256}.md'));
    expect(updated.bodyMd, isNot(contains('assets/${note.sha256}.md')));
    expect(
      state.attachmentRepo.blobCount(),
      1,
      reason: '编辑后旧 blob 应被清理',
    );
  });

  test('子笔记正文进全文检索；删除子笔记后不再命中', () async {
    final entry = state.entryRepo.create(
      deviceId: 'd',
      date: DateTime(2026, 11, 10),
      title: '主文件',
      body: '正文',
    );
    final note = await state.saveMarkdownNote(
      entry,
      filename: '行程.md',
      text: '去西湖看荷花',
    );
    expect(
      state.entryRepo.query(keyword: '西湖').map((e) => e.id).toList(),
      <String>[entry.id],
    );
    expect(
      state.searchNoteHit(state.entryRepo.findById(entry.id)!, '西湖')?.id,
      note.id,
      reason: '主笔记没写「西湖」，命中来源应指到子笔记',
    );
    expect(
      state.searchNoteHit(state.entryRepo.findById(entry.id)!, '正文'),
      isNull,
      reason: '主笔记自己命中时来源是主笔记',
    );
    await state.removeAttachment(entry, note);
    expect(state.entryRepo.query(keyword: '西湖'), isEmpty);
  });

  test('子笔记改名：链接行与当天 [[引用]] 重接，重名自动加序号', () async {
    final entry = state.entryRepo.create(
      deviceId: 'd',
      date: DateTime(2026, 11, 10),
      title: '主文件',
      body: '正文\n\n- [[清单]] 待到',
    );
    final a = await state.saveMarkdownNote(
      entry,
      filename: '行程.md',
      text: '见 [[清单]]\n```\n[[清单]]\n```',
    );
    final b = await state.saveMarkdownNote(
      entry,
      filename: '清单.md',
      text: '购物',
    );
    final renamed = await state.renameMarkdownNote(entry, b, '购物清单');

    expect(renamed.filename, '购物清单.md');
    expect(renamed.sha256, b.sha256, reason: '改名只换文件名，字节不动');
    final main = state.entryRepo.findById(entry.id)!;
    expect(main.bodyMd, contains('[购物清单.md](assets/${b.sha256}.md)'));
    expect(main.bodyMd, isNot(contains('[清单.md]')));
    expect(main.bodyMd, contains('[[购物清单]]'));
    final aAfter = state.attachmentsOf(entry.id).firstWhere((x) => x.id == a.id);
    final aText = state.attachmentText(aAfter)!;
    expect(aText, contains('见 [[购物清单]]'));
    expect(aText, contains('```\n[[清单]]\n```'), reason: '代码块里的引用不动');
    // 其它日记里的同名引用不在本次重接范围。
    expect(
      state.entryRepo.query(keyword: '购物清单').map((e) => e.id).toList(),
      <String>[entry.id],
      reason: '改名后全文检索仍能查到这篇',
    );

    final c = await state.saveMarkdownNote(entry, filename: '便签.md', text: 'c');
    final dup = await state.renameMarkdownNote(entry, c, '行程');
    expect(dup.filename, '行程 2.md', reason: '与当天已有子笔记重名时自动加序号');
  });

  test('旧分代索引在 ensureFresh 时重建，补进子笔记正文', () async {
    final entry = state.entryRepo.create(
      deviceId: 'd',
      date: DateTime(2026, 11, 10),
      title: '主文件',
      body: '正文',
    );
    await state.saveMarkdownNote(entry, filename: '行程.md', text: '去西湖看荷花');
    // 模拟升级前的旧索引：分代标记缺失、body 列只有主笔记。
    db.raw.execute(
      "DELETE FROM app_meta WHERE key = 'entry_fts_generation'",
    );
    db.raw.execute(
      'UPDATE entry_fts SET body = ? WHERE entry_id = ?',
      <Object?>[bigramIndexText('正文'), entry.id],
    );
    expect(state.entryRepo.searchIndex.searchIds('西湖'), isEmpty);
    state.entryRepo.searchIndex.ensureFresh();
    expect(state.entryRepo.searchIndex.searchIds('西湖'), <String>[entry.id]);
  });
}

AppState _stateFor(AppDatabase db, Directory sandbox) {
  final entries = EntryRepository(db);
  final attachments = AttachmentRepository(db);
  final store = AttachmentStore(
    Directory(p.join(sandbox.path, 'attachments')),
    blobs: attachments,
  );
  return AppState(
    db: db,
    entryRepo: entries,
    attachmentRepo: attachments,
    metaRepo: MetaRepository(db),
    tagRepository: TagRepository(db),
    store: store,
    markdownIo: MarkdownIo(
      entries: entries,
      attachments: attachments,
      store: store,
      tags: TagRepository(db),
    ),
    filePicker: () async => null,
    directoryPicker: (title) async => null,
    dataRootPath: sandbox.path,
  );
}
