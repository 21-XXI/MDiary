# MD 引擎修复包 · 第 1 批对照说明

**日期**：2026-12-10 ｜ **状态**：可接入（analyze 0 issue，23 条测试全绿）
**原则**：只新增，不改旧文件。`git status` 只有 4 个新增项，`lib/ui/markdown_view.dart`、`markdown_extras.dart` 一行未动，随时可对照、可回退。

## 1. 本批交付

| 文件 | 作用 | 行数 |
|---|---|---|
| `lib/ui/md_fix/md_segments.dart` | 围栏感知分段器 + Callout 拆段 + `%%注释%%` 剥离（纯 Dart，可直接单测） | 337 |
| `lib/ui/md_fix/md_inline.dart` | 行内语法：`\$` 转义、公式约束、`==高亮==`、wiki 别名/标题 | 173 |
| `lib/ui/md_fix/md_widgets.dart` | 公式块 / Mermaid / Callout 卡片 / 附件标签 / 嵌入卡 / 图片（含远程 + 灯箱） | 575 |
| `lib/ui/md_fix/md_view_plus.dart` | `MarkdownViewPlus`，与 `MarkdownView` 同签名，可原位替 | 265 |
| `lib/ui/md_fix/md_frontmatter.dart` | Frontmatter 原文保留式往返（纯 Dart） | 196 |
| `lib/ui/md_fix/md_debounce.dart` | `DebouncedMarkdownPreview`，输入→重排解耦 | 70 |
| `test/md_fix_parity_test.dart` | 对照基线测试（23 条） | 359 |
| `test/fixtures/md_render_demo.md` | 基线文件（就是你那份 demo） | — |

验证命令（已在本机跑过）：

```
flutter analyze lib/ui/md_fix test/md_fix_parity_test.dart   → No issues found!
flutter test test/md_fix_parity_test.dart                    → +23 All tests passed!
```

## 2. 逐项对照（旧行为 → 新行为）

| # | 问题 | 旧实现 | 新实现 | 对应测试 |
|---|---|---|---|---|
| 1 | 代码块被切断 | `markdown_extras.dart:63` 逐行扫 `$$`/`![[]`/```` ```mermaid ````，不认围栏 | `splitMdSegments` 维护围栏栈，围栏内一律入文本 | 围栏安全 4 条 |
| 2 | `%`注释 | 无，`%%…%%` 原样显示 | `stripMdComments` 行内+跨行隐藏，围栏/行内码保留 | 注释剥离 2 条 |
| 3 | Callout | 无，`> [!note]` 显成普通引用 | `MdSegment.callout` + `CalloutCard`（14 类配色、`-` 折叠） | 分段 3 条 + 组件 1 条 |
| 4 | 货币误判公式 | `\$([^\n$]+?)\$`，`价格 $5 到 $10` 变公式 | 前后不留空白、后面不接数字，且支持 `\$` 转义 | 行内 3 条 |
| 5 | `==高亮==` | 无，原样显示 | `MdHighlightSyntax` + 主题底色 | 行内 1 条 + 组件 1 条 |
| 6 | wiki 别名/标题 | 整串当 slug，`[[笔记\|别名]]` 解析失败 | 拆成 `slug` / `alias` / `heading` 三个属性 | 行内 1 条 |
| 7 | 远程图片 | `_imageBuilder` 只认 64 位 sha，`https://` 一律「附件缺失」 | `mdImageWidget`：远程走 `Image.network`；本地补灯箱 | 图片分支 1 条 + 整篇 1 条 |
| 8 | 每键全量重排 | `setState` 逐键重解析，分栏双份 | `DebouncedMarkdownPreview` 250ms 批处理 | 手动（预览手感） |
| 9 | Frontmatter 丢键 | 只写 `title/date/tags`，`aliases/status/created` 全丢 | `rawBlock` 原文保留，只覆盖受管键（含多行续行替换） | 往返 2 条 |

行为示例（同一段源码，两版输出）：

```text
输入：> [!abstract]- 点击展开
     > 收起的正文
旧：普通引用块，显示「[!abstract]- 点击展开」
新：可折叠提示框，标题「点击展开」，正文默认收起
```

```text
输入：这支笔价格 $5 到 $10。
旧：$5 到 $ 被渲染成公式，后面 10 掉落
新：整句纯文本（有测试兜住）
```

## 3. 接入清单（逐文件，按顺序做）

**① 换预览组件（3 处调用点）**

- `lib/features/entry_editor_page.dart`
  - L14：`import '../ui/markdown_view.dart';` → `import '../ui/md_fix/md_view_plus.dart';`
  - L482、L751、L767：`MarkdownView(` → `MarkdownViewPlus(`
  - 可选：加 `onWikiLink: (slug, heading) { ... }`，不传则回落旧的 `wiki:$slug` 行为（向后兼容）
- `lib/features/rag_page.dart`
  - L12 import 同上替换；L558、L683 两个 `MarkdownView(` → `MarkdownViewPlus(`（参数完全兼容）

**② 上防抖（可选，但长文必做）**

`entry_editor_page.dart` 里 `EditorMode.preview` 与 `split` 分支的预览改成：

```dart
DebouncedMarkdownPreview(
  controller: _bodyController,
  builder: (context, text) => MarkdownViewPlus(
    data: text,
    resolveLocalPath: _resolveReference,
    // 其余参数照旧
  ),
)
```

注意：预览里的任务勾选/模块编辑会改写 `_bodyController.text`，防抖只是延迟重排，不会丢写回。

**③ Frontmatter 保真（逻辑已备好，需接两行数据）**

`md_frontmatter.dart` 本身不改数据库；要让导出不丢键，导入时得把原文存下来：

```dart
// markdown_io.dart::importDirectory（解析后、create 后）
final doc = parseMdFrontmatter(content);
...
if (doc.rawBlock != null) {
  meta.set('frontmatter.${entry.id}', doc.rawBlock!);  // MetaRepository
}
```

导出侧：

```dart
final raw = meta.get('frontmatter.${entry.id}');
final content = buildMdFrontmatter(
  rawBlock: raw,
  overrides: {'title': title, 'date': yyyy-MM-dd, 'tags': '[a, b]'},
  body: rewriteAssetRefs(entry.bodyMd, assets.names),
);
```

配套：删除条目时顺手 `meta` 清键（或留着也无害，只多几条 kv）。

**④ 收尾（全部切完后）**

- 删除 `lib/ui/markdown_extras.dart`、`lib/ui/markdown_view.dart`；
- 同步处理引用它们的 6 个测试：
  - 删：`test/markdown_extras_test.dart`（断言的是旧分段器）、`test/markdown_view_test.dart`（已被 `md_fix_parity_test` 的组件用例覆盖）
  - 改：`ai_engine_e1b_test.dart`、`ai_engine_e2_test.dart`、`ai_engine_e3_test.dart`、`app_widget_test.dart` 里 `MarkdownView` → `MarkdownViewPlus`，`splitMarkdownSegments` → `splitMdSegments`
- `docs/markdown.md` §6 追加三条限制：远程图片已支持、Callout/高亮已支持、Mermaid 仍是源码卡片。

## 4. 本批没做（下一轮候选）

1. **wiki 库级**：现在 `[[slug]]` 仍只在当前日记的子笔记里找。要做全库语义，得建 `link(entry_id, target_slug, heading)` 索引表 + 反链面板 + 改名重接线（估 3–5 天）。
2. **预览代码高亮**：`flutter_markdown_plus` 的 `SyntaxHighlighter` 只给 `pre` 源码、不给语言，得先把代码块独立成段再自建着色（估 2–3 天）。
3. **预览 TOC + 锚点跳转**：标题 slug 生成 + 滚动定位（估 1 天，顺带修 `[跳到第 9 节](#…)` 死链）。
4. **分栏滚动同步**（B8）、**图片宽度语法**、**Mermaid 真渲染（WebView2 仍卡依赖）**、表格助手/多光标/zen。

## 5. 风险与回退

- **Callout 语义收紧了**：正文里本意是字面文本的 `> [!note]` 会变卡片（Obsidian 行为一致）。
- **`%%` 会被吞**：如有人写「完成度 90%%」这类非注释用法，预览会少字。需要时加一个设置开关（`strip_comments`），默认开。
- **防抖 250ms**：分栏预览比输入慢一拍；如觉得迟钝调 `delay`。
- **回退方式**：删掉 `lib/ui/md_fix/` 与 `test/md_fix_parity_test.dart`，调用点改回 `MarkdownView` 即可；旧文件全程未改。
