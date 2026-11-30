# 审查：切换库失败留痕 + RAG 索引随库重置

日期：2026-11-30　｜　类型：fix(data)　｜　触发：用户报障截图
「切换失败：切换库失败，已回到原来的库：SqliteException(14) … unable to open database file (code 14)」

## 范围

`AppState.switchLibrary` 的可观测性与跨库状态残留；不改切换语义。

## 改动

- 三个失败分支（inspect 不可用 / schema 过新 / try 内异常）统一：
  错误消息带**目标目录路径**，并写 `logs/error.log`（tag=Library，含堆栈）。
  此前失败只有一条横幅、日志零记录，报障无法定位目标。
- 切换前 `_rag?.close(); _rag = null;` 并取消 `_ragReindexTimer`：
  索引服务持有旧库仓储引用，此前切换后仍读旧索引、甚至碰已 dispose 的连接；
  置空后由 `rag` getter 按新库懒重建（reportJob/soulJob 本就是 getter 现造，无残留）。
- 测试：library_test 新增「切换库后 RAG 索引跟随新库」；
  「切到不是库的目录」用例断言消息含目标路径且日志留痕；tearDown 改 `state.dispose()` 关 rag。

## 排查记录与根因定案

用户补充事实：目标 = 新建的 `C:\Users\Administrator\Documents\wz_diary_data`（空目录）。

- 探针实证：MCP 只读连接持有旧库时，读写/只读/含 `PRAGMA journal_mode=WAL` 的完整
  open 序列**均正常** → 排除「MCP 占用导致 CANTOPEN」。
- 目标目录现状：存在且为空；Documents 非 OneDrive 重定向；CFA 关闭；
  ACL 中 Administrator 全控；**当前身份下 dart 探针与真实 `switchLibrary` 代码路径
  （flutter test 临时用例，跑完即删）切到该目录均成功**。
- 机器存在沙箱基础设施：`CodexSandboxUsers` 对 Documents 仅 RX、对工作区有写权限
  （另有两枚沙箱 SID 对工作区 W,D,DC）。
- **定案**：失败发生在「目标目录里创建 mdiary.sqlite」那一刻的**瞬时/身份性拒绝**
  （SQLITE_CANTOPEN 覆盖创建被拒，不止路径不存在）：最可能是杀毒/索引器对新建目录的
  瞬时独占锁，或当时进程跑在只读 Documents 的沙箱身份下。切换代码逻辑无错
  （同路径同代码现在成功）。代码缺陷在于：不预检目标可写性就拆当前连接、
  对瞬时锁无重试、失败零留痕。

## 第二轮修复（定案后）

- `createSync` 与可写性预检（写删 `.mdiary-write-probe`）失败 → 包装为
  `DataRootMigrationException`（消息含目标路径）+ 留痕，**不拆当前连接**提前失败。
- `_openWithRetry`：CANTOPEN(14)/BUSY(5) 短重试 3 次（250/500/750ms），其余错误直接抛。
- 测试 +1：「目标目录不可写：预检提前失败，不拆当前连接」（icacls deny 模拟）。

## 风险与遗留

- 无 schema 变化、无切换语义变化；回滚零数据风险。
- 预检探针文件写删失败会提前报错（同步盘占位目录等），属预期行为。
- 若用户环境再次拒绝创建，新版会给出「目标目录不可写（路径）」+ 日志堆栈，可直接定案。

## 验证数据

- `dart analyze` 0 issue；`flutter test` **312 passed**（310 + 2 新增）。
- 探针（已删除）：旧库各种 open 序列 OK；Documents 目标目录建库/写库/清理 OK；
  真实 switchLibrary 切到该目录 OK。

## 根因精确化与解除（2026-11-30 16:5x，用户二次报障 errno 5 后）

二次报障：预检拦下 `Desktop\wz_diary_data\MDiaryData\db\.mdiary-write-probe`
写入（errno 5 拒绝访问）。令牌级实证：

- mdiary 进程完整性级别 = **S-1-16-4096（Low）**；同 shell 拉起的 notepad = High；
- **同一 mdiary.exe：放在工作区树（Desktop\log 下 dist/build）= Low；复制到 %TEMP% = High**；
- 结论：本机沙箱基础设施对**位于工作区树内的可执行文件**强制低完整性启动
  （与谁拉起无关，资源管理器双击 likewise）。Low 进程写未贴标签目录
  （Documents / wz_diary_data）被 mandatory access control 拒绝 → CANTOPEN / errno 5。
  工作区可写是因为沙箱预贴 Low 标签 + 授沙箱 SID 写权限。

**解除（用户批准）**：2.8.4 包复制安装到 **C:\MDiary**（工作区外），删除副本内
沙箱实例留下的空默认 MDiaryData；位置指针指向 `Desktop\wz_diary_data\MDiaryData`。
验证：C:\MDiary 实例 IL = High；wz 库产生 16:53 自动备份与 RAG 日志 → 采用成功。
MCP 配置同步：--root = wz MDiaryData，MDIARY_SQLITE_DLL = C:\MDiary\sqlite3.dll。

**运维结论（写入 user-guide）**：程序目录不要放在 agent 工作区树内，否则被沙箱
强制低完整性，只能写工作区；数据目录 likewise 建议放工作区外。

## 回滚方式

`git revert <本提交 sha>`。

自审 diff：已执行 git diff --staged 并逐行确认
