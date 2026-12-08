# 审查：AI 功能 P1（问答持久化/记忆滚动摘要/soul 稀疏触发/本地蒸馏）

日期：2026-12-08　｜　类型：feat(ai)　｜　对应问题清单 B1/B4/B5/B6

## 改动

- **B1 问答持久化**：新增 `rag/rag_chat_store.dart`（`rag/chat.jsonl`，按库）；
  RagController load/append/clearRagChat；rag_page 首帧恢复历史问答与上下文、
  回答完成落库、「新对话」清存储。来源只存标签（重开后不可点击，新回答才有可点来源）。
- **B4 记忆滚动摘要**：`agent/chat_summary.md`；buildMemoryPrompt 新增 summary 块；
  每满 10 条把 20 条窗口外的旧对话用 generate 角色压缩 ≤300 字（失败静默）。
- **B5 soul 稀疏触发**：isDue 新增「新增 ≥3 篇且隔 ≥1 天」条件（保留 7 天/20 篇）。
- **B6 本地蒸馏**：RagSettings.skillLocalEnabled（settings.json 向后兼容）；
  `LocalSkillDistiller`（复用 CloudSkillDistiller.buildPrompt/stripFence）；
  OllamaAnswerer.completeMaxTokens（蒸馏 1600，改写仍 160）；canDistill/_requireDistiller
  支持本地分支；蒸馏页新增「允许本地模型蒸馏」开关。全本地用户解锁 skill→记忆人设链。
- 测试 +5（ai_p1_test）：store 往返/坏行、summary 入提示词、LocalDistiller 去围栏/空报错、
  settings 往返、soul 稀疏触发（3 篇到期/2 篇不到期）。

## 风险与遗留

- 本地蒸馏质量低于云端（开关文案已明示）；1600 token 上限内截断由 stripFence 后内容决定。
- 滚动摘要每 10 条一次 generate 调用，增加少量后台开销；失败不挡对话。
- 问答历史来源不可点击是持久化格式取舍（存标签不存 entryId 快照）。

## 验证数据

- dart analyze 0 issue；flutter test **336 passed**（331+5）。

## 回滚方式

git revert <本提交 sha>；新增 jsonl/md 文件与 settings 字段向后兼容。

自审 diff：已执行 git diff --staged 并逐行确认
