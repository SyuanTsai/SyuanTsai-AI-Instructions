# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.4
<#
.SYNOPSIS
以本機 Pester 6.2.0 及暫存快照，比對 consumer gate 改版前後的案例身分及耗時。
.DESCRIPTION
單獨指定 TestDirectory 時，將該目錄複製為快照的 tests。測試若依賴儲存庫的其他檔案，
請同時指定 RepositoryRoot，指向包含該 tests 目錄的 Git 根目錄。此模式複製工作樹上的已追蹤檔案。
BaselineRevision 需存在於本機 AI Instructions 儲存庫。兩次執行共用同一份快照和 Pester 模組。
TimeoutSeconds 是每輪各自的時限。每個輸出串流最多保留 1 Mi 字元，失敗時保留診斷檔。
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$TestDirectory,
    [Parameter(Mandatory)][string]$PesterManifest,
    [string]$RepositoryRoot,
    [ValidatePattern('^[0-9a-fA-F]{7,40}$')][string]$BaselineRevision = '5f88b50',
    [ValidateRange(1,86400)][int]$TimeoutSeconds = 3600,
    [switch]$KeepArtifacts
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-ComparisonSha256([string]$Path) {
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Invoke-ComparisonCheck([string]$ScriptPath, [string]$ReceiptSha, [string]$ManifestSha, [string]$RetainAs) {
    $environment = [Environment]::GetEnvironmentVariables('Process')
    $environment['STANDARD_VALIDATION_CORE_RUN_ID'] = $runId
    $environment['STANDARD_VALIDATION_CORE_CHECK_ID'] = 'repository-pester'
    $environment['STANDARD_VALIDATION_CORE_SKILLS'] = $skills -join ';'
    $environment.Remove('STANDARD_VALIDATION_CORE_PESTER_DEADLINE_UTC')
    $commandArguments = @('-NoProfile','-NonInteractive','-File',$ScriptPath,'-Mode','pester',
        '-PesterReceiptSha256',$ReceiptSha,'-PesterManifestSha256',$ManifestSha,'-PesterVersion','6.2.0')
    $candidateAnchor = [IO.Path]::GetPathRoot($candidate)
    $directory = & $platform.ExportedCommands['Open-PlatformDirectory'] -Root $candidateAnchor `
        -RelativePath $candidate.Substring($candidateAnchor.Length)
    $process = $null
    $failure = $null
    try {
        $timer = [Diagnostics.Stopwatch]::StartNew()
        $deadline = [DateTimeOffset]::UtcNow.AddSeconds($TimeoutSeconds)
        $process = & $platform.ExportedCommands['Start-PlatformOwnedProcess'] -ExecutablePath (Get-Process -Id $PID).Path `
            -ArgumentList $commandArguments -Environment $environment -WorkingDirectoryLease $directory -Deadline $deadline `
            -StdoutPath (Join-Path $workRoot "$RetainAs.stdout.txt") -StderrPath (Join-Path $workRoot "$RetainAs.stderr.txt")
        while (-not ($process.HasExited -and $process.CaptureCompletedNaturally) -and $null -eq $process.Cleanup -and
            [DateTimeOffset]::UtcNow -lt $deadline) {
            Start-Sleep -Milliseconds 20
        }
        $timer.Stop()
        if ([DateTimeOffset]::UtcNow -ge $deadline -or $process.TerminationReason -ceq 'deadline') {
            throw "執行逾時（$TimeoutSeconds 秒）。"
        }
        if ($process.OutputLimitExceeded -or $process.TerminationReason) { throw "輸出擷取失敗：$($process.TerminationReason)" }
        if ($process.ExitCode -ne 0) { throw "行程結束碼 $($process.ExitCode)。" }
    } catch {
        $failure = $_.Exception.Message
    } finally {
        try {
            if ($null -ne $process) {
                try {
                    $cleanup = & $platform.ExportedCommands['Stop-PlatformOwnedProcess'] -Lease $process `
                        -Deadline ([DateTimeOffset]::UtcNow.AddSeconds(2)) -ExpectedStartIdentity $process.StartIdentity
                    if (-not $cleanup.CleanedUp) { throw $cleanup.Uncertainty }
                } catch {
                    $failure = "$failure 行程樹清理未確認：$($_.Exception.Message)"
                } finally { $process.Dispose() }
            }
        }
        finally {
            $directory.Dispose()
        }
    }
    if ($failure) { throw "$RetainAs 執行失敗。$failure stdout 與 stderr 診斷位於 $workRoot" }
    $ledger = Join-Path $runRoot 'repository-pester-case-inventory-v1.json'
    $data = Get-Content -LiteralPath $ledger -Raw -Encoding utf8 | ConvertFrom-Json
    if (-not $data.complete) { throw "$RetainAs 的案例清冊驗證失敗。暫存資料位於 $workRoot" }
    [IO.File]::Move($ledger,(Join-Path $workRoot "$RetainAs.json"))
    [pscustomobject]@{ ledger=$data; seconds=$timer.Elapsed.TotalSeconds }
}

$testSource = (Get-Item -LiteralPath $TestDirectory).FullName
$manifestSource = (Get-Item -LiteralPath $PesterManifest).FullName
$manifestData = Import-PowerShellDataFile -LiteralPath $manifestSource
if ([IO.Path]::GetFileName($manifestSource) -cne 'Pester.psd1' -or [string]$manifestData.ModuleVersion -cne '6.2.0') {
    throw '請指定本機 Pester 6.2.0 的 Pester.psd1。'
}
$authority = Split-Path -Parent $PSScriptRoot
$platform = Import-Module -Name (Join-Path $authority 'scripts/platform-runtime.psd1') -PassThru -ErrorAction Stop
$checkRelative = 'scripts/consumer/Invoke-ConsumerRepositoryCheck.ps1'
$baseline = & git -C $authority show "${BaselineRevision}:$checkRelative"
if ($LASTEXITCODE -ne 0) { throw "讀取本機 baseline $BaselineRevision 失敗。" }

$tempParent = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('/','\')
$workRoot = Join-Path $tempParent ('consumer-pester-compare-' + [guid]::NewGuid().ToString('N'))
$runId = [guid]::NewGuid().ToString('N')
$runRoot = Join-Path $workRoot $runId
$candidate = Join-Path $runRoot 'candidate'
$runtime = Join-Path $workRoot 'runtime/trusted'
$install = Join-Path $workRoot 'runtime/installed/Pester'
$sourceTools = Join-Path $workRoot 'source-tools'
foreach ($directory in @($candidate,$runtime,$install,$sourceTools)) { [void][IO.Directory]::CreateDirectory($directory) }

$completed = $false
try {
    if ($RepositoryRoot) {
        $repository = (Get-Item -LiteralPath $RepositoryRoot).FullName
        $gitRoot = & git -C $repository rev-parse --show-toplevel
        if ($LASTEXITCODE -ne 0 -or [IO.Path]::GetFullPath($gitRoot) -cne $repository -or
            (Join-Path $repository 'tests') -cne $testSource) { throw 'RepositoryRoot 必須是 TestDirectory 所屬的 Git 根目錄。' }
        $tracked = & git -C $repository ls-files -z
        if ($LASTEXITCODE -ne 0) { throw '無法列舉已追蹤檔案。' }
        foreach ($relative in (($tracked -join "`n") -split "`0" | Where-Object { $_ })) {
            $destination = Join-Path $candidate $relative
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($destination))
            [IO.File]::Copy((Join-Path $repository $relative),$destination)
        }
    } else {
        Copy-Item -LiteralPath $testSource -Destination (Join-Path $candidate 'tests') -Recurse -Force
    }
    $configPath = Join-Path $candidate 'config/consumer-gate.json'
    if (-not [IO.File]::Exists($configPath)) {
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($configPath))
        $config = @{ activeSkills=@('comparison'); repositoryChecks=@(@{ kind='pester'; path='tests' }) }
        [IO.File]::WriteAllText($configPath,($config | ConvertTo-Json -Depth 5))
    }
    $skills = (Get-Content -LiteralPath $configPath -Raw -Encoding utf8 | ConvertFrom-Json).activeSkills

    Get-ChildItem -LiteralPath (Split-Path -Parent $manifestSource) -Force | Copy-Item -Destination $install -Recurse
    $manifest = Join-Path $install 'Pester.psd1'
    $manifestSha = Get-ComparisonSha256 $manifest
    $closure = [Collections.Generic.SortedDictionary[string,string]]::new([StringComparer]::Ordinal)
    foreach ($file in (Get-ChildItem -LiteralPath $install -Recurse -File -Force)) {
        $closure.Add([IO.Path]::GetRelativePath($install,$file.FullName).Replace('\','/'),(Get-ComparisonSha256 $file.FullName))
    }
    $closureText = ($closure.GetEnumerator() | ForEach-Object { "$($_.Key)`t$($_.Value)`n" }) -join ''
    $closureSha = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($closureText))).ToLowerInvariant()
    $receipt = @{
        toolName='pester'; resolvedVersion='6.2.0'; identityKind='approved-payload-and-installed-closure'; frozenForRun=$true
        installRoot=$install; modulePath=$manifest; executableSha256=$manifestSha
        dependencyClosure=@($closure.GetEnumerator() | ForEach-Object { @{ path=$_.Key; sha256=$_.Value } })
        dependencyClosureSha256=$closureSha; installedClosureSha256=$closureSha
    }
    $receiptPath = Join-Path $sourceTools 'receipt-pester.json'
    [IO.File]::WriteAllText($receiptPath,($receipt | ConvertTo-Json -Depth 5))
    $receiptSha = Get-ComparisonSha256 $receiptPath

    $baselinePath = Join-Path $runtime 'BaselineRepositoryCheck.ps1'
    [IO.File]::WriteAllLines($baselinePath,[string[]]$baseline)
    $currentPath = Join-Path $runtime 'Invoke-ConsumerRepositoryCheck.ps1'
    [IO.File]::Copy((Join-Path $authority $checkRelative),$currentPath)
    $old = Invoke-ComparisonCheck $baselinePath $receiptSha $manifestSha 'sequential'
    $new = Invoke-ComparisonCheck $currentPath $receiptSha $manifestSha 'parallel'
    foreach ($field in @('discoveryCases','executionCases')) {
        $identities = [Collections.Generic.HashSet[string]]::new([string[]]$old.ledger.$field.identity,[StringComparer]::Ordinal)
        if ($old.ledger.$field.Count -ne $new.ledger.$field.Count -or -not $identities.SetEquals([string[]]$new.ledger.$field.identity)) {
            throw "$field 案例數或身分不一致。清冊位於 $workRoot"
        }
    }
    [pscustomobject]@{
        Cases = $new.ledger.caseExecutionCount
        IdentitySetsEqual = $true
        SequentialSeconds = [Math]::Round($old.seconds,2)
        ParallelSeconds = [Math]::Round($new.seconds,2)
        Speedup = [Math]::Round($old.seconds / $new.seconds,2)
        Artifacts = if ($KeepArtifacts) { $workRoot } else { $null }
    }
    $completed = $true
} finally {
    $resolved = [IO.Path]::GetFullPath($workRoot)
    if ($completed -and -not $KeepArtifacts -and [IO.Path]::GetDirectoryName($resolved) -ceq $tempParent -and
        [IO.Path]::GetFileName($resolved) -cmatch '^consumer-pester-compare-[0-9a-f]{32}$') {
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
