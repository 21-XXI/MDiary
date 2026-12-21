# 2026-12-21 位置记忆文件在 macOS/Linux 改放用户可写目录

## 范围

- `lib/core/app_paths.dart`：
  - 新增 `AppPaths.locationDirectory({env, platformKey, resolvedExecutable})`：
    Windows 仍返回程序目录旁（flutter_tester 等测试宿主为 null，语义不变）；
    macOS/Linux 返回 `<platformBase>/MDiary`（macOS `~/Library/Application Support/MDiary`，
    Linux `$XDG_DATA_HOME/MDiary` 或 `~/.local/share/MDiary`）。
  - `DataLocationStore.portable()` 改用它（原为 `DataLocationStore(AppPaths.exeDirectory)`）。
  - 解析顺序注释改为跨平台描述（候选顺序本身不变）。
- `test/app_paths_test.dart`（@TestOn('windows')）：新增 Windows 分支断言（程序目录 / 测试宿主 null）。
- 新增 `test/location_directory_test.dart`（平台中立，Windows 与 Linux 都跑）：Linux 默认/XDG_DATA_HOME、macOS。
- 文档：`docs/development.md` 数据位置表与 Linux 小节、`docs/project.md` §12.3。

## 改动原因

Linux AppImage 实测发现：程序目录在 `/tmp/.mount_*` 只读 mount 上，
`DataLocationStore.portable()` 把 `mdiary-location.txt` 写在 exe 旁，
设置里「更改数据目录」会在写记忆文件时抛 `DataRootUnavailable`。
macOS `.app` 包内同样不该写记忆文件，一并改到用户数据目录。

## 风险

- Windows 行为完全不变（仍 exe 旁，绿色版整体可搬走）。
- macOS/Linux 尚无已发布版本，不存在旧位置文件迁移问题。
- 记忆文件位于默认数据目录内：用户把数据目录改走后，该文件留在原默认目录
  （`<platformBase>/MDiary/`）作为稳定锚点，属预期。

## 验证数据（2026-12-21）

- Windows：`flutter test test/app_paths_test.dart` 13/13、`test/location_directory_test.dart` 2/2 通过；
  `verify.ps1 -Local` analyze 0 issue + 637 测试全过（bump 后复跑）。
- Arch：`flutter test test/location_directory_test.dart` 2/2 通过（Windows 专用 app_paths_test 按设计不跑）；
  重新出 AppImage 并 `--smoke` 通过。

## 回滚方式

- `git revert <本提交>`：恢复记忆文件写在程序目录旁，AppImage 下改数据目录会重新失败。