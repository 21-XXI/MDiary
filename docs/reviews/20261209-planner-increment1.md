# 审查：学习计划 skill 增量 1（skill/多格式材料/StudyPlanner/plan 角色/MCP plan_study）

日期：2026-12-09　｜　类型：feat(ai)　｜　对齐结论：材料=agent 搜存+MCP；落当前库按天；
预览逐条勾选+编辑（增量 2）；配套四项全做（plan 角色本轮，其余增量 2）。

## 改动

- **第 3 个 skill** `skills/diary-planner/`（SKILL.md + references/plan-format.md +
  examples/demo.json）：排期规则（知识单元→由浅入深→按每日投入装箱→螺旋复习→日期连续）、
  任务体写作要求、严格 JSON 约定、质检清单；
- `tool/gen_skill_prompts.dart` 扩展为多 skill 生成（distiller + planner → skill_prompts.g.dart）；
- `lib/rag/material_reader.dart`：文件夹多格式一键读取（md/txt/代码/表格/html 去标签/
  **PDF 抽取**/**docx 迷你 ZIP 解析**/二进制元数据行），带文件头拼接与截断警告；
- `diary_segmenter.planDirectory` 改用 material_reader → **分词导入解除 .md/.txt 限制**；
- `lib/rag/study_planner.dart`：StudyPlanParams(start/days 1–60/hours 0.5–8/focus) +
  planner 提示词 + 复用 parsePlan 与警告；
- `ModelRole.plan`（label/hint）+ profileFor 未配置回退 segment；
- MCP `plan_study`（--allow-write 门禁）：排期→导入**当前库**（条目+标签+附件+notes）→
  返回导入日期与警告；
- 测试 +4：多格式读取、planner 参数/解析、plan 回退、MCP plan_study 门禁与落库。

## 风险与遗留

- docx 迷你 ZIP 只支持 store/deflate 的 word/document.xml；加密/复杂 docx 回落元数据+警告；
- 计划导入当前库为未来日期条目，与「一天一篇」新建逻辑共存（导入不走 _newEntry）；
- 增量 2 待做：计划页 UI（模式切换/参数/逐条勾选编辑）、任务 checkbox 进度、
  模型页 plan 行+fallback/云端 UI、agent web_search 工具。

## 验证数据

- dart analyze 0 issue；flutter test **351 passed**（347+4）。

## 回滚方式

git revert <本提交 sha>；skill_prompts.g.dart 为生成物可重跑恢复。

自审 diff：已执行 git diff --staged 并逐行确认
