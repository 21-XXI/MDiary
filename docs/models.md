# 统一模型管理（v2.7 第一步）

> 所有模型的唯一入口：设置 → **模型**。配置（profile）与角色（role）分开，一个配置可被多个角色复用。

## 结构

```
<数据目录>/models.json
{
  "version": 2,
  "profiles": [
    {"id": "builtin-chat", "name": "内置 · 对话", "provider": "llama",
     "base_url": "", "model": "qwen3-8b",
     "api_key": "", "temperature": 0.3, "num_ctx": 0}
  ],
  "roles": {"chat": "builtin-chat", "generate": "builtin-generate", "embed": "builtin-embed"}
}
```

## 角色

| 角色 | 默认用途 | 说明 |
|---|---|---|
| `chat` | RAG 问答、对话生成 | 可内置 / 云端 |
| `generate` | 摘要、日报、soul、蒸馏 | 可内置 / 云端 |
| `segment` | 分词切分（2.7 第二步） | 可内置 / 云端 |
| `memory` | 记忆对话（2.7 第三步） | 可内置 / 云端 |
| `embed` | 向量索引 | **仅内置引擎**（向量不出本机） |

角色未设置时回退内置默认模型（qwen3-8b / bge-m3），保证升级不炸。

## 迁移

首次启动如果没有 `models.json`：

- 直接生成内置引擎三套配置 `builtin-chat` / `builtin-generate` / `builtin-embed`；
- 若旧设置开了云端，会再加一套 `cloud-generate`；
- 角色映射：chat/memory→builtin-chat、generate/segment→builtin-generate、embed→builtin-embed。

存量升级（v1 → v2）：补上内置配置；**外部 Ollama 接入已在 v2.18 移除**，
遗留的 `provider: "ollama"` 配置读入时直接丢弃，指向它们的角色切到内置；
用户自建/云端配置不动。

## 界面

设置 → 模型：

- 配置列表（名称、模型、地址/云端），可添加 / 编辑 / 删除；
- 删除配置会自动清掉引用它的角色；
- 六个角色各一个下拉：问答对话 / 摘要·日报·soul / 分词切分 / 记忆对话 / 向量索引 /
  学习计划排期（2.9.0 起；`plan` 未配置时回退 `segment`）；未设置时走内置默认；
- 云端 Key 只存在云端配置的 `api_key`（DPAPI 密文）；旧 `settings.json` 里的 Key 仅作迁移回退。

设置 → 隐私与云端：只剩「使用云端模型」开关与「测试连接」，不再编辑模型/地址/Key；
所有模型相关配置统一在上方「模型」里。

## 安全与边界

- Key 只存密文；界面不回显已保存的 Key（留空=保持不变）；
- 云端配置需要用户显式选择，且仍受 2.0.3 的云端确认弹窗保护；
- 向量角色固定本地，避免把日记正文发到云端做 embedding。

## 思考型模型（v2.9.2）

混元 `hy4-flash`、`deepseek-r1` 等会在正文前先写一大段思考。请求不带参数时，
`max_tokens` 可能全被思考吃光，正文为空（`finish_reason=length`）。
客户端现在统一带 `thinking:{"type":"disabled"}`（400 则自动退回），并把默认输出预算提到
4096；空正文且被截断时自动加大预算重发。**排期/切分/蒸馏这类结构化任务建议直接用非思考模型**，
速度与稳定性都更好。

## 统一运行时（v2.10.0）

所有角色的非流式调用都走 `ModelRuntime.complete()`，参数只在一处生效：

- `max_tokens`（profile 字段）→ 输入端输出上限；0 表示用默认 4096；
- `timeout_ms` → 单次请求超时，0 表示 180 秒；
- `temperature` / `num_ctx` 内置引擎进 llama-server 启动参数与请求体，云端进请求体；
- 云端一律带 `thinking:{"type":"disabled"}`，400 时自动摘掉重发（沿用 2.9.2 的修复）。

### 降级链

`models.json` 里新增 `roles_fallback`（角色 → 备用 profile）：

- 主模型失败且错误不是 401/403 时，自动切一次备用；401/403 属于配置问题，**不降级**；
- 备用是云端但没有可用 Key 时，直接跳过，不做无效请求；
- 内置引擎每个模型独立进程，备用 profile 直接进降级链；
- 每次尝试都记一条统计，备用那次的 `tag` 带 `(fallback:<profileId>)`。

### 统计与健康

```
<数据目录>/model_stats.jsonl
{"at":"...","role":"chat","profile":"p-18...","model":"hy4-flash",
 "ms":1240,"ok":true,"chars_in":880,"chars_out":412,"tag":"ask"}
```

- 每次调用一行，追加写，写失败不影响主流程；
- 设置页「模型健康度（近 7 天）」按「角色 / 配置」聚合，展示成功率、平均耗时、失败次数，
  失败率超过 20% 标红；读最后 3000 行，文件大了也不会卡；
- `app_status` 命令与 `/命令 status` 也会带上这份健康度摘要。

### 探测

设置页「测试」按钮不再只拉模型列表，而是真发一条 1 token 的 JSON 请求，能区分：

| 结论 | 含义 |
|---|---|
| `ok` | 可用 |
| `auth_failed` | Key 缺失/无效（401/403） |
| `model_missing` | 地址或模型不存在（404） |
| `unreachable` | 连不上/超时 |
| `empty_content` | 返回空正文（思考型模型吃光预算） |
| `json_unsupported` | 能用，但不保证 JSON 输出 |

### 向量（embed）闭环

`embed` 角色只接受内置 profile（云端返回 null），改动后立即重建 `ModelRuntime` 并触发
`onEmbedChanged`；索引里记录 `embed_model` 与维度，不一致时检索会提示重建，不会静默混用两套向量。

## 内置引擎（llama.cpp，v2.17 起默认，v2.18 起唯一本地引擎）

提供商 `llama`：llama-server 随程序分发，按硬件自动选
CUDA → Vulkan → CPU（GPU 加速，启动失败逐级降级）。默认模型 `qwen3-8b` /
`bge-m3` 首次使用按需下载（HF/镜像、断点续传）；也可填 `llama/models/` 下任意
GGUF 文件名，地址由引擎动态分配。外部 Ollama 接入（代码入口、UI、配置项）
已在 v2.18 全部移除，遗留配置升级时自动清理。向量角色仅内置引擎。
详见 [builtin-engine.md](builtin-engine.md)。

## 后续

- 第二步：分词 agent（文件夹 → 预览 → 新建库导入），用 `segment` 角色；
- 第三步：记忆对话（只用蒸馏 skill），用 `memory` 角色；
- 第四步：agent 配置页（步数上限、工具权限、日志）。
