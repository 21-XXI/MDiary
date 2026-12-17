@TestOn('windows')
library;

import 'dart:ffi' hide Size;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/data/attachment_repository.dart';
import 'package:mdiary/data/attachment_store.dart';
import 'package:mdiary/data/database.dart';
import 'package:mdiary/data/entry_repository.dart';
import 'package:mdiary/data/markdown_io.dart';
import 'package:mdiary/data/meta_repository.dart';
import 'package:mdiary/data/models.dart';
import 'package:mdiary/data/revision_repository.dart';
import 'package:mdiary/features/history_dialog.dart';
import 'package:mdiary/state/app_state.dart';
import 'package:sqlite3/open.dart';

/// 单篇历史快照：时间桶、去重、保留策略、恢复（含标签/置顶/子笔记）。
void main() {
  final dll = _locateSqlite3();
  if (dll != null) {
    open.overrideFor(OperatingSystem.windows, () => DynamicLibrary.open(dll));
  }
  final skip = dll == null;

  late Directory tempDir;
  late AppDatabase db;
  late AppState state;
  var clock = DateTime(2026, 12, 14, 9);

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('mdiary_rev_');
    db = AppDatabase.inMemory();
    clock = DateTime(2026, 12, 14, 9);
    final entryRepo = EntryRepository(db);
    final attachmentRepo = AttachmentRepository(db);
    final store = AttachmentStore(
      Directory('${tempDir.path}/attachments'),
      blobs: attachmentRepo,
    );
    state = AppState(
      db: db,
      entryRepo: entryRepo,
      attachmentRepo: attachmentRepo,
      metaRepo: MetaRepository(db),
      store: store,
      markdownIo: MarkdownIo(
        entries: entryRepo,
        attachments: attachmentRepo,
        store: store,
      ),
      dataRootPath: tempDir.path,
      revisionClock: () => clock,
      filePicker: () async => null,
      directoryPicker: (title) async => null,
    );
    await state.bootstrap();
  });

  tearDown(() {
    state.dispose();
    db.dispose();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('自动保存按 10 分钟一版；切走日记时强制补一版', () async {
    final entry = await state.createEntry();
    state.draftChanged(title: '第一天', body: '第一版内容');
    await state.flushNow();

    var revisions = state.revisionsOf(entry.id);
    expect(revisions, hasLength(1));
    expect(revisions.first.chars, 5);
    expect(revisions.first.reason, 'auto');

    clock = clock.add(const Duration(minutes: 5));
    state.draftChanged(title: '第一天', body: '第一版内容继续写');
    await state.flushNow();
    expect(
      state.revisionsOf(entry.id),
      hasLength(1),
      reason: '同一个 10 分钟桶里不重复留版',
    );

    final second = await state.createEntry();
    await state.select(entry);
    state.draftChanged(title: '第一天', body: '切换前的最终内容');
    // 切走：先落库，再强制留一版（不受时间桶限制）。
    await state.select(second);

    revisions = state.revisionsOf(entry.id);
    expect(revisions, hasLength(2));
    expect(revisions.first.reason, 'switch');
    expect(state.revisionBody(revisions.first.id), '切换前的最终内容');
  }, skip: skip);

  test('内容没变不会重复存；手动存一版同样去重', () async {
    final entry = await state.createEntry();
    state.draftChanged(title: '标题', body: '正文');
    await state.flushNow();
    expect(state.revisionsOf(entry.id), hasLength(1));

    // 同样的内容再 flush 一次，不新增。
    state.draftChanged(title: '标题', body: '正文');
    await state.flushNow();
    expect(state.revisionsOf(entry.id), hasLength(1));

    clock = clock.add(const Duration(minutes: 11));
    state.draftChanged(title: '标题', body: '正文改过了');
    await state.flushNow();
    expect(state.revisionsOf(entry.id), hasLength(2));

    final manual = await state.saveRevisionNow();
    expect(manual, isNull, reason: '内容和最新一版一样时不该占一条历史');

    clock = clock.add(const Duration(minutes: 1));
    state.draftChanged(title: '标题', body: '再改一次但不落库前手动存');
    final saved = await state.saveRevisionNow();
    expect(saved, isNotNull);
    expect(state.revisionsOf(entry.id), hasLength(3));
  }, skip: skip);

  test('保留策略：最近 30 版 + 90 天内每天一版，更早的清掉', () async {
    final entries = EntryRepository(db);
    final revisions = RevisionRepository(db);
    final entry = entries.create(
      deviceId: 'dev',
      date: DateTime(2026, 1, 1),
      title: '保留策略',
    );
    final base = DateTime(2026, 12, 14, 12);
    for (var day = 0; day < 20; day++) {
      for (var n = 0; n < 5; n++) {
        revisions.insert(
          entryId: entry.id,
          kind: EntryRevision.kindEntry,
          title: 't',
          body: 'day$day-$n',
          tags: const <String>[],
          pinned: false,
          reason: 'auto',
          at: base.subtract(Duration(days: day, minutes: n)),
        );
      }
    }
    for (var n = 0; n < 3; n++) {
      revisions.insert(
        entryId: entry.id,
        kind: EntryRevision.kindEntry,
        title: 't',
        body: 'ancient-$n',
        tags: const <String>[],
        pinned: false,
        reason: 'auto',
        at: base.subtract(Duration(days: 200, minutes: n)),
      );
    }
    expect(revisions.countFor(entry.id), 103);

    final removed = revisions.prune(entry.id, now: base);
    expect(removed, 59);

    final left = revisions.list(entry.id, limit: 200);
    // 最近 30 版 + 20 天里更早的每天 1 版（第 6~19 天）= 44；200 天前的全清。
    expect(left, hasLength(44));
    expect(
      left.every((revision) => revision.createdAt.isAfter(
        base.subtract(const Duration(days: 91)),
      )),
      isTrue,
    );
  }, skip: skip);

  test('恢复主笔记：正文/标题/标签/置顶一起回滚，恢复前先存一版', () async {
    final entry = await state.createEntry();
    state.draftChanged(title: '旧标题', body: '旧正文');
    await state.flushNow();
    final oldest = state.revisionsOf(entry.id).last;

    clock = clock.add(const Duration(minutes: 11));
    state.draftChanged(title: '新标题', body: '新正文');
    await state.flushNow();
    await state.setTags(entry, const <String>['旅行', '杭州']);
    await state.togglePin(state.selected!);

    // 时间桶里又改了一句、还没到快照点：恢复必须先把它留底。
    clock = clock.add(const Duration(minutes: 2));
    state.draftChanged(title: '新标题', body: '恢复前最后一句');

    final epochBefore = state.contentEpoch;
    await state.restoreRevision(oldest);

    final restored = state.entryRepo.findById(entry.id)!;
    expect(restored.title, '旧标题');
    expect(restored.bodyMd, '旧正文');
    expect(state.tagsOf(entry.id), isEmpty);
    expect(restored.pinned, isFalse);
    expect(state.contentEpoch, epochBefore + 1, reason: '编辑器要据此整体重载');

    final after = state.revisionsOf(entry.id);
    final backup = after.where(
      (revision) =>
          revision.reason == 'before-restore' &&
          state.revisionBody(revision.id) == '恢复前最后一句',
    );
    expect(
      backup,
      hasLength(1),
      reason: '恢复前的当前内容必须先留底，恢复本身也能再撤回',
    );
    expect(backup.first.tags, containsAll(<String>['旅行', '杭州']));
    expect(backup.first.pinned, isTrue);
  }, skip: skip);

  test('子笔记也留版本，恢复回旧正文', () async {
    final entry = await state.createEntry();
    state.draftChanged(title: '主笔记', body: '正文');
    await state.flushNow();

    final note = await state.saveMarkdownNote(
      entry,
      filename: '笔记.md',
      text: '第一版子笔记',
    );
    clock = clock.add(const Duration(minutes: 11));
    await state.saveMarkdownNote(
      entry,
      filename: '笔记.md',
      text: '第二版子笔记',
      existing: state.attachmentById(note.id)!,
    );

    final revisions = state.revisionsOf(entry.id, noteFilename: '笔记.md');
    expect(revisions, hasLength(2));
    expect(state.revisionBody(revisions.first.id), '第二版子笔记');

    // 时间桶里又改了一句（不产生新快照），恢复前必须把它留底。
    clock = clock.add(const Duration(minutes: 1));
    await state.saveMarkdownNote(
      entry,
      filename: '笔记.md',
      text: '第二版子笔记，末尾又改了',
      existing: state.attachmentById(note.id)!,
    );

    await state.restoreRevision(revisions.last);
    expect(state.noteTextOf(entry.id, '笔记.md'), '第一版子笔记');
    final after = state.revisionsOf(entry.id, noteFilename: '笔记.md');
    expect(
      after.any(
        (revision) =>
            revision.reason == 'before-restore' &&
            state.revisionBody(revision.id) == '第二版子笔记，末尾又改了',
      ),
      isTrue,
      reason: '恢复前没到快照点的那次修改也要先留住',
    );
  }, skip: skip);

  test('彻底删除日记时历史一起清掉', () async {
    final entry = await state.createEntry();
    state.draftChanged(body: '有些内容');
    await state.flushNow();
    expect(state.revisionsOf(entry.id), isNotEmpty);

    await state.purgeEntry(entry);
    expect(state.revisionRepo.countFor(entry.id), 0);
  }, skip: skip);

  testWidgets('历史面板列出快照并提供恢复入口', (tester) async {
    final entry = await state.createEntry();
    state.draftChanged(title: '标题', body: '正文内容');
    await state.flushNow();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showEntryHistory(
                context,
                state: state,
                entry: entry,
              ),
              child: const Text('打开历史'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开历史'));
    await tester.pumpAndSettle();

    expect(find.text('历史版本'), findsOneWidget);
    expect(find.text('恢复此版本'), findsOneWidget);
    expect(find.textContaining('自动保存'), findsWidgets);
    expect(find.textContaining('正文内容'), findsOneWidget);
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