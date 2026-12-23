@TestOn('windows')
library;

import 'dart:ffi' hide Size;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/app.dart';
import 'package:mdiary/data/attachment_repository.dart';
import 'package:mdiary/data/attachment_store.dart';
import 'package:mdiary/data/database.dart';
import 'package:mdiary/data/entry_repository.dart';
import 'package:mdiary/data/markdown_io.dart';
import 'package:mdiary/data/meta_repository.dart';
import 'package:mdiary/features/level_tree.dart';
import 'package:mdiary/state/app_state.dart';
import 'package:sqlite3/open.dart';

/// 布局回归：不同窗口尺寸下不应出现 RenderFlex 溢出。
/// Flutter 在溢出时会抛 FlutterError，测试里用 takeException 断言即可。
/// 桌面（Windows）界面测试包装：flutter_test 默认把 defaultTargetPlatform 设成
/// Android，会让移动端分支（隐藏 RAG/Agent/多库等）生效；这些用例测的是桌面布局，
/// 统一在测试体内切到 Windows 并在结束前清空（flutter_test 不变式要求）。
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
    tempDir = Directory.systemTemp.createTempSync('mdiary_layout_');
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

  Future<void> pumpAt(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MDiaryApp(state: state));
    await tester.pumpAndSettle();
  }

  for (final size in <Size>[
    const Size(800, 600), // 小窗
    const Size(1024, 720), // 常见笔记本
    const Size(1440, 900), // 桌面
  ]) {
    desktopTestWidgets('${size.width.toInt()}x${size.height.toInt()}：首页与编辑器无溢出', (
      tester,
    ) async {
      await pumpAt(tester, size);
      expect(
        tester.takeException(),
        isNull,
        reason: '首页在 ${size.width.toInt()} 宽下溢出',
      );

      // 新建并进入编辑器
      final newButton = find.widgetWithText(FilledButton, '新建日记');
      await tester.tap(newButton.first);
      await tester.pumpAndSettle();
      expect(
        tester.takeException(),
        isNull,
        reason: '编辑器在 ${size.width.toInt()} 宽下溢出',
      );

      // 三种视图模式都过一遍
      for (final mode in <String>['源码', '渲染']) {
        await tester.tap(find.text(mode));
        await tester.pumpAndSettle();
        expect(
          tester.takeException(),
          isNull,
          reason: '$mode 模式在 ${size.width.toInt()} 宽下溢出',
        );
      }
    }, skip: skip);
  }

  desktopTestWidgets('窗口从宽变窄再变宽，布局可恢复且无溢出', (tester) async {
    await pumpAt(tester, const Size(1440, 900));
    await tester.tap(find.widgetWithText(FilledButton, '新建日记').first);
    await tester.pumpAndSettle();

    for (final size in <Size>[
      const Size(700, 560),
      const Size(1200, 800),
      const Size(640, 520),
    ]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      expect(
        tester.takeException(),
        isNull,
        reason: '动态调整到 ${size.width.toInt()}x${size.height.toInt()} 时溢出',
      );
    }
  }, skip: skip);

  desktopTestWidgets('超长标题（500 字）与超长单词不撑破布局', (tester) async {
    await pumpAt(tester, const Size(800, 600));

    final longTitle = '超长标题' * 125; // 500 字
    final longWord = 'A' * 300; // 无空格长单词，Text 断行压力更大
    await tester.tap(find.widgetWithText(FilledButton, '新建日记').first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('editor-title')), longTitle);
    await tester.enterText(
      find.byKey(const Key('editor-body')),
      '$longWord\n\n正文',
    );
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull, reason: '编辑态不应溢出');

    // 列表里的标题应单行省略，不换行撑高
    expect(find.textContaining('超长标题'), findsWidgets);

    for (final mode in <String>['源码', '渲染']) {
      await tester.tap(find.text(mode));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: '$mode 下超长内容不应溢出');
    }
  }, skip: skip);

  desktopTestWidgets('左栏三级导航常驻：1/2/3 竖排且有可用高度，Agent 在右栏', (tester) async {
    await pumpAt(tester, const Size(1280, 820));
    await tester.tap(find.widgetWithText(FilledButton, '新建日记').first);
    await tester.pumpAndSettle();

    final entry = state.selected!;
    // 建一篇子笔记（真 IO 走 runAsync）
    await tester.runAsync(
      () => state.saveMarkdownNote(
        entry,
        filename: '学习笔记.md',
        text: '# 笔记\n',
      ),
    );
    await tester.pumpAndSettle();

    // 三级：主笔记行 + 子笔记段 + 附件段
    expect(find.text('三级导航'), findsOneWidget);
    expect(find.text('子笔记 1'), findsOneWidget);
    expect(find.text('附件 0'), findsOneWidget);
    expect(find.text('学习笔记'), findsOneWidget);

    // 导航是左栏主体，要有可用高度（不能只剩一个标题条）
    final tree = find.byType(LevelTree);
    expect(tree, findsOneWidget);
    expect(
      tester.getSize(tree).height,
      greaterThan(120),
      reason: '1280x820 下三级导航至少 120 高，否则子笔记/附件点不到',
    );

    // 头部不再有「新建日记」按钮：创建走 Ctrl+N / 空库按钮
    expect(find.widgetWithText(FilledButton, '新建日记'), findsNothing);

    // Agent 栏是右侧独立一栏：展开后左栏导航仍在
    await tester.tap(find.byTooltip('展开 Agent 栏'));
    await tester.pumpAndSettle();
    expect(find.text('三级导航'), findsOneWidget);
    expect(tester.takeException(), isNull, reason: '展开 Agent 栏不应溢出');

    // 收起：面板头部按钮收掉右栏，右缘细条入口回来
    await tester.tap(find.byTooltip('收起助手栏（Esc）'));
    await tester.pumpAndSettle();
    expect(find.text('三级导航'), findsOneWidget);
    expect(find.byTooltip('展开 Agent 栏'), findsOneWidget);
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

