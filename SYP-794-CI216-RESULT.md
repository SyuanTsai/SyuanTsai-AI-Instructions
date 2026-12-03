# SYP-794 PR #216 CI 修正（第 1 次嘗試）

## PowerShell 安裝配對

PR `65fc948` 將 Standards Conformance 的 PowerShell 安裝移到共用 `runner-prerequisites` action 時，也移除了診斷矩陣內的 `asset` 和 `sha256`。`UnitT4_matches_the_standards_conformance_workflow_hashes` 從 workflow 讀取這些相鄰欄位，因此修正前找不到任何配對。

已恢復 Windows x64、Linux x64 和 macOS arm64 的 PowerShell 7.6.6 配對。三組檔名與 SHA-256 都和基準 `b462f146` 相同，也和共用安裝程式的雜湊相符。每列保留相鄰的 `platform`、`os` 和 `executable`，接著列出相鄰的 `asset` 和 `sha256`，符合兩個既有測試。Workflow 繼續使用共用 action，並在剖析 PowerShell 檔案前核對 action 回報的 SHA-256。

## Windows shard 06 的 trust-anchor 失敗

`.evidence/ci216/win06.log` 第 610–730 行記錄 64 項通過、8 項失敗。`UnitT01`、`UnitT09`、`UnitT11`、`InterT19`、`InterT22`、`InterT34` 和 `UnitT73` 在預期成功的私鑰建立路徑上取得 `HadErrors=True`。`InterT26` 則收到「The private-key handle owner or protected DACL is not sufficiently restrictive.」，因此未到達它要驗證的輸出碰撞和回滾路徑。

同一份日誌中，ConPTY 探測為 `InputRedirected=False`、`UserInteractive=True`，共註冊 72 項測試。`InterT35` 驗證正式 shard 的封閉 stdin 傳輸並通過，三個 `InterT82` 也通過。基準與 PR 的 trust-anchor 正式 CLI、權限檢查和底層 Windows 檔案介面相同。PR 的新 ConPTY 啟動方式使本機跑到基準因 stdin 重新導向而未註冊的案例。現有證據將 CI 的明確錯誤定位到私鑰 handle 的 owner／DACL 驗證，傾向 Windows runner 的權限環境因素。日誌缺少失敗條件的明細，七個 `HadErrors=True` 的錯誤 ID 也有待確認。Trust-anchor 程式和測試保留原樣，待 CI 重跑確認。

## 測試結果

- 離線驗證解析了修正後的 YAML，使用既有測試的正規表示式比對出基準 3 組、PR 原始版本 0 組、修正後 3 組，並核對共用 action 與 installer 的雜湊。
- 將未修改的 `UnitT4` 測試區塊放入本機 Pester 測試程序驗證。PR `65fc948` 為 0 通過、1 失敗，失敗點為 `$pairs.ContainsKey($asset.Name)`。修正後為 1 通過、0 失敗。
- `skill-repository-workflows.Tests.ps1` 在最終矩陣欄位順序下為 79 通過、0 失敗、0 跳過。`git diff --check` 通過。
- `setup-agent-environment.Tests.ps1` 整檔執行 85 項。最終修正版為 63 通過、22 失敗、0 跳過。基準 `b462f146` 是 62 通過、23 失敗、0 跳過。修正版的 22 個失敗案例都在基準失敗，包括出現 `Unable to guard an installer mutation directory` 的 `UnitT28` 和已知的 `InterT20`。因此整檔全綠的完成條件仍待 CI 驗證。完整摘要見 `.tmp-test/ci216-first/setup-final.log` 和 `setup-base-long.log`。
- 本機在 Windows 使用 PowerShell 7.6.10 與 Pester 4.10.1，以基準和 PR 的 Git archive 複本比較。原版 Pester 在建立測試登錄機碼時被拒絕存取。本機 harness 只停用 Pester 的測試登錄機碼建立與清理，測試使用磁碟 TestDrive。
- `trust-anchor-tools.Tests.ps1` 基準為 31 通過、0 失敗、0 跳過，ConPTY 探測回報 `InputRedirected=True`，因此基準沒有註冊 CI 失敗的互動案例。PR 回報 `InputRedirected=False`，共 44 通過、28 失敗、0 跳過。28 個失敗包含 CI 的 8 個測試名稱，另有 20 個本機失敗。完整摘要見 `.tmp-test/ci216-first/trust-base-long.log` 和 `trust-pr-long.log`。
- 本機 Git 工作樹內的暫存會被私鑰路徑防護拒絕，因此跨版本比較使用 Windows Temp 下、工作樹外的 `.tmp-test`。PR 的 `InterT35` 在本機回報 `directory-lease` capability 不可用，而 CI 的 `InterT35` 通過。本機 `InterT26` 抵達的是 `OpenDirectoryGuard` 錯誤，CI 則已進入私鑰 DACL 驗證。
- 額外執行普通 authority 六檔及 resolver、Windows plan、Unix scope 回歸，合計 488 通過、66 失敗、0 跳過。包含已知的本機 `InterT08`，以及本次最初調整欄位順序觸發的 `UnitT15`，後者已由最終 workflow 整檔重跑驗證通過。其餘失敗涵蓋暫存路徑、程序能力和 Git fixture，這次沒有逐項歸因。紀錄見 `.tmp-test/ci216-first/authority.log`。

## 待 CI 驗證

- Windows、Linux、macOS 重跑含 `setup-agent-environment.Tests.ps1` 的 shard，確認整檔通過，並確認 Standards Conformance 的共用前置 action 回報的雜湊與矩陣一致。
- Windows shard 06 重跑 `trust-anchor-tools.Tests.ps1`。若再次出現相同失敗，核對私鑰 handle 的 owner 是否符合目前身分、DACL 是否存在並受保護、是否有繼承或非預期的允許項。以布林結果和錯誤 ID 記錄，避免記錄身分識別資料。

## 變更檔案與提交狀態

- `.github/workflows/standards-conformance.yml`
- `KNOWN-LIMITATIONS.md`
- `SYP-794-CI216-RESULT.md`

**未提交**。沙箱拒絕建立 `.git/index.lock`，變更留在 `ci/runner-prereq` 工作樹。
