# 第 4 批：图片尺寸 / 单元格内换行 / `[[` 补全

日期：2026-12-11　　批次：4／共 4（按约定收尾）　　状态：代码与测试已全绿

---

## 0. 这批解决什么

前三批把「渲染 → 大纲 → 知识库」补齐了，这批收的是三个**每天都会碰到、但一直缺的编辑手感**：

| 旧行为 | 新行为 |
|---|---|
| 想控制图片大小只能改文件本身，`![图\|320]` 里的 `\|320` 会原样出现在 alt 与文件名标签上 | `![图\|320]`、`![图\|320x200]`、`![图\|50%]` 生效；alt 里的尺寸被剥掉，标签只显示 `图` |
| `![[图.png\|320]]` 被当成「子笔记嵌入」，渲染成「嵌入 · 图.png\|320」的空卡 | 是图片就走图片渲染（带尺寸、可点开灯箱）；是笔记才走嵌入卡 |
| 表格里写 `<br>` 会原样显示成 `<br>` 四个字符（你的 demo 里 🔴 那条） | 表格行里的 `<br>` 变成真换行；正文与代码块里的 `<br>` 不动 |
| 写 `[[` 之后没有任何提示，得先记住笔记名再去翻 | `detectWikiTrigger` / `rankWikiCandidates` / `applyWikiCompletion` 一套，接 20 行代码就有 Obsidian 那种补全 |

---

## 1. 新增文件（4 个，都在 `lib/ui/md_fix/`）

### `md_image_size.dart`
| 符号 | 作用 |
|---|---|
| `MdImageSpec.parse(alt)` | 从 alt 剥尺寸：`text` / `width` / `height` / `widthFactor`；认不出就原样当文字 |
| `parseMdDimension('320' / '320x200' / '50%')` | 单一尺寸解析，返回 `(宽, 高, 宽占比)` |
| `isImageRef(ref)` | 扩展名 + `http(s)` 判定，决定 `![[ ]]` 是图还是笔记 |
| `MdWikiEmbedSyntax` | 行内 `![[图.png\|200]]` 的 inline 语法（元素 `wikiembed`） |
| `MdWikiEmbedBuilder` | 上面那个元素的渲染：图片走 `mdImageWidget`，非图片退化成附件标签 |

### `md_table_break.dart`
| 符号 | 作用 |
|---|---|
| `mdCellBreakToken` | 私有区占位字符 `\uE000` |
| `isMdTableRow(line)` | 是否表格行（≥2 个 `\|` 且不是 `---` 分隔行） |
| `normalizeTableBreaks(body)` | 只在表格行里把 `<br>` / `<br/>` / `<br />` 换成占位符，围栏内不动 |
| `MdCellBreakSyntax` / `MdCellBreakBuilder` | 占位符 → 零高、占满整行的 `SizedBox`，逼后面的文字换行 |

> 为什么不能用真实换行：GFM 表格是**按行切分**的，一行就是一行；而 `<br>` 在不带 html 扩展时只是普通文本。所以只能「解析前换成占位符、渲染时换成断行块」。源文件里仍然是 Obsidian / VSCode 都认的 `<br>`。

### `md_autocomplete.dart`（纯逻辑，零控件依赖）
| 符号 | 作用 |
|---|---|
| `detectWikiTrigger(text, cursor)` | 光标前有没有未闭合的 `[[`；已闭合、在写 `\|别名`、在写 `#小节`、跨行、行内代码、围栏代码块内都返回 null |
| `rankWikiCandidates(query, slugs)` | 前缀命中 > 包含命中，再按名字长度；带命中区间用于加粗 |
| `applyWikiCompletion(...)` | 写回 `[[slug]]` / `[[slug#小节]]` / `![[slug]]`，光标落在 `]]` 后；光标停在旧链接中间时会把旧 `]]` 一起吞掉，不会出现 `[[新名]]名]]` |
| `applyWrap(...)` | 工具栏「加粗/斜体」这类包裹插入，保持选区 |
| `mdCursorInFence(text, cursor)` | 围栏判定（补全与工具栏共用） |

### `md_autocomplete_panel.dart`
`MdAutocompletePanel`：补全浮层的内容部分（`Material` 卡片 + 命中加粗 + 键盘选中态），只管画，位置与显隐交给宿主。

---

## 2. 改动文件（都在 `md_fix/` 内，老渲染器一行未动）

| 文件 | 改动 | 兼容性 |
|---|---|---|
| `md_segments.dart` | `MdSegment` 新增 `embedSize` 字段；`MdSegment.embed(slug, {size})`；整行 `![[图\|320]]` 拆成 `slug=图` + `embedSize=320` | 旧调用 `MdSegment.embed('x')` 仍编译（命名可选参） |
| `md_view_plus.dart` | 注册 `MdWikiEmbedSyntax`（排在 `MdWikiSyntax` 前）、`MdCellBreakSyntax`、`wikiembed` / `mdcbr` builder；`MarkdownBody(data: normalizeTableBreaks(...))`；`imageBuilder` 用 `MdImageSpec` 剥尺寸；`embed` 段若为图片改走 `mdImageWidget` | 对外签名不变，仍可原位替 `MarkdownView` |
| `md_widgets.dart` | `mdImageWidget` 新增三个可选参数 `maxWidth` / `maxHeight` / `widthFactor`；内部 `sized()` 包一层 `ConstrainedBox` / `SizedBox` | 旧调用点不传即原行为 |

---

## 3. 对照表（旧 → 新，附测试名）

| # | 场景 | 旧 | 新 | 测试 |
|---|---|---|---|---|
| 1 | `![图\|320](x.png)` | 显示成超宽原图，标签写 `图\|320` | 宽 320，标签只写 `图` | 像素宽 / 宽x高 / 百分比 |
| 2 | `![图\|320x200]` | 同上 | 宽高都约束 | 同上 |
| 3 | `![图\|50%]` | 同上 | 按容器宽 50% | 同上 |
| 4 | `![图\|一段说明](x.png)` | `\|` 后不是尺寸 | 原样保留为 alt，不误当尺寸 | 同上 |
| 5 | `![[图.png\|200]]` | 「嵌入 · 图.png\|200」空卡 | 图片渲染 + 尺寸 + 灯箱 | 整行嵌入分段 / AST 属性 |
| 6 | `![[某笔记]]` | 空卡（子笔记不存在） | 仍是嵌入卡（语义未变） | 走子笔记嵌入卡 |
| 7 | 表格单元格 `<br>` | 显示字面 `<br>` | 真换行 | 表格行里的 `<br>` 变占位符 |
| 8 | 正文里的 `<br>` | 字面 | 字面（不改，避免破坏 HTML 片段） | 同上 |
| 9 | 围栏代码块里的 `<br>` | 字面 | 字面（不被改写） | 同上 |
| 10 | `\| --- \| :---: \|` 分隔行 | — | 不参与改写 | 分隔行不算表格行 |
| 11 | 表格整体渲染 | — | 两段文字都在且不抛异常 | 表格渲染不炸 |
| 12 | 输入 `[[学习笔` | 无提示 | 抽出 `query=学习笔`，候选按前缀排序 | 光标在 `[[` 后能识别关键词 |
| 13 | 已闭合 `[[学习笔记]]` 里打字 | — | 不弹（避免打断编辑） | 已闭合 / 在写别名 / 跨行 |
| 14 | 代码块内 `[[a` | — | 不弹 | 围栏代码块与行内代码里不弹 |
| 15 | 选中候选 | — | 写回 `[[slug]]`，光标在末尾 | 补全写回文本并定位光标 |
| 16 | 光标停在旧链接中间改 | 手改成 `[[新名]]名]]` | 自动吞掉旧 `]]` | 改已有链接不会出现 |
| 17 | 加粗工具栏 | — | `applyWrap` 保持选区 | 工具栏包裹保持选区 |
| 18 | 浮层点选 | — | 回传候选 | 补全面板点选回传候选 |

---

## 4. 接入清单

### A. 图片尺寸 / 表格换行：**无需接线**
两条都在 `MarkdownViewPlus` 内部生效。你只要用第 1 批的替位方式把 `MarkdownView` 换成 `MarkdownViewPlus`，这两项自动生效。

### B. `[[` 补全：20 行接线（编辑器侧）

候选数据源（用第 3 批的表最省事）：

```sql
SELECT DISTINCT title FROM entries WHERE title <> ''
SELECT DISTINCT filename FROM attachments WHERE lower(filename) LIKE '%.md'
```

组装成 slug 列表（子笔记用 `noteSlugOf(filename)`，日记用 `normalizeSlug(title)`，都来自 `md_links.dart`）。

控制器侧：

```dart
MdWikiTrigger? _trigger;
int _activeIndex = 0;
List<MdCompletionItem> _items = const <MdCompletionItem>[];

void _onChanged(String value) {
  final cursor = _controller.selection.baseOffset;
  final trigger = detectWikiTrigger(value, cursor < 0 ? value.length : cursor);
  setState(() {
    _trigger = trigger;
    _activeIndex = 0;
    _items = trigger == null
        ? const <MdCompletionItem>[]
        : rankWikiCandidates(trigger.query, _candidateSlugs);
  });
}

void _pick(MdCompletionItem item) {
  final trigger = _trigger;
  if (trigger == null) return;
  final cursor = _controller.selection.baseOffset;
  final result = applyWikiCompletion(
    text: _controller.text,
    cursor: cursor < 0 ? _controller.text.length : cursor,
    trigger: trigger,
    slug: item.slug,
  );
  _controller.value = TextEditingValue(
    text: result.text,
    selection: TextSelection.collapsed(offset: result.cursor),
  );
  setState(() {
    _trigger = null;
    _items = const <MdCompletionItem>[];
  });
}
```

键盘（上/下/Tab/Enter/Esc）：

```dart
Focus(
  onKeyEvent: (node, event) {
    if (_items.isEmpty || event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      setState(() => _activeIndex = (_activeIndex + 1) % _items.length);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      setState(() => _activeIndex =
          (_activeIndex - 1 + _items.length) % _items.length);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.tab) {
      _pick(_items[_activeIndex]);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      setState(() => _items = const <MdCompletionItem>[]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  },
  child: /* 你的 TextField */,
)
```

浮层摆放（最省事的做法，先跑起来再优化位置）：

```dart
Stack(
  children: <Widget>[
    Column(children: <Widget>[toolbar, Expanded(child: TextField(...))]),
    if (_items.isNotEmpty)
      Positioned(
        left: 12,
        bottom: 12,
        child: MdAutocompletePanel(
          items: _items,
          activeIndex: _activeIndex,
          onPick: _pick,
        ),
      ),
  ],
)
```

> 想精确贴光标：用 `TextPainter` 算 caret 偏移即可，但这属于编辑器细节，不影响补全逻辑本身。

### C. `![[图]]` 与图片尺寸的关系

`![[ ]]` 有两条路径，行为一致、互不冲突：

- **整行** `![[图.png|320]]` → 分段器出 `embed` 段，`md_view_plus` 判为图片后走图片渲染；
- **行内** 句子里写 `![[]]` → `MdWikiEmbedSyntax` 接手，同一个 `mdImageWidget`。

---

## 5. 验证

```powershell
Set-Location "C:\Users\Administrator\Desktop\log\MDiary\apps\client_flutter"
& "C:\src\flutter\bin\flutter.bat" test test/md_fix_parity_test.dart test/md_fix_batch2_test.dart test/md_fix_batch3_test.dart test/md_fix_batch4_test.dart
& "C:\src\flutter\bin\flutter.bat" analyze lib/ui/md_fix test/md_fix_batch4_test.dart
```

- 四组测试合计 **81 条全绿**（23 + 18 + 20 + 20）
- `analyze` → `No issues found!`
- `git status --short` 只有 `??` 新增项；`markdown_view.dart` / `markdown_extras.dart` / `markdown_editor.dart` / `database.dart` / `note_links.dart` **零改动**

---

## 6. 四批总账与剩余缺口

| 批次 | 覆盖 | 是否动 schema |
|---|---|---|
| 1 | 围栏分段、公式块、Mermaid 卡、Callout、`==高亮==`、`%%注释%%`、`\$` 转义、wiki 别名/标题、远程图片 + 灯箱、frontmatter 往返、防抖预览 | 否 |
| 2 | 代码块着色 + 语言角标 + 复制、标题 slug、大纲栏、预览内锚点跳转 | 否 |
| 3 | 库级 `[[ ]]`、反链、断链、改名重接线、`note_link` 索引 | 新建表（不升版本） |
| 4 | 图片尺寸、单元格换行、`[[` 补全、`![[图]]` | 否 |

**仍然没对齐 Obsidian 的（按性价比排序）**：

1. **Live Preview（所见即所得编辑）**——这是最大的架构差，需要自建富文本编辑器或在 TextField 上做装饰层，不是补丁能解决的，建议单独立项；
2. **块引用 `^block`** 的生成与定位（语法层现在把 `#^id` 当小节名收下，不会报错）；
3. **Mermaid 真渲染**——仍卡 `webview_windows` 拉不到 WebView2 包，维持源码卡片；
4. **表格列宽拖拽 / 合并单元格**——flutter_markdown 的 Table 不支持，要自建表格控件；
5. **每键全量重解析**——第 1 批的 `DebouncedMarkdownPreview` 只做了 250ms 防抖，真要提速得上增量渲染，属于性能专项。

到这批为止，「排版层 + 知识库层的可补项」基本收完了；再往前一步就是 Live Preview 和自建表格这两块硬骨头，建议不要塞进同一个批次。
