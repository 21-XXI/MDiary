@TestOn('windows')
library;

import 'dart:ffi' hide Size;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/core/formatters.dart';
import 'package:mdiary/core/theme.dart';
import 'package:mdiary/data/attachment_repository.dart';
import 'package:mdiary/data/attachment_store.dart';
import 'package:mdiary/data/database.dart';
import 'package:mdiary/data/entry_repository.dart';
import 'package:mdiary/data/markdown_io.dart';
import 'package:mdiary/data/meta_repository.dart';
import 'package:mdiary/features/entry_editor_page.dart';
import 'package:mdiary/state/app_state.dart';
import 'package:mdiary/ui/markdown_editor.dart';
import 'package:sqlite3/open.dart';

/// 长文渲染的回归保护：
/// 1. 行号栏只给可视区建 Widget（不随总行数增长）；
/// 2. 相同样式的相邻行合并成一个 span（不随总行数线性膨胀）；
/// 3. 页脚字数随输入实时变化；
/// 4. 高亮没有被合并掉（标题仍是强调色）。
void main() {
  final dll = _locateSqlite3();
  if (dll != null) {
    open.overrideFor(OperatingSystem.windows, () => DynamicLibrary.open(dll));
  }
  final skip = dll == null;

  late Directory temp;
  late AppState state;

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('mdiary_longdoc_');
    final db = AppDatabase.inMemory();
    final entryRepo = EntryRepository(db);
    final attachmentRepo = AttachmentRepository(db);
    final store = AttachmentStore(
      Directory('${temp.path}/attachments'),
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
      dataRootPath: temp.path,
      filePicker: () async => null,
      directoryPicker: (title) async => null,
    );
    await state.bootstrap();
  });

  tearDown(() {
    state.dispose();
    state.db.dispose();
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  Future<void> openEntry(WidgetTester tester, String body) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final entry = await state.createEntry();
    state.draftChanged(title: '长文', body: body);
    await state.flushNow();
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: EntryEditorPage(
            state: state,
            entry: state.entryRepo.findById(entry.id)!,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('行号栏只渲染可视区', (tester) async {
    final body = List<String>.generate(
      3000,
      (i) => '第${i + 1}行：正文内容。',
    ).join('\n');
    await openEntry(tester, body);

    final gutterNumbers = find.byWidgetPredicate(
      (widget) =>
          widget.key is ValueKey<String> &&
          (widget.key! as ValueKey<String>).value.startsWith('gutter-'),
    );
    // 800 高、每行约 24px：可视区约 34 行，加 120px 缓冲也不会超过 100。
    expect(gutterNumbers.evaluate().length, lessThan(100));
    expect(find.text('1'), findsWidgets);
    expect(find.text('3000'), findsNothing);
  }, skip: skip);

  testWidgets('页脚字数随输入实时更新', (tester) async {
    await openEntry(tester, '第一行。');
    final typed = '第一行。新增一段文字';
    await tester.enterText(find.byKey(const Key('editor-body')), typed);
    await tester.pump();

    final expected = countCharacters(typed);
    expect(find.textContaining('$expected 字'), findsOneWidget);
    // 收掉自动保存的防抖定时器，避免测试结束时报 pending timer。
    await state.flushNow();
    await tester.pump();
  }, skip: skip);

  testWidgets('相邻同样式行合并为一个 span', (tester) async {
    late MarkdownEditingController controller;
    var spans = <InlineSpan>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Builder(
          builder: (context) {
            controller = MarkdownEditingController(
              text: List<String>.generate(500, (i) => '第$i行纯正文').join('\n'),
            );
            spans = controller
                .buildTextSpan(
                  context: context,
                  style: const TextStyle(fontSize: 15),
                  withComposing: false,
                )
                .children!;
            return const SizedBox();
          },
        ),
      ),
    );
    expect(spans.length, 1, reason: '整篇纯正文应合成一段');
    expect((spans.single as TextSpan).text, contains('第499行纯正文'));
    controller.dispose();
  }, skip: skip);

  testWidgets('标题仍被单独着色', (tester) async {
    late MarkdownEditingController controller;
    late Color heading;
    late List<InlineSpan> spans;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Builder(
          builder: (context) {
            final scheme = Theme.of(context).colorScheme;
            heading = scheme.primary;
            controller = MarkdownEditingController(text: '# 标题\n正文一行');
            spans = controller
                .buildTextSpan(
                  context: context,
                  style: const TextStyle(fontSize: 15),
                  withComposing: false,
                )
                .children!;
            return const SizedBox();
          },
        ),
      ),
    );
    final styles = spans
        .whereType<TextSpan>()
        .map((span) => span.style?.color)
        .toList();
    expect(styles, contains(heading));
    expect(spans.whereType<TextSpan>().length, greaterThan(1));
    controller.dispose();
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
