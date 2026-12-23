# 桌面端实机验收清单（Linux / macOS / Windows 发布门槛）

> 用途：§11 多端移植期间，开发机（Windows + Arch WSL）没有 Mac 真机、部分桌面交互无法自动化，
> 这些「实机待验」项统一记在这里。**下次云端发布门槛（全量 verify + package + MSI + smoke）或拿到
> Mac 真机后，按本表逐条打勾并回填日期与结果**；未通过项写「编号 + 现象 + 复现步骤」。
> 每完成一站移植或修一个平台相关缺陷，同步增补本表；条目里标了对应的审查单与文档锚点。
> 更新：2026-12-23。

图例：`[ ]` 待验　`[x]` 通过　`[!]` 不通过（附现象）　`[-]` 不适用/跳过

## 1. macOS（Apple Silicon，需带 Xcode 的 Mac）

前置：`flutter pub get`；`bash scripts/fetch-llama-server-macos.sh`（可选，内置引擎）；
在 `apps/client_flutter` 下操作。

### 1.1 构建与出包

- [ ] **M1 `flutter build macos --release` 成功**，产物 `build/macos/Build/Products/Release/MDiary.app` 可启动。
      重点确认 `Runner/Base.lproj/MainMenu.xib` 经 `ibtool` 编译无报错（精简菜单后首次真机验证，见
      `reviews/2026-12-22-macos-mainmenu.md`；若报错可 `git show a40838e:apps/client_flutter/macos/Runner/Base.lproj/MainMenu.xib` 对照）。
- [ ] **M2 `bash scripts/package_macos.sh` 首次实跑**（见 `reviews/2026-12-23-macos-package-script.md`）：
      `ditto` 复制 `.app`、拷入 `Contents/MacOS/llama/bin/metal/`、去隔离属性、`codesign --force --deep` 重签、
      产出 `dist/MDiary-<版本>-macos-<架构>.zip` 与 `.dmg`、校验和追加到 `dist/SHA256SUMS.txt`；
      `codesign --verify --deep --strict` 无报错；dmg 挂载后能拖进 Applications。
- [ ] **M3 签名与公证**（对外分发时）：`--sign "Developer ID Application: …"` 签名后
      `spctl -a -vv MDiary.app` 放行；`xcrun notarytool submit <dmg> --keychain-profile <profile> --wait` +
      `xcrun stapler staple <dmg>` 通过，另一台 Mac 双击无 Gatekeeper 拦截。
      （ad-hoc 包：`xattr -dr com.apple.quarantine /Applications/MDiary.app` 后能启动即可。）

### 1.2 窗口、菜单与快捷键

- [ ] **M4 窗口**：默认 1280×820、最小 720×520、启动居中（`MainFlutterWindow.swift`）；全屏按钮 / View > Enter Full Screen（⌃⌘F）生效。
- [ ] **M5 主菜单**：App 菜单只有 About / Services / Hide / Hide Others / Show All / Quit（无 Preferences…）；
      Edit 菜单只有 Cut / Copy / Paste / Select All（无 Undo/Redo/Find/Spelling/Speech 等灰项）；
      Window 菜单 Minimize / Zoom / Bring All to Front 可用。
- [ ] **M6 ⌘ 快捷键**：⌘N 新建、⌘S 保存、⌘F 搜索、⌘⇧F 专注模式、⌘Z / ⌘⇧Z / ⌘Y 撤销重做、
      ⌘Enter 提交块源码、Esc 退出专注；外接 PC 键盘用 Ctrl+… 也兼容；界面按钮 tooltip / 菜单 / 搜索框提示 /
      设置页快捷键列表都显示 `⌘` 文案（见 `reviews/2026-12-22-macos-shortcuts-ui.md`）。
- [ ] **M7 文本编辑**：在标题/正文/块源码编辑器中 ⌘C/⌘V/⌘X/⌘A 正常；菜单点 Cut/Copy/Paste/Select All 有响应
      （AppKit 选择器 vs Flutter 自绘输入的真机边界）。

### 1.3 数据与平台抽象层

- [ ] **M8 数据目录**：首次启动数据落 `~/Library/Application Support/MDiary`（`db/`、`logs/`、`settings.json`、
      `llama/models/`、`mdiary-location.txt`）；设置页「更改数据目录」后重启仍记得新目录；`MDIARY_HOME` 覆盖生效。
- [ ] **M9 Keychain（flutter_secure_storage）**：模型设置里填一个云端 API Key → 退出重开 → Key 还在（`fss:` 引用），
      设置页文案显示「macOS 钥匙串（Keychain）」；旧 `dpapi:`/`b64:` 密文启动迁移不报错。
- [ ] **M10 粘贴截图（pasteboard）**：截图到剪贴板后在编辑器粘贴（⌘⇧V 提示 `⌘⇧V`）→ 图片入附件、内容寻址 sha 正确。
- [ ] **M11 拖拽（desktop_drop）**：从 Finder 拖图片/文件/文件夹到窗口 → 入附件 / 追加到正文，不崩。
- [ ] **M12 系统打开**：附件「用系统默认程序打开」走 `open` 生效（`SystemOpen.open` macOS 分支）。

### 1.4 内置 llama 引擎（Metal）

- [ ] **M13 首次就绪**：设置 → 模型选内置引擎 → 首次使用自动下载模型（或手动放 GGUF）→ `ensure` 以
      `--n-gpu-layers 999` 拉起 `bin/metal/llama-server`，对话/向量 200 返回正文，进程退出后再调自动重启。
- [ ] **M14 降级**：把 `bin/metal/llama-server` 改名或置坏 → 下次自动降级 CPU（`--n-gpu-layers 0`）仍可补全；
      设置页「内置引擎」说明显示 `Metal → CPU` 与 macOS Metal 说明。
- [ ] **M15 模型目录**：模型下载/放置落 `~/Library/Application Support/MDiary/llama/models/`，不写进 `.app` 内的只读目录。

### 1.5 自更新与启动失败页

- [ ] **M16 自更新门控**：macOS 启动不弹「发现新版本（Windows zip）」；设置 → 关于只有版本信息，没有「检查更新」一行
      （见 `reviews/2026-12-22-macos-platform-branches.md`）。
- [ ] **M17 启动失败页**：临时把 `MDIARY_HOME` 指向不可写目录（如 `/System/xxx`）启动 → 窗口显示「MDiary 启动失败」
      与正确平台路径 `~/Library/Application Support/MDiary`（不再出现反斜杠或 `%APPDATA%`）。

### 1.6 字体与文档

- [ ] **M18 字体**：界面字体候选含苹方 / 冬青黑体 / 宋体-简，编辑器字体候选含 Menlo；切换后中文可读、无豆腐块。
- [ ] **M19 README / `docs/development.md` macOS 段命令逐条照做可复现**（`--help` 参数与实际行为一致）。

## 2. Linux（Arch WSL 已实测 WSLg；真机桌面发行版待验）

已实测项不重复：脚手架构建、AppImage 试跑、libsecret 往返、内置 llama Vulkan/CPU 实测（见
`reviews/2026-12-21-linux-*`、`reviews/2026-12-22-linux-llama-engine.md`、`reviews/2026-12-22-secret-store-libsecret.md`）。

- [ ] **L1 真机桌面启动 AppImage**（GNOME/KDE 等）：FUSE 直接挂载运行；无 FUSE 时 `--appimage-extract-and-run` 可用；应用图标 / `.desktop` 菜单项出现。
- [ ] **L2 剪贴板贴图（pasteboard）**：桌面环境截图后在编辑器粘贴图片入库。
- [ ] **L3 拖拽（desktop_drop）**：从文件管理器拖图片/文件入窗口正常。
- [ ] **L4 libsecret 真机（gnome-keyring / kwallet 解锁会话）**：云端 API Key 保存 → 重开进程仍在；keyring 未启动时按超时降级为内存后端，不卡死。
- [ ] **L5 内置引擎 Vulkan 真机 GPU**：探测 `[vulkan, cpu]`，Vulkan 失败自动降级 CPU（WSLg 下为 dzn/D3D12，真机为 mesa/vendor ICD）。
- [ ] **L6 字体回落**：真机未装思源黑体/Noto Sans Mono CJK SC 时回落到系统默认，中文正常显示。

## 3. Windows（下次云端发布门槛人工项）

- [ ] **W1 secret_store（flutter_secure_storage / DPAPI）真实往返**：填云端 Key → 退出重开仍在；旧 `dpapi:` 密文迁移成功（关闭正在运行的 MDiary 单实例后测，见 `reviews/2026-12-21-secret-store-fss.md`）。
- [ ] **W2 desktop_drop 拖拽**：资源管理器拖图片/文件/文件夹入窗口正常（替换自写 `WM_DROPFILES` 通道后，见 `reviews/2026-12-21-desktop-drop.md`）。
- [ ] **W3 MSI 中文界面双击安装**：安装 / 维护 / 取消三条路径逐页点测（见 `reviews/2026-12-21-msi-chinese-ui.md`）。
- [ ] **W4 自更新**：Windows 下启动静默检查与设置页「检查更新」仍照旧出现；下载 zip → 覆盖 → 重启闭环（`reviews/2026-12-22-macos-platform-branches.md` 守卫只排除非 Windows）。
- [ ] **W5 全量发布门槛**：`scripts/verify.ps1`（非 `-Local`）+ `package.ps1` + `make-msi.ps1` + `smoke.ps1` 全过；
      `Expand-Archive` / `PSModulePath` 相关修复生效（见 `reviews/2026-12-21-expand-archive-psmodulepath.md`）。

## 4. 回填约定

- 通过：把 `[ ]` 改为 `[x]`，行尾加 `（YYYY-MM-DD，环境/版本）`。
- 不通过：改 `[!]`，在条目下缩进写「现象 / 复现步骤 / 对应修复提交」；修复后重排到对应审查单与 `docs/development.md`。
- 新增待验项时在对应小节末尾追加编号（M / L / W 各自递增），并在审查单「风险」段引用本表编号。