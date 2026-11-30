# 审查：MCP server（只读 6 工具）+ 边界文档对齐

日期：2026-11-30　｜　类型：feat(mcp)　｜　关联：docs/agent-integration.md §6、architecture.md §6.7

## 范围

把 MDiary 日记库以 MCP（JSON-RPC 2.0 over stdio）只读工具暴露给通用 agent；
首批接入本机 Qwen Code。同时对齐 rag/skill/memory 三份文档头部。

## 改动

| 文件 | 改动 |
|---|---|
| `lib/rag/mcp_server.dart`（新增） | 协议处理（initialize/ping/tools/list/tools/call）+ 6 工具实现 + 工具级错误语义；readOnlyHint 注解 |
| `tool/mcp_server.dart`（新增） | stdio 接线、--root 解析（库目录/数据目录）、sqlite3.dll 加载（与 rag_search 同规则）、只读开库 |
| `lib/rag/rag_database.dart` | 新增 `RagDatabase.readOnly`：只读连接，不建目录/不改 PRAGMA/不迁移 |
| `lib/rag/rag_service.dart` | 新增 `RagService.openReadOnly`：索引不存在返回 null，绝不建库 |
| `test/mcp_server_test.dart`（新增） | 13 例：握手/版本协商、6 工具、错误语义、回收站不可见、只读边界 |
| `docs/agent-integration.md` | MCP 行改已实现；新增 §6（工具面/配置/边界） |
| `docs/rag.md` `docs/skill.md` `docs/memory.md` | 头部对齐 v2.8.2（状态行、模型设置入口、预览→确认、记忆预设） |
| `docs/architecture.md` `docs/README.md` `docs/_archive/README.md` | 状态同步 |
| 本机 `~/.qwen/settings.json`（仓库外） | mcpServers.mdiary：dart.exe + tool/mcp_server.dart + --root 指向 dist 2.8.2 的 MDiaryData |

## 发现的问题（开发中）

1. 测试初版在同一沙箱二次 buildServer 造成场景污染 + 只读连接泄漏（临时目录删除失败）
   → 拆成独立用例，buildServer 重入前先关旧连接。
2. `RagDatabase.open` / `AppDatabase.open` 会建目录、写 PRAGMA、跑迁移——外部工具不能用
   → 新增只读工厂；主库用 `AppDatabase(raw)` 公共构造器包只读连接。
3. `flutter` 不在本机 PATH 且联网版本检查会挂起 → 用 `C:\src\flutter` 完整路径 +
   `--no-version-check`；analyze 用 dart-sdk 直跑。

## 风险与遗留

- **只读边界**：数据库零写入（有单测证明写库抛错）；唯一副作用是 get_attachment 重建附件缓存（设计内）。
- 回收站条目不可见；错误消息不含正文；stdout 只走协议。
- search_diary 依赖 Ollama embedding；不可用时 RagService 既有逻辑自动退化关键词检索（已验证路径）。
- 多库：--root 指数据目录时读默认库 db/；接其它库需显式指库目录（文档已写明）。
- 未做：ask_diary、写入工具、编译成独立 exe（随 v2.8.3 出包时评估）。
- WAL 只读连接要求 -shm 可访问；数据库放只读介质时会打不开（绿色版场景不存在，未处理）。
- 本机 Qwen Code 配置指向 dist 2.8.2 数据目录；**出 v2.8.3 新目录后需同步改 --root**（或改指稳定数据目录）。

## 验证数据

- `dart analyze`：No issues found（0 issue）。
- `flutter test`：**310 passed**（297 基线 + 13 新增），含真实 SQLite 集成。
- 端到端冒烟（真实库 dist/MDiary-2.8.2 MDiaryData，Ollama bge-m3 在线）：
  initialize 协商 2025-06-18 ✅；tools/list 6 工具 ✅；list_tags ✅；get_soul 542 字符 ✅；
  search_diary 命中 1 条（2026-11-23）✅；get_entry 全文 ✅；get_daily_report 缺失日正确 isError ✅；
  关 stdin 进程退出码 0 ✅。
- 未跑 release 构建（留给出包提交）。

## 回滚方式

`git revert <本提交 sha>`；本机配置回滚：删除 `~/.qwen/settings.json` 的 `mcpServers.mdiary` 节。
数据无迁移、无 schema 变化，回滚零数据风险。
