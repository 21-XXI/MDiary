# 开发计划：MD 引擎扩展（三级架构 + 交互模块 + 限制扩展 + 三栏书写 UI）

日期：2026-12-09（修订 v2：折入引擎缺失审计）　｜　状态：已确认，E1 开工　｜　目标版本：2.9.0

## 0. 对齐结论

- **三级架构**：主 md = 导览（人机共编：agent 导入学习计划/todo，人写心得）；
  子 md = 具体学习笔记（人写）；附件 = 参考资料。
- **模块化一天**：主 md 中用代码块承载模块，渲染为可交互空间；
  首批模块：**todo 计划 / 记账 / 每日阅读** + **注册式模块框架**。
- **模块状态存储**：**md 内嵌 JSON**（单一真源；交互编辑直接改写代码块）。
- **限制扩展**：附件**可配置、默认 500MB**（流式入库）；md 文字硬截断改自适应预算。
- **书写 UI**：**三栏**（主 md｜子 md 笔记｜附件面板），可折叠，窄窗退化标签页。

## 0.5 引擎缺失审计（2026-12-09，折入增量）

- **B1 预览 checkbox 静态**：flutter_markdown_plus 有 `checkboxBuilder` 钩子未接 → **E2** 接交互勾选改写 md；
- **B2 md 内链不能应用内导航**：`_onOpenReference` 只处理 assets→系统/http→浏览器；
  子 md 链接被丢给系统编辑器、相对/wiki 链接静默忽略 → **E3** 应用内导航（主→子打开子编辑器）；
- **B3 wiki 链接/嵌入/反链** 无 → **E3**（子 md 稳定 slug + `[[slug]]`/`![[slug]]` + 反链面板）；
- **B4 脚注/callout/预览 TOC**、**B5 预览代码高亮**、**B6 mermaid 渲染**、
  **B7 图片 lightbox/尺寸**、**B8 滚动同步** → **E5 打磨**；
- **C1 高亮正则级**、**C2 自动完成（附件/子笔记/[[ ]]/slash）**、**C3 表格助手**、
  **C4 多光标/undo UI**、**C5 zen/打字机/当前行** → C2 进 **E3**，其余 **E5**；
- **D1 单篇版本历史/diff**、**D3 跨库链接重接线** → **E5/backlog**；
- **A/E 类**（模块引擎/三级语义/限制/懒渲染/三栏/update_block/内存）→ E1–E3 如下。

## 1. 增量 E1：引擎基础（限制 + 懒渲染 + 模块框架）

- `attachment_store`：默认 100MB → **500MB**；设置页「数据」附件上限配置
  （`settings.json attachment_max_mb`）；**流式入库**：分块 sha256 + sqlite 增量 blob IO
  + 流式缓存复制（500MB 不进内存）；超限明确拒绝；
- 文字自适应：`summarizer.maxBodyChars` 6k→20k；`material_reader.maxChars` 60k→200k；
  `diary_segmenter.maxChars` 同步；`attachment_text.maxBytes` 200KB→1MB；
  soul/skill 输出预算保留；主/子 md 编辑存储无硬上限；
- `markdown_view` **懒渲染**：segments 改 ListView.builder（调用方去掉外层 SingleChildScrollView）；
  图片加 cacheWidth 限解码；
- **模块框架** `lib/modules/`：ModuleSpec{lang,title,parse,serialize,build} + 注册表；
  fenced 语言 `mdiary-*` 分发；坏 JSON → 错误卡片保留原文；
  `block_edit.dart`：findBlocks/replaceBlock（按 lang+index 定位改写）；
  MarkdownView 增 `onModuleChanged` 回调 → 编辑页改写正文立即落库；
- 测试：流式入库边界/内存、块改写往返、坏 JSON 卡片、懒渲染 smoke。

## 2. 增量 E2：三模块 + 交互 checkbox

- **todo**：items[{id,text,done,priority,minutes}]；勾选/添加/删除/优先级；进度+分钟合计；
  学习计划导入可选生成 ```mdiary-todo 块；
- **记账**：rows[{id,amount,category,note,ts}]；加行 dialog、日合计、分类小计、行编辑/删除；
- **阅读**：items[{id,book,pageFrom,pageTo,excerpt}]；进度条、摘录、添加/编辑；
- **B1**：MarkdownView 接 `checkboxBuilder` → 普通 `- [ ]` 预览可勾选改写 md；
- 每模块 schema 校验+容错+稳定键序；测试：往返/交互改写 md 断言。

## 3. 增量 E3：三级正式化 + 三栏 UI + 导航/补全 + agent 块编辑

- 三栏（左主 md｜中子笔记列表+编辑｜右附件面板）可折叠；<900 退化标签页；
- 子 md 语义正式化 + **稳定 slug**（文件名规范化入库 meta）；
- **B2 应用内 md 导航**：assets/*.md 与相对 md 链接打开子笔记编辑器；
- **B3 wiki/嵌入/反链**：`[[slug]]` 渲染为内链、`![[slug]]` 嵌入子笔记摘要块、反链面板；
- **C2 自动完成**：`[[` 触发子笔记补全、附件引用补全、slash 命令（模块块/表格/公式）；
- MCP `update_block`（--allow-write）：{entry_id, lang, index, json}；
- 测试：三栏 widget、子笔记建/编、内链导航、wiki 往返、update_block 门禁。

## 4. 增量 E4：出包 2.9.0 + 文档

- minor bump；构建/冒烟/全量；出包+SHA256+覆盖安装 C:\MDiary+tag；
- architecture「三级架构与模块引擎」节；user-guide 书写 UI 章重写；release-notes；每增量审查留档。

## 5. 增量 E5（打磨，可延后）

B4 脚注/callout/TOC；B5 预览代码高亮；B6 mermaid 渲染；B7 lightbox/尺寸；B8 滚动同步；
C1 高亮升级；C3 表格助手；C4 多光标/undo UI；C5 zen/打字机/当前行；D1 单篇历史/diff；D3 跨库重接线。

## 6. 风险与对策

- 500MB 内存：增量 blob IO + 流式哈希 + 失败回滚；
- 长文卡顿：懒渲染 + 模块块独立 setState + 图片 cacheWidth；
- 坏模块 JSON：错误卡片 + 原文保留 + 重置按钮；
- 窄窗：断点退化标签页；键序漂移：serialize 固定键序。

## 7. 验收（人工）

- 主 md 插 ```mdiary-todo → 预览勾选 → 源码 JSON 同步；agent update_block 生效；
- 普通 `- [ ]` 预览可勾选；记账合计/阅读进度正确；
- 主 md 点子笔记链接应用内打开；`[[slug]]` 跳转/嵌入正确；
- 500MB 边界与内存平稳；三栏折叠/窄窗退化；子笔记与参考附件分区。
