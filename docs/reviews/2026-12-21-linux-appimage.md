# 2026-12-21 Linux AppImage 出包脚本与图标（§11 多端移植 · Linux 站）

## 范围

- 新增 `scripts/package_linux.sh`：Linux 出包（`flutter build linux --release
  --no-tree-shake-icons` → 组装 `MDiary.AppDir` → `appimagetool` 出
  `dist/MDiary-<ver>-linux-x64.AppImage` → 追加 `dist/SHA256SUMS.txt`）。
  支持 `--skip-build` / `--skip-pub-get` / `--smoke`。
- 新增 `apps/client_flutter/linux/runner/resources/app_icon.png`：从
  `windows/runner/resources/app_icon.ico` 抽出的 256×256 PNG 帧（当前为 Flutter 默认图标）。
- 文档：README「从源码构建」加 Linux 小节；`docs/development.md` 新增「Linux（AppImage）」；
  `docs/architecture.md` 脚本清单；`docs/project.md` §11.6 行与 §12.3 进展。

## 实现要点

1. AppDir 把 bundle 整份放 `usr/mdiary/`（Flutter Linux 二进制按自身目录找 `lib/` 与 `data/`），
   `AppRun` 是一个转调 `usr/mdiary/mdiary` 的 shell 脚本；`.desktop` 的 `StartupWMClass`
   用 `com.mdiary.mdiary`（runner 的 APPLICATION_ID）。
2. `appimagetool` 默认会现场从 GitHub 下 `runtime-x86_64`（本机被拦，302 后失败）：
   脚本在 `~/tools/runtime-x86_64` 或 `$APPIMAGE_RUNTIME` 存在时传 `--runtime-file`。
   本机工具落位：`~/tools/appimagetool-x86_64.AppImage`（15.1 MB）与 `~/tools/runtime-x86_64`
   （0.9 MB），均经 gh-proxy.com 镜像下载（直连 GitHub 在本机不可用）。
3. 数据目录：AppImage 的 `/tmp/.mount_*/usr/mdiary/MDiaryData` 只读，`AppPaths` 按设计
   回落到 `$XDG_DATA_HOME/MDiary`（实测 `~/.local/share/MDiary`，`db/`、`models.json`、
   `logs/error.log` 正常落盘，日志首行写明回落原因）。

## 风险与遗留

- AppImage 下「设置里更改数据目录」会失败：`DataLocationStore.portable()` 的位置记忆文件
  写在程序目录旁（只读 mount）。需要在 Linux/AppImage 下改用 `$XDG_CONFIG_HOME/mdiary`
  类可写目录，属代码改动，未在本笔做。
- 内置 llama 引擎未随 AppImage 分发：`LlamaEngine.root` 取 `exeDirectory/llama` 同样落在
  只读 mount；且没有 Linux 版 `llama-server` 的获取/组装脚本（Windows 走
  `fetch-llama-server.ps1`）。启动后 RAG 日报按预期跳过（`本地模型不可用`），不影响使用。
- 未在真实桌面发行版（Ubuntu/Fedora 等）验证 FUSE 挂载运行，仅 WSLg + Arch 实测。
- 等宽字体回落链（Cascadia Mono / Consolas / Menlo）在 Linux 全缺，未改。

## 验证数据（2026-12-21）

- Arch WSL：`bash scripts/package_linux.sh --skip-build --smoke` →
  `dist/MDiary-1.0.0-linux-x64.AppImage` 12.6 MB（13 199 864 bytes），
  sha256 `aaa9660cbc16568928d97eaf02560fc435ce25fdcad8e59bc41a0daf918a7ffe`；
  试跑 10 秒进程存活（exit 124），日志仅 Impeller OpenGLESSDF 与光标主题告警；
  数据目录回落 `~/.local/share/MDiary`，`error.log` 无崩溃项。
- Windows 侧 `verify.ps1 -Local`：analyze 0 issue + 634 测试全过。

## 回滚方式

- `git revert <本提交>`：删 `scripts/package_linux.sh` 与图标，文档回退；不影响 Windows 构建。