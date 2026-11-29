$script:WindowsCoreRepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
. (Join-Path $script:WindowsCoreRepositoryRoot 'scripts/Get-WindowsCorePlan.ps1') -DefineFunctionsOnly
. (Join-Path $script:WindowsCoreRepositoryRoot 'scripts/Assert-WindowsCoreAggregate.ps1') -DefineFunctionsOnly
$runnerTokens = $null
$runnerParseErrors = $null
$runnerAst = [Management.Automation.Language.Parser]::ParseFile(
    (Join-Path $script:WindowsCoreRepositoryRoot 'scripts/Invoke-PesterShardProcess.ps1'),
    [ref]$runnerTokens,
    [ref]$runnerParseErrors)
if (@($runnerParseErrors).Count -ne 0) { throw 'Invoke-PesterShardProcess.ps1 must parse before its shard planner can be tested.' }
$runnerShardPlanFunctions = @($runnerAst.FindAll({
    param($node)
    $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq 'New-PesterShardPlan'
}, $true))
if ($runnerShardPlanFunctions.Count -ne 1) { throw 'Invoke-PesterShardProcess.ps1 must define New-PesterShardPlan exactly once.' }
. ([scriptblock]::Create($runnerShardPlanFunctions[0].Extent.Text))

function Set-WindowsCoreTestText {
    param([string] $Path,[string] $Value)
    [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path)) | Out-Null
    [IO.File]::WriteAllText($Path, $Value, [Text.UTF8Encoding]::new($false))
}

function Test-WindowsPlatformGuard {
    param([Management.Automation.Language.IfStatementAst] $IfStatement)
    $conditionText = ($IfStatement.Clauses | ForEach-Object { $_.Item1.Extent.Text }) -join "`n"
    return $conditionText -match '(?i)(OSPlatform\]::Windows|\$(?:(?:global|script|local|private):)?(?:\w*IsWindows|HasWindowsPowerShell\w*)\b|Windows_NT|Win32NT)'
}

function Get-NonWindowsDiscoverableItCount {
    param([Management.Automation.Language.Ast] $Ast)
    $count = 0
    $itCommands = @($Ast.FindAll({
        param($node)
        $node -is [Management.Automation.Language.CommandAst] -and $node.GetCommandName() -ceq 'It'
    }, $true))
    foreach ($itCommand in $itCommands) {
        $hasWindowsGuard = $false
        $parent = $itCommand.Parent
        while ($null -ne $parent) {
            if ($parent -is [Management.Automation.Language.IfStatementAst] -and (Test-WindowsPlatformGuard $parent)) {
                $hasWindowsGuard = $true
                break
            }
            $parent = $parent.Parent
        }
        if (-not $hasWindowsGuard) { $count++ }
    }
    return $count
}

function Assert-PesterFilesHaveNonWindowsDiscovery {
    param(
        [string] $Root,
        [string[]] $Allowlist = @()
    )
    $rootPath = (Resolve-Path -LiteralPath $Root).Path
    $testsRoot = Join-Path $rootPath 'tests'
    $allowlistSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($entry in $Allowlist) {
        $normalizedEntry = ([string]$entry).Replace('\','/')
        if (-not $allowlistSet.Add($normalizedEntry)) {
            throw "Non-Windows discovery allowlist contains a duplicate entry: $normalizedEntry"
        }
    }

    $results = @(
        foreach ($file in Get-ChildItem -LiteralPath $testsRoot -Filter '*.Tests.ps1' -File -Recurse) {
            $tokens = $null
            $parseErrors = $null
            $ast = [Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$parseErrors)
            if (@($parseErrors).Count -ne 0) {
                throw "Pester file must parse before non-Windows discovery can be checked: $($file.FullName)"
            }
            [pscustomobject]@{
                Path = [IO.Path]::GetRelativePath($rootPath, $file.FullName).Replace('\','/')
                DiscoverableItCount = Get-NonWindowsDiscoverableItCount $ast
            }
        }
    )

    foreach ($entry in $allowlistSet) {
        $match = @($results | Where-Object { $_.Path -ceq $entry })
        if ($match.Count -eq 0) { throw "Non-Windows discovery allowlist entry does not exist: $entry" }
        if ($match[0].DiscoverableItCount -gt 0) { throw "Non-Windows discovery allowlist entry no longer needs an exception: $entry" }
    }
    $uncovered = @($results | Where-Object { $_.DiscoverableItCount -le 0 -and -not $allowlistSet.Contains($_.Path) })
    if ($uncovered.Count -gt 0) {
        throw "Pester file lacks an It outside Windows platform guards: $($uncovered.Path -join ', ')"
    }
    return $results
}

function Get-InstallFailpointMatrixContract {
    param([string] $Root)

    $testName = 'InterT77_recovers_the_install_journal_failpoint_matrix_to_an_idempotent_complete_state'
    $records = [Collections.Generic.List[object]]::new()
    foreach ($part in 1..3) {
        $path = Join-Path $Root "tests/install-ai-instructions-bootstrap.part$part.Tests.ps1"
        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$parseErrors)
        if (@($parseErrors).Count -ne 0) { throw "Install part $part must parse before its failpoint matrix can be checked." }
        $matchingTests = @($ast.FindAll({
            param($node)
            if ($node -isnot [Management.Automation.Language.CommandAst] -or $node.GetCommandName() -cne 'It') { return $false }
            $names = @($node.CommandElements | Where-Object { $_ -is [Management.Automation.Language.StringConstantExpressionAst] })
            return @($names | Where-Object Value -CEQ $testName).Count -eq 1
        }, $true))
        if ($matchingTests.Count -ne 1) { throw "Install part $part must contain InterT77 exactly once." }

        $itCommand = $matchingTests[0]
        $hasWindowsGuard = $false
        $parent = $itCommand.Parent
        while ($null -ne $parent) {
            if ($parent -is [Management.Automation.Language.IfStatementAst] -and (Test-WindowsPlatformGuard $parent)) {
                $hasWindowsGuard = $true
                break
            }
            $parent = $parent.Parent
        }
        if (-not $hasWindowsGuard) { throw "Install part $part InterT77 must remain inside a Windows platform guard." }

        $testCasesParameter = @($itCommand.CommandElements | Where-Object {
            $_ -is [Management.Automation.Language.CommandParameterAst] -and $_.ParameterName -ceq 'TestCases'
        })
        if ($testCasesParameter.Count -ne 1) { throw "Install part $part InterT77 must declare TestCases exactly once." }
        $parameterIndex = [Array]::IndexOf([object[]]$itCommand.CommandElements, $testCasesParameter[0])
        if ($parameterIndex -lt 0 -or $parameterIndex + 1 -ge $itCommand.CommandElements.Count) {
            throw "Install part $part InterT77 TestCases payload is missing."
        }
        $testCasesAst = $itCommand.CommandElements[$parameterIndex + 1]
        if ($testCasesAst -isnot [Management.Automation.Language.ArrayExpressionAst]) {
            throw "Install part $part InterT77 TestCases payload must be an array expression."
        }
        $body = @($itCommand.CommandElements | Where-Object { $_ -is [Management.Automation.Language.ScriptBlockExpressionAst] })
        if ($body.Count -ne 1) { throw "Install part $part InterT77 must contain exactly one body." }

        foreach ($testCase in @($testCasesAst.FindAll({ param($node) $node -is [Management.Automation.Language.HashtableAst] }, $true))) {
            $expectedKeys = @('Failpoint','PreCrash','Fresh','ExpectedRecovery','ExpectedPhase','ExpectedFinal')
            $actualKeys = [string[]]@($testCase.KeyValuePairs | ForEach-Object { [string]$_.Item1.Value })
            if (($actualKeys -join '|') -cne ($expectedKeys -join '|')) {
                throw "Install part $part InterT77 TestCase keys differ from the reviewed identity fields."
            }
            $values = [ordered]@{}
            foreach ($pair in $testCase.KeyValuePairs) { $values[[string]$pair.Item1.Value] = [string]$pair.Item2.Extent.Text }
            $identity = ($expectedKeys | ForEach-Object { "$_=$($values[$_])" }) -join '|'
            $records.Add([pscustomobject]@{
                Part = $part
                Identity = $identity
                Body = [string]$body[0].Extent.Text
            })
        }
    }
    return $records.ToArray()
}

function Assert-InstallFailpointMatrixContract {
    param(
        [string] $Root,
        [string[]] $ExpectedCases
    )

    $records = @(Get-InstallFailpointMatrixContract -Root $Root)
    $actualCases = [string[]]@($records | ForEach-Object Identity)
    if (@($actualCases | Select-Object -Unique).Count -ne $actualCases.Count) {
        throw 'InterT77 TestCase identities must be unique across all install parts.'
    }
    $actualSorted = [string[]]@($actualCases)
    $expectedSorted = [string[]]@($ExpectedCases)
    [Array]::Sort($actualSorted, [StringComparer]::Ordinal)
    [Array]::Sort($expectedSorted, [StringComparer]::Ordinal)
    if (($actualSorted -join "`n") -cne ($expectedSorted -join "`n")) {
        throw 'InterT77 TestCase identities differ from the exact reviewed matrix.'
    }
    if (@($records.Body | Select-Object -Unique).Count -ne 1) {
        throw 'InterT77 bodies must remain byte-for-byte identical across install parts.'
    }
    return $records
}

function Get-ExpectedInstallFailpointMatrixCases {
    @(
        "Failpoint='after-recovery-before-install'|PreCrash=`$null|Fresh=`$true|ExpectedRecovery='no-transaction'|ExpectedPhase=`$null|ExpectedFinal='original'",
        "Failpoint='after-journal-prepared'|PreCrash=`$null|Fresh=`$false|ExpectedRecovery='roll-back'|ExpectedPhase='prepared'|ExpectedFinal='original'",
        "Failpoint='after-journal-stage-flush'|PreCrash=`$null|Fresh=`$false|ExpectedRecovery='purge-orphan'|ExpectedPhase=`$null|ExpectedFinal='original'",
        "Failpoint='after-journal-publish-before-parent-flush'|PreCrash=`$null|Fresh=`$false|ExpectedRecovery='roll-back'|ExpectedPhase='prepared'|ExpectedFinal='original'",
        "Failpoint='before-operation-1'|PreCrash=`$null|Fresh=`$false|ExpectedRecovery='roll-back'|ExpectedPhase='applying'|ExpectedFinal='original'",
        "Failpoint='before-operation-5'|PreCrash=`$null|Fresh=`$false|ExpectedRecovery='roll-back'|ExpectedPhase='applying'|ExpectedFinal='original'",
        "Failpoint='before-operation-6'|PreCrash=`$null|Fresh=`$false|ExpectedRecovery='roll-back'|ExpectedPhase='applying'|ExpectedFinal='original'",
        "Failpoint='after-original-to-backup-5'|PreCrash=`$null|Fresh=`$false|ExpectedRecovery='roll-back'|ExpectedPhase='applying'|ExpectedFinal='original'",
        "Failpoint='after-operation-1-before-journal'|PreCrash=`$null|Fresh=`$false|ExpectedRecovery='roll-back'|ExpectedPhase='applying'|ExpectedFinal='original'",
        "Failpoint='after-operation-5-before-journal'|PreCrash=`$null|Fresh=`$false|ExpectedRecovery='roll-back'|ExpectedPhase='applying'|ExpectedFinal='original'",
        "Failpoint='after-operation-6-before-journal'|PreCrash=`$null|Fresh=`$false|ExpectedRecovery='roll-back'|ExpectedPhase='applying'|ExpectedFinal='original'",
        "Failpoint='after-operation-1'|PreCrash=`$null|Fresh=`$false|ExpectedRecovery='roll-back'|ExpectedPhase='applying'|ExpectedFinal='original'",
        "Failpoint='after-operation-5'|PreCrash=`$null|Fresh=`$false|ExpectedRecovery='roll-back'|ExpectedPhase='applying'|ExpectedFinal='original'",
        "Failpoint='after-operation-6'|PreCrash=`$null|Fresh=`$false|ExpectedRecovery='roll-back'|ExpectedPhase='applying'|ExpectedFinal='original'",
        "Failpoint='after-committed-before-cleanup'|PreCrash=`$null|Fresh=`$false|ExpectedRecovery='none'|ExpectedPhase='committed'|ExpectedFinal='applied'",
        "Failpoint='before-cleanup-op-01-bootstrap.backup'|PreCrash=`$null|Fresh=`$false|ExpectedRecovery='none'|ExpectedPhase='committed'|ExpectedFinal='applied'",
        "Failpoint='after-cleanup-op-01-bootstrap.backup'|PreCrash=`$null|Fresh=`$false|ExpectedRecovery='none'|ExpectedPhase='committed'|ExpectedFinal='applied'",
        "Failpoint='before-cleanup-op-05-runtime.backup'|PreCrash=`$null|Fresh=`$false|ExpectedRecovery='none'|ExpectedPhase='committed'|ExpectedFinal='applied'",
        "Failpoint='during-cleanup-op-05-runtime.backup'|PreCrash=`$null|Fresh=`$false|ExpectedRecovery='none'|ExpectedPhase='committed'|ExpectedFinal='applied'",
        "Failpoint='after-cleanup-op-05-runtime.backup'|PreCrash=`$null|Fresh=`$false|ExpectedRecovery='none'|ExpectedPhase='committed'|ExpectedFinal='applied'",
        "Failpoint='after-rollback-operation-1'|PreCrash='after-operation-1-before-journal'|Fresh=`$false|ExpectedRecovery='roll-back'|ExpectedPhase='rolling-back'|ExpectedFinal='original'",
        "Failpoint='after-rollback-operation-5'|PreCrash='after-operation-5-before-journal'|Fresh=`$false|ExpectedRecovery='roll-back'|ExpectedPhase='rolling-back'|ExpectedFinal='original'",
        "Failpoint='after-rollback-operation-6'|PreCrash='after-operation-6-before-journal'|Fresh=`$false|ExpectedRecovery='roll-back'|ExpectedPhase='rolling-back'|ExpectedFinal='original'",
        "Failpoint='after-operation-1-before-journal'|PreCrash=`$null|Fresh=`$true|ExpectedRecovery='roll-back'|ExpectedPhase='applying'|ExpectedFinal='original'",
        "Failpoint='after-operation-5-before-journal'|PreCrash=`$null|Fresh=`$true|ExpectedRecovery='roll-back'|ExpectedPhase='applying'|ExpectedFinal='original'"
    )
}

function New-WindowsCoreFullPlanFixture {
    param([string] $Root)
    [IO.Directory]::CreateDirectory((Join-Path $Root 'scripts')) | Out-Null
    [IO.Directory]::CreateDirectory((Join-Path $Root 'tests')) | Out-Null
    [IO.Directory]::CreateDirectory((Join-Path $Root 'docs/standards')) | Out-Null
    $authority = @(
        'internal-source-continuation.Tests.ps1',
        'skill-repository-standard.Tests.ps1',
        'skill-repository-workflows.Tests.ps1',
        'standard-authority-entry-preflight.Tests.ps1',
        'standard-entry-point-binding.Tests.ps1',
        'standard-core-pester-adapter.Tests.ps1'
    )
    $authorityBody = @'
function Get-AuthorityTestPaths {
    param([string] $Root)
    @(
        'internal-source-continuation.Tests.ps1',
        'skill-repository-standard.Tests.ps1',
        'skill-repository-workflows.Tests.ps1',
        'standard-authority-entry-preflight.Tests.ps1',
        'standard-entry-point-binding.Tests.ps1',
        'standard-core-pester-adapter.Tests.ps1'
    ) | ForEach-Object { Join-Path $Root "tests/$_" }
}
'@
    Set-WindowsCoreTestText (Join-Path $Root 'scripts/Invoke-StandardAuthorityGate.ps1') $authorityBody
    foreach ($name in $authority) { Set-WindowsCoreTestText (Join-Path $Root "tests/$name") "Describe '$name' {}`n" }
    $skipInventory = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:WindowsCoreRepositoryRoot 'docs/standards/core-test-skip-inventory.json') | ConvertFrom-Json
    $skipNames = [string[]]@($skipInventory.platforms.windows.expectedSkippedTests | ForEach-Object { ($_ -split '::', 2)[0] } | Select-Object -Unique)
    $expected = [string[]]@('alpha.Tests.ps1','beta.Tests.ps1','child.Tests.ps1') + $skipNames
    foreach ($name in @($expected | Where-Object { $_ -cne 'child.Tests.ps1' })) {
        Set-WindowsCoreTestText (Join-Path $Root "tests/$name") "Describe '$name' {}`n"
    }
    Set-WindowsCoreTestText (Join-Path $Root 'tests/nested/child.Tests.ps1') "Describe 'child.Tests.ps1' {}`n"
    Set-WindowsCoreTestText (Join-Path $Root 'docs/standards/core-test-skip-inventory.json') ($skipInventory | ConvertTo-Json -Depth 8)
    $weights = [ordered]@{ schemaVersion = 1; partitionCount = 12; weights = [ordered]@{ 'alpha.Tests.ps1' = 9; 'beta.Tests.ps1' = 4 } }
    Set-WindowsCoreTestText (Join-Path $Root 'tests/windows-core-shard-weights.json') ($weights | ConvertTo-Json -Depth 6)
    return [string[]]@($expected | Sort-Object -CaseSensitive)
}

function New-WindowsCoreAggregateArtifacts {
    param($Plan,[string] $Root)
    $planRoot = Join-Path $Root 'plan'
    [IO.Directory]::CreateDirectory($planRoot) | Out-Null
    Set-WindowsCoreTestText (Join-Path $planRoot 'plan.json') ($Plan.CanonicalJson + "`n")
    Set-WindowsCoreTestText (Join-Path $planRoot 'plan.sha256') ($Plan.PlanSha256 + "`n")
    foreach ($shard in $Plan.Plan.shards) {
        $artifactRoot = Join-Path $Root "shards/windows-core-shard-$($shard.id)-run"
        [IO.Directory]::CreateDirectory($artifactRoot) | Out-Null
        $skipCount = @($shard.expectedSkippedTests).Count
        $passedCount = [Math]::Max(1, @($shard.files).Count)
        $summary = [pscustomobject][ordered]@{
            schemaVersion = 2
            type = 'standard-pester-execution-summary'
            executed = $true
            status = 'completed'
            runtime = [pscustomobject][ordered]@{ osPlatform = 'Win32NT'; psEdition = 'Core'; psVersion = '7.6.6' }
            pesterVersion = '4.10.1'
            pesterModuleSha256 = ('a' * 64)
            executorSha256 = ('b' * 64)
            testFiles = [object[]]@($shard.files | ForEach-Object { Join-Path $script:WindowsCoreRepositoryRoot "tests/$_" })
            counts = [pscustomobject][ordered]@{
                TotalCount = $passedCount + $skipCount
                PassedCount = $passedCount
                FailedCount = 0
                SkippedCount = $skipCount
                PendingCount = 0
                InconclusiveCount = 0
            }
            shards = [object[]]@($shard.files | ForEach-Object {
                [pscustomobject][ordered]@{
                    name = [IO.Path]::GetFileNameWithoutExtension([IO.Path]::GetFileNameWithoutExtension([string]$_))
                    paths = [object[]]@((Join-Path $script:WindowsCoreRepositoryRoot "tests/$_"))
                    processEvidencePath = Join-Path $artifactRoot "$_.process.json"
                    resultPath = Join-Path $artifactRoot "$_.result.json"
                    exitCode = 0
                    status = 'completed'
                    cleanedUp = $true
                    outputQuotaExceeded = $false
                }
            })
            runId = 'run-42'
            runAttempt = 1
            skippedTests = [object[]]@($shard.expectedSkippedTests)
        }
        Set-WindowsCoreTestText (Join-Path $artifactRoot "windows-core-shard-$($shard.id)-summary.json") ($summary | ConvertTo-Json -Depth 12)
    }
}

function Invoke-WindowsCoreAggregateForTest {
    param($Plan,[string] $Artifacts,[hashtable] $Overrides = @{})
    $arguments = @{
        Root = $script:WindowsCoreRepositoryRoot
        Artifacts = $Artifacts
        ShardWeightsPath = (Join-Path $script:WindowsCoreRepositoryRoot 'tests/windows-core-shard-weights.json')
        PlanSha256 = $Plan.PlanSha256
        MatrixJson = $Plan.MatrixJson
        PlanJobResult = 'success'
        AuthorityJobResult = 'success'
        PesterJobResult = 'success'
        FixturesJobResult = 'success'
        CurrentRunId = 'run-42'
        CurrentRunAttempt = 1
    }
    foreach ($key in $Overrides.Keys) { $arguments[$key] = $Overrides[$key] }
    Assert-WindowsCoreAggregate @arguments
}

Describe 'Windows Core full planner and aggregate' {
    BeforeAll {
        $script:ActualPlan = Get-WindowsCorePlan -Root $script:WindowsCoreRepositoryRoot -ShardWeightsPath (Join-Path $script:WindowsCoreRepositoryRoot 'tests/windows-core-shard-weights.json') -WorkflowRunId 'run-42' -WorkflowRunAttempt 1
    }

    # Scenario: The real repository is independently explored without invoking planner discovery helpers.
    # Purpose: Prove the full plan selects every retained source test and excludes only the six authority paths.
    It 'UnitT10_selects_the_exact_real_non_authority_test_inventory' {
        $authority = @(
            'tests/internal-source-continuation.Tests.ps1',
            'tests/skill-repository-standard.Tests.ps1',
            'tests/skill-repository-workflows.Tests.ps1',
            'tests/standard-authority-entry-preflight.Tests.ps1',
            'tests/standard-entry-point-binding.Tests.ps1',
            'tests/standard-core-pester-adapter.Tests.ps1'
        )
        $expected = [string[]]@(
            Get-ChildItem -LiteralPath (Join-Path $script:WindowsCoreRepositoryRoot 'tests') -Filter '*.Tests.ps1' -File -Recurse |
                Where-Object { $authority -cnotcontains [IO.Path]::GetRelativePath($script:WindowsCoreRepositoryRoot, $_.FullName).Replace('\','/') } |
                ForEach-Object Name |
                Sort-Object -CaseSensitive
        )
        ($script:ActualPlan.Plan.selectedTestFiles -join "`n") | Should Be ($expected -join "`n")
        $script:ActualPlan.Plan.expectedSkippedTests.Count | Should Be 5
    }

    # Scenario: Every repository Pester file is checked for at least one It outside Windows platform guards with no remaining exceptions.
    # Purpose: Keep every Linux and macOS one-file shard discoverable and prove the legacy launcher-recovery gap is closed.
    It 'UnitT12_requires_non_Windows_discovery_for_every_Pester_file' {
        $allowlist = @()
        $results = @(Assert-PesterFilesHaveNonWindowsDiscovery -Root $script:WindowsCoreRepositoryRoot -Allowlist $allowlist)
        @($results | Where-Object DiscoverableItCount -le 0).Count | Should Be 0
        @($results | Where-Object DiscoverableItCount -gt 0).Count | Should Be $results.Count
    }

    # Scenario: A fixture Pester file registers every It only inside an IsWindows condition.
    # Purpose: Prove the static contract rejects the zero-discovery shape that breaks Linux and macOS shards.
    It 'UnitT14_rejects_a_Pester_file_with_only_Windows_guarded_tests' {
        $root = Join-Path $TestDrive 'all-windows-discovery'
        Set-WindowsCoreTestText (Join-Path $root 'tests/all-windows.Tests.ps1') @'
if ($IsWindows) {
    Describe 'all-windows' {
        It 'UnitT10_runs_only_on_Windows' {}
    }
}
'@
        { Assert-PesterFilesHaveNonWindowsDiscovery -Root $root } | Should Throw 'lacks an It outside Windows platform guards'
    }

    # Scenario: A discovery allowlist names either a missing file or a file that now has an unguarded It.
    # Purpose: Keep the exception list exact so stale entries cannot hide future discovery regressions.
    It 'UnitT16_rejects_a_<Case>_non_Windows_discovery_allowlist_entry' -TestCases @(
        @{ Case='missing'; Entry='tests/missing.Tests.ps1'; Expected='does not exist' },
        @{ Case='unneeded'; Entry='tests/visible.Tests.ps1'; Expected='no longer needs' }
    ) {
        param($Case,$Entry,$Expected)
        $root = Join-Path $TestDrive "allowlist-$Case"
        Set-WindowsCoreTestText (Join-Path $root 'tests/visible.Tests.ps1') "Describe 'visible' { It 'UnitT10_is_discoverable' {} }`n"
        { Assert-PesterFilesHaveNonWindowsDiscovery -Root $root -Allowlist @($Entry) } | Should Throw $Expected
    }

    # Scenario: InterT77 is split across all three install parts under Windows guards.
    # Purpose: Preserve the exact reviewed failpoint matrix once, with identical execution bodies in every part.
    It 'UnitT18_preserves_the_exact_InterT77_failpoint_matrix_across_install_parts' {
        $records = @(Assert-InstallFailpointMatrixContract -Root $script:WindowsCoreRepositoryRoot -ExpectedCases (Get-ExpectedInstallFailpointMatrixCases))
        $records.Count | Should Be 25
        @($records | Group-Object Part | Sort-Object Name | ForEach-Object Count) | Should Be @(5,15,5)
    }

    # Scenario: A copied InterT77 matrix loses one reviewed TestCase or repeats one TestCase across install parts.
    # Purpose: Prove the AST contract fails closed for both omission and duplication.
    It 'UnitT19_rejects_an_InterT77_<Mutation>_across_install_parts' -TestCases @(
        @{ Mutation='missing'; Expected='differ from the exact reviewed matrix' },
        @{ Mutation='duplicate'; Expected='must be unique across all install parts' }
    ) {
        param($Mutation,$Expected)
        $root = Join-Path $TestDrive "intert77-$Mutation"
        $testsRoot = Join-Path $root 'tests'
        [IO.Directory]::CreateDirectory($testsRoot) | Out-Null
        foreach ($part in 1..3) {
            Copy-Item -LiteralPath (Join-Path $script:WindowsCoreRepositoryRoot "tests/install-ai-instructions-bootstrap.part$part.Tests.ps1") -Destination $testsRoot
        }
        $part1Path = Join-Path $testsRoot 'install-ai-instructions-bootstrap.part1.Tests.ps1'
        $text = [IO.File]::ReadAllText($part1Path)
        $testCase = "        @{Failpoint='after-recovery-before-install';PreCrash=`$null;Fresh=`$true;ExpectedRecovery='no-transaction';ExpectedPhase=`$null;ExpectedFinal='original'},"
        $replacement = if ($Mutation -ceq 'missing') { '' } else { "$testCase`r`n$testCase" }
        if (-not $text.Contains($testCase)) { throw 'Negative fixture could not find the reviewed InterT77 TestCase.' }
        Set-WindowsCoreTestText $part1Path ($text.Replace($testCase, $replacement))

        { Assert-InstallFailpointMatrixContract -Root $root -ExpectedCases (Get-ExpectedInstallFailpointMatrixCases) } | Should Throw $Expected
    }

    # Scenario: A minimal fixture contains six authority tests and an explicit retained source-test set.
    # Purpose: Protect full recursive selection independently of the production repository inventory.
    It 'UnitT20_selects_the_complete_fixture_inventory' {
        $root = Join-Path $TestDrive 'full-fixture'
        $expected = New-WindowsCoreFullPlanFixture $root
        $plan = Get-WindowsCorePlan -Root $root -ShardWeightsPath (Join-Path $root 'tests/windows-core-shard-weights.json')
        ($plan.Plan.selectedTestFiles -join "`n") | Should Be ($expected -join "`n")
        @($plan.Plan.selectedTestFiles | Where-Object { $_ -ceq 'child.Tests.ps1' }).Count | Should Be 1
        @($plan.Plan.shards.files | Where-Object { $_ -ceq 'child.Tests.ps1' }).Count | Should Be 1
    }

    # Scenario: Two recursively discovered tests use the same leaf name in different directories.
    # Purpose: Fail closed because the bounded executor selects by leaf name rather than relative path.
    It 'UnitT25_rejects_duplicate_test_leaf_names_with_conflicting_paths' {
        $root = Join-Path $TestDrive 'duplicate-leaf-fixture'
        New-WindowsCoreFullPlanFixture $root | Out-Null
        Set-WindowsCoreTestText (Join-Path $root 'tests/unit/common.Tests.ps1') "Describe 'unit common' {}`n"
        Set-WindowsCoreTestText (Join-Path $root 'tests/integration/common.Tests.ps1') "Describe 'integration common' {}`n"

        $message = $null
        try { Get-WindowsCorePlan -Root $root -ShardWeightsPath (Join-Path $root 'tests/windows-core-shard-weights.json') | Out-Null }
        catch { $message = $_.Exception.Message }
        $message | Should Match 'tests/unit/common\.Tests\.ps1'
        $message | Should Match 'tests/integration/common\.Tests\.ps1'
        $message | Should Match 'leaf name.*case-insensitive.*unique'
    }

    # Scenario: Two recursively discovered tests differ only by leaf-name casing.
    # Purpose: Match the executor's OrdinalIgnoreCase leaf-name selection boundary.
    It 'UnitT27_rejects_case_only_test_leaf_name_collisions' {
        $root = Join-Path $TestDrive 'case-leaf-fixture'
        New-WindowsCoreFullPlanFixture $root | Out-Null
        Set-WindowsCoreTestText (Join-Path $root 'tests/a/Foo.Tests.ps1') "Describe 'upper foo' {}`n"
        Set-WindowsCoreTestText (Join-Path $root 'tests/b/foo.Tests.ps1') "Describe 'lower foo' {}`n"

        { Get-WindowsCorePlan -Root $root -ShardWeightsPath (Join-Path $root 'tests/windows-core-shard-weights.json') } | Should Throw 'leaf name to be case-insensitive unique'
    }

    # Scenario: Each supported workflow event asks the same planner for a plan.
    # Purpose: Prevent pull requests or manual runs from regaining a reduced test path.
    It 'UnitT30_produces_the_same_full_plan_for_<TriggerName>' -TestCases @(
        @{ TriggerName = 'push' }, @{ TriggerName = 'pull_request' }, @{ TriggerName = 'workflow_dispatch' }
    ) {
        param($TriggerName)
        $previous = $env:GITHUB_EVENT_NAME
        try {
            $env:GITHUB_EVENT_NAME = $TriggerName
            $plan = Get-WindowsCorePlan -Root $script:WindowsCoreRepositoryRoot -ShardWeightsPath (Join-Path $script:WindowsCoreRepositoryRoot 'tests/windows-core-shard-weights.json') -WorkflowRunId 'run-42' -WorkflowRunAttempt 1
            $plan.CanonicalJson | Should Be $script:ActualPlan.CanonicalJson
            $plan.MatrixJson | Should Be $script:ActualPlan.MatrixJson
        } finally { $env:GITHUB_EVENT_NAME = $previous }
    }

    # Scenario: Windows Core 使用已審查的 CI 權重及新測試的預設權重，算出 12 個分片。
    # Purpose: 固定各分片的測試檔與總權重，確認最大權重維持 28。
    It 'UnitT35_uses_the_reviewed_CI_weights_and_exact_LPT_cap' {
        $configuration = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:WindowsCoreRepositoryRoot 'tests/windows-core-shard-weights.json') | ConvertFrom-Json
        $expectedWeights = [ordered]@{
            'install-ai-instructions-bootstrap.part1.Tests.ps1' = 17
            'install-ai-instructions-bootstrap.part2.Tests.ps1' = 19
            'install-ai-instructions-bootstrap.part3.Tests.ps1' = 20
            'install-ai-instructions-bootstrap.part4.Tests.ps1' = 6
            'bootstrap-ai-instructions.Tests.ps1' = 26
            'ai-instructions-writer-gate.part2.Tests.ps1' = 25
            'agent-environment-reconciler.Tests.ps1' = 22
            'ai-instructions-writer-gate.part1.Tests.ps1' = 16
            'syp214-user-only.Tests.ps1' = 10
            'platform-runtime.Tests.ps1' = 3
            'update-ai-instructions.Tests.ps1' = 2
            'ai-instructions-launcher-recovery.Tests.ps1' = 3
            'cleanup-ai-instructions-pollution.Tests.ps1' = 3
            'standard-validation-runner.Tests.ps1' = 2
            'trust-anchor-tools.Tests.ps1' = 2
            'consumer-bootstrap.Tests.ps1' = 4
            'consumer-source-gate.Tests.ps1' = 17
            'bootstrap-ai-instructions-multisource.Tests.ps1' = 3
            'ai-instructions-writer-gate.part3.Tests.ps1' = 15
            'ai-instructions-writer-gate.part4.Tests.ps1' = 12
            'ai-instructions-writer-gate.part5.Tests.ps1' = 12
            'ai-instructions-writer-gate.part6.Tests.ps1' = 13
            'ai-instructions-writer-gate.part7.Tests.ps1' = 5
            'ai-instructions-writer-gate.part8.Tests.ps1' = 18
            'ai-instructions-writer-gate.part9.Tests.ps1' = 19
            'setup-agent-environment.Tests.ps1' = 5
        }
        @($configuration.weights.PSObject.Properties).Count | Should -Be $expectedWeights.Count
        foreach ($entry in $expectedWeights.GetEnumerator()) {
            [int]$configuration.weights.PSObject.Properties[$entry.Key].Value | Should -Be $entry.Value
        }

        $expectedShards = @(
            @('bootstrap-ai-instructions.Tests.ps1','skills-catalog-contract.Tests.ps1','standard-validation-resolver-hardening.Tests.ps1'),
            @('ai-instructions-writer-gate.part2.Tests.ps1','consumer-gate-workflow.Tests.ps1','skills-catalog-source-host.Tests.ps1','standard-validation-skillspector-probe.Tests.ps1'),
            @('agent-environment-reconciler.Tests.ps1','cleanup-ai-instructions-pollution.Tests.ps1','internal-skill-use.Tests.ps1','skills-selection.Tests.ps1','static-approved-exceptions.Tests.ps1'),
            @('bootstrap-ai-instructions-multisource.Tests.ps1','install-ai-instructions-bootstrap.part3.Tests.ps1','invoke-ai-instructions-rollout.Tests.ps1','skills-source-acquisition.Tests.ps1','static-parser-coverage.Tests.ps1','trust-anchor-tools.Tests.ps1'),
            @('ai-instructions-writer-gate.part9.Tests.ps1','consumer-bootstrap.Tests.ps1','license-delivery.Tests.ps1','skills-source-composition.Tests.ps1','syp101-production-smoke-contract.Tests.ps1','update-ai-instructions.Tests.ps1'),
            @('ai-instructions-launcher-recovery.Tests.ps1','install-ai-instructions-bootstrap.part2.Tests.ps1','licensing-scope.Tests.ps1','platform-runtime.Tests.ps1','skills-source-retrieval.Tests.ps1','third-party-skill-source.Tests.ps1'),
            @('agent-artifact-remediation.Tests.ps1','ai-instructions-runtime-contract.Tests.ps1','ai-instructions-writer-gate.part8.Tests.ps1','production-skills-catalog.Tests.ps1','setup-agent-environment.Tests.ps1','skills-source-routing.Tests.ps1','third-party-source-envelope.Tests.ps1'),
            @('ai-instructions-contract.Tests.ps1','automatic-variable-names.Tests.ps1','consumer-source-gate.Tests.ps1','install-ai-instructions-bootstrap.part4.Tests.ps1','routine-semantic-scan.Tests.ps1','source-merge-exception-draft.Tests.ps1','unix-core-aggregate.Tests.ps1'),
            @('ai-instructions-writer-gate.part7.Tests.ps1','bootstrap-ai-instructions-multisource-lock-arrays.Tests.ps1','install-ai-instructions-bootstrap.part1.Tests.ps1','safe-zip.Tests.ps1','standard-core-progress.Tests.ps1','standard-validation-runner.Tests.ps1','unix-core-change-scope.Tests.ps1'),
            @('ai-instructions-writer-gate.part1.Tests.ps1','standard-process-discovery.Tests.ps1','syp214-user-only.Tests.ps1','unix-core-plan.Tests.ps1'),
            @('ai-instructions-writer-gate.part3.Tests.ps1','ai-instructions-writer-gate.part5.Tests.ps1','unix-core-shard.Tests.ps1'),
            @('ai-instructions-writer-gate.part4.Tests.ps1','ai-instructions-writer-gate.part6.Tests.ps1','skill-tools-core-path-patch.Tests.ps1','standard-semantic-bridge.Tests.ps1','windows-core-plan.Tests.ps1')
        )
        $expectedLoads = @(28,28,28,28,28,28,28,28,28,28,28,28)
        $script:ActualPlan.Plan.shards.Count | Should -Be 12
        for ($index = 0; $index -lt $expectedShards.Count; $index++) {
            $shard = $script:ActualPlan.Plan.shards[$index]
            $shard.id | Should -Be ('{0:D2}' -f ($index + 1))
            (@($shard.files) -join "`n") | Should -Be ($expectedShards[$index] -join "`n")
            $load = 0
            foreach ($file in @($shard.files)) {
                $weight = $configuration.weights.PSObject.Properties[$file]
                $load += if ($null -eq $weight) { 1 } else { [int]$weight.Value }
            }
            $load | Should -Be $expectedLoads[$index]
        }
        ($expectedLoads | Measure-Object -Maximum).Maximum | Should -Be 28
    }

    # Scenario: A shard configuration retains the retired eight-partition value.
    # Purpose: Fail closed unless Windows Core uses the reviewed fixed twelve-partition contract.
    It 'UnitT37_rejects_the_retired_eight_partition_configuration' {
        $weightsPath = Join-Path $TestDrive 'retired-eight-weights.json'
        $weights = [ordered]@{ schemaVersion=1; partitionCount=8; weights=[ordered]@{} }
        Set-WindowsCoreTestText $weightsPath ($weights | ConvertTo-Json -Depth 6)

        { New-WindowsCoreShards -SelectedTestFiles @('a.Tests.ps1') -ExpectedSkippedTests @() -ConfigurationPath $weightsPath } |
            Should Throw 'exactly twelve configured partitions'
    }

    # Scenario: LPT receives more weighted files than twelve partitions, including an unknown weight.
    # Purpose: Lock deterministic load-first then ordinal tie-breaking and skip placement.
    It 'UnitT40_assigns_a_deterministic_complete_LPT_plan' {
        $weightsPath = Join-Path $TestDrive 'weights.json'
        $weights = [ordered]@{ schemaVersion=1; partitionCount=12; weights=[ordered]@{} }
        foreach ($item in @(@('a.Tests.ps1',13),@('b.Tests.ps1',12),@('c.Tests.ps1',11),@('d.Tests.ps1',10),@('e.Tests.ps1',9),@('f.Tests.ps1',8),@('g.Tests.ps1',7),@('h.Tests.ps1',6),@('i.Tests.ps1',5),@('j.Tests.ps1',4),@('k.Tests.ps1',3),@('l.Tests.ps1',2))) { $weights.weights[$item[0]]=$item[1] }
        Set-WindowsCoreTestText $weightsPath ($weights | ConvertTo-Json -Depth 6)
        $files = @('a.Tests.ps1','b.Tests.ps1','c.Tests.ps1','d.Tests.ps1','e.Tests.ps1','f.Tests.ps1','g.Tests.ps1','h.Tests.ps1','i.Tests.ps1','j.Tests.ps1','k.Tests.ps1','l.Tests.ps1','unknown.Tests.ps1')
        $skips = @('a.Tests.ps1::UnitT05_reviewed_skip','unknown.Tests.ps1::UnitT10_reviewed_skip')
        $first = @(New-WindowsCoreShards -SelectedTestFiles $files -ExpectedSkippedTests $skips -ConfigurationPath $weightsPath)
        $second = @(New-WindowsCoreShards -SelectedTestFiles $files -ExpectedSkippedTests $skips -ConfigurationPath $weightsPath)
        (($first | ConvertTo-Json -Depth 8 -Compress)) | Should Be (($second | ConvertTo-Json -Depth 8 -Compress))
        $expectedShards = @(
            [pscustomobject]@{ id='01'; files=@('a.Tests.ps1') },
            [pscustomobject]@{ id='02'; files=@('b.Tests.ps1') },
            [pscustomobject]@{ id='03'; files=@('c.Tests.ps1') },
            [pscustomobject]@{ id='04'; files=@('d.Tests.ps1') },
            [pscustomobject]@{ id='05'; files=@('e.Tests.ps1') },
            [pscustomobject]@{ id='06'; files=@('f.Tests.ps1') },
            [pscustomobject]@{ id='07'; files=@('g.Tests.ps1') },
            [pscustomobject]@{ id='08'; files=@('h.Tests.ps1') },
            [pscustomobject]@{ id='09'; files=@('i.Tests.ps1') },
            [pscustomobject]@{ id='10'; files=@('j.Tests.ps1') },
            [pscustomobject]@{ id='11'; files=@('k.Tests.ps1') },
            [pscustomobject]@{ id='12'; files=@('l.Tests.ps1','unknown.Tests.ps1') }
        )
        $first.Count | Should Be 12
        for ($index = 0; $index -lt $expectedShards.Count; $index++) {
            $first[$index].id | Should Be $expectedShards[$index].id
            (@($first[$index].files) -join ',') | Should Be (@($expectedShards[$index].files) -join ',')
        }
        $assignedFiles = [string[]]@($first | ForEach-Object { $_.files })
        @($assignedFiles | Select-Object -Unique).Count | Should Be $files.Count
        (@($assignedFiles | Sort-Object -CaseSensitive) -join ',') | Should Be (@($files | Sort-Object -CaseSensitive) -join ',')
        foreach ($skip in $skips) {
            $skipFile = ($skip -split '::', 2)[0]
            $owner = @($first | Where-Object { @($_.expectedSkippedTests) -ccontains $skip })
            $owner.Count | Should Be 1
            @($owner[0].files) -ccontains $skipFile | Should Be $true
        }
    }

    # Scenario: A weights fixture requests fewer, more, or unreasonably many partitions than the reviewed production count.
    # Purpose: G6 rejects every partitionCount other than twelve before a Windows Core matrix can be produced.
    It 'UnitT41_rejects_unreviewed_partition_counts_before_planning' {
        foreach ($count in @(9,10,10000)) {
            $weightsPath = Join-Path $TestDrive "weights-$count.json"
            $weights = [ordered]@{ schemaVersion=1; partitionCount=$count; weights=[ordered]@{} }
            Set-WindowsCoreTestText $weightsPath ($weights | ConvertTo-Json -Depth 6)
            { New-WindowsCoreShards -SelectedTestFiles @('alpha.Tests.ps1') -ExpectedSkippedTests @() -ConfigurationPath $weightsPath } | Should Throw
        }
    }

    # Scenario: A matrix contains more entries than the reviewed twelve-partition upper bound.
    # Purpose: G6 keeps the matrix validator independently fail closed even if an upstream planner regresses.
    It 'UnitT42_rejects_a_matrix_above_the_reviewed_partition_upper_bound' {
        $shards = @(1..13 | ForEach-Object { [pscustomobject]@{ id=('{0:D2}' -f $_); files=@('alpha.Tests.ps1'); expectedSkippedTests=@() } })
        $matrix = [pscustomobject]@{ include=@($shards | ForEach-Object { [pscustomobject]@{ id=$_.id; filesBase64='YQ=='; skipsBase64='Cg==' } }) } | ConvertTo-Json -Depth 6 -Compress
        { Assert-WindowsCoreMatrix -MatrixJson $matrix -ExpectedShards $shards } | Should Throw
    }

    # Scenario: A workflow shard selects one tiny fixture test and explicitly disables the runner's repository-wide isolated defaults.
    # Purpose: Reproduce the found-zero defect and prove the workflow argument set accepts a shard that contains no default isolated file.
    It 'UnitT45_accepts_an_empty_isolated_list_for_a_selected_fixture_shard' {
        $fixtureRoot = Join-Path $TestDrive 'runner-selected-fixture'
        $fixtureTests = Join-Path $fixtureRoot 'tests'
        foreach ($name in @('alpha.Tests.ps1','beta.Tests.ps1','gamma.Tests.ps1')) {
            Set-WindowsCoreTestText (Join-Path $fixtureTests $name) "Describe '$name' { It 'UnitT10_passes' { `$true | Should Be `$true } }`n"
        }
        $selectedPath = (Resolve-Path -LiteralPath (Join-Path $fixtureTests 'beta.Tests.ps1')).Path

        $workflowPlan = @(New-PesterShardPlan `
            -AllTestPaths @($selectedPath) `
            -IsolatedTestFileNames ([string[]]@()) `
            -BulkShardSize 1)
        $workflowPlan.Count | Should Be 1
        @($workflowPlan[0].Paths).Count | Should Be 1
        [IO.Path]::GetFileName([string]$workflowPlan[0].Paths[0]) | Should Be 'beta.Tests.ps1'

        $runnerDefaults = [string[]]@('standard-validation-runner.Tests.ps1','syp101-production-smoke-contract.Tests.ps1')
        { New-PesterShardPlan -AllTestPaths @($selectedPath) -IsolatedTestFileNames $runnerDefaults -BulkShardSize 1 } | Should Throw 'found 0'
    }

    # Scenario: The production planner emits twelve selected-file shards and each is handed to the real runner shard planner with workflow arguments.
    # Purpose: Prove every current repository shard remains an exact one-file-per-process plan when isolated defaults are explicitly empty.
    It 'UnitT47_accepts_every_actual_repository_shard_with_workflow_runner_arguments' {
        @($script:ActualPlan.Plan.shards).Count | Should Be 12
        $actualTestPaths = @(Get-ChildItem -LiteralPath (Join-Path $script:WindowsCoreRepositoryRoot 'tests') -Filter '*.Tests.ps1' -File -Recurse)
        foreach ($workflowShard in @($script:ActualPlan.Plan.shards)) {
            $selectedPaths = [string[]]@(
                foreach ($name in @($workflowShard.files)) {
                    $matchingTestPaths = @($actualTestPaths | Where-Object Name -ceq ([string]$name))
                    $matchingTestPaths.Count | Should Be 1
                    $matchingTestPaths[0].FullName
                }
            )
            $runnerPlan = @(New-PesterShardPlan `
                -AllTestPaths $selectedPaths `
                -IsolatedTestFileNames ([string[]]@()) `
                -BulkShardSize 1)
            $runnerPlan.Count | Should Be @($workflowShard.files).Count
            (@($runnerPlan.Paths | ForEach-Object { [IO.Path]::GetFileName([string]$_) } | Sort-Object -CaseSensitive) -join "`n") |
                Should Be (@($workflowShard.files | Sort-Object -CaseSensitive) -join "`n")
        }
    }

    # Scenario: A legal shard object is duplicated in a matrix before expansion.
    # Purpose: Reject duplicated ids and shard counts before a matrix can fan out.
    It 'UnitT50_rejects_a_duplicate_legal_matrix_shard' {
        $matrix = $script:ActualPlan.MatrixJson | ConvertFrom-Json
        $matrix.include = [object[]]@($matrix.include) + @($matrix.include[0])
        $duplicate = ConvertTo-Json -InputObject $matrix -Depth 8 -Compress
        { Assert-WindowsCoreMatrix -MatrixJson $duplicate -ExpectedShards $script:ActualPlan.Plan.shards } | Should Throw
    }

    # Scenario: Existing callers bind every legacy argument position through IsolationRequirement.
    # Purpose: Keep new schema/run parameters append-only for positional compatibility.
    It 'UnitT60_preserves_legacy_positional_parameter_metadata' {
        $expected = @('PesterModulePath','PesterVersion','ExpectedTotalCount','ExpectedSkippedCount','ExpectedSkippedTests','IsolatedTestFileNames','BulkShardSize','OuterTimeoutSeconds','ShardPartitionCount','ShardPartitionIndex','ExpectedFullShardCount','CancellationPath','TestRoot','EvidenceRoot','SelectedTestFileNames','SummaryOutputPath','CancellationToken','IsolationRequirement')
        $parameters = @(Get-Command (Join-Path $script:WindowsCoreRepositoryRoot 'scripts/Invoke-PesterShardProcess.ps1')).ParameterSets[0].Parameters
        foreach ($index in 0..($expected.Count - 1)) {
            $parameter = @($parameters | Where-Object Name -ceq $expected[$index])
            $parameter.Count | Should Be 1
            $parameter[0].Position | Should Be $index
        }
        (@($parameters | Where-Object Name -ceq 'SummarySchemaVersion'))[0].Position | Should Be $expected.Count
    }

    # Scenario: All full-plan artifacts and typed summaries are complete.
    # Purpose: Exercise the successful fail-closed aggregate path.
    It 'UnitT70_accepts_a_complete_full_plan' {
        $artifacts = Join-Path $TestDrive 'success'
        New-WindowsCoreAggregateArtifacts $script:ActualPlan $artifacts
        $result = Invoke-WindowsCoreAggregateForTest $script:ActualPlan $artifacts
        $result.status | Should Be 'passed'
        $result.skippedTestCount | Should Be 5
    }

    # Scenario: A retry aggregates attempt-one plan and shard artifacts during attempt two.
    # Purpose: Preserve re-run-failed-jobs behavior while binding one workflow run id.
    It 'UnitT80_accepts_older_artifacts_from_the_same_run' {
        $artifacts = Join-Path $TestDrive 'retry'
        New-WindowsCoreAggregateArtifacts $script:ActualPlan $artifacts
        (Invoke-WindowsCoreAggregateForTest $script:ActualPlan $artifacts @{ CurrentRunAttempt = 2 }).status | Should Be 'passed'
    }

    # Scenario: Any required upstream result is skipped, cancelled, or failed.
    # Purpose: Ensure the always-running required aggregate accepts success only.
    It 'UnitT90_rejects_<Job>_<Result>' -TestCases @(
        foreach ($job in @('PlanJobResult','AuthorityJobResult','PesterJobResult','FixturesJobResult')) {
            foreach ($result in @('skipped','cancelled','failure')) { @{ Job=$job; Result=$result } }
        }
    ) {
        param($Job,$Result)
        $artifacts = Join-Path $TestDrive "needs-$Job-$Result"
        New-WindowsCoreAggregateArtifacts $script:ActualPlan $artifacts
        { Invoke-WindowsCoreAggregateForTest $script:ActualPlan $artifacts @{ $Job = $Result } } | Should Throw
    }

    # Scenario: Typed shard summary values are replaced with coercible strings or negative counts.
    # Purpose: Reject PowerShell truthiness and numeric coercion at the aggregate boundary.
    It 'UnitT100_rejects_invalid_summary_<Mutation>' -TestCases @(
        @{ Mutation='executed-string' }, @{ Mutation='negative-count' }, @{ Mutation='string-count' }, @{ Mutation='missing-field' }
    ) {
        param($Mutation)
        $artifacts = Join-Path $TestDrive "summary-$Mutation"
        New-WindowsCoreAggregateArtifacts $script:ActualPlan $artifacts
        $path = (Get-ChildItem -LiteralPath (Join-Path $artifacts 'shards') -Filter 'windows-core-shard-*-summary.json' -File -Recurse | Select-Object -First 1).FullName
        $summary = Get-Content -Raw -Encoding UTF8 -LiteralPath $path | ConvertFrom-Json
        switch ($Mutation) {
            'executed-string' { $summary.executed = 'false' }
            'negative-count' { $summary.counts.PassedCount = -1 }
            'string-count' { $summary.counts.TotalCount = [string]$summary.counts.TotalCount }
            'missing-field' { $summary.PSObject.Properties.Remove('runtime') }
        }
        Set-WindowsCoreTestText $path ($summary | ConvertTo-Json -Depth 12)
        { Invoke-WindowsCoreAggregateForTest $script:ActualPlan $artifacts } | Should Throw
    }

    # Scenario: A shard summary contains malformed, incomplete, extended, or failed process receipts.
    # Purpose: Treat every runner-written receipt as typed fail-closed evidence.
    It 'UnitT105_rejects_invalid_shard_receipt_<Mutation>' -TestCases @(
        @{ Mutation='scalar'; Keyword='JSON object' },
        @{ Mutation='empty-object'; Keyword='property set' },
        @{ Mutation='missing-field'; Keyword='property set' },
        @{ Mutation='extra-field'; Keyword='property set' },
        @{ Mutation='failed-status'; Keyword='status must be completed' },
        @{ Mutation='replaced-path'; Keyword='receipt paths differs' },
        @{ Mutation='deleted-receipt'; Keyword='receipt paths differs' },
        @{ Mutation='duplicate-path'; Keyword='duplicate receipt path' }
    ) {
        param($Mutation,$Keyword)
        $artifacts = Join-Path $TestDrive "receipt-$Mutation"
        New-WindowsCoreAggregateArtifacts $script:ActualPlan $artifacts
        $summaryFiles = @(Get-ChildItem -LiteralPath (Join-Path $artifacts 'shards') -Filter 'windows-core-shard-*-summary.json' -File -Recurse | Sort-Object FullName)
        $path = $summaryFiles[0].FullName
        if ($Mutation -in @('deleted-receipt','duplicate-path')) {
            $path = @($summaryFiles | Where-Object {
                @((Get-Content -Raw -Encoding UTF8 -LiteralPath $_.FullName | ConvertFrom-Json).shards).Count -gt 1
            })[0].FullName
        }
        $summary = Get-Content -Raw -Encoding UTF8 -LiteralPath $path | ConvertFrom-Json
        switch ($Mutation) {
            'scalar' { $summary.shards = [object[]]@('not-a-shard-receipt') }
            'empty-object' { $summary.shards = [object[]]@([pscustomobject]@{}) }
            'missing-field' { $summary.shards[0].PSObject.Properties.Remove('cleanedUp') }
            'extra-field' { $summary.shards[0] | Add-Member -NotePropertyName unexpected -NotePropertyValue $true }
            'failed-status' { $summary.shards[0].status = 'failed' }
            'replaced-path' { $summary.shards[0].paths[0] = 'C:/tampered/arbitrary.Tests.ps1' }
            'deleted-receipt' { $summary.shards = [object[]]@($summary.shards | Select-Object -Skip 1) }
            'duplicate-path' { $summary.shards[1].paths[0] = [string]$summary.shards[0].paths[0] }
        }
        Set-WindowsCoreTestText $path ($summary | ConvertTo-Json -Depth 12)
        { Invoke-WindowsCoreAggregateForTest $script:ActualPlan $artifacts } | Should Throw $Keyword
    }

    # Scenario: One otherwise-valid aggregate evidence field or artifact boundary is tampered with.
    # Purpose: Prove each independent aggregate invariant rejects its own targeted mutation.
    It 'UnitT107_rejects_aggregate_evidence_<Mutation>' -TestCases @(
        @{ Mutation='missing-summary'; Keyword='shard summaries' },
        @{ Mutation='duplicate-summary'; Keyword='shard summaries' },
        @{ Mutation='extra-test-file'; Keyword='testFiles differs from the independently calculated plan' },
        @{ Mutation='duplicate-test-file'; Keyword='testFiles contains duplicate values' },
        @{ Mutation='failed-count'; Keyword='FailedCount must be zero' },
        @{ Mutation='replaced-skip'; Keyword='skippedTests differs' },
        @{ Mutation='plan-artifact'; Keyword='canonical JSON differs' },
        @{ Mutation='plan-hash'; Keyword='SHA-256' },
        @{ Mutation='matrix'; Keyword='matrix output differs' }
    ) {
        param($Mutation,$Keyword)
        $artifacts = Join-Path $TestDrive "aggregate-$Mutation"
        New-WindowsCoreAggregateArtifacts $script:ActualPlan $artifacts
        $summaryFiles = @(Get-ChildItem -LiteralPath (Join-Path $artifacts 'shards') -Filter 'windows-core-shard-*-summary.json' -File -Recurse | Sort-Object FullName)
        $overrides = @{}
        switch ($Mutation) {
            'missing-summary' { Remove-Item -LiteralPath $summaryFiles[0].FullName -Force }
            'duplicate-summary' {
                $copyRoot = Join-Path $artifacts 'shards/windows-core-shard-duplicate-run'
                [IO.Directory]::CreateDirectory($copyRoot) | Out-Null
                Copy-Item -LiteralPath $summaryFiles[0].FullName -Destination (Join-Path $copyRoot $summaryFiles[0].Name)
            }
            'extra-test-file' {
                $summary = Get-Content -Raw -Encoding UTF8 -LiteralPath $summaryFiles[0].FullName | ConvertFrom-Json
                $extraPath = Join-Path $script:WindowsCoreRepositoryRoot 'tests/extra.Tests.ps1'
                $summary.testFiles = [object[]]@($summary.testFiles) + @($extraPath)
                $summary.shards[0].paths = [object[]]@($summary.shards[0].paths) + @($extraPath)
                Set-WindowsCoreTestText $summaryFiles[0].FullName ($summary | ConvertTo-Json -Depth 12)
            }
            'duplicate-test-file' {
                $summary = Get-Content -Raw -Encoding UTF8 -LiteralPath $summaryFiles[0].FullName | ConvertFrom-Json
                $duplicateLeaf = [IO.Path]::GetFileName([string]$summary.testFiles[0])
                $duplicatePath = Join-Path $script:WindowsCoreRepositoryRoot "tests/alternate/$duplicateLeaf"
                $summary.testFiles = [object[]]@($summary.testFiles) + @($duplicatePath)
                $summary.shards[0].paths = [object[]]@($summary.shards[0].paths) + @($duplicatePath)
                Set-WindowsCoreTestText $summaryFiles[0].FullName ($summary | ConvertTo-Json -Depth 12)
            }
            'failed-count' {
                $summary = Get-Content -Raw -Encoding UTF8 -LiteralPath $summaryFiles[0].FullName | ConvertFrom-Json
                $summary.counts.PassedCount = [long]$summary.counts.PassedCount - 1
                $summary.counts.FailedCount = 1
                Set-WindowsCoreTestText $summaryFiles[0].FullName ($summary | ConvertTo-Json -Depth 12)
            }
            'replaced-skip' {
                $skipSummary = @($summaryFiles | Where-Object { (Get-Content -Raw -Encoding UTF8 -LiteralPath $_.FullName | ConvertFrom-Json).counts.SkippedCount -gt 0 })[0]
                $summary = Get-Content -Raw -Encoding UTF8 -LiteralPath $skipSummary.FullName | ConvertFrom-Json
                $summary.skippedTests[0] = 'replacement.Tests.ps1::UnitT99_tampered_skip'
                Set-WindowsCoreTestText $skipSummary.FullName ($summary | ConvertTo-Json -Depth 12)
            }
            'plan-artifact' {
                $planPath = Join-Path $artifacts 'plan/plan.json'
                $planArtifact = Get-Content -Raw -Encoding UTF8 -LiteralPath $planPath | ConvertFrom-Json
                $planArtifact.partitionCount = 7
                Set-WindowsCoreTestText $planPath ($planArtifact | ConvertTo-Json -Depth 12 -Compress)
            }
            'plan-hash' { Set-WindowsCoreTestText (Join-Path $artifacts 'plan/plan.sha256') (('0' * 64) + "`n") }
            'matrix' { $overrides.MatrixJson = $script:ActualPlan.MatrixJson.Replace('"id":"01"','"id":"09"') }
        }
        { Invoke-WindowsCoreAggregateForTest $script:ActualPlan $artifacts $overrides } | Should Throw $Keyword
    }

    # Scenario: Plan output contains an extra duplicate but otherwise legal shard.
    # Purpose: Byte-bind the aggregate to the exact original matrix output.
    It 'UnitT110_rejects_a_matrix_with_an_extra_duplicate_shard' {
        $artifacts = Join-Path $TestDrive 'matrix-duplicate'
        New-WindowsCoreAggregateArtifacts $script:ActualPlan $artifacts
        $matrix = $script:ActualPlan.MatrixJson | ConvertFrom-Json
        $matrix.include = [object[]]@($matrix.include) + @($matrix.include[0])
        $duplicate = ConvertTo-Json -InputObject $matrix -Depth 8 -Compress
        { Invoke-WindowsCoreAggregateForTest $script:ActualPlan $artifacts @{ MatrixJson = $duplicate } } | Should Throw
    }
}
