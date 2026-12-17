# MDiary v2.18.0（2026-12-16）

## 主题：移除外部 Ollama 接入，本地 AI 只剩内置引擎

v2.17 把默认引擎切到内置 llama.cpp 后，Ollama 仍作为可选项保留。
本版按「本地 AI 完全内置」的目标，把外部 Ollama 的**代码入口、UI、配置项、
回退链、命令行参数、基准脚本**全部移除。

## 变更

### 移除

- `OllamaAnswerer` / `OllamaSummarizer` / `OllamaEmbedder` / `listOllamaModels`
  及 `/api/chat`、`/api/tags`、`/api/embed` 全部私有 API 调用；
- `ModelRuntime` 的 Ollama 非流式/流式分支、`_probeOllama`、同地址本地备用
  （`fallbackModel`）逻辑、`ModelTransportError`；
- `RagSettings` 的 `ask_model` / `generate_model` / `embed_model` / `base_url`
  四项旧设置（settings.json 不再写入，旧文件里的键读入时忽略）；
- 设置页模型对话框的「本地 Ollama」提供商、Ollama 地址栏、本机模型下拉；
- 命令行工具（rag_search / rag_daily / rag_report / rag_soul / mcp_server）
  的 `--base-url` 参数与 Ollama 提示文案；
- `scripts/bench-ollama.ps1`（历史实测数据保留在 docs/bench-ollama.md）。

### 保留与重构

- 提示词构建/响应解析迁到中立位置，云端与内置共用：
  `buildAnswerPrompt`（answer.dart）、`SummaryPrompts`（summarizer.dart）；
- 本地只剩内置引擎（provider `llama`）：CUDA → Vulkan → CPU 自动探测、
  GPU 加速、模型首次使用按需下载（断点续传、镜像回退）；
- 云端仍为 OpenAI 兼容（provider `openai`），Key 用 DPAPI 加密；
- 角色未配置时回退内置默认（qwen3-8b / bge-m3），不再回退旧 settings.json；
- `fetch-llama-server.ps1` 的 `-FromOllama` / `-ImportFromOllama` 保留为
  **开发机一次性迁移工具**（从旧 Ollama 安装零下载组装后端/拷 GGUF），
  应用运行时不再检测或依赖 Ollama。

### 存量配置清理（models.json v2）

- 读入时直接丢弃 `provider: "ollama"` 的配置，指向它们的角色/备用映射一并清掉；
- 升级（v1 → v2）补内置三件套，悬空角色切到内置；自建/云端配置不动；
- 旧索引（`ollama:bge-m3`）与新索引（`llama:bge-m3`）modelId 不同，
  首次检索会提示整库重建，属预期。

### 修复

- 内置引擎 embedding 启动参数补 `--batch-size` / `--ubatch-size`（对齐 ctx）：
  llama-server 默认物理批次 512，超过 512 token 的日记切片向量化会被拒
  （`input too large`）；真机后台索引实测发现并修复，长切片现在正常入库。

## 验证

- `flutter analyze`：0 问题；
- `flutter test`：**612 / 612 全绿**（含新增「fromJson 丢弃遗留 Ollama 配置」
  与「embedding 批次对齐 ctx」用例，升级/回退/提示词/UI 标注用例改为内置语义）；
- 版本号同步：pubspec 与 app_info 均为 2.18.0+42（修复 v2.17 出包时
  app_info 漏改导致的版本一致性测试失败）；
- 真机端到端（GTX 1660 Ti，引擎根 `C:\MDiary\llama`）：
  CUDA 首选命中；bge-m3 含首次加载 6.2s、热调用 58ms、维度 1024；
  qwen3-8b 含首次加载 15.7s 补全正常；探测 ok；
- 长切片回归：1360 字（约 900+ token，> 旧 512 物理批次上限）embedding
  返回 200 / 1024 维，`input too large` 不再出现；
- 已覆盖安装 `C:\MDiary`（保留 CUDA 后端、已下载模型与数据目录指针），
  应用启动正常，后台索引自动拉起 bge-m3（CUDA）。

## 包

- `MDiary-2.18.0-windows-x64.zip`：主包（CPU + Vulkan 后端，模型不随包），
  74,544,518 B（71.1 MB），
  SHA256 `cd099f4c84cdd8c6524f3d5c530398298fa62698eaf5e0eb33738e7e25212d50`；
- `MDiary-2.18.0-llama-cuda-addon.zip`：NVIDIA CUDA 增强包（可选，解压到程序目录），
  959,518,544 B（915.1 MB），
  SHA256 `fc7f07a5e20b75de9fab2b65345eab98493995818be9cf640202a8dc92a6cb0b`；
- 校验和见 `dist/SHA256SUMS.txt`（本版起按 dist 实际产物全量重算）。