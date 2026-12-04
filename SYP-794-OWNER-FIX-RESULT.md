# SYP-794 Windows 私鑰 owner 修正

基準為 `main` 的 `e325db85`。Windows 私鑰建立先套用受保護 DACL，再從保留的 `CreateNew` lease 重開同一檔案。只有 owner 與目前使用者不同時才要求 `WRITE_OWNER`。重開後驗證磁碟區、檔案識別碼、單一連結與檔案屬性，再透過 handle 設定 owner。寫入前後沿用原有的 `Assert-TrustAnchorPrivatePermissions`。

ConPTY 現在以繼承的 token 直接啟動 worker。新增測試以正式金鑰工具驗證建立成功與私鑰 owner、記錄 worker 的 `TokenOwner == TokenUser`、拒絕刪除 owner 設定的 mutation，並檢查 `scripts/ci/` 的 token owner 改寫已移除。CI 工作紀錄只轉印 shard 的 owner 相同比對布林值。值為 `True` 時，工作紀錄會警示未涵蓋 owner 重設。

## 驗證

- Windows 非提權 PowerShell 7.6.10 成功編譯產品 C# 與更新後的 ConPTY bridge，終端前置檢查回傳 `CI_TERMINAL_READY`。
- 從實際 `Open-PlatformFile -Access ReadWrite -CreateMode CreateNew` 的保留 handle，在套用受保護 DACL 後，以 `READ_CONTROL | WRITE_OWNER | FILE_READ_ATTRIBUTES`、分享模式 `7`、旗標 `0` 呼叫 `ReOpenFile` 成功。探測使用空的暫存檔，並直接包裝暫存父目錄以單獨檢驗檔案 lease。完整父目錄 guard 在本機另有執行限制。
- `trust-anchor-tools.Tests.ps1` 使用 PowerShell 7.6.10、Pester 4.10.1 與 Windows ConPTY，**註冊 76 項，47 項通過、29 項失敗、0 項跳過**。本機 Pester 執行器只停用 registry fixture 的建立和清理，保留磁碟 TestDrive。28 個既有失敗與 PR #216 的本機紀錄逐項相同。唯一新增失敗是新測試 `InterT86`，正式 CLI 在本機回傳錯誤，未能檢查建立後的私鑰 owner。
- 產品 token golden、保留 handle 語意、PowerShell AST、Roslyn 語意與測試 harness 的靜態清單均通過。刪除 `EnsureCurrentUserOwner` 的 mutation、worker owner 布林值測試、CI transport 禁用舊 token 改寫的靜態測試都通過。產生函式重算產品模組為 4,132 個 token，transport 與 harness 操作清單為 1,902 筆記錄及 3,597 個操作，清理清單為 60 筆。
- 提權終端機 **未執行，需總控／使用者在提權終端機跑**。本機 `TokenOwner == TokenUser` 為 `True`，尚無 `False` 時正式 CLI 完成 owner 重設的證據。
- `skill-repository-workflows.Tests.ps1` 共 79 項，78 項通過、1 項失敗。`InterT20` 成功執行 workflow 片段後，在比對 evidence 路徑時遇到本機暫存目錄的 Windows 短路徑與完整名稱差異。
- `git diff --check` 通過。基準與目前工作樹中的 `Assert-TrustAnchorPrivatePermissions` 內容逐字相同。
- 授權清單已加入結果文件的 `Apache-2.0` 記錄。Pester 授權測試 4 項通過、1 項失敗，失敗項直接比對 `git ls-files`，而新文件尚未追蹤。以追蹤清單加上這份實際存在的新文件進行唯讀比對，與 `licensing-scope.json` 的路徑集合完全相符。

## InterT26 隔離診斷

使用相同的 ConPTY worker 執行 `InterT26` 的私鑰與公鑰同路徑情境，分別代入基準與修正版的臨時模組副本。在私鑰 DACL 套用前後及修正版 owner 設定後加入取樣。

| 版本 | `TokenOwnerMatchesUser` | `HadErrors` | `PrivateFileExists` | ACL 樣本數 |
| --- | --- | --- | --- | --- |
| 基準 | `True` | `True` | `False` | 0 |
| 修正後 | `True` | `True` | `False` | 0 |

兩次執行都未到達取樣點，無從取得 `OwnerMatchesUser`、`DaclProtected`、`HasInheritedAllow` 或非預期 allow ACE 數量。

完整測試中的原版 `InterT26` 也在建立私鑰之前被父路徑檢查攔下，訊息為 `The target parent must not traverse a symlink, junction, or reparse point.`。正式 shard transport 的 `InterT35` 另回報 `directory-lease` capability 不可用。

## 候選根因與實測差異

1. 基準原始碼的 DACL 設定保留 owner，而私鑰驗證要求 owner 等於目前使用者。先前兩份 CI 日誌都記錄 `InterT26` 的 ACL 拒絕，並各有 72 項註冊、64 項通過與 8 項失敗。這些日誌未記錄 token owner 或 ACL 個別判斷值，無法由既有 CI 證據判定當時究竟是哪個 ACL 條件觸發。
2. PR #216 確實只在建立私鑰的測試 worker 改寫 token 預設 owner。非提權主機的 token owner 已等於使用者，當地程序無法重現提權 token 的差異。
3. ConPTY 探測失敗會減少註冊項數。基準有 72 項互動模式測試、31 項無 ConPTY 模式測試，新增四項後分別是 76 項與 33 項。基準已有 `SYP_CI_REQUIRE_CONPTY=1` 時探測失敗就讓 shard 失敗的檢查。基準的本機 31 項結果可證明少註冊的機制，單憑重跑的綠燈無法確認該次遠端的註冊數。
4. 本機的父路徑與正規化後的磁碟路徑不同。分別以原始、正規化路徑開啟暫存父目錄的完整 guard，兩者都回傳 Windows 錯誤 5，訊息為 `Unable to guard an installer mutation directory.`。這個拒絕發生於建立檔案之前。

## 變更檔案

- `.github/workflows/standards-conformance.yml`
- `scripts/ci/ConPtyBridge.cs`
- `scripts/ci/Invoke-RunnerTerminal.ps1`
- `scripts/trust-anchor/TrustAnchorPrivateKey.psm1`
- `scripts/trust-anchor/README.md`
- `tests/trust-anchor-tools.Tests.ps1`
- `SYP-794-CI216-RESULT.md`
- `SYP-794-OWNER-FIX-RESULT.md`
- `licensing-scope.json`

**未提交**。

## PR #218 自動變數名稱回歸修正

`UnitT88_runner_transport_has_no_token_owner_override` 原先把搜尋結果存入 `$matches`。PowerShell 變數名稱不分大小寫，會寫入自動變數 `$Matches`；已改為 `$overrideHits`，搜尋條件與零命中斷言維持不變。依 `tests/automatic-variable-names.Tests.ps1` 的自動變數受檢清單檢視 PR 新增的 PowerShell 程式碼，這是唯一命中項，沒有其他自動變數寫入需要改名。

驗證：PowerShell 7.6.10、Pester 6.2.0；執行前設定 `POWERSHELL_TELEMETRY_OPTOUT=1` 與 `DOTNET_CLI_TELEMETRY_OPTOUT=1`。因本機限制拒絕建立 Pester 的 Registry fixture，重跑時停用與此套件無關的 `TestRegistry` fixture。`tests/automatic-variable-names.Tests.ps1` 共 18 項通過、0 項失敗、0 項跳過；全庫 AST 檢查 `UnitT30` 通過。
