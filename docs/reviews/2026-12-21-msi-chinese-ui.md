# 2026-12-21 MSI 最小中文安装 UI

## 范围

- `scripts/make_msi.py`：MSI 建库脚本新增安装界面（此前无 UI，双击静默安装）。
- 版本号推进 1.0.0.1 → 1.0.0.2（本地提交，D+1）。

## 改动

1. **中文本地化**：摘要信息代码页设 GBK(936)、模板 `x64;2052`，`ProductLanguage=2052`；
   代码页在写入任何中文数据前设置，ASCII 标识符不受影响。
2. **七个对话框**（参照 Windows Installer SDK uisample 序列与 WiX 接线）：
   - `WelcomeDlg`（新装，条件 `NOT Installed`）→ 安装/取消；
   - `MaintenanceDlg`（已装，`Installed AND NOT RESUME AND NOT Preselected`）→ 修复（`REINSTALL=ALL` + `REINSTALLMODE=omus`）/卸载（`REMOVE=ALL`）/取消；
   - `ProgressDlg`（无模式，Attributes=1）：进度条 + 动作文本，经 `EventMapping` 订阅 `SetProgress`/`ActionText`/`ActionData`；
   - `FinishDlg`(-1) / `UserExitDlg`(-2) / `FatalErrorDlg`(-3) 三种终止态；
   - `CancelDlg`：确认取消（SpawnDialog）。
3. **ActionText 表**：18 个安装动作的中文进度描述。
4. 字体 `Microsoft YaHei`（DlgFont8 / DlgFontTitle），`DefaultUIFont` 指定。

## 发现的问题

- 本机默认 `python` 是 3.13（msilib 已移除），脚本必须走 `py -3`（3.11）；
  `make-msi.ps1` 已优先探测 `py`，行为正确，无需改。
- msilib 的 `Control` 表列名为 `Dialog_`（带下划线），写校验 SQL 时注意。

## 风险与遗留

- **未真机双击安装**：本次只做建库 + 数据库表校验，安装/维护/取消三条路径的实机点击
  留到下次云端发布门槛（全量 verify + package + MSI + smoke）时人工验收。
- 对话框为最小 UI，无许可页/目录选择页（per-user 固定目录，与既有安装语义一致）。
- `ARPNOREPAIR=1` 与维护对话框的「修复」并存：控制面板入口隐藏修复，但 MSI 内部修复路径可用，
  行为与 WiX 最小 UI 常见做法一致。
- 静默安装（`msiexec /qn`）不走 UI 序列，行为不变，自动化不受影响。

## 验证数据（2026-12-21）

- `py -3 scripts\make_msi.py dist\MDiary-1.0.0-windows-x64 <临时目录>\MDiary-ui-test.msi 1.0.0.1`
  → `MSI OK`，74,481,664 字节。
- msilib 只读开库校验：
  - Dialog 表 7 条（Welcome/Maintenance/Progress/Finish/FatalError/UserExit/Cancel）；
  - InstallUISequence：Welcome(1230, NOT Installed) / Maintenance(1250) / Progress(1280) /
    ExecuteAction(1300) / Finish(-1) / UserExit(-2) / FatalError(-3)；
  - ProductLanguage=2052，代码页 936，模板 `x64;2052`；
  - 中文文本完好（`{\DlgFontTitle}欢迎安装 MDiary`）；Control 32 条、ControlEvent 14 条。
- `verify.ps1 -Local`：analyze 0 issue（55.7s）+ 631 测试全过
  （export_zip_test 的 pwsh7 模块路径问题另行修复，见
  `2026-12-21-expand-archive-psmodulepath.md`）。

## 回滚方式

- `git revert <本提交>`：make_msi.py 回到无 UI 版本，重新出 MSI 即恢复静默安装。
- 已生成的 MSI 不受影响（安装语义未变，仅新增 UI 表）。