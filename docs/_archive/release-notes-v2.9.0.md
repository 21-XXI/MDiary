# MDiary v2.9.0 发布说明（Windows x64）

发布日期：2026-12-09　｜　版本：`2.9.0+22`　｜　基于 v2.8.6

本版三大块：**学习计划 skill**、**MD 引擎扩展（三级架构+交互模块）**、**Agent 助手栏**。

## 1. 学习计划（diary-planner，第 3 个 skill）

- 多格式材料一键读取（md/txt/代码/表格/html/PDF 抽取/docx 迷你 ZIP/二进制元数据），
  分词导入解除 .md/.txt 限制；
- StudyPlanner：起始日期/天数 1–60/每日小时 0.5–8/focus → 按日期任务体计划；
- `plan` 模型角色（未配置回退 segment）；MCP `plan_study`（write-gated）；
- 编辑器**任务进度**按钮（`- [ ]` 勾选改写落库 + x/y 统计）；模型页每角色**备用模型**下拉。

## 2. MD 引擎扩展（三级架构 + 交互模块）

- **三级架构**：主 md 导览｜子 md 笔记｜参考附件；三栏书写 UI（可折叠，窄窗 <900 退化标签页）；
- **交互模块**：```mdiary-todo / mdiary-ledger / mdiary-reading 代码块内嵌 JSON，
  渲染为可交互卡片（勾选/加删/合计/分类小计/进度滑块），编辑直接改写代码块（单一真源）；
  注册式模块框架（新模块只写 ModuleSpec）；坏 JSON 错误卡片保留原文；
- **互链**：子 md 链接应用内打开；`[[slug]]` wiki 内链、`![[slug]]` 嵌入摘要、反链被引计数、
  `[[` 补全条；预览普通 `- [ ]` 可勾选；
- **限制**：附件上限可配置默认 **500MB**（schema v3 分块流式入库，内存恒定）；
  文字预算扩展（摘要 20k/材料 200k/抽文本 1MB）；长文懒渲染 + 图片 cacheWidth。

## 3. Agent 助手栏（右抽屉）

- 导航栏机器人图标开覆盖式右抽屉（Esc/barrier 收起）；**单对话流 + 工具卡片**；
- 分词/计划/蒸馏/记忆/Agent 设置**统一进抽屉**，旧导航与四全屏路由删除；
- slash：`/切分 [dir]` `/计划 [dir] [N天] [H小时]` `/蒸馏` `/设置` `/问 …`；
  预览卡片逐条勾选/编辑→确认落库；卡片状态进会话可重启续确认；
- **多会话**持久化（sessions.jsonl），旧 chat.jsonl 幂等迁移；
- `lib/rag/agent_loop.dart` 受限工具循环，MCP `agent_ask` 与应用内 `/问` 共用；
- MCP 新增 `update_block`（write-gated）供 agent 改模块状态。

## 4. 验证

- `dart analyze` 0 issue；`flutter test` **376 passed + 2 skipped**；
- release 构建 + 冒烟通过；审查留档 `docs/reviews/20261209-*.md`（engine e1a/e1b/e2/e3a/e3bc、
  assistant a1/a2a3、planner 系列）。

## 5. 人工验收（本版重点）

- 三栏折叠/窄窗标签页；主 md 点子笔记链接应用内打开；`[[slug]]`/`![[slug]]`/反链；
- todo 模块勾选回写源码 JSON；记账合计/阅读进度；
- 助手抽屉开关/Esc；`/计划` 预览确认落库；`/蒸馏` 确认；`/问` 带来源；多会话重启恢复；
- 500MB 边界与内存；MCP `update_block`/`plan_study`（--allow-write）。

## 6. 已知限制

- 会话标题自动摘要、改名断链重接线、附件补全、反链缓存、E5 打磨清单留 backlog；
- qwen3:8b 间歇崩溃根因在 Ollama 侧（重试+预算+roles_fallback 缓解）；未签名。
