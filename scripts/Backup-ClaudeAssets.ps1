<#
.SYNOPSIS
  Claude 重要資產每日備份到公司 OneDrive（異地、換機/磁碟壞掉都救得回）。

.DESCRIPTION
  備份內容（→ OneDrive\ClaudeBackup\）：
    - ~/.claude/projects/        全部對話原文 transcripts（最重要，無法重建）
    - ~/.claude/skills/          自建 skills（daily-data-check、rfc-onboarding…）
    - ~/.claude/plans/、scheduled-tasks/、backups/（含側欄索引備份）
    - ~/.claude/settings.json、settings.local.json、history.jsonl、CLAUDE.md
    - ~/.claude-mem/             記憶資料庫（db+wal+shm）、settings、modes
  一律排除（安全）：
    - .credentials.json、*cred*.xml、任何 *credential*（憑證不進雲端）
    - cache / chroma / logs / session-env 等可重建的暫存
  機制：robocopy /MIR 鏡像到固定目錄，歷史版本交給 OneDrive 版本控制。

.USAGE
  powershell -File "$HOME\.claude-mem\Backup-ClaudeAssets.ps1"
  （排程任務 ClaudeCode-Backup 每日 12:30 自動執行）
#>

$ErrorActionPreference = 'Continue'
$Dest    = Join-Path $HOME 'OneDrive\ClaudeBackup'
$LogFile = Join-Path $HOME '.claude-mem\logs\backup.log'

function Log([string]$m) {
    $dir = Split-Path $LogFile -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory $dir -Force | Out-Null }
    Add-Content $LogFile "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $m" -Encoding UTF8
    Write-Host $m
}

if (-not (Test-Path (Split-Path $Dest -Parent))) { Log "找不到 OneDrive 目錄，中止"; exit 1 }
if (-not (Test-Path $Dest)) { New-Item -ItemType Directory $Dest -Force | Out-Null }

$fail = 0
function Mirror([string]$Src, [string]$Name, [string[]]$ExtraArgs = @()) {
    if (-not (Test-Path $Src)) { Log "  skip（不存在）：$Src"; return }
    $d = Join-Path $Dest $Name
    $args = @($Src, $d, '/MIR', '/MT:8', '/R:2', '/W:5', '/NFL', '/NDL', '/NP', '/NJH',
              '/XF', '.credentials.json', '*credential*', '*cred*.xml', '*.lock', 'lockfile') + $ExtraArgs
    robocopy @args | Out-Null
    $rc = $LASTEXITCODE
    if ($rc -ge 8) { Log "  FAIL rc=$rc ：$Name"; $script:fail++ }
    else { Log "  ok  rc=$rc ：$Name" }
}

Log "===== backup start ====="

# ~/.claude 的核心資料
Mirror (Join-Path $HOME '.claude\projects')        'claude\projects'
Mirror (Join-Path $HOME '.claude\skills')          'claude\skills'
Mirror (Join-Path $HOME '.claude\plans')           'claude\plans'
Mirror (Join-Path $HOME '.claude\scheduled-tasks') 'claude\scheduled-tasks'
Mirror (Join-Path $HOME '.claude\backups')         'claude\backups'
Mirror (Join-Path $HOME '.claude\scripts')         'claude\scripts'

# ~/.claude-mem（排除可重建的 chroma / logs / observer 快取）
Mirror (Join-Path $HOME '.claude-mem') 'claude-mem' @('/XD', 'chroma', 'logs', 'observer-sessions', 'corpora')

# 單檔們
$singles = @('.claude\settings.json', '.claude\settings.local.json', '.claude\history.jsonl',
             '.claude\CLAUDE.md', '.claude\keybindings.json')
$sd = Join-Path $Dest 'claude'
if (-not (Test-Path $sd)) { New-Item -ItemType Directory $sd -Force | Out-Null }
foreach ($rel in $singles) {
    $p = Join-Path $HOME $rel
    if (Test-Path $p) { Copy-Item $p $sd -Force; Log "  ok  file：$rel" }
}

# 備份說明（給未來換機的自己）
$readme = @"
Claude 資產備份（由 Backup-ClaudeAssets.ps1 產生，每日 12:30）
還原到新機器：
  1. 安裝 Claude Code：irm https://claude.ai/install.ps1 | iex（或既有安裝方式）
  2. 把 claude\ 底下內容複製回 %USERPROFILE%\.claude\（同名目錄對應）
  3. 把 claude-mem\ 複製回 %USERPROFILE%\.claude-mem\
  4. claude login 重新登入（憑證不在備份內，by design）
  5. npx claude-mem install 重建外掛 runtime
  6. 還原 Desktop 側欄索引：
     powershell -File "%USERPROFILE%\.claude\scripts\restore-desktop-index-from-backup.ps1"
  7. 重建排程：powershell -File "%USERPROFILE%\.claude-mem\Guard-ClaudeMem.ps1" 後
     參照 SOLUTION-desktop-resilience-2026-08-12.md 的排程任務章節
最後備份時間：$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
"@
[System.IO.File]::WriteAllText((Join-Path $Dest 'README-RESTORE.txt'), $readme, [System.Text.UTF8Encoding]::new($true))

$total = (Get-ChildItem $Dest -Recurse -File -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum / 1MB
Log ("===== backup done：{0:N0} MB，失敗 {1} 項 =====" -f $total, $fail)
exit ($(if ($fail -gt 0) { 1 } else { 0 }))
