# 开发方案：助手 Agent（harness + 软件命令）与 RAG 模型层完善

日期：2026-12-09　｜　状态：**待拍板**　｜　基线：v2.9.2+24　｜　预计 7–8 个工作日

## 0. 目标

两条主线、三个必须跑通的场景：

- **A 线 · 助手 = agent**：把「助手」从纯聊天升级为可执行工具循环；
  harness 可配（预算/权限/确认/追踪），并**接通软件自己的命令**（重建索引、日报、摘要、soul、检索、蒸馏、排期、分词、备份、自检）。
- **B 线 · RAG 模型层**：六个角色（chat/generate/segment/memory/embed/plan）走**同一套运行时**，
  参数、降级、健康、统计、向量一致性全部补齐。

验收场景：

| 场景 | 输入 | 期望 |
|---|---|---|
| S1 资料→计划 | 「找最新大模型资料，存到 Desktop\论文，排 7 天 2 小时」 | 搜索→落盘（预览）→排期→入库（确认）全在应用内完成 |
| S2 运维 | 「重建索引并生成今天的日报」 | agent 调 `app.reindex` + `app.report`，卡片显示结果与耗时 |
| S3 模型异常 | 云端 401 / 思考型空正文 / 上下文超限 | 报错带错误码与处置建议；角色降级链生效；健康面板可见 |

## 1. 现状盘点（证据在代码里）

### 1.1 助手

| 能力 | 现状 | 问题 |
|---|---|---|
| 普通对话 | `assistant_panel._sendPlain` → `state.streamMemory` | **零工具**，纯聊天；所以用户看到「我不能联网、不能写文件」 |
| `/问` | `runAgentLoop` + 3 个只读工具（search/get_entry/get_soul） | 工具集写死在 `switch` 里 |
| `/切分` `/计划` `/蒸馏` `/设置` | 各自卡片 + `_run()` | 与 agent 无关的硬编码链路；状态塞在 card payload |
| MCP | `mcp_server` 14 个工具（只读 8 + 写 4 + 联网 2） | 与 in-app 两套实现，`web_search/save_material` 只在 MCP |
| 协议 | JSON 文本 ReAct，`_firstJson` 截 `{...}` | 坏 JSON 直接抛；无 schema 校验；无自纠回合 |
| 预算 | `maxSteps` 1–10，默认 3 | 无 token/耗时上限；**关面板不取消**；失败丢中间观察 |
| 权限 | `AgentConfig` 6 个 bool | 无法表达「允许写到哪个目录」；`save_material` 只能写 `<数据>/materials/<stamp>` |
| 观测 | `<库>/agent/runs.jsonl` 5 字段 | 无工具名/参数/耗时/token/trace id |
| CLI | `tool/*.dart` 五个脚本（daily/report/search/soul/mcp） | exe 无参数入口（main.dart 不读 args）；应用内无法调用 |

### 1.2 RAG 模型层

| 项 | 现状 | 问题 |
|---|---|---|
| 角色分发 | `completeForRole` / `streamForRole` / `ragAnswerer` / `ragSummarizer` 四段 if-else | 同一件事四种写法，参数各自丢失 |
| 参数 | `CloudCompleter(...)` 只传 baseUrl/model/key | **profile.temperature 被丢弃**；`max_tokens` 全用默认；`numCtx` 只在 chat 本地生效 |
| 降级 | `_fallbackModelFor` 仅「同 baseUrl 本地模型」 | 云端失败无降级；跨地址一律不降 |
| 探测 | `testModelProfile`：Ollama 查模型列表、云端 GET `/models` | 不真跑一次，测不出无效 Key 权限、JSON 能力、思考型空正文 |
| 统计 | 无 | 不知道哪个角色慢/贵/失败率高 |
| embed | 索引记 `embed_model`/`embed_dim` 并在变化时重建（`semantic_indexer`） | `ModelRole.embed` **未被消费**：永远走 `rag_settings.embedModel` 的本地 Ollama，角色下拉是装饰 |
| 结构化 | 云端 `response_format:json_object`；Ollama `format:'json'`（`summarizer`） | 解析失败只靠 `withAiRetry`，无「带错误信息修复一轮」 |

## 2. 目标架构

```
助手 UI ── IntentRouter ──┬─ 宏工具（有副作用，预览+确认）
                          └─ runAgentLoop（只读/低风险，自由 ReAct）
                                    │
                          ToolRegistry（name/schema/domain/executor）
                          ├─ diary.*     （现有 3 只读 + create/append/update_block）
                          ├─ web.*       （search / fetch / materialize）
                          ├─ app.*       （软件命令：reindex/daily/report/soul/search/skill/plan/backup/diag）
                          └─ fs.*        （save_material → 授权目录）
                                    │
                    MCP tools/list（由同一 registry 生成）   外部 agent 共用同一实现

RAG 各功能 ── ModelRuntime（role → profile → params/thinking/budget/fallback/trace）
              ├─ OllamaAdapter（num_ctx / num_predict / format=json）
              └─ OpenAICompatAdapter（thinking / max_tokens / tools / response_format）
```

新增文件（约 1,600 行含测试）：

| 文件 | 职责 |
|---|---|
| `lib/agent/tool_registry.dart` | 工具定义 + JSON Schema + 域校验；`descriptors` 供 MCP |
| `lib/agent/run_context.dart` | `budget{steps,tokens,ms}` / `CancelToken` / `TraceRecorder` / 错误码枚举 |
| `lib/agent/app_commands.dart` | 软件命令注册表（in-process 实现），CLI/MCP/in-app 三方同源 |
| `lib/agent/intent_router.dart` | 自然语言/斜杠 → 宏工具或循环；歧义时反问一条 |
| `lib/rag/model_runtime.dart` | 角色运行时：构造、参数、降级链、探测、统计 |
| `tool/agent_eval.dart` | 评测入口（fake 模型 + 本地假 HTTP） |

数据格式（都是「读旧写新」）：

```jsonc
// agents.json v2
{
  "version": 2,
  "budget": { "max_steps": 6, "max_tokens": 30000, "max_ms": 180000 },
  "domains": { "read_diary": true, "write_diary": true, "web": false,
               "app_commands": false, "fs_export": true },
  "export_roots": ["C:\\Users\\Administrator\\Desktop\\论文"],
  "confirm": { "before_write": true, "before_destructive": true },
  "trace": { "level": "full", "keep_days": 14 }
}

// models.json v2（profile 增加，全部有默认值）
{ "max_tokens": 4096, "timeout_ms": 180000, "context_window": 0,
  "thinking": "auto", "supports_json": true, "supports_tools": false }
```

## 3. A 线增量

### A1 工具注册表 + 协议层（0.5 d）

- 14 个 MCP 工具 + 3 个 in-app 工具合并成一张表；`mcp_server.toolDescriptors` 改为 `registry.descriptors`；
- 协议：先发原生 `tools`（`tool_calls` 解析），400/不支持则退回 JSON ReAct（按 baseUrl 记忆，复用 thinking 那套）；
- 参数校验失败 → 把「schema 错误 + 你的参数」回灌一次让模型自纠，再失败才抛 `E_BAD_ARGS`；
- 测试：registry 快照、descriptor 与 schema 一致、坏 JSON 自纠、未知工具拒绝。

### A2 RunContext：预算 / 取消 / 追踪（0.5 d）

- `runAgentLoop` 改为接收 `RunContext`；每步记 `{step, tool, args, ok, ms, tokens, errorCode}`；
- 关面板/切库/新会话 → `cancel()`，500 ms 内停；
- 超预算 → 抛 `E_BUDGET`，但把已完成步骤作为「部分结果」返回，卡片可展开；
- `runs.jsonl` 升 v2（保留旧 5 字段，新增 `trace_id/model/steps_detail/error_code`），旧版本读新行仍兼容（未知字段忽略）。

### A3 权限域 + 目录授权（0.5 d）

- `AgentConfig` v1 → v2（上面 schema），旧 6 个 bool 映射到 domains；
- `fs_export` 只在用户**选择目录**后授权，路径规范化（`p.canonicalize`）+ 越界拒绝 + 只允许 `.md/.txt`；
- 设置卡片：域开关、授权目录列表（可撤销）、确认策略、预算；
- 测试：越界写入拒绝、符号链接/`..` 穿越拒绝、撤销后立即失效。

### A4 软件命令接通（1 d）

- `app_commands.dart` 把现有能力收成命令（**不重复实现**，直接调服务层）：
  `reindex / daily / report / soul / search / skill / plan / import_folder / backup / diag`；
- 每个命令声明 `domain` 与 `destructive`：`import_folder`、`plan` 属 destructive（会建条目），必须先出预览卡片确认；
- MCP 增加 `app_*` 工具，用 `--allow-commands` 单独把关（默认关），`destructive` 需 `--allow-write` 同时开；
- exe 增加 headless 入口：`mdiary.exe --run-command app.daily --json --root <库>`；
  结果同时写 `<库>/agent/cmd-<ts>.json`（不依赖控制台编码），stdout 尽力输出 UTF-8；
- 测试：命令幂等、缺参数报 `E_BAD_ARGS`、headless 退出码、`--allow-commands` 关闭时拒绝。

### A5 场景宏工具（1 d）

- `research_to_plan(topic, folder, days, hours)`：`web.search` → `web.fetch`（正文抽取）→
  逐篇 `fs.save_material`（`01-<标题>.md` + 头部来源 URL）→ `app.plan` → 预览卡片；
- `diag()`：打包 `error.log` + `runs.jsonl` 尾 200 行 + `models.json`（去 Key）+ index meta → `<库>/agent/diag-<ts>.zip`，报告只说结论；
- IntentRouter：`/资料`、`/资料→计划`、`/自检` 三条显式命令；自然语言命中关键词时**只提示**可用的命令，不自动执行（沿用「自然语言不自动跑管线」）；
- 测试：S1 全链路（假网络 + 假模型）、落盘文件名规范、确认前不写盘。

## 4. B 线增量

### B1 统一 ModelRuntime（1 d）

- 一个入口：`complete(role, prompt, {maxTokens, json, cancel})` / `stream(role, prompt, {cancel})`；
- `completeForRole`、`streamForRole`、`ragAnswerer`、`ragSummarizer`、plan/memory 全部改走它；
- profile 参数真正生效：`temperature / max_tokens / timeout / num_ctx / thinking / response_format`；
- 角色级覆盖：`role_params`（如 `plan.material_chars=80000`、`segment.max_tokens=6000`）；
- 测试：同 profile 在四个入口拿到同一参数快照；温度/预算断言。

### B2 降级链与探测（0.5 d）

- 角色降级链（主 → 备 1 → 备 2），触发条件：连不上 / 超时 / 429 / 5xx；
  **不触发**：401/403（Key 问题）、`E_BAD_ARGS`、空正文（那是预算问题，已单独重发）；
- 云端 → 本地降级默认关（隐私），用户勾选「允许回落到本地模型」才生效；
- `testModelProfile` 改真探测：1 token 补全 + JSON 能力 + 思考型空正文检测，返回结构化结论
  （`ok / auth_failed / model_missing / json_unsupported / empty_content`）；
- 测试：401 不降级、超时降级、探测四类结论。

### B3 健康与统计（0.5 d）

- 每次调用写 `<数据>/model_stats.jsonl`：`{at, role, profile, ms, ttft_ms, chars_in, tokens_out, ok, error_code}`；
- 设置页「模型」增一列：近 7 天成功率 / P50 首字 / 平均耗时；异常项高亮；
- 测试：统计聚合、按角色过滤、坏行跳过。

### B4 向量角色闭环（0.5 d）

- `ModelRole.embed` 真正生效：`RagController` 用角色 profile 造 embedder（默认仍本地 Ollama）；
- 索引 meta 增加 `embed_profile_id`；与 `embed_model`/`embed_dim` 任一变化 → 标记需重建并提示；
- 云端 embedding 默认禁止（隐私），要开需在角色里显式选云端 profile + 二次确认；
- 测试：换角色 → 索引标记重建；维度变化 → 自动重建；云端 embed 未确认时拒绝。

## 5. 里程碑

| 里程碑 | 范围 | 工期 | 出包 | 验收门槛 |
|---|---|---|---|---|
| **M1** harness 地基 | A1 + A2 + 日志 v2 | 1 d | 2.10.0 | analyze 0、测试全绿、runs v2 可读、取消生效 |
| **M2** 权限 + 命令 | A3 + A4 | 2 d | 2.11.0 | 越界写入拒绝、`app.*` 幂等、headless 退出码正确、MCP 同源 |
| **M3** 场景打通 | A5 | 1.5 d | 2.12.0 | S1 全链路通过（假网络）、确认前零写入 |
| **M4** 模型层 | B1–B4 | 2 d | 2.13.0 | 六角色同源、降级/探测/统计可用、embed 生效 |
| **M5** 评测与收尾 | eval + 文档 + 验收 | 1.5 d | 并入 2.13.0 | 10 条 fixture 10/10，P95 步数 ≤ 4 |

## 6. 评测（`tool/agent_eval.dart`）

10 条 fixture，每条记录 `通过/步数/耗时/错误码`：

1. 计划 7 天（思考型模型空正文 → 自动加预算后成功）
2. 材料 27 万字（硬上限 + 卡片提示）
3. `web` 关闭时请求 `web.search` → `E_TOOL_DENIED`，整轮不中断，模型改用局部材料
4. 坏 JSON 一次 → 自纠成功（第 2 步产出合法调用）
5. 超预算 → `E_BUDGET` + 部分结果可展示
6. 取消 → 500 ms 内退出，无残留进程/连接
7. `app.reindex` 幂等（两次结果一致）
8. 授权目录外写入 → 拒绝且不落盘
9. 云端 401 → `E_AUTH`，不进降级
10. 摘要 JSON 非法 → 一次修复重试后成功

门槛：10/10；P95 步数 ≤ 4；零未捕获异常；每个失败都要有 error_code。

## 7. 兼容与回滚

- `agents.json` v1 直接读（6 bool → domains），v2 写回；旧版本读 v2 只取认识的字段，不崩；
- `models.json` v1 → v2 全部新字段有默认值，旧版本忽略新字段；
- `runs.jsonl` v2 追加字段，旧 UI 只读 5 个旧字段；
- 索引 meta 新增 `embed_profile_id`，缺失视为空（不触发重建）；
- 回滚：`git revert` 单个里程碑提交；数据文件向后兼容，无需迁移脚本。

## 8. 风险与不做

**风险**

- 原生 `tool_calls` 各厂商差异大 → 探测 + 按 baseUrl 记忆，文本 ReAct 永远保留兜底；
- 写用户目录是破坏性能力 → 目录授权 + 规范化 + 只写 `.md/.txt` + 落盘前预览，三条缺一不可；
- 命令接通可能被模型误用（如 `import_folder` 建库）→ 列入 destructive，必须卡片确认，不进 ReAct 白名单；
- 统计文件增长 → 按 30 天滚动截断。

**不做**

- 任意 shell / PowerShell 执行；
- 插件市场、多 agent 编排、浏览器自动化；
- 未经确认自动改日记正文、自动建库；
- 云端 embedding 默认开启。

## 9. 待拍板

1. **目录授权**：选择器「记住这个目录」（推荐）／仅本次／设置页白名单管理？
2. **联网**：默认关、首次 `/资料` 引导开启（推荐）／保持全关？
3. **headless**：给 exe 加 `--run-command`（推荐，便于外部 agent 与计划任务）／只做应用内？
4. **云端→本地降级**：默认关、用户勾选后才允许（推荐）／始终禁止？
5. **默认预算**：steps 6 / 30000 tokens / 180 s 是否可接受？
