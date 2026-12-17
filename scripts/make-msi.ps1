# MDiary MSI 出包：Python msilib 建库打包 → 自签名证书签名。
#
# 不用 WiX light：其 TempFileCollection 在高完整性进程里建带 ACE 的临时目录
# 需要被禁用的特权（SeTakeOwnership 等）。msilib 走 FCI + COM，无此问题。
#
# 用法：
#   powershell -ExecutionPolicy Bypass -File scripts\make-msi.ps1
#   powershell -ExecutionPolicy Bypass -File scripts\make-msi.ps1 -SkipPackage
#
# 前置：
#   - Python 3（py -3 或 PATH 里的 python，标准库 msilib）
#   - dist\MDiary-<ver>-windows-x64\ 发布目录（没有则先跑 package.ps1）
#   - Windows SDK signtool（自签名证书在 CurrentUser\My，首次自动创建）
param(
    [switch]$SkipPackage
)

$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot

$pubspec = Get-Content (Join-Path $repo 'apps\client_flutter\pubspec.yaml') -Raw
$version = [regex]::Match($pubspec, '(?m)^version:\s*([\d.]+)').Groups[1].Value
if (-not $version) { throw '读不到 pubspec 版本号' }
$ver4 = "$version.0"
$name = "MDiary-$version-windows-x64"
$dist = Join-Path $repo 'dist'
$pkg = Join-Path $dist $name

if (-not (Test-Path (Join-Path $pkg 'mdiary.exe'))) {
    if ($SkipPackage) { throw "缺少发布目录 $pkg" }
    & (Join-Path $PSScriptRoot 'package.ps1')
    if ($LASTEXITCODE -ne 0) { throw 'package.ps1 失败' }
}

$msi = Join-Path $dist "$name.msi"
if (Test-Path $msi) { Remove-Item -LiteralPath $msi -Force }

$python = $null
if (Get-Command py -ErrorAction SilentlyContinue) { $python = 'py' }
elseif (Get-Command python -ErrorAction SilentlyContinue) { $python = 'python' }
else { throw '找不到 Python 3（msilib 建库需要）' }

Write-Host "==> msilib 建库 $name.msi" -ForegroundColor Cyan
if ($python -eq 'py') {
    & py -3 (Join-Path $PSScriptRoot 'make_msi.py') $pkg $msi $ver4
} else {
    & python (Join-Path $PSScriptRoot 'make_msi.py') $pkg $msi $ver4
}
if ($LASTEXITCODE -ne 0) { throw 'make_msi.py 失败' }

# ── 自签名代码签名证书（首次创建，5 年有效） ──
$cert = Get-ChildItem Cert:\CurrentUser\My |
    Where-Object { $_.FriendlyName -eq 'MDiary Code Signing (Self-Signed)' } |
    Select-Object -First 1
if (-not $cert) {
    Write-Host '==> 创建自签名代码签名证书' -ForegroundColor Cyan
    $cert = New-SelfSignedCertificate `
        -Type CodeSigningCert `
        -Subject 'CN=MDiary (Self-Signed)' `
        -FriendlyName 'MDiary Code Signing (Self-Signed)' `
        -CertStoreLocation Cert:\CurrentUser\My `
        -KeyUsage DigitalSignature `
        -KeyLength 2048 `
        -HashAlgorithm SHA256 `
        -NotAfter (Get-Date).AddYears(5)
}

$signtool = Get-ChildItem 'C:\Program Files (x86)\Windows Kits\10\bin' -Directory |
    Sort-Object Name -Descending |
    ForEach-Object { Join-Path $_.FullName 'x64\signtool.exe' } |
    Where-Object { Test-Path $_ } |
    Select-Object -First 1
if (-not $signtool) { throw '找不到 Windows SDK signtool' }

Write-Host '==> signtool 签名 MSI' -ForegroundColor Cyan
& $signtool sign /fd SHA256 /sha1 $cert.Thumbprint $msi
if ($LASTEXITCODE -ne 0) { throw '签名失败' }

# ── 校验和 ──
$sums = Join-Path $dist 'SHA256SUMS.txt'
$h = (Get-FileHash -LiteralPath $msi -Algorithm SHA256).Hash.ToLower()
$size = (Get-Item $msi).Length
Add-Content -LiteralPath $sums -Value "$h  $name.msi  ($size bytes)" -Encoding utf8

Write-Host '==> 完成' -ForegroundColor Green
Write-Host ('    {0}  {1:N1} MB' -f $msi, ($size / 1MB))