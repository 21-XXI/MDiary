# 归档文档（_archive）

> 这里存放**已被当前版本取代或属于历史决策记录**的文档。内容按原样保留（Git 历史可追溯），
> 不再随代码更新；查现状请回 `docs/README.md` 文档地图。归档日期：2026-11-30。

| 文件 | 原位置 | 归档原因 |
|---|---|---|
| `user-guide.md` | docs/ | 停留在 v1.0，缺 RAG/分词/蒸馏/记忆/附加笔记/模型设置；**v2.8 版使用说明待重写**（P0） |
| `star-map-concepts.md` + `star-map/` | docs/ | 星图概念稿（4 方向选型）；v2.6 已按 A+B 方案实现，概念图随稿归档 |
| `delivery-v1.0.md` | docs/ | v1.0 交付记录，历史留档 |
| `acceptance-v1.1.md` | docs/ | v1.1 手工验收清单；当前回归基线是 `docs/manual-test-v2.8.md` |
| `acceptance-v2.0.md` | docs/ | v2.0（2.3.1）手工验收清单；同上 |

未归档的「过时」文档：`rag.md` / `skill.md` / `memory.md` 主体仍描述现行实现，
已于 2026-11-30 就地修正头部，保留为现行功能文档（见 docs/README.md 时效标注）。

## 2026-12-16 归档批次（v2.18.0 出包后整理）

| 文件 | 原位置 | 归档原因 |
|---|---|---|
| `release-notes-v1.0.md` … `release-notes-v2.17.0.md`（40 份） | docs/ | 历史逐版发布说明；docs/ 只保留最新的 `release-notes-v2.18.0.md`，查旧版改动/验证数据来这里 |
| `dev-plan-md-engine.md` | docs/ | v2.9.0 MD 引擎扩展计划（E1–E4），已全部落地 |
| `dev-plan-agent-assistant.md` | docs/ | Agent 助手栏计划（A1–A4），已随 v2.9.1 落地（形态后续在 2.10.4 改为右侧独立栏） |
| `dev-plan-agent-rag-v2.10.md` | docs/ | v2.10 助手 harness / 找资料 / 模型运行时计划，已落地 |
| `dev-plan-skill-v2.md` | docs/ | skill v2 计划，已落地 |
| `roadmap-v2.16.md` | docs/ | v2.16 路线图，该系列已出包至 2.16.3 |
| `manual-test-v2.8.md` | docs/ | v2.8 手工测试清单；UI 与功能已演进到 v2.18，回归以最新验收/发布说明为准 |
| `acceptance-v2.10.3.md` | docs/ | v2.10.3 人工验收清单，历史留档 |
| `bench-ollama.md` | docs/ | 外部 Ollama 历史实测数据；v2.18.0 已移除 Ollama 接入，内置引擎数据见 `docs/builtin-engine.md` |

同期整理：旧安装包（2.8.2–2.17.0，含 2.17.0 CUDA 增强包）移入 `dist/archive/vX.Y.Z/`，
历史校验和见 `dist/archive/SHA256SUMS.txt`；`dist/` 顶层只留当前版 2.18.0。
`docs/reviews/` 保持按日期平铺的提交审查留档，不迁移。

## 2026-12-17 归档批次（v1.0.0 发布整理）

| 文件 | 原位置 | 归档原因 |
|---|---|---|
| `release-notes-v2.18.0.md` | docs/ | 版本号自 1.0.0.0 重新起算，当前版说明改为 `release-notes-v1.0.0.md` |
| `backlog-v1.1.md` | docs/ | A/B 组早已修复，C 组 FTS5 已随 v2.16 落地，清单全部完成 |
