# MD 引擎修复包 · 第 2 批对照说明

**日期**：2026-12-10 ｜ **状态**：可接入（analyze 0 issue，41 条测试全绿）
**仍旧只动 `lib/ui/md_fix/` 与新增测试**：`markdown_view.dart`、`markdown_extras.dart` 一行未改。

## 1. 本批新增/改动

| 文件 | 变化 | 行数 |
|---|---|---|
| `lib/ui/md_fix/md_code.dart` | **新增**：轻量代码分词器（6 种语言族）+ `CodeBlockView`（语言角标、复制、横向滚动、明暗两套配色） | 463 |
| `lib/ui/md_fix/md_outline.dart` | **新增**：`MdHeading` / `mdHeadings()` / `MdPreviewController`（跳转通道）/ `MdTocPanel`（大纲栏） | 258 |
| `lib/ui/md_fix/md_segments.dart` | 改写：新增 `code`、`heading` 两种片段；围栏不再塞进文本段；ATX 标题独立成段并生成 slug | 345 |
| `lib/ui/md_fix/md_view_plus.dart` | 改写为 StatefulWidget：代码着色、标题带 key、页内锚点、可滚动定位、可选右栏大纲、隐藏 frontmatter | 476 |
| `test/md_fix_batch2_test.dart` | **新增** 18 条（分段/分词/标题/slug/锚点/演示文件） | 217 |

验证（本机实测）：

```
flutter analyze lib/ui/md_fix test/md_fix_parity_test.dart test/md_fix_batch2_test.dart
  → No issues found!
flutter test test/md_fix_parity_test.dart test/md_fix_batch2_test.dart
  → +41 All tests passed!
```

## 2. 逐项对照（旧行为 → 新行为）

| # | 能力 | 第 1 批后 | 第 2 批后 | 测试 |
|---|---|---|---|---|
| 1 | 预览代码高亮 | 所有围栏同一套 `codeblock` 灰底，不认语言 | 按语言着色（注释/字符串/数字/关键字/类型/函数），左上角显示语言，右上角复制 | 分词 4 条 + 组件 1 条 |
| 2 | 预览行号 | 无 | 仍无（故意不做：与正文行号重复，且懒渲染下会抖） | — |
| 3 | 预览大纲 | 无，只有编辑器里的弹窗大纲 | `MdTocPanel` 右栏大纲，当前小节高亮，点条目滚动定位；也可只取 `mdHeadings()` 自己摆 | 大纲 2 条 |
| 4 | 页内锚点 `[跳到第 9 节](#9-数学公式)` | 交给 `_onOpenReference`，命中不了任何分支 → 死链 | 命中标题即滚动定位；命中不了才交回外部 | 锚点 1 条 |
| 5 | frontmatter | 预览把 `---` 当分隔线、把 `title: …` 当正文 | 预览隐藏整块（与 Obsidian「属性」一致）；导出仍靠 `md_frontmatter.dart` 保真 | 2 条 |
| 6 | 标题里的行内格式 | 标题是纯 Text，`## **粗**` 会露星号 | 标题走 `MarkdownBody`，粗体/行内码/`==高亮==` 正常渲染 | 1 条 |
| 7 | 分栏滚动同步（B8） | 无 | **只备好接口**：`scrollController` 可外部传入，编辑器侧接上即可联动 | — |

对照示例（同一段源码）：

```text
输入：
```python
# 计算
def fib(n: int) -> int:
    return n
```

第 1 批：灰底纯文本，无语言提示
第 2 批：左上「python」角标 + 复制按钮；# 计算 斜体灰、def/return 蓝、int 青、数字绿
```

```text
输入：## 9. 数学公式 …… [跳到第 9 节](#9-数学公式)

第 1 批：点了没反应（死链）
第 2 批：滚动到「9. 数学公式」并停在该标题顶部
```

## 3. 接入清单

**① 预览替位（与第 1 批相同，仍是同一套换法）**

```dart
// lib/features/entry_editor_page.dart
import '../ui/md_fix/md_view_plus.dart';   // 替代 '../ui/markdown_view.dart'
...
MarkdownViewPlus(data: ..., resolveLocalPath: _resolveReference, ...)  // 3 处
```

```dart
// lib/features/rag_page.dart：2 处 MarkdownView( → MarkdownViewPlus(
```

**② 想要预览右栏大纲（推荐，代价 1 个字段）**

```dart
// entry_editor_page.dart 的 State 里
final MdPreviewController _preview = MdPreviewController();

@override
void dispose() {
  _preview.dispose();
  super.dispose();
}

// 预览分支
MarkdownViewPlus(
  data: _bodyController.text,
  resolveLocalPath: _resolveReference,
  controller: _preview,
  useTocPanel: true,       // 内建右栏；窄窗建议 false，自己摆 MdTocPanel
  tocWidth: 200,
)
```

窄窗（<900）两种摆法：
- 简单版：`useTocPanel: false`，用时把 `MdTocPanel(controller: _preview)` 塞进抽屉/侧栏；
- 三栏版：`Row(children: [主编辑, VerticalDivider, MdTocPanel(controller: _preview)])`。

**③ 页内锚点自动生效**

传不传 `controller` 都能用（组件内部有兜底 controller）。唯一区别：传了才能从外部（大纲/其他面板）发起跳转。

**④ 分栏滚动同步（可选，B8）**

```dart
final ScrollController _editorScroll = ScrollController();
final ScrollController _previewScroll = ScrollController();

MarkdownViewPlus(..., scrollController: _previewScroll);
// 编辑器 TextField(scrollController: _editorScroll)
// 两个 controller 各加一个 listener，按 maxScrollExtent 比例互推
```

**⑤ 注意 DB 里的旧渲染器引用**

`md_segments.dart` 的 `MdSegment` 改成单一构造器 + 命名工厂，工厂签名与第 1 批一致（`MdSegment.text/math/mermaid/embed/module/callout/heading/code`），`callout` 的参数是 `type/title/body/folded`。旧文件里没有引用，若你另写了代码引用到 `calloutTitle:` 这类字段名，按此改。

## 4. 本批没做 / 下一批

1. **wiki 库级 + 反链（最重，建议下一批）**：`[[slug]]` 现在仍只解析「当前日记的子笔记」。要做真库级需要：
   - 新表 `note_link(src_entry, src_attachment, target_slug, heading, kind)`，索引时随保存增量更新；
   - `noteBySlug` 从「本篇附件」扩到「全库附件索引」；
   - 反链面板（查出引用当前子笔记的所有主笔记段落）；
   - 改名重接线（`slug` 变了要批量改引用，等价于 Obsidian 的 rename）；
   - 估 3–5 天，且要动 schema，需要写迁移。
2. **图片宽度语法** `![图|320](…)` 与 `![[图|320]]`：`md_widgets.mdImageWidget` 里加宽度解析即可（半天）。
3. **Mermaid 真渲染**：仍卡 WebView2 依赖（`nuget` 取不到 `Microsoft.Web.WebView2`），可换 `flutter_inappwebview` 或预置 SDK 缓存。
4. **表格内换行/合并、多光标、表格助手、zen/打字机**（E5 里原计划项）。

## 5. 风险

- **标题被拆成独立段**：如果某处依赖「一个 MarkdownBody 里含标题」的行为（比如自写的 `fitContent` 布局），观感会略有差异——标题上下间距由组件统一给（H1/H2 上 18、其余 12，下 4），比原样式表更规整。
- **setext 标题（`===` / `---` 下划线式）不拆段**：仍按正文渲染，不参与大纲。要支持得先和 setext 与分隔线的歧义说清楚，本批故意回避。
- **代码分词是正则级**：嵌套模板字符串、多行字符串（python 三引号）会退化成逐行，颜色可能不完美，但**不会丢字改字**（有测试断言 token 拼接等于原文）。
- **滚到锚点是「估算 + 校正」**：`ListView.builder` 懒构建下无法直接算高度，最多 8 轮逼近；实测同页跳转稳定，超大文档（>1 万段）可能多跳一两次才能停稳。
- **回退**：删 `lib/ui/md_fix/` + 两个测试文件，调用点改回 `MarkdownView` 即可；旧文件从头到尾没动过。
