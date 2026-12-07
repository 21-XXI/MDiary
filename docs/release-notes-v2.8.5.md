# MDiary v2.8.5 发布说明（Windows x64）

发布日期：2026-11-30　｜　版本：`2.8.5+20`　｜　基于 v2.8.4

本版为**技术债清偿版**：四项可修债全部清完，触发式债（sqlite-vec / 平台通道）保持触发条件不变。

## 1. 结构债：AppState 拆分（refactor）

- 2100 行 god object 拆为四个独立 notifier：`AppearanceSettings`（外观）、
  `ModelSettingsController`（模型/RAG 设置/云端/生成器）、`RagController`
  （索引/问答/日报/档案/蒸馏/记忆/agent）、`LibraryController`（切换/导入/合并/备份/压缩）；
- AppState 保留界面态 + 组装根 + LibraryHost，对控制器**同名委托 + notify 转发**，
  页面与测试调用点零改动；v3.0 同步队列只需改 rebind/仓储层。

## 2. 性能债

- 子笔记保存后**单条目重索引**（`runForEntry`/`reindexEntry`，含其附件），不再整库扫描；
  向量模型变化时自动回退整库重建；
- 行号沟与编辑器渲染**同源 span 度量**（含粗体/围栏字体差异），修软换行行号累积漂移。

## 3. 体验债

- **记忆对话流式输出**：逐字显示 + 进行中气泡；失败不落半条回答；
- **附件显式移除**：附件条 × 确认后删索引行、去正文引用、清孤儿字节（共享 sha 保留）；
- 高亮新增斜体 / 删除线 / 代码块围栏整行着色。

## 4. 验证

- `dart analyze` 0 issue；`flutter test` **322 passed**；
- release 构建 + `scripts/smoke.ps1` 通过；
- 审查留档：`docs/reviews/20261130-tech-debt{,-2,-3,-4}.md`。

## 5. 已知限制（不变）

- sqlite-vec 量级触发（当前几千切片暴力 cosine 够用）；平台通道 Windows-only 留 v3.0；
- 高亮仍正则级；MCP 只读 6 工具；未签名。
