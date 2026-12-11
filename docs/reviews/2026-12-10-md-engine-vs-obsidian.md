# MD 渲染引擎 vs Obsidian：差异与不足

**日期**：2026-12-10 ｜ **对象**：`lib/ui/markdown_view.dart`、`markdown_extras.dart`、`markdown_editor.dart`、`lib/data/markdown_document.dart`、`markdown_io.dart` 及依赖 `markdown 7.3.1` / `flutter_markdown_plus 1.0.12` / `flutter_math_fork 0.7.4`
**输入**：`Markdown渲染特性演示.md`（按章节逐条比对，第三列是 MDiary 的实际结果）
**口径**：标记「代码可确定」的结论来自读源码；标「需实测」的是依赖库内部行为，跑一次预览确认后再定。

## 0. 结论摘要

1. **定位不同，不是同一个东西**：Obsidian 是「vault 编辑器 + 链接知识库」，MDiary 是「单篇日记 + 附件 + AI」。所以多数差距不是渲染 bug，而是**知识库层（链接/反链/属性/插件）整个不存在**。
2. **真正的渲染短板集中在 5 处**：Callout、`==高亮==`、`%%注释%%`、预览代码高亮、Mermaid 真渲染——这五项在 Obsidian 是原生，在 MDiary 是纯文本或源码卡片。
3. **分段渲染是本项目最大的架构风险**：`splitMarkdownSegments` 用逐行文本扫描、**不跟踪代码围栏状态**，代码块里出现 `$$`、`![[...]]`、` ```mermaid ` 会把代码块切断；跨段的表格/有序列表/脚注编号也会断。
4. **性能路线和 Obsidian 相反**：Obsidian 用 CodeMirror 6 增量解析 + 块级重绘；MDiary 在分栏/预览模式下**每个按键都全量重解析整篇**（`_onBodyChanged` → `setState`，无防抖），长文会掉帧。
5. **有 5 个新发现不在 E5 backlog 里**（见 §4）：远程图片不渲染、`$` 货币误判公式、代码围栏被分段器破坏、Frontmatter 往返丢键、预览无锚点跳转。

## 1. 逐项对照（按 demo 文件章节）

| # | demo 项 | MDiary 实际 | 与 Obsidian 的差距 |
|---|---|---|---|
| 1 | 标题 H1–H6 | 支持；编辑器有大纲弹窗 | 预览无 TOC 面板、无标题锚点 |
| 2 | 粗/斜/粗斜/删除线/行内码 | 支持 | 无差异 |
| 2.1 | `==高亮==` | **显示原文**（未注册 inline syntax） | 缺；改动量很小 |
| 2.1 | HTML `<u> <kbd> <span style> <sub>` | **标签被忽略、只留文字**（`flutter_markdown_plus` 只为 `sup`、`br`、`img` 内置处理） | 不能靠 HTML 补样式；只有 `<sup>`、`<br>` 可用 |
| 3.3 | 任务列表可勾选 | 支持，点击即改写 md 落库 | 无差异（体验上甚至更顺） |
| 3.4 | 定义列表 | 不支持（显示为段落） | 一致（Obsidian 默认也不认） |
| 4 | GFM 表格与对齐 | 支持 | 无 colspan/rowspan、无表格编辑助手（C3） |
| 5 | 预览代码高亮 | **无**：所有围栏共用一套 `codeblock` 样式，不按语言着色 | 缺（B5）；编辑器内也没有语言着色 |
| 5 | 行号 | 编辑器左侧有（软换行不重算）；预览无 | 预览侧缺 |
| 6.2 | Callout（含折叠） | **不支持**：渲染成普通引用，`[!note]` 原样可见 | 缺（B4），Obsidian 招牌能力之一 |
| 6.3 | 引用嵌套 | 支持 | 无差异 |
| 7.1 | 裸链接自动识别 | 支持（GFM） | 无差异 |
| 7.1 | 页内锚点 `#9-数学公式` | **点了没反应**（`_onOpenReference` 无 anchor 分支） | 缺；预览没有滚动定位接口 |
| 7.2 | `[[笔记]]` | 支持，但**只在「本篇的子笔记」里解析**（`noteBySlug` 遍历 `_attachments`） | 语义不同：Obsidian 是库级；MDiary 是「主笔记 → 自己的子 md」 |
| 7.2 | `[[笔记\|别名]]`、`[[#标题]]`、`[[笔记#小节]]`、`^block` | **全部不支持**：正则 `\[\[([^\]\n]+)\]\]` 把整串当 slug，结果「子笔记不存在」 | 缺 4 种 wiki 语法 |
| 7.2 | 反向链接面板 | **没有**；只有输入 `[[` 时的补全条 | 缺 |
| 7.2 | `![[笔记]]` 嵌入 | 支持，但只渲染 200 字摘要卡片，非整篇嵌入 | 弱化 |
| 7.3 | 标准图片 | 支持，但引用必须是 `assets/<64位sha>.<ext>`（内容寻址） | 兼容性代价：外部 .md 的 `./img.png` 需走导入流程才会重写 |
| 7.3 | 远程图片 `![](https://…)` | **显示「附件缺失」标签**，不加载（`_resolveReference` 只认 64 位 sha） | 缺；日记里贴网图会坏 |
| 7.3 | 图片宽度 `![[img\|320]]` / `<img width>` | 都不支持：前者被当 wiki 嵌入、后者 HTML 被忽略；只有 `cacheWidth:1600` 固定解码 | 缺（B7），也没有 lightbox |
| 7.4 | PDF/音视频嵌入 | 只给可点击标签，用系统程序打开 | 缺内嵌播放/翻页 |
| 8 | 脚注 | **支持**（GFM 扩展集含 `FootnoteDefSyntax`，渲染成有序列表 + 回跳） | 基本一致；但**分段会打断**：引用与定义落在不同段时丢失、每段编号从 1 重来（需实测确认表现） |
| 9 | 数学公式 | 行内 `$…$` 自定义 syntax、块级 `$$` 预拆段；纯 Dart 渲染，无 WebView | 缺 `\ce{}`/`\pu{}`（mhchem）、公式编号、`\$` 转义；aligned/cases/pmatrix 建议实跑确认 |
| 10 | Mermaid | **源码卡片 + 复制**，不渲染 | 缺（B6），v2.5 因 NuGet 取不到 WebView2 回退 |
| 11.2 | `%%注释%%` | **原样显示** | 缺隐藏；HTML 注释两端都不显示 |
| 12 | 标签 `#tag` | 标签是数据库字段（工具栏编辑），正文 `#tag` 只是纯文本 | 语义不同：不能正文打标签、不能按标签跳转 |
| 12 | 属性/Frontmatter 面板 | 无面板；导入只解析扁平 `key: value` | 缺；且**往返丢键**（见 §4.4） |
| 12 | 图谱 | 星图是**时间轴星图**（周/月/年/全部），不是链接图 | 缺「关系图」这一维度 |
| 12 | Canvas / Bases / 模板 / 日记 | 无 | 定位不同，不建议硬追 |
| 13 | 编辑体验 | 语法高亮（正则级）、行号、自动配对、列表续行、Tab 缩进、查找替换、命令面板、wiki 补全 | 缺多光标、块级折叠、表格助手、zen/打字机（C3/C4/C5）；**无 Live Preview** |

## 2. 架构层差异（比单条语法更值得关注）

| 维度 | Obsidian | MDiary 现状 |
|---|---|---|
| 编辑模型 | **Live Preview**：源码与渲染同一处，光标所在行显源码、其余显效果 | **三模式**（编辑 / 分栏 / 预览），要来回切，且分栏无滚动同步（B8） |
| 解析 | CodeMirror 6 增量解析，改一段只重排一段 | 每次按键**全量** `splitMarkdownSegments` + 重建 `MarkdownBody`；`MarkdownEditingController.buildTextSpan` 每帧对每行重跑正则 |
| 渲染单元 | 块级 widget，可懒加载、可折叠 | 已做 ListView.builder 懒渲染（E1），但「一个大 text 段」仍是一次性全排 |
| 链接域 | vault 全局：`[[ ]]` 指向任意笔记，反链/图谱/重命名全库重接线 | 单篇附件域：slug 只在当前日记的子 md 内有效，无全库索引、无重接线（D3 待做） |
| 扩展 | 社区插件 + 主题 + API | 无插件系统；但**代码块即模块**（`mdiary-todo` / 记账 / 阅读，JSON 状态写在 md 里）——这是 Obsidian 不装插件做不到的独有能力 |
| 存储 | 文件即真源，纯 .md 目录 | SQLite 为真源，.md 是导出物；附件按 sha256 去重入库（离线/多端更稳，外链兼容性更差） |

## 3. 可以算「更好」的地方（保持别丢）

- **无 WebView 的公式渲染**：纯 Dart，跨平台一致，macOS/Linux 移植不用背 WebView2 包袱。
- **交互模块块**：待办/记账/阅读直接活在 md 里，数据可读、可被 agent 改（`update_block`），Obsidian 需要 Dataview/Tasks 一类插件才能接近。
- **附件内容寻址**：不会出现「图片路径断了」，导出时再还原成可读文件名。
- **AI/RAG 与 MCP**：检索、日报、soul.md 都在库内，不依赖第三方同步。

## 4. 代码级缺陷（新发现，不在 E5 backlog 内）

### 4.1 分段器不认代码围栏（`markdown_extras.dart:63-143`）

`splitMarkdownSegments` 逐行判断 ` ```mermaid `、`$$`、`![[ ]]`，**没有 fence 状态机**。后果：

- 代码块里出现一行 `$$` → 代码块被切断，后半段变正文；
- 行内代码 `` `$$x$$` `` 命中 128 行的单行 `$$` 正则 → 同样被切；
- 代码块里写 `![[slug]]` 或 ` ```mermaid ` → 变成嵌入卡片 / Mermaid 卡片；
- 分段的副作用：跨段的有序列表重新从 1 编号、脚注编号重置、表格被拆。

修法：扫描时维护 `inFence`（` ``` ` 与 `~~~`，≥3 个反引号或波浪号，允许缩进），fence 内一律进 text buffer。

### 4.2 远程/相对图片不渲染（`markdown_view.dart:167` + `entry_editor_page.dart:338`）

`imageBuilder` 只调 `resolveLocalPath`，`_resolveReference` 只认 64 位 sha，其余一律 null → 「附件缺失」标签。日记里贴 `https://…png` 或从别处粘 `![](./a.png)` 都是坏的。
修法：`imageBuilder` 先判 `http(s)` → `Image.network`（带占位与失败态）；相对路径再走一次「库内相对路径 → 系统文件」兜底。

### 4.3 行内公式误判货币（`markdown_extras.dart:159-169`）

`\$([^\n$]+?)\$` 没有「`$` 后不跟空格、收尾 `$` 前不贴空格」的约束，也不支持 `\$` 转义。实测形态：`价格 $5 到 $10` 会把 `$5 到 $` 当公式渲染，后面 `10` 掉出公式。
修法：`\$(?!\s)([^\n$]+?)(?<!\s)\$(?!\$)` + 先处理 `\$` 转义节点。

### 4.4 Frontmatter 往返丢键（`markdown_document.dart:30-77`、`markdown_io.dart:63-68`）

导入只取扁平 `key: value`（不认数组、多行、嵌套），导出只写 `title/date/tags`。校验：导入一个带 `aliases/status/created` 的 .md 再导出，**这些键全部消失**。与「明文保存、不被厂商锁定」的价值主张冲突。
修法：`MarkdownDocument` 保留 `rawMeta` 原文块，导出时「保留未知键 + 覆盖 title/date/tags」。

### 4.5 预览每键全量重排（`entry_editor_page.dart:183-188`、`749-781`）

`TextField.onChanged` → `setState` → 分栏两栏都重建，预览侧重新 `applyEmoji` + 分段 + 解析 + 布局。10k 字 + 分栏目标 60 FPS 会被这条路径吃掉（`perf_test` 只覆盖列表，不覆盖这个）。
修法：预览侧 200–300 ms 防抖；分段结果按「块文本 hash」缓存，只有变了的片段重建 widget。

### 4.6 预览锚点/内部跳转是死链（`entry_editor_page.dart:363-400`）

`[跳到第 9 节](#9-数学公式)` 和「点击大纲」在评审路径里都收不到：无 anchor 分支、`MarkdownView` 不暴露 ScrollController。同时预览完全没有 TOC。
修法：标题生成 slug（与 Obsidian 规则对齐）+ `GlobalKey` 定位 + 预览右侧 TOC（B4 一部分）。

### 4.7 HTML 支持被高估（`flutter_markdown_plus` `builder.dart:521/531/559`）

只内置 `img`、`br`、`sup` 的处理，`u/kbd/sub/span style/mark` 只保留文字；块级 HTML（`<p>`/`<div>`）依赖 `encodeHtml:false` 走「忽略」路径，内容是否保留需实测。结论：别把 HTML 当样式补丁，走自定义 inline syntax 更可靠。

## 5. 优先级建议（粗估，单人）

**P0（正确性 / 数据安全，约 3–3.5 天）**

1. 分段器加 fence 状态机（0.5d）
2. 远程 + 相对图片兜底（0.5d）
3. 行内公式约束 + `\$` 转义（0.5d）
4. 预览防抖 + 片段缓存（1d）
5. Frontmatter 原文保留（1d）

**P1（用户感知最强的对齐项，约 6–9 天）**

6. Callout 渲染（`> [!type]` + `-` 折叠 + 未知类型回退普通引用）：1–2d，零新依赖
7. `==高亮==`（inline syntax 一条）：2h
8. `%%注释%%` 预剥离（保留原文，仅预览隐藏）：2h
9. wiki 语法补齐：`|别名`、`#标题`、库级解析 + 反链索引表：3–5d
10. 预览代码高亮（不引 WebView；先覆盖 js/py/dart/bash/json，其余等宽）：2–3d
11. 图片宽度 + lightbox（自定义 `img` builder + `InteractiveViewer`）：1–2d

**P2（体验打磨，随版本带走）**

12. 预览 TOC + 锚点跳转、13. 分栏滚动同步（B8）、14. 表格助手（C3）、15. 多光标/undo UI（C4）、16. zen/打字机（C5）、17. 单篇历史 diff（D1）

**不建议追的**：Canvas/Bases、插件市场、图谱自动布局（星图已占位，别做两套图）。

## 6. 建议的落地方式：把 demo 文件变成回归基线

1. 新增 `test/markdown_demo_parity_test.dart`：把 `Markdown渲染特性演示.md` 全文喂给 `MarkdownView`，断言「该出现的出现、该不出现的明确不出现」（如 Callout 未实现时断言出现 `[!note]`，实现后断言出现提示框）。
2. 每个 P1 项完成时，翻转对应的断言（红 → 绿），差值就是本文件的「差距收敛表」。
3. 同步更新 `docs/markdown.md` §6「已知限制」：补「远程图片不渲染」「预览无 TOC/锚点」「块级 HTML 不支持」三条，避免文档承诺高于实现。
