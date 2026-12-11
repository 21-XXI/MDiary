# 第 3 批：库级 wiki 链接 + 反链索引（对照说明 / 接入清单）

日期：2026-12-10　　批次：3／共 4　　状态：代码与测试已全绿，未改任何旧文件

---

## 0. 这批解决什么

前两批都在「排版层」：分段、公式、Callout、代码高亮、大纲、锚点。
这批下沉到「知识库层」，也就是你分析报告里判定的真正短板：

| 旧行为 | 新行为 |
|---|---|
| `[[ ]]` 只在本篇的 `_attachments` 里找（`lib/data/note_links.dart` 的 `noteBySlug` 每次遍历当前这一篇的子笔记），跨日记引用一律解析不到 | `[[slug]]` 是**库级**引用：反查全部日记 + 全部子笔记，解析不到时明确归入「断链」，而不是静默变纯文本 |
| 没有反链：读到 B 不知道谁提过 B | `backlinksOf(slug)` 返回「哪篇日记 / 哪篇子笔记 / 第几次引用 / 摘录」，按日记日期倒序 |
| 子笔记改名后，所有 `[[旧名]]` 全部失效，只能手改 | `rewriteMdSlugRefs` 一次性重接全部引用方，代码块内不动、`[[旧名字]]` 这种前缀相同的不误伤 |
| 想找「这条引用在第几行」得自己 grep，而且会命中代码块里的假引用 | `mdRefLines` 直接给行号，跳过围栏代码块 |
| 链接信息没有任何持久化，每次打开都要全库扫一遍 | `note_link` 表做倒排索引，只存「谁指向谁」，真源仍在 `entries` / `attachments` |

一句话：**这批把 `[[ ]]` 从「本篇的一个渲染小特性」升级成「全库的一张关系表」**，反链、断链、改名重接线、出链都是在同一张表上长出来的。

---

## 1. 新增文件（两个，均未触碰旧渲染器）

### `lib/ui/md_fix/md_links.dart`（约 330 行，纯逻辑、零依赖）

| 符号 | 作用 |
|---|---|
| `MdLinkRef` / `MdLinkKind{wiki, embed, note, anchor}` | 一条链接：目标 slug、小节、别名、序位、所在行摘录、原文 |
| `extractMdLinks(body)` | 从正文抽全部链接；复用第 1 批的分段器，**代码块与行内代码里的 `[[ ]]` 不算** |
| `normalizeSlug(s)` / `noteSlugOf(href)` | 标题/文件名 → slug（中文保留，空白与 `/:*?"<>\|#[]` 折成 `-`）；与第 2 批 `mdSlugify` 同口径 |
| `MdNoteDoc` | 一篇可被引用的文档（主笔记或子笔记），带 `isAttachment` |
| `MdBacklinkIndex` | 内存版倒排：`backlinksOf` / `backlinkHits` / `forwardLinks` / `brokenTargets` / `orphans` |
| `rewriteMdSlugRefs(body, old, new)` | 改名重接线，覆盖 `[[a]]`、`[[a\|别名]]`、`[[a#节]]`、`![[a]]` |
| `mdRefLines(body, slug)` | 本篇内所有指向该 slug 的行号（1 起），跳转定位用 |

### `lib/ui/md_fix/md_link_store.dart`（约 330 行，`package:sqlite3` 直连）

| 方法 | 作用 |
|---|---|
| `ensureSchema()` | 幂等建表 + 两个索引，**纯 `CREATE TABLE IF NOT EXISTS`** |
| `reindexEntry(entryId, body)` | 主笔记正文重建索引（先删后插，单事务） |
| `reindexNote(entryId, noteRef, body)` | 子笔记重建索引（`noteRef` 建议传附件 `sha256`） |
| `reindexAll(entries, notes)` | 全量重建，首次启用 / 修索引用 |
| `backlinksOf(slug, excludeEntryId:)` | 反链行：日记标题、日期、是否来自子笔记、子笔记文件名、条数、摘录 |
| `outgoingOf(entryId)` | 出链列表 |
| `resolveSlug(slug)` | slug → 目标（**子笔记优先**，其次日记标题） |
| `renameSlug(old, new)` | 批量改索引里的目标；返回改动行数 |
| `referrerEntryIds(slug)` | 引用了该 slug 的日记 id 集合 —— 改名时喂给正文改写 |
| `brokenSlugs()` | 断链清单（Obsidian 里显示为「待创建笔记」） |
| `deleteEntry(entryId)` | 删日记时清掉它作为引用方的行 |

---

## 2. 表结构与「为什么不升 schema 版本」

```sql
CREATE TABLE IF NOT EXISTS note_link (
  id INTEGER PRIMARY KEY,
  src_entry_id TEXT NOT NULL,   -- 引用方日记
  src_kind TEXT NOT NULL,       -- 'body' 主笔记正文 / 'note' 子笔记
  src_ref TEXT,                 -- 子笔记为附件 sha256；主笔记为 NULL
  target_slug TEXT NOT NULL,
  target_heading TEXT,
  link_kind TEXT NOT NULL,      -- wiki / embed / note
  ordinal INTEGER NOT NULL,
  excerpt TEXT
);
CREATE INDEX IF NOT EXISTS note_link_target ON note_link(target_slug);
CREATE INDEX IF NOT EXISTS note_link_src ON note_link(src_entry_id, src_kind, src_ref);
```

**没有把 `AppDatabase.schemaVersion` 从 3 升到 4。** 理由有三条：

1. 这张表**不是真源**。删掉它不丢任何用户数据，`reindexAll` 随时重建；
2. `ensureSchema()` 全是 `IF NOT EXISTS`，老库直接跑也不报错，省掉 `_migrate()` 里的 `_createV4()` 分支、`VACUUM INTO` 备份与 `ROLLBACK` 路径；
3. 反过来说，如果你更习惯「所有 DDL 都进 `_createV4()`」的单一纪律，把上面 3 条 SQL 原样搬进去、`schemaVersion = 4` 也完全成立 —— 两种接法都不影响这批代码。

`backlinksOf` 里 join 了 `entries(title, entry_date)` 与 `attachments(entry_id, sha256, filename)`，列名与你现有 schema 一致；若你后续给 `entries` 改了列名，只需改 `md_link_store.dart` 里那一段 SQL。

---

## 3. 对照表（旧 → 新，附测试名）

| # | 场景 | 旧行为 | 新行为 | 对应测试 |
|---|---|---|---|---|
| 1 | `[[学习笔记]]` 指向别的日记 | 解析失败 → 退化成纯文本 | 抽为 `wiki` 链接，目标 `学习笔记` | 抽取链接 / wiki 别名… |
| 2 | `[[学习笔记\|点这里]]` | 整串当目标名，必然解析失败 | 别名与目标分离 | 同上 |
| 3 | `[[学习笔记#九月]]` | 不认小节 | 目标 + 小节分开 | 同上 |
| 4 | `![[学习笔记]]` | 与普通链接同待遇 | 单独标 `embed`，可走嵌入卡 | 同上 |
| 5 | 代码块里的 `[[假链接]]` | 会被当成真链接（旧 `noteBySlug` 也是全文正则） | 分段器过滤，不算 | 代码块与行内代码里的链接不算 |
| 6 | 行内代码 `` `[[假]]` `` | 同上 | 剥离行内码后不算 | 同上 |
| 7 | `[[#九月]]` 纯页内跳转 | 当外链处理 | 标 `anchor` + `isInternal`，不进反链 | 纯页内锚点标记为 internal |
| 8 | 网络图 / 附件引用 | — | 明确排除 | 网络图片 / 附件引用不算笔记链接 |
| 9 | 读 B 想找谁提过 B | 无 | `backlinksOf` 按日期倒序返回引用方，带 `hits` | 反链去重并带摘录 |
| 10 | 自引用 | — | `excludeKey` / `excludeEntryId` 可排除 | 自引用被排除 |
| 11 | 指向不存在笔记的链接 | 静默变纯文本 | `brokenTargets` / `brokenSlugs()` 显式列出 | 断链与孤立文档 |
| 12 | 没人引用的笔记 | 无 | `orphans()` | 同上 |
| 13 | 子笔记改名 | 全部引用失效，靠手改 | `rewriteMdSlugRefs` + `referrerEntryIds` 批量重接 | 别名标题嵌入都改… |
| 14 | `[[旧名字]]` 与 `[[旧名]]` | 容易一起被替换 | 靠 `(?=[\]\|#])` 前瞻，不误伤 | 同上 |
| 15 | 改名时围栏里的示例代码 | 会被改坏 | 原样保留 | 同上 |
| 16 | 定位「第几行引用了它」 | grep 会命中代码块 | `mdRefLines` 跳过围栏 | 引用行号定位跳过代码块 |
| 17 | 子笔记与日记同 slug | 不确定谁优先 | 子笔记优先，路径可预期 | resolveSlug 子笔记优先 |
| 18 | 重复保存触发重复索引 | — | 先删后插，`hits` 不膨胀 | reindexEntry…不重复计数 |

---

## 4. 接入清单（按顺序接，每步都可单独验证）

### A. 启动时建表（1 行，必做）

`AppDatabase` 打开成功之后任意位置：

```dart
MdLinkStore(db.raw).ensureSchema();   // 幂等，老库新库都安全
```

> `db.raw` 换成你 `AppDatabase` 暴露 `Database` 的那个 getter（现有代码里 `AppDatabase` 内部持有 `Database _db`，加一个 `Database get raw => _db;` 即可，或直接在 `AppDatabase` 里 `mdLinkStore` 懒加载）。

### B. 保存钩子（两处，必做）

1. 日记正文落库之后（`EntryRepository.save` 或 `entry_editor_page.dart` 的保存路径）：

```dart
store.reindexEntry(entryId: entry.id, body: entry.body);
```

2. 子笔记保存之后（`attachment_repository` 写入 `.md` 附件的那条路径）：

```dart
store.reindexNote(
  entryId: parentEntryId,
  noteRef: attachment.sha256,   // 与 md_link_store 里 src_ref 对齐
  body: noteBody,
);
```

想省事也可以只挂一个「保存后统一重建本篇」的包装函数，代价是每次多扫一遍本篇子笔记，量很小。

### C. 首次启用：跑一次全量（必做一次）

不做这步，老数据没有索引，反链面板会是空的：

```dart
store.reindexAll(
  entries: allEntries.map((e) => (entryId: e.id, body: e.body)),
  notes: allNotes.map((n) => (
        entryId: n.entryId,
        noteRef: n.sha256,
        body: n.body,
      )),
);
```

建议放在「设置 → 维护」里做一个「重建链接索引」按钮，同时兼作出问题时的自愈入口。全量重建是单事务，1 万篇量级在桌面端预计 1 秒级；真嫌慢就分批提交（把 `reindexAll` 里的 `BEGIN/COMMIT` 挪到外层）。

### D. 反链面板（可选，看你 UI 想放哪）

右侧栏或笔记底部：

```dart
final rows = store.backlinksOf(currentSlug, excludeEntryId: currentEntryId);
// rows[i].label → 日记标题或子笔记文件名
// rows[i].excerpt → 命中行摘录，点击可跳转
// rows[i].hits > 1 → 显示「×3」
```

想跳转就用 `store.resolveSlug(row.entryId)` 找到目标日记，再用第 2 批的 `MdPreviewController.jumpToSlug` 定位小节。

### E. 改名重接线（把「改文件名」变成一步操作）

```dart
// 1. 先记下要改谁
final referrers = store.referrerEntryIds('旧名');

// 2. 改真实文件名（attachments.filename），并在正文里重接
for (final id in referrers) {
  final body = ...;                                  // 读该日记正文（含其子笔记）
  final next = rewriteMdSlugRefs(body, '旧名', '新名');
  if (next != body) await saveBody(id, next);         // 走正常保存路径，自动 reindex
}

// 3. 索引里的目标顺手改掉（若第 2 步已全量重建，这步可省）
store.renameSlug('旧名', '新名');
```

注意：**改正文必须走你自己的保存路径**，不要直接 UPDATE，否则 .md 导出、脏标记、撤销栈都会绕过。

### F. 断链提示（可选，但很值）

`store.brokenSlugs()` 直接喂给一个「待创建笔记」列表；点一下就用该 slug 建一篇空笔记，Obsidian 的核心手感就齐了。

---

## 5. 验证

```powershell
Set-Location "C:\Users\Administrator\Desktop\log\MDiary\apps\client_flutter"
& "C:\src\flutter\bin\flutter.bat" test test/md_fix_parity_test.dart test/md_fix_batch2_test.dart test/md_fix_batch3_test.dart
& "C:\src\flutter\bin\flutter.bat" analyze lib/ui/md_fix test/md_fix_batch3_test.dart
```

- 三组测试合计 **61 条全绿**（23 + 18 + 20）
- `analyze` → `No issues found!`
- `git status --short` 只有 `??` 新增项，`markdown_view.dart` / `markdown_extras.dart` / `note_links.dart` / `database.dart` **零改动**

---

## 6. 这批没做（留给第 4 批或你决定）

1. **反链面板的可视化**（关系图）——星图已占位，不重复做第二套；
2. **`[[ ]]` 输入时的补全弹窗**（`markdown_editor.dart` 里接一个 `Autocomplete`，数据源直接用 `store.resolveSlug` 的反向枚举）——属于编辑器侧，半到一天；
3. **块引用 `[[笔记#^blockid]]` 的语法级支持**：抽取层目前把 `^blockid` 当小节名收下（不会报错），但没有块 id 的生成与定位；
4. **图片宽度语法** `![图|320]` / `![[图|320]]`（约半天，改 `md_widgets.mdImageWidget`）；
5. **Mermaid 真渲染**——仍卡 WebView2 依赖，维持源码卡片。

第 4 批建议做「图片宽度 + 表格内换行 + 编辑器补全」，三者都是纯前端，不碰 schema，接起来最快。
