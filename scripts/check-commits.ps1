# 提交规范检查：确认最近 N 条提交按 .gitmessage 模板写了审查意见
#
# 用法：powershell -ExecutionPolicy Bypass -File scripts\check-commits.ps1 [-Count 10]
# 退出码：0 全部合规；1 存在缺失段落的提交
#
# 实现说明：匹配仍在 Git 侧完成（字节比对，PS 5.1 下也不会有中文解码问题）。
# 每条提交先用一次 `--all-match --grep×5` 判定「五段齐全」（1 次进程创建）；
# 只有不合规的提交才逐段 --grep 定位缺失（最多 5 次）。
# 相比旧实现（每条提交固定 5 次 --grep），10 条全合规时从 51 次进程降到 11 次。
param(
    [int]$Count = 10
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }
$repo = Split-Path -Parent $PSScriptRoot
$required = @('改动', '原因', '风险', '验证', '回滚')

$hashes = & git -C $repo log -n $Count --format='%H'
if ($LASTEXITCODE -ne 0 -or -not $hashes) {
    Write-Host "读取 Git 历史失败：确认 $repo 是 Git 仓库" -ForegroundColor Red
    exit 1
}

$grepAll = @()
foreach ($section in $required) { $grepAll += "--grep=$section" }

$failed = 0
foreach ($hash in $hashes) {
    $short = $hash.Substring(0, 7)
    $subject = & git -C $repo log -1 --format='%s' $hash
    $hit = & git -C $repo log -1 --format='%H' $hash --all-match @grepAll
    if ($hit) {
        Write-Host ("OK   {0} {1}" -f $short, $subject) -ForegroundColor DarkGray
        continue
    }
    $missing = @()
    foreach ($section in $required) {
        $one = & git -C $repo log -1 --format='%H' $hash --grep="$section"
        if (-not $one) { $missing += $section }
    }
    $failed++
    Write-Host ("FAIL {0} {1}" -f $short, $subject) -ForegroundColor Red
    Write-Host ("       缺少：{0}" -f ($missing -join '、')) -ForegroundColor Red
}

Write-Host ""
if ($failed -gt 0) {
    Write-Host ("{0}/{1} 条提交不符合模板，请按 .gitmessage 补齐后 amend" -f $failed, $hashes.Count) -ForegroundColor Red
    exit 1
}
Write-Host ("最近 {0} 条提交全部符合 .gitmessage 模板（改动/原因/风险/验证/回滚）" -f $hashes.Count) -ForegroundColor Green