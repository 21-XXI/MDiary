@TestOn('windows')
library;

import 'dart:ffi' hide Size;
import 'dart:io';
import 'dart:ui' show AppExitResponse;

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
import 'package:mdiary/features/settings_page.dart';
import 'package:mdiary/features/star_map/cosmos_layout.dart';
import 'package:mdiary/features/star_map/star_map_page.dart';
import 'package:mdiary/features/star_map/star_map_layout.dart';
import 'package:mdiary/state/app_state.dart';
import 'package:mdiary/ui/md_fix/md_view_plus.dart';
import 'package:mdiary/ui/month_calendar.dart';
import 'package:mdiary/ui/widgets.dart';
import 'package:sqlite3/open.dart';

/// 界面级 widget 测试（无头）：自动保存、预览切换、快捷键、搜索。
/// 与 data_layer_test 一样需要 sqlite3.dll，缺失时整组跳过。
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
  final skipWidgetTests = dll == null;

  late Directory tempDir;
  late AppDatabase db;
  late AppState state;

  // 注入给 AppState 的假对话框：测试里直接指定返回值
  String? nextDirectory;
  PickedFile? nextPickedFile;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('mdiary_ui_');
    db = AppDatabase.inMemory();
    final entryRepo = EntryRepository(db);
    final attachmentRepo = AttachmentRepository(db);
    final store = AttachmentStore(Directory('${tempDir.path}/attachments'));
    nextDirectory = null;
    nextPickedFile = null;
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
      filePicker: () async => nextPickedFile,
      directoryPicker: (title) async => nextDirectory,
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

  /// 等待真实的异步 IO（文件读写）完成：pumpAndSettle 只推进帧，不会等待 Future。
  Future<void> settleAsync(WidgetTester tester) async {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 400));
    });
    await tester.pumpAndSettle();
  }

  /// 触发真实文件 IO 的点击必须在 runAsync 中执行，
  /// 否则 fake-async 区里 `File.writeAsBytes` 的 Future 永远不会完成。
  Future<void> tapAsync(WidgetTester tester, Finder finder) async {
    await tester.runAsync(() async {
      await tester.tap(finder);
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await tester.pumpAndSettle();
  }

  desktopTestWidgets('新建 -> 输入 -> 800ms 后自动落库', (tester) async {
    await pumpApp(tester);
    await createEntry(tester);

    expect(state.selected, isNotNull);
    expect(state.entryRepo.count(), 1);

    await tester.enterText(find.byKey(const Key('editor-title')), '杭州三日');
    await tester.enterText(
      find.byKey(const Key('editor-body')),
      '# 第一天\n西湖下雨。',
    );
    await tester.pump(const Duration(milliseconds: 300));

    // 防抖未到时不应写入
    var saved = state.entryRepo.findById(state.selected!.id)!;
    expect(saved.title, isEmpty);

    await tester.pump(const Duration(milliseconds: 700));
    await tester.pumpAndSettle();

    saved = state.entryRepo.findById(state.selected!.id)!;
    expect(saved.title, '杭州三日');
    expect(saved.bodyMd, contains('西湖下雨'));
    expect(saved.rev, greaterThan(1));
  }, skip: skipWidgetTests);

  desktopTestWidgets('关窗请求会强制落库（最后 0.8s 输入不丢）', (tester) async {
    await pumpApp(tester);
    await createEntry(tester);
    await tester.enterText(find.byKey(const Key('editor-title')), '关窗前输入');
    await tester.enterText(find.byKey(const Key('editor-body')), '还没到 800ms');
    await tester.pump(const Duration(milliseconds: 200));

    // 防抖还没触发，数据库里仍是空的
    final entryId = state.selected!.id;
    expect(state.entryRepo.findById(entryId)!.title, isEmpty);

    final response = await tester.binding.handleRequestAppExit();
    expect(response, AppExitResponse.exit);
    await tester.pumpAndSettle();

    final saved = state.entryRepo.findById(entryId)!;
    expect(saved.title, '关窗前输入');
    expect(saved.bodyMd, '还没到 800ms');
  }, skip: skipWidgetTests);

  desktopTestWidgets('切换预览后渲染 Markdown', (tester) async {
    await pumpApp(tester);
    await createEntry(tester);
    await tester.enterText(
      find.byKey(const Key('editor-body')),
      '**粗体** 与 `代码`',
    );
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pumpAndSettle();

    await tester.tap(find.text('渲染'));
    await tester.pumpAndSettle();

    expect(find.byType(MarkdownViewPlus), findsOneWidget);
    expect(find.textContaining('粗体'), findsWidgets);
  }, skip: skipWidgetTests);

  desktopTestWidgets('Ctrl+N 遵循一天一个主文件', (tester) async {
    await pumpApp(tester);
    await createEntry(tester);
    await tester.enterText(find.byKey(const Key('editor-body')), '第一篇的内容');
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pumpAndSettle();
    expect(state.entryRepo.count(), 1);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyN);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyN);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(state.entryRepo.count(), 1, reason: '不应再建第二篇');
    expect(state.selected?.bodyMd, contains('第一篇的内容'));
  }, skip: skipWidgetTests);

  desktopTestWidgets('macOS：⌘N 新建日记，搜索框提示显示 ⌘F', (tester) async {
    // 必须在测试体结束前清空（flutter_test 不变式检查早于 tearDown）。
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    try {
      await pumpApp(tester);
      expect(
        find.widgetWithText(TextField, '搜索标题、正文或标签（⌘F）'),
        findsOneWidget,
      );
      expect(state.entryRepo.count(), 0);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyN);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyN);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pumpAndSettle();

      expect(state.entryRepo.count(), 1);
      expect(state.selected, isNotNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }, skip: skipWidgetTests);

  desktopTestWidgets('搜索按中文子串过滤，清空后恢复', (tester) async {
    await pumpApp(tester);
    await createEntry(tester);
    await tester.enterText(find.byKey(const Key('editor-body')), '龙井村喝茶');
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pumpAndSettle();

    final searchField = find.widgetWithText(TextField, '搜索标题、正文或标签（Ctrl+F）');
    await tester.enterText(searchField, '龙井');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(state.entries.length, 1);

    await tester.enterText(searchField, '不存在的内容');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(state.entries, isEmpty);
    expect(find.text('没有匹配的日记'), findsOneWidget);

    await tester.enterText(searchField, '');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(state.entries.length, 1);
  }, skip: skipWidgetTests);

  desktopTestWidgets('空主笔记在切换条目时不再被清理（导览允许全空）', (tester) async {
    await pumpApp(tester);
    await createEntry(tester);
    await tester.enterText(find.byKey(const Key('editor-body')), '有内容的日记');
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pumpAndSettle();
    final firstId = state.selected!.id;

    // 主笔记一天一篇、可以为空：不再有"空草稿自动 purge"。
    await tester.runAsync(() async {
      await state.createEntry();
      await state.refresh();
    });
    await tester.pumpAndSettle();
    expect(state.entryRepo.count(), 2);

    // 左栏常驻三级导航：先搜索调出结果列表，再点选切篇。
    await tester.enterText(
      find.widgetWithText(TextField, '搜索标题、正文或标签（Ctrl+F）'),
      '有内容',
    );
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('有内容的日记').first);
    await tester.pumpAndSettle();
    expect(state.entryRepo.count(), 2, reason: '空主笔记要留着，它是当天导览');
    expect(state.entryRepo.findById(firstId), isNotNull);
  }, skip: skipWidgetTests);

  desktopTestWidgets('超过上限的附件被拒绝，且不写库', (tester) async {
    await pumpApp(tester);
    await createEntry(tester);
    // 用 1 KB 上限的 store 验证「超限」分支，避免真的分配 100 MB
    state.store = AttachmentStore(
      Directory('${tempDir.path}/attachments'),
      maxFileBytes: 1024,
    );
    nextPickedFile = PickedFile(
      name: 'huge.bin',
      bytes: Uint8List(2048),
    );

    await tapAsync(tester, find.byTooltip('插入附件（≤ 100 MB）'));
    await tester.pumpAndSettle();

    final entry = state.selected!;
    expect(entry.bodyMd, isEmpty, reason: '被拒绝时不应插入引用');
    expect(state.attachmentCountOf(entry.id), 0, reason: '被拒绝时不应写附件表');
    // 附件目录可能压根没被创建（更彻底），存在时也不应有文件
    final archiveDir = Directory('${tempDir.path}/attachments');
    final archiveFiles = archiveDir.existsSync()
        ? archiveDir.listSync(recursive: true).whereType<File>().toList()
        : <File>[];
    expect(archiveFiles.length, 0, reason: '被拒绝时不应落盘');
    expect(find.textContaining('添加附件失败'), findsOneWidget);
  }, skip: skipWidgetTests);

  desktopTestWidgets('10,000 字长文：保存、重载与预览均正常', (tester) async {
    await pumpApp(tester);
    await createEntry(tester);
    final longBody = List<String>.generate(
      400,
      (i) => '第 $i 段：这是一段用于模拟长文的文字，包含中文与 English 混排。',
    ).join('\n');
    expect(longBody.length, greaterThan(10000));

    await tester.enterText(find.byKey(const Key('editor-body')), longBody);
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pumpAndSettle();

    final saved = state.entryRepo.findById(state.selected!.id)!;
    expect(saved.bodyMd.length, longBody.length);

    await tester.tap(find.text('渲染'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '长文预览不应抛异常');

    await tester.tap(find.text('源码'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }, skip: skipWidgetTests);

  desktopTestWidgets('工具栏导出按钮生成 .md 文件', (tester) async {
    await pumpApp(tester);
    await createEntry(tester);
    await tester.enterText(find.byKey(const Key('editor-title')), '导出一篇');
    await tester.enterText(find.byKey(const Key('editor-body')), '正文内容');
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pumpAndSettle();

    final outDir = Directory('${tempDir.path}/export')..createSync();
    nextDirectory = outDir.path;
    await tapAsync(tester, find.byTooltip('导出为 .md'));

    final files = outDir.listSync().whereType<File>().toList();
    expect(files.length, 1);
    expect(files.first.path, endsWith('.md'));
    expect(files.first.readAsStringSync(), contains('导出一篇'));
  }, skip: skipWidgetTests);

  desktopTestWidgets('插入附件：写库、落盘并插入正文引用', (tester) async {
    await pumpApp(tester);
    await createEntry(tester);
    nextPickedFile = PickedFile(name: 'shot.png', bytes: _tinyPng);

    await tapAsync(tester, find.byTooltip('插入附件（≤ 100 MB）'));
    await tester.pump(const Duration(milliseconds: 900));
    await settleAsync(tester);

    final entry = state.selected!;
    expect(entry.bodyMd, contains('![shot.png](assets/'));
    expect(entry.bodyMd, contains('.png'));
    expect(state.attachmentCountOf(entry.id), 1);
    final archiveFiles = Directory('${tempDir.path}/attachments')
        .listSync(recursive: true)
        .whereType<File>()
        .toList();
    expect(archiveFiles.length, 1, reason: '附件应按内容哈希落盘');
  }, skip: skipWidgetTests);

  desktopTestWidgets('设置页整库导出 + 从目录导入', (tester) async {
    tester.view.physicalSize = const Size(1280, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MDiaryApp(state: state));
    await tester.pumpAndSettle();
    await createEntry(tester);
    await tester.enterText(find.byKey(const Key('editor-title')), '第一篇');
    await tester.enterText(find.byKey(const Key('editor-body')), '内容一');
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pumpAndSettle();

    // 整库导出
    final libDir = Directory('${tempDir.path}/lib_out')..createSync();
    nextDirectory = libDir.path;
    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsOneWidget);

    final settingsScrollable = find
        .descendant(
          of: find.byType(SettingsPage),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(
      find.text('整库导出'),
      200,
      scrollable: settingsScrollable,
    );
    await tester.ensureVisible(find.text('整库导出'));
    await tester.pumpAndSettle();
    await tapAsync(tester, find.text('整库导出'));
    expect(libDir.listSync().whereType<File>().length, 1);
    // 从目录导入一个外部 .md
    final importDir = Directory('${tempDir.path}/in_dir')..createSync();
    File('${importDir.path}/外部.md')
        .writeAsStringSync('---\ntitle: 外部导入\ndate: 2026-05-01\n---\n\n导入的正文');
    nextDirectory = importDir.path;
    await tester.scrollUntilVisible(
      find.text('从目录导入 .md'),
      200,
      scrollable: settingsScrollable,
    );
    await tester.ensureVisible(find.text('从目录导入 .md'));
    await tester.pumpAndSettle();
    await tapAsync(tester, find.text('从目录导入 .md'));

    expect(state.entryRepo.count(), 2);
    expect(state.entries.any((entry) => entry.title == '外部导入'), isTrue);

    // SnackBar 的计时器是在 runAsync 的真实时钟里创建的：必须用真实等待放掉，
    // 否则测试结束、Widget 树销毁后回调会触发 "mounted is not true" 断言。
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(seconds: 5));
    });
    await tester.pumpAndSettle();
  }, skip: skipWidgetTests);

  desktopTestWidgets('1000 篇时搜索结果列表惰性构建（首屏只建可见项）', (tester) async {
    db.raw.execute('BEGIN');
    for (var i = 0; i < 1000; i++) {
      state.entryRepo.create(
        deviceId: 'perf',
        date: DateTime(2024, 1, 1).add(Duration(days: i)),
        title: '第 $i 篇',
        body: '第 $i 篇的正文内容',
      );
    }
    db.raw.execute('COMMIT');
    await state.refresh();

    final watch = Stopwatch()..start();
    await pumpApp(tester);
    watch.stop();

    // 左栏常驻三级导航；搜索时才显示结果列表（'篇' 命中全部 1000 条）。
    await tester.enterText(
      find.widgetWithText(TextField, '搜索标题、正文或标签（Ctrl+F）'),
      '篇',
    );
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();

    final tiles = find.byType(EntryListTile).evaluate().length;
    debugPrint(
      'LIST1000 firstFrame=${watch.elapsedMilliseconds}ms tiles=$tiles entries=${state.entries.length}',
    );

    expect(state.entries.length, 1000);
    expect(tiles, greaterThan(0));
    // 惰性构建：不应把 1000 条全建出来（视口 + cacheExtent 内通常十几到几十条）
    expect(tiles, lessThan(60), reason: '列表应惰性构建，而不是一次渲染全部 1000 条');
  }, skip: skipWidgetTests);

  desktopTestWidgets('默认数据目录不可写时，首页常驻提示改用的目录', (tester) async {
    final noticeState = AppState(
      db: db,
      entryRepo: state.entryRepo,
      attachmentRepo: state.attachmentRepo,
      metaRepo: state.metaRepo,
      store: state.store,
      markdownIo: state.markdownIo,
      filePicker: () async => null,
      directoryPicker: (title) async => null,
      dataRootPath: '${tempDir.path}/MDiaryData',
      dataRootNotice: r'C:\Users\demo\AppData\Roaming\MDiary（拒绝访问，errno = 5）',
    );
    await noticeState.bootstrap();
    addTearDown(noticeState.dispose);

    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MDiaryApp(state: noticeState));
    await tester.pumpAndSettle();

    expect(find.textContaining('默认数据目录不可写'), findsOneWidget);
    expect(find.textContaining('MDiaryData'), findsOneWidget);
    expect(tester.takeException(), isNull, reason: '提示条不应把 800x600 的布局挤溢出');

    // 文字再长也不能把「打开目录」按钮顶出可视区域
    final button = tester.getRect(find.widgetWithText(TextButton, '打开目录'));
    expect(button.right, lessThanOrEqualTo(tester.view.physicalSize.width));
  }, skip: skipWidgetTests);

  desktopTestWidgets('设置页展示当前库与库操作入口', (tester) async {
    tester.view.physicalSize = const Size(1280, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MDiaryApp(state: state));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsOneWidget);

    final scrollable = find
        .descendant(
          of: find.byType(SettingsPage),
          matching: find.byType(Scrollable),
        )
        .first;
    for (final label in <String>['当前库', '切换 / 新建库', '导入新库', '合并库']) {
      await tester.scrollUntilVisible(find.text(label), 200, scrollable: scrollable);
      expect(find.text(label), findsOneWidget, reason: '缺少「$label」入口');
    }
    expect(find.text(state.libraryPath), findsWidgets, reason: '要显示当前库路径');
  }, skip: skipWidgetTests);

  desktopTestWidgets('Android：首页与设置页隐藏 RAG/Agent/多库/模型/快捷键等桌面入口，星图保留', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(MDiaryApp(state: state));
      await tester.pumpAndSettle();

      expect(find.byTooltip('RAG（问答 / 日报 / 档案）'), findsNothing);
      expect(find.byTooltip('展开 Agent 栏'), findsNothing);
      expect(find.byKey(const Key('assistant-pane')), findsNothing);
      expect(find.byTooltip('星图'), findsOneWidget, reason: '星图按 §11.3 保留');
      expect(find.byTooltip('设置'), findsOneWidget);

      await tester.tap(find.byTooltip('设置'));
      await tester.pumpAndSettle();
      expect(find.byType(SettingsPage), findsOneWidget);

      // 顶部区域直接可见的桌面项：模型 / 隐私与云端 / 多库操作都不应出现。
      for (final hidden in <String>['模型', '隐私与云端', '切换 / 新建库', '导入新库', '合并库']) {
        expect(find.text(hidden), findsNothing, reason: '移动端不应出现「$hidden」');
      }
      expect(find.text('当前库'), findsOneWidget);
      expect(find.text(state.libraryPath), findsWidgets);

      // 滚到底：快捷键/检查更新也隐藏，程序数据目录仍展示（来源为沙箱或测试路径）。
      final scrollable = find
          .descendant(
            of: find.byType(SettingsPage),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.drag(scrollable, const Offset(0, -4000));
      await tester.pumpAndSettle();
      expect(find.text('快捷键'), findsNothing);
      expect(find.textContaining('检查更新'), findsNothing);
      expect(find.text('程序数据目录'), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }, skip: skipWidgetTests);

  desktopTestWidgets('左侧日历：切到上个月点 15 号，新建那天的日记', (tester) async {
    await pumpApp(tester);
    final calendar = find.byType(MonthCalendar);
    expect(calendar, findsOneWidget);

    await tester.tap(
      find.descendant(of: calendar, matching: find.byTooltip('上个月')),
    );
    await tester.pumpAndSettle();
    final month = state.calendarMonth;

    await tester.tap(
      find.descendant(of: calendar, matching: find.text('15')).first,
    );
    await tester.pumpAndSettle();

    expect(state.selected, isNotNull);
    expect(state.selected!.entryDate, DateTime(month.year, month.month, 15));
    expect(state.entryRepo.count(), 1);
    expect(state.selectedDate, DateTime(month.year, month.month, 15));
  }, skip: skipWidgetTests);

  desktopTestWidgets('左侧日历：那天已有日记时再次点开不会重复新建', (tester) async {
    await pumpApp(tester);
    final calendar = find.byType(MonthCalendar);

    await tester.tap(
      find.descendant(of: calendar, matching: find.byTooltip('上个月')),
    );
    await tester.pumpAndSettle();
    final month = state.calendarMonth;

    await tester.tap(
      find.descendant(of: calendar, matching: find.text('8')).first,
    );
    await tester.pumpAndSettle();
    final firstId = state.selected!.id;

    // 写点内容：空草稿在切换日期时会被清理掉，那就测不出「重复新建」了
    await tester.enterText(find.byKey(const Key('editor-title')), '八号');
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pumpAndSettle();

    // 切到今天，再切回上个月 8 号
    await tester.tap(find.text('今天'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('editor-title')), '今天写的');
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(MonthCalendar),
        matching: find.byTooltip('上个月'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(MonthCalendar),
        matching: find.text('8'),
      ).first,
    );
    await tester.pumpAndSettle();

    expect(state.selected!.id, firstId, reason: '应打开原来那篇，而不是新建');
    expect(state.selected!.title, '八号');
    expect(
      state.entryRepo.count(),
      2,
      reason: '8 号一篇 + 今天一篇，重复点 8 号不应再加',
    );
    expect(state.calendarMonth, DateTime(month.year, month.month));
  }, skip: skipWidgetTests);

  desktopTestWidgets('标签：编辑器里添加后列表与搜索都能看到', (tester) async {
    await pumpApp(tester);
    await createEntry(tester);

    await tester.tap(find.text('添加标签'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '旅行, 杭州');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    final id = state.selected!.id;
    expect(state.tagsOf(id).toSet(), <String>{'旅行', '杭州'});
    expect(find.text('#旅行'), findsWidgets);
    expect(find.text('#杭州'), findsWidgets);
    expect(find.text('编辑标签'), findsOneWidget);

    // 搜索框输入标签名也能过滤出这一篇
    await tester.enterText(find.byType(TextField).first, '杭州');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(state.entries, hasLength(1));
  }, skip: skipWidgetTests);

  desktopTestWidgets('星图：展示日记与共用附件，点日记星回到编辑器', (tester) async {
    StarMapPage.disableAnimations = true;
    addTearDown(() => StarMapPage.disableAnimations = false);
    final first = state.entryRepo.create(
      deviceId: 'dev',
      date: DateTime(2026, 11, 1),
      title: '第一篇',
    );
    final second = state.entryRepo.create(
      deviceId: 'dev',
      date: DateTime(2026, 11, 2),
      title: '第二篇',
    );
    await state.refresh();
    // 两篇日记索引同一个附件（同 sha）——只写库，不碰磁盘，避免 widget 测试里等真实 IO
    for (final entry in <Entry>[first, second]) {
      state.attachmentRepo.insert(
        entryId: entry.id,
        sha256: 'deadbeef' * 8,
        filename: 'shot.png',
        mime: 'image/png',
        sizeBytes: 4,
      );
    }

    await pumpApp(tester);
    await tester.tap(find.byTooltip('星图'));
    await tester.pumpAndSettle();

    expect(find.text('星图'), findsOneWidget);
    for (final label in <String>['全部', '年', '月', '周']) {
      expect(find.text(label), findsWidgets, reason: '缺少「$label」分组');
    }
    expect(tester.takeException(), isNull);

    // 旧布局仍保留给几何单测；界面已换成星座/星云视图。
    final legacy = buildStarMap(
      entries: state.allEntries,
      attachments: state.allAttachments,
      period: StarPeriod.month,
    );
    expect(legacy.attachments.single.refCount, 2);

    final canvas = find.byKey(const Key('star-map-canvas'));
    final size = tester.getSize(canvas);
    final layout = buildCosmosLayout(
      entries: state.allEntries,
      attachments: state.allAttachments,
      period: StarPeriod.month,
      size: size,
    );
    final star = layout.stars.firstWhere((item) => item.entry != null);

    await tester.tapAt(tester.getTopLeft(canvas) + star.center);
    await tester.pumpAndSettle();

    expect(find.text('星图'), findsNothing, reason: '应已返回主界面');
    expect(state.selected?.id, star.entry!.id);
  }, skip: skipWidgetTests);

  desktopTestWidgets('星图：切换全部/年/月/周不报错', (tester) async {
    StarMapPage.disableAnimations = true;
    addTearDown(() => StarMapPage.disableAnimations = false);
    await state.createEntry(date: DateTime(2026, 11, 1));
    await pumpApp(tester);
    await tester.tap(find.byTooltip('星图'));
    await tester.pumpAndSettle();

    for (final label in <String>['周', '年', '全部']) {
      await tester.tap(find.text(label).first);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: '切到「$label」时异常');
    }
  }, skip: skipWidgetTests);

  desktopTestWidgets('外部文字插入编辑器光标处', (tester) async {
    await pumpApp(tester);
    await createEntry(tester);
    final body = find.byType(EditableText).last;
    await tester.enterText(body, '开头结尾');
    await tester.pumpAndSettle();

    await state.insertIntoEditor('X');
    await tester.pumpAndSettle();

    final widget = tester.widget<EditableText>(find.byType(EditableText).last);
    expect(widget.controller.text, '开头结尾X');
  }, skip: skipWidgetTests);
}

// 1x1 透明 PNG：足够走通「图片附件」的完整链路
final Uint8List _tinyPng = Uint8List.fromList(<int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
]);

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

