# SYP-794 本次 RCA 範圍外紀錄

| 項目 | 位置 |
| --- | --- |
| 既有中央 Windows Core shard 05 的 PowerShellGet 安裝 Pester `4.10.1` 時回報找不到套件。 | SYP-786-A `CI-TRIAGE.md:11`、`CI-PREREQ-INVENTORY.md:9`。 |
| 既有中央 Lock 橋接的 Pester 4 fixture／`Should -Throw` 相容性，以及 resolver／Standard 斷言。 | SYP-786-A `CI-TRIAGE.md:18, 28–36`。 |
| 既有 Windows trust-anchor 的 redirected stdin／ConPTY 案例及 runner capability。 | SYP-786-A `CI-PREREQ-INVENTORY.md:7–9, 76, 90`。 |
| 既有中央 Linux authority 基準的清理失敗及其傳遞到 Unix aggregate。主報告僅引用同型錯誤的歷史背景。 | SYP-786-A `CI-TRIAGE.md:21–24`，中央 `KNOWN-LIMITATIONS.md:5`。 |
| 47172907401 Windows Prepare 成功，之後 Validate 的 SkillSpector static analyzer 回報 failed。 | [`run-47172907401.json:1`](evidence/run-47172907401.json#L1)、[`run-47172907401-failed.log:5036–5041`](evidence/run-47172907401-failed.log#L5036)。 |
| 兩次 run 的 leg receipt 缺失、aggregate 失敗與後續 report step 結果。 | [`run-46703686934-failed.log:584,1071`](evidence/run-46703686934-failed.log#L584)、[`run-47172907401-failed.log:579,1667,5064,5160`](evidence/run-47172907401-failed.log#L579) 及兩份 run JSON。 |
