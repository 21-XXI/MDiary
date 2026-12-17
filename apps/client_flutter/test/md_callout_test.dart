import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/modules/block_edit.dart';
import 'package:mdiary/ui/md_fix/md_segments.dart';
import 'package:mdiary/ui/md_fix/md_widgets.dart';

void main() {
  test('ai- 前缀拆成 AI 标记 + 语义类型，并记录原文区间', () {
    const source = '前言\n\n> [!ai-plan] D1 线性代数\n> ## 任务\n> - [ ] 看 3.1\n> - [x] 做 1–3 题\n\n后记';
    final segments = splitMdSegments(source);
    final callout = segments.singleWhere(
      (segment) => segment.kind == MdSegmentKind.callout,
    );
    expect(callout.calloutAi, isTrue);
    expect(callout.calloutType, 'plan');
    expect(callout.calloutTitle, 'D1 线性代数');
    expect(callout.calloutBody, contains('- [ ] 看 3.1'));
    expect(
      source.substring(callout.sourceStart, callout.sourceEnd),
      startsWith('> [!ai-plan]'),
    );
    expect(
      source.substring(callout.sourceStart, callout.sourceEnd),
      contains('- [x] 做 1–3 题'),
    );
  });

  test('ai-review 用复盘样式，但仍带 AI 标记', () {
    final segments = splitMdSegments('> [!ai-review] 本周复盘\n> 做了三件事');
    final callout = segments.single;
    expect(callout.calloutAi, isTrue);
    expect(callout.calloutType, 'review');
  });

  test('人写的 [!plan] 不带 AI 标记', () {
    final segments = splitMdSegments('> [!plan] 自己的计划\n> - [ ] 跑 5 公里');
    final callout = segments.single;
    expect(callout.calloutAi, isFalse);
    expect(callout.calloutType, 'plan');
  });

  test('flipTask 能勾选 callout 引用行，且按全文顺序编号', () {
    const body = '- [ ] 正文一\n> - [ ] 计划一\n> - [ ] 计划二\n- [ ] 正文二';
    final next = flipTask(body, 2, true);
    expect(next, '- [ ] 正文一\n> - [ ] 计划一\n> - [x] 计划二\n- [ ] 正文二');
  });

  test('顺延标记：勾上原任务并写「已顺延」', () {
    const body = '> - [ ] 看 3.1 节\n> - [ ] 做课后题\n';
    final next = markRolledOverTasks(body, <String>['看 3.1 节'], '12月12日');
    expect(next, contains('- [x] 看 3.1 节（已顺延 12月12日）'));
    expect(next, contains('- [ ] 做课后题'));
  });

  test('便签任务统计：总数、完成数、未完成文字', () {
    final stats = calloutTaskStats('## 任务\n- [x] 一\n- [ ] 二\n- [ ] 三');
    expect(stats.total, 3);
    expect(stats.done, 1);
    expect(stats.open, <String>['二', '三']);
    expect(stats.allDone, isFalse);
  });
}
