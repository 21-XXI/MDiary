# 审查：Agent 助手 A2/A3（slash 命令 + 共用工具循环）

日期：2026-12-09　｜　类型：feat(assistant)　｜　计划：docs/dev-plan-agent-assistant.md A2/A3

## 改动

- **A2 slash 命令**：`/切分 [dir]`、`/计划 [dir] [N天] [H小时]`、`/蒸馏`、`/设置`、`/问 …`；
  目录参数存在则直接进卡片，否则弹选择器；天数/小时正则解析；自然语言仍走记忆人设聊天
  （不自动跑管线，防误导入）；
- **A3 共用循环**：抽 `lib/rag/agent_loop.dart` `runAgentLoop`（ReAct、allowedTools、
  maxSteps、onTool 回调）；MCP `agent_ask` 改调它（行为不变，既有测试守）；
  助手 `/问` 走同循环（dispatch：search_diary/get_entry/get_soul，来源收集进 answer 卡片）；
- 测试 +1：循环两步/越权/超步数。

## 风险与遗留

- slash 目录参数含空格需引号（`/计划 "D:\my dir"`）；
- 会话标题自动摘要未做（backlog）。

## 验证数据

- dart analyze 0 issue；flutter test **376 passed + 2 skipped**。

## 回滚方式

git revert <本提交 sha>。

自审 diff：已执行 git diff --staged 并逐行确认
