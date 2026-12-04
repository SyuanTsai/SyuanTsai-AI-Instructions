# SYP-794 PR #216 CI 修正（第 2 次嘗試）

## 後續產品修正

本文件記錄 PR #216 合併時的狀態。後續 SYP-794 修正移除了 ConPTY worker 的 token owner 調整。Windows 私鑰建立流程在套用受保護 DACL 後，以從原始檔案 handle 重開的 handle 設定目前使用者為 owner，並於寫入前沿用嚴格的 owner 與 DACL 驗證。

Windows trust-anchor shard 記錄 `TokenOwner == TokenUser`，兩者相同時會明確警示本次未涵蓋 owner 重設。新增四項測試後，具備 ConPTY 的 Windows 預期註冊 76 項，較本文件的基準 72 項多四項。缺少 ConPTY 時只會註冊 33 項，啟用 `SYP_CI_REQUIRE_CONPTY=1` 的 shard 會因此失敗。後續本機證據及提權驗證狀態見 [SYP-794-OWNER-FIX-RESULT.md](SYP-794-OWNER-FIX-RESULT.md)。

## A. 授權範圍

`tests/licensing-scope.Tests.ps1` 以 `git ls-files` 比對 `licensing-scope.json`。每個追蹤檔需要一筆大小寫完全相符的記錄，分類須符合測試內的排除清單。`c57f7e0` 只缺 `SYP-794-CI216-RESULT.md`。此次 PR 的 runner action、九個 `scripts/ci/` 檔案、`KNOWN-LIMITATIONS.md` 與 `SYP-794-RESULT.md` 已列入 `Apache-2.0`。已依同類結果文件的分類補上缺漏的 `Apache-2.0` 記錄。

本機以 PowerShell 7.6.10 和 Pester 4.10.1 跑完整測試檔，修正前 4 通過、1 失敗、0 跳過，失敗訊息與 Linux shard 04 相同。修正後及本輪重跑皆為 **5 通過、0 失敗、0 跳過**。紀錄位於 `.tmp-test/ci216b/`，分別為 `licensing-before.log`、`licensing-after.log` 與 `licensing-review.log`。

## B. Windows shard 06 trust-anchor

### CI 退步與最可能的 ACL 條件

- 基準 `main` 的 Windows shard 06 成功，見 `.evidence/ci-logs/baseline-run-46639448967-jobs.json`。本機的基準 discovery 是 `InputRedirected=True`，註冊 31 項且全部通過。PR 用 `test-host` 啟用 Windows ConPTY 前置檢查，將 `SYP_CI_REQUIRE_CONPTY=1` 傳入 shard，並以新的 bridge 在 PowerShell 啟動前提供可用的主控台輸入。`.evidence/ci216/win06.log` 和 `.evidence/ci216b/win06.log` 都記錄了 72 項測試與完全相同的 8 項失敗，`InterT26` 的 ACL 訊息也相同。`InterT35` 及三個 `InterT82` 在 CI 通過。這些證據將退步定位到本 PR 新啟用的互動路徑，推翻第 1 次將失敗歸為 runner 偶發環境因素的結論。
- 新建私鑰時，`Open-PlatformFile` 透過 `CreateFileW` 使用 Windows 預設擁有者。接著 `Set-PlatformPermissions` 設定僅允許目前使用者的受保護 DACL，並核對正規化後的 DACL。此操作保留 owner。trust-anchor 另外從同一個檔案 handle 檢查 owner 是否為目前使用者、DACL 是否存在且受保護、是否有繼承的允許 ACE，以及允許 ACE 是否只包含目前使用者、SYSTEM 或 Administrators。`InterT26` 的錯誤發生在 DACL 回讀已成功之後。既有平台測試也明確涵蓋 Windows 提權程序以 Administrators 為 `TokenOwner` 的情境。Runner 若使用該預設擁有者，即使 DACL 完全符合政策，仍會在寫入私鑰前由同一個 trust-anchor 驗證拒絕。
- 安裝程式及檔案系統前置檢查未改寫 `TEMP`、`TMP`、`RUNNER_TEMP` 或 `USERPROFILE`。Windows `icacls` 只讀取探測檔的 DACL，ConPTY 以 `CreateProcessW` 在同一安全性內容啟動 worker。`main` 與 PR 都選用相同 SHA-256 固定的 x64 PowerShell 7.6.6 ZIP，PR 改用含隨機後綴的解壓目錄。這些差異不會替私鑰改變 owner。CI 沒有記錄各項 ACL 判斷的布林值，因此 hosted runner 的 `TokenOwner` 不相符仍是最可能原因，需依後述方式驗證。

### 修正

`scripts/ci/Invoke-RunnerTerminal.ps1` 增加 `-UseCurrentUserAsDefaultOwner`，由 trust-anchor 測試的 Windows `New-TrustAnchorKeyPair.ps1` 呼叫明確啟用。一般 `test-host` 終端前置檢查、trust-anchor 的互動能力探測，以及只讀取既有金鑰的 worker 沿用預設模式。bridge 原先在所有 worker 啟動前都檢查 token，若 owner 與 user 不同且調整權限遭拒，終端探測會在檢查 console 前中止。現在預設模式建立 ConPTY 後直接啟動 worker，完全略過 token 查詢和調整。

`scripts/ci/ConPtyBridge.cs` 只在收到明確選項時，以 `TOKEN_QUERY` 核對暫停中的 worker 的 `TokenOwner` 與 `TokenUser`。兩者不同時才另開僅有 `TOKEN_ADJUST_DEFAULT` 的 handle，將預設擁有者設為該 worker 自己的 `TokenUser`。查詢或必要調整失敗時，bridge 會終止尚未執行的 key-pair worker。

`tests/trust-anchor-tools.Tests.ps1` 將選項轉交給建立私鑰的 worker，並同步更新精確的操作清單常數。72 項測試透過原入口執行，保留正式的 ACL 驗證、精確比對及 mutation 測試。

## 本機驗證

- 以暫時 bridge 複本模擬 owner 不同且拒絕 `TOKEN_ADJUST_DEFAULT`。修正前，`Test-Terminal.ps1` 被擋在啟動前。修正後，同一個終端探測回傳 `CI_TERMINAL_READY`，全程無 token 存取。明確啟用 owner 調整的 worker 在 owner 相符時只查詢。在模擬 owner 不同且權限獲准的情境下，測試使用實際 handle 設定 owner，並確認新檔的 owner 等於目前使用者。在權限遭拒的情境下，bridge 在 worker 執行前中止。紀錄位於 `.tmp-test/ci216b/owner-opt-in-before.log` 和 `.tmp-test/ci216b/owner-opt-in-after.log`。本機 token 原已相符，hosted runner 的實際 group-to-user 變更仍待驗證。
- 本機檢查 trust-anchor 測試入口的實際參數轉送，確認只有 `New-TrustAnchorKeyPair.ps1` 及其測試複本啟用 owner 調整。互動能力探測、指紋讀取與公開金鑰轉換皆使用預設模式。
- 使用正式 Windows 檔案開啟、DACL 設定和 trust-anchor 驗證函式測試無敏感資料的暫存檔，確認設定 DACL 後 owner 保持不變、DACL 受保護且無繼承允許 ACE。僅在送入驗證函式的證據中把 owner 改成 Administrators，即可重現 CI 的拒絕訊息。紀錄位於 `.tmp-test/ci216b/acl-owner-opt-in.log`。
- 最終版 `trust-anchor-tools.Tests.ps1` 註冊 72 項，44 通過、28 失敗、0 跳過。28 項失敗與本機修正 owner 啟用範圍前的紀錄逐項相同。本機 `InterT26` 在建立私鑰前被父路徑的 reparse point 檢查拒絕，`InterT35` 因 `directory-lease` 不可用而失敗。CI 的 `InterT26` 已進入私鑰驗證，且 `InterT35` 通過。完整紀錄見 `.tmp-test/ci216b/trust-owner-final.log`，本機前次紀錄為 `.tmp-test/ci216b/trust-review.log`。
- `platform-runtime.Tests.ps1` 的 `Windows process token owner acceptance` 群組為 3 通過、0 失敗、0 跳過。`skill-repository-workflows.Tests.ps1` 為 79 通過、0 失敗、0 跳過。ConPTY 靜態清單的 1,886 筆記錄、3,575 個操作與 SHA-256 精確比對通過。`git diff --check` 通過。
- 本機 Pester 4.10.1 的 registry fixture 建立遭沙箱拒絕，本機執行器停用了 Pester 的 registry fixture 建立與清理。Pester 使用磁碟 TestDrive。trust-anchor 的暫存放在 Git 工作樹外的 Windows 暫存目錄下的 `.tmp-test/`，測試日誌放在工作樹內的 `.tmp-test/ci216b/`。

## 待 CI 驗證

- Linux shard 04、macOS shard 04、Windows shard 02 各驗證 licensing scope 5 項全綠。
- Windows `test-host` 終端前置檢查仍回傳 `CI_TERMINAL_READY`。
- Windows shard 06 確認註冊 72 項、全部通過。特別確認 `UnitT01`、`UnitT09`、`UnitT11`、`InterT19`、`InterT22`、`InterT26`、`InterT34`、`UnitT73`，以及 `InterT35` 和三個 `InterT82`。
- 第 1 次嘗試恢復的 Standards Conformance PowerShell 資產與雜湊配對已在 CI 通過。

### 僅供診斷分支的草案

若 Windows shard 06 仍失敗，在診斷分支僅跑 `InterT26` 的同一 ConPTY worker，分別用修正前與修正後的 bridge 啟動。依序記錄 `TEMP`／`TMP` 是否與 runner 的原值相同、`TokenOwner == TokenUser`、`TokenOwner` 是否為 Administrators，以及在 `Set-PlatformPermissions` 前後由現有 handle 讀出的 `OwnerMatchesUser`、`DaclPresent`、`DaclProtected`、`HasInheritedAllow` 和非預期的允許 ACE 數量。CI 日誌只輸出布林值、計數與錯誤 ID。

## 變更檔案與提交狀態

- `licensing-scope.json`
- `scripts/ci/ConPtyBridge.cs`
- `scripts/ci/Invoke-RunnerTerminal.ps1`
- `tests/trust-anchor-tools.Tests.ps1`
- `SYP-794-CI216-RESULT.md`

**未提交**。沙箱拒絕建立 `.git/index.lock`，五個檔案留在 `ci/runner-prereq` 工作樹。
