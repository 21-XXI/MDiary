# v2.16 缺口清单与取舍

日期：2026-12-15（v2.16.3 更新：2026-12-16）
状态：版本 `2.16.3+40` 已出包并覆盖 `C:\MDiary`（见第五节「v2.16.3 补缺」）

本文件记录这一轮"补齐使用体验与功能缺口"的决策：哪些已经做完、哪些明确不做、剩下的按什么顺序补。
补充说明与实现细节分别见 `architecture.md`、`schema.md` 和各版本的 `release-notes-*.md`。

---

## 一、已完成（未打包）

十一项改动均已完成，`flutter analyze` 无问题，全量 579 条测试通过，已出包 `2.16.2+39`。

### 1. 单篇历史快照与恢复

- schema v4 新增 `entry_revisions`（`content_hash`、`chars`、`reason`、`entry_id` 级联删除），
  索引 `idx_revisions_target (entry_id, kind, target, created_at DESC)`。
- 触发时机：10 分钟时间桶、切篇/关窗强制存、标签与置顶各留一版、子笔记双留；
  每篇保留 30 版 + 每天保留**当天最后一版**（不是首版，首版通常很空），后者留 90 天。
- 面板：`lib/features/history_dialog.dart`，左侧时间线 / 右侧只读预览，可手动"为当前存一版"，
  恢复前先存一份 `before-restore`。
- 代码：`lib/data/revision_repository.dart`、`lib/data/models.dart`（`EntryRevision`）、
  `lib/state/app_state.dart`（`flushNow`、`restoreRevision`、`contentEpoch`）。
- 测试：`test/revision_test.dart`（7 条）。

### 2. 应用内还原备份

- 设置页新增「还原备份」入口，面板 `lib/features/backup_restore_dialog.dart`。
- 语义：直接替换当前库 → 校验完整性 → 当前库另存为 `mdiary-before-restore-<时间戳>.sqlite`
  → 覆盖 → 清空并重建 RAG 索引 → 重开迁移；失败即取消并回滚。备份保留 7 份不变。
- 顺带修掉一个隐患：`rebind()` 之前没重建 `RevisionRepository`，切库/还原后会拿已 dispose 的连接写历史。
- 测试：`test/backup_restore_test.dart`（5 条）。

### 3. 长文渲染性能

用户验收线：1000 行 / 5 万字以内流畅；只做低风险优化；允许长文首开一次性全量度量。

| 文档规模 | 优化前 | 优化后（debug 测试环境，单键单帧） |
|---|---|---|
| 200 行 / 1.1 万字 | 142 ms | 53 ms |
| 1000 行 / 5.5 万字 | — | 207 ms |
| 5000 行 / 27.9 万字 | 8700 ms | 968 ms |

做法：行号栏改为可视区渲染 + 行高缓存（3000 行文档只建不到 100 个 Widget）；
高亮行级缓存并把相邻同样式行合并成一段（5000 行从约 1 万个 span 降到 1 个）；
`draftChanged` 只在"刚变脏"时广播，页脚字数改走 `ValueNotifier`；
`monoFontFallback` 把 `Microsoft YaHei UI` 提前（中文每字少查两次字体，约省 20%）。

剩余差距是"中文 + 等宽字体"的字形回退排版本身，5,000 行要更快只能改可视区分块编辑，
属高风险重构，暂不做。测试：`test/long_doc_render_test.dart`（4 条）。

### 4. 专注模式

`Ctrl+Shift+F` 或工具栏按钮进入：左栏、工具栏、页脚收起，正文限宽 900 居中；`Esc` 退出；
切到另一篇日记自动退出；`Ctrl+F` 仍是搜索。状态在 `AppState.editorZen`，不落库。

实现注意：左栏/工具栏是"收成 0 宽 / 0 高"而不是从 `children` 里删掉——同层增删会让编辑器子树
重建，`ScrollController` 会短暂挂到两个 `Scrollable` 上并触发断言。改这块请保持结构恒定。
测试：`test/zen_mode_test.dart`（4 条）。

### 5. 撤销 / 重做

Flutter 自带的 `UndoHistory` 在当前版本实测不可用（裸 `TextField` 里 `Ctrl+Z` 与 `undo()` 都不回退），
因此自建快照栈，挂在 `MarkdownEditingController` 的 `value` setter 上，自动覆盖所有改动路径
（打字、勾任务、顺延、命令面板、符号公式、模板、交互模块、查找替换）。

- 合并规则：连续打字（增删 1–2 字、间隔 < 700ms）并成一步；整段改写与等长替换各自成步。
- 容量：单篇 100 步，快照累计 200 万字符后从最旧开始丢。
- 清栈：切换日记、整篇重载（恢复历史版本）时清空。
- 快捷键：`Ctrl+Z` / `Ctrl+Shift+Z` / `Ctrl+Y`；预览视图里勾任务走页面级兜底；
  「编辑工具」菜单也有置灰状态正确的撤销/重做。
- 测试：`test/undo_test.dart`（4 条）。

### 6. 检索升级（FTS5 + 字符二元切分）

原实现是 `title LIKE ? OR body_md LIKE ? OR 标签 LIKE ?`：整串子串匹配，没有相关度，
没有命中位置，搜索词高亮只对整串生效。

- schema v5 新增 `entry_fts`（FTS5，`unicode61 remove_diacritics 0`）。中文在应用层做
  **二元切分**：索引侧输出「每个单字 + 每个相邻二字」，拉丁/数字输出整词；查询侧多字中文
  只用二元 token（等价子串语义，误召回低），单字用单字 token。不引第三方分词库，离线包不增大。
- 维护：`SearchIndex.indexEntry` 在条目新建/保存、标签 setTags/rename/remove 同一步里同步；
  彻底删除走 `removeEntry`；`AppState.rebuildSearchIndex()` 与设置页「重建搜索索引」是手动兜底。
- 自愈：`ensureFresh()` 比较 `entries` 与 `entry_fts` 行数，不一致整体重建，`bootstrap` 时自动执行；
  合并库是裸 SQL 写入，合并完直接 `rebuildAll()`。
- 排序：`pinned DESC` → `bm25` → `entry_date DESC`。标题命中因 bm25 天然排在正文命中之前。
- 界面不变：仍是左栏搜索框就地出结果。改动在列表项——摘要以第一个命中词为中心截 100 字
  （首尾加 `…`），标题与摘要按每个关键词分别高亮、重叠区间合并；页脚沿用「N 篇 + 搜索：词」。
- 兜底：FTS5 不可用、查询没有词元（纯标点/下划线）、或 FTS 一条没命中时退回 LIKE，
  保持"字面匹配"的老行为（所以 `%`、`_`、`\` 的转义测试仍然成立）。
- 实测（1000 篇 / 每篇约 600 字，debug 测试环境）：标题搜索 4 ms，正文全命中搜索 56 ms。
- 测试：`test/search_fts_test.dart`（6 条）。`test/data_layer_test.dart` 的 `user_version` 断言升到 5。

### 7. 整库导出改为「按日期归档的 zip」

原来的整库导出把所有 `.md` 平铺到一个目录，附件全塞进同一个 `assets/`，子笔记也混在里面，
拿一个月的日记出来还得自己挑。

- 结构：`<顶层目录>/<年>/<年-月-日>/`，当天每篇一个 `2026-12-15-标题.md`，
  附件进同一天的 `assets/`，子笔记进同一天的 `notes/`；正文里的 `assets/<sha>.md`
  链接改写成 `notes/<名字>.md`，指向真实存在的文件。
- 一天之内自包含：同一天两篇共享同一个附件只放一份；跨天各放一份（单拿一天也能用）。
  同名文件自动加 `-2`、`-3`；同名子笔记带 sha 前 8 位区分。
- 打包：新增 `lib/core/zip_writer.dart`（自写 ZIP：deflate 压不动就 store、UTF-8 文件名、
  CRC32、中央目录 + EOCD，约 240 行，不引第三方包）。归档里套一层
  `MDiary-导出-<yyyyMMdd-HHmmss>/`，解压不会散落。条目 > 65535 或单文件 > 4 GB 直接报错（无 ZIP64）。
- 入口不变：设置页「整库导出」→ 选一个目录 → 在那里生成 zip，提示里带日记/附件/子笔记数量。
- 仍是"可被 Typora / VS Code 直接打开"的纯 Markdown：日期文件夹正是导入侧
  `_dateFromFolder` 认的格式，导出再导入能闭环（子笔记会按 `.md` 附件回到库里）。
- 测试：`test/export_zip_test.dart`（5 条，含用 Windows `Expand-Archive` 真实解压校验）；
  `export_shared_attachment_test`、`import_edge_test` 的平铺假设已改成日期树口径。

### 8. 手感包：全输入框撤销、预览可选中、版本号单源


- 撤销逻辑从 `MarkdownEditingController` 抽成 `lib/ui/undo_stack.dart` 的 `UndoStack` mixin
  （合并规则、容量、清栈行为一字未改，`test/undo_test.dart` 原 4 条照旧通过），
  正文与新增的 `UndoTextController` 共用同一套。
- 标题框换成 `UndoTextController`：Ctrl+Z / Ctrl+Shift+Z / Ctrl+Y 走它自己的栈；
  换篇、恢复历史版本时清栈，不会把上一篇标题拉进来。「编辑工具」菜单的撤销/重做按
  **当前焦点**决定作用对象（标题 > 子笔记 > 正文），置灰状态也跟着变。
- 子笔记编辑区补上同样的按键处理（`_handleFieldKeys`），Ctrl+Z 不再只在正文生效。
- 预览区（主笔记与子笔记）整体包 `SelectionArea`：文字、表格、代码块都能拖选复制。
  勾任务、改交互模块仍照常——被包住的只是渲染结果。
- 版本号单源：新增 `lib/core/app_info.dart`（`appVersion` / `appBuildNumber` /
  `appVersionLabel`），首页页脚与设置页「关于」都引用它；`test/app_version_test.dart`
  断言它与 `pubspec.yaml` 的 `version:` 完全一致，改一处忘另一处会直接红。
- 测试：`undo_test.dart` 增 2 条（标题撤销、子笔记撤销）、`test/selection_test.dart`（2 条）、
  `test/app_version_test.dart`（1 条）。

---

### 9. 主笔记退成「导览」，约束挪到子笔记

用户口径：主笔记只是当天导览，可以一个字都不写；每天固定一篇；写作落在子笔记上。

- 删掉 `AppState._cleanupBlankDraft()` 与 `_dirtyDraft`：**空主笔记不再被自动 purge**，
  这是"主笔记可以不写"的前提。原来"连续两次新建会清掉前一个空草稿"的行为整条反转。
- 新增 `AppState.ensureDailyEntry({date})`：当天已有主笔记就复用，没有就建一篇空的，
  并同步选中日期/日历月份；`_newEntry` 改为走它，不再有"当天已存在就不给新建"的分叉。
- 新增 `AppState.pruneEmptyNote(entry, note)`：切走子笔记时若正文空白（全空格也算空），
  连主笔记里的 `- [名字](assets/<sha>.md)` 链接行一起删掉——**"不能留空"的约束归子笔记**。
  读不到内容时按"不空"处理，宁可留一篇空笔记也不误删。
- 新增 `static AppState.uniqueNoteName(raw, taken)`：空名兜底"笔记"、去 `.md` 后缀、
  重名加 ` 2`/` 3`、非法字符替 `_`；编辑器「新建子笔记」对话框默认名与创建都走它，
  被改名时 SnackBar 提示原名。
- 新增 `AppState.createChildNote`（脚本/测试用）与 `attachmentText` 的磁盘回落
  （库里没有 blob 时读 `store.pathFor(sha,'.md')`，避免把老数据的子笔记当空内容）。
- 测试：`state_interactions_test.dart` 新增 3 条（空子笔记收链接行、`ensureDailyEntry` 复用/新建、
  `uniqueNoteName` 命名规则），`app_widget_test.dart` 的空草稿用例改为断言"空主笔记要留着"。
  全量 574 条通过。

---

### 10. 渲染视图支持"任意块的上/下插入"

用户口径：分块渲染时插入不该只在文末，块的上下都要能插，方便就地补内容。

- `planBlockInsertion()`（`lib/modules/block_edit.dart`）：给定正文、插入点、块模板，
  算出新正文 + 这一块的区间；前后自动补空行，文首/文末不多补。
  空行规则：前缀按"上一行是否已经是空行"决定 `''`/`\n`/`\n\n`，后缀只看后文是否以换行开头。
- `_BlockInsertBar`（`lib/ui/md_fix/md_view_plus.dart`）：每块包一层 `MouseRegion`，
  悬停时在右侧浮出 `↑ 在这块上方插入` / `↓ 在这块下方插入` 两枚按钮，指向该块的 `sourceStart`
  与 `sourceEnd`；用 `ConstrainedBox(minHeight: 32)` 保证单行块（分隔线）也有位置，不会撑破布局。
- 插入后按帧重试找"起点等于插入点"的段，找到就把这一块换成源码框直接写；
  找不到（例如空标题被并进正文段）就停在"已插入"，点块仍可编辑。
- 测试：`test/inline_block_editor_test.dart` 增 2 条（`planBlockInsertion` 的空行/区间规则、
  悬停 → 点"上方插入" → 选模板 → 断言落点）。全量 576 条通过。

### 11. AI 的话也按 Markdown 渲染

用户口径：模型输出本来就是 md，别当纯文本显示。

- 新增 `lib/ui/chat_markdown.dart` 的 `ChatMarkdown`：`MarkdownBody` + 收紧的样式表
  （标题≈正文 1.35 倍、`blockSpacing` 6、代码块浅底、表格细边框），行内语法与正文预览同源
  （`==高亮==`、`$公式$`、表格 `\n`），`selectable: true` 可直接拖选。
- 可选 `citeLabels` / `onCiteTap`：只把登记过的引用标签转成 `[label](cite:label)`，
  `onTapLink` 里回调解码后由调用方打开命中片段；普通方括号不受影响。
- 落地三处：助手/记忆对话的 AI 气泡（用户气泡保持原文）、问答页 `_answerText`
  （原来的 `TextSpan` + `TapGestureRecognizer` 手写高亮整段删除，`_recognizers` 一并清理）、
  助手卡片里的 AI 输出与 markdown 预览。
- 测试：`test/chat_markdown_test.dart`（3 条）；`test/rag_ui_test.dart` 的溯源断言改为按链接文字匹配。
  全量 579 条通过。

## 二、明确不做（本轮决策）

| 项 | 内容 | 决策 |
|---|---|---|
| 回顾类功能 | 那年今日、连续天数、写作热力图、累计字数、心情/天气元数据、一天多篇约束 | **不做** |
| 不会忘写 | 本机提醒、托盘常驻、全局快捷记录窗口 | **不做** |
| 数据安全 | 库加密、启动密码、多端同步（v3） | **暂时不做**；换机、多人共用电脑或笔记本外带时再评估 |

这些项不是"做不了"，是当前阶段优先级不成立。真要开做时另行立文档：回顾类只需要读取时间维度的聚合，
提醒要动窗口生命周期与系统通知权限，加密必须另开 schema 迁移（不能在现有明文库上原地加壳）。

---

## 三、待补队列（按顺序）

### ~~P1 找回内容：检索升级~~（已完成，见第一节第 6 项）

### P2 输出与带走（导出结构已完成，见第一节第 7 项）

剩下的：

- 单篇导出扩展：PDF、长图（整篇渲染成一张图）；
- 整库导出带上历史版本（现在 zip 里只有正文、附件、子笔记，不含 `entry_revisions`）；
- 备份内容补齐：目前只有 `mdiary.sqlite`，不含 `rag/`、`reports/`、`soul.md`，
  需要决定是"备份即全量"还是"库 + 可选附件卷"。

### P3 手感细节（主体已完成，见第一节第 8 项）

剩下的：

- 撤销恢复的光标取自快照，跨段撤销后可能跳位（`UndoStack.placeCaretAtEnd()` 已备好，尚未接）。
  → **v2.16.3 已修**：撤销/重做统一走 `_restore(snapshot)` 还原快照选区，失效时夹到正文内，见第五节。
- ~~README 的功能清单与版本号仍停在 v2.10.4~~（已在 v2.16.0 出包时更新）。

---

## 四、出包约定

- 未收到"出包"指令不打包。
- 已执行（2026-12-15）：版本升到 `2.16.2+39`（十一项改动全含）、`lib/core/app_info.dart` 同步、
  `docs/release-notes-v2.16.0.md` 已写、README 功能清单已更新、`flutter build windows --release` 出包，
  产物 `dist/MDiary-2.16.2-windows-x64.zip`（含 SHA256），并已覆盖 `C:\MDiary` 的安装在用版本。
- 已知兼容性：v4 库旧版程序打不开，只能靠迁移前生成的 `.v3.bak`；这一点要写进 release notes。
- v5 是纯新增虚拟表：旧程序打开 v5 库同样会被拒绝（`user_version` 更高），所以升级后不要再回滚二进制。

---

## 五、v2.16.3 补缺（2026-12-16）

用户又列了 7 项缺口，按顺序 1→3→5→6→7→8→9 逐项询问、实现、测试，全部完成后出包 `2.16.3+40`，
已覆盖 `C:\MDiary`；详细说明见 `docs/release-notes-v2.16.3.md`。全量 597 条测试通过。

| 项 | 内容 | 落点 |
|---|---|---|
| 1 | 全文搜索覆盖子笔记正文（命中合并进当天日记、标注「子笔记：名字」、点开就地定位；索引分代 `entry_fts_generation=2` 旧库自动重建） | `data/search_index.dart`、`state/app_state.dart`（`searchNoteHit`）、`ui/widgets.dart`、`features/home_page.dart`、`test/note_attachment_test.dart` |
| 3 | 整库 zip 导出支持 ZIP64（去掉 4 GB / 65535 条上限，超限自动写 ZIP64 头与 EOCD64） | `core/zip_writer.dart`、`test/export_zip_test.dart` |
| 5 | 子笔记改名（只改当天，重名自动加序号；同步主笔记链接行与当天 `[[引用]]`） | `data/attachment_repository.dart`（`renameFilename`）、`state/app_state.dart`（`renameMarkdownNote`）、`features/entry_editor_page.dart` |
| 6 | 自动更新（GitHub Releases 检查、sha256 校验、PowerShell 覆盖安装并重启，不碰 `MDiaryData`；启动 24h 节流 + 设置页手动入口） | `core/updater.dart`、`features/update_dialog.dart`、`features/settings_page.dart`、`features/home_page.dart`、`test/updater_test.dart` |
| 7 | 撤销/重做后光标回到快照位置（统一 `_restore`，无效选区兜底；焦点回标题/正文） | `ui/undo_stack.dart`、`features/entry_editor_page.dart`、`test/undo_stack_test.dart`、`test/undo_test.dart` |
| 8 | 渲染视图分块边界：段落级分段（相邻段落各自成块、空标题成块且不进大纲），两段之间也能悬停插入 | `ui/md_fix/md_segments.dart`、`ui/md_fix/md_outline.dart`、`test/inline_block_editor_test.dart` |
| 9 | 筛选维度与历史版本保留可配：日期范围（近7天/近30天/今年/日期…）+ 属性（置顶/有附件/有子笔记）+ 标签叠加、一键清空；设置页可调最近保留版数（10/30/50/100）与按天保留天数（30/90/180/365） | `data/entry_repository.dart`（`query`）、`state/app_state.dart`、`features/home_page.dart`、`features/settings_page.dart`、`test/entry_filter_test.dart` |

口径说明（多项询问超时后按推荐默认实现，用户可回改）：

- 第 1 项：子笔记命中并入当天主笔记一行，点击打开当天并切到命中子笔记。
- 第 7 项：不改变撤销栈本身，只加固快照选区还原与焦点。
- 第 8 项：段落级拆分，松散列表、跨段引用仍保持整块（脚注引用定义与正文同块）。
- 第 9 项：回收站自动清理未做（属于会自动删数据的数据安全范畴，暂放）。
- 第 6 项：自动更新真实链路需等发布包上传到 `21-XXI/MDiary` Releases 后才可验证（本机检查 GitHub API 曾遇 403 限流）。

产物：`dist/MDiary-2.16.3-windows-x64.zip`（15,530,679 bytes，SHA256 `ffa19787727f8b1f122991d325662dbe4b0114dbf8bc498fddd79202957d2c0f`），
已追加 `dist/SHA256SUMS.txt`。