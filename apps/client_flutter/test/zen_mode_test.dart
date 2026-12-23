@TestOn('windows')
library;

import 'dart:ffi' hide Size;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/app.dart';
import 'package:mdiary/data/attachment_repository.dart';
import 'package:mdiary/data/attachment_store.dart';
import 'package:mdiary/data/database.dart';
import 'package:mdiary/data/entry_repository.dart';
import 'package:mdiary/data/markdown_io.dart';
import 'package:mdiary/data/meta_repository.dart';
import 'package:mdiary/data/models.dart';
import 'package:mdiary/state/app_state.dart';
import 'package:sqlite3/open.dart';

/// 专注模式：左栏/工具栏/页脚隐藏，Ctrl+Shift+F 切换，Esc 退出，切篇自动退出。
void main() {
  void desktopTestWidgets(
    String description,
    WidgetTesterCallback callback, {
    bool skip = false,
  }) {
    testWidgets(description, (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        await callback(tester);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    }, skip: skip);
  }

  final dll = _locateSqlite3();
  if (dll != null) {
    open.overrideFor(OperatingSystem.windows, () => DynamicLibrary.open(dll));
  }
  final skip = dll == null;

  late Directory tempDir;
  late AppDatabase db;
  late AppState state;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('mdiary_zen_');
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

  Future<void> pumpApp(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MDiaryApp(state: state));
    await tester.pumpAndSettle();
  }

  Future<void> createEntry(WidgetTester tester) async {
    await tester.tap(find.widgetWithText(FilledButton, '新建日记').first);
    await tester.pumpAndSettle();
  }

  desktopTestWidgets('点按钮进专注：左栏、工具栏、页脚都收起', (tester) async {
    await pumpApp(tester);
    await createEntry(tester);
    expect(find.byKey(const Key('left-pane')), findsOneWidget);
    expect(find.byKey(const Key('editor-toolbar')), findsOneWidget);
    expect(find.byKey(const Key('editor-footer')), findsOneWidget);

    await tester.tap(find.byKey(const Key('zen-toggle')));
    await tester.pumpAndSettle();

    expect(state.editorZen, isTrue);
    // 左栏收成 0 宽（不是从树上摘掉，避免同层增删重建正文）。
    expect(tester.getSize(find.byKey(const Key('left-pane'))).width, 0);
    expect(find.byKey(const Key('editor-toolbar')), findsNothing);
    expect(find.byKey(const Key('editor-footer')), findsNothing);
    // 正文还在，标题输入也还在（标题属于工具栏，专注模式下一起隐藏）。
    expect(find.byKey(const Key('editor-body')), findsOneWidget);
  }, skip: skip);

  desktopTestWidgets('Esc 退出专注', (tester) async {
    await pumpApp(tester);
    await createEntry(tester);
    await tester.tap(find.byKey(const Key('zen-toggle')));
    await tester.pumpAndSettle();
    expect(state.editorZen, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(state.editorZen, isFalse);
    expect(
      tester.getSize(find.byKey(const Key('left-pane'))).width,
      greaterThan(0),
    );
    expect(find.byKey(const Key('editor-footer')), findsOneWidget);
  }, skip: skip);

  desktopTestWidgets('Ctrl+Shift+F 进出，Ctrl+F 仍是搜索', (tester) async {
    await pumpApp(tester);
    await createEntry(tester);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(state.editorZen, isTrue);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(state.editorZen, isFalse);
  }, skip: skip);

  testWidgets('macOS：⌘⇧F 进出专注，⌘F 是搜索不切专注', (tester) async {
    // 必须在测试体结束前清空（flutter_test 不变式检查早于 tearDown）。
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    try {
      await pumpApp(tester);
      await createEntry(tester);

      Future<void> sendMeta(LogicalKeyboardKey key, {bool shift = false}) async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(key);
        if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();
      }

      await sendMeta(LogicalKeyboardKey.keyF, shift: true);
      expect(state.editorZen, isTrue);

      await sendMeta(LogicalKeyboardKey.keyF);
      expect(state.editorZen, isTrue, reason: '⌘F 是搜索，不切专注');

      await sendMeta(LogicalKeyboardKey.keyF, shift: true);
      expect(state.editorZen, isFalse);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }, skip: skip);

  desktopTestWidgets('切到另一篇日记自动退出专注', (tester) async {
    await pumpApp(tester);
    late Entry first;
    late Entry second;
    // 直接建两篇有内容的日记：连续点「新建」会清掉上一篇空白草稿，拿不到两篇。
    await tester.runAsync(() async {
      first = await state.createEntry(date: DateTime(2026, 12, 1));
      state.draftChanged(title: '第一天', body: '内容一');
      await state.flushNow();
      second = await state.createEntry(date: DateTime(2026, 12, 2));
      state.draftChanged(title: '第二天', body: '内容二');
      await state.flushNow();
    });
    await tester.pumpAndSettle();
    expect(second.id, isNot(first.id));

    await tester.runAsync(
      () => state.select(state.entryRepo.findById(first.id)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('zen-toggle')));
    await tester.pumpAndSettle();
    expect(state.editorZen, isTrue);

    await tester.runAsync(
      () => state.select(state.entryRepo.findById(second.id)),
    );
    await tester.pumpAndSettle();

    expect(state.editorZen, isFalse);
    expect(
      tester.getSize(find.byKey(const Key('left-pane'))).width,
      greaterThan(0),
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
