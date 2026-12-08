# 审查：AI 功能 P0 稳定性（重试/预算/截断/备用模型）

日期：2026-12-08　｜　类型：fix(ai)　｜　对应问题清单 A1–A4

## 改动

- 新增 `lib/rag/resilience.dart`：`isTransientAiError`（500/502/503/504/429/terminated/
  连接类/超时；404/JSON 坏等持久错误不重试）、`withAiRetry`（3 次、0.5/1/2s 退避）、
  `retryStreamBeforeFirstChunk`（**只在首 chunk 前**允许重开，吐字后失败不重开防重复）。
- 新增 `lib/rag/prompt_budget.dart`：与切片器同套 token 估算；超预算保留头 60% + 尾 25%。
- OllamaAnswerer：流式/非流式接入重试 + 首 chunk 前重开 + 备用模型；`num_predict` 320→1024
  （修长回答拦腰截断）；`num_ctx` 0→自动 8192（不再被 Ollama 默认 4096 截断/诱发崩溃）；
  提示词按 effectiveCtx-400/300 预算。
- OllamaSummarizer：_chat 重试 + 备用模型 + num_ctx 自动 8192 + 预算（ctx-500），
  覆盖条目摘要/日报/soul 全部生成路径。
- OllamaEmbedder.embed、CloudCompleter.complete、CloudSummarizer._complete、
  CloudAnswerer 流式：接入重试（云端 429/5xx 同样退避）。
- ModelRegistry：`roles_fallback`（models.json）+ withFallback/fallbackFor/删 profile 清理；
  ModelSettingsController 把同地址本地备用 profile 的模型名注入 Ollama 客户端
  （云端/跨地址不回退）。**配置级生效，UI 下拉留 P1**。
- 测试 +9（ai_resilience_test）：重试计数/非瞬时立即抛/崩溃重试/耗尽/流式首 chunk 语义/
  token 估算/预算头尾/registry 往返。

## 风险与遗留

- 重试判定基于错误类型+消息标记（各模块 Unavailable 消息格式稳定），有测试守住。
- 备用模型仅同地址本地；embed 不做备用（维度不一致会污染索引）。
- num_ctx 8192 会增加显存/内存占用；本机 qwen3:8b 混合推理可承受（bench 基线）。
- A1 崩溃根因（llama-server 0xc0000409）属 Ollama/llama.cpp 侧；客户端重试+预算是缓解，
  彻底解决需升级 Ollama 或换模型（留运维建议）。

## 验证数据

- dart analyze 0 issue；flutter test **331 passed**（322+9）。

## 回滚方式

git revert <本提交 sha>；models.json 新增字段向后兼容（旧版忽略 roles_fallback）。

自审 diff：已执行 git diff --staged 并逐行确认
