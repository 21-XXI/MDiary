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

## 排查记录（根因尚未定案）

- 探针实证：MCP 只读连接持有旧库时，读写/只读/含 `PRAGMA journal_mode=WAL` 的完整
  open 序列**均正常** → 排除「MCP 占用导致 CANTOPEN」。
- 旧库文件/目录属性正常、当前可开；失败为当时态或目标路径相关。
- 缺的事实：用户当时选择的目标目录。本版留痕后，复现一次即可从
  `logs/error.log` 拿到目标路径与堆栈定案。

## 风险与遗留

- 无 schema 变化、无切换语义变化；回滚零数据风险。
- 用户运行中的 2.8.3 包**不含本修复**，需重新构建出包后才生效。
- CANTOPEN 根因待目标路径事实补充后另修。

## 验证数据

- `dart analyze` 0 issue；`flutter test` **311 passed**（310 + 1 新增）。
- 探针（已删除）：旧库 readOnly / readWrite / 完整 PRAGMA 序列均 OK。

## 回滚方式

`git revert <本提交 sha>`。

自审 diff：已执行 git diff --staged 并逐行确认
