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
import 'package:mdiary/ui/month_calendar.dart';
import 'package:mdiary/ui/responsive.dart';
import 'package:sqlite3/open.dart';

/// 响应式三档断点（§11.2）：<600 单栏、600–840 两栏、>840 三栏。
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

  group('布局宽度判定（纯函数）', () {
    test('三档边界：599 紧凑 / 600–840 中等 / 841 以上扩展', () {
      expect(layoutWidthFor(0), LayoutWidth.compact);
      expect(layoutWidthFor(360), LayoutWidth.compact);
      expect(layoutWidthFor(599.9), LayoutWidth.compact);
      expect(layoutWidthFor(600), LayoutWidth.medium);
      expect(layoutWidthFor(720), LayoutWidth.medium);
      expect(layoutWidthFor(840), LayoutWidth.medium);
      expect(layoutWidthFor(840.1), LayoutWidth.expanded);
      expect(layoutWidthFor(1280), LayoutWidth.expanded);
    });

    test('中等档列表列宽夹在 240–320', () {
      expect(mediumListPaneWidth(600), 240);
      expect(mediumListPaneWidth(700), closeTo(266, 0.01));
      expect(mediumListPaneWidth(840), closeTo(319.2, 0.01));
      expect(mediumListPaneWidth(1280), 320);
    });
  });

  late Directory tempDir;
  late AppDatabase db;
  late AppState state;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('mdiary_responsive_');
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

  desktopTestWidgets('紧凑（360x720）：单栏列表 ↔ 编辑器整页切换，日历收抽屉', (tester) async {
    await pumpAt(tester, const Size(360, 720));

    // 初始只显示列表页
    expect(find.byKey(const Key('compact-list-pane')), findsOneWidget);
    expect(find.byKey(const Key('compact-editor-pane')), findsNothing);
    expect(find.byKey(const Key('left-pane')), findsNothing);
    expect(find.byTooltip('展开 Agent 栏'), findsNothing);
    expect(tester.takeException(), isNull);

    // 抽屉：月历 + 三级导航，360 宽下不溢出
    await tester.tap(find.byTooltip('日历与三级导航'));
    await tester.pumpAndSettle();
    expect(find.text('日历与三级导航'), findsOneWidget);
    expect(find.byType(MonthCalendar), findsOneWidget);
    expect(find.byType(LevelTree), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();

    // 新建 → 切到编辑器整页
    await tester.tap(find.widgetWithText(FilledButton, '新建日记').first);
    await tester.pumpAndSettle();
    expect(state.selected, isNotNull);
    expect(find.byKey(const Key('compact-editor-pane')), findsOneWidget);
    expect(find.byKey(const Key('compact-list-pane')), findsNothing);
    expect(find.byKey(const Key('editor-back-to-list')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.enterText(find.byKey(const Key('editor-title')), '紧凑测试');
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pumpAndSettle();

    // 返回列表
    await tester.tap(find.byKey(const Key('editor-back-to-list')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('compact-list-pane')), findsOneWidget);
    expect(find.byKey(const Key('compact-editor-pane')), findsNothing);

    // 从列表点条目重新进编辑器
    await tester.tap(find.text('紧凑测试').first);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('compact-editor-pane')), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 系统返回键（Android）：先回列表，不退出页面
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('compact-list-pane')), findsOneWidget);
    expect(find.byKey(const Key('compact-editor-pane')), findsNothing);
  }, skip: skip);

  desktopTestWidgets('中等（800x700）：列表 + 编辑器两栏，无 Agent 栏，抽屉收导航', (tester) async {
    await pumpAt(tester, const Size(800, 700));

    expect(find.byKey(const Key('medium-list-pane')), findsOneWidget);
    expect(find.byKey(const Key('left-pane')), findsNothing);
    expect(find.byKey(const Key('compact-list-pane')), findsNothing);
    expect(find.byTooltip('展开 Agent 栏'), findsNothing);
    // 未选中时右栏给空态
    expect(find.text('选择一篇日记，或新建'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.widgetWithText(FilledButton, '新建日记').first);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('editor-title')), findsOneWidget);
    expect(find.byKey(const Key('editor-back-to-list')), findsNothing);
    expect(find.byKey(const Key('medium-list-pane')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byTooltip('日历与三级导航'));
    await tester.pumpAndSettle();
    expect(find.text('日历与三级导航'), findsOneWidget);
    expect(find.byType(MonthCalendar), findsOneWidget);
    expect(find.byType(LevelTree), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, skip: skip);

  desktopTestWidgets('扩展（1280x820）：保持桌面三栏与 Agent 入口', (tester) async {
    await pumpAt(tester, const Size(1280, 820));

    expect(find.byKey(const Key('left-pane')), findsOneWidget);
    expect(find.byKey(const Key('medium-list-pane')), findsNothing);
    expect(find.byKey(const Key('compact-list-pane')), findsNothing);
    expect(find.byTooltip('日历与三级导航'), findsNothing);
    expect(find.byTooltip('展开 Agent 栏'), findsOneWidget);
    expect(tester.takeException(), isNull);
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
