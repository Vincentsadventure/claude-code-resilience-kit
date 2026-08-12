<#
.SYNOPSIS
  claude-mem 防護 / 自我修復腳本（fail-open 保證）。

.DESCRIPTION
  目的：確保 claude-mem 這個「記憶體外掛」永遠不可能擋住你送出 prompt。

  背景（2026-08-12 事件）：claude-mem 的 UserPromptSubmit hook 失敗時會用
  exit code 2 結束，而 Claude Code 把 hook 的 exit 2 解讀為「擋掉這個動作」。
  有兩條阻擋路徑：
    (A) worker 連不上 → 累計失敗數 >= CLAUDE_MEM_HOOK_FAIL_LOUD_THRESHOLD(預設3) → exit 2
        且計數器是「寫在磁碟上」的，worker 一直沒好就永遠不會歸零 → 每個 prompt 都被擋。
    (B) 任何非網路類例外（外掛更新出 bug / DB 損壞 / auth 4xx）→ 不看門檻，第一次就 exit 2。

  本腳本套用五層防護，且可重複執行（idempotent）：
    L1  ~/.claude-mem/settings.json 把門檻設到極大 → 封住 (A)
    L2  修補所有 hooks.json 的同步 hook，尾端加 "; exit 0" → 封住 (A)+(B)
        （外掛更新會產生新版本目錄與全新 hooks.json，所以本腳本設計成排程重複執行）
    L3  失敗計數器若已累積就歸零 → 立即解除任何殘留的封鎖
    L4  worker 健康檢查；不健康就清掉占用 port 的殭屍進程樹並重啟
    L5  備份 Claude Desktop 側欄對話索引（%APPDATA%\Claude\claude-code-sessions）
        → 重裝 Desktop 也不會再失去左側聊天列表（保留 10 份輪替）

.USAGE
  pwsh -File "$HOME\.claude-mem\Guard-ClaudeMem.ps1"            # 完整檢查 + 修復
  pwsh -File "$HOME\.claude-mem\Guard-ClaudeMem.ps1" -Quiet     # 給排程用，只寫 log
  pwsh -File "$HOME\.claude-mem\Guard-ClaudeMem.ps1" -Verify    # 只檢查不修改，回報狀態
#>

param(
    [switch]$Quiet,
    [switch]$Verify
)

$ErrorActionPreference = 'Continue'

$MemDir    = Join-Path $HOME '.claude-mem'
$PluginRt  = Join-Path $HOME '.claude\plugins'
$Port      = 37777
$HealthUrl = "http://127.0.0.1:$Port/health"
$Threshold = '999999999'
$Marker    = '# claude-mem-failopen'
$LogFile   = Join-Path $MemDir 'logs\guard.log'
$CounterF  = Join-Path $MemDir 'state\hook-failures.json'
$SettingsF = Join-Path $MemDir 'settings.json'

$script:Changed = @()
$script:Problems = @()

# UTF-8「無 BOM」寫檔（PS 5.1 的 Set-Content -Encoding UTF8 會加 BOM，可能弄壞 JSON 讀取端）
function Write-Utf8NoBom {
    param([string]$Path, [string]$Content)
    [System.IO.File]::WriteAllText($Path, $Content, [System.Text.UTF8Encoding]::new($false))
}

function Say {
    param([string]$Msg, [string]$Color = 'Gray')
    if (-not $Quiet) { Write-Host $Msg -ForegroundColor $Color }
    $dir = Split-Path $LogFile -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory $dir -Force | Out-Null }
    Add-Content $LogFile "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $Msg" -Encoding UTF8
}

# ---------------------------------------------------------------- L1: threshold
function Set-Threshold {
    $cur = @{}
    if (Test-Path $SettingsF) {
        try { (Get-Content $SettingsF -Raw | ConvertFrom-Json).PSObject.Properties |
                ForEach-Object { $cur[$_.Name] = $_.Value } } catch {
            $script:Problems += "settings.json 無法解析，跳過 L1"
            return
        }
    }
    if ("$($cur['CLAUDE_MEM_HOOK_FAIL_LOUD_THRESHOLD'])" -eq $Threshold) {
        Say "  [L1] 門檻已是 $Threshold" 'DarkGray'; return
    }
    if ($Verify) { $script:Problems += "[L1] 門檻未設定（目前: $($cur['CLAUDE_MEM_HOOK_FAIL_LOUD_THRESHOLD']))"; return }

    if (Test-Path $SettingsF) { Copy-Item $SettingsF "$SettingsF.bak" -Force }
    $cur['CLAUDE_MEM_HOOK_FAIL_LOUD_THRESHOLD'] = $Threshold
    Write-Utf8NoBom $SettingsF ($cur | ConvertTo-Json -Depth 5)
    Say "  [L1] 已把 CLAUDE_MEM_HOOK_FAIL_LOUD_THRESHOLD 設為 $Threshold" 'Green'
    $script:Changed += 'L1 threshold'
}

# -------------------------------------------------------------- L2: hooks patch
# 只修補「同步」hook（沒有 async:true 的）。async hook 本來就無法擋住動作。
function Set-HooksFailOpen {
    $targets = Get-ChildItem $PluginRt -Recurse -Filter hooks.json -ErrorAction SilentlyContinue |
               Where-Object { $_.FullName -match 'claude-mem|thedotmack' }
    if (-not $targets) { $script:Problems += '[L2] 找不到 claude-mem hooks.json'; return }

    foreach ($f in $targets) {
        try { $j = Get-Content $f.FullName -Raw | ConvertFrom-Json } catch {
            $script:Problems += "[L2] 無法解析 $($f.FullName)"; continue
        }
        if (-not $j.hooks) { continue }

        $patched = 0; $already = 0
        foreach ($evt in $j.hooks.PSObject.Properties.Name) {
            foreach ($grp in @($j.hooks.$evt)) {
                foreach ($h in @($grp.hooks)) {
                    if ($h.type -ne 'command' -or -not $h.command) { continue }
                    if ($h.command -notmatch 'worker-service\.cjs') { continue }
                    if ($h.async -eq $true) { continue }          # async 不會擋
                    if ($h.command -match [regex]::Escape($Marker)) { $already++; continue }
                    if (-not $Verify) { $h.command = "$($h.command) ; exit 0 $Marker" }
                    $patched++
                }
            }
        }

        if ($patched -eq 0) { Say "  [L2] 已是 fail-open ($already 個 hook)：$($f.Directory.Parent.Name)" 'DarkGray'; continue }
        if ($Verify) { $script:Problems += "[L2] $patched 個同步 hook 尚未 fail-open：$($f.FullName)"; continue }

        Copy-Item $f.FullName "$($f.FullName).bak" -Force
        Write-Utf8NoBom $f.FullName ($j | ConvertTo-Json -Depth 30)

        # 寫回後驗證 JSON 仍可解析，否則立刻還原
        try { Get-Content $f.FullName -Raw | ConvertFrom-Json | Out-Null }
        catch {
            Copy-Item "$($f.FullName).bak" $f.FullName -Force
            $script:Problems += "[L2] 寫入後 JSON 損壞，已還原：$($f.FullName)"
            continue
        }
        Say "  [L2] 已修補 $patched 個同步 hook：$($f.FullName)" 'Green'
        $script:Changed += "L2 $($f.FullName)"
    }
}

# ------------------------------------------------------------- L3: reset counter
function Reset-FailureCounter {
    if (-not (Test-Path $CounterF)) { Say '  [L3] 無計數器檔（正常）' 'DarkGray'; return }
    try { $n = (Get-Content $CounterF -Raw | ConvertFrom-Json).consecutiveFailures } catch { $n = 'unparseable' }
    if ($n -eq 0) { Say '  [L3] 失敗計數器 = 0' 'DarkGray'; return }
    if ($Verify) { $script:Problems += "[L3] 失敗計數器 = $n（>0，代表 hook 正在失敗）"; return }
    Write-Utf8NoBom $CounterF '{"consecutiveFailures":0,"lastFailureAt":0}'
    Say "  [L3] 失敗計數器 $n -> 0（解除封鎖）" 'Green'
    $script:Changed += 'L3 counter reset'
}

# ------------------------------------------------------- L4: worker self-healing
function Test-WorkerHealthy {
    try { return ((Invoke-WebRequest -Uri $HealthUrl -TimeoutSec 4 -UseBasicParsing).StatusCode -eq 200) }
    catch { return $false }
}

function Repair-Worker {
    if (Test-WorkerHealthy) { Say '  [L4] worker 健康 (HTTP 200)' 'DarkGray'; return }
    if ($Verify) { $script:Problems += '[L4] worker 無回應'; return }

    Say '  [L4] worker 無回應，清理殭屍進程樹...' 'Yellow'
    $killPids = @()
    $killPids += (Get-NetTCPConnection -LocalPort $Port -ErrorAction SilentlyContinue).OwningProcess
    $related = Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
        $_.CommandLine -match 'claude-mem|worker-service|chroma' -or $_.Name -match 'chroma-mcp'
    }
    $killPids += $related.ProcessId
    foreach ($p in $related) {
        $killPids += (Get-CimInstance Win32_Process -Filter "ParentProcessId=$($p.ProcessId)" -ErrorAction SilentlyContinue).ProcessId
    }
    foreach ($id in ($killPids | Where-Object { $_ } | Sort-Object -Unique)) {
        try { Stop-Process -Id $id -Force -ErrorAction Stop; Say "        終止 PID $id" 'DarkGray' } catch {}
    }

    Start-Sleep -Seconds 3
    $env:CI = '1'
    npx --yes claude-mem restart *>&1 | Out-Null
    Start-Sleep -Seconds 5

    if (Test-WorkerHealthy) {
        Say '  [L4] worker 已修復 (HTTP 200)' 'Green'
        $script:Changed += 'L4 worker restarted'
    } else {
        Say '  [L4] worker 仍無回應 — 但 L1/L2 保證不會擋住 prompt，記憶功能暫時降級' 'Yellow'
        $script:Problems += '[L4] worker 重啟後仍無回應'
    }
}

# --------------------------------------------------- L5: sidebar index backup
# Desktop 重裝會清掉側欄索引（對話列表）。索引很小（每筆 <1KB），直接整包備份。
# 還原：pwsh -File "$HOME\.claude\scripts\restore-desktop-sessions.ps1" -Apply
#       或把最新備份複製回 %APPDATA%\Claude\claude-code-sessions
function Backup-SessionIndex {
    $src = Join-Path $env:APPDATA 'Claude\claude-code-sessions'
    if (-not (Test-Path $src)) { Say '  [L5] 找不到側欄索引目錄（Desktop 未安裝？）' 'DarkGray'; return }
    $cnt = (Get-ChildItem $src -Recurse -Filter 'local_*.json' -ErrorAction SilentlyContinue).Count
    if ($cnt -eq 0) { Say '  [L5] 索引目前是空的，略過備份（避免用空索引蓋掉好備份）' 'Yellow'; return }

    $bkRoot = Join-Path $HOME '.claude\backups\desktop-session-index'
    if (-not (Test-Path $bkRoot)) { New-Item -ItemType Directory $bkRoot -Force | Out-Null }

    # 內容沒變就不新增備份
    $latest = Get-ChildItem $bkRoot -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -First 1
    $sig = (Get-ChildItem $src -Recurse -File | Sort-Object FullName | ForEach-Object { "$($_.Name)|$($_.Length)|$($_.LastWriteTimeUtc.Ticks)" }) -join ';'
    $sigHash = [BitConverter]::ToString([System.Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($sig))).Replace('-','').Substring(0,16)
    if ($latest -and (Test-Path (Join-Path $latest.FullName '.sig')) -and ((Get-Content (Join-Path $latest.FullName '.sig') -Raw).Trim() -eq $sigHash)) {
        Say "  [L5] 索引無變化（$cnt 筆），沿用既有備份 $($latest.Name)" 'DarkGray'; return
    }
    # Desktop 執行中索引隨時在變，「尚未備份」是常態（每小時自動補），僅提示不算問題
    if ($Verify) { Say "  [L5] 索引有變化，下次排程會自動備份（$cnt 筆）" 'DarkGray'; return }

    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $dest = Join-Path $bkRoot $stamp
    Copy-Item $src $dest -Recurse -Force
    Write-Utf8NoBom (Join-Path $dest '.sig') $sigHash
    Say "  [L5] 已備份側欄索引（$cnt 筆對話）→ $dest" 'Green'
    $script:Changed += 'L5 index backup'

    # 只保留最近 10 份
    Get-ChildItem $bkRoot -Directory | Sort-Object Name -Descending | Select-Object -Skip 10 |
        ForEach-Object { Remove-Item $_.FullName -Recurse -Force }
}

# ------------------------------------------- L6: generic sync-hook surveillance
# 只回報、不自動修補：其他外掛的同步 hook 可能「本來就該擋」（例如安全掃描類），
# 自動加 exit 0 會破壞其語意。這層的目的是：新外掛一出現同步 hook 就讓你知道。
function Scan-ForeignSyncHooks {
    $enabled = @()
    foreach ($sf in @((Join-Path $HOME '.claude\settings.json'), (Join-Path $HOME '.claude\settings.local.json'))) {
        if (-not (Test-Path $sf)) { continue }
        try {
            $s = Get-Content $sf -Raw | ConvertFrom-Json
            if ($s.enabledPlugins) { $enabled += $s.enabledPlugins.PSObject.Properties | Where-Object Value | ForEach-Object Name }
            # 使用者自訂 hooks（settings.json 的 hooks 區塊）也可能阻擋
            if ($s.hooks) {
                foreach ($evt in $s.hooks.PSObject.Properties.Name) {
                    foreach ($grp in @($s.hooks.$evt)) { foreach ($h in @($grp.hooks)) {
                        if ($h.type -eq 'command' -and $h.async -ne $true) {
                            Say "  [L6] 注意：$(Split-Path $sf -Leaf) 有使用者自訂同步 hook（$evt）— 失敗會擋操作" 'Yellow'
                        }
                    } }
                }
            }
        } catch {}
    }

    $foreign = 0
    Get-ChildItem $PluginRt -Recurse -Filter hooks.json -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notmatch 'claude-mem|thedotmack' } | ForEach-Object {
        # 只看「已啟用」外掛的 hooks
        $inEnabled = $false
        foreach ($e in $enabled) {
            $pname = ($e -split '@')[0]
            if ($_.FullName -match [regex]::Escape($pname)) { $inEnabled = $true; break }
        }
        if (-not $inEnabled) { return }
        try { $j = Get-Content $_.FullName -Raw | ConvertFrom-Json } catch { return }
        if (-not $j.hooks) { return }
        foreach ($evt in $j.hooks.PSObject.Properties.Name) {
            foreach ($grp in @($j.hooks.$evt)) { foreach ($h in @($grp.hooks)) {
                if ($h.type -eq 'command' -and $h.async -ne $true -and $h.command -notmatch [regex]::Escape($Marker)) {
                    $foreign++
                    Say "  [L6] 新外掛同步 hook：$evt ← $($_.FullName)" 'Yellow'
                }
            } }
        }
    }
    if ($foreign -eq 0) { Say '  [L6] 無其他外掛的同步 hook' 'DarkGray' }
    else { $script:Problems += "[L6] 發現 $foreign 個非 claude-mem 的同步 hook（失敗時會擋操作，請人工確認）" }
}

# ------------------------------------------------------------------------- main
Say ('=' * 60)
Say "claude-mem guard  $(if($Verify){'[VERIFY ONLY]'}else{'[REPAIR]'})"
Set-Threshold
Set-HooksFailOpen
Reset-FailureCounter
Repair-Worker
Backup-SessionIndex
Scan-ForeignSyncHooks

if ($Verify) {
    if ($script:Problems.Count -eq 0) { Say '結果：全部防護就位 ✔' 'Green'; exit 0 }
    Say '結果：發現問題 ↓' 'Red'
    $script:Problems | ForEach-Object { Say "  - $_" 'Red' }
    exit 1
}

if ($script:Changed.Count -gt 0) { Say "已變更：$($script:Changed -join ', ')" 'Green' }
else { Say '無需變更，防護已就位 ✔' 'Green' }
if ($script:Problems.Count -gt 0) { $script:Problems | ForEach-Object { Say "  ! $_" 'Yellow' } }
exit 0
