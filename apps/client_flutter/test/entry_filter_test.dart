@TestOn('windows')
library;

import 'dart:ffi' hide Size;
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/data/attachment_repository.dart';
import 'package:mdiary/data/attachment_store.dart';
import 'package:mdiary/data/database.dart';
import 'package:mdiary/data/entry_repository.dart';
import 'package:mdiary/data/markdown_io.dart';
import 'package:mdiary/data/meta_repository.dart';
import 'package:mdiary/data/tag_repository.dart';
import 'package:mdiary/state/app_state.dart';
import 'package:sqlite3/open.dart';

/// 第 9 项筛选维度：日期范围、置顶、有附件、有子笔记、组合筛选、清空、
/// 历史版本保留策略配置。
void main() {
  final dll = _locateSqlite3();
  if (dll != null) {
    open.overrideFor(OperatingSystem.windows, () => DynamicLibrary.open(dll));
  }
  final skip = dll == null;

  late Directory tempDir;
  late AppDatabase db;
  late AppState state;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('mdiary_filter_');
    db = AppDatabase.inMemory();
    final entryRepo = EntryRepository(db);
    final attachmentRepo = AttachmentRepository(db);
    final store = AttachmentStore(Directory('${tempDir.path}/attachments'));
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

  Future<String> seed(String title, String body, {DateTime? date}) async {
    final entry = await state.createEntry(date: date);
    state.draftChanged(title: title, body: body);
    await state.flushNow();
    await state.refresh();
    return entry.id;
  }

  List<String> titles() => state.entries.map((e) => e.title).toList();

  test('日期范围筛选包含首尾两天，并可与标签、属性叠加', () async {
    final jan = await seed('一月', '正文', date: DateTime(2026, 1, 10));
    await seed('三月', '正文', date: DateTime(2026, 3, 5));
    await seed('五月', '正文', date: DateTime(2026, 5, 20));

    // 仅下界：3 月及以后
    final q = state.entryRepo;
    expect(
      q
          .query(dateFrom: DateTime(2026, 3, 5))
          .map((e) => e.title)
          .toSet(),
      <String>{'三月', '五月'},
    );
    // 首尾都含：3/5 与 5/20 正好落在边界上
    expect(
      q
          .query(dateTo: DateTime(2026, 3, 5))
          .map((e) => e.title)
          .toSet(),
      <String>{'一月', '三月'},
    );
    expect(
      q
          .query(dateFrom: DateTime(2026, 3, 5), dateTo: DateTime(2026, 5, 20))
          .map((e) => e.title)
          .toSet(),
      <String>{'三月', '五月'},
    );

    state.setDateFilter(DateTime(2026, 1, 1), DateTime(2026, 1, 31));
    await state.refresh();
    expect(titles(), <String>['一月']);
    expect(state.hasExtraFilter, isTrue);

    // 加标签：1 月这篇没打标签 → 空
    TagRepository(db).setTags(jan, <String>['生活']);
    state.setTagFilter('生活');
    await state.refresh();
    expect(titles(), <String>['一月']);

    // 再加「有附件」→ 空
    state.setAttributeFilters(withAttachments: true);
    await state.refresh();
    expect(titles(), isEmpty);

    // 清空筛选后全部回来
    state.clearFilters();
    await state.refresh();
    expect(titles().toSet(), <String>{'一月', '三月', '五月'});
    expect(state.filterFrom, isNull);
    expect(state.tagFilter, isNull);
    expect(state.hasExtraFilter, isFalse);
  }, skip: skip);

  test('置顶 / 有附件 / 有子笔记 三种属性筛选', () async {
    final pinned = await seed('置顶篇', '正文');
    final withAtt = await seed('普通附件', '正文');
    final withNote = await seed('带子笔记', '正文');
    await seed('光板', '正文');

    await state.refresh();
    final pinnedEntry = state.entries.firstWhere((e) => e.id == pinned);
    await state.togglePin(pinnedEntry);
    await state.refresh();

    final attachments = AttachmentRepository(db);
    attachments.insert(
      entryId: withAtt,
      sha256: 'a' * 64,
      filename: 'photo.jpg',
      mime: 'image/jpeg',
      sizeBytes: 10,
    );
    attachments.insert(
      entryId: withNote,
      sha256: 'b' * 64,
      filename: '笔记.md',
      mime: 'text/x-mdiary-note',
      sizeBytes: 10,
    );
    // 只按 .md 后缀也认作子笔记
    final byExt = await seed('后缀子笔记', '正文');
    attachments.insert(
      entryId: byExt,
      sha256: 'c' * 64,
      filename: '只有后缀.md',
      mime: 'text/plain',
      sizeBytes: 10,
    );
    await state.refresh();

    state.setAttributeFilters(pinned: true);
    await state.refresh();
    expect(titles(), <String>['置顶篇']);

    state.setAttributeFilters(pinned: false, withAttachments: true);
    await state.refresh();
    expect(titles().toSet(), <String>{'普通附件', '带子笔记', '后缀子笔记'});

    state.setAttributeFilters(withAttachments: false, withNotes: true);
    await state.refresh();
    expect(titles().toSet(), <String>{'带子笔记', '后缀子笔记'});

    state.clearFilters();
    await state.refresh();
    expect(titles().length, 5);
  }, skip: skip);

  test('历史版本保留策略可配置、写进 meta 并在重启后读回', () async {
    expect(state.revisionKeep, 30);
    expect(state.revisionDailyDays, 90);

    state.setRevisionRetention(keep: 50, dailyDays: 180);
    expect(state.revisionKeep, 50);
    expect(state.revisionDailyDays, 180);
    expect(state.metaRepo.getInt('revision_keep'), 50);
    expect(state.metaRepo.getInt('revision_daily_days'), 180);

    // 越界会被夹紧
    state.setRevisionRetention(keep: 1, dailyDays: 99999);
    expect(state.revisionKeep, 3);
    expect(state.revisionDailyDays, 3650);

    state.setRevisionRetention(keep: 10, dailyDays: 30);
    // 同一库重启（新 AppState 走 bootstrap 读回 meta）
    final entryRepo = EntryRepository(db);
    final attachmentRepo = AttachmentRepository(db);
    final store = AttachmentStore(Directory('${tempDir.path}/attachments'));
    final fresh = AppState(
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
      filePicker: () async => null,
      directoryPicker: (title) async => null,
    );
    addTearDown(fresh.dispose);
    await fresh.bootstrap();
    expect(fresh.revisionKeep, 10);
    expect(fresh.revisionDailyDays, 30);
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