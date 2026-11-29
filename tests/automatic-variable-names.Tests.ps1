# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0

using namespace System.Management.Automation.Language

Describe 'PowerShell 自動與偏好變數名稱' {
    BeforeAll {
        Set-StrictMode -Version Latest
        $repositoryRoot = Split-Path -Parent $PSScriptRoot

        # 自動變數由 PowerShell 維護。直接寫入或用來繫結參數與迴圈值都可能覆蓋內建狀態。
        $automaticNames = @(
            '$','?','^','_','Args','ConsoleFileName','EnabledExperimentalFeatures','Error','Event',
            'EventArgs','EventSubscriber','ExecutionContext','False','ForEach','Home','Host','Input',
            'IsCoreCLR','IsLinux','IsMacOS','IsWindows','LASTEXITCODE','Matches','MyInvocation',
            'NestedPromptLevel','Null','PID','PipelineIterationInfo','Profile','PSBoundParameters',
            'PSCmdlet','PSCommandPath','PSCulture','PSDebugContext','PSEdition','PSHome','PSItem',
            'PSScriptRoot','PSSenderInfo','PSUICulture','PSVersionTable','PWD','Sender','ShellId',
            'StackTrace','Switch','This','True'
        )

        # 偏好變數通常以賦值來設定。完整替換命令預設值須使用下方專用例外。
        $preferenceNames = @(
            'ConfirmPreference','DebugPreference','ErrorActionPreference','ErrorView','FormatEnumerationLimit',
            'InformationPreference','LogCommandHealthEvent','LogCommandLifecycleEvent','LogEngineHealthEvent',
            'LogEngineLifecycleEvent','LogProviderHealthEvent','LogProviderLifecycleEvent','MaximumHistoryCount',
            'OFS','OutputEncoding','ProgressPreference','PSDefaultParameterValues','PSEmailServer',
            'PSModuleAutoLoadingPreference','PSNativeCommandArgumentPassing','PSNativeCommandUseErrorActionPreference',
            'PSSessionApplicationName','PSSessionConfigurationName','PSSessionOption','PSStyle',
            'Transcript','VerbosePreference','WarningPreference','WhatIfPreference'
        )

        $allowedAssignments = @(
            @{ Path = 'scripts/Resolve-StandardValidationTool.ps1'; Name = 'PSDefaultParameterValues'; Reason = '隔離 Go 解析與傳輸的命令預設值，並在 finally 還原。' }
            @{ Path = 'tests/standard-validation-resolver-hardening.Tests.ps1'; Name = 'PSDefaultParameterValues'; Reason = '模擬呼叫端注入命令預設值，並在 finally 還原。' }
            @{ Path = 'scripts/Invoke-StandardValidation.ps1'; Name = 'LASTEXITCODE'; Reason = '執行本機檢查前初始化退出碼，避免讀到前次結果。' }
            @{ Path = 'delivery/SYP-216/test-candidate-user-lifecycle.ps1'; Name = 'LASTEXITCODE'; Reason = '執行 Git 前清除前次退出碼。' }
            @{ Path = 'tests/consumer-source-gate.Tests.ps1'; Name = 'LASTEXITCODE'; Reason = '測試後還原原先的退出碼。' }
            @{ Path = 'tests/Invoke-ConsumerRepinProbe.ps1'; Name = 'LASTEXITCODE'; Reason = '探測成功後明確清除測試子行程留下的退出碼。' }
            @{ Path = 'tests/standard-validation-resolver-hardening.Tests.ps1'; Name = 'LASTEXITCODE'; Reason = '安排與清理用來驗證退出碼不外洩的測試狀態。' }
            @{ Path = 'tests/static-approved-exceptions.Tests.ps1'; Name = 'LASTEXITCODE'; Reason = '測試替身回報掃描命令成功的退出碼。' }
        )

        function Get-AssignmentTarget {
            param([Ast] $Target)

            if ($Target -is [VariableExpressionAst]) {
                $Target
            }
            elseif ($Target -is [AttributedExpressionAst]) {
                Get-AssignmentTarget $Target.Child
            }
            elseif ($Target -is [ArrayLiteralAst]) {
                foreach ($element in $Target.Elements) { Get-AssignmentTarget $element }
            }
            elseif ($Target -is [ParenExpressionAst]) {
                Get-AssignmentTarget $Target.Pipeline.GetPureExpression()
            }
        }

        function Find-AutomaticVariableWrite {
            param([Ast] $Tree, [string] $RelativePath)

            # PowerShell 的 catch 以隱含的 `$_` 提供例外紀錄，沒有具名的 catch 宣告。
            # 遞迴走訪會檢查 catch 內的參數、迴圈繫結與寫入，也允許讀取 `$_`。
            $bindings = $Tree.FindAll({
                param($node)
                $node -is [ParameterAst] -or $node -is [ForEachStatementAst] -or
                    $node -is [AssignmentStatementAst] -or
                    ($node -is [UnaryExpressionAst] -and
                        $node.TokenKind -in 'PlusPlus','MinusMinus','PostfixPlusPlus','PostfixMinusMinus')
            }, $true)
            foreach ($binding in $bindings) {
                $kind = switch ($binding) {
                    { $_ -is [ParameterAst] } { 'parameter' }
                    { $_ -is [ForEachStatementAst] } { 'foreach' }
                    { $_ -is [AssignmentStatementAst] } { 'assignment' }
                    { $_ -is [UnaryExpressionAst] } { 'increment' }
                }
                $targets = switch ($kind) {
                    'parameter' { $binding.Name }
                    'foreach' { $binding.Variable }
                    'assignment' { Get-AssignmentTarget $binding.Left }
                    'increment' { Get-AssignmentTarget $binding.Child }
                }
                foreach ($target in $targets) {
                    if (-not $target.VariablePath.IsVariable) { continue }
                    $name = $target.VariablePath.UserPath -replace '^(global|script|local|private|variable):',''
                    if ($name -notin $automaticNames -and $name -notin $preferenceNames) { continue }
                    if ($kind -in 'assignment','increment' -and $name -in $preferenceNames -and
                        $name -ne 'PSDefaultParameterValues') { continue }
                    if ($kind -eq 'assignment') {
                        # `$null = ...` 是捨棄輸出的慣用寫法。
                        if ($name -eq 'Null' -and $binding.Operator -eq [TokenKind]::Equals) { continue }
                        if ($allowedAssignments | Where-Object { $_.Path -ceq $RelativePath -and $_.Name -ieq $name }) { continue }
                    }
                    [pscustomobject]@{
                        Path = $RelativePath
                        Line = $target.Extent.StartLineNumber
                        Name = $name
                        Kind = $kind
                    }
                }
            }
        }

        function Find-VariableWritesInSnippet {
            param([string] $Code, [string] $RelativePath = 'fixture.ps1')

            $parseIssues = $null
            $tree = [Parser]::ParseInput($Code, [ref]$null, [ref]$parseIssues)
            $parseIssues.Count | Should -Be 0
            Find-AutomaticVariableWrite $tree $RelativePath
        }

        function Get-PowerShellSourceFile {
            param([string] $Directory)

            foreach ($entry in Get-ChildItem -LiteralPath $Directory -Force -ErrorAction Stop) {
                if ($entry.PSIsContainer) {
                    if ($entry.Name -notin '.git','.claude','node_modules' -and
                        -not ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                        Get-PowerShellSourceFile $entry.FullName
                    }
                }
                elseif ($entry.Extension -in '.ps1','.psm1') {
                    $entry
                }
            }
        }
    }

    # Scenario: 合成程式分別宣告保留參數，或將保留變數用於賦值及迴圈繫結。
    # Purpose: 確認偵測涵蓋大小寫、範圍前綴、型別轉換、解構及 catch 區塊內的寫入。
    It 'UnitT10_reports_<Name>_in_<Kind>' -TestCases @(
        @{ Code = 'param($hOmE)'; Name = 'Home'; Kind = 'parameter' }
        @{ Code = '$error = 1'; Name = 'Error'; Kind = 'assignment' }
        @{ Code = 'foreach ($event in 1) {}'; Name = 'Event'; Kind = 'foreach' }
        @{ Code = '$matches = @()'; Name = 'Matches'; Kind = 'assignment' }
        @{ Code = '$script:input = 1'; Name = 'Input'; Kind = 'assignment' }
        @{ Code = '[string]$global:PROFILE = "path"'; Name = 'Profile'; Kind = 'assignment' }
        @{ Code = '$ordinary,$args = 1,2'; Name = 'Args'; Kind = 'assignment' }
        @{ Code = 'try {} catch { $PSItem = $_ }'; Name = 'PSItem'; Kind = 'assignment' }
        @{ Code = 'param($ErrorActionPreference)'; Name = 'ErrorActionPreference'; Kind = 'parameter' }
        @{ Code = 'foreach ($VerbosePreference in 1) {}'; Name = 'VerbosePreference'; Kind = 'foreach' }
        @{ Code = '$global:Error++'; Name = 'Error'; Kind = 'increment' }
    ) {
        param($Code, $Name, $Kind)
        $violations = @(Find-VariableWritesInSnippet $Code)
        $violations.Count | Should -Be 1
        $violations[0].Name | Should -Be $Name
        $violations[0].Kind | Should -Be $Kind
    }

    # Scenario: 合成程式讀取自動變數、捨棄輸出、設定偏好，以及使用已審查的退出碼初始化。
    # Purpose: 確認常見寫法與精確列出的例外可通過，並驗證例外無法用於其他檔案或參數。
    It 'UnitT20_accepts_intentional_assignments_and_exact_exceptions' {
        $code = '$null = 1; $ErrorActionPreference = "Stop"; $MaximumHistoryCount++; $env:PROFILE = "test"; if ("x" -match "x") { $Matches[0] }; try {} catch { $_ }'
        @(Find-VariableWritesInSnippet $code).Count | Should -Be 0
        @(Find-VariableWritesInSnippet '$LASTEXITCODE = 0' 'scripts/Invoke-StandardValidation.ps1').Count | Should -Be 0
        @(Find-VariableWritesInSnippet 'param($LASTEXITCODE)' 'scripts/Invoke-StandardValidation.ps1').Count | Should -Be 1
        @(Find-VariableWritesInSnippet '$PSDefaultParameterValues = @{}').Count | Should -Be 1
        @(Find-VariableWritesInSnippet '$PSDefaultParameterValues = @{}' 'scripts/Resolve-StandardValidationTool.ps1').Count | Should -Be 0
    }

    # Scenario: 在 reconciler 與其測試路徑模擬宣告、寫入或以 foreach 繫結 HOME。
    # Purpose: 確認這兩個曾有例外的檔案也適用自動變數檢查。
    It 'UnitT25_拒絕 <Path> 中 HOME 的 <Kind> 用法' -TestCases @(
        @{ Path = 'scripts/agent-environment-reconciler.psm1'; Code = 'param($Home)'; Kind = 'parameter' }
        @{ Path = 'scripts/agent-environment-reconciler.psm1'; Code = '$home = "test"'; Kind = 'assignment' }
        @{ Path = 'tests/agent-environment-reconciler.Tests.ps1'; Code = 'param($Home)'; Kind = 'parameter' }
        @{ Path = 'tests/agent-environment-reconciler.Tests.ps1'; Code = 'foreach ($HOME in 1) {}'; Kind = 'foreach' }
    ) {
        param($Path, $Code, $Kind)

        $violations = @(Find-VariableWritesInSnippet $Code $Path)
        $violations.Count | Should -Be 1
        $violations[0].Name | Should -Be 'Home'
        $violations[0].Kind | Should -Be $Kind
    }

    # Scenario: 對倉庫內的 PowerShell 腳本與模組執行 AST 掃描。
    # Purpose: 防止正式程式、測試與測試資料重新宣告或寫入保留變數。
    It 'UnitT30_rejects_unreviewed_automatic_variable_writes_in_repository' {
        $findings = @(foreach ($file in Get-PowerShellSourceFile $repositoryRoot) {
            $relativePath = [IO.Path]::GetRelativePath($repositoryRoot, $file.FullName).Replace('\','/')
            $tree = [Parser]::ParseFile($file.FullName, [ref]$null, [ref]$null)
            Find-AutomaticVariableWrite $tree $relativePath | ForEach-Object {
                '{0}:{1}: {2} ${3}' -f $_.Path, $_.Line, $_.Kind, $_.Name
            }
        })
        $findings.Count | Should -Be 0 -Because ($findings -join [Environment]::NewLine)
    }

    # Scenario: 子行程在 StrictMode Latest 下執行更新器、錯誤回傳及拒絕碼解析路徑。
    # Purpose: 驗證新舊參數名稱可繫結，且正式函式執行後保留原先的自動變數。
    It 'InterT40_invokes_renamed_functions_without_overwriting_automatic_variables' {
        $probePath = Join-Path $TestDrive 'automatic-variable-probe.ps1'
        $probe = @'
param([string] $RepositoryRoot)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$scriptsRoot = Join-Path $RepositoryRoot 'scripts'
$updater = Import-Module (Join-Path $scriptsRoot 'ai-instructions-updater.psm1') -PassThru
$runtimeContract = Get-Module -Name 'ai-instructions-runtime-contract' -All
$windowsAdapter = Import-Module (Join-Path $scriptsRoot 'platform/Windows.psm1') -PassThru

& $updater {
    $executable = Join-Path $PSHome $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
    $primary = Resolve-AiInstructionsCandidatePowerShellPath -PowerShellHome $PSHome -UseWindowsExecutable $IsWindows
    $legacy = Resolve-AiInstructionsCandidatePowerShellPath -PSHome $PSHome -IsWindows $IsWindows
    if ($primary -cne $executable -or $legacy -cne $primary) { throw '更新器解析了非預期的 PowerShell 路徑。' }
}
& $windowsAdapter {
    'pipeline-marker' | & {
        $priorInput = $input
        $priorArguments = $args
        $priorErrors = $Error
        $receipt = @{ marker = 'fixture' }
        $exception = . New-WindowsPlatformRecoveryError 'file-publication' '測試回傳值' $receipt
        if ($exception.Data['Receipt'].marker -cne 'fixture' -or $exception.Message -notlike '*測試回傳值*') {
            throw '復原例外遺失訊息或收據。'
        }
        if (-not [object]::ReferenceEquals($Error, $priorErrors) -or $args[0] -cne $priorArguments[0] -or
            -not [object]::ReferenceEquals($input, $priorInput)) {
            throw '復原函式執行時覆寫了自動變數。'
        }
    } 'argument-marker'
}
& $runtimeContract {
    [void]('regex-marker' -match '(?<marker>regex-marker)')
    $code = . Get-AiInstructionsRefusalCode '[ai-instructions-refusal-code=interrupted-install]'
    if ($code -cne 'interrupted-install' -or $Matches.marker -cne 'regex-marker') {
        throw '拒絕碼解析改變了正規表示式擷取結果。'
    }
}
'@
        [IO.File]::WriteAllText($probePath, $probe, [Text.UTF8Encoding]::new($false))
        $probeOutput = @(& (Get-Process -Id $PID).Path -NoProfile -NonInteractive -File $probePath -RepositoryRoot $repositoryRoot 2>&1)
        $LASTEXITCODE | Should -Be 0 -Because ($probeOutput -join [Environment]::NewLine)
    }
}
