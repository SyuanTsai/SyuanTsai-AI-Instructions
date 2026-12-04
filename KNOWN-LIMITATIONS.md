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
