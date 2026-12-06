Describe 'SYP258 explicit source validation contract' {
    # Scenario: Native probing is introduced without changing ordinary authority or workflow platform inventory.
    # Purpose: Keep probe execution behind the shared runner boundary and preserve the six-suite ordinary gate.
    It 'UnitT05_routes_native_probes_through_the_shared_owned_process_boundary' {
        $root=Split-Path -Parent $PSScriptRoot
        $tokens=$null; $errors=$null
        $ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'scripts/Invoke-StandardValidation.ps1'),[ref]$tokens,[ref]$errors)
        @($errors).Count | Should Be 0
        foreach ($pair in @(@('Invoke-StandardValidationNativeProbe','Invoke-StandardValidationProcess'),@('Invoke-StandardValidationCommandAndRecord','Invoke-StandardValidationNativeProbe'),@('Assert-StandardCoreSourceCheckReport','New-StandardValidationNativeProbeContext'),@('New-StandardValidationSourceConformanceResult','Get-StandardValidationAdvancedProbeContext'))) {
            $function=@($ast.FindAll({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq $pair[0]},$true))[0]
            @($function.Body.FindAll({param($node) $node -is [Management.Automation.Language.CommandAst] -and $node.GetCommandName() -ceq $pair[1]},$true)).Count | Should BeGreaterThan 0
        }
        $policy=Get-Content -Raw -Encoding UTF8 (Join-Path $root 'docs/standards/validation-security-gate.json') | ConvertFrom-Json
        @($policy.ordinaryAuthority.testPaths).Count | Should Be 6
        $policy.ordinaryAuthority.skippedCount | Should Be 0
    }

    # Scenario: A source repository explicitly opts into package tools and Static using the ordinary v2 runner.
    # Purpose: V4/V6 keeps the additional source contract optional and ordinary Core free of implicit tools.
    It 'UnitT10_declares_an_optional_source_slot_and_explicit_runner_switch' {
        $root = Split-Path -Parent $PSScriptRoot
        $schema = Get-Content -Raw (Join-Path $root 'docs/standards/schemas/standard-core-adapter-v2.schema.json') | ConvertFrom-Json
        $property = $schema.properties.PSObject.Properties['sourceValidation']
        if ($null -eq $property) { throw 'The v2 adapter must expose its optional sourceValidation contract.' }
        if (@($schema.required) -contains 'sourceValidation') { throw 'Ordinary Core must not require sourceValidation.' }
        $policy = Get-Content -Raw -Encoding UTF8 (Join-Path $root 'docs/standards/standard-core-validation-v2.json') | ConvertFrom-Json
        $policy.processOwnership.scriptArgumentBinding | Should Match 'named, switch, and positional data.*fixed pwsh -File dispatcher'
        $policy.core.fileArguments | Should Match 'candidate-relative -File.*trusted frozen -File.*pre/post-launch hash revalidation'
        $schema.'$defs'.check.properties.arguments.description | Should Match 'Other absolute arguments are invalid'
        $tokens = $null; $errors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'scripts/Invoke-StandardValidation.ps1'), [ref]$tokens, [ref]$errors)
        if (@($errors).Count -gt 0) { throw 'The source runner must remain parseable.' }
        if (@($ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -ceq 'SourceValidation' }).Count -ne 1) { throw 'Source validation must require an explicit public runner switch.' }
        $core = @($ast.FindAll({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq 'Invoke-StandardCoreValidationRun' }, $true))
        if ($core.Count -ne 1 -or @($core[0].Body.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -ceq 'SourceValidation' }).Count -ne 1) { throw 'The v2 runner must receive the explicit source switch.' }
    }

    # Scenario: The source contract distinguishes executed skill-tools files from its npm launcher identity.
    # Purpose: Keep workflow setup aligned with the three-platform Core contract instead of freezing a Unix symlink as a regular file.
    It 'UnitT15_declares_skill_tools_runtime_payload_freeze_without_launcher_membership' {
        $root = Split-Path -Parent $PSScriptRoot
        $policy = Get-Content -Raw -Encoding UTF8 (Join-Path $root 'docs/standards/standard-core-validation-v2.json') | ConvertFrom-Json
        $advanced = Get-Content -Raw -Encoding UTF8 (Join-Path $root 'docs/standards/standard-validation-contract-v1.json') | ConvertFrom-Json
        [string]::IsNullOrWhiteSpace([string]$policy.sourceValidation.skillToolsFreeze) | Should Be $false
        $policy.sourceValidation.skillToolsFreeze | Should Match 'executed Node runtime and entry-point payload'
        $policy.sourceValidation.skillToolsFreeze | Should Match 'launcher-shim membership in frozenFiles is not required'
        $advanced.execution.unixSkillToolsTransport | Should Match 'launcher identity only.*execute the bound Node runtime and payload instead of the shim'
    }

    # Scenario: Source validation rechecks the tracked candidate before repository checks and again after check execution.
    # Purpose: V2/V6 prevents mandatory development-content input from prompting or breaking immutable candidate revalidation.
    It 'UnitT20_supplies_required_development_content_mode_to_every_candidate_inventory_call' {
        $root=Split-Path -Parent $PSScriptRoot
        $tokens=$null; $errors=$null
        $ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'scripts/Invoke-StandardValidation.ps1'), [ref]$tokens, [ref]$errors)
        if (@($errors).Count -gt 0) { throw 'The source runner must remain parseable.' }
        $core=@($ast.FindAll({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq 'Invoke-StandardCoreValidationRun'}, $true))
        if ($core.Count -ne 1) { throw 'The ordinary Core runner must remain explicit.' }
        $calls=@($core[0].Body.FindAll({param($node) $node -is [Management.Automation.Language.CommandAst] -and $node.GetCommandName() -ceq 'Get-StandardCoreTrackedInventory'}, $true))
        if ($calls.Count -lt 2) { throw 'The runner must retain initial inventory and execution-time candidate revalidation.' }
        foreach ($call in $calls) {
            $modeArguments=@($call.CommandElements | Where-Object { $_ -is [Management.Automation.Language.CommandParameterAst] -and $_.ParameterName -ceq 'AllowDevelopmentContent' })
            if ($modeArguments.Count -ne 1) { throw "Candidate inventory at line $($call.Extent.StartLineNumber) omitted mandatory -AllowDevelopmentContent." }
        }
    }
}

Describe 'Central Lock consumer workflow contract' {
    # Scenario: Only the historical Prepare passes protected event identity into compatibility selection.
    # Purpose: Lock callers keep the default strict route and existing workflows/credentials remain unchanged.
    It 'UnitT980_scopes_compatibility_to_the_historical_prepare_entry' {
        # Given
        $root=Split-Path -Parent $PSScriptRoot
        $legacy=Get-Content -Raw (Join-Path $root 'scripts/consumer/Invoke-ConsumerSourceGate.ps1')
        $lock=Get-Content -Raw (Join-Path $root 'scripts/consumer/Invoke-CentralLockCheck.ps1')
        # When / Then
        $legacy|Should Match '\(\[bool\]\$TransitionFromLegacy\)\s+\$true\s+\$eventRepository\s+\(\[string\]\$binding.triggerEvent\)'
        $lock|Should Not Match 'AllowLegacy|LegacyCompatibility|\$true\s+\$repository'
        $legacy.IndexOf('Assert-GateProtectedFilesWithExceptionShrinkOnly')|Should BeLessThan ($legacy.IndexOf('[void](Invoke-GateCredentialScopedPreparation'))
    }
    # Scenario: The template validates three platforms and uses isolated workflows to aggregate and report.
    # Purpose: Preserve the established contexts and withhold success whenever live central admission fails.
    It 'UnitT990_binds_platform_legs_and_reauthorizes_before_report' {
        $root = Split-Path -Parent $PSScriptRoot
        $template = Get-Content -Raw (Join-Path $root 'consumer/workflows/central-lock.yml')
        foreach ($pattern in @('timeout-minutes: 150', 'pull_request_target:', 'windows-latest', 'ubuntu-latest',
                'macos-latest', 'for name in repository-contract skill-validator skill-tools',
                'REPORT_ADMISSION:.*steps\.report-admission\.outcome')) {
            if ($template -cnotmatch $pattern) { throw "Central Lock template is missing '$pattern'." }
        }
        $admission = $template.IndexOf('Recheck current admission before publishing', [StringComparison]::Ordinal)
        $publication = $template.IndexOf('Publish required checks', [StringComparison]::Ordinal)
        if ($admission -lt 0 -or $publication -le $admission) { throw 'Admission must run before check publication.' }
    }

    # Scenario: A protected consumer controller has projected the shared prerequisite action.
    # Purpose: Run it ahead of gate preparation and keep cache publication off PR runs.
    It 'UnitT995_routes_prerequisites_through_protected_checkouts_and_saves_cache_only_on_main_push' {
        $root = Split-Path -Parent $PSScriptRoot
        $central = Get-Content -Raw (Join-Path $root 'consumer/workflows/central-lock.yml')
        $central.IndexOf('uses: ./controller/.github/actions/runner-prerequisites') | Should -BeGreaterThan -1
        $central.IndexOf('uses: ./controller/.github/actions/runner-prerequisites') | Should -BeLessThan ($central.IndexOf('Execute the frozen central check'))
        $central | Should -Match "(?m)if: github.event_name == 'push' && github.ref == 'refs/heads/main' && [^\r\n]+\r?\n\s+uses: actions/cache/save@"
    }

    # Scenario: A fork or a deleted head repository triggers pull_request_target.
    # Purpose: Block protected environments and Checks App writes while preserving existing permissions.
    It 'UnitT996_excludes_fork_pull_requests_from_protected_jobs' {
        $root = Split-Path -Parent $PSScriptRoot
        $template = Get-Content -Raw (Join-Path $root 'consumer/workflows/central-lock.yml')
        $template = $template.Replace("`r`n", "`n")
        $template | Should -Match '(?m)^permissions: \{\}$'
        $template | Should -Match '(?m)^          permission-checks: write$'
        @([regex]::Matches($template, '(?m)^\s+[a-z-]+: write$')).Count | Should -Be 1

        $sameRepo = 'github.event.pull_request.head.repo.id != null && github.event.pull_request.head.repo.id == github.event.pull_request.base.repo.id'
        $allowNonPr = "github.event_name != 'pull_request_target' || ($sameRepo)"
        $main = "github.ref == 'refs/heads/main'"
        $report = '${{ always() && !cancelled() && github.event_name == ''pull_request_target'' && ' + $main + ' && ' + $sameRepo + ' }}'
        $jobs = @{
            prepare = @{ Condition = "$main && ($allowNonPr)"; Environment = 'central-lock-read' }
            verify = @{ Condition = $allowNonPr; Environment = 'central-lock-read' }
            report = @{ Condition = $report; Environment = 'consumer-gate' }
        }
        foreach ($job in $jobs.Keys) {
            $body = [regex]::Match($template, "(?ms)^  ${job}:\n(.*?)(?=^  [\w-]+:\n|\z)").Groups[1].Value
            $condition = [regex]::Match($body, '(?m)^    if: >-\n((?:^      [^\n]+\n)+)').Groups[1].Value
            ($condition.Trim() -replace '\s+', ' ') | Should -BeExactly $jobs[$job].Condition
            $body | Should -Match "(?m)^    environment: $($jobs[$job].Environment)$"
            $body | Should -Match '(?m)^    permissions:\n      contents: read\n      pull-requests: read\n    \S'
        }
        $template | Should -Match '(?m)^  check:\n    needs: prepare\n    timeout-minutes: 150\n    permissions:\n      contents: read\n    \S'
    }
}

Describe 'SYP353 policy and workflow authority inventory parity' {
    # Scenario: Core executes its actual non-authority workflow step against six authority files and one ordinary file.
    # Purpose: Exercise inventory acquisition and exclusion before the bounded-runner handoff; source-text resemblance cannot satisfy this regression.
    It 'InterT20_executes_core_workflow_inventory_and_excludes_exactly_the_gate_paths' {
        $root=Split-Path -Parent $PSScriptRoot
        $fixture=Join-Path $TestDrive 'core-inventory'
        foreach($directory in @('scripts','tests','docs/standards')){[void][IO.Directory]::CreateDirectory((Join-Path $fixture $directory))}
        Copy-Item -LiteralPath (Join-Path $root 'scripts/Invoke-StandardAuthorityGate.ps1') -Destination (Join-Path $fixture 'scripts/Invoke-StandardAuthorityGate.ps1')
        Copy-Item -LiteralPath (Join-Path $root 'docs/standards/validation-security-gate.json') -Destination (Join-Path $fixture 'docs/standards/validation-security-gate.json')
        Copy-Item -LiteralPath (Join-Path $root 'docs/standards/core-test-skip-inventory.json') -Destination (Join-Path $fixture 'docs/standards/core-test-skip-inventory.json')
        . (Join-Path $root 'scripts/Invoke-StandardAuthorityGate.ps1') -DefineFunctionsOnly
        $expected=@(Get-AuthorityTestPaths -Root $fixture)
        $expected.Count | Should Be 6
        foreach($path in $expected){[IO.File]::WriteAllText($path,'# discovery fixture')}
        [IO.File]::WriteAllText((Join-Path $fixture 'tests/ordinary.Tests.ps1'),'# ordinary discovery fixture')
        $skipInventory=Get-Content -Raw -Encoding UTF8 (Join-Path $root 'docs/standards/core-test-skip-inventory.json')|ConvertFrom-Json
        $skipIdentifier=[string]@($skipInventory.platforms.windows.expectedSkippedTests)[0]
        $skipFile=($skipIdentifier -split '::',2)[0]
        [IO.File]::WriteAllText((Join-Path $fixture "tests/$skipFile"),'# reviewed skip discovery fixture')
        $stub=@'
param($PesterModulePath,$PesterVersion,$ExpectedSkippedCount,[string[]]$ExpectedSkippedTests,$ShardPartitionCount,$ShardPartitionIndex,$OuterTimeoutSeconds,$TestRoot,$EvidenceRoot,[string[]]$SelectedTestFileNames,$SummaryOutputPath,$SummarySchemaVersion,$SummaryRunId,$SummaryRunAttempt)
$value=@{selected=@($SelectedTestFileNames);skipped=$ExpectedSkippedCount;skippedTests=@($ExpectedSkippedTests);summarySchemaVersion=$SummarySchemaVersion;summaryRunId=$SummaryRunId;summaryRunAttempt=$SummaryRunAttempt;authority=@(Get-AuthorityTestPaths -Root (Get-Location).Path)}
[IO.File]::WriteAllText($SummaryOutputPath,($value|ConvertTo-Json -Depth 5))
'@
        [IO.File]::WriteAllText((Join-Path $fixture 'scripts/Invoke-PesterShardProcess.ps1'),$stub)
        # Copy the reviewed YAML literal block verbatim to a child script. Do
        # not evaluate reconstructed source or unload Pester in this process.
        $lines=[IO.File]::ReadAllLines((Join-Path $root '.github/workflows/pr8-powershell-validation.yml'))
        $step=@(0..($lines.Length-1)|Where-Object {$lines[$_] -ceq '      - name: Run the planned non-authority Pester shard'})
        $step.Count | Should Be 1
        $index=$step[0]+1
        while($index -lt $lines.Length -and $lines[$index] -cne '        run: |'){$index++}
        ($index -lt $lines.Length) | Should Be $true
        $body=[Collections.Generic.List[string]]::new()
        for($index++;$index -lt $lines.Length;$index++){
            if($lines[$index].StartsWith('          ')){$body.Add($lines[$index].Substring(10))}
            elseif([string]::IsNullOrWhiteSpace($lines[$index])){$body.Add('')}
            else {break}
        }
        $body.Count | Should BeGreaterThan 0
        $stepPath=Join-Path $fixture 'workflow-step.ps1'
        [IO.File]::WriteAllLines($stepPath,$body,[Text.UTF8Encoding]::new($false))
        $executable=if($PSVersionTable.PSEdition -ceq 'Core'){[Diagnostics.Process]::GetCurrentProcess().MainModule.FileName}else{(Get-Command pwsh.exe -CommandType Application -ErrorAction Stop).Source}
        $previousTemp=$env:RUNNER_TEMP
        $previousRunnerOs=$env:RUNNER_OS
        $previousRunId=$env:GITHUB_RUN_ID
        $previousRunAttempt=$env:GITHUB_RUN_ATTEMPT
        Push-Location $fixture
        try {
            $env:RUNNER_TEMP=$fixture
            $env:RUNNER_OS='Windows'
            $env:GITHUB_RUN_ID='417'
            $env:GITHUB_RUN_ATTEMPT='2'
            $env:SHARD_ID='01'
            $selectedJson=ConvertTo-Json -Compress -InputObject @('ordinary.Tests.ps1',$skipFile)
            $skipJson=ConvertTo-Json -Compress -InputObject @($skipIdentifier)
            $env:SHARD_FILES_BASE64=[Convert]::ToBase64String([Text.UTF8Encoding]::new($false).GetBytes($selectedJson))
            $env:SHARD_SKIPS_BASE64=[Convert]::ToBase64String([Text.UTF8Encoding]::new($false).GetBytes($skipJson))
            & $executable -NoLogo -NoProfile -NonInteractive -File $stepPath
            $LASTEXITCODE | Should Be 0
        } finally {$env:RUNNER_TEMP=$previousTemp;$env:RUNNER_OS=$previousRunnerOs;$env:GITHUB_RUN_ID=$previousRunId;$env:GITHUB_RUN_ATTEMPT=$previousRunAttempt;Remove-Item Env:SHARD_ID,Env:SHARD_FILES_BASE64,Env:SHARD_SKIPS_BASE64 -ErrorAction SilentlyContinue;Pop-Location}
        $summary=Get-Content -Raw -Encoding UTF8 (Join-Path $fixture 'windows-core-shard-01-summary.json')|ConvertFrom-Json
        @($summary.selected).Count | Should Be 2
        @($summary.selected) | Should Contain 'ordinary.Tests.ps1'
        @($summary.selected) | Should Contain $skipFile
        $summary.skipped | Should Be 1
        @($summary.skippedTests).Count | Should Be 1
        $summary.skippedTests[0] | Should Be $skipIdentifier
        $summary.summarySchemaVersion | Should Be 2
        $summary.summaryRunId | Should Be '417'
        $summary.summaryRunAttempt | Should Be 2
        @($summary.authority).Count | Should Be 6
        (@($summary.authority) -join '|') | Should Be ($expected -join '|')
    }

    # Scenario: The gate, normative policy and Core exclusions name their retained tests.
    # Purpose: Prevent the prior five/six drift without adding a second authority execution.
    It 'UnitT10_matches_the_six_policy_paths_to_core_exclusions' {
        $root=Split-Path -Parent $PSScriptRoot
        $policy=Get-Content -Raw -Encoding UTF8 (Join-Path $root 'docs/standards/validation-security-gate.json')|ConvertFrom-Json
        . (Join-Path $root 'scripts/Invoke-StandardAuthorityGate.ps1') -DefineFunctionsOnly
        . (Join-Path $root 'scripts/Get-WindowsCorePlan.ps1') -DefineFunctionsOnly
        $actual=@(Get-AuthorityTestPaths -Root $root -Policy $policy)
        $actual.Count | Should Be 6
        $plannerAuthority=@(Get-WindowsCoreAuthorityTestFiles -Root $root)
        ($plannerAuthority -join '|') | Should Be (@($policy.ordinaryAuthority.testPaths) -join '|')
        $policy.ordinaryAuthority.testPaths=@($policy.ordinaryAuthority.testPaths[1],$policy.ordinaryAuthority.testPaths[0]) + @($policy.ordinaryAuthority.testPaths|Select-Object -Skip 2)
        {Get-AuthorityTestPaths -Root $root -Policy $policy} | Should Throw 'exact ordered sequence'
    }

    # Scenario: Case evidence has a missing, unexpected, or duplicate skipped test identifier.
    # Purpose: Make the bounded runner enforce the reviewed per-case inventory instead of accepting a matching count alone.
    It 'UnitT11_rejects_skip_inventory_missing_unexpected_and_duplicate_cases' {
        $tokens=$null
        $parseErrors=$null
        $executorPath=Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/Invoke-PesterShardProcess.ps1'
        $executorAst=[Management.Automation.Language.Parser]::ParseInput((Get-Content -Raw -Encoding UTF8 -LiteralPath $executorPath),[ref]$tokens,[ref]$parseErrors)
        @($parseErrors).Count | Should Be 0
        foreach ($functionName in @('Get-PesterShardSkippedTests','Assert-PesterShardExpectedSkippedTests')) {
            $definition=@($executorAst.FindAll({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq $functionName},$true))
            $definition.Count | Should Be 1
            . ([scriptblock]::Create($definition[0].Extent.Text))
        }
        $first='skills-source-acquisition.Tests.ps1::UnitT09_rejects_case_insensitive_file_collisions_before_hashing'
        $second='skills-source-acquisition.Tests.ps1::UnitT09d_rejects_Unicode_NFC_path_collisions_before_hashing'
        $valid=[pscustomobject]@{cases=@(
            [pscustomobject]@{path='C:/repo/tests/skills-source-acquisition.Tests.ps1';name=($first -split '::',2)[1];result='Skipped'},
            [pscustomobject]@{path='C:/repo/tests/skills-source-acquisition.Tests.ps1';name=($second -split '::',2)[1];result='Skipped'}
        )}
        {Assert-PesterShardExpectedSkippedTests -Expected @($first,$second) -CaseEvidence @($valid)} | Should Not Throw
        {Assert-PesterShardExpectedSkippedTests -Expected @($first,$second) -CaseEvidence @([pscustomobject]@{cases=@($valid.cases[0])})} | Should Throw ("Missing: " + $second)
        {Assert-PesterShardExpectedSkippedTests -Expected @($first) -CaseEvidence @($valid)} | Should Throw ("Unexpected: " + $second)
        $duplicate=[pscustomobject]@{cases=@($valid.cases[0],$valid.cases[0])}
        {Assert-PesterShardExpectedSkippedTests -Expected @($first) -CaseEvidence @($duplicate)} | Should Throw 'duplicate skipped test'
    }

    # Scenario: Schema v2 requests observed skip evidence without supplying an expected skip inventory.
    # Purpose: Keep evidence collection independent from the optional expected-set comparison.
    It 'UnitT12_collects_actual_skips_without_an_expected_inventory' {
        $executorPath=Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/Invoke-PesterShardProcess.ps1'
        $tokens=$null
        $parseErrors=$null
        $executorAst=[Management.Automation.Language.Parser]::ParseInput((Get-Content -Raw -Encoding UTF8 -LiteralPath $executorPath),[ref]$tokens,[ref]$parseErrors)
        @($parseErrors).Count | Should Be 0
        $definition=@($executorAst.FindAll({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq 'Get-PesterShardSkippedTests'},$true))
        $definition.Count | Should Be 1
        . ([scriptblock]::Create($definition[0].Extent.Text))
        $caseEvidence=[pscustomobject]@{cases=@(
            [pscustomobject]@{path='C:/repo/tests/alpha.Tests.ps1';name='UnitT10_first_skip';result='Skipped'},
            [pscustomobject]@{path='C:/repo/tests/beta.Tests.ps1';name='UnitT20_pass';result='Passed'},
            [pscustomobject]@{path='C:/repo/tests/beta.Tests.ps1';name='UnitT30_second_skip';result='Skipped'}
        )}
        $actual=[string[]](Get-PesterShardSkippedTests -CaseEvidence @($caseEvidence))
        ($actual -join '|') | Should Be 'alpha.Tests.ps1::UnitT10_first_skip|beta.Tests.ps1::UnitT30_second_skip'
        $actual.Count | Should Be 2
    }
}

function Assert-WindowsCorePlannerNestedDiscovery {
    param([Parameter(Mandatory = $true)][string] $Root)

    $repositoryRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repositoryRoot 'scripts/Get-WindowsCorePlan.ps1') -DefineFunctionsOnly
    $authorityFiles = @(
        'tests/internal-source-continuation.Tests.ps1',
        'tests/skill-repository-standard.Tests.ps1',
        'tests/skill-repository-workflows.Tests.ps1',
        'tests/standard-authority-entry-preflight.Tests.ps1',
        'tests/standard-entry-point-binding.Tests.ps1',
        'tests/standard-core-pester-adapter.Tests.ps1'
    )
    foreach ($relativePath in $authorityFiles + @('tests/nested/child.Tests.ps1')) {
        $path = Join-Path $Root $relativePath
        [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path)) | Out-Null
        [IO.File]::WriteAllText($path, "Describe '$relativePath' {}`n", [Text.UTF8Encoding]::new($false))
    }
    $selected = @(Get-WindowsCoreSelectedTests -Root $Root -AuthorityTestFiles $authorityFiles)
    if ($selected.Count -ne 1 -or $selected[0] -cne 'child.Tests.ps1') {
        throw "Planner recursive discovery did not return the exact nested non-authority test. Actual: $($selected -join ', ')."
    }
}

Describe 'Agent Skill authority workflow contract' {
    BeforeAll {
        $script:RepositoryRoot = Split-Path -Parent $PSScriptRoot
        $script:ValidationSecurityGatePath = Join-Path $script:RepositoryRoot 'docs/standards/validation-security-gate.json'
        $script:AuthorityGatePath = Join-Path $script:RepositoryRoot 'scripts/Invoke-StandardAuthorityGate.ps1'
        $script:CheckoutSha = '3d3c42e5aac5ba805825da76410c181273ba90b1'
        $script:SetupGoSha = 'b7ad1dad31e06c5925ef5d2fc7ad053ef454303e'
        $script:AuthorityGoVersionRule = 'latest-stable'
        $script:WorkflowExpectations = [ordered]@{
            '.github/workflows/pr8-powershell-validation.yml' = 5
            '.github/workflows/skill-tools-path-patch.yml' = 2
            '.github/workflows/standards-conformance.yml' = 1
            '.github/workflows/syp101-production-smoke.yml' = 1
            '.github/workflows/syp86-production-lock.yml' = 1
            '.github/workflows/unix-core.yml' = 5
            '.github/workflows/validator-maintenance-producer.yml' = 1
        }
        $script:ExpectedOrdinaryWorkflowPaths = @($script:WorkflowExpectations.Keys)
        $script:AuthorityTests = @(
            'internal-source-continuation.Tests.ps1'
            'skill-repository-standard.Tests.ps1'
            'skill-repository-workflows.Tests.ps1'
            'standard-authority-entry-preflight.Tests.ps1'
            'standard-entry-point-binding.Tests.ps1'
            'standard-core-pester-adapter.Tests.ps1'
        )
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

        function Test-TemporaryProbeWorkflowPath {
            param([string] $Path)
            return ($env:GITHUB_REF -clike 'refs/heads/probe/*' -and
                $Path -cmatch '^\.github/workflows/probe-[^/]*\.yml$')
        }

        function Get-OrdinaryWorkflowInventory {
            param([string[]] $Paths)
            return @($Paths | Where-Object { -not (Test-TemporaryProbeWorkflowPath -Path $_) })
        }

        function Assert-OrdinaryWorkflowInventory {
            param([string[]] $Paths)
            Assert-Equal $Paths.Count $script:ExpectedOrdinaryWorkflowPaths.Count 'The repository must retain exactly the eight registered active workflow files.'
            Assert-Equal (($Paths | Sort-Object) -join '|') (($script:ExpectedOrdinaryWorkflowPaths | Sort-Object) -join '|') 'The workflow inventory must retire the unmatched protected maintenance consumer and reject unreviewed workflow additions.'
        }

        function Assert-Match {
            param([string] $Actual, [string] $Pattern, [string] $Message)
            if ($Actual -notmatch $Pattern) { throw "$Message Pattern='$Pattern'." }
        }

        function Assert-NotMatch {
            param([string] $Actual, [string] $Pattern, [string] $Message)
            if ($Actual -match $Pattern) { throw "$Message Pattern='$Pattern'." }
        }

        function Get-PesterExecutorFunction {
            param([Parameter(Mandatory = $true)][string] $Name)

            $executorPath = Join-Path $script:RepositoryRoot 'scripts/Invoke-PesterShardProcess.ps1'
            $tokens = $null
            $parseErrors = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($executorPath, [ref]$tokens, [ref]$parseErrors)
            if (@($parseErrors).Count -gt 0) { throw "Could not parse the Pester shard executor: $($parseErrors[0].Message)" }
            $functions = @($ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true) |
                Where-Object { $_.Name -ceq $Name })
            if ($functions.Count -ne 1) { throw "Expected exactly one executor function named '$Name'; found $($functions.Count)." }
            return [scriptblock]::Create($functions[0].Extent.Text)
        }

        function Assert-Throws {
            param([Parameter(Mandatory = $true)][scriptblock] $Action, [Parameter(Mandatory = $true)][string] $Message)

            $threw = $false
            try { & $Action | Out-Null } catch { $threw = $true }
            if (-not $threw) { throw $Message }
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

        function ConvertTo-WorkflowLf {
            param([Parameter(Mandatory = $true)][string] $Text)
            return $Text.Replace("`r`n", "`n")
        }

        function Assert-WorkflowMatchesGolden {
            param(
                [Parameter(Mandatory = $true)][string] $WorkflowText,
                [Parameter(Mandatory = $true)][string] $GoldenText,
                [Parameter(Mandatory = $true)][string] $Context
            )

            $actual = ConvertTo-WorkflowLf $WorkflowText
            $expected = ConvertTo-WorkflowLf $GoldenText
            if ($actual -ceq $expected) { return }

            $actualLines = $actual.Split([string[]]@("`n"), [StringSplitOptions]::None)
            $expectedLines = $expected.Split([string[]]@("`n"), [StringSplitOptions]::None)
            $lineCount = [Math]::Max($actualLines.Count, $expectedLines.Count)
            for ($index = 0; $index -lt $lineCount; $index++) {
                $actualLine = if ($index -lt $actualLines.Count) { "'$($actualLines[$index])'" } else { '<end-of-file>' }
                $expectedLine = if ($index -lt $expectedLines.Count) { "'$($expectedLines[$index])'" } else { '<end-of-file>' }
                if ($actualLine -cne $expectedLine) {
                    throw "$Context differs from its complete-file golden at line $($index + 1). Expected: $expectedLine Actual: $actualLine"
                }
            }
            throw "$Context differs from its complete-file golden."
        }

        $script:WindowsCoreWorkflowGoldenPath = Join-Path $script:RepositoryRoot 'tests/golden/pr8-powershell-validation.yml.golden'
        $script:WindowsInstallSmokeWorkflowGoldenPath = Join-Path $script:RepositoryRoot 'tests/golden/syp101-production-smoke.yml.golden'
        $script:UnixCoreWorkflowGoldenPath = Join-Path $script:RepositoryRoot 'tests/golden/unix-core.yml.golden'
        $script:WindowsCoreWorkflowGolden = Get-Content -Raw -Encoding UTF8 -LiteralPath $script:WindowsCoreWorkflowGoldenPath
        $script:WindowsInstallSmokeWorkflowGolden = Get-Content -Raw -Encoding UTF8 -LiteralPath $script:WindowsInstallSmokeWorkflowGoldenPath
        $script:UnixCoreWorkflowGolden = Get-Content -Raw -Encoding UTF8 -LiteralPath $script:UnixCoreWorkflowGoldenPath

        function Assert-WindowsCoreWorkflowContract {
            param([Parameter(Mandatory = $true)][string] $WorkflowText)
            Assert-WorkflowMatchesGolden -WorkflowText $WorkflowText -GoldenText $script:WindowsCoreWorkflowGolden -Context 'Windows Core workflow'
        }

        function Assert-WindowsInstallSmokeWorkflowContract {
            param([Parameter(Mandatory = $true)][string] $WorkflowText)
            Assert-WorkflowMatchesGolden -WorkflowText $WorkflowText -GoldenText $script:WindowsInstallSmokeWorkflowGolden -Context 'Windows Install Smoke workflow'
        }

        function Assert-UnixCoreWorkflowContract {
            param([Parameter(Mandatory = $true)][string] $WorkflowText)
            Assert-WorkflowMatchesGolden -WorkflowText $WorkflowText -GoldenText $script:UnixCoreWorkflowGolden -Context 'Unix Core workflow'
        }

        function Get-GitHubArtifactWorkflowStructure {
            param([Parameter(Mandatory = $true)][string] $WorkflowText)

            $lines = (ConvertTo-WorkflowLf $WorkflowText).Split([string[]]@("`n"), [StringSplitOptions]::None)
            $jobsIndex = @(
                for ($index = 0; $index -lt $lines.Count; $index++) {
                    if ($lines[$index] -ceq 'jobs:') { $index }
                }
            )
            if ($jobsIndex.Count -ne 1) { throw "Expected exactly one top-level jobs mapping; found $($jobsIndex.Count)." }

            $jobStarts = @(
                for ($index = $jobsIndex[0] + 1; $index -lt $lines.Count; $index++) {
                    if ($lines[$index] -match '^  (?<id>[a-zA-Z0-9][a-zA-Z0-9_-]*):\s*$') {
                        [pscustomobject]@{ Id = [string]$Matches['id']; LineIndex = $index }
                    }
                }
            )
            if ($jobStarts.Count -eq 0) { throw 'The workflow jobs mapping contains no jobs.' }

            $uploads = @()
            $downloads = @()
            for ($jobIndex = 0; $jobIndex -lt $jobStarts.Count; $jobIndex++) {
                $job = $jobStarts[$jobIndex]
                $jobEnd = if ($jobIndex + 1 -lt $jobStarts.Count) { $jobStarts[$jobIndex + 1].LineIndex } else { $lines.Count }
                $stepsIndexes = @(
                    for ($index = $job.LineIndex + 1; $index -lt $jobEnd; $index++) {
                        if ($lines[$index] -ceq '    steps:') { $index }
                    }
                )
                if ($stepsIndexes.Count -ne 1) { throw "Job '$($job.Id)' must contain exactly one steps sequence; found $($stepsIndexes.Count)." }

                $stepStarts = @(
                    for ($index = $stepsIndexes[0] + 1; $index -lt $jobEnd; $index++) {
                        if ($lines[$index] -match '^      - (?<key>[a-zA-Z0-9_-]+):\s*(?<value>.*)$') {
                            [pscustomobject]@{ LineIndex = $index; Key = [string]$Matches['key']; Value = [string]$Matches['value'] }
                        }
                    }
                )
                for ($stepIndex = 0; $stepIndex -lt $stepStarts.Count; $stepIndex++) {
                    $step = $stepStarts[$stepIndex]
                    $stepEnd = if ($stepIndex + 1 -lt $stepStarts.Count) { $stepStarts[$stepIndex + 1].LineIndex } else { $jobEnd }
                    $stepName = if ($step.Key -ceq 'name') { $step.Value } else { $null }
                    $uses = if ($step.Key -ceq 'uses') { $step.Value } else { $null }
                    $with = [ordered]@{}
                    $withLineIndexes = @{}
                    $insideWith = $false
                    for ($index = $step.LineIndex + 1; $index -lt $stepEnd; $index++) {
                        if ($lines[$index] -match '^        name:\s*(?<value>.*)$') { $stepName = [string]$Matches['value']; continue }
                        if ($lines[$index] -match '^        uses:\s*(?<value>.*)$') { $uses = [string]$Matches['value']; continue }
                        if ($lines[$index] -ceq '        with:') { $insideWith = $true; continue }
                        if ($insideWith -and $lines[$index] -match '^          (?<key>[a-zA-Z0-9_-]+):\s*(?<value>.*)$') {
                            $key = [string]$Matches['key']
                            $with[$key] = [string]$Matches['value']
                            $withLineIndexes[$key] = $index
                            continue
                        }
                        if ($insideWith -and $lines[$index] -match '^        \S') { $insideWith = $false }
                    }

                    if ($uses -match '^actions/upload-artifact@') {
                        if (-not $with.Contains('name') -or [string]::IsNullOrWhiteSpace([string]$with['name'])) {
                            throw "Artifact upload step '$stepName' in job '$($job.Id)' must declare with.name."
                        }
                        $retentionDays = $null
                        if ($with.Contains('retention-days')) {
                            $parsedRetention = 0
                            if (-not [int]::TryParse([string]$with['retention-days'], [ref]$parsedRetention)) {
                                throw "Artifact upload '$($with['name'])' in job '$($job.Id)' has a non-integer retention-days value."
                            }
                            $retentionDays = $parsedRetention
                        }
                        $uploads += [pscustomobject]@{
                            JobId = [string]$job.Id
                            StepName = [string]$stepName
                            Name = [string]$with['name']
                            RetentionDays = $retentionDays
                            RetentionLineIndex = if ($withLineIndexes.ContainsKey('retention-days')) { [int]$withLineIndexes['retention-days'] } else { -1 }
                        }
                    } elseif ($uses -match '^actions/download-artifact@') {
                        $selectorKeys = @(@('name', 'pattern') | Where-Object { $with.Contains($_) -and -not [string]::IsNullOrWhiteSpace([string]$with[$_]) })
                        if ($selectorKeys.Count -ne 1) {
                            throw "Artifact download step '$stepName' in job '$($job.Id)' must declare exactly one of with.name or with.pattern."
                        }
                        $selectorKey = [string]$selectorKeys[0]
                        $downloads += [pscustomobject]@{
                            JobId = [string]$job.Id
                            StepName = [string]$stepName
                            SelectorType = $selectorKey
                            Selector = [string]$with[$selectorKey]
                        }
                    }
                }
            }

            return [pscustomobject]@{ Uploads = @($uploads); Downloads = @($downloads); Lines = $lines }
        }

        function Test-GitHubArtifactSelectorMatch {
            param(
                [Parameter(Mandatory = $true)][string] $ArtifactName,
                [Parameter(Mandatory = $true)][string] $SelectorType,
                [Parameter(Mandatory = $true)][string] $Selector
            )

            if ($SelectorType -ceq 'name') { return $ArtifactName -ceq $Selector }
            if ($SelectorType -cne 'pattern') { throw "Unsupported artifact selector type '$SelectorType'." }
            $pattern = '^' + [regex]::Escape($Selector).Replace('\*', '.*').Replace('\?', '.') + '$'
            return [regex]::IsMatch($ArtifactName, $pattern, [Text.RegularExpressions.RegexOptions]::CultureInvariant)
        }

        function Get-GitHubConsumedArtifactUploads {
            param([Parameter(Mandatory = $true)] $Structure)

            return @(
                foreach ($upload in @($Structure.Uploads)) {
                    $consumers = @($Structure.Downloads | Where-Object {
                        $_.JobId -cne $upload.JobId -and
                        (Test-GitHubArtifactSelectorMatch -ArtifactName $upload.Name -SelectorType $_.SelectorType -Selector $_.Selector)
                    })
                    if ($consumers.Count -gt 0) {
                        [pscustomobject]@{ Upload = $upload; Consumers = $consumers }
                    }
                }
            )
        }

        function Assert-ConsumedArtifactRetention {
            param([Parameter(Mandatory = $true)] $Structure)

            foreach ($entry in @(Get-GitHubConsumedArtifactUploads -Structure $Structure)) {
                if ($null -ne $entry.Upload.RetentionDays -and [int]$entry.Upload.RetentionDays -lt 30) {
                    throw "Artifact '$($entry.Upload.Name)' from job '$($entry.Upload.JobId)' is consumed by another job and must retain evidence for at least 30 days or use the repository default."
                }
            }
        }

        function Assert-RequiredCheckNameContract {
            param(
                [Parameter(Mandatory = $true)][string] $WindowsCoreText,
                [Parameter(Mandatory = $true)][string] $WindowsInstallSmokeText
            )

            $combined = (ConvertTo-WorkflowLf $WindowsCoreText) + "`n" + (ConvertTo-WorkflowLf $WindowsInstallSmokeText)
            if ([regex]::Matches($combined, '(?m)^    name: Windows Core$').Count -ne 1) {
                throw 'The required check job name Windows Core must occur exactly once.'
            }
            if ([regex]::Matches($combined, '(?m)^    name: Windows Install Smoke$').Count -ne 1) {
                throw 'The required check job name Windows Install Smoke must occur exactly once.'
            }
        }

        function New-ConsumerEntryPointFixture {
            param([Parameter(Mandatory = $true)][string] $Root)

            [void](New-Item -ItemType Directory -Path $Root -Force)
            Write-TestUtf8File -Path (Join-Path $Root 'scripts/Validate.ps1') -Text "Write-Output 'canonical validation'`n"
            Write-TestUtf8File -Path (Join-Path $Root '.github/workflows/validate.yml') -Text @'
name: Canonical validation
on:
  pull_request:
    branches:
      - main
jobs:
  canonical-validation:
    steps:
      - run: ./scripts/Validate.ps1
'@
        }
    }

    # Scenario: A workflow checkout is changed back to a mutable tag or leaves its token in Git config.
    # Purpose: Bind every production and authority checkout to the reviewed action commit without ambient credentials.
    It 'UnitT10_pins_every_checkout_and_disables_persisted_credentials' {
        foreach ($entry in $script:WorkflowExpectations.GetEnumerator()) {
            $path = Join-Path $script:RepositoryRoot ([string]$entry.Key)
            Assert-True (Test-Path -LiteralPath $path -PathType Leaf) "Missing workflow '$($entry.Key)'."
            $workflow = Get-Content -Raw -Encoding UTF8 -LiteralPath $path
            $checkoutPattern = "actions/checkout@$($script:CheckoutSha)\s+# v7"
            Assert-Equal ([regex]::Matches($workflow, $checkoutPattern)).Count ([int]$entry.Value) "Every checkout in '$($entry.Key)' must use the reviewed immutable v7 commit."
            Assert-Equal ([regex]::Matches($workflow, 'persist-credentials:\s*false')).Count ([int]$entry.Value) "Every checkout in '$($entry.Key)' must disable persisted credentials."
            Assert-NotMatch $workflow 'actions/checkout@v[0-9]+' "Workflow '$($entry.Key)' must not use a mutable checkout tag."
        }
        $requiredPath = Join-Path $script:RepositoryRoot '.github/workflows/pr8-powershell-validation.yml'
        $required = Get-Content -Raw -Encoding UTF8 -LiteralPath $requiredPath
        Assert-Equal ([regex]::Matches($required, 'Import-Module \$pester\.Path -Force')).Count 0 'Core must leave module execution inside the bounded child executor.'
        Assert-Equal ([regex]::Matches($required, '& ./scripts/Invoke-PesterShardProcess\.ps1 @executorArguments')).Count 1 'Core must run the retained Pester difference through the bounded executor once.'
        $setup = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot '.github/actions/runner-prerequisites/action.yml')
        $unixSetup = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'scripts/ci/Install-PowerShell.sh')
        $windowsSetup = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'scripts/ci/Install-PowerShell.ps1')
        $verify = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'scripts/ci/Initialize-Runner.ps1')
        Assert-Equal ([regex]::Matches($setup, 'actions/cache@55cc8345863c7cc4c66a329aec7e433d2d1c52a9\s+# v6\.1\.0')).Count 1 'Runner setup must use the reviewed cache action commit.'
        $windowsBootstrap = @'
    - name: Provision pinned PowerShell on Windows
      if: runner.os == 'Windows'
      shell: cmd
      run: |
        "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "%GITHUB_ACTION_PATH%\..\..\..\scripts\ci\Install-PowerShell.ps1"
        exit /b %ERRORLEVEL%
'@
        Assert-True (ConvertTo-WorkflowLf $setup).Contains((ConvertTo-WorkflowLf $windowsBootstrap)) 'Windows bootstrap must launch the inbox PowerShell by absolute path and propagate its exit status.'
        Assert-Match $unixSetup 'verify "\$download"\s+mv -f "\$download" "\$archive"' 'Unix setup must verify downloaded bytes before cache publication.'
        Assert-Match $unixSetup '!\s+verify "\$archive"' 'Unix setup must reverify restored bytes before use.'
        Assert-Match $windowsSetup 'Get-FileHash -LiteralPath \$download -Algorithm SHA256' 'Windows setup must verify downloaded bytes before cache publication.'
        Assert-Match $windowsSetup 'Get-FileHash -LiteralPath \$archive -Algorithm SHA256' 'Windows setup must reverify restored bytes before use.'
        Assert-Match $verify 'MainModule\.FileName' 'Runner setup must verify the actual step shell executable.'
        Assert-Match $unixSetup 'chmod u\+x "\$install/pwsh"' 'Unix setup must use a portable chmod invocation on the absolute runtime path.'
        Assert-NotMatch $setup 'continue-on-error' 'Runner setup must fail the job when provisioning fails.'
    }

    # Scenario: A pull request contains only excluded edits, or one upstream result differs from that skip case.
    # Purpose: Preserve both platform checks and bypass strict evidence validation only for the intentional skip.
    It 'UnitT11_preserves_the_Unix_Core_path_skip_boundaries' {
        $unix = ConvertTo-WorkflowLf (Get-Content -Raw -Encoding UTF8 (Join-Path $script:RepositoryRoot '.github/workflows/unix-core.yml'))
        Assert-Match $unix '(?m)^on:\n  push:\n    branches:\n      - main\n  pull_request:\n    branches:\n      - main\n  workflow_dispatch:\n\n' 'Unix Core must trigger for every main PR and push and allow manual runs.'
        Assert-Match $unix '(?m)^      relevant: \$\{\{ steps\.scope\.outputs\.relevant \}\}$' 'The changes job must publish its scope.'
        Assert-Match $unix '(?m)^          SYP_UNIX_BASE_SHA: \$\{\{ github\.event\.pull_request\.base\.sha \}\}$' 'The PR base must pass through the environment.'
        Assert-Match $unix '(?m)^          & \./scripts/Get-UnixCoreChangeScope\.ps1 -EventName \$env:GITHUB_EVENT_NAME -BaseSha \$env:SYP_UNIX_BASE_SHA' 'Scope must compare the event base with the checked-out revision.'
        Assert-Match $unix '(?m)^    needs: \[changes\]\n    if: needs\.changes\.outputs\.relevant == ''true''$' 'Planning must run only for relevant changes.'
        Assert-Equal ([regex]::Matches($unix, '(?m)^    needs: \[changes, plan\]\n    if: needs\.changes\.outputs\.relevant == ''true''$')).Count 2 'Authority and Pester must require relevant changes and a successful plan.'
        Assert-Match $unix '(?m)^    needs: \[changes, plan, authority, pester\]\n    if: always\(\)$' 'Both aggregate checks must run even when dependencies skip or fail.'
        Assert-Match $unix '(?m)^          if \(\$env:SYP_CHANGES_RESULT -cne ''success''\) \{\n            throw ' 'An unsuccessful changes job must fail the aggregate.'
        $skipCondition = @'
          $skip = $env:SYP_UNIX_RELEVANT -ceq 'false' -and
            $env:SYP_PLAN_RESULT -ceq 'skipped' -and
            $env:SYP_AUTHORITY_RESULT -ceq 'skipped' -and
            $env:SYP_PESTER_RESULT -ceq 'skipped'
'@
        Assert-True $unix.Contains((ConvertTo-WorkflowLf $skipCondition)) 'Only an irrelevant PR with all three jobs skipped may bypass validation.'
        foreach ($download in @(
            @{ Step = 'Download Unix Core plan'; Job = 'plan' },
            @{ Step = 'Download Unix Core shard evidence'; Job = 'pester' },
            @{ Step = 'Download Unix Core authority evidence'; Job = 'authority' }
        )) {
            $step = [regex]::Escape($download.Step)
            Assert-Match $unix "(?m)^      - name: $step\n        if: steps\.scope\.outputs\.skip != 'true' && needs\.$($download.Job)\.result == 'success'$" 'Each artifact download must preserve its upstream-success guard.'
        }
        Assert-Match $unix '(?m)^      - name: Assert the Unix Core aggregate\n        if: steps\.scope\.outputs\.skip != ''true''$' 'All other cases must run the strict assertion.'
        Assert-Match $unix '(?m)^      - name: Upload Unix Core aggregate evidence\n        if: always\(\) && !cancelled\(\) && steps\.scope\.outputs\.skip != ''true''$' 'An intentional skip must not upload an aggregate artifact.'
        Assert-Match $unix '(?m)^      - name: Fail a cancelled Unix Core aggregate\n        if: cancelled\(\)$' 'Cancellation must retain the explicit failure step.'
    }

    # Scenario: Both required workflows and the non-required Unix Core workflow are compared with reviewable complete-file LF goldens.
    # Purpose: Lock every top-level key, job, step, aggregate, pin and check name without fragment gaps.
    It 'UnitT12_matches_both_complete_required_workflow_golden_contracts' {
        $core = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot '.github/workflows/pr8-powershell-validation.yml')
        $install = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot '.github/workflows/syp101-production-smoke.yml')
        $unix = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot '.github/workflows/unix-core.yml')
        Assert-WindowsCoreWorkflowContract -WorkflowText $core
        Assert-WindowsInstallSmokeWorkflowContract -WorkflowText $install
        Assert-UnixCoreWorkflowContract -WorkflowText $unix
        $unixCrLf = (ConvertTo-WorkflowLf $unix).Replace("`n", "`r`n")
        Assert-UnixCoreWorkflowContract -WorkflowText $unixCrLf
        $unix = ConvertTo-WorkflowLf $unix
        Assert-RequiredCheckNameContract -WindowsCoreText $core -WindowsInstallSmokeText $install
        Assert-Match $unix '(?m)^name: Unix Core \(non-required\)$' 'Unix Core must identify itself as non-required.'
        Assert-Match $unix '(?m)^    name: \$\{\{ matrix\.display \}\} Core shard \$\{\{ matrix\.shard \}\}$' 'Unix Core shard checks must preserve platform and shard names.'
        Assert-Equal ([regex]::Matches($unix, '(?m)^    name: \$\{\{ matrix\.display \}\} Core$')).Count 1 'Unix Core must define one platform aggregate job template.'
        $unixSetup = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'scripts/ci/Install-PowerShell.sh')
        Assert-Match $unixSetup 'DDBC4A2D113BBD46D283CFEDCBCD117A70CAEFD7673F41F2B4E0000BADF103BC' 'Unix Core must bind the reviewed Linux x64 PowerShell hash.'
        Assert-Match $unixSetup '6DF833D094EBAC1C1A74340D7B3437F4AAF5E03CE640484A1C4359F3CE8B3DB1' 'Unix Core must bind the reviewed macOS arm64 PowerShell hash.'
        Assert-Match $unix '(?m)^permissions:\r?\n  contents: read$' 'Unix Core must retain read-only contents permission.'
        Assert-Match $unix 'fail-fast:\s*false' 'Unix Core must allow all platform/file jobs to report.'
        Assert-Match $unix 'timeout-minutes: 150' 'Unix Core shard execution must have a bounded timeout.'
        Assert-NotMatch $unix 'continue-on-error|name: Windows Core|name: Windows Install Smoke|name: Consumer transition probe aggregate' 'Unix Core must not soften failures or collide with required check names.'
        $unixArtifactStructure = Get-GitHubArtifactWorkflowStructure -WorkflowText $unix
        Assert-Equal @($unixArtifactStructure.Uploads).Count 4 'Unix Core must retain plan, authority, shard and aggregate artifact uploads.'
        Assert-Equal @($unixArtifactStructure.Downloads).Count 3 'Unix Core aggregate must consume plan, authority and shard artifacts.'
        foreach ($upload in @($unixArtifactStructure.Uploads)) {
            Assert-True $upload.Name.Contains('${{ github.run_id }}') "Unix Core artifact '$($upload.Name)' must bind the workflow run."
        }
        foreach ($upload in @($unixArtifactStructure.Uploads | Where-Object { $_.Name -notlike '*-aggregate-*' })) {
            Assert-True (-not $upload.Name.Contains('run_attempt')) "Unix Core plan, authority and shard artifact '$($upload.Name)' must remain reusable across attempts when failed jobs alone are rerun."
        }
        foreach ($download in @($unixArtifactStructure.Downloads)) {
            Assert-True (-not $download.Selector.Contains('run_attempt')) "Unix Core artifact selector '$($download.Selector)' must reuse evidence across attempts when failed jobs alone are rerun."
        }
        Assert-Match $unix 'Get-UnixCorePlan\.ps1' 'Unix Core must use the fixed-shard planner.'
        Assert-Match $unix 'Invoke-UnixCoreShard\.ps1' 'Unix Core must use the fixed-shard runner.'
        Assert-Match $unix 'Assert-UnixCoreAggregate\.ps1' 'Unix Core must use the shared aggregate assertion.'
        Assert-Match $unix 'needs\.plan\.outputs\.planRunAttempt' 'Unix Core must propagate the original plan attempt.'
        Assert-Match $unix 'SYP_PESTER_RESULT: \$\{\{ needs\.pester\.result \}\}' 'Unix Core aggregate must receive the upstream per-file matrix result.'
        $unixAggregate = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'scripts/Assert-UnixCoreAggregate.ps1')
        Assert-Match $unixAggregate '\[int64\]\$Attempt -ge \$PlanAttempt -and \[int64\]\$Attempt -le \$CurrentAttempt' 'Unix Core aggregate must accept evidence only from the plan-through-current attempt range.'
        Assert-True (([regex]::Matches($unixAggregate, '\[string\]\$summary\.planSha256 -cne \$actualPlanSha256')).Count -ge 2) 'Unix Core aggregate must bind both shard and per-file summaries to the plan SHA-256.'
        Assert-Match $unixAggregate 'failedTests' 'Unix Core summaries must reject named failing tests.'
        Assert-Match $unixAggregate 'upstream ''\$\(\$upstreamJob\.name\)'' result must be success' 'Unix Core aggregate must fail when any upstream job is not successful.'
    }

    # Scenario: One complete-file required workflow invariant is tampered with in a TestDrive copy.
    # Purpose: Prove every specified top-level, job, step, aggregate, and Install Smoke mutation is rejected.
    It 'UnitT13_rejects_workflow_tampering_<Mutation>' -TestCases @(
        @{ Mutation = 'aggregate-step-if'; Target = 'core' },
        @{ Mutation = 'missing-fixtures-need'; Target = 'core' },
        @{ Mutation = 'softened-always'; Target = 'core' },
        @{ Mutation = 'misbound-authority-result'; Target = 'core' },
        @{ Mutation = 'duplicate-Windows-Core-name'; Target = 'core' },
        @{ Mutation = 'push-paths-filter'; Target = 'core' },
        @{ Mutation = 'authority-bypass-step'; Target = 'core' },
        @{ Mutation = 'pester-appended-step'; Target = 'core' },
        @{ Mutation = 'fixtures-deleted-step'; Target = 'core' },
        @{ Mutation = 'plan-swapped-steps'; Target = 'core' },
        @{ Mutation = 'extra-job'; Target = 'core' },
        @{ Mutation = 'permissions-write'; Target = 'core' },
        @{ Mutation = 'pull-request-target'; Target = 'core' },
        @{ Mutation = 'top-level-env'; Target = 'core' },
        @{ Mutation = 'missing-cancelled-guard'; Target = 'core' },
        @{ Mutation = 'aggregate-upload-always'; Target = 'core' },
        @{ Mutation = 'install-job-name'; Target = 'install' },
        @{ Mutation = 'install-inserted-step'; Target = 'install' }
    ) {
        param($Mutation,$Target)
        $core = ConvertTo-WorkflowLf (Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot '.github/workflows/pr8-powershell-validation.yml'))
        $install = ConvertTo-WorkflowLf (Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot '.github/workflows/syp101-production-smoke.yml'))
        $workflow = if ($Target -ceq 'core') { $core } else { $install }
        switch ($Mutation) {
            'aggregate-step-if' { $tampered = $workflow.Replace("      - name: Assert the Windows Core aggregate`n        shell: pwsh", "      - name: Assert the Windows Core aggregate`n        if: needs.pester.result == 'success'`n        shell: pwsh") }
            'missing-fixtures-need' { $tampered = $workflow.Replace('    needs: [plan, authority, pester, fixtures]', '    needs: [plan, authority, pester]') }
            'softened-always' { $tampered = $workflow.Replace('    if: always()', '    if: ${{ !cancelled() }}') }
            'misbound-authority-result' { $tampered = $workflow.Replace('          NEEDS_AUTHORITY_RESULT: ${{ needs.authority.result }}', '          NEEDS_AUTHORITY_RESULT: ${{ needs.plan.result }}') }
            'duplicate-Windows-Core-name' { $tampered = $workflow.TrimEnd() + "`n`n  duplicate-core:`n    name: Windows Core`n    runs-on: windows-latest`n    steps:`n      - run: exit 1`n" }
            'push-paths-filter' { $tampered = $workflow.Replace("  push:`n    branches:", "  push:`n    paths:`n      - docs/**`n    branches:") }
            'authority-bypass-step' { $tampered = $workflow.Replace("      - name: Run the Standard v1 authority gate", "      - name: Bypass`n        run: exit 0`n`n      - name: Run the Standard v1 authority gate") }
            'pester-appended-step' { $tampered = $workflow.Replace("`n`n  fixtures:", "`n`n      - name: Appended shard step`n        run: exit 0`n`n  fixtures:") }
            'fixtures-deleted-step' { $tampered = [regex]::Replace($workflow, '(?ms)^      - name: Run offline routine semantic fixtures once\n.*?(?=^      - name: Upload Windows Core fixture evidence)', '') }
            'plan-swapped-steps' { $tampered = [regex]::new('(?ms)(^      - name: Checkout\n.*?)(^      - name: Provision CI runner prerequisites\n.*?)(?=^      - name: Calculate the Windows Core plan)').Replace($workflow, '${2}${1}', 1) }
            'extra-job' { $tampered = $workflow.TrimEnd() + "`n`n  extra:`n    name: Extra`n    runs-on: windows-latest`n    steps:`n      - run: exit 0`n" }
            'permissions-write' { $tampered = $workflow.Replace("permissions:`n  contents: read", "permissions:`n  contents: write") }
            'pull-request-target' { $tampered = $workflow.Replace("  workflow_dispatch:", "  pull_request_target:`n  workflow_dispatch:") }
            'top-level-env' { $tampered = $workflow.Replace("`njobs:", "`nenv:`n  BYPASS: true`n`njobs:") }
            'missing-cancelled-guard' { $tampered = [regex]::Replace($workflow, '(?ms)\n      - name: Fail a cancelled Windows Core aggregate\n.*\z', "`n") }
            'aggregate-upload-always' { $tampered = $workflow.Replace('        if: always() && !cancelled()', '        if: always()') }
            'install-job-name' { $tampered = $workflow.Replace('    name: Windows Install Smoke', '    name: Windows Install Smoke changed') }
            'install-inserted-step' { $tampered = $workflow.Replace("      - name: Check production lock", "      - name: Bypass`n        run: exit 0`n`n      - name: Check production lock") }
        }
        $tampered | Should Not Be $workflow
        $copyPath = Join-Path $TestDrive "$Mutation.yml"
        Write-TestUtf8File -Path $copyPath -Text $tampered
        $tamperedCopy = Get-Content -Raw -Encoding UTF8 -LiteralPath $copyPath
        $contractError = $null
        if ($Target -ceq 'core') {
            try { Assert-WindowsCoreWorkflowContract -WorkflowText $tamperedCopy } catch { $contractError = $_ }
        } else {
            try { Assert-WindowsInstallSmokeWorkflowContract -WorkflowText $tamperedCopy } catch { $contractError = $_ }
        }
        $contractError | Should Not Be $null
        $contractError.Exception.Message | Should Match 'line [0-9]+\. Expected: .* Actual: '
    }

    # Scenario: A successful producer job is not rerun after its artifact has expired, while a downstream failed job is rerun within GitHub's 30-day window.
    # Purpose: Keep every cross-job artifact available for the full rerun window without extending retention for terminal evidence.
    It 'UnitT14_requires_cross_job_artifacts_to_survive_the_rerun_window' {
        $coreText = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot '.github/workflows/pr8-powershell-validation.yml')
        $smokeText = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot '.github/workflows/syp101-production-smoke.yml')
        $coreStructure = Get-GitHubArtifactWorkflowStructure -WorkflowText $coreText
        $smokeStructure = Get-GitHubArtifactWorkflowStructure -WorkflowText $smokeText

        Assert-ConsumedArtifactRetention -Structure $coreStructure
        Assert-ConsumedArtifactRetention -Structure $smokeStructure
        @($coreStructure.Uploads).Count | Should Be 5
        @($smokeStructure.Uploads).Count | Should Be 1
        $consumed = @(Get-GitHubConsumedArtifactUploads -Structure $coreStructure)
        @($consumed).Count | Should Be 2
        (@($consumed | ForEach-Object { $_.Upload.Name }) -join '|') | Should Be 'windows-core-plan-${{ github.run_id }}|windows-core-shard-${{ matrix.id }}-${{ github.run_id }}'
        @(Get-GitHubConsumedArtifactUploads -Structure $smokeStructure).Count | Should Be 0

        $tamperedLines = [string[]]@($coreStructure.Lines)
        $retentionLineIndex = [int]$consumed[0].Upload.RetentionLineIndex
        $retentionLineIndex | Should BeGreaterThan -1
        $tamperedLines[$retentionLineIndex] = '          retention-days: 1'
        $tamperedStructure = Get-GitHubArtifactWorkflowStructure -WorkflowText ($tamperedLines -join "`n")
        { Assert-ConsumedArtifactRetention -Structure $tamperedStructure } | Should Throw 'at least 30 days'
    }

    # Scenario: The required workflow fans the suite across retired runtimes and duplicate platforms.
    # Purpose: Keep one Windows Core job, one Windows Install Smoke job, and verified PowerShell provenance.
    It 'UnitT15_ordinary_workflows_use_verified_Windows_PowerShell_only' {
        $workflowDirectory = Join-Path $script:RepositoryRoot '.github/workflows'
        $workflowPaths = @(Get-OrdinaryWorkflowInventory -Paths @(Get-ChildItem -LiteralPath $workflowDirectory -File |
            Where-Object { $_.Extension -in @('.yml', '.yaml') } |
            ForEach-Object { [IO.Path]::GetRelativePath($script:RepositoryRoot, $_.FullName).Replace('\', '/') }))
        Assert-OrdinaryWorkflowInventory -Paths $workflowPaths
        $windowsSetup = Get-Content -Raw -Encoding UTF8 (Join-Path $script:RepositoryRoot 'scripts/ci/Install-PowerShell.ps1')
        $runtimeCheck = Get-Content -Raw -Encoding UTF8 (Join-Path $script:RepositoryRoot 'scripts/ci/Initialize-Runner.ps1')
        Assert-Match $windowsSetup "version = '7\.6\.6'" 'Windows preflight must pin the reviewed latest stable PowerShell release.'
        Assert-Match $windowsSetup '02FE458BE20493FBDF43F61EA20610B811EE6C738AB1676C61B9CFCD1A33C860' 'Windows preflight must verify the reviewed PowerShell ZIP SHA256.'
        Assert-Match $windowsSetup 'Get-FileHash -LiteralPath \$archive -Algorithm SHA256' 'Windows preflight must hash the restored archive before use.'
        Assert-Match $windowsSetup 'Expand-Archive -LiteralPath \$archive' 'Windows preflight must expand the verified portable archive.'
        Assert-Match $windowsSetup 'GITHUB_PATH' 'Windows preflight must put portable pwsh first for later steps.'
        Assert-Match $runtimeCheck 'MainModule\.FileName' 'Preflight must verify the actual shell process executable.'
        Assert-Match $runtimeCheck '\$PSHOME' 'Preflight must verify the active PowerShell home.'
        Assert-Match $runtimeCheck '\$PSVersionTable\.PSVersion' 'Preflight must verify the active runtime version.'
        $pullRequestWorkflows = New-Object 'System.Collections.Generic.List[string]'
        $pullRequestJobNames = New-Object 'System.Collections.Generic.List[string]'
        foreach ($relativePath in $workflowPaths) {
            $workflow = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot $relativePath)
            $pullEvent = if ($relativePath -ceq '.github/workflows/syp86-production-lock.yml') { 'pull_request_target' } else { 'pull_request' }
            if ([regex]::IsMatch($workflow, "(?m)^  ${pullEvent}:\s*$")) {
                $pullRequestWorkflows.Add($relativePath)
                $jobsBlock = [regex]::Match($workflow, '(?ms)^jobs:\r?\n(?<block>.*)\z')
                Assert-True $jobsBlock.Success "Workflow '$relativePath' must define its jobs block."
                $jobMatches = [regex]::Matches($jobsBlock.Groups['block'].Value, '(?m)^  ([a-z][a-z0-9-]*):\s*$')
                if ($relativePath -ceq '.github/workflows/pr8-powershell-validation.yml') {
                    $pullRequestJobNames.Add('windows-core')
                } elseif($relativePath -in @('.github/workflows/skill-tools-path-patch.yml')) {
                    Assert-Equal $jobMatches.Count 2 "The three-platform probe '$relativePath' must contain one matrix leg and one aggregate job."
                } elseif($relativePath -ceq '.github/workflows/unix-core.yml') {
                    Assert-Equal $jobMatches.Count 5 'Unix Core must contain changes, plan, authority, shard Pester and aggregate jobs.'
                } elseif($relativePath -ceq '.github/workflows/syp86-production-lock.yml') {
                    Assert-Equal $jobMatches.Count 1 'The production lock diagnostic must contain exactly one job.'
                    Assert-Equal $jobMatches[0].Groups[1].Value 'validate-lock' 'The production lock diagnostic must retain its own job.'
                } else {
                    Assert-Equal $jobMatches.Count 1 "Ordinary pull-request workflow '$relativePath' must have exactly one job."
                    $pullRequestJobNames.Add($jobMatches[0].Groups[1].Value)
                }
            }
            Assert-NotMatch $workflow 'windows-powershell-51|PowerShell 5\.1|Pester 3\.4\.0|shell:\s*powershell|shell:\s*bash' "Workflow '$relativePath' must not retain a retired PowerShell 5.1 lane."
            Assert-NotMatch $workflow '(?ms)^\s*&\s+\./scripts/[^\r\n]+\.ps1[^\r\n]*\r?\n\s*if\s*\(\s*\$LASTEXITCODE' "Workflow '$relativePath' must use PowerShell success state or exceptions after PowerShell script calls, not a stale native exit code."
            Assert-NotMatch $workflow 'Get-Module Pester -ListAvailable -Name Pester' "Workflow '$relativePath' must not pass Pester both positionally and through -Name."
            Assert-Match $workflow '(?m)^        uses: \./(?:authority-source/)?\.github/actions/runner-prerequisites\r?$' "Workflow '$relativePath' must provision the verified PowerShell runtime through the shared preflight."
            if($relativePath -in @('.github/workflows/skill-tools-path-patch.yml')){
                Assert-Match $workflow '(?s)windows-latest.*ubuntu-latest.*macos-latest' "The three-platform probe '$relativePath' must retain all three platform rows."
                $expectedDriver = 'tests/Invoke-SkillToolsPathPatchProbe\.ps1'
                Assert-Match $workflow $expectedDriver "The three-platform probe '$relativePath' must use its shared local/CI driver."
                continue
            }
            if($relativePath -ceq '.github/workflows/unix-core.yml'){
                Assert-Match $workflow '(?s)ubuntu-latest.*macos-latest' 'Unix Core must retain Linux and macOS runner rows.'
                $aggregateJob = [regex]::Match($workflow, '(?ms)^  aggregate:\r?\n.*?(?=^  [a-z][a-z0-9-]*:\s*$|\z)')
                Assert-True $aggregateJob.Success 'Unix Core must define its aggregate job.'
                Assert-Match $aggregateJob.Value '(?m)^    runs-on: ubuntu-latest\r?$' 'Unix Core aggregate must run on Ubuntu.'
                Assert-NotMatch $aggregateJob.Value 'macos-latest|matrix\.runner|osx-arm64' 'Unix Core aggregate must not require a macOS runner or asset.'
                Assert-Match $workflow '(?m)^  (push|pull_request|workflow_dispatch):' 'Unix Core must retain normal and manual triggers.'
                Assert-Match $workflow 'Invoke-UnixCoreShard\.ps1' 'Unix Core must use the bounded fixed-shard executor.'
                Assert-Match $workflow '(?s)Linux.*macOS|display=''Linux''.*display=''macOS''' 'Unix Core must plan both reviewed platforms.'
                continue
            }
            Assert-NotMatch $workflow 'runs-on:\s*ubuntu-latest' "Ordinary workflow '$relativePath' must not add a Linux CI lane."
            Assert-Match $workflow 'runs-on:\s*windows-latest' "Workflow '$relativePath' must run on Windows."
            if ($relativePath -cne '.github/workflows/standards-conformance.yml' -and $relativePath -cne '.github/workflows/pr8-powershell-validation.yml') {
                Assert-NotMatch $workflow '(?m)^\s+matrix:\s*$' "Ordinary workflow '$relativePath' must not add a platform matrix during the P5.6 diagnostic phase."
                Assert-NotMatch $workflow 'runs-on:\s*\$\{\{' "Ordinary workflow '$relativePath' must retain a fixed Windows runner during the P5.6 diagnostic phase."
                $runnerValues = @([regex]::Matches($workflow, '(?m)^\s+runs-on:\s*([^\r\n]+)\s*$') | ForEach-Object { $_.Groups[1].Value.Trim() })
                Assert-Equal $runnerValues.Count 1 "Ordinary workflow '$relativePath' must retain exactly one Windows job."
                Assert-Equal (@($runnerValues | Where-Object { $_ -cne 'windows-latest' }).Count) 0 "Ordinary workflow '$relativePath' may use only windows-latest."
            }
        }
        Assert-Equal $pullRequestWorkflows.Count 5 'Core, Install Smoke, the production lock diagnostic, Skill Tools probe, and Unix Core must verify ordinary pull requests.'
        $expectedPullRequestWorkflows = @(
            '.github/workflows/pr8-powershell-validation.yml',
            '.github/workflows/skill-tools-path-patch.yml',
            '.github/workflows/syp101-production-smoke.yml',
            '.github/workflows/syp86-production-lock.yml',
            '.github/workflows/unix-core.yml'
        )
        Assert-Equal (($pullRequestWorkflows.ToArray() | Sort-Object) -join '|') (($expectedPullRequestWorkflows | Sort-Object) -join '|') 'Only the two required Windows workflows and the three reviewed non-required workflows may add ordinary pull-request jobs.'
        $expectedPullRequestJobNames = @('windows-core', 'windows-install-smoke')
        Assert-Equal (($pullRequestJobNames.ToArray() | Sort-Object) -join '|') (($expectedPullRequestJobNames | Sort-Object) -join '|') 'Ordinary pull-request CI must aggregate to exactly Windows Core and Windows Install Smoke.'

        $smoke = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot '.github/workflows/syp101-production-smoke.yml')
        $executor = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'scripts/Invoke-PesterShardProcess.ps1')
        $smokeJobsBlock = [regex]::Match($smoke, '(?ms)^jobs:\r?\n(?<block>.*)\z')
        Assert-True $smokeJobsBlock.Success 'SYP101 must define its jobs block.'
        $smokeJobs = [regex]::Matches($smokeJobsBlock.Groups['block'].Value, '(?m)^  ([a-z][a-z0-9-]*):\s*$')
        Assert-Equal $smokeJobs.Count 1 'SYP101 must have one retained normal CI job.'
        Assert-Equal $smokeJobs[0].Groups[1].Value 'windows-install-smoke' 'The sole SYP101 job must be Windows Install Smoke.'
        $allWorkflowText=($workflowPaths|ForEach-Object{Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot $_)}) -join "`n"
        Assert-Equal ([regex]::Matches($allWorkflowText,'(?m)^    name:\s*Windows Core\s*$')).Count 1 'Exactly one workflow job may publish the Windows Core required context.'
        Assert-Equal ([regex]::Matches($allWorkflowText,'(?m)^    name:\s*Windows Install Smoke\s*$')).Count 1 'Exactly one workflow job may publish the Windows Install Smoke required context.'
        Assert-NotMatch $smoke '(?m)^\s+needs:' 'Windows Install Smoke must not depend on a retired job.'
        Assert-Match $executor "ValidateSet\('4\.10\.1'\)" 'The bounded executor must retire the Pester 3.4/Windows PowerShell 5.1 lane.'
        Assert-Match $executor 'requires PowerShell 7 Core on Windows, Linux or macOS' 'The bounded executor must require a supported Core host.'
        Assert-Match $executor 'Start-PlatformOwnedProcess -ExecutableLease' 'P3 must own launch and executable identity.'
        Assert-Match $executor 'Stop-PlatformOwnedProcess -Lease' 'P3 must own termination and cleanup.'
        Assert-Match $executor 'manifestSha256 = ''[a-f0-9]{64}''' 'Runtime trust must be bound by the entry point before import.'
        Assert-Match $executor "-Filter '\*\.Tests\.ps1' -File -Recurse" 'Shard discovery must match recursive workflow discovery.'
        Assert-NotMatch $executor 'DllImport|CreateJobObject|AssignProcessToJobObject|Get-CimInstance|Stop-Process|\.Kill\(|setsid|ProcessStartInfo' 'The shard must not duplicate native containment or discovery backends.'
        Assert-Match $executor 'MainModule\.FileName' 'The bounded child must inherit the verified runner executable.'
        Assert-NotMatch $executor 'PesterShardLinux|Pester 3\.4\.0|Windows PowerShell 5\.1' 'The bounded executor must not retain a duplicated Unix backend or legacy Pester paths.'
        $unixAdoptedDiagnostics = (Get-PesterExecutorFunction -Name 'Get-PesterShardUnixAdoptedProcessDiagnostics').ToString()
        Assert-Equal ([regex]::Matches($executor, '/proc').Count) 2 'The executor may reference /proc only for the bounded adopted-child diagnostic probe.'
        Assert-Equal ([regex]::Matches($unixAdoptedDiagnostics, '/proc').Count) 2 'Both reviewed /proc references must remain inside the adopted-child diagnostic function.'
        Assert-NotMatch $unixAdoptedDiagnostics 'ReadAllBytes|\$matches\b|commandLineAvailable|commandLine\s*=' 'Linux adopted-child diagnostics must neither read an unbounded argv nor shadow the automatic Matches variable nor store argument values.'
        Assert-Match $unixAdoptedDiagnostics '\[byte\[\]\]::new\(4097\)' 'Linux adopted-child diagnostics must bound the actual proc read to one byte beyond the retained limit.'
        Assert-Match $unixAdoptedDiagnostics '\$stream\.Read\(\$buffer, \$totalRead, \$buffer\.Length - \$totalRead\)' 'Linux adopted-child diagnostics must use the bounded buffer for every read.'
        Assert-Match $unixAdoptedDiagnostics 'ConvertTo-PesterShardSanitizedDiagnosticText \$executable' 'Linux adopted-child diagnostics must sanitize the only retained argv value.'
        Assert-Match $unixAdoptedDiagnostics 'argumentCountAvailable = \$argumentCountAvailable\s+argumentCount = \$argumentCount\s+inputTruncated = \$inputTruncated' 'Linux adopted-child diagnostics must retain only executable metadata, an argument count and truncation state.'
        Assert-Match $smoke 'test-syp101-production-smoke\.ps1' 'Install Smoke must keep the real pinned-archive installation and idempotence exercise.'

        $diagnostic = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot '.github/workflows/standards-conformance.yml')
        Assert-Equal ([regex]::Matches($diagnostic, '(?m)^\s+matrix:\s*$')).Count 1 'Standards Conformance must define exactly one matrix.'
        Assert-Equal ([regex]::Matches($diagnostic, '(?m)^\s+- platform:\s*(windows|linux|macos)\s*$')).Count 3 'Standards Conformance must define exactly three reviewed platform rows.'
        foreach ($matrixRow in @(
            "- platform: windows`n            os: windows-latest`n            executable: pwsh.exe",
            "- platform: linux`n            os: ubuntu-latest`n            executable: pwsh",
            "- platform: macos`n            os: macos-latest`n            executable: pwsh"
        )) { Assert-True $diagnostic.Replace("`r`n", "`n").Contains($matrixRow) "Standards Conformance is missing reviewed matrix row '$($matrixRow.Split("`n")[0])'." }
        $unixSetup = Get-Content -Raw -Encoding UTF8 (Join-Path $script:RepositoryRoot 'scripts/ci/Install-PowerShell.sh')
        Assert-Match $windowsSetup 'PowerShell-\$version-win-x64\.zip' 'Diagnostics must use the reviewed Windows x64 archive.'
        Assert-Match $unixSetup '(?s)Linux:X64\).*?asset=powershell-7\.6\.6-linux-x64\.tar\.gz\s+hash=DDBC4A2D113BBD46D283CFEDCBCD117A70CAEFD7673F41F2B4E0000BADF103BC' 'Diagnostics must use the reviewed Linux x64 archive and hash.'
        Assert-Match $unixSetup '(?s)macOS:ARM64\).*?asset=powershell-7\.6\.6-osx-arm64\.tar\.gz\s+hash=6DF833D094EBAC1C1A74340D7B3437F4AAF5E03CE640484A1C4359F3CE8B3DB1' 'Diagnostics must use the reviewed macOS arm64 archive and hash.'
    }

    # Scenario: A temporary probe workflow is present on a probe branch, a pull request, or another ref.
    # Purpose: Exclude only direct probe-*.yml workflow files on refs/heads/probe/* while rejecting every other workflow addition.
    It 'UnitT15a_scopes_temporary_probe_workflow_exclusions_to_probe_branches' {
        $probePath = '.github/workflows/probe-x.yml'
        $originalRef = $env:GITHUB_REF
        try {
            foreach ($ref in @($null, 'refs/pull/1/merge')) {
                if ($null -eq $ref) { Remove-Item Env:GITHUB_REF -ErrorAction SilentlyContinue } else { $env:GITHUB_REF = $ref }
                Assert-Throws -Action {
                    Assert-OrdinaryWorkflowInventory -Paths (Get-OrdinaryWorkflowInventory -Paths ($script:ExpectedOrdinaryWorkflowPaths + $probePath))
                } -Message "Probe workflow was excluded outside a probe branch: $ref"
            }

            $env:GITHUB_REF = 'refs/heads/probe/x'
            Assert-OrdinaryWorkflowInventory -Paths (Get-OrdinaryWorkflowInventory -Paths ($script:ExpectedOrdinaryWorkflowPaths + $probePath))
            foreach ($path in @('.github/workflows/probe-x.yaml', '.github/workflows/sub/probe-x.yml')) {
                Assert-Throws -Action {
                    Assert-OrdinaryWorkflowInventory -Paths (Get-OrdinaryWorkflowInventory -Paths ($script:ExpectedOrdinaryWorkflowPaths + $path))
                } -Message "Non-matching workflow was excluded on a probe branch: $path"
            }
        }
        finally {
            if ($null -eq $originalRef) { Remove-Item Env:GITHUB_REF -ErrorAction SilentlyContinue } else { $env:GITHUB_REF = $originalRef }
        }
    }

    # Scenario: A diagnostic leg is softened or the summary accepts incomplete evidence.
    # Purpose: Keep all three manual platform legs fail-closed without changing required-platform claims.
    It 'UnitT16_standards_conformance_runs_three_platform_diagnostic_legs_and_fails_closed' {
        $diagnostic = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot '.github/workflows/standards-conformance.yml')
        Assert-Match $diagnostic 'fail-fast:\s*false' 'The diagnostic matrix must allow every platform leg to finish.'
        Assert-NotMatch $diagnostic 'continue-on-error|\|\|\s*(true|:)|if:\s*always\(\)' 'Diagnostic failures must not be softened.'
        Assert-Match $diagnostic '(?ms)^  diagnostic-summary:\s*.*?^    needs:\s*diagnostic\s*$.*?^    if:\s*\$\{\{ !cancelled\(\) \}\}\s*$' 'The summary must depend on the diagnostic matrix and run unless cancelled.'
        foreach ($summaryToken in @('windows', 'linux', 'macos', 'GITHUB_RUN_ATTEMPT', 'needs.diagnostic.result', 'legStatus')) {
            Assert-Match $diagnostic ([regex]::Escape($summaryToken)) "The diagnostic summary must inspect '$summaryToken'."
        }
        foreach ($stepId in @('prerequisites', 'parse', 'whitespace', 'authority', 'core', 'syp214', 'offline')) {
            Assert-Match $diagnostic ([regex]::Escape("steps.$stepId.outcome")) "The receipt must capture the '$stepId' outcome."
        }
        Assert-Match $diagnostic '(?m)^      - name: Provision CI runner prerequisites?
        id: prerequisites?$' 'The combined prerequisite outcome must come from the provisioning step.'
        Assert-Equal ([regex]::Matches($diagnostic, "steps\.prerequisites\.outcome == 'success'")).Count 6 'Each diagnostic test step must require successful preflight.'
        Assert-True $diagnostic.Contains("@('authorityResult', 'pesterSummary')") 'The diagnostic summary must require both evidence records.'
        Assert-True $diagnostic.Contains('is missing.') 'The diagnostic summary must report missing required evidence.'
        Assert-True $diagnostic.Contains('Write-Host "::error::$_"') 'The diagnostic summary must emit every failure as a GitHub annotation.'
        Assert-True (-not $diagnostic.Contains('ForEach-Object { Write-Error $_ }')) 'The diagnostic summary must not stop after the first Write-Error.'
        Assert-False $diagnostic.Contains('IsNullOrWhiteSpace([string]$evidenceProperty.Value.sha256)) { continue }') 'The diagnostic summary must not skip evidence records with missing SHA256 values.'
        Assert-True $diagnostic.Contains("@('prerequisites', 'parse', 'whitespace', 'authority', 'core', 'syp214', 'offline')") 'The diagnostic summary must require every diagnostic step outcome.'
        Assert-True $diagnostic.Contains('outcome is') 'The diagnostic summary must report unsuccessful or missing required step outcomes.'
        Assert-Match $diagnostic 'actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333\s+# v8\.0\.2' 'The diagnostic summary must use the reviewed immutable download-artifact action.'
    }
    Context 'SYP325 central validation CI ownership' {
    # Scenario: The written ownership map drifts from the normal authority gate or the manual diagnostic workflow.
    # Purpose: Keep the central runner/resolver/security test owners tied to Windows Core and preserve the existing skip bound.
    It 'UnitT18_binds_the_central_validation_ownership_map_to_windows_core' {
        $standard=Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'docs/standards/skill-repository-standard.md')
        $required=Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot '.github/workflows/pr8-powershell-validation.yml')
        $diagnostic=Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot '.github/workflows/standards-conformance.yml')
        $runner=Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'scripts/Invoke-StandardValidation.ps1')
        $resolver=Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'scripts/Resolve-StandardValidationTool.ps1')
        Assert-Match $standard '12\.3 Central reference implementation ownership and CI' 'The Standard must publish the central implementation ownership map.'
        Assert-Match $standard 'Invoke-StandardValidation\.ps1.*skill-repository-standard\.Tests\.ps1.*standard-validation-runner\.Tests\.ps1.*standard-core-pester-adapter\.Tests\.ps1' 'The Standard must map the runner and report owner to its regression paths.'
        Assert-Match $standard 'Resolve-StandardValidationTool\.ps1.*standard-validation-resolver-hardening\.Tests\.ps1' 'The Standard must map the tool resolver to its hardening regression.'
        Assert-Match $standard 'Invoke-StandardAuthorityGate\.ps1.*validation-security-gate\.json.*skill-repository-workflows\.Tests\.ps1' 'The Standard must map authority/security ownership to policy and workflow regressions.'
        foreach($boundary in @('The protected source layer contains the approved reader, repository identity binding and authority-published workflow templates', 'Repository-local readers are replaced by the authority consumer gate', 'consumer/legacy-migration.json', 'complete discovered test tree', 'A pin or immutable version update alone MUST NOT transfer ownership', 'Source-copy equivalence or removal is deferred to downstream adoption', 'normal required three-platform Core CI gate', 'Historically, the Code trial protected a repository-local reader set')) {
            if(-not $standard.Contains($boundary)){throw "The ownership map is missing the source-reader or adoption boundary '$boundary'."}
        }
        . (Join-Path $script:RepositoryRoot 'scripts/Get-WindowsCorePlan.ps1') -DefineFunctionsOnly
        $skipRoot = Join-Path $TestDrive 'skip-inventory-contract'
        $skipDirectory = Join-Path $skipRoot 'docs/standards'
        [IO.Directory]::CreateDirectory($skipDirectory) | Out-Null
        Copy-Item -LiteralPath (Join-Path $script:RepositoryRoot 'docs/standards/core-test-skip-inventory.json') -Destination (Join-Path $skipDirectory 'core-test-skip-inventory.json')
        $reviewedSkips = @(Get-WindowsCoreSkipInventory -Root $skipRoot)
        $reviewedSkips.Count | Should Be 5
        $actualPlan = Get-WindowsCorePlan -Root $script:RepositoryRoot -ShardWeightsPath (Join-Path $script:RepositoryRoot 'tests/windows-core-shard-weights.json') -WorkflowRunId 'workflow-contract' -WorkflowRunAttempt 1
        foreach ($identifier in $reviewedSkips) {
            @($actualPlan.Plan.selectedTestFiles) -ccontains (($identifier -split '::',2)[0]) | Should Be $true
        }
        $inventoryPath = Join-Path $skipDirectory 'core-test-skip-inventory.json'
        $inventory = Get-Content -Raw -Encoding UTF8 -LiteralPath $inventoryPath | ConvertFrom-Json
        $inventory.platforms.windows.expectedSkippedTests = @($inventory.platforms.windows.expectedSkippedTests | Select-Object -First 4)
        [IO.File]::WriteAllText($inventoryPath, ($inventory | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
        { Get-WindowsCoreSkipInventory -Root $skipRoot } | Should Throw 'exactly five unique'
        Assert-Match $required 'Invoke-StandardAuthorityGate\.ps1' 'Windows Core must run the required authority gate.'
        Assert-Match $required '\$\{\{ runner\.temp \}\}/syp325-source-scope-\*/\*\*/\*\.json' 'Windows Core must upload task-run-owned SYP325 measurement evidence from runner.temp.'
        Assert-Match $required '\$\{\{ runner\.temp \}\}/windows-core/authority-result\.json' 'Windows Core must upload the normal authority gate result.'
        Assert-Match $diagnostic '(?m)^  workflow_dispatch:\s*$' 'Standards Conformance must remain an on-demand diagnostic.'
        Assert-NotMatch $diagnostic '(?m)^  (pull_request|push):\s*$' 'The manual diagnostic must not be described as the required normal CI gate.'
        Assert-Match $runner '(?s)\^STANDARD_VALIDATION_\[A-Za-z0-9_\]\+\$.*outside the runner namespace' 'The runner must continue accepting only its namespaced child environment.'
        Assert-Match $resolver '(?s)STANDARD_VALIDATION_GITHUB_API_TOKEN.*GITHUB_TOKEN.*GH_TOKEN.*SetEnvironmentVariable' 'The resolver must consume the runner token namespace and clear every GitHub token alias.'
        Assert-Match $resolver "Host -cne 'api\.github\.com'.*continue" 'Authorization must be stripped from every non-api.github.com request.'
    }
    }
    # Scenario: A new discovered Pester file is added while the isolated-file set remains stable.
    # Purpose: Prove the pure planner assigns every path exactly once, preserves exact coverage across logical partitions, and rejects duplicate or missing inventory entries.
    It 'UnitT16_plans_dynamic_inventory_with_exact_four_partition_coverage' {
        $plannerScript = Get-PesterExecutorFunction -Name 'New-PesterShardPlan'
        . $plannerScript

        $isolatedNames = @('standard-validation-runner.Tests.ps1', 'syp101-production-smoke-contract.Tests.ps1')
        $newBindingTest = Join-Path 'inventory-root' 'standard-entry-point-binding.Tests.ps1'
        $allTestPaths = @(
            (Join-Path 'inventory-root' 'standard-validation-runner.Tests.ps1')
            (Join-Path 'inventory-root' 'syp101-production-smoke-contract.Tests.ps1')
            (Join-Path 'inventory-root' 'bulk-alpha.Tests.ps1')
            (Join-Path 'inventory-root' 'bulk-omega.Tests.ps1')
            $newBindingTest
        )
        $plan = @(New-PesterShardPlan -AllTestPaths $allTestPaths -IsolatedTestFileNames $isolatedNames -BulkShardSize 1)
        $plannedPaths = New-Object 'System.Collections.Generic.List[string]'
        foreach ($shard in $plan) { foreach ($path in @($shard.Paths)) { $plannedPaths.Add([string]$path) } }
        Assert-Equal $plannedPaths.Count $allTestPaths.Count 'The isolated and bulk plan must include each discovered path.'
        Assert-Equal @($plannedPaths.ToArray() | Select-Object -Unique).Count $allTestPaths.Count 'A path must appear in exactly one shard.'
        Assert-Equal @($plannedPaths.ToArray() | Where-Object { $_ -ceq $newBindingTest }).Count 1 'The added binding test must be planned exactly once.'
        [string[]]$plannedOrdinal = @($plannedPaths.ToArray())
        [Array]::Sort($plannedOrdinal, [StringComparer]::Ordinal)
        [string[]]$discoveredOrdinal = @($allTestPaths)
        [Array]::Sort($discoveredOrdinal, [StringComparer]::Ordinal)
        Assert-Equal ($plannedOrdinal -join '|') ($discoveredOrdinal -join '|') 'The planner union must equal complete discovery.'

        $partitionedPaths = New-Object 'System.Collections.Generic.List[string]'
        for ($partitionIndex = 0; $partitionIndex -lt 4; $partitionIndex++) {
            for ($shardIndex = 0; $shardIndex -lt $plan.Count; $shardIndex++) {
                if (($shardIndex % 4) -eq $partitionIndex) {
                    foreach ($path in @($plan[$shardIndex].Paths)) { $partitionedPaths.Add([string]$path) }
                }
            }
        }
        Assert-Equal $partitionedPaths.Count $allTestPaths.Count 'The four partitions must retain the complete file inventory.'
        Assert-Equal @($partitionedPaths.ToArray() | Select-Object -Unique).Count $allTestPaths.Count 'The four partitions must assign each discovered file exactly once.'
        [string[]]$partitionedOrdinal = @($partitionedPaths.ToArray())
        [Array]::Sort($partitionedOrdinal, [StringComparer]::Ordinal)
        Assert-Equal ($partitionedOrdinal -join '|') ($discoveredOrdinal -join '|') 'The four-partition union must equal complete discovery.'
        Assert-Equal @($partitionedPaths.ToArray() | Where-Object { $_ -ceq $newBindingTest }).Count 1 'The added binding test must appear in exactly one runtime partition.'

        $duplicatePaths = @($allTestPaths) + @($allTestPaths[2])
        Assert-Throws { New-PesterShardPlan -AllTestPaths $duplicatePaths -IsolatedTestFileNames $isolatedNames -BulkShardSize 1 } 'The planner must reject a duplicate discovered path.'
        $missingIsolatedPaths = @($allTestPaths | Where-Object { (Split-Path -Leaf $_) -cne $isolatedNames[1] })
        Assert-Throws { New-PesterShardPlan -AllTestPaths $missingIsolatedPaths -IsolatedTestFileNames $isolatedNames -BulkShardSize 1 } 'The planner must reject a missing isolated test file.'
    }

    # Scenario: Pester returns shard and aggregate summaries that may be empty, malformed, failed, pending, or skipped.
    # Purpose: Accept truthful typed counts including platform skips, while refusing empty or incomplete results and a fully skipped aggregate.
    It 'UnitT17_rejects_empty_or_untruthful_summary_counts' {
        $assertCountsScript = Get-PesterExecutorFunction -Name 'Assert-PesterShardResultCounts'
        . $assertCountsScript

        $validSummary = [pscustomobject][ordered]@{
            TotalCount = [int]3
            PassedCount = [int]2
            FailedCount = [int]0
            SkippedCount = [int]1
            PendingCount = [int]0
            InconclusiveCount = [int]0
        }
        Assert-PesterShardResultCounts -Summary $validSummary -Context 'shard'
        $allSkippedSummary = [pscustomobject][ordered]@{
            TotalCount = [int]2
            PassedCount = [int]0
            FailedCount = [int]0
            SkippedCount = [int]2
            PendingCount = [int]0
            InconclusiveCount = [int]0
        }
        Assert-PesterShardResultCounts -Summary $allSkippedSummary -Context 'shard'
        Assert-Throws { Assert-PesterShardResultCounts -Summary $allSkippedSummary -Context 'aggregate' } 'An aggregate with no passed tests must be rejected.'

        $zeroSummary = [pscustomobject]@{ TotalCount = 0; PassedCount = 0; FailedCount = 0; SkippedCount = 0; PendingCount = 0; InconclusiveCount = 0 }
        Assert-Throws { Assert-PesterShardResultCounts -Summary $zeroSummary -Context 'shard' } 'A zero-test result must be rejected.'
        $stringSummary = [pscustomobject]@{ TotalCount = '1'; PassedCount = 1; FailedCount = 0; SkippedCount = 0; PendingCount = 0; InconclusiveCount = 0 }
        Assert-Throws { Assert-PesterShardResultCounts -Summary $stringSummary -Context 'shard' } 'A string count must be rejected.'
        $negativeSummary = [pscustomobject]@{ TotalCount = 1; PassedCount = 2; FailedCount = 0; SkippedCount = -1; PendingCount = 0; InconclusiveCount = 0 }
        Assert-Throws { Assert-PesterShardResultCounts -Summary $negativeSummary -Context 'shard' } 'A negative result count must be rejected.'
        foreach ($field in @('FailedCount', 'PendingCount', 'InconclusiveCount')) {
            $badSummary = [ordered]@{ TotalCount = 1; PassedCount = 1; FailedCount = 0; SkippedCount = 0; PendingCount = 0; InconclusiveCount = 0 }
            $badSummary[$field] = [int]1
            Assert-Throws { Assert-PesterShardResultCounts -Summary ([pscustomobject]$badSummary) -Context 'shard' } "A nonzero $field must be rejected."
        }
        $incompleteSummary = [pscustomobject]@{ TotalCount = 2; PassedCount = 1; FailedCount = 0; SkippedCount = 0; PendingCount = 0; InconclusiveCount = 0 }
        Assert-Throws { Assert-PesterShardResultCounts -Summary $incompleteSummary -Context 'shard' } 'Counts that do not cover total results must be rejected.'
    }

    # Scenario: Multiple workflows can silently add required pull-request CI, duplicate the authority gate, or reuse an outdated platform lane.
    # Purpose: Keep Core and Install Smoke as the only required contexts.
    It 'UnitT20_keeps_two_Windows_PR_jobs_and_single_authority_gate' {
        $paths = [ordered]@{
            Core = '.github/workflows/pr8-powershell-validation.yml'
            Standards = '.github/workflows/standards-conformance.yml'
            Smoke = '.github/workflows/syp101-production-smoke.yml'
            Lock = '.github/workflows/syp86-production-lock.yml'
            Maintenance = '.github/workflows/validator-maintenance-producer.yml'
        }
        $workflows = [ordered]@{}
        foreach ($entry in $paths.GetEnumerator()) {
            $workflow = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot $entry.Value)
            $workflows[$entry.Key] = $workflow
            Assert-Match $workflow 'permissions:\s*contents:\s*read' "$($entry.Key) workflow must use read-only repository permissions."
            Assert-NotMatch $workflow 'sourceMergeExceptionProposal|pr12-source-merge-exception-proposal|sourceMergeDecision|pr12-source-merge-adoption' "$($entry.Key) workflow must not route or publish unrelated source-adoption contexts."
            Assert-NotMatch $workflow 'actions/setup-go|STANDARD_GO_RUNTIME_VERSION|STANDARD_GO_COMMAND_PATH|GITHUB_TOKEN' "$($entry.Key) workflow must not restore retired external resolver dependencies."

        }

        $smokeEvents = [regex]::Match($workflows.Smoke, '(?ms)^on:\r?\n(?<block>.*?)(?=^permissions:)').Groups['block'].Value
        $standardsEvents = [regex]::Match($workflows.Standards, '(?ms)^on:\r?\n(?<block>.*?)(?=^permissions:)').Groups['block'].Value
        $lockEvents = [regex]::Match($workflows.Lock, '(?ms)^on:\r?\n(?<block>.*?)(?=^permissions:)').Groups['block'].Value
        $maintenanceEvents = [regex]::Match($workflows.Maintenance, '(?ms)^on:\r?\n(?<block>.*?)(?=^permissions:)').Groups['block'].Value
        foreach ($pair in @(
            @{ Name='Smoke'; Events=$smokeEvents; PullEvent='pull_request'; LockStep='Check production lock' },
            @{ Name='Lock'; Events=$lockEvents; PullEvent='pull_request_target'; LockStep='Validate checked-in lock' }
        )) {
            $pullRequest = [regex]::Match($pair.Events, ("(?ms)^  $($pair.PullEvent):\r?\n(?<block>.*?)(?=^  [a-z_]+:\s*$|\z)"))
            $push = [regex]::Match($pair.Events, '(?ms)^  push:\r?\n(?<block>.*?)(?=^  [a-z_]+:\s*$|\z)')
            Assert-True $pullRequest.Success "$($pair.Name) must verify pull requests targeting main."
            Assert-True $push.Success "$($pair.Name) must run on its configured push branches."
            Assert-Match $push.Groups['block'].Value '(?m)^\s*-\s*main\s*$' "$($pair.Name) must cover main pushes."
            Assert-NotMatch $push.Groups['block'].Value '(?m)^\s+paths(-ignore)?:\s*$' "$($pair.Name) must check push endpoints even when the final diff has no Lock changes."
            Assert-Match $pullRequest.Groups['block'].Value '(?m)^\s*branches:\s*$' "$($pair.Name) pull requests must remain branch scoped."
            Assert-Match $pullRequest.Groups['block'].Value '(?m)^\s*-\s*main\s*$' "$($pair.Name) must cover main pull requests."
            Assert-NotMatch $pullRequest.Groups['block'].Value '(?m)^\s+paths(-ignore)?:\s*$' "$($pair.Name) must not filter the ordinary PR check."
            Assert-Match $workflows[$pair.Name] 'runs-on:\s*windows-latest' "$($pair.Name) must use Windows."
            Assert-Match $workflows[$pair.Name] '(?m)^concurrency:\r?\n  group: .*github\.event\.pull_request\.number.*\r?\n  cancel-in-progress: true\r?$' "$($pair.Name) must cancel superseded runs per PR."
            $step = [regex]::Match($workflows[$pair.Name], "(?ms)^      - name: $($pair.LockStep)\r?\n.*?(?=^      - |\z)")
            Assert-True $step.Success "$($pair.Name) must define the production Lock step."
            Assert-NotMatch $step.Value '(?m)^        if:' "$($pair.Name) must run the Lock step unconditionally."
            Assert-Equal ([regex]::Matches($workflows[$pair.Name], 'update-skills-catalog-lock\.ps1 -Check')).Count 1 "$($pair.Name) must run the Lock entrypoint once."
        }
        Assert-Match $workflows.Lock 'ref: \$\{\{ github\.event_name == ''push'' && github\.event\.before \|\| github\.event\.pull_request\.base\.sha \|\| github\.workflow_sha \}\}' 'SYP86 must check out the push before, protected PR base, or protected dispatch workflow commit.'
        Assert-Match $workflows.Lock '(?m)^    if: \$\{\{ github\.event_name != ''workflow_dispatch'' \|\| \(github\.ref == ''refs/heads/main'' && github\.ref_protected && github\.workflow_sha == github\.sha\) \}\}\r?$' 'SYP86 must gate manual dispatch before checking out or executing any files.'
        Assert-Match $workflows.Lock '(?s)    steps:\r?\n      - name: Verify manual dispatch provenance\r?\n(?:(?!\r?\n      - name:).)*\$env:GITHUB_REF -cne ''refs/heads/main''.*?\r?\n      - name: Checkout' 'SYP86 must enforce the exact case of the protected dispatch ref before checkout.'
        Assert-Match $workflows.Lock 'head_sha = \$env:PR_HEAD_SHA' 'SYP86 must report its verdict on the event PR head.'
        Assert-Match $workflows.Smoke '(?m)^          & \./scripts/update-skills-catalog-lock\.ps1 -Check -SmokeCheck\r?$' 'Install Smoke must opt in to its event-specific check.'
        Assert-NotMatch $workflows.Smoke '(?m)^          ref:|Stage protected lock validator' 'Install Smoke must keep the default event checkout.'
        foreach ($entry in @(@{ Name='Standards'; Events=$standardsEvents }, @{ Name='Maintenance'; Events=$maintenanceEvents })) {
            $triggers = [regex]::Matches($entry.Events, '(?m)^  ([a-z_]+):\s*$')
            Assert-Equal $triggers.Count 1 "$($entry.Name) diagnostic must have exactly one manual trigger."
            Assert-Equal $triggers[0].Groups[1].Value 'workflow_dispatch' "$($entry.Name) diagnostic must be manual and outside ordinary PR CI."
        }
        $lockTriggers = [regex]::Matches($lockEvents, '(?m)^  ([a-z_]+):\s*$')
        $expectedLockTriggers = @('push', 'pull_request_target', 'workflow_dispatch')
        Assert-Equal $lockTriggers.Count $expectedLockTriggers.Count 'SYP86 lock diagnostic must cover push, pull request and manual dispatch.'
        Assert-Equal (($lockTriggers | ForEach-Object { $_.Groups[1].Value } | Sort-Object) -join '|') (($expectedLockTriggers | Sort-Object) -join '|') 'SYP86 lock diagnostic must retain the reviewed events.'
        Assert-NotMatch $workflows.Maintenance '(?m)^  (pull_request|workflow_run|push|schedule):\s*$' 'Validator maintenance must remain an explicit manual diagnostic producer.'

        Assert-Equal ([regex]::Matches($workflows.Standards, '(?m)^\s*& \./scripts/Invoke-StandardAuthorityGate\.ps1')).Count 1 'Manual Standards diagnostics must retain one real authority gate.'
        Assert-Equal ([regex]::Matches($workflows.Core, '(?m)^\s*& \./scripts/Invoke-StandardAuthorityGate\.ps1')).Count 1 'Windows Core must invoke the authority gate exactly once.'
        Assert-Equal ([regex]::Matches($workflows.Smoke, '(?m)^\s*& \./scripts/Invoke-StandardAuthorityGate\.ps1')).Count 0 'Install Smoke must not duplicate the authority gate.'
        Assert-Equal ([regex]::Matches($workflows.Smoke, 'test-syp101-production-smoke\.ps1')).Count 1 'Install Smoke must retain the pinned-archive installation and idempotence test once.'
        Assert-Match $workflows.Core 'Run the Standard v1 authority gate' 'Windows Core must execute the true authority gate.'
        $gate = Get-Content -Raw -Encoding UTF8 -LiteralPath $script:AuthorityGatePath
        foreach ($testName in $script:AuthorityTests) {
            Assert-Equal ([regex]::Matches($gate, [regex]::Escape($testName))).Count 1 "Shared authority gate must execute '$testName' exactly once."
        }
        $resolverHardeningName = 'standard-validation-resolver-hardening.Tests.ps1'
        $resolverHardeningPath = Join-Path $script:RepositoryRoot ('tests/' + $resolverHardeningName)
        $resolverHardeningTests = Get-Content -Raw -Encoding UTF8 -LiteralPath $resolverHardeningPath
        $parserCoverageName='static-parser-coverage.Tests.ps1'
        $parserCoverage=Get-Content -Raw -LiteralPath (Join-Path $script:RepositoryRoot ('tests/'+$parserCoverageName))
        Assert-False ($script:AuthorityTests -contains $parserCoverageName) 'Native parser tests must be discovered once by the complete Windows Core test inventory.'
        Assert-Match $parserCoverage 'InterT10_runs_native_parser_contracts_without_skipping_or_scanner_installation' 'Windows Core must retain the real native grammar regression without installing SkillSpector.'
        Assert-Match $parserCoverage 'UnitT42_binds_approved_SkillSpector_sources_and_release_specific_parser_corrections' 'Windows Core must retain the approved-source and release-specific parser identity regression.'
        Assert-Match $resolverHardeningTests 'UnitT25_rejects_python_helper_mutation_after_hash_capture' 'Windows Core must retain the helper hash-binding negative regression.'
        Assert-Match $resolverHardeningTests 'UnitT29_keeps_joint_priority_as_backtracking_order_without_pruning' 'Windows Core must retain fallback eligibility and initial-seeding regression.'
        Assert-Match $resolverHardeningTests 'InterT29_reuses_only_complete_same_host_https_responses' 'Windows Core must retain the behavioral HTTPS lifecycle regression.'
        $wheelHelper = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'scripts/Resolve-PythonWheelClosure.py')
        Assert-Match $wheelHelper '(?s)def self_test_command.*self_test_candidate_priority\(\)' 'The authority-owned offline helper regression must execute the real candidate-priority fixture.'
        Assert-Match $wheelHelper '(?s)def self_test_command.*self_test_sequential_https\(\)' 'The authority-owned offline helper regression must execute the real HTTPS response fixture.'
        Assert-False ($script:AuthorityTests -contains $resolverHardeningName) 'Resolver hardening tests must remain in Windows Core full-suite discovery.'
        Assert-WindowsCorePlannerNestedDiscovery -Root (Join-Path $TestDrive 'resolver-nested-discovery')
        $normalMain = $gate.Substring($gate.IndexOf('if ($BindingOnly) {'))
        Assert-NotMatch $normalMain 'ExpectedGoRuntimeVersion|GoCommandPath|STANDARD_GO_|Resolve-StandardValidationTool|Resolve-PythonWheelClosure|New-AuthorityRunOwnedToolRoot|Invoke-AuthorityExternalCommand|skill-validator|skill-tools|SkillSpector|STANDARD_AUTHORITY_PYTHON|tenStageCompletionClaim' 'Normal authority gate must not require retired external dependencies.'
        Assert-Match $normalMain 'Invoke-AuthorityPesterTests -Runtime' 'Normal authority gate must execute the exact retained Pester paths.'
        Assert-Match $normalMain 'Get-AuthorityEntryPreflight @bindingParameters' 'Normal authority gate must rebind actual source hashes after execution.'
    }

    # Scenario: A pull request, push, or manual diagnostic is checked against an empty or unrelated revision range.
    # Purpose: Bind automatic whitespace checks to the event range and manual checks to the selected commit.
    It 'UnitT30_checks_the_actual_event_commit_range_and_manual_commit' {
        $standardsPath = Join-Path $script:RepositoryRoot '.github/workflows/standards-conformance.yml'
        $requiredPath = Join-Path $script:RepositoryRoot '.github/workflows/pr8-powershell-validation.yml'
        $standards = Get-Content -Raw -Encoding UTF8 -LiteralPath $standardsPath
        $required = Get-Content -Raw -Encoding UTF8 -LiteralPath $requiredPath
        Assert-Match $required 'PULL_REQUEST_BASE_SHA:\s*\$\{\{\s*github\.event\.pull_request\.base\.sha\s*\}\}' 'Core must bind the pull-request base SHA.'
        Assert-Match $required 'PUSH_BEFORE_SHA:\s*\$\{\{\s*github\.event\.before\s*\}\}' 'Core must bind the pre-push SHA.'
        Assert-Match $required 'GITHUB_EVENT_NAME' 'Core must select the commit range by event type.'
        Assert-Match $required 'git diff --check "\$env:PULL_REQUEST_BASE_SHA\.\.\.HEAD"' 'Core must check the pull-request merge-base range.'
        Assert-Match $required 'git diff --check "\$env:PUSH_BEFORE_SHA\.\.HEAD"' 'Core must check the exact push range.'
        Assert-Match $required 'git diff-tree --check --root -r HEAD' 'Core must support a root-commit fallback.'
        Assert-NotMatch $required 'git diff --check origin/main\.\.\.HEAD' 'Core must not use a range that becomes empty on a main-branch push.'
        Assert-Match $standards 'git diff --check ''HEAD\^\.\.HEAD''' 'Manual Standards diagnostics must check the selected commit against its parent.'
        Assert-Match $standards 'git diff-tree --check --root -r HEAD' 'Manual Standards diagnostics must support a root commit.'
        Assert-NotMatch $standards '(?m)^\s*(PULL_REQUEST_BASE_SHA|PUSH_BEFORE_SHA):' 'Manual Standards diagnostics must not depend on pull-request or push event payloads.'
    }

    # Scenario: The managed lifecycle contract changes while the manual diagnostic is the only workflow naming its files.
    # Purpose: Keep SYP-194 lifecycle semantics inside the required main Composition authority execution.
    It 'UnitT40_routes_managed_lifecycle_changes_through_the_central_authority_gate' {
        $standardsPath = Join-Path $script:RepositoryRoot 'docs/standards/managed-skill-lifecycle.md'
        $schemaPath = Join-Path $script:RepositoryRoot 'docs/standards/schemas/managed-skill-lifecycle-v1.schema.json'
        $workflowPath = Join-Path $script:RepositoryRoot '.github/workflows/standards-conformance.yml'
        $requiredPath = Join-Path $script:RepositoryRoot '.github/workflows/pr8-powershell-validation.yml'
        $standardTestsPath = Join-Path $script:RepositoryRoot 'tests/skill-repository-standard.Tests.ps1'

        Assert-True (Test-Path -LiteralPath $standardsPath -PathType Leaf) 'Managed lifecycle authority document is missing.'
        Assert-True (Test-Path -LiteralPath $schemaPath -PathType Leaf) 'Managed lifecycle evidence schema is missing.'
        $standardWorkflow = Get-Content -Raw -Encoding UTF8 -LiteralPath $workflowPath
        $requiredWorkflow = Get-Content -Raw -Encoding UTF8 -LiteralPath $requiredPath
        $standardTests = Get-Content -Raw -Encoding UTF8 -LiteralPath $standardTestsPath

        Assert-Match $standardWorkflow '(?m)^  workflow_dispatch:\s*$' 'Standards Conformance remains available for manual authority diagnosis.'
        Assert-NotMatch $standardWorkflow '(?m)^  (push|pull_request):\s*$' 'Standards Conformance must not duplicate ordinary automatic authority execution.'
        Assert-Match $requiredWorkflow 'Run the Standard v1 authority gate' 'Windows Core must execute the authority gate for managed lifecycle changes.'
        Assert-Match $standardTests 'UnitT70_binds_managed_lifecycle_to_the_central_standard_authority' 'The workflow gate must execute lifecycle-specific authority regression.'
    }

    # Scenario: Upstream adapter changes remain visible to source-contract regressions after the optional package validator leaves the ordinary gate.
    # Purpose: Preserve source and workflow coverage without restoring external tool execution to the authority gate.
    It 'UnitT50_keeps_upstream_interoperability_source_regressions_in_authority_ci' {
        $upstreamPath = Join-Path $script:RepositoryRoot 'docs/standards/upstream-interoperability.md'
        $standardsPath = Join-Path $script:RepositoryRoot '.github/workflows/standards-conformance.yml'
        $requiredPath = Join-Path $script:RepositoryRoot '.github/workflows/pr8-powershell-validation.yml'
        $standardTestsPath = Join-Path $script:RepositoryRoot 'tests/skill-repository-standard.Tests.ps1'
        $gatePath = Join-Path $script:RepositoryRoot 'scripts/Invoke-StandardAuthorityGate.ps1'
        $adapterPolicyPath = Join-Path $script:RepositoryRoot 'docs/standards/upstream-adapter.json'
        $adapterSchemaPath = Join-Path $script:RepositoryRoot 'docs/standards/schemas/upstream-adapter-v1.schema.json'
        $adapterValidatorPath = Join-Path $script:RepositoryRoot 'scripts/Validate-UpstreamAdapter.ps1'

        Assert-True (Test-Path -LiteralPath $upstreamPath -PathType Leaf) 'Upstream interoperability authority document is missing.'
        Assert-True (Test-Path -LiteralPath $adapterPolicyPath -PathType Leaf) 'Upstream adapter policy is missing.'
        Assert-True (Test-Path -LiteralPath $adapterSchemaPath -PathType Leaf) 'Upstream adapter schema is missing.'
        Assert-True (Test-Path -LiteralPath $adapterValidatorPath -PathType Leaf) 'Upstream adapter validator is missing.'
        $upstream = Get-Content -Raw -Encoding UTF8 -LiteralPath $upstreamPath
        $standards = Get-Content -Raw -Encoding UTF8 -LiteralPath $standardsPath
        $required = Get-Content -Raw -Encoding UTF8 -LiteralPath $requiredPath
        $standardTests = Get-Content -Raw -Encoding UTF8 -LiteralPath $standardTestsPath
        $gate = Get-Content -Raw -Encoding UTF8 -LiteralPath $gatePath
        Assert-Match $standards '(?m)^  workflow_dispatch:\s*$' 'Standards Conformance remains an explicit manual diagnostic.'
        Assert-NotMatch $standards '(?m)^  (push|pull_request):\s*$' 'Standards Conformance must not rerun automatically for the same event.'
        Assert-Match $required 'Run the Standard v1 authority gate' 'Windows Core must execute the shared gate for upstream changes.'
        foreach ($sourceTestName in @('skills-source-composition.Tests.ps1', 'skills-source-acquisition.Tests.ps1')) {
            $sourceTestPath = Join-Path $script:RepositoryRoot "tests/$sourceTestName"
            Assert-True (Test-Path -LiteralPath $sourceTestPath -PathType Leaf) "Core source regression '$sourceTestName' must remain present."
            Assert-False ($script:AuthorityTests -contains $sourceTestName) "Core source regression '$sourceTestName' must run in the complete non-authority difference rather than be duplicated by the shared authority gate."
        }
        Assert-WindowsCorePlannerNestedDiscovery -Root (Join-Path $TestDrive 'source-nested-discovery')
        Assert-Match $standardTests 'UnitT80_binds_upstream_interoperability_to_explicit_central_decisions' 'The workflow gate must execute the upstream interoperability regression.'
        Assert-Match $standardTests 'UnitT81_routes_upstream_negative_cases_through_the_executable_adapter' 'The workflow gate must execute the executable adapter regression.'
        foreach ($caseId in @(
            'package-missing-skill-md',
            'plugin-path-out-of-root',
            'plugin-path-backslash',
            'plugin-path-rooted-windows',
            'plugin-path-dot',
            'plugin-path-colon',
            'plugin-duplicate-field',
            'mcp-unapproved-endpoint',
            'app-unknown-mcp-server',
            'marketplace-mutable-ref',
            'marketplace-duplicate-name',
            'marketplace-duplicate-nested-field',
            'marketplace-unknown-field',
            'marketplace-source-subpath',
            'marketplace-unapproved-repository',
            'marketplace-repository-case-variant',
            'marketplace-unapproved-endpoint',
            'plugin-hook-bypass'
        )) {
            Assert-Match $standardTests ([regex]::Escape($caseId)) "The upstream authority regression must retain negative case '$caseId'."
        }
        Assert-Match $upstream 'SYP-192 Gate 1' 'The upstream decision must bind Plugin conformance to Gate 1.'
        $normalMain = $gate.Substring($gate.IndexOf('if ($BindingOnly) {'))
        . (Join-Path $script:RepositoryRoot 'scripts/Invoke-StandardAuthorityGate.ps1') -DefineFunctionsOnly
        @(Get-AuthorityTestPaths -Root $script:RepositoryRoot) | Should Contain (Join-Path $script:RepositoryRoot 'tests/skill-repository-standard.Tests.ps1')
        Assert-NotMatch $normalMain 'Validate-UpstreamAdapter\.ps1|upstream-adapter\.json' 'The ordinary authority gate must not invoke the external adapter validator or load its policy.'
    }

    # Scenario: The canonical validation/security policy changes while the ordinary gate remains source-focused.
    # Purpose: Validate the policy as data and keep consumer-stage regressions distinct from ordinary gate execution.
    It 'UnitT60_checks_validation_security_policy_without_restoring_external_gate_chain' {
        $policyPath = Join-Path $script:RepositoryRoot 'docs/standards/validation-security-gate.json'
        $schemaPath = Join-Path $script:RepositoryRoot 'docs/standards/schemas/validation-security-gate-v1.schema.json'
        $standardsPath = Join-Path $script:RepositoryRoot '.github/workflows/standards-conformance.yml'
        $requiredPath = Join-Path $script:RepositoryRoot '.github/workflows/pr8-powershell-validation.yml'
        $gatePath = Join-Path $script:RepositoryRoot 'scripts/Invoke-StandardAuthorityGate.ps1'
        $standardTestsPath = Join-Path $script:RepositoryRoot 'tests/skill-repository-standard.Tests.ps1'

        Assert-True (Test-Path -LiteralPath $policyPath -PathType Leaf) 'Canonical validation/security policy is missing.'
        Assert-True (Test-Path -LiteralPath $schemaPath -PathType Leaf) 'Canonical validation/security policy schema is missing.'
        $standards = Get-Content -Raw -Encoding UTF8 -LiteralPath $standardsPath
        $required = Get-Content -Raw -Encoding UTF8 -LiteralPath $requiredPath
        $gate = Get-Content -Raw -Encoding UTF8 -LiteralPath $gatePath
        $standardTests = Get-Content -Raw -Encoding UTF8 -LiteralPath $standardTestsPath
        . $gatePath -DefineFunctionsOnly

        Assert-Match $standards '(?m)^  workflow_dispatch:\s*$' 'Standards Conformance remains available as a manual authority diagnostic.'
        Assert-NotMatch $standards '(?m)^  (push|pull_request):\s*$' 'Standards Conformance must not repeat the automatic required gate.'
        Assert-Match $required 'Run the Standard v1 authority gate' 'Windows Core must execute the authority gate for policy and semantic contract changes.'
        Assert-NotMatch $required '(?ms)^on:.*?^  paths(-ignore)?:\s*$' 'Required Composition must run on main events without path filtering.'
        $policy = Get-Content -Raw -Encoding UTF8 -LiteralPath $policyPath | ConvertFrom-Json
        Assert-AuthorityValidationSecurityGate -Policy $policy | Out-Null
        $normalMain = $gate.Substring($gate.IndexOf('if ($BindingOnly) {'))
        Assert-NotMatch $normalMain 'validation-security-gate\.json|Assert-AuthorityValidationSecurityGate|semanticPreflight|llm-input-equals-strict-utf8-decoding-of-verified-source-bytes|full-byte-manifest-plus-authenticated-provider-text-subset|standard-semantic-(inventory-probe|preflight|raw-graph)\.Advanced\.ps1|standard-semantic-bridge\.Tests\.ps1|STANDARD_AUTHORITY_PYTHON|one-successful-provider-call-per-planned-work-item' 'The ordinary authority gate must not run policy-controlled external or semantic stages.'
        foreach ($isolatedPythonSuite in @('standard-semantic-inventory-probe.Advanced.ps1','standard-semantic-raw-graph.Advanced.ps1')) {
            $suiteText = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $PSScriptRoot $isolatedPythonSuite)
            Assert-Match $suiteText '& \$script:Python -I -B' "Semantic suite '$isolatedPythonSuite' must use isolated Python startup."
        }
        Assert-Match $standardTests 'UnitT90_binds_canonical_validation_security_order_and_fail_closed_severity' 'The workflow gate must execute SYP-192 validation/security regression.'
    }

    # Scenario: A consumer adds a renamed workflow, hook, release command, or duplicate trigger adapter around a component script.
    # Purpose: Enforce the central entry-point inventory while keeping the unmatched maintenance consumer retired and its manual producer non-admitting.
    It 'UnitT70_rejects_consumer_alternate_gates_but_preserves_authority_workflow_roles' {
        $maintenanceConsumerPath = Join-Path $script:RepositoryRoot '.github/workflows/validator-maintenance-protected-consumer.yml'
        $maintenanceProducer = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot '.github/workflows/validator-maintenance-producer.yml')
        Assert-False (Test-Path -LiteralPath $maintenanceConsumerPath) 'The automatic protected consumer must be retired because workflow_run cannot pair its PR-bound producer identity with a manual diagnostic run.'
        Assert-Match $maintenanceProducer '(?m)^  workflow_dispatch:\s*$' 'The maintenance producer must remain manually dispatchable.'
        Assert-NotMatch $maintenanceProducer '(?m)^  (pull_request|workflow_run|push|schedule):\s*$' 'The maintenance producer must not run as normal CI or an automatic consumer input.'
        Assert-Match $maintenanceProducer 'CANDIDATE_REVISION:\s*\$\{\{\s*github\.sha\s*\}\}' 'The manual producer must bind candidate evidence to the actual workflow-dispatch checkout.'
        Assert-Match $maintenanceProducer '-CandidateRevision \$env:CANDIDATE_REVISION' 'The producer must pass the checked-out candidate revision.'
        Assert-Match $maintenanceProducer '-EventName \$env:GITHUB_EVENT_NAME' 'The producer must report the real workflow-dispatch event name.'
        Assert-Match $maintenanceProducer "ciAdmission\s+-cne\s+'BLOCKED'" 'Diagnostic data must never grant CI admission.'
        Assert-Match $maintenanceProducer 'releaseEligible\s+-ne\s*\$false' 'Diagnostic data must never grant release eligibility.'
        Assert-False ($maintenanceProducer -match '(?m)^\s*(actions|contents|pull-requests):\s*write') 'The diagnostic producer must use no write permissions.'
        $producerScript = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'scripts/Invoke-StandardValidatorMaintenanceProducer.ps1')
        Assert-Match $producerScript "ValidateSet\('workflow_dispatch'\).*EventName" 'The producer script must accept only the real manual diagnostic event.'
        Assert-Match $producerScript 'eventName = \$EventName' 'The diagnostic report must record the supplied event name.'
        Assert-Match $producerScript 'ciAdmission = ''BLOCKED''' 'The producer result must remain explicitly non-admitting.'
        Assert-Match $producerScript 'releaseEligible = \$false' 'The producer result must remain ineligible for release.'
        $workflowTestText = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'tests/skill-repository-workflows.Tests.ps1')
        $maintenanceTestText = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'tests/standard-validation-runner.Tests.ps1')
        foreach ($inventory in @(
            @{ Name='workflow'; Pattern='(?ms)^\$workflowIds = @\((.*?)^\)'; Source=$workflowTestText },
            @{ Name='maintenance'; Pattern='(?ms)^\$maintenanceIds = @\((.*?)^\)'; Source=$maintenanceTestText }
        )) {
            $inventoryMatch = [regex]::Match($producerScript, $inventory.Pattern)
            Assert-True $inventoryMatch.Success "Producer must declare its exact $($inventory.Name) diagnostic test inventory."
            $ids = @([regex]::Matches($inventoryMatch.Groups[1].Value, "'([^']+)'\s*,?\s*") | ForEach-Object { [string]$_.Groups[1].Value })
            Assert-True ($ids.Count -gt 0) "Producer $($inventory.Name) test inventory must not be empty."
            Assert-Equal @($ids | Select-Object -Unique).Count $ids.Count "Producer $($inventory.Name) test inventory must not contain duplicate IDs."
            foreach ($id in $ids) {
                $escapedId = [regex]::Escape($id)
                Assert-Equal ([regex]::Matches($inventory.Source, "(?m)^\s*It '$escapedId'\s*\{")).Count 1 "Producer $($inventory.Name) ID '$id' must match exactly one actual Pester test."
            }
        }
        $policy = Get-Content -Raw -Encoding UTF8 -LiteralPath $script:ValidationSecurityGatePath | ConvertFrom-Json
        $authorityGate = Get-Content -Raw -Encoding UTF8 -LiteralPath $script:AuthorityGatePath
        . $script:AuthorityGatePath -DefineFunctionsOnly

        Assert-True ($null -ne $policy.entryPointContract) 'Canonical validation/security policy must declare the entry-point contract.'
        Assert-Match $authorityGate 'Assert-AuthorityConsumerEntryPointContract' 'The shared authority gate must expose the consumer entry-point contract checker.'

        $canonicalFixture = Join-Path $TestDrive 'entry-point-valid'
        New-ConsumerEntryPointFixture -Root $canonicalFixture
        Assert-True (Assert-AuthorityConsumerEntryPointContract `
                -RepositoryRoot $canonicalFixture `
                -CanonicalValidatorPath 'scripts/Validate.ps1' `
                -Policy $policy) 'A single canonical workflow must satisfy the entry-point contract.'

        Write-TestUtf8File -Path (Join-Path $canonicalFixture 'scripts/check-domain.ps1') -Text "Invoke-Pester -Path tests/domain`n"
        Assert-True (Assert-AuthorityConsumerEntryPointContract `
                -RepositoryRoot $canonicalFixture `
                -CanonicalValidatorPath 'scripts/Validate.ps1' `
                -Policy $policy) 'A component script must not become an alternate gate merely because it exists.'

        $negativeCases = @(
            @{
                Name = 'arbitrary-workflow-name'
                RelativePath = '.github/workflows/domain-check.yaml'
                Text = "name: Domain check`non:`n  pull_request:`njobs:`n  domain:`n    steps:`n      - run: ./scripts/run-domain-tests.ps1`n"
            },
            @{
                Name = 'pre-push-hook-bypass'
                RelativePath = '.githooks/pre-push'
                Text = "#!/bin/sh`nInvoke-Pester -Path tests/domain`n"
            },
            @{
                Name = 'pre-commit-hook-bypass'
                RelativePath = '.githooks/pre-commit'
                Text = "#!/bin/sh`nInvoke-Pester -Path tests/domain`n"
            },
            @{
                Name = 'authority-role-name-bypass'
                RelativePath = '.github/workflows/standards-conformance.yml'
                Text = "name: Fake authority role`non:`n  pull_request:`njobs:`n  domain:`n    steps:`n      - run: ./scripts/run-domain-tests.ps1`n"
            },
            @{
                Name = 'public-release-command'
                RelativePath = 'README.md'
                Text = "Run ./scripts/run-domain-tests.ps1 as the release gate.`n"
            },
            @{
                Name = 'release-workflow-without-canonical'
                RelativePath = '.github/workflows/release.yml'
                Text = @'
name: Release
on:
  push:
    tags:
      - v*
jobs:
  release:
    steps:
      - run: gh release create $env:GITHUB_REF_NAME
'@
            },
            @{
                Name = 'release-action-without-canonical'
                RelativePath = '.github/workflows/release-action.yml'
                Text = @'
name: Release action
on:
  workflow_dispatch:
jobs:
  release:
    steps:
      - uses: softprops/action-gh-release@v2
'@
            },
            @{
                Name = 'release-workflow-step-name-only-canonical'
                RelativePath = '.github/workflows/release-step-name.yml'
                Text = @'
name: Release step metadata
on:
  workflow_dispatch:
jobs:
  release:
    steps:
      - name: ./scripts/Validate.ps1
        run: gh release create v1.0.0
'@
            },
            @{
                Name = 'release-workflow-comment-only-canonical'
                RelativePath = '.github/workflows/release-comment.yml'
                Text = @'
name: Release comment metadata
on:
  workflow_dispatch:
jobs:
  release:
    steps:
      - run: |
          # ./scripts/Validate.ps1
          gh release create v1.0.0
'@
            },
            @{
                Name = 'release-workflow-suppresses-canonical-failure'
                RelativePath = '.github/workflows/release-suppressed.yml'
                Text = @'
name: Release with suppressed validation
on:
  push:
    tags:
      - v*
jobs:
  release:
    steps:
      - run: ./scripts/Validate.ps1 || true
      - run: gh release create $env:GITHUB_REF_NAME
'@
            },
            @{
                Name = 'release-workflow-disables-canonical-step'
                RelativePath = '.github/workflows/release-disabled-canonical.yml'
                Text = @'
name: Release with disabled canonical validation
on:
  push:
    tags:
      - v*
jobs:
  release:
    steps:
      - if: ${{ false }}
        run: ./scripts/Validate.ps1
      - run: gh release create $env:GITHUB_REF_NAME
'@
            },
            @{
                Name = 'release-workflow-conditional-release'
                RelativePath = '.github/workflows/release-conditional.yml'
                Text = @'
name: Conditional release without canonical validation
on:
  push:
    tags:
      - v*
jobs:
  release:
    steps:
      - if: startsWith(github.ref, 'refs/tags/')
        run: gh release create $env:GITHUB_REF_NAME
'@
            },
            @{
                Name = 'release-workflow-references-canonical-only'
                RelativePath = '.github/workflows/release-canonical-reference.yml'
                Text = @'
name: Release with canonical path reference only
on:
  push:
    tags:
      - v*
jobs:
  release:
    steps:
      - run: Get-Item ./scripts/Validate.ps1
      - run: gh release create $env:GITHUB_REF_NAME
'@
            },
            @{
                Name = 'release-workflow-same-step-without-success-gate'
                RelativePath = '.github/workflows/release-same-step.yml'
                Text = @'
name: Release with ungated same-step validation
on:
  push:
    tags:
      - v*
jobs:
  release:
    steps:
      - shell: bash
        run: |
          ./scripts/Validate.ps1
          gh release create $GITHUB_REF_NAME
'@
            },
            @{
                Name = 'release-workflow-with-unbound-validation'
                RelativePath = '.github/workflows/release-unbound.yml'
                Text = @'
name: Release with unbound validation
on:
  push:
    tags:
      - v*
jobs:
  canonical-validation:
    steps:
      - run: ./scripts/Validate.ps1
  release:
    steps:
      - run: gh release create $env:GITHUB_REF_NAME
'@
            },
            @{
                Name = 'release-workflow-unrelated-list-item'
                RelativePath = '.github/workflows/release-unrelated-list.yml'
                Text = @'
name: Release with unrelated list item
on:
  push:
    tags:
      - v*
jobs:
  canonical-validation:
    steps:
      - run: ./scripts/Validate.ps1
  release:
    steps:
      - canonical-validation
      - run: gh release create $env:GITHUB_REF_NAME
'@
            },
            @{
                Name = 'release-workflow-opaque-local-helper'
                RelativePath = '.github/workflows/release-opaque-helper.yml'
                Text = @'
name: Release with opaque local helper
on:
  push:
    tags:
      - v*
jobs:
  canonical-validation:
    steps:
      - run: ./scripts/Validate.ps1
  release:
    needs: canonical-validation
    steps:
      - run: ./ship
'@
                Files = @(
                    @{
                        RelativePath = 'ship'
                        Text = "gh release create `$env:GITHUB_REF_NAME`n"
                    }
                )
            },
            @{
                Name = 'release-workflow-opaque-action-delegate'
                RelativePath = '.github/workflows/release-opaque-action.yml'
                Text = @'
name: Release with opaque action delegate
on:
  workflow_dispatch:
jobs:
  release:
    steps:
      - uses: acme/ship@0123456789012345678901234567890123456789
'@
            },
            @{
                Name = 'compatibility-independent-validation'
                RelativePath = '.github/workflows/compatibility-independent.yml'
                Text = @'
name: Compatibility status
on:
  workflow_dispatch:
jobs:
  compatibility-status:
    needs: canonical-validation
    steps:
      - run: Invoke-Pester -Path tests/domain
'@
            }
        )
        foreach ($case in $negativeCases) {
            $root = Join-Path $TestDrive ("entry-point-negative-{0}" -f $case.Name)
            New-ConsumerEntryPointFixture -Root $root
            Write-TestUtf8File -Path (Join-Path $root $case.RelativePath) -Text $case.Text
            if ($case.ContainsKey('Files')) {
                foreach ($file in @($case.Files)) {
                    Write-TestUtf8File -Path (Join-Path $root $file.RelativePath) -Text $file.Text
                }
            }
            $errorMessage = $null
            try {
                Assert-AuthorityConsumerEntryPointContract `
                    -RepositoryRoot $root `
                    -CanonicalValidatorPath 'scripts/Validate.ps1' `
                    -Policy $policy | Out-Null
            }
            catch { $errorMessage = $_.Exception.Message }
            Assert-Match $errorMessage 'entry-point contract|alternate|canonical|opaque|release' "Consumer entry-point case '$($case.Name)' must fail closed."
        }

        $compatibilityRoot = Join-Path $TestDrive 'entry-point-compatibility-status'
        New-ConsumerEntryPointFixture -Root $compatibilityRoot
        Write-TestUtf8File -Path (Join-Path $compatibilityRoot '.github/workflows/compatibility-status.yml') -Text @'
name: Compatibility status
on:
  pull_request:
jobs:
  compatibility-status:
    needs: canonical-validation
    steps:
      - run: echo canonical-validation.result
'@
        Assert-True (Assert-AuthorityConsumerEntryPointContract `
                -RepositoryRoot $compatibilityRoot `
                -CanonicalValidatorPath 'scripts/Validate.ps1' `
                -Policy $policy) 'A compatibility status job may depend on and mirror the canonical result.'

        $releaseBoundRoot = Join-Path $TestDrive 'entry-point-release-bound'
        [void](New-Item -ItemType Directory -Path $releaseBoundRoot -Force)
        Write-TestUtf8File -Path (Join-Path $releaseBoundRoot 'scripts/Validate.ps1') -Text "Write-Output 'canonical validation'`n"
        Write-TestUtf8File -Path (Join-Path $releaseBoundRoot '.github/workflows/release-bound.yml') -Text @'
name: Release with bound validation
on:
  push:
    tags:
      - v*
jobs:
  canonical-validation:
    steps:
      - run: ./scripts/Validate.ps1
  release:
    needs:
      - canonical-validation
    steps:
      - canonical-validation
      - run: gh release create $env:GITHUB_REF_NAME
'@
        Assert-True (Assert-AuthorityConsumerEntryPointContract `
                -RepositoryRoot $releaseBoundRoot `
                -CanonicalValidatorPath 'scripts/Validate.ps1' `
                -Policy $policy) 'A release job must be allowed when it depends on the canonical validation job.'

        $duplicateRoot = Join-Path $TestDrive 'entry-point-duplicate-event'
        New-ConsumerEntryPointFixture -Root $duplicateRoot
        Write-TestUtf8File -Path (Join-Path $duplicateRoot '.github/workflows/duplicate-pr.yaml') -Text @'
name: Duplicate PR adapter
on:
  pull_request:
    branches:
      - main
jobs:
  duplicate:
    steps:
      - run: ./scripts/Validate.ps1
'@
        $duplicateError = $null
        try {
            Assert-AuthorityConsumerEntryPointContract `
                -RepositoryRoot $duplicateRoot `
                -CanonicalValidatorPath 'scripts/Validate.ps1' `
                -Policy $policy | Out-Null
        }
        catch { $duplicateError = $_.Exception.Message }
        Assert-Match $duplicateError 'duplicate|event|candidate' 'Two canonical executions for the same event/candidate must fail closed.'

        $splitRoot = Join-Path $TestDrive 'entry-point-split-triggers'
        [void](New-Item -ItemType Directory -Path $splitRoot -Force)
        Write-TestUtf8File -Path (Join-Path $splitRoot 'scripts/Validate.ps1') -Text "Write-Output 'canonical validation'`n"
        Write-TestUtf8File -Path (Join-Path $splitRoot '.github/workflows/protected-pr.yml') -Text @'
name: Protected PR adapter
on:
  pull_request:
jobs:
  canonical-validation:
    steps:
      - run: ./scripts/Validate.ps1
'@
        Write-TestUtf8File -Path (Join-Path $splitRoot '.github/workflows/trusted-push.yml') -Text @'
name: Trusted push adapter
on:
  push:
jobs:
  canonical-validation:
    steps:
      - run: ./scripts/Validate.ps1
'@
        Assert-True (Assert-AuthorityConsumerEntryPointContract `
                -RepositoryRoot $splitRoot `
                -CanonicalValidatorPath 'scripts/Validate.ps1' `
                -Policy $policy) 'Protected PR and trusted push adapters may be separate when their events do not duplicate execution.'

        $disjointCandidateRoot = Join-Path $TestDrive 'entry-point-disjoint-candidates'
        [void](New-Item -ItemType Directory -Path (Join-Path $disjointCandidateRoot '.github/workflows') -Force)
        Write-TestUtf8File -Path (Join-Path $disjointCandidateRoot 'scripts/Validate.ps1') -Text "Write-Output 'canonical validation'`n"
        Write-TestUtf8File -Path (Join-Path $disjointCandidateRoot '.github/workflows/main-pr.yml') -Text @'
name: Main pull request adapter
on:
  pull_request:
    branches:
      - main
jobs:
  canonical-validation:
    steps:
      - run: ./scripts/Validate.ps1
'@
        Write-TestUtf8File -Path (Join-Path $disjointCandidateRoot '.github/workflows/release-pr.yml') -Text @'
name: Release pull request adapter
on:
  pull_request:
    branches:
      - release
jobs:
  canonical-validation:
    steps:
      - run: ./scripts/Validate.ps1
'@
        $filterOverlapError = $null
        try {
            Assert-AuthorityConsumerEntryPointContract `
                -RepositoryRoot $disjointCandidateRoot `
                -CanonicalValidatorPath 'scripts/Validate.ps1' `
                -Policy $policy | Out-Null
        }
        catch { $filterOverlapError = $_.Exception.Message }
        Assert-Match $filterOverlapError 'duplicate|event/candidate|overlap' 'Different path or branch filters must not be treated as proof of disjoint canonical execution.'

        $roles = @($policy.entryPointContract.authorityWorkflowRoles)
        Assert-Equal $roles.Count 4 'The authority repository must explicitly classify all four legitimate workflow roles.'
        foreach ($role in $roles) {
            Assert-False ([bool]$role.consumerAlternateGate) "Authority workflow '$($role.path)' must not be classified as a consumer alternate gate."
            Assert-True (Test-Path -LiteralPath (Join-Path $script:RepositoryRoot $role.path) -PathType Leaf) "Authority workflow role '$($role.path)' must remain present."
        }
        Assert-Match $authorityGate 'standards-conformance\.yml|pr8-powershell-validation\.yml|syp86-production-lock\.yml|syp101-production-smoke\.yml' 'The authority gate contract must retain the explicit four-workflow role surface.'
    }

    # Scenario: Canonical release validation is documented beside optional hook setup and repository/API diagnostics.
    # Purpose: Keep non-admitting setup and diagnostic commands from becoming alternate release gates.
    It 'UnitT71_accepts_markdown_setup_and_diagnostics_outside_release_admission' {
        . $script:AuthorityGatePath -DefineFunctionsOnly
        $root = Join-Path $TestDrive 'entry-point-markdown-setup-diagnostics'
        New-ConsumerEntryPointFixture -Root $root
        Write-TestUtf8File -Path (Join-Path $root 'README.md') -Text @'
## Repository validation
Run the canonical source gate:
```powershell
pwsh -File ./scripts/Validate.ps1
```
### Optional pre-push setup
Enable the optional hook:
```powershell
pwsh -File ./scripts/Set-PrePushHook.ps1 -Mode Enable
```
Disable the optional hook:
```powershell
pwsh -File ./scripts/Set-PrePushHook.ps1 -Mode Disable
```
Inspect repository and API diagnostics:
```powershell
pwsh -File ./tests/validate-repository.ps1
pwsh -File ./tests/validate-api-access.ps1
```
'@

        Assert-True (Assert-AuthorityConsumerEntryPointContract `
                -RepositoryRoot $root `
                -CanonicalValidatorPath 'scripts/Validate.ps1' `
                -Policy (Get-Content -Raw -Encoding UTF8 -LiteralPath $script:ValidationSecurityGatePath | ConvertFrom-Json)) `
            'Optional hook setup and repository/API diagnostics must not be inferred as release gates.'
    }

    # Scenario: README places the canonical command under Diagnostics and a release command under Release.
    # Purpose: Require each release command section to document its own canonical validation dependency.
    It 'UnitT72_rejects_release_command_with_only_an_unrelated_canonical_section' {
        . $script:AuthorityGatePath -DefineFunctionsOnly
        $root = Join-Path $TestDrive 'entry-point-markdown-unrelated-canonical'
        New-ConsumerEntryPointFixture -Root $root
        Write-TestUtf8File -Path (Join-Path $root 'README.md') -Text @'
## Diagnostics
```powershell
pwsh -File ./scripts/Validate.ps1
```
## Release
```powershell
gh release create v1.0.0
```
'@

        $errorMessage = $null
        try {
            Assert-AuthorityConsumerEntryPointContract `
                -RepositoryRoot $root `
                -CanonicalValidatorPath 'scripts/Validate.ps1' `
                -Policy (Get-Content -Raw -Encoding UTF8 -LiteralPath $script:ValidationSecurityGatePath | ConvertFrom-Json) | Out-Null
        }
        catch { $errorMessage = $_.Exception.Message }
        Assert-Match $errorMessage 'without exactly one canonical' 'A canonical command in another Markdown section must not authorize a release command.'
    }

    # Scenario: A consumer workflow replaces its canonical validator invocation with a component check.
    # Purpose: Preserve executable workflow enforcement independently from Markdown documentation consistency.
    It 'UnitT73_rejects_workflow_replacement_of_the_canonical_validator' {
        . $script:AuthorityGatePath -DefineFunctionsOnly
        $root = Join-Path $TestDrive 'entry-point-workflow-canonical-replaced'
        New-ConsumerEntryPointFixture -Root $root
        $workflowPath = Join-Path $root '.github/workflows/validate.yml'
        $workflow = [IO.File]::ReadAllText($workflowPath).Replace('./scripts/Validate.ps1', './scripts/check-domain.ps1')
        Write-TestUtf8File -Path $workflowPath -Text $workflow
        $policy = Get-Content -Raw -Encoding UTF8 -LiteralPath $script:ValidationSecurityGatePath | ConvertFrom-Json

        $errorMessage = $null
        try {
            Assert-AuthorityConsumerEntryPointContract `
                -RepositoryRoot $root `
                -CanonicalValidatorPath 'scripts/Validate.ps1' `
                -Policy $policy | Out-Null
        }
        catch { $errorMessage = $_.Exception.Message }
        Assert-Match $errorMessage 'alternate|non-canonical|bypass|canonical' 'A workflow that replaces the canonical validator with another check must fail closed.'
    }

    # Scenario: A fenced PowerShell release example contains a comment that begins with a Markdown heading marker.
    # Purpose: Keep literal code comments inside their section so the canonical validator remains documented with the release command.
    It 'UnitT74_accepts_release_example_with_fenced_comment' {
        . $script:AuthorityGatePath -DefineFunctionsOnly
        $text = @'
## Release
```powershell
pwsh -File ./scripts/Validate.ps1
# Publish after validation
gh release create v1.0.0
```
'@

        $sections = @(Get-AuthorityMarkdownCommandSections -Text $text)
        Assert-Equal $sections.Count 1 'A heading-looking fenced comment must not create a second Markdown section.'
        Assert-AuthorityConsumerPublicCommandDocumentation `
            -Text $text `
            -PublicRelativePath 'README.md' `
            -CanonicalRelativePath 'scripts/Validate.ps1' `
            -RequiresFailurePropagation $true
    }

    # Scenario: README uses Setext headings to separate canonical diagnostics from a release command.
    # Purpose: Keep canonical validation in Diagnostics from authorizing an unrelated Release section.
    It 'UnitT75_rejects_release_command_with_only_an_unrelated_setext_canonical_section' {
        . $script:AuthorityGatePath -DefineFunctionsOnly
        $text = @'
Diagnostics
===========
```powershell
pwsh -File ./scripts/Validate.ps1
```
Release
 =======
```powershell
gh release create v1.0.0
```
'@

        $sections = @(Get-AuthorityMarkdownCommandSections -Text $text)
        Assert-Equal $sections.Count 2 'Setext headings must delimit independent Markdown command sections.'

        $errorMessage = $null
        try {
            Assert-AuthorityConsumerPublicCommandDocumentation `
                -Text $text `
                -PublicRelativePath 'README.md' `
                -CanonicalRelativePath 'scripts/Validate.ps1' `
                -RequiresFailurePropagation $true
        }
        catch { $errorMessage = $_.Exception.Message }
        Assert-Match $errorMessage 'without exactly one canonical' 'A canonical command in another Setext section must not authorize a release command.'
    }
}
Describe 'Third-party raw Skill authority routing' {
    # Scenario: The alternate ownership adapter remains beneath the canonical source gate.
    # Purpose: Prevent a new package utility from becoming a parallel workflow or approval gate.
    It 'UnitT10_routes_raw_packages_to_existing_core_source_validation' {
        $root=Split-Path -Parent $PSScriptRoot
        $raw=Get-Content -Raw (Join-Path $root 'docs/standards/third-party-raw-skill-sources.md')
        $raw | Should Match 'sourceValidation.packageAdapter'
        $raw | Should Match 'one candidate, authority and fresh RunId'
        $raw | Should Match 'typed general/Pester evidence remain mandatory'
        $raw | Should Match 'separately reviewed Catalog/source-pin/Lock'
        $raw | Should Match 'Source checks do not authorize adoption'
        $raw | Should Match 'explicit adoption caller.*MUST.*reject a pending descriptor'
    }
    # Scenario: Raw ownership uses central tests while owned sources retain their full repository test tree.
    # Purpose: Keep the raw route explicit and prevent caller-selected partial source checks.
    It 'UnitT20_binds_the_complete_central_raw_suite_to_the_canonical_authority_gate' {
        $root=Split-Path -Parent $PSScriptRoot
        $raw=Get-Content -Raw (Join-Path $root 'docs/standards/third-party-raw-skill-sources.md')
        foreach ($required in @('central-third-party-raw-skill-v1','tests/third-party-skill-source.Tests.ps1','tests/third-party-source-envelope.Tests.ps1','testSourceIdentity','complete-central-raw-skill-suite','zero failed/skipped/inconclusive/not-run','Omitting the selector retains the complete unfiltered')) {
            if (-not $raw.Contains($required)) {throw ('Missing raw source authority invariant: '+$required)}
        }
        $gate=Get-Content -Raw (Join-Path $root 'scripts/Invoke-StandardAuthorityGate.ps1')
        if (-not $gate.Contains('skill-repository-standard.Tests.ps1')) {throw 'The same authority gate must execute the raw ownership regression.'}
    }
}

Describe 'Validator platform authority routing' {
    # Scenario: The platform receipt contract changes while authority preparation stays in P5.3.
    # Purpose: Keep both existing authority workflows routed through the same gate and retain shared primitives in policy.
    It 'UnitT10_preserves_authority_gate_and_shared_primitive_policy' {
        $root = Split-Path -Parent $PSScriptRoot
        $policy = Get-Content -Raw (Join-Path $root 'docs/standards/standard-core-validation-v2.json') | ConvertFrom-Json
        foreach ($primitive in @('Open-PlatformDirectory','Open-PlatformFile','Assert-PlatformFileIdentity','Enter-PlatformLock','Start-PlatformOwnedProcess','Stop-PlatformOwnedProcess')) {
            $policy.processOwnership.primitives | Should -Contain $primitive
        }
        $policy.processOwnership.executableResolution | Should -Be 'resolve-links-then-no-follow-lease-and-revalidate-identity'
        $policy.processOwnership.argumentZero.nativeCommand | Should -Be 'original-command-path'
        $policy.processOwnership.argumentZero.wrapper | Should -Be 'original-interpreter-path'
        $policy.processOwnership.scriptFailurePolicy | Should -Be 'stop-on-error-and-propagate-last-native-exit-code'
        foreach ($name in @('commandPath','resolvedCommandPath')) {
            $policy.processOwnership.commandBinding | Should -Contain $name
        }
        $workflow = Get-Content -Raw (Join-Path $root '.github/workflows/standards-conformance.yml')
        $workflow.Contains('Invoke-StandardAuthorityGate.ps1') | Should -BeTrue
        $composition = Get-Content -Raw (Join-Path $root '.github/workflows/pr8-powershell-validation.yml')
        $composition.Contains('Invoke-StandardAuthorityGate.ps1') | Should -BeTrue
    }
}

Describe 'P11-pin authority workflow isolation' {
    # Scenario: Consumer templates are published without replacing either authority workflow.
    # Purpose: Keep the authority repository on its existing Composition and diagnostic gate while consumer CI evolves independently.
    It 'UnitT980_preserves_both_authority_workflow_entry_points' {
        $root=Split-Path -Parent $PSScriptRoot
        foreach($path in @('.github/workflows/pr8-powershell-validation.yml','.github/workflows/standards-conformance.yml')){
            $text=Get-Content -Raw -Encoding UTF8 (Join-Path $root $path)
            $text.Contains('Invoke-StandardAuthorityGate.ps1')|Should Be $true
            $text.Contains('consumer/workflows/consumer-gate.yml')|Should Be $false
        }
        foreach($path in @('consumer/workflows/consumer-gate.yml','consumer/workflows/central-lock.yml')){Test-Path -LiteralPath (Join-Path $root $path) -PathType Leaf|Should Be $true}
    }
}

Describe 'Formal consumer gate while the Lock rollout is pending' {
    BeforeAll {
        $script:RepositoryRoot = Split-Path -Parent $PSScriptRoot
        $script:FormalPath = Join-Path $script:RepositoryRoot 'consumer/workflows/consumer-gate.yml'
        function ConvertTo-ConsumerWorkflowLf([string]$Text) {
            $Text.Replace("`r`n", "`n").Replace("`r", "`n")
        }
        function Get-ConsumerWorkflowJobBlock([string]$Text,[string]$JobName,[string]$NextJobName) {
            $normalized = ConvertTo-ConsumerWorkflowLf $Text
            $pattern = '(?s)(?:\A|\n)  {0}:\n(?<body>.*?)(?=\n  {1}:)' -f
                [regex]::Escape($JobName), [regex]::Escape($NextJobName)
            $match = [regex]::Match($normalized, $pattern)
            if (-not $match.Success) { throw "Missing workflow job block: $JobName" }
            $match.Groups['body'].Value
        }
        $script:Formal = ConvertTo-ConsumerWorkflowLf (Get-Content -Raw -Encoding UTF8 $script:FormalPath)
        function ConvertFrom-ConsumerWorkflowYaml([string]$Text) {
            $lines = @($Text -split "`r?`n")
            $document = [ordered]@{ permissions = $null
             jobs = [ordered]@{} }
            $jobsLine = [Array]::IndexOf($lines,'jobs:')
            if($jobsLine-lt0){throw 'Workflow has no jobs mapping.'}
            foreach($line in $lines[0..($jobsLine-1)]){if($line-match'^permissions:\s*(.*)$'){$document.permissions=$Matches[1]}}
            $jobStarts=@()
            for($i=$jobsLine+1;$i-lt$lines.Count;$i++){if($lines[$i]-match'^  ([A-Za-z0-9_-]+):\s*$'){$jobStarts+=@([pscustomobject]@{Name=$Matches[1]
            Index=$i})}}
            for($j=0;$j-lt$jobStarts.Count;$j++){
                $start=$jobStarts[$j].Index
                $end=if($j+1-lt$jobStarts.Count){$jobStarts[$j+1].Index-1}else{$lines.Count-1}
                $job=[ordered]@{properties=[ordered]@{}
                permissions=[ordered]@{}
                outputs=[ordered]@{}
                steps=@()}
                $section=$null
                $step=$null
                for($i=$start+1;$i-le$end;$i++){
                    $line=$lines[$i]
                    if($line-match'^    (permissions|outputs|steps):\s*(.*)$'){
                        $section=$Matches[1]
                        if($section-eq'permissions'-and$Matches[2]-eq'{}'){$job.permissions=[ordered]@{}}
                        continue
                    }
                    if($line-match'^    ([A-Za-z0-9_-]+):\s*(.*)$'){
                        $section=$null
                        $key=$Matches[1]
                        $value=$Matches[2]
                        if($value-match'^\[(.*)\]$'){$value=@($Matches[1]-split','|ForEach-Object{$_.Trim()})}
                        $job.properties[$key]=$value
                        continue
                    }
                    if($section-in@('permissions','outputs')-and$line-match'^      ([A-Za-z0-9_-]+):\s*(.*)$'){$job[$section][$Matches[1]]=$Matches[2]
                    continue}
                    if($section-eq'steps'-and$line-match'^      - name:\s*(.*)$'){
                        $step=[ordered]@{name=$Matches[1]
                        properties=[ordered]@{}
                        env=[ordered]@{}
                        with=[ordered]@{}
                        run=''}
                        $job.steps+=,$step
                        continue
                    }
                    if($null-ne$step-and$line-match'^        (env|with):\s*$'){$stepSection=$Matches[1]
                    continue}
                    if($null-ne$step-and$line-match'^        run:\s*\|\s*$'){
                        $body=[Collections.Generic.List[string]]::new()
                        $i++
                        while($i-le$end-and($lines[$i]-match'^          |^\s*$')){$body.Add(($lines[$i]-replace'^          ',''))
                        $i++}
                        $i--
                        $step.run=$body-join"`n"
                        continue
                    }
                    if($null-ne$step-and$line-match'^        ([A-Za-z0-9_-]+):\s*(.*)$'){$stepSection=$null
                    $step.properties[$Matches[1]]=$Matches[2]
                    continue}
                    if($null-ne$step-and$null-ne$stepSection-and$line-match'^          ([A-Za-z0-9_-]+):\s*(.*)$'){$step[$stepSection][$Matches[1]]=$Matches[2]
                    continue}
                }
                $document.jobs[$jobStarts[$j].Name]=[pscustomobject]$job
            }
            [pscustomobject]$document
        }
        function Get-ConsumerWorkflowStep($Job,[string]$Name){$match=@($Job.steps|Where-Object name -ceq $Name)
        if($match.Count-ne1){throw "Missing unique step: $Name"}
        $match[0]}
        function Assert-CheckoutLineEndingSetup([string]$JobBlock) {
            $normalized=ConvertTo-ConsumerWorkflowLf $JobBlock
            $setupPattern='(?ms)^    steps:\n      - name: Configure Git checkout line endings\n        shell: pwsh\n        run: \|\n          git config --global core\.autocrlf false\n          git config --global core\.eol lf\n'
            $checkoutSetupMatches=[regex]::Matches($normalized,$setupPattern)
            if($checkoutSetupMatches.Count-ne1){throw 'Each checkout job must start with one canonical Git line-ending setup step.'}
            $firstCheckout=$normalized.IndexOf('uses: actions/checkout@',[StringComparison]::Ordinal)
            if($firstCheckout-lt0-or$checkoutSetupMatches[0].Index-ge$firstCheckout){throw 'Git line-ending setup must precede every checkout.'}
        }
        function Assert-FormalWorkflowStructure([string]$Text){
            $workflow=ConvertFrom-ConsumerWorkflowYaml $Text
            if($workflow.permissions-cne'{}'){throw 'Top-level permissions must be empty.'}
            foreach($name in @('gate','aggregate','report')){if($null-eq$workflow.jobs[$name]){throw "Missing job: $name"}}
            if($workflow.jobs.gate.permissions.contents-cne'read'-or$workflow.jobs.aggregate.permissions.contents-cne'read'){throw `
                'Gate and aggregate require contents read.'}
            if ($workflow.jobs.report.permissions.Count -ne 0) { throw 'Report job must use only its scoped App token.' }
            if ($workflow.jobs.aggregate.outputs.authorityCommit -cne '${{ steps.aggregate.outputs.authorityCommit }}') {
                throw 'Aggregate authority output is invalid.'
            }
            if (
                ($workflow.jobs.report.properties.needs -join ',') -cne 'gate,aggregate' -or
                $workflow.jobs.report.properties.if -cne "always() && github.event_name == 'pull_request_target'"
            ) { throw 'Report dependencies are invalid.' }
            $prepare=Get-ConsumerWorkflowStep $workflow.jobs.gate 'Prepare consumer gate'
            $validate=Get-ConsumerWorkflowStep $workflow.jobs.gate 'Validate consumer gate'
            $finalize=Get-ConsumerWorkflowStep $workflow.jobs.gate 'Finalize consumer gate'
            if (
                $prepare.env['STANDARD_VALIDATION_GITHUB_API_TOKEN'] -cne '${{ github.token }}' -or
                $null -ne $validate.env['STANDARD_VALIDATION_GITHUB_API_TOKEN'] -or
                $null -ne $finalize.env['STANDARD_VALIDATION_GITHUB_API_TOKEN']
            ) { throw 'Resolver token is not prepare-only.' }
            $token=Get-ConsumerWorkflowStep $workflow.jobs.report 'Create App token'
            if (
                $token.with.'permission-checks' -cne 'write' -or
                $token.with.owner -cne '${{ github.repository_owner }}' -or
                $token.with.repositories -cne '${{ github.event.repository.name }}'
            ) { throw 'App token scope is invalid.' }
            $publish=Get-ConsumerWorkflowStep $workflow.jobs.report 'Publish required checks'
            if (
                $publish.env.HEAD_SHA -cne '${{ github.event.pull_request.head.sha }}' -or
                $publish.env.AUTHORITY_COMMIT -cne '${{ needs.aggregate.outputs.authorityCommit }}'
            ) { throw 'Report binding is invalid.' }
            $expectedReportEnvironment = [ordered]@{
                GATE_RESULT='${{ needs.gate.result }}'
                AGGREGATE_RESULT='${{ needs.aggregate.result }}'
                RUN_ID='${{ github.run_id }}'
                BASE_SHA='${{ github.sha }}'
            }
            foreach ($name in $expectedReportEnvironment.Keys) {
                if ($publish.env[$name] -cne $expectedReportEnvironment[$name]) {
                    throw "Report environment binding is invalid: $name"
                }
            }
            $payloadBindings = @(
                'conclusion=failure', 'GATE_RESULT" == success && "$AGGREGATE_RESULT" == success',
                'head_sha="$HEAD_SHA"', 'external_id="$RUN_ID:$BASE_SHA"'
            )
            foreach ($required in $payloadBindings) {
                if (-not $publish.run.Contains($required)) {
                    throw "Report payload is invalid: $required"
                }
            }
            $workflow
        }
        $script:FormalYaml=Assert-FormalWorkflowStructure $script:Formal
    }

    # Scenario: The formal template checks out explicit base and candidate refs for PR and push.
    # Purpose: Revision binding cannot be inferred from an ambient checkout.
    It 'UnitT10_declares_formal_event_refs_and_all_three_revision_inputs' {
        $requiredBindings = @(
            'pull_request_target:', 'push:', 'github.event.before', 'github.sha',
            "format('refs/pull/{0}/merge'", 'GATE_BASE_REVISION', 'GATE_CANDIDATE_REVISION',
            'GATE_HEAD_REVISION', '-BaseRevision', '-CandidateRevision', '-HeadRevision'
        )
        foreach ($required in $requiredBindings) { $script:Formal | Should -Match ([regex]::Escape($required)) }
        $script:Formal | Should -Match 'fetch-depth: 2'
        $script:Formal | Should -Match 'persist-credentials: false'
    }

    # Scenario: PR checkout 之後到 transition push 判斷之前有兩次可選的重試。
    # Purpose: 限制重試次數與等待時間，並保留原本的 checkout 設定及憑證邊界。
    It 'UnitT12_bounds_merge_ref_retries_to_two_pull_request_target_checkouts' {
        $gate = $script:FormalYaml.jobs.gate
        $checkout = Get-ConsumerWorkflowStep $gate 'Checkout candidate'
        $stepNames = @($gate.steps.name)
        $start = [array]::IndexOf($stepNames, 'Checkout candidate') + 1
        $end = [array]::IndexOf($stepNames, 'Detect transition push') - 1
        ($end - $start + 1) | Should -Be 6
        $steps = @($gate.steps[$start..$end])
        ($steps.properties | ForEach-Object { $_['id'] }) -join ',' | Should -BeExactly `
            'merge_ref_status,wait_merge_ref_retry_1,checkout_candidate_retry_1,merge_ref_status_after_retry_1,wait_merge_ref_retry_2,checkout_candidate_retry_2'

        $prOnly = "github.event_name == 'pull_request_target'"
        $firstRetry = "$prOnly && steps.merge_ref_status.outputs.retry == 'true'"
        $secondRetry = "$prOnly && steps.merge_ref_status_after_retry_1.outputs.retry == 'true'"
        $conditions = @($prOnly, $firstRetry, $firstRetry, $firstRetry, $secondRetry, $secondRetry)
        for ($index = 0; $index -lt $steps.Count; $index++) {
            $steps[$index].name | Should -Not -BeNullOrEmpty
            $steps[$index].properties['if'] | Should -BeExactly $conditions[$index]
            $steps[$index].properties.Contains('continue-on-error') | Should -Be $false
        }
        $steps[1].run.Trim() | Should -BeExactly 'Start-Sleep -Seconds 20'
        $steps[4].run.Trim() | Should -BeExactly 'Start-Sleep -Seconds 40'
        foreach ($verify in @($steps[0], $steps[3])) {
            $verify.properties['shell'] | Should -BeExactly 'pwsh'
            $verify.env.Count | Should -Be 2
            $verify.env['PR_BASE'] | Should -BeExactly '${{ github.sha }}'
            $verify.env['PR_HEAD'] | Should -BeExactly '${{ github.event.pull_request.head.sha }}'
            $verify.run | Should -Not -Match '(?i)\b(token|secret)s?\b'
        }
        foreach ($retry in @($steps[2], $steps[5])) {
            $retry.properties['uses'] | Should -Match '^actions/checkout@[0-9a-f]{40}\b'
            $retry.properties['uses'] | Should -BeExactly $checkout.properties['uses']
            $retry.env.Count | Should -Be 0
            $retry.with.Count | Should -Be 4
            $retry.with['path'] | Should -BeExactly 'candidate'
            $retry.with['ref'] | Should -BeExactly $checkout.with['ref']
            $retry.with['fetch-depth'] | Should -BeExactly '0'
            $retry.with['persist-credentials'] | Should -BeExactly 'false'
        }
    }

    # Scenario: 兩個檢查步驟分別讀到事件指定的 parents、較新的 base、舊 head 或非合併提交。
    # Purpose: 只有 head 尚未對上或缺少完整的 parent 資訊時才重試。
    It 'UnitT13_retries_stale_merge_heads_but_leaves_base_mismatches_to_authority' {
        $base = 'a' * 40
        $head = 'b' * 40
        $other = 'c' * 40
        $cases = @(
            @{ Parents = "$base $head"; Retry = 'false' }
            @{ Parents = "$other $head"; Retry = 'false' }
            @{ Parents = "$base $other"; Retry = 'true' }
            @{ Parents = $base; Retry = 'true' }
        )
        $verifications = @($script:FormalYaml.jobs.gate.steps | Where-Object {
            $_.properties['id'] -in @('merge_ref_status', 'merge_ref_status_after_retry_1')
        })
        $verifications.Count | Should -Be 2
        $savedEnvironment = @{}
        foreach ($name in @('PR_BASE', 'PR_HEAD', 'GITHUB_OUTPUT')) {
            $savedEnvironment[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
        }
        try {
            $env:PR_BASE = $base
            $env:PR_HEAD = $head
            $env:GITHUB_OUTPUT = Join-Path $TestDrive 'merge-ref-output'
            function git {
                ($args -join ' ') | Should -BeExactly '-C candidate show -s --format=%P HEAD'
                $case.Parents
            }
            foreach ($verify in $verifications) {
                $scriptBlock = [scriptblock]::Create($verify.run)
                foreach ($case in $cases) {
                    [IO.File]::WriteAllText($env:GITHUB_OUTPUT, '')
                    # 以真正的原生命令讓 $LASTEXITCODE 為 0，不直接指派自動變數。
                    & (Get-Process -Id $PID).Path -NoProfile -NonInteractive -Command 'exit 0'
                    & $scriptBlock
                    (Get-Content -LiteralPath $env:GITHUB_OUTPUT) | Should -BeExactly "retry=$($case.Retry)"
                }
            }
        } finally {
            foreach ($name in $savedEnvironment.Keys) {
                [Environment]::SetEnvironmentVariable($name, $savedEnvironment[$name], 'Process')
            }
        }
    }

    # Scenario: Every checkout job starts by disabling hosted-runner line-ending conversion.
    # Purpose: Base and candidate protected bytes remain LF before any checkout, and deleting any one setup step makes the contract fail.
    It 'UnitT15_configures_lf_before_every_checkout_and_rejects_each_step_deletion' {
        foreach ($job in @(@{Name='gate'; Next='aggregate'; Checkouts=3},
                            @{Name='aggregate'; Next='report'; Checkouts=1})) {
            $block = Get-ConsumerWorkflowJobBlock $script:Formal $job.Name $job.Next
            Assert-CheckoutLineEndingSetup $block
            [regex]::Matches($block, 'fetch-depth: 2').Count | Should -Be 1
            [regex]::Matches($block, 'fetch-depth: 0').Count | Should -Be $job.Checkouts
            $setup=[regex]::Match((ConvertTo-ConsumerWorkflowLf $block),
                '(?ms)^    steps:\n(?<step>      - name: Configure Git checkout line endings\n        shell: pwsh\n        run: \|\n          git config --global core\.autocrlf false\n          git config --global core\.eol lf\n)')
            $setup.Success|Should -Be $true
            $mutant=(ConvertTo-ConsumerWorkflowLf $block).Remove($setup.Groups['step'].Index,$setup.Groups['step'].Length)
            {Assert-CheckoutLineEndingSetup $mutant}|Should -Throw
        }
    }

    # Scenario: pull_request_target 的 candidate checkout 已完成，合併提交與 PR head 的 SHA 不同。
    # Purpose: Bind 讀取最後一次成功 checkout 的 HEAD，並把該 SHA 傳給 Prepare、Validate 與 Finalize。
    It 'UnitT16_binds_the_checked_out_candidate_head_after_retries_for_all_gate_phases' {
        $gate = $script:FormalYaml.jobs.gate
        $bind = Get-ConsumerWorkflowStep $gate 'Bind gate inputs'
        $bindIndex = [array]::IndexOf($gate.steps, $bind)
        $candidateCheckouts = @($gate.steps | Where-Object {
            $_.properties['uses'] -match '^actions/checkout@' -and $_.with['path'] -ceq 'candidate'
        })
        foreach ($checkout in $candidateCheckouts) {
            [array]::IndexOf($gate.steps, $checkout) | Should -BeLessThan $bindIndex
        }

        $candidateSha = 'c' * 40
        $environment = @{
            EVENT_NAME = 'pull_request_target'
            PR_BASE = 'a' * 40
            PR_HEAD = 'b' * 40
            REPOSITORY_URL = 'https://example.test/consumer.git'
            GITHUB_ENV = Join-Path $TestDrive 'gate-inputs.env'
        }
        $savedEnvironment = @{}
        try {
            foreach ($name in $environment.Keys) {
                $savedEnvironment[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
                [Environment]::SetEnvironmentVariable($name, $environment[$name], 'Process')
            }
            function go { 'go version go1.25.0 windows/amd64' }
            function git {
                ($args -join ' ') | Should -BeExactly '-C candidate rev-parse HEAD'
                $candidateSha
            }
            & ([scriptblock]::Create($bind.run))
            $candidateBinding = Get-Content -LiteralPath $env:GITHUB_ENV | Where-Object { $_ -clike 'GATE_CANDIDATE_REVISION=*' }
            ($candidateBinding -join "`n") | Should -BeExactly "GATE_CANDIDATE_REVISION=$candidateSha"
        } finally {
            foreach ($name in $savedEnvironment.Keys) {
                [Environment]::SetEnvironmentVariable($name, $savedEnvironment[$name], 'Process')
            }
        }

        foreach ($phase in @('Prepare', 'Validate', 'Finalize')) {
            $step = Get-ConsumerWorkflowStep $gate "$phase consumer gate"
            [array]::IndexOf($gate.steps, $step) | Should -BeGreaterThan $bindIndex
            $step.run | Should -Match '(?:^|\s)-CandidateRevision \$env:GATE_CANDIDATE_REVISION(?=\s|$)'
        }
    }

    # Scenario: Aggregate jobs repeat the same event-specific base, candidate, and head bindings as their platform legs.
    # Purpose: A clean aggregate runner cannot infer revisions from downloaded receipts or ambient checkout state.
    It 'UnitT25_repeats_explicit_revision_bindings_in_the_formal_aggregate_job' {
        $formalAggregate=Get-ConsumerWorkflowJobBlock $script:Formal 'aggregate' 'report'
        $formalBindings = @(
            'github.event.before', 'github.sha', "format('refs/pull/{0}/merge'", '-BaseRevision $base',
            '-CandidateRevision $candidate', '-HeadRevision $head', '-Phase aggregate', '-Platform aggregate'
        )
        foreach ($required in $formalBindings) { $formalAggregate | Should -Match ([regex]::Escape($required)) }
    }

    # Scenario: The same aggregate job text is extracted from LF and CRLF workflow content.
    # Purpose: Windows checkout line endings cannot erase the revision-binding assertions.
    It 'UnitT27_extracts_identical_aggregate_jobs_from_lf_and_crlf_text' {
        $crlf = $script:Formal.Replace("`n", "`r`n")
        Get-ConsumerWorkflowJobBlock $crlf 'aggregate' 'report' |
            Should -BeExactly (Get-ConsumerWorkflowJobBlock $script:Formal 'aggregate' 'report')
    }

    # Scenario: Token acquisition is limited to prepare in the formal template.
    # Purpose: Validate, finalize, aggregate, and candidate subprocesses receive no workflow credential.
    It 'UnitT30_exposes_the_workflow_token_only_to_the_prepare_step' {
        $formalPrepare=Get-ConsumerWorkflowStep $script:FormalYaml.jobs.gate 'Prepare consumer gate'
        $formalPrepare.env.STANDARD_VALIDATION_GITHUB_API_TOKEN | Should -Be '${{ github.token }}'
        foreach ($step in @($script:FormalYaml.jobs.gate.steps | Where-Object name -ne 'Prepare consumer gate')) {
            $step.env['STANDARD_VALIDATION_GITHUB_API_TOKEN'] | Should -BeNullOrEmpty
        }
    }

    # Scenario: The first main push after conversion has no base bootstrap.
    # Purpose: Only that exact push is skipped and all other missing-base cases fail.
    It 'UnitT40_contains_the_fixed_transition_push_skip' {
        $requiredBarriers = @(
            'transition push, gate skipped', '-not (Test-Path -LiteralPath $base)',
            'Test-Path -LiteralPath $candidate -PathType Leaf', 'Protected base bootstrap is missing'
        )
        foreach ($required in $requiredBarriers) { $script:Formal | Should -Match ([regex]::Escape($required)) }
    }

    # Scenario: Candidate execution and App reporting have separate jobs and secrets.
    # Purpose: Push has no report/environment and report never checks out or downloads candidate artifacts.
    It 'UnitT50_separates_app_reporting_from_candidate_execution' {
        $report=$script:FormalYaml.jobs.report
        $report.properties.environment | Should -Be 'consumer-gate'
        @($report.steps|Where-Object{$_['properties']['uses']-match'actions/checkout|download-artifact'}).Count|Should -Be 0
        $publish=Get-ConsumerWorkflowStep $report 'Publish required checks'
        foreach($context in @('repository-contract','skill-validator','skill-tools')){$publish.run|Should -Match $context}
        $script:Formal | Should -Not -Match 'strict_required_status_checks_policy'
    }

    # Scenario: Security-sensitive workflow fields are mutated after parsing.
    # Purpose: Token movement, unconditional success, and wrong head SHA must fail structural validation.
    It 'UnitT55_rejects_security_sensitive_workflow_mutations' {
        $credential = '          STANDARD_VALIDATION_GITHUB_API_TOKEN: ${{ github.token }}' + "`n"
        $validate = Get-ConsumerWorkflowStep $script:FormalYaml.jobs.gate 'Validate consumer gate'
        $validation = "      - name: Validate consumer gate`n" +
            '        if: ' + $validate.properties['if'] + "`n        shell: pwsh`n        env:`n"
        $tokenMoved = $script:Formal.Replace($credential, '').Replace($validation, $validation + $credential)
        $movedGate = (ConvertFrom-ConsumerWorkflowYaml $tokenMoved).jobs.gate
        $movedPrepare = Get-ConsumerWorkflowStep $movedGate 'Prepare consumer gate'
        $movedValidate = Get-ConsumerWorkflowStep $movedGate 'Validate consumer gate'
        $movedPrepare.env.Contains('STANDARD_VALIDATION_GITHUB_API_TOKEN') | Should -Be $false
        $movedValidate.env['STANDARD_VALIDATION_GITHUB_API_TOKEN'] | Should -BeExactly '${{ github.token }}'
        {Assert-FormalWorkflowStructure $tokenMoved} | Should -Throw 'Resolver token is not prepare-only.'
        $alwaysSuccess=$script:Formal.Replace('conclusion=failure','conclusion=success')
        {Assert-FormalWorkflowStructure $alwaysSuccess}|Should -Throw
        $wrongHead=$script:Formal.Replace('HEAD_SHA: ${{ github.event.pull_request.head.sha }}','HEAD_SHA: ${{ github.sha }}')
        {Assert-FormalWorkflowStructure $wrongHead}|Should -Throw
    }

    # Scenario: Expressions are treated as YAML data and never interpolated into shell source.
    # Purpose: Event-controlled values reach scripts only through env variables.
    It 'UnitT70_has_no_github_expression_inside_run_blocks' {
                $blocks = [regex]::Matches($script:Formal,'(?ms)^[ \t]+run:[ \t]*\|[ \t]*\r?\n(?<body>(?:[ \t]{10,}[^\r\n]*(?:\r?\n|$))*)')
        foreach ($block in $blocks) { $block.Groups['body'].Value | Should -Not -Match '\$\{\{' }
    }

    # Scenario: All external actions are immutable and caches are absent.
    # Purpose: Template supply-chain behavior remains reviewable and non-persistent.
    It 'UnitT80_pins_actions_and_avoids_cache_or_persisted_credentials' {
               $script:Formal | Should -Not -Match 'actions/cache|persist-credentials:\s*true'
        foreach ($use in [regex]::Matches($script:Formal,'(?m)^\s*uses:\s*([^\s#]+)')) { $use.Groups[1].Value | Should -Match '@[0-9a-f]{40}$' }
    }
}

Describe 'SYP354 trust-anchor tool workflow isolation' {
    # Scenario: Interactive private-key tooling is added beside the authority workflows while rotation remains an approval-boundary change.
    # Purpose: Prevent any workflow from treating tools in the same unmerged change as fingerprint approval for that change.
    It 'UnitT10_forbids_same_change_tools_from_authorizing_rotation' {
        $root=Split-Path -Parent $PSScriptRoot
        $standard=Get-Content -Raw -Encoding UTF8 (Join-Path $root 'docs/standards/skill-repository-standard.md')
        $standard | Should Match 'Trust-anchor rotation changes the approval boundary and \*\*MUST\*\* merge only after the user verifies the proposed fingerprints with an independent tool that is not supplied by the same unmerged change\.'
        foreach($relative in @('.github/workflows/standards-conformance.yml','.github/workflows/pr8-powershell-validation.yml')){
            $workflow=Get-Content -Raw -Encoding UTF8 (Join-Path $root $relative)
            $workflow | Should Match 'Invoke-StandardAuthorityGate\.ps1'
            $workflow | Should Not Match 'trust-anchor/(New-TrustAnchorKeyPair|ConvertTo-TrustAnchorPublicKeyXml|Get-TrustAnchorFingerprint)\.ps1'
            $workflow | Should Not Match '(?i)trust-anchor.*(approve|authorize|merge)'
        }
    }
}

Describe 'SYP536 Unicode check required-context guard' -Tag 'SYP536' {
    # Scenario: a central native PowerShell package check is added without changing formal tool routing.
    # Purpose: preserve the three reviewed required contexts and prevent an accidental Unicode context.
    It 'UnitT10_preserves_the_existing_required_contexts' {
        $root=Split-Path -Parent $PSScriptRoot
        $interface=Get-Content -Raw -Encoding UTF8 (Join-Path $root 'consumer/consumer-gate-interface.json')|ConvertFrom-Json

        (@($interface.requiredContexts)-join '|')|Should -BeExactly 'repository-contract|skill-validator|skill-tools'
    }
}

Describe 'CI runner prerequisite provisioning' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '../scripts/ci/RunnerPrerequisites.psm1') -Force
    }

    # Scenario: jq reports the pinned version but returns it again when given JSON.
    # Purpose: Prevent a version-only wrapper from satisfying report job preflight.
    It 'UnitT01_rejects a jq wrapper that cannot evaluate JSON' {
        $wrapper = Join-Path $TestDrive 'jq-version-only.ps1'
        Set-Content -LiteralPath $wrapper -Value "'jq-1.7.1'; exit 0"
        Get-RunnerNativeToolVersion jq $wrapper | Should -BeNullOrEmpty
    }

    # Scenario: The selected jq processes the JSON but exits unsuccessfully.
    # Purpose: Require both the expected result and a successful process exit.
    It 'UnitT02_rejects a jq probe with a nonzero exit status' {
        $wrapper = Join-Path $TestDrive 'jq-nonzero.ps1'
        Set-Content -LiteralPath $wrapper -Value @'
if ($args[0] -ceq '--version') { 'jq-1.7.1'; exit 0 }
42
exit 2
'@
        Get-RunnerNativeToolVersion jq $wrapper | Should -BeNullOrEmpty
    }

    # Scenario: The same selected executable reports a version and processes the known probe.
    # Purpose: Verify the complete jq probe succeeds with valid output.
    It 'UnitT03_accepts a jq probe only when the known input yields the expected result' {
        $wrapper = Join-Path $TestDrive 'jq-functional.ps1'
        Set-Content -LiteralPath $wrapper -Value @'
if ($args[0] -ceq '--version') { 'jq-1.7.1'; exit 0 }
if ($args[0] -cne '-er' -or $args[1] -cne '.counts | add') { exit 2 }
$payload = @($input)[0] | ConvertFrom-Json
($payload.counts | Measure-Object -Sum).Sum.ToString()
exit 0
'@
        (Get-RunnerNativeToolVersion jq $wrapper).ToString() | Should -BeExactly '1.7.1'
    }

    # Scenario: Git can report its version, but its execution path has no HTTPS helper.
    # Purpose: Require the selected Git to start the helper and complete its offline capability handshake.
    It 'UnitT04_rejects Git without its HTTPS transport helper' {
        $git = (Get-Command git -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
        $previousExecPath = $env:GIT_EXEC_PATH
        $previousPath = $env:PATH
        (Get-RunnerNativeToolVersion git $git) | Should -Not -BeNullOrEmpty
        try {
            $env:GIT_EXEC_PATH = (New-Item -ItemType Directory -Path (Join-Path $TestDrive 'empty-git-exec-path')).FullName
            $env:PATH = $env:GIT_EXEC_PATH
            (& $git --version) | Should -Match '^git version '
            Get-RunnerNativeToolVersion git $git | Should -BeNullOrEmpty
        } finally {
            $env:GIT_EXEC_PATH = $previousExecPath
            $env:PATH = $previousPath
        }
    }

    # Scenario: Git reports its version and transport capabilities but cannot initialize a repository.
    # Purpose: Require the selected executable to perform a local Git operation.
    It 'UnitT07_rejects Git that cannot initialize a repository' {
        Mock Test-RunnerGitHttps { $true } -ModuleName RunnerPrerequisites
        $wrapper = Join-Path $TestDrive 'git-no-init.ps1'
        Set-Content -LiteralPath $wrapper -Value @'
if ($args[0] -ceq '--version') { 'git version 2.51.2'; exit 0 }
exit 1
'@
        Get-RunnerNativeToolVersion git $wrapper | Should -BeNullOrEmpty
    }

    # Scenario: A Python wrapper reports a version but cannot run isolated Python code.
    # Purpose: Require an interpreter that can execute the offline semantic suite's startup mode.
    It 'UnitT05_rejects a Python wrapper that only reports its version' {
        $wrapper = Join-Path $TestDrive 'python-version-only.ps1'
        Set-Content -LiteralPath $wrapper -Value @'
if ($args[0] -ceq '--version') { 'Python 3.12.10'; exit 0 }
exit 1
'@
        Get-RunnerNativeToolVersion python $wrapper | Should -BeNullOrEmpty
    }

    if (-not $IsWindows) {
        # Scenario: The Unix job PATH has a working python3 and no python or package manager.
        # Purpose: Verify that preflight publishes and revalidates a python link to that interpreter offline.
        It 'InterT06_provisions the missing Unix python name from python3' {
            $initializer = Join-Path $PSScriptRoot '../scripts/ci/Initialize-Runner.ps1'
            $python3 = (Get-Command python3 -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
            $expectedVersion = Get-RunnerNativeToolVersion python3 $python3
            $root = (New-Item -ItemType Directory -Path (Join-Path $TestDrive 'python-alias')).FullName
            $bin = (New-Item -ItemType Directory -Path (Join-Path $root 'bin')).FullName
            $python3Link = (New-Item -ItemType SymbolicLink -Path (Join-Path $bin 'python3') -Target $python3).FullName
            $previousPath = $env:PATH
            $previousRunnerTemp = $env:RUNNER_TEMP
            $previousGitHubPath = $env:GITHUB_PATH
            try {
                $env:PATH = $bin
                $env:RUNNER_TEMP = $root
                $env:GITHUB_PATH = Join-Path $root 'github-path'
                & $initializer -Tools python
                $python = (Get-Command python -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
                (Get-Item -LiteralPath $python).LinkTarget | Should -BeExactly $python3Link
                (Get-RunnerNativeToolVersion python $python) | Should -Be $expectedVersion
                (Get-Content -LiteralPath $env:GITHUB_PATH) | Should -BeExactly (Split-Path -Parent $python)
            } finally {
                $env:PATH = $previousPath
                $env:RUNNER_TEMP = $previousRunnerTemp
                $env:GITHUB_PATH = $previousGitHubPath
            }
        }
    }

    It 'uses a working tool without attempting installation' {
        $state = @{ Repairs = 0 }
        Invoke-RunnerPrerequisite 'fake tool' { '1.0' } { $state.Repairs++ } 'Install fake-package.'
        $state.Repairs | Should -Be 0
    }

    It 'installs an absent tool and probes again before reporting success' {
        $state = @{ Probes = 0; Repairs = 0 }
        Invoke-RunnerPrerequisite 'fake tool' {
            $state.Probes++
            if ($state.Repairs -eq 1) { '1.0' }
        } { $state.Repairs++ } 'Install fake-package.'
        $state.Probes | Should -Be 2
        $state.Repairs | Should -Be 1
    }

    It 'rejects a package install that leaves the tool unusable' {
        $state = @{ Repairs = 0 }
        $failure = try {
            Invoke-RunnerPrerequisite 'fake tool' { $null } { $state.Repairs++ } 'Install fake-package.'
        } catch { $_.Exception.Message }
        $state.Repairs | Should -Be 1
        $failure | Should -Match 'fake tool is missing or unusable'
        $failure | Should -Match 'Install fake-package'
    }

    It 'includes the prerequisite and remediation when provisioning itself fails' {
        $failure = try {
            Invoke-RunnerPrerequisite 'fake tool' { $null } { throw 'package service unavailable' } 'Install fake-package.'
        } catch { $_.Exception.Message }
        $failure | Should -Match 'fake tool provisioning failed'
        $failure | Should -Match 'Install fake-package'
        $failure | Should -Match 'package service unavailable'
    }

    It 'recovers from transient installation failures with exponential backoff' {
        $state = @{ Attempts = 0; Delays = [Collections.Generic.List[int]]::new() }
        Invoke-RunnerInstallRetry 'Pester 4.10.1' {
            $state.Attempts++
            if ($state.Attempts -lt 3) { throw 'Package unavailable' }
        } { param($Seconds) $state.Delays.Add($Seconds) }
        $state.Attempts | Should -Be 3
        ($state.Delays -join ',') | Should -Be '2,4'
    }

    It 'stops after four failed attempts and preserves the final failure' {
        $state = @{ Attempts = 0; Delays = [Collections.Generic.List[int]]::new() }
        $failure = try {
            Invoke-RunnerInstallRetry 'Pester 4.10.1' {
                $state.Attempts++
                throw 'Package unavailable'
            } { param($Seconds) $state.Delays.Add($Seconds) }
        } catch { $_.Exception.Message }
        $failure | Should -Be 'Package unavailable'
        $state.Attempts | Should -Be 4
        ($state.Delays -join ',') | Should -Be '2,4,8'
    }
}
