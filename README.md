# Claude Code Resilience Kit

**When your AI coding assistant becomes mission-critical infrastructure, treat it like infrastructure.**

![incident comic](assets/claude-incident-comic.png)

A battle-tested toolkit born from a real incident (2026-08-12): a memory-plugin failure silently **blocked every prompt** in Claude Code / Claude Desktop, and the "fix" (reinstall) wiped the desktop conversation index. This kit makes sure neither can happen again.

- 🛡️ **Fail-open guard** — the claude-mem plugin's synchronous hooks can `exit 2` and block all your prompts; this patches them to fail open (memory degrades gracefully instead of taking you down)
- 🐤 **End-to-end canary** — every 4 hours, a real `claude -p ping` walks the whole chain (CLI → hooks → auth → API); failures trigger auto-repair, then a Windows toast + desktop alert file
- 💾 **Daily asset backup** — transcripts, memory DB, skills, and settings mirrored to OneDrive (credentials always excluded)
- 🗂️ **Sidebar index restore** — two ways to get your Desktop conversation list back after a reinstall

Docs are in Traditional Chinese (the incident happened in Chinese); the scripts' logic is language-neutral.

---

## 事件是什麼？

某天早上，Claude Code 的每一個 prompt 都被擋下：

```
UserPromptSubmit operation blocked by hook:
claude-mem worker unreachable for 44 consecutive hooks.
```

追根究柢是三個故障疊在一起：

1. **殭屍 socket**：記憶外掛的 worker 死了，但它 spawn 的 `chroma-mcp.exe` 繼承了監聽 socket，把 port 37777 卡死 → 新 worker 永遠起不來
2. **fail-closed 的 hook 設計**：外掛的同步 hook 失敗時 `exit 2`，Claude Code 把它解讀為「阻擋操作」→ 磁碟上的失敗計數器永不歸零 → 無限期封鎖所有 prompt
3. **重裝的代價**：重裝 Desktop 修好了 app，卻清掉側欄對話索引（索引與 transcripts 是分開存放的）

反編譯 `worker-service.cjs` 後發現 hook 其實有**兩條**阻擋路徑：

| 路徑 | 觸發 | 特性 |
|---|---|---|
| A | worker 連不上，累積達門檻（預設 3 次） | 計數器存磁碟，worker 不恢復就**永久封鎖** |
| B | 任何非網路類例外（更新 bug、DB 損壞、auth 4xx） | **第一次就擋**，完全不受門檻控制 |

只調高門檻擋不住路徑 B——所以需要 hook 層級的 fail-open 修補。

完整故事：[docs/INCIDENT-worker-blocked-2026-08-12.md](docs/INCIDENT-worker-blocked-2026-08-12.md) ·
完整方案：[docs/SOLUTION-desktop-resilience-2026-08-12.md](docs/SOLUTION-desktop-resilience-2026-08-12.md)

## 架構：防護 → 偵測 → 修復 → 備份 → 還原

```
┌─────────────────────────────────────────────────────────┐
│  ClaudeMem-Guard（每小時）        Guard-ClaudeMem.ps1    │
│  L1 門檻拉高（封路徑A）  L2 hook fail-open（封A+B）      │
│  L3 計數器歸零           L4 殭屍進程樹清理+worker重啟    │
│  L5 側欄索引備份         L6 掃描其他外掛的同步 hook      │
├─────────────────────────────────────────────────────────┤
│  ClaudeCode-Canary（每4小時）     Canary-ClaudeCode.ps1  │
│  claude -p ping 實測整條鏈 → 失敗自動跑 Guard → 重試     │
│  → 仍失敗：Windows 通知 + 桌面 CLAUDE-ALERT.txt          │
├─────────────────────────────────────────────────────────┤
│  ClaudeCode-Backup（每日）        Backup-ClaudeAssets.ps1│
│  transcripts / 記憶DB / skills / 設定 → OneDrive 鏡像    │
│  憑證一律排除                                            │
└─────────────────────────────────────────────────────────┘
```

## 安裝

前置：Windows 10/11、PowerShell 5.1+、[Claude Code](https://claude.com/claude-code) CLI、（選用）[claude-mem](https://github.com/thedotmack/claude-mem) 外掛

```powershell
git clone https://github.com/Vincentsadventure/claude-code-resilience-kit.git
cd claude-code-resilience-kit
powershell -ExecutionPolicy Bypass -File .\Install-Tasks.ps1
```

`Install-Tasks.ps1` 會：
1. 複製腳本到 `%USERPROFILE%\.claude-mem\` 與 `%USERPROFILE%\.claude\scripts\`
2. 註冊三個 Windows 排程任務（Guard 每小時、Canary 每 4 小時、Backup 每日 12:30）
3. 立即跑一次 Guard 完成初始防護

隨時體檢（只檢查、不修改）：

```powershell
powershell -File "$env:USERPROFILE\.claude-mem\Guard-ClaudeMem.ps1" -Verify
```

## 重裝 Desktop 後還原對話列表

```powershell
# 首選：從 L5 備份 byte-exact 還原（含標題），Desktop 關閉時執行
powershell -File "$env:USERPROFILE\.claude\scripts\restore-desktop-index-from-backup.ps1"

# 保底：備份全滅時，從 transcripts 重建索引
powershell -File "$env:USERPROFILE\.claude\scripts\restore-desktop-sessions.ps1" -Apply
```

> Desktop 會自行整理索引（保留約 3 週、重新產生標題）— 這是正常行為。
> 對話「內容」永遠在 `~/.claude/projects/`，不會因重裝消失。

## 已驗證環境

| 元件 | 版本 |
|---|---|
| Claude Code CLI | 2.1.221–2.1.228 |
| Claude Desktop (Windows) | 1.25927.0–1.28929.0 |
| claude-mem | 13.12.0–13.15.0 |
| PowerShell | 5.1（排程）+ 7.x（互動） |

## 誠實的邊界

- L2 修補在外掛更新後有最長 1 小時的空窗（watchdog 週期）；L1 不受更新影響
- 其他外掛的同步 hook 只「回報」不自動修補——別人的阻擋可能是刻意設計（L6）
- Anthropic 服務中斷、帳號問題、Desktop 更新器本身的 bug，本地防護到不了
- 腳本假設預設安裝路徑；客製環境請調整各腳本開頭的變數

## License

MIT
