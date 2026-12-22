import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/ui/md_fix/block_source_editor.dart';

/// 界面层 ⌘ 快捷键（平台中立，可切 `debugDefaultTargetPlatformOverride`）：
/// 块源码编辑器的提交键——macOS 为 ⌘+Enter（兼容 Ctrl+Enter），Windows/Linux 只认 Ctrl+Enter。
///
/// 注意：`debugDefaultTargetPlatformOverride` 必须在测试体结束前清空（flutter_test 的
/// 不变式检查早于 tearDown/addTearDown），所以每个用例用 try/finally 复位。
void main() {
  late int changed;
  late int done;

  Future<void> pumpEditor(WidgetTester tester) async {
    changed = 0;
    done = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BlockSourceEditor(
            raw: '# 标题',
            label: 'H1',
            onChanged: (_) => changed++,
            onDone: () => done++,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> pressWithModifier(
    WidgetTester tester,
    LogicalKeyboardKey modifier,
    LogicalKeyboardKey key,
  ) async {
    await tester.sendKeyDownEvent(modifier);
    await tester.sendKeyEvent(key);
    await tester.sendKeyUpEvent(modifier);
    await tester.pumpAndSettle();
  }

  Future<void> onPlatform(
    TargetPlatform platform,
    Future<void> Function() body,
  ) async {
    debugDefaultTargetPlatformOverride = platform;
    try {
      await body();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }

  testWidgets('macOS：⌘+Enter 提交（结束就地源码编辑）', (tester) async {
    await onPlatform(TargetPlatform.macOS, () async {
      await pumpEditor(tester);
      await pressWithModifier(
        tester,
        LogicalKeyboardKey.metaLeft,
        LogicalKeyboardKey.enter,
      );
      expect(done, 1);
      expect(changed, 0);
    });
  });

  testWidgets('macOS：Ctrl+Enter 兼容提交', (tester) async {
    await onPlatform(TargetPlatform.macOS, () async {
      await pumpEditor(tester);
      await pressWithModifier(
        tester,
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.enter,
      );
      expect(done, 1);
    });
  });

  testWidgets('macOS：单独 Enter 不提交', (tester) async {
    await onPlatform(TargetPlatform.macOS, () async {
      await pumpEditor(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(done, 0);
    });
  });

  testWidgets('Windows/Linux：Ctrl+Enter 提交', (tester) async {
    await onPlatform(TargetPlatform.windows, () async {
      await pumpEditor(tester);
      await pressWithModifier(
        tester,
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.enter,
      );
      expect(done, 1);
    });
  });

  testWidgets('Windows/Linux：⌘+Enter 不算提交（不认 Meta）', (tester) async {
    await onPlatform(TargetPlatform.windows, () async {
      await pumpEditor(tester);
      await pressWithModifier(
        tester,
        LogicalKeyboardKey.metaLeft,
        LogicalKeyboardKey.enter,
      );
      expect(done, 0);
    });
  });
}