# MDiary 架构设计（v2.8.2）

> 对应需求：`docs/project.md`。本文覆盖当前代码（v2.8.2+，含 HEAD 上两个未发布提交），
> 取代 v1.0 版架构文档（历史见 Git 与 `docs/release-notes-*.md`）。
> 文档地图与开发入口见 `docs/README.md`；数据库细节见 `docs/schema.md`。

## 1. 总体形态

**本地优先（local-first）的 Windows 桌面 Markdown 日记应用 + 内嵌 RAG / AI 子系统。**

- 日记以 Markdown 明文保存，**本地 SQLite 是唯一真源**，磁盘 `.md` 只是导出物（避免双真源，project.md R2）。
- 附件按内容哈希（sha256）去重，**字节存进数据库**，磁盘目录只是可重建的缓存。
- RAG 产物放独立索引库与生成物文件，**可由日记库重建**，不污染真源。
- AI 默认全本地（内置 llama.cpp 引擎）；云端模型需显式开启，API Key 用 Windows DPAPI 加密；**向量索引始终本地**。
- monorepo：当前只有 `apps/client_flutter/` 一个可交付物；`services/go_api/`、`infra/` 留给 v3.0。

技术栈刻意极简（pubspec 仅 9 个直接依赖）：Flutter stable + Dart 3、手写 SQL（`sqlite3` 2.x）、
内置 `ChangeNotifier` 状态管理、`Navigator` 路由、`flutter_markdown_plus` 渲染。
刻意不引入 Riverpod / drift / go_router / shared_preferences 等——每多一个依赖就多一类首编失败面（偏差登记见 §10）。

## 2. 分层与目录

```
apps/client_flutter/
  lib/
    main.dart                 组装根：AppPaths → 日志 → 库迁移 → AppDatabase → 仓储 → AppState
                              → runApp；启动失败兜底页；5 秒后后台 RAG 流水线
    app.dart                  MaterialApp + AppScope（InheritedNotifier）+ 主题
    core/                     平台与基础设施
      app_paths.dart          数据目录解析（绿色版 exe 同目录；不可写逐级回退；MDIARY_HOME 覆盖；
                              mdiary-location.txt 记住用户改过的位置；多库 libraries.json）
      app_logger.dart         错误日志（logs/error.log，>1MB 轮转）
      clipboard_image.dart    剪贴板截图（Windows runner GDI+ 编码 PNG；macOS/Linux 走 pasteboard 包）
      system_open.dart        系统默认程序打开（Windows ShellExecuteW 通道，回落 rundll32/open/xdg-open）
      secret_store.dart       API Key 存平台安全存储（flutter_secure_storage；旧 dpapi:/b64: 只读兼容）
      emoji.dart              表情短代码表（~90 内置 + 自定义，存 app_meta）
      theme.dart / formatters.dart / ids.dart
    data/                     仓储层（UI 不写 SQL，所有写操作走这里）
      database.dart           sqlite3 连接、PRAGMA、user_version 迁移（当前 schema v2）、
                              迁移前 VACUUM INTO 快照、只读 inspect（导入库校验）
      models.dart             Entry / Attachment 不可变模型
      entry_repository.dart   条目读写（唯一写入路径；v3.0 同步队列的切面）
      attachment_repository.dart / attachment_store.dart
                              附件索引 + 内容寻址字节库（attachment_blobs）+ 磁盘缓存 + GC
      tag_repository.dart     标签多对多（含孤儿标签清理）
      meta_repository.dart    app_meta 键值配置
      markdown_document.dart  front matter 解析/生成、文件名规范化（纯函数）
      markdown_io.dart        .md 导出/导入（附件搬运、按路径+内容 hash 去重）
      data_root_migration.dart 数据目录迁移：逐文件复制 + 大小校验 + 失败回滚
    state/
      app_state.dart          界面态（列表/选中/草稿/日历/标签/回收站）+ 组装根 + LibraryHost；
                              对下面三个控制器同名委托 + notify 转发（页面调用点不变）
      model_settings.dart     ModelSettingsController：RAG 设置/models.json/云端/角色补全/生成器
      rag_controller.dart     RagController：索引/问答/日报/档案/蒸馏/记忆/agent/分词计划（按库 rebind）
      library_controller.dart LibraryController + LibraryHost：切换/导入/合并/备份/压缩/缓存（编排+宿主回调）
      appearance.dart         外观独立 ChangeNotifier（主题/字体/字号）：MaterialApp 只监听它，
                              输入等高频 notify 不重建整树；纯值 notifier，持久化在 AppState
      app_scope.dart          InheritedNotifier，页面经 AppScope.of(context) 取 AppState
    features/                 页面（只通过仓储/服务触达数据）
      assistant/              Agent 助手右抽屉：store(多会话)/drawer(单对话流)/cards(工具卡片)
      home_page.dart          双栏：月历+列表 / 编辑区；导航 4 常用 +「更多」菜单；快捷键
      entry_editor_page.dart  标题/正文/工具栏/附件条/标签/预览
      child_note_page.dart    附加 md 笔记的应用内编辑（v2.8）
      rag_page.dart           RAG ✦：问答 / 日报 / 档案 三页签
      star_map/               星图：cosmos_layout（纯几何）+ cosmos_painter + 页面（v2.6 重写）
      segment_page.dart       分词导入（文件夹 → 模型切分 → 预览 → 新建库导入）
      skill_page.dart         蒸馏 ✳（v2.8 起：生成预览 → 确认保存）
      agent_page.dart         Agent 设置（步数上限、工具权限、运行日志）
      memory_page.dart        记忆对话（skill 人设；v2.8.2 起可选预设/最新/指定 skill）
      trash_page.dart / settings_page.dart
    ui/                       可复用组件
      markdown_editor.dart    编辑器：语法高亮（正则级）、逻辑行号、软换行、自动配对、
                              续列表、Tab 缩进、Ctrl+F 查找替换、大纲、Ctrl+P 命令面板
      markdown_view.dart      渲染 + 本地附件解析 + 附件名彩色标签
      markdown_extras.dart    数学公式（flutter_math_fork）、Mermaid 源码卡片、表情替换
      month_calendar.dart / emoji_picker.dart / symbol_palette.dart / widgets.dart
    rag/                      AI 子系统（独立于日记数据层，见 §6）
      agent_loop.dart         受限 ReAct 工具循环（MCP agent_ask 与应用内助手共用）
  tool/                       CLI：rag_search / rag_daily / rag_report / rag_soul / mcp_server
  test/                       单测 + 真实 SQLite 集成测试（v2.8.2：297 passed）
```

**依赖纪律**（v1.0 定下，至今执行）：
1. UI 不写 SQL；`features` 不直接持有 `AppDatabase`，只经 repository / service。
2. 所有写操作走仓储单一路径——v3.0 换「本地库 + 同步队列」双写时只改这一层。
3. 纯逻辑（front matter、星图几何、切片器、RRF 融合）与 IO 分离，直接单测。
4. `main.dart` 是手动依赖注入的组装根，无 DI 框架；`AppState` 暴露 override 参数
   （embedder / summarizer / answerer / distiller / memory、segment completer）供测试替换。

## 3. 启动流程（main.dart）

```
AppPaths.init() → loadLibrary()（读回上次选中的库）
→ AppLogger.install()（回退目录要留痕）
→ migrateLegacyDatabaseLayout()（根目录旧库搬进 db/，幂等）
→ AppDatabase.openDefault()（PRAGMA + 迁移前快照 + user_version 迁移）
→ 仓储 + AttachmentStore（backfillFromFiles：v1 磁盘附件回填进库，幂等）
→ AppState(...) → bootstrap()
→ autoBackupIfDue()（每天首启 VACUUM INTO，保留 7 份，失败不挡启动）
→ runApp(DropTarget(MDiaryApp))：desktop_drop 拖拽附件挂到当前日记（三桌面端）
→ 延迟 5 秒后台：DailySemanticJob（增量索引+摘要）→ ReportJob.runIfDue（补日报）
  → SoulJob.runIfDue（到期更新 soul.md）；模型不可用则跳过，不影响日记功能
```

任何一步抛错 → 错误落盘 + `_StartupFailureApp` 兜底窗口（告知数据目录、日志位置、
`MDIARY_HOME` 自救方法）。**启动失败也要有窗口**是绿色版桌面应用的容错底线。

## 4. 数据架构

### 4.1 存储布局

数据目录默认 `<exe 目录>\MDiaryData\`（绿色版，整目录拷走即搬家）；exe 目录不可写时
依次回退 `%APPDATA%\MDiary` → 系统临时目录（首页常驻提示实际目录）；`MDIARY_HOME` 可覆盖；
用户在设置页换过目录则记在 `<exe 目录>\mdiary-location.txt`。

```
<数据目录>/                        # 全局（不随库切换）
  settings.json                   # 旧 RAG 模型设置 + skill_enabled 等（Key 为 DPAPI 密文）
  models.json                     # 统一模型配置：profiles + roles（v2.7，见 §6.5）
  agents.json                     # 内置 agent 权限与步数（v2.7.1）
  libraries.json                  # 当前库 + 最近用过的库
  libraries/<名字>/               # 「导入新库」的副本
  attachments/                    # 附件磁盘缓存（按 sha 前两位分桶，可重建、可一键清空）
  logs/error.log                  # >1MB 轮转为 .old
<库目录>/                          # 一个目录 = 一个库（默认 <数据目录>/db）
  mdiary.sqlite                   # 日记主库（含附件字节）
  backups/                        # 每日自动备份（VACUUM INTO，保留 7 份）
  rag/index.sqlite                # RAG 索引库（可删掉重建，不备份）
  rag/reports/YYYY-MM-DD.md       # 日报可读副本（随库备份）
  rag/soul.md (+ .bak)            # 灵魂档案（随库备份）
  db/skill/<时间戳>/SKILL.md + meta.json   # 蒸馏产物，每次新目录、永不覆盖
  agent/chat.jsonl                # 记忆对话历史（按库独立）
  agent/runs.jsonl                # agent 运行日志（只记结果摘要，不记正文）
```

### 4.2 日记主库（schema v2，详见 docs/schema.md）

连接参数：`journal_mode=WAL`、`synchronous=NORMAL`、`foreign_keys=ON`。
迁移：`PRAGMA user_version` 递增 + 单事务；**升级前 `VACUUM INTO` 快照，备份失败宁可拒绝启动**。

| 表 | 说明 |
|---|---|
| `entries` | id(uuid) / title / body_md / entry_date / created_at / updated_at / **rev / device_id / deleted_at**（v3.0 同步预留）/ pinned |
| `attachments` | 日记 → sha256 的索引关系（entry_id 外键 CASCADE） |
| `attachment_blobs` | **附件字节入库**（sha256 PK 去重，schema v2 起；单文件 ≤ 100 MB） |
| `tags` / `entry_tags` | 标签多对多；无引用的标签自动清理 |
| `app_meta` | 键值配置（device_id、主题、字号、自定义表情等） |

### 4.3 附件：内容寻址 + 字节入库 + 缓存

1. 菜单（file_picker）/ 拖拽（WM_DROPFILES）/ 剪贴板截图（GDI+）拿字节 → 分块算 sha256；
2. 字节写 `attachment_blobs`（同 sha 只存一份；库里已有则直接复用，不重读文件）；
3. 插 `attachments` 行；正文插入**带原文件名**的引用：图片 `![西湖.png](assets/<sha>.png)`、
   普通文件 `[会议纪要.pdf](assets/<sha>.pdf)`（alt 文本原样保留，导出/导入按普通 Markdown 解析）；
4. 磁盘 `attachments/<sha前2位>/<sha>.<ext>` 只是预览/打开缓存，`pathFor()` 发现缺失从库里重建；
   预览里图片下方渲染彩色「附件名」标签，点击走系统默认程序打开；
5. 彻底删除日记 → 删索引行 → 按引用计数 GC 孤儿字节与缓存。

### 4.4 多库

一个目录 = 一个库。设置 → 数据可切换 / 新建 / 导入新库（复制到 `libraries/<名字>/`）/
**合并库**（按 id 合并，同 id 保留 `updated_at` 较新者，附件按 sha 去重，标签按名字合并）。
合并逻辑就是 v3.0 条目级 LWW 同步协议的本地预演。

### 4.5 单一真源与导入导出

- 导出：单篇 `<日期>-<标题>.md`（front matter 含 tags）；整库 `.md` + `assets/`
  （附件名 `<原名>-<sha8>.<ext>`，正文引用同步改写；同 sha 一个导出目录只写一份）；
  统一 LF / UTF-8 无 BOM；先写 `.tmp` 再改名。
- 导入：递归 `*.md` → front matter（缺失用文件名+mtime）→ 相对路径附件按内容哈希入库并改写引用；
  按「文件路径 + 内容 hash」去重；支持 `父文件夹/日期/当期.md` 结构（日期文件夹优先于 mtime，
  未引用文件也收为附件，v2.3）；单文件 > 10 MB 跳过并计入 errors。
- 磁盘 `.md` 永远只读导入 + 覆盖式导出，不回写数据库（双真源防线）。

## 5. 关键流程（客户端）

### 5.1 编辑与自动保存
输入 → 控制器本地状态立即更新（无阻塞）→ 800ms 防抖 → 仓储 upsert（rev+1）。
保存状态机 `saved → dirty → saving → saved | failed(重试)`；Ctrl+S / 失焦 / 关窗强制 flush。
WAL + 自动保存保证强杀进程不丢最近一次编辑。

### 5.2 一天一个主文件 + 附加 md 笔记（v2.8）
- 「新建日记」按钮与 Ctrl+N 都走一天一篇：当天已有条目直接打开，没有才新建
  （v2.8.3 起 Ctrl+N 不再强制新建；同日多篇只来自导入或历史数据）。
- 工具栏「附加 md 笔记」：作为 `.md` 附件保存并链接到主文件；点 `.md` 附件可在应用内编辑
  （`child_note_page`），保存后自动替换引用、清理未被引用的旧 blob（v2.8.1）、触发 RAG 增量重建。
- 子 md 计入当天字数（`N 字（子 M）`，v2.8.2）。

### 5.3 新建 / 删除 / 日历
新建即插空草稿（entry_date 当天 00:00），标题正文皆空的草稿离开时物理删除。
删除 = `deleted_at` 置位（回收站，可按删除时间/日记日期排序、全部恢复、清空）；彻底删除触发附件 GC。
左栏月历点日期 = 打开当天最近更新的一篇（`findLatestOn`），没有则新建；打开某篇时日历跳到它的月份；
初始选中日 = 今天与最新一篇里更晚的那天。

### 5.4 搜索与标签
`LIKE '%kw%'` 覆盖标题、正文、标签名（中文子串匹配；千篇实测 < 50ms），带搜索历史与命中高亮。
`TagRepository.setTags` 覆盖式写入（去空白、忽略大小写去重、自动清孤儿标签）。
FTS5 trigram 是量级触发项：单库 > 5,000 篇或正文 > 50 MB 再上，届时只换
`EntryRepository.query` 实现，界面不变（backlog-v1.1.md C 组有实测依据）。

### 5.5 星图（v2.6 重写）
`cosmos_layout.dart` 纯几何：周/月星座、年星团、全部星系，滚轮缩放切换尺度；
附件按 sha 分组——同一 sha 只有一颗星，被 N 篇索引连 N 条线；附件绕所属日记星公转。
`cosmos_painter.dart`（CustomPainter）渲染，点星回原文 / 打开附件，拖拽平移、复位。
布局与命中无 IO，单测直接喂模型列表。

### 5.6 数据目录切换
校验目标（空目录、不与当前嵌套）→ flushNow → wal_checkpoint(TRUNCATE) 关库 →
逐文件复制 + 大小校验 → 新库试开 → 写 location 指针 → 换绑定重新 bootstrap →
删旧目录（只删本程序管理的文件；旧目录里装着 exe 时一律不动）。任一步失败原地回滚，旧数据不动。

### 5.7 备份 / 压缩 / 缓存
- 备份：`VACUUM INTO <库目录>\backups\mdiary-<时间>.sqlite`，每天首启自动一次，保留 7 份；
  顺手复制 `rag/reports/` 与 `rag/soul.md`（小文本）；`rag/index.sqlite` 不备份（可重建）。
- 压缩：`wal_checkpoint(TRUNCATE)` + `VACUUM`。
- 缓存：`attachments/` 可一键清空，`pathFor()` 从库里重建。

### 5.8 Markdown 书写（v2.5–2.8）
- GFM 子集 + 数学公式（`$...$` / `$$...$$`，flutter_math_fork，失败显示错误块不吞内容）；
- Mermaid 围栏块 → 源码卡片（真实渲染因 WebView2 NuGet 依赖推迟）；
- 表情短代码（~90 内置 + 中英别名 + 自定义存 app_meta，代码块内不替换）；符号与公式面板；
- 编辑器：正则级语法高亮、**逻辑行号**（软换行续行不编号）、VSCode 风格软换行、
  自动配对、回车续列表、Tab 缩进、Ctrl+F 查找替换（大小写/正则）、大纲、Ctrl+P 命令面板。

## 6. RAG / AI 子系统（lib/rag/）

### 6.1 索引流水线（增量，后台）

```
entries / attachments（主库，只读）
→ MarkdownChunker：标题树+段落，代码块整块；目标 560 / 上限 800 tokens
  （CJK 按 1 token、其它 4 字符 1 token 估算）；切片前缀《标题》日期·标签
→ 附件索引：所有附件一条元数据 chunk；文本类抽全文（≤200KB）再切；
  PDF 暂只留元数据；图片不调视觉模型
→ LlamaEmbedder（内置引擎，默认 bge-m3，1024 维，L2 归一化 float32 BLOB）→ chunk_vec
→ Summarizer：chunk 摘要 → entry_summary + 标签建议（只展示，不改用户标签）
```

增量指纹：条目 = title+body+date+tags；附件 = 文件名+mime+大小+抽出文本。指纹没变不重复
embedding；`index_meta.embed_model` 变化或维度不符 → 清空整库重建。
索引库表：`chunk / chunk_vec / entry_index / attachment_index / attachment_text /
entry_summary / report / job / index_meta`（`rag/index.sqlite`，schema v1）。

### 6.2 混合检索（RagService）

向量 cosine + 关键词（正文出现次数，标题命中 ×3、章节 ×2）两路排名，
RRF 融合 `1/(60+rank)` 取前 k。返回 kind / label / 日期 / 片段 / entryId / attachmentId / 分数。

> ⚠️ 实现偏差：project.md 计划 sqlite-vec 虚拟表，**实际 `chunk_vec` 是普通表，
> cosine 在 Dart 里暴力全扫**（几万 chunk 内够用）。量级上去后的第一性能瓶颈点，
> 届时换 sqlite-vec 或等价索引，检索接口不变。

### 6.3 后台任务（桌面不是常驻服务，启动补跑）

| Job | 触发 | 产物 | 要点 |
|---|---|---|---|
| DailySemanticJob | 启动 5s 后，`last_daily_run < 今天` | 增量索引 + entry_summary | 只处理 updated_at 变化的条目；模型不可用跳过 |
| ReportJob | 启动补全 `[最早日记, 昨天]` | `report` 表 + `rag/reports/*.md` | 空日也写「没有记录」；离线骨架 + 模型润色三段式；按天幂等、断点续跑、重试 3 次退避；**不进日记列表** |
| SoulJob | ≥7 天或新增 ≥20 篇或手动 | `rag/soul.md`（≤8KB 七节） | 年/月滚动摘要两阶段合成；.tmp+rename，保留 .bak；无模型写统计版 |
| SkillJob | 手动（蒸馏页） | `db/skill/<时间戳>/SKILL.md + meta.json` | 云端模型；输入 soul + 最近 80 篇摘要 + 标签统计；≤16KB；v2.8 起预览→确认才落盘；永不覆盖 |

任务状态记 `job` 表；单条失败记 `last_error` 不阻塞其它天。

### 6.4 对话问答（chat.dart，v2.4）

发送即「先检索 → 再流式回答」；多轮保留最近 6 轮；追问时交互模型先改写 1–3 条检索词，
合并去重后检索；回答强制带 `[日期-标题]` 引用，**点击跳回日记或附件**（v2.8）；
气泡下显示来源与本轮检索词；`think:false`（实测 27.5s/答错 → 5.4s/答对）。
回答标注本地/云端来源；页面显示索引切片数/向量模型/更新时间，重建有进度条。

### 6.5 统一模型管理（model_registry.dart，v2.7）

`<数据目录>/models.json`：profile（provider/base_url/model/api_key/temperature/num_ctx）
与 role 分离，一个配置可被多角色复用。

| 角色 | 用途 | 约束 |
|---|---|---|
| chat | RAG 问答 | 本地 / 云端 |
| generate | 摘要、日报、soul、蒸馏 | 本地 / 云端 |
| segment | 分词切分 | 本地 / 云端 |
| memory | 记忆对话 | 本地 / 云端 |
| embed | 向量索引 | **仅内置引擎（向量不出本机）** |

首次启动从旧 `settings.json` 自动迁移；角色未设置回退旧设置，升级不炸。
云端走 `cloud_client.dart`（OpenAI 兼容，流式问答 + 非流式生成），需显式开启（二次确认弹窗），
Key 只存 DPAPI 密文、界面不回显。`HashingEmbedder` 仅供离线自检，语义质量差，不用于真实使用。
模型基准见 `docs/builtin-engine.md`（CUDA 全量 offload；历史 Ollama 对照数据在 `docs/bench-ollama.md`）。

### 6.6 内置 agent（v2.7.1）：固定链路，不是通用工具循环

- **分词导入**（segment_page + diary_segmenter）：文件夹（.md/.txt，单文件 ≤2MB、≤200 个）
  → segment 模型输出严格 JSON `{days:[{date,title,body,tags,attachments,notes}]}`
  → 预览（警告：日期缺失/重复/附件不存在）→ 确认后新建库 `libraries/<名字>/`，
  写成 `<日期>/当期.md` + `notes/` 附加笔记（v2.8.1）+ 附件，走现有导入管线。
  解析失败按步数上限重试，不产生半成品库。HEAD 最新提交：notes 引用的附件一并复制并改写。
- **记忆对话**（memory_page + memory_chat）：只用蒸馏 skill 作人设与知识来源，**不检索日记**；
  提示词 = skill 全文 + 最近 20 条对话 + 问题；按库存 `agent/chat.jsonl`。
  v2.8.2：无 skill 时正常聊天；右上角可选「模型默认预设 / 最新 skill / 指定 skill」，
  选中的 skill 被删回退默认。当前一次性返回（无流式）。
- **权限与日志**（agent_config + agent_page）：`agents.json` 管步数上限（1–10）与工具权限；
  v2.8.3 起设置页只保留记忆相关开关（读 skill / 检索日记[预留关] / 日志），
  分词权限开关移出 UI（后端校验保留、默认放行）；权限关闭直接报错不偷偷跳过；
  运行日志 `agent/runs.jsonl` 只记结果摘要，不记 prompt 与正文。

### 6.7 Skill 资产：单一来源，双向打通

- `skills/diary-segmenter/`、`skills/diary-distiller/` 是标准 SKILL.md 结构（front matter
  含 name/description），**既是内置 agent 的提示词来源，也可装进外部 agent**（DSH/Claude）。
- 蒸馏提示词由 `skills/diary-distiller/SKILL.md` 经 `tool/gen_skill_prompts.dart` 生成
  `lib/rag/skill_prompts.g.dart`；`verify.ps1` 构建前自动重生成，**代码与 skill 不漂移**（v2.8.2）。
- `scripts/install-skill.ps1` 校验 front matter 后整目录装进 `%USERPROFILE%\.dsh\skills\`。
- 外部 agent 查日记的工具面：**MCP server 已实现**（`lib/rag/mcp_server.dart` +
  `tool/mcp_server.dart`，stdio JSON-RPC，只读 6 工具，见 agent-integration.md §6）；
  CLI（`tool/rag_search.dart --json` 等）继续可用。本机 Qwen Code 已配置接入。

## 7. 平台集成（Windows runner，C++）

| 能力 | 实现 | 通道/文件 |
|---|---|---|
| 拖拽导入 | desktop_drop 包（OLE IDropTarget，三桌面端；原 WM_DROPFILES 自写通道已删） | Dart 侧 `DropTarget` 包裹根组件 |
| 剪贴板截图 | CF_DIB → GDI+ 编码 PNG | 方法通道（Ctrl+Shift+V / 工具栏） |
| 系统打开 | `ShellExecuteW`（不经 cmd 解析，`&`/`%`/空格安全） | `mdiary/shell`，回落 rundll32 |
| 窗口几何 | `GetWindowPlacement` 退出写盘 / 启动 `SetWindowPos` 恢复 | exe 旁 `mdiary-window.txt`（缺省 1280×820） |
| 最小窗口 | `WM_GETMINMAXINFO` 720×520 | runner |
| 单实例 | 命名 Mutex，双开时激活既有窗口 | runner |
| API Key 加密 | flutter_secure_storage（Windows DPAPI / macOS Keychain / Linux libsecret）；旧 `dpapi:`/`b64:` 只读兼容 | `core/secret_store.dart`（Linux 启动前用 gdbus 预检 `org.freedesktop.secrets` 属主，没有就降级为内存后端，避免 D-Bus 激活未解锁 keyring 卡死） |

这些是 v3.0 移植的平台耦合点：每个平台需要各自实现（已列入已知遗留）。

## 8. 构建与工程化

- `scripts/verify.ps1`：重新生成 skill 提示词 → `flutter analyze`（0 issue）→
  `flutter test`（v2.8.2：297 passed，含真实 SQLite 集成测试）→ `flutter build windows --release`。
- `scripts/build.ps1`：仓库路径含非 ASCII 时自动建目录联接 `C:\mdiary_build` 从那里构建
  （Flutter Windows 构建链对中文路径按 GBK 转码会失败）；统一 `--no-tree-shake-icons`
  （规避 release 图标树摇把包装组件里的图标裁掉的坑）。
- 产物：`build/windows/x64/runner/Release/`（整目录分发）；出包走 dist/ + SHA256SUMS。
- Git 规范：Conventional Commits；提交前 `git diff --staged` 自审，正文按 `.gitmessage`
  五段（改动/原因/风险/验证/回滚）；功能/发布提交配 `docs/reviews/YYYYMMDD-<topic>.md`
  （纯文档提交可省略）；`scripts/check-commits.ps1` 核验（走 `git log --grep`，避开 PS 5.1 GBK 解码问题）。
- 其它脚本：`smoke.ps1`（冒烟）、`fetch-llama-server.ps1`（Windows 内置引擎后端下载/组装）、`fetch-llama-server.sh`（Linux 版，默认出 `dist/llama-linux`）、`fetch-llama-server-macos.sh`（macOS arm64 版，默认出 `dist/llama-macos`）、`package.ps1`（出包）、`package_linux.sh`（Linux AppImage 出包，自动随包 `dist/llama-linux`）、`package_macos.sh`（macOS 出包：build → 带 `dist/llama-macos` → 重签名 → zip/dmg + SHA256）、`install-skill.ps1`（装 skill）。

## 9. 依赖清单（pubspec.yaml，v2.8.2）

| 包 | 用途 | 备注 |
|---|---|---|
| sqlite3 ^2.9.4 + sqlite3_flutter_libs | 本地库 | 2.x 自带预编译库，构建期不访问 GitHub（3.x hooks 国内不可达） |
| path / crypto | 路径拼接 / sha256 | 纯 Dart |
| ffi ^2.1.0 | DPAPI 加密 Key | Windows only |
| file_picker ^13.3.1 | 文件/目录选择 | 原生对话框 |
| flutter_markdown_plus ^1.0.12 | Markdown 渲染 | flutter_markdown 社区续作 |
| flutter_math_fork ^0.7.4 | 数学公式 | 失败有回退 |
| markdown ^7.3.1 | 解析辅助 | |
| ChangeNotifier / Navigator（内置） | 状态 / 路由 | 单窗口够用，少一层依赖 |

刻意不引入：riverpod / go_router / drift / shared_preferences / window_manager / desktop_drop /
open_filex / path_provider——用内置能力与 runner 原生实现覆盖。

## 10. 与需求的偏差登记（累计）

| 项 | project.md 计划 | 实际实现 | 处理 |
|---|---|---|---|
| ORM | drift + 代码生成 | 手写 SQL + sqlite3 | schema 小且固定，去掉 build_runner 失败面 |
| 状态管理 | Riverpod | ChangeNotifier + InheritedNotifier + 四控制器拆分 | 单窗口够用；集中化债已清（§11） |
| 路由 | go_router | Navigator.push | 页面少，不需要声明式路由 |
| 检索 | FTS5 trigram | LIKE 子串 | 千篇 <50ms；>5000 篇再评估 |
| 向量索引 | sqlite-vec 虚拟表 | 普通表 + Dart 暴力 cosine | 几万 chunk 内够用；量级触发替换 |
| 附件存储 | 磁盘文件（A3 原文） | 字节入库 + 磁盘缓存（schema v2） | 需求已更新；启动幂等回填 |
| 数据目录 | %APPDATA% 固定 | 绿色版 exe 同目录 + 回退链 | 需求已更新 |
| 拖拽/截图 | desktop_drop 插件 | runner 原生 WM_DROPFILES / GDI+ | 不引插件 |
| Mermaid 渲染 | 真实渲染 | 源码卡片 | WebView2 NuGet 依赖构建失败，推迟 |
| 界面 i18n | 文案集中便于抽取 | 未做 | 2.6 候选，跨平台前置 |

## 11. 已知技术债与演进切面

**技术债（按影响排序）**
1. ~~AppState 集中化~~ **已修（2026-11-30）**：外观 / 模型设置 / RAG / 库管理拆为四个独立
   notifier（`AppearanceSettings` / `ModelSettingsController` / `RagController` /
   `LibraryController`），AppState 保留界面态 + 组装根 + LibraryHost，同名委托 + notify
   转发保持页面零改动；MaterialApp 只监听外观。v3.0 同步队列只需改 AppState.rebind/仓储层。
2. ~~附加笔记保存触发整库增量重建~~ **已修（2026-11-30）**：`SemanticIndexer.runForEntry` /
   `RagService.reindexEntry` 单条目（含其附件）重索引；保存子笔记 5 秒防抖后只扫该条目；
   向量模型变化时回退整库重建。
3. 向量检索暴力全扫（§6.2）：量级触发换 sqlite-vec。
4. 平台通道全部 Windows-only（§7）：v3.0 移植成本集中在这里。
5. 文档滞后已清（2026-11-30）：user-guide.md 重写至 v2.8.3（v1.0 旧版在 `_archive/`）；
   rag.md / skill.md / memory.md / agent.md 头部已对齐。
6. 小项：主文件编辑路径仍可能残留旧 blob；行号与软换行对齐不完美；高亮是正则级。

**v3.0 演进切面（已预留，不需要破坏性迁移）**
- 同步：`entries.rev / device_id / deleted_at` 已在 schema；仓储层是唯一写入路径，
  在此切「本地库 + 同步队列」双写；协议 `GET/POST /sync`，条目级 LWW + 冲突副本；
  多库合并逻辑（§4.4）是现成的语义参照。
- 服务端：Go + PostgreSQL + pgvector，**复用 v2.0 的 chunk / embedding 结构**。
- 移植顺序：Android → macOS → Linux → iOS（iOS 审核风险最高放最后）。
- 对外工具面：MCP server 已落地（search_diary / get_entry / get_attachment / get_soul /
  get_daily_report / list_tags，只读）；`ask_diary` 与写入工具留作后续按需扩展。
