# 审查：AI 功能 P3（MCP 扩面 ask_diary/agent_ask/受控写入 + 文档对齐）

日期：2026-12-08　｜　类型：feat(ai)　｜　对应问题清单 C1/C2/C5

## 改动

- MCP 新增 `ask_diary`（RagChat 综合回答，JSON answer/queries/sources）与
  `agent_ask`（受限 ReAct 工具循环：只读工具 search/get_entry/get_soul，
  步数上限 agents.json maxSteps，模型每步输出 {"tool","args"} 或 {"answer"}）。
- 写入工具 `create_entry`/`append_entry`：**默认关闭**，CLI `--allow-write` 显式开启
  （开启时数据库改读写连接）；未开启时不出现在 tools/list、调用报 -32602。
- tool/mcp_server.dart 读 models.json 的 chat profile 作为 ask/agent 模型、
  agents.json 的 maxSteps 作为循环上限；数据根按库目录上一层推断。
- 文档对齐：agent-integration §6 工具表扩到 8+2；memory.md 流式/滚动摘要描述修正；
  rag.md §16 限制更新（PDF 抽取/抽取式 chunk 摘要/重排/问答持久化）。
- 测试 +4：tools/list 门禁、ask_diary stub、agent_ask 两步循环+越权拒绝、写入门禁与落库。

## 风险与遗留

- agent_ask 依赖模型遵守 JSON 协议；解析失败/越权/超步数均 isError 明确报错。
- 写入工具无撤销；--allow-write 是显式 opt-in，文档明示。
- C2 的「应用内通用 agent 界面」未做（MCP 侧先落地工具循环），留后续。
- C3（云端多协议/跨平台 DPAPI）与 C4（界面失败清单）本轮未动，登记遗留。

## 验证数据

- dart analyze 0 issue；flutter test **347 passed**（343+4）。

## 回滚方式

git revert <本提交 sha>；MCP 新工具向后兼容（旧客户端忽略）。

自审 diff：已执行 git diff --staged 并逐行确认
