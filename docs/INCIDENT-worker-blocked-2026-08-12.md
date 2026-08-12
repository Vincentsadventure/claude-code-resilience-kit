# 事件記錄：claude-mem worker 假死導致 Claude 所有 prompt 被擋

- **日期**：2026-08-12
- **影響**：Claude Code / Desktop 每次送出 prompt 都被擋，無法對話
- **元件**：`claude-mem@thedotmack` 記憶體外掛的 worker 服務
- **狀態**：✅ 已修復並驗證

---

## 1. 問題現象

送出任何 prompt 時，畫面出現：

```
UserPromptSubmit operation blocked by hook:
[export PATH=... node "$_P/scripts/bun-runner.js" "$_P/scripts/worker-service.cjs"
 hook claude-code session-init]: claude-mem worker unreachable for 44 consecutive hooks.
```

- 每次 prompt，計數持續累加（43 → 44 …）。
- `Original prompt: 幫我修復claude desktop` —— 原始輸入被 hook 攔截、無法送達模型。

---

## 2. 根本原因（Root Cause）

claude-mem 的 `UserPromptSubmit` hook 會呼叫 worker 服務（`worker-service.cjs hook ... session-init`）。
該 worker 監聽 **`http://127.0.0.1:37777`**。

**殭屍 socket（zombie socket）**：
1. 記憶體 worker 進程（bun，當時 PID 36744）已經死亡。
2. 但它先前 spawn 的 **`chroma-mcp.exe`（向量資料庫，PID 13176）＋ 2 個 python 子進程** 仍存活，
   並**繼承了 worker 的監聽 socket handle**。
3. 因此 port 37777 一直停在 `LISTENING` 狀態、卻拒絕連線（health check 失敗）。
4. 新的 worker 每次啟動都看到 `Port already in use, refusing to start duplicate {port=37777}`
   → 永遠起不來 → hook 每次都失敗 → 擋掉所有 prompt。

**次要問題（干擾判斷但非主因）**：
- `~/.claude-mem/last-install-error.json` 殘留一則過時錯誤，抱怨 `uv` 未安裝；
  但 `uv` 其實早已透過 winget 安裝完成（`astral-sh.uv`），該訊息是舊的。

### 關鍵日誌
```
[SYSTEM] Port in use but worker not responding to health checks
[SYSTEM] Port already in use, refusing to start duplicate {port=37777}
[SYSTEM] Worker port did not open after lazy-spawn within the cold-boot wait (~15s)
```

### 診斷佐證
```
netstat -ano | findstr 37777
  TCP 127.0.0.1:37777  LISTENING  36744   ← 但 PID 36744 已不存在（tasklist 查無）
```
真正持有 socket 的是 `chroma-mcp.exe`(13176) 及其 python 子進程(3432 / 15908)。

---

## 3. 解決方法（本次採取的步驟）

1. **找出並終止持有殭屍 socket 的進程樹**（chroma-mcp + python 子進程）：
   ```powershell
   Stop-Process -Id 15908 -Force   # python (孫)
   Stop-Process -Id 3432  -Force   # python (子)
   Stop-Process -Id 13176 -Force   # chroma-mcp.exe → port 37777 釋放
   ```
2. **清掉過時的安裝錯誤檔**：
   ```powershell
   Rename-Item "$HOME\.claude-mem\last-install-error.json" "last-install-error.json.bak"
   ```
3. **乾淨重啟 worker** → 回報 `status: ready`。
4. **驗證**：
   - `http://127.0.0.1:37777/health` → **HTTP 200 `{"status":"ok"}`**
   - 重跑當初失敗的 `session-init` hook → 回 `{}`、exit code **0**，不再阻擋。

> 事後並依需求「全部重裝」：Claude Code CLI（`claude install latest`）、
> Claude Desktop（`winget install Anthropic.Claude`）、
> claude-mem（`npx claude-mem install`）。

---

## 4. 日後預防與快速應對

### 預防
- **正常關閉 Claude**，不要直接砍視窗 / 直接關機（多數殘留來自強制關閉）。
- 重裝後的 `supervisor.json` 現在會同時追蹤 `worker` 與 `chroma-mcp` 的 PID，關閉時較能一起收乾淨。

### 出問題時的內建指令（最快）
```powershell
npx claude-mem status     # 查 worker 狀態
npx claude-mem restart    # 重啟 worker（一般狀況這樣就好）
npx claude-mem doctor     # 診斷 bun / uv / worker 健康
npx claude-mem repair     # runtime 壞掉才用（重跑 bun / uv 安裝）
```

### 遇到「殭屍 socket」（restart 也救不回）→ 一鍵修復腳本
```powershell
pwsh -File "$HOME\.claude-mem\Fix-ClaudeMemWorker.ps1"
```
流程：檢查健康 → 若壞掉就終止占用 port 37777 的**整個進程樹（worker + chroma + python）** → 重啟 → 再驗證。
worker 健康時會直接跳過。

### 如何判斷是不是又中了
畫面出現 `worker unreachable for N consecutive hooks` → 就是本問題，直接跑上面的修復腳本。

---

## 5. 相關程式與檔案路徑

| 用途 | 路徑 |
|------|------|
| **一鍵修復腳本（本次新增）** | `%USERPROFILE%\.claude-mem\Fix-ClaudeMemWorker.ps1` |
| 本事件記錄（本檔） | `%USERPROFILE%\.claude-mem\INCIDENT-worker-blocked-2026-08-12.md` |
| Worker 主程式 | `%USERPROFILE%\.claude\plugins\cache\thedotmack\claude-mem\13.15.0\scripts\worker-service.cjs` |
| Chroma 向量 DB（子進程來源） | `chroma-mcp.exe`（uv cache 內，由 worker spawn） |
| Hook 定義（觸發點） | `%USERPROFILE%\.claude\plugins\marketplaces\thedotmack\plugin\hooks\hooks.json` |
| 外掛啟用設定 | `%USERPROFILE%\.claude\settings.json`（`enabledPlugins: claude-mem@thedotmack`） |
| Runtime 設定 | `%USERPROFILE%\.claude-mem\settings.json`（`CLAUDE_MEM_RUNTIME: worker`） |
| 進程監督表 | `%USERPROFILE%\.claude-mem\supervisor.json` |
| 每日日誌 | `%USERPROFILE%\.claude-mem\logs\claude-mem-YYYY-MM-DD.log` |
| 記憶體資料庫 | `%USERPROFILE%\.claude-mem\claude-mem.db` |
| Claude Code CLI | `%USERPROFILE%\.local\bin\claude.exe`（v2.1.228） |
| 監聽埠 | `http://127.0.0.1:37777`（`/health` 可檢查） |

---

## 6. 版本資訊（修復後）

- Claude Code CLI：**2.1.228**
- Claude Desktop：**1.25927.0**
- claude-mem：**13.15.0**
- Runtime：Bun **1.3.14**、uv **0.11.26**
