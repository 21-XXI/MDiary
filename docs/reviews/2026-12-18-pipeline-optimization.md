# 管线优化四包（2026-12-18）

日期：2026-12-18 ｜ 类型：refactor/build ｜ 基线：v1.0.0.0（`1.0.0+0`）｜ 对齐：用户四包全选

## 范围

- 脚本：`scripts/{verify,build,check-commits,smoke}.ps1`，新增 `scripts/bump.ps1`；
- 代码：`lib/rag/mcp_server.dart`、`lib/rag/agent_loop.dart`、`lib/main.dart`；
- 测试：`test/{mcp_server_test,ai_assistant_test}.dart`（新增 2 个）；
- 文档：`docs/{development,project}.md`；清理 log 目录 ollama-pull 死日志。
- 不涉及日记数据层、UI 与附件存储。

## 改动

1. **门槛分级 + 脚本去重**：`verify.ps1 -Local`（本地提交只跑 analyze + test）；
   skill 提示词按内容未变跳过 `dart run`；verify 向 build 传 `-SkipPubGet` 去重；
   check-commits 每条提交一次 `--all-match --grep×5` 判五段齐全，不合规才逐段定位。
2. **版本自动化**：`bump.ps1 -Local`（D+1）/ `-Release`（C+1、D 归零）/ `-DryRun`；
   同步 pubspec / app_info.dart / README 徽章与最新版文案 / Runner.rc 回落值；
   不自动 commit/tag，按提交规范自审后手动提交，发布打 tag `vA.B.C.D`。
3. **MCP/agent token 节省**：`get_entry` 正文默认分页 6000 字符（`max_chars=0` 全文、
   `offset` 续读、`body_truncated/body_next_offset` 标记，schema 同步）；`search_diary` k 上限 50→20；
   agent_loop 工具结果改头 1100 + 尾 400 + 显式截断标记；headless `cmd-*.json` 保留最近 50 份。
4. **清理与隔离**：smoke 只终止与测试 exe 同路径的 mdiary 进程（含单实例计数同口径）；
   删除 ollama-pull.log / .err（~6MB）。

## 发现的问题

- 原审计误判 `fetch-llama-server.ps1` 为 Ollama 时代遗留；实为内置引擎后端（cpu/vulkan）
  下载/组装工具、`package.ps1` 前置依赖，**更正并保留**；
- MCP `get_entry` 无输出预算，长日记一次向外部 agent 灌数万 token；
- agent_loop 1500 字符硬截可能切断 JSON，诱发模型误判与重试（反而更费 token）；
- smoke 强杀所有 mdiary 进程，可能误杀用户正在运行的安装版实例。

## 风险与遗留

- `get_entry` 默认行为变化：依赖「恒全文」的外部 agent 需 `max_chars=0` 或按 `body_next_offset`
  续读；响应只增字段不改旧字段，向后兼容；
- smoke 改动未在本地门槛实跑（`-Local` 跳过冒烟），下次发布门槛验证；
- cmd 保留清理在 headless 写路径顺带执行，文件被占用即跳过，不影响本次命令；
- bump 不自动 commit/tag；版本一致性由 `app_version_test` 兜底。

## 验证数据

- `verify.ps1 -Local`：analyze **0 issue**（57.1s）；**631 测试全过**（~48s），
  含新增 2 个（MCP 分页续读/全文、agent 结构化截断）；提示词跳过命中；
- `bump.ps1 -Local / -Release -DryRun` 输出正确；`-Local` 真实写入四处 →
  `app_version_test` 通过 → `git checkout` 还原，工作区无残留；
- `check-commits.ps1 -Count 5`：全部 OK（全合规路径进程创建 51 → 11 量级）。

## 回滚方式

- 全部改动对应一次独立提交，`git revert` 该提交即整体回滚；
- `bump.ps1` 为新增文件，删除即可；
- MCP 分页向后兼容：调用方传 `max_chars=0` 即恢复旧「全文」行为。