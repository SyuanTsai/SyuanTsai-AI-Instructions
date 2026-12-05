# SYP-794 已知限制

| 限制 | 重現 | 影響及本次範圍 |
| --- | --- | --- |
| 舊 Linux authority run 曾出現 `owned-attribution-lost` | 查閱本機證據 `.evidence/ci-logs/baseline-job-142614860677.excerpt.log`，或重跑同一基準的 Linux authority gate。 | 程序清理失敗可讓 authority gate 回報失敗。證據來自 SYP-794 前的基準，runner 前置檢查與 ConPTY 修改不涉及該程序歸屬生命週期。 |
| Linux immutable inode flags 覆蓋取決於檔案系統與 runner capability | 在缺少 `CAP_LINUX_IMMUTABLE` 的檔案系統暫存路徑執行既有 `chattr +i` fixture。 | 既有測試按真實 capability 決定是否註冊該條件式案例。共用檢查供應 `chattr`，強制開放 kernel capability 會改變 runner 權限模型，因此完整 immutable flag 案例仍需具對應能力的驗證環境。 |
| 首次 checkout 本身需要可用的 Git | 在尚未 checkout 中央來源、且 runner 缺 Git 的環境執行需要歷史的 checkout。 | repo-local action 要等來源可用後才能執行。使用本機 action 的 job 需由 image 提供 checkout 所需的 Git。已發布的 action 可由其他 workflow 以 immutable commit 引用，並在其 checkout 前補齊 Git。 |
| jq 的固定 JSON 探測 | 執行 jq 版本檢查並解析固定 JSON，核對結果與退出碼。 | 探測範圍僅涵蓋當次 JSON 解析，PATH 上的特殊包裝程式或其他 jq 操作需要由使用端驗證。 |
| 套件管理員的版本固定範圍 | 在缺少原生工具的 runner 觸發 apt、Homebrew 或 Chocolatey 補裝，查看安裝與前置檢查輸出。 | Portable PowerShell 與可固定的補裝版本依既有 release pin 選定。部分系統套件、編譯依賴及其遞移依賴由套件來源決定，輸出會記錄實際安裝或選用的版本。 |
| Windows bootstrap 需要可啟動的內建 Windows PowerShell 5.1 | 從系統移除或停用 `%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe` 後執行 action。 | Windows action 直接從系統目錄啟動安裝程式，`test-host` 檢查會在需要時補齊 PATH。內建執行檔本身無法啟動時需先修復 runner image。 |
| 本機完整 trust-anchor 驗證受暫存路徑和程序能力限制 | 將測試暫存限定在 Git worktree 的 `.tmp-test/`，或在缺少 Windows `owned-process` capability 的環境使用正式 shard。 | 有金鑰輸出的案例需要 worktree 外的測試暫存，`InterT35` 需要正式 shard 的程序能力。 |
| 本機 authority 測試的 runtime 路徑隔離與暫存目錄 | 將測試暫存限定在同一 worktree 的 `.tmp-test/` 並執行普通 authority 測試。 | SkillSpector 來源收據案例需要 runtime 在候選根目錄外。Windows 的工具安裝暫存需允許 `CreateFileW`，並滿足既有 Python venv 路徑長度預算。 |
| Windows 沙箱的 setup 與 trust-anchor 原生目錄保護 | 使用 Git 工作樹外的 `.tmp-test` 在 Windows 沙箱執行兩份測試。 | 基準與修正版的 setup 都出現 `OpenDirectoryGuard` 錯誤。本機 trust-anchor 的 `InterT35` 因 `directory-lease` 不可用而失敗，同一案例在 PR #216 的 CI 通過。測試數與 CI 比對見 [SYP-794-CI216-RESULT.md](SYP-794-CI216-RESULT.md)。 |

## SYP-794 FIX2

| 限制 | 重現 | 影響及範圍 |
| --- | --- | --- |
| 本機只能模擬 Linux 候選程序消失、回收與後代接管的時序。 | 在 Windows 離線沙箱執行 `UnitT267` 的 syscall 替身，覆蓋 A 消失後 B 才出現、以及 B 全程被 `hidepid=2` 隱藏的觀測。沙箱的 WSL 查詢回報 `Wsl/E_ACCESSDENIED`。 | 本機已驗證收據和清理判定。真實 Linux 核心的 `/proc`、pidfd、subreaper 和回收時序，以及 PR #217 shard 01、04 的實體清理結果，仍待 Linux runner 驗證。 |
| 候選已回收後，後續清冊和 subreaper 探測皆須能確認清理。 | 讓後續清冊的新 PID 讀取 stat 時回報 `EACCES` 或 `EPERM`，或在同一 supervisor 留下一個無關子程序。 | 拒讀或子程序仍存在時，清理維持失敗，即使程序與 workload 無關。這項保守判定只適用於候選已證明由其他等待者回收，且後代清理仍待確認的路徑。 |
| 長時間執行的收據保留最近 256 筆候選事件。 | 在同一 lease 中產生超過 256 筆提名、綁定和權威複查事件，或執行 `UnitT268`。 | 較早事件會被捨棄，`CandidateEventsDropped` 顯示捨棄數。診斷的容量上限獨立於程序歸屬與清理判定。 |
| Windows 沙箱缺少實體 shard executor 的 `owned-process` 能力。 | 執行 `unix-core-shard.Tests.ps1` 的 `UnitT06_runs_two_files_through_the_real_executor`。兩個 fixture 均在 `prepare-executor` 結束。 | 本機無法驗證實際子程序啟動與逐檔收據的整合。18 個 shard runner 替身案例通過，Linux 程序判定由 syscall 回歸涵蓋。 |
| pidfd 替身對同一 PID 回傳相同 fd，關閉後的探測也未回傳 `EBADF`。 | `tests/platform-runtime.Tests.ps1` 第 1116、1124 行以 `pid + 1000` 指派 fd，關閉時只記錄 fd。`UnitT267` 第 2043–2071 行分別斷言探測與關閉都發生，未驗證先後。 | 若日後改成先關閉原 fd 再做退出探測，測試仍可能通過。唯讀複核已確認目前的清理判定會先保留原綁定 fd，完成 signal 0 與 `waitid(P_PIDFD, WNOWAIT)` 後才關閉 fd。受查程式位於 `scripts/platform/UnixProcess.cs` 第 362–397、1111–1125、1245–1277 行。 |

| 證據缺口 | 影響及待確認項目 |
| --- | --- |
| Linux run 46703686934 在 `.evidence/run-46703686934-failed.log` 第 524–530、550–560 行記錄 PSGallery 名稱解析失敗。缺少當時的登錄、provider 和 runner 設定快照。 | 登錄修復限於明確的來源缺失。須用相同 runner image 與 gate 選定的 PowerShell 確認 PackageManagement 錯誤分類及登錄後的 endpoint。 |
| macOS run 47172907401 在 `.evidence/run-47172907401-failed.log` 第 1168–1204、1282–1294 行記錄 300 秒期限與空 stderr。缺少確切子命令、傳輸狀態和當時的 tarball 清冊。 | 退避與內容快取處理可分類的取得失敗。最新版和依賴 lock 仍向核准 registry 解析，快取只供應 lock 綁定的 tarball。私有工作目錄採盡力移除，歷史資料無法證明清理成功。 |
| 快取第二版需要發布時的內容 SHA-256。 | 首次使用第二版會重新取得工具。快取 SHA-256 用於檢查保存內容，Pester payload 與 npm tarball 仍各自以中央核准雜湊或 lock integrity 驗證。 |
| npm 本機回歸使用模擬錯誤診斷、loopback registry 和真實離線 tarball。 | 本機真實 npm 已覆蓋 optional tarball 首次 HTTP 503 後第二次 GET 成功，以及兩次均為 503 時拒絕缺件。Hosted runner 的 HTTPS 延遲與驗證挑戰仍待 CI 驗證。單一請求若用盡 300 秒共用預算，resolver 會回報取得失敗。 |
| Linux `libc = null` 的平台資料在本機由測試提供。 | `/usr/bin/ldd` 可讀但無 musl 或 GNU C Library 標記時，npm 與 resolver 會排除帶有有效 libc 條件的 optional 套件，以及只由排除分支需要的 optional 相依套件，允許快取發布與還原。仍待以 Linux hosted runner 跑實際 libc 探測。 |
| Optional engine 相容性使用本機 npm CLI 隨附的 `npm-install-checks`。 | 冷安裝與快取還原依目前的 Node 與 npm 版本及 npm 的 semver 規則排除不相容的 optional 分支。若 npm CLI 的套件位置或相容檢查無法載入，resolver 會回報探測失敗。 |
| Windows 的 entry-point binding 測試需要可建立長路徑的 Git fixture。 | 本機 checkout 下的 `.tmp-test` 即使縮短子目錄，仍可在複製 Git 物件時觸發 `Filename too long`。正式 runner 在較短的暫存路徑驗證。 |
| Linux run 47172907401 在 `.evidence/run-47172907401-failed.log` 第 550–555 行只記錄 PID 6102 歸屬無法確認。 | 仍需實際 Linux 的 fork、reparent、wait／reap 與 pidfd 時序，才能判定歷史 PID 的身分。若目前的 root／parent 證據不足，gate 仍失敗。本機程序 fixture 驗證合成觀測與結果。 |
| 選定的中央 Lock launcher 對執行環境採白名單，暫存目錄會隨執行結束清理。 | 離線測試在 resolver 邊界驗證取得，並以 Python 子程序驗證 launcher 的 cache 路徑交接。完整 launcher 故障注入與診斷保存仍需具備中央 Lock fixture 的 CI job。 |
| 本機 `.tmp-test/` 位於被測的 authority checkout 內。 | Resolver suite 的既有 `UnitT34` 在本次與同樣配置的基準 `65fc948` 都觸發 artifacts 路徑隔離。正式 runner 的暫存目錄位於 checkout 外。 |
| 本機 Windows 測試工具與 Git fixture 的限制。 | Pester 4.10.1 本機模組缺少 PowerShellGet metadata，四個 Pester runtime 安裝案例在基準和本次均失敗。Ordinary authority 的 `UnitT50_rejects_dirty_candidate_without_development_opt_in` 在測試從基準 commit 建立乾淨 snapshot 的準備步驟即回報 Git 刪除狀態。這些案例待正式 runner 重跑。 |

## SYP-802

Linux 候選清理期限以 `waitid` 回傳 `ECHILD` 後讀取的 UTC 觀測時間判定。若執行緒在 syscall 回傳後、讀取時鐘前暫停至期限，該次清理仍會被保守判為逾時。Windows 的 `UnitT267` 使用 syscall 與時鐘替身驗證期限邊界，實際 Linux 核心時序仍待 Linux runner 驗證。

Windows 沙箱無法完成需要原生程序隔離的驗證。完整 platform runtime 測試在 `b70d843a` 基準與修正版均重現 `owned-process` 不可用、子程序輸出驗證失敗及擷取超時。信任錨點的私有金鑰測試要求在 Git 工作樹外建立暫存，本次僅能在工作樹內執行。

## SYP-778 public reader

| 限制 | 重現 | 影響及範圍 |
| --- | --- | --- |
| 四個來源庫（Skill-General、Skill-Code-Collaboration、Skill-Atlassian-Ecosystem、Skill-Knowledge-Content）的 `scripts/central_lock.py` reader 副本仍要求 private。 | 在 public 來源庫執行仍使用舊 reader 的中央 Lock workflow。 | 舊 reader 仍會拒絕 public repository。四庫副本將在階段 C 切換 PR 時同步修改。 |
| Fork PR 一律被中央範本的 reader 拒絕。 | 從 fork 對 `main` 開啟 PR。需要受保護 Environment 的 jobs 會跳過，直接呼叫 reader 則回傳 `fork-pull-request`。 | 外部貢獻者的變更需由維護者改以同庫分支重開 PR，才能執行 Central Lock 檢查。 |
| 本機 Pester 6.2.0 無法執行既有的 `UnitT983` 斷言。 | 停用 TestRegistry 後，以 Pester 6.2.0 執行 `Consumer central Lock Standard contract.*`。基準已使用相同的 `Should Be` 語法，該斷言回報 `ParameterBindingException`。 | 案例驗證路徑表達式的 cast 語意。中央 Lock 准入與 workflow 的五個相關 Pester 案例均通過。 |
