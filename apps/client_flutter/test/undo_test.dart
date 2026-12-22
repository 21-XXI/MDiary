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
import 'package:mdiary/features/entry_editor_page.dart';
import 'package:mdiary/state/app_state.dart';
import 'package:sqlite3/open.dart';

/// 撤销/重做：Flutter 自带的 UndoHistory 接不住程序化改写，
/// 这里验证我们自己那套快照栈（Ctrl+Z / Ctrl+Shift+Z / 菜单）。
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
    tempDir = Directory.systemTemp.createTempSync('mdiary_undo_');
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
    await tester.tap(find.widgetWithText(FilledButton, '新建日记').first);
    await tester.pumpAndSettle();
  }

  TextEditingController bodyController(WidgetTester tester) => tester
      .widget<TextField>(find.byKey(const Key('editor-body')))
      .controller!;

  Future<void> ctrl(
    WidgetTester tester,
    LogicalKeyboardKey key, {
    bool shift = false,
  }) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(key);
    if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
  }

  Future<void> settleSave(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(() => state.flushNow());
    await tester.pumpAndSettle();
  }

  Future<void> cmd(
    WidgetTester tester,
    LogicalKeyboardKey key, {
    bool shift = false,
  }) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(key);
    if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pumpAndSettle();
  }

  testWidgets('打字后 Ctrl+Z 回到上一状态，并落库', (tester) async {
    await pumpApp(tester);
    await tester.enterText(find.byKey(const Key('editor-body')), '第一段');
    await tester.pump();
    final controller = bodyController(tester);
    expect(controller.text, '第一段');

    await ctrl(tester, LogicalKeyboardKey.keyZ);
    expect(controller.text, '');

    await settleSave(tester);
    expect(state.entryRepo.findById(state.selected!.id)!.bodyMd, '');
  }, skip: skip);

  testWidgets('撤销/重做后光标回到快照位置', (tester) async {
    await pumpApp(tester);
    await tester.enterText(find.byKey(const Key('editor-body')), '第一段第二段');
    await tester.pump();
    final controller = bodyController(tester);
    controller.selection = const TextSelection.collapsed(offset: 3);
    await tester.pump();
    // 在中间插入一个字（光标 3 -> 4），快照记录的是插入前的光标位置 3。
    controller.value = const TextEditingValue(
      text: '第一段X第二段',
      selection: TextSelection.collapsed(offset: 4),
    );
    await tester.pump();

    await ctrl(tester, LogicalKeyboardKey.keyZ);
    expect(controller.text, '第一段第二段');
    expect(controller.selection, const TextSelection.collapsed(offset: 3));

    await ctrl(tester, LogicalKeyboardKey.keyY);
    expect(controller.text, '第一段X第二段');
    expect(controller.selection, const TextSelection.collapsed(offset: 4));
    await settleSave(tester);
  }, skip: skip);

  testWidgets('程序化改正文（勾任务/命令面板）也能撤销与重做', (tester) async {
    await pumpApp(tester);
    await tester.enterText(find.byKey(const Key('editor-body')), '- [ ] 买牛奶');
    await tester.pump();
    final controller = bodyController(tester);

    // 模拟勾选任务：直接整篇改写，不经过键盘
    controller.text = '- [x] 买牛奶';
    await tester.pump();
    expect(controller.text, '- [x] 买牛奶');

    await ctrl(tester, LogicalKeyboardKey.keyZ);
    expect(controller.text, '- [ ] 买牛奶');

    await ctrl(tester, LogicalKeyboardKey.keyZ, shift: true);
    expect(controller.text, '- [x] 买牛奶');
    await settleSave(tester);
  }, skip: skip);

  testWidgets('连续打字合并成一步', (tester) async {
    await pumpApp(tester);
    await tester.enterText(find.byKey(const Key('editor-body')), '起点');
    await tester.pump();
    final controller = bodyController(tester);

    // 先做一次整段改写（当作一步的边界），再从它开始连打两个字
    controller.text = '起点\n第二行';
    await tester.pump();
    for (final suffix in <String>['甲', '乙']) {
      final next = '${controller.text}$suffix';
      controller.value = TextEditingValue(
        text: next,
        selection: TextSelection.collapsed(offset: next.length),
      );
      await tester.pump();
    }
    expect(controller.text, '起点\n第二行甲乙');

    await ctrl(tester, LogicalKeyboardKey.keyZ);
    expect(controller.text, '起点\n第二行', reason: '连续两字只算一步');
    await settleSave(tester);
  }, skip: skip);

  testWidgets('换日记后撤销栈清空，不会把上一篇内容拉过来', (tester) async {
    await pumpApp(tester);
    late Entry first;
    late Entry second;
    await tester.runAsync(() async {
      first = await state.createEntry(date: DateTime(2026, 12, 1));
      state.draftChanged(title: '第一天', body: '内容一');
      await state.flushNow();
      second = await state.createEntry(date: DateTime(2026, 12, 2));
      state.draftChanged(title: '第二天', body: '内容二');
      await state.flushNow();
    });
    await tester.runAsync(
      () => state.select(state.entryRepo.findById(first.id)),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('editor-body')), '改过的内容');
    await tester.pump();

    await tester.runAsync(
      () => state.select(state.entryRepo.findById(second.id)),
    );
    await tester.pumpAndSettle();
    final controller = bodyController(tester);
    expect(controller.text, '内容二');

    await ctrl(tester, LogicalKeyboardKey.keyZ);
    expect(controller.text, '内容二', reason: '撤销栈应当已清空');
  }, skip: skip);

  testWidgets('标题框：Ctrl+Z 回退并落库，换篇后历史清空', (tester) async {
    await pumpApp(tester);
    final title = tester
        .widget<TextField>(find.byKey(const Key('editor-title')))
        .controller!;

    await tester.enterText(find.byKey(const Key('editor-title')), '标题一');
    await tester.pump();
    await tester.enterText(find.byKey(const Key('editor-title')), '标题二');
    await tester.pump();
    expect(title.text, '标题二');

    // 焦点在标题框里：走标题自己的撤销栈
    await tester.showKeyboard(find.byKey(const Key('editor-title')));
    await ctrl(tester, LogicalKeyboardKey.keyZ);
    expect(title.text, '标题一');

    await settleSave(tester);
    expect(state.entryRepo.findById(state.selected!.id)!.title, '标题一');

    // 换到另一篇：标题撤销栈不能把上一篇标题拉过来
    await tester.runAsync(() async {
      final another = await state.createEntry(date: DateTime(2026, 12, 9));
      state.draftChanged(title: '另一篇', body: '内容');
      await state.flushNow();
      await state.select(state.entryRepo.findById(another.id));
    });
    await tester.pumpAndSettle();
    // 换篇后编辑区可能整个重建，重新取一次 controller 再断言。
    final otherTitle = tester
        .widget<TextField>(find.byKey(const Key('editor-title')))
        .controller!;
    expect(otherTitle.text, '另一篇');
    await ctrl(tester, LogicalKeyboardKey.keyZ);
    expect(otherTitle.text, '另一篇', reason: '换篇后标题撤销栈应清空');
  }, skip: skip);

  testWidgets('子笔记编辑区：Ctrl+Z 也能回退', (tester) async {
    late Entry entry;
    late Attachment note;
    await tester.runAsync(() async {
      entry = await state.createEntry(date: DateTime(2026, 12, 3));
      state.draftChanged(title: '带子笔记', body: '主笔记');
      await state.flushNow();
      note = await state.saveMarkdownNote(entry, filename: '清单.md', text: '');
    });

    tester.view.physicalSize = const Size(1280, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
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

    final editor = find.byKey(const Key('child-note-editor'));
    expect(editor, findsOneWidget);
    await tester.enterText(editor, '第一行');
    await tester.pump();
    final controller = tester.widget<TextField>(editor).controller!;
    expect(controller.text, '第一行');

    await tester.enterText(editor, '第一行加一句');
    await tester.pump();
    await ctrl(tester, LogicalKeyboardKey.keyZ);
    expect(controller.text, '第一行');
  }, skip: skip);

  testWidgets('macOS：⌘Z / ⇧⌘Z 撤销重做，⌘Y 也能重做', (tester) async {
    // 必须在测试体结束前清空（flutter_test 不变式检查早于 tearDown）。
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    try {
      await pumpApp(tester);
      await tester.enterText(find.byKey(const Key('editor-body')), '第一段');
      await tester.pump();
      final controller = bodyController(tester);
      expect(controller.text, '第一段');

      await cmd(tester, LogicalKeyboardKey.keyZ);
      expect(controller.text, '', reason: 'macOS 上 ⌘Z 撤销');

      await cmd(tester, LogicalKeyboardKey.keyZ, shift: true);
      expect(controller.text, '第一段', reason: '⇧⌘Z 重做');

      await cmd(tester, LogicalKeyboardKey.keyZ);
      expect(controller.text, '');
      await cmd(tester, LogicalKeyboardKey.keyY);
      expect(controller.text, '第一段', reason: '⌘Y 也重做');
      await settleSave(tester);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }, skip: skip);

  testWidgets('Windows：⌘ 不是主修饰键，⌘Z 不触发撤销', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await pumpApp(tester);
      await tester.enterText(find.byKey(const Key('editor-body')), '第一段');
      await tester.pump();
      final controller = bodyController(tester);

      await cmd(tester, LogicalKeyboardKey.keyZ);
      expect(controller.text, '第一段');
      await settleSave(tester);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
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
