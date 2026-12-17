# 数据库 schema（客户端 SQLite）

文件位置：`<库目录>\mdiary.sqlite`（默认 `<exe 目录>\MDiaryData\db\`；数据目录解析与回退链见 `architecture.md` §4.1）
连接参数：`journal_mode=WAL`、`synchronous=NORMAL`、`foreign_keys=ON`
版本管理：`PRAGMA user_version`，当前 **6**（v2 附件字节入库，v3 分块字节，v4 历史快照，
v5 FTS5 全文索引，v6 附件组列）。迁移前自动 `VACUUM INTO` 备份（`*.vN.bak`）。
迁移在 `lib/data/database.dart` 的 `_migrate()` 中按
「版本号递增 + 单事务」执行，升级前不会删除任何既有数据；已有旧数据时先 `VACUUM INTO` 快照，备份失败拒绝启动。

## entries（日记条目）

| 列 | 类型 | 说明 |
|---|---|---|
| id | TEXT PK | uuid v4（`core/ids.dart`） |
| title | TEXT NOT NULL DEFAULT '' | 标题，可空串；列表展示时回落为正文首行 |
| body_md | TEXT NOT NULL DEFAULT '' | Markdown 正文，唯一内容真源 |
| entry_date | INTEGER NOT NULL | 日记归属日（本地 00:00 的毫秒时间戳），用于按天分组 |
| created_at | INTEGER NOT NULL | 创建时间 |
| updated_at | INTEGER NOT NULL | 最后写入时间（列表排序、状态栏展示） |
| rev | INTEGER NOT NULL DEFAULT 1 | 每次内容写入 +1；v3.0 同步用于冲突判定 |
| deleted_at | INTEGER NULL | 软删除时间；非空即「在回收站」 |
| pinned | INTEGER NOT NULL DEFAULT 0 | 置顶（列表排序优先） |
| device_id | TEXT NOT NULL DEFAULT '' | 本机 uuid；v3.0 多端来源标记 |

索引：`idx_entries_date (entry_date DESC)`、`idx_entries_deleted (deleted_at)`。

## attachments（附件引用）

| 列 | 类型 | 说明 |
|---|---|---|
| id | TEXT PK | uuid v4 |
| entry_id | TEXT NOT NULL | 外键 → entries.id，`ON DELETE CASCADE` |
| sha256 | TEXT NOT NULL | 内容哈希，决定磁盘路径 |
| filename | TEXT NOT NULL | 原始文件名（展示、推断扩展名与 MIME） |
| mime | TEXT NOT NULL | 由扩展名推断 |
| size_bytes | INTEGER NOT NULL | 文件大小（≤ 100 MB） |
| created_at | INTEGER NOT NULL | 插入时间 |
| tags | TEXT NOT NULL DEFAULT '' | 附件组（schema v6）：逗号分隔；正文 `[[组:名]]` 引用，点击选文件打开 |

索引：`idx_attachments_entry (entry_id)`、`idx_attachments_sha (sha256)`。

## attachment_blobs（附件字节，schema v2）

| 列 | 类型 | 说明 |
|---|---|---|
| sha256 | TEXT PK | 内容哈希；同一内容只存一份 |
| size | INTEGER NOT NULL | 字节数 |
| bytes | BLOB NOT NULL | 文件原始字节 |

**v2 起附件二进制进库**：`attachments` 只保留「哪篇日记索引了哪个 sha」的索引关系，
字节按 sha256 去重存在 `attachment_blobs`，被多篇日记引用也只占一份。

- 磁盘上的 `<数据目录>\attachments\<sha 前两位>\<sha><ext>` 退化为**缓存**：
  给预览与「用系统默认程序打开」用，删掉后 `pathFor()` 会从库里自动重建。
- 老版本（v1）升级时，启动阶段 `AttachmentStore.backfillFromFiles()` 会把磁盘上的
  旧附件读进 `attachment_blobs`（幂等，缺文件的条目跳过）。
- 单文件上限 `AttachmentStore.defaultMaxBytes = 100 MB`。
- 彻底删除日记时：删 `attachments` 行 → GC 删掉无引用的 `attachment_blobs` 行与缓存文件。
- 导出仍按**原文件形式**写回 `assets/<sha><ext>`（字节来自数据库，缺 blob 的老数据回落到缓存文件）。

## tags / entry_tags（v1.0 标签）

`tags(id, name UNIQUE)` 与 `entry_tags(entry_id, tag_id)` 已启用：

- 编辑器标题下方的「添加/编辑标签」写入，逗号/空格分隔，去重忽略大小写；
- 搜索框同时匹配**标题、正文、标签名**（`entry_tags JOIN tags` 子查询）；
- 导出写进 front matter 的 `tags: [a, b]`，导入时读回并落库；
- 没有任何日记引用的标签会被自动清掉，避免越攒越多。

## app_meta（键值配置）

| key | 取值示例 | 用途 |
|---|---|---|
| device_id | uuid | 本机标识，首次启动生成 |
| theme_mode | system / light / dark | 主题 |
| editor_font_size | 16 | 编辑器字号 |

## entry_revisions（历史快照，schema v4）

| 列 | 类型 | 说明 |
|---|---|---|
| id | TEXT PK | uuid v4 |
| entry_id | TEXT NOT NULL | 外键 → entries.id，`ON DELETE CASCADE`（彻底删除日记时历史一起清） |
| kind | TEXT NOT NULL | `entry`（主笔记）/ `note`（子笔记） |
| target | TEXT NOT NULL DEFAULT '' | 子笔记文件名；主笔记空串 |
| title | TEXT NOT NULL DEFAULT '' | 当时标题（主笔记）或文件名（子笔记） |
| body_md | TEXT NOT NULL DEFAULT '' | 当时的完整正文 |
| tags | TEXT NOT NULL DEFAULT '' | 逗号分隔的标签快照 |
| pinned | INTEGER NOT NULL DEFAULT 0 | 当时的置顶状态 |
| chars | INTEGER NOT NULL DEFAULT 0 | 正文字符数（不计空白，与页脚同口径） |
| reason | TEXT NOT NULL DEFAULT 'auto' | auto / switch / exit / tags / pin / note / before-restore / manual |
| content_hash | TEXT NOT NULL DEFAULT '' | 标题+正文+标签+置顶的 sha256，用于「和上一版是否一样」 |
| created_at | INTEGER NOT NULL | 快照时间 |

索引：`idx_revisions_target (entry_id, kind, target, created_at DESC)`。

写入策略（`AppState`）：

- 自动保存成功时按**时间桶**留版，同一目标 10 分钟内最多一版；内容指纹相同直接跳过；
- 切换日记、关窗前强制补一版（`switch` / `exit`）；标签、置顶变更各留一版；
- 子笔记保存时同时留子笔记版与主笔记版（主笔记的链接行可能变了）；
- 保留策略：最近 **30** 版必留；更早的只留「每天一版」，且只保留 **90** 天内；
- 恢复：先按 `before-restore` 把当前内容留底，再覆盖正文/标题/标签/置顶；
  子笔记恢复会重写附件 blob 并同步主笔记里的链接。

## entry_fts（全文检索索引，schema v5）

FTS5 虚拟表，存的是**切分后的词元串**而不是原文（切分规则见
`apps/client_flutter/lib/core/bigram.dart`）。

| 列 | 说明 |
|---|---|
| entry_id | `UNINDEXED`，对应 `entries.id`（一行一篇，不唯一约束） |
| title | 标题切分结果 |
| body | 正文切分结果 |
| tags | 该篇标签名切分结果（空格拼接） |

- 分词器：`unicode61 remove_diacritics 0`；中文由应用层二元切分（索引侧输出「每个单字 +
  每个相邻二字」，拉丁/数字输出整词），不依赖第三方词库。
- 维护：`SearchIndex.indexEntry` 在 `EntryRepository.create/saveContent`、`TagRepository.setTags/rename/remove`
  同一步里同步（先删后插，幂等）；彻底删除走 `removeEntry`。
- 自愈：`SearchIndex.ensureFresh()` 比较 `entries` 与 `entry_fts` 行数，不一致整体重建；
  启动时（`bootstrap`）自动跑一次，覆盖 v4→v5 迁移、导入旧库、还原备份、合并库。
- 查询：`bm25(entry_fts)` 相关度排序（标题命中天然更高），同分按 `entry_date DESC`；
  召回上限 500 条。FTS5 不可用或查询无有效词元时，`EntryRepository.query` 退回 `LIKE`。

## 数据生命周期

1. **写入**：编辑器输入 → 800ms 防抖（或 Ctrl+S / 窗口失焦）→ `entries` upsert，`rev+1`。
2. **删除**：`deleted_at` 置位（回收站，附件保留）。
3. **彻底删除**：删 `attachments` 行 → 删 `entries` 行 → 触发孤儿附件 GC。
4. **GC**：`AttachmentStore.collectGarbage(referencedHashes)` 删除磁盘上无引用的文件；
   设置页「清理孤儿附件」可手动触发。

## 备份与迁移

- 备份：复制整个数据目录（默认 `<exe 目录>\MDiaryData`，含 WAL 文件），或使用「整库导出」得到
  按 `年/日期` 分层、带 `assets/` 与 `notes/` 的 zip（纯 Markdown，可直接用编辑器打开）；
  程序内「备份数据库」= `db.backupTo(<库目录>\backups\mdiary-<时间>.sqlite)`（每日首启自动，保留 7 份）。
  备份**只含主库**；`rag/index.sqlite` 可重建、`rag/reports/` 与 `soul.md` 是生成物，都不在备份里。
- 还原：「还原备份」把 backups 里的快照覆盖到当前库。流程：
  1. 落稿 → 关索引 → `integrity_check` + 版本校验（高于当前 schema 的备份拒绝）；
  2. 当前库 `backupTo` 另存为 `mdiary-before-restore-<时间>.sqlite`（失败即取消还原）；
  3. 关连接、删 `-wal`/`-shm`（避免旧事务回放到还原后的库）→ 覆盖主库；
  4. 删除 `rag/index.sqlite` 让索引重建；重开连接（自动迁移到当前 schema）→ 复位界面；
  5. 中途失败自动用 safety 备份回滚，错误信息里带 safety 路径。
- 跨端迁移（v3.0）：以 `entries.id` + `rev` + `updated_at` 为同步元组，附件按 `sha256` 幂等上传。
