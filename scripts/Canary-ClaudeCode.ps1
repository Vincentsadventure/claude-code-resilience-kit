<#
.SYNOPSIS
  Claude Code 端到端 canary：定時實測「CLI → hooks → auth → API」整條鏈路。

.DESCRIPTION
  五層防護只擋「已知」故障；canary 負責抓「未知」故障（auth 過期、CLI 更新壞掉、
  新外掛擋 prompt、API 連不上…），確保排程 pipeline（daily-data-check 等）不會靜默失敗。

  流程：
    1. 在專用目錄跑 `claude -p "ping"`（headless、便宜模型、有逾時）
    2. 失敗 → 自動跑 Guard-ClaudeMem.ps1 修復 → 重試一次
    3. 仍失敗 → Windows 通知 + 桌面 CLAUDE-ALERT.txt（含診斷與救援指令）
    4. 成功 → 清除警示檔，寫 log

.USAGE
  powershell -File "$HOME\.claude-mem\Canary-ClaudeCode.ps1"          # 手動跑一次
  （排程任務 ClaudeCode-Canary 每 4 小時自動執行）
#>

$ErrorActionPreference = 'Continue'

$ClaudeExe = Join-Path $HOME '.local\bin\claude.exe'
$WorkDir   = Join-Path $HOME '.claude-canary'
$LogFile   = Join-Path $HOME '.claude-mem\logs\canary.log'
$AlertFile = Join-Path ([Environment]::GetFolderPath('Desktop')) 'CLAUDE-ALERT.txt'
$GuardPs1  = Join-Path $HOME '.claude-mem\Guard-ClaudeMem.ps1'
$TimeoutSec = 240

function Log([string]$m) {
    $dir = Split-Path $LogFile -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory $dir -Force | Out-Null }
    Add-Content $LogFile "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $m" -Encoding UTF8
    Write-Host $m
}

function Show-Toast([string]$Title, [string]$Body) {
    try {
        [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
        $xml = [Windows.UI.Notifications.ToastNotificationManager]::GetTemplateContent([Windows.UI.Notifications.ToastTemplateType]::ToastText02)
        $t = $xml.GetElementsByTagName('text')
    $t.Item(0).AppendChild($xml.CreateTextNode($Title)) | Out-Null
        $t.Item(1).AppendChild($xml.CreateTextNode($Body)) | Out-Null
        $appId = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
        [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($appId).Show(
            [Windows.UI.Notifications.ToastNotification]::new($xml))
    } catch { Log "toast 發送失敗：$($_.Exception.Message)" }
}

function Invoke-Ping {
    if (-not (Test-Path $WorkDir)) { New-Item -ItemType Directory $WorkDir -Force | Out-Null }
    $outF = Join-Path $WorkDir 'canary-out.txt'
    $errF = Join-Path $WorkDir 'canary-err.txt'
    Remove-Item $outF -Force -ErrorAction SilentlyContinue
    Remove-Item $errF -Force -ErrorAction SilentlyContinue

    $psi = @{
        FilePath               = $ClaudeExe
        # Start-Process 只以空白串接參數，含空白的參數必須自帶引號
        ArgumentList           = @('-p', '"reply with exactly: ok"', '--model', 'haiku')
        WorkingDirectory       = $WorkDir
        RedirectStandardOutput = $outF
        RedirectStandardError  = $errF
        NoNewWindow            = $true
        PassThru               = $true
    }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    try { $p = Start-Process @psi } catch { return @{ ok = $false; why = "無法啟動 claude.exe：$($_.Exception.Message)"; sec = 0 } }
    $null = $p.Handle   # 先取 Handle，否則 WaitForExit 後 ExitCode 讀不到（PS 已知行為）

    if (-not $p.WaitForExit($TimeoutSec * 1000)) {
        try { $p.Kill() } catch {}
        return @{ ok = $false; why = "逾時（>$TimeoutSec 秒）— CLI 卡住或 hook 阻塞"; sec = $sw.Elapsed.TotalSeconds }
    }
    $out = (Get-Content $outF -Raw -ErrorAction SilentlyContinue)
    $err = (Get-Content $errF -Raw -ErrorAction SilentlyContinue)
    if ($p.ExitCode -ne 0) {
        $detail = (@($err, $out) -join ' ').Trim()
        if ($detail.Length -gt 300) { $detail = $detail.Substring(0, 300) }
        return @{ ok = $false; why = "exit $($p.ExitCode)：$detail"; sec = $sw.Elapsed.TotalSeconds }
    }
    if ($out -notmatch '(?i)\bok\b') {
        $snip = if ($out) { $out.Trim() } else { '(無輸出)' }
        if ($snip.Length -gt 200) { $snip = $snip.Substring(0, 200) }
        return @{ ok = $false; why = "回應異常：$snip"; sec = $sw.Elapsed.TotalSeconds }
    }
    return @{ ok = $true; sec = [Math]::Round($sw.Elapsed.TotalSeconds, 1) }
}

# ---- 1st attempt ----
$r = Invoke-Ping
if ($r.ok) {
    Log "canary OK（$($r.sec)s）"
    if (Test-Path $AlertFile) { Remove-Item $AlertFile -Force; Log "已清除桌面警示檔（問題已恢復）" }
    exit 0
}

Log "canary 失敗：$($r.why) → 嘗試自動修復（Guard）"
& "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File $GuardPs1 -Quiet
Start-Sleep -Seconds 5

# ---- retry ----
$r2 = Invoke-Ping
if ($r2.ok) {
    Log "canary 第二次 OK（$($r2.sec)s）— Guard 自動修復成功"
    Show-Toast 'Claude Code 已自動修復' "canary 首次失敗（$($r.why)），Guard 修復後恢復正常。"
    if (Test-Path $AlertFile) { Remove-Item $AlertFile -Force }
    exit 0
}

# ---- still broken: alert ----
Log "canary 修復後仍失敗：$($r2.why) → 發出告警"
$body = @"
Claude Code 端到端檢測失敗（連自動修復都救不回），你的排程 pipeline（daily-data-check 等）可能正在靜默失敗！

時間        ：$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
第一次失敗  ：$($r.why)
修復後仍失敗：$($r2.why)

=== 救援步驟（依序嘗試） ===
1. 全面體檢修復：
   powershell -File "%USERPROFILE%\.claude-mem\Guard-ClaudeMem.ps1"
2. 看診斷：
   npx claude-mem doctor
   type "%USERPROFILE%\.claude-mem\logs\canary.log"
3. CLI 本身壞掉（更新出問題）→ 重裝/回滾：
   claude install latest
4. auth 過期 → 重新登入：
   claude login
完整 runbook：%USERPROFILE%\.claude-mem\SOLUTION-desktop-resilience-2026-08-12.md
"@
[System.IO.File]::WriteAllText($AlertFile, $body, [System.Text.UTF8Encoding]::new($true))
Show-Toast 'Claude Code 掛了！' "自動修復失敗：$($r2.why) — 詳見桌面 CLAUDE-ALERT.txt"
exit 1
