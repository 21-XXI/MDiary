# 审查：Agent 助手 A1（右抽屉壳 + 单对话流 + 多会话 + 旧导航/路由删除）

日期：2026-12-09　｜　类型：feat(assistant)　｜　计划：docs/dev-plan-agent-assistant.md A1

## 改动

- `assistant/assistant_store.dart`：sessions.jsonl 索引 + session-<id>.jsonl；
  200 条滚动截断；旧 chat.jsonl 幂等迁移（改名 .migrated）；
- `assistant/assistant_drawer.dart`：rootOverlay 覆盖式右抽屉（420/窄窗 92%），
  barrier/Esc/开关收起（专用 FocusNode 首帧 requestFocus）；会话切换/新建；
  单对话流（user/assistant/card）；快捷 chips 切分/计划/蒸馏/搜问/设置；
  普通文本走 state.streamMemory（skill 人设/滚动摘要沿用）；搜问走 chatAsk+streamAnswer；
  ListenableBuilder 监听 AppState 驱动卡片重建；
- `assistant/assistant_cards.dart`：import（running→preview 勾选/编辑→确认落库，
  segment 新库 / plan 当前库）、distill（开关→预览→确认）、settings（角色/权限/联网/步数）、
  answer（来源 chips 跳日记）；卡片 payload 进会话 jsonl 可重启续确认；
- home：记忆图标→Agent 助手开关；更多菜单删 分词/蒸馏/Agent 三项；四全屏路由与页面文件删除；
- 测试 +3：会话往返/截断、迁移幂等、抽屉开关+Esc+旧导航删除；rag_ui_test 蒸馏用例改走抽屉。

## 发现的问题（开发中）

- 抽屉不监听 AppState → 开关切换后卡片不重建（ListenableBuilder 修复）；
- Esc 焦点被路由焦点抢 → 专用 FocusNode + 首帧 requestFocus；
- 测试装配 AppScope 在 MaterialApp 内导致 push 路由出 scope（真实 MDiaryApp 在外，无此问题）→ 测试装配修正。

## 风险与遗留

- A2 待补：slash 命令解析（/切分 /计划 /蒸馏 /设置）；卡片持久化已随 A1 落地；
- A3 待补：agent_loop 抽取与 /问 走工具循环；
- 会话标题自动摘要未做（新建默认「新会话」）。

## 验证数据

- dart analyze 0 issue；flutter test **375 passed + 2 skipped**。

## 回滚方式

git revert <本提交 sha>（含四页面删除的恢复）。

自审 diff：已执行 git diff --staged 并逐行确认
