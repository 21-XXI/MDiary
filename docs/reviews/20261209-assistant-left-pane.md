# 审查：Agent 助手改为左栏第二视图（列表 ↔ 助手切换，编辑区常驻）

日期：2026-12-09　｜　类型：feat(assistant)　｜　用户要求：助手放左栏，可一边编辑一边对话，
「新窗口」与原左侧栏切换。

## 改动

- `assistant_drawer.dart`（覆盖式 Overlay）删除，改为 `assistant_panel.dart`
  （`AssistantPanel(onClose)`）：面板即左栏内容，条形布局与列表栏一致；
  保留单对话流/工具卡片/多会话/slash/监听 AppState；Esc 调 onClose；
- home：`_showAssistant` 状态；左栏 SizedBox 在 `_buildListPane` 与 `AssistantPanel`
  间切换；标题栏机器人图标 toggle（激活时变列表图标，tooltip 同步）；
  助手视图左栏宽 `(30% clamp 300–420)`，列表视图仍 `(26% clamp 240–360)`；
  编辑区不移动、始终可写（真正「一边编辑一边对话」）；
- 测试更新：助手视图时列表隐藏（新建日记 findsNothing）、Esc 切回列表（新建日记回归）。

## 风险与遗留

- 助手栏宽 300–420，卡片在窄栏下滚动正常；三栏编辑器不感知，无需改动；
- 覆盖式抽屉的 barrier/rootOverlay 逻辑移除（层级冲突风险随之消失）。

## 验证数据

- dart analyze 0 issue；flutter test **376 passed + 2 skipped**。

## 回滚方式

git revert <本提交 sha>（恢复 Overlay 抽屉版本）。

自审 diff：已执行 git diff --staged 并逐行确认
