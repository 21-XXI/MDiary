# MDiary 提交前校验：analyze -> test -> build（任一失败即中止）
#
# 门槛分级（2026-12-18，见 docs/project.md §12.2）：
#   -Local   本地小版本提交：只跑 analyze + test（跳过 build/smoke）
#   默认     云端发布：全量（提示词重生成 + analyze + test + build + 冒烟）
#
# 用法：powershell -ExecutionPolicy Bypass -File scripts\verify.ps1 [-Local] [-SkipBuild] [-SkipTest] [-SkipSmoke]
param(
    [switch]$Local,
    [switch]$SkipBuild,
    [switch]$SkipTest,
    [switch]$SkipSmoke
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$app = Join-Path $root 'apps\client_flutter'

if ($Local) {
    $SkipBuild = $true
    $SkipSmoke = $true
    Write-Host "==> 本地门槛：analyze + test（跳过 build/smoke）" -ForegroundColor Cyan
}

# 提示词重生成：SKILL.md 内容没变就跳过（省一次 dart JIT 编译）。
$g = Join-Path $app 'lib\rag\skill_prompts.g.dart'
$skills = @(
    (Join-Path $root 'skills\diary-distiller\SKILL.md'),
    (Join-Path $root 'skills\diary-planner\SKILL.md')
)
$needGen = $true
if ((Test-Path $g) -and (($skills | ForEach-Object { Test-Path $_ }) -notcontains $false)) {
    $gc = [System.IO.File]::ReadAllText($g)
    $needGen = $false
    foreach ($s in $skills) {
        if (-not $gc.Contains([System.IO.File]::ReadAllText($s))) { $needGen = $true; break }
    }
}
if ($needGen) {
    Write-Host "==> 生成 skill 提示词" -ForegroundColor Cyan
    $dart = Join-Path (Split-Path (Get-Command flutter).Source) 'cache\dart-sdk\bin\dart.exe'
    Push-Location $root
    & $dart run tool/gen_skill_prompts.dart
    if ($LASTEXITCODE -ne 0) { Pop-Location; throw "skill 提示词生成失败" }
    Pop-Location
}
else {
    Write-Host "==> skill 提示词未变化，跳过生成" -ForegroundColor DarkGray
}

Write-Host "==> 工作区: $app" -ForegroundColor Cyan
Push-Location $app
try {
    Write-Host "==> flutter pub get" -ForegroundColor Cyan
    flutter pub get
    if ($LASTEXITCODE -ne 0) { throw "pub get 失败" }

    Write-Host "==> flutter analyze" -ForegroundColor Cyan
    flutter analyze
    if ($LASTEXITCODE -ne 0) { throw "analyze 未通过（要求 0 issue）" }

    if (-not $SkipTest) {
        Write-Host "==> flutter test" -ForegroundColor Cyan
        flutter test
        if ($LASTEXITCODE -ne 0) { throw "单元测试未通过" }
    }
}
finally {
    Pop-Location
}

if (-not $SkipBuild) {
    # 交给 build.ps1：由它处理「中文路径 -> ASCII 目录联接」的问题。
    # verify 已跑过 pub get，传 -SkipPubGet 避免重复。
    & (Join-Path $PSScriptRoot 'build.ps1') -SkipPubGet
    if ($LASTEXITCODE -ne 0) { throw "Release 构建失败" }
}

if (-not $SkipSmoke) {
    & (Join-Path $PSScriptRoot 'smoke.ps1')
    if ($LASTEXITCODE -ne 0) { throw "冒烟测试未通过" }
}

Write-Host "==> 全部通过" -ForegroundColor Green