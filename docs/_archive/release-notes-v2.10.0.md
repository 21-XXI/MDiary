# MDiary v2.10.0 发布说明（Windows x64）

发布日期：2026-12-10　｜　版本：`2.10.0+25`　｜　基于 v2.9.2

v2.10.0 把内置助手从「一个大模型 + 一个 prompt」改成了**受约束的工具循环**，
并把模型调用收敛到**统一运行时**：参数、降级、统计、探测只在一个地方生效。
同时补上了「找资料 → 写材料 → 排学习计划」这条真实使用路径。

## 一、助手 Agent（harness）

- **工具注册表**：`ToolRegistry.standard()` 一处声明工具名、说明、JSON Schema、权限域、
  是否破坏性；应用内助手、MCP `tools/list`、headless 命令共用同一张表，不会再出现
  「三个入口三套参数」。
- **权限域**：读日记 / 写日记 / 联网 / 软件命令 / 导出目录 五个域，设置卡片可逐项开关；
  破坏性工具（写材料、建库类操作）**永不进自由工具循环**，只能从卡片显式触发。
- **预算与取消**：默认 6 步、30000 字、180 秒；超预算带 partial 抛 `E_BUDGET`，
  关面板即取消（`E_CANCELLED`），不再有「关了面板后台还在跑」的任务。
- **自纠**：模型给出非 JSON、未知工具、参数不合法时，把错误回灌让它改一次（最多两次），
  再不行才报 `E_BAD_OUTPUT` / `E_TOOL_DENIED` / `E_BAD_ARGS`。
- **追踪**：每次任务有 `trace_id`，`agent/runs.jsonl` 里记工具名、参数摘要（≤120 字）、
  耗时、字符数；不记 prompt 和日记正文。
- **目录授权**：首次往某个目录写资料时弹一次确认，勾「允许并记住」写入 `agents.json`；
  判定是「规范化路径 + 在其下」，`..` 穿越与同前缀兄弟目录都会被拒。
- **软件命令**：`app_search / app_reindex / app_daily / app_report / app_soul / app_skill /
  app_status` 七个命令，应用内 `/命令`、MCP（开启 `allow_app_commands`）、headless 三处同源。
- **Headless**：`mdiary.exe --run-command reindex|daily|report|soul|skill|status|search`
  （`--force/--query/--date/--k/--json`），结果写 `agent/cmd-<时间戳>.json`，退出码 0/1/2；
  不带参数时行为不变。

## 二、找资料闭环（`/资料`）

- 新命令 `/资料 <主题> [到 <目录>]`（也有「资料」chip）：搜索 → 抓正文 → **预览卡片** →
  确认写入 → 卡片上直接「接着排 7 天计划」，把材料变成按日期的学习计划。
- 搜索改用 **Bing RSS**（`cn.bing.com/search?...&format=rss`），DuckDuckGo HTML 只作兜底：
  实测国内 DDG 完全不可达，之前的 MCP `web_search` 等于摆设。
- 抓正文只允许 http/https，限 2 MB / 单篇 4000 字，脚本样式全 strip；抓不到正文时
  退化成搜索摘要并在卡片上标注原因，不会假装成功。
- 文件名 `01-标题.md`，去 Windows 非法字符、截 40 字，重名自动加 `-2`。

## 三、RAG 模型层

- **统一运行时** `ModelRuntime`：`max_tokens` / `timeout_ms` / `temperature` / `num_ctx`
  在所有非流式路径上真正生效（之前摘要路径会丢参数）。
- **降级链**：`models.json` 新增 `roles_fallback`，主模型失败自动切一次备用；
  **401/403 不降级**（配置问题，换模型只会继续失败），备用无 Key 直接跳过。
- **探测**：设置页「测试」改成真发一条 JSON 请求，区分 `auth_failed` / `model_missing` /
  `unreachable` / `empty_content` / `json_unsupported`。
- **统计与健康度**：每次调用写 `model_stats.jsonl`；设置页新增「模型健康度（近 7 天）」，
  按角色给成功率、平均耗时、失败次数，失败率 >20% 标红。
- **向量闭环**：`embed` 角色只接受本地 profile，换模型立即重建运行时并提示重建索引，
  不会静默混用两套向量。
- **MCP 同源**：`web_search` 改走统一实现（Bing RSS，`k`/`with_text` 参数），
  `app_*` 在开启 `allow_app_commands` 时按注册表暴露；顺手修了 `update_block`
  描述符挂错开关（之前 `--allow-write` 但没开联网时它不出现在工具列表里）。

## 四、验证

- `flutter analyze`：No issues found；
- `flutter test`：**409 通过 / 2 跳过**（新增 agent harness、web_tools、research、
  model_runtime、MCP app_* 等用例）；
- `dart run tool/agent_eval.dart`：**10/10 通过**（越权工具自纠、坏 JSON 自纠、参数自纠、
  步数/字数预算、取消、空正文、导出越界、命令幂等、401 不降级）；
- 新增文档：`docs/agent.md` 重写、`docs/models.md` 增补运行时/降级/统计/探测。

## 五、已知限制

- 应用内 `/问` 的 `web_search` 需要手动打开「联网搜索」才会进允许列表；
- `save_material`（写材料）仍只走卡片，不进自由循环；
- MCP 的 `app_*` 仅在提供了命令宿主且显式开启时可用，纯只读启动不注册；
- 自然语言不会自动跑写管线，重建索引/排计划必须显式命令或点卡片（沿用既有约定）。

## 六、升级

解压覆盖到新目录即可，数据目录（`MDiaryData/`）原样保留；`agents.json` / `models.json`
向后兼容，旧配置首次启动自动补默认值（步数 6 / 30000 字 / 180 秒）。
回滚：装回 2.9.2 包覆盖，`agents.json` 里新增的键会被忽略，无数据风险。
