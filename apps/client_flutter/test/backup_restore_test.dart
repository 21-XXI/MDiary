@TestOn('windows')
library;

import 'dart:ffi' hide Size;
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/core/app_paths.dart';
import 'package:mdiary/data/attachment_repository.dart';
import 'package:mdiary/data/attachment_store.dart';
import 'package:mdiary/data/data_root_migration.dart';
import 'package:mdiary/data/database.dart';
import 'package:mdiary/data/entry_repository.dart';
import 'package:mdiary/data/markdown_io.dart';
import 'package:mdiary/data/meta_repository.dart';
import 'package:mdiary/state/app_state.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/open.dart';
import 'package:sqlite3/sqlite3.dart';

/// 备份还原：覆盖当前库、自动安全备份、清索引、拒绝坏/新版本、WAL 不回流。
void main() {
  final dll = _locateSqlite3();
  if (dll != null) {
    open.overrideFor(OperatingSystem.windows, () => DynamicLibrary.open(dll));
  }
  final skip = dll == null;

  late Directory sandbox;
  late Directory root;
  late AppState state;

  setUp(() async {
    sandbox = Directory.systemTemp.createTempSync('mdiary_restore_');
    root = Directory(p.join(sandbox.path, 'data'))..createSync();
    Directory(p.join(root.path, 'db')).createSync(recursive: true);
    AppPaths.adopt(
      DataRoot(path: root.path, source: DataRootSource.userChosen),
    );
    await AppPaths.adoptLibrary(p.join(root.path, 'db'));
    final db = AppDatabase.open(AppPaths.databaseFile);
    final entryRepo = EntryRepository(db);
    final attachmentRepo = AttachmentRepository(db);
    final store = AttachmentStore(
      Directory(p.join(root.path, 'attachments')),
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
      filePicker: () async => null,
      directoryPicker: (title) async => null,
      dataRootPath: root.path,
    );
    await state.bootstrap();
  });

  tearDown(() {
    state.dispose();
    state.db.dispose();
    if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
  });

  Future<void> writeEntry(DateTime day, String title, String body) async {
    await state.selectDay(day);
    state.draftChanged(title: title, body: body);
    await state.flushNow();
  }

  test('还原备份：覆盖当前库、先存安全副本、清掉 RAG 索引', () async {
    await writeEntry(DateTime(2026, 12, 1), '备份里的日记', '第一版内容');
    final backup = await state.backupDatabase();

    await writeEntry(DateTime(2026, 12, 5), '还原后应该消失', '后来写的');
    expect(state.entryRepo.query(), hasLength(2));

    // 假的索引文件：还原后必须不存在。
    final index = File(p.join(AppPaths.libraryDir, 'rag', 'index.sqlite'));
    index.parent.createSync(recursive: true);
    index.writeAsBytesSync(<int>[1, 2, 3]);

    final result = await state.restoreBackup(backup);
    expect(result.entries, 1);
    expect(File(result.safetyBackup).existsSync(), isTrue);

    final entries = state.entryRepo.query();
    expect(entries, hasLength(1));
    expect(entries.first.title, '备份里的日记');
    expect(entries.first.bodyMd, '第一版内容');
    expect(index.existsSync(), isFalse);

    // 安全副本在列表里带「还原前自动备份」标记，还能再还原回来。
    final infos = state.listBackupInfos();
    expect(infos.any((info) => info.isBeforeRestore), isTrue);

    final rollback = infos.firstWhere((info) => info.isBeforeRestore);
    final backAgain = await state.restoreBackup(rollback.path);
    expect(backAgain.entries, 2, reason: '还原前的库也要能完整回来');
  }, skip: skip);

  test('拒绝比当前版本更新的备份，当前库不动', () async {
    await writeEntry(DateTime(2026, 12, 2), '现有内容', '不能被动');
    final dir = Directory(state.backupDirectory)..createSync(recursive: true);
    final newer = p.join(dir.path, 'mdiary-newer.sqlite');
    final raw = sqlite3.open(newer);
    raw.execute('PRAGMA user_version = 99');
    raw.execute('CREATE TABLE entries (id TEXT PRIMARY KEY)');
    raw.dispose();

    await expectLater(
      state.restoreBackup(newer),
      throwsA(isA<DataRootMigrationException>()),
    );
    expect(state.entryRepo.query().first.title, '现有内容');
  }, skip: skip);

  test('坏文件不能还原，库保持可用', () async {
    await writeEntry(DateTime(2026, 12, 3), '现有内容', '还在');
    final dir = Directory(state.backupDirectory)..createSync(recursive: true);
    final broken = File(p.join(dir.path, 'mdiary-broken.sqlite'))
      ..writeAsBytesSync(List<int>.filled(4096, 7));

    await expectLater(
      state.restoreBackup(broken.path),
      throwsA(isA<DataRootMigrationException>()),
    );
    expect(state.entryRepo.count(), 1);
  }, skip: skip);

  test('只允许还原 backups 目录里的文件', () async {
    await writeEntry(DateTime(2026, 12, 4), '现有内容', '还在');
    final outside = File(p.join(sandbox.path, 'elsewhere.sqlite'));
    final db = AppDatabase.open(outside.path);
    db.dispose();

    await expectLater(
      state.restoreBackup(outside.path),
      throwsA(isA<DataRootMigrationException>()),
    );
  }, skip: skip);

  test('还原后库还能继续写，schema 已迁移到当前版本', () async {
    await writeEntry(DateTime(2026, 12, 6), '备份内容', '备份正文');
    final backup = await state.backupDatabase();
    await state.restoreBackup(backup);

    final version =
        state.db.raw.select('PRAGMA user_version').first['user_version'];
    expect(version, AppDatabase.schemaVersion);

    await writeEntry(DateTime(2026, 12, 9), '还原后新写', '继续用');
    expect(
      state.entryRepo.query().any((entry) => entry.title == '还原后新写'),
      isTrue,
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