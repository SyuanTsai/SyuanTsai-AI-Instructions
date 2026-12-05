# Agent Skills Catalog contract

## Reader-first runtime contracts

Runtime bundle v3 extends v2 with an exact platform identity, a bound platform-runtime API/manifest/source fingerprint, required capabilities, and the projection-contract digest. Personal sync configuration v5 extends v4 with explicit fixed USER and PROJECT projection selections. The only operational pairing for the new generation is runtime bundle v3 plus sync configuration v5; v3+v4 and v2+v5 are mixed generations and fail closed. The production Catalog and Lock are v3. On Windows, an explicit `V3V5` writer request adopts the paired generation; `Auto` keeps fresh or existing v2/v4 installs on v2/v4 and preserves an already installed v3/v5 generation. Linux and macOS remain unavailable.

Runtime bundle v2 的 inventory digest 依執行環境的語系排序，只適用於產生該 digest 的同一環境。Runtime bundle v3 則以 path 的 ordinal 比較排序，再將每筆 `<path>\t<sha256>\n` 以 UTF-8（無 BOM）編碼後計算 SHA-256；跨平台 installer 必須使用 v3，不得以 v2 digest 作為跨環境完整性證據。

`runtime-bundle-v3.example.json` is a static JSON Schema example. Executable validation additionally requires `Assert-AiInstructionsRuntimeBundleV3 -RuntimeRoot <installed-runtime-root>` so the reader can verify `platform-runtime.psd1` at the installed runtime root, the manifest's own API/FileList/canonical inventory contract, its complete declared closure and source fingerprint, and `catalog/skills-catalog.json` as a complete Catalog v3 document. A nested or duplicate platform runtime manifest is invalid; closure paths and the source fingerprint are always resolved from the fixed runtime-root manifest directory. The bundle projection digest must equal the digest computed from the fully validated installed Catalog's `projections`; validating the JSON document alone does not establish those filesystem bindings.

Runtime bundle v3 與 sync configuration v5 只可成對啟用。Stable launcher 先以不載入 runtime code 的 inline verifier 驗證 exact inventory、manifest bytes 與 platform-runtime closure，之後才載入已驗證模組、執行 `Assert-PlatformRuntimeInventory`，並以 `Get-PlatformCapabilities -Required <bundle.requiredCapabilities>` 實測主機。Writer 的最低集合為 `directory-lease`、`file-lease`、`file-identity`、`lock`、`publication`、`owned-file-removal`、`permissions`、`directory-publication`；任一項 unavailable、平台 OS／architecture 不符、closure 無效、版本混配或 runtime baseline 不足都 fail closed，不回退 v2/v4。`Auto` 對 fresh 或一致 v2/v4 保持 v2/v4，對既有一致 v3/v5 則重新通過 gate 後保留；明確 `V2V4` 不得覆寫含 v3 或 v5 的狀態。Production Catalog／Lock 為 v3，Windows 可明確以 `V3V5` opt-in；Linux 與 macOS 仍回 `projection-runtime-unavailable`。production 不提供參數或環境變數繞過平台 gate。

`requiredCapabilities` declares the bundle's requirements. Structural validation enforces known unique names and the eight-capability minimum listed above. The operational gate then binds those declarations to the verified platform-runtime closure and calls `Get-PlatformCapabilities -Required <requiredCapabilities>` on the target host before enabling v3/v5; installer policy additionally prevents generation downgrade. Until both structural validation and the host gate succeed, the bundle must not be treated as available.

### Install transaction journal v1

`ai-instructions-install-journal-v1.schema.json` 與嚴格 reader 定義 `.ai-instructions-txn/<32-lowercase-hex transactionId>/journal.json` 的 durable intent。檔案 operation 使用 exact file state `{ exists, sha256, length, identity }`；`swap-directory` 與 `create-directory` 使用 exact directory state `{ exists, identity, inventorySha256, entryCount }`，不得互換形狀。directory inventory 是相對於該目錄根的完整樹：所有檔案（包括 `runtime-bundle.json`）使用 `/` 分隔路徑、內容 SHA-256 與 byte length；所有子目錄（包括空目錄）使用結尾 `/` 的路徑、空位元組 SHA-256 與 `length=0`。`inventorySha256` 對每個 entry 的 `path<TAB>sha256<LF>` 依 ordinal path 排序後使用 UTF-8（無 BOM）計算，`entryCount` 是全部檔案與子目錄 entry 數；reparse point、hard link 數大於一的檔案與非一般檔案必須拒絕。permissions snapshot 只描述目錄本身、不遞迴。Windows permissions 為 DACL-only `windows-sddl`，Unix 為 `unix-mode`。

Install journal family 依 `schemaVersion` 與 `owner.component` exact pairing 分流。v1 僅供 `user-reconciler`、`installer`、`updater` 與 `launcher-recovery`，既有 schema、reader 及 writer bytes 不變；repository bootstrap 使用 v2，且 owner 必須是 `repo-bootstrap`。交叉 pairing、未知 version 或未知 owner 一律 fail closed。v2 scope 綁定 repository／Git identities，operation variants 可表達 file、directory anchor、Git index、ref 與 HEAD；每個 physical target 只允許一個 terminal operation，並以 before／after 三態 CAS 執行 redo 或 undo。完整 operation list 必須在第一個 mutation 前以 `prepared` 落盤並讀回；`prepared`／`applying`／`applied` rollback，`committed` 只 roll forward cleanup。完全沒有 mutation 時不建立 journal。

USER projection coordinator 沿用 journal v1，使用 `owner.component=user-reconciler` 與固定 lock basename `update-agent-environment.lock`；lock parent 由 component 契約導出為 transaction root 下的 `.agents`。此 component 的 `generation.previousBundleSha256` 是交易開始前 USER manifest 原始 bytes 的 SHA-256（沒有 manifest 時為 64 個 `0`），`generation.candidateBundleSha256` 是 desired manifest bytes 的 SHA-256；reader 同時要求唯一且最後一筆 operation 是 USER manifest 的 create/write，並把 original/applied SHA-256 綁回這兩個 generation 欄位。transaction root 不寫入 journal；它由 journal 實體所在 `.ai-instructions-txn/<transactionId>` 的 parent lease 以 out-of-band authority 提供，reader／recovery 不得從 JSON 接受另一個 root。

Windows recovery 的權限相等不是 ordinal SDDL 字串相等：兩側 DACL 的 ACE 序列必須逐項具有相同完整 binary payload，只將每個 ACE 的 access mask 依檔案 `GENERIC_MAPPING` 展開並移除 generic bits 後比較；DACL protected（`P`）旗標也必須相同。DACL control 的 auto-inherited（`AI`）旗標不參與相等判斷，因為 publication 的低階 DACL-only 寫入會清除該資訊旗標，此為目前已知限制；`readOnly` 維度另行精確比較。Journal 仍保存未正規化的原始 DACL-only SDDL（包括 `AI`），不得以正規化值覆寫 durable snapshot。

所有 publication 都是 stage→rename，remove 是 tombstone rename，rollback 也只以 rename 搬回，因此首次 journal（包括 `pending`）已必須記錄 rename 會保留的 identity：存在的 original 具有 non-null identity；stage-rename 的存在 applied 具有 non-null identity；存在 original 的 `backupIdentity` 必須 non-null，且 reader 要求它等於 `original.identity`。`create-file` 與 `create-directory` 的 original 不存在，backup leaf 與 backup identity 皆為 null。`create-file` 的 permissions 為 null 時，Windows adapter 依 target parent 的繼承規則與 effective token 推導 create DACL，只寫 DACL 並清除 `AI`；Unix adapter 使用既有的 0600／setgid-parent 建立語意。non-null 時，Windows adapter 在 rename 前以低階 DACL 寫入將 durable snapshot 套用至 stage，並立即以 ACE 序列與 `P`（不比 `AI`）及 `readOnly` 讀回驗證；Unix adapter 同樣在 rename 前套用 `unix-mode` 的 mode，以及權限允許時的 uid／gid，再精確讀回 mode／uid／gid。任何不符都在 rename 前以 typed verification error 失敗且零 publication；rename 後兩平台僅以唯讀方式再次讀回比對，絕不寫權限，讀回不符沿用 publication recovery 語意並附 receipt，不自行 rename-back。recovery 不比對 create-file permissions，因為沒有 original 可還原。`create-directory` 的 permissions 必須為 null。已套用的 create recovery 使用 `remove-applied`。`swap-directory` 與 `create-directory` 另須 non-null `quarantineLeaf`，以便 rollback 將 applied directory rename 回交易目錄；檔案 operation 的 quarantine leaf 固定為 null。

`stageLeaf`、`backupLeaf`、`quarantineLeaf` 都是 transaction root 內的 portable leaf，套用 Unicode NFC＋invariant uppercase 唯一性；`JOURNAL` 與 `JOURNAL.*` 專供 journal store 的 `journal.json`、`journal.stage`、`journal.prev`，operation 不得使用。`targetRelativePath` 第一段不得為 `.ai-instructions-txn`。Windows 與 Unix platform adapter 對帶或不帶 journal 的 publication、tombstone removal（以及已實作的 directory move）都要求 target 必須位於 `.ai-instructions-txn` 外；只允許 exact `TransactionLease` 上未帶 `Journal` 的 `journal.json` publication，以及 transaction-private cleanup 模式。所有 target 也以同一正規化比較，彼此不得重複或形成祖先／子孫關係。Reader 另外維持 Windows 保留名稱、非法字元、尾端句點／空白、Unicode scalar 長度及孤立 surrogate 的既有可攜性檢查。

`Move-PlatformOwnedDirectory` 收到 journal 時必須同時收到與該 rename 來源對應且完全相等的 directory `ExpectedState`；取得來源 DELETE handle 後、native rename 前，仍須重新計算完整樹 state，`exists`、`identity`、`inventorySha256` 與 `entryCount` 全部相符才可搬移。沒有 journal 但有 `ExpectedState` 時也使用相同的 rename 前驗證。rename 完成後，adapter 會從目的地名稱重新列舉同一份完整 state 並再次比對；不符時回傳附有已完成 rename receipt 的 typed verification error，不自行補償 rename，由呼叫端依 journal rollback。

已知限制：完整樹比對之後、rename 之前，以及 rename 後比對到 commit 之間，被同使用者且不遵守 install lock 協定的寫入者修改目錄子項時，只能防護遵守 install lock 協定的參與者；這與 §3.4 post-check 不宣稱消除所有 TOCTOU 的取捨相同。

Journal store 更新只允許 immutable metadata 與 operation intent 完全不變；其比較依 JSON 語意遞迴處理，不受 object property 順序影響，array 維持順序，數值以 decimal 值比較。phase 依 `prepared→applying→applied→committed` 或任一非 terminal 套用 phase 轉 `rolling-back→rolled-back` 單向前進；operation state 只允許 pending／staged／applied／rolled-back 的列舉轉換。Parser 可綁定 expected transaction ID；`journal.json` 與 `journal.prev` 並存時，兩者都必須是有效且 transaction ID 相符的 file journal，並由 prev 到 current 通過上述 store transition，否則分類為 malformed。完整分類區分 `valid-journal`、`orphan-without-journal`、`malformed-journal`、`invalid-name`，而 PowerShell 5.1 可內嵌的最小 classifier 只回傳 `invalid-name`、`orphan-without-journal`、`journal-present`。只有 installer 可 recover 或 purge orphan；launcher 與 updater 遇到任何殘留都以 `interrupted-install` fail closed。一般 JSON writer 在任何 mutation 前會解析既有 symlink／junction 的 physical path；lexical 或 physical path 進入 `.ai-instructions-txn` 都會拒絕，但指向一般目錄的 link 仍可寫入。

Recovery observation 依 operation kind 使用對應 exact state，再附加 permissions 與 backup；directory backup 同樣以 inventory digest、entry count、identity 比對，檔案則以 SHA-256、length、identity 比對。對 state=`pending`、尚未 publication 的 `staged`，或 rollback 已標示為 `rolled-back` 的 operation，target 等於 original 時 action=`none`；target 的完整 state 與 D7 `applied.identity` 都相符時視為 rename 已完成但 journal 尚未更新，依整體 decision commit 或以 `restore-original`／`remove-applied` rollback。target 既非 original 也非 applied 時，如果 identity-bound backup 與 original 完全相符，表示 original 已被移走而 target 又被外部建立，整筆 recovery 必須 `refuse` 且零 mutation；如果 operation 沒有 backup leaf、backup 不存在或殘留 backup 不等於 original，則該 operation action=`none`，保留外部 target bytes，其他 operation 仍可 rollback。`remove-file` 的 target 不存在沒有 D7 applied identity，仍必須以有效 tombstone 證明 remove 已完成，不套用外部新 bytes 的例外。state=`applied` 的 operation 維持既有 rollback 與嚴格 backup 證據規則。只有 phase=`applied` 且每個 operation 都觀察為 applied 才能 commit；任何 partial 都整體 rollback，永不 roll forward。

純 plan 在產生任何 step 前會驗證 decision action 與 journal phase，以及每個 operation action 與 kind、original existence、permissions evidence 相容，並以 `retainedArtifacts[] = { sequence, leaves[] }` 明確列出因外部 target 而必須保留的 transaction leaves。若觀察到殘留 backup 但它不等於 original，該 backup 可能含不可替代的外部 bytes，因此 plan 將同一 operation 的 stage／backup／quarantine 一併列入並省略 `cleanup-transaction`；journal 會停在可由下次 recovery 以相同 evidence 安全重算的 terminal rollback 狀態，installer 以 `interrupted-install` 停止而不開始新交易。若 backup 不存在或 operation 沒有 backup leaf，original 尚未移入交易目錄；依 InterT67 相容裁決，外部 target 保留、其他 target rollback，而可由 verified candidate 重建的 stage 不阻擋 terminal cleanup。沒有 retained artifact 時，commit 先寫 `committed` 再清 artifacts；rollback 先寫 `rolling-back`，依 sequence 遞減執行 file publish/remove、directory move 或 permissions restore，且每個 target operation 後立即持久化 `rolled-back` operation state；`restore-original` 若有 original permissions snapshot，會在還原內容後先以 `Set-PlatformPermissions` 還原權限，再寫入該 operation 的 `rolled-back` state；`restore-original` 遇 target 不存在時只需將 backup rename 回 target，`swap-directory` 不需 quarantine；若 crash 發生在 target 已還原但 state 尚未更新，也會在 terminal phase 前補寫狀態。可清理的 `cleanup-transaction` 以 `Remove-PlatformOwnedDirectoryTree` 清除 transaction 目錄，呼叫端必須傳入釋放 transaction lease 前記錄的 `ExpectedIdentity`，adapter 在遍歷前以新開啟的根目錄 handle 比對，避免同名 UUID 目錄被替換後誤刪。P8 的 USER reconciler 以 scoped exception 呼叫這些 primitive；installer、launcher 與 updater 的接線仍由其各自批次完成。

拒絕錯誤使用 `SyuanTsai.AiInstructions.AiInstructionsRefusalException` 與封閉 code 清單；message 追加 `[ai-instructions-refusal-code=<code>]`，讓 ErrorRecord、inner exception 與跨程序 stderr 都可解析。typed exception 的 `Code` 優先；文字包含多個 marker 時只採最後一個，且最後一個 code 不在封閉清單時不回退較早 marker。現有 throw 尚未改接 typed exception，留待後續 wiring。

本目錄定義 AI Instructions Repository、外部 Agent Skills repositories 與目標 Repository 之間的 production 契約。Installer 與 multi-source bootstrap 直接使用這些 checked-in schemas、source pins、Catalog 與 immutable lock。共用 Skill source 只存在於 Catalog 列出的 external repositories；本 Repository 不保存副本。`Skill-Darktide-Translate`（SYP-88／SYP-92）維持獨立，不加入本 Catalog 或 Lock。

本 Catalog 的 profile 與 Skill `compatibility.platforms` 是選擇 metadata；`any` 維持既有語意，表示該 Skill metadata 未宣告額外作業系統限制，schema 與 parser 相容性不變。這些 metadata 不定義本 Repository 或消費 Repository 的本機 Agent/runtime 支援平台。本機支援範圍及 owned production Skill 的 description 要求，以 [Skill Repository Standard v1](../docs/standards/skill-repository-standard.md) 為準。

## 文件責任

| 文件 | Schema | 責任 |
| --- | ---: | --- |
| Skills Catalog | 1 (legacy read) / 2 (legacy write/read) / 3 (production) | 宣告可用來源、穩定 Skill ID、群組、profiles、compatibility、dependencies 與 lifecycle。v2 明確分離 canonical source 與單一 runtime target；v3 改以固定 projection contract 推導 target。Production v3 只宣告 `user-agents` 與 `user-claude`。 |
| Catalog source pins | 1 | 記錄維護者選定的 requested ref、完整 resolved commit 與顯示版本，供 lock generator 重現與 stale-check。 |
| Catalog lock | 1 (legacy read) / 2 (legacy write/read) / 3 (production) | 將 catalog 及每個來源的 branch／tag／commit ref 鎖定到完整 commit SHA、archive hash 與 deterministic Skill content hash。v3 另以 `projectionContractSha256` 綁定 Catalog projections，且不再保存 `targetPath`。 |
| Managed manifest | 2 (legacy read) / 3 (canonical write) | 記錄目標 Repository 實際套用的每個檔案及完整 provenance，用於 customized／unmanaged 保護與安全更新。 |
| User Skills managed manifest | 1 (legacy read) / 2 (v2/v4 write) / 3 (v3/v5 production write) | 記錄 USER projection 中由 Catalog 管理的檔案、Catalog commit、來源 pin 與逐檔 hash；未列入此 manifest 的個人 Skill 永遠視為 unmanaged。v3 另驗證多 projection parity 與 generation。 |
| Personal sync configuration | 4 (v2/v4 write) / 5 (v3/v5 production write) | 記錄 exclusions、已安裝 AI-Instructions runtime/Catalog bundle 的 canonical GitHub Repository 與完整 commit SHA、Skill selection，以及更新 mode／channel／interval；v5 另記錄 USER／PROJECT projections，兩版都不含 auto-commit 設定。 |
| Runtime bundle metadata | 2 (v2/v4 write) / 3 (v3/v5 production write) | 安裝時產生 `runtime-bundle.json`，記錄 Repository、commit、acquisition、archive hash，以及 runtime 精確檔案 inventory／hash；v3 另綁定平台、capabilities 與 projection contract。launcher 與所有 stable commands 每次執行前都必須完整驗證。 |
| Update receipt | 1 | 記錄上次檢查時間、policy、current/candidate commit、結果、archive hash 與診斷訊息；`current` outcome 的 `candidateCommit` 固定為 `null`，已解析版本由 `currentCommit` 唯一表示。 |

正式 schema 位於 [`schemas/`](schemas/)，去識別化、可通過 parser 的完整文件位於 [`examples/`](examples/)。`scripts/skills-catalog-contract.psm1` 負責 PowerShell 5.1 相容的跨文件驗證；JSON Schema 負責標準工具可讀的結構契約。

## Stable ID、rename 與 removal

- Skill `id` 使用 lowercase kebab-case，最長 64 個字元；建立後不得改作其他 Skill，也不得因目錄搬移、profile 或版本更新而改變。
- Group 與 profile 只是 metadata，不是 Skill identity。Versioned canonical source 是 `skills/<skill-id>/**` 平面結構；schema v1 只作為 legacy read 保留 `.agents/skills/<skill-id>/**` source，schema v2 以 `sourcePath`／`targetPath` 明確宣告 source 與單一 consumer projection。Schema v3 移除任意 `targetPath`，只允許契約列出的 USER／project projections，target 固定由 `<projection.root>/<skill-id>` 推導；`user-agents` 為必備 projection。Production Catalog/Lock 為 v3；尚未支援 projection 的 consumer 遇到 v3 必須 fail closed。不得把 target path 當成 source layout authority。
- Rename 必須新增新的 stable ID，並保留舊 ID tombstone：舊 entry 設為 `lifecycle.status = removed`、`replacementId = <new-id>`；新 entry 在 `aliases` 記錄舊 ID。
- Resolver 會把個人 `includeSkills`／`excludeSkills` 中的 removed ID 或 alias 遷移到 replacement stable ID；實體安裝目錄只使用 replacement ID。
- 無替代品的 removal 保留 `status = removed` tombstone，但不設定 `replacementId`；明確選取此類 removed Skill 必須 fail closed。
- Tombstone 與 alias 是遷移期設計，不是永久義務。來源 Repository 已刪除舊 Skill，且維護者決定結束遷移時，可在同一個變更中移除舊 entry 與 replacement 的 alias。移除後，個人設定若仍在 `includeSkills`／`excludeSkills` 指定舊 ID，會以 unknown Skill fail closed，使用者需改選 replacement ID。
- Stable ID、source ID、profile ID、target path 或 alias 衝突都必須停止；不得使用 first-wins 或 last-wins。

- 已退役 Skill 的舊 REPO 副本另由 shipped runtime 的歷史清冊驗證。新增紀錄前，從歷史 production Lock 核對舊來源 ID、Repository、ref、commit、路徑與完整內容 SHA-256，並用該不可變 commit 重算清冊。曾一併發行授權附件的版本也須記錄完整發行清冊。v2／v3 manifest 的來源身分、每筆路徑與雜湊都吻合後，才檢查本機檔案；未修改的副本還須通過完整樹、Git 及 USER 證據檢查才可移除。改名須驗證 USER 已安裝目前的替代版本；純退役須確認受管 USER manifest 已無該 ID。已驗證來源且本機檔案經修改或刪除的副本會保留剩餘檔案並回報，v4 writer 放棄舊受管身分；未知檔案或不完整的歷史證據仍會中止 v4 遷移。

## Profile 與 dependency resolution

Resolver 依固定順序處理：

1. 合併所有選定 profile 的 `includes`。
2. 套用個人 `includeSkills`，並遷移 alias／replacement ID；若同一 Skill 已由選定 profile 帶入，該重複項會正規化移除，且 resolver 防禦性地維持 profile 的 soft compatibility 語意。只有 profile 未選入的真正明確 include 才是 hard requirement。
3. 套用個人 `excludeSkills`，並遷移 alias／replacement ID；明確 exclude 最終優先。
4. 過濾 platform、shell 與 capability compatibility；profile 帶入但不相容的 Skill 會被移除，明確 `includeSkills` 指定但不相容則 fail closed。唯一例外是缺少的 `anyOfCapabilities` alternative set 同時包含某個 conditional dependency 的 condition 與 fallback capability，而且該 dependency 目前 required 且本身相容；此時保留 workflow Skill 供下一步加入 setup fallback。Platform、shell、`requiredCapabilities` 或無關 capability set 的失敗不可以這個例外放寬。
5. 驗證 dependencies：
   - `hard`：必須存在且相容；若被 exclude 或無法滿足，整次 resolution 失敗。
   - `conditional`：依 `condition.operator` 判斷條件，且 `fallback.capability` 不可用時才要求 dependency。
   - `recommended`：只產生建議，不自動改變 resolved set。

Conditional operator 的 production semantics：

- `available`：condition capability 有符合其 compatibility 宣告的 evidence 時成立。
- `missing`：condition capability 沒有 evidence 時成立。
- `unavailable`：目前 evidence model 中等同沒有可用 evidence。
- `missing-or-invalid`：無有效 evidence 時成立；格式不合法的 evidence 會在載入時直接拒絕。

每個 conditional dependency 的 condition 與 fallback capability 都必須在同一個 `anyOfCapabilities` alternative set 各唯一宣告一次；availability 必須以該宣告的完整 `kind`／`id`／`state` tuple 判定，不能只比對 ID。

`work-with-jira` 對 `configure-jira-api-access` 使用 `missing-or-invalid` conditional dependency。若已有核准且已設定的 `jira-cloud-connector` fallback，不強制安裝 API setup Skill。

`configure-*` setup Skills 不應直接列入一般工作 profile；它們保持 active，只有使用者明確選取，或某個已選 Skill 的 conditional dependency 在 fallback capability 缺失時才會解析進來。否則 profile include 會先把 setup Skill 加入 resolved set，讓 conditional fallback 語意失效。

`atlassian` profile 同時保留一次性發布的 `publish-requirements-to-confluence` 與 Git 文件同步的 `manage-confluence-docs-as-code`；兩者為可獨立 include／exclude 的 active Skill，不是 rename 或 replacement。Docs-as-Code 使用本機 Windows／PowerShell／Git，並包含 `configure-confluence-api-access` 的 hard dependency，使用前仍須核對實際 API 設定及精確寫入授權。

## Compatibility contract

- `platforms` 至少一項；`any` 表示沒有作業系統限制。
- `shells` 使用可判讀的 capability expression，例如 `pwsh>=7`。
- `requiredCapabilities` 中每一項都必須滿足。
- `anyOfCapabilities` 的每個內層集合代表 alternatives；每個集合至少滿足一項。
- Capability requirement 的 `kind` 為 `command`、`connector` 或 `environment`；`state` 為 `available`、`authenticated` 或 `configured`。只有 runtime evidence 可另外使用 `absent` 明確撤銷能力。
- `command` + `available` 可由本機 `Get-Command` 驗證；authentication、connector、API/environment readiness 不得由名稱猜測，必須有明確 runtime evidence。
- 只有 Skill 在任何安全路徑都無法運作時，connector 或 environment 才屬於安裝期 compatibility。若 Skill 已定義「tool 不可用時略過外部寫入並繼續本機工作」的安全 fallback，該 connector 是執行期 dependency，保留在 Skill metadata／instructions，不得放入 `requiredCapabilities` 阻止 Skill 載入。`manage-ai-memory` 的可選遠端記憶工具即採此模式。
- Runtime evidence 是 `{kind,id,state}` 的 JSON array，同一個 `(kind,id)` 不得重複。config v5 可透過 installer 的 `-CapabilityEvidence '<JSON>'` 宣告或整份取代；傳入 `[]` 或使用 `-ClearCapabilityEvidence` 會清除。未給這兩個參數但 `AI_INSTRUCTIONS_CAPABILITY_EVIDENCE` 非空時，installer 會沿用舊介面並把內容持久化到 config v5。例如：

```json
[
  { "kind": "connector", "id": "jira-cloud-connector", "state": "configured" },
  { "kind": "connector", "id": "datadog", "state": "configured" },
  { "kind": "command", "id": "felo-ai", "state": "authenticated" }
]
```

- 明確撤銷使用 `state: "absent"`；它代表該能力不存在，不會滿足任何 compatibility requirement。config 已存證據會先載入，再由本次執行的 `AI_INSTRUCTIONS_CAPABILITY_EVIDENCE` 依 `(kind,id)` 覆蓋；`update-agent-environment` 只使用合併後結果，不改寫 config。
- 後續 installer `Auto`、launcher 自動更新，以及 `update-agent-environment` Apply／VerifyOnly 都沿用 config v5 已存證據。持久化參數只接受 V3V5；V2V4 會拒絕並提示改用 `-WriterSchema V3V5`。config v4 不新增欄位。
- 全新安裝時，Catalog 明確宣告的 connector／environment compatibility 若沒有 evidence，仍採 fail-closed，不得只因 profile 被選取就假設能力可用。若目前受管 USER manifest 已管理該 Skill，完全沒有對應 `(kind,id)` 證據則代表狀態未知：Skill 會保留、照目前 pin 更新並顯示宣告／`absent` 提示，VerifyOnly 仍為 `current`。只有明確 `absent` 才移除；platform、shell、removed lifecycle、明確 exclude 及 `command` 的 `Get-Command` 判斷都不因保留規則放寬。執行期 optional dependency 仍由 Skill 自身 fallback 處理，不得偽造 evidence。

## Source acquisition、pin 與 hash contract

- Catalog source `repository` 在 schema v1 僅接受 `https://github.com/<owner>/<repository>[.git]`。這是刻意的 deterministic boundary；其他 Git host 留待後續 schema version 擴充。
- GitHub source 一律使用完整 `resolvedCommit` 的 codeload ZIP。Lock generator 與 bootstrap 使用相同 archive provider，因此 `archiveSha256` 可直接比對同一 immutable archive bytes。
- `requestedRef` 保存 branch、tag 或 commit；`requestedRefType` 明確區分類型。
- `requestedRef` 與 `requestedRefType` 是維護者在 pin 更新當下記錄的 provenance metadata，不是 runtime 的安全輸入；branch 或 tag 後續可移動，因此 `-Check` 不以目前 remote ref 反推歷史關係。PR 必須審查 pin 更新時的 ref 解析證據，runtime 與 stale-check 則只以 `resolvedCommit`、`archiveSha256` 與 `contentSha256` 為權威。
- `resolvedCommit` 必須是 40 個小寫十六進位字元的完整 commit SHA。Bootstrap 不得重新以 mutable ref 決定內容。
- `catalogSha256` 是 Catalog JSON 原始檔案 bytes 的 SHA-256。
- Lock v3 的 `projectionContractSha256` 依 projection `id` 做 ordinal 排序，逐筆串接 `<id>\t<scope>\t<root>\n`，再對 UTF-8（無 BOM）bytes 計算 SHA-256。
- `archiveSha256` 是 GitHub codeload archive 原始 bytes 的 SHA-256。
- Skill `contentSha256` 是 deterministic inventory 的 SHA-256：以 repository-relative forward-slash path 做 ordinal 排序，每行使用 `<path>\t<raw-file-sha256>\n` 的 UTF-8（無 BOM）資料串接後計算。可雜湊的 path 必須先通過 portable safe-path contract；control characters、tab/newline、colon、empty／dot segments、absolute／traversal path、symlink／reparse／special file 與 case-collision 一律拒絕，避免 inventory ambiguity。
- Manifest `sha256` 是實際套用到 target path 的檔案 bytes SHA-256。
- `resolvedVersion`／`sourceVersion` 只供顯示與稽核；重現性仍以完整 commit SHA 與 hash 為準。

所有來源必須先下載、驗證並完成 staging，之後才可寫入目標 Repository；任一 pin 或 hash 無法驗證時不得留下部分 desired entries。

Executable contract 與 JSON Schemas 採相同的 strict object／scalar boundary：Catalog、source pins、Lock、manifest、config 與其巢狀物件都拒絕未知 property；SHA、commit、enum 與其他 scalar 欄位不得以 singleton array 透過 PowerShell coercion 混入。Manifest 的 `artifactType` 必須與路徑 family 一致，`instruction` 不得宣告 `.agents/skills/**` ownership，`skill` 則必須維持同一 stable ID 的 flat Skill path。非 conditional dependency 也不得帶入 `condition` 或 `fallback`。

Production acquisition adapter 只為組合前所需的 `SKILL.md` identity、description、metadata 與 non-empty body 實作 fail-closed lexical subset；它不宣稱是完整 YAML conformance authority。完整 frontmatter type／syntax contract 仍必須由 Standard v1 指定的 safe YAML formal validators 執行；subset 無法明確接受的 YAML scalar、tag、duplicate key 或複雜形態一律拒絕，不得以 PowerShell coercion 猜測。

## Managed manifest v2/v3 and user Skills provenance

REPO managed manifest v4 是 projection-aware 契約：Instruction entry 以 `host` 綁定 Codex、Copilot 或 Claude 的受限 target，並記錄 `rendererId`／`rendererSha256`；instruction license target 同樣依 host 綁定，只接受各 host 自己的 `.codex/ai-instructions-licenses/`、`.github/ai-instructions-licenses/` 或 `.claude/ai-instructions-licenses/<sourceCommit>/` namespace，不從其他 host namespace 推論 ownership。Claude license target 一律必須包含 40 字元 `<sourceCommit>` segment；Codex 與 GitHub 為相容既有 manifest，仍可省略該 segment。Skill entry 只允許已宣告的 project projection，且同一 Skill 在所有選定 projection 必須維持相同相對路徑、內容 hash 與 provenance。Bootstrap 只有在 runtime bundle v3、sync config v5 與一致的 Catalog/Lock v3 通過 reader gate 後才寫 v4；legacy v2/v4 路徑仍維持 REPO manifest v2/v3，production 預設 writer 不在本階段翻轉。

legacy v2/v3 第一次升級為 v4 時，若 customized 或 staged Instruction 因保護而保留原 bytes，entry 必須使用 `retention: "legacy-preserved"`、`rendererId: "legacy-unrendered"` 與 `rendererSha256: null`，表示舊 bytes 沒有可驗證的 renderer provenance。這個 retention 標記是 sentinel 的唯一保留依據：不得附在真實 renderer entry，也不得在 v4→v4 流程新產生；既有 sentinel 只沿用，drift／customization 仍只比較內容 hash。下次正常重寫或現有內容已等於 render 結果時，writer 會移除 retention 並改記 `build-ai-instructions` 與 renderer SHA-256。legacy target 若無法唯一推導 host，升級必須以 typed `closure-invalid` fail closed。

`Assert-ManagedManifest` 只驗證 manifest 文件本身。REPO Skill entries 與 Lock 的綁定，以及 Instruction entries 與 renderer 的綁定，均由 P9 projection-aware bootstrap 負責；P6c 不提供這些信任邊界，也不得把單獨通過 v4 文件驗證視為可 mutation 的 ownership evidence。

新 consumer manifest 只記錄 Instructions 及其 metadata。既有 v2/v3 Skill entries 僅用於保護與精確遷移舊 REPO 副本；generic stale-prune 不得清除它們。v1 沒有逐檔來源 ownership 的 Skill entries 保留，不推論式升級為可刪除副本。缺少／無效 USER、額外檔案或 tracked/staged 任一證據缺口都保留完整 Skill；共用 Skills 的唯一安裝／更新入口是 USER reconciler。獨立專案 Skills 與其他合法 host projection 不受此 consumer 契約禁止。

每個 `files[]` entry 都要能獨立回答：artifact type／ID、source Repository、requested ref、resolved commit、version、source path、target path 與套用內容 hash。legacy manifest v2 配合 legacy pins，Skill entry 的 source 與 target 都必須維持 `.agents/skills/<artifactId>/...`；canonical manifest v3 才允許 `skills/<artifactId>/...` source 對應到 `.agents/skills/<artifactId>/...` target。未知 mapping／schema version 必須 fail closed，target projection 不隨 source root 自動改名。Manifest v2/v3 都不使用 Git submodule metadata。

User Skills manifest v2 的一般 Skill payload 必須使用 `skills/<skillId>/...` source 對應到 `.agents/skills/<skillId>/...` target，且兩端去除各自 Skill root 後的相對路徑必須 ordinal 完全相同；v3 reader 另接受 `user-agents`、`user-claude`、`user-copilot` 固定 USER projection，要求每個 Skill 在所有宣告 projection 具有相同的相對路徑與內容 hash，並以 `projectionContractSha256` 綁定 projection 契約。既有 v3 manifest 作為 ownership authority 前，MUST 通過 `Assert-UserSkillsManagedManifest` 的文件形狀、projection/path、generation、duplicate 與 hash 驗證；只有磁碟 bytes/hash 與該 entry 完全相符時才授權 replace/remove。讀取既有 generation 不要求以目前 Catalog/Lock 重新建立舊 generation binding。新寫入 v3 manifest 的 writer 或 installer 則 MUST 以原始 `CatalogBytes`、`LockBytes` 與可信 Catalog repository／commit 呼叫 `Assert-UserSkillsManagedManifestBinding`。該函式以嚴格、無 BOM 的 UTF-8 解析兩份 bytes，驗證 Catalog 與 Lock，並要求 Lock 的 `catalogSha256` 與 manifest 的 `lockSha256` 分別等於本次傳入原始 bytes 的 SHA-256；呼叫端不得傳入已解析物件或外部計算的 hash。該函式只把一般 Skill payload（`skills/<skillId>/...`）的內容 hash、per-file provenance 與 catalog／lock 身分綁定到 Lock；`<projection-root>/<skillId>/.ai-instructions-licenses/**` 與 `delivery.json` 等 license delivery entries 不在此綁定範圍。Projection-aware installer 在信任 license delivery entries 之前，MUST 以已驗證的 source archive 重新產生 license delivery package（`license-delivery.psm1` 的 `New-LicenseDeliveryPackage`），並逐檔比對 target、source 與 sha256；未比對前不得把 license delivery entries 當成 managed ownership evidence。v2/v3 同一個 Skill 的 license delivery entries 可保留實際來源 Repository 的 `LICENSE`、`NOTICE`、`THIRD_PARTY_LICENSES.md`、`LICENSES/**` 等 license provenance，`delivery.json` 則必須使用 `.ai-instructions-generated/delivery.json` synthetic source path。這些例外只適用於明確的 license delivery target，validator 仍會拒絕把根目錄 license source 套用到一般 Skill payload。production v3 entry 仍必須通過 P7e reader gate，不能由 fixture bypass；目前只有 Windows receipt 可啟用。

呼叫 `Assert-UserSkillsManagedManifestBinding` 時，呼叫端必須同時提供來自 runtime receipt 或已驗證 catalog archive 的可信 `ExpectedCatalogRepository` 與 `ExpectedCatalogCommit`；函式會將它們與 manifest 的 catalog 身分進行 ordinal 比對。

## 個人設定 schema v4、runtime v2、安裝與升級

Installer 將 schema v1／v2／v3／v4 idempotent 正規化為 v4：

- 保留合法的 `excludedRepositoryUrls`、`excludedRepositoryPaths`；v3／v4 另保留 `profiles`、`includeSkills`、`excludeSkills`，但會依 candidate Catalog 移除已由選定 profile 帶入的冗餘 `includeSkills`。這項 migration 不改變真正的額外 include 或 explicit exclude。
- 所有舊 `autoCommitRepositoryUrls`、`autoCommitRepositoryPaths` 與 `repositoryUrls` 都會移除；正常同步不會 stage 或 commit 目標 Repository。唯一例外是 tracked reserved Agent artifact 的一次性隔離 remediation commit，且 runtime 永遠不會 push consumer Repository。
- `catalog.repository` 固定為 canonical AI-Instructions GitHub Repository；`catalog.ref` 是已安裝 bundle 的完整小寫 commit SHA。其他 Repository、mutable ref 或 identity mismatch 一律 fail closed。
- `updates.mode` 為 `notify-only`（預設）或 `auto-install-approved`；`protected-branch/main` 與 `github-release/latest` 是唯一合法 channel/ref 組合，`minimumCheckIntervalMinutes` 必須介於 1 與 2147483647，確保所有 schema-valid v4 設定都能由 installer idempotent 遷移並交給 updater。
- `notify-only` 的 `outcome = available` 是通知，不是失敗也不是安裝完成；它必須回報 `classification = notification`、`installationState = not-installed` 與 `retryable = false`，並繼續使用目前 verified runtime。安裝 candidate 必須由獨立 updater policy 或明確的單次核准觸發。
- Projection-aware v5 migration 對 v1～v4 的預設 USER projections 是 `user-agents` 與 `user-claude`，PROJECT projections 預設為空；`user-copilot` 保持 opt-in，不會因 migration 自動啟用。非空的 `projections.project` 是全域 opt-in，會套用到所有未列入 exclusions 的 consumer Repository；逐 Repository 授權契約不在目前 schema v5 範圍。
- `update-agent-environment.ps1 -Apply` 只依目前 verified runtime 重建並套用 user Skills desired state，不執行 update check，也不傳入 `InstallApproved`。需要更新 AI-Instructions runtime 時先獨立執行 `update-ai-instructions.ps1`，完成驗證後再 reconcile environment。
- runtime bundle v2 對所有 active runtime 檔案記錄 exact path/raw SHA-256 inventory 與總 inventory hash。`github-codeload` acquisition 另必須記錄下載 archive SHA-256。
- Installed launcher 在載入任何 runtime module 前，以 stable script 內建 preflight 驗證 config、bundle identity、launcher reference 與完整 inventory；manual updater／Agent environment updater／cleanup 共用同一 preflight。更新完成後與實際 bootstrap 前會再次驗證，後續 runtime 再驗證 Catalog 與 Lock；缺檔、額外檔案或 byte drift 都會停止。
- Updater 只解析 canonical protected branch 或 latest release 到 immutable commit；下載後驗證安全 ZIP、PowerShell parse、Catalog/Lock，再次解析 candidate 避免 TOCTOU，最後呼叫 transactional installer。Windows PowerShell 的 WebException 與 PowerShell 7 的 HttpResponseException rate-limit 形態都會安全退回 offline。Receipt 使用同目錄原子替換，損壞的舊 receipt 會 quarantine 後重建。並行檢查與安裝分別由 per-home update/install lock 拒絕。
- `rate-limit` 與 `concurrent` 是不落盤的 workflow 結果；前者在最小檢查間隔尚未經過時保留上一份有效 receipt，後者讓 manual command／launcher fail closed，避免與 runtime swap 交錯，因此 receipt schema 只列出實際 persisted outcomes。
- Stable launcher／updater 的操作輸出會標示 `classification` 與 `retryable`。只有明確的 sandbox／permission denial 可在取得核准後重試一次；configuration、compatibility、integrity 與其他 deterministic failure 保持 fail closed，不得在同一 task 迴圈重跑、偽造 capability evidence 或修改 consumer Repository 規避。
- Stable installer 先以內建 canonical identity／archive hash／git HEAD verifier 驗證 candidate source，通過後才 import candidate contract；接著在 install lock 內重驗 expected current commit 與 updater 決策時的 mode/channel/ref，並於 staging 完成 parse、Catalog/Lock 與 runtime bundle 驗證，再替換 launcher、updater、Agent environment updater、cleanup、runtime 與 config。任何 pre-swap failure 都清除 transaction directories，正常 mutation 例外會完整 rollback，rollback 本身失敗才保留 backup path。

Production wrapper 已完成 config validation、compatibility/dependency selection、routing、immutable acquisition、manifest v2 wiring 與 v1 safe migration。Mutation engine 只接受 wrapper 產生的已組合 archive 與 immutable provenance；舊單一來源直接呼叫模式已移除。Tracked reserved artifact 會先由隔離 remediation 備份並解除追蹤，再進入正常 v1／v2 migration；相同 strict legacy parser 也供舊 runtime 的明確授權 pollution cleanup 使用。

### Lock v4 bridge

[Lock v4](schemas/skills-catalog-lock-v4.schema.json) adds consumer CI selection to the existing v3 Catalog payload.
The [example](examples/skills-catalog-lock-v4.example.json) uses synthetic repository IDs and commits.
The runtime v3 / sync config v5 combination accepts Catalog v3 with either Lock v3 or a v4 bridge.
Runtime v2 / sync config v4 retains its Catalog v2 / Lock v2 route. The v1 loaders and archived bundles retain their own immutable version pairing.
Catalog and Lock digests are computed over the original UTF-8 bytes, including any JSON document-final newline.
The consumer reader verifies activation and qualification against protected state in the same central tree.
Use `scripts/update-skills-catalog-lock.ps1 -OutputPath <new-path>` to generate
new Lock bytes in an unused path. Copy the generated file to
`catalog/skills-catalog-lock.json` after reviewing the diff, and run
`scripts/update-skills-catalog-lock.ps1 -Check` to verify the committed snapshot.
`-CandidateCommit <full SHA>` selects a specific commit. `-Check -CheckWorkingTree`
checks the working tree. `-Check -OutputPath <path>` checks an alternate Lock.
The protected generator validates an existing destination exactly as a check
would. If the existing bytes differ from the expected Lock, generation fails
and preserves them. For legacy Lock authoring, pass `-SourceArchivePaths` to
rebuild from explicit archives. This can prepare an updated v3 pin and Skill
inventory. It preserves any existing v4 Lock and leaves committed verification
to the protected check.

The validator compares one transition. On a protected main push, SYP86 runs the
verifier checked out at the event's `before` commit and reads `after` as the
candidate. When `before` still has the legacy v3 verifier, SYP86 requires
identical Catalog, pins, Lock and plan blobs before running that verifier.
On a PR to main, SYP86 runs the workflow
and validator from the event's protected base, reads the verified PR head as
data, and checks it against that same event base. Both PR checks return
`protected-base-stale` if the fetched main tip has advanced beyond the event
base. Update the PR against main to obtain a fresh check. Windows Install
Smoke uses the validator in the PR merge commit so changes to the validator
are exercised before merge. When a PR changes the validator, require both
verdicts to pass. Pending runs for a superseded PR head are canceled.

A manual SYP86 dispatch requires selecting the protected `main` branch. Set
the optional `candidate_sha` input to a full commit SHA to check another
snapshot as data. Leave the input blank to check the dispatch commit. The
workflow, verifier, and baseline use the dispatch commit. If main has moved,
dispatch the diagnostic again. Local checks use the verifier in the working
checkout and are advisory. The CI result
records `lockSourceCommit` and the SHA-256 revisions of the original and verified
Lock bytes. Deploy the validator and SYP86 workflow while main still has its
unchanged v3 Lock. Then prepare the v4 initialization plan against the
post-deployment main tip.

Put a scope plan at `catalog/skills-catalog-lock-scope-plan.json` in any candidate
that changes `consumerCi`. Set `schemaVersion` to 1 and `expectedParent` to the
full protected base SHA. Supply `repositories` with a numeric `repositoryId` and
the full `before` and `after` values for each affected row. Supply both
`activationEpoch.before` and `activationEpoch.after`. Initialization starts from
an empty mapping and a null epoch and lists all four initial rows. The bridge
preserves the epoch and leaves activation changes to C05.

A missing or stale plan requires the original `consumerCi` value bytes to stay
identical. An inconsistent protected baseline with a clearly identified Lock
version permits a fully valid candidate that preserves those bytes or preserves
the absence of `consumerCi` in v3. A plan bound to that baseline returns
`plan-not-allowed-in-repair`. A mixed-version baseline requires one-time manual
handling.
The validator compares the complete rebuilt Lock byte for byte. It rejects new
Skill rows using unchanged pins, source reacquisition, and Skill hash updates.

The user approves the PR. Subject to the recorded authorization, the coordinator
may merge SYP-778 PRs after CI and required checks pass and are reported. Enable
strict required-status-check protection for main and require the
`Production lock check` context from the trusted integration before relying on
the merge guard.
