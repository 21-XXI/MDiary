# 把 MDiary 的 skill 接到 agent（DSH / Claude / 其他）

MDiary 产出两类 skill：

| 类型 | 位置 | 内容 |
|---|---|---|
| 内置 skill | `skills/diary-segmenter/` | 把资料切成日记（SKILL.md + references + scripts） |
| 蒸馏 skill | `<库目录>/db/skill/<时间>/SKILL.md` | 云端大模型按你的 soul.md + 语料生成的"这个人"档案 |

两类都是标准 `SKILL.md` 结构，**可以直接装进任何支持 skill 目录的 agent**。
DSH 的目录约定是 `%USERPROFILE%\.dsh\skills\<name>\SKILL.md`，front matter 必须含 `name` 和 `description`。

## 1. 装成 DSH 的 skill（已接通）

```powershell
# 内置分词器
powershell -ExecutionPolicy Bypass -File scripts\install-skill.ps1 -Source skills\diary-segmenter

# 蒸馏出来的某一份（把目录换成实际的）
powershell -ExecutionPolicy Bypass -File scripts\install-skill.ps1 -Source "C:\...\MDiaryData\db\skill\20261106-173012"
```

脚本会校验 front matter，然后把整个目录复制到 `%USERPROFILE%\.dsh\skills\<name>`。
装好后 agent 的 skill 目录里会多出对应条目（DSH 会热更新，见本次安装后的 catalog）。

**注意**：蒸馏 skill 的 `name` 是 `mdiary-skill-<时间>`，每次蒸馏都是新名字，
旧版本不会被覆盖；不想要旧版本时手动删 `~/.dsh/skills/mdiary-skill-*`。

## 2. skill 与工具的分工

skill 只是**说明书**（告诉 agent 怎么切分、怎么写、输出什么格式），它不能直接读你的日记。
要让 agent 真正查日记，需要"工具"层：

| 能力 | 现状 | 形态 |
|---|---|---|
| 混合检索日记 | ✅ 已实现 | `dart run tool/rag_search.dart --root <库> "查询" --json` |
| 取单篇 / 附件 | ✅（`get_entry` 待封装） | SQLite 直读 |
| 日报 / soul / skill | ✅ | `tool/rag_report.dart`、`tool/rag_soul.dart` |
| MCP server | ✅ 已实现（只读 6 工具，见 §6） | `dart run tool/mcp_server.dart --root <库目录>` |

不走 MCP 时，agent 也可以直接用 CLI：

```powershell
# 让 agent 先检索，再回答
dart run tool/rag_search.dart --root "C:\...\MDiaryData" "去年在杭州吃了什么" --json
```

或把 `tool/` 目录里的 CLI 包装成 agent 的 shell 工具。

## 3. 接 Claude Skills / 其他 agent

- **Claude Code / Claude Desktop（Skills）**：同样把目录放到对应 skills 目录，`SKILL.md` 的
  `name` + `description` 就是 catalog 里显示的条目；
- **OpenAI 助手 / 自建 agent**：把 `SKILL.md` 当 system prompt 的一段，或把
  `references/*.md` 拆成检索片段；
- **任意聊天模型**：直接把 `SKILL.md` 贴进对话，要求"按这个 skill 处理我上传的资料"。

## 4. 蒸馏 skill 的特别说明

蒸馏出来的 `SKILL.md` 现在也带 `name` + `description`：

```yaml
---
name: mdiary-skill-20261106-173012
description: "根据日记库蒸馏出的 skill……"
model: cloud:gpt-4o-mini
created_at: 2026-11-06T17:30:12
source: soul.md + rag/index.sqlite
---
```

所以它既能给别的模型当上下文，也能直接作为 DSH 的 skill 安装。

## 5. 隐私边界

- skill 文件本身是**本地文本**，不含附件原文；
- 蒸馏时摘要会发到云端（见 2.0.3 的云端开关与 DPAPI 加密 Key）；
- 安装到 agent 只复制文本，不上传任何内容；
- `db/skill/` 只增不减，定期清理旧版本。

## 6. MCP server（已实现）

`tool/mcp_server.dart`：JSON-RPC 2.0 over stdio，把日记库以**只读工具**暴露给任意支持
MCP 的 agent（Qwen Code / Claude / DSH 等）。协议与工具逻辑在 `lib/rag/mcp_server.dart`（可单测）。

### 工具面（默认只读 8 个；写入需 `--allow-write`）

| 工具 | 入参 | 返回 |
|---|---|---|
| `search_diary` | `query`（必填）、`k`（默认 5） | 混合检索命中（JSON）：日期/标题/片段/分数/entryId/attachmentId |
| `get_entry` | `id` 或 `date`（YYYY-MM-DD）二选一 | 单篇全文（JSON）：正文 Markdown/标签/附件列表 |
| `get_attachment` | `id` | 元数据 + 本地缓存路径（JSON，**不给字节**） |
| `get_soul` | — | `rag/soul.md` 全文（Markdown） |
| `get_daily_report` | `date` | 当天日报全文（Markdown；report 表优先，文件回落） |
| `list_tags` | — | 标签 + 篇数（JSON） |
| `ask_diary` | `question` | 综合回答（JSON：answer/queries/sources）；需本机 Ollama 交互模型 |
| `agent_ask` | `question` | 受限工具循环 agent（只读工具，步数上限取 agents.json maxSteps）的最终回答 |
| `create_entry`（--allow-write） | `title`/`body`/`date` | 新建日记，返回 id |
| `append_entry`（--allow-write） | `id`/`text` | 向已有日记追加正文 |
| `plan_study`（--allow-write） | `folder`/`text` + `start_date`/`days`/`hours_per_day` | 学习资料排期成按日期学习计划并导入当前库 |

写入默认关闭：不加 `--allow-write` 时这些工具不出现在 tools/list，调用报 -32602。

联网工具（默认关，Agent 设置「联网搜索」/ agents.json `allow_web_search`）：

| 工具 | 入参 | 返回 |
|---|---|---|
| `web_search` | `query`、`k`、`with_text` | Bing RSS 结果（标题/直链/摘要 ≤20 条，DDG 兜底）；`with_text=true` 附前 3 条正文 |
| `web_fetch` | `url`（必填，http/https）、`max_chars` | 单页正文（去脚本样式，默认 6000 字）；正文过短或反爬占位会报错 |
| `save_material` | `name`/`text` | 存到 `<数据目录>/materials/<时间戳>/`，返回 folder 可喂 `plan_study` |

「搜 → 存材料 → plan_study 排期导入」一键链由此成立；agent_ask 循环内同样可用这三个工具。

**软件命令不进 MCP**（2.10.3 起）：`app_*`（重建索引 / 日报 / soul / 自检）需要应用内的命令宿主，
MCP CLI 进程没有宿主，之前那段暴露逻辑永远不会注册，已删除。需要跑这些命令时用
`mdiary.exe --run-command <name>`（一次性执行、写 JSON、带退出码），或在应用内发 `/命令 <name>`。

### 启动与配置

```bash
dart run tool/mcp_server.dart --root <库目录或数据目录> [--model bge-m3] [--base-url <url>]
```

Qwen Code（`~/.qwen/settings.json`，本机已配好）：

```json
{
  "mcpServers": {
    "mdiary": {
      "command": "C:\\src\\flutter\\bin\\cache\\dart-sdk\\bin\\dart.exe",
      "args": ["run", "tool/mcp_server.dart", "--root", "<数据目录>"],
      "cwd": "<仓库>/apps/client_flutter",
      "timeout": 120000
    }
  }
}
```

Claude Desktop（`claude_desktop_config.json`）与其它 host 同构：`command` + `args`（+ `cwd`）。
DSH 若支持 MCP 亦然；不支持时继续用 §2 的 CLI 方式。

### 边界与注意

- **只读**：日记库与索引库都以只读连接打开（不迁移、不写 PRAGMA）；app 在写时 WAL 允许并发读。
  唯一副作用：`get_attachment` 可能重建附件磁盘缓存（缓存本就设计为可重建）。
- **回收站条目不可见**；错误消息不含日记正文；stdout 只走协议，日志在 stderr。
- `search_diary` 需要 Ollama embedding（默认 bge-m3）；**模型不可用时自动退化为关键词检索**。
  索引未建立时报错并给出重建指引（应用内「重建索引」或 `rag_search --reindex`）。
- **多库**：`--root` 指到哪个库目录就读哪个库；指数据目录时读默认库 `db/`。
  要接当前库以外的库，把 `--root` 换成对应库目录（见 `libraries.json`）。
- Windows 下需要 `sqlite3.dll`：默认找 `build/windows/x64/runner/Release/`，
  可用 `MDIARY_SQLITE_DLL` 指定（与 rag_search 相同）。
  **常驻接入时务必用 `MDIARY_SQLITE_DLL` 指向发布包里的稳定副本**：
  MCP 进程会锁定所加载的 dll，若指向 build 目录会导致下次构建 INSTALL 步骤
  「Permission denied」失败（2026-11-30 出包时实际踩过）。
- 测试：`test/mcp_server_test.dart`（握手 / 只读工具 / 错误语义 / 只读边界 / 工具目录与注册表同源）。
