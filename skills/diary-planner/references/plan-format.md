# 学习计划导入格式（plan-format）

与分词导入共用 `days` 结构（见 diary-segmenter/references/import-format.md），差异：

- `body` 为**任务体**（目标/任务 checkbox/复习/产出），非第一人称日记；
- 导入目标为**当前库**（未来日期条目），不新建库；
- 预览支持逐条勾选/编辑（日期、标题、正文）后再导入；
- 任务 checkbox 可在编辑器勾选，进度按 `- [x]` 统计。

MCP 工具：`plan_study`（需 `--allow-write`）：
`{folder?|text?, start_date, days, hours_per_day}` → 排期 → 导入当前库 → 返回摘要。
