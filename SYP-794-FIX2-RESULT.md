# SYP-794 FIX2 下游 consumer gate 準備穩定性

## 第 12 次修正 · PR #217 合併後的 Linux 收據誤擋

Linux 在 root 退出後保留其程序身分，以便後續 census 找出同一程序群組的候選程序。保留的身分沒有 `State`，因此候選提名可帶有 `Observed.State = null`。準備收據 schema 現在接受該 `null` 或原有的非空字串。清理邏輯維持原樣。

- 逐欄核對 `CandidateEvents[]` 的 `Sequence`、`CensusGeneration`、`Stage` 與 `Result`，確認計數、階段及可為 `null` 的結果符合既有 schema。`Pid`、`StartIdentity`、`ParentPid`、`GroupId` 與事件本身的 `State` 來自 Linux stat。`AnchorPid` 可為非負整數或 `null`。
- `Observed` 可為 `null` 或固定欄位的物件。其 `Pid`、`StartIdentity`、`ParentPid` 與 `GroupId` 來自 Linux stat 或保留的 root 身分，僅 `State` 需要新增 `null`。事件和 `Observed` 均保留 `additionalProperties: false`。
- `StatClassification`、`StatErrno`、`PidfdOpenErrno` 與 `PidfdProbeErrno` 保留既有的分類值、非負 errno 與 `null`。`WaitBinding`、`WaitResult`、`WaitPid`、`WaitErrno`、`WaitSiCode` 與 `WaitStatus` 的既有值域涵蓋未執行等待及有等待結果的路徑。

### 本機離線驗證

- 修正前，合成正例重現 `/cleanup/UnixObservation/CandidateEvents/0/Observed/State` 遭拒。修正後，新增收據案例 7/7 通過，涵蓋 `null` 正例、兩層未知欄位、錯誤型別、事件本身的 `State = null` 與空字串。
- Pester 4.10.1 的 Unix 程序觀測回歸 72/72 通過。既有 21 項合成收據、gate descriptor schema 驗證及 `git diff --check` 均通過。
- Gate 與程序收據相關的 authority 契約測試通過 3/3，licensing scope 通過 5/5。本機 Pester 停用沙箱無法建立的 `TestRegistry`。

### 變更檔案

- `docs/standards/schemas/validation-security-gate-v1.schema.json`
- `tests/platform-runtime.Tests.ps1`
- `SYP-794-FIX2-RESULT.md`

### 已知限制

- 本機 WSL 回報 `Wsl/E_ACCESSDENIED`，Linux 實際程序清理仍待 Linux runner 驗證。
- Ordinary authority 的 `internal-source-continuation` 通過 25/25。後續 Standard 整檔在此輪中止前未產生摘要。另一次 workflow 與 licensing 執行合計 84/85 通過，唯一失敗是 workflow 子程序找不到 Pester 4.10.1。
- 沙箱拒絕建立 linked worktree 的 `index.lock`，因此變更保留在工作目錄。

## 第 11 次修正 · PR #217 Linux Core shard 02 收據 schema

`InterT20_preparation_preserves_streams_exit_and_ownership_receipt` 在準備階段驗證 `processOwnership` 時，拒絕了第 9、10 次修正新增的六個 `cleanup.UnixObservation` 欄位。

- 在 `preparationProcessOwnership` 補齊候選事件陣列、捨棄計數與四個等待欄位。陣列上限為 256，事件與巢狀程序身分各自列出固定欄位並拒絕未知欄位。事件種類、結果、stat 分類及 wait binding 採用 runtime 實際輸出值。等待結果限於 `null`、`-1`、`0`。
- 新欄位可省略，以保留舊版觀測收據的相容性。Windows Job 及 Unix 的隔離能力條件沿用原 schema。
- Core 與完整驗證的 `processOwnership` 是另一組一致的 schema，已接受包含新欄位的 `UnixObservation`。Shard runner 的 `executor-outcome.json` 讀取執行結果，`*.process.json` 讀取狀態與錯誤，兩者均未套用準備收據 schema。未找到須同步的 schema 副本或內容雜湊釘選，既有 `licensing-scope.json` 路徑與授權項目適用。

### 本機離線驗證

- `Test-Json` 修正前重現新版 Linux 與 macOS 收據遭拒。修正後 21 項合成案例均符合預期，涵蓋 Windows Job、舊版 Linux、空事件與 null 等待欄位、含候選事件與 `ECHILD` 的 Linux 收據，以及未知欄位、錯誤型別、非法等待結果、超出事件上限與隔離能力不符的負例。
- Windows 實際 Job 收據通過同一 schema。子程序使用 `Write-Output` 和 `Write-Error` 驗證 stdout、stderr 與退出碼 23。
- Core 與完整驗證 schema 均通過含候選事件的 Linux 合成收據。Gate descriptor 通過 schema 驗證，相關 Pester 契約與 validator 實體收據測試通過 3/3，licensing scope 通過 5/5，Unix Core aggregate 通過 18/18。

### 已知限制

- WSL 回報 `Wsl/E_ACCESSDENIED`。Linux Core shard 02 的實機驗證仍待 Linux CI。
- Windows 沙箱限制子程序呼叫 `[Console]`，既有 `InterT20` 在 stdout 斷言停止。同組的 `InterT10` 與 `InterT30` 通過。另以實際 Windows Job 收據完成 schema 驗證。
- Unix Core shard 測試通過 18/19。實體 executor 案例 `UnitT06` 在 Windows 沙箱的 `prepare-executor` 階段缺少 `owned-process` 能力。

### 變更檔案

- `docs/standards/schemas/validation-security-gate-v1.schema.json`
- `SYP-794-FIX2-RESULT.md`

## 第 10 次修正 · Linux 清理輪詢提前停止

- `OwnedProcessLease.Stop()` 檢查 Linux 候選回收清冊是否仍待確認。即使 `RemainingPids` 已空，`waitid(P_ALL)` 回傳 `(0,0)` 時仍繼續輪詢。在程序清理期限 `processUntil` 前取得 `ECHILD` 可解除待確認狀態。期限屆滿時若清冊仍待確認，收據維持 `CleanedUp=false` 與 `candidate-cleanup-census-pending`。期限後取得的 `ECHILD` 仍會寫入最後一次探測的診斷欄位。
- 在 `Stop()` 的停止條件檢查待確認狀態，讓收據在沒有觀測到剩餘程序時仍可回報空的 `RemainingPids`。`CleanedUp` 仍依第 9 次的清冊、歸屬、剩餘程序與 capture 條件判定。兩份原生來源變更對應的 runtime 清冊、四個入口的 manifest 信任錨點與 v3 bundle 範例已同步更新。
- pidfd 替身無法驗證探測與關閉的先後，詳見 [KNOWN-LIMITATIONS.md](KNOWN-LIMITATIONS.md)。

### 本機離線驗證

- 審查修正前，Pester 6.2.0 的 `UnitT267` 為 15/16。唯一失敗的新案例讓迴圈最後一次探測維持 `(0,0)`，再於期限後的最後一次探測回傳 `ECHILD`，重現 `CleanedUp=true` 的錯誤放行。修正後 `UnitT267` 與 `UnitT268` 共 17/17 通過。三次 `(0,0)` 後在期限內取得 `ECHILD` 時清理成功。持續 `(0,0)` 或只在期限後取得 `ECHILD` 時，收據保留清理失敗。
- Pester 4.10.1 的 Unix 程序觀測群組通過 72/72，含第 9 次既有 69 項與本次新增的三項期限案例。Windows 沙箱禁止建立測試登錄機碼，本機測試停用 Pester TestRegistry。第 10 次修正早期曾在並行執行時遇到既有 `UnitT285` 的 150 ms 清理預算逾時，該案例在當時重跑與本次審查修正後的 72 項驗證均通過。
- Runtime bundle 合約通過 280/280，Unix Core aggregate 通過 18/18，licensing scope 通過 5/5。Unix Core shard 通過 18/19，`UnitT06` 的實體 executor 在 Windows 沙箱於 `prepare-executor` 回報缺少 `owned-process` 能力，與第 9 次結果相同。
- 6 個 PowerShell 檔案語法、原生程式編譯及 source fingerprint、16 項 runtime 與 18 項 bundle 清冊雜湊、bundle 摘要、4 個 manifest 信任錨點及 `git diff --check` 均通過。
- Windows 離線驗證透過 syscall 替身模擬 Linux 清理時序。真實 Linux 核心的 pidfd、subreaper 與回收時序仍待 Linux runner 驗證。

### 變更檔案

**未提交。** Git 無法建立 `.git/worktrees/fix2/index.lock`，回報 `Permission denied`。以下 11 個檔案留在 `fix2` 工作樹，HEAD 為 `f1235674`。

- 清理輪詢與回歸測試為 `scripts/platform/OwnedProcess.cs`、`scripts/platform/UnixProcess.cs`、`tests/platform-runtime.Tests.ps1`。
- Runtime 清冊與 bundle 範例為 `scripts/platform-runtime.psd1`、`catalog/examples/runtime-bundle-v3.example.json`。
- Manifest 信任錨點為 `scripts/Invoke-PesterShardProcess.ps1`、`scripts/Invoke-StandardValidation.ps1`、`scripts/StandardSemanticBridge.psm1`、`scripts/install-ai-instructions-bootstrap.ps1`。
- 交付紀錄為 `SYP-794-FIX2-RESULT.md`、`KNOWN-LIMITATIONS.md`。

## 第 9 次修正 · Linux Core shard 01、04

PR #217 的兩個 shard 分別通過 104/104 與 20/20，根程序均以 0 結束並已回收。兩份 PR 收據在候選消失後記錄 `owned-attribution-lost (candidate-no-longer-observed)`，對照的 main 收據均完成。歷史資料缺少候選的 pidfd 與 waitid 觀測，無法確認當時由誰回收。

- Linux 複查候選 stat 明確回報不存在時，保留原先以 PID 和 start identity 核對過的 pidfd，執行 signal 0 與非回收的 `waitid(P_PIDFD, WNOWAIT)`。同一 pidfd 分別回報 `ESRCH` 和 `ECHILD`，才以該候選已由其他等待者回收處理。可回收的自家子程序仍由既有歸屬驗證和原 pidfd 等待路徑處理。
- 存取拒絕、PID 重用、pidfd 狀態不明、清冊失敗或後代歸屬不明仍會使清理失敗。候選的原 pidfd 證明已回收後，必須完成後續清冊及歸屬、接管與回收檢查。根程序已回收且追蹤清空後，再由 Linux subreaper 呼叫 `waitid(P_ALL, WEXITED | WNOHANG | WNOWAIT | __WALL)`，只有 `ECHILD` 才解除 `candidate-cleanup-census-pending`。這項探測保留任何子程序的等待狀態，並獨立於 `/proc` 的可見性。若先列到 A、讀 stat 前 A 已回收，B 在下一輪才可見且拒讀，待確認狀態會保留到拒讀被記錄。若 B 一直被 `hidepid=2` 隱藏，核心仍看到子程序或無法確認時，收據會拒絕接受清理。
- `cleanup.UnixObservation.CandidateEvents` 保存最近 256 筆帶序號和清冊代次的事件，涵蓋提名、綁定、權威複查、stat 消失、pidfd 探測、退出及回收。欄位包含 PID、start identity、PPID、PGID、程序狀態、stat 分類和原始 errno，以及 pidfd 和 waitid 的結果。`CandidateEventsDropped` 記錄截斷數。`CandidateCleanupWaitCensus`、`CandidateCleanupWaitBinding`、`CandidateCleanupWaitResult` 與 `CandidateCleanupWaitErrno` 記錄最後一次 subreaper 探測的清冊代次、等待方式、回傳值與 errno。證據隨 `*.process.json` 進入 Unix Core shard artifact，僅收錄程序身分與 syscall 欄位。

### 本機離線驗證

- 本輪先以修正前的工作樹重現 A 消失後 B 才列出且 stat 拒讀、B 全程不可見，以及 subreaper 探測遭拒。三種情況原本都回報 `CleanedUp=true`。修正後，Unix 程序觀測群組在 Pester 4.10.1 通過 69/69，`UnitT267` 與 `UnitT268` 在 Pester 6.2.0 定向通過 14/14。三項負例皆維持清理失敗，原候選已回收且核心確認無子程序的正例通過。
- 本輪核對 6 個 PowerShell 檔案語法、16 項 runtime 與 18 項 bundle 清冊雜湊、bundle 摘要、4 個 manifest 信任錨點及原生程式編譯與 source fingerprint，均通過。

- 本輪 runtime bundle 合約通過 280/280、Unix Core aggregate 18/18、licensing scope 5/5。Unix Core shard 為 18/19，實體 executor 的 `UnitT06` 在 Windows 沙箱於 `prepare-executor` 缺少 `owned-process` 能力。WSL 回報 `Wsl/E_ACCESSDENIED`，真實 Linux pidfd、reparent、回收與 hidepid 時序仍待 Linux CI。

前次驗證紀錄

- 審查重跑以原第 9 次工作樹重現 `late-descendant-denied`，收據錯誤回報 `CleanedUp=true`。修正後，Unix 程序觀測群組在 Pester 4.10.1 通過 66/66，`UnitT267` 與 `UnitT268` 另在 Pester 6.2.0 定向通過 11/11。新增的兩項案例驗證後續清冊首次出現的 PID 在 stat 遭拒與可讀但歸屬未確認時均擋下。既有外部回收正例仍在完成後續清冊後通過。
- 審查後以 Pester 4.10.1 重跑 runtime bundle 合約通過 280/280、Unix Core aggregate 18/18、licensing scope 5/5。Unix Core shard 為 18/19，唯一失敗的 `UnitT06` 仍在 `prepare-executor` 遇到 Windows 沙箱缺少 `owned-process` 能力。平台 native closure、6 個 PowerShell 檔案語法、16 項 runtime 與 18 項 bundle 清冊雜湊、bundle 摘要、native source fingerprint、4 個 manifest 信任錨點及 `git diff --check` 通過。
- 以 `f1235674` 的 runtime 重跑新增測試，55 項既有案例通過，9 項新增案例失敗。其中外部回收正例重現 `owned-attribution-lost (candidate-no-longer-observed)`。
- 原第 9 次版本的 Unix 程序觀測群組通過 64/64，其中 9 項為當時新增。案例覆蓋已由其他等待者回收、原父回收但候選未確認、stat 拒絕、後代未確認、PID 重用、pidfd 拒絕、仍可等待的退出、waitid 狀態不明，以及事件上限和已驗證子程序的回收證據。
- Runtime bundle 合約通過 280/280，Unix Core shard 替身案例通過 18/18，Unix Core aggregate 通過 18/18，licensing scope 通過 5/5。Shard runner 的實體 executor 案例 `UnitT06` 在 Windows 沙箱於 `prepare-executor` 階段遇到 `owned-process` 能力不可用，整檔為 18/19。以 `f1235674` 定向重跑亦出現相同能力錯誤。
- 平台 native closure 編譯、16 項 runtime 清冊雜湊、18 項 bundle 清冊雜湊、bundle 摘要、native source fingerprint、四個入口的 manifest 信任錨點、PowerShell 語法及 `git diff --check` 均通過。
- 真實 Linux 核心上的 pidfd、reparent 與回收時序，以及 PR #217 shard 01、04 的整檔清理驗收，仍待 Linux CI。本機 Windows 驗證使用可重現上述時序的 syscall 替身。

### 變更檔案

**未提交。** 第 9 次原執行嘗試建立 `.git/worktrees/fix2/index.lock` 時被沙箱拒絕。下列 10 個檔案均留在 `fix2` 工作樹，HEAD 為 `f1235674`。

- 候選探測、收據與測試為 `scripts/platform/UnixProcess.cs`、`tests/platform-runtime.Tests.ps1`。
- Runtime 清冊與 bundle 範例為 `scripts/platform-runtime.psd1`、`catalog/examples/runtime-bundle-v3.example.json`。
- Manifest 信任錨點為 `scripts/Invoke-PesterShardProcess.ps1`、`scripts/Invoke-StandardValidation.ps1`、`scripts/StandardSemanticBridge.psm1`、`scripts/install-ai-instructions-bootstrap.ps1`。
- 交付紀錄為 `SYP-794-FIX2-RESULT.md`、`KNOWN-LIMITATIONS.md`。

## 第 8 次修正 · Linux Core shard 01

### CI 證據與根因

- 基準 `216b38d5` 的合併測試執行中，`setup-agent-environment.Tests.ps1` 在 07:17:59 UTC 完成 104/104，`syp214-user-only.Tests.ps1` 在 07:24:43 UTC 完成 81/81。兩次註解都緊接在 Pester 摘要之後。兩檔的註解及逐檔摘要都顯示 `failed 0`。
- 已下載該次 shard artifact（ID `15819641826`），ZIP 的 SHA-256 與上傳紀錄一致。兩份子程序結果均為 `status=completed`、`FailedCount=0`，cases 各含 104、81 筆 `Passed` 且都未截斷。兩份 `*.process.json` 均為 `status=cleanup-failed`、`exitCode=0`、`CleanedUp=false`，原因皆為 `owned-attribution-lost`。兩份收據均記載 root 已 reap、群組探測為 `ESRCH`、`RemainingPids=[]`、capture reader 已停止及 capture 資源已關閉。逐檔 `executor-outcome.json` 已保存清理失敗原因，原 CI 註解讀到全綠的案例清單後丟掉了該診斷。
- 兩次失敗都已確定發生在程序歸屬驗證。最可能的時序是候選程序已綁定 pidfd 並讀取 PPID，原父程序隨即結束，下一步驗證仍使用剛讀到的 PPID。歷史收據只有候選 PID，缺少當時 PPID、PGID 和候選的存續狀態，因此無法判定這兩個候選是否都轉到另一個已驗證父程序。Artifact 同時顯示 deadline、輸出配額、案例摘要缺漏及結果 JSON 寫入問題皆未觸發這兩次失敗。
- 兩份收據的 `terminationReason=cancelled` 來自 `OwnedProcessLease.Stop` 在清理入口填入的預設值。Supervisor 依清理收據判定最終狀態為 `cleanup-failed`。

### 結果產生與失敗路徑

| 階段 | 子程序或 supervisor 的結果 | Unix Core 回報 |
| --- | --- | --- |
| Pester 執行完成 | 子程序先寫 cases，再寫結果。Pester 原始計數照錄。失敗案例先收錄，cases 上限為 256。若 `FailedCount > 0` 卻沒有 `Failed` 案例，結果記錄 `failurePhase=pester-result` 與原因，子程序以 2 結束。 | 讀取並保留子程序診斷，舊格式缺少 phase 時以計數與 cases 差異回報。 |
| 初始化、呼叫 Pester 或彙整失敗 | 子程序的 catch 寫 `status=failed`、`FailedCount=1` 與 `initialization`、`invoke-pester` 或 `summary`。舊流程的 cases 可能缺少，也可能已寫完。若 runtime import 在 catch 之前就失敗，子程序可直接非零結束，結果可能不存在。 | 有子程序診斷時採用該診斷。缺少結果時使用可取得的程序終止證據或回報結果缺失。 |
| 程序啟動、時間上限、取消、capture、清理 | Supervisor 以程序收據記錄狀態和原因。孤兒、失去歸屬、剩餘 PID、inventory 或 capture 清理未確認都可讓全綠的測試檔失敗，子程序的計數仍照錄。 | 優先回報程序層失敗，包括 `cleanup-failed` 與具體歸屬原因，即使案例全綠或結果檔尚未產生。 |
| JSON 寫入或讀回 | 結果檔寫入失敗以 4 結束，程序收據記錄 `write-pester-result`。部分寫入會保留供檢查。程序收據寫入本身失敗時，executor outcome 記錄 `write-process-evidence`。 | Shard 等待 executor host 結束後才讀檔。缺少、重複或損壞的結果仍失敗，檔案摘要及 CI 註解帶出階段與原因。 |
| 比對 skipped inventory 或發布 execution summary | 這些檢查在子程序結果完成後執行，也能讓 Pester 為零失敗的檔案失敗。 | 回報相應階段，保留已讀到的 Pester 計數。 |

### 修正

- Linux 在第一次驗證候選歸屬失敗後，重新讀取一次候選身分和 PPID／PGID。只有候選的 start identity 一致、原 pidfd 探測成功，而且新的父程序或 root 群組重新通過驗證，才可把候選納入終止與 reap。候選消失、被替換、不可讀，或只能確認被 supervisor 收養時，收據仍會拒絕確認清理。清理門檻保持原有要求，包括程序身分、剩餘程序、capture 關閉與無未解不確定性。
- 子程序結果、程序收據及逐檔 `summary.json` 保存失敗階段與原因。CI 註解與 step summary 顯示同一原因。再遇到歸屬遺失時，收據可區分候選消失、身分改變、pidfd 探測失敗及仍存續但沒有已驗證的歸屬，後一種情況會記錄觀察到的 PPID／PGID。

### 驗證

- 新增的 Linux 時序測試在修正前重現已換父程序的候選無法取得歸屬。修正後 Pester 4.10.1 的 Unix 程序觀測群組 55/55 通過，涵蓋已驗證的新父程序、無證據的收養、重新讀取 inventory 失敗時關閉候選 pidfd、PID／PGID 重用及無關程序保護。子程序結果診斷的定向測試 1/1 通過。
- Unix Core shard runner 的 18 項 fixture 案例通過。回歸案例驗證全綠 Pester 的清理失敗、逾時、結果與程序收據寫入失敗，以及有無原始 phase 的 `FailedCount > 0`，逐檔 JSON 和 CI 註解都保留對應階段與原因。
- Unix Core aggregate 與 licensing scope 合計 23/23 通過，runtime contract 整檔 280/280 通過。最終平台 native closure 可編譯，16 項 manifest 清冊、四個入口的 manifest 雜湊、bundle 範例的 18 項 inventory digest、native source fingerprint、PowerShell 語法與 `git diff --check` 均通過核對。
- Windows 沙箱在實體 executor 案例的 `prepare-executor` 階段回報 `owned-process` capability 不可用，修正前也無法執行該案例。託管 Linux shard 01 的實體重跑仍待 CI。

## 第 7 次修正 · Windows Core shard 08

- 基準為 `216b38d5`。指定的 Windows 摘錄是空檔，GitHub job `144870698842` 的原始日誌確認 `InterT80` 在 lock generation 以 `ENOENT` 讀取 repo 根目錄的 `package.json`，其餘 156 項通過。該測試以自訂 `Invoke-CheckedCommand` 直接執行 `npm.cmd`，將呼叫端 cwd 傳給子程序。測試已傳 `--prefix`，但在該 runner 上 npm 仍嘗試從 cwd 讀取 manifest。從 repo 根目錄重跑原測試（Node 26.13.1、npm 11.20.0、Pester 6.2.0）通過，未在本機重現 `ENOENT`。Job 日誌未提供 npm CLI 版本或其 debug log，無法再確認 runner 上 `--prefix` 未能隔離此次讀取的原因。
- 正式 `Resolve-SkillTools` 把 npm config、`view`、lock generation、`ci` 及 `ls` 包在 `Invoke-WithApprovedNpmEnvironment` 內。此函式先建立含 `package.json` 的私有工作目錄。正式 `Invoke-CheckedCommand` 將該目錄明確傳給平台程序啟動器，Windows 直接執行 Node 與對應的 npm CLI。lock generation、`ci` 及 `ls` 另傳私有安裝目錄的 `--prefix`，config 與 `view` 使用私有工作目錄。其他 npm 呼叫中，runner 前置檢查只執行 `npm --version`。本輪修正 `InterT80` 的測試啟動方式，讓正式啟動器在 fixture 目錄執行 npm，保留原有退避、兩次 GET 和 lock 內容斷言。
- 新增 `InterT82`，從含無關 `package.json` 與 `.npmrc` 的目錄執行 resolver 的 npm 隔離與 lock generation 流程。它使用真實 Node／npm，確認子程序從私有工作目錄讀取 manifest、lock 只寫到安裝 prefix，且呼叫端位置與 manifest 保留原狀。案例自行備份、清空並還原進程繼承的 Node／npm 設定，以驗證 cwd 隔離。
- 修正後以 repo 根目錄為 cwd 執行 Pester 6.2.0，`InterT80`、`InterT81` 的兩個案例及 `InterT82` 共四項通過。用 CI 採用的 Pester 4.10.1 執行 resolver acquisition stability，81 項通過、零失敗、零跳過。Windows 沙箱內將測試暫存設在可寫位置，並停用 Pester 自身的 TestRegistry。Resolver 整檔本機執行未產生完整摘要。PowerShell 語法檢查、licensing scope 5/5 與 `git diff --check` 均通過。本輪只修改兩個既有檔案。

### 同次 CI 的 Linux Core

- 約 51 分鐘後失敗的 shard 01（job `144870688450`）沒有執行 resolver hardening。`setup-agent-environment.Tests.ps1` 的 104 項及 `syp214-user-only.Tests.ps1` 的 81 項 Pester 案例均通過，但兩檔均被 shard executor 標為 `[runner failure]`。公開於 job 的輸出未列底層 executor 錯誤。
- 同次 Linux shard 03（job `144870688442`）執行 resolver hardening，包含 `InterT80` 在內共 158 項通過。shard 01 的失敗與 Windows 測試的 npm cwd 錯誤是兩個獨立事件。

## 較早修正紀錄

本輪延續 PR #217 在 `fd6d6457` 上的第 5 次未提交變更。較早的驗證紀錄保留於下方。

**未提交。** 沙箱拒絕建立 `.git/worktrees/fix2/index.lock`。第 5 次變更檔案列於下方，均保留在 `fix2` 工作樹。

## 第 6 次審查修正

- 冷安裝與快取還原共用同一組 optional 排除結果。Resolver 以選定的 npm CLI 隨附的 `npm-install-checks.checkEngine` 比對 `engines.node` 和 `engines.npm`，沿用 npm semver 的 `includePrerelease: true`。排除條件以已驗證的 lock 位元組為準，並沿用相依圖保留適用分支仍需要的套件。
- 冷安裝的 `npm ci` 在共用 300 秒取得期限內啟用一次 npm fetch 重試，退避 2 秒。版本查詢、integrity 查詢與 lock 生成仍由 resolver 判別子程序錯誤並重試。暖快取使用離線安裝。npm 即使以零結束，resolver 仍會在 `npm ls` 與發布前驗證 tarball 與安裝目錄。
- 真實 npm 離線測試覆蓋 Node 或 npm engine 不相容的 optional 套件、僅由其需要的相依套件，以及仍必須存在的必要套件與適用 optional 套件。Loopback registry 測試分別驗證 HTTP 503 後第二次 GET 成功，以及兩次皆為 503 時明確拒絕缺件。
- 以本機 Node 26.13.1／npm 11.20.0 重現兩項缺陷。修正後 Resolver acquisition stability 80/80、Runtime bundle 合約 280/280、Licensing scope 5/5。PowerShell 語法、16 個 runtime 清冊雜湊、四個入口的 manifest 雜湊與 `git diff --check` 均通過。
- Resolver hardening 整檔（Pester 4.10.1）通過 156/157。唯一失敗為先前已重現的 `UnitT34`，本機暫存目錄觸發 `ArtifactsRoot` 路徑隔離。定向與整檔測試輸出位於 `.tmp-test/fix2-r6/verified/`。
- Ordinary authority 的 internal-source-continuation 與 workflows 分別通過 25/25、80/80。Preflight 與 entry-point binding 分別為 7/9、0/12，重現本機程序和 Git fixture 限制。Skill repository standard 首次整檔為 239/255，15 項失敗與前輪同名。其餘一項 `UnitT26f` 在保留原有 lock 雜湊計算形式後定向重跑通過。Core Pester adapter 達本機執行時限，沒有整檔摘要。

## 第 5 次修正

- npm 子程序只有在報出可辨識的暫時性診斷時才重試。允許集合涵蓋 `make-fetch-happen` 的傳輸 errno 與 request timeout，以及 HTTP 408／420／429／5xx。依本次需求加上 DNS（`ENOTFOUND`、`EAI_AGAIN`）、`EPIPE`、socket hang up、HTTP 425 和 registry 回應的 JSON 解析失敗。認證、完整性、權限、TLS 信任及其餘未知診斷保留原始原因，當次直接失敗，零退避。專案檔案的 `EJSONPARSE` 也直接失敗。
- 本機 npm 11.20.0 的 `make-fetch-happen` 15.0.6 使用 registry fetch 設定與 `@gar/promise-retry`。npm 預設重試兩次，倍率 10，退避 10、60 秒。其 fetch 層也可能重試未列名的非 POST 例外。Resolver 以 `--fetch-retries=0` 管理最多四次 npm 呼叫，退避 2、4、8 秒，個別呼叫使用同一取得期限的剩餘時間。測試對照已安裝 npm 的 transport、timeout 與 HTTP 條件，並另外驗證本次明確加入的情況。Arborist 的 optional 失敗處理允許 `npm ci` 在缺件時成功，因此仍需獨立驗證 tarball。
- 重跑 `UnitT84` 驗證無 `RUNNER_TEMP` 時的兩種缺件情況。適用的 optional 套件缺少 tarball 時在 `npm ls` 前中止。平台排除的 optional 套件則可進入 `npm ls`。`UnitT83` 驗證 Linux `libc = null` 時，共用快取的發布與還原皆接受省略帶有效 `libc` 條件的 optional tarball，符合 `npm-install-checks` 的平台判斷。這兩條路徑已包含於 `fd6d6457`。

### 第 5 次審查補正

- 冷安裝與暖快取還原都會在 `npm ci` 後檢查每個適用套件的安裝目錄與 `package.json`。tarball 完整但套件因 optional 安裝失敗而遭 npm 移除時，resolver 會在 `npm ls` 與發布前報出缺件路徑。
- 排除 optional 套件時按 lock 的相依關係保留適用分支仍需要的套件。冷安裝與還原使用同一組排除結果，涵蓋提升到頂層與巢狀安裝的 scoped 套件。
- registry JSON 解析失敗後，後續 npm 嘗試以 `--prefer-online` 要求重新驗證私有快取中的 metadata。真實 npm 測試先收到可快取的截斷 HTTP 200，再從同一個 loopback registry 取得完整 JSON。測試檢查 GET 次數和產出的 lock。

修正前重跑受影響的 9 項案例，4 項通過、5 項重現缺陷。以下為審查補正後的結果。

| 測試範圍 | 既有通過 | 本次新增通過 | 失敗 | 跳過 |
| --- | ---: | ---: | ---: | ---: |
| Resolver acquisition stability（Pester 6.2.0） | 70 | 7 | 0 | 0 |
| Resolver hardening 整檔（Pester 4.10.1） | 146 | 7 | 1 | 0 |
| Licensing scope | 5 | 0 | 0 | 0 |

- Resolver 整檔唯一失敗為既有 `UnitT34`。測試環境要求暫存位於候選樹內的 `.tmp-test/`，觸發 `ArtifactsRoot` 路徑隔離。測試保留原有斷言。
- PowerShell 語法、16 個 runtime 清冊雜湊、18 個 bundle 項目雜湊、bundle 清冊摘要與四個執行入口的 manifest 信任錨點均通過核對。

- Runtime bundle 整檔在本機 360 秒執行時限內未產生摘要，Pester 6 定向重跑兩案在共同 fixture 初始化時遇到空的 module 路徑。另直接呼叫 runtime contract 計算範例的 v3 清冊摘要，結果與範例一致。
- Platform runtime 整檔達到本機 360 秒時限，重現 `InterT20`、`InterT08` 等基準已有的 Windows 失敗。Ordinary authority 的 internal-source-continuation 25/25、skill-repository-workflows 80/80，standard-entry-point-binding 因 Git 長路徑和候選 checkout 缺檔為 0/12。其餘三檔各達到本機 360 秒時限，沒有整檔摘要。
- `git diff --check` 通過。補正後的測試輸出位於 `.tmp-test/fix2-final/`。

### 第 5 次變更檔案

- `scripts/Resolve-StandardValidationTool.ps1`
- `scripts/platform-runtime.psd1`、`catalog/examples/runtime-bundle-v3.example.json`
- `scripts/Invoke-PesterShardProcess.ps1`、`scripts/Invoke-StandardValidation.ps1`、`scripts/StandardSemanticBridge.psm1`、`scripts/install-ai-instructions-bootstrap.ps1`
- `tests/standard-validation-resolver-hardening.Tests.ps1`
- `KNOWN-LIMITATIONS.md`、`SYP-794-FIX2-RESULT.md`

### 第 5 次原修正的本機離線驗證

| 測試範圍 | 既有通過 | 新增通過 | 失敗 | 跳過 |
| --- | ---: | ---: | ---: | ---: |
| Resolver acquisition stability（Pester 6.2.0） | 46 | 24 | 0 | 0 |
| Resolver hardening 整檔（Pester 4.10.1） | 122 | 24 | 1 | 0 |
| Runtime bundle 合約（Pester 4.10.1） | 280 | 0 | 0 | 0 |
| Licensing scope | 5 | 0 | 0 | 0 |

- 在 `fd6d6457` 的 resolver 上先跑新增案例，重現 8 項錯誤分類。修正後，暫時性診斷各自覆蓋首次失敗後成功，以及四次都失敗時的明確錯誤和退避次序。永久性診斷各自驗證保留原因、只呼叫一次 npm、零退避。
- 本機來源核對讀取 npm 隨附的 `make-fetch-happen/lib/remote.js`。來源無法讀取的環境才使用測試內的 npm 11.20.0／make-fetch-happen 15.0.6 快照。另以本機 `npm-install-checks` 注入可讀但無 libc 標記的 `ldd` 內容，確認 `libc = null` 時會排除 `libc: ["glibc"]` 與 `libc: ["any"]`。
- 平台 runtime 清冊、runtime bundle 範例總 SHA-256、信任錨點及 `git diff --check` 均已核對。此次未新增追蹤檔案。
- Resolver 整檔唯一失敗為既有 `UnitT34`。測試暫存位於 `.tmp-test/`，同樣的配置在基準會觸發候選根目錄內的 artifacts 路徑隔離。
- Platform runtime 重現 Windows 基準的 `InterT20`、`InterT08`。P4 與 K15 的實體 PowerShell 探測均達到 30 秒執行期限。K15 必須先成功取得 fixture 才能供後續案例重用，這次中止本機整檔執行，沒有整檔摘要。
- Ordinary authority 的 internal-source-continuation 為 25/25，skill-repository-standard 為 239/255，skill-repository-workflows 為 80/80，standard-authority-entry-preflight 為 7/9，standard-entry-point-binding 為 0/12，standard-core-pester-adapter 為 11/28。六檔均無跳過。Standard suite 的 16 項失敗中，15 項與先前失敗紀錄同名。其餘 `UnitT26t` 在整檔觸發 5 秒程序期限，定向重跑 1/1 通過。Preflight 的兩項失敗涉及受管程序與 Git 候選 fixture。Binding 的失敗發生於 Git 長路徑和候選 checkout 缺檔。Adapter 重現 Windows `owned-process` capability 不可用及目錄保護錯誤。測試摘要及輸出位於 `.tmp-test/fix2-r5/`。

## PR #217 修正內容

- **Pester。** 在實際 resolver 程序遇到明確的 PSGallery 未登錄錯誤時，初始化預設登錄並重新驗證 endpoint。可辨識的暫時性傳輸錯誤最多嘗試四次，退避 2、4、8 秒。快取依核准版本與 payload SHA-256 分隔。命中後仍重新解析最新穩定版本，將內容複製到當次私有安裝目錄，驗證核准 payload、manifest 與包含 `PSGetModuleInfo.xml` 的完整快取 SHA-256。
- **skill-tools 重試。** 取得流程依上方允許集合重試，冷安裝另保留一次 npm fetch 重試。每次呼叫使用共用 300 秒期限的剩餘時間，冷快取第 130 秒的回應仍可在第一次請求完成。
- **skill-tools 快取。** 依 lock SHA-256 選取快取，保留 tarball SHA-512 和發布清冊 SHA-256 驗證。冷安裝永遠檢查私有快取的 tarball，暖快取在 `npm ci --offline` 前驗證。Resolver 依 `os`、`cpu`、`libc`、`engines.node`、`engines.npm` 和 lock 相依關係判定可略過的 optional 套件，適用分支仍需要的套件必須保留。兩條路徑均在 `npm ci` 後核對適用套件的安裝目錄與 `package.json`，再執行 `npm ls`、工具探測及快取發布。
- **Linux 程序歸屬。** 綁定候選 pidfd 後重讀候選的身分與 PPID／PGID，重新核對當前 anchor 的 start identity 與 pidfd。已驗證的新父程序可以建立歸屬。缺少有效證據仍會回報清理未確認，且不會對該候選 pidfd 發出終止訊號。
- **Workflow。** 中央 Lock 範本從受保護的 controller checkout 接入既有共用前置 action。平台 leg 使用第二版快取路徑與 key，僅在成功的受保護 main push 儲存。中央 Lock 仍負責工具選擇。

## 第 4 次變更檔案

- `scripts/Resolve-StandardValidationTool.ps1`
- `scripts/platform-runtime.psd1`、`catalog/examples/runtime-bundle-v3.example.json`
- `scripts/Invoke-PesterShardProcess.ps1`、`scripts/Invoke-StandardValidation.ps1`、`scripts/StandardSemanticBridge.psm1`、`scripts/install-ai-instructions-bootstrap.ps1`
- `tests/standard-validation-resolver-hardening.Tests.ps1`
- `SYP-794-FIX2-RESULT.md`
- `KNOWN-LIMITATIONS.md`

## PR #217 原有變更檔案

- Resolver、程序歸屬與信任清冊：`scripts/Resolve-StandardValidationTool.ps1`、`scripts/platform/UnixProcess.cs`、`scripts/platform-runtime.psd1`、`catalog/examples/runtime-bundle-v3.example.json`。
- Runtime manifest 信任錨點：`scripts/Invoke-PesterShardProcess.ps1`、`scripts/Invoke-StandardValidation.ps1`、`scripts/StandardSemanticBridge.psm1`、`scripts/install-ai-instructions-bootstrap.ps1`。
- 中央 launcher 與範本：`scripts/consumer/ConsumerGate.psm1`、`consumer/bootstrap/central_lock.py`、`consumer/workflows/central-lock.yml`、`consumer/README.md`。
- 回歸測試：`tests/standard-validation-resolver-hardening.Tests.ps1`、`tests/platform-runtime.Tests.ps1`、`tests/skill-repository-workflows.Tests.ps1`、`tests/test_central_lock.py`。
- 交付紀錄：`KNOWN-LIMITATIONS.md`、`SYP-794-FIX2-RESULT.md`。

## 第 4 次本機離線驗證

最新審查新增五項回歸案例。修正前，三項永久性診斷及無 `RUNNER_TEMP` 時缺少適用 tarball 的案例均重現缺陷。修正後，`UnitT82` 確認 npm 遇到 `EACCES`、`EROFS`、`CERT_HAS_EXPIRED` 各只執行一次且零退避。`UnitT84` 確認未設定 `RUNNER_TEMP` 時，缺少適用 tarball 會在 `npm ls` 前中止，缺少平台排除的 optional tarball 則可進入 `npm ls`。

| 最新驗證範圍 | 既有通過 | 新增通過 | 失敗 | 跳過 |
| --- | ---: | ---: | ---: | ---: |
| Resolver acquisition stability（Pester 6.2.0） | 41 | 5 | 0 | 0 |
| Resolver hardening 整檔（Pester 4.10.1） | 117 | 5 | 1 | 0 |
| Runtime bundle 合約（Pester 4.10.1） | 280 | 0 | 0 | 0 |
| Licensing scope（Pester 6.2.0） | 5 | 0 | 0 | 0 |
| Ordinary authority 已完成的五檔（Pester 4.10.1） | 353 | 0 | 28 | 0 |

Resolver 整檔唯一失敗為基準已重現的 `UnitT34`。本機 `.tmp-test/` 位於被測 checkout 內，觸發既有的 artifacts 路徑隔離。PowerShell 語法、16 項 runtime 清冊雜湊、四個入口的 manifest 信任錨點、bundle inventory 雜湊與 `git diff --check` 均通過。

Ordinary authority 的 internal-source-continuation 為 25/25，skill-repository-standard 為 240/255，skill-repository-workflows 為 80/80，standard-authority-entry-preflight 為 8/9，standard-entry-point-binding 為 0/12。失敗包含 checkout 內的暫存隔離、Windows `CreateFileW` 權限與 Git fixture 長路徑限制。第六檔 standard-core-pester-adapter 的整合案例回報 Windows `owned-process` 不可用，已中止該檔的本機執行，沒有整檔摘要。

Platform runtime 重現基準已知的 `InterT20`、`InterT08`。Windows 的 P4 PowerShell 實體探測多次達到 30 秒執行期限，本次本機執行已中止，整檔結果仍待正式 runner。

前一輪審查後的定向取得測試通過 41 項（既有 32 項、新增 9 項），licensing scope 通過 5/5，runtime bundle 合約通過 280/280。該輪案例確認 `EOTP`、`EAUTHIP` 和 `E405` 只執行一次 npm，以及 Linux `libc = null` 時發布和還原按 `UnitT83` 的平台條件判斷缺件。

該輪的平台 runtime 與 bundle 清冊雜湊核對通過。Ordinary authority 中的 internal-source-continuation 通過 25/25，skill-repository-workflows 通過 80/80，standard-authority-entry-preflight 通過 6/9。

下表為本輪審查修正前的第 4 次驗證結果。

| 測試範圍 | 既有通過 | 新增通過 | 失敗 | 跳過 |
| --- | ---: | ---: | ---: | ---: |
| Resolver acquisition stability（Pester 6.2.0） | 7 | 25 | 0 | 0 |
| Resolver hardening 整檔（Pester 4.10.1） | 83 | 25 | 1 | 0 |
| Resolver hardening 整檔（Pester 6.2.0） | 77 | 25 | 7 | 0 |
| Runtime bundle 合約（Pester 4.10.1） | 280 | 0 | 0 | 0 |
| Licensing scope | 5 | 0 | 0 | 0 |

- 定向測試覆蓋傳輸與 HTTP 錯誤、永久失敗、四次重試耗盡、130 秒回應，以及 optional tarball 在 `os`、`cpu`、`libc` 的正負例。真實 npm 離線案例確認，缺少適用的 optional tarball 時，`npm ci` 仍可能成功，resolver 會回報缺件且不發布快取。
- Pester 4.10.1 的唯一 resolver 失敗為 `UnitT34`，因 artifacts 置於受測根目錄內。本輪在 `3d735dc4` 的基準快照內配置 `.tmp-test/` 重跑該案例，得到同一隔離錯誤。Pester 6.2.0 額外有 6 項參數集錯誤，均在該基準整檔重現。
- 平台 runtime inventory 與 `git diff --check` 均通過。
- Platform runtime 整檔與 ordinary authority 六檔已啟動，本機長時間未產生摘要後中止。完整結果仍待 CI。下節保留前輪取得的測試數與基準已重現的 Windows `InterT20`、`InterT08` 結果。

## 前三次本機離線驗證

| 測試範圍 | 既有通過 | 新增通過 | 失敗 | 跳過 |
| --- | ---: | ---: | ---: | ---: |
| Resolver hardening，整檔 | 76 | 7 | 1 | 0 |
| Platform runtime，整檔 | 245 | 4 | 24 | 0 |
| Ordinary authority，六檔 | 364 | 1 | 44 | 0 |
| Consumer source gate，整檔 | 84 | 0 | 2 | 0 |
| Runtime bundle 合約，整檔 | 280 | 0 | 0 | 0 |
| Python Contract 與 Workflow | 6 | 1 | 0 | 0 |

- 上表 PowerShell 測試使用本機 Pester 4.10.1，測試 harness 停用沙箱無法建立的 Pester TestRegistry。審查修正後合併重跑 resolver hardening 與 runtime bundle 合約，363 項通過、1 項失敗、0 項跳過。表中的新增案例包括實際 npm tarball、`npm ci --offline` 和毀損內容拒絕。
- 審查修正後以 Pester 6.2.0 定向重跑取得穩定性案例，7 項通過、0 失敗、0 跳過。新增的兩項案例在修正前分別重現冷快取的短逾時及 HTTP 520 提早失敗。修正後驗證 130 秒回應可在第一次取得成功，HTTP 501、520、599 及 420 會退避後重試，HTTP 404 立即失敗。原有案例涵蓋截斷的 Pester metadata、遺失的已發布 optional tarball，以及毀損 tarball 的拒絕。
- 前一輪 ordinary authority 六檔為 365 項通過，44 項失敗的案例名稱與當時的 FIX2 基準相同。此次審查修正後再次啟動六檔，超過 10 分鐘仍未產生摘要，已中止該次執行。上表保留前一輪的完整結果。
- Resolver 的既有 `UnitT34` 在相同的 worktree 內暫存條件下也於 `65fc948` 失敗。測試將輸出設在 authority tree 內，runner 以既有的 artifacts 路徑隔離檢查拒絕。
- 基準 `65fc948` 的 resolver、platform-runtime、consumer-source-gate 與 runtime bundle 合併重跑為 668 項通過、39 項失敗、0 跳過。其中既有 Windows 程序的 `InterT20`、`InterT08` 均重現。
- Platform runtime 最終執行的 24 項失敗均在基準重現。當中有四項需要在兩端加入相同的 Pester 4.10.1 模組搜尋路徑才會註冊，並都因本機模組缺少 PowerShellGet metadata 失敗。
- Consumer source gate 於基準整檔單獨執行為 83 項通過、3 項失敗。此次仍失敗的 cleanup-budget 與 hard-linked-result 兩例也在基準失敗。
- 定向重跑中，Unix 程序觀測 52 項通過，包含 48 項既有及 4 項新增。中央 Lock 與歷史正式 workflow 合約 15 項通過，包含 14 項既有及 1 項新增。兩組定向結果已包含在上表整檔或六檔結果。
- PowerShell 語法、平台 runtime inventory、兩份 workflow 的 YAML 語法及 `git diff --check` 均通過。

## 待 CI 驗證

- 在三個 hosted runner 執行冷快取與暖快取，核對 Linux 的 PSGallery 錯誤分類與登錄、macOS 的 acquisition 階段、GitHub Cache 還原／發布，以及 Windows 的實際安裝與清理。
- 用 runner 選定的 npm 版本與可控的 HTTPS fixture 驗證 130 秒有效回應、暫時性傳輸和 HTTP 錯誤、退避及總期限。對適用的 optional tarball 注入首次 HTTP 503 及持續 HTTP 503，核對 GET 次數與安裝結果。持續 503 時應回報缺件並停止發布快取。本機 loopback 與離線測試覆蓋 GET 重試、缺件、真實 tarball 和 npm 離線安裝。
- 在實際 Linux runner 以可控制的 fork／reparent 時序驗證終止、wait／reap、capture 關閉與無關程序保留。RCA 日誌未包含歷史 PID 6102 所需的程序事件。
- 以凍結中央 Lock 的完整 launcher 驗證錯誤傳遞與故障診斷。本機完整 Python suite 停在 frozen-attempt 整合案例，超過 20 分鐘仍未完成，已中止該次執行。表中的 Python 定向測試已完成。
- 用正式 runner 重跑 ordinary authority、resolver 與 platform-runtime suites，讓既有 Windows 原生程序測試及 checkout 外的暫存隔離案例取得 CI 結果。

## 待下游整合

- **Skill-Darktide-Translate** 及其他採用相同中央 Lock 範本的 Skill repo：將 `consumer/workflows/central-lock.yml` 投影至 `.github/workflows/central-lock.yml`，將 `consumer/bootstrap/central_lock.py` 投影至 `scripts/central_lock.py`。在受保護的 controller tree 放入同一已審核中央 revision 的 `.github/actions/runner-prerequisites/action.yml` 與 `scripts/ci/` 相依檔案，保留相對路徑。未投影 action 的 consumer 仍走 hosted-runner 前置配置。
- **仍在使用歷史範本的 Skill repo，包括這兩次失敗 run 的 Skill-Darktide-Translate 版本**：在 `.github/workflows/consumer-gate.yml` 的 Node setup 之後、`Prepare consumer gate` 之前，以可存取的已發布中央 action 完整 commit SHA 引用 `.github/actions/runner-prerequisites`，傳入 `tools: git,python,node`。歷史範本的既有合約要求 action 引用固定至完整 SHA，且該範本沒有可供綁定的已發布中央 action 座標。完成中央 Lock cutover 的 repo 採用上一項整合。
