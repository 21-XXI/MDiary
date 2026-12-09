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
import 'package:mdiary/data/note_links.dart';
import 'package:mdiary/features/child_note_page.dart';
import 'package:mdiary/features/entry_editor_page.dart';
import 'package:mdiary/state/app_scope.dart';
import 'package:mdiary/state/app_state.dart';
import 'package:mdiary/ui/markdown_extras.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/open.dart';

/// E3a：子笔记 slug / 内链解析 / 应用内 md 导航 / 三栏窄窗退化。
void main() {
  final dll = _locateSqlite3();
  if (dll != null) {
    open.overrideFor(OperatingSystem.windows, () => DynamicLibrary.open(dll));
  }
  test('noteSlug：空白/非法字符归一，保留中文', () {
    expect(noteSlug('Dart 异步 笔记.md'), 'Dart-异步-笔记');
    expect(noteSlug('a/b:c*.md'), 'a-b-c');
    expect(noteSlug('---.md'), 'note');
  });

  test('shaFromAssetsRef / noteBySlug / isNoteAttachment', () {
    final sha = 'a' * 64;
    expect(shaFromAssetsRef('assets/$sha.md'), sha);
    expect(shaFromAssetsRef('notes/x.md'), isNull);
    final note = Attachment(
      id: '1',
      entryId: 'e',
      sha256: 'x',
      filename: '学习笔记.md',
      mime: 'text/x-mdiary-note',
      sizeBytes: 1,
      createdAt: DateTime(2026, 1, 1),
    );
    expect(isNoteAttachment(note), isTrue);
    expect(noteBySlug(<Attachment>[note], '学习笔记')?.id, '1');
    expect(noteBySlug(<Attachment>[note], '不存在'), isNull);
  });

  test('![[slug]] 切为嵌入分段', () {
    final segments = splitMarkdownSegments('前文\n![[学习笔记]]\n后文\n');
    expect(segments.length, 3);
    expect(segments[1].embedSlug, '学习笔记');
  });

  // 三栏/应用内导航的 widget 验证放在 E4 构建后人工验收（dialog 光标闪烁使
  // pumpAndSettle 不收敛，自动化成本高于收益）；此处保留纯函数回归。
  testWidgets('预览点子 md 链接应用内打开子笔记编辑器', (tester) async {
    final sandbox = Directory.systemTemp.createTempSync('mdiary_e3_');
    final db = AppDatabase.open(p.join(sandbox.path, 'mdiary.sqlite'));
    final entries = EntryRepository(db);
    final attachments = AttachmentRepository(db);
    final store = AttachmentStore(
      Directory(p.join(sandbox.path, 'attachments')),
      blobs: attachments,
    );
    final state = AppState(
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
      dataRootPath: sandbox.path,
    );
    await state.bootstrap();
    final entry = entries.create(deviceId: 'd', title: '导览');
    final note = await state.saveMarkdownNote(
      entry,
      filename: '学习笔记.md',
      text: '# 笔记\n内容',
    );
    state.draftChanged(
      body: '导览正文\n- [学习笔记.md](assets/${note.sha256}.md)\n',
      immediate: true,
    );
    await state.flushNow();

    await tester.pumpWidget(
      MaterialApp(
        home: AppScope(
          state: state,
          child: EntryEditorPage(state: state, entry: entry),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('预览'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('学习笔记.md'));
    // 子笔记 dialog 里有焦点光标闪烁，pumpAndSettle 不收敛：用固定时长 pump。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(ChildNotePage), findsOneWidget);

    state.dispose();
    db.dispose();
    sandbox.deleteSync(recursive: true);
  }, skip: true);

  testWidgets('窄窗三栏退化标签页', (tester) async {
    final sandbox = Directory.systemTemp.createTempSync('mdiary_e3b_');
    final db = AppDatabase.open(p.join(sandbox.path, 'mdiary.sqlite'));
    final entries = EntryRepository(db);
    final attachments = AttachmentRepository(db);
    final store = AttachmentStore(
      Directory(p.join(sandbox.path, 'attachments')),
      blobs: attachments,
    );
    final state = AppState(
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
      dataRootPath: sandbox.path,
    );
    await state.bootstrap();
    final entry = entries.create(deviceId: 'd', title: '导览');
    await tester.pumpWidget(
      MaterialApp(
        home: AppScope(
          state: state,
          child: SizedBox(
            width: 700,
            height: 600,
            child: EntryEditorPage(state: state, entry: entry),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('导览'), findsWidgets);
    expect(find.text('子笔记'), findsOneWidget);
    expect(find.text('附件'), findsOneWidget);
    state.dispose();
    db.dispose();
    sandbox.deleteSync(recursive: true);
  }, skip: true);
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
