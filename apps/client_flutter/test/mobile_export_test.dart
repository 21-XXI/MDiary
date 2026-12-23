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
import 'package:mdiary/data/models.dart';
import 'package:mdiary/features/settings_page.dart';
import 'package:mdiary/state/app_state.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/open.dart';

/// Android 第六步（§11.3）：SAF 导出（经原生 mdiary/files 通道写入所选目录）
/// 与系统分享导出（FileProvider + ACTION_SEND）的状态层与界面测试。
/// 原生通道本身由 mobile_files_test.dart 覆盖；这里用注入的假实现验证导出链路。
void _testWidgetsWithPlatform(
  String description,
  TargetPlatform platform,
  WidgetTesterCallback callback, {
  bool skip = false,
}) {
  testWidgets(description, (tester) async {
    debugDefaultTargetPlatformOverride = platform;
    try {
      await callback(tester);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }, skip: skip);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final dll = _locateSqlite3();
  if (dll != null) {
    open.overrideFor(OperatingSystem.windows, () => DynamicLibrary.open(dll));
  }
  final skip = dll == null;

  late Directory tempDir;
  late AppDatabase db;
  late AppState state;
  late bool safOk;
  late bool importOk;
  late bool shareOk;
  late String? safTitle;
  late String? importTitle;
  late String? importTargetPath;
  late List<MapEntry<String, String>> importPayload;
  late String? safSourcePath;
  late List<String> safFiles;
  late String? sharedPath;
  late String? sharedMime;
  late String? sharedSubject;
  late String? sharedContent;
  late Directory? pickedDirectory;

  Future<Entry> addEntry(
    AppState target,
    DateTime date,
    String title, {
    String body = '',
  }) async {
    final created = await target.createEntry(date: date);
    target.draftChanged(title: title, body: body, immediate: true);
    await target.flushNow();
    return target.entries.firstWhere((entry) => entry.id == created.id);
  }

  Map<String, String> snapshotFiles(String root) {
    final dir = Directory(root);
    if (!dir.existsSync()) return <String, String>{};
    final out = <String, String>{};
    for (final entity in dir.listSync(recursive: true)) {
      if (entity is! File) continue;
      final relative = p.relative(entity.path, from: root);
      final lower = relative.toLowerCase();
      final textLike =
          lower.endsWith('.md') ||
          lower.endsWith('.txt') ||
          lower.endsWith('.json');
      out[relative] = textLike && entity.lengthSync() < 4096
          ? entity.readAsStringSync()
          : '<${entity.lengthSync()} bytes>';
    }
    return out;
  }

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('mdiary_android_export_');
    db = AppDatabase.inMemory();
    final entryRepo = EntryRepository(db);
    final attachmentRepo = AttachmentRepository(db);
    final store = AttachmentStore(Directory('${tempDir.path}/attachments'));
    safOk = true;
    importOk = true;
    shareOk = true;
    safTitle = null;
    importTitle = null;
    importTargetPath = null;
    importPayload = <MapEntry<String, String>>[];
    safSourcePath = null;
    safFiles = <String>[];
    sharedPath = null;
    sharedMime = null;
    sharedSubject = null;
    sharedContent = null;
    pickedDirectory = null;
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
      directoryPicker: (title) async => pickedDirectory?.path,
      safDirectoryExporter: (sourceDir, {title}) async {
        safSourcePath = sourceDir;
        safTitle = title;
        final snapshot = snapshotFiles(sourceDir);
        safFiles = snapshot.keys.toList();
        return safOk;
      },
      safDirectoryImporter: (targetDir, {title}) async {
        importTargetPath = targetDir;
        importTitle = title;
        if (!importOk) return false;
        for (final item in importPayload) {
          final file = File(p.join(targetDir, item.key));
          file.parent.createSync(recursive: true);
          file.writeAsStringSync(item.value);
        }
        return true;
      },
      systemFileSharer: (path, {mimeType, subject}) async {
        sharedPath = path;
        sharedMime = mimeType;
        sharedSubject = subject;
        if (File(path).existsSync()) {
          sharedContent = File(path).readAsStringSync();
        }
        return shareOk;
      },
    );
    await state.bootstrap();
  });

  tearDown(() {
    state.dispose();
    db.dispose();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  group('状态层', () {
    test('exportCurrentToSaf：暂存导出 .md + assets 后交 SAF，结束清理暂存', () async {
      final entry = await addEntry(
        state,
        DateTime(2026, 12, 23),
        'SAF 导出',
        body: '正文内容',
      );
      expect(await state.exportCurrentToSaf(entry), isTrue);
      expect(safTitle, '选择导出位置');
      expect(safSourcePath, isNotNull);
      expect(safFiles.where((name) => name.endsWith('.md')), hasLength(1));
      final mdName = safFiles.firstWhere((name) => name.endsWith('.md'));
      expect(mdName, contains('SAF 导出'));
      expect(
        Directory(safSourcePath!).existsSync(),
        isFalse,
        reason: '暂存目录应清理',
      );

      safOk = false;
      expect(await state.exportCurrentToSaf(entry), isFalse);
      expect(Directory(safSourcePath!).existsSync(), isFalse);
    });

    test('shareCurrentEntry：导出 .md 后调系统分享，传 MIME/标题并清理暂存', () async {
      final entry = await addEntry(
        state,
        DateTime(2026, 12, 23),
        '分享测试',
        body: '分享正文',
      );
      expect(await state.shareCurrentEntry(entry), isTrue);
      expect(sharedPath, endsWith('.md'));
      expect(sharedMime, 'text/markdown');
      expect(sharedSubject, '分享测试');
      expect(sharedContent, contains('分享正文'));
      expect(File(sharedPath!).existsSync(), isFalse, reason: '暂存导出文件应清理');

      final untitled = await addEntry(
        state,
        DateTime(2026, 12, 22),
        ' ',
        body: 'x',
      );
      expect(await state.shareCurrentEntry(untitled), isTrue);
      expect(sharedSubject, 'MDiary 导出');

      shareOk = false;
      expect(await state.shareCurrentEntry(entry), isFalse);
    });

    test('exportEntriesToSaf：多篇一起暂存导出，取消返回 0', () async {
      final first = await addEntry(
        state,
        DateTime(2026, 12, 20),
        '批量甲',
        body: '甲',
      );
      final second = await addEntry(
        state,
        DateTime(2026, 12, 19),
        '批量乙',
        body: '乙',
      );
      expect(await state.exportEntriesToSaf(<Entry>[first, second]), 2);
      expect(safFiles.where((name) => name.endsWith('.md')), hasLength(2));
      expect(Directory(safSourcePath!).existsSync(), isFalse);

      safOk = false;
      expect(await state.exportEntriesToSaf(<Entry>[first, second]), 0);
    });

    test('exportLibrary 移动端：暂存生成 zip 后交 SAF，取消返回 null', () async {
      await addEntry(state, DateTime(2026, 12, 20), '整库导出', body: '正文');
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        final result = await state.exportLibrary();
        expect(result, isNotNull);
        expect(safTitle, '选择整库导出位置');
        expect(safFiles.where((name) => name.endsWith('.zip')), hasLength(1));
        expect(result!.archivePath, endsWith('.zip'));
        expect(Directory(safSourcePath!).existsSync(), isFalse);

        safOk = false;
        expect(await state.exportLibrary(), isNull);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    test('importLibrary 移动端：SAF 暂存目录导入 .md，重复跳过并清理暂存', () async {
      importPayload = <MapEntry<String, String>>[
        MapEntry(
          'inbox/note.md',
          '---\ntitle: SAF 导入甲\ndate: 2026-12-21\n---\n\n导入正文甲',
        ),
        MapEntry(
          '2026/12/20/2026-12-20-日记.md',
          '---\ntitle: SAF 导入乙\ndate: 2026-12-20\n---\n\n导入正文乙',
        ),
      ];
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        final result = await state.importLibrary();
        expect(result, isNotNull);
        expect(importTitle, '选择包含 .md 的目录');
        expect(importTargetPath, contains('.import_staging'));
        expect(Directory(importTargetPath!).existsSync(), isFalse);
        expect(result!.imported, 2);
        expect(result.skipped, 0);
        expect(result.errors, isEmpty);
        expect(state.entries.length, 2);
        expect(
          state.entries.map((entry) => entry.title),
          containsAll(<String>['SAF 导入甲', 'SAF 导入乙']),
        );

        final firstTarget = importTargetPath;
        final again = await state.importLibrary();
        expect(again, isNotNull);
        expect(importTargetPath, isNot(firstTarget), reason: '每次导入用独立暂存目录');
        expect(Directory(importTargetPath!).existsSync(), isFalse);
        expect(again!.imported, 0);
        expect(again.skipped, 2);
        expect(state.entries.length, 2);

        importOk = false;
        final targetBeforeCancel = importTargetPath;
        expect(await state.importLibrary(), isNull);
        expect(importTargetPath, isNot(targetBeforeCancel));
        expect(Directory(importTargetPath!).existsSync(), isFalse);
        expect(state.entries.length, 2);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    test('桌面端导出仍走目录选择，不触发 SAF', () async {
      final entry = await addEntry(
        state,
        DateTime(2026, 12, 20),
        '桌面导出',
        body: '正文',
      );
      pickedDirectory = Directory('${tempDir.path}/desktop_out')..createSync();
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        final path = await state.exportCurrent(entry);
        expect(path, isNotNull);
        expect(path, endsWith('.md'));
        expect(File(path!).existsSync(), isTrue);
        expect(safSourcePath, isNull);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });

  group('移动端界面', () {
    late AppState uiState;

    setUp(() async {
      // 界面测试用独立 state，避免与状态层共用 db 造成干扰。
      final entryRepo = EntryRepository(db);
      final attachmentRepo = AttachmentRepository(db);
      final store = AttachmentStore(
        Directory('${tempDir.path}/ui_attachments'),
      );
      uiState = AppState(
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
        directoryPicker: (title) async => pickedDirectory?.path,
        safDirectoryExporter: (sourceDir, {title}) async {
          safSourcePath = sourceDir;
          safTitle = title;
          safFiles = snapshotFiles(sourceDir).keys.toList();
          return safOk;
        },
        safDirectoryImporter: (targetDir, {title}) async {
          importTargetPath = targetDir;
          importTitle = title;
          if (!importOk) return false;
          for (final item in importPayload) {
            final file = File(p.join(targetDir, item.key));
            file.parent.createSync(recursive: true);
            file.writeAsStringSync(item.value);
          }
          return true;
        },
        systemFileSharer: (path, {mimeType, subject}) async {
          sharedPath = path;
          sharedMime = mimeType;
          sharedSubject = subject;
          if (File(path).existsSync()) {
            sharedContent = File(path).readAsStringSync();
          }
          return shareOk;
        },
      );
      await uiState.bootstrap();
    });

    tearDown(() => uiState.dispose());

    Future<void> pumpAt(WidgetTester tester, Size size) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(MDiaryApp(state: uiState));
      await tester.pumpAndSettle();
    }

    Future<void> tapAsync(WidgetTester tester, Finder finder) async {
      await tester.runAsync(() async {
        await tester.tap(finder);
        await Future<void>.delayed(const Duration(milliseconds: 400));
      });
      await tester.pumpAndSettle();
    }

    _testWidgetsWithPlatform(
      '编辑器：底部栏分享 .md，编辑工具菜单导出走 SAF',
      TargetPlatform.android,
      (tester) async {
        await addEntry(uiState, DateTime(2026, 12, 20), '移动导出', body: '分享正文');
        await pumpAt(tester, const Size(360, 720));
        await tester.tap(find.text('移动导出').first);
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('mobile-share-button')), findsOneWidget);
        await tester.ensureVisible(
          find.byKey(const Key('mobile-share-button')),
        );
        await tester.pumpAndSettle();
        await tapAsync(tester, find.byKey(const Key('mobile-share-button')));
        expect(sharedPath, endsWith('.md'));
        expect(sharedMime, 'text/markdown');
        expect(sharedContent, contains('分享正文'));
        expect(find.text('已调起系统分享'), findsOneWidget);
        // 分享 SnackBar 在 runAsync 的真实 zone 里起计时器，等它自动收起再继续，
        // 避免后续 hideCurrentSnackBar 的退场回调落到测试结束之后。
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(seconds: 4)),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('编辑工具'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('mobile-menu-share')), findsOneWidget);
        expect(find.byKey(const Key('mobile-menu-export')), findsOneWidget);
        // 关掉菜单后直接调用它的 onSelected('export')：菜单项选择会等路由退场动画，
        // 在 runAsync 里不推帧；这里验证菜单分支接到 _export 且导出链路走 SAF。
        await tester.tapAt(const Offset(20, 20));
        await tester.pumpAndSettle();
        final menu = tester.widget<PopupMenuButton<String>>(
          find.descendant(
            of: find.byKey(const Key('editor-toolbar')),
            matching: find.byWidgetPredicate(
              (w) => w is PopupMenuButton<String>,
            ),
          ),
        );
        await tester.runAsync(() async {
          menu.onSelected?.call('export');
          await Future<void>.delayed(const Duration(milliseconds: 500));
        });
        await tester.pumpAndSettle();
        expect(safTitle, '选择导出位置');
        expect(safFiles.where((name) => name.endsWith('.md')), hasLength(1));
        expect(find.text('已导出到所选目录'), findsOneWidget);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(seconds: 4)),
        );
        await tester.pumpAndSettle();
      },
      skip: skip,
    );

    _testWidgetsWithPlatform('批量导出：多选后走 SAF 并清空选择', TargetPlatform.android, (
      tester,
    ) async {
      await addEntry(uiState, DateTime(2026, 12, 20), '批量甲', body: '甲');
      await addEntry(uiState, DateTime(2026, 12, 19), '批量乙', body: '乙');
      await pumpAt(tester, const Size(360, 720));

      await tester.longPress(find.text('批量甲').first);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('entry-selection-bar')), findsOneWidget);
      await tester.tap(find.byKey(const Key('batch-select-all')));
      await tester.pumpAndSettle();
      await tapAsync(tester, find.byKey(const Key('batch-export')));

      expect(safTitle, '选择导出位置');
      expect(safFiles.where((name) => name.endsWith('.md')), hasLength(2));
      expect(find.byKey(const Key('entry-selection-bar')), findsNothing);
      expect(find.textContaining('已导出 2 篇到所选目录'), findsOneWidget);
    }, skip: skip);

    _testWidgetsWithPlatform(
      '设置页：移动端恢复从目录导入（走 SAF）、整库导出走 SAF 并提示所选目录',
      TargetPlatform.android,
      (tester) async {
        await addEntry(uiState, DateTime(2026, 12, 20), '设置导出', body: '正文');
        importPayload = <MapEntry<String, String>>[
          MapEntry(
            'inbox/note.md',
            '---\ntitle: 设置导入\ndate: 2026-12-19\n---\n\n导入正文',
          ),
        ];
        await pumpAt(tester, const Size(360, 720));
        await tester.tap(find.byTooltip('设置'));
        await tester.pumpAndSettle();
        expect(find.byType(SettingsPage), findsOneWidget);

        final scrollable = find
            .descendant(
              of: find.byType(SettingsPage),
              matching: find.byType(Scrollable),
            )
            .first;
        await tester.scrollUntilVisible(
          find.text('从目录导入 .md'),
          200,
          scrollable: scrollable,
        );
        await tester.pumpAndSettle();
        await tapAsync(tester, find.text('从目录导入 .md'));
        expect(importTitle, '选择包含 .md 的目录');
        expect(importTargetPath, contains('.import_staging'));
        expect(Directory(importTargetPath!).existsSync(), isFalse);
        expect(find.text('导入 1 篇，跳过重复 0 篇'), findsOneWidget);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(seconds: 4)),
        );
        await tester.pumpAndSettle();

        await tester.ensureVisible(find.text('整库导出'));
        await tester.pumpAndSettle();
        await tapAsync(tester, find.text('整库导出'));
        await tester.runAsync(() async {
          for (var i = 0; i < 60 && safTitle == null; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 50));
          }
        });
        await tester.pumpAndSettle();
        expect(safTitle, '选择整库导出位置');
        expect(safFiles.where((name) => name.endsWith('.zip')), hasLength(1));
        expect(find.textContaining('到 所选目录'), findsOneWidget);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(seconds: 4)),
        );
        await tester.pumpAndSettle();
      },
      skip: skip,
    );
  });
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
