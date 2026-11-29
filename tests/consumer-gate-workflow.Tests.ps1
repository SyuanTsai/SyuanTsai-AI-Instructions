Describe 'Consumer gate workflow templates' {
    BeforeAll {
        $script:RepositoryRoot = Split-Path -Parent $PSScriptRoot
        $script:FormalPath = Join-Path $script:RepositoryRoot 'consumer/workflows/consumer-gate.yml'
        $script:TransitionPath = Join-Path $script:RepositoryRoot 'consumer/workflows/consumer-gate-transition.yml'
        $script:ProbePath = Join-Path $script:RepositoryRoot '.github/workflows/consumer-transition-probe.yml'
        Import-Module (Join-Path $script:RepositoryRoot 'scripts/consumer/ConsumerGate.psm1') -Force
        $script:DeadlineBudget=Get-GateDeadlineBudget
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
        $script:Transition = ConvertTo-ConsumerWorkflowLf (Get-Content -Raw -Encoding UTF8 $script:TransitionPath)
        $script:Probe = ConvertTo-ConsumerWorkflowLf (Get-Content -Raw -Encoding UTF8 $script:ProbePath)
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
                $prepare.env.STANDARD_VALIDATION_GITHUB_API_TOKEN -cne '${{ github.token }}' -or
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
                if (-not $publish.run.Contains($required,[StringComparison]::Ordinal)) {
                    throw "Report payload is invalid: $required"
                }
            }
            $workflow
        }
        $script:FormalYaml=Assert-FormalWorkflowStructure $script:Formal
        $script:TransitionYaml=ConvertFrom-ConsumerWorkflowYaml $script:Transition
    }

    # Scenario: The formal template checks out explicit base and candidate refs for PR and push.
    # Purpose: Revision binding cannot be inferred from an ambient checkout.
    It 'UnitT10_declares_formal_event_refs_and_all_three_revision_inputs' {
        $requiredBindings = @(
            'pull_request_target:', 'push:', 'github.event.before', 'github.sha',
            "format('refs/pull/{0}/merge'", 'GATE_BASE_REVISION', 'GATE_CANDIDATE_REVISION',
            'GATE_HEAD_REVISION', '-BaseRevision', '-CandidateRevision', '-HeadRevision'
        )
        foreach ($required in $requiredBindings) { $script:Formal | Should Match ([regex]::Escape($required)) }
        $script:Formal | Should Match 'fetch-depth: 2'
         $script:Formal | Should Match 'persist-credentials: false'
    }

    # Scenario: PR checkout 之後到 transition push 判斷之前有兩次可選的重試。
    # Purpose: 限制重試次數與等待時間，並保留原本的 checkout 設定及憑證邊界。
    It 'UnitT12_bounds_merge_ref_retries_to_two_pull_request_target_checkouts' {
        $gate = $script:FormalYaml.jobs.gate
        $checkout = Get-ConsumerWorkflowStep $gate 'Checkout candidate'
        $stepNames = @($gate.steps.name)
        $start = [array]::IndexOf($stepNames, 'Checkout candidate') + 1
        $end = [array]::IndexOf($stepNames, 'Detect transition push') - 1
        ($end - $start + 1) | Should Be 6
        $steps = @($gate.steps[$start..$end])
        ($steps.properties | ForEach-Object { $_['id'] }) -join ',' | Should BeExactly `
            'merge_ref_status,wait_merge_ref_retry_1,checkout_candidate_retry_1,merge_ref_status_after_retry_1,wait_merge_ref_retry_2,checkout_candidate_retry_2'

        $prOnly = "github.event_name == 'pull_request_target'"
        $firstRetry = "$prOnly && steps.merge_ref_status.outputs.retry == 'true'"
        $secondRetry = "$prOnly && steps.merge_ref_status_after_retry_1.outputs.retry == 'true'"
        $conditions = @($prOnly, $firstRetry, $firstRetry, $firstRetry, $secondRetry, $secondRetry)
        for ($index = 0; $index -lt $steps.Count; $index++) {
            $steps[$index].name | Should Not BeNullOrEmpty
            $steps[$index].properties['if'] | Should BeExactly $conditions[$index]
            $steps[$index].properties.Contains('continue-on-error') | Should Be $false
        }
        $steps[1].run.Trim() | Should BeExactly 'Start-Sleep -Seconds 20'
        $steps[4].run.Trim() | Should BeExactly 'Start-Sleep -Seconds 40'
        foreach ($verify in @($steps[0], $steps[3])) {
            $verify.properties['shell'] | Should BeExactly 'pwsh'
            $verify.env.Count | Should Be 2
            $verify.env['PR_BASE'] | Should BeExactly '${{ github.sha }}'
            $verify.env['PR_HEAD'] | Should BeExactly '${{ github.event.pull_request.head.sha }}'
            $verify.run | Should Not Match '(?i)\b(token|secret)s?\b'
        }
        foreach ($retry in @($steps[2], $steps[5])) {
            $retry.properties['uses'] | Should Match '^actions/checkout@[0-9a-f]{40}\b'
            $retry.properties['uses'] | Should BeExactly $checkout.properties['uses']
            $retry.env.Count | Should Be 0
            $retry.with.Count | Should Be 4
            $retry.with['path'] | Should BeExactly 'candidate'
            $retry.with['ref'] | Should BeExactly $checkout.with['ref']
            $retry.with['fetch-depth'] | Should BeExactly '0'
            $retry.with['persist-credentials'] | Should BeExactly 'false'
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
        $verifications.Count | Should Be 2
        $savedEnvironment = @{}
        foreach ($name in @('PR_BASE', 'PR_HEAD', 'GITHUB_OUTPUT')) {
            $savedEnvironment[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
        }
        try {
            $env:PR_BASE = $base
            $env:PR_HEAD = $head
            $env:GITHUB_OUTPUT = Join-Path $TestDrive 'merge-ref-output'
            function git {
                ($args -join ' ') | Should BeExactly '-C candidate show -s --format=%P HEAD'
                $case.Parents
            }
            foreach ($verify in $verifications) {
                $scriptBlock = [scriptblock]::Create($verify.run)
                foreach ($case in $cases) {
                    [IO.File]::WriteAllText($env:GITHUB_OUTPUT, '')
                    # 以真正的原生命令讓 $LASTEXITCODE 為 0，不直接指派自動變數。
                    & (Get-Process -Id $PID).Path -NoProfile -NonInteractive -Command 'exit 0'
                    & $scriptBlock
                    (Get-Content -LiteralPath $env:GITHUB_OUTPUT) | Should BeExactly "retry=$($case.Retry)"
                }
            }
        } finally {
            foreach ($name in $savedEnvironment.Keys) {
                [Environment]::SetEnvironmentVariable($name, $savedEnvironment[$name], 'Process')
            }
        }
    }

    # Scenario: 重試已結束，但 candidate 的 parents 仍與事件不符。
    # Purpose: Prepare 仍呼叫受保護的 bootstrap，並由 Assert-Revisions 拒絕不符的 parents。
    It 'UnitT14_preserves_the_protected_bootstrap_parent_check_after_retries' {
        $prepare = Get-ConsumerWorkflowStep $script:FormalYaml.jobs.gate 'Prepare consumer gate'
        $prepare.properties['if'] | Should BeExactly "steps.transition_push.outputs.skip != 'true'"
        $prepare.run | Should Match ([regex]::Escape('& ./base/scripts/Invoke-PinnedAuthority.ps1 -Phase prepare'))
        $bootstrap = Get-Content -Raw -Encoding UTF8 (Join-Path $script:RepositoryRoot 'consumer/bootstrap/Invoke-PinnedAuthority.ps1')
        $bootstrap | Should Match ([regex]::Escape('Assert-Revisions $TriggerEvent $BaseRevision $CandidateRevision $HeadRevision $BaseRoot $CandidateRoot'))
        $bootstrap | Should Match ([regex]::Escape('if ($parents.Count -ne 2 -or $parents[0] -cne $Base -or $parents[1] -cne $Head) { Throw-ConsumerResult FAILED'))
    }

    # Scenario: Every checkout job starts by disabling hosted-runner line-ending conversion.
    # Purpose: Base and candidate protected bytes remain LF before any checkout, and deleting any one setup step makes the contract fail.
    It 'UnitT15_configures_lf_before_every_checkout_and_rejects_each_step_deletion' {
        $jobs=@(
            [pscustomobject]@{Text=$script:Formal;Name='gate';Next='aggregate'},
            [pscustomobject]@{Text=$script:Formal;Name='aggregate';Next='report'},
            [pscustomobject]@{Text=$script:Transition;Name='gate';Next='aggregate'},
            [pscustomobject]@{Text=$script:Transition;Name='aggregate';Next='repository-contract'}
        )
        foreach($case in $jobs){
            $block=Get-ConsumerWorkflowJobBlock $case.Text $case.Name $case.Next
            Assert-CheckoutLineEndingSetup $block
            if($case.Text -ceq $script:Formal){
                @([regex]::Matches($block,'fetch-depth: 2')).Count|Should Be 1
                $candidateCheckouts = if ($case.Name -ceq 'gate') { 3 } else { 1 }
                @([regex]::Matches($block,'fetch-depth: 0')).Count|Should Be $candidateCheckouts
            } else {
                @([regex]::Matches($block,'fetch-depth: 2')).Count|Should Be 2
                @([regex]::Matches($block,'fetch-depth: 0')).Count|Should Be 0
            }
            $setup=[regex]::Match((ConvertTo-ConsumerWorkflowLf $block),
                '(?ms)^    steps:\n(?<step>      - name: Configure Git checkout line endings\n        shell: pwsh\n        run: \|\n          git config --global core\.autocrlf false\n          git config --global core\.eol lf\n)')
            $setup.Success|Should Be $true
            $mutant=(ConvertTo-ConsumerWorkflowLf $block).Remove($setup.Groups['step'].Index,$setup.Groups['step'].Length)
            {Assert-CheckoutLineEndingSetup $mutant}|Should Throw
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
            [array]::IndexOf($gate.steps, $checkout) | Should BeLessThan $bindIndex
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
                ($args -join ' ') | Should BeExactly '-C candidate rev-parse HEAD'
                $candidateSha
            }
            & ([scriptblock]::Create($bind.run))
            $candidateBinding = Get-Content -LiteralPath $env:GITHUB_ENV | Where-Object { $_ -clike 'GATE_CANDIDATE_REVISION=*' }
            ($candidateBinding -join "`n") | Should BeExactly "GATE_CANDIDATE_REVISION=$candidateSha"
        } finally {
            foreach ($name in $savedEnvironment.Keys) {
                [Environment]::SetEnvironmentVariable($name, $savedEnvironment[$name], 'Process')
            }
        }

        foreach ($phase in @('Prepare', 'Validate', 'Finalize')) {
            $step = Get-ConsumerWorkflowStep $gate "$phase consumer gate"
            [array]::IndexOf($gate.steps, $step) | Should BeGreaterThan $bindIndex
            $step.run | Should Match '(?:^|\s)-CandidateRevision \$env:GATE_CANDIDATE_REVISION(?=\s|$)'
        }
    }

    # Scenario: Workflow job deadlines are projected from explicit prepare, validate, and finalize phase budgets.
    # Purpose: Every independently launched phase receives its own Git reserve and their sum remains below the outer job deadline.
    It 'UnitT17_projects_phase_deadline_budgets_into_every_gate_leg' {
        $jobTimeout=[string]$script:DeadlineBudget.jobTimeoutMinutes
        $script:FormalYaml.jobs.gate.properties.'timeout-minutes'|Should BeExactly $jobTimeout
        $script:TransitionYaml.jobs.gate.properties.'timeout-minutes'|Should BeExactly $jobTimeout
        $probeYaml=ConvertFrom-ConsumerWorkflowYaml $script:Probe
        $probeYaml.jobs.leg.properties.'timeout-minutes'|Should BeExactly $jobTimeout
        $script:DeadlineBudget.acquisitionRequestDefaultSeconds|Should Be 100
        $script:DeadlineBudget.acquisitionRequestSeconds|Should Be 600
        $prepare=$script:DeadlineBudget.phaseBudgets.prepare
        $validate=$script:DeadlineBudget.phaseBudgets.validate
        $finalize=$script:DeadlineBudget.phaseBudgets.finalize
        $prepare.httpAcquisitionSeconds|Should Be 1800
        $prepare.resolverSeconds|Should Be 1440
        $prepare.validatorSeconds|Should Be 0
        $prepare.gitReserveSeconds|Should Be 600
        $prepare.bootstrapGitReserveSeconds|Should Be 720
        $prepare.supervisorGraceSeconds|Should Be 60
        $validate.httpAcquisitionSeconds|Should Be 0
        $validate.resolverSeconds|Should Be 0
        $validate.validatorSeconds|Should Be 1920
        $validate.gitReserveSeconds|Should Be 600
        $validate.bootstrapGitReserveSeconds|Should Be 180
        $validate.supervisorGraceSeconds|Should Be 60
        $finalize.httpAcquisitionSeconds|Should Be 0
        $finalize.resolverSeconds|Should Be 0
        $finalize.validatorSeconds|Should Be 0
        $finalize.gitReserveSeconds|Should Be 600
        $finalize.bootstrapGitReserveSeconds|Should Be 180
        $finalize.supervisorGraceSeconds|Should Be 60
        $script:DeadlineBudget.innerTotalSeconds|Should Be `
            ($prepare.totalSeconds+$validate.totalSeconds+$finalize.totalSeconds+$script:DeadlineBudget.workflowSetupSeconds)
        ($script:DeadlineBudget.innerTotalSeconds+$script:DeadlineBudget.evidenceBufferSeconds-lt
            $script:DeadlineBudget.jobTimeoutMinutes*60)|Should Be $true
        ($script:DeadlineBudget.jobTimeoutMinutes*60-$script:DeadlineBudget.innerTotalSeconds-ge
            $script:DeadlineBudget.evidenceBufferSeconds)|Should Be $true
        $aggregate=$script:DeadlineBudget.phaseBudgets.aggregate
        ($aggregate.totalSeconds+$script:DeadlineBudget.aggregateWorkflowSetupSeconds+
            $script:DeadlineBudget.aggregateEvidenceBufferSeconds-lt$script:DeadlineBudget.aggregateJobTimeoutMinutes*60)|Should Be $true
        $script:FormalYaml.jobs.aggregate.properties.'timeout-minutes'|Should BeExactly ([string]$script:DeadlineBudget.aggregateJobTimeoutMinutes)
        $script:TransitionYaml.jobs.aggregate.properties.'timeout-minutes'|Should BeExactly ([string]$script:DeadlineBudget.aggregateJobTimeoutMinutes)
        $script:FormalYaml.jobs.report.properties.'timeout-minutes'|Should BeExactly '10'
        foreach($name in @('repository-contract','skill-validator','skill-tools')){
            $script:TransitionYaml.jobs[$name].properties.'timeout-minutes'|Should BeExactly '10'
        }
    }

    # Scenario: The conversion template checks out the legacy base and merge candidate explicitly.
    # Purpose: Its one-time candidate bootstrap remains bound to pull_request merge parents.
    It 'UnitT20_declares_transition_refs_and_candidate_bootstrap' {
        $requiredBindings = @(
            'github.event.pull_request.base.sha', 'github.sha', 'github.event.pull_request.head.sha',
            './candidate/scripts/Invoke-PinnedAuthority.ps1', '-TransitionFromLegacy',
            '-TriggerEvent pull_request', '轉換已完成，請刪除此 workflow'
        )
        foreach ($required in $requiredBindings) { $script:Transition | Should Match ([regex]::Escape($required)) }
    }

    # Scenario: Aggregate jobs repeat the same event-specific base, candidate, and head bindings as their platform legs.
    # Purpose: A clean aggregate runner cannot infer revisions from downloaded receipts or ambient checkout state.
    It 'UnitT25_repeats_explicit_revision_bindings_in_both_aggregate_jobs' {
        $formalAggregate=Get-ConsumerWorkflowJobBlock $script:Formal 'aggregate' 'report'
        $formalBindings = @(
            'github.event.before', 'github.sha', "format('refs/pull/{0}/merge'", '-BaseRevision $base',
            '-CandidateRevision $candidate', '-HeadRevision $head', '-Phase aggregate', '-Platform aggregate'
        )
        foreach ($required in $formalBindings) { $formalAggregate | Should Match ([regex]::Escape($required)) }
        $transitionAggregate=Get-ConsumerWorkflowJobBlock $script:Transition 'aggregate' 'repository-contract'
        $transitionBindings = @(
            'github.event.pull_request.base.sha', 'github.sha', 'github.event.pull_request.head.sha',
            '-Phase aggregate', '-Platform aggregate', '-TransitionFromLegacy'
        )
        foreach ($required in $transitionBindings) {
            $transitionAggregate | Should Match ([regex]::Escape($required))
        }
    }

    # Scenario: The same aggregate job text is extracted from LF and CRLF workflow content.
    # Purpose: Windows checkout line endings cannot erase the revision-binding assertions.
    It 'UnitT27_extracts_identical_aggregate_jobs_from_lf_and_crlf_text' {
        foreach ($case in @(
                @{ Text=$script:Formal; NextJob='report' },
                @{ Text=$script:Transition; NextJob='repository-contract' }
            )) {
            $lf = ConvertTo-ConsumerWorkflowLf $case.Text
            $crlf = $lf.Replace("`n", "`r`n")
            Get-ConsumerWorkflowJobBlock $crlf 'aggregate' $case.NextJob |
                Should BeExactly (Get-ConsumerWorkflowJobBlock $lf 'aggregate' $case.NextJob)
        }
    }

    # Scenario: Token acquisition is limited to prepare in both templates.
    # Purpose: Validate, finalize, aggregate, and candidate subprocesses receive no workflow credential.
    It 'UnitT30_exposes_the_workflow_token_only_to_prepare_steps' {
        $formalPrepare=Get-ConsumerWorkflowStep $script:FormalYaml.jobs.gate 'Prepare consumer gate'
        $formalPrepare.env.STANDARD_VALIDATION_GITHUB_API_TOKEN | Should Be '${{ github.token }}'
        foreach ($step in @($script:FormalYaml.jobs.gate.steps | Where-Object name -ne 'Prepare consumer gate')) {
            $step.env['STANDARD_VALIDATION_GITHUB_API_TOKEN'] | Should BeNullOrEmpty
        }
        $transitionPrepare=Get-ConsumerWorkflowStep $script:TransitionYaml.jobs.gate 'Prepare transition'
        $transitionPrepare.env.STANDARD_VALIDATION_GITHUB_API_TOKEN | Should Be '${{ github.token }}'
    }

    # Scenario: The first main push after conversion has no base bootstrap.
    # Purpose: Only that exact push is skipped and all other missing-base cases fail.
    It 'UnitT40_contains_the_fixed_transition_push_skip' {
        $requiredBarriers = @(
            'transition push, gate skipped', '-not (Test-Path -LiteralPath $base)',
            'Test-Path -LiteralPath $candidate -PathType Leaf', 'Protected base bootstrap is missing'
        )
        foreach ($required in $requiredBarriers) { $script:Formal | Should Match ([regex]::Escape($required)) }
    }

    # Scenario: Candidate execution and App reporting have separate jobs and secrets.
    # Purpose: Push has no report/environment and report never checks out or downloads candidate artifacts.
    It 'UnitT50_separates_app_reporting_from_candidate_execution' {
        $report=$script:FormalYaml.jobs.report
        $report.properties.environment | Should Be 'consumer-gate'
        @($report.steps|Where-Object{$_['properties']['uses']-match'actions/checkout|download-artifact'}).Count|Should Be 0
        $publish=Get-ConsumerWorkflowStep $report 'Publish required checks'
        foreach($context in @('repository-contract','skill-validator','skill-tools')){$publish.run|Should Match $context}
        $script:Formal | Should Not Match 'strict_required_status_checks_policy'
    }

    # Scenario: Security-sensitive workflow fields are mutated after parsing.
    # Purpose: Token movement, unconditional success, and wrong head SHA must fail structural validation.
    It 'UnitT55_rejects_security_sensitive_workflow_mutations' {
        $tokenMoved = $script:Formal.Replace(
            'name: Prepare consumer gate',
            'name: Validate consumer gate'
        ).Replace('name: Validate consumer gate','name: Prepare consumer gate')
        {Assert-FormalWorkflowStructure $tokenMoved}|Should Throw
        $alwaysSuccess=$script:Formal.Replace('conclusion=failure','conclusion=success')
        {Assert-FormalWorkflowStructure $alwaysSuccess}|Should Throw
        $wrongHead=$script:Formal.Replace('HEAD_SHA: ${{ github.event.pull_request.head.sha }}','HEAD_SHA: ${{ github.sha }}')
        {Assert-FormalWorkflowStructure $wrongHead}|Should Throw
    }

    # Scenario: Transition checks mirror the canonical matrix without App or environment access.
    # Purpose: The one-time workflow exposes exactly the three legacy required job names.
    It 'UnitT60_uses_three_transition_mirror_jobs_without_remote_secrets' {
        foreach ($job in @('repository-contract','skill-validator','skill-tools')) { $script:Transition | Should Match "(?m)^  $([regex]::Escape($job)):\s*$" }
        $script:Transition | Should Not Match 'environment:|create-github-app-token|CONSUMER_GATE_APP_PRIVATE_KEY'
        $script:Transition | Should Match 'needs: \[gate, aggregate\]'
    }

    # Scenario: Darktide removes the legacy workflow in its conversion pull request while its old context is still required.
    # Purpose: Document the temporary mirror-context switch, merge freeze, rollback readback, and final App-context switch.
    It 'UnitT65_documents_the_complete_darktide_two_stage_ruleset_switch' {
        $readme=Get-Content -Raw -Encoding UTF8 (Join-Path $script:RepositoryRoot 'consumer/README.md')
        foreach($anchor in @(
                'before merging the Darktide conversion pull request',
                'do not merge any other pull request',
                'GET the ruleset and restore the exact pre-switch',
                'dedicated App integration ID'
            )){$readme|Should Match ([regex]::Escape($anchor))}
    }

    # Scenario: A maintainer follows prerequisite 3 when configuring the Actions allowed-events policy.
    # Purpose: The allowlist keeps existing push, pull-request, and dispatch CI while adding the protected gate event.
    It 'UnitT67_documents_the_exact_actions_event_allowlist' {
        $readme=Get-Content -Raw -Encoding UTF8 (Join-Path $script:RepositoryRoot 'consumer/README.md')
        $match=[regex]::Match($readme,'(?m)^3\. (?<text>Actions[^\r\n]+)\r?$')
        $match.Success|Should Be $true
        $allowlistClause=$match.Groups['text'].Value.Split(';')[0]
        @([regex]::Matches($allowlistClause,'`(?<event>[a-z_]+)`')|ForEach-Object{$_.Groups['event'].Value}|Select-Object -Skip 1|Sort-Object) |
            Should Be @('pull_request','pull_request_target','push','workflow_dispatch')
        $match.Groups['text'].Value|Should Match ([regex]::Escape('only `pull_request_target` disables existing CI'))
    }

    # Scenario: Expressions are treated as YAML data and never interpolated into shell source.
    # Purpose: Event-controlled values reach scripts only through env variables.
    It 'UnitT70_has_no_github_expression_inside_run_blocks' {
        foreach ($text in @($script:Formal,$script:Transition,$script:Probe)) {
            $blocks = [regex]::Matches($text,'(?ms)^[ \t]+run:[ \t]*\|[ \t]*\r?\n(?<body>(?:[ \t]{10,}[^\r\n]*(?:\r?\n|$))*)')
            foreach ($block in $blocks) { $block.Groups['body'].Value | Should Not Match '\$\{\{' }
        }
    }

    # Scenario: Every event-controlled value used by transition shell code is declared in the step environment.
    # Purpose: The YAML expression engine supplies data while PowerShell source reads only environment variables.
    It 'UnitT75_passes_transition_expressions_through_step_environment' {
        $environmentNames = @(
            'REPOSITORY_URL', 'BASE_REVISION', 'CANDIDATE_REVISION', 'HEAD_REVISION',
            'GATE_PLATFORM', 'GATE_RUN_ID', 'GATE_RUN_ATTEMPT'
        )
        foreach ($name in $environmentNames) {
            $script:Transition | Should Match "(?m)^\s+${name}:\s+\$\{\{"
        }
        $script:Transition|Should Match '\$env:BASE_REVISION'
        $script:Transition|Should Match '\$env:CANDIDATE_REVISION'
        $script:Transition|Should Match '\$env:HEAD_REVISION'
    }

    # Scenario: All external actions are immutable and caches are absent.
    # Purpose: Template supply-chain behavior remains reviewable and non-persistent.
    It 'UnitT80_pins_actions_and_avoids_cache_or_persisted_credentials' {
        foreach ($text in @($script:Formal,$script:Transition,$script:Probe)) {
            $text | Should Not Match 'actions/cache|persist-credentials:\s*true'
            foreach ($use in [regex]::Matches($text,'(?m)^\s*uses:\s*([^\s#]+)')) { $use.Groups[1].Value | Should Match '@[0-9a-f]{40}$' }
        }
    }

    # Scenario: An authority pull request runs the fixture transition through every real platform leg and diagnoses a failed local authority projection.
    # Purpose: Detect gate regressions and retain non-sensitive expected/actual URL, Git version, and rewrite-key evidence for Unix-only failures.
    It 'UnitT85_runs_the_real_three_platform_transition_probe_with_read_only_permissions' {
        $script:Probe|Should Match '(?m)^  pull_request:\s*$'
        $script:Probe|Should Match '(?ms)^permissions:\s*\n  contents: read\s*$'
        $probeYaml=ConvertFrom-ConsumerWorkflowYaml $script:Probe
        $probeYaml.jobs.leg.properties.'timeout-minutes'|Should BeExactly ([string]$script:DeadlineBudget.jobTimeoutMinutes)
        $probeYaml.jobs.aggregate.properties.'timeout-minutes'|Should BeExactly ([string]$script:DeadlineBudget.aggregateJobTimeoutMinutes)
        $probeYaml.jobs.aggregate.properties.if|Should BeExactly 'always()'
        $aggregateSteps=@($probeYaml.jobs.aggregate.steps)
        $aggregateSteps.Count|Should BeGreaterThan 0
        $aggregateSteps[0].name|Should BeExactly 'Require successful transition legs'
        $aggregateSteps[0].env.LEG_RESULT|Should BeExactly '${{ needs.leg.result }}'
        $aggregateSteps[0].run|Should Match '(?m)^if \(\$env:LEG_RESULT -cne ''success''\) \{$'
        $aggregateSteps[0].run|Should Match '(?m)^  exit 1$'
        $resultCheckStep=@'
      - name: Require successful transition legs
        shell: pwsh
        env:
          LEG_RESULT: ${{ needs.leg.result }}
        run: |
          if ($env:LEG_RESULT -cne 'success') {
            [Console]::Error.WriteLine("Transition probe leg job result was '$($env:LEG_RESULT)'; expected 'success'.")
            exit 1
          }
'@
        $mutatedProbe=$script:Probe.Replace((ConvertTo-ConsumerWorkflowLf $resultCheckStep),'')
        $mutatedProbe|Should Not BeExactly $script:Probe
        $mutatedYaml=ConvertFrom-ConsumerWorkflowYaml $mutatedProbe
        $mutatedSteps=@($mutatedYaml.jobs.aggregate.steps)
        $mutatedSteps[0].name|Should Not BeExactly 'Require successful transition legs'
        @($mutatedSteps|Where-Object{$_['env']['LEG_RESULT']-ceq'${{ needs.leg.result }}'-and
                    $_.run-match '(?m)^if \(\$env:LEG_RESULT -cne ''success''\) \{$'}).Count|Should Be 0
        @([regex]::Matches($script:Probe,'(?m)^\s+- \{ os: (windows-latest|ubuntu-latest|macos-latest), platform: (windows|linux|macos) \}\s*$')).Count|Should Be 3
        foreach($binding in @('tests/Invoke-ConsumerTransitionProbe.ps1','-Mode leg','-Mode aggregate','needs: leg',
                'source-tools/diagnostics','validation-artifacts','gate/receipts','aggregate-receipt.json')){
            $script:Probe|Should Match ([regex]::Escape($binding))
        }
        $script:Probe|Should Match 'STANDARD_VALIDATION_GITHUB_API_TOKEN: \$\{\{ github\.token \}\}'
        $script:Probe|Should Not Match 'secrets\.|CONSUMER_GATE_APP|consumer-gate-resolver-fixture|consumer-gate-validation-runner-fixture'
        $probeScript=Get-Content -Raw -Encoding UTF8 (Join-Path $script:RepositoryRoot 'tests/Invoke-ConsumerTransitionProbe.ps1')
        foreach($phase in @('prepare','validate','finalize','aggregate')){$probeScript|Should Match ([regex]::Escape(" $phase "))}
        foreach($production in @('consumer/bootstrap/Invoke-PinnedAuthority.ps1','consumer/workflows/consumer-gate-transition.yml',
                'scripts/Invoke-StandardValidation.ps1','scripts/Resolve-StandardValidationTool.ps1')){
            Test-Path -LiteralPath (Join-Path $script:RepositoryRoot $production) -PathType Leaf|Should Be $true
        }
        foreach($diagnostic in @('Write-ProbeAuthorityUrlDiagnostics','expectedUrl','actualUrl','gitVersion',
                'systemInsteadOf','globalInsteadOf','--name-only','--get-regexp','Protect-ProbeDiagnosticValue')){
            $probeScript|Should Match ([regex]::Escape($diagnostic))
        }
        $probeScript|Should Match '(?s)if\(\$Phase-ceq''prepare''\).*Write-ProbeAuthorityUrlDiagnostics'
        $tokens=$null;$parseErrors=$null
        $probeAst=[Management.Automation.Language.Parser]::ParseFile(
            (Join-Path $script:RepositoryRoot 'tests/Invoke-ConsumerTransitionProbe.ps1'),[ref]$tokens,[ref]$parseErrors)
        @($parseErrors).Count|Should Be 0
        foreach($functionName in @('Write-ProbeUtf8','Write-ProbeJson','ConvertTo-ProbeAbsoluteFileUrl','Assert-ProbeFileUrl')){
            $functionAst=@($probeAst.FindAll({param($node)
                        $node-is[Management.Automation.Language.FunctionDefinitionAst]-and$node.Name-ceq$functionName},$true))
            $functionAst.Count|Should Be 1
            . ([scriptblock]::Create($functionAst[0].Extent.Text))
        }
        $pathCases=@(@{Path='/home/runner/work/a b/x#y%z';Url='file:///home/runner/work/a%20b/x%23y%25z'})
        if($IsWindows){$pathCases+=@{Path='C:\probe root\a#b%c';Url='file:///C:/probe%20root/a%23b%25c'}}
        foreach($pathCase in $pathCases){
            $url=ConvertTo-ProbeAbsoluteFileUrl $pathCase.Path
            $url|Should BeExactly $pathCase.Url
            $uri=[uri]$url
            $uri.IsAbsoluteUri|Should Be $true
            $uri.Scheme|Should BeExactly 'file'
            $uri.LocalPath|Should BeExactly $pathCase.Path
            {Assert-ProbeFileUrl $url $pathCase.Path}|Should Not Throw
        }
        {Assert-ProbeFileUrl '' '/home/runner/work/a b/x'}|Should Throw
        {Assert-ProbeFileUrl 'https://example.test/a' '/home/runner/work/a'}|Should Throw
        $jsonRoot=Join-Path $TestDrive 'probe-json';[void][IO.Directory]::CreateDirectory($jsonRoot)
        $jsonPath=Join-Path $jsonRoot 'nested.json'
        Write-ProbeJson $jsonPath ([ordered]@{outer=[ordered]@{alpha=1;items=@('x','y')}})
        $jsonBytes=[IO.File]::ReadAllBytes($jsonPath)
        @($jsonBytes|Where-Object{$_-eq[byte]13}).Count|Should Be 0
        $expectedJson=(@('{','  "outer": {','    "alpha": 1,','    "items": [','      "x",','      "y"',
                '    ]','  }','}')-join"`n")+"`n"
        [Convert]::ToHexString($jsonBytes)|Should BeExactly ([Convert]::ToHexString(([Text.UTF8Encoding]::new($false)).GetBytes($expectedJson)))
        $assertionOffset=$probeScript.IndexOf('Assert-ProbeFileUrl $authorityFileUrl',[StringComparison]::Ordinal)
        $environmentOffset=$probeScript.IndexOf('$env:CONSUMER_TRANSITION_PROBE_AUTHORITY_URL=$authorityFileUrl',[StringComparison]::Ordinal)
        $assertionOffset|Should BeGreaterThan -1
        $environmentOffset|Should BeGreaterThan $assertionOffset
        $probeScript|Should Not Match 'consumer-gate-resolver-fixture|consumer-gate-validation-runner-fixture'
    }

    # Scenario: A local probe models one PR that re-pins from the 7338a3f bootstrap to the current authority.
    # Purpose: Preserve old-bootstrap/new-authority compatibility, all four phases, and the protected-file negative case.
    It 'UnitT87_declares_the_complete_single_PR_repin_probe' {
        $path=Join-Path $script:RepositoryRoot 'tests/Invoke-ConsumerRepinProbe.ps1'
        $text=Get-Content -Raw -Encoding UTF8 $path
        foreach($required in @("OldAuthorityRevision='7338a3f6d8e2d25849b79627fb9a2cbd21ebd123'",'OldBootstrap','OldWorkflow','repin-topic',
                'consumer re-pin probe merge','Invoke-RepinBootstrap $bootstrap prepare','Invoke-RepinBootstrap $bootstrap validate',
                'Invoke-RepinBootstrap $bootstrap finalize','Invoke-RepinBootstrap $bootstrap aggregate','unauthorized bootstrap drift',
                'Candidate bootstrap differs from both authority template and base.','[int]$Result.ExitCode-ne20',
                'Assert-RepinNegativeBootstrapResult','leg-*.json')){
            $text|Should Match ([regex]::Escape($required))
        }
        $text|Should Not Match '(?m)^\s*(git\s+clone|Invoke-WebRequest|Invoke-RestMethod)\b'
        $trackedRepinWorkflows=@(& git -C $script:RepositoryRoot ls-files -- '.github/workflows/*repin*')
        $LASTEXITCODE|Should Be 0
        @($trackedRepinWorkflows|Where-Object{-not[string]::IsNullOrWhiteSpace($_)}).Count|Should Be 0
        $tokens=$null;$errors=$null
        [void][Management.Automation.Language.Parser]::ParseFile($path,[ref]$tokens,[ref]$errors)
        @($errors).Count|Should Be 0
        $licensing=Get-Content -Raw -Encoding UTF8 (Join-Path $script:RepositoryRoot 'licensing-scope.json')|ConvertFrom-Json
        @($licensing.files|Where-Object path -ceq 'tests/Invoke-ConsumerRepinProbe.ps1').Count|Should Be 1
    }
}
