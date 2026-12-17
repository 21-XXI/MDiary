# MDiary v1.0.0（2026-12-17）

> 版本号自 **1.0.0.0** 重新起算：此前内部迭代为 2.x 系列（v2.12–v2.18 的改动
> 随本版一并落库发布），历史发布说明见 `docs/_archive/`。Windows 文件版本 1.0.0.0。

## 本版改动

### 发布形态
- **关闭进托盘**：点窗口 X 不再退出，收进系统托盘继续运行（自动保存不中断）；
  托盘左键恢复窗口，右键菜单「显示 / 退出」，退出走正常关窗路径（先强制落库）。
  二次启动仍由单实例互斥量激活既有窗口（含托盘隐藏态）。
- **自签名 MSI 安装包**：`scripts/make-msi.ps1` + `scripts/make_msi.py`（Python
  标准库 msilib 建库 + FCI 打包，signtool 自签名）。per-user 装到
  `%LOCALAPPDATA%\MDiary`，开始菜单快捷方式，全版本检测覆盖安装（含降级）；
  卸载不删用户数据目录。已实测静默安装/卸载（140 文件、双 llama 后端、空模型目录、
  快捷方式全部就位，卸载清理干净）。
  - 不用 WiX light 的原因：其临时目录 ACE 创建需要本环境被禁用的特权；
    msilib 路径无此依赖，只需 Python 3 + Windows SDK signtool。
  - 自签名证书：`CN=MDiary (Self-Signed)`，CurrentUser\My，5 年有效，首次出包自动创建。
    **其他机器安装会有 SmartScreen/未知发布者提示，属预期**；介意者用 zip 绿色版。

### 主界面重排
- 左栏去掉日记列表：月历 + **常驻三级导航**（主笔记/子笔记/附件）；搜索/筛选时
  临时切成结果列表，清空回导航；空库显示新建入口，Ctrl+N 保留。
- 头部去掉「新建日记」按钮；Agent 开关移到**右缘细条**（收起时显示，展开后隐藏，
  面板头部按钮/Esc 收起）。
- 三栏宽度可拖拽分隔条自由调整，宽度按库记忆（app_meta）。

### 助手 skill 与权限对齐
- 命名三分：**命令**（slash 表）/ **技能**（外部 SKILL.md）/ **人设**（蒸馏产物）。
- 权限预设档位：只读陪聊 / 标准助手（默认）/ 完全体；手动改开关判「自定义」；
  预算、授权目录与硬规则不受档位影响。
- 脚本技能「允许并记住」：按技能目录内容哈希授权，内容变更即失效；
  带 folder 参数每次重新确认；设置卡可一键清除。
- 工具循环三态（自动/强制开/强制关）：自动按问答角色云端/内置分流。

### 附件组与渲染修复
- 附件组复用附件标签（schema v6：`attachments.tags`）；三级导航附件行设组，
  正文 `[[组:名]]` 渲染成组卡片，点击弹列表选文件打开（子笔记就地编辑）。
  组引用不进库级反链。
- **非图片附件被 `![]()` 嵌入不再误报「附件缺失」**：按文件卡片显示，点击打开；
  图片解码失败显示「无法预览」。AI 计划导入非图片附件改用链接语法；
  planner 提示词要求资料引用纯文本、禁 markdown 嵌入。

### 随本版落库的 v2.12–v2.18 累积改动（摘要）
- v2.12 技能目录 v2；v2.13 审计收尾；v2.14 AI 便签 + 渲染层编辑；v2.15 渲染层原位编辑
- v2.16 九项补齐（历史快照 / 应用内还原备份 / 长文渲染 / 专注模式 / 撤销重做 /
  FTS5 检索 / zip 导出 / 手感 / 主笔记退成导览）+ 块插入 / AI Markdown 渲染 / 搜索覆盖子笔记
- v2.17 内置引擎默认 + 模型按需下载
- v2.18 移除外部 Ollama（本地 AI 只剩内置 llama.cpp，CUDA→Vulkan→CPU 自动探测）
- RAG 旧入口清理：「详答」开关与 detailed 全链路移除；cloudConfig 不再回退旧
  settings.json 云端字段（gpt-4o-mini 默认），只认 models.json 统一配置

## 验证

- `flutter analyze`：0 issue
- `flutter test`：**629 全绿**（含附件组、脚本授权、预设档位、非图片嵌入、
  计划链接语法、schema v6 迁移、CUDA 后端按需下载等新回归）
- release 构建成功（21.9 MB 程序目录）
- MSI 静默安装/卸载实测通过（`msiexec /qn`，临时目录，文件齐全）
- 托盘行为为 Win32 标准实现（Shell_NotifyIcon + WM_CLOSE 拦截），构建通过；
  交互细节建议人工过一遍（左键恢复 / 右键退出 / 二次启动激活）

## 包与校验和（dist/）

| 文件 | 说明 |
|---|---|
| `MDiary-1.0.0-windows-x64.msi` | 自签名安装包（per-user，71.0 MB，CPU + Vulkan 后端） |
| `MDiary-1.0.0-windows-x64.zip` | 绿色版主包（CPU + Vulkan 后端，模型不随包，71.1 MB） |
| `MDiary-1.0.0-llama-cuda-addon.zip` | CUDA 后端增强包（915 MB）：**应用内首次使用 AI 时按需下载**，也作为 Release 资产提供 |

CUDA 按需下载（2026-12-17 改动）：检测到 NVIDIA 显卡（`nvcuda.dll`）且缺 CUDA 后端时，
引擎在首次使用 AI 时自动拉取 Release 里的增强包（与模型同款断点续传），解压到
`llama/bin/cuda/`；下载失败或断网自动降级 Vulkan/CPU，不阻断使用。可用环境变量
`MDIARY_CUDA_ADDON_URL` 指定镜像地址。`package.ps1 -WithCuda` 可把 CUDA 并入主包（离线场景）。
SHA256 见 `dist/SHA256SUMS.txt`。模型首次使用程序内按需下载
（qwen3-8b 约 4.7 GB / bge-m3 约 1.1 GB，国内走 hf-mirror）。

## 已知限制

- 自签名证书不被系统信任链认可：其他机器 SmartScreen 提示属预期。
- MSI 无安装向导 UI（基础进度对话框）；需选目录用
  `msiexec /i MDiary-1.0.0-windows-x64.msi INSTALLFOLDER=<目录>`。
- 附件组按日记归属解析，不支持跨日记组（设计如此）。