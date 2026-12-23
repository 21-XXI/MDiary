<div align="center">

# MDiary

**本地优先的 Markdown 日记 · 个人知识库 · 内置本地 AI**

[![Platform](https://img.shields.io/badge/platform-Windows%2010%2F11%20x64-blue)](#下载与安装)
[![Version](https://img.shields.io/badge/version-1.0.0.24-green)](https://github.com/21-XXI/MDiary/releases)
[![Flutter](https://img.shields.io/badge/built%20with-Flutter-02569B?logo=flutter)](https://flutter.dev)

日记以 **Markdown 明文**保存，本地 SQLite 为唯一真源，附件按内容哈希去重。
不上传、不锁定、可随时导出为通用 `.md` 目录——你的日记永远是你的。

[下载](#下载与安装) · [功能](#功能亮点) · [快速上手](#快速上手) · [文档](#文档) · [从源码构建](#从源码构建)

</div>

---

## 为什么是 MDiary

- **明文即真相**：日记就是 `.md` 文件，任何编辑器都能打开；数据库只是索引与元数据，整库可导出为纯 Markdown 副本。
- **本地 AI 开箱即用**：内置 llama.cpp 引擎（CUDA → Vulkan → CPU 自动探测），模型首次使用按需下载，**不装任何外部软件**就能问答、写日报、蒸馏人设；也支持 OpenAI 兼容云端。
- **一天一主笔记的三级架构**：主笔记做导览，子笔记写心得，附件存参考——人和 AI 共编同一份 Markdown。
- **绿色便携**：默认数据就放在程序旁边，整个文件夹拷走即搬家；也提供 per-user MSI 安装包。

## 功能亮点

### ✍️ 写作
- Markdown 编辑 + 实时预览（分栏 / 纯预览），自动保存，异常退出不丢稿
- 渲染视图**分块就地编辑**：点段落直接改，悬停任意块上下插新块
- 公式（KaTeX）、Mermaid 图、代码着色、Callout、表情短代码、符号面板
- 交互模块：todo / 记账 / 每日阅读，状态内嵌 JSON，人机同编
- 专注模式、撤销重做（正文/标题/子笔记独立栈，光标回快照）、长文懒渲染（5 万字跟手）

### 🗂️ 组织
- 左栏**三级导航**常驻（主笔记 / 子笔记 / 附件）+ 月历点选；三栏宽度拖拽自由调整
- `[[wiki 内链]]` 库级互链 + 反链面板 + 输入补全；`[[组:名]]` 引用一组附件，点击选文件打开
- 标签管理（改名合并）、置顶、软删除回收站
- 全文搜索：FTS5 + 中文切分，覆盖子笔记；标签 / 日期 / 属性叠加筛选
- **星图**：日记与附件画成星空，按年 / 月 / 周浏览

### 🤖 AI（本地优先）
- RAG 问答（混合检索 + 溯源标签）/ 日报 / 灵魂档案
- Agent 助手：多会话、工具卡片、slash 命令（`/问` `/资料` `/切分` `/计划` `/蒸馏`）
- 学习计划：把资料排成按日期的任务体；分词导入：把素材切成日记
- 蒸馏人设：从全部日记蒸出「另一个你」，记忆对话按人设回答
- 权限三档预设 + 细粒度开关；脚本技能执行前确认、可记住授权；写操作永远先预览
- **MCP server**：把日记库只读接进 Qwen Code / Claude 等通用 agent

### 🔒 数据与安全
- 附件字节入库（内容哈希去重，单文件 ≤ 100 MB），磁盘只是可重建缓存
- 单篇历史版本（10 分钟粒度，可预览恢复）；一键备份 + 应用内还原
- 整库导出 zip（ZIP64）/ 从目录导入；多库切换 / 合并
- 云端 API Key 用 Windows DPAPI 加密；联网 / 导出 / 脚本逐项授权
- 关闭进托盘继续运行；单实例互斥；窗口位置记忆；检查更新 + 自动更新

<!--
## 截图

TODO: 补截图后取消注释（建议放 docs/assets/）
| 主界面 | 星图 |
|---|---|
| ![主界面](docs/assets/main.png) | ![星图](docs/assets/starmap.png) |
| Agent 助手 | RAG 问答 |
| ![助手](docs/assets/agent.png) | ![问答](docs/assets/rag.png) |
-->

## 下载与安装

前往 **[Releases](https://github.com/21-XXI/MDiary/releases)** 下载最新版（v1.0.0.24）：

| 包 | 适合 | 说明 |
|---|---|---|
| `MDiary-1.0.0-windows-x64.msi` | 想要安装体验 | per-user 安装到 `%LOCALAPPDATA%\MDiary`，开始菜单快捷方式，支持覆盖安装/卸载 |
| `MDiary-1.0.0-windows-x64.zip` | 绿色便携 | 解压即用，数据默认在程序旁 `MDiaryData\`，整个文件夹可搬走 |

两个包内置 CPU + Vulkan 后端（约 71 MB）。**NVIDIA 显卡的 CUDA 后端首次使用 AI 时自动按需下载**
（约 915 MB，断点续传，同样作为 Release 资产提供）；下载失败/断网自动降级 Vulkan → CPU。
引擎按 CUDA → Vulkan → CPU 自动探测。

> ⚠️ 安装包为**自签名**：首次运行 Windows SmartScreen 会提示「未知发布者」，
> 选择「仍要运行」即可（介意者用 zip 绿色版）。校验和见发布页 / `SHA256SUMS.txt`。

**模型不随包分发**：首次使用 AI 时程序内按需下载（对话 qwen3-8b 约 4.7 GB、
向量 bge-m3 约 1.1 GB），国内自动走 hf-mirror 镜像、支持断点续传；
也可手动把 GGUF 放进 `llama\models\`。不用 AI 则完全离线可用。

## 快速上手

1. 安装 / 解压后运行 `mdiary.exe`
2. `Ctrl+N` 写今天的第一篇；主笔记做导览，工具栏「新建子笔记」写心得，拖文件进窗口即成附件
3. 点右缘细条展开 **Agent 助手**，或点 ✦ 进 **RAG 问答**——首次会引导下载模型
4. 试试 `[[学习笔记]]` 互链、`[[组:教材]]` 附件组、`Ctrl+Shift+F` 专注模式

| 快捷键 | 功能 |
|---|---|
| `Ctrl+N` / `Ctrl+S` | 新建日记 / 立即保存 |
| `Ctrl+F` / `Ctrl+P` | 搜索 / 命令面板 |
| `Ctrl+Z` / `Ctrl+Shift+Z` | 撤销 / 重做 |
| `Ctrl+Shift+F` | 专注模式 |
| `Ctrl+Shift+V` | 粘贴截图为附件 |

macOS 上主修饰键为 `⌘`（Command，同时兼容 Ctrl），如 `⌘+N` / `⌘+S` / `⌘+Z` / `⌘+Enter`。

## 数据与隐私

- 默认数据目录：`<程序目录>\MDiaryData\`（数据库、附件缓存、日志）；设置里可迁到任意目录
- 日记正文始终是明文 Markdown；「整库导出」得到纯 `.md` + 附件副本，无任何私有格式
- 本地 AI 全程离线；云端模型可选，Key 经 DPAPI 加密，联网能力逐项授权
- 备份 = 复制数据目录，或程序内一键备份（自动保留 7 份）

## 从源码构建

前置：Flutter 3.47.x（Dart 3.13）、Visual Studio 2022 生成工具（C++ 桌面工作负载）、
Python 3（出 MSI 用）。

```powershell
cd apps/client_flutter
flutter pub get
flutter run -d windows                              # 调试
powershell -File ..\..\scripts\verify.ps1           # analyze + test + build 全量门槛
powershell -File ..\..\scripts\package.ps1          # 出 zip 包
powershell -File ..\..\scripts\make-msi.ps1         # 出自签名 MSI
```

Linux（WSL Arch 或任意带 Flutter 的 Linux；出 AppImage）：

```bash
bash scripts/fetch-llama-server.sh       # 可选：下载 Linux 版 llama-server（默认 dist/llama-linux，打包时随 AppImage 带内置引擎）
bash scripts/package_linux.sh            # 构建 + 出 dist/MDiary-<版本>-linux-x64.AppImage
bash scripts/package_linux.sh --smoke    # 出包后顺手试跑 10 秒
```

macOS（需在带 Xcode 的 Mac 上；构建/签名实机待验证）：

```bash
bash scripts/fetch-llama-server-macos.sh   # 可选：下载 macOS arm64 版 llama-server（默认 dist/llama-macos，打包时随 .app 带内置引擎）
bash scripts/package_macos.sh              # 构建 + 重签名（默认 ad-hoc）+ 出 dist/MDiary-<版本>-macos-<架构>.zip 与 .dmg
bash scripts/package_macos.sh --sign "Developer ID Application: 你的名字 (TEAMID)"  # 对外分发：Developer ID 签名（随后 notarytool 公证）
```

Android（2026-12-23 起有脚手架，Arch WSL 已打通 debug 构建；需 JDK 17+ 与 Android SDK 36，包名 `com.mdiary.mdiary`，移动端数据在应用沙箱 `path_provider` 目录；响应式三档：<600dp 单栏列表↔编辑器+抽屉日历/三级导航、600–840dp 两栏、>840dp 桌面三栏；触屏首发四项：系统分享接收追加今日、拍照直入今日、列表右滑置顶/左滑回收站/长按多选批量标签与导出、编辑器底部工具栏吸键盘上方；生物识别/桌面密码应用锁（仅门锁，不加密库文件）；导出分流：单篇/批量/整库经 SAF 写入所选目录，编辑器底部栏可「分享 .md」调系统分享，设置页「从目录导入 .md」经 SAF 把所选目录拷进沙盒暂存后解析入库；release 出包用 `bash scripts/package_android.sh`（默认 APK+AAB，正式签名读 `android/key.properties`，缺省回退 debug 签名）：

```bash
bash scripts/package_android.sh                 # release APK + AAB → dist/MDiary-<版本>-android.{apk,aab} + SHA256
bash scripts/package_android.sh --no-aab        # 只出 APK
bash scripts/package_android.sh --require-signing  # 必须已配置 android/key.properties 正式签名（keytool 生成 keystore，勿入库）
```

开发细节（目录结构、数据位置、提交规范、构建脚本原理）见
**[docs/development.md](docs/development.md)**。

## 文档

| 文档 | 内容 |
|---|---|
| [docs/README.md](docs/README.md) | 文档地图与开发方向 |
| [docs/user-guide.md](docs/user-guide.md) | 使用说明 |
| [docs/markdown.md](docs/markdown.md) | 公式 / Mermaid / 附件组书写指南 |
| [docs/rag.md](docs/rag.md) · [docs/builtin-engine.md](docs/builtin-engine.md) | RAG 与内置引擎 |
| [docs/agent.md](docs/agent.md) · [docs/agent-integration.md](docs/agent-integration.md) | 助手权限 / MCP 集成 |
| [docs/release-notes-v1.0.0.md](docs/release-notes-v1.0.0.md) | 本版发布说明 |

## 版本说明

版本号自 **1.0.0.0** 重新起算（此前内部迭代为 2.x 系列，历史发布说明在
[docs/_archive/](docs/_archive/)）。目标平台 Windows 10/11 x64；多端与同步在路线图上。

---

<div align="center">

反馈与建议：[Issues](https://github.com/21-XXI/MDiary/issues)

</div>