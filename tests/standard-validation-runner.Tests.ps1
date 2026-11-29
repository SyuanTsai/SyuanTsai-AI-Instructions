

Describe 'Validator reservation name binding' {
    BeforeAll {
        $script:ReservationFixtureRoot = if ($TestDrive -is [IO.DirectoryInfo]) { $TestDrive.FullName } else { [string]$TestDrive }
        if ($IsMacOS -and $script:ReservationFixtureRoot.StartsWith('/var/')) { $script:ReservationFixtureRoot = '/private' + $script:ReservationFixtureRoot }
        . (Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/Invoke-StandardValidation.ps1') -CandidateRoot $script:ReservationFixtureRoot -AdapterPath 'unused' -ArtifactsRoot $script:ReservationFixtureRoot -SourceRepository 'https://example.test/fixture.git' -SourceRevision ('a'*40) -BaseRevision ('b'*40) -DefineFunctionsOnly
        $script:ReservationOriginalAssert = Get-Command Assert-StandardValidationOutputReservation
        function Invoke-ReservationNameMutation {
            param([string]$Target, [string]$Replacement)
            $child = Join-Path $script:ReservationFixtureRoot ('mutate-' + [guid]::NewGuid().ToString('N') + '.ps1')
            [IO.File]::WriteAllText($child,@'
param([string]$Target, [string]$Replacement)
$ErrorActionPreference = 'Stop'
try { [IO.Directory]::Move($Target, $Target + '.moved') }
catch [IO.IOException] { [Console]::Write('rename-denied'); exit 0 }
if ($Replacement -eq 'directory') { [void][IO.Directory]::CreateDirectory($Target) }
else { [void][IO.Directory]::CreateSymbolicLink($Target, $Target + '.moved') }
[Console]::Write('renamed')
'@,[Text.UTF8Encoding]::new($false))
            $hostPath = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
            Invoke-StandardValidationProcess -Command $hostPath -Arguments @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$child,$Target,$Replacement) -WorkingDirectory $script:ReservationFixtureRoot -Environment @{} -TimeoutSeconds 15
        }
    }
    # Scenario: Source setup passes a GitHub API token through the runner namespace, or tries the ambient GitHub key directly.
    # Purpose: Permit the resolver-specific namespace without broadening the child environment credential boundary.
    It 'UnitT05_accepts_the_resolver_token_namespace_and_rejects_GITHUB_TOKEN' {
        $token = 'runner-namespace-fixture-token'
        $child = Get-StandardValidationChildEnvironment -Environment @{ STANDARD_VALIDATION_GITHUB_API_TOKEN = $token }
        $child['STANDARD_VALIDATION_GITHUB_API_TOKEN'] | Should Be $token
        $child.ContainsKey('GITHUB_TOKEN') | Should Be $false
        { Get-StandardValidationChildEnvironment -Environment @{ GITHUB_TOKEN = $token } } | Should Throw "outside the runner namespace"
    }
    # Scenario: A root path and an ordinary child are decomposed without touching the filesystem.
    # Purpose: Preserve the root separator and never pass an empty relative component to P2.
    if ($IsWindows) {
        It 'UnitT10_preserves_windows_root_and_child_components' {
            foreach ($path in @('C:\', [IO.Path]::GetDirectoryName('D:\x.exe'))) {
                $binding = Get-StandardValidationDirectoryBinding -FullPath $path
                $binding.Root | Should Be $path
                $binding.RootOnly | Should Be $true
            }
            $binding = Get-StandardValidationDirectoryBinding -FullPath 'D:\child\'
            $binding.Root | Should Be 'D:\'
            $binding.RelativePath | Should Be 'child'
            $binding.RootOnly | Should Be $false
        }
    } else {
        It 'UnitT10_preserves_unix_root_and_child_components' {
            $binding = Get-StandardValidationDirectoryBinding -FullPath '/'
            $binding.Root | Should Be '/'
            $binding.RootOnly | Should Be $true
            $binding = Get-StandardValidationDirectoryBinding -FullPath '/usr'
            $binding.Root | Should Be '/'
            $binding.RelativePath | Should Be 'usr'
            $binding.RootOnly | Should Be $false
        }
    }
    # Scenario: The validator opens the current filesystem root without creating anything.
    # Purpose: Exercise the root-only P2 route through the production helper.
    It 'InterT20_opens_the_filesystem_root_read_only' {
        $lease = Open-StandardValidationDirectory -Path ([IO.Path]::GetPathRoot($script:ReservationFixtureRoot))
        try { $lease.Observation.Kind | Should Be 'directory' } finally { $lease.Dispose() }
    }
    if (-not $IsWindows) {
        # Scenario: A real child renames either the parent or an ancestor, then substitutes a directory or symlink.
        # Purpose: Reject publication at a moved reservation even when a symlink still reaches the same inode.
        It 'InterT30_rejects_child_output_ancestor_substitution_<Ancestor>_<Replacement>' -TestCases @(
            @{ Ancestor=$false; Replacement='directory' }, @{ Ancestor=$true; Replacement='directory' },
            @{ Ancestor=$false; Replacement='symlink' }, @{ Ancestor=$true; Replacement='symlink' }
        ) {
            param($Ancestor,$Replacement)
            $root = Join-Path $script:ReservationFixtureRoot ([guid]::NewGuid().ToString('N'))
            $parent = Join-Path $root 'output'
            $reservation = New-StandardValidationOutputReservation -Path (Join-Path $parent 'result.json')
            try {
                $target = if ($Ancestor) { $root } else { $parent }
                $child = Invoke-ReservationNameMutation -Target $target -Replacement $Replacement
                $child.status | Should Be 'passed'
                $child.stdout | Should Be 'renamed'
                { Write-StandardValidationJsonReserved -Value @{ state='PASS' } -Path $reservation.path -Stream $reservation.stream -Token $reservation.token } | Should Throw
                (Assert-PlatformFileIdentity -Lease $reservation.stream -Expected $reservation.stream.Observation -SingleLink).Size | Should Be 0
            } finally { $reservation.stream.Dispose() }
        }
        Context 'Child mutation between publication checks' {
            # Scenario: A real child replaces an ancestor after the pre-write validation succeeds.
            # Purpose: Require the post-write name check as well as the pre-write check.
            It 'InterT40_rejects_name_substitution_after_prepublication_check' {
                $script:ReservationMutationTarget = Join-Path $script:ReservationFixtureRoot ([guid]::NewGuid().ToString('N'))
                $reservation = New-StandardValidationOutputReservation -Path (Join-Path $script:ReservationMutationTarget 'nested/result.json')
                Mock Assert-StandardValidationOutputReservation {
                    param($Path,$Stream,$Token,$Context)
                    & $script:ReservationOriginalAssert -Path $Path -Stream $Stream -Token $Token -Context $Context
                    $child = Invoke-ReservationNameMutation -Target $script:ReservationMutationTarget -Replacement 'symlink'
                    $child.status | Should Be 'passed'
                    $child.stdout | Should Be 'renamed'
                }
                try {
                    { Write-StandardValidationJsonReserved -Value @{ state='PASS' } -Path $reservation.path -Stream $reservation.stream -Token $reservation.token } | Should Throw
                    Assert-MockCalled Assert-StandardValidationOutputReservation -Times 1 -Exactly -Scope It
                    (Assert-PlatformFileIdentity -Lease $reservation.stream -Expected $reservation.stream.Observation -SingleLink).Size | Should BeGreaterThan 0
                } finally { $reservation.stream.Dispose() }
            }
        }
    } else {
        # Scenario: A real child tries to rename an output parent or ancestor held by Windows directory guards.
        # Purpose: Prove the rename is denied and publication still reaches the requested name.
        It 'InterT30_windows_guards_deny_child_ancestor_rename_<Ancestor>' -TestCases @(@{Ancestor=$false},@{Ancestor=$true}) {
            param($Ancestor)
            $root = Join-Path $script:ReservationFixtureRoot ([guid]::NewGuid().ToString('N'))
            $parent = Join-Path $root 'output'
            $reservation = New-StandardValidationOutputReservation -Path (Join-Path $parent 'result.json')
            try {
                $target = if ($Ancestor) { $root } else { $parent }
                $child = Invoke-ReservationNameMutation -Target $target -Replacement 'directory'
                $child.status | Should Be 'passed'
                $child.stdout | Should Be 'rename-denied'
                Write-StandardValidationJsonReserved -Value @{ state='PASS' } -Path $reservation.path -Stream $reservation.stream -Token $reservation.token
                ([Text.Encoding]::UTF8.GetString($reservation.stream.ReadAllBytes(4096)) | ConvertFrom-Json).state | Should Be 'PASS'
                (Test-Path -LiteralPath $reservation.path -PathType Leaf) | Should Be $true
            } finally { $reservation.stream.Dispose() }
        }
    }
}

Describe 'Standard core trusted frozen file boundary' {
    BeforeAll {
        $script:TrustedFileFixtureRoot = if ($TestDrive -is [IO.DirectoryInfo]) { $TestDrive.FullName } else { [string]$TestDrive }
        if ($IsMacOS -and $script:TrustedFileFixtureRoot.StartsWith('/var/')) { $script:TrustedFileFixtureRoot = '/private' + $script:TrustedFileFixtureRoot }
        . (Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/Invoke-StandardValidation.ps1') `
            -CandidateRoot $script:TrustedFileFixtureRoot -AdapterPath 'unused' -ArtifactsRoot $script:TrustedFileFixtureRoot `
            -SourceRepository 'https://example.test/trusted-file.git' -SourceRevision ('a'*40) -BaseRevision ('b'*40) -DefineFunctionsOnly
        $script:TrustedFileHost = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
        function New-TrustedFileFixture([string]$Name,[string]$Content='exit 0') {
            $root=Join-Path $script:TrustedFileFixtureRoot $Name
            $candidate=Join-Path $root 'candidate';$artifacts=Join-Path $root 'artifacts';$authority=Join-Path $root 'authority';$trusted=Join-Path $root 'trusted'
            foreach($directory in @($candidate,$artifacts,$authority,$trusted)){[void][IO.Directory]::CreateDirectory($directory)}
            $scriptPath=Join-Path $trusted 'repository-check.ps1'
            [IO.File]::WriteAllText($scriptPath,$Content,[Text.UTF8Encoding]::new($false))
            $hash=(Get-FileHash -LiteralPath $scriptPath -Algorithm SHA256).Hash.ToLowerInvariant()
            [pscustomobject]@{Root=$root;Candidate=$candidate;Artifacts=$artifacts;Authority=$authority;Trusted=$trusted
                Script=$scriptPath;Hash=$hash;Frozen=@([pscustomobject]@{path=$scriptPath;sha256=$hash})}
        }
        function Get-TrustedFileBinding($Fixture,[string]$Executable=$script:TrustedFileHost,[object[]]$Frozen=$Fixture.Frozen,
            [string]$Trusted=$Fixture.Trusted,[string]$Candidate=$Fixture.Candidate,
            [string]$Artifacts=$Fixture.Artifacts,[string]$Authority=$Fixture.Authority) {
            New-StandardCoreTrustedFileBinding -FilePath $Fixture.Script -ExecutablePath $Executable -FrozenFiles $Frozen `
                -TrustedToolRoot $Trusted -CandidateRoot $Candidate -ArtifactsRoot $Artifacts -AuthorityRoot $Authority -Context 'fixture'
        }
    }

    # Scenario: A canonical regular script has one exact frozen path/hash binding outside all mutable roots.
    # Purpose: Admit only the intended trusted pwsh -File source-validation contract.
    It 'UnitT10_accepts_one_exact_trusted_frozen_file_binding' {
        $fixture=New-TrustedFileFixture 'trusted-success'
        $binding=Get-TrustedFileBinding $fixture
        $binding.path | Should -Be $fixture.Script
        $binding.sha256 | Should -Be $fixture.Hash
    }

    # Scenario: The script is absent from frozenFiles, has drifted, or is paired with a non-pwsh executable.
    # Purpose: Fail closed before process creation when any trusted-file identity prerequisite is missing.
    It 'UnitT15_rejects_missing_hash_drift_and_non_pwsh_bindings_<Case>' -TestCases @(
        @{Case='missing';Frozen=@();Executable=$null},
        @{Case='hash-drift';Frozen=@([pscustomobject]@{path='__PATH__';sha256=('0'*64)});Executable=$null},
        @{Case='non-pwsh';Frozen=$null;Executable='tool.exe'}
    ) {
        param($Case,$Frozen,$Executable)
        $fixture=New-TrustedFileFixture "trusted-$Case"
        if($Case-ceq'hash-drift'){$Frozen[0].path=$fixture.Script}
        if($null-eq$Frozen){$Frozen=$fixture.Frozen}
        if([string]::IsNullOrEmpty([string]$Executable)){$Executable=$script:TrustedFileHost}
        {Get-TrustedFileBinding $fixture -Executable $Executable -Frozen $Frozen}|Should -Throw
    }

    # Scenario: A frozen script is absolute and hash-correct but is outside TrustedToolRoot.
    # Purpose: A frozenFiles entry alone must not admit an arbitrary external script.
    It 'UnitT17_rejects_a_frozen_file_outside_the_trusted_tool_root' {
        $fixture=New-TrustedFileFixture 'trusted-outside-root'
        $otherTrustedRoot=Join-Path $fixture.Root 'other-trusted'
        [void][IO.Directory]::CreateDirectory($otherTrustedRoot)
        {Get-TrustedFileBinding $fixture -Trusted $otherTrustedRoot}|Should -Throw
    }

    # Scenario: The otherwise frozen trusted script is placed below one mutable or authority-owned root.
    # Purpose: TrustedToolRoot membership must never override candidate, artifact, or authority exclusion.
    It 'UnitT20_rejects_trusted_files_inside_the_<RootName>_root' -TestCases @(
        @{RootName='candidate'},@{RootName='artifacts'},@{RootName='authority'}
    ) {
        param($RootName)
        $fixture=New-TrustedFileFixture "trusted-root-$RootName"
        $roots=@{candidate=$fixture.Candidate;artifacts=$fixture.Artifacts;authority=$fixture.Authority}
        $roots[$RootName]=$fixture.Trusted
        {Get-TrustedFileBinding $fixture -Candidate $roots.candidate -Artifacts $roots.artifacts -Authority $roots.authority}|Should -Throw
    }

    if(-not$IsWindows){
        # Scenario: A trusted-file name is a symbolic link on a native Unix host.
        # Purpose: Reject link traversal without registering a skipped cross-platform case.
        It 'UnitT25_rejects_a_trusted_file_symbolic_link' {
            $fixture=New-TrustedFileFixture 'trusted-symlink'
            $target=Join-Path $fixture.Trusted 'target.ps1';[IO.File]::Move($fixture.Script,$target)
            [void](New-Item -ItemType SymbolicLink -Path $fixture.Script -Target $target)
            $hash=(Get-FileHash -LiteralPath $fixture.Script -Algorithm SHA256).Hash.ToLowerInvariant()
            $fixture.Frozen=@([pscustomobject]@{path=$fixture.Script;sha256=$hash})
            {Get-TrustedFileBinding $fixture}|Should -Throw
        }
    }

    # Scenario: A second hard-link name aliases the frozen trusted script.
    # Purpose: Enforce single-link identity on every native platform without adding a skip.
    It 'UnitT30_rejects_a_trusted_file_hardlink' {
        $fixture=New-TrustedFileFixture 'trusted-hardlink'
        [void](New-Item -ItemType HardLink -Path (Join-Path $fixture.Trusted 'alias.ps1') -Target $fixture.Script)
        {Get-TrustedFileBinding $fixture}|Should -Throw
    }

    # Scenario: pwsh starts one exact trusted frozen script and the bytes remain stable through exit.
    # Purpose: Exercise the pre-start, post-start, and post-execution lease/hash checks on the owned process path.
    It 'InterT40_runs_and_revalidates_the_trusted_file' {
        $fixture=New-TrustedFileFixture 'trusted-process' "[Console]::Write('trusted'); exit 0"
        $binding=Get-TrustedFileBinding $fixture
        $result=Invoke-StandardValidationProcess -Command $script:TrustedFileHost `
            -Arguments @('-NoProfile','-NonInteractive','-File',$fixture.Script) -WorkingDirectory $fixture.Root `
            -Environment @{} -TimeoutSeconds 30 -TrustedFileBinding $binding
        $result.status | Should -Be 'passed'
        $result.stdout | Should -Be 'trusted'
    }

    # Scenario: The trusted script changes after admission but before process launch.
    # Purpose: Revalidate the frozen hash at the process boundary rather than trusting the earlier adapter check.
    It 'InterT42_fails_closed_on_trusted_file_pre_start_hash_drift' {
        $fixture=New-TrustedFileFixture 'trusted-process-pre-drift'
        $binding=Get-TrustedFileBinding $fixture
        [IO.File]::AppendAllText($fixture.Script,'# drift',[Text.UTF8Encoding]::new($false))
        $result=Invoke-StandardValidationProcess -Command $script:TrustedFileHost `
            -Arguments @('-NoProfile','-NonInteractive','-File',$fixture.Script) -WorkingDirectory $fixture.Root `
            -Environment @{} -TimeoutSeconds 30 -TrustedFileBinding $binding
        $result.status | Should -Not -Be 'passed'
    }

    # Scenario: The trusted script attempts to change its own bytes after pwsh starts.
    # Purpose: A write denial or the post-execution hash check must prevent a passing result on every platform.
    It 'InterT45_fails_closed_on_trusted_file_post_start_hash_drift' {
        $fixture=New-TrustedFileFixture 'trusted-process-drift' "[IO.File]::AppendAllText(`$PSCommandPath,'# drift'); exit 0"
        $binding=Get-TrustedFileBinding $fixture
        $result=Invoke-StandardValidationProcess -Command $script:TrustedFileHost `
            -Arguments @('-NoProfile','-NonInteractive','-File',$fixture.Script) -WorkingDirectory $fixture.Root `
            -Environment @{} -TimeoutSeconds 30 -TrustedFileBinding $binding
        $result.status | Should -Not -Be 'passed'
    }
}

Describe 'Validator shared process evidence' {
    BeforeAll {
        $TestDrive = if ($TestDrive -is [IO.DirectoryInfo]) { $TestDrive.FullName } else { [string]$TestDrive }
        if ($IsMacOS -and $TestDrive.StartsWith('/var/')) { $TestDrive = '/private' + $TestDrive }
        . (Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/Invoke-StandardValidation.ps1') -CandidateRoot $TestDrive -AdapterPath 'unused' -ArtifactsRoot $TestDrive -SourceRepository 'https://example.test/fixture.git' -SourceRevision ('a'*40) -BaseRevision ('b'*40) -DefineFunctionsOnly
        $script:ValidatorTestHost = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
        function Invoke-ValidatorProcessFixture {
            param([string]$Text, [int]$Timeout = 10, [string]$Cancel, [string[]]$ChildArguments = @())
            $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            [void][IO.Directory]::CreateDirectory($root)
            $child = Join-Path $root 'child.ps1'
            [IO.File]::WriteAllText($child,$Text,[Text.UTF8Encoding]::new($false))
            $arguments = @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$child) + $ChildArguments
            if (-not [string]::IsNullOrEmpty($Cancel)) { $arguments += @('-CancelPath',$Cancel) }
            Invoke-StandardValidationProcess -Command $script:ValidatorTestHost -Arguments $arguments -WorkingDirectory $root -Environment @{} -TimeoutSeconds $Timeout -CancellationPath $Cancel
        }
    }
    # Scenario: A real child completes with two bounded streams.
    # Purpose: Bind the actual P3 isolation, cleanup and runtime to the validator result.
    It 'InterT10_records_actual_platform_owner_and_runtime' {
        $result = Invoke-ValidatorProcessFixture "[Console]::Out.Write('ok'); [Console]::Error.Write('diagnostic'); exit 0"
        $result.status | Should -Be 'passed'
        $result.stdout | Should -Be 'ok'
        $result.stderr | Should -Be 'diagnostic'
        $result.processOwnership.startIdentity | Should -Not -BeNullOrEmpty
        $result.processOwnership.isolationLevel | Should -Be $(if ($IsWindows) { 'strong' } else { 'cooperative' })
        $result.processOwnership.cleanup.CleanedUp | Should -Be $true
        $result.processOwnership.runtime.manifestSha256 | Should -Match '^[a-f0-9]{64}$'
        $result.processOwnership.limitations | Should -Contain 'same-account-adversarial-writer-out-of-scope'
        $schemaPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'docs/standards/schemas/standard-core-evidence-v2.schema.json'
        $schema = Get-Content -Raw $schemaPath | ConvertFrom-Json
        Test-Json -Json ($result.processOwnership | ConvertTo-Json -Depth 30) -Schema ($schema.'$defs'.processOwnership | ConvertTo-Json -Depth 30) | Should -BeTrue
    }
    # Scenario: A real child exceeds its deadline.
    # Purpose: Preserve timeout and verified cleanup across the shared boundary.
    It 'InterT20_bounds_timeout' {
        $result = Invoke-ValidatorProcessFixture 'Start-Sleep -Seconds 30' -Timeout 1
        $result.status | Should -Be 'timeout'
        $result.cleanedUp | Should -Be $true
        $result.processOwnership.terminationReason | Should -Be 'deadline'
    }
    # Scenario: The real child writes the cancellation marker while it is running.
    # Purpose: Exercise cancellation after owned start, not only the pre-start branch.
    It 'InterT30_cancels_running_child' {
        $cancel = Join-Path $TestDrive 'cancel-running'
        $result = Invoke-ValidatorProcessFixture 'param([string]$CancelPath) [IO.File]::WriteAllText($CancelPath,"cancel"); Start-Sleep -Seconds 30' -Cancel $cancel
        $result.status | Should -Be 'cancelled'
        $result.cleanedUp | Should -Be $true
    }
    # Scenario: Each real stream independently exceeds a small capture budget.
    # Purpose: Keep per-stream bounded prefixes and fail the command on overflow.
    It 'InterT40_enforces_each_stream_quota' {
        $previous = $script:StandardValidationChildOutputQuotaCharacters
        try {
            $script:StandardValidationChildOutputQuotaCharacters = 128
            foreach ($stream in @('Out','Error')) {
                $result = Invoke-ValidatorProcessFixture 'param([string]$Stream) if ($Stream -eq "Out") { [Console]::Out.Write(("x"*4096)) } else { [Console]::Error.Write(("x"*4096)) }; Start-Sleep -Seconds 30' -ChildArguments @('-Stream',$stream)
                $result.status | Should -Be 'failed'
                $result.outputQuotaExceeded | Should -Be $true
                $result.stdout.Length | Should -BeLessThan 129
                $result.stderr.Length | Should -BeLessThan 129
                $result.cleanedUp | Should -Be $true
            }
        } finally { $script:StandardValidationChildOutputQuotaCharacters = $previous }
    }
    # Scenario: The child starts a grandchild and exits without waiting for it.
    # Purpose: A successful root exit must still reclaim the owned descendant.
    It 'InterT50_reclaims_descendants_after_parent_exit' {
        $result = Invoke-ValidatorProcessFixture @'
$info = [Diagnostics.ProcessStartInfo]::new()
$info.FileName = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
$info.UseShellExecute = $false
$info.CreateNoWindow = $true
foreach ($arg in @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-Command','Start-Sleep -Seconds 30')) { [void]$info.ArgumentList.Add($arg) }
$child = [Diagnostics.Process]::Start($info)
[Console]::WriteLine($child.Id)
exit 0
'@
        $result.status | Should -Be 'passed'
        $result.cleanedUp | Should -Be $true
        $descendant = Get-Process -Id ([int]$result.stdout.Trim()) -ErrorAction SilentlyContinue
        $descendant | Should -BeNullOrEmpty
        $result.processOwnership.cleanup.RemainingPids.Count | Should -Be 0
    }
    # Scenario: Cleanup receives the wrong start identity for a real live child.
    # Purpose: PID reuse protection sends no signal, and an uncertain receipt cannot pass.
    Context 'Stale identity fault injection' {
        It 'InterT60_rejects_stale_identity_and_fails_closed_on_cleanup' {
            $script:ValidatorStaleIdentityObserved = $false
            Mock Stop-StandardValidationOwnedProcess {
                param($Lease, $ExpectedStartIdentity, $CancellationRequested)
                $receipt = Stop-PlatformOwnedProcess -Lease $Lease -ExpectedStartIdentity 'stale-start-identity'
                $script:ValidatorStaleIdentityObserved = $receipt.SignalsSent -eq 0 -and -not $receipt.CleanedUp
                return $receipt
            }
            # Child creates its cancellation barrier, keeping it live until cleanup.
            $cancel = Join-Path $TestDrive 'cancel-stale'
            $result = Invoke-ValidatorProcessFixture 'param([string]$CancelPath) [IO.File]::WriteAllText($CancelPath,"cancel"); Start-Sleep -Seconds 30' -Cancel $cancel
            $script:ValidatorStaleIdentityObserved | Should -BeTrue
            $result.status | Should -Be 'cleanup-failed'
            $result.cleanedUp | Should -BeFalse
            $result.processOwnership.cleanup.Uncertainty | Should -Be 'process-start-identity-mismatch'
            # Dispose still performs a valid cleanup after the rejected request.
            (Get-Process -Id $result.processId -ErrorAction SilentlyContinue) | Should -BeNullOrEmpty
        }
    }
    if ($IsWindows) {
        Context 'Windows startup cleanup uncertainty' {
            # Scenario: Windows creates a process, then a later startup operation fails and root termination cannot be confirmed.
            # Purpose: Startup cleanup uncertainty must override the default startup-failed result and fail closed.
            It 'InterT62_returns_cleanup_failed_when_windows_startup_exit_is_unconfirmed' {
                Mock Start-PlatformOwnedProcess {
                    param($ExecutableLease,$ArgumentZero,$ArgumentList,$Environment,$WorkingDirectoryLease,$Deadline,$StdoutPath,$StderrPath,$OutputLimitCharacters)
                    $failure = New-Object InvalidOperationException('fixture-windows-startup-setting-failure')
                    $failure.Data['StartupRootExitConfirmed'] = $false
                    $failure.Data['StartupCleanupUncertainty'] = 'fixture-root-termination-unconfirmed'
                    throw $failure
                }
                $result = Invoke-StandardValidationProcess -Command $script:ValidatorTestHost -Arguments @('-NoProfile','-NonInteractive','-Command','exit 0') -WorkingDirectory $TestDrive -Environment @{} -TimeoutSeconds 10
                Assert-MockCalled Start-PlatformOwnedProcess -Times 1 -Exactly -Scope It
                $result.status | Should Be 'cleanup-failed'
                $result.cleanedUp | Should Be $false
                $result.processId | Should BeNullOrEmpty
                $result.processOwnership.cleanup | Should BeNullOrEmpty
                $result.stderr | Should Match 'fixture-windows-startup-setting-failure'
            }
        }
    }
    # Scenario: Several stages start after a rejected cleanup request has been disposed.
    # Purpose: Release the Unix admission guard before the next start and isolate Pester 4 mocks by context.
    It 'InterT65_disposes_each_owner_before_the_next_stage' {
        foreach ($sample in 1..3) {
            $result = Invoke-ValidatorProcessFixture 'param([string]$Value) [Console]::Write($Value); exit 0' -ChildArguments @('-Value',[string]$sample)
            $result.status | Should -Be 'passed'
            $result.stdout | Should -Be ([string]$sample)
            $result.cleanedUp | Should -BeTrue
            $result.processOwnership.cleanup.CaptureReadersStopped | Should -BeTrue
            $result.processOwnership.cleanup.CaptureResourcesClosed | Should -BeTrue
            $result.processOwnership.cleanup.RemainingPids.Count | Should -Be 0
        }
    }
    # Scenario: Output is reserved once and the session location differs from the native current directory.
    # Purpose: P2 identity, create-only publication and PowerShell-relative path semantics remain intact.
    It 'InterT70_publishes_only_the_reserved_output_once' {
        $root = Join-Path $TestDrive 'reservation'
        [void][IO.Directory]::CreateDirectory($root)
        Push-Location $root
        try {
            (Get-StandardValidationFullPath -Path 'evidence.json' -Context 'fixture') | Should -Be (Join-Path $root 'evidence.json')
            $reservation = New-StandardValidationOutputReservation -Path 'evidence.json'
            try {
                { New-StandardValidationOutputReservation -Path 'evidence.json' } | Should -Throw
                { Assert-StandardValidationOutputReservation -Path 'other.json' -Stream $reservation.stream -Token $reservation.token -Context 'fixture' } | Should -Throw
                Write-StandardValidationJsonReserved -Path 'evidence.json' -Stream $reservation.stream -Token $reservation.token -Value @{state='PASS'}
                { Write-StandardValidationJsonReserved -Path 'evidence.json' -Stream $reservation.stream -Token $reservation.token -Value @{state='FAILED'} } | Should -Throw
            } finally { $reservation.stream.Dispose() }
            (Get-Content -Raw 'evidence.json' | ConvertFrom-Json).state | Should -Be 'PASS'
        } finally { Pop-Location }
    }
    # Scenario: The command is a script rather than a native executable.
    # Purpose: The shared owner still supports interpreter dispatch and preserves argument boundaries.
    It 'InterT80_runs_script_command_with_literal_arguments' {
        $child = Join-Path $TestDrive 'literal.ps1'
        [IO.File]::WriteAllText($child,'param([string]$Value) [Console]::Write($Value); exit 0',[Text.UTF8Encoding]::new($false))
        $result = Invoke-StandardValidationProcess -Command $child -Arguments @('space and & literal') -WorkingDirectory $TestDrive -Environment @{} -TimeoutSeconds 60
        $result.status | Should -Be 'passed'
        $result.stdout | Should -Be 'space and & literal'
    }
    # Scenario: A script mixes one positional value, a named value beginning with '-', and a switch.
    # Purpose: Preserve native parameter semantics while keeping every caller token out of command text and wrapper environment variables.
    It 'InterT81_binds_script_named_switch_and_positional_arguments_as_data' {
        $child = Join-Path $TestDrive 'named-arguments.ps1'
        [IO.File]::WriteAllText($child,@'
[CmdletBinding(PositionalBinding=$false)]
param(
    [Parameter(Position=0)][string]$Position,
    [Parameter(Mandatory=$true)][string]$Name,
    [switch]$Enabled
)
[Console]::Write(([ordered]@{
    position=$Position
    name=$Name
    enabled=[bool]$Enabled
    wrapperCommand=[string]$env:STANDARD_VALIDATION_WRAPPER_COMMAND
    wrapperArguments=[string]$env:STANDARD_VALIDATION_WRAPPER_ARGUMENTS
}|ConvertTo-Json -Compress))
'@,[Text.UTF8Encoding]::new($false))
        $result = Invoke-StandardValidationProcess -Command $child `
            -Arguments @('position-value','-Name','-leading-value','-Enabled') `
            -WorkingDirectory $TestDrive -Environment @{} -TimeoutSeconds 60
        $result.status | Should -Be 'passed'
        $value=$result.stdout|ConvertFrom-Json
        $value.position | Should -Be 'position-value'
        $value.name | Should -Be '-leading-value'
        $value.enabled | Should -BeTrue
        $value.wrapperCommand | Should -BeNullOrEmpty
        $value.wrapperArguments | Should -BeNullOrEmpty
    }
    # Scenario: A script invokes a failing native command, then returns without exit.
    # Purpose: Preserve the bootstrap's native exit code instead of reporting a successful pwsh -File invocation.
    It 'InterT82_propagates_script_native_failure_without_explicit_exit' {
        $child = Join-Path $TestDrive 'native-failure.ps1'
        [IO.File]::WriteAllText($child,@'
param([string]$NativeHost)
& $NativeHost -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command 'exit 23'
[Console]::Write('returned-after-native')
'@,[Text.UTF8Encoding]::new($false))
        $result = Invoke-StandardValidationProcess -Command $child -Arguments @($script:ValidatorTestHost) -WorkingDirectory $TestDrive -Environment @{} -TimeoutSeconds 60
        $result.status | Should -Be 'failed'
        $result.exitCode | Should -Be 23
        $result.stdout | Should -Be 'returned-after-native'
        $result.cleanedUp | Should -BeTrue
    }
    # Scenario: A script receives a negative integer and a dash-leading string through explicitly positioned parameters.
    # Purpose: Preserve array-splat positional binding instead of misclassifying unmatched dash-leading values as parameter names.
    It 'InterT83_preserves_unmatched_dash_leading_positional_arguments' {
        $child = Join-Path $TestDrive 'dash-positionals.ps1'
        [IO.File]::WriteAllText($child,@'
[CmdletBinding(PositionalBinding=$false)]
param(
    [Parameter(Position=0)][int]$Number,
    [Parameter(Position=1)][string]$Text
)
[Console]::Write(([ordered]@{number=$Number;text=$Text}|ConvertTo-Json -Compress))
'@,[Text.UTF8Encoding]::new($false))
        $result = Invoke-StandardValidationProcess -Command $child -Arguments @('-1','-literal') -WorkingDirectory $TestDrive -Environment @{} -TimeoutSeconds 60
        $result.status | Should -Be 'passed'
        $value=$result.stdout|ConvertFrom-Json
        $value.number | Should -Be -1
        $value.text | Should -Be '-literal'
    }
    # Scenario: A script writes an ordinary non-terminating PowerShell error.
    # Purpose: The owned interpreter must inherit stop-on-error semantics from the trusted bootstrap.
    It 'InterT84_fails_script_on_nonterminating_error' {
        $child = Join-Path $TestDrive 'powershell-error.ps1'
        [IO.File]::WriteAllText($child,"Write-Error 'fixture-script-error'; [Console]::Write('must-not-continue')",[Text.UTF8Encoding]::new($false))
        $result = Invoke-StandardValidationProcess -Command $child -Arguments @() -WorkingDirectory $TestDrive -Environment @{} -TimeoutSeconds 60
        $result.status | Should -Be 'failed'
        $result.exitCode | Should -Not -Be 0
        $result.stdout | Should -Be ''
        $result.stderr | Should -Match 'fixture-script-error'
        $result.cleanedUp | Should -BeTrue
    }
    # Scenario: The dispatched script rejects a value during native PowerShell parameter binding.
    # Purpose: A target-script binding failure must be an explicit nonzero runner result on every host.
    It 'InterT85_fails_script_parameter_validation_with_a_nonzero_exit' {
        $child = Join-Path $TestDrive 'parameter-validation.ps1'
        [IO.File]::WriteAllText($child,"param([ValidatePattern('^[0-9a-f]{64}$')][string]`$Hash) exit 0",[Text.UTF8Encoding]::new($false))
        $result = Invoke-StandardValidationProcess -Command $child -Arguments @('-Hash','invalid') `
            -WorkingDirectory $TestDrive -Environment @{} -TimeoutSeconds 60
        $result.status | Should -Be 'failed'
        $result.exitCode | Should -Be 1
        $result.stderr | Should -Not -BeNullOrEmpty
        $result.stderr | Should -Match 'Hash'
        $result.cleanedUp | Should -BeTrue
    }
    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
        # Scenario: A Windows command shim requires an interpreter.
        # Purpose: Preserve command-shim support inside the P3 Job boundary.
        It 'InterT90_runs_windows_command_shim' {
            $child = Join-Path $TestDrive 'literal.cmd'
            [IO.File]::WriteAllText($child,"@echo off`r`necho fixture-shim`r`nexit /b 0`r`n",[Text.UTF8Encoding]::new($false))
            $result = Invoke-StandardValidationProcess -Command $child -Arguments @() -WorkingDirectory $TestDrive -Environment @{} -TimeoutSeconds 10
            $result.status | Should -Be 'passed'
            $result.stdout.Trim() | Should -Be 'fixture-shim'
            $result.processOwnership.isolation | Should -Be 'windows-job-object'
        }
    }
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
        # Scenario: PATH names a relative executable symlink below a symlinked directory.
        # Purpose: Resolve both path components and bind the final regular file through P2/P3.
        It 'InterT95_runs_symlink_executable_and_records_physical_command' {
            $root = Join-Path $TestDrive 'linked-command'
            $physicalDirectory = Join-Path $root 'physical'
            [void][IO.Directory]::CreateDirectory($physicalDirectory)
            $physicalCommand = Join-Path $physicalDirectory 'echo'
            [IO.File]::WriteAllBytes($physicalCommand,[IO.File]::ReadAllBytes('/bin/echo'))
            [IO.File]::SetUnixFileMode($physicalCommand,[IO.UnixFileMode]::UserRead -bor [IO.UnixFileMode]::UserExecute)
            $binDirectory = Join-Path $root 'bin'
            [void][IO.Directory]::CreateDirectory($binDirectory)
            [void](New-Item -ItemType SymbolicLink -Path (Join-Path $binDirectory 'echo') -Target '../physical/echo')
            $command = Join-Path $root 'bin/echo'
            $result = Invoke-StandardValidationProcess -Command $command -Arguments @('linked-host') -WorkingDirectory $root -Environment @{} -TimeoutSeconds 10
            if ($result.status -ne 'passed') { throw ('Symlink command failed: ' + ($result | ConvertTo-Json -Depth 12 -Compress)) }
            $result.status | Should -Be 'passed'
            $result.stdout | Should -Be ('linked-host' + [Environment]::NewLine)
            $result.cleanedUp | Should -BeTrue
            $result.processOwnership.commandPath | Should -Be $command
            $result.processOwnership.resolvedCommandPath | Should -Be $physicalCommand
        }
        if ($IsLinux) {
            $python = Get-Command python3 -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($null -ne $python) {
                & $python.Source -I -c 'import venv' 2>$null
                if ($LASTEXITCODE -eq 0) {
                    # Scenario: A copied venv calls a system Python binary through its own symlink.
                    # Purpose: Descriptor exec must retain sys.executable and the venv-only import location.
                    It 'InterT96_preserves_copied_python_venv_through_symlink' {
                        $pythonHost = (Get-Command python3 -CommandType Application | Select-Object -First 1).Source
                        $root = Join-Path $TestDrive 'python-venv'
                        [void][IO.Directory]::CreateDirectory($root)
                        $source = Join-Path $root 'source'
                        $copied = Join-Path $root 'copied'
                        & $pythonHost -I -m venv --without-pip --symlinks $source
                        $LASTEXITCODE | Should -Be 0
                        & $pythonHost -I -c 'import shutil, sys; shutil.copytree(sys.argv[1], sys.argv[2], symlinks=True)' $source $copied
                        $LASTEXITCODE | Should -Be 0
                        $command = Join-Path $copied 'bin/python'
                        ([IO.FileInfo]::new($command)).LinkTarget | Should -Not -BeNullOrEmpty
                        $site = & $command -I -c 'import sysconfig; print(sysconfig.get_path("purelib"))'
                        $LASTEXITCODE | Should -Be 0
                        $site.StartsWith($copied + '/') | Should -BeTrue
                        [IO.File]::WriteAllText((Join-Path $site 'fixture_venv_only.py'),"marker = 'copied-venv-only'`n",[Text.UTF8Encoding]::new($false))
                        $code = 'import json, sys, fixture_venv_only; print(json.dumps({"executable":sys.executable,"prefix":sys.prefix,"module":fixture_venv_only.__file__,"marker":fixture_venv_only.marker}))'
                        $result = Invoke-StandardValidationProcess -Command $command -Arguments @('-I','-c',$code) -WorkingDirectory $root -Environment @{} -TimeoutSeconds 15
                        if ($result.status -ne 'passed') { throw ('Copied venv command failed: ' + ($result | ConvertTo-Json -Depth 12 -Compress)) }
                        $result.status | Should -Be 'passed'
                        $result.cleanedUp | Should -BeTrue
                        $observed = $result.stdout | ConvertFrom-Json
                        $observed.executable | Should -Be $command
                        $observed.prefix | Should -Be $copied
                        $observed.module | Should -Be (Join-Path $site 'fixture_venv_only.py')
                        $observed.marker | Should -Be 'copied-venv-only'
                        $result.processOwnership.commandPath | Should -Be $command
                        $result.processOwnership.resolvedCommandPath | Should -Not -Be $command
                    }
                }
            }
        }
        Context 'Executable replacement after leasing' {
            # Scenario: The resolved executable is replaced after the validator opens its lease.
            # Purpose: P3 must reject the stale file identity before executing any replacement bytes.
            It 'InterT97_rejects_replaced_symlink_target_after_lease' {
                Initialize-StandardValidationPlatformRuntime
                $script:ValidatorRealStart = Get-Command Start-PlatformOwnedProcess
                $root = Join-Path $TestDrive 'replaced-command'
                [void][IO.Directory]::CreateDirectory($root)
                $script:ValidatorReplacementTarget = Join-Path $root 'target'
                [IO.File]::WriteAllBytes($script:ValidatorReplacementTarget,[IO.File]::ReadAllBytes('/bin/echo'))
                [IO.File]::SetUnixFileMode($script:ValidatorReplacementTarget,[IO.UnixFileMode]::UserRead -bor [IO.UnixFileMode]::UserWrite -bor [IO.UnixFileMode]::UserExecute)
                $command = Join-Path $root 'command'
                [void](New-Item -ItemType SymbolicLink -Path $command -Target 'target')
                Mock Start-PlatformOwnedProcess {
                    param($ExecutableLease,$ArgumentZero,$ArgumentList,$Environment,$WorkingDirectoryLease,$Deadline,$StdoutPath,$StderrPath,$OutputLimitCharacters)
                    [IO.File]::Move($script:ValidatorReplacementTarget,($script:ValidatorReplacementTarget + '.old'))
                    [IO.File]::WriteAllBytes($script:ValidatorReplacementTarget,[IO.File]::ReadAllBytes('/bin/echo'))
                    [IO.File]::SetUnixFileMode($script:ValidatorReplacementTarget,[IO.UnixFileMode]::UserRead -bor [IO.UnixFileMode]::UserExecute)
                    & $script:ValidatorRealStart -ExecutableLease $ExecutableLease -ArgumentZero $ArgumentZero -ArgumentList $ArgumentList -Environment $Environment -WorkingDirectoryLease $WorkingDirectoryLease -Deadline $Deadline -StdoutPath $StdoutPath -StderrPath $StderrPath -OutputLimitCharacters $OutputLimitCharacters
                }
                $result = Invoke-StandardValidationProcess -Command $command -Arguments @('must-not-run') -WorkingDirectory $root -Environment @{} -TimeoutSeconds 10
                Assert-MockCalled Start-PlatformOwnedProcess -Times 1 -Exactly -Scope It
                $result.status | Should -Be 'startup-failed'
                $result.processId | Should -BeNullOrEmpty
                $result.stdout | Should -Be ''
                $result.stderr | Should -Match 'identity'
                $result.processOwnership.resolvedCommandPath | Should -Be $script:ValidatorReplacementTarget
            }
        }
        # Scenario: An npm launcher is a symlink, while its receipt binds a runtime and payload.
        # Purpose: Execute the bound payload through P3 without opening the symlink as a native executable.
        It 'InterT100_dispatches_unix_symlink_using_receipt_runtime_and_payload' {
            $root = Join-Path $TestDrive 'unix-launcher'
            $install = Join-Path $root 'install'
            $snapshot = Join-Path $root 'snapshot'
            foreach ($directory in @($install,$snapshot)) { [void][IO.Directory]::CreateDirectory($directory) }
            $payload = Join-Path $install 'payload.ps1'
            [IO.File]::WriteAllText($payload,@'
param([string]$Value)
if ($Value -cne 'literal & space') { exit 7 }
[Console]::Write('{"schemaVersion":1,"status":"passed","decision":"PASS","candidateIdentity":"fixture"}')
'@,[Text.UTF8Encoding]::new($false))
            $shim = Join-Path $install 'skill-tools'
            [void](New-Item -ItemType SymbolicLink -Path $shim -Target $payload)
            $adapter = Join-Path $root 'adapter.json'
            $receiptPath = Join-Path $root 'receipt.json'
            foreach ($file in @($adapter,$receiptPath,(Join-Path $snapshot 'SKILL.md'))) { [IO.File]::WriteAllText($file,'{}') }
            $commandHash = Get-StandardValidationFileSha256 $shim 'fixture'
            # Use the post-resolution receipt representation and a real interpreter
            # double for Node. The actual boundary rechecks all bound file hashes.
            $receipt = [pscustomobject]@{
                path = $receiptPath; sha256 = (Get-StandardValidationFileSha256 $receiptPath 'fixture')
                installRoot = $install; executableSha256 = $commandHash
                installedClosureSha256 = (Get-StandardValidationDirectoryClosureSha256 $install 'fixture')
                launcher = [pscustomobject]@{
                    kind = 'unix-node-shim'; shimPath = $shim; shimSha256 = $commandHash
                    runtimePath = $script:ValidatorTestHost; runtimeSha256 = (Get-StandardValidationFileSha256 $script:ValidatorTestHost 'fixture')
                    payloadPath = $payload; payloadSha256 = $commandHash
                }
            }
            $spec = [pscustomobject]@{
                command = $shim; arguments = @('literal & space'); commandSha256 = $commandHash; toolReceipt = $receipt
            }
            $snapshotHash = Get-StandardValidationInventorySha256 (Get-StandardValidationInventory $snapshot 'fixture')
            $boundary = @{
                CommandSpec = $spec; RunRoot = (Join-Path $root 'run'); ChildWorkingRoot = (Join-Path $root 'children')
                StageId = 'package-validation'; ToolId = 'fixture'; CandidateId = 'fixture'
                SnapshotRoot = $snapshot; ExpectedSnapshotContentSha256 = $snapshotHash
                SkillsRoot = $snapshot; ActiveSkillsText = 'fixture'; OriginalCandidateRoot = $snapshot
                ExpectedCandidateContentSha256 = $snapshotHash; AdapterPath = $adapter
                ExpectedAdapterSha256 = (Get-StandardValidationFileSha256 $adapter 'fixture'); TimeoutSeconds = 10
            }
            $result = Invoke-StandardValidationCommandAndRecord @boundary
            $result.event.status | Should -Be 'passed'
            $result.event.cleanedUp | Should -BeTrue
            $result.envelope.decision | Should -Be 'PASS'
            $result.event.commandSha256 | Should -Be $commandHash
            # Evidence still binds the original shim command; transport selection must not mutate it.
            $spec.command | Should -Be $shim
            $spec.arguments.Count | Should -Be 1
            [IO.File]::AppendAllText($payload,"`n# changed after receipt binding")
            { Invoke-StandardValidationCommandAndRecord @boundary } | Should -Throw
            $script:StandardValidationLastEvent | Should -BeNullOrEmpty
        }
    }
}

Describe 'Pester shard plan contract' {
    # Scenario: P3 returns completion, timeout, cancellation, quota and uncertain cleanup observations.
    # Purpose: Only a confirmed owner receipt can authorize completed; child result fields are irrelevant.
    It 'UnitT05_maps_owner_state_without_trusting_child_completion' {
        $path = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/Invoke-PesterShardProcess.ps1'
        $tokens=$null; $errors=$null
        $ast=[Management.Automation.Language.Parser]::ParseFile($path,[ref]$tokens,[ref]$errors)
        $definition=$ast.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq 'ConvertTo-PesterShardProcessState'},$true)
        Invoke-Expression $definition.Extent.Text
        $receipt=[pscustomobject]@{CleanedUp=$true;CaptureReadersStopped=$true;CaptureResourcesClosed=$true;Uncertainty=$null;RemainingPids=@()}
        ConvertTo-PesterShardProcessState $receipt 0 'cancelled' $false $true $false | Should Be 'completed'
        ConvertTo-PesterShardProcessState $receipt 2 'cancelled' $false $true $false | Should Be 'failed'
        ConvertTo-PesterShardProcessState $receipt 0 'deadline' $false $true $false | Should Be 'timed-out'
        ConvertTo-PesterShardProcessState $receipt 0 'cancelled' $false $false $true | Should Be 'cancelled'
        ConvertTo-PesterShardProcessState $receipt 0 'cancelled' $true $true $false | Should Be 'output-quota-exceeded'
        foreach ($reason in @('capture-failure','supervisor-failure')) {
            ConvertTo-PesterShardProcessState $receipt 0 $reason $false $true $false | Should Be $reason
        }
        foreach ($field in @('CleanedUp','CaptureReadersStopped','CaptureResourcesClosed')) {
            $receipt.$field=$false
            ConvertTo-PesterShardProcessState $receipt 0 '' $false $true $false | Should Be 'cleanup-failed'
            $receipt.$field=$true
        }
        $receipt.Uncertainty='identity-unknown'
        ConvertTo-PesterShardProcessState $receipt 0 '' $false $true $false | Should Be 'cleanup-failed'
        $receipt.Uncertainty=$null; $receipt.RemainingPids=@(123)
        ConvertTo-PesterShardProcessState $receipt 0 '' $false $true $false | Should Be 'cleanup-failed'
        ConvertTo-PesterShardProcessState $null 0 '' $false $true $false | Should Be 'cleanup-failed'
    }

    # Scenario: Windows reports an unconfirmed root exit without a startup cleanup receipt.
    # Purpose: The shard catch path must recognize the actual Windows Data keys and fail closed.
    It 'UnitT07_rejects_windows_startup_cleanup_uncertainty_without_a_receipt' {
        $path = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/Invoke-PesterShardProcess.ps1'
        $tokens=$null; $errors=$null
        $ast=[Management.Automation.Language.Parser]::ParseFile($path,[ref]$tokens,[ref]$errors)
        $definition=$ast.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq 'Get-PesterShardStartupCleanupEvidence'},$true)
        if ($null -eq $definition) { throw 'The shard executor must expose startup cleanup evidence handling.' }
        Invoke-Expression $definition.Extent.Text
        foreach ($data in @(
            @{StartupRootExitConfirmed=$false;StartupCleanupUncertainty='fixture-root-termination-unconfirmed'},
            @{StartupRootExitConfirmed=$false},
            @{StartupCleanupUncertainty='fixture-root-termination-unconfirmed'},
            @{StartupCleanupConfirmed=$false},
            @{StartupCaptureCleanupUncertainty='fixture-capture-cleanup-unconfirmed'}
        )) {
            $failure = New-Object InvalidOperationException('fixture-windows-startup-setting-failure')
            foreach ($entry in $data.GetEnumerator()) { $failure.Data[$entry.Key] = $entry.Value }
            $evidence = Get-PesterShardStartupCleanupEvidence -Exception $failure
            $evidence.cleanupFailed | Should Be $true
            $evidence.cleanup | Should BeNullOrEmpty
        }
    }

    # Scenario: The complete repository suite contains many non-isolated test files and one file can terminate its hosted PowerShell process.
    # Purpose: Give every bulk test file an independent owned process by default while retaining an exact, configurable partition for bounded diagnostics.
    It 'UnitT10_partitions_bulk_tests_into_independent_owned_processes_by_default' {
        $repositoryRoot = Split-Path -Parent $PSScriptRoot
        $shardPath = Join-Path $repositoryRoot 'scripts/Invoke-PesterShardProcess.ps1'
        $tokens = $null
        $errors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($shardPath, [ref]$tokens, [ref]$errors)
        if (@($errors).Count -ne 0) { throw 'The shard executor must parse before shard-plan testing.' }
        $definition = $ast.Find({ param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and
                $node.Name -ceq 'New-PesterShardPlan'
        }, $true)
        if ($null -eq $definition) { throw 'The shard executor must expose a testable deterministic shard planner.' }
        Invoke-Expression $definition.Extent.Text

        $testRoot = Join-Path $TestDrive 'shard-plan-tests'
        $allPaths = @(
            (Join-Path $testRoot 'alpha.Tests.ps1'),
            (Join-Path $testRoot 'standard-validation-runner.Tests.ps1'),
            (Join-Path $testRoot 'beta.Tests.ps1'),
            (Join-Path $testRoot 'syp101-production-smoke-contract.Tests.ps1'),
            (Join-Path $testRoot 'gamma.Tests.ps1')
        )
        $isolatedNames = @(
            'standard-validation-runner.Tests.ps1',
            'syp101-production-smoke-contract.Tests.ps1'
        )

        $defaultPlan = @(New-PesterShardPlan -AllTestPaths $allPaths -IsolatedTestFileNames $isolatedNames)
        if ($defaultPlan.Count -ne 5) { throw 'The default plan must create one owned process per discovered test file.' }
        if (@($defaultPlan | Where-Object { @($_.Paths).Count -ne 1 }).Count -ne 0) { throw 'Every default shard must contain exactly one test file.' }
        $defaultPartition = @($defaultPlan | ForEach-Object { @($_.Paths) })
        if ((($defaultPartition | Sort-Object) -join "`n") -cne (($allPaths | Sort-Object) -join "`n")) { throw 'The default shard plan must be an exact partition of the discovered inventory.' }
        if (@($defaultPartition | Group-Object | Where-Object { $_.Count -ne 1 }).Count -ne 0) { throw 'No test file may be duplicated across shards.' }
        if ([string]$defaultPlan[2].Name -notmatch '^bulk-001-alpha$') { throw 'A single-file bulk shard name must identify its deterministic ordinal and public test basename.' }

        $reversedPlan = @(New-PesterShardPlan -AllTestPaths @($allPaths[4], $allPaths[3], $allPaths[2], $allPaths[1], $allPaths[0]) -IsolatedTestFileNames $isolatedNames)
        if ((($reversedPlan | ForEach-Object { "{0}:{1}" -f $_.Name, (@($_.Paths) -join '|') }) -join "`n") -cne
            (($defaultPlan | ForEach-Object { "{0}:{1}" -f $_.Name, (@($_.Paths) -join '|') }) -join "`n")) {
            throw 'Shard identities and path order must be ordinally deterministic regardless of discovery order or host culture.'
        }

        $groupedPlan = @(New-PesterShardPlan -AllTestPaths $allPaths -IsolatedTestFileNames $isolatedNames -BulkShardSize 2)
        if ($groupedPlan.Count -ne 4) { throw 'An explicit group size must retain two isolated shards and two bounded bulk shards.' }
        if (@($groupedPlan[2].Paths).Count -ne 2) { throw 'The first configured bulk shard must contain at most the configured number of paths.' }
        if (@($groupedPlan[3].Paths).Count -ne 1) { throw 'The final configured bulk shard must retain the remainder without padding or omission.' }
        $groupedPartition = @($groupedPlan | ForEach-Object { @($_.Paths) })
        if ((($groupedPartition | Sort-Object) -join "`n") -cne (($allPaths | Sort-Object) -join "`n")) { throw 'A configured shard plan must remain an exact partition.' }
    }
}

Describe 'source conformance projection' {
    BeforeAll {
        $script:SourceProjectionRepositoryRoot = Split-Path -Parent $PSScriptRoot
        $script:SourceProjectionRunnerPath = Join-Path $script:SourceProjectionRepositoryRoot 'scripts/Invoke-StandardValidation.ps1'
        Import-Module (Join-Path $PSHOME 'Modules/Microsoft.PowerShell.Utility/Microsoft.PowerShell.Utility.psd1') -ErrorAction Stop
        $script:SourceProjectionArtifactRoot = Join-Path $TestDrive 'source-projection-artifacts'
        [void](New-Item -ItemType Directory -Path $script:SourceProjectionArtifactRoot -Force)
        . $script:SourceProjectionRunnerPath `
            -CandidateRoot $script:SourceProjectionRepositoryRoot `
            -AdapterPath $script:SourceProjectionRunnerPath `
            -ArtifactsRoot $script:SourceProjectionRepositoryRoot `
            -SourceRepository 'https://example.com/example/skills.git' `
            -SourceRevision ('a' * 40) `
            -BaseRevision ('b' * 40) `
            -EventName 'local' `
            -DefineFunctionsOnly

        function Assert-SourceProjectionEqual {
            param($Actual, $Expected, [string] $Message)
            if ($Actual -ne $Expected) { throw "$Message Expected='$Expected' Actual='$Actual'." }
        }

        function Assert-SourceProjectionFailure {
            param($InputValue, [string] $ExpectedReason)
            try {
                $projection = New-StandardValidationSourceConformanceResult `
                    -Report $InputValue.report `
                    -ExpectedSourceRevision ('a' * 40) `
                    -RepositoryTestEvidence $InputValue.tests `
                    -RepositoryTestDispatches $InputValue.dispatches
            }
            catch {
                throw "Projection threw while testing '$ExpectedReason': $($_.Exception.Message) $($_.ScriptStackTrace)"
            }
            Assert-SourceProjectionEqual $projection.status 'failed' "Projection must reject '$ExpectedReason'."
            if (@($projection.failureReasons) -notcontains $ExpectedReason) { throw "Projection must identify '$ExpectedReason'." }
            if ([bool]$projection.releaseEligible) { throw 'A failed source projection must remain release-ineligible.' }
        }

        function New-SourceProjectionEvent {
            param([string] $StageId, [string] $ToolId, [AllowNull()] $SkillId, [string] $CandidateId)
            $eventId = [guid]::NewGuid().ToString()
            $stdout = 'source projection fixture output'
            $stderr = ''
            $outputPath = Join-Path (Join-Path $script:SourceProjectionArtifactRoot $StageId) "event-$eventId.json"
            [void](New-Item -ItemType Directory -Path (Split-Path -Parent $outputPath) -Force)
            $rawOutput = [ordered]@{
                schemaVersion = 1
                eventId = $eventId
                stageId = $StageId
                toolId = $ToolId
                skillId = $SkillId
                candidateId = $CandidateId
                process = [ordered]@{ exitCode = 0; status = 'passed'; stdout = $stdout; stderr = $stderr; cleanedUp = $true }
                stdout = $stdout
                stderr = $stderr
            }
            [IO.File]::WriteAllText($outputPath, ($rawOutput | ConvertTo-Json -Depth 10), (New-Object Text.UTF8Encoding($false)))
            return [pscustomobject][ordered]@{
                eventId = $eventId
                stageId = $StageId
                toolId = $ToolId
                skillId = $SkillId
                candidateId = $CandidateId
                commandSha256 = 'e' * 64
                exitCode = 0
                status = 'passed'
                outputSha256 = Get-StandardValidationOutputHash -Stdout $stdout -Stderr $stderr
                outputPath = $outputPath
                cleanedUp = $true
            }
        }

        function New-SourceProjectionRepositoryTestRecord {
            param(
                [Parameter(Mandatory = $true)] $SourceEvent,
                [Parameter(Mandatory = $true)][string] $ToolId,
                [Parameter(Mandatory = $true)][array] $Inventory,
                [Parameter(Mandatory = $true)] $TestResult,
                [ValidateSet('general', 'pester')][string] $Kind = 'pester'
            )
            $domainResult = [ordered]@{ status = 'passed'; decision = 'PASS'; result = "fixture:$ToolId" }
            $envelope = [ordered]@{
                schemaVersion = 1
                status = 'passed'
                decision = 'PASS'
                candidateIdentity = [string]$SourceEvent.candidateId
                testInventory = @($Inventory)
                testResult = $TestResult
                domainAdapterResult = $domainResult
            }
            $stdout = $envelope | ConvertTo-Json -Depth 20 -Compress
            $rawOutput = Get-Content -Raw -Encoding UTF8 -LiteralPath $SourceEvent.outputPath | ConvertFrom-Json
            $rawOutput.process.stdout = $stdout
            $rawOutput.stdout = $stdout
            [IO.File]::WriteAllText($SourceEvent.outputPath, ($rawOutput | ConvertTo-Json -Depth 20), (New-Object Text.UTF8Encoding($false)))
            $SourceEvent.outputSha256 = Get-StandardValidationOutputHash -Stdout $stdout -Stderr ''
            return [pscustomobject][ordered]@{
                toolRole = if ($Kind -ceq 'pester') { 'pester' } else { 'domain' }
                toolId = $ToolId
                eventId = [string]$SourceEvent.eventId
                candidateId = [string]$SourceEvent.candidateId
                outputSha256 = [string]$SourceEvent.outputSha256
                testInventory = @($Inventory)
                testResult = $TestResult
                domainAdapterResult = $domainResult
            }
        }

        function New-SourceProjectionInput {
            $sourceRevision = 'a' * 40
            $candidateId = 'b' * 64
            $contentSha256 = 'c' * 64
            $stageIds = @('controlled-acquisition', 'integrity-verification', 'package-validation', 'skillspector-static', 'repository-tests', 'conditional-semantic-scan', 'ai-review', 'human-approval', 'publish-or-install', 'post-install-verification')
            $stages = @()
            for ($index = 0; $index -lt $stageIds.Count; $index++) {
                $status = if ($index -lt 5) { 'passed' } elseif ($index -eq 5) { 'blocked' } else { 'not-applicable' }
                $stages += [pscustomobject][ordered]@{ order = $index + 1; id = $stageIds[$index]; condition = 'fixture'; status = $status; startedAt = '2026-09-25T00:00:00Z'; endedAt = '2026-09-25T00:00:01Z'; reason = $null; events = @() }
            }
            $stages[2].events = @(
                (New-SourceProjectionEvent 'package-validation' 'package-adapter' $null $candidateId),
                (New-SourceProjectionEvent 'package-validation' 'skill-validator' 'alpha' $candidateId),
                (New-SourceProjectionEvent 'package-validation' 'skill-tools' 'alpha' $candidateId),
                (New-SourceProjectionEvent 'package-validation' 'skill-validator' 'beta' $candidateId),
                (New-SourceProjectionEvent 'package-validation' 'skill-tools' 'beta' $candidateId)
            )
            $stages[3].events = @((New-SourceProjectionEvent 'skillspector-static' 'staticAnalyzer' $null $candidateId))
            $generalEvent = New-SourceProjectionEvent 'repository-tests' 'general.dispatch' $null $candidateId
            $pesterWindowsEvent = New-SourceProjectionEvent 'repository-tests' 'windows-pester' $null $candidateId
            $pesterLinuxEvent = New-SourceProjectionEvent 'repository-tests' 'linux.pester' $null $candidateId
            $stages[4].events = @($generalEvent, $pesterWindowsEvent, $pesterLinuxEvent)
            $report = [pscustomobject][ordered]@{
                schemaVersion = 1
                evidence = 'standard-validation-evidence-v1'
                contract = 'standard-validation-contract-v1'
                runId = [guid]::NewGuid().ToString()
                state = 'BLOCKED'
                exitCode = 10
                releaseEligible = $false
                artifacts = [pscustomobject][ordered]@{ root = $script:SourceProjectionArtifactRoot; lockPath = Join-Path $script:SourceProjectionArtifactRoot 'fixture.lock' }
                candidate = [pscustomobject][ordered]@{ sourceRepository = 'https://example.com/example/skills.git'; sourceRevision = $sourceRevision; baseRevision = 'b' * 40; eventName = 'pull_request'; candidateId = $candidateId; contentSha256 = $contentSha256; activeSkills = @('alpha', 'beta') }
                stages = $stages
            }
            $tests = @(
                (New-SourceProjectionRepositoryTestRecord -SourceEvent $generalEvent -ToolId 'general.dispatch' -Inventory @('tests/general.Tests.ps1') -TestResult ([ordered]@{ status = 'passed'; decision = 'PASS' }) -Kind general)
                (New-SourceProjectionRepositoryTestRecord -SourceEvent $pesterWindowsEvent -ToolId 'windows-pester' -Inventory @('tests/windows.alpha.Tests.ps1', 'tests/windows.beta.Tests.ps1') -TestResult ([ordered]@{ status = 'passed'; decision = 'PASS'; total = 3; passed = 2; skipped = 1 }))
                (New-SourceProjectionRepositoryTestRecord -SourceEvent $pesterLinuxEvent -ToolId 'linux.pester' -Inventory @('tests/linux.alpha.Tests.ps1', 'tests/linux.beta.Tests.ps1') -TestResult ([ordered]@{ status = 'passed'; decision = 'PASS'; total = 4; passed = 3; skipped = 1 }))
            )
            $dispatches = @(
                [pscustomobject]@{ id = 'general.dispatch'; kind = 'general' },
                [pscustomobject]@{ id = 'windows-pester'; kind = 'pester' },
                [pscustomobject]@{ id = 'linux.pester'; kind = 'pester' }
            )
            return [pscustomobject][ordered]@{ report = $report; tests = $tests; dispatches = $dispatches }
        }
    }

    # Scenario: The canonical report reaches a blocked Stage 6 after complete source checks.
    # Purpose: Prove the source projection preserves candidate and execution evidence without creating release authority.
    It 'InterT13_projects_candidate_bound_source_conformance_and_rejects_incomplete_evidence' {
        $sourceInput = New-SourceProjectionInput
        $sourceInput.tests = @($sourceInput.tests[2], $sourceInput.tests[0], $sourceInput.tests[1])
        $projection = New-StandardValidationSourceConformanceResult `
            -Report $sourceInput.report `
            -ExpectedSourceRevision ('a' * 40) `
            -RepositoryTestEvidence $sourceInput.tests `
            -RepositoryTestDispatches $sourceInput.dispatches
        if ($projection.status -cne 'passed') {
            throw "Complete source-stage evidence must pass. failureReasons='$(@($projection.failureReasons) -join ',')'."
        }
        Assert-SourceProjectionEqual $projection.status 'passed' 'Complete source-stage evidence must pass.'
        Assert-SourceProjectionEqual $projection.scope 'source-stages-1-5' 'The projection must declare its bounded scope.'
        Assert-SourceProjectionEqual $projection.canonicalValidation.state 'BLOCKED' 'Canonical Stage 6 state must remain visible.'
        Assert-SourceProjectionEqual $projection.canonicalValidation.exitCode 10 'Canonical exit code must remain BLOCKED=10.'
        Assert-SourceProjectionEqual $projection.canonicalValidation.stage6Status 'blocked' 'Stage 6 must remain blocked.'
        Assert-SourceProjectionEqual $projection.pester.eventCount 2 'Both count-bearing dispatches must be represented.'
        Assert-SourceProjectionEqual @($projection.pester.events).Count 2 'The projection must enumerate every count-bearing dispatch.'
        Assert-SourceProjectionEqual $projection.pester.events[0].toolId 'windows-pester' 'The first custom adapter ID must remain bound in Stage 5 order.'
        Assert-SourceProjectionEqual $projection.pester.events[1].toolId 'linux.pester' 'The second custom adapter ID must remain bound in Stage 5 order.'
        Assert-SourceProjectionEqual $projection.pester.total 7 'Pester totals must aggregate all count-bearing dispatches.'
        Assert-SourceProjectionEqual $projection.pester.passed 5 'Pester passed counts must aggregate all count-bearing dispatches.'
        Assert-SourceProjectionEqual $projection.pester.skipped 2 'Pester skipped counts must aggregate all count-bearing dispatches.'
        Assert-SourceProjectionEqual $projection.pester.testInventoryCount 4 'The Pester inventory count must aggregate count-bearing dispatches.'
        $case = New-SourceProjectionInput; $case.report.state = 'PASS'; $case.report.exitCode = 0
        Assert-SourceProjectionFailure $case 'canonical-terminal-state-invalid'
        if ([bool]$projection.releaseEligible -or [bool]$sourceInput.report.releaseEligible) { throw 'Source-only conformance must not authorize release.' }
        Assert-SourceProjectionEqual $sourceInput.report.state 'BLOCKED' 'Projection must not mutate canonical state.'
        Assert-SourceProjectionEqual $sourceInput.report.exitCode 10 'Projection must not mutate canonical exit code.'

        $case = New-SourceProjectionInput; $case.report.candidate.candidateId = ('B' + ('b' * 63))
        Assert-SourceProjectionFailure $case 'candidate-id-invalid'
        $case = New-SourceProjectionInput; $case.report = $null
        Assert-SourceProjectionFailure $case 'report-missing'
        $case = New-SourceProjectionInput; $case.report.stages = @($case.report.stages | Select-Object -Skip 1)
        Assert-SourceProjectionFailure $case 'canonical-stage-count-invalid'
        $case = New-SourceProjectionInput; $case.report.stages[3].status = 'failed'
        Assert-SourceProjectionFailure $case 'source-stage-4-not-passed'
        $case = New-SourceProjectionInput; $case.report.stages[4].status = 'failed'
        Assert-SourceProjectionFailure $case 'source-stage-5-not-passed'
        $case = New-SourceProjectionInput; $case.report.stages[2].events = @()
        Assert-SourceProjectionFailure $case 'package-validation-events-missing'
        $case = New-SourceProjectionInput; $case.report.stages[4].events[1].candidateId = 'f' * 64
        Assert-SourceProjectionFailure $case 'repository-tests-event-invalid'
        $case = New-SourceProjectionInput; $case.report.stages[4].events[1].cleanedUp = $false
        Assert-SourceProjectionFailure $case 'repository-tests-event-output-invalid'
        $case = New-SourceProjectionInput; [void]$case.report.stages[4].events[1].PSObject.Properties.Remove('cleanedUp')
        Assert-SourceProjectionFailure $case 'repository-tests-event-output-invalid'
        $case = New-SourceProjectionInput; [void]$case.report.stages[4].events[1].PSObject.Properties.Remove('outputPath')
        Assert-SourceProjectionFailure $case 'repository-tests-event-output-invalid'
        $case = New-SourceProjectionInput; $case.report.stages[4].events[1].outputPath = Join-Path $script:SourceProjectionArtifactRoot 'missing-event.json'
        Assert-SourceProjectionFailure $case 'repository-tests-event-output-invalid'
        $case = New-SourceProjectionInput; $case.report.stages[4].events[1].outputPath = Join-Path ([IO.Path]::GetTempPath()) 'outside-source-event.json'
        Assert-SourceProjectionFailure $case 'repository-tests-event-output-invalid'
        $case = New-SourceProjectionInput
        $rawOutput = Get-Content -Raw -Encoding UTF8 -LiteralPath $case.report.stages[4].events[1].outputPath | ConvertFrom-Json
        $rawOutput.stdout = 'tampered source event output'
        [IO.File]::WriteAllText($case.report.stages[4].events[1].outputPath, ($rawOutput | ConvertTo-Json -Depth 10), (New-Object Text.UTF8Encoding($false)))
        Assert-SourceProjectionFailure $case 'repository-tests-event-output-invalid'
        $case = New-SourceProjectionInput; $case.report.stages[5].status = 'not-applicable'
        Assert-SourceProjectionFailure $case 'canonical-terminal-state-invalid'
        $case = New-SourceProjectionInput; $case.report.exitCode = [uint64]::MaxValue
        Assert-SourceProjectionFailure $case 'canonical-terminal-state-invalid'
        $case = New-SourceProjectionInput; $case.report.schemaVersion = [uint64]::MaxValue
        Assert-SourceProjectionFailure $case 'report-envelope-invalid'
        $case = New-SourceProjectionInput; $case.report.stages[0].order = [uint64]::MaxValue
        Assert-SourceProjectionFailure $case 'source-stage-1-identity-invalid'
        $case = New-SourceProjectionInput; $case.report.candidate.sourceRevision = 'f' * 40
        Assert-SourceProjectionFailure $case 'candidate-revision-mismatch'
        $case = New-SourceProjectionInput; $case.tests = @()
        Assert-SourceProjectionFailure $case 'pester-evidence-missing-or-ambiguous'
        # Scenario: A general dispatch reports counts while an actual Pester dispatch reports none.
        # Purpose: A different dispatch must not conceal an unexecuted Pester suite.
        $case = New-SourceProjectionInput
        $case.tests[0] = New-SourceProjectionRepositoryTestRecord -SourceEvent $case.report.stages[4].events[0] -ToolId 'general.dispatch' -Inventory @('tests/general.Tests.ps1') -TestResult ([ordered]@{ status = 'passed'; decision = 'PASS'; total = 1; passed = 1; skipped = 0 }) -Kind general
        $case.tests[1] = New-SourceProjectionRepositoryTestRecord -SourceEvent $case.report.stages[4].events[1] -ToolId 'windows-pester' -Inventory @('tests/windows.alpha.Tests.ps1', 'tests/windows.beta.Tests.ps1') -TestResult ([ordered]@{ status = 'passed'; decision = 'PASS' })
        Assert-SourceProjectionFailure $case 'pester-execution-counts-invalid'
        $case = New-SourceProjectionInput
        $case.tests[1] = New-SourceProjectionRepositoryTestRecord -SourceEvent $case.report.stages[4].events[1] -ToolId 'windows-pester' -Inventory @('tests/windows.alpha.Tests.ps1', 'tests/windows.beta.Tests.ps1') -TestResult ([ordered]@{ status = 'passed'; decision = 'PASS' })
        Assert-SourceProjectionFailure $case 'pester-execution-counts-invalid'
        $case = New-SourceProjectionInput; $case.dispatches[1].kind = 'unknown'
        Assert-SourceProjectionFailure $case 'repository-test-dispatch-kind-invalid'
        $case = New-SourceProjectionInput; $case.dispatches[1].kind = 'general'
        Assert-SourceProjectionFailure $case 'repository-test-role-or-id-invalid'
        $case = New-SourceProjectionInput; $case.tests[1].testResult.total = 0; $case.tests[1].testResult.passed = 0; $case.tests[1].testResult.skipped = 0
        Assert-SourceProjectionFailure $case 'pester-execution-counts-invalid'
        $case = New-SourceProjectionInput; $case.tests[1].testResult.total = [uint64]::MaxValue
        Assert-SourceProjectionFailure $case 'pester-execution-counts-invalid'
        $case = New-SourceProjectionInput; $case.tests[1].testResult.total = 3; $case.tests[1].testResult.passed = 0; $case.tests[1].testResult.skipped = 3
        Assert-SourceProjectionFailure $case 'pester-execution-counts-invalid'
        $case = New-SourceProjectionInput; $case.tests[1].testResult.Remove('passed')
        Assert-SourceProjectionFailure $case 'pester-execution-counts-invalid'
        $case = New-SourceProjectionInput; $case.tests[1].testResult.total = 4
        Assert-SourceProjectionFailure $case 'pester-execution-counts-invalid'
        $case = New-SourceProjectionInput
        foreach ($recordIndex in @(1, 2)) {
            $case.tests[$recordIndex].testResult.total = [int]::MaxValue
            $case.tests[$recordIndex].testResult.passed = [int]::MaxValue
            $case.tests[$recordIndex].testResult.skipped = 0
        }
        Assert-SourceProjectionFailure $case 'pester-aggregate-counts-out-of-range'
        $case = New-SourceProjectionInput; $case.tests[1].testInventory = @()
        Assert-SourceProjectionFailure $case 'pester-test-inventory-or-raw-event-invalid'
        $case = New-SourceProjectionInput; $case.tests[1].outputSha256 = 'f' * 64
        Assert-SourceProjectionFailure $case 'pester-event-binding-invalid'
        $case = New-SourceProjectionInput; $case.tests[1].toolRole = 'untrusted-role'
        Assert-SourceProjectionFailure $case 'repository-test-role-or-id-invalid'
        $case = New-SourceProjectionInput; $case.report.releaseEligible = $true
        Assert-SourceProjectionFailure $case 'canonical-terminal-state-invalid'

        $earlyFailedReportPath = Join-Path $script:SourceProjectionArtifactRoot ('early-failed-' + [guid]::NewGuid().ToString('N') + '.json')
        $earlyFailedEvidence = New-StandardValidationCandidateEvidence `
            -RunId ([guid]::NewGuid()) `
            -State 'FAILED' `
            -ExitCode 20 `
            -ReleaseEligible $false `
            -Candidate $null `
            -Adapter $null `
            -Authority $null `
            -Stages (New-StandardValidationStages) `
            -FailureState 'FAILED' `
            -FailureMessage 'Synthetic early failure before candidate evidence was available.' `
            -ArtifactRoot $script:SourceProjectionArtifactRoot `
            -LockPath 'fixture.lock' `
            -DevelopmentHarness $true `
            -LaunchBinding $null
        $earlyFailedSource = New-StandardValidationSourceConformanceResult `
            -Report $earlyFailedEvidence `
            -ExpectedSourceRevision ('a' * 40) `
            -RepositoryTestEvidence @()
        $earlyFailedEvidence | Add-Member -NotePropertyName sourceConformance -NotePropertyValue $earlyFailedSource -Force
        [void](Write-StandardValidationJsonCreate -Path $earlyFailedReportPath -Value $earlyFailedEvidence -Context 'early failed finalization fixture')
        $persistedEarlyFailedEvidence = Get-StandardValidationJson -Path $earlyFailedReportPath -Context 'early failed finalization fixture'
        Assert-SourceProjectionEqual $persistedEarlyFailedEvidence.state 'FAILED' 'Source projection must not prevent canonical FAILED report writing when candidate evidence is unavailable.'
        Assert-SourceProjectionEqual $persistedEarlyFailedEvidence.exitCode 20 'An early FAILED report must retain its canonical exit code.'
        Assert-SourceProjectionEqual $persistedEarlyFailedEvidence.sourceConformance.status 'failed' 'Missing candidate evidence must fail only the source projection.'
        Assert-SourceProjectionEqual $persistedEarlyFailedEvidence.sourceConformance.releaseEligible $false 'Early FAILED output must remain release-ineligible.'
    }

    # Scenario: SkillSpector cannot execute on one measured non-Windows host, or a caller tries to broaden that exception.
    # Purpose: Preserve the complete evidence shape without claiming PASS/coverage/release, and block continuation until the runner can independently prove native incompatibility.
    It 'InterT14_accepts_only_complete_non_Windows_SkillSpector_platform_unavailability_evidence' {
        $policy = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:SourceProjectionRepositoryRoot 'docs/standards/validation-security-gate.json') | ConvertFrom-Json
        $platformPolicy = @($policy.stages | Where-Object { [string]$_.id -ceq 'skillspector-static' })[0].platformUnavailableException
        $rawEvidence = [pscustomobject][ordered]@{
            platform = 'linux'
            runtimeIdentity = 'PowerShell 7 test runtime'
            toolIdentity = 'SkillSpector test identity'
            attemptedCommand = 'skillspector scan fixture-skill'
            rawResult = 'runtime rejected the installed SkillSpector entry point'
            failureKind = 'runtime-unsupported'
            incompatibilityReason = 'The measured runtime cannot execute this tool build on Linux.'
        }
        $accepted = ConvertTo-StandardValidationSkillSpectorPlatformUnavailableEvidence -Evidence $rawEvidence -Policy $platformPolicy -HostPlatform linux
        if ([bool]$accepted.scannerPassed -or [bool]$accepted.coverageComplete -or [bool]$accepted.scannerExecuted -or [bool]$accepted.releaseEligible) {
            throw 'Accepted platform-unavailable evidence must remain explicitly unexecuted, uncovered, unpassed, and release-ineligible.'
        }
        $toolEnvelope = [pscustomobject][ordered]@{
            schemaVersion = 1
            status = 'platform-unavailable'
            decision = 'PLATFORM_UNAVAILABLE'
            candidateIdentity = 'c' * 64
            platformUnavailableEvidence = $rawEvidence
        }
        $toolError = $null
        try { $null = Assert-StandardValidationToolEnvelope `
            -Stdout ($toolEnvelope | ConvertTo-Json -Depth 10 -Compress) `
            -ProcessResult ([pscustomobject]@{ status = 'passed'; exitCode = 0 }) `
            -CandidateId ('c' * 64) `
            -Context 'SkillSpector fixture' `
            -AllowPlatformUnavailable `
            -PlatformUnavailablePolicy $platformPolicy `
            -HostPlatform linux } catch { $toolError = $_.Exception.Message }
        if ($toolError -cnotmatch '^BLOCKED\|.*runner-observed') { throw 'A structurally complete child claim must remain blocked without runner-observed native execution evidence.' }
        foreach ($field in @('attemptedCommand', 'rawResult', 'toolIdentity', 'runtimeIdentity')) {
            $forged = $rawEvidence | ConvertTo-Json | ConvertFrom-Json
            $forged.$field = 'forged value unrelated to dispatch'
            $bindingError = $null
            try { Assert-StandardValidationSkillSpectorPlatformUnavailableEvidence -Evidence $forged -Policy $platformPolicy -HostPlatform linux | Out-Null }
            catch { $bindingError = $_.Exception.Message }
            if ($bindingError -cnotmatch '^BLOCKED\|') { throw "Unbound $field must BLOCK." }
        }
        Assert-StandardValidationSkillSpectorRawEnvelopeBinding -Envelope $toolEnvelope -ExpectedStatus 'platform-unavailable' -Evidence $accepted -Policy $platformPolicy -HostPlatform linux
        foreach ($mutation in @('passed', 'different-evidence')) {
            $rawEnvelope = $toolEnvelope | ConvertTo-Json -Depth 10 | ConvertFrom-Json
            if ($mutation -eq 'passed') { $rawEnvelope.status = 'passed'; $rawEnvelope.decision = 'PASS' }
            else { $rawEnvelope.platformUnavailableEvidence.rawResult = 'different raw evidence' }
            $bindingError = $null
            try { Assert-StandardValidationSkillSpectorRawEnvelopeBinding -Envelope $rawEnvelope -ExpectedStatus 'platform-unavailable' -Evidence $accepted -Policy $platformPolicy -HostPlatform linux }
            catch { $bindingError = $_.Exception.Message }
            if ($bindingError -cnotmatch '^FAILED\|') { throw "Raw envelope $mutation must fail report binding." }
        }

        $sourceInput = New-SourceProjectionInput
        $sourceInput.report.stages[3].status = 'platform-unavailable'
        $sourceInput.report.stages[3].events[0].status = 'platform-unavailable'
        $sourceInput.report.stages[3] | Add-Member -NotePropertyName platformUnavailableEvidence -NotePropertyValue $accepted -Force
        $projection = New-StandardValidationSourceConformanceResult `
            -Report $sourceInput.report `
            -ExpectedSourceRevision ('a' * 40) `
            -RepositoryTestEvidence $sourceInput.tests `
            -RepositoryTestDispatches $sourceInput.dispatches `
            -Policy $policy `
            -HostPlatform linux
        Assert-SourceProjectionEqual $projection.status 'failed' 'Unproven child evidence must not permit source conformance to continue.'
        Assert-SourceProjectionEqual $projection.checkedStages[3].status 'platform-unavailable' 'Stage 4 must remain platform-unavailable rather than passed.'
        Assert-SourceProjectionEqual $projection.scannerCoverageComplete $false 'The source projection must not claim complete scanner coverage.'
        if ($projection.failureReasons -notcontains 'source-stage-4-platform-unavailable-evidence-invalid') { throw 'Projection must reject an exception without runner observations.' }
        foreach ($mutation in @('passed', 'different-evidence')) {
            $eventRecord = $sourceInput.report.stages[3].events[0]
            $raw = Get-Content -Raw -Encoding UTF8 $eventRecord.outputPath | ConvertFrom-Json
            $rawEnvelope = $toolEnvelope | ConvertTo-Json -Depth 10 | ConvertFrom-Json
            if ($mutation -eq 'passed') { $rawEnvelope.status = 'passed'; $rawEnvelope.decision = 'PASS' }
            else { $rawEnvelope.platformUnavailableEvidence.rawResult = 'different raw evidence' }
            $raw.stdout = $rawEnvelope | ConvertTo-Json -Depth 10 -Compress
            $raw.process.stdout = $raw.stdout
            $eventRecord.outputSha256 = Get-StandardValidationOutputHash -Stdout $raw.stdout -Stderr $raw.stderr
            [IO.File]::WriteAllText($eventRecord.outputPath, ($raw | ConvertTo-Json -Depth 20), (New-Object Text.UTF8Encoding($false)))
            $mismatch = New-StandardValidationSourceConformanceResult -Report $sourceInput.report -ExpectedSourceRevision ('a' * 40) -RepositoryTestEvidence $sourceInput.tests -RepositoryTestDispatches $sourceInput.dispatches -Policy $policy -HostPlatform linux
            Assert-SourceProjectionEqual $mismatch.status 'failed' 'Raw/report mismatch must fail source projection.'
            if ($mismatch.failureReasons -notcontains 'skillspector-static-raw-envelope-mismatch') { throw 'Projection must identify the raw envelope mismatch.' }
        }
        Assert-SourceProjectionEqual $projection.releaseEligible $false 'A platform exception must not authorize release.'
        $releaseError = $null
        try { [void](Assert-StandardValidationCanonicalLifecycleStages -Stages $sourceInput.report.stages -Context 'platform-unavailable release fixture') }
        catch { $releaseError = [string]$_.Exception.Message }
        if ($releaseError -cnotmatch '^BLOCKED\|') { throw 'A platform-unavailable stage must remain ineligible for lifecycle release.' }

        foreach ($rejected in @(
            [pscustomobject]@{ Name = 'Windows host'; Host = 'windows'; Evidence = $rawEvidence },
            [pscustomobject]@{ Name = 'missing raw result'; Host = 'linux'; Evidence = ($rawEvidence | ConvertTo-Json -Depth 5 | ConvertFrom-Json) },
            [pscustomobject]@{ Name = 'timeout'; Host = 'linux'; Evidence = ($rawEvidence | ConvertTo-Json -Depth 5 | ConvertFrom-Json) }
        )) {
            if ($rejected.Name -ceq 'missing raw result') { [void]$rejected.Evidence.PSObject.Properties.Remove('rawResult') }
            if ($rejected.Name -ceq 'timeout') { $rejected.Evidence.failureKind = 'timeout' }
            $errorMessage = $null
            try { [void](Assert-StandardValidationSkillSpectorPlatformUnavailableEvidence -Evidence $rejected.Evidence -Policy $platformPolicy -HostPlatform $rejected.Host) }
            catch { $errorMessage = [string]$_.Exception.Message }
            if ($errorMessage -cnotmatch '^BLOCKED\|') { throw "$($rejected.Name) must BLOCK the SkillSpector platform exception." }
        }
    }
}




Describe 'S1B3 ordinary default adapter version' {
    # Scenario: The public CLI receives a v1 adapter without legacy mode switches.
    # Purpose: Capture the ordinary entry's actual exit and prove version rejection precedes legacy gates.
    It 'rejects_v1_adapter_before_supervisor_gate' {
        $testRoot = Join-Path ([IO.Path]::GetTempPath()) ('standard-validation-v1-default-' + [guid]::NewGuid().ToString('N'))
        $candidate = Join-Path $testRoot 'candidate'
        $artifacts = Join-Path $testRoot 'artifacts'
        $adapter = Join-Path $testRoot 'adapter.json'
        [void](New-Item -ItemType Directory -Path $candidate -Force)
        [void](New-Item -ItemType Directory -Path $artifacts -Force)
        [IO.File]::WriteAllText($adapter, '{"schemaVersion":1}', (New-Object Text.UTF8Encoding($false)))
        $repoRoot = Split-Path -Parent $PSScriptRoot
        $runnerPath = Join-Path $repoRoot 'scripts/Invoke-StandardValidation.ps1'
        $runtime = if ($PSVersionTable.PSEdition -eq 'Desktop') { Join-Path $PSHOME 'powershell.exe' } else { Join-Path $PSHOME $(if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) { 'pwsh.exe' } else { 'pwsh' }) }
        $scriptText = @"
`$ErrorActionPreference = 'Stop'
& '$runnerPath' -CandidateRoot '$candidate' -AdapterPath '$adapter' -ArtifactsRoot '$artifacts' -OutputPath '$artifacts/evidence.json' -SourceRepository 'https://example.com/example/skills.git' -SourceRevision ('a' * 40) -BaseRevision ('b' * 40) -EventName local -TrustedToolRoot '$PSHOME'
if (`$null -eq `$LASTEXITCODE) { exit 0 }
exit ([int]`$LASTEXITCODE)
"@
        $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($scriptText))
        $startInfo = New-Object Diagnostics.ProcessStartInfo
        $startInfo.FileName = $runtime
        $startInfo.Arguments = "-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand $encoded"
        $startInfo.UseShellExecute = $false
        $startInfo.CreateNoWindow = $true
        $startInfo.WindowStyle = [Diagnostics.ProcessWindowStyle]::Hidden
        $startInfo.RedirectStandardOutput = $true
        $startInfo.RedirectStandardError = $true
        $process = New-Object Diagnostics.Process
        $process.StartInfo = $startInfo
        $started = $false
        try {
            if (-not $process.Start()) { throw 'Ordinary v1 CLI fixture process did not start.' }
            $started = $true
            $processId = [int]$process.Id
            $stdoutTask = $process.StandardOutput.ReadToEndAsync()
            $stderrTask = $process.StandardError.ReadToEndAsync()
            if (-not $process.WaitForExit(30000)) {
                try { $process.Kill() } catch { }
                [void]$process.WaitForExit(10000)
                throw "Ordinary v1 CLI fixture timed out; pid=$processId; cleaned=$($process.HasExited)."
            }
            $stdout = [string]$stdoutTask.GetAwaiter().GetResult()
            $stderr = [string]$stderrTask.GetAwaiter().GetResult()
            $output = $stdout + "`n" + $stderr
            if ([int]$process.ExitCode -ne 30) { throw "Ordinary v1 CLI expected exit 30, got $($process.ExitCode). Output: $output" }
            if ($output -notmatch '(?i)core.*v2|v1.*ordinary') { throw "Ordinary v1 CLI did not report the core-v2 version mismatch. Output: $output" }
            if ($output -match 'SupervisorLaunchBindingPath') { throw "Ordinary v1 CLI reached the retired supervisor gate before reporting version mismatch. Output: $output" }
        }
        finally {
            if ($started) {
                try { if (-not $process.HasExited) { $process.Kill() } } catch { }
                try { [void]$process.WaitForExit(10000) } catch { }
            }
            $process.Dispose()
            $resolvedTestRoot = [IO.Path]::GetFullPath($testRoot)
            $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
            if ($resolvedTestRoot.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase) -and
                (Test-Path -LiteralPath $resolvedTestRoot -PathType Container)) {
                Remove-Item -LiteralPath $resolvedTestRoot -Recurse -Force
            }
        }
    }
}

Describe 'S1B3 ordinary v2 retained refusal boundaries' {
    BeforeAll {
        $script:CoreBoundaryRunnerPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/Invoke-StandardValidation.ps1'
        $script:CoreBoundaryRepositoryRoot = Split-Path -Parent $PSScriptRoot
        $authoritySafeDirectory = 'safe.directory=' + $script:CoreBoundaryRepositoryRoot
        $authorityRevisionOutput = & git -c $authoritySafeDirectory -C $script:CoreBoundaryRepositoryRoot rev-parse HEAD
        if ($LASTEXITCODE -ne 0) { throw 'Could not resolve the authority fixture revision.' }
        $script:CoreBoundaryAuthorityRevision = ([string]$authorityRevisionOutput).Trim()
        $script:CoreBoundaryPowerShellPath = if (Test-Path -LiteralPath (Join-Path $PSHOME $(if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) { 'pwsh.exe' } else { 'pwsh' })) -PathType Leaf) {
            Join-Path $PSHOME $(if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) { 'pwsh.exe' } else { 'pwsh' })
        }
        else { Join-Path $PSHOME 'powershell.exe' }

        function Assert-True {
            param([bool] $Condition, [string] $Message)
            if (-not $Condition) { throw $Message }
        }

        function Assert-False {
            param([bool] $Condition, [string] $Message)
            if ($Condition) { throw $Message }
        }

        function Assert-Match {
            param([string] $Actual, [string] $Pattern, [string] $Message)
            if ($Actual -notmatch $Pattern) { throw "$Message Pattern='$Pattern'." }
        }

        function Assert-Equal {
            param($Actual, $Expected, [string] $Message)
            if ($Actual -ne $Expected) { throw "$Message Expected='$Expected' Actual='$Actual'." }
        }

        function Write-CoreBoundaryUtf8 {
            param([string] $Path, [string] $Text)
            $parent = Split-Path -Parent $Path
            [void](New-Item -ItemType Directory -Path $parent -Force)
            [IO.File]::WriteAllText($Path, $Text, (New-Object Text.UTF8Encoding($false)))
        }

        function Quote-CoreBoundaryArgument {
            param([AllowEmptyString()][string] $Value)
            $builder = New-Object Text.StringBuilder
            [void]$builder.Append('"')
            $backslashCount = 0
            foreach ($character in $Value.ToCharArray()) {
                if ([char]$character -eq [char]92) { $backslashCount++; continue }
                if ([char]$character -eq [char]34) {
                    [void]$builder.Append(([char]92), (2 * $backslashCount + 1))
                    [void]$builder.Append([char]34)
                    $backslashCount = 0
                    continue
                }
                if ($backslashCount -gt 0) { [void]$builder.Append(([char]92), $backslashCount) }
                [void]$builder.Append([char]$character)
                $backslashCount = 0
            }
            if ($backslashCount -gt 0) { [void]$builder.Append(([char]92), (2 * $backslashCount)) }
            [void]$builder.Append('"')
            return $builder.ToString()
        }

        function Invoke-CoreBoundaryGit {
            param([string] $Path, [string[]] $GitArguments)
            $output = & git -c core.autocrlf=false -C $Path @GitArguments 2>&1
            if ($LASTEXITCODE -ne 0) { throw "Core boundary fixture git failed: $($GitArguments -join ' ')`n$($output -join "`n")" }
            return (@($output | ForEach-Object { [string]$_ }) -join "`n")
        }

        function New-CoreBoundaryFixture {
            param(
                [string] $Root,
                [ValidateSet('pass', 'failed-child', 'timeout', 'source-mutate', 'zero-pester', 'slow-pester', 'slow-general')]
                [string] $Behavior = 'pass',
                [ValidateSet('general', 'pester')]
                [string] $Kind = 'general'
            )
            if ($IsMacOS -and $Root.StartsWith('/var/')) { $Root = '/private' + $Root }
            [void](New-Item -ItemType Directory -Path $Root -Force)
            $candidate = Join-Path $Root 'candidate'
            $skills = Join-Path $candidate 'skills/alpha'
            $checks = Join-Path $candidate 'checks'
            [void](New-Item -ItemType Directory -Path $skills -Force)
            [void](New-Item -ItemType Directory -Path $checks -Force)
            Write-CoreBoundaryUtf8 -Path (Join-Path $candidate '.gitignore') -Text "fixture-private.txt`n"
            $skillPath = Join-Path $skills 'SKILL.md'
            Write-CoreBoundaryUtf8 -Path $skillPath -Text "---`nname: alpha`ndescription: harmless core boundary fixture`n---`n`n# Alpha`n"
            $checkBody = switch ($Behavior) {
                'failed-child' { "Write-Output 'fixture child failure'; exit 7`n"; break }
                'timeout' { "Start-Sleep -Seconds 15`n"; break }
                'source-mutate' {
                    $quotedSkillPath = "'" + $skillPath.Replace("'", "''") + "'"
                    "Add-Content -LiteralPath $quotedSkillPath -Value '# mutated by trusted fixture child'`nWrite-Output 'fixture source mutation'`n"
                    break
                }
                'zero-pester' { "`$zeroReport = [ordered]@{schemaVersion=1;report='standard-core-pester-result-v1';total=0;passed=0;failed=0;skipped=0} | ConvertTo-Json -Compress`nWrite-Output `$zeroReport`n"; break }
                'slow-pester' { "Start-Sleep -Seconds 5`n`$oneReport = [ordered]@{schemaVersion=1;report='standard-core-pester-result-v1';total=1;passed=1;failed=0;skipped=0} | ConvertTo-Json -Compress`nWrite-Output `$oneReport`n"; break }
                'slow-general' { "Start-Sleep -Seconds 2`nWrite-Output 'fixture check passed'`n"; break }
                default { "Write-Output 'fixture check passed'`n" }
            }
            Write-CoreBoundaryUtf8 -Path (Join-Path $checks 'run.ps1') -Text $checkBody
            [void](Invoke-CoreBoundaryGit -Path $candidate -GitArguments @('init', '--quiet'))
            [void](Invoke-CoreBoundaryGit -Path $candidate -GitArguments @('config', 'user.name', 'SYP-226 Core Fixture'))
            [void](Invoke-CoreBoundaryGit -Path $candidate -GitArguments @('config', 'user.email', 'syp226-core-fixture@example.invalid'))
            [void](Invoke-CoreBoundaryGit -Path $candidate -GitArguments @('add', '--all'))
            [void](Invoke-CoreBoundaryGit -Path $candidate -GitArguments @('commit', '--quiet', '-m', 'trusted core boundary fixture'))
            [void](Invoke-CoreBoundaryGit -Path $candidate -GitArguments @('remote', 'add', 'origin', 'https://example.com/example/skills.git'))
            $sourceRevisionOutput = Invoke-CoreBoundaryGit -Path $candidate -GitArguments @('rev-parse', 'HEAD')
            $sourceRevision = ([string]$sourceRevisionOutput).Trim()
            Write-CoreBoundaryUtf8 -Path (Join-Path $candidate 'fixture-private.txt') -Text 'fixture private content must not enter the core snapshot'

            $trustedToolsRoot = Join-Path $Root 'trusted-tools'
            [void](New-Item -ItemType Directory -Path $trustedToolsRoot -Force)
            $executable = $script:CoreBoundaryPowerShellPath
            $fixtureTrustedToolRoot = $PSHOME
            if ([IO.Path]::GetFileName($executable) -ieq 'powershell.exe') {
                # The Windows system host is hard-linked; copy it into the fixture trust root so path validation tests a regular file.
                $executable = Join-Path $trustedToolsRoot 'powershell.exe'
                [IO.File]::Copy($script:CoreBoundaryPowerShellPath, $executable)
                $fixtureTrustedToolRoot = $trustedToolsRoot
            }
            $toolSha = (Get-FileHash -Algorithm SHA256 -LiteralPath $executable).Hash.ToLowerInvariant()
            $adapterValue = [ordered]@{
                schemaVersion = 2
                adapter = 'standard-core-adapter-v2'
                skillsRoot = 'skills'
                activeSkills = @('alpha')
                checks = @([ordered]@{
                    id = 'fixture-check'
                    kind = $Kind
                    executable = $executable
                    executableSha256 = $toolSha
                    arguments = @('-NoLogo', '-NoProfile', '-File', 'checks/run.ps1')
                })
            }
            $adapterPath = Join-Path $Root 'adapter.json'
            Write-CoreBoundaryUtf8 -Path $adapterPath -Text ($adapterValue | ConvertTo-Json -Depth 20)
            return [pscustomobject]@{
                Root = $Root; Candidate = $candidate; SkillPath = $skillPath; Adapter = $adapterPath
                AdapterValue = $adapterValue; SourceRevision = $sourceRevision; Artifacts = Join-Path $Root 'artifacts'
                Executable = $executable; TrustedToolRoot = $fixtureTrustedToolRoot
            }
        }

        function Invoke-CoreBoundaryCli {
            param(
                $Fixture,
                [string] $CaseName,
                [string] $SourceRevision,
                [string] $AuthorityRevision,
                [int] $TimeoutSeconds = 30,
                [switch] $PreexistingOutput,
                [switch] $PreexistingLock,
                [switch] $ObserveLiveStderr
            )
            $artifactRoot = Join-Path $Fixture.Root ($CaseName + '-artifacts')
            [void](New-Item -ItemType Directory -Path $artifactRoot -Force)
            $outputPath = Join-Path $artifactRoot 'evidence.json'
            $lockPath = Join-Path $artifactRoot '.standard-core-validation.lock'
            $lockSentinel = 'preserve-existing-core-lock-sentinel'
            if ($PreexistingOutput) { [IO.File]::WriteAllText($outputPath, 'preserve-existing-output', (New-Object Text.UTF8Encoding($false))) }
            if ($PreexistingLock) { [IO.File]::WriteAllText($lockPath, $lockSentinel, (New-Object Text.UTF8Encoding($false))) }
            $sourceValue = if ([string]::IsNullOrWhiteSpace($SourceRevision)) { $Fixture.SourceRevision } else { $SourceRevision }
            $authorityValue = if ([string]::IsNullOrWhiteSpace($AuthorityRevision)) { $script:CoreBoundaryAuthorityRevision } else { $AuthorityRevision }
            $startInfo = New-Object Diagnostics.ProcessStartInfo
            $startInfo.FileName = $Fixture.Executable
            if ([IO.Path]::GetFileName($Fixture.Executable) -ieq 'powershell.exe') {
                # Exclude pwsh-only module directories inherited from the host so Windows PowerShell resolves its own built-in Utility module.
                $windowsPowerShellModulePaths = @($env:PSModulePath -split [IO.Path]::PathSeparator | Where-Object {
                    $_ -like '*\WindowsPowerShell\Modules' -or $_ -like '*\WindowsPowerShell\v1.0\Modules'
                })
                if ($windowsPowerShellModulePaths.Count -eq 0) { throw 'No Windows PowerShell module paths are available to the fixture child.' }
                $startInfo.EnvironmentVariables['PSModulePath'] = $windowsPowerShellModulePaths -join [IO.Path]::PathSeparator
            }
            $argumentList = @(
                '-NoLogo', '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $script:CoreBoundaryRunnerPath,
                '-CandidateRoot', $Fixture.Candidate, '-AdapterPath', $Fixture.Adapter,
                '-ArtifactsRoot', $artifactRoot, '-OutputPath', $outputPath,
                '-SourceRepository', 'https://example.com/example/skills.git',
                '-SourceRevision', $sourceValue, '-BaseRevision', $Fixture.SourceRevision,
                '-EventName', 'local', '-AuthorityRevision', $authorityValue,
                '-TimeoutSeconds', [string]$TimeoutSeconds, '-TrustedToolRoot', $Fixture.TrustedToolRoot
            )
            $startInfo.Arguments = (@($argumentList | ForEach-Object { Quote-CoreBoundaryArgument -Value ([string]$_) }) -join ' ')
            $startInfo.UseShellExecute = $false
            $startInfo.CreateNoWindow = $true
            $startInfo.WindowStyle = [Diagnostics.ProcessWindowStyle]::Hidden
            $startInfo.RedirectStandardOutput = $true
            $startInfo.RedirectStandardError = $true
            $process = New-Object Diagnostics.Process
            $process.StartInfo = $startInfo
            $started = $false
            try {
                if (-not $process.Start()) { throw "Core boundary CLI '$CaseName' did not start." }
                $started = $true
                $processId = [int]$process.Id
                $stdoutTask = $process.StandardOutput.ReadToEndAsync()
                $firstStderrLine = $null
                $liveStderrBeforeExit = $false
                if ($ObserveLiveStderr) {
                    $firstStderrTask = $process.StandardError.ReadLineAsync()
                    $firstCompleted = [Threading.Tasks.Task]::WhenAny($firstStderrTask, [Threading.Tasks.Task]::Delay(20000)).GetAwaiter().GetResult()
                    if ($firstCompleted -ne $firstStderrTask) { throw "Core boundary CLI '$CaseName' emitted no live stderr within 20 seconds." }
                    $firstStderrLine = $firstStderrTask.GetAwaiter().GetResult()
                    $liveStderrBeforeExit = -not $process.HasExited
                }
                $stderrTask = $process.StandardError.ReadToEndAsync()
                if (-not $process.WaitForExit(60000)) {
                    try { $process.Kill() } catch { }
                    [void]$process.WaitForExit(10000)
                    throw "Core boundary CLI '$CaseName' timed out; pid=$processId; exited=$($process.HasExited)."
                }
                $stdout = [string]$stdoutTask.GetAwaiter().GetResult()
                $stderr = if ($null -eq $firstStderrLine) { [string]$stderrTask.GetAwaiter().GetResult() } else {
                    [string]$firstStderrLine + [Environment]::NewLine + [string]$stderrTask.GetAwaiter().GetResult()
                }
                $evidence = $null
                if (-not [string]::IsNullOrWhiteSpace($stdout)) {
                    try { $evidence = $stdout | ConvertFrom-Json -ErrorAction Stop } catch { }
                }
                $outputAfter = if (Test-Path -LiteralPath $outputPath -PathType Leaf) { [IO.File]::ReadAllText($outputPath) } else { $null }
                $lockAfter = if (Test-Path -LiteralPath $lockPath -PathType Leaf) { [IO.File]::ReadAllText($lockPath) } else { $null }
                $sha256 = [Security.Cryptography.SHA256]::Create()
                try {
                    $stdoutSha256 = ([BitConverter]::ToString($sha256.ComputeHash([Text.Encoding]::UTF8.GetBytes($stdout))) -replace '-', '').ToLowerInvariant()
                    $stderrSha256 = ([BitConverter]::ToString($sha256.ComputeHash([Text.Encoding]::UTF8.GetBytes($stderr))) -replace '-', '').ToLowerInvariant()
                }
                finally { $sha256.Dispose() }
                return [pscustomobject]@{
                    ProcessId = $processId; ExitCode = [int]$process.ExitCode; Stdout = $stdout; Stderr = $stderr
                    LiveStderrBeforeExit = $liveStderrBeforeExit
                    Evidence = $evidence; OutputPath = $outputPath; OutputAfter = $outputAfter; LockPath = $lockPath
                    LockSentinel = $lockSentinel; LockAfter = $lockAfter
                    StdoutSha256 = $stdoutSha256
                    StderrSha256 = $stderrSha256
                }
            }
            finally {
                if ($started) { try { if (-not $process.HasExited) { $process.Kill() } } catch { }; try { [void]$process.WaitForExit(10000) } catch { } }
                $process.Dispose()
            }
        }
    }

    # Scenario: Core checks cross the tracked snapshot and owned process boundary with both valid and invalid inputs.
    # Purpose: Preserve the retained refusal paths, true exits and cleanup while the Core runner changes.
    # InterT10: Preserve the exact test title used by the authority workflow contract.
    It 'keeps tracked identity, safe paths, private exclusion, child failure, timeout, source mutation and output reservation fail-closed' {
        $root = Join-Path $TestDrive ('s1b3-core-boundaries-' + [guid]::NewGuid().ToString('N'))
        [void](New-Item -ItemType Directory -Path $root -Force)
        try {
            $wrongCandidate = New-CoreBoundaryFixture -Root (Join-Path $root 'wrong-candidate')
            $candidateMismatch = Invoke-CoreBoundaryCli -Fixture $wrongCandidate -CaseName 'candidate-mismatch' -SourceRevision ('0' * 40)
            Assert-Equal $candidateMismatch.ExitCode 10 "A mismatched full candidate revision must return BLOCKED=10. stdout=$($candidateMismatch.Stdout) stderr=$($candidateMismatch.Stderr)"
            Assert-Equal $candidateMismatch.Evidence.state 'BLOCKED' 'A mismatched full candidate revision must not pass.'
            Assert-Equal @($candidateMismatch.Evidence.checks).Count 0 'A candidate revision mismatch must be rejected before child dispatch.'

            $wrongAuthority = New-CoreBoundaryFixture -Root (Join-Path $root 'wrong-authority')
            $authorityMismatch = Invoke-CoreBoundaryCli -Fixture $wrongAuthority -CaseName 'authority-mismatch' -AuthorityRevision ('0' * 40)
            Assert-Equal $authorityMismatch.ExitCode 10 'A mismatched full authority revision must return BLOCKED=10.'
            Assert-Equal $authorityMismatch.Evidence.state 'BLOCKED' 'A mismatched full authority revision must not pass.'
            Assert-Equal @($authorityMismatch.Evidence.checks).Count 0 'An authority revision mismatch must be rejected before child dispatch.'

            $unsafeFixture = New-CoreBoundaryFixture -Root (Join-Path $root 'unsafe-skills-root')
            $unsafeAdapter = $unsafeFixture.AdapterValue
            $unsafeAdapter.skillsRoot = '../outside'
            Write-CoreBoundaryUtf8 -Path $unsafeFixture.Adapter -Text ($unsafeAdapter | ConvertTo-Json -Depth 20)
            $unsafePath = Invoke-CoreBoundaryCli -Fixture $unsafeFixture -CaseName 'unsafe-skills-root'
            Assert-Equal $unsafePath.ExitCode 30 'An unsafe adapter-relative Skills root must return INVALID=30.'
            Assert-Equal $unsafePath.Evidence.state 'INVALID' 'An unsafe adapter-relative Skills root must not pass.'
            Assert-Equal @($unsafePath.Evidence.checks).Count 0 'An unsafe Skills root must be rejected before child dispatch.'

            $privateFixture = New-CoreBoundaryFixture -Root (Join-Path $root 'private-exclusion')
            $privateRun = Invoke-CoreBoundaryCli -Fixture $privateFixture -CaseName 'private-exclusion'
            Assert-Equal $privateRun.ExitCode 0 'A clean tracked fixture with an ignored private file must pass its declared check.'
            Assert-Equal $privateRun.Evidence.state 'PASS' 'The ignored private file must not block the tracked-source core.'
            Assert-False (@($privateRun.Evidence.candidate.inventory | Where-Object { $_.path -eq 'fixture-private.txt' }).Count -gt 0) 'Ignored private files must never enter candidate inventory.'
            Assert-False (Test-Path -LiteralPath (Join-Path $privateRun.Evidence.artifacts.snapshotRoot 'fixture-private.txt')) 'Ignored private files must never enter the core snapshot.'
            Assert-False (Test-Path -LiteralPath (Join-Path $privateRun.Evidence.artifacts.snapshotRoot '.git')) 'The core snapshot must not contain Git metadata.'
            Assert-Equal $privateRun.LockAfter $null 'A successfully owned lock must be removed after final evidence publication.'

            $preexistingLockFixture = New-CoreBoundaryFixture -Root (Join-Path $root 'preexisting-lock')
            $preexistingLock = Invoke-CoreBoundaryCli -Fixture $preexistingLockFixture -CaseName 'preexisting-lock' -PreexistingLock
            Assert-Equal $preexistingLock.ExitCode 10 'A pre-existing artifact lock must return BLOCKED=10.'
            Assert-Equal $preexistingLock.Evidence.state 'BLOCKED' 'A pre-existing artifact lock must not pass.'
            Assert-Equal $preexistingLock.LockAfter $preexistingLock.LockSentinel 'A run that failed CreateNew must preserve the pre-existing lock sentinel.'
            Assert-Equal @($preexistingLock.Evidence.checks).Count 0 'A pre-existing lock must block before child dispatch.'

            $failedFixture = New-CoreBoundaryFixture -Root (Join-Path $root 'failed-child') -Behavior 'failed-child'
            $failedChild = Invoke-CoreBoundaryCli -Fixture $failedFixture -CaseName 'failed-child'
            Assert-Equal $failedChild.ExitCode 20 'A nonzero check process must return FAILED=20.'
            Assert-Equal $failedChild.Evidence.state 'FAILED' 'A nonzero check process must not pass.'
            Assert-Equal $failedChild.Evidence.checks[0].exitCode 7 'Failure evidence must retain the actual child exit code.'
            Assert-Equal $failedChild.Evidence.checks[0].cleanedUp $true 'A failed child must be cleaned before failure evidence is finalized.'
            Assert-Match $failedChild.Evidence.checks[0].stdoutSha256 '^[a-f0-9]{64}$' 'Failure evidence must bind raw stdout bytes.'
            Assert-Match $failedChild.Evidence.checks[0].stderrSha256 '^[a-f0-9]{64}$' 'Failure evidence must bind raw stderr bytes.'
            Assert-Equal $failedChild.LockAfter $null 'A failed check must remove the owned lock after final evidence publication.'

            $timeoutFixture = New-CoreBoundaryFixture -Root (Join-Path $root 'timeout-child') -Behavior 'timeout'
            $timeoutRun = Invoke-CoreBoundaryCli -Fixture $timeoutFixture -CaseName 'timeout-child' -TimeoutSeconds 1
            Assert-Equal $timeoutRun.ExitCode 20 'A timed-out check must return FAILED=20.'
            Assert-Equal $timeoutRun.Evidence.state 'FAILED' 'A timed-out check must not pass.'
            Assert-Equal $timeoutRun.Evidence.checks[0].status 'timeout' 'Timeout evidence must retain the timeout status.'
            Assert-Equal $timeoutRun.Evidence.checks[0].cleanedUp $true 'Timeout cannot be PASS unless owned cleanup is verified.'
            Assert-Match $timeoutRun.Evidence.checks[0].stderrSha256 '^[a-f0-9]{64}$' 'Timeout evidence must bind raw stderr bytes.'
            $timedOutChild = Get-Process -Id ([int]$timeoutRun.Evidence.checks[0].processId) -ErrorAction SilentlyContinue
            Assert-True ($null -eq $timedOutChild) 'A timed-out owned child PID must be absent after the CLI returns.'

            $mutationFixture = New-CoreBoundaryFixture -Root (Join-Path $root 'source-mutation') -Behavior 'source-mutate'
            $mutationRun = Invoke-CoreBoundaryCli -Fixture $mutationFixture -CaseName 'source-mutation'
            Assert-False ($mutationRun.ExitCode -eq 0) 'A check that mutates tracked source during execution must not PASS.'
            Assert-False ($mutationRun.Evidence.state -eq 'PASS') 'A check that mutates tracked source during execution must not produce PASS evidence.'
            Assert-False ([bool]$mutationRun.Evidence.releaseEligible) 'Mutated-source evidence must remain release-ineligible.'

            $existingFixture = New-CoreBoundaryFixture -Root (Join-Path $root 'existing-output')
            $existingOutput = Invoke-CoreBoundaryCli -Fixture $existingFixture -CaseName 'existing-output' -PreexistingOutput
            Assert-False ($existingOutput.ExitCode -eq 0) 'A pre-existing output reservation must fail closed.'
            Assert-Equal $existingOutput.OutputAfter 'preserve-existing-output' 'A pre-existing create-only result must never be overwritten.'

            $zeroFixture = New-CoreBoundaryFixture -Root (Join-Path $root 'zero-pester') -Behavior 'zero-pester' -Kind 'pester'
            $zeroRun = Invoke-CoreBoundaryCli -Fixture $zeroFixture -CaseName 'zero-pester'
            Assert-Equal $zeroRun.ExitCode 20 'A Pester check reporting zero tests must return FAILED=20.'
            Assert-Equal $zeroRun.Evidence.checks[0].exitCode 0 'Zero-test rejection must preserve the child process exit code.'
            Assert-Equal $zeroRun.Evidence.checks[0].status 'failed' 'A zero-test report must fail the typed Pester check.'
        }
        finally {
            if (Test-Path -LiteralPath $root -PathType Container) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    # Scenario: The ordinary Core dispatcher executes a validated Pester check and then a general check.
    # Purpose: Verify only Pester emits trusted outer stderr while the child is still running, and both typed checks retain normal evidence.
    It 'InterT20_streams_supervisor_progress_only_for_core_pester_checks' {
        $root = Join-Path $TestDrive ('s1b3-core-progress-' + [guid]::NewGuid().ToString('N'))
        [void](New-Item -ItemType Directory -Path $root -Force)
        try {
            $pesterFixture = New-CoreBoundaryFixture -Root (Join-Path $root 'pester') -Behavior 'slow-pester' -Kind 'pester'
            $pesterRun = Invoke-CoreBoundaryCli -Fixture $pesterFixture -CaseName 'live-pester' -ObserveLiveStderr
            Assert-True $pesterRun.LiveStderrBeforeExit "The Core Pester supervisor heartbeat must arrive before the check exits. exit=$($pesterRun.ExitCode) stdout=$($pesterRun.Stdout) stderr=$($pesterRun.Stderr)"
            Assert-Match $pesterRun.Stderr '^Core Pester supervisor utc=.+ elapsedSeconds=\d+ remainingSeconds=\d+ state=running' 'The trusted Core Pester dispatcher must opt into fixed live progress.'
            Assert-Equal $pesterRun.ExitCode 0 'The valid typed Pester check must pass.'
            Assert-Equal $pesterRun.Evidence.state 'PASS' 'A valid Core Pester check must retain PASS evidence.'
            Assert-Equal $pesterRun.Evidence.checks[0].testCounts.total 1 'The Core parser must retain the one executed case.'
            Assert-Equal $pesterRun.Evidence.checks[0].cleanedUp $true 'The Core Pester child must be cleaned.'

            $generalFixture = New-CoreBoundaryFixture -Root (Join-Path $root 'general') -Behavior 'slow-general' -Kind 'general'
            $generalRun = Invoke-CoreBoundaryCli -Fixture $generalFixture -CaseName 'quiet-general'
            Assert-False ($generalRun.Stderr -match 'Core Pester supervisor') 'A general Core check must not emit the Pester heartbeat.'
            Assert-Equal $generalRun.ExitCode 0 'The valid general check must pass.'
            Assert-Equal $generalRun.Evidence.state 'PASS' 'A valid general Core check must retain PASS evidence.'
            Assert-Equal $generalRun.Evidence.checks[0].cleanedUp $true 'The Core general child must be cleaned.'
        }
        finally {
            if (Test-Path -LiteralPath $root -PathType Container) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }
}

Describe 'Revoked production validation trust anchors' {
    BeforeAll {
        $script:RevokedAnchorRepositoryRoot = Split-Path -Parent $PSScriptRoot
        $script:RevokedAnchorRunnerPath = Join-Path $script:RevokedAnchorRepositoryRoot 'scripts/Invoke-StandardValidation.ps1'
        $script:RevokedAnchorFixedRoot = Join-Path $script:RevokedAnchorRepositoryRoot 'docs/standards/trust-anchors'
        . $script:RevokedAnchorRunnerPath `
            -CandidateRoot $TestDrive `
            -AdapterPath 'unused' `
            -ArtifactsRoot $TestDrive `
            -SourceRepository 'https://example.test/example/revoked-anchor.git' `
            -SourceRevision ('a' * 40) `
            -BaseRevision ('b' * 40) `
            -DefineFunctionsOnly

        function New-RevokedAnchorPublicFixture {
            param([Parameter(Mandatory = $true)][string] $Root)

            [void][IO.Directory]::CreateDirectory($Root)
            foreach ($fileName in @('trusted-supervisor-public-key.xml', 'human-approval-public-key.xml')) {
                $rsa = [Security.Cryptography.RSA]::Create(2048)
                try {
                    [IO.File]::WriteAllText(
                        (Join-Path $Root $fileName),
                        $rsa.ToXmlString($false),
                        [Text.UTF8Encoding]::new($false))
                }
                finally { $rsa.Dispose() }
            }
        }
    }

    # Scenario: Either historical authority key is requested from the immutable production trust-anchor root.
    # Purpose: A revoked key must stop both path resolution and evidence collection before signature verification.
    It 'UnitT10_blocks_each_revoked_production_trust_anchor_<KeyId>' -TestCases @(
        @{ KeyId = 'supervisor' },
        @{ KeyId = 'humanApproval' }
    ) {
        param($KeyId)

        $expected = "BLOCKED|trust anchor revoked: $KeyId"
        $pathError = $null
        try { [void](Get-StandardValidationTrustAnchorPath -KeyId $KeyId -TrustAnchorRoot $script:RevokedAnchorFixedRoot) }
        catch { $pathError = $_.Exception.Message }
        $pathError | Should Be $expected

        $evidenceError = $null
        try { [void](Get-StandardValidationTrustAnchorEvidence -KeyId $KeyId) }
        catch { $evidenceError = $_.Exception.Message }
        $evidenceError | Should Be $expected
    }

    # Scenario: The existing development harness supplies public-only fixture keys under its caller-owned TrustedToolRoot.
    # Purpose: Preserve non-release contract regression without turning production revocation into a fixture bypass.
    It 'UnitT20_preserves_the_existing_development_harness_fixture_root' {
        $fixtureRoot = Join-Path $TestDrive 'development-fixture-trust-anchors'
        New-RevokedAnchorPublicFixture -Root $fixtureRoot

        $anchors = Get-StandardValidationTrustAnchorEvidence -TrustAnchorRoot $fixtureRoot
        $anchors.Count | Should Be 2
        (@($anchors.id) -join ',') | Should Be 'supervisor,humanApproval'
        foreach ($anchor in $anchors) {
            $anchor.path | Should Match '^(trusted-supervisor|human-approval)-public-key\.xml$'
            $anchor.sha256 | Should Match '^[a-f0-9]{64}$'
        }

        $contract = Assert-StandardValidationContractFiles `
            -RepositoryRoot $script:RevokedAnchorRepositoryRoot `
            -DevelopmentHarness $true `
            -TrustAnchorRoot $fixtureRoot
        @($contract.authority.trustAnchors).Count | Should Be 2
    }

    # Scenario: A production CompleteLifecycle caller places test public keys under TrustedToolRoot and advertises an environment-selected key root.
    # Purpose: Prove production remains bound to the revoked immutable authority keys and blocks before parsing the adapter or verifying a signature.
    It 'InterT30_blocks_CompleteLifecycle_preflight_despite_caller_test_keys' {
        $root = Join-Path $TestDrive 'production-test-key-rejection'
        $candidate = Join-Path $root 'candidate'
        $trusted = Join-Path $root 'trusted'
        $artifacts = Join-Path $root 'artifacts'
        $adapter = Join-Path $root 'adapter.json'
        [void][IO.Directory]::CreateDirectory($candidate)
        New-RevokedAnchorPublicFixture -Root $trusted
        [IO.File]::WriteAllText($adapter, '{}', [Text.UTF8Encoding]::new($false))
        $previousRoot = [Environment]::GetEnvironmentVariable('STANDARD_VALIDATION_TRUST_ANCHOR_ROOT')
        try {
            [Environment]::SetEnvironmentVariable('STANDARD_VALIDATION_TRUST_ANCHOR_ROOT', $trusted)
            $evidence = Invoke-StandardValidationRun `
                -CandidateRoot $candidate `
                -AdapterPath $adapter `
                -ArtifactsRoot $artifacts `
                -SourceRepository 'https://example.test/example/revoked-anchor.git' `
                -SourceRevision ('a' * 40) `
                -BaseRevision ('b' * 40) `
                -EventName local `
                -TrustedToolRoot $trusted `
                -CompleteLifecycle $true
        }
        finally {
            [Environment]::SetEnvironmentVariable('STANDARD_VALIDATION_TRUST_ANCHOR_ROOT', $previousRoot)
        }

        $evidence.state | Should Be 'BLOCKED'
        $evidence.exitCode | Should Be 10
        $evidence.failure.message | Should Be 'trust anchor revoked: supervisor'
        [bool]$evidence.releaseEligible | Should Be $false
        (Test-Path -LiteralPath $artifacts) | Should Be $false
        (Get-Content -Raw -Encoding UTF8 $script:RevokedAnchorRunnerPath) | Should Not Match 'STANDARD_VALIDATION_TRUST_ANCHOR_ROOT|AllowRevokedTrustAnchor|SkipTrustAnchorRevocation'
    }

    # Scenario: A production CompleteLifecycle call supplies a schema-valid Core v2 adapter while the fixed authority trust anchors are revoked.
    # Purpose: Revocation must block before v2 mode selection and before any artifact directory is created.
    It 'InterT35_blocks_CompleteLifecycle_before_valid_v2_adapter_dispatch' {
        $root = Join-Path $TestDrive 'production-v2-revocation-preflight'
        $candidate = Join-Path $root 'candidate'
        $artifacts = Join-Path $root 'artifacts'
        $adapter = Join-Path $root 'adapter.json'
        [void][IO.Directory]::CreateDirectory($candidate)
        $runnerSha256 = (Get-FileHash -LiteralPath $script:RevokedAnchorRunnerPath -Algorithm SHA256).Hash.ToLowerInvariant()
        $adapterValue = [ordered]@{
            schemaVersion = 2
            adapter = 'standard-core-adapter-v2'
            skillsRoot = 'skills'
            activeSkills = @('fixture-skill')
            checks = @([ordered]@{
                id = 'fixture-check'
                kind = 'general'
                executable = $script:RevokedAnchorRunnerPath
                executableSha256 = $runnerSha256
                arguments = @()
            })
        }
        [IO.File]::WriteAllText($adapter,($adapterValue | ConvertTo-Json -Depth 10),[Text.UTF8Encoding]::new($false))

        $evidence = Invoke-StandardValidationRun `
            -CandidateRoot $candidate `
            -AdapterPath $adapter `
            -ArtifactsRoot $artifacts `
            -SourceRepository 'https://example.test/example/revoked-anchor.git' `
            -SourceRevision ('a' * 40) `
            -BaseRevision ('b' * 40) `
            -EventName local `
            -CompleteLifecycle $true

        $evidence.state | Should Be 'BLOCKED'
        $evidence.exitCode | Should Be 10
        $evidence.failure.message | Should Be 'trust anchor revoked: supervisor'
        [bool]$evidence.releaseEligible | Should Be $false
        (Test-Path -LiteralPath $artifacts) | Should Be $false
    }
}

Describe 'SYP536 package-adapter finding release gate' -Tag 'SYP536' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'Initialize-SourceGateFixture.ps1')
    }

    # Scenario: the package-adapter envelope returns one high-severity Unicode finding.
    # Purpose: keep the existing runner severity policy release-blocking for the new central check.
    It 'InterT10_fails_release_when_package_adapter_returns_a_high_finding' {
        $report=New-SourceGateFixture
        Set-SourceGateEnvelope $report 0 {
            param($envelope)
            $envelope.findings=@([pscustomobject][ordered]@{
                severity='high';fingerprint=('a'*64);ruleId='unicode-hidden-character'
                message='Hidden or control character U+200B (zero-width) at line 1, column 1.'
                path='SKILL.md';skillId='example'
            })
        }

        {Invoke-SourceGateFixture $report}|Should -Throw 'FAILED|source report findings contains a high finding.'
    }
}
