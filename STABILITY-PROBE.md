# SYP-794 runner 前置檢查穩定性探測

在 `ci/syp794-stability` 的診斷 workflow 中，Windows、Ubuntu 與 macOS 各啟動五個獨立 runner job，共 15 次。每個 job 只執行共用前置檢查與工具驗證，可並行完成。

## 探測項目

| 項目 | 選取理由 |
| --- | --- |
| PowerShell 7.6.6 | 每個 job 都經過 SHA-256 驗證和解壓，Windows 使用 ZIP，Ubuntu／macOS 使用 tarball。有快取時驗快取封存檔，未命中時驗下載檔。另起的步驟同時比對 PATH 上的 `pwsh`、目前程序與 `PSHOME`，防止同版本的 image runtime 誤通過。 |
| Git、Python、jq | 重複檢查 runner image 的工具與補齊後的 PATH。Ubuntu／macOS 同時實跑 `python` 和 `python3`。macOS 的 `jq-1.7.1-apple` 曾影響版本判讀，新增的驗證可接受帶後綴的有效版本，並實跑 JSON 運算。 |
| Pester 4.10.1、5.9.0 | PSGallery 與 NuGet provider 是外部依賴，既有 CI 曾在安裝 Pester 時找不到套件。兩版都交由 action 選取、補裝及匯入。 |
| Windows `test-host` | 涵蓋 ConPTY 的原生與 managed stdin 狀態、SUBST、ACL 與原生編譯器。獨立驗證步驟會再從 PATH 啟動 `powershell.exe` 並讀回 5.1 版本。 |
| Ubuntu／macOS `test-host` | 涵蓋原生 PTY、暫存磁碟的 ACL、連結、FIFO 和檔案鎖，以及工具補齊。macOS 的 `realpath` 補齊需避免 gnubin 蓋掉支援 `chmod +a` 的原生程式。Ubuntu 冷補裝 Python 時可能用到 `libssl-dev`。 |

空 `tools` 輸入和需另外供應固定版本的 Node/npm 不在這次組合內。五次使用 runner 當下的 image 與快取狀態；缺套件才會觸發冷補裝。從 action 日誌的快取和補裝紀錄判斷當次實際涵蓋的路徑。背景見 [SYP-794 結果](SYP-794-RESULT.md) 與 [已知限制](KNOWN-LIMITATIONS.md)。

## 耗時與判讀

一般估計每個 job 約 **1–5 分鐘**。遇到下載重試或系統套件補裝，估計約 **5–15 分鐘**。Ubuntu 從來源編譯 Git 或 Python 時可能更久。每個 job 上限 60 分鐘。Summary 的耗時自 checkout 前起算到結果寫入前，以秒計，排隊、runner 初始化及 post-job 清理另計。

- 每個 job 的 Summary 有一行 runner、attempt、通過／失敗、耗時。若 runner 在輸出結果前取消或中止，該行可能缺席。
- `aggregate` 列出 15 個探測結果，接受條件是 **15/15 通過且 matrix 整體成功**。任何失敗、取消或缺項都會讓彙總失敗。若 post-job 清理在結果寫入後才失敗，個別列仍顯示探測結果，matrix 整體結論會攔下該次 run。可在 Actions 的個別 job 結論與 log 定位清理失敗。
- 失敗時依 OS 和 attempt 開啟對應 job。先確認卡在 checkout、PowerShell 封存檔、工具或 `test-host` 補齊，還是後續獨立驗證。若同平台五次都成功，表示該次 run 所遇到的 runner 與供應條件下，五次前置檢查皆通過。

## 如何重跑

診斷分支有新 push 時會啟動一輪。在既有 Actions run 選 **Re-run all jobs**，可用同一提交重測完整 15 組並取得新的彙總。YAML 宣告了 `workflow_dispatch`，GitHub 的手動新建 run 入口仍需要預設分支已有該 workflow，這個診斷分支可透過 push 的 run 重跑。

## 本機驗證與提交狀態

離線驗證涵蓋 YAML 結構、15 組結果回報，以及彙總的成功、失敗、取消、缺項與 matrix 整體失敗情境。本機 Windows 驗證使用 PowerShell 7.6.10 和 jq 替身跑通驗證步驟，另確認正式驗證會拒絕缺少 runtime 目錄和版本不符的 PowerShell。三平台 hosted runner 的結果待診斷 run。

**未提交**。沙箱拒絕建立 `.git/index.lock`，下列檔案保留在工作樹。

- `.github/workflows/syp794-stability-probe.yml`
- `STABILITY-PROBE.md`
