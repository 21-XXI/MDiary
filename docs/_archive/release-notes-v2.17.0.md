# v2.17.0 — 内置 AI 引擎（免装 Ollama）

> 本地 AI 默认改为随程序分发的 llama.cpp 引擎：GPU 加速开箱即用，模型首次使用按需下载。

## 新增

- **内置引擎（provider = llama）**：llama-server 随包分发，按硬件自动选
  CUDA → Vulkan → CPU，启动失败逐级降级并记住成功后端；每模型独立进程、
  动态端口、懒启动、崩溃自动重启、退出清理。
- **模型按需下载**：默认模型 qwen3-8b（对话/生成，约 4.7 GB）、bge-m3（向量，约 1.1 GB）
  首次使用自动从 Hugging Face 下载（国内自动走 hf-mirror），`.part` 断点续传、
  停滞看门狗、大小校验；也可手动放任意 GGUF 到 `llama/models/`。
- **默认切换与存量升级**：新装默认内置引擎；旧版升级时只把「自动迁移出来的
  默认 Ollama 角色」切到内置，自建/云端配置一律不动，旧 Ollama 配置保留可切回。
- 设置 → 模型：新增「内置引擎」提供商；探测会真启动引擎并报告所用后端。
- 脚本：`fetch-llama-server.ps1`（后端下载/`-FromOllama` 零下载组装/模型导入）、
  `package.ps1`（构建 + 组装 + 压缩 + 校验和）。

## 修复

- 内置路径统一 `chat_template_kwargs: {enable_thinking: false}`：
  qwen3 等思考型模型不再把输出预算吃光（探测/排期/切分等结构化任务受益）。

## 兼容

- Ollama 仍是可选提供商，可与内置/云端混配互为备用；
- 向量角色仍仅本地；embedding 实现变化（ollama:bge-m3 → llama:bge-m3）会提示整库重建；
- 旧 `settings.json` 回退链保留（角色未绑定时生效）。

## 包说明

- 基础包带 CPU + Vulkan 后端（GPU 加速开箱即用，N/A/I 显卡通吃）；
- NVIDIA 用户可选装 CUDA 增强包（`MDiary-2.17.0-llama-cuda-addon.zip`，
  解压到程序目录覆盖 `llama/bin/`），加载速度约快 2–3 倍；
- 模型不随包分发，首次使用自动下载。

## 验证

- 全量 611 测试通过、analyze 零问题；
- GTX 1660 Ti 真机：CUDA/Vulkan 双路径推理 + embedding + 探测全通过，
  nvidia-smi 确认 GPU 计算进程；下载器断点续传/镜像回退/大小校验单测覆盖。