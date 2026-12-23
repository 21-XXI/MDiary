# 项目目标 Project Goal

## 1. 项目名称
跨平台 .md 日记程序（工作代号：MDiary）

## 2. 背景与目的
 用户可以书写日记，并将日记保存为.md文件。
 解决痛点:跨端同步（Android/iOS/Windows/macOS/Linux）
 价值主张：日记以通用 Markdown 明文保存，不被厂商锁定；离线优先；多端一致体验。

## 3. 核心目标（Must Have，必须完成）
- 目标1：用户书写日记，保存为.md文件。
  - 1.1 支持 Markdown 编辑与"编辑/预览"切换（标题、列表、引用、代码块、表格、链接、图片）。
  - 1.2 自动保存（停止输入 800ms 落库）+ 原子写文件，异常退出不丢稿。
  - 1.3 单篇可"导出为 .md"，也可将整库导出为目录（`<日期>-<标题>.md` + `assets/`）。
- 目标2：文件首先存储到Flutter内置SQLite（在多端验证后采取Go后端服务中PostgreSQL进行数据同步）
  - 2.1 SQLite 为唯一真源（Single Source of Truth），磁盘 .md 为导出物，避免"双真源"。
  - 2.2 表结构：entry / attachment / tag / entry_fts / sync_state，详见第 7 节数据模型。
  - 2.3 schema 版本化迁移（drift），升级不丢数据，迁移前自动备份。
- 目标3：日记文件可查看
  - 3.1 时间轴 / 日历视图列表，按日期分组，支持置顶、软删除与回收站恢复。
  - 3.2 全文检索（中文可用）：标题、正文、标签。
  - 3.3 详情页可切换"预览/编辑"，只读模式亦可导出。
- 目标4：日记可携带附件，增加附件的添加文件格式
  - 4.1 支持格式：图片 png/jpg/jpeg/gif/webp/svg、文档 pdf、文本/代码 txt/md/csv/json，以及其他任意文件（单文件 ≤ 100 MB）。
  - 4.2 交互：拖拽入编辑区、粘贴截图、菜单选择；插入为 `![名称](assets/<sha256>.<ext>)`，点击调用系统默认程序打开。
  - 4.3 存储：附件二进制**存入 SQLite**（`attachment_blobs`，按 sha256 去重，一份字节可被多篇日记索引），
    磁盘 `attachments/<sha256前两位>/<sha256>.<ext>` 仅作预览/打开缓存、可重建；导出一律按原文件形式写回 `assets/`；
    删除条目时按引用计数回收孤儿字节与缓存。

## 4. 迭代目标（Should Have，优先度低）
- 迭代目标1：先在windows端完成程序以及验收（版本号v1.0，预计单人 6–8 周）
  - M0 技术验证（3 天）：Flutter Windows 空壳 + drift + 编辑器 + Markdown 预览 + 附件插入跑通，重点验证中文输入法。
  - M1 数据层（1 周）：schema、迁移、仓储层、导入导出。
  - M2 编辑与预览（2 周）：编辑器、自动保存、附件、快捷键。
  - M3 列表 / 搜索 / 设置（1.5 周）：时间轴、FTS5 检索、主题与字体。
  - M4 打包与验收（1 周）：安装包、崩溃日志、验收清单回归。
- 迭代目标2：先把日记做成 RAG，接入大模型做检索问答与整理（版本号 v2.0）
  - 2.0.1 分块（按标题/段落，带 `entry_id` / 日期 / 标签元数据）→ embedding → 本地向量索引
    （sqlite-vec，与库同目录、可随库备份）；服务端 pgvector 留给 v3.0 复用。
  - 2.0.2 能力：检索问答（带原文引用，可跳回原日记）、自动摘要、标签建议、相似日记推荐。
  - 2.0.3 隐私：默认全本地（Ollama / 本地 embedding）；API Key 只存本机且加密；
    日记内容上送第三方须显式授权、可撤销、可导出。
  - 2.0.4 每日语义管理：每天定时（或启动补跑）对**新增/修改**的日记做切片、摘要、标签建议，
    并**把附件一起索引**（文本类抽文本；图片只索引文件名/类型/大小，不做视觉描述），让检索能命中附件。
  - 2.0.5 日报：小模型每天生成一份当日日报（写了什么 / 关键点 / 待办），带原文引用；
    **日报不进日记列表**，放在新的 RAG 界面里，文件存在 `rag/reports/`。
  - 2.0.6 `soul.md`：把库归纳成一份 ≤ 8 KB 的「灵魂档案」，作为大模型接入时的固定上下文；
    本期不做脱敏（人名地名保持原文），安全策略留到后续迭代。
  - 2.0.7 RAG 独立界面：主界面导航栏新增入口，分「问答 / 日报 / 档案（soul.md）」三块；
    离线启动时自动**补全所有缺失的日报**。
- 迭代目标3：RAG 稳定后再依次移植到 Android/iOS/macOS/Linux，并引入 Go 服务端同步（版本号 v3.0）
  - 移植顺序：Linux → macOS → Android（手机+平板）→ iOS（2026-12-18 调整，原 Android 先行；理由与完整方案见 §11）。
  - 移植内容：路径与权限（沙箱 / scoped storage）、分享与导出（share_plus / 文件选择器）、响应式布局与触屏交互。
  - 服务端：Go + PostgreSQL + pgvector，复用 v2.0 的 chunk / embedding，多端增量同步（条目级 LWW）。

## 5. 非目标（Out of Scope，重点！不做什么）
- 不做富文本（Word 式所见即所得）：Markdown 纯文本是唯一存储格式。
- 不在 v1.0 做账号、后端与任何联网功能：纯本地离线可用。
- 不在 v1.0 做端到端加密、密码锁（列入 v1.1 候选：SQLCipher + 应用锁）。
- 不做多人协作、共享日记、评论。
- 不做 Web 端。
- 不做插件系统与主题市场。
- 不做图片编辑（修改已有图片）、OCR、语音转写；手写/语音作为**新输入模态**另行立项（§11），识别类能力仍不做。
- 不在 v1.0 支持导出 docx/pdf（最多提供打印预览）。
- 不做 Android/iOS 之外的独立平板设计：平板仅按响应式布局顺带支持。
- 不在同步阶段做自动合并（CRDT）：条目级 LWW + 冲突副本即可。

## 6. 验收标准（Definition of Done）
✅ 目标1、2、3编译成功且通知我测试成功 =项目初步达成
✅ 目标1、2、3、4编译成功且通知我测试成功 =项目整体达成，考虑后续迭代

### 6.1 编译与质量门槛
- `flutter analyze` 0 error、0 warning；`flutter test` 全绿；`flutter build windows --release` 成功产出可执行包。
- 每次提交前 `git diff` 自审并附审查意见（见第 7 节 Git 规范），须含"改动 / 原因 / 风险 / 验证方式 / 回滚方式"。

### 6.2 手工验收清单（v1.0）
- [ ] 新建日记 → 混合输入中英文 → 修改 → 关闭程序重开，内容完整无丢字。
- [ ] 10,000 字长文编辑与滚动无明显卡顿（目标 60 FPS）。
- [ ] 1,000 篇日记下：列表首屏 < 300ms，搜索结果 < 500ms。
- [ ] 分别插入图片、PDF、任意文件各 1 个；重启后可预览 / 打开，附件文件确实存在于工作区。
- [ ] 导出单篇 .md 与整库导出；在 VS Code / Typora 中渲染正确，图片相对路径可显示。
- [ ] 删除日记 → 回收站可恢复；彻底删除后附件被回收。
- [ ] 任务管理器强杀进程后重启，最近一次编辑不丢（WAL + 自动保存生效）。
- [ ] 程序目录不含中文路径、含空格路径下均可正常读写。

## 7. 技术约束
采用Flutter多端客户端（Android/iOS/Windows/macOS/Linux） + Go 后端服务 + PostgreSQL（服务端主库） + SQLite（客户端本地离线库）
使用本地Git作为版本管理，每次提交必须diff并提交审查意见

### 7.1 客户端选型（M0 验证后定稿）
计划：Flutter stable（3.x）+ Dart 3；Riverpod；go_router；drift（SQLite + FTS5）；flutter_markdown 系渲染器。

**v1.0 实际落地**（与计划的偏差已登记在 `docs/architecture.md` §5）：
- 状态管理用内置 `ChangeNotifier` + `InheritedNotifier`（单窗口够用，少一层依赖）；
- 路由用 `Navigator`（页面只有设置 / 回收站 / 星图）；
- 数据层用 `sqlite3` 手写 SQL + `PRAGMA user_version` 迁移（不引 drift / build_runner，首编失败面更小）；
- 检索用 `LIKE` 子串（标题/正文/标签），千篇实测 < 50ms，FTS5 留到量级变大再上；
- 附件：file_picker 选择 + Windows 原生拖拽（`WM_DROPFILES`）+ 剪贴板截图（GDI+ 编码 PNG），内容寻址存储。

### 7.2 数据模型（客户端 SQLite）
- `entry(id TEXT PK uuidv7, title TEXT, body_md TEXT, entry_date DATE, created_at, updated_at, rev INTEGER, deleted_at, device_id)`
- `attachment(id, entry_id, sha256, filename, mime, size, created_at)`
- `attachment_blobs(sha256 PK, size, bytes)`：附件字节（schema v2 起入库，按 sha 去重）
- `tag(id, name)` / `entry_tag(entry_id, tag_id, PRIMARY KEY(entry_id, tag_id))`
- `entry_fts`（FTS5 虚表，trigram 分词，rowid ↔ entry.id 映射）
- `sync_state(key, value)`：last_sync_cursor、last_export_at 等
- **v2.0（RAG）独立库**：RAG 产物不写进日记库，统一放 `<库目录>/rag/`：
  - `rag/index.sqlite`：`chunk(id, entry_id, attachment_id, kind, ordinal, text, summary, hash, updated_at)`、
    `chunk_vec`（sqlite-vec 虚拟表，rowid ↔ chunk）、
    `entry_summary(entry_id PK, summary, tags_suggested, generated_at, model)`、
    `attachment_text(sha256 PK, text, source)`、`report(date PK, markdown, model, generated_at)`、
    `index_meta(key, value)`、`job(id, kind, target_date, status, attempts, last_error)`；
  - `rag/reports/YYYY-MM-DD.md`：日报的可读副本（与 `report` 表同源）；
  - `rag/soul.md`：灵魂档案（+ `soul.md.bak`）。
  索引可由日记重建；`reports/` 与 `soul.md` 是生成物，备份时随库一起复制。

### 7.3 目录与仓库结构
- monorepo：`apps/client_flutter/`、`services/go_api/`（v3.0 起）、`docs/`（含 `docs/reviews/`）、`scripts/`、`infra/`（v3.0 起）。
- 数据目录：默认 `<exe 目录>/MDiaryData/`，绿色版随 exe 走；结构为
  `db/mdiary.sqlite`（数据库，含附件字节）+ `attachments/`（预览/打开缓存，可重建）+ `logs/`。
  老版本放在根目录的 `mdiary.sqlite` 会在启动时自动搬进 `db/`。
  设置页可换目录并迁移，指针存在 `<exe 目录>/mdiary-location.txt`；`MDIARY_HOME` 可覆盖；目录不可写时逐级回退。
- 多库：一个目录 = 一个库（`<目录>/mdiary.sqlite`）。设置 → 数据 可「切换 / 新建库」、
  「导入新库」（复制到 `MDiaryData/libraries/<名字>/` 并切换）、「合并库」（按 id 合并，
  同 id 保留 updated_at 较新的，附件按 sha256 去重，标签按名字合并）。当前库与最近库记在
  `MDiaryData/libraries.json`；默认库仍是 `MDiaryData/db`。

### 7.4 Git 与审查规范
- 分支：`main` 受保护；特性分支 `feat/xxx`、`fix/xxx`；提交信息走 Conventional Commits。
- 每次提交必须先 `git add -p` / `git diff --staged` 自审，审查意见写入提交正文（模板：改动 / 原因 / 风险 / 验证方式 / 回滚）。
- **每个功能提交或发布提交，都必须同时补一份 `docs/reviews/YYYYMMDD-<topic>.md`**：
  至少包含范围、改动、发现的问题、风险与遗留、验证数据、回滚方式；纯文档提交可省略，
  但改代码/打包/改配置必须写。
- 提交模板放 `.gitmessage`，`git config commit.template .gitmessage` 生效。
- **版本号（2026-12-18 新规）**：四段 `A.B.C.D`，映射 pubspec `A.B.C+D`（Runner.rc 经 `FLUTTER_VERSION_*` 宏自动继承）。D=本地构建号，每次本地提交 +1；C=发布号，每次云端同步发布 +1 且 D 归零，打 tag `vA.B.C.D`；B=功能线、A=破坏性变更，手动。当前基线 **1.0.0.0**。门槛分级与自动化见 §12。

### 7.5 后端与同步（v3.0，本期仅预留字段）
- Go 1.22+：路由 chi/fiber、驱动 pgx、查询 sqlc（或 GORM）；契约先行（OpenAPI）。
- 表：users / devices / entries（与客户端同构 + owner_id + rev）/ attachments（按 sha256 去重）/ entry_commits（审计）。
- 同步协议：`GET /sync?since=<rev>` 拉增量，`POST /sync` 推变更，条目级 LWW；冲突落盘为 `标题 (冲突副本 2026-11-02).md`。
- 认证：邮箱/设备码 + JWT；附件走 S3/MinIO 预签名直传。
- 检索：PostgreSQL 中文分词（zhparser/pg_jieba）或 pgvector（复用 v2.0 的 RAG chunk/embedding）。

### 7.6 RAG 技术选型（v2.0）

**目标**：日记只在本机就能「问一句、答一段、带出处」，不强制联网；联网能力是可选增强。

**三种部署形态**（推荐 A，按需升级到 C）：

| 形态 | 组成 | 优点 | 代价 |
|---|---|---|---|
| **A. 纯本地（推荐）** | `sqlite-vec` + 本地 embedding（Ollama `bge-m3` 或 ONNX `fastembed`）+ 可选本地 LLM（Ollama `qwen3` / `llama3.1`） | 全离线、无服务进程、索引与库同目录（可随库备份）、绿色版友好 | 首次要下模型；小模型效果有上限 |
| B. 桌面一体化 | 参考 AnythingLLM Desktop（Electron + LanceDB） | 开箱即用的文档问答 | 和 Flutter 集成成本高、体积大 |
| C. 自托管服务 | RAGFlow / Dify（Docker） | 解析 / 切片 / rerank / 引用成熟，多设备共享 | 要 Docker 或服务器，不适合塞进 exe |

**开源候选**（许可与特性以各自仓库为准）：

| 类别 | 候选 | 说明 |
|---|---|---|
| 嵌入式向量检索 | [sqlite-vec](https://github.com/asg017/sqlite-vec)、[LanceDB](https://github.com/lancedb/lancedb) | 前者是单文件 SQLite 扩展，暴力 KNN，十万级 chunk 够用；后者列式存储、带磁盘索引 |
| 向量服务 | [Chroma](https://github.com/chroma-core/chroma)、[Qdrant](https://github.com/qdrant/qdrant)、[pgvector](https://github.com/pgvector/pgvector) | 前两个可本机跑；pgvector 留给 v3.0 服务端 |
| RAG 平台 | [RAGFlow](https://github.com/infiniflow/ragflow)（Apache-2.0）、[Dify](https://github.com/langgenius/dify)、[AnythingLLM](https://github.com/Mintplex-Labs/anything-llm)（MIT）、[Khoj](https://github.com/khoj-ai/khoj)（AGPL-3.0） | RAGFlow 强在深度文档解析；AnythingLLM 有桌面版可参考；Khoj 是 AGPL，商用/闭源分发要谨慎 |
| 图谱增强 | [LightRAG](https://github.com/HKUDS/LightRAG)（MIT） | 实体关系 + 向量，适合"人物/地点/事件"式回忆，可作为 v2.x 增强 |
| 框架 | [LlamaIndex](https://github.com/run-llama/llama_index)、[Haystack](https://github.com/deepset-ai/haystack) | 想自己拼流水线时用；纯 Dart 生态目前没有成熟替代 |
| 中文 embedding / rerank | BGE-M3、bge-reranker-v2-m3、Qwen3-Embedding | 开源权重，可本地跑；中文日记建议先用 BGE-M3 |
| 推理运行时 | [Ollama](https://github.com/ollama/ollama)、[llama.cpp](https://github.com/ggml-org/llama.cpp) | Ollama 最省事；要嵌进安装包时用 llama.cpp |

**v2.0 落地路线**：

1. **切片**：Markdown 结构感知（标题树 + 段落，代码块整块保留），512–800 tokens，
   每个 chunk 带 `entry_id` / `entry_date` / `tags`。
2. **索引**：`chunk` 表 + `sqlite-vec` 虚拟表（BGE-M3 = 1024 维）；同时用 FTS5/trigram 做关键词召回，
   两路结果 RRF 融合，可选本地 rerank。
3. **生成**：默认本地 Ollama；用户也可填自己的 API Key（只存本机、加密）。
   回答必须带 `[日期-标题]` 引用，点引用跳回原日记。
4. **增量**：保存/删除日记时只重算该条目的 chunk；启动做一次补偿扫描；索引文件放库目录下随库备份。
5. **隐私**：默认不出网；切到云端 embedding/LLM 时二次确认；日志不记录正文。
6. **评测**：用 30–50 条真实日记做问答集，量 recall@5 与引用准确率，再决定换更大模型或加 rerank。

### 7.8 蒸馏 skill（v2.2）

- 入口：导航栏 ✳（独立页面），页面开关「启用蒸馏」（`settings.json` 的 `skill_enabled`）；
- 输入：`rag/soul.md` + 最近 80 篇的 `entry_summary`（无摘要用正文首行）+ 标签统计；
- 处理：**云端大模型**（OpenAI 兼容）按六段固定结构蒸馏；
- 产物：`<库目录>/db/skill/<YYYYMMDD-HHmmss>/SKILL.md` + `meta.json`，**每次新目录、不覆盖**；
- 前置：设置里开启云端模型并填 API Key；没有 soul.md 时先自动生成；
- 细节见 `docs/skill.md`。

### 7.7 语义管理 / 日报 / soul.md / RAG 界面（v2.0）

> **2.0.1 已完成**：`lib/rag/`（切片 / embedding / 索引 / 混合检索）+ `tool/rag_search.dart` 命令行，
> 细节见 `docs/rag.md`。
>
> **2.0.4 已完成**：`lib/rag/daily_job.dart` 每日增量索引 + 摘要（`entry_summary`）+ 标签建议，
> 任务状态记在 `job` 表，启动 5 秒后后台跑；命令行 `tool/rag_daily.dart`。
>
> **2.0.5 已完成**：`lib/rag/report_job.dart` 日报——空日也写「没有记录」，有内容先离线骨架、
> 模型可用再润色成三段式；启动后补齐 `[最早日记, 昨天]`（默认 366 天，最近 30 天用模型）；
> 命令行 `tool/rag_report.dart`。
>
> **2.0.6 已完成**：`lib/rag/soul_job.dart` 生成 `rag/soul.md`（七节骨架、模型概括 1–4/6、
> 程序生成 5/7、≤8 KB、7 天或 20 篇触发、保留 `.bak`）；命令行 `tool/rag_soul.dart`。
>
> **2.0.7 已完成**：主界面导航栏 ✦ 入口 → `lib/features/rag_page.dart`，三页签
> 「问答（检索）/ 日报 / 档案」；日报可补全与重生成，档案可重生成/复制，菜单可重建索引。
>
> **2.0.2 已完成**：`lib/rag/answer.dart` 流式问答（关闭 thinking、要求 `[日期-标题]` 引用）；
> 设置页「RAG 模型」可改交互模型 / 生成模型 / 向量模型 / Ollama 地址（存 `settings.json`）。
>
> **2.0.3 已完成**：云端模型隐私开关（显式确认、可随时关闭）、OpenAI 兼容客户端
> （流式问答 + 非流式摘要/日报/soul）、API Key 用 Windows DPAPI 加密存储；
> 向量索引始终本地。

RAG 的产物统一放 `<库目录>/rag/`：索引可重建；`reports/` 与 `soul.md` 是生成物，跟着库走。
**日报不进日记列表**，只在 RAG 界面里看。

**RAG 独立界面（2.0.7）**
- 主界面导航栏新增入口（与「星图」「回收站」「设置」并列），页面三块：
  - **问答**：输入问题 → 混合检索 + 小模型回答；答案带 `[日期-标题]` 引用，点引用跳回日记或附件；
  - **日报**：左侧按月份分组的日报列表（只列有日记的日期），右侧看当天日报；顶部有「补全缺失」「重新生成今天」；
  - **档案**：渲染 `rag/soul.md`，可复制全文 / 重新生成。
- 首次启动时后台补全日报（显示进度，可暂停/取消），不阻塞主界面。

**调度（桌面程序不是常驻服务）**
- 启动时查 `job`：`last_daily_run < 今天` 就补跑；全部本地，离线不影响。
- 日报按「天」补全：从最后一份日报的次日补到昨天；没有日记的日期直接跳过（不产生空日报）。
- 同一 `target_date` 幂等、可断点续跑；单条失败记 `last_error`（重试 3 次退避），不阻塞其它天。

**每日流水线**（只处理 `updated_at > last_indexed_at` 的条目与新附件）
1. 切片：Markdown 结构感知（标题树 + 段落，代码块整块保留），512–800 tokens，带 `entry_id` / 日期 / 标签。
2. **附件索引**：所有附件写一条 `chunk(kind='attachment')`（文件名 + 类型 + 大小 + 所属日记摘要），
   保证检索能命中「那张发票截图」；文本类（txt/md/csv/json/代码）抽全文再切块；
   PDF 只抽可选中文本，失败就只留元数据；**图片不调用视觉模型**，只有元数据 + 可选人工备注。
3. 摘要：小模型给每个 chunk 写 1–2 句摘要，再汇总成 `entry_summary`；标签建议只展示，不自动改用户标签。
4. embedding：批量（如 32 条/批）调本地 BGE-M3 写 `chunk_vec`；模型/维度变更时整库重建。
5. 日报 + soul.md（见下）。
6. 收尾：`last_indexed_at = now`，写 `job` 记录。

**日报（`rag/reports/YYYY-MM-DD.md` + `report` 表，不进 entries）**
- 输入：当天新增/修改条目的摘要 + 当天附件名；输出三段：`今天写了什么`（时间线）、`关键点 / 待办`、`一句话总结`；
- 每条要点带 `[日期-标题]` 引用；当天没有日记则不生成。
- 存储：文件 + `report(date, markdown, model, generated_at)` 表；不写 entries，不出现在日记列表与 .md 导出里
  （整库导出可选附带 `rag/reports/`）。
- 补全：离线打开时逐日补齐缺失日报，界面显示「已补全 N 天 / 剩余 M 天」。

**soul.md（`rag/soul.md`）**
- 定位：给大模型的「这个人和这个库」的固定上下文，不是全量导出；预算 **≤ 8 KB**（约 3–4k tokens）。
- 固定骨架：`## 1. 这个人` / `## 2. 长期主题` / `## 3. 重要的人·地点·项目` / `## 4. 写作与语气` /
  `## 5. 时间线（每年一行）` / `## 6. 近期状态（最近 30 天）` / `## 7. 如何检索这个库（标签词表、附件约定、日报位置）`。
- 两阶段生成：(a) 年/月滚动摘要（缓存、增量更新）；(b) 用滚动摘要 + 近期摘要合成，避免每次全库喂模型。
- 触发：距上次 ≥ 7 天、或新增 ≥ 20 篇、或手动「重新生成」；写 `.tmp` 后 rename，保留 `soul.md.bak`。
- 本期不做脱敏：人名/地名保持原文，安全策略（脱敏、口令、加密）留到后续迭代。

**备份**
- 「备份数据库」在 `VACUUM INTO` 之后，顺手把 `rag/reports/` 与 `rag/soul.md` 复制进同一份备份目录（都是小文本）；
  `rag/index.sqlite` 不备份（可由日记重建）。

**给 agent 的工具面（与 §7.6 的 MCP 一致）**
`search_diary` / `get_entry` / `get_attachment` / `get_soul` / `get_daily_report(date)` / `list_tags` / `ask_diary`。

## 8. 风险与假设## 8. 风险与假设
### 8.1 假设条件（依赖什么）
- A1 单人开发，v1.0 仅交付 Windows；其余平台在 v3.0 排期（v2.0 先做 RAG）。
- A2 用户接受"SQLite 为真源、磁盘 .md 为导出物"，不要求直接编辑磁盘文件再回写数据库（镜像/双向模式列为 v1.1 可选）。
- A3 附件二进制存 SQLite（`attachment_blobs`，schema v2 起）；磁盘 `attachments/` 只作预览/打开缓存，可随时重建。
- A4 规模假设：单篇正文 ≤ 100 KB，附件单文件 ≤ 100 MB，单库总量 ≤ 2 GB。
- A5 目标环境：Windows 10 1809+ / x64，UTF-8 无 BOM、LF 换行。
- A6 界面以中文为主，v1.0 不做 i18n，但文案集中管理便于后续抽取。

### 8.2 已知风险与对策
- R1【高】Flutter Windows 上中文 IME 的组词与光标异常 → M0 优先验证；编辑器实现隔离，保留替换方案。
- R2【高】"双真源"（SQLite 与磁盘 .md 同时可写）导致数据不一致 → 单一写入路径：磁盘侧只读导入 + 覆盖式导出。
- R3【中】Markdown 方言差异（表格/脚注/数学公式） → 明确只支持 CommonMark + GFM 子集，文档写明；渲染与源码冲突时以源码为准。
- R4【中】FTS5 默认分词对中文无效 → 采用 trigram 分词或自带词表，先用真实语料度量效果。
- R5【中】附件体积失控与孤儿文件 → 引用计数 + 定期 GC + 单文件大小上限 + 导出时校验完整性。
- R6【中】跨端字体与换行差异 → 统一 LF、UTF-8、相对路径，导出前做规范化。
- R7【低】Windows 未签名安装包被 SmartScreen 拦截 → 先发未签名 zip + 安装说明，后续考虑代码签名。
- R8【低】同步与 RAG 阶段的隐私合规 → 默认本地；上送第三方须显式授权、可撤销、可导出全部数据。
- R9【低】范围蔓延（主题、插件、AI 功能提前进入） → 以第 5 节非目标为准，新需求一律进 v1.1 backlog。

## 9. 交付物清单
- 代码库（monorepo：Flutter 客户端 + Go 服务端 + docs + scripts）
- v1.0 Windows 安装包（`MDiary-1.0.0-windows-x64.zip`）与 `README.md`（安装 / 使用 / 备份说明）
- 数据库 schema 迁移文件与说明（`docs/schema.md`）
- 验收入口清单与测试记录（`docs/acceptance-v1.1.md`）
- 提交审查记录（`docs/reviews/` + `.gitmessage` 模板）
- 示例 Vault（3 篇日记 + 附件），用于导入导出回归验证
- （v2.0）RAG 独立界面（问答 / 日报 / 档案）、本地索引与语义管理、日报、`soul.md`、检索接口文档
- （v3.0）Android APK / iOS TestFlight / macOS dmg / Linux AppImage（+ 同步服务端）

## 10. 交付状态（v1.0 / v1.1 / v1.1.1 / v2.0 / v2.1 / v2.2 / v2.3 / v2.3.1）

> 本节为 v1.0–v2.7 阶段的历史记录（其后 v2.8–v2.18 未逐版登记，散见 git log 与 docs/reviews/）。
> 版本已自 **1.0.0.0** 重新起算，最新基线、版本管理与开发队列见 **§12**。

### 10.1 已达成（对应第 3 节 Must Have）

| 目标 | 状态 | 说明 |
|---|---|---|
| 1.1 编辑 / 预览 | ✅ | GFM 子集（标题/列表/引用/代码块/表格/链接/图片），编辑 / 分栏 / 预览三态 |
| 1.2 自动保存 + 原子写 | ✅ | 800ms 防抖 + Ctrl+S / 失焦 / 关窗强制落库；导出先写 `.tmp` 再改名 |
| 1.3 导出 | ✅ | 单篇与整库（`<日期>-<标题>.md` + `assets/`），front matter 含 tags |
| 2.1 单一真源 | ✅ | SQLite 是唯一写入路径，磁盘 `.md` 只用于导出 / 导入 |
| 2.2 表结构 | ✅（两处偏差） | entry / attachment / tag / entry_tags / app_meta 齐；`entry_fts` 未建（用 LIKE）、`sync_state` 由 app_meta 顶替 |
| 2.3 迁移与备份 | ✅ | `PRAGMA user_version` 迁移；升级前 `VACUUM INTO` 自动快照 |
| 3.1 视图 | ✅ | 时间轴 + 左栏月历（点日期新建 / 打开当天）、置顶、软删除、回收站 |
| 3.2 检索 | ✅ | 标题 + 正文 + 标签，中文子串匹配 |
| 3.3 预览态 | ✅ | 预览 / 分栏下可直接导出 |
| 4.1 附件格式 | ✅ | 任意文件 ≤ 100 MB，图片内嵌预览 |
| 4.2 插入方式 | ✅ | 菜单选择、Windows 拖拽、剪贴板截图（工具栏按钮 / Ctrl+Shift+V） |
| 4.3 存储 | ✅ | sha256 内容寻址、**字节入库（attachment_blobs）**、磁盘仅缓存、彻底删除后自动 GC |

附加能力（超出 v1.0 计划，已并入本版）：左栏月历、星图（全部/年/月/周，共用附件连线）、
标签（列表/搜索/导出导入）、绿色版数据目录与迁移、附件名写进 .md 且预览里彩色可点。

> v1.0 交付后按新需求调整：附件由「只存文件系统」改为「字节入库 + 磁盘缓存」，单文件上限
> 25 MB → 100 MB（schema v2，启动时自动把老文件回填进库）。这项改动在 v1.0 标签之后开发，
> 计入 v1.1 版本线；v1.0.0 的安装包保持原样。

### 10.2 质量门槛

- `flutter analyze` 0 issue；`flutter test` 239 passed（v2.3.1）；`flutter build windows --release` 成功。
- 交付物：`dist/MDiary-2.3.1-windows-x64/` 与同名 zip（含 README / 使用说明 / 交付说明 / 发布说明 / 验收清单 / skills）。

### 10.3 已知遗留（v1.1 候选，详见 `docs/backlog-v1.1.md`）

- 单实例互斥、回收站「清空」、窗口尺寸记忆、最小窗口限制；
- 打开附件走 `cmd /c start`（用户名含 `&` / `%` 时有风险）；
- 导出附件名是哈希（可读性）；
- 检索未上 FTS5（单库 > 5,000 篇再评估）；
- 截图粘贴仅 Windows（依赖 runner 方法通道，其它平台需要各自的实现）。

### 10.4 v2.0 RAG 交付（2026-11-06）

- 索引/检索：`lib/rag/`（切片、附件索引、bge-m3、混合检索、CLI）；
- 每日语义管理：摘要 + 标签建议，`job` 表 + `last_daily_run`；
- 日报：`rag/reports/YYYY-MM-DD.md`（空日也写、启动补全）；
- `soul.md`：七节、≤ 8 KB、7 天/20 篇触发；
- RAG 界面：导航栏 ✦，问答 / 日报 / 档案；
- 问答：流式 + `[日期-标题]` 引用，`think:false`（实测 27.5 s/答错 → 5.4 s/答对）；
- 模型设置：交互 / 生成 / 向量模型 + Ollama 地址（`settings.json`）；
- 云端：OpenAI 兼容、需显式开启、Key 用 DPAPI 加密、向量始终本地。

### 10.5 v2.1 体验补丁（2026-11-06）

- 问答支持**多轮追问**（保留最近 3 轮）+「新对话」；
- 回答标注「本地 / 云端」模型来源；
- 问答页显示索引切片数/向量模型/更新时间，重建索引有进度条；
- 模型下拉支持「＋ 自定义…」输入未检测到的模型名。

### 10.6 v2.2 蒸馏 skill（2026-11-06）

- 导航栏 ✳ 独立页面 + 开关；云端大模型蒸馏 soul.md + RAG 语料；
- 产物 `db/skill/<时间>/SKILL.md` + `meta.json`，永不覆盖；
- 新增 `lib/rag/skill_job.dart`、`lib/features/skill_page.dart`、`docs/skill.md`；
- 测试 236 passed（新增 8）。

### 10.7 v2.3 导入格式与分词器 skill（2026-11-06）

- 导入支持 `父文件夹/日期/当期.md` + 同目录附件（日期文件夹优先于 mtime；未引用文件也收为附件）；
- 新增 `skills/diary-segmenter/`（SKILL.md + import-format/manifest 参考 + build_diary.py）；
- 测试 239 passed（新增 3）。

### 10.8 v2.3.1 skill 接 agent（2026-11-06）

- 蒸馏 skill 的 front matter 增加 `name` / `description`（DSH 等 agent 的 catalog 需要）；
- 新增 `scripts/install-skill.ps1`：校验 front matter 后整目录安装到 `~/.dsh/skills`；
- 新增 `docs/agent-integration.md`：静态 skill / 蒸馏 skill / CLI / MCP 路线；
- 已把 `diary-segmenter` 实际装进本机 DSH，catalog 立即可见。

### 10.9 v2.4 对话问答（2026-11-06）

- 问答页从「先检索再点生成」改为直接对话：发送即先检索、再流式回答；
- 多轮上下文保留最近 6 轮；追问时交互模型先改写 1–3 条检索词，合并去重后检索；
- 回答气泡下显示来源（点击回原文），并显示本轮检索词；
- 新增 `lib/rag/chat.dart`、`Answerer.complete`、`test/rag_chat_test.dart`；测试 244 passed。

### 10.10 v2.5 Markdown 书写增强（2026-11-09）

- 数学公式：行内 `$...$`、块级 `$$...$$`，`flutter_math_fork` 渲染，失败有回退；
- Mermaid：围栏块 → 源码卡片（复制到 mermaid.live）；真实渲染因 WebView2 NuGet 依赖构建失败而推迟；
- 符号提示表：编辑器「符号与公式」，六组、支持选区包裹与占位选中；
- 外观：新增界面字体 / 编辑器字体下拉（系统字体，不打包）；主题、字号沿用；
- 测试 251 passed（新增 7）；文档 `docs/markdown.md`；
- **未做**：界面语言中/英（需要完整 i18n 改造），列为 2.6。

### 10.11 v2.5.1 表情短代码（2026-11-10）

- 内置 ~90 个常用短代码（英文 + 中文别名），预览时 `:smile:` → 😄；
- 编辑器「表情」面板：搜索、点选插入、自定义增删（覆盖内置，meta 表 `emoji_custom`）；
- 代码块/行内代码不替换；预览统一走 `applyEmoji`；
- 测试 258 passed（新增 7）。

### 10.12 v2.6 星图（2026-11-10）

- A+B 方案：周/月星座、年星团、全部星系，滚轮缩放切换尺度；
- 附件绕所属日记星公转；点星回原文；拖拽平移、复位；
- 新增 `cosmos_layout.dart`（纯几何）、`cosmos_painter.dart`（CustomPainter）、重写 `star_map_page.dart`；
- 测试 264 passed（新增 6 几何/命中，界面测试改为新视图）。

### 10.13 v2.7 模型统一 / 分词 / 记忆（2026-11-10）

- 统一模型管理：`models.json` 配置 + 角色，问答/生成/向量/分词/记忆按角色取模型；
- 分词导入：文件夹 → `segment` 模型切分 → 预览 → 新建库导入；
- 记忆对话：仅用蒸馏 skill，按库持久化 `agent/chat.jsonl`；
- 测试 279 passed（新增 11）。

### 10.14 后续开发起点

- **v1.1（打磨）**：先做 backlog A 组（单实例、`ShellExecuteW`、导出幽灵条目、导入大小上限）+ B 组体验项。
- **v2.x（RAG，本地优先）**：v2.0 索引/问答/日报/soul/界面/云端，v2.1 多轮追问与索引状态，
  v2.2 蒸馏 skill，v2.3 日期文件夹导入 + 分词器 skill，v2.3.1 skill 接 agent（DSH）。
  后续 2.4 候选：MCP server、skill 管理页；服务端化留给 v3.0。
- **v3.0（多端 + 同步）**：`services/go_api/` 按 §7.5 起步，pgvector 复用 v2.0 的索引；客户端把写入
  改为「本地库 + 同步队列」双写，`rev` / `device_id` / `deleted_at` 已预留。
- 开发命令：`scripts/verify.ps1`（analyze + test + build）、`scripts/build.ps1`（含 `--no-tree-shake-icons`）。

## 11. v3.0 / v3.1 多端移植与手写笔记方案（2026-12-18 定稿）

> 本章是 §4 迭代目标3 的展开与修订：桌面全量、移动降级、平板手机同移植；
> 手写笔记本作为新输入模态立项（v3.x）。工时为单人规划口径，不含 Go 服务端（§7.5 另计）。

### 11.1 总体决策

- 桌面端（macOS/Linux）**全量移植**，与 Windows 功能对齐；移动端（Android/iOS）**功能降级**。
- **平板与手机一起移植**：同一工程、同一产物（Android 单 APK 通吃手机/平板/折叠屏；iOS 默认 universal binary），差异只在响应式断点，不做平板专属设计（维持 §5 非目标）。
- **移植顺序**：Linux → macOS → Android（手机+平板）→ iOS。桌面两站以 90%+ 代码复用率先验证平台抽象层（secret_store / app_paths / 拖拽等回落路径真跑一遍），Android 的 UI 重构放在抽象层验证之后，降低返工风险。
- **移动端 RAG**：首发隐藏入口；云端模式列 v3.x（embedding 上云须过隐私开关）；本地索引 / embedding 始终留在桌面。

### 11.2 平台抽象层（公共前置，约 1 周）

| 耦合点 | 现状 | 方案 |
|---|---|---|
| core/system_open.dart | ShellExecuteW 通道 | 桌面已有 open/xdg-open 回落，零改动；移动端走系统分享/文档交互 |
| core/clipboard_image.dart | GDI+ 仅 Windows | macOS/Linux 用 pasteboard 类包补齐**（已落地 2026-12-21，pasteboard ^0.6.2，真机验证留移植站）**；移动端相册选择替代 |
| core/file_drop_channel.dart | WM_DROPFILES 自写通道 | 换 desktop_drop（覆盖三桌面端，删自写通道）**（已落地 2026-12-21，Dart/native 通道均已删，见 reviews/2026-12-21-desktop-drop.md）**；移动端 receive_sharing_intent 分享接收 |
| core/secret_store.dart | DPAPI via ffi，非 Windows 明文回落 | 换 flutter_secure_storage（Keychain/Keystore/libsecret/DPAPI 全覆盖）**（已落地 2026-12-21，旧 dpapi:/b64: 只读兼容 + 启动迁移，见 reviews/2026-12-21-secret-store-fss.md）** |
| core/app_paths.dart | exe 旁绿色版目录 + 目录迁移 | 桌面沿用（macOS 回退 Application Support、Linux ~/.local/share）**（核查 2026-12-21：回落链与单测已覆盖 macos/linux，无需改动）**；移动端 path_provider 沙箱、多库/换目录简化为沙箱内固定库 + 导入导出 **（移动端沙箱已落地 2026-12-23：`AppPaths.init` 走 `getApplicationSupportDirectory()/MDiary`，来源 `DataRootSource.appSandbox`，忽略位置记忆/exe 目录；设置页多库与打开目录入口隐藏）** |
| rag/llama_engine、llama_cuda、updater | llama-server.exe / CUDA / 自更新 | macOS/Linux 用现成 llama-server 构建（macOS 走 Metal）**（Linux 已落地 2026-12-22：`fetch-llama-server.sh` 下 ubuntu x64 Vulkan/CPU 预编译版随 AppImage 分发；`resolveLlamaPaths` 把二进制与可写数据根分离，模型落 `<应用数据目录>/llama/models`；CUDA 增强包仅 Windows；macOS 已落地 2026-12-22：`LlamaBackend.metal`（`llamaBackendOrder` 在 macOS 返回 `[metal, cpu]`，`--n-gpu-layers 999`），`fetch-llama-server-macos.sh` 下 macos-arm64 包放 `bin/metal/`，仅单测覆盖、实机待 Mac）**；移动端隐藏，更新走商店 **（移动端隐藏已落地 2026-12-23：`isMobilePlatform` 判 Android/iOS；首页隐藏 RAG 与 Agent 栏、不包 DropTarget；启动不跑 RAG 日常任务；设置页隐藏模型/云端/多库/快捷键/打开目录；`supportsInPlaceUpdate` 仅 Windows；`LlamaEngine.preflight` 移动端直接拒绝且入口已隐藏；`secretStorageLabel` 补 Android Keystore / iOS Keychain）** |

UI 断点（手机/平板/桌面三档）：
- < 600dp：单栏，列表 ↔ 编辑器整页切换，日历收进抽屉或顶部横滑条；
- 600–840dp：两栏（列表 + 编辑器），三级导航收侧抽屉；
- > 840dp：复用桌面三栏，星图/月历全开。
- **落地 2026-12-23**：`lib/ui/responsive.dart` 定义三档；`home_page.dart` 按档切换 compact 单栏（`compact-list-pane` ↔ `compact-editor-pane`、系统返回键先回列表、日历+三级导航进左抽屉）/ medium 两栏（列表+编辑器、日历+三级导航进右抽屉、隐藏 Agent 栏）/ expanded 原桌面三栏；`entry_editor_page.dart` 可选 `onBack` 返回按钮；「日历与三级导航」按钮在 compact/medium 头部出现；`test/responsive_test.dart` 5 测覆盖边界与三档 widget 布局。
- 星图保留：cosmos_layout 纯几何 + painter 原生可移植，滚轮缩放改 pinch；外接键盘沿用 Ctrl/Cmd 快捷键；分屏/Stage Manager 本质是窗口 resize，按 MediaQuery 响应。

### 11.3 移动端功能矩阵

- **保留**：编辑/预览/自动保存、时间轴+日历、搜索、标签、回收站、附件（相册/拍照/分享入口）、子笔记、附件组、导出（系统分享/SAF）。
- **降级**：星图（pinch 交互）、多库（沙箱内固定库）。
- **隐藏**：RAG 整页、蒸馏 skill、agent/MCP/headless 命令、自更新、拖拽/截图粘贴（由分享接收替代）。
- **落地 2026-12-23（Android 第六步）**：导出按端分流——单篇/多选批量/整库导出先在沙盒 `.export_staging/`
  暂存，再经原生 `mdiary/files` 通道（`ACTION_OPEN_DOCUMENT_TREE` + `DocumentsContract.createDocument` 递归
  拷贝）写入用户选的 SAF 目录；编辑器移动端底部栏/编辑工具菜单提供「分享 .md」（`cacheDir/share_out` 经
  `FileProvider` 调 `ACTION_SEND` 系统分享）；移动端设置页隐藏「从目录导入 .md」（待 SAF 导入通道）；
  桌面端导出链路不变。附带修设置页字体下拉框在 360dp 下的溢出（`isExpanded`），并补 release 签名配置
  （`android/key.properties`，缺省回退 debug 签名）与 `scripts/package_android.sh` 出包脚本。
- **落地 2026-12-23（Android 第七步）**：移动端恢复「从目录导入 .md」——`mdiary/files` 通道新增
  `importDirectory`（`ACTION_OPEN_DOCUMENT_TREE` + `DocumentsContract.buildChildDocumentsUriUsingTree`
  递归把所选目录树拷进沙盒 `.import_staging/`，`sanitizeFileName` 处理非法文件名），
  `AppState.importLibrary()` 移动端走该通道后复用 `markdownIo.importDirectory` 解析入库并清理暂存；
  设置页恢复入口（移动端显示所选目录导入副标题），桌面端不变。

### 11.4 触屏新功能

v3.0 首发：
1. **分享接收**：任何 App 选中文字/图片/文件 → 分享 → MDiary → 追加进今天的日记（移动端「随手收集」主入口，桌面拖拽的对等物）；
2. **拍照直入今日**：附件菜单加「拍照」，拍完 sha 入库挂到今天（image_picker）；
3. **列表手势**：左滑删除进回收站、右滑置顶、长按多选批量打标签/导出；编辑器工具栏吸键盘上方（符号面板/附件/撤销现成能力换位置）；
4. **生物识别应用锁**：local_auth（指纹/FaceID）；先做门锁，库加密（SQLCipher）仍留 v1.1；桌面端密码锁同步跟进，保持「锁」概念全端一致。

- **落地 2026-12-23（Android 第五步）**：分享接收（`mdiary/share` 通道：冷启动 `getInitialShare` / 热启动 `onShare`，
  MainActivity 接 `ACTION_SEND`/`ACTION_SEND_MULTIPLE`，`content://` 拷入 `cacheDir/incoming_share` ≤100MB；
  `importSharedContent` 把文本/附件追加进今天的日记）；拍照直入今日（`image_picker ^1.2.4`，`AppState.capturePhoto`
  + `照片-YYYYMMDD-HHMMSS.ext`，移动端底部工具栏/附件菜单入口）；列表手势与多选（移动端 `Dismissible` 右滑置顶/
  左滑回收站、长按多选全选/批量打标签/批量导出、`PopScope` 先退多选；编辑器桌面大图标换底部横向滚动工具栏
  吸键盘上方，含撤销/重做/符号/表情/附件/拍照/任务/历史）；应用锁（`local_auth ^3.0.4` + 桌面密码，加盐
  SHA-256 存 `app_meta`，`AppLockGate` 冷启动/后台切回重锁、移动端自动生物识别、桌面端密码；仅门锁不加密库，
  SQLCipher 留 v1.1；设置页「安全」分组；Android `FlutterFragmentActivity` + `USE_BIOMETRIC` +
  `Theme.AppCompat.DayNight.NoActionBar`）。测试 `touch_features_test` 7 测 + `touch_ui_test` 11 测；
  真机分享/相机/生物识别/软键盘与手势待实测。

v3.1：
5. **桌面小组件速记**：Android widget / iOS 主屏+锁屏小组件，点一下直达「今天」（home_widget 类包 + 少量原生代码）；
6. **语音附件**：record 录音 + audioplayers 播放；**不做转写**（§5 非目标不变）。

不做：手写识别（HWR，识别类非目标）、定位/天气自动元数据（离线优先 + 隐私原则）。

### 11.5 手写笔记本（v3.x，平板+笔主场景）

定位：手写是**新输入模态**（同语音附件），不是「图片编辑」；平板+笔主场景，手机应急手写，桌面配数位板顺带支持。

**存储：页级内容寻址（已定稿）**
- 笔记本 = 一个小 manifest 附件（`.ink.json`：版本、页序、每页 sha + 页标题 + 背景模板）；每页 = 独立 blob（笔画 JSON）。
- 改一页只新增该页 blob，未改动页零成本；800ms 自动保存只重写当前页（几十 KB 级），成本可接受。
- 笔画点超集：`[x, y, pressure, tiltX, tiltY, dt]` + 笔型/颜色/宽度；鼠标端 pressure=1、tilt=0，跨端打开不丢信息。
- 数据层侵入（唯一一处）：**GC 两级引用**——`referencedHashes()` 须展开 manifest 再回收，否则活页被当孤儿删掉；schema 迁移、GC、导出三处同步改，先做独立技术验证任务。
- 同步红利：页级增量同步（manifest 页序 LWW + 页 blob 按 sha 幂等上传），「chunk = 传输单位」写进同步协议文档。

**编辑与 UI**
- 应用内画布编辑（查看器体系中唯一必须内置的类型），保存走 `updateContent` 换 sha 指针；三级导航/改名/附件组/历史快照复用。
- 页缩略图条：增删、拖动重排；每页背景（空白/横线/网格）+ 页标题；缩略图 painter 现画或派生小 PNG 缓存（可重建）。
- 规模软上限 **200 页/本**，超限提示拆本。
- RAG：索引本名 + 各页标题；笔迹内容不可检索（不做 HWR），靠标题/备注兜底。

**渲染策略（已定稿）**：书写时原生引擎（手感优先），保存后统一自研 painter（一致性优先），SVG 导出以统一渲染为准；接受笔迹观感轻微端差。

**笔按端区分（已定稿）**

| 档 | 平台 | 引擎 | 能力 |
|---|---|---|---|
| 原生墨水 | iPadOS/iOS | PencilKit（PKCanvasView） | 系统防误触、双击换笔、预测触点低延迟、压感/倾斜/方位角；PKDrawing ↔ JSON 转换为该端主要工作量 |
| 原生墨水 | Android | androidx.ink（Jetpack Ink） | 低延迟原生渲染、S Pen/USI 笔、压感/倾斜 |
| Flutter 指针+压感 | Windows | pointer 事件（Windows Ink 已映射 pressure），必要时 runner 补 WM_POINTER | 压感可用，防误触靠「仅触控笔」过滤 |
| 基础档 | macOS/Linux | 纯 Dart 指针 | 鼠标/数位板基本书写，压感尽力而为 |

收口为 `InkPlatform` 接口（`mdiary/ink` 通道）：原生端负责输入采集 + 书写中实时渲染，落笔转统一 JSON；静态显示与 SVG 导出走同一 painter。

**导出**：正文引用具体页 `![](assets/<sha>-p<N>.svg)`；整本导出 = 每页一个 SVG + 索引 .md。整本合成 PDF 仍守 §5 非目标，记为候选。

**分期**（叠在平板移植之上，合计 5–7 周）：
- P1（纯 Dart，Windows 鼠标可验收）：manifest 格式 + GC 改造 + 多页 UI + 统一渲染/SVG 导出，2–3 周；
- P2：PencilKit 接入 + PKDrawing 转换，1–2 周（含真笔延迟实测）；
- P3：androidx.ink 接入，1–2 周；Windows Ink 压感润色顺带。
- P1.5：board 无限画布 UI，约 +1 周（`mode` 字段在 P1 格式里定死）；星图集成约 1 周，依赖 P1 编辑器，可与 P2 并行。

**board 模式（无限画布，2026-12-18 登记）**
- 与多页笔记本同一格式家族：manifest 加 `mode: "pages" | "board"`；board 页尺寸 `bounds: auto`（无边界），翻页导航换成平移缩放，其余字段不变。
- 存储：board 先按单页 blob 存（白板通常远小于 200 页笔记本，自动保存整板重写可接受）；空间分块（四叉树 tile 各自成 blob）预留字段，不进 MVP。
- 引擎端差：androidx.ink 原生支持相机变换，Android board 无损；PencilKit 的 PKCanvasView 是固定画布区域，board 需视口同步，iPad board 可能先降级为「原生采集 + 统一渲染」（延迟优势打折），pages 模式不受影响——列入 P2 真笔实测项。
- 交互/性能：移动端 pinch 平移 + 低缩放笔画抽稀（LOD）+ 视口裁剪 + Picture 缓存；PC 滚轮缩放 + 拖拽。同一 painter，不同细节阈值。
- Apple 无边记（Freeform）无开放笔迹格式（仅导出 PDF/图片），不做往返互通；其导出物可当普通附件导入。

**星图集成（2026-12-18 登记）**
- 现状：`CosmosOrbit`「只画，不参与命中」，`hitTest` 只匹配日记星——附件星目前点不了，属新功能而非接线。
- 布局层暴露附件节点坐标（相位的函数），`hitTest` 扩展附件命中类型；放大到一定级别后轨道停转，解决「点移动靶」手感。
- 点击路由：附件星 → 手写本进应用内编辑器，其他类型暂维持系统打开；长按菜单「打开 / 编辑 / 定位到日记 / 导出 / 设组」。
- 组可视化：同组附件点同色环/连线（tags 现成）；点组环 → 复用 `_openAttachmentGroup` 选文件弹窗 → 进查看/编辑，与正文 `[[组:名]]` 行为一致。
- 编辑闭环：`updateContent` 只换 sha、`attachment.id` 不变 → 星图节点身份不漂移，state 通知重建 layout 即可。

### 11.6 排期与工时汇总（单人，不含 Go 服务端）

| 阶段 | 内容 | 估算 |
|---|---|---|
| 公共前置 | 平台抽象层收口（§11.2） | ~1 周 |
| Linux | AppImage 打包、libsecret、字体路径 | ~1 周 **（已完成 2026-12-21/22：脚手架+构建+AppImage+位置记忆+字体回落+libsecret 实测+内置 llama 引擎）** |
| macOS | 移植 + 签名公证（开发者账号 $99/年、沙箱 entitlements） | 1–2 周 **（2026-12-22 起：`macos/` 脚手架入库、Metal 后端、下载脚本、Ctrl/Cmd 主修饰键、菜单精简、平台分支复查、`package_macos.sh` 出包脚本（zip/dmg/重签名）；构建/签名/实机待 Mac）** |
| Android | 手机+平板：响应式三档、触摸交互、SAF 导出、分享接收、触屏首发四项（§11.4） | 3–4 周 + 平板断点 ~1 周 **（2026-12-23 起步：`android/` 脚手架入库（MDiary / com.mdiary.mdiary / minSdk 24 / INTERNET / wrapper 入库）、`android_scaffold_test` 平台中立 4 测；Arch WSL 装 JDK17 + Android SDK 36 后首次 `flutter build apk --debug` 通过（169MB，包名/版本/ABI/权限校验通过），AGP 升 9.1.1、jvmargs 降 4G/1G；移动端平台回落层落地（`path_provider` 沙箱数据目录 `appSandbox`、隐藏 RAG/Agent/模型/多库/快捷键/打开目录、不跑 RAG 日常后台任务、llama 移动端拒绝、`secretStorageLabel` 补 Android/iOS）；响应式三档断点落地（`lib/ui/responsive.dart` + `home_page.dart`：<600 单栏列表↔编辑/系统返回回列表/抽屉日历与三级导航、600–840 两栏列表+编辑/右抽屉隐藏 Agent、>840 原三栏；`entry_editor_page.onBack`；`responsive_test` 5 测）；触屏首发四项落地（分享接收 `mdiary/share` + Android 原生 `ACTION_SEND`/`ACTION_SEND_MULTIPLE`；`image_picker` 拍照直入今日；移动端列表右滑置顶/左滑回收站/长按多选批量标签与导出 + 编辑器底部工具栏吸键盘上方；`local_auth` 生物识别与桌面密码应用锁 `AppLockGate` + 设置页「安全」分组，仅门锁不加密库；`touch_features_test` 7 测 + `touch_ui_test` 11 测）；第六步落地 SAF 导出/系统分享与 `package_android.sh` 出包脚本；第七步落地移动端 SAF 目录导入（`mdiary/files` 通道 `importDirectory` + 沙盒 `.import_staging` 暂存 + `AppState.importLibrary` 复用 `markdownIo.importDirectory`，设置页恢复「从目录导入 .md」）；正式 keystore、真机安装验收待做）** |
| iOS | 复用 Android 成果 + 审核风险 | 2–3 周 |
| 手写 P1–P3 | §11.5 | 5–7 周（v3.x，可与同步并行） |
| v3.1 | 小组件速记 + 语音附件 | 1–2 周 |

注：估算为规划参考非承诺；每日 job「启动补跑」模型移动端仍成立，但须容忍进程被杀。

### 11.7 验收补充

- 真笔延迟与防误触实测（iPad/Android 各一台真机 + 真笔）；
- 跨端打开保真：同一笔记本在原生端与统一渲染端观感差异可接受、信息不丢；
- GC 两级引用回归：删本/删页/回收站恢复后无活页误删、无孤儿泄漏；
- 移动端分享接收、拍照入库、生物识别锁、SAF 导出逐项手工验收；
- 测试矩阵：手机 / 平板竖屏 / 平板横屏 / 分屏 resize 四形态。

## 12. 全新开发阶段总览（2026-12-18）

### 12.1 真实基线（v1.0.0.0）

- **版本重置**：内部 2.x 迭代（至 v2.18）累积并入 v1.0.0.0 发布（commit `3247c2a`），历史发布说明在 `docs/_archive/`。当前 pubspec `1.0.0+0`、Runner.rc `1,0,0,0`、README 徽章 1.0.0.0。
- **能力快照**（以 README 与 2026-12-11 AI 审计为准，§10 已过期）：
  - 写作：渲染分块就地编辑、KaTeX/Mermaid/代码着色/Callout/表情、交互模块（todo/记账/阅读）、专注模式、独立撤销栈、长文懒渲染；
  - 组织：三级导航覆盖层 + 月历、`[[wiki]]` 库级互链/反链/`![[嵌入]]`、`[[组:名]]`、FTS5 中文检索、标签改名合并、星图（年/月/周）；
  - AI：内置 llama.cpp（CUDA→Vulkan→CPU 自动探测，CUDA ~915MB 按需下载），模型按需下载（hf-mirror、断点续传）；RAG 问答（简答/详答 + 来源快照）/日报/soul；Agent 助手（会话隔离、slash 命令、技能目录、权限三档、工具卡片、可停止）；学习计划/分词导入/蒸馏人设；MCP server；
  - 数据与安全：附件字节入库（单文件 500MB 可配）、历史版本（10 分钟粒度）、备份还原、ZIP64 整库导出、多库切换合并、托盘/单实例/窗口记忆、检查 + 自动更新、MSI + zip 双包。
- **质量**：v1.0.0 基线 625 测试（docs/development.md）；管线优化新增 2 个测试（MCP 分页、agent 截断），验证结果见 §12.4 落地记录。
- **AI 审计遗留**（2026-12-11，能力扩展非缺陷）：P2-3 健康度 TTFT/tokens、P2-4 角色级探测、P2-5 图片 OCR/sqlite-vec/rerank、P2-7 按功能云端授权、P2-8 应用内评测。

### 12.2 版本管理（新规，2026-12-18）

| 段 | 含义 | 触发 | 动作 |
|---|---|---|---|
| A | 主版本 | 破坏性/架构变更 | 手动 |
| B | 功能线 | 里程碑（如多端、手写） | 手动 |
| C | 发布号 | **云端同步发布** | +1，D 归零，tag `vA.B.C.D` + Release 资产 |
| D | 本地构建号 | **本地提交** | +1，不打 tag |

- 映射：pubspec `A.B.C+D` → Runner.rc `FLUTTER_VERSION_*` 自动继承；README 徽章同步。
- 门槛分级：本地提交 = analyze + test（跳过 build/smoke）；云端发布 = 全量 verify + package + MSI + smoke。（已落地：`verify.ps1 -Local`）
- 桌面端实机待验项（macOS M1–M19 / Linux L1–L6 / Windows W1–W5）统一登记在 `docs/manual-test-desktop.md`，云端发布门槛与 Mac 真机验收时逐条打勾回填。
- 自动化：`scripts/bump.ps1 -Local / -Release`（已落地，支持 `-DryRun`；同步 pubspec / app_info / README / Runner.rc，不自动 commit/tag）。

### 12.3 开发队列

1. **像素主题包接入（最先做，2026-12-18 登记）**：用户自研 Flutter 像素主题包接入 MDiary 主题体系。
   - 目标：设置 → 外观新增像素主题选项，与现有主题/字号/界面字体/编辑器字体设置共存；星图、三级导航等自绘组件配色适配。
   - 字体：暂用缝合像素字体，后续自造全量像素字体；保留字体回落链，不破坏中文可读性。
   - 前置：包路径/名称与 API 形态（ThemeData / ThemeExtension / 组件库）待提供；拿到后定接入方案（path/git 依赖 + 主题映射）。
   - 验收：主题切换不破坏可读性；像素字号档位与等宽对齐；星图等自绘组件无配色冲突。
2. **§11 多端移植**：公共前置 → Linux → macOS → Android（手机+平板）→ iOS；
   - 公共前置（§11.2）**已落地 2026-12-21**：secret_store → flutter_secure_storage（旧密文启动迁移）、desktop_drop 替换自写拖拽、clipboard_image 补 macOS/Linux（pasteboard）、app_paths 核查无需改动；
   - **Linux 站已起步 2026-12-21**：Arch WSL 3.50.3 环境，`linux/` runner 脚手架已入库，首个 `flutter build linux --release` 通过（32MB bundle），WSLg 实测可运行；Linux 跑 260 个平台中立测试全过（57 个测试文件 `@TestOn('windows')` 不在 Linux 跑，属设计）。`scripts/package_linux.sh` 已能出 **AppImage（12.6 MB）** 并在 WSLg 下试跑通过，数据目录自动回落 `~/.local/share/MDiary`；位置记忆文件在 macOS/Linux 改放 `<应用数据目录>/MDiary/`（AppImage 下「更改数据目录」可用）；字体回落链与设置页候选按平台区分（Linux 默认编辑器字体 `Noto Sans Mono CJK SC`）。libsecret/gnome-keyring 实测通过（2026-12-22，Arch WSL：写入→新进程读回→释放；keyring 未启动时 gdbus 预检直接降级，不卡死）。内置 llama 引擎落地（2026-12-22）：`scripts/fetch-llama-server.sh` 取 llama.cpp b13589 ubuntu-x64 CPU 版（Arch WSL 无 libvulkan，探测为 CPU），`package_linux.sh` 自动随包打进 AppImage（`usr/mdiary/llama/`，13.1 → 30.2 MB，--smoke 10 秒存活）；`resolveLlamaPaths` 把二进制根与可写数据根分离（Linux 模型落 `~/.local/share/MDiary/llama/models`）；真机用引擎代码 + 1.2 MB 玩具 GGUF 实测：`ensure` 86ms 就绪、`/v1/chat/completions` 200 返回正文、`stopAll` 干净退出（并修掉 kill 后残余输出写已关闭日志 sink 的未捕获异常）。补装 Vulkan（vulkan-icd-loader/tools/dzn/swrast）后二次实测：探测 `[vulkan, cpu]`，dzn 驱动经 D3D12 认出宿主 GTX 1660 Ti，ensure 自动选 Vulkan（4.1s，补全 200）；模拟 Vulkan 启动失败 0.9s 降级 CPU 仍 200；AppImage 带双后端 41.2 MB 试跑 10 秒存活。**Linux 站完成**。**macOS 站已起步 2026-12-22**（无 Mac 构建机，先做不依赖 Xcode 的部分）：`macos/` 脚手架（`flutter create --platforms=macos` 模板定制：MDiary / com.mdiary.mdiary / macOS 12.0 / 窗口 1280×820 最小 720×520 / entitlements 关沙盒留 network.client）；`lib/core/platform_keys.dart` 统一主修饰键（macOS 认 ⌘ 兼容 Ctrl，替换 5 处 `isControlPressed`）；`LlamaBackend.metal` + `llamaBackendOrder()`（macOS `[metal, cpu]`、`--n-gpu-layers 999`、失败降级 CPU，单测覆盖）；`scripts/fetch-llama-server-macos.sh`（macos-arm64 b13590 包 17.1 MB→35 MB，`bin/metal/llama-server` + dylib，Arch 实测下载解压布局）。第二步（2026-12-22）：主修饰键改用 `defaultTargetPlatform`（`TargetPlatform`），测试可用 `debugDefaultTargetPlatformOverride` 切 macOS 跑界面级 ⌘ 用例（`macos_shortcuts_test` 平台中立 5 测；undo/zen/app_widget 各补 macOS 用例，并断言 Windows 不认 ⌘）；界面快捷键文案按平台显示 `⌘Z`/`⌘⇧Z`/`⌘Enter`（编辑器菜单与 tooltip、首页搜索/空库提示、设置页快捷键列表）；设置页引擎说明按平台区分（macOS `Metal → CPU`）。第三步（2026-12-22）：精简 `MainMenu.xib`（删掉模板里无 action 的 `Preferences…` 与 Flutter 不响应的 Undo/Redo、Paste and Match Style、Delete 及 Find/Spelling/Substitutions/Transformations/Speech，共 10 个顶级项；Edit 只留 Cut/Copy/Paste/Select All，保留 About/Services/Hide/Quit、Enter Full Screen、Minimize/Zoom/Bring All to Front；`macos_menu_xib_test` 平台中立 3 测静态守卫）。第四步（2026-12-22，平台分支复查修补）：应用内自更新改为仅 Windows（`supportsInPlaceUpdate`，macOS/Linux 不自动检查、设置页不显示「检查更新」、避免弹 Windows zip）；设置页密钥加密文案按平台 `secretStorageLabel`（macOS 钥匙串 / Linux libsecret / Windows DPAPI）；`hostPlatformKey` 统一平台键；启动失败页数据目录走 `AppPaths.platformDataDir`（不再拼 Windows 反斜杠路径）；llama `preflight` 缺二进制提示按平台（macOS 提示 `fetch-llama-server-macos.sh` 与 `metal/cpu`）；`platform_branches_test` 平台中立 4 测 + `llama_paths_test` macOS preflight 1 测。第五步（2026-12-23）：新增 `scripts/package_macos.sh`（build → `ditto` 复制 `.app` → 随包 `dist/llama-macos/bin/{metal,cpu}` 到 `Contents/MacOS/llama/` → 去隔离 → `codesign --force --deep` 重签（默认 ad-hoc，`--sign` 可传 Developer ID 走 hardened runtime+时间戳）→ `ditto -c -k` 出 zip → `hdiutil` 出 dmg（含 Applications 链接）→ SHA256 追加）；Arch 仅做 `bash -n` 与 `--help`/非 Darwin 拦截验证，实跑待 Mac。**Android 站已起步 2026-12-23**：`flutter create --platforms=android --org com.mdiary --project-name mdiary .` 生成 `android/` 脚手架（24 文件）并定制：应用名 `MDiary`、`applicationId`/`namespace` `com.mdiary.mdiary`（对齐 macOS Bundle ID）、`minSdk = flutter.minSdkVersion`(24) / `targetSdk`/`compileSdk` 36、`versionCode/versionName` 继承 pubspec、Kotlin/JVM 17；主 manifest 加 `INTERNET` 权限（本地 llama 127.0.0.1 与模型下载/云端模型都需要）；去掉模板 `android/.gitignore` 对 `gradlew`/`gradlew.bat`/`gradle-wrapper.jar` 的忽略让 wrapper 入库；`local.properties`/`GeneratedPluginRegistrant.java`/`key.properties`/`*.jks` 仍忽略；`flutter create` 把 `.metadata` 覆盖成只剩 root+android，已还原并手动补 android 条目（web/linux/macos 保留）；删除模板 `test/widget_test.dart`、还原 `pubspec.lock`。插件侧 `sqlite3_flutter_libs`/`flutter_secure_storage`/`file_picker`/`desktop_drop`/`pasteboard` 都已声明 Android 支持。新增 `test/android_scaffold_test.dart` 平台中立 4 测静态守卫。构建环境：Windows 仍无 JDK/SDK；Arch WSL 已装 `jdk17-openjdk` + Android SDK（cmdline-tools 13114758、platform-tools、platforms 34/35/36、build-tools 36.0.0/36.1.0、CMake 3.22.1），`flutter build apk --debug --no-tree-shake-icons` 通过：`app-debug.apk` 169,065,602 字节，`com.mdiary.mdiary` / versionCode 18 / versionName 1.0.0 / compileSdk & targetSdk 36 / `INTERNET` / ABI arm64-v8a+armeabi-v7a+x86_64 / 调试签名校验通过。首建失败于 Arch Flutter 3.50.3 要求 AGP ≥ 9.1.1（模板 9.1.0），已升 `settings.gradle.kts` 到 9.1.1；`gradle.properties` jvmargs 从 8G/4G 下调为 4G/1G/256m 适配 8GB WSL 内存（Arch 机器上第一次 13 分钟失败在插件校验，第二次 11 分钟成功；`~/.gradle` 5.1GB、SDK 3.1GB）。Flutter 3.50.3 对 Gradle 9.3.1 有「将弃用，建议 ≥9.5.0」告警（未阻断，待后续升级复验）；Arch `pub get` 会改写 `pubspec.lock`，构建后已还原。release 签名 keystore、真机安装启动、响应式三档/触摸/SAF/分享接收/触屏四项均待后续。移动端平台回落层（2026-12-23 第三步）：`platform_keys.dart` 补 `android`/`ios` 平台键与 `isMobilePlatform/isDesktopPlatform`；`AppPaths` 移动端走 `path_provider` `getApplicationSupportDirectory()/MDiary`（新增 `DataRootSource.appSandbox`，忽略位置记忆/exe 目录，`locationDirectory` 为 null，沙箱不可写才退临时目录）；`main.dart` 移动端不包 DropTarget、不跑 RAG 日常后台任务；首页隐藏 RAG 按钮与 Agent 栏；设置页隐藏模型/隐私与云端/切换新建库/导入新库/合并库/快捷键/在资源管理器中打开（附件缓存菜单只留清空）；`llamaEngineSupportedOnPlatform` 移动端为 false、`preflight` 直接拒绝；`secretStorageLabel` 补 Android Keystore / iOS 钥匙串；`pubspec.yaml` 直接依赖 `path_provider ^2.1.7`。新增平台中立 `mobile_platform_test.dart` 6 测 + `platform_branches_test` 扩五端 + `app_widget_test` 新增 Android 入口隐藏 1 测。真机沙箱读写/Keystore/布局触摸仍待测。响应式三档断点（2026-12-23 第四步）：新增 `lib/ui/responsive.dart`（`LayoutWidth.compact/medium/expanded`、`layoutWidthFor(<600 / 600–840 / >840)`、`mediumListPaneWidth` 240–320）；`home_page.dart` 按档切换——compact 单栏列表页↔编辑器整页切换（`PopScope` 系统返回键先回列表，日历+三级导航收左侧 `Drawer`，头部「日历与三级导航」按钮），medium 两栏列表+编辑器（右 `endDrawer` 收日历+三级导航，不显示 Agent 栏），expanded 原桌面三栏与 Agent；列表点条目/新建/星图回落/命中子笔记在 compact 自动进编辑；`entry_editor_page.dart` 新增可选 `onBack`（`editor-back-to-list`）；`test/responsive_test.dart` 5 测（纯函数 2 + 360x720/800x700/1280x820 widget 3），`ai_assistant_test` 桌面用例设 1280x820 视口。真机触控/横竖屏切换、触摸交互、分享接收、触屏四项待做。Android 第六步（2026-12-23）：SAF 导出与系统分享导出落地——新增 `lib/core/mobile_files.dart`（`MethodChannel('mdiary/files')`，`exportDirectory`/`shareFile` 异常静默）、`AppState` 注入 `safDirectoryExporter/systemFileSharer` 并新增 `exportCurrentToSaf/shareCurrentEntry/exportEntriesToSaf`，整库导出移动端走 `.export_staging/` 生成 zip 后经 SAF 拷贝、移动端不提供目录导入；编辑器底部栏 `mobile-share-button` + 菜单「分享 .md」、菜单「导出为 .md」/多选批量导出/设置整库导出在移动端走 SAF；`MainActivity.kt` 注册 `mdiary/files` 通道（`registerForActivityResult(StartActivityForResult)` 拉起 `ACTION_OPEN_DOCUMENT_TREE`，`DocumentsContract.createDocument` 递归拷贝目录，`shareFile` 拷入 `cacheDir/share_out` 经 `FileProvider` + `ACTION_SEND` chooser），Manifest 加 `FileProvider` + `res/xml/file_paths.xml`；`build.gradle.kts` 读取 `android/key.properties`（四项齐全用正式签名，否则回退 debug 签名）；新增 `scripts/package_android.sh`（release APK 默认同时出 AAB，`--no-aab/--skip-build/--skip-pub-get/--require-signing`，`apksigner`/`aapt2` 校验后拷到 `dist/MDiary-<版本>-android.{apk,aab}` 并追加 SHA256）；新增平台中立 `mobile_files_test` 3 测、Windows `mobile_export_test` 8 测（状态 5 + 移动界面 3）；`android_scaffold_test` 扩 FileProvider/文件通道/签名配置/出包脚本守卫；顺手修设置页字体下拉框 360dp 溢出（`isExpanded: true`）。待做：正式 release keystore（需用户拍板/生成并保管，不入库）、真机安装与导出/分享/导入验收。Android 第七步（2026-12-23）：移动端 SAF 目录导入落地——`lib/core/mobile_files.dart` 增 `SafDirectoryImporter` 与 `MobileFilesChannel.importDirectory`（`MissingPluginException`/`PlatformException` 静默）；`MainActivity.kt` `mdiary/files` 通道增 `importDirectory`，复用 `safTreeLauncher` 的 `ACTION_OPEN_DOCUMENT_TREE`，`copyTreeToDirectory` → `copyTreeChildren` 用 `DocumentsContract.buildChildDocumentsUriUsingTree` + `query` 递归把目录树拷进应用沙盒暂存目录（`sanitizeFileName` 处理非法名，取消回 null、失败回 false）；`AppState` 注入 `safDirectoryImporter`、暂存收拢为 `_createStagingDir` 并新增 `.import_staging`，`importLibrary()` 移动端经 SAF 暂存后复用 `markdownIo.importDirectory` 解析入库并 `finally` 清理，桌面端不变；设置页移动端恢复「从目录导入 .md」（副标题说明所选目录递归导入，重复跳过）；测试 `mobile_files_test` 4 测（+1）、`mobile_export_test` 9 测（+1，移动端导入循环/重复跳过/取消清理 + 设置页恢复导入并走 SAF）、`android_scaffold_test` 增导入静态守卫；待做：真机 SAF 树遍历/大目录/重名覆盖实测，原生拷贝当前无总量上限且任一文件失败整体返回 false。待 Mac：xcodebuild/签名公证、Keychain/pasteboard/拖拽/Metal 实机验证；
3. **§11.5 手写**：P1（格式+GC+多页+统一渲染）→ P1.5 board → P2 PencilKit → P3 androidx.ink；星图集成与 P2 并行；
4. **候选未立项**：附件稳定性包（大文件后台 isolate/分段事务、pathFor 异步、缓存 LRU、完整性校验）、全局附件页、窗口内查看器 P1（暂缓）。

已完成：管线对齐四包（2026-12-18，见 §12.4 落地记录）。

### 12.4 管线审计与落地记录（2026-12-18 对齐全选，已落地）

**时间侧（已落地）**
- verify.ps1 加 `-Local`：本地提交只跑 analyze + test；云端发布维持全量门槛；
- gen_skill_prompts：SKILL.md 内容未变则跳过 dart run（本次验证已命中跳过）；
- pub get 去重：verify 向 build.ps1 传 `-SkipPubGet`；
- check-commits.ps1：每条提交一次 `--all-match` 判五段齐全，不合规才逐段定位（10 条全合规时进程创建 51 → 11）；
- smoke.ps1：只终止与测试 exe 同路径的 mdiary 进程，不再误杀运行中的实例（本地门槛不跑冒烟，改动待下次发布门槛实跑）。

**Token 侧（已落地）**
- MCP `get_entry`：正文默认分页 6000 字符，`max_chars=0` 取全文，`offset` 续读；返回 `body_total_chars / body_offset / body_truncated / body_next_offset`，schema 与描述同步；
- `search_diary` k 上限 50 → 20；
- agent_loop 工具结果：1500 硬截 → 头 1100 + 尾 400 + 显式「已截断 N 字符」标记；
- headless `cmd-*.json` 保留最近 50 份，超出顺带清理（被占用跳过）。

**清理**
- 已删 log 目录 ollama-pull.log / .err（~6MB 死日志）；
- **审计更正**：fetch-llama-server.ps1 不是遗留——它是内置引擎后端（cpu/vulkan）下载/组装工具，package.ps1 的前置依赖，保留。

**已确认不浪费**：每日摘要按条目调用；web_fetch 有 3000 字符上限；tools/wix 已 gitignore；model_stats 有轮转。

**验证记录（2026-12-18）**
- `verify.ps1 -Local`：analyze 0 issue（57.1s）+ **631 测试全过**（~48s，含新增 2 个：MCP 分页、agent 结构化截断）；提示词跳过命中；
- `bump.ps1 -Local / -Release -DryRun` 输出正确；`-Local` 真实写入 → `app_version_test` 通过 → 已还原；
- `check-commits.ps1 -Count 5`：全部 OK。
- 审查单：`docs/reviews/2026-12-18-pipeline-optimization.md`。
