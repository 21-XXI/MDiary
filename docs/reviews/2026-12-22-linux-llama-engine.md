# 2026-12-22 Linux 内置 llama 引擎（§11 多端移植 · Linux 站收尾）

## 范围

- `lib/rag/llama_engine.dart`：
  - 新增 `resolveLlamaPaths({platformKey, override, exeDirectory, appDataRoot, tempDir}) → LlamaPaths{binRoots, dataRoot}`：
    `override`（构造参数 `root` / `MDIARY_LLAMA_HOME`）时两者同根；Windows 保持 `<exeDir>/llama` 单根
    （原行为）；macOS/Linux 数据根固定 `<应用数据目录>/llama`（AppImage 只读 mount 写不进去），
    二进制先找 `<exeDir>/llama`（随包，只读 mount 可执行）再找数据目录；
  - 新增 `llamaServerBinaryName(platformKey)`、`findBinary(backend)`、`binaryRoots`、`paths`；
    `root` 改为数据根；`availableBackends` / `_start` / `_ensureCudaBackend` 改用 `findBinary`；
  - `preflight` 缺二进制提示按平台给脚本名（Windows `fetch-llama-server.ps1`，其余 `.sh`）并列出查找的 `bin` 目录；
  - 构造器加可选 `platformKey`（测试用，默认宿主平台）；
  - **顺带修复真机踩到的 bug**：`_start` 的外层监听在 `stopAll()`/失败清理后仍可能收到残余输出并写入已关闭的日志
    sink，抛 `Bad state: StreamSink is closed`（未捕获）。现在保留两个 `StreamSubscription`，`dispose`/失败路径
    先退订再关日志（`_RunningServer` 改持 `_closeLog`）。
- `lib/features/settings_page.dart`：内置引擎说明文案按平台区分（Linux 不写「CUDA 首次使用自动下载」，改为 Vulkan/CPU 说明）。
- `test/llama_paths_test.dart`（新增，平台中立 8 测）：override/Windows/Linux/macOS 的目录解析；
  按平台文件名找二进制（Linux 不认 `.exe`、Windows 不认无后缀）；Linux ensure 用 `bin/cpu/llama-server` 拉起且
  cwd 为其目录；`stopAll` 后退订残余输出的回归测试。
- `scripts/fetch-llama-server.sh`（新增，git 可执行位）：Linux x64 版下载脚本——探测 `libvulkan.so.1`
  （`/usr/lib/x86_64-linux-gnu`、`/usr/lib64`、`/usr/lib`）→ Vulkan，CPU 兜底；`--backend auto|cpu|vulkan`、
  `--all`、`--dest`、`--release latest|b<数字>`；取 llama.cpp 最近带 `llama-b*-bin-ubuntu-x64.tar.gz` 的 prerelease，
  资产 URL `releases/download/<tag>/llama-<tag>-bin-ubuntu-{vulkan-,}x64.tar.gz`；curl 直连失败依次换
  gh-proxy / ghfast / ghproxy 镜像，下载缓存 `/tmp/mdiary-llama-dl`；解压平铺后**只保留 `llama-server` +
  `*.so*` + 文本**（裁掉其它 CLI 工具，目录 61→49 MB）；默认输出 `<仓库>/dist/llama-linux`。
- `scripts/package_linux.sh`：`dist/llama-linux/bin/{cpu,vulkan}/llama-server` 存在就拷进
  `$APPDIR/usr/mdiary/llama/`（`--no-llama` 跳过，`$MDIARY_LLAMA_DIR` 换源）；模型不随包。
- `tool/verify_llama_engine.dart`：默认根目录按平台选（Windows `dist/llama`，其余 `dist/llama-linux`）。
- 文档：`docs/builtin-engine.md` 新增 Linux 小节；`docs/development.md` Linux 小节；`docs/architecture.md`
  脚本清单；`docs/project.md` §11.2 表、§11.6、§12.3；`README.md` Linux 构建段。

## 原因

Linux 站最后一项：原 `LlamaEngine.root` 走 `AppPaths.exeDirectory`，AppImage 下指向 `/tmp/.mount_*`
只读 mount——模型下载/放置必然失败；且没有 Linux 版 `llama-server` 获取脚本与随包逻辑。

## 风险

- AppImage 体积 13.1 → 30.2 MB（CPU 后端 49 MB 压缩后约 +17 MB）；Vulkan 未打进本次实测包（Arch WSL 无
  libvulkan，脚本按探测只下 CPU；正式出包可 `fetch-llama-server.sh --all` 再打包）。
- llama.cpp 的 ubuntu 预编译包依赖 glibc：Arch glibc 2.44 实测可运行；更老的发行版（glibc < 构建基线）
  可能跑不起来——脚本 `--version` 自检会给出警告，引擎会按试探降级（无其它后端时报缺二进制/启动失败）。
- Linux 不提供 CUDA 增强包（Windows 才按需下载）；NVIDIA 走 Vulkan（需系统 `libvulkan.so.1` + 驱动）。
- 本次未做：Vulkan 后端真机加载（Arch WSL 无 Vulkan ICD）；AppImage 真正 FUSE 挂载下读写模型（模型落用户
  数据目录，已由路径单测覆盖；真机用 `dart run` 以 `root:` 直指引擎目录跑通）。
- macOS 仍只过路径单测，未实机。

## 验证数据（2026-12-22，Arch WSL）

- Windows：`flutter test test/llama_paths_test.dart test/llama_engine_test.dart` 16 通过；
  `verify.ps1 -Local`（bump 后复跑）analyze 0 issue + 653 测试全过。
- Arch：`flutter test --concurrency=1 test/llama_paths_test.dart` 8/8 通过；`flutter analyze` 67 条均为
  SDK deprecation info（无 error/warning）。
- `bash scripts/fetch-llama-server.sh`：探测 `[cpu]`，llama.cpp `b13589`，下载 23.6 MB（直连 43s），
  裁后 `bin/cpu` 49 MB；`llama-server --version` → `version: 1.2.0-dev (build 13589)`。
- 真机引擎链路（临时探针，未入库）：`AppPaths.root=/home/dev/.local/share/MDiary`，`shared.dataRoot=
  .../MDiary/llama`，`shared.binRoots=[.../MDiary/llama]`（dart 宿主 exeDirectory=null），缺二进制提示
  `先运行 scripts/fetch-llama-server.sh`；`ensure('tiny.gguf')`（1.2 MB stories260K）：CPU 后端
  **86 ms 就绪**，`/v1/chat/completions` **200** 返回正文（16 token），`stopAll` 后 `PROBE_DONE`、rc=0。
- AppImage：`bash scripts/package_linux.sh --skip-pub-get --smoke` 重建 **30.2 MB**
  （sha256 `4a6d8fcc1484eb305a0b45d6eabb6abc35bce3cdac4bbf40290e949c4d85ed9c`），AppDir 内
  `usr/mdiary/llama/bin/cpu/{llama-server,*.so,LICENSE}` 可执行；试跑 10 秒存活。

## 回滚方式

- `git revert <本提交>`：回到引擎只认单一 `root`、无 Linux 脚本/随包逻辑的版本；已有 Windows 发行不受影响。