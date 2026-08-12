<#
.SYNOPSIS
  Claude Code Resilience Kit 一鍵安裝：複製腳本 + 註冊三個排程任務 + 立即套用防護。
.USAGE
  powershell -ExecutionPolicy Bypass -File .\Install-Tasks.ps1
#>
$ErrorActionPreference = 'Stop'
$repo = $PSScriptRoot

# 1. 複製腳本
$memDir = Join-Path $HOME '.claude-mem'
$scrDir = Join-Path $HOME '.claude\scripts'
foreach ($d in @($memDir, $scrDir)) { if (-not (Test-Path $d)) { New-Item -ItemType Directory $d -Force | Out-Null } }
foreach ($s in @('Guard-ClaudeMem.ps1', 'Canary-ClaudeCode.ps1', 'Backup-ClaudeAssets.ps1', 'Fix-ClaudeMemWorker.ps1')) {
    Copy-Item (Join-Path $repo "scripts\$s") $memDir -Force; Write-Host "  copied $s -> $memDir"
}
foreach ($s in @('restore-desktop-sessions.ps1', 'restore-desktop-index-from-backup.ps1')) {
    Copy-Item (Join-Path $repo "scripts\$s") $scrDir -Force; Write-Host "  copied $s -> $scrDir"
}

# 2. 註冊排程（一律用 powershell.exe 5.1 — Store 版 pwsh 的路徑會隨更新變動，排程會壞）
$ps51 = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
$set  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
        -ExecutionTimeLimit (New-TimeSpan -Minutes 30) -MultipleInstances IgnoreNew

$defs = @(
    @{ Name = 'ClaudeMem-Guard';   File = "$memDir\Guard-ClaudeMem.ps1";   Args = '-Quiet'
       Triggers = @((New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME),
                    (New-ScheduledTaskTrigger -Once -At (Get-Date).Date -RepetitionInterval (New-TimeSpan -Hours 1) -RepetitionDuration (New-TimeSpan -Days 3650)))
       Desc = 'claude-mem fail-open guard：防止外掛 hook 擋 prompt；自我修復；備份側欄索引。' },
    @{ Name = 'ClaudeCode-Canary'; File = "$memDir\Canary-ClaudeCode.ps1"; Args = ''
       Triggers = @((New-ScheduledTaskTrigger -Once -At (Get-Date).Date.AddHours(7) -RepetitionInterval (New-TimeSpan -Hours 4) -RepetitionDuration (New-TimeSpan -Days 3650)))
       Desc = 'Claude Code 端到端 canary：實測 CLI→hooks→auth→API，失敗自動修復+告警。' },
    @{ Name = 'ClaudeCode-Backup'; File = "$memDir\Backup-ClaudeAssets.ps1"; Args = ''
       Triggers = @((New-ScheduledTaskTrigger -Daily -At '12:30'))
       Desc = 'Claude 資產每日備份到 OneDrive（憑證排除）。' }
)
foreach ($d in $defs) {
    $arg = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$($d.File)`""
    if ($d.Args) { $arg += " $($d.Args)" }
    $a = New-ScheduledTaskAction -Execute $ps51 -Argument $arg
    Register-ScheduledTask -TaskName $d.Name -Action $a -Trigger $d.Triggers -Settings $set -Description $d.Desc -Force | Out-Null
    Write-Host "  task registered: $($d.Name)"
}

# 3. 立即套用防護
Write-Host "`nrunning initial guard..."
& $ps51 -NoProfile -ExecutionPolicy Bypass -File "$memDir\Guard-ClaudeMem.ps1"
Write-Host "`ndone. 隨時體檢：powershell -File `"$memDir\Guard-ClaudeMem.ps1`" -Verify" -ForegroundColor Green
