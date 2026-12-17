# 审查记录：CUDA 后端改为随主包分发（2026-12-17）

## 范围

`scripts/package.ps1` 默认出包后端由 CPU+Vulkan 改为 **CPU+Vulkan+CUDA**，
CUDA 独立增强包仅在 `-NoCuda` 精简模式单独出；`dist/` 重出 1.0.0 zip 与 MSI
（各 ~986 MB，185 文件），删除冗余的 CUDA 增强包；README / release-notes /
development.md 同步。

## 原因

用户要求：`MDiary-1.0.0-llama-cuda-addon.zip` 随 MSI 和绿色版包分发。
CUDA 后端自包含（cublas/cudart DLL 齐全，1.17 GB 未压缩），无需外部安装。

## 风险

- 两包体积由 ~71 MB 涨到 ~986 MB（非 NVIDIA 用户多下载约 915 MB）；
  自动更新时整包下载成本同涨。
- MSI 重新签名，ProductCode 变更（{11C8512C-58BC-4D13-B62F-7E12872450F8}）；
  已装旧 MSI 的用户用新 MSI 覆盖安装走升级（Upgrade 表全版本检测）。
- 独立 CUDA 增强包不再产出（需要时可 `package.ps1 -NoCuda` 重新生成）。

## 验证

- `package.ps1 -SkipBuild` 出含 CUDA 主包 zip 986 MB。
- `make-msi.ps1` 重建签名 MSI 986 MB；`msiexec /qn` 静默安装到临时目录：
  185 文件（140 + 45 CUDA），`llama\bin\cuda\ggml-cuda.dll`、`cublas64_12.dll` 在位；
  `/x` 卸载清理干净。
- 新 SHA256 写入 dist/SHA256SUMS.txt。

## 回滚

`git revert` 本提交恢复 `-WithCuda` 语义；重新跑 `package.ps1`（旧默认）即可出精简包。