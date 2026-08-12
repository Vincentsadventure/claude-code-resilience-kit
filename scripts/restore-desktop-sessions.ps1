param([switch]$Apply)

$ErrorActionPreference = 'Stop'

# --- locate the desktop app's sidebar index dir (accountUuid\orgUuid) ---
$sessRoot = Join-Path $env:APPDATA 'Claude\claude-code-sessions'
$acct = Get-ChildItem $sessRoot -Directory | Select-Object -First 1
$org  = Get-ChildItem $acct.FullName -Directory | Select-Object -First 1
$destDir = $org.FullName
Write-Output "target dir : $destDir"

$projRoot = Join-Path $env:USERPROFILE '.claude\projects'
$OBSERVER_PATTERN = '*claude-mem-observer-sessions'

function Clean-Title([string]$t) {
    if (-not $t) { return $null }
    $t = $t.Trim()

    # unwrap: A session-scoped Stop hook is now active with condition: "<real prompt>
    if ($t -match '(?s)^A session-scoped Stop hook is now active with condition:\s*"(.+)$') { $t = $Matches[1].Trim() }

    # unwrap skill preamble: Base directory for this skill: <path>  # <skill title>
    if ($t -match '(?s)^Base directory for this skill:\s*\S.*?[\r\n]+\s*#\s*(.+)$') { $t = $Matches[1].Trim() }

    # drop a leading markdown heading marker
    $t = $t -replace '^#+\s*', ''

    # collapse whitespace
    $t = ($t -replace '\s+', ' ').Trim()
    if ($t.Length -eq 0) { return $null }

    # reject shell/hook noise
    if ($t -match '^\[?export PATH=') { return $null }
    if ($t -match '^<') { return $null }

    if ($t.Length -gt 70) { $t = $t.Substring(0, 70).TrimEnd() + '...' }
    return $t
}

function Get-SessionMeta([string]$path) {
    $title = $null; $summary = $null; $cwd = $null; $model = $null; $rawFirst = $null
    $firstTs = $null; $n = 0
    $sr = New-Object System.IO.StreamReader($path, [System.Text.Encoding]::UTF8)
    try {
        while (($line = $sr.ReadLine()) -ne $null) {
            $n++
            if ($n -gt 600) { break }
            if ($line.Length -lt 5) { continue }
            try { $o = $line | ConvertFrom-Json } catch { continue }

            if (-not $firstTs -and $o.timestamp) { $firstTs = $o.timestamp }
            if (-not $cwd -and $o.cwd) { $cwd = $o.cwd }
            if (-not $summary -and $o.type -eq 'summary' -and $o.summary) { $summary = [string]$o.summary }
            if (-not $model -and $o.type -eq 'assistant' -and $o.message.model) { $model = [string]$o.message.model }

            if (-not $title) {
                $txt = $null
                if ($o.type -eq 'queue-operation' -and $o.operation -eq 'enqueue' -and $o.content) {
                    $txt = [string]$o.content
                }
                elseif ($o.type -eq 'user' -and $o.isSidechain -ne $true -and $o.message) {
                    $c = $o.message.content
                    if ($c -is [string]) { $txt = $c }
                    elseif ($c) { foreach ($p in $c) { if ($p.type -eq 'text' -and $p.text) { $txt = [string]$p.text; break } } }
                }
                if ($txt) {
                    $t = $txt.Trim()
                    if (-not ($t.StartsWith('Caveat:') -or $t.StartsWith('[Request interrupted') -or
                              $t.StartsWith('This session is being continued') -or $t.StartsWith('API Error'))) {
                        if (-not $rawFirst) { $rawFirst = $t }
                        $title = Clean-Title $t
                    }
                }
            }
            if ($title -and $cwd -and $model) { break }
        }
    } finally { $sr.Close() }

    if (-not $title -and $summary) { $title = Clean-Title $summary }
    if (-not $title -and $rawFirst) {
        # last resort: keep the session, use its raw opening text as-is
        $t = ($rawFirst -replace '\s+', ' ').Trim()
        if ($t.Length -gt 70) { $t = $t.Substring(0, 70).TrimEnd() + '...' }
        if ($t) { $title = $t }
    }
    [pscustomobject]@{ title = $title; cwd = $cwd; model = $model; firstTs = $firstTs }
}

# --- gather real sessions (exclude the claude-mem observer background jobs) ---
$files = Get-ChildItem $projRoot -Recurse -Filter *.jsonl -File |
         Where-Object { param([switch]$Apply)

$ErrorActionPreference = 'Stop'

# --- locate the desktop app's sidebar index dir (accountUuid\orgUuid) ---
$sessRoot = Join-Path $env:APPDATA 'Claude\claude-code-sessions'
$acct = Get-ChildItem $sessRoot -Directory | Select-Object -First 1
$org  = Get-ChildItem $acct.FullName -Directory | Select-Object -First 1
$destDir = $org.FullName
Write-Output "target dir : $destDir"

$projRoot = Join-Path $env:USERPROFILE '.claude\projects'
$OBSERVER_PATTERN = '*claude-mem-observer-sessions'

function Clean-Title([string]$t) {
    if (-not $t) { return $null }
    $t = $t.Trim()

    # unwrap: A session-scoped Stop hook is now active with condition: "<real prompt>
    if ($t -match '(?s)^A session-scoped Stop hook is now active with condition:\s*"(.+)$') { $t = $Matches[1].Trim() }

    # unwrap skill preamble: Base directory for this skill: <path>  # <skill title>
    if ($t -match '(?s)^Base directory for this skill:\s*\S.*?[\r\n]+\s*#\s*(.+)$') { $t = $Matches[1].Trim() }

    # drop a leading markdown heading marker
    $t = $t -replace '^#+\s*', ''

    # collapse whitespace
    $t = ($t -replace '\s+', ' ').Trim()
    if ($t.Length -eq 0) { return $null }

    # reject shell/hook noise
    if ($t -match '^\[?export PATH=') { return $null }
    if ($t -match '^<') { return $null }

    if ($t.Length -gt 70) { $t = $t.Substring(0, 70).TrimEnd() + '...' }
    return $t
}

function Get-SessionMeta([string]$path) {
    $title = $null; $summary = $null; $cwd = $null; $model = $null; $rawFirst = $null
    $firstTs = $null; $n = 0
    $sr = New-Object System.IO.StreamReader($path, [System.Text.Encoding]::UTF8)
    try {
        while (($line = $sr.ReadLine()) -ne $null) {
            $n++
            if ($n -gt 600) { break }
            if ($line.Length -lt 5) { continue }
            try { $o = $line | ConvertFrom-Json } catch { continue }

            if (-not $firstTs -and $o.timestamp) { $firstTs = $o.timestamp }
            if (-not $cwd -and $o.cwd) { $cwd = $o.cwd }
            if (-not $summary -and $o.type -eq 'summary' -and $o.summary) { $summary = [string]$o.summary }
            if (-not $model -and $o.type -eq 'assistant' -and $o.message.model) { $model = [string]$o.message.model }

            if (-not $title) {
                $txt = $null
                if ($o.type -eq 'queue-operation' -and $o.operation -eq 'enqueue' -and $o.content) {
                    $txt = [string]$o.content
                }
                elseif ($o.type -eq 'user' -and $o.isSidechain -ne $true -and $o.message) {
                    $c = $o.message.content
                    if ($c -is [string]) { $txt = $c }
                    elseif ($c) { foreach ($p in $c) { if ($p.type -eq 'text' -and $p.text) { $txt = [string]$p.text; break } } }
                }
                if ($txt) {
                    $t = $txt.Trim()
                    if (-not ($t.StartsWith('Caveat:') -or $t.StartsWith('[Request interrupted') -or
                              $t.StartsWith('This session is being continued') -or $t.StartsWith('API Error'))) {
                        if (-not $rawFirst) { $rawFirst = $t }
                        $title = Clean-Title $t
                    }
                }
            }
            if ($title -and $cwd -and $model) { break }
        }
    } finally { $sr.Close() }

    if (-not $title -and $summary) { $title = Clean-Title $summary }
    if (-not $title -and $rawFirst) {
        # last resort: keep the session, use its raw opening text as-is
        $t = ($rawFirst -replace '\s+', ' ').Trim()
        if ($t.Length -gt 70) { $t = $t.Substring(0, 70).TrimEnd() + '...' }
        if ($t) { $title = $t }
    }
    [pscustomobject]@{ title = $title; cwd = $cwd; model = $model; firstTs = $firstTs }
}

# --- gather real sessions (exclude the claude-mem observer background jobs) ---
$files = Get-ChildItem $projRoot -Recurse -Filter *.jsonl -File |
         Where-Object { $_.Directory.Name -ne $OBSERVER }

# do not touch the session that is running right now
$liveCli = Get-ChildItem $destDir -Filter 'local_*.json' | ForEach-Object {
    (Get-Content $_.FullName -Raw | ConvertFrom-Json).cliSessionId
}

$plan = New-Object System.Collections.ArrayList
foreach ($f in $files) {
    $cli = [System.IO.Path]::GetFileNameWithoutExtension($f.Name)
    if ($liveCli -contains $cli) { continue }

    $m = Get-SessionMeta $f.FullName
    if (-not $m.title -or -not $m.cwd) { continue }   # no real user prompt -> not a chat

    $cwd = $m.cwd
    if (-not (Test-Path $cwd)) {
        # deleted worktree: fall back to the nearest existing ancestor
        $p = $cwd
        while ($p -and -not (Test-Path $p)) { $p = Split-Path $p -Parent }
        if (-not $p) { continue }
        $cwd = $p
    }

    $created = if ($m.firstTs) { [DateTimeOffset]([datetime]$m.firstTs).ToUniversalTime() } else { [DateTimeOffset]$f.CreationTimeUtc }
    $last    = [DateTimeOffset]$f.LastWriteTimeUtc

    $model = $m.model
    if (-not $model) { $model = 'claude-opus-5' }

    [void]$plan.Add([pscustomobject]@{
        file  = "local_$cli.json"
        json  = [ordered]@{
            sessionId                = "local_$cli"
            cliSessionId             = $cli
            cwd                      = $cwd
            originCwd                = $cwd
            lastFocusedAt            = $last.ToUnixTimeMilliseconds()
            createdAt                = $created.ToUnixTimeMilliseconds()
            lastActivityAt           = $last.ToUnixTimeMilliseconds()
            model                    = $model
            effort                   = 'high'
            isArchived               = $false
            title                    = $m.title
            titleSource              = 'auto'
            permissionMode           = 'auto'
            remoteMcpServersConfig   = @()
            chromePermissionMode     = 'skip_all_permission_checks'
            alwaysAllowedReasons     = @()
            sessionPermissionUpdates = @()
            classifierSummaryEnabled = $true
            reportFindingsCard       = $true
            spawnSeed                = @{}
        }
        when  = $last
        title = $m.title
    })
}

$plan = $plan | Sort-Object when -Descending
Write-Output "sessions to restore: $($plan.Count)`n"
$plan | ForEach-Object { "{0}  {1,-22} {2}" -f $_.when.ToLocalTime().ToString('MM/dd HH:mm'), (Split-Path $_.json.cwd -Leaf), $_.title }

if (-not $Apply) { Write-Output "`n[DRY RUN] re-run with -Apply to write the files."; return }

$w = 0
foreach ($p in $plan) {
    $dest = Join-Path $destDir $p.file
    ($p.json | ConvertTo-Json -Depth 5 -Compress) | Set-Content $dest -Encoding UTF8 -NoNewline
    $w++
}
Write-Output "`nWROTE $w files into $destDir"
Write-Output "total local_*.json now: $((Get-ChildItem $destDir -Filter 'local_*.json').Count)"
.Directory.Name -notlike $OBSERVER_PATTERN }

# do not touch the session that is running right now
$liveCli = Get-ChildItem $destDir -Filter 'local_*.json' | ForEach-Object {
    (Get-Content $_.FullName -Raw | ConvertFrom-Json).cliSessionId
}

$plan = New-Object System.Collections.ArrayList
foreach ($f in $files) {
    $cli = [System.IO.Path]::GetFileNameWithoutExtension($f.Name)
    if ($liveCli -contains $cli) { continue }

    $m = Get-SessionMeta $f.FullName
    if (-not $m.title -or -not $m.cwd) { continue }   # no real user prompt -> not a chat

    $cwd = $m.cwd
    if (-not (Test-Path $cwd)) {
        # deleted worktree: fall back to the nearest existing ancestor
        $p = $cwd
        while ($p -and -not (Test-Path $p)) { $p = Split-Path $p -Parent }
        if (-not $p) { continue }
        $cwd = $p
    }

    $created = if ($m.firstTs) { [DateTimeOffset]([datetime]$m.firstTs).ToUniversalTime() } else { [DateTimeOffset]$f.CreationTimeUtc }
    $last    = [DateTimeOffset]$f.LastWriteTimeUtc

    $model = $m.model
    if (-not $model) { $model = 'claude-opus-5' }

    [void]$plan.Add([pscustomobject]@{
        file  = "local_$cli.json"
        json  = [ordered]@{
            sessionId                = "local_$cli"
            cliSessionId             = $cli
            cwd                      = $cwd
            originCwd                = $cwd
            lastFocusedAt            = $last.ToUnixTimeMilliseconds()
            createdAt                = $created.ToUnixTimeMilliseconds()
            lastActivityAt           = $last.ToUnixTimeMilliseconds()
            model                    = $model
            effort                   = 'high'
            isArchived               = $false
            title                    = $m.title
            titleSource              = 'auto'
            permissionMode           = 'auto'
            remoteMcpServersConfig   = @()
            chromePermissionMode     = 'skip_all_permission_checks'
            alwaysAllowedReasons     = @()
            sessionPermissionUpdates = @()
            classifierSummaryEnabled = $true
            reportFindingsCard       = $true
            spawnSeed                = @{}
        }
        when  = $last
        title = $m.title
    })
}

$plan = $plan | Sort-Object when -Descending
Write-Output "sessions to restore: $($plan.Count)`n"
$plan | ForEach-Object { "{0}  {1,-22} {2}" -f $_.when.ToLocalTime().ToString('MM/dd HH:mm'), (Split-Path $_.json.cwd -Leaf), $_.title }

if (-not $Apply) { Write-Output "`n[DRY RUN] re-run with -Apply to write the files."; return }

$w = 0
foreach ($p in $plan) {
    $dest = Join-Path $destDir $p.file
    ($p.json | ConvertTo-Json -Depth 5 -Compress) | Set-Content $dest -Encoding UTF8 -NoNewline
    $w++
}
Write-Output "`nWROTE $w files into $destDir"
Write-Output "total local_*.json now: $((Get-ChildItem $destDir -Filter 'local_*.json').Count)"
