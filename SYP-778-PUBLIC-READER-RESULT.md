# SYP-778 public reader 驗證結果

**未提交。** 沙箱拒絕 `git add` 建立工作樹的 `index.lock`，回傳 `Permission denied`。變更保存在工作樹內。分支 `feat/syp778-public-reader` 的 HEAD 與本機 `origin/main` 均為 `b70d843a`。

## 變更檔案

| 檔案 | 變更 |
| --- | --- |
| `consumer/bootstrap/central_lock.py` | 移除三處 private 限制。首次呼叫 GitHub API 前，要求 PR head Repo ID、事件 Repo ID 與 binding 的 consumer Repo ID 一致，並重驗 API 回傳的 head Repo ID。 |
| `consumer/workflows/central-lock.yml` | `prepare`、`verify` 與 `report` 限制 PR 為同庫來源。三平台 `check` 須等 `prepare` 成功。 |
| `consumer/README.md` | 說明依 Repo ID、受保護 main 和受信任事件判定准入，以及 fork 的限制。 |
| `docs/standards/skill-repository-standard.md` | 明定可見性不參與准入，並要求 API 呼叫前、即時 PR 及 workflow job 層級驗證。 |
| `tests/test_central_lock.py` | 涵蓋 public／private、三種受信任事件、probe、fork 與 Repo ID／分支拒絕案例，並驗證沿用上游 binding 的 fork 在首次 GitHub API 呼叫前被拒絕。 |
| `tests/skill-repository-standard.Tests.ps1` | 在既有契約案例加入可見性和同庫 PR 斷言。 |
| `tests/skill-repository-workflows.Tests.ps1` | 驗證受保護 jobs 的 fork 條件、下游依賴與既有權限。 |
| `KNOWN-LIMITATIONS.md` | 記錄四個來源庫的階段 C 切換、外部貢獻者的同庫 PR 限制與本機測試限制。 |
| `licensing-scope.json` | 將本結果檔登記為 `Apache-2.0`。 |
| `SYP-778-PUBLIC-READER-RESULT.md` | 本次離線驗證與提交狀態。 |

## 離線驗證

| 指令或篩選 | 結果 |
| --- | --- |
| `python -m unittest tests.test_central_lock.GitHubAdmission`（reader 修改前） | 五個案例共回報 13 個失敗、4 個錯誤，重現 public 准入與 fork 預檢的缺口。 |
| `python -m unittest tests/test_central_lock.py` | 23 通過、0 失敗（約 611 秒）。 |
| `python -m unittest tests.test_central_lock.GitHubAdmission tests.test_central_lock.Contract tests.test_central_lock.Workflow` | 12 通過、0 失敗。 |
| `Invoke-Pester -Configuration $cfg`（Standard 與 workflows 測試檔，`Filter.FullName` 為 `Consumer central Lock Standard contract.UnitT98[01]*` 和 `Central Lock consumer workflow contract.*`，`TestRegistry.Enabled = $false`） | 5 通過、0 失敗。Pester 6.2.0 的 TestRegistry 預設初始化遭沙箱拒絕，停用該功能後執行。 |
| 同上，將 Standard 篩選擴為 `Consumer central Lock Standard contract.*` | 6 通過、1 失敗。既有 `UnitT983` 的 `Should Be` 在 Pester 6.2.0 回報 `ParameterBindingException`，已在基準 `b70d843a` 確認同一斷言。 |
| `git diff --check` | 通過。 |
| `git ls-files` 加入新結果檔，與 `licensing-scope.json` 做區分大小寫的清單比對 | 逐檔清單相符。由於 Git index 無法寫入，這項驗證將結果檔納入預期清單。 |

## 修正輪驗證

| 指令或篩選 | 結果 |
| --- | --- |
| `python -m unittest tests.test_central_lock.GitHubAdmission.test_UnitT50_rejects_upstream_head_with_copied_binding_before_github_access`（修正前） | 1 失敗。複製上游 binding 的 fork 先查詢 GitHub，才以 `consumer-identity-mismatch` 拒絕。 |
| `python -m unittest tests.test_central_lock.GitHubAdmission tests.test_central_lock.Contract tests.test_central_lock.Workflow`（修正後） | 13 通過、0 失敗。PR base 不符、事件 Repo ID 不符兩種情況皆未呼叫 GitHub API。 |
| `python -m unittest tests/test_central_lock.py`（修正後） | 24 通過、0 失敗（約 671 秒）。 |
| `Invoke-Pester -Configuration $cfg`（`Consumer central Lock Standard contract.UnitT98[01]*` 和 `Central Lock consumer workflow contract.*`，`TestRegistry.Enabled = $false`） | 5 通過、0 失敗。 |
| `git diff --check` | 通過。工作樹內的測試暫存目錄已清除。 |
| `git add -- <變更檔案>` | 退出碼 128。沙箱再次拒絕建立 `index.lock`，未提交。 |
