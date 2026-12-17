# 开发计划：Agent 助手栏（右抽屉 + 单对话流 + 工具卡片）

日期：2026-12-09　｜　状态：已对齐，待开工　｜　随 2.9.0 一起出包（E4）

## 0. 对齐结论

- **形态**：覆盖式右抽屉（宽 ~420，窄窗 ≤90% 宽），导航栏 `smart_toy` 开关 + Esc 收起；
  不挤压编辑区三栏。
- **组织**：**单对话流 + 卡片**（无 tab）；分词/计划/蒸馏/设置都以命令或快捷 chip 唤起，
  结果以**工具卡片**进对话流（预览→确认→落库）。
- **完善四项全做**：对话触发工具卡片；应用内 agent_ask 工具循环；多会话持久化；
  栏内快捷模型/权限/联网设置。
- **旧入口**：左栏记忆图标、更多菜单「分词导入/蒸馏/Agent 设置」、四个全屏路由**全删**；
  页面代码重构为抽屉内组件。回收站/星图/RAG/设置导航保留。

## 1. 增量 A1：抽屉壳 + 对话流迁移 + 多会话 + 旧入口删除

- `features/assistant/assistant_drawer.dart`：Overlay 右抽屉（AnimatedPositioned +
  半透明 barrier，Esc/barrier/开关收起）；home 导航加开关；
- `features/assistant/assistant_thread.dart`：单对话流（user/assistant/card 三类消息），
  输入框 + 快捷 chips（切分 / 计划 / 蒸馏 / 搜问 / 设置）；
- **多会话**：`agent/sessions.jsonl` 索引 {id,title,updatedAt} + `agent/session-<id>.jsonl`；
  抽屉头部会话切换 + 新建；**迁移**旧 `agent/chat.jsonl` → 默认会话（幂等）；
- 记忆对话逻辑（skill 人设/预设/滚动摘要）迁入 thread 的普通问答路径；
- 删除 home 导航记忆图标/更多三菜单项/四路由；segment/skill/agent/memory 四页文件
  重构为 `assistant/` 下组件（表单/预览/设置卡片），旧文件删除。
- 测试：会话存储往返/迁移幂等、抽屉开关 widget、导航删除断言。

## 2. 增量 A2：命令路由 + 工具卡片

- 命令解析（确定性优先）：`/切分 <dir>`、`/计划 <dir> [days] [hours]`、`/蒸馏`、
  `/设置`、`/问 <question>`；快捷 chip 等价；目录参数缺省弹选择器；
- **卡片类型**：
  - `plan-preview`：天列表 checkbox + 逐条编辑（复用 block/segment 逻辑）→ 确认 →
    `importPlanDays`（当前库）或 `importSegmentPlan`（新库，切分模式）；
  - `distill-preview`：markdown 预览 + 确认 → `saveSkill`；本地蒸馏开关在卡片内；
  - `settings`：角色→profile 下拉、权限/联网开关、步数；写 state 立即生效；
  - `tool-answer`：工具循环回答 + 来源 chips（点击跳日记）；
- 卡片状态进会话 jsonl（重启后预览卡片可继续确认或已确认标记）；
- 测试：命令路由、plan-preview 确认落库、distill 确认、settings 卡片写配置。

## 3. 增量 A3：应用内工具循环（与 MCP 共用）

- 抽 `lib/rag/agent_loop.dart`：`runAgentLoop({complete, tools(search/get_entry/get_soul),
  maxSteps})` —— 从 mcp_server._agentAsk 提取，MCP `agent_ask` 改调共用函数；
- 助手 `/问` 走该循环（模型取 chat profile），回答 + 来源进 `tool-answer` 卡片；
- 测试：循环两步/越权/超步数（与 MCP 同断言）。

## 4. 增量 A4：回归 + 文档 + 随 E4 出包

- 全量测试 + analyze；architecture 增「Agent 助手栏」节；user-guide 导航章重写；
  审查留档每增量一份；**不单独出包**，随 2.9.0 E4 一起（用户发话后）。

## 5. 风险与对策

- 抽屉 Overlay 与编辑页 dialog 层级冲突：抽屉用独立 OverlayEntry rootOverlay；
- 会话 jsonl 增长：单会话上限 200 条滚动截断（摘要已有）；
- 命令误触：自然语言不自动跑管线（只 slash/chip 触发），避免误导入；
- 旧测试引用被删页面：同步改测试（app_widget_test 导航断言更新）。

## 6. 验收（人工）

- 导航无分词/蒸馏/记忆/Agent 入口；开关/Esc 抽屉正常；
- `/计划 <dir>` → 预览卡片勾选编辑 → 确认 → 当前库出现计划条目；
- `/蒸馏` → 预览确认 → skill 列表可见；`/问` → 工具循环回答带来源；
- 多会话切换/重启恢复；设置卡片改角色/权限立即生效。
