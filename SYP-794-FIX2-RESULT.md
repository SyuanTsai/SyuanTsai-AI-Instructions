# SYP-794 FIX2 下游 consumer gate 準備穩定性

第 4 次修正基於 PR #217 的 `3d735dc4`，其 main 基準為 `e325db85`。

**未提交。** Git 暫存時，沙箱拒絕建立 `.git/worktrees/fix2/index.lock`。下列第 4 次變更保留在本機工作樹。

## 修正

- **Pester。** 在實際 resolver 程序遇到明確的 PSGallery 未登錄錯誤時，初始化預設登錄並重新驗證 endpoint。可辨識的暫時性傳輸錯誤最多嘗試四次，退避 2、4、8 秒。快取依核准版本與 payload SHA-256 分隔。命中後仍重新解析最新穩定版本，將內容複製到當次私有安裝目錄，驗證核准 payload、manifest 與包含 `PSGetModuleInfo.xml` 的完整快取 SHA-256。
- **skill-tools 重試。** Resolver 對 npm 的非零退出預設重試，最多四次，退避 2、4、8 秒。HTTP 408／420／429 依 npm 的 fetch 規則退避重試。其他 HTTP 4xx、401 的 `EOTP`／`EAUTHIP` 診斷、套件版本不存在、完整性錯誤，以及 `EACCES`、`EROFS`、`CERT_HAS_EXPIRED` 會在第一次失敗後立即回報。每次 fetch 使用共用 300 秒期限的剩餘時間，冷快取第 130 秒的回應仍可在第一次請求完成。
- **skill-tools 快取。** 依 lock SHA-256 選取快取，並保留 tarball 的 SHA-512 與發布清冊的 SHA-256 驗證。所有冷安裝都在 `npm ci` 成功後驗證私有 npm 快取的 tarball。若有 `RUNNER_TEMP`，resolver 會準備並發布共用快取。暖快取在 `npm ci --offline` 前驗證。只有 lock 標為 optional，且 `os`、`cpu` 或 `libc` 排除目前平台的套件，才可缺少 tarball。依 npm 的判斷，未偵測到 libc family 的 Linux 也會排除帶有有效 `libc` 條件的 optional 套件。其餘缺件會回報套件路徑並中止。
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
- 用 runner 選定的 npm 版本與可控的 HTTPS fixture 驗證 130 秒有效回應、暫時性傳輸和 HTTP 錯誤、退避及總期限。以適用於平台的 optional tarball 注入 HTTP 503，核對 npm 略過下載後 resolver 回報缺件，且沒有發布快取。離線測試覆蓋模擬錯誤輸出、真實 tarball 和 npm 離線安裝。
- 在實際 Linux runner 以可控制的 fork／reparent 時序驗證終止、wait／reap、capture 關閉與無關程序保留。RCA 日誌未包含歷史 PID 6102 所需的程序事件。
- 以凍結中央 Lock 的完整 launcher 驗證錯誤傳遞與故障診斷。本機完整 Python suite 停在 frozen-attempt 整合案例，超過 20 分鐘仍未完成，已中止該次執行。表中的 Python 定向測試已完成。
- 用正式 runner 重跑 ordinary authority、resolver 與 platform-runtime suites，讓既有 Windows 原生程序測試及 checkout 外的暫存隔離案例取得 CI 結果。

## 待下游整合

- **Skill-Darktide-Translate** 及其他採用相同中央 Lock 範本的 Skill repo：將 `consumer/workflows/central-lock.yml` 投影至 `.github/workflows/central-lock.yml`，將 `consumer/bootstrap/central_lock.py` 投影至 `scripts/central_lock.py`。在受保護的 controller tree 放入同一已審核中央 revision 的 `.github/actions/runner-prerequisites/action.yml` 與 `scripts/ci/` 相依檔案，保留相對路徑。未投影 action 的 consumer 仍走 hosted-runner 前置配置。
- **仍在使用歷史範本的 Skill repo，包括這兩次失敗 run 的 Skill-Darktide-Translate 版本**：在 `.github/workflows/consumer-gate.yml` 的 Node setup 之後、`Prepare consumer gate` 之前，以可存取的已發布中央 action 完整 commit SHA 引用 `.github/actions/runner-prerequisites`，傳入 `tools: git,python,node`。歷史範本的既有合約要求 action 引用固定至完整 SHA，且該範本沒有可供綁定的已發布中央 action 座標。完成中央 Lock cutover 的 repo 採用上一項整合。
