# MDiary — 跨平台 .md 日记程序

v1.0.0 目标平台：**Windows 10/11 x64**（本地优先的 RAG；多端与同步留待后续）。
版本号自 1.0.0.0 重新起算（此前内部迭代为 2.x 系列，历史见 `docs/_archive/`）。

日记以 Markdown 明文保存，本地 SQLite 为唯一真源，附件按内容哈希去重存放，可随时导出为
通用的 `.md` 目录，不被任何厂商锁定。

## 功能（v1.0.0）

- Markdown 编辑 + 实时预览（分栏 / 纯预览切换），自动保存，异常退出不丢稿；1000 行 / 5 万字以内打字跟手
- 左栏三级导航常驻（主笔记 / 子笔记 / 附件），搜索/筛选时临时显示结果列表；置顶、软删除与回收站
- 三栏宽度可拖拽分隔条自由调整并记忆；Agent 助手为右侧独立可折叠栏（右缘细条展开）
- 左栏月历：点某天即打开那天的日记，有日记的日期带小圆点，默认停在最新一天
- 标签：编辑器里给日记打标签，列表角标可见，搜索框能按标签搜；导出写进 front matter
- 多库：一个目录 = 一个库（不同用户的库），可切换/新建/导入新库，也能按 id 合并两个库（附件按内容去重）
- 星图：把日记与它索引的附件画成星空，按全部 / 年 / 月 / 周浏览，点星即查看编辑
- 附件按内容哈希去重：同一张图被多篇日记引用也只存一份；导出时每篇 `.md` 都带着它
- 附件字节存进 SQLite（`attachment_blobs`，单文件 ≤ 100 MB），磁盘目录只是可重建的缓存
- 附件名写进正文（`![西湖.png](assets/<sha>.png)`），预览里渲染成彩色标签，点一下用系统默认程序打开
- 拖拽导入附件（Windows 桌面：从资源管理器把文件拖进窗口即可）
- 粘贴截图（Windows：工具栏按钮或 Ctrl+Shift+V，剪贴板里的图直接变成附件）
- 全文搜索：FTS5 + 中文二元切分（标题 / 正文 / 标签 / **当天子笔记正文**），置顶优先、相关度排序，命中高亮、搜索历史；命中子笔记时列表标注「子笔记：名字」，点开直接定位
- 筛选：标签 + 日期（近7天 / 近30天 / 今年 / 任意范围）+ 属性（置顶 / 有附件 / 有子笔记），可叠加、可一键清空
- 标签管理：重命名（同名合并）、删除、查看每个标签的篇数
- 备份与维护：一键备份（自动保留 7 份，每天首次启动自动备份）、**从备份还原**（还原前自动另存当前库，还原后重建 AI 索引）、压缩数据库、清空附件缓存、重建搜索索引
- 单篇历史版本：自动保存时按 10 分钟留一版，切换日记/关窗前补一版；可预览并恢复正文、标题、标签、置顶（子笔记同样适用）；保留策略可在设置里调
- 检查更新与自动更新：启动时静默检查 GitHub Releases，设置页可手动检查；下载后校验 sha256 并自动覆盖安装、重启
- 专注模式（`Ctrl+Shift+F`）、正文/标题/子笔记的撤销重做（`Ctrl+Z` / `Ctrl+Shift+Z`，撤销/重做后光标回到快照位置）、预览可拖选复制
- 渲染视图分块编辑：段落级成块，点段落/标题就地改，复杂块点「编辑源码」；鼠标悬停任意块可在它的**上方或下方**插入新块
- 窗口位置/大小会记住；**点关闭按钮收进系统托盘**（左键恢复、右键菜单退出）；回收站支持按删除时间/日记日期排序与全部恢复
- 附件组：给附件设组（三级导航附件行的标签图标），正文 `[[组:名]]` 渲染成组卡片，点击弹列表选文件打开；非图片附件被嵌入时按文件卡片显示，不误报缺失
- 附件：任意文件（单文件 ≤ 100 MB），图片可在预览中直接显示，其余调用系统默认程序打开
- 单篇导出 `.md`、整库导出 zip（按 `年/年-月-日/` 归档，含附件与子笔记；超过经典 ZIP 上限自动启用 ZIP64）、从目录导入 `.md`
- 主题（浅色/深色/跟随系统）、编辑字号
- 一天一篇主笔记（导览，可留空）+ 子笔记写作（名字必填、当天不重名、空着不留痕、支持改名并同步当天链接与 `[[引用]]`）
- AI 对话统一按 Markdown 渲染（标题/列表/代码块/表格/高亮），问答页的溯源标签可点开命中片段
- RAG 问答 / 日报 / 灵魂档案、分词导入、蒸馏 skill、记忆对话（内置 llama.cpp 引擎，GPU 加速，云端可选）
- MCP server：日记库只读工具接进通用 agent（Qwen Code / Claude，见 `docs/agent-integration.md`）

## 目录结构

```
MDiary/
  apps/client_flutter/     Flutter 客户端（v1.0 全部代码）
  docs/                    需求、架构、验收、提交审查记录
  scripts/                 启动/校验脚本
  .gitmessage              提交模板（改动/原因/风险/验证/回滚）
```

## 开发

前置：Flutter 3.47.x（Dart 3.13）、Visual Studio 2022 生成工具（C++ 桌面工作负载）。

```powershell
cd apps/client_flutter
flutter pub get
flutter run -d windows          # 调试运行
flutter analyze                 # 静态检查
flutter test                    # 单测（含真实 SQLite 集成测试）
```

打包用仓库根的脚本（见下），不要直接在中文路径下 `flutter build`：

```powershell
powershell -ExecutionPolicy Bypass -File scripts\build.ps1          # 增量构建
powershell -ExecutionPolicy Bypass -File scripts\build.ps1 -Clean   # 清理后全量构建
```

> **为什么需要脚本**：Flutter 的 Windows 构建链（CMake → MSBuild）会把含中文的工程路径按
> ANSI(GBK) 转码，出现 `Unable to read file ...\app.dill` 构建失败。脚本在仓库路径含非 ASCII
> 字符时自动创建 ASCII 目录联接 `C:\mdiary_build` 并从那里构建，仓库位置与 Git 历史不受影响。

产物：`apps/client_flutter/build/windows/x64/runner/Release/mdiary.exe`（整个 `Release` 目录一起分发）。

出包与安装包：

```powershell
powershell -ExecutionPolicy Bypass -File scripts\package.ps1    # 发布目录 + zip + SHA256
powershell -ExecutionPolicy Bypass -File scripts\make-msi.ps1   # 自签名 MSI（per-user 安装）
```

MSI 用 Python 标准库 msilib 建库（`scripts/make_msi.py`），装到 `%LOCALAPPDATA%\MDiary`，
带开始菜单快捷方式，支持覆盖安装/降级；自签名证书首次运行自动创建（其他机器会有
SmartScreen 提示，属预期）。

`scripts/verify.ps1` 一次性跑完 analyze + test + build。

RAG（v2.x）见 [`docs/rag.md`](docs/rag.md)：首页 ✦ 入口，三页签「问答 / 日报 / 档案」；
本地 AI 由内置引擎提供（默认 `qwen3-8b` + `bge-m3`，首次使用自动下载，见 `docs/builtin-engine.md`），也支持 OpenAI 兼容云端。
命令行：`dart run tool/rag_search.dart --root <库目录> --reindex`。

## 数据位置

| 内容 | 路径 |
|---|---|
| 数据库 | `<exe 目录>\MDiaryData\db\mdiary.sqlite`（默认库；设置里可换到任意目录） |
| 库列表 | `<exe 目录>\MDiaryData\libraries.json`（当前库 + 最近用过的库） |
| 附件缓存 | `<exe 目录>\MDiaryData\attachments\<sha256前两位>\<sha256>.<ext>`（字节在库里，删了会自动重建） |
| 错误日志 | `<exe 目录>\MDiaryData\logs\error.log`（发生异常时才创建，超过 1 MB 轮转为 `error.log.old`） |
| 位置记忆 | `<exe 目录>\mdiary-location.txt`（设置页改过数据目录后才出现） |
| 环境变量覆盖 | `MDIARY_HOME`（实际数据目录为 `%MDIARY_HOME%\MDiary`，测试/CI 用） |

**默认就地存放（绿色版）**：首次启动在 `mdiary.exe` 同目录建 `MDiaryData\`，数据库、附件、日志都在里面；
连同 exe 整个目录拷走即可搬家。exe 目录不可写（放在 `Program Files` 等）时依次退到
`%APPDATA%\MDiary`、系统临时目录，首页顶部会常驻提示实际使用的目录，设置页给出原因。

**更换数据目录**：设置 → 数据 → 「更改数据目录」，在资源管理器里选个文件夹即可。
程序会逐文件复制数据库与附件并校验大小，校验通过后切换到新目录、删除旧目录，
新位置记录在 `mdiary-location.txt`（重启后继续用新目录）；任何一步失败都会原地回滚，旧数据不动。

备份 = 复制整个数据目录，或使用「整库导出」得到纯 Markdown 副本。
程序内「备份数据库」生成的是 `<库目录>/backups/mdiary-*.sqlite`，**只含日记主库**；
`rag/index.sqlite`（可重建的索引）与 `rag/reports/`、`soul.md`（生成物）不在备份里。
「还原备份」会先用当前库另存一份 `mdiary-before-restore-*.sqlite`，再覆盖主库并清空 AI 索引让其重建。

## 快捷键

| 快捷键 | 功能 |
|---|---|
| `Ctrl+N` | 新建日记（保证当天主笔记并打开） |
| `Ctrl+S` | 立即保存 |
| `Ctrl+F` | 聚焦搜索框 |
| `Ctrl+P` | 编辑器命令面板 |
| `Ctrl+Z` / `Ctrl+Shift+Z`、`Ctrl+Y` | 撤销 / 重做（正文、标题、子笔记分别成栈） |
| `Ctrl+Shift+F` | 进入/退出专注模式 |
| `Esc` | 退出专注、搜索框失焦 |

## 提交规范

每次提交必须先 `git diff --staged` 自审，并按 `.gitmessage` 填写审查意见；需要留档的审查记录写入
`docs/reviews/`。提交历史中每条 commit 都可以独立回滚。

提交后可用脚本核验最近若干条提交是否真的包含五段审查意见：

```powershell
powershell -ExecutionPolicy Bypass -File scripts\check-commits.ps1 -Count 10
```

（实现上走 `git log --grep`，不用 PowerShell 读 `%B` —— PS 5.1 会按 GBK 解码导致中文匹配失败。）
