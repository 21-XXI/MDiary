# 技能目录 v2 设计（可扩展技能 + 询问单 + 脚本执行）

日期：2026-12-11　｜　状态：设计定稿，待实现　｜　关联：`docs/reviews/2026-12-11-ai-audit.md`、v2.11.1 技能目录第一版

## 0. 已定的决策

| 决策点 | 结论 |
|---|---|
| 技能形态 | 可扩展：内置 / 提示词 / 脚本三层 |
| 外部技能加载 | 扫描固定目录，放进去就出现，可启用/禁用 |
| 参数录入 | 每次执行都弹询问单，预填上次值 |
| 提示词技能写入 | 只能产出草稿，应用内预览确认后入库 |
| 助手权限 | 放宽：可调外部脚本 + 应用 CLI |
| 脚本确认 | 每次执行都确认，展示命令、工作目录、写入目标、是否联网 |
| 脚本联网 | 允许，但 manifest 声明 + 执行前提示 |
| 脚本写库 | 不允许；只产出草稿 |

## 1. 目标与非目标

**目标**

- 加一个技能不用改应用：外部目录里的 `SKILL.md`（+ 可选脚本）即可出现在助手目录。
- 任何带参数或带副作用的执行，都先过询问单与执行确认。
- 脚本产物统一走「草稿 → 预览 → 入库」，数据库不直接暴露给脚本。
- 内置、提示词、脚本三种技能在同一目录里可搜索、可分组、可启用/禁用。

**非目标（本版不做）**

- 不做真正的沙箱：脚本仍以当前用户权限运行；网络只能声明与提示，不能强制阻断。
- 不自动安装依赖、不自动 `pip/npm install`。
- 不允许脚本直接写 SQLite 或调用应用内部 API。
- 不做技能市场、签名与远程更新（留到 v3）。

## 2. 技能三层

| 类型 | `kind` | 执行方 | 能做什么 | 风险 |
|---|---|---|---|---|
| 内置 | `builtin` | 应用代码 | 切分、计划、蒸馏、命令、设置 | 低（代码受控） |
| 提示词 | `prompt` | 模型 | 按模板生成文本/草稿 | 中（数据范围、云端上送） |
| 脚本 | `script` | 本地进程 | 读写授权目录、跑 CLI、联网 | 高（需每次确认） |
| 应用 CLI | `cli` | 应用内命令 | status/search/reindex 等 | 中（写操作需确认） |

`cli` 不复用 `mdiary.exe --headless` 子进程：应用已在运行，再开一个进程抢 SQLite 写锁不划算，直接在进程内映射到 `runAppCommand`。

## 3. 目录与 manifest

```
<数据目录>/skills/
├── weekly-review/
│   ├── SKILL.md          # 必需，manifest + 提示词模板
│   └── run.ps1           # 可选，脚本技能
└── ledger-export/
    ├── SKILL.md
    └── export.py
```

`SKILL.md` 用 YAML frontmatter + 正文：

```markdown
---
id: weekly-review
name: 周复盘
description: 按周汇总日记，输出做成的事与没做的事
kind: prompt
version: 1
params:
  - key: week
    label: 哪一周
    type: date
    required: true
  - key: tone
    label: 语气
    type: select
    options: [简洁, 详细]
    default: 简洁

data: [diary, soul]     # 允许读取的数据域；不声明就不注入
allow_cloud: false      # 是否允许把片段送到云端模型
output: card            # card | draft
---
请阅读 {{week}} 所在周的日记，按 {{tone}} 的语气复盘，
输出三件做成的事、一件没做成的事、下周一件要调整的事。
```

脚本技能：

```markdown
---
id: ledger-export
name: 账本导出
kind: script
params:
  - { key: month, label: 月份, type: text, required: true }
command: ["pwsh", "-NoProfile", "-File", "export.ps1"]
cwd: "."
timeout_ms: 60000
network: true
writes: [draft]
output: draft
---
把 {{month}} 的账本导出为 markdown 草稿。
```

字段约束：

- `id` 只允许 `[a-z0-9-]`，与目录名一致；重复时后加载的加 `-2` 后缀并标警告。
- `command` 必须是**数组**，禁止字符串拼接与 `shell: true`；参数通过环境变量与 stdin 传，不拼进命令行。
- `cwd` 解析后必须落在技能目录内；`..` 越界直接拒绝。
- `timeout_ms` 上限 5 分钟；超时杀进程树。
- `data` 只接受 `diary / soul / skill / web`，未声明的域不注入。
- `writes` 只接受 `draft / none`；出现 `db` 直接判为非法 manifest。

## 4. 询问单

每次执行都弹，字段按 `params` 生成，预填上次值（按 `skillId + key` 存在 `db/skills_state.json`）。

支持类型：

| type | 控件 | 校验 |
|---|---|---|
| `text` | 单行输入 | 非空、长度上限 |
| `number` | 数字框 | 范围 |
| `date` | 日期选择 | 合法日期 |
| `select` | 下拉 | 必须在 options 内 |
| `folder` | 目录选择器 | 存在且可读 |
| `bool` | 开关 | — |

询问单底部固定显示执行摘要：

```
将执行：pwsh -File export.ps1
工作目录：…/skills/ledger-export
会读取：日记（2026-11 月）
会写入：草稿（需确认后入库）
会联网：是
```

确认后才进入执行；取消不产生任何副作用。

## 5. 执行与权限

新增权限位（助手设置里可见，默认全关）：

- `allowRunSkillScripts`：允许执行脚本技能。
- `allowSkillNetwork`：允许声明了 `network: true` 的技能联网。
- `allowSkillDraftWrite`：允许把草稿写入日记（仍需逐次预览确认）。

执行流程：

1. 解析 manifest → 校验 → 询问单。
2. 生成执行计划（argv、cwd、env、超时、数据注入）。
3. 弹确认（每次，不可跳过）。
4. 启动进程：`argv` 直传，环境变量 `MDIARY_PARAM_*`、`MDIARY_DRAFT_DIR`、`MDIARY_LIBRARY`；stdin 传参数 JSON。
5. 收集 stdout/stderr 与 `MDIARY_DRAFT_DIR` 里的 `.md`。
6. 输出卡片：退出码、耗时、产物数量；失败保留 stderr 前 2000 字。

草稿入库：`draft/*.md` → 预览（标题、日期、标签、正文）→ 用户确认 → 走现有 `ImportWriter` 写入；脚本永远拿不到数据库句柄。

## 6. Agent 集成

- 注册新工具 `run_skill`：参数 `{id, params}`，仅当 `allowRunSkillScripts` 与技能启用时出现在 `allowedFor`。
- 工具 dispatch 里先走 `SkillRunner.plan()`，再 await `confirm(request)`；用户拒绝返回 `{"error":"用户拒绝执行"}`，模型继续对话。
- `runAgentLoop` 增加可选 `confirm` 回调；UI 用 `Completer` 挂起等待弹窗，超时 2 分钟视为拒绝。
- 提示词技能在 agent 里表现为 `use_skill`：注入声明过的数据，产出卡片或草稿，不走进程。
- 结果统一进 `runs.jsonl`：`skill_id`、`kind`、`exit_code`、`duration_ms`、`confirmed_by_user`。

## 7. 目录与信任

- 扫描：启动时 + 技能页手动「重新扫描」；文件 mtime 变化触发重载。
- 展示：来源标记（内置 / 本地 / 导入）、启用开关、最近运行、失败原因。
- 首次启用脚本技能：单独一页展示 manifest、命令、cwd、网络与写入声明，勾选「我知道它会以当前用户权限运行」后才能启用。
- 禁用即从目录与 `run_skill` 的 allowed 列表移除。
- 不在白名单内的命令不特殊对待——确认页就是唯一闸门；因此确认页必须显示**解析后的最终 argv**，不能只显示技能名。

## 8. UI 流程

1. 助手输入区「技能」→ 目录（分组：日记 / 资料 / 计划 / 系统 / 本地）。
2. 点技能卡 → 详情（说明、参数、数据范围、上次运行）。
3. 「运行」→ 询问单 → 执行摘要 → 确认 → 运行卡片（进度、日志折叠、产物）。
4. 草稿 → 预览 → 入库确认。
5. 技能页（设置内）：目录、启停、重新扫描、打开技能文件夹、信任说明。

## 9. 分阶段

**S1 · 骨架与提示词技能**

- manifest 解析、目录扫描、目录 UI 合并内置与外部。
- 询问单（6 种字段、记忆上次值、执行摘要）。
- `prompt` 技能：数据注入、云端授权、卡片输出。
- 验收：放一个 `weekly-review` 到技能目录，无需重启即可出现并跑通；非法 manifest 有明确报错。

**S2 · 脚本技能与确认闸门**

- `script` 技能：argv 执行、cwd 限制、超时、env/stdin 传参、stdout/stderr 收集。
- 每次执行确认、首次启用信任页、权限位。
- 草稿目录与预览入库。
- 验收：脚本无法写库；拒绝确认时零副作用；`..` 与字符串命令被拒。

**S3 · Agent 接入与应用 CLI**

- `run_skill` / `use_skill` 工具、`allowedFor` 权限、`confirm` 回调。
- `cli` 技能映射到 `runAppCommand`，写操作单独确认。
- 验收：助手能自己选技能、弹确认、失败后继续对话；`runs.jsonl` 有完整记录。

**S4 · 分享与作用域**

- 技能导出/导入（zip，校验 manifest）、按库作用域、版本号与更新提示。

## 10. 测试点

- manifest：缺字段、非法 id、重复 id、`command` 为字符串、`cwd` 越界、`writes: db`。
- 询问单：必填为空、数字越界、日期非法、上次值恢复。
- 执行：超时杀进程、非零退出、stderr 截断、草稿数量上限（如 200 个文件）。
- 权限：关闭 `allowRunSkillScripts` 时工具不出现；拒绝确认后模型继续。
- 安全：参数含 `; rm -rf` 不影响 argv；路径含空格与中文正常。
- 回归：内置技能、`/切分`、`/计划`、`/问` 不受影响。

## 11. 待定

- 技能作用域：全局 `skills/` 与库级 `skills/` 是否都支持（当前按全局设计）。
- 提示词技能能否引用其他技能的输出（组合技能）。
- 是否给脚本技能加"仅在指定目录可写"的静态检查（当前靠 cwd + 草稿目录约束）。
- 技能目录的排序与推荐策略（最近使用 / 固定分组 / 手动排序）。
