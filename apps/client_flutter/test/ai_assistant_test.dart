@TestOn('windows')
library;

import 'dart:convert';
import 'dart:ffi' hide Size;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/data/attachment_repository.dart';
import 'package:mdiary/data/attachment_store.dart';
import 'package:mdiary/data/database.dart';
import 'package:mdiary/data/entry_repository.dart';
import 'package:mdiary/data/markdown_io.dart';
import 'package:mdiary/data/meta_repository.dart';
import 'package:mdiary/features/assistant/assistant_store.dart';
import 'package:mdiary/rag/agent_loop.dart';
import 'package:mdiary/rag/agent_run.dart';
import 'package:mdiary/features/home_page.dart';
import 'package:mdiary/state/app_scope.dart';
import 'package:mdiary/state/app_state.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/open.dart';

/// A1：助手会话存储/迁移/抽屉开关/旧导航删除。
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

  late Directory sandbox;

  setUp(() {
    sandbox = Directory.systemTemp.createTempSync('mdiary_assistant_');
  });

  tearDown(() {
    if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
  });

  test('会话索引/消息往返/200 条截断', () {
    final store = AssistantStore(sandbox.path);
    final a = store.createSession(title: '甲');
    final b = store.createSession(title: '乙');
    final sessions = store.loadSessions();
    expect(sessions.first.id, b.id, reason: '按更新时间倒序');
    store.append(a.id, AssistantMessage(role: 'user', text: '你好'));
    store.append(
      a.id,
      AssistantMessage(
        role: 'card',
        card: <String, Object?>{'type': 'settings'},
      ),
    );
    final messages = store.loadMessages(a.id);
    expect(messages.length, 2);
    expect(messages[1].card?['type'], 'settings');

    final many = <AssistantMessage>[
      for (var i = 0; i < 250; i++) AssistantMessage(role: 'user', text: '$i'),
    ];
    store.replaceAll(a.id, many);
    final trimmed = store.loadMessages(a.id);
    expect(trimmed.length, 200);
    expect(trimmed.first.text, '50');
  });

  test('旧 chat.jsonl 幂等迁移为默认会话', () {
    final store = AssistantStore(sandbox.path);
    final legacy = File(store.legacyChatPath);
    legacy.parent.createSync(recursive: true);
    legacy.writeAsStringSync(
      '${jsonEncode(<String, Object?>{'from_user': true, 'text': '问', 'at': DateTime(2026, 12, 1).toIso8601String()})}\n'
      '${jsonEncode(<String, Object?>{'from_user': false, 'text': '答', 'at': DateTime(2026, 12, 1).toIso8601String()})}\n',
    );
    store.migrateLegacyChat();
    final sessions = store.loadSessions();
    expect(sessions.length, 1);
    final messages = store.loadMessages(sessions.first.id);
    expect(messages.length, 2);
    expect(messages.first.role, 'user');
    expect(File(store.legacyChatPath).existsSync(), isFalse);
    expect(File('${store.legacyChatPath}.migrated').existsSync(), isTrue);
    store.migrateLegacyChat();
    expect(store.loadSessions().length, 1, reason: '幂等');
  });

  test('runAgentLoop：两步回答/越权拒绝/超步数报错', () async {
    var step = 0;
    final seen = <String>[];
    final answer = await runAgentLoop(
      complete: (prompt) async {
        step++;
        return step == 1
            ? '{"tool":"search_diary","args":{"query":"西湖"}}'
            : '{"answer":"最终"}';
      },
      dispatch: (tool, args) async {
        seen.add(tool);
        return '[]';
      },
      allowedTools: const <String>{'search_diary'},
      question: 'q',
    );
    expect(answer, '最终');
    expect(seen, <String>['search_diary']);

    await expectLater(
      runAgentLoop(
        complete: (prompt) async => '{"tool":"drop_table","args":{}}',
        dispatch: (tool, args) async => '',
        allowedTools: const <String>{'search_diary'},
        question: 'q',
      ),
      throwsA(
        isA<AgentError>().having(
          (error) => error.code,
          'code',
          AgentError.toolNotAllowed,
        ),
      ),
    );

    await expectLater(
      runAgentLoop(
        complete: (prompt) async => '{"tool":"search_diary","args":{}}',
        dispatch: (tool, args) async => '[]',
        allowedTools: const <String>{'search_diary'},
        question: 'q',
        maxSteps: 2,
      ),
      throwsA(
        isA<AgentError>().having(
          (error) => error.code,
          'code',
          AgentError.budget,
        ),
      ),
    );
  });

  test('runAgentLoop：超长工具结果结构化截断（头+尾+标记）', () async {
    var step = 0;
    String? secondPrompt;
    final long = '${'H' * 1100}${'M' * 900}${'T' * 400}';
    final answer = await runAgentLoop(
      complete: (prompt) async {
        step++;
        if (step == 2) secondPrompt = prompt;
        return step == 1
            ? '{"tool":"search_diary","args":{"query":"q"}}'
            : '{"answer":"ok"}';
      },
      dispatch: (tool, args) async => long,
      allowedTools: const <String>{'search_diary'},
      question: 'q',
    );
    expect(answer, 'ok');
    expect(secondPrompt, isNotNull);
    expect(secondPrompt, contains('已截断 900 字符'));
    expect(secondPrompt, contains('H' * 1100), reason: '头部保留');
    expect(secondPrompt, contains('T' * 400), reason: '尾部保留');
    expect(secondPrompt, isNot(contains('M' * 100)), reason: '中段被省略');
  });

  desktopTestWidgets('抽屉开关 + Esc 收起 + 旧导航已删', (tester) async {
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
    // 响应式断点：>840dp 才是桌面三栏（Agent 栏只在 expanded 显示），
    // 这里给桌面尺寸的测试视口。
    tester.view.physicalSize = const Size(1280, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    // AppScope 必须在 MaterialApp 外（与 MDiaryApp 一致），push 路由才在 scope 内。
    await tester.pumpWidget(
      AppScope(
        state: state,
        child: const MaterialApp(home: HomePage()),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // 旧入口已删
    await tester.tap(find.byTooltip('更多'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('分词导入'), findsNothing);
    expect(find.text('蒸馏（skill）'), findsNothing);
    expect(find.text('Agent 设置'), findsNothing);
    await tester.tapAt(const Offset(500, 500));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // Agent 是右侧独立栏：展开后左栏导航仍常驻，编辑区让出一部分宽度
    await tester.tap(find.byTooltip('展开 Agent 栏'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('Agent 助手'), findsOneWidget);
    expect(find.text('命令/技能'), findsOneWidget);
    expect(find.text('新建日记'), findsWidgets, reason: '左栏空库新建入口常驻，不再被助手顶替');

    // 角色按钮：默认最新 skill（没有 skill 时显示默认预设），可切到纯对话
    final personaButton = find.ancestor(
      of: find.textContaining('角色：'),
      matching: find.byType(OutlinedButton),
    );
    expect(personaButton, findsOneWidget);
    await tester.tap(personaButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('纯对话'), findsOneWidget);
    expect(find.text('模型默认预设'), findsWidgets);
    await tester.tap(find.text('纯对话'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(state.memoryUsesSkill, isFalse);
    expect(find.text('角色：纯对话（不用 skill）'), findsOneWidget);

    // Esc 收起助手栏（左栏导航本来就在）
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('命令/技能'), findsNothing);
    expect(find.text('新建日记'), findsWidgets, reason: '左栏视图还在');

    state.dispose();
    db.dispose();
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
