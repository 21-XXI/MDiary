@TestOn('windows')
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/app.dart';
import 'package:mdiary/core/system_open.dart';
import 'package:mdiary/data/attachment_repository.dart';
import 'package:mdiary/data/attachment_store.dart';
import 'package:mdiary/data/database.dart';
import 'package:mdiary/data/entry_repository.dart';
import 'package:mdiary/data/markdown_io.dart';
import 'package:mdiary/data/meta_repository.dart';
import 'package:mdiary/data/models.dart';
import 'package:mdiary/data/tag_repository.dart';
import 'package:mdiary/state/app_state.dart';
import 'package:mdiary/ui/md_fix/md_links.dart';
import 'package:mdiary/ui/md_fix/md_view_plus.dart';
import 'package:path/path.dart' as p;

/// 组测试里不用 pumpAndSettle：编辑区光标闪烁会持续排帧，
/// 用固定步长的 pump 推进动画即可。
Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pump(const Duration(milliseconds: 350));
}

/// 2026-12-17：附件组（复用标签）——存储往返、反链排除、[[组:名]] 选文件打开。
void main() {
  test('附件组存储往返：setTags 去重去空白，清空恢复未分组', () {
    final db = AppDatabase.inMemory();
    addTearDown(db.dispose);
    final entries = EntryRepository(db);
    final attachments = AttachmentRepository(db);
    final entry = entries.create(
      deviceId: 'test',
      date: DateTime(2026, 12, 17),
      title: '组测试',
      body: '',
    );
    final a = attachments.insert(
      entryId: entry.id,
      sha256: 'e' * 64,
      filename: '教材.pdf',
      mime: 'application/pdf',
      sizeBytes: 4,
    );
    expect(attachments.listByEntry(entry.id).single.tags, isEmpty);

    attachments.setTags(id: a.id, tags: <String>['教材', ' 教材 ', '参考', '']);
    final loaded = attachments.listByEntry(entry.id).single;
    expect(loaded.tags, <String>['教材', '参考']);

    attachments.setTags(id: a.id, tags: const <String>[]);
    expect(attachments.listByEntry(entry.id).single.tags, isEmpty);
  });

  test('组引用不入库级链接/反链索引', () {
    final refs = extractMdLinks('资料见 [[组:教材]]，另见 [[学习笔记]]');
    expect(refs.map((r) => r.target), <String>['学习笔记']);
  });

  testWidgets('[[组:名]] 点击弹列表：文件交系统打开，子笔记就地编辑', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final opened = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemOpen.channel, (call) async {
          opened.add('${call.arguments}');
          return true;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemOpen.channel, null),
    );

    final sandbox = Directory.systemTemp.createTempSync('mdiary_group_');
    addTearDown(() {
      if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
    });
    final db = AppDatabase.inMemory();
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
      tagRepository: TagRepository(db),
      store: store,
      markdownIo: MarkdownIo(
        entries: entries,
        attachments: attachments,
        store: store,
        tags: TagRepository(db),
      ),
      filePicker: () async => null,
      directoryPicker: (title) async => null,
      dataRootPath: sandbox.path,
    );
    // 真实 IO（落附件字节/读库）必须在 runAsync 里，fake-async 区里不会完成。
    late AttachedFile file;
    late Attachment note;
    late Entry entry;
    await tester.runAsync(() async {
      await state.bootstrap();
      entry = entries.create(
        deviceId: 'test',
        date: DateTime(2026, 12, 17),
        title: '组测试',
        body: '资料见 [[组:教材]]',
      );
      file = await state.attachBytes(
        entry,
        Uint8List.fromList(<int>[0x25, 0x50, 0x44, 0x46]),
        '教材.pdf',
      );
      note = await state.saveMarkdownNote(
        entry,
        filename: '讲义.md',
        text: '# 讲义\n内容',
      );
      state.setAttachmentTags(file.attachment, <String>['教材']);
      state.setAttachmentTags(note, <String>['教材']);
      await state.refresh();
      await state.select(entries.findById(entry.id));
    });
    addTearDown(state.dispose);
    addTearDown(db.dispose);

    await tester.pumpWidget(MDiaryApp(state: state));
    await settle(tester);
    await tester.tap(find.text('渲染'));
    await settle(tester);

    // 组卡片在预览里；点击弹选择列表。
    final chip = find.descendant(
      of: find.byType(MarkdownViewPlus),
      matching: find.text('教材'),
    );
    expect(chip, findsOneWidget);
    await tester.tap(chip);
    await settle(tester);
    expect(find.text('附件组 · 教材'), findsOneWidget);
    final dialog = find.byType(AlertDialog);
    final fileTile = find.descendant(of: dialog, matching: find.text('教材.pdf'));
    final noteTile = find.descendant(of: dialog, matching: find.text('讲义.md'));
    expect(fileTile, findsOneWidget);
    expect(noteTile, findsOneWidget);

    // 选文件：走系统打开（mock 通道记录路径）。
    await tester.tap(fileTile);
    await settle(tester);
    expect(opened, hasLength(1));
    expect(opened.single, contains(file.attachment.sha256));

    // 选子笔记：就地编辑，不弹系统程序。
    await tester.tap(chip);
    await settle(tester);
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('讲义.md'),
      ),
    );
    await settle(tester);
    expect(opened, hasLength(1), reason: '子笔记不应交系统打开');
    expect(find.textContaining('讲义'), findsWidgets);
  });
}
