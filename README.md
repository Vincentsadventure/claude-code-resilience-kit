# Claude Code Resilience Kit

**When your AI coding assistant becomes mission-critical infrastructure, treat it like infrastructure.**

![incident comic](assets/claude-incident-comic-en.png)

A battle-tested toolkit born from a real incident (2026-08-12): a memory-plugin failure silently **blocked every prompt** in Claude Code / Claude Desktop, and the "fix" (reinstall) wiped the desktop conversation index. This kit makes sure neither can happen again.

- 🛡️ **Fail-open guard** — the claude-mem plugin's synchronous hooks can `exit 2` and block all your prompts; this patches them to fail open (memory degrades gracefully instead of taking you down)
- 🐤 **End-to-end canary** — every 4 hours, a real `claude -p ping` walks the whole chain (CLI → hooks → auth → API); failures trigger auto-repair first, then a Windows toast + desktop alert file
- 💾 **Daily asset backup** — transcripts, memory DB, skills, and settings mirrored to OneDrive (credentials always excluded)
- 🗂️ **Sidebar index restore** — two ways to get your Desktop conversation list back after a reinstall

中文版說明：[README.zh-TW.md](README.zh-TW.md) · The first-hand incident docs in `docs/` are in Traditional Chinese; the scripts' logic is language-neutral and all commands are shown below.

---

## What happened

One morning, Claude Desktop refused to launch. Falling back to the CLI, every prompt came back with:

```
UserPromptSubmit operation blocked by hook:
claude-mem worker unreachable for 44 consecutive hooks.
```

Three failures had stacked on top of each other:

1. **Zombie socket** — the memory plugin's worker process died, but the `chroma-mcp.exe` child it had spawned inherited the listening socket, wedging port 37777 in `LISTENING` while refusing connections. Every new worker saw "port already in use" and refused to start.
2. **Fail-closed hook design** — the plugin's synchronous hooks `exit 2` on failure, which Claude Code interprets as "block this operation". The failure counter lives **on disk**, so it never resets while the worker is down → every prompt is blocked indefinitely.
3. **The cost of reinstalling** — reinstalling Desktop fixed the app but wiped the sidebar conversation index (the index and the transcripts are stored separately).

Decompiling `worker-service.cjs` revealed the hook actually has **two** blocking paths:

| Path | Trigger | Behavior |
|---|---|---|
| A | Worker unreachable, cumulative failures reach threshold (default 3) | Counter persists on disk — **permanent lockout** until the worker recovers |
| B | Any non-network exception (update bug, DB corruption, auth 4xx) | **Blocks on the first occurrence**, completely ignores the threshold |

Raising the threshold alone cannot stop path B — hence the hook-level fail-open patch.

Full story: [docs/INCIDENT-worker-blocked-2026-08-12.md](docs/INCIDENT-worker-blocked-2026-08-12.md) ·
Full solution: [docs/SOLUTION-desktop-resilience-2026-08-12.md](docs/SOLUTION-desktop-resilience-2026-08-12.md) (both in Traditional Chinese)

## Architecture: protect → detect → repair → back up → restore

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
│  claude -p ping through the full chain → on failure, run     │
│  Guard and retry → still failing: Windows toast +            │
│  CLAUDE-ALERT.txt on the desktop (auto-removed on recovery)  │
├──────────────────────────────────────────────────────────────┤
│  ClaudeCode-Backup (daily)          Backup-ClaudeAssets.ps1  │
│  transcripts / memory DB / skills / settings → OneDrive      │
│  mirror; credentials are always excluded                     │
└──────────────────────────────────────────────────────────────┘
```

## Install

Prerequisites: Windows 10/11, PowerShell 5.1+, the [Claude Code](https://claude.com/claude-code) CLI, and (optionally) the [claude-mem](https://github.com/thedotmack/claude-mem) plugin.

```powershell
git clone https://github.com/Vincentsadventure/claude-code-resilience-kit.git
cd claude-code-resilience-kit
powershell -ExecutionPolicy Bypass -File .\Install-Tasks.ps1
```

`Install-Tasks.ps1` will:
1. Copy the scripts into `%USERPROFILE%\.claude-mem\` and `%USERPROFILE%\.claude\scripts\`
2. Register three Windows scheduled tasks (Guard hourly, Canary every 4 hours, Backup daily at 12:30)
3. Run Guard once immediately to apply the initial protection

Health check any time (read-only, changes nothing):

```powershell
powershell -File "$env:USERPROFILE\.claude-mem\Guard-ClaudeMem.ps1" -Verify
```

## Restoring the conversation list after a Desktop reinstall

```powershell
# Preferred: byte-exact restore from the L5 backup (titles included). Run with Desktop closed.
powershell -File "$env:USERPROFILE\.claude\scripts\restore-desktop-index-from-backup.ps1"

# Fallback: rebuild the index from transcripts when no backup survived
powershell -File "$env:USERPROFILE\.claude\scripts\restore-desktop-sessions.ps1" -Apply
```

> Desktop curates its index while running (keeps ~3 weeks, regenerates titles) — that's normal behavior.
> Your conversation **content** always lives in `~/.claude/projects/` and survives any reinstall.

## Verified environment

| Component | Versions |
|---|---|
| Claude Code CLI | 2.1.221–2.1.228 |
| Claude Desktop (Windows) | 1.25927.0–1.28929.0 |
| claude-mem | 13.12.0–13.15.0 |
| PowerShell | 5.1 (scheduled tasks) + 7.x (interactive) |

## Honest limits

- After a plugin update, the L2 patch has a gap of up to 1 hour (the watchdog cycle); L1 is unaffected by updates
- Sync hooks from *other* plugins are reported, never auto-patched — someone else's blocking may be by design (L6)
- Anthropic service outages, account issues, and bugs in the Desktop updater itself are beyond local protection
- Scripts assume default install paths; adjust the variables at the top of each script for custom setups

## License

MIT
