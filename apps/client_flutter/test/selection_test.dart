@TestOn('windows')
library;

import 'dart:ffi' hide Size;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/app.dart';
import 'package:mdiary/data/attachment_repository.dart';
import 'package:mdiary/data/attachment_store.dart';
import 'package:mdiary/data/database.dart';
import 'package:mdiary/data/entry_repository.dart';
import 'package:mdiary/data/markdown_io.dart';
import 'package:mdiary/data/meta_repository.dart';
import 'package:mdiary/features/entry_editor_page.dart';
import 'package:mdiary/state/app_state.dart';
import 'package:sqlite3/open.dart';

/// 预览区可选中复制：渲染视图整篇包在 SelectionArea 里。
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
    tempDir = Directory.systemTemp.createTempSync('mdiary_select_');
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
      filePicker: () async => null,
      directoryPicker: (title) async => null,
      dataRootPath: tempDir.path,
    );
    await state.bootstrap();
  });

  tearDown(() {
    state.dispose();
    db.dispose();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  testWidgets('主笔记预览：整篇包在 SelectionArea 里，可以拖选复制', (tester) async {
    tester.view.physicalSize = const Size(1280, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MDiaryApp(state: state));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '新建日记').first);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('editor-body')),
      '这段文字应该可以被选中复制。',
    );
    await tester.pump(const Duration(milliseconds: 900));

    await tester.tap(find.text('渲染'));
    await tester.pumpAndSettle();

    expect(find.byType(SelectionArea), findsWidgets, reason: '预览区要能拖选');
    expect(find.textContaining('应该可以被选中'), findsWidgets);
  }, skip: skip);

  testWidgets('子笔记预览同样可选', (tester) async {
    tester.view.physicalSize = const Size(1280, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    late dynamic entry;
    late dynamic note;
    await tester.runAsync(() async {
      entry = await state.createEntry(date: DateTime(2026, 12, 4));
      state.draftChanged(title: '带子笔记', body: '主笔记内容');
      await state.flushNow();
      note = await state.saveMarkdownNote(
        entry,
        filename: '清单.md',
        text: '子笔记正文，也该能选中。',
      );
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: EntryEditorPage(
            state: state,
            entry: entry,
            activeChildId: note.id,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 子笔记切到预览
    await tester.tap(find.text('预览'));
    await tester.pumpAndSettle();
    expect(find.byType(SelectionArea), findsWidgets);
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
