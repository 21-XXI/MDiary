# MDiary v2.8.6 发布说明（Windows x64）

发布日期：2026-12-08　｜　版本：`2.8.6+21`　｜　基于 v2.8.5

本版为 **AI 功能全面加固版**：按问题清单 P0→P3 四批清偿。

## P0 稳定性
- Ollama/云端瞬时失败（500 崩溃/连接抖动/429）**自动重试 3 次退避**；流式只在首 chunk 前重开；
- `num_ctx` 0→自动 8192 + 提示词 token 预算（头尾保留），长材料不再被默认 4096 截断/诱发崩溃；
- 问答 `num_predict` 320→1024，长回答不再拦腰截断；
- `models.json` 新增 `roles_fallback`：主模型重试耗尽后回退同地址本地备用模型。

## P1 体验与覆盖
- RAG 问答**按库持久化**（`rag/chat.jsonl`），重开恢复上下文；「新对话」清存储；
- 记忆对话**滚动摘要**（`agent/chat_summary.md`）：20 条窗口外旧对话每满 10 条压缩注入；
- soul 稀疏触发：新增 ≥3 篇隔 1 天即刷新（保留 7 天/20 篇）；
- **本地蒸馏可选**（蒸馏页开关）：全本地用户解锁 skill→记忆人设链。

## P2 检索质量
- RRF 后**启发式重排**（查询词覆盖/标题命中/时近加成）；
- chunk 级**抽取式摘要**（首句 ≤120 字，进 MCP 输出）；
- **PDF 轻量文本抽取**（纯 Dart：Flate 解压 + BT/ET 文本算子；扫描件/加密回落元数据）。

## P3 扩展
- MCP 新增 `ask_diary`（综合回答）与 `agent_ask`（受限只读工具循环）；
- `create_entry`/`append_entry` 写入工具，**默认关闭**，`--allow-write` 显式开启；
- 文档对齐（agent-integration / memory / rag）。

## 验证
- `dart analyze` 0 issue；`flutter test` **347 passed**；release 构建 + 冒烟通过；
- 审查留档：`docs/reviews/20261208-ai-p{0-resilience,1-experience,3-mcp-agent}.md` 与 P2 提交。

## 已知限制
- qwen3:8b 的 llama-server 间歇崩溃根因在 Ollama 侧：客户端重试+预算为缓解，
  彻底解决建议升级 Ollama 或换生成模型（`roles_fallback` 已备好回退位）；
- PDF 抽取仅文本型；chunk 摘要为抽取式；重排为启发式；
- 应用内通用 agent 界面、云端多协议、界面失败清单留后续。
