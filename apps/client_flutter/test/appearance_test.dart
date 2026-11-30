@TestOn('windows')
library;

import 'dart:ffi' hide Size;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/core/app_paths.dart';
import 'package:mdiary/data/attachment_repository.dart';
import 'package:mdiary/data/attachment_store.dart';
import 'package:mdiary/data/database.dart';
import 'package:mdiary/data/entry_repository.dart';
import 'package:mdiary/data/markdown_io.dart';
import 'package:mdiary/data/meta_repository.dart';
import 'package:mdiary/state/app_state.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/open.dart';

/// 技术债修复：外观独立 notifier —— 高频 notify 不触发 MaterialApp 监听者。
void main() {
  final dll = _locateSqlite3();
  if (dll != null) {
    open.overrideFor(OperatingSystem.windows, () => DynamicLibrary.open(dll));
  }
  final skip = dll == null;

  late Directory sandbox;
  late AppDatabase db;
  late AppState state;

  setUp(() async {
    sandbox = Directory.systemTemp.createTempSync('mdiary_appearance_');
    final root = Directory(p.join(sandbox.path, 'data'))..createSync();
    Directory(p.join(root.path, 'db')).createSync(recursive: true);
    AppPaths.adopt(
      DataRoot(path: root.path, source: DataRootSource.userChosen),
    );
    await AppPaths.adoptLibrary(p.join(root.path, 'db'));
    db = AppDatabase.open(AppPaths.databaseFile);
    final entries = EntryRepository(db);
    final attachments = AttachmentRepository(db);
    final store = AttachmentStore(
      Directory(p.join(root.path, 'attachments')),
      blobs: attachments,
    );
    state = AppState(
      db: db,
      entryRepo: entries,
      attachmentRepo: attachments,
      metaRepo: MetaRepository(db),
      store: store,
      markdownIo: MarkdownIo(
        entries: entries,
        attachments: attachments,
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
    db.dispose();
    if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
  });

  test('外观持久化：setter 写 app_meta，重开读回', () async {
    state.setThemeMode(ThemeMode.dark);
    state.setUiFont('Microsoft YaHei UI');
    state.setEditorFont('Consolas');
    state.setEditorFontSize(20);
    expect(state.themeMode, ThemeMode.dark);
    expect(state.editorFontSize, 20);

    final entries = EntryRepository(db);
    final attachments = AttachmentRepository(db);
    final store = AttachmentStore(
      Directory(p.join(AppPaths.root.path, 'attachments')),
      blobs: attachments,
    );
    final reopened = AppState(
      db: db,
      entryRepo: entries,
      attachmentRepo: attachments,
      metaRepo: MetaRepository(db),
      store: store,
      markdownIo: MarkdownIo(
        entries: entries,
        attachments: attachments,
        store: store,
      ),
      filePicker: () async => null,
      directoryPicker: (title) async => null,
      dataRootPath: AppPaths.root.path,
    );
    await reopened.bootstrap();
    expect(reopened.themeMode, ThemeMode.dark);
    expect(reopened.uiFont, 'Microsoft YaHei UI');
    expect(reopened.editorFont, 'Consolas');
    expect(reopened.editorFontSize, 20);
    reopened.dispose();
  }, skip: skip);

  test('高频 notify 不触发外观监听者；外观 setter 两边都触发', () async {
    var appearanceHits = 0;
    var stateHits = 0;
    state.appearance.addListener(() => appearanceHits++);
    state.addListener(() => stateHits++);

    state.draftChanged(title: '输入中');
    state.setQuery('搜索');
    expect(stateHits, greaterThan(0));
    expect(appearanceHits, 0, reason: 'MaterialApp 只监听外观，不应被输入/搜索触发');

    state.setEditorFontSize(18);
    expect(appearanceHits, 1);
    expect(stateHits, greaterThan(1));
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
