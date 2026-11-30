# MDiary v2.8.3 发布说明（Windows x64）

发布日期：2026-11-30　｜　版本：`2.8.3+18`　｜　基于 v2.8.2

## 1. MCP server：把日记库接进通用 agent（本版主功能）

- 新增 `tool/mcp_server.dart`（stdio JSON-RPC 2.0，零新依赖），只读 6 工具：
  `search_diary` / `get_entry` / `get_attachment` / `get_soul` / `get_daily_report` / `list_tags`；
- 数据库只读打开（不迁移、不写 PRAGMA），app 运行时可并发接入；回收站条目不可见；
  附件只给本地路径不给字节；Ollama 离线时检索自动退化关键词模式；
- 本机 Qwen Code 已配置接入（`~/.qwen/settings.json` 的 `mcpServers.mdiary`）；
  其它 host（Claude / DSH）配置见 `docs/agent-integration.md` §6（包内 `MCP接入.md`）。

## 2. 分词导入：notes 引用的附件一并落地

- 分词结果 `notes` 里引用的本地附件按文件名在源目录查找、内容寻址入库，
  引用改写为 `assets/<sha>.<ext>`（同名取第一个；多 note 共享同一 blob）。

## 3. 遗留与边界修复

- Ctrl+N 与「新建」统一走一天一篇（当天已有则打开，不再强制新建）；
- 子笔记索引改 5 秒防抖（dispose 取消），不再每次保存整库重建；
- 分词去除 Agent 权限拦截（设置页只保留记忆相关开关）；
- 重命名同步附件 filename 与主文件链接文字；
- 模型配置按 profile 传 temperature/num_ctx，新增「测试连接」。

## 4. 文档

- `docs/architecture.md` 重写至 v2.8.2+ 现状；新增 `docs/README.md` 文档地图；
  过时文档归档 `docs/_archive/`；rag/skill/memory/agent 头部对齐；
- **使用说明重写**（包内 `使用说明.md`，覆盖 v2.8 全部功能，替换随包发过的 v1.0 旧版）。

## 5. 验证

- `dart analyze` 0 issue；`flutter test` **310 passed**（297 基线 + 13 MCP 新增）；
- `flutter build windows --release --no-tree-shake-icons` 成功；
- MCP 真实库端到端冒烟：握手 / 6 工具 / Ollama 检索 / 干净退出全部通过；
- 审查留档：`docs/reviews/20261130-mcp-server.md` 及本版出包审查。

## 6. 已知限制

- MCP `--root` 指数据目录时读默认库 `db/`；接其它库需显式指库目录；
- MCP 未含 `ask_diary` 与写入工具（后续按需）；
- 分词 notes 附件按 basename 匹配，同名取第一个；
- 向量检索仍为 Dart 暴力 cosine（几万切片内够用）；
- 未做代码签名，SmartScreen 提示「更多信息 → 仍要运行」。
