# MDiary 版本号推进（2026-12-18 新规，见 docs/project.md §12.2）
#
#   -Local    本地提交：构建号 D+1（A.B.C+D -> A.B.C+(D+1)），不打 tag
#   -Release  云端发布：发布号 C+1、D 归零（-> A.B.(C+1)+0），提交后打 tag vA.B.C.D
#   -DryRun   只打印将发生的变更，不写文件
#
# 同步四处：pubspec.yaml / lib/core/app_info.dart / README 徽章与最新版文案 / Runner.rc 回落值。
# （Runner.rc 正式构建经 FLUTTER_VERSION_* 宏自动取 pubspec 四段版本，回落值仅为保险。）
# 不自动 commit/tag：按提交规范 git diff 自审后手动提交。
#
# 用法：
#   powershell -ExecutionPolicy Bypass -File scripts\bump.ps1 -Local
#   powershell -ExecutionPolicy Bypass -File scripts\bump.ps1 -Release
#   powershell -ExecutionPolicy Bypass -File scripts\bump.ps1 -Local -DryRun
param(
    [switch]$Local,
    [switch]$Release,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
if ($Local -eq $Release) { throw '必须且只能选择 -Local 或 -Release 之一' }

$root = Split-Path -Parent $PSScriptRoot
$app = Join-Path $root 'apps\client_flutter'

$pubspecPath = Join-Path $app 'pubspec.yaml'
$pubspec = [System.IO.File]::ReadAllText($pubspecPath)
$m = [regex]::Match($pubspec, '(?m)^version:\s*(\d+)\.(\d+)\.(\d+)\+(\d+)\s*$')
if (-not $m.Success) { throw 'pubspec.yaml 未找到 version: A.B.C+D' }
$a = [int]$m.Groups[1].Value
$b = [int]$m.Groups[2].Value
$c = [int]$m.Groups[3].Value
$d = [int]$m.Groups[4].Value
$oldTriple = "$a.$b.$c"
$oldFull = "$a.$b.$c.$d"
$oldSpec = "$a.$b.$c+$d"
$oldD = $d

if ($Local) { $d += 1 } else { $c += 1; $d = 0 }
$newTriple = "$a.$b.$c"
$newFull = "$a.$b.$c.$d"
$newSpec = "$a.$b.$c+$d"

$edits = @(
    @{ Path = $pubspecPath; Old = "version: $oldSpec"; New = "version: $newSpec" },
    @{ Path = (Join-Path $app 'lib\core\app_info.dart'); Old = "const int appBuildNumber = $oldD;"; New = "const int appBuildNumber = $d;" },
    @{ Path = (Join-Path $root 'README.md'); Old = "version-$oldFull-green"; New = "version-$newFull-green" },
    @{ Path = (Join-Path $root 'README.md'); Old = "最新版（v$oldFull）"; New = "最新版（v$newFull）" },
    @{ Path = (Join-Path $app 'windows\runner\Runner.rc'); Old = "#define VERSION_AS_NUMBER $($oldTriple.Replace('.', ',')),$oldD"; New = "#define VERSION_AS_NUMBER $($newTriple.Replace('.', ',')),$d" }
)
if ($oldTriple -ne $newTriple) {
    $edits += @{ Path = (Join-Path $app 'lib\core\app_info.dart'); Old = "const String appVersion = '$oldTriple';"; New = "const String appVersion = '$newTriple';" }
    $edits += @{ Path = (Join-Path $app 'windows\runner\Runner.rc'); Old = "#define VERSION_AS_STRING `"$oldTriple`""; New = "#define VERSION_AS_STRING `"$newTriple`"" }
}

$mode = if ($Local) { '本地提交（D+1）' } else { '云端发布（C+1，D 归零）' }
Write-Host "==> $mode ：$oldSpec -> $newSpec（显示版本 $oldFull -> $newFull）" -ForegroundColor Cyan
if ($DryRun) { Write-Host '    [DryRun] 以下变更不会写入：' -ForegroundColor Yellow }

foreach ($e in $edits) {
    if ($e.Old -eq $e.New) { continue }
    $bytes = [System.IO.File]::ReadAllBytes($e.Path)
    $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
    $text = [System.IO.File]::ReadAllText($e.Path)
    if (-not $text.Contains($e.Old)) { throw "$($e.Path) 未找到待替换内容：$($e.Old)" }
    if (-not $DryRun) {
        # 保留原文件 BOM 状态（Runner.rc 带 UTF-8 BOM，rc.exe 依赖它识别编码）。
        $enc = [System.Text.UTF8Encoding]::new($hasBom)
        [System.IO.File]::WriteAllText($e.Path, $text.Replace($e.Old, $e.New), $enc)
    }
    Write-Host "    $($e.Path)" -ForegroundColor DarkGray
    Write-Host "      $($e.Old)  ->  $($e.New)"
}

Write-Host ''
if ($Local) {
    Write-Host '后续：scripts\verify.ps1 -Local（analyze + test）→ git diff 自审 → 按 .gitmessage 提交。' -ForegroundColor Green
}
else {
    Write-Host "后续：scripts\verify.ps1（全量）→ package.ps1 → make-msi.ps1 → git diff 自审提交 → git tag v$newFull → push 并发布 Release 资产。" -ForegroundColor Green
}