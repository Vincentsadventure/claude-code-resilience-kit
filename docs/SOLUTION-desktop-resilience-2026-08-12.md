# Claude Desktop 韌性方案：不再被外掛擋死、當掉可救、重裝不失憶

- **日期**：2026-08-12
- **狀態**：✅ 已全部部署並驗證
- **前情**：[INCIDENT-worker-blocked-2026-08-12.md](INCIDENT-worker-blocked-2026-08-12.md)

## 這次事件其實是「兩個」故障疊在一起

| # | 故障 | 表象 | 根因 |
|---|------|------|------|
| 1 | claude-mem hook 擋住所有 prompt | `worker unreachable for N consecutive hooks` | 外掛 hook 失敗時 exit 2，Claude Code 把 exit 2 解讀為「阻擋」 |
| 2 | Desktop 無法啟動 (0x80070020) | 開不起來，重開機也沒用 | Squirrel 更新器換檔時被殘留的 claude.exe 佔住（sharing violation），AppX 容器建不起來 |

事後重裝雖然解了 #2，卻把側欄對話索引清掉 → 衍生第三個問題（已於稍早還原）。

## 深入調查後的關鍵發現（比事件記錄更完整）

反編譯 `worker-service.cjs` 後確認 hook 有 **兩條阻擋路徑**：

- **路徑 A（門檻型）**：worker 連不上 → 磁碟計數器 `~/.claude-mem/state/hook-failures.json` 累加，
  達到 `CLAUDE_MEM_HOOK_FAIL_LOUD_THRESHOLD`（預設 **3**）→ exit 2 擋 prompt。
  計數器在磁碟上，worker 不好就**永遠不歸零** → 無限期封鎖。這就是 8/12 的事故。
- **路徑 B（例外型）**：任何「非網路類」例外（外掛更新帶 bug、DB 損壞、auth 4xx、輸入格式錯誤）
  → **不看門檻、第一次就 exit 2**。只調門檻擋不住這條。
  （實測證實：對 patched hook 注入 malformed JSON → 觸發 `Hook error:` 路徑 → exit 0 ✔）

只有 `UserPromptSubmit`、`SessionStart` 這三個**同步** hook 能擋；`PostToolUse`/`PreToolUse`/`Stop` 是 `async:true`，本來就不會擋。

## 部署的防護（五層，全部自動化）

**核心腳本：`~/.claude-mem/Guard-ClaudeMem.ps1`**（idempotent，可隨時重跑）

| 層 | 動作 | 封住什麼 |
|----|------|----------|
| L1 | `~/.claude-mem/settings.json` 門檻設為 999999999 | 路徑 A（外掛更新後依然有效，設定檔不會被更新覆蓋） |
| L2 | 三個同步 hook 命令尾端補 `; exit 0 # claude-mem-failopen` | 路徑 A + B（外掛更新會產生新 hooks.json → 靠排程一小時內自動補回） |
| L3 | 失敗計數器 >0 就歸零 | 立即解除殘留封鎖 |
| L4 | worker `/health` 不通 → 殺掉佔用 port 37777 的殭屍進程樹（worker+chroma+python）→ 重啟 → 驗證 | 殭屍 socket 自癒（8/12 的root cause） |
| L5 | 側欄索引備份到 `~/.claude/backups/desktop-session-index/`（10 份輪替，內容沒變不重複備） | 重裝 Desktop 不再失去對話列表 |

**排程：Windows 工作排程器 `ClaudeMem-Guard`**
- 觸發：每次登入 + 每小時整點
- 執行：`powershell.exe`（5.1，路徑固定，不依賴 Store 版 pwsh）
- 特意不用 Claude 自己的排程 — watchdog 必須在 Claude 完全壞掉時仍能運作
- 日誌：`~/.claude-mem/logs/guard.log`

### 驗證紀錄（2026-08-12）
- hooks.json 修補後 JSON 可解析、原命令前綴 byte-identical、只動 3 個同步 hook ✔
- Git Bash 實跑 patched `UserPromptSubmit` hook，強制觸發 `Hook error:`（路徑 B）→ **exit 0** ✔
- 排程任務實跑 → `LastTaskResult=0`，五層全數通過，L5 產出第一份備份（23 筆）✔
- worker 健康：HTTP 200 ✔

## 三個目標的對應

### 目標 1：更新時不要當掉
- **外掛更新**出 bug → L1+L2 保證 prompt 永遠不被擋，最壞只是記憶功能暫時降級；watchdog 一小時內把新版本 hooks.json 重新補上 fail-open。
- **Desktop 本體更新**卡住 (0x80070020) → 這是 Anthropic 更新器的行為，無法從外部根治；但下面的救援流程 + 索引備份把傷害降到「重裝也無感」。
- 預防習慣：關 Claude 用正常關閉，別在它更新中強制關機。

### 目標 2：當掉時 CLI 救得回來
依症狀三選一（都不需要 Desktop 能開）：

```powershell
# 症狀：prompt 被擋 / 記憶外掛怪怪的 → 全面體檢+修復（五層）
powershell -File "$HOME\.claude-mem\Guard-ClaudeMem.ps1"

# 症狀：Desktop 開不起來（0x80070020 / 卡 splash）→ 清殘留進程再開
Get-Process claude, Update -ErrorAction SilentlyContinue | Stop-Process -Force
Start-Process "$env:LOCALAPPDATA\AnthropicClaude\claude.exe"

# 症狀：還是開不起來 → 重裝（索引有備份，不會失憶）
winget install Anthropic.Claude
```

隨時想確認防護是否完好：
```powershell
powershell -File "$HOME\.claude-mem\Guard-ClaudeMem.ps1" -Verify
```

### 目標 3：重裝後對話索引必須保留
重裝完成後、**先不要開 Desktop**，跑：

```powershell
powershell -File "$HOME\.claude\scripts\restore-desktop-index-from-backup.ps1"
```

→ 從最新備份 byte-exact 還原（含 AI 標題），再啟動 Desktop 即可。
備份全滅時的保底（從 transcripts 重建索引，標題取第一句提問）：

```powershell
powershell -File "$HOME\.claude\scripts\restore-desktop-sessions.ps1" -Apply
```

> 註：Desktop 會自動整理索引 — 只保留約 3 週內的對話並重新產生標題，
> 太舊的會被回收。這是 app 的正常行為，不是備份/還原失敗。
> 對話「內容」永遠在 `~/.claude/projects/`，任何時候都能重建。

## 第二輪強化（2026-08-12 下午，補齊「保證運行」缺口）

### 偵測層：ClaudeCode-Canary（最重要的新增）
五層防護只擋已知故障；canary 抓**未知**故障（auth 過期、CLI 更新壞掉、新外掛阻擋、API 連不上），
確保 daily-data-check 等排程 pipeline 不會靜默失敗。
- 排程每 4 小時：`claude -p "ping" --model haiku` 實測完整鏈路（實測 19.4s 通過）
- 失敗 → 自動跑 Guard 修復 → 重試 → 仍失敗才告警：**Windows 通知 + 桌面 `CLAUDE-ALERT.txt`**
  （桌面在 OneDrive 同步範圍內，警示檔會同步到手機）
- 恢復後自動清除警示檔（已實測建立與清除兩條路徑）
- 腳本：`~/.claude-mem/Canary-ClaudeCode.ps1`，日誌：`~/.claude-mem/logs/canary.log`

### 資料備份層：ClaudeCode-Backup
每日 12:30 鏡像到 **公司 OneDrive\ClaudeBackup\**（真異地：磁碟壞/換機都救得回）：
- 全部對話原文（1017+ transcripts）、記憶資料庫、skills、plans、排程定義、設定檔、還原腳本
- **憑證一律排除**（`.credentials.json`、`*cred*.xml`）— 已抽查確認 0 外洩
- 歷史版本交給 OneDrive 版本控制；`README-RESTORE.txt` 含完整換機還原步驟
- 首次備份已完成：331MB、0 失敗

### 還原演練（已做）
從 L5 備份還原到沙盒 → 23/23 筆、SHA256 全數一致 ✔
真實演練（需關閉 Desktop）：關閉 → 跑 `restore-desktop-index-from-backup.ps1` → 重開，任何時候可做。

### L6：通用同步 hook 掃描
Guard 新增掃描：任何**已啟用外掛**或使用者 settings.json 出現「非 claude-mem 的同步 hook」
（= 未來可能擋 prompt 的新面孔）就回報。只警告、不自動修補——別的外掛的阻擋可能是刻意設計。

### 版本回滾（缺口 3，文件化）
- **CLI 更新壞掉**：`claude install latest` 重裝；或裝指定版本 `claude install 2.1.228`
- **Desktop 更新壞掉**：舊版還留在本機，可直接啟動：
  `%LOCALAPPDATA%\AnthropicClaude\app-1.25927.0\claude.exe`（更新器會保留前一版目錄）
- 判斷是哪邊壞：CLI 壞 → canary/終端機都失敗；只有 Desktop 壞 → 終端機 `claude` 正常

### 防護總覽（三個排程任務）
| 任務 | 頻率 | 職責 |
|------|------|------|
| `ClaudeMem-Guard` | 登入 + 每小時 | L1–L6：fail-open、自癒、索引備份、hook 掃描 |
| `ClaudeCode-Canary` | 每 4 小時 | 端到端偵測 + 自動修復 + 告警 |
| `ClaudeCode-Backup` | 每日 12:30 | 全資產異地備份到 OneDrive |

### 誠實的天花板
Anthropic 服務中斷、帳號問題、Desktop 更新器本身的 bug——本地防護到不了。
但做完異地備份後，最壞情況（整台機器壞掉）的恢復路徑是明確的：
新機器照 `OneDrive\ClaudeBackup\README-RESTORE.txt` 走，估 30 分鐘內重建完整環境。

## 檔案清單

| 檔案 | 用途 |
|------|------|
| `~/.claude-mem/Guard-ClaudeMem.ps1` | 六層防護主腳本（排程每小時跑，`-Verify` 隨時體檢） |
| `~/.claude-mem/Canary-ClaudeCode.ps1` | 端到端偵測 + 自動修復 + 告警（每 4 小時） |
| `~/.claude-mem/Backup-ClaudeAssets.ps1` | 全資產 OneDrive 異地備份（每日 12:30） |
| `~/.claude/scripts/restore-desktop-index-from-backup.ps1` | 重裝後還原側欄索引（首選；`-List` 看備份、`-DestOverride` 演練） |
| `~/.claude/scripts/restore-desktop-sessions.ps1` | 從 transcripts 重建索引（保底） |
| `~/.claude/backups/desktop-session-index/` | L5 索引備份（10 份輪替） |
| `OneDrive\ClaudeBackup\` | 異地備份 + 換機還原說明（README-RESTORE.txt） |
| `~/.claude-mem/logs/`（guard / canary / backup .log） | 三個排程的執行日誌 |
| 桌面 `CLAUDE-ALERT.txt` | 只在「自動修復也救不回」時出現，恢復後自動消失 |
| `~/.claude-mem/Fix-ClaudeMemWorker.ps1` | 舊版單點修復腳本（已被 Guard 取代，保留無妨） |

## 殘餘風險（誠實列出）

1. **外掛大改版**：若未來 claude-mem 改用不同的 hook 命令格式（不再是 `worker-service.cjs`），L2 的比對條件要跟著調；L1 門檻仍然有效。`-Verify` 會回報未修補的 hook。
2. **路徑 B 的 1 小時空窗**：外掛更新後到下一次 watchdog 執行之間，路徑 B 理論上可短暫復活。發生機率低（需要更新後立刻遇到非網路類例外），且一跑 Guard 就恢復。
3. **Desktop 本體更新器**：0x80070020 無法從外部根治，只能靠救援流程。若頻繁發生，值得回報 Anthropic。
