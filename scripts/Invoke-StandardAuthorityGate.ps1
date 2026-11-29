[CmdletBinding()]
param(
    [string] $ArtifactsRoot = $(
        if (-not [string]::IsNullOrWhiteSpace($env:RUNNER_TEMP)) { $env:RUNNER_TEMP }
        else { [System.IO.Path]::GetTempPath() }
    ),

    [switch] $DefineFunctionsOnly,

    [string] $CandidateRoot,

    [string] $AuthorityRoot,

    [string] $CandidateRevision,

    [string] $AuthorityRevision,

    [string] $EventName,

    [string] $ResultArtifact,

    [switch] $AllowDevelopmentContent,

    [switch] $BindingOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Import-AuthorityPlatformRuntime {
    $module=Import-Module -Name (Join-Path $PSScriptRoot 'platform-runtime.psd1') -PassThru -ErrorAction Stop
    if (@($module).Count -ne 1 -or [IO.Path]::GetFullPath($module.ModuleBase) -cne [IO.Path]::GetFullPath($PSScriptRoot)) {
        throw 'Authority platform runtime did not load from its bound source root.'
    }
    & $module.ExportedCommands['Assert-PlatformRuntimeInventory'] | Out-Null
    return $module
}

function Get-AuthorityTestPaths {
    param([Parameter(Mandatory=$true)][string]$Root,$Policy)
    if($null -eq $Policy){$Policy=Read-AuthorityJson -Path (Join-Path $Root 'docs/standards/validation-security-gate.json') -Context 'Ordinary authority policy'}
    $expected=@(
        'tests/internal-source-continuation.Tests.ps1',
        'tests/skill-repository-standard.Tests.ps1',
        'tests/skill-repository-workflows.Tests.ps1',
        'tests/standard-authority-entry-preflight.Tests.ps1',
        'tests/standard-entry-point-binding.Tests.ps1',
        'tests/standard-core-pester-adapter.Tests.ps1'
    )
    $ordinary=Get-AuthorityRequiredProperty -Object $Policy -Name 'ordinaryAuthority' -Context 'Authority policy'
    Assert-AuthorityJsonPropertySet -Object $ordinary -Expected @('pesterVersion','testPaths','skippedCount','externalToolAcquisition','processBoundary','unixIsolation','limitations') -Context 'Ordinary authority policy'
    Assert-AuthorityExactStringSequence -Value $ordinary.testPaths -Expected $expected -Context 'Ordinary authority test inventory'
    Assert-AuthorityExactString -Value $ordinary.pesterVersion -Expected '4.10.1' -Context 'Ordinary authority Pester'
    Assert-AuthorityNonNegativeInteger -Value $ordinary.skippedCount -Context 'Ordinary authority skips'
    if($ordinary.skippedCount -ne 0){throw 'Ordinary authority skips must equal zero.'}
    Assert-AuthorityExactBoolean -Value $ordinary.externalToolAcquisition -Expected $false -Context 'Ordinary authority external acquisition'
    Assert-AuthorityExactString -Value $ordinary.processBoundary -Expected 'platform-runtime-p3' -Context 'Ordinary authority process boundary'
    Assert-AuthorityExactString -Value $ordinary.unixIsolation -Expected 'cooperative' -Context 'Ordinary authority Unix isolation'
    Assert-AuthorityExactStringSequence -Value $ordinary.limitations -Expected @('A1: same-account malicious concurrent writers are outside the protection boundary') -Context 'Ordinary authority limitations'
    return @($ordinary.testPaths | ForEach-Object {Join-Path $Root $_})
}

function Invoke-AuthorityPesterTests {
    param($Runtime,$Preparation,[string[]]$TestPaths,[string]$RepositoryRoot)
    $work=& $Runtime.ExportedCommands['New-PlatformPrivateRoot'] -Parent ([IO.Path]::GetTempPath()) -Leaf ('authority-tests-'+[guid]::NewGuid().ToString('N'))
    try {
        $scriptPath=Join-Path $work 'tests.ps1'
        $resultPath=Join-Path $work 'result.json'
        $child=@'
$ErrorActionPreference='Stop'
. $env:STANDARD_AUTHORITY_GATE -DefineFunctionsOnly
$pesterManifestPath=$env:STANDARD_AUTHORITY_PESTER_MANIFEST
$authorityTestPaths=@($env:STANDARD_AUTHORITY_TEST_PATHS|ConvertFrom-Json)
$pesterManifestItem = Get-Item -Force -LiteralPath $pesterManifestPath -ErrorAction Stop
if ($pesterManifestItem.PSIsContainer -or ($pesterManifestItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
    throw "Pester 4.10.1 manifest must be a regular non-reparse file: $pesterManifestPath"
}
$pesterManifest = Import-PowerShellDataFile -LiteralPath $pesterManifestPath -ErrorAction Stop
if ([version]$pesterManifest.ModuleVersion -ne [version]'4.10.1') {
    throw "Pester manifest version must be exactly 4.10.1: $pesterManifestPath"
}
$pesterRootModuleName = ''
if ($pesterManifest.ContainsKey('RootModule')) {
    $pesterRootModuleName = [string]$pesterManifest['RootModule']
}
if ([string]::IsNullOrWhiteSpace($pesterRootModuleName) -and $pesterManifest.ContainsKey('ModuleToProcess')) {
    $pesterRootModuleName = [string]$pesterManifest['ModuleToProcess']
}
if ([string]::IsNullOrWhiteSpace($pesterRootModuleName) -or [IO.Path]::IsPathRooted($pesterRootModuleName)) {
    throw "Pester 4.10.1 manifest must declare a relative root module: $pesterManifestPath"
}
$pesterModuleBasePath = [IO.Path]::GetDirectoryName($pesterManifestPath)
$pesterRootModulePath = [IO.Path]::GetFullPath((Join-Path $pesterModuleBasePath $pesterRootModuleName))
$pesterPathComparison = if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
    [StringComparison]::OrdinalIgnoreCase
}
else {
    [StringComparison]::Ordinal
}
$pesterModuleBaseItem = Get-Item -Force -LiteralPath $pesterModuleBasePath -ErrorAction Stop
$pesterModuleBasePrefix = $pesterModuleBasePath.TrimEnd([char[]]@('\', '/')) + [IO.Path]::DirectorySeparatorChar
if (-not $pesterModuleBaseItem.PSIsContainer -or ($pesterModuleBaseItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0 -or
    -not $pesterRootModulePath.StartsWith($pesterModuleBasePrefix, $pesterPathComparison)) {
    throw "Pester root module must stay under its regular verified module directory: $pesterRootModulePath"
}
$pesterRootModuleItem = Get-Item -Force -LiteralPath $pesterRootModulePath -ErrorAction Stop
if ($pesterRootModuleItem.PSIsContainer -or ($pesterRootModuleItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
    throw "Pester root module must be a regular non-reparse file: $pesterRootModulePath"
}
$pesterManifestSha256 = (Get-FileHash -LiteralPath $pesterManifestPath -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()
$pesterRootModuleSha256 = (Get-FileHash -LiteralPath $pesterRootModulePath -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()
$loadedPesterModules = @(Import-Module -Name $pesterManifestPath -Force -PassThru -ErrorAction Stop)
if ($loadedPesterModules.Count -ne 1) {
    throw "Importing the verified Pester manifest must load exactly one root module; found $($loadedPesterModules.Count)."
}
$loadedPester = $loadedPesterModules[0]
$loadedPesterRootModuleSha256 = (Get-FileHash -LiteralPath $pesterRootModulePath -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()
$loadedPesterManifestSha256 = (Get-FileHash -LiteralPath $pesterManifestPath -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()
if ($loadedPester.Name -cne 'Pester' -or $loadedPester.Version -ne [version]'4.10.1' -or
    -not (Test-AuthorityPathEqual -Left ([string]$loadedPester.Path) -Right $pesterRootModulePath) -or
    -not (Test-AuthorityPathEqual -Left ([string]$loadedPester.ModuleBase) -Right $pesterModuleBasePath) -or
    $loadedPesterRootModuleSha256 -cne $pesterRootModuleSha256 -or $loadedPesterManifestSha256 -cne $pesterManifestSha256) {
    throw 'The loaded authority test engine must match the verified Pester 4.10.1 manifest, module base, root-module path, and file hashes.'
}
$pesterResult = Invoke-Pester -Script $authorityTestPaths -Strict -PassThru
$counts=[ordered]@{}
foreach($name in @('TotalCount','PassedCount','FailedCount','SkippedCount','PendingCount','InconclusiveCount')){
    $counts[$name]=$pesterResult.$name
}
if($null -ne $pesterResult.PSObject.Properties['Errors']){$counts['Errors']=@($pesterResult.Errors)}
$bytes=[Text.UTF8Encoding]::new($false).GetBytes(($counts|ConvertTo-Json -Depth 10))
$stream=[IO.File]::Open($env:STANDARD_AUTHORITY_PESTER_RESULT,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
try{$stream.Write($bytes,0,$bytes.Length);$stream.Flush($true)}finally{$stream.Dispose()}
'@
        [IO.File]::WriteAllText($scriptPath,$child,[Text.UTF8Encoding]::new($false))
        $environment=[Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
        foreach($entry in [Environment]::GetEnvironmentVariables().GetEnumerator()){$environment[[string]$entry.Key]=[string]$entry.Value}
        $environment['STANDARD_AUTHORITY_GATE']=Join-Path $PSScriptRoot 'Invoke-StandardAuthorityGate.ps1'
        $environment['STANDARD_AUTHORITY_PESTER_MANIFEST']=$Preparation.modulePath
        $environment['STANDARD_AUTHORITY_TEST_PATHS']=ConvertTo-Json -InputObject $TestPaths -Compress
        $environment['STANDARD_AUTHORITY_PESTER_RESULT']=$resultPath
        # Pester fixtures retain the caller's tool environment; the engine and
        # launcher identities are explicit and verified independently by P4/P2.
        $arguments=@('-NoLogo','-NoProfile','-NonInteractive')
        if([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT){$arguments+=@('-ExecutionPolicy','Bypass')}
        $arguments+=@('-File',$scriptPath)
        & $Runtime.ExportedCommands['Assert-PlatformAuthorityPester'] -Receipt $Preparation
        $run=& $Runtime.ExportedCommands['Invoke-PlatformPreparationCommand'] -Command $Preparation.executablePath -Arguments $arguments -Environment $environment -WorkingDirectory $RepositoryRoot -TimeoutMilliseconds 3600000 -PreparationReceipt $Preparation
        if(-not [string]::IsNullOrWhiteSpace($run.stdout)){Write-Host $run.stdout}
        if($run.exitCode -ne 0){throw "Authority Pester child failed (exit $($run.exitCode)): $($run.stderr)"}
        if(-not [string]::IsNullOrWhiteSpace($run.stderr)){Write-Verbose $run.stderr}
        & $Runtime.ExportedCommands['Assert-PlatformAuthorityPester'] -Receipt $Preparation
        return [pscustomobject]@{result=(Read-AuthorityJson -Path $resultPath -Context 'Owned authority Pester result');processOwnership=$run.processOwnership}
    } finally {
        # P3 has closed the child and its loaded DLLs before reclaiming files.
        [IO.Directory]::Delete($work,$true)
    }
}

function Get-AuthorityEntryPreflight {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string] $RunningScriptPath,
        [AllowNull()][AllowEmptyString()][string] $CandidateRoot,
        [AllowNull()][AllowEmptyString()][string] $AuthorityRoot,
        [AllowNull()][AllowEmptyString()][string] $CandidateRevision,
        [AllowNull()][AllowEmptyString()][string] $AuthorityRevision,
        [AllowNull()][AllowEmptyString()][string] $EventName,
        [AllowNull()][AllowEmptyString()][string] $ResultArtifact,
        [switch] $AllowDevelopmentContent
    )

    $missingIdentity = @()
    foreach ($identity in @(
            [pscustomobject]@{ name = 'CandidateRoot'; value = $CandidateRoot },
            [pscustomobject]@{ name = 'AuthorityRoot'; value = $AuthorityRoot },
            [pscustomobject]@{ name = 'CandidateRevision'; value = $CandidateRevision },
            [pscustomobject]@{ name = 'AuthorityRevision'; value = $AuthorityRevision },
            [pscustomobject]@{ name = 'EventName'; value = $EventName },
            [pscustomobject]@{ name = 'ResultArtifact'; value = $ResultArtifact }
        )) {
        if ([string]::IsNullOrWhiteSpace([string]$identity.value)) { $missingIdentity += [string]$identity.name }
    }
    if ($missingIdentity.Count -gt 0) {
        throw ('STANDARD_ENTRY_INVALID|Missing required explicit preflight identity: ' + ($missingIdentity -join ', ') + '.')
    }

    $candidateFullRoot = [IO.Path]::GetFullPath($CandidateRoot)
    $expectedGatePath = [IO.Path]::GetFullPath((Join-Path $candidateFullRoot 'scripts/Invoke-StandardAuthorityGate.ps1'))
    $runningGatePath = [IO.Path]::GetFullPath($RunningScriptPath)
    $pathComparison = if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
        [StringComparison]::OrdinalIgnoreCase
    }
    else { [StringComparison]::Ordinal }
    if (-not [string]::Equals($runningGatePath, $expectedGatePath, $pathComparison)) {
        throw 'STANDARD_ENTRY_BLOCKED|running authority gate script must equal CandidateRoot/scripts/Invoke-StandardAuthorityGate.ps1.'
    }

    $candidateModulePath = [IO.Path]::GetFullPath((Join-Path $candidateFullRoot 'scripts/StandardEntryPointContract.psm1'))
    if (-not (Test-Path -LiteralPath $candidateModulePath -PathType Leaf)) {
        throw 'STANDARD_ENTRY_BLOCKED|candidate StandardEntryPointContract module is missing.'
    }
    $loadedModule = Import-Module -Name $candidateModulePath -Force -PassThru -ErrorAction Stop
    if ($null -eq $loadedModule -or [string]::IsNullOrWhiteSpace([string]$loadedModule.Path)) {
        throw 'STANDARD_ENTRY_BLOCKED|candidate StandardEntryPointContract module could not be resolved.'
    }
    $loadedModulePath = [IO.Path]::GetFullPath([string]$loadedModule.Path)
    if (-not [string]::Equals($loadedModulePath, $candidateModulePath, $pathComparison)) {
        throw 'STANDARD_ENTRY_BLOCKED|loaded StandardEntryPointContract module must equal CandidateRoot/scripts/StandardEntryPointContract.psm1.'
    }

    $bindingParameters = @{
        CandidateRoot = $candidateFullRoot
        AuthorityRoot = $AuthorityRoot
        CandidateRevision = $CandidateRevision
        AuthorityRevision = $AuthorityRevision
        EntryId = 'standard-v1-authority'
        EventName = $EventName
        RequiredChecks = @('Standard v1 authority gate')
        ResultArtifact = $ResultArtifact
    }
    if ($AllowDevelopmentContent) { $bindingParameters.AllowDevelopmentContent = $true }
    $binding = New-StandardEntryPointBinding @bindingParameters
    [void](Assert-StandardEntryPointBinding -Binding $binding)
    return $binding
}

function Get-AuthorityProperty {
    param(
        [Parameter(Mandatory = $true)] $Object,
        [Parameter(Mandatory = $true)][string] $Name,
        $DefaultValue = $null
    )

    if ($null -eq $Object) { return ,$DefaultValue }
    if ($Object -is [System.Collections.IDictionary]) {
        if (-not $Object.Contains($Name)) { return ,$DefaultValue }
        return ,$Object[$Name]
    }
    if ($null -eq $Object.PSObject) { return ,$DefaultValue }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) { return ,$DefaultValue }
    return ,$property.Value
}

function Get-AuthorityRequiredProperty {
    param(
        [Parameter(Mandatory = $true)] $Object,
        [Parameter(Mandatory = $true)][string] $Name,
        [Parameter(Mandatory = $true)][string] $Context
    )

    if ($null -eq $Object) {
        throw "$Context is missing required property '$Name'."
    }
    if ($Object -is [System.Collections.IDictionary]) {
        if (-not $Object.Contains($Name) -or $null -eq $Object[$Name]) {
            throw "$Context is missing required property '$Name'."
        }
        return ,$Object[$Name]
    }
    if ($null -eq $Object.PSObject) {
        throw "$Context is missing required property '$Name'."
    }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property -or $null -eq $property.Value) {
        throw "$Context is missing required property '$Name'."
    }
    return ,$property.Value
}

function Assert-AuthorityRunReceiptContext {
    param(
        [Parameter(Mandatory = $true)] $Receipt,
        [Parameter(Mandatory = $true)][string] $ExpectedRunId,
        [Parameter(Mandatory = $true)][string] $Context
    )

    if ($ExpectedRunId -notmatch '^[0-9a-f]{32}$') {
        throw "$Context expected run id is malformed."
    }
    $actualRunId = Get-AuthorityRequiredProperty -Object $Receipt -Name 'resolutionRunId' -Context $Context
    if ($actualRunId -isnot [string] -or [string]$actualRunId -cne $ExpectedRunId) {
        throw "$Context is bound to a different authority run."
    }

    $resolvedAtUtc = Get-AuthorityRequiredProperty -Object $Receipt -Name 'resolvedAtUtc' -Context $Context
    if ($resolvedAtUtc -is [DateTime]) {
        if ($resolvedAtUtc.Kind -ne [DateTimeKind]::Utc) {
            throw "$Context resolvedAtUtc is not UTC."
        }
    }
    elseif ($resolvedAtUtc -is [DateTimeOffset]) {
        if ($resolvedAtUtc.Offset -ne [TimeSpan]::Zero) {
            throw "$Context resolvedAtUtc is not UTC."
        }
    }
    elseif ($resolvedAtUtc -is [string] -and
        [string]$resolvedAtUtc -match '^[0-9]{4}-[0-9]{2}-[0-9]{2}T.*Z$') {
        # The JSON reader on Windows PowerShell materializes ISO timestamps as
        # DateTime; retain a string fallback for callers that preserve JSON text.
    }
    else {
        throw "$Context resolvedAtUtc is missing or not a UTC timestamp."
    }
    $parsedResolvedAtUtc = [DateTimeOffset]::MinValue
    $resolvedAtText = if ($resolvedAtUtc -is [DateTime]) {
        $resolvedAtUtc.ToUniversalTime().ToString('o', [Globalization.CultureInfo]::InvariantCulture)
    }
    elseif ($resolvedAtUtc -is [DateTimeOffset]) {
        $resolvedAtUtc.ToUniversalTime().ToString('o', [Globalization.CultureInfo]::InvariantCulture)
    }
    else { [string]$resolvedAtUtc }
    if (-not [DateTimeOffset]::TryParse(
            $resolvedAtText,
            [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::None,
            [ref]$parsedResolvedAtUtc) -or
        $parsedResolvedAtUtc.Offset -ne [TimeSpan]::Zero -or
        $parsedResolvedAtUtc -gt [DateTimeOffset]::UtcNow.AddMinutes(5) -or
        $parsedResolvedAtUtc -lt [DateTimeOffset]::UtcNow.AddMinutes(-15)) {
        throw "$Context resolvedAtUtc is outside the fresh validation receipt window."
    }

    $receiptExecutionContext = Get-AuthorityRequiredProperty -Object $Receipt -Name 'executionContext' -Context $Context
    $executionOs = Get-AuthorityRequiredProperty -Object $receiptExecutionContext -Name 'os' -Context "$Context executionContext"
    $executionArchitecture = Get-AuthorityRequiredProperty -Object $receiptExecutionContext -Name 'architecture' -Context "$Context executionContext"
    if ($executionOs -isnot [string] -or [string]$executionOs -notmatch '^(windows|unix|osx|other)$' -or
        $executionArchitecture -isnot [string] -or [string]$executionArchitecture -notmatch '^[a-z0-9_-]+$') {
        throw "$Context executionContext is malformed."
    }
    return $true
}

function New-AuthorityRunOwnedToolRoot {
    param(
        [Parameter(Mandatory = $true)][string] $RunId
    )

    if ($RunId -notmatch '^[0-9a-f]{32}$') {
        throw 'Authority tool root requires a lowercase 32-character run id.'
    }

    # Bound the deepest Spector venv path, not only this run-owned parent.
    # A short parent can still leave pip's site-packages probe beyond MAX_PATH.
    $isWindowsHost = [System.Runtime.InteropServices.RuntimeInformation]::IsOSPlatform([System.Runtime.InteropServices.OSPlatform]::Windows)
    $runtime=Import-AuthorityPlatformRuntime
    if(-not $isWindowsHost) {
        # Unix has no Windows venv/MAX_PATH budget or LocalAppData fallback.
        return & $runtime.ExportedCommands['New-PlatformPrivateRoot'] -Parent ([IO.Path]::GetTempPath()) -Leaf ("svt-tools-{0}" -f $RunId)
    }
    $pathComparer = if ($isWindowsHost) { [System.StringComparer]::OrdinalIgnoreCase } else { [System.StringComparer]::Ordinal }
    $candidateErrors = [System.Collections.Generic.List[string]]::new()
    $availableCandidates = [System.Collections.Generic.List[object]]::new()
    $candidatePaths = [System.Collections.Generic.HashSet[string]]::new($pathComparer)

    $baseCandidates = [System.Collections.Generic.List[object]]::new()
    try {
        $baseCandidates.Add([pscustomobject]@{
            Name = 'current TEMP'
            Path = [System.IO.Path]::GetTempPath()
        })
    }
    catch {
        $candidateErrors.Add("current TEMP is unavailable: $($_.Exception.Message)")
    }

    if ($isWindowsHost) {
        $localAppData = [System.Environment]::GetEnvironmentVariable('LOCALAPPDATA', [System.EnvironmentVariableTarget]::Process)
        if (-not [string]::IsNullOrWhiteSpace($localAppData)) {
            try {
                $baseCandidates.Add([pscustomobject]@{
                    Name = 'LocalAppData Temp'
                    Path = (Join-Path $localAppData 'Temp')
                })
            }
            catch {
                $candidateErrors.Add("LocalAppData Temp is unavailable: $($_.Exception.Message)")
            }
        }
        else {
            $candidateErrors.Add('LocalAppData Temp is unavailable because LOCALAPPDATA is empty.')
        }
    }

    foreach ($candidate in $baseCandidates) {
        try {
            if ([string]::IsNullOrWhiteSpace([string]$candidate.Path)) {
                throw 'The temp base is empty.'
            }
            $basePath = [System.IO.Path]::TrimEndingDirectorySeparator([System.IO.Path]::GetFullPath([string]$candidate.Path))
            if (-not $candidatePaths.Add($basePath)) { continue }

            $ancestorPath = $basePath
            $baseIsUsable = $true
            while ($true) {
                try {
                    $baseItem = Get-Item -Force -LiteralPath $ancestorPath -ErrorAction Stop
                }
                catch {
                    $candidateErrors.Add("$($candidate.Name) is inaccessible at ${ancestorPath}: $($_.Exception.Message)")
                    $baseIsUsable = $false
                    break
                }

                if (-not $baseItem.PSIsContainer -or
                    ($isWindowsHost -and ($baseItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)) {
                    $candidateErrors.Add("$($candidate.Name) has a non-directory or reparse-point ancestor: $ancestorPath")
                    $baseIsUsable = $false
                    break
                }

                if (-not $isWindowsHost) { break }
                $parent = [System.IO.Directory]::GetParent($ancestorPath)
                if ($null -eq $parent -or [string]::Equals($parent.FullName, $ancestorPath, [System.StringComparison]::OrdinalIgnoreCase)) { break }
                $ancestorPath = $parent.FullName
            }
            if (-not $baseIsUsable) { continue }

            $toolRoot = [System.IO.Path]::GetFullPath((Join-Path $basePath ("svt-tools-{0}" -f $RunId)))
            $probePath = $null
            if ($isWindowsHost) {
                $probeName = ('p' * 96) + '.probe'
                $probePath = Join-Path (Join-Path (Join-Path (Join-Path $toolRoot ('ss-' + ('a' * 12))) 'venv') 'Lib') (Join-Path 'site-packages' $probeName)
            }
            $availableCandidates.Add([pscustomobject]@{
                Name = [string]$candidate.Name
                BasePath = $basePath
                ToolRoot = $toolRoot
                ProbePath = $probePath
            })
        }
        catch {
            $candidateErrors.Add("$($candidate.Name) path is invalid: $($_.Exception.Message)")
        }
    }

    # Never evade a run-id collision by selecting another temp base.
    # Only accessible regular candidates take part in the create-only collision check.
    foreach ($candidate in $availableCandidates) {
        $existingRoot = $null
        try {
            $existingRoot = Get-Item -Force -LiteralPath $candidate.ToolRoot -ErrorAction Stop
        }
        catch {
            if ($_.CategoryInfo.Category -ne [System.Management.Automation.ErrorCategory]::ObjectNotFound) {
                throw "Unable to verify the create-only authority tool root in $($candidate.Name): $($_.Exception.Message)"
            }
        }
        if ($null -ne $existingRoot) {
            throw "Authority tool root already exists for this run in $($candidate.Name): $($candidate.ToolRoot)"
        }
    }

    $eligibleCandidateCount = 0
    foreach ($candidate in $availableCandidates) {
        if ($isWindowsHost) {
            if ($candidate.ProbePath.Length -ge 248) {
                $candidateErrors.Add("$($candidate.Name) exceeds the 248-character Python venv probe-path budget ($($candidate.ProbePath.Length)): $($candidate.BasePath)")
                continue
            }
        }
        $eligibleCandidateCount++

        try {
            $createdRoot=& $runtime.ExportedCommands['New-PlatformPrivateRoot'] -Parent $candidate.BasePath -Leaf ([IO.Path]::GetFileName($candidate.ToolRoot))
        }
        catch {
            $rootAfterFailure = $null
            try { $rootAfterFailure = Get-Item -Force -LiteralPath $candidate.ToolRoot -ErrorAction Stop }
            catch {
                if ($_.CategoryInfo.Category -ne [System.Management.Automation.ErrorCategory]::ObjectNotFound) {
                    throw "Unable to verify the create-only authority tool root after allocation failed in $($candidate.Name): $($_.Exception.Message)"
                }
            }
            if ($null -ne $rootAfterFailure) {
                throw "Authority tool root collided during create-only allocation in $($candidate.Name): $($candidate.ToolRoot)"
            }
            $candidateErrors.Add("$($candidate.Name) could not create its run-owned root: $($_.Exception.Message)")
            continue
        }

        $toolRootItem = Get-Item -Force -LiteralPath $candidate.ToolRoot -ErrorAction Stop
        if (-not $toolRootItem.PSIsContainer -or
            ($toolRootItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw "Authority tool root must be a new non-reparse directory: $($candidate.ToolRoot)"
        }
        return $createdRoot
    }

    if ($eligibleCandidateCount -eq 0) {
        if ($isWindowsHost) {
            throw "No authority tool temp candidate satisfies the Windows Python venv probe-path budget (<248 characters). $($candidateErrors -join ' | ')"
        }

    }
    if ($isWindowsHost) {
        throw "No authority tool temp candidate could create a run-owned root within the Windows Python venv probe-path budget (<248 characters). $($candidateErrors -join ' | ')"
    }

}

function Assert-AuthorityUpstreamAdapterReport {
    param([Parameter(Mandatory = $true)] $Report)

    $schemaVersion = Get-AuthorityRequiredProperty -Object $Report -Name 'schemaVersion' -Context 'Upstream adapter report'
    $policy = Get-AuthorityRequiredProperty -Object $Report -Name 'policy' -Context 'Upstream adapter report'
    $adapterVersion = Get-AuthorityRequiredProperty -Object $Report -Name 'adapterVersion' -Context 'Upstream adapter report'
    $status = Get-AuthorityRequiredProperty -Object $Report -Name 'status' -Context 'Upstream adapter report'
    $decision = Get-AuthorityRequiredProperty -Object $Report -Name 'decision' -Context 'Upstream adapter report'
    if (($schemaVersion -isnot [int] -and $schemaVersion -isnot [long]) -or [int64]$schemaVersion -ne 1 -or
        $policy -isnot [string] -or [string]$policy -cne 'upstream-interoperability-adapter-v1' -or
        $adapterVersion -isnot [string] -or [string]$adapterVersion -cne 'upstream-interoperability-adapter-v1' -or
        $status -isnot [string] -or [string]$status -notin @('passed', 'not-applicable') -or
        $decision -isnot [string] -or [string]$decision -notin @('PASS', 'NOT_APPLICABLE')) {
        throw 'upstream adapter validation produced an invalid result.'
    }
    if ([string]$status -ceq 'passed') {
        $surfaces = Get-AuthorityRequiredProperty -Object $Report -Name 'surfaces' -Context 'Upstream adapter report'
        $bundledSkills = Get-AuthorityRequiredProperty -Object $Report -Name 'bundledSkills' -Context 'Upstream adapter report'
        $candidateIdentity = Get-AuthorityRequiredProperty -Object $Report -Name 'candidateIdentity' -Context 'Upstream adapter report'
        $componentInventory = Get-AuthorityRequiredProperty -Object $Report -Name 'componentInventory' -Context 'Upstream adapter report'
        $componentInventorySha256 = Get-AuthorityRequiredProperty -Object $Report -Name 'componentInventorySha256' -Context 'Upstream adapter report'
        if ($surfaces -isnot [array] -or @($surfaces).Count -eq 0 -or
            $bundledSkills -isnot [array] -or
            $componentInventory -isnot [array] -or @($componentInventory).Count -eq 0) {
            throw 'A passed upstream adapter report must include surfaces, component inventory and any bundled Skill inventories.'
        }
        $candidateProperties = if ($null -eq $candidateIdentity -or $null -eq $candidateIdentity.PSObject) {
            @()
        }
        else {
            @($candidateIdentity.PSObject.Properties | ForEach-Object { [string]$_.Name })
        }
        if ($null -eq $candidateIdentity -or $candidateProperties.Count -ne 4 -or
            @('sourceRepository', 'sourceRevision', 'archiveSha256', 'packageSha256' | Where-Object { $candidateProperties -cnotcontains $_ }).Count -ne 0) {
            throw 'A passed upstream adapter report must include the exact immutable candidate identity fields.'
        }
        if ([string]$candidateIdentity.sourceRepository -notmatch '^https://[^/?#]+/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(?:\.git)?$' -or
            [string]$candidateIdentity.sourceRevision -cnotmatch '^[0-9a-f]{40}$') {
            throw 'A passed upstream adapter report contains a malformed immutable source identity.'
        }
        Assert-AuthoritySha256 -Value $candidateIdentity.archiveSha256 -Context 'Upstream adapter candidate archive SHA-256'
        Assert-AuthoritySha256 -Value $candidateIdentity.packageSha256 -Context 'Upstream adapter candidate package SHA-256'
        Assert-AuthoritySha256 -Value $componentInventorySha256 -Context 'Upstream adapter component inventory SHA-256'
        $observedComponentPaths = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
        $orderedComponentPaths = New-Object 'System.Collections.Generic.List[string]'
        foreach ($component in @($componentInventory)) {
            $componentProperties = if ($null -eq $component -or $null -eq $component.PSObject) {
                @()
            }
            else {
                @($component.PSObject.Properties | ForEach-Object { [string]$_.Name })
            }
            if ($null -eq $component -or $componentProperties.Count -ne 2 -or
                @('path', 'sha256' | Where-Object { $componentProperties -cnotcontains $_ }).Count -ne 0) {
                throw 'A passed upstream adapter report contains a malformed component inventory entry.'
            }
            if ($component.path -isnot [string] -or [string]::IsNullOrWhiteSpace([string]$component.path) -or
                -not $observedComponentPaths.Add([string]$component.path)) {
                throw 'A passed upstream adapter report contains a duplicate or malformed component path.'
            }
            Assert-AuthoritySha256 -Value $component.sha256 -Context "Upstream adapter component '$($component.path)'"
            [void]$orderedComponentPaths.Add([string]$component.path)
        }
        $sortedComponentPaths = @($orderedComponentPaths.ToArray())
        [System.Array]::Sort($sortedComponentPaths, [StringComparer]::Ordinal)
        for ($index = 0; $index -lt $sortedComponentPaths.Count; $index++) {
            if ([string]$sortedComponentPaths[$index] -cne [string]$orderedComponentPaths[$index]) {
                throw 'A passed upstream adapter report must emit component inventory in ordinal path order.'
            }
        }
        $computedComponentInventorySha256 = Get-AuthorityComponentInventorySha256 -Inventory $componentInventory
        if ([string]$componentInventorySha256 -cne $computedComponentInventorySha256 -or
            [string]$candidateIdentity.packageSha256 -cne $computedComponentInventorySha256) {
            throw 'A passed upstream adapter report has an unbound component/package identity.'
        }
        foreach ($bundledSkill in @($bundledSkills)) {
            $bundledPath = Get-AuthorityRequiredProperty -Object $bundledSkill -Name 'path' -Context 'Upstream adapter bundled Skill'
            $inventory = Get-AuthorityRequiredProperty -Object $bundledSkill -Name 'inventory' -Context 'Upstream adapter bundled Skill'
            if ($bundledPath -isnot [string] -or [string]::IsNullOrWhiteSpace($bundledPath)) {
                throw 'A passed upstream adapter report contains a malformed bundled Skill path.'
            }
            if ($inventory -isnot [array] -or @($inventory).Count -eq 0) {
                throw "Upstream adapter bundled Skill '$bundledPath' must contain a non-empty inventory."
            }
            Assert-AuthorityExactPathInventory -Value $inventory -Expected @($inventory) -Context "Upstream adapter bundled Skill '$bundledPath'" | Out-Null
        }
    }
    return $true
}

function Assert-AuthorityExactString {
    param(
        [Parameter(Mandatory = $true)] $Value,
        [Parameter(Mandatory = $true)][string] $Expected,
        [Parameter(Mandatory = $true)][string] $Context
    )

    if ($Value -isnot [string] -or [string]$Value -cne $Expected) {
        throw "$Context must be the exact string '$Expected'."
    }
}

function Assert-AuthorityNonNegativeInteger {
    param(
        [Parameter(Mandatory = $true)] $Value,
        [Parameter(Mandatory = $true)][string] $Context
    )

    if (($Value -isnot [int] -and $Value -isnot [long]) -or [int64]$Value -lt 0) {
        throw "$Context must be a non-negative integer."
    }
}

function Assert-AuthoritySha256 {
    param(
        [Parameter(Mandatory = $true)] $Value,
        [Parameter(Mandatory = $true)][string] $Context
    )

    if ($Value -isnot [string] -or [string]$Value -cnotmatch '^[0-9a-f]{64}$') {
        throw "$Context must be a lowercase SHA-256 value."
    }
}

function Assert-AuthorityFileIdentity {
    param(
        [Parameter(Mandatory = $true)] $PathValue,
        [Parameter(Mandatory = $true)] $Sha256Value,
        [Parameter(Mandatory = $true)][string] $Context
    )

    if ($PathValue -isnot [string] -or [string]::IsNullOrWhiteSpace([string]$PathValue)) {
        throw "$Context path is missing."
    }
    $path = [System.IO.Path]::GetFullPath([string]$PathValue)
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "$Context path is not an installed file: $path"
    }
    $item = Get-Item -Force -LiteralPath $path -ErrorAction Stop
    if ($item.PSIsContainer -or $item -isnot [System.IO.FileInfo] -or
        ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw "$Context path must be a regular non-reparse file: $path"
    }
    Assert-AuthoritySha256 -Value $Sha256Value -Context "$Context receipt hash"
    $actual = (Get-FileHash -Algorithm SHA256 -LiteralPath $path).Hash.ToLowerInvariant()
    if ($actual -cne [string]$Sha256Value) {
        throw "$Context changed after resolution. Expected '$Sha256Value', got '$actual'."
    }
    return $path
}

function Assert-AuthorityPathWithinRoot {
    param(
        [Parameter(Mandatory = $true)][string] $Path,
        [Parameter(Mandatory = $true)][string] $Root,
        [Parameter(Mandatory = $true)][string] $Context
    )

    $fullPath = [System.IO.Path]::GetFullPath($Path)
    $fullRoot = [System.IO.Path]::GetFullPath($Root).TrimEnd(
        [System.IO.Path]::DirectorySeparatorChar,
        [System.IO.Path]::AltDirectorySeparatorChar
    ) + [System.IO.Path]::DirectorySeparatorChar
    $comparison = if ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT) {
        [System.StringComparison]::OrdinalIgnoreCase
    }
    else {
        [System.StringComparison]::Ordinal
    }
    if (-not $fullPath.StartsWith($fullRoot, $comparison)) {
        throw "$Context escapes the authority run install root: $fullPath"
    }
}

function Get-AuthorityAsciiCaseFold {
    param([Parameter(Mandatory = $true)][string] $Value)

    $builder = New-Object Text.StringBuilder
    foreach ($character in $Value.ToCharArray()) {
        $code = [int][char]$character
        if ($code -ge 65 -and $code -le 90) { $code += 32 }
        [void]$builder.Append([char]$code)
    }
    return $builder.ToString()
}

function Get-AuthoritySymlinkTarget {
    param([Parameter(Mandatory = $true)] $Item)

    foreach ($propertyName in @('LinkTarget', 'Target')) {
        $property = $Item.PSObject.Properties[$propertyName]
        if ($null -ne $property -and $property.Value -is [string] -and
            -not [string]::IsNullOrWhiteSpace([string]$property.Value)) {
            return [string]$property.Value
        }
    }
    throw "Installed authority tool directory cannot read the symbolic-link target: $($Item.FullName)"
}

function Get-AuthoritySymlinkIdentitySha256 {
    param(
        [Parameter(Mandatory = $true)][string] $Target,
        [Parameter(Mandatory = $true)][string] $ResolvedRelativeTarget
    )

    $canonical = "symbolicLinkTarget=$Target`nresolvedTarget=$ResolvedRelativeTarget`n"
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        return ([System.BitConverter]::ToString(
            $sha.ComputeHash((New-Object System.Text.UTF8Encoding($false)).GetBytes($canonical))
        ) -replace '-', '').ToLowerInvariant()
    }
    finally { $sha.Dispose() }
}

function Get-AuthoritySafeUnixSymlinkEntry {
    param(
        [Parameter(Mandatory = $true)] $Item,
        [Parameter(Mandatory = $true)][string] $Root
    )

    # PowerShell on Unix can report a symlink as a non-container item. The
    # resolved target, not PSIsContainer on the link itself, is the
    # authoritative regular-file-or-directory check below.
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Unix) {
        throw "Installed authority tool directory contains an unsupported reparse point: $($Item.FullName)"
    }
    $target = Get-AuthoritySymlinkTarget -Item $Item
    if ($target -match '[\x00-\x1F\x7F]' -or $target.Contains('\') -or $target.Contains(':')) {
        throw "Installed authority tool directory contains an unsafe symbolic-link target: '$target'."
    }
    $rootFull = [System.IO.Path]::GetFullPath($Root).TrimEnd([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar)
    $parentFull = [System.IO.Path]::GetFullPath((Split-Path -Parent $Item.FullName))
    try {
        $targetFull = if ([System.IO.Path]::IsPathRooted($target)) {
            [System.IO.Path]::GetFullPath($target)
        }
        else {
            [System.IO.Path]::GetFullPath((Join-Path $parentFull $target))
        }
    }
    catch {
        throw "Installed authority tool directory contains an invalid symbolic-link target '$target': $($_.Exception.Message)"
    }
    Assert-AuthorityPathWithinRoot -Path $targetFull -Root $rootFull -Context 'Installed authority tool symbolic-link target'
    $targetItem = Get-Item -Force -LiteralPath $targetFull -ErrorAction Stop
    if ((-not $targetItem.PSIsContainer -and $targetItem -isnot [System.IO.FileInfo]) -or
        ($targetItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw "Installed authority tool symbolic-link target must be a non-reparse regular file or directory: '$target'."
    }
    $relativeTarget = $targetFull.Substring($rootFull.Length).TrimStart([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar)
    $relativeTarget = $relativeTarget.Replace([System.IO.Path]::DirectorySeparatorChar, '/').Replace([System.IO.Path]::AltDirectorySeparatorChar, '/')
    if ([string]::IsNullOrEmpty($relativeTarget) -or $relativeTarget.StartsWith('/') -or $relativeTarget.Contains('\') -or
        $relativeTarget.Contains(':') -or $relativeTarget -match '[\x00-\x1F\x7F]' -or
        @($relativeTarget.Split('/') | Where-Object { [string]::IsNullOrEmpty($_) -or $_ -ceq '.' -or $_ -ceq '..' }).Count -gt 0) {
        throw "Installed authority tool symbolic-link target has an unsafe relative path: '$relativeTarget'."
    }
    $relative = $Item.FullName.Substring($rootFull.Length).TrimStart([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar)
    $relative = $relative.Replace([System.IO.Path]::DirectorySeparatorChar, '/').Replace([System.IO.Path]::AltDirectorySeparatorChar, '/')
    if ([string]::IsNullOrEmpty($relative) -or $relative.StartsWith('/') -or $relative.Contains('\') -or
        $relative.Contains(':') -or $relative -match '[\x00-\x1F\x7F]' -or
        @($relative.Split('/') | Where-Object { [string]::IsNullOrEmpty($_) -or $_ -ceq '.' -or $_ -ceq '..' }).Count -gt 0) {
        throw "Installed authority tool directory contains an unsafe relative path: '$relative'."
    }
    return [pscustomobject][ordered]@{
        path = $relative
        sha256 = Get-AuthoritySymlinkIdentitySha256 -Target $target -ResolvedRelativeTarget $relativeTarget
    }
}

function Get-AuthorityDirectoryClosureSha256 {
    param([Parameter(Mandatory = $true)][string] $Path)

    $root = [System.IO.Path]::GetFullPath($Path).TrimEnd(
        [System.IO.Path]::DirectorySeparatorChar,
        [System.IO.Path]::AltDirectorySeparatorChar
    )
    $rootItem = Get-Item -Force -LiteralPath $root -ErrorAction Stop
    if (-not $rootItem.PSIsContainer -or
        ($rootItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw "Installed authority tool directory must be a regular non-reparse directory: $root"
    }
    $entries = New-Object 'System.Collections.Generic.List[object]'
    $ordinalPaths = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    $nfcPaths = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
    $asciiCasePaths = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
    foreach ($item in @(Get-ChildItem -LiteralPath $root -Recurse -Force -ErrorAction Stop)) {
        if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            # Unix tool/package layouts may expose in-root file or directory
            # symlinks; bind their target identities instead of dropping them.
            $symlinkEntry = Get-AuthoritySafeUnixSymlinkEntry -Item $item -Root $root
            $relativeSymlinkPath = [string]$symlinkEntry.path
            if (-not $ordinalPaths.Add($relativeSymlinkPath)) {
                throw "Installed authority tool directory contains a duplicate path: '$relativeSymlinkPath'."
            }
            $nfcSymlinkPath = $relativeSymlinkPath.Normalize([System.Text.NormalizationForm]::FormC)
            if ($nfcPaths.ContainsKey($nfcSymlinkPath) -and [string]$nfcPaths[$nfcSymlinkPath] -cne $relativeSymlinkPath) {
                throw "Installed authority tool directory contains Unicode-normalization-colliding paths: '$($nfcPaths[$nfcSymlinkPath])' and '$relativeSymlinkPath'."
            }
            $nfcPaths[$nfcSymlinkPath] = $relativeSymlinkPath
            $asciiCaseSymlinkPath = Get-AuthorityAsciiCaseFold -Value $nfcSymlinkPath
            if ($asciiCasePaths.ContainsKey($asciiCaseSymlinkPath) -and [string]$asciiCasePaths[$asciiCaseSymlinkPath] -cne $relativeSymlinkPath) {
                throw "Installed authority tool directory contains ASCII-case-colliding paths: '$($asciiCasePaths[$asciiCaseSymlinkPath])' and '$relativeSymlinkPath'."
            }
            $asciiCasePaths[$asciiCaseSymlinkPath] = $relativeSymlinkPath
            [void]$entries.Add($symlinkEntry)
            continue
        }
        if ($item.PSIsContainer) { continue }
        if ($item -isnot [System.IO.FileInfo]) {
            throw "Installed authority tool directory contains a non-regular filesystem entry: $($item.FullName)"
        }
        $relative = $item.FullName.Substring($root.Length).TrimStart(
            [System.IO.Path]::DirectorySeparatorChar,
            [System.IO.Path]::AltDirectorySeparatorChar
        ).Replace([System.IO.Path]::DirectorySeparatorChar, '/').Replace([System.IO.Path]::AltDirectorySeparatorChar, '/')
        if ([string]::IsNullOrEmpty($relative) -or $relative.StartsWith('/') -or $relative.Contains('\') -or
            $relative.Contains(':') -or $relative -match '[\x00-\x1F\x7F]' -or
            @($relative.Split('/') | Where-Object { [string]::IsNullOrEmpty($_) -or $_ -ceq '.' -or $_ -ceq '..' }).Count -gt 0) {
            throw "Installed authority tool directory contains an unsafe relative path: '$relative'."
        }
        if (-not $ordinalPaths.Add($relative)) {
            throw "Installed authority tool directory contains a duplicate path: '$relative'."
        }
        $nfc = $relative.Normalize([System.Text.NormalizationForm]::FormC)
        if ($nfcPaths.ContainsKey($nfc) -and [string]$nfcPaths[$nfc] -cne $relative) {
            throw "Installed authority tool directory contains Unicode-normalization-colliding paths: '$($nfcPaths[$nfc])' and '$relative'."
        }
        $nfcPaths[$nfc] = $relative
        $asciiCase = Get-AuthorityAsciiCaseFold -Value $nfc
        if ($asciiCasePaths.ContainsKey($asciiCase) -and [string]$asciiCasePaths[$asciiCase] -cne $relative) {
            throw "Installed authority tool directory contains ASCII-case-colliding paths: '$($asciiCasePaths[$asciiCase])' and '$relative'."
        }
        $asciiCasePaths[$asciiCase] = $relative
        [void]$entries.Add([pscustomobject][ordered]@{
                path = $relative
                sha256 = (Get-FileHash -Algorithm SHA256 -LiteralPath $item.FullName).Hash.ToLowerInvariant()
            })
    }
    if ($entries.Count -eq 0) { throw "Installed authority tool directory is empty: $root" }
    $ordered = New-Object 'System.Collections.Generic.List[object]'
    foreach ($entry in $entries) {
        $insertAt = 0
        while ($insertAt -lt $ordered.Count -and
            [string]::Compare([string]$ordered[$insertAt].path, [string]$entry.path, [StringComparison]::Ordinal) -lt 0) {
            $insertAt++
        }
        [void]$ordered.Insert($insertAt, $entry)
    }
    $canonical = ($ordered | ForEach-Object { "$($_.path)`t$($_.sha256)`n" }) -join ''
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        return ([System.BitConverter]::ToString(
            $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($canonical))
        ) -replace '-', '').ToLowerInvariant()
    }
    finally {
        $sha.Dispose()
    }
}

function Assert-AuthorityLauncherFileIdentity {
    param(
        [Parameter(Mandatory = $true)] $PathValue,
        [Parameter(Mandatory = $true)] $Sha256Value,
        [Parameter(Mandatory = $true)][string] $InstallRoot,
        [Parameter(Mandatory = $true)][bool] $AllowUnixSymlink,
        [Parameter(Mandatory = $true)][string] $Context
    )

    if ($PathValue -isnot [string] -or [string]::IsNullOrWhiteSpace([string]$PathValue)) {
        throw "$Context path is missing."
    }
    $path = [System.IO.Path]::GetFullPath([string]$PathValue)
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "$Context path is not an installed file: $path"
    }
    $item = Get-Item -Force -LiteralPath $path -ErrorAction Stop
    if ($item.PSIsContainer -or $item -isnot [System.IO.FileInfo]) {
        throw "$Context path must be a file: $path"
    }
    if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        if (-not $AllowUnixSymlink -or [Environment]::OSVersion.Platform -ne [PlatformID]::Unix) {
            throw "$Context path must be a regular non-reparse file: $path"
        }
        Assert-AuthorityPathWithinRoot -Path $path -Root $InstallRoot -Context "$Context symlink"
        [void](Get-AuthoritySafeUnixSymlinkEntry -Item $item -Root $InstallRoot)
    }
    Assert-AuthoritySha256 -Value $Sha256Value -Context "$Context receipt hash"
    $actual = (Get-FileHash -Algorithm SHA256 -LiteralPath $path).Hash.ToLowerInvariant()
    if ($actual -cne [string]$Sha256Value) {
        throw "$Context changed after resolution. Expected '$Sha256Value', got '$actual'."
    }
    return $path
}

function Read-AuthorityJson {
    param(
        [Parameter(Mandatory = $true)][string] $Path,
        [Parameter(Mandatory = $true)][string] $Context
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "$Context JSON file is missing: $Path"
    }
    try {
        return Get-Content -Raw -Encoding UTF8 -LiteralPath $Path | ConvertFrom-Json
    }
    catch {
        throw "$Context did not produce parseable JSON: $($_.Exception.Message)"
    }
}

function Assert-AuthorityValidationSecurityGate {
    param([Parameter(Mandatory = $true)] $Policy)
    [void](Get-AuthorityTestPaths -Root (Split-Path -Parent $PSScriptRoot) -Policy $Policy)

    Assert-AuthorityNonNegativeInteger `
        -Value (Get-AuthorityRequiredProperty -Object $Policy -Name 'schemaVersion' -Context 'Validation/security gate policy') `
        -Context 'Validation/security gate policy schemaVersion'
    if ([int64]$Policy.schemaVersion -ne 1) {
        throw 'Validation/security gate policy has an unsupported schemaVersion.'
    }
    Assert-AuthorityExactString `
        -Value (Get-AuthorityRequiredProperty -Object $Policy -Name 'policy' -Context 'Validation/security gate policy') `
        -Expected 'canonical-validation-security-gate-v1' `
        -Context 'Validation/security gate policy identity'

    $expectedStages = @(
        [ordered]@{ order=1; id='controlled-acquisition'; name='Controlled Acquisition'; condition='always'; evidence=@('candidateIdentity', 'authoritySnapshot', 'sourcePin') },
        [ordered]@{ order=2; id='integrity-verification'; name='Integrity Verification'; condition='always'; evidence=@('archiveSha256', 'contentSha256', 'provenance') },
        [ordered]@{ order=3; id='package-validation'; name='Package Validation'; condition='always'; evidence=@('packageInventory', 'packageSchema', 'packageValidatorResult', 'adapterResult', 'skillToolsResult') },
        [ordered]@{ order=4; id='skillspector-static'; name='SkillSpector Static'; condition='always'; evidence=@('scannerIdentity', 'analyzerCompleteness', 'staticReport') },
        [ordered]@{ order=5; id='repository-tests'; name='Repository Tests'; condition='always'; evidence=@('testInventory', 'testResult', 'domainAdapterResult') },
        [ordered]@{ order=6; id='conditional-semantic-scan'; name='Conditional Semantic Scan'; condition='when-triggered'; evidence=@('triggerDecision', 'semanticReport', 'semanticCompleteness') },
        [ordered]@{ order=7; id='ai-review'; name='AI Review'; condition='always'; evidence=@('reviewFindings', 'findingDisposition', 'reviewedCandidate') },
        [ordered]@{ order=8; id='human-approval'; name='Human Approval'; condition='always'; evidence=@('approver', 'approvalTimestamp', 'approvedCandidate') },
        [ordered]@{ order=9; id='publish-or-install'; name='Publish / Install'; condition='approved-release-or-authorized-install'; evidence=@('releaseIdentity', 'publishOrInstallResult', 'authorization', 'attestation') },
        [ordered]@{ order=10; id='post-install-verification'; name='Post-install Verification'; condition='after-install'; evidence=@('installedInventory', 'installedManifest', 'postInstallIntegrity', 'attestation') }
    )
    $stages = Get-AuthorityRequiredProperty -Object $Policy -Name 'stages' -Context 'Validation/security gate policy'
    if ($stages -isnot [array] -or @($stages).Count -ne $expectedStages.Count) {
        throw 'Validation/security gate policy must contain exactly ten ordered stages.'
    }
    for ($index = 0; $index -lt $expectedStages.Count; $index++) {
        $stage = $stages[$index]
        $expected = $expectedStages[$index]
        Assert-AuthorityNonNegativeInteger -Value (Get-AuthorityRequiredProperty -Object $stage -Name 'order' -Context "Validation/security gate stage $($index + 1)") -Context "Validation/security gate stage $($index + 1) order"
        if ([int64]$stage.order -ne [int64]$expected.order) {
            throw "Validation/security gate stage $($index + 1) has a non-canonical order."
        }
        foreach ($name in @('id', 'name', 'condition')) {
            Assert-AuthorityExactString `
                -Value (Get-AuthorityRequiredProperty -Object $stage -Name $name -Context "Validation/security gate stage $($index + 1)") `
                -Expected ([string]$expected[$name]) `
                -Context "Validation/security gate stage $($index + 1) $name"
        }
        Assert-AuthorityExactString `
            -Value (Get-AuthorityRequiredProperty -Object $stage -Name 'failureAction' -Context "Validation/security gate stage $($index + 1)") `
            -Expected 'BLOCK' `
            -Context "Validation/security gate stage $($index + 1) failure action"
        $evidence = Get-AuthorityRequiredProperty -Object $stage -Name 'evidence' -Context "Validation/security gate stage $($index + 1)"
        $expectedEvidence = @($expected.evidence)
        if ($evidence -isnot [array] -or @($evidence).Count -ne $expectedEvidence.Count) {
            throw "Validation/security gate stage $($index + 1) must declare the exact canonical evidence set."
        }
        for ($evidenceIndex = 0; $evidenceIndex -lt $expectedEvidence.Count; $evidenceIndex++) {
            Assert-AuthorityExactString `
                -Value $evidence[$evidenceIndex] `
                -Expected ([string]$expectedEvidence[$evidenceIndex]) `
                -Context "Validation/security gate stage $($index + 1) evidence $($evidenceIndex + 1)"
        }
        if ([string]$stage.id -ceq 'skillspector-static') {
            $exception = Get-AuthorityRequiredProperty -Object $stage -Name 'platformUnavailableException' -Context 'Validation/security gate SkillSpector platform exception'
            Assert-AuthorityJsonPropertySet -Object $exception -Expected @(
                'status', 'eligiblePlatforms', 'windowsRequired', 'requiredEvidence', 'acceptedFailureKinds',
                'rejectedFailureKinds', 'scannerPassed', 'coverageComplete', 'releaseEligible', 'nativeProbeContract'
            ) -Context 'Validation/security gate SkillSpector platform exception'
            Assert-AuthorityExactString -Value $exception.nativeProbeContract -Expected 'runner-native-skillspector-probe-v1' -Context 'SkillSpector native probe contract'
            Assert-AuthorityExactString -Value $exception.status -Expected 'platform-unavailable' -Context 'SkillSpector platform exception status'
            Assert-AuthorityExactStringSequence -Value $exception.eligiblePlatforms -Expected @('linux', 'macos') -Context 'SkillSpector platform exception eligible platforms'
            Assert-AuthorityExactBoolean -Value $exception.windowsRequired -Expected $true -Context 'SkillSpector Windows requirement'
            Assert-AuthorityExactStringSequence -Value $exception.requiredEvidence -Expected @(
                'platform', 'runtimeIdentity', 'toolIdentity', 'attemptedCommand', 'rawResult', 'failureKind', 'incompatibilityReason', 'nativeProbe'
            ) -Context 'SkillSpector platform exception required evidence'
            Assert-AuthorityExactStringSequence -Value $exception.acceptedFailureKinds -Expected @(
                'runtime-unsupported', 'tool-platform-unsupported', 'executable-format-unsupported'
            ) -Context 'SkillSpector platform exception accepted failure kinds'
            Assert-AuthorityExactStringSequence -Value $exception.rejectedFailureKinds -Expected @(
                'scan-failure', 'missing-configuration', 'timeout', 'findings', 'missing-package', 'download-failure', 'cancelled', 'output-truncated', 'output-quota', 'cleanup-uncertain', 'unclassified-exit'
            ) -Context 'SkillSpector platform exception rejected failure kinds'
            Assert-AuthorityExactBoolean -Value $exception.scannerPassed -Expected $false -Context 'SkillSpector platform exception scanner result'
            Assert-AuthorityExactBoolean -Value $exception.coverageComplete -Expected $false -Context 'SkillSpector platform exception coverage result'
            Assert-AuthorityExactBoolean -Value $exception.releaseEligible -Expected $false -Context 'SkillSpector platform exception release eligibility'
        }
        elseif ($stage.PSObject.Properties.Name -contains 'platformUnavailableException') {
            throw "Validation/security gate stage '$($stage.id)' must not declare the SkillSpector platform exception."
        }
    }

    $security = Get-AuthorityRequiredProperty -Object $Policy -Name 'security' -Context 'Validation/security gate policy'
    foreach ($name in @('scannerFailure', 'analyzerIncomplete', 'unparsableResult', 'unknownSeverity')) {
        Assert-AuthorityExactString `
            -Value (Get-AuthorityRequiredProperty -Object $security -Name $name -Context 'Validation/security gate security policy') `
            -Expected 'BLOCK' `
            -Context "Validation/security gate security policy $name"
    }
    $severity = Get-AuthorityRequiredProperty -Object $security -Name 'severity' -Context 'Validation/security gate security policy'
    $expectedSeverity = [ordered]@{
        critical = 'BLOCK'
        high = 'BLOCK'
        medium = 'HUMAN_REVIEW_REQUIRED'
        low = 'RECORD_AND_TRACK'
        informational = 'RECORD_AND_TRACK'
    }
    if ($severity -isnot [array] -or @($severity).Count -ne $expectedSeverity.Count) {
        throw 'Validation/security gate severity mapping is incomplete.'
    }
    foreach ($entry in @($severity)) {
        $level = Get-AuthorityRequiredProperty -Object $entry -Name 'level' -Context 'Validation/security gate severity mapping'
        $action = Get-AuthorityRequiredProperty -Object $entry -Name 'action' -Context 'Validation/security gate severity mapping'
        if ($level -isnot [string] -or -not $expectedSeverity.Contains([string]$level)) {
            throw "Validation/security gate contains unknown severity '$level'."
        }
        Assert-AuthorityExactString -Value $action -Expected ([string]$expectedSeverity[[string]$level]) -Context "Validation/security gate severity '$level'"
    }
    $aiReplacement = Get-AuthorityRequiredProperty -Object $security -Name 'aiReviewCannotReplaceHumanApproval' -Context 'Validation/security gate security policy'
    if ($aiReplacement -isnot [bool] -or -not [bool]$aiReplacement) {
        throw 'AI Review must not replace Human Approval in the validation/security gate policy.'
    }
    $semantics = Get-AuthorityRequiredProperty -Object $security -Name 'samePassBlockSemantics' -Context 'Validation/security gate security policy'
    if ($semantics -isnot [array] -or @($semantics).Count -ne 3) {
        throw 'Validation/security gate must bind local, pre-push, and CI pass/block semantics.'
    }
    $expectedSemantics = @('local', 'pre-push', 'ci')
    for ($index = 0; $index -lt $expectedSemantics.Count; $index++) {
        Assert-AuthorityExactString -Value $semantics[$index] -Expected $expectedSemantics[$index] -Context "Validation/security gate pass/block semantics $($index + 1)"
    }

    $childEnvironment = Get-AuthorityRequiredProperty -Object $security -Name 'childProcessEnvironment' -Context 'Validation/security gate child environment policy'
    Assert-AuthorityJsonPropertySet -Object $childEnvironment -Expected @('inheritance', 'allowed', 'forbidden') -Context 'Validation/security gate child environment policy'
    Assert-AuthorityExactString -Value $childEnvironment.inheritance -Expected 'clear-before-launch' -Context 'Validation/security gate child environment inheritance'
    Assert-AuthorityExactStringSequence -Value $childEnvironment.allowed -Expected @('approved-os-runtime', 'STANDARD_VALIDATION_*') -Context 'Validation/security gate child environment allowlist'
    Assert-AuthorityExactString -Value $childEnvironment.forbidden -Expected 'arbitrary-inherited-secrets' -Context 'Validation/security gate child environment forbidden surface'

    $outputReservation = Get-AuthorityRequiredProperty -Object $security -Name 'outputReservation' -Context 'Validation/security gate output reservation policy'
    Assert-AuthorityJsonPropertySet -Object $outputReservation -Expected @('requiredBeforeChildProcess', 'ownership', 'substitutionAction') -Context 'Validation/security gate output reservation policy'
    Assert-AuthorityExactBoolean -Value $outputReservation.requiredBeforeChildProcess -Expected $true -Context 'Validation/security gate output reservation requirement'
    Assert-AuthorityExactString -Value $outputReservation.ownership -Expected 'supervisor-exclusive-handle' -Context 'Validation/security gate output reservation ownership'
    Assert-AuthorityExactString -Value $outputReservation.substitutionAction -Expected 'BLOCK' -Context 'Validation/security gate output reservation substitution action'

    $semanticTrigger = Get-AuthorityRequiredProperty -Object $security -Name 'semanticTrigger' -Context 'Validation/security gate semantic trigger policy'
    Assert-AuthorityJsonPropertySet -Object $semanticTrigger -Expected @('analyzerProperty', 'effectiveDecision', 'recorded') -Context 'Validation/security gate semantic trigger policy'
    Assert-AuthorityExactString -Value $semanticTrigger.analyzerProperty -Expected 'semanticRequired' -Context 'Validation/security gate analyzer semantic trigger property'
    Assert-AuthorityExactString -Value $semanticTrigger.effectiveDecision -Expected 'callerRequested-OR-analyzerRequired' -Context 'Validation/security gate effective semantic trigger'
    Assert-AuthorityExactBoolean -Value $semanticTrigger.recorded -Expected $true -Context 'Validation/security gate semantic trigger recording'

    $semanticEvidence = Get-AuthorityRequiredProperty -Object $security -Name 'semanticEvidence' -Context 'Validation/security gate semantic evidence policy'
    Assert-AuthorityJsonPropertySet -Object $semanticEvidence -Expected @('authentication', 'requiredFields', 'success') -Context 'Validation/security gate semantic evidence policy'
    Assert-AuthorityExactString -Value $semanticEvidence.authentication -Expected 'trusted-supervisor-signed-semantic-v1' -Context 'Validation/security gate semantic evidence authentication'
    Assert-AuthorityExactStringSequence -Value $semanticEvidence.requiredFields -Expected @(
        'provider', 'purpose', 'scope', 'consentGranted', 'analyzerIdentity', 'analyzerCompleteness', 'findings', 'findingsSha256'
    ) -Context 'Validation/security gate semantic evidence required fields'
    Assert-AuthorityExactStringSequence -Value $semanticEvidence.success -Expected @(
        'status=passed', 'decision=PASS', 'consentGranted=true', 'analyzerCompleteness=complete', 'findings=array', 'findingsSha256=verified'
    ) -Context 'Validation/security gate semantic evidence success conditions'

    $semanticPreflight = Get-AuthorityRequiredProperty -Object $security -Name 'semanticPreflight' -Context 'Validation/security gate semantic preflight policy'
    Assert-AuthorityJsonPropertySet -Object $semanticPreflight -Expected @(
        'artifactType', 'authentication', 'sourceBinding', 'providerInventoryBinding', 'workBinding', 'jsonPropertyBinding', 'requiredFields', 'fixedState', 'nonAuthority'
    ) -Context 'Validation/security gate semantic preflight policy'
    Assert-AuthorityExactString -Value $semanticPreflight.artifactType -Expected 'semantic-scan-preflight-v1' -Context 'Validation/security gate semantic preflight artifact type'
    Assert-AuthorityExactString -Value $semanticPreflight.authentication -Expected 'unsigned-provider-output' -Context 'Validation/security gate semantic preflight authentication'
    Assert-AuthorityExactString -Value $semanticPreflight.sourceBinding -Expected 'llm-input-equals-strict-utf8-decoding-of-verified-source-bytes' -Context 'Validation/security gate semantic preflight source binding'
    Assert-AuthorityExactString -Value $semanticPreflight.providerInventoryBinding -Expected 'full-byte-manifest-plus-authenticated-provider-text-subset-with-strict-utf8-v1-digest' -Context 'Validation/security gate semantic preflight provider-text inventory binding'
    Assert-AuthorityExactString -Value $semanticPreflight.workBinding -Expected 'one-successful-provider-call-per-planned-work-item-with-matching-analyzer-path-and-interval' -Context 'Validation/security gate semantic preflight work binding'
    Assert-AuthorityExactString -Value $semanticPreflight.jsonPropertyBinding -Expected 'reject-decoded-duplicate-properties-with-ordinal-ignore-case-semantics-before-deserialization' -Context 'Validation/security gate semantic preflight JSON property binding'
    Assert-AuthorityExactStringSequence -Value $semanticPreflight.requiredFields -Expected @(
        'candidateId', 'inputInventorySha256', 'providerTextInventorySha256', 'scanOutputSha256', 'provider', 'purpose', 'scope', 'activeSkills',
        'analyzerIdentity', 'analyzerCompleteness', 'analyzerInventoryVerified', 'findings', 'findingsSha256',
        'severityGate', 'consentStatus', 'signed', 'releaseEligible'
    ) -Context 'Validation/security gate semantic preflight required fields'
    Assert-AuthorityExactStringSequence -Value $semanticPreflight.fixedState -Expected @(
        'analyzerInventoryVerified=false', 'consentStatus=pending', 'signed=false', 'releaseEligible=false'
    ) -Context 'Validation/security gate semantic preflight fixed state'
    Assert-AuthorityExactStringSequence -Value $semanticPreflight.nonAuthority -Expected @(
        'cannot-satisfy-semantic-evidence', 'cannot-authorize-release'
    ) -Context 'Validation/security gate semantic preflight authority boundary'

    $aiReview = Get-AuthorityRequiredProperty -Object $security -Name 'aiReview' -Context 'Validation/security gate AI review policy'
    Assert-AuthorityJsonPropertySet -Object $aiReview -Expected @('status', 'decision', 'candidateBinding', 'arrayFields', 'equalCounts', 'severityPolicy', 'authentication', 'digestFields', 'attestation') -Context 'Validation/security gate AI review policy'
    Assert-AuthorityExactString -Value $aiReview.status -Expected 'passed' -Context 'Validation/security gate AI review status'
    Assert-AuthorityExactString -Value $aiReview.decision -Expected 'PASS' -Context 'Validation/security gate AI review decision'
    Assert-AuthorityExactString -Value $aiReview.candidateBinding -Expected 'reviewedCandidate' -Context 'Validation/security gate AI review candidate binding'
    Assert-AuthorityExactStringSequence -Value $aiReview.arrayFields -Expected @('reviewFindings', 'findingDisposition') -Context 'Validation/security gate AI review arrays'
    Assert-AuthorityExactBoolean -Value $aiReview.equalCounts -Expected $true -Context 'Validation/security gate AI review count binding'
    Assert-AuthorityExactString -Value $aiReview.severityPolicy -Expected 'central' -Context 'Validation/security gate AI review severity policy'
    Assert-AuthorityExactString -Value $aiReview.authentication -Expected 'trusted-supervisor-signed-ai-review-v1' -Context 'Validation/security gate AI review authentication'
    Assert-AuthorityExactStringSequence -Value $aiReview.digestFields -Expected @('reviewFindingsSha256', 'findingDispositionSha256') -Context 'Validation/security gate AI review digests'
    Assert-AuthorityExactString -Value $aiReview.attestation -Expected 'trusted-supervisor-ai-review-v1' -Context 'Validation/security gate AI review attestation'

    $trustAnchors = Get-AuthorityRequiredProperty -Object $security -Name 'trustAnchors' -Context 'Validation/security gate trust-anchor policy'
    Assert-AuthorityJsonPropertySet -Object $trustAnchors -Expected @(
        'root', 'supervisorPublicKey', 'humanApprovalPublicKey', 'pinnedHashes',
        'status', 'supervisorStatus', 'humanApprovalStatus', 'revokedOn',
        'revocationReason', 'completeLifecycle'
    ) -Context 'Validation/security gate trust-anchor policy'
    Assert-AuthorityExactString -Value $trustAnchors.root -Expected 'docs/standards/trust-anchors' -Context 'Validation/security gate trust-anchor root'
    Assert-AuthorityExactString -Value $trustAnchors.supervisorPublicKey -Expected 'trusted-supervisor-public-key.xml' -Context 'Validation/security gate supervisor trust anchor'
    Assert-AuthorityExactString -Value $trustAnchors.humanApprovalPublicKey -Expected 'human-approval-public-key.xml' -Context 'Validation/security gate human-approval trust anchor'
    Assert-AuthorityExactBoolean -Value $trustAnchors.pinnedHashes -Expected $true -Context 'Validation/security gate pinned trust-anchor hashes'
    Assert-AuthorityExactString -Value $trustAnchors.status -Expected 'no-active-trust-anchor' -Context 'Validation/security gate trust-anchor availability'
    Assert-AuthorityExactString -Value $trustAnchors.supervisorStatus -Expected 'revoked' -Context 'Validation/security gate supervisor trust-anchor status'
    Assert-AuthorityExactString -Value $trustAnchors.humanApprovalStatus -Expected 'revoked' -Context 'Validation/security gate human-approval trust-anchor status'
    Assert-AuthorityExactString -Value $trustAnchors.revokedOn -Expected '2026-11-20' -Context 'Validation/security gate trust-anchor revocation date'
    Assert-AuthorityExactString -Value $trustAnchors.revocationReason -Expected 'private-key-custody-unknown' -Context 'Validation/security gate trust-anchor revocation reason'
    Assert-AuthorityExactString -Value $trustAnchors.completeLifecycle -Expected 'BLOCKED-pending-new-trust-anchor' -Context 'Validation/security gate CompleteLifecycle status'

    Assert-AuthorityEntryPointPolicy -Contract (Get-AuthorityRequiredProperty `
        -Object $Policy `
        -Name 'entryPointContract' `
        -Context 'Validation/security gate policy')

    return ,$Policy
}

function Assert-AuthorityExactBoolean {
    param(
        [Parameter(Mandatory = $true)] $Value,
        [Parameter(Mandatory = $true)][bool] $Expected,
        [Parameter(Mandatory = $true)][string] $Context
    )

    if ($Value -isnot [bool] -or [bool]$Value -ne $Expected) {
        throw "$Context must be '$Expected'."
    }
}

function Assert-AuthorityJsonPropertySet {
    param(
        [Parameter(Mandatory = $true)] $Object,
        [Parameter(Mandatory = $true)][string[]] $Expected,
        [Parameter(Mandatory = $true)][string] $Context
    )

    if ($null -eq $Object -or $Object -is [array] -or $Object -is [string]) {
        throw "$Context must be a JSON object."
    }
    if ($Object -is [System.Collections.IDictionary]) {
        $actual = @($Object.Keys | ForEach-Object { [string]$_ })
    }
    elseif ($null -eq $Object.PSObject) {
        throw "$Context must be a JSON object."
    }
    else {
        $actual = @($Object.PSObject.Properties | ForEach-Object { [string]$_.Name })
    }
    $missing = @($Expected | Where-Object { $actual -cnotcontains $_ })
    $unexpected = @($actual | Where-Object { $Expected -cnotcontains $_ })
    if ($missing.Count -gt 0 -or $unexpected.Count -gt 0 -or $actual.Count -ne $Expected.Count) {
        throw "$Context has an invalid property set. Missing='$($missing -join ',')' Unexpected='$($unexpected -join ',')'."
    }
}

function Assert-AuthorityExactStringSequence {
    param(
        [Parameter(Mandatory = $true)] $Value,
        [Parameter(Mandatory = $true)][string[]] $Expected,
        [Parameter(Mandatory = $true)][string] $Context
    )

    if ($Value -isnot [array] -or @($Value).Count -ne $Expected.Count) {
        throw "$Context must contain the exact ordered sequence."
    }
    for ($index = 0; $index -lt $Expected.Count; $index++) {
        if ($Value[$index] -isnot [string] -or [string]$Value[$index] -cne $Expected[$index]) {
            throw "$Context must contain the exact ordered sequence."
        }
    }
}

function Assert-AuthorityEntryPointPolicy {
    param([Parameter(Mandatory = $true)] $Contract)

    Assert-AuthorityJsonPropertySet -Object $Contract -Expected @(
        'canonicalExecution', 'releaseAffectingSurfaces', 'publicCommandDocumentation', 'componentScripts',
        'compatibilityLane', 'triggerAdapters', 'authorityWorkflowRoles'
    ) -Context 'Validation/security gate entry-point contract'

    $canonicalExecution = Get-AuthorityRequiredProperty `
        -Object $Contract `
        -Name 'canonicalExecution' `
        -Context 'Validation/security gate entry-point contract'
    Assert-AuthorityJsonPropertySet -Object $canonicalExecution -Expected @(
        'maxPerEventCandidate', 'route', 'sameCandidateBinding', 'samePassBlockSemantics'
    ) -Context 'Entry-point canonical execution policy'
    Assert-AuthorityNonNegativeInteger `
        -Value (Get-AuthorityRequiredProperty -Object $canonicalExecution -Name 'maxPerEventCandidate' -Context 'Entry-point canonical execution policy') `
        -Context 'Entry-point canonical execution maxPerEventCandidate'
    if ([int64]$canonicalExecution.maxPerEventCandidate -ne 1) {
        throw 'Entry-point contract must allow at most one canonical execution per event/candidate.'
    }
    Assert-AuthorityExactString `
        -Value $canonicalExecution.route `
        -Expected 'canonical-validator' `
        -Context 'Entry-point canonical execution route'
    Assert-AuthorityExactBoolean `
        -Value $canonicalExecution.sameCandidateBinding `
        -Expected $true `
        -Context 'Entry-point canonical execution candidate binding'
    Assert-AuthorityExactBoolean `
        -Value $canonicalExecution.samePassBlockSemantics `
        -Expected $true `
        -Context 'Entry-point canonical execution pass/block semantics'

    $surfaces = Get-AuthorityRequiredProperty `
        -Object $Contract `
        -Name 'releaseAffectingSurfaces' `
        -Context 'Validation/security gate entry-point contract'
    Assert-AuthorityJsonPropertySet -Object $surfaces -Expected @(
        'workflowGlob', 'hookRoots', 'publicCommandFiles', 'mustRouteTo', 'alternateGateAction',
        'requiresFailurePropagation', 'forbiddenFailureSuppression'
    ) -Context 'Entry-point release-affecting surface policy'
    Assert-AuthorityExactString -Value $surfaces.workflowGlob -Expected '.github/workflows/*.{yml,yaml}' -Context 'Entry-point workflow inventory'
    Assert-AuthorityExactStringSequence -Value $surfaces.hookRoots -Expected @('.git/hooks', '.githooks') -Context 'Entry-point hook inventory'
    Assert-AuthorityExactStringSequence -Value $surfaces.publicCommandFiles -Expected @(
        'README.md', 'RELEASING.md', 'RELEASE.md', 'docs/RELEASE.md', 'docs/RELEASING.md'
    ) -Context 'Entry-point public command inventory'
    Assert-AuthorityExactString -Value $surfaces.mustRouteTo -Expected 'canonical-validator' -Context 'Entry-point release routing'
    Assert-AuthorityExactString -Value $surfaces.alternateGateAction -Expected 'BLOCK' -Context 'Entry-point alternate gate action'
    Assert-AuthorityExactBoolean -Value $surfaces.requiresFailurePropagation -Expected $true -Context 'Entry-point failure propagation'
    Assert-AuthorityExactStringSequence -Value $surfaces.forbiddenFailureSuppression -Expected @(
        '|| true', '|| :', 'continue-on-error: true', 'if: always()'
    ) -Context 'Entry-point failure suppression inventory'

    $publicCommandDocumentation = Get-AuthorityRequiredProperty `
        -Object $Contract `
        -Name 'publicCommandDocumentation' `
        -Context 'Validation/security gate entry-point contract'
    Assert-AuthorityJsonPropertySet -Object $publicCommandDocumentation -Expected @(
        'mode', 'commandScope', 'unrelatedCanonicalAuthorizesRelease', 'setupAndDiagnosticsAreReleaseGates'
    ) -Context 'Entry-point public command documentation policy'
    Assert-AuthorityExactString -Value $publicCommandDocumentation.mode -Expected 'consistency-only' -Context 'Entry-point public command documentation mode'
    Assert-AuthorityExactString -Value $publicCommandDocumentation.commandScope -Expected 'local-markdown-command-section' -Context 'Entry-point public command documentation scope'
    Assert-AuthorityExactBoolean -Value $publicCommandDocumentation.unrelatedCanonicalAuthorizesRelease -Expected $false -Context 'Entry-point unrelated canonical documentation authority'
    Assert-AuthorityExactBoolean -Value $publicCommandDocumentation.setupAndDiagnosticsAreReleaseGates -Expected $false -Context 'Entry-point setup and diagnostics release authority'

    $componentScripts = Get-AuthorityRequiredProperty `
        -Object $Contract `
        -Name 'componentScripts' `
        -Context 'Validation/security gate entry-point contract'
    Assert-AuthorityJsonPropertySet -Object $componentScripts -Expected @('mayExist', 'mayBeTopLevelReleaseGate') -Context 'Entry-point component script policy'
    Assert-AuthorityExactBoolean -Value $componentScripts.mayExist -Expected $true -Context 'Entry-point component script availability'
    Assert-AuthorityExactBoolean -Value $componentScripts.mayBeTopLevelReleaseGate -Expected $false -Context 'Entry-point component script release authority'

    $compatibility = Get-AuthorityRequiredProperty `
        -Object $Contract `
        -Name 'compatibilityLane' `
        -Context 'Validation/security gate entry-point contract'
    Assert-AuthorityJsonPropertySet -Object $compatibility -Expected @(
        'allowed', 'requiresCanonicalDependency', 'requiresRestrictedPurpose',
        'mayMirrorCanonicalResult', 'mayRunIndependentPassBlockPolicy', 'mayBeCanonicalReleaseGate'
    ) -Context 'Entry-point compatibility lane policy'
    Assert-AuthorityExactBoolean -Value $compatibility.allowed -Expected $true -Context 'Entry-point compatibility lane availability'
    Assert-AuthorityExactBoolean -Value $compatibility.requiresCanonicalDependency -Expected $true -Context 'Entry-point compatibility canonical dependency'
    Assert-AuthorityExactBoolean -Value $compatibility.requiresRestrictedPurpose -Expected $true -Context 'Entry-point compatibility restricted purpose'
    Assert-AuthorityExactBoolean -Value $compatibility.mayMirrorCanonicalResult -Expected $true -Context 'Entry-point compatibility result mirroring'
    Assert-AuthorityExactBoolean -Value $compatibility.mayRunIndependentPassBlockPolicy -Expected $false -Context 'Entry-point compatibility independent policy'
    Assert-AuthorityExactBoolean -Value $compatibility.mayBeCanonicalReleaseGate -Expected $false -Context 'Entry-point compatibility release authority'

    $triggerAdapters = Get-AuthorityRequiredProperty `
        -Object $Contract `
        -Name 'triggerAdapters' `
        -Context 'Validation/security gate entry-point contract'
    Assert-AuthorityJsonPropertySet -Object $triggerAdapters -Expected @(
        'allowedEvents', 'mustShareCanonicalValidator', 'mustShareCandidateBinding', 'duplicateEventCandidateExecution',
        'candidateKey', 'overlappingFilterAction'
    ) -Context 'Entry-point trigger adapter policy'
    Assert-AuthorityExactStringSequence -Value $triggerAdapters.allowedEvents -Expected @('pull_request', 'push', 'workflow_dispatch') -Context 'Entry-point trigger adapter events'
    Assert-AuthorityExactBoolean -Value $triggerAdapters.mustShareCanonicalValidator -Expected $true -Context 'Entry-point trigger adapter validator binding'
    Assert-AuthorityExactBoolean -Value $triggerAdapters.mustShareCandidateBinding -Expected $true -Context 'Entry-point trigger adapter candidate binding'
    Assert-AuthorityExactBoolean -Value $triggerAdapters.duplicateEventCandidateExecution -Expected $false -Context 'Entry-point duplicate event execution'
    Assert-AuthorityExactString -Value $triggerAdapters.candidateKey -Expected 'event-only' -Context 'Entry-point trigger adapter candidate key'
    Assert-AuthorityExactString -Value $triggerAdapters.overlappingFilterAction -Expected 'BLOCK' -Context 'Entry-point overlapping trigger filter action'

    $roles = Get-AuthorityRequiredProperty `
        -Object $Contract `
        -Name 'authorityWorkflowRoles' `
        -Context 'Validation/security gate entry-point contract'
    if ($roles -isnot [array] -or @($roles).Count -ne 4) {
        throw 'Entry-point authority workflow role inventory must contain exactly four roles.'
    }
    $expectedRoles = @(
        @{ path = '.github/workflows/standards-conformance.yml'; role = 'canonical-authority-regression' },
        @{ path = '.github/workflows/pr8-powershell-validation.yml'; role = 'windows-core-authority' },
        @{ path = '.github/workflows/syp86-production-lock.yml'; role = 'production-lock-contract' },
        @{ path = '.github/workflows/syp101-production-smoke.yml'; role = 'windows-install-smoke' }
    )
    for ($index = 0; $index -lt $expectedRoles.Count; $index++) {
        $role = $roles[$index]
        Assert-AuthorityJsonPropertySet -Object $role -Expected @('path', 'role', 'consumerAlternateGate') -Context "Entry-point authority workflow role $($index + 1)"
        Assert-AuthorityExactString -Value $role.path -Expected $expectedRoles[$index].path -Context "Entry-point authority workflow role $($index + 1) path"
        Assert-AuthorityExactString -Value $role.role -Expected $expectedRoles[$index].role -Context "Entry-point authority workflow role $($index + 1) name"
        Assert-AuthorityExactBoolean -Value $role.consumerAlternateGate -Expected $false -Context "Entry-point authority workflow role $($index + 1) consumer alternate gate"
    }
}

function Remove-AuthorityConsumerShellComments {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string] $Line)

    if ($Line -match '^\s*(?:#|REM(?:\s|$)|::)') { return '' }
    $singleQuote = [char]39
    $doubleQuote = [char]34
    $hash = [char]35
    $inSingleQuote = $false
    $inDoubleQuote = $false
    for ($index = 0; $index -lt $Line.Length; $index++) {
        $character = $Line[$index]
        if ($character -eq $singleQuote -and -not $inDoubleQuote) {
            $inSingleQuote = -not $inSingleQuote
            continue
        }
        if ($character -eq $doubleQuote -and -not $inSingleQuote) {
            $inDoubleQuote = -not $inDoubleQuote
            continue
        }
        if ($character -eq $hash -and -not $inSingleQuote -and -not $inDoubleQuote -and
            ($index -eq 0 -or [char]::IsWhiteSpace($Line[$index - 1]))) {
            return $Line.Substring(0, $index)
        }
    }
    return $Line
}

function Test-AuthorityConsumerWorkflowStepRunnable {
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][AllowEmptyString()][string[]] $Lines,
        [Parameter(Mandatory = $true)][int] $StepStartIndex,
        [Parameter(Mandatory = $true)][int] $StepEndIndex,
        [Parameter(Mandatory = $true)][int] $StepIndent
    )

    $conditions = New-Object 'System.Collections.Generic.List[string]'
    $stepLine = [string]$Lines[$StepStartIndex]
    $inlineIf = [regex]::Match($stepLine, '^\s*-\s*(?:"if"|''if''|if)\s*:\s*(?<value>.*)$')
    if ($inlineIf.Success) { [void]$conditions.Add([string]$inlineIf.Groups['value'].Value) }
    for ($index = $StepStartIndex + 1; $index -le $StepEndIndex; $index++) {
        $line = [string]$Lines[$index]
        if ($line -match '^\s*$' -or $line -match '^\s*#') { continue }
        $indent = ([regex]::Match($line, '^[ \t]*')).Value.Length
        if ($indent -ne ($StepIndent + 2)) { continue }
        $ifMatch = [regex]::Match($line, '^[ \t]*(?:"if"|''if''|if)\s*:\s*(?<value>.*)$')
        if ($ifMatch.Success) { [void]$conditions.Add([string]$ifMatch.Groups['value'].Value) }
    }
    if ($conditions.Count -eq 0) { return $true }
    if ($conditions.Count -ne 1) { return $false }

    $condition = (Remove-AuthorityConsumerShellComments -Line $conditions[0]).Trim()
    if ([string]::IsNullOrWhiteSpace($condition) -or $condition -match '^[|>][+-]?\s*$') { return $false }
    if ($condition -match '^\$\{\{(?<expression>.*)\}\}$') {
        $condition = $Matches.expression.Trim()
    }
    # Filter only conditions that are provably disabled. Runtime-dependent
    # expressions remain in the executable inventory: a conditional release
    # surface must not disappear merely because its event/ref is evaluated by
    # GitHub Actions at run time. An unknown condition is conservatively
    # treated as potentially runnable; a canonical step explicitly disabled
    # with false (or another constant-false scalar) is not counted.
    if ($condition -match '^(?i:false|0|null|''|"")$') { return $false }
    return $true
}

function Get-AuthorityConsumerExecutableText {
    param([Parameter(Mandatory = $true)][string] $Text)

    $normalized = $Text.Replace("`r`n", "`n").Replace("`r", "`n")
    $lines = $normalized.Split("`n")
    $fragments = New-Object 'System.Collections.Generic.List[string]'
    for ($index = 0; $index -lt $lines.Count; $index++) {
        $line = [string]$lines[$index]
        if ($line -notmatch '^\s*(?:-\s+)?(?:"run"|''run''|run|"uses"|''uses''|uses)\s*:\s*(?<value>.*)$') { continue }
        $keyIndent = ([regex]::Match($line, '^\s*')).Value.Length
        $valueRaw = [string]$Matches.value
        $stepStartIndex = -1
        $stepIndent = -1
        for ($backward = $index; $backward -ge 0; $backward--) {
            $candidateLine = [string]$lines[$backward]
            if ($candidateLine -match '^\s*$' -or $candidateLine -match '^\s*#') { continue }
            $candidateMatch = [regex]::Match($candidateLine, '^(?<indent>[ \t]*)-\s*(?<rest>.*)$')
            if ($candidateMatch.Success -and $candidateMatch.Groups['indent'].Value.Length -le $keyIndent) {
                $stepStartIndex = $backward
                $stepIndent = $candidateMatch.Groups['indent'].Value.Length
                break
            }
            $candidateIndent = ([regex]::Match($candidateLine, '^[ \t]*')).Value.Length
            if ($candidateIndent -lt $keyIndent) { break }
        }
        $stepEndIndex = $lines.Count - 1
        if ($stepStartIndex -ge 0) {
            for ($forward = $stepStartIndex + 1; $forward -lt $lines.Count; $forward++) {
                $candidateLine = [string]$lines[$forward]
                if ($candidateLine -match '^\s*$' -or $candidateLine -match '^\s*#') { continue }
                $candidateMatch = [regex]::Match($candidateLine, '^(?<indent>[ \t]*)-\s*(?<rest>.*)$')
                if (($candidateMatch.Success -and $candidateMatch.Groups['indent'].Value.Length -eq $stepIndent) -or
                    (-not $candidateMatch.Success -and ([regex]::Match($candidateLine, '^[ \t]*')).Value.Length -lt $stepIndent)) {
                    $stepEndIndex = $forward - 1
                    break
                }
            }
            if (-not (Test-AuthorityConsumerWorkflowStepRunnable `
                        -Lines $lines `
                        -StepStartIndex $stepStartIndex `
                        -StepEndIndex $stepEndIndex `
                        -StepIndent $stepIndent)) {
                if ((Remove-AuthorityConsumerShellComments -Line $valueRaw).Trim() -match '^[|>][+-]?\s*$') {
                    $index = $stepEndIndex
                }
                continue
            }
        }
        $value = (Remove-AuthorityConsumerShellComments -Line $valueRaw).Trim()
        if ($value -match '^[|>][+-]?\s*$') {
            $blockLines = New-Object 'System.Collections.Generic.List[string]'
            $nestedIndex = $index + 1
            while ($nestedIndex -lt $lines.Count) {
                $nestedLine = [string]$lines[$nestedIndex]
                if ($nestedLine -match '^\s*$') {
                    [void]$blockLines.Add('')
                    $nestedIndex++
                    continue
                }
                $nestedIndent = ([regex]::Match($nestedLine, '^\s*')).Value.Length
                if ($nestedIndent -le $keyIndent) { break }
                [void]$blockLines.Add((Remove-AuthorityConsumerShellComments -Line $nestedLine))
                $nestedIndex++
            }
            [void]$fragments.Add([string]::Join("`n", $blockLines.ToArray()))
            $index = $nestedIndex - 1
            continue
        }
        [void]$fragments.Add($value)
    }
    return [string]::Join("`n", $fragments.ToArray())
}

function Get-AuthorityConsumerWorkflowExecutableSteps {
    param([Parameter(Mandatory = $true)][string] $Text)

    $normalized = $Text.Replace("`r`n", "`n").Replace("`r", "`n")
    $lines = $normalized.Split("`n")
    $steps = New-Object 'System.Collections.Generic.List[object]'
    for ($index = 0; $index -lt $lines.Count; $index++) {
        $stepMatch = [regex]::Match([string]$lines[$index], '^(?<indent>[ \t]*)-\s*(?<rest>.*)$')
        if (-not $stepMatch.Success) { continue }
        $stepIndent = $stepMatch.Groups['indent'].Value.Length
        $stepEndIndex = $lines.Count - 1
        for ($forward = $index + 1; $forward -lt $lines.Count; $forward++) {
            $candidateLine = [string]$lines[$forward]
            if ($candidateLine -match '^\s*$' -or $candidateLine -match '^\s*#') { continue }
            $candidateMatch = [regex]::Match($candidateLine, '^(?<indent>[ \t]*)-\s*(?<rest>.*)$')
            $candidateIndent = ([regex]::Match($candidateLine, '^[ \t]*')).Value.Length
            if (($candidateMatch.Success -and $candidateIndent -eq $stepIndent) -or
                (-not $candidateMatch.Success -and $candidateIndent -lt $stepIndent)) {
                $stepEndIndex = $forward - 1
                break
            }
        }

        $hasExecutableField = $false
        for ($fieldIndex = $index; $fieldIndex -le $stepEndIndex; $fieldIndex++) {
            $fieldLine = [string]$lines[$fieldIndex]
            if ($fieldLine -match '^\s*(?:-\s+)?(?:"run"|''run''|run|"uses"|''uses''|uses)\s*:') {
                $hasExecutableField = $true
                break
            }
        }
        if (-not $hasExecutableField) {
            $index = $stepEndIndex
            continue
        }

        $stepLines = New-Object 'System.Collections.Generic.List[string]'
        for ($stepLineIndex = $index; $stepLineIndex -le $stepEndIndex; $stepLineIndex++) {
            [void]$stepLines.Add([string]$lines[$stepLineIndex])
        }
        $stepText = [string]::Join("`n", $stepLines.ToArray())
        $executableText = Get-AuthorityConsumerExecutableText -Text $stepText
        if (-not [string]::IsNullOrWhiteSpace($executableText)) {
            [void]$steps.Add([pscustomobject][ordered]@{
                    text = $stepText
                    executableText = $executableText
                })
        }
        $index = $stepEndIndex
    }
    return $steps.ToArray()
}

function Get-AuthorityConsumerScriptText {
    param([Parameter(Mandatory = $true)][string] $Text)

    $normalized = $Text.Replace("`r`n", "`n").Replace("`r", "`n")
    $lines = $normalized.Split("`n")
    $cleanLines = New-Object 'System.Collections.Generic.List[string]'
    foreach ($line in $lines) {
        [void]$cleanLines.Add((Remove-AuthorityConsumerShellComments -Line ([string]$line)))
    }
    return [string]::Join("`n", $cleanLines.ToArray())
}

function Get-AuthorityConsumerWorkflowCandidateKey {
    param(
        [Parameter(Mandatory = $true)][string] $TriggerName,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][AllowEmptyString()][string[]] $Lines
    )

    # Trigger path/branch filters are not a proof of disjoint candidates: one
    # change can match two normalized filter expressions. Use the event as the
    # conservative candidate key so overlapping adapters fail closed instead
    # of being treated as separate canonical executions.
    return $TriggerName
}

function Get-AuthorityConsumerWorkflowEvents {
    param([Parameter(Mandatory = $true)][string] $Text)

    $normalized = $Text.Replace("`r`n", "`n").Replace("`r", "`n")
    $lines = $normalized.Split("`n")
    $candidates = New-Object 'System.Collections.Generic.List[object]'
    $onFound = $false
    for ($index = 0; $index -lt $lines.Count; $index++) {
        $line = [string]$lines[$index]
        if ($line -notmatch '^\s*(?:"on"|''on''|on)\s*:\s*(?<value>.*)$') { continue }
        $onFound = $true
        $inlineValue = (Remove-AuthorityConsumerShellComments -Line ([string]$Matches.value)).Trim()
        if (-not [string]::IsNullOrWhiteSpace($inlineValue) -and $inlineValue -notmatch '^\{?\s*\}?$') {
            $recognized = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
            foreach ($match in [regex]::Matches($inlineValue, '(?<![A-Za-z0-9_-])(pull_request|push|workflow_dispatch)(?![A-Za-z0-9_-])')) {
                $triggerName = [string]$match.Groups[1].Value
                if ($recognized.Add($triggerName)) {
                    [void]$candidates.Add([pscustomobject]@{
                            Event = $triggerName
                            CandidateKey = Get-AuthorityConsumerWorkflowCandidateKey -TriggerName $triggerName -Lines @($inlineValue)
                        })
                }
            }
            if ($candidates.Count -eq 0) {
                [void]$candidates.Add([pscustomobject]@{ Event = '__unsupported__'; CandidateKey = '__unsupported__' })
            }
            break
        }

        $onIndent = ([regex]::Match($line, '^\s*')).Value.Length
        $eventIndent = $null
        $currentEvent = $null
        $currentLines = New-Object 'System.Collections.Generic.List[string]'
        for ($nestedIndex = $index + 1; $nestedIndex -lt $lines.Count; $nestedIndex++) {
            $nestedLine = [string]$lines[$nestedIndex]
            if ($nestedLine -match '^\s*(?:#.*)?$') {
                if ($null -ne $currentEvent) { [void]$currentLines.Add($nestedLine) }
                continue
            }
            $nestedIndent = ([regex]::Match($nestedLine, '^\s*')).Value.Length
            if ($nestedIndent -le $onIndent) { break }
            if ($nestedLine -match '^(?<indent>\s*)(?<event>[A-Za-z_][A-Za-z0-9_-]*)\s*:\s*(?<value>.*)$') {
                if ($null -eq $eventIndent) { $eventIndent = $nestedIndent }
                if ($nestedIndent -eq $eventIndent) {
                    if ($null -ne $currentEvent) {
                        [void]$candidates.Add([pscustomobject]@{
                                Event = $currentEvent
                                CandidateKey = Get-AuthorityConsumerWorkflowCandidateKey -TriggerName $currentEvent -Lines $currentLines.ToArray()
                            })
                    }
                    $currentEvent = [string]$Matches.event
                    $currentLines = New-Object 'System.Collections.Generic.List[string]'
                    [void]$currentLines.Add([string]$Matches.value)
                    continue
                }
            }
            if ($null -ne $currentEvent) { [void]$currentLines.Add($nestedLine) }
        }
        if ($null -ne $currentEvent) {
            [void]$candidates.Add([pscustomobject]@{
                    Event = $currentEvent
                    CandidateKey = Get-AuthorityConsumerWorkflowCandidateKey -TriggerName $currentEvent -Lines $currentLines.ToArray()
                })
        }
        break
    }

    if (-not $onFound -or $candidates.Count -eq 0) {
        return ,([pscustomobject]@{ Event = '__unsupported__'; CandidateKey = '__unsupported__' })
    }
    return $candidates.ToArray()
}

function Get-AuthorityConsumerBaseOwnedMaterializerTemplate {
    # The recognized construction reads regular files from one event-bound
    # Git commit. Compare complete syntax tokens, never a marker or variable
    # name alone; comments/formatting do not create executable provenance.
    return @'
$ErrorActionPreference = 'Stop'
          $trustedCommit = [string]$env:TRUSTED_SUPERVISOR_COMMIT
          if ($trustedCommit -notmatch '^[0-9a-f]{40}$') {
            throw 'The protected supervisor commit must be one lowercase full Git SHA.'
          }
          $trustedRoot = Join-Path $env:RUNNER_TEMP 'standard-v1-trusted-supervisor'
          if (Test-Path -LiteralPath $trustedRoot) {
            throw "The protected supervisor root already exists: $trustedRoot"
          }
          $trustedScriptsRoot = Join-Path $trustedRoot 'scripts'
          [void](New-Item -ItemType Directory -Path $trustedScriptsRoot -Force)
          $gitCommand = Get-Command git -CommandType Application -ErrorAction Stop | Select-Object -First 1
          $gitPath = [IO.Path]::GetFullPath([string]$gitCommand.Path)
          if ($env:GITHUB_EVENT_NAME -eq 'workflow_dispatch') {
            $defaultBranch = [string]$env:TRUSTED_DEFAULT_BRANCH
            if ($defaultBranch -notmatch '^[A-Za-z0-9._/-]+$' -or
                $defaultBranch -cmatch '(^|/)\.{1,2}(/|$)') {
              throw 'The trusted default branch name is invalid.'
            }
            $defaultRef = "refs/remotes/origin/$defaultBranch"
            $resolvedDefaultCommit = ((& $gitPath rev-parse --verify "$defaultRef^{commit}" 2>$null) | Select-Object -First 1).Trim()
            if ($LASTEXITCODE -ne 0 -or $resolvedDefaultCommit -notmatch '^[0-9a-f]{40}$') {
              throw 'The default branch trusted supervisor commit could not be resolved.'
            }
            $trustedCommit = $resolvedDefaultCommit
          }
          $files = @(
            [pscustomobject]@{ RelativePath = 'scripts/Validate.ps1' },
            [pscustomobject]@{ RelativePath = 'scripts/Test-Repository.ps1' }
          )
          foreach ($file in $files) {
            $revision = "${trustedCommit}:$($file.RelativePath)"
            $actualBlob = ((& $gitPath rev-parse $revision 2>$null) | Select-Object -First 1).Trim()
            if ($LASTEXITCODE -ne 0 -or $actualBlob -notmatch '^[0-9a-f]{40}$') {
              throw "The protected supervisor file '$($file.RelativePath)' is missing from the event-bound supervisor commit."
            }
            $destination = Join-Path $trustedRoot $file.RelativePath
            $process = [Diagnostics.Process]::new()
            $process.StartInfo.FileName = $gitPath
            $process.StartInfo.UseShellExecute = $false
            $process.StartInfo.RedirectStandardOutput = $true
            $process.StartInfo.RedirectStandardError = $true
            [void]$process.StartInfo.ArgumentList.Add('cat-file')
            [void]$process.StartInfo.ArgumentList.Add('blob')
            [void]$process.StartInfo.ArgumentList.Add($revision)
            if (-not $process.Start()) { throw "Could not start Git to materialize '$($file.RelativePath)'." }
            $stream = [IO.File]::Open($destination, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::Read)
            try { $process.StandardOutput.BaseStream.CopyTo($stream) }
            finally { $stream.Dispose() }
            $stderr = $process.StandardError.ReadToEnd()
            $process.WaitForExit()
            if ($process.ExitCode -ne 0) {
              throw "Git could not materialize the protected supervisor '$($file.RelativePath)': $stderr"
            }
            $item = Get-Item -LiteralPath $destination -Force
            if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
              throw "Protected supervisor file '$($file.RelativePath)' is a reparse point."
            }
          }
          $rootItem = Get-Item -LiteralPath $trustedRoot -Force
          if (-not $rootItem.PSIsContainer -or ($rootItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw 'Protected supervisor root must be a regular non-reparse directory.'
          }
          "TRUSTED_SUPERVISOR_ROOT=$trustedRoot" | Out-File -FilePath $env:GITHUB_ENV -Encoding utf8 -Append
          "TRUSTED_SUPERVISOR_SHA=$trustedCommit" | Out-File -FilePath $env:GITHUB_ENV -Encoding utf8 -Append
'@
}

function Get-AuthorityConsumerBaseOwnedInvocationTemplate {
    # Recognize the complete reviewed argument/source flow. A setter,
    # reflection call, changed candidate root or hidden local dispatch makes
    # this an unknown construction rather than a verified dynamic invocation.
    return @'
$ErrorActionPreference = 'Stop'
          $validatorCgroup = [string]$env:CODEX_PESTER_VALIDATOR_CGROUP
          if ($validatorCgroup -notmatch '^/sys/fs/cgroup/codex-validation-[0-9]+-[0-9]+/delegated/trusted-validator$') {
            throw 'The trusted canonical validator cgroup path is missing or invalid.'
          }
          $validatorPid = [string]$PID
          $validatorPid | & sudo -n tee -- (Join-Path $validatorCgroup 'cgroup.procs') | Out-Null
          if ($LASTEXITCODE -ne 0) { throw 'Could not place the trusted canonical validator inside its delegated cgroup.' }
          $relativeValidatorCgroup = $validatorCgroup.Substring('/sys/fs/cgroup'.Length)
          $currentCgroup = [IO.File]::ReadAllText("/proc/$PID/cgroup").Trim()
          if ($currentCgroup -notmatch ("0::" + [regex]::Escape($relativeValidatorCgroup) + '$')) {
            throw 'The trusted canonical validator did not enter its delegated cgroup.'
          }
          $repositoryRoot = [IO.Path]::GetFullPath((Get-Location).Path)
          $gitCommand = Get-Command git -CommandType Application -ErrorAction Stop | Select-Object -First 1
          $gitPath = [IO.Path]::GetFullPath([string]$gitCommand.Path)
          $gitArguments = @('-c', "safe.directory=$repositoryRoot", '-c', "core.worktree=$repositoryRoot")
          $trustedTestCommit = [string]$env:TRUSTED_SUPERVISOR_SHA
          if ($trustedTestCommit -cnotmatch '^[0-9a-f]{40}$') {
            throw 'The resolved trusted supervisor SHA is missing or invalid.'
          }
          if ($env:GITHUB_EVENT_NAME -eq 'workflow_dispatch' -and
              -not [string]::IsNullOrWhiteSpace($env:PULL_REQUEST_BASE_SHA) -and
              $env:PULL_REQUEST_BASE_SHA -cne $trustedTestCommit) {
            throw 'The manual base must match the resolved trusted supervisor SHA.'
          }
          $baseCandidate = if ($env:GITHUB_EVENT_NAME -in @('pull_request_target', 'workflow_dispatch')) {
            $env:PULL_REQUEST_BASE_SHA
          }
          elseif ($env:GITHUB_EVENT_NAME -eq 'push' -and
              -not [string]::IsNullOrWhiteSpace($env:PUSH_BEFORE_SHA) -and
              $env:PUSH_BEFORE_SHA -notmatch '^0+$') {
            $env:PUSH_BEFORE_SHA
          }
          else {
            ''
          }
          $candidateHead = ((& $gitPath @gitArguments -C $repositoryRoot rev-parse HEAD 2>$null) | Select-Object -First 1).Trim()
          $baseCommit = ''
          if ($baseCandidate -match '^[0-9a-f]{40}$' -and $candidateHead -match '^[0-9a-f]{40}$') {
            & $gitPath @gitArguments -C $repositoryRoot merge-base --is-ancestor $baseCandidate $candidateHead 2>$null
            $ancestryExitCode = $LASTEXITCODE
            if ($ancestryExitCode -eq 0 -and $baseCandidate -cne $candidateHead) {
              $baseCommit = $baseCandidate
            }
            else {
              Write-Warning "The event base '$baseCandidate' is not a distinct ancestor of '$candidateHead'; running the validator without a comparison base."
            }
          }
          elseif (-not [string]::IsNullOrWhiteSpace($baseCandidate)) {
            Write-Warning 'The event base is not one full commit SHA; running the validator without a comparison base.'
          }
          $outputPath = Join-Path $env:RUNNER_TEMP 'darktide-translate-conformance-report.json'
          $trustedValidator = Join-Path $env:TRUSTED_SUPERVISOR_ROOT 'scripts/Validate.ps1'
          $validatorArguments = @{
            RepositoryRoot = [IO.Path]::GetFullPath((Get-Location).Path)
            ArtifactsRoot = $env:RUNNER_TEMP
            BaseCommit = $baseCommit
            TrustedTestCommit = $trustedTestCommit
            ExpectedGoRuntimeVersion = $env:STANDARD_GO_RUNTIME_VERSION
            AcquisitionTimeoutSeconds = 900
            OutputPath = $outputPath
          }
          $isBootstrapTransition =
            (Test-Path -LiteralPath (Join-Path (Get-Location).Path 'catalog/skills-catalog.json') -PathType Leaf) -and
            (-not (Test-Path -LiteralPath (Join-Path (Get-Location).Path 'catalog/source.json') -PathType Leaf)) -and
            (-not (Test-Path -LiteralPath (Join-Path (Get-Location).Path 'config/standard-v1.json') -PathType Leaf))
          if ($isBootstrapTransition) {


            $validatorArguments['BootstrapTransition'] = $true
          }
          & $trustedValidator @validatorArguments
'@
}

function Get-AuthorityConsumerPowerShellSyntaxIdentity {
    param([Parameter(Mandatory = $true)][string] $Text)
    $tokens = $null
    $errors = $null
    [void][Management.Automation.Language.Parser]::ParseInput($Text, [ref]$tokens, [ref]$errors)
    if (@($errors).Count -gt 0) { return $null }
    return (@($tokens | Where-Object { $_.Kind -notin @('Comment', 'NewLine', 'EndOfInput', 'LineContinuation') } | ForEach-Object {
        ([string]$_.Kind) + ':' + $_.Text
    }) -join "`n")
}

function Test-AuthorityConsumerDisjointEnvironmentExporter {
    param([Parameter(Mandatory = $true)] $Step)

    # Match the complete reviewed producer, including its value construction.
    # A familiar output line alone cannot prove that its inputs are disjoint.
    $goExporter = @'
$ErrorActionPreference = 'Stop'
$versionOutput = @(& go version)
if ($LASTEXITCODE -ne 0 -or $versionOutput.Count -ne 1 -or
    [string]$versionOutput[0] -notmatch '^go version go(?<version>[0-9]+\.[0-9]+\.[0-9]+) [^\s]+/[^\s]+$') {
  throw "setup-go did not provide one stable Go runtime version. Evidence='$($versionOutput -join ' | ')'"
}
"STANDARD_GO_RUNTIME_VERSION=$($Matches.version)" | Out-File -FilePath $env:GITHUB_ENV -Encoding utf8 -Append
'@
    $cgroupExporter = @'
set -euo pipefail
cgroup_parent="/sys/fs/cgroup/codex-validation-${GITHUB_RUN_ID}-${GITHUB_RUN_ATTEMPT}"
if [[ ! "$cgroup_parent" =~ ^/sys/fs/cgroup/codex-validation-[0-9]+-[0-9]+$ ]]; then
  echo 'The protected Pester cgroup path did not match the expected run-bound format.' >&2
  exit 1
fi
controllers_path='/sys/fs/cgroup/cgroup.controllers'
if [[ ! -r "$controllers_path" ]]; then
  echo 'The runner does not expose a readable cgroup v2 controller list.' >&2
  exit 1
fi
controllers="$(< "$controllers_path")"
if [[ ! " $controllers " =~ [[:space:]]memory[[:space:]] ]]; then
  echo 'The runner cgroup v2 hierarchy does not expose the memory controller.' >&2
  exit 1
fi
if [[ ! " $controllers " =~ [[:space:]]cpu[[:space:]] ]]; then
  echo 'The runner cgroup v2 hierarchy does not expose the CPU controller.' >&2
  exit 1
fi
root_subtree_control='/sys/fs/cgroup/cgroup.subtree_control'
if [[ ! -e "$root_subtree_control" ]]; then
  echo 'The runner cgroup v2 hierarchy does not expose a root subtree control file.' >&2
  exit 1
fi
root_controllers_to_enable='+cpu +memory'
if [[ " $controllers " =~ [[:space:]]pids[[:space:]] ]]; then
  root_controllers_to_enable+=' +pids'
fi
printf '%s\n' "$root_controllers_to_enable" | sudo -n tee "$root_subtree_control" >/dev/null
if [[ -e "$cgroup_parent" ]]; then
  echo "The delegated cgroup path already exists: $cgroup_parent" >&2
  exit 1
fi
cgroup_delegated="$cgroup_parent/delegated"
cgroup_supervisor="$cgroup_delegated/trusted-validator"
cleanup_on_error() {
  sudo -n rmdir -- "$cgroup_supervisor" 2>/dev/null || true
  sudo -n rmdir -- "$cgroup_delegated" 2>/dev/null || true
  sudo -n rmdir -- "$cgroup_parent" 2>/dev/null || true
}
trap cleanup_on_error ERR
sudo -n install -d -m 0755 -o root -g root -- "$cgroup_parent"
if [[ "$(sudo -n stat -c '%u:%g:%a' "$cgroup_parent")" != '0:0:755' ]]; then
  echo 'The outer protected Pester cgroup boundary is not root-owned.' >&2
  exit 1
fi
printf '%s\n' '2147483648' | sudo -n tee "$cgroup_parent/memory.max" >/dev/null
if [[ "$(< "$cgroup_parent/memory.max")" != '2147483648' ]]; then
  echo 'The outer protected Pester cgroup did not retain its aggregate memory limit.' >&2
  exit 1
fi
if [[ -e "$cgroup_parent/pids.max" ]]; then
  printf '%s\n' '256' | sudo -n tee "$cgroup_parent/pids.max" >/dev/null
  if [[ "$(< "$cgroup_parent/pids.max")" != '256' ]]; then
    echo 'The outer protected Pester cgroup did not retain its aggregate PID limit.' >&2
    exit 1
  fi
fi
controllers_to_enable='+cpu +memory'
if [[ " $controllers " =~ [[:space:]]pids[[:space:]] ]]; then
  controllers_to_enable+=' +pids'
fi
printf '%s\n' "$controllers_to_enable" | sudo -n tee "$cgroup_parent/cgroup.subtree_control" >/dev/null
sudo -n mkdir -- "$cgroup_delegated"
printf '%s\n' "$controllers_to_enable" | sudo -n tee "$cgroup_delegated/cgroup.subtree_control" >/dev/null
for delegation_file in \
  "$cgroup_delegated/cgroup.procs" \
  "$cgroup_delegated/cgroup.threads" \
  "$cgroup_delegated/cgroup.subtree_control"; do
  sudo -n chown "$(id -u):$(id -g)" -- "$delegation_file"
done
sudo -n chown "$(id -u):$(id -g)" -- "$cgroup_delegated"
sudo -n chmod 0755 -- "$cgroup_delegated"
delegated_controls="$(< "$cgroup_delegated/cgroup.subtree_control")"
if [[ ! " $delegated_controls " =~ [[:space:]]memory[[:space:]] || ! " $delegated_controls " =~ [[:space:]]cpu[[:space:]] ]]; then
  echo 'The delegated cgroup root did not enable the memory and CPU controllers.' >&2
  exit 1
fi
if [[ -w "$cgroup_parent/cgroup.procs" || ! -w "$cgroup_delegated" ]]; then
  echo 'The delegated cgroup root is not writable by the validation runner.' >&2
  exit 1
fi
mkdir -- "$cgroup_supervisor"
if [[ ! -w "$cgroup_supervisor" ]]; then
  echo 'The trusted validator cgroup is not writable by the validation runner.' >&2
  exit 1
fi
printf 'CODEX_PESTER_CGROUP_ROOT=%s\nCODEX_PESTER_VALIDATOR_CGROUP=%s\n' \
  "$cgroup_delegated" "$cgroup_supervisor" >> "$GITHUB_ENV"
trap - ERR
'@
    if ([string]$Step.text -match '(?m)^[ \t]*shell:[ \t]*pwsh[ \t]*$') {
        return (Get-AuthorityConsumerPowerShellSyntaxIdentity -Text ([string]$Step.executableText)) -ceq
            (Get-AuthorityConsumerPowerShellSyntaxIdentity -Text $goExporter)
    }
    if ([string]$Step.text -match '(?m)^[ \t]*shell:[ \t]*bash[ \t]*$') {
        $actualLines = @(([string]$Step.executableText).Replace("`r", '').Split("`n") | ForEach-Object { $_.Trim() } | Where-Object { $_.Length -gt 0 })
        $expectedLines = @($cgroupExporter.Replace("`r", '').Split("`n") | ForEach-Object { $_.Trim() } | Where-Object { $_.Length -gt 0 })
        return ($actualLines -join "`n") -ceq ($expectedLines -join "`n")
    }
    return $false
}

function Test-AuthorityConsumerBoundStepMetadata {
    param([Parameter(Mandatory = $true)] $Step, [string] $Shell, [hashtable] $Environment = @{})

    $header = ([regex]::Split([string]$Step.text, '(?m)^[ \t]*(?:-[ \t]+)?(?:run|uses):'))[0]
    if ($header -match '(?m)^[ \t]*(?:-[ \t]+)?(?:if|"if"|''if''):' ) { return $false }
    if (-not [string]::IsNullOrWhiteSpace($Shell) -and
        $header -notmatch ('(?m)^[ \t]*shell:[ \t]*' + [regex]::Escape($Shell) + '[ \t]*$')) { return $false }
    $envHeaders = @([regex]::Matches($header, '(?m)^(?<indent>[ \t]*)(?:env|"env"|''env''):[ \t]*$'))
    if ($Environment.Count -eq 0) { return $envHeaders.Count -eq 0 -and $header -notmatch '(?m)^[ \t]*(?:env|"env"|''env''):' }
    if ($envHeaders.Count -ne 1) { return $false }
    $entry = $envHeaders[0]
    $seen = @{}
    foreach ($line in $header.Substring($entry.Index + $entry.Length).Replace("`r", '').Split("`n")) {
        if ($line -match '^\s*$' -or $line -match '^\s*#') { continue }
        if (([regex]::Match($line, '^[ \t]*')).Length -le $entry.Groups['indent'].Length) { break }
        $value = [regex]::Match($line, '^[ \t]*(?<key>[A-Za-z_][A-Za-z0-9_]*):[ \t]*(?<value>[^\r\n]*)$')
        if (-not $value.Success) { return $false }
        $key = $value.Groups['key'].Value
        if ($seen.ContainsKey($key) -or @($Environment.Keys) -cnotcontains $key -or
            $value.Groups['value'].Value.Trim() -cne [string]$Environment[$key]) { return $false }
        $seen[$key] = $true
    }
    return $seen.Count -eq $Environment.Count
}

function Test-AuthorityConsumerBaseOwnedCheckoutStep {
    param([Parameter(Mandatory = $true)] $Step)

    $expected = @'
- name: Checkout immutable candidate
uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7
with:
ref: ${{ github.event_name == 'pull_request_target' && github.event.pull_request.head.sha || github.sha }}
fetch-depth: 0
persist-credentials: false
'@
    $actual = @(([string]$Step.text).Replace("`r", '').Split("`n") | ForEach-Object { $_.Trim() } | Where-Object { $_.Length -gt 0 -and $_ -notmatch '^#' }) -join "`n"
    return $actual -ceq $expected.Replace("`r", '')
}

function Test-AuthorityConsumerBaseOwnedIntermediateStep {
    param([Parameter(Mandatory = $true)] $Step)

    if (-not (Test-AuthorityConsumerBoundStepMetadata -Step $Step)) { return $false }
    if (Test-AuthorityConsumerDisjointEnvironmentExporter -Step $Step) { return $true }
    # The reviewed sequence has one pinned setup action and one fixed namespace
    # probe. Any other intervening executable could rewrite supervisor files.
    $setup = @'
- name: Set up approved Go runtime
uses: actions/setup-go@b7ad1dad31e06c5925ef5d2fc7ad053ef454303e # v7.0.0
with:
go-version: 'stable'
check-latest: true
cache: false
'@
    $namespace = @'
- name: Enable unprivileged Linux user namespaces
shell: bash
run: |
set -euo pipefail
sudo -n sysctl -w kernel.unprivileged_userns_clone=1
if sudo -n sysctl -a 2>/dev/null | grep -q '^kernel.apparmor_restrict_unprivileged_userns'; then
sudo -n sysctl -w kernel.apparmor_restrict_unprivileged_userns=0
fi
if ! unshare --user --map-root-user --pid --fork --kill-child=SIGKILL -- true; then
echo 'The hosted Linux runner could not establish the required unprivileged user/PID namespace.' >&2
exit 1
fi
'@
    $actual = @(([string]$Step.text).Replace("`r", '').Split("`n") | ForEach-Object { $_.Trim() } | Where-Object { $_.Length -gt 0 -and $_ -notmatch '^#' }) -join "`n"
    return $actual -ceq $setup.Replace("`r", '') -or $actual -ceq $namespace.Replace("`r", '')
}

function Get-AuthorityConsumerVerifiedDynamicCanonicalCount {
    param(
        [Parameter(Mandatory = $true)][string] $Text,
        [Parameter(Mandatory = $true)][string] $CanonicalRelativePath
    )
    if ($CanonicalRelativePath -cne 'scripts/Validate.ps1') { return 0 }
    $workflowHeader = ([regex]::Split($Text, '(?m)^jobs\s*:'))[0]
    if ($workflowHeader -match '(?m)^[ \t]*(?:env|defaults|"env"|''env''|"defaults"|''defaults''):') { return 0 }
    $expected = Get-AuthorityConsumerPowerShellSyntaxIdentity -Text (Get-AuthorityConsumerBaseOwnedMaterializerTemplate)
    $expectedInvocation = Get-AuthorityConsumerPowerShellSyntaxIdentity -Text (Get-AuthorityConsumerBaseOwnedInvocationTemplate)
    $count = 0
    foreach ($job in @(Get-AuthorityConsumerWorkflowJobs -Text $Text)) {
        $jobHeader = ([regex]::Split([string]$job.text, '(?m)^\s+steps\s*:'))[0]
        if ($jobHeader -match '(?m)^[ \t]*(?:env|defaults|container|services|if|"env"|''env''|"defaults"|''defaults''|"container"|''container''|"services"|''services''|"if"|''if''):') { continue }
        $steps = @(Get-AuthorityConsumerWorkflowExecutableSteps -Text ([string]$job.text))
        $checkoutSeen = $false
        $materializerObserved = $false
        $materializerSeen = $false
        foreach ($step in $steps) {
            if (-not $checkoutSeen) {
                if (-not (Test-AuthorityConsumerBaseOwnedCheckoutStep -Step $step)) { break }
                $checkoutSeen = $true
                continue
            }
            $executable = [string]$step.executableText
            $identity = Get-AuthorityConsumerPowerShellSyntaxIdentity -Text $executable
            if ($identity -ceq $expected -and
                (Test-AuthorityConsumerBoundStepMetadata -Step $step -Shell 'pwsh' -Environment @{
                    TRUSTED_SUPERVISOR_COMMIT = '${{ github.sha }}'
                    TRUSTED_DEFAULT_BRANCH = '${{ github.event.repository.default_branch }}'
                }) -and
                @([regex]::Matches([string]$step.text, '(?m)^[ \t]*TRUSTED_SUPERVISOR_COMMIT:')).Count -eq 1 -and
                @([regex]::Matches([string]$step.text, '(?m)^[ \t]*TRUSTED_DEFAULT_BRANCH:')).Count -eq 1 -and
                [string]$step.text -match '(?m)^[ \t]*TRUSTED_SUPERVISOR_COMMIT:[ \t]*\$\{\{ github\.sha \}\}[ \t]*$' -and
                [string]$step.text -match '(?m)^[ \t]*TRUSTED_DEFAULT_BRANCH:[ \t]*\$\{\{ github\.event\.repository\.default_branch \}\}[ \t]*$' -and
                -not (Test-AuthorityConsumerFailureSuppression -Text ([string]$step.text))) {
                if ($materializerObserved) { break }
                $materializerObserved = $true
                $materializerSeen = $true
                continue
            }
            if (-not $materializerObserved) { break }
            if ($executable -notmatch '(?i)\$trustedValidator\b') {
                if ($materializerSeen -and -not (Test-AuthorityConsumerBaseOwnedIntermediateStep -Step $step)) { $materializerSeen = $false }
                continue
            }
            if (-not $materializerSeen) { continue }
            # Consume this materializer binding even when the attempted caller
            # is unknown. A later familiar call cannot repair an intervening
            # operation that may already have rewritten the protected files.
            $materializerSeen = $false
            if (-not (Test-AuthorityConsumerBoundStepMetadata -Step $step -Shell 'pwsh' -Environment @{
                PULL_REQUEST_BASE_SHA = '${{ github.event_name == ''workflow_dispatch'' && github.event.inputs.base_sha || github.event.pull_request.base.sha }}'
                PUSH_BEFORE_SHA = '${{ github.event.before }}'
            })) { continue }
            if ([string]$step.text -notmatch '(?m)^[ \t]*shell:[ \t]*pwsh[ \t]*$' -or
                [string]$step.text -match '(?m)^[ \t]*(?:TRUSTED_SUPERVISOR_ROOT|TRUSTED_SUPERVISOR_SHA):') { continue }
            if ($executable -notmatch '(?m)^\s*RepositoryRoot\s*=\s*\[IO\.Path\]::GetFullPath\(\(Get-Location\)\.Path\)\s*$') { continue }
            $tokens = $null
            $errors = $null
            $ast = [Management.Automation.Language.Parser]::ParseInput($executable, [ref]$tokens, [ref]$errors)
            if (@($errors).Count -gt 0) { continue }
            $assignments = @($ast.FindAll({ param($node)
                $node -is [Management.Automation.Language.AssignmentStatementAst] -and
                $node.Left.Extent.Text -ieq '$trustedValidator'
            }, $true))
            if ($assignments.Count -ne 1 -or $assignments[0].Operator -ne 'Equals' -or
                $assignments[0].Parent -isnot [Management.Automation.Language.NamedBlockAst] -or
                $assignments[0].Right.Extent.Text.Trim() -cne "Join-Path `$env:TRUSTED_SUPERVISOR_ROOT 'scripts/Validate.ps1'") { continue }
            $references = @($ast.FindAll({ param($node)
                $node -is [Management.Automation.Language.VariableExpressionAst] -and $node.VariablePath.UserPath -ieq 'trustedValidator'
            }, $true))
            $calls = @()
            $invalid = $false
            foreach ($reference in $references) {
                if ($reference -eq $assignments[0].Left) { continue }
                $parent = $reference.Parent
                if ($parent -isnot [Management.Automation.Language.CommandAst] -or
                    $parent.InvocationOperator -ne 'Ampersand' -or $parent.CommandElements[0] -ne $reference -or
                    $parent.Extent.Text.Trim() -cne '& $trustedValidator @validatorArguments' -or
                    $parent.Parent -isnot [Management.Automation.Language.PipelineAst] -or
                    $parent.Parent.Parent -isnot [Management.Automation.Language.NamedBlockAst] -or
                    $reference.Extent.StartOffset -le $assignments[0].Extent.EndOffset) { $invalid = $true; break }
                $calls += $parent
            }
            $rootReferences = @($ast.FindAll({ param($node)
                $node -is [Management.Automation.Language.VariableExpressionAst] -and
                $node.VariablePath.UserPath -ieq 'env:TRUSTED_SUPERVISOR_ROOT'
            }, $true))
            if (-not $invalid -and $rootReferences.Count -eq 1 -and $calls.Count -gt 0) {
                $invocationText = $executable
                foreach ($extra in @($calls | Sort-Object { $_.Extent.StartOffset } | Select-Object -Skip 1 | Sort-Object { $_.Extent.StartOffset } -Descending)) {
                    $invocationText = $invocationText.Remove($extra.Extent.StartOffset, $extra.Extent.EndOffset - $extra.Extent.StartOffset)
                }
                if ((Get-AuthorityConsumerPowerShellSyntaxIdentity -Text $invocationText) -ceq $expectedInvocation) { $count += $calls.Count }
            }
        }
    }
    return $count
}

function Get-AuthorityConsumerCanonicalTokenPattern {
    param([Parameter(Mandatory = $true)][string] $CanonicalRelativePath)

    $pathPattern = [regex]::Escape($CanonicalRelativePath.Replace('\', '/')).Replace('/', '[/\\]')
    return '(?<![A-Za-z0-9_.-])(?:\.[/\\])?' + $pathPattern + '(?![A-Za-z0-9_.-])'
}

function Test-AuthorityConsumerCanonicalCommandInvocation {
    param(
        [Parameter(Mandatory = $true)][string] $Command,
        [Parameter(Mandatory = $true)][string] $CanonicalPattern
    )

    $command = (Remove-AuthorityConsumerShellComments -Line $Command).Trim()
    if ([string]::IsNullOrWhiteSpace($command)) { return $false }

    # A path mentioned by an inspection or output command is evidence about the
    # validator, not execution of it. Keep this list conservative so a release
    # workflow cannot satisfy the canonical binding by merely reading a file.
    $inspectionCommandPattern = '(?i)^(?:&\s*)?(?:echo|printf|Write-Output|Write-Host|Set-Content|Add-Content|cat|type|grep|Select-String|Get-Item|Test-Path|Get-FileHash|Resolve-Path|Get-Command|stat|ls|dir|find|realpath|sha(?:256)?sum|file|git\s+(?:show|diff|cat-file|ls-files))\b'
    if ($command -match $inspectionCommandPattern) { return $false }

    $directPattern = '^(?:&\s*|call\s+|exec\s+|command\s+)?' + $CanonicalPattern + '(?=\s|$)'
    if ([regex]::IsMatch($command, $directPattern)) { return $true }

    # Common interpreters may invoke the canonical script through -File or an
    # equivalent positional argument. Do not accept an inspection command that
    # happens to be embedded in `pwsh -Command "Get-Item <canonical path>"`.
    $launcherPattern = '^(?i)(?:pwsh|powershell(?:\.exe)?|python(?:3(?:\.exe)?)?|node(?:\.exe)?|bash|sh|cmd(?:\.exe)?|dotnet)\b'
    if ($command -notmatch $launcherPattern) { return $false }
    $pathMatch = [regex]::Match($command, $CanonicalPattern)
    if (-not $pathMatch.Success) { return $false }
    $launcherArguments = $command.Substring(0, $pathMatch.Index)
    if ($launcherArguments -match '(?i)(?:^|\s)(?:echo|printf|Write-Output|Write-Host|Set-Content|Add-Content|cat|type|grep|Select-String|Get-Item|Test-Path|Get-FileHash|Resolve-Path|Get-Command|stat|ls|dir|find|realpath|sha(?:256)?sum|file|git\s+(?:show|diff|cat-file|ls-files))\b') {
        return $false
    }
    return $true
}

function Test-AuthorityConsumerCanonicalInvocation {
    param(
        [Parameter(Mandatory = $true)][string] $Text,
        [Parameter(Mandatory = $true)][string] $CanonicalRelativePath
    )

    $pattern = Get-AuthorityConsumerCanonicalTokenPattern -CanonicalRelativePath $CanonicalRelativePath
    $count = 0
    $normalized = $Text.Replace("`r`n", "`n").Replace("`r", "`n")
    foreach ($line in $normalized.Split("`n")) {
        $commandSegments = [regex]::Split((Remove-AuthorityConsumerShellComments -Line ([string]$line)), '(?:;|&&|\|\|)')
        foreach ($segment in $commandSegments) {
            $command = ([string]$segment).Trim()
            if ([string]::IsNullOrWhiteSpace($command) -or
                $command -match '(?i)^(?:echo|printf|Write-Output|Write-Host|Set-Content|Add-Content|cat|type|grep|Select-String)\b' -or
                $command -match '(?i)^(?:[A-Za-z_][A-Za-z0-9_]*\s*=|set\s+[A-Za-z_][A-Za-z0-9_]*=)') {
                continue
            }
            if (Test-AuthorityConsumerCanonicalCommandInvocation -Command $command -CanonicalPattern $pattern) {
                $count++
            }
        }
    }
    return $count
}

function Get-AuthorityConsumerWorkflowCanonicalCount {
    param([Parameter(Mandatory = $true)][string] $Text, [Parameter(Mandatory = $true)][string] $CanonicalRelativePath)
    $executable = Get-AuthorityConsumerExecutableText -Text $Text
    return (Test-AuthorityConsumerCanonicalInvocation -Text $executable -CanonicalRelativePath $CanonicalRelativePath) +
        (Get-AuthorityConsumerVerifiedDynamicCanonicalCount -Text $Text -CanonicalRelativePath $CanonicalRelativePath)
}

function Get-AuthorityConsumerCanonicalCommandMatch {
    param([Parameter(Mandatory = $true)][string] $Text, [Parameter(Mandatory = $true)][string] $CanonicalRelativePath, [switch] $VerifiedDynamic)
    $pattern = Get-AuthorityConsumerCanonicalTokenPattern -CanonicalRelativePath $CanonicalRelativePath
    foreach ($line in [regex]::Matches($Text, '(?m)^[^\r\n]+')) {
        foreach ($segment in [regex]::Matches($line.Value, '(?:^|;|&&|\|\|)\s*(?<command>.*?)(?=;|&&|\|\||$)')) {
            $command = $segment.Groups['command'].Value.Trim()
            if ([string]::IsNullOrWhiteSpace($command)) { continue }
            if ((Test-AuthorityConsumerCanonicalCommandInvocation -Command $command -CanonicalPattern $pattern) -or
                ($VerifiedDynamic -and $command -ceq '& $trustedValidator @validatorArguments')) {
                $commandRegex = New-Object regex ([regex]::Escape($command))
                return $commandRegex.Match($Text, ($line.Index + $segment.Groups['command'].Index))
            }
        }
    }
    return [regex]::Match('', '(?!)')
}

function Test-AuthorityConsumerReviewedWindowsCompatibilityJob {
    param([Parameter(Mandatory = $true)][string] $JobText)

    # This finite diagnostic construction checks candidate syntax and invokes
    # only the compatibility contract materialized from the event-bound base.
    # Compare the complete job (checkout, environment, materializer and call),
    # never an interpreter variable name. Unknown jobs remain fail-closed.
    $expected = @'
repository-contract-windows-powershell:
    name: repository-contract (Windows PowerShell 5.1)
    runs-on: windows-latest
    steps:
      - name: Checkout immutable candidate
        uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7
        with:
          ref: ${{ github.event_name == 'pull_request_target' && github.event.pull_request.head.sha || github.sha }}
          fetch-depth: 0
          persist-credentials: false

      - name: Materialize protected Windows compatibility contract
        shell: powershell
        env:
          TRUSTED_SUPERVISOR_COMMIT: ${{ github.sha }}
          TRUSTED_DEFAULT_BRANCH: ${{ github.event.repository.default_branch }}
        run: |
          $ErrorActionPreference = 'Stop'
          $trustedCommit = [string]$env:TRUSTED_SUPERVISOR_COMMIT
          if ($trustedCommit -notmatch '^[0-9a-f]{40}$') {
            throw 'The protected supervisor commit must be one lowercase full Git SHA.'
          }
          $trustedRoot = Join-Path $env:RUNNER_TEMP 'standard-v1-trusted-windows-contract'
          if (Test-Path -LiteralPath $trustedRoot) {
            throw "The protected Windows contract root already exists: $trustedRoot"
          }
          [void](New-Item -ItemType Directory -Path $trustedRoot -Force)
          $gitCommand = Get-Command git -CommandType Application -ErrorAction Stop | Select-Object -First 1
          $gitPath = [IO.Path]::GetFullPath([string]$gitCommand.Path)
          if ($env:GITHUB_EVENT_NAME -eq 'workflow_dispatch') {
            $defaultBranch = [string]$env:TRUSTED_DEFAULT_BRANCH
            if ($defaultBranch -notmatch '^[A-Za-z0-9._/-]+$' -or
                $defaultBranch -cmatch '(^|/)\.{1,2}(/|$)') {
              throw 'The trusted default branch name is invalid.'
            }
            $defaultRef = "refs/remotes/origin/$defaultBranch"
            $resolvedDefaultCommit = ((& $gitPath rev-parse --verify "$defaultRef^{commit}" 2>$null) | Select-Object -First 1).Trim()
            if ($LASTEXITCODE -ne 0 -or $resolvedDefaultCommit -notmatch '^[0-9a-f]{40}$') {
              throw 'The default branch trusted supervisor commit could not be resolved.'
            }
            $trustedCommit = $resolvedDefaultCommit
          }
          $relativePath = 'tests/validate-windows-powershell.ps1'
          $revision = "${trustedCommit}:$relativePath"
          $actualBlob = ((& $gitPath rev-parse $revision 2>$null) | Select-Object -First 1).Trim()
          if ($LASTEXITCODE -ne 0 -or $actualBlob -notmatch '^[0-9a-f]{40}$') {
            throw 'The protected Windows contract is missing from the event-bound supervisor commit.'
          }
          $destination = Join-Path $trustedRoot (Split-Path -Leaf $relativePath)
          $process = [Diagnostics.Process]::new()
          $process.StartInfo.FileName = $gitPath
          $process.StartInfo.Arguments = "cat-file blob $revision"
          $process.StartInfo.UseShellExecute = $false
          $process.StartInfo.RedirectStandardOutput = $true
          $process.StartInfo.RedirectStandardError = $true
          if (-not $process.Start()) { throw 'Could not start Git to materialize the protected Windows contract.' }
          $stream = [IO.File]::Open($destination, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::Read)
          try { $process.StandardOutput.BaseStream.CopyTo($stream) }
          finally { $stream.Dispose() }
          $stderr = $process.StandardError.ReadToEnd()
          $process.WaitForExit()
          if ($process.ExitCode -ne 0) { throw "Git could not materialize the protected Windows contract: $stderr" }
          $item = Get-Item -LiteralPath $destination -Force
          if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw 'Protected Windows contract must be a regular non-reparse file.'
          }
          $rootItem = Get-Item -LiteralPath $trustedRoot -Force
          if (-not $rootItem.PSIsContainer -or ($rootItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw 'Protected Windows contract root must be a regular non-reparse directory.'
          }
          "TRUSTED_WINDOWS_CONTRACT=$destination" | Out-File -FilePath $env:GITHUB_ENV -Encoding utf8 -Append

      - name: Validate Windows PowerShell compatibility
        shell: powershell
        run: |
          $ErrorActionPreference = 'Stop'
          $windowsPowerShellPath = [IO.Path]::GetFullPath((Join-Path $PSHOME 'powershell.exe'))
          $windowsPowerShellItem = Get-Item -LiteralPath $windowsPowerShellPath -Force -ErrorAction Stop
          if ($windowsPowerShellItem.PSIsContainer -or
              ($windowsPowerShellItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw 'The protected Windows PowerShell executable must be a regular non-reparse file.'
          }
          $protectedContractArguments = @(
            '-NoLogo',
            '-NoProfile',
            '-NonInteractive',
            '-ExecutionPolicy', 'Bypass',
            '-File', $env:TRUSTED_WINDOWS_CONTRACT,
            '-RepositoryRoot', (Get-Location).Path
          )
          & $windowsPowerShellPath @protectedContractArguments
          $protectedContractExitCode = $LASTEXITCODE
          if ($protectedContractExitCode -ne 0) {
            throw 'The protected Windows PowerShell compatibility contract failed.'
          }

      - name: Parse candidate PowerShell trust-anchor files
        shell: powershell
        run: |
          $ErrorActionPreference = 'Stop'
          $gitCommand = Get-Command git -CommandType Application -ErrorAction Stop | Select-Object -First 1
          $gitPath = [IO.Path]::GetFullPath([string]$gitCommand.Path)
          $trackedPsOutput = [string]((& $gitPath ls-files -z -- '*.ps1' '*.psm1') -join '')
          if ($LASTEXITCODE -ne 0) { throw 'Git failed while enumerating candidate PowerShell trust-anchor files.' }
          $trackedPsFiles = @($trackedPsOutput.Split([char]0) | Where-Object { -not [string]::IsNullOrEmpty([string]$_) })
          foreach ($relativePath in $trackedPsFiles) {
            if ([IO.Path]::IsPathRooted([string]$relativePath) -or
                [string]$relativePath -cmatch '(^|/)\.{1,2}(/|$)' -or
                [string]$relativePath -cmatch '[\x00\r\n]' -or
                ([string]$relativePath).Contains('\')) {
              throw "Candidate PowerShell path is unsafe: $relativePath"
            }
            $candidatePath = Join-Path (Get-Location).Path ([string]$relativePath)
            if (-not (Test-Path -LiteralPath $candidatePath -PathType Leaf)) {
              throw "Candidate PowerShell trust-anchor file is missing: $relativePath"
            }
            $candidateItem = Get-Item -LiteralPath $candidatePath -Force
            if (($candidateItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
              throw "Candidate PowerShell trust-anchor file is a reparse point: $relativePath"
            }
            $tokens = $null
            $errors = $null
            $candidateBytes = [IO.File]::ReadAllBytes($candidatePath)
            $candidateOffset = if ($candidateBytes.Length -ge 3 -and
                $candidateBytes[0] -eq 0xEF -and
                $candidateBytes[1] -eq 0xBB -and
                $candidateBytes[2] -eq 0xBF) {
              3
            }
            else {
              0
            }
            $candidateSource = [Text.UTF8Encoding]::new($false, $true).GetString(
              $candidateBytes,
              $candidateOffset,
              $candidateBytes.Length - $candidateOffset
            )
            [Management.Automation.Language.Parser]::ParseInput(
              $candidateSource,
              $candidatePath,
              [ref]$tokens,
              [ref]$errors
            ) | Out-Null
            if (@($errors).Count -gt 0) {
              throw "Candidate PowerShell file does not parse under Windows PowerShell 5.1: $relativePath"
            }
          }
          foreach ($requiredPath in @('scripts/Validate.ps1', 'scripts/Test-Repository.ps1')) {
            if ($trackedPsFiles -cnotcontains $requiredPath) {
              throw "Candidate trust-anchor file is not tracked: $requiredPath"
            }
          }
'@
    return $JobText.Replace("`r", '').Trim() -ceq $expected.Replace("`r", '').Trim()
}

function Test-AuthorityConsumerWorkflowUnresolvedPowerShellInvocation {
    param([Parameter(Mandatory = $true)][string] $Text, [Parameter(Mandatory = $true)][string] $CanonicalRelativePath)

    $workflowHeader = ([regex]::Split($Text, '(?m)^jobs\s*:'))[0]
    $rootOverride = $workflowHeader -match '(?m)^[ \t]*(?:env|defaults|"env"|''env''|"defaults"|''defaults''):'
    $expectedMaterializer = Get-AuthorityConsumerPowerShellSyntaxIdentity -Text (Get-AuthorityConsumerBaseOwnedMaterializerTemplate)
    $expectedInvocation = Get-AuthorityConsumerPowerShellSyntaxIdentity -Text (Get-AuthorityConsumerBaseOwnedInvocationTemplate)
    foreach ($job in @(Get-AuthorityConsumerWorkflowJobs -Text $Text)) {
        if (-not $rootOverride -and (Test-AuthorityConsumerReviewedWindowsCompatibilityJob -JobText ([string]$job.text))) { continue }
        $jobDynamicCount = Get-AuthorityConsumerVerifiedDynamicCanonicalCount -Text ("jobs:`n" + [string]$job.text) -CanonicalRelativePath $CanonicalRelativePath
        foreach ($step in @(Get-AuthorityConsumerWorkflowExecutableSteps -Text ([string]$job.text))) {
            $body = [string]$step.executableText
            $stepHeader = ([regex]::Split([string]$step.text, '(?m)^[ \t]*(?:-\s+)?run\s*:'))[0]
            if ($stepHeader -match '(?m)^[ \t]*(?:-\s+)?shell\s*:' -and
                $stepHeader -notmatch '(?im)^[ \t]*(?:-\s+)?shell\s*:[^\r\n]*\b(?:pwsh|powershell)(?:\.exe)?\b') { continue }
            # A missing shell uses the runner default and still must not hide
            # PowerShell-style dynamic dispatch from the inventory.
            if ($body -notmatch '(?m)(?:&|\.\s)') { continue }
            $identity = Get-AuthorityConsumerPowerShellSyntaxIdentity -Text $body
            if (-not $rootOverride -and $jobDynamicCount -gt 0 -and
                ($identity -ceq $expectedMaterializer -or $identity -ceq $expectedInvocation)) { continue }
            $tokens = $null
            $errors = $null
            $ast = [Management.Automation.Language.Parser]::ParseInput($body, [ref]$tokens, [ref]$errors)
            if (@($errors).Count -gt 0) { return $true }
            foreach ($call in @($ast.FindAll({ param($node)
                $node -is [Management.Automation.Language.CommandAst] -and
                $node.InvocationOperator -in @(
                    [Management.Automation.Language.TokenKind]::Ampersand,
                    [Management.Automation.Language.TokenKind]::Dot
                )
            }, $true))) {
                $commandName = [string]$call.GetCommandName()
                if ([string]::IsNullOrWhiteSpace($commandName)) { return $true }
                if ($commandName -match '(?i)[/\\].*\.(?:ps1|psm1|py|js|sh|cmd|bat|exe)$' -and
                    ($commandName.Replace('\', '/').TrimStart('.', '/') -cne $CanonicalRelativePath -or
                        -not (Test-AuthorityConsumerCanonicalCommandInvocation -Command ([string]$call.Extent.Text) -CanonicalPattern (Get-AuthorityConsumerCanonicalTokenPattern -CanonicalRelativePath $CanonicalRelativePath)))) { return $true }
                $commandText = $commandName
                foreach ($argument in @($call.CommandElements | Select-Object -Skip 1)) {
                    $argumentText = if ($argument -is [Management.Automation.Language.StringConstantExpressionAst]) { [string]$argument.Value } else { [string]$argument.Extent.Text }
                    $commandText += ' ' + $argumentText
                }
                if ($commandText -match '^(?i)(?:Invoke-Pester|pytest|dotnet\s+(?:test|tool\s+install)|(?:make|cargo|mvn|gradle)\s+(?:test|check|verify)|(?:npm|pnpm|yarn)\s+(?:(?:run\s+)?(?:install|ci|test|validate|lint|check|scan))|(?:pip|python\s+-m\s+pip)\s+install|go\s+install|skillspector|skill-validator|skill-tools)\b') { return $true }
            }
        }
    }
    return $false
}
function Test-AuthorityConsumerWorkflowNonCanonicalValidationCommand {
    param([Parameter(Mandatory = $true)][string] $Text, [Parameter(Mandatory = $true)][string] $CanonicalRelativePath)
    if (Test-AuthorityConsumerWorkflowUnresolvedPowerShellInvocation -Text $Text -CanonicalRelativePath $CanonicalRelativePath) { return $true }
    $executable = Get-AuthorityConsumerExecutableText -Text $Text
    $verifiedDynamic = Get-AuthorityConsumerVerifiedDynamicCanonicalCount -Text $Text -CanonicalRelativePath $CanonicalRelativePath
    $observedDynamicCalls = 0
    $pathPattern = '(?i)(?:\.[/\\]|[A-Za-z0-9_.-]+[/\\])+[A-Za-z0-9_.-]+\.(?:ps1|psm1|py|js|sh|cmd|bat|exe)'
    foreach ($line in $executable.Replace("`r", '').Split("`n")) {
        foreach ($segment in [regex]::Split($line, '(?:;|&&|\|\|)')) {
            $command = ([string]$segment).Trim()
            if ([string]::IsNullOrWhiteSpace($command) -or
                $command -match '^(?i)(?:echo|printf|Write-Output|Write-Host|Get-Item|Get-FileHash|Test-Path|Select-String|cat|grep)\b' -or
                $command -match '^(?:\$[A-Za-z_][A-Za-z0-9_]*\s*=|[A-Za-z_][A-Za-z0-9_]*=)') { continue }
            if ($command -match '&\s*\$trustedValidator\b') {
                if ($command -cne '& $trustedValidator @validatorArguments') { return $true }
                $observedDynamicCalls++
                continue
            }
            foreach ($path in [regex]::Matches($command, $pathPattern)) {
                $invokes = Test-AuthorityConsumerCanonicalCommandInvocation -Command $command -CanonicalPattern ([regex]::Escape($path.Value))
                if ($command -match ('^\.\s+' + [regex]::Escape($path.Value))) { $invokes = $true }
                if ($invokes -and $path.Value.Replace('\', '/').TrimStart('.', '/') -cne $CanonicalRelativePath) { return $true }
            }
            if ($command -match '^(?i)(?:Invoke-Pester|pytest|dotnet\s+(?:test|tool\s+install)|(?:make|cargo|mvn|gradle)\s+(?:test|check|verify)|(?:npm|pnpm|yarn)\s+(?:(?:run\s+)?(?:install|ci|test|validate|lint|check|scan))|(?:pip|python\s+-m\s+pip)\s+install|go\s+install|skillspector|skill-validator|skill-tools)\b') { return $true }
        }
    }
    return $observedDynamicCalls -ne $verifiedDynamic
}

function Test-AuthorityConsumerNonCanonicalValidationCommand {
    param(
        [Parameter(Mandatory = $true)][string] $Text,
        [Parameter(Mandatory = $true)][string] $CanonicalRelativePath
    )

    $canonicalPattern = Get-AuthorityConsumerCanonicalTokenPattern -CanonicalRelativePath $CanonicalRelativePath
    $scriptPattern = '(?i)(?<![A-Za-z0-9_.-])(?:\.[/\\]|[A-Za-z0-9_.-]+[/\\])+[A-Za-z0-9_.-]+\.(?:ps1|psm1|py|js|sh|cmd|bat|exe)(?![A-Za-z0-9_.-])'
    $localValidationPathPattern = '(?i)(?<![A-Za-z0-9_.-])(?:\.[/\\]|[A-Za-z0-9_.-]+[/\\])+[A-Za-z0-9_.-]*(?:test|validate|check|lint|scan|gate)[A-Za-z0-9_.-]*(?![A-Za-z0-9_.-])'
    foreach ($pattern in @($scriptPattern, $localValidationPathPattern)) {
        foreach ($match in [regex]::Matches($Text, $pattern)) {
            if ($match.Value -notmatch $canonicalPattern) { return $true }
        }
    }
    $toolPattern = '(?im)(?<![A-Za-z0-9_.-])(?:Invoke-Pester|pytest|dotnet\s+(?:test|tool\s+install)|(?:make|cargo|mvn|gradle)\s+(?:test|check|verify)|(?:npm|pnpm|yarn)\s+(?:(?:run\s+)?(?:install|ci|test|validate|lint|check|scan)(?:[-:][A-Za-z0-9_.-]+)?)|(?:pip|python\s+-m\s+pip)\s+install|go\s+install|skillspector|skill-validator|skill-tools)(?![A-Za-z0-9_.-])'
    return [regex]::IsMatch($Text, $toolPattern)
}

function Get-AuthorityMarkdownCommandSections {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string] $Text)

    $normalized = $Text.Replace("`r`n", "`n").Replace("`r", "`n")
    $sections = New-Object 'System.Collections.Generic.List[string]'
    $sectionLines = New-Object 'System.Collections.Generic.List[string]'
    $fenceMarker = $null
    $fenceLength = 0
    foreach ($line in $normalized.Split("`n")) {
        if ($null -ne $fenceMarker) {
            $closingFence = [regex]::Match($line, '^ {0,3}(`+|~+)[ \t]*$')
            if ($closingFence.Success -and
                $closingFence.Groups[1].Value.Substring(0, 1) -ceq $fenceMarker -and
                $closingFence.Groups[1].Value.Length -ge $fenceLength) {
                [void]$sectionLines.Add([string]$line)
                $fenceMarker = $null
                $fenceLength = 0
                continue
            }

            [void]$sectionLines.Add([string]$line)
            continue
        }

        $openingFence = [regex]::Match($line, '^ {0,3}(`{3,}|~{3,})(.*)$')
        if ($openingFence.Success) {
            $markerRun = $openingFence.Groups[1].Value
            $fenceInfo = $openingFence.Groups[2].Value
            if ($markerRun.Substring(0, 1) -cne '`' -or $fenceInfo -notmatch '`') {
                [void]$sectionLines.Add([string]$line)
                $fenceMarker = $markerRun.Substring(0, 1)
                $fenceLength = $markerRun.Length
                continue
            }
        }

        if ($line -match '^\s{0,3}#{1,6}(?:\s+|$)' -and $sectionLines.Count -gt 0) {
            [void]$sections.Add([string]::Join("`n", $sectionLines.ToArray()))
            $sectionLines.Clear()
        }

        if ($line -match '^ {0,3}(?:=+|-+)[ \t]*$' -and $sectionLines.Count -gt 0) {
            $titleLineIndex = $sectionLines.Count - 1
            $titleLine = [string]$sectionLines[$titleLineIndex]
            if ($titleLineIndex -gt 0 -and $titleLine -notmatch '^\s*$') {
                $hasPreviousContent = $false
                for ($index = 0; $index -lt $titleLineIndex; $index++) {
                    if ([string]$sectionLines[$index] -notmatch '^\s*$') {
                        $hasPreviousContent = $true
                        break
                    }
                }

                if ($hasPreviousContent) {
                    $previousSectionLines = $sectionLines.GetRange(0, $titleLineIndex)
                    [void]$sections.Add([string]::Join("`n", $previousSectionLines.ToArray()))
                    $sectionLines.Clear()
                    [void]$sectionLines.Add($titleLine)
                }
            }
        }

        [void]$sectionLines.Add([string]$line)
    }
    if ($sectionLines.Count -gt 0) {
        [void]$sections.Add([string]::Join("`n", $sectionLines.ToArray()))
    }
    return $sections.ToArray()
}

function Test-AuthorityMarkdownSectionDeclaresGate {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string] $Text)

    $explicitGateDeclarationPattern = '(?is)\b(?:run|execute|invoke)\b.{0,120}\b(?:release|validation)\s+gate\b|\b(?:release|validation)\s+gate\b.{0,120}\b(?:run|execute|invoke)\b'
    return [regex]::IsMatch($Text, $explicitGateDeclarationPattern)
}

function Assert-AuthorityConsumerPublicCommandDocumentation {
    param(
        [Parameter(Mandatory = $true)][string] $Text,
        [Parameter(Mandatory = $true)][string] $PublicRelativePath,
        [Parameter(Mandatory = $true)][string] $CanonicalRelativePath,
        [Parameter(Mandatory = $true)][bool] $RequiresFailurePropagation
    )

    foreach ($section in @(Get-AuthorityMarkdownCommandSections -Text $Text)) {
        $releaseMatch = Get-AuthorityConsumerReleaseAffectingMatch -Text $section
        $explicitGate = Test-AuthorityMarkdownSectionDeclaresGate -Text $section
        if (-not $releaseMatch.Success -and -not $explicitGate) { continue }

        if ($RequiresFailurePropagation -and (Test-AuthorityConsumerFailureSuppression -Text $section)) {
            throw "BLOCK: release-affecting public command '$PublicRelativePath' suppresses canonical or release failure propagation."
        }

        if (Test-AuthorityConsumerNonCanonicalValidationCommand -Text $section -CanonicalRelativePath $CanonicalRelativePath) {
            throw "BLOCK: consumer entry-point contract found a public command that declares an alternate release gate: '$PublicRelativePath'."
        }

        $canonicalCount = Test-AuthorityConsumerCanonicalInvocation -Text $section -CanonicalRelativePath $CanonicalRelativePath
        if ($canonicalCount -ne 1) {
            throw "BLOCK: consumer entry-point contract found a public release command without exactly one canonical validator invocation: '$PublicRelativePath'."
        }
    }
}

function Test-AuthorityConsumerCompatibilityMarker {
    param([Parameter(Mandatory = $true)][string] $Text)

    return ($Text -match '(?im)\bneeds\s*:\s*[^\r\n]*canonical' -and
        $Text -match '(?i)\b(?:compatibility|legacy|windows\s+powershell\s*5\.1|pester\s*3)\b')
}

function Test-AuthorityConsumerCompatibilityLane {
    param(
        [Parameter(Mandatory = $true)][string] $Text,
        [Parameter(Mandatory = $true)][string] $ExecutableText,
        [Parameter(Mandatory = $true)][string] $CanonicalRelativePath
    )

    if (-not (Test-AuthorityConsumerCompatibilityMarker -Text $Text)) { return $false }
    if ($ExecutableText -match '(?im)actions/checkout@|\b(?:Install-Module|pip\s+install|npm\s+(?:install|ci)|go\s+install)\b') { return $false }
    if (Test-AuthorityConsumerNonCanonicalValidationCommand -Text $ExecutableText -CanonicalRelativePath $CanonicalRelativePath) { return $false }
    if ($Text -match '(?im)^\s*if\s*:\s*failure\(\)|\|\s*failure\b' -or
        $ExecutableText -match '(?im)^\s*(?:exit\s+[1-9]|exit\s+/b\s+[1-9]|throw\b|return\s+[1-9]|false\b)') { return $false }
    return $true
}

function Get-AuthorityConsumerOpaqueReleaseHelperMatch {
    param([Parameter(Mandatory = $true)][string] $Text)

    # A local helper can hide the actual publish command and its failure behavior. Until a
    # trusted helper manifest/inspection contract exists, classify these dispatches as unsafe.
    $opaqueHelperPattern = '(?im)(?<![A-Za-z0-9_.-])(?:(?:\.[/\\])|(?:[A-Za-z0-9_.-]+[/\\])+)(?:ship|release|publish|deploy)(?:\.(?:ps1|psm1|py|js|sh|cmd|bat|exe))?(?![A-Za-z0-9_.-])'
    return [regex]::Match($Text, $opaqueHelperPattern)
}

function Test-AuthorityConsumerOpaqueReleaseHelper {
    param([Parameter(Mandatory = $true)][string] $Text)

    return (Get-AuthorityConsumerOpaqueReleaseHelperMatch -Text $Text).Success
}

function Test-AuthorityConsumerHeadCheckReport {
    param([Parameter(Mandatory = $true)][string] $JobText)

    $JobText = $JobText.Replace("`r`n", "`n").Replace("`r", "`n")
    # This is a deliberately bounded shell grammar, not a name/endpoint
    # exemption. Unknown command shapes keep the normal mutation guard.
    $steps = @(Get-AuthorityConsumerWorkflowExecutableSteps -Text $JobText)
    if ($steps.Count -ne 1) { return $false }
    $step = $steps[0]
    if ([string]$step.text -notmatch '(?m)^\s*(?:-\s+)?shell:\s*bash\s*$') { return $false }
    if (Test-AuthorityConsumerFailureSuppression -Text ([string]$step.text)) { return $false }
    # A shell startup hook or extra environment override can change the
    # otherwise verified request before this script executes.
    $environment = [regex]::Match([string]$step.text, '(?ms)^[ \t]*env:[ \t]*\r?\n(?<body>.*?)(?=^[ \t]*run:)')
    if (-not $environment.Success) { return $false }
    $environmentKeys = @([regex]::Matches($environment.Groups['body'].Value, '(?m)^[ \t]*(?<key>[A-Za-z_][A-Za-z0-9_]*):') | ForEach-Object { $_.Groups['key'].Value })
    if (@($environmentKeys | Select-Object -Unique).Count -ne $environmentKeys.Count -or
        @($environmentKeys | Where-Object { $_ -cne 'HEAD_SHA' -and $_ -cne 'GH_TOKEN' -and $_ -cnotmatch '^[A-Z][A-Z0-9_]*_RESULT$' }).Count -gt 0) { return $false }
    $headExpression = '${{ github.event_name == ''pull_request_target'' && github.event.pull_request.head.sha || github.event_name == ''push'' && github.sha || '''' }}'
    $heads = @([regex]::Matches([string]$step.text, '(?m)^\s*HEAD_SHA:\s*(?<value>[^\r\n]+)$'))
    if ($heads.Count -ne 1 -or $heads[0].Groups['value'].Value.Trim() -cne $headExpression) { return $false }
    $bindings = @([regex]::Matches([string]$step.text, '(?m)^\s*(?<variable>[A-Z][A-Z0-9_]*_RESULT):\s*\$\{\{\s*needs\[''(?<job>[A-Za-z0-9_.-]+)''\]\.result\s*\}\}\s*$'))
    $resultDeclarations = @([regex]::Matches([string]$step.text, '(?m)^\s*[A-Z][A-Z0-9_]*_RESULT:'))
    if ($bindings.Count -eq 0 -or $bindings.Count -ne $resultDeclarations.Count) { return $false }
    $header = ([regex]::Split($JobText, '(?m)^\s+steps\s*:'))[0]
    if ($header -match '(?m)^[ \t]*(?:env|defaults|container|services):' -or
        @([regex]::Matches($header, '(?m)^[ \t]*needs:')).Count -ne 1) { return $false }
    $needs = [regex]::Match($header, '(?m)^[ \t]*needs:[ \t]*(?<inline>[^\r\n]*)$')
    if (-not $needs.Success) { return $false }
    $dependencies = @()
    if ($needs.Groups['inline'].Value.Trim() -match '^\[(?<items>[A-Za-z0-9_., -]+)\]$') {
        $dependencies = @($Matches.items.Split(',') | ForEach-Object { $_.Trim() })
    }
    elseif ([string]::IsNullOrWhiteSpace($needs.Groups['inline'].Value)) {
        $dependencies = @([regex]::Matches($header.Substring($needs.Index + $needs.Length), '(?m)^\s*-\s*(?<job>[A-Za-z0-9_.-]+)\s*$') | ForEach-Object { $_.Groups['job'].Value })
    }
    else { $dependencies = @($needs.Groups['inline'].Value.Trim()) }
    $boundJobs = @($bindings | ForEach-Object { $_.Groups['job'].Value })
    $variables = @($bindings | ForEach-Object { $_.Groups['variable'].Value })
    if (@($variables | Select-Object -Unique).Count -ne $variables.Count -or
        @($boundJobs | Select-Object -Unique).Count -ne $boundJobs.Count -or
        @($dependencies | Select-Object -Unique).Count -ne $dependencies.Count -or
        @(Compare-Object $dependencies $boundJobs -CaseSensitive).Count -gt 0 -or
        $variables -cnotcontains 'CANONICAL_RESULT') { return $false }
    $conditions = @($variables | ForEach-Object { '"$' + $_ + '" == ''success''' })
    $expected = @(
        'set -euo pipefail'
        'if [[ ! "$HEAD_SHA" =~ ^[0-9a-f]{40}$ ]]; then'
        'echo ''%MESSAGE%'' >&2'
        'exit 1'
        'fi'
        'conclusion=''failure'''
        ('if [[ ' + ($conditions -join ' && ') + ' ]]; then')
        'conclusion=''success'''
        'fi'
        'details_url="$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID"'
        'for check_name in \'
        '%NAMES%'
        'gh api --method POST "repos/$GITHUB_REPOSITORY/check-runs" \'
        '-f name="$check_name" \'
        '-f head_sha="$HEAD_SHA" \'
        '-f status=completed \'
        '-f conclusion="$conclusion" \'
        '-f details_url="$details_url" >/dev/null'
        'done'
    ) -join "`n"
    $body = @(([string]$step.executableText).Replace("`r", '').Split("`n") | ForEach-Object { $_.Trim() } | Where-Object { $_.Length -gt 0 }) -join "`n"
    $grammar = '\A' + [regex]::Escape($expected).Replace('%MESSAGE%', '[A-Za-z0-9 ._-]+').Replace('%NAMES%', '(?:''[A-Za-z0-9 ()_.-]+'' \\\n)*''[A-Za-z0-9 ()_.-]+''; do') + '\z'
    return [regex]::IsMatch($body, $grammar)
}

function Get-AuthorityConsumerWorkflowReleaseExecutableText {
    param([Parameter(Mandatory = $true)][string] $Text)

    $executable = Get-AuthorityConsumerExecutableText -Text $Text
    $jobs = @(Get-AuthorityConsumerWorkflowJobs -Text $Text)
    if ($jobs.Count -eq 0) { return $executable }
    $workflowHeader = ([regex]::Split($Text, '(?m)^jobs\s*:'))[0]
    if ($workflowHeader -match '(?m)^[ \t]*(?:env|defaults|"env"|''env''|"defaults"|''defaults''):') { return $executable }
    $fragments = New-Object 'System.Collections.Generic.List[string]'
    $canonicalJobs = @($jobs | Where-Object { (Get-AuthorityConsumerWorkflowCanonicalCount -Text ("jobs:`n" + [string]$_.text) -CanonicalRelativePath 'scripts/Validate.ps1') -eq 1 })
    foreach ($job in $jobs) {
        $jobExecutable = Get-AuthorityConsumerExecutableText -Text ([string]$job.text)
        $canonicalBinding = [regex]::Match([string]$job.text, '(?m)^\s*CANONICAL_RESULT:\s*\$\{\{\s*needs\[''(?<job>[A-Za-z0-9_.-]+)''\]\.result\s*\}\}\s*$')
        if ($canonicalJobs.Count -eq 1 -and $canonicalBinding.Success -and
            $canonicalBinding.Groups['job'].Value -ceq [string]$canonicalJobs[0].id -and
            (Test-AuthorityConsumerHeadCheckReport -JobText ([string]$job.text))) {
            $jobExecutable = ' ' * $jobExecutable.Length
        }
        [void]$fragments.Add($jobExecutable)
    }
    return [string]::Join("`n", $fragments.ToArray())
}

function Get-AuthorityConsumerReleaseAffectingMatch {
    param([Parameter(Mandatory = $true)][string] $Text)

    # URL values can contain words that resemble release action names, such as
    # `powershell-release` in a stable-channel download URL. Mask only the URL
    # token; expandable strings may execute `$()` or backtick substitutions.
    # Stopping at quotes and shell separators keeps that command text visible.
    $urlMatchEvaluator = [System.Text.RegularExpressions.MatchEvaluator] {
        param([System.Text.RegularExpressions.Match] $match)
        return (' ' * $match.Length)
    }
    $urlTokenPattern = '(?i)https?://[^\s;|&''"`$]+'
    $releaseScanText = [regex]::Replace($Text, $urlTokenPattern, $urlMatchEvaluator)

    # Action delegates are executable release surfaces too. Their behavior is
    # opaque to this repository, so they must still be structurally bound to
    # the canonical validator before the release job can run.
    # docker/build-push-action can publish when its push input is true. The
    # executable extractor intentionally keeps action uses values but not
    # arbitrary with: fields, so classify every invocation conservatively.
    # `docker buildx build --push` is the equivalent CLI publish surface.
    $releasePattern = '(?im)(?<![A-Za-z0-9_.-])(?:gh\s+release\b|git\s+tag\b|git\s+push\b[^\r\n]*(?:--tags?\b|--follow-tags\b|--mirror\b|refs/tags/)|(?:npm|pnpm|yarn|cargo)\s+(?:publish\b|run\s+(?:deploy|release|publish)\b)|dotnet\s+(?:publish\b|nuget\s+push\b)|twine\s+upload\b|docker\s+push\b|docker\s+buildx\s+build\b[^\r\n]*\s--push(?:=(?!false(?:\b|$))[^\s;&|]*)?(?=\s|$)|docker/build-push-action@[A-Za-z0-9_./-]+|helm\s+push\b|semantic-release\b|(?:make|just|task)\s+(?:deploy|release|publish)\b|[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]*(?:release|publish|deploy)[A-Za-z0-9_.-]*(?:/[A-Za-z0-9_.-]+)*@[A-Za-z0-9_./-]+|[A-Za-z0-9_.-]+/(?:[A-Za-z0-9_.-]+/)*(?:ship|release|publish|deploy)(?:/[A-Za-z0-9_.-]+)?@[A-Za-z0-9][A-Za-z0-9_./-]*)(?![A-Za-z0-9_.-])'
    # A non-option argument after git push may be a remote, a direct refspec,
    # or a configured shorthand whose branch-vs-tag meaning cannot be proven
    # from workflow text. Classify it as release-affecting and fail closed;
    # this includes `git push origin v1.2.3`.
    $gitPushAmbiguousRefspecPattern = '(?im)(?<![A-Za-z0-9_.-])git\s+push\b(?:(?:\s+--?[A-Za-z0-9][A-Za-z0-9-]*(?:=\S+)?|\s+--))*\s+(?!-)[^\s;&|]+'
    # gh api becomes a mutating request when fields/input are supplied, or
    # when an explicit mutating method is selected. Treat every such API call
    # as release-affecting so an authenticated mutation cannot hide from the
    # canonical release gate, including repos/{owner}/{repo}/releases calls.
    $githubApiMutationPattern = '(?im)(?<![A-Za-z0-9_.-])gh\s+api\b[^\r\n]*(?:\s-[fF](?:=|\s)|\s--(?:field|raw-field|input)(?:=|\s)|\s(?:-X|--method)(?:=|\s+)(?:POST|PUT|PATCH|DELETE)\b)'

    $candidateMatches = @(
        [regex]::Match($releaseScanText, $releasePattern)
        [regex]::Match($releaseScanText, $gitPushAmbiguousRefspecPattern)
        [regex]::Match($releaseScanText, $githubApiMutationPattern)
        (Get-AuthorityConsumerOpaqueReleaseHelperMatch -Text $releaseScanText)
    ) | Where-Object { $_.Success } | Sort-Object -Property Index
    if (@($candidateMatches).Count -gt 0) {
        return @($candidateMatches)[0]
    }
    return [regex]::Match('', '(?!)')
}

function Test-AuthorityConsumerReleaseAffectingCommand {
    param([Parameter(Mandatory = $true)][string] $Text)

    return (Get-AuthorityConsumerReleaseAffectingMatch -Text $Text).Success
}

function Test-AuthorityConsumerFailureSuppression {
    param([Parameter(Mandatory = $true)][string] $Text)

    $suppressionPatterns = @(
        '(?i)\|\|\s*(?:true|:|echo|printf|write-output|write-host|exit\s+0)\b',
        '(?im)^\s*(?:-\s+)?continue-on-error\s*:\s*(?!false\b)\S+',
        '(?im)^\s*(?:-\s+)?if\s*:\s*(?:\$\{\{\s*)?(?:always|failure|cancelled)\s*\(\)',
        '(?im)^\s*(?:-\s+)?if\s*:\s*(?:\$\{\{\s*)?!\s*cancelled\s*\(\)'
    )
    foreach ($pattern in $suppressionPatterns) {
        if ([regex]::IsMatch($Text, $pattern)) { return $true }
    }
    return $false
}

function Get-AuthorityConsumerWorkflowJobs {
    param([Parameter(Mandatory = $true)][string] $Text)

    $normalized = $Text.Replace("`r`n", "`n").Replace("`r", "`n")
    $lines = $normalized.Split("`n")
    $jobsLineIndex = -1
    $jobsIndent = -1
    for ($index = 0; $index -lt $lines.Count; $index++) {
        if ($lines[$index] -match '^(?<indent>\s*)jobs\s*:\s*(?:#.*)?$') {
            $jobsLineIndex = $index
            $jobsIndent = $Matches.indent.Length
            break
        }
    }
    if ($jobsLineIndex -lt 0) { return @() }

    $jobs = New-Object 'System.Collections.Generic.List[object]'
    $current = $null
    for ($index = $jobsLineIndex + 1; $index -lt $lines.Count; $index++) {
        $line = [string]$lines[$index]
        if ($line -match '^\s*$' -or $line -match '^\s*#') { continue }
        $indent = ([regex]::Match($line, '^\s*')).Value.Length
        if ($indent -le $jobsIndent) { break }
        if ($line -match '^(?<jobIndent>\s{1,})(?<jobId>[A-Za-z0-9_.-]+)\s*:\s*(?:#.*)?$' -and
            $Matches.jobIndent.Length -eq ($jobsIndent + 2)) {
            if ($null -ne $current) {
                $current.endIndex = $index - 1
                [void]$jobs.Add($current)
            }
            $current = [pscustomobject][ordered]@{
                id = [string]$Matches.jobId
                startIndex = $index
                endIndex = $null
                text = $null
            }
        }
    }
    if ($null -ne $current) {
        $current.endIndex = $lines.Count - 1
        [void]$jobs.Add($current)
    }
    foreach ($job in $jobs.ToArray()) {
        $jobLines = New-Object 'System.Collections.Generic.List[string]'
        for ($index = [int]$job.startIndex; $index -le [int]$job.endIndex; $index++) {
            [void]$jobLines.Add([string]$lines[$index])
        }
        $job.text = [string]::Join("`n", $jobLines.ToArray())
    }
    return $jobs.ToArray()
}

function Assert-AuthorityConsumerSameStepReleaseSuccess {
    param(
        [Parameter(Mandatory = $true)][string] $WorkflowPath,
        [Parameter(Mandatory = $true)][string] $JobText,
        [Parameter(Mandatory = $true)][string] $CanonicalRelativePath,
        [Parameter(Mandatory = $true)][string] $JobId
    )

    $verifiedDynamic = (Get-AuthorityConsumerVerifiedDynamicCanonicalCount -Text ("jobs:`n" + $JobText) -CanonicalRelativePath $CanonicalRelativePath) -gt 0
    foreach ($step in @(Get-AuthorityConsumerWorkflowExecutableSteps -Text $JobText)) {
        $stepExecutableText = [string]$step.executableText
        $canonicalMatch = Get-AuthorityConsumerCanonicalCommandMatch -Text $stepExecutableText -CanonicalRelativePath $CanonicalRelativePath -VerifiedDynamic:$verifiedDynamic
        $releaseMatch = Get-AuthorityConsumerReleaseAffectingMatch -Text $stepExecutableText
        if (-not $canonicalMatch.Success -or -not $releaseMatch.Success) { continue }
        if (-not $canonicalMatch.Success -or $releaseMatch.Index -lt $canonicalMatch.Index) {
            throw "BLOCK: release-affecting workflow '$WorkflowPath' must execute the canonical validator before its same-step release command in job '$JobId'."
        }

        # A multiline shell block is not success-gated merely because the
        # canonical command appears earlier. Require an && chain from the
        # canonical invocation to the release command; semicolon/newline-only
        # sequencing can continue after a failed validator.
        $prefixBeforeRelease = $stepExecutableText.Substring(0, $releaseMatch.Index)
        $lastAnd = $prefixBeforeRelease.LastIndexOf('&&')
        if ($lastAnd -lt ($canonicalMatch.Index + $canonicalMatch.Length)) {
            throw "BLOCK: release-affecting workflow '$WorkflowPath' must explicitly success-gate a same-step release after the canonical validator in job '$JobId'."
        }
        $afterLastAnd = $stepExecutableText.Substring($lastAnd + 2, $releaseMatch.Index - ($lastAnd + 2))
        $canonicalToRelease = $stepExecutableText.Substring(
            $canonicalMatch.Index + $canonicalMatch.Length,
            $releaseMatch.Index - ($canonicalMatch.Index + $canonicalMatch.Length))
        if (-not [string]::IsNullOrWhiteSpace($afterLastAnd) -or $canonicalToRelease -match ';|\|\|') {
            throw "BLOCK: release-affecting workflow '$WorkflowPath' must explicitly success-gate a same-step release after the canonical validator in job '$JobId'."
        }
    }
}

function Test-AuthorityConsumerJobNeedsCanonical {
    param(
        [Parameter(Mandatory = $true)][string] $JobText,
        [Parameter(Mandatory = $true)][string] $CanonicalJobId
    )

    $normalized = $JobText.Replace("`r`n", "`n").Replace("`r", "`n")
    $lines = $normalized.Split("`n")
    $jobIndent = $null
    $needsLineIndex = -1
    $needsIndent = -1
    $needsCount = 0
    $needsValueRaw = $null
    for ($index = 0; $index -lt $lines.Count; $index++) {
        $line = [string]$lines[$index]
        if ($line -match '^\s*$' -or $line -match '^\s*#') { continue }
        if ($null -eq $jobIndent) {
            $jobIndent = ([regex]::Match($line, '^[ \t]*')).Value.Length
            continue
        }
        $needsMatch = [regex]::Match($line, '^(?<indent>[ \t]*)needs\s*:\s*(?<value>.*)$')
        if (-not $needsMatch.Success -or $needsMatch.Groups['indent'].Value.Length -ne ([int]$jobIndent + 2)) { continue }
        $needsCount++
        if ($needsCount -eq 1) {
            $needsLineIndex = $index
            $needsIndent = $needsMatch.Groups['indent'].Value.Length
            $needsValueRaw = $needsMatch.Groups['value'].Value
        }
    }
    if ($needsCount -ne 1) { return $false }

    $canonicalValues = @($CanonicalJobId, "'$CanonicalJobId'", ('"' + $CanonicalJobId + '"'))
    $needsValue = (Remove-AuthorityConsumerShellComments -Line ([string]$needsValueRaw)).Trim()
    $canonicalDependencyFound = $false
    if (-not [string]::IsNullOrWhiteSpace($needsValue)) {
        if ($needsValue.StartsWith('[', [StringComparison]::Ordinal) -and $needsValue.EndsWith(']', [StringComparison]::Ordinal)) {
            foreach ($item in @($needsValue.Substring(1, $needsValue.Length - 2) -split ',')) {
                if ($canonicalValues -ccontains ([string]$item).Trim()) { $canonicalDependencyFound = $true; break }
            }
        }
        else {
            $canonicalDependencyFound = $canonicalValues -ccontains $needsValue
        }
    }
    else {
        for ($index = $needsLineIndex + 1; $index -lt $lines.Count; $index++) {
            $line = [string]$lines[$index]
            if ($line -match '^\s*$' -or $line -match '^\s*#') { continue }
            $indent = ([regex]::Match($line, '^[ \t]*')).Value.Length
            if ($indent -le $needsIndent) { break }
            if ($indent -ne ($needsIndent + 2)) { return $false }
            $itemMatch = [regex]::Match($line, '^[ \t]*-\s*(?<value>.*)$')
            if (-not $itemMatch.Success) { return $false }
            $item = (Remove-AuthorityConsumerShellComments -Line $itemMatch.Groups['value'].Value).Trim()
            if ($canonicalValues -ccontains $item) { $canonicalDependencyFound = $true; break }
        }
    }
    if (-not $canonicalDependencyFound) { return $false }

    # A release job may add a job-level condition, but it must still be
    # provably gated on canonical success. Conditions that only mention a
    # dependency are not enough: a failure/cancelled result must never be an
    # acceptable prerequisite for a release-affecting command.
    $jobIndent = $null
    $ifValue = $null
    $ifCount = 0
    foreach ($line in $lines) {
        if ($line -match '^\s*$' -or $line -match '^\s*#') { continue }
        $indent = ([regex]::Match($line, '^[ \t]*')).Value.Length
        if ($null -eq $jobIndent) { $jobIndent = $indent; continue }
        $ifMatch = [regex]::Match($line, '^(?<indent>[ \t]*)if\s*:\s*(?<value>.*)$')
        if (-not $ifMatch.Success -or $ifMatch.Groups['indent'].Value.Length -ne ([int]$jobIndent + 2)) { continue }
        $ifCount++
        if ($ifCount -ne 1) { return $false }
        $ifValue = (Remove-AuthorityConsumerShellComments -Line $ifMatch.Groups['value'].Value).Trim()
    }
    if ($ifCount -eq 0) { return $true }
    if ([string]::IsNullOrWhiteSpace($ifValue) -or $ifValue -in @('|', '>', '|-', '>-', '|+', '>+')) { return $false }
    if ($ifValue -match '(?i)\b(?:always|failure|cancelled)\s*\(' -or $ifValue -match '\|\|') { return $false }

    $escapedCanonicalJobId = [regex]::Escape($CanonicalJobId)
    $canonicalSuccessPattern = '(?i)(?:needs\s*\.\s*' + $escapedCanonicalJobId + '\s*\.\s*result\s*==\s*[\x27\"]success[\x27\"]|[\x27\"]success[\x27\"]\s*==\s*needs\s*\.\s*' + $escapedCanonicalJobId + '\s*\.\s*result)'
    $successMatch = [regex]::Match($ifValue, $canonicalSuccessPattern)
    if (-not $successMatch.Success) { return $false }
    $remainingCondition = $ifValue.Remove($successMatch.Index, $successMatch.Length)
    if ($remainingCondition -match '(?i)\bneeds\s*\.\s*' + $escapedCanonicalJobId + '\s*\.\s*result\b') { return $false }
    return $true
}

function Assert-AuthorityConsumerReleaseFailurePropagation {
    param(
        [Parameter(Mandatory = $true)][string] $WorkflowPath,
        [Parameter(Mandatory = $true)][string] $Text,
        [Parameter(Mandatory = $true)][string] $CanonicalRelativePath
    )

    $executableText = Get-AuthorityConsumerWorkflowReleaseExecutableText -Text $Text
    if (Test-AuthorityConsumerOpaqueReleaseHelper -Text $executableText) {
        throw "BLOCK: release-affecting workflow '$WorkflowPath' invokes an opaque local release helper; inspect the helper or fail closed."
    }
    $jobs = @(Get-AuthorityConsumerWorkflowJobs -Text $Text)
    if ($jobs.Count -eq 0) {
        if (-not (Test-AuthorityConsumerReleaseAffectingCommand -Text $executableText)) { return }
        throw "BLOCK: release-affecting workflow '$WorkflowPath' has no structurally inspectable jobs for canonical failure propagation."
    }
    $canonicalPattern = Get-AuthorityConsumerCanonicalTokenPattern -CanonicalRelativePath $CanonicalRelativePath
    $canonicalJobs = @()
    $releaseJobs = @()
    foreach ($job in $jobs) {
        $jobExecutableText = Get-AuthorityConsumerExecutableText -Text ([string]$job.text)
        $canonicalCount = Get-AuthorityConsumerWorkflowCanonicalCount -Text ("jobs:`n" + [string]$job.text) -CanonicalRelativePath $CanonicalRelativePath
        $reportExempt = (Test-AuthorityConsumerHeadCheckReport -JobText ([string]$job.text)) -and -not $executableText.Contains($jobExecutableText)
        $release = -not $reportExempt -and (Test-AuthorityConsumerReleaseAffectingCommand -Text $jobExecutableText)
        if ($canonicalCount -gt 0 -or $release) {
            # Conditions/continue-on-error on the authoritative job apply to
            # every command. Step controls apply only to their own command;
            # retention/cleanup after failure must not taint another step.
            $jobHeader = ([regex]::Split([string]$job.text, '(?m)^\s+steps\s*:'))[0]
            if (Test-AuthorityConsumerFailureSuppression -Text $jobHeader) {
                throw "BLOCK: release-affecting workflow '$WorkflowPath' suppresses canonical or release failure propagation in job '$($job.id)'."
            }
            foreach ($step in @(Get-AuthorityConsumerWorkflowExecutableSteps -Text ([string]$job.text))) {
                $authoritativeStep = (Test-AuthorityConsumerCanonicalInvocation -Text ([string]$step.executableText) -CanonicalRelativePath $CanonicalRelativePath) -gt 0 -or
                    (([string]$step.executableText -match '(?m)^\s*&\s*\$trustedValidator\b') -and $canonicalCount -gt 0) -or
                    (-not $reportExempt -and (Test-AuthorityConsumerReleaseAffectingCommand -Text ([string]$step.executableText)))
                if ($authoritativeStep -and (Test-AuthorityConsumerFailureSuppression -Text ([string]$step.text))) {
                    throw "BLOCK: release-affecting workflow '$WorkflowPath' suppresses canonical or release failure propagation in an authoritative step of job '$($job.id)'."
                }
            }
        }
        if ($canonicalCount -gt 0) { $canonicalJobs += $job }
        if ($release) { $releaseJobs += $job }
    }
    if ($releaseJobs.Count -eq 0) { return }
    if ($canonicalJobs.Count -ne 1) {
        throw "BLOCK: release-affecting workflow '$WorkflowPath' must structurally bind its release job to exactly one canonical job."
    }

    $canonicalJob = $canonicalJobs[0]
    foreach ($releaseJob in $releaseJobs) {
        Assert-AuthorityConsumerSameStepReleaseSuccess `
            -WorkflowPath $WorkflowPath `
            -JobText ([string]$releaseJob.text) `
            -CanonicalRelativePath $CanonicalRelativePath `
            -JobId ([string]$releaseJob.id)
        $releaseExecutableText = Get-AuthorityConsumerExecutableText -Text ([string]$releaseJob.text)
        if ($releaseJob.id -ceq $canonicalJob.id) {
            $verifiedDynamic = (Get-AuthorityConsumerVerifiedDynamicCanonicalCount -Text ("jobs:`n" + [string]$releaseJob.text) -CanonicalRelativePath $CanonicalRelativePath) -gt 0
            $canonicalMatch = Get-AuthorityConsumerCanonicalCommandMatch -Text $releaseExecutableText -CanonicalRelativePath $CanonicalRelativePath -VerifiedDynamic:$verifiedDynamic
            $releaseMatch = Get-AuthorityConsumerReleaseAffectingMatch -Text $releaseExecutableText
            if (-not $canonicalMatch.Success -or -not $releaseMatch.Success -or $releaseMatch.Index -lt $canonicalMatch.Index) {
                throw "BLOCK: release-affecting workflow '$WorkflowPath' must run the canonical validator before its release command in job '$($releaseJob.id)'."
            }
        }
        elseif (-not (Test-AuthorityConsumerJobNeedsCanonical -JobText ([string]$releaseJob.text) -CanonicalJobId ([string]$canonicalJob.id))) {
            throw "BLOCK: release-affecting workflow '$WorkflowPath' release job '$($releaseJob.id)' must depend on canonical job '$($canonicalJob.id)'."
        }
    }
}

function Assert-AuthorityConsumerEntryPointContract {
    param(
        [Parameter(Mandatory = $true)][string] $RepositoryRoot,
        [Parameter(Mandatory = $true)][string] $CanonicalValidatorPath,
        [Parameter(Mandatory = $true)] $Policy
    )

    $contract = Get-AuthorityRequiredProperty -Object $Policy -Name 'entryPointContract' -Context 'Consumer entry-point contract'
    Assert-AuthorityEntryPointPolicy -Contract $contract

    $rootItem = Get-Item -Force -LiteralPath $RepositoryRoot -ErrorAction Stop
    if (-not $rootItem.PSIsContainer -or ($rootItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw 'BLOCK: consumer entry-point contract requires a non-reparse repository root.'
    }
    $rootFull = [System.IO.Path]::GetFullPath($rootItem.FullName)
    $authorityRepositoryRoot = [System.IO.Path]::GetFullPath((Split-Path -Parent $PSScriptRoot))
    $isAuthorityRepository = Test-AuthorityPathEqual -Left $rootFull -Right $authorityRepositoryRoot
    $canonicalRelative = $CanonicalValidatorPath.Replace('\', '/')
    while ($canonicalRelative.StartsWith('./', [System.StringComparison]::Ordinal)) {
        $canonicalRelative = $canonicalRelative.Substring(2)
    }
    if ([string]::IsNullOrWhiteSpace($canonicalRelative) -or
        [System.IO.Path]::IsPathRooted($CanonicalValidatorPath) -or
        $canonicalRelative -match '(^|/)\.\.(?:/|$)' -or
        $canonicalRelative -match '(^|/)\.(?:/|$)' -or
        $canonicalRelative -match '^[A-Za-z]:' -or
        $canonicalRelative -match '//') {
        throw 'BLOCK: consumer entry-point contract has an unsafe canonical validator path.'
    }
    $canonicalFull = [System.IO.Path]::GetFullPath((Join-Path $rootFull ($canonicalRelative -replace '/', [System.IO.Path]::DirectorySeparatorChar)))
    [void](Assert-AuthorityPathWithinRoot -Path $canonicalFull -Root $rootFull -Context 'Consumer canonical validator')
    $canonicalItem = Get-Item -Force -LiteralPath $canonicalFull -ErrorAction Stop
    if ($canonicalItem.PSIsContainer -or ($canonicalItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw 'BLOCK: consumer entry-point contract canonical validator must be a non-reparse regular file.'
    }

    $authorityRolePaths = @($contract.authorityWorkflowRoles | ForEach-Object { ([string]$_.path).Replace('\', '/') })
    $eventOwners = @{}
    $workflowRoot = Join-Path $rootFull '.github/workflows'
    $workflowFiles = @()
    if (Test-Path -LiteralPath $workflowRoot -PathType Container) {
        $workflowRootItem = Get-Item -Force -LiteralPath $workflowRoot -ErrorAction Stop
        if (($workflowRootItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw 'BLOCK: consumer entry-point workflow inventory encountered a reparse-point directory.'
        }
        $workflowFiles = @(Get-ChildItem -Force -LiteralPath $workflowRoot -File -ErrorAction Stop |
            Where-Object { $_.Extension -in @('.yml', '.yaml') } | Sort-Object FullName)
    }
    foreach ($workflowFile in $workflowFiles) {
        if (($workflowFile.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw "BLOCK: consumer entry-point workflow '$($workflowFile.FullName)' is a reparse point."
        }
        $relativePath = $workflowFile.FullName.Substring($rootFull.Length).TrimStart(
            [System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar
        ).Replace([System.IO.Path]::DirectorySeparatorChar, '/')
        if ($isAuthorityRepository -and $authorityRolePaths -contains $relativePath) { continue }
        $text = [System.IO.File]::ReadAllText($workflowFile.FullName)
        $executableText = Get-AuthorityConsumerExecutableText -Text $text
        $canonicalCount = Get-AuthorityConsumerWorkflowCanonicalCount -Text $text -CanonicalRelativePath $canonicalRelative
        $nonCanonical = Test-AuthorityConsumerWorkflowNonCanonicalValidationCommand -Text $text -CanonicalRelativePath $canonicalRelative
        $compatibility = $canonicalCount -eq 0 -and (Test-AuthorityConsumerCompatibilityLane `
            -Text $text `
            -ExecutableText $executableText `
            -CanonicalRelativePath $canonicalRelative)
        $compatibilityDeclared = Test-AuthorityConsumerCompatibilityMarker -Text $text
        $releaseAffecting = Test-AuthorityConsumerReleaseAffectingCommand -Text (Get-AuthorityConsumerWorkflowReleaseExecutableText -Text $text)
        if (($releaseAffecting -or $canonicalCount -gt 0) -and [bool]$contract.releaseAffectingSurfaces.requiresFailurePropagation) {
            Assert-AuthorityConsumerReleaseFailurePropagation `
                -WorkflowPath $relativePath `
                -Text $text `
                -CanonicalRelativePath $canonicalRelative
        }
        if ($compatibilityDeclared -and $canonicalCount -eq 0 -and -not $compatibility) {
            throw "BLOCK: compatibility workflow '$relativePath' must depend on the canonical result and only mirror its status."
        }
        if ($nonCanonical) {
            if ($compatibility) {
                throw "BLOCK: compatibility workflow '$relativePath' executes an independent validation command; compatibility lanes may only mirror the canonical result."
            }
            throw "BLOCK: consumer entry-point contract found an alternate or non-canonical validation command in workflow '$relativePath'."
        }
        if ($compatibility -and $releaseAffecting) {
            throw "BLOCK: compatibility workflow '$relativePath' must not publish, deploy, or otherwise act as a release gate."
        }
        if ($releaseAffecting -and $canonicalCount -ne 1) {
            throw "BLOCK: release-affecting workflow '$relativePath' must execute the canonical validator exactly once."
        }
        if ($canonicalCount -gt 1) {
            throw "BLOCK: consumer entry-point contract found duplicate canonical executions in workflow '$relativePath'."
        }
        $candidates = @(Get-AuthorityConsumerWorkflowEvents -Text $text)
        if ($canonicalCount -gt 0) {
            if (@($candidates | Where-Object { [string]$_.Event -ceq '__unsupported__' }).Count -gt 0) {
                throw "BLOCK: consumer entry-point contract found an unsupported or unbound trigger in workflow '$relativePath'."
            }
            foreach ($candidate in $candidates) {
                $triggerName = [string]$candidate.Event
                if ($triggerName -ceq 'pull_request_target' -and
                    (Get-AuthorityConsumerVerifiedDynamicCanonicalCount -Text $text -CanonicalRelativePath $canonicalRelative) -eq 1) {
                    # A proven base-owned supervisor validates the PR head as
                    # data. It is the same logical PR candidate key, so two
                    # PR trigger adapters cannot create a second execution.
                    $triggerName = 'pull_request'
                }
                if ($triggerName -notin @('pull_request', 'push', 'workflow_dispatch')) {
                    throw "BLOCK: consumer entry-point contract found unsupported trigger '$triggerName' in workflow '$relativePath'."
                }
                $candidateKey = if ([string]$candidate.Event -ceq 'pull_request_target' -and $triggerName -ceq 'pull_request') { 'pull_request' } else { [string]$candidate.CandidateKey }
                if ($eventOwners.ContainsKey($candidateKey)) {
                    throw "BLOCK: consumer entry-point contract found duplicate canonical execution for event/candidate '$candidateKey' in '$relativePath' and '$($eventOwners[$candidateKey])'."
                }
                $eventOwners[$candidateKey] = $relativePath
            }
        }
    }

    foreach ($hookRootRelative in @($contract.releaseAffectingSurfaces.hookRoots)) {
        $hookRoot = Join-Path $rootFull ([string]$hookRootRelative -replace '/', [System.IO.Path]::DirectorySeparatorChar)
        if (-not (Test-Path -LiteralPath $hookRoot -PathType Container)) { continue }
        $hookRootItem = Get-Item -Force -LiteralPath $hookRoot -ErrorAction Stop
        if (($hookRootItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw "BLOCK: consumer entry-point hook inventory root '$hookRootRelative' is a reparse point."
        }
        $hookFiles = @(Get-ChildItem -Force -LiteralPath $hookRoot -File -Recurse -ErrorAction Stop |
            Where-Object {
                -not ([string]$hookRootRelative -ceq '.git/hooks' -and
                    $_.Name.EndsWith('.sample', [System.StringComparison]::OrdinalIgnoreCase))
            })
        foreach ($hookFile in $hookFiles) {
            if (($hookFile.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                throw "BLOCK: consumer entry-point hook '$($hookFile.FullName)' is a reparse point."
            }
            $hookText = [System.IO.File]::ReadAllText($hookFile.FullName)
            $hookExecutableText = Get-AuthorityConsumerScriptText -Text $hookText
            $hookCanonicalCount = Test-AuthorityConsumerCanonicalInvocation -Text $hookExecutableText -CanonicalRelativePath $canonicalRelative
            $hookReleaseAffecting = Test-AuthorityConsumerReleaseAffectingCommand -Text $hookExecutableText
            if (Test-AuthorityConsumerOpaqueReleaseHelper -Text $hookExecutableText) {
                throw "BLOCK: release-affecting hook '$($hookFile.FullName)' invokes an opaque local release helper; inspect the helper or fail closed."
            }
            if ($hookReleaseAffecting -and [bool]$contract.releaseAffectingSurfaces.requiresFailurePropagation -and
                (Test-AuthorityConsumerFailureSuppression -Text $hookText)) {
                throw "BLOCK: release-affecting hook '$($hookFile.FullName)' suppresses canonical or release failure propagation."
            }
            if ($hookReleaseAffecting -and $hookCanonicalCount -ne 1) {
                throw "BLOCK: consumer entry-point contract found a release-affecting hook that does not execute the canonical validator exactly once: '$hookFile'."
            }
            if ((Test-AuthorityConsumerNonCanonicalValidationCommand -Text $hookExecutableText -CanonicalRelativePath $canonicalRelative) -or
                $hookCanonicalCount -eq 0 -and $hookExecutableText -match '(?im)\b(?:validate|validation|test|pester|pytest|lint|scan|gate)\b') {
                throw "BLOCK: consumer entry-point contract found a hook that bypasses the canonical validator: '$hookFile'."
            }
            if ($hookCanonicalCount -gt 1) {
                throw "BLOCK: consumer entry-point contract found duplicate canonical executions in hook '$hookFile'."
            }
        }
    }

    foreach ($publicRelativePath in @($contract.releaseAffectingSurfaces.publicCommandFiles)) {
        $publicPath = Join-Path $rootFull ([string]$publicRelativePath -replace '/', [System.IO.Path]::DirectorySeparatorChar)
        if (-not (Test-Path -LiteralPath $publicPath -PathType Leaf)) { continue }
        $publicItem = Get-Item -Force -LiteralPath $publicPath -ErrorAction Stop
        if (($publicItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw "BLOCK: consumer entry-point public command '$publicRelativePath' is a reparse point."
        }
        $publicText = [System.IO.File]::ReadAllText($publicPath)
        Assert-AuthorityConsumerPublicCommandDocumentation `
            -Text $publicText `
            -PublicRelativePath $publicRelativePath `
            -CanonicalRelativePath $canonicalRelative `
            -RequiresFailurePropagation ([bool]$contract.releaseAffectingSurfaces.requiresFailurePropagation)
    }

    return $true
}

function Invoke-AuthorityExternalCommand {
    param(
        [Parameter(Mandatory = $true)][string] $Command,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][string[]] $Arguments,
        [Parameter(Mandatory = $true)][string] $Context,
        [Parameter(Mandatory = $true)][string] $DiagnosticRoot
    )

    if (-not (Test-Path -LiteralPath $Command -PathType Leaf)) {
        throw "$Context executable is missing: $Command"
    }
    $runtime=Import-AuthorityPlatformRuntime
    $environment=[Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    foreach($entry in [Environment]::GetEnvironmentVariables().GetEnumerator()){$environment[[string]$entry.Key]=[string]$entry.Value}
    $result=& $runtime.ExportedCommands['Invoke-PlatformPreparationCommand'] -Command $Command -Arguments $Arguments -Environment $environment -WorkingDirectory $DiagnosticRoot -TimeoutMilliseconds 900000
    if($result.exitCode -ne 0){throw "$Context exited with code $($result.exitCode).`nSTDOUT:`n$($result.stdout)`nSTDERR:`n$($result.stderr)"}
    return $result.stdout.TrimEnd("`r","`n")
}

function Get-AuthorityLauncherDigest {
    param([Parameter(Mandatory = $true)] $Launcher)

    $lines = @('launcherType=validation-launcher-v1')
    foreach ($name in @('kind', 'shimPath', 'shimSha256', 'payloadPath', 'payloadSha256', 'runtimePath', 'runtimeSha256')) {
        $propertyValue = Get-AuthorityProperty -Object $Launcher -Name $name
        $value = if ($null -eq $propertyValue) { 'null' } else { [string]$propertyValue }
        $lines += "$name=$value"
    }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        return ([System.BitConverter]::ToString(
            $sha.ComputeHash((New-Object System.Text.UTF8Encoding($false)).GetBytes(($lines -join "`n") + "`n"))
        ) -replace '-', '').ToLowerInvariant()
    }
    finally { $sha.Dispose() }
}

function Get-AuthoritySkillSpectorApprovedSources {
    $authorityRoot = Split-Path -Parent $PSScriptRoot
    $toolchain = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $authorityRoot 'docs/standards/validation-toolchain.json') | ConvertFrom-Json
    $registryPath = Join-Path $authorityRoot ([string]$toolchain.tools.skillspector.approvedSources)
    return & {
        param([string]$ResolverPath,[string]$ApprovedSourcesPath)
        . $ResolverPath -ValidatePolicyOnly | Out-Null
        Get-SkillSpectorApprovedSources -Path $ApprovedSourcesPath
    } (Join-Path $PSScriptRoot 'Resolve-StandardValidationTool.ps1') $registryPath
}

function Assert-AuthorityLauncherReceipt {
    param(
        [Parameter(Mandatory = $true)] $Receipt,
        [Parameter(Mandatory = $true)][string] $ToolName,
        [Parameter(Mandatory = $true)][string] $InstallRoot,
        [Parameter(Mandatory = $true)][string] $ExecutablePath,
        [Parameter(Mandatory = $true)][string] $Context
    )

    $launcher = Get-AuthorityRequiredProperty -Object $Receipt -Name 'launcher' -Context $Context
    $expectedNames = @('kind', 'shimPath', 'shimSha256', 'payloadPath', 'payloadSha256', 'runtimePath', 'runtimeSha256')
    Assert-AuthorityJsonPropertySet -Object $launcher -Expected $expectedNames -Context "$Context launcher"
    $kind = Get-AuthorityRequiredProperty -Object $launcher -Name 'kind' -Context "$Context launcher"
    if ($kind -isnot [string] -or [string]$kind -notin @('direct-executable', 'windows-cmd-shim', 'unix-node-shim', 'skillspector-python')) {
        throw "$Context launcher kind is not approved."
    }
    if ($kind -ceq 'direct-executable') {
        foreach ($name in @('shimPath', 'shimSha256', 'payloadPath', 'payloadSha256', 'runtimePath', 'runtimeSha256')) {
            if ($null -ne (Get-AuthorityProperty -Object $launcher -Name $name)) {
                throw "$Context direct executable launcher must not declare shim, payload, or runtime files."
            }
        }
        return
    }
    if ($ToolName -cne 'skill-tools' -and -not ($ToolName -ceq 'skillspector' -and $kind -ceq 'skillspector-python')) { throw "$Context package shim is only approved for skill-tools." }
    $windowsShim = $kind -ceq 'windows-cmd-shim'
    if ($kind -cne 'skillspector-python' -and $windowsShim -ne ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT)) {
        throw "$Context launcher kind does not match the execution platform."
    }
    $shimPath = Assert-AuthorityLauncherFileIdentity `
        -PathValue (Get-AuthorityRequiredProperty -Object $launcher -Name 'shimPath' -Context "$Context launcher") `
        -Sha256Value (Get-AuthorityRequiredProperty -Object $launcher -Name 'shimSha256' -Context "$Context launcher") `
        -InstallRoot $InstallRoot `
        -AllowUnixSymlink ($kind -ceq 'unix-node-shim') `
        -Context "$Context launcher shim"
    $payloadPath = Assert-AuthorityFileIdentity `
        -PathValue (Get-AuthorityRequiredProperty -Object $launcher -Name 'payloadPath' -Context "$Context launcher") `
        -Sha256Value (Get-AuthorityRequiredProperty -Object $launcher -Name 'payloadSha256' -Context "$Context launcher") `
        -Context "$Context launcher payload"
    $runtimePath = Assert-AuthorityFileIdentity `
        -PathValue (Get-AuthorityRequiredProperty -Object $launcher -Name 'runtimePath' -Context "$Context launcher") `
        -Sha256Value (Get-AuthorityRequiredProperty -Object $launcher -Name 'runtimeSha256' -Context "$Context launcher") `
        -Context "$Context launcher runtime"
    $comparison = if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
    if (-not [string]::Equals($shimPath, [IO.Path]::GetFullPath($ExecutablePath), $comparison)) {
        throw "$Context launcher shim does not match the executable path."
    }
    Assert-AuthorityPathWithinRoot -Path $shimPath -Root $InstallRoot -Context "$Context launcher shim"
    Assert-AuthorityPathWithinRoot -Path $payloadPath -Root $InstallRoot -Context "$Context launcher payload"
    if ($kind -ceq 'unix-node-shim') {
        $shimItem = Get-Item -Force -LiteralPath $shimPath -ErrorAction Stop
        if (($shimItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -eq 0) {
            throw "$Context Unix package launcher must be a symbolic link to its payload."
        }
        [void](Get-AuthoritySafeUnixSymlinkEntry -Item $shimItem -Root $InstallRoot)
        $shimTarget = Get-AuthoritySymlinkTarget -Item $shimItem
        $resolvedShimTarget = if ([IO.Path]::IsPathRooted($shimTarget)) {
            [IO.Path]::GetFullPath($shimTarget)
        }
        else {
            [IO.Path]::GetFullPath((Join-Path ([IO.Path]::GetDirectoryName($shimPath)) $shimTarget))
        }
        if (-not [string]::Equals($resolvedShimTarget, $payloadPath, $comparison)) {
            throw "$Context Unix package launcher does not target its bound payload."
        }
    }
    if ($kind -ceq 'skillspector-python') {
        $approvedEntry = (Get-AuthoritySkillSpectorApprovedSources).activeEntry
        $expectedRuntime = Join-Path ([IO.Path]::GetDirectoryName($ExecutablePath)) $(if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) { 'python.exe' } else { 'python' })
        if ($payloadPath -cne $shimPath -or $runtimePath -cne $expectedRuntime -or
            [string]$launcher.payloadSha256 -cne [string]$launcher.shimSha256 -or
            [string]$Receipt.consoleEntryPoint -cne [string]$approvedEntry.consoleEntryPoint) { throw 'SkillSpector native launcher does not bind the approved installed entry point and runtime.' }
        Assert-AuthorityPathWithinRoot -Path $runtimePath -Root $InstallRoot -Context 'SkillSpector runtime'
        return
    }
    if ([IO.Path]::GetFileName($runtimePath).ToLowerInvariant() -notin @('node', 'node.exe', 'nodejs', 'nodejs.exe')) {
        throw "$Context launcher runtime is not the approved Node runtime."
    }
}

function Assert-InstalledAuthorityToolReceipt {
    param(
        [Parameter(Mandatory = $true)] $Receipt,
        [Parameter(Mandatory = $true)][string] $ToolName,
        [Parameter(Mandatory = $true)][string] $ExpectedSource,
        [Parameter(Mandatory = $true)][string] $InstallRoot,
        [string] $ExpectedRunId
    )

    if (-not [string]::IsNullOrWhiteSpace($ExpectedRunId)) {
        Assert-AuthorityRunReceiptContext -Receipt $Receipt -ExpectedRunId $ExpectedRunId -Context "$ToolName receipt" | Out-Null
    }

    $schemaVersion = Get-AuthorityRequiredProperty -Object $Receipt -Name 'schemaVersion' -Context "$ToolName receipt"
    if (($schemaVersion -isnot [int] -and $schemaVersion -isnot [long]) -or [int64]$schemaVersion -ne 1) {
        throw "$ToolName receipt has an unsupported schemaVersion."
    }
    if ((Get-AuthorityProperty -Object $Receipt -Name 'toolName') -isnot [string] -or
        [string](Get-AuthorityProperty -Object $Receipt -Name 'toolName') -cne $ToolName) {
        throw "$ToolName receipt has the wrong tool identity."
    }
    if ((Get-AuthorityProperty -Object $Receipt -Name 'source') -isnot [string] -or
        [string](Get-AuthorityProperty -Object $Receipt -Name 'source') -cne $ExpectedSource) {
        throw "$ToolName receipt has an unapproved source."
    }
    $expectedChannel = if ($ToolName -ceq 'skillspector') { 'approved-source-registry' } else { 'latest-stable' }
    Assert-AuthorityExactString -Value (Get-AuthorityRequiredProperty -Object $Receipt -Name 'channel' -Context "$ToolName receipt") -Expected $expectedChannel -Context "$ToolName receipt channel"
    if ((Get-AuthorityProperty -Object $Receipt -Name 'frozenForRun') -isnot [bool] -or
        -not [bool](Get-AuthorityProperty -Object $Receipt -Name 'frozenForRun')) {
        throw "$ToolName receipt is not frozen at its approved channel for this run."
    }
    foreach ($name in @('resolvedVersion', 'resolvedIdentity', 'identityKind')) {
        $value = Get-AuthorityProperty -Object $Receipt -Name $name
        if ($value -isnot [string] -or [string]::IsNullOrWhiteSpace([string]$value)) {
            throw "$ToolName receipt is missing $name."
        }
    }
    if ($ToolName -ceq 'skillspector') {
        $registry = Get-AuthoritySkillSpectorApprovedSources
        $approvedSourceId = Get-AuthorityRequiredProperty -Object $Receipt -Name 'approvedSourceId' -Context 'skillspector receipt'
        $parserCorrection = Get-AuthorityRequiredProperty -Object $Receipt -Name 'parserCorrection' -Context 'skillspector receipt'
        if ([string]$approvedSourceId -cne [string]$registry.active) { throw 'SkillSpector receipt does not name the active approved source entry.' }
        $entryProperty = @($registry.entries.PSObject.Properties | Where-Object { $_.Name -ceq [string]$approvedSourceId })
        if ($entryProperty.Count -ne 1) { throw 'SkillSpector receipt names an unknown approved source entry.' }
        $entry = $entryProperty[0].Value
        $consoleEntryPoint = Get-AuthorityProperty -Object $Receipt -Name 'consoleEntryPoint'
        $identityPrefix = 'github:NVIDIA/SkillSpector@' + [string]$entry.releaseTag + '#commit=' + [string]$entry.releaseCommit + '#asset=sha256:' + [string]$entry.wheelSha256 + '#'
        if ($consoleEntryPoint -isnot [string] -or
            [string]$consoleEntryPoint -cne [string]$entry.consoleEntryPoint -or
            [string]$Receipt.resolvedVersion -cne [string]$entry.version -or
            [string]$parserCorrection -cne [string]$entry.parserCorrection -or
            -not ([string]$Receipt.resolvedIdentity).StartsWith($identityPrefix, [StringComparison]::Ordinal)) {
            throw 'SkillSpector receipt does not match its approved source entry.'
        }
    }

    $toolInstallRoot = Get-AuthorityProperty -Object $Receipt -Name 'installRoot'
    if ($toolInstallRoot -isnot [string] -or [string]::IsNullOrWhiteSpace([string]$toolInstallRoot) -or
        -not (Test-Path -LiteralPath ([string]$toolInstallRoot) -PathType Container)) {
        throw "$ToolName receipt is missing its persistent install root."
    }
    Assert-AuthorityPathWithinRoot -Path ([string]$toolInstallRoot) -Root $InstallRoot -Context "$ToolName install root"

    $launcherValue = Get-AuthorityProperty -Object $Receipt -Name 'launcher'
    $allowUnixLauncherSymlink = [Environment]::OSVersion.Platform -eq [PlatformID]::Unix -and
        $ToolName -ceq 'skill-tools' -and [string]$launcherValue.kind -ceq 'unix-node-shim'
    $executablePath = Assert-AuthorityLauncherFileIdentity `
        -PathValue (Get-AuthorityProperty -Object $Receipt -Name 'executablePath') `
        -Sha256Value (Get-AuthorityProperty -Object $Receipt -Name 'executableSha256') `
        -InstallRoot ([string]$toolInstallRoot) `
        -AllowUnixSymlink $allowUnixLauncherSymlink `
        -Context "$ToolName executable"
    Assert-AuthorityPathWithinRoot -Path $executablePath -Root ([string]$toolInstallRoot) -Context "$ToolName executable"

    Assert-AuthoritySha256 `
        -Value (Get-AuthorityRequiredProperty -Object $Receipt -Name 'installedClosureSha256' -Context "$ToolName receipt") `
        -Context "$ToolName installed closure"
    $actualInstalledClosure = Get-AuthorityDirectoryClosureSha256 -Path ([string]$toolInstallRoot)
    if ($actualInstalledClosure -cne [string]$Receipt.installedClosureSha256) {
        throw "$ToolName installed closure changed after resolution."
    }
    Assert-AuthorityLauncherReceipt `
        -Receipt $Receipt `
        -ToolName $ToolName `
        -InstallRoot ([string]$toolInstallRoot) `
        -ExecutablePath $executablePath `
        -Context "$ToolName receipt"
    Assert-AuthoritySha256 -Value (Get-AuthorityRequiredProperty -Object $Receipt -Name 'launcherDigestSha256' -Context "$ToolName receipt") -Context "$ToolName launcher digest"
    if ([string]$Receipt.launcherDigestSha256 -cne (Get-AuthorityLauncherDigest -Launcher $Receipt.launcher)) {
        throw "$ToolName launcher metadata changed after resolution."
    }

    Assert-AuthoritySha256 `
        -Value (Get-AuthorityProperty -Object $Receipt -Name 'dependencyClosureSha256') `
        -Context "$ToolName dependency closure"
    $closure = Get-AuthorityProperty -Object $Receipt -Name 'dependencyClosure'
    if ($closure -isnot [array] -or @($closure).Count -le 0) {
        throw "$ToolName receipt does not contain a dependency/install closure."
    }

    return $executablePath
}

function Assert-AuthoritySkillValidatorRuntimeReceipt {
    param(
        [Parameter(Mandatory = $true)] $Receipt,
        [Parameter(Mandatory = $true)][string] $GoCommandPath,
        [Parameter(Mandatory = $true)][string] $ExpectedGoRuntimeVersion,
        [Parameter(Mandatory = $true)][string] $Context
    )

    $receiptGoPath = Get-AuthorityRequiredProperty -Object $Receipt -Name 'goRuntimePath' -Context $Context
    $receiptGoSha256 = Get-AuthorityRequiredProperty -Object $Receipt -Name 'goRuntimeSha256' -Context $Context
    $validatedGoPath = Assert-AuthorityFileIdentity `
        -PathValue $receiptGoPath `
        -Sha256Value $receiptGoSha256 `
        -Context "$Context Go runtime"
    $pathComparison = if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
        [StringComparison]::OrdinalIgnoreCase
    }
    else {
        [StringComparison]::Ordinal
    }
    if (-not [string]::Equals(
        [IO.Path]::GetFullPath($validatedGoPath),
        [IO.Path]::GetFullPath($GoCommandPath),
        $pathComparison
    )) {
        throw "$Context Go runtime path does not match the setup-resolved executable."
    }

    $versionOutput = Get-AuthorityRequiredProperty -Object $Receipt -Name 'goRuntimeVersionOutput' -Context $Context
    if ($versionOutput -isnot [array] -or @($versionOutput).Count -ne 1) {
        throw "$Context Go runtime version output must contain exactly one line."
    }
    $versionMatch = [regex]::Match(
        [string]@($versionOutput)[0],
        '^go version go(?<version>[0-9]+\.[0-9]+\.[0-9]+) (?<os>[^\s]+)/(?<architecture>[^\s]+)$'
    )
    if (-not $versionMatch.Success -or
        [string]$versionMatch.Groups['version'].Value -cne $ExpectedGoRuntimeVersion) {
        throw "$Context Go runtime version output is not the expected stable runtime."
    }
    $receiptVersion = Get-AuthorityRequiredProperty -Object $Receipt -Name 'goRuntimeVersion' -Context $Context
    $receiptOs = Get-AuthorityRequiredProperty -Object $Receipt -Name 'goRuntimeOs' -Context $Context
    $receiptArchitecture = Get-AuthorityRequiredProperty -Object $Receipt -Name 'goRuntimeArchitecture' -Context $Context
    if ($receiptVersion -isnot [string] -or [string]$receiptVersion -cne $ExpectedGoRuntimeVersion -or
        $receiptOs -isnot [string] -or [string]$receiptOs -cne [string]$versionMatch.Groups['os'].Value -or
        $receiptArchitecture -isnot [string] -or [string]$receiptArchitecture -cne [string]$versionMatch.Groups['architecture'].Value) {
        throw "$Context Go runtime identity does not match its exact version output."
    }
    return $validatedGoPath
}

function Assert-AuthorityPolicyReceipt {
    param(
        [Parameter(Mandatory = $true)] $Receipt,
        [string] $ExpectedRunId
    )

    if (-not [string]::IsNullOrWhiteSpace($ExpectedRunId)) {
        Assert-AuthorityRunReceiptContext -Receipt $Receipt -ExpectedRunId $ExpectedRunId -Context 'Validation policy receipt' | Out-Null
    }

    $schemaVersion = Get-AuthorityRequiredProperty -Object $Receipt -Name 'schemaVersion' -Context 'Validation policy receipt'
    if (($schemaVersion -isnot [int] -and $schemaVersion -isnot [long]) -or [int64]$schemaVersion -ne 1) {
        throw 'Canonical validation policy receipt has an unsupported schemaVersion.'
    }
    Assert-AuthorityExactString `
        -Value (Get-AuthorityRequiredProperty -Object $Receipt -Name 'policy' -Context 'Validation policy receipt') `
        -Expected 'latest-stable-per-validation-run' `
        -Context 'Validation policy receipt policy'
    $sourceTrust = Get-AuthorityRequiredProperty -Object $Receipt -Name 'sourceTrust' -Context 'Validation policy receipt'
    Assert-AuthorityExactString `
        -Value (Get-AuthorityRequiredProperty -Object $sourceTrust -Name 'enforcement' -Context 'Validation policy sourceTrust') `
        -Expected 'exact-approved-source' `
        -Context 'Validation policy sourceTrust enforcement'
    Assert-AuthorityExactString `
        -Value (Get-AuthorityRequiredProperty -Object $Receipt -Name 'trustedGoRuntimeVersion' -Context 'Validation policy receipt') `
        -Expected 'latest-stable' `
        -Context 'Validation policy receipt Go runtime rule'
    $failClosed = Get-AuthorityRequiredProperty -Object $sourceTrust -Name 'failClosedOnMismatch' -Context 'Validation policy sourceTrust'
    $recordIdentity = Get-AuthorityRequiredProperty -Object $Receipt -Name 'recordResolvedIdentityWhenAvailable' -Context 'Validation policy receipt'
    if ($failClosed -isnot [bool] -or -not [bool]$failClosed -or
        $recordIdentity -isnot [bool] -or -not [bool]$recordIdentity) {
        throw 'Canonical validation policy receipt is incomplete or untrusted.'
    }
}

function Assert-AuthorityPesterResult {
    param(
        [Parameter(Mandatory = $true)] $Result,
        [int] $PesterMajorVersion = 6
    )

    if ($null -eq $Result) { throw 'Pester did not return a result object.' }
    $total = Get-AuthorityRequiredProperty -Object $Result -Name 'TotalCount' -Context 'Pester result'
    $passed = Get-AuthorityRequiredProperty -Object $Result -Name 'PassedCount' -Context 'Pester result'
    $failed = Get-AuthorityRequiredProperty -Object $Result -Name 'FailedCount' -Context 'Pester result'
    foreach ($entry in @(
        @{ Name='TotalCount'; Value=$total },
        @{ Name='PassedCount'; Value=$passed },
        @{ Name='FailedCount'; Value=$failed }
    )) {
        Assert-AuthorityNonNegativeInteger -Value $entry.Value -Context "Pester $($entry.Name)"
    }
    if ([int64]$total -eq 0) {
        throw 'Pester discovered zero authority tests.'
    }
    if ([int64]$failed -ne 0 -or [int64]$passed -ne [int64]$total) {
        throw "Pester authority tests did not all pass. Total=$total Passed=$passed Failed=$failed."
    }
    if ($PesterMajorVersion -ge 5) {
        Assert-AuthorityExactString `
            -Value (Get-AuthorityRequiredProperty -Object $Result -Name 'Result' -Context 'Pester result') `
            -Expected 'Passed' `
            -Context 'Pester result status'
    }

    $requiredZeroCounts = if ($PesterMajorVersion -ge 5) {
        @('FailedBlocksCount', 'FailedContainersCount', 'SkippedCount', 'NotRunCount', 'InconclusiveCount')
    }
    else {
        @('SkippedCount', 'PendingCount', 'InconclusiveCount')
    }
    foreach ($name in $requiredZeroCounts) {
        $value = Get-AuthorityRequiredProperty -Object $Result -Name $name -Context 'Pester result'
        Assert-AuthorityNonNegativeInteger -Value $value -Context "Pester $name"
        if ([int64]$value -ne 0) {
            throw "Pester reported $name=$value."
        }
    }

    foreach ($name in @('FailedBlocksCount', 'FailedContainersCount', 'SkippedCount', 'NotRunCount', 'PendingCount', 'InconclusiveCount')) {
        if ($name -in $requiredZeroCounts) { continue }
        $property = $Result.PSObject.Properties[$name]
        if ($null -eq $property) { continue }
        Assert-AuthorityNonNegativeInteger -Value $property.Value -Context "Pester $name"
        if ([int64]$property.Value -ne 0) { throw "Pester reported $name=$($property.Value)." }
    }
    $errorsProperty = $Result.PSObject.Properties['Errors']
    if ($null -ne $errorsProperty) {
        $errors = $errorsProperty.Value
        if ($errors -isnot [array]) { throw 'Pester Errors must be an array when present.' }
        if (@($errors).Count -ne 0) { throw "Pester reported $(@($errors).Count) discovery/container errors." }
    }
}

function Test-AuthorityPathEqual {
    param(
        [Parameter(Mandatory = $true)][string] $Left,
        [Parameter(Mandatory = $true)][string] $Right
    )

    $comparison = if ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT) {
        [System.StringComparison]::OrdinalIgnoreCase
    }
    else { [System.StringComparison]::Ordinal }
    return [string]::Equals(
        [System.IO.Path]::GetFullPath($Left),
        [System.IO.Path]::GetFullPath($Right),
        $comparison
    )
}

function Assert-AuthorityExactPathInventory {
    param(
        [Parameter(Mandatory = $true)] $Value,
        [Parameter(Mandatory = $true)][string[]] $Expected,
        [Parameter(Mandatory = $true)][string] $Context
    )

    $observed = @($Value)
    if ($Value -isnot [array] -or $observed.Count -ne $Expected.Count) {
        throw "$Context does not match the exact expected inventory."
    }
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach ($path in $observed) {
        if ($path -isnot [string] -or [string]::IsNullOrWhiteSpace($path) -or -not $seen.Add([string]$path)) {
            throw "$Context contains a duplicate or malformed path."
        }
    }
    foreach ($path in $Expected) {
        if (-not $seen.Contains([string]$path)) { throw "$Context is missing '$path'." }
    }
    return $true
}

function Assert-AuthorityExactComponentInventory {
    param(
        [Parameter(Mandatory = $true)] $Value,
        [Parameter(Mandatory = $true)] $Expected,
        [Parameter(Mandatory = $true)][string] $Context
    )

    $observed = @($Value)
    $expectedEntries = @($Expected)
    if ($Value -isnot [array] -or $observed.Count -ne $expectedEntries.Count) {
        throw "$Context does not match the exact expected component inventory."
    }
    $observedByPath = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
    foreach ($component in $observed) {
        if ($null -eq $component -or $null -eq $component.PSObject -or
            $component.path -isnot [string] -or $component.sha256 -isnot [string] -or
            $observedByPath.ContainsKey([string]$component.path)) {
            throw "$Context contains a duplicate or malformed component entry."
        }
        $observedByPath.Add([string]$component.path, [string]$component.sha256)
        Assert-AuthoritySha256 -Value $component.sha256 -Context "$Context '$($component.path)'"
    }
    foreach ($expectedComponent in $expectedEntries) {
        $expectedPath = [string]$expectedComponent.path
        $expectedHash = [string]$expectedComponent.sha256
        if (-not $observedByPath.ContainsKey($expectedPath) -or
            [string]$observedByPath[$expectedPath] -cne $expectedHash) {
            throw "$Context does not contain expected identity for '$expectedPath'."
        }
    }
    return $true
}

function Assert-AuthorityComponentInventoryFiles {
    param(
        [Parameter(Mandatory = $true)] $Inventory,
        [Parameter(Mandatory = $true)][string] $Root,
        [Parameter(Mandatory = $true)][string] $Context
    )

    foreach ($component in @($Inventory)) {
        $relative = [string](Get-AuthorityRequiredProperty -Object $component -Name 'path' -Context $Context)
        $expectedHash = [string](Get-AuthorityRequiredProperty -Object $component -Name 'sha256' -Context "$Context '$relative'")
        $fullPath = Join-Path $Root ($relative -replace '/', [System.IO.Path]::DirectorySeparatorChar)
        [void](Assert-AuthorityPathWithinRoot -Path $fullPath -Root $Root -Context "$Context '$relative'")
        if (-not (Test-Path -LiteralPath $fullPath -PathType Leaf)) {
            throw "$Context component '$relative' is missing."
        }
        $actualHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $fullPath).Hash.ToLowerInvariant()
        if ([string]$actualHash -cne $expectedHash) {
            throw "$Context component '$relative' changed after adapter validation."
        }
    }
    return $true
}

function Resolve-AuthorityReportedFilePath {
    param(
        [Parameter(Mandatory = $true)] $Value,
        [Parameter(Mandatory = $true)][string] $FixtureRoot,
        [Parameter(Mandatory = $true)][string[]] $ExpectedInventoryPaths,
        [Parameter(Mandatory = $true)][string] $Context
    )

    if ($Value -isnot [string] -or [string]::IsNullOrWhiteSpace($Value)) {
        throw "$Context must be a non-empty path string."
    }
    $candidate = [string]$Value
    if ($candidate -cmatch '^file:') {
        $uri = $null
        if (-not [Uri]::TryCreate($candidate, [UriKind]::Absolute, [ref]$uri) -or -not $uri.IsFile) {
            throw "$Context must be a local fixture path."
        }
        $candidate = $uri.LocalPath
    }
    elseif (-not [System.IO.Path]::IsPathRooted($candidate) -and $candidate -cmatch '^[a-zA-Z][a-zA-Z0-9+.-]*:') {
        throw "$Context must be a local fixture path."
    }
    if (-not [System.IO.Path]::IsPathRooted($candidate)) {
        $candidate = Join-Path $FixtureRoot $candidate
    }
    $fullPath = [System.IO.Path]::GetFullPath($candidate)
    Assert-AuthorityPathWithinRoot -Path $fullPath -Root $FixtureRoot -Context $Context
    foreach ($relativePath in $ExpectedInventoryPaths) {
        if (Test-AuthorityPathEqual -Left $fullPath -Right (Join-Path $FixtureRoot $relativePath)) {
            return $fullPath
        }
    }
    throw "$Context does not identify a file in the controlled fixture inventory: $fullPath"
}

function Get-AuthorityReportedInventoryPath {
    param(
        [Parameter(Mandatory = $true)] $Value,
        [Parameter(Mandatory = $true)][string] $FixtureRoot,
        [Parameter(Mandatory = $true)][string[]] $ExpectedInventoryPaths,
        [Parameter(Mandatory = $true)][string] $Context
    )

    $fullPath = Resolve-AuthorityReportedFilePath `
        -Value $Value `
        -FixtureRoot $FixtureRoot `
        -ExpectedInventoryPaths $ExpectedInventoryPaths `
        -Context $Context
    foreach ($relativePath in $ExpectedInventoryPaths) {
        if (Test-AuthorityPathEqual -Left $fullPath -Right (Join-Path $FixtureRoot $relativePath)) {
            return [string]$relativePath
        }
    }
    throw "$Context does not identify a file in the controlled fixture inventory."
}

function Assert-AuthoritySkillValidatorTokenCounts {
    param(
        [Parameter(Mandatory = $true)] $Report,
        [Parameter(Mandatory = $true)][string] $FixtureRoot,
        [Parameter(Mandatory = $true)][string[]] $ExpectedInventoryPaths,
        [Parameter(Mandatory = $true)][string[]] $ExpectedTokenPaths,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][string[]] $ExpectedOtherTokenPaths
    )

    # Upstream excludes scripts from token accounting while still checking
    # their structure and reachability. The controlled caller supplies the
    # known token-eligible paths for each native table; input hashes separately
    # bind every file, including resources omitted from token accounting.
    [void](Get-AuthorityRequiredProperty -Object $Report -Name 'token_counts' -Context 'skill-validator token accounting')
    $expectedByTable = @{ token_counts=$ExpectedTokenPaths; other_token_counts=$ExpectedOtherTokenPaths }
    $expectedPaths = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach ($path in @($ExpectedTokenPaths) + @($ExpectedOtherTokenPaths)) {
        if ($ExpectedInventoryPaths -cnotcontains $path -or -not $expectedPaths.Add($path)) {
            throw 'skill-validator token-accounted inventory must contain distinct controlled input paths.'
        }
    }
    if ($ExpectedTokenPaths -cnotcontains 'SKILL.md') {
        throw 'skill-validator token-accounted inventory must include the SKILL.md body.'
    }
    $tokenPaths = New-Object 'System.Collections.Generic.List[string]'
    foreach ($envelopeName in @('token_counts', 'other_token_counts')) {
        $expectedTablePaths = @($expectedByTable[$envelopeName])
        $envelopeProperty = $Report.PSObject.Properties[$envelopeName]
        if ($null -eq $envelopeProperty) {
            if ($expectedTablePaths.Count -gt 0) {
                throw "skill-validator $envelopeName token-accounted inventory is missing."
            }
            continue
        }
        $envelope = $envelopeProperty.Value
        if ($envelope -isnot [pscustomobject]) {
            throw "skill-validator $envelopeName token accounting must be an object."
        }
        $files = Get-AuthorityRequiredProperty -Object $envelope -Name 'files' -Context "skill-validator $envelopeName token accounting"
        $total = Get-AuthorityRequiredProperty -Object $envelope -Name 'total' -Context "skill-validator $envelopeName token accounting"
        if ($files -isnot [array] -and $files -isnot [pscustomobject]) {
            throw "skill-validator $envelopeName token accounting files must be a non-empty array."
        }
        $fileEntries = @($files)
        if ($fileEntries.Count -le 0) {
            throw "skill-validator $envelopeName token accounting files must be a non-empty array."
        }
        Assert-AuthorityNonNegativeInteger -Value $total -Context "skill-validator $envelopeName token total"
        [int64]$sum = 0
        $tablePaths = New-Object 'System.Collections.Generic.List[string]'
        foreach ($entry in $fileEntries) {
            if ($entry -isnot [pscustomobject]) {
                throw "skill-validator $envelopeName token entries must be structured objects."
            }
            $file = Get-AuthorityRequiredProperty -Object $entry -Name 'file' -Context "skill-validator $envelopeName token entry"
            $tokens = Get-AuthorityRequiredProperty -Object $entry -Name 'tokens' -Context "skill-validator $envelopeName token entry"
            Assert-AuthorityNonNegativeInteger -Value $tokens -Context "skill-validator $envelopeName token count"
            [int64]$sum += [int64]$tokens
            if ($file -isnot [string] -or [string]::IsNullOrWhiteSpace($file)) {
                throw "skill-validator $envelopeName token entry file must be a non-empty string."
            }
            if ([string]$file -ceq 'SKILL.md body') {
                $reportedPath = 'SKILL.md'
            }
            else {
                $reportedPath = Get-AuthorityReportedInventoryPath `
                    -Value $file `
                    -FixtureRoot $FixtureRoot `
                    -ExpectedInventoryPaths $ExpectedInventoryPaths `
                    -Context "skill-validator $envelopeName token entry file"
            }
            if (-not $tokenPaths.Contains($reportedPath)) {
                [void]$tokenPaths.Add($reportedPath)
                [void]$tablePaths.Add($reportedPath)
            }
            else {
                throw "skill-validator token accounting contains duplicate file '$reportedPath'."
            }
        }
        if ($sum -ne [int64]$total) {
            throw "skill-validator $envelopeName token total does not equal the sum of its file token counts."
        }
        if ($expectedTablePaths.Count -eq 0) {
            throw "skill-validator $envelopeName token-accounted inventory contains unexpected files."
        }
        Assert-AuthorityExactPathInventory -Value @($tablePaths.ToArray()) -Expected $expectedTablePaths `
            -Context "skill-validator $envelopeName token-accounted inventory" | Out-Null
    }
}

function Assert-AuthorityToolInputInventory {
    param(
        [Parameter(Mandatory = $true)] $Envelope,
        [Parameter(Mandatory = $true)][ValidateSet('skill-validator', 'skill-tools')][string] $ExpectedToolName,
        [Parameter(Mandatory = $true)][string] $ExpectedFixtureRoot,
        [Parameter(Mandatory = $true)][string[]] $ExpectedInventoryPaths
    )

    if ($null -eq $Envelope -or $null -eq $Envelope.PSObject) {
        throw "$ExpectedToolName coverage envelope is missing."
    }
    $propertyNames = @($Envelope.PSObject.Properties | ForEach-Object { [string]$_.Name })
    $expectedPropertyNames = @('schemaVersion', 'toolName', 'coverageMode', 'root', 'files')
    if ($propertyNames.Count -ne $expectedPropertyNames.Count) {
        throw "$ExpectedToolName coverage envelope has an unexpected property set."
    }
    foreach ($name in $expectedPropertyNames) {
        if ($propertyNames -cnotcontains $name) {
            throw "$ExpectedToolName coverage envelope is missing '$name'."
        }
    }

    $schemaVersion = Get-AuthorityRequiredProperty -Object $Envelope -Name 'schemaVersion' -Context "$ExpectedToolName coverage envelope"
    $toolName = Get-AuthorityRequiredProperty -Object $Envelope -Name 'toolName' -Context "$ExpectedToolName coverage envelope"
    $coverageMode = Get-AuthorityRequiredProperty -Object $Envelope -Name 'coverageMode' -Context "$ExpectedToolName coverage envelope"
    $root = Get-AuthorityRequiredProperty -Object $Envelope -Name 'root' -Context "$ExpectedToolName coverage envelope"
    $files = Get-AuthorityRequiredProperty -Object $Envelope -Name 'files' -Context "$ExpectedToolName coverage envelope"
    if (($schemaVersion -isnot [int] -and $schemaVersion -isnot [long]) -or [int64]$schemaVersion -ne 1 -or
        $toolName -isnot [string] -or [string]$toolName -cne $ExpectedToolName -or
        $coverageMode -isnot [string] -or [string]$coverageMode -cne 'authority-input-inventory' -or
        $root -isnot [string] -or -not (Test-AuthorityPathEqual -Left $root -Right $ExpectedFixtureRoot) -or
        $files -isnot [array] -or @($files).Count -le 0) {
        throw "$ExpectedToolName coverage envelope is not bound to the expected tool and fixture root."
    }

    $inputRootItem = Get-Item -LiteralPath $ExpectedFixtureRoot -Force -ErrorAction Stop
    if (-not $inputRootItem.PSIsContainer -or ($inputRootItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw "$ExpectedToolName coverage envelope requires a regular input directory."
    }
    $inputRoot = $inputRootItem.FullName.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
    $directories = New-Object 'System.Collections.Generic.Queue[string]'
    $directories.Enqueue($inputRoot)
    $actualPaths = New-Object 'System.Collections.Generic.List[string]'
    while ($directories.Count -gt 0) {
        foreach ($item in @(Get-ChildItem -LiteralPath $directories.Dequeue() -Force -ErrorAction Stop)) {
            if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
                throw "$ExpectedToolName coverage envelope input contains a link or reparse point."
            }
            if ($item.PSIsContainer) { $directories.Enqueue($item.FullName) }
            else {
                $relative = $item.FullName.Substring($inputRoot.Length + 1).Replace([IO.Path]::DirectorySeparatorChar, '/')
                [void]$actualPaths.Add($relative)
            }
        }
    }
    Assert-AuthorityExactPathInventory -Value $actualPaths.ToArray() -Expected $ExpectedInventoryPaths -Context "$ExpectedToolName coverage envelope on-disk input" | Out-Null

    $observedPaths = New-Object 'System.Collections.Generic.List[string]'
    foreach ($entry in @($files)) {
        if ($entry -isnot [pscustomobject]) {
            throw "$ExpectedToolName coverage envelope file entries must be structured objects."
        }
        $entryProperties = @($entry.PSObject.Properties | ForEach-Object { [string]$_.Name })
        if ($entryProperties.Count -ne 2 -or $entryProperties -cnotcontains 'path' -or $entryProperties -cnotcontains 'sha256') {
            throw "$ExpectedToolName coverage envelope file has an unexpected property set."
        }
        $path = Get-AuthorityRequiredProperty -Object $entry -Name 'path' -Context "$ExpectedToolName coverage envelope file"
        $sha256 = Get-AuthorityRequiredProperty -Object $entry -Name 'sha256' -Context "$ExpectedToolName coverage envelope file"
        if ($path -isnot [string] -or [string]::IsNullOrWhiteSpace([string]$path)) {
            throw "$ExpectedToolName coverage envelope file path must be a non-empty string."
        }
        Assert-AuthoritySha256 -Value $sha256 -Context "$ExpectedToolName coverage envelope file hash"
        $reportedPath = Get-AuthorityReportedInventoryPath `
            -Value $path `
            -FixtureRoot $ExpectedFixtureRoot `
            -ExpectedInventoryPaths $ExpectedInventoryPaths `
            -Context "$ExpectedToolName coverage envelope file path"
        if (-not $observedPaths.Contains($reportedPath)) {
            [void]$observedPaths.Add($reportedPath)
        }
        else {
            throw "$ExpectedToolName coverage envelope contains duplicate file '$reportedPath'."
        }
        $actualPath = Join-Path $ExpectedFixtureRoot $reportedPath
        $actualHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $actualPath).Hash.ToLowerInvariant()
        if ($actualHash -cne [string]$sha256) {
            throw "$ExpectedToolName coverage envelope file '$reportedPath' changed after the tool run."
        }
    }
    Assert-AuthorityExactPathInventory `
        -Value $observedPaths.ToArray() `
        -Expected $ExpectedInventoryPaths `
        -Context "$ExpectedToolName coverage envelope" | Out-Null
    return $true
}

function Assert-AuthoritySkillToolsCoverageEnvelope {
    param(
        [Parameter(Mandatory = $true)] $Envelope,
        [Parameter(Mandatory = $true)][string] $ExpectedFixtureRoot,
        [Parameter(Mandatory = $true)][string[]] $ExpectedInventoryPaths
    )

    Assert-AuthorityToolInputInventory `
        -Envelope $Envelope `
        -ExpectedToolName 'skill-tools' `
        -ExpectedFixtureRoot $ExpectedFixtureRoot `
        -ExpectedInventoryPaths $ExpectedInventoryPaths
}

function Assert-AuthoritySkillSpectorReport {
    param(
        [Parameter(Mandatory = $true)] $Report,
        [Parameter(Mandatory = $true)][string] $ExpectedFixtureRoot,
        [Parameter(Mandatory = $true)][string] $ExpectedSkillId,
        [Parameter(Mandatory = $true)][string[]] $ExpectedInventoryPaths
    )

    $executionSuccessful = Get-AuthorityProperty -Object $Report -Name 'execution_successful'
    $completeness = Get-AuthorityProperty -Object $Report -Name 'analysis_completeness'
    $completenessExecutionSuccessful = Get-AuthorityProperty -Object $completeness -Name 'execution_successful'
    $isComplete = Get-AuthorityProperty -Object $completeness -Name 'is_complete'
    $status = Get-AuthorityProperty -Object $completeness -Name 'status'
    $coveragePercent = Get-AuthorityProperty -Object $completeness -Name 'coverage_percent'
    $coverageIsNumeric = (
        $coveragePercent -is [byte] -or $coveragePercent -is [sbyte] -or
        $coveragePercent -is [int16] -or $coveragePercent -is [uint16] -or
        $coveragePercent -is [int] -or $coveragePercent -is [uint32] -or
        $coveragePercent -is [long] -or $coveragePercent -is [uint64] -or
        $coveragePercent -is [single] -or $coveragePercent -is [double] -or
        $coveragePercent -is [decimal]
    )
    if ($executionSuccessful -isnot [bool] -or -not $executionSuccessful -or
        $completenessExecutionSuccessful -isnot [bool] -or -not $completenessExecutionSuccessful -or
        $isComplete -isnot [bool] -or -not $isComplete -or
        $status -isnot [string] -or $status -cne 'complete' -or
        -not $coverageIsNumeric -or $coveragePercent -ne 100) {
        throw 'SkillSpector static scan was unsuccessful or incomplete.'
    }
    foreach ($name in @('ledger_exceptions', 'scope_exclusions', 'limitations')) {
        $items = Get-AuthorityProperty -Object $completeness -Name $name
        if ($items -isnot [array] -or @($items).Count -ne 0) {
            throw "SkillSpector analysis_completeness.$name must be an empty array."
        }
    }
    $issues = Get-AuthorityProperty -Object $Report -Name 'issues'
    $riskAssessment = Get-AuthorityProperty -Object $Report -Name 'risk_assessment'
    $recommendation = Get-AuthorityProperty -Object $riskAssessment -Name 'recommendation'
    if ($issues -isnot [array] -or @($issues).Count -ne 0 -or
        $recommendation -isnot [string] -or $recommendation -cne 'SAFE') {
        throw 'SkillSpector controlled fixture must have an empty issues[] array and a SAFE recommendation.'
    }

    $skill = Get-AuthorityProperty -Object $Report -Name 'skill'
    $skillName = Get-AuthorityProperty -Object $skill -Name 'name'
    $skillSource = Get-AuthorityProperty -Object $skill -Name 'source'
    if ($skillName -isnot [string] -or $skillName -cne $ExpectedSkillId -or
        $skillSource -isnot [string] -or [string]::IsNullOrWhiteSpace($skillSource) -or
        -not (Test-AuthorityPathEqual -Left $skillSource -Right $ExpectedFixtureRoot)) {
        throw 'SkillSpector report is not bound to the controlled fixture identity and source path.'
    }

    $components = Get-AuthorityProperty -Object $Report -Name 'components'
    if ($components -isnot [array] -or @($components).Count -ne $ExpectedInventoryPaths.Count) {
        throw 'SkillSpector components do not match the exact controlled fixture inventory.'
    }
    $observedPaths = @()
    foreach ($component in @($components)) {
        if ($component -isnot [pscustomobject]) {
            throw 'SkillSpector components do not match the exact controlled fixture inventory.'
        }
        $componentPath = Get-AuthorityProperty -Object $component -Name 'path'
        if ($componentPath -isnot [string] -or
            -not ($ExpectedInventoryPaths -ccontains [string]$componentPath) -or
            $observedPaths -ccontains [string]$componentPath) {
            throw 'SkillSpector components do not match the exact controlled fixture inventory.'
        }
        $observedPaths += [string]$componentPath
    }
    foreach ($expectedPath in $ExpectedInventoryPaths) {
        if ($observedPaths -cnotcontains $expectedPath) {
            throw 'SkillSpector components do not match the exact controlled fixture inventory.'
        }
    }
}

function Assert-AuthoritySkillValidatorReport {
    param(
        [Parameter(Mandatory = $true)] $Report,
        [Parameter(Mandatory = $true)][string] $ExpectedFixtureRoot,
        [Parameter(Mandatory = $true)][string[]] $ExpectedInventoryPaths,
        [Parameter(Mandatory = $true)][string[]] $ExpectedTokenPaths,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][string[]] $ExpectedOtherTokenPaths
    )

    $skillDirectory = Get-AuthorityProperty -Object $Report -Name 'skill_dir'
    $passed = Get-AuthorityProperty -Object $Report -Name 'passed'
    $errors = Get-AuthorityProperty -Object $Report -Name 'errors'
    $warnings = Get-AuthorityProperty -Object $Report -Name 'warnings'
    $results = Get-AuthorityProperty -Object $Report -Name 'results'
    if ($skillDirectory -isnot [string] -or [string]::IsNullOrWhiteSpace($skillDirectory) -or
        -not (Test-AuthorityPathEqual -Left $skillDirectory -Right $ExpectedFixtureRoot) -or
        $passed -isnot [bool] -or -not $passed -or
        ($errors -isnot [int] -and $errors -isnot [long]) -or [int64]$errors -ne 0 -or
        ($warnings -isnot [int] -and $warnings -isnot [long]) -or [int64]$warnings -ne 0 -or
        $results -isnot [array] -or @($results).Count -le 0) {
        throw 'skill-validator did not produce a clean, non-empty package validation report.'
    }
    foreach ($result in @($results)) {
        if ($result -isnot [pscustomobject]) {
            throw 'skill-validator result entries must be structured validation objects.'
        }
        $level = Get-AuthorityProperty -Object $result -Name 'level'
        $category = Get-AuthorityProperty -Object $result -Name 'category'
        $message = Get-AuthorityProperty -Object $result -Name 'message'
        if ($level -isnot [string] -or $level -cnotin @('pass', 'info', 'warning', 'error') -or
            $level -in @('warning', 'error') -or
            $category -isnot [string] -or [string]::IsNullOrWhiteSpace($category) -or
            $message -isnot [string] -or [string]::IsNullOrWhiteSpace($message)) {
            throw 'skill-validator result entries do not describe a clean controlled fixture.'
        }
        $fileProperty = $result.PSObject.Properties['file']
        if ($null -ne $fileProperty) {
            if ($fileProperty.Value -isnot [string] -or [string]::IsNullOrWhiteSpace([string]$fileProperty.Value)) {
                throw 'skill-validator result file must be a non-empty path string when present.'
            }
            [void](Get-AuthorityReportedInventoryPath `
                -Value $fileProperty.Value `
                -FixtureRoot $ExpectedFixtureRoot `
                -ExpectedInventoryPaths $ExpectedInventoryPaths `
                -Context 'skill-validator result file')
        }
        $lineProperty = $result.PSObject.Properties['line']
        if ($null -ne $lineProperty -and
            (($lineProperty.Value -isnot [int] -and $lineProperty.Value -isnot [long]) -or [int64]$lineProperty.Value -le 0)) {
            throw 'skill-validator result line must be a positive integer when present.'
        }
    }
    Assert-AuthoritySkillValidatorTokenCounts `
        -Report $Report `
        -FixtureRoot $ExpectedFixtureRoot `
        -ExpectedInventoryPaths $ExpectedInventoryPaths `
        -ExpectedTokenPaths $ExpectedTokenPaths `
        -ExpectedOtherTokenPaths $ExpectedOtherTokenPaths
}

function Assert-AuthoritySkillToolsSarifReport {
    param(
        [Parameter(Mandatory = $true)] $Report,
        [Parameter(Mandatory = $true)][string] $ExpectedFixtureRoot,
        [Parameter(Mandatory = $true)][string[]] $ExpectedInventoryPaths,
        [Parameter(Mandatory = $true)] $CoverageEnvelope
    )

    Assert-AuthoritySkillToolsCoverageEnvelope `
        -Envelope $CoverageEnvelope `
        -ExpectedFixtureRoot $ExpectedFixtureRoot `
        -ExpectedInventoryPaths $ExpectedInventoryPaths | Out-Null

    $version = Get-AuthorityProperty -Object $Report -Name 'version'
    $runs = Get-AuthorityProperty -Object $Report -Name 'runs'
    if ($version -isnot [string] -or $version -cne '2.1.0' -or
        $runs -isnot [array] -or @($runs).Count -ne 1) {
        throw 'skill-tools did not produce a non-empty SARIF 2.1.0 report.'
    }
    $reportedPaths = New-Object 'System.Collections.Generic.List[string]'
    foreach ($run in @($runs)) {
        $tool = Get-AuthorityProperty -Object $run -Name 'tool'
        $driver = Get-AuthorityProperty -Object $tool -Name 'driver'
        $driverName = Get-AuthorityProperty -Object $driver -Name 'name'
        $rules = Get-AuthorityProperty -Object $driver -Name 'rules'
        $results = Get-AuthorityProperty -Object $run -Name 'results'
        if ($driverName -isnot [string] -or $driverName -cne 'skill-tools' -or
            $rules -isnot [array] -or @($rules).Count -le 0 -or
            $results -isnot [array] -or @($results).Count -le 0) {
            throw 'skill-tools SARIF report is incomplete or contains an error-level result.'
        }
        $ruleById = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::Ordinal)
        foreach ($rule in @($rules)) {
            if ($rule -isnot [pscustomobject]) {
                throw 'skill-tools SARIF rule metadata is incomplete or malformed.'
            }
            $ruleId = Get-AuthorityProperty -Object $rule -Name 'id'
            if ($ruleId -isnot [string] -or [string]::IsNullOrWhiteSpace($ruleId) -or $ruleById.ContainsKey($ruleId)) {
                throw 'skill-tools SARIF rule metadata is incomplete or malformed.'
            }
            $ruleById.Add($ruleId, $rule)
        }
        foreach ($result in @($results)) {
            if ($result -isnot [pscustomobject]) {
                throw 'skill-tools SARIF report is incomplete or contains an error-level result.'
            }
            $ruleId = Get-AuthorityProperty -Object $result -Name 'ruleId'
            if ($ruleId -isnot [string] -or [string]::IsNullOrWhiteSpace($ruleId) -or -not $ruleById.ContainsKey($ruleId)) {
                throw 'skill-tools SARIF result references an unknown or malformed ruleId.'
            }
            $levelProperty = $result.PSObject.Properties['level']
            if ($null -ne $levelProperty) {
                $effectiveLevel = $levelProperty.Value
            }
            else {
                $defaultConfiguration = Get-AuthorityProperty -Object $ruleById[$ruleId] -Name 'defaultConfiguration'
                if ($defaultConfiguration -isnot [pscustomobject] -or
                    $null -eq $defaultConfiguration.PSObject.Properties['level']) {
                    throw 'skill-tools SARIF result without level requires an exact rule defaultConfiguration.level.'
                }
                $effectiveLevel = $defaultConfiguration.PSObject.Properties['level'].Value
            }
            if ($effectiveLevel -isnot [string] -or
                $effectiveLevel -cnotin @('none', 'note', 'warning', 'error') -or
                $effectiveLevel -ceq 'error') {
                throw 'skill-tools SARIF report is incomplete or contains an error-level result.'
            }
            $message = Get-AuthorityProperty -Object $result -Name 'message'
            $messageText = Get-AuthorityProperty -Object $message -Name 'text'
            $locations = Get-AuthorityProperty -Object $result -Name 'locations'
            if ($messageText -isnot [string] -or [string]::IsNullOrWhiteSpace($messageText) -or
                $locations -isnot [array] -or @($locations).Count -le 0) {
                throw 'skill-tools SARIF result is missing its message or controlled fixture location.'
            }
            foreach ($location in @($locations)) {
                $physicalLocation = Get-AuthorityProperty -Object $location -Name 'physicalLocation'
                $artifactLocation = Get-AuthorityProperty -Object $physicalLocation -Name 'artifactLocation'
                $uri = Get-AuthorityProperty -Object $artifactLocation -Name 'uri'
                $reportedPath = Get-AuthorityReportedInventoryPath `
                    -Value $uri `
                    -FixtureRoot $ExpectedFixtureRoot `
                    -ExpectedInventoryPaths $ExpectedInventoryPaths `
                    -Context 'skill-tools SARIF artifact location'
                if (-not $reportedPaths.Contains($reportedPath)) { [void]$reportedPaths.Add($reportedPath) }
            }
        }
    }
    if ($reportedPaths.Count -le 0) {
        throw 'skill-tools SARIF report did not contain a controlled fixture diagnostic location.'
    }
}

function Get-AuthorityComponentInventorySha256 {
    param([Parameter(Mandatory = $true)] $Inventory)

    $canonical = (@($Inventory | ForEach-Object { "$($_.path)`t$($_.sha256)`n" }) -join '')
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        return ([System.BitConverter]::ToString(
            $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($canonical))
        ) -replace '-', '').ToLowerInvariant()
    }
    finally {
        $sha.Dispose()
    }
}

function Get-AuthorityCandidateCommit {
    param(
        [Parameter(Mandatory = $true)][string] $RepositoryRoot,
        [AllowEmptyString()][string] $ExpectedCommit = [string]$env:GITHUB_SHA
    )

    $git = Get-Command git -CommandType Application -ErrorAction Stop | Select-Object -First 1
    $gitPathValue = if ($null -ne $git.PSObject.Properties['Path']) { [string]$git.Path } else { [string]$git.Source }
    if ([string]::IsNullOrWhiteSpace($gitPathValue) -or -not [System.IO.Path]::IsPathRooted($gitPathValue)) {
        throw 'Authority gate could not resolve Git to an absolute application path.'
    }
    $gitPath = [System.IO.Path]::GetFullPath($gitPathValue)
    $gitInfo = New-Object System.Diagnostics.ProcessStartInfo
    $gitInfo.FileName = $gitPath
    $gitInfo.Arguments = 'rev-parse HEAD'
    $gitInfo.WorkingDirectory = [System.IO.Path]::GetFullPath($RepositoryRoot)
    $gitInfo.UseShellExecute = $false
    $gitInfo.CreateNoWindow = $true
    $gitInfo.RedirectStandardOutput = $true
    $gitInfo.RedirectStandardError = $true
    $gitProcess = New-Object System.Diagnostics.Process
    $gitProcess.StartInfo = $gitInfo
    try {
        if (-not $gitProcess.Start()) {
            throw 'Authority gate could not start Git to bind checkout HEAD.'
        }
        $candidateText = $gitProcess.StandardOutput.ReadToEnd()
        $gitErrorText = $gitProcess.StandardError.ReadToEnd()
        $gitProcess.WaitForExit()
        $gitExitCode = $gitProcess.ExitCode
    }
    finally {
        $gitProcess.Dispose()
    }
    $candidateLine = @($candidateText -split '[\r\n]+' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -First 1)
    $candidateCommit = if ($candidateLine.Count -eq 0) { '' } else { ([string]$candidateLine[0]).Trim() }
    if ($gitExitCode -ne 0 -or $candidateCommit -cnotmatch '^[0-9a-f]{40}$') {
        $candidateLength = if ($null -eq $candidateText) { 0 } else { ([string]$candidateText).Length }
        $gitErrorSummary = if ([string]::IsNullOrWhiteSpace($gitErrorText)) { '<empty>' } else { ([string]$gitErrorText).Trim() }
        throw "Authority gate could not bind its candidate commit to checkout HEAD (Git exit code $gitExitCode; stdout length $candidateLength; stderr: $gitErrorSummary)."
    }
    if (-not [string]::IsNullOrWhiteSpace($ExpectedCommit)) {
        if ($ExpectedCommit -cnotmatch '^[0-9a-f]{40}$') {
            throw 'GITHUB_SHA must be a lowercase full commit SHA when present.'
        }
        if ($ExpectedCommit -cne $candidateCommit) {
            throw "GITHUB_SHA '$ExpectedCommit' does not match checkout HEAD '$candidateCommit'."
        }
    }
    return $candidateCommit
}

function Assert-AuthorityFixtureContract {
    param(
        [Parameter(Mandatory = $true)][string] $FixtureRoot,
        [Parameter(Mandatory = $true)][string] $ExpectedSkillId
    )

    if ($ExpectedSkillId -cnotmatch '^[a-z0-9]+(?:-[a-z0-9]+)*$') {
        throw "Authority fixture Skill ID '$ExpectedSkillId' is invalid."
    }
    $skillPath = Join-Path $FixtureRoot 'SKILL.md'
    $metadataPath = Join-Path $FixtureRoot 'agents/openai.yaml'
    foreach ($path in @($skillPath, $metadataPath)) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            throw "Authority fixture is missing required file: $path"
        }
    }

    $skillText = [IO.File]::ReadAllText($skillPath).Replace("`r`n", "`n").Replace("`r", "`n")
    if ($skillText -notmatch '(?s)^---\n(?<frontmatter>.*?)\n---\n(?<body>.+)$') {
        throw 'Authority fixture SKILL.md must contain closed YAML frontmatter and a non-empty body.'
    }
    $frontmatter = $Matches.frontmatter
    $body = $Matches.body
    $frontmatterValues = @{}
    foreach ($line in $frontmatter.Split("`n")) {
        if ($line -notmatch '^(?<key>[a-z][a-z-]*): (?<value>\S.*)$') {
            throw "Authority fixture SKILL.md has unsupported frontmatter syntax: '$line'."
        }
        $key = [string]$Matches.key
        if ($key -cnotin @('name', 'description') -or $frontmatterValues.ContainsKey($key)) {
            throw "Authority fixture SKILL.md has unsupported or duplicate frontmatter key '$key'."
        }
        $frontmatterValues[$key] = [string]$Matches.value
    }
    if ($frontmatterValues.Count -ne 2 -or
        [string]$frontmatterValues.name -cne $ExpectedSkillId -or
        [string]::IsNullOrWhiteSpace([string]$frontmatterValues.description) -or
        [string]::IsNullOrWhiteSpace($body)) {
        throw 'Authority fixture SKILL.md metadata or body is incomplete.'
    }

    $metadataText = [IO.File]::ReadAllText($metadataPath).Replace("`r`n", "`n").Replace("`r", "`n").TrimEnd("`n")
    $metadataLines = $metadataText.Split("`n")
    if ($metadataLines.Count -ne 4 -or $metadataLines[0] -cne 'interface:') {
        throw 'Authority fixture agents/openai.yaml must contain one interface mapping.'
    }
    $interface = @{}
    foreach ($line in @($metadataLines | Select-Object -Skip 1)) {
        if ($line -notmatch '^  (?<key>[a-z_]+): (?<jsonString>"(?:[^"\\]|\\.)*")$') {
            throw "Authority fixture agents/openai.yaml requires unquoted keys and double-quoted string values: '$line'."
        }
        $key = [string]$Matches.key
        if ($key -cnotin @('display_name', 'short_description', 'default_prompt') -or $interface.ContainsKey($key)) {
            throw "Authority fixture agents/openai.yaml has unsupported or duplicate interface key '$key'."
        }
        try { $interface[$key] = [string]($Matches.jsonString | ConvertFrom-Json) }
        catch { throw "Authority fixture agents/openai.yaml has an invalid quoted string for '$key'." }
    }
    if ($interface.Count -ne 3 -or [string]::IsNullOrWhiteSpace([string]$interface.display_name)) {
        throw 'Authority fixture agents/openai.yaml is missing required interface fields.'
    }
    $shortDescription = [string]$interface.short_description
    if ($shortDescription.Length -lt 25 -or $shortDescription.Length -gt 64) {
        throw 'Authority fixture interface.short_description must contain 25 to 64 characters.'
    }
    $expectedToken = '$' + $ExpectedSkillId
    if ([string]$interface.default_prompt -cnotmatch ("(?<![a-z0-9-]){0}(?![a-z0-9-])" -f [regex]::Escape($expectedToken))) {
        throw "Authority fixture interface.default_prompt must reference exact token '$expectedToken'."
    }
}

if ($DefineFunctionsOnly) { return }

$authorityEntryBinding = Get-AuthorityEntryPreflight `
    -RunningScriptPath $PSCommandPath `
    -CandidateRoot $CandidateRoot `
    -AuthorityRoot $AuthorityRoot `
    -CandidateRevision $CandidateRevision `
    -AuthorityRevision $AuthorityRevision `
    -EventName $EventName `
    -ResultArtifact $ResultArtifact `
    -AllowDevelopmentContent:$AllowDevelopmentContent

if ($BindingOnly) {
    $bindingDiagnostic = [ordered]@{
        type = 'standard-entry-point-binding-diagnostic'
        binding = $authorityEntryBinding
    }
    ConvertTo-Json -InputObject $bindingDiagnostic -Depth 20 -Compress | Write-Output
    return
}

$repositoryRoot = [System.IO.Path]::GetFullPath((Split-Path -Parent $PSScriptRoot))
$authorityTestPaths = @(Get-AuthorityTestPaths -Root $repositoryRoot)
foreach ($testPath in $authorityTestPaths) {
    $testItem = Get-Item -Force -LiteralPath $testPath -ErrorAction Stop
    if ($testItem.PSIsContainer -or ($testItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw "Authority Pester path must be a regular non-reparse file: $testPath"
    }
}

$pesterModules = @(Get-Module -ListAvailable -Name Pester | Where-Object { $_.Version -eq [version]'4.10.1' })
if ($pesterModules.Count -ne 1) {
    throw "The authority gate requires exactly one installed Pester 4.10.1 module; found $($pesterModules.Count)."
}
$pesterManifestPath = [IO.Path]::GetFullPath((Join-Path ([string]$pesterModules[0].ModuleBase) 'Pester.psd1'))
$authorityRuntime=Import-AuthorityPlatformRuntime
$pesterPreparation=& $authorityRuntime.ExportedCommands['Initialize-PlatformAuthorityPester'] -ModulePath $pesterManifestPath -Executable ([Diagnostics.Process]::GetCurrentProcess().MainModule.FileName)
$pesterManifestPath=$pesterPreparation.modulePath
try {

$candidateRootPath = [IO.Path]::GetFullPath($CandidateRoot)
$authorityRootPath = [IO.Path]::GetFullPath($AuthorityRoot)
$artifactsRootPath = [IO.Path]::GetFullPath($ArtifactsRoot)
$artifactsRootItem = Get-Item -Force -LiteralPath $artifactsRootPath -ErrorAction Stop
if (-not $artifactsRootItem.PSIsContainer -or ($artifactsRootItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
    throw "Authority ArtifactsRoot must be an existing non-reparse directory: $artifactsRootPath"
}
$artifactsPathRoot = [IO.Path]::GetPathRoot($artifactsRootPath)
$artifactsRelativePath = $artifactsRootPath.Substring($artifactsPathRoot.Length)
$artifactsCurrentPath = $artifactsPathRoot
foreach ($artifactsSegment in $artifactsRelativePath.Split([char[]]@('\', '/'), [StringSplitOptions]::RemoveEmptyEntries)) {
    $artifactsCurrentPath = Join-Path $artifactsCurrentPath $artifactsSegment
    $artifactsAncestor = Get-Item -Force -LiteralPath $artifactsCurrentPath -ErrorAction Stop
    if (-not $artifactsAncestor.PSIsContainer -or ($artifactsAncestor.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw "Authority ArtifactsRoot ancestor must be a regular non-reparse directory: $artifactsCurrentPath"
    }
}
$separator = [IO.Path]::DirectorySeparatorChar
$pathComparison = if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
    [StringComparison]::OrdinalIgnoreCase
}
else { [StringComparison]::Ordinal }
$artifactsPrefix = $artifactsRootPath.TrimEnd([char[]]@('\', '/')) + $separator
foreach ($rootPath in @($candidateRootPath, $authorityRootPath)) {
    $rootPrefix = $rootPath.TrimEnd([char[]]@('\', '/')) + $separator
    if ($artifactsRootPath.StartsWith($rootPrefix, $pathComparison) -or $rootPath.StartsWith($artifactsPrefix, $pathComparison) -or
        [string]::Equals($artifactsRootPath, $rootPath, $pathComparison)) {
        throw 'Authority ArtifactsRoot must be separate from the candidate and authority input roots.'
    }
}
$resultRelativePath = [string]$authorityEntryBinding.resultArtifact
$resultPath = [IO.Path]::GetFullPath((Join-Path $artifactsRootPath ($resultRelativePath.Replace('/', [string]$separator))))
if (-not $resultPath.StartsWith($artifactsPrefix, $pathComparison)) {
    throw 'Authority result artifact must remain below the run-owned ArtifactsRoot.'
}
if (Test-Path -LiteralPath $resultPath) {
    throw "Authority result artifact already exists: $resultPath"
}

# Invoke only the retained, ordinary authority checks. External resolvers, receipts,
# package tools, scanners, fixtures, and stage summaries are outside this gate.
$pesterRun=Invoke-AuthorityPesterTests -Runtime $authorityRuntime -Preparation $pesterPreparation -TestPaths $authorityTestPaths -RepositoryRoot $repositoryRoot
$pesterResult=$pesterRun.result
Assert-AuthorityPesterResult -Result $pesterResult -PesterMajorVersion 4
& $authorityRuntime.ExportedCommands['Assert-PlatformAuthorityPester'] -Receipt $pesterPreparation

$bindingParameters = @{
    RunningScriptPath = $PSCommandPath
    CandidateRoot = $CandidateRoot
    AuthorityRoot = $AuthorityRoot
    CandidateRevision = $CandidateRevision
    AuthorityRevision = $AuthorityRevision
    EventName = $EventName
    ResultArtifact = $ResultArtifact
}
if ($AllowDevelopmentContent) { $bindingParameters.AllowDevelopmentContent = $true }
$verifiedBinding = Get-AuthorityEntryPreflight @bindingParameters
$initialBindingJson = ConvertTo-Json -InputObject $authorityEntryBinding -Depth 20 -Compress
$verifiedBindingJson = ConvertTo-Json -InputObject $verifiedBinding -Depth 20 -Compress
if ($initialBindingJson -cne $verifiedBindingJson) {
    throw 'Authority candidate or authority identity and input file hashes changed while the gate ran.'
}

$resultDirectory = Split-Path -Parent $resultPath
$resultParentRelative = [IO.Path]::GetRelativePath($artifactsRootPath, $resultDirectory)
$currentDirectory = $artifactsRootPath
if ($resultParentRelative -cne '.') {
    foreach ($segment in $resultParentRelative.Split([char[]]@('\', '/'), [StringSplitOptions]::RemoveEmptyEntries)) {
        $currentDirectory = Join-Path $currentDirectory $segment
        if (Test-Path -LiteralPath $currentDirectory) {
            $directoryItem = Get-Item -Force -LiteralPath $currentDirectory -ErrorAction Stop
            if (-not $directoryItem.PSIsContainer -or ($directoryItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
                throw "Authority result parent must be a regular non-reparse directory: $currentDirectory"
            }
        }
        else {
            [void](New-Item -ItemType Directory -Path $currentDirectory -ErrorAction Stop)
        }
    }
}
if (Test-Path -LiteralPath $resultPath) {
    throw "Authority result artifact already exists: $resultPath"
}
$temporaryResultPath = Join-Path $resultDirectory ('.' + [IO.Path]::GetFileName($resultPath) + '.' + [guid]::NewGuid().ToString('N') + '.tmp')
$publishedResult = $false
try {
    $authorityResult = [pscustomobject][ordered]@{
        schemaVersion = 1
        status = 'passed'
        executed = $true
        releaseEligible = $false
        binding = $authorityEntryBinding
        checks = @(
            [pscustomobject][ordered]@{
                name = 'Standard v1 authority gate'
                status = 'passed'
                executed = $true
                exitCode = 0
            }
        )
    }
    [void](Assert-StandardEntryPointResult -ExpectedBinding $authorityEntryBinding -Result $authorityResult)
    $resultJson = ConvertTo-Json -InputObject $authorityResult -Depth 20
    $resultBytes = (New-Object Text.UTF8Encoding($false)).GetBytes($resultJson + [Environment]::NewLine)
    $temporaryStream = [IO.File]::Open($temporaryResultPath, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try {
        $temporaryStream.Write($resultBytes, 0, $resultBytes.Length)
        $temporaryStream.Flush($true)
    }
    finally { $temporaryStream.Dispose() }
    [IO.File]::Move($temporaryResultPath, $resultPath, $false)
    $publishedResult = $true
    [void](Assert-StandardEntryPointResult -ExpectedBinding $authorityEntryBinding -ResultPath $resultPath)
}
catch {
    if ($publishedResult -and (Test-Path -LiteralPath $resultPath -PathType Leaf)) {
        Remove-Item -LiteralPath $resultPath -Force -ErrorAction SilentlyContinue
    }
    throw
}
finally {
    if (Test-Path -LiteralPath $temporaryResultPath) {
        Remove-Item -LiteralPath $temporaryResultPath -Force -ErrorAction SilentlyContinue
    }
}

$summary = [ordered]@{
    status = 'passed'
    executed = $true
    releaseEligible = $false
    candidateRevision = $CandidateRevision
    authorityRevision = $AuthorityRevision
    eventName = $EventName
    pesterVersion = '4.10.1'
    processOwnership = $pesterRun.processOwnership
    preparation = $pesterPreparation
    pesterTestPaths = @($authorityTestPaths | ForEach-Object { [IO.Path]::GetRelativePath($repositoryRoot, $_).Replace('\', '/') })
    totalCount = [int]$pesterResult.TotalCount
    passedCount = [int]$pesterResult.PassedCount
    resultPath = $resultPath
}
$summaryJson = ConvertTo-Json -InputObject $summary -Depth 20
Write-Host "Standard authority gate passed. Result: $resultPath"
$summaryJson
} finally {
    [IO.Directory]::Delete($pesterPreparation.rootPath,$true)
}
