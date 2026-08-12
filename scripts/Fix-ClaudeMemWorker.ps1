<#
.SYNOPSIS
  claude-mem 記憶體 worker「一鍵修復」腳本。
  解決 UserPromptSubmit hook 被擋（"worker unreachable"）的殭屍 socket 問題。

.DESCRIPTION
  1. 先檢查 http://127.0.0.1:37777/health
  2. 若健康 → 直接結束
  3. 若不健康但 port 被占用 → 找出占用 port 37777 的整個進程樹（worker + chroma-mcp + python 子進程）並終止，
     清掉繼承 socket handle 的殭屍
  4. 重啟 worker 並再次驗證健康

.USAGE
  pwsh -File "$HOME\.claude-mem\Fix-ClaudeMemWorker.ps1"
#>

$ErrorActionPreference = 'SilentlyContinue'
$Port = 37777
$HealthUrl = "http://127.0.0.1:$Port/health"

function Test-WorkerHealthy {
    try {
        $r = Invoke-WebRequest -Uri $HealthUrl -TimeoutSec 4 -UseBasicParsing
        return ($r.StatusCode -eq 200)
    } catch { return $false }
}

Write-Host "[1/4] 檢查 worker 健康狀態..." -ForegroundColor Cyan
if (Test-WorkerHealthy) {
    Write-Host "  worker 正常 (HTTP 200)，無需修復。" -ForegroundColor Green
    exit 0
}
Write-Host "  worker 無回應。開始清理..." -ForegroundColor Yellow

Write-Host "[2/4] 找出占用 port $Port 的殭屍進程樹..." -ForegroundColor Cyan
$conns = Get-NetTCPConnection -LocalPort $Port -ErrorAction SilentlyContinue
$rootPids = @()
if ($conns) { $rootPids = $conns.OwningProcess | Sort-Object -Unique }

# 收集 claude-mem 相關的殘留進程（worker/chroma/python），這些常繼承 socket handle
$related = Get-CimInstance Win32_Process | Where-Object {
    $_.CommandLine -match 'claude-mem|worker-service|chroma|37777' -or $_.Name -match 'chroma-mcp'
}
$killPids = @()
$killPids += $rootPids
$killPids += $related.ProcessId
# 也把 chroma/python 的子進程一併收進來
foreach ($p in $related) {
    $children = Get-CimInstance Win32_Process -Filter "ParentProcessId=$($p.ProcessId)"
    $killPids += $children.ProcessId
}
$killPids = $killPids | Where-Object { $_ } | Sort-Object -Unique

if ($killPids.Count -eq 0) {
    Write-Host "  找不到殘留進程（可能只是 worker 沒啟動）。" -ForegroundColor Yellow
} else {
    foreach ($id in $killPids) {
        $proc = Get-Process -Id $id -ErrorAction SilentlyContinue
        $name = if ($proc) { $proc.ProcessName } else { "(dead-owner)" }
        try {
            Stop-Process -Id $id -Force -ErrorAction Stop
            Write-Host "  已終止 PID $id ($name)" -ForegroundColor Gray
        } catch {
            Write-Host "  無法終止 PID $id ($name)：$($_.Exception.Message)" -ForegroundColor DarkYellow
        }
    }
}

Start-Sleep -Seconds 3
$still = Get-NetTCPConnection -LocalPort $Port -ErrorAction SilentlyContinue
if ($still) {
    Write-Host "  警告：port $Port 仍被 PID $($still.OwningProcess) 占用。可能需要重開 Claude 或重開機。" -ForegroundColor Red
} else {
    Write-Host "  port $Port 已釋放。" -ForegroundColor Green
}

Write-Host "[3/4] 重啟 worker..." -ForegroundColor Cyan
$env:CI = "1"
npx --yes claude-mem restart 2>&1 | Select-Object -Last 3

Write-Host "[4/4] 驗證..." -ForegroundColor Cyan
Start-Sleep -Seconds 3
if (Test-WorkerHealthy) {
    Write-Host "  ✔ 修復成功，worker 已健康 (HTTP 200)。" -ForegroundColor Green
    exit 0
} else {
    Write-Host "  ✘ worker 仍無回應。請執行 'npx claude-mem doctor' 進一步診斷，或重開 Claude / 重開機。" -ForegroundColor Red
    exit 1
}
