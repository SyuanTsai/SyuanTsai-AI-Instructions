# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.4
[CmdletBinding(PositionalBinding=$false)]
param(
    [string]$Mode,
    [string]$PesterReceiptSha256,
    [string]$PesterManifestSha256,
    [string]$PesterVersion
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Assert-ConsumerJsonKeys([Text.Json.JsonElement]$Object) {
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($property in $Object.EnumerateObject()) {
        if (-not $seen.Add($property.Name)) { throw 'Consumer JSON has duplicate keys.' }
    }
}

function Read-ConsumerJson([string]$Path, [switch]$WorkerResult) {
    if ($WorkerResult) {
        # 先排除已知的連結，再用同一個已開啟的串流擷取結果。Windows 開啟期間禁止寫入及替換。
        Assert-ConsumerPesterResultFile $Path
        $stream = [IO.FileStream]::new($Path,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
        try {
            Assert-ConsumerPesterResultFile $Path
            $bytes = [byte[]]::new([int]$stream.Length)
            $stream.ReadExactly($bytes,0,$bytes.Length)
            if ($stream.ReadByte() -ne -1) { throw 'Worker result changed length while being read.' }
        } finally { $stream.Dispose() }
    } else { $bytes = [IO.File]::ReadAllBytes($Path) }
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 239 -and $bytes[1] -eq 187 -and $bytes[2] -eq 191) { throw 'Consumer JSON must not contain a UTF-8 BOM.' }
    $text = [Text.UTF8Encoding]::new($false, $true).GetString($bytes)
    $document = [Text.Json.JsonDocument]::Parse($text)
    try {
        Assert-ConsumerJsonKeys $document.RootElement
        if ($WorkerResult) {
            foreach ($property in $document.RootElement.EnumerateObject()) {
                if ($property.Name -cnotin @('discoveryCases','executionCases') -or
                    $property.Value.ValueKind -ne [Text.Json.JsonValueKind]::Array) { continue }
                foreach ($case in $property.Value.EnumerateArray()) { Assert-ConsumerJsonKeys $case }
            }
        }
    } finally { $document.Dispose() }
    $text | ConvertFrom-Json -Depth 50 -ErrorAction Stop
}
function Test-Within([string]$Path, [string]$Root) {
    $pathFull = [IO.Path]::GetFullPath($Path)
     $rootFull = [IO.Path]::GetFullPath($Root).TrimEnd([IO.Path]::DirectorySeparatorChar)
    $comparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
    $pathFull.StartsWith($rootFull + [IO.Path]::DirectorySeparatorChar, $comparison)
}
function Get-ConsumerOrdinalClosureEntries([object[]]$Entries) {
    $sorted=[Collections.Generic.SortedDictionary[string,object]]::new([StringComparer]::Ordinal)
    foreach($entry in $Entries){
        if($null-eq$entry-or[string]::IsNullOrEmpty([string]$entry.path)-or$sorted.ContainsKey([string]$entry.path)){
            throw 'Verified Pester closure contains a duplicate or empty path.'
        }
        $sorted.Add([string]$entry.path,$entry)
    }
    @($sorted.Values)
}
function Assert-PesterClosure([string]$WorkRoot,[string]$ReceiptSha256,[string]$ManifestSha256,[string]$Version) {
    $receiptPath=Join-Path $WorkRoot 'source-tools/receipt-pester.json'
    if (
        $ReceiptSha256 -cnotmatch '^[0-9a-f]{64}$' -or
        (Get-FileHash -LiteralPath $receiptPath -Algorithm SHA256).Hash.ToLowerInvariant() -cne $ReceiptSha256
    ) { throw 'Verified Pester receipt changed.' }
    $receipt=Read-ConsumerJson $receiptPath
    if (
        [string]$receipt.toolName -cne 'pester' -or -not [string]::Equals([string]$receipt.resolvedVersion,$Version,[StringComparison]::Ordinal) -or
        [string]$receipt.identityKind -cne 'approved-payload-and-installed-closure' -or
        -not [bool]$receipt.frozenForRun -or $receipt.dependencyClosure -isnot [array] -or
        @($receipt.dependencyClosure).Count -lt 1
    ) { throw 'Verified Pester receipt identity is invalid.' }
    $installRoot=[IO.Path]::GetFullPath([string]$receipt.installRoot)
    if(-not(Test-Within $installRoot(Join-Path $WorkRoot 'runtime/installed'))){throw 'Verified Pester install root is outside the run-owned runtime.'}
    $expected=[Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    foreach($entry in @($receipt.dependencyClosure)){
        if (
            @($entry.PSObject.Properties.Name).Count -ne 2 -or
            $null -eq $entry.PSObject.Properties['path'] -or $null -eq $entry.PSObject.Properties['sha256'] -or
            [string]$entry.path -cnotmatch '^[A-Za-z0-9._/-]+$' -or [string]$entry.path -match '(^|/)\.\.(/|$)' -or
            [string]$entry.sha256 -cnotmatch '^[0-9a-f]{64}$' -or $expected.ContainsKey([string]$entry.path)
        ) { throw 'Verified Pester closure receipt is invalid.' }
        $expected.Add([string]$entry.path,[string]$entry.sha256)
    }
    $actual=@(Get-ChildItem -LiteralPath $installRoot -Recurse -File -Force)
    if($actual.Count-ne$expected.Count){throw 'Verified Pester closure file count changed.'}
    $entries=[Collections.Generic.List[object]]::new()
    foreach($file in $actual){
        if(($file.Attributes-band[IO.FileAttributes]::ReparsePoint)-ne0-or$null-ne$file.LinkType){throw 'Verified Pester closure contains a reparse point.'}
        $relative=[IO.Path]::GetRelativePath($installRoot,$file.FullName).Replace('\','/')
        $hash=(Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
        if(-not$expected.ContainsKey($relative)-or$expected[$relative]-cne$hash){throw 'Verified Pester closure bytes changed.'}
        $entries.Add([pscustomobject]@{path=$relative;sha256=$hash})
    }
    $ordered=@(Get-ConsumerOrdinalClosureEntries $entries.ToArray())
    $canonical=($ordered|ForEach-Object{"$($_.path)`t$($_.sha256)`n"})-join''
    $bytes=[Text.UTF8Encoding]::new($false).GetBytes($canonical)
    $closure=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
    if($closure-cne[string]$receipt.dependencyClosureSha256-or$closure-cne[string]$receipt.installedClosureSha256){throw `
        'Verified Pester closure identity changed.'}
    $modulePath=[IO.Path]::GetFullPath([string]$receipt.modulePath)
    if (
        -not (Test-Within $modulePath $installRoot) -or
        (Get-FileHash -LiteralPath $modulePath -Algorithm SHA256).Hash.ToLowerInvariant() -cne $ManifestSha256 -or
        [string]$receipt.executableSha256 -cne $ManifestSha256
    ) { throw 'Verified Pester manifest identity differs from setup.' }
    $modulePath
}
function Get-ConsumerTextSha256([string]$Text) {
    $bytes = [Text.UTF8Encoding]::new($false).GetBytes($Text)
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
}
function Add-ConsumerGitConfiguration {
    $rawCount=[Environment]::GetEnvironmentVariable('GIT_CONFIG_COUNT','Process')
    $count=0
    if(-not[string]::IsNullOrEmpty($rawCount)-and-not[int]::TryParse(
            $rawCount,[Globalization.NumberStyles]::None,[Globalization.CultureInfo]::InvariantCulture,[ref]$count)){
        throw 'GIT_CONFIG_COUNT must be a non-negative decimal integer.'
    }
    if($count-gt[int]::MaxValue-2){throw 'GIT_CONFIG_COUNT cannot accommodate the two required repository check settings.'}
    for($index=0;$index-lt$count;$index++){
        foreach($kind in @('KEY','VALUE')){
            $name="GIT_CONFIG_${kind}_$index"
            if($null-eq[Environment]::GetEnvironmentVariable($name,'Process')){
                throw "Existing git environment configuration is incomplete: $name is missing."
            }
        }
    }
    [Environment]::SetEnvironmentVariable("GIT_CONFIG_KEY_$count",'maintenance.auto','Process')
    [Environment]::SetEnvironmentVariable("GIT_CONFIG_VALUE_$count",'false','Process')
    $next=$count+1
    [Environment]::SetEnvironmentVariable("GIT_CONFIG_KEY_$next",'gc.autoDetach','Process')
    [Environment]::SetEnvironmentVariable("GIT_CONFIG_VALUE_$next",'false','Process')
    [Environment]::SetEnvironmentVariable('GIT_CONFIG_COUNT',[string]($count+2),'Process')
}
function Get-ConsumerSnapshotRows([string]$Root) {
    $rows=@(Get-ChildItem -LiteralPath $Root -Recurse -File -Force | ForEach-Object {
            [pscustomobject]@{path=[IO.Path]::GetRelativePath($Root,$_.FullName).Replace('\','/')
    sha256=(Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant()}})
    @($rows|Sort-Object -Property path -CaseSensitive)
}
function Get-ConsumerPesterIdentity([string]$File, [int]$Offset, [string]$ExpandedPath) {
    $tuple = ConvertTo-Json -InputObject ([object[]]@($File.ToUpperInvariant(),$Offset,$ExpandedPath)) -Depth 3 -Compress
    [Convert]::ToBase64String([Text.UTF8Encoding]::new($false).GetBytes($tuple))
}
function New-ConsumerPesterCase($Test,[string]$TestRoot,[string[]]$TestFiles,[string]$ExpandedPath=$Test.ExpandedPath) {
    if($Test.ScriptBlock-isnot[scriptblock]-or[string]::IsNullOrWhiteSpace($ExpandedPath)){throw `
        'Pester case has no source block or expanded identity.'}
    $extent=$Test.ScriptBlock.Ast.Extent
    $full=[IO.Path]::GetFullPath([string]$extent.File)
    $root=[IO.Path]::GetFullPath($TestRoot).TrimEnd('/','\')+[IO.Path]::DirectorySeparatorChar
    $comparison=if($IsWindows){[StringComparison]::OrdinalIgnoreCase}else{[StringComparison]::Ordinal}
    if(-not$full.StartsWith($root,$comparison)){throw 'Pester case originates outside the complete tests tree.'}
    $relative=$full.Substring($root.Length).Replace('\','/')
    if (
        $TestFiles -cnotcontains $relative -or $extent.StartOffset -lt 0 -or
        [string]$Test.Result -cnotin @('Passed','Failed','Skipped','Inconclusive','NotRun')
    ) { throw 'Pester case source or result is outside the complete suite.' }
    [pscustomobject]@{identity=Get-ConsumerPesterIdentity $relative $extent.StartOffset $ExpandedPath
    sourceFile=$relative
    sourceStartOffset=[int]$extent.StartOffset
    sourceStartLine=[int]$extent.StartLineNumber
    expandedPath=$ExpandedPath
    result=[string]$Test.Result
    identityError=$null}
}

$pesterCountFields = @('TotalCount','PassedCount','FailedCount','SkippedCount','InconclusiveCount','NotRunCount',
    'FailedBlocksCount','FailedContainersCount')

function Assert-ConsumerPesterWorkerDirectory([string]$Directory, [string]$RunRoot) {
    if ([IO.Path]::GetDirectoryName($Directory) -cne $RunRoot -or
        [IO.Path]::GetFileName($Directory) -cnotmatch '^repository-pester-workers-[0-9a-f]{32}$') {
        throw 'Pester worker results are outside the run-owned directory.'
    }
    $item = Get-Item -LiteralPath $Directory -Force
    if (-not $item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Pester worker result directory is invalid.'
    }
}

function Invoke-VerifiedConsumerPester([string]$Path, [string]$Manifest, [switch]$DiscoveryOnly) {
    Import-Module -Name $Manifest -Force -ErrorAction Stop
    $loadedPester = Get-Module Pester | Select-Object -First 1
    if ($null -eq $loadedPester -or -not [string]::Equals([string]$loadedPester.Version,$PesterVersion,[StringComparison]::Ordinal)) {
        throw "Verified runtime did not load Pester $PesterVersion."
    }
    $configuration = New-PesterConfiguration
    # Pester 將 Run.Path 當成萬用字元路徑，需跳脫實際檔名中的特殊字元。
    $testPath = [WildcardPattern]::Escape($Path)
    $configuration.Run.Path = $testPath
    $configuration.Run.SkipRun = [bool]$DiscoveryOnly
    $configuration.Run.PassThru = $true
    $configuration.Run.RepoRoot = $candidateRoot
    $configuration.Output.Verbosity = 'None'
    $configuration.TestRegistry.Enabled = $false
    Invoke-Pester -Configuration $configuration
}

function Get-ConsumerPesterContainerFiles($Result, [string]$TestRoot) {
    foreach ($container in $Result.Containers) {
        $name = if ($null -ne $container.PSObject.Properties['Name']) { [string]$container.Name } else { [string]$container.Item }
        [IO.Path]::GetRelativePath($TestRoot,[IO.Path]::GetFullPath($name)).Replace('\','/')
    }
}

function Get-ConsumerPesterDiscoveryExpandedPath($Test, [Management.Automation.PSModuleInfo]$PesterModule) {
    if((-not[string]::Equals($PesterVersion,'6.2.0',[StringComparison]::Ordinal)-and-not[string]::Equals($PesterVersion,'6.3.0',[StringComparison]::Ordinal))-or$null-eq$PesterModule-or-not[string]::Equals([string]$PesterModule.Version,$PesterVersion,[StringComparison]::Ordinal)){throw 'Discovery Pester module version differs from the bound version.'}
    if ($Test.ExpandedPath -notlike '*<*') { return $Test.ExpandedPath }
    # SkipRun 的名稱樣板只交給當次精確版本的 Pester API；保留本層優先的探索資料。
    # 6.3.0 使用原案例 session state，資料注入仍限既有祖先／本層資料。
    $PesterModule.Invoke({
        param($DiscoveredTest,$PesterVersion)
        $expander = {
            param($NodeName,$NodeData)
            if($args.Count-eq3){ & $args[0] -Name $NodeName -Data $NodeData -SessionStateInternal $args[2] -FormatNicelyForTemplate $args[1] }
            else{Expand-NameForSkippedTest -Name $NodeName -Data $NodeData -FormatNicelyForTemplate ${function:Format-NicelyForTemplate}}
        }
        $parts = [Collections.Generic.List[string]]::new()
        $node = $DiscoveredTest
        while ($null -ne $node -and -not ($node -is [Pester.Block] -and $node.IsRoot)) {
            $name = $node.Name
            if ($name -like '*<*') {
                $dataContext = @{}
                $ancestor = $node
                while ($null -ne $ancestor) {
                    if ($null -ne $ancestor.Data -or $ancestor.GroupId) {
                        Add-DataToContext -Destination $dataContext -Data $ancestor.Data
                    }
                    $ancestor = if ($ancestor -is [Pester.Test]) { $ancestor.Block } else { $ancestor.Parent }
                }
                $variables = [Collections.Generic.List[Management.Automation.PSVariable]]::new()
                foreach ($binding in $dataContext.GetEnumerator()) {
                    if ($binding.Key -cne '_') {
                        $variables.Add([Management.Automation.PSVariable]::new($binding.Key,$binding.Value))
                    }
                }
                $templates=@([regex]::Matches($name,'(?<!`)<([^>`]+)>'))
                foreach($template in $templates){
                    $key=[regex]::Match($template.Groups[1].Value,'^[A-Za-z_]\w*').Value
                    if($key-and-not$dataContext.ContainsKey($key)){throw 'Discovery template is missing required data.'}
                }
                $arguments=@($name,$dataContext['_'])
                if([string]::Equals($PesterVersion,'6.3.0',[StringComparison]::Ordinal)){
                    if($null-eq${function:Expand-NameFromData}-or$null-eq${function:Format-NicelyForTemplate}){throw 'Discovery expansion API is missing for Pester 6.3.0.'}
                    $state=$script:ScriptBlockSessionStateInternalProperty.GetValue($node.ScriptBlock,$null)
                    if($null-eq$state){throw 'Discovery expansion is missing the original script session state.'}
                    $script:ScriptBlockSessionStateInternalProperty.SetValue($expander,$state)
                    $arguments+=@(${function:Expand-NameFromData},${function:Format-NicelyForTemplate},$state)
                }
                $name = [string]$expander.InvokeWithContext($null,$variables,$arguments)[0]
                if([string]::IsNullOrWhiteSpace($name)-or@($templates|Where-Object{$name.Contains($_.Value)}).Count){throw 'Discovery contains an unresolved template identity.'}
            }
            $parts.Add($name)
            $node = if ($node -is [Pester.Test]) { $node.Block } else { $node.Parent }
        }
        $parts.Reverse()
        $parts -join '.'
    }, $Test,$PesterVersion)
}

function Get-ConsumerPesterDiscoveryBaseline([string]$Manifest, [string[]]$TestFiles) {
    $environmentBefore = [Environment]::GetEnvironmentVariables('Process')
    Push-Location -LiteralPath $candidateRoot
    try {
        $result = Invoke-VerifiedConsumerPester $testRoot $Manifest -DiscoveryOnly
        if ($result.Result -ceq 'Failed' -or $result.FailedCount -ne 0 -or $result.FailedBlocksCount -ne 0 -or
            $result.FailedContainersCount -ne 0) { throw 'Pester reported discovery failures.' }
        $expectedFiles = [Collections.Generic.HashSet[string]]::new($TestFiles,[StringComparer]::Ordinal)
        $containers = @(Get-ConsumerPesterContainerFiles $result $testRoot)
        $caseFiles = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $cases = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
        $module = Get-Module Pester | Select-Object -First 1
        foreach ($test in $result.Tests) {
            $expandedPath = Get-ConsumerPesterDiscoveryExpandedPath $test $module
            $case = New-ConsumerPesterCase $test $testRoot $TestFiles $expandedPath
            if (-not $cases.TryAdd($case.identity,$case.expandedPath)) { throw 'Duplicate case identity in full discovery.' }
            [void]$caseFiles.Add($case.sourceFile)
        }
    } finally {
        # 完整探索會執行檔案的頂層程式碼。逐檔 worker 需從同一份原始環境各自開始。
        foreach ($name in [Environment]::GetEnvironmentVariables('Process').Keys) {
            if (-not $environmentBefore.Contains($name)) { [Environment]::SetEnvironmentVariable($name,$null,'Process') }
        }
        foreach ($name in $environmentBefore.Keys) {
            if ([Environment]::GetEnvironmentVariable($name,'Process') -cne $environmentBefore[$name]) {
                [Environment]::SetEnvironmentVariable($name,$environmentBefore[$name],'Process')
            }
        }
        Pop-Location
    }
    if ($containers.Count -ne $TestFiles.Count -or -not $expectedFiles.SetEquals([string[]]$containers) -or
        -not $caseFiles.SetEquals($expectedFiles)) { throw 'Full discovery file inventory differs from the complete tests tree.' }
    if ($cases.Count -ne $result.TotalCount) { throw 'Full discovery case count differs from Pester totals.' }
    ,$cases
}

function Get-ConsumerPesterIdentityDifference($Baseline, $Discovery, $DiscoverySet) {
    $missing = 0
    $extra = 0
    $missingExamples = [Collections.Generic.List[string]]::new()
    $extraExamples = [Collections.Generic.List[string]]::new()
    foreach ($entry in $Baseline.GetEnumerator()) {
        if ($DiscoverySet.Contains($entry.Key)) { continue }
        $missing++
        if ($missingExamples.Count -lt 3) { $missingExamples.Add($entry.Value.Substring(0,[Math]::Min(120,$entry.Value.Length))) }
    }
    $extraIdentities = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($case in $Discovery) {
        if ($Baseline.ContainsKey($case.identity) -or -not $extraIdentities.Add($case.identity)) { continue }
        $extra++
        if ($extraExamples.Count -lt 3) {
            $extraExamples.Add($case.expandedPath.Substring(0,[Math]::Min(120,$case.expandedPath.Length)))
        }
    }
    $missingPaths = ConvertTo-Json -InputObject $missingExamples.ToArray() -Compress
    $extraPaths = ConvertTo-Json -InputObject $extraExamples.ToArray() -Compress
    $duplicates = $Discovery.Count - $DiscoverySet.Count
    "Pester worker discovery differs from full baseline: missing=$missing $missingPaths; extra=$extra $extraPaths; duplicate entries=$duplicates."
}

function Invoke-ConsumerPesterFile([string]$File, [string]$ResultPath, [string]$Manifest) {
    Assert-ConsumerPesterWorkerDirectory ([IO.Path]::GetDirectoryName($ResultPath)) $runRoot
    if ([IO.Path]::GetFileName($ResultPath) -cnotmatch '^worker-[0-9a-f]{32}\.json$') { throw 'Pester worker result path is invalid.' }
    $testPath = [IO.Path]::GetFullPath((Join-Path $testRoot $File))
    if (-not (Test-Within $testPath $testRoot) -or $File -inotlike '*.Tests.ps1' -or
        [IO.Path]::GetRelativePath($testRoot,$testPath).Replace('\','/') -cne $File -or
        -not (Test-Path -LiteralPath $testPath -PathType Leaf)) { throw 'Pester worker test path is invalid.' }

    $result = Invoke-VerifiedConsumerPester $testPath $Manifest
    $discovery = [Collections.Generic.List[object]]::new()
    $execution = [Collections.Generic.List[object]]::new()
    foreach ($test in $result.Tests) {
        $case = New-ConsumerPesterCase $test $testRoot @($File)
        $discovery.Add($case)
        if ($test.Executed) { $execution.Add($case) }
    }
    $workerResult = [ordered]@{
        testFile = $File
        Result = [string]$result.Result
        discoveryCases = $discovery.ToArray()
        executionCases = $execution.ToArray()
        containerFiles = @(Get-ConsumerPesterContainerFiles $result $testRoot)
    }
    foreach ($field in $pesterCountFields) { $workerResult[$field] = $result.$field }
    Assert-ConsumerPesterWorkerDirectory ([IO.Path]::GetDirectoryName($ResultPath)) $runRoot
    $bytes = [Text.UTF8Encoding]::new($false).GetBytes(($workerResult | ConvertTo-Json -Depth 10 -Compress) + "`n")
    $stream = [IO.FileStream]::new($ResultPath,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::Read)
    try { $stream.Write($bytes); $stream.Flush($true) } finally { $stream.Dispose() }
}

function Assert-ConsumerPesterResultFile([string]$Path) {
    $item = Get-Item -LiteralPath $Path -Force
    if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $item.LinkType) {
        throw 'Worker result must be a regular file.'
    }
}

function Read-ConsumerPesterWorkerResult($Job) {
    $result = Read-ConsumerJson $Job.resultPath -WorkerResult
    $fields = @('testFile','Result','discoveryCases','executionCases','containerFiles') + $pesterCountFields
    if (@($result.PSObject.Properties.Name).Count -ne $fields.Count -or
        @($fields | Where-Object { $_ -cnotin $result.PSObject.Properties.Name }).Count -ne 0 -or
        $result.testFile -isnot [string] -or $result.testFile -cne $Job.file -or
        $result.Result -isnot [string] -or $result.Result -cnotin @('Passed','Failed','Skipped','Inconclusive','NotRun')) {
        throw 'Worker result has an invalid file binding or result.'
    }
    foreach ($field in $pesterCountFields) {
        $count = $result.$field
        if (($count -isnot [int] -and $count -isnot [long]) -or $count -lt 0 -or $count -gt [int]::MaxValue) {
            throw "Worker result count is invalid: $field."
        }
    }
    if ($result.containerFiles -isnot [array] -or @($result.containerFiles | Where-Object { $_ -isnot [string] }).Count -ne 0) {
        throw 'Worker container inventory is malformed.'
    }
    $caseFields = @('identity','sourceFile','sourceStartOffset','sourceStartLine','expandedPath','result','identityError')
    foreach ($field in @('discoveryCases','executionCases')) {
        if ($result.$field -isnot [array]) { throw "Worker case inventory is malformed: $field." }
        foreach ($case in $result.$field) {
            if ($null -eq $case -or @($case.PSObject.Properties.Name).Count -ne $caseFields.Count -or
                @($caseFields | Where-Object { $_ -cnotin $case.PSObject.Properties.Name }).Count -ne 0 -or
                $case.sourceFile -isnot [string] -or $case.sourceFile -cne $Job.file -or
                ($case.sourceStartOffset -isnot [int] -and $case.sourceStartOffset -isnot [long]) -or
                $case.sourceStartOffset -lt 0 -or $case.sourceStartOffset -gt [int]::MaxValue -or
                ($case.sourceStartLine -isnot [int] -and $case.sourceStartLine -isnot [long]) -or
                $case.sourceStartLine -lt 1 -or $case.sourceStartLine -gt [int]::MaxValue -or
                $case.expandedPath -isnot [string] -or [string]::IsNullOrWhiteSpace($case.expandedPath) -or
                $case.result -isnot [string] -or $case.result -cnotin @('Passed','Failed','Skipped','Inconclusive','NotRun') -or
                $null -ne $case.identityError -or $case.identity -isnot [string] -or
                $case.identity -cne (Get-ConsumerPesterIdentity $case.sourceFile $case.sourceStartOffset $case.expandedPath)) {
                throw "Worker case record is invalid: $field."
            }
        }
    }
    $result
}

function New-ConsumerPesterCapture([IO.StreamReader]$Reader) {
    $buffer = [char[]]::new(8192)
    [pscustomobject]@{
        reader = $Reader
        buffer = $buffer
        text = [Text.StringBuilder]::new()
        pending = $Reader.ReadAsync($buffer,0,$buffer.Length)
    }
}

function Update-ConsumerPesterCapture($Capture, [int]$Limit) {
    while ($null -ne $Capture.pending -and $Capture.pending.IsCompleted) {
        $length = $Capture.pending.GetAwaiter().GetResult()
        if ($length -eq 0) { $Capture.pending = $null; break }
        if ($Capture.text.Length + $length -gt $Limit) { throw 'Pester worker output quota exceeded.' }
        [void]$Capture.text.Append($Capture.buffer,0,$length)
        $Capture.pending = $Capture.reader.ReadAsync($Capture.buffer,0,$Capture.buffer.Length)
    }
}

function Start-ConsumerPesterWorker($Job, [string]$PowerShell, [string]$ScriptPath) {
    $start = [Diagnostics.ProcessStartInfo]::new($PowerShell)
    $start.WorkingDirectory = $candidateRoot
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.StandardOutputEncoding = [Text.Encoding]::UTF8
    $start.StandardErrorEncoding = [Text.Encoding]::UTF8
    foreach ($argument in @('-NoProfile','-NonInteractive','-File',$ScriptPath,'-Mode','pester-file',
            '-PesterReceiptSha256',$PesterReceiptSha256,'-PesterManifestSha256',$PesterManifestSha256,
            '-PesterVersion',$PesterVersion)) {
        $start.ArgumentList.Add($argument)
    }
    foreach ($name in @($start.Environment.Keys)) {
        if ($name -match '(?i)(TOKEN|SECRET|PASSWORD|PRIVATE_KEY)') { [void]$start.Environment.Remove($name) }
    }
    $start.Environment['STANDARD_VALIDATION_PESTER_WORKER_FILE'] = $Job.file
    $start.Environment['STANDARD_VALIDATION_PESTER_WORKER_RESULT'] = $Job.resultPath
    try { $Job.process = [Diagnostics.Process]::Start($start) } finally { $start.Environment.Clear() }
    $Job.stdout = New-ConsumerPesterCapture $Job.process.StandardOutput
    $Job.stderr = New-ConsumerPesterCapture $Job.process.StandardError
}

function Close-ConsumerPesterWorker($Worker) {
    try { $Worker.process.StandardOutput.Dispose() }
    finally {
        try { $Worker.process.StandardError.Dispose() }
        finally {
            $Worker.process.Dispose()
            $Worker.process = $null
        }
    }
}

function Invoke-ConsumerPesterWorkers([object[]]$Jobs, [DateTimeOffset]$Deadline, [int]$OutputLimit,
    [Collections.Generic.List[string]]$Errors) {
    $queue = @($Jobs | Sort-Object -Property @{Expression='size';Descending=$true},ordinal)
    $parallelism = [Math]::Min(3,$Jobs.Count)
    $powerShell = (Get-Process -Id $PID).Path
    $scriptPath = $PSCommandPath
    $active = [Collections.Generic.List[object]]::new()
    $next = 0
    $endsWithNewline = $true
    $deadlineError = 'Pester workers exceeded the repository-pester deadline.'
    try {
        :workerLoop while ($next -lt $queue.Count -or $active.Count -gt 0) {
            if ([DateTimeOffset]::UtcNow -ge $Deadline) { break }
            while ($active.Count -lt $parallelism -and $next -lt $queue.Count -and [DateTimeOffset]::UtcNow -lt $Deadline) {
                $worker = $queue[$next]
                if ($active.Count -gt 0 -and ($worker.exclusive -or $active[0].exclusive)) { break }
                $next++
                $active.Add($worker)
                Start-ConsumerPesterWorker $worker $powerShell $scriptPath
            }
            foreach ($worker in $active.ToArray()) {
                Update-ConsumerPesterCapture $worker.stdout $OutputLimit
                Update-ConsumerPesterCapture $worker.stderr $OutputLimit
                if (-not $worker.process.HasExited -or $null -ne $worker.stdout.pending -or $null -ne $worker.stderr.pending) { continue }
                $stdout = $worker.stdout.text.ToString()
                if ($stdout.Length -gt 0) {
                    [Console]::Out.Write($stdout)
                    $endsWithNewline = $stdout.EndsWith("`n")
                }
                [Console]::Error.Write($worker.stderr.text.ToString())
                $worker.exitCode = $worker.process.ExitCode
                Close-ConsumerPesterWorker $worker
                if ([DateTimeOffset]::UtcNow -ge $Deadline) { break workerLoop }
                $worker.finished = $true
                $worker.stdout = $null
                $worker.stderr = $null
                [void]$active.Remove($worker)
            }
            if ($active.Count -gt 0 -and ($active.Count -ge $parallelism -or $next -eq $queue.Count -or
                $active[0].exclusive -or $queue[$next].exclusive)) {
                Start-Sleep -Milliseconds 20
            }
        }
    } catch {
        $Errors.Add("Pester worker could not run: $($_.Exception.Message)")
    } finally {
        # 先向所有 worker 送出停止，再共用一次等待時間，保留寫出失敗清冊的時間。
        $cleanupTimer = [Diagnostics.Stopwatch]::StartNew()
        $cleanupLimitMilliseconds = 500
        foreach ($worker in $active) {
            if ($null -eq $worker.process) { continue }
            try {
                # 直接子行程可能已退出，但其後代仍可能持有管線。錯誤路徑仍嘗試停止整棵行程樹。
                $worker.process.Kill($true)
            } catch {
                $Errors.Add("Pester worker cleanup failed for '$($worker.file)': $($_.Exception.Message)")
            }
        }
        foreach ($worker in $active) {
            if ($null -eq $worker.process) { continue }
            try {
                $remaining = [Math]::Max(0, $cleanupLimitMilliseconds - $cleanupTimer.ElapsedMilliseconds)
                if (-not $worker.process.WaitForExit([int]$remaining)) { $Errors.Add("Pester worker did not stop: $($worker.file).") }
                $captures = @($worker.stdout,$worker.stderr | Where-Object { $null -ne $_ })
                do {
                    foreach ($capture in $captures) {
                        try { Update-ConsumerPesterCapture $capture $OutputLimit }
                        catch {
                            $Errors.Add("Pester worker output cleanup failed for '$($worker.file)': $($_.Exception.Message)")
                            $capture.pending = $null
                        }
                    }
                    $captures = @($captures | Where-Object { $null -ne $_.pending })
                    $remaining = $cleanupLimitMilliseconds - $cleanupTimer.ElapsedMilliseconds
                    if ($captures.Count -gt 0 -and $remaining -gt 0) { Start-Sleep -Milliseconds ([Math]::Min(10,$remaining)) }
                } while ($captures.Count -gt 0 -and $cleanupTimer.ElapsedMilliseconds -lt $cleanupLimitMilliseconds)
                if ($captures.Count -gt 0) {
                    $Errors.Add("Pester worker output pipes did not close: $($worker.file).")
                }
            } catch {
                $Errors.Add("Pester worker cleanup failed for '$($worker.file)': $($_.Exception.Message)")
            } finally {
                try {
                    if ($null -ne $worker.stdout) { [Console]::Out.Write($worker.stdout.text.ToString()) }
                    if ($null -ne $worker.stderr) { [Console]::Error.Write($worker.stderr.text.ToString()) }
                } finally {
                    try { Close-ConsumerPesterWorker $worker }
                    catch { $Errors.Add("Pester worker resource disposal failed for '$($worker.file)': $($_.Exception.Message)") }
                }
            }
        }
    }
    if (-not $endsWithNewline) { [Console]::Out.WriteLine() }
    if ([DateTimeOffset]::UtcNow -ge $Deadline) { $Errors.Add($deadlineError) }
}

try {
    if ([string]::IsNullOrWhiteSpace($Mode) -or $Mode -notin @('general','pester','pester-file')) {
        throw 'Repository check Mode must be general or pester.'
    }
    $Mode=$Mode.ToLowerInvariant()
    if ($Mode -ceq 'pester-file') {
        $workerFile = $env:STANDARD_VALIDATION_PESTER_WORKER_FILE
        $workerResultPath = $env:STANDARD_VALIDATION_PESTER_WORKER_RESULT
        if ([string]::IsNullOrWhiteSpace($workerFile) -or [string]::IsNullOrWhiteSpace($workerResultPath)) {
            throw 'Pester worker is not bound by its coordinator.'
        }
        # 啟動測試前，移除只供協調者與 worker 交換的路徑。
        [Environment]::SetEnvironmentVariable('STANDARD_VALIDATION_PESTER_WORKER_FILE',$null,'Process')
        [Environment]::SetEnvironmentVariable('STANDARD_VALIDATION_PESTER_WORKER_RESULT',$null,'Process')
    }
    foreach ($name in @('PesterReceiptSha256','PesterManifestSha256')) {
        $value=[string](Get-Variable -Name $name -ValueOnly)
        if ($PSBoundParameters.ContainsKey($name) -and $value -cnotmatch '^[0-9a-f]{64}$') {
            throw "Repository check $name must be a lowercase SHA-256 value."
        }
    }
    if ($PSBoundParameters.ContainsKey('PesterVersion') -and (-not [string]::Equals($PesterVersion,'6.2.0',[StringComparison]::Ordinal) -and -not [string]::Equals($PesterVersion,'6.3.0',[StringComparison]::Ordinal))) {
        throw 'Repository check PesterVersion must be an exact supported version (6.2.0 or 6.3.0).'
    }
    if($Mode -cin @('pester','pester-file')){
        foreach($name in @('PesterReceiptSha256','PesterManifestSha256','PesterVersion')){
            if([string]::IsNullOrWhiteSpace([string](Get-Variable -Name $name -ValueOnly))){
                throw "Repository check $name is required when Mode is pester."
            }
        }
    }
    # Mode=general intentionally accepts well-formed optional Pester bindings but does not use them.
    foreach ($name in @('STANDARD_VALIDATION_CORE_RUN_ID', 'STANDARD_VALIDATION_CORE_CHECK_ID', 'STANDARD_VALIDATION_CORE_SKILLS')) {
        if ([string]::IsNullOrWhiteSpace([Environment]::GetEnvironmentVariable($name, 'Process'))) { throw "Central runner did not bind $name." }
    }
    foreach ($name in [Environment]::GetEnvironmentVariables('Process').Keys) {
        if ([string]$name -match '(?i)(TOKEN|SECRET|PASSWORD|PRIVATE_KEY)') { [Environment]::SetEnvironmentVariable([string]$name, $null, 'Process') }
    }
    if ($Mode -cne 'pester-file') { Add-ConsumerGitConfiguration }
    $candidateRoot = [IO.Path]::GetFullPath((Get-Location).Path)
    $config = Read-ConsumerJson (Join-Path $candidateRoot 'config/consumer-gate.json')
    $activeSkills=@([string]$env:STANDARD_VALIDATION_CORE_SKILLS -split ';'|Where-Object{-not[string]::IsNullOrWhiteSpace([string]$_)})
    if($activeSkills.Count-lt1-or(@($activeSkills|Sort-Object)-join"`n")-cne(@([string[]]$config.activeSkills|Sort-Object)-join"`n")){throw `
        'Central runner active Skill binding differs from consumer config.'}
    if ($Mode -eq 'general') {
        $generalChecks=@($config.repositoryChecks|Where-Object{[string]$_.kind-ceq'general'})
        if($generalChecks.Count-lt1){throw 'At least one general repository check is required.'}
        foreach($check in $generalChecks){
            $relative = [string]$check.path
            if ($relative -cnotmatch '^(?:scripts|tests)/.+\.ps1$' -or $relative -match '\.Tests\.ps1$') { throw 'General repository check path is invalid.' }
            $scriptPath = [IO.Path]::GetFullPath((Join-Path $candidateRoot $relative))
            if (-not (Test-Within $scriptPath $candidateRoot) -or -not (Test-Path -LiteralPath $scriptPath -PathType Leaf)) { throw `
                'General repository check is missing or outside the candidate.' }
            $command = Get-Command $scriptPath -CommandType ExternalScript -ErrorAction Stop
            $arguments = @{}
            if ($command.Parameters.ContainsKey('RepositoryRoot')) { $arguments.RepositoryRoot = $candidateRoot }
            if ($command.Parameters.ContainsKey('ReadOnlySnapshot')) { $arguments.ReadOnlySnapshot = $true }
            $powerShell = (Get-Process -Id $PID).Path
            $start = [Diagnostics.ProcessStartInfo]::new()
            $start.FileName = $powerShell
            $start.WorkingDirectory = $candidateRoot
            $start.UseShellExecute = $false
            $start.RedirectStandardOutput = $true
            $start.RedirectStandardError = $true
            foreach ($argument in @('-NoProfile', '-NonInteractive', '-File', $scriptPath)) {
                [void] $start.ArgumentList.Add($argument)
            }
            if ($arguments.ContainsKey('RepositoryRoot')) {
                [void] $start.ArgumentList.Add('-RepositoryRoot')
                [void] $start.ArgumentList.Add($candidateRoot)
            }
            if ($arguments.ContainsKey('ReadOnlySnapshot')) {
                [void] $start.ArgumentList.Add('-ReadOnlySnapshot')
            }
            foreach ($name in @($start.Environment.Keys)) {
                if ([string] $name -match '(?i)(TOKEN|SECRET|PASSWORD|PRIVATE_KEY)') {
                    [void] $start.Environment.Remove([string] $name)
                }
            }
            $process = [Diagnostics.Process]::new()
            try {
                $process.StartInfo = $start
                [void] $process.Start()
                $standardOutputTask = $process.StandardOutput.ReadToEndAsync()
                $standardErrorTask = $process.StandardError.ReadToEndAsync()
                $process.WaitForExit()
                $standardOutput = $standardOutputTask.GetAwaiter().GetResult()
                $standardError = $standardErrorTask.GetAwaiter().GetResult()
                [Console]::Out.Write($standardOutput)
                [Console]::Error.Write($standardError)
                if ($process.ExitCode -ne 0) {
                    throw "General repository check failed with exit code $($process.ExitCode)."
                }
            }
            finally {
                $standardOutput = $null
                $standardError = $null
                $standardOutputTask = $null
                $standardErrorTask = $null
                $start.Environment.Clear()
                $process.Dispose()
                Remove-Variable standardOutput, standardError, standardOutputTask, standardErrorTask, process -ErrorAction SilentlyContinue
            }
        }
        exit 0
    }

    $pesterChecks = @($config.repositoryChecks | Where-Object { [string]$_.kind -ceq 'pester' })
    if ($pesterChecks.Count -ne 1) { throw 'Pester repository check must be declared exactly once.' }
    $runtimeRoot = Split-Path -Parent $PSScriptRoot
    $workRoot=Split-Path -Parent $runtimeRoot
    $runRoot=Split-Path -Parent $candidateRoot
    $runId=[string]$env:STANDARD_VALIDATION_CORE_RUN_ID
    if ([IO.Path]::GetFileName($runRoot) -cne $runId -or [IO.Path]::GetFileName($candidateRoot) -cne 'candidate') {
        throw 'Pester case inventory is outside the canonical run root.'
    }
    $pesterManifest=Assert-PesterClosure $workRoot $PesterReceiptSha256 $PesterManifestSha256 $PesterVersion
    if(@(Get-Module Pester).Count-ne0){throw 'Verified Pester must not already be loaded.'}
    if ($pesterChecks.Count -ne 1 -or [string]$pesterChecks[0].path -cne 'tests') { throw 'Pester check must declare the complete tests path exactly once.' }
    $testRoot=Join-Path $candidateRoot 'tests'
    if(-not(Test-Path -LiteralPath $testRoot -PathType Container)){throw 'Complete tests tree is missing.'}
    if ($Mode -ceq 'pester-file') {
        Invoke-ConsumerPesterFile $workerFile $workerResultPath $pesterManifest
        exit 0
    }

    $deadline = [DateTimeOffset]::MaxValue
    if ($env:STANDARD_VALIDATION_CORE_PESTER_DEADLINE_UTC) {
        $deadline = [DateTimeOffset]::ParseExact($env:STANDARD_VALIDATION_CORE_PESTER_DEADLINE_UTC,'o',
            [Globalization.CultureInfo]::InvariantCulture)
    }
    $closureShaBefore = (Read-ConsumerJson (Join-Path $workRoot 'source-tools/receipt-pester.json')).installedClosureSha256
    $testEntries = Get-ChildItem -LiteralPath $testRoot -Force -Recurse -File | Where-Object { $_.Name -ilike '*.Tests.ps1' }
    $filesByName = [Collections.Generic.SortedDictionary[string,IO.FileInfo]]::new([StringComparer]::Ordinal)
    foreach ($entry in $testEntries) {
        $filesByName.Add([IO.Path]::GetRelativePath($testRoot,$entry.FullName).Replace('\','/'),$entry)
    }
    $testFiles = @($filesByName.Keys)
    if($testFiles.Count-lt1){throw 'Complete tests tree contains no Pester test file.'}
    # Core 的 processOwnership 將同帳號的惡意寫入者排除於信任邊界之外。
    # 批次前後雜湊只能偵測持續的變更，無法證明每個 worker 讀到相同快照，也無法認證其結果檔。
    $beforeSnapshot=Get-ConsumerSnapshotRows $candidateRoot
    $beforeSnapshotSha=Get-ConsumerTextSha256 (ConvertTo-Json -InputObject $beforeSnapshot -Depth 3 -Compress)
    $errors=[Collections.Generic.List[string]]::new()
    $baseline = $null
    try { $baseline = Get-ConsumerPesterDiscoveryBaseline $pesterManifest $testFiles }
    catch { $errors.Add("Pester full discovery baseline failed: $($_.Exception.Message)") }
    $workerDirectory = Join-Path $runRoot ('repository-pester-workers-' + [guid]::NewGuid().ToString('N'))
    $jobs = @(for ($index = 0; $index -lt $testFiles.Count; $index++) {
        $file = $testFiles[$index]
        [pscustomobject]@{
            file = $file
            size = $filesByName[$file].Length
            ordinal = $index
            exclusive = $false
            # 路徑只透過 worker 的環境傳遞，測試不必知道結果檔名。
            resultPath = Join-Path $workerDirectory ('worker-' + [guid]::NewGuid().ToString('N') + '.json')
            process = $null
            stdout = $null
            stderr = $null
            finished = $false
            exitCode = $null
        }
    })
    $workerDirectoryValid = $false
    try {
        foreach ($job in $jobs) {
            $contents = [IO.File]::ReadAllText($filesByName[$job.file].FullName)
            $job.exclusive = $contents.IndexOf('#pester:no-parallel',[StringComparison]::OrdinalIgnoreCase) -ge 0
        }
        $null = New-Item -Path $workerDirectory -ItemType Directory
        Assert-ConsumerPesterWorkerDirectory $workerDirectory $runRoot
        Invoke-ConsumerPesterWorkers $jobs $deadline 1MB $errors
        Assert-ConsumerPesterWorkerDirectory $workerDirectory $runRoot
        $workerDirectoryValid = $true
        $resultNames = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($job in $jobs) { [void]$resultNames.Add([IO.Path]::GetFileName($job.resultPath)) }
        $actualNames = @(Get-ChildItem -LiteralPath $workerDirectory -Force | ForEach-Object { $_.Name })
        if (-not $resultNames.SetEquals([string[]]$actualNames)) {
            $errors.Add('Pester worker result file inventory is incomplete or contains extra files.')
        }
    } catch {
        $errors.Add("Pester worker result directory could not be validated: $($_.Exception.Message)")
    }

    $closureShaAfter = $null
    try {
        $afterManifest = Assert-PesterClosure $workRoot $PesterReceiptSha256 $PesterManifestSha256 $PesterVersion
        $closureShaAfter = (Read-ConsumerJson (Join-Path $workRoot 'source-tools/receipt-pester.json')).installedClosureSha256
        if ($afterManifest -cne $pesterManifest -or $closureShaAfter -cne $closureShaBefore) {
            $errors.Add('Pester changed its verified closure.')
        }
    } catch { $errors.Add("Pester changed its verified closure: $($_.Exception.Message)") }
    try {
        $afterSnapshot = Get-ConsumerSnapshotRows $candidateRoot
        $afterSnapshotSha = Get-ConsumerTextSha256 (ConvertTo-Json -InputObject $afterSnapshot -Depth 3 -Compress)
        if ($afterSnapshotSha -cne $beforeSnapshotSha) { $errors.Add('Pester changed its candidate snapshot.') }
    } catch { $errors.Add("Pester candidate snapshot could not be validated: $($_.Exception.Message)") }

    $result = [ordered]@{}
    foreach ($field in $pesterCountFields) { $result[$field] = 0L }
    $discovery = [Collections.Generic.List[object]]::new()
    $execution = [Collections.Generic.List[object]]::new()
    $containerFiles = [Collections.Generic.List[string]]::new()
    $discoverySet = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $identitySet = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $discoveredFiles = [Collections.Generic.SortedSet[string]]::new([StringComparer]::Ordinal)
    $workerResultCount = 0
    # jobs 依檔名的 ordinal 順序建立。依此合併，與 worker 的完成順序無關。
    foreach ($job in $jobs) {
        if (-not $job.finished) { continue }
        if ($job.exitCode -ne 0) {
            $errors.Add("Pester worker '$($job.file)' failed with exit code $($job.exitCode).")
            continue
        }
        if (-not $workerDirectoryValid) { continue }
        try { $workerResult = Read-ConsumerPesterWorkerResult $job }
        catch {
            $errors.Add("Pester worker result for '$($job.file)' is missing or invalid: $($_.Exception.Message)")
            continue
        }
        $workerResultCount++
        foreach ($field in $pesterCountFields) { $result[$field] += $workerResult.$field }
        $containerFiles.AddRange([string[]]$workerResult.containerFiles)
        foreach ($case in $workerResult.discoveryCases) {
            $discovery.Add($case)
            [void]$discoverySet.Add($case.identity)
            [void]$discoveredFiles.Add($case.sourceFile)
        }
        foreach ($case in $workerResult.executionCases) {
            $execution.Add($case)
            [void]$identitySet.Add($case.identity)
        }
        if (
            $workerResult.Result -cne 'Passed' -or $workerResult.TotalCount -lt 1 -or
            $workerResult.PassedCount -ne $workerResult.TotalCount -or $workerResult.FailedCount -ne 0 -or
            $workerResult.SkippedCount -ne 0 -or $workerResult.InconclusiveCount -ne 0 -or $workerResult.NotRunCount -ne 0 -or
            $workerResult.FailedBlocksCount -ne 0 -or $workerResult.FailedContainersCount -ne 0 -or
            @($workerResult.discoveryCases | Where-Object result -CNE 'Passed').Count -ne 0 -or
            @($workerResult.executionCases | Where-Object result -CNE 'Passed').Count -ne 0
        ) { $errors.Add("Pester did not report a complete unskipped pass. File: $($job.file)") }
        if ($workerResult.containerFiles.Count -ne 1 -or $workerResult.containerFiles[0] -cne $job.file -or
            $workerResult.discoveryCases.Count -ne $workerResult.TotalCount -or
            $workerResult.executionCases.Count -ne $workerResult.TotalCount) {
            $errors.Add("Pester case, container, or test-file identity is incomplete. File: $($job.file)")
        }
    }
    if (
        $workerResultCount -ne $testFiles.Count -or
        $discovery.Count -ne $result.TotalCount -or $execution.Count -ne $result.TotalCount -or
        $containerFiles.Count -ne $testFiles.Count
    ) { $errors.Add('Pester case, container, or test-file identity is incomplete.') }
    $duplicateDiscovery = $discoverySet.Count -ne $discovery.Count
    $duplicateExecution = $identitySet.Count -ne $execution.Count
    if ($duplicateDiscovery) { $errors.Add('Pester discovery case identity contains duplicates.') }
    if ($duplicateExecution) { $errors.Add('Pester execution case identity contains duplicates.') }
    if (-not $duplicateDiscovery -and -not $duplicateExecution -and -not $discoverySet.SetEquals($identitySet)) {
        $errors.Add('Pester discovery and execution case identities differ.')
    }
    if ($null -ne $baseline -and ($duplicateDiscovery -or -not $discoverySet.SetEquals($baseline.Keys))) {
        $errors.Add((Get-ConsumerPesterIdentityDifference $baseline $discovery $discoverySet))
    }
    if (-not $discoveredFiles.SetEquals([string[]]$testFiles)) {
        $errors.Add('Pester discovered case file inventory is incomplete.')
    }
    $identities = @($execution | ForEach-Object { $_.identity })
    $ledger=[ordered]@{
        schemaVersion=1
        report='standard-core-pester-case-inventory-v1'
        coreRunId=$runId
        candidateSnapshotIdentity=[ordered]@{coreRunId=$runId
        root=$candidateRoot}
        candidateSnapshotSha256=$beforeSnapshotSha
        pesterModule=[ordered]@{version=$PesterVersion
        manifestPath=$pesterManifest
        moduleRoot=Split-Path -Parent $pesterManifest
        lockPath=Join-Path $workRoot 'source-tools/receipt-pester.json'
        lockSha256=$PesterReceiptSha256
        closureSha256Before=$closureShaBefore
        closureSha256After=$closureShaAfter}
        runPath='tests'
        runScope='complete-unfiltered-tests-tree'
        testFileInventory=$testFiles
        containerFileInventory=$containerFiles.ToArray()
        discoveredCaseFileInventory=@($discoveredFiles)
        caseDiscoveryCount=$discovery.Count
        caseExecutionCount=$execution.Count
        containerCount=$containerFiles.Count
        failedBlockCount=$result.FailedBlocksCount
        failedContainerCount=$result.FailedContainersCount
        terminalStatus=if($errors.Count-eq0){'complete'}else{'failed'}
        reportedCounts=[ordered]@{Passed=$result.PassedCount
        Failed=$result.FailedCount
        Skipped=$result.SkippedCount
        Inconclusive=$result.InconclusiveCount
        NotRun=$result.NotRunCount}
        shardIdentity='core-full'
        shardCaseIdentities=$identities
        shardUnion=[ordered]@{discoveryCount=$discovery.Count
        executionUnionCount=$identitySet.Count
        complete=($errors.Count-eq0)}
        discoveryCases=$discovery.ToArray()
        executionCases=$execution.ToArray()
        complete=($errors.Count-eq0)
        errors=@($errors)
    }
    $ledgerPath=Join-Path $runRoot 'repository-pester-case-inventory-v1.json'
    $ledgerBytes=[Text.UTF8Encoding]::new($false).GetBytes(($ledger|ConvertTo-Json -Depth 30 -Compress)+"`n")
    $stream=[IO.FileStream]::new($ledgerPath,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::Read)
    try{$stream.Write($ledgerBytes)
    $stream.Flush($true)}finally{$stream.Dispose()}
    $summary = [ordered]@{
        schemaVersion = 1
        report = 'standard-core-pester-result-v1'
        total = $result.TotalCount
        passed = $result.PassedCount
        failed = $result.FailedCount
        skipped = $result.SkippedCount
    }
    if ($errors.Count -ne 0) {
        foreach ($message in $errors) { [Console]::Error.WriteLine($message) }
        foreach ($message in @($ledger.executionCases | Where-Object { [string]$_.result -ceq 'Failed' } |
            ForEach-Object { [string]$_.expandedPath })) {
            [Console]::Error.WriteLine($message)
        }
        exit 1
    }
    [Console]::Out.WriteLine(($summary | ConvertTo-Json -Compress))
    exit 0
} catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
}
