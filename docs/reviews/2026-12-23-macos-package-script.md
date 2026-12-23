# 2026-12-23 macOS 站第五步：出包脚本 package_macos.sh（§11 多端移植）

## 范围

- 新增 `scripts/package_macos.sh`（git 可执行位 100755）：
  - 参数：`--skip-build`、`--skip-pub-get`、`--no-llama`、`--llama-dir DIR`（默认 `<仓库>/dist/llama-macos`）、
    `--no-dmg`、`--sign IDENTITY`（默认 `$MDIARY_SIGN_IDENTITY` 或 `-` 即 ad-hoc）、`-h|--help`。
  - 守卫：`uname -s` 非 `Darwin` 直接报错退出（Linux/Windows 只能 `bash -n` 检查语法）；检查 `flutter ditto
    codesign hdiutil shasum` 是否在 PATH。
  - 流程：`flutter pub get` → `flutter build macos --release --no-tree-shake-icons`（与 Windows/Linux 同理，
    防常量 IconData 被裁）→ 校验 `build/macos/Build/Products/Release/MDiary.app/Contents/MacOS/MDiary` →
    `ditto` 复制到 `build/macos/package/MDiary-<版本>-macos-<架构>/MDiary.app` → 清 `com.apple.quarantine` →
    把 `dist/llama-macos/bin/{metal,cpu}/llama-server` 用 `ditto` 拷进
    `MDiary.app/Contents/MacOS/llama/bin/<后端>`（对齐 `resolveLlamaPaths`：macOS 先找 `<exeDir>/llama`，
    模型不随包）→ `codesign --force --deep` 重签（ad-hoc 用 `--sign -`；Developer ID 加
    `--options runtime --timestamp`；`--sign` 显式指定时额外 `codesign --verify --deep --strict`）→
    `ditto -c -k --sequesterRsrc --keepParent` 出 `dist/MDiary-<版本>-macos-<架构>.zip` →
    `hdiutil create -format UDZO` 出同名 `.dmg`（内含 `MDiary.app` 与 `/Applications` 符号链接）→
    `shasum -a 256` + `stat -f %z` 把校验和追加到 `dist/SHA256SUMS.txt`。
  - `usage()` 用 awk 打印文件头注释（到第一个非注释行为止），以后改头部注释不用同步改行号。
- 文档：`README.md` macOS 构建段改用 `fetch-llama-server-macos.sh` + `package_macos.sh`；
  `docs/development.md` macOS 小节补出包脚本用法与流程；`docs/architecture.md` 脚本清单；
  `docs/project.md` §11.6 与 §12.3 记第五步。
- 版本号 `1.0.0+16 → 1.0.0+17`（显示 1.0.0.17）。

## 原因

macOS 站代码侧已齐（脚手架/Metal/快捷键/菜单/平台分支），缺一个一键出包入口；与 Linux 的
`package_linux.sh` 对齐，让 Mac 到手后一条命令产出可分发 zip/dmg，并把内置 llama 引擎随 `.app` 带上、
自动处理「后加文件导致原签名失效」的问题。

## 风险

- 无 Mac 真机：脚本只做了 `bash -n` 语法检查、`--help` 输出与非 Darwin 拦截验证，**没有在 macOS 上跑过**：
  `flutter build macos`、`codesign`、`ditto`、`hdiutil`、`shasum`/`stat -f %z` 的真实输出与退出码未验证。
- `codesign --force --deep` 会连带重签 `FlutterMacOS.framework` / `App.framework` 与插件；ad-hoc 自用没问题，
  用 Developer ID 对外分发时嵌套组件签名/entitlements 需在真机上 `codesign --verify --deep --strict` 与
  `spctl -a -vv` 复核，公证（`notarytool` + `stapler`）需手动执行，脚本不自动做。
- 修改 `.app` 后若不做重签会被 Gatekeeper 拦；脚本每次都会重签（即使没带 llama）。
- llama 只支持 `dist/llama-macos/bin/{metal,cpu}`；Intel Mac 没有官方 x64 预编译包，需自编放 `bin/cpu/`。
- `hdiutil` 用默认 HFS+/APFS 打包，体积与挂载行为未实测；`--no-dmg` 可回退只出 zip。

## 验证数据（2026-12-23，Arch WSL + Windows）

- Arch：`bash -n scripts/package_macos.sh` 通过；`--help` 完整输出头部注释；直接运行报
  「只能在 macOS 上运行（当前：Linux）」并 `exit=1`。
- Windows：`pwsh -NoProfile -File scripts/verify.ps1 -Local`：analyze 0 issue，678 测试全过（无新增/删除测试，与 `1.0.0+16` 基线一致），`pubspec.lock` 无改动。
- Arch 同步后：`git ls-files -s scripts/package_macos.sh` 应为 100755，平台中立测试结果见回填。

## 回滚

删除 `scripts/package_macos.sh` 与本文档，还原 `README.md`、`docs/development.md`、`docs/architecture.md`、
`docs/project.md`，版本号回退到 `1.0.0+16`；无数据库/数据格式变更。