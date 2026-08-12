<#
.SYNOPSIS
  重裝 Claude Desktop 後，從 L5 備份還原左側對話索引（byte-exact，含 AI 標題）。

.DESCRIPTION
  Guard-ClaudeMem.ps1 的 L5 每小時把 %APPDATA%\Claude\claude-code-sessions
  備份到 ~/.claude/backups/desktop-session-index/<時間戳>/（保留 10 份）。
  本腳本把最新一份複製回去。請在 Claude Desktop「完全關閉」時執行，
  還原後再啟動 Desktop。

  若備份全滅（例如換新電腦），改用重建腳本（從 transcripts 重新產生索引）：
    powershell -File "$HOME\.claude\scripts\restore-desktop-sessions.ps1" -Apply

.USAGE
  powershell -File "$HOME\.claude\scripts\restore-desktop-index-from-backup.ps1"           # 還原最新備份
  powershell -File "$HOME\.claude\scripts\restore-desktop-index-from-backup.ps1" -List     # 列出可用備份
  powershell -File "$HOME\.claude\scripts\restore-desktop-index-from-backup.ps1" -Stamp 20260812-141019   # 指定備份
#>
param(
    [switch]$List,
    [string]$Stamp,
    [string]$DestOverride   # 演練用：還原到指定目錄而非真實索引位置（不檢查 Desktop 是否執行中）
)
$ErrorActionPreference = 'Stop'

$bkRoot = Join-Path $HOME '.claude\backups\desktop-session-index'
$dest   = if ($DestOverride) { $DestOverride } else { Join-Path $env:APPDATA 'Claude\claude-code-sessions' }

$backups = Get-ChildItem $bkRoot -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending
if (-not $backups) { Write-Host "沒有任何備份（$bkRoot）。改用 restore-desktop-sessions.ps1 -Apply 從 transcripts 重建。" -ForegroundColor Yellow; exit 1 }

if ($List) {
    foreach ($b in $backups) {
        $n = (Get-ChildItem $b.FullName -Recurse -Filter 'local_*.json').Count
        Write-Host ("  {0}   {1,4} 筆對話" -f $b.Name, $n)
    }
    exit 0
}

$pick = if ($Stamp) { $backups | Where-Object Name -eq $Stamp } else { $backups | Select-Object -First 1 }
if (-not $pick) { Write-Host "找不到備份 $Stamp" -ForegroundColor Red; exit 1 }

# Desktop 執行中會立刻改寫/回收索引，必須先關閉（演練模式免檢查）
if (-not $DestOverride -and (Get-Process -Name claude -ErrorAction SilentlyContinue)) {
    Write-Host "Claude Desktop 仍在執行。請完全關閉後再跑本腳本。" -ForegroundColor Red
    exit 1
}

$n = (Get-ChildItem $pick.FullName -Recurse -Filter 'local_*.json').Count
Write-Host "還原備份 $($pick.Name)（$n 筆對話）→ $dest"

# 現況先搬到旁邊而不是刪除
if (Test-Path $dest) {
    $aside = "$dest.pre-restore.$(Get-Date -Format 'yyyyMMdd-HHmmss')"
    Move-Item $dest $aside
    Write-Host "  原有索引已搬到 $aside"
}
Copy-Item $pick.FullName $dest -Recurse -Force
Remove-Item (Join-Path $dest '.sig') -Force -ErrorAction SilentlyContinue

Write-Host "完成。現在可以啟動 Claude Desktop。" -ForegroundColor Green
