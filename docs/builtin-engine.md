# 内置 llama.cpp 引擎（v2.17 起默认，v2.18 起唯一本地引擎）

> 提供商「内置引擎」（provider = `llama`）：llama-server 随程序分发，
> 按硬件自动选 CUDA / Vulkan / CPU，GPU 加速开箱即用，模型首次使用按需下载。
> v2.18 起外部 Ollama 接入已全部移除（代码入口、UI、配置项）；
> 升级时遗留的 Ollama 配置自动清理，角色切到内置，自建/云端配置不动。

## 为什么

早期版本的本地 AI 依赖用户自装 Ollama（`127.0.0.1:11434` 私有 API）。内置引擎把
llama.cpp 的 `llama-server` 作为子进程随程序管理：安装即用、不受外部软件升级影响，
接口走 OpenAI 兼容（`/v1/chat/completions`、`/v1/embeddings`），复用现有云端客户端。

## 目录布局（绿色版，跟 exe 走）

```
<程序目录>/llama/
  bin/cuda/llama-server.exe    # NVIDIA GPU（需 nvcuda.dll；可选增强包）
  bin/vulkan/llama-server.exe  # 通用 GPU（N/A/I 显卡通吃，需 vulkan-1.dll；随包）
  bin/cpu/llama-server.exe     # 兜底（随包）
  models/qwen3-8b.gguf         # 首次使用自动下载（约 4.7 GB）
  models/bge-m3.gguf           # 首次使用自动下载（约 1.1 GB）
```

开发/测试可用环境变量 `MDIARY_LLAMA_HOME` 指到别处（如仓库 `dist/llama`）。

### Linux（2026-12-22 起）

```
AppImage 内（只读 mount 可执行）             可写数据目录（~/.local/share/MDiary/llama/）
  usr/mdiary/llama/bin/cpu/llama-server        models/qwen3-8b.gguf   # 首次使用自动下载
  usr/mdiary/llama/bin/vulkan/llama-server     models/bge-m3.gguf
```

- 二进制来源：`bash scripts/fetch-llama-server.sh`（默认输出仓库 `dist/llama-linux`，
  `--all` 下载探测到的全部后端，`--dest` 指到 `~/.local/share/MDiary/llama` 可直接“安装”
  而不重新打包）；llama.cpp 的 ubuntu-x64 预编译包（CPU / Vulkan），**Linux 无 CUDA 增强包**，
  NVIDIA 显卡走 Vulkan，Vulkan 起不来自动降级 CPU。`package_linux.sh` 会把
  `dist/llama-linux/bin/{cpu,vulkan}` 拷进 AppImage 的 `usr/mdiary/llama/`（`--no-llama` 跳过）。
- 目录解析：`resolveLlamaPaths()`（`lib/rag/llama_engine.dart`）。Linux/macOS 下
  `root`（数据根）= `<应用数据目录>/llama`，二进制先在 `<程序目录>/llama`（随包）找，
  再在数据目录找；Windows 仍只有 `<exeDir>/llama` 一个根（不变）。
- 模型不随包，首次使用按需下载到数据目录；`LlamaEngine` 的按需下载/断点续传逻辑跨平台共用。
- Arch WSL 实测（2026-12-22，CPU = llama.cpp b13589 / Vulkan = b13590）：`llama-server --version` 正常；
  用 1.2 MB 玩具 GGUF 经 `LlamaEngine.ensure` 拉起 → `/v1/chat/completions` 返回 200 → `stopAll` 干净退出。
  - 只有 CPU 后端时：探测 `[cpu]`，ensure 86 ms 就绪；AppImage 30.2 MB 试跑 10 秒存活。
  - 补装 Vulkan 后（`vulkan-icd-loader vulkan-tools vulkan-dzn vulkan-swrast`）：探测 `[vulkan, cpu]`，
    WSL2 的 D3D12 Dozen 驱动认出宿主 `NVIDIA GeForce GTX 1660 Ti`（另有 llvmpipe 兜底），
    ensure 自动选中 **Vulkan**（含设备初始化 4.1 s）→ 补全 200（日志里 dzn 的 “not a conformant Vulkan
    implementation” 警告属正常）。AppImage 带 cpu+vulkan 双后端 41.2 MB，试跑 10 秒存活。
  - 降级实测：把 vulkan 的 `llama-server` 换成立刻退出 1 的假程序（模拟 Vulkan 起不来）→ 引擎记
    「vulkan 启动失败：进程提前退出…」后自动切 **CPU**（0.9 s 就绪），补全仍 200。

### macOS（2026-12-22 起：脚手架 + 单测，实机待 Mac）

```
~/Library/Application Support/MDiary/llama/     # 数据根（整目录也可放 .app 的 Contents/MacOS/llama 随包）
  bin/metal/llama-server                         # llama.cpp macos-arm64 预编译版（Metal 内置）
  bin/cpu/llama-server                           # 可选兜底（Intel 需自行编译）
  models/qwen3-8b.gguf                           # 首次使用自动下载
```

- 二进制来源：`bash scripts/fetch-llama-server-macos.sh`（默认输出仓库 `dist/llama-macos`，约 35 MB；
  `--dest "$HOME/Library/Application Support/MDiary/llama"` 可直接“安装”）。llama.cpp 只发
  `macos-arm64` 资产（Apple Silicon），Metal 编在 `llama-server` 内、随包 `*.dylib` 一起放；脚本按 BSD
  find 兼容写法只保留 `llama-server`/`*.dylib`/LICENSE（已在 Arch 上实测下载与解压布局，二进制未在 Mac 上跑过）。
- 后端：`llamaBackendOrder(platformKey: 'macos')` → `[metal, cpu]`（macOS 不再探测 `libvulkan.so.1`）；
  `LlamaBackend.metal` 标签 `Metal（Apple GPU）`、`usesGpu=true`，ensure 时 `--n-gpu-layers 999` 全量 offload，
  起不来降级 CPU。单测 `test/llama_paths_test.dart` 覆盖 macOS 目录查找、全量 offload 与失败降级；
  真机 Metal 初始化待 Mac 验证。

## 模型按需下载（lib/rag/llama_models.dart）

- 目录：`qwen3-8b` → Qwen/Qwen3-8B-GGUF 的 Q4_K_M；`bge-m3` → gpustack/bge-m3-GGUF 的 FP16。
- 首次 `ensure()` 发现缺文件且在目录内 → 自动下载：HF 直连失败换 hf-mirror；
  `.part` 断点续传（Range 续接）、90 秒无数据判停滞换源、精确字节数校验后改名落盘。
- 同一模型的并发请求共享一次下载；不在目录内的模型名仍要求手动放 GGUF。
- 模型名容忍 `.gguf` 后缀与 `-latest` 尾巴（兼容旧导入文件命名）。

## 自动探测与降级（lib/rag/llama_engine.dart）

1. **硬件探测**：`System32\nvcuda.dll` 存在 → CUDA 优先；`vulkan-1.dll` 存在 → Vulkan；CPU 永远兜底。
2. **二进制过滤**：探测顺序里只保留 `llama/bin/` 下真的存在的后端。
3. **启动降级**：按顺序逐个拉起 llama-server，`/health` 就绪才算成功；
   某后端起不来（缺 DLL、显存不足等）自动换下一个，全部失败才报错并附各后端原因与日志路径。
4. **记住成功后端**：下次启动优先用它，不再每次试错。
5. **实例管理**：每个模型一个进程（对话与向量分开），动态分配空闲端口，懒启动；
   进程崩溃后下次调用自动重启；应用退出 `stopAll()` 清理。日志在 `<数据目录>/logs/llama-*.log`。

GPU 后端 `--n-gpu-layers 999`（全量 offload），CPU 后端归零；`num_ctx` 映射 `--ctx-size`（默认 4096）。

## 接线

- `ModelProfile.provider == 'llama'`：`model` 填目录键（`qwen3-8b` / `bge-m3`）或 `llama/models/` 下的 GGUF 文件名（可省略 `.gguf`，也支持绝对路径），`base_url` 留空（引擎动态分配）。
- 默认与迁移（models.json v2）：新装 `ModelRegistry.migration` 直接生成
  builtin-chat / builtin-generate / builtin-embed 三套内置配置；
  存量 v1 文件启动时 `withBuiltinDefaults()` 升级——丢弃遗留 Ollama 配置，
  指向它们或未设置的角色切到内置，自建/云端配置不动。
- 非流式：`ModelRuntime._completeWith` → `LlamaEngine.ensure` → `CloudCompleter`。
- 流式：`LlamaAnswerer`（llama_client.dart），提示词用共用的 `buildAnswerPrompt`。
- 摘要/日报/soul：`LlamaSummarizer` 委托 `CloudSummarizer`（提示词/解析在 `SummaryPrompts`）。
- 向量：`LlamaEmbedder`（embedder.dart）走 `/v1/embeddings`，仍满足「向量不出本机」；
  `modelId` 为 `llama:<model>`，旧索引（`ollama:` 前缀）会按既有规则提示整库重建。
- 降级链：内置 profile 可互为备用（`roles_fallback`），也可与云端混配；
  引擎内部另有 CUDA→Vulkan→CPU 的后端降级。
- 探测：设置页「测试」对内置 profile 会真启动引擎并发 1 token 补全，返回所用后端。

## 思考型模型

内置路径统一带 `chat_template_kwargs: {enable_thinking: false}`（llama_client.dart 的
`llamaDisableThinking`），qwen3 等思考型模型直接出正文，不再吃光输出预算；
不支持该参数的模板会忽略它。云端路径仍用 `thinking: {type: disabled}`（2.9.2 逻辑）。

## 下载与模型导入（scripts/fetch-llama-server.ps1，开发工具）

```powershell
# 自动探测，只下优先级最高的后端
powershell -ExecutionPolicy Bypass -File scripts\fetch-llama-server.ps1
# 全下（运行时可逐级降级）；国内直连失败自动走 gh-proxy 等镜像
powershell -ExecutionPolicy Bypass -File scripts\fetch-llama-server.ps1 -All
# 开发迁移捷径：从本机旧 Ollama 安装拷 GGUF / 组装独立后端（零下载）。
# 仅供开发机一次性迁移用，应用本身不再依赖或检测 Ollama。
powershell -ExecutionPolicy Bypass -File scripts\fetch-llama-server.ps1 -ImportFromOllama qwen3:8b,bge-m3
powershell -ExecutionPolicy Bypass -File scripts\fetch-llama-server.ps1 -FromOllama -All
```

默认输出到仓库 `dist/llama`；发布时把 `llama/` 拷到 `mdiary.exe` 旁。
CUDA 默认取 12.4 包（驱动兼容性最广），新驱动可 `-CudaVersion 13.5`。

## 真机验证

`dart run tool/verify_llama_engine.dart`（client_flutter 下）：
探测 → 懒启动 → embedding → 补全 → 探测 → 清理，一条链跑完。

GTX 1660 Ti（6GB）实测（qwen3-8b Q4_K_M 全量 offload + bge-m3）：

| 后端 | qwen3-8b 首次加载 | bge-m3 热调用 | 探测 |
|---|---|---|---|
| CUDA | ~7–10s | ~53ms | ok |
| Vulkan | ~20–28s | ~60ms | ok |

nvidia-smi 可见 `bin\cuda\llama-server.exe` 作为计算进程占用 GPU；
CUDA 不可用时引擎自动降级 Vulkan（单测覆盖）。

## 注意

- 6GB 显存跑 8b Q4_K_M + 4096 ctx 比较满；再大的模型/上下文建议换小量化或让 CPU 兜底。
- 双显卡机器 Vulkan 可能选到核显：有 NVIDIA 驱动时优先装 CUDA 后端即可避开。
- 旧版本索引（`ollama:bge-m3`）升级到 `llama:bge-m3` 后会提示重建，属预期。