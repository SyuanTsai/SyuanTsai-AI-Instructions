# SYP-794 CI runner 前置檢查

中央 workflow 共用 `.github/actions/runner-prerequisites`。每個 job 依實際用途選取前置需求。檢查會記錄工具版本或能力狀態與是否補裝，補裝後會重新探測。缺少必要元件時，前置步驟會以該元件及補法結束 job。

| 適用平台 | 前置清單與供應方式 |
| --- | --- |
| Windows、Linux、macOS | 使用對應 SHA-256 驗證的 PowerShell 7.6.6 portable archive，驗證實際 step executable、PATH 與 PSHOME。每次引用從已驗證的封存檔解壓到新的 job 暫存目錄。Windows Core fixture、三平台 Standard fixture 與 Windows production smoke 的子程序都從 `SYP_REQUIRED_PWSH_HOME` 取得執行檔並再次核對版本。保留符合門檻的 Git 2.46+、Python 3.10+（Unix 驗證 `python3` 與 `python`）及可解析 JSON 的 jq。補裝後核對 PATH 選到的執行檔、版本與對應能力。 |
| Pester jobs | 固定使用 Pester 4.10.1，從 PSGallery 嘗試最多四次，間隔 2、4、8 秒。驗證唯一 manifest、實際 import 版本及 `Invoke-Pester`。Maintenance 保留其額外固定版本 Pester 5.9.0。 |
| Windows 測試主機 | 驗證 PowerShell `Add-Type`，以 .NET Framework x64 的 `csc.exe` 編譯並執行短程式，檢查 `attrib.exe`、`icacls.exe`、`findstr.exe`、`taskkill.exe`、Windows PowerShell 與 ConPTY。SUBST 使用與測試相同的 Z: 至 N: 範圍建立映射，讀回檔案後移除映射。缺少 .NET Framework 或 Windows inbox 元件時使用對應系統修復路徑。 |
| Linux 測試主機 | 驗證 util-linux `script`、PTY、`nobody`、`setfacl`／`getfacl` 實際讀寫、`chattr`、C 編譯器、暫存 volume 的 links、FIFO 與跨程序 `flock`、以及 shell 基礎工具。缺套件時用 apt 補齊。 |
| macOS 測試主機 | 驗證原生 `script`、PTY、`nobody`、`chmod +a` 的 extended ACL 寫入與讀回、Xcode C 編譯器、暫存 volume 的 links、FIFO 與跨程序 `flock`、以及 BSD 基礎工具。需要時修復工具鏈選擇，套件用 Homebrew。 |
| Path patch probe | 原有固定 Node 24.21.0 安裝步驟繼續供應 Node 與 npm，前置檢查會讀回兩者。也選用固定 PowerShell。Git 的 LF 設定移至 job 環境，使 checkout 無須先起 PowerShell。 |

比對 `.evidence/CI-PREREQ-INVENTORY.md` 與目前 repository 後，納入 inventory 列出的額外 Pester 5.9.0、Node/npm、Windows inbox helpers、Unix C 編譯器與基本命令。現行中央 workflow 的 `gh` 文字用於 policy／fixture，中央 jobs 無實際 `gh` 執行需求。`jq` 提供給 B、C report job 選取。Go 與 SkillSpector 仍由既有受保護 consumer 工具政策供應。

冷補裝固定 Git 2.51.2、jq 1.7.1 與 Python 3.12.10。Windows 使用指定版本的 Chocolatey 套件。macOS 擷取指定版本的 Homebrew 歷史 formula 並用於安裝。盤點中的 `ubuntu-latest` 已是 Ubuntu 26.04，Linux 從指定版本的上游封存檔編譯 Git 與 Python，並下載指定版本的 jq 發行執行檔。apt 供應缺少的編譯依賴與系統工具。Linux 的 PowerShell bootstrap 在解壓前會檢查並補裝 gzip。

Git 以同一執行檔初始化暫存 repository、寫入並讀回 blob，再完成既有 HTTPS helper 的離線交握。Python 用所選執行檔以 `-I -B` 載入標準程式庫並執行短程式。Unix 的 `python` 缺少或無法通過驗證時，在 job 暫存目錄建立指向已驗證 `python3` 的連結，加入 PATH 後再以 `python` 重驗，這條補齊路徑無須存取套件來源。

Windows 本機證實，pwsh 起跑後才重綁 stdin 會出現原生 console mode 正常、`Console.IsInputRedirected=True` 的組合。共用 launcher 改成在 ConPTY 裡先開啟真實 console handles，於 pwsh 啟動前以 `STARTF_USESTDHANDLES` 傳入。探測與正式 worker 都讀回原生與 managed 狀態，Windows CI 遇到不一致會失敗並指出前置環境。Trust-anchor 的正式測試及 Unix 前置探測共用終端機 launcher；既有 closed-stdin shard、redirected stdin 負向案例和 CLI 防護仍由原測試覆蓋。

## B、C 引用方式

在已 checkout 中央來源的 job，使用相對於 workflow workspace 的 action 路徑。中央來源放在子目錄時，在路徑加上該目錄。

```yaml
- name: Provision report prerequisites
  uses: ./.github/actions/runner-prerequisites
  with:
    tools: jq
```

跨庫可將 `uses` 改為 `OWNER/REPOSITORY/.github/actions/runner-prerequisites@FULL_COMMIT_SHA`，固定到已發布的中央提交。Action 總會選用已驗證的 PowerShell 7.6.6。可在同一個 job 重複引用，也可一次傳入逗號分隔的 `git,python,jq,node,pester,pester5,test-host` 子集，`node` 用於已先執行固定版 Node setup 的 job。

## 檔案清單

- `.github/actions/runner-prerequisites/action.yml` 與 `scripts/ci/` 提供固定版 PowerShell、工具補齊／驗證、套件重試及終端機。
- 原先的 Unix-only setup action 由共用 action 取代。
- `.github/workflows/` 的 `pr8-powershell-validation.yml`、`unix-core.yml`、`standards-conformance.yml`、`syp101-production-smoke.yml`、`syp86-production-lock.yml`、`skill-tools-path-patch.yml`、`validator-maintenance-producer.yml` 呼叫共用元件。
- `tests/skill-repository-workflows.Tests.ps1` 加入離線補裝、重驗、明確失敗與重試案例，與三份 workflow golden 同步驗證共用供應路徑。`tests/trust-anchor-tools.Tests.ps1` 接上同一 launcher，並將共用 PowerShell 與 C# 納入既有 harness operation inventory。
- `scripts/Invoke-PesterShardProcess.ps1` 與 `tests/standard-core-pester-adapter.Tests.ps1` 讓 Windows shard child 的環境 allowlist 只轉交啟用狀態的 ConPTY 要求。
- `licensing-scope.json` 同步納入新交付檔案。`KNOWN-LIMITATIONS.md` 記錄舊 Linux 程序清理問題、檔案系統限制與 checkout 啟動依賴。

## 第二輪修正

- 三處 fixture／smoke 及其適用的 golden 已使用共用 action 匯出的 `SYP_REQUIRED_PWSH_HOME`，並核對子程序版本。搜尋其他 workflow 與 `scripts/`，未找到固定的 `pwsh-7.6.6/pwsh.exe` 路徑。
- Windows action 以 `cmd` 和 `%SystemRoot%` 下的絕對路徑啟動內建 Windows PowerShell 5.1，並將安裝程式的退出碼傳回 runner。這讓 portable PowerShell 安裝程式能在 `powershell.exe` 尚未加入 PATH 時啟動。後續的 Windows 預檢以 `powershell.exe` 命令解析並啟動 Windows PowerShell 5.1，必要時將原生 Windows PowerShell 目錄加入 job PATH，再用相同命令重驗。Portable PowerShell 安裝程式遇到無法啟動的 image `pwsh.exe` 會記錄狀態並繼續驗證快取 ZIP。
- macOS 缺少 `realpath` 時，只發布該命令的獨立連結目錄，保留原生 `chmod +a`。apt 與修補 `realpath` 的 Homebrew 路徑會輸出套件實際版本。
- Windows 的三個 InterT82 案例一律註冊，各以關閉的 stdin pipe 啟動獨立 PowerShell 子程序。既有 Windows 互動／原生案例仍由 ConPTY 探測控制。成功時預期註冊 72 項，探測失敗時註冊 31 項。標記為必須提供 ConPTY 的 job 會由既有 inventory 測試回報探測失敗。
- Windows 重導子程序的 `Dispose()` 改由 `Invoke-TestRedirectedCliDriver` 的 `finally` 執行。同步更新既有 UnitT80 的清理清冊雜湊，保留 59 筆清理項目及逐筆刪除與錯誤移位的斷言。
- Standard authority 的 UnitT27 已改為核對兩個 authority job 在執行 gate 前選取共用 action 的 `pester`，並追蹤至初始化程式的 Pester 4.10.1 選擇及安裝。

## 第一輪本機驗證

- Python offline semantic suite 61 通過、0 失敗、0 跳過。
- Pester 4.10.1 執行 workflow 合約、Windows Core plan 與 Unix change scope，共 154 通過、0 失敗、0 跳過。涵蓋缺少 HTTPS helper 的 Git、只回報版本的 Python、jq 功能驗證、補齊失敗、重驗與退避。Git 和 Python 的新增回歸案例各自在修正前重現假通過，修正後通過。這次本機驗證只替換 Pester 模組的 `TestRegistry` 建立與清理函式，讓無登錄機碼依賴的三份測試檔能在沙箱執行。新增的 Unix `python` 連結整合案例在 Linux／macOS 執行。
- 8 份 YAML、9 份 PowerShell 腳本與 1 份 Bash 腳本解析通過。驗證 workflow 步驟依賴、3 份完整 workflow golden、預計追蹤的授權清冊與 `git diff --check`。
- 本機以已存在的 Git、Python 和 Pester 4.10.1 通過共用預檢，確認可跳過補裝並正確記錄實際版本。
- Windows 本機通過真實 SUBST 映射、讀回及清理。以替身安裝驗證 PATH 選錯執行檔及補裝版本不符都會失敗。Windows 與 Git Bash 各以本機 fixture 封存檔連續解壓兩次，通過 SHA-256 驗證並選用各次新目錄。Git Bash 另外用替身 apt 供應缺少的 gzip，確認解壓前執行補裝。
- 本機 PowerShell 7.6.10 的 Windows ConPTY smoke 回讀 `NativeTerminal=True`、`InputRedirected=False`、`UserInteractive=True`，child 退出碼為 0。另透過相同 launcher 執行正式 trust-anchor fingerprint CLI，以現產公鑰驗證 SPKI SHA-256，並通過現行 harness operation inventory 與 native registration AST。
- 對正式 shard child 環境建構函式執行四種旗標值的離線檢查。Windows 只轉交 `1`。
- 原版 Pester 4.10.1 在沙箱建立 `TestRegistry` 時收到 access denied，完整 trust-anchor suite 未完成。工作樹變更保留在 `ci/runner-prereq`。沙箱拒絕建立 `.git/index.lock`，因此無法 stage 或 commit。

## 第二輪離線驗證

本機第二輪離線重跑 workflow 合約、Windows Core plan 與 Unix change scope，155 項通過、0 失敗、0 跳過，含 Git 初始化失敗的新增回歸。Pester 4.10.1 沿用本機的 TestRegistry 建立與清理函式替身。Python offline semantic suite 61 項通過。Git Bash 的兩次快取解壓、gzip 補裝煙霧，以及 Windows 損毀 image `pwsh.exe` 後的快取復原均通過。

Windows trust-anchor 的三個 InterT82 與既有註冊盤點測試合計 4 項通過、0 失敗、0 跳過。盤點在實際 ConPTY worker 成功時回報 72 項，並用注入的探測失敗狀態驗證 31 項的路徑。ConPTY 執行正式 fingerprint CLI 的離線煙霧測試也通過。

離線煙霧測試從缺少 `powershell.exe` 的 PATH 開始，修復後實際啟動 Windows PowerShell 5.1。另以 Homebrew 替身驗證只發布 `realpath` 專用目錄及記錄套件版本。實機 macOS 的 `chmod +a` 仍待 CI 驗證。

Windows action 的入口合約在原版 `shell: powershell` 重現 1 項失敗。切換後，workflow 合約、Windows Core plan 與 Unix change scope 重跑為 155 通過、0 失敗、0 跳過。另以抽出的實際 action 步驟和本機 fixture ZIP，驗證了 PATH 缺少 `powershell.exe` 時能使用快取、匯出隨機安裝目錄，以及安裝程式失敗時傳回非零退出碼。8 份 YAML、3 份 workflow golden 與授權清冊檢查通過。

本機重跑 Python offline semantic suite 為 61 項通過。Windows 的子程序輸出讀取器另有一筆 UTF-8 解碼警告。固定 `pwsh-7.6.6/pwsh.exe` 路徑搜尋及 `git diff --check` 通過。

UnitT27 的完整測試內容離線重跑通過。普通 authority 六檔合跑在 300 秒到期前另有候選根目錄隔離、暫存路徑長度與 Windows `CreateFileW` 權限失敗，無完整通過數。另以獨立煙霧驗證 Windows 預檢能修復缺少 `powershell.exe` 的 PATH，以該名稱啟動 5.1，並發布路徑至後續 job 步驟。

最後一次完整 trust-anchor 執行在清理清冊修正前，共 43 通過、29 失敗、0 跳過。修正 UnitT80 後，以同樣的清冊函式重驗，59 筆清理項目均符合契約，118 個刪除與錯誤移位變體均被拒絕。三個 InterT82 及註冊盤點共 4 項離線重跑通過，實際 ConPTY 探測時註冊 72 項。CLI 會拒絕 Git worktree 內的金鑰與公鑰輸出，本機暫存限定在 worktree 內的 `.tmp-test/`。既有 InterT35 的正式 shard 另外回報 Windows `owned-process` capability 不可用。完整案例需要有獨立暫存目錄與該 capability 的 CI runner。

已嘗試以排除 `.evidence/`、`.tmp-test/` 及測試快取的範圍執行 `git add`。本機沙箱拒絕建立 `.git/index.lock`，`ci/runner-prereq` 的 HEAD 仍為 `b462f14`，交付變更留在工作樹。

## 待 CI 驗證

- Windows、Linux、macOS 各跑一次 cold cache 與 warm cache，另驗證 cache 內容損壞時重新下載、套件缺少補裝、套件服務短暫失敗後成功及重試耗盡後的明確錯誤。
- Windows 以 PATH 未包含 Windows PowerShell 5.1 的 runner 跑完整 action，核對安裝步驟能啟動、後續步驟選到當次 portable PowerShell，以及 `test-host` 預檢發布修復後的 PATH。
- Windows 以正式 closed-stdin shard executor 執行 trust-anchor，核對 72 項案例與零漏跑，在不同 runner instances 重複。核對 `InterT35` 的同 worker native/managed state，以及 `InterT17` 和三個 InterT82 案例的重導向拒絕行為。
- Linux／macOS 在實際 runner temp volume 上核對 PTY、ACL 與 `nobody`，並執行對應 `InterT68`／`InterT69` 與僅有 `python3` 的補齊整合測試。驗證 Homebrew／Chocolatey 的固定版本冷補裝、Ubuntu 上的 Git／Python 編譯與 apt 依賴、Git HTTPS 實際連線，以及 report job 單獨請求 `jq`。在同一 job 依序引用 `tools: git` 與 `tools: jq`，核對兩次 action 的 PATH 都指向當次驗證的 PowerShell。三處 fixture／smoke 另在冷 runner 啟動子程序，核對使用當次匯出的解壓目錄。

已知限制見 [KNOWN-LIMITATIONS.md](KNOWN-LIMITATIONS.md)。
