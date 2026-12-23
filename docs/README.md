# MDiary 开发文档地图

> 当前版本：**v1.0.0**（2026-12-17 出包：zip + 自签名 MSI；版本号自 1.0.0.0 重新起算，
> 此前内部迭代为 2.x 系列）。本文件是 docs/ 的入口：先读哪份、每份管什么、哪些已归档，
> 都在这里。更新：2026-12-17。

## 1. 新开发者阅读路线

1. 仓库根 `README.md` —— 软件主页：功能亮点、下载安装、快速上手
2. `development.md` —— 开发指南：目录结构、构建/出包脚本、数据位置、提交规范
3. `project.md` —— 需求源头：目标 / 非目标 / 验收 / 技术约束 / 交付状态
4. **`architecture.md`** —— 架构总览（正文基线 v2.8.2；v2.9+ 的演进见各版发布说明）
5. `schema.md` —— 数据库表结构与生命周期
6. `rag.md` + `models.md` + `builtin-engine.md` + `agent.md` —— AI 子系统
7. 按需查功能文档（§3）；改代码前读 §5 流程规范

## 2. 需求与架构

| 文档 | 内容 | 时效 |
|---|---|---|
| `development.md` | 开发指南：目录结构、构建/出包、数据位置、提交规范、本机环境备注 | ✅ 现行（2026-12-17 自根 README 拆出） |
| `project.md` | 需求源头：Must/Should/非目标、验收清单、技术约束、各版交付状态 | ✅ 现行（交付状态记录滞后，以发布说明为准） |
| `architecture.md` | 架构总览：分层与依赖纪律、启动流程、数据架构、关键流程、RAG/AI 子系统、平台集成、偏差登记、技术债 | ⚠️ 正文基线 v2.8.2（2026-11-30 重写）；三级架构/助手 harness/内置引擎等后续演进见发布说明 |
| `schema.md` | 主库表结构、数据生命周期、备份迁移 | ✅ 现行（schema v6：附件组 tags 列） |
| `_archive/backlog-v1.1.md` | v1.0 审计遗留清单：A/B 组已修、C 组 FTS5 已随 v2.16 落地，全部完成归档 | 📦 已归档 |

## 3. 功能文档

### RAG / AI

| 文档 | 内容 | 时效 |
|---|---|---|
| `rag.md` | 索引库结构、切片规则、增量指纹、混合检索（RRF）、CLI 用法 | ✅ 现行 |
| `models.md` | 统一模型管理：models.json、角色、迁移、DPAPI、统一运行时 / 降级链 / 统计 / 探测 / 向量闭环 | ✅ 现行（v2.18：Ollama 配置自动清理） |
| `builtin-engine.md` | 内置 llama.cpp 引擎：CUDA→Vulkan→CPU 探测、模型按需下载、目录布局 | ✅ 现行（v2.18 起唯一本地引擎） |
| `agent.md` | 助手 Agent：工具注册表、权限域、预算/取消/追踪、目录授权、软件命令、headless | ✅ 现行 |
| `agent-integration.md` | skill 装进外部 agent（DSH/Claude）、CLI 工具面、MCP server | ✅ 现行 |
| `memory.md` | 记忆对话：skill 人设、chat.jsonl、提示词规则 | ✅ 现行 |
| `skill.md` | 蒸馏：输入/产物/提示词要点 | ✅ 现行 |
| `segmenter.md` | 分词导入：流程、JSON 约定、限制 | ✅ 现行 |

### 客户端功能

| 文档 | 内容 | 时效 |
|---|---|---|
| `markdown.md` | 公式 / Mermaid / 符号面板书写指南 | ✅ 现行（渲染引擎 v2.11 升级见发布说明） |
| `star-map.md` | 星图实现（v2.6 宇宙方案） | ✅ 现行 |
| `design-assets.md` | 美术资源清单：无自有美术，Material 图标替换指引 | ✅ 现行（v2.3.1 盘点） |
| `user-guide.md` | 用户使用说明 | ⚠️ 正文基线 v2.11.0；v2.12+ 新功能（备份还原/历史版本/自动更新等）见根 README 与发布说明 |

## 4. 验收与发布

> 过时/历史文档统一放 **`docs/_archive/`**（清单与归档原因见 `_archive/README.md`）；
> 正文按原样保留，不再随代码更新。

| 文档 | 内容 |
|---|---|
| `manual-test-desktop.md` | **桌面端实机验收清单**：macOS（M1–M19）/ Linux（L1–L6）/ Windows（W1–W5）待实机打勾项，下次云端发布门槛与拿到 Mac 真机后逐条验收回填 |
| `release-notes-v1.0.0.md` | **当前版**发布说明：改动 / 验证数据 / 包与校验和 |
| `_archive/release-notes-v1.0 … v2.18.0.md`（41 份） | 历史逐版发布说明。**查「某功能哪版做的、当时怎么验证的」首选这里** |
| `_archive/dev-plan-*.md` / `_archive/roadmap-v2.16.md` | 已落地的开发计划与路线图（MD 引擎 / 助手栏 / agent-rag / skill v2 / v2.16） |
| `_archive/manual-test-v2.8.md` / `_archive/acceptance-v2.10.3.md` | 历史手工测试/验收清单 |
| `_archive/bench-ollama.md` | 外部 Ollama 历史实测（v2.18 已移除该接入）；内置引擎数据见 `builtin-engine.md` |
| `reviews/` | 每个功能/发布提交的审查留档（范围/改动/问题/风险/验证/回滚），按日期平铺 |

## 5. 开发流程速查

```powershell
# 日常验证（提示词重生成 + analyze + test + build）
powershell -ExecutionPolicy Bypass -File scripts\verify.ps1
# 出包（中文路径自动走 C:\mdiary_build 联接；--no-tree-shake-icons）
powershell -ExecutionPolicy Bypass -File scripts\build.ps1 [-Clean]
# 提交审查核验
powershell -ExecutionPolicy Bypass -File scripts\check-commits.ps1 -Count 10
```

- Git：Conventional Commits；`main` 受保护；提交前 `git add -p` / `git diff --staged` 自审，
  正文按 `.gitmessage` 五段（改动/原因/风险/验证/回滚）；**改代码/打包/配置的提交必须配
  `docs/reviews/YYYYMMDD-<topic>.md`**（纯文档提交可省略）。
- 质量门槛：analyze 0 issue、test 全绿（v1.0.0 基线 **629**）、release 构建成功。
- 新增图标不用逐个验证树摇（build.ps1 已统一 `--no-tree-shake-icons`）。
- 改蒸馏提示词：改 `skills/diary-distiller/SKILL.md`，verify 会自动重生成 `skill_prompts.g.dart`，
  **不要手改生成文件**。
- 产物分发：`dist/` 顶层只放当前版（zip + 自签名 MSI + CUDA 增强包）；
  旧包按 `dist/archive/vX.Y.Z/` 归档，历史校验和在 `dist/archive/SHA256SUMS.txt`。
- MSI 出包：`scripts/make-msi.ps1`（Python msilib 建库 + signtool 自签名，
  见 `scripts/make_msi.py`）；不用 WiX light（临时目录 ACE 特权问题）。

## 6. 当前状态与开发方向（2026-12-17）

**状态**：v1.0.0 已出包（zip + 自签名 MSI，版本号自 1.0.0.0 重新起算）。
本版包含：关闭进托盘、MSI 安装包、主界面重排（左栏常驻三级导航 / 右缘 Agent 细条 /
三栏拖拽调宽）、助手 skill 与权限对齐（命名三分 / 预设档位 / 脚本授权可记住 /
工具循环三态）、附件组（`[[组:名]]`）与非图片嵌入渲染修复，以及 v2.12–v2.18
累积改动（内置引擎唯一本地 AI、FTS5、历史快照、备份还原等）。CUDA 后端首次使用 AI
时按需下载（不随主包）。629 tests 全绿。

**版本脉络**（细节见 `_archive/` 对应发布说明）：
v2.9 三级架构 + MD 交互模块 + wiki 互链 + Agent 助手；v2.10 助手 harness / 找资料闭环 /
模型统一运行时；v2.11 预览引擎整体升级（代码着色 / Callout / 库级 `[[ ]]` + 反链 /
补全 / 图片尺寸）；v2.12 技能目录 v2；v2.13 审计收尾；v2.14 AI 便签 + 渲染层编辑；
v2.15 渲染层原位编辑；v2.16 九项补齐 + 块插入 / AI Markdown 渲染 / 搜索覆盖子笔记；
v2.17 内置引擎默认 + 模型按需下载；v2.18 移除 Ollama；**v1.0.0 重新起算 + 托盘 + MSI**。

**backlog**：会话标题自动摘要、改名断链重接线、附件补全、反链缓存、E5 打磨清单。

**建议优先级**（详细论证见 architecture.md §11）：

| 优先级 | 方向 | 理由 |
|---|---|---|
| P1 | 性能债：向量检索预留 sqlite-vec 替换点（现为 Dart 暴力 cosine） | 大库体验的直接瓶颈 |
| P1 | 文档对齐：architecture.md / user-guide.md 正文更新到 v1.0.0 | 正文基线停在 v2.8.2 / v2.11 |
| P2 | i18n、MSI 安装向导 UI、受信任代码签名证书 | 跨平台前置 / 分发体验 |
| P3 | 同步服务（契约先行）+ Android 移植；pgvector 复用 chunk/embedding | project.md 既定路线，字段已预留 |
| 长期 | 插件体系（先固化 skill/MCP 扩展点）、模型内化与本地 RL | me.md 愿景；RL 研究风险高，先做模型评测积累 |