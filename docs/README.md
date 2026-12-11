# MDiary 开发文档地图

> 当前版本：**v2.11.0**（已出包）。本文件是 docs/ 的入口：
> 先读哪份、每份管什么、哪些已过时，都在这里。更新：2026-12-11。

## 1. 新开发者阅读路线

1. 仓库根 `README.md` —— 功能总览、开发命令、数据位置、快捷键
2. `project.md` —— 需求源头：目标 / 非目标 / 验收 / 技术约束 / 交付状态
3. **`architecture.md`** —— 当前架构（v2.8.2）：分层、数据、RAG 子系统、技术债、演进切面
4. `schema.md` —— 数据库表结构与生命周期
5. `rag.md` + `models.md` + `agent.md` —— AI 子系统三件套
6. 按需查功能文档（§3）；改代码前读 §5 流程规范

## 2. 需求与架构

| 文档 | 内容 | 时效 |
|---|---|---|
| `project.md` | 需求源头：Must/Should/非目标、验收清单、技术约束、各版交付状态 | ✅ 现行（交付状态记到 v2.7） |
| `architecture.md` | **架构总览（v2.8.2）**：分层与依赖纪律、启动流程、数据架构、关键流程、RAG/AI 子系统、平台集成、偏差登记、技术债 | ✅ 2026-11-30 重写 |
| `schema.md` | 主库表结构（schema v2）、数据生命周期、备份迁移 | ✅ 头部已修正（原停留在 v1/%APPDATA%） |
| `backlog-v1.1.md` | v1.0 审计遗留清单：A/B 组已全部修复；**C 组性能阈值（FTS5 触发条件）仍有效** | ✅ 现行 |

## 3. 功能文档

### RAG / AI

| 文档 | 内容 | 时效 |
|---|---|---|
| `rag.md` | 索引库结构、切片规则、增量指纹、混合检索（RRF）、CLI 用法 | ✅ 现行（2026-11-30 头部对齐 v2.8.2） |
| `models.md` | 统一模型管理：models.json、六角色、迁移、DPAPI；**v2.10 增补统一运行时 / 降级链 / 统计 / 探测 / 向量闭环** | ✅ 现行（v2.10） |
| `agent.md` | 助手 Agent：工具注册表、权限域、预算/取消/追踪、目录授权、软件命令、headless | ✅ 现行（v2.10.0 重写） |
| `agent-integration.md` | skill 装进外部 agent（DSH/Claude）、CLI 工具面、**MCP server（§6，已实现）** | ✅ 现行 |
| `memory.md` | 记忆对话：skill 人设、chat.jsonl、提示词规则 | ✅ 现行（2026-11-30 补 v2.8.2 预设选择/无 skill 回退） |
| `skill.md` | 蒸馏：输入/产物/提示词要点 | ✅ 现行（2026-11-30 补 v2.8 预览→确认、统一模型管理） |
| `segmenter.md` | 分词导入：流程、JSON 约定、限制 | ✅ 基本现行（含 2.8.1 notes） |
| `bench-ollama.md` | 本机实测：qwen3:8b ~10.5 tok/s、bge-m3 ~5.5 切片/秒 | ✅ 数据有效（2026-11-06，换硬件需重测） |

### 客户端功能

| 文档 | 内容 | 时效 |
|---|---|---|
| `markdown.md` | 公式 / Mermaid / 符号面板书写指南 | ✅ 现行（v2.5） |
| `star-map.md` | 星图实现（v2.6 宇宙方案） | ✅ 现行 |
| `_archive/star-map-concepts.md` | 星图概念稿（4 方向选型，历史决策记录，含概念图） | 📦 已归档 |
| `design-assets.md` | 美术资源清单：无自有美术，58 个 Material 图标替换指引 | ✅ 现行（v2.3.1 盘点） |
| `user-guide.md` | 用户使用说明（v2.8.3，2026-11-30 重写） | ✅ 现行 |
| `_archive/user-guide.md` | 旧版使用说明（v1.0） | 📦 已归档 |

## 4. 验收与发布

> 过时/历史文档统一放 **`docs/_archive/`**（清单与归档原因见 `_archive/README.md`）；
> 正文按原样保留，不再随代码更新。

| 文档 | 内容 |
|---|---|
| `_archive/acceptance-v1.1.md` / `_archive/acceptance-v2.0.md` | 历史版本手工验收清单（已归档） |
| `manual-test-v2.8.md` | v2.8 手工测试清单（**当前回归基线**） |
| `acceptance-v2.10.3.md` | v2.10.3 人工验收清单：A 组 harness / A2 组对话角色 / B 组找资料 / C 组模型层 / D 组 MCP+headless / E 组回归（UI 结构按 2.10.4 看 `release-notes-v2.10.4.md`） |
| `_archive/delivery-v1.0.md` | v1.0 交付记录（已归档） |
| `release-notes-v1.0 … v2.8.2.md`（16 份） | 逐版发布说明：改动 / 验证数据 / 已知限制。**查「某功能哪版做的、当时怎么验证的」首选这里** |
| `reviews/` | 每个功能/发布提交的审查留档（范围/改动/问题/风险/验证/回滚） |

## 5. 开发流程速查

```powershell
# 日常验证（提示词重生成 + analyze + test + build）
powershell -ExecutionPolicy Bypass -File scripts\verify.ps1
# 出包（中文路径自动走 C:\mdiary_build 联接；--no-tree-shake-icons）
powershell -ExecutionPolicy Bypass -File scripts\build.ps1 [-Clean]
# 提交审查核验
powershell -ExecutionPolicy Bypass -File scripts\check-commits.ps1 -Count 10
```

- Git：Conventional Commits；`main` 受保护；提交前 `git add -p` / `git diff --staged` 自审，
  正文按 `.gitmessage` 五段（改动/原因/风险/验证/回滚）；**改代码/打包/配置的提交必须配
  `docs/reviews/YYYYMMDD-<topic>.md`**（纯文档提交可省略）。
- 质量门槛：analyze 0 issue、test 全绿（v2.9.0 基线 376 + 2 skipped）、release 构建成功。
- 新增图标不用逐个验证树摇（build.ps1 已统一 `--no-tree-shake-icons`）。
- 改蒸馏提示词：改 `skills/diary-distiller/SKILL.md`，verify 会自动重生成 `skill_prompts.g.dart`，
  **不要手改生成文件**。

## 6. 当前状态与开发方向（2026-11-30 评估）

**状态**：v2.11.0 已出包（2026-12-11，预览引擎整体升级：代码着色 / Callout / 库级 `[[ ]]` + 反链 /
`[[` 全库补全 / 图片尺寸 / 单元格换行，508 tests）。v2.10.5：三级导航改覆盖层（浮在左栏列表之上、不再占位）。v2.10.4：主界面重排（左栏下部三级导航「主笔记 1 / 子笔记 2 / 附件 3」竖排
+ Agent 助手改右侧独立可折叠栏 + 子笔记就地编辑、`ChildNotePage` 删除；426 tests）。
v2.10.3：工程收尾（工具目录同源 + `web_fetch` + MCP 去 `app_*` 死分支
+ 统计轮转 + 摘要按角色隔离）。v2.10.2：对话角色开关（skill / 纯对话）+ `/问` 轨迹可见。
v2.10.1：修多词中文搜索串味 + 正文门槛 + web_probe。v2.10.0 内容：助手 harness（工具注册表 / 权限域 / 预算取消追踪 /
目录授权 / 软件命令 / headless）+ 找资料闭环（Bing RSS → 抓正文 → 预览写入 → 排计划）
+ 模型统一运行时（降级链 / 探测 / 统计 / 健康度 / 向量闭环）。**C:\MDiary 覆盖安装 v2.11.0**，
按 `acceptance-v2.10.3.md` 人工过一遍（UI 结构以 2.10.4 为准，见 `release-notes-v2.10.4.md`；
Markdown 渲染以 `release-notes-v2.11.0.md` 为准）。
v2.9.0 已出包并覆盖安装 C:\MDiary（2026-12-09）：学习计划 diary-planner skill +
MD 引擎扩展（三级架构三栏 UI / `mdiary-*` 交互模块 / wiki 互链嵌入反链 / 500MB 可配流式入库）
+ Agent 助手右抽屉（单对话流+工具卡片+多会话+slash 命令，旧导航四路由删除）。
v2.8.6：AI 问题清单 P0–P3；v2.8.5：技术债清偿。v1.1 backlog A/B 组已清；
v2.x RAG 路线（索引/问答/日报/soul/蒸馏/分词/记忆/模型统一）已全部落地。
backlog：会话标题自动摘要、改名断链重接线、附件补全、反链缓存、E5 打磨清单。

**建议优先级**（详细论证见 architecture.md §11）：

| 优先级 | 方向 | 理由 |
|---|---|---|
| P0 | 发布 v2.8.3（消化 HEAD：边界修复 + 分词附件 + MCP server）；user-guide 已重写 | 让交付物与代码、文档一致 |
| ✅ 已做 | MCP server（只读 6 工具，stdio CLI，接入本机 Qwen Code；2026-11-30） | ask_diary / 写入工具留作后续按需扩展 |
| P1 | 性能债：附加笔记保存改单条目重索引；向量检索预留 sqlite-vec 替换点 | 大库体验的直接瓶颈 |
| ✅ 已做 | AppState 四控制器拆分；单条目重索引；外观独立 notifier；记忆对话流式；附件显式移除；编辑器行号/高亮 | 2026-11-30，322 tests |
| P2 | i18n（2.6 候选）、FTS5（>5000 篇触发） | 跨平台前置 / 量级触发 |
| P3 | v3.0：Go 同步服务（契约先行）+ Android 移植；pgvector 复用 chunk/embedding | project.md 既定路线，字段已预留 |
| 长期 | 插件体系（先固化 skill/MCP 扩展点，不急于造框架）、模型内化与本地 RL | me.md 愿景；RL 研究风险高，先做模型评测积累 |
