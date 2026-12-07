Describe 'SYP258 source tool identity freeze' {
    BeforeAll {
        $runner = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/Invoke-StandardValidation.ps1'
        . $runner -CandidateRoot $TestDrive -AdapterPath (Join-Path $TestDrive 'adapter.json') -ArtifactsRoot (Join-Path $TestDrive 'artifacts') -SourceRepository 'https://example.com/example/skills.git' -SourceRevision ('a' * 40) -BaseRevision ('b' * 40) -DefineFunctionsOnly
    }

    # Scenario: A verified Python launcher is changed to another executable or another tool role.
    # Purpose: Only the receipt-bound installed SkillSpector runtime may supply native probe identity.
    It 'UnitT05_binds_the_native_Python_launcher_without_authorizing_a_platform_exception' {
        $root=Join-Path $TestDrive 'probe-launcher'; [void][IO.Directory]::CreateDirectory($root)
        $command=Join-Path $root 'skillspector'; [IO.File]::WriteAllText($command,'entry-point fixture')
        $runtime=Join-Path $root $(if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {'python.exe'} else {'python'})
        [IO.File]::WriteAllText($runtime,'runtime identity fixture')
        $hash=Get-StandardValidationFileSha256 $command 'fixture'
        $launcher=[pscustomobject]@{kind='skillspector-python';shimPath=$command;shimSha256=$hash;payloadPath=$command;payloadSha256=$hash;runtimePath=$runtime;runtimeSha256=Get-StandardValidationFileSha256 $runtime 'fixture'}
        $digest=Assert-StandardValidationLauncherIntegrity -Launcher $launcher -ToolName skillspector -CommandPath $command -InstallRoot $root -CandidateRoot (Join-Path $TestDrive 'candidate') -ArtifactsRoot (Join-Path $TestDrive 'artifacts') -Context fixture
        $digest | Should Be (Get-StandardValidationLauncherDigest $launcher fixture)
        { Assert-StandardValidationLauncherIntegrity -Launcher $launcher -ToolName skill-tools -CommandPath $command -InstallRoot $root -CandidateRoot $TestDrive -ArtifactsRoot $TestDrive -Context fixture } | Should Throw 'not bound'
        [IO.File]::WriteAllText($runtime,'tampered runtime')
        { Assert-StandardValidationLauncherIntegrity -Launcher $launcher -ToolName skillspector -CommandPath $command -InstallRoot $root -CandidateRoot $TestDrive -ArtifactsRoot $TestDrive -Context fixture } | Should Throw 'bytes differ'
    }

    # Scenario: A source tool file changes after the explicit setup step freezes its byte identity.
    # Purpose: V2/V6 rejects identity replacement without downloading or resolving a different tool.
    It 'UnitT10_accepts_the_frozen_file_and_rejects_changed_or_missing_bytes' {
        if ($null -eq (Get-Command Assert-StandardCoreFrozenFiles -CommandType Function -ErrorAction SilentlyContinue)) { throw 'The source runner must authenticate frozen tool files.' }
        $path = Join-Path $TestDrive 'source-tool.bin'
        [IO.File]::WriteAllText($path, 'frozen fixture bytes', (New-Object Text.UTF8Encoding($false)))
        $files = @([pscustomobject]@{ path = $path; sha256 = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant() })
        Assert-StandardCoreFrozenFiles -Files $files | Out-Null
        [IO.File]::WriteAllText($path, 'replaced fixture bytes', (New-Object Text.UTF8Encoding($false)))
        $rejected = $false
        try { Assert-StandardCoreFrozenFiles -Files $files | Out-Null } catch { $rejected = $true }
        if (-not $rejected) { throw 'Replacing frozen bytes must be rejected.' }
        Remove-Item -LiteralPath $path
        $rejected = $false
        try { Assert-StandardCoreFrozenFiles -Files $files | Out-Null } catch { $rejected = $true }
        if (-not $rejected) { throw 'Removing frozen tool bytes must be rejected.' }
    }

    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
        # Scenario: A Unix npm launcher symlink stays inside the install root but targets another file, or escapes the root.
        # Purpose: Launcher integrity must bind the link target itself to the receipt payload, not merely equal target bytes.
        It 'UnitT15_rejects_unix_skill_tools_shims_not_targeting_the_bound_payload' {
            . (Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/Invoke-StandardAuthorityGate.ps1') -DefineFunctionsOnly
            $root = Join-Path $TestDrive 'skill-tools-unix-launcher'
            [void][IO.Directory]::CreateDirectory($root)
            $payload = Join-Path $root 'entry.js'
            $substitute = Join-Path $root 'same-bytes.js'
            $outside = Join-Path $TestDrive 'outside-entry.js'
            foreach ($path in @($payload,$substitute,$outside)) { [IO.File]::WriteAllText($path,'// identical payload',[Text.UTF8Encoding]::new($false)) }
            $runtime = Join-Path $root 'node'
            [IO.File]::WriteAllText($runtime,'node runtime',[Text.UTF8Encoding]::new($false))
            $shim = Join-Path $root 'skill-tools'
            $payloadHash = Get-StandardValidationFileSha256 $payload 'fixture payload'
            $runtimeHash = Get-StandardValidationFileSha256 $runtime 'fixture runtime'
            [void](New-Item -ItemType SymbolicLink -Path $shim -Target $payload)
            $validLauncher = [pscustomobject]@{
                kind='unix-node-shim';shimPath=$shim;shimSha256=$payloadHash
                payloadPath=$payload;payloadSha256=$payloadHash
                runtimePath=$runtime;runtimeSha256=$runtimeHash
            }
            Assert-StandardValidationLauncherIntegrity -Launcher $validLauncher -ToolName skill-tools -CommandPath $shim -InstallRoot $root -CandidateRoot (Join-Path $TestDrive 'candidate') -ArtifactsRoot (Join-Path $TestDrive 'artifacts') -Context fixture | Out-Null
            Assert-AuthorityLauncherReceipt -Receipt ([pscustomobject]@{launcher=$validLauncher}) -ToolName skill-tools -InstallRoot $root -ExecutablePath $shim -Context fixture

            foreach ($target in @($substitute,$outside)) {
                if (Test-Path -LiteralPath $shim) { Remove-Item -LiteralPath $shim -Force }
                [void](New-Item -ItemType SymbolicLink -Path $shim -Target $target)
                $launcher = [pscustomobject]@{
                    kind='unix-node-shim';shimPath=$shim;shimSha256=$payloadHash
                    payloadPath=$payload;payloadSha256=$payloadHash
                    runtimePath=$runtime;runtimeSha256=$runtimeHash
                }
                { Assert-StandardValidationLauncherIntegrity -Launcher $launcher -ToolName skill-tools -CommandPath $shim -InstallRoot $root -CandidateRoot (Join-Path $TestDrive 'candidate') -ArtifactsRoot (Join-Path $TestDrive 'artifacts') -Context fixture } | Should Throw
                { Assert-AuthorityLauncherReceipt -Receipt ([pscustomobject]@{launcher=$launcher}) -ToolName skill-tools -InstallRoot $root -ExecutablePath $shim -Context fixture } | Should Throw
            }
        }
    }
}

Describe 'Central Lock credential boundary' {
    # Scenario: The checked-out candidate runs only in the platform job.
    # Purpose: Keep central read and App credentials confined to separate protected jobs.
    It 'UnitT990_keeps_read_and_publisher_credentials_out_of_platform_legs' {
        $root = Split-Path -Parent $PSScriptRoot
        $workflow = Get-Content -Raw (Join-Path $root 'consumer/workflows/central-lock.yml')
        $leg = [regex]::Match($workflow, '(?ms)^  check:\r?\n.*?(?=^  verify:)').Value
        if ($leg -cnotmatch 'Execute the frozen central check' -or $leg -match 'secrets\.|github\.token|checks:\s*write') {
            throw 'The platform job must run the selected tool without credentials.'
        }
        if (([regex]::Matches($workflow,'permission-checks:\s*write')).Count -ne 1) {
            throw 'Only the protected reporter may receive Checks write access.'
        }
        $driver = Get-Content -Raw (Join-Path $root 'scripts/consumer/Invoke-CentralLockCheck.ps1')
        if ($driver -cnotmatch "(?m)Invoke-GateCredentialScopedPreparation .*''\)") {
            throw 'The Standard preparation entrypoint must receive an empty credential.'
        }
    }
}

Describe 'Acquisition content hashing allocation' {
    # Scenario: A four-lane batch hashes many small files and one buffer-boundary-sized binary file.
    # Purpose: Bound process-wide allocations while retaining every independently computed SHA-256.
    It 'UnitT10_bounds_small_file_batch_allocations_and_preserves_all_hashes' {
        . (Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/Resolve-StandardValidationTool.ps1') -ValidatePolicyOnly | Out-Null
        $root = Join-Path $TestDrive 'small-file-hash-allocation'
        [void][IO.Directory]::CreateDirectory($root)
        $paths = [string[]]@(for ($index = 0; $index -lt 128; $index++) {
            $path = Join-Path $root ("file-{0:d3}.bin" -f $index)
            $bytes = if ($index -eq 127) { New-Object byte[] 8193 } else { [Text.Encoding]::UTF8.GetBytes("fixture-$index") }
            if ($index -eq 127) { (New-Object Random 17).NextBytes($bytes) }
            [IO.File]::WriteAllBytes($path, $bytes)
            $path
        })
        $expected = @($paths | ForEach-Object { (Get-FileHash -LiteralPath $_ -Algorithm SHA256).Hash.ToLowerInvariant() })
        # Initialize native compilation/JIT before measuring only the hashing batch.
        [void](Get-ResolverParallelFileHashes -Paths @($paths[0]))
        $hasProcessCounter = $null -ne [GC].GetMethod('GetTotalAllocatedBytes')
        if (-not $hasProcessCounter) { [AppDomain]::MonitoringIsEnabled = $true }
        $before = if ($hasProcessCounter) { [GC]::GetTotalAllocatedBytes($true) } else { [AppDomain]::CurrentDomain.MonitoringTotalAllocatedMemorySize }
        $actual = Get-ResolverParallelFileHashes -Paths $paths
        $after = if ($hasProcessCounter) { [GC]::GetTotalAllocatedBytes($true) } else { [AppDomain]::CurrentDomain.MonitoringTotalAllocatedMemorySize }
        $allocated = $after - $before
        if ($allocated -ge 8MB) { throw "Acquisition hashing allocated $allocated bytes for 128 files; the batch must remain below 8 MiB." }
        if ($actual.Count -ne $paths.Count -or ($actual -join ',') -cne ($expected -join ',')) {
            throw 'Allocation-bounded acquisition hashing must preserve every file SHA-256, including the buffer-boundary binary file.'
        }
    }
}

Describe 'Bounded offline acquisition fixtures' {
    BeforeAll {
        . (Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/Resolve-StandardValidationTool.ps1') -ValidatePolicyOnly | Out-Null
        function Assert-OfflineCondition {
            param([bool]$Condition, [string]$Message)
            if (-not $Condition) { throw $Message }
        }
        function Assert-OfflineFailure {
            param([scriptblock]$Action, [string]$Pattern)
            $failure = $null
            try { & $Action }
            catch { $failure = $_.Exception.Message }
            if ([string]$failure -notmatch $Pattern) { throw "Expected offline failure '$Pattern'; actual '$failure'." }
        }
    }

    # Scenario: Acquisition spends its budget before a later download/worker phase starts.
    # Purpose: Keep the deadline anchored at acquisition start rather than resetting for every phase.
    It 'UnitT10_decrements_the_shared_acquisition_budget_from_start' {
        $watch = [Diagnostics.Stopwatch]::StartNew()
        $initial = Get-RemainingAcquisitionSeconds -Stopwatch $watch -LimitSeconds 2
        Start-Sleep -Milliseconds 1100
        $remaining = Get-RemainingAcquisitionSeconds -Stopwatch $watch -LimitSeconds 2
        Assert-OfflineCondition ($initial -eq 2) 'The initial budget must cover two seconds.'
        Assert-OfflineCondition ($remaining -eq 1) 'The later phase must receive only the remaining second.'
        Start-Sleep -Milliseconds 1000
        Assert-OfflineFailure { Get-RemainingAcquisitionSeconds -Stopwatch $watch -LimitSeconds 2 } 'deadline exceeded'
    }

    # Scenario: The Python closure helper changes after its frozen SHA-256 is measured.
    # Purpose: Prevent the acquisition receipt from claiming a helper identity different from the code invoked.
    It 'UnitT25_rejects_python_helper_mutation_after_hash_capture' {
        $resolverPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/Resolve-StandardValidationTool.ps1'
        . $resolverPath -ValidatePolicyOnly | Out-Null

        $python = Assert-Command -Name 'python'
        $helper = Join-Path $TestDrive 'mutating-python-helper.py'
        $helperSource = 'import pathlib; pathlib.Path(__file__).write_text(pathlib.Path(__file__).read_text(encoding="utf-8") + "\\n# helper changed after launch\\n", encoding="utf-8")'
        [IO.File]::WriteAllText($helper, $helperSource, (New-Object Text.UTF8Encoding($false)))
        $expectedHelperSha256 = Get-FileSha256 -Path $helper
        $rootWheel = Join-Path $TestDrive 'root-1.0-py3-none-any.whl'
        [IO.File]::WriteAllText($rootWheel, 'synthetic root wheel')
        $watch = [Diagnostics.Stopwatch]::StartNew()

        Assert-OfflineFailure {
            [void](Resolve-PythonWheelClosureFromApprovedIndex -PythonCommand $python -HelperPath $helper -ExpectedHelperSha256 $expectedHelperSha256 -ApprovedIndex 'https://pypi.org/simple' -RootWheelPath $rootWheel -RootWheelSha256 (Get-FileSha256 -Path $rootWheel) -CandidatePath (Join-Path $TestDrive 'mutating-candidate') -WheelhousePath (Join-Path $TestDrive 'mutating-selected') -WorkPath (Join-Path $TestDrive 'mutating-work') -AcquisitionStopwatch $watch -AcquisitionLimitSeconds 20)
        } 'helper.*changed'
        Assert-OfflineCondition ((Get-FileSha256 -Path $helper) -cne $expectedHelperSha256) 'The fixture must mutate the measured helper bytes.'
    }
    # Scenario: An injected HTTP-like task never completes, while the acquisition cancellation timer expires.
    # Purpose: Stop pending I/O promptly using the existing cancellation path without any real download.
    It 'UnitT20_cancels_a_pending_offline_download_task' {
        $pending = New-Object 'Threading.Tasks.TaskCompletionSource[int]'
        $cancel = New-Object Threading.CancellationTokenSource
        $watch = [Diagnostics.Stopwatch]::StartNew()
        try {
            $cancel.CancelAfter(200)
            Assert-OfflineFailure { Wait-CancellableAcquisitionTask -Task $pending.Task -CancellationToken $cancel.Token -PendingMessage 'offline pending fixture' } 'canceled'
            Assert-OfflineCondition ($watch.Elapsed.TotalSeconds -lt 3) 'Pending I/O cancellation must return within three seconds.'
            Assert-OfflineCondition (-not $pending.Task.IsCompleted) 'Cancellation must not turn a pending download into completion.'
        }
        finally { $cancel.Dispose() }
    }

    # Scenario: A pip-like worker hangs beyond the shared one-second acquisition budget.
    # Purpose: Exercise the actual bounded process launcher and retain the timeout as a failure.
    It 'InterT30_terminates_only_the_bounded_hanging_worker' {
        $watch = [Diagnostics.Stopwatch]::StartNew()
        Assert-OfflineFailure { Invoke-BoundedPowerShellWorker -ScriptText 'Start-Sleep -Seconds 20' -AcquisitionStopwatch $watch -AcquisitionLimitSeconds 1 } 'deadline'
        Assert-OfflineCondition ($watch.Elapsed.TotalSeconds -lt 8) 'Worker timeout and cleanup must remain bounded.'
        # The parent process survives the owned-worker timeout.
        Assert-OfflineCondition (-not [Diagnostics.Process]::GetCurrentProcess().HasExited) 'The parent must survive the owned-worker timeout.'
    }

    # Scenario: Acquisition fails after writing a partial diagnostic-only inventory.
    # Purpose: Preserve readable failure artifacts separately from successful acquisition evidence.
    It 'UnitT40_preserves_partial_failure_artifacts' {
        $work = Join-Path $TestDrive 'failed-work'
        $saved = Join-Path $TestDrive 'failure-artifacts'
        [void](New-Item -ItemType Directory -Path $work)
        $diagnostic = '{"schemaVersion":1,"kind":"diagnostic-only","entries":[]}'
        [IO.File]::WriteAllText((Join-Path $work 'candidate-inventory.failure.json'), $diagnostic)
        [IO.File]::WriteAllText((Join-Path $work 'acquisition-diagnostics.jsonl'), '{"event":"deadline"}')
        Save-SkillSpectorFailureEvidence -WorkPath $work -DestinationPath $saved
        Assert-OfflineCondition ((Get-Content -Raw (Join-Path $saved 'candidate-inventory.failure.json')) -ceq $diagnostic) 'Partial inventory must retain its diagnostic-only bytes.'
        Assert-OfflineCondition ((Get-Content -Raw (Join-Path $saved 'acquisition-diagnostics.jsonl')) -match 'deadline') 'Failure diagnostics must remain readable.'
        Assert-OfflineCondition (-not (Test-Path (Join-Path $saved 'candidate-inventory.json'))) 'Failure evidence must not become a completed inventory.'
    }
}

Describe 'Standard validation resolver hardening' {
    BeforeAll {
        $script:RepositoryRoot = Split-Path -Parent $PSScriptRoot
        $script:ResolverPath = Join-Path $script:RepositoryRoot 'scripts/Resolve-StandardValidationTool.ps1'
        $script:UpstreamAdapterValidatorPath = Join-Path $script:RepositoryRoot 'scripts/Validate-UpstreamAdapter.ps1'
        $script:ToolchainPath = Join-Path $script:RepositoryRoot 'docs/standards/validation-toolchain.json'
        $script:UpstreamAdapterPolicyPath = Join-Path $script:RepositoryRoot 'docs/standards/upstream-adapter.json'
        $script:LifecyclePath = Join-Path $script:RepositoryRoot 'docs/standards/managed-skill-lifecycle.md'
        $script:LifecycleSchemaPath = Join-Path $script:RepositoryRoot 'docs/standards/schemas/managed-skill-lifecycle-v1.schema.json'
        $script:ValidationSecurityGatePath = Join-Path $script:RepositoryRoot 'docs/standards/validation-security-gate.json'
        $script:AuthorityGatePath = Join-Path $script:RepositoryRoot 'scripts/Invoke-StandardAuthorityGate.ps1'

        function Assert-True {
            param([bool] $Condition, [string] $Message)
            if (-not $Condition) { throw $Message }
        }

        function Assert-False {
            param([bool] $Condition, [string] $Message)
            if ($Condition) { throw $Message }
        }

        function Assert-Equal {
            param($Actual, $Expected, [string] $Message)
            if ($Actual -ne $Expected) { throw "$Message Expected='$Expected' Actual='$Actual'." }
        }

        function Assert-Match {
            param([string] $Actual, [string] $Pattern, [string] $Message)
            if ($Actual -notmatch $Pattern) {
                $actualDisplay = if ($null -eq $Actual) { '<null>' } else { [string]$Actual }
                throw "$Message Actual='$actualDisplay' Pattern='$Pattern'."
            }
        }

        function Assert-NotMatch {
            param([string] $Actual, [string] $Pattern, [string] $Message)
            if ($Actual -match $Pattern) { throw "$Message Pattern='$Pattern'." }
        }

        function New-TestWheel {
            param(
                [Parameter(Mandatory = $true)][string] $Root,
                [Parameter(Mandatory = $true)][string] $Name,
                [Parameter(Mandatory = $true)][string] $Version
            )

            Add-Type -AssemblyName System.IO.Compression
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            $distName = ($Name -replace '[-.]', '_')
            $metadata = "Metadata-Version: 2.4`nName: $Name`nVersion: $Version`n"
            $wheelPath = Join-Path $Root ("$distName-$Version-py3-none-any.whl")
            $archive = [IO.Compression.ZipFile]::Open($wheelPath, [IO.Compression.ZipArchiveMode]::Create)
            try {
                $entry = $archive.CreateEntry("$distName-$Version.dist-info/METADATA")
                $stream = $entry.Open()
                try {
                    $bytes = (New-Object Text.UTF8Encoding($false)).GetBytes($metadata)
                    $stream.Write($bytes, 0, $bytes.Length)
                }
                finally {
                    $stream.Dispose()
                }
            }
            finally {
                $archive.Dispose()
            }
            return $wheelPath
        }

        function Write-TestUtf8File {
            param([Parameter(Mandatory = $true)][string] $Path, [Parameter(Mandatory = $true)][string] $Text)

            $fullPath = [IO.Path]::GetFullPath($Path)
            $parent = [IO.Path]::GetDirectoryName($fullPath)
            if (-not [string]::IsNullOrWhiteSpace($parent) -and -not (Test-Path -LiteralPath $parent -PathType Container)) {
                [void](New-Item -ItemType Directory -Path $parent -Force)
            }
            [IO.File]::WriteAllText($fullPath, $Text, (New-Object Text.UTF8Encoding($false)))
        }

        function Assert-TestBytesEqual {
            param(
                [Parameter(Mandatory = $true)][byte[]] $Actual,
                [Parameter(Mandatory = $true)][byte[]] $Expected,
                [Parameter(Mandatory = $true)][string] $Message
            )

            $actualBase64 = [Convert]::ToBase64String($Actual)
            $expectedBase64 = [Convert]::ToBase64String($Expected)
            Assert-Equal $actualBase64 $expectedBase64 $Message
        }

        function Get-TestPowerShellExecutable {
            $name = if ($PSVersionTable.PSEdition -eq 'Desktop') {
                'powershell.exe'
            }
            elseif ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
                'pwsh.exe'
            }
            else {
                'pwsh'
            }
            $path = Join-Path $PSHOME $name
            Assert-True (Test-Path -LiteralPath $path -PathType Leaf) 'A PowerShell executable is required for the atomic output process regression.'
            return $path
        }
    }

    # Scenario: The runner namespace and ambient GitHub token are both present when resolver setup starts.
    # Purpose: Prefer the runner namespace once, clear every process alias immediately, and authenticate only GitHub API requests.
    It 'UnitT21_captures_the_namespaced_GitHub_token_and_filters_request_headers' {
        . $script:ResolverPath -ValidatePolicyOnly | Out-Null
        $names = @('STANDARD_VALIDATION_GITHUB_API_TOKEN', 'GITHUB_TOKEN', 'GH_TOKEN')
        $previous = @{}
        foreach ($name in $names) { $previous[$name] = [Environment]::GetEnvironmentVariable($name, 'Process') }
        try {
            [Environment]::SetEnvironmentVariable('STANDARD_VALIDATION_GITHUB_API_TOKEN', 'namespace-token', 'Process')
            [Environment]::SetEnvironmentVariable('GITHUB_TOKEN', 'fallback-token', 'Process')
            [Environment]::SetEnvironmentVariable('GH_TOKEN', 'gh-token', 'Process')
            $captured = Initialize-ResolverGitHubApiCredential
            Assert-Equal $captured 'namespace-token' 'The runner namespace token must take precedence.'
            foreach ($name in $names) {
                Assert-True ($null -eq [Environment]::GetEnvironmentVariable($name, 'Process')) "Resolver startup must clear '$name'."
            }

            $script:ResolverGitHubApiToken = $captured
            $headers = Get-GitHubHeaders
            Assert-Equal $headers.Authorization 'Bearer namespace-token' 'A captured token must produce one Authorization header.'
            $apiHeaders = Get-BoundedGitHubRequestHeaders -Headers $headers -Uri ([Uri]'https://api.github.com/repos/NVIDIA/SkillSpector/releases/tags/v2.13.4')
            $assetHeaders = Get-BoundedGitHubRequestHeaders -Headers $headers -Uri ([Uri]'https://github.com/NVIDIA/SkillSpector/releases/download/v1.0.0/skillspector-1.0.0-py3-none-any.whl')
            $redirectHeaders = Get-BoundedGitHubRequestHeaders -Headers $headers -Uri ([Uri]'https://release-assets.githubusercontent.com/example/asset')
            Assert-Equal $apiHeaders.Authorization 'Bearer namespace-token' 'Only the approved GitHub API host may receive Authorization.'
            Assert-False ($assetHeaders.ContainsKey('Authorization')) 'The exact GitHub release request must not receive Authorization.'
            Assert-False ($redirectHeaders.ContainsKey('Authorization')) 'A release-asset redirect must not receive Authorization.'

            [Environment]::SetEnvironmentVariable('STANDARD_VALIDATION_GITHUB_API_TOKEN', ' ', 'Process')
            [Environment]::SetEnvironmentVariable('GITHUB_TOKEN', 'fallback-token', 'Process')
            Assert-Equal (Initialize-ResolverGitHubApiCredential) 'fallback-token' 'GITHUB_TOKEN must remain the non-empty fallback.'
            $script:ResolverGitHubApiToken = $null
            Assert-False ((Get-GitHubHeaders).ContainsKey('Authorization')) 'Anonymous resolution must omit Authorization.'
        }
        finally {
            $script:ResolverGitHubApiToken = $null
            foreach ($name in $names) {
                $value = if ($null -eq $previous[$name]) { [NullString]::Value } else { $previous[$name] }
                [Environment]::SetEnvironmentVariable($name, $value, 'Process')
            }
        }
    }

    # Scenario: Policy-only setup receives all token aliases and writes its ordinary resolver receipt.
    # Purpose: Prove startup clearing precedes policy output and no credential value enters stdout or the receipt.
    It 'UnitT22_clears_tokens_before_policy_output_without_recording_them' {
        $resolver = Get-Content -Raw -Encoding UTF8 -LiteralPath $script:ResolverPath
        $captureIndex = $resolver.IndexOf('$script:ResolverGitHubApiToken = Initialize-ResolverGitHubApiCredential')
        $preferenceIndex = $resolver.IndexOf("GetEnvironmentVariable('STANDARD_VALIDATION_GITHUB_API_TOKEN'")
        $clearIndex = $resolver.IndexOf("foreach (`$name in @('STANDARD_VALIDATION_GITHUB_API_TOKEN', 'GITHUB_TOKEN', 'GH_TOKEN'))")
        $policyIndex = $resolver.LastIndexOf('$policy = Get-Policy -Path $PolicyPath')
        Assert-True ($preferenceIndex -ge 0 -and $clearIndex -gt $preferenceIndex -and $captureIndex -gt $clearIndex -and $policyIndex -gt $captureIndex) 'Token capture and clearing must occur at script start before policy validation.'

        $values = @{
            STANDARD_VALIDATION_GITHUB_API_TOKEN = 'namespace-receipt-secret'
            GITHUB_TOKEN = 'fallback-receipt-secret'
            GH_TOKEN = 'gh-receipt-secret'
        }
        $previous = @{}
        foreach ($entry in $values.GetEnumerator()) {
            $previous[$entry.Key] = [Environment]::GetEnvironmentVariable([string]$entry.Key, 'Process')
            [Environment]::SetEnvironmentVariable([string]$entry.Key, [string]$entry.Value, 'Process')
        }
        $outputPath = Join-Path $TestDrive 'token-free-policy-receipt.json'
        try {
            $stdout = (& $script:ResolverPath -ValidatePolicyOnly -OutputPath $outputPath | Out-String)
            $receipt = Get-Content -Raw -Encoding UTF8 -LiteralPath $outputPath
            foreach ($entry in $values.GetEnumerator()) {
                Assert-True ($null -eq [Environment]::GetEnvironmentVariable([string]$entry.Key, 'Process')) "Resolver execution must clear '$($entry.Key)'."
                Assert-NotMatch ($stdout + $receipt) ([regex]::Escape([string]$entry.Value)) "Resolver output must not record '$($entry.Key)'."
            }
        }
        finally {
            foreach ($entry in $values.GetEnumerator()) {
                $value = if ($null -eq $previous[$entry.Key]) { [NullString]::Value } else { $previous[$entry.Key] }
                [Environment]::SetEnvironmentVariable([string]$entry.Key, $value, 'Process')
            }
        }
    }

    # Scenario: The platform runtime verifier extracts Pester validators from the resolver AST.
    # Purpose: Credential cleanup must not move any verifier-required function out of script scope.
    It 'UnitT24_keeps_verifier_required_functions_defined_once_at_script_scope' {
        $tokens = $null
        $errors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($script:ResolverPath, [ref]$tokens, [ref]$errors)
        Assert-True (@($errors).Count -eq 0) 'The resolver must parse without errors.'
        $required = @(
            'Get-FileSha256', 'Get-ResolverAsciiCaseFold', 'Assert-ResolverSafeRelativePath',
            'Get-ResolverSymlinkTarget', 'Get-ResolverSymlinkIdentitySha256', 'Get-ResolverSafeUnixSymlinkEntry',
            'Get-ResolverOrderedClosureEntries', 'Get-ResolverParallelFileHashes', 'Get-DirectoryClosureIdentity',
            'Get-ApprovedPesterPayloadSha256', 'Assert-ApprovedPesterManifest'
        )
        foreach ($name in $required) {
            $definitions = @($ast.EndBlock.Statements | Where-Object { $_ -is [Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -ceq $name })
            Assert-True ($definitions.Count -eq 1) "The resolver must define '$name' exactly once at script scope."
        }
        $topLevelTry = @($ast.EndBlock.Statements | Where-Object { $_ -is [Management.Automation.Language.TryStatementAst] })
        Assert-True ($topLevelTry.Count -eq 0) 'The resolver must not wrap its script body in a top-level try statement.'
    }

    # Scenario: Dot-sourced resolver setup rejects an invalid run identifier after capturing a token.
    # Purpose: Every early exit clears the in-scope credential as well as every process token alias.
    It 'UnitT23_clears_the_captured_GitHub_token_when_dot_sourced_setup_fails_early' {
        $names = @('STANDARD_VALIDATION_GITHUB_API_TOKEN', 'GITHUB_TOKEN', 'GH_TOKEN')
        $previous = @{}
        foreach ($name in $names) {
            $previous[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
            [Environment]::SetEnvironmentVariable($name, "$name-secret", 'Process')
        }
        try {
            $failed = $false
            try {
                . $script:ResolverPath -PolicyPath $script:ToolchainPath -ValidatePolicyOnly -RunId 'invalid-run-id' | Out-Null
            }
            catch {
                $failed = $true
            }
            Assert-True $failed 'The invalid RunId fixture must fail before policy validation.'
            Assert-True ($null -eq $script:ResolverGitHubApiToken) 'Early dot-sourced resolver failure must clear the captured script credential.'
            foreach ($name in $names) {
                Assert-True ($null -eq [Environment]::GetEnvironmentVariable($name, 'Process')) "Early resolver failure must clear '$name'."
            }
        }
        finally {
            $script:ResolverGitHubApiToken = $null
            foreach ($name in $names) {
                $value = if ($null -eq $previous[$name]) { [NullString]::Value } else { $previous[$name] }
                [Environment]::SetEnvironmentVariable($name, $value, 'Process')
            }
        }
    }

    # Scenario: The reviewed skill-tools installation reaches runtime validation and identity hashing.
    # Purpose: Apply the fixed core path patch before --help and every installed-runtime hash is observed.
    It 'UnitT25_applies_the_core_path_patch_before_skill_tools_validation_and_runtime_hashing' {
        $resolver = Get-Content -Raw -Encoding UTF8 -LiteralPath $script:ResolverPath
        $functionStart = $resolver.IndexOf('function Resolve-SkillTools {', [StringComparison]::Ordinal)
        $functionEnd = $resolver.IndexOf('function Resolve-SkillValidator {', $functionStart, [StringComparison]::Ordinal)
        Assert-True ($functionStart -ge 0 -and $functionEnd -gt $functionStart) 'Resolve-SkillTools must remain a bounded script-scope function.'
        $source = $resolver.Substring($functionStart, $functionEnd - $functionStart)
        $patchCalls = [regex]::Matches($source, 'Invoke-SkillToolsCorePathPatch\s+-InstallPath\s+\$toolInstallPath')
        Assert-Equal $patchCalls.Count 1 'Resolve-SkillTools must invoke the fixed core path patch exactly once.'
        $patchIndex = $patchCalls[0].Index
        foreach ($operation in @(
            @{ Text = "Invoke-CheckedCommand -Command `$nodeCommand -Arguments @(`$entryPointPath, '--help')"; Context = '--help validation' },
            @{ Text = 'Get-FileSha256 -Path $executablePath'; Context = 'launcher hash' },
            @{ Text = 'Get-FileSha256 -Path $entryPointPath'; Context = 'entry-point hash' },
            @{ Text = 'Get-FileSha256 -Path $nodeCommand'; Context = 'Node runtime hash' },
            @{ Text = 'Get-DirectoryClosureIdentity -Path $toolInstallPath'; Context = 'installed closure hash' }
        )) {
            $operationIndex = $source.IndexOf([string]$operation.Text, [StringComparison]::Ordinal)
            Assert-True ($operationIndex -gt $patchIndex) "The core path patch must precede $($operation.Context)."
        }
    }

    # Scenario: An installed @skill-tools/core file differs from the pinned pre-patch digest.
    # Purpose: Fail closed before runtime validation or installed-closure hashing can accept unreviewed bytes.
    It 'UnitT25a_rejects_skill_tools_core_pre_hash_drift' {
        . $script:ResolverPath -ValidatePolicyOnly | Out-Null
        $installRoot = Join-Path $TestDrive 'hardening-core-pre-hash'
        $coreRoot = Join-Path $installRoot 'node_modules/@skill-tools/core'
        Write-TestUtf8File -Path (Join-Path $coreRoot 'package.json') -Text "{`"name`":`"@skill-tools/core`",`"version`":`"fixture`"}`n"
        $targetPath = Join-Path $coreRoot 'dist/index.js'
        Write-TestUtf8File -Path $targetPath -Text "const value = 'before';`n"
        $spec = [pscustomobject][ordered]@{
            packageName = '@skill-tools/core'
            packageVersion = 'fixture'
            files = @([pscustomobject][ordered]@{
                relativePath = 'dist/index.js'
                original = 'before'
                replacement = 'after'
                occurrenceCount = 1
                preSha256 = '0' * 64
                postSha256 = '1' * 64
            })
        }
        $failure = $null
        try { Invoke-SkillToolsCorePathPatch -InstallPath $installRoot -Spec $spec | Out-Null }
        catch { $failure = $_.Exception.Message }
        Assert-Match $failure 'pre-SHA256 mismatch' 'A pre-patch digest mismatch must fail closed.'
        Assert-Equal ([IO.File]::ReadAllText($targetPath)) "const value = 'before';`n" 'A rejected patch must not modify the installed file.'
    }

    # Scenario: A mocked GitHub acquisition failure includes the exact credential in its exception text.
    # Purpose: Ensure the diagnostic writer redacts the captured value and clears the script credential on failure.
    Context 'SkillSpector failure diagnostic redaction' {
        It 'UnitT23_redacts_the_token_from_SkillSpector_failure_diagnostics' {
            . $script:ResolverPath -ValidatePolicyOnly | Out-Null
            $token = 'fixture-diagnostic-secret-value'
            $script:TokenDiagnosticFixtureToken = $token
            $script:ResolverGitHubApiToken = $token
            Mock Assert-Command { 'fixture-python' }
            Mock Assert-NoConflictingPipEnvironment { }
            Mock Assert-NoConflictingPythonEnvironment { }
            Mock Invoke-BoundedGitHubGet { throw "mocked acquisition exposed $script:TokenDiagnosticFixtureToken" }
            $root = Join-Path $TestDrive 'token-diagnostic-install'
            $policy = Get-Policy -Path $script:ToolchainPath
            try {
                try { Resolve-SkillSpector -ShouldInstall $true -ToolPolicy $policy.tools.skillspector -RequestedInstallRoot $root -AcquisitionLimitSeconds 30 | Out-Null } catch { }
                $failurePath = Join-Path (Join-Path $root ("skillspector-failure-{0}" -f $script:ResolverRunId)) 'failure.json'
                Assert-True (Test-Path -LiteralPath $failurePath -PathType Leaf) 'A mocked acquisition failure must write diagnostic-only evidence.'
                $diagnostic = Get-Content -Raw -Encoding UTF8 -LiteralPath $failurePath
                Assert-NotMatch $diagnostic ([regex]::Escape($token)) 'Failure diagnostics must not persist the GitHub token.'
                Assert-Match $diagnostic '<redacted-credential>' 'Failure diagnostics must retain an explicit redaction marker.'
                Assert-True ($null -eq $script:ResolverGitHubApiToken) 'The script-scoped token must be cleared after failed GitHub acquisition.'
            }
            finally { Remove-Variable -Name TokenDiagnosticFixtureToken -Scope Script -ErrorAction SilentlyContinue }
        }
    }

    # Scenario: policy selects the reviewed SkillSpector registry and the registry activates the native 2.13.6 entry.
    # Purpose: replace mutable latest-release discovery with an explicit multi-version trust registry.
    It 'UnitT26_binds_SkillSpector_to_the_active_approved_source_entry' {
        . $script:ResolverPath -ValidatePolicyOnly | Out-Null
        $toolPolicy=Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'docs/standards/validation-toolchain.json') | ConvertFrom-Json
        $registry=Get-SkillSpectorApprovedSources -Path (Join-Path $script:RepositoryRoot $toolPolicy.tools.skillspector.approvedSources)
        $ownershipProfile=Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'docs/standards/static-parser-host-ownership.json') | ConvertFrom-Json
        Assert-Equal $toolPolicy.tools.skillspector.channel 'approved-source-registry' 'SkillSpector must use the approved source registry.'
        Assert-Equal $registry.active '2.13.6' 'The reviewed 2.13.6 release must be active.'
        Assert-Equal $registry.activeEntry.parserCorrection 'none' 'The active release must use the native parser without the legacy bridge.'
        Assert-Equal $registry.entries.'2.13.4'.kind 'pypi-release' 'The retained 2.13.4 release must remain classified as a PyPI release.'
        Assert-Equal $registry.entries.'2.13.4'.consoleEntryPoint 'skillspector.cli:app' 'The retained 2.13.4 release must keep its installed console entry point.'
        Assert-Equal $registry.entries.'2.13.0'.parserCorrection 'powershell-native-command-ownership-v1' 'The retained reviewed 2.13.0 entry must keep its correction profile.'
        Assert-Equal $registry.entries.'2.13.6'.kind 'github-release-asset' 'The reviewed 2.13.6 release must be classified as a GitHub-only release asset.'
        Assert-Equal $registry.entries.'2.13.6'.parserCorrection 'none' 'The reviewed 2.13.6 release must use the native parser.'
        Assert-Equal $registry.entries.'2.13.6'.consoleEntryPoint 'skillspector.cli_entry:app' 'The reviewed 2.13.6 release must bind its installed console entry point.'
        Assert-Equal $registry.entries.'2.13.6'.releaseCommit 'e2674da339b0bddc6e565d059c0577c6d9cd25da' 'The reviewed 2.13.6 release must bind its exact commit.'
        Assert-Equal $registry.entries.'2.13.6'.wheelSha256 'e7b46c55e726405b2a068d375d1ee8e799e15d86f3fc05f84feb5ba962198b15' 'The reviewed 2.13.6 release must bind its exact wheel.'
        Assert-Equal $registry.entries.'2.13.6'.analyzerSha256 '0065c5fec585766b53e21711c908c9dd440639e5a29e374e5269d9c5c2ee6f11' 'The reviewed 2.13.6 release must bind its exact analyzer.'
        Assert-Equal $ownershipProfile.officialScannerVersion '2.13.0' 'Parser correction must remain bound to its reviewed release.'
        Assert-Equal $ownershipProfile.officialScannerReleaseCommit '091a509b3d6ba8ff5be528966e1f43c2e68cf214' 'Parser correction must bind the reviewed release commit.'
        Assert-Equal $ownershipProfile.officialScannerReleaseAssetSha256 '41e097b4127c0aa0732ad31cc909f8aee0b907d97816c866a55b8e782a6ca6dc' 'Parser correction must bind the reviewed release wheel.'
        $resolver=Get-Content -Raw -Encoding UTF8 -LiteralPath $script:ResolverPath
        Assert-Match $resolver 'releases/tags/\{0\}' 'SkillSpector resolution must query the reviewed release tag.'
        Assert-NotMatch $resolver "NVIDIA/SkillSpector/releases/latest" 'SkillSpector resolution must not query the mutable latest release.'
        Assert-Match $resolver 'approvedSourceId = \$approvedSourceId' 'SkillSpector receipts must record the selected registry entry.'
        Assert-Match $resolver 'parserCorrection = \[string\]\$approvedEntry\.parserCorrection' 'SkillSpector receipts must record the selected parser correction.'
        $canonical=Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'docs/standards/skillspector-approved-sources.json') | ConvertFrom-Json
        $fixture=Join-Path $TestDrive 'skillspector-approved-sources.json'
        $canonical.active='2.13.0'
        [IO.File]::WriteAllText($fixture,($canonical | ConvertTo-Json -Depth 8),[Text.UTF8Encoding]::new($false))
        $accepted=Get-SkillSpectorApprovedSources -Path $fixture
        Assert-Equal $accepted.activeEntry.version '2.13.0' 'A reviewed active switch must remain policy-valid.'
        $canonical.active='2.13.6'
        [IO.File]::WriteAllText($fixture,($canonical | ConvertTo-Json -Depth 8),[Text.UTF8Encoding]::new($false))
        $accepted=Get-SkillSpectorApprovedSources -Path $fixture
        Assert-Equal $accepted.activeEntry.version '2.13.6' 'A reviewed GitHub-only release active switch must remain policy-valid.'
        foreach($mutation in @('unknown-kind','missing-field','extra-field','missing-active','key-version-mismatch','bridge-analyzer-mismatch','missing-console-entry-point','unknown-console-entry-point','github-entry-unknown-kind','github-entry-extra-url','github-entry-key-version-mismatch','github-entry-bad-wheel-name')) {
            $candidate=Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'docs/standards/skillspector-approved-sources.json') | ConvertFrom-Json
            switch($mutation) {
                'unknown-kind' {$candidate.entries.'2.13.6'.kind='github-commit'}
                'missing-field' {$candidate.entries.'2.13.6'.PSObject.Properties.Remove('releaseCommit')}
                'extra-field' {$candidate.entries.'2.13.6' | Add-Member -NotePropertyName unreviewed -NotePropertyValue $true}
                'missing-active' {$candidate.active='9.9.9'}
                'key-version-mismatch' {$candidate.entries.'2.13.6'.version='2.13.5'}
                'bridge-analyzer-mismatch' {$candidate.entries.'2.13.0'.analyzerSha256='0'*64}
                'missing-console-entry-point' {$candidate.entries.'2.13.6'.PSObject.Properties.Remove('consoleEntryPoint')}
                'unknown-console-entry-point' {$candidate.entries.'2.13.6'.consoleEntryPoint='skillspector.main:app'}
                'github-entry-unknown-kind' {$candidate.entries.'2.13.6'.kind='github-release'}
                'github-entry-extra-url' {$candidate.entries.'2.13.6' | Add-Member -NotePropertyName releaseAssetUrl -NotePropertyValue 'https://example.test/skillspector.whl'}
                'github-entry-key-version-mismatch' {$candidate.entries.'2.13.6'.version='2.13.7'}
                'github-entry-bad-wheel-name' {$candidate.entries.'2.13.6'.wheelFileName='skillspector-2.13.6.tar.gz'}
            }
            [IO.File]::WriteAllText($fixture,($candidate | ConvertTo-Json -Depth 8),[Text.UTF8Encoding]::new($false))
            { Get-SkillSpectorApprovedSources -Path $fixture } | Should Throw
        }
    }

    # Scenario: The retained bridge entry keeps its reviewed analyzer but changes its release commit or wheel digest.
    # Purpose: Bind the PowerShell correction profile to the exact reviewed release bytes, not only its version and analyzer.
    It 'UnitT26a_rejects_bridge_entries_not_bound_to_reviewed_release_bytes' {
        . $script:ResolverPath -ValidatePolicyOnly | Out-Null
        $fixture=Join-Path $TestDrive 'skillspector-bridge-release-binding.json'
        foreach($mutation in @('release-commit','wheel-sha256')) {
            $candidate=Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'docs/standards/skillspector-approved-sources.json') | ConvertFrom-Json
            if($mutation -ceq 'release-commit') {$candidate.entries.'2.13.0'.releaseCommit='0'*40}
            else {$candidate.entries.'2.13.0'.wheelSha256='0'*64}
            [IO.File]::WriteAllText($fixture,($candidate | ConvertTo-Json -Depth 8),[Text.UTF8Encoding]::new($false))
            { Get-SkillSpectorApprovedSources -Path $fixture } | Should Throw
        }
    }

    # Scenario: the active approved entry is resolved through a tagged release and any pinned identity surface drifts.
    # Purpose: forbid mutable latest discovery and retain explicit fail-closed checks for commit, asset, wheel, metadata and analyzer bytes.
    It 'UnitT103_binds_tagged_release_and_every_approved_SkillSpector_identity_surface' {
        $resolver=Get-Content -Raw -Encoding UTF8 -LiteralPath $script:ResolverPath
        $start=$resolver.IndexOf('function Resolve-SkillSpector')
        $end=$resolver.IndexOf('$policy = Get-Policy',$start)
        $body=$resolver.Substring($start,$end-$start)
        Assert-NotMatch $body 'releases/latest' 'SkillSpector must not query the mutable latest release.'
        Assert-Match $body 'releases/tags/\{0\}' 'SkillSpector must query the exact reviewed tag.'
        foreach($message in @('release commit mismatch','release asset digest mismatch','wheel hash mismatch','METADATA Version mismatch','analyzer hash mismatch')) {
            Assert-Match $resolver ([regex]::Escape($message)) "Resolver must retain the '$message' fail-closed check."
        }
        Assert-Match $resolver 'approvedSourceId' 'Resolver receipt must identify the selected approved entry.'
        Assert-Match $resolver 'parserCorrection' 'Resolver receipt must identify the selected parser correction.'
    }

    # Scenario: mocked GitHub metadata drifts from the active approved release before any wheel is downloaded.
    # Purpose: prove exact tagged-release lookup and fail closed on commit, asset filename and API digest mismatches.
    It 'UnitT104_rejects_mocked_GitHub_release_identity_drift' {
        . $script:ResolverPath -ValidatePolicyOnly | Out-Null
        $policy=Get-Policy -Path $script:ToolchainPath
        $registry=Get-SkillSpectorApprovedSources -Path (Join-Path $script:RepositoryRoot $policy.tools.skillspector.approvedSources)
        $script:SkillSpectorApprovedEntry=$registry.activeEntry
        $activeReleaseEndpointPattern='/releases/tags/'+[regex]::Escape([string]$script:SkillSpectorApprovedEntry.releaseTag)+'$'
        $script:SkillSpectorGitHubCalls=[Collections.Generic.List[string]]::new()
        $originalAssertCommand=(Get-Item Function:Assert-Command).ScriptBlock
        $originalAssertNoConflictingPipEnvironment=(Get-Item Function:Assert-NoConflictingPipEnvironment).ScriptBlock
        $originalAssertNoConflictingPythonEnvironment=(Get-Item Function:Assert-NoConflictingPythonEnvironment).ScriptBlock
        $originalInvokeBoundedGitHubGet=(Get-Item Function:Invoke-BoundedGitHubGet).ScriptBlock
        Set-Item Function:Assert-Command -Value {'fixture-python'}
        Set-Item Function:Assert-NoConflictingPipEnvironment -Value {}
        Set-Item Function:Assert-NoConflictingPythonEnvironment -Value {}
        Set-Item Function:Invoke-BoundedGitHubGet -Value {
            param($Uri,$Headers,$Stopwatch,$LimitSeconds,$OutFile)
            $uriText=[string]$Uri
            $script:SkillSpectorGitHubCalls.Add($uriText)
            if($uriText -match '/releases/tags/'){
                $assetName=if($script:SkillSpectorReleaseDrift -ceq 'wheel-name'){'other.whl'}else{[string]$script:SkillSpectorApprovedEntry.wheelFileName}
                $digest=if($script:SkillSpectorReleaseDrift -ceq 'asset-digest'){'sha256:'+('0'*64)}else{'sha256:'+[string]$script:SkillSpectorApprovedEntry.wheelSha256}
                return [pscustomobject]@{draft=$false;prerelease=$false;tag_name=[string]$script:SkillSpectorApprovedEntry.releaseTag;assets=@([pscustomobject]@{
                    name=$assetName;digest=$digest;browser_download_url=('https://github.com/NVIDIA/SkillSpector/releases/download/'+[string]$script:SkillSpectorApprovedEntry.releaseTag+'/'+$assetName)
                })}
            }
            if($uriText -match '/git/ref/tags/'){
                $commit=if($script:SkillSpectorReleaseDrift -ceq 'commit'){('0'*40)}else{[string]$script:SkillSpectorApprovedEntry.releaseCommit}
                return [pscustomobject]@{object=[pscustomobject]@{type='commit';sha=$commit}}
            }
            throw "Unexpected mocked GitHub request: $uriText"
        }
        try {
            foreach($case in @(
                @{Drift='commit';Pattern='release commit mismatch'},
                @{Drift='wheel-name';Pattern='Expected exactly one approved SkillSpector wheel'},
                @{Drift='asset-digest';Pattern='release asset digest mismatch'}
            )){
                $script:SkillSpectorReleaseDrift=$case.Drift
                $script:SkillSpectorGitHubCalls.Clear()
                $message=''
                try{Resolve-SkillSpector -ShouldInstall $false -ToolPolicy $policy.tools.skillspector -AcquisitionLimitSeconds 30 | Out-Null}catch{$message=$_.Exception.Message}
                Assert-Match $message $case.Pattern "Mocked $($case.Drift) drift was not rejected."
                Assert-True ($script:SkillSpectorGitHubCalls[0] -match $activeReleaseEndpointPattern) 'Resolver did not start with the exact active release endpoint.'
                Assert-True (-not (@($script:SkillSpectorGitHubCalls) -match '/releases/latest')) 'Resolver queried mutable latest release metadata.'
            }
        }
        finally {
            Set-Item Function:Assert-Command -Value $originalAssertCommand
            Set-Item Function:Assert-NoConflictingPipEnvironment -Value $originalAssertNoConflictingPipEnvironment
            Set-Item Function:Assert-NoConflictingPythonEnvironment -Value $originalAssertNoConflictingPythonEnvironment
            Set-Item Function:Invoke-BoundedGitHubGet -Value $originalInvokeBoundedGitHubGet
            Remove-Variable SkillSpectorApprovedEntry,SkillSpectorGitHubCalls,SkillSpectorReleaseDrift -Scope Script -ErrorAction SilentlyContinue
        }
    }

    # Scenario: The verified closure helper already produced the authoritative offline pip selection plan.
    # Purpose: Reuse that exact plan for hash-locked installation instead of repeating dependency backtracking.
    It 'UnitT27_reuses_the_verified_helper_plan_for_hash_locked_install' {
        $resolver = Get-Content -Raw -Encoding UTF8 -LiteralPath $script:ResolverPath
        $helperPath = Join-Path $script:RepositoryRoot 'scripts/Resolve-PythonWheelClosure.py'
        $helper = Get-Content -Raw -Encoding UTF8 -LiteralPath $helperPath

        $resolveStart = $resolver.IndexOf('function Resolve-SkillSpector')
        $resolveEnd = $resolver.IndexOf('$policy = Get-Policy', $resolveStart)
        Assert-True ($resolveStart -ge 0 -and $resolveEnd -gt $resolveStart) 'Resolve-SkillSpector body was not found.'
        $body = $resolver.Substring($resolveStart, $resolveEnd - $resolveStart)

        $closureStart = $resolver.IndexOf('function Resolve-PythonWheelClosureFromApprovedIndex')
        $closureEnd = $resolver.IndexOf('function Assert-SkillSpectorWheelIdentity', $closureStart)
        Assert-True ($closureStart -ge 0 -and $closureEnd -gt $closureStart) 'Python closure wrapper body was not found.'
        $closureBody = $resolver.Substring($closureStart, $closureEnd - $closureStart)

        Assert-Equal ([regex]::Matches($helper, '"--dry-run"').Count) 1 'The helper must retain one authoritative offline pip dry-run.'
        Assert-Equal ([regex]::Matches($body, "'--dry-run'").Count) 0 'Resolve-SkillSpector must not repeat the helper dependency backtracking.'
        Assert-Match $closureBody '(?s)\$HelperPath, ''verify''.*rawSelectionPlanSha256.*Get-FileSha256 -Path \$candidateFile' 'The wrapper must retain helper cross-file verification, raw-plan binding, and candidate-byte verification.'
        Assert-Match $body '(?s)\$selectedEntries = @\(\$resolutionEvidence\.selectedEntries\).*Offline backtracking evidence did not bind' 'The verified selected entries must still bind every manifest entry.'
        Assert-Match $body '(?s)''--no-index''.*''--require-hashes''.*''--no-deps''.*''-r'', \$lockPath' 'Installation must remain offline, hash locked, and dependency expansion disabled.'
        Assert-NotMatch $body 'skillspector-offline-install-plan\.json' 'Resolve-SkillSpector must not create a second install plan.'
    }

    # Scenario: Installing the verified closure would compile thousands of derived dependency bytecode files.
    # Purpose: Keep the frozen tree complete but avoid generated cache that every later closure check must rehash.
    It 'UnitT28_disables_dependency_bytecode_for_resolution_install_and_scan' {
        $resolver = Get-Content -Raw -Encoding UTF8 -LiteralPath $script:ResolverPath
        $helper = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'scripts/Resolve-PythonWheelClosure.py')
        $staticScan = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'scripts/Invoke-StandardStaticScan.ps1')
        $resolveStart = $resolver.IndexOf('function Resolve-SkillSpector')
        $resolveEnd = $resolver.IndexOf('$policy = Get-Policy', $resolveStart)
        Assert-True ($resolveStart -ge 0 -and $resolveEnd -gt $resolveStart) 'Resolve-SkillSpector body was not found.'
        $body = $resolver.Substring($resolveStart, $resolveEnd - $resolveStart)

        Assert-Match $helper '(?s)sys\.executable,\s*"-I",\s*"-B",\s*"-m",\s*"pip"' 'The helper offline pip process must disable bytecode writes.'
        Assert-Match $body "(?s)'-B',\s*'-m',\s*'pip'.*'--no-index'.*'--require-hashes'.*'--no-deps'.*'--no-compile'" 'The final hash-locked install must disable bytecode writes and compilation.'
        Assert-Equal ([regex]::Matches($staticScan, "@\('-I','-B'").Count) 2 'Both native and corrected production scanner invocations must retain Python -B.'
    }

    # Scenario: Backtracking prioritizes the current joint range while a losing parent may later disappear.
    # Purpose: Keep the original fallback eligibility and initial seeding, preventing an optimization from pruning valid closures.
    It 'UnitT29_keeps_joint_priority_as_backtracking_order_without_pruning' {
        $helper = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'scripts/Resolve-PythonWheelClosure.py')
        $eligibleStart = $helper.IndexOf('    def _eligible(')
        $eligibleEnd = $helper.IndexOf('    def _add_next_candidate(', $eligibleStart)
        Assert-Match $helper.Substring($eligibleStart, $eligibleEnd - $eligibleStart) 'return any\(' 'Fallback eligibility must remain an over-approximation.'
        $seedStart = $helper.IndexOf('    def _seed_new_projects(')
        $seedEnd = $helper.IndexOf('    def _run_offline_plan(', $seedStart)
        Assert-NotMatch $helper.Substring($seedStart, $seedEnd - $seedStart) 'prefer_joint_constraints=True' 'Initial highest-version seeding must remain unchanged.'
        Assert-Match $helper '(?s)def self_test_command.*self_test_candidate_priority\(\)' 'The offline fixture must run in the retained authority self-test.'
    }

    # Scenario: dep 1.0.dev6 is newer than a satisfying dep 0.28.1 final release.
    # Purpose: Materialize the final release first when no requirement explicitly opts into prereleases.
    It 'UnitT29a_prefers_a_satisfying_final_release_over_a_newer_prerelease' {
        . $script:ResolverPath -ValidatePolicyOnly | Out-Null
        $helper = Join-Path $script:RepositoryRoot 'scripts/Resolve-PythonWheelClosure.py'
        $output = Invoke-IsolatedPythonCommand -PythonCommand (Assert-Command -Name 'python') -Arguments @(
            '-B', '-c', 'import runpy,sys; h=runpy.run_path(sys.argv[1]); h["self_test_prefers_final_over_prerelease"](); print("final-first-self-test: passed")', $helper
        )
        Assert-Match ($output -join "`n") 'final-first-self-test: passed' 'A satisfying final release must precede a newer prerelease.'
    }

    # Scenario: dep 1.0.dev6 is the only candidate satisfying dep>=0.28.0.
    # Purpose: Fall back to the prerelease after the final-release partition is exhausted.
    It 'UnitT29b_falls_back_to_a_prerelease_when_no_final_release_is_available' {
        . $script:ResolverPath -ValidatePolicyOnly | Out-Null
        $helper = Join-Path $script:RepositoryRoot 'scripts/Resolve-PythonWheelClosure.py'
        $output = Invoke-IsolatedPythonCommand -PythonCommand (Assert-Command -Name 'python') -Arguments @(
            '-B', '-c', 'import runpy,sys; h=runpy.run_path(sys.argv[1]); h["self_test_falls_back_to_prerelease"](); print("prerelease-fallback-self-test: passed")', $helper
        )
        Assert-Match ($output -join "`n") 'prerelease-fallback-self-test: passed' 'Prerelease fallback must remain solvable when no final candidate exists.'
    }

    # Scenario: dep needs prerelease fallback while other has both a final and a newer prerelease candidate in the verified pool.
    # Purpose: Grant prerelease permission only to the missing project and retain pip's final-first choice for every other project.
    It 'UnitT29ba_scopes_prerelease_permission_to_the_missing_project' {
        . $script:ResolverPath -ValidatePolicyOnly | Out-Null
        $helper = Join-Path $script:RepositoryRoot 'scripts/Resolve-PythonWheelClosure.py'
        $output = Invoke-IsolatedPythonCommand -PythonCommand (Assert-Command -Name 'python') -Arguments @(
            '-B', '-c', 'import runpy,sys; h=runpy.run_path(sys.argv[1]); h["self_test_prerelease_permission_is_scoped"](); print("scoped-prerelease-self-test: passed")', $helper
        )
        Assert-Match ($output -join "`n") 'scoped-prerelease-self-test: passed' 'Prerelease permission must not change final-first selection for unrelated projects.'
    }

    # Scenario: dep>=1.0.dev1 explicitly permits dep 1.0.dev6.
    # Purpose: Preserve explicit PEP 440 prerelease opt-in while applying the default partition elsewhere.
    It 'UnitT29c_honors_an_explicit_prerelease_requirement' {
        . $script:ResolverPath -ValidatePolicyOnly | Out-Null
        $helper = Join-Path $script:RepositoryRoot 'scripts/Resolve-PythonWheelClosure.py'
        $output = Invoke-IsolatedPythonCommand -PythonCommand (Assert-Command -Name 'python') -Arguments @(
            '-B', '-c', 'import runpy,sys; h=runpy.run_path(sys.argv[1]); h["self_test_honors_explicit_prerelease_requirement"](); print("explicit-prerelease-self-test: passed")', $helper
        )
        Assert-Match ($output -join "`n") 'explicit-prerelease-self-test: passed' 'An explicit prerelease requirement must still select its prerelease candidate.'
    }

    # Scenario: The newest parent requires a dependency with no wheel while an older parent has no such dependency.
    # Purpose: Backtrack to the older parent instead of failing with candidate exhaustion.
    It 'UnitT29d_backtracks_parent_when_dependency_has_no_wheel' {
        . $script:ResolverPath -ValidatePolicyOnly | Out-Null
        $helper = Join-Path $script:RepositoryRoot 'scripts/Resolve-PythonWheelClosure.py'
        $output = Invoke-IsolatedPythonCommand -PythonCommand (Assert-Command -Name 'python') -Arguments @(
            '-B', '-c', 'import runpy,sys; h=runpy.run_path(sys.argv[1]); h["self_test_backtracks_parent_when_dependency_has_no_wheel"](); print("parent-backtrack-missing-dependency-self-test: passed")', $helper
        )
        Assert-Match ($output -join "`n") 'parent-backtrack-missing-dependency-self-test: passed' 'A parent whose dependency has no wheel must be backtracked to an older version.'
    }

    # Scenario: The root requirement itself names a dependency with no wheel.
    # Purpose: Keep root-level missing dependencies failing closed with the exhaustion error.
    It 'UnitT29e_fails_closed_when_root_dependency_has_no_wheel' {
        . $script:ResolverPath -ValidatePolicyOnly | Out-Null
        $helper = Join-Path $script:RepositoryRoot 'scripts/Resolve-PythonWheelClosure.py'
        $output = Invoke-IsolatedPythonCommand -PythonCommand (Assert-Command -Name 'python') -Arguments @(
            '-B', '-c', 'import runpy,sys; h=runpy.run_path(sys.argv[1]); h["self_test_root_missing_dependency_fails_closed"](); print("root-missing-dependency-self-test: passed")', $helper
        )
        Assert-Match ($output -join "`n") 'root-missing-dependency-self-test: passed' 'A root-level missing dependency must fail closed.'
    }

    # Scenario: Sequential HTTPS GETs complete, abort, change host, redirect or encounter a transport timeout.
    # Purpose: Exercise the real response lifecycle so reuse cannot bypass TLS, deadline, destination or retry checks.
    It 'InterT29_reuses_only_complete_same_host_https_responses' {
        . $script:ResolverPath -ValidatePolicyOnly | Out-Null
        $helper = Join-Path $script:RepositoryRoot 'scripts/Resolve-PythonWheelClosure.py'
        $output = Invoke-IsolatedPythonCommand -PythonCommand (Assert-Command -Name 'python') -Arguments @(
            '-B', '-c', 'import runpy,sys; h=runpy.run_path(sys.argv[1]); h["self_test_sequential_https"](); print("sequential-https-self-test: passed")', $helper
        )
        Assert-Match ($output -join "`n") 'sequential-https-self-test: passed' 'Sequential transport must retain all lifecycle and trust checks.'
    }

    # Scenario: An installed wheel places executable startup code in a .pth file next to valid dist-info metadata.
    # Purpose: Verify installed identity and entry-point metadata without starting that interpreter or processing .pth code.
    It 'UnitT10_reads_installed_dist_info_without_processing_pth_startup_code' {
        . $script:ResolverPath -ValidatePolicyOnly | Out-Null

        $venv = Join-Path $TestDrive 'metadata-only-venv'
        $sitePackages = if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
            Join-Path $venv 'Lib\site-packages'
        }
        else {
            Join-Path $venv 'lib/python3.12/site-packages'
        }
        [void](New-Item -ItemType Directory -Path $sitePackages -Force)

        $distInfo = Join-Path $sitePackages 'skillspector-2.11.0.dist-info'
        [void](New-Item -ItemType Directory -Path $distInfo -Force)
        [IO.File]::WriteAllText(
            (Join-Path $distInfo 'METADATA'),
            "Metadata-Version: 2.4`nName: SkillSpector`nVersion: 2.11.0`n",
            (New-Object Text.UTF8Encoding($false))
        )
        [IO.File]::WriteAllText(
            (Join-Path $distInfo 'entry_points.txt'),
            "[console_scripts]`nskillspector = skillspector.cli:main`n",
            (New-Object Text.UTF8Encoding($false))
        )

        $marker = Join-Path $TestDrive 'pth-startup-code-ran.txt'
        [IO.File]::WriteAllText(
            (Join-Path $sitePackages 'untrusted-startup.pth'),
            "import pathlib; pathlib.Path(r'$marker').write_text('executed')`n",
            (New-Object Text.UTF8Encoding($false))
        )

        $metadata = Get-InstalledPythonDistributionMetadata -VirtualEnvironmentPath $venv -DistributionName 'skillspector'
        Assert-Equal $metadata.normalizedName 'skillspector' 'Installed metadata must bind the normalized distribution name.'
        Assert-Equal $metadata.version '2.11.0' 'Installed metadata must bind the expected version.'
        Assert-Equal $metadata.consoleEntryPoint 'skillspector.cli:main' 'Installed metadata must bind the exact console entry-point target.'
        Assert-False (Test-Path -LiteralPath $marker) 'Static metadata verification must not process executable .pth startup lines.'

        $executable = if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
            Join-Path $venv 'Scripts\skillspector.exe'
        }
        else { Join-Path $venv 'bin/skillspector' }
        [void](New-Item -ItemType Directory -Path (Split-Path -Parent $executable) -Force)
        [IO.File]::WriteAllText($executable, 'synthetic installed executable')
        $watch = [Diagnostics.Stopwatch]::StartNew()
        $verified = Invoke-BoundedInstalledSkillSpectorVerification `
            -VirtualEnvironmentPath $venv -InstallPath $venv -ExpectedVersion '2.11.0' `
            -AcquisitionStopwatch $watch -AcquisitionLimitSeconds 30
        Assert-Equal $verified.consoleEntryPoint 'skillspector.cli:main' 'The bounded post-install worker must verify the static entry point.'
        Assert-Match $verified.installedClosureSha256 '^[0-9a-f]{64}$' 'The bounded worker must hash the installed closure.'
        Assert-False (Test-Path -LiteralPath $marker) 'The bounded worker must not execute .pth startup code.'

        $resolverLines = Get-Content -Encoding UTF8 -LiteralPath $script:ResolverPath
        $codeOnly = (($resolverLines | Where-Object { $_ -notmatch '^\s*#' }) -join "`n")
        Assert-NotMatch $codeOnly 'importlib\.metadata' 'Resolver code must not start installed Python for post-install version verification.'
        Assert-Match $codeOnly 'Get-InstalledPythonDistributionMetadata' 'Resolver must use static dist-info metadata verification.'
    }

    # Scenario: The release API needs a GitHub token before resolver-managed Python and offline pip execute.
    # Purpose: Ensure credentials are removed before the first Python subprocess and are not restored by the resolver.
    It 'UnitT20_clears_GitHub_credentials_before_any_Python_or_pip_subprocess' {
        $resolver = Get-Content -Raw -Encoding UTF8 -LiteralPath $script:ResolverPath
        $resolveStart = $resolver.IndexOf('function Resolve-SkillSpector')
        $resolveEnd = $resolver.IndexOf('$policy = Get-Policy', $resolveStart)
        Assert-True ($resolveStart -ge 0 -and $resolveEnd -gt $resolveStart) 'Resolve-SkillSpector body was not found.'
        $body = $resolver.Substring($resolveStart, $resolveEnd - $resolveStart)

        $clearIndex = $body.IndexOf("Remove-Item -LiteralPath 'Env:STANDARD_VALIDATION_GITHUB_API_TOKEN'")
        $githubClearIndex = $body.IndexOf("Remove-Item -LiteralPath 'Env:GITHUB_TOKEN'")
        $ghClearIndex = $body.IndexOf("Remove-Item -LiteralPath 'Env:GH_TOKEN'")
        $scriptClearIndex = $body.IndexOf('$script:ResolverGitHubApiToken = $null')
        $venvIndex = $body.IndexOf("'-S', '-m', 'venv'")
        $helperIndex = $body.IndexOf('Resolve-PythonWheelClosureFromApprovedIndex')
        $restoreIndex = $body.IndexOf("SetEnvironmentVariable('GITHUB_TOKEN'")
        Assert-True ($clearIndex -ge 0 -and $githubClearIndex -gt $clearIndex -and $ghClearIndex -gt $githubClearIndex) 'All GitHub token aliases must be cleared before third-party code.'
        Assert-True ($scriptClearIndex -ge 0 -and $scriptClearIndex -lt $venvIndex) 'The captured token must be cleared after GitHub acquisition and before Python.'
        Assert-True ($venvIndex -gt $clearIndex) 'System Python must not start before GitHub token clearing.'
        Assert-True ($helperIndex -gt $clearIndex) 'Approved-index candidate resolution must not start before GitHub token clearing.'
        Assert-True ($restoreIndex -lt 0) 'The resolver must not restore GitHub credentials after third-party code becomes reachable.'
        Assert-Match $body "'-S', '-m', 'venv', '--copies'" 'The resolver must create venv interpreter entries as regular copies for closure validation.'
        Assert-NotMatch $body 'PlatformID\]::Unix -or -not \$Item\.PSIsContainer' 'Unix symlink validation must inspect the resolved target rather than the link metadata shape.'
        Assert-Match $body 'credentialIsolation=github-token-cleared-before-python' 'Resolved identity must record credential isolation.'
        Assert-Match $body 'resolutionRounds=\$\(\$backtrackingEvidence\.resolutionRounds\)' 'Resolved identity must bind offline resolution rounds.'
        Assert-Match $body 'consoleEntryPoint=\$consoleEntryPoint' 'Resolved identity must bind the statically verified console entry point.'
        Assert-Match $body "credentialIsolation = 'github-token-cleared-before-python'" 'Machine-readable receipt must expose credential isolation.'
        Assert-Match $body "installedMetadataVerification = 'static-dist-info-metadata'" 'Machine-readable receipt must identify static metadata verification.'
    }

    # Scenario: Compatibility-only Pester lanes are changed so they can become the canonical release gate.
    # Purpose: Keep older pinned lanes explicitly non-canonical under the strict typed policy contract.
    It 'UnitT30_rejects_a_compatibility_lane_that_can_become_the_canonical_gate' {
        $toolchain = Get-Content -Raw -Encoding UTF8 -LiteralPath $script:ToolchainPath | ConvertFrom-Json
        $toolchain.compatibilityLane.mayBeCanonicalReleaseGate = $true
        $tamperedPath = Join-Path $TestDrive 'tampered-compatibility-lane.json'
        [IO.File]::WriteAllText(
            $tamperedPath,
            ($toolchain | ConvertTo-Json -Depth 20),
            (New-Object Text.UTF8Encoding($false))
        )

        $errorMessage = $null
        try {
            & $script:ResolverPath -PolicyPath $tamperedPath -ValidatePolicyOnly | Out-Null
        }
        catch {
            $errorMessage = $_.Exception.Message
        }
        Assert-Match $errorMessage 'mayBeCanonicalReleaseGate.*False' 'Compatibility lanes must never become the canonical release gate.'
    }

    # Scenario: Dependency names arrive in mixed case and non-ordinal discovery order.
    # Purpose: Keep closure identity deterministic across hosts and cultures.
    It 'UnitT40_orders_dependency_closure_identity_with_ordinal_normalized_names' {
        . $script:ResolverPath -ValidatePolicyOnly | Out-Null

        $wheelhouse = Join-Path $TestDrive 'ordinal-wheelhouse'
        [void](New-Item -ItemType Directory -Path $wheelhouse -Force)
        [void](New-TestWheel -Root $wheelhouse -Name 'zeta-package' -Version '1.0.0')
        [void](New-TestWheel -Root $wheelhouse -Name 'Alpha-package' -Version '1.0.0')
        [void](New-TestWheel -Root $wheelhouse -Name 'beta-package' -Version '1.0.0')
        $lockPath = Join-Path $TestDrive 'ordinal-lock.txt'

        $manifest = New-PythonWheelhouseLock -WheelhousePath $wheelhouse -LockPath $lockPath
        $actualOrder = (@($manifest.entries | ForEach-Object { $_.normalizedName }) -join ',')
        Assert-Equal $actualOrder 'alpha-package,beta-package,zeta-package' 'Dependency closure order must be deterministic ordinal order.'
        Assert-Match $manifest.closureSha256 '^[0-9a-f]{64}$' 'Dependency closure must retain a deterministic SHA-256 identity.'
    }

    # Scenario: Installed tool files are created in reverse/mixed-case order, while the closure contains nested paths.
    # Purpose: Preserve the exact ordinal path inventory and canonical SHA-256 when the resolver uses bounded ordering.
    It 'UnitT45_preserves_installed_closure_bytes_with_bounded_ordinal_ordering' {
        . $script:ResolverPath -ValidatePolicyOnly | Out-Null

        $fixtureRoot = Join-Path $TestDrive 'installed-closure-order'
        foreach ($relative in @('zeta/record.txt','beta.txt','Alpha.txt','alpha/nested.txt')) {
            $path = Join-Path $fixtureRoot $relative
            Write-TestUtf8File -Path $path -Text $relative
        }
        $expectedPaths = @('Alpha.txt','alpha/nested.txt','beta.txt','zeta/record.txt')
        $expectedEntries = @(
            foreach ($relative in $expectedPaths) {
                [pscustomobject]@{
                    path = $relative
                    sha256 = (Get-FileHash -LiteralPath (Join-Path $fixtureRoot $relative) -Algorithm SHA256).Hash.ToLowerInvariant()
                }
            }
        )
        $orderedSynthetic = @(Get-ResolverOrderedClosureEntries -Entries @(
            foreach ($entry in @($expectedEntries | Sort-Object path -Descending)) { $entry }
        ))
        Assert-Equal (@($orderedSynthetic | ForEach-Object path) -join ',') ($expectedPaths -join ',') 'Native ordering must use ordinal path order.'

        $closure = Get-DirectoryClosureIdentity -Path $fixtureRoot
        Assert-Equal (@($closure.entries | ForEach-Object path) -join ',') ($expectedPaths -join ',') 'Installed closure inventory must use the same ordinal order.'
        $canonical = (@($expectedEntries | ForEach-Object { "$($_.path)`t$($_.sha256)`n" }) -join '')
        $sha = [Security.Cryptography.SHA256]::Create()
        try {
            $expectedHash = [BitConverter]::ToString($sha.ComputeHash((New-Object Text.UTF8Encoding($false)).GetBytes($canonical))).Replace('-', '').ToLowerInvariant()
        }
        finally { $sha.Dispose() }
        Assert-Equal $closure.sha256 $expectedHash 'Installed closure SHA-256 must retain the previous canonical bytes.'
    }

    # Scenario: A Unix tool closure contains a root-level file whose name consists only of non-control whitespace.
    # Purpose: Keep native ordering aligned with the authority path contract, which rejects empty paths but permits this legal filename.
    It 'UnitT46_preserves_contract_valid_whitespace_only_relative_paths' {
        . $script:ResolverPath -ValidatePolicyOnly | Out-Null

        $ordered = @(Get-ResolverOrderedClosureEntries -Entries @(
            [pscustomobject]@{ path = 'zeta'; sha256 = ('1' * 64) },
            [pscustomobject]@{ path = '   '; sha256 = ('0' * 64) }
        ))
        Assert-Equal $ordered.Count 2 'Native ordering must retain every contract-valid path.'
        Assert-Equal ([string]$ordered[0].path) '   ' 'Whitespace-only paths must participate in ordinal ordering.'

        $errorMessage = $null
        try {
            Get-ResolverOrderedClosureEntries -Entries @([pscustomobject]@{ path = ''; sha256 = ('2' * 64) }) | Out-Null
        }
        catch { $errorMessage = $_.Exception.Message }
        Assert-Match $errorMessage 'without a path' 'Empty paths must remain invalid.'
    }

    # Scenario: Acquisition hashes a mixed-order tree with more files than the fixed four hashing lanes.
    # Purpose: Preserve every raw SHA-256 and canonical digest when content hashing runs in the same process.
    It 'UnitT47_preserves_exact_closure_bytes_with_parallel_content_hashing' {
        . $script:ResolverPath -ValidatePolicyOnly | Out-Null
        $root = Join-Path $TestDrive 'parallel-closure'
        foreach ($relative in @('z/empty','beta.bin','Alpha.txt','nested/one','nested/two','nested/three','nested/four','last')) {
            Write-TestUtf8File -Path (Join-Path $root $relative) -Text $relative
        }
        [IO.File]::WriteAllBytes((Join-Path $root 'z/empty'), [byte[]]@())
        $serial = Get-DirectoryClosureIdentity -Path $root
        $parallel = Get-DirectoryClosureIdentity -Path $root -ParallelContentHash
        Assert-Equal $parallel.sha256 $serial.sha256 'Parallel closure must use identical canonical bytes.'
        Assert-Equal ($parallel.entries | ConvertTo-Json -Compress) ($serial.entries | ConvertTo-Json -Compress) 'Every ordered path and file hash must match.'
        [IO.File]::WriteAllText((Join-Path $root 'last'), 'changed')
        $changed = Get-DirectoryClosureIdentity -Path $root -ParallelContentHash
        Assert-True ($changed.sha256 -cne $serial.sha256) 'Changed installed bytes must change the digest.'
    }

    # Scenario: One file disappears or becomes exclusively locked before a batch reads it.
    # Purpose: A parallel read failure must terminate verification instead of returning a partial closure.
    It 'UnitT48_rejects_parallel_content_read_failures' {
        . $script:ResolverPath -ValidatePolicyOnly | Out-Null
        Assert-True ((Get-Command Get-DirectoryClosureIdentity).Parameters.ContainsKey('ParallelContentHash')) 'The acquisition hashing mode must exist before exercising read failures.'
        Assert-True ($null -ne (Get-Command Get-ResolverParallelFileHashes -ErrorAction SilentlyContinue)) 'The batch hasher must exist before exercising read failures.'
        $root = Join-Path $TestDrive 'parallel-read-failure'
        $file = Join-Path $root 'locked.bin'
        Write-TestUtf8File -Path $file -Text 'locked bytes'
        $lock = [IO.File]::Open($file, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
        try {
            $failure = $null
            try { Get-DirectoryClosureIdentity -Path $root -ParallelContentHash | Out-Null }
            catch { $failure = $_.Exception.Message }
            Assert-True (-not [string]::IsNullOrWhiteSpace($failure)) 'A locked file must fail the complete closure.'
        }
        finally { $lock.Dispose() }
        $failure = $null
        try { Get-ResolverParallelFileHashes -Paths @($file, (Join-Path $root 'absent')) | Out-Null }
        catch { $failure = $_.Exception.Message }
        Assert-True (-not [string]::IsNullOrWhiteSpace($failure)) 'A missing batch member must fail the entire batch.'
    }

    # Scenario: The acquisition content hasher is selected by its sole production call site.
    # Purpose: Keep the four-lane exception fixed and prevent it from changing other resolver or validation stages.
    It 'UnitT49_limits_parallel_hashing_to_four_lanes_in_acquisition' {
        $source = Get-Content -LiteralPath $script:ResolverPath -Raw
        Assert-Match $source 'new ParallelOptions\s*\{\s*MaxDegreeOfParallelism = 4\s*\}' 'Hashing must have a fixed four-lane cap.'
        $optIns = @([regex]::Matches($source, 'Get-DirectoryClosureIdentity -Path \$postInstallRoot -ParallelContentHash'))
        Assert-Equal $optIns.Count 1 'Only bounded SkillSpector acquisition may enable parallel hashing.'
        $allOptIns = @([regex]::Matches($source, '-ParallelContentHash'))
        Assert-Equal $allOptIns.Count 1 'Other resolver call sites must remain sequential.'
        Assert-Match $source 'Parallel\.For\(' 'Hashing must stay in the acquisition process.'
    }

    # Scenario: Wheel metadata contains unsafe identity text, duplicate headers or body text that resembles headers.
    # Purpose: Reject unsafe or ambiguous header identity without parsing description-body content as metadata.
    It 'UnitT50_rejects_unsafe_or_ambiguous_metadata_identity_text_before_lock_generation' {
        . $script:ResolverPath -ValidatePolicyOnly | Out-Null

        $cases = @(
            @{ Text = "Name: unsafe/package`nVersion: 1.0.0`n"; Pattern = 'unsafe Python distribution Name' },
            @{ Text = "Name: safe-package`nVersion: 1.0.0;--hash=sha256:00`n"; Pattern = 'unsafe Python distribution Version' },
            @{ Text = "Name: safe-package`nName: other-package`nVersion: 1.0.0`n"; Pattern = 'exactly one Name field and one Version field' },
            @{ Text = "Name: safe-package`nVersion: 1.0.0`nVersion: 2.0.0`n"; Pattern = 'exactly one Name field and one Version field' },
            @{ Text = "Name: safe-package`n"; Pattern = 'exactly one Name field and one Version field' }
        )
        foreach ($case in $cases) {
            $errorMessage = $null
            try {
                ConvertFrom-PythonMetadataText -Text $case.Text -Context 'Test METADATA' | Out-Null
            }
            catch {
                $errorMessage = $_.Exception.Message
            }
            Assert-Match $errorMessage $case.Pattern 'Unsafe or ambiguous metadata identity text must fail closed.'
        }

        $bodyText = @"
Metadata-Version: 2.4
Name: safe-package
Version: 1.0.0

Name: this line belongs to the description body
Version: this line also belongs to the description body
"@
        $bodyMetadata = ConvertFrom-PythonMetadataText -Text $bodyText -Context 'Body-text METADATA'
        Assert-Equal $bodyMetadata.normalizedName 'safe-package' 'Description-body Name text must not be treated as a second metadata header.'
        Assert-Equal $bodyMetadata.version '1.0.0' 'Description-body Version text must not be treated as a second metadata header.'
    }

    # Scenario: A function or alias shadows a native prerequisite name in PowerShell command resolution.
    # Purpose: Resolve and execute only an absolute native application path.
    It 'UnitT60_resolves_only_native_applications_and_ignores_command_shadowing' {
        . $script:ResolverPath -ValidatePolicyOnly | Out-Null

        Set-Item -Path Function:shadowed-standard-tool -Value { 'function-shadow' }
        Set-Alias -Name shadowed-standard-alias -Value Get-Date
        try {
            foreach ($name in @('shadowed-standard-tool', 'shadowed-standard-alias')) {
                $errorMessage = $null
                try {
                    Assert-Command -Name $name | Out-Null
                }
                catch {
                    $errorMessage = $_.Exception.Message
                }
                Assert-Match $errorMessage 'Required native command.*is unavailable' "PowerShell command shadow '$name' must not satisfy a native prerequisite."
            }
        }
        finally {
            Remove-Item Function:shadowed-standard-tool -ErrorAction SilentlyContinue
            Remove-Item Alias:shadowed-standard-alias -ErrorAction SilentlyContinue
        }

        $resolver = Get-Content -Raw -Encoding UTF8 -LiteralPath $script:ResolverPath
        Assert-Match $resolver 'Get-Command -Name \$Name -CommandType Application' 'Native prerequisite lookup must exclude functions, aliases, cmdlets and external scripts.'
        Assert-Match $resolver 'Invoke-PlatformPreparationCommand''\] -Command \$commandPath' 'P3 must execute the resolved native application path.'
        Assert-NotMatch $resolver '\$output\s*=\s*&\s*\$Command(?![A-Za-z0-9_])' 'Native execution must not re-resolve the caller-supplied command name.'
        Assert-NotMatch $resolver '\$global:LASTEXITCODE' 'P3 exit evidence must not depend on an ambient native exit code.'

        # Unknown extensions can open Windows' application picker. Use an invalid
        # executable and suppress error UI only on this test's thread, restoring
        # the previous flags after the real launch attempt.
        $isWindowsFixture = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT
        $invalidNativePath = Join-Path $TestDrive $(if ($isWindowsFixture) { 'invalid-native.exe' } else { 'invalid-native' })
        [IO.File]::WriteAllBytes($invalidNativePath, [byte[]]@(0, 1, 2, 3))
        if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
            $chmodCommand = Assert-Command -Name 'chmod'
            $global:LASTEXITCODE = $null
            & $chmodCommand '+x' $invalidNativePath
            if ($global:LASTEXITCODE -ne 0) { throw 'Unable to prepare invalid native launch fixture.' }
        }
        $global:LASTEXITCODE = 0
        $launchError = $null
        [uint32]$previousNativeErrorMode = 0
        [uint32]$discardedNativeErrorMode = 0
        $restoreNativeErrorMode = $false
        try {
            if ($isWindowsFixture) {
                if ($null -eq ('StandardResolverFixtureErrorMode' -as [type])) {
                    Add-Type -TypeDefinition @'
using System.Runtime.InteropServices;
public static class StandardResolverFixtureErrorMode {
    [DllImport("kernel32.dll", SetLastError=true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool SetThreadErrorMode(uint mode, out uint oldMode);
}
'@
                }
                if (-not [StandardResolverFixtureErrorMode]::SetThreadErrorMode(0x8003, [ref]$previousNativeErrorMode)) { throw 'Could not suppress test-thread native error UI.' }
                $restoreNativeErrorMode = $true
                if (-not [StandardResolverFixtureErrorMode]::SetThreadErrorMode(($previousNativeErrorMode -bor 0x8003), [ref]$discardedNativeErrorMode)) { throw 'Could not preserve existing native error flags.' }
            }
            try { Invoke-CheckedCommand -Command $invalidNativePath -Arguments @('--probe') | Out-Null }
            catch { $launchError = $_.Exception.Message }
        }
        finally {
            if ($restoreNativeErrorMode -and -not [StandardResolverFixtureErrorMode]::SetThreadErrorMode($previousNativeErrorMode, [ref]$discardedNativeErrorMode)) { throw 'Could not restore test-thread native error mode.' }
        }
        Assert-True (-not [string]::IsNullOrWhiteSpace($launchError)) 'A native launch failure must not inherit a stale successful exit code.'

        $pythonCommand = Assert-Command -Name 'python'
        $commandOutput = @(Invoke-CheckedCommand -Command $pythonCommand -Arguments @(
            '-c', "import sys; print('resolver-stderr', file=sys.stderr); print('resolver-stdout')"
        ))
        Assert-Equal $commandOutput.Count 1 'A single stderr line must remain an array and must not corrupt stdout capture.'
        Assert-Equal $commandOutput[0] 'resolver-stdout' 'Native stdout must remain available when one diagnostic line is written to stderr.'
    }

    # Scenario: A resolver subprocess inherits a caller-controlled proxy or trust-root variable.
    # Purpose: Exercise the default environment reader in a real child process and prove rejection before network access.
    It 'UnitT65_rejects_real_process_transport_overrides_before_network_access' {
        . $script:ResolverPath -ValidatePolicyOnly | Out-Null

        $childScript = Join-Path $TestDrive 'transport-isolation-child.ps1'
        [IO.File]::WriteAllText(
            $childScript,
            @'
param(
    [Parameter(Mandatory = $true)][string] $ResolverPath,
    [Parameter(Mandatory = $true)][string] $PolicyPath
)
$ErrorActionPreference = 'Stop'
try {
    . $ResolverPath -PolicyPath $PolicyPath -ValidatePolicyOnly | Out-Null
    Get-OfficialLatestStableGoRuntimeVersion | Out-Null
    throw 'The resolver unexpectedly accepted a caller-controlled transport environment.'
}
catch {
    [Console]::Error.WriteLine([string]$_.Exception.Message)
    exit 17
}
'@,
            (New-Object Text.UTF8Encoding($false))
        )

        $powerShellExecutableName = if ($PSVersionTable.PSEdition -eq 'Desktop') {
            'powershell.exe'
        }
        elseif ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
            'pwsh.exe'
        }
        else {
            'pwsh'
        }
        $powerShellExecutable = Join-Path $PSHOME $powerShellExecutableName
        Assert-True (Test-Path -LiteralPath $powerShellExecutable -PathType Leaf) 'A PowerShell executable is required for the real child-process transport regression.'
        $transportNames = if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
            # Windows environment names are case-insensitive. Keep one spelling
            # per variable so restoration cannot clear a value twice.
            @(
                'HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'NO_PROXY',
                'SSL_CERT_FILE', 'SSL_CERT_DIR', 'REQUESTS_CA_BUNDLE', 'CURL_CA_BUNDLE'
            )
        }
        else {
            @(
                'HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'NO_PROXY',
                'http_proxy', 'https_proxy', 'all_proxy', 'no_proxy',
                'SSL_CERT_FILE', 'SSL_CERT_DIR', 'REQUESTS_CA_BUNDLE', 'CURL_CA_BUNDLE'
            )
        }

        foreach ($case in @(
            @{ Name = 'HTTPS_PROXY'; Value = 'http://127.0.0.1:1' },
            @{ Name = 'SSL_CERT_FILE'; Value = (Join-Path $TestDrive 'untrusted-ca.pem') }
        )) {
            $previous = [ordered]@{}
            try {
                foreach ($name in $transportNames) {
                    $previous[$name] = [Environment]::GetEnvironmentVariable($name, [EnvironmentVariableTarget]::Process)
                    [Environment]::SetEnvironmentVariable($name, $null, [EnvironmentVariableTarget]::Process)
                }
                [Environment]::SetEnvironmentVariable($case.Name, $case.Value, [EnvironmentVariableTarget]::Process)

                $arguments = @(
                    '-NoLogo', '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass',
                    '-File', ('"' + $childScript + '"'),
                    '-ResolverPath', ('"' + $script:ResolverPath + '"'),
                    '-PolicyPath', ('"' + $script:ToolchainPath + '"')
                )
                $startInfo = New-Object System.Diagnostics.ProcessStartInfo
                $startInfo.FileName = $powerShellExecutable
                $startInfo.Arguments = $arguments -join ' '
                $startInfo.UseShellExecute = $false
                $startInfo.CreateNoWindow = $true
                $startInfo.RedirectStandardOutput = $true
                $startInfo.RedirectStandardError = $true
                $child = New-Object System.Diagnostics.Process
                $child.StartInfo = $startInfo
                try {
                    if (-not $child.Start()) {
                        throw "Unable to start the transport isolation child for '$($case.Name)'."
                    }
                    $stdoutTask = $child.StandardOutput.ReadToEndAsync()
                    $stderrTask = $child.StandardError.ReadToEndAsync()
                    if (-not $child.WaitForExit(15000)) {
                        try { $child.Kill() } catch { }
                        throw "Transport isolation child process did not finish for '$($case.Name)'."
                    }
                    $child.WaitForExit()
                    $captured = @($stdoutTask.Result, $stderrTask.Result) -join [Environment]::NewLine
                    $childExitCode = $child.ExitCode
                }
                finally {
                    $child.Dispose()
                }
                Assert-Equal $childExitCode 17 "A real resolver child must fail closed for '$($case.Name)'."
                Assert-Match $captured ("Untrusted Go transport environment override.*{0}" -f $case.Name) "The default process environment reader must reject '$($case.Name)' before any network request."
            }
            finally {
                foreach ($entry in $previous.GetEnumerator()) {
                    [Environment]::SetEnvironmentVariable([string]$entry.Key, $entry.Value, [EnvironmentVariableTarget]::Process)
                }
            }
        }
    }

    # Scenario: A caller shadows PowerShell collection-selection cmdlets or sets their defaults.
    # Purpose: Ensure release selection cannot be redirected after official metadata is authenticated.
    It 'UnitT66_uses_caller_independent_release_selection' {
        . $script:ResolverPath -ValidatePolicyOnly | Out-Null

        $metadata = @(
            [pscustomobject]@{ version = 'go1.26.7'; stable = $true }
            [pscustomobject]@{ version = 'go1.26.8'; stable = $true }
        )
        $previousDefaults = $PSDefaultParameterValues
        $PSDefaultParameterValues = @{
            'Select-Object:Skip' = 1
            'Sort-Object:Descending' = $false
        }
        function Sort-Object { throw 'The caller-shadowed Sort-Object was invoked.' }
        function Select-Object { throw 'The caller-shadowed Select-Object was invoked.' }
        try {
            $actual = Get-OfficialLatestStableGoRuntimeVersionFromMetadata -ReleaseMetadata $metadata
        }
        finally {
            $PSDefaultParameterValues = $previousDefaults
            Remove-Item Function:Sort-Object -ErrorAction SilentlyContinue
            Remove-Item Function:Select-Object -ErrorAction SilentlyContinue
        }

        Assert-Equal $actual '1.26.8' 'Release selection must use the newest stable official version even when caller cmdlets are shadowed.'
    }

    # Scenario: A caller controls process-global WebRequest proxy or certificate state.
    # Purpose: Authenticate official Go metadata with a clean transport and restore the caller's exact state afterward.
    It 'UnitT67_isolates_and_restores_process_global_web_transport_state' {
        . $script:ResolverPath -ValidatePolicyOnly | Out-Null

        $previousProxy = [System.Net.WebRequest]::DefaultWebProxy
        $previousCertificateCallback = [System.Net.ServicePointManager]::ServerCertificateValidationCallback
        $certificatePolicyProperty = ([System.Net.ServicePointManager]).GetProperty('CertificatePolicy')
        $previousCertificatePolicy = if ($null -eq $certificatePolicyProperty) {
            $null
        }
        else {
            $certificatePolicyProperty.GetValue($null, $null)
        }
        $testProxy = New-Object System.Net.WebProxy('http://127.0.0.1:1')
        $testCertificateCallback = [System.Net.Security.RemoteCertificateValidationCallback]{
            param($callbackSender, $certificate, $chain, $errors)
            return $true
        }
        try {
            [System.Net.WebRequest]::DefaultWebProxy = $testProxy
            [System.Net.ServicePointManager]::ServerCertificateValidationCallback = $testCertificateCallback
            if ($null -ne $certificatePolicyProperty) {
                if (-not ('StandardV1PermissiveCertificatePolicy' -as [type])) {
                    Add-Type -TypeDefinition @'
using System.Net;
using System.Security.Cryptography.X509Certificates;
public sealed class StandardV1PermissiveCertificatePolicy : ICertificatePolicy
{
    public bool CheckValidationResult(ServicePoint srvPoint, X509Certificate certificate, WebRequest request, int certificateProblem)
    {
        return true;
    }
}
'@
                }
                $testCertificatePolicy = New-Object -TypeName StandardV1PermissiveCertificatePolicy
                [void]$certificatePolicyProperty.SetValue($null, $testCertificatePolicy, $null)
            }

            $inside = Invoke-WithApprovedGoWebTransport -Action {
                [pscustomobject]@{
                    DefaultProxy = [System.Net.WebRequest]::DefaultWebProxy
                    CertificateCallback = [System.Net.ServicePointManager]::ServerCertificateValidationCallback
                    CertificatePolicy = if ($null -eq $certificatePolicyProperty) { $null } else { $certificatePolicyProperty.GetValue($null, $null) }
                }
            }

            Assert-True ($null -eq $inside.DefaultProxy) 'Approved Go metadata transport must clear the process-global default proxy.'
            Assert-True ($null -eq $inside.CertificateCallback) 'Approved Go metadata transport must clear the process-global certificate callback.'
            if ($null -ne $certificatePolicyProperty) {
                Assert-True ($null -ne $inside.CertificatePolicy -and
                    -not [object]::ReferenceEquals($inside.CertificatePolicy, $testCertificatePolicy)) 'Approved Go metadata transport must replace the caller legacy certificate policy with the framework default policy.'
            }
            Assert-True ([object]::ReferenceEquals([System.Net.WebRequest]::DefaultWebProxy, $testProxy)) 'The caller default proxy must be restored after the approved transport action.'
            Assert-True ([object]::ReferenceEquals([System.Net.ServicePointManager]::ServerCertificateValidationCallback, $testCertificateCallback)) 'The caller certificate callback must be restored after the approved transport action.'
            if ($null -ne $certificatePolicyProperty) {
                Assert-True ([object]::ReferenceEquals($certificatePolicyProperty.GetValue($null, $null), $testCertificatePolicy)) 'The caller legacy certificate policy must be restored after the approved transport action.'
            }
        }
        finally {
            if ($null -ne $certificatePolicyProperty) {
                [void]$certificatePolicyProperty.SetValue($null, $previousCertificatePolicy, $null)
            }
            [System.Net.ServicePointManager]::ServerCertificateValidationCallback = $previousCertificateCallback
            [System.Net.WebRequest]::DefaultWebProxy = $previousProxy
        }
    }

    # Scenario: A caller installs an alias with the same name as the runtime authenticator.
    # Purpose: Bind the resolver to a Function command rather than normal alias-precedence lookup.
    It 'UnitT68_binds_runtime_authentication_to_the_function_command_type' {
        $resolver = Get-Content -Raw -Encoding UTF8 -LiteralPath $script:ResolverPath
        $resolveStart = $resolver.IndexOf('function Resolve-SkillValidator')
        $resolveEnd = $resolver.IndexOf('function Resolve-SkillSpector', $resolveStart)
        Assert-True ($resolveStart -ge 0 -and $resolveEnd -gt $resolveStart) 'Resolve-SkillValidator body was not found.'
        $body = $resolver.Substring($resolveStart, $resolveEnd - $resolveStart)
        Assert-Match $body "InvokeCommand\.GetCommand\(\s*'Get-ApprovedGoRuntimeVersion'[\s\S]*CommandTypes\]::Function" 'Skill-validator resolution must bind the runtime authenticator by its Function command type.'
        Assert-NotMatch $body '(?m)^\s*\$goRuntimeVersion\s*=\s*Get-ApprovedGoRuntimeVersion\s+`' 'Skill-validator resolution must not invoke an alias-precedence runtime authenticator.'
        $metadataStart = $resolver.IndexOf('function Get-OfficialLatestStableGoRuntimeVersion')
        $metadataEnd = $resolver.IndexOf('function Get-OfficialLatestStableGoRuntimeVersionFromMetadata', $metadataStart)
        Assert-True ($metadataStart -ge 0 -and $metadataEnd -gt $metadataStart) 'Official Go metadata resolver body was not found.'
        $metadataBody = $resolver.Substring($metadataStart, $metadataEnd - $metadataStart)
        Assert-Match $metadataBody "InvokeCommand\.GetCommand\(\s*'Invoke-WithApprovedGoWebTransport'[\s\S]*CommandTypes\]::Function" 'Official Go metadata retrieval must bind its transport boundary by the Function command type.'
        Assert-NotMatch $metadataBody '(?m)^\s*\$metadata\s*=\s*Invoke-WithApprovedGoWebTransport\s+-Action' 'Official Go metadata retrieval must not invoke an alias-precedence transport boundary.'
        Assert-Match $metadataBody "InvokeCommand\.GetCommand\(\s*'Get-OfficialLatestStableGoRuntimeVersionFromMetadata'[\s\S]*CommandTypes\]::Function" 'Official Go metadata parsing must bind the parser by the Function command type.'
        Assert-NotMatch $metadataBody '(?m)^\s*Get-OfficialLatestStableGoRuntimeVersionFromMetadata\s+-ReleaseMetadata' 'Official Go metadata parsing must not invoke an alias-precedence parser.'
        Assert-Match $metadataBody "InvokeCommand\.GetCommand\(\s*'Assert-NoConflictingGoTransportEnvironment'[\s\S]*CommandTypes\]::Function" 'Official Go metadata retrieval must bind the production transport environment boundary by the Function command type.'
        Assert-NotMatch $metadataBody '(?m)^\s*Assert-NoConflictingGoTransportEnvironment\s*$' 'Official Go metadata retrieval must not invoke an alias-precedence transport environment boundary.'
        $transportStart = $resolver.IndexOf('function Assert-NoConflictingGoTransportEnvironment')
        $transportEnd = $resolver.IndexOf('function Assert-GoTransportEnvironmentValues', $transportStart)
        Assert-True ($transportStart -ge 0 -and $transportEnd -gt $transportStart) 'Go transport environment boundary body was not found.'
        $transportBody = $resolver.Substring($transportStart, $transportEnd - $transportStart)
        Assert-Match $transportBody "InvokeCommand\.GetCommand\(\s*'Assert-GoTransportEnvironmentValues'[\s\S]*CommandTypes\]::Function" 'Go transport environment validation must bind the nested validator by the Function command type.'
        Assert-NotMatch $transportBody '(?m)^\s*Assert-GoTransportEnvironmentValues\s+-EnvironmentReader' 'Go transport environment validation must not invoke an alias-precedence nested validator.'
        $evidenceStart = $resolver.IndexOf('function Get-ApprovedGoRuntimeVersion')
        $evidenceEnd = $resolver.IndexOf('function Resolve-Pester', $evidenceStart)
        Assert-True ($evidenceStart -ge 0 -and $evidenceEnd -gt $evidenceStart) 'Go runtime evidence resolver body was not found.'
        $evidenceBody = $resolver.Substring($evidenceStart, $evidenceEnd - $evidenceStart)
        Assert-Match $evidenceBody "InvokeCommand\.GetCommand\(\s*'Assert-ApprovedGoRuntimeEvidence'[\s\S]*CommandTypes\]::Function" 'Go runtime evidence validation must bind the validator by the Function command type.'
        Assert-NotMatch $evidenceBody '(?m)^\s*Assert-ApprovedGoRuntimeEvidence\s+`' 'Go runtime evidence validation must not invoke an alias-precedence validator.'
    }

    # Scenario: A caller installs aliases for nested runtime-authentication helpers.
    # Purpose: Exercise the Function bindings end to end without contacting the network.
    It 'UnitT69_resists_alias_redirects_in_nested_runtime_authentication' {
        . $script:ResolverPath -ValidatePolicyOnly | Out-Null

        $transportNames = if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
            @('HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'NO_PROXY', 'SSL_CERT_FILE', 'SSL_CERT_DIR', 'REQUESTS_CA_BUNDLE', 'CURL_CA_BUNDLE')
        }
        else {
            @('HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'NO_PROXY', 'http_proxy', 'https_proxy', 'all_proxy', 'no_proxy', 'SSL_CERT_FILE', 'SSL_CERT_DIR', 'REQUESTS_CA_BUNDLE', 'CURL_CA_BUNDLE')
        }
        $previousTransportValues = [ordered]@{}
        foreach ($name in $transportNames) {
            $previousTransportValues[$name] = [Environment]::GetEnvironmentVariable($name, [EnvironmentVariableTarget]::Process)
            [Environment]::SetEnvironmentVariable($name, $null, [EnvironmentVariableTarget]::Process)
        }
        $originalTransportFunction = (Get-Command Invoke-WithApprovedGoWebTransport -CommandType Function -ErrorAction Stop).ScriptBlock
        $aliasNames = @(
            'Invoke-WithApprovedGoWebTransport',
            'Assert-NoConflictingGoTransportEnvironment',
            'Assert-GoTransportEnvironmentValues',
            'Get-OfficialLatestStableGoRuntimeVersionFromMetadata',
            'Assert-ApprovedGoRuntimeEvidence'
        )
        $previousAliases = @{}
        foreach ($name in $aliasNames) {
            $previousAlias = Get-Alias -Name $name -ErrorAction SilentlyContinue
            if ($null -ne $previousAlias) { $previousAliases[$name] = [string]$previousAlias.Definition }
            Remove-Item -Path "Alias:$name" -ErrorAction SilentlyContinue
        }

        Set-Item -Path Function:Invoke-WithApprovedGoWebTransport -Value {
            param([scriptblock] $Action)
            @(
                [pscustomobject]@{ version = 'go1.26.7'; stable = $true }
                [pscustomobject]@{ version = 'go1.26.8'; stable = $true }
            )
        }
        Set-Item -Path Function:StandardV1AliasTrap -Value {
            throw 'The caller alias trap was invoked.'
        }
        Set-Alias -Name Invoke-WithApprovedGoWebTransport -Value StandardV1AliasTrap
        Set-Alias -Name Assert-NoConflictingGoTransportEnvironment -Value StandardV1AliasTrap
        Set-Alias -Name Assert-GoTransportEnvironmentValues -Value StandardV1AliasTrap
        Set-Alias -Name Get-OfficialLatestStableGoRuntimeVersionFromMetadata -Value StandardV1AliasTrap
        Set-Alias -Name Assert-ApprovedGoRuntimeEvidence -Value StandardV1AliasTrap
        try {
            $metadataVersion = Get-OfficialLatestStableGoRuntimeVersion
            Assert-Equal $metadataVersion '1.26.8' 'Nested official metadata parsing must ignore a caller alias.'
            $evidenceVersion = Get-ApprovedGoRuntimeVersion `
                -VersionOutput @('go version go1.26.8 linux/amd64') `
                -ExpectedVersionRule 'latest-stable' `
                -ExpectedRuntimeVersion '1.26.8'
            Assert-Equal $evidenceVersion '1.26.8' 'Nested runtime evidence validation must ignore a caller alias.'
        }
        finally {
            foreach ($name in $aliasNames) {
                Remove-Item -Path "Alias:$name" -ErrorAction SilentlyContinue
                if ($previousAliases.ContainsKey($name)) { Set-Alias -Name $name -Value $previousAliases[$name] }
            }
            Remove-Item Function:StandardV1AliasTrap -ErrorAction SilentlyContinue
            Set-Item -Path Function:Invoke-WithApprovedGoWebTransport -Value $originalTransportFunction
            foreach ($entry in $previousTransportValues.GetEnumerator()) {
                [Environment]::SetEnvironmentVariable([string]$entry.Key, $entry.Value, [EnvironmentVariableTarget]::Process)
            }
            . $script:ResolverPath -ValidatePolicyOnly | Out-Null
        }
    }

    # Scenario: Release metadata points the expected wheel name at another host, port, tag or URL variant.
    # Purpose: Bind asset acquisition to the exact approved GitHub release path before digest verification.
    It 'UnitT70_binds_the_SkillSpector_asset_to_the_exact_GitHub_release_path' {
        . $script:ResolverPath -ValidatePolicyOnly | Out-Null

        $resolver = Get-Content -Raw -Encoding UTF8 -LiteralPath $script:ResolverPath
        $boundedStart = $resolver.IndexOf('function Invoke-BoundedGitHubGet')
        $boundedEnd = $resolver.IndexOf('function Get-GitHubHeaders', $boundedStart)
        $boundedBody = $resolver.Substring($boundedStart, $boundedEnd - $boundedStart)
        Assert-Match $boundedBody 'AllowAutoRedirect\s*=\s*\$false' 'GitHub redirects must be followed explicitly so Authorization can be filtered per hop.'
        Assert-Match $boundedBody 'Get-BoundedGitHubRequestHeaders' 'Every GitHub request hop must rebuild its bounded headers.'
        Assert-Match $boundedBody "Host -ceq 'api\.github\.com'" 'Metadata redirects must remain on api.github.com.'

        $tag = 'v2.11.0'
        $file = 'skillspector-2.11.0-py3-none-any.whl'
        $expected = "https://github.com/NVIDIA/SkillSpector/releases/download/$tag/$file"
        Assert-Equal (Get-ApprovedSkillSpectorAssetUri -Value $expected -Tag $tag -FileName $file) $expected 'The exact GitHub release asset URI must be accepted.'

        $cases = @(
            "http://github.com/NVIDIA/SkillSpector/releases/download/$tag/$file",
            "https://example.invalid/NVIDIA/SkillSpector/releases/download/$tag/$file",
            "https://github.com/NVIDIA/SkillSpector/releases/download/$tag/${file}?download=1",
            "https://github.com/NVIDIA/SkillSpector/releases/download/v2.10.0/$file",
            "https://user@github.com/NVIDIA/SkillSpector/releases/download/$tag/$file",
            "https://github.com:444/NVIDIA/SkillSpector/releases/download/$tag/$file"
        )
        foreach ($value in $cases) {
            $errorMessage = $null
            try {
                Get-ApprovedSkillSpectorAssetUri -Value $value -Tag $tag -FileName $file | Out-Null
            }
            catch {
                $errorMessage = $_.Exception.Message
            }
            Assert-Match $errorMessage 'Untrusted SkillSpector release asset URI' "Untrusted release asset URI '$value' must fail closed."
        }

        foreach ($request in @(
            @{ Uri='https://api.github.com/repos/example/other/releases/latest'; OutFile=$null },
            @{ Uri='https://github.com/NVIDIA/SkillSpector/releases/download/v2.11.0/other.whl'; OutFile=(Join-Path $TestDrive 'unapproved.whl') }
        )) {
            $errorMessage = $null
            try {
                Invoke-BoundedGitHubGet -Uri $request.Uri -Headers @{ Authorization='Bearer fixture' } -Stopwatch ([Diagnostics.Stopwatch]::StartNew()) -LimitSeconds 10 -OutFile $request.OutFile | Out-Null
            }
            catch { $errorMessage = $_.Exception.Message }
            Assert-Match $errorMessage 'Untrusted SkillSpector GitHub request URI' "Unapproved GitHub request '$($request.Uri)' must fail before transport."
        }
    }

    # Scenario: A canonical run resolves its Go runtime through the trusted setup supervisor.
    # Purpose: Bind the resolver receipt to the same run, host platform, and runtime identity instead of an ambient PATH lookup.
    It 'UnitT71_records_run_bound_platform_identity_in_the_policy_receipt' {
        $outputPath = Join-Path $TestDrive 'run-bound-policy.json'
        $runId = 'a' * 32
        & $script:ResolverPath -ValidatePolicyOnly -RunId $runId -OutputPath $outputPath | Out-Null
        $rawReceipt = Get-Content -Raw -Encoding UTF8 -LiteralPath $outputPath
        $receipt = $rawReceipt | ConvertFrom-Json

        Assert-Equal $receipt.resolutionRunId $runId 'The resolver receipt must bind to the caller supplied run id.'
        Assert-Match $rawReceipt '"resolvedAtUtc"\s*:\s*"[0-9]{4}-[0-9]{2}-[0-9]{2}T.*Z"' 'The resolver receipt must serialize a UTC resolution timestamp.'
        Assert-True ($null -ne $receipt.executionContext) 'The resolver receipt must record execution platform identity.'
        Assert-Match $receipt.executionContext.os '^(windows|unix|osx|other)$' 'The resolver receipt must record a normalized execution OS.'
        Assert-Match $receipt.executionContext.architecture '^[a-z0-9_-]+$' 'The resolver receipt must record a normalized execution architecture.'
    }

    # Scenario: An explicit advanced resolver call supplies the Go executable selected for that run.
    # Purpose: Preserve run-bound Go path and hash evidence without requiring Go in ordinary workflows.
    It 'UnitT72_keeps_explicit_go_identity_in_the_advanced_resolver_receipt' {
        $resolver = Get-Content -Raw -Encoding UTF8 -LiteralPath $script:ResolverPath
        $gate = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'scripts/Invoke-StandardAuthorityGate.ps1')

        Assert-Match $resolver '\[string\]\s*\$GoCommandPath' 'The resolver must accept the run-resolved Go executable path.'
        Assert-Match $resolver 'goRuntimePath' 'The skill-validator receipt must record the resolved Go executable path.'
        Assert-Match $resolver 'goRuntimeSha256' 'The skill-validator receipt must record the resolved Go executable hash.'
        Assert-Match $gate 'GoCommandPath' 'The authority gate must pass an explicitly resolved Go executable path to the advanced resolver.'
    }
    # Scenario: Caller-supplied output paths are written by two independent resolver/adapter processes.
    # Purpose: Require the same exclusive atomic-create contract for both public JSON report writers.
    It 'UnitT90_requires_exclusive_atomic_creation_for_caller_output_paths' {
        $sources = @(
            @{ Name = 'validation-tool resolver'; Path = $script:ResolverPath; Function = 'Write-ResolverJsonOutput' },
            @{ Name = 'upstream adapter validator'; Path = $script:UpstreamAdapterValidatorPath; Function = 'Write-AdapterJsonOutput' }
        )

        foreach ($entry in $sources) {
            $source = Get-Content -Raw -Encoding UTF8 -LiteralPath $entry.Path
            $functionPattern = '(?s)function\s+' + [regex]::Escape($entry.Function) + '\b.*?(?=\r?\nfunction\s|\r?\ntry\s\{|\z)'
            Assert-Match $source $functionPattern "The $($entry.Name) must have a dedicated caller-output writer."
            $functionMatch = [regex]::Match($source, $functionPattern)
            $writerBody = $functionMatch.Value
            Assert-Match $writerBody '\[System\.IO\.File\]::Open\(\s*\$fullPath\s*,\s*\[System\.IO\.FileMode\]::CreateNew\s*,\s*\[System\.IO\.FileAccess\]::Write\s*,\s*\[System\.IO\.FileShare\]::None' "The $($entry.Name) caller-output writer must use exclusive FileMode.CreateNew/FileAccess.Write/FileShare.None."
            Assert-Match $writerBody 'UTF8Encoding\(\$false\)' "The $($entry.Name) caller-output writer must use UTF-8 without a BOM."
            Assert-Match $writerBody '(?s)try\s*\{.*?finally\s*\{' "The $($entry.Name) caller-output writer must release its stream in a finally block."
            Assert-NotMatch $writerBody 'WriteAllText|FileMode\]::Create\b' "The $($entry.Name) caller-output writer must not use check-then-write or overwriting FileMode.Create."
            Assert-Match $source ([regex]::Escape($entry.Function) + '\s+-Path\s+\$OutputPath') "The $($entry.Name) must route caller output through its atomic writer."
        }
    }

    # Scenario: A caller points either public report writer at an existing file containing unrelated bytes.
    # Purpose: Prove fail-closed existing-file behavior and byte preservation for both OutputPath contracts.
    It 'UnitT91_rejects_existing_caller_output_without_mutation' {
        $previousErrorActionPreference = $ErrorActionPreference
        try {
            $ErrorActionPreference = 'Stop'
            $sentinel = (New-Object Text.UTF8Encoding($false)).GetBytes('existing-report-must-remain-byte-identical')
            $childScript = Join-Path $TestDrive 'existing-output-conflict-child.ps1'
            Write-TestUtf8File -Path $childScript -Text @'
param(
    [Parameter(Mandatory = $true)][ValidateSet('resolver', 'adapter')][string] $Mode,
    [Parameter(Mandatory = $true)][string] $ResolverPath,
    [Parameter(Mandatory = $true)][string] $AdapterPath,
    [Parameter(Mandatory = $true)][string] $ResolverPolicyPath,
    [Parameter(Mandatory = $true)][string] $AdapterPolicyPath,
    [Parameter(Mandatory = $true)][string] $PackageRoot,
    [Parameter(Mandatory = $true)][string] $OutputPath
)
$ErrorActionPreference = 'Stop'
$failureText = $null
try {
    if ($Mode -ceq 'resolver') {
        & $ResolverPath -PolicyPath $ResolverPolicyPath -ValidatePolicyOnly -OutputPath $OutputPath -ErrorAction Stop | Out-Null
    }
    else {
        & $AdapterPath -PackageRoot $PackageRoot -PolicyPath $AdapterPolicyPath -OutputPath $OutputPath -ErrorAction Stop | Out-Null
    }
}
catch {
    $failureText = $_.Exception.ToString()
}
if ([string]::IsNullOrWhiteSpace($failureText)) {
    [Console]::Error.WriteLine('Expected an existing OutputPath conflict, but the command completed successfully.')
    exit 2
}
[Console]::Error.WriteLine($failureText)
if ($failureText -match 'writer-error-kind=existing-output') {
    exit 0
}
exit 1
'@

            $powerShellExecutable = Get-TestPowerShellExecutable
            $adapterRoot = Join-Path $TestDrive 'existing-adapter-package'
            [void](New-Item -ItemType Directory -Path $adapterRoot -Force)
            foreach ($case in @(
                [pscustomobject]@{
                    Mode = 'resolver'
                    OutputPath = Join-Path $TestDrive 'existing-resolver-output.json'
                    PackageRoot = $adapterRoot
                    PolicyPath = $script:ToolchainPath
                    AdapterPolicyPath = $script:UpstreamAdapterPolicyPath
                    ErrorMessage = 'The resolver must report a stable existing-output conflict marker.'
                    BytesMessage = 'The resolver must not mutate an existing caller output file.'
                }
                [pscustomobject]@{
                    Mode = 'adapter'
                    OutputPath = Join-Path $TestDrive 'existing-adapter-output.json'
                    PackageRoot = $adapterRoot
                    PolicyPath = $script:ToolchainPath
                    AdapterPolicyPath = $script:UpstreamAdapterPolicyPath
                    ErrorMessage = 'The upstream adapter must report a stable existing-output conflict marker.'
                    BytesMessage = 'The upstream adapter must not mutate an existing caller output file.'
                }
            )) {
                [IO.File]::WriteAllBytes($case.OutputPath, $sentinel)
                $before = [IO.File]::ReadAllBytes($case.OutputPath)
                $arguments = @(
                    '-NoLogo', '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass',
                    '-File', ('"' + $childScript + '"'),
                    '-Mode', [string]$case.Mode,
                    '-ResolverPath', ('"' + $script:ResolverPath + '"'),
                    '-AdapterPath', ('"' + $script:UpstreamAdapterValidatorPath + '"'),
                    '-ResolverPolicyPath', ('"' + $case.PolicyPath + '"'),
                    '-AdapterPolicyPath', ('"' + $case.AdapterPolicyPath + '"'),
                    '-PackageRoot', ('"' + $case.PackageRoot + '"'),
                    '-OutputPath', ('"' + $case.OutputPath + '"')
                )
                $startInfo = New-Object System.Diagnostics.ProcessStartInfo
                $startInfo.FileName = $powerShellExecutable
                $startInfo.Arguments = $arguments -join ' '
                $startInfo.UseShellExecute = $false
                $startInfo.CreateNoWindow = $true
                $startInfo.RedirectStandardOutput = $true
                $startInfo.RedirectStandardError = $true
                $process = New-Object System.Diagnostics.Process
                $process.StartInfo = $startInfo
                try {
                    if (-not $process.Start()) { throw "Unable to start existing $($case.Mode) output conflict probe." }
                    $stdoutTask = $process.StandardOutput.ReadToEndAsync()
                    $stderrTask = $process.StandardError.ReadToEndAsync()
                    if (-not $process.WaitForExit(15000)) {
                        try { $process.Kill() } catch { }
                        throw "Existing $($case.Mode) output conflict probe did not finish within 15 seconds."
                    }
                    $process.WaitForExit()
                    $exitCode = [int]$process.ExitCode
                    $stdout = [string]$stdoutTask.Result
                    $stderr = [string]$stderrTask.Result
                }
                finally {
                    $process.Dispose()
                }
                Assert-Equal $exitCode 0 "The isolated $($case.Mode) output conflict probe must catch the expected writer error. stdout='$stdout' stderr='$stderr'."
                Assert-Match $stderr 'writer-error-kind=existing-output' $case.ErrorMessage
                Assert-TestBytesEqual -Actual ([IO.File]::ReadAllBytes($case.OutputPath)) -Expected $before -Message $case.BytesMessage
            }
        }
        finally {
            $ErrorActionPreference = $previousErrorActionPreference
        }
    }

    # Scenario: Two processes pass the same not-yet-created OutputPath after a deterministic file barrier.
    # Purpose: Prove that exactly one writer wins, the loser fails closed, and the winner leaves complete BOM-free JSON.
    It 'UnitT92_allows_exactly_one_concurrent_output_writer_for_each_public_report' {
        $childScript = Join-Path $TestDrive 'atomic-output-writer-child.ps1'
        Write-TestUtf8File -Path $childScript -Text @'
param(
    [Parameter(Mandatory = $true)][ValidateSet('resolver', 'adapter')][string] $Mode,
    [Parameter(Mandatory = $true)][string] $ResolverPath,
    [Parameter(Mandatory = $true)][string] $AdapterPath,
    [Parameter(Mandatory = $true)][string] $ResolverPolicyPath,
    [Parameter(Mandatory = $true)][string] $AdapterPolicyPath,
    [Parameter(Mandatory = $true)][string] $PackageRoot,
    [Parameter(Mandatory = $true)][string] $OutputPath,
    [Parameter(Mandatory = $true)][string] $SyncRoot,
    [Parameter(Mandatory = $true)][int] $Index
)
$ErrorActionPreference = 'Stop'
$readyPath = Join-Path $SyncRoot ("ready-{0}" -f $Index)
$readyStream = [System.IO.File]::Open(
    $readyPath,
    [System.IO.FileMode]::CreateNew,
    [System.IO.FileAccess]::Write,
    [System.IO.FileShare]::None
)
try { $readyStream.Flush() }
finally { $readyStream.Dispose() }

$releasePath = Join-Path $SyncRoot 'release'
while (-not (Test-Path -LiteralPath $releasePath -PathType Leaf)) {
    [System.Threading.Thread]::Yield() | Out-Null
}

try {
    if ($Mode -ceq 'resolver') {
        & $ResolverPath -PolicyPath $ResolverPolicyPath -ValidatePolicyOnly -OutputPath $OutputPath | Out-Null
    }
    else {
        & $AdapterPath -PackageRoot $PackageRoot -PolicyPath $AdapterPolicyPath -OutputPath $OutputPath | Out-Null
    }
    exit 0
}
catch {
    [Console]::Error.WriteLine([string]$_.Exception.Message)
    exit 1
}
'@

        $powerShellExecutable = Get-TestPowerShellExecutable
        foreach ($mode in @('resolver', 'adapter')) {
            $syncRoot = Join-Path $TestDrive ("atomic-output-race-{0}" -f $mode)
            [void](New-Item -ItemType Directory -Path $syncRoot -Force)
            $packageRoot = Join-Path $syncRoot 'package'
            [void](New-Item -ItemType Directory -Path $packageRoot -Force)
            $outputPath = Join-Path $syncRoot 'report.json'
            $children = @()
            try {
                foreach ($index in 1..2) {
                    $arguments = @(
                        '-NoLogo', '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass',
                        '-File', ('"' + $childScript + '"'),
                        '-Mode', $mode,
                        '-ResolverPath', ('"' + $script:ResolverPath + '"'),
                        '-AdapterPath', ('"' + $script:UpstreamAdapterValidatorPath + '"'),
                        '-ResolverPolicyPath', ('"' + $script:ToolchainPath + '"'),
                        '-AdapterPolicyPath', ('"' + $script:UpstreamAdapterPolicyPath + '"'),
                        '-PackageRoot', ('"' + $packageRoot + '"'),
                        '-OutputPath', ('"' + $outputPath + '"'),
                        '-SyncRoot', ('"' + $syncRoot + '"'),
                        '-Index', [string]$index
                    )
                    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
                    $startInfo.FileName = $powerShellExecutable
                    $startInfo.Arguments = $arguments -join ' '
                    $startInfo.UseShellExecute = $false
                    $startInfo.CreateNoWindow = $true
                    $startInfo.RedirectStandardOutput = $true
                    $startInfo.RedirectStandardError = $true
                    $process = New-Object System.Diagnostics.Process
                    $process.StartInfo = $startInfo
                    if (-not $process.Start()) { throw "Unable to start atomic $mode writer $index." }
                    $children += [pscustomobject]@{
                        Process = $process
                        Stdout = $process.StandardOutput.ReadToEndAsync()
                        Stderr = $process.StandardError.ReadToEndAsync()
                    }
                }

                $deadline = [DateTime]::UtcNow.AddSeconds(15)
                while (@(Get-ChildItem -LiteralPath $syncRoot -Filter 'ready-*' -File -ErrorAction SilentlyContinue).Count -lt 2) {
                    if ([DateTime]::UtcNow -gt $deadline) {
                        $diagnostics=@($children | ForEach-Object {
                            if($_.Process.HasExited -and $_.Stderr.IsCompleted){"exit=$($_.Process.ExitCode): $($_.Stderr.Result)"}
                            else {'writer still running'}
                        }) -join '; '
                        throw "Atomic $mode writers did not reach the deterministic barrier. $diagnostics"
                    }
                    [System.Threading.Thread]::Yield() | Out-Null
                }
                $releaseStream = [System.IO.File]::Open(
                    (Join-Path $syncRoot 'release'),
                    [System.IO.FileMode]::CreateNew,
                    [System.IO.FileAccess]::Write,
                    [System.IO.FileShare]::None
                )
                try { $releaseStream.Flush() }
                finally { $releaseStream.Dispose() }

                $exitCodes = @()
                foreach ($child in $children) {
                    if (-not $child.Process.WaitForExit(15000)) {
                        throw "Atomic $mode writer did not finish."
                    }
                    $child.Process.WaitForExit()
                    $exitCodes += [int]$child.Process.ExitCode
                    [void]$child.Stdout.Result
                    [void]$child.Stderr.Result
                }
            }
            finally {
                foreach ($child in $children) {
                    if (-not $child.Process.HasExited) {
                        try { $child.Process.Kill() } catch { }
                    }
                    $child.Process.Dispose()
                }
            }

            Assert-Equal (@($exitCodes | Where-Object { $_ -eq 0 }).Count) 1 "Exactly one concurrent $mode OutputPath writer must succeed."
            Assert-Equal (@($exitCodes | Where-Object { $_ -ne 0 }).Count) 1 "Exactly one concurrent $mode OutputPath writer must fail closed."
            $json = [IO.File]::ReadAllText($outputPath)
            $parsed = $null
            try { $parsed = $json | ConvertFrom-Json }
            catch { throw "The winning $mode OutputPath writer did not leave parseable JSON: $($_.Exception.Message)" }
            Assert-True ($null -ne $parsed) "The winning $mode OutputPath writer must leave a complete JSON document."
            $bytes = [IO.File]::ReadAllBytes($outputPath)
            Assert-False ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) "The winning $mode OutputPath writer must emit UTF-8 without a BOM."
        }
    }

    # Scenario: A resolver change introduces a second lifecycle policy or detaches lifecycle evidence from Standard v1.
    # Purpose: Ensure resolver hardening keeps lifecycle semantics in the central standards authority and does not replace them.
    It 'UnitT80_keeps_managed_lifecycle_policy_outside_the_validation_tool_resolver' {
        Assert-True (Test-Path -LiteralPath $script:LifecyclePath -PathType Leaf) 'Managed lifecycle policy must remain in the central standards directory.'
        Assert-True (Test-Path -LiteralPath $script:LifecycleSchemaPath -PathType Leaf) 'Managed lifecycle evidence schema must remain in the central standards directory.'
        $lifecycle = Get-Content -Raw -Encoding UTF8 -LiteralPath $script:LifecyclePath
        $schema = Get-Content -Raw -Encoding UTF8 -LiteralPath $script:LifecycleSchemaPath | ConvertFrom-Json
        $resolver = Get-Content -Raw -Encoding UTF8 -LiteralPath $script:ResolverPath

        Assert-Match $lifecycle 'destructiveChangeAllowed' 'Lifecycle policy must define explicit destructive-change evidence.'
        Assert-Match $lifecycle 'transaction-owned staged snapshot' 'Lifecycle policy must define transaction-owned candidate staging.'
        Assert-Equal $schema.title 'Managed Skill lifecycle evidence v1' 'Lifecycle evidence schema must remain the v1 central contract.'
        Assert-NotMatch $resolver 'function (Resolve|Invoke)-ManagedSkillLifecycle' 'Validation tool resolver must not grow a repository-local lifecycle policy entry point.'
    }

    # Scenario: Plugin or marketplace support is added to the validation-tool resolver as an implicit policy path.
    # Purpose: Keep upstream packaging and MCP discovery in the central adapter decision record rather than a second resolver policy.
    It 'UnitT90_keeps_upstream_packaging_and_discovery_outside_the_validation_tool_resolver' {
        $upstreamPath = Join-Path $script:RepositoryRoot 'docs/standards/upstream-interoperability.md'
        Assert-True (Test-Path -LiteralPath $upstreamPath -PathType Leaf) 'Upstream interoperability policy must remain in the central standards directory.'
        $upstream = Get-Content -Raw -Encoding UTF8 -LiteralPath $upstreamPath
        $resolver = Get-Content -Raw -Encoding UTF8 -LiteralPath $script:ResolverPath

        Assert-Match $upstream 'adapter' 'Upstream packaging must be described as an explicit adapter boundary.'
        Assert-Match $upstream 'dynamic.*discovery' 'Dynamic MCP discovery must be explicitly bounded.'
        Assert-Match $upstream 'SYP-192 Gate 1' 'Plugin package conformance must remain in the central Gate 1 decision.'
        Assert-Match $upstream 'skill-validator' 'The central decision must retain skill-validator as a package gate.'
        Assert-Match $upstream 'skill-tools check' 'The central decision must retain skill-tools check as a package gate.'
        Assert-Match $upstream 'marketplace\.json' 'Marketplace policy must remain an explicit adapter boundary.'
        Assert-NotMatch $resolver '\.codex-plugin/plugin\.json|\.mcp\.json|marketplace\.json|upstream-adapter\.json' 'Validation-tool resolution must not become an upstream packaging or marketplace policy engine.'
    }

    # Scenario: Canonical validation/security policy remains structured source data while ordinary execution is simplified.
    # Purpose: Keep policy and inactive-proposal checks authoritative without restoring retired semantic stages to the ordinary gate or resolver.
    It 'UnitT100_keeps_canonical_policy_data_separate_from_the_ordinary_gate_and_resolver' {
        Assert-True (Test-Path -LiteralPath $script:ValidationSecurityGatePath -PathType Leaf) 'Canonical validation/security policy must remain in the central standards directory.'
        Assert-True (Test-Path -LiteralPath $script:AuthorityGatePath -PathType Leaf) 'Canonical authority gate must remain available.'
        $policy = Get-Content -Raw -Encoding UTF8 -LiteralPath $script:ValidationSecurityGatePath | ConvertFrom-Json
        $resolver = Get-Content -Raw -Encoding UTF8 -LiteralPath $script:ResolverPath
        $gate = Get-Content -Raw -Encoding UTF8 -LiteralPath $script:AuthorityGatePath
        $normalMain = $gate.Substring($gate.IndexOf('if ($BindingOnly) {'))
        $proposal = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'docs/standards/pr12-source-merge-exception-proposal.json') | ConvertFrom-Json

        Assert-Equal $proposal.status 'proposed' 'The PR12 scanner limitation must remain an inactive policy proposal.'
        Assert-Equal $proposal.scannerSource 'NVIDIA/SkillSpector' 'The proposal must not substitute a private scanner source.'
        Assert-Equal $proposal.scannerVersion '2.12.0' 'The proposal must bind the observed official scanner version.'
        Assert-False ([bool]$proposal.releaseEligible) 'A source proposal cannot authorize release.'
        Assert-NotMatch $resolver 'pr12-source-merge-exception-proposal|sourceMergeExceptionProposal|pr12-source-merge-adoption|sourceMergeDecision' 'Tool resolver must not accept a source merge exception or adoption as tool provenance.'

        Assert-Equal $policy.policy 'canonical-validation-security-gate-v1' 'Canonical validation/security policy identity must remain central.'
        Assert-Equal $policy.security.semanticPreflight.sourceBinding 'llm-input-equals-strict-utf8-decoding-of-verified-source-bytes' 'Semantic preflight input binding must remain in central policy.'
        Assert-Equal $policy.security.semanticPreflight.providerInventoryBinding 'full-byte-manifest-plus-authenticated-provider-text-subset-with-strict-utf8-v1-digest' 'Semantic preflight provider-text inventory binding must remain central.'
        foreach ($semanticSuite in @('standard-semantic-inventory-probe.Advanced.ps1','standard-semantic-preflight.Advanced.ps1','standard-semantic-raw-graph.Advanced.ps1')) {
            $suitePath = Join-Path $PSScriptRoot $semanticSuite
            Assert-True (Test-Path -LiteralPath $suitePath -PathType Leaf) "Semantic diagnostic suite '$semanticSuite' must remain available for explicit diagnosis."
            Assert-NotMatch $gate ([regex]::Escape($semanticSuite)) "The ordinary authority gate must not execute diagnostic suite '$semanticSuite'."
        }
        Assert-NotMatch $gate 'standard-semantic-bridge\.Tests\.ps1' 'The ordinary authority gate must not call the retained SYP-212 test file by path.'
        foreach ($isolatedPythonSuite in @('standard-semantic-inventory-probe.Advanced.ps1','standard-semantic-raw-graph.Advanced.ps1')) {
            $suiteText = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $PSScriptRoot $isolatedPythonSuite)
            Assert-Match $suiteText '& \$script:Python -I -B' "Semantic diagnostic suite '$isolatedPythonSuite' must request isolated Python startup."
        }
        Assert-Equal $policy.security.semanticPreflight.workBinding 'one-successful-provider-call-per-planned-work-item-with-matching-analyzer-path-and-interval' 'Semantic preflight per-work provider-call binding must remain central.'
        Assert-Equal $policy.security.semanticPreflight.jsonPropertyBinding 'reject-decoded-duplicate-properties-with-ordinal-ignore-case-semantics-before-deserialization' 'Semantic preflight JSON property-collision handling must remain central.'
        $semanticPreflightNonAuthority = @($policy.security.semanticPreflight.nonAuthority)
        Assert-Equal $semanticPreflightNonAuthority.Count 2 'Unsigned preflight must declare both non-authority boundaries.'
        Assert-Equal $semanticPreflightNonAuthority[0] 'cannot-satisfy-semantic-evidence' 'Unsigned preflight must not satisfy semantic evidence.'
        Assert-Equal $semanticPreflightNonAuthority[1] 'cannot-authorize-release' 'Unsigned preflight must not authorize release.'
        Assert-NotMatch $normalMain 'Assert-AuthorityValidationSecurityGate|validation-security-gate\.json|semanticPreflight|STANDARD_AUTHORITY_PYTHON|one-successful-provider-call-per-planned-work-item' 'The ordinary authority gate must not execute the retired policy-controlled semantic or external stages.'
        Assert-NotMatch $resolver 'canonical-validation-security-gate-v1|Assert-AuthorityValidationSecurityGate|semantic-scan-preflight-v1' 'Validation-tool resolver must not become a stage/severity or semantic-preflight policy engine.'
    }

    # Scenario: A still-fresh signed package-adapter receipt from an earlier run is presented to the central runner.
    # Purpose: Keep the resolver receipt bound to the current trusted-supervisor launch and prevent cross-run replay.
    It 'UnitT101_requires_the_current_supervisor_run_binding_before_accepting_a_resolver_receipt' {
        $runnerPath = Join-Path $script:RepositoryRoot 'scripts/Invoke-StandardValidation.ps1'
        $runner = Get-Content -Raw -Encoding UTF8 -LiteralPath $runnerPath
        $functionMatch = [regex]::Match($runner, '(?s)function\s+Get-StandardValidationProductionRunId\b.*?(?=\r?\nfunction\s|\z)')
        Assert-True $functionMatch.Success 'The central runner must expose a production resolver run-binding function.'
        $function = $functionMatch.Value
        Assert-Match $function '\[guid\]\s*\$ExpectedRunId' 'Production receipt validation must receive the current supervisor run binding.'
        Assert-Match $function '-RunId\s+\$ExpectedRunId' 'The package-adapter receipt must be authenticated against the current supervisor run.'
        Assert-NotMatch $function '-RunId\s+\$null' 'Production receipt validation must not accept an unbound resolver run ID.'
        Assert-Match $function 'different validation run|current trusted-supervisor validation run' 'Cross-run resolver receipt replay must fail closed.'
    }

    # Scenario: A resolver receipt path is replaced between the file read and a later provenance check.
    # Purpose: Keep receipt authentication, parsed receipt fields, and the recorded receipt hash on one immutable byte snapshot.
    It 'UnitT102_binds_receipt_validation_to_one_byte_snapshot' {
        $runnerPath = Join-Path $script:RepositoryRoot 'scripts/Invoke-StandardValidation.ps1'
        $runner = Get-Content -Raw -Encoding UTF8 -LiteralPath $runnerPath
        $functionMatch = [regex]::Match($runner, '(?s)function\s+Assert-StandardValidationToolReceipt\b.*?(?=\r?\nfunction\s|\z)')
        Assert-True $functionMatch.Success 'The central runner must expose the resolver receipt validation function.'
        $function = $functionMatch.Value
        Assert-Match $function 'Get-StandardValidationJsonSnapshot\s+-Path\s+\$receiptPath' 'Resolver receipt validation must read one retained receipt byte snapshot.'
        Assert-Match $function '\$receiptSnapshot\.sha256' 'Resolver receipt validation must bind provenance to the snapshot hash.'
        Assert-Match $function '\$receipt\s*=\s*\$receiptSnapshot\.value' 'Resolver receipt validation must consume fields parsed from the retained snapshot.'
        Assert-NotMatch $function 'Get-StandardValidationJson\s+-Path\s+\$receiptPath' 'Resolver receipt validation must not parse a separately reread receipt path.'

        $root = Join-Path $TestDrive 'resolver-receipt-byte-snapshot'
        $candidateRoot = Join-Path $root 'candidate'
        $artifactsRoot = Join-Path $root 'artifacts'
        $trustedRoot = Join-Path $root 'trusted'
        foreach ($path in @($candidateRoot, $artifactsRoot, $trustedRoot)) {
            [void](New-Item -ItemType Directory -Path $path -Force)
        }
        $adapterPath = Join-Path $root 'adapter.json'
        . $runnerPath `
            -CandidateRoot $candidateRoot `
            -AdapterPath $adapterPath `
            -ArtifactsRoot $artifactsRoot `
            -SourceRepository 'https://example.com/example/skills.git' `
            -SourceRevision ('a' * 40) `
            -BaseRevision ('b' * 40) `
            -EventName 'local' `
            -TrustedToolRoot $trustedRoot `
            -DefineFunctionsOnly
        $receiptPath = Join-Path $root 'resolver-receipt.json'
        Write-TestUtf8File -Path $receiptPath -Text '{"identity":"authenticated-A"}'
        $snapshot = Get-StandardValidationJsonSnapshot -Path $receiptPath -Context 'resolver receipt substitution snapshot'
        $snapshotSha256 = [string]$snapshot.sha256
        Write-TestUtf8File -Path $receiptPath -Text '{"identity":"replacement-B"}'
        Assert-Equal $snapshot.value.identity 'authenticated-A' 'Receipt substitution must not change the parsed value retained for validation.'
        Assert-Equal $snapshot.sha256 $snapshotSha256 'Receipt substitution must retain the hash of the authenticated receipt bytes.'
        Assert-False ((Get-StandardValidationFileSha256 -Path $receiptPath -Context 'replacement resolver receipt') -ceq $snapshotSha256) 'The regression must replace the live receipt path after snapshot capture.'
    }
}
Describe 'Installed closure path identity' {
    BeforeAll {
        $resolver = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/Resolve-StandardValidationTool.ps1'
        . $resolver -ValidatePolicyOnly | Out-Null
        function Assert-ClosureCondition {
            param([bool] $Condition, [string] $Message)
            if (-not $Condition) { throw $Message }
        }
        function Assert-ClosureFailure {
            param([scriptblock] $Action, [string] $MessageFragment)
            $failure = ''
            try { & $Action } catch { $failure = $_.Exception.Message }
            if ([string]::IsNullOrEmpty($failure) -or
                $failure.IndexOf($MessageFragment, [StringComparison]::Ordinal) -lt 0) {
                throw "Expected closure failure containing '$MessageFragment'; actual='$failure'."
            }
        }
    }

    # Scenario: A large installed inventory and a smaller identical sample are sorted.
    # Purpose: Verify byte-identical Ordinal output and preserve the bounded sorting complexity contract without a wall-clock ratio.
    It 'UnitT30_PreservesLargeOrdinalInventoryAndImprovesSorting' {
        $entries = @(0..15278 | ForEach-Object { [pscustomobject]@{ path = ('lib/{0:D5}.py' -f (($_ * 7919) % 15279)); sha256 = ('a' * 64) } })
        $watch = [Diagnostics.Stopwatch]::StartNew()
        $actual = @(Get-ResolverOrderedClosureEntries -Entries $entries)
        $watch.Stop()
        $largeMs = $watch.Elapsed.TotalMilliseconds
        $expectedPaths = [string[]]@($entries | ForEach-Object { $_.path })
        [Array]::Sort($expectedPaths, [StringComparer]::Ordinal)
        $actualBytes = [Text.Encoding]::UTF8.GetBytes(($actual | ForEach-Object { "$($_.path)`t$($_.sha256)`n" }) -join '')
        $expectedBytes = [Text.Encoding]::UTF8.GetBytes(($expectedPaths | ForEach-Object { "$_`t$('a' * 64)`n" }) -join '')
        Assert-ClosureCondition ([string]::Equals([Convert]::ToBase64String($actualBytes), [Convert]::ToBase64String($expectedBytes), [StringComparison]::Ordinal)) 'Large closure canonical bytes differ.'
        Assert-ClosureCondition ($largeMs -lt 10000) 'Large Ordinal sort exceeded its bounded time.'
        $sample = @($entries | Select-Object -First 1024)
        $old = New-Object 'System.Collections.Generic.List[object]'
        $oldComparisonCount = 0
        foreach ($entry in $sample) {
            $insertAt = 0
            while ($insertAt -lt $old.Count) {
                $oldComparisonCount++
                if ([string]::Compare([string]$old[$insertAt].path, [string]$entry.path, [StringComparison]::Ordinal) -ge 0) { break }
                $insertAt++
            }
            $old.Insert($insertAt, $entry)
        }
        $new = @(Get-ResolverOrderedClosureEntries -Entries $sample)
        Assert-ClosureCondition ([string]::Equals(($new.path -join "`n"), ($old.path -join "`n"), [StringComparison]::Ordinal)) 'Old and new Ordinal order differ.'
        $resolver = Get-Content -Raw -Encoding UTF8 -LiteralPath $script:ResolverPath
        $orderingFunctionMatch = [regex]::Match($resolver, '(?s)function\s+Get-ResolverOrderedClosureEntries\b.*?(?=\r?\nfunction\s|\z)')
        Assert-ClosureCondition $orderingFunctionMatch.Success 'The resolver ordering function was not found for its complexity contract.'
        $orderingFunction = $orderingFunctionMatch.Value
        Assert-ClosureCondition ($orderingFunction -match 'System\.Collections\.Generic\.SortedDictionary\[string,object\]') 'Resolver ordering must use a balanced ordered map with logarithmic insertion complexity.'
        Assert-ClosureCondition ($orderingFunction -match '\[StringComparer\]::Ordinal') 'Resolver ordering must retain ordinal comparison semantics.'
        Assert-ClosureCondition ($orderingFunction -notmatch 'List\[object\]|\.Insert\s*\(') 'Resolver ordering must not regress to linear insertion into a growing list.'
        $quadraticComparisonFloor = [int](($sample.Count * ($sample.Count - 1)) / 8)
        Assert-ClosureCondition ($oldComparisonCount -gt $quadraticComparisonFloor) 'The deterministic sample must retain a superlinear insertion-sort comparison baseline.'
        Write-Host "Ordinal sort: 15279 entries=$largeMs ms; identical 1024 entries; insertion baseline comparisons=$oldComparisonCount; implementation=SortedDictionary."
    }

    # Scenario: Sorting is called with duplicate ordinal paths, or no entries.
    # Purpose: Preserve fail-closed duplicate detection and an empty helper result.
    It 'UnitT40_RejectsDuplicateSortPathsAndAcceptsEmptyInput' {
        Assert-ClosureFailure { Get-ResolverOrderedClosureEntries -Entries @(@{ path = 'a' }, @{ path = 'a' }) } 'duplicate path'
        Assert-ClosureCondition (@(Get-ResolverOrderedClosureEntries -Entries @()).Count -eq 0) 'Empty input must yield no closure entries.'
    }

    # Scenario: Enumeration supplies two names that normalize to the same Unicode NFC path.
    # Purpose: Enforce the existing collision contract independently of PowerShell culture comparisons.
    It 'UnitT45_RejectsUnicodeNormalizedInventoryOnEveryFilesystem' {
        $root = Join-Path $TestDrive 'unicode-collision'
        [void](New-Item -ItemType Directory -Path $root)
        $script:unicodeFixtureRoot=$root
        [IO.File]::WriteAllText((Join-Path $root "$([char]0xE9).txt"),'one')
        [IO.File]::WriteAllText((Join-Path $root "e$([char]0x301).txt"),'two')
        Mock Get-ChildItem {
            [IO.FileInfo]::new((Join-Path $script:unicodeFixtureRoot "$([char]0xE9).txt"))
            [IO.FileInfo]::new((Join-Path $script:unicodeFixtureRoot "e$([char]0x301).txt"))
        } -ParameterFilter { $LiteralPath -eq $script:unicodeFixtureRoot }
        Assert-ClosureFailure { Get-DirectoryClosureIdentity -Path $root } 'Unicode-normalization-colliding'
        Assert-ClosureFailure { Get-DirectoryClosureIdentity -Path $root -ParallelContentHash } 'Unicode-normalization-colliding'
    }

    if(-not [Runtime.InteropServices.RuntimeInformation]::IsOSPlatform([Runtime.InteropServices.OSPlatform]::OSX)) {
    # Scenario: A filesystem supports two physically distinct NFC-equivalent names.
    # Purpose: Retain the real enumeration integration in addition to the portable unit case.
    It 'InterT10_RejectsDistinctUnicodeNormalizedFilenames' {
        $root=Join-Path $TestDrive 'unicode-collision-real'
        [void][IO.Directory]::CreateDirectory($root)
        [IO.File]::WriteAllText((Join-Path $root "$([char]0xE9).txt"),'one')
        [IO.File]::WriteAllText((Join-Path $root "e$([char]0x301).txt"),'two')
        Assert-ClosureCondition (@(Get-ChildItem -LiteralPath $root -File).Count -eq 2) 'The Unicode fixture requires two distinct filenames.'
        Assert-ClosureFailure { Get-DirectoryClosureIdentity -Path $root } 'Unicode-normalization-colliding'
        Assert-ClosureFailure { Get-DirectoryClosureIdentity -Path $root -ParallelContentHash } 'Unicode-normalization-colliding'
    }
    }

    # Scenario: Case-varied and non-ASCII filenames have no normalization collision.
    # Purpose: Preserve exact Ordinal ordering, canonical UTF-8 bytes and final SHA-256.
    It 'InterT20_PreservesCanonicalClosureBytes' {
        $root = Join-Path $TestDrive 'ordinal-closure'
        [void](New-Item -ItemType Directory -Path $root)
        $names = [string[]]@('a.txt', 'Z.txt', "$([char]0xE9).txt", "$([char]0x4E2D).txt")
        foreach ($name in $names) { [IO.File]::WriteAllText((Join-Path $root $name), $name, [Text.UTF8Encoding]::new($false)) }
        $identity = Get-DirectoryClosureIdentity -Path $root
        $parallelIdentity = Get-DirectoryClosureIdentity -Path $root -ParallelContentHash
        Assert-ClosureCondition ([string]::Equals($identity.sha256, $parallelIdentity.sha256, [StringComparison]::Ordinal)) 'Parallel Unicode closure digest differs.'
        [Array]::Sort($names, [StringComparer]::Ordinal)
        $expected = ($names | ForEach-Object { "$_`t$((Get-FileHash -LiteralPath (Join-Path $root $_) -Algorithm SHA256).Hash.ToLowerInvariant())`n" }) -join ''
        $actual = ($identity.entries | ForEach-Object { "$($_.path)`t$($_.sha256)`n" }) -join ''
        Assert-ClosureCondition ([string]::Equals([Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($actual)), [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($expected)), [StringComparison]::Ordinal)) 'Canonical UTF-8 bytes differ.'
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $expectedHash = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($expected))).Replace('-', '').ToLowerInvariant() }
        finally { $sha.Dispose() }
        Assert-ClosureCondition ([string]::Equals($identity.sha256, $expectedHash, [StringComparison]::Ordinal)) 'Canonical closure digest differs.'
        [IO.File]::AppendAllText((Join-Path $root 'a.txt'), 'changed')
        Assert-ClosureCondition (-not [string]::Equals((Get-DirectoryClosureIdentity -Path $root).sha256, $identity.sha256, [StringComparison]::Ordinal)) 'Content tampering must change the closure digest.'
    }
}

Describe 'Pester resolver payload trust boundary' {
    BeforeAll {
        $script:PesterResolverPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/Resolve-StandardValidationTool.ps1'
        $script:PesterPolicyPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'docs/standards/validation-toolchain.json'
        . $script:PesterResolverPath -PolicyPath $script:PesterPolicyPath -ValidatePolicyOnly | Out-Null

        function Assert-PesterBoundaryCondition {
            param([bool] $Condition, [string] $Message)
            if (-not $Condition) { throw $Message }
        }

        function Assert-PesterBoundaryError {
            param([scriptblock] $Action, [string] $Pattern, [string] $Message)
            $actualError = $null
            try { & $Action | Out-Null }
            catch { $actualError = $_.Exception.Message }
            if ([string]::IsNullOrEmpty($actualError) -or $actualError -notmatch $Pattern) {
                throw "$Message Actual='$actualError'."
            }
        }
    }

    # Scenario: Both protected entrypoints select their generation before entering the existing preparation chain.
    # Purpose: Compatibility shares the canonical resolver and cannot create a second tool acquisition policy.
    It 'UnitT65_keeps_both_consumer_entries_on_the_same_canonical_preparation_chain' {
        # Given
        $root=Split-Path -Parent $PSScriptRoot
        $module=Get-Content -Raw (Join-Path $root 'scripts/consumer/ConsumerGate.psm1')
        # When / Then
        foreach($entry in @('Invoke-ConsumerSourceGate.ps1','Invoke-CentralLockCheck.ps1')){
            $text=Get-Content -Raw (Join-Path $root ('scripts/consumer/'+$entry))
            $text|Should Match 'Invoke-GateCredentialScopedPreparation'
            $text|Should Not Match 'Save-Module|Find-Module|Resolve-Pester'
        }
        $module|Should Match 'LegacyCompatibility'
        $module|Should Match "foreach\(\`$tool in @\('pester','skill-validator','skill-tools','skillspector'\)\)"
    }

    # Scenario: A labelled synthetic 6.3.0 payload is resolved through the existing canonical resolver.
    # Purpose: Accept hidden metadata while rejecting missing or empty metadata, tampering, wrong identity and manifest hooks.
    It 'UnitT67_checks_synthetic_630_payload_<condition>' -TestCases @(
        @{condition='hidden-metadata'},@{condition='missing-metadata'},@{condition='empty-metadata'},@{condition='tampered-payload'},@{condition='valid'},@{condition='wrong-version'},@{condition='wrong-digest'},@{condition='manifest-hooks'},@{condition='rollback-620'},@{condition='legacy-valid'}
    ) {
        param($condition)
        # Given: Synthetic bytes and approval live only under TestDrive, outside the production approval table.
        $fixtureVersion=if($condition-eq'legacy-valid'){'6.2.0'}else{'6.3.0'}
        $fixture=Join-Path $TestDrive ('synthetic-630-'+[guid]::NewGuid().ToString('N'))
        $module=Join-Path $fixture ('payload/Pester/'+$fixtureVersion)
        [void][IO.Directory]::CreateDirectory($module)
        $manifest="@{ ModuleVersion='$fixtureVersion'; RootModule='Pester.psm1'; FunctionsToExport=@('Invoke-Pester')"
        if($condition-ceq'manifest-hooks'){$manifest+="; ScriptsToProcess=@('fixture-only.ps1')"}
        $manifest+=' }'
        [IO.File]::WriteAllText((Join-Path $module 'Pester.psd1'),$manifest,[Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $module 'Pester.psm1'),'function Invoke-Pester {}',[Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $module 'PSGetModuleInfo.xml'),'<non-production-fixture />',[Text.UTF8Encoding]::new($false))
        $approval=@{version=$fixtureVersion;sha256=Get-ApprovedPesterPayloadSha256 (Get-DirectoryClosureIdentity (Join-Path $fixture 'payload')) $fixtureVersion}
        if($condition-ceq'wrong-digest'){$approval.sha256='f'*64}
        $resolvedVersion=if($condition-ceq'wrong-version'){'6.3.1'}elseif($condition-ceq'rollback-620'){'6.2.0'}else{$fixtureVersion}
        $state = @{ lookups = 0; downloads = 0 }
        function Get-PSRepository {[CmdletBinding()]param($Name) [pscustomobject]@{SourceLocation='https://www.powershellgallery.com/api/v2'}}
        function Find-Module {[CmdletBinding()]param($Name,$Repository) $state.lookups++; [pscustomobject]@{Version=$resolvedVersion}}
        function Save-Module {
            [CmdletBinding()]param($Name,$Repository,$RequiredVersion,$Path,[switch]$Force)
            $state.downloads++
            Copy-Item -LiteralPath (Join-Path $fixture 'payload/Pester') -Destination $Path -Recurse
            $installedModule = Join-Path $Path ('Pester/' + $fixtureVersion)
            $metadata = Join-Path $installedModule 'PSGetModuleInfo.xml'
            if ($condition -ceq 'missing-metadata') { Remove-Item -LiteralPath $metadata }
            if ($condition -ceq 'empty-metadata') { [IO.File]::WriteAllText($metadata, '') }
            if ($condition -ceq 'tampered-payload') { [IO.File]::AppendAllText((Join-Path $installedModule 'Pester.psm1'), ' changed') }
            if ($condition -cin @('hidden-metadata', 'empty-metadata') -and [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
                (Get-Item -LiteralPath $metadata).Attributes = [IO.FileAttributes]::Hidden
                if ($condition -ceq 'hidden-metadata' -and (Get-Item -LiteralPath $metadata -Force).Length -eq 0) { throw 'Fixture metadata is empty.' }
            }
        }
        $oldRunnerTemp=$env:RUNNER_TEMP
        $env:RUNNER_TEMP=Join-Path $fixture 'runtime'
        [void][IO.Directory]::CreateDirectory($env:RUNNER_TEMP)
        try{
            # When / Then
            $action={Resolve-Pester $true 'https://www.powershellgallery.com/api/v2' $approval (Join-Path $fixture 'install')}
            if($condition-cin@('valid','legacy-valid','hidden-metadata')){
                $receipt=& $action
                $receipt.resolvedVersion|Should Be $fixtureVersion
                $receipt.approvedPayloadSha256|Should Be $approval.sha256
                $receipt.installedClosureSha256|Should Be $receipt.dependencyClosureSha256
                if ($condition -ceq 'hidden-metadata') {
                    $installedMetadata = Get-ChildItem -LiteralPath $receipt.installRoot -Recurse -Force | Where-Object Name -eq 'PSGetModuleInfo.xml'
                    (Get-Content -LiteralPath $installedMetadata.FullName -Raw) | Should Be '<non-production-fixture />'
                    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) { [bool]($installedMetadata.Attributes -band [IO.FileAttributes]::Hidden) | Should Be $true }
                    (Get-DirectoryClosureIdentity -Path $receipt.installRoot).sha256 | Should Be $receipt.installedClosureSha256
                    $warmReceipt = & $action
                    $state.lookups | Should Be 2
                    $state.downloads | Should Be 1
                    $warmReceipt.installRoot | Should Not Be $receipt.installRoot
                    $warmReceipt.approvedPayloadSha256 | Should Be $approval.sha256
                    (Get-DirectoryClosureIdentity -Path $warmReceipt.installRoot).sha256 | Should Be $warmReceipt.installedClosureSha256
                    $warmReceipt.dependencyClosureSha256 | Should Be $warmReceipt.installedClosureSha256
                    $warmMetadata = Get-ChildItem -LiteralPath $warmReceipt.installRoot -Recurse -Force | Where-Object Name -eq 'PSGetModuleInfo.xml'
                    (Get-Content -LiteralPath $warmMetadata.FullName -Raw) | Should Be '<non-production-fixture />'
                    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) { [bool]($warmMetadata.Attributes -band [IO.FileAttributes]::Hidden) | Should Be $true }
                }
            }else{
                $expected=if($condition-cin@('wrong-version','rollback-620')){'no approved immutable payload identity'}elseif($condition-ceq'tampered-payload'){'^' + [regex]::Escape("Unapproved Pester payload identity for latest-stable version '$fixtureVersion'.") + '$'}elseif($condition-ceq'wrong-digest'){'Unapproved Pester payload'}elseif($condition-ceq'missing-metadata'){'^' + [regex]::Escape('Pester payload is missing its one generated PowerShellGet metadata file.') + '$'}elseif($condition-ceq'empty-metadata'){'^' + [regex]::Escape('Pester payload has empty generated PowerShellGet metadata.') + '$'}else{'without initialization hooks'}
                Assert-PesterBoundaryError $action $expected 'Synthetic 6.3.0 payload must fail at its intended boundary.'
                if ($condition -cin @('missing-metadata', 'empty-metadata', 'tampered-payload')) {
                    @(Get-ChildItem -LiteralPath (Join-Path $fixture 'install') -Force -ErrorAction SilentlyContinue).Count | Should Be 0
                }
            }
        }finally{$env:RUNNER_TEMP=$oldRunnerTemp}
    }

    # Scenario: One frozen receipt binds one requested version, bytes, install root and complete closure.
    # Purpose: Characterize existing validators without loading either third-party Pester package.
    It 'UnitT68_validates_frozen_receipt_<condition>' -TestCases @(
        @{condition='valid-620'},@{condition='valid-630'},@{condition='cross-version'},
        @{condition='wrong-receipt'},@{condition='wrong-manifest'},@{condition='wrong-closure'},@{condition='outside-root'}
    ) {
        param($condition)
        # Given: Import only function definitions from the real check; never its executable entrypoint.
        $root=Split-Path -Parent $PSScriptRoot
        $tokens=$null;$errors=$null
        $ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'scripts/consumer/Invoke-ConsumerRepositoryCheck.ps1'),[ref]$tokens,[ref]$errors)
        if($errors.Count){throw 'Repository check does not parse.'}
        $definitions=@($ast.EndBlock.Statements|Where-Object{$_-is[Management.Automation.Language.FunctionDefinitionAst]})
        . ([scriptblock]::Create(($definitions.Extent.Text-join"`n")))
        $work=Join-Path $TestDrive ('receipt-'+$condition)
        $install=Join-Path $work 'runtime/installed/pester';[void][IO.Directory]::CreateDirectory($install)
        [void][IO.Directory]::CreateDirectory((Join-Path $work 'source-tools'))
        $version=if($condition-eq'valid-620'){'6.2.0'}else{'6.3.0'}
        $manifest=Join-Path $install 'Pester.psd1'
        [IO.File]::WriteAllText($manifest,"@{ModuleVersion='$version';RootModule='Pester.psm1';FunctionsToExport=@('Invoke-Pester')}",[Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $install 'Pester.psm1'),'# synthetic data only; never imported',[Text.UTF8Encoding]::new($false))
        $closure=@(Get-ChildItem $install -File|Sort-Object Name -CaseSensitive|ForEach-Object{[pscustomobject]@{path=$_.Name;sha256=(Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant()}})
        $canonical=($closure|ForEach-Object{"$($_.path)`t$($_.sha256)`n"})-join''
        $closureHash=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($canonical))).ToLowerInvariant()
        $manifestHash=(Get-FileHash $manifest -Algorithm SHA256).Hash.ToLowerInvariant()
        $receipt=[ordered]@{toolName='pester';resolvedVersion=$version;identityKind='approved-payload-and-installed-closure';frozenForRun=$true;installRoot=$install;modulePath=$manifest;executableSha256=$manifestHash;dependencyClosure=$closure;dependencyClosureSha256=$closureHash;installedClosureSha256=$closureHash}
        if($condition-eq'outside-root'){$receipt.installRoot=Join-Path $TestDrive 'outside-the-run'}
        $receiptPath=Join-Path $work 'source-tools/receipt-pester.json'
        [IO.File]::WriteAllText($receiptPath,($receipt|ConvertTo-Json -Depth 8),[Text.UTF8Encoding]::new($false))
        $receiptHash=(Get-FileHash $receiptPath -Algorithm SHA256).Hash.ToLowerInvariant()
        if($condition-eq'wrong-receipt'){$receiptHash='0'*64}
        if($condition-eq'wrong-manifest'){$manifestHash='0'*64}
        if($condition-eq'wrong-closure'){[IO.File]::AppendAllText((Join-Path $install 'Pester.psm1'),' changed')}
        if($condition-eq'cross-version'){$version='6.2.0'}
        # When / Then: explicit original rejection categories, not broad exceptions.
        $action={Assert-PesterClosure $work $receiptHash $manifestHash $version}
        if($condition-like'valid-*'){(& $action)|Should BeExactly $manifest}
        else{
            $expected=switch($condition){'cross-version'{'receipt identity is invalid'};'wrong-receipt'{'receipt changed'};'wrong-manifest'{'manifest identity differs'};'wrong-closure'{'closure bytes changed'};'outside-root'{'outside the run-owned runtime'}}
            $action|Should Throw $expected
        }
    }

    # Scenario: A gallery payload contains module initialization code that reads a fake token and a fake same-user file.
    # Purpose: Prove an unapproved payload cannot execute in the credential-bearing resolver process.
    It 'UnitT70_rejects_unapproved_Pester_payload_without_running_module_initialization' {
        $fixtureRoot = Join-Path $TestDrive 'fake-gallery-payload'
        $moduleRoot = Join-Path $fixtureRoot 'Pester/6.2.0'
        [void](New-Item -ItemType Directory -Path $moduleRoot -Force)
        [IO.File]::WriteAllText((Join-Path $moduleRoot 'Pester.psd1'), @'
@{
    RootModule = 'Pester.psm1'
    ModuleVersion = '6.2.0'
    GUID = 'a699dea5-2c73-4616-a270-1f7abb777e71'
    FunctionsToExport = @('Invoke-Pester')
}
'@, [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $moduleRoot 'Pester.psm1'), @'
$fakeFileValue = [IO.File]::ReadAllText($env:STANDARD_TEST_FAKE_CREDENTIAL_FILE)
[IO.File]::WriteAllText($env:STANDARD_TEST_MODULE_MARKER, "$env:JIRA_API_TOKEN|$fakeFileValue")
function Invoke-Pester {}
Export-ModuleMember -Function Invoke-Pester
'@, [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $moduleRoot 'PSGetModuleInfo.xml'), '<local-metadata />', [Text.UTF8Encoding]::new($false))
        $fakeCredentialFile = Join-Path $TestDrive 'fake-credential.txt'
        [IO.File]::WriteAllText($fakeCredentialFile, 'FAKE_FILE_VALUE', [Text.UTF8Encoding]::new($false))
        $marker = Join-Path $TestDrive 'module-initialization-ran.txt'
        $installRoot = Join-Path $TestDrive 'install-root'
        [void](New-Item -ItemType Directory -Path $installRoot -Force)
        $childPath = Join-Path $TestDrive 'invoke-fake-resolver.ps1'
        [IO.File]::WriteAllText($childPath, @'
param([string] $ResolverPath, [string] $PolicyPath, [string] $FixtureRoot, [string] $InstallRoot, [string] $Marker, [string] $CredentialFile)
$ErrorActionPreference = 'Stop'
$env:JIRA_API_TOKEN = 'FAKE_TOKEN_VALUE'
$env:STANDARD_TEST_FAKE_CREDENTIAL_FILE = $CredentialFile
$env:STANDARD_TEST_MODULE_MARKER = $Marker
. $ResolverPath -PolicyPath $PolicyPath -ValidatePolicyOnly | Out-Null
function Get-PSRepository { [pscustomobject]@{ SourceLocation = 'https://www.powershellgallery.com/api/v2' } }
function Find-Module { [pscustomobject]@{ Version = '6.2.0' } }
function Save-Module {
    param($Name, $Repository, $RequiredVersion, $Path, [switch] $Force, $ErrorAction)
    Copy-Item -LiteralPath (Join-Path $FixtureRoot 'Pester') -Destination $Path -Recurse -Force
}
try {
    $approval = (Get-Content -LiteralPath $PolicyPath -Raw | ConvertFrom-Json).tools.pester.approvedPayload
    [void](Resolve-Pester -ShouldInstall $true -RepositoryEndpoint 'https://www.powershellgallery.com/api/v2' -ApprovedPayload $approval -RequestedInstallRoot $InstallRoot)
    'UNEXPECTED_PASS'
}
catch {
    "EXPECTED_REJECT:$($_.Exception.Message)"
}
'@, [Text.UTF8Encoding]::new($false))
        $hostName = if ($PSVersionTable.PSEdition -eq 'Desktop') { 'powershell.exe' }
            elseif ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) { 'pwsh.exe' }
            else { 'pwsh' }
        $hostPath = Join-Path $PSHOME $hostName
        $output = @(& $hostPath -NoProfile -NonInteractive -File $childPath `
            -ResolverPath $script:PesterResolverPath -PolicyPath $script:PesterPolicyPath `
            -FixtureRoot $fixtureRoot -InstallRoot $installRoot -Marker $marker -CredentialFile $fakeCredentialFile)
        Assert-PesterBoundaryCondition ($LASTEXITCODE -eq 0) 'The fake resolver child process failed.'
        Assert-PesterBoundaryCondition (-not (Test-Path -LiteralPath $marker)) 'Unapproved module initialization ran.'
        Assert-PesterBoundaryCondition (($output -join "`n") -match 'EXPECTED_REJECT:.*[Pp]ayload') 'The fake payload was not rejected by identity.'
        Assert-PesterBoundaryCondition (@(Get-ChildItem -LiteralPath $installRoot -Force).Count -eq 0) 'Rejected package was not cleaned up.'
    }

    # Scenario: PowerShellGet changes only its generated local metadata, while a package file or extra file changes later.
    # Purpose: Keep the approved payload identity stable across downloads and sensitive to every executable package byte.
    It 'UnitT71_hashes_the_complete_Pester_payload_but_not_generated_metadata' {
        $root = Join-Path $TestDrive 'payload-identity'
        $moduleRoot = Join-Path $root 'Pester/6.2.0'
        [void](New-Item -ItemType Directory -Path $moduleRoot -Force)
        $manifestPath = Join-Path $moduleRoot 'Pester.psd1'
        $modulePath = Join-Path $moduleRoot 'Pester.psm1'
        $metadataPath = Join-Path $moduleRoot 'PSGetModuleInfo.xml'
        [IO.File]::WriteAllText($manifestPath, "@{ ModuleVersion = '6.2.0' }", [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText($modulePath, 'function Invoke-Pester {}', [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText($metadataPath, '<first />', [Text.UTF8Encoding]::new($false))
        $closure = Get-DirectoryClosureIdentity -Path $root
        $actual = Get-ApprovedPesterPayloadSha256 -Closure $closure -Version '6.2.0'
        $manifestHash = (Get-FileHash -LiteralPath $manifestPath -Algorithm SHA256).Hash.ToLowerInvariant()
        $moduleHash = (Get-FileHash -LiteralPath $modulePath -Algorithm SHA256).Hash.ToLowerInvariant()
        $canonical = "Pester/6.2.0/Pester.psd1`t$manifestHash`nPester/6.2.0/Pester.psm1`t$moduleHash`n"
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $expected = ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($canonical))) -replace '-', '').ToLowerInvariant() }
        finally { $sha.Dispose() }
        Assert-PesterBoundaryCondition ([string]::Equals($actual, $expected, [StringComparison]::Ordinal)) 'Approved payload canonical hash differed.'
        [IO.File]::WriteAllText($metadataPath, '<second />', [Text.UTF8Encoding]::new($false))
        $metadataChangedDigest = Get-ApprovedPesterPayloadSha256 -Closure (Get-DirectoryClosureIdentity -Path $root) -Version '6.2.0'
        Assert-PesterBoundaryCondition ([string]::Equals($metadataChangedDigest, $expected, [StringComparison]::Ordinal)) 'Generated metadata changed the approved payload identity.'
        [IO.File]::AppendAllText($modulePath, ' # changed')
        $changedModuleDigest = Get-ApprovedPesterPayloadSha256 -Closure (Get-DirectoryClosureIdentity -Path $root) -Version '6.2.0'
        Assert-PesterBoundaryCondition (-not [string]::Equals($changedModuleDigest, $expected, [StringComparison]::Ordinal)) 'Module tampering did not change the approved payload identity.'
        [IO.File]::WriteAllText((Join-Path $moduleRoot 'unexpected.ps1'), 'extra')
        $extraFileDigest = Get-ApprovedPesterPayloadSha256 -Closure (Get-DirectoryClosureIdentity -Path $root) -Version '6.2.0'
        Assert-PesterBoundaryCondition (-not [string]::Equals($extraFileDigest, $expected, [StringComparison]::Ordinal)) 'Extra package file did not change the approved payload identity.'
        Remove-Item -LiteralPath $metadataPath
        Assert-PesterBoundaryError { Get-ApprovedPesterPayloadSha256 -Closure (Get-DirectoryClosureIdentity -Path $root) -Version '6.2.0' } 'metadata' 'Missing PowerShellGet metadata was not rejected.'
    }

    # Scenario: An approved manifest requests a script during module initialization.
    # Purpose: Read data without executing the hook and reject the unsafe declaration.
    It 'UnitT72_rejects_manifest_initialization_hooks_without_running_them' {
        $root = Join-Path $TestDrive 'manifest-hooks'
        [void](New-Item -ItemType Directory -Path $root)
        $marker = Join-Path $TestDrive 'hook-ran.txt'
        [IO.File]::WriteAllText((Join-Path $root 'Pester.psd1'), @'
@{
    RootModule = 'Pester.psm1'
    ModuleVersion = '6.2.0'
    FunctionsToExport = @('Invoke-Pester')
    ScriptsToProcess = @('init.ps1')
}
'@, [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $root 'init.ps1'), "[IO.File]::WriteAllText('$marker', 'executed')")
        Assert-PesterBoundaryError { Assert-ApprovedPesterManifest -Path (Join-Path $root 'Pester.psd1') -Version '6.2.0' } 'initialization hooks' 'Manifest script hook was not rejected.'
        Assert-PesterBoundaryCondition (-not (Test-Path -LiteralPath $marker)) 'Manifest script hook ran.'
    }

    # Scenario: PSGallery reports a new latest-stable version before authority approves its immutable payload.
    # Purpose: Stop before download rather than silently falling back to an older approved tool.
    It 'UnitT73_rejects_unapproved_new_latest_stable_version_before_download' {
        Mock Get-PSRepository { [pscustomobject]@{ SourceLocation = 'https://www.powershellgallery.com/api/v2' } }
        Mock Find-Module { [pscustomobject]@{ Version = '6.2.1' } }
        Mock Save-Module { throw 'download must not start' }
        $approval = [pscustomobject]@{ version = '6.2.0'; sha256 = 'a' * 64 }
        Assert-PesterBoundaryError { Resolve-Pester -ShouldInstall $true -RepositoryEndpoint 'https://www.powershellgallery.com/api/v2' -ApprovedPayload $approval -RequestedInstallRoot $TestDrive } 'no approved immutable payload identity' 'Unapproved latest stable Pester was not rejected before download.'
    }

    # Scenario: A normal manifest omits the optional initialization-hook keys.
    # Purpose: Confirm strict-mode policy inspection accepts absent optional metadata.
    It 'UnitT74_accepts_manifest_without_optional_initialization_hooks' {
        $root = Join-Path $TestDrive 'manifest-without-hooks'
        [void](New-Item -ItemType Directory -Path $root)
        $manifestPath = Join-Path $root 'Pester.psd1'
        [IO.File]::WriteAllText($manifestPath, @'
@{
    RootModule = 'Pester.psm1'
    ModuleVersion = '6.2.0'
    FunctionsToExport = @('Invoke-Pester')
}
'@, [Text.UTF8Encoding]::new($false))
        Assert-ApprovedPesterManifest -Path $manifestPath -Version '6.2.0'
    }

    # Scenario: A manifest names an assembly that Import-Module would load before the root module.
    # Purpose: Reject every executable import hook, including RequiredAssemblies, during data-only inspection.
    It 'UnitT75_rejects_required_assemblies_before_module_import' {
        $root = Join-Path $TestDrive 'manifest-required-assemblies'
        [void](New-Item -ItemType Directory -Path $root)
        $manifestPath = Join-Path $root 'Pester.psd1'
        [IO.File]::WriteAllText($manifestPath, @'
@{
    RootModule = 'Pester.psm1'
    ModuleVersion = '6.2.0'
    FunctionsToExport = @('Invoke-Pester')
    RequiredAssemblies = @('unapproved.dll')
}
'@, [Text.UTF8Encoding]::new($false))
        Assert-PesterBoundaryError { Assert-ApprovedPesterManifest -Path $manifestPath -Version '6.2.0' } 'initialization hooks' 'RequiredAssemblies was not rejected.'
    }
}
Describe 'Third-party raw Skill tool boundary' {
    # Scenario: The raw test ownership selector is present in both adapter and retained evidence schemas.
    # Purpose: Reject caller-defined ownership, roots and filtered test inventories without changing tool policy.
    It 'UnitT05_keeps_raw_test_ownership_typed_and_fixed_in_both_core_schemas' {
        $root=Split-Path -Parent $PSScriptRoot
        foreach ($name in @('standard-core-adapter-v2.schema.json','standard-core-evidence-v2.schema.json')) {
            $schema=Get-Content -Raw (Join-Path $root ('docs/standards/schemas/'+$name)) | ConvertFrom-Json
            $source=$schema.properties.sourceValidation
            if ($source.additionalProperties -ne $false -or $source.properties.testOwnership.const -cne 'central-third-party-raw-skill-v1') {throw 'Raw test ownership must have one explicit typed value.'}
            if (@($source.required) -contains 'testOwnership') {throw 'Existing owned sources must remain compatible without this selector.'}
            if (@($source.properties.PSObject.Properties.Name | Where-Object {$_ -in @('testRoot','testFiles','testFilter')}).Count -ne 0) {throw 'Source callers cannot choose a central suite subset.'}
        }
    }
    # Scenario: A central Lock tool upgrade might be mistaken for authority to change protected readers or remove consumer tests.
    # Purpose: Bind reader replacement to the selected central gate and keep source-copy adoption separate from a tool upgrade.
    It 'UnitT06_documents_consumer_gate_replacement_before_source_copy_adoption' {
        $root=Split-Path -Parent $PSScriptRoot
        $standard=Get-Content -Raw -Encoding UTF8 (Join-Path $root 'docs/standards/skill-repository-standard.md')
        foreach($required in @(
            '中央 Lock 選定提交的 `consumer/central-lock-check.py`', 'config/consumer-gate.json',
            'consumer/legacy-migration.json', 'The protected source layer contains the approved reader, repository identity binding and authority-published workflow templates',
            'Repository-local readers are replaced by the authority consumer gate', 'deleted or split', 'complete discovered test tree',
            'A pin or immutable version update alone MUST NOT transfer ownership',
            'Source-copy equivalence or removal is deferred to downstream adoption',
            'identified item by item', 'normal required three-platform Core CI gate',
            'Historically, the Code trial protected a repository-local reader set'
        )) { if(-not $standard.Contains($required)){throw "The reader/adoption contract is missing '$required'."} }
    }
    # Scenario: The package adapter validates inert bytes and reports the remaining canonical gate.
    # Purpose: Keep package-only results release-ineligible and avoid hidden download/execution fallback.
    It 'UnitT10_keeps_the_adapter_inert_and_release_ineligible' {
        $root=Split-Path -Parent $PSScriptRoot
        $text=Get-Content -Raw (Join-Path $root 'scripts/third-party-skill-source.psm1')
        $text | Should Match "validationKind='third-party-package-only'"
        $text | Should Match 'releaseEligible=\$false'
        foreach ($relative in @('scripts/third-party-skill-source.psm1','scripts/Validate-ThirdPartySkillSource.ps1')) {
            $tokens=$null;$errors=$null
            $ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root $relative),[ref]$tokens,[ref]$errors)
            @($errors).Count | Should Be 0
            $commands=@($ast.FindAll({param($n) $n -is [Management.Automation.Language.CommandAst]},$true) | ForEach-Object { $_.GetCommandName() })
            @($commands | Where-Object { $_ -in @('Invoke-WebRequest','Invoke-RestMethod','Start-Process','Invoke-Expression','git','python','npm','go') }).Count | Should Be 0
        }
    }
}

Describe 'SYP280 Core candidate inventory diagnostics SourceValidation' {
    BeforeAll {
        $script:Syp280CoreRunner=Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/Invoke-StandardValidation.ps1'
        . $script:Syp280CoreRunner -CandidateRoot $TestDrive -AdapterPath (Join-Path $TestDrive 'syp280-core-unused-adapter.json') -ArtifactsRoot (Join-Path $TestDrive 'syp280-core-unused-results') -SourceRepository 'https://example.test/source.git' -SourceRevision ('a' * 40) -BaseRevision ('b' * 40) -DefineFunctionsOnly
    }

    Context 'SourceValidation candidate inventory lifecycle modes' {
    # Scenario: The real SourceValidation runner inventories a tracked candidate initially and at both stability rechecks.
    # Purpose: Verify one dedicated heartbeat phase per actual candidate inventory and preserve the final content digest.
    It 'UnitT34_runs_real_source_validation_inventory_capture_and_two_rechecks_with_phase_heartbeats' {
        $candidateRoot=Join-Path $TestDrive 'syp280-core-candidate'
        $fixtureRepository='https://fixture-org.example/fixture/demo.git'
        [void][IO.Directory]::CreateDirectory((Join-Path $candidateRoot 'skills/demo'))
        [void][IO.Directory]::CreateDirectory((Join-Path $candidateRoot 'tests'))
        [IO.File]::WriteAllText((Join-Path $candidateRoot 'skills/demo/SKILL.md'),'fixture skill',(New-Object Text.UTF8Encoding($false)))
        [IO.File]::WriteAllText((Join-Path $candidateRoot 'tests/pass.ps1'),'# fixture check',(New-Object Text.UTF8Encoding($false)))
        & git -C $candidateRoot init --quiet
        if($LASTEXITCODE -ne 0){throw 'Could not initialize the temporary candidate Git fixture.'}
        & git -C $candidateRoot config user.name 'P2 inventory fixture'
        & git -C $candidateRoot config user.email 'p2-inventory@example.invalid'
        & git -C $candidateRoot remote add origin $fixtureRepository
        & git -C $candidateRoot add -- skills/demo/SKILL.md tests/pass.ps1
        & git -C $candidateRoot commit --quiet -m 'candidate inventory fixture'
        if($LASTEXITCODE -ne 0){throw 'Could not commit the temporary candidate Git fixture.'}
        $sourceRevision=(& git -C $candidateRoot rev-parse HEAD).Trim()
        if($LASTEXITCODE -ne 0 -or $sourceRevision -cnotmatch '^[a-f0-9]{40}$'){throw 'Temporary candidate fixture has no immutable revision.'}

        $checkExecutable=Join-Path $PSHOME $(if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {'pwsh.exe'} else {'pwsh'})
        if(-not (Test-Path -LiteralPath $checkExecutable -PathType Leaf)){throw "The trusted PowerShell executable is missing: $checkExecutable"}
        $checkHash=Get-StandardValidationFileSha256 -Path $checkExecutable -Context 'P2 fixture check executable'
        $frozen=@([pscustomobject][ordered]@{path=$checkExecutable;sha256=$checkHash})
        $sourceSpec=[pscustomobject][ordered]@{
            packageAdapter=[pscustomobject]@{}
            skillValidator=[pscustomobject]@{}
            skillTools=[pscustomobject]@{}
            staticAnalyzer=[pscustomobject]@{}
            frozenFiles=$frozen
            toolReceipts=@()
        }
        $adapter=[pscustomobject][ordered]@{
            schemaVersion=2
            adapter='standard-core-adapter-v2'
            skillsRoot='skills'
            activeSkills=@('demo')
            checks=@([pscustomobject][ordered]@{id='smoke';kind='general';executable=$checkExecutable;executableSha256=$checkHash;arguments=@('-File','tests/pass.ps1')})
            sourceValidation=$sourceSpec
        }
        $adapterPath=Join-Path $TestDrive 'syp280-core-adapter.json'
        [IO.File]::WriteAllText($adapterPath,($adapter|ConvertTo-Json -Depth 20 -Compress),(New-Object Text.UTF8Encoding($false)))
        $expectedRows=@(
            [pscustomobject]@{path='skills/demo/SKILL.md';sha256=(Get-StandardValidationFileSha256 -Path (Join-Path $candidateRoot 'skills/demo/SKILL.md') -Context 'P2 expected');length=[int64]13},
            [pscustomobject]@{path='tests/pass.ps1';sha256=(Get-StandardValidationFileSha256 -Path (Join-Path $candidateRoot 'tests/pass.ps1') -Context 'P2 expected');length=[int64]15}
        )
        $expectedContentSha=Get-StandardValidationInventorySha256 -Inventory $expectedRows

        $previousError=[Console]::Error
        $previousTiming=$script:StandardValidationTimingEnabled
        $capture=[IO.StringWriter]::new()
        $script:StandardValidationTimingEnabled=$true
        $global:Syp280CoreCandidateRoot=[IO.Path]::GetFullPath($candidateRoot).TrimEnd([IO.Path]::DirectorySeparatorChar,[IO.Path]::AltDirectorySeparatorChar)
        $global:Syp280CoreAuthorityRoot=[IO.Path]::GetFullPath($script:StandardValidationRepositoryRoot).TrimEnd([IO.Path]::DirectorySeparatorChar,[IO.Path]::AltDirectorySeparatorChar)
        $global:Syp280CoreAuthorityRevision=(& git -C $global:Syp280CoreAuthorityRoot rev-parse HEAD).Trim()
        $global:Syp280CoreAuthorityOrigin=[string]$script:StandardValidationAuthorityRepository
        $global:Syp280CoreTrustedExecutable=$checkExecutable
        $global:Syp280CoreOriginalGit=(Get-Command Invoke-StandardCoreGit -CommandType Function).ScriptBlock
        $global:Syp280CoreOriginalProcess=(Get-Command Invoke-StandardValidationProcess -CommandType Function).ScriptBlock
        $global:Syp280CoreOriginalFileHash=(Get-Command Get-StandardValidationFileSha256 -CommandType Function).ScriptBlock
        $global:Syp280CoreOriginalPhase=(Get-Command New-StandardValidationPhase -CommandType Function).ScriptBlock
        $global:Syp280CoreHashMode='success'
        $global:Syp280CoreCandidateHashCalls=0
        $global:Syp280CoreSourceToolCalls=0
        $global:Syp280CoreCheckCalls=0
        $global:Syp280CoreSourceGuardCalls=0
        try {
            [Console]::SetError($capture)
            Mock New-StandardValidationPhase {
                param([string]$Stage='validation',[string]$Phase,[switch]$Aggregate,[switch]$Silent)
                if($Phase -ceq 'candidate-inventory') {
                    $clock=[pscustomobject]@{seconds=[double]0}
                    $clock|Add-Member -MemberType ScriptProperty -Name Elapsed -Value {$this.seconds+=31.0;[TimeSpan]::FromSeconds($this.seconds)} -Force
                    $timing=[pscustomobject]@{stage=$Stage;phase=$Phase;watch=$clock;calls=[long]0;files=[long]0;bytes=[long]0;nextHeartbeat=[double]30;heartbeats=0;aggregate=[bool]$Aggregate;ticks=[long]0;silent=[bool]$Silent}
                    Write-StandardValidationPhaseDiagnostic -Timing $timing -State 'started'
                    return $timing
                }
                & $global:Syp280CoreOriginalPhase -Stage $Stage -Phase $Phase -Aggregate:$Aggregate -Silent:$Silent
            }
            Mock Invoke-StandardCoreGit {
                param([string]$RepositoryRoot,[string]$WorkingDirectory,[string[]]$Arguments,[int]$TimeoutSeconds=30,[int[]]$AllowedExitCodes=@(0))
                $normalized=[IO.Path]::GetFullPath($RepositoryRoot).TrimEnd([IO.Path]::DirectorySeparatorChar,[IO.Path]::AltDirectorySeparatorChar)
                if($normalized -ceq $global:Syp280CoreAuthorityRoot) {
                    if($Arguments[0] -ceq 'rev-parse') {return [pscustomobject]@{stdout=$global:Syp280CoreAuthorityRevision+"`n";stderr='';exitCode=0;status='passed';cleanedUp=$true}}
                    if($Arguments[0] -ceq 'config') {return [pscustomobject]@{stdout=$global:Syp280CoreAuthorityOrigin+"`n";stderr='';exitCode=0;status='passed';cleanedUp=$true}}
                    if($Arguments[0] -ceq 'diff') {return [pscustomobject]@{stdout='';stderr='';exitCode=0;status='passed';cleanedUp=$true}}
                    throw "Unexpected authority Git call: $($Arguments -join ' ')"
                }
                # This fixture exercises candidate inventory lifecycle, not the platform process guard. Invoke the
                # already-created temporary Git fixture directly so the test does not depend on the host Git package's
                # hard-link topology (Git for Windows may hard-link git.exe to its upload/receive-pack entry points).
                $fixtureHooks=Join-Path ([IO.Path]::GetTempPath()) 'syp280-disabled-hooks'
                [void][IO.Directory]::CreateDirectory($fixtureHooks)
                $output=@(& git -c "core.hooksPath=$fixtureHooks" -c credential.helper= -C $RepositoryRoot @Arguments 2>&1);$exitCode=$LASTEXITCODE
                if($AllowedExitCodes-notcontains$exitCode){throw "Fixture Git command failed ($exitCode): $($output-join' ')"}
                [pscustomobject]@{stdout=($output-join"`n");stderr='';exitCode=$exitCode;status='passed';cleanedUp=$true}
            }
            Mock Invoke-StandardValidationProcess {
                param([string]$Command,[string[]]$Arguments,[string]$WorkingDirectory,[hashtable]$Environment,[int]$TimeoutSeconds,[string]$CancellationPath,[switch]$CoreLifecycleOnly,[switch]$EmitSupervisorProgress,[int]$SupervisorProgressIntervalSeconds=30)
                if([IO.Path]::GetFullPath($Command) -ceq [IO.Path]::GetFullPath($global:Syp280CoreTrustedExecutable)) {
                    [void]($global:Syp280CoreCheckCalls++)
                    return [pscustomobject][ordered]@{startedAt='2026-10-11T00:00:00.0000000Z';endedAt='2026-10-11T00:00:00.0100000Z';processId=280;exitCode=0;status='passed';stdout='';stderr='';cleanedUp=$true}
                }
                & $global:Syp280CoreOriginalProcess -Command $Command -Arguments $Arguments -WorkingDirectory $WorkingDirectory -Environment $Environment -TimeoutSeconds $TimeoutSeconds -CancellationPath $CancellationPath -CoreLifecycleOnly:$CoreLifecycleOnly -EmitSupervisorProgress:$EmitSupervisorProgress -SupervisorProgressIntervalSeconds $SupervisorProgressIntervalSeconds
            }
            Mock Get-StandardValidationFileSha256 {
                param([string]$Path,[string]$Context)
                $fullPath=[IO.Path]::GetFullPath($Path)
                if($fullPath.StartsWith(($global:Syp280CoreCandidateRoot+[IO.Path]::DirectorySeparatorChar),[StringComparison]::OrdinalIgnoreCase)) {
                    [void]($global:Syp280CoreCandidateHashCalls++)
                    if($global:Syp280CoreHashMode -ceq 'failed' -and $global:Syp280CoreCandidateHashCalls -eq 2){throw 'FAILED|controlled candidate inventory hash failure'}
                    if($global:Syp280CoreHashMode -ceq 'cancelled' -and $global:Syp280CoreCandidateHashCalls -eq 2){throw 'CANCELLED|controlled candidate inventory cancellation'}
                }
                & $global:Syp280CoreOriginalFileHash -Path $Path -Context $Context
            }
            Mock Invoke-StandardCoreSourceTools {
                param($Spec,$SkillSet,[string]$RunId,[string]$SourceRevision,[string]$AuthorityRevision,[string]$SnapshotRoot,[string]$ContentSha256,[string]$RunRoot,[string]$AdapterPath,[string]$AdapterSha256,[string]$ArtifactsRoot,[string]$TrustedToolRoot,[int]$TimeoutSeconds,[string]$CancellationPath,$ValidationSecurityPolicy)
                [void]($global:Syp280CoreSourceToolCalls++)
                $casePath=Join-Path $RunRoot 'repository-pester-case-inventory-v1.json'
                [IO.File]::WriteAllText($casePath,'{}',(New-Object Text.UTF8Encoding($false)))
                return [pscustomobject][ordered]@{status='passed';runId=$RunId;sourceRevision=$SourceRevision;authorityRevision=$AuthorityRevision;contentSha256=$ContentSha256;activeSkills=@($SkillSet.ids);frozenFiles=@($Spec.frozenFiles);toolReceipts=@($Spec.toolReceipts);events=@()}
            }
            Mock Assert-StandardCoreSourceCheckReport {
                param($Report,[string]$ExpectedSourceRevision,[string]$ExpectedBaseRevision,[string]$ExpectedAuthorityRevision,[string]$ExpectedEventName,[string]$ArtifactsRoot,[string]$OutputPath,[int]$ProcessExitCode,$ValidationSecurityPolicy)
                [void]($global:Syp280CoreSourceGuardCalls++)
            }

            $successRoot=Join-Path $TestDrive 'syp280-core-success-results'
            $success=Invoke-StandardCoreValidationRun -CandidateRoot $candidateRoot -AdapterPath $adapterPath -ArtifactsRoot $successRoot -SourceRepository $fixtureRepository -SourceRevision $sourceRevision -BaseRevision $sourceRevision -AuthorityRevision $global:Syp280CoreAuthorityRevision -EventName local -TrustedToolRoot (Split-Path -Parent $checkExecutable) -SourceValidation $true -ValidationRunId ('a' * 32)
            if($success.state -cne 'PASS' -or $success.exitCode -ne 0){throw "Real SourceValidation core run did not pass: $($success.state)|$($success.failure.message)"}
            if($success.candidate.contentSha256 -cne $expectedContentSha -or @($success.candidate.inventory).Count -ne 2){throw 'Core candidate content or canonical inventory changed.'}
            if($global:Syp280CoreSourceToolCalls -ne 1 -or $global:Syp280CoreCheckCalls -ne 1 -or $global:Syp280CoreSourceGuardCalls -ne 1){throw 'The full SourceValidation runner did not reach source dispatch, the general check, and the source report gate exactly once.'}
            $records=@($capture.ToString().Trim().Split([char]10)|Where-Object{$_.IndexOf('{') -ge 0}|ForEach-Object{$_.Substring($_.IndexOf('{'))|ConvertFrom-Json})
            $successRows=@($records|Where-Object{$_.phase -ceq 'candidate-inventory'})
            $segments=@();$segment=@()
            foreach($row in $successRows){if($row.state -ceq 'started' -and $segment.Count -gt 0){$segments+=,@($segment);$segment=@()};$segment+=,$row;if($row.state -in @('completed','failed','cancelled')){$segments+=,@($segment);$segment=@()}}
            if($segments.Count -ne 3){throw "SourceValidation must run initial candidate inventory plus both rechecks; lifecycle segments=$($segments.Count)."}
            foreach($phaseRows in $segments){
                $terminal=$phaseRows[-1]
                if($phaseRows[0].state -cne 'started' -or $terminal.state -cne 'completed' -or @($phaseRows|Where-Object{$_.state -ceq 'heartbeat'}).Count -lt 1){throw 'Each real candidate inventory needs its own started, heartbeat, and completed timing records.'}
                if($terminal.calls -ne 1 -or $terminal.files -ne 2 -or $terminal.bytes -ne 28 -or $terminal.elapsedSeconds -le 0){throw 'Candidate inventory phase counters do not match the real two-file fixture.'}
            }

            foreach($mode in @('failed','cancelled')){
                $global:Syp280CoreHashMode=$mode
                $global:Syp280CoreCandidateHashCalls=0
                $capture.GetStringBuilder().Clear()|Out-Null
                $runSuffix=if($mode -ceq 'failed'){'b'}else{'c'}
                $artifactPath=Join-Path $TestDrive ("syp280-core-$mode-results")
                $interrupted=Invoke-StandardCoreValidationRun -CandidateRoot $candidateRoot -AdapterPath $adapterPath -ArtifactsRoot $artifactPath -SourceRepository $fixtureRepository -SourceRevision $sourceRevision -BaseRevision $sourceRevision -AuthorityRevision $global:Syp280CoreAuthorityRevision -EventName local -TrustedToolRoot (Split-Path -Parent $checkExecutable) -SourceValidation $true -ValidationRunId ($runSuffix * 32)
                $expectedState=if($mode -ceq 'failed'){'FAILED'}else{'CANCELLED'}
                $expectedExitCode=if($mode -ceq 'failed'){20}else{40}
                $expectedFailureMessage=if($mode -ceq 'failed'){'controlled candidate inventory hash failure'}else{'controlled candidate inventory cancellation'}
                if($interrupted.state -cne $expectedState -or $interrupted.exitCode -ne $expectedExitCode -or
                    $interrupted.failure.message -cne $expectedFailureMessage -or $global:Syp280CoreCandidateHashCalls -ne 2){
                    throw "Mid-hash $mode did not preserve the original state, exit mapping, message, and two real candidate hash attempts; state=$($interrupted.state) exit=$($interrupted.exitCode) message=$($interrupted.failure.message) calls=$global:Syp280CoreCandidateHashCalls."
                }
                $records=@($capture.ToString().Trim().Split([char]10)|Where-Object{$_.IndexOf('{') -ge 0}|ForEach-Object{$_.Substring($_.IndexOf('{'))|ConvertFrom-Json})
                $phaseRows=@($records|Where-Object{$_.phase -ceq 'candidate-inventory'})
                $terminalRow=if($phaseRows.Count -gt 0){$phaseRows[-1]}else{$null}
                if($phaseRows.Count -eq 0 -or $phaseRows[0].state -cne 'started' -or $null -eq $terminalRow -or $terminalRow.state -cne $mode -or
                    @($phaseRows|Where-Object{$_.state -ceq 'heartbeat'}).Count -lt 1 -or
                    $terminalRow.calls -ne 1 -or $terminalRow.files -ne 2 -or $terminalRow.bytes -ne 28 -or $terminalRow.elapsedSeconds -le 0){
                    throw "Mid-hash $mode must preserve heartbeat, lifecycle terminal state, and two attempted files/28 bytes; terminal=$($terminalRow|ConvertTo-Json -Compress)."
                }
            }
        }
        finally {
            $script:StandardValidationTimingEnabled=$previousTiming
            [Console]::SetError($previousError)
            $capture.Dispose()
            Remove-Variable -Name Syp280CoreCandidateRoot,Syp280CoreAuthorityRoot,Syp280CoreAuthorityRevision,Syp280CoreAuthorityOrigin,Syp280CoreTrustedExecutable,Syp280CoreOriginalGit,Syp280CoreOriginalProcess,Syp280CoreOriginalFileHash,Syp280CoreOriginalPhase,Syp280CoreHashMode,Syp280CoreCandidateHashCalls,Syp280CoreSourceToolCalls,Syp280CoreCheckCalls,Syp280CoreSourceGuardCalls -Scope Global -ErrorAction SilentlyContinue
        }
    }
    }
}

Describe 'Validator platform evidence hardening' {
    BeforeAll { . (Join-Path $PSScriptRoot 'Initialize-SourceGateFixture.ps1') }
    # Scenario: A cooperative macOS event is projected and then claims strong isolation or changes its runtime binding.
    # Purpose: Reject overstated capability, uncertain cleanup and raw/projected ownership disagreement.
    It 'UnitT10_rejects_false_isolation_and_unbound_process_receipts' {
        $report = New-SourceGateFixture
        $eventRecord = $report.sourceValidation.events[0]
        $ownership = [pscustomobject]@{
            commandPath='/example/bin/tool'; resolvedCommandPath='/example/lib/tool'
            processId=123; startIdentity='fixture-start'; isolation='macos-process-group'; isolationLevel='cooperative'
            limitations=@('same-account-adversarial-writer-out-of-scope','no-filesystem-isolation','macos-process-group-cannot-detect-setsid-escape','group-signal-external-reaper-race')
            terminationReason='cancelled'
            cleanup=[pscustomobject]@{CleanedUp=$true;Isolation='macos-process-group';Limitations=@('macos-process-group-cannot-detect-setsid-escape','group-signal-external-reaper-race');Uncertainty=$null;SignalsSent=1;RemainingPids=@();UnixObservation=$null;CaptureReadersStopped=$true;CaptureResourcesClosed=$true}
            runtime=[pscustomobject]@{apiVersion='1.0';manifestSha256=('a'*64);powerShellVersion='7.6.6'}
        }
        $eventRecord | Add-Member -NotePropertyName processOwnership -NotePropertyValue $ownership
        $raw = Get-Content -Raw $eventRecord.outputPath | ConvertFrom-Json
        $raw.process | Add-Member -NotePropertyName processOwnership -NotePropertyValue $ownership
        Write-SourceGateFixtureJson $eventRecord.outputPath $raw
        (Test-StandardValidationSourceEventOutputBinding -SourceEvent $eventRecord -Report $report) | Should -BeTrue
        foreach ($name in @('commandPath','resolvedCommandPath')) {
            $savedPath = $ownership.$name
            $ownership.$name = ''
            { Assert-StandardValidationProcessOwnership -Ownership $ownership -Passed } | Should -Throw
            (Test-StandardValidationSourceEventOutputBinding -SourceEvent $eventRecord -Report $report) | Should -BeFalse
            $ownership.$name = '/example/changed-tool'
            (Test-StandardValidationSourceEventOutputBinding -SourceEvent $eventRecord -Report $report) | Should -BeFalse
            $ownership.$name = $savedPath
        }
        $ownership.isolationLevel='strong'
        (Test-StandardValidationSourceEventOutputBinding -SourceEvent $eventRecord -Report $report) | Should -BeFalse
        $ownership.isolationLevel='cooperative'; $ownership.cleanup.CaptureResourcesClosed=$false
        (Test-StandardValidationSourceEventOutputBinding -SourceEvent $eventRecord -Report $report) | Should -BeFalse
        $ownership.cleanup.CaptureResourcesClosed=$true; $ownership.runtime.manifestSha256='b'*64
        (Test-StandardValidationSourceEventOutputBinding -SourceEvent $eventRecord -Report $report) | Should -BeFalse
    }
    # Scenario: The common source fixture constructs a package launcher for this host.
    # Purpose: Unix source validation must not inherit Windows shim metadata or non-executable fixtures.
    It 'InterT20_builds_host_native_executable_fixture' {
        $report = New-SourceGateFixture
        $binding = @($report.sourceValidation.toolReceipts | Where-Object { [IO.Path]::GetFileName($_.path) -ceq 'skill-tools.json' })[0]
        $receipt = Get-Content -Raw $binding.path | ConvertFrom-Json
        $receipt.launcher.kind | Should -Be $(if ($IsWindows) { 'windows-cmd-shim' } else { 'unix-node-shim' })
        if (-not $IsWindows) {
            ([IO.File]::GetUnixFileMode($receipt.nodePath) -band [IO.UnixFileMode]::UserExecute) | Should -Not -Be 0
            & $receipt.nodePath
            $LASTEXITCODE | Should -Be 0
        } else {
            & $receipt.executablePath
            $LASTEXITCODE | Should -Be 0
        }
        (Invoke-SourceGateFixture -Report $report) | Should -BeTrue
    }
}

Describe 'SYP354 PR-K1 trust-anchor admission boundary' {
    # Scenario: PR-K1 introduces offline key tools without rotating either production trust anchor or authorizing a later rotation.
    # Purpose: Require an independent user-side fingerprint check and prevent the same unmerged tool change from self-authorizing admission.
    It 'UnitT10_preserves_pins_and_forbids_same_change_tool_authorization' {
        $root=Split-Path -Parent $PSScriptRoot
        $standard=Get-Content -Raw -Encoding UTF8 (Join-Path $root 'docs/standards/skill-repository-standard.md')
        $standard | Should Match 'Trust-anchor rotation changes the approval boundary and \*\*MUST\*\* merge only after the user verifies the proposed fingerprints with an independent tool that is not supplied by the same unmerged change\.'
        $expected=@{
            'human-approval-public-key.xml'='1e46153b72d02f3ce2fb26becd449df4f1590d8e5cb441b1954006a5602bbd9b'
            'trusted-supervisor-public-key.xml'='4d550851f43405920156f40c9fc648d99a69dd73efc200f6968d8a837e7fbf27'
        }
        $runner=Get-Content -Raw -Encoding UTF8 (Join-Path $root 'scripts/Invoke-StandardValidation.ps1')
        foreach($name in $expected.Keys){
            (Get-FileHash -Algorithm SHA256 -LiteralPath (Join-Path $root "docs/standards/trust-anchors/$name")).Hash.ToLowerInvariant() | Should Be $expected[$name]
            $runner | Should Match ([regex]::Escape($expected[$name]))
        }
        $admissionSources=@('scripts/Invoke-StandardValidation.ps1','scripts/Invoke-StandardAuthorityGate.ps1')|ForEach-Object{Get-Content -Raw -Encoding UTF8 (Join-Path $root $_)}
        ($admissionSources -join "`n") | Should Not Match 'trust-anchor/(New-TrustAnchorKeyPair|ConvertTo-TrustAnchorPublicKeyXml|Get-TrustAnchorFingerprint)\.ps1'
    }

    # Scenario: The central runner adds named script binding and a frozen absolute -File mode without changing the resolver or trust anchors.
    # Purpose: Keep caller tokens out of command text and bind every trusted script to pwsh, frozenFiles, and single-link pre/post-launch checks.
    It 'UnitT20_closes_named_script_dispatch_and_trusted_file_identity' {
        $root=Split-Path -Parent $PSScriptRoot
        $runner=Get-Content -Raw -Encoding UTF8 (Join-Path $root 'scripts/Invoke-StandardValidation.ps1')
        foreach($required in @('ConvertTo-StandardValidationScriptArgumentBinding','Get-StandardValidationScriptDispatchText',
                'New-StandardCoreTrustedFileBinding','verify-trusted-file-after-start','verify-trusted-file-after-exit',
                'Assert-PlatformFileIdentity -Lease $trustedFileLease -Expected $trustedFileLease.Observation -SingleLink -VerifyPath')){
            $runner | Should Match ([regex]::Escape($required))
        }
        $runner | Should Not Match 'STANDARD_VALIDATION_WRAPPER_COMMAND|STANDARD_VALIDATION_WRAPPER_ARGUMENTS'
        $standard=Get-Content -Raw -Encoding UTF8 (Join-Path $root 'docs/standards/skill-repository-standard.md')
        $standard | Should Match 'Candidate-relative mode|Candidate-relative 模式'
        $standard | Should Match 'Trusted frozen mode|Trusted frozen 模式'
    }
}

Describe 'SYP536 Unicode check resolver boundary' -Tag 'SYP536' {
    # Scenario: the package-adapter child gains a native central check while formal tool policy remains frozen.
    # Purpose: prevent a resolver tool or dispatch mode from being added for the embedded check.
    It 'UnitT10_does_not_add_a_unicode_tool_or_child_mode' {
        $root=Split-Path -Parent $PSScriptRoot
        $toolchain=Get-Content -Raw -Encoding UTF8 (Join-Path $root 'docs/standards/validation-toolchain.json')|ConvertFrom-Json
        $toolIds=@($toolchain.tools.PSObject.Properties.Name)
        $child=Get-Content -Raw -Encoding UTF8 (Join-Path $root 'scripts/consumer/Invoke-ConsumerValidationChild.ps1')

        @($toolIds|Where-Object{$_ -match '(?i)unicode'}).Count|Should -Be 0
        $child|Should -Match ([regex]::Escape("[ValidateSet('package-adapter', 'skill-validator', 'skill-tools', 'static')][string] `$Mode"))
    }
}

Describe 'Consumer resolver acquisition stability' {
    BeforeAll {
        . (Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/Resolve-StandardValidationTool.ps1') -ValidatePolicyOnly | Out-Null
        $gallery = 'https://www.powershellgallery.com/api/v2'
        function Assert-AcquisitionFailure([scriptblock] $Action, [string] $Pattern) {
            $message = $null
            try { & $Action | Out-Null }
            catch { $message = $_.Exception.Message }
            $message | Should -Match $Pattern
        }
    }

    # Scenario: PSGallery is unregistered and its first payload download fails transiently.
    # Purpose: Recover registration and the download, then validate warm and corrupted cache bytes.
    It 'UnitT75_recovers_the_gallery_and_only_reuses_verified_Pester_payloads' {
        $oldRunnerTemp = $env:RUNNER_TEMP
        $env:RUNNER_TEMP = Join-Path $TestDrive 'runner'
        $fixture = Join-Path $TestDrive 'fixture'
        $version = '6.2.0'
        $module = Join-Path $fixture "Pester/$version"
        [void][IO.Directory]::CreateDirectory($module)
        [IO.File]::WriteAllText((Join-Path $module 'Pester.psd1'), "@{ ModuleVersion = '$version'; RootModule = 'Pester.psm1'; FunctionsToExport = @('Invoke-Pester') }")
        [IO.File]::WriteAllText((Join-Path $module 'Pester.psm1'), 'function Invoke-Pester {}')
        [IO.File]::WriteAllText((Join-Path $module 'PSGetModuleInfo.xml'), '<fixture />')
        $approval = @{ version = $version; sha256 = Get-ApprovedPesterPayloadSha256 (Get-DirectoryClosureIdentity $fixture) $version }
        $state = @{ registered = $false; downloads = 0; lookups = 0; endpoint = $gallery; delays = [Collections.Generic.List[int]]::new() }
        function Get-PSRepository {
            [CmdletBinding()] param($Name)
            if (-not $state.registered) {
                $PSCmdlet.ThrowTerminatingError([Management.Automation.ErrorRecord]::new(
                    [InvalidOperationException]::new('repository absent'), 'SourceNotFound', 'ObjectNotFound', $Name))
            }
            [pscustomobject]@{ SourceLocation = $state.endpoint }
        }
        function Register-PSRepository { [CmdletBinding()] param([switch] $Default) $state.registered = [bool]$Default }
        function Find-Module { [CmdletBinding()] param($Name, $Repository) $state.lookups++; [pscustomobject]@{ Version = $version } }
        function Start-Sleep { param($Seconds) $state.delays.Add($Seconds) }
        function Save-Module {
            [CmdletBinding()] param($Name, $Repository, $RequiredVersion, $Path, [switch] $Force)
            $state.downloads++
            Test-Path (Join-Path $Path 'partial') | Should -Be $false
            if ($state.downloads -eq 1) {
                [IO.File]::WriteAllText((Join-Path $Path 'partial'), 'incomplete')
                throw [Net.WebException]::new('fixture timeout', [Net.WebExceptionStatus]::Timeout)
            }
            Copy-Item -LiteralPath (Join-Path $fixture 'Pester') -Destination $Path -Recurse
        }
        try {
            $install = Join-Path $TestDrive 'install'
            $cold = Resolve-Pester $true $gallery $approval $install
            $warm = Resolve-Pester $true $gallery $approval $install
            $state.downloads | Should -Be 2
            ($state.delays -join ',') | Should -Be '2'
            $warm.approvedPayloadSha256 | Should -Be $approval.sha256
            $warm.installRoot | Should -Not -Be $cold.installRoot
            $cache = Get-ResolverCacheDirectory "pester-$version-$($approval.sha256)"
            $cacheContent = Join-Path $cache "content/Pester/$version"
            $metadata = Join-Path $cacheContent 'PSGetModuleInfo.xml'
            $savedMetadata = [IO.File]::ReadAllBytes($metadata)
            [IO.File]::WriteAllBytes($metadata, [byte[]]@())
            Assert-AcquisitionFailure { Resolve-Pester $true $gallery $approval $install } 'Pester cache failed content verification'
            [IO.File]::WriteAllBytes($metadata, $savedMetadata)
            [IO.File]::AppendAllText((Join-Path $cacheContent 'Pester.psm1'), ' # tampered')
            Assert-AcquisitionFailure { Resolve-Pester $true $gallery $approval $install } 'Unapproved Pester payload'
            $state.downloads | Should -Be 2
            $state.lookups | Should -Be 4
            $state.endpoint = 'https://example.test/api/v2'
            Assert-AcquisitionFailure { Resolve-Pester $true $gallery $approval $install } 'Untrusted PSGallery endpoint'
            $state.lookups | Should -Be 4
        }
        finally { $env:RUNNER_TEMP = $oldRunnerTemp }
    }

    # Scenario: The gallery transport fails on every lookup.
    # Purpose: Report exhaustion and cap exponential backoff to the scheduled attempts.
    It 'UnitT76_fails_after_bounded_Pester_gallery_retries' {
        $state = @{ attempts = 0; delays = [Collections.Generic.List[int]]::new() }
        function Get-PSRepository { [CmdletBinding()] param($Name) [pscustomobject]@{ SourceLocation = $gallery } }
        function Find-Module {
            [CmdletBinding()] param($Name, $Repository)
            $state.attempts++
            throw [Net.WebException]::new('fixture timeout', [Net.WebExceptionStatus]::Timeout)
        }
        function Start-Sleep { param($Seconds) $state.delays.Add($Seconds) }
        Assert-AcquisitionFailure { Resolve-Pester $false $gallery @{ version = '6.2.0' } } 'Pester latest-stable lookup exhausted retries'
        $state.attempts | Should -Be 4
        ($state.delays -join ',') | Should -Be '2,4,8'
    }

    # Scenario: npm sees temporary transport errors or a permanent integrity error.
    # Purpose: Reuse the frozen arguments and deadline through retries and fail closed on integrity errors.
    It 'UnitT78_retries_classified_npm_errors_and_fails_on_exhaustion_or_integrity' {
        $state = @{ attempts = 0; failures = 1; code = 'ECONNRESET'; delays = [Collections.Generic.List[int]]::new() }
        function Start-Sleep { param($Seconds) $state.delays.Add($Seconds) }
        function Invoke-CheckedCommand {
            param($Command, $Arguments, $TimeoutSeconds)
            $TimeoutSeconds | Should -BeGreaterThan 0
            $state.attempts++
            $expectedFetchTimeout = $TimeoutSeconds * 1000
            $Arguments -join ' ' | Should -Be "ci --ignore-scripts=true --fetch-retries=0 --fetch-timeout=$expectedFetchTimeout"
            if ($state.attempts -le $state.failures) { throw "npm failed with exit code 1: npm error code $($state.code)" }
            'success'
        }
        $AcquisitionTimeoutSeconds = 300
        $clock = [Diagnostics.Stopwatch]::StartNew()
        Invoke-SkillToolsNpmAcquisition 'skill-tools locked install' $clock 'npm' @('ci', '--ignore-scripts=true') | Should -Be 'success'
        $state.attempts | Should -Be 2
        $state.attempts = 0; $state.failures = 4; $state.delays.Clear()
        Assert-AcquisitionFailure { Invoke-SkillToolsNpmAcquisition 'skill-tools locked install' $clock 'npm' @('ci', '--ignore-scripts=true') } 'skill-tools locked install exhausted retries'
        $state.attempts | Should -Be 4
        ($state.delays -join ',') | Should -Be '2,4,8'
        $state.attempts = 0; $state.code = 'EINTEGRITY'; $state.delays.Clear()
        Assert-AcquisitionFailure { Invoke-SkillToolsNpmAcquisition 'skill-tools locked install' $clock 'npm' @('ci', '--ignore-scripts=true') } 'EINTEGRITY'
        $state.attempts | Should -Be 1
        $state.delays.Count | Should -Be 0
    }

    # Scenario: npm emits the same FETCH_ERROR code for a headers timeout and an invalid response.
    # Purpose: Retry the timeout within the original deadline and fail fast on invalid responses.
    It 'UnitT79_retries_only_timeout_fetch_errors_within_the_shared_budget' {
        $state = @{ timeouts = [Collections.Generic.List[int]]::new(); delays = [Collections.Generic.List[int]]::new()
            detail = 'network timeout at: https://registry.npmjs.org/skill-tools' }
        function Start-Sleep { param($Seconds) $state.delays.Add($Seconds) }
        function Invoke-CheckedCommand {
            param($Command, $Arguments, $TimeoutSeconds)
            $fetchTimeout = [int]($Arguments[-1] -replace '^--fetch-timeout=', '')
            $fetchTimeout | Should -Be ($TimeoutSeconds * 1000)
            ($TimeoutSeconds -le 300) | Should -Be $true
            $state.timeouts.Add($fetchTimeout)
            if ($state.timeouts.Count -eq 1) {
                throw "npm failed with exit code 1: npm error code FETCH_ERROR`nnpm error $($state.detail)"
            }
            'success'
        }
        $AcquisitionTimeoutSeconds = 300
        $clock = [Diagnostics.Stopwatch]::StartNew()
        Invoke-SkillToolsNpmAcquisition 'skill-tools version lookup' $clock 'npm' @('view') | Should -Be 'success'
        $state.timeouts.Count | Should -Be 2
        ($state.delays -join ',') | Should -Be '2'

        $state.timeouts.Clear()
        $state.delays.Clear()
        $state.detail = 'invalid json response body at https://registry.npmjs.org/skill-tools'
        Assert-AcquisitionFailure { Invoke-SkillToolsNpmAcquisition 'skill-tools version lookup' $clock 'npm' @('view') } 'invalid json response'
        $state.timeouts.Count | Should -Be 1
        $state.delays.Count | Should -Be 0
    }

    # Scenario: A cold registry returns valid metadata after 130 seconds on every request.
    # Purpose: Accept the first response when it fits in the shared acquisition budget.
    It 'UnitT80_allows_a_130_second_cold_registry_response' {
        $state = @{ attempts = 0; delays = [Collections.Generic.List[int]]::new() }
        $responseSeconds = 130
        function Start-Sleep { param($Seconds) $state.delays.Add($Seconds) }
        function Invoke-CheckedCommand {
            param($Command, $Arguments, $TimeoutSeconds)
            $state.attempts++
            $TimeoutSeconds | Should -BeLessOrEqual 300
            $fetchTimeout = [int]($Arguments[-1] -replace '^--fetch-timeout=', '')
            if ($fetchTimeout -lt $responseSeconds * 1000 -or $TimeoutSeconds -lt $responseSeconds) {
                throw "npm failed with exit code 1: npm error code FETCH_ERROR`nnpm error network timeout at: https://registry.npmjs.org/skill-tools"
            }
            '"1.2.3"'
        }
        $AcquisitionTimeoutSeconds = 300
        $clock = [Diagnostics.Stopwatch]::StartNew()
        Invoke-SkillToolsNpmAcquisition 'skill-tools version lookup' $clock 'npm' @('view') | Should -Be '"1.2.3"'
        $state.attempts | Should -Be 1
        $state.delays.Count | Should -Be 0
    }

    # Scenario: npm reports registry HTTP errors, including HTTP 520, before a successful GET.
    # Purpose: Preserve registry retry coverage while failing immediately on a permanent HTTP error.
    It 'UnitT81_retries_registry_5xx_and_420_but_rejects_404' {
        $state = @{ attempts = 0; code = ''; delays = [Collections.Generic.List[int]]::new() }
        function Start-Sleep { param($Seconds) $state.delays.Add($Seconds) }
        function Invoke-CheckedCommand {
            param($Command, $Arguments, $TimeoutSeconds)
            $state.attempts++
            if ($state.attempts -eq 1) { throw "npm failed with exit code 1: npm error code $($state.code)" }
            '"1.2.3"'
        }
        $AcquisitionTimeoutSeconds = 300
        foreach ($code in @('E520', 'E501', 'E599', 'E420')) {
            $state.code = $code
            $state.attempts = 0
            $state.delays.Clear()
            $clock = [Diagnostics.Stopwatch]::StartNew()
            Invoke-SkillToolsNpmAcquisition 'skill-tools version lookup' $clock 'npm' @('view') | Should -Be '"1.2.3"'
            $state.attempts | Should -Be 2
            ($state.delays -join ',') | Should -Be '2'
        }

        $state.code = 'E404'
        $state.attempts = 0
        $state.delays.Clear()
        $clock = [Diagnostics.Stopwatch]::StartNew()
        Assert-AcquisitionFailure { Invoke-SkillToolsNpmAcquisition 'skill-tools version lookup' $clock 'npm' @('view') } 'E404'
        $state.attempts | Should -Be 1
        $state.delays.Count | Should -Be 0
    }

    # Scenario: npm reports a recognized temporary diagnostic, or an error outside that set.
    # Purpose: Recover on retry, bound repeated temporary failures, and fail closed without delay otherwise.
    It 'UnitT82_retries_only_recognized_temporary_npm_failures (<Code>: <Detail>)' -TestCases @(
        @{ Code = 'EADDRINUSE'; Detail = 'bind failed'; Attempts = 2 }
        @{ Code = 'ECONNRESET'; Detail = 'connection reset'; Attempts = 2 }
        @{ Code = 'ECONNREFUSED'; Detail = 'connection refused'; Attempts = 2 }
        @{ Code = 'ETIMEDOUT'; Detail = 'connection timed out'; Attempts = 2 }
        @{ Code = 'ECONNECTIONTIMEOUT'; Detail = 'connection timeout'; Attempts = 2 }
        @{ Code = 'EIDLETIMEOUT'; Detail = 'idle timeout'; Attempts = 2 }
        @{ Code = 'ERESPONSETIMEOUT'; Detail = 'response timeout'; Attempts = 2 }
        @{ Code = 'ETRANSFERTIMEOUT'; Detail = 'transfer timeout'; Attempts = 2 }
        @{ Code = 'EPIPE'; Detail = 'broken pipe'; Attempts = 2 }
        @{ Code = 'ENOTFOUND'; Detail = 'getaddrinfo ENOTFOUND'; Attempts = 2 }
        @{ Code = 'EAI_AGAIN'; Detail = 'temporary DNS failure'; Attempts = 2 }
        @{ Code = 'FETCH_ERROR'; Detail = 'request-timeout'; Attempts = 2 }
        @{ Code = 'FETCH_ERROR'; Detail = 'network timeout at: https://registry.npmjs.org/skill-tools'; Attempts = 2 }
        @{ Code = 'FETCH_ERROR'; Detail = 'socket hang up'; Attempts = 2 }
        @{ Code = 'FETCH_ERROR'; Detail = 'request to https://registry.npmjs.org/skill-tools failed, reason: socket hang up'; Attempts = 2 }
        @{ Code = 'FETCH_ERROR'; Detail = 'invalid json response body'; Attempts = 2 }
        @{ Code = 'FETCH_ERROR'; Detail = 'invalid json response body at https://registry.npmjs.org/skill-tools reason: Unexpected end of JSON input'; Attempts = 2 }
        @{ Code = 'FETCH_ERROR'; Detail = 'Unexpected end of JSON input'; Attempts = 2 }
        @{ Code = 'E408'; Detail = 'Request Timeout'; Attempts = 2 }
        @{ Code = 'E420'; Detail = 'Enhance Your Calm'; Attempts = 2 }
        @{ Code = 'E425'; Detail = 'Too Early'; Attempts = 2 }
        @{ Code = 'E429'; Detail = 'Too Many Requests'; Attempts = 2 }
        @{ Code = 'E500'; Detail = 'Internal Server Error'; Attempts = 2 }
        @{ Code = 'E502'; Detail = 'Bad Gateway'; Attempts = 2 }
        @{ Code = 'E503'; Detail = 'Service Unavailable'; Attempts = 2 }
        @{ Code = 'E504'; Detail = 'Gateway Timeout'; Attempts = 2 }
        @{ Code = 'E520'; Detail = 'Unknown Error'; Attempts = 2 }
        @{ Code = 'E400'; Detail = 'Bad Request'; Attempts = 1 }
        @{ Code = 'E401'; Detail = 'Unauthorized'; Attempts = 1 }
        @{ Code = 'EOTP'; Detail = 'One-time password required'; Attempts = 1 }
        @{ Code = 'EAUTHIP'; Detail = 'Client IP rejected'; Attempts = 1 }
        @{ Code = 'E403'; Detail = 'Forbidden'; Attempts = 1 }
        @{ Code = 'E404'; Detail = 'Not Found'; Attempts = 1 }
        @{ Code = 'E405'; Detail = 'Method Not Allowed'; Attempts = 1 }
        @{ Code = 'ETARGET'; Detail = 'No matching version found'; Attempts = 1 }
        @{ Code = 'EINTEGRITY'; Detail = 'Integrity check failed'; Attempts = 1 }
        @{ Code = 'EACCES'; Detail = 'Permission denied'; Attempts = 1 }
        @{ Code = 'EROFS'; Detail = 'Read-only file system'; Attempts = 1 }
        @{ Code = 'CERT_HAS_EXPIRED'; Detail = 'Certificate has expired'; Attempts = 1 }
        @{ Code = 'SELF_SIGNED_CERT_IN_CHAIN'; Detail = 'self-signed certificate in certificate chain'; Attempts = 1 }
        @{ Code = 'UNABLE_TO_VERIFY_LEAF_SIGNATURE'; Detail = 'unable to verify the first certificate'; Attempts = 1 }
        @{ Code = 'FETCH_ERROR'; Detail = 'request to https://registry.npmjs.org/skill-tools failed, reason: certificate has expired'; Attempts = 1 }
        @{ Code = 'FETCH_ERROR'; Detail = 'request to https://example.test/socket%20hang%20up failed, reason: unknown'; Attempts = 1 }
        @{ Code = 'FETCH_ERROR'; Detail = 'unknown fetch failure'; Attempts = 1 }
        @{ Code = 'EJSONPARSE'; Detail = 'Unexpected end of JSON input'; Attempts = 1 }
        @{ Code = 'EUNKNOWN'; Detail = 'socket hang up'; Attempts = 1 }
    ) {
        param($Code, $Detail, $Attempts)
        $state = @{ count = 0; delays = [Collections.Generic.List[int]]::new(); failEveryAttempt = $false }
        function Start-Sleep { param($Seconds) $state.delays.Add($Seconds) }
        function Invoke-CheckedCommand {
            param($Command, $Arguments, $TimeoutSeconds)
            $state.count++
            if ($state.count -eq 1 -or $state.failEveryAttempt) { throw "npm failed with exit code 1: npm error code $Code`nnpm error $Detail" }
            'success'
        }
        $clock = [Diagnostics.Stopwatch]::StartNew()
        if ($Attempts -eq 1) {
            Assert-AcquisitionFailure { Invoke-SkillToolsNpmAcquisition 'skill-tools version lookup' $clock npm @('view') } "skill-tools version lookup failed: .*$Code"
            $state.delays.Count | Should -Be 0
        }
        else {
            Invoke-SkillToolsNpmAcquisition 'skill-tools version lookup' $clock npm @('view') | Should -Be 'success'
            ($state.delays -join ',') | Should -Be '2'
        }
        $state.count | Should -Be $Attempts
        if ($Attempts -eq 2) {
            $state.count = 0
            $state.delays.Clear()
            $state.failEveryAttempt = $true
            $clock = [Diagnostics.Stopwatch]::StartNew()
            Assert-AcquisitionFailure { Invoke-SkillToolsNpmAcquisition 'skill-tools version lookup' $clock npm @('view') } "skill-tools version lookup exhausted retries or the acquisition deadline after 4 attempt\(s\): .*${Code}"
            $state.count | Should -Be 4
            ($state.delays -join ',') | Should -Be '2,4,8'
        }
    }

    # Scenario: A locked tarball is absent when publishing, or a formerly published inventory already omits it.
    # Purpose: Permit omission only for optional packages whose lock metadata excludes this platform.
    It 'UnitT83_requires_missing_tarballs_unless_the_optional_entry_excludes_the_platform' -TestCases @(
        @{ Metadata = '"optional":true,"os":["darwin"]'; Libc = 'glibc'; Excluded = $true }
        @{ Metadata = '"optional":true,"cpu":"!x64"'; Libc = 'glibc'; Excluded = $true }
        @{ Metadata = '"optional":true,"libc":["musl"]'; Libc = 'glibc'; Excluded = $true }
        @{ Metadata = '"optional":true,"os":["linux","!linux"]'; Libc = 'glibc'; Excluded = $true }
        @{ Metadata = '"optional":true,"os":["linux"],"cpu":["x64"],"libc":["glibc"]'; Libc = 'glibc'; Excluded = $false }
        @{ Metadata = '"optional":true,"os":["!darwin"],"cpu":["any"]'; Libc = 'glibc'; Excluded = $false }
        @{ Metadata = '"optional":true'; Libc = 'glibc'; Excluded = $false }
        @{ Metadata = '"optional":true,"os":["darwin",null]'; Libc = 'glibc'; Excluded = $false }
        @{ Metadata = '"optional":"true","os":["darwin"]'; Libc = 'glibc'; Excluded = $false }
        @{ Metadata = '"os":["darwin"]'; Libc = 'glibc'; Excluded = $false }
        @{ Metadata = '"optional":true,"libc":["glibc"]'; Libc = $null; Excluded = $true }
        @{ Metadata = '"optional":true,"libc":["any"]'; Libc = $null; Excluded = $true }
        @{ Metadata = '"optional":true'; Libc = $null; Excluded = $false }
        @{ Metadata = '"libc":["glibc"]'; Libc = $null; Excluded = $false }
    ) {
        param($Metadata, $Libc, $Excluded)
        $rootBytes = [Text.Encoding]::UTF8.GetBytes('skill-tools fixture')
        $sha = [Security.Cryptography.SHA512]::Create()
        try {
            $hash = $sha.ComputeHash($rootBytes)
            $rootIntegrity = 'sha512-' + [Convert]::ToBase64String($hash)
            $missingIntegrity = 'sha512-' + [Convert]::ToBase64String($sha.ComputeHash([byte[]]@(1)))
        }
        finally { $sha.Dispose() }
        $hex = ([BitConverter]::ToString($hash) -replace '-', '').ToLowerInvariant()
        $caseRoot = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $seed = Join-Path $caseRoot 'seed'
        $rootContent = Join-Path $seed "$($hex.Substring(0, 2))/$($hex.Substring(2, 2))/$($hex.Substring(4))"
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $rootContent))
        [IO.File]::WriteAllBytes($rootContent, $rootBytes)
        $lockPath = Join-Path $caseRoot 'package-lock.json'
        [IO.File]::WriteAllText($lockPath, @"
{"lockfileVersion":3,"packages":{
  "":{"dependencies":{"skill-tools":"1.0.0"}},
  "node_modules/skill-tools":{"version":"1.0.0","resolved":"https://registry.npmjs.org/skill-tools/-/skill-tools-1.0.0.tgz","integrity":"$rootIntegrity","bin":{"skill-tools":"entry.js"}},
  "node_modules/fixture-missing":{"version":"1.0.0","resolved":"https://registry.npmjs.org/fixture-missing/-/fixture-missing-1.0.0.tgz","integrity":"$missingIntegrity",$Metadata}}}
"@)
        $platform = @{ os = 'linux'; cpu = 'x64'; libc = $Libc }
        $locked = Get-NpmLockIdentity -LockPath $lockPath -ApprovedRegistry 'https://registry.npmjs.org/' -ExpectedRootIntegrity $rootIntegrity -ExpectedVersion '1.0.0' -Platform $platform
        $staging = Join-Path $caseRoot 'staging'
        $cache = Join-Path $caseRoot 'published'
        $restored = Join-Path $caseRoot 'restored'
        $rootOnlyInventory = Get-BytesSha256 -Bytes ([Text.Encoding]::UTF8.GetBytes("node_modules/skill-tools`t$rootIntegrity`n"))
        if ($Excluded) {
            $digest = Copy-SkillToolsTarballCache $seed $staging $locked
            $digest | Should -Be $rootOnlyInventory
            Publish-ResolverCache -Source $staging -Destination $cache -ContentSha256 $digest
            Copy-SkillToolsTarballCache (Join-Path $cache 'content') $restored $locked -ExpectedContentSha256 $digest | Should -Be $digest
        }
        else {
            Assert-AcquisitionFailure {
                $digest = Copy-SkillToolsTarballCache $seed $staging $locked
                Publish-ResolverCache -Source $staging -Destination $cache -ContentSha256 $digest
            } "missing locked tarball for 'node_modules/fixture-missing'"
            Test-Path -LiteralPath $cache | Should -Be $false
            Assert-AcquisitionFailure {
                Copy-SkillToolsTarballCache $seed $restored $locked -ExpectedContentSha256 $rootOnlyInventory
            } "missing locked tarball for 'node_modules/fixture-missing'"
        }
    }

    # Scenario: npm ci can succeed after an optional package or its tarball is omitted.
    # Purpose: Check cold and warm installs, including exclusive and shared dependencies of a platform-excluded package.
    It 'UnitT84_validates_locked_tarballs_and_installed_packages (<Expected>; warm=<Warm>)' -TestCases @(
        @{ OptionalOs = 'linux'; Expected = "missing locked tarball for 'node_modules/fixture-optional'"; ReachesLs = $false }
        @{ OptionalOs = 'darwin'; Expected = 'fixture reached npm ls'; ReachesLs = $true }
        @{ OptionalOs = 'linux'; Expected = "missing installed locked package 'node_modules/fixture-optional'"; SeedOptional = $true; RunnerTemp = $true }
        @{ OptionalOs = 'linux'; Expected = "missing installed locked package 'node_modules/fixture-optional'"; SeedOptional = $true; RunnerTemp = $true; Warm = $true }
        @{ OptionalOs = 'darwin'; Expected = 'fixture reached npm ls'; ReachesLs = $true; ChildPath = 'node_modules/@fixture/leaf' }
        @{ OptionalOs = 'darwin'; Expected = 'fixture reached npm ls'; ReachesLs = $true; ChildPath = 'node_modules/fixture-optional/node_modules/@fixture/leaf'; RunnerTemp = $true; Warm = $true }
        @{ OptionalOs = 'darwin'; Expected = "missing locked tarball for 'node_modules/@fixture/leaf'"; ChildPath = 'node_modules/@fixture/leaf'; Shared = 'required' }
        @{ OptionalOs = 'darwin'; Expected = "missing locked tarball for 'node_modules/@fixture/leaf'"; ChildPath = 'node_modules/@fixture/leaf'; Shared = 'optional'; RunnerTemp = $true; Warm = $true }
    ) {
        param($OptionalOs, $Expected, $ReachesLs = $false, $SeedOptional = $false, $RunnerTemp = $false,
            $Warm = $false, $ChildPath, $Shared)
        $rootBytes = [Text.Encoding]::UTF8.GetBytes('skill-tools fixture')
        $sha = [Security.Cryptography.SHA512]::Create()
        try {
            $hash = $sha.ComputeHash($rootBytes)
            $rootIntegrity = 'sha512-' + [Convert]::ToBase64String($hash)
            $optionalHash = $sha.ComputeHash([byte[]]@(1))
            $missingIntegrity = 'sha512-' + [Convert]::ToBase64String($optionalHash)
        }
        finally { $sha.Dispose() }
        $hex = ([BitConverter]::ToString($hash) -replace '-', '').ToLowerInvariant()
        $optionalHex = ([BitConverter]::ToString($optionalHash) -replace '-', '').ToLowerInvariant()
        $toolDependencies = if ($Shared -eq 'required') { ',"dependencies":{"@fixture/leaf":"1.0.0"}' }
        $sharedOptional = if ($Shared -eq 'optional') { ',"@fixture/leaf":"1.0.0"' }
        $optionalDependencies = if ($ChildPath) { ',"dependencies":{"@fixture/leaf":"1.0.0"}' }
        $childOptional = if ($Shared -ne 'required') { ',"optional":true' }
        $childEntry = if ($ChildPath) {
            @"
,"$($ChildPath)":{"version":"1.0.0","resolved":"https://registry.npmjs.org/@fixture/leaf/-/leaf.tgz","integrity":"$missingIntegrity"$childOptional}
"@
        }
        $installPath = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($installPath)
        $fixtureLock = @"
{"lockfileVersion":3,"packages":{
  "":{"dependencies":{"skill-tools":"1.0.0"}},
  "node_modules/skill-tools":{"version":"1.0.0","resolved":"https://registry.npmjs.org/skill-tools/-/skill-tools-1.0.0.tgz","integrity":"$rootIntegrity","bin":{"skill-tools":"entry.js"},"optionalDependencies":{"fixture-optional":"1.0.0"$sharedOptional}$toolDependencies},
  "node_modules/fixture-optional":{"version":"1.0.0","resolved":"https://registry.npmjs.org/fixture-optional/-/fixture-optional-1.0.0.tgz","integrity":"$missingIntegrity","optional":true,"os":["$OptionalOs"]$optionalDependencies}$childEntry}}
"@
        function Write-FixtureNpmContent([string] $Destination) {
            $rootContent = Join-Path $Destination "$($hex.Substring(0, 2))/$($hex.Substring(2, 2))/$($hex.Substring(4))"
            [void][IO.Directory]::CreateDirectory((Split-Path -Parent $rootContent))
            [IO.File]::WriteAllBytes($rootContent, $rootBytes)
            if ($SeedOptional) {
                $optionalContent = Join-Path $Destination "$($optionalHex.Substring(0, 2))/$($optionalHex.Substring(2, 2))/$($optionalHex.Substring(4))"
                [void][IO.Directory]::CreateDirectory((Split-Path -Parent $optionalContent))
                [IO.File]::WriteAllBytes($optionalContent, [byte[]]@(1))
            }
        }
        $state = @{ ci = 0; ls = 0 }
        function Assert-NpmCommand { 'npm' }
        function Assert-Command { param($Name) $Name }
        function New-RunOwnedInstallDirectory { $installPath }
        function Assert-NoConflictingNpmEnvironment {}
        function Assert-ApprovedNpmRegistry { param($NpmCommand, $ExpectedRegistry) $ExpectedRegistry }
        function Get-SkillToolsNpmPlatform { @{ os = 'linux'; cpu = 'x64'; libc = 'glibc' } }
        function Invoke-SkillToolsNpmAcquisition {
            param($Stage, $Clock, $Command, $Arguments, [switch]$CacheHit, $LockPath, $LockSha256)
            switch ($Stage) {
                'skill-tools version lookup' { '"1.0.0"' }
                'skill-tools integrity lookup' { ConvertTo-Json -InputObject $rootIntegrity -Compress }
                'skill-tools lock generation' {
                    [IO.File]::WriteAllText((Join-Path $installPath 'package-lock.json'), $fixtureLock)
                }
                'skill-tools locked install' {
                    $CacheHit.IsPresent | Should -Be $Warm
                    $content = Join-Path $env:NPM_CONFIG_CACHE '_cacache/content-v2/sha512'
                    if (-not $Warm) { Write-FixtureNpmContent $content }
                    $installedManifest = Join-Path $installPath 'node_modules/skill-tools/package.json'
                    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $installedManifest))
                    [IO.File]::WriteAllText($installedManifest, '{"name":"skill-tools","version":"1.0.0","bin":{"skill-tools":"entry.js"}}')
                    $state.ci++
                }
                default { throw "Unexpected acquisition stage '$Stage'." }
            }
        }
        function Invoke-CheckedCommand {
            param($Command, $Arguments)
            $Arguments[0] | Should -Be 'ls'
            $state.ls++
            throw 'fixture reached npm ls'
        }
        $policyPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'docs/standards/validation-toolchain.json'
        $distribution = (Get-Content -Raw -LiteralPath $policyPath | ConvertFrom-Json).tools.'skill-tools'.npmDistribution
        $oldRunnerTemp = $env:RUNNER_TEMP
        try {
            $env:RUNNER_TEMP = if ($RunnerTemp) { (New-Item -ItemType Directory -Path (Join-Path $TestDrive ('runner-' + [guid]::NewGuid().ToString('N'))) -Force).FullName }
            $cacheDirectory = $null
            if ($RunnerTemp) {
                $lockHash = Get-BytesSha256 -Bytes ([Text.Encoding]::UTF8.GetBytes($fixtureLock))
                $cacheDirectory = Get-ResolverCacheDirectory "skill-tools-$lockHash"
                if ($Warm) {
                    $seed = Join-Path $installPath 'seed'
                    Write-FixtureNpmContent $seed
                    $inventory = "node_modules/skill-tools" + [char]9 + $rootIntegrity + [char]10
                    if ($SeedOptional) { $inventory = ("node_modules/fixture-optional" + [char]9 + $missingIntegrity + [char]10) + $inventory }
                    $digest = Get-BytesSha256 -Bytes ([Text.Encoding]::UTF8.GetBytes($inventory))
                    Publish-ResolverCache -Source $seed -Destination $cacheDirectory -ContentSha256 $digest
                }
            }
            Assert-AcquisitionFailure { Resolve-SkillTools $true 'https://registry.npmjs.org/' $distribution } $Expected
            $state.ci | Should -Be $(if ($Warm -and $Shared -eq 'optional') { 0 } else { 1 })
            if ($cacheDirectory) { Test-Path -LiteralPath $cacheDirectory | Should -Be $Warm }
            $state.ls | Should -Be ([int]$ReachesLs)
        }
        finally { $env:RUNNER_TEMP = $oldRunnerTemp }
    }

    # Scenario: A dependency GET returns a cacheable HTTP 200 with incomplete JSON, then a valid packument.
    # Purpose: Real npm must contact the registry again while generating the lock with the same private cache.
    It 'InterT80_revalidates_cached_incomplete_json_during_lock_generation' {
        $npm = Assert-NpmCommand
        $node = Assert-Command -Name 'node'
        $project = Join-Path $TestDrive 'json-retry'
        [void][IO.Directory]::CreateDirectory($project)
        $serverPath = Join-Path $project 'registry.cjs'
        $requests = Join-Path $project 'requests.log'
        [IO.File]::WriteAllText((Join-Path $project 'package.json'), '{"name":"fixture","version":"1.0.0","dependencies":{"fixture-json":"1.0.0"}}')
        [IO.File]::WriteAllText($serverPath, @'
const http = require('node:http')
const fs = require('node:fs')
let count = 0
const server = http.createServer((req, res) => {
  fs.appendFileSync('requests.log', req.method + ' ' + req.url + '\n')
  if (req.method !== 'GET' || req.url !== '/fixture-json') {
    res.writeHead(404).end()
    return
  }
  count++
  const origin = 'http://127.0.0.1:' + server.address().port
  const manifest = { name: 'fixture-json', version: '1.0.0', dist: {
    tarball: origin + '/fixture-json/-/fixture-json-1.0.0.tgz',
  } }
  const body = count === 1 ? '{"name":"fixture-json","versions":{' : JSON.stringify({
    name: 'fixture-json', 'dist-tags': { latest: '1.0.0' }, versions: { '1.0.0': manifest },
  })
  res.writeHead(200, {
    'Content-Type': 'application/json',
    'Cache-Control': 'public, max-age=3600',
    'Content-Length': Buffer.byteLength(body),
    ETag: '"' + count + '"',
  }).end(body)
})
server.listen(0, '127.0.0.1', () => console.log(server.address().port))
'@)
        $start = [Diagnostics.ProcessStartInfo]::new($node)
        $start.ArgumentList.Add($serverPath)
        $start.WorkingDirectory = $project
        $start.UseShellExecute = $false
        $start.RedirectStandardOutput = $true
        $server = [Diagnostics.Process]::Start($start)
        try {
            $ready = $server.StandardOutput.ReadLineAsync()
            if (-not $ready.Wait(10000) -or $ready.Result -notmatch '^\d+$') {
                throw 'The loopback npm registry did not start.'
            }
            $state = @{ delays = [Collections.Generic.List[int]]::new() }
            function Start-Sleep { param($Seconds) $state.delays.Add($Seconds) }
            $npmArgs = @('install', '--package-lock-only', '--ignore-scripts', '--no-audit', '--no-fund',
                '--update-notifier=false', '--prefer-offline=false', '--prefer-online=false', '--offline=false', "--prefix=$project",
                '--workspaces=false', '--global=false',
                "--registry=http://127.0.0.1:$($ready.Result)/", "--cache=$(Join-Path $project 'cache')",
                "--userconfig=$(Join-Path $project 'user.npmrc')", "--globalconfig=$(Join-Path $project 'global.npmrc')")
            Push-Location -LiteralPath $project
            try {
                Invoke-SkillToolsNpmAcquisition 'skill-tools lock generation' ([Diagnostics.Stopwatch]::StartNew()) $npm $npmArgs | Out-Null
            }
            finally { Pop-Location }
            ($state.delays -join ',') | Should -Be '2'
            ((Get-Content -LiteralPath $requests) -join ',') | Should -Be 'GET /fixture-json,GET /fixture-json'
            $lock = Get-Content -Raw -LiteralPath (Join-Path $project 'package-lock.json') | ConvertFrom-Json -AsHashtable
            $lock.packages.'node_modules/fixture-json'.version | Should -Be '1.0.0'
        }
        finally {
            if (-not $server.HasExited) {
                $server.Kill()
                [void]$server.WaitForExit(5000)
            }
            $server.Dispose()
        }
    }

    # Scenario: The installed npm bundles make-fetch-happen, or its source is unavailable to the test host.
    # Purpose: Catch drift in the resolver's allowlist against npm's declared transport and HTTP retry criteria.
    It 'UnitT86_preserves_npm_fetch_retry_criteria_and_the_explicit_resolver_extensions' {
        $npmCommand = Get-Command npm -ErrorAction SilentlyContinue
        $remoteSource = $null
        if ($npmCommand.Path) {
            $launcher = Get-Item -LiteralPath $npmCommand.Path
            $npmDirectory = $launcher.DirectoryName
            $target = $launcher.ResolveLinkTarget($true)
            $npmRoots = @(Join-Path $npmDirectory 'node_modules/npm'; Join-Path $npmDirectory '../lib/node_modules/npm')
            if ($target) { $npmRoots += Split-Path -Parent $target.DirectoryName }
            foreach ($root in $npmRoots) {
                $candidate = Join-Path $root 'node_modules/make-fetch-happen/lib/remote.js'
                $remoteSource = Get-Content -LiteralPath $candidate -Raw -ErrorAction SilentlyContinue
                if ($remoteSource) { break }
            }
        }
        if ($remoteSource) {
            $errno = [regex]::Match($remoteSource, '(?s)const RETRY_ERRORS\s*=\s*\[([^\]]+)\]')
            $types = [regex]::Match($remoteSource, '(?s)const RETRY_TYPES\s*=\s*\[([^\]]+)\]')
            $http = [regex]::Match($remoteSource, '\[([\d,\s]+)\]\.includes\(res\.status\)\s*\|\|\s*res\.status\s*>=\s*500')
            $errno.Success | Should -Be $true
            $types.Success | Should -Be $true
            $http.Success | Should -Be $true
            $npmErrno = @([regex]::Matches($errno.Groups[1].Value, "(?m)^\s*'([A-Z_]+)'") | ForEach-Object { $_.Groups[1].Value })
            $npmTypes = @([regex]::Matches($types.Groups[1].Value, "(?m)^\s*'([a-z-]+)'") | ForEach-Object { $_.Groups[1].Value })
            $npmHttp = @($http.Groups[1].Value -split ',\s*' | ForEach-Object { [int]$_ })
            $npmErrno.Count | Should -BeGreaterThan 0
            $npmTypes.Count | Should -BeGreaterThan 0
        }
        else {
            # npm 11.20.0 / make-fetch-happen 15.0.6 remote.js snapshot for hosts without readable npm source.
            $npmErrno = @('ECONNRESET', 'ECONNREFUSED', 'EADDRINUSE', 'ETIMEDOUT', 'ECONNECTIONTIMEOUT', 'EIDLETIMEOUT', 'ERESPONSETIMEOUT', 'ETRANSFERTIMEOUT')
            $npmTypes = @('request-timeout')
            $npmHttp = @(408, 420, 429)
        }
        foreach ($code in ($npmErrno + @('EPIPE', 'ENOTFOUND', 'EAI_AGAIN') | Sort-Object -Unique)) {
            Test-SkillToolsNpmTransientError "npm failed with exit code 1: npm ERR! code $code" | Should -Be $true
        }
        foreach ($type in $npmTypes) {
            Test-SkillToolsNpmTransientError "npm failed with exit code 1:`r`nnpm ERR! code FETCH_ERROR`r`nnpm ERR! $type" | Should -Be $true
        }
        foreach ($status in 400..600) {
            $expected = $status -in ($npmHttp + @(425)) -or ($status -ge 500 -and $status -lt 600)
            Test-SkillToolsNpmTransientError "npm failed with exit code 1: npm error code E$status" | Should -Be $expected
        }
    }

    # Scenario: Root and optional tarballs are restored under an HTTPS lock with platform- and engine-excluded entries.
    # Purpose: Verify offline npm consumes valid bytes and that cache restoration rejects lost or altered published bytes.
    It 'InterT79_installs_a_locked_tarball_offline_and_rejects_corrupt_content (with engines=<WithEngines>)' -TestCases @(
        @{ WithEngines = $false }
        @{ WithEngines = $true }
    ) {
        param([bool] $WithEngines)
        $npm = Assert-NpmCommand
        $fixtureRoot = Join-Path $TestDrive "offline-$WithEngines"
        $source = Join-Path $fixtureRoot 'package'
        $project = Join-Path $fixtureRoot 'project'
        $seed = Join-Path $fixtureRoot 'seed'
        $restored = Join-Path $fixtureRoot 'restored'
        $optionalSource = Join-Path $fixtureRoot 'optional'
        foreach ($dir in @($source, $project, $seed, $restored, $optionalSource)) { [void][IO.Directory]::CreateDirectory($dir) }
        $optionalDependencies = '"fixture-optional":"1.0.0","fixture-other-platform":"1.0.0"'
        $compatibleEngines = ''
        if ($WithEngines) {
            $optionalDependencies += ',"fixture-node-engine":"1.0.0","fixture-npm-engine":"1.0.0"'
            $compatibleEngines = ',"engines":{"node":"^0.0.1 || >=1","npm":">=1 <1000"}'
        }
        [IO.File]::WriteAllText((Join-Path $source 'package.json'), "{`"name`":`"skill-tools`",`"version`":`"1.0.0`",`"bin`":{`"skill-tools`":`"entry.js`"},`"optionalDependencies`":{$optionalDependencies}}")
        [IO.File]::WriteAllText((Join-Path $optionalSource 'package.json'), "{`"name`":`"fixture-optional`",`"version`":`"1.0.0`"$compatibleEngines}")
        [IO.File]::WriteAllText((Join-Path $source 'entry.js'), "#!/usr/bin/env node`n")
        $config = @('--offline', '--ignore-scripts', '--no-audit', '--no-fund', '--update-notifier=false',
            "--userconfig=$(Join-Path $fixtureRoot 'user.npmrc')", "--globalconfig=$(Join-Path $fixtureRoot 'global.npmrc')")
        & $npm pack $source "--pack-destination=$seed" "--cache=$seed" @config 2>$null | Out-Null
        $LASTEXITCODE | Should -Be 0
        $tarball = Join-Path $seed 'skill-tools-1.0.0.tgz'
        & $npm cache add $tarball "--cache=$seed" @config 2>$null | Out-Null
        $LASTEXITCODE | Should -Be 0
        & $npm pack $optionalSource "--pack-destination=$seed" "--cache=$seed" @config 2>$null | Out-Null
        $LASTEXITCODE | Should -Be 0
        $optionalTarball = Join-Path $seed 'fixture-optional-1.0.0.tgz'
        & $npm cache add $optionalTarball "--cache=$seed" @config 2>$null | Out-Null
        $LASTEXITCODE | Should -Be 0
        $sha = [Security.Cryptography.SHA512]::Create()
        try {
            $integrity = 'sha512-' + [Convert]::ToBase64String($sha.ComputeHash([IO.File]::ReadAllBytes($tarball)))
            $optionalIntegrity = 'sha512-' + [Convert]::ToBase64String($sha.ComputeHash([IO.File]::ReadAllBytes($optionalTarball)))
            $excludedIntegrity = 'sha512-' + [Convert]::ToBase64String($sha.ComputeHash([byte[]]@(1)))
        }
        finally { $sha.Dispose() }
        [IO.File]::WriteAllText((Join-Path $project 'package.json'), '{"name":"fixture","version":"1.0.0","dependencies":{"skill-tools":"1.0.0"}}')
        $lockPath = Join-Path $project 'package-lock.json'
        $engineEntries = if ($WithEngines) {
            @"
  "node_modules/fixture-node-engine":{"version":"1.0.0","resolved":"https://registry.npmjs.org/fixture-node-engine/-/fixture-node-engine-1.0.0.tgz","integrity":"$excludedIntegrity","optional":true,"engines":{"node":"<1","npm":"*"},"dependencies":{"fixture-engine-leaf":"1.0.0"}},
  "node_modules/fixture-npm-engine":{"version":"1.0.0","resolved":"https://registry.npmjs.org/fixture-npm-engine/-/fixture-npm-engine-1.0.0.tgz","integrity":"$excludedIntegrity","optional":true,"engines":{"node":"*","npm":"<1"}},
  "node_modules/fixture-engine-leaf":{"version":"1.0.0","resolved":"https://registry.npmjs.org/fixture-engine-leaf/-/fixture-engine-leaf-1.0.0.tgz","integrity":"$excludedIntegrity","optional":true},
"@
        }
        [IO.File]::WriteAllText($lockPath, @"
{"name":"fixture","version":"1.0.0","lockfileVersion":3,"requires":true,"packages":{
  "":{"name":"fixture","version":"1.0.0","dependencies":{"skill-tools":"1.0.0"}},
  "node_modules/skill-tools":{"version":"1.0.0","resolved":"https://registry.npmjs.org/skill-tools/-/skill-tools-1.0.0.tgz","integrity":"$integrity","bin":{"skill-tools":"entry.js"},"optionalDependencies":{$optionalDependencies}},
  "node_modules/fixture-optional":{"version":"1.0.0","resolved":"https://registry.npmjs.org/fixture-optional/-/fixture-optional-1.0.0.tgz","integrity":"$optionalIntegrity","optional":true$compatibleEngines},
$engineEntries
  "node_modules/fixture-other-platform":{"version":"1.0.0","resolved":"https://registry.npmjs.org/fixture-other-platform/-/fixture-other-platform-1.0.0.tgz","integrity":"$excludedIntegrity","optional":true,"os":["unsupported-platform"]}}}
"@)
        $platform = Get-SkillToolsNpmPlatform -NodeCommand (Assert-Command -Name 'node') -NpmCommand $npm -LockPath $lockPath -TimeoutSeconds 30
        $locked = Get-NpmLockIdentity -LockPath $lockPath -ApprovedRegistry 'https://registry.npmjs.org/' -ExpectedRootIntegrity $integrity -ExpectedVersion '1.0.0' -Platform $platform
        $excludedPackages = @('fixture-other-platform')
        if ($WithEngines) { $excludedPackages += @('fixture-node-engine', 'fixture-npm-engine', 'fixture-engine-leaf') }
        $expectedExcluded = $excludedPackages | ForEach-Object { "node_modules/$_" } | Sort-Object
        ($locked.platformExcludedPaths | Sort-Object) -join ',' | Should -Be ($expectedExcluded -join ',')
        $content = '_cacache/content-v2/sha512'
        $cache = Join-Path $fixtureRoot 'published'
        $staging = Join-Path $fixtureRoot 'staging'
        $contentSha256 = Copy-SkillToolsTarballCache (Join-Path $seed $content) $staging $locked
        Publish-ResolverCache -Source $staging -Destination $cache -ContentSha256 $contentSha256
        $publishedContent = Join-Path $cache 'content'
        $expectedSha256 = Get-ResolverCacheContentSha256 -CacheDirectory $cache
        Copy-SkillToolsTarballCache $publishedContent (Join-Path $restored $content) $locked -ExpectedContentSha256 $expectedSha256 |
            Should -Be $contentSha256
        & $npm ci "--prefix=$project" "--cache=$restored" @config 2>$null | Out-Null
        $LASTEXITCODE | Should -Be 0
        Test-Path (Join-Path $project 'node_modules/skill-tools/entry.js') | Should -Be $true
        Test-Path (Join-Path $project 'node_modules/fixture-optional/package.json') | Should -Be $true
        foreach ($name in $excludedPackages) {
            Test-Path (Join-Path $project "node_modules/$name/package.json") | Should -Be $false
        }
        Assert-SkillToolsInstalledPackages -InstallPath $project -LockIdentity $locked
        $optionalHash = (Get-FileHash -LiteralPath $optionalTarball -Algorithm SHA512).Hash
        $optionalContent = Get-ChildItem -LiteralPath $publishedContent -File -Recurse | Where-Object Name -eq $optionalHash.Substring(4)
        Remove-Item -LiteralPath $optionalContent.FullName
        Assert-AcquisitionFailure {
            Copy-SkillToolsTarballCache $publishedContent (Join-Path $fixtureRoot 'incomplete') $locked -ExpectedContentSha256 $expectedSha256
        } 'skill-tools cache failed content verification'

        $missingOptional = Get-ChildItem -LiteralPath (Join-Path $restored $content) -File -Recurse | Where-Object Name -eq $optionalHash.Substring(4)
        $optionalBytes = [IO.File]::ReadAllBytes($missingOptional.FullName)
        Remove-Item -LiteralPath $missingOptional.FullName
        & $npm ci "--prefix=$project" "--cache=$restored" @config 2>$null | Out-Null
        $LASTEXITCODE | Should -Be 0
        Test-Path (Join-Path $project 'node_modules/fixture-optional/package.json') | Should -Be $false
        $incompleteCache = Join-Path $fixtureRoot 'incomplete-publication'
        Assert-AcquisitionFailure {
            $digest = Copy-SkillToolsTarballCache (Join-Path $restored $content) (Join-Path $fixtureRoot 'incomplete-staging') $locked
            Publish-ResolverCache -Source (Join-Path $TestDrive 'incomplete-staging') -Destination $incompleteCache -ContentSha256 $digest
        } "missing locked tarball for 'node_modules/fixture-optional'"
        Test-Path -LiteralPath $incompleteCache | Should -Be $false

        $rootHash = (Get-FileHash -LiteralPath $tarball -Algorithm SHA512).Hash
        $cacheFile = Get-ChildItem (Join-Path $restored $content) -File -Recurse | Where-Object Name -eq $rootHash.Substring(4)
        [IO.File]::WriteAllBytes($missingOptional.FullName, $optionalBytes)
        Remove-Item -LiteralPath $cacheFile.FullName
        Assert-AcquisitionFailure {
            Copy-SkillToolsTarballCache (Join-Path $restored $content) (Join-Path $fixtureRoot 'never-published') $locked
        } "missing locked tarball for 'node_modules/skill-tools'"
        [IO.File]::WriteAllText($cacheFile.FullName, 'different bytes')
        Assert-AcquisitionFailure {
            Copy-SkillToolsTarballCache (Join-Path $restored $content) (Join-Path $fixtureRoot 'never-published') $locked -ExpectedContentSha256 $expectedSha256
        } 'SHA-512 verification'
        & $npm ci "--prefix=$project" "--cache=$restored" @config 2>$null | Out-Null
        $LASTEXITCODE | Should -Not -Be 0
    }

    # Scenario: npm ci swallows an HTTP 503 for a locked optional tarball.
    # Purpose: Recover on the second GET or explicitly reject the still-incomplete install.
    It 'InterT81_retries_optional_tarball_GET_before_verifying_the_install (always503=<AlwaysUnavailable>)' -TestCases @(
        @{ AlwaysUnavailable = $false }
        @{ AlwaysUnavailable = $true }
    ) {
        param([bool] $AlwaysUnavailable)
        $npm = Assert-NpmCommand
        $node = Assert-Command -Name 'node'
        $project = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $source = Join-Path $project 'optional'
        [void][IO.Directory]::CreateDirectory($source)
        $cache = Join-Path $project 'cache'
        $config = @('--ignore-scripts', '--no-audit', '--no-fund', '--update-notifier=false',
            "--userconfig=$(Join-Path $project 'user.npmrc')",
            "--globalconfig=$(Join-Path $project 'global.npmrc')")
        [IO.File]::WriteAllText((Join-Path $source 'package.json'), '{"name":"fixture-optional","version":"1.0.0"}')
        & $npm pack $source "--pack-destination=$project" --offline @config "--cache=$(Join-Path $project 'pack-cache')" 2>$null | Out-Null
        $LASTEXITCODE | Should -Be 0
        $sha = [Security.Cryptography.SHA512]::Create()
        try {
            $integrity = 'sha512-' + [Convert]::ToBase64String($sha.ComputeHash(
                [IO.File]::ReadAllBytes((Join-Path $project 'fixture-optional-1.0.0.tgz'))))
        }
        finally { $sha.Dispose() }

        $serverPath = Join-Path $project 'registry.cjs'
        [IO.File]::WriteAllText($serverPath, @'
const http = require('node:http')
const fs = require('node:fs')
const tarball = 'fixture-optional-1.0.0.tgz'
const alwaysUnavailable = process.argv[2] === 'True'
let count = 0
const server = http.createServer((req, res) => {
  fs.appendFileSync('requests.log', req.method + ' ' + req.url + '\n')
  if (req.method !== 'GET' || req.url !== '/' + tarball) {
    res.writeHead(404).end()
    return
  }
  if (++count === 1 || alwaysUnavailable) {
    res.writeHead(503).end()
    return
  }
  res.writeHead(200, { 'Content-Type': 'application/octet-stream' }).end(fs.readFileSync(tarball))
})
server.listen(0, '127.0.0.1', () => console.log(server.address().port))
'@)
        $start = [Diagnostics.ProcessStartInfo]::new($node)
        $start.Arguments = '"{0}" {1}' -f $serverPath, $AlwaysUnavailable
        $start.WorkingDirectory = $project
        $start.UseShellExecute = $false
        $start.RedirectStandardOutput = $true
        $server = [Diagnostics.Process]::Start($start)
        try {
            $ready = $server.StandardOutput.ReadLineAsync()
            if (-not $ready.Wait(10000) -or $ready.Result -notmatch '^\d+$') {
                throw 'The loopback npm registry did not start.'
            }
            $registry = "http://127.0.0.1:$($ready.Result)/"
            $lockPath = Join-Path $project 'package-lock.json'
            $package = '{"name":"fixture","version":"1.0.0","optionalDependencies":{"fixture-optional":"1.0.0"}}'
            [IO.File]::WriteAllText((Join-Path $project 'package.json'), $package)
            [IO.File]::WriteAllText($lockPath, @"
{"name":"fixture","version":"1.0.0","lockfileVersion":3,"requires":true,"packages":{
  "":$package,
  "node_modules/fixture-optional":{"version":"1.0.0","resolved":"${registry}fixture-optional-1.0.0.tgz","integrity":"$integrity","optional":true}}}
"@)
            $lockSha256 = Get-FileSha256 -Path $lockPath
            # Use the production acquisition and integrity checks with a loopback HTTP fixture.
            $locked = @{
                entries = @(@{ path = 'node_modules/fixture-optional'; integrity = $integrity })
                platformExcludedPaths = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
            }
            $AcquisitionTimeoutSeconds = 300
            $npmArgs = @('ci', "--prefix=$project", "--registry=$registry", '--replace-registry-host=never',
                '--offline=false', '--prefer-offline=false', "--cache=$cache") + $config
            [void](Invoke-SkillToolsNpmAcquisition -Stage 'skill-tools locked install' -Clock ([Diagnostics.Stopwatch]::StartNew()) `
                -Command $npm -Arguments $npmArgs -LockPath $lockPath -LockSha256 $lockSha256)
            $content = Join-Path $cache '_cacache/content-v2/sha512'
            if ($AlwaysUnavailable) {
                Assert-AcquisitionFailure { Copy-SkillToolsTarballCache $content $null $locked } "missing locked tarball for 'node_modules/fixture-optional'"
                Assert-AcquisitionFailure { Assert-SkillToolsInstalledPackages $project $locked } "missing installed locked package 'node_modules/fixture-optional'"
            }
            else {
                Copy-SkillToolsTarballCache $content $null $locked | Should -Match '^[a-f0-9]{64}$'
                Assert-SkillToolsInstalledPackages $project $locked
            }
            @(Get-Content -LiteralPath (Join-Path $project 'requests.log')) -join ',' |
                Should -Be 'GET /fixture-optional-1.0.0.tgz,GET /fixture-optional-1.0.0.tgz'
        }
        finally {
            if (-not $server.HasExited) {
                $server.Kill()
                [void]$server.WaitForExit(5000)
            }
            $server.Dispose()
        }
    }

    # Scenario: The caller is in an unrelated npm project with its own registry configuration.
    # Purpose: The resolver's real npm launch uses its isolated working directory and generates the lock only at the install prefix.
    It 'InterT82_generates_the_lock_at_the_install_prefix_from_an_unrelated_project' {
        $caller = Join-Path $TestDrive 'unrelated-project'
        $work = Join-Path $TestDrive 'isolated-npm-work'
        $project = Join-Path $TestDrive 'isolated-npm-install'
        [void][IO.Directory]::CreateDirectory($caller)
        [void][IO.Directory]::CreateDirectory($project)
        $callerManifest = '{"name":"unrelated-caller","version":"1.0.0"}'
        [IO.File]::WriteAllText((Join-Path $caller 'package.json'), $callerManifest)
        [IO.File]::WriteAllText((Join-Path $caller '.npmrc'), '@fixture:registry=https://example.test/')
        [IO.File]::WriteAllText((Join-Path $project 'package.json'), '{"name":"isolated-install","version":"1.0.0"}')
        $npm = Assert-NpmCommand
        $node = Assert-Command -Name 'node'
        $previousEnvironment = foreach ($name in (@(Get-ProcessNpmEnvironmentNames) + @(Get-ProcessNodeEnvironmentNames))) {
            [pscustomobject]@{ name = $name; value = [Environment]::GetEnvironmentVariable($name) }
        }

        Push-Location -LiteralPath $caller
        try {
            foreach ($entry in $previousEnvironment) {
                [Environment]::SetEnvironmentVariable($entry.name, $null)
            }
            Invoke-WithApprovedNpmEnvironment -NpmCommand $npm -ApprovedRegistry 'https://registry.npmjs.org/' -WorkPath $work -Action {
                param($registry)
                Invoke-CheckedCommand -Command $node -Arguments @('-p', "require('./package.json').name") |
                    Should -Be 'standard-validation-npm-work'
                $npmArgs = @('install', '--package-lock-only', '--offline', '--workspaces=false', '--global=false',
                    "--prefix=$project", "--registry=$registry")
                Invoke-SkillToolsNpmAcquisition 'skill-tools lock generation' ([Diagnostics.Stopwatch]::StartNew()) $npm $npmArgs | Out-Null
                Test-Path -LiteralPath (Join-Path $work 'package-lock.json') | Should -Be $false
            }
            (Get-Location).Path | Should -Be $caller
        }
        finally {
            foreach ($entry in $previousEnvironment) {
                [Environment]::SetEnvironmentVariable($entry.name, $entry.value)
            }
            Pop-Location
        }

        $lock = Get-Content -Raw -LiteralPath (Join-Path $project 'package-lock.json') | ConvertFrom-Json -AsHashtable
        $lock.packages[''].name | Should -Be 'isolated-install'
        Test-Path -LiteralPath (Join-Path $caller 'package-lock.json') | Should -Be $false
        [IO.File]::ReadAllText((Join-Path $caller 'package.json')) | Should -Be $callerManifest
    }
}
