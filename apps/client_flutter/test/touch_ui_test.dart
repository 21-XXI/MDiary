@TestOn('windows')
library;

import 'dart:ffi' hide Size;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/app.dart';
import 'package:mdiary/core/camera_capture.dart';
import 'package:mdiary/core/mobile_files.dart';
import 'package:mdiary/core/share_receiver.dart';
import 'package:mdiary/data/attachment_repository.dart';
import 'package:mdiary/data/attachment_store.dart';
import 'package:mdiary/data/database.dart';
import 'package:mdiary/data/entry_repository.dart';
import 'package:mdiary/data/markdown_io.dart';
import 'package:mdiary/data/models.dart';
import 'package:mdiary/data/meta_repository.dart';
import 'package:mdiary/features/settings_page.dart';
import 'package:mdiary/state/app_state.dart';
import 'package:mdiary/ui/widgets.dart';
import 'package:sqlite3/open.dart';

/// 触屏首发四项（§11.4）的状态层与界面测试：
/// 分享接收 / 拍照直入今日 / 列表手势与多选批量 / 生物识别与密码应用锁。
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
  final dll = _locateSqlite3();
  if (dll != null) {
    open.overrideFor(OperatingSystem.windows, () => DynamicLibrary.open(dll));
  }
  final skip = dll == null;

  late Directory tempDir;
  late AppDatabase db;
  late AppState state;
  late String? nextDirectory;
  late int photoCounter;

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

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('mdiary_touch_');
    db = AppDatabase.inMemory();
    final entryRepo = EntryRepository(db);
    final attachmentRepo = AttachmentRepository(db);
    final store = AttachmentStore(Directory('${tempDir.path}/attachments'));
    nextDirectory = null;
    photoCounter = 0;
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
      directoryPicker: (title) async => nextDirectory,
      cameraCapture: () async {
        photoCounter++;
        return CapturedImage(
          name: 'IMG_$photoCounter.PNG',
          bytes: Uint8List.fromList(<int>[137, 80, 78, 71, 13, 10, 26, 10]),
        );
      },
    );
    await state.bootstrap();
  });

  tearDown(() {
    state.dispose();
    db.dispose();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(MobileShareChannel.channel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(MobileFilesChannel.channel, null);
    MobileShareChannel.stopListening();
  });

  Future<void> pumpAt(
    WidgetTester tester,
    Size size, {
    AppState? target,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MDiaryApp(state: target ?? state));
    await tester.pumpAndSettle();
  }

  // 触发真实文件 I/O（附件落盘 / 导出写盘）的点击必须在 runAsync 里等它完成，
  // 否则 FakeAsync 的帧泵不会推进磁盘 Future，回调看着像没执行。
  Future<void> tapAsync(WidgetTester tester, Finder finder) async {
    await tester.runAsync(() async {
      await tester.tap(finder);
      await Future<void>.delayed(const Duration(milliseconds: 400));
    });
    await tester.pumpAndSettle();
  }

  group('状态层', () {
    test('capturePhoto：按时间命名、保留扩展名并入库附件', () async {
      final entry = await state.ensureDailyEntry();
      final attached = await state.capturePhoto(entry);
      expect(attached, isNotNull);
      final name = attached!.attachment.filename;
      expect(name, startsWith('照片-'));
      expect(name, endsWith('.png'));
      expect(RegExp(r'^照片-\d{8}-\d{6}\.png$').hasMatch(name), isTrue);
      expect(state.attachmentCountOf(entry.id), 1);
    });

    test('importSharedContent：文本 + 文件追加到今天的日记，空内容返回 0', () async {
      final sharedFile = File('${tempDir.path}/shared.txt')
        ..writeAsStringSync('来自别的 App 的文件');
      final count = await state.importSharedContent(
        SharedContent(
          text: '  分享来的文字  ',
          paths: <String>[sharedFile.path, '${tempDir.path}/不存在.txt'],
        ),
      );
      expect(count, 2);
      final today = state.entries.firstWhere((e) => !e.isDeleted);
      expect(today.bodyMd, contains('分享来的文字'));
      expect(today.bodyMd, contains('shared.txt'));
      expect(today.bodyMd, contains('assets/'));
      expect(state.attachmentCountOf(today.id), 1);

      expect(await state.importSharedContent(const SharedContent()), 0);
      expect(
        await state.importSharedContent(
          SharedContent(paths: <String>['${tempDir.path}/不存在.txt']),
        ),
        0,
      );
    });

    test('exportEntriesToDirectory：按篇导出 Markdown 到指定目录', () async {
      final first = await addEntry(
        state,
        DateTime(2026, 12, 20),
        '导出甲',
        body: '正文甲',
      );
      final second = await addEntry(
        state,
        DateTime(2026, 12, 19),
        '导出乙',
        body: '正文乙',
      );
      final out = Directory('${tempDir.path}/export_out')..createSync();
      final count = await state.exportEntriesToDirectory(<Entry>[
        first,
        second,
      ], out.path);
      expect(count, 2);
      final files = out
          .listSync()
          .whereType<File>()
          .where((file) => file.path.endsWith('.md'))
          .toList();
      expect(files, hasLength(2));
    });

    test('应用锁：密码加盐校验、生物识别启用与关闭', () async {
      var biometricOk = false;
      final lockedState = AppState(
        db: db,
        entryRepo: EntryRepository(db),
        attachmentRepo: AttachmentRepository(db),
        metaRepo: MetaRepository(db),
        store: AttachmentStore(Directory('${tempDir.path}/attachments2')),
        markdownIo: MarkdownIo(
          entries: EntryRepository(db),
          attachments: AttachmentRepository(db),
          store: AttachmentStore(Directory('${tempDir.path}/attachments2')),
        ),
        dataRootPath: tempDir.path,
        filePicker: () async => null,
        directoryPicker: (title) async => null,
        biometricCheck: () async => biometricOk,
        biometricAvailable: () async => true,
      );
      await lockedState.bootstrap();
      addTearDown(lockedState.dispose);

      expect(lockedState.appLockEnabled, isFalse);
      lockedState.enablePasswordAppLock('2468');
      expect(lockedState.appLockEnabled, isTrue);
      expect(lockedState.appLockPasswordSet, isTrue);
      expect(lockedState.verifyAppLockPassword('2468'), isTrue);
      expect(lockedState.verifyAppLockPassword('0000'), isFalse);

      lockedState.disableAppLock();
      expect(lockedState.appLockEnabled, isFalse);
      expect(lockedState.appLockPasswordSet, isFalse);

      expect(await lockedState.appLockBiometricAvailable(), isTrue);
      expect(await lockedState.authenticateAppLockBiometric(), isFalse);
      biometricOk = true;
      expect(await lockedState.authenticateAppLockBiometric(), isTrue);
      lockedState.enableBiometricAppLock();
      expect(lockedState.appLockEnabled, isTrue);
      expect(lockedState.appLockPasswordSet, isFalse);
      lockedState.disableAppLock();
      expect(lockedState.appLockEnabled, isFalse);
    });
  });

  group('应用锁界面', () {
    _testWidgetsWithPlatform('桌面端密码门锁：错误密码提示，正确密码放行', TargetPlatform.windows, (
      tester,
    ) async {
      state.enablePasswordAppLock('2468');
      await pumpAt(tester, const Size(1280, 820));
      expect(find.byKey(const Key('app-lock-screen')), findsOneWidget);
      expect(find.text('MDiary 已锁定'), findsOneWidget);

      await tester.enterText(
        find.byKey(const Key('app-lock-password')),
        '0000',
      );
      await tester.tap(find.byKey(const Key('app-lock-unlock')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('app-lock-error')), findsOneWidget);
      expect(find.byKey(const Key('app-lock-screen')), findsOneWidget);

      await tester.enterText(
        find.byKey(const Key('app-lock-password')),
        '2468',
      );
      await tester.tap(find.byKey(const Key('app-lock-unlock')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('app-lock-screen')), findsNothing);
      expect(find.byKey(const Key('left-pane')), findsOneWidget);
    }, skip: skip);

    _testWidgetsWithPlatform(
      '移动端生物识别门锁：失败留锁并提示，重试成功放行',
      TargetPlatform.android,
      (tester) async {
        var allow = false;
        final mobileState = AppState(
          db: db,
          entryRepo: EntryRepository(db),
          attachmentRepo: AttachmentRepository(db),
          metaRepo: MetaRepository(db),
          store: AttachmentStore(Directory('${tempDir.path}/attachments3')),
          markdownIo: MarkdownIo(
            entries: EntryRepository(db),
            attachments: AttachmentRepository(db),
            store: AttachmentStore(Directory('${tempDir.path}/attachments3')),
          ),
          dataRootPath: tempDir.path,
          filePicker: () async => null,
          directoryPicker: (title) async => null,
          biometricCheck: () async => allow,
          biometricAvailable: () async => true,
        );
        await mobileState.bootstrap();
        addTearDown(mobileState.dispose);
        mobileState.enableBiometricAppLock();

        await pumpAt(tester, const Size(360, 720), target: mobileState);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('app-lock-screen')), findsOneWidget);
        expect(find.byKey(const Key('app-lock-biometric')), findsOneWidget);
        expect(find.byKey(const Key('app-lock-error')), findsOneWidget);

        allow = true;
        await tester.tap(find.byKey(const Key('app-lock-biometric')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('app-lock-screen')), findsNothing);
        expect(find.byKey(const Key('compact-list-pane')), findsOneWidget);
      },
      skip: skip,
    );

    _testWidgetsWithPlatform('桌面端设置页：开启应用锁需两次输入一致密码', TargetPlatform.windows, (
      tester,
    ) async {
      await pumpAt(tester, const Size(1280, 820));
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
        find.byKey(const Key('app-lock-switch')),
        200,
        scrollable: settingsScrollable,
      );
      await tester.ensureVisible(find.byKey(const Key('app-lock-switch')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('app-lock-switch')));
      await tester.pumpAndSettle();

      expect(find.text('设置应用锁密码'), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('app-lock-password-input')),
        '1357',
      );
      await tester.enterText(
        find.byKey(const Key('app-lock-password-confirm')),
        '1357',
      );
      await tester.tap(find.byKey(const Key('app-lock-password-save')));
      await tester.pumpAndSettle();
      expect(state.appLockEnabled, isTrue);
      expect(state.verifyAppLockPassword('1357'), isTrue);
    }, skip: skip);
  });

  group('移动端触屏交互', () {
    Finder tileOf(String title) => find.ancestor(
      of: find.text(title),
      matching: find.byType(EntryListTile),
    );

    _testWidgetsWithPlatform(
      '编辑器底部栏：移动端隐藏桌面大图标，附件菜单可拍照直入',
      TargetPlatform.android,
      (tester) async {
        final entry = await addEntry(
          state,
          DateTime(2026, 12, 20),
          '触屏日记',
          body: '正文',
        );
        await pumpAt(tester, const Size(360, 720));
        expect(find.byKey(const Key('compact-list-pane')), findsOneWidget);
        await tester.tap(find.text('触屏日记').first);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('compact-editor-pane')), findsOneWidget);
        expect(find.byKey(const Key('editor-mobile-toolbar')), findsOneWidget);
        expect(find.byTooltip('添加子 md 文件'), findsNothing);
        expect(find.byTooltip('粘贴截图（Ctrl+Shift+V）'), findsNothing);

        await tester.tap(find.byKey(const Key('mobile-attach-menu')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('mobile-attach-file')), findsOneWidget);
        expect(find.byKey(const Key('mobile-attach-camera')), findsOneWidget);
        // 关掉菜单，改用底部栏直接的拍照按钮（真实 I/O 要在 runAsync 内触发）
        await tester.tapAt(const Offset(20, 20));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('mobile-attach-camera')), findsNothing);
        expect(find.byKey(const Key('mobile-camera-button')), findsOneWidget);
        await tapAsync(tester, find.byKey(const Key('mobile-camera-button')));
        await tester.runAsync(() async {
          await tester.pump(const Duration(milliseconds: 900));
          await Future<void>.delayed(const Duration(milliseconds: 300));
        });
        await tester.pumpAndSettle();

        expect(photoCounter, 1, reason: '相机回调应被调用一次');
        expect(state.attachmentCountOf(entry.id), 1);
        final bodyField = tester.widget<TextField>(
          find.byKey(const Key('editor-body')),
        );
        expect(bodyField.controller!.text, contains('照片-'));
        expect(bodyField.controller!.text, contains('assets/'));
      },
      skip: skip,
    );

    _testWidgetsWithPlatform('列表手势：右滑置顶，左滑移入回收站', TargetPlatform.android, (
      tester,
    ) async {
      final entry = await addEntry(
        state,
        DateTime(2026, 12, 20),
        '手势日记',
        body: '正文',
      );
      await pumpAt(tester, const Size(360, 720));
      expect(tileOf('手势日记'), findsOneWidget);

      await tester.drag(tileOf('手势日记'), const Offset(420, 0));
      await tester.pumpAndSettle();
      expect(state.entries.firstWhere((e) => e.id == entry.id).pinned, isTrue);
      expect(tileOf('手势日记'), findsOneWidget);

      await tester.drag(tileOf('手势日记'), const Offset(-420, 0));
      await tester.pumpAndSettle();
      expect(
        state.entries.where((e) => e.id == entry.id && !e.isDeleted),
        isEmpty,
      );
      expect(tileOf('手势日记'), findsNothing);
    }, skip: skip);

    _testWidgetsWithPlatform(
      '列表长按多选：全选批量打标签与批量导出，返回键退出多选',
      TargetPlatform.android,
      (tester) async {
        final first = await addEntry(state, DateTime(2026, 12, 20), '多选甲');
        final second = await addEntry(state, DateTime(2026, 12, 19), '多选乙');
        // 第六步起移动端批量导出走 SAF 通道（mdiary/files），用 mock 捕获原生收到的暂存目录。
        var safExported = <File>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(MobileFilesChannel.channel, (call) async {
              if (call.method == 'exportDirectory') {
                final args = call.arguments as Map<Object?, Object?>;
                final source = args['sourceDir'] as String;
                safExported = Directory(source)
                    .listSync(recursive: true)
                    .whereType<File>()
                    .where((file) => file.path.endsWith('.md'))
                    .toList();
                return true;
              }
              return null;
            });
        await pumpAt(tester, const Size(360, 720));

        await tester.longPress(tileOf('多选甲'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('entry-selection-bar')), findsOneWidget);
        expect(find.text('已选 1 项'), findsOneWidget);

        await tester.tap(find.byKey(const Key('batch-select-all')));
        await tester.pumpAndSettle();
        expect(find.text('已选 2 项'), findsOneWidget);

        await tester.tap(find.byKey(const Key('batch-tag')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('batch-tag-input')),
          '旅行，杭州',
        );
        await tester.tap(find.byKey(const Key('batch-tag-confirm')));
        await tester.pumpAndSettle();
        expect(state.tagsOf(first.id), containsAll(<String>['旅行', '杭州']));
        expect(state.tagsOf(second.id), containsAll(<String>['旅行', '杭州']));
        expect(find.byKey(const Key('entry-selection-bar')), findsNothing);

        await tester.longPress(tileOf('多选甲'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('entry-selection-bar')), findsOneWidget);
        // 系统返回键：先退出多选，不退出应用
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('entry-selection-bar')), findsNothing);
        expect(find.byKey(const Key('compact-list-pane')), findsOneWidget);

        await tester.longPress(tileOf('多选甲'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('batch-select-all')));
        await tester.pumpAndSettle();
        await tapAsync(tester, find.byKey(const Key('batch-export')));
        expect(safExported.length, greaterThanOrEqualTo(2));
        expect(find.byKey(const Key('entry-selection-bar')), findsNothing);
        expect(find.textContaining('已导出 2 篇到所选目录'), findsOneWidget);
      },
      skip: skip,
    );

    _testWidgetsWithPlatform(
      '分享接收：冷启动取 initial，热启动收 onShare 并追加今天日记',
      TargetPlatform.android,
      (tester) async {
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(MobileShareChannel.channel, (
          call,
        ) async {
          if (call.method == 'getInitialShare') {
            return <String, Object?>{'text': '冷启动分享'};
          }
          return null;
        });

        await pumpAt(tester, const Size(360, 720));
        await tester.pumpAndSettle();
        expect(
          state.entries.any((entry) => entry.bodyMd.contains('冷启动分享')),
          isTrue,
        );

        final codec = const StandardMethodCodec();
        await messenger.handlePlatformMessage(
          MobileShareChannel.channel.name,
          codec.encodeMethodCall(
            const MethodCall('onShare', <String, Object?>{'text': '热启动分享'}),
          ),
          (_) {},
        );
        await tester.pumpAndSettle();
        expect(
          state.entries.any((entry) => entry.bodyMd.contains('热启动分享')),
          isTrue,
        );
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
