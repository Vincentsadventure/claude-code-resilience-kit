# Claude Code Resilience Kit

An AI assistant that sits in your daily pipeline is infrastructure, whether you planned for that or not.

![incident comic](assets/claude-incident-comic-en.png)

I built this after a morning where Claude Desktop wouldn't launch, the CLI blocked every prompt I typed, and the reinstall that fixed both also deleted my conversation index. The kit is the setup I now run so that none of this can happen twice:

- **Fail-open guard**: the claude-mem plugin's synchronous hooks exit with code 2 when the plugin is broken, which Claude Code interprets as "block this operation". The guard patches them so a broken memory plugin degrades to no memory instead of no tool.
- **End-to-end canary**: every 4 hours a real `claude -p ping` runs through the full chain (CLI, hooks, auth, API). If it fails, the canary runs the guard and retries before alerting. Only an unrecoverable failure produces a Windows toast and a `CLAUDE-ALERT.txt` on the desktop.
- **Daily backup**: transcripts, memory DB, skills and settings mirrored to OneDrive. Credential files are always excluded.
- **Index restore**: two ways to get the Desktop conversation list back after a reinstall.

中文版說明：[README.zh-TW.md](README.zh-TW.md). The first-hand incident docs in `docs/` are in Traditional Chinese; the scripts work regardless of language and every command you need is shown below.

---

## What happened

One morning Claude Desktop refused to launch. Falling back to the CLI, every prompt came back with:

```
UserPromptSubmit operation blocked by hook:
claude-mem worker unreachable for 44 consecutive hooks.
```

Three separate failures had stacked:

1. **A zombie socket.** The memory plugin's worker process died, but a `chroma-mcp.exe` child it had spawned inherited the listening socket. Port 37777 stayed in `LISTENING` while refusing connections, so every new worker saw "port already in use" and gave up.
2. **Fail-closed hooks.** The plugin's synchronous hooks exit 2 on failure, and the failure counter lives on disk. While the worker is down the counter never resets, so every prompt is blocked indefinitely.
3. **The reinstall tax.** Reinstalling Desktop fixed the app and wiped the sidebar conversation index, because the index and the transcripts are stored separately.

Decompiling `worker-service.cjs` showed the hook has two distinct blocking paths, which matters for the fix:

| Path | Trigger | Behavior |
|---|---|---|
| A | Worker unreachable, failures reach a threshold (default 3) | Counter persists on disk, so the lockout is permanent until the worker recovers |
| B | Any non-network exception (update bug, DB corruption, auth 4xx) | Blocks on the first occurrence and ignores the threshold entirely |

Raising the threshold only helps with path A. That is why the guard patches the hooks themselves.

Full story: [docs/INCIDENT-worker-blocked-2026-08-12.md](docs/INCIDENT-worker-blocked-2026-08-12.md) ·
Full solution: [docs/SOLUTION-desktop-resilience-2026-08-12.md](docs/SOLUTION-desktop-resilience-2026-08-12.md) (both in Traditional Chinese)

## How the pieces fit

```
┌──────────────────────────────────────────────────────────────┐
│  ClaudeMem-Guard (hourly)              Guard-ClaudeMem.ps1   │
│  L1 raise fail threshold (path A)                            │
│  L2 patch hooks to fail-open (paths A+B)                     │
│  L3 reset the on-disk failure counter                        │
│  L4 kill zombie process tree + restart worker                │
│  L5 back up the sidebar conversation index                   │
│  L6 scan for sync hooks from other plugins (report-only)     │
├──────────────────────────────────────────────────────────────┤
│  ClaudeCode-Canary (every 4 hours)   Canary-ClaudeCode.ps1   │
│  claude -p ping through the full chain. On failure: run      │
│  Guard, retry. Still failing: Windows toast +                │
│  CLAUDE-ALERT.txt on the desktop, auto-removed on recovery   │
├──────────────────────────────────────────────────────────────┤
│  ClaudeCode-Backup (daily)          Backup-ClaudeAssets.ps1  │
│  transcripts / memory DB / skills / settings mirrored to     │
│  OneDrive. Credentials never leave the machine               │
└──────────────────────────────────────────────────────────────┘
```

## Install

You need Windows 10/11, PowerShell 5.1+, the [Claude Code](https://claude.com/claude-code) CLI, and optionally the [claude-mem](https://github.com/thedotmack/claude-mem) plugin.

```powershell
git clone https://github.com/Vincentsadventure/claude-code-resilience-kit.git
cd claude-code-resilience-kit
powershell -ExecutionPolicy Bypass -File .\Install-Tasks.ps1
```

The installer copies the scripts into `%USERPROFILE%\.claude-mem\` and `%USERPROFILE%\.claude\scripts\`, registers the three scheduled tasks (Guard hourly, Canary every 4 hours, Backup daily at 12:30), and runs Guard once so you are protected immediately.

To check the state of everything without changing anything:

```powershell
powershell -File "$env:USERPROFILE\.claude-mem\Guard-ClaudeMem.ps1" -Verify
```

## Restoring the conversation list after a reinstall

```powershell
# Preferred: byte-exact restore from the hourly backup, titles included.
# Run with Desktop closed.
powershell -File "$env:USERPROFILE\.claude\scripts\restore-desktop-index-from-backup.ps1"

# Fallback when no backup survived: rebuild the index from transcripts
powershell -File "$env:USERPROFILE\.claude\scripts\restore-desktop-sessions.ps1" -Apply
```

Note that Desktop curates its own index while running: it keeps roughly three weeks of sessions and regenerates titles. That is normal. Your conversation content always lives in `~/.claude/projects/` and survives any reinstall.

## Verified environment

| Component | Versions |
|---|---|
| Claude Code CLI | 2.1.221–2.1.228 |
| Claude Desktop (Windows) | 1.25927.0–1.28929.0 |
| claude-mem | 13.12.0–13.15.0 |
| PowerShell | 5.1 (scheduled tasks) + 7.x (interactive) |

## Limitations

- After a plugin update there is a gap of up to one hour before the hook patch is reapplied (the watchdog cycle). The threshold setting is unaffected by updates.
- Sync hooks from other plugins are reported but never auto-patched. Someone else's blocking hook may be blocking on purpose.
- Anthropic service outages, account problems, and bugs in the Desktop updater itself are beyond what local tooling can protect against.
- The scripts assume default install paths. For custom setups, adjust the variables at the top of each script.

## License

MIT
