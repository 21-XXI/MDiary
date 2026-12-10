# Agent 设置与工具权限（v2.10.3）

> 管的是内置助手（左栏「助手」面板）、MCP server 与 headless CLI。
> 配置存 `<数据目录>/agents.json`，运行日志按库写在 `<库>/agent/runs.jsonl`。

## 配置项

| 项 | 说明 | 默认 |
|---|---|---|
| 步数上限 | 工具循环最多几步（1–12） | 6 |
| 字数预算 | 提示词 + 模型输出累计上限（字符 / 1.6 折算 token） | 30000 |
| 时长预算 | 单次任务最长耗时 | 180 秒 |
| 检索日记 | 允许 `search_diary` / `get_entry` / `get_soul` | 开 |
| 写入日记 | 允许写库类工具（当前仅 MCP `--allow-write` 用） | 关 |
| 联网搜索 | 允许 `web_search` / `web_fetch`（Bing RSS + 抓正文） | 关 |
| 软件命令 | 允许 `app_*`（重建索引 / 日报 / soul / 自检…） | 关 |
| 允许导出到磁盘 | 允许把资料写进「导出目录」 | 关 |
| 导出目录 | 授权过的绝对目录列表，子目录继承授权 | 空 |
| 写前确认 | 有副作用的卡片先预览再执行 | 开 |
| 记录运行日志 | 写 `<库>/agent/runs.jsonl` | 开 |

破坏性工具（`save_material`、分词/排期这类建库操作）**永不进自由工具循环**，
只能从卡片显式触发，这是硬编码规则，不是开关。

## 工具表（`ToolRegistry.standard()`）

| 工具 | 权限域 | 作用 |
|---|---|---|
| `search_diary` | read_diary | 混合检索日记与附件 |
| `get_entry` | read_diary | 取单篇全文 |
| `get_soul` | read_diary | 读 soul.md |
| `web_search` | web | Bing RSS 搜索（DDG 兜底） |
| `web_fetch` | web | 抓单个 http/https 页面正文（去脚本样式、按字数截断） |
| `save_material` | fs_export | 写材料到授权目录（破坏性，不进循环） |
| `app_search` | read_diary | 软件检索命令 |
| `app_reindex` / `app_daily` / `app_report` / `app_soul` | app_commands | 幂等的后台命令 |
| `app_skill` / `app_status` | app_commands | 预览 skill / 自检 |

同一张表给三处用：应用内助手（`/问` 的工具循环）、MCP `tools/list`、`--run-command` headless。
提示词里的工具签名也由这张表生成（`protocolHint`），加新工具只改表，不会再出现
「加了工具但模型不知道」的情况。

**三处能力边界**（2.10.3 收敛，别再各写一份）：

| 入口 | 有 `app_*` | 有写工具 | 说明 |
|---|---|---|---|
| 应用内 `/问` | 是（开后端有命令宿主） | 否 | 写操作走卡片，破坏性工具不进循环 |
| MCP `tools/list` | **否** | `--allow-write` | 只读 6 + `ask_diary`/`agent_ask` + `web_search`/`web_fetch`/`save_material`/写入 4 件；命令请用 headless |
| headless `--run-command` | 是 | 是（按命令） | 一次性执行、写 JSON、`exit(code)` |

## 对话角色（skill / 纯对话）

聊天框上方「角色：…」按钮切换，按库记住（`meta: memory_skill`）：

| 选项 | 行为 |
|---|---|
| 纯对话（`__plain__`） | 不注入 skill，只带滚动摘要 + 最近 20 条对话；**不需要「读取 skill」权限** |
| 模型默认预设（`__model__`） | 同上，语义上表示「用模型自己的风格」 |
| 最新 skill | 跟随最新一份 skill（默认） |
| 指定 skill | 用某一份 skill 当人设 |

`/问`（检索问答）不受这个开关影响，它始终走工具循环 + 引用。

滚动摘要按「带不带 skill」分文件：skill 角色写 `agent/chat_summary.md`，
纯对话 / 模型预设写 `agent/chat_summary-plain.md`。所以从 skill 切到纯对话时，
旧摘要里的人设口吻不会漏进新对话（2.10.3）。

## 目录授权

- 首次往某个目录写资料时弹一次确认，勾「允许并记住」后写入 `agents.json` 的 `export_roots`；
- 判定用「规范化路径 + 是否在其下」，`..` 穿越和同前缀兄弟目录（`D:\学习\数学系`）都会被拒；
- 设置页可随时移除某个目录，移除后该目录立刻写不进去。

## 运行日志

```
<库>/agent/runs.jsonl
{"kind":"ask","at":"...","steps":2,"ok":true,"message":"回答 412 字",
 "trace_id":"t-...","tools":"search_diary","model":"hy4-flash","error_code":"E_BUDGET"}
```

- `trace_id` 串起同一次任务的每一步；`steps_detail` 里有工具名、参数摘要（截 120 字）、耗时；
- 不记录 prompt、日记正文与材料全文，只记摘要与字符数。

## Headless

```
MDiary.exe --run-command reindex [--force] [--json]
MDiary.exe --run-command search --query 杭州 --k 8
```

结果同时写 `<数据目录>/agent/cmd-<时间戳>.json`，退出码 0 成功 / 1 失败 / 2 参数错误；
不带参数时行为和以前完全一样（正常拉起窗口）。

## 限制

- 自然语言不会自动跑管线（重建索引、排计划这类写操作必须显式命令或点卡片）；
- 应用内 `/问` 的联网工具要手动打开「联网搜索」才会出现在允许列表里；
- 权限只作用于内置 agent 与 MCP，不影响设置页里的整库导出。
