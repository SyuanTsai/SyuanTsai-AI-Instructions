# SYP-794 FIX2 下游 consumer gate 準備穩定性

**未提交。** 沙箱拒絕建立 Git worktree 的 `.git/worktrees/fix2/index.lock`，變更留在 `ci/consumer-gate-prep-stability` 工作樹。HEAD 與來源分支 `ci/runner-prereq` 均為 `65fc948`。

## 修正

- **Pester。** 在實際 resolver 程序遇到明確的 PSGallery 未登錄錯誤時，初始化預設登錄並重新驗證 endpoint。可辨識的暫時性傳輸錯誤最多嘗試四次，退避 2、4、8 秒。快取依核准版本與 payload SHA-256 分隔。命中後仍重新解析最新穩定版本，將內容複製到當次私有安裝目錄，驗證核准 payload、manifest 與包含 `PSGetModuleInfo.xml` 的完整快取 SHA-256。
- **skill-tools。** Resolver 統一管理 npm 重試與退避，涵蓋明確的暫時性傳輸錯誤及 HTTP 408、420、429 和所有 5xx。npm 回報 `FETCH_ERROR` 時，需有明確的網路逾時訊息才能重試。每次 fetch 使用共用 300 秒期限的剩餘時間，因此冷快取下第 130 秒回傳的有效 metadata 可以在第一次請求成功。先驗證本次 registry metadata 和 lock，再由 lock SHA-256 選擇快取。匯入私有 npm cache 的 tarball 必須符合 lock 的 SHA-512 與發布時的內容清冊，包含當時已取得的 optional dependency。校驗通過後才執行 `npm ci --offline`。
- **Linux 程序歸屬。** 綁定候選 pidfd 後重讀候選的身分與 PPID／PGID，重新核對當前 anchor 的 start identity 與 pidfd。已驗證的新父程序可以建立歸屬。缺少有效證據仍會回報清理未確認，且不會對該候選 pidfd 發出終止訊號。
- **Workflow。** 中央 Lock 範本從受保護的 controller checkout 接入既有共用前置 action。平台 leg 使用第二版快取路徑與 key，僅在成功的受保護 main push 儲存。中央 Lock 仍負責工具選擇。

## 變更檔案

- Resolver、程序歸屬與信任清冊：`scripts/Resolve-StandardValidationTool.ps1`、`scripts/platform/UnixProcess.cs`、`scripts/platform-runtime.psd1`、`catalog/examples/runtime-bundle-v3.example.json`。
- Runtime manifest 信任錨點：`scripts/Invoke-PesterShardProcess.ps1`、`scripts/Invoke-StandardValidation.ps1`、`scripts/StandardSemanticBridge.psm1`、`scripts/install-ai-instructions-bootstrap.ps1`。
- 中央 launcher 與範本：`scripts/consumer/ConsumerGate.psm1`、`consumer/bootstrap/central_lock.py`、`consumer/workflows/central-lock.yml`、`consumer/README.md`。
- 回歸測試：`tests/standard-validation-resolver-hardening.Tests.ps1`、`tests/platform-runtime.Tests.ps1`、`tests/skill-repository-workflows.Tests.ps1`、`tests/test_central_lock.py`。
- 交付紀錄：`KNOWN-LIMITATIONS.md`、`SYP-794-FIX2-RESULT.md`。

## 本機離線驗證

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
- 用 runner 選定的 npm 版本與可控的 HTTPS fixture 驗證 130 秒有效回應、HTTP 520 後成功、逾時輸出、退避及總期限。離線測試以模擬回應延遲與 npm 錯誤輸出驗證分類與參數。
- 在實際 Linux runner 以可控制的 fork／reparent 時序驗證終止、wait／reap、capture 關閉與無關程序保留。RCA 日誌未包含歷史 PID 6102 所需的程序事件。
- 以凍結中央 Lock 的完整 launcher 驗證錯誤傳遞與故障診斷。本機完整 Python suite 停在 frozen-attempt 整合案例，超過 20 分鐘仍未完成，已中止該次執行。表中的 Python 定向測試已完成。
- 用正式 runner 重跑 ordinary authority、resolver 與 platform-runtime suites，讓既有 Windows 原生程序測試及 checkout 外的暫存隔離案例取得 CI 結果。

## 待下游整合

- **Skill-Darktide-Translate** 及其他採用相同中央 Lock 範本的 Skill repo：將 `consumer/workflows/central-lock.yml` 投影至 `.github/workflows/central-lock.yml`，將 `consumer/bootstrap/central_lock.py` 投影至 `scripts/central_lock.py`。在受保護的 controller tree 放入同一已審核中央 revision 的 `.github/actions/runner-prerequisites/action.yml` 與 `scripts/ci/` 相依檔案，保留相對路徑。未投影 action 的 consumer 仍走 hosted-runner 前置配置。
- **仍在使用歷史範本的 Skill repo，包括這兩次失敗 run 的 Skill-Darktide-Translate 版本**：在 `.github/workflows/consumer-gate.yml` 的 Node setup 之後、`Prepare consumer gate` 之前，以可存取的已發布中央 action 完整 commit SHA 引用 `.github/actions/runner-prerequisites`，傳入 `tools: git,python,node`。歷史範本的既有合約要求 action 引用固定至完整 SHA，且該範本沒有可供綁定的已發布中央 action 座標。完成中央 Lock cutover 的 repo 採用上一項整合。
