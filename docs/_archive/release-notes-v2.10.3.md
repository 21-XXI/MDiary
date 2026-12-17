# MDiary v2.10.3 发布说明（Windows x64）

发布日期：2026-12-10　｜　版本：`2.10.3+28`　｜　基于 v2.10.2

本版是 2.10.x 的**工程收尾**：把上一版留下的一致性问题、无界增长、缺口工具补掉，
并让 MCP 的能力边界和应用内对齐。没有新面板、没有 UI 改版。

## 一、工具目录真正同源

- 应用内 `/问` 的**允许工具集**与**提示词里的工具签名**都改成从 `ToolRegistry` 生成
  （新增 `ToolRegistry.protocolHint`）。以前协议句是手写常量，2.10.0 就漏过一次
  `web_search`——模型压根不知道有这个工具，联网开关开了也调不到；
- 新增测试：注册表里的每个工具，MCP（全开关）都必须能列出；签名串必须包含
  `web_search` / `web_fetch` / `app_*`，基础三件套不重复列。以后加工具只改注册表。

## 二、新增 `web_fetch` 工具

| 入口 | 用法 |
|---|---|
| 应用内 `/问` | 模型可抓用户贴的链接（`{"tool":"web_fetch","args":{"url":"…"}}`） |
| MCP | 同名工具，随 `allow_web_search` 打开；入参 `url` / `max_chars` |

- 走 `web_tools.fetchWebText`：URL 解码（Bing 的 `?url=`）、去脚本样式、合并空白、按字数截断（默认 6000，上限 20000）；
- 两道质量门槛沿用 2.10.1：正文 <120 字、或 ≥20 字段落不足 2 段 → 视为反爬占位页 → 报错让模型改用搜索摘要；
- 只接受 `http`/`https`，其它 scheme 直接拒。

## 三、MCP 去掉 `app_*` 死分支

`McpServer` 之前有 `commands` / `allowCommands` 参数专门给 `app_*` 用，但 `tool/mcp_server.dart`
从不传宿主，那段代码**永远不会注册**任何工具（有测试却测的是不存在的路径）。

- 删除 `commands` / `allowCommands` / `_appDescriptors` / `_runAppCommand`，同时删掉对应测试；
- 软件命令的可用入口收敛为两个：应用内 `/命令 <name>`，headless `mdiary.exe --run-command <name>`；
- `tools/list` 与调用对这些名字返回 `Unknown tool`，行为可预期。

## 四、`model_stats.jsonl` 自动轮转

统计文件以前只追加，用久了无界增长。现在写入前检查大小，超过约 2 MB 就滚成
`model_stats.jsonl.1`（只留一代，旧 `.1` 被覆盖），主文件从空开始。
健康度仍只读末尾 3000 行，界面不受影响。

## 五、滚动摘要按角色隔离

聊天滚动摘要以前所有角色共用一份 `agent/chat_summary.md`，从 skill 切到纯对话时，
旧摘要里的人设口吻会漏进新对话。现在：

| 角色 | 摘要文件 |
|---|---|
| skill（最新 / 指定） | `agent/chat_summary.md` |
| 纯对话 / 模型预设 | `agent/chat_summary-plain.md` |

首次切到纯对话时新文件为空，等于重新开始积累，不会串人设。

## 六、文档

- `docs/acceptance-v2.10.0.md` → `docs/acceptance-v2.10.3.md`：补 A2 组对话角色 4 项、
  D 组按新边界重写（无 `app_*`、加 `web_fetch`）、C6 统计轮转、B8 摘要兜底；
- `docs/agent.md`：工具表加 `web_fetch`，新增「三处能力边界」表（应用内 / MCP / headless）；
- `docs/agent-integration.md`：MCP 联网工具表更新（`web_search` 的 `k`/`with_text`、`web_fetch`），
  写明软件命令不进 MCP。

## 七、验证

- `flutter analyze`：No issues found；
- `flutter test`：全绿（2.10.2 为 419 passed + 2 skipped；本版新增协议签名 1 条、MCP 同源 1 条、
  摘要隔离 1 条、统计轮转 3 条，删掉 `app_*` 1 条）；
- `dart run tool/agent_eval.dart`：10/10；
- release 构建成功，包内 exe `ProductVersion=2.10.3+28`。

## 八、已知限制

- `web_fetch` 不解析 JS 渲染页，也不带 cookie/登录态；反爬站点会走「仅摘要」；
- MCP 仍然只有 stdio，没有 HTTP 传输；
- GUI 冒烟仍受会话环境限制未跑（`Start-Process` 起窗口会挂住，已用 2.9.2 官方包对照验证），
  按 `docs/acceptance-v2.10.3.md` 人工过一遍。

## 九、升级

数据完全兼容，无需迁移。清理项：`<数据目录>/model_stats.jsonl.1` 可以随时删。
