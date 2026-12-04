# SYP-794 下游 consumer gate Prepare 失敗根因分析

| Run／平台 | 已確認的失敗點 | 未確認 |
| --- | --- | --- |
| 46703686934／Linux | Pester resolver 無法在當次 PowerShellGet／PackageManagement 執行環境找到名為 `PSGallery` 的 repository。 | 登錄缺失、provider 初始化失敗，或登錄資料在該程序內不可見的具體原因。 |
| 47172907401／macOS | `skill-tools` resolver 內的受監控命令達到 300 秒執行期限，stderr 摘要為 `[empty]`。 | 確切子命令、請求或檔案，以及網路、重複請求、冷快取、本機程序卡住各自的影響。 |
| 47172907401／Linux | Linux 程序盤點找到候選 PID 6102，但無法用 root 或已知父程序的 pidfd 證明它屬於該 gate。主管程序以清理未確認判定失敗。 | PID 6102 的 executable、實際父程序、終止／回收時間，及 root／parent 查證未通過的具體原因。 |

日誌行號以 `evidence/` 下原始檔的實體行為準，時間為 UTC。程式位置以本機中央 `ci/runner-prereq` 的 `65fc948` 為準，舊 bootstrap 另標註歷史提交。兩次日誌呈現的是下游 `./base` 的入口，對應中央程式用來解釋相同的錯誤訊息與控制流。歷史 job 實際載入的 authority commit 與檔案雜湊未確認，須以當次 authority binding 收據與受保護 base 檔案核對。落地 run JSON 提供 step 結果，artifact 的上傳紀錄在日誌中，內容未隨這四份檔案落地。

## 1. Linux Pester 無法解析 PSGallery repository

**已確認。** `17:29:34` 呼叫舊入口的 `-Phase prepare`。`17:31:01` 的第一個具體錯誤來自可攜版 `pwsh` 所帶 PowerShellGet 的 `Get-PSRepository.ps1:25`。該處呼叫 `PackageManagement\Get-PackageSource`，回報 `Unable to find repository 'PSGallery'`，之後才有 `Resolver failed for pester` 和 exit 1。Mac 與 Windows 的 Prepare 在同 run 成功。證據見 [`run-46703686934-failed.log:524–530`](evidence/run-46703686934-failed.log#L524)、[`:550–560`](evidence/run-46703686934-failed.log#L550)、[`run-46703686934.json:1`](evidence/run-46703686934.json#L1)。

**程式位置。** `scripts/consumer/ConsumerGate.psm1:258–293, 304–319, 390–404` 以 gate 選定的 PowerShell 啟動 resolver，Pester 排在第一個。`scripts/Resolve-StandardValidationTool.ps1:3215–3229, 3235–3251` 先執行 `Get-PSRepository -Name PSGallery -ErrorAction Stop`，成功後才能比對受信 endpoint，再執行 `Find-Module`、版本核對與 `Save-Module`／payload 驗證。因此直接根因是 **repository 名稱在該 resolver 執行環境解析失敗**，尚未到遠端 Pester 套件及版本解析階段。中央目前核准的 payload 為 `6.2.0`（`docs/standards/validation-toolchain.json:96–103`）。後一 run 的 macOS 確實取得這個版本，見 [`run-47172907401-failed.log:1174–1188`](evidence/run-47172907401-failed.log#L1174)。

**未確認。** 當次 runner 的 repository/provider 狀態、使用者設定目錄及讀寫狀態沒有快照。缺少預設登錄、NuGet provider 未就緒、設定對該程序不可見，以及 provider 初始化受網路影響均待查。日誌沒有遠端套件查詢、HTTP／DNS／TLS 錯誤或版本不符的證據。最小補證是在同 runner image，從 gate 選定的實際 `pwsh` 和同一環境白名單讀回 repository 名稱／正規化 endpoint、PowerShellGet／PackageManagement／NuGet 版本及設定可讀寫狀態，逐階段記錄 `Get-PSRepository`、`Find-Module`、`Save-Module` 結果。當次診斷曾上傳，見 [`run-46703686934-failed.log:587–590`](evidence/run-46703686934-failed.log#L587)、[`:615–622`](evidence/run-46703686934-failed.log#L615)。

## 2. macOS skill-tools 的 300 秒執行逾時

**已確認。** Node `24.21.0` 及 npm `11.19.0` 在 `18:22:13` 已就緒，Prepare 於 `18:22:15` 進入。Pester 收據的 `resolvedAtUtc` 為 `18:23:09.672`，`skill-validator` 為 `18:23:23.566`。`18:29:06.857` 輸出 `Command exceeded the acquisition deadline (300000 ms); execution deadline`，後續續行含 `stderr: [empty]`，接著回報 `Resolver failed for skill-tools`。收據 JSON 與錯誤在 job log 交錯，判讀先後以收據內的 UTC 為準。證據見 [`run-47172907401-failed.log:1105–1116`](evidence/run-47172907401-failed.log#L1105)、[`:1143–1149`](evidence/run-47172907401-failed.log#L1143)、[`:1168–1204`](evidence/run-47172907401-failed.log#L1168)、[`:1282–1294`](evidence/run-47172907401-failed.log#L1282)、[`:1600–1606`](evidence/run-47172907401-failed.log#L1600)。

**期限在哪一層。** 中央 `scripts/consumer/ConsumerGate.psm1:15–35, 266–293` 傳入 300 秒給 resolver，另外給 resolver 程序本身 60 秒 grace，因此外層上限是 360 秒。`scripts/Resolve-StandardValidationTool.ps1:588–613` 將 300 秒傳給每個採用預設期限的 `Invoke-CheckedCommand`。`scripts/platform/RuntimePreparation.psm1:102–124` 在該命令的 deadline 到期時停止並確認清理，再回報逾時。依其取樣，`execution` 表示逾時前未觀測到直接子程序退出，`output` 則對應已觀測退出後仍未收完輸出的情況。當前實作的 300 秒套在個別 native 命令，整體 resolver 則另有外層上限。

**可能的命令與下載內容。** `skill-tools` resolver 依序執行下列動作。每個列出的 native 命令都走同一個 deadline wrapper，所以單憑錯誤文字無法指定是 `npm ci`。

| 階段 | 命令與內容 | `scripts/Resolve-StandardValidationTool.ps1` |
| --- | --- | --- |
| Registry 設定讀回 | `npm config get registry`、`npm config list --json`，本機設定檢查。 | `2025–2041, 2136–2139` |
| 根套件 metadata | `npm view skill-tools version --json`、`npm view skill-tools@<version> dist.integrity --json`，向受核准的 `https://registry.npmjs.org/` 查穩定版本及 SHA-512 integrity。 | `3461–3480` |
| 依賴解析 | `npm install --package-lock-only`，解析遞移依賴並產生 lock。 | `3490–3521` |
| 套件下載和安裝 | `npm ci`，依已驗 lock 取得根套件與依賴的 tarball，安裝到當次私有 prefix，停用 lifecycle scripts。 | `3520–3529` |
| 本機驗證 | `npm ls --all`、`node <entrypoint> --help`，檢查已裝依賴與 CLI。 | `3531–3538, 3583–3588` |

同 run Windows 成功收據顯示 `skill-tools@0.4.1` 及 `@skill-tools/core@0.2.2` 等 tarball，證明該 leg 可取得這組內容。macOS 沒有 `skill-tools` 成功收據，不能據此指定 macOS 當時的版本、tarball 或下載進度。證據見 [`run-47172907401-failed.log:2796–2819`](evidence/run-47172907401-failed.log#L2796)、[`:1667–1704`](evidence/run-47172907401-failed.log#L1667)。

**已確認的冷快取設計，待查的卡住原因。** `Resolve-SkillTools` 每次建立新暫存 work root，各 npm 子命令共用其中的初始空 `npm-cache`。一般 npm cache 與外部設定不會帶入，且 `offline`、`prefer-offline` 皆為 false。resolver 結束即移除工作目錄。`setup-node` 日誌的 `Adding to the cache` 屬於 Node runtime。這套設計會讓每次 resolver 從冷快取開始，但不能證明本次重複下載了哪些請求，也不能證明卡在 registry、DNS、TLS、遠端重試、下載、解壓或本機驗證。見 `scripts/Resolve-StandardValidationTool.ps1:2065–2079, 2112–2129, 3450–3455, 3615–3624` 及 [`run-47172907401-failed.log:1105–1115`](evidence/run-47172907401-failed.log#L1105)。

**確認方法。** 若取得可連回當次 attempt 的 macOS 證據 artifact，先核對成員清單，再檢查其中是否有 `resolver-skill-tools.stdout.txt`／`.stderr.txt` 及 job log 未呈現的階段資料。中央現行程式在逾時例外後不附命令標籤，npm 工作目錄亦會刪除，所以 artifact 可能仍不足。同配置復現可驗證各候選機制。維持同 OS／架構、Node/npm 與受保護輸入，記錄各階段的開始／結束、deadline、退出及清理結果，並在刪除工作目錄前保留經過濾的 npm timing、registry host、request 次數、HTTP 結果、重試間隔、bytes 和 cache hit/miss。用同一份 lock 比較冷／暖快取，區分 metadata、同 tarball 的重複抓取和本機耗時。當次 artifact 上傳證據在 [`run-47172907401-failed.log:1668–1704`](evidence/run-47172907401-failed.log#L1668)，診斷寫入位置在 `scripts/consumer/ConsumerGate.psm1:282–293`。

## 3. Linux PID 6102 的程序歸屬未獲確認

**已確認的時間點。** `18:21:59.241` 進入 Prepare，`18:22:09.982` 出現 gate 模組匯入訊息，`18:23:50.298` 主管程序回報 `Gate owned-process cleanup is unconfirmed: owned-attribution-lost: 6102`。之後 leg receipt 缺失。runner 在 `18:23:51.981` 記錄一般性 `Cleaning up orphan processes`，無 PID 6102 的終止或回收紀錄。PID 6102 在落地日誌只有上述一筆，該時間是錯誤輸出時間。證據見 [`run-47172907401-failed.log:527–555`](evidence/run-47172907401-failed.log#L527)、[`:579–587`](evidence/run-47172907401-failed.log#L579)、[`:645–652`](evidence/run-47172907401-failed.log#L645)。

**程式如何判定。** 舊中央投影來源 `24c6166:consumer/bootstrap/Invoke-PinnedAuthority.ps1:259–260, 352–355` 匯入選定 authority 的 supervisor 並啟動 gate。`scripts/consumer/ConsumerBootstrapSupervisor.psm1:143–199` 啟動受控 gate 子程序，呼叫 `Stop-PlatformOwnedProcess`，要求 `CleanedUp`、capture readers 停止及資源關閉三者成立。`scripts/platform/OwnedProcess.cs:437–452, 533–538` 在執行中輪詢程序，並將底層 uncertainty 納入清理結果。Linux 的 `scripts/platform/UnixProcess.cs:263–288, 866–923` 使用 `/proc` 快照，依受 root 錨定的 PGID 或已知 PPID／start identity 找到候選。候選 pidfd 綁定成功後，還要即時確認 root 或已知父程序的 pidfd 以 signal 0 探測成功。兩條可用的授權路徑都未能證明歸屬時，程式關閉候選 pidfd、不將它加入 `owned`，並記下 `owned-attribution-lost`；`Unknown` 保留第一筆不確定原因（`:229`）。報錯發生在正常轉出 gate streams 與寫入 supervisor 收據之前（`ConsumerBootstrapSupervisor.psm1:195–199, 212–237`）。

**根因與證據上限。** 直接根因是 **快照發現候選與核驗歸屬之間缺少仍可驗證的 root／parent 證據**。可能的競態是授權程序在快照後、候選 pidfd 綁定時退出並已被回收，或同時發生 reparent。授權 fd 不存在、探測回傳錯誤等情況也需量測。原始 errno、root／parent 歸屬路徑與時序均未確認。PID 6102 是哪個可執行檔、原始／當時 PPID、是否是某個 resolver 的子或孫程序、是否及何時退出，均未確認。不能從 PID 或 job 結束推導其身分或清理成功。既有 `tests/platform-runtime.Tests.ps1:1853–1870` 用候選 PID 300 模擬 root pidfd 探測回傳 ESRCH，可重現同一分支，但無法鑑定 6102。SYP-786-A `CI-TRIAGE.md:21–24` 記錄舊中央基準也出現同型錯誤，屬獨立歷史樣本。

**確認方法。** 當次 Linux 日誌只確認 artifact 上傳成功、搜尋路徑為 `source-tools/diagnostics` 與 `validation-artifacts`，合計八個檔案，未列 ZIP 成員。中央把獨立 resolver 收據寫在 `source-tools/receipt-*.json`，該位置與 `bootstrap-supervisor-diagnostics` 均不在上傳範圍（`scripts/consumer/ConsumerGate.psm1:286–289, 304–317`、`consumer/workflows/consumer-gate.yml:215–221`）。若取得同一 attempt 的 ZIP，先核對成員清單，再搜尋實際存在的 resolver stdout/stderr 或其他診斷是否包含 PID 6102、root PID 或可關聯的程序事件。獨立收據須另有同一 attempt 的保存證據。見 [`run-47172907401-failed.log:583–584`](evidence/run-47172907401-failed.log#L583)、[`:605–617`](evidence/run-47172907401-failed.log#L605)。

同 runner image 復現時，在 supervisor／Unix 程序層於清理判定前記錄有界、去敏的 monotonic 時間、leaf／root／parent 的 PID、PPID、PGID、SID、start identity、狀態、exe basename、pidfd 結果及 errno、exit／wait／reap 與最新 census。避免輸出完整 argv 與環境。用同一 start identity 串起出現、歸屬核驗、退出與回收事件，標示 reparent 前後的父程序。保留原有的清理確認條件。

## 4. 修正位置、選項、風險及驗收

SYP-778 中央 Lock 以選定 commit／工具摘要綁定入口。現有 `consumer/workflows/central-lock.yml:98–122` 執行選定入口，`consumer/central-lock-check.py:94–118` 直接以 Python 啟動 `Invoke-CentralLockCheck.ps1`。後者在 `scripts/consumer/Invoke-CentralLockCheck.ps1:58–70` 重用 `Invoke-GateCredentialScopedPreparation` 和同一 resolver／native 程序層。舊 `consumer/bootstrap/Invoke-PinnedAuthority.ps1` 已由中央歷史提交 `4e78e4d` 移除，舊下游 template 在 `consumer/workflows/consumer-gate.yml:164–181` 仍顯示歷史呼叫方式。因此，兩條路徑應共用 acquisition 與 native 修正，舊 supervisor 的包裝層修正則僅供 pin 過渡期。

| 問題／適用路徑 | 修正位置與選項 | 風險與驗收 |
| --- | --- | --- |
| Pester／新舊共用 | **中央 acquisition** 在實際 resolver 程序內先驗 repository/provider。只有確認預設登錄缺失時，以受控 runner 設定初始化預設 PSGallery，重讀並驗原核准 endpoint。區分登錄、provider 初始化、傳輸與版本／payload 錯誤。僅對確認為暫時性傳輸錯誤做有界重試，沿用同一來源、版本與完整性要求。 | 初始化可能有使用者設定寫入及權限差異。使用隔離 runner 設定。驗缺登錄可恢復、錯誤 endpoint 立即拒絕、`6.2.0` 不合法 payload fail-closed 及傳輸重試上限。參照 resolver `3215–3251`。 |
| Pester／新舊共用 | **共用 action＋下游 template** 可在受保護且能代表實際 resolver 的環境做 preflight。既有 action 的 Pester 模式是中央 CI 的 `4.10.1`／`5.9.0`，且已找到模組時可略過登錄分支。若要供應 consumer，增加 gate 專用檢查或依 policy 提供已驗 payload。可快取核准版本的套件內容或使用中央核准鏡像，仍在 run-owned 目錄驗閉包與 manifest。 | 驗 action 選定的外層 `pwsh` 與 gate 內 `pwsh` 若不同時仍能偵測實際問題。套件 cache 命中只代表內容存在。若改成離線鎖定版本，須由中央明訂它和現有 `latest-stable` 的關係，避免偷偷接受過期版本。鏡像須中央明確核准並保留來源與雜湊驗證。現有 action 見 `.github/actions/runner-prerequisites/action.yml:3–15, 29–35`、`scripts/ci/Initialize-Runner.ps1:227–255, 514–515`。 |
| skill-tools／新舊共用 | **中央 acquisition** 先讓 timeout 包含安全的階段標籤、elapsed、cache 命中與診斷。只對已分類的暫時性下載錯誤重試，使用相同核准 URL 與已凍結的 integrity，重試共用剩餘預算。針對可證實的重複 metadata 請求，考慮以單一一致的解析結果取得版本和 integrity。 | 盲目重跑整個 `npm ci` 會消耗預算，也可能掩蓋 registry 或本機程序問題。若重試 lock 之前的 metadata 查詢，凍結後不可重新選版本。驗慢請求、空 stderr、暫時失敗、永久失敗和不同 timeout phase，確認篡改、policy、TLS 信任錯誤均拒絕。參照 resolver `588–613, 3461–3533`。 |
| skill-tools／新舊共用 | **中央 acquisition＋共用 action／下游 template** 可用由受保護流程產生的 npm tarball 內容快取，按 registry、lock digest、Node/npm、OS／架構及 policy digest 索引，導入新的私有 cache／prefix，重驗 lock、全部 integrity 與安裝閉包。若採鏡像，中央更新核准 registry、lock URL 驗證與來源證明，並使用 lock 綁定相同套件 bytes。下游只接入受信的供應來源與診斷上傳。 | 單開 `setup-node` npm cache 對 resolver 私有 cache 無效。避免共享 PR 可寫內容或直接復用 `node_modules`，避免鏡像內容差異和過期 metadata。驗冷／暖／毀損 cache、錯誤平台 key、鏡像缺檔與變造 tarball，核對完整性及 request 次數。參照 resolver `2065–2079, 2120–2129, 2593–2647, 3520–3529, 3583–3588`。 |
| Linux 程序歸屬／新舊共用的 native 層 | **中央 `UnixProcess.cs`／`OwnedProcess.cs`** 保留 fail-closed。先量測是哪條 root／parent 證據失效，依證據選擇更早登記子程序身份、保留經驗證的 root／parent identity 與 wait/reap 證據，或以受控 launcher／握手在父程序退出前建立可驗證的歸屬。Linux 若評估專屬 cgroup，須證明建立、成員歸屬與清空，在對應 runner 驗證權限。**共用 action** 可提供 Linux capability preflight，**下游模板** 可回傳有界診斷。 | 單靠 PID 或 PGID 快照、額外 sleep 或整 job 重試均無法證明清理。過早回收 root 可能失去群組錨點，另一個 waiter 可能帶走退出狀態，cgroup 則受 hosted runner 權限限制。驗 fork/orphan、正常及逾時退出、PID 重用、觀測拒絕、保留無關子程序，並要求受控程序已終止／已回收與 capture 完整關閉。參照 `UnixProcess.cs:881–979, 1090–1105`、`OwnedProcess.cs:533–538`。 |
| Linux supervisor／僅舊 pin | **中央歷史 bootstrap／supervisor＋舊 workflow** 若仍需維護舊 pin，可在 `ConsumerBootstrapSupervisor.psm1:171–199, 234–245` 的失敗路徑保留去敏的 process receipt，並在舊 template 將其納入 evidence artifact。舊入口只負責綁定與移交，不在下游複製 acquisition 或把失敗轉成成功。 | 只增加可觀測性，仍要求已確認清理。驗舊 job 失敗時同時保留原錯誤與診斷。新 Lock 沒有呼叫這層 supervisor。若要新路徑也具備外層程序樹清理證明，修選定 check 的 launcher／診斷交接，內部 resolver／validator 的 native ownership 修正仍共用。 |

## 5. 本機離線最小測試設計

以下為設計及驗收條件。以隔離、無外部網路的本機測試目錄與既有 fixture 執行。Linux 原生程序驗證使用可讀 procfs 的本機 Linux VM；macOS 原生 deadline 行為使用本機 macOS。PowerShell mock 與合成程序觀測可先測控制流。

1. **Pester repository 缺失。** 沿用 `tests/standard-validation-resolver-hardening.Tests.ps1:2099–2161` 的 resolver/harness，mock `Get-PSRepository` 拋出找不到 `PSGallery`。驗 `Find-Module` 和 `Save-Module` 呼叫數都為 0，並用既有 gate resolver seam 驗外層錯誤帶 `pester`。另用假 provider／本地靜態模組 fixture 演練首次缺登錄、受控補登錄後讀回、錯 endpoint、錯版本與錯 payload。重試測試只在模擬暫時性傳輸錯誤時增加呼叫數，並核對原有期限與來源。
2. **npm 逾時及冷／暖快取。** 用假 npm／Node 或在 resolver 測試 harness 中攔截 `Invoke-CheckedCommand`。`config` 與 `view` 回傳核准 registry、固定穩定版本及合成 SHA-512 integrity。各次只讓 `view`、`install --package-lock-only`、`ci` 或 `node … --help` 其中一個階段停滯，所有前置階段照下列方式完成。所有 npm 操作由 fixture 接管。

   - `install --package-lock-only` 成功時，解析 argv 的 `--prefix`，在該目錄寫入會通過 `Get-NpmLockIdentity` 的 `package-lock.json`。根套件版本、integrity、`bin` 及依賴閉包要與前置輸出及核准 registry 規則相符。resolver 丟棄命令 stdout，從磁碟驗證 lock 後才呼叫 `ci`（`scripts/Resolve-StandardValidationTool.ps1:3501–3527`）。
   - `ci` 成功時保留 lock 原始 bytes，建立 `node_modules/skill-tools/package.json`（名稱、版本及唯一 `bin` 與 lock 一致）、`bin` 所指的入口檔、平台對應的 `.bin/skill-tools` 或 `.bin/skill-tools.cmd`，並讓 `npm ls --all` 成功。若跑未改動的 resolver，另放入符合固定版本與 pre-patch 雜湊的 `@skill-tools/core` 檔案；只測 deadline 控制流的 harness 可 stub `Invoke-SkillToolsCorePathPatch`，保留其餘檔案檢查（同檔 `3306–3374, 3528–3583`）。
   - 把停滯命令交給 `Invoke-PlatformPreparationCommand` 以短 deadline 執行本機安靜程序。先跑無故障對照，確認到達 `--help`。逐次核對 fixture 的階段紀錄、`execution deadline`、已確認清理及後續階段未執行。修正後再驗錯誤含階段標籤。另用直接子程序已退出但 capture 尚未停止的 fixture 驗 `output` 分支。記錄各命令的 `NPM_CONFIG_CACHE` 及模擬讀取計數，核對同次呼叫共用 cache、現行第二次呼叫從冷快取開始，以及受控暖快取才復用 bytes、損壞內容會被拒絕。既有短時 gate seam 見 `tests/consumer-source-gate.Tests.ps1:2046–2147`。
3. **Linux 歸屬競態與不變條件。** 直接擴充 `tests/platform-runtime.Tests.ps1:1853–1870` 的 `UnitT260`。固定 census 先發現候選，再讓 root pidfd probe 回 ESRCH 且沒有有效 parent 證據。驗候選 fd 關閉、候選未進 `owned`、不對候選發終止訊號、最終清理不成立。同一 fixture 加已綁定並留有可信 exit/reap 證據的正向案例，以及 PID 重用、EPERM 或 census 不完整的負向案例。在本機 Linux 再用 pipe/barrier 控制 parent 先退出與子程序暫停，收集原始及 reparent 後的關係，驗已知樹回收、無關程序仍存活、診斷與結果一致。任何仍有 uncertainty 或 capture 未關閉的案例應失敗。
4. **新舊入口路由。** 使用本機凍結的 authority 與合成 repository／run 資料，從舊 pin 的 supervisor seam 與選定的中央 Lock check 各跑同組 Pester／npm 故障。先在各入口可見的環境將 `CONSUMER_GATE_POWERSHELL_METADATA_URI` 指向 `http://127.0.0.1:<port>/metadata`，每次執行重新啟動既有 `tests/fixtures/consumer-gate-http-fixture.ps1` 的 `success` 模式。fixture 回傳穩定版本 `7.99.1` 的 metadata、該平台與架構預期的資產名稱及 `hashes.sha256`。將 `AssetSha256` 設為 `/asset` 回傳 bytes 的 SHA-256。現有 `/asset` 回傳 `fixture archive`，測試須同時設定 `CONSUMER_GATE_RUNTIME_SOURCE_ROOT` 與 `CONSUMER_GATE_RUNTIME_EXECUTABLE_RELATIVE_PATH` 指向本機可執行的 PowerShell fixture，以通過資產雜湊驗證後的 runtime 供應。若也要覆蓋實際解包，以同一 loopback 介面提供相符的平台封存檔與雜湊，清除 runtime source override。見 `tests/fixtures/consumer-gate-http-fixture.ps1:28–32, 44–62`、`scripts/consumer/ConsumerGate.psm1:179–183, 194–255, 395–405`、`scripts/consumer/Invoke-CentralLockCheck.ps1:58–70`。

   舊 supervisor 依 phase 白名單重建子程序環境，測試須在 harness 的子程序環境 seam 注入上述 fixture 變數，以及 `CONSUMER_GATE_EVENT_LOG_PATH` 和需要的 `CONSUMER_GATE_RESOLVER_SCRIPT_PATH`。中央 Lock check 可在本機直接帶入同組變數，保留 WorkRoot 供讀回（`consumer/consumer-gate-interface.json:4–14`、`scripts/consumer/ConsumerBootstrapSupervisor.psm1:123–134, 161–164, 182–184`）。先確認兩路都記錄 `runtime-installed` 並寫出 runtime receipt，再驗 resolver 故障。npm 案例先由 resolver seam 以本機 fixture 讓 `pester` 與 `skill-validator` 產生可讀的成功收據，再將 `skill-tools` 交給上一個測試的 resolver harness（`scripts/consumer/ConsumerGate.psm1:173–177, 258–274, 302–319, 395–405`）。核對兩路的失敗階段、退出狀態及缺少成功 leg receipt，並分別檢查舊 supervisor 和新 launcher／native 層的診斷。整組案例只使用 loopback、本機工具與靜態資料。

最小測試可驗證候選機制是否產生相同訊息，以及修正後的行為。歷史 run 的實際 npm 子命令、網路成因及 PID 6102 的身分仍未確認。要歸因到當次執行，須取得可連回同一 run／job／attempt 的命令階段與傳輸紀錄，或足以核對 PID、start identity、父程序及退出時序的事件。現有 macOS 日誌只提供期限、空 stderr 摘要與 resolver 名稱，Linux 日誌只在歸屬錯誤中列出 PID。見 [`run-47172907401-failed.log:554`](evidence/run-47172907401-failed.log#L554)、[`:1169`](evidence/run-47172907401-failed.log#L1169)、[`:1202–1204`](evidence/run-47172907401-failed.log#L1202)。
