# 2026-12-21 修复 Expand-Archive 测试在 pwsh 7 环境下静默失败

## 范围

- `apps/client_flutter/test/export_zip_test.dart`：两条「Windows 自带解压」用例
  （普通 zip + ZIP64）的解压调用收口为 `_expandArchive` 助手。

## 问题与根因（已实测定位）

现象：从 pwsh 7 跑 `verify.ps1`（或任何经 cmd 的链条）时，两条用例稳定失败：
`Expand-Archive` 退出码 0，但目标目录一个文件都没有；直接跑 `flutter test` 或
`--concurrency=1` 却全绿。

根因链（逐层对照实验确认）：
1. pwsh 7 启动子进程时把自身模块目录（`C:\Program Files\PowerShell\7\Modules` 等）
   前置进 `PSModulePath`；
2. 经 **cmd**（flutter.bat 即经 cmd）启动的 Windows PowerShell 5.1 会原样继承该路径
   （直接从 pwsh 7 启动时 5.1 会自行清理，故早前探针未复现）；
3. 5.1 按路径顺序优先加载 **pwsh 7 版** `Microsoft.PowerShell.Archive`，其
   `ExtractToDirectory` 三参重载仅存在于 .NET Core，.NET Framework 无此重载
   → 非终止错误（stderr：`找不到"ExtractToDirectory"的重载，参数计数为:"3"`），
   退出码仍为 0，解压结果为空。

## 改动

1. `_expandArchive` 助手：`Process.run` 显式传系统默认 `PSModulePath`
   （`%ProgramFiles%\WindowsPowerShell\Modules;%windir%\system32\WindowsPowerShell\v1.0\Modules`），
   保证加载的就是「Windows 自带」的 5.1 版模块，测试语义不变；
2. 最多重试 3 次（300/600/900ms 退避），仍失败则 `fail` 并附 stdout/stderr，
   不再出现「退出码 0 但空目录」的哑失败；
3. 两条用例的重复解压代码删除，统一走助手。

## 风险与遗留

- 仅测试代码，不影响产品行为与导出实现（zip_writer 未动）。
- 其它经 cmd 调 5.1 的场景（如用户自己的脚本）仍可能踩同一环境坑；
  verify.ps1 暂不加全局 PSModulePath 清理，保持改动最小。
- 重试与诊断为兜底，根因已由显式模块路径消除。

## 验证数据（2026-12-21）

- 复现：`pwsh -NoProfile -File` → cmd → 5.1，`Get-Module Microsoft.PowerShell.Archive`
  解析到 `C:\program files\powershell\7\Modules\...`；同链 `flutter test test/export_zip_test.dart`
  两条用例失败（stderr 含三参重载错误）。
- 修复后同链 `verify.ps1 -Local`：analyze 0 issue + **631 测试全过**（~40s）。
- 另跑 `flutter test --concurrency=1` 全量 631 全过（修复前亦全过，佐证非并发本身问题）。

## 回滚方式

- `git revert <本提交>`：测试回到旧写法（在 5.1 环境仍可用，pwsh 7 环境会复现哑失败）。