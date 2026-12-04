[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string] $CandidateRoot,
    [Parameter(Mandatory = $true)][string] $AdapterPath,
    [Parameter(Mandatory = $true)][string] $ArtifactsRoot,
    [string] $OutputPath,
    [Parameter(Mandatory = $true)][string] $SourceRepository,
    [Parameter(Mandatory = $true)][string] $SourceRevision,
    [Parameter(Mandatory = $true)][string] $BaseRevision,
    [ValidateSet('local', 'pre-push', 'pull_request', 'push', 'workflow_dispatch')]
    [string] $EventName = 'local',
    [string] $CandidateArchivePath,
    [string] $CandidateAcquisitionEvidencePath,
    [string] $CandidateArchiveSha256,
    [string] $SupervisorLaunchBindingPath,
    [string] $RunId,
    [string] $AuthorityRevision,
    [string] $AuthorityArchivePath,
    [string] $AuthoritySnapshotEvidencePath,
    [int] $TimeoutSeconds = 300,
    [string] $CancellationPath,
    [string] $TrustedToolRoot,
    [switch] $AllowDevelopmentContent,
    [switch] $SourceValidation,
    [switch] $DevelopmentHarness,
    [switch] $SemanticTriggered,
    [switch] $SemanticConsent,
    [string] $SemanticProvider,
    [string] $SemanticPurpose,
    [string] $SemanticScope,
    [string] $SemanticEvidencePath,
    [Alias('SemanticRequestPath', 'SemanticV2ConsentRequestPath')]
    [string] $SemanticConsentRequestPath,
    [Alias('SemanticDecisionPath', 'SemanticV2ConsentDecisionPath')]
    [string] $SemanticConsentDecisionPath,
    [Alias('SemanticPublicKey', 'SemanticV2PublicKeyPath')]
    [string] $SemanticPublicKeyPath,
    [Alias('SemanticKeyId', 'SemanticExpectedKeyId', 'SemanticV2KeyId')]
    [string] $SemanticPublicKeyId,
    [string] $AiReviewEvidencePath,
    [string] $HumanApprovalEvidencePath,
    [string] $PublishInstallEvidencePath,
    [string] $PostInstallEvidencePath,
    [switch] $CompleteLifecycle,
    [switch] $SourceMergeExceptionReview,
    [switch] $ProtectedSourceMergeCheck,
    [string] $ProtectedCentralRevision,
    [string] $ProtectedWorkflowRevision,
    [string] $ProtectedAuthorityArchiveSha256,
    [switch] $DefineFunctionsOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($TrustedToolRoot)) {
    $scriptRoot = [string]$PSScriptRoot
    if ([string]::IsNullOrWhiteSpace($scriptRoot)) {
        $scriptPath = [string]$MyInvocation.MyCommand.Path
        if ([string]::IsNullOrWhiteSpace($scriptPath)) {
            throw 'Cannot derive the validation runner script root.'
        }
        $scriptRoot = Split-Path -Parent $scriptPath
    }
    if ($DevelopmentHarness -or $CompleteLifecycle) {
        $TrustedToolRoot = Split-Path -Parent $scriptRoot
    }
    else {
        $TrustedToolRoot = [string]$PSHOME
    }
}

$script:StandardValidationStageDefinitions = @(
    [ordered]@{ order = 1; id = 'controlled-acquisition'; condition = 'always' },
    [ordered]@{ order = 2; id = 'integrity-verification'; condition = 'always' },
    [ordered]@{ order = 3; id = 'package-validation'; condition = 'always' },
    [ordered]@{ order = 4; id = 'skillspector-static'; condition = 'always' },
    [ordered]@{ order = 5; id = 'repository-tests'; condition = 'always' },
    [ordered]@{ order = 6; id = 'conditional-semantic-scan'; condition = 'when-triggered' },
    [ordered]@{ order = 7; id = 'ai-review'; condition = 'lifecycle-evidence' },
    [ordered]@{ order = 8; id = 'human-approval'; condition = 'lifecycle-evidence' },
    [ordered]@{ order = 9; id = 'publish-or-install'; condition = 'approved-release-or-authorized-install' },
    [ordered]@{ order = 10; id = 'post-install-verification'; condition = 'after-install' }
)

$script:StandardValidationExitCodes = [ordered]@{
    PASS = 0
    BLOCKED = 10
    FAILED = 20
    INVALID = 30
    CANCELLED = 40
}
# Full SourceValidation timing stays outside canonical evidence. Ordinary Core
# keeps its established progress stream; function-only imports stay quiet.
# Tests can still exercise the timing helpers explicitly.
$script:StandardValidationTimingStage = 'validation'
$script:StandardValidationClosureTiming = $null
$script:StandardValidationReadObserver = $null
$script:StandardValidationTimingEnabled = [bool]$SourceValidation -and -not [bool]$DefineFunctionsOnly
$script:StandardValidationLastEvent = $null
$script:StandardValidationAuthorityEvidence = $null
$script:StandardValidationLaunchBinding = $null
$script:StandardValidationEvidenceArtifactLedger = New-Object 'System.Collections.Generic.List[object]'
$script:StandardValidationMaxReceiptAgeMinutes = 15
$script:StandardValidationChildOutputQuotaCharacters = 1048576
$script:StandardValidationRepositoryRoot = Split-Path -Parent $PSScriptRoot
$script:StandardValidationAuthorityRepository = 'https://github.com/SyuanTsai/SyuanTsai-AI-Instructions.git'
$script:StandardValidationTrustAnchorDefinitions = [ordered]@{
    supervisor = [ordered]@{
        relativePath = 'docs/standards/trust-anchors/trusted-supervisor-public-key.xml'
        fileName = 'trusted-supervisor-public-key.xml'
        sha256 = '4d550851f43405920156f40c9fc648d99a69dd73efc200f6968d8a837e7fbf27'
        status = 'revoked'
        revokedOn = '2026-11-20'
        revocationReason = 'private key custody unknown'
    }
    humanApproval = [ordered]@{
        relativePath = 'docs/standards/trust-anchors/human-approval-public-key.xml'
        fileName = 'human-approval-public-key.xml'
        sha256 = '1e46153b72d02f3ce2fb26becd449df4f1590d8e5cb441b1954006a5602bbd9b'
        status = 'revoked'
        revokedOn = '2026-11-20'
        revocationReason = 'private key custody unknown'
    }
}
$script:StandardValidationToolRoleByAdapterSlot = [ordered]@{
    packageAdapter = 'package-adapter'
    skillValidator = 'skill-validator'
    skillTools = 'skill-tools'
    staticAnalyzer = 'skillspector'
    repositoryTests = 'pester'
}

function Get-StandardValidationProperty {
    param(
        [Parameter(Mandatory = $true)][AllowNull()] $Object,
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

function Test-StandardValidationSameResolvedPath {
    param(
        [Parameter(Mandatory = $true)][string] $First,
        [Parameter(Mandatory = $true)][string] $Second
    )

    if ([string]::Equals($First, $Second, [StringComparison]::Ordinal)) { return $true }
    if (-not [string]::Equals($First, $Second, [StringComparison]::OrdinalIgnoreCase)) { return $false }
    [void](Get-Item -Force -LiteralPath $First -ErrorAction Stop)
    [void](Get-Item -Force -LiteralPath $Second -ErrorAction Stop)
    if ([string]::Equals($First, [IO.Path]::GetPathRoot($First), [StringComparison]::OrdinalIgnoreCase)) {
        return $true
    }

    $firstParent = Split-Path -Parent $First
    $secondParent = Split-Path -Parent $Second
    if ([string]::IsNullOrWhiteSpace($firstParent) -or [string]::IsNullOrWhiteSpace($secondParent) -or
        -not (Test-StandardValidationSameResolvedPath -First $firstParent -Second $secondParent)) {
        return $false
    }

    # Directory enumeration exposes the actual entry names even where Windows
    # PowerShell 5.1 Get-Item.FullName preserves the requested spelling.
    $entries = @(Get-ChildItem -Force -LiteralPath $firstParent -ErrorAction Stop)
    $resolvedNames = @()
    foreach ($leaf in @((Split-Path -Leaf $First), (Split-Path -Leaf $Second))) {
        $exact = @($entries | Where-Object { [string]::Equals($_.Name, $leaf, [StringComparison]::Ordinal) })
        if ($exact.Count -eq 1) {
            $resolvedNames += [string]$exact[0].Name
            continue
        }
        $caseVariant = @($entries | Where-Object { [string]::Equals($_.Name, $leaf, [StringComparison]::OrdinalIgnoreCase) })
        if ($caseVariant.Count -ne 1) { return $false }
        $resolvedNames += [string]$caseVariant[0].Name
    }
    return [string]::Equals($resolvedNames[0], $resolvedNames[1], [StringComparison]::Ordinal)
}

function Assert-StandardValidationSkillValidatorReport {
    param(
        [Parameter(Mandatory = $true)] $Report,
        [Parameter(Mandatory = $true)][string] $SkillRoot,
        [Parameter(Mandatory = $true)][string] $SkillId
    )

    foreach ($name in @('skill_dir', 'passed', 'errors', 'warnings', 'results')) {
        if ($null -eq $Report.PSObject.Properties[$name]) { throw "skill-validator report is missing '$name'." }
    }
    $errors = $Report.errors
    $warnings = $Report.warnings
    foreach ($count in @($errors, $warnings)) {
        if (($count -isnot [byte] -and $count -isnot [int16] -and $count -isnot [int32] -and $count -isnot [int64] -and
             $count -isnot [uint16] -and $count -isnot [uint32] -and $count -isnot [uint64]) -or [decimal]$count -lt 0) {
            throw "skill-validator report counts must be typed nonnegative integers for '$SkillId'."
        }
    }
    $results = $Report.PSObject.Properties['results'].Value
    if ($Report.skill_dir -isnot [string] -or [string]::IsNullOrWhiteSpace([string]$Report.skill_dir) -or
        $Report.passed -isnot [bool] -or -not $Report.passed -or [decimal]$errors -ne 0 -or [decimal]$warnings -ne 0 -or
        $results -isnot [array] -or $results.Count -eq 0) {
        throw "skill-validator did not produce a clean candidate-bound report for '$SkillId'."
    }
    $reportedRoot = [IO.Path]::GetFullPath([string]$Report.skill_dir)
    $expectedRoot = [IO.Path]::GetFullPath($SkillRoot)
    $comparison = Get-StandardValidationPathComparison -Paths @($reportedRoot, $expectedRoot)
    $rootsMatch = [string]::Equals($reportedRoot, $expectedRoot, $comparison)
    if ($rootsMatch -and -not [string]::Equals($reportedRoot, $expectedRoot, [StringComparison]::Ordinal)) {
        # The path-comparison helper is conservative for containment, so a
        # differently cased equality also needs matching filesystem entries.
        try { $rootsMatch = Test-StandardValidationSameResolvedPath -First $reportedRoot -Second $expectedRoot }
        catch { $rootsMatch = $false }
    }
    if (-not $rootsMatch) {
        throw "skill-validator report root does not match candidate Skill '$SkillId'."
    }
    foreach ($result in $results) {
        if ($null -eq $result -or $null -eq $result.PSObject.Properties['level'] -or
            $result.level -isnot [string] -or $result.level -cnotin @('pass', 'info')) {
            throw "skill-validator returned a blocking or malformed result for '$SkillId'."
        }
    }
    return $results
}

function Test-StandardValidationHasProperty {
    param(
        [Parameter(Mandatory = $true)][AllowNull()] $Object,
        [Parameter(Mandatory = $true)][string] $Name
    )

    if ($null -eq $Object) { return $false }
    if ($Object -is [System.Collections.IDictionary]) { return [bool]$Object.Contains($Name) }
    return ($null -ne $Object.PSObject -and $null -ne $Object.PSObject.Properties[$Name])
}

function Get-StandardValidationRequiredProperty {
    param(
        [Parameter(Mandatory = $true)] $Object,
        [Parameter(Mandatory = $true)][string] $Name,
        [Parameter(Mandatory = $true)][string] $Context
    )

    if ($null -eq $Object) {
        throw "INVALID|$Context is not a JSON object."
    }
    if ($Object -is [System.Collections.IDictionary]) {
        if (-not $Object.Contains($Name) -or $null -eq $Object[$Name]) {
            throw "INVALID|$Context is missing required property '$Name'."
        }
        return ,$Object[$Name]
    }
    if ($null -eq $Object.PSObject) {
        throw "INVALID|$Context is not a JSON object."
    }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property -or $null -eq $property.Value) {
        throw "INVALID|$Context is missing required property '$Name'."
    }
    return ,$property.Value
}

function Assert-StandardValidationExactPropertySet {
    param(
        [Parameter(Mandatory = $true)] $Object,
        [Parameter(Mandatory = $true)][string[]] $Expected,
        [Parameter(Mandatory = $true)][string] $Context
    )

    if ($null -eq $Object) {
        throw "INVALID|$Context must be a JSON object."
    }
    if ($Object -is [System.Collections.IDictionary]) {
        $actual = @($Object.Keys | ForEach-Object { [string]$_ })
    }
    elseif ($null -eq $Object.PSObject) {
        throw "INVALID|$Context must be a JSON object."
    }
    else {
        $actual = @($Object.PSObject.Properties | ForEach-Object { [string]$_.Name })
    }
    $missing = @($Expected | Where-Object { $actual -cnotcontains $_ })
    $unexpected = @($actual | Where-Object { $Expected -cnotcontains $_ })
    if ($missing.Count -gt 0 -or $unexpected.Count -gt 0 -or $actual.Count -ne $Expected.Count) {
        throw "INVALID|$Context has an invalid property set. Missing='$($missing -join ',')' Unexpected='$($unexpected -join ',')'."
    }
}

function Assert-StandardValidationSha256 {
    param([Parameter(Mandatory = $true)] $Value, [Parameter(Mandatory = $true)][string] $Context)

    if ($Value -isnot [string] -or [string]$Value -cnotmatch '^[0-9a-f]{64}$') {
        throw "INVALID|$Context must be a lowercase SHA-256 value."
    }
}

function Assert-StandardValidationRevision {
    param([Parameter(Mandatory = $true)][string] $Value, [Parameter(Mandatory = $true)][string] $Context)

    if ($Value -cnotmatch '^[0-9a-f]{40}$') {
        throw "INVALID|$Context must be a lowercase immutable commit SHA."
    }
}

function Assert-StandardValidationSourceRepository {
    param([Parameter(Mandatory = $true)][string] $Value)

    $repositoryUri = $null
    if (-not [System.Uri]::TryCreate($Value, [System.UriKind]::Absolute, [ref]$repositoryUri) -or
        $repositoryUri.Scheme -cne 'https' -or
        -not [string]::IsNullOrEmpty($repositoryUri.UserInfo) -or
        $Value -cnotmatch '^https://[^/?#]+/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(?:\.git)?$') {
        throw 'INVALID|SourceRepository must be a canonical HTTPS repository URL without embedded credentials.'
    }
}

function Get-StandardValidationFullPath {
    param([Parameter(Mandatory = $true)][string] $Path, [Parameter(Mandatory = $true)][string] $Context)

    try {
        $provider = $null; $drive = $null
        $full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path,[ref]$provider,[ref]$drive)
        if ($provider.Name -cne 'FileSystem') { throw 'A filesystem path is required.' }
        return $full
    }
    catch { throw "INVALID|$Context is not a valid path: $($_.Exception.Message)" }
}

function Get-StandardValidationCaseVariant {
    param([Parameter(Mandatory = $true)][string] $Value)

    $characters = $Value.ToCharArray()
    for ($index = 0; $index -lt $characters.Length; $index++) {
        $codePoint = [int][char]$characters[$index]
        if ($codePoint -ge [int][char]'A' -and $codePoint -le [int][char]'Z') {
            $variant = $characters.Clone()
            $variant[$index] = [char]($codePoint + 32)
            return (-join $variant)
        }
        if ($codePoint -ge [int][char]'a' -and $codePoint -le [int][char]'z') {
            $variant = $characters.Clone()
            $variant[$index] = [char]($codePoint - 32)
            return (-join $variant)
        }
    }
    return $null
}

function Get-StandardValidationPathCaseBehavior {
    param([Parameter(Mandatory = $true)][string] $Path, [Parameter(Mandatory = $true)][string] $Context)

    $fullPath = Get-StandardValidationFullPath -Path $Path -Context $Context
    $current = $fullPath
    $caseSensitiveEvidence = $false
    while ($true) {
        $item = $null
        try { $item = Get-Item -Force -LiteralPath $current -ErrorAction Stop }
        catch [System.Management.Automation.ItemNotFoundException] { }
        catch [System.IO.FileNotFoundException] { }
        catch [System.IO.DirectoryNotFoundException] { }
        catch { throw "INVALID|$Context path component could not be inspected: $($_.Exception.Message)" }
        if ($null -ne $item) {
            $leaf = Split-Path -Leaf $current
            $variantLeaf = if ([string]::IsNullOrEmpty($leaf)) { $null } else { Get-StandardValidationCaseVariant -Value $leaf }
            if (-not [string]::IsNullOrEmpty($variantLeaf)) {
                $parent = Split-Path -Parent $current
                if (-not [string]::IsNullOrWhiteSpace($parent)) {
                    $variantPath = Join-Path $parent $variantLeaf
                    $variantItem = $null
                    try { $variantItem = Get-Item -Force -LiteralPath $variantPath -ErrorAction Stop }
                    catch [System.Management.Automation.ItemNotFoundException] { }
                    catch [System.IO.FileNotFoundException] { }
                    catch [System.IO.DirectoryNotFoundException] { }
                    catch { throw "INVALID|$Context case-behavior probe could not be inspected: $($_.Exception.Message)" }
                    if ($null -ne $variantItem) { return 'case-insensitive' }
                    $caseSensitiveEvidence = $true
                }
            }
        }
        $parent = Split-Path -Parent $current
        if ([string]::IsNullOrWhiteSpace($parent) -or [string]::Equals($parent, $current, [StringComparison]::OrdinalIgnoreCase)) {
            break
        }
        $current = $parent
    }
    if ($caseSensitiveEvidence) { return 'case-sensitive' }
    return 'unknown'
}

function Get-StandardValidationPathComparison {
    param([Parameter(Mandatory = $true)][string[]] $Paths)

    $hasUnknown = $false
    $hasCaseSensitiveEvidence = $false
    foreach ($path in @($Paths)) {
        $behavior = Get-StandardValidationPathCaseBehavior -Path $path -Context 'path comparison'
        if ($behavior -ceq 'case-insensitive') { return [StringComparison]::OrdinalIgnoreCase }
        if ($behavior -ceq 'case-sensitive') { $hasCaseSensitiveEvidence = $true }
        else { $hasUnknown = $true }
    }
    # An unknown mount/root must not be treated as case-sensitive. This is a
    # conservative fallback that prevents a case-insensitive volume from
    # weakening the checkout-external trust boundary.
    if ($hasUnknown -or -not $hasCaseSensitiveEvidence) {
        return [StringComparison]::OrdinalIgnoreCase
    }
    return [StringComparison]::Ordinal
}

function Test-StandardValidationReparseItem {
    param([Parameter(Mandatory = $true)] $Item)

    $isReparse = (($Item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)
    if (-not $isReparse -and $Item.PSObject.Properties.Name -contains 'LinkType' -and
        -not [string]::IsNullOrWhiteSpace([string]$Item.LinkType)) {
        $isReparse = $true
    }
    if (-not $isReparse -and $Item.PSObject.Properties.Name -contains 'Target' -and
        $null -ne $Item.Target -and @($Item.Target).Count -gt 0) {
        $isReparse = $true
    }
    return [bool]$isReparse
}

function Assert-StandardValidationCanonicalRootPath {
    param([Parameter(Mandatory = $true)][string] $Path, [Parameter(Mandatory = $true)][string] $Context)

    $fullPath = Get-StandardValidationFullPath -Path $Path -Context $Context
    $comparison = Get-StandardValidationPathComparison -Paths @($fullPath)
    $current = $fullPath
    while ($true) {
        $item = $null
        try { $item = Get-Item -Force -LiteralPath $current -ErrorAction Stop }
        catch [System.Management.Automation.ItemNotFoundException] { }
        catch [System.IO.FileNotFoundException] { }
        catch [System.IO.DirectoryNotFoundException] { }
        catch { throw "INVALID|$Context path component could not be inspected: $($_.Exception.Message)" }
        if ($null -ne $item -and (Test-StandardValidationReparseItem -Item $item)) {
            throw "INVALID|$Context contains a symlinked or reparse-point ancestor: $current"
        }
        $parent = Split-Path -Parent $current
        if ([string]::IsNullOrWhiteSpace($parent) -or [string]::Equals($parent, $current, $comparison)) {
            break
        }
        $current = $parent
    }
    # Every existing path component was inspected as a filesystem object. With
    # no reparse component, this full path is the canonical identity used by
    # the root containment checks below; missing leaf components are created
    # only after their existing ancestors have passed this gate.
    return $fullPath
}

function Get-StandardValidationExpectedToolName {
    param([Parameter(Mandatory = $true)][string] $AdapterSlot)

    $expected = $script:StandardValidationToolRoleByAdapterSlot[$AdapterSlot]
    if ($expected -isnot [string] -or [string]::IsNullOrWhiteSpace([string]$expected)) {
        throw "INVALID|No canonical validation tool role is defined for adapter slot '$AdapterSlot'."
    }
    return [string]$expected
}

function Test-StandardValidationPathWithin {
    param(
        [Parameter(Mandatory = $true)][string] $Path,
        [Parameter(Mandatory = $true)][string] $Root,
        [switch] $IncludeRoot
    )

    $fullPath = Get-StandardValidationFullPath -Path $Path -Context 'path'
    $fullRoot = (Get-StandardValidationFullPath -Path $Root -Context 'root').TrimEnd(
        [System.IO.Path]::DirectorySeparatorChar,
        [System.IO.Path]::AltDirectorySeparatorChar
    )
    $comparison = Get-StandardValidationPathComparison -Paths @($fullPath, $fullRoot)
    if ($IncludeRoot -and [string]::Equals($fullPath, $fullRoot, $comparison)) { return $true }
    return $fullPath.StartsWith($fullRoot + [System.IO.Path]::DirectorySeparatorChar, $comparison) -or
        $fullPath.StartsWith($fullRoot + [System.IO.Path]::AltDirectorySeparatorChar, $comparison)
}

function Assert-StandardValidationOutsideRoot {
    param(
        [Parameter(Mandatory = $true)][string] $Path,
        [Parameter(Mandatory = $true)][string] $Root,
        [Parameter(Mandatory = $true)][string] $Context
    )

    if (Test-StandardValidationPathWithin -Path $Path -Root $Root -IncludeRoot) {
        throw "INVALID|$Context must not be under the candidate root."
    }
}

function Assert-StandardValidationDistinctRoots {
    param(
        [Parameter(Mandatory = $true)][string] $First,
        [Parameter(Mandatory = $true)][string] $Second,
        [Parameter(Mandatory = $true)][string] $Context
    )

    if ((Test-StandardValidationPathWithin -Path $First -Root $Second -IncludeRoot) -or
        (Test-StandardValidationPathWithin -Path $Second -Root $First -IncludeRoot)) {
        throw "INVALID|$Context must be outside both candidate and artifact roots."
    }
}

function Get-StandardValidationFileSha256 {
    param([Parameter(Mandatory = $true)][string] $Path, [Parameter(Mandatory = $true)][string] $Context)
    $svMetric = if ($null -ne $script:StandardValidationClosureTiming) { $script:StandardValidationClosureTiming.hash } else { $null }
    $svMetricStart = [Diagnostics.Stopwatch]::GetTimestamp()
    try {


    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "INVALID|$Context file is missing: $Path"
    }
    $svHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $Path).Hash.ToLowerInvariant()
    if ($null -ne $script:StandardValidationReadObserver) {
        try {
            $svReadItem = Get-Item -Force -LiteralPath $Path -ErrorAction Stop
            Update-StandardValidationPhase -Timing $script:StandardValidationReadObserver -Calls 1 -Files 1 -Bytes ([long]$svReadItem.Length)
        }
        catch { }
    }
    return $svHash

    }
    finally {
        if ($null -ne $svMetric) {
            $svMetric.ticks += [Diagnostics.Stopwatch]::GetTimestamp() - $svMetricStart
            Update-StandardValidationPhase -Timing $svMetric -Files 1
        }
    }
}

function Get-StandardValidationTextSha256 {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string] $Value)

    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = (New-Object Text.UTF8Encoding($false)).GetBytes($Value)
        return ([System.BitConverter]::ToString($sha.ComputeHash($bytes)) -replace '-', '').ToLowerInvariant()
    }
    finally { $sha.Dispose() }
}

function Get-StandardValidationBytesSha256 {
    param([Parameter(Mandatory = $true)][byte[]] $Bytes)

    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        return ([System.BitConverter]::ToString($sha.ComputeHash($Bytes)) -replace '-', '').ToLowerInvariant()
    }
    finally { $sha.Dispose() }
}

function Get-StandardValidationJson {
    param([Parameter(Mandatory = $true)][string] $Path, [Parameter(Mandatory = $true)][string] $Context)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "INVALID|$Context JSON file is missing: $Path"
    }
    try {
        return Get-Content -Raw -Encoding UTF8 -LiteralPath $Path | ConvertFrom-Json
    }
    catch { throw "INVALID|$Context is not parseable JSON: $($_.Exception.Message)" }
}

function ConvertFrom-StandardValidationJsonPreservingDates {
    param(
        [Parameter(Mandatory = $true)][string] $Text,
        [Parameter(Mandatory = $true)][string] $Context
    )

    $convertFromJsonCommand = Get-Command -Name ConvertFrom-Json -ErrorAction Stop
    if ($convertFromJsonCommand.Parameters.ContainsKey('DateKind')) {
        $value = ConvertFrom-Json -InputObject $Text -DateKind String
    }
    elseif ($PSVersionTable.PSEdition -eq 'Core') {
        throw "INVALID|$Context timestamp strings cannot be preserved by this PowerShell runtime."
    }
    else {
        # Windows PowerShell 5.1 leaves ISO timestamp JSON values as strings by default.
        $value = ConvertFrom-Json -InputObject $Text
    }
    return ,$value
}

function Get-StandardValidationJsonSnapshot {
    param(
        [Parameter(Mandatory = $true)][string] $Path,
        [Parameter(Mandatory = $true)][string] $Context,
        [switch] $PreserveDateStrings
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "INVALID|$Context JSON file is missing: $Path"
    }
    try {
        $bytes = [System.IO.File]::ReadAllBytes($Path)
        if ($null -ne $script:StandardValidationReadObserver) {
            try { Update-StandardValidationPhase -Timing $script:StandardValidationReadObserver -Calls 1 -Files 1 -Bytes ([long]$bytes.Length) } catch { }
        }
        $sha256 = Get-StandardValidationBytesSha256 -Bytes $bytes
        $utf8 = New-Object System.Text.UTF8Encoding -ArgumentList @($false, $true)
        $text = $utf8.GetString($bytes)
        if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) {
            $text = $text.Substring(1)
        }
        if ($PreserveDateStrings) {
            $value = ConvertFrom-StandardValidationJsonPreservingDates -Text $text -Context $Context
        }
        else {
            $value = ConvertFrom-Json -InputObject $text
        }
        return [pscustomobject][ordered]@{
            bytes = $bytes
            sha256 = $sha256
            value = $value
        }
    }
    catch {
        if ($_.Exception.Message -like 'INVALID|*') { throw }
        throw "INVALID|$Context could not be read or parsed as JSON: $($_.Exception.Message)"
    }
}

function Assert-StandardValidationRegularFile {
    param([Parameter(Mandatory = $true)][string] $Path, [Parameter(Mandatory = $true)][string] $Context)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "INVALID|$Context file is missing: $Path"
    }
    $item = Get-Item -Force -LiteralPath $Path -ErrorAction Stop
    if ($item.PSIsContainer -or $item -isnot [System.IO.FileInfo] -or
        ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw "INVALID|$Context must be a regular non-reparse file: $Path"
    }
}

function Get-StandardValidationUnixNativeToolPath {
    param(
        [Parameter(Mandatory = $true)][ValidateSet('id','stat')][string] $Name,
        [Parameter(Mandatory = $true)][string] $Context
    )

    foreach ($candidate in @("/usr/bin/$Name", "/bin/$Name")) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
    }
    throw "INVALID|$Context cannot determine Unix ownership because '$Name' is unavailable."
}

function Get-StandardValidationUnixCurrentUid {
    param([Parameter(Mandatory = $true)][string] $Context)

    $idPath = Get-StandardValidationUnixNativeToolPath -Name id -Context $Context
    $output = @(& $idPath -u 2>$null)
    $value = ($output -join '').Trim()
    if ($LASTEXITCODE -ne 0 -or $value -cnotmatch '^[0-9]+$') {
        throw "INVALID|$Context could not determine the current Unix user id."
    }
    return [uint64]::Parse($value, [Globalization.CultureInfo]::InvariantCulture)
}

function Get-StandardValidationUnixOwnerUid {
    param(
        [Parameter(Mandatory = $true)][string] $Path,
        [Parameter(Mandatory = $true)][string] $Context
    )

    $statPath = Get-StandardValidationUnixNativeToolPath -Name stat -Context $Context
    $useBsdStatFormat = [Runtime.InteropServices.RuntimeInformation]::IsOSPlatform([Runtime.InteropServices.OSPlatform]::OSX)
    $output = if ($useBsdStatFormat) { @(& $statPath -f '%u' $Path 2>$null) } else { @(& $statPath -c '%u' -- $Path 2>$null) }
    $value = ($output -join '').Trim()
    if ($LASTEXITCODE -ne 0 -or $value -cnotmatch '^[0-9]+$') {
        throw "INVALID|$Context could not determine the Unix owner id: $Path"
    }
    return [uint64]::Parse($value, [Globalization.CultureInfo]::InvariantCulture)
}

function Get-StandardValidationUnixFileTypeMode {
    param(
        [Parameter(Mandatory = $true)][string] $Path,
        [Parameter(Mandatory = $true)][string] $Context
    )

    $statPath = Get-StandardValidationUnixNativeToolPath -Name stat -Context $Context
    $useBsdStatFormat = [Runtime.InteropServices.RuntimeInformation]::IsOSPlatform([Runtime.InteropServices.OSPlatform]::OSX)
    $output = if ($useBsdStatFormat) { @(& $statPath -f '%Xp' $Path 2>$null) } else { @(& $statPath -c '%f' -- $Path 2>$null) }
    $value = ($output -join '').Trim()
    if ($LASTEXITCODE -ne 0 -or $value -cnotmatch '^(?:0[xX])?[0-9a-fA-F]+$') {
        throw "INVALID|$Context Unix file type could not be determined: $Path"
    }
    $hexValue = $value -replace '^0[xX]', ''
    return [uint32]::Parse($hexValue, [Globalization.NumberStyles]::HexNumber, [Globalization.CultureInfo]::InvariantCulture)
}

function Assert-StandardValidationTrustedUnixMode {
    param(
        [Parameter(Mandatory = $true)][string] $UnixMode,
        [Parameter(Mandatory = $true)][uint32] $Mode,
        [Parameter(Mandatory = $true)][ValidateSet('-','d')][string] $ExpectedType,
        [Parameter(Mandatory = $true)][string] $Path,
        [Parameter(Mandatory = $true)][string] $Context
    )

    if ($UnixMode.Length -eq 0 -or $UnixMode[0] -cne $ExpectedType) {
        throw "INVALID|$Context trusted Unix path type could not be verified: $Path"
    }
    $groupWrite = [uint32][IO.UnixFileMode]::GroupWrite
    $otherWrite = [uint32][IO.UnixFileMode]::OtherWrite
    if (($Mode -band $groupWrite) -ne 0 -or ($Mode -band $otherWrite) -ne 0) {
        throw "INVALID|$Context trusted Unix path must not grant group-write or other-write permission: $Path"
    }
}

function Assert-StandardValidationTrustedUnixToolPath {
    param(
        [Parameter(Mandatory = $true)][string] $Path,
        [Parameter(Mandatory = $true)][string] $Context
    )

    $targetMode = Get-StandardValidationUnixFileTypeMode -Path $Path -Context $Context
    if (($targetMode -band [uint32]0xF000) -ne [uint32]0x8000) {
        throw "INVALID|$Context must resolve to a regular file: $Path"
    }

    $currentUid = Get-StandardValidationUnixCurrentUid -Context $Context
    $currentPath = [IO.Path]::GetFullPath($Path)
    $isTarget = $true
    while ($true) {
        try { $item = Get-Item -Force -LiteralPath $currentPath -ErrorAction Stop }
        catch { throw "INVALID|$Context trusted Unix path could not be inspected: $currentPath. $($_.Exception.Message)" }
        $expectedType = if ($isTarget) { '-' } else { 'd' }
        $unixMode = [string]$item.UnixMode
        if ($unixMode.Length -eq 0 -or $unixMode[0] -cne $expectedType) {
            throw "INVALID|$Context trusted Unix path type could not be verified: $currentPath"
        }
        try { $mode = [IO.File]::GetUnixFileMode($currentPath) }
        catch { throw "INVALID|$Context Unix permissions could not be determined: $currentPath. $($_.Exception.Message)" }
        Assert-StandardValidationTrustedUnixMode -UnixMode $unixMode -Mode ([uint32]$mode) `
            -ExpectedType $expectedType -Path $currentPath -Context $Context
        $ownerUid = Get-StandardValidationUnixOwnerUid -Path $currentPath -Context $Context
        if ($ownerUid -ne 0 -and $ownerUid -ne $currentUid) {
            throw "INVALID|$Context trusted Unix path must be owned by root or the current user: $currentPath"
        }
        $parent = [IO.Directory]::GetParent($currentPath)
        if ($null -eq $parent) { break }
        $currentPath = $parent.FullName
        $isTarget = $false
    }
}

function Assert-StandardValidationTrustedUnixLinkPath {
    param(
        [Parameter(Mandatory = $true)][string] $Path,
        [Parameter(Mandatory = $true)][string] $Context
    )

    try { $link = Get-Item -Force -LiteralPath $Path -ErrorAction Stop }
    catch { throw "INVALID|$Context symbolic-link metadata could not be inspected: $Path. $($_.Exception.Message)" }
    $linkPath = [IO.Path]::GetFullPath($link.FullName)
    $linkUnixMode = [string]$link.UnixMode
    if ($linkUnixMode.Length -eq 0 -or $linkUnixMode[0] -cne 'l') {
        throw "INVALID|$Context symbolic-link type could not be verified without following it: $linkPath"
    }

    $currentUid = Get-StandardValidationUnixCurrentUid -Context $Context
    $linkOwnerUid = Get-StandardValidationUnixOwnerUid -Path $linkPath -Context $Context
    if ($linkOwnerUid -ne 0 -and $linkOwnerUid -ne $currentUid) {
        throw "INVALID|$Context symbolic link must be owned by root or the current user: $linkPath"
    }

    $parent = [IO.Directory]::GetParent($linkPath)
    while ($null -ne $parent) {
        $currentPath = $parent.FullName
        try { $item = Get-Item -Force -LiteralPath $currentPath -ErrorAction Stop }
        catch { throw "INVALID|$Context symbolic-link namespace could not be inspected: $currentPath. $($_.Exception.Message)" }
        $unixMode = [string]$item.UnixMode
        try { $mode = [IO.File]::GetUnixFileMode($currentPath) }
        catch { throw "INVALID|$Context Unix permissions could not be determined: $currentPath. $($_.Exception.Message)" }
        Assert-StandardValidationTrustedUnixMode -UnixMode $unixMode -Mode ([uint32]$mode) `
            -ExpectedType 'd' -Path $currentPath -Context $Context
        $ownerUid = Get-StandardValidationUnixOwnerUid -Path $currentPath -Context $Context
        if ($ownerUid -ne 0 -and $ownerUid -ne $currentUid) {
            throw "INVALID|$Context symbolic-link namespace must be owned by root or the current user: $currentPath"
        }
        $parent = [IO.Directory]::GetParent($currentPath)
    }
}

function Resolve-StandardValidationInternalUseToolPath {
    param([Parameter(Mandatory = $true)][string] $Path, [Parameter(Mandatory = $true)][string] $Context)

    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Unix) {
        Assert-StandardValidationRegularFile -Path $Path -Context $Context
        return [IO.Path]::GetFullPath($Path)
    }

    $separator = [IO.Path]::DirectorySeparatorChar
    $pathParts = $Path.Split([char[]]@($separator), [StringSplitOptions]::None)
    $invalidPath = -not [IO.Path]::IsPathFullyQualified($Path)
    for ($index = 1; -not $invalidPath -and $index -lt $pathParts.Length; $index++) {
        if ($pathParts[$index] -ceq '' -or $pathParts[$index] -ceq '.' -or $pathParts[$index] -ceq '..') {
            $invalidPath = $true
        }
    }
    if ($invalidPath) {
        throw "INVALID|$Context path must be an absolute path without '.' or '..' components: $Path"
    }

    try { $full = [IO.Path]::GetFullPath($Path) }
    catch { throw "INVALID|$Context path is invalid: $Path. $($_.Exception.Message)" }
    $anchor = [IO.Path]::GetPathRoot($full)
    $pending = @($full.Substring($anchor.Length).Split(
        [char[]]@([IO.Path]::DirectorySeparatorChar,[IO.Path]::AltDirectorySeparatorChar),
        [StringSplitOptions]::RemoveEmptyEntries))
    $current = $anchor
    for ($hop = 0; $hop -lt 40; $hop++) {
        $redirected = $false
        while ($pending.Count -gt 0) {
            $part = $pending[0]
            $pending = @(if ($pending.Count -gt 1) { @($pending[1..($pending.Count - 1)]) } else { @() })
            if ($part -ceq '.') { continue }
            if ($part -ceq '..') {
                $parent = [IO.Directory]::GetParent($current)
                if ($null -ne $parent) { $current = $parent.FullName }
                continue
            }
            $parentPath = $current
            $current = Join-Path $current $part
            $entry = if ($pending.Count -eq 0) { [IO.FileInfo]::new($current) } else { [IO.DirectoryInfo]::new($current) }
            try { $linkTarget = $entry.LinkTarget }
            catch { throw "INVALID|$Context symbolic-link metadata could not be read: $current. $($_.Exception.Message)" }
            if ($null -eq $linkTarget) {
                if ($pending.Count -gt 0 -and -not $entry.Exists) {
                    throw "INVALID|$Context path component is not a directory: $current"
                }
                continue
            }
            if ($linkTarget.Length -eq 0) {
                throw "INVALID|$Context symbolic-link target path must not be empty: $current"
            }
            Assert-StandardValidationTrustedUnixLinkPath -Path $current -Context $Context
            $targetLastCharacter = $linkTarget[$linkTarget.Length - 1]
            if ($pending.Count -eq 0 -and
                ($targetLastCharacter -eq [IO.Path]::DirectorySeparatorChar -or
                 $targetLastCharacter -eq [IO.Path]::AltDirectorySeparatorChar)) {
                throw "INVALID|$Context must resolve to a regular file: $current"
            }
            if ([IO.Path]::IsPathFullyQualified($linkTarget)) {
                $targetAnchor = [IO.Path]::GetPathRoot($linkTarget)
                $targetPath = $linkTarget.Substring($targetAnchor.Length)
                $current = $targetAnchor
            }
            else {
                $targetPath = $linkTarget
                $current = $parentPath
            }
            $targetParts = @($targetPath.Split([char[]]@($separator), [StringSplitOptions]::RemoveEmptyEntries))
            $pending = @($targetParts) + @($pending)
            $redirected = $true
            break
        }
        if (-not $redirected) {
            $resolved = [IO.Path]::GetFullPath($current)
            Assert-StandardValidationTrustedUnixToolPath -Path $resolved -Context $Context
            return $resolved
        }
    }
    throw "INVALID|$Context symbolic-link chain exceeds the 40-link resolution limit: $Path"
}

function Assert-StandardValidationLauncherFileIdentity {
    param(
        [Parameter(Mandatory = $true)][string] $Path,
        [Parameter(Mandatory = $true)][string] $ExpectedSha256,
        [Parameter(Mandatory = $true)][string] $InstallRoot,
        [Parameter(Mandatory = $true)][bool] $AllowUnixSymlink,
        [Parameter(Mandatory = $true)][string] $Context
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "BLOCKED|$Context file is missing: $Path"
    }
    $item = Get-Item -Force -LiteralPath $Path -ErrorAction Stop
    if ($item.PSIsContainer -or $item -isnot [System.IO.FileInfo]) {
        throw "BLOCKED|$Context must be a file: $Path"
    }
    if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        if (-not $AllowUnixSymlink -or [Environment]::OSVersion.Platform -ne [PlatformID]::Unix) {
            throw "BLOCKED|$Context must be a regular non-reparse file: $Path"
        }
        if (-not (Test-StandardValidationPathWithin -Path $Path -Root $InstallRoot -IncludeRoot)) {
            throw "BLOCKED|$Context symlink is outside the signed install root: $Path"
        }
        [void](Get-StandardValidationSafeUnixSymlinkEntry -Item $item -Root $InstallRoot -Context $Context)
    }
    Assert-StandardValidationSha256 -Value $ExpectedSha256 -Context "$Context receipt hash"
    if ((Get-StandardValidationFileSha256 -Path $Path -Context $Context) -cne $ExpectedSha256) {
        throw "BLOCKED|$Context does not match its signed hash: $Path"
    }
    return [IO.Path]::GetFullPath($Path)
}

function Get-StandardValidationTrustAnchorPath {
    param(
        [Parameter(Mandatory = $true)][ValidateSet('supervisor', 'humanApproval')][string] $KeyId,
        [Parameter(Mandatory = $true)][string] $TrustAnchorRoot
    )

    $definition = $script:StandardValidationTrustAnchorDefinitions[$KeyId]
    if ($null -eq $definition) { throw "BLOCKED|Unknown validation trust anchor '$KeyId'." }
    $rootFull = Get-StandardValidationFullPath -Path $TrustAnchorRoot -Context 'validation trust-anchor root'
    # Production callers pass the immutable authority trust-anchor directory. A
    # caller-selected TrustedToolRoot is only used by the development harness;
    # the fixed authority path is additionally pinned to the checked-in hash.
    $fixedRoot = Get-StandardValidationFullPath -Path (Join-Path $script:StandardValidationRepositoryRoot 'docs/standards/trust-anchors') -Context 'immutable validation trust-anchor root'
    $isProductionRoot = [string]::Equals($rootFull, $fixedRoot, [StringComparison]::OrdinalIgnoreCase)
    if ($isProductionRoot -and [string]$definition.status -ceq 'revoked') {
        throw "BLOCKED|trust anchor revoked: $KeyId"
    }
    if ($isProductionRoot -and [string]$definition.status -cne 'active') {
        throw "BLOCKED|trust anchor status is not active: $KeyId"
    }
    $path = Get-StandardValidationFullPath -Path (Join-Path $rootFull ([string]$definition.fileName)) -Context "$KeyId validation trust anchor"
    if ($isProductionRoot) {
        Assert-StandardValidationRegularFile -Path $path -Context "$KeyId validation trust anchor"
        $actual = Get-StandardValidationFileSha256 -Path $path -Context "$KeyId validation trust anchor"
        if ($actual -cne [string]$definition.sha256) {
            throw "BLOCKED|$KeyId validation trust anchor hash is not the immutable approved value."
        }
    }
    return $path
}

function Get-StandardValidationTrustAnchorEvidence {
    param(
        [ValidateSet('supervisor', 'humanApproval')][string[]] $KeyId = @('supervisor', 'humanApproval'),
        [string] $TrustAnchorRoot = (Join-Path $script:StandardValidationRepositoryRoot 'docs/standards/trust-anchors')
    )

    $rootFull = Get-StandardValidationFullPath -Path $TrustAnchorRoot -Context 'validation trust-anchor evidence root'
    $fixedRoot = Get-StandardValidationFullPath -Path (Join-Path $script:StandardValidationRepositoryRoot 'docs/standards/trust-anchors') -Context 'immutable validation trust-anchor root'
    $isProductionRoot = [string]::Equals($rootFull, $fixedRoot, [StringComparison]::OrdinalIgnoreCase)
    $anchors = @()
    foreach ($currentKeyId in $KeyId) {
        $definition = $script:StandardValidationTrustAnchorDefinitions[$currentKeyId]
        $path = Get-StandardValidationTrustAnchorPath -KeyId $currentKeyId -TrustAnchorRoot $rootFull
        Assert-StandardValidationRegularFile -Path $path -Context "$currentKeyId validation trust anchor"
        $sha256 = Get-StandardValidationFileSha256 -Path $path -Context "$currentKeyId validation trust anchor"
        $anchors += [ordered]@{
            id = $currentKeyId
            path = if ($isProductionRoot) { [string]$definition.relativePath } else { [string]$definition.fileName }
            sha256 = $sha256
        }
    }
    return ,$anchors
}

function Get-StandardValidationSelectedFilesSha256 {
    param([Parameter(Mandatory = $true)] $Files)

    $ordered = Sort-StandardValidationInventory -Inventory $Files
    $canonical = (@($ordered | ForEach-Object { "$($_.path)`t$($_.sha256)`n" }) -join '')
    return Get-StandardValidationTextSha256 -Value $canonical
}

function Get-StandardValidationSignedReceiptPayload {
    param(
        [Parameter(Mandatory = $true)][ValidateSet('candidate-acquisition-v1', 'authority-snapshot-v1', 'publish-install-v1', 'post-install-v1', 'semantic-v1', 'validation-tool-v1', 'validation-launch-v1', 'ai-review-v1')][string] $ReceiptType,
        [Parameter(Mandatory = $true)][hashtable] $Fields
    )

    $orderedNames = @($Fields.Keys | Sort-Object)
    return (@("receiptType=$ReceiptType" + ($orderedNames | ForEach-Object { "$_=$([string]$Fields[$_])" })) -join "`n")
}

function Assert-StandardValidationSignedReceipt {
    param(
        [Parameter(Mandatory = $true)] $Receipt,
        [Parameter(Mandatory = $true)][string] $ReceiptType,
        [Parameter(Mandatory = $true)][hashtable] $Fields,
        [Parameter(Mandatory = $true)][string] $TrustAnchorRoot,
        [Parameter(Mandatory = $true)][string] $Context
    )

    $signature = Get-StandardValidationRequiredProperty -Object $Receipt -Name 'signature' -Context $Context
    if ($signature -isnot [string] -or [string]::IsNullOrWhiteSpace([string]$signature) -or
        [string]$signature -notmatch '^[A-Za-z0-9+/]+={0,2}$' -or ([string]$signature).Length % 4 -ne 0) {
        throw "BLOCKED|$Context signature is not valid base64."
    }
    $publicKeyPath = Get-StandardValidationTrustAnchorPath -KeyId 'supervisor' -TrustAnchorRoot $TrustAnchorRoot
    Assert-StandardValidationRegularFile -Path $publicKeyPath -Context "$Context trusted public key"
    $publicKeyXml = Get-Content -Raw -Encoding UTF8 -LiteralPath $publicKeyPath
    if ([string]::IsNullOrWhiteSpace($publicKeyXml) -or
        $publicKeyXml -notmatch '(?is)^\s*<RSAKeyValue>\s*<Modulus>[^<]+</Modulus>\s*<Exponent>[^<]+</Exponent>\s*</RSAKeyValue>\s*$' -or
        $publicKeyXml -match '(?i)<D(?:\s|>)') {
        throw "BLOCKED|$Context trusted public key must be an RSA XML public key."
    }
    $rsa = New-Object System.Security.Cryptography.RSACryptoServiceProvider
    try {
        try { $rsa.FromXmlString($publicKeyXml) }
        catch { throw "BLOCKED|$Context trusted public key could not be parsed as RSA XML: $($_.Exception.Message)" }
        $signatureBytes = $null
        try { $signatureBytes = [Convert]::FromBase64String([string]$signature) }
        catch { throw "BLOCKED|$Context signature is not valid base64." }
        $payload = Get-StandardValidationSignedReceiptPayload -ReceiptType $ReceiptType -Fields $Fields
        $payloadBytes = (New-Object Text.UTF8Encoding($false)).GetBytes($payload)
        if (-not $rsa.VerifyData($payloadBytes, 'SHA256', $signatureBytes)) {
            throw "BLOCKED|$Context trusted supervisor signature verification failed."
        }
    }
    finally { $rsa.Dispose() }
}

function Assert-StandardValidationSupervisorLaunchBinding {
    param(
        [Parameter(Mandatory = $true)][string] $Path,
        [Parameter(Mandatory = $true)][string] $CandidateRoot,
        [Parameter(Mandatory = $true)][string] $AdapterPath,
        [Parameter(Mandatory = $true)][string] $AdapterSha256,
        [Parameter(Mandatory = $true)][string] $ArtifactsRoot,
        [Parameter(Mandatory = $true)][string] $OutputPath,
        [Parameter(Mandatory = $true)][string] $TrustedToolRoot,
        [Parameter(Mandatory = $true)][string] $SourceRepository,
        [Parameter(Mandatory = $true)][string] $SourceRevision,
        [Parameter(Mandatory = $true)][string] $BaseRevision,
        [Parameter(Mandatory = $true)][string] $EventName,
        [Parameter(Mandatory = $true)][string] $CandidateArchiveSha256,
        [Parameter(Mandatory = $true)][string] $AuthorityRevision,
        [Parameter(Mandatory = $true)][string] $TrustAnchorRoot,
        [Parameter(Mandatory = $true)][string] $Context
    )

    $bindingPath = Get-StandardValidationFullPath -Path $Path -Context "$Context path"
    Assert-StandardValidationOutsideRoot -Path $bindingPath -Root $CandidateRoot -Context "$Context path"
    Assert-StandardValidationOutsideRoot -Path $bindingPath -Root $ArtifactsRoot -Context "$Context path"
    Assert-StandardValidationRegularFile -Path $bindingPath -Context $Context
    $bindingSnapshot = Get-StandardValidationJsonSnapshot -Path $bindingPath -Context $Context
    $binding = $bindingSnapshot.value
    Assert-StandardValidationExactPropertySet -Object $binding -Expected @(
        'schemaVersion', 'evidenceType', 'status', 'candidateRoot', 'adapterPath',
        'artifactsRoot', 'outputPath', 'trustedToolRoot', 'sourceRepository',
        'sourceRevision', 'baseRevision', 'eventName', 'candidateArchiveSha256',
        'adapterSha256', 'authorityRevision', 'resolutionRunId', 'issuedAt',
        'expiresAt', 'consumptionPath', 'signature'
    ) -Context $Context
    if ((Get-StandardValidationRequiredProperty -Object $binding -Name 'schemaVersion' -Context $Context) -ne 1 -or
        [string](Get-StandardValidationRequiredProperty -Object $binding -Name 'evidenceType' -Context $Context) -cne 'validation-launch-binding' -or
        [string](Get-StandardValidationRequiredProperty -Object $binding -Name 'status' -Context $Context) -cne 'issued') {
        throw "BLOCKED|$Context has an unsupported launch-binding identity or status."
    }

    $runIdText = Get-StandardValidationRequiredProperty -Object $binding -Name 'resolutionRunId' -Context $Context
    if ($runIdText -isnot [string] -or [string]$runIdText -cnotmatch '^[0-9a-f]{32}$') {
        throw "BLOCKED|$Context resolutionRunId must be a lowercase 32-character hexadecimal value."
    }
    $runId = [guid]::Empty
    if (-not [guid]::TryParseExact([string]$runIdText, 'N', [ref]$runId) -or $runId -eq [guid]::Empty) {
        throw "BLOCKED|$Context resolutionRunId is not a non-empty GUID."
    }

    $expectedPaths = @(
        @{ Name = 'candidateRoot'; Expected = $CandidateRoot },
        @{ Name = 'adapterPath'; Expected = $AdapterPath },
        @{ Name = 'artifactsRoot'; Expected = $ArtifactsRoot },
        @{ Name = 'outputPath'; Expected = $OutputPath },
        @{ Name = 'trustedToolRoot'; Expected = $TrustedToolRoot }
    )
    foreach ($pair in $expectedPaths) {
        $actualValue = Get-StandardValidationRequiredProperty -Object $binding -Name $pair.Name -Context $Context
        if ($actualValue -isnot [string] -or [string]::IsNullOrWhiteSpace([string]$actualValue) -or
            [string]$actualValue -match '[\x00-\x1F\x7F]' -or
            -not [System.IO.Path]::IsPathRooted([string]$actualValue)) {
            throw "BLOCKED|$Context $($pair.Name) must be an absolute path without control characters."
        }
        $actualPath = Get-StandardValidationFullPath -Path ([string]$actualValue) -Context "$Context $($pair.Name)"
        $expectedPath = Get-StandardValidationFullPath -Path ([string]$pair.Expected) -Context "$Context expected $($pair.Name)"
        $comparison = Get-StandardValidationPathComparison -Paths @($actualPath, $expectedPath)
        if (-not [string]::Equals($actualPath, $expectedPath, $comparison)) {
            throw "BLOCKED|$Context is bound to a different $($pair.Name)."
        }
    }

    $expectedStringFields = @(
        @{ Name = 'sourceRepository'; Expected = $SourceRepository },
        @{ Name = 'sourceRevision'; Expected = $SourceRevision },
        @{ Name = 'baseRevision'; Expected = $BaseRevision },
        @{ Name = 'eventName'; Expected = $EventName },
        @{ Name = 'authorityRevision'; Expected = $AuthorityRevision }
    )
    foreach ($pair in $expectedStringFields) {
        $actualValue = Get-StandardValidationRequiredProperty -Object $binding -Name $pair.Name -Context $Context
        if ($actualValue -isnot [string] -or [string]$actualValue -match '[\x00-\x1F\x7F]' -or
            [string]$actualValue -cne [string]$pair.Expected) {
            throw "BLOCKED|$Context is bound to a different $($pair.Name)."
        }
    }
    $bindingArchiveSha256 = Get-StandardValidationRequiredProperty -Object $binding -Name 'candidateArchiveSha256' -Context $Context
    Assert-StandardValidationSha256 -Value $bindingArchiveSha256 -Context "$Context candidateArchiveSha256"
    Assert-StandardValidationSha256 -Value $CandidateArchiveSha256 -Context 'CandidateArchiveSha256'
    if ([string]$bindingArchiveSha256 -cne $CandidateArchiveSha256) {
        throw "BLOCKED|$Context is bound to a different candidate archive."
    }
    $bindingAdapterSha256 = Get-StandardValidationRequiredProperty -Object $binding -Name 'adapterSha256' -Context $Context
    Assert-StandardValidationSha256 -Value $bindingAdapterSha256 -Context "$Context adapterSha256"
    Assert-StandardValidationSha256 -Value $AdapterSha256 -Context "$Context adapter snapshot"
    if ([string]$bindingAdapterSha256 -cne $AdapterSha256) {
        throw "BLOCKED|$Context is bound to a different adapter snapshot."
    }

    $consumptionPathValue = Get-StandardValidationRequiredProperty -Object $binding -Name 'consumptionPath' -Context $Context
    if ($consumptionPathValue -isnot [string] -or [string]::IsNullOrWhiteSpace([string]$consumptionPathValue) -or
        [string]$consumptionPathValue -match '[\x00-\x1F\x7F]' -or
        -not [System.IO.Path]::IsPathRooted([string]$consumptionPathValue)) {
        throw "BLOCKED|$Context consumptionPath must be an absolute path without control characters."
    }
    $consumptionPath = Assert-StandardValidationCanonicalRootPath `
        -Path ([string]$consumptionPathValue) `
        -Context "$Context consumptionPath"
    Assert-StandardValidationOutsideRoot -Path $consumptionPath -Root $CandidateRoot -Context "$Context consumptionPath"
    Assert-StandardValidationOutsideRoot -Path $consumptionPath -Root $ArtifactsRoot -Context "$Context consumptionPath"
    Assert-StandardValidationOutsideRoot -Path $consumptionPath -Root $TrustedToolRoot -Context "$Context consumptionPath"

    $issuedAt = Assert-StandardValidationFreshTimestamp `
        -Value (Get-StandardValidationRequiredProperty -Object $binding -Name 'issuedAt' -Context $Context) `
        -Context "$Context issuedAt" `
        -MaxAgeMinutes $script:StandardValidationMaxReceiptAgeMinutes
    $expiresAtValue = Get-StandardValidationRequiredProperty -Object $binding -Name 'expiresAt' -Context $Context
    $expiresAt = if ($expiresAtValue -is [DateTime]) {
        if ($expiresAtValue.Kind -ne [DateTimeKind]::Utc) { throw "BLOCKED|$Context expiresAt is not UTC." }
        $expiresAtValue.ToUniversalTime().ToString('o', [Globalization.CultureInfo]::InvariantCulture)
    }
    elseif ($expiresAtValue -is [DateTimeOffset]) {
        if ($expiresAtValue.Offset -ne [TimeSpan]::Zero) { throw "BLOCKED|$Context expiresAt is not UTC." }
        $expiresAtValue.ToUniversalTime().ToString('o', [Globalization.CultureInfo]::InvariantCulture)
    }
    elseif ($expiresAtValue -is [string]) { [string]$expiresAtValue }
    else { throw "BLOCKED|$Context expiresAt must be a UTC timestamp." }
    if ($expiresAt -cnotmatch '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]{1,7})?(Z|\+00:00)$') {
        throw "BLOCKED|$Context expiresAt must be an ISO-8601 UTC timestamp."
    }
    $parsedIssuedAt = [DateTimeOffset]::MinValue
    $parsedExpiresAt = [DateTimeOffset]::MinValue
    if (-not [DateTimeOffset]::TryParse($issuedAt, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$parsedIssuedAt) -or
        -not [DateTimeOffset]::TryParse($expiresAt, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$parsedExpiresAt) -or
        $parsedIssuedAt.Offset -ne [TimeSpan]::Zero -or $parsedExpiresAt.Offset -ne [TimeSpan]::Zero -or
        $parsedExpiresAt -le [DateTimeOffset]::UtcNow -or
        $parsedExpiresAt -le $parsedIssuedAt -or
        $parsedExpiresAt -gt $parsedIssuedAt.AddMinutes($script:StandardValidationMaxReceiptAgeMinutes)) {
        throw "BLOCKED|$Context expiresAt is outside the one-run launch-binding window."
    }

    $payloadFields = @{
        adapterPath = [string](Get-StandardValidationFullPath -Path $AdapterPath -Context "$Context adapter")
        adapterSha256 = [string]$bindingAdapterSha256
        artifactsRoot = [string](Get-StandardValidationFullPath -Path $ArtifactsRoot -Context "$Context artifactsRoot")
        authorityRevision = [string]$AuthorityRevision
        baseRevision = [string]$BaseRevision
        candidateArchiveSha256 = [string]$bindingArchiveSha256
        candidateRoot = [string](Get-StandardValidationFullPath -Path $CandidateRoot -Context "$Context candidateRoot")
        consumptionPath = [string]$consumptionPath
        eventName = [string]$EventName
        expiresAt = $expiresAt
        issuedAt = $issuedAt
        outputPath = [string](Get-StandardValidationFullPath -Path $OutputPath -Context "$Context outputPath")
        resolutionRunId = [string]$runIdText
        sourceRepository = [string]$SourceRepository
        sourceRevision = [string]$SourceRevision
        trustedToolRoot = [string](Get-StandardValidationFullPath -Path $TrustedToolRoot -Context "$Context trustedToolRoot")
    }
    Assert-StandardValidationSignedReceipt `
        -Receipt $binding `
        -ReceiptType 'validation-launch-v1' `
        -Fields $payloadFields `
        -TrustAnchorRoot $TrustAnchorRoot `
        -Context $Context

    return [pscustomobject][ordered]@{
        status = 'verified'
        verified = $true
        path = $bindingPath
        sha256 = [string]$bindingSnapshot.sha256
        resolutionRunId = $runId.ToString('N')
        issuedAt = $issuedAt
        expiresAt = $expiresAt
        consumptionPath = $consumptionPath
        consumptionSha256 = ('0' * 64)
    }
}

function Consume-StandardValidationSupervisorLaunchBinding {
    param(
        [Parameter(Mandatory = $true)] $Binding,
        [Parameter(Mandatory = $true)][string] $CandidateRoot,
        [Parameter(Mandatory = $true)][string] $ArtifactsRoot,
        [Parameter(Mandatory = $true)][string] $TrustedToolRoot,
        [Parameter(Mandatory = $true)][string] $Context
    )

    if (-not [bool](Get-StandardValidationRequiredProperty -Object $Binding -Name 'verified' -Context $Context) -or
        [string](Get-StandardValidationRequiredProperty -Object $Binding -Name 'status' -Context $Context) -cne 'verified') {
        throw "BLOCKED|$Context requires a verified launch binding."
    }
    $consumptionPathValue = Get-StandardValidationRequiredProperty -Object $Binding -Name 'consumptionPath' -Context $Context
    if ($consumptionPathValue -isnot [string] -or [string]::IsNullOrWhiteSpace([string]$consumptionPathValue) -or
        [string]$consumptionPathValue -match '[\x00-\x1F\x7F]' -or
        -not [System.IO.Path]::IsPathRooted([string]$consumptionPathValue)) {
        throw "BLOCKED|$Context consumptionPath must be an absolute path without control characters."
    }
    $consumptionPath = Assert-StandardValidationCanonicalRootPath `
        -Path ([string]$consumptionPathValue) `
        -Context "$Context consumptionPath"
    Assert-StandardValidationOutsideRoot -Path $consumptionPath -Root $CandidateRoot -Context "$Context consumptionPath"
    Assert-StandardValidationOutsideRoot -Path $consumptionPath -Root $ArtifactsRoot -Context "$Context consumptionPath"
    Assert-StandardValidationOutsideRoot -Path $consumptionPath -Root $TrustedToolRoot -Context "$Context consumptionPath"
    $parent = [System.IO.Path]::GetDirectoryName($consumptionPath)
    if ([string]::IsNullOrWhiteSpace($parent) -or -not (Test-Path -LiteralPath $parent -PathType Container)) {
        throw "BLOCKED|$Context supervisor-owned consumption directory is unavailable."
    }
    [void](Assert-StandardValidationCanonicalRootPath -Path $parent -Context "$Context consumption directory")
    $marker = [ordered]@{
        schemaVersion = 1
        evidenceType = 'validation-launch-consumption'
        resolutionRunId = [string](Get-StandardValidationRequiredProperty -Object $Binding -Name 'resolutionRunId' -Context $Context)
        launchBindingSha256 = [string](Get-StandardValidationRequiredProperty -Object $Binding -Name 'sha256' -Context $Context)
        consumedAt = (Get-Date).ToUniversalTime().ToString('o', [Globalization.CultureInfo]::InvariantCulture)
    }
    $bytes = (New-Object Text.UTF8Encoding($false)).GetBytes(($marker | ConvertTo-Json -Depth 20 -Compress) + [Environment]::NewLine)
    try {
        $stream = [System.IO.File]::Open($consumptionPath, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        try {
            $stream.Write($bytes, 0, $bytes.Length)
            $stream.Flush()
        }
        finally { $stream.Dispose() }
    }
    catch [System.IO.IOException] {
        if (Test-Path -LiteralPath $consumptionPath -PathType Leaf) {
            throw "BLOCKED|$Context launch binding has already been consumed and cannot be replayed."
        }
        throw "BLOCKED|$Context supervisor-owned launch-binding consumption marker could not be created."
    }
    catch {
        throw "BLOCKED|$Context supervisor-owned launch-binding consumption marker could not be created: $($_.Exception.Message)"
    }
    $sha256 = Get-StandardValidationFileSha256 -Path $consumptionPath -Context "$Context consumption marker"
    Register-StandardValidationEvidenceArtifact `
        -Path $consumptionPath `
        -ExpectedSha256 $sha256 `
        -Context "$Context consumption marker"
    return [pscustomobject][ordered]@{
        path = $consumptionPath
        sha256 = $sha256
    }
}

function Assert-StandardValidationLaunchBindingUnchanged {
    param([Parameter(Mandatory = $true)] $Binding)

    if (-not [bool](Get-StandardValidationProperty -Object $Binding -Name 'verified')) { return }
    $path = [string](Get-StandardValidationRequiredProperty -Object $Binding -Name 'path' -Context 'launch binding')
    $expectedSha256 = [string](Get-StandardValidationRequiredProperty -Object $Binding -Name 'sha256' -Context 'launch binding')
    Assert-StandardValidationRegularFile -Path $path -Context 'launch binding'
    if ((Get-StandardValidationFileSha256 -Path $path -Context 'launch binding') -cne $expectedSha256) {
        throw 'FAILED|Trusted supervisor launch binding changed during validation.'
    }
}

function Get-StandardValidationLauncherDigest {
    param(
        [Parameter(Mandatory = $true)] $Launcher,
        [Parameter(Mandatory = $true)][string] $Context
    )

    Assert-StandardValidationExactPropertySet -Object $Launcher -Expected @(
        'kind', 'shimPath', 'shimSha256', 'payloadPath', 'payloadSha256', 'runtimePath', 'runtimeSha256'
    ) -Context "$Context launcher"
    $canonicalNames = @('kind', 'shimPath', 'shimSha256', 'payloadPath', 'payloadSha256', 'runtimePath', 'runtimeSha256')
    $lines = @('launcherType=validation-launcher-v1')
    foreach ($name in $canonicalNames) {
        $propertyValue = Get-StandardValidationProperty -Object $Launcher -Name $name
        $value = if ($null -eq $propertyValue) { 'null' } else { [string]$propertyValue }
        if ($value -match '[\x00-\x1F\x7F]') {
            throw "BLOCKED|$Context launcher property '$name' contains a control character."
        }
        $lines += "$name=$value"
    }
    return Get-StandardValidationTextSha256 -Value (($lines -join "`n") + "`n")
}

function Assert-StandardValidationLauncherIntegrity {
    param(
        [Parameter(Mandatory = $true)] $Launcher,
        [Parameter(Mandatory = $true)][string] $ToolName,
        [Parameter(Mandatory = $true)][string] $CommandPath,
        [Parameter(Mandatory = $true)][string] $InstallRoot,
        [Parameter(Mandatory = $true)][string] $CandidateRoot,
        [Parameter(Mandatory = $true)][string] $ArtifactsRoot,
        [Parameter(Mandatory = $true)][string] $Context
    )

    Assert-StandardValidationExactPropertySet -Object $Launcher -Expected @(
        'kind', 'shimPath', 'shimSha256', 'payloadPath', 'payloadSha256', 'runtimePath', 'runtimeSha256'
    ) -Context "$Context launcher"
    $kind = Get-StandardValidationRequiredProperty -Object $Launcher -Name 'kind' -Context "$Context launcher"
    if ($kind -isnot [string] -or [string]$kind -notin @('direct-executable', 'windows-cmd-shim', 'unix-node-shim', 'skillspector-python')) {
        throw "BLOCKED|$Context launcher kind is not approved."
    }
    $pathNames = @('shimPath', 'payloadPath', 'runtimePath')
    $hashNames = @('shimSha256', 'payloadSha256', 'runtimeSha256')
    foreach ($hashName in $hashNames) {
        $hashValue = Get-StandardValidationProperty -Object $Launcher -Name $hashName
        if ($null -ne $hashValue) { Assert-StandardValidationSha256 -Value $hashValue -Context "$Context launcher $hashName" }
    }
    if ($kind -ceq 'direct-executable') {
        foreach ($name in @($pathNames + $hashNames)) {
            if ($null -ne (Get-StandardValidationProperty -Object $Launcher -Name $name)) {
                throw "BLOCKED|$Context direct executable launcher must not declare shim, payload, or runtime files."
            }
        }
        return Get-StandardValidationLauncherDigest -Launcher $Launcher -Context $Context
    }

    if ($kind -ceq 'skillspector-python') {
        if ($ToolName -cne 'skillspector' -or [string]$Launcher.shimPath -cne $CommandPath -or
            [string]$Launcher.payloadPath -cne $CommandPath -or [string]$Launcher.payloadSha256 -cne [string]$Launcher.shimSha256 -or
            -not (Test-StandardValidationPathWithin -Path $Launcher.runtimePath -Root $InstallRoot)) {
            throw 'BLOCKED|SkillSpector native launcher is not bound to its installed Python runtime.'
        }
        $expectedRuntime = Join-Path ([IO.Path]::GetDirectoryName($CommandPath)) $(if ($IsWindows) { 'python.exe' } else { 'python' })
        if ([string]$Launcher.runtimePath -cne $expectedRuntime) { throw 'BLOCKED|SkillSpector runtime is not the installed Python executable.' }
        foreach ($pair in @(@('shimPath','shimSha256'),@('runtimePath','runtimeSha256'))) {
            Assert-StandardValidationRegularFile -Path $Launcher.($pair[0]) -Context 'SkillSpector native launcher'
            if ((Get-StandardValidationFileSha256 -Path $Launcher.($pair[0]) -Context 'SkillSpector native launcher') -cne [string]$Launcher.($pair[1])) { throw 'BLOCKED|SkillSpector native launcher bytes differ.' }
        }
        return Get-StandardValidationLauncherDigest -Launcher $Launcher -Context $Context
    }
    if ([string]$ToolName -cne 'skill-tools') {
        throw "BLOCKED|$Context package shim is only approved for skill-tools."
    }
    $isWindowsShim = $kind -ceq 'windows-cmd-shim'
    if ($isWindowsShim -ne ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT)) {
        throw "BLOCKED|$Context launcher kind does not match the execution platform."
    }
    if (-not $isWindowsShim -and $kind -cne 'unix-node-shim') {
        throw "BLOCKED|$Context launcher kind is not an approved package shim."
    }

    $resolvedCommandPath = Get-StandardValidationFullPath -Path $CommandPath -Context "$Context command"
    $shimPathValue = Get-StandardValidationRequiredProperty -Object $Launcher -Name 'shimPath' -Context "$Context launcher"
    $payloadPathValue = Get-StandardValidationRequiredProperty -Object $Launcher -Name 'payloadPath' -Context "$Context launcher"
    $runtimePathValue = Get-StandardValidationRequiredProperty -Object $Launcher -Name 'runtimePath' -Context "$Context launcher"
    foreach ($name in @('shimPath', 'payloadPath', 'runtimePath')) {
        $value = Get-StandardValidationRequiredProperty -Object $Launcher -Name $name -Context "$Context launcher"
        if ($value -isnot [string] -or [string]::IsNullOrWhiteSpace([string]$value) -or
            -not [IO.Path]::IsPathRooted([string]$value)) {
            throw "BLOCKED|$Context launcher $name must be an absolute path."
        }
    }
    $shimPath = Get-StandardValidationFullPath -Path ([string]$shimPathValue) -Context "$Context launcher shim"
    $payloadPath = Get-StandardValidationFullPath -Path ([string]$payloadPathValue) -Context "$Context launcher payload"
    $runtimePath = Get-StandardValidationFullPath -Path ([string]$runtimePathValue) -Context "$Context launcher runtime"
    $pathComparison = Get-StandardValidationPathComparison -Paths @($shimPath, $resolvedCommandPath)
    if (-not [string]::Equals($shimPath, $resolvedCommandPath, $pathComparison)) {
        throw "BLOCKED|$Context launcher shim path does not match the adapter command."
    }
    if (-not (Test-StandardValidationPathWithin -Path $shimPath -Root $InstallRoot -IncludeRoot) -or
        -not (Test-StandardValidationPathWithin -Path $payloadPath -Root $InstallRoot -IncludeRoot)) {
        throw "BLOCKED|$Context launcher shim and payload must remain inside the signed install root."
    }
    if ($kind -ceq 'unix-node-shim') {
        $shimItem = Get-Item -Force -LiteralPath $shimPath -ErrorAction Stop
        if (($shimItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -eq 0) {
            throw "BLOCKED|$Context Unix package launcher must be a symbolic link to its payload."
        }
        [void](Get-StandardValidationSafeUnixSymlinkEntry -Item $shimItem -Root $InstallRoot -Context "$Context launcher shim")
        $shimTarget = Get-StandardValidationSymlinkTarget -Item $shimItem -Context "$Context launcher shim"
        $resolvedShimTarget = if ([IO.Path]::IsPathRooted($shimTarget)) {
            [IO.Path]::GetFullPath($shimTarget)
        }
        else {
            [IO.Path]::GetFullPath((Join-Path ([IO.Path]::GetDirectoryName($shimPath)) $shimTarget))
        }
        if (-not [string]::Equals($resolvedShimTarget, $payloadPath, (Get-StandardValidationPathComparison -Paths @($resolvedShimTarget,$payloadPath)))) {
            throw "BLOCKED|$Context Unix package launcher does not target its bound payload."
        }
    }
    Assert-StandardValidationOutsideRoot -Path $runtimePath -Root $CandidateRoot -Context "$Context launcher runtime"
    Assert-StandardValidationOutsideRoot -Path $runtimePath -Root $ArtifactsRoot -Context "$Context launcher runtime"
    $runtimeName = [IO.Path]::GetFileName($runtimePath).ToLowerInvariant()
    if ($runtimeName -notin @('node', 'node.exe', 'nodejs', 'nodejs.exe')) {
        throw "BLOCKED|$Context launcher runtime must be the approved Node runtime."
    }
    $fileBindings = @(
        [pscustomobject]@{ path = $shimPath; hash = [string]$Launcher.shimSha256; name = 'shim' },
        [pscustomobject]@{ path = $payloadPath; hash = [string]$Launcher.payloadSha256; name = 'payload' },
        [pscustomobject]@{ path = $runtimePath; hash = [string]$Launcher.runtimeSha256; name = 'runtime' }
    )
    foreach ($binding in $fileBindings) {
        if ($binding.name -ceq 'shim') {
            Assert-StandardValidationLauncherFileIdentity `
                -Path ([string]$binding.path) `
                -ExpectedSha256 ([string]$binding.hash) `
                -InstallRoot $InstallRoot `
                -AllowUnixSymlink ($kind -ceq 'unix-node-shim') `
                -Context "$Context launcher $($binding.name)" | Out-Null
        }
        else {
            Assert-StandardValidationRegularFile -Path $binding.path -Context "$Context launcher $($binding.name)"
            if ((Get-StandardValidationFileSha256 -Path $binding.path -Context "$Context launcher $($binding.name)") -cne $binding.hash) {
                throw "BLOCKED|$Context launcher $($binding.name) does not match its signed hash."
            }
        }
    }
    return Get-StandardValidationLauncherDigest -Launcher $Launcher -Context $Context
}

function Assert-StandardValidationToolReceipt {
    param(
        [Parameter(Mandatory = $true)] $Provenance,
        [Parameter(Mandatory = $true)][string] $CommandPath,
        [Parameter(Mandatory = $true)][string] $CandidateRoot,
        [Parameter(Mandatory = $true)][string] $ArtifactsRoot,
        [Parameter(Mandatory = $true)][string] $TrustAnchorRoot,
        [Nullable[guid]] $RunId,
        [Parameter(Mandatory = $true)][string] $ExpectedToolName,
        [Parameter(Mandatory = $true)][string] $Context,
        [Nullable[DateTimeOffset]] $FreshnessReferenceTime
    )
    $svPhaseTiming = New-StandardValidationPhase -Stage $script:StandardValidationTimingStage -Phase 'receipt-parsing' -Silent:(-not $script:StandardValidationTimingEnabled)
    $svPhaseTiming.calls = 1
    $svPhaseState = 'completed'

    try {


    if ([string]::IsNullOrWhiteSpace($ExpectedToolName)) {
        throw "INVALID|$Context has no expected canonical tool role."
    }
    Assert-StandardValidationExactPropertySet -Object $Provenance -Expected @('toolName', 'receiptPath', 'receiptSha256') -Context "$Context provenance"
    $toolName = Get-StandardValidationRequiredProperty -Object $Provenance -Name 'toolName' -Context "$Context provenance"
    $receiptPathValue = Get-StandardValidationRequiredProperty -Object $Provenance -Name 'receiptPath' -Context "$Context provenance"
    $receiptSha256 = Get-StandardValidationRequiredProperty -Object $Provenance -Name 'receiptSha256' -Context "$Context provenance"
    if ($toolName -isnot [string] -or [string]::IsNullOrWhiteSpace([string]$toolName) -or
        $receiptPathValue -isnot [string] -or [string]::IsNullOrWhiteSpace([string]$receiptPathValue) -or
        -not [System.IO.Path]::IsPathRooted([string]$receiptPathValue)) {
        throw "INVALID|$Context provenance must identify an absolute signed resolver receipt."
    }
    if ([string]$toolName -cne $ExpectedToolName) {
        throw "INVALID|$Context provenance tool '$toolName' does not match the expected canonical tool role '$ExpectedToolName'."
    }
    Assert-StandardValidationSha256 -Value $receiptSha256 -Context "$Context resolver receipt"
    $receiptPath = Get-StandardValidationFullPath -Path ([string]$receiptPathValue) -Context "$Context resolver receipt"
    Assert-StandardValidationOutsideRoot -Path $receiptPath -Root $CandidateRoot -Context "$Context resolver receipt"
    Assert-StandardValidationRegularFile -Path $receiptPath -Context "$Context resolver receipt"
    $receiptSnapshot = Get-StandardValidationJsonSnapshot -Path $receiptPath -Context "$Context resolver receipt"
    $actualReceiptSha256 = [string]$receiptSnapshot.sha256
    if ($actualReceiptSha256 -cne [string]$receiptSha256) {
        throw "BLOCKED|$Context resolver receipt hash does not match the adapter binding."
    }

    $receipt = $receiptSnapshot.value
    Assert-StandardValidationExactPropertySet -Object $receipt -Expected @(
        'schemaVersion', 'evidenceType', 'status', 'toolName', 'source', 'channel',
        'resolvedVersion', 'resolvedIdentity', 'installRoot', 'executablePath',
        'executableSha256', 'installedClosureSha256', 'launcher', 'launcherDigestSha256',
        'resolutionRunId', 'resolvedAtUtc', 'attestation'
    ) -Context "$Context resolver receipt"
    $schemaVersion = Get-StandardValidationRequiredProperty -Object $receipt -Name 'schemaVersion' -Context "$Context resolver receipt"
    $expectedChannel = if ($ExpectedToolName -ceq 'skillspector') { 'approved-source-registry' } else { 'latest-stable' }
    if (($schemaVersion -isnot [int] -and $schemaVersion -isnot [long]) -or [int64]$schemaVersion -ne 1 -or
        [string](Get-StandardValidationRequiredProperty -Object $receipt -Name 'evidenceType' -Context "$Context resolver receipt") -cne 'validation-tool-resolution' -or
        [string](Get-StandardValidationRequiredProperty -Object $receipt -Name 'status' -Context "$Context resolver receipt") -cne 'verified' -or
        [string](Get-StandardValidationRequiredProperty -Object $receipt -Name 'toolName' -Context "$Context resolver receipt") -cne $ExpectedToolName -or
        [string](Get-StandardValidationRequiredProperty -Object $receipt -Name 'channel' -Context "$Context resolver receipt") -cne $expectedChannel) {
        throw "BLOCKED|$Context resolver receipt is not a verified approved-channel tool result."
    }
    foreach ($name in @('source', 'resolvedVersion', 'resolvedIdentity', 'resolutionRunId')) {
        $value = Get-StandardValidationRequiredProperty -Object $receipt -Name $name -Context "$Context resolver receipt"
        if ($value -isnot [string] -or [string]::IsNullOrWhiteSpace([string]$value) -or [string]$value -match '[\x00-\x1F\x7F]') {
            throw "BLOCKED|$Context resolver receipt has an invalid '$name'."
        }
    }
    $receiptRunId = [guid]::Empty
    if (-not [guid]::TryParseExact([string]$receipt.resolutionRunId, 'N', [ref]$receiptRunId) -or
        $receiptRunId.ToString('N') -cne [string]$receipt.resolutionRunId) {
        throw "BLOCKED|$Context resolver receipt has an invalid resolution run ID."
    }
    if ($null -ne $RunId -and $receiptRunId.ToString('N') -cne ([guid]$RunId).ToString('N')) {
        throw "BLOCKED|$Context resolver receipt belongs to a different validation run."
    }
    $resolvedAtUtc = Assert-StandardValidationFreshTimestamp `
        -Value (Get-StandardValidationRequiredProperty -Object $receipt -Name 'resolvedAtUtc' -Context "$Context resolver receipt") `
        -Context "$Context resolver receipt" `
        -MaxAgeMinutes $script:StandardValidationMaxReceiptAgeMinutes `
        -ReferenceTime $FreshnessReferenceTime
    $installRootValue = Get-StandardValidationRequiredProperty -Object $receipt -Name 'installRoot' -Context "$Context resolver receipt"
    $executablePathValue = Get-StandardValidationRequiredProperty -Object $receipt -Name 'executablePath' -Context "$Context resolver receipt"
    if ($installRootValue -isnot [string] -or $executablePathValue -isnot [string] -or
        -not [System.IO.Path]::IsPathRooted([string]$installRootValue) -or
        -not [System.IO.Path]::IsPathRooted([string]$executablePathValue)) {
        throw "BLOCKED|$Context resolver receipt paths must be absolute."
    }
    $installRoot = Get-StandardValidationFullPath -Path ([string]$installRootValue) -Context "$Context resolver install root"
    $executablePath = Get-StandardValidationFullPath -Path ([string]$executablePathValue) -Context "$Context resolver executable"
    Assert-StandardValidationOutsideRoot -Path $installRoot -Root $CandidateRoot -Context "$Context resolver install root"
    Assert-StandardValidationOutsideRoot -Path $installRoot -Root $ArtifactsRoot -Context "$Context resolver install root"
    if (-not (Test-Path -LiteralPath $installRoot -PathType Container)) {
        throw "BLOCKED|$Context resolver install root is not present."
    }
    if (-not (Test-StandardValidationPathWithin -Path $executablePath -Root $installRoot -IncludeRoot)) {
        throw "BLOCKED|$Context resolver executable is outside its signed install root."
    }
    $pathComparison = Get-StandardValidationPathComparison -Paths @($executablePath, $CommandPath)
    if (-not [string]::Equals($executablePath, $CommandPath, $pathComparison)) {
        throw "BLOCKED|$Context command path does not match the signed resolver receipt."
    }
    Assert-StandardValidationSha256 -Value $receipt.executableSha256 -Context "$Context resolver executable"
    if ((Get-StandardValidationFileSha256 -Path $executablePath -Context "$Context resolver executable") -cne [string]$receipt.executableSha256) {
        throw "BLOCKED|$Context executable does not match its signed resolver identity."
    }
    Assert-StandardValidationSha256 -Value $receipt.installedClosureSha256 -Context "$Context installed dependency closure"
    $installedClosureSha256 = Get-StandardValidationDirectoryClosureSha256 `
        -Root $installRoot `
        -Context "$Context installed dependency closure"
    if ($installedClosureSha256 -cne [string]$receipt.installedClosureSha256) {
        throw "BLOCKED|$Context installed dependency closure does not match its signed resolver identity."
    }
    $launcher = Get-StandardValidationRequiredProperty -Object $receipt -Name 'launcher' -Context "$Context resolver receipt"
    $launcherDigest = Assert-StandardValidationLauncherIntegrity `
        -Launcher $launcher `
        -ToolName ([string]$receipt.toolName) `
        -CommandPath $executablePath `
        -InstallRoot $installRoot `
        -CandidateRoot $CandidateRoot `
        -ArtifactsRoot $ArtifactsRoot `
        -Context "$Context resolver receipt"
    Assert-StandardValidationSha256 -Value $receipt.launcherDigestSha256 -Context "$Context launcher digest"
    if ([string]$launcherDigest -cne [string]$receipt.launcherDigestSha256) {
        throw "BLOCKED|$Context launcher metadata does not match its signed resolver identity."
    }

    $attestation = Get-StandardValidationRequiredProperty -Object $receipt -Name 'attestation' -Context "$Context resolver receipt"
    Assert-StandardValidationExactPropertySet -Object $attestation -Expected @(
        'schemaVersion', 'attestationType', 'toolName', 'source', 'channel', 'status',
        'resolvedVersion', 'resolvedIdentity', 'installRoot', 'executablePath',
        'executableSha256', 'installedClosureSha256', 'launcherDigestSha256',
        'resolutionRunId', 'resolvedAtUtc', 'issuedAt', 'signature'
    ) -Context "$Context resolver attestation"
    $attestationSchemaVersion = Get-StandardValidationRequiredProperty -Object $attestation -Name 'schemaVersion' -Context "$Context resolver attestation"
    if (($attestationSchemaVersion -isnot [int] -and $attestationSchemaVersion -isnot [long]) -or [int64]$attestationSchemaVersion -ne 1 -or
        [string]$attestation.attestationType -cne 'trusted-supervisor-validation-tool-v1' -or
        [string]$attestation.toolName -cne [string]$receipt.toolName -or [string]$attestation.source -cne [string]$receipt.source -or
        [string]$attestation.channel -cne [string]$receipt.channel -or [string]$attestation.status -cne [string]$receipt.status -or
        [string]$attestation.resolvedVersion -cne [string]$receipt.resolvedVersion -or
        [string]$attestation.resolvedIdentity -cne [string]$receipt.resolvedIdentity -or
        [string]$attestation.installRoot -cne [string]$receipt.installRoot -or
        [string]$attestation.executablePath -cne [string]$receipt.executablePath -or
        [string]$attestation.executableSha256 -cne [string]$receipt.executableSha256 -or
        [string]$attestation.installedClosureSha256 -cne [string]$receipt.installedClosureSha256 -or
        [string]$attestation.launcherDigestSha256 -cne [string]$receipt.launcherDigestSha256 -or
        [string]$attestation.resolutionRunId -cne [string]$receipt.resolutionRunId) {
        throw "BLOCKED|$Context resolver attestation does not match the verified tool result."
    }
    $attestationResolvedAtUtc = Assert-StandardValidationFreshTimestamp `
        -Value (Get-StandardValidationRequiredProperty -Object $attestation -Name 'resolvedAtUtc' -Context "$Context resolver attestation") `
        -Context "$Context resolver attestation" `
        -MaxAgeMinutes $script:StandardValidationMaxReceiptAgeMinutes `
        -ReferenceTime $FreshnessReferenceTime
    if ([DateTimeOffset]::Parse($attestationResolvedAtUtc, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None) -ne
        [DateTimeOffset]::Parse($resolvedAtUtc, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None)) {
        throw "BLOCKED|$Context resolver attestation resolvedAtUtc does not match the verified tool result."
    }
    $issuedAt = Assert-StandardValidationLifecycleTimestamp -Value (Get-StandardValidationRequiredProperty -Object $attestation -Name 'issuedAt' -Context "$Context resolver attestation") -Context "$Context resolver attestation"
    if ([DateTimeOffset]::Parse($issuedAt, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None) -ne
        [DateTimeOffset]::Parse($resolvedAtUtc, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None)) {
        throw "BLOCKED|$Context resolver attestation issuedAt must match the resolver timestamp."
    }
    $fields = @{
        channel = [string]$receipt.channel
        executablePath = [string]$receipt.executablePath
        executableSha256 = [string]$receipt.executableSha256
        installedClosureSha256 = [string]$receipt.installedClosureSha256
        installRoot = [string]$receipt.installRoot
        launcherDigestSha256 = [string]$receipt.launcherDigestSha256
        issuedAt = $issuedAt
        resolvedIdentity = [string]$receipt.resolvedIdentity
        resolvedVersion = [string]$receipt.resolvedVersion
        resolutionRunId = [string]$receipt.resolutionRunId
        resolvedAtUtc = $resolvedAtUtc
        source = [string]$receipt.source
        status = [string]$receipt.status
        toolName = [string]$receipt.toolName
    }
    Assert-StandardValidationSignedReceipt -Receipt $attestation -ReceiptType 'validation-tool-v1' -Fields $fields -TrustAnchorRoot $TrustAnchorRoot -Context "$Context resolver attestation"
    return [pscustomobject][ordered]@{
        path = $receiptPath
        sha256 = [string]$receiptSha256
        installRoot = $installRoot
        executable = $executablePath
        executableSha256 = [string]$receipt.executableSha256
        installedClosureSha256 = [string]$receipt.installedClosureSha256
        launcher = $launcher
        launcherDigestSha256 = [string]$receipt.launcherDigestSha256
        toolName = [string]$receipt.toolName
        runId = $receiptRunId
        resolvedAtUtc = $resolvedAtUtc
    }

    }
    catch {
        $svPhaseState = if ($_.Exception.Message.StartsWith('CANCELLED|',[StringComparison]::Ordinal)) { 'cancelled' } else { 'failed' }
        throw
    }
    finally {
        Complete-StandardValidationPhase -Timing $svPhaseTiming -State $svPhaseState
    }
}

function Assert-StandardValidationToolReceiptUnchanged {
    param(
        [Parameter(Mandatory = $true)] $ToolReceipt,
        [Parameter(Mandatory = $true)][string] $CommandPath,
        [Parameter(Mandatory = $true)][string] $Context
    )
    $svPhaseTiming = New-StandardValidationPhase -Stage $script:StandardValidationTimingStage -Phase 'receipt-integrity' -Silent:(-not $script:StandardValidationTimingEnabled)
    $svPhaseTiming.calls = 1
    $svPhaseState = 'completed'

    try {


    Assert-StandardValidationRegularFile -Path ([string]$ToolReceipt.path) -Context "$Context resolver receipt"
    if ((Get-StandardValidationFileSha256 -Path ([string]$ToolReceipt.path) -Context "$Context resolver receipt") -cne [string]$ToolReceipt.sha256) {
        throw "FAILED|$Context signed resolver receipt changed during validation."
    }
    Assert-StandardValidationLauncherFileIdentity `
        -Path $CommandPath `
        -ExpectedSha256 ([string]$ToolReceipt.executableSha256) `
        -InstallRoot ([string]$ToolReceipt.installRoot) `
        -AllowUnixSymlink ([string]$ToolReceipt.launcher.kind -ceq 'unix-node-shim') `
        -Context "$Context command" | Out-Null
    if ((Get-StandardValidationFileSha256 -Path $CommandPath -Context "$Context command") -cne [string]$ToolReceipt.executableSha256) {
        throw "FAILED|$Context signed resolver executable changed during validation."
    }
    $currentClosureSha256 = Get-StandardValidationDirectoryClosureSha256 `
        -Root ([string]$ToolReceipt.installRoot) `
        -Context "$Context installed dependency closure"
    if ($currentClosureSha256 -cne [string]$ToolReceipt.installedClosureSha256) {
        throw "FAILED|$Context signed resolver dependency closure changed during validation."
    }
    $launcher = $ToolReceipt.launcher
    foreach ($binding in @(
        [pscustomobject]@{ path = $launcher.shimPath; hash = $launcher.shimSha256; name = 'shim' },
        [pscustomobject]@{ path = $launcher.payloadPath; hash = $launcher.payloadSha256; name = 'payload' },
        [pscustomobject]@{ path = $launcher.runtimePath; hash = $launcher.runtimeSha256; name = 'runtime' }
    )) {
        if ($null -ne $binding.path) {
            if ($binding.name -ceq 'shim') {
                Assert-StandardValidationLauncherFileIdentity `
                    -Path ([string]$binding.path) `
                    -ExpectedSha256 ([string]$binding.hash) `
                    -InstallRoot ([string]$ToolReceipt.installRoot) `
                    -AllowUnixSymlink ([string]$launcher.kind -ceq 'unix-node-shim') `
                    -Context "$Context launcher $($binding.name)" | Out-Null
            }
            else {
                Assert-StandardValidationRegularFile -Path ([string]$binding.path) -Context "$Context launcher $($binding.name)"
                if ((Get-StandardValidationFileSha256 -Path ([string]$binding.path) -Context "$Context launcher $($binding.name)") -cne [string]$binding.hash) {
                    throw "FAILED|$Context signed resolver launcher $($binding.name) changed during validation."
                }
            }
        }
    }

    }
    catch {
        $svPhaseState = if ($_.Exception.Message.StartsWith('CANCELLED|',[StringComparison]::Ordinal)) { 'cancelled' } else { 'failed' }
        throw
    }
    finally {
        Complete-StandardValidationPhase -Timing $svPhaseTiming -State $svPhaseState
    }
}

function Assert-StandardValidationArchivePrefix {
    param([AllowEmptyString()][string] $Value, [Parameter(Mandatory = $true)][string] $Context)

    if ([string]::IsNullOrEmpty($Value)) { return }
    Assert-StandardValidationSafeRelativePath -Value $Value -Context $Context
}

function Assert-StandardValidationImmutableArchiveUrl {
    param(
        [Parameter(Mandatory = $true)][string] $SourceRepository,
        [Parameter(Mandatory = $true)][string] $SourceRevision,
        [Parameter(Mandatory = $true)][string] $ArchiveUrl,
        [Parameter(Mandatory = $true)][string] $Context
    )

    $sourceUri = $null
    $archiveUri = $null
    if (-not [Uri]::TryCreate($SourceRepository, [UriKind]::Absolute, [ref]$sourceUri) -or
        -not [Uri]::TryCreate($ArchiveUrl, [UriKind]::Absolute, [ref]$archiveUri) -or
        $sourceUri.Scheme -cne 'https' -or $archiveUri.Scheme -cne 'https' -or
        -not [string]::IsNullOrEmpty($archiveUri.Query) -or -not [string]::IsNullOrEmpty($archiveUri.Fragment)) {
        throw "BLOCKED|$Context archive URL must be an HTTPS immutable URL without query or fragment."
    }
    $revisionMarker = '/' + $SourceRevision
    if ($archiveUri.AbsolutePath.IndexOf($revisionMarker, [StringComparison]::OrdinalIgnoreCase) -lt 0) {
        throw "BLOCKED|$Context archive URL must contain the exact immutable source revision."
    }
    $sourcePath = ($sourceUri.AbsolutePath.TrimEnd('/') -replace '(?i)\.git$', '')
    $archiveHostAccepted = [string]::Equals($sourceUri.Host, $archiveUri.Host, [StringComparison]::OrdinalIgnoreCase) -or
        [string]::Equals(('codeload.' + $sourceUri.Host), $archiveUri.Host, [StringComparison]::OrdinalIgnoreCase)
    $archivePath = $archiveUri.AbsolutePath.TrimEnd('/')
    $sourcePathPrefix = $sourcePath.TrimEnd('/') + '/'
    $archivePathBound = [string]::Equals($archivePath, $sourcePath, [StringComparison]::OrdinalIgnoreCase) -or
        $archivePath.StartsWith($sourcePathPrefix, [StringComparison]::OrdinalIgnoreCase)
    if (-not $archiveHostAccepted -or -not $archivePathBound) {
        throw "BLOCKED|$Context archive URL is not bound to the source repository."
    }
}

function Get-StandardValidationArchiveInventory {
    param(
        [Parameter(Mandatory = $true)][string] $ArchivePath,
        [Parameter(Mandatory = $true)][string] $ExtractionRoot,
        [AllowEmptyString()][string] $ArchivePrefix,
        [Parameter(Mandatory = $true)][string] $Context
    )

    Assert-StandardValidationRegularFile -Path $ArchivePath -Context $Context
    Assert-StandardValidationArchivePrefix -Value $ArchivePrefix -Context "$Context archivePrefix"
    if ((Test-Path -LiteralPath $ExtractionRoot -PathType Container) -and
        @(Get-ChildItem -LiteralPath $ExtractionRoot -Force -ErrorAction Stop).Count -gt 0) {
        throw "INVALID|$Context extraction root must be empty before archive extraction."
    }
    [void](New-Item -ItemType Directory -Path $ExtractionRoot -Force)
    $archive = $null
    try {
        try { $archive = [System.IO.Compression.ZipFile]::OpenRead($ArchivePath) }
        catch { throw "INVALID|$Context must be a readable ZIP archive: $($_.Exception.Message)" }
        $paths = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
        $ordinalPaths = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
        $nfcPaths = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
        $asciiCasePaths = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
        foreach ($entry in @($archive.Entries)) {
            $entryName = [string]$entry.FullName
            if ([string]::IsNullOrEmpty($entryName)) { continue }
            if ($entryName.IndexOf([char]92) -ge 0) {
                throw "INVALID|$Context contains a backslash archive entry '$entryName'."
            }
            $isDirectory = $entryName.EndsWith('/')
            $entryPath = $entryName.TrimEnd([char]'/')
            if ([string]::IsNullOrEmpty($entryPath)) {
                if ($isDirectory) { continue }
                throw "INVALID|$Context contains an empty archive entry."
            }
            if ($entryPath.StartsWith('/') -or $entryPath.IndexOf([char]':') -ge 0 -or
                $entryPath -match '(^|/)\.\.?(/|$)' -or $entryName.IndexOf('//') -ge 0) {
                throw "INVALID|$Context contains an unsafe archive entry '$entryName'."
            }
            $unixMode = ([int64]$entry.ExternalAttributes -shr 16) -band [int64]0xF000
            if ($isDirectory) {
                if ($unixMode -ne 0 -and $unixMode -ne [int64]0x4000) {
                    throw "INVALID|$Context contains a non-directory special archive entry '$entryName'."
                }
            }
            elseif ($unixMode -ne 0 -and $unixMode -ne [int64]0x8000) {
                throw "INVALID|$Context contains a non-regular archive entry '$entryName'."
            }
            $relative = $entryName
            if (-not [string]::IsNullOrEmpty($ArchivePrefix)) {
                $prefix = $ArchivePrefix.TrimEnd('/') + '/'
                if (-not $relative.StartsWith($prefix, [StringComparison]::Ordinal)) {
                    throw "INVALID|$Context archive entry '$entryName' is outside the signed archive prefix."
                }
                $relative = $relative.Substring($prefix.Length)
            }
            $relative = $relative.TrimEnd([char]'/')
            if ([string]::IsNullOrEmpty($relative)) { continue }
            Assert-StandardValidationSafeRelativePath -Value $relative -Context "$Context archive path"
            if ($isDirectory) { continue }
            if (-not $paths.Add($relative)) { throw "INVALID|$Context contains duplicate archive path '$relative'." }
            Assert-StandardValidationInventoryPathCollision `
                -Value $relative `
                -OrdinalPaths $ordinalPaths `
                -NfcPaths $nfcPaths `
                -AsciiCasePaths $asciiCasePaths `
                -Context "$Context archive path"
        }
        try { [System.IO.Compression.ZipFile]::ExtractToDirectory($ArchivePath, $ExtractionRoot) }
        catch { throw "INVALID|$Context could not be safely extracted: $($_.Exception.Message)" }
    }
    finally { if ($null -ne $archive) { $archive.Dispose() } }
    $contentRoot = if ([string]::IsNullOrEmpty($ArchivePrefix)) { $ExtractionRoot } else { Join-Path $ExtractionRoot $ArchivePrefix }
    if (-not (Test-Path -LiteralPath $contentRoot -PathType Container)) { throw "INVALID|$Context signed archive prefix is missing after extraction." }
    return [pscustomobject][ordered]@{
        root = $contentRoot
        inventory = @(Get-StandardValidationInventory -Root $contentRoot -Context "$Context extracted archive")
    }
}

function Assert-StandardValidationCandidateAcquisition {
    param(
        [Parameter(Mandatory = $true)][string] $CandidateRoot,
        [Parameter(Mandatory = $true)][string] $CandidateArchivePath,
        [Parameter(Mandatory = $true)][string] $CandidateAcquisitionEvidencePath,
        [Parameter(Mandatory = $true)][string] $TrustAnchorRoot,
        [Parameter(Mandatory = $true)][string] $ArtifactsRoot,
        [Parameter(Mandatory = $true)][string] $StagingRoot,
        [Parameter(Mandatory = $true)][string] $ExpectedSourceRepository,
        [Parameter(Mandatory = $true)][string] $ExpectedSourceRevision,
        [Parameter(Mandatory = $true)][string] $ExpectedBaseRevision,
        [Parameter(Mandatory = $true)][string] $ExpectedEventName,
        [Parameter(Mandatory = $true)][string] $CandidateArchiveSha256,
        [Parameter(Mandatory = $true)][string] $Context
    )

    $archiveFull = Get-StandardValidationFullPath -Path $CandidateArchivePath -Context "$Context archive"
    $evidenceFull = Get-StandardValidationFullPath -Path $CandidateAcquisitionEvidencePath -Context "$Context evidence"
    Assert-StandardValidationOutsideRoot -Path $archiveFull -Root $CandidateRoot -Context "$Context archive"
    Assert-StandardValidationOutsideRoot -Path $archiveFull -Root $ArtifactsRoot -Context "$Context archive"
    Assert-StandardValidationOutsideRoot -Path $evidenceFull -Root $CandidateRoot -Context "$Context evidence"
    Assert-StandardValidationOutsideRoot -Path $evidenceFull -Root $ArtifactsRoot -Context "$Context evidence"
    Assert-StandardValidationRegularFile -Path $evidenceFull -Context "$Context evidence"
    $receipt = Get-StandardValidationJson -Path $evidenceFull -Context $Context
    Assert-StandardValidationExactPropertySet -Object $receipt -Expected @('schemaVersion', 'evidenceType', 'status', 'sourceRepository', 'sourceRevision', 'baseRevision', 'eventName', 'archiveUrl', 'archivePrefix', 'archiveSha256', 'contentSha256', 'signature') -Context $Context
    if ($receipt.schemaVersion -ne 1 -or [string]$receipt.evidenceType -cne 'candidate-acquisition' -or [string]$receipt.status -cne 'acquired') {
        throw "BLOCKED|$Context is not a successful candidate acquisition receipt."
    }
    foreach ($pair in @(
        @{ Name = 'sourceRepository'; Value = $ExpectedSourceRepository },
        @{ Name = 'sourceRevision'; Value = $ExpectedSourceRevision },
        @{ Name = 'baseRevision'; Value = $ExpectedBaseRevision },
        @{ Name = 'eventName'; Value = $ExpectedEventName }
    )) {
        if ([string]$receipt.($pair.Name) -cne [string]$pair.Value) { throw "BLOCKED|$Context is bound to a different $($pair.Name)." }
    }
    Assert-StandardValidationSourceRepository -Value ([string]$receipt.sourceRepository)
    Assert-StandardValidationRevision -Value ([string]$receipt.sourceRevision) -Context "$Context sourceRevision"
    Assert-StandardValidationRevision -Value ([string]$receipt.baseRevision) -Context "$Context baseRevision"
    Assert-StandardValidationArchivePrefix -Value ([string]$receipt.archivePrefix) -Context "$Context archivePrefix"
    Assert-StandardValidationSha256 -Value $receipt.archiveSha256 -Context "$Context archiveSha256"
    Assert-StandardValidationSha256 -Value $receipt.contentSha256 -Context "$Context contentSha256"
    Assert-StandardValidationSha256 -Value $CandidateArchiveSha256 -Context 'CandidateArchiveSha256'
    if ([string]$receipt.archiveSha256 -cne $CandidateArchiveSha256) { throw "BLOCKED|$Context archive hash does not match the invocation." }
    if ($receipt.archivePrefix -isnot [string] -or $receipt.archiveUrl -isnot [string]) { throw "BLOCKED|$Context archivePrefix and archiveUrl must be explicit strings." }
    Assert-StandardValidationImmutableArchiveUrl -SourceRepository ([string]$receipt.sourceRepository) -SourceRevision ([string]$receipt.sourceRevision) -ArchiveUrl ([string]$receipt.archiveUrl) -Context $Context
    $archiveHash = Get-StandardValidationFileSha256 -Path $archiveFull -Context "$Context archive"
    if ($archiveHash -cne [string]$receipt.archiveSha256) { throw "FAILED|$Context acquired archive hash changed or was not provider-verified." }
    $payloadFields = @{
        archivePrefix = [string]$receipt.archivePrefix; archiveSha256 = [string]$receipt.archiveSha256; archiveUrl = [string]$receipt.archiveUrl
        baseRevision = [string]$receipt.baseRevision; contentSha256 = [string]$receipt.contentSha256; eventName = [string]$receipt.eventName
        sourceRepository = [string]$receipt.sourceRepository; sourceRevision = [string]$receipt.sourceRevision
    }
    Assert-StandardValidationSignedReceipt -Receipt $receipt -ReceiptType 'candidate-acquisition-v1' -Fields $payloadFields -TrustAnchorRoot $TrustAnchorRoot -Context $Context
    $archiveResult = Get-StandardValidationArchiveInventory -ArchivePath $archiveFull -ExtractionRoot $StagingRoot -ArchivePrefix ([string]$receipt.archivePrefix) -Context $Context
    $candidateInventory = Get-StandardValidationInventory -Root $CandidateRoot -Context 'candidate acquisition target'
    $archiveContentSha256 = Get-StandardValidationInventorySha256 -Inventory $archiveResult.inventory
    $candidateContentSha256 = Get-StandardValidationInventorySha256 -Inventory $candidateInventory
    if ($archiveContentSha256 -cne [string]$receipt.contentSha256 -or $candidateContentSha256 -cne [string]$receipt.contentSha256 -or
        $archiveContentSha256 -cne $candidateContentSha256) {
        throw 'BLOCKED|Candidate root does not match the signed provider-acquired archive tree.'
    }
    return [pscustomobject][ordered]@{
        verified = $true; status = 'verified'; evidencePath = $evidenceFull; evidenceSha256 = Get-StandardValidationFileSha256 -Path $evidenceFull -Context "$Context evidence"
        archivePath = $archiveFull; archiveUrl = [string]$receipt.archiveUrl; archiveSha256 = [string]$receipt.archiveSha256
        sourceRepository = [string]$receipt.sourceRepository; sourceRevision = [string]$receipt.sourceRevision; baseRevision = [string]$receipt.baseRevision; eventName = [string]$receipt.eventName
        contentSha256 = [string]$receipt.contentSha256; archivePrefix = [string]$receipt.archivePrefix
    }
}

function Assert-StandardValidationCandidateAcquisitionArtifactsUnchanged {
    param(
        [string] $ArchivePath,
        [string] $ExpectedArchiveSha256,
        [string] $EvidencePath,
        [string] $ExpectedEvidenceSha256,
        [Parameter(Mandatory = $true)][string] $Context
    )

    $hasArchive = -not [string]::IsNullOrWhiteSpace($ArchivePath)
    $hasExpectedArchive = -not [string]::IsNullOrWhiteSpace($ExpectedArchiveSha256)
    $hasEvidence = -not [string]::IsNullOrWhiteSpace($EvidencePath)
    $hasExpectedEvidence = -not [string]::IsNullOrWhiteSpace($ExpectedEvidenceSha256)
    if (-not ($hasArchive -or $hasExpectedArchive -or $hasEvidence -or $hasExpectedEvidence)) { return }
    if (-not ($hasArchive -and $hasExpectedArchive -and $hasEvidence -and $hasExpectedEvidence)) {
        throw "BLOCKED|$Context candidate acquisition artifact binding is incomplete."
    }

    Assert-StandardValidationSha256 -Value $ExpectedArchiveSha256 -Context "$Context archiveSha256"
    Assert-StandardValidationSha256 -Value $ExpectedEvidenceSha256 -Context "$Context evidenceSha256"
    $archiveFull = Get-StandardValidationFullPath -Path $ArchivePath -Context "$Context archive"
    $evidenceFull = Get-StandardValidationFullPath -Path $EvidencePath -Context "$Context evidence"
    Assert-StandardValidationRegularFile -Path $archiveFull -Context "$Context archive"
    Assert-StandardValidationRegularFile -Path $evidenceFull -Context "$Context evidence"
    $archiveSha256 = Get-StandardValidationFileSha256 -Path $archiveFull -Context "$Context archive"
    $evidenceSha256 = Get-StandardValidationFileSha256 -Path $evidenceFull -Context "$Context evidence"
    if ($archiveSha256 -cne $ExpectedArchiveSha256) {
        throw "FAILED|$Context candidate archive changed during validation."
    }
    if ($evidenceSha256 -cne $ExpectedEvidenceSha256) {
        throw "FAILED|$Context candidate acquisition receipt changed during validation."
    }
}

function Assert-StandardValidationAuthoritySnapshot {
    param(
        [Parameter(Mandatory = $true)][string] $RepositoryRoot,
        [Parameter(Mandatory = $true)][string] $AuthorityRevision,
        [Parameter(Mandatory = $true)][string] $AuthorityArchivePath,
        [Parameter(Mandatory = $true)][string] $AuthoritySnapshotEvidencePath,
        [Parameter(Mandatory = $true)][string] $TrustAnchorRoot,
        [Parameter(Mandatory = $true)][string] $ArtifactsRoot,
        [Parameter(Mandatory = $true)][string] $StagingRoot,
        [Parameter(Mandatory = $true)][string] $Context
    )

    Assert-StandardValidationRevision -Value $AuthorityRevision -Context 'AuthorityRevision'
    $archiveFull = Get-StandardValidationFullPath -Path $AuthorityArchivePath -Context "$Context archive"
    $evidenceFull = Get-StandardValidationFullPath -Path $AuthoritySnapshotEvidencePath -Context "$Context evidence"
    foreach ($path in @($archiveFull, $evidenceFull)) {
        Assert-StandardValidationOutsideRoot -Path $path -Root $RepositoryRoot -Context "$Context external artifact"
        Assert-StandardValidationOutsideRoot -Path $path -Root $ArtifactsRoot -Context "$Context external artifact"
    }
    Assert-StandardValidationRegularFile -Path $evidenceFull -Context "$Context evidence"
    $receipt = Get-StandardValidationJson -Path $evidenceFull -Context $Context
    Assert-StandardValidationExactPropertySet -Object $receipt -Expected @('schemaVersion', 'evidenceType', 'status', 'repository', 'revision', 'archiveUrl', 'archivePrefix', 'archiveSha256', 'snapshotInventorySha256', 'selectedFiles', 'signature') -Context $Context
    if ($receipt.schemaVersion -ne 1 -or [string]$receipt.evidenceType -cne 'authority-snapshot' -or [string]$receipt.status -cne 'acquired') {
        throw "BLOCKED|$Context is not a successful authority snapshot receipt."
    }
    if ([string]$receipt.repository -cne $script:StandardValidationAuthorityRepository -or [string]$receipt.revision -cne $AuthorityRevision) {
        throw "BLOCKED|$Context is not bound to the fixed central authority revision."
    }
    if ([string]$receipt.archiveUrl -notmatch ("^https://(?:github\\.com/SyuanTsai/SyuanTsai-AI-Instructions/archive/{0}\\.zip|codeload\\.github\\.com/SyuanTsai/SyuanTsai-AI-Instructions/zip/{0})$" -f [regex]::Escape($AuthorityRevision))) {
        throw "BLOCKED|$Context archive URL is not an immutable central-authority URL."
    }
    if ($receipt.archivePrefix -isnot [string]) { throw "BLOCKED|$Context archivePrefix must be an explicit string." }
    Assert-StandardValidationArchivePrefix -Value ([string]$receipt.archivePrefix) -Context "$Context archivePrefix"
    Assert-StandardValidationSha256 -Value $receipt.archiveSha256 -Context "$Context archiveSha256"
    Assert-StandardValidationSha256 -Value $receipt.snapshotInventorySha256 -Context "$Context snapshotInventorySha256"
    $expectedFiles = @(
        'docs/standards/internal-source-continuation.json',
        'docs/standards/schemas/internal-source-continuation-v1.schema.json',
        'docs/standards/schemas/internal-source-review-assessment-v1.schema.json',
        'docs/standards/schemas/standard-semantic-consent-evidence-v2.schema.json',
        'docs/standards/schemas/standard-validation-adapter-v1.schema.json',
        'docs/standards/schemas/standard-validation-evidence-v1.schema.json',
        'docs/standards/schemas/skillspector-approved-sources-v1.schema.json',
        'docs/standards/schemas/static-native-profile-execution-v1.schema.json',
        'docs/standards/schemas/static-parser-host-ownership-v1.schema.json',
        'docs/standards/schemas/static-parser-profile-execution-v1.schema.json',
        'docs/standards/schemas/validation-security-gate-v1.schema.json',
        'docs/standards/standard-validation-contract-v1.json',
        'docs/standards/skillspector-approved-sources.json',
        'docs/standards/static-parser-host-ownership.json',
        'docs/standards/trust-anchors/human-approval-public-key.xml',
        'docs/standards/trust-anchors/trusted-supervisor-public-key.xml',
        'docs/standards/validation-security-gate.json',
        'docs/standards/validation-toolchain.json',
        'scripts/Get-StandardPowerShellSyntaxProof.ps1',
        'scripts/Invoke-StandardAuthorityGate.ps1',
        'scripts/Invoke-StandardStaticScan.ps1',
        'scripts/Invoke-StandardValidation.ps1',
        'scripts/Resolve-StandardValidationTool.ps1',
        'scripts/StandardSemanticBridge.psm1',
        'scripts/standard_static_powershell.py'
    )
    if ($receipt.selectedFiles -isnot [array] -or @($receipt.selectedFiles).Count -ne $expectedFiles.Count) { throw "BLOCKED|$Context selected file inventory is incomplete." }
    $selected = @()
    for ($index = 0; $index -lt $expectedFiles.Count; $index++) {
        $entry = $receipt.selectedFiles[$index]
        Assert-StandardValidationExactPropertySet -Object $entry -Expected @('path', 'sha256') -Context "$Context selected file $($index + 1)"
        if ([string]$entry.path -cne $expectedFiles[$index]) { throw "BLOCKED|$Context selected file order or path is not canonical." }
        Assert-StandardValidationSha256 -Value $entry.sha256 -Context "$Context selected file $($entry.path)"
        $selected += [pscustomobject][ordered]@{ path = [string]$entry.path; sha256 = [string]$entry.sha256 }
    }
    if ((Get-StandardValidationSelectedFilesSha256 -Files $selected) -cne [string]$receipt.snapshotInventorySha256) { throw "BLOCKED|$Context selected file inventory is not self-consistent." }
    $payloadFields = @{
        archivePrefix = [string]$receipt.archivePrefix; archiveSha256 = [string]$receipt.archiveSha256; archiveUrl = [string]$receipt.archiveUrl
        repository = [string]$receipt.repository; revision = [string]$receipt.revision; selectedFilesSha256 = [string]$receipt.snapshotInventorySha256
    }
    Assert-StandardValidationSignedReceipt -Receipt $receipt -ReceiptType 'authority-snapshot-v1' -Fields $payloadFields -TrustAnchorRoot $TrustAnchorRoot -Context $Context
    $archiveHash = Get-StandardValidationFileSha256 -Path $archiveFull -Context "$Context archive"
    if ($archiveHash -cne [string]$receipt.archiveSha256) { throw "FAILED|$Context authority archive hash changed or was not provider-verified." }
    $archiveResult = Get-StandardValidationArchiveInventory -ArchivePath $archiveFull -ExtractionRoot $StagingRoot -ArchivePrefix ([string]$receipt.archivePrefix) -Context $Context
    foreach ($entry in $selected) {
        $currentPath = Join-Path $RepositoryRoot $entry.path
        Assert-StandardValidationRegularFile -Path $currentPath -Context "$Context current selected file"
        if ((Get-StandardValidationFileSha256 -Path $currentPath -Context "$Context current selected file") -cne $entry.sha256) {
            throw "FAILED|$Context current authority file changed: $($entry.path)"
        }
        $archivePath = Join-Path $archiveResult.root $entry.path
        if ((Get-StandardValidationFileSha256 -Path $archivePath -Context "$Context archive selected file") -cne $entry.sha256) {
            throw "BLOCKED|$Context archive selected file does not match the signed authority snapshot: $($entry.path)"
        }
    }
    return [pscustomobject][ordered]@{
        verified = $true; status = 'verified'; repository = [string]$receipt.repository; revision = [string]$receipt.revision
        archivePath = $archiveFull; archiveUrl = [string]$receipt.archiveUrl; archivePrefix = [string]$receipt.archivePrefix; archiveSha256 = [string]$receipt.archiveSha256
        snapshotEvidencePath = $evidenceFull; snapshotEvidenceSha256 = Get-StandardValidationFileSha256 -Path $evidenceFull -Context "$Context evidence"
        snapshotInventorySha256 = [string]$receipt.snapshotInventorySha256; selectedFiles = $selected
    }
}

function Assert-StandardValidationSafeRelativePath {
    param([Parameter(Mandatory = $true)][string] $Value, [Parameter(Mandatory = $true)][string] $Context)
    $svMetric = if ($null -ne $script:StandardValidationClosureTiming) { $script:StandardValidationClosureTiming.path } else { $null }
    $svMetricStart = [Diagnostics.Stopwatch]::GetTimestamp()
    try {


    if ([string]::IsNullOrEmpty($Value) -or
        $Value.IndexOf([char]92) -ge 0 -or $Value.IndexOf([char]':') -ge 0 -or $Value.StartsWith('/')) {
        throw "INVALID|$Context must be a safe repository-relative path."
    }
    foreach ($character in $Value.ToCharArray()) {
        $codePoint = [int][char]$character
        if (($codePoint -ge 0 -and $codePoint -le 0x1F) -or $codePoint -eq 0x7F) {
            throw "INVALID|$Context must not contain control characters."
        }
    }
    try {
        $utf8 = New-Object System.Text.UTF8Encoding($false, $true)
        $roundTrip = $utf8.GetString($utf8.GetBytes($Value))
        if ($roundTrip -cne $Value) { throw 'UTF-8 round-trip changed the path.' }
    }
    catch {
        throw "INVALID|$Context must be a valid UTF-8 path: $($_.Exception.Message)"
    }
    $segments = $Value.Split('/')
    if ($segments.Count -eq 0) { throw "INVALID|$Context must be a safe repository-relative path." }
    foreach ($segment in $segments) {
        if ([string]::IsNullOrEmpty($segment) -or $segment -ceq '.' -or $segment -ceq '..') {
            throw "INVALID|$Context must not contain empty, dot, or dot-dot path segments."
        }
    }

    }
    finally {
        if ($null -ne $svMetric) {
            $svMetric.ticks += [Diagnostics.Stopwatch]::GetTimestamp() - $svMetricStart
            Update-StandardValidationPhase -Timing $svMetric -Files 1
        }
    }
}

function Get-StandardValidationAsciiCaseFold {
    param([Parameter(Mandatory = $true)][string] $Value)

    $builder = New-Object System.Text.StringBuilder
    foreach ($character in $Value.ToCharArray()) {
        $codePoint = [int][char]$character
        if ($codePoint -ge [int][char]'A' -and $codePoint -le [int][char]'Z') {
            [void]$builder.Append([char]($codePoint + 32))
        }
        else { [void]$builder.Append($character) }
    }
    return $builder.ToString()
}

function Assert-StandardValidationInventoryPathCollision {
    param(
        [Parameter(Mandatory = $true)][string] $Value,
        [Parameter(Mandatory = $true)] $OrdinalPaths,
        [Parameter(Mandatory = $true)] $NfcPaths,
        [Parameter(Mandatory = $true)] $AsciiCasePaths,
        [Parameter(Mandatory = $true)][string] $Context
    )
    $svMetric = if ($null -ne $script:StandardValidationClosureTiming) { $script:StandardValidationClosureTiming.collision } else { $null }
    $svMetricStart = [Diagnostics.Stopwatch]::GetTimestamp()
    try {


    if (-not $OrdinalPaths.Add($Value)) {
        throw "INVALID|$Context contains a duplicate path '$Value'."
    }
    $nfc = $Value.Normalize([System.Text.NormalizationForm]::FormC)
    if ($NfcPaths.ContainsKey($nfc) -and [string]$NfcPaths[$nfc] -cne $Value) {
        throw "INVALID|$Context contains Unicode-normalization-colliding paths '$($NfcPaths[$nfc])' and '$Value'."
    }
    $NfcPaths[$nfc] = $Value
    $asciiCase = Get-StandardValidationAsciiCaseFold -Value $nfc
    if ($AsciiCasePaths.ContainsKey($asciiCase) -and [string]$AsciiCasePaths[$asciiCase] -cne $Value) {
        throw "INVALID|$Context contains ASCII-case-colliding paths '$($AsciiCasePaths[$asciiCase])' and '$Value'."
    }
    $AsciiCasePaths[$asciiCase] = $Value

    }
    finally {
        if ($null -ne $svMetric) {
            $svMetric.ticks += [Diagnostics.Stopwatch]::GetTimestamp() - $svMetricStart
            Update-StandardValidationPhase -Timing $svMetric -Files 1
        }
    }
}

function Get-StandardValidationSymlinkTarget {
    param([Parameter(Mandatory = $true)] $Item, [Parameter(Mandatory = $true)][string] $Context)

    foreach ($propertyName in @('LinkTarget', 'Target')) {
        $property = $Item.PSObject.Properties[$propertyName]
        if ($null -ne $property -and $property.Value -is [string] -and
            -not [string]::IsNullOrWhiteSpace([string]$property.Value)) {
            return [string]$property.Value
        }
    }
    throw "INVALID|$Context cannot read the symbolic-link target: $($Item.FullName)"
}

function Get-StandardValidationSymlinkIdentitySha256 {
    param(
        [Parameter(Mandatory = $true)][string] $Target,
        [Parameter(Mandatory = $true)][string] $ResolvedRelativeTarget
    )

    return Get-StandardValidationTextSha256 -Value "symbolicLinkTarget=$Target`nresolvedTarget=$ResolvedRelativeTarget`n"
}

function Get-StandardValidationSafeUnixSymlinkEntry {
    param(
        [Parameter(Mandatory = $true)] $Item,
        [Parameter(Mandatory = $true)][string] $Root,
        [Parameter(Mandatory = $true)][string] $Context
    )

    # PowerShell on Unix can report a symlink as a non-container item. The
    # resolved target, not PSIsContainer on the link itself, is the
    # authoritative regular-file-or-directory check below.
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Unix) {
        throw "INVALID|$Context contains an unsupported reparse point: $($Item.FullName)"
    }
    $target = Get-StandardValidationSymlinkTarget -Item $Item -Context $Context
    if ($target -match '[\x00-\x1F\x7F]' -or $target.Contains('\') -or $target.Contains(':')) {
        throw "INVALID|$Context contains an unsafe symbolic-link target: '$target'."
    }
    $rootFull = [IO.Path]::GetFullPath($Root).TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
    $parentFull = [IO.Path]::GetFullPath((Split-Path -Parent $Item.FullName))
    try {
        $targetFull = if ([IO.Path]::IsPathRooted($target)) {
            [IO.Path]::GetFullPath($target)
        }
        else {
            [IO.Path]::GetFullPath((Join-Path $parentFull $target))
        }
    }
    catch {
        throw "INVALID|$Context contains an invalid symbolic-link target '$target': $($_.Exception.Message)"
    }
    $pathComparison = Get-StandardValidationPathComparison -Paths @($targetFull, $rootFull)
    $rootPrefix = $rootFull + [IO.Path]::DirectorySeparatorChar
    if ([string]::Equals($targetFull, $rootFull, $pathComparison) -or
        -not $targetFull.StartsWith($rootPrefix, $pathComparison)) {
        throw "INVALID|$Context symbolic-link target escapes the install root: '$target'."
    }
    $targetItem = Get-Item -Force -LiteralPath $targetFull -ErrorAction Stop
    if ((-not $targetItem.PSIsContainer -and $targetItem -isnot [IO.FileInfo]) -or
        ($targetItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw "INVALID|$Context symbolic-link target must be a non-reparse regular file or directory: '$target'."
    }
    $relativeTarget = $targetFull.Substring($rootFull.Length).TrimStart([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
    $relativeTarget = $relativeTarget.Replace([IO.Path]::DirectorySeparatorChar, '/').Replace([IO.Path]::AltDirectorySeparatorChar, '/')
    Assert-StandardValidationSafeRelativePath -Value $relativeTarget -Context "$Context symbolic-link target"
    $relative = $Item.FullName.Substring($rootFull.Length).TrimStart([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
    $relative = $relative.Replace([IO.Path]::DirectorySeparatorChar, '/').Replace([IO.Path]::AltDirectorySeparatorChar, '/')
    Assert-StandardValidationSafeRelativePath -Value $relative -Context "$Context inventory path"
    return [pscustomobject][ordered]@{
        path = $relative
        sha256 = Get-StandardValidationSymlinkIdentitySha256 -Target $target -ResolvedRelativeTarget $relativeTarget
    }
}

function Assert-StandardValidationNoReparsePoints {
    param([Parameter(Mandatory = $true)][string] $Root, [Parameter(Mandatory = $true)][string] $Context)

    $rootItem = Get-Item -LiteralPath $Root -ErrorAction Stop
    if (Test-StandardValidationReparseItem -Item $rootItem) {
        throw "INVALID|$Context root must not be a reparse point."
    }
    foreach ($item in @(Get-ChildItem -LiteralPath $Root -Recurse -Force -ErrorAction Stop)) {
        if (Test-StandardValidationReparseItem -Item $item) {
            throw "INVALID|$Context contains a reparse point: $($item.FullName)"
        }
        if (-not $item.PSIsContainer -and $item -isnot [System.IO.FileInfo]) {
            throw "INVALID|$Context contains a non-regular filesystem entry: $($item.FullName)"
        }
    }
}

function Write-StandardValidationPhaseDiagnostic {
    param($Timing,[string]$State)
    if ($Timing.silent) { return }
    try {
        $record = [ordered]@{
            stage = $Timing.stage
            phase = $Timing.phase
            state = $State
            calls = $Timing.calls
            files = $Timing.files
            bytes = $Timing.bytes
            elapsedSeconds = [Math]::Round($(if($Timing.aggregate){$Timing.ticks / [double][Diagnostics.Stopwatch]::Frequency}else{$Timing.watch.Elapsed.TotalSeconds}), 6)
        }
        [Console]::Error.WriteLine('[StandardValidation timing] ' + (ConvertTo-Json -InputObject $record -Compress))
    }
    catch {
        # A diagnostic sink must not replace a validation result or exception.
    }
}

function New-StandardValidationPhase {
    param([string]$Stage='validation',[Parameter(Mandatory)][string]$Phase,[switch]$Aggregate,[switch]$Silent)
    $safeStage = if ($Stage -cmatch '^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$') { $Stage } else { 'validation' }
    $safePhase = if ($Phase -cmatch '^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$') { $Phase } else { 'phase' }
    $timing = [pscustomobject]@{
        stage=$safeStage; phase=$safePhase; watch=[Diagnostics.Stopwatch]::StartNew()
        calls=[long]0; files=[long]0; bytes=[long]0; nextHeartbeat=[double]30; heartbeats=0
        aggregate=[bool]$Aggregate; ticks=[long]0
        silent=[bool]$Silent
    }
    Write-StandardValidationPhaseDiagnostic -Timing $timing -State 'started'
    return $timing
}

function Update-StandardValidationPhase {
    param([Parameter(Mandatory)]$Timing,[long]$Calls=1,[long]$Files=0,[long]$Bytes=0)
    $Timing.calls += $Calls
    $Timing.files += $Files
    $Timing.bytes += $Bytes
    if ($Timing.heartbeats -lt 120 -and $Timing.watch.Elapsed.TotalSeconds -ge $Timing.nextHeartbeat) {
        Write-StandardValidationPhaseDiagnostic -Timing $Timing -State 'heartbeat'
        $Timing.heartbeats++
        $Timing.nextHeartbeat = $Timing.watch.Elapsed.TotalSeconds + 30
    }
}

function Complete-StandardValidationPhase {
    param([Parameter(Mandatory)]$Timing,[ValidateSet('completed','failed','cancelled')][string]$State='completed')
    Write-StandardValidationPhaseDiagnostic -Timing $Timing -State $State
}

function Invoke-StandardValidationTimedPhase {
    param([string]$Stage='validation',[Parameter(Mandatory)][string]$Phase,[Parameter(Mandatory)][scriptblock]$Action,[switch]$Silent)
    $phaseDiagnosticTiming = New-StandardValidationPhase -Stage $Stage -Phase $Phase -Silent:$Silent
    $phaseDiagnosticTerminalState = 'completed'
    try { & $Action $phaseDiagnosticTiming }
    catch {
        $phaseDiagnosticTerminalState = if ($_.Exception.Message.StartsWith('CANCELLED|',[StringComparison]::Ordinal)) { 'cancelled' } else { 'failed' }
        throw
    }
    finally { Complete-StandardValidationPhase -Timing $phaseDiagnosticTiming -State $phaseDiagnosticTerminalState }
}

function Get-StandardValidationInventory {
    param([Parameter(Mandatory = $true)][string] $Root, [Parameter(Mandatory = $true)][string] $Context)
    $svPhaseTiming = New-StandardValidationPhase -Stage $script:StandardValidationTimingStage -Phase 'file-inventory' -Silent:(-not $script:StandardValidationTimingEnabled)
    $svPhaseTiming.calls = 1
    $svPhaseState = 'completed'

    try {


    Assert-StandardValidationNoReparsePoints -Root $Root -Context $Context
    $fullRoot = (Get-StandardValidationFullPath -Path $Root -Context $Context).TrimEnd(
        [System.IO.Path]::DirectorySeparatorChar,
        [System.IO.Path]::AltDirectorySeparatorChar
    )
    $entries = @()
    $ordinalPaths = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    $nfcPaths = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
    $asciiCasePaths = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
    foreach ($file in @(Get-ChildItem -LiteralPath $fullRoot -Recurse -File -Force -ErrorAction Stop)) {
        if ($file -isnot [System.IO.FileInfo]) {
            throw "INVALID|$Context contains a non-regular filesystem entry: $($file.FullName)"
        }
        $relative = $file.FullName.Substring($fullRoot.Length).TrimStart(
            [System.IO.Path]::DirectorySeparatorChar,
            [System.IO.Path]::AltDirectorySeparatorChar
        ).Replace([System.IO.Path]::DirectorySeparatorChar, '/').Replace([System.IO.Path]::AltDirectorySeparatorChar, '/')
        Assert-StandardValidationSafeRelativePath -Value $relative -Context "$Context inventory path"
        Assert-StandardValidationInventoryPathCollision `
            -Value $relative `
            -OrdinalPaths $ordinalPaths `
            -NfcPaths $nfcPaths `
            -AsciiCasePaths $asciiCasePaths `
            -Context "$Context inventory path"
        $svPhaseTiming.files++
        try { $svPhaseTiming.bytes += [long]$file.Length } catch { }
        $entries += [pscustomobject][ordered]@{
            path = $relative
            sha256 = (Get-StandardValidationFileSha256 -Path $file.FullName -Context $Context)
            length = [int64]$file.Length
        }
        Update-StandardValidationPhase -Timing $svPhaseTiming -Calls 0
    }
    if ($entries.Count -eq 0) { throw "INVALID|$Context must contain at least one file." }
    return ,(Sort-StandardValidationInventory -Inventory $entries)

    }
    catch {
        $svPhaseState = if ($_.Exception.Message.StartsWith('CANCELLED|',[StringComparison]::Ordinal)) { 'cancelled' } else { 'failed' }
        throw
    }
    finally {
        Complete-StandardValidationPhase -Timing $svPhaseTiming -State $svPhaseState
    }
}

function Get-StandardValidationInventorySha256 {
    param([Parameter(Mandatory = $true)] $Inventory)

    $ordered = Sort-StandardValidationInventory -Inventory $Inventory
    $canonical = ($ordered | ForEach-Object { "$($_.path)`t$($_.sha256)`n" }) -join ''
    return Get-StandardValidationTextSha256 -Value $canonical
}

function Get-StandardValidationDirectoryClosureSha256 {
    param(
        [Parameter(Mandatory = $true)][string] $Root,
        [Parameter(Mandatory = $true)][string] $Context
    )
    $svPhaseTiming = New-StandardValidationPhase -Stage $script:StandardValidationTimingStage -Phase 'installed-closure' -Silent:(-not $script:StandardValidationTimingEnabled)
    $svPhaseTiming.calls = 1
    $svPhaseState = 'completed'
    $svPreviousClosureTiming = $script:StandardValidationClosureTiming
    $script:StandardValidationClosureTiming = [pscustomobject]@{
        path = New-StandardValidationPhase -Stage $script:StandardValidationTimingStage -Phase 'closure-safe-path' -Aggregate -Silent:(-not $script:StandardValidationTimingEnabled)
        collision = New-StandardValidationPhase -Stage $script:StandardValidationTimingStage -Phase 'closure-path-collision' -Aggregate -Silent:(-not $script:StandardValidationTimingEnabled)
        hash = New-StandardValidationPhase -Stage $script:StandardValidationTimingStage -Phase 'closure-content-hash' -Aggregate -Silent:(-not $script:StandardValidationTimingEnabled)
    }
    try {


    $fullRoot = [IO.Path]::GetFullPath($Root).TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
    $rootItem = Get-Item -Force -LiteralPath $fullRoot -ErrorAction Stop
    if (-not $rootItem.PSIsContainer -or
        ($rootItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw "INVALID|$Context root must be a regular non-reparse directory: $fullRoot"
    }
    $entries = New-Object 'System.Collections.Generic.List[object]'
    $ordinalPaths = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    $nfcPaths = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
    $asciiCasePaths = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
    $svClosureItems = @(Invoke-StandardValidationTimedPhase -Stage $script:StandardValidationTimingStage -Phase 'closure-enumeration' -Silent:(-not $script:StandardValidationTimingEnabled) -Action {
    param($svEnumerationTiming)
    $svEnumerationTiming.calls = 1
    $svEnumerated = @(Get-ChildItem -LiteralPath $fullRoot -Recurse -Force -ErrorAction Stop | ForEach-Object {
        $svFile = $_
        $svFileCount = if (-not $svFile.PSIsContainer) { 1 } else { 0 }
        $svFileBytes = 0
        if ($svFile -is [IO.FileInfo] -and ($svFile.Attributes -band [IO.FileAttributes]::ReparsePoint) -eq 0) {
            try { $svFileBytes = [long]$svFile.Length } catch { }
        }
        Update-StandardValidationPhase -Timing $svEnumerationTiming -Calls 0 -Files $svFileCount -Bytes $svFileBytes
        $svFile
    })
    $svEnumerated
})
foreach ($item in $svClosureItems) {
        if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            # Preserve safe Unix tool/package symlink layouts while binding
            # each target identity into the revalidated closure.
            $symlinkEntry = Get-StandardValidationSafeUnixSymlinkEntry -Item $item -Root $fullRoot -Context $Context
            Assert-StandardValidationInventoryPathCollision `
                -Value ([string]$symlinkEntry.path) `
                -OrdinalPaths $ordinalPaths `
                -NfcPaths $nfcPaths `
                -AsciiCasePaths $asciiCasePaths `
                -Context $Context
            [void]$entries.Add($symlinkEntry)
            continue
        }
        if ($item.PSIsContainer) { continue }
        if ($item -isnot [IO.FileInfo]) {
            throw "INVALID|$Context contains a non-regular filesystem entry: $($item.FullName)"
        }
        $relative = $item.FullName.Substring($fullRoot.Length).TrimStart([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
        $relative = $relative.Replace([IO.Path]::DirectorySeparatorChar, '/').Replace([IO.Path]::AltDirectorySeparatorChar, '/')
        Assert-StandardValidationSafeRelativePath -Value $relative -Context "$Context inventory path"
        Assert-StandardValidationInventoryPathCollision `
            -Value $relative `
            -OrdinalPaths $ordinalPaths `
            -NfcPaths $nfcPaths `
            -AsciiCasePaths $asciiCasePaths `
            -Context $Context
        $svFileBytes = 0
        try { $svFileBytes = [long]$item.Length } catch { }
        $svPhaseTiming.files++
        $svPhaseTiming.bytes += $svFileBytes
        $script:StandardValidationClosureTiming.hash.bytes += $svFileBytes
        [void]$entries.Add([pscustomobject][ordered]@{
                path = $relative
                sha256 = Get-StandardValidationFileSha256 -Path $item.FullName -Context $Context
            })
    }
    if ($entries.Count -eq 0) { throw "INVALID|$Context must contain at least one file or approved Unix symlink." }
    $ordered = Sort-StandardValidationInventory -Inventory $entries
    $canonical = ($ordered | ForEach-Object { "$($_.path)`t$($_.sha256)`n" }) -join ''
    return Get-StandardValidationTextSha256 -Value $canonical

    }
    catch {
        $svPhaseState = if ($_.Exception.Message.StartsWith('CANCELLED|',[StringComparison]::Ordinal)) { 'cancelled' } else { 'failed' }
        throw
    }
    finally {
        foreach($svMetric in @($script:StandardValidationClosureTiming.path,$script:StandardValidationClosureTiming.collision,$script:StandardValidationClosureTiming.hash)) {
            Complete-StandardValidationPhase -Timing $svMetric -State $svPhaseState
        }
        $script:StandardValidationClosureTiming = $svPreviousClosureTiming
        Complete-StandardValidationPhase -Timing $svPhaseTiming -State $svPhaseState
    }
}

function Sort-StandardValidationInventory {
    param([Parameter(Mandatory = $true)] $Inventory)
    $svPhaseTiming = New-StandardValidationPhase -Stage $script:StandardValidationTimingStage -Phase 'inventory-sort' -Silent:(-not $script:StandardValidationTimingEnabled)
    $svPhaseTiming.calls = 1
    $svPhaseState = 'completed'

    try {


    $groups = New-Object 'System.Collections.Generic.SortedDictionary[string,object]' ([StringComparer]::Ordinal)
    # Enumerate through the pipeline to preserve generic List[object] entries.
    $inventoryItems = @($Inventory | ForEach-Object { $_ })
    foreach ($entry in $inventoryItems) {
        $svPhaseTiming.files++
        if ($svPhaseTiming.watch.Elapsed.TotalSeconds -ge $svPhaseTiming.nextHeartbeat) {
            Update-StandardValidationPhase -Timing $svPhaseTiming -Calls 0
        }
        $path = [string]$entry.path
        if (-not $groups.ContainsKey($path)) {
            $groups.Add($path, (New-Object 'System.Collections.Generic.Stack[object]'))
        }
        # The old insertion scan placed a later equal path before earlier ones.
        # Keep that reverse-arrival order without dropping duplicate entries.
        $groups[$path].Push($entry)
    }
    $ordered = New-Object 'System.Collections.Generic.List[object]'
    foreach ($group in $groups.Values) {
        foreach ($entry in $group) { $ordered.Add($entry) }
    }
    return ,$ordered.ToArray()

    }
    catch {
        $svPhaseState = if ($_.Exception.Message.StartsWith('CANCELLED|',[StringComparison]::Ordinal)) { 'cancelled' } else { 'failed' }
        throw
    }
    finally {
        Complete-StandardValidationPhase -Timing $svPhaseTiming -State $svPhaseState
    }
}


function Copy-StandardValidationSnapshot {
    param(
        [Parameter(Mandatory = $true)][string] $Source,
        [Parameter(Mandatory = $true)][string] $Destination
    )

    [void](New-Item -ItemType Directory -Path $Destination -Force)
    foreach ($item in @(Get-ChildItem -LiteralPath $Source -Force -ErrorAction Stop)) {
        Copy-Item -LiteralPath $item.FullName -Destination (Join-Path $Destination $item.Name) -Recurse -Force -ErrorAction Stop
    }
}

function Assert-StandardValidationCandidateUnchanged {
    param(
        [Parameter(Mandatory = $true)][string] $CandidateRoot,
        [Parameter(Mandatory = $true)][string] $ExpectedContentSha256,
        [Parameter(Mandatory = $true)][string] $AdapterPath,
        [Parameter(Mandatory = $true)][string] $ExpectedAdapterSha256
    )

    $currentInventory = Get-StandardValidationInventory -Root $CandidateRoot -Context 'candidate revalidation'
    $currentContentSha256 = Get-StandardValidationInventorySha256 -Inventory $currentInventory
    if ($currentContentSha256 -cne $ExpectedContentSha256) {
        throw 'FAILED|Candidate content changed during validation.'
    }
    $currentAdapterSha256 = Get-StandardValidationFileSha256 -Path $AdapterPath -Context 'adapter revalidation'
    if ($currentAdapterSha256 -cne $ExpectedAdapterSha256) {
        throw 'FAILED|Adapter configuration changed during validation.'
    }
}

function Assert-StandardValidationSemanticProviderTextInventory {
    param(
        [Parameter(Mandatory = $true)][string] $SnapshotRoot,
        [Parameter(Mandatory = $true)] $CandidateInventory,
        [Parameter(Mandatory = $true)] $ProviderTextInventory,
        $Scope,
        [Parameter(Mandatory = $true)][string] $ExpectedCandidateContentSha256,
        [string] $Context = 'semantic provider text inventory'
    )

    # The v2 verifier authenticates an inventory digest, but the digest alone
    # does not prove that the listed bytes came from this candidate.  Rebuild
    # the source side from the retained, already verified candidate snapshot
    # and compare every submitted component before allowing verifier egress.
    Assert-StandardValidationSnapshotUnchanged `
        -SnapshotRoot $SnapshotRoot `
        -ExpectedSnapshotContentSha256 $ExpectedCandidateContentSha256

    $candidateEntries = @($CandidateInventory | ForEach-Object { $_ })
    $candidateByPath = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    foreach ($entry in $candidateEntries) {
        $entryPath = [string](Get-StandardValidationProperty -Object $entry -Name 'path')
        if ([string]::IsNullOrWhiteSpace($entryPath)) {
            throw "BLOCKED|$Context candidate manifest contains an empty path."
        }
        if ($candidateByPath.ContainsKey($entryPath)) {
            throw "BLOCKED|$Context candidate manifest contains a duplicate path '$entryPath'."
        }
        $candidateByPath[$entryPath] = $entry
    }

    $rawItems = Get-StandardValidationProperty -Object $ProviderTextInventory -Name 'items'
    if ($null -eq $rawItems) {
        # A provider inventory without a component list cannot be checked
        # against source bytes.  It must not be treated as a digest-only
        # authorization shortcut.
        throw "BLOCKED|$Context must contain a full manifest subset."
    }

    $items = @($rawItems | ForEach-Object { $_ })
    if ($items.Count -eq 0) { throw "BLOCKED|$Context must contain at least one manifest component." }
    $scopePaths = @()
    if ($null -ne $Scope) {
        $rawScopePaths = Get-StandardValidationProperty -Object $Scope -Name 'paths'
        if ($null -ne $rawScopePaths) { $scopePaths = @($rawScopePaths | ForEach-Object { [string]$_ }) }
    }
    if ($scopePaths.Count -eq 0) { throw "BLOCKED|$Context scope must declare at least one path." }
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    $rowKeys = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    $sourceItems = New-Object 'System.Collections.Generic.List[object]'
    $normalizedRows = New-Object 'System.Collections.Generic.List[object]'
    $utf8 = New-Object System.Text.UTF8Encoding -ArgumentList @($false, $true)
    $totalBytes = [int64]0

    foreach ($item in $items) {
        $path = [string](Get-StandardValidationProperty -Object $item -Name 'path')
        if ([string]::IsNullOrWhiteSpace($path)) { throw "BLOCKED|$Context contains an item without a path." }
        Assert-StandardValidationSafeRelativePath -Value $path -Context "$Context item path"
        if (-not $seen.Add($path)) { throw "BLOCKED|$Context contains a duplicate path '$path'." }
        if ($scopePaths -cnotcontains $path) {
            throw "BLOCKED|$Context path '$path' is outside the consented scope."
        }
        if (-not $candidateByPath.ContainsKey($path)) {
            throw "BLOCKED|$Context path '$path' is not present in the verified candidate manifest."
        }

        $sourcePath = Get-StandardValidationFullPath `
            -Path (Join-Path $SnapshotRoot ($path.Replace('/', [IO.Path]::DirectorySeparatorChar))) `
            -Context "$Context source '$path'"
        if (-not (Test-StandardValidationPathWithin -Path $sourcePath -Root $SnapshotRoot -IncludeRoot)) {
            throw "BLOCKED|$Context path '$path' escapes the candidate snapshot."
        }
        Assert-StandardValidationRegularFile -Path $sourcePath -Context "$Context source '$path'"
        $sourceBytes = [IO.File]::ReadAllBytes($sourcePath)
        $sourceHash = Get-StandardValidationBytesSha256 -Bytes $sourceBytes
        $manifestEntry = $candidateByPath[$path]
        $manifestHash = [string](Get-StandardValidationProperty -Object $manifestEntry -Name 'sha256')
        $manifestLength = [int64](Get-StandardValidationProperty -Object $manifestEntry -Name 'length')
        if ($sourceHash -cne $manifestHash -or $sourceBytes.Length -ne $manifestLength) {
            throw "FAILED|$Context source '$path' changed relative to the verified candidate manifest."
        }

        # Decode and re-encode the exact source bytes with a throwing UTF-8
        # decoder.  This both rejects malformed input and proves that the
        # provider's text digest is over the verified source representation.
        try {
            $decodedText = $utf8.GetString($sourceBytes)
            $roundTripBytes = $utf8.GetBytes($decodedText)
            if ($roundTripBytes.Length -ne $sourceBytes.Length) {
                throw 'strict UTF-8 round-trip changed the source byte count.'
            }
            for ($byteIndex = 0; $byteIndex -lt $sourceBytes.Length; $byteIndex++) {
                if ($roundTripBytes[$byteIndex] -ne $sourceBytes[$byteIndex]) {
                    throw 'strict UTF-8 round-trip changed the source bytes.'
                }
            }
        }
        catch {
            throw "BLOCKED|$Context source '$path' is not valid strict UTF-8: $($_.Exception.Message)"
        }

        $contentKind = [string](Get-StandardValidationProperty -Object $item -Name 'contentKind')
        if ([string]::IsNullOrWhiteSpace($contentKind)) {
            # Newer v2 inventory rows use source/provider digests instead of
            # the original contentKind/byteCount pair.  Keep the source-side
            # check shape-neutral while still requiring a non-empty semantic
            # scope label when the legacy field is present.
            $contentKind = [string](Get-StandardValidationProperty -Object $item -Name 'transformation')
        }
        if ([string]::IsNullOrWhiteSpace($contentKind)) {
            throw "BLOCKED|$Context item '$path' has no content kind or transformation identity."
        }
        $transformation = Get-StandardValidationProperty -Object $item -Name 'transformation'
        if ($null -ne $transformation -and [string]$transformation -cne 'strict-utf8-v1') {
            throw "BLOCKED|$Context item '$path' uses an unsupported text transformation."
        }

        $sourceShaProperty = Get-StandardValidationProperty -Object $item -Name 'sourceSha256'
        if ($null -ne $sourceShaProperty -and [string]$sourceShaProperty -cne $sourceHash) {
            throw "BLOCKED|$Context item '$path' sourceSha256 does not match the verified source bytes."
        }
        $sourceBytesProperty = Get-StandardValidationProperty -Object $item -Name 'sourceBytes'
        if ($null -ne $sourceBytesProperty -and ([int64]$sourceBytesProperty -ne [int64]$sourceBytes.Length)) {
            throw "BLOCKED|$Context item '$path' sourceBytes does not match the verified source bytes."
        }

        $providerHash = Get-StandardValidationProperty -Object $item -Name 'providerTextSha256'
        if ($null -eq $providerHash) { $providerHash = Get-StandardValidationProperty -Object $item -Name 'sha256' }
        if ($null -eq $providerHash -or [string]$providerHash -cne (Get-StandardValidationBytesSha256 -Bytes $roundTripBytes)) {
            throw "BLOCKED|$Context item '$path' provider text digest does not match strict UTF-8 source bytes."
        }
        $providerBytes = Get-StandardValidationProperty -Object $item -Name 'byteCount'
        if ($null -ne $providerBytes -and [int64]$providerBytes -ne [int64]$roundTripBytes.Length) {
            throw "BLOCKED|$Context item '$path' byteCount does not match strict UTF-8 source bytes."
        }

        $skillId = Get-StandardValidationProperty -Object $item -Name 'skillId'
        $isManifestSubsetRow = $null -ne (Get-StandardValidationProperty -Object $item -Name 'sourceSha256') -or
            $null -ne (Get-StandardValidationProperty -Object $item -Name 'sourceBytes') -or
            $null -ne (Get-StandardValidationProperty -Object $item -Name 'transformation') -or
            $null -ne (Get-StandardValidationProperty -Object $item -Name 'providerTextSha256')
        if ($isManifestSubsetRow) {
            foreach ($requiredName in @('skillId', 'sourceSha256', 'sourceBytes', 'transformation', 'providerTextSha256')) {
                if ($null -eq (Get-StandardValidationProperty -Object $item -Name $requiredName)) {
                    throw "BLOCKED|$Context item '$path' is missing manifest-subset field '$requiredName'."
                }
            }
            if ([string]$transformation -cne 'strict-utf8-v1' -or
                [string]$providerHash -cne (Get-StandardValidationBytesSha256 -Bytes $roundTripBytes)) {
                throw "BLOCKED|$Context item '$path' is not a strict-utf8-v1 manifest-subset row."
            }
        }
        if ($null -ne $skillId -and $path -match '^skills/([^/]+)/') {
            if ([string]$skillId -cne [string]$Matches[1]) {
                throw "BLOCKED|$Context item '$path' skillId is not bound to its manifest path."
            }
        }
        if ($isManifestSubsetRow) {
            $rowKey = "{0}`n{1}" -f [string]$skillId, $path
            if (-not $rowKeys.Add($rowKey)) {
                throw "BLOCKED|$Context contains a duplicate (skillId,path) manifest-subset row."
            }
            [void]$normalizedRows.Add([pscustomobject][ordered]@{
                    skillId = [string]$skillId
                    path = $path
                    sourceSha256 = [string](Get-StandardValidationProperty -Object $item -Name 'sourceSha256')
                    sourceBytes = [int64]$sourceBytes.Length
                    transformation = [string]$transformation
                    providerTextSha256 = [string]$providerHash
                })
        }

        [void]$sourceItems.Add([pscustomobject][ordered]@{
                path = $path
                contentKind = $contentKind
                bytes = [byte[]]$sourceBytes
            })
        $totalBytes += [int64]$sourceBytes.Length
    }

    $declaredCount = Get-StandardValidationProperty -Object $ProviderTextInventory -Name 'fileCount'
    if ($null -ne $declaredCount -and [int]$declaredCount -ne $items.Count) {
        throw "BLOCKED|$Context fileCount does not match its manifest subset."
    }
    $declaredBytes = Get-StandardValidationProperty -Object $ProviderTextInventory -Name 'byteCount'
    if ($null -ne $declaredBytes -and [int64]$declaredBytes -ne $totalBytes) {
        throw "BLOCKED|$Context byteCount does not match its manifest subset."
    }

    $declaredProviderInventorySha256 = Get-StandardValidationProperty -Object $ProviderTextInventory -Name 'providerTextInventorySha256'
    if ($null -ne $declaredProviderInventorySha256) {
        if ($normalizedRows.Count -ne $items.Count) {
            throw "BLOCKED|$Context providerTextInventorySha256 requires manifest-subset rows for every item."
        }
        $sortedRows = New-Object 'System.Collections.Generic.List[object]'
        $sortedKeys = New-Object 'System.Collections.Generic.List[string]'
        foreach ($row in @($normalizedRows.ToArray())) {
            $key = "{0}`n{1}" -f [string]$row.skillId, [string]$row.path
            $insertAt = 0
            while ($insertAt -lt $sortedKeys.Count -and [string]::CompareOrdinal($sortedKeys[$insertAt], $key) -le 0) { $insertAt++ }
            $sortedKeys.Insert($insertAt, $key)
            $sortedRows.Insert($insertAt, $row)
        }
        $inventoryCanonicalJson = Get-StandardSemanticBridgeCanonicalJson -Value ([object[]]$sortedRows.ToArray())
        $expectedProviderInventorySha256 = Get-StandardValidationTextSha256 -Value $inventoryCanonicalJson
        Assert-StandardValidationSha256 -Value $declaredProviderInventorySha256 -Context "$Context providerTextInventorySha256"
        if ([string]$declaredProviderInventorySha256 -cne $expectedProviderInventorySha256) {
            throw "BLOCKED|$Context providerTextInventorySha256 is not bound to the verified source rows."
        }
    }

    # For the v1-shaped bridge inventory, rebuild the exact digest from the
    # verified source bytes.  Future inventory shapes retain their own source
    # and provider digests above and are still passed through the bridge's
    # strict schema verifier below.
    try {
        $firstItem = @($items)[0]
        $hasLegacyShape = $null -ne (Get-StandardValidationProperty -Object $firstItem -Name 'contentKind') -and
            $null -ne (Get-StandardValidationProperty -Object $firstItem -Name 'sha256') -and
            $null -eq $declaredProviderInventorySha256 -and $normalizedRows.Count -eq 0
        if ($hasLegacyShape) {
            $legacyInventoryItems = @($sourceItems.ToArray())
            $rebuilt = New-StandardSemanticBridgeProviderTextInventory -TextItems $legacyInventoryItems
            if ((Get-StandardSemanticBridgeCanonicalJson -Value $rebuilt) -cne
                (Get-StandardSemanticBridgeCanonicalJson -Value $ProviderTextInventory)) {
                throw "BLOCKED|$Context digest is not bound to the verified source bytes."
            }
        }
    }
    catch {
        $message = [string]$_.Exception.Message
        if ($message -match '^(?:BLOCKED|INVALID|FAILED)\|') { throw $message }
        throw "BLOCKED|$Context could not be reconstructed from verified source bytes: $message"
    }
    # Recheck the complete snapshot after all source reads so a file changed
    # during this inventory pass cannot be accepted on a partial observation.
    Assert-StandardValidationSnapshotUnchanged `
        -SnapshotRoot $SnapshotRoot `
        -ExpectedSnapshotContentSha256 $ExpectedCandidateContentSha256
    return $ProviderTextInventory
}

function Assert-StandardValidationSnapshotUnchanged {
    param(
        [Parameter(Mandatory = $true)][string] $SnapshotRoot,
        [Parameter(Mandatory = $true)][string] $ExpectedSnapshotContentSha256
    )
    $svPhaseTiming = New-StandardValidationPhase -Stage $script:StandardValidationTimingStage -Phase 'snapshot-integrity' -Silent:(-not $script:StandardValidationTimingEnabled)
    $svPhaseTiming.calls = 1
    $svPhaseState = 'completed'

    try {


    $currentInventory = Get-StandardValidationInventory -Root $SnapshotRoot -Context 'candidate snapshot revalidation'
    $currentContentSha256 = Get-StandardValidationInventorySha256 -Inventory $currentInventory
    if ($currentContentSha256 -cne $ExpectedSnapshotContentSha256) {
        throw 'FAILED|Candidate snapshot changed during validation.'
    }

    }
    catch {
        $svPhaseState = if ($_.Exception.Message.StartsWith('CANCELLED|',[StringComparison]::Ordinal)) { 'cancelled' } else { 'failed' }
        throw
    }
    finally {
        Complete-StandardValidationPhase -Timing $svPhaseTiming -State $svPhaseState
    }
}

function Assert-StandardValidationCommandSpec {
    param(
        [Parameter(Mandatory = $true)] $Spec,
        [Parameter(Mandatory = $true)][string] $Context,
        [Parameter(Mandatory = $true)][string] $CandidateRoot,
        [Parameter(Mandatory = $true)][string] $ArtifactsRoot,
        [Parameter(Mandatory = $true)][string] $TrustedToolRoot,
        [Parameter(Mandatory = $true)][string] $TrustAnchorRoot,
        [Nullable[guid]] $RunId,
        [Parameter(Mandatory = $true)][string] $ExpectedToolName,
        [Parameter(Mandatory = $true)][bool] $DevelopmentHarness
    )

    $expectedProperties = if ($DevelopmentHarness) { @('command', 'arguments') } else { @('command', 'arguments', 'provenance') }
    Assert-StandardValidationExactPropertySet -Object $Spec -Expected $expectedProperties -Context $Context
    $command = Get-StandardValidationRequiredProperty -Object $Spec -Name 'command' -Context $Context
    if ($command -isnot [string] -or [string]::IsNullOrWhiteSpace([string]$command)) {
        throw "INVALID|$Context command must be a non-empty path."
    }
    $commandPath = Get-StandardValidationFullPath -Path ([string]$command) -Context "$Context command"
    if (-not [System.IO.Path]::IsPathRooted([string]$command)) {
        throw "INVALID|$Context command must be an absolute path resolved by the trusted supervisor."
    }
    if (-not (Test-Path -LiteralPath $commandPath -PathType Leaf)) {
        throw "INVALID|$Context command is not an installed file: $commandPath"
    }
    $commandItem = Get-Item -Force -LiteralPath $commandPath -ErrorAction Stop
    $commandIsReparse = ($commandItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0
    if ($commandItem.PSIsContainer -or $commandItem -isnot [System.IO.FileInfo] -or
        ($commandIsReparse -and ($DevelopmentHarness -or [Environment]::OSVersion.Platform -ne [PlatformID]::Unix))) {
        throw "INVALID|$Context command must be a regular non-reparse file: $commandPath"
    }
    Assert-StandardValidationOutsideRoot -Path $commandPath -Root $CandidateRoot -Context "$Context command"
    $arguments = Get-StandardValidationRequiredProperty -Object $Spec -Name 'arguments' -Context $Context
    if ($arguments -isnot [array]) { throw "INVALID|$Context arguments must be an array." }
    foreach ($argument in @($arguments)) {
        if ($argument -isnot [string]) { throw "INVALID|$Context arguments must contain only strings." }
        if ([string]$argument -match '(^|[\\/])\.\.([\\/]|$)') {
            throw "INVALID|$Context arguments may not contain parent-directory traversal."
        }
        if ([System.IO.Path]::IsPathRooted([string]$argument) -and
            (Test-StandardValidationPathWithin -Path ([string]$argument) -Root $CandidateRoot -IncludeRoot)) {
            throw "INVALID|$Context argument reaches into the candidate root."
        }
    }
    $toolReceipt = $null
    if (-not $DevelopmentHarness) {
        # Validate the resolver receipt before applying the command-extension
        # policy. Windows skill-tools is intentionally launched through the
        # resolver-generated, signed .cmd shim whose payload and Node runtime
        # are independently hash-bound.
        $toolReceipt = Assert-StandardValidationToolReceipt `
            -Provenance (Get-StandardValidationRequiredProperty -Object $Spec -Name 'provenance' -Context $Context) `
            -CommandPath $commandPath `
            -CandidateRoot $CandidateRoot `
            -ArtifactsRoot $ArtifactsRoot `
            -TrustAnchorRoot $TrustAnchorRoot `
            -RunId $RunId `
            -ExpectedToolName $ExpectedToolName `
            -Context $Context
        if ($commandIsReparse -and [string]$toolReceipt.launcher.kind -cne 'unix-node-shim') {
            throw "INVALID|$Context command symlink is not an attested Unix package launcher."
        }
    }
    $commandName = [System.IO.Path]::GetFileName($commandPath).ToLowerInvariant()
    $genericInterpreterNames = @(
        'pwsh', 'pwsh.exe', 'powershell', 'powershell.exe',
        'bash', 'bash.exe', 'sh', 'sh.exe', 'cmd', 'cmd.exe',
        'node', 'node.exe', 'nodejs', 'nodejs.exe',
        'python', 'python.exe', 'python3', 'python3.exe',
        'perl', 'perl.exe', 'ruby', 'ruby.exe', 'php', 'php.exe'
    )
    if ($commandName -in $genericInterpreterNames) {
        if (@($arguments | Where-Object { [string]$_ -in @('-Command', '-EncodedCommand', '/c', '-c') }).Count -gt 0) {
            throw "INVALID|$Context may not use an inline command interpreter before the central barriers."
        }
        if (-not $DevelopmentHarness) {
            throw "INVALID|$Context production adapters may not use a generic interpreter; provide a directly executable trusted tool."
        }
    }
    $attestedPackageShim = $null -ne $toolReceipt -and
        [string]$toolReceipt.launcher.kind -in @('windows-cmd-shim', 'unix-node-shim')
    if (-not $DevelopmentHarness -and -not $attestedPackageShim -and
        [System.IO.Path]::GetExtension($commandPath).ToLowerInvariant() -in @(
            '.ps1', '.psm1', '.psd1', '.sh', '.bash', '.cmd', '.bat', '.py', '.pyc', '.js', '.mjs', '.cjs',
            '.pl', '.rb', '.php'
        )) {
        throw "INVALID|$Context production adapters may not execute a script payload as the command."
    }
    return [pscustomobject][ordered]@{
        command = $commandPath
        arguments = @($arguments | ForEach-Object { [string]$_ })
        commandSha256 = Get-StandardValidationFileSha256 -Path $commandPath -Context "$Context command"
        toolReceipt = $toolReceipt
    }
}

function Get-StandardValidationSkillSet {
    param(
        [Parameter(Mandatory = $true)][string] $CandidateRoot,
        [Parameter(Mandatory = $true)][string] $SkillsRootRelative,
        [Parameter(Mandatory = $true)] $DeclaredSkills
    )

    Assert-StandardValidationSafeRelativePath -Value $SkillsRootRelative -Context 'adapter skillsRoot'
    if ($DeclaredSkills -isnot [array] -or @($DeclaredSkills).Count -eq 0) {
        throw 'INVALID|adapter activeSkills must be a non-empty array.'
    }
    $declared = @()
    $declaredSet = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach ($skill in @($DeclaredSkills)) {
        if ($skill -isnot [string] -or [string]::IsNullOrWhiteSpace([string]$skill) -or
            [string]$skill -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$' -or
            -not $declaredSet.Add([string]$skill)) {
            throw 'INVALID|adapter activeSkills must contain unique safe Skill IDs.'
        }
        $declared += [string]$skill
    }
    $skillsRoot = Get-StandardValidationFullPath -Path (Join-Path $CandidateRoot $SkillsRootRelative) -Context 'adapter skillsRoot'
    if (-not (Test-Path -LiteralPath $skillsRoot -PathType Container)) {
        throw "INVALID|adapter skillsRoot does not exist: $SkillsRootRelative"
    }
    Assert-StandardValidationNoReparsePoints -Root $skillsRoot -Context 'active Skill root'
    $discovered = @()
    $discoveredSet = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach ($directory in @(Get-ChildItem -LiteralPath $skillsRoot -Directory -Force | Sort-Object Name)) {
        if (-not $discoveredSet.Add([string]$directory.Name)) {
            throw "INVALID|active Skill IDs are duplicated: $($directory.Name)"
        }
        $skillMd = Join-Path $directory.FullName 'SKILL.md'
        if (-not (Test-Path -LiteralPath $skillMd -PathType Leaf)) {
            throw "INVALID|active Skill directory '$($directory.Name)' has no SKILL.md."
        }
        if ([string]$directory.Name -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') {
            throw "INVALID|active Skill directory '$($directory.Name)' has an unsafe ID."
        }
        $discovered += [string]$directory.Name
    }
    $declaredSorted = @($declared | Sort-Object)
    $discoveredSorted = @($discovered | Sort-Object)
    if (($declaredSorted -join "`n") -cne ($discoveredSorted -join "`n")) {
        throw "INVALID|adapter activeSkills does not exactly match the discovered active Skill set. Declared='$($declaredSorted -join ',')' Discovered='$($discoveredSorted -join ',')'."
    }
    $records = @()
    foreach ($skillId in $discoveredSorted) {
        $root = Join-Path $skillsRoot $skillId
        $inventory = Get-StandardValidationInventory -Root $root -Context "Skill '$skillId'"
        $records += [pscustomobject][ordered]@{
            id = $skillId
            root = $root
            inventory = $inventory
            inventorySha256 = Get-StandardValidationInventorySha256 -Inventory $inventory
        }
    }
    return [pscustomobject][ordered]@{
        root = $skillsRoot
        relative = $SkillsRootRelative
        ids = $discoveredSorted
        records = $records
    }
}

function Assert-StandardValidationAdapter {
    param(
        [Parameter(Mandatory = $true)] $Adapter,
        [Parameter(Mandatory = $true)][string] $CandidateRoot,
        [Parameter(Mandatory = $true)][string] $ArtifactsRoot,
        [Parameter(Mandatory = $true)][string] $TrustedToolRoot,
        [Parameter(Mandatory = $true)][string] $TrustAnchorRoot,
        [Nullable[guid]] $RunId,
        [Parameter(Mandatory = $true)][bool] $DevelopmentHarness
    )

    Assert-StandardValidationExactPropertySet -Object $Adapter -Expected @(
        'schemaVersion', 'adapter', 'mode', 'skillsRoot', 'activeSkills',
        'canonicalValidatorPath', 'packageAdapter', 'skillValidator', 'skillTools', 'staticAnalyzer', 'repositoryTests'
    ) -Context 'standard validation adapter'
    if ((Get-StandardValidationRequiredProperty -Object $Adapter -Name 'schemaVersion' -Context 'adapter') -ne 1 -or
        [string](Get-StandardValidationRequiredProperty -Object $Adapter -Name 'adapter' -Context 'adapter') -cne 'standard-validation-adapter-v1') {
        throw 'INVALID|adapter has an unsupported schema identity.'
    }
    $mode = Get-StandardValidationRequiredProperty -Object $Adapter -Name 'mode' -Context 'adapter'
    if ($mode -notin @('production', 'development-harness') -or
        ($DevelopmentHarness -and [string]$mode -cne 'development-harness') -or
        (-not $DevelopmentHarness -and [string]$mode -cne 'production')) {
        throw 'INVALID|adapter mode does not match the selected supervisor mode.'
    }
    $canonicalValidatorPath = [string](Get-StandardValidationRequiredProperty -Object $Adapter -Name 'canonicalValidatorPath' -Context 'adapter canonicalValidatorPath')
    Assert-StandardValidationSafeRelativePath -Value $canonicalValidatorPath -Context 'adapter canonicalValidatorPath'
    $canonicalValidatorFullPath = Get-StandardValidationFullPath -Path (Join-Path $CandidateRoot $canonicalValidatorPath) -Context 'adapter canonicalValidatorPath'
    if (-not (Test-Path -LiteralPath $canonicalValidatorFullPath -PathType Leaf)) {
        throw "INVALID|adapter canonicalValidatorPath does not identify a repository file: $canonicalValidatorPath"
    }
    $canonicalValidatorItem = Get-Item -Force -LiteralPath $canonicalValidatorFullPath -ErrorAction Stop
    if (($canonicalValidatorItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw 'INVALID|adapter canonicalValidatorPath must not be a reparse point.'
    }
    $skills = Get-StandardValidationSkillSet `
        -CandidateRoot $CandidateRoot `
        -SkillsRootRelative ([string](Get-StandardValidationRequiredProperty -Object $Adapter -Name 'skillsRoot' -Context 'adapter')) `
        -DeclaredSkills (Get-StandardValidationRequiredProperty -Object $Adapter -Name 'activeSkills' -Context 'adapter')
    $commands = [ordered]@{}
    foreach ($name in @('packageAdapter', 'skillValidator', 'skillTools', 'staticAnalyzer')) {
        $expectedToolName = Get-StandardValidationExpectedToolName -AdapterSlot $name
        $commands[$name] = Assert-StandardValidationCommandSpec `
            -Spec (Get-StandardValidationRequiredProperty -Object $Adapter -Name $name -Context "adapter $name") `
            -Context "adapter $name" `
            -CandidateRoot $CandidateRoot `
            -ArtifactsRoot $ArtifactsRoot `
            -TrustedToolRoot $TrustedToolRoot `
            -TrustAnchorRoot $TrustAnchorRoot `
            -RunId $RunId `
            -ExpectedToolName $expectedToolName `
            -DevelopmentHarness $DevelopmentHarness
    }
    $repositoryTests = Get-StandardValidationRequiredProperty -Object $Adapter -Name 'repositoryTests' -Context 'adapter repositoryTests'
    if ($repositoryTests -isnot [array] -or @($repositoryTests).Count -eq 0) {
        throw 'INVALID|adapter repositoryTests must contain at least one test dispatch.'
    }
    $testIds = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    $testCommands = @()
    foreach ($test in @($repositoryTests)) {
        $expectedTestProperties = if ($DevelopmentHarness) { @('id', 'kind', 'command', 'arguments') } else { @('id', 'kind', 'command', 'arguments', 'provenance') }
        Assert-StandardValidationExactPropertySet -Object $test -Expected $expectedTestProperties -Context 'adapter repository test'
        $testId = Get-StandardValidationRequiredProperty -Object $test -Name 'id' -Context 'adapter repository test'
        $testKind = Get-StandardValidationRequiredProperty -Object $test -Name 'kind' -Context 'adapter repository test'
        if ($testId -isnot [string] -or [string]$testId -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$' -or -not $testIds.Add([string]$testId)) {
            throw 'INVALID|adapter repository test IDs must be unique safe values.'
        }
        if ($testKind -isnot [string] -or $testKind -cnotin @('general', 'pester')) {
            throw 'INVALID|adapter repository test kind must be general or pester.'
        }
        $testSpec = if ($DevelopmentHarness) {
            [pscustomobject][ordered]@{ command = $test.command; arguments = $test.arguments }
        }
        else {
            [pscustomobject][ordered]@{ command = $test.command; arguments = $test.arguments; provenance = $test.provenance }
        }
        $expectedToolName = Get-StandardValidationExpectedToolName -AdapterSlot 'repositoryTests'
        $testCommand = Assert-StandardValidationCommandSpec `
            -Spec $testSpec `
            -Context "adapter repository test '$testId'" `
            -CandidateRoot $CandidateRoot `
            -ArtifactsRoot $ArtifactsRoot `
            -TrustedToolRoot $TrustedToolRoot `
            -TrustAnchorRoot $TrustAnchorRoot `
            -RunId $RunId `
            -ExpectedToolName $expectedToolName `
            -DevelopmentHarness $DevelopmentHarness
        $testCommands += [pscustomobject][ordered]@{ id = [string]$testId; kind = [string]$testKind; command = $testCommand }
    }
    return [pscustomobject][ordered]@{
        mode = [string]$mode
        canonicalValidatorPath = $canonicalValidatorPath
        skills = $skills
        commands = $commands
        repositoryTests = $testCommands
    }
}

function Get-StandardValidationProductionRunId {
    param(
        [Parameter(Mandatory = $true)] $Adapter,
        [Parameter(Mandatory = $true)][string] $CandidateRoot,
        [Parameter(Mandatory = $true)][string] $ArtifactsRoot,
        [Parameter(Mandatory = $true)][string] $TrustedToolRoot,
        [Parameter(Mandatory = $true)][string] $TrustAnchorRoot,
        [Parameter(Mandatory = $true)][guid] $ExpectedRunId,
        [string] $ExpectedLaunchIssuedAt
    )

    if ($ExpectedRunId -eq [guid]::Empty) {
        throw 'INVALID|The trusted supervisor must provide a non-empty production validation run ID.'
    }

    # ExpectedRunId is recovered from an authenticated supervisor launch
    # binding. Authenticate the package-adapter receipt against that exact
    # binding before the complete adapter is resolved. A still-fresh signed
    # receipt from an earlier run therefore cannot be replayed into a new
    # validation, and every later production slot remains bound to the same
    # supervisor-generated ID.
    $packageSpec = Get-StandardValidationRequiredProperty -Object $Adapter -Name 'packageAdapter' -Context 'adapter packageAdapter'
    $packageResult = Assert-StandardValidationCommandSpec `
        -Spec $packageSpec `
        -Context 'adapter packageAdapter run-id derivation' `
        -CandidateRoot $CandidateRoot `
        -ArtifactsRoot $ArtifactsRoot `
        -TrustedToolRoot $TrustedToolRoot `
        -TrustAnchorRoot $TrustAnchorRoot `
        -RunId $ExpectedRunId `
        -ExpectedToolName (Get-StandardValidationExpectedToolName -AdapterSlot 'packageAdapter') `
        -DevelopmentHarness:$false
    if ($null -eq $packageResult.toolReceipt -or
        $packageResult.toolReceipt.PSObject.Properties.Name -notcontains 'runId' -or
        $packageResult.toolReceipt.runId -eq [guid]::Empty -or
        ([guid]$packageResult.toolReceipt.runId) -ne $ExpectedRunId) {
        throw 'BLOCKED|The authenticated package-adapter resolver receipt is not bound to the current trusted-supervisor validation run.'
    }
    if (-not [string]::IsNullOrWhiteSpace($ExpectedLaunchIssuedAt)) {
        $launchIssuedAt = [DateTimeOffset]::Parse(
            $ExpectedLaunchIssuedAt,
            [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::None)
        $receiptResolvedAt = [DateTimeOffset]::Parse(
            [string]$packageResult.toolReceipt.resolvedAtUtc,
            [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::None)
        if ($receiptResolvedAt -lt $launchIssuedAt) {
            throw 'BLOCKED|The package-adapter resolver receipt predates the trusted-supervisor launch binding.'
        }
    }
    return $ExpectedRunId
}

function New-StandardValidationStages {
    $stages = @()
    foreach ($definition in $script:StandardValidationStageDefinitions) {
        $stages += [pscustomobject][ordered]@{
            order = [int]$definition.order
            id = [string]$definition.id
            condition = [string]$definition.condition
            status = 'not-run'
            startedAt = $null
            endedAt = $null
            reason = $null
            triggerDecision = $null
            semanticEvidence = $null
            semanticBridgeV2Evidence = $null
            aiReviewEvidence = $null
            platformUnavailableEvidence = $null
            events = @()
        }
    }
    return ,$stages
}

function Get-StandardValidationStage {
    param([Parameter(Mandatory = $true)] $Stages, [Parameter(Mandatory = $true)][string] $Id)
    return @($Stages | Where-Object { [string]$_.id -ceq $Id })[0]
}

function Start-StandardValidationStage {
    param([Parameter(Mandatory = $true)] $Stage)
    $Stage.startedAt = (Get-Date).ToUniversalTime().ToString('o')
}

function Complete-StandardValidationStage {
    param(
        [Parameter(Mandatory = $true)] $Stage,
        [Parameter(Mandatory = $true)][ValidateSet('passed', 'failed', 'blocked', 'cancelled', 'not-run', 'not-applicable', 'platform-unavailable')][string] $Status,
        [string] $Reason
    )
    $Stage.status = $Status
    $Stage.reason = $Reason
    $Stage.endedAt = (Get-Date).ToUniversalTime().ToString('o')
}

# Retained read-only Windows diagnostic for existing birth-graph consumers.
# Runtime ownership and termination never use this snapshot; P3 owns both.
function Get-StandardValidationDescendantProcessIds {
    param([Parameter(Mandatory = $true)][int] $RootProcessId)

    $relations = @()
    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
        # Without a live root the snapshot cannot establish a birth-verified
        # parent edge. Avoid a full process-table scan after short-lived checks;
        # Job termination and retained owned-PID cleanup still run in the caller.
        $rootProbe = $null
        try {
            $rootProbe = [Diagnostics.Process]::GetProcessById($RootProcessId)
            if ($rootProbe.HasExited) { return @() }
        }
        catch [ArgumentException] { return @() }
        catch { } # Uncertain liveness must retain the existing snapshot path.
        finally { if ($null -ne $rootProbe) { $rootProbe.Dispose() } }
        try {
            $relations = @(Get-CimInstance -ClassName Win32_Process -ErrorAction Stop | ForEach-Object {
                    [pscustomobject]@{ ProcessId = [int]$_.ProcessId; ParentProcessId = [int]$_.ParentProcessId; CreationDate = $_.CreationDate }
                })
        }
        catch { $relations = @() }
    }
    $childrenByParent = @{}
    $windowsBirths = @{}
    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
        foreach ($relation in @($relations)) {
            if ($relation.CreationDate -is [DateTime]) { $windowsBirths[[int]$relation.ProcessId] = $relation.CreationDate.ToUniversalTime() }
        }
    }
    foreach ($relation in @($relations)) {
        $parent = [int]$relation.ParentProcessId
        if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT -and
            (-not $windowsBirths.ContainsKey($parent) -or -not $windowsBirths.ContainsKey([int]$relation.ProcessId) -or
             $windowsBirths[[int]$relation.ProcessId] -lt $windowsBirths[$parent])) { continue }
        if (-not $childrenByParent.ContainsKey($parent)) { $childrenByParent[$parent] = New-Object 'System.Collections.Generic.List[int]' }
        [void]$childrenByParent[$parent].Add([int]$relation.ProcessId)
    }
    $seen = New-Object 'System.Collections.Generic.HashSet[int]'
    $pending = New-Object 'System.Collections.Generic.Queue[int]'
    [void]$pending.Enqueue($RootProcessId)
    $result = New-Object 'System.Collections.Generic.List[int]'
    while ($pending.Count -gt 0) {
        $parent = $pending.Dequeue()
        if (-not $childrenByParent.ContainsKey($parent)) { continue }
        foreach ($child in @($childrenByParent[$parent])) {
            if ($child -eq $RootProcessId -or -not $seen.Add($child)) { continue }
            [void]$result.Add($child)
            [void]$pending.Enqueue($child)
        }
    }
    return @($result.ToArray())
}

function Get-StandardValidationChildEnvironment {
    param([Parameter(Mandatory = $true)][hashtable] $Environment)

    # ProcessStartInfo starts with the supervisor's entire environment. Clear it
    # and copy only the small OS/runtime surface required to launch a trusted
    # tool, plus the runner's explicitly namespaced variables. In particular,
    # credentials and transport/configuration variables are never inherited by
    # candidate-controlled child code.
    $safeInheritedNames = @(
        'PATH', 'Path', 'PATHEXT', 'COMSPEC', 'SYSTEMROOT', 'WINDIR', 'OS',
        'TEMP', 'TMP', 'TMPDIR', 'NUMBER_OF_PROCESSORS', 'PROCESSOR_ARCHITECTURE',
        'PROCESSOR_IDENTIFIER', 'PROGRAMDATA', 'PROGRAMFILES', 'PROGRAMFILES(X86)',
        'PROGRAMW6432', 'COMMONPROGRAMFILES', 'COMMONPROGRAMFILES(X86)',
        'COMMONPROGRAMW6432', 'USERPROFILE', 'HOMEDRIVE', 'HOMEPATH', 'HOME',
        'APPDATA', 'LOCALAPPDATA', 'LANG', 'LC_ALL', 'LC_CTYPE', 'DOTNET_ROOT',
        'DOTNET_ROOT_X64', 'XDG_RUNTIME_DIR', 'PSExecutionPolicyPreference'
    )
    $comparer = if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) { [StringComparer]::OrdinalIgnoreCase } else { [StringComparer]::Ordinal }
    $childEnvironment = [Collections.Generic.Dictionary[string,string]]::new($comparer)
    foreach ($name in $safeInheritedNames) {
        $value = [Environment]::GetEnvironmentVariable($name, 'Process')
        if ($null -ne $value) { $childEnvironment[$name] = [string]$value }
    }
    foreach ($entry in $Environment.GetEnumerator()) {
        $name = [string]$entry.Key
        if ($name -notmatch '^STANDARD_VALIDATION_[A-Za-z0-9_]+$') {
            throw "INVALID|Validation child environment key '$name' is outside the runner namespace."
        }
        $childEnvironment[$name] = [string]$entry.Value
    }
    return $childEnvironment
}

function Merge-StandardValidationProcessStderr {
    param(
        [AllowEmptyString()][string] $Existing,
        [AllowEmptyString()][string] $Captured,
        [Parameter(Mandatory = $true)][int] $Quota
    )

    if ($Quota -lt 1) { throw 'The process stderr evidence quota must be at least one character.' }
    $existingText = if ($null -eq $Existing) { '' } else { [string]$Existing }
    $capturedText = if ($null -eq $Captured) { '' } else { [string]$Captured }
    $existingLength = [Math]::Min($existingText.Length, $Quota)
    $existingPrefix = if ($existingLength -eq 0) { '' } else { $existingText.Substring(0, $existingLength) }
    if ([string]::IsNullOrEmpty($capturedText) -or $existingPrefix.Length -ge $Quota) {
        return $existingPrefix
    }
    if ([string]::IsNullOrEmpty($existingPrefix)) {
        $capturedLength = [Math]::Min($capturedText.Length, $Quota)
        if ($capturedLength -eq 0) { return '' }
        return $capturedText.Substring(0, $capturedLength)
    }
    $separator = [Environment]::NewLine
    $remaining = $Quota - $existingPrefix.Length
    if ($remaining -le $separator.Length) { return $existingPrefix }
    $capturedLength = [Math]::Min($capturedText.Length, $remaining - $separator.Length)
    return $existingPrefix + $separator + $capturedText.Substring(0, $capturedLength)
}

function Initialize-StandardValidationPlatformRuntime {
    if ($null -ne (Get-Variable StandardValidationPlatformBinding -Scope Script -ErrorAction SilentlyContinue)) { return }
    $manifestPath = Join-Path $PSScriptRoot 'platform-runtime.psd1'
    $pin = '5d93af3fb29ce81a359179257e8dff273149a2bc7b87b15b29b2c8b48a17b9ae'
    $canonicalHash = {
        param([string]$Path)
        $bytes = [IO.File]::ReadAllBytes($Path)
        if ($bytes.Length -ge 3 -and $bytes[0] -eq 239 -and $bytes[1] -eq 187 -and $bytes[2] -eq 191) { throw 'INVALID|Runtime files must not have a BOM.' }
        $utf8 = [Text.UTF8Encoding]::new($false,$true)
        $sha = [Security.Cryptography.SHA256]::Create()
        try { ([BitConverter]::ToString($sha.ComputeHash($utf8.GetBytes($utf8.GetString($bytes).Replace("`r`n","`n"))))).Replace('-','').ToLowerInvariant() }
        finally { $sha.Dispose() }
    }
    # The reviewed runner owns this pin. Verify before importing executable code;
    # same-account concurrent writers are the documented A1 limitation.
    Assert-StandardValidationCanonicalRootPath -Path $manifestPath -Context 'platform runtime manifest' | Out-Null
    if ((& $canonicalHash $manifestPath) -cne $pin) { throw 'INVALID|Untrusted platform runtime manifest.' }
    $manifest = Import-PowerShellDataFile -LiteralPath $manifestPath
    foreach ($entry in $manifest.PrivateData.PlatformRuntime.Inventory) {
        $path = Join-Path $PSScriptRoot $entry.Path
        Assert-StandardValidationCanonicalRootPath -Path $path -Context 'platform runtime inventory' | Out-Null
        if ((& $canonicalHash $path) -cne $entry.Sha256) { throw "INVALID|Platform runtime inventory mismatch: $($entry.Path)" }
    }
    Import-Module -Name $manifestPath -Global -ErrorAction Stop
    $script:StandardValidationPlatformBinding = [pscustomobject]@{
        apiVersion = [string]$manifest.PrivateData.PlatformRuntime.ApiVersion
        manifestSha256 = $pin
        powerShellVersion = $PSVersionTable.PSVersion.ToString()
    }
}

function Get-StandardValidationDirectoryBinding {
    param([Parameter(Mandatory=$true)][string]$FullPath)
    if (-not [IO.Path]::IsPathFullyQualified($FullPath)) { throw 'An absolute directory path is required.' }
    $anchor = [IO.Path]::GetPathRoot($FullPath)
    $relative = $FullPath.Substring($anchor.Length).TrimEnd([IO.Path]::DirectorySeparatorChar,[IO.Path]::AltDirectorySeparatorChar)
    [pscustomobject]@{ Root=$anchor; RelativePath=$relative; RootOnly=($relative.Length -eq 0) }
}

function Open-StandardValidationDirectory {
    param([string]$Path, [switch]$Create)
    Initialize-StandardValidationPlatformRuntime
    $binding = Get-StandardValidationDirectoryBinding -FullPath (Get-StandardValidationFullPath -Path $Path -Context 'platform directory')
    if ($binding.RootOnly) { Open-PlatformDirectory -Root $binding.Root -RootOnly }
    else { Open-PlatformDirectory -Root $binding.Root -RelativePath $binding.RelativePath -CreatePrivate:$Create }
}

function Open-StandardValidationRevalidatedFileLease {
    param(
        [Parameter(Mandatory = $true)] $ParentLease,
        [Parameter(Mandatory = $true)][string] $Leaf,
        [Parameter(Mandatory = $true)] $ExpectedObservation,
        [Parameter(Mandatory = $true)][string] $Context
    )

    $lease = Open-PlatformFile -ParentLease $ParentLease -Leaf $Leaf -Access Read -CreateMode OpenExisting
    try {
        Assert-PlatformFileIdentity -Lease $lease -Expected $ExpectedObservation -SingleLink -VerifyPath | Out-Null
        return $lease
    }
    catch {
        $lease.Dispose()
        throw "$Context identity changed: $($_.Exception.Message)"
    }
}

function Resolve-StandardValidationPhysicalCommandPath {
    param([Parameter(Mandatory = $true)][string]$Path)

    $full = Get-StandardValidationFullPath -Path $Path -Context 'command path'
    # Resolve trusted command lookup results, including package-manager directory
    # links. P2 still opens every resulting component with no-follow semantics.
    # Restart after each link so ancestors in an absolute/relative target are
    # resolved as well; a cycle or excessive indirection fails before leasing.
    for ($hop = 0; $hop -lt 40; $hop++) {
        $anchor = [IO.Path]::GetPathRoot($full)
        $parts = $full.Substring($anchor.Length).Split(
            [char[]]@([IO.Path]::DirectorySeparatorChar,[IO.Path]::AltDirectorySeparatorChar),
            [StringSplitOptions]::RemoveEmptyEntries)
        $current = $anchor
        $redirected = $false
        for ($index = 0; $index -lt $parts.Length; $index++) {
            $current = Join-Path $current $parts[$index]
            $item = if ($index -eq $parts.Length - 1) { [IO.FileInfo]::new($current) } else { [IO.DirectoryInfo]::new($current) }
            if ([string]::IsNullOrEmpty($item.LinkTarget)) { continue }
            $target = $item.ResolveLinkTarget($true)
            if ($null -eq $target) { throw 'The command link target could not be resolved.' }
            $full = $target.FullName
            for ($tail = $index + 1; $tail -lt $parts.Length; $tail++) { $full = Join-Path $full $parts[$tail] }
            $redirected = $true
            break
        }
        if (-not $redirected) { return $full }
    }
    throw 'The command link chain exceeds the resolution limit.'
}

function Test-StandardValidationCleanupReceipt {
    param($Receipt)
    if ($null -eq $Receipt) { return $false }
    foreach ($field in @('CleanedUp','CaptureReadersStopped','CaptureResourcesClosed')) {
        $value = Get-StandardValidationProperty -Object $Receipt -Name $field
        if ($value -isnot [bool] -or -not $value) { return $false }
    }
    $remaining = Get-StandardValidationProperty -Object $Receipt -Name 'RemainingPids'
    $uncertainty = Get-StandardValidationProperty -Object $Receipt -Name 'Uncertainty'
    return ($remaining -is [array] -and $remaining.Count -eq 0 -and
        ($null -eq $uncertainty -or ($uncertainty -is [string] -and $uncertainty.Length -eq 0)))
}

function Get-StandardValidationStartupCleanupEvidence {
    param([Parameter(Mandatory = $true)][Exception]$Exception)
    $cleanup = $null
    $cleanedUp = $true
    $messages = [Collections.Generic.List[string]]::new()
    $cause = $Exception
    while ($null -ne $cause) {
        $messages.Add($cause.Message)
        if ($cause.Data.Contains('StartupCleanupReceipt')) {
            $cleanup = $cause.Data['StartupCleanupReceipt']
            if (-not (Test-StandardValidationCleanupReceipt $cleanup)) { $cleanedUp = $false }
        }
        foreach ($key in @('StartupCaptureCleanupUncertainty','StartupCleanupUncertainty')) {
            if ($cause.Data.Contains($key)) { $cleanedUp = $false }
        }
        foreach ($key in @('StartupRootExitConfirmed','StartupCleanupConfirmed')) {
            if ($cause.Data.Contains($key) -and $cause.Data[$key] -ne $true) { $cleanedUp = $false }
        }
        $cause = $cause.InnerException
    }
    [pscustomobject][ordered]@{ cleanup=$cleanup; cleanedUp=$cleanedUp; messages=$messages.ToArray() }
}

function Stop-StandardValidationOwnedProcess {
    param([Parameter(Mandatory = $true)]$Lease, [Parameter(Mandatory = $true)][string]$ExpectedStartIdentity, [switch]$CancellationRequested)
    $timing = New-StandardValidationPhase -Stage $script:StandardValidationTimingStage -Phase 'child-cleanup' -Silent:(-not $script:StandardValidationTimingEnabled)
    $timing.calls = 1; $state = 'failed'
    try {
        $receipt = Stop-PlatformOwnedProcess -Lease $Lease -ExpectedStartIdentity $ExpectedStartIdentity -Deadline ([DateTimeOffset]::UtcNow.AddSeconds(5))
        if (Test-StandardValidationCleanupReceipt $receipt) { $state = if ($CancellationRequested) { 'cancelled' } else { 'completed' } }
        return $receipt
    } finally { Complete-StandardValidationPhase -Timing $timing -State $state }
}

function Assert-StandardValidationProcessOwnership {
    param([Parameter(Mandatory = $true)]$Ownership, [switch]$Passed)
    Assert-StandardValidationExactPropertySet -Object $Ownership -Expected @('commandPath','resolvedCommandPath','processId','startIdentity','isolation','isolationLevel','limitations','terminationReason','cleanup','runtime') -Context 'process ownership'
    foreach ($name in @('commandPath','resolvedCommandPath')) {
        if ($Ownership.$name -isnot [string] -or [string]::IsNullOrWhiteSpace($Ownership.$name)) { throw 'FAILED|Process command path binding is invalid.' }
    }
    if (-not (Test-StandardValidationIntegerRange -Value $Ownership.processId -Minimum 1 -Maximum ([int]::MaxValue))) { throw 'FAILED|Process PID is invalid.' }
    $expectedLevel = switch ($Ownership.isolation) {
        'windows-job-object' { 'strong' }
        'linux-process-group-subreaper' { 'cooperative' }
        'macos-process-group' { 'cooperative' }
        default { throw 'FAILED|Unknown process isolation capability.' }
    }
    if ($Ownership.isolationLevel -cne $expectedLevel -or [string]::IsNullOrWhiteSpace([string]$Ownership.startIdentity)) { throw 'FAILED|Process identity or isolation level is invalid.' }
    foreach ($limitation in @('same-account-adversarial-writer-out-of-scope','no-filesystem-isolation')) {
        if (@($Ownership.limitations) -cnotcontains $limitation) { throw 'FAILED|Process limitations are incomplete.' }
    }
    if ($Ownership.isolation -ceq 'macos-process-group' -and @($Ownership.limitations) -cnotcontains 'macos-process-group-cannot-detect-setsid-escape') { throw 'FAILED|macOS escape limitation is missing.' }
    Assert-StandardValidationExactPropertySet -Object $Ownership.runtime -Expected @('apiVersion','manifestSha256','powerShellVersion') -Context 'process runtime'
    if ($Ownership.runtime.apiVersion -cne '1.0' -or [string]::IsNullOrEmpty([string]$Ownership.runtime.powerShellVersion)) { throw 'FAILED|Process runtime binding is invalid.' }
    Assert-StandardValidationSha256 -Value $Ownership.runtime.manifestSha256 -Context 'process runtime manifest'
    if ($Passed -and (-not (Test-StandardValidationCleanupReceipt $Ownership.cleanup) -or $Ownership.cleanup.Isolation -cne $Ownership.isolation)) { throw 'FAILED|Process cleanup does not support PASS.' }
}

function ConvertTo-StandardValidationScriptArgumentBinding {
    param(
        [Parameter(Mandatory = $true)][string] $CommandPath,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][string[]] $Arguments
    )

    $commands = @(Get-Command -Name $CommandPath -CommandType ExternalScript -ErrorAction Stop)
    if ($commands.Count -ne 1) { throw 'Script command metadata did not resolve to exactly one external script.' }
    $command = $commands[0]
    $parameters = $command.Parameters
    if ($null -eq $parameters -or $parameters.Count -eq 0) {
        return [pscustomobject][ordered]@{ named = @(); positional = @($Arguments) }
    }

    $names = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($parameter in $parameters.Values) {
        if (-not $names.ContainsKey([string]$parameter.Name)) { $names.Add([string]$parameter.Name, [string]$parameter.Name) }
        foreach ($alias in @($parameter.Aliases)) {
            if (-not $names.ContainsKey([string]$alias)) { $names.Add([string]$alias, [string]$parameter.Name) }
        }
    }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $named = New-Object 'System.Collections.Generic.List[object]'
    $positional = New-Object 'System.Collections.Generic.List[string]'
    for ($index = 0; $index -lt $Arguments.Count; $index++) {
        $token = [string]$Arguments[$index]
        $parameterMatch = [regex]::Match($token, '^--?(?<name>[^:=]+)(?::(?<value>.*))?$')
        if (-not $parameterMatch.Success) {
            $positional.Add($token)
            continue
        }

        $requestedName = [string]$parameterMatch.Groups['name'].Value
        $canonicalName = $null
        if ($names.ContainsKey($requestedName)) { $canonicalName = [string]$names[$requestedName] }
        else {
            $matchingNames = @($names.Keys | Where-Object { $_.StartsWith($requestedName, [StringComparison]::OrdinalIgnoreCase) } |
                ForEach-Object { [string]$names[$_] } | Select-Object -Unique)
            if ($matchingNames.Count -eq 1) { $canonicalName = [string]$matchingNames[0] }
            else {
                $positional.Add($token)
                continue
            }
        }
        if (-not $seen.Add($canonicalName)) { throw "Script parameter '-$canonicalName' was specified more than once." }

        $metadata = $parameters[$canonicalName]
        $isSwitch = $metadata.ParameterType -eq [Management.Automation.SwitchParameter]
        $hasInlineValue = $parameterMatch.Groups['value'].Success
        if ($isSwitch) {
            $value = $true
            if ($hasInlineValue) {
                $switchText = [string]$parameterMatch.Groups['value'].Value
                if ($switchText -ceq '$true' -or $switchText -ceq 'true') { $value = $true }
                elseif ($switchText -ceq '$false' -or $switchText -ceq 'false') { $value = $false }
                else { throw "Script switch '-$canonicalName' has an invalid Boolean value." }
            }
            $named.Add([pscustomobject][ordered]@{ name = $canonicalName; switch = $true; value = [bool]$value })
            continue
        }

        if ($hasInlineValue) { $value = [string]$parameterMatch.Groups['value'].Value }
        else {
            $index++
            if ($index -ge $Arguments.Count) { throw "Script parameter '-$canonicalName' is missing a value." }
            $value = [string]$Arguments[$index]
        }
        $named.Add([pscustomobject][ordered]@{ name = $canonicalName; switch = $false; value = $value })
    }
    return [pscustomobject][ordered]@{ named = @($named.ToArray()); positional = @($positional.ToArray()) }
}

function Get-StandardValidationScriptDispatchText {
    return @'
[CmdletBinding(PositionalBinding=$false)]
param([Parameter(Mandatory=$true)][string]$BindingPath)
$ErrorActionPreference='Stop'
$bytes=[IO.File]::ReadAllBytes($BindingPath)
$binding=[Text.UTF8Encoding]::new($false,$true).GetString($bytes)|ConvertFrom-Json -Depth 10 -ErrorAction Stop
$names=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
$named=@{}
foreach($entry in @($binding.named)){
    if($null-eq$entry-or[string]::IsNullOrWhiteSpace([string]$entry.name)-or-not$names.Add([string]$entry.name)){throw 'Script dispatch binding contains an invalid or duplicate name.'}
    if([bool]$entry.switch){$named[[string]$entry.name]=[Management.Automation.SwitchParameter]::new([bool]$entry.value)}
    else{$named[[string]$entry.name]=[string]$entry.value}
}
$positionals=@($binding.positional|ForEach-Object{[string]$_})
try{
    & ([string]$binding.commandPath) @named @positionals
    if($null-ne$LASTEXITCODE){exit ([int]$LASTEXITCODE)}
    exit 0
}catch{
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
}
'@
}

function Invoke-StandardValidationProcess {
    param(
        [Parameter(Mandatory = $true)][string] $Command,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][string[]] $Arguments,
        [Parameter(Mandatory = $true)][string] $WorkingDirectory,
        [Parameter(Mandatory = $true)][hashtable] $Environment,
        [Parameter(Mandatory = $true)][int] $TimeoutSeconds,
        [string] $CancellationPath,
        [switch] $CoreLifecycleOnly,
        [switch] $EmitSupervisorProgress,
        $TrustedFileBinding,
        [ValidateRange(1, 30)][int] $SupervisorProgressIntervalSeconds = 30
    )
    $timing = New-StandardValidationPhase -Stage $script:StandardValidationTimingStage -Phase 'child-process' -Silent:(-not $script:StandardValidationTimingEnabled)
    $timing.calls = 1
    $startedAt = [DateTimeOffset]::UtcNow.ToString('o')
    $status = 'startup-failed'; $exitCode = -1; $stdout = ''; $stderr = ''
    $lease = $null; $cleanup = $null; $identity = $null; $processId = $null
    $isolation = $null; $reason = $null; $quota = $false; $cancelled = $false; $naturalExit = $false
    $cleanedUp = $true; $captureRoot = $null; $captureDirectory = $null; $binding = $null
    $originalCommandPath = $null; $resolvedCommandPath = $null
    $nativeStartupFailure = $null; $outputTruncated = $false
    $dispatchLease = $null; $dispatchBindingLease = $null; $trustedFileLease = $null
    $dispatchObservation = $null; $dispatchBindingObservation = $null
    $dispatchExpected = $null; $dispatchBindingExpected = $null
    $trustedFileExpected = $null; $trustedFilePath = $null; $trustedFileObservation = $null
    $limits = @('same-account-adversarial-writer-out-of-scope','no-filesystem-isolation')
    $guards = [Collections.Generic.List[IDisposable]]::new()
    $phase = 'preflight'
    try {
        $originalCommandPath = Get-StandardValidationFullPath -Path $Command -Context 'Command'
        if ($TimeoutSeconds -le 0) { throw 'A positive timeout is required.' }
        if (-not [string]::IsNullOrWhiteSpace($CancellationPath)) {
            $CancellationPath = Get-StandardValidationFullPath -Path $CancellationPath -Context 'CancellationPath'
        }
        if (-not [string]::IsNullOrEmpty($CancellationPath) -and [IO.File]::Exists($CancellationPath)) {
            $cancelled = $true; $status = 'cancelled'
        } else {
            Initialize-StandardValidationPlatformRuntime
            $binding = $script:StandardValidationPlatformBinding
            $phase = 'open-working-directory'
            $directory = Open-StandardValidationDirectory $WorkingDirectory; $guards.Add($directory)
            $phase = 'open-executable'
            $resolvedCommandPath = Resolve-StandardValidationPhysicalCommandPath -Path $originalCommandPath
            $commandPath = $resolvedCommandPath
            $parent = Open-StandardValidationDirectory ([IO.Path]::GetDirectoryName($commandPath)); $guards.Add($parent)
            $executable = Open-PlatformFile -ParentLease $parent -Leaf ([IO.Path]::GetFileName($commandPath)) -Access Read -CreateMode OpenExisting
            $guards.Add($executable)
            $commandLease = $executable
            $executableRequestedPath = $originalCommandPath
            if ($null -ne $TrustedFileBinding) {
                Assert-StandardValidationExactPropertySet -Object $TrustedFileBinding -Expected @('path','sha256') -Context 'trusted -File process binding'
                $trustedFilePath = Assert-StandardValidationCanonicalRootPath -Path ([string]$TrustedFileBinding.path) -Context 'trusted -File process binding'
                $trustedFileExpected = [string]$TrustedFileBinding.sha256
                Assert-StandardValidationSha256 -Value $trustedFileExpected -Context 'trusted -File process binding'
                $fileIndexes = @(for ($argumentIndex = 0; $argumentIndex -lt $Arguments.Count; $argumentIndex++) {
                    if ([string]::Equals([string]$Arguments[$argumentIndex], '-File', [StringComparison]::OrdinalIgnoreCase)) { $argumentIndex }
                })
                if ($fileIndexes.Count -ne 1 -or $fileIndexes[0] + 1 -ge $Arguments.Count -or
                    -not [string]::Equals([string]$Arguments[$fileIndexes[0] + 1], $trustedFilePath, (Get-StandardValidationPathComparison -Paths @($trustedFilePath)))) {
                    throw 'Trusted -File process binding does not match one exact -File argument.'
                }
                $expectedHostName = if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' }
                if (-not [string]::Equals([IO.Path]::GetFileName($commandPath), $expectedHostName, [StringComparison]::OrdinalIgnoreCase)) {
                    throw 'Trusted -File process binding requires the pwsh executable.'
                }
                $trustedFileParent = Open-StandardValidationDirectory ([IO.Path]::GetDirectoryName($trustedFilePath)); $guards.Add($trustedFileParent)
                $trustedFileLease = Open-PlatformFile -ParentLease $trustedFileParent -Leaf ([IO.Path]::GetFileName($trustedFilePath)) -Access Read -CreateMode OpenExisting
                Assert-PlatformFileIdentity -Lease $trustedFileLease -Expected $trustedFileLease.Observation -SingleLink -VerifyPath | Out-Null
                $trustedFileObservation = $trustedFileLease.Observation
                if ((Get-StandardValidationFileSha256 -Path $trustedFilePath -Context 'trusted -File before launch') -cne $trustedFileExpected) {
                    throw 'Trusted -File changed before launch.'
                }
            }
            $phase = 'reserve-capture'
            $tempRoot = if ($IsMacOS) { '/private/tmp' } else { [IO.Path]::GetTempPath() }
            $captureRoot = Join-Path $tempRoot ('standard-process-' + [guid]::NewGuid().ToString('N'))
            $captureDirectory = Open-StandardValidationDirectory $captureRoot -Create
            $stdoutPath = Join-Path $captureRoot 'stdout.txt'; $stderrPath = Join-Path $captureRoot 'stderr.txt'
            $launchArguments = @($Arguments)
            $childEnvironment = Get-StandardValidationChildEnvironment -Environment $Environment
            $extension = [IO.Path]::GetExtension($commandPath).ToLowerInvariant()
            if ($extension -eq '.ps1' -or ($IsWindows -and $extension -in @('.cmd','.bat'))) {
                # Preserve script/shim invocation without reimplementing process
                # ownership: the interpreter and every descendant belong to P3.
                $executableRequestedPath = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
                $hostPath = Resolve-StandardValidationPhysicalCommandPath -Path $executableRequestedPath
                $hostParent = Open-StandardValidationDirectory ([IO.Path]::GetDirectoryName($hostPath)); $guards.Add($hostParent)
                $hostLease = Open-PlatformFile -ParentLease $hostParent -Leaf ([IO.Path]::GetFileName($hostPath)) -Access Read -CreateMode OpenExisting
                $guards.Add($hostLease)
                $executable = $hostLease
                $scriptBinding = if ($extension -eq '.ps1') {
                    ConvertTo-StandardValidationScriptArgumentBinding -CommandPath $commandPath -Arguments ([string[]]$Arguments)
                } else { [pscustomobject][ordered]@{ named = @(); positional = @($Arguments) } }
                $scriptBinding | Add-Member -NotePropertyName commandPath -NotePropertyValue ([string]$commandPath)
                $dispatchBytes = [Text.UTF8Encoding]::new($false).GetBytes((Get-StandardValidationScriptDispatchText))
                $bindingBytes = [Text.UTF8Encoding]::new($false).GetBytes((ConvertTo-Json -InputObject $scriptBinding -Depth 10 -Compress))
                $dispatchLease = Open-PlatformFile -ParentLease $captureDirectory -Leaf 'script-dispatch.ps1' -Access ReadWrite -CreateMode CreateNew
                $dispatchLease.WriteNewBytes($dispatchBytes)
                $dispatchBindingLease = Open-PlatformFile -ParentLease $captureDirectory -Leaf 'script-dispatch.json' -Access ReadWrite -CreateMode CreateNew
                $dispatchBindingLease.WriteNewBytes($bindingBytes)
                $dispatchPath = Join-Path $captureRoot 'script-dispatch.ps1'
                $dispatchBindingPath = Join-Path $captureRoot 'script-dispatch.json'
                Assert-PlatformFileIdentity -Lease $dispatchLease -Expected $dispatchLease.Observation -SingleLink -VerifyPath | Out-Null
                Assert-PlatformFileIdentity -Lease $dispatchBindingLease -Expected $dispatchBindingLease.Observation -SingleLink -VerifyPath | Out-Null
                $dispatchObservation = $dispatchLease.Observation
                $dispatchBindingObservation = $dispatchBindingLease.Observation
                $dispatchExpected = Get-StandardValidationBytesSha256 -Bytes $dispatchBytes
                $dispatchBindingExpected = Get-StandardValidationBytesSha256 -Bytes $bindingBytes
                $dispatchBindingLease.Dispose(); $dispatchBindingLease = $null
                $dispatchLease.Dispose(); $dispatchLease = $null
                $dispatchLease = Open-StandardValidationRevalidatedFileLease -ParentLease $captureDirectory -Leaf 'script-dispatch.ps1' -ExpectedObservation $dispatchObservation -Context 'script dispatcher'
                $dispatchBindingLease = Open-StandardValidationRevalidatedFileLease -ParentLease $captureDirectory -Leaf 'script-dispatch.json' -ExpectedObservation $dispatchBindingObservation -Context 'script dispatch binding'
                if ((Get-StandardValidationFileSha256 -Path $dispatchPath -Context 'script dispatcher before launch') -cne $dispatchExpected -or
                    (Get-StandardValidationFileSha256 -Path $dispatchBindingPath -Context 'script dispatch binding before launch') -cne $dispatchBindingExpected) {
                    throw 'Script dispatcher or binding changed before launch.'
                }
                $launchArguments = @('-NoProfile','-NonInteractive','-File',$dispatchPath,'-BindingPath',$dispatchBindingPath)
                $commandPath = $hostPath
            }
            if ($IsWindows -and [IO.Path]::GetFileName($commandPath) -in @('pwsh.exe','powershell.exe')) {
                $launchArguments = @('-ExecutionPolicy','Bypass') + $launchArguments
            }
            $phase = 'verify-executable-binding'
            if ((Resolve-StandardValidationPhysicalCommandPath -Path $originalCommandPath) -cne $resolvedCommandPath -or
                (Resolve-StandardValidationPhysicalCommandPath -Path $executableRequestedPath) -cne $commandPath) {
                throw 'The command path binding changed after leasing.'
            }
            Assert-PlatformFileIdentity -Lease $commandLease -Expected $commandLease.Observation -SingleLink | Out-Null
            $phase = 'start-owned-process'
            if ($null -ne $trustedFileLease) {
                $trustedFileLease.Dispose()
                $trustedFileLease = $null
            }
            $deadline = [DateTimeOffset]::UtcNow.AddSeconds($TimeoutSeconds)
            $lease = Start-PlatformOwnedProcess -ExecutableLease $executable -ArgumentZero $executableRequestedPath -ArgumentList $launchArguments -Environment $childEnvironment `
                -WorkingDirectoryLease $directory -Deadline $deadline -StdoutPath $stdoutPath -StderrPath $stderrPath `
                -OutputLimitCharacters $script:StandardValidationChildOutputQuotaCharacters
            $processId = $lease.Pid; $identity = $lease.StartIdentity; $isolation = $lease.Isolation
            if ($null -ne $dispatchLease) {
                Assert-PlatformFileIdentity -Lease $dispatchLease -Expected $dispatchObservation -SingleLink -VerifyPath | Out-Null
                Assert-PlatformFileIdentity -Lease $dispatchBindingLease -Expected $dispatchBindingObservation -SingleLink -VerifyPath | Out-Null
                if ((Get-StandardValidationFileSha256 -Path $dispatchPath -Context 'script dispatcher after launch') -cne $dispatchExpected -or
                    (Get-StandardValidationFileSha256 -Path $dispatchBindingPath -Context 'script dispatch binding after launch') -cne $dispatchBindingExpected) {
                    throw 'Script dispatcher or binding changed after launch.'
                }
            }
            if ($null -ne $trustedFileObservation) {
                $phase = 'verify-trusted-file-after-start'
                $trustedFileLease = Open-StandardValidationRevalidatedFileLease -ParentLease $trustedFileParent -Leaf ([IO.Path]::GetFileName($trustedFilePath)) -ExpectedObservation $trustedFileObservation -Context 'trusted -File after launch'
                if ((Get-StandardValidationFileSha256 -Path $trustedFilePath -Context 'trusted -File after launch') -cne $trustedFileExpected) {
                    throw 'Trusted -File changed after launch.'
                }
                $trustedFileLease.Dispose()
                $trustedFileLease = $null
            }
            $limits += @($lease.Limitations)
            $timer = [Diagnostics.Stopwatch]::StartNew(); $nextProgress = 0
            while (-not $lease.HasExited -and $null -eq $lease.Cleanup) {
                if (-not [string]::IsNullOrEmpty($CancellationPath) -and [IO.File]::Exists($CancellationPath)) { $cancelled = $true; break }
                if ($EmitSupervisorProgress -and $timer.Elapsed.TotalSeconds -ge $nextProgress) {
                    $elapsed = [int][Math]::Floor($timer.Elapsed.TotalSeconds)
                    $remaining = [int][Math]::Max(0,[Math]::Ceiling(($deadline - [DateTimeOffset]::UtcNow).TotalSeconds))
                    [Console]::Error.WriteLine("Core Pester supervisor utc=$([DateTimeOffset]::UtcNow.ToString('o')) elapsedSeconds=$elapsed remainingSeconds=$remaining state=running")
                    $nextProgress = $timer.Elapsed.TotalSeconds + $SupervisorProgressIntervalSeconds
                }
                [void]$lease.WaitForExit([TimeSpan]::FromMilliseconds(50))
            }
            if ($null -ne $dispatchLease) {
                $phase = 'verify-script-dispatch-after-exit'
                Assert-PlatformFileIdentity -Lease $dispatchLease -Expected $dispatchObservation -SingleLink -VerifyPath | Out-Null
                Assert-PlatformFileIdentity -Lease $dispatchBindingLease -Expected $dispatchBindingObservation -SingleLink -VerifyPath | Out-Null
                if ((Get-StandardValidationFileSha256 -Path $dispatchPath -Context 'script dispatcher after execution') -cne $dispatchExpected -or
                    (Get-StandardValidationFileSha256 -Path $dispatchBindingPath -Context 'script dispatch binding after execution') -cne $dispatchBindingExpected) {
                    throw 'Script dispatcher or binding changed after execution.'
                }
            }
            if ($null -ne $trustedFileObservation) {
                $phase = 'verify-trusted-file-after-exit'
                $trustedFileLease = Open-StandardValidationRevalidatedFileLease -ParentLease $trustedFileParent -Leaf ([IO.Path]::GetFileName($trustedFilePath)) -ExpectedObservation $trustedFileObservation -Context 'trusted -File after execution'
                if ((Get-StandardValidationFileSha256 -Path $trustedFilePath -Context 'trusted -File after execution') -cne $trustedFileExpected) {
                    throw 'Trusted -File changed after execution.'
                }
            }
            $naturalExit = $lease.HasExited -and [string]::IsNullOrEmpty($lease.TerminationReason) -and -not $cancelled
        }
    } catch {
        $nativeStartupFailure = Get-StandardValidationNativeStartupFailure -Exception $_.Exception -Phase $phase
        $startupEvidence = Get-StandardValidationStartupCleanupEvidence -Exception $_.Exception
        $cleanup = $startupEvidence.cleanup
        $cleanedUp = $startupEvidence.cleanedUp
        $stderr = $phase + ': ' + ($startupEvidence.messages -join ' -> ')
        if (-not $cleanedUp) { $status = 'cleanup-failed' }
    } finally {
        if ($null -ne $lease) {
            try {
                $cleanup = Stop-StandardValidationOwnedProcess -Lease $lease -ExpectedStartIdentity $identity -CancellationRequested:$cancelled
                $cleanedUp = Test-StandardValidationCleanupReceipt $cleanup
                $reason = [string]$lease.TerminationReason; $quota = $lease.OutputLimitExceeded
                if ($null -ne $lease.ExitCode) { $exitCode = [int]$lease.ExitCode }
                if (-not $cleanedUp -or $reason -in @('capture-failure','supervisor-failure')) { $status = 'cleanup-failed'; $cleanedUp = $false }
                elseif ($quota) { $status = 'failed' }
                elseif ($cancelled) { $status = 'cancelled' }
                elseif ($reason -ceq 'deadline') { $status = 'timeout' }
                elseif ($naturalExit -and $exitCode -eq 0) { $status = 'passed' }
                else { $status = 'failed' }
            } catch { $status = 'cleanup-failed'; $cleanedUp = $false; $stderr += ' stop-owned-process: ' + $_.Exception.ToString() }
            finally {
                try { $lease.Dispose() } catch { $status = 'cleanup-failed'; $cleanedUp = $false; $stderr += ' dispose-process: ' + $_.Exception.Message }
            }
        }
        if ($null -ne $trustedFileLease) {
            try { $trustedFileLease.Dispose() } catch { $status = 'cleanup-failed'; $cleanedUp = $false; $stderr += ' trusted-file-input: ' + $_.Exception.Message }
        }
        foreach ($temporaryLease in @($dispatchBindingLease,$dispatchLease)) {
            if ($null -ne $temporaryLease) {
                try { $temporaryLease.Dispose() } catch { $status = 'cleanup-failed'; $cleanedUp = $false; $stderr += ' dispatch-input: ' + $_.Exception.Message }
            }
        }
        if ($null -ne $captureDirectory) {
            try {
                foreach ($name in @('stdout','stderr','script-dispatch','script-dispatch.json')) {
                    $leaf = switch ($name) { 'stdout' { 'stdout.txt' } 'stderr' { 'stderr.txt' } 'script-dispatch' { 'script-dispatch.ps1' } default { 'script-dispatch.json' } }
                    $path = Join-Path $captureRoot $leaf
                    if (-not [IO.File]::Exists($path)) { continue }
                    if ($name -in @('stdout','stderr')) {
                        $file = Open-PlatformFile -ParentLease $captureDirectory -Leaf $leaf -Access Read -CreateMode OpenExisting
                        try {
                            $text = [Text.Encoding]::UTF8.GetString($file.ReadAllBytes(4 * $script:StandardValidationChildOutputQuotaCharacters))
                            if ($name -eq 'stderr' -and ($stderr.Length + $text.Length + 2) -gt $script:StandardValidationChildOutputQuotaCharacters) { $outputTruncated=$true }
                            if ($name -eq 'stdout') { $stdout = $text } else { $stderr = Merge-StandardValidationProcessStderr -Existing $stderr -Captured $text -Quota $script:StandardValidationChildOutputQuotaCharacters }
                        } finally { $file.Dispose() }
                    }
                    # P7 owns the shared removal primitive; A1 permits this exact-name
                    # deletion after P2 identity verification and lease closure.
                    [IO.File]::Delete($path)
                }
            } catch { $status = 'cleanup-failed'; $cleanedUp = $false; $stderr += ' capture-finalization: ' + $_.Exception.Message }
            finally { $captureDirectory.Dispose() }
            try { [IO.Directory]::Delete($captureRoot) } catch { $status = 'cleanup-failed'; $cleanedUp = $false; $stderr += ' capture-directory: ' + $_.Exception.Message }
        }
        for ($i = $guards.Count - 1; $i -ge 0; $i--) {
            try { $guards[$i].Dispose() } catch { $status = 'cleanup-failed'; $cleanedUp = $false; $stderr += ' input-lease: ' + $_.Exception.Message }
        }
        if ($stderr.Length -gt $script:StandardValidationChildOutputQuotaCharacters) { $outputTruncated=$true; $stderr = $stderr.Substring(0,$script:StandardValidationChildOutputQuotaCharacters) }
        Complete-StandardValidationPhase -Timing $timing -State $(if ($status -eq 'passed') { 'completed' } elseif ($status -eq 'cancelled') { 'cancelled' } else { 'failed' })
    }
    [pscustomobject][ordered]@{
        startedAt = $startedAt; endedAt = [DateTimeOffset]::UtcNow.ToString('o'); processId = $processId
        exitCode = $exitCode; status = $status
        naturalExit = [bool]$naturalExit
        stdout = $stdout; stderr = $stderr; cleanedUp = $cleanedUp
        outputQuotaExceeded = $quota
        outputTruncated = $outputTruncated
        startupFailure = $nativeStartupFailure
        outputQuotaDiagnostic = $(if ($quota) { "Owned validator output capture quota exceeded (limit=$($script:StandardValidationChildOutputQuotaCharacters) characters per stream)." } else { $null })
        processOwnership = [pscustomobject][ordered]@{
            commandPath = $originalCommandPath; resolvedCommandPath = $resolvedCommandPath
            processId = $processId; startIdentity = $identity; isolation = $isolation
            isolationLevel = $(if ($null -eq $isolation) { $null } elseif ($isolation -ceq 'windows-job-object') { 'strong' } else { 'cooperative' })
            limitations = $limits; terminationReason = $reason; cleanup = $cleanup; runtime = $binding
        }
    }
}

function New-StandardValidationOutputReservation {
    param([Parameter(Mandatory = $true)][string] $Path)
    $fullPath = Get-StandardValidationFullPath -Path $Path -Context 'OutputPath'
    $parent = Open-StandardValidationDirectory ([IO.Path]::GetDirectoryName($fullPath)) -Create
    try {
        $lease = Open-PlatformFile -ParentLease $parent -Leaf ([IO.Path]::GetFileName($fullPath)) -Access ReadWrite -CreateMode CreateNew
        # Empty create-only lease: its sole write publishes final evidence.
        $token = [guid]::NewGuid().ToString('N')
        $lease | Add-Member -NotePropertyName ReservationPath -NotePropertyValue $fullPath
        $lease | Add-Member -NotePropertyName ReservationToken -NotePropertyValue $token
        return [pscustomobject]@{ path=$fullPath; token=$token; stream=$lease }
    } catch { throw "INVALID|OutputPath could not be reserved exclusively: $($_.Exception.Message)" }
    finally { $parent.Dispose() }
}

function Assert-StandardValidationOutputReservation {
    param([Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)]$Stream,
        [Parameter(Mandatory = $true)][string]$Token,
        [Parameter(Mandatory = $true)][string]$Context)
    try {
        if ($Stream.ReservationToken -cne $Token -or $Stream.ReservationPath -cne (Get-StandardValidationFullPath -Path $Path -Context $Context)) { throw 'The reservation does not belong to this output path and token.' }
        # Retained Unix descriptors alone do not bind the requested ancestor names.
        $observed = Assert-PlatformFileIdentity -Lease $Stream -Expected $Stream.Observation -SingleLink -VerifyPath
        if ($observed.Size -ne 0) { throw 'The reserved output was modified before publication.' }
    } catch { throw "FAILED|$Context output reservation is invalid: $($_.Exception.Message)" }
}

function Write-StandardValidationJsonReserved {
    param([Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)]$Stream,
        [Parameter(Mandatory = $true)][string]$Token,
        [Parameter(Mandatory = $true)]$Value)
    $timing = New-StandardValidationPhase -Stage $script:StandardValidationTimingStage -Phase 'report-write' -Silent:(-not $script:StandardValidationTimingEnabled)
    $timing.calls = 1; $state = 'completed'
    try {
        Assert-StandardValidationOutputReservation -Path $Path -Stream $Stream -Token $Token -Context 'Final evidence'
        $bytes = [Text.UTF8Encoding]::new($false).GetBytes(($Value | ConvertTo-Json -Depth 100) + [Environment]::NewLine)
        $Stream.WriteNewBytes($bytes)
        Assert-PlatformFileIdentity -Lease $Stream -Expected $Stream.Observation -SingleLink -VerifyPath | Out-Null
    } catch { $state = 'failed'; throw }
    finally { Complete-StandardValidationPhase -Timing $timing -State $state }
}

function Register-StandardValidationEvidenceArtifact {
    param(
        [Parameter(Mandatory = $true)][string] $Path,
        [Parameter(Mandatory = $true)][string] $Context,
        [string] $ExpectedSha256
    )

    if ($null -eq $script:StandardValidationEvidenceArtifactLedger) {
        $script:StandardValidationEvidenceArtifactLedger = New-Object 'System.Collections.Generic.List[object]'
    }
    $fullPath = Get-StandardValidationFullPath -Path $Path -Context $Context
    Assert-StandardValidationRegularFile -Path $fullPath -Context $Context
    $actualSha256 = Get-StandardValidationFileSha256 -Path $fullPath -Context $Context
    if (-not [string]::IsNullOrWhiteSpace($ExpectedSha256)) {
        Assert-StandardValidationSha256 -Value $ExpectedSha256 -Context "$Context expected hash"
        if ($actualSha256 -cne $ExpectedSha256) {
            throw "FAILED|Previously authenticated validation evidence artifact '$Context' changed before registration."
        }
    }
    [void]$script:StandardValidationEvidenceArtifactLedger.Add([pscustomobject][ordered]@{
        path = $fullPath
        sha256 = $actualSha256
        context = $Context
    })
}

function Assert-StandardValidationEvidenceArtifacts {
    $svPhaseTiming = New-StandardValidationPhase -Stage $script:StandardValidationTimingStage -Phase 'evidence-integrity' -Silent:(-not $script:StandardValidationTimingEnabled)
    $svPhaseTiming.calls = 1
    $svPhaseState = 'completed'

    try {

    if ($null -eq $script:StandardValidationEvidenceArtifactLedger) { return }
    foreach ($artifact in $script:StandardValidationEvidenceArtifactLedger) {
        try {
            Assert-StandardValidationRegularFile -Path ([string]$artifact.path) -Context ([string]$artifact.context)
            $currentSha256 = Get-StandardValidationFileSha256 -Path ([string]$artifact.path) -Context ([string]$artifact.context)
        }
        catch {
            throw "FAILED|Previously written validation evidence artifact '$($artifact.context)' is missing or not a regular file."
        }
        if ([string]$currentSha256 -cne [string]$artifact.sha256) {
            throw "FAILED|Previously written validation evidence artifact '$($artifact.context)' changed after it was written."
        }
    }

    }
    catch {
        $svPhaseState = if ($_.Exception.Message.StartsWith('CANCELLED|',[StringComparison]::Ordinal)) { 'cancelled' } else { 'failed' }
        throw
    }
    finally {
        Complete-StandardValidationPhase -Timing $svPhaseTiming -State $svPhaseState
    }
}

function Write-StandardValidationJsonCreate {
    param(
        [Parameter(Mandatory = $true)][string] $Path,
        [Parameter(Mandatory = $true)] $Value,
        [string] $Context = 'artifact output'
    )
    $svPhaseTiming = New-StandardValidationPhase -Stage $script:StandardValidationTimingStage -Phase 'evidence-write' -Silent:(-not $script:StandardValidationTimingEnabled)
    $svPhaseTiming.calls = 1
    $svPhaseState = 'completed'

    try {


    $fullPath = Get-StandardValidationFullPath -Path $Path -Context $Context
    $parent = [System.IO.Path]::GetDirectoryName($fullPath)
    if (-not [string]::IsNullOrWhiteSpace($parent)) { [void](New-Item -ItemType Directory -Path $parent -Force) }
    $json = $Value | ConvertTo-Json -Depth 100
    $bytes = (New-Object Text.UTF8Encoding($false)).GetBytes($json + [Environment]::NewLine)
    $directory = Open-StandardValidationDirectory $parent -Create
    try {
        $file = Open-PlatformFile -ParentLease $directory -Leaf ([IO.Path]::GetFileName($fullPath)) -Access Write -CreateMode CreateNew
        try { $file.WriteNewBytes($bytes) }
        finally { $file.Dispose() }
    } finally { $directory.Dispose() }
    Register-StandardValidationEvidenceArtifact -Path $fullPath -Context $Context
    return $fullPath

    }
    catch {
        $svPhaseState = if ($_.Exception.Message.StartsWith('CANCELLED|',[StringComparison]::Ordinal)) { 'cancelled' } else { 'failed' }
        throw
    }
    finally {
        Complete-StandardValidationPhase -Timing $svPhaseTiming -State $svPhaseState
    }
}

function Write-StandardValidationStageReceipt {
    param([Parameter(Mandatory = $true)][string] $RunRoot, [Parameter(Mandatory = $true)] $Stage)

    $stageRoot = Join-Path $RunRoot ([string]$Stage.id)
    [void](New-Item -ItemType Directory -Path $stageRoot -Force)
    [void](Write-StandardValidationJsonCreate `
        -Path (Join-Path $stageRoot 'receipt.json') `
        -Value $Stage `
        -Context "stage '$($Stage.id)' receipt")
}

function Get-StandardValidationOutputHash {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string] $Stdout, [Parameter(Mandatory = $true)][AllowEmptyString()][string] $Stderr)
    return Get-StandardValidationTextSha256 -Value ([string]$Stdout + "`n---stderr---`n" + [string]$Stderr)
}

function Get-StandardValidationHostPlatform {
    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) { return 'windows' }
    try {
        if ([Runtime.InteropServices.RuntimeInformation]::IsOSPlatform([Runtime.InteropServices.OSPlatform]::OSX)) { return 'macos' }
        if ([Runtime.InteropServices.RuntimeInformation]::IsOSPlatform([Runtime.InteropServices.OSPlatform]::Linux)) { return 'linux' }
    }
    catch { }
    return 'unknown'
}

function Get-StandardValidationNativeStartupFailure {
    param([Exception] $Exception, [string] $Phase)
    while ($null -ne $Exception) {
        if ($Exception.GetType().FullName -ceq 'SyuanTsai.AIInstructions.PlatformRuntime.PlatformErrnoException' -and
            $Exception.Operation -ceq 'posix_spawn') {
            return [pscustomobject]@{phase=$Phase;operation='posix_spawn';nativeErrorCode=$Exception.Errno}
        }
        $Exception=$Exception.InnerException
    }
    return $null
}

function Get-StandardValidationNativeProbeFailureKind {
    param($Process, [string] $Platform)
    # Classification is deliberately narrower than the reserved failure-kind
    # vocabulary. A child saying "unsupported" is never a native diagnostic.
    if ($Platform -cnotin @('linux','macos') -or $null -eq $Process) { return $null }
    foreach ($flag in @('cleanedUp','outputQuotaExceeded','outputTruncated')) {
        $value = Get-StandardValidationProperty $Process $flag
        if ($value -isnot [bool] -or $value -ne ($flag -ceq 'cleanedUp')) { return $null }
    }
    if ([string]$Process.status -cnotin @('failed','startup-failed') -or
        [int]$Process.exitCode -eq 0) { return $null }
    $startup = Get-StandardValidationProperty $Process 'startupFailure'
    if ([string]$Process.status -ceq 'startup-failed') {
        if ($null -ne $startup -and [string]$startup.phase -ceq 'start-owned-process' -and
            [string](Get-StandardValidationProperty $startup 'operation') -ceq 'posix_spawn' -and
            ([int]$startup.nativeErrorCode -eq 8 -or ($Platform -ceq 'macos' -and [int]$startup.nativeErrorCode -eq 86))) {
            return 'executable-format-unsupported'
        }
        return $null
    }
    $naturalExit = Get-StandardValidationProperty $Process 'naturalExit'
    if ($naturalExit -isnot [bool] -or -not $naturalExit) { return $null }
    $stderr = ([string]$Process.stderr -replace '\x1b\[[0-9;]*[A-Za-z]', '') -replace '\r\n', "`n"
    if ($Platform -ceq 'linux' -and $stderr -cmatch '(?m)^ImportError: [^\n]+: wrong ELF class: ELFCLASS(?:32|64)\s*$') { return 'executable-format-unsupported' }
    if ($Platform -ceq 'macos' -and $stderr -cmatch '(?m)^ImportError: dlopen\([^\n]+incompatible architecture \(have [^\n]+, need [^\n]+\)') { return 'executable-format-unsupported' }
    if ($Platform -ceq 'linux' -and $stderr -cmatch '(?m)^ImportError: [^\n]+: version [`'']GLIBC_[0-9.]+[''`] not found \(required by [^\n]+\)\s*$') { return 'runtime-unsupported' }
    return $null
}

function New-StandardValidationNativeProbeContext {
    param($CommandSpec, $Receipt, $ReceiptBinding, [string] $RunId, [string] $CandidateId,
        [string] $EventId, [string] $RunRoot)
    if ($null -eq $Receipt -or [string]$Receipt.toolName -cne 'skillspector' -or
        [string]$Receipt.source -cne 'NVIDIA/SkillSpector' -or
        [string]$Receipt.resolutionRunId -cne ([guid]$RunId).ToString('N') -or
        [string]$Receipt.launcher.kind -cne 'skillspector-python') {
        throw 'BLOCKED|Native probe requires runner-observed execution from a verified frozen SkillSpector Python receipt.'
    }
    # The caller supplies a receipt already authenticated by the signed v1 or
    # frozen Core v2 reader. Neither argv nor executable comes from an envelope.
    $launcher = $Receipt.launcher
    $arguments = [string[]]@('-I','-B','-c','from skillspector.cli import app; app()','--help')
    $context = [pscustomobject][ordered]@{
        schemaVersion=1; runId=([guid]$RunId).ToString('N'); candidateId=$CandidateId; eventId=$EventId
        dispatchCommandSha256=[string]$CommandSpec.commandSha256
        dispatchArgumentsSha256=Get-StandardValidationTextSha256 (ConvertTo-Json -InputObject ([string[]]$CommandSpec.arguments) -Compress)
        commandPath=[string]$launcher.runtimePath; commandSha256=[string]$launcher.runtimeSha256
        arguments=$arguments; argumentsSha256=Get-StandardValidationTextSha256 (ConvertTo-Json -InputObject $arguments -Compress)
        toolReceiptSha256=[string]$ReceiptBinding.sha256; runtimeReceiptSha256=[string]$Receipt.launcherDigestSha256
        receiptPath=[string]$ReceiptBinding.path; installRoot=[string]$Receipt.installRoot
        installedClosureSha256=[string]$Receipt.installedClosureSha256
        outputPath=Join-Path (Join-Path $RunRoot 'events') ("probe-$EventId.json")
    }
    Assert-StandardValidationNativeProbeContextUnchanged $context
    return $context
}

function Assert-StandardValidationNativeProbeContextUnchanged {
    param($ProbeContext)
    foreach ($pair in @(@('receiptPath','toolReceiptSha256'),@('commandPath','commandSha256'))) {
        if ((Get-StandardValidationFileSha256 -Path $ProbeContext.($pair[0]) -Context 'native probe identity') -cne [string]$ProbeContext.($pair[1])) {
            throw 'BLOCKED|Native probe receipt or runtime changed.'
        }
    }
    if ((Get-StandardValidationDirectoryClosureSha256 -Root $ProbeContext.installRoot -Context 'native probe closure') -cne [string]$ProbeContext.installedClosureSha256) {
        throw 'BLOCKED|Native probe installed closure changed.'
    }
    $stream = [IO.File]::OpenRead($ProbeContext.commandPath)
    try { $header=New-Object byte[] 4; if ($stream.Read($header,0,4) -ne 4) { throw 'BLOCKED|Native probe executable header is missing.' } }
    finally { $stream.Dispose() }
    $magic=[BitConverter]::ToString($header)
    if ($magic -notmatch '^(7F-45-4C-46|4D-5A-|CF-FA-ED-FE|CE-FA-ED-FE|FE-ED-FA-CF|FE-ED-FA-CE|CA-FE-BA-BE|BE-BA-FE-CA|CA-FE-BA-BF|BF-BA-FE-CA)') {
        throw 'BLOCKED|Native probe executable is a wrapper or has an unrecognized native header.'
    }
}

function Assert-StandardValidationNativeProbeProcessBinding {
    param($Process, $ProbeContext, [Parameter(Mandatory=$true)][string] $ExpectedOutputSha256)
    $snapshot = Get-StandardValidationNativeProbeSnapshot -Path $ProbeContext.outputPath
    if ([string]$snapshot.sha256 -cne $ExpectedOutputSha256) { throw 'BLOCKED|Native probe process readback hash differs.' }
    $raw = $snapshot.value.process
    foreach ($field in @('startedAt','endedAt','exitCode','status','stdout','stderr','cleanedUp','outputQuotaExceeded','processOwnership')) {
        if ($field -in @('startedAt','endedAt')) {
            # Core's general JSON reader may materialize ISO timestamps as
            # DateTime; the P2 probe reader preserves strings. Compare instants.
            $actualTime=[DateTimeOffset](Get-StandardValidationProperty $Process $field)
            $expectedTime=[DateTimeOffset](Get-StandardValidationProperty $raw $field)
            if ($actualTime.UtcTicks -ne $expectedTime.UtcTicks) { throw 'BLOCKED|Native probe process timestamp differs from the event.' }
            continue
        }
        if ((ConvertTo-Json -InputObject (Get-StandardValidationProperty $Process $field) -Depth 30 -Compress) -cne
            (ConvertTo-Json -InputObject (Get-StandardValidationProperty $raw $field) -Depth 30 -Compress)) {
            throw 'BLOCKED|Native probe process readback differs from the event.'
        }
    }
}

function Get-StandardValidationNativeProbeSnapshot {
    param([Parameter(Mandatory=$true)][string] $Path)
    $directory=Open-StandardValidationDirectory ([IO.Path]::GetDirectoryName($Path))
    try {
        $file=Open-PlatformFile -ParentLease $directory -Leaf ([IO.Path]::GetFileName($Path)) -Access Read -CreateMode OpenExisting
        try {
            $bytes=$file.ReadAllBytes(32MB)
            Assert-PlatformFileIdentity -Lease $file -Expected $file.Observation -SingleLink | Out-Null
        } finally { $file.Dispose() }
    } finally { $directory.Dispose() }
    $text=[Text.UTF8Encoding]::new($false,$true).GetString($bytes)
    $value = ConvertFrom-StandardValidationJsonPreservingDates -Text $text -Context 'native probe raw output'
    return [pscustomobject]@{sha256=Get-StandardValidationBytesSha256 $bytes;value=$value}
}

function Invoke-StandardValidationNativeProbe {
    param($ProbeContext, [string] $WorkingDirectory, [int] $TimeoutSeconds, [string] $CancellationPath,
        [string] $HostPlatform, $Policy)
    Assert-StandardValidationNativeProbeContextUnchanged $ProbeContext
    $process = Invoke-StandardValidationProcess -Command $ProbeContext.commandPath -Arguments $ProbeContext.arguments `
        -WorkingDirectory $WorkingDirectory -Environment @{} -TimeoutSeconds $TimeoutSeconds -CancellationPath $CancellationPath
    Assert-StandardValidationNativeProbeContextUnchanged $ProbeContext
    $raw = [pscustomobject]@{ schemaVersion=1; evidenceType='runner-native-skillspector-probe-v1'; probeExecuted=$true; binding=$ProbeContext; process=$process }
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($ProbeContext.outputPath))
    [void](Write-StandardValidationJsonCreate -Path $ProbeContext.outputPath -Value $raw -Context 'native probe raw output')
    $hash = Get-StandardValidationFileSha256 -Path $ProbeContext.outputPath -Context 'native probe raw output'
    Register-StandardValidationEvidenceArtifact -Path $ProbeContext.outputPath -ExpectedSha256 $hash -Context 'native probe raw output'
    if ([string]$process.status -ceq 'cancelled') { throw 'CANCELLED|The SkillSpector native probe was cancelled.' }
    if ([string]$process.status -ceq 'passed' -and [int]$process.exitCode -eq 0 -and
        $process.cleanedUp -eq $true -and -not $process.outputQuotaExceeded -and -not $process.outputTruncated) { return $null }
    $kind = Get-StandardValidationNativeProbeFailureKind -Process $process -Platform $HostPlatform
    if ([string]::IsNullOrEmpty($kind)) { throw 'BLOCKED|Native probe did not establish an approved platform incompatibility.' }
    $evidence = [pscustomobject][ordered]@{
        platform=$HostPlatform; runtimeIdentity=$ProbeContext.runtimeReceiptSha256; toolIdentity=$ProbeContext.toolReceiptSha256
        attemptedCommand=$ProbeContext.commandPath; rawResult=$hash; failureKind=$kind
        incompatibilityReason='Runner captured an approved native loader or executable format failure.'
        scannerPassed=$false; coverageComplete=$false; scannerExecuted=$false; releaseEligible=$false
        nativeProbe=[pscustomobject]@{ probeExecuted=$true; binding=$ProbeContext; outputSha256=$hash }
    }
    return Assert-StandardValidationSkillSpectorPlatformUnavailableEvidence -Evidence $evidence -Policy $Policy -HostPlatform $HostPlatform -ProbeContext $ProbeContext
}

function Assert-StandardValidationNativeProbeEvidence {
    param($Evidence, $ProbeContext, [string] $HostPlatform)
    if ($null -eq $ProbeContext -or $null -eq (Get-StandardValidationProperty $Evidence 'nativeProbe')) {
        throw 'BLOCKED|Platform exception lacks runner-observed native execution evidence.'
    }
    $probe = $Evidence.nativeProbe
    Assert-StandardValidationExactPropertySet -Object $probe -Expected @('probeExecuted','binding','outputSha256') -Context 'native probe evidence'
    if ($probe.probeExecuted -isnot [bool] -or -not $probe.probeExecuted) { throw 'BLOCKED|Native probe was not executed.' }
    if ((ConvertTo-Json $probe.binding -Depth 20 -Compress) -cne (ConvertTo-Json $ProbeContext -Depth 20 -Compress)) {
        throw 'BLOCKED|Native probe run, candidate, event, command, arguments or receipt binding differs.'
    }
    Assert-StandardValidationNativeProbeContextUnchanged $ProbeContext
    $snapshot = Get-StandardValidationNativeProbeSnapshot -Path $ProbeContext.outputPath
    if ([string]$snapshot.sha256 -cne [string]$probe.outputSha256 -or [string]$Evidence.rawResult -cne [string]$snapshot.sha256) { throw 'BLOCKED|Native probe raw output hash differs.' }
    $raw = $snapshot.value
    if ([string]$raw.evidenceType -cne 'runner-native-skillspector-probe-v1' -or $raw.schemaVersion -ne 1 -or
        (Get-StandardValidationProperty $raw 'probeExecuted') -isnot [bool] -or -not $raw.probeExecuted -or
        (ConvertTo-Json $raw.binding -Depth 20 -Compress) -cne (ConvertTo-Json $ProbeContext -Depth 20 -Compress) -or
        [string]$raw.process.processOwnership.commandPath -cne [string]$ProbeContext.commandPath -or
        [string]$Evidence.runtimeIdentity -cne [string]$ProbeContext.runtimeReceiptSha256 -or
        [string]$Evidence.toolIdentity -cne [string]$ProbeContext.toolReceiptSha256 -or
        [string]$Evidence.attemptedCommand -cne [string]$ProbeContext.commandPath) { throw 'BLOCKED|Native probe raw identity differs.' }
    $kind = Get-StandardValidationNativeProbeFailureKind -Process $raw.process -Platform $HostPlatform
    if ([string]::IsNullOrEmpty($kind) -or $kind -cne [string]$Evidence.failureKind) { throw 'BLOCKED|Native probe has no approved native incompatibility.' }
    if ([string]$raw.process.status -cne 'startup-failed') {
        Assert-StandardValidationProcessOwnership -Ownership $raw.process.processOwnership -Passed
    }
}

function Get-StandardValidationAdvancedProbeContext {
    param($Report, [Alias('Event')]$SourceEvent)
    if ($null -eq $SourceEvent -or [string]$SourceEvent.candidateId -cne [string]$Report.candidate.candidateId -or
        [string]$SourceEvent.stageId -cne 'skillspector-static' -or [string]$SourceEvent.toolId -cne 'staticAnalyzer') { throw 'BLOCKED|Native probe static event is missing.' }
    $reportAdapter = Get-StandardValidationProperty -Object $Report -Name 'adapter'
    if ([string](Get-StandardValidationProperty -Object $reportAdapter -Name 'mode') -ceq 'development-harness') {
        throw 'BLOCKED|Native probe retained readback requires the immutable trust-anchor root.'
    }
    $runRoot = Split-Path -Parent (Split-Path -Parent ([string]$SourceEvent.outputPath))
    if (-not (Test-StandardValidationPathWithin -Path $runRoot -Root $Report.artifacts.root)) { throw 'BLOCKED|Native probe event is outside report artifacts.' }
    $rawEvent = (Get-StandardValidationJsonSnapshot -Path ([string]$SourceEvent.outputPath) -Context 'native probe retained event' -PreserveDateStrings).value
    $eventProcess = Get-StandardValidationProperty -Object $rawEvent -Name 'process'
    $eventStartedAt = Get-StandardValidationProperty -Object $eventProcess -Name 'startedAt'
    if ($null -eq $eventStartedAt -or [string]::IsNullOrWhiteSpace([string]$eventStartedAt)) {
        throw 'BLOCKED|Native probe event timestamp is missing.'
    }
    try {
        $freshnessReferenceTime = [DateTimeOffset]::Parse([string]$eventStartedAt, [Globalization.CultureInfo]::InvariantCulture)
    }
    catch {
        throw 'BLOCKED|Native probe event timestamp is missing.'
    }
    $snapshot = Get-StandardValidationJsonSnapshot -Path (Join-Path $runRoot 'probe-adapter.json') -Context 'native probe retained adapter'
    if ([string]$snapshot.sha256 -cne [string]$Report.adapter.sha256) { throw 'BLOCKED|Native probe retained adapter differs.' }
    $spec = $snapshot.value.staticAnalyzer
    $trustAnchorRoot = Assert-StandardValidationCanonicalRootPath `
        -Path (Join-Path $script:StandardValidationRepositoryRoot 'docs/standards/trust-anchors') `
        -Context 'immutable validation trust-anchor root'
    $tool = Assert-StandardValidationToolReceipt -Provenance $spec.provenance -CommandPath (Get-StandardValidationFullPath -Path ([string]$spec.command) -Context 'retained native probe command') -CandidateRoot (Join-Path $runRoot 'candidate-snapshot') -ArtifactsRoot $Report.artifacts.root -TrustAnchorRoot $trustAnchorRoot -RunId ([guid]$Report.runId) -ExpectedToolName skillspector -Context 'retained native probe' -FreshnessReferenceTime $freshnessReferenceTime
    $receipt = (Get-StandardValidationJsonSnapshot -Path $tool.path -Context 'retained native probe receipt').value
    $command = [pscustomobject]@{command=$spec.command; commandSha256=$tool.executableSha256; arguments=@($spec.arguments)}
    if ([string]$SourceEvent.commandSha256 -cne $command.commandSha256) { throw 'BLOCKED|Native probe dispatch command differs.' }
    return New-StandardValidationNativeProbeContext -CommandSpec $command -Receipt $receipt -ReceiptBinding $tool -RunId $Report.runId -CandidateId $Report.candidate.candidateId -EventId $SourceEvent.eventId -RunRoot $runRoot
}

function ConvertTo-StandardValidationSkillSpectorPlatformUnavailableEvidence {
    param(
        [Parameter(Mandatory = $true)] $Evidence,
        [Parameter(Mandatory = $true)] $Policy,
        [Parameter(Mandatory = $true)][string] $HostPlatform,
        [string] $Context = 'SkillSpector platform-unavailable evidence'
    )

    if ($null -eq $Evidence -or $null -eq $Policy) { throw "BLOCKED|$Context is missing policy-bound evidence." }
    $baseEvidenceFields = @('platform', 'runtimeIdentity', 'toolIdentity', 'attemptedCommand', 'rawResult', 'failureKind', 'incompatibilityReason')
    $normalizedEvidenceFields = @($baseEvidenceFields + @('scannerPassed', 'coverageComplete', 'scannerExecuted', 'releaseEligible'))
    $expectedPolicyFields = @(
        'status', 'eligiblePlatforms', 'windowsRequired', 'requiredEvidence', 'acceptedFailureKinds',
        'rejectedFailureKinds', 'scannerPassed', 'coverageComplete', 'releaseEligible', 'nativeProbeContract'
    )
    $actualPolicyFields = @($Policy.PSObject.Properties.Name | Sort-Object)
    if (($actualPolicyFields -join ',') -cne (@($expectedPolicyFields | Sort-Object) -join ',')) {
        throw 'BLOCKED|SkillSpector platform-unavailable policy has an unexpected property set.'
    }
    if ([string]$Policy.nativeProbeContract -cne 'runner-native-skillspector-probe-v1') { throw 'BLOCKED|Native probe policy contract is unsupported.' }
    $hasProbe = Test-StandardValidationHasProperty $Evidence 'nativeProbe'
    if ($hasProbe) { $baseEvidenceFields += 'nativeProbe'; $normalizedEvidenceFields += 'nativeProbe' }
    $actualEvidenceFields = @($Evidence.PSObject.Properties.Name | Sort-Object)
    if (($actualEvidenceFields -join ',') -cne (@($baseEvidenceFields | Sort-Object) -join ',') -and
        ($actualEvidenceFields -join ',') -cne (@($normalizedEvidenceFields | Sort-Object) -join ',')) {
        throw "BLOCKED|$Context has an unexpected property set."
    }
    if ($actualEvidenceFields.Count -eq $normalizedEvidenceFields.Count -and
        ([bool]$Evidence.scannerPassed -or [bool]$Evidence.coverageComplete -or [bool]$Evidence.scannerExecuted -or [bool]$Evidence.releaseEligible)) {
        throw "BLOCKED|$Context must not claim scanner PASS, execution, complete coverage, or release eligibility."
    }
    if ($actualEvidenceFields.Count -eq $normalizedEvidenceFields.Count) {
        foreach ($flag in @('scannerPassed','coverageComplete','scannerExecuted','releaseEligible')) {
            if ($Evidence.$flag -isnot [bool]) { throw "BLOCKED|$Context requires typed false scanner and release flags." }
        }
    }
    $windowsRequired = Get-StandardValidationProperty -Object $Policy -Name 'windowsRequired'
    $policyScannerPassed = Get-StandardValidationProperty -Object $Policy -Name 'scannerPassed'
    $policyCoverageComplete = Get-StandardValidationProperty -Object $Policy -Name 'coverageComplete'
    $policyReleaseEligible = Get-StandardValidationProperty -Object $Policy -Name 'releaseEligible'
    if ([string](Get-StandardValidationProperty -Object $Policy -Name 'status') -cne 'platform-unavailable' -or
        $windowsRequired -isnot [bool] -or -not [bool]$windowsRequired -or
        $policyScannerPassed -isnot [bool] -or [bool]$policyScannerPassed -or
        $policyCoverageComplete -isnot [bool] -or [bool]$policyCoverageComplete -or
        $policyReleaseEligible -isnot [bool] -or [bool]$policyReleaseEligible) {
        throw 'BLOCKED|SkillSpector platform-unavailable policy is not fail closed.'
    }
    $eligiblePlatforms = @((Get-StandardValidationProperty -Object $Policy -Name 'eligiblePlatforms') | ForEach-Object { [string]$_ })
    if (($eligiblePlatforms -join ',') -cne 'linux,macos' -or $eligiblePlatforms -contains 'windows') {
        throw 'BLOCKED|SkillSpector platform-unavailable policy must exclude Windows.'
    }
    $requiredEvidence = @((Get-StandardValidationProperty -Object $Policy -Name 'requiredEvidence') | ForEach-Object { [string]$_ })
    if (($requiredEvidence -join ',') -cne 'platform,runtimeIdentity,toolIdentity,attemptedCommand,rawResult,failureKind,incompatibilityReason,nativeProbe') {
        throw 'BLOCKED|SkillSpector platform-unavailable policy evidence fields are incomplete.'
    }
    $platform = [string](Get-StandardValidationProperty -Object $Evidence -Name 'platform')
    if ($HostPlatform -ceq 'windows' -or $HostPlatform -cnotin @('linux', 'macos') -or
        $platform -cne $HostPlatform -or $platform -cnotin $eligiblePlatforms) {
        throw "BLOCKED|$Context is not allowed on host platform '$HostPlatform'."
    }
    foreach ($name in @('runtimeIdentity', 'toolIdentity', 'attemptedCommand', 'rawResult', 'incompatibilityReason')) {
        $value = Get-StandardValidationProperty -Object $Evidence -Name $name
        if ($value -isnot [string] -or [string]::IsNullOrWhiteSpace([string]$value)) {
            throw "BLOCKED|$Context is missing '$name'."
        }
    }
    $failureKind = [string](Get-StandardValidationProperty -Object $Evidence -Name 'failureKind')
    $acceptedFailureKinds = @((Get-StandardValidationProperty -Object $Policy -Name 'acceptedFailureKinds') | ForEach-Object { [string]$_ })
    $rejectedFailureKinds = @((Get-StandardValidationProperty -Object $Policy -Name 'rejectedFailureKinds') | ForEach-Object { [string]$_ })
    if (($acceptedFailureKinds -join ',') -cne 'runtime-unsupported,tool-platform-unsupported,executable-format-unsupported' -or
        ($rejectedFailureKinds -join ',') -cne 'scan-failure,missing-configuration,timeout,findings,missing-package,download-failure,cancelled,output-truncated,output-quota,cleanup-uncertain,unclassified-exit' -or
        $failureKind -cnotin $acceptedFailureKinds -or $failureKind -cin $rejectedFailureKinds) {
        throw "BLOCKED|$Context failure kind '$failureKind' is not an execution incompatibility."
    }
    $normalized = [pscustomobject][ordered]@{
        platform = $platform
        runtimeIdentity = [string]$Evidence.runtimeIdentity
        toolIdentity = [string]$Evidence.toolIdentity
        attemptedCommand = [string]$Evidence.attemptedCommand
        rawResult = [string]$Evidence.rawResult
        failureKind = $failureKind
        incompatibilityReason = [string]$Evidence.incompatibilityReason
        scannerPassed = $false
        coverageComplete = $false
        scannerExecuted = $false
        releaseEligible = $false
    }
    if ($hasProbe) { $normalized | Add-Member -NotePropertyName nativeProbe -NotePropertyValue $Evidence.nativeProbe }
    return $normalized
}

function Assert-StandardValidationSkillSpectorPlatformUnavailableEvidence {
    param(
        [Parameter(Mandatory = $true)] $Evidence,
        [Parameter(Mandatory = $true)] $Policy,
        [Parameter(Mandatory = $true)][string] $HostPlatform,
        [string] $Context = 'SkillSpector platform-unavailable evidence',
        $ProbeContext
    )
    $normalized = ConvertTo-StandardValidationSkillSpectorPlatformUnavailableEvidence -Evidence $Evidence -Policy $Policy -HostPlatform $HostPlatform -Context $Context
    Assert-StandardValidationNativeProbeEvidence -Evidence $normalized -ProbeContext $ProbeContext -HostPlatform $HostPlatform
    return $normalized
}

function Assert-StandardValidationSkillSpectorRawEnvelopeBinding {
    param($Envelope, [string] $ExpectedStatus, $Evidence, $Policy, [string] $HostPlatform)
    $rawStatus = [string](Get-StandardValidationProperty -Object $Envelope -Name 'status')
    if ($rawStatus -cne $ExpectedStatus) { throw 'FAILED|SkillSpector raw envelope status differs from the report.' }
    if ($ExpectedStatus -cne 'platform-unavailable') { return }
    if ([string](Get-StandardValidationProperty -Object $Envelope -Name 'decision') -cne 'PLATFORM_UNAVAILABLE') {
        throw 'FAILED|SkillSpector raw envelope decision differs from the report.'
    }
    try {
        $rawEvidence = ConvertTo-StandardValidationSkillSpectorPlatformUnavailableEvidence -Evidence (Get-StandardValidationProperty -Object $Envelope -Name 'platformUnavailableEvidence') -Policy $Policy -HostPlatform $HostPlatform
        $reportEvidence = ConvertTo-StandardValidationSkillSpectorPlatformUnavailableEvidence -Evidence $Evidence -Policy $Policy -HostPlatform $HostPlatform
        if ((ConvertTo-Json -InputObject $rawEvidence -Depth 10 -Compress) -cne (ConvertTo-Json -InputObject $reportEvidence -Depth 10 -Compress)) {
            throw 'Normalized evidence differs.'
        }
    }
    catch { throw 'FAILED|SkillSpector raw envelope evidence differs from the report or is invalid.' }
}

function Assert-StandardValidationToolEnvelope {
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string] $Stdout,
        [Parameter(Mandatory = $true)] $ProcessResult,
        [Parameter(Mandatory = $true)][string] $CandidateId,
        [Parameter(Mandatory = $true)][string] $Context,
        [string] $SkillId,
        [string] $SkillInventorySha256,
        [string[]] $ExpectedActiveSkills,
        [switch] $AllowPlatformUnavailable,
        $PlatformUnavailablePolicy,
        $ProbeContext,
        [string] $HostPlatform = (Get-StandardValidationHostPlatform)
    )

    $nativeDecision = $false
    if ($null -ne $ProbeContext -and $Stdout.TrimStart().StartsWith('{')) {
        try { $nativeDecision = [string](Get-StandardValidationProperty ($Stdout | ConvertFrom-Json) 'status') -ceq 'platform-unavailable' }
        catch { $nativeDecision = $false }
    }
    if (-not $nativeDecision -and [string]$ProcessResult.status -ne 'passed') {
        if ([string]$ProcessResult.status -eq 'cancelled') { throw 'CANCELLED|A validation child process was cancelled.' }
        throw "FAILED|$Context process status was '$($ProcessResult.status)'."
    }
    if (-not $nativeDecision -and [int]$ProcessResult.exitCode -ne 0) { throw "FAILED|$Context returned exit code $($ProcessResult.exitCode)." }
    if ([string]::IsNullOrWhiteSpace($Stdout)) { throw "FAILED|$Context produced no output envelope." }
    try { $envelope = $Stdout.Trim() | ConvertFrom-Json }
    catch { throw "FAILED|$Context produced unparsable output: $($_.Exception.Message)" }
    if ($envelope -is [array] -or $null -eq $envelope) { throw "FAILED|$Context output envelope must be an object." }
    $envelopeStatus = [string](Get-StandardValidationProperty -Object $envelope -Name 'status')
    if ((Get-StandardValidationProperty -Object $envelope -Name 'schemaVersion') -ne 1) {
        throw "FAILED|$Context did not report a passed versioned result."
    }
    if ($envelopeStatus -ceq 'platform-unavailable') {
        if (-not $AllowPlatformUnavailable -or
            [string](Get-StandardValidationProperty -Object $envelope -Name 'decision') -cne 'PLATFORM_UNAVAILABLE') {
            throw "BLOCKED|$Context reported an unauthorized platform-unavailable result."
        }
        [void](Assert-StandardValidationSkillSpectorPlatformUnavailableEvidence `
            -Evidence (Get-StandardValidationProperty -Object $envelope -Name 'platformUnavailableEvidence') `
            -Policy $PlatformUnavailablePolicy `
            -ProbeContext $ProbeContext `
            -HostPlatform $HostPlatform `
            -Context "$Context platform-unavailable evidence")
        Assert-StandardValidationNativeProbeProcessBinding -Process $ProcessResult -ProbeContext $ProbeContext -ExpectedOutputSha256 $envelope.platformUnavailableEvidence.nativeProbe.outputSha256
    }
    elseif ($envelopeStatus -cne 'passed' -or
        [string](Get-StandardValidationProperty -Object $envelope -Name 'decision') -cne 'PASS') {
        throw "FAILED|$Context did not report a passed versioned result."
    }
    if ([string](Get-StandardValidationProperty -Object $envelope -Name 'candidateIdentity') -cne $CandidateId) {
        throw "FAILED|$Context evidence is bound to a different candidate."
    }
    if (-not [string]::IsNullOrWhiteSpace($SkillId) -and
        [string](Get-StandardValidationProperty -Object $envelope -Name 'skillId') -cne $SkillId) {
        throw "FAILED|$Context evidence is missing the expected Skill identity '$SkillId'."
    }
    if (-not [string]::IsNullOrWhiteSpace($SkillInventorySha256) -and
        [string](Get-StandardValidationProperty -Object $envelope -Name 'skillInventorySha256') -cne $SkillInventorySha256) {
        throw "FAILED|$Context evidence is missing the expected Skill inventory identity."
    }
    if ($null -ne $ExpectedActiveSkills) {
        $actualSkills = Get-StandardValidationProperty -Object $envelope -Name 'activeSkills'
        if ($actualSkills -isnot [array] -or (@($actualSkills | Sort-Object) -join "`n") -cne (@($ExpectedActiveSkills | Sort-Object) -join "`n")) {
            throw "FAILED|$Context evidence does not cover the complete active Skill set."
        }
    }
    return ,$envelope
}

function Assert-StandardValidationRepositoryTestEnvelope {
    param(
        [Parameter(Mandatory = $true)] $Envelope,
        [Parameter(Mandatory = $true)][string] $Context
    )

    $testInventory = Get-StandardValidationProperty -Object $Envelope -Name 'testInventory'
    if ($testInventory -isnot [array] -or @($testInventory).Count -eq 0) {
        throw "FAILED|$Context must provide a typed, non-empty testInventory."
    }
    foreach ($test in @($testInventory)) {
        if ($test -is [string]) {
            if ([string]::IsNullOrWhiteSpace([string]$test) -or [string]$test -match '[\x00-\x1F\x7F]') {
                throw "FAILED|$Context testInventory contains an empty or unsafe test identity."
            }
            continue
        }
        if ($null -eq $test -or $test -is [array] -or $null -eq $test.PSObject) {
            throw "FAILED|$Context testInventory must contain non-empty test identities."
        }
        $identityFound = $false
        foreach ($propertyName in @('id', 'name', 'path')) {
            $identity = Get-StandardValidationProperty -Object $test -Name $propertyName
            if ($identity -is [string] -and -not [string]::IsNullOrWhiteSpace([string]$identity) -and
                [string]$identity -notmatch '[\x00-\x1F\x7F]') {
                $identityFound = $true
                break
            }
        }
        if (-not $identityFound) {
            throw "FAILED|$Context testInventory contains an object without a test identity."
        }
    }

    $testResult = Get-StandardValidationProperty -Object $Envelope -Name 'testResult'
    $domainAdapterResult = Get-StandardValidationProperty -Object $Envelope -Name 'domainAdapterResult'
    foreach ($binding in @(
        [pscustomobject]@{ name = 'testResult'; value = $testResult },
        [pscustomobject]@{ name = 'domainAdapterResult'; value = $domainAdapterResult }
    )) {
        if ($null -eq $binding.value -or $binding.value -is [array] -or $null -eq $binding.value.PSObject) {
            throw "FAILED|$Context must provide a typed $($binding.name) object."
        }
        $status = Get-StandardValidationProperty -Object $binding.value -Name 'status'
        $decision = Get-StandardValidationProperty -Object $binding.value -Name 'decision'
        if ($status -isnot [string] -or $decision -isnot [string] -or
            [string]$status -cne 'passed' -or [string]$decision -cne 'PASS') {
            throw "FAILED|$Context $($binding.name) must report status=passed and decision=PASS."
        }
    }
    return [pscustomobject][ordered]@{
        testInventory = @($testInventory)
        testResult = $testResult
        domainAdapterResult = $domainAdapterResult
    }
}

function Test-StandardValidationIntegerValue {
    param([AllowNull()] $Value)

    return ($Value -is [int] -or $Value -is [long] -or $Value -is [int16] -or $Value -is [byte] -or $Value -is [uint16] -or $Value -is [uint32] -or $Value -is [uint64])
}

function Test-StandardValidationIntegerRange {
    param(
        [AllowNull()] $Value,
        [Parameter(Mandatory = $true)][decimal] $Minimum,
        [Parameter(Mandatory = $true)][decimal] $Maximum
    )

    if (-not (Test-StandardValidationIntegerValue -Value $Value)) { return $false }
    try {
        $number = [decimal]$Value
        return ($number -ge $Minimum -and $number -le $Maximum)
    }
    catch { return $false }
}

function Get-StandardValidationSourceTestInventoryIdentities {
    param(
        [Parameter(Mandatory = $true)][AllowNull()] $Inventory,
        [Parameter(Mandatory = $true)][string] $Context
    )

    if ($Inventory -isnot [array] -or @($Inventory).Count -eq 0) {
        throw "FAILED|$Context testInventory must be a non-empty array."
    }
    $identities = New-Object 'System.Collections.Generic.List[string]'
    $uniqueIdentities = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach ($test in @($Inventory)) {
        $identity = $null
        if ($test -is [string]) { $identity = [string]$test }
        elseif ($null -ne $test -and $test -isnot [array]) {
            foreach ($identityProperty in @('id', 'name', 'path')) {
                $candidateIdentity = Get-StandardValidationProperty -Object $test -Name $identityProperty
                if ($candidateIdentity -is [string] -and -not [string]::IsNullOrWhiteSpace([string]$candidateIdentity)) {
                    $identity = [string]$candidateIdentity
                    break
                }
            }
        }
        if ($null -eq $identity -or [string]::IsNullOrWhiteSpace([string]$identity) -or
            [string]$identity -match '[\x00-\x1F\x7F]' -or -not $uniqueIdentities.Add([string]$identity)) {
            throw "FAILED|$Context testInventory contains an empty, unsafe, or duplicate test identity."
        }
        [void]$identities.Add([string]$identity)
    }
    $sortedIdentities = [string[]]$identities.ToArray()
    [Array]::Sort($sortedIdentities, [StringComparer]::Ordinal)
    return ,$sortedIdentities
}

function Test-StandardValidationSourceEventOutputBinding {
    param(
        [Alias('Event')][Parameter(Mandatory = $true)] $SourceEvent,
        [Parameter(Mandatory = $true)] $Report
    )

    $cleanedUp = Get-StandardValidationProperty -Object $SourceEvent -Name 'cleanedUp'
    $outputPath = Get-StandardValidationProperty -Object $SourceEvent -Name 'outputPath'
    $artifacts = Get-StandardValidationProperty -Object $Report -Name 'artifacts'
    $artifactRoot = Get-StandardValidationProperty -Object $artifacts -Name 'root'
    if ($cleanedUp -isnot [bool] -or -not [bool]$cleanedUp -or
        $outputPath -isnot [string] -or [string]::IsNullOrWhiteSpace([string]$outputPath) -or
        $artifactRoot -isnot [string] -or [string]::IsNullOrWhiteSpace([string]$artifactRoot)) {
        return $false
    }

    try {
        $fullOutputPath = Get-StandardValidationFullPath -Path ([string]$outputPath) -Context 'source-stage event output'
        if (-not (Test-StandardValidationPathWithin -Path $fullOutputPath -Root ([string]$artifactRoot)) -or
            -not (Test-Path -LiteralPath $fullOutputPath -PathType Leaf)) {
            return $false
        }
        Assert-StandardValidationNoReparsePoints -Root $fullOutputPath -Context 'source-stage event output'
        $rawOutput = Get-StandardValidationJson -Path $fullOutputPath -Context 'source-stage event output'
        $rawProcess = Get-StandardValidationProperty -Object $rawOutput -Name 'process'
        $eventOwnership = Get-StandardValidationProperty -Object $SourceEvent -Name 'processOwnership'
        $rawOwnership = Get-StandardValidationProperty -Object $rawProcess -Name 'processOwnership'
        if ($null -ne $eventOwnership -or $null -ne $rawOwnership) {
            if ($null -eq $eventOwnership -or $null -eq $rawOwnership) { return $false }
            if ([string]$rawProcess.status -cne 'startup-failed') { Assert-StandardValidationProcessOwnership -Ownership $eventOwnership -Passed }
            if ([string]$rawProcess.status -cne 'startup-failed') { Assert-StandardValidationProcessOwnership -Ownership $rawOwnership -Passed }
            if ((Convert-StandardValidationValueToCanonicalJson $eventOwnership -Context 'event process ownership') -cne (Convert-StandardValidationValueToCanonicalJson $rawOwnership -Context 'raw process ownership')) { return $false }
        }
        $rawSchemaVersion = Get-StandardValidationProperty -Object $rawOutput -Name 'schemaVersion'
        $rawStdout = Get-StandardValidationProperty -Object $rawOutput -Name 'stdout'
        $rawStderr = Get-StandardValidationProperty -Object $rawOutput -Name 'stderr'
        $eventId = [string](Get-StandardValidationProperty -Object $SourceEvent -Name 'eventId')
        $stageId = [string](Get-StandardValidationProperty -Object $SourceEvent -Name 'stageId')
        $toolId = [string](Get-StandardValidationProperty -Object $SourceEvent -Name 'toolId')
        $skillId = Get-StandardValidationProperty -Object $SourceEvent -Name 'skillId'
        $candidateId = [string](Get-StandardValidationProperty -Object $SourceEvent -Name 'candidateId')
        $eventExitCode = Get-StandardValidationProperty -Object $SourceEvent -Name 'exitCode'
        $eventStatus = [string](Get-StandardValidationProperty -Object $SourceEvent -Name 'status')
        $rawExitCode = Get-StandardValidationProperty -Object $rawProcess -Name 'exitCode'
        $rawProcessStatus = [string](Get-StandardValidationProperty -Object $rawProcess -Name 'status')
        $rawCleanedUp = Get-StandardValidationProperty -Object $rawProcess -Name 'cleanedUp'
        $rawProcessStdout = Get-StandardValidationProperty -Object $rawProcess -Name 'stdout'
        $rawProcessStderr = Get-StandardValidationProperty -Object $rawProcess -Name 'stderr'
        $isProbe = $eventStatus -ceq 'platform-unavailable'
        $expectedRawProcessStatus = if ($isProbe) { $rawProcessStatus } else { $eventStatus }
        if ($isProbe -and $rawProcessStatus -cnotin @('failed','startup-failed','passed')) { return $false }
        if (-not (Test-StandardValidationIntegerRange -Value $rawSchemaVersion -Minimum 1 -Maximum 1) -or
            [string](Get-StandardValidationProperty -Object $rawOutput -Name 'eventId') -cne $eventId -or
            [string](Get-StandardValidationProperty -Object $rawOutput -Name 'stageId') -cne $stageId -or
            [string](Get-StandardValidationProperty -Object $rawOutput -Name 'toolId') -cne $toolId -or
            (Get-StandardValidationProperty -Object $rawOutput -Name 'candidateId') -cne $candidateId -or
            (Get-StandardValidationProperty -Object $rawOutput -Name 'skillId') -cne $skillId -or
            -not (Test-StandardValidationIntegerRange -Value $rawExitCode -Minimum $(if ($isProbe) { -1 } else { 0 }) -Maximum ([decimal][int]::MaxValue)) -or
            -not (Test-StandardValidationIntegerRange -Value $eventExitCode -Minimum $(if ($isProbe) { -1 } else { 0 }) -Maximum ([decimal][int]::MaxValue)) -or
            [decimal]$rawExitCode -ne [decimal]$eventExitCode -or
            $rawProcessStatus -cne $expectedRawProcessStatus -or $rawCleanedUp -isnot [bool] -or -not [bool]$rawCleanedUp -or
            $rawStdout -isnot [string] -or $rawStderr -isnot [string] -or
            $rawProcessStdout -isnot [string] -or $rawProcessStderr -isnot [string] -or
            (-not $isProbe -and $rawProcessStdout -cne $rawStdout) -or $rawProcessStderr -cne $rawStderr) {
            return $false
        }
        return ((Get-StandardValidationOutputHash -Stdout $rawStdout -Stderr $rawStderr) -ceq
            [string](Get-StandardValidationProperty -Object $SourceEvent -Name 'outputSha256'))
    }
    catch {
        return $false
    }
}

function New-StandardValidationSourceConformanceResult {
    param(
        [AllowNull()] $Report,
        [Parameter(Mandatory = $true)][string] $ExpectedSourceRevision,
        [AllowNull()] $RepositoryTestEvidence,
        [AllowNull()] $RepositoryTestDispatches,
        [AllowNull()] $Policy,
        [string] $HostPlatform = (Get-StandardValidationHostPlatform)
    )

    $reasons = New-Object 'System.Collections.Generic.List[string]'
    $candidate = $null
    $stages = @()
    $sourceRevision = $null
    $candidateId = $null
    $contentSha256 = $null
    $canonicalState = $null
    $canonicalExitCode = $null
    $canonicalReleaseEligible = $false
    $stageSixStatus = $null
    $pesterProjectionEvents = @()
    $inventoryCount = 0
    $pesterTotal = $null
    $pesterPassed = $null
    $pesterSkipped = $null
    $pesterFailed = $null
    $pesterOutputSha256 = '0' * 64
    $pesterInventorySha256 = Get-StandardValidationTextSha256 -Value ''
    $scannerCoverageComplete = $false
    $platformUnavailableEvidence = $null

    if ($null -eq $Report) {
        [void]$reasons.Add('report-missing')
    }
    else {
        $candidate = Get-StandardValidationProperty -Object $Report -Name 'candidate'
        $stages = Get-StandardValidationProperty -Object $Report -Name 'stages'
        $sourceRevision = [string](Get-StandardValidationProperty -Object $candidate -Name 'sourceRevision')
        $candidateId = [string](Get-StandardValidationProperty -Object $candidate -Name 'candidateId')
        $contentSha256 = [string](Get-StandardValidationProperty -Object $candidate -Name 'contentSha256')
        $canonicalState = [string](Get-StandardValidationProperty -Object $Report -Name 'state')
        $canonicalExitCode = Get-StandardValidationProperty -Object $Report -Name 'exitCode'
        $canonicalReleaseValue = Get-StandardValidationProperty -Object $Report -Name 'releaseEligible'
        $canonicalReleaseEligible = if ($canonicalReleaseValue -is [bool]) { [bool]$canonicalReleaseValue } else { $false }

        $reportSchemaVersion = Get-StandardValidationProperty -Object $Report -Name 'schemaVersion'
        $reportRunId = [guid]::Empty
        if (-not (Test-StandardValidationIntegerRange -Value $reportSchemaVersion -Minimum 1 -Maximum 1) -or
            [string](Get-StandardValidationProperty -Object $Report -Name 'evidence') -cne 'standard-validation-evidence-v1' -or
            [string](Get-StandardValidationProperty -Object $Report -Name 'contract') -cne 'standard-validation-contract-v1' -or
            -not [guid]::TryParse([string](Get-StandardValidationProperty -Object $Report -Name 'runId'), [ref]$reportRunId)) {
            [void]$reasons.Add('report-envelope-invalid')
        }
        if ($null -eq $candidate) { [void]$reasons.Add('candidate-missing') }
        if ($canonicalReleaseValue -isnot [bool]) { [void]$reasons.Add('canonical-release-state-missing') }
        if ($sourceRevision -cnotmatch '^[0-9a-f]{40}$' -or $sourceRevision -cne $ExpectedSourceRevision) {
            [void]$reasons.Add('candidate-revision-mismatch')
        }
        if ($candidateId -cnotmatch '^[0-9a-f]{64}$') { [void]$reasons.Add('candidate-id-invalid') }
        if ($contentSha256 -cnotmatch '^[0-9a-f]{64}$') { [void]$reasons.Add('candidate-content-digest-invalid') }

        $expectedStages = @('controlled-acquisition', 'integrity-verification', 'package-validation', 'skillspector-static', 'repository-tests')
        if ($stages.Count -ne 10) { [void]$reasons.Add('canonical-stage-count-invalid') }
        for ($index = 0; $index -lt $expectedStages.Count; $index++) {
            $stage = if ($index -lt $stages.Count) { $stages[$index] } else { $null }
            $actualId = [string](Get-StandardValidationProperty -Object $stage -Name 'id')
            $actualOrder = Get-StandardValidationProperty -Object $stage -Name 'order'
            $actualStatus = [string](Get-StandardValidationProperty -Object $stage -Name 'status')
            if ($null -eq $stage -or $actualId -cne $expectedStages[$index] -or
                -not (Test-StandardValidationIntegerRange -Value $actualOrder -Minimum ($index + 1) -Maximum ($index + 1))) {
                [void]$reasons.Add("source-stage-$($index + 1)-identity-invalid")
            }
            if ($index -eq 3 -and $actualStatus -ceq 'platform-unavailable') {
                try {
                    $policyStage = @((Get-StandardValidationProperty -Object $Policy -Name 'stages') | Where-Object { [string]$_.id -ceq 'skillspector-static' })
                    if ($policyStage.Count -ne 1) { throw 'SkillSpector policy stage is missing or ambiguous.' }
                    $platformUnavailableEvidence = Assert-StandardValidationSkillSpectorPlatformUnavailableEvidence `
                        -Evidence (Get-StandardValidationProperty -Object $stage -Name 'platformUnavailableEvidence') `
                        -Policy (Get-StandardValidationProperty -Object $policyStage[0] -Name 'platformUnavailableException') `
                        -HostPlatform $HostPlatform `
                        -ProbeContext (Get-StandardValidationAdvancedProbeContext -Report $Report -SourceEvent @($stage.events)[0]) `
                        -Context 'source conformance SkillSpector platform-unavailable evidence'
                }
                catch { [void]$reasons.Add('source-stage-4-platform-unavailable-evidence-invalid') }
            }
            elseif ($index -eq 3 -and $actualStatus -ceq 'passed') {
                $scannerCoverageComplete = $true
            }
            elseif ($actualStatus -cne 'passed') { [void]$reasons.Add("source-stage-$($index + 1)-not-passed") }
        }

        $stageSix = if ($stages.Count -ge 6) { $stages[5] } else { $null }
        $stageSixStatus = [string](Get-StandardValidationProperty -Object $stageSix -Name 'status')
        if ($null -eq $stageSix -or [string](Get-StandardValidationProperty -Object $stageSix -Name 'id') -cne 'conditional-semantic-scan') {
            [void]$reasons.Add('stage-6-identity-invalid')
        }
        if (($canonicalState -ceq 'BLOCKED' -and
                (-not (Test-StandardValidationIntegerRange -Value $canonicalExitCode -Minimum 10 -Maximum 10) -or $stageSixStatus -cne 'blocked' -or $canonicalReleaseEligible)) -or
            ($canonicalState -ceq 'PASS' -and
                (-not (Test-StandardValidationIntegerRange -Value $canonicalExitCode -Minimum 0 -Maximum 0) -or
                    $stageSixStatus -cnotin @('passed', 'not-applicable'))) -or
            $canonicalState -cnotin @('BLOCKED', 'PASS')) {
            [void]$reasons.Add('canonical-terminal-state-invalid')
        }

        $activeSkills = Get-StandardValidationProperty -Object $candidate -Name 'activeSkills'
        if ($activeSkills.Count -eq 0 -or @($activeSkills | Where-Object { $_ -isnot [string] -or [string]::IsNullOrWhiteSpace([string]$_) }).Count -gt 0 -or
            @($activeSkills | Sort-Object -Unique).Count -ne $activeSkills.Count) {
            [void]$reasons.Add('active-skill-inventory-invalid')
        }

        foreach ($stageIndex in @(2, 3, 4)) {
            if ($stageIndex -ge $stages.Count) { continue }
            $stage = $stages[$stageIndex]
            $stageId = $expectedStages[$stageIndex]
            $events = Get-StandardValidationProperty -Object $stage -Name 'events'
            if ($events.Count -eq 0) {
                [void]$reasons.Add("$stageId-events-missing")
                continue
            }
            foreach ($eventRecord in $events) {
                $eventGuid = [guid]::Empty
                $eventId = [string](Get-StandardValidationProperty -Object $eventRecord -Name 'eventId')
                $eventStageId = [string](Get-StandardValidationProperty -Object $eventRecord -Name 'stageId')
                $eventCandidateId = [string](Get-StandardValidationProperty -Object $eventRecord -Name 'candidateId')
                $eventStatus = [string](Get-StandardValidationProperty -Object $eventRecord -Name 'status')
                $eventExitCode = Get-StandardValidationProperty -Object $eventRecord -Name 'exitCode'
                $eventToolId = [string](Get-StandardValidationProperty -Object $eventRecord -Name 'toolId')
                $commandSha256 = [string](Get-StandardValidationProperty -Object $eventRecord -Name 'commandSha256')
                $outputSha256 = [string](Get-StandardValidationProperty -Object $eventRecord -Name 'outputSha256')
                $expectedEventStatus = if ($stageIndex -eq 3 -and [string](Get-StandardValidationProperty -Object $stage -Name 'status') -ceq 'platform-unavailable') { 'platform-unavailable' } else { 'passed' }
                if (-not [guid]::TryParse($eventId, [ref]$eventGuid) -or $eventStageId -cne $stageId -or
                    $eventCandidateId -cne $candidateId -or $eventStatus -cne $expectedEventStatus -or
                    -not (Test-StandardValidationIntegerRange -Value $eventExitCode -Minimum $(if ($expectedEventStatus -ceq 'platform-unavailable') { -1 } else { 0 }) -Maximum $(if ($expectedEventStatus -ceq 'platform-unavailable') { [int]::MaxValue } else { 0 })) -or
                    [string]::IsNullOrWhiteSpace($eventToolId) -or $commandSha256 -cnotmatch '^[0-9a-f]{64}$' -or
                    $outputSha256 -cnotmatch '^[0-9a-f]{64}$') {
                    [void]$reasons.Add("$stageId-event-invalid")
                }
                if (-not (Test-StandardValidationSourceEventOutputBinding -SourceEvent $eventRecord -Report $Report)) {
                    [void]$reasons.Add("$stageId-event-output-invalid")
                }
                elseif ($stageIndex -eq 3 -and ($eventStatus -ceq 'platform-unavailable' -or $expectedEventStatus -ceq 'platform-unavailable')) {
                    try {
                        $rawEvent = Get-StandardValidationJson -Path ([string](Get-StandardValidationProperty -Object $eventRecord -Name 'outputPath')) -Context 'SkillSpector source projection raw event'
                        $rawEnvelope = ([string](Get-StandardValidationProperty -Object $rawEvent -Name 'stdout')) | ConvertFrom-Json
                        $policyStage = @((Get-StandardValidationProperty -Object $Policy -Name 'stages') | Where-Object { [string]$_.id -ceq 'skillspector-static' })
                        if ($policyStage.Count -ne 1) { throw 'Missing unique SkillSpector policy.' }
                        Assert-StandardValidationNativeProbeProcessBinding -Process $rawEvent.process -ProbeContext (Get-StandardValidationAdvancedProbeContext -Report $Report -SourceEvent $eventRecord) -ExpectedOutputSha256 $rawEnvelope.platformUnavailableEvidence.nativeProbe.outputSha256
                        Assert-StandardValidationSkillSpectorRawEnvelopeBinding -Envelope $rawEnvelope -ExpectedStatus $expectedEventStatus -Evidence (Get-StandardValidationProperty -Object $stage -Name 'platformUnavailableEvidence') -Policy (Get-StandardValidationProperty -Object $policyStage[0] -Name 'platformUnavailableException') -HostPlatform $HostPlatform
                    }
                    catch { [void]$reasons.Add('skillspector-static-raw-envelope-mismatch') }
                }
            }
        }

        if ($stages.Count -ge 3) {
            $packageEvents = Get-StandardValidationProperty -Object $stages[2] -Name 'events'
            foreach ($toolId in @('package-adapter', 'skill-validator', 'skill-tools')) {
                $toolEvents = @($packageEvents | Where-Object { [string](Get-StandardValidationProperty -Object $_ -Name 'toolId') -ceq $toolId })
                if ($toolId -ceq 'package-adapter') {
                    if ($toolEvents.Count -ne 1 -or $null -ne (Get-StandardValidationProperty -Object $toolEvents[0] -Name 'skillId')) {
                        [void]$reasons.Add('package-adapter-coverage-invalid')
                    }
                }
                else {
                    $coveredSkills = @($toolEvents | ForEach-Object { [string](Get-StandardValidationProperty -Object $_ -Name 'skillId') } | Sort-Object -Unique)
                    if ($toolEvents.Count -ne $activeSkills.Count -or (@($coveredSkills) -join "`n") -cne (@($activeSkills | Sort-Object) -join "`n")) {
                        [void]$reasons.Add("$toolId-coverage-invalid")
                    }
                }
            }
        }
        if ($stages.Count -ge 4) {
            $staticEvents = Get-StandardValidationProperty -Object $stages[3] -Name 'events'
            if ($staticEvents.Count -ne 1 -or [string](Get-StandardValidationProperty -Object $staticEvents[0] -Name 'toolId') -cne 'staticAnalyzer') {
                [void]$reasons.Add('static-analyzer-event-invalid')
            }
        }
    }

    $testRecords = @()
    if ($null -ne $RepositoryTestEvidence) { $testRecords = @($RepositoryTestEvidence) }
    $stageFive = if ($stages.Count -ge 5) { $stages[4] } else { $null }
    $stageFiveEvents = @()
    if ($null -ne $stageFive) {
        $stageFiveEventValue = Get-StandardValidationProperty -Object $stageFive -Name 'events'
        if ($null -ne $stageFiveEventValue) { $stageFiveEvents = $stageFiveEventValue }
    }
    $orderedTestRecordIndexes = New-Object 'System.Collections.Generic.List[int]'
    $usedTestRecordIndexes = New-Object 'System.Collections.Generic.HashSet[int]'
    foreach ($stageEvent in $stageFiveEvents) {
        $stageEventId = [string](Get-StandardValidationProperty -Object $stageEvent -Name 'eventId')
        $stageEventToolId = [string](Get-StandardValidationProperty -Object $stageEvent -Name 'toolId')
        for ($recordIndex = 0; $recordIndex -lt $testRecords.Count; $recordIndex++) {
            $candidateRecord = $testRecords[$recordIndex]
            if ([string](Get-StandardValidationProperty -Object $candidateRecord -Name 'eventId') -ceq $stageEventId -and
                [string](Get-StandardValidationProperty -Object $candidateRecord -Name 'toolId') -ceq $stageEventToolId) {
                [void]$orderedTestRecordIndexes.Add($recordIndex)
                [void]$usedTestRecordIndexes.Add($recordIndex)
            }
        }
    }
    for ($recordIndex = 0; $recordIndex -lt $testRecords.Count; $recordIndex++) {
        if (-not $usedTestRecordIndexes.Contains($recordIndex)) { [void]$orderedTestRecordIndexes.Add($recordIndex) }
    }
    $orderedTestRecords = New-Object 'System.Collections.Generic.List[object]'
    foreach ($recordIndex in $orderedTestRecordIndexes) { [void]$orderedTestRecords.Add($testRecords[$recordIndex]) }
    $testRecords = $orderedTestRecords.ToArray()
    $recordEventBindings = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    $dispatchKinds = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
    foreach ($dispatch in @($RepositoryTestDispatches)) {
        $dispatchId = [string](Get-StandardValidationProperty -Object $dispatch -Name 'id')
        $dispatchKind = [string](Get-StandardValidationProperty -Object $dispatch -Name 'kind')
        if ($dispatchId -cnotmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$' -or
            $dispatchKind -cnotin @('general', 'pester') -or
            $dispatchKinds.ContainsKey($dispatchId)) {
            [void]$reasons.Add('repository-test-dispatch-kind-invalid')
            continue
        }
        $dispatchKinds.Add($dispatchId, $dispatchKind)
    }
    if ($dispatchKinds.Count -ne $stageFiveEvents.Count) {
        [void]$reasons.Add('repository-test-dispatch-kind-invalid')
    }
    $pesterProjectionEvents = @()
    $pesterInventoryBindings = New-Object 'System.Collections.Generic.List[string]'
    $pesterOutputBindings = New-Object 'System.Collections.Generic.List[string]'
    $pesterTotalAggregate = [decimal]0
    $pesterPassedAggregate = [decimal]0
    $pesterSkippedAggregate = [decimal]0
    $pesterFailedAggregate = [decimal]0
    $pesterFailedFieldPresent = $false

    if ($testRecords.Count -eq 0 -or $stageFiveEvents.Count -eq 0) {
        [void]$reasons.Add('pester-evidence-missing-or-ambiguous')
    }
    if ($testRecords.Count -ne $stageFiveEvents.Count) {
        [void]$reasons.Add('repository-test-record-event-count-mismatch')
    }

    foreach ($record in $testRecords) {
        $recordToolId = [string](Get-StandardValidationProperty -Object $record -Name 'toolId')
        $recordToolRole = [string](Get-StandardValidationProperty -Object $record -Name 'toolRole')
        $recordEventId = [string](Get-StandardValidationProperty -Object $record -Name 'eventId')
        $recordCandidateId = [string](Get-StandardValidationProperty -Object $record -Name 'candidateId')
        $recordOutputSha256 = [string](Get-StandardValidationProperty -Object $record -Name 'outputSha256')
        $dispatchKind = $null
        if (-not $dispatchKinds.TryGetValue($recordToolId, [ref]$dispatchKind)) {
            [void]$reasons.Add('repository-test-dispatch-kind-invalid')
            continue
        }
        $expectedRole = if ($dispatchKind -ceq 'pester') { 'pester' } else { 'domain' }
        if ($recordToolRole -cne $expectedRole -or $recordToolId -cnotmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') {
            [void]$reasons.Add('repository-test-role-or-id-invalid')
        }
        $matchingEvents = @($stageFiveEvents | Where-Object {
                [string](Get-StandardValidationProperty -Object $_ -Name 'eventId') -ceq $recordEventId -and
                [string](Get-StandardValidationProperty -Object $_ -Name 'toolId') -ceq $recordToolId
            })
        if ($matchingEvents.Count -ne 1) {
            [void]$reasons.Add('repository-test-record-event-binding-invalid')
            continue
        }
        if (-not $recordEventBindings.Add($recordEventId)) {
            [void]$reasons.Add('repository-test-record-event-duplicate')
            continue
        }
        $pesterEvent = $matchingEvents[0]
        $eventCandidateId = [string](Get-StandardValidationProperty -Object $pesterEvent -Name 'candidateId')
        $eventOutputSha256 = [string](Get-StandardValidationProperty -Object $pesterEvent -Name 'outputSha256')
        if ($recordCandidateId -cne $candidateId -or $eventCandidateId -cne $candidateId -or
            $recordOutputSha256 -cnotmatch '^[0-9a-f]{64}$' -or $recordOutputSha256 -cne $eventOutputSha256) {
            [void]$reasons.Add('pester-event-binding-invalid')
        }
        if (-not (Test-StandardValidationSourceEventOutputBinding -SourceEvent $pesterEvent -Report $Report)) {
            [void]$reasons.Add('pester-event-output-invalid')
            continue
        }

        $recordInventory = Get-StandardValidationProperty -Object $record -Name 'testInventory'
        $recordTestResult = Get-StandardValidationProperty -Object $record -Name 'testResult'
        $recordDomainResult = Get-StandardValidationProperty -Object $record -Name 'domainAdapterResult'
        $recordInventoryIdentities = $null
        $rawInventoryIdentities = $null
        $rawEnvelope = $null
        try {
            $rawEvent = Get-StandardValidationJson `
                -Path ([string](Get-StandardValidationProperty -Object $pesterEvent -Name 'outputPath')) `
                -Context 'repository-test raw event'
            $rawProcess = Get-StandardValidationProperty -Object $rawEvent -Name 'process'
            $rawStdout = Get-StandardValidationProperty -Object $rawProcess -Name 'stdout'
            if ($rawStdout -isnot [string] -or [string]::IsNullOrWhiteSpace([string]$rawStdout)) {
                throw 'Repository-test event stdout is missing its typed tool envelope.'
            }
            $rawEnvelope = ([string]$rawStdout).Trim() | ConvertFrom-Json -ErrorAction Stop
            if ($null -eq $rawEnvelope -or $rawEnvelope -is [array]) {
                throw 'Repository-test event stdout must contain one typed tool envelope.'
            }
            $recordInventoryIdentities = Get-StandardValidationSourceTestInventoryIdentities `
                -Inventory $recordInventory `
                -Context 'repository-test typed record'
            $rawInventoryIdentities = Get-StandardValidationSourceTestInventoryIdentities `
                -Inventory (Get-StandardValidationProperty -Object $rawEnvelope -Name 'testInventory') `
                -Context 'repository-test raw event envelope'
        }
        catch {
            [void]$reasons.Add('pester-test-inventory-or-raw-event-invalid')
            continue
        }
        if (($recordInventoryIdentities -join "`n") -cne ($rawInventoryIdentities -join "`n")) {
            [void]$reasons.Add('pester-record-raw-inventory-mismatch')
        }
        if ([string](Get-StandardValidationProperty -Object $rawEnvelope -Name 'candidateIdentity') -cne $candidateId) {
            [void]$reasons.Add('pester-event-binding-invalid')
        }

        $rawTestResult = Get-StandardValidationProperty -Object $rawEnvelope -Name 'testResult'
        $rawDomainResult = Get-StandardValidationProperty -Object $rawEnvelope -Name 'domainAdapterResult'
        foreach ($binding in @(
                [pscustomobject]@{ name = 'testResult'; raw = $rawTestResult; typed = $recordTestResult },
                [pscustomobject]@{ name = 'domainAdapterResult'; raw = $rawDomainResult; typed = $recordDomainResult }
            )) {
            foreach ($propertyName in @('status', 'decision')) {
                $rawValue = Get-StandardValidationProperty -Object $binding.raw -Name $propertyName
                $typedValue = Get-StandardValidationProperty -Object $binding.typed -Name $propertyName
                if ($rawValue -isnot [string] -or $typedValue -isnot [string] -or $rawValue -cne $typedValue) {
                    [void]$reasons.Add('pester-record-raw-result-mismatch')
                }
            }
        }
        foreach ($countName in @('total', 'passed', 'skipped', 'failed')) {
            $rawHasCount = Test-StandardValidationHasProperty -Object $rawTestResult -Name $countName
            $typedHasCount = Test-StandardValidationHasProperty -Object $recordTestResult -Name $countName
            $rawCount = Get-StandardValidationProperty -Object $rawTestResult -Name $countName
            $typedCount = Get-StandardValidationProperty -Object $recordTestResult -Name $countName
            if ($rawHasCount -ne $typedHasCount -or ($rawHasCount -and $rawCount -cne $typedCount)) {
                [void]$reasons.Add('pester-record-raw-count-mismatch')
            }
        }
        foreach ($resultName in @('status', 'decision', 'result')) {
            $rawHasResult = Test-StandardValidationHasProperty -Object $rawDomainResult -Name $resultName
            $typedHasResult = Test-StandardValidationHasProperty -Object $recordDomainResult -Name $resultName
            $rawValue = Get-StandardValidationProperty -Object $rawDomainResult -Name $resultName
            $typedValue = Get-StandardValidationProperty -Object $recordDomainResult -Name $resultName
            if ($rawHasResult -ne $typedHasResult -or ($rawHasResult -and $rawValue -cne $typedValue)) {
                [void]$reasons.Add('pester-record-raw-result-mismatch')
            }
        }
        if ([string](Get-StandardValidationProperty -Object $recordTestResult -Name 'status') -cne 'passed' -or
            [string](Get-StandardValidationProperty -Object $recordTestResult -Name 'decision') -cne 'PASS' -or
            [string](Get-StandardValidationProperty -Object $recordDomainResult -Name 'status') -cne 'passed' -or
            [string](Get-StandardValidationProperty -Object $recordDomainResult -Name 'decision') -cne 'PASS') {
            [void]$reasons.Add('pester-result-not-passed')
        }

        $countNames = @('total', 'passed', 'skipped', 'failed')
        $presentCountNames = @($countNames | Where-Object { Test-StandardValidationHasProperty -Object $recordTestResult -Name $_ })
        if ($dispatchKind -ceq 'general') {
            if ($presentCountNames.Count -ne 0) { [void]$reasons.Add('repository-test-dispatch-counts-invalid') }
            continue
        }
        if ($presentCountNames.Count -eq 0) {
            [void]$reasons.Add('pester-execution-counts-invalid')
            continue
        }

        $pesterTotalValue = Get-StandardValidationProperty -Object $recordTestResult -Name 'total'
        $pesterPassedValue = Get-StandardValidationProperty -Object $recordTestResult -Name 'passed'
        $pesterSkippedValue = Get-StandardValidationProperty -Object $recordTestResult -Name 'skipped'
        $pesterFailedPresent = Test-StandardValidationHasProperty -Object $recordTestResult -Name 'failed'
        $pesterFailedValue = Get-StandardValidationProperty -Object $recordTestResult -Name 'failed'
        if (-not (Test-StandardValidationIntegerRange -Value $pesterTotalValue -Minimum 1 -Maximum ([decimal][int]::MaxValue)) -or
            -not (Test-StandardValidationIntegerRange -Value $pesterPassedValue -Minimum 1 -Maximum ([decimal][int]::MaxValue)) -or
            -not (Test-StandardValidationIntegerRange -Value $pesterSkippedValue -Minimum 0 -Maximum ([decimal][int]::MaxValue)) -or
            [decimal]$pesterPassedValue + [decimal]$pesterSkippedValue -ne [decimal]$pesterTotalValue -or
            ($pesterFailedPresent -and -not (Test-StandardValidationIntegerRange -Value $pesterFailedValue -Minimum 0 -Maximum 0))) {
            [void]$reasons.Add('pester-execution-counts-invalid')
            continue
        }
        if ($recordInventoryIdentities.Count -eq 0) {
            [void]$reasons.Add('pester-test-inventory-invalid')
            continue
        }

        $nextTotal = $pesterTotalAggregate + [decimal]$pesterTotalValue
        $nextPassed = $pesterPassedAggregate + [decimal]$pesterPassedValue
        $nextSkipped = $pesterSkippedAggregate + [decimal]$pesterSkippedValue
        $failedCountForDispatch = [decimal]0
        if ($pesterFailedPresent) { $failedCountForDispatch = [decimal]$pesterFailedValue }
        $nextFailed = $pesterFailedAggregate + $failedCountForDispatch
        if ($nextTotal -gt [decimal][int]::MaxValue -or $nextPassed -gt [decimal][int]::MaxValue -or
            $nextSkipped -gt [decimal][int]::MaxValue -or $nextFailed -gt [decimal][int]::MaxValue) {
            [void]$reasons.Add('pester-aggregate-counts-out-of-range')
            continue
        }
        $pesterTotalAggregate = $nextTotal
        $pesterPassedAggregate = $nextPassed
        $pesterSkippedAggregate = $nextSkipped
        $pesterFailedAggregate = $nextFailed
        if ($pesterFailedPresent) { $pesterFailedFieldPresent = $true }

        $perEventInventorySha256 = Get-StandardValidationTextSha256 -Value ($recordInventoryIdentities -join "`n")
        $pesterProjectionEvents += [pscustomobject][ordered]@{
            eventId = $recordEventId
            toolId = $recordToolId
            outputSha256 = $recordOutputSha256
            testInventoryCount = $recordInventoryIdentities.Count
            testInventorySha256 = $perEventInventorySha256
            total = [long]$pesterTotalValue
            passed = [long]$pesterPassedValue
            skipped = [long]$pesterSkippedValue
            failed = if ($pesterFailedPresent) { [long]$pesterFailedValue } else { $null }
        }
        foreach ($identity in $recordInventoryIdentities) {
            [void]$pesterInventoryBindings.Add("$recordToolId`t$identity")
        }
        [void]$pesterOutputBindings.Add("$recordEventId`t$recordToolId`t$recordOutputSha256")
        $inventoryCount += $recordInventoryIdentities.Count
    }
    if ($recordEventBindings.Count -ne $stageFiveEvents.Count) {
        [void]$reasons.Add('repository-test-record-event-binding-invalid')
    }
    if ($pesterProjectionEvents.Count -eq 0) {
        [void]$reasons.Add('pester-evidence-missing-or-ambiguous')
    }
    if ($pesterProjectionEvents.Count -gt 0) {
        $pesterTotal = [long]$pesterTotalAggregate
        $pesterPassed = [long]$pesterPassedAggregate
        $pesterSkipped = [long]$pesterSkippedAggregate
        $pesterFailed = if ($pesterFailedFieldPresent) { [long]$pesterFailedAggregate } else { $null }
        $sortedPesterInventoryBindings = [string[]]$pesterInventoryBindings.ToArray()
        [Array]::Sort($sortedPesterInventoryBindings, [StringComparer]::Ordinal)
        $pesterInventorySha256 = Get-StandardValidationTextSha256 -Value ($sortedPesterInventoryBindings -join "`n")
        $pesterOutputSha256 = Get-StandardValidationTextSha256 -Value ($pesterOutputBindings.ToArray() -join "`n")
    }

    $checkedStages = @()
    $expectedStages = @('controlled-acquisition', 'integrity-verification', 'package-validation', 'skillspector-static', 'repository-tests')
    for ($index = 0; $index -lt $expectedStages.Count; $index++) {
        $stage = if ($index -lt $stages.Count) { $stages[$index] } else { $null }
        $checkedStages += [ordered]@{
            order = $index + 1
            id = $expectedStages[$index]
            status = if ($null -eq $stage) { 'missing' } else { [string](Get-StandardValidationProperty -Object $stage -Name 'status') }
        }
    }
    $resultStatus = if ($reasons.Count -eq 0) { 'passed' } else { 'failed' }
    return [ordered]@{
        schemaVersion = 1
        contract = 'standard-source-conformance-v1'
        status = $resultStatus
        scope = 'source-stages-1-5'
        sourceRevision = $sourceRevision
        candidateId = $candidateId
        contentSha256 = $contentSha256
        checkedStages = $checkedStages
        scannerCoverageComplete = $scannerCoverageComplete
        platformUnavailableEvidence = $platformUnavailableEvidence
        pester = [ordered]@{
            eventCount = @($pesterProjectionEvents).Count
            events = @($pesterProjectionEvents)
            outputSha256 = $pesterOutputSha256
            testInventoryCount = $inventoryCount
            testInventorySha256 = $pesterInventorySha256
            total = if (Test-StandardValidationIntegerRange -Value $pesterTotal -Minimum 0 -Maximum ([decimal][int]::MaxValue)) { [int64]$pesterTotal } else { $null }
            passed = if (Test-StandardValidationIntegerRange -Value $pesterPassed -Minimum 0 -Maximum ([decimal][int]::MaxValue)) { [int64]$pesterPassed } else { $null }
            skipped = if (Test-StandardValidationIntegerRange -Value $pesterSkipped -Minimum 0 -Maximum ([decimal][int]::MaxValue)) { [int64]$pesterSkipped } else { $null }
            failed = if (Test-StandardValidationIntegerRange -Value $pesterFailed -Minimum 0 -Maximum ([decimal][int]::MaxValue)) { [int64]$pesterFailed } else { $null }
        }
        canonicalValidation = [ordered]@{
            state = $canonicalState
            exitCode = if (Test-StandardValidationIntegerRange -Value $canonicalExitCode -Minimum ([decimal][int]::MinValue) -Maximum ([decimal][int]::MaxValue)) { [int]$canonicalExitCode } else { $null }
            stage6Status = $stageSixStatus
            releaseEligible = $canonicalReleaseEligible
        }
        releaseEligible = $false
        failureReasons = @($reasons.ToArray())
    }
}

function Get-StandardValidationPr12ReviewScannerReceipt {
    param([Parameter(Mandatory = $true)] $StaticCommand)

    $arguments = @($StaticCommand.arguments)
    $toolchainIndexes = @(for ($index = 0; $index -lt $arguments.Count; $index++) {
        if ([string]$arguments[$index] -ceq '-ToolchainPath') { $index }
    })
    $hashIndexes = @(for ($index = 0; $index -lt $arguments.Count; $index++) {
        if ([string]$arguments[$index] -ceq '-ToolchainSha256') { $index }
    })
    if ($toolchainIndexes.Count -ne 1 -or $hashIndexes.Count -ne 1 -or
        $toolchainIndexes[0] + 1 -ge $arguments.Count -or $hashIndexes[0] + 1 -ge $arguments.Count) {
        throw 'Review Static command did not bind one toolchain path and digest.'
    }
    $toolchainPath = [string]$arguments[$toolchainIndexes[0] + 1]
    $expectedToolchainSha256 = [string]$arguments[$hashIndexes[0] + 1]
    Assert-StandardValidationSha256 -Value $expectedToolchainSha256 -Context 'review toolchain'
    $snapshot = Get-StandardValidationJsonSnapshot -Path $toolchainPath -Context 'review toolchain'
    if ([string]$snapshot.sha256 -cne $expectedToolchainSha256) {
        throw 'Review toolchain changed after adapter resolution.'
    }
    $scannerPath = [string](Get-StandardValidationProperty -Object $snapshot.value -Name 'skillSpectorPath')
    $scannerSha256 = [string](Get-StandardValidationProperty -Object $snapshot.value -Name 'skillSpectorSha256')
    $receiptPath = [string](Get-StandardValidationProperty -Object $snapshot.value -Name 'skillSpectorReceiptPath')
    $receiptSha256 = [string](Get-StandardValidationProperty -Object $snapshot.value -Name 'skillSpectorReceiptSha256')
    Assert-StandardValidationSha256 -Value $scannerSha256 -Context 'review scanner executable'
    Assert-StandardValidationSha256 -Value $receiptSha256 -Context 'review scanner resolver receipt'
    if ((Get-StandardValidationFileSha256 -Path $scannerPath -Context 'review scanner executable') -cne $scannerSha256) {
        throw 'Review scanner executable changed after toolchain resolution.'
    }
    $receiptSnapshot = Get-StandardValidationJsonSnapshot -Path $receiptPath -Context 'review scanner resolver receipt'
    if ([string]$receiptSnapshot.sha256 -cne $receiptSha256) {
        throw 'Review scanner resolver receipt changed after toolchain resolution.'
    }
    $receipt = $receiptSnapshot.value
    $identity = [string](Get-StandardValidationProperty -Object $receipt -Name 'resolvedIdentity')
    if ([string](Get-StandardValidationProperty -Object $receipt -Name 'toolName') -cne 'skillspector' -or
        [string](Get-StandardValidationProperty -Object $receipt -Name 'source') -cne 'NVIDIA/SkillSpector' -or
        [string](Get-StandardValidationProperty -Object $receipt -Name 'resolvedVersion') -cne '2.12.0' -or
        [string](Get-StandardValidationProperty -Object $receipt -Name 'channel') -cne 'latest-stable' -or
        [bool](Get-StandardValidationProperty -Object $receipt -Name 'frozenForRun') -ne $true -or
        [bool](Get-StandardValidationProperty -Object $receipt -Name 'offlineResolutionVerified') -ne $true -or
        [string](Get-StandardValidationProperty -Object $receipt -Name 'executablePath') -cne $scannerPath -or
        [string](Get-StandardValidationProperty -Object $receipt -Name 'executableSha256') -cne $scannerSha256 -or
        $identity -cnotmatch '^github:NVIDIA/SkillSpector@v2\.12\.0#commit=c7958a3268d9498644b22edb75d0f051bbc8cbfc#asset=sha256:62973f6254d30c871480246869f88a01e17dff6f12e9d43010962eb0d7e305f4#' -or
        -not $identity.Contains("#executableSha256=$scannerSha256#")) {
        throw 'Review scanner receipt does not bind the official release and current executable.'
    }
    return [pscustomobject][ordered]@{
        source = [string]$receipt.source
        version = [string]$receipt.resolvedVersion
        executableSha256 = $scannerSha256
        resolvedIdentity = $identity
    }
}

function Test-StandardValidationPr12IncompleteStaticEvent {
    param([Parameter(Mandatory = $true)] $Stage)
    try {
        $events = @($Stage.events)
        if ($events.Count -ne 1) { return $false }
        $eventRecord = $events[0]
        if ([string]$eventRecord.stageId -cne 'skillspector-static' -or
            [string]$eventRecord.toolId -cne 'staticAnalyzer' -or
            [string]$eventRecord.status -cne 'failed' -or [int]$eventRecord.exitCode -ne 1 -or
            -not [bool]$eventRecord.cleanedUp) { return $false }
        $raw = Get-StandardValidationJson -Path ([string]$eventRecord.outputPath) -Context 'review Static raw event'
        $process = Get-StandardValidationProperty -Object $raw -Name 'process'
        return [string](Get-StandardValidationProperty -Object $raw -Name 'eventId') -ceq [string]$eventRecord.eventId -and
            [string](Get-StandardValidationProperty -Object $raw -Name 'candidateId') -ceq [string]$eventRecord.candidateId -and
            [string](Get-StandardValidationProperty -Object $process -Name 'status') -ceq 'failed' -and
            [bool](Get-StandardValidationProperty -Object $process -Name 'cleanedUp') -and
            ([string](Get-StandardValidationProperty -Object $process -Name 'stderr')).Trim() -ceq
                "SkillSpector did not prove complete static analysis for 'manage-task-handoff'."
    }
    catch { return $false }
}

function New-StandardValidationProposedSourceMergeExceptionDecision {
    param(
        [Parameter(Mandatory = $true)] $Report,
        [Parameter(Mandatory = $true)] $Policy,
        [Parameter(Mandatory = $true)][string] $CandidateRoot,
        [Parameter(Mandatory = $true)][string] $ExpectedSourceRevision,
        [Parameter(Mandatory = $true)][int] $PullRequestNumber,
        [Parameter(Mandatory = $true)][string] $ScannerReportPath,
        [Parameter(Mandatory = $true)][string] $ExpectedScannerReportSha256,
        [Parameter(Mandatory = $true)][string[]] $OtherScannerReportPaths,
        [Parameter(Mandatory = $true)] $ScannerReceipt,
        [Parameter(Mandatory = $true)] $SupplementalEvidence,
        [switch] $DevelopmentHarness,
        [switch] $ObservedSupervisorExecution,
        [switch] $TestOnlyFixtureScope
    )

    # This draft only establishes technical eligibility for a later human policy review.
    # It is deliberately not called by the canonical runner or any required-status route.
    $reasons = New-Object 'System.Collections.Generic.List[string]'
    if (-not $TestOnlyFixtureScope -and -not ($DevelopmentHarness -and $ObservedSupervisorExecution)) {
        [void]$reasons.Add('exception-supplemental-execution-not-supervised')
    }
    $candidate = Get-StandardValidationProperty -Object $Report -Name 'candidate'
    $sourceRevision = [string](Get-StandardValidationProperty -Object $candidate -Name 'sourceRevision')
    $candidateId = [string](Get-StandardValidationProperty -Object $candidate -Name 'candidateId')
    $contentSha256 = [string](Get-StandardValidationProperty -Object $candidate -Name 'contentSha256')
    $sourceRepository = [string](Get-StandardValidationProperty -Object $candidate -Name 'sourceRepository')
    $activeSkills = Get-StandardValidationProperty -Object $candidate -Name 'activeSkills'
    $scopeRepository = 'https://github.com/SyuanTsai/Skill-General.git'
    $scopeSkillId = 'manage-task-handoff'
    $scopeModulePath = 'skills/manage-task-handoff/scripts/GitRefHandoffAdapter.psm1'
    $scopeModuleSha256 = '423c9cf6f8f9fc386bdcd5581c3c52e226f2b44663c5cd6fa3ea4220cafab4d7'
    $scopeModuleSha256Lf = '0aa936024e2c3fe7e169390e87e7edc0df88b2a13036ecdc20512c8095ba7c22'
    $scopeScannerSha256 = 'e2ae868cf1eb1b4e8ee5834867a194575eebfa956f538a7a232b6ea2e3aa36fc'
    $scopeSourceRevision = '66c466540480306c7f5346338d70d036bddb4930'
    $scopeContentSha256 = '2bf26172a0b114a50464fea49f1f21a899715d0bc588f3e4e0d68a2e6f8e1b35'
    $scopeContentSha256Lf = 'd84e46d1476b8735093d4d8bf5efdeef2066a44ccf743348db4e22adefa5f644'
    $scopeScannerReportSourceRevision = '1adba1e5fb5885d963e1e829f7044d814665ba73'
    $scopeScannerReportSha256 = 'cedae2e75f2b5c68970988d8ba191301f6bbbb39a2c8f4fb49a628e8bb8bfed8'
    $scopeScannerReportSha256Lf = 'b4662e1d989a5b4fc62019987c6d86264076e09754517c9cd8f10b8601191ed3'
    $scopeActiveSkills = @('investigate-datadog-logs', 'manage-notion-ai-memory', 'manage-task-handoff',
        'plan-production-change', 'review-agent-skills', 'verify-data-access-performance')
    $scopeOtherReports = @(
        [pscustomobject]@{ skillId = 'investigate-datadog-logs'; componentCount = 2; sha256 = '70e94442f9a9465da47719458b3e33a091aa6236aed3d02f0b5146b48f0ba8a3'; sha256Lf = '517dcceaea3afcdd47db6f4aa412ffde13257822727b477b61b6cdb929f07aba' },
        [pscustomobject]@{ skillId = 'manage-notion-ai-memory'; componentCount = 4; sha256 = '32aa16a5deff1ec1e023c28bcc1acc92163553044cf29f9b00964c7f8fc9a05e'; sha256Lf = 'bcece762c5398660f5a236562a63c427af83f2a50c5246696f6a906c51dc75e0' },
        [pscustomobject]@{ skillId = 'plan-production-change'; componentCount = 2; sha256 = '194c3f842797ce28b637e69fd1e05dcb3bc9dbdd9b4042fe56153bd954b19df9'; sha256Lf = '8a1e9c86ff5bdb935622c5d89ead18999865724b3739f3879ad5570d6c1c993d' },
        [pscustomobject]@{ skillId = 'review-agent-skills'; componentCount = 4; sha256 = 'b3b5e8210cbe0f8e09de104b597f6ffeefb403cda396542f4a3b52afd6b58c2f'; sha256Lf = '1d96022a060b427d46257bed11c5555d72350e0be51117209ce9609b57b7311e' },
        [pscustomobject]@{ skillId = 'verify-data-access-performance'; componentCount = 2; sha256 = '3a494d00a496c49d89c9d41e0593a21cbc6128be5da5a2924a61ebf5a095caed'; sha256Lf = 'e2bb948d6fd2cfacef03c973c0144b50bec67595a26ee953f93416ddf073f5ac' }
    )

    if ($TestOnlyFixtureScope -and -not $DevelopmentHarness) { [void]$reasons.Add('test-fixture-without-development-harness') }
    if ([string](Get-StandardValidationProperty -Object $Policy -Name 'status') -cne 'proposed' -or
        [string](Get-StandardValidationProperty -Object $Policy -Name 'sourceRepository') -cne $scopeRepository -or
        -not (Test-StandardValidationIntegerRange -Value (Get-StandardValidationProperty -Object $Policy -Name 'pullRequest') -Minimum 12 -Maximum 12) -or
        [string](Get-StandardValidationProperty -Object $Policy -Name 'skillId') -cne $scopeSkillId -or
        [string](Get-StandardValidationProperty -Object $Policy -Name 'modulePath') -cne $scopeModulePath -or
        -not (Test-StandardValidationIntegerRange -Value (Get-StandardValidationProperty -Object $Policy -Name 'expectedInventoryCount') -Minimum 11 -Maximum 11)) {
        [void]$reasons.Add('exception-scope-invalid')
    }
    $expectedModuleSha256 = [string](Get-StandardValidationProperty -Object $Policy -Name 'moduleSha256')
    $expectedModuleSha256Lf = [string](Get-StandardValidationProperty -Object $Policy -Name 'moduleSha256Lf')
    $expectedScannerSha256 = [string](Get-StandardValidationProperty -Object $Policy -Name 'scannerExecutableSha256')
    $policySourceRevision = [string](Get-StandardValidationProperty -Object $Policy -Name 'sourceRevision')
    $policyScannerReportSourceRevision = [string](Get-StandardValidationProperty -Object $Policy -Name 'scannerReportSourceRevision')
    $policyContentSha256 = [string](Get-StandardValidationProperty -Object $Policy -Name 'contentSha256')
    $policyContentSha256Lf = [string](Get-StandardValidationProperty -Object $Policy -Name 'contentSha256Lf')
    $policyScannerReportSha256 = [string](Get-StandardValidationProperty -Object $Policy -Name 'scannerReportSha256')
    $policyScannerReportSha256Lf = [string](Get-StandardValidationProperty -Object $Policy -Name 'scannerReportSha256Lf')
    if ($expectedModuleSha256 -cnotmatch '^[0-9a-f]{64}$' -or $expectedScannerSha256 -cnotmatch '^[0-9a-f]{64}$' -or
        $policySourceRevision -cnotmatch '^[0-9a-f]{40}$' -or $policyContentSha256 -cnotmatch '^[0-9a-f]{64}$' -or
        $policyScannerReportSha256 -cnotmatch '^[0-9a-f]{64}$' -or
        (-not $TestOnlyFixtureScope -and ($expectedModuleSha256 -cne $scopeModuleSha256 -or $expectedModuleSha256Lf -cne $scopeModuleSha256Lf -or
            $expectedScannerSha256 -cne $scopeScannerSha256 -or $policySourceRevision -cne $scopeSourceRevision -or
            $policyScannerReportSourceRevision -cne $scopeScannerReportSourceRevision -or
            $policyContentSha256 -cne $scopeContentSha256 -or $policyContentSha256Lf -cne $scopeContentSha256Lf -or
            $policyScannerReportSha256 -cne $scopeScannerReportSha256 -or
            $policyScannerReportSha256Lf -cne $scopeScannerReportSha256Lf))) {
        [void]$reasons.Add('exception-fixed-digest-invalid')
    }
    if ($sourceRepository -cne $scopeRepository -or $PullRequestNumber -ne 12 -or
        $sourceRevision -cnotmatch '^[0-9a-f]{40}$' -or $sourceRevision -cne $ExpectedSourceRevision -or $sourceRevision -cne $policySourceRevision -or
        $candidateId -cnotmatch '^[0-9a-f]{64}$' -or $contentSha256 -cnotmatch '^[0-9a-f]{64}$' -or
        ($TestOnlyFixtureScope -and $contentSha256 -cne $policyContentSha256) -or
        (-not $TestOnlyFixtureScope -and $contentSha256 -cnotin @($policyContentSha256, $policyContentSha256Lf)) -or
        (@($activeSkills) -join "`n") -cne ($scopeActiveSkills -join "`n") -or
        ((Get-StandardValidationProperty -Object $Policy -Name 'activeSkills') -join "`n") -cne ($scopeActiveSkills -join "`n")) {
        [void]$reasons.Add('exception-candidate-identity-invalid')
    }
    $stages = Get-StandardValidationProperty -Object $Report -Name 'stages'
    $sourceConformance = Get-StandardValidationProperty -Object $Report -Name 'sourceConformance'
    if ([string](Get-StandardValidationProperty -Object $Report -Name 'state') -cne 'FAILED' -or
        -not (Test-StandardValidationIntegerRange -Value (Get-StandardValidationProperty -Object $Report -Name 'exitCode') -Minimum 20 -Maximum 20) -or
        (Get-StandardValidationProperty -Object $Report -Name 'releaseEligible') -isnot [bool] -or
        [bool](Get-StandardValidationProperty -Object $Report -Name 'releaseEligible') -or
        [string](Get-StandardValidationProperty -Object $sourceConformance -Name 'status') -cne 'failed' -or
        [bool](Get-StandardValidationProperty -Object $sourceConformance -Name 'releaseEligible') -or
        $stages.Count -ne 10) {
        [void]$reasons.Add('exception-canonical-state-invalid')
    }
    else {
        $stageIds = @('controlled-acquisition', 'integrity-verification', 'package-validation', 'skillspector-static',
            'repository-tests', 'conditional-semantic-scan', 'ai-review', 'human-approval',
            'publish-or-install', 'post-install-verification')
        for ($index = 0; $index -lt 10; $index++) {
            $expectedStatus = if ($index -lt 3) { 'passed' } elseif ($index -eq 3) { 'failed' } else { 'not-run' }
            if ([string](Get-StandardValidationProperty -Object $stages[$index] -Name 'id') -cne $stageIds[$index] -or
                [string](Get-StandardValidationProperty -Object $stages[$index] -Name 'status') -cne $expectedStatus -or
                -not (Test-StandardValidationIntegerRange -Value (Get-StandardValidationProperty -Object $stages[$index] -Name 'order') -Minimum ($index + 1) -Maximum ($index + 1))) {
                [void]$reasons.Add('exception-canonical-stage-invalid')
            }
        }
    }

    $scannerReportSha256 = $null
    $otherScannerReportSha256 = @()
    $scanner = $null
    $skillRoot = Join-Path $CandidateRoot 'skills/manage-task-handoff'
    try {
        $inventory = Get-StandardValidationInventory -Root $CandidateRoot -Context 'proposed source merge exception candidate'
        if ((Get-StandardValidationInventorySha256 -Inventory $inventory) -cne $contentSha256) {
            [void]$reasons.Add('exception-candidate-content-drift')
        }
        $moduleFull = Join-Path $CandidateRoot $scopeModulePath
        $moduleSha256ForCandidate = if (-not $TestOnlyFixtureScope -and $contentSha256 -ceq $policyContentSha256Lf) {
            $expectedModuleSha256Lf
        } else { $expectedModuleSha256 }
        if ((Get-StandardValidationFileSha256 -Path $moduleFull -Context 'proposed source merge exception module') -cne $moduleSha256ForCandidate) {
            [void]$reasons.Add('exception-module-digest-mismatch')
        }
        $skillInventory = Get-StandardValidationInventory -Root $skillRoot -Context 'proposed source merge exception Skill'
        if ($skillInventory.Count -ne 11) { [void]$reasons.Add('exception-skill-inventory-invalid') }
        if ($ExpectedScannerReportSha256 -cnotmatch '^[0-9a-f]{64}$') {
            [void]$reasons.Add('exception-scanner-report-digest-invalid')
        }
        $scannerSnapshot = Get-StandardValidationJsonSnapshot -Path $ScannerReportPath -Context 'proposed source merge exception scanner report'
        $scannerReportSha256 = [string]$scannerSnapshot.sha256
        $allowedScannerReportSha256 = if ($TestOnlyFixtureScope) { @($ExpectedScannerReportSha256) }
            else { @($policyScannerReportSha256, $policyScannerReportSha256Lf) }
        if ($ExpectedScannerReportSha256 -cne $policyScannerReportSha256 -or
            $scannerReportSha256 -cnotin $allowedScannerReportSha256) {
            [void]$reasons.Add('exception-scanner-report-drift')
        }
        $scanner = $scannerSnapshot.value
        $scannerSkill = Get-StandardValidationProperty -Object $scanner -Name 'skill'
        $scannerSource = [string](Get-StandardValidationProperty -Object $scannerSkill -Name 'source')
        $scannerSourceMatches = if ($TestOnlyFixtureScope) {
            (Test-StandardValidationPathWithin -Path $scannerSource -Root $skillRoot -IncludeRoot) -and
            (Test-StandardValidationPathWithin -Path $skillRoot -Root $scannerSource -IncludeRoot)
        }
        else {
            # The fixed, digest-pinned report was produced from the exact PR12
            # archive on Windows. Its absolute scan path is historical evidence,
            # not the current runner's platform-specific candidate location.
            $scannerSource.Replace('\', '/').EndsWith('/pr12-1ad-archive-candidate/candidate/skills/manage-task-handoff', [StringComparison]::Ordinal)
        }
        if ([string](Get-StandardValidationProperty -Object $scannerSkill -Name 'name') -cne $scopeSkillId -or
            -not $scannerSourceMatches) {
            [void]$reasons.Add('exception-scanner-skill-identity-invalid')
        }
        $components = Get-StandardValidationProperty -Object $scanner -Name 'components'
        $componentPaths = @($components | ForEach-Object { [string](Get-StandardValidationProperty -Object $_ -Name 'path') } | Sort-Object)
        $inventoryPaths = @($skillInventory | ForEach-Object { [string]$_.path } | Sort-Object)
        if ($components.Count -ne 11 -or ($componentPaths -join "`n") -cne ($inventoryPaths -join "`n")) {
            [void]$reasons.Add('exception-scanner-component-inventory-invalid')
        }
    }
    catch { [void]$reasons.Add('exception-candidate-or-scanner-report-unavailable') }

    $otherPolicyReports = Get-StandardValidationProperty -Object $Policy -Name 'otherSkillReports'
    if (@($otherPolicyReports).Count -ne 5 -or @($OtherScannerReportPaths).Count -ne 5) {
        [void]$reasons.Add('exception-other-skill-report-count-invalid')
    }
    else {
        for ($index = 0; $index -lt 5; $index++) {
            $expectedOther = $scopeOtherReports[$index]
            $otherPolicy = $otherPolicyReports[$index]
            $expectedDigest = [string](Get-StandardValidationProperty -Object $otherPolicy -Name 'sha256')
            $expectedDigestLf = [string](Get-StandardValidationProperty -Object $otherPolicy -Name 'sha256Lf')
            $expectedCount = Get-StandardValidationProperty -Object $otherPolicy -Name 'componentCount'
            $expectedSkillId = [string](Get-StandardValidationProperty -Object $otherPolicy -Name 'skillId')
            if ($TestOnlyFixtureScope) {
                if ($expectedSkillId -cne $expectedOther.skillId -or $expectedDigest -cnotmatch '^[0-9a-f]{64}$' -or
                    -not (Test-StandardValidationIntegerRange -Value $expectedCount -Minimum 1 -Maximum 100)) {
                    [void]$reasons.Add('exception-other-skill-policy-invalid')
                    continue
                }
            }
            elseif ($expectedSkillId -cne $expectedOther.skillId -or $expectedDigest -cne $expectedOther.sha256 -or
                $expectedDigestLf -cne $expectedOther.sha256Lf -or
                -not (Test-StandardValidationIntegerRange -Value $expectedCount -Minimum $expectedOther.componentCount -Maximum $expectedOther.componentCount)) {
                [void]$reasons.Add('exception-other-skill-policy-invalid')
                continue
            }
            try {
                $otherRoot = Join-Path $CandidateRoot "skills/$expectedSkillId"
                $otherInventory = Get-StandardValidationInventory -Root $otherRoot -Context "proposed source merge exception $expectedSkillId"
                $otherSnapshot = Get-StandardValidationJsonSnapshot -Path $OtherScannerReportPaths[$index] -Context "proposed source merge exception $expectedSkillId report"
                $otherScannerReportSha256 += [string]$otherSnapshot.sha256
                $otherReport = $otherSnapshot.value
                $otherSkill = Get-StandardValidationProperty -Object $otherReport -Name 'skill'
                $otherCompleteness = Get-StandardValidationProperty -Object $otherReport -Name 'analysis_completeness'
                $otherComponents = Get-StandardValidationProperty -Object $otherReport -Name 'components'
                $otherExceptions = Get-StandardValidationProperty -Object $otherCompleteness -Name 'ledger_exceptions'
                $otherExclusions = Get-StandardValidationProperty -Object $otherCompleteness -Name 'scope_exclusions'
                $otherLimitations = Get-StandardValidationProperty -Object $otherCompleteness -Name 'limitations'
                $otherIssues = Get-StandardValidationProperty -Object $otherReport -Name 'issues'
                $otherPaths = @($otherComponents | ForEach-Object { [string](Get-StandardValidationProperty -Object $_ -Name 'path') } | Sort-Object)
                $otherInventoryPaths = @($otherInventory | ForEach-Object { [string]$_.path } | Sort-Object)
                $otherSource = [string](Get-StandardValidationProperty -Object $otherSkill -Name 'source')
                $otherSourceMatches = if ($TestOnlyFixtureScope) {
                    (Test-StandardValidationPathWithin -Path $otherSource -Root $otherRoot -IncludeRoot) -and
                    (Test-StandardValidationPathWithin -Path $otherRoot -Root $otherSource -IncludeRoot)
                }
                else {
                    $otherSource.Replace('\', '/').EndsWith("/pr12-1ad-archive-candidate/candidate/skills/$expectedSkillId", [StringComparison]::Ordinal)
                }
                $allowedOtherDigest = if ($TestOnlyFixtureScope) { @($expectedDigest) }
                    else { @($expectedDigest, $expectedDigestLf) }
                if ([string]$otherSnapshot.sha256 -cnotin $allowedOtherDigest -or
                    [string](Get-StandardValidationProperty -Object $otherSkill -Name 'name') -cne $expectedSkillId -or
                    -not $otherSourceMatches -or
                    $otherInventory.Count -ne [int]$expectedCount -or $otherComponents.Count -ne [int]$expectedCount -or
                    ($otherPaths -join "`n") -cne ($otherInventoryPaths -join "`n") -or
                    [string](Get-StandardValidationProperty -Object $otherCompleteness -Name 'status') -cne 'complete' -or
                    -not [bool](Get-StandardValidationProperty -Object $otherCompleteness -Name 'is_complete') -or
                    -not [bool](Get-StandardValidationProperty -Object $otherReport -Name 'execution_successful') -or
                    -not (Test-StandardValidationIntegerRange -Value (Get-StandardValidationProperty -Object $otherCompleteness -Name 'total_components') -Minimum $expectedCount -Maximum $expectedCount) -or
                    -not (Test-StandardValidationIntegerRange -Value (Get-StandardValidationProperty -Object $otherCompleteness -Name 'scanned_components') -Minimum $expectedCount -Maximum $expectedCount) -or
                    [double](Get-StandardValidationProperty -Object $otherCompleteness -Name 'coverage_percent') -ne 100 -or
                    @($otherExceptions).Count -ne 0 -or @($otherExclusions).Count -ne 0 -or
                    @($otherLimitations).Count -ne 0 -or @($otherIssues).Count -ne 0) {
                    [void]$reasons.Add("exception-other-skill-report-invalid:$expectedSkillId")
                }
            }
            catch { [void]$reasons.Add("exception-other-skill-report-unavailable:$expectedSkillId") }
        }
    }

    if ([string](Get-StandardValidationProperty -Object $Policy -Name 'scannerSource') -cne 'NVIDIA/SkillSpector' -or
        [string](Get-StandardValidationProperty -Object $Policy -Name 'scannerVersion') -cne '2.12.0' -or
        [string](Get-StandardValidationProperty -Object $ScannerReceipt -Name 'source') -cne 'NVIDIA/SkillSpector' -or
        [string](Get-StandardValidationProperty -Object $ScannerReceipt -Name 'version') -cne '2.12.0' -or
        ($TestOnlyFixtureScope -and [string](Get-StandardValidationProperty -Object $ScannerReceipt -Name 'executableSha256') -cne $expectedScannerSha256) -or
        (-not $TestOnlyFixtureScope -and (
            [string](Get-StandardValidationProperty -Object $Policy -Name 'scannerReleaseCommit') -cne 'c7958a3268d9498644b22edb75d0f051bbc8cbfc' -or
            [string](Get-StandardValidationProperty -Object $Policy -Name 'scannerReleaseAssetSha256') -cne '62973f6254d30c871480246869f88a01e17dff6f12e9d43010962eb0d7e305f4' -or
            [string](Get-StandardValidationProperty -Object $ScannerReceipt -Name 'resolvedIdentity') -cnotmatch '^github:NVIDIA/SkillSpector@v2\.12\.0#commit=c7958a3268d9498644b22edb75d0f051bbc8cbfc#asset=sha256:62973f6254d30c871480246869f88a01e17dff6f12e9d43010962eb0d7e305f4#' -or
            [string](Get-StandardValidationProperty -Object $ScannerReceipt -Name 'executableSha256') -cnotmatch '^[0-9a-f]{64}$'))) {
        [void]$reasons.Add('exception-scanner-provenance-invalid')
    }
    if ($null -ne $scanner) {
        $completeness = Get-StandardValidationProperty -Object $scanner -Name 'analysis_completeness'
        $exceptions = Get-StandardValidationProperty -Object $completeness -Name 'ledger_exceptions'
        $limitations = Get-StandardValidationProperty -Object $completeness -Name 'limitations'
        $analyzers = Get-StandardValidationProperty -Object $completeness -Name 'analyzer_statuses'
        $scopeExclusions = Get-StandardValidationProperty -Object $completeness -Name 'scope_exclusions'
        $issues = Get-StandardValidationProperty -Object $scanner -Name 'issues'
        $degraded = @($analyzers | Where-Object { [string](Get-StandardValidationProperty -Object $_ -Name 'status') -ceq 'degraded' })
        $otherBad = @($analyzers | Where-Object { [string](Get-StandardValidationProperty -Object $_ -Name 'status') -cnotin @('completed','not_applicable','disabled','degraded') })
        $toolMisuse = if ($degraded.Count -eq 1) { $degraded[0] } else { $null }
        if ((Get-StandardValidationProperty -Object $scanner -Name 'execution_successful') -isnot [bool] -or
            -not [bool](Get-StandardValidationProperty -Object $scanner -Name 'execution_successful') -or
            [string](Get-StandardValidationProperty -Object $completeness -Name 'status') -cne 'partial' -or
            [bool](Get-StandardValidationProperty -Object $completeness -Name 'is_complete') -or
            -not (Test-StandardValidationIntegerRange -Value (Get-StandardValidationProperty -Object $completeness -Name 'total_components') -Minimum 11 -Maximum 11) -or
            -not (Test-StandardValidationIntegerRange -Value (Get-StandardValidationProperty -Object $completeness -Name 'scanned_components') -Minimum 10 -Maximum 10) -or
            [double](Get-StandardValidationProperty -Object $completeness -Name 'coverage_percent') -ne 90.9 -or
            @($scopeExclusions).Count -ne 0 -or
            @($issues).Count -ne 0 -or
            $exceptions.Count -ne 1 -or $limitations.Count -ne 1 -or
            [string]$limitations[0] -cne 'Analyzer static_patterns_tool_misuse status: degraded.' -or
            $degraded.Count -ne 1 -or $otherBad.Count -ne 0) {
            [void]$reasons.Add('exception-scanner-coverage-invalid')
        }
        if ($exceptions.Count -eq 1) {
            $exception = $exceptions[0]
            if ([string](Get-StandardValidationProperty -Object $exception -Name 'path') -cne 'scripts/GitRefHandoffAdapter.psm1' -or
                [string](Get-StandardValidationProperty -Object $exception -Name 'reason_code') -cne 'static_parse_limit' -or
                ((Get-StandardValidationProperty -Object $exception -Name 'analyzers') -join ',') -cne 'static_patterns_tool_misuse') {
                [void]$reasons.Add('exception-parser-limitation-invalid')
            }
        }
        if ($null -eq $toolMisuse -or
            [string](Get-StandardValidationProperty -Object $toolMisuse -Name 'analyzer_id') -cne 'static_patterns_tool_misuse' -or
            -not (Test-StandardValidationIntegerRange -Value (Get-StandardValidationProperty -Object $toolMisuse -Name 'planned_work') -Minimum 11 -Maximum 11) -or
            -not (Test-StandardValidationIntegerRange -Value (Get-StandardValidationProperty -Object $toolMisuse -Name 'completed') -Minimum 10 -Maximum 10) -or
            -not (Test-StandardValidationIntegerRange -Value (Get-StandardValidationProperty -Object $toolMisuse -Name 'partial') -Minimum 1 -Maximum 1)) {
            [void]$reasons.Add('exception-degraded-analyzer-invalid')
        }
    }

    $dispatches = @($SupplementalEvidence)
    if ($dispatches.Count -ne 2) { [void]$reasons.Add('exception-supplemental-dispatch-count-invalid') }
    foreach ($expected in @(
            [pscustomobject]@{ id = 'repository-test-general'; kind = 'general'; role = 'domain' },
            [pscustomobject]@{ id = 'repository-test-pester'; kind = 'pester'; role = 'pester' }
        )) {
        $matching = @($dispatches | Where-Object { [string](Get-StandardValidationProperty -Object (Get-StandardValidationProperty -Object $_ -Name 'event') -Name 'toolId') -ceq $expected.id })
        if ($matching.Count -ne 1) { [void]$reasons.Add('exception-supplemental-dispatch-identity-invalid'); continue }
        $dispatch = $matching[0]
        $eventRecord = Get-StandardValidationProperty -Object $dispatch -Name 'event'
        $record = Get-StandardValidationProperty -Object $dispatch -Name 'record'
        if ([string](Get-StandardValidationProperty -Object $dispatch -Name 'kind') -cne $expected.kind -or
            [string](Get-StandardValidationProperty -Object $record -Name 'toolRole') -cne $expected.role -or
            [string](Get-StandardValidationProperty -Object $eventRecord -Name 'stageId') -cne 'supplemental-repository-tests' -or
            [string](Get-StandardValidationProperty -Object $eventRecord -Name 'status') -cne 'passed' -or
            -not (Test-StandardValidationIntegerRange -Value (Get-StandardValidationProperty -Object $eventRecord -Name 'exitCode') -Minimum 0 -Maximum 0) -or
            [string](Get-StandardValidationProperty -Object $eventRecord -Name 'candidateId') -cne $candidateId -or
            [string](Get-StandardValidationProperty -Object $record -Name 'candidateId') -cne $candidateId -or
            [string](Get-StandardValidationProperty -Object $record -Name 'eventId') -cne [string](Get-StandardValidationProperty -Object $eventRecord -Name 'eventId') -or
            [string](Get-StandardValidationProperty -Object $record -Name 'outputSha256') -cne [string](Get-StandardValidationProperty -Object $eventRecord -Name 'outputSha256') -or
            -not (Test-StandardValidationSourceEventOutputBinding -SourceEvent $eventRecord -Report $Report)) {
            [void]$reasons.Add('exception-supplemental-event-binding-invalid')
            continue
        }
        try {
            $rawEvent = Get-StandardValidationJson -Path ([string](Get-StandardValidationProperty -Object $eventRecord -Name 'outputPath')) -Context 'supplemental test raw output'
            $rawProcess = Get-StandardValidationProperty -Object $rawEvent -Name 'process'
            $rawEnvelope = ([string](Get-StandardValidationProperty -Object $rawProcess -Name 'stdout')) | ConvertFrom-Json -ErrorAction Stop
            $rawInventory = Get-StandardValidationSourceTestInventoryIdentities -Inventory (Get-StandardValidationProperty -Object $rawEnvelope -Name 'testInventory') -Context 'supplemental raw inventory'
            $typedInventory = Get-StandardValidationSourceTestInventoryIdentities -Inventory (Get-StandardValidationProperty -Object $record -Name 'testInventory') -Context 'supplemental typed inventory'
            if ($rawInventory.Count -eq 0 -or ($rawInventory -join "`n") -cne ($typedInventory -join "`n") -or
                [string](Get-StandardValidationProperty -Object $rawEnvelope -Name 'candidateIdentity') -cne $candidateId) {
                [void]$reasons.Add('exception-supplemental-inventory-invalid')
            }
            $typedResult = Get-StandardValidationProperty -Object $record -Name 'testResult'
            $rawResult = Get-StandardValidationProperty -Object $rawEnvelope -Name 'testResult'
            $typedDomain = Get-StandardValidationProperty -Object $record -Name 'domainAdapterResult'
            $rawDomain = Get-StandardValidationProperty -Object $rawEnvelope -Name 'domainAdapterResult'
            foreach ($item in @($typedResult, $rawResult, $typedDomain, $rawDomain)) {
                if ([string](Get-StandardValidationProperty -Object $item -Name 'status') -cne 'passed' -or
                    [string](Get-StandardValidationProperty -Object $item -Name 'decision') -cne 'PASS') {
                    [void]$reasons.Add('exception-supplemental-result-invalid')
                }
            }
            foreach ($countName in @('total','passed','skipped','failed')) {
                $rawHas = Test-StandardValidationHasProperty -Object $rawResult -Name $countName
                $typedHas = Test-StandardValidationHasProperty -Object $typedResult -Name $countName
                if ($rawHas -ne $typedHas -or ($rawHas -and (Get-StandardValidationProperty -Object $rawResult -Name $countName) -cne (Get-StandardValidationProperty -Object $typedResult -Name $countName))) {
                    [void]$reasons.Add('exception-supplemental-raw-count-mismatch')
                }
            }
            if ($expected.kind -ceq 'general') {
                if (@(@('total','passed','skipped','failed') | Where-Object { Test-StandardValidationHasProperty -Object $typedResult -Name $_ }).Count -ne 0) {
                    [void]$reasons.Add('exception-general-counts-invalid')
                }
            }
            else {
                $total = Get-StandardValidationProperty -Object $typedResult -Name 'total'
                $passed = Get-StandardValidationProperty -Object $typedResult -Name 'passed'
                $skipped = Get-StandardValidationProperty -Object $typedResult -Name 'skipped'
                $failed = Get-StandardValidationProperty -Object $typedResult -Name 'failed'
                if (-not (Test-StandardValidationIntegerRange -Value $total -Minimum 1 -Maximum ([decimal][int]::MaxValue)) -or
                    -not (Test-StandardValidationIntegerRange -Value $passed -Minimum 1 -Maximum ([decimal][int]::MaxValue)) -or
                    -not (Test-StandardValidationIntegerRange -Value $skipped -Minimum 0 -Maximum ([decimal][int]::MaxValue)) -or
                    -not (Test-StandardValidationIntegerRange -Value $failed -Minimum 0 -Maximum 0) -or
                    [decimal]$passed + [decimal]$skipped -ne [decimal]$total) {
                    [void]$reasons.Add('exception-pester-counts-invalid')
                }
            }
        }
        catch { [void]$reasons.Add('exception-supplemental-raw-output-invalid') }
    }
    return [ordered]@{
        schemaVersion = 1
        contract = 'proposed-source-merge-exception-v1'
        status = if ($reasons.Count -eq 0) { 'eligible-for-policy-review' } else { 'rejected' }
        sourceRepository = $sourceRepository
        sourceRevision = $sourceRevision
        candidateId = $candidateId
        contentSha256 = $contentSha256
        scannerReportSha256 = $scannerReportSha256
        otherScannerReportSha256 = @($otherScannerReportSha256)
        canonicalState = [string](Get-StandardValidationProperty -Object $Report -Name 'state')
        canonicalExitCode = Get-StandardValidationProperty -Object $Report -Name 'exitCode'
        sourceConformanceStatus = [string](Get-StandardValidationProperty -Object $sourceConformance -Name 'status')
        supplementalStage = 'supplemental-repository-tests'
        releaseEligible = $false
        testFixtureOnly = [bool]$TestOnlyFixtureScope
        failureReasons = @($reasons.ToArray())
    }
}

# The adoption record is authoritative only when read from the verified central
# bundle by a separately reviewed protected source-check publisher.  This helper
# validates its merge-only scope; it does not publish a required check.
function New-StandardValidationProtectedAdoptionBinding {
    param(
        [Parameter(Mandatory = $true)] $AuthorityRecord,
        [Parameter(Mandatory = $true)] $TechnicalDecision,
        [Parameter(Mandatory = $true)][string] $EventSourceRevision,
        [switch] $TestOnlyFixtureScope
    )

    $reasons = New-Object 'System.Collections.Generic.List[string]'
    $expectedSourceRevision = if ($TestOnlyFixtureScope) {
        [string](Get-StandardValidationProperty -Object $AuthorityRecord -Name 'sourceRevision')
    }
    else { '66c466540480306c7f5346338d70d036bddb4930' }
    $humanReview = Get-StandardValidationProperty -Object $AuthorityRecord -Name 'humanReview'
    if ([string](Get-StandardValidationProperty -Object $AuthorityRecord -Name 'contract') -cne 'protected-source-merge-adoption-v1' -or
        [string](Get-StandardValidationProperty -Object $AuthorityRecord -Name 'status') -cne 'adopted' -or
        [string](Get-StandardValidationProperty -Object $AuthorityRecord -Name 'scope') -cne 'source-merge-only' -or
        [string](Get-StandardValidationProperty -Object $AuthorityRecord -Name 'sourceRepository') -cne 'https://github.com/SyuanTsai/Skill-General.git' -or
        [int](Get-StandardValidationProperty -Object $AuthorityRecord -Name 'pullRequest') -ne 12 -or
        [string](Get-StandardValidationProperty -Object $AuthorityRecord -Name 'sourceRevision') -cne $expectedSourceRevision -or
        $EventSourceRevision -cne $expectedSourceRevision -or
        [string](Get-StandardValidationProperty -Object $humanReview -Name 'decision') -cne 'accepted-limited-risk' -or
        [string](Get-StandardValidationProperty -Object $humanReview -Name 'sourceRevision') -cne $expectedSourceRevision -or
        [string](Get-StandardValidationProperty -Object $AuthorityRecord -Name 'canonicalState') -cne 'FAILED' -or
        [int](Get-StandardValidationProperty -Object $AuthorityRecord -Name 'canonicalExitCode') -ne 20 -or
        [string](Get-StandardValidationProperty -Object $AuthorityRecord -Name 'sourceConformanceStatus') -cne 'failed' -or
        [bool](Get-StandardValidationProperty -Object $AuthorityRecord -Name 'releaseEligible')) {
        [void]$reasons.Add('protected-adoption-scope-invalid')
    }
    if ([string](Get-StandardValidationProperty -Object $TechnicalDecision -Name 'status') -cne 'eligible-for-policy-review' -or
        [string](Get-StandardValidationProperty -Object $TechnicalDecision -Name 'sourceRepository') -cne [string](Get-StandardValidationProperty -Object $AuthorityRecord -Name 'sourceRepository') -or
        [string](Get-StandardValidationProperty -Object $TechnicalDecision -Name 'sourceRevision') -cne $expectedSourceRevision -or
        [string](Get-StandardValidationProperty -Object $TechnicalDecision -Name 'canonicalState') -cne 'FAILED' -or
        [int](Get-StandardValidationProperty -Object $TechnicalDecision -Name 'canonicalExitCode') -ne 20 -or
        [string](Get-StandardValidationProperty -Object $TechnicalDecision -Name 'sourceConformanceStatus') -cne 'failed' -or
        [bool](Get-StandardValidationProperty -Object $TechnicalDecision -Name 'releaseEligible') -or
        [bool](Get-StandardValidationProperty -Object $TechnicalDecision -Name 'testFixtureOnly') -ne [bool]$TestOnlyFixtureScope -or
        @((Get-StandardValidationProperty -Object $TechnicalDecision -Name 'failureReasons')).Count -ne 0) {
        [void]$reasons.Add('protected-technical-decision-invalid')
    }
    return [ordered]@{
        contract = 'protected-source-merge-adoption-binding-v1'
        status = if ($reasons.Count -eq 0) { 'eligible' } else { 'rejected' }
        sourceRevision = $expectedSourceRevision
        releaseEligible = $false
        testFixtureOnly = [bool]$TestOnlyFixtureScope
        failureReasons = @($reasons.ToArray())
    }
}

function New-StandardValidationSupervisorLaunchBinding {
    param(
        [Parameter(Mandatory = $true)][string] $Path,
        [Parameter(Mandatory = $true)][string] $CandidateRoot,
        [Parameter(Mandatory = $true)][string] $AdapterPath,
        [Parameter(Mandatory = $true)][string] $ArtifactsRoot,
        [Parameter(Mandatory = $true)][string] $OutputPath,
        [Parameter(Mandatory = $true)][string] $TrustedToolRoot,
        [Parameter(Mandatory = $true)][string] $SourceRepository,
        [Parameter(Mandatory = $true)][string] $SourceRevision,
        [Parameter(Mandatory = $true)][string] $BaseRevision,
        [Parameter(Mandatory = $true)][ValidateSet('local', 'pre-push', 'pull_request', 'push', 'workflow_dispatch')][string] $EventName,
        [Parameter(Mandatory = $true)][string] $CandidateArchiveSha256,
        [Parameter(Mandatory = $true)][string] $AuthorityRevision,
        [Parameter(Mandatory = $true)][string] $ConsumptionPath,
        [Parameter(Mandatory = $true)][scriptblock] $SignPayload,
        [switch] $DevelopmentHarness
    )

    Assert-StandardValidationSourceRepository -Value $SourceRepository
    Assert-StandardValidationRevision -Value $SourceRevision -Context 'SourceRevision'
    Assert-StandardValidationRevision -Value $BaseRevision -Context 'BaseRevision'
    Assert-StandardValidationRevision -Value $AuthorityRevision -Context 'AuthorityRevision'
    Assert-StandardValidationSha256 -Value $CandidateArchiveSha256 -Context 'CandidateArchiveSha256'

    $candidateFull = Assert-StandardValidationCanonicalRootPath -Path $CandidateRoot -Context 'launch candidate root'
    $adapterFull = Assert-StandardValidationCanonicalRootPath -Path $AdapterPath -Context 'launch adapter'
    $artifactsFull = Assert-StandardValidationCanonicalRootPath -Path $ArtifactsRoot -Context 'launch artifacts root'
    $outputFull = Assert-StandardValidationCanonicalRootPath -Path $OutputPath -Context 'launch output path'
    $toolsFull = Assert-StandardValidationCanonicalRootPath -Path $TrustedToolRoot -Context 'launch trusted tool root'
    $bindingFull = Assert-StandardValidationCanonicalRootPath -Path $Path -Context 'launch binding path'
    $consumptionFull = Assert-StandardValidationCanonicalRootPath -Path $ConsumptionPath -Context 'launch consumption path'
    Assert-StandardValidationDistinctRoots -First $candidateFull -Second $artifactsFull -Context 'launch candidate and artifacts roots'
    Assert-StandardValidationOutsideRoot -Path $toolsFull -Root $candidateFull -Context 'launch trusted tool root'
    Assert-StandardValidationOutsideRoot -Path $toolsFull -Root $artifactsFull -Context 'launch trusted tool root'
    foreach ($externalPath in @($adapterFull, $bindingFull, $consumptionFull)) {
        Assert-StandardValidationOutsideRoot -Path $externalPath -Root $candidateFull -Context 'launch external input'
        Assert-StandardValidationOutsideRoot -Path $externalPath -Root $artifactsFull -Context 'launch external input'
    }
    Assert-StandardValidationOutsideRoot -Path $consumptionFull -Root $toolsFull -Context 'launch consumption path'
    if (-not (Test-StandardValidationPathWithin -Path $outputFull -Root $artifactsFull)) {
        throw 'INVALID|Launch output path must be inside the artifacts root.'
    }
    if (Test-Path -LiteralPath $bindingFull) {
        throw 'INVALID|Launch binding path must be create-only.'
    }
    Assert-StandardValidationRegularFile -Path $adapterFull -Context 'launch adapter'
    $adapterSha256 = Get-StandardValidationFileSha256 -Path $adapterFull -Context 'launch adapter'
    $issuedAt = [DateTime]::UtcNow
    $expiresAt = $issuedAt.AddMinutes(10)
    $runIdText = ([guid]::NewGuid()).ToString('N')
    $fields = @{
        adapterPath = $adapterFull
        adapterSha256 = $adapterSha256
        artifactsRoot = $artifactsFull
        authorityRevision = $AuthorityRevision
        baseRevision = $BaseRevision
        candidateArchiveSha256 = $CandidateArchiveSha256
        candidateRoot = $candidateFull
        consumptionPath = $consumptionFull
        eventName = $EventName
        expiresAt = $expiresAt.ToString('o', [Globalization.CultureInfo]::InvariantCulture)
        issuedAt = $issuedAt.ToString('o', [Globalization.CultureInfo]::InvariantCulture)
        outputPath = $outputFull
        resolutionRunId = $runIdText
        sourceRepository = $SourceRepository
        sourceRevision = $SourceRevision
        trustedToolRoot = $toolsFull
    }
    $payload = Get-StandardValidationSignedReceiptPayload -ReceiptType 'validation-launch-v1' -Fields $fields
    $payloadBytes = (New-Object Text.UTF8Encoding($false)).GetBytes($payload)
    $signature = & $SignPayload $payloadBytes
    if ($signature -isnot [string] -or [string]::IsNullOrWhiteSpace($signature)) {
        throw 'BLOCKED|The trusted supervisor did not sign the launch binding.'
    }
    $trustAnchorRoot = if ($DevelopmentHarness) {
        $toolsFull
    }
    else {
        Assert-StandardValidationCanonicalRootPath `
            -Path (Join-Path $script:StandardValidationRepositoryRoot 'docs/standards/trust-anchors') `
            -Context 'immutable validation trust-anchor root'
    }
    $binding = [ordered]@{
        schemaVersion = 1; evidenceType = 'validation-launch-binding'; status = 'issued'
        candidateRoot = $candidateFull; adapterPath = $adapterFull; artifactsRoot = $artifactsFull
        outputPath = $outputFull; trustedToolRoot = $toolsFull; sourceRepository = $SourceRepository
        sourceRevision = $SourceRevision; baseRevision = $BaseRevision; eventName = $EventName
        candidateArchiveSha256 = $CandidateArchiveSha256; adapterSha256 = $adapterSha256
        authorityRevision = $AuthorityRevision; resolutionRunId = $runIdText
        issuedAt = $fields.issuedAt; expiresAt = $fields.expiresAt
        consumptionPath = $consumptionFull; signature = $signature
    }
    Assert-StandardValidationSignedReceipt `
        -Receipt $binding -ReceiptType 'validation-launch-v1' -Fields $fields `
        -TrustAnchorRoot $trustAnchorRoot -Context 'new trusted supervisor launch binding'
    if ((Get-StandardValidationFileSha256 -Path $adapterFull -Context 'launch adapter revalidation') -cne $adapterSha256) {
        throw 'BLOCKED|Adapter changed while the trusted supervisor launch binding was signed.'
    }
    $bytes = (New-Object Text.UTF8Encoding($false)).GetBytes(($binding | ConvertTo-Json -Depth 10 -Compress))
    $stream = $null
    try {
        $stream = [IO.File]::Open($bindingFull, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Flush($true)
    }
    catch {
        throw "INVALID|Launch binding could not be written create-only: $($_.Exception.Message)"
    }
    finally { if ($null -ne $stream) { $stream.Dispose() } }
    return Assert-StandardValidationSupervisorLaunchBinding `
        -Path $bindingFull -CandidateRoot $candidateFull -AdapterPath $adapterFull `
        -AdapterSha256 $adapterSha256 -ArtifactsRoot $artifactsFull -OutputPath $outputFull `
        -TrustedToolRoot $toolsFull -SourceRepository $SourceRepository `
        -SourceRevision $SourceRevision -BaseRevision $BaseRevision -EventName $EventName `
        -CandidateArchiveSha256 $CandidateArchiveSha256 -AuthorityRevision $AuthorityRevision `
        -TrustAnchorRoot $trustAnchorRoot -Context 'new trusted supervisor launch binding'
}

# The merge-only decision is eligible only in the protected workflow scope with
# observed supervisor execution and an adopted record from this central bundle.
# The ordinary caller and local fixture routes cannot publish a protected check.
function New-StandardValidationProtectedSourceMergeDecision {
    param(
        [Parameter(Mandatory = $true)] $TechnicalEvidence,
        [Parameter(Mandatory = $true)][string] $EventSourceRevision,
        [AllowNull()] $TrustedAuthorityRecord,
        [string] $ExpectedCentralRevision = '',
        [string] $ExpectedWorkflowRevision = '',
        [string] $ExpectedArchiveSha256 = '',
        [bool] $CallerApproval = $false,
        [bool] $ObservedSupervisorExecution = $false,
        [switch] $TestOnlyFixtureScope,
        [switch] $ProtectedWorkflowScope
    )

    $reasons = New-Object 'System.Collections.Generic.List[string]'
    if (-not $TestOnlyFixtureScope -and -not $ProtectedWorkflowScope) {
        [void]$reasons.Add('protected-authority-unavailable')
    }
    if ($TestOnlyFixtureScope -and $ProtectedWorkflowScope) {
        [void]$reasons.Add('fixture-cannot-publish-protected-check')
    }
    if ($CallerApproval) { [void]$reasons.Add('caller-approval-untrusted') }
    if ($ProtectedWorkflowScope -and $null -ne $TrustedAuthorityRecord) {
        [void]$reasons.Add('caller-authority-record-untrusted')
    }
    if ($ProtectedWorkflowScope -and -not $ObservedSupervisorExecution) {
        [void]$reasons.Add('protected-supervisor-execution-not-observed')
    }
    if ($ProtectedWorkflowScope -and
        ($ExpectedCentralRevision -cnotmatch '^[0-9a-f]{40}$' -or
         $ExpectedWorkflowRevision -cnotmatch '^[0-9a-f]{40}$' -or
         $ExpectedArchiveSha256 -cnotmatch '^[0-9a-f]{64}$')) {
        [void]$reasons.Add('protected-identity-shape-invalid')
    }
    if (-not $ProtectedWorkflowScope -and $null -eq $TrustedAuthorityRecord) {
        [void]$reasons.Add('protected-adoption-missing')
    }

    $technical = $null
    try {
        $arguments = @{}
        foreach ($name in @('Report', 'Policy', 'CandidateRoot', 'ExpectedSourceRevision', 'PullRequestNumber',
                'ScannerReportPath', 'ExpectedScannerReportSha256', 'OtherScannerReportPaths',
                'ScannerReceipt', 'SupplementalEvidence')) {
            $arguments[$name] = Get-StandardValidationProperty -Object $TechnicalEvidence -Name $name
        }
        if ($TestOnlyFixtureScope) {
            $arguments.DevelopmentHarness = $true
            $arguments.TestOnlyFixtureScope = $true
        }
        elseif ($ProtectedWorkflowScope) {
            # The caller-visible switch does not prove supervisor execution. The
            # protected workflow must invoke this only with events just observed
            # by the central runner and publish the result from reviewed code.
            $arguments.DevelopmentHarness = $true
            $arguments.ObservedSupervisorExecution = $ObservedSupervisorExecution
        }
        $technical = New-StandardValidationProposedSourceMergeExceptionDecision @arguments
        if ([string]$technical.status -cne 'eligible-for-policy-review' -or
            [bool]$technical.releaseEligible -or
            [bool]$technical.testFixtureOnly -ne [bool]$TestOnlyFixtureScope) {
            [void]$reasons.Add('technical-evidence-rejected')
        }
    }
    catch { [void]$reasons.Add('technical-evidence-invalid') }

    if ($ProtectedWorkflowScope -and $null -ne $technical) {
        try {
            $adoptionPath = Join-Path $script:StandardValidationRepositoryRoot 'docs/standards/pr12-source-merge-adoption.json'
            $adoption = Get-StandardValidationJson -Path $adoptionPath -Context 'protected source merge adoption'
            $binding = New-StandardValidationProtectedAdoptionBinding -AuthorityRecord $adoption `
                -TechnicalDecision $technical -EventSourceRevision $EventSourceRevision
            if ($binding.status -cne 'eligible') { [void]$reasons.Add('protected-adoption-binding-invalid') }
        }
        catch { [void]$reasons.Add('protected-adoption-missing-or-invalid') }
    }
    elseif ($null -ne $TrustedAuthorityRecord -and $null -ne $technical) {
        $authority = $TrustedAuthorityRecord
        $otherHashes = Get-StandardValidationProperty -Object $authority -Name 'otherScannerReportSha256'
        if ([string](Get-StandardValidationProperty -Object $authority -Name 'contract') -cne 'protected-source-merge-adoption-fixture-v1' -or
            [string](Get-StandardValidationProperty -Object $authority -Name 'status') -cne 'adopted' -or
            [string](Get-StandardValidationProperty -Object $authority -Name 'humanReview') -cne 'approved' -or
            [string](Get-StandardValidationProperty -Object $authority -Name 'sourceRevision') -cne [string]$technical.sourceRevision -or
            [string](Get-StandardValidationProperty -Object $authority -Name 'eventSourceRevision') -cne $EventSourceRevision -or
            $EventSourceRevision -cne [string]$technical.sourceRevision -or
            [string](Get-StandardValidationProperty -Object $authority -Name 'candidateId') -cne [string]$technical.candidateId -or
            [string](Get-StandardValidationProperty -Object $authority -Name 'contentSha256') -cne [string]$technical.contentSha256 -or
            [string](Get-StandardValidationProperty -Object $authority -Name 'scannerReportSha256') -cne [string]$technical.scannerReportSha256 -or
            @($otherHashes).Count -ne 5 -or (@($otherHashes) -join "`n") -cne (@($technical.otherScannerReportSha256) -join "`n") -or
            $ExpectedCentralRevision -cnotmatch '^[0-9a-f]{40}$' -or
            $ExpectedWorkflowRevision -cnotmatch '^[0-9a-f]{40}$' -or
            $ExpectedArchiveSha256 -cnotmatch '^[0-9a-f]{64}$' -or
            [string](Get-StandardValidationProperty -Object $authority -Name 'centralRevision') -cne $ExpectedCentralRevision -or
            [string](Get-StandardValidationProperty -Object $authority -Name 'workflowRevision') -cne $ExpectedWorkflowRevision -or
            [string](Get-StandardValidationProperty -Object $authority -Name 'archiveSha256') -cne $ExpectedArchiveSha256) {
            [void]$reasons.Add('protected-adoption-binding-invalid')
        }
    }

    return [ordered]@{
        contract = if ($ProtectedWorkflowScope) { 'protected-source-merge-decision-v1' } else { 'inactive-protected-source-merge-route-v1' }
        status = if ($ProtectedWorkflowScope -and $reasons.Count -eq 0) { 'eligible-for-protected-check' } else { 'failed' }
        fixtureRoute = if ($TestOnlyFixtureScope -and $reasons.Count -eq 0) { 'eligible' } else { 'rejected' }
        requiredContexts = @('repository-contract', 'skill-validator', 'skill-tools')
        sourceRevision = $EventSourceRevision
        centralRevision = $ExpectedCentralRevision
        workflowRevision = $ExpectedWorkflowRevision
        archiveSha256 = $ExpectedArchiveSha256
        releaseEligible = $false
        failureReasons = @($reasons.ToArray())
        technicalFailureReasons = if ($null -eq $technical) { @() } else { @($technical.failureReasons) }
    }
}

# This decision is separate from the canonical ten-stage result. It permits an
# exact, centrally registered internal source candidate to continue to merge
# review when SkillSpector is incomplete only because of one approved parser
# limitation. It never converts Static to passed or authorizes release work.
function Test-StandardValidationInternalContinuationScannerBinding {
    param(
        [Parameter(Mandatory = $true)] $Report,
        [Parameter(Mandatory = $true)][string] $CandidateId,
        [Parameter(Mandatory = $true)][string[]] $ActiveSkills,
        [Parameter(Mandatory = $true)] $ScannerBindings
    )

    try {
        $stages = Get-StandardValidationProperty -Object $Report -Name 'stages'
        if ($stages.Count -ne 10) { return $false }
        $stage = $stages[3]
        $events = Get-StandardValidationProperty -Object $stage -Name 'events'
        if ($events -isnot [array] -or @($events).Count -ne 1) { return $false }
        $eventRecord = $events[0]
        if ([string](Get-StandardValidationProperty -Object $eventRecord -Name 'stageId') -cne 'skillspector-static' -or
            [string](Get-StandardValidationProperty -Object $eventRecord -Name 'toolId') -cne 'staticAnalyzer' -or
            $null -ne (Get-StandardValidationProperty -Object $eventRecord -Name 'skillId') -or
            [string](Get-StandardValidationProperty -Object $eventRecord -Name 'candidateId') -cne $CandidateId -or
            [string](Get-StandardValidationProperty -Object $eventRecord -Name 'status') -cne 'failed' -or
            -not (Test-StandardValidationIntegerRange -Value (Get-StandardValidationProperty -Object $eventRecord -Name 'exitCode') -Minimum 1 -Maximum 1) -or
            -not (Test-StandardValidationSourceEventOutputBinding -SourceEvent $eventRecord -Report $Report)) {
            return $false
        }

        $raw = Get-StandardValidationJson -Path ([string](Get-StandardValidationProperty -Object $eventRecord -Name 'outputPath')) -Context 'internal continuation Static raw event'
        $stdout = Get-StandardValidationProperty -Object $raw -Name 'stdout'
        if ($stdout -isnot [string] -or [string]::IsNullOrWhiteSpace([string]$stdout)) { return $false }
        $envelope = ([string]$stdout) | ConvertFrom-Json -ErrorAction Stop
        if ([string](Get-StandardValidationProperty -Object $envelope -Name 'candidateIdentity') -cne $CandidateId -or
            (@((Get-StandardValidationProperty -Object $envelope -Name 'activeSkills')) -join "`n") -cne (@($ActiveSkills) -join "`n")) {
            return $false
        }
        $nativeReports = Get-StandardValidationProperty -Object $envelope -Name 'nativeReports'
        if ($nativeReports -isnot [array] -or @($nativeReports).Count -ne @($ScannerBindings).Count -or
            @($ScannerBindings).Count -ne @($ActiveSkills).Count) {
            return $false
        }
        $artifactRoot = [string](Get-StandardValidationProperty -Object (Get-StandardValidationProperty -Object $Report -Name 'artifacts') -Name 'root')
        if ([string]::IsNullOrWhiteSpace($artifactRoot)) { return $false }
        foreach ($binding in @($ScannerBindings)) {
            $skillId = [string](Get-StandardValidationProperty -Object $binding -Name 'skillId')
            $reportPath = [string](Get-StandardValidationProperty -Object $binding -Name 'path')
            $reportSha256 = [string](Get-StandardValidationProperty -Object $binding -Name 'sha256')
            $expectedSource = [string](Get-StandardValidationProperty -Object $binding -Name 'expectedSource')
            $reportedSource = [string](Get-StandardValidationProperty -Object $binding -Name 'reportedSource')
            $matchingReports = @($nativeReports | Where-Object { [string](Get-StandardValidationProperty -Object $_ -Name 'skillId') -ceq $skillId })
            if ($matchingReports.Count -ne 1 -or $skillId -cnotin $ActiveSkills -or
                [string]::IsNullOrWhiteSpace($reportPath) -or [string]::IsNullOrWhiteSpace($expectedSource) -or
                [string]::IsNullOrWhiteSpace($reportedSource)) {
                return $false
            }
            $native = $matchingReports[0]
            $nativePath = [string](Get-StandardValidationProperty -Object $native -Name 'path')
            $nativeSha256 = [string](Get-StandardValidationProperty -Object $native -Name 'sha256')
            $pathComparison = Get-StandardValidationPathComparison -Paths @($reportPath, $nativePath, $expectedSource, $reportedSource)
            if (-not [string]::Equals([IO.Path]::GetFullPath($reportPath), [IO.Path]::GetFullPath($nativePath), $pathComparison) -or
                -not [string]::Equals([IO.Path]::GetFullPath($expectedSource), [IO.Path]::GetFullPath($reportedSource), $pathComparison) -or
                -not (Test-StandardValidationPathWithin -Path $nativePath -Root $artifactRoot) -or
                $reportSha256 -cnotmatch '^[0-9a-f]{64}$' -or $nativeSha256 -cne $reportSha256 -or
                (Get-StandardValidationFileSha256 -Path $nativePath -Context "internal continuation $skillId native report") -cne $reportSha256 -or
                -not (Test-StandardValidationIntegerRange -Value (Get-StandardValidationProperty -Object $native -Name 'exitCode') -Minimum 0 -Maximum 0)) {
                return $false
            }
        }
        return $true
    }
    catch { return $false }
}

function Assert-StandardValidationInternalContinuationRepositoryTestEvidence {
    param(
        [Parameter(Mandatory = $true)] $Report,
        [Parameter(Mandatory = $true)] $Evidence,
        [Parameter(Mandatory = $true)] $PolicyEntry,
        [Parameter(Mandatory = $true)][string] $CandidateId,
        [Parameter(Mandatory = $true)][string] $SourceRevision,
        [Parameter(Mandatory = $true)][string] $ContentSha256
    )

    $supplementalPolicy = Get-StandardValidationProperty -Object $PolicyEntry -Name 'supplementalTests'
    $requiredSuites = @((Get-StandardValidationProperty -Object $supplementalPolicy -Name 'requiredSuites') | ForEach-Object { [string]$_ } | Sort-Object)
    $actualSuitesValue = Get-StandardValidationProperty -Object $Evidence -Name 'suites'
    $actualSuites = @($actualSuitesValue | ForEach-Object { [string]$_ } | Sort-Object)
    $recordsValue = Get-StandardValidationProperty -Object $Evidence -Name 'events'
    $records = @($recordsValue)
    if ($requiredSuites.Count -eq 0 -or @($requiredSuites | Select-Object -Unique).Count -ne $requiredSuites.Count -or
        $actualSuitesValue -isnot [array] -or
        $recordsValue -isnot [array] -or $records.Count -ne $requiredSuites.Count -or
        @($actualSuites | Select-Object -Unique).Count -ne $actualSuites.Count -or
        ($actualSuites -join "`n") -cne ($requiredSuites -join "`n") -or
        -not (Test-StandardValidationIntegerRange -Value (Get-StandardValidationProperty -Object $Evidence -Name 'schemaVersion') -Minimum 1 -Maximum 1) -or
        [string](Get-StandardValidationProperty -Object $Evidence -Name 'status') -cne 'passed' -or
        [string](Get-StandardValidationProperty -Object $Evidence -Name 'decision') -cne 'PASS' -or
        [string](Get-StandardValidationProperty -Object $Evidence -Name 'candidateId') -cne $CandidateId -or
        [string](Get-StandardValidationProperty -Object $Evidence -Name 'sourceRevision') -cne $SourceRevision -or
        [string](Get-StandardValidationProperty -Object $Evidence -Name 'contentSha256') -cne $ContentSha256) {
        throw 'Supplemental repository-test evidence identity or suite inventory is invalid.'
    }

    [decimal]$aggregateTotal = 0
    [decimal]$aggregatePassed = 0
    [decimal]$aggregateSkipped = 0
    [decimal]$aggregateFailed = 0
    $eventIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $outputPaths = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($suite in $requiredSuites) {
        $matching = @($records | Where-Object { [string](Get-StandardValidationProperty -Object $_ -Name 'suite') -ceq $suite })
        if ($matching.Count -ne 1) { throw "Supplemental repository-test suite '$suite' is missing or duplicated." }
        $record = $matching[0]
        $eventRecord = Get-StandardValidationProperty -Object $record -Name 'event'
        $eventId = [string](Get-StandardValidationProperty -Object $eventRecord -Name 'eventId')
        $eventOutputPath = [string](Get-StandardValidationProperty -Object $eventRecord -Name 'outputPath')
        if ([string]::IsNullOrWhiteSpace($eventId) -or -not $eventIds.Add($eventId) -or
            [string]::IsNullOrWhiteSpace($eventOutputPath) -or
            -not $outputPaths.Add([IO.Path]::GetFullPath($eventOutputPath))) {
            throw "Supplemental repository-test suite '$suite' has a missing or duplicate process identity."
        }
        $toolId = "internal-continuation-$suite"
        $expectedArguments = @('--suite', $suite)
        $recordArgumentsValue = Get-StandardValidationProperty -Object $record -Name 'arguments'
        $recordArguments = @($recordArgumentsValue | ForEach-Object { [string]$_ })
        $eventArgumentsValue = Get-StandardValidationProperty -Object $eventRecord -Name 'arguments'
        $eventArguments = @($eventArgumentsValue | ForEach-Object { [string]$_ })
        $commandSha256 = Get-StandardValidationTextSha256 -Value ("pester`n" + ($expectedArguments -join "`n"))
        if ([string](Get-StandardValidationProperty -Object $record -Name 'toolId') -cne $toolId -or
            [string](Get-StandardValidationProperty -Object $record -Name 'eventId') -cne $eventId -or
            [string](Get-StandardValidationProperty -Object $record -Name 'candidateId') -cne $CandidateId -or
            [string](Get-StandardValidationProperty -Object $record -Name 'sourceRevision') -cne $SourceRevision -or
            [string](Get-StandardValidationProperty -Object $record -Name 'contentSha256') -cne $ContentSha256 -or
            [string](Get-StandardValidationProperty -Object $record -Name 'command') -cne 'pester' -or
            $recordArgumentsValue -isnot [array] -or ($recordArguments -join "`n") -cne ($expectedArguments -join "`n") -or
            [string](Get-StandardValidationProperty -Object $record -Name 'commandSha256') -cne $commandSha256 -or
            [string](Get-StandardValidationProperty -Object $record -Name 'outputSha256') -cne [string](Get-StandardValidationProperty -Object $eventRecord -Name 'outputSha256') -or
            [string](Get-StandardValidationProperty -Object $eventRecord -Name 'stageId') -cne 'supplemental-repository-tests' -or
            [string](Get-StandardValidationProperty -Object $eventRecord -Name 'toolId') -cne $toolId -or
            $null -ne (Get-StandardValidationProperty -Object $eventRecord -Name 'skillId') -or
            [string](Get-StandardValidationProperty -Object $eventRecord -Name 'candidateId') -cne $CandidateId -or
            [string](Get-StandardValidationProperty -Object $eventRecord -Name 'status') -cne 'passed' -or
            -not (Test-StandardValidationIntegerRange -Value (Get-StandardValidationProperty -Object $eventRecord -Name 'exitCode') -Minimum 0 -Maximum 0) -or
            [string](Get-StandardValidationProperty -Object $eventRecord -Name 'command') -cne 'pester' -or
            $eventArgumentsValue -isnot [array] -or ($eventArguments -join "`n") -cne ($expectedArguments -join "`n") -or
            [string](Get-StandardValidationProperty -Object $eventRecord -Name 'commandSha256') -cne $commandSha256 -or
            -not (Test-StandardValidationSourceEventOutputBinding -SourceEvent $eventRecord -Report $Report)) {
            throw "Supplemental repository-test suite '$suite' is not bound to a successful cleaned-up process event."
        }

        $rawEvent = Get-StandardValidationJson -Path $eventOutputPath -Context "internal continuation supplemental test '$suite'"
        $rawArgumentsValue = Get-StandardValidationProperty -Object $rawEvent -Name 'arguments'
        $rawArguments = @($rawArgumentsValue | ForEach-Object { [string]$_ })
        $rawProcess = Get-StandardValidationProperty -Object $rawEvent -Name 'process'
        $rawEnvelope = ([string](Get-StandardValidationProperty -Object $rawProcess -Name 'stdout')) | ConvertFrom-Json -ErrorAction Stop
        if ([string](Get-StandardValidationProperty -Object $rawEvent -Name 'command') -cne 'pester' -or
            $rawArgumentsValue -isnot [array] -or ($rawArguments -join "`n") -cne ($expectedArguments -join "`n") -or
            [string](Get-StandardValidationProperty -Object $rawEvent -Name 'commandSha256') -cne $commandSha256 -or
            [string](Get-StandardValidationProperty -Object $rawEnvelope -Name 'candidateIdentity') -cne $CandidateId -or
            [string](Get-StandardValidationProperty -Object $rawEnvelope -Name 'sourceRevision') -cne $SourceRevision -or
            [string](Get-StandardValidationProperty -Object $rawEnvelope -Name 'contentSha256') -cne $ContentSha256 -or
            [string](Get-StandardValidationProperty -Object $rawEnvelope -Name 'suite') -cne $suite) {
            throw "Supplemental repository-test suite '$suite' raw event identity is invalid."
        }

        $recordInventory = Get-StandardValidationSourceTestInventoryIdentities -Inventory (Get-StandardValidationProperty -Object $record -Name 'testInventory') -Context "internal continuation $suite typed inventory"
        $rawInventory = Get-StandardValidationSourceTestInventoryIdentities -Inventory (Get-StandardValidationProperty -Object $rawEnvelope -Name 'testInventory') -Context "internal continuation $suite raw inventory"
        if ($recordInventory.Count -eq 0 -or ($recordInventory -join "`n") -cne ($rawInventory -join "`n")) {
            throw "Supplemental repository-test suite '$suite' inventory is invalid."
        }

        $recordResult = Get-StandardValidationProperty -Object $record -Name 'testResult'
        $rawResult = Get-StandardValidationProperty -Object $rawEnvelope -Name 'testResult'
        foreach ($propertyName in @('status', 'decision')) {
            if ((Get-StandardValidationProperty -Object $recordResult -Name $propertyName) -isnot [string] -or
                (Get-StandardValidationProperty -Object $rawResult -Name $propertyName) -isnot [string]) {
                throw "Supplemental repository-test suite '$suite' result contains an untyped status."
            }
        }
        foreach ($propertyName in @('status', 'decision', 'total', 'passed', 'skipped', 'failed')) {
            if ((Get-StandardValidationProperty -Object $recordResult -Name $propertyName) -cne
                (Get-StandardValidationProperty -Object $rawResult -Name $propertyName)) {
                throw "Supplemental repository-test suite '$suite' result is not bound to its raw event."
            }
        }
        $total = Get-StandardValidationProperty -Object $recordResult -Name 'total'
        $passed = Get-StandardValidationProperty -Object $recordResult -Name 'passed'
        $skipped = Get-StandardValidationProperty -Object $recordResult -Name 'skipped'
        $failed = Get-StandardValidationProperty -Object $recordResult -Name 'failed'
        if ([string](Get-StandardValidationProperty -Object $recordResult -Name 'status') -cne 'passed' -or
            [string](Get-StandardValidationProperty -Object $recordResult -Name 'decision') -cne 'PASS' -or
            -not (Test-StandardValidationIntegerRange -Value $total -Minimum 1 -Maximum ([decimal][int]::MaxValue)) -or
            -not (Test-StandardValidationIntegerRange -Value $passed -Minimum 1 -Maximum ([decimal][int]::MaxValue)) -or
            -not (Test-StandardValidationIntegerRange -Value $skipped -Minimum 0 -Maximum ([decimal][int]::MaxValue)) -or
            -not (Test-StandardValidationIntegerRange -Value $failed -Minimum 0 -Maximum 0) -or
            -not (Test-StandardValidationIntegerRange -Value (Get-StandardValidationProperty -Object $rawResult -Name 'total') -Minimum 1 -Maximum ([decimal][int]::MaxValue)) -or
            -not (Test-StandardValidationIntegerRange -Value (Get-StandardValidationProperty -Object $rawResult -Name 'passed') -Minimum 1 -Maximum ([decimal][int]::MaxValue)) -or
            -not (Test-StandardValidationIntegerRange -Value (Get-StandardValidationProperty -Object $rawResult -Name 'skipped') -Minimum 0 -Maximum ([decimal][int]::MaxValue)) -or
            -not (Test-StandardValidationIntegerRange -Value (Get-StandardValidationProperty -Object $rawResult -Name 'failed') -Minimum 0 -Maximum 0) -or
            [decimal]$passed + [decimal]$skipped -ne [decimal]$total) {
            throw "Supplemental repository-test suite '$suite' did not pass with valid counts."
        }
        $aggregateTotal += [decimal]$total
        $aggregatePassed += [decimal]$passed
        $aggregateSkipped += [decimal]$skipped
        $aggregateFailed += [decimal]$failed
    }

    $aggregate = Get-StandardValidationProperty -Object $Evidence -Name 'testResult'
    $minimumPassed = Get-StandardValidationProperty -Object $supplementalPolicy -Name 'minimumPassed'
    $aggregateTotalValue = Get-StandardValidationProperty -Object $aggregate -Name 'total'
    $aggregatePassedValue = Get-StandardValidationProperty -Object $aggregate -Name 'passed'
    $aggregateSkippedValue = Get-StandardValidationProperty -Object $aggregate -Name 'skipped'
    $aggregateFailedValue = Get-StandardValidationProperty -Object $aggregate -Name 'failed'
    if ((Get-StandardValidationProperty -Object $aggregate -Name 'status') -isnot [string] -or
        (Get-StandardValidationProperty -Object $aggregate -Name 'decision') -isnot [string] -or
        [string](Get-StandardValidationProperty -Object $aggregate -Name 'status') -cne 'passed' -or
        [string](Get-StandardValidationProperty -Object $aggregate -Name 'decision') -cne 'PASS' -or
        -not (Test-StandardValidationIntegerRange -Value $minimumPassed -Minimum 1 -Maximum ([decimal][int]::MaxValue)) -or
        -not (Test-StandardValidationIntegerRange -Value $aggregateTotalValue -Minimum 1 -Maximum ([decimal][int]::MaxValue)) -or
        -not (Test-StandardValidationIntegerRange -Value $aggregatePassedValue -Minimum 1 -Maximum ([decimal][int]::MaxValue)) -or
        -not (Test-StandardValidationIntegerRange -Value $aggregateSkippedValue -Minimum 0 -Maximum ([decimal][int]::MaxValue)) -or
        -not (Test-StandardValidationIntegerRange -Value $aggregateFailedValue -Minimum 0 -Maximum 0) -or
        [decimal]$aggregateTotalValue -ne $aggregateTotal -or
        [decimal]$aggregatePassedValue -ne $aggregatePassed -or
        [decimal]$aggregateSkippedValue -ne $aggregateSkipped -or
        [decimal]$aggregateFailedValue -ne $aggregateFailed -or
        $aggregateFailed -ne 0 -or $aggregatePassed -lt [decimal]$minimumPassed) {
        throw 'Supplemental repository-test aggregate is not bound to the executed suite results.'
    }
    return $true
}

function New-StandardValidationInternalSourceReviewAssessment {
    param(
        [Parameter(Mandatory = $true)] $Report,
        [Parameter(Mandatory = $true)][string] $PolicyPath,
        [Parameter(Mandatory = $true)][string] $CandidateRoot,
        [Parameter(Mandatory = $true)][string] $ExpectedSourceRevision,
        [Parameter(Mandatory = $true)][string] $SkillId,
        [Parameter(Mandatory = $true)][string] $ScannerReportPath,
        [string[]] $OtherScannerReportPaths = @(),
        [Parameter(Mandatory = $true)][string] $AuthorityArtifactsRoot,
        [Parameter(Mandatory = $true)][string] $RepositoryTestEvidencePath
    )

    $reasons = New-Object 'System.Collections.Generic.List[string]'
    # This report-only assessment checks evidence consistency. It never verifies
    # applicability or execution provenance and cannot authorize operations.
    $policy = $null
    $entry = $null
    $policySha256 = $null
    $scannerReportSha256 = $null
    $otherScannerReportSha256 = @()
    $repositoryTestEvidenceSha256 = $null
    $candidateContentSha256 = $null
    $scannerBindings = New-Object 'System.Collections.Generic.List[object]'
    $candidate = Get-StandardValidationProperty -Object $Report -Name 'candidate'
    $sourceRepository = [string](Get-StandardValidationProperty -Object $candidate -Name 'sourceRepository')
    $sourceRevision = [string](Get-StandardValidationProperty -Object $candidate -Name 'sourceRevision')
    $candidateId = [string](Get-StandardValidationProperty -Object $candidate -Name 'candidateId')
    $declaredContentSha256 = [string](Get-StandardValidationProperty -Object $candidate -Name 'contentSha256')

    $getFindingLocationKey = {
        param($Location)
        $file = ([string](Get-StandardValidationProperty -Object $Location -Name 'file')).Replace('\', '/')
        $startLineValue = Get-StandardValidationProperty -Object $Location -Name 'start_line'
        if ($null -eq $startLineValue) { $startLineValue = Get-StandardValidationProperty -Object $Location -Name 'startLine' }
        $endLineValue = Get-StandardValidationProperty -Object $Location -Name 'end_line'
        if ($null -eq $endLineValue) { $endLineValue = Get-StandardValidationProperty -Object $Location -Name 'endLine' }
        $startColumnValue = Get-StandardValidationProperty -Object $Location -Name 'start_column'
        if ($null -eq $startColumnValue) { $startColumnValue = Get-StandardValidationProperty -Object $Location -Name 'startColumn' }
        $endLineInvalid = $null -ne $endLineValue -and
            -not (Test-StandardValidationIntegerRange -Value $endLineValue -Minimum 1 -Maximum ([decimal][int]::MaxValue))
        $startColumnInvalid = $null -ne $startColumnValue -and
            -not (Test-StandardValidationIntegerRange -Value $startColumnValue -Minimum 1 -Maximum ([decimal][int]::MaxValue))
        if ([string]::IsNullOrWhiteSpace($file) -or $file.StartsWith('/') -or $file.Contains('../') -or
            -not (Test-StandardValidationIntegerRange -Value $startLineValue -Minimum 1 -Maximum ([decimal][int]::MaxValue)) -or
            $endLineInvalid -or $startColumnInvalid) {
            return $null
        }
        $endLine = if ($null -eq $endLineValue) { 'null' } else { [string][int]$endLineValue }
        $startColumn = if ($null -eq $startColumnValue) { 'null' } else { [string][int]$startColumnValue }
        return "$file|$([int]$startLineValue)|$endLine|$startColumn"
    }

    try {
        $expectedPolicyPath = [IO.Path]::GetFullPath((Join-Path $script:StandardValidationRepositoryRoot 'docs/standards/internal-source-continuation.json'))
        $actualPolicyPath = [IO.Path]::GetFullPath($PolicyPath)
        if (-not [string]::Equals($actualPolicyPath, $expectedPolicyPath, [StringComparison]::OrdinalIgnoreCase)) {
            [void]$reasons.Add('internal-continuation-policy-not-central')
        }
        $policySnapshot = Get-StandardValidationJsonSnapshot -Path $actualPolicyPath -Context 'internal source continuation policy'
        $policySha256 = [string]$policySnapshot.sha256
        $policy = $policySnapshot.value
        $authorityContinuationInventoryValid = $false
        try {
            if ($null -ne $script:StandardValidationAuthorityEvidence) {
                $authorityBinding = Get-StandardValidationProperty -Object $script:StandardValidationAuthorityEvidence -Name 'binding'
                if ($null -ne $authorityBinding) {
                    $authenticatedAuthorityBinding = Assert-StandardValidationAuthoritySnapshot `
                        -RepositoryRoot $script:StandardValidationRepositoryRoot `
                        -AuthorityRevision ([string](Get-StandardValidationProperty -Object $authorityBinding -Name 'revision')) `
                        -AuthorityArchivePath ([string](Get-StandardValidationProperty -Object $authorityBinding -Name 'archivePath')) `
                        -AuthoritySnapshotEvidencePath ([string](Get-StandardValidationProperty -Object $authorityBinding -Name 'snapshotEvidencePath')) `
                        -TrustAnchorRoot (Join-Path $script:StandardValidationRepositoryRoot 'docs/standards/trust-anchors') `
                        -ArtifactsRoot $AuthorityArtifactsRoot `
                        -StagingRoot (Join-Path $AuthorityArtifactsRoot ("authority-continuation-" + [guid]::NewGuid().ToString('N'))) `
                        -Context 'internal continuation authority snapshot'
                    $requiredContinuationAuthorityPaths = @(
                        'docs/standards/internal-source-continuation.json',
                        'docs/standards/schemas/internal-source-review-assessment-v1.schema.json',
                        'docs/standards/schemas/internal-source-continuation-v1.schema.json'
                    )
                    $authoritySelectedFiles = Get-StandardValidationProperty -Object $authenticatedAuthorityBinding -Name 'selectedFiles'
                    $authorityContinuationInventoryValid = $true
                    foreach ($requiredAuthorityPath in $requiredContinuationAuthorityPaths) {
                        $authorityEntries = @($authoritySelectedFiles | Where-Object {
                                [string](Get-StandardValidationProperty -Object $_ -Name 'path') -ceq $requiredAuthorityPath
                            })
                        if ($authorityEntries.Count -ne 1) {
                            $authorityContinuationInventoryValid = $false
                            continue
                        }
                        $currentAuthoritySha256 = if ($requiredAuthorityPath -ceq $requiredContinuationAuthorityPaths[0]) {
                            $policySha256
                        }
                        else {
                            Get-StandardValidationFileSha256 `
                                -Path (Join-Path $script:StandardValidationRepositoryRoot $requiredAuthorityPath) `
                                -Context "internal continuation authority file $requiredAuthorityPath"
                        }
                        if ([string](Get-StandardValidationProperty -Object $authorityEntries[0] -Name 'sha256') -cne $currentAuthoritySha256) {
                            $authorityContinuationInventoryValid = $false
                        }
                    }
                }
            }
        }
        catch { $authorityContinuationInventoryValid = $false }
        if (-not $authorityContinuationInventoryValid) {
            [void]$reasons.Add('internal-continuation-policy-not-authority-bound')
        }
        if ([int](Get-StandardValidationProperty -Object $policy -Name 'schemaVersion') -ne 1 -or
            [string](Get-StandardValidationProperty -Object $policy -Name 'policy') -cne 'internal-source-continuation-v1' -or
            [string](Get-StandardValidationProperty -Object $policy -Name 'status') -cne 'adopted' -or
            [string](Get-StandardValidationProperty -Object $policy -Name 'authorityOwnership') -cne 'central-only' -or
            [bool](Get-StandardValidationProperty -Object $policy -Name 'consumerSelfDeclaration') -or
            [string](Get-StandardValidationProperty -Object $policy -Name 'scope') -cne 'internal-review-only' -or
            [string](Get-StandardValidationProperty -Object $policy -Name 'technicalResult') -cne 'evidence-consistency-only' -or
            @((Get-StandardValidationProperty -Object $policy -Name 'permittedOperations')).Count -ne 0 -or
            (@((Get-StandardValidationProperty -Object $policy -Name 'forbiddenOperations')) -join "`n") -cne "source-merge`nrelease`ninstall`npublish`ncatalog-adoption") {
            [void]$reasons.Add('internal-continuation-policy-invalid')
        }
        $policyAssurance = Get-StandardValidationProperty -Object $policy -Name 'assurance'
        $policyAuthorization = Get-StandardValidationProperty -Object $policyAssurance -Name 'authorizationGranted'
        $policyOperations = Get-StandardValidationProperty -Object $policy -Name 'permittedOperations'
        $assuranceOperations = Get-StandardValidationProperty -Object $policyAssurance -Name 'authorizedOperations'
        if ([string](Get-StandardValidationProperty -Object $policyAssurance -Name 'applicabilityStatus') -cne 'not-verified' -or
            [string](Get-StandardValidationProperty -Object $policyAssurance -Name 'executionProvenanceStatus') -cne 'not-verified' -or
            $policyAuthorization -isnot [bool] -or [bool]$policyAuthorization -or
            $policyOperations -isnot [array] -or $policyOperations.Count -ne 0 -or
            $assuranceOperations -isnot [array] -or $assuranceOperations.Count -ne 0) {
            [void]$reasons.Add('internal-continuation-policy-invalid')
        }
        $canonicalPolicy = Get-StandardValidationProperty -Object $policy -Name 'canonicalResult'
        if (-not [bool](Get-StandardValidationProperty -Object $canonicalPolicy -Name 'preserved') -or
            [string](Get-StandardValidationProperty -Object $canonicalPolicy -Name 'requiredState') -cne 'FAILED' -or
            [int](Get-StandardValidationProperty -Object $canonicalPolicy -Name 'requiredExitCode') -ne 20 -or
            [string](Get-StandardValidationProperty -Object $canonicalPolicy -Name 'requiredStaticStageStatus') -cne 'failed' -or
            [bool](Get-StandardValidationProperty -Object $canonicalPolicy -Name 'releaseEligible')) {
            [void]$reasons.Add('internal-continuation-canonical-policy-invalid')
        }
        $policyEntries = Get-StandardValidationProperty -Object $policy -Name 'entries'
        $matchingEntries = @($policyEntries | Where-Object {
            [string](Get-StandardValidationProperty -Object $_ -Name 'sourceRepository') -ceq $sourceRepository -and
            [string](Get-StandardValidationProperty -Object $_ -Name 'skillId') -ceq $SkillId
        })
        if ($matchingEntries.Count -ne 1) {
            [void]$reasons.Add('internal-continuation-scope-not-registered')
        }
        else {
            $entry = $matchingEntries[0]
            $applicabilityAssessment = Get-StandardValidationProperty -Object $entry -Name 'applicabilityAssessment'
            if ([string](Get-StandardValidationProperty -Object $applicabilityAssessment -Name 'status') -cne 'not-verified' -or
                [string](Get-StandardValidationProperty -Object $applicabilityAssessment -Name 'upstreamRevision') -cne 'c7958a3268d9498644b22edb75d0f051bbc8cbfc' -or
                [string](Get-StandardValidationProperty -Object $applicabilityAssessment -Name 'reason') -cne 'outside-review-assessment-scope') {
                [void]$reasons.Add('internal-continuation-policy-invalid')
            }
        }
    }
    catch { [void]$reasons.Add('internal-continuation-policy-unavailable') }

    $activeSkills = Get-StandardValidationProperty -Object $candidate -Name 'activeSkills'
    if ($sourceRevision -cnotmatch '^[0-9a-f]{40}$' -or $sourceRevision -cne $ExpectedSourceRevision -or
        $candidateId -cnotmatch '^[0-9a-f]{64}$' -or $declaredContentSha256 -cnotmatch '^[0-9a-f]{64}$' -or
        @($activeSkills | Where-Object { [string]$_ -ceq $SkillId }).Count -ne 1) {
        [void]$reasons.Add('internal-continuation-candidate-identity-invalid')
    }

    $sourceConformance = Get-StandardValidationProperty -Object $Report -Name 'sourceConformance'
    $stages = Get-StandardValidationProperty -Object $Report -Name 'stages'
    $canonicalExitCodeValue = Get-StandardValidationProperty -Object $Report -Name 'exitCode'
    $canonicalExitCodeValid = Test-StandardValidationIntegerRange -Value $canonicalExitCodeValue -Minimum 20 -Maximum 20
    $reportReleaseEligible = Get-StandardValidationProperty -Object $Report -Name 'releaseEligible'
    $sourceConformanceReleaseEligible = Get-StandardValidationProperty -Object $sourceConformance -Name 'releaseEligible'
    if ([string](Get-StandardValidationProperty -Object $Report -Name 'state') -cne 'FAILED' -or
        -not $canonicalExitCodeValid -or
        $reportReleaseEligible -isnot [bool] -or [bool]$reportReleaseEligible -or
        [string](Get-StandardValidationProperty -Object $sourceConformance -Name 'status') -cne 'failed' -or
        $sourceConformanceReleaseEligible -isnot [bool] -or [bool]$sourceConformanceReleaseEligible -or
        $stages.Count -ne 10) {
        [void]$reasons.Add('internal-continuation-canonical-state-invalid')
    }
    else {
        $stageIds = @('controlled-acquisition', 'integrity-verification', 'package-validation', 'skillspector-static',
            'repository-tests', 'conditional-semantic-scan', 'ai-review', 'human-approval',
            'publish-or-install', 'post-install-verification')
        for ($index = 0; $index -lt $stageIds.Count; $index++) {
            $expectedStatus = if ($index -lt 3) { 'passed' } elseif ($index -eq 3) { 'failed' } else { 'not-run' }
            if ([int](Get-StandardValidationProperty -Object $stages[$index] -Name 'order') -ne ($index + 1) -or
                [string](Get-StandardValidationProperty -Object $stages[$index] -Name 'id') -cne $stageIds[$index] -or
                [string](Get-StandardValidationProperty -Object $stages[$index] -Name 'status') -cne $expectedStatus) {
                [void]$reasons.Add('internal-continuation-canonical-stage-invalid')
                break
            }
        }
    }

    $skillInventory = @()
    $primarySkillIdSafe = $SkillId -cmatch '^[a-z0-9]+(?:-[a-z0-9]+)*$'
    if (-not $primarySkillIdSafe) {
        [void]$reasons.Add('internal-continuation-primary-skill-id-invalid')
    }
    try {
        $candidateInventory = Get-StandardValidationInventory -Root $CandidateRoot -Context 'internal source continuation candidate'
        $candidateContentSha256 = Get-StandardValidationInventorySha256 -Inventory $candidateInventory
        if ($candidateContentSha256 -cne $declaredContentSha256) {
            [void]$reasons.Add('internal-continuation-candidate-content-drift')
        }
        if ($primarySkillIdSafe -and $null -ne $entry) {
            $skillRoot = Join-Path $CandidateRoot "skills/$SkillId"
            $skillInventory = Get-StandardValidationInventory -Root $skillRoot -Context 'internal source continuation Skill'
            if ($skillInventory.Count -eq 0) { [void]$reasons.Add('internal-continuation-skill-inventory-empty') }
        }
    }
    catch { [void]$reasons.Add('internal-continuation-candidate-unavailable') }

    if ($null -ne $entry) {
        $findingReview = Get-StandardValidationProperty -Object $entry -Name 'findingDispositionReview'
        $reviewControls = Get-StandardValidationProperty -Object $findingReview -Name 'compensatingControls'
        $reviewCreatedAt = [string](Get-StandardValidationProperty -Object $findingReview -Name 'createdAt')
        $reviewExpiresAt = [string](Get-StandardValidationProperty -Object $findingReview -Name 'expiresAt')
        if ([string](Get-StandardValidationProperty -Object $findingReview -Name 'status') -cne 'review-context-only' -or
            [string]::IsNullOrWhiteSpace([string](Get-StandardValidationProperty -Object $findingReview -Name 'owner')) -or
            $reviewCreatedAt -cnotmatch '^\d{4}-\d{2}-\d{2}$' -or $reviewExpiresAt -cnotmatch '^\d{4}-\d{2}-\d{2}$' -or
            $reviewExpiresAt -cle $reviewCreatedAt -or
            [string](Get-StandardValidationProperty -Object $findingReview -Name 'scope') -cne 'internal-review-only' -or
            [string]::IsNullOrWhiteSpace([string](Get-StandardValidationProperty -Object $findingReview -Name 'risk')) -or
            [string]::IsNullOrWhiteSpace([string](Get-StandardValidationProperty -Object $findingReview -Name 'rationale')) -or
            $reviewControls.Count -lt 1 -or
            (Get-StandardValidationProperty -Object $findingReview -Name 'authorizationGranted') -isnot [bool] -or
            [bool](Get-StandardValidationProperty -Object $findingReview -Name 'authorizationGranted')) {
            [void]$reasons.Add('internal-continuation-finding-review-policy-invalid')
        }
        try {
            $scannerSnapshot = Get-StandardValidationJsonSnapshot -Path $ScannerReportPath -Context 'internal source continuation scanner report'
            $scannerReportSha256 = [string]$scannerSnapshot.sha256
            $scanner = $scannerSnapshot.value
            $scannerSkill = Get-StandardValidationProperty -Object $scanner -Name 'skill'
            $scannerMetadata = Get-StandardValidationProperty -Object $scanner -Name 'metadata'
            $completeness = Get-StandardValidationProperty -Object $scanner -Name 'analysis_completeness'
            $components = Get-StandardValidationProperty -Object $scanner -Name 'components'
            $componentPaths = @($components | ForEach-Object { ([string](Get-StandardValidationProperty -Object $_ -Name 'path')).Replace('\', '/') } | Sort-Object)
            $inventoryPaths = @($skillInventory | ForEach-Object { ([string]$_.path).Replace('\', '/') } | Sort-Object)
            $exceptions = Get-StandardValidationProperty -Object $completeness -Name 'ledger_exceptions'
            $scopeExclusions = Get-StandardValidationProperty -Object $completeness -Name 'scope_exclusions'
            $limitations = Get-StandardValidationProperty -Object $completeness -Name 'limitations'
            $analyzerStatuses = Get-StandardValidationProperty -Object $completeness -Name 'analyzer_statuses'
            $issues = Get-StandardValidationProperty -Object $scanner -Name 'issues'
            $suppressed = Get-StandardValidationProperty -Object $scanner -Name 'suppressed'
            $suppressedCountValue = Get-StandardValidationProperty -Object $scanner -Name 'suppressed_count'
            $findingsBeforeValue = Get-StandardValidationProperty -Object $completeness -Name 'findings_before_filtering'
            $findingsAfterValue = Get-StandardValidationProperty -Object $completeness -Name 'findings_after_filtering'
            $totalComponents = [int](Get-StandardValidationProperty -Object $completeness -Name 'total_components')
            $scannedComponents = [int](Get-StandardValidationProperty -Object $completeness -Name 'scanned_components')
            $maximumIncomplete = [int](Get-StandardValidationProperty -Object $entry -Name 'maximumIncompleteComponents')
            $reasonCode = [string](Get-StandardValidationProperty -Object $entry -Name 'reasonCode')
            $analyzerId = [string](Get-StandardValidationProperty -Object $entry -Name 'analyzerId')
            $allowedPatterns = Get-StandardValidationProperty -Object $entry -Name 'allowedComponentPatterns'
            $allowedOtherStatuses = Get-StandardValidationProperty -Object $entry -Name 'allowedNonBlockingAnalyzerStatuses'
            $expectedAnalyzerIdValues = Get-StandardValidationProperty -Object $entry -Name 'expectedAnalyzerIds'
            $expectedAnalyzerIds = @($expectedAnalyzerIdValues | Sort-Object)
            $expectedLimitations = @((Get-StandardValidationProperty -Object $entry -Name 'expectedLimitations') | ForEach-Object { [string]$_ })
            $scannerExecutionSuccessful = Get-StandardValidationProperty -Object $scanner -Name 'execution_successful'
            $scannerIsComplete = Get-StandardValidationProperty -Object $completeness -Name 'is_complete'
            $scannerCollectionsValid = $components -is [array] -and $exceptions -is [array] -and
                $scopeExclusions -is [array] -and $limitations -is [array] -and
                $analyzerStatuses -is [array] -and $issues -is [array] -and $suppressed -is [array]
            if (-not $scannerCollectionsValid) {
                [void]$reasons.Add('internal-continuation-scanner-report-invalid')
            }
            $components = @($components)
            $exceptions = @($exceptions)
            $scopeExclusions = @($scopeExclusions)
            $limitations = @($limitations)
            $analyzerStatuses = @($analyzerStatuses)
            $issues = @($issues)
            $suppressed = @($suppressed)
            [void]$scannerBindings.Add([pscustomobject][ordered]@{
                    skillId = $SkillId
                    path = [IO.Path]::GetFullPath($ScannerReportPath)
                    sha256 = $scannerReportSha256
                    expectedSource = [IO.Path]::GetFullPath($skillRoot)
                    reportedSource = [string](Get-StandardValidationProperty -Object $scannerSkill -Name 'source')
                })

            if ([string](Get-StandardValidationProperty -Object $scannerSkill -Name 'name') -cne $SkillId -or
                $scannerExecutionSuccessful -isnot [bool] -or -not [bool]$scannerExecutionSuccessful -or
                [string](Get-StandardValidationProperty -Object $scannerMetadata -Name 'skillspector_version') -cne
                    [string](Get-StandardValidationProperty -Object $entry -Name 'scannerVersion')) {
                [void]$reasons.Add('internal-continuation-scanner-identity-invalid')
            }
            if ([string](Get-StandardValidationProperty -Object $completeness -Name 'status') -cne 'partial' -or
                $scannerIsComplete -isnot [bool] -or [bool]$scannerIsComplete) {
                [void]$reasons.Add('internal-continuation-completeness-state-invalid')
            }
            if ($components.Count -ne $skillInventory.Count -or
                ($componentPaths -join "`n") -cne ($inventoryPaths -join "`n") -or
                $totalComponents -ne $components.Count) {
                [void]$reasons.Add('internal-continuation-component-inventory-invalid')
            }
            if ($scannedComponents -lt 1 -or $scannedComponents -ge $totalComponents -or
                $exceptions.Count -ne ($totalComponents - $scannedComponents) -or
                $exceptions.Count -gt $maximumIncomplete) {
                [void]$reasons.Add('internal-continuation-incomplete-count-invalid')
            }
            if ($scopeExclusions.Count -ne 0) { [void]$reasons.Add('internal-continuation-scope-exclusion-invalid') }
            if (-not (Test-StandardValidationIntegerRange -Value $findingsBeforeValue -Minimum 0 -Maximum ([decimal][int]::MaxValue)) -or
                -not (Test-StandardValidationIntegerRange -Value $findingsAfterValue -Minimum 0 -Maximum ([decimal][int]::MaxValue)) -or
                -not (Test-StandardValidationIntegerRange -Value $suppressedCountValue -Minimum 0 -Maximum 0) -or
                [int]$findingsBeforeValue -ne $issues.Count -or [int]$findingsAfterValue -ne $issues.Count -or $suppressed.Count -ne 0) {
                [void]$reasons.Add('internal-continuation-finding-counts-invalid')
            }
            foreach ($exception in $exceptions) {
                $path = ([string](Get-StandardValidationProperty -Object $exception -Name 'path')).Replace('\', '/')
                $exceptionAnalyzers = Get-StandardValidationProperty -Object $exception -Name 'analyzers'
                $pathAllowed = @($allowedPatterns | Where-Object { $path -clike [string]$_ }).Count -gt 0
                if ([string]::IsNullOrWhiteSpace($path) -or $path.StartsWith('/') -or $path.Contains('../') -or
                    $path -cnotin $componentPaths -or -not $pathAllowed -or
                    [string](Get-StandardValidationProperty -Object $exception -Name 'reason_code') -cne $reasonCode -or
                    $exceptionAnalyzers.Count -ne 1 -or [string]$exceptionAnalyzers[0] -cne $analyzerId) {
                    [void]$reasons.Add('internal-continuation-exception-scope-invalid')
                    break
                }
            }
            $exceptionPaths = @($exceptions | ForEach-Object { ([string](Get-StandardValidationProperty -Object $_ -Name 'path')).Replace('\', '/') })
            if (@($exceptionPaths | Sort-Object -Unique).Count -ne $exceptionPaths.Count) {
                [void]$reasons.Add('internal-continuation-exception-paths-not-unique')
            }
            $allowedFindings = Get-StandardValidationProperty -Object $entry -Name 'allowedFindings'
            $allowedFingerprints = @($allowedFindings | ForEach-Object { [string](Get-StandardValidationProperty -Object $_ -Name 'matchFingerprint') })
            if ([string](Get-StandardValidationProperty -Object $entry -Name 'findingDispositionMode') -cne 'central-exact-allowlist' -or
                @($allowedFingerprints | Sort-Object -Unique).Count -ne $allowedFingerprints.Count) {
                [void]$reasons.Add('internal-continuation-finding-policy-invalid')
            }
            foreach ($issue in $issues) {
                $fingerprint = [string](Get-StandardValidationProperty -Object $issue -Name 'match_fingerprint')
                $allowed = @($allowedFindings | Where-Object {
                    [string](Get-StandardValidationProperty -Object $_ -Name 'matchFingerprint') -ceq $fingerprint
                })
                if ($allowed.Count -ne 1) {
                    [void]$reasons.Add('internal-continuation-finding-not-allowed')
                    break
                }
                $disposition = $allowed[0]
                $targetPath = Get-StandardValidationProperty -Object $disposition -Name 'targetPath'
                $issueLocation = Get-StandardValidationProperty -Object $issue -Name 'location'
                $issueOccurrences = Get-StandardValidationProperty -Object $issue -Name 'occurrences'
                $issueLocationKey = & $getFindingLocationKey $issueLocation
                $occurrenceLocationKey = if ($issueOccurrences.Count -eq 1) { & $getFindingLocationKey $issueOccurrences[0] } else { $null }
                $allowedLocationKeys = @((Get-StandardValidationProperty -Object $disposition -Name 'allowedLocations') | ForEach-Object { & $getFindingLocationKey $_ })
                if ([string](Get-StandardValidationProperty -Object $issue -Name 'id') -cne [string](Get-StandardValidationProperty -Object $disposition -Name 'id') -or
                    [string](Get-StandardValidationProperty -Object $issue -Name 'category') -cne [string](Get-StandardValidationProperty -Object $disposition -Name 'category') -or
                    [string](Get-StandardValidationProperty -Object $issue -Name 'pattern') -cne [string](Get-StandardValidationProperty -Object $disposition -Name 'pattern') -or
                    [string](Get-StandardValidationProperty -Object $issue -Name 'severity') -cne [string](Get-StandardValidationProperty -Object $disposition -Name 'severity') -or
                    [string](Get-StandardValidationProperty -Object $issue -Name 'finding') -cne [string](Get-StandardValidationProperty -Object $disposition -Name 'finding')) {
                    [void]$reasons.Add('internal-continuation-finding-shape-invalid')
                    break
                }
                if ($null -eq $issueLocationKey -or $issueOccurrences.Count -ne 1 -or
                    $occurrenceLocationKey -cne $issueLocationKey -or $issueLocationKey -cnotin $allowedLocationKeys) {
                    [void]$reasons.Add('internal-continuation-finding-location-invalid')
                    break
                }
                if ($null -ne $targetPath) {
                    $issueEvidence = Get-StandardValidationProperty -Object $issue -Name 'evidence'
                    $issueReasons = Get-StandardValidationProperty -Object $issueEvidence -Name 'reasons'
                    if ([string](Get-StandardValidationProperty -Object $issueEvidence -Name 'target_path') -cne [string]$targetPath -or
                        [string](Get-StandardValidationProperty -Object $issueEvidence -Name 'target_disposition') -cne 'partial' -or
                        [string]$targetPath -cnotin $exceptionPaths -or $issueReasons.Count -ne 1) {
                        [void]$reasons.Add('internal-continuation-derived-finding-evidence-invalid')
                        break
                    }
                    foreach ($issueReason in $issueReasons) {
                        $issueAnalyzers = Get-StandardValidationProperty -Object $issueReason -Name 'analyzers'
                        if ([string](Get-StandardValidationProperty -Object $issueReason -Name 'reason_code') -cne $reasonCode -or
                            [string](Get-StandardValidationProperty -Object $issueReason -Name 'message') -cne [string](Get-StandardValidationProperty -Object $disposition -Name 'evidenceReasonMessage') -or
                            [string](Get-StandardValidationProperty -Object $issueReason -Name 'phase') -cne [string](Get-StandardValidationProperty -Object $disposition -Name 'evidencePhase') -or
                            $issueAnalyzers.Count -ne 1 -or [string]$issueAnalyzers[0] -cne $analyzerId) {
                            [void]$reasons.Add('internal-continuation-derived-finding-evidence-invalid')
                            break
                        }
                    }
                }
                else {
                    $issueEvidence = Get-StandardValidationProperty -Object $issue -Name 'evidence'
                    if ($null -eq $issueEvidence -or @($issueEvidence.PSObject.Properties).Count -ne 0) {
                        [void]$reasons.Add('internal-continuation-finding-evidence-invalid')
                        break
                    }
                }
            }
            foreach ($allowedFinding in $allowedFindings) {
                $allowedFingerprint = [string](Get-StandardValidationProperty -Object $allowedFinding -Name 'matchFingerprint')
                $expectedOccurrences = [int](Get-StandardValidationProperty -Object $allowedFinding -Name 'expectedOccurrences')
                $allowedLocationKeys = @((Get-StandardValidationProperty -Object $allowedFinding -Name 'allowedLocations') | ForEach-Object { & $getFindingLocationKey $_ } | Sort-Object)
                $observedIssues = @($issues | Where-Object { [string](Get-StandardValidationProperty -Object $_ -Name 'match_fingerprint') -ceq $allowedFingerprint })
                $observedLocationKeys = @($observedIssues | ForEach-Object { & $getFindingLocationKey (Get-StandardValidationProperty -Object $_ -Name 'location') } | Sort-Object)
                if ($expectedOccurrences -ne $allowedLocationKeys.Count -or $observedIssues.Count -ne $expectedOccurrences -or
                    ($observedLocationKeys -join "`n") -cne ($allowedLocationKeys -join "`n")) {
                    [void]$reasons.Add('internal-continuation-finding-occurrence-invalid')
                    break
                }
            }
            $actualAnalyzerIds = @($analyzerStatuses | ForEach-Object { [string](Get-StandardValidationProperty -Object $_ -Name 'analyzer_id') } | Sort-Object)
            if (($actualAnalyzerIds -join "`n") -cne ($expectedAnalyzerIds -join "`n")) {
                [void]$reasons.Add('internal-continuation-analyzer-inventory-invalid')
            }
            $approvedDegradedCount = 0
            foreach ($analyzerStatus in $analyzerStatuses) {
                $currentId = [string](Get-StandardValidationProperty -Object $analyzerStatus -Name 'analyzer_id')
                $currentStatus = [string](Get-StandardValidationProperty -Object $analyzerStatus -Name 'status')
                $counterValues = @('planned_work', 'completed', 'partial', 'skipped', 'failed', 'unaccounted' | ForEach-Object {
                        Get-StandardValidationProperty -Object $analyzerStatus -Name $_
                    })
                if (@($counterValues | Where-Object { -not (Test-StandardValidationIntegerRange -Value $_ -Minimum 0 -Maximum ([decimal][int]::MaxValue)) }).Count -ne 0) {
                    [void]$reasons.Add('internal-continuation-analyzer-counter-invalid')
                    continue
                }
                $plannedWork = [int]$counterValues[0]
                $completedWork = [int]$counterValues[1]
                $partialWork = [int]$counterValues[2]
                $skippedWork = [int]$counterValues[3]
                $failedWork = [int]$counterValues[4]
                $unaccountedWork = [int]$counterValues[5]
                if ($currentId -ceq $analyzerId -and $currentStatus -ceq 'degraded') {
                    $approvedDegradedCount++
                    if ($plannedWork -ne $totalComponents -or $completedWork -ne $scannedComponents -or
                        $partialWork -ne $exceptions.Count -or $skippedWork -ne 0 -or $failedWork -ne 0 -or $unaccountedWork -ne 0) {
                        [void]$reasons.Add('internal-continuation-approved-analyzer-counts-invalid')
                    }
                    continue
                }
                # Declared summary consistency only; this assessment never verifies
                # applicability or authorizes the declared workload.
                $completeCountsInvalid = $currentStatus -ceq 'completed' -and
                    ($plannedWork -lt 1 -or $completedWork -ne $plannedWork -or
                    $partialWork -ne 0 -or $skippedWork -ne 0 -or $failedWork -ne 0 -or $unaccountedWork -ne 0)
                $inactiveCountsInvalid = $currentStatus -in @('not_applicable', 'disabled') -and
                    ($plannedWork -ne 0 -or $completedWork -ne 0 -or $partialWork -ne 0 -or $skippedWork -ne 0 -or $failedWork -ne 0 -or $unaccountedWork -ne 0)
                if ($currentStatus -cnotin $allowedOtherStatuses -or $completeCountsInvalid -or $inactiveCountsInvalid) {
                    [void]$reasons.Add('internal-continuation-analyzer-status-invalid')
                    break
                }
            }
            if ($approvedDegradedCount -ne 1) { [void]$reasons.Add('internal-continuation-approved-analyzer-missing') }
            $actualLimitations = @($limitations | ForEach-Object { [string]$_ })
            if ($actualLimitations.Count -ne $expectedLimitations.Count -or
                ($actualLimitations -join "`n") -cne ($expectedLimitations -join "`n")) {
                [void]$reasons.Add('internal-continuation-limitation-invalid')
            }
        }
        catch { [void]$reasons.Add('internal-continuation-scanner-report-invalid') }

        $otherSkillIds = @($activeSkills | Where-Object { [string]$_ -cne $SkillId } | Sort-Object)
        if (@($OtherScannerReportPaths).Count -ne $otherSkillIds.Count) {
            [void]$reasons.Add('internal-continuation-other-skill-report-count-invalid')
        }
        else {
            $observedOtherSkillIds = New-Object 'System.Collections.Generic.List[string]'
            foreach ($otherScannerReportPath in @($OtherScannerReportPaths)) {
                try {
                    $otherSnapshot = Get-StandardValidationJsonSnapshot -Path $otherScannerReportPath -Context 'internal source continuation other Skill report'
                    $otherScannerReportSha256 += [string]$otherSnapshot.sha256
                    $otherReport = $otherSnapshot.value
                    $otherSkill = Get-StandardValidationProperty -Object $otherReport -Name 'skill'
                    $otherSkillId = [string](Get-StandardValidationProperty -Object $otherSkill -Name 'name')
                    [void]$observedOtherSkillIds.Add($otherSkillId)
                    if ($otherSkillId -cnotmatch '^[a-z0-9]+(?:-[a-z0-9]+)*$' -or $otherSkillId -cnotin $otherSkillIds) {
                        [void]$reasons.Add('internal-continuation-other-skill-id-invalid')
                        continue
                    }
                    $otherCompleteness = Get-StandardValidationProperty -Object $otherReport -Name 'analysis_completeness'
                    $otherMetadata = Get-StandardValidationProperty -Object $otherReport -Name 'metadata'
                    $otherComponents = Get-StandardValidationProperty -Object $otherReport -Name 'components'
                    $otherIssues = Get-StandardValidationProperty -Object $otherReport -Name 'issues'
                    $otherSuppressed = Get-StandardValidationProperty -Object $otherReport -Name 'suppressed'
                    $otherSuppressedCount = Get-StandardValidationProperty -Object $otherReport -Name 'suppressed_count'
                    $otherFindingsBefore = Get-StandardValidationProperty -Object $otherCompleteness -Name 'findings_before_filtering'
                    $otherFindingsAfter = Get-StandardValidationProperty -Object $otherCompleteness -Name 'findings_after_filtering'
                    $otherExceptions = Get-StandardValidationProperty -Object $otherCompleteness -Name 'ledger_exceptions'
                    $otherExclusions = Get-StandardValidationProperty -Object $otherCompleteness -Name 'scope_exclusions'
                    $otherLimitations = Get-StandardValidationProperty -Object $otherCompleteness -Name 'limitations'
                    $otherAnalyzerStatuses = Get-StandardValidationProperty -Object $otherCompleteness -Name 'analyzer_statuses'
                    $otherRoot = Join-Path $CandidateRoot "skills/$otherSkillId"
                    $otherInventory = Get-StandardValidationInventory -Root $otherRoot -Context "internal source continuation $otherSkillId"
                    $otherComponentPaths = @($otherComponents | ForEach-Object { ([string](Get-StandardValidationProperty -Object $_ -Name 'path')).Replace('\', '/') } | Sort-Object)
                    $otherInventoryPaths = @($otherInventory | ForEach-Object { ([string]$_.path).Replace('\', '/') } | Sort-Object)
                    $otherAnalyzerIds = @($otherAnalyzerStatuses | ForEach-Object { [string](Get-StandardValidationProperty -Object $_ -Name 'analyzer_id') } | Sort-Object)
                    $otherExecutionSuccessful = Get-StandardValidationProperty -Object $otherReport -Name 'execution_successful'
                    $otherIsComplete = Get-StandardValidationProperty -Object $otherCompleteness -Name 'is_complete'
                    $otherCollectionsValid = $otherComponents -is [array] -and $otherIssues -is [array] -and
                        $otherSuppressed -is [array] -and $otherExceptions -is [array] -and
                        $otherExclusions -is [array] -and $otherLimitations -is [array] -and
                        $otherAnalyzerStatuses -is [array]
                    $otherComponents = @($otherComponents)
                    $otherIssues = @($otherIssues)
                    $otherSuppressed = @($otherSuppressed)
                    $otherExceptions = @($otherExceptions)
                    $otherExclusions = @($otherExclusions)
                    $otherLimitations = @($otherLimitations)
                    $otherAnalyzerStatuses = @($otherAnalyzerStatuses)
                    [void]$scannerBindings.Add([pscustomobject][ordered]@{
                            skillId = $otherSkillId
                            path = [IO.Path]::GetFullPath($otherScannerReportPath)
                            sha256 = [string]$otherSnapshot.sha256
                            expectedSource = [IO.Path]::GetFullPath($otherRoot)
                            reportedSource = [string](Get-StandardValidationProperty -Object $otherSkill -Name 'source')
                        })
                    $otherAnalyzerStateInvalid = $false
                    foreach ($otherAnalyzerStatus in $otherAnalyzerStatuses) {
                        $otherStatus = [string](Get-StandardValidationProperty -Object $otherAnalyzerStatus -Name 'status')
                        $otherCounterValues = @('planned_work', 'completed', 'partial', 'skipped', 'failed', 'unaccounted' | ForEach-Object {
                                Get-StandardValidationProperty -Object $otherAnalyzerStatus -Name $_
                            })
                        if (@($otherCounterValues | Where-Object { -not (Test-StandardValidationIntegerRange -Value $_ -Minimum 0 -Maximum ([decimal][int]::MaxValue)) }).Count -ne 0) {
                            $otherAnalyzerStateInvalid = $true
                            break
                        }
                        $otherPlanned = [int]$otherCounterValues[0]
                        $otherCompleted = [int]$otherCounterValues[1]
                        $otherPartial = [int]$otherCounterValues[2]
                        $otherSkipped = [int]$otherCounterValues[3]
                        $otherFailed = [int]$otherCounterValues[4]
                        $otherUnaccounted = [int]$otherCounterValues[5]
                        # Other active Skills receive the same summary checks;
                        # applicability remains explicitly unverified.
                        if ($otherStatus -cnotin $allowedOtherStatuses -or
                            ($otherStatus -ceq 'completed' -and ($otherPlanned -lt 1 -or $otherCompleted -ne $otherPlanned -or $otherPartial -ne 0 -or $otherSkipped -ne 0 -or $otherFailed -ne 0 -or $otherUnaccounted -ne 0)) -or
                            ($otherStatus -in @('not_applicable', 'disabled') -and ($otherPlanned -ne 0 -or $otherCompleted -ne 0 -or $otherPartial -ne 0 -or $otherSkipped -ne 0 -or $otherFailed -ne 0 -or $otherUnaccounted -ne 0))) {
                            $otherAnalyzerStateInvalid = $true
                            break
                        }
                    }
                    if (-not $otherCollectionsValid -or $otherSkillId -cnotin $otherSkillIds -or
                        $otherExecutionSuccessful -isnot [bool] -or -not [bool]$otherExecutionSuccessful -or
                        [string](Get-StandardValidationProperty -Object $otherMetadata -Name 'skillspector_version') -cne
                            [string](Get-StandardValidationProperty -Object $entry -Name 'scannerVersion') -or
                        [string](Get-StandardValidationProperty -Object $otherCompleteness -Name 'status') -cne 'complete' -or
                        $otherIsComplete -isnot [bool] -or -not [bool]$otherIsComplete -or
                        [int](Get-StandardValidationProperty -Object $otherCompleteness -Name 'total_components') -ne $otherInventory.Count -or
                        [int](Get-StandardValidationProperty -Object $otherCompleteness -Name 'scanned_components') -ne $otherInventory.Count -or
                        $otherComponents.Count -ne $otherInventory.Count -or
                        ($otherComponentPaths -join "`n") -cne ($otherInventoryPaths -join "`n") -or
                        ($otherAnalyzerIds -join "`n") -cne ($expectedAnalyzerIds -join "`n") -or $otherAnalyzerStateInvalid -or
                        $otherIssues.Count -ne 0 -or $otherSuppressed.Count -ne 0 -or
                        -not (Test-StandardValidationIntegerRange -Value $otherSuppressedCount -Minimum 0 -Maximum 0) -or
                        -not (Test-StandardValidationIntegerRange -Value $otherFindingsBefore -Minimum 0 -Maximum 0) -or
                        -not (Test-StandardValidationIntegerRange -Value $otherFindingsAfter -Minimum 0 -Maximum 0) -or
                        $otherExceptions.Count -ne 0 -or
                        $otherExclusions.Count -ne 0 -or $otherLimitations.Count -ne 0) {
                        [void]$reasons.Add('internal-continuation-other-skill-report-invalid')
                    }
                }
                catch { [void]$reasons.Add('internal-continuation-other-skill-report-invalid') }
            }
            if ((@($observedOtherSkillIds | Sort-Object -Unique) -join "`n") -cne ($otherSkillIds -join "`n")) {
                [void]$reasons.Add('internal-continuation-other-skill-set-invalid')
            }
        }

        if (-not (Test-StandardValidationInternalContinuationScannerBinding `
                -Report $Report `
                -CandidateId $candidateId `
                -ActiveSkills @($activeSkills) `
                -ScannerBindings @($scannerBindings.ToArray()))) {
            [void]$reasons.Add('internal-continuation-scanner-candidate-binding-invalid')
        }

        try {
            $testSnapshot = Get-StandardValidationJsonSnapshot -Path $RepositoryTestEvidencePath -Context 'internal source continuation repository tests'
            $repositoryTestEvidenceSha256 = [string]$testSnapshot.sha256
            $testEvidence = $testSnapshot.value
            try {
                [void](Assert-StandardValidationInternalContinuationRepositoryTestEvidence `
                        -Report $Report `
                        -Evidence $testEvidence `
                        -PolicyEntry $entry `
                        -CandidateId $candidateId `
                        -SourceRevision $sourceRevision `
                        -ContentSha256 $declaredContentSha256)
            }
            catch { [void]$reasons.Add('internal-continuation-repository-test-process-evidence-invalid') }
        }
        catch { [void]$reasons.Add('internal-continuation-repository-test-evidence-invalid') }
    }

    $uniqueFailureReasons = @($reasons.ToArray() | Select-Object -Unique)
    $uniqueOtherScannerReportSha256 = @($otherScannerReportSha256 | Select-Object -Unique)
    return [ordered]@{
        schemaVersion = 1
        contract = 'internal-source-review-assessment-v1'
        status = if ($uniqueFailureReasons.Count -eq 0) { 'consistent' } else { 'inconsistent' }
        publishable = $false
        assessmentKind = 'evidence-consistency-only'
        applicabilityStatus = 'not-verified'
        executionProvenanceStatus = 'not-verified'
        authorizationGranted = $false
        authorizedOperations = @()
        sourceRepository = $sourceRepository
        skillId = $SkillId
        sourceRevision = $sourceRevision
        candidateId = $candidateId
        contentSha256 = $candidateContentSha256
        policySha256 = $policySha256
        scannerReportSha256 = $scannerReportSha256
        otherScannerReportSha256 = @($uniqueOtherScannerReportSha256)
        repositoryTestEvidenceSha256 = $repositoryTestEvidenceSha256
        canonicalState = [string](Get-StandardValidationProperty -Object $Report -Name 'state')
        canonicalExitCode = if (Test-StandardValidationIntegerRange -Value $canonicalExitCodeValue -Minimum ([decimal][int]::MinValue) -Maximum ([decimal][int]::MaxValue)) { [int]$canonicalExitCodeValue } else { -1 }
        forbiddenOperations = @('source-merge', 'release', 'install', 'publish', 'catalog-adoption')
        releaseEligible = $false
        failureReasons = @($uniqueFailureReasons)
    }
}

function Resolve-StandardValidationInternalSkillUse {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string] $SkillRoot,
        [Parameter(Mandatory = $true)][string] $SourceRepository,
        [Parameter(Mandatory = $true)][string] $SourceRevision,
        [Parameter(Mandatory = $true)][string] $SkillId,
        [Parameter(Mandatory = $true)][string] $Purpose,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]] $ExpectedAuthorityFiles,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]] $ToolInventory
    )

    # Pins and frozen tool identities come from the protected consumer reader,
    # after its normal authority acquisition. They are not candidate input or a
    # substitute for that reader's immutable archive verification.
    $required = @('scripts/Invoke-StandardValidation.ps1',
        'docs/standards/internal-source-continuation.json',
        'docs/standards/schemas/internal-source-continuation-v1.schema.json')
    $pins = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
    foreach ($file in $ExpectedAuthorityFiles) {
        $path = [string](Get-StandardValidationRequiredProperty -Object $file -Name 'path' -Context 'internal use authority pin')
        $hash = [string](Get-StandardValidationRequiredProperty -Object $file -Name 'sha256' -Context 'internal use authority pin')
        Assert-StandardValidationSafeRelativePath -Value $path -Context 'internal use authority member'
        Assert-StandardValidationSha256 -Value $hash -Context 'internal use authority hash'
        if ($pins.ContainsKey($path)) { throw 'BLOCKED|Duplicate internal use authority member.' }
        $pins.Add($path, $hash)
    }
    foreach ($path in $required) {
        if (-not $pins.ContainsKey($path)) { throw "BLOCKED|Missing internal use authority member: $path" }
        $full = Join-Path $script:StandardValidationRepositoryRoot $path
        Assert-StandardValidationRegularFile -Path $full -Context 'internal use authority member'
        if ((Get-StandardValidationFileSha256 -Path $full -Context 'internal use authority member') -cne $pins[$path]) {
            throw "BLOCKED|Internal use authority member drifted: $path"
        }
    }
    $policyPath = Join-Path $script:StandardValidationRepositoryRoot $required[1]
    $schemaPath = Join-Path $script:StandardValidationRepositoryRoot $required[2]
    $snapshot = Get-StandardValidationJsonSnapshot -Path $policyPath -Context 'internal use registry'
    if ($snapshot.sha256 -cne $pins[$required[1]] -or
        -not ([Text.Encoding]::UTF8.GetString($snapshot.bytes) | Test-Json -SchemaFile $schemaPath -ErrorAction Stop)) {
        throw 'BLOCKED|Internal use registry is invalid or changed.'
    }
    $approvals = Get-StandardValidationProperty -Object $snapshot.value -Name 'internalUseApprovals'
    if ($approvals -isnot [array]) { throw 'BLOCKED|No internal use approvals are registered.' }
    Assert-StandardValidationRevision -Value $SourceRevision -Context 'internal use current source revision'
    $inventory = Get-StandardValidationInventory -Root $SkillRoot -Context 'internal use Skill package'
    $content = Get-StandardValidationInventorySha256 -Inventory $inventory
    $keys = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach ($approval in $approvals) {
        $key = "$($approval.sourceRepository)`n$($approval.skillId)`n$($approval.contentSha256)"
        if (-not $keys.Add($key)) { throw 'BLOCKED|Duplicate internal use approval identity.' }
    }
    $matchingApprovals = @($approvals | Where-Object {
        $_.sourceRepository -ceq $SourceRepository -and $_.skillId -ceq $SkillId -and $_.contentSha256 -ceq $content
    })
    if ($matchingApprovals.Count -ne 1) { throw 'BLOCKED|Exact internal Skill/content identity is not registered.' }
    $approval = $matchingApprovals[0]
    if ($approval.status -cne 'approved' -or $approval.review.decision -cne 'approved-internal-use') {
        throw 'BLOCKED|Internal use approval is revoked or not approved.'
    }
    $expires = [DateTimeOffset]::ParseExact($approval.review.expiresAt, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal)
    $reviewed = [DateTimeOffset]::ParseExact($approval.review.reviewedAt, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal)
    if ($reviewed -gt [DateTimeOffset]::UtcNow -or $expires -le $reviewed -or [DateTimeOffset]::UtcNow -ge $expires) {
        throw 'BLOCKED|Internal use approval dates are invalid or expired.'
    }
    if ($approval.permittedUses -cnotcontains $Purpose) { throw 'BLOCKED|Requested internal use is not approved.' }
    if ($content -cne $approval.contentSha256 -or $inventory.Count -ne $approval.files.Count -or
        (Get-StandardValidationSelectedFilesSha256 -Files $approval.files) -cne $content) {
        throw 'BLOCKED|Internal Skill package inventory/content drifted.'
    }
    $tools = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    $toolPaths = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
    foreach ($tool in $ToolInventory) {
        Assert-StandardValidationExactPropertySet -Object $tool -Expected @('id', 'version', 'path', 'sha256') -Context 'internal use frozen tool'
        $id = [string]$tool.id
        if ($tools.ContainsKey($id)) { throw 'BLOCKED|Duplicate internal use tool.' }
        Assert-StandardValidationSha256 -Value ([string]$tool.sha256) -Context 'internal use tool hash'
        $resolvedToolPath = Resolve-StandardValidationInternalUseToolPath -Path ([string]$tool.path) -Context 'internal use tool'
        if ((Get-StandardValidationFileSha256 -Path $resolvedToolPath -Context 'internal use tool') -cne [string]$tool.sha256) {
            throw 'BLOCKED|Internal use tool bytes drifted.'
        }
        $tools.Add($id, $tool)
        $toolPaths.Add($id, $resolvedToolPath)
    }
    foreach ($requirement in $approval.requiredTools) {
        if (-not $tools.ContainsKey([string]$requirement.id)) { throw "BLOCKED|Required internal use tool is missing: $($requirement.id)" }
        $tool = $tools[[string]$requirement.id]
        $version = $null
        if (-not [version]::TryParse([string]$tool.version, [ref]$version) -or $version -lt [version]$requirement.minimumVersion) {
            throw "BLOCKED|Required internal use tool version is invalid: $($requirement.id)"
        }
    }
    # Approval is a decision over these bytes. It neither executes the package
    # nor turns an active scanner finding into a clean canonical result.
    foreach ($path in $required) {
        if ((Get-StandardValidationFileSha256 -Path (Join-Path $script:StandardValidationRepositoryRoot $path) -Context 'internal use final authority binding') -cne $pins[$path]) {
            throw 'BLOCKED|Internal use authority changed during evaluation.'
        }
    }
    $finalInventory = Get-StandardValidationInventory -Root $SkillRoot -Context 'internal use final Skill package'
    if ($finalInventory.Count -ne $inventory.Count -or
        (Get-StandardValidationInventorySha256 -Inventory $finalInventory) -cne $content) {
        throw 'BLOCKED|Internal Skill package changed during evaluation.'
    }
    foreach ($requirement in $approval.requiredTools) {
        $tool = $tools[[string]$requirement.id]
        $finalToolPath = Resolve-StandardValidationInternalUseToolPath -Path ([string]$tool.path) -Context 'internal use final tool'
        if ($finalToolPath -cne $toolPaths[[string]$requirement.id] -or
            (Get-StandardValidationFileSha256 -Path $finalToolPath -Context 'internal use final tool') -cne [string]$tool.sha256) {
            throw 'BLOCKED|Internal use tool changed during evaluation.'
        }
    }
    return [ordered]@{
        schemaVersion = 1
        contract = 'internal-skill-use-decision-v1'
        status = 'approved'
        approvalId = [string]$approval.id
        sourceRepository = $SourceRepository
        sourceRevision = $SourceRevision
        reviewedSourceRevision = [string]$approval.sourceRevision
        skillId = $SkillId
        contentSha256 = $content
        policySha256 = [string]$snapshot.sha256
        authorizationGranted = $true
        authorizedOperations = @($Purpose)
        requiredTools = @($approval.requiredTools)
        retainedFindings = @($approval.retainedFindings)
        conditions = @($approval.conditions)
        hostToolPreauthorization = $false
        requiresExactTargetActionAuthorization = $true
        releaseEligible = $false
    }
}

function Test-StandardValidationCanonicalSeverity {
    param([AllowNull()] $Severity)

    if ($Severity -isnot [string]) { return $false }
    foreach ($allowedSeverity in @('critical', 'high', 'medium', 'low', 'informational')) {
        if ([string]::Equals([string]$Severity, $allowedSeverity, [StringComparison]::Ordinal)) { return $true }
    }
    return $false
}

function Assert-StandardValidationFindings {
    param([Parameter(Mandatory = $true)] $Envelope, [Parameter(Mandatory = $true)][string] $Context)

    $findings = Get-StandardValidationProperty -Object $Envelope -Name 'findings'
    $requiresHuman = $false
    if ($null -eq $findings) { return $requiresHuman }
    if ($findings -isnot [array]) { throw "FAILED|$Context findings are not an array." }
    foreach ($finding in @($findings)) {
        $severityValue = Get-StandardValidationProperty -Object $finding -Name 'severity'
        if (-not (Test-StandardValidationCanonicalSeverity -Severity $severityValue)) {
            $severity = [string]$severityValue
            throw "FAILED|$Context contains an unknown severity '$severity'."
        }
        $severity = [string]$severityValue
        if ([string]::Equals($severity, 'critical', [StringComparison]::Ordinal) -or
            [string]::Equals($severity, 'high', [StringComparison]::Ordinal)) {
            throw "FAILED|$Context contains a $severity finding."
        }
        if ([string]::Equals($severity, 'medium', [StringComparison]::Ordinal)) { $requiresHuman = $true }
    }
    return $requiresHuman
}

function Assert-StandardValidationStaticExceptions {
    param(
        [Parameter(Mandatory)] $Envelope,
        [Parameter(Mandatory)][string] $SnapshotRoot,
        [Parameter(Mandatory)][string[]] $ActiveSkills,
        [Parameter(Mandatory)][AllowEmptyString()][string] $ScannerVersion,
        [Parameter(Mandatory)][string] $Context
    )

    $suppressed = Get-StandardValidationProperty -Object $Envelope -Name 'suppressedFindings'
    if ($null -eq $suppressed) { return 0 }
    if ($suppressed -isnot [array]) { throw "FAILED|$Context suppressedFindings are not an array." }
    if ($suppressed.Count -eq 0) { return 0 }
    foreach ($finding in $suppressed) {
        Assert-StandardValidationExactPropertySet -Object $finding `
            -Expected @('skillId','ruleId','severity','file','line','suppressionReason') -Context "$Context suppressed finding"
        foreach ($field in @('skillId','ruleId','severity','file','suppressionReason')) {
            $value = Get-StandardValidationProperty -Object $finding -Name $field
            if ($value -isnot [string] -or [string]::IsNullOrWhiteSpace($value)) { throw "FAILED|$Context suppressed finding requires a nonempty string $field." }
        }
        if (($finding.line -isnot [int] -and $finding.line -isnot [long]) -or [long]$finding.line -lt 1) {
            throw "FAILED|$Context suppressed finding requires a positive integer line."
        }
        if (-not (Test-StandardValidationCanonicalSeverity -Severity $finding.severity)) { throw "FAILED|$Context suppressed finding contains an unknown severity '$($finding.severity)'." }
        if ($finding.severity -ceq 'critical' -or $finding.severity -ceq 'high') { throw "FAILED|$Context suppressed a $($finding.severity) finding." }
    }

    function Assert-StaticExceptionStrings($Object, [string[]] $Fields, [string] $Label) {
        foreach ($field in $Fields) {
            $value = Get-StandardValidationProperty -Object $Object -Name $field
            if ($value -isnot [string] -or [string]::IsNullOrWhiteSpace($value)) { throw "$Label requires a nonempty string $field." }
        }
    }
    function Read-StaticExceptionJson([string] $RelativePath, [string] $Label) {
        Assert-StandardValidationSafeRelativePath -Value $RelativePath -Context $Label
        $full = Assert-StandardValidationCanonicalRootPath -Path (Join-Path $SnapshotRoot $RelativePath) -Context $Label
        if (-not (Test-StandardValidationPathWithin -Path $full -Root $SnapshotRoot)) { throw "$Label is outside the snapshot." }
        Assert-StandardValidationRegularFile -Path $full -Context $Label
        return (Get-StandardValidationJsonSnapshot -Path $full -Context $Label -PreserveDateStrings).value
    }

    try {
        $registryRelative = 'config/skillspector-exceptions.json'
        # Inspect ancestors before testing existence or opening any approval file.
        $registryPath = Assert-StandardValidationCanonicalRootPath -Path (Join-Path $SnapshotRoot $registryRelative) -Context 'static exception registry'
        if (-not (Test-Path -LiteralPath $registryPath -PathType Leaf)) { throw 'reports suppressed findings without a human-approved exception registry.' }
        $registry = Read-StaticExceptionJson -RelativePath $registryRelative -Label 'static exception registry'
        if (-not (Test-StandardValidationIntegerRange -Value $registry.schemaVersion -Minimum 1 -Maximum 1)) { throw 'exception registry schemaVersion must be integer 1.' }
        if ($registry.contract -isnot [string] -or -not [string]::Equals($registry.contract, 'skillspector-human-approved-exceptions-v1', [StringComparison]::Ordinal)) { throw 'exception registry contract is unsupported.' }
        Assert-StaticExceptionStrings -Object $registry.scanner -Fields @('package','fingerprintSchema','version') -Label 'exception registry scanner'
        if (-not [string]::Equals($registry.scanner.package, 'skillspector', [StringComparison]::Ordinal)) { throw 'exception registry scanner.package is unsupported.' }
        if (-not [string]::Equals($registry.scanner.fingerprintSchema, 'skillspector-finding-fingerprint-v2', [StringComparison]::Ordinal)) { throw 'exception registry scanner.fingerprintSchema is unsupported.' }
        if ($registry.scanner.version -isnot [string] -or -not [string]::Equals($registry.scanner.version, $ScannerVersion, [StringComparison]::Ordinal)) { throw 'exception registry scanner.version differs from the frozen scanner.' }
        Assert-StaticExceptionStrings -Object $registry.approval -Fields @('approver','approvedOn','tracking') -Label 'exception registry approval'
        $expiry = [datetime]::MinValue
        if ($registry.review.expiresOn -isnot [string] -or
            -not [datetime]::TryParseExact($registry.review.expiresOn, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$expiry)) { throw 'exception registry review.expiresOn must be yyyy-MM-dd.' }
        if ($expiry.Date -lt [datetime]::UtcNow.Date) { throw 'exception registry review.expiresOn is expired.' }
        if ($registry.baselines -isnot [array] -or $registry.baselines.Count -eq 0) { throw 'exception registry baselines must be a nonempty array.' }
        $active = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
        foreach ($skillId in $ActiveSkills) { [void]$active.Add($skillId) }
        $skills = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
        $fingerprints = New-Object 'System.Collections.Generic.List[object]'
        foreach ($binding in $registry.baselines) {
            Assert-StaticExceptionStrings -Object $binding -Fields @('skillId','path') -Label 'baseline binding'
            if (-not $active.Contains($binding.skillId) -or -not $skills.Add($binding.skillId)) { throw 'baseline skillId must be active and unique.' }
            $expectedPath = "config/skillspector-exceptions/$($binding.skillId).baseline.json"
            if (-not [string]::Equals($binding.path, $expectedPath, [StringComparison]::Ordinal)) { throw 'baseline path must match config/skillspector-exceptions/<skillId>.baseline.json.' }
            $baseline = Read-StaticExceptionJson -RelativePath $binding.path -Label 'static exception baseline'
            if (-not (Test-StandardValidationIntegerRange -Value $baseline.version -Minimum 2 -Maximum 2)) { throw 'baseline version must be integer 2.' }
            if ($baseline.scanner_version -isnot [string] -or -not [string]::Equals($baseline.scanner_version, $ScannerVersion, [StringComparison]::Ordinal)) { throw 'baseline scanner_version differs from the frozen scanner.' }
            if ($baseline.rules -isnot [array] -or $baseline.rules.Count -ne 0) { throw 'baseline rules must be an empty array.' }
            if ($baseline.fingerprints -isnot [array] -or $baseline.fingerprints.Count -eq 0) { throw 'baseline fingerprints must be a nonempty array.' }
            $hashes = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
            $reasons = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
            foreach ($fingerprint in $baseline.fingerprints) {
                Assert-StaticExceptionStrings -Object $fingerprint -Fields @('hash','rule_id','file','reason') -Label 'baseline fingerprint'
                if ($fingerprint.hash -cnotmatch '^sha256:[0-9a-f]{64}$' -or -not $hashes.Add($fingerprint.hash) -or -not $reasons.Add($fingerprint.reason)) { throw 'baseline fingerprint hash or reason is invalid or duplicated.' }
                $fingerprints.Add([pscustomobject]@{skillId=$binding.skillId;value=$fingerprint})
            }
        }
        if ($registry.exceptions -isnot [array]) { throw 'exception registry exceptions must be an array.' }
        $exceptionHashes = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
        foreach ($exception in $registry.exceptions) {
            Assert-StaticExceptionStrings -Object $exception -Fields @('fingerprint','skillId','ruleId','file','exceptionId','necessity','riskAssessment','compensatingControls','owner','approvedOn','severity') -Label 'registry exception'
            if (-not ([string]::Equals($exception.severity, 'MEDIUM', [StringComparison]::Ordinal) -or [string]::Equals($exception.severity, 'LOW', [StringComparison]::Ordinal))) { throw 'registry exception severity must be MEDIUM or LOW.' }
            $matchingFingerprints = @($fingerprints | Where-Object { [string]::Equals($_.value.hash, $exception.fingerprint, [StringComparison]::Ordinal) })
            if ($matchingFingerprints.Count -ne 1 -or -not $exceptionHashes.Add($exception.fingerprint)) { throw 'registry exceptions and baseline fingerprints must be one-to-one.' }
            $match = $matchingFingerprints[0]
            if (-not [string]::Equals($match.skillId, $exception.skillId, [StringComparison]::Ordinal) -or
                -not [string]::Equals($match.value.rule_id, $exception.ruleId, [StringComparison]::Ordinal) -or
                -not [string]::Equals($match.value.file, $exception.file, [StringComparison]::Ordinal)) { throw 'registry exception skillId, ruleId or file differs from its baseline fingerprint.' }
        }
        if ($exceptionHashes.Count -ne $fingerprints.Count) { throw 'registry exceptions and baseline fingerprints must be one-to-one.' }
        foreach ($finding in $suppressed) {
            $matchingFingerprints = @($fingerprints | Where-Object {
                [string]::Equals($_.skillId, $finding.skillId, [StringComparison]::Ordinal) -and
                [string]::Equals($_.value.reason, $finding.suppressionReason, [StringComparison]::Ordinal) -and
                [string]::Equals($_.value.rule_id, $finding.ruleId, [StringComparison]::Ordinal) -and
                [string]::Equals($_.value.file, $finding.file, [StringComparison]::Ordinal)
            })
            if ($matchingFingerprints.Count -ne 1) { throw 'suppressed a finding that is not in the approved baseline.' }
        }
    }
    catch { throw "BLOCKED|$Context $($_.Exception.Message)" }
    return [int]$suppressed.Count
}

function Get-StandardValidationSemanticRequirement {
    param([Parameter(Mandatory = $true)] $Envelope, [Parameter(Mandatory = $true)][string] $Context)

    $value = Get-StandardValidationProperty -Object $Envelope -Name 'semanticRequired'
    if ($null -eq $value) { return $false }
    if ($value -isnot [bool]) { throw "FAILED|$Context semanticRequired must be a typed boolean when present." }
    return [bool]$value
}

function Convert-StandardValidationValueToCanonicalJson {
    param(
        [AllowNull()] $Value,
        [Parameter(Mandatory = $true)][string] $Context
    )

    if ($null -eq $Value) { return 'null' }
    if ($Value -is [string]) {
        return ConvertTo-Json -InputObject ([string]$Value) -Compress -Depth 5
    }
    if ($Value -is [bool]) { return ([bool]$Value).ToString().ToLowerInvariant() }
    if ($Value -is [byte] -or $Value -is [sbyte] -or $Value -is [int16] -or $Value -is [uint16] -or
        $Value -is [int32] -or $Value -is [uint32] -or $Value -is [int64] -or $Value -is [uint64]) {
        return [Convert]::ToString($Value, [Globalization.CultureInfo]::InvariantCulture)
    }
    if ($Value -is [decimal]) {
        return ([decimal]$Value).ToString('G29', [Globalization.CultureInfo]::InvariantCulture)
    }
    if ($Value -is [single] -or $Value -is [double]) {
        $number = [double]$Value
        if ([double]::IsNaN($number) -or [double]::IsInfinity($number)) {
            throw "BLOCKED|$Context contains a non-finite JSON number."
        }
        return $number.ToString('R', [Globalization.CultureInfo]::InvariantCulture)
    }
    if ($Value -is [array]) {
        $items = @()
        foreach ($item in @($Value)) {
            $items += Convert-StandardValidationValueToCanonicalJson -Value $item -Context $Context
        }
        return '[' + ($items -join ',') + ']'
    }

    $propertyNames = New-Object 'System.Collections.Generic.List[string]'
    $propertyValues = @{}
    if ($Value -is [System.Collections.IDictionary]) {
        foreach ($key in @($Value.Keys)) {
            $name = [string]$key
            if ([string]::IsNullOrWhiteSpace($name) -or $name -match '[\x00-\x1F\x7F]') {
                throw "BLOCKED|$Context contains an invalid JSON property name."
            }
            $propertyValues[$name] = $Value[$key]
            [void]$propertyNames.Add($name)
        }
    }
    elseif ($null -ne $Value.PSObject) {
        foreach ($property in @($Value.PSObject.Properties)) {
            $name = [string]$property.Name
            if ([string]::IsNullOrWhiteSpace($name) -or $name -match '[\x00-\x1F\x7F]') {
                throw "BLOCKED|$Context contains an invalid JSON property name."
            }
            $propertyValues[$name] = $property.Value
            [void]$propertyNames.Add($name)
        }
    }
    else {
        throw "BLOCKED|$Context contains a value that is not representable as JSON."
    }

    $orderedNames = New-Object 'System.Collections.Generic.List[string]'
    foreach ($name in $propertyNames) {
        $insertAt = 0
        while ($insertAt -lt $orderedNames.Count -and
            [string]::Compare($orderedNames[$insertAt], $name, [StringComparison]::Ordinal) -lt 0) {
            $insertAt++
        }
        [void]$orderedNames.Insert($insertAt, $name)
    }
    $parts = @()
    foreach ($name in $orderedNames) {
        $encodedName = ConvertTo-Json -InputObject $name -Compress -Depth 5
        $parts += "$encodedName`:$((Convert-StandardValidationValueToCanonicalJson -Value $propertyValues[$name] -Context $Context))"
    }
    return '{' + ($parts -join ',') + '}'
}

function Convert-StandardValidationAiReviewArrayToCanonicalJson {
    param(
        [Parameter(Mandatory = $true)] $Value,
        [Parameter(Mandatory = $true)][string] $Context
    )

    if ($Value -isnot [array]) { throw "BLOCKED|$Context must be an array." }
    return Convert-StandardValidationValueToCanonicalJson -Value $Value -Context $Context
}

function Assert-StandardValidationAiReviewEvidence {
    param(
        [Parameter(Mandatory = $true)] $Evidence,
        [Parameter(Mandatory = $true)][string] $CandidateId,
        [Parameter(Mandatory = $true)][string] $TrustAnchorRoot,
        [Parameter(Mandatory = $true)][string] $Context
    )

    Assert-StandardValidationExactPropertySet -Object $Evidence -Expected @(
        'schemaVersion', 'evidenceType', 'candidateId', 'status', 'decision',
        'reviewedCandidate', 'reviewFindings', 'findingDisposition',
        'reviewFindingsSha256', 'findingDispositionSha256', 'attestation'
    ) -Context $Context
    $schemaVersion = Get-StandardValidationRequiredProperty -Object $Evidence -Name 'schemaVersion' -Context $Context
    $evidenceType = Get-StandardValidationRequiredProperty -Object $Evidence -Name 'evidenceType' -Context $Context
    $evidenceCandidate = Get-StandardValidationRequiredProperty -Object $Evidence -Name 'candidateId' -Context $Context
    $status = Get-StandardValidationRequiredProperty -Object $Evidence -Name 'status' -Context $Context
    $decision = Get-StandardValidationRequiredProperty -Object $Evidence -Name 'decision' -Context $Context
    $reviewedCandidate = Get-StandardValidationRequiredProperty -Object $Evidence -Name 'reviewedCandidate' -Context $Context
    if (($schemaVersion -isnot [int] -and $schemaVersion -isnot [long]) -or [int64]$schemaVersion -ne 1 -or
        $evidenceType -isnot [string] -or [string]$evidenceType -cne 'ai-review' -or
        $evidenceCandidate -isnot [string] -or [string]$evidenceCandidate -cne $CandidateId -or
        $status -isnot [string] -or [string]$status -cne 'passed' -or
        $decision -isnot [string] -or [string]$decision -cne 'PASS' -or
        $reviewedCandidate -isnot [string] -or [string]$reviewedCandidate -cne $CandidateId) {
        throw "BLOCKED|$Context must report a typed PASS decision for this reviewed candidate."
    }
    $reviewFindings = Get-StandardValidationRequiredProperty -Object $Evidence -Name 'reviewFindings' -Context $Context
    $findingDisposition = Get-StandardValidationRequiredProperty -Object $Evidence -Name 'findingDisposition' -Context $Context
    if ($reviewFindings -isnot [array] -or $findingDisposition -isnot [array]) {
        throw "BLOCKED|$Context reviewFindings and findingDisposition must both be arrays."
    }
    if (@($reviewFindings).Count -ne @($findingDisposition).Count) {
        throw "BLOCKED|$Context reviewFindings and findingDisposition must have matching counts."
    }
    $canonicalFindingsJson = Convert-StandardValidationAiReviewArrayToCanonicalJson `
        -Value $reviewFindings `
        -Context "$Context reviewFindings"
    $canonicalDispositionJson = Convert-StandardValidationAiReviewArrayToCanonicalJson `
        -Value $findingDisposition `
        -Context "$Context findingDisposition"
    Assert-StandardValidationSha256 -Value $Evidence.reviewFindingsSha256 -Context "$Context reviewFindingsSha256"
    Assert-StandardValidationSha256 -Value $Evidence.findingDispositionSha256 -Context "$Context findingDispositionSha256"
    if ([string]$Evidence.reviewFindingsSha256 -cne (Get-StandardValidationTextSha256 -Value $canonicalFindingsJson) -or
        [string]$Evidence.findingDispositionSha256 -cne (Get-StandardValidationTextSha256 -Value $canonicalDispositionJson)) {
        throw "BLOCKED|$Context review evidence digests do not match the complete signed review result."
    }

    $canonicalFindings = @()
    foreach ($finding in @($reviewFindings)) {
        if ($null -eq $finding -or $finding -is [array]) {
            throw "BLOCKED|$Context contains a malformed review finding."
        }
        $severityValue = Get-StandardValidationProperty -Object $finding -Name 'severity'
        if (-not (Test-StandardValidationCanonicalSeverity -Severity $severityValue)) {
            throw "BLOCKED|$Context contains a review finding with a non-canonical severity."
        }
        # Reduce the external review shape to the same canonical finding
        # envelope used by package/static/semantic evidence before applying the
        # central severity policy. Disposition never downgrades severity.
        $canonicalFindings += [pscustomobject][ordered]@{ severity = [string]$severityValue }
    }
    foreach ($disposition in @($findingDisposition)) {
        if ($null -eq $disposition -or $disposition -is [array] -or $disposition -is [string] -or $disposition -is [ValueType]) {
            throw "BLOCKED|$Context contains a malformed finding disposition."
        }
    }

    $attestation = Get-StandardValidationRequiredProperty -Object $Evidence -Name 'attestation' -Context $Context
    Assert-StandardValidationExactPropertySet -Object $attestation -Expected @(
        'schemaVersion', 'attestationType', 'candidateId', 'evidenceType', 'status', 'decision',
        'reviewedCandidate', 'reviewFindingsSha256', 'findingDispositionSha256', 'issuedAt', 'signature'
    ) -Context "$Context attestation"
    $attestationSchemaVersion = Get-StandardValidationRequiredProperty -Object $attestation -Name 'schemaVersion' -Context "$Context attestation"
    if (($attestationSchemaVersion -isnot [int] -and $attestationSchemaVersion -isnot [long]) -or [int64]$attestationSchemaVersion -ne 1 -or
        [string]$attestation.attestationType -cne 'trusted-supervisor-ai-review-v1' -or
        [string]$attestation.candidateId -cne $CandidateId -or [string]$attestation.evidenceType -cne 'ai-review' -or
        [string]$attestation.status -cne [string]$Evidence.status -or [string]$attestation.decision -cne [string]$Evidence.decision -or
        [string]$attestation.reviewedCandidate -cne [string]$Evidence.reviewedCandidate -or
        [string]$attestation.reviewFindingsSha256 -cne [string]$Evidence.reviewFindingsSha256 -or
        [string]$attestation.findingDispositionSha256 -cne [string]$Evidence.findingDispositionSha256) {
        throw "BLOCKED|$Context trusted supervisor attestation does not match the complete AI review result."
    }
    $issuedAt = Assert-StandardValidationFreshTimestamp `
        -Value (Get-StandardValidationRequiredProperty -Object $attestation -Name 'issuedAt' -Context "$Context attestation") `
        -Context "$Context attestation" `
        -MaxAgeMinutes $script:StandardValidationMaxReceiptAgeMinutes
    $fields = @{
        candidateId = $CandidateId
        decision = [string]$Evidence.decision
        evidenceType = 'ai-review'
        findingDispositionSha256 = [string]$Evidence.findingDispositionSha256
        issuedAt = $issuedAt
        reviewedCandidate = [string]$Evidence.reviewedCandidate
        reviewFindingsSha256 = [string]$Evidence.reviewFindingsSha256
        status = [string]$Evidence.status
    }
    Assert-StandardValidationSignedReceipt `
        -Receipt $attestation `
        -ReceiptType 'ai-review-v1' `
        -Fields $fields `
        -TrustAnchorRoot $TrustAnchorRoot `
        -Context "$Context attestation"
    return [bool](Assert-StandardValidationFindings `
            -Envelope ([pscustomobject][ordered]@{ findings = @($canonicalFindings) }) `
            -Context $Context)
}

function Get-StandardValidationProcessLaunchSpec {
    param([Parameter(Mandatory = $true)] $CommandSpec)

    # The caller has validated the command hash and complete tool receipt. npm's
    # Unix shim may be a symlink, so launch the receipt-bound interpreter and
    # payload instead of presenting that link to P2 as a native executable.
    # Keep CommandSpec unchanged: the before/after checks and evidence still
    # bind the original shim, runtime, payload and installed closure.
    if ($null -ne $CommandSpec.toolReceipt -and
        [string]$CommandSpec.toolReceipt.launcher.kind -ceq 'unix-node-shim') {
        return [pscustomobject]@{
            command = [string]$CommandSpec.toolReceipt.launcher.runtimePath
            arguments = @([string]$CommandSpec.toolReceipt.launcher.payloadPath) + @($CommandSpec.arguments)
        }
    }
    return [pscustomobject]@{ command = [string]$CommandSpec.command; arguments = @($CommandSpec.arguments) }
}

function Invoke-StandardValidationCommandAndRecord {
    param(
        [Parameter(Mandatory = $true)] $CommandSpec,
        [Parameter(Mandatory = $true)][string] $RunRoot,
        [Parameter(Mandatory = $true)][string] $ChildWorkingRoot,
        [Parameter(Mandatory = $true)][string] $StageId,
        [Parameter(Mandatory = $true)][string] $ToolId,
        [Parameter(Mandatory = $true)][string] $CandidateId,
        [string] $SkillId,
        [string] $SkillInventorySha256,
        [string[]] $ExpectedActiveSkills,
        [Parameter(Mandatory = $true)][string] $SnapshotRoot,
        [Parameter(Mandatory = $true)][string] $ExpectedSnapshotContentSha256,
        [Parameter(Mandatory = $true)][string] $SkillsRoot,
        [Parameter(Mandatory = $true)][string] $ActiveSkillsText,
        [Parameter(Mandatory = $true)][string] $OriginalCandidateRoot,
        [Parameter(Mandatory = $true)][string] $ExpectedCandidateContentSha256,
        [string] $CandidateArchivePath,
        [string] $ExpectedCandidateArchiveSha256,
        [string] $CandidateAcquisitionEvidencePath,
        [string] $ExpectedCandidateAcquisitionEvidenceSha256,
        [Parameter(Mandatory = $true)][string] $AdapterPath,
        [Parameter(Mandatory = $true)][string] $ExpectedAdapterSha256,
        [Parameter(Mandatory = $true)][int] $TimeoutSeconds,
        [string] $CancellationPath,
        $OutputReservationStream,
        [string] $OutputReservationPath,
        [string] $OutputReservationToken,
        [switch] $AllowPlatformUnavailable,
        $PlatformUnavailablePolicy,
        $NativeProbeReceipt,
        $NativeProbeReceiptBinding,
        [string] $HostPlatform = (Get-StandardValidationHostPlatform)
    )
    $svPreviousStage = $script:StandardValidationTimingStage
    $script:StandardValidationTimingStage = $StageId

    $svPhaseTiming = New-StandardValidationPhase -Stage $script:StandardValidationTimingStage -Phase 'child-boundary' -Silent:(-not $script:StandardValidationTimingEnabled)
    $svPhaseTiming.calls = 1
    $svPhaseState = 'completed'

    try {


    $eventId = [guid]::NewGuid().ToString()
    $script:StandardValidationLastEvent = $null
    if ($null -ne $script:StandardValidationLaunchBinding) {
        Assert-StandardValidationLaunchBindingUnchanged -Binding $script:StandardValidationLaunchBinding
    }
    Assert-StandardValidationCandidateAcquisitionArtifactsUnchanged `
        -ArchivePath $CandidateArchivePath `
        -ExpectedArchiveSha256 $ExpectedCandidateArchiveSha256 `
        -EvidencePath $CandidateAcquisitionEvidencePath `
        -ExpectedEvidenceSha256 $ExpectedCandidateAcquisitionEvidenceSha256 `
        -Context "$StageId/$ToolId candidate acquisition before child"
    if ($null -ne $script:StandardValidationAuthorityEvidence) {
        Assert-StandardValidationAuthorityUnchanged -Authority $script:StandardValidationAuthorityEvidence
    }
    if ($null -ne $CommandSpec.toolReceipt) {
        Assert-StandardValidationToolReceiptUnchanged `
            -ToolReceipt $CommandSpec.toolReceipt `
            -CommandPath ([string]$CommandSpec.command) `
            -Context "$StageId/$ToolId"
    }
    $commandSha256Before = Get-StandardValidationFileSha256 -Path ([string]$CommandSpec.command) -Context "$StageId/$ToolId command"
    if ([string]$CommandSpec.commandSha256 -cne $commandSha256Before) {
        throw "FAILED|$StageId/$ToolId command changed after adapter resolution."
    }
    Assert-StandardValidationSnapshotUnchanged -SnapshotRoot $SnapshotRoot -ExpectedSnapshotContentSha256 $ExpectedSnapshotContentSha256
    Assert-StandardValidationEvidenceArtifacts
    # Use a path-safe directory name while retaining the full event ID in the
    # evidence record.  The event GUID is already unique; omitting hyphens
    # leaves more room for Windows PowerShell 5.1's legacy MAX_PATH boundary.
    $childWorkingDirectory = Join-Path $ChildWorkingRoot $eventId.Replace('-', '')
    [void](New-Item -ItemType Directory -Path $childWorkingDirectory -Force)
    Assert-StandardValidationNoReparsePoints -Root $childWorkingDirectory -Context "$StageId/$ToolId child working directory"
    $environment = @{
        STANDARD_VALIDATION_STAGE_ID = $StageId
        STANDARD_VALIDATION_TOOL_ID = $ToolId
        STANDARD_VALIDATION_SKILL_ID = if ([string]::IsNullOrWhiteSpace($SkillId)) { '' } else { $SkillId }
        STANDARD_VALIDATION_CANDIDATE_ID = $CandidateId
        STANDARD_VALIDATION_CANDIDATE_ROOT = $SnapshotRoot
        STANDARD_VALIDATION_SKILLS_ROOT = $SkillsRoot
        STANDARD_VALIDATION_ACTIVE_SKILLS = $ActiveSkillsText
        STANDARD_VALIDATION_SKILL_ROOT = if ([string]::IsNullOrWhiteSpace($SkillId)) { '' } else { Join-Path $SkillsRoot $SkillId }
        STANDARD_VALIDATION_SKILL_INVENTORY_SHA256 = if ([string]::IsNullOrWhiteSpace($SkillInventorySha256)) { '' } else { $SkillInventorySha256 }
        STANDARD_VALIDATION_EVENT_ID = $eventId
        STANDARD_VALIDATION_OUTPUT_PATH = if ([string]::IsNullOrWhiteSpace($OutputReservationPath)) { '' } else { $OutputReservationPath }
    }
    $probeContext = $null; $probeEvidence = $null
    if ($StageId -ceq 'skillspector-static') {
        if ($null -eq $NativeProbeReceipt -and $null -ne $CommandSpec.toolReceipt -and
            [string]$CommandSpec.toolReceipt.launcher.kind -ceq 'skillspector-python') {
            $NativeProbeReceipt = (Get-StandardValidationJsonSnapshot -Path $CommandSpec.toolReceipt.path -Context 'verified probe receipt').value
            $NativeProbeReceiptBinding = $CommandSpec.toolReceipt
            $retainedPath = Join-Path $RunRoot 'probe-adapter.json'
            $parent = Open-StandardValidationDirectory $RunRoot
            try {
                $file = Open-PlatformFile -ParentLease $parent -Leaf 'probe-adapter.json' -Access ReadWrite -CreateMode CreateNew
                try { $file.WriteNewBytes([IO.File]::ReadAllBytes($AdapterPath)) } finally { $file.Dispose() }
            } finally { $parent.Dispose() }
            if ((Get-StandardValidationFileSha256 -Path $retainedPath -Context 'native probe retained adapter') -cne $ExpectedAdapterSha256) { throw 'BLOCKED|Native probe adapter changed before retention.' }
            Register-StandardValidationEvidenceArtifact -Path $retainedPath -ExpectedSha256 $ExpectedAdapterSha256 -Context 'native probe retained adapter'
        }
        if ($null -ne $NativeProbeReceipt -and [string]$NativeProbeReceipt.launcher.kind -ceq 'skillspector-python') {
            $probeContext = New-StandardValidationNativeProbeContext -CommandSpec $CommandSpec -Receipt $NativeProbeReceipt -ReceiptBinding $NativeProbeReceiptBinding -RunId $NativeProbeReceipt.resolutionRunId -CandidateId $CandidateId -EventId $eventId -RunRoot $RunRoot
            $probeEvidence = Invoke-StandardValidationNativeProbe -ProbeContext $probeContext -WorkingDirectory $childWorkingDirectory -TimeoutSeconds $TimeoutSeconds -CancellationPath $CancellationPath -HostPlatform $HostPlatform -Policy $PlatformUnavailablePolicy
        }
    }
    $launchSpec = Get-StandardValidationProcessLaunchSpec -CommandSpec $CommandSpec
    if ($null -eq $probeEvidence) {
    $processResult = Invoke-StandardValidationProcess `
        -Command ([string]$launchSpec.command) `
        -Arguments @($launchSpec.arguments) `
        -WorkingDirectory $childWorkingDirectory `
        -Environment $environment `
        -TimeoutSeconds $TimeoutSeconds `
        -CancellationPath $CancellationPath
    } else {
        $processResult = (Get-StandardValidationNativeProbeSnapshot -Path $probeContext.outputPath).value.process
    }
    # Keep the raw event's process object bounded as well as the capture
    # implementation. This is the final serialization boundary and prevents
    # any platform-specific result mutation from exceeding the contract quota.
    $eventStreamQuota = [int]$script:StandardValidationChildOutputQuotaCharacters
    # When the child has already exceeded the capture quota, retain only a
    # conservative diagnostic prefix in the raw event; the separate diagnostic
    # preserves the terminal reason without allowing a legacy serializer to
    # expand the retained stream near the contract boundary. A valid in-quota
    # stream must remain complete and must not be silently shortened here.
    $eventOutputQuotaExceeded = $false
    if ($processResult.PSObject.Properties.Name -contains 'outputQuotaExceeded') {
        $eventOutputQuotaExceeded = [bool]$processResult.outputQuotaExceeded
    }
    $eventSerializationQuota = if ($eventOutputQuotaExceeded) {
        [Math]::Min(65536, $eventStreamQuota)
    }
    else {
        $eventStreamQuota
    }
    $eventStdout = [string]$processResult.stdout
    $eventStderr = [string]$processResult.stderr
    if ($eventStdout.Length -gt $eventSerializationQuota) { $eventStdout = $eventStdout.Substring(0, $eventSerializationQuota) }
    if ($eventStderr.Length -gt $eventSerializationQuota) { $eventStderr = $eventStderr.Substring(0, $eventSerializationQuota) }
    $boundedProcessResult = [ordered]@{
        startedAt = [string]$processResult.startedAt
        endedAt = [string]$processResult.endedAt
        exitCode = [int]$processResult.exitCode
        status = [string]$processResult.status
        stdout = $eventStdout
        stderr = $eventStderr
        cleanedUp = [bool]$processResult.cleanedUp
        processOwnership = Get-StandardValidationProperty -Object $processResult -Name 'processOwnership'
    }
    if ($processResult.PSObject.Properties.Name -contains 'outputQuotaExceeded') {
        $boundedProcessResult.outputQuotaExceeded = $eventOutputQuotaExceeded
    }
    if ($processResult.PSObject.Properties.Name -contains 'outputQuotaDiagnostic') {
        $boundedProcessResult.outputQuotaDiagnostic = if ($null -eq $processResult.outputQuotaDiagnostic) { $null } else { [string]$processResult.outputQuotaDiagnostic }
    }
    if ($null -ne $probeEvidence) {
        $eventStdout = ConvertTo-Json -Depth 30 -Compress -InputObject ([pscustomobject]@{
            schemaVersion=1; status='platform-unavailable'; decision='PLATFORM_UNAVAILABLE'
            candidateIdentity=$CandidateId; activeSkills=@($ExpectedActiveSkills); platformUnavailableEvidence=$probeEvidence
        })
    }
    $processResult = [pscustomobject]$boundedProcessResult
    if ($null -ne $OutputReservationStream) {
        Assert-StandardValidationOutputReservation `
            -Path $OutputReservationPath `
            -Stream $OutputReservationStream `
            -Token $OutputReservationToken `
            -Context "$StageId/$ToolId"
    }
    Assert-StandardValidationCandidateAcquisitionArtifactsUnchanged `
        -ArchivePath $CandidateArchivePath `
        -ExpectedArchiveSha256 $ExpectedCandidateArchiveSha256 `
        -EvidencePath $CandidateAcquisitionEvidencePath `
        -ExpectedEvidenceSha256 $ExpectedCandidateAcquisitionEvidenceSha256 `
        -Context "$StageId/$ToolId candidate acquisition after child"
    if ($null -ne $script:StandardValidationLaunchBinding) {
        Assert-StandardValidationLaunchBindingUnchanged -Binding $script:StandardValidationLaunchBinding
    }
    Assert-StandardValidationSnapshotUnchanged -SnapshotRoot $SnapshotRoot -ExpectedSnapshotContentSha256 $ExpectedSnapshotContentSha256
    if ($null -ne $script:StandardValidationAuthorityEvidence) {
        Assert-StandardValidationAuthorityUnchanged -Authority $script:StandardValidationAuthorityEvidence
    }
    if ($null -ne $CommandSpec.toolReceipt) {
        Assert-StandardValidationToolReceiptUnchanged `
            -ToolReceipt $CommandSpec.toolReceipt `
            -CommandPath ([string]$CommandSpec.command) `
            -Context "$StageId/$ToolId"
    }
    Assert-StandardValidationEvidenceArtifacts
    $commandSha256After = Get-StandardValidationFileSha256 -Path ([string]$CommandSpec.command) -Context "$StageId/$ToolId command"
    if ($commandSha256After -cne $commandSha256Before) {
        throw "FAILED|$StageId/$ToolId command changed during validation."
    }
    $eventDirectory = Join-Path $RunRoot ([string]$StageId)
    [void](New-Item -ItemType Directory -Path $eventDirectory -Force)
    $rawOutput = [ordered]@{
        schemaVersion = 1
        eventId = $eventId
        stageId = $StageId
        toolId = $ToolId
        skillId = if ([string]::IsNullOrWhiteSpace($SkillId)) { $null } else { $SkillId }
        candidateId = $CandidateId
        process = $boundedProcessResult
        stdout = $eventStdout
        stderr = $eventStderr
    }
    $rawOutputPath = Join-Path $eventDirectory ("event-$eventId.json")
    [void](Write-StandardValidationJsonCreate `
        -Path $rawOutputPath `
        -Value $rawOutput `
        -Context "$StageId/$ToolId event output")
    $eventRecord = [pscustomobject][ordered]@{
        eventId = $eventId
        stageId = $StageId
        toolId = $ToolId
        skillId = if ([string]::IsNullOrWhiteSpace($SkillId)) { $null } else { $SkillId }
        candidateId = $CandidateId
        commandSha256 = $commandSha256Before
        exitCode = [int]$processResult.exitCode
        status = $(if ($null -ne $probeEvidence) { 'platform-unavailable' } else { [string]$processResult.status })
        outputSha256 = Get-StandardValidationOutputHash -Stdout $eventStdout -Stderr $eventStderr
        outputPath = $rawOutputPath
        cleanedUp = [bool]$processResult.cleanedUp
        processOwnership = Get-StandardValidationProperty -Object $processResult -Name 'processOwnership'
    }
    $script:StandardValidationLastEvent = $eventRecord
    if (-not [bool]$processResult.cleanedUp) { throw 'FAILED|Validation child process cleanup failed.' }
    if ($processResult.PSObject.Properties.Name -contains 'outputQuotaExceeded' -and [bool]$processResult.outputQuotaExceeded) {
        throw "FAILED|$StageId/$ToolId output capture quota exceeded; the owned validator process was terminated."
    }
    Assert-StandardValidationCandidateUnchanged `
        -CandidateRoot $OriginalCandidateRoot `
        -ExpectedContentSha256 $ExpectedCandidateContentSha256 `
        -AdapterPath $AdapterPath `
        -ExpectedAdapterSha256 $ExpectedAdapterSha256
    $envelope = Assert-StandardValidationToolEnvelope `
        -Stdout $eventStdout `
        -ProcessResult $processResult `
        -CandidateId $CandidateId `
        -Context "$StageId/$ToolId" `
        -SkillId $SkillId `
        -SkillInventorySha256 $SkillInventorySha256 `
        -ExpectedActiveSkills $ExpectedActiveSkills `
        -AllowPlatformUnavailable:$AllowPlatformUnavailable `
        -PlatformUnavailablePolicy $PlatformUnavailablePolicy `
        -ProbeContext $probeContext `
        -HostPlatform $HostPlatform
    if ([string](Get-StandardValidationProperty -Object $envelope -Name 'status') -ceq 'platform-unavailable') {
        $eventRecord.status = 'platform-unavailable'
    }
    return [pscustomobject][ordered]@{ event = $eventRecord; envelope = $envelope; probeContext = $probeContext }

    }
    catch {
        $svPhaseState = if ($_.Exception.Message.StartsWith('CANCELLED|',[StringComparison]::Ordinal)) { 'cancelled' } else { 'failed' }
        throw
    }
    finally {
        $script:StandardValidationTimingStage = $svPreviousStage
        Complete-StandardValidationPhase -Timing $svPhaseTiming -State $svPhaseState
    }
}

function Assert-StandardValidationApprovalScalar {
    param(
        [Parameter(Mandatory = $true)] $Value,
        [Parameter(Mandatory = $true)][string] $Name,
        [Parameter(Mandatory = $true)][string] $Context
    )

    if ($Value -isnot [string] -or [string]::IsNullOrWhiteSpace([string]$Value) -or [string]$Value -match '[\x00-\x1F\x7F]') {
        throw "BLOCKED|$Context '$Name' must be a non-empty scalar without control characters."
    }
    return [string]$Value
}

function Convert-StandardValidationStringArrayToCanonicalJson {
    param([Parameter(Mandatory = $true)][string[]] $Values)

    return (ConvertTo-Json -InputObject ([object[]]$Values) -Compress -Depth 10)
}

function Convert-StandardValidationApprovalTimestamp {
    param(
        [Parameter(Mandatory = $true)] $Value,
        [Parameter(Mandatory = $true)][string] $Name,
        [Parameter(Mandatory = $true)][string] $Context
    )

    if ($Value -is [string]) {
        return Assert-StandardValidationApprovalScalar -Value $Value -Name $Name -Context $Context
    }
    # Windows PowerShell 5.1 ConvertFrom-Json coerces ISO UTC strings to DateTime.
    # Preserve the canonical round-trip form only when that coercion retained UTC.
    if ($Value -is [DateTime] -and $Value.Kind -eq [DateTimeKind]::Utc) {
        return $Value.ToString('o', [Globalization.CultureInfo]::InvariantCulture)
    }
    if ($Value -is [DateTimeOffset] -and $Value.Offset -eq [TimeSpan]::Zero) {
        return $Value.ToString('o', [Globalization.CultureInfo]::InvariantCulture)
    }
    throw "BLOCKED|$Context '$Name' must be an ISO-8601 UTC timestamp string."
}

function Get-StandardValidationHumanApprovalPayload {
    param(
        [Parameter(Mandatory = $true)][string] $CandidateId,
        [Parameter(Mandatory = $true)][string] $ApprovalId,
        [Parameter(Mandatory = $true)][string] $Approver,
        [Parameter(Mandatory = $true)][string] $ApprovalTimestamp,
        [Parameter(Mandatory = $true)][string] $ReviewDisposition,
        [Parameter(Mandatory = $true)][string] $HostId,
        [Parameter(Mandatory = $true)][string] $ActorId
    )

    return "candidateId=$CandidateId`napprovalId=$ApprovalId`napprover=$Approver`napprovalTimestamp=$ApprovalTimestamp`nreviewDisposition=$ReviewDisposition`nhostId=$HostId`nactorId=$ActorId"
}

function Assert-StandardValidationHumanApprovalEvidence {
    param(
        [Parameter(Mandatory = $true)] $Evidence,
        [Parameter(Mandatory = $true)][string] $CandidateId,
        [Parameter(Mandatory = $true)][string] $TrustAnchorRoot,
        [Parameter(Mandatory = $true)][string] $CandidateRoot,
        [Parameter(Mandatory = $true)][string] $ArtifactsRoot,
        [Parameter(Mandatory = $true)][string] $Context
    )

    Assert-StandardValidationExactPropertySet -Object $Evidence -Expected @(
        'schemaVersion', 'evidenceType', 'candidateId', 'status', 'approvalId', 'approver',
        'approvalTimestamp', 'reviewDisposition', 'attestation'
    ) -Context $Context
    if ((Get-StandardValidationRequiredProperty -Object $Evidence -Name 'schemaVersion' -Context $Context) -ne 1 -or
        [string](Get-StandardValidationRequiredProperty -Object $Evidence -Name 'evidenceType' -Context $Context) -cne 'human-approval' -or
        [string](Get-StandardValidationRequiredProperty -Object $Evidence -Name 'candidateId' -Context $Context) -cne $CandidateId -or
        [string](Get-StandardValidationRequiredProperty -Object $Evidence -Name 'status' -Context $Context) -cne 'approved') {
        throw "BLOCKED|$Context is not an approved evidence result bound to this candidate."
    }

    $approvalId = Assert-StandardValidationApprovalScalar -Value (Get-StandardValidationRequiredProperty -Object $Evidence -Name 'approvalId' -Context $Context) -Name 'approvalId' -Context $Context
    $approver = Assert-StandardValidationApprovalScalar -Value (Get-StandardValidationRequiredProperty -Object $Evidence -Name 'approver' -Context $Context) -Name 'approver' -Context $Context
    $approvalTimestamp = Convert-StandardValidationApprovalTimestamp -Value (Get-StandardValidationRequiredProperty -Object $Evidence -Name 'approvalTimestamp' -Context $Context) -Name 'approvalTimestamp' -Context $Context
    $reviewDisposition = Assert-StandardValidationApprovalScalar -Value (Get-StandardValidationRequiredProperty -Object $Evidence -Name 'reviewDisposition' -Context $Context) -Name 'reviewDisposition' -Context $Context
    if ($reviewDisposition -cne 'approved') { throw "BLOCKED|$Context reviewDisposition must be approved." }

    if ($approvalTimestamp -cnotmatch '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]{1,7})?(Z|\+00:00)$') {
        throw "BLOCKED|$Context approvalTimestamp must be an ISO-8601 UTC timestamp."
    }
    $parsedTimestamp = [DateTimeOffset]::MinValue
    if (-not [DateTimeOffset]::TryParse($approvalTimestamp, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$parsedTimestamp) -or
        $parsedTimestamp.Offset -ne [TimeSpan]::Zero) {
        throw "BLOCKED|$Context approvalTimestamp is not a valid UTC timestamp."
    }
    if ($parsedTimestamp -gt [DateTimeOffset]::UtcNow.AddMinutes(5)) {
        throw "BLOCKED|$Context approvalTimestamp is in the future."
    }

    $attestation = Get-StandardValidationRequiredProperty -Object $Evidence -Name 'attestation' -Context $Context
    Assert-StandardValidationExactPropertySet -Object $attestation -Expected @(
        'schemaVersion', 'attestationType', 'candidateId', 'approvalId', 'hostId', 'actorId',
        'issuedAt', 'reviewDisposition', 'signature'
    ) -Context "$Context attestation"
    if ((Get-StandardValidationRequiredProperty -Object $attestation -Name 'schemaVersion' -Context "$Context attestation") -ne 1 -or
        [string](Get-StandardValidationRequiredProperty -Object $attestation -Name 'attestationType' -Context "$Context attestation") -cne 'trusted-supervisor-human-approval-v1' -or
        [string](Get-StandardValidationRequiredProperty -Object $attestation -Name 'candidateId' -Context "$Context attestation") -cne $CandidateId -or
        [string](Get-StandardValidationRequiredProperty -Object $attestation -Name 'approvalId' -Context "$Context attestation") -cne $approvalId -or
        [string](Get-StandardValidationRequiredProperty -Object $attestation -Name 'reviewDisposition' -Context "$Context attestation") -cne 'approved') {
        throw "BLOCKED|$Context trusted supervisor attestation is not bound to the approved candidate."
    }
    $hostId = Assert-StandardValidationApprovalScalar -Value (Get-StandardValidationRequiredProperty -Object $attestation -Name 'hostId' -Context "$Context attestation") -Name 'hostId' -Context "$Context attestation"
    $actorId = Assert-StandardValidationApprovalScalar -Value (Get-StandardValidationRequiredProperty -Object $attestation -Name 'actorId' -Context "$Context attestation") -Name 'actorId' -Context "$Context attestation"
    $issuedAt = Convert-StandardValidationApprovalTimestamp -Value (Get-StandardValidationRequiredProperty -Object $attestation -Name 'issuedAt' -Context "$Context attestation") -Name 'issuedAt' -Context "$Context attestation"
    if ($issuedAt -cne $approvalTimestamp) { throw "BLOCKED|$Context attestation issuedAt does not match approvalTimestamp." }
    $signature = Assert-StandardValidationApprovalScalar -Value (Get-StandardValidationRequiredProperty -Object $attestation -Name 'signature' -Context "$Context attestation") -Name 'signature' -Context "$Context attestation"
    if ($signature -notmatch '^[A-Za-z0-9+/]+={0,2}$' -or ($signature.Length % 4) -ne 0) {
        throw "BLOCKED|$Context attestation signature is not valid base64."
    }

    $publicKeyPath = Get-StandardValidationTrustAnchorPath -KeyId 'humanApproval' -TrustAnchorRoot $TrustAnchorRoot
    Assert-StandardValidationOutsideRoot -Path $publicKeyPath -Root $CandidateRoot -Context "$Context trusted public key"
    Assert-StandardValidationOutsideRoot -Path $publicKeyPath -Root $ArtifactsRoot -Context "$Context trusted public key"
    if (-not (Test-Path -LiteralPath $publicKeyPath -PathType Leaf)) {
        throw "BLOCKED|$Context trusted supervisor human-approval public key is missing."
    }
    $publicKeyItem = Get-Item -Force -LiteralPath $publicKeyPath -ErrorAction Stop
    if (($publicKeyItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw "BLOCKED|$Context trusted human-approval public key must not be a reparse point."
    }
    $publicKeyXml = Get-Content -Raw -Encoding UTF8 -LiteralPath $publicKeyPath
    if ([string]::IsNullOrWhiteSpace($publicKeyXml) -or
        $publicKeyXml -notmatch '(?is)^\s*<RSAKeyValue>\s*<Modulus>[^<]+</Modulus>\s*<Exponent>[^<]+</Exponent>\s*</RSAKeyValue>\s*$' -or
        $publicKeyXml -match '(?i)<D(?:\s|>)') {
        throw "BLOCKED|$Context trusted public key must be an RSA XML public key."
    }

    $rsa = New-Object System.Security.Cryptography.RSACryptoServiceProvider
    try {
        try { $rsa.FromXmlString($publicKeyXml) }
        catch { throw "BLOCKED|$Context trusted public key could not be parsed as RSA XML: $($_.Exception.Message)" }
        $parameters = $rsa.ExportParameters($false)
        if ($null -eq $parameters.Modulus -or $parameters.Modulus.Length -eq 0 -or
            $null -eq $parameters.Exponent -or $parameters.Exponent.Length -eq 0) {
            throw "BLOCKED|$Context trusted public key does not contain an RSA public key."
        }
        $signatureBytes = $null
        try { $signatureBytes = [Convert]::FromBase64String($signature) }
        catch { throw "BLOCKED|$Context attestation signature is not valid base64." }
        $payload = Get-StandardValidationHumanApprovalPayload `
            -CandidateId $CandidateId `
            -ApprovalId $approvalId `
            -Approver $approver `
            -ApprovalTimestamp $approvalTimestamp `
            -ReviewDisposition $reviewDisposition `
            -HostId $hostId `
            -ActorId $actorId
        $payloadBytes = (New-Object Text.UTF8Encoding($false)).GetBytes($payload)
        if (-not $rsa.VerifyData($payloadBytes, 'SHA256', $signatureBytes)) {
            throw "BLOCKED|$Context trusted supervisor signature verification failed."
        }
    }
    finally { $rsa.Dispose() }
}

function Assert-StandardValidationLifecycleTimestamp {
    param(
        [Parameter(Mandatory = $true)] $Value,
        [Parameter(Mandatory = $true)][string] $Context
    )

    $issuedAt = Convert-StandardValidationApprovalTimestamp -Value $Value -Name 'issuedAt' -Context $Context
    if ($issuedAt -cnotmatch '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]{1,7})?(Z|\+00:00)$') {
        throw "BLOCKED|$Context issuedAt must be an ISO-8601 UTC timestamp."
    }
    $parsedTimestamp = [DateTimeOffset]::MinValue
    if (-not [DateTimeOffset]::TryParse($issuedAt, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$parsedTimestamp) -or
        $parsedTimestamp.Offset -ne [TimeSpan]::Zero) {
        throw "BLOCKED|$Context issuedAt is not a valid UTC timestamp."
    }
    if ($parsedTimestamp -gt [DateTimeOffset]::UtcNow.AddMinutes(5)) {
        throw "BLOCKED|$Context issuedAt is in the future."
    }
    return $issuedAt
}

function Assert-StandardValidationFreshTimestamp {
    param(
        [Parameter(Mandatory = $true)] $Value,
        [Parameter(Mandatory = $true)][string] $Context,
        [Parameter(Mandatory = $true)][int] $MaxAgeMinutes,
        [Nullable[DateTimeOffset]] $ReferenceTime
    )

    $timestamp = Assert-StandardValidationLifecycleTimestamp -Value $Value -Context $Context
    $parsedTimestamp = [DateTimeOffset]::MinValue
    if (-not [DateTimeOffset]::TryParse(
            $timestamp,
            [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::None,
            [ref]$parsedTimestamp)) {
        throw "BLOCKED|$Context is not a valid UTC timestamp."
    }
    $freshnessReferenceTime = if ($null -eq $ReferenceTime) { [DateTimeOffset]::UtcNow } else { [DateTimeOffset]$ReferenceTime }
    if ($parsedTimestamp -lt $freshnessReferenceTime.AddMinutes(-$MaxAgeMinutes)) {
        throw "BLOCKED|$Context is older than the allowed $MaxAgeMinutes-minute validation window."
    }
    return $timestamp
}

function Assert-StandardValidationLifecycleEvidence {
    param(
        [Parameter(Mandatory = $true)] $Evidence,
        [Parameter(Mandatory = $true)][ValidateSet('publish-install', 'post-install')][string] $ExpectedType,
        [Parameter(Mandatory = $true)][string] $CandidateId,
        [Parameter(Mandatory = $true)][string] $TrustAnchorRoot,
        [Parameter(Mandatory = $true)][string] $CandidateRoot,
        [Parameter(Mandatory = $true)][string] $ArtifactsRoot,
        [Parameter(Mandatory = $true)][string] $Context
    )

    $expectedProperties = if ($ExpectedType -ceq 'publish-install') {
        @('schemaVersion', 'evidenceType', 'candidateId', 'status', 'authorization', 'releaseIdentity', 'attestation')
    }
    else {
        @('schemaVersion', 'evidenceType', 'candidateId', 'status', 'installedInventory', 'postInstallIntegrity', 'attestation')
    }
    Assert-StandardValidationExactPropertySet -Object $Evidence -Expected $expectedProperties -Context $Context

    $schemaVersion = Get-StandardValidationRequiredProperty -Object $Evidence -Name 'schemaVersion' -Context $Context
    if (($schemaVersion -isnot [int] -and $schemaVersion -isnot [long]) -or [int64]$schemaVersion -ne 1 -or
        [string](Get-StandardValidationRequiredProperty -Object $Evidence -Name 'evidenceType' -Context $Context) -cne $ExpectedType -or
        [string](Get-StandardValidationRequiredProperty -Object $Evidence -Name 'candidateId' -Context $Context) -cne $CandidateId) {
        throw "BLOCKED|$Context is not bound to this candidate and evidence type."
    }

    $attestation = Get-StandardValidationRequiredProperty -Object $Evidence -Name 'attestation' -Context $Context
    $attestationProperties = if ($ExpectedType -ceq 'publish-install') {
        @('schemaVersion', 'attestationType', 'candidateId', 'evidenceType', 'status', 'authorization', 'releaseIdentity', 'issuedAt', 'signature')
    }
    else {
        @('schemaVersion', 'attestationType', 'candidateId', 'evidenceType', 'status', 'installedInventory', 'postInstallIntegrity', 'issuedAt', 'signature')
    }
    Assert-StandardValidationExactPropertySet -Object $attestation -Expected $attestationProperties -Context "$Context attestation"

    $attestationSchemaVersion = Get-StandardValidationRequiredProperty -Object $attestation -Name 'schemaVersion' -Context "$Context attestation"
    $expectedAttestationType = "trusted-supervisor-$ExpectedType-v1"
    if (($attestationSchemaVersion -isnot [int] -and $attestationSchemaVersion -isnot [long]) -or [int64]$attestationSchemaVersion -ne 1 -or
        [string](Get-StandardValidationRequiredProperty -Object $attestation -Name 'attestationType' -Context "$Context attestation") -cne $expectedAttestationType -or
        [string](Get-StandardValidationRequiredProperty -Object $attestation -Name 'candidateId' -Context "$Context attestation") -cne $CandidateId -or
        [string](Get-StandardValidationRequiredProperty -Object $attestation -Name 'evidenceType' -Context "$Context attestation") -cne $ExpectedType) {
        throw "BLOCKED|$Context trusted supervisor attestation is not bound to this candidate and evidence type."
    }

    $issuedAt = Assert-StandardValidationLifecycleTimestamp `
        -Value (Get-StandardValidationRequiredProperty -Object $attestation -Name 'issuedAt' -Context "$Context attestation") `
        -Context "$Context attestation"
    $fields = @{
        candidateId = $CandidateId
        evidenceType = $ExpectedType
        issuedAt = $issuedAt
    }

    if ($ExpectedType -ceq 'publish-install') {
        $status = Get-StandardValidationRequiredProperty -Object $Evidence -Name 'status' -Context $Context
        $authorization = Get-StandardValidationRequiredProperty -Object $Evidence -Name 'authorization' -Context $Context
        if ($status -isnot [string] -or [string]$status -cne 'authorized' -or $authorization -isnot [bool] -or -not [bool]$authorization) {
            throw "BLOCKED|$Context must contain a typed authorized publish/install result."
        }
        $releaseIdentity = Assert-StandardValidationApprovalScalar `
            -Value (Get-StandardValidationRequiredProperty -Object $Evidence -Name 'releaseIdentity' -Context $Context) `
            -Name 'releaseIdentity' `
            -Context $Context
        $attestationStatus = Get-StandardValidationRequiredProperty -Object $attestation -Name 'status' -Context "$Context attestation"
        $attestationAuthorization = Get-StandardValidationRequiredProperty -Object $attestation -Name 'authorization' -Context "$Context attestation"
        $attestationReleaseIdentity = Assert-StandardValidationApprovalScalar `
            -Value (Get-StandardValidationRequiredProperty -Object $attestation -Name 'releaseIdentity' -Context "$Context attestation") `
            -Name 'releaseIdentity' `
            -Context "$Context attestation"
        if ($attestationStatus -isnot [string] -or [string]$attestationStatus -cne [string]$status -or
            $attestationAuthorization -isnot [bool] -or [bool]$attestationAuthorization -ne [bool]$authorization -or
            $attestationReleaseIdentity -cne $releaseIdentity) {
            throw "BLOCKED|$Context trusted supervisor attestation does not match the publish/install result."
        }
        $fields.authorization = [string]$authorization
        $fields.releaseIdentity = $releaseIdentity
        $fields.status = [string]$status
    }
    else {
        $status = Get-StandardValidationRequiredProperty -Object $Evidence -Name 'status' -Context $Context
        $postInstallIntegrity = Get-StandardValidationRequiredProperty -Object $Evidence -Name 'postInstallIntegrity' -Context $Context
        if ($status -isnot [string] -or [string]$status -cne 'passed' -or
            $postInstallIntegrity -isnot [bool] -or -not [bool]$postInstallIntegrity) {
            throw "BLOCKED|$Context must contain a typed passed post-install result."
        }
        $inventory = Get-StandardValidationRequiredProperty -Object $Evidence -Name 'installedInventory' -Context $Context
        if ($inventory -isnot [array] -or @($inventory).Count -eq 0) {
            throw "BLOCKED|$Context installedInventory must be a non-empty array."
        }
        $inventoryValues = New-Object 'System.Collections.Generic.List[string]'
        foreach ($item in @($inventory)) {
            $inventoryValue = Assert-StandardValidationApprovalScalar -Value $item -Name 'installedInventory item' -Context $Context
            [void]$inventoryValues.Add($inventoryValue)
        }
        $attestationStatus = Get-StandardValidationRequiredProperty -Object $attestation -Name 'status' -Context "$Context attestation"
        $attestationIntegrity = Get-StandardValidationRequiredProperty -Object $attestation -Name 'postInstallIntegrity' -Context "$Context attestation"
        $attestationInventory = Get-StandardValidationRequiredProperty -Object $attestation -Name 'installedInventory' -Context "$Context attestation"
        if ($attestationStatus -isnot [string] -or [string]$attestationStatus -cne [string]$status -or
            $attestationIntegrity -isnot [bool] -or [bool]$attestationIntegrity -ne [bool]$postInstallIntegrity -or
            $attestationInventory -isnot [array] -or @($attestationInventory).Count -ne $inventoryValues.Count) {
            throw "BLOCKED|$Context trusted supervisor attestation does not match the post-install result."
        }
        for ($index = 0; $index -lt $inventoryValues.Count; $index++) {
            $attestationInventoryValue = Assert-StandardValidationApprovalScalar `
                -Value @($attestationInventory)[$index] `
                -Name 'installedInventory item' `
                -Context "$Context attestation"
            if ($attestationInventoryValue -cne $inventoryValues[$index]) {
                throw "BLOCKED|$Context trusted supervisor attestation inventory does not match the post-install result."
            }
        }
        $fields.installedInventory = Convert-StandardValidationStringArrayToCanonicalJson -Values $inventoryValues.ToArray()
        $fields.postInstallIntegrity = [string]$postInstallIntegrity
        $fields.status = [string]$status
    }

    $trustedKeyPath = Get-StandardValidationTrustAnchorPath -KeyId 'supervisor' -TrustAnchorRoot $TrustAnchorRoot
    Assert-StandardValidationOutsideRoot -Path $trustedKeyPath -Root $CandidateRoot -Context "$Context trusted public key"
    Assert-StandardValidationOutsideRoot -Path $trustedKeyPath -Root $ArtifactsRoot -Context "$Context trusted public key"
    Assert-StandardValidationSignedReceipt `
        -Receipt $attestation `
        -ReceiptType "$ExpectedType-v1" `
        -Fields $fields `
        -TrustAnchorRoot $TrustAnchorRoot `
        -Context "$Context attestation"
}

function Convert-StandardValidationFindingsToCanonicalJson {
    param(
        [Parameter(Mandatory = $true)] $Findings,
        [Parameter(Mandatory = $true)][string] $Context
    )

    if ($Findings -isnot [array]) { throw "BLOCKED|$Context findings must be an array." }
    $canonical = New-Object 'System.Collections.Generic.List[object]'
    foreach ($finding in @($Findings)) {
        if ($null -eq $finding -or $finding -is [array] -or $finding -is [string] -or $finding -is [ValueType]) {
            throw "BLOCKED|$Context findings must contain structured objects."
        }
        $actualNames = @($finding.PSObject.Properties | ForEach-Object { [string]$_.Name })
        $allowedNames = @('severity', 'fingerprint', 'ruleId', 'message', 'path')
        $unexpected = @($actualNames | Where-Object { $allowedNames -notcontains $_ })
        if ($unexpected.Count -gt 0) {
            throw "BLOCKED|$Context finding contains unsupported properties: $($unexpected -join ',')."
        }
        $severity = Get-StandardValidationRequiredProperty -Object $finding -Name 'severity' -Context $Context
        if (-not (Test-StandardValidationCanonicalSeverity -Severity $severity)) {
            throw "BLOCKED|$Context finding contains a non-canonical severity."
        }
        $canonicalFinding = [ordered]@{ severity = [string]$severity }
        foreach ($name in @('fingerprint', 'ruleId', 'message', 'path')) {
            $property = $finding.PSObject.Properties[$name]
            if ($null -ne $property) {
                if ($property.Value -isnot [string] -or [string]::IsNullOrWhiteSpace([string]$property.Value) -or [string]$property.Value -match '[\x00-\x1F\x7F]') {
                    throw "BLOCKED|$Context finding '$name' must be a non-empty scalar without control characters."
                }
                $canonicalFinding[$name] = [string]$property.Value
            }
        }
        [void]$canonical.Add([pscustomobject]$canonicalFinding)
    }
    $json = if ($canonical.Count -eq 0) { '[]' } else { ConvertTo-Json -InputObject ([object[]]$canonical.ToArray()) -Compress -Depth 20 }
    return [pscustomobject][ordered]@{
        values = @($canonical.ToArray())
        json = $json
        sha256 = Get-StandardValidationTextSha256 -Value $json
    }
}

function Assert-StandardValidationSemanticEvidence {
    param(
        [Parameter(Mandatory = $true)] $Evidence,
        [Parameter(Mandatory = $true)][string] $CandidateId,
        [Parameter(Mandatory = $true)][string] $TrustAnchorRoot,
        [Parameter(Mandatory = $true)][string] $Context
    )

    Assert-StandardValidationExactPropertySet -Object $Evidence -Expected @(
        'schemaVersion', 'evidenceType', 'candidateId', 'status', 'decision',
        'provider', 'purpose', 'scope', 'consentGranted', 'analyzerIdentity',
        'analyzerCompleteness', 'findings', 'findingsSha256', 'attestation'
    ) -Context $Context
    $schemaVersion = Get-StandardValidationRequiredProperty -Object $Evidence -Name 'schemaVersion' -Context $Context
    if (($schemaVersion -isnot [int] -and $schemaVersion -isnot [long]) -or [int64]$schemaVersion -ne 1 -or
        [string](Get-StandardValidationRequiredProperty -Object $Evidence -Name 'evidenceType' -Context $Context) -cne 'semantic' -or
        [string](Get-StandardValidationRequiredProperty -Object $Evidence -Name 'candidateId' -Context $Context) -cne $CandidateId -or
        [string](Get-StandardValidationRequiredProperty -Object $Evidence -Name 'status' -Context $Context) -cne 'passed' -or
        [string](Get-StandardValidationRequiredProperty -Object $Evidence -Name 'decision' -Context $Context) -cne 'PASS') {
        throw "BLOCKED|$Context must report a typed PASS result for this candidate."
    }
    if ((Get-StandardValidationRequiredProperty -Object $Evidence -Name 'consentGranted' -Context $Context) -isnot [bool] -or
        -not [bool]$Evidence.consentGranted -or
        [string]$Evidence.analyzerCompleteness -cne 'complete') {
        throw "BLOCKED|$Context must prove typed consent and complete analyzer coverage."
    }
    foreach ($name in @('provider', 'purpose', 'scope', 'analyzerIdentity')) {
        [void](Assert-StandardValidationApprovalScalar `
                -Value (Get-StandardValidationRequiredProperty -Object $Evidence -Name $name -Context $Context) `
                -Name $name `
                -Context $Context)
    }
    $canonicalFindings = Convert-StandardValidationFindingsToCanonicalJson `
        -Findings (Get-StandardValidationRequiredProperty -Object $Evidence -Name 'findings' -Context $Context) `
        -Context $Context
    Assert-StandardValidationSha256 -Value $Evidence.findingsSha256 -Context "$Context findingsSha256"
    if ([string]$Evidence.findingsSha256 -cne [string]$canonicalFindings.sha256) {
        throw "BLOCKED|$Context findingsSha256 does not match the complete finding set."
    }
    $findingEnvelope = [pscustomobject][ordered]@{ findings = @($canonicalFindings.values) }
    [void](Assert-StandardValidationFindings -Envelope $findingEnvelope -Context $Context)

    $attestation = Get-StandardValidationRequiredProperty -Object $Evidence -Name 'attestation' -Context $Context
    Assert-StandardValidationExactPropertySet -Object $attestation -Expected @(
        'schemaVersion', 'attestationType', 'candidateId', 'evidenceType', 'status', 'decision',
        'provider', 'purpose', 'scope', 'consentGranted', 'analyzerIdentity',
        'analyzerCompleteness', 'findingsSha256', 'issuedAt', 'signature'
    ) -Context "$Context attestation"
    $attestationSchemaVersion = Get-StandardValidationRequiredProperty -Object $attestation -Name 'schemaVersion' -Context "$Context attestation"
    if (($attestationSchemaVersion -isnot [int] -and $attestationSchemaVersion -isnot [long]) -or [int64]$attestationSchemaVersion -ne 1 -or
        [string]$attestation.attestationType -cne 'trusted-supervisor-semantic-v1' -or
        [string]$attestation.candidateId -cne $CandidateId -or [string]$attestation.evidenceType -cne 'semantic' -or
        [string]$attestation.status -cne [string]$Evidence.status -or [string]$attestation.decision -cne [string]$Evidence.decision -or
        [string]$attestation.provider -cne [string]$Evidence.provider -or [string]$attestation.purpose -cne [string]$Evidence.purpose -or
        [string]$attestation.scope -cne [string]$Evidence.scope -or $attestation.consentGranted -isnot [bool] -or
        [bool]$attestation.consentGranted -ne [bool]$Evidence.consentGranted -or
        [string]$attestation.analyzerIdentity -cne [string]$Evidence.analyzerIdentity -or
        [string]$attestation.analyzerCompleteness -cne [string]$Evidence.analyzerCompleteness -or
        [string]$attestation.findingsSha256 -cne [string]$Evidence.findingsSha256) {
        throw "BLOCKED|$Context attestation does not match the complete semantic result."
    }
    $issuedAt = Assert-StandardValidationLifecycleTimestamp `
        -Value (Get-StandardValidationRequiredProperty -Object $attestation -Name 'issuedAt' -Context "$Context attestation") `
        -Context "$Context attestation"
    $fields = @{
        analyzerCompleteness = [string]$Evidence.analyzerCompleteness
        analyzerIdentity = [string]$Evidence.analyzerIdentity
        candidateId = $CandidateId
        consentGranted = [string]$Evidence.consentGranted
        decision = [string]$Evidence.decision
        evidenceType = 'semantic'
        findingsSha256 = [string]$Evidence.findingsSha256
        issuedAt = $issuedAt
        provider = [string]$Evidence.provider
        purpose = [string]$Evidence.purpose
        scope = [string]$Evidence.scope
        status = [string]$Evidence.status
    }
    Assert-StandardValidationSignedReceipt `
        -Receipt $attestation `
        -ReceiptType 'semantic-v1' `
        -Fields $fields `
        -TrustAnchorRoot $TrustAnchorRoot `
        -Context "$Context attestation"
    return $Evidence
}

function Assert-StandardValidationImportedEvidence {
    param(
        [Parameter(Mandatory = $true)][string] $Path,
        [Parameter(Mandatory = $true)][string] $ExpectedType,
        [Parameter(Mandatory = $true)][string] $CandidateId,
        [Parameter(Mandatory = $true)][string] $TrustAnchorRoot,
        [Parameter(Mandatory = $true)][string] $CandidateRoot,
        [Parameter(Mandatory = $true)][string] $ArtifactsRoot,
        [Parameter(Mandatory = $true)][string] $Context
    )

    $evidence = Get-StandardValidationJson -Path $Path -Context $Context
    if ($evidence -is [array]) { throw "BLOCKED|$Context must be a JSON object." }
    if ($ExpectedType -ceq 'semantic') {
        return Assert-StandardValidationSemanticEvidence `
            -Evidence $evidence `
            -CandidateId $CandidateId `
            -TrustAnchorRoot $TrustAnchorRoot `
            -Context $Context
    }
    if ((Get-StandardValidationProperty -Object $evidence -Name 'schemaVersion') -ne 1 -or
        [string](Get-StandardValidationProperty -Object $evidence -Name 'evidenceType') -cne $ExpectedType -or
        [string](Get-StandardValidationProperty -Object $evidence -Name 'candidateId') -cne $CandidateId) {
        throw "BLOCKED|$Context is not bound to this candidate and evidence type."
    }
    $status = [string](Get-StandardValidationProperty -Object $evidence -Name 'status')
    if ($status -notin @('passed', 'approved', 'authorized')) { throw "BLOCKED|$Context is not a successful evidence result." }
    if ($ExpectedType -ceq 'human-approval') {
        try {
            Assert-StandardValidationHumanApprovalEvidence `
                -Evidence $evidence `
                -CandidateId $CandidateId `
                -TrustAnchorRoot $TrustAnchorRoot `
                -CandidateRoot $CandidateRoot `
                -ArtifactsRoot $ArtifactsRoot `
                -Context $Context
        }
        catch {
            $humanMessage = [string]$_.Exception.Message
            $humanSeparator = $humanMessage.IndexOf('|')
            if ($humanSeparator -gt 0 -and $humanMessage.Substring(0, $humanSeparator) -in @('BLOCKED', 'INVALID', 'FAILED')) {
                $humanMessage = $humanMessage.Substring($humanSeparator + 1)
            }
            throw "BLOCKED|$humanMessage"
        }
    }
    if ($ExpectedType -ceq 'ai-review') {
        try {
            [void](Assert-StandardValidationAiReviewEvidence `
                -Evidence $evidence `
                -CandidateId $CandidateId `
                -TrustAnchorRoot $TrustAnchorRoot `
                -Context $Context)
        }
        catch {
            $aiMessage = [string]$_.Exception.Message
            $aiSeparator = $aiMessage.IndexOf('|')
            if ($aiSeparator -gt 0 -and $aiMessage.Substring(0, $aiSeparator) -in @('BLOCKED', 'INVALID', 'FAILED')) {
                $aiMessage = $aiMessage.Substring($aiSeparator + 1)
            }
            throw "BLOCKED|$aiMessage"
        }
    }
    if ($ExpectedType -in @('publish-install', 'post-install')) {
        try {
            Assert-StandardValidationLifecycleEvidence `
                -Evidence $evidence `
                -ExpectedType $ExpectedType `
                -CandidateId $CandidateId `
                -TrustAnchorRoot $TrustAnchorRoot `
                -CandidateRoot $CandidateRoot `
                -ArtifactsRoot $ArtifactsRoot `
                -Context $Context
        }
        catch {
            $lifecycleMessage = [string]$_.Exception.Message
            $lifecycleSeparator = $lifecycleMessage.IndexOf('|')
            if ($lifecycleSeparator -gt 0 -and $lifecycleMessage.Substring(0, $lifecycleSeparator) -in @('BLOCKED', 'INVALID', 'FAILED')) {
                $lifecycleMessage = $lifecycleMessage.Substring($lifecycleSeparator + 1)
            }
            throw "BLOCKED|$lifecycleMessage"
        }
    }
    return $evidence
}

function Assert-StandardValidationSemanticBridgeV2Evidence {
    param(
        [Parameter(Mandatory = $true)][string] $ConsentRequestPath,
        [Parameter(Mandatory = $true)][string] $ConsentDecisionPath,
        [Parameter(Mandatory = $true)][string] $EvidencePath,
        [Parameter(Mandatory = $true)][string] $PublicKeyPath,
        [Parameter(Mandatory = $true)][string] $ExpectedKeyId,
        [Parameter(Mandatory = $true)][string] $CandidateId,
        [Parameter(Mandatory = $true)][string] $SourceRepository,
        [Parameter(Mandatory = $true)][string] $SourceRevision,
        [Parameter(Mandatory = $true)][string] $BaseRevision,
        [Parameter(Mandatory = $true)][string] $ExpectedCandidateContentSha256,
        [Parameter(Mandatory = $true)][string] $SnapshotRoot,
        [Parameter(Mandatory = $true)] $CandidateInventory,
        [Parameter(Mandatory = $true)][string] $CandidateRoot,
        [Parameter(Mandatory = $true)][string] $ArtifactsRoot,
        [Parameter(Mandatory = $true)][bool] $DevelopmentHarness,
        [Parameter(Mandatory = $true)][guid] $CurrentRunId,
        [hashtable] $ReplayLedger = $null,
        [string] $Context = 'semantic v2 evidence'
    )

    $rsa = $null
    try {
        # A caller-supplied key is deliberately a development-harness seam.  A
        # production trust anchor must be selected and authenticated by the
        # protected supervisor before this bridge can be enabled there.
        if (-not $DevelopmentHarness) {
            throw 'BLOCKED|Semantic bridge v2 accepts caller-supplied public keys only in the development harness.'
        }
        if ([string]::IsNullOrWhiteSpace($ExpectedKeyId) -or $ExpectedKeyId -match '[\x00-\x1F\x7F]') {
            throw 'BLOCKED|Semantic bridge v2 requires a non-empty expected public-key identity.'
        }

        $requestFull = Assert-StandardValidationCanonicalRootPath -Path $ConsentRequestPath -Context "$Context consent request"
        $decisionFull = Assert-StandardValidationCanonicalRootPath -Path $ConsentDecisionPath -Context "$Context consent decision"
        $evidenceFull = Assert-StandardValidationCanonicalRootPath -Path $EvidencePath -Context "$Context evidence"
        $publicKeyFull = Assert-StandardValidationCanonicalRootPath -Path $PublicKeyPath -Context "$Context public key"
        foreach ($path in @(
                [pscustomobject]@{ path = $requestFull; name = 'consent request' },
                [pscustomobject]@{ path = $decisionFull; name = 'consent decision' },
                [pscustomobject]@{ path = $evidenceFull; name = 'evidence' },
                [pscustomobject]@{ path = $publicKeyFull; name = 'public key' })) {
            Assert-StandardValidationOutsideRoot -Path ([string]$path.path) -Root $CandidateRoot -Context "$Context $($path.name)"
            Assert-StandardValidationOutsideRoot -Path ([string]$path.path) -Root $ArtifactsRoot -Context "$Context $($path.name)"
        }
        foreach ($path in @(
                [pscustomobject]@{ path = $requestFull; name = 'consent request' },
                [pscustomobject]@{ path = $decisionFull; name = 'consent decision' },
                [pscustomobject]@{ path = $evidenceFull; name = 'evidence' },
                [pscustomobject]@{ path = $publicKeyFull; name = 'public key' })) {
            Assert-StandardValidationRegularFile -Path ([string]$path.path) -Context "$Context $($path.name)"
        }

        $requestSnapshot = Get-StandardValidationJsonSnapshot -Path $requestFull -Context "$Context consent request" -PreserveDateStrings
        $decisionSnapshot = Get-StandardValidationJsonSnapshot -Path $decisionFull -Context "$Context consent decision" -PreserveDateStrings
        $evidenceSnapshot = Get-StandardValidationJsonSnapshot -Path $evidenceFull -Context "$Context evidence" -PreserveDateStrings
        # Read the key once, alongside the JSON snapshots.  The public key is
        # an authenticated input just like request/decision/evidence; parsing
        # it again from the path would reopen a TOCTOU window before Register.
        $publicKeyBytes = [IO.File]::ReadAllBytes($publicKeyFull)
        $publicKeySha256 = Get-StandardValidationBytesSha256 -Bytes $publicKeyBytes
        $publicKeyUtf8 = New-Object System.Text.UTF8Encoding -ArgumentList @($false, $true)
        $publicKeyXml = $publicKeyUtf8.GetString($publicKeyBytes)
        $request = $requestSnapshot.value
        $decision = $decisionSnapshot.value
        if ($request -is [array] -or $decision -is [array]) {
            throw 'BLOCKED|Semantic bridge v2 consent request and decision must be JSON objects.'
        }

        # Bind the bridge to the candidate currently being validated for the
        # fields the runner actually owns.  The remaining v2 binding fields are
        # intentionally checked by the bridge against the consent decision;
        # this runner does not invent provider, signer, or production tool data.
        $decisionBindings = Get-StandardValidationProperty -Object $decision -Name 'bindings'
        $candidateBinding = if ($null -eq $decisionBindings) { $null } else { Get-StandardValidationProperty -Object $decisionBindings -Name 'candidate' }
        if ($null -eq $candidateBinding) {
            throw 'BLOCKED|Semantic bridge v2 consent decision has no candidate binding.'
        }
        if ([string](Get-StandardValidationProperty -Object $candidateBinding -Name 'candidateId') -cne $CandidateId) {
            throw 'BLOCKED|Semantic bridge v2 candidate binding does not match the current validation candidate.'
        }
        if ([string](Get-StandardValidationProperty -Object $candidateBinding -Name 'sourceRepository') -cne $SourceRepository -or
            [string](Get-StandardValidationProperty -Object $candidateBinding -Name 'sourceRevision') -cne $SourceRevision -or
            [string](Get-StandardValidationProperty -Object $candidateBinding -Name 'baseRevision') -cne $BaseRevision) {
            throw 'BLOCKED|Semantic bridge v2 candidate binding does not match the current source revisions.'
        }
        if ([string](Get-StandardValidationProperty -Object $candidateBinding -Name 'inputInventorySha256') -cne $ExpectedCandidateContentSha256) {
            throw 'BLOCKED|Semantic bridge v2 candidate input inventory does not match the current candidate inventory.'
        }
        if ($CurrentRunId -eq [guid]::Empty) {
            throw 'BLOCKED|Semantic bridge v2 requires a non-empty current validation run ID.'
        }
        $decisionLaunchBinding = Get-StandardValidationProperty -Object $decisionBindings -Name 'launch'
        $decisionLaunchRunIdValue = if ($null -eq $decisionLaunchBinding) {
            $null
        }
        else {
            Get-StandardValidationProperty -Object $decisionLaunchBinding -Name 'resolutionRunId'
        }
        $decisionLaunchRunId = [guid]::Empty
        if ($decisionLaunchRunIdValue -isnot [string] -or
            -not [guid]::TryParse([string]$decisionLaunchRunIdValue, [ref]$decisionLaunchRunId) -or
            $decisionLaunchRunId -eq [guid]::Empty -or
            $decisionLaunchRunId -ne $CurrentRunId) {
            throw 'BLOCKED|Semantic bridge v2 launch binding does not match the current validation run.'
        }

        $modulePath = Join-Path $script:StandardValidationRepositoryRoot 'scripts/StandardSemanticBridge.psm1'
        Assert-StandardValidationRegularFile -Path $modulePath -Context "$Context verifier module"
        try {
            Import-Module -Name $modulePath -Force -ErrorAction Stop
        }
        catch {
            throw "BLOCKED|Semantic bridge v2 verifier could not be loaded: $($_.Exception.Message)"
        }

        # The bridge inventory digest is consent-bound, but the runner also
        # requires the submitted rows to resolve to exact, strict-UTF8 bytes
        # in the verified candidate snapshot before verifier acceptance.
        Assert-StandardValidationSemanticProviderTextInventory `
            -SnapshotRoot $SnapshotRoot `
            -CandidateInventory $CandidateInventory `
            -ProviderTextInventory (Get-StandardValidationProperty -Object $decision -Name 'providerTextInventory') `
            -Scope (Get-StandardValidationProperty -Object $decision -Name 'scope') `
            -ExpectedCandidateContentSha256 $ExpectedCandidateContentSha256 `
            -Context "$Context provider text inventory" | Out-Null

        $canonicalUtf8 = New-Object System.Text.UTF8Encoding($false, $true)
        foreach ($artifact in @(
                [pscustomobject]@{ snapshot = $requestSnapshot; value = $request; name = 'consent request' },
                [pscustomobject]@{ snapshot = $decisionSnapshot; value = $decision; name = 'consent decision' })) {
            $canonicalBytes = $canonicalUtf8.GetBytes((Get-StandardSemanticBridgeCanonicalJson -Value $artifact.value))
            $canonicalSha256 = Get-StandardValidationBytesSha256 -Bytes $canonicalBytes
            if ([string]$artifact.snapshot.sha256 -cne $canonicalSha256) {
                throw "BLOCKED|Semantic bridge v2 $($artifact.name) bytes are not canonical UTF-8 JSON."
            }
        }

        if ([string]::IsNullOrWhiteSpace($publicKeyXml) -or
            $publicKeyXml -notmatch '(?is)^\s*<RSAKeyValue>\s*<Modulus>[^<]+</Modulus>\s*<Exponent>[^<]+</Exponent>\s*</RSAKeyValue>\s*$' -or
            $publicKeyXml -match '(?i)<D(?:\s|>)') {
            throw 'BLOCKED|Semantic bridge v2 public key must be an RSA XML public key without private material.'
        }
        $rsa = [System.Security.Cryptography.RSA]::Create()
        try { $rsa.FromXmlString($publicKeyXml) }
        catch { throw "BLOCKED|Semantic bridge v2 public key could not be parsed: $($_.Exception.Message)" }
        $publicParameters = $rsa.ExportParameters($false)
        if ($null -eq $publicParameters.Modulus -or $publicParameters.Modulus.Length -eq 0 -or
            $null -eq $publicParameters.Exponent -or $publicParameters.Exponent.Length -eq 0) {
            throw 'BLOCKED|Semantic bridge v2 public key does not contain an RSA public key.'
        }

        if ($null -eq $ReplayLedger) { $ReplayLedger = @{} }
        $verification = Test-StandardSemanticBridgeEvidence `
            -EvidenceBytes ([byte[]]$evidenceSnapshot.bytes) `
            -ConsentRequest $request `
            -ConsentDecision $decision `
            -PublicKey $rsa `
            -ExpectedKeyId $ExpectedKeyId `
            -ExpectedBindings $decisionBindings `
            -ExpectedProviderRoute (Get-StandardValidationProperty -Object $decision -Name 'providerRoute') `
            -ExpectedPurpose ([string](Get-StandardValidationProperty -Object $decision -Name 'purpose')) `
            -ExpectedScope (Get-StandardValidationProperty -Object $decision -Name 'scope') `
            -ExpectedProviderTextInventory (Get-StandardValidationProperty -Object $decision -Name 'providerTextInventory') `
            -ReplayLedger $ReplayLedger
        if ($null -eq $verification -or -not [bool]$verification.valid) {
            $reason = if ($null -eq $verification) { 'verifier returned no result.' } else { [string]$verification.reason }
            throw "BLOCKED|Semantic bridge v2 evidence rejected: $reason"
        }

        [void](Register-StandardValidationEvidenceArtifact -Path $requestFull -ExpectedSha256 ([string]$requestSnapshot.sha256) -Context "$Context consent request")
        [void](Register-StandardValidationEvidenceArtifact -Path $decisionFull -ExpectedSha256 ([string]$decisionSnapshot.sha256) -Context "$Context consent decision")
        [void](Register-StandardValidationEvidenceArtifact -Path $evidenceFull -ExpectedSha256 ([string]$evidenceSnapshot.sha256) -Context "$Context evidence")
        [void](Register-StandardValidationEvidenceArtifact -Path $publicKeyFull -ExpectedSha256 $publicKeySha256 -Context "$Context public key")
        return [pscustomobject][ordered]@{
            evidence = $verification.evidence
            evidenceSha256 = [string]$verification.evidenceSha256
            request = $request
            decision = $decision
            requestPath = $requestFull
            decisionPath = $decisionFull
            evidencePath = $evidenceFull
            publicKeyPath = $publicKeyFull
        }
    }
    catch {
        $message = [string]$_.Exception.Message
        if ($message -match '^(?:BLOCKED|INVALID|FAILED)\|') { throw $message }
        throw "BLOCKED|$Context failed closed: $message"
    }
    finally {
        if ($null -ne $rsa) { $rsa.Dispose() }
    }
}

function Assert-StandardValidationContractFiles {
    param(
        [Parameter(Mandatory = $true)][string] $RepositoryRoot,
        [bool] $DevelopmentHarness = $false,
        [string] $TrustAnchorRoot
    )

    $contractPath = Join-Path $RepositoryRoot 'docs/standards/standard-validation-contract-v1.json'
    $contract = Get-StandardValidationJson -Path $contractPath -Context 'central validation contract'
    if ((Get-StandardValidationProperty -Object $contract -Name 'schemaVersion') -ne 1 -or
        [string](Get-StandardValidationProperty -Object $contract -Name 'contract') -cne 'standard-validation-contract-v1') {
        throw 'INVALID|Central validation contract identity is unsupported.'
    }
    $stages = Get-StandardValidationRequiredProperty -Object $contract -Name 'stages' -Context 'central validation contract'
    if ($stages -isnot [array] -or @($stages).Count -ne 10) { throw 'INVALID|Central validation contract must declare ten stages.' }
    for ($index = 0; $index -lt $script:StandardValidationStageDefinitions.Count; $index++) {
        if ([int]$stages[$index].order -ne [int]$script:StandardValidationStageDefinitions[$index].order -or
            [string]$stages[$index].id -cne [string]$script:StandardValidationStageDefinitions[$index].id) {
            throw 'INVALID|Central validation contract stage order is not canonical.'
        }
    }
    $execution = Get-StandardValidationRequiredProperty -Object $contract -Name 'execution' -Context 'central validation contract'
    $toolRoles = Get-StandardValidationRequiredProperty -Object $execution -Name 'productionToolRoles' -Context 'central validation contract'
    Assert-StandardValidationExactPropertySet -Object $toolRoles -Expected @(
        'packageAdapter', 'skillValidator', 'skillTools', 'staticAnalyzer', 'repositoryTests'
    ) -Context 'central validation contract productionToolRoles'
    foreach ($slot in @('packageAdapter', 'skillValidator', 'skillTools', 'staticAnalyzer', 'repositoryTests')) {
        $contractToolName = Get-StandardValidationRequiredProperty -Object $toolRoles -Name $slot -Context "central validation contract productionToolRoles $slot"
        if ($contractToolName -isnot [string] -or
            [string]$contractToolName -cne (Get-StandardValidationExpectedToolName -AdapterSlot $slot)) {
            throw "INVALID|Central validation contract production tool role for '$slot' is not canonical."
        }
    }
    $policyPath = Join-Path $RepositoryRoot 'docs/standards/validation-security-gate.json'
    $policy = Get-StandardValidationJson -Path $policyPath -Context 'canonical validation security gate'
    $authorityGatePath = Join-Path $RepositoryRoot 'scripts/Invoke-StandardAuthorityGate.ps1'
    if (-not (Test-Path -LiteralPath $authorityGatePath -PathType Leaf)) {
        throw 'INVALID|Canonical authority gate is missing.'
    }
    try {
        . $authorityGatePath -DefineFunctionsOnly
        [void](Assert-AuthorityValidationSecurityGate -Policy $policy)
    }
    catch { throw "INVALID|Canonical validation security gate failed authority validation: $($_.Exception.Message)" }
    $policyIds = @($policy.stages | ForEach-Object { [string]$_.id })
    $contractIds = @($stages | ForEach-Object { [string]$_.id })
    if (($policyIds -join ',') -cne ($contractIds -join ',')) { throw 'INVALID|Validation contract and security policy stage orders diverge.' }
    $resolverPath = Join-Path $RepositoryRoot 'scripts/Resolve-StandardValidationTool.ps1'
    $toolchainPath = Join-Path $RepositoryRoot 'docs/standards/validation-toolchain.json'
    $semanticBridgeModulePath = Join-Path $RepositoryRoot 'scripts/StandardSemanticBridge.psm1'
    $semanticBridgeSchemaPath = Join-Path $RepositoryRoot 'docs/standards/schemas/standard-semantic-consent-evidence-v2.schema.json'
    foreach ($authorityFile in @($resolverPath, $toolchainPath, $authorityGatePath, $semanticBridgeModulePath, $semanticBridgeSchemaPath, (Join-Path $RepositoryRoot 'scripts/Invoke-StandardValidation.ps1'))) {
        if (-not (Test-Path -LiteralPath $authorityFile -PathType Leaf)) {
            throw "INVALID|Central authority file is missing: $authorityFile"
        }
    }
    try {
        $LASTEXITCODE = 0
        $resolverJson = (& $resolverPath -ValidatePolicyOnly 2>&1 | Out-String).Trim()
        if ($null -ne $LASTEXITCODE -and [int]$LASTEXITCODE -ne 0) { throw "resolver exit code $LASTEXITCODE" }
        $resolverPolicy = $resolverJson | ConvertFrom-Json
    }
    catch { throw "INVALID|Central validation tool policy could not be verified: $($_.Exception.Message)" }
    if ([string]$resolverPolicy.policy -cne 'latest-stable-per-validation-run' -or
        [string]$resolverPolicy.sourceTrust.enforcement -cne 'exact-approved-source' -or
        [bool]$resolverPolicy.sourceTrust.failClosedOnMismatch -ne $true) {
        throw 'INVALID|Central resolver policy is not the approved latest-stable fail-closed policy.'
    }
    $authorityTrustAnchorRoot = if ($DevelopmentHarness) {
        if ([string]::IsNullOrWhiteSpace($TrustAnchorRoot)) {
            throw 'INVALID|Development harness contract validation requires its caller-owned trust-anchor root.'
        }
        $TrustAnchorRoot
    }
    else {
        Join-Path $script:StandardValidationRepositoryRoot 'docs/standards/trust-anchors'
    }
    $authority = [ordered]@{
        repository = $script:StandardValidationAuthorityRepository
        runnerPath = 'scripts/Invoke-StandardValidation.ps1'
        runnerSha256 = Get-StandardValidationFileSha256 -Path (Join-Path $RepositoryRoot 'scripts/Invoke-StandardValidation.ps1') -Context 'central runner'
        contractPath = 'docs/standards/standard-validation-contract-v1.json'
        contractSha256 = Get-StandardValidationFileSha256 -Path $contractPath -Context 'central validation contract'
        policyPath = 'docs/standards/validation-security-gate.json'
        policySha256 = Get-StandardValidationFileSha256 -Path $policyPath -Context 'canonical validation security gate'
        authorityGatePath = 'scripts/Invoke-StandardAuthorityGate.ps1'
        authorityGateSha256 = Get-StandardValidationFileSha256 -Path $authorityGatePath -Context 'canonical authority gate'
        resolverPath = 'scripts/Resolve-StandardValidationTool.ps1'
        resolverSha256 = Get-StandardValidationFileSha256 -Path $resolverPath -Context 'central tool resolver'
        semanticBridgeModulePath = 'scripts/StandardSemanticBridge.psm1'
        semanticBridgeModuleSha256 = Get-StandardValidationFileSha256 -Path $semanticBridgeModulePath -Context 'semantic bridge verifier module'
        semanticBridgeSchemaPath = 'docs/standards/schemas/standard-semantic-consent-evidence-v2.schema.json'
        semanticBridgeSchemaSha256 = Get-StandardValidationFileSha256 -Path $semanticBridgeSchemaPath -Context 'semantic bridge v2 schema'
        trustAnchors = Get-StandardValidationTrustAnchorEvidence -TrustAnchorRoot $authorityTrustAnchorRoot
    }
    return [pscustomobject][ordered]@{ contract = $contract; contractPath = $contractPath; policy = $policy; policyPath = $policyPath; authority = $authority }
}

function Assert-StandardValidationAuthorityUnchanged {
    param([Parameter(Mandatory = $true)] $Authority)
    $svPhaseTiming = New-StandardValidationPhase -Stage $script:StandardValidationTimingStage -Phase 'authority-integrity' -Silent:(-not $script:StandardValidationTimingEnabled)
    $svPhaseTiming.calls = 1
    $svPhaseState = 'completed'

    try {


    $checks = @(
        [pscustomobject]@{ path = $Authority.runnerPath; sha256 = $Authority.runnerSha256; context = 'central runner' }
        [pscustomobject]@{ path = $Authority.contractPath; sha256 = $Authority.contractSha256; context = 'central validation contract' }
        [pscustomobject]@{ path = $Authority.policyPath; sha256 = $Authority.policySha256; context = 'canonical validation security gate' }
        [pscustomobject]@{ path = $Authority.authorityGatePath; sha256 = $Authority.authorityGateSha256; context = 'canonical authority gate' }
        [pscustomobject]@{ path = $Authority.resolverPath; sha256 = $Authority.resolverSha256; context = 'central tool resolver' }
        [pscustomobject]@{ path = $Authority.semanticBridgeModulePath; sha256 = $Authority.semanticBridgeModuleSha256; context = 'semantic bridge verifier module' }
        [pscustomobject]@{ path = $Authority.semanticBridgeSchemaPath; sha256 = $Authority.semanticBridgeSchemaSha256; context = 'semantic bridge v2 schema' }
    )
    foreach ($check in $checks) {
        $path = Join-Path $script:StandardValidationRepositoryRoot ([string]$check.path)
        $actual = Get-StandardValidationFileSha256 -Path $path -Context "$($check.context) revalidation"
        if ($actual -cne [string]$check.sha256) {
            throw "FAILED|$($check.context) changed during validation."
        }
    }
    $binding = Get-StandardValidationProperty -Object $Authority -Name 'binding'
    if ($null -ne $binding -and [bool](Get-StandardValidationProperty -Object $binding -Name 'verified')) {
        $archivePath = [string](Get-StandardValidationProperty -Object $binding -Name 'archivePath')
        $evidencePath = [string](Get-StandardValidationProperty -Object $binding -Name 'snapshotEvidencePath')
        $archiveExpected = [string](Get-StandardValidationProperty -Object $binding -Name 'archiveSha256')
        $evidenceExpected = [string](Get-StandardValidationProperty -Object $binding -Name 'snapshotEvidenceSha256')
        if ((Get-StandardValidationFileSha256 -Path $archivePath -Context 'authority archive revalidation') -cne $archiveExpected) {
            throw 'FAILED|Authority archive changed during validation.'
        }
        if ((Get-StandardValidationFileSha256 -Path $evidencePath -Context 'authority snapshot evidence revalidation') -cne $evidenceExpected) {
            throw 'FAILED|Authority snapshot evidence changed during validation.'
        }
        foreach ($entry in @((Get-StandardValidationProperty -Object $binding -Name 'selectedFiles'))) {
            $selectedPath = Join-Path $script:StandardValidationRepositoryRoot ([string]$entry.path)
            if ((Get-StandardValidationFileSha256 -Path $selectedPath -Context 'authority selected file revalidation') -cne [string]$entry.sha256) {
                throw "FAILED|Authority selected file changed during validation: $($entry.path)"
            }
        }
    }

    }
    catch {
        $svPhaseState = if ($_.Exception.Message.StartsWith('CANCELLED|',[StringComparison]::Ordinal)) { 'cancelled' } else { 'failed' }
        throw
    }
    finally {
        Complete-StandardValidationPhase -Timing $svPhaseTiming -State $svPhaseState
    }
}

function New-StandardValidationCandidateEvidence {
    param(
        [Parameter(Mandatory = $true)][guid] $RunId,
        [Parameter(Mandatory = $true)][string] $State,
        [Parameter(Mandatory = $true)][int] $ExitCode,
        [Parameter(Mandatory = $true)][bool] $ReleaseEligible,
        $Candidate,
        $Adapter,
        $Authority,
        [Parameter(Mandatory = $true)] $Stages,
        [string] $FailureState,
        [string] $FailureMessage,
        [string] $ArtifactRoot,
        [string] $LockPath,
        [Parameter(Mandatory = $true)][bool] $DevelopmentHarness,
        $LaunchBinding
    )

        $result = [ordered]@{
        schemaVersion = 1
        evidence = 'standard-validation-evidence-v1'
        contract = 'standard-validation-contract-v1'
        runId = $RunId.ToString()
        state = $State
        exitCode = $ExitCode
        releaseEligible = $ReleaseEligible
        candidate = if ($null -eq $Candidate) { [ordered]@{ sourceRepository = 'https://invalid.invalid/invalid/invalid.git'; sourceRevision = ('0' * 40); baseRevision = ('0' * 40); eventName = 'invalid'; candidateId = ('0' * 64); contentSha256 = ('0' * 64); archiveSha256 = ('0' * 64); inventory = @([ordered]@{ path = 'unavailable'; sha256 = ('0' * 64); length = 0 }); activeSkills = @('invalid'); acquisition = [ordered]@{ status = 'unverified'; verified = $false; sourceRepository = 'unavailable'; sourceRevision = 'unavailable'; baseRevision = 'unavailable'; eventName = 'invalid'; archivePath = $null; archiveUrl = $null; archivePrefix = $null; archiveSha256 = ('0' * 64); contentSha256 = $null; evidencePath = $null; evidenceSha256 = ('0' * 64) } } } else { $Candidate }
        adapter = if ($null -eq $Adapter) { [ordered]@{ schemaVersion = 1; sha256 = ('0' * 64); mode = 'production'; canonicalValidatorPath = 'unavailable'; skillsRoot = 'unavailable'; activeSkills = @('invalid') } } else { $Adapter }
        authority = if ($null -eq $Authority) { [ordered]@{ repository = $script:StandardValidationAuthorityRepository; runnerPath = 'scripts/Invoke-StandardValidation.ps1'; runnerSha256 = ('0' * 64); contractPath = 'docs/standards/standard-validation-contract-v1.json'; contractSha256 = ('0' * 64); policyPath = 'docs/standards/validation-security-gate.json'; policySha256 = ('0' * 64); authorityGatePath = 'scripts/Invoke-StandardAuthorityGate.ps1'; authorityGateSha256 = ('0' * 64); resolverPath = 'scripts/Resolve-StandardValidationTool.ps1'; resolverSha256 = ('0' * 64); semanticBridgeModulePath = 'scripts/StandardSemanticBridge.psm1'; semanticBridgeModuleSha256 = ('0' * 64); semanticBridgeSchemaPath = 'docs/standards/schemas/standard-semantic-consent-evidence-v2.schema.json'; semanticBridgeSchemaSha256 = ('0' * 64); trustAnchors = @([ordered]@{ id = 'supervisor'; path = 'docs/standards/trust-anchors/trusted-supervisor-public-key.xml'; sha256 = ('0' * 64) }, [ordered]@{ id = 'humanApproval'; path = 'docs/standards/trust-anchors/human-approval-public-key.xml'; sha256 = ('0' * 64) }); binding = [ordered]@{ status = 'unverified'; verified = $false; repository = $script:StandardValidationAuthorityRepository; revision = $null; archivePath = $null; archiveUrl = $null; archivePrefix = $null; archiveSha256 = ('0' * 64); snapshotEvidencePath = $null; snapshotEvidenceSha256 = ('0' * 64); snapshotInventorySha256 = ('0' * 64); selectedFiles = @() } } } else { $Authority }
        launchBinding = if ($null -eq $LaunchBinding) {
            [ordered]@{ status = if ($DevelopmentHarness) { 'unverified-development-harness' } else { 'unverified-production' }; verified = $false; path = $null; sha256 = ('0' * 64); resolutionRunId = $RunId.ToString(); issuedAt = $null; expiresAt = $null; consumptionPath = $null; consumptionSha256 = ('0' * 64) }
        }
        else {
            [ordered]@{ status = [string]$LaunchBinding.status; verified = [bool]$LaunchBinding.verified; path = [string]$LaunchBinding.path; sha256 = [string]$LaunchBinding.sha256; resolutionRunId = $RunId.ToString(); issuedAt = [string]$LaunchBinding.issuedAt; expiresAt = [string]$LaunchBinding.expiresAt; consumptionPath = [string]$LaunchBinding.consumptionPath; consumptionSha256 = [string]$LaunchBinding.consumptionSha256 }
        }
        stages = $Stages
        artifacts = [ordered]@{
            root = if ([string]::IsNullOrWhiteSpace($ArtifactRoot)) { 'unavailable' } else { $ArtifactRoot }
            lockPath = if ([string]::IsNullOrWhiteSpace($LockPath)) { 'unavailable' } else { $LockPath }
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($FailureState)) {
        $result.failure = [ordered]@{ state = $FailureState; message = if ([string]::IsNullOrWhiteSpace($FailureMessage)) { 'Validation did not pass.' } else { $FailureMessage } }
    }
    return [pscustomobject]$result
}

function Assert-StandardValidationCanonicalLifecycleStages {
    param(
        [Parameter(Mandatory = $true)] $Stages,
        [Parameter(Mandatory = $true)][string] $Context
    )

    if ($Stages -isnot [array] -or @($Stages).Count -ne $script:StandardValidationStageDefinitions.Count) {
        throw "BLOCKED|$Context must contain exactly ten canonical lifecycle stages."
    }
    for ($index = 0; $index -lt $script:StandardValidationStageDefinitions.Count; $index++) {
        $stage = @($Stages)[$index]
        $definition = $script:StandardValidationStageDefinitions[$index]
        if ($stage.order -isnot [int] -and $stage.order -isnot [long]) {
            throw "BLOCKED|$Context stage $($index + 1) order is not typed."
        }
        if ([int]$stage.order -ne [int]$definition.order -or
            [string]$stage.id -cne [string]$definition.id) {
            throw "BLOCKED|$Context stage $($index + 1) is not in canonical order."
        }
        $allowedStatuses = if ([int]$definition.order -eq 6) { @('passed', 'not-applicable') } else { @('passed') }
        if ([string]$stage.status -notin $allowedStatuses) {
            throw "BLOCKED|$Context stage '$($definition.id)' must be passed for release eligibility."
        }
    }
    return $true
}

function Assert-StandardValidationReleaseEligibility {
    param(
        [Parameter(Mandatory = $true)] $Candidate,
        [Parameter(Mandatory = $true)] $Authority,
        [Parameter(Mandatory = $true)] $Stages,
        [Parameter(Mandatory = $true)][bool] $DevelopmentHarness,
        [Parameter(Mandatory = $true)] $LaunchBinding
    )

    if ($DevelopmentHarness) {
        throw 'BLOCKED|Development harness validation is never release-eligible.'
    }
    $acquisition = Get-StandardValidationRequiredProperty -Object $Candidate -Name 'acquisition' -Context 'release eligibility candidate'
    if ([string]$acquisition.status -cne 'verified' -or $acquisition.verified -isnot [bool] -or -not [bool]$acquisition.verified) {
        throw 'BLOCKED|Release eligibility requires verified candidate acquisition.'
    }
    $binding = Get-StandardValidationRequiredProperty -Object $Authority -Name 'binding' -Context 'release eligibility authority'
    if ([string]$binding.status -cne 'verified' -or $binding.verified -isnot [bool] -or -not [bool]$binding.verified) {
        throw 'BLOCKED|Release eligibility requires verified authority binding.'
    }
    if ([string]$LaunchBinding.status -cne 'verified' -or $LaunchBinding.verified -isnot [bool] -or -not [bool]$LaunchBinding.verified) {
        throw 'BLOCKED|Release eligibility requires verified launch binding.'
    }
    $consumptionPath = Get-StandardValidationRequiredProperty -Object $LaunchBinding -Name 'consumptionPath' -Context 'release eligibility launch binding'
    $consumptionSha256 = Get-StandardValidationRequiredProperty -Object $LaunchBinding -Name 'consumptionSha256' -Context 'release eligibility launch binding'
    if ($consumptionPath -isnot [string] -or [string]::IsNullOrWhiteSpace([string]$consumptionPath)) {
        throw 'BLOCKED|Release eligibility requires a consumed launch-binding marker path.'
    }
    Assert-StandardValidationSha256 -Value $consumptionSha256 -Context 'release eligibility launch-binding consumption marker'
    if ([string]$consumptionSha256 -ceq ('0' * 64)) {
        throw 'BLOCKED|Release eligibility requires a consumed launch-binding marker.'
    }
    [void](Assert-StandardValidationCanonicalLifecycleStages -Stages $Stages -Context 'release eligibility stages')
    return $true
}

function Invoke-StandardCoreGit {
    param(
        [Parameter(Mandatory = $true)][string] $RepositoryRoot,
        [Parameter(Mandatory = $true)][string] $WorkingDirectory,
        [Parameter(Mandatory = $true)][string[]] $Arguments,
        [int] $TimeoutSeconds = 30,
        [int[]] $AllowedExitCodes = @(0)
    )

    $gitCommand = Get-Command -Name 'git.exe' -ErrorAction SilentlyContinue
    if ($null -eq $gitCommand) { $gitCommand = Get-Command -Name 'git' -ErrorAction Stop }
    $gitPath = if ($gitCommand.PSObject.Properties.Name -contains 'Path') { [string]$gitCommand.Path } else { [string]$gitCommand.Source }
    if ([string]::IsNullOrWhiteSpace($gitPath)) { throw 'INVALID|A trusted Git executable could not be resolved.' }
    $gitArguments = @('-c', ('safe.directory=' + $RepositoryRoot), '-c', 'core.fsmonitor=false', '-c', 'core.quotepath=false', '-C', $RepositoryRoot) + @($Arguments)
    $processWorkingRoot = Assert-StandardValidationCanonicalRootPath -Path $WorkingDirectory -Context 'core Git process working root'
    if (-not (Test-Path -LiteralPath $processWorkingRoot -PathType Container)) { throw 'INVALID|The core Git process working root is not a directory.' }
    $processResult = Invoke-StandardValidationProcess `
        -Command $gitPath `
        -Arguments $gitArguments `
        -WorkingDirectory $processWorkingRoot `
        -Environment @{} `
        -TimeoutSeconds $TimeoutSeconds `
        -CoreLifecycleOnly
    if (-not [bool]$processResult.cleanedUp) { throw 'FAILED|The owned Git process did not clean up.' }
    if ([string]$processResult.status -notin @('passed', 'failed') -or
        $AllowedExitCodes -notcontains [int]$processResult.exitCode) {
        $diagnostic = [string]$processResult.stderr
        if ([string]::IsNullOrWhiteSpace($diagnostic)) { $diagnostic = [string]$processResult.stdout }
        throw "INVALID|Git source binding command failed (exit=$($processResult.exitCode)): $diagnostic"
    }
    return $processResult
}

function ConvertTo-StandardCoreRepositoryIdentity {
    param([Parameter(Mandatory = $true)][string] $Value, [Parameter(Mandatory = $true)][string] $Context)

    $text = $Value.Trim()
    $hostName = $null
    $path = $null
    if ($text -match '^git@([^:]+):([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)(?:\.git)?$') {
        $hostName = [string]$Matches[1]
        $path = [string]$Matches[2]
    }
    elseif ($text -match '^ssh://git@([^/]+)/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)(?:\.git)?$') {
        $hostName = [string]$Matches[1]
        $path = [string]$Matches[2]
        if ($hostName -match ':22$') { $hostName = $hostName.Substring(0, $hostName.Length - 3) }
    }
    else {
        $uri = $null
        if (-not [Uri]::TryCreate($text, [UriKind]::Absolute, [ref]$uri) -or
            $uri.Scheme -cne 'https' -or -not [string]::IsNullOrEmpty($uri.UserInfo) -or
            -not [string]::IsNullOrEmpty($uri.Query) -or -not [string]::IsNullOrEmpty($uri.Fragment)) {
            throw "INVALID|$Context origin is not an equivalent canonical HTTPS or GitHub SSH repository URL."
        }
        $hostName = [string]$uri.Host
        $path = [string]$uri.AbsolutePath.Trim('/') -replace '\.git$', ''
    }
    $path = $path -replace '\.git$', ''
    if ([string]::IsNullOrWhiteSpace($hostName) -or $path -notmatch '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$') {
        throw "INVALID|$Context origin is not an equivalent repository URL."
    }
    return ($hostName.ToLowerInvariant() + '/' + $path.ToLowerInvariant())
}

function Get-StandardCoreNulRecords {
    param([AllowEmptyString()][string] $Value)

    if ([string]::IsNullOrEmpty($Value)) { return }
    return @($Value.Split([char[]]@([char]0), [StringSplitOptions]::RemoveEmptyEntries))
}

function Get-StandardCoreTrackedInventory {
    param(
        [Parameter(Mandatory = $true)][string] $CandidateRoot,
        [Parameter(Mandatory = $true)][string] $ProcessWorkingRoot,
        [Parameter(Mandatory = $true)][string] $ExpectedSourceRevision,
        [Parameter(Mandatory = $true)][string] $ExpectedBaseRevision,
        [Parameter(Mandatory = $true)][string] $SourceRepository,
        [Parameter(Mandatory = $true)][bool] $AllowDevelopmentContent
    )

    return Invoke-StandardValidationTimedPhase -Stage $script:StandardValidationTimingStage -Phase 'candidate-inventory' -Silent:(-not $script:StandardValidationTimingEnabled) -Action {
    param($svPhaseTiming)
    $svPhaseTiming.calls = 1

    $headResult = Invoke-StandardCoreGit -RepositoryRoot $CandidateRoot -WorkingDirectory $ProcessWorkingRoot -Arguments @('rev-parse', '--verify', 'HEAD^{commit}')
    $head = ([string]$headResult.stdout).Trim().ToLowerInvariant()
    if ($head -cne $ExpectedSourceRevision) { throw 'BLOCKED|Candidate HEAD does not equal the supplied full SourceRevision.' }
    $baseResult = Invoke-StandardCoreGit -RepositoryRoot $CandidateRoot -WorkingDirectory $ProcessWorkingRoot -Arguments @('rev-parse', '--verify', ($ExpectedBaseRevision + '^{commit}'))
    if (([string]$baseResult.stdout).Trim().ToLowerInvariant() -cne $ExpectedBaseRevision) {
        throw 'INVALID|BaseRevision must resolve to the exact supplied full commit SHA.'
    }
    $ancestryResult = Invoke-StandardCoreGit -RepositoryRoot $CandidateRoot -WorkingDirectory $ProcessWorkingRoot -Arguments @('merge-base', '--is-ancestor', $ExpectedBaseRevision, $ExpectedSourceRevision) -AllowedExitCodes @(0, 1)
    if ([int]$ancestryResult.exitCode -ne 0) { throw 'BLOCKED|BaseRevision is not an ancestor of SourceRevision.' }
    $originResult = Invoke-StandardCoreGit -RepositoryRoot $CandidateRoot -WorkingDirectory $ProcessWorkingRoot -Arguments @('config', '--local', '--get-all', 'remote.origin.url')
    $originValues = @(([string]$originResult.stdout -split "`r?`n") | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
    if ($originValues.Count -ne 1) { throw 'INVALID|Candidate must have exactly one local origin URL.' }
    $expectedIdentity = ConvertTo-StandardCoreRepositoryIdentity -Value $SourceRepository -Context 'SourceRepository'
    $actualIdentity = ConvertTo-StandardCoreRepositoryIdentity -Value ([string]$originValues[0]) -Context 'candidate origin'
    if ($actualIdentity -cne $expectedIdentity) { throw 'BLOCKED|Candidate Git origin does not match SourceRepository.' }

    $treeResult = Invoke-StandardCoreGit -RepositoryRoot $CandidateRoot -WorkingDirectory $ProcessWorkingRoot -Arguments @('ls-tree', '-r', '-z', '--full-tree', $ExpectedSourceRevision)
    $treeByPath = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
    $treeOrdinal = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    $treeNfc = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
    $treeAsciiCase = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
    foreach ($record in @(Get-StandardCoreNulRecords -Value ([string]$treeResult.stdout))) {
        $tab = $record.IndexOf([char]9)
        if ($tab -le 0 -or $tab -ge ($record.Length - 1)) { throw 'INVALID|Git HEAD tree contains a malformed tracked-file record.' }
        $header = $record.Substring(0, $tab)
        $path = $record.Substring($tab + 1)
        $parts = $header.Split([char[]]@(' '), [StringSplitOptions]::RemoveEmptyEntries)
        if ($parts.Count -ne 3 -or $parts[1] -cne 'blob' -or $parts[0] -notin @('100644', '100755') -or $parts[2] -notmatch '^[a-f0-9]{40,64}$') {
            throw "INVALID|Git HEAD contains a non-regular, symlink, submodule, or unsupported tracked entry: $path"
        }
        Assert-StandardValidationSafeRelativePath -Value $path -Context 'Git HEAD tracked path'
        foreach ($segment in $path.Split('/')) {
            if ($segment -match '[<>:"|?*]' -or $segment.EndsWith('.') -or $segment.EndsWith(' ') -or
                $segment -match '^(?i:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\..*)?$') {
                throw "INVALID|Git HEAD tracked path cannot be represented safely on Windows: $path"
            }
        }
        Assert-StandardValidationInventoryPathCollision -Value $path -OrdinalPaths $treeOrdinal -NfcPaths $treeNfc -AsciiCasePaths $treeAsciiCase -Context 'Git HEAD tracked paths'
        $treeByPath.Add($path, [string]$parts[0])
    }
    if ($treeByPath.Count -eq 0) { throw 'INVALID|Candidate Git HEAD must contain tracked files.' }

    $indexResult = Invoke-StandardCoreGit -RepositoryRoot $CandidateRoot -WorkingDirectory $ProcessWorkingRoot -Arguments @('ls-files', '--stage', '-z')
    $indexByPath = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
    $indexOrdinal = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    $indexNfc = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
    $indexAsciiCase = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
    foreach ($record in @(Get-StandardCoreNulRecords -Value ([string]$indexResult.stdout))) {
        $tab = $record.IndexOf([char]9)
        if ($tab -le 0 -or $tab -ge ($record.Length - 1)) { throw 'INVALID|Git index contains a malformed tracked-file record.' }
        $header = $record.Substring(0, $tab)
        $path = $record.Substring($tab + 1)
        $match = [regex]::Match($header, '^(100644|100755) ([a-f0-9]{40,64}) 0$')
        if (-not $match.Success) { throw "INVALID|Git index contains an unsupported mode or non-stage-zero entry: $path" }
        Assert-StandardValidationSafeRelativePath -Value $path -Context 'Git index tracked path'
        Assert-StandardValidationInventoryPathCollision -Value $path -OrdinalPaths $indexOrdinal -NfcPaths $indexNfc -AsciiCasePaths $indexAsciiCase -Context 'Git index tracked paths'
        if (-not $treeByPath.ContainsKey($path) -or $treeByPath[$path] -cne $match.Groups[1].Value) {
            throw "INVALID|Git index path/mode set differs from the pinned SourceRevision: $path"
        }
        $indexByPath.Add($path, [string]$match.Groups[1].Value)
    }
    if ($indexByPath.Count -ne $treeByPath.Count) { throw 'INVALID|Git index file set differs from the pinned SourceRevision.' }
    foreach ($path in $treeByPath.Keys) { if (-not $indexByPath.ContainsKey($path)) { throw "INVALID|Git index is missing a pinned file: $path" } }

    $untrackedResult = Invoke-StandardCoreGit -RepositoryRoot $CandidateRoot -WorkingDirectory $ProcessWorkingRoot -Arguments @('ls-files', '--others', '--exclude-standard', '-z')
    $untracked = @(Get-StandardCoreNulRecords -Value ([string]$untrackedResult.stdout))
    if ($untracked.Count -gt 0) { throw 'INVALID|Candidate contains untracked source files. They are not inventoried or copied into the core snapshot.' }
    if (-not $AllowDevelopmentContent) {
        $worktreeDiff = Invoke-StandardCoreGit -RepositoryRoot $CandidateRoot -WorkingDirectory $ProcessWorkingRoot -Arguments @('diff', '--no-ext-diff', '--no-textconv', '--quiet', $ExpectedSourceRevision, '--') -AllowedExitCodes @(0, 1)
        $indexDiff = Invoke-StandardCoreGit -RepositoryRoot $CandidateRoot -WorkingDirectory $ProcessWorkingRoot -Arguments @('diff', '--no-ext-diff', '--no-textconv', '--cached', '--quiet', $ExpectedSourceRevision, '--') -AllowedExitCodes @(0, 1)
        if ([int]$worktreeDiff.exitCode -ne 0 -or [int]$indexDiff.exitCode -ne 0) {
            throw 'INVALID|Candidate tracked content is modified; use -AllowDevelopmentContent only for an explicitly local development run.'
        }
    }

    $inventory = New-Object 'System.Collections.Generic.List[object]'
    foreach ($path in @($treeByPath.Keys | Sort-Object)) {
        $sourcePath = Join-Path $CandidateRoot ($path.Replace('/', [IO.Path]::DirectorySeparatorChar))
        [void](Assert-StandardValidationCanonicalRootPath -Path $sourcePath -Context "candidate tracked path '$path'")
        Assert-StandardValidationRegularFile -Path $sourcePath -Context "candidate tracked path '$path'"
        $file = Get-Item -Force -LiteralPath $sourcePath -ErrorAction Stop
        $svPhaseTiming.files++
        try { $svPhaseTiming.bytes += [long]$file.Length } catch { }
        $inventory.Add([pscustomobject][ordered]@{
            path = $path
            sha256 = Get-StandardValidationFileSha256 -Path $sourcePath -Context "candidate tracked path '$path'"
            length = [int64]$file.Length
        })
        Update-StandardValidationPhase -Timing $svPhaseTiming -Calls 0
    }
    return [pscustomobject][ordered]@{
        sourceRevision = $head
        baseRevision = $ExpectedBaseRevision
        repository = $SourceRepository
        inventory = (Sort-StandardValidationInventory -Inventory $inventory.ToArray())
        contentSha256 = Get-StandardValidationInventorySha256 -Inventory $inventory.ToArray()
        contentMode = if ($AllowDevelopmentContent) { 'development' } else { 'immutable-source' }
    }
    }
}

function Get-StandardCoreActiveSkillIds {
    param([Parameter(Mandatory = $true)][string] $SkillsRoot, [Parameter(Mandatory = $true)] $Inventory)

    Assert-StandardValidationSafeRelativePath -Value $SkillsRoot -Context 'core adapter skillsRoot'
    $prefix = $SkillsRoot + '/'
    $ids = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    $skillFiles = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach ($entry in @($Inventory)) {
        $path = [string]$entry.path
        if (-not $path.StartsWith($prefix, [StringComparison]::Ordinal)) { continue }
        $tail = $path.Substring($prefix.Length)
        $separator = $tail.IndexOf('/')
        if ($separator -le 0) { throw "INVALID|Tracked content directly under skillsRoot is not a Skill directory: $path" }
        $id = $tail.Substring(0, $separator)
        if ($id -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') { throw "INVALID|Unsafe tracked Skill ID: $id" }
        [void]$ids.Add($id)
        if ($tail -ceq ($id + '/SKILL.md')) { [void]$skillFiles.Add($id) }
    }
    if ($ids.Count -eq 0) { throw 'INVALID|The verified tracked inventory has no active Skills under skillsRoot.' }
    foreach ($id in $ids) { if (-not $skillFiles.Contains($id)) { throw "INVALID|Tracked Skill '$id' has no SKILL.md." } }
    return ,@($ids | Sort-Object)
}

function Copy-StandardCoreTrackedSnapshot {
    param(
        [Parameter(Mandatory = $true)][string] $CandidateRoot,
        [Parameter(Mandatory = $true)][string] $SnapshotRoot,
        [Parameter(Mandatory = $true)] $Inventory
    )

    if (Test-Path -LiteralPath $SnapshotRoot) { throw 'INVALID|The run-owned snapshot path already exists.' }
    [void][IO.Directory]::CreateDirectory($SnapshotRoot)
    foreach ($entry in @($Inventory)) {
        $relative = [string]$entry.path
        Assert-StandardValidationSafeRelativePath -Value $relative -Context 'core snapshot tracked path'
        $sourcePath = Join-Path $CandidateRoot ($relative.Replace('/', [IO.Path]::DirectorySeparatorChar))
        $destinationPath = Join-Path $SnapshotRoot ($relative.Replace('/', [IO.Path]::DirectorySeparatorChar))
        if (-not (Test-StandardValidationPathWithin -Path $destinationPath -Root $SnapshotRoot)) { throw "INVALID|Tracked snapshot path escaped its run-owned root: $relative" }
        [void](Assert-StandardValidationCanonicalRootPath -Path $sourcePath -Context "candidate tracked path '$relative'")
        Assert-StandardValidationRegularFile -Path $sourcePath -Context "candidate tracked path '$relative'"
        $beforeHash = Get-StandardValidationFileSha256 -Path $sourcePath -Context "candidate pre-copy tracked path '$relative'"
        if ($beforeHash -cne [string]$entry.sha256) { throw "BLOCKED|Candidate tracked path changed before snapshot copy: $relative" }
        $parent = [IO.Path]::GetDirectoryName($destinationPath)
        [void][IO.Directory]::CreateDirectory($parent)
        [void](Assert-StandardValidationCanonicalRootPath -Path $destinationPath -Context "core snapshot path '$relative'")
        $sourceStream = $null
        $targetStream = $null
        try {
            $sourceStream = [IO.File]::Open($sourcePath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
            $targetStream = [IO.File]::Open($destinationPath, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
            $sourceStream.CopyTo($targetStream)
            $targetStream.Flush()
        }
        finally {
            if ($null -ne $targetStream) { $targetStream.Dispose() }
            if ($null -ne $sourceStream) { $sourceStream.Dispose() }
        }
        $sourceAfterHash = Get-StandardValidationFileSha256 -Path $sourcePath -Context "candidate post-copy tracked path '$relative'"
        $targetHash = Get-StandardValidationFileSha256 -Path $destinationPath -Context "core snapshot tracked path '$relative'"
        if ($sourceAfterHash -cne [string]$entry.sha256 -or $targetHash -cne [string]$entry.sha256) {
            throw "BLOCKED|Candidate or snapshot tracked path changed during copy: $relative"
        }
    }
}

function Write-StandardCoreCapturedText {
    param([Parameter(Mandatory = $true)][string] $Path, [AllowEmptyString()][string] $Value)

    $bytes = (New-Object Text.UTF8Encoding($false)).GetBytes([string]$Value)
    $fullPath = Get-StandardValidationFullPath -Path $Path -Context 'captured child stream'
    $directory = Open-StandardValidationDirectory ([IO.Path]::GetDirectoryName($fullPath))
    try {
        $file = Open-PlatformFile -ParentLease $directory -Leaf ([IO.Path]::GetFileName($fullPath)) -Access Write -CreateMode CreateNew
        try { $file.WriteNewBytes($bytes) }
        finally { $file.Dispose() }
    } finally { $directory.Dispose() }
    return Get-StandardValidationFileSha256 -Path $Path -Context 'core captured child stream'
}

function Assert-StandardCoreFrozenFiles {
    param([Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]] $Files)
    if ($Files.Count -eq 0) { throw 'INVALID|Source validation requires frozen tool files.' }
    $timing = New-StandardValidationPhase -Stage $script:StandardValidationTimingStage -Phase 'frozen-files' -Silent:(-not $script:StandardValidationTimingEnabled)
    $timing.calls = 1
    $pathTiming = New-StandardValidationPhase -Stage $script:StandardValidationTimingStage -Phase 'frozen-file-paths' -Aggregate -Silent:(-not $script:StandardValidationTimingEnabled)
    $hashTiming = New-StandardValidationPhase -Stage $script:StandardValidationTimingStage -Phase 'frozen-file-hashes' -Aggregate -Silent:(-not $script:StandardValidationTimingEnabled)
    $state = 'completed'
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    try {
        foreach ($file in $Files) {
            Assert-StandardValidationExactPropertySet -Object $file -Expected @('path', 'sha256') -Context 'source frozen file'
            $pathStarted = [Diagnostics.Stopwatch]::GetTimestamp()
            $item = $null
            try {
                $canonicalPath = Assert-StandardValidationCanonicalRootPath -Path ([string]$file.path) -Context 'source frozen file'
                if (-not [IO.Path]::IsPathRooted([string]$file.path) -or -not $seen.Add($canonicalPath)) { throw 'INVALID|Duplicate or relative source frozen file.' }
                Assert-StandardValidationRegularFile -Path $canonicalPath -Context 'source frozen file'
                $item = Get-Item -Force -LiteralPath $canonicalPath -ErrorAction Stop
            }
            finally {
                $pathTiming.ticks += [Diagnostics.Stopwatch]::GetTimestamp() - $pathStarted
                Update-StandardValidationPhase -Timing $pathTiming -Calls 1 -Files 1
            }
            Assert-StandardValidationSha256 -Value ([string]$file.sha256) -Context 'source frozen file'
            $hashStarted = [Diagnostics.Stopwatch]::GetTimestamp()
            try {
                if ((Get-StandardValidationFileSha256 -Path $canonicalPath -Context 'source frozen file') -cne [string]$file.sha256) { throw "BLOCKED|Source frozen file changed: $canonicalPath" }
            }
            finally {
                $hashTiming.ticks += [Diagnostics.Stopwatch]::GetTimestamp() - $hashStarted
                Update-StandardValidationPhase -Timing $hashTiming -Calls 1 -Files 1 -Bytes ([long]$item.Length)
                Update-StandardValidationPhase -Timing $timing -Calls 0 -Files 1 -Bytes ([long]$item.Length)
            }
        }
    }
    catch {
        $state = if ($_.Exception.Message.StartsWith('CANCELLED|', [StringComparison]::Ordinal)) { 'cancelled' } else { 'failed' }
        throw
    }
    finally {
        Complete-StandardValidationPhase -Timing $pathTiming -State $state
        Complete-StandardValidationPhase -Timing $hashTiming -State $state
        Complete-StandardValidationPhase -Timing $timing -State $state
    }
}

function New-StandardCoreTrustedFileBinding {
    param(
        [Parameter(Mandatory = $true)][string] $FilePath,
        [Parameter(Mandatory = $true)][string] $ExecutablePath,
        [Parameter(Mandatory = $true)][object[]] $FrozenFiles,
        [Parameter(Mandatory = $true)][string] $TrustedToolRoot,
        [Parameter(Mandatory = $true)][string] $CandidateRoot,
        [Parameter(Mandatory = $true)][string] $ArtifactsRoot,
        [Parameter(Mandatory = $true)][string] $AuthorityRoot,
        [Parameter(Mandatory = $true)][string] $Context
    )

    $expectedHostName = if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' }
    if (-not [string]::Equals([IO.Path]::GetFileName($ExecutablePath), $expectedHostName, [StringComparison]::OrdinalIgnoreCase)) {
        throw "INVALID|$Context trusted -File requires pwsh as the core check executable."
    }
    if (-not [IO.Path]::IsPathRooted($FilePath)) { throw "INVALID|$Context trusted -File path must be absolute." }
    $canonicalPath = Assert-StandardValidationCanonicalRootPath -Path $FilePath -Context "$Context trusted -File"
    $comparison = Get-StandardValidationPathComparison -Paths @($FilePath, $canonicalPath)
    if (-not [string]::Equals($FilePath, $canonicalPath, $comparison)) {
        throw "INVALID|$Context trusted -File path must already be canonical."
    }
    Assert-StandardValidationRegularFile -Path $canonicalPath -Context "$Context trusted -File"
    if (-not (Test-StandardValidationPathWithin -Path $canonicalPath -Root $TrustedToolRoot -IncludeRoot)) {
        throw "INVALID|$Context trusted -File must be within TrustedToolRoot."
    }
    foreach ($rootBinding in @(
        @{ Root = $CandidateRoot; Name = 'candidate' },
        @{ Root = $ArtifactsRoot; Name = 'artifacts' },
        @{ Root = $AuthorityRoot; Name = 'authority' }
    )) {
        if (Test-StandardValidationPathWithin -Path $canonicalPath -Root ([string]$rootBinding.Root) -IncludeRoot) {
            throw "INVALID|$Context trusted -File must be outside the $($rootBinding.Name) root."
        }
    }

    $fileBindings = @($FrozenFiles | Where-Object {
        if ($null -eq $_ -or $_.path -isnot [string] -or $_.sha256 -isnot [string] -or
            -not [IO.Path]::IsPathRooted([string]$_.path)) { return $false }
        $frozenPath = Get-StandardValidationFullPath -Path ([string]$_.path) -Context "$Context frozen file"
        [string]::Equals($frozenPath, $canonicalPath, $comparison)
    })
    if ($fileBindings.Count -ne 1) { throw "INVALID|$Context trusted -File must have one exact sourceValidation.frozenFiles path binding." }
    $expectedSha256 = [string]$fileBindings[0].sha256
    Assert-StandardValidationSha256 -Value $expectedSha256 -Context "$Context trusted -File frozen hash"
    if ((Get-StandardValidationFileSha256 -Path $canonicalPath -Context "$Context trusted -File") -cne $expectedSha256) {
        throw "BLOCKED|$Context trusted -File hash differs from sourceValidation.frozenFiles."
    }

    $parent = Open-StandardValidationDirectory ([IO.Path]::GetDirectoryName($canonicalPath))
    try {
        $file = Open-PlatformFile -ParentLease $parent -Leaf ([IO.Path]::GetFileName($canonicalPath)) -Access Read -CreateMode OpenExisting
        try { Assert-PlatformFileIdentity -Lease $file -Expected $file.Observation -SingleLink -VerifyPath | Out-Null }
        finally { $file.Dispose() }
    }
    finally { $parent.Dispose() }
    if ((Get-StandardValidationFileSha256 -Path $canonicalPath -Context "$Context trusted -File identity revalidation") -cne $expectedSha256) {
        throw "BLOCKED|$Context trusted -File changed during identity validation."
    }
    return [pscustomobject][ordered]@{ path = $canonicalPath; sha256 = $expectedSha256 }
}

function Get-StandardCoreSourceToolGroups {
    param([Parameter(Mandatory = $true)][hashtable] $Receipts, [Parameter(Mandatory = $true)][object[]] $FrozenFiles)
    $names = @($Receipts.Keys | Sort-Object -CaseSensitive)
    $roots = @{}
    $assetPaths = @{}
    $adjacent = @{}
    foreach ($name in $names) {
        $adjacent[$name] = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
        $receipt = $Receipts[$name]
        $root = Assert-StandardValidationCanonicalRootPath -Path ([string]$receipt.installRoot) -Context "source $name installed root"
        if (-not (Test-Path -LiteralPath $root -PathType Container)) { throw "BLOCKED|Source $name installed root is missing." }
        $roots[$name] = $root
        $paths = New-Object 'System.Collections.Generic.List[string]'
        foreach ($property in @(
            @('executablePath'),
            @('launcher','shimPath'), @('launcher','payloadPath'), @('launcher','runtimePath')
        )) {
            $value = $receipt
            $exists = $true
            foreach ($propertyName in $property) {
                if (-not (Test-StandardValidationHasProperty -Object $value -Name $propertyName)) { $exists = $false; break }
                $value = Get-StandardValidationProperty -Object $value -Name $propertyName
            }
            if ($exists -and $value -is [string] -and -not [string]::IsNullOrWhiteSpace([string]$value)) {
                if (-not [IO.Path]::IsPathRooted([string]$value)) { throw "INVALID|Source $name dependency paths must be absolute." }
                $canonical = Get-StandardValidationFullPath -Path ([string]$value) -Context "source $name dependency path"
                if (-not $paths.Contains($canonical)) { $paths.Add($canonical) }
            }
        }
        $assetPaths[$name] = @($paths.ToArray())
    }
    # Tool installations are coupled only when their installed roots overlap.
    # External launch assets remain separate per-file controls and never force
    # an otherwise independent tool closure to be enumerated.
    for ($left = 0; $left -lt $names.Count; $left++) {
        for ($right = $left + 1; $right -lt $names.Count; $right++) {
            $a = [string]$names[$left]
            $b = [string]$names[$right]
            if ((Test-StandardValidationPathWithin -Path $roots[$a] -Root $roots[$b] -IncludeRoot) -or
                (Test-StandardValidationPathWithin -Path $roots[$b] -Root $roots[$a] -IncludeRoot)) {
                [void]$adjacent[$a].Add($b)
                [void]$adjacent[$b].Add($a)
            }
        }
    }
    $knownExternalAssets = New-Object 'System.Collections.Generic.List[string]'
    foreach ($name in $names) {
        foreach ($assetPath in $assetPaths[$name]) {
            if (Test-StandardValidationPathWithin -Path $assetPath -Root $roots[$name] -IncludeRoot) { continue }
            $assetFullPath = Get-StandardValidationFullPath -Path ([string]$assetPath) -Context "source $name external launch asset"
            $isKnown = $false
            foreach ($knownPath in $knownExternalAssets) {
                if ([string]::Equals($assetFullPath, [string]$knownPath, (Get-StandardValidationPathComparison -Paths @($assetFullPath, [string]$knownPath)))) { $isKnown = $true; break }
            }
            if (-not $isKnown) { $knownExternalAssets.Add($assetFullPath) }
        }
    }
    $sharedFiles = New-Object 'System.Collections.Generic.List[object]'
    foreach ($file in $FrozenFiles) {
        $pathValue = Get-StandardValidationFullPath -Path ([string]$file.path) -Context 'source frozen shared path'
        $insideAnyRoot = $false
        foreach ($toolName in $names) {
            if (Test-StandardValidationPathWithin -Path $pathValue -Root $roots[$toolName] -IncludeRoot) { $insideAnyRoot = $true; break }
        }
        if ($insideAnyRoot) { continue }
        $isKnownExternalAsset = $false
        foreach ($assetPath in $knownExternalAssets) {
            if ([string]::Equals($pathValue, [string]$assetPath, (Get-StandardValidationPathComparison -Paths @($pathValue, [string]$assetPath)))) { $isKnownExternalAsset = $true; break }
        }
        if (-not $isKnownExternalAsset) { $sharedFiles.Add($file) }
    }
    $remaining = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach ($name in $names) { [void]$remaining.Add([string]$name) }
    $groups = New-Object 'System.Collections.Generic.List[object]'
    $byTool = @{}
    while ($remaining.Count -gt 0) {
        $first = [string](@($names | Where-Object { $remaining.Contains([string]$_) } | Select-Object -First 1)[0])
        $queue = New-Object 'System.Collections.Generic.Queue[string]'
        $component = New-Object 'System.Collections.Generic.List[string]'
        [void]$remaining.Remove($first)
        $queue.Enqueue($first)
        while ($queue.Count -gt 0) {
            $current = $queue.Dequeue()
            $component.Add($current)
            foreach ($neighbor in $adjacent[$current]) {
                if ($remaining.Remove([string]$neighbor)) { $queue.Enqueue([string]$neighbor) }
            }
        }
        $members = @($component.ToArray() | Sort-Object -CaseSensitive)
        $groupRoots = New-Object 'System.Collections.Generic.List[string]'
        foreach ($member in $members) {
            if (-not $groupRoots.Contains([string]$roots[$member])) { $groupRoots.Add([string]$roots[$member]) }
        }
        $rootFiles = New-Object 'System.Collections.Generic.List[object]'
        foreach ($file in $FrozenFiles) {
            $pathValue = Get-StandardValidationFullPath -Path ([string]$file.path) -Context 'source frozen group path'
            foreach ($groupRoot in $groupRoots) {
                if (Test-StandardValidationPathWithin -Path $pathValue -Root $groupRoot -IncludeRoot) {
                    $rootFiles.Add($file)
                    break
                }
            }
        }
        $externalAssets = New-Object 'System.Collections.Generic.List[object]'
        foreach ($member in $members) {
            foreach ($assetPath in $assetPaths[$member]) {
                $insideMemberRoot = Test-StandardValidationPathWithin -Path $assetPath -Root $roots[$member] -IncludeRoot
                if ($insideMemberRoot) { continue }
                $assetMatches = @($FrozenFiles | Where-Object {
                    [string]::Equals((Get-StandardValidationFullPath -Path ([string]$_.path) -Context 'source frozen asset path'), [string]$assetPath,
                        (Get-StandardValidationPathComparison -Paths @([string]$_.path, [string]$assetPath)))
                })
                if ($assetMatches.Count -ne 1) { throw "INVALID|Source $member external launch asset is not frozen exactly once." }
                $externalAssets.Add($assetMatches[0])
            }
        }
        $group = [pscustomobject]@{
            tools = @($members); roots = @($groupRoots.ToArray()); rootFiles = @($rootFiles.ToArray())
            sharedFiles = @($sharedFiles.ToArray()); externalAssets = @($externalAssets.ToArray()); id = ($members -join ';')
        }
        $groups.Add($group)
        foreach ($member in $members) { $byTool[[string]$member] = $group }
    }
    return [pscustomobject]@{ groups = @($groups.ToArray()); byTool = $byTool; externalAssetsByTool = $assetPaths }
}
# Source validation is an explicit use of the existing tool adapters and raw
# process envelope. Ordinary Core does not load, resolve, or dispatch it.
function Assert-StandardCoreSourceToolReceipts {
    param([object[]] $Bindings, [object[]] $FrozenFiles, [string] $RunId,
        [string] $CandidateRoot = $script:StandardValidationRepositoryRoot,
        [string] $ArtifactsRoot = $script:StandardValidationRepositoryRoot,
        [object] $RetainedReceiptMap,
        [string[]] $ToolNames = @(),
        [string[]] $AdditionalPaths = @(), [switch] $ReturnReceiptMap)
    $expectedNames = @('skill-validator','skill-tools','skillspector')
    $receipts = @($Bindings)
    if ($receipts.Count -ne 3) { throw 'INVALID|Source validation requires exactly three frozen tool receipts.' }

    if ($null -ne $RetainedReceiptMap) {
        $timing = New-StandardValidationPhase -Stage $script:StandardValidationTimingStage -Phase 'source-integrity' -Silent:(-not $script:StandardValidationTimingEnabled)
        $receiptHashTiming = New-StandardValidationPhase -Stage $script:StandardValidationTimingStage -Phase 'source-receipt-bytes' -Aggregate -Silent:(-not $script:StandardValidationTimingEnabled)
        $state = 'completed'
        try {
            if ($RetainedReceiptMap.schemaVersion -ne 1 -or [string]$RetainedReceiptMap.runId -cne $RunId -or
                $RetainedReceiptMap.receipts -isnot [hashtable] -or $RetainedReceiptMap.bindings -isnot [hashtable] -or
                $null -eq $RetainedReceiptMap.groups -or $RetainedReceiptMap.groups.byTool -isnot [hashtable]) {
                throw 'INVALID|Retained source receipt map has an unsupported identity.'
            }
            $mapNames = @($RetainedReceiptMap.receipts.Keys | Sort-Object -CaseSensitive)
            $bindingNames = @($RetainedReceiptMap.bindings.Keys | Sort-Object -CaseSensitive)
            if (($mapNames -join ';') -cne (($expectedNames | Sort-Object -CaseSensitive) -join ';') -or
                ($bindingNames -join ';') -cne (($expectedNames | Sort-Object -CaseSensitive) -join ';') -or
                $null -eq $RetainedReceiptMap.groups.byTool['skill-validator'] -or
                $null -eq $RetainedReceiptMap.groups.byTool['skill-tools'] -or
                $null -eq $RetainedReceiptMap.groups.byTool['skillspector']) {
                throw 'INVALID|Retained source receipt map has an incomplete or unknown tool inventory.'
            }
            $seenPaths = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
            foreach ($name in $expectedNames) {
                $binding = $RetainedReceiptMap.bindings[$name]
                Assert-StandardValidationExactPropertySet -Object $binding -Expected @('path','sha256') -Context 'retained source tool receipt'
                $matchingReceipts = @($receipts | Where-Object { [string]$_.path -ceq [string]$binding.path -and [string]$_.sha256 -ceq [string]$binding.sha256 })
                if ($matchingReceipts.Count -ne 1 -or -not $seenPaths.Add([string]$binding.path)) { throw 'INVALID|Current source receipt bindings differ from the setup snapshot.' }
                $frozenMatches = @($FrozenFiles | Where-Object { [string]$_.path -ceq [string]$binding.path -and [string]$_.sha256 -ceq [string]$binding.sha256 })
                if ($frozenMatches.Count -ne 1) { throw 'INVALID|Retained source receipt binding is not frozen.' }
                Assert-StandardValidationCanonicalRootPath -Path ([string]$binding.path) -Context 'retained source tool receipt' | Out-Null
                Assert-StandardValidationRegularFile -Path ([string]$binding.path) -Context 'retained source tool receipt'
                $receiptItem = Get-Item -Force -LiteralPath ([string]$binding.path) -ErrorAction Stop
                $receiptTimingStart = [Diagnostics.Stopwatch]::GetTimestamp()
                try {
                    if ((Get-StandardValidationFileSha256 -Path ([string]$binding.path) -Context 'retained source tool receipt') -cne [string]$binding.sha256) {
                        throw 'BLOCKED|Source resolver receipt bytes changed after their setup binding.'
                    }
                }
                finally {
                    $receiptHashTiming.ticks += [Diagnostics.Stopwatch]::GetTimestamp() - $receiptTimingStart
                    Update-StandardValidationPhase -Timing $receiptHashTiming -Calls 1 -Files 1 -Bytes ([long]$receiptItem.Length)
                }
                $parsed = $RetainedReceiptMap.receipts[$name]
                if ($null -eq $parsed -or [string]$parsed.toolName -cne $name -or [string]$parsed.resolutionRunId -cne $RunId) {
                    throw 'INVALID|Retained source resolver receipt identity differs.'
                }
            }

            $selectedNames = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
            foreach ($value in $ToolNames) {
                $name = if ([string]$value -ceq 'static-analyzer') { 'skillspector' } else { [string]$value }
                if ($name -cnotin $expectedNames -or -not $selectedNames.Add($name)) { throw 'INVALID|Source dispatch selected an unknown or duplicate tool.' }
            }
            $fileMap = @{}
            $addFrozen = {
                param($File, [string] $Context)
                if ($null -eq $File) { return }
                Assert-StandardValidationExactPropertySet -Object $File -Expected @('path','sha256') -Context $Context
                $fullPath = Get-StandardValidationFullPath -Path ([string]$File.path) -Context $Context
                $key = $fullPath.ToUpperInvariant()
                if ($fileMap.ContainsKey($key)) {
                    if ([string]$fileMap[$key].sha256 -cne [string]$File.sha256) { throw 'INVALID|Source validation paths have conflicting frozen hashes.' }
                    return
                }
                $fileMap[$key] = $File
            }
            $receiptPathSet = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
            foreach ($name in $expectedNames) { [void]$receiptPathSet.Add((Get-StandardValidationFullPath -Path ([string]$RetainedReceiptMap.bindings[$name].path) -Context 'source receipt path')) }
            foreach ($file in @($RetainedReceiptMap.groups.byTool['skill-validator'].sharedFiles)) {
                if (-not $receiptPathSet.Contains((Get-StandardValidationFullPath -Path ([string]$file.path) -Context 'source shared control'))) { & $addFrozen $file 'source shared control' }
            }
            $selectedGroups = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
            foreach ($name in $selectedNames) {
                $group = $RetainedReceiptMap.groups.byTool[$name]
                $selectedGroups[[string]$group.id] = $group
            }
            foreach ($group in $selectedGroups.Values) {
                foreach ($file in @($group.rootFiles)) { & $addFrozen $file 'source selected closure file' }
                foreach ($file in @($group.externalAssets)) {
                    if (-not $receiptPathSet.Contains((Get-StandardValidationFullPath -Path ([string]$file.path) -Context 'source external asset'))) { & $addFrozen $file 'source selected external asset' }
                }
            }
            foreach ($pathValue in $AdditionalPaths) {
                if ([string]::IsNullOrWhiteSpace([string]$pathValue) -or -not [IO.Path]::IsPathRooted([string]$pathValue)) { throw 'INVALID|Source dispatch additional paths must be nonempty absolute file paths.' }
                $pathFull = Get-StandardValidationFullPath -Path ([string]$pathValue) -Context 'source dispatch path'
                $additionalMatches = @($FrozenFiles | Where-Object { [string]::Equals((Get-StandardValidationFullPath -Path ([string]$_.path) -Context 'source frozen dispatch path'), $pathFull, (Get-StandardValidationPathComparison -Paths @([string]$_.path, $pathFull))) })
                if ($additionalMatches.Count -ne 1) { throw 'INVALID|Source dispatch path is not frozen exactly once.' }
                & $addFrozen $additionalMatches[0] 'source dispatch path'
            }
            if ($fileMap.Count -gt 0) { Assert-StandardCoreFrozenFiles -Files @($fileMap.Values) }

            foreach ($group in $selectedGroups.Values) {
                foreach ($root in @($group.roots)) {
                    $rootKey = Get-StandardValidationFullPath -Path ([string]$root) -Context 'source selected installed root'
                    Assert-StandardValidationCanonicalRootPath -Path $rootKey -Context 'source selected installed root' | Out-Null
                    Assert-StandardValidationOutsideRoot -Path $rootKey -Root $CandidateRoot -Context 'source installed closure'
                    Assert-StandardValidationOutsideRoot -Path $rootKey -Root $ArtifactsRoot -Context 'source installed closure'
                    $expectedClosures = @()
                    foreach ($member in @($group.tools)) {
                        $receipt = $RetainedReceiptMap.receipts[[string]$member]
                        $receiptRoot = Get-StandardValidationFullPath -Path ([string]$receipt.installRoot) -Context 'source retained installed root'
                        if ([string]::Equals($receiptRoot, $rootKey, (Get-StandardValidationPathComparison -Paths @($receiptRoot,$rootKey)))) { $expectedClosures += [string]$receipt.installedClosureSha256 }
                    }
                    if ($expectedClosures.Count -eq 0 -or @($expectedClosures | Select-Object -Unique).Count -ne 1) { throw 'INVALID|Selected source root has no single authenticated closure binding.' }
                    if ((Get-StandardValidationDirectoryClosureSha256 -Root $rootKey -Context 'source installed closure') -cne $expectedClosures[0]) { throw 'BLOCKED|Source installed tool closure differs from the setup resolver receipt.' }
                }
                foreach ($member in @($group.tools)) {
                    $receipt = $RetainedReceiptMap.receipts[[string]$member]
                    $launcherDigest = Assert-StandardValidationLauncherIntegrity -Launcher $receipt.launcher -ToolName ([string]$member) -CommandPath ([string]$receipt.executablePath) -InstallRoot ([string]$receipt.installRoot) -CandidateRoot $CandidateRoot -ArtifactsRoot $ArtifactsRoot -Context 'retained source resolver receipt'
                    if ($launcherDigest -cne [string]$receipt.launcherDigestSha256) { throw 'BLOCKED|Retained source launcher digest differs.' }
                }
            }
            return $RetainedReceiptMap
        }
        catch { $state = if ($_.Exception.Message.StartsWith('CANCELLED|',[StringComparison]::Ordinal)) { 'cancelled' } else { 'failed' }; throw }
        finally {
            Complete-StandardValidationPhase -Timing $receiptHashTiming -State $state
            Complete-StandardValidationPhase -Timing $timing -State $state
        }
    }

    $policy = (Get-StandardValidationJsonSnapshot -Path (Join-Path $script:StandardValidationRepositoryRoot 'docs/standards/validation-toolchain.json') -Context 'source tool policy').value
    $receiptNames = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    $receiptMap = [pscustomobject]@{ schemaVersion = 1; runId = $RunId; receipts = @{}; bindings = @{}; groups = $null }
    foreach ($binding in $receipts) {
        Assert-StandardValidationExactPropertySet -Object $binding -Expected @('path','sha256') -Context 'source tool receipt'
        $matchingReceipts = @($FrozenFiles | Where-Object { [string]$_.path -ceq [string]$binding.path -and [string]$_.sha256 -ceq [string]$binding.sha256 })
        if ($matchingReceipts.Count -ne 1) { throw 'INVALID|Source tool receipt is not frozen.' }
        $receiptSnapshot = Get-StandardValidationJsonSnapshot -Path ([string]$binding.path) -Context 'source resolver receipt'
        if ([string]$receiptSnapshot.sha256 -cne [string]$binding.sha256) { throw 'BLOCKED|Source resolver receipt snapshot differs from its frozen binding.' }
        $receipt = $receiptSnapshot.value
        foreach ($property in @('schemaVersion','resolvedAtUtc','identityKind','installRoot','executablePath','executableSha256','launcher','launcherDigestSha256')) { [void](Get-StandardValidationRequiredProperty -Object $receipt -Name $property -Context 'source resolver receipt') }
        if (-not (Test-StandardValidationIntegerRange -Value $receipt.schemaVersion -Minimum 1 -Maximum 1)) { throw 'INVALID|Source resolver receipt schema is unsupported.' }
        [void](Assert-StandardValidationLifecycleTimestamp -Value $receipt.resolvedAtUtc -Context 'source resolver receipt')
        $name = [string]$receipt.toolName
        $expectedChannel = if ($name -ceq 'skillspector') { 'approved-source-registry' } else { 'latest-stable' }
        if ($name -cnotin $expectedNames -or -not $receiptNames.Add($name) -or
            [string]$receipt.resolutionRunId -cne $RunId -or $receipt.frozenForRun -isnot [bool] -or -not $receipt.frozenForRun -or
            [string]$receipt.channel -cne $expectedChannel -or [string]$receipt.source -cne [string]$policy.tools.$name.source -or
            [string]::IsNullOrWhiteSpace([string]$receipt.resolvedVersion) -or [string]::IsNullOrWhiteSpace([string]$receipt.resolvedIdentity)) { throw 'INVALID|Source resolver receipt has a wrong run, source, channel, or identity.' }
        $identityKind = switch ($name) {
            'skill-validator' { 'go-module-version-build-info-and-binary-hash' }
            'skill-tools' { 'registry-integrity-and-locked-dependency-closure' }
            'skillspector' { 'release-commit-asset-metadata-dependency-closure-and-executable' }
        }
        if ([string]$receipt.identityKind -cne $identityKind -or [string]$receipt.resolvedVersion -cnotmatch '^v?(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$') { throw 'INVALID|Source resolver receipt does not identify the installed stable tool.' }
        if ($name -ceq 'skillspector') {
            $approvedSourceId = [string](Get-StandardValidationRequiredProperty -Object $receipt -Name 'approvedSourceId' -Context 'source SkillSpector receipt')
            $parserCorrection = [string](Get-StandardValidationRequiredProperty -Object $receipt -Name 'parserCorrection' -Context 'source SkillSpector receipt')
            $registryPath = Join-Path $script:StandardValidationRepositoryRoot ([string]$policy.tools.skillspector.approvedSources)
            $registry = (Get-StandardValidationJsonSnapshot -Path $registryPath -Context 'SkillSpector approved-source registry').value
            if ($approvedSourceId -cne [string]$registry.active) { throw 'INVALID|Source SkillSpector receipt does not name the active approved source entry.' }
            $entryProperty = @($registry.entries.PSObject.Properties | Where-Object { $_.Name -ceq $approvedSourceId })
            if ($entryProperty.Count -ne 1) { throw 'INVALID|Source SkillSpector receipt names an unknown approved source entry.' }
            $entry = $entryProperty[0].Value
            $identityPrefix = 'github:NVIDIA/SkillSpector@' + [string]$entry.releaseTag + '#commit=' + [string]$entry.releaseCommit + '#asset=sha256:' + [string]$entry.wheelSha256 + '#'
            if ([string]$receipt.resolvedVersion -cne [string]$entry.version -or
                $parserCorrection -cne [string]$entry.parserCorrection -or
                -not ([string]$receipt.resolvedIdentity).StartsWith($identityPrefix, [StringComparison]::Ordinal)) {
                throw 'INVALID|Source SkillSpector receipt differs from its approved source entry.'
            }
        }
        if (-not [IO.Path]::IsPathRooted([string]$receipt.installRoot) -or -not [IO.Path]::IsPathRooted([string]$receipt.executablePath) -or
            -not (Test-StandardValidationPathWithin -Path $receipt.executablePath -Root $receipt.installRoot)) { throw 'INVALID|Source resolver executable must be inside its absolute installed root.' }
        Assert-StandardValidationSha256 -Value ([string]$receipt.executableSha256) -Context 'source resolver executable'
        if ($name -ceq 'skill-tools') {
            foreach ($property in @('nodePath','nodeSha256','entryPointPath','entryPointSha256')) { [void](Get-StandardValidationRequiredProperty -Object $receipt -Name $property -Context 'source skill-tools receipt') }
            if ([string]$receipt.launcher.kind -cnotin @('windows-cmd-shim','unix-node-shim') -or
                [string]$receipt.launcher.shimPath -cne [string]$receipt.executablePath -or [string]$receipt.launcher.shimSha256 -cne [string]$receipt.executableSha256 -or
                [string]$receipt.launcher.payloadPath -cne [string]$receipt.entryPointPath -or [string]$receipt.launcher.payloadSha256 -cne [string]$receipt.entryPointSha256 -or
                [string]$receipt.launcher.runtimePath -cne [string]$receipt.nodePath -or [string]$receipt.launcher.runtimeSha256 -cne [string]$receipt.nodeSha256) { throw 'INVALID|Source skill-tools launcher does not bind its executable, payload and Node runtime.' }
        }
        elseif ([string]$receipt.launcher.kind -cne 'direct-executable' -and -not ($name -ceq 'skillspector' -and [string]$receipt.launcher.kind -ceq 'skillspector-python')) { throw 'INVALID|Source native tool requires its direct executable launcher.' }
        $launcherDigest = Assert-StandardValidationLauncherIntegrity -Launcher $receipt.launcher -ToolName $name -CommandPath $receipt.executablePath -InstallRoot $receipt.installRoot -CandidateRoot $CandidateRoot -ArtifactsRoot $ArtifactsRoot -Context 'source resolver receipt'
        Assert-StandardValidationSha256 -Value ([string]$receipt.launcherDigestSha256) -Context 'source launcher digest'
        if ($launcherDigest -cne [string]$receipt.launcherDigestSha256) { throw 'BLOCKED|Source resolver launcher digest differs.' }
        $frozenReceiptPairs = if ($name -ceq 'skill-tools') {
            @(@('entryPointPath','entryPointSha256'),@('nodePath','nodeSha256'))
        }
        else {
            @(@('executablePath','executableSha256'),@('entryPointPath','entryPointSha256'),@('nodePath','nodeSha256'))
        }
        foreach ($pair in $frozenReceiptPairs) {
            if (Test-StandardValidationHasProperty -Object $receipt -Name $pair[0]) {
                if (@($FrozenFiles | Where-Object { [string]$_.path -ceq [string]$receipt.($pair[0]) -and [string]$_.sha256 -ceq [string]$receipt.($pair[1]) }).Count -ne 1) { throw 'INVALID|Source resolver executed file or required payload is not frozen.' }
            }
        }
        if ([string]::IsNullOrWhiteSpace([string]$receipt.installRoot)) { throw 'INVALID|Source tool installed closure is required.' }
        Assert-StandardValidationSha256 -Value ([string]$receipt.installedClosureSha256) -Context 'source installed closure'
        $closure = Get-StandardValidationDirectoryClosureSha256 -Root ([string]$receipt.installRoot) -Context 'source installed closure'
        if ($closure -cne [string]$receipt.installedClosureSha256) { throw 'BLOCKED|Source installed tool closure differs from the resolver receipt.' }
        $receiptMap.receipts[$name] = $receipt
        $receiptMap.bindings[$name] = [pscustomobject]@{ path = [string]$binding.path; sha256 = [string]$binding.sha256 }
    }
    if ($receiptNames.Count -ne 3) { throw 'INVALID|Source resolver receipt inventory is incomplete.' }
    $receiptMap.groups = Get-StandardCoreSourceToolGroups -Receipts $receiptMap.receipts -FrozenFiles $FrozenFiles
    if ($ReturnReceiptMap) { return $receiptMap }
    return
}
function Assert-StandardCoreNativeReports {
    param($Envelope, [string] $ToolId, [string[]] $Skills, [object[]] $Receipts, [string] $RunRoot, [object] $ReceiptMap)
    if ($ToolId -cnotin @('skill-validator','skill-tools','static-analyzer')) { return }
    $name=if ($ToolId -ceq 'static-analyzer') {'skillspector'} else {$ToolId}
    if ($null -ne $ReceiptMap) {
        if ($ReceiptMap.receipts -isnot [hashtable] -or -not $ReceiptMap.receipts.ContainsKey($name)) { throw 'FAILED|Native report retained receipt is missing.' }
        $receipt = $ReceiptMap.receipts[$name]
    }
    else {
        $receiptBindings=@($Receipts | Where-Object { [string](Get-StandardValidationJsonSnapshot -Path $_.path -Context 'native report tool receipt').value.toolName -ceq $name })
        if ($receiptBindings.Count -ne 1) { throw 'FAILED|Native report tool receipt is missing.' }
        $receipt=(Get-StandardValidationJsonSnapshot -Path $receiptBindings[0].path -Context 'native report tool receipt').value
    }
    $command=if ($name -ceq 'skill-tools') {[string]$receipt.nodePath} else {[string]$receipt.executablePath}
    $commandHash=if ($name -ceq 'skill-tools') {[string]$receipt.nodeSha256} else {[string]$receipt.executableSha256}
    $reports=Get-StandardValidationProperty -Object $Envelope -Name 'nativeReports'
    if ($reports -isnot [array] -or @($reports).Count -ne $Skills.Count) { throw 'FAILED|Native tool report inventory is incomplete.' }
    for ($index=0; $index -lt $Skills.Count; $index++) {
        $native=$reports[$index]
        if ([string]$native.skillId -cne $Skills[$index] -or [string]$native.command -cne $command -or [string]$native.commandSha256 -cne $commandHash -or
            -not (Test-StandardValidationIntegerRange -Value $native.exitCode -Minimum 0 -Maximum 0) -or
            -not (Test-StandardValidationPathWithin -Path $native.path -Root $RunRoot) -or
            $native.arguments -isnot [array] -or @($native.arguments).Count -eq 0) { throw 'FAILED|Native tool report, command, exit or package binding changed.' }
        $nativeReportSha256 = Get-StandardValidationFileSha256 -Path $native.path -Context 'native tool report'
        if ($nativeReportSha256 -cne [string]$native.sha256) { throw 'FAILED|Native tool report, command, exit or package binding changed.' }
        if ($name -ceq 'skill-tools' -and [string]$native.arguments[0] -cne [string]$receipt.entryPointPath) { throw 'FAILED|Native skill-tools invocation does not bind its resolved payload.' }
    }
}
function Get-StandardCoreCentralRawTestInventory {
    param([string] $AuthorityRevision, [object[]] $FrozenFiles)
    $root=[string]$script:StandardValidationRepositoryRoot
    $paths=@('tests/third-party-skill-source.Tests.ps1','tests/third-party-source-envelope.Tests.ps1')
    $head=([string](Invoke-StandardCoreGit -RepositoryRoot $root -WorkingDirectory $root -Arguments @('rev-parse','--verify','HEAD^{commit}')).stdout).Trim()
    if ($head -cne $AuthorityRevision) { throw 'FAILED|Central raw test authority revision differs.' }
    $tracked=Invoke-StandardCoreGit -RepositoryRoot $root -WorkingDirectory $root -Arguments (@('ls-files','--error-unmatch','--')+$paths)
    if ((([string]$tracked.stdout -split "`r?`n" | Where-Object {$_} | Sort-Object) -join ';') -cne (($paths | Sort-Object) -join ';')) { throw 'FAILED|Central raw tests are not the complete governed tracked suite.' }
    $diff=Invoke-StandardCoreGit -RepositoryRoot $root -WorkingDirectory $root -Arguments (@('diff','--no-ext-diff','--no-textconv','--quiet',$AuthorityRevision,'--')+$paths) -AllowedExitCodes @(0,1)
    if ($diff.exitCode -ne 0) { throw 'FAILED|Central raw test bytes differ from the authority revision.' }
    $inventory=@()
    foreach ($relative in $paths) {
        $path=Join-Path $root $relative
        Assert-StandardValidationRegularFile -Path $path -Context 'central raw test'
        $hash=Get-StandardValidationFileSha256 -Path $path -Context 'central raw test'
        if (@($FrozenFiles | Where-Object {[string]$_.path -ceq $path -and [string]$_.sha256 -ceq $hash}).Count -ne 1) { throw 'FAILED|Central raw test file is not frozen exactly once.' }
        $inventory += [pscustomobject]@{path=$relative;sha256=$hash}
    }
    return $inventory
}

function Invoke-StandardCoreSourceTools {
    param($Spec, $SkillSet, [string] $RunId, [string] $SourceRevision, [string] $AuthorityRevision,
        [string] $SnapshotRoot, [string] $ContentSha256, [string] $RunRoot,
        [string] $AdapterPath, [string] $AdapterSha256, [string] $ArtifactsRoot,
        [string] $TrustedToolRoot, [int] $TimeoutSeconds, [string] $CancellationPath,
        [Parameter(Mandatory = $true)] $ValidationSecurityPolicy)
    $specFields=@('packageAdapter','skillValidator','skillTools','staticAnalyzer','frozenFiles','toolReceipts')
    $testOwnership=Get-StandardValidationProperty -Object $Spec -Name 'testOwnership'
    if (Test-StandardValidationHasProperty -Object $Spec -Name 'testOwnership') {
        if ($testOwnership -isnot [string] -or $testOwnership -cne 'central-third-party-raw-skill-v1') { throw 'INVALID|Unknown source test ownership.' }
        $specFields += 'testOwnership'
        [void](Get-StandardCoreCentralRawTestInventory -AuthorityRevision $AuthorityRevision -FrozenFiles @($Spec.frozenFiles))
    }
    Assert-StandardValidationExactPropertySet -Object $Spec -Expected $specFields -Context 'source validation dispatch'
    Assert-StandardCoreFrozenFiles -Files @($Spec.frozenFiles)
    $receiptMap = Assert-StandardCoreSourceToolReceipts -Bindings @($Spec.toolReceipts) -FrozenFiles @($Spec.frozenFiles) -RunId $RunId -CandidateRoot $SnapshotRoot -ArtifactsRoot $ArtifactsRoot -ReturnReceiptMap
    $retainedAdapterPath = Join-Path $RunRoot 'source-core-adapter.json'
    [IO.File]::WriteAllBytes($retainedAdapterPath, [IO.File]::ReadAllBytes($AdapterPath))
    if ((Get-StandardValidationFileSha256 -Path $retainedAdapterPath -Context 'source retained adapter') -cne $AdapterSha256) { throw 'BLOCKED|Source adapter changed before retention.' }
    $candidateId = Get-StandardValidationTextSha256 -Value "$SourceRevision`n$ContentSha256`n$AdapterSha256`n$RunId"
    $commands = @{}
    foreach ($slot in @('packageAdapter','skillValidator','skillTools','staticAnalyzer')) {
        $commands[$slot] = Assert-StandardValidationCommandSpec -Spec $Spec.$slot -Context "source $slot" -CandidateRoot $SnapshotRoot -ArtifactsRoot $ArtifactsRoot -TrustedToolRoot $TrustedToolRoot -TrustAnchorRoot $TrustedToolRoot -ExpectedToolName $slot -DevelopmentHarness $true
        $command = $commands[$slot]
        if (@($Spec.frozenFiles | Where-Object { [string]$_.path -ceq [string]$command.command -and [string]$_.sha256 -ceq [string]$command.commandSha256 }).Count -ne 1) { throw 'INVALID|Source dispatch command is not frozen.' }
        foreach ($argument in $command.arguments) {
            if ([IO.Path]::IsPathRooted([string]$argument) -and @($Spec.frozenFiles | Where-Object { [string]$_.path -ceq [string]$argument }).Count -ne 1) { throw 'INVALID|Source dispatch absolute argument is not a frozen file.' }
        }
    }
    $dispatches = @([pscustomobject]@{slot='packageAdapter';tool='package-adapter';skill=$null;stage='package-validation'})
    foreach ($skill in $SkillSet.records) {
        $dispatches += [pscustomobject]@{slot='skillValidator';tool='skill-validator';skill=$skill;stage='package-validation'}
        $dispatches += [pscustomobject]@{slot='skillTools';tool='skill-tools';skill=$skill;stage='package-validation'}
    }
    $dispatches += [pscustomobject]@{slot='staticAnalyzer';tool='static-analyzer';skill=$null;stage='skillspector-static'}
    $events = New-Object 'System.Collections.Generic.List[object]'
    $scannerStatus = 'passed'
    $scannerCoverageComplete = $true
    $platformUnavailableEvidence = $null
    $children = Join-Path $RunRoot 'source-children'
    [void][IO.Directory]::CreateDirectory($children)
    $script:StandardValidationAuthorityEvidence = $null
    $script:StandardValidationLaunchBinding = $null
    $script:StandardValidationEvidenceArtifactLedger.Clear()
    foreach ($dispatch in $dispatches) {
        $selectedTool = if ($dispatch.tool -ceq 'package-adapter') { @() } else { @([string]$dispatch.tool) }
        $dispatchCommand = $commands[$dispatch.slot]
        $dispatchPaths = @([string]$dispatchCommand.command) + @($dispatchCommand.arguments | Where-Object { [IO.Path]::IsPathRooted([string]$_) })
        $receiptMap = Assert-StandardCoreSourceToolReceipts -Bindings @($Spec.toolReceipts) -FrozenFiles @($Spec.frozenFiles) -RunId $RunId -CandidateRoot $SnapshotRoot -ArtifactsRoot $ArtifactsRoot -RetainedReceiptMap $receiptMap -ToolNames $selectedTool -AdditionalPaths $dispatchPaths
        $parameters = @{
            CommandSpec=$commands[$dispatch.slot]; RunRoot=$RunRoot; ChildWorkingRoot=$children;
            StageId=$dispatch.stage; ToolId=$dispatch.tool; CandidateId=$candidateId;
            SnapshotRoot=$SnapshotRoot; ExpectedSnapshotContentSha256=$ContentSha256;
            SkillsRoot=$SkillSet.root; ActiveSkillsText=($SkillSet.ids -join ';');
            OriginalCandidateRoot=$SnapshotRoot; ExpectedCandidateContentSha256=$ContentSha256;
            AdapterPath=$AdapterPath; ExpectedAdapterSha256=$AdapterSha256;
            TimeoutSeconds=$TimeoutSeconds; CancellationPath=$CancellationPath; ExpectedActiveSkills=$SkillSet.ids
        }
        if ($null -ne $dispatch.skill) { $parameters.SkillId=$dispatch.skill.id; $parameters.SkillInventorySha256=$dispatch.skill.inventorySha256 }
        if ($dispatch.tool -ceq 'static-analyzer') {
            $parameters.NativeProbeReceipt = $receiptMap.receipts['skillspector']
            $parameters.NativeProbeReceiptBinding = $receiptMap.bindings['skillspector']
            $parameters.AllowPlatformUnavailable = $true
            $parameters.PlatformUnavailablePolicy = $ValidationSecurityPolicy
            $parameters.HostPlatform = Get-StandardValidationHostPlatform
        }
        $result = Invoke-StandardValidationCommandAndRecord @parameters
        $events.Add($result.event)
        $resultEnvelope = Get-StandardValidationProperty -Object $result -Name 'envelope'
        $resultEnvelopeStatus = [string](Get-StandardValidationProperty -Object $resultEnvelope -Name 'status')
        $nativeSkills=if ($null -eq $dispatch.skill) {@($SkillSet.ids)} else {@([string]$dispatch.skill.id)}
        $receiptMap = Assert-StandardCoreSourceToolReceipts -Bindings @($Spec.toolReceipts) -FrozenFiles @($Spec.frozenFiles) -RunId $RunId -CandidateRoot $SnapshotRoot -ArtifactsRoot $ArtifactsRoot -RetainedReceiptMap $receiptMap -ToolNames $selectedTool -AdditionalPaths $dispatchPaths
        if ($dispatch.tool -ceq 'static-analyzer' -and $resultEnvelopeStatus -ceq 'platform-unavailable') {
            $scannerStatus = 'platform-unavailable'
            $scannerCoverageComplete = $false
            $platformUnavailableEvidence = Assert-StandardValidationSkillSpectorPlatformUnavailableEvidence `
                -Evidence (Get-StandardValidationProperty -Object $resultEnvelope -Name 'platformUnavailableEvidence') `
                -ProbeContext $result.probeContext `
                -Policy $ValidationSecurityPolicy `
                -HostPlatform (Get-StandardValidationHostPlatform)
        }
        else {
            Assert-StandardCoreNativeReports -Envelope $resultEnvelope -ToolId $dispatch.tool -Skills $nativeSkills -Receipts @($Spec.toolReceipts) -RunRoot $RunRoot -ReceiptMap $receiptMap
            if ($dispatch.tool -ceq 'static-analyzer') {
                [void](Assert-StandardValidationStaticExceptions -Envelope $resultEnvelope -SnapshotRoot $SnapshotRoot -ActiveSkills @($SkillSet.ids) -ScannerVersion ([string]$receiptMap.receipts['skillspector'].resolvedVersion) -Context "source $($dispatch.tool)")
            }
            if ([bool](Assert-StandardValidationFindings -Envelope $resultEnvelope -Context "source $($dispatch.tool)")) { throw 'BLOCKED|Source findings require review under the existing severity policy.' }
            if ($dispatch.tool -ceq 'static-analyzer' -and [string](Get-StandardValidationProperty -Object $resultEnvelope -Name 'analyzerCompleteness') -cne 'complete') { throw 'FAILED|Source Static coverage is incomplete.' }
        }
    }
    $sourceResult = [pscustomobject][ordered]@{
        status='passed'; runId=$RunId; candidateId=$candidateId; sourceRevision=$SourceRevision;
        contentSha256=$ContentSha256; authorityRevision=$AuthorityRevision; activeSkills=@($SkillSet.ids);
        scannerStatus=$scannerStatus; coverageComplete=$scannerCoverageComplete; platformUnavailableEvidence=$platformUnavailableEvidence;
        skillsRoot=$SkillSet.relative; toolReceipts=@($Spec.toolReceipts); frozenFiles=@($Spec.frozenFiles); events=@($events.ToArray()); adapterSnapshot=[pscustomobject]@{path=$retainedAdapterPath;sha256=$AdapterSha256}
    }
    if ($null -ne $testOwnership) { $sourceResult | Add-Member -NotePropertyName testOwnership -NotePropertyValue $testOwnership }
    return $sourceResult
}

function Assert-StandardCorePesterTestFileInventory($Cases, [object[]]$SnapshotInventory) {
    # 快照已遞迴列舉隱藏項目。副檔名比對比照 consumer 協調者，在所有平台忽略大小寫。
    $expected = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($entry in $SnapshotInventory) {
        $path = [string]$entry.path
        if ($path -clike 'tests/*' -and $path -ilike '*.Tests.ps1') {
            [void]$expected.Add($path.Substring(6))
        }
    }
    foreach ($field in @('testFileInventory','containerFileInventory','discoveredCaseFileInventory')) {
        $actual = @($Cases.$field)
        if ($expected.Count -eq 0 -or $actual.Count -ne $expected.Count -or -not $expected.SetEquals([string[]]$actual)) {
            throw 'FAILED|Source Pester complete test-file inventory differs.'
        }
    }
}

# Wall time covers the full report reader; observer counters include successful SHA and JSON snapshot operations only, excluding direct ReadAllText calls.
function Assert-StandardCoreSourceCheckReport {
    param($Report, [string] $ExpectedSourceRevision, [string] $ExpectedBaseRevision,
        [string] $ExpectedAuthorityRevision, [string] $ExpectedEventName,
        [string] $ArtifactsRoot, [string] $OutputPath, [int] $ProcessExitCode,
        [Parameter(Mandatory = $true)] $ValidationSecurityPolicy)
    $svReportTiming = New-StandardValidationPhase -Stage $script:StandardValidationTimingStage -Phase 'source-report-binding' -Aggregate -Silent:(-not $script:StandardValidationTimingEnabled)
    $svReportState = 'failed'
    $svPreviousReadObserver = $script:StandardValidationReadObserver
    $script:StandardValidationReadObserver = $svReportTiming
    try {
    if ($ProcessExitCode -ne 0 -or -not (Test-StandardValidationIntegerRange -Value $Report.schemaVersion -Minimum 2 -Maximum 2) -or [string]$Report.evidence -cne 'standard-core-validation-evidence-v2' -or
        [string]$Report.state -cne 'PASS' -or -not (Test-StandardValidationIntegerRange -Value $Report.exitCode -Minimum 0 -Maximum 0) -or $Report.releaseEligible -isnot [bool] -or $Report.releaseEligible -or
        [string]$Report.contentMode -cne 'immutable-source' -or [string]$Report.candidate.contentMode -cne 'immutable-source' -or
        [string]$Report.authority.contentMode -cne 'source' -or [string]$Report.candidate.sourceRevision -cne $ExpectedSourceRevision -or
        [string]$Report.candidate.baseRevision -cne $ExpectedBaseRevision -or [string]$Report.authority.revision -cne $ExpectedAuthorityRevision -or
        [string]$Report.candidate.eventName -cne $ExpectedEventName -or [string]$Report.artifacts.runId -cne [string]$Report.runId -or
        [string]$Report.artifacts.root -cne $ArtifactsRoot -or [string]$Report.artifacts.outputPath -cne $OutputPath) { throw 'FAILED|Source report lacks an exact passing Core binding.' }
    $source = Get-StandardValidationProperty -Object $Report -Name 'sourceValidation'
    if ($null -eq $source -or [string]$source.status -cne 'passed' -or [string]$source.runId -cne [string]$Report.runId -or
        [string]$source.sourceRevision -cne $ExpectedSourceRevision -or [string]$source.authorityRevision -cne $ExpectedAuthorityRevision -or
        [string]$source.contentSha256 -cne [string]$Report.candidate.contentSha256 -or
        (@($source.activeSkills) -join ';') -cne (@($Report.candidate.activeSkills) -join ';') -or @($source.activeSkills).Count -eq 0 -or
        @($source.activeSkills | Select-Object -Unique).Count -ne @($source.activeSkills).Count) { throw 'FAILED|Core-only or mismatched source validation cannot satisfy source checks.' }
    $scannerPlatformUnavailable = [string]$source.scannerStatus -ceq 'platform-unavailable'
    if ([string]$source.scannerStatus -cnotin @('passed', 'platform-unavailable') -or
        $source.coverageComplete -isnot [bool] -or
        ($scannerPlatformUnavailable -and [bool]$source.coverageComplete) -or
        (-not $scannerPlatformUnavailable -and -not [bool]$source.coverageComplete)) {
        throw 'FAILED|Source scanner status and coverage are inconsistent.'
    }
    if (-not $scannerPlatformUnavailable -and $null -ne (Get-StandardValidationProperty -Object $source -Name 'platformUnavailableEvidence')) { throw 'FAILED|Passed source scanner evidence must not include a platform exception.' }
    $snapshotInventory = Get-StandardValidationInventory -Root $Report.artifacts.snapshotRoot -Context 'source report candidate snapshot'
    if ((Get-StandardValidationInventorySha256 -Inventory $snapshotInventory) -cne [string]$Report.candidate.contentSha256) { throw 'FAILED|Source report candidate snapshot content differs.' }
    Assert-StandardCoreFrozenFiles -Files @($source.frozenFiles)
    $expectedId = Get-StandardValidationTextSha256 -Value "$ExpectedSourceRevision`n$($source.contentSha256)`n$($Report.adapter.sha256)`n$($Report.runId)"
    if ([string]$source.candidateId -cne $expectedId) { throw 'FAILED|Source candidate ID does not bind candidate, adapter and run.' }
    $finalReceiptMap = Assert-StandardCoreSourceToolReceipts -Bindings @($source.toolReceipts) -FrozenFiles @($source.frozenFiles) -RunId ([string]$Report.runId) -CandidateRoot $Report.artifacts.snapshotRoot -ArtifactsRoot $ArtifactsRoot -ReturnReceiptMap
    if (-not (Test-StandardValidationPathWithin -Path $source.adapterSnapshot.path -Root $Report.artifacts.runRoot) -or
        [string]$source.adapterSnapshot.sha256 -cne [string]$Report.adapter.sha256) { throw 'FAILED|Source dispatch adapter bytes changed.' }
    $adapterSha256=Get-StandardValidationFileSha256 -Path $source.adapterSnapshot.path -Context 'source retained adapter'
    if ($adapterSha256 -cne [string]$Report.adapter.sha256) { throw 'FAILED|Source dispatch adapter bytes changed.' }
    $adapterSnapshot=Get-StandardValidationJsonSnapshot -Path $source.adapterSnapshot.path -Context 'source retained adapter'
    $adapter=$adapterSnapshot.value
    if ([string]$adapter.adapter -cne 'standard-core-adapter-v2' -or $adapter.schemaVersion -ne 2 -or
        [string]$adapter.skillsRoot -cne [string]$source.skillsRoot -or (@($adapter.activeSkills) -join ';') -cne (@($source.activeSkills) -join ';')) { throw 'FAILED|Source retained adapter identity differs.' }
    foreach ($field in @('toolReceipts','frozenFiles')) {
        if ((ConvertTo-Json -InputObject $adapter.sourceValidation.$field -Depth 20 -Compress) -cne (ConvertTo-Json -InputObject $source.$field -Depth 20 -Compress)) { throw 'FAILED|Source tool identity differs from the dispatched adapter.' }
    }
    $testOwnership=[string](Get-StandardValidationProperty -Object $adapter.sourceValidation -Name 'testOwnership')
    if ($testOwnership -cne [string](Get-StandardValidationProperty -Object $source -Name 'testOwnership') -or
        (Test-StandardValidationHasProperty -Object $adapter.sourceValidation -Name 'testOwnership') -ne (Test-StandardValidationHasProperty -Object $source -Name 'testOwnership') -or
        ((Test-StandardValidationHasProperty -Object $adapter.sourceValidation -Name 'testOwnership') -and $testOwnership -cne 'central-third-party-raw-skill-v1')) { throw 'FAILED|Source test ownership differs from the dispatched adapter.' }
    $testInventory=$snapshotInventory
    $expectedTestScope='complete-unfiltered-tests-tree'
    if ($testOwnership -ceq 'central-third-party-raw-skill-v1') {
        $testInventory=@(Get-StandardCoreCentralRawTestInventory -AuthorityRevision $ExpectedAuthorityRevision -FrozenFiles @($source.frozenFiles))
        $expectedTestScope='complete-central-raw-skill-suite'
    }
    $expected = @('package-validation|package-adapter|')
    foreach ($skill in $source.activeSkills) { $expected += "package-validation|skill-validator|$skill"; $expected += "package-validation|skill-tools|$skill" }
    $expected += 'skillspector-static|static-analyzer|'
    if (@($source.events).Count -ne $expected.Count) { throw 'FAILED|Source process inventory is incomplete.' }
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    for ($index=0; $index -lt $expected.Count; $index++) {
        $eventRecord = @($source.events)[$index]
        $eventStatus = [string](Get-StandardValidationProperty -Object $eventRecord -Name 'status')
        $slot=switch ([string]$eventRecord.toolId) { 'package-adapter' {'packageAdapter'}; 'skill-validator' {'skillValidator'}; 'skill-tools' {'skillTools'}; 'static-analyzer' {'staticAnalyzer'}; default {throw 'FAILED|Source tool role is unknown.'} }
        $command=Assert-StandardValidationCommandSpec -Spec $adapter.sourceValidation.$slot -Context "source report $slot" -CandidateRoot $Report.artifacts.snapshotRoot -ArtifactsRoot $ArtifactsRoot -TrustedToolRoot (Split-Path -Parent $adapter.sourceValidation.$slot.command) -TrustAnchorRoot (Split-Path -Parent $adapter.sourceValidation.$slot.command) -ExpectedToolName $slot -DevelopmentHarness $true
        if (-not (Test-StandardValidationSourceEventOutputBinding -SourceEvent $eventRecord -Report $Report) -or
            [string]$eventRecord.commandSha256 -cne [string]$command.commandSha256 -or
            @($source.frozenFiles | Where-Object { [string]$_.path -ceq [string]$command.command -and [string]$_.sha256 -ceq [string]$eventRecord.commandSha256 }).Count -ne 1) { throw 'FAILED|Source raw event or dispatched command identity does not bind.' }
        $expectedEventStatus = if ([string]$eventRecord.toolId -ceq 'static-analyzer' -and $scannerPlatformUnavailable) { 'platform-unavailable' } else { 'passed' }
        if ("$($eventRecord.stageId)|$($eventRecord.toolId)|$($eventRecord.skillId)" -cne $expected[$index] -or -not $seen.Add([string]$eventRecord.eventId) -or
            [string]$eventRecord.candidateId -cne [string]$source.candidateId -or $eventStatus -cne $expectedEventStatus -or ($expectedEventStatus -cne 'platform-unavailable' -and $eventRecord.exitCode -ne 0) -or
            $eventRecord.cleanedUp -isnot [bool] -or -not $eventRecord.cleanedUp -or -not (Test-StandardValidationPathWithin -Path $eventRecord.outputPath -Root $Report.artifacts.runRoot)) { throw 'FAILED|Source process event has a wrong identity, order, result, or cleanup.' }
        $rawSnapshot = Get-StandardValidationJsonSnapshot -Path $eventRecord.outputPath -Context 'source raw event'
        $raw = $rawSnapshot.value
        foreach ($field in @('eventId','stageId','toolId','skillId','candidateId')) { if ([string]$raw.$field -cne [string]$eventRecord.$field) { throw 'FAILED|Source raw event binding changed.' } }
        if (($expectedEventStatus -cne 'platform-unavailable' -and ($raw.process.exitCode -ne 0 -or [string]$raw.process.status -cne 'passed')) -or $raw.process.cleanedUp -isnot [bool] -or -not $raw.process.cleanedUp -or
            (Get-StandardValidationOutputHash -Stdout ([string]$raw.stdout) -Stderr ([string]$raw.stderr)) -cne [string]$eventRecord.outputSha256) { throw 'FAILED|Source raw output or process result changed.' }
        $arguments = @{Stdout=[string]$raw.stdout;ProcessResult=$raw.process;CandidateId=[string]$source.candidateId;Context='source report raw envelope';ExpectedActiveSkills=@($source.activeSkills)}
        if (-not [string]::IsNullOrWhiteSpace([string]$eventRecord.skillId)) {
            $arguments.SkillId=[string]$eventRecord.skillId
            Assert-StandardValidationSafeRelativePath -Value ([string]$source.skillsRoot) -Context 'source report skillsRoot'
            $root = Join-Path $Report.artifacts.snapshotRoot ($source.skillsRoot + '/' + $eventRecord.skillId)
            $inventory = Get-StandardValidationInventory -Root $root -Context 'source report skill inventory'
            $arguments.SkillInventorySha256=Get-StandardValidationInventorySha256 -Inventory $inventory
        }
        if ([string]$eventRecord.toolId -ceq 'static-analyzer') {
            $arguments.AllowPlatformUnavailable = $true
            $arguments.PlatformUnavailablePolicy = $ValidationSecurityPolicy
            $arguments.HostPlatform = Get-StandardValidationHostPlatform
        }
        if ([string]$eventRecord.toolId -ceq 'static-analyzer') {
            try { $rawEnvelope = ([string](Get-StandardValidationProperty -Object $raw -Name 'stdout')) | ConvertFrom-Json }
            catch { throw 'FAILED|SkillSpector raw envelope is not valid JSON.' }
            Assert-StandardValidationSkillSpectorRawEnvelopeBinding -Envelope $rawEnvelope -ExpectedStatus $expectedEventStatus -Evidence (Get-StandardValidationProperty -Object $source -Name 'platformUnavailableEvidence') -Policy $ValidationSecurityPolicy -HostPlatform (Get-StandardValidationHostPlatform)
            if ($expectedEventStatus -ceq 'platform-unavailable') {
                $arguments.ProbeContext = New-StandardValidationNativeProbeContext -CommandSpec $command -Receipt $finalReceiptMap.receipts['skillspector'] -ReceiptBinding $finalReceiptMap.bindings['skillspector'] -RunId $Report.runId -CandidateId $source.candidateId -EventId $eventRecord.eventId -RunRoot $Report.artifacts.runRoot
            }
        }
        $envelope = Assert-StandardValidationToolEnvelope @arguments
        if ($index -eq 0 -and $testOwnership -ceq 'central-third-party-raw-skill-v1') {
            $rawSource=Get-StandardValidationProperty -Object $envelope -Name 'rawSourceEvidence'
            if ([string]$rawSource.contract -cne 'third-party-raw-skill-source-v1' -or [string]$rawSource.validationKind -cne 'third-party-package-only' -or
                [string]$rawSource.status -cne 'passed' -or $rawSource.releaseEligible -isnot [bool] -or $rawSource.releaseEligible -or
                $rawSource.archiveProjectionVerified -isnot [bool] -or -not $rawSource.archiveProjectionVerified -or
                [string]$rawSource.candidateIdentity.resolvedCommit -cne $ExpectedSourceRevision -or
                (ConvertTo-StandardCoreRepositoryIdentity -Value ([string]$rawSource.candidateIdentity.repository) -Context 'raw package source repository') -cne (ConvertTo-StandardCoreRepositoryIdentity -Value ([string]$Report.candidate.repository) -Context 'Core candidate repository') -or
                (@($rawSource.skills.id) -join ';') -cne (@($source.activeSkills) -join ';')) { throw 'FAILED|Central raw tests require actual candidate-bound raw package evidence.' }
            foreach ($skill in @($rawSource.skills)) {
                if ([string]$skill.sourcePath -cne ($source.skillsRoot+'/'+$skill.id)) { throw 'FAILED|Raw package test ownership has a mismatched source path.' }
            }
        }
        $nativeSkills=if ([string]::IsNullOrWhiteSpace([string]$eventRecord.skillId)) {@($source.activeSkills)} else {@([string]$eventRecord.skillId)}
        if ($eventStatus -cne 'platform-unavailable') {
            Assert-StandardCoreNativeReports -Envelope $envelope -ToolId $eventRecord.toolId -Skills $nativeSkills -Receipts @($source.toolReceipts) -RunRoot $Report.artifacts.runRoot -ReceiptMap $finalReceiptMap
            if ([string]$eventRecord.toolId -ceq 'static-analyzer') {
                [void](Assert-StandardValidationStaticExceptions -Envelope $envelope -SnapshotRoot $Report.artifacts.snapshotRoot -ActiveSkills @($source.activeSkills) -ScannerVersion ([string]$finalReceiptMap.receipts['skillspector'].resolvedVersion) -Context 'source report findings')
            }
            if ([bool](Assert-StandardValidationFindings -Envelope $envelope -Context 'source report findings') -or
                ($eventRecord.toolId -ceq 'static-analyzer' -and [string]$envelope.analyzerCompleteness -cne 'complete')) { throw 'FAILED|Source report findings or Static coverage did not pass.' }
        }
    }
    if (@($Report.checks).Count -ne 2 -or $Report.checks[0].kind -cne 'general' -or $Report.checks[1].kind -cne 'pester') { throw 'FAILED|Source report requires the complete repository checks.' }
    for ($checkIndex=0; $checkIndex -lt @($Report.checks).Count; $checkIndex++) {
        $check=$Report.checks[$checkIndex]
        $declared=@($adapter.checks)[$checkIndex]
        if ([string]$check.id -cne [string]$declared.id -or [string]$check.kind -cne [string]$declared.kind -or
            [string]$check.executableSha256 -cne [string]$declared.executableSha256 -or
            [string]$check.argumentsSha256 -cne (Get-StandardValidationTextSha256 -Value (ConvertTo-Json -InputObject ([string[]]$declared.arguments) -Compress))) { throw 'FAILED|Source repository dispatch differs from the retained adapter.' }
        if ($check.status -cne 'passed' -or $check.exitCode -ne 0 -or $check.cleanedUp -isnot [bool] -or -not $check.cleanedUp) { throw 'FAILED|Source repository check did not pass cleanly.' }
        $ownership = Get-StandardValidationProperty -Object $check -Name 'processOwnership'
        if ($null -ne $ownership) {
            Assert-StandardValidationProcessOwnership -Ownership $ownership -Passed
            if ($ownership.processId -ne $check.processId) { throw 'FAILED|Source repository process identity differs from its receipt.' }
        }
        foreach ($stream in @('stdout','stderr')) {
            $path=[string]$check.($stream+'Path')
            if (-not (Test-StandardValidationPathWithin -Path $path -Root $Report.artifacts.runRoot)) { throw 'FAILED|Source repository output changed.' }
            $outputSha256=Get-StandardValidationFileSha256 -Path $path -Context 'source repository output'
            if ($outputSha256 -cne [string]$check.($stream+'Sha256')) { throw 'FAILED|Source repository output changed.' }
        }
    }
    $counts=$Report.checks[1].testCounts
    foreach ($field in @('total','passed','failed','skipped')) { if (-not (Test-StandardValidationIntegerRange -Value $counts.$field -Minimum 0 -Maximum ([decimal][int]::MaxValue))) { throw 'FAILED|Source Pester counts are invalid.' } }
    if ($counts.total -le 0 -or $counts.passed -le 0 -or $counts.failed -ne 0 -or $counts.skipped -ne 0 -or $counts.passed -ne $counts.total) { throw 'FAILED|Source Pester inventory did not fully pass.' }
    $pesterStdoutPath=[string]$Report.checks[1].stdoutPath
    $pesterLines=@(([IO.File]::ReadAllText($pesterStdoutPath) -split "`r?`n") | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $rawCounts=$pesterLines[-1] | ConvertFrom-Json -ErrorAction Stop
    Assert-StandardValidationExactPropertySet -Object $rawCounts -Expected @('schemaVersion','report','total','passed','failed','skipped') -Context 'source Pester raw counts'
    if ($rawCounts.schemaVersion -ne 1 -or [string]$rawCounts.report -cne 'standard-core-pester-result-v1') { throw 'FAILED|Source Pester raw result is invalid.' }
    foreach ($field in @('total','passed','failed','skipped')) { if (-not (Test-StandardValidationIntegerRange -Value $rawCounts.$field -Minimum 0 -Maximum ([decimal][int]::MaxValue)) -or $rawCounts.$field -cne $counts.$field) { throw 'FAILED|Source Pester raw counts differ from the report.' } }
    $binding=$source.pesterCaseInventory
    if (-not (Test-StandardValidationPathWithin -Path $binding.path -Root $Report.artifacts.runRoot)) { throw 'FAILED|Source Pester case inventory changed.' }
    $caseSha256=Get-StandardValidationFileSha256 -Path $binding.path -Context 'source Pester cases'
    if ($caseSha256 -cne [string]$binding.sha256) { throw 'FAILED|Source Pester case inventory changed.' }
    $casesSnapshot=Get-StandardValidationJsonSnapshot -Path $binding.path -Context 'source Pester cases'
    $cases=$casesSnapshot.value
    if ($cases.schemaVersion -ne 1 -or [string]$cases.report -cne 'standard-core-pester-case-inventory-v1' -or
        [string]$cases.coreRunId -cne [string]$Report.runId -or [string]$cases.runScope -cne $expectedTestScope -or
        [string]$cases.terminalStatus -cne 'complete' -or $cases.complete -isnot [bool] -or -not $cases.complete -or
        @($cases.errors).Count -ne 0 -or $cases.failedBlockCount -ne 0 -or $cases.failedContainerCount -ne 0 -or
        $cases.caseDiscoveryCount -cne $counts.total -or $cases.caseExecutionCount -cne $counts.total -or
        @($cases.discoveryCases).Count -ne $counts.total -or @($cases.executionCases).Count -ne $counts.total -or
        [string]$cases.candidateSnapshotIdentity.coreRunId -cne [string]$Report.runId -or
        [string]$cases.candidateSnapshotIdentity.root -cne [string]$Report.artifacts.snapshotRoot) { throw 'FAILED|Source Pester discovery, blocks or case inventory did not pass.' }
    if ($testOwnership -ceq 'central-third-party-raw-skill-v1') {
        $testSource=Get-StandardValidationProperty -Object $cases -Name 'testSourceIdentity'
        Assert-StandardValidationExactPropertySet -Object $testSource -Expected @('ownership','root','authorityRevision','files') -Context 'central raw Pester test identity'
        if ([string]$testSource.ownership -cne $testOwnership -or [string]$testSource.root -cne [string]$script:StandardValidationRepositoryRoot -or
            [string]$testSource.authorityRevision -cne $ExpectedAuthorityRevision -or $testSource.files -isnot [array] -or
            (ConvertTo-Json -InputObject $testSource.files -Depth 4 -Compress) -cne (ConvertTo-Json -InputObject $testInventory -Depth 4 -Compress)) { throw 'FAILED|Central raw Pester test identity or byte inventory differs.' }
    }
    elseif ($null -ne (Get-StandardValidationProperty -Object $cases -Name 'testSourceIdentity')) { throw 'FAILED|Candidate-owned tests cannot substitute another test source.' }
    # Preserve the existing Pester sidecar representation: its snapshot digest
    # is the sorted path/hash JSON digest, distinct from the Core tree digest.
    $pesterInventory = @($snapshotInventory | Sort-Object -Property path -CaseSensitive | ForEach-Object { [pscustomobject]@{path=[string]$_.path;sha256=[string]$_.sha256} })
    $pesterSnapshotHash = Get-StandardValidationTextSha256 -Value (ConvertTo-Json -InputObject $pesterInventory -Depth 3 -Compress)
    if ([string]$cases.candidateSnapshotSha256 -cne $pesterSnapshotHash -or [string]$cases.shardIdentity -cne 'core-full' -or
        $cases.shardUnion.complete -isnot [bool] -or -not $cases.shardUnion.complete -or
        $cases.shardUnion.discoveryCount -cne $counts.total -or $cases.shardUnion.executionUnionCount -cne $counts.total) { throw 'FAILED|Source Pester snapshot or full case union differs.' }
    foreach ($field in @('Failed','Skipped','Inconclusive','NotRun')) {
        if (-not (Test-StandardValidationIntegerRange -Value $cases.reportedCounts.$field -Minimum 0 -Maximum 0)) { throw 'FAILED|Source Pester reports unpassed cases.' }
    }
    if ($cases.reportedCounts.Passed -cne $counts.passed) { throw 'FAILED|Source Pester reported case counts differ.' }
    $identitySets = @()
    foreach ($collection in @('discoveryCases','executionCases')) {
        $identities = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
        foreach ($case in $cases.$collection) {
            Assert-StandardValidationSafeRelativePath -Value ([string]$case.sourceFile) -Context 'source Pester case file'
            $tuple = ConvertTo-Json -InputObject ([object[]]@(([string]$case.sourceFile).ToUpperInvariant(), [int]$case.sourceStartOffset, [string]$case.expandedPath)) -Depth 3 -Compress
            $identity = [Convert]::ToBase64String((New-Object Text.UTF8Encoding($false)).GetBytes($tuple))
            if ([string]$case.identity -cne $identity -or -not $identities.Add($identity) -or [string]$case.result -cne 'Passed' -or
                -not [string]::IsNullOrWhiteSpace([string]$case.identityError) -or [int]$case.sourceStartOffset -lt 0 -or
                @($testInventory | Where-Object { [string]$_.path -ceq ('tests/' + $case.sourceFile) }).Count -ne 1) { throw 'FAILED|Source Pester case result or identity is invalid.' }
        }
        $identitySets += ,@($identities | Sort-Object)
    }
    if (($identitySets[0] -join ';') -cne ($identitySets[1] -join ';') -or
        (@($cases.shardCaseIdentities | Sort-Object) -join ';') -cne ($identitySets[0] -join ';')) { throw 'FAILED|Source Pester case identity union is incomplete.' }
    Assert-StandardCorePesterTestFileInventory $cases $testInventory
    $svReportState = 'completed'
    return $true
    }
    catch {
        $svReportState = if ($_.Exception.Message.StartsWith('CANCELLED|', [StringComparison]::Ordinal)) { 'cancelled' } else { 'failed' }
        throw
    }
    finally {
        $svReportTiming.ticks += $svReportTiming.watch.ElapsedTicks
        $script:StandardValidationReadObserver = $svPreviousReadObserver
        Complete-StandardValidationPhase -Timing $svReportTiming -State $svReportState
    }
}

function New-StandardCoreEvidence {
    param(
        [Parameter(Mandatory = $true)][string] $RunId,
        [Parameter(Mandatory = $true)][string] $State,
        [Parameter(Mandatory = $true)][int] $ExitCode,
        [Parameter(Mandatory = $true)][string] $ContentMode,
        $Candidate,
        $Authority,
        $Adapter,
        [AllowEmptyCollection()][object[]] $Checks = @(),
        $Artifacts,
        $SourceEvidence,
        [string] $FailureMessage
    )

    $result = [pscustomobject][ordered]@{
        schemaVersion = 2
        evidence = 'standard-core-validation-evidence-v2'
        generatedAt = (Get-Date).ToUniversalTime().ToString('o')
        runId = $RunId
        state = $State
        exitCode = $ExitCode
        releaseEligible = $false
        contentMode = $ContentMode
        candidate = $Candidate
        authority = $Authority
        adapter = $Adapter
        checks = @($Checks)
        artifacts = $Artifacts
        failure = if ([string]::IsNullOrWhiteSpace($FailureMessage)) { $null } else { [pscustomobject][ordered]@{ state = $State; message = $FailureMessage } }
    }
    if ($null -ne $SourceEvidence) { $result | Add-Member -NotePropertyName sourceValidation -NotePropertyValue $SourceEvidence }
    return $result
}

function Invoke-StandardCoreValidationRun {
    param(
        [Parameter(Mandatory = $true)][string] $CandidateRoot,
        [Parameter(Mandatory = $true)][string] $AdapterPath,
        [Parameter(Mandatory = $true)][string] $ArtifactsRoot,
        [string] $OutputPath,
        [Parameter(Mandatory = $true)][string] $SourceRepository,
        [Parameter(Mandatory = $true)][string] $SourceRevision,
        [Parameter(Mandatory = $true)][string] $BaseRevision,
        [Parameter(Mandatory = $true)][string] $EventName,
        [string] $AuthorityRevision,
        [int] $TimeoutSeconds = 300,
        [string] $CancellationPath,
        [string] $TrustedToolRoot,
        [bool] $AllowDevelopmentContent = $false,
        [bool] $SourceValidation = $false,
        [string] $ValidationRunId,
        [string] $CoreModeConflict
    )

    $runId = [guid]::NewGuid().ToString('N')
    if ($SourceValidation -and $ValidationRunId -cmatch '^[a-f0-9]{32}$') { $runId = $ValidationRunId }
    $sourceEvidence = $null
    $state = 'FAILED'
    $failureMessage = 'Core validation did not complete.'
    $candidateEvidence = $null
    $authorityEvidence = $null
    $adapterEvidence = $null
    $checkEvidence = New-Object 'System.Collections.Generic.List[object]'
    $artifactEvidence = $null
    $contentMode = if ($AllowDevelopmentContent) { 'development' } else { 'immutable-source' }
    $artifactRootFull = $null
    $candidateRootFull = $null
    $adapterFull = $null
    $trustedRootFull = $null
    $outputFull = $null
    $runRoot = $null
    $snapshotRoot = $null
    $lockPath = $null
    $lockStream = $null
    $lockParent = $null; $lockGate = $null
    $lockOwned = $false
    $lockToken = $null
    $lockBytes = $null
    $outputReservationStream = $null
    $outputReservationToken = $null
    $adapterSha256 = $null
    $runnerSha256 = $null
    $contractSha256 = $null
    $candidateSnapshot = $null
    $adapterValue = $null
    $adapterChecks = @()
    $toolHashes = @{}
    $finalWritten = $false
    try {
        if ($TimeoutSeconds -lt 1) { throw 'INVALID|TimeoutSeconds must be at least one second.' }
        if ($SourceValidation -and ($AllowDevelopmentContent -or $ValidationRunId -cnotmatch '^[a-f0-9]{32}$')) { throw 'INVALID|Source validation requires immutable content and its frozen setup RunId.' }
        if ($EventName -cnotin @('local', 'pre-push', 'pull_request', 'push', 'workflow_dispatch')) {
            throw 'INVALID|EventName must be one of local, pre-push, pull_request, push, or workflow_dispatch.'
        }
        Assert-StandardValidationSourceRepository -Value $SourceRepository
        Assert-StandardValidationRevision -Value $SourceRevision -Context 'SourceRevision'
        Assert-StandardValidationRevision -Value $BaseRevision -Context 'BaseRevision'
        $candidateRootFull = Assert-StandardValidationCanonicalRootPath -Path $CandidateRoot -Context 'CandidateRoot'
        $adapterFull = Assert-StandardValidationCanonicalRootPath -Path $AdapterPath -Context 'AdapterPath'
        $artifactRootFull = Assert-StandardValidationCanonicalRootPath -Path $ArtifactsRoot -Context 'ArtifactsRoot'
        if ([string]::IsNullOrWhiteSpace($TrustedToolRoot)) { $TrustedToolRoot = [string]$PSHOME }
        $trustedRootFull = Assert-StandardValidationCanonicalRootPath -Path $TrustedToolRoot -Context 'TrustedToolRoot'
        if (-not (Test-Path -LiteralPath $candidateRootFull -PathType Container)) { throw 'INVALID|CandidateRoot is not a directory.' }
        if (-not (Test-Path -LiteralPath $adapterFull -PathType Leaf)) { throw 'INVALID|AdapterPath is not a file.' }
        if (-not (Test-Path -LiteralPath $trustedRootFull -PathType Container)) { throw 'INVALID|TrustedToolRoot is not a directory.' }
        Assert-StandardValidationOutsideRoot -Path $artifactRootFull -Root $candidateRootFull -Context 'ArtifactsRoot'
        Assert-StandardValidationOutsideRoot -Path $artifactRootFull -Root $script:StandardValidationRepositoryRoot -Context 'ArtifactsRoot'
        Assert-StandardValidationOutsideRoot -Path $adapterFull -Root $candidateRootFull -Context 'AdapterPath'
        Assert-StandardValidationOutsideRoot -Path $adapterFull -Root $artifactRootFull -Context 'AdapterPath'
        [void](New-Item -ItemType Directory -Path $artifactRootFull -Force)
        [void](Assert-StandardValidationCanonicalRootPath -Path $artifactRootFull -Context 'ArtifactsRoot after creation')
        if ([string]::IsNullOrWhiteSpace($OutputPath)) { $OutputPath = Join-Path $artifactRootFull ('standard-core-validation-' + $runId + '.json') }
        $outputFull = Get-StandardValidationFullPath -Path $OutputPath -Context 'OutputPath'
        if (-not (Test-StandardValidationPathWithin -Path $outputFull -Root $artifactRootFull -IncludeRoot)) { throw 'INVALID|OutputPath must be under ArtifactsRoot.' }
        Assert-StandardValidationOutsideRoot -Path $outputFull -Root $candidateRootFull -Context 'OutputPath'
        Assert-StandardValidationOutsideRoot -Path $outputFull -Root $script:StandardValidationRepositoryRoot -Context 'OutputPath'
        Assert-StandardValidationCanonicalRootPath -Path $outputFull -Context 'OutputPath' | Out-Null

        $lockPath = Join-Path $artifactRootFull '.standard-core-validation.lock'
        try {
            $lockParent = Open-StandardValidationDirectory $artifactRootFull
            $lockGate = Enter-PlatformLock -ParentLease $lockParent -Leaf '.standard-core-validation.guard' -Mode Exclusive -Timeout ([TimeSpan]::Zero)
            $lockStream = Open-PlatformFile -ParentLease $lockParent -Leaf ([IO.Path]::GetFileName($lockPath)) -Access ReadWrite -CreateMode CreateNew
        }
        catch { throw 'BLOCKED|Another standard core validation run owns ArtifactsRoot, or its create-only lock already exists.' }
        $lockOwned = $true
        $lockToken = [guid]::NewGuid().ToString('N')
        $lockValue = [ordered]@{
            schemaVersion = 1
            owner = 'standard-core-validation-v2'
            runId = $runId
            token = $lockToken
        }
        $lockText = ($lockValue | ConvertTo-Json -Compress) + [Environment]::NewLine
        $lockBytes = (New-Object Text.UTF8Encoding($false)).GetBytes($lockText)
        $lockStream.WriteNewBytes($lockBytes)
        $outputReservation = New-StandardValidationOutputReservation -Path $outputFull
        $outputReservationStream = $outputReservation.stream
        $outputReservationToken = [string]$outputReservation.token
        $runsRoot = Join-Path $artifactRootFull 'runs'
        [void](Assert-StandardValidationCanonicalRootPath -Path $runsRoot -Context 'core runs root')
        [void][IO.Directory]::CreateDirectory($runsRoot)
        [void](Assert-StandardValidationCanonicalRootPath -Path $runsRoot -Context 'core runs root after creation')
        $runRoot = Join-Path $runsRoot $runId
        if (Test-Path -LiteralPath $runRoot) { throw 'BLOCKED|Generated run identity already exists under ArtifactsRoot.' }
        [void](Assert-StandardValidationCanonicalRootPath -Path $runRoot -Context 'run-owned core root')
        [void][IO.Directory]::CreateDirectory($runRoot)
        [void](Assert-StandardValidationCanonicalRootPath -Path $runRoot -Context 'run-owned core root')
        $snapshotRoot = Join-Path $runRoot 'candidate'
        $rawRoot = Join-Path $runRoot 'raw'
        [void](Assert-StandardValidationCanonicalRootPath -Path $rawRoot -Context 'core raw output root')
        [void][IO.Directory]::CreateDirectory($rawRoot)
        [void](Assert-StandardValidationCanonicalRootPath -Path $rawRoot -Context 'core raw output root after creation')
        $artifactEvidence = [pscustomobject][ordered]@{
            runId = $runId
            root = $artifactRootFull
            outputPath = $outputFull
            runRoot = $runRoot
            snapshotRoot = $snapshotRoot
        }

        Assert-StandardValidationNoReparsePoints -Root $adapterFull -Context 'core adapter'
        $adapterSnapshot = Get-StandardValidationJsonSnapshot -Path $adapterFull -Context 'core adapter v2'
        $adapterValue = $adapterSnapshot.value
        $adapterSha256 = [string]$adapterSnapshot.sha256
        if (($adapterValue.schemaVersion -isnot [int] -and $adapterValue.schemaVersion -isnot [long]) -or [int64]$adapterValue.schemaVersion -ne 2 -or
            [string]$adapterValue.adapter -cne 'standard-core-adapter-v2') {
            throw 'INVALID|Ordinary core mode accepts only standard-core-adapter-v2; v1 adapters are legacy and require an explicit -DevelopmentHarness or -CompleteLifecycle mode.'
        }
        if (-not [string]::IsNullOrWhiteSpace($CoreModeConflict)) { throw "INVALID|$CoreModeConflict" }
        Assert-StandardValidationExactPropertySet -Object $adapterValue -Expected $(if ($SourceValidation) { @('schemaVersion', 'adapter', 'skillsRoot', 'activeSkills', 'checks', 'sourceValidation') } else { @('schemaVersion', 'adapter', 'skillsRoot', 'activeSkills', 'checks') }) -Context 'standard core adapter v2'
        if ($null -eq $AuthorityRevision -or [string]::IsNullOrWhiteSpace($AuthorityRevision)) { throw 'INVALID|AuthorityRevision is required for core validation.' }
        Assert-StandardValidationRevision -Value $AuthorityRevision -Context 'AuthorityRevision'
        $authorityRoot = [string]$script:StandardValidationRepositoryRoot
        $authorityHead = ([string](Invoke-StandardCoreGit -RepositoryRoot $authorityRoot -WorkingDirectory $runRoot -Arguments @('rev-parse', '--verify', 'HEAD^{commit}')).stdout).Trim().ToLowerInvariant()
        if ($authorityHead -cne $AuthorityRevision) { throw 'BLOCKED|Authority HEAD does not equal the supplied full AuthorityRevision.' }
        $authorityOriginResult = Invoke-StandardCoreGit -RepositoryRoot $authorityRoot -WorkingDirectory $runRoot -Arguments @('config', '--local', '--get-all', 'remote.origin.url')
        $authorityOriginValues = @(([string]$authorityOriginResult.stdout -split "`r?`n") | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
        if ($authorityOriginValues.Count -ne 1) { throw 'INVALID|Authority checkout must have exactly one local origin URL.' }
        $authorityIdentity = ConvertTo-StandardCoreRepositoryIdentity -Value ([string]$authorityOriginValues[0]) -Context 'authority origin'
        $expectedAuthorityIdentity = ConvertTo-StandardCoreRepositoryIdentity -Value $script:StandardValidationAuthorityRepository -Context 'authority repository'
        if ($authorityIdentity -cne $expectedAuthorityIdentity) { throw 'BLOCKED|Authority Git origin does not match the runner authority repository.' }
        $authorityDirty = Invoke-StandardCoreGit -RepositoryRoot $authorityRoot -WorkingDirectory $runRoot -Arguments @('diff', '--no-ext-diff', '--no-textconv', '--quiet', $AuthorityRevision, '--') -AllowedExitCodes @(0, 1)
        $authorityContentMode = if ([int]$authorityDirty.exitCode -eq 0) { 'source' } else { 'development' }
        $contractPath = Join-Path $authorityRoot 'docs/standards/standard-core-validation-v2.json'
        $validationSecurityPolicyPath = Join-Path $authorityRoot 'docs/standards/validation-security-gate.json'
        $runnerPath = Join-Path $authorityRoot 'scripts/Invoke-StandardValidation.ps1'
        Assert-StandardValidationRegularFile -Path $contractPath -Context 'core authority contract'
        Assert-StandardValidationRegularFile -Path $validationSecurityPolicyPath -Context 'validation security policy'
        Assert-StandardValidationRegularFile -Path $runnerPath -Context 'core authority runner'
        $runnerSha256 = Get-StandardValidationFileSha256 -Path $runnerPath -Context 'core authority runner'
        $contractSha256 = Get-StandardValidationFileSha256 -Path $contractPath -Context 'core authority contract'
        $validationSecurityPolicy = (Get-StandardValidationJsonSnapshot -Path $validationSecurityPolicyPath -Context 'validation security policy').value
        $skillSpectorPolicyStage = @($validationSecurityPolicy.stages | Where-Object { [string]$_.id -ceq 'skillspector-static' })
        if ($skillSpectorPolicyStage.Count -ne 1) { throw 'INVALID|Validation security policy has no unique SkillSpector stage.' }
        $skillSpectorPlatformPolicy = Get-StandardValidationProperty -Object $skillSpectorPolicyStage[0] -Name 'platformUnavailableException'
        if ($null -eq $skillSpectorPlatformPolicy) { throw 'INVALID|Validation security policy is missing the SkillSpector platform exception contract.' }
        $authorityEvidence = [pscustomobject][ordered]@{
            repository = $script:StandardValidationAuthorityRepository
            revision = $authorityHead
            runnerSha256 = $runnerSha256
            contractSha256 = $contractSha256
            contentMode = $authorityContentMode
        }

        $candidateSnapshot = Get-StandardCoreTrackedInventory `
            -CandidateRoot $candidateRootFull `
            -ProcessWorkingRoot $runRoot `
            -ExpectedSourceRevision $SourceRevision `
            -ExpectedBaseRevision $BaseRevision `
            -SourceRepository $SourceRepository `
            -AllowDevelopmentContent $AllowDevelopmentContent
        $candidateEvidence = [pscustomobject][ordered]@{
            repository = $candidateSnapshot.repository
            sourceRevision = $candidateSnapshot.sourceRevision
            baseRevision = $candidateSnapshot.baseRevision
            contentSha256 = $candidateSnapshot.contentSha256
            inventory = $candidateSnapshot.inventory
            activeSkills = @()
            contentMode = $candidateSnapshot.contentMode
            eventName = $EventName
        }

        Assert-StandardValidationOutsideRoot -Path $trustedRootFull -Root $candidateRootFull -Context 'TrustedToolRoot'
        Assert-StandardValidationOutsideRoot -Path $trustedRootFull -Root $artifactRootFull -Context 'TrustedToolRoot'
        Assert-StandardValidationOutsideRoot -Path $trustedRootFull -Root $authorityRoot -Context 'TrustedToolRoot'
        Assert-StandardValidationExactPropertySet -Object $adapterValue -Expected $(if ($SourceValidation) { @('schemaVersion', 'adapter', 'skillsRoot', 'activeSkills', 'checks', 'sourceValidation') } else { @('schemaVersion', 'adapter', 'skillsRoot', 'activeSkills', 'checks') }) -Context 'standard core adapter v2'
        $skillsRootRelative = [string]$adapterValue.skillsRoot
        Assert-StandardValidationSafeRelativePath -Value $skillsRootRelative -Context 'core adapter skillsRoot'
        if ($adapterValue.activeSkills -isnot [array] -or @($adapterValue.activeSkills).Count -eq 0) { throw 'INVALID|core adapter activeSkills must be a non-empty array.' }
        $declaredSkills = @()
        $declaredSkillSet = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
        foreach ($skillId in @($adapterValue.activeSkills)) {
            if ($skillId -isnot [string] -or [string]$skillId -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$' -or -not $declaredSkillSet.Add([string]$skillId)) {
                throw 'INVALID|core adapter activeSkills must contain unique safe Skill IDs.'
            }
            $declaredSkills += [string]$skillId
        }
        $adapterChecks = @($adapterValue.checks)
        if ($adapterValue.checks -isnot [array] -or $adapterChecks.Count -eq 0) { throw 'INVALID|core adapter checks must be a non-empty array.' }
        $checkIds = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
        for ($checkIndex = 0; $checkIndex -lt $adapterChecks.Count; $checkIndex++) {
            $check = $adapterChecks[$checkIndex]
            Assert-StandardValidationExactPropertySet -Object $check -Expected @('id', 'kind', 'executable', 'executableSha256', 'arguments') -Context "core check[$checkIndex]"
            if ($check.id -isnot [string] -or [string]$check.id -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$' -or -not $checkIds.Add([string]$check.id)) {
                throw "INVALID|Core check[$checkIndex] has a duplicate or unsafe ID."
            }
            if ([string]$check.kind -cnotin @('general', 'pester')) { throw "INVALID|Core check '$($check.id)' kind must be general or pester." }
            if ($check.executable -isnot [string] -or -not [IO.Path]::IsPathRooted([string]$check.executable)) { throw "INVALID|Core check '$($check.id)' executable must be an absolute resolved path." }
            $executablePath = Assert-StandardValidationCanonicalRootPath -Path ([string]$check.executable) -Context "core check '$($check.id)' executable"
            Assert-StandardValidationRegularFile -Path $executablePath -Context "core check '$($check.id)' executable"
            if (-not (Test-StandardValidationPathWithin -Path $executablePath -Root $trustedRootFull -IncludeRoot)) { throw "INVALID|Core check '$($check.id)' executable must be within TrustedToolRoot." }
            Assert-StandardValidationOutsideRoot -Path $executablePath -Root $candidateRootFull -Context "core check '$($check.id)' executable"
            Assert-StandardValidationOutsideRoot -Path $executablePath -Root $artifactRootFull -Context "core check '$($check.id)' executable"
            Assert-StandardValidationSha256 -Value ([string]$check.executableSha256) -Context "core check '$($check.id)' executableSha256"
            $toolHashes[[string]$check.id] = [string]$check.executableSha256
            if ((Get-StandardValidationFileSha256 -Path $executablePath -Context "core check '$($check.id)' executable") -cne [string]$check.executableSha256) {
                throw "BLOCKED|Core check '$($check.id)' executable hash does not match the adapter."
            }
            if ($check.arguments -isnot [array]) { throw "INVALID|Core check '$($check.id)' arguments must be a string array." }
            $arguments = @()
            $requireNextCandidateFile = $false
            $trustedFileBinding = $null
            foreach ($argument in @($check.arguments)) {
                if ($argument -isnot [string]) { throw "INVALID|Core check '$($check.id)' arguments must contain only strings." }
                $argumentText = [string]$argument
                if ($requireNextCandidateFile) {
                    if ([IO.Path]::IsPathRooted($argumentText) -or $argumentText -match '^[A-Za-z]:') {
                        if (-not $SourceValidation -or $null -eq $adapterValue.sourceValidation -or
                            $adapterValue.sourceValidation.frozenFiles -isnot [array]) {
                            throw "INVALID|Core check '$($check.id)' trusted -File requires sourceValidation.frozenFiles."
                        }
                        if ($null -ne $trustedFileBinding) { throw "INVALID|Core check '$($check.id)' may declare only one trusted -File." }
                        $trustedFileBinding = New-StandardCoreTrustedFileBinding `
                            -FilePath $argumentText `
                            -ExecutablePath $executablePath `
                            -FrozenFiles @($adapterValue.sourceValidation.frozenFiles) `
                            -TrustedToolRoot $trustedRootFull `
                            -CandidateRoot $candidateRootFull `
                            -ArtifactsRoot $artifactRootFull `
                            -AuthorityRoot $authorityRoot `
                            -Context "Core check '$($check.id)'"
                    }
                    else {
                        Assert-StandardValidationSafeRelativePath -Value $argumentText -Context "core check '$($check.id)' candidate file argument"
                        if (@($candidateSnapshot.inventory | Where-Object { [string]$_.path -ceq $argumentText }).Count -ne 1) { throw "INVALID|Core check '$($check.id)' file argument is not part of the verified tracked snapshot: $argumentText" }
                    }
                    $requireNextCandidateFile = $false
                }
                elseif ($argumentText -match '^(?i)-{1,2}(?:command|encodedcommand|e|c)(?:$|:|=)') {
                    throw "INVALID|Core check '$($check.id)' may not use inline or encoded command execution."
                }
                elseif ($argumentText -match '^(?i)-file$') { $requireNextCandidateFile = $true }
                elseif ($argumentText -match '(^|[\\/])\.\.([\\/]|$)' -or [IO.Path]::IsPathRooted($argumentText) -or $argumentText -match '^[A-Za-z]:') {
                    throw "INVALID|Core check '$($check.id)' argument points outside the verified snapshot: $argumentText"
                }
                elseif ($argumentText.Contains('/') -or $argumentText.Contains([char]92)) {
                    Assert-StandardValidationSafeRelativePath -Value $argumentText -Context "core check '$($check.id)' argument"
                    if (@($candidateSnapshot.inventory | Where-Object { [string]$_.path -ceq $argumentText }).Count -ne 1) { throw "INVALID|Core check '$($check.id)' path argument is not part of the verified tracked snapshot: $argumentText" }
                }
                $arguments += $argumentText
            }
            if ($requireNextCandidateFile) { throw "INVALID|Core check '$($check.id)' -File is missing its candidate-relative tracked file." }
            $check | Add-Member -NotePropertyName _resolvedExecutable -NotePropertyValue $executablePath -Force
            $check | Add-Member -NotePropertyName _arguments -NotePropertyValue ([string[]]$arguments) -Force
            $check | Add-Member -NotePropertyName _trustedFileBinding -NotePropertyValue $trustedFileBinding -Force
        }
        $adapterEvidence = [pscustomobject][ordered]@{ schemaVersion = 2; identity = [string]$adapterValue.adapter; sha256 = $adapterSha256 }

        Copy-StandardCoreTrackedSnapshot -CandidateRoot $candidateRootFull -SnapshotRoot $snapshotRoot -Inventory $candidateSnapshot.inventory
        Assert-StandardValidationSnapshotUnchanged -SnapshotRoot $snapshotRoot -ExpectedSnapshotContentSha256 $candidateSnapshot.contentSha256
        $skillSet = Get-StandardValidationSkillSet -CandidateRoot $snapshotRoot -SkillsRootRelative $skillsRootRelative -DeclaredSkills ([string[]]$declaredSkills)
        $candidateEvidence.activeSkills = @($skillSet.ids)
        $declaredSkillText = (@($declaredSkills | Sort-Object) -join "`n")
        $discoveredSkillText = (@($skillSet.ids | Sort-Object) -join "`n")
        if ($declaredSkillText -cne $discoveredSkillText) {
            throw 'INVALID|core adapter activeSkills does not exactly match the tracked-only snapshot Skill set.'
        }

        if (-not [string]::IsNullOrWhiteSpace($CancellationPath) -and (Test-Path -LiteralPath $CancellationPath -PathType Leaf)) {
            throw 'CANCELLED|Core validation was cancelled before child execution.'
        }
        if ($SourceValidation) {
            if ($authorityContentMode -cne 'source') { throw 'BLOCKED|Source validation requires immutable authority bytes.' }
            $sourceEvidence = Invoke-StandardCoreSourceTools -Spec $adapterValue.sourceValidation -SkillSet $skillSet `
                -RunId $runId -SourceRevision $SourceRevision -AuthorityRevision $AuthorityRevision `
                -SnapshotRoot $snapshotRoot -ContentSha256 $candidateSnapshot.contentSha256 -RunRoot $runRoot `
                -AdapterPath $adapterFull -AdapterSha256 $adapterSha256 -ArtifactsRoot $artifactRootFull `
                -TrustedToolRoot $trustedRootFull -TimeoutSeconds $TimeoutSeconds -CancellationPath $CancellationPath `
                -ValidationSecurityPolicy $skillSpectorPlatformPolicy
            $candidateAfter = Get-StandardCoreTrackedInventory -CandidateRoot $candidateRootFull -ProcessWorkingRoot $runRoot -ExpectedSourceRevision $SourceRevision -ExpectedBaseRevision $BaseRevision -SourceRepository $SourceRepository -AllowDevelopmentContent $false
            if ($candidateAfter.contentSha256 -cne $candidateSnapshot.contentSha256) { throw 'BLOCKED|Candidate changed during source tool dispatch.' }
        }
        for ($checkIndex = 0; $checkIndex -lt $adapterChecks.Count; $checkIndex++) {
            $check = $adapterChecks[$checkIndex]
            $stdoutPath = Join-Path $rawRoot (('{0:D3}-{1}.stdout.txt' -f ($checkIndex + 1), [string]$check.id))
            $stderrPath = Join-Path $rawRoot (('{0:D3}-{1}.stderr.txt' -f ($checkIndex + 1), [string]$check.id))
            $argumentsSha256 = Get-StandardValidationTextSha256 -Value (ConvertTo-Json -InputObject ([string[]]$check._arguments) -Compress)
            $processArguments = @{
                Command = [string]$check._resolvedExecutable
                Arguments = [string[]]$check._arguments
                WorkingDirectory = $snapshotRoot
                Environment = @{ STANDARD_VALIDATION_CORE_RUN_ID = $runId; STANDARD_VALIDATION_CORE_CHECK_ID = [string]$check.id; STANDARD_VALIDATION_CORE_SKILLS = ($skillSet.ids -join ';') }
                TimeoutSeconds = $TimeoutSeconds
                CancellationPath = $CancellationPath
                CoreLifecycleOnly = $true
                EmitSupervisorProgress = ([string]$check.kind -ceq 'pester')
            }
            if ($processArguments.EmitSupervisorProgress -and $null -ne $check._trustedFileBinding -and
                [string]$check.id -ceq 'repository-pester' -and
                [IO.Path]::GetFileName([string]$check._trustedFileBinding.path) -ceq 'Invoke-ConsumerRepositoryCheck.ps1') {
                # 沿用 Core 的時限，預留一小段時間讓 Pester 協調者停止子行程並寫出失敗清冊。
                $pesterCleanupSeconds = [Math]::Min(10, $TimeoutSeconds / 10.0)
                $processArguments.Environment.STANDARD_VALIDATION_CORE_PESTER_DEADLINE_UTC =
                    [DateTimeOffset]::UtcNow.AddSeconds($TimeoutSeconds - $pesterCleanupSeconds).ToString('o')
            }
            if ($null -ne $check._trustedFileBinding) { $processArguments.TrustedFileBinding = $check._trustedFileBinding }
            $processResult = Invoke-StandardValidationProcess @processArguments
            $stdoutSha256 = Write-StandardCoreCapturedText -Path $stdoutPath -Value ([string]$processResult.stdout)
            $stderrSha256 = Write-StandardCoreCapturedText -Path $stderrPath -Value ([string]$processResult.stderr)
            $testCounts = $null
            $checkStatus = [string]$processResult.status
            if ($checkStatus -eq 'passed' -and [string]$check.kind -ceq 'pester') {
                $lines = @(([string]$processResult.stdout -split "`r?`n") | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
                if ($lines.Count -eq 0) { $checkStatus = 'failed' }
                else {
                    try {
                        $pesterResult = $lines[$lines.Count - 1] | ConvertFrom-Json -ErrorAction Stop
                        Assert-StandardValidationExactPropertySet -Object $pesterResult -Expected @('schemaVersion', 'report', 'total', 'passed', 'failed', 'skipped') -Context "core Pester check '$($check.id)' result"
                        $numbersValid = $true
                        foreach ($name in @('total', 'passed', 'failed', 'skipped')) {
                            if (($pesterResult.$name -isnot [int] -and $pesterResult.$name -isnot [long]) -or [int64]$pesterResult.$name -lt 0) { $numbersValid = $false }
                        }
                        if (($pesterResult.schemaVersion -isnot [int] -and $pesterResult.schemaVersion -isnot [long]) -or [int64]$pesterResult.schemaVersion -ne 1 -or
                            [string]$pesterResult.report -cne 'standard-core-pester-result-v1' -or -not $numbersValid -or
                            [int]$pesterResult.total -lt 1 -or [int]$pesterResult.passed -lt 1 -or [int]$pesterResult.failed -ne 0 -or
                            ([int]$pesterResult.passed + [int]$pesterResult.skipped) -ne [int]$pesterResult.total) {
                            $checkStatus = 'failed'
                        }
                        else {
                            $testCounts = [pscustomobject][ordered]@{ total = [int]$pesterResult.total; passed = [int]$pesterResult.passed; failed = [int]$pesterResult.failed; skipped = [int]$pesterResult.skipped }
                        }
                    }
                    catch { $checkStatus = 'failed' }
                }
            }
            $checkEvidence.Add([pscustomobject][ordered]@{
                id = [string]$check.id
                kind = [string]$check.kind
                executableSha256 = [string]$check.executableSha256
                argumentsSha256 = $argumentsSha256
                processId = $processResult.processId
                startedAt = [string]$processResult.startedAt
                endedAt = [string]$processResult.endedAt
                exitCode = [int]$processResult.exitCode
                status = $checkStatus
                cleanedUp = [bool]$processResult.cleanedUp
                processOwnership = Get-StandardValidationProperty -Object $processResult -Name 'processOwnership'
                stdoutPath = [string]$stdoutPath
                stdoutSha256 = [string]$stdoutSha256
                stderrPath = [string]$stderrPath
                stderrSha256 = [string]$stderrSha256
                testCounts = $testCounts
            })
            if (-not [bool]$processResult.cleanedUp) { throw "FAILED|Core check '$($check.id)' process cleanup could not be verified." }
            if ([string]$processResult.status -eq 'cancelled') { throw "CANCELLED|Core check '$($check.id)' was cancelled." }
            if ([string]$checkStatus -cne 'passed' -or [int]$processResult.exitCode -ne 0) {
                throw "FAILED|Core check '$($check.id)' did not pass (status=$checkStatus, exit=$($processResult.exitCode))."
            }
            Assert-StandardValidationSnapshotUnchanged -SnapshotRoot $snapshotRoot -ExpectedSnapshotContentSha256 $candidateSnapshot.contentSha256
            $candidateAfter = Get-StandardCoreTrackedInventory -CandidateRoot $candidateRootFull -ProcessWorkingRoot $runRoot -ExpectedSourceRevision $SourceRevision -ExpectedBaseRevision $BaseRevision -SourceRepository $SourceRepository -AllowDevelopmentContent $AllowDevelopmentContent
            if ([string]$candidateAfter.contentSha256 -cne [string]$candidateSnapshot.contentSha256) { throw 'BLOCKED|Candidate tracked source changed while a core check ran.' }
            if ((Get-StandardValidationFileSha256 -Path $adapterFull -Context 'core adapter revalidation') -cne $adapterSha256) { throw 'BLOCKED|Core adapter changed while a core check ran.' }
            if ((Get-StandardValidationFileSha256 -Path $runnerPath -Context 'core runner revalidation') -cne $runnerSha256 -or
                (Get-StandardValidationFileSha256 -Path $contractPath -Context 'core contract revalidation') -cne $contractSha256) {
                throw 'BLOCKED|Authority runner or core contract changed while a core check ran.'
            }
            if ((Get-StandardValidationFileSha256 -Path ([string]$check._resolvedExecutable) -Context "core check '$($check.id)' executable revalidation") -cne [string]$check.executableSha256) {
                throw "BLOCKED|Core check '$($check.id)' executable changed while a core check ran."
            }
            if ($null -ne $check._trustedFileBinding) {
                [void](New-StandardCoreTrustedFileBinding `
                    -FilePath ([string]$check._trustedFileBinding.path) `
                    -ExecutablePath ([string]$check._resolvedExecutable) `
                    -FrozenFiles @($adapterValue.sourceValidation.frozenFiles) `
                    -TrustedToolRoot $trustedRootFull `
                    -CandidateRoot $candidateRootFull `
                    -ArtifactsRoot $artifactRootFull `
                    -AuthorityRoot $authorityRoot `
                    -Context "Core check '$($check.id)' post-execution")
            }
        }
        if ($SourceValidation) {
            Assert-StandardCoreFrozenFiles -Files @($adapterValue.sourceValidation.frozenFiles)
            $casePath = Join-Path $runRoot 'repository-pester-case-inventory-v1.json'
            $sourceEvidence | Add-Member -NotePropertyName pesterCaseInventory -NotePropertyValue ([pscustomobject]@{path=$casePath;sha256=(Get-StandardValidationFileSha256 -Path $casePath -Context 'source Pester inventory')})
            $proposed = New-StandardCoreEvidence -RunId $runId -State PASS -ExitCode 0 -ContentMode $contentMode -Candidate $candidateEvidence -Authority $authorityEvidence -Adapter $adapterEvidence -Checks @($checkEvidence.ToArray()) -Artifacts $artifactEvidence -SourceEvidence $sourceEvidence
            [void](Assert-StandardCoreSourceCheckReport -Report $proposed -ExpectedSourceRevision $SourceRevision -ExpectedBaseRevision $BaseRevision -ExpectedAuthorityRevision $AuthorityRevision -ExpectedEventName $EventName -ArtifactsRoot $artifactRootFull -OutputPath $outputFull -ProcessExitCode 0 -ValidationSecurityPolicy $skillSpectorPlatformPolicy)
        }
        $state = 'PASS'
        $failureMessage = ''
    }
    catch {
        $message = [string]$_.Exception.Message
        if ($message -match '^(INVALID|BLOCKED|FAILED|CANCELLED)\|(.*)$') {
            $state = [string]$Matches[1]
            $failureMessage = [string]$Matches[2]
        }
        else {
            $state = 'FAILED'
            $failureMessage = $message
        }
    }
    finally {
        if ($lockOwned) {
            try {
                Assert-PlatformFileIdentity -Lease $lockStream -Expected $lockStream.Observation -SingleLink | Out-Null
                $observedLockBytes = $lockStream.ReadAllBytes($lockBytes.Length)
                if ([Convert]::ToBase64String($observedLockBytes) -cne [Convert]::ToBase64String($lockBytes)) {
                    throw 'The core artifact lock ownership token changed.'
                }
            }
            catch {
                $state = 'FAILED'
                $failureMessage = "Core artifact lock ownership check failed before final evidence publication: $($_.Exception.Message)"
            }
        }
        $exitCode = [int]$script:StandardValidationExitCodes[$state]
        $finalEvidence = New-StandardCoreEvidence `
            -RunId $runId `
            -State $state `
            -ExitCode $exitCode `
            -ContentMode $contentMode `
            -Candidate $candidateEvidence `
            -Authority $authorityEvidence `
            -Adapter $adapterEvidence `
            -Checks @($checkEvidence.ToArray()) `
            -Artifacts $artifactEvidence `
            -SourceEvidence $sourceEvidence `
            -FailureMessage $failureMessage
        if ($null -ne $outputReservationStream) {
            try {
                Write-StandardValidationJsonReserved -Path $outputFull -Stream $outputReservationStream -Token $outputReservationToken -Value $finalEvidence
                $finalWritten = $true
            }
            catch {
                $finalWritten = $false
                if ($state -eq 'PASS') {
                    $state = 'FAILED'
                    $failureMessage = "Core evidence write failed: $($_.Exception.Message)"
                    $finalEvidence = New-StandardCoreEvidence -RunId $runId -State $state -ExitCode ([int]$script:StandardValidationExitCodes[$state]) -ContentMode $contentMode -Candidate $candidateEvidence -Authority $authorityEvidence -Adapter $adapterEvidence -Checks @($checkEvidence.ToArray()) -Artifacts $artifactEvidence -SourceEvidence $sourceEvidence -FailureMessage $failureMessage
                }
            }
            try { $outputReservationStream.Dispose() } catch { }
            $outputReservationStream = $null
        }
        if ($lockOwned) {
            try {
                $lockStream.Dispose()
                $lockStream = $null
                if (-not [IO.File]::Exists($lockPath)) { throw 'The owned core artifact lock disappeared during finalization.' }
                $expectedLockBytes = $lockBytes
                $observedLockBytes = [IO.File]::ReadAllBytes($lockPath)
                if ([Convert]::ToBase64String($observedLockBytes) -cne [Convert]::ToBase64String($expectedLockBytes)) {
                    throw 'The core artifact lock ownership token changed after final evidence publication; the lock was preserved.'
                }
                [IO.File]::Delete($lockPath)
                if ([IO.File]::Exists($lockPath)) { throw 'The owned core artifact lock still exists after deletion.' }
                $lockOwned = $false
            }
            catch {
                # The unique final evidence is already published while this run
                # owned the lock. Preserve its state and exit code; changing
                # them here would make stdout/persisted evidence disagree.
                [Console]::Error.WriteLine("Core artifact lock cleanup warning after evidence publication: $($_.Exception.Message)")
            }
        }
        elseif ($null -ne $lockStream) {
            try { $lockStream.Dispose() } catch { }
            $lockStream = $null
        }
        if ($null -ne $lockGate) { $lockGate.Dispose() }
        if ($null -ne $lockParent) { $lockParent.Dispose() }
    }
    if ($state -ne [string]$finalEvidence.state) {
        $finalEvidence = New-StandardCoreEvidence -RunId $runId -State $state -ExitCode ([int]$script:StandardValidationExitCodes[$state]) -ContentMode $contentMode -Candidate $candidateEvidence -Authority $authorityEvidence -Adapter $adapterEvidence -Checks @($checkEvidence.ToArray()) -Artifacts $artifactEvidence -SourceEvidence $sourceEvidence -FailureMessage $failureMessage
    }
    return $finalEvidence
}

function Invoke-StandardValidationRun {
    param(
        [Parameter(Mandatory = $true)][string] $CandidateRoot,
        [Parameter(Mandatory = $true)][string] $AdapterPath,
        [Parameter(Mandatory = $true)][string] $ArtifactsRoot,
        [string] $OutputPath,
        [Parameter(Mandatory = $true)][string] $SourceRepository,
        [Parameter(Mandatory = $true)][string] $SourceRevision,
        [Parameter(Mandatory = $true)][string] $BaseRevision,
        [Parameter(Mandatory = $true)][string] $EventName,
        [string] $CandidateArchivePath,
        [string] $CandidateAcquisitionEvidencePath,
        [string] $CandidateArchiveSha256,
        [string] $SupervisorLaunchBindingPath,
        [string] $ValidationRunId,
        [string] $AuthorityRevision,
        [string] $AuthorityArchivePath,
        [string] $AuthoritySnapshotEvidencePath,
        [int] $TimeoutSeconds = 300,
        [string] $CancellationPath,
        [string] $TrustedToolRoot,
        [bool] $AllowDevelopmentContent = $false,
        [bool] $SourceValidation = $false,
        [bool] $DevelopmentHarness = $false,
        [bool] $SemanticTriggered = $false,
        [bool] $SemanticConsent = $false,
        [string] $SemanticProvider,
        [string] $SemanticPurpose,
        [string] $SemanticScope,
        [string] $SemanticEvidencePath,
        [string] $SemanticConsentRequestPath,
        [string] $SemanticConsentDecisionPath,
        [string] $SemanticPublicKeyPath,
        [string] $SemanticPublicKeyId,
        [string] $AiReviewEvidencePath,
        [string] $HumanApprovalEvidencePath,
        [string] $PublishInstallEvidencePath,
        [string] $PostInstallEvidencePath,
        [bool] $CompleteLifecycle = $false,
        [bool] $SourceMergeExceptionReview = $false,
        [bool] $ProtectedSourceMergeCheck = $false,
        [string] $ProtectedCentralRevision = '',
        [string] $ProtectedWorkflowRevision = '',
        [string] $ProtectedAuthorityArchiveSha256 = ''
    )

    if ($CompleteLifecycle -and -not $DevelopmentHarness) {
        try {
            $productionTrustAnchorRoot = Join-Path $script:StandardValidationRepositoryRoot 'docs/standards/trust-anchors'
            foreach ($keyId in @('supervisor', 'humanApproval')) {
                [void](Get-StandardValidationTrustAnchorPath -KeyId $keyId -TrustAnchorRoot $productionTrustAnchorRoot)
            }
        }
        catch {
            $rawMessage = [string]$_.Exception.Message
            if (-not $rawMessage.StartsWith('BLOCKED|', [StringComparison]::Ordinal)) { throw }
            $message = $rawMessage.Substring('BLOCKED|'.Length)
            $preflightStages = New-StandardValidationStages
            foreach ($stage in $preflightStages) {
                Complete-StandardValidationStage -Stage $stage -Status 'not-applicable' -Reason 'Production lifecycle trust is revoked.'
            }
            return New-StandardValidationCandidateEvidence `
                -RunId ([guid]::Empty) `
                -State 'BLOCKED' `
                -ExitCode ([int]$script:StandardValidationExitCodes['BLOCKED']) `
                -ReleaseEligible $false `
                -Stages $preflightStages `
                -FailureState 'BLOCKED' `
                -FailureMessage $message `
                -DevelopmentHarness $false
        }
    }

    if (-not $DevelopmentHarness -and -not $CompleteLifecycle) {
        $coreConflicts = New-Object 'System.Collections.Generic.List[string]'
        foreach ($entry in @(
                @('CandidateArchivePath', $CandidateArchivePath),
                @('CandidateAcquisitionEvidencePath', $CandidateAcquisitionEvidencePath),
                @('CandidateArchiveSha256', $CandidateArchiveSha256),
                @('SupervisorLaunchBindingPath', $SupervisorLaunchBindingPath),
                @('AuthorityArchivePath', $AuthorityArchivePath),
                @('AuthoritySnapshotEvidencePath', $AuthoritySnapshotEvidencePath),
                @('RunId', $(if ($SourceValidation) { $null } else { $ValidationRunId })),
                @('SemanticProvider', $SemanticProvider),
                @('SemanticPurpose', $SemanticPurpose),
                @('SemanticScope', $SemanticScope),
                @('SemanticEvidencePath', $SemanticEvidencePath),
                @('SemanticConsentRequestPath', $SemanticConsentRequestPath),
                @('SemanticConsentDecisionPath', $SemanticConsentDecisionPath),
                @('SemanticPublicKeyPath', $SemanticPublicKeyPath),
                @('SemanticPublicKeyId', $SemanticPublicKeyId),
                @('AiReviewEvidencePath', $AiReviewEvidencePath),
                @('HumanApprovalEvidencePath', $HumanApprovalEvidencePath),
                @('PublishInstallEvidencePath', $PublishInstallEvidencePath),
                @('PostInstallEvidencePath', $PostInstallEvidencePath),
                @('ProtectedCentralRevision', $ProtectedCentralRevision),
                @('ProtectedWorkflowRevision', $ProtectedWorkflowRevision),
                @('ProtectedAuthorityArchiveSha256', $ProtectedAuthorityArchiveSha256)
            )) {
            if (-not [string]::IsNullOrWhiteSpace([string]$entry[1])) { $coreConflicts.Add([string]$entry[0]) }
        }
        if ($SemanticTriggered -or $SemanticConsent -or $SourceMergeExceptionReview -or $ProtectedSourceMergeCheck) { $coreConflicts.Add('legacy lifecycle switches') }
        return Invoke-StandardCoreValidationRun `
            -CandidateRoot $CandidateRoot `
            -AdapterPath $AdapterPath `
            -ArtifactsRoot $ArtifactsRoot `
            -OutputPath $OutputPath `
            -SourceRepository $SourceRepository `
            -SourceRevision $SourceRevision `
            -BaseRevision $BaseRevision `
            -EventName $EventName `
            -AuthorityRevision $AuthorityRevision `
            -TimeoutSeconds $TimeoutSeconds `
            -CancellationPath $CancellationPath `
            -TrustedToolRoot $TrustedToolRoot `
            -AllowDevelopmentContent $AllowDevelopmentContent `
            -SourceValidation $SourceValidation -ValidationRunId $ValidationRunId `
            -CoreModeConflict $(if ($coreConflicts.Count -gt 0) { 'Ordinary core mode rejects legacy options: ' + (($coreConflicts | Select-Object -Unique) -join ', ') + '.' } else { $null })
    }
    if (Test-Path -LiteralPath $AdapterPath -PathType Leaf) {
        try {
            $modeSnapshot = Get-StandardValidationJsonSnapshot -Path $AdapterPath -Context 'mode-selection adapter'
            if (($modeSnapshot.value.schemaVersion -is [int] -or $modeSnapshot.value.schemaVersion -is [long]) -and [int64]$modeSnapshot.value.schemaVersion -eq 2 -and
                [string]$modeSnapshot.value.adapter -ceq 'standard-core-adapter-v2') {
                return Invoke-StandardCoreValidationRun `
                    -CandidateRoot $CandidateRoot `
                    -AdapterPath $AdapterPath `
                    -ArtifactsRoot $ArtifactsRoot `
                    -OutputPath $OutputPath `
                    -SourceRepository $SourceRepository `
                    -SourceRevision $SourceRevision `
                    -BaseRevision $BaseRevision `
                    -EventName $EventName `
                    -AuthorityRevision $AuthorityRevision `
                    -TimeoutSeconds $TimeoutSeconds `
                    -CancellationPath $CancellationPath `
                    -TrustedToolRoot $TrustedToolRoot `
                    -AllowDevelopmentContent $AllowDevelopmentContent `
                    -CoreModeConflict 'Core v2 adapters cannot be used with -DevelopmentHarness or -CompleteLifecycle.'
            }
        }
        catch {
            if ([string]$_.Exception.Message -like 'BLOCKED|*') { throw }
        }
    }

    if ($SourceValidation) { throw 'INVALID|Source validation cannot be combined with advanced lifecycle or development harness.' }
    $script:StandardValidationAuthorityEvidence = $null
    $script:StandardValidationLaunchBinding = $null
    $script:StandardValidationLastEvent = $null
    $runId = if ($DevelopmentHarness) { [guid]::NewGuid() } else { [guid]::Empty }
    $stages = New-StandardValidationStages
    $state = 'FAILED'
    $failureState = 'FAILED'
    $failureMessage = 'Validation did not complete.'
    $releaseEligible = $false
    $candidateEvidence = $null
    $adapterEvidence = $null
    $runRoot = $null
    $childWorkingRoot = $null
    $lockPath = $null
    $lockCreated = $false
    $finalWritten = $false
    $artifactRootFull = $null
    $trustedToolRootFull = $null
    $trustAnchorRootFull = $null
    $outputFull = $null
    $outputReservationStream = $null
    $outputReservationToken = $null
    $originalCandidateRoot = $null
    $adapterFull = $null
    $expectedCandidateContentSha256 = $null
    $expectedAdapterSha256 = $null
    $candidateInventory = $null
    $candidateAcquisition = $null
    $adapter = $null
    $adapterSnapshot = $null
    $adapterSnapshotSha256 = $null
    $adapterResult = $null
    $contractResult = $null
    $authorityEvidence = $null
    $requiresHumanReview = $false
    $analyzerSemanticRequired = $false
    $semanticRequiredSources = New-Object 'System.Collections.Generic.List[string]'
    $semanticReplayLedger = @{}
    $repositoryTestEvidence = @()
    $supplementalReviewEvidence = @()
    $supplementalReviewObserved = $false
    $supplementalReviewFailure = $null
    $authorityBinding = $null
    $launchBinding = $null
    $script:StandardValidationEvidenceArtifactLedger = New-Object 'System.Collections.Generic.List[object]'

    try {
        if (-not $DevelopmentHarness) {
            $productionTrustAnchorRoot = Join-Path $script:StandardValidationRepositoryRoot 'docs/standards/trust-anchors'
            foreach ($keyId in @('supervisor', 'humanApproval')) {
                [void](Get-StandardValidationTrustAnchorPath -KeyId $keyId -TrustAnchorRoot $productionTrustAnchorRoot)
            }
        }
        if ($SourceMergeExceptionReview -and -not $DevelopmentHarness) {
            throw 'INVALID|Source merge exception review is limited to the non-release development harness.'
        }
        if ($ProtectedSourceMergeCheck -and -not $SourceMergeExceptionReview) {
            throw 'INVALID|Protected source merge decision requires observed supplemental review.'
        }
        if ($TimeoutSeconds -lt 1) { throw 'INVALID|TimeoutSeconds must be at least one second.' }
        Assert-StandardValidationSourceRepository -Value $SourceRepository
        Assert-StandardValidationRevision -Value $SourceRevision -Context 'SourceRevision'
        Assert-StandardValidationRevision -Value $BaseRevision -Context 'BaseRevision'
        if (-not [string]::IsNullOrWhiteSpace($CandidateArchiveSha256)) {
            Assert-StandardValidationSha256 -Value $CandidateArchiveSha256 -Context 'CandidateArchiveSha256'
        }
        if ([string]::IsNullOrWhiteSpace($TrustedToolRoot)) { $TrustedToolRoot = Split-Path -Parent $PSScriptRoot }
        $originalCandidateRoot = Assert-StandardValidationCanonicalRootPath -Path $CandidateRoot -Context 'CandidateRoot'
        $adapterFull = Assert-StandardValidationCanonicalRootPath -Path $AdapterPath -Context 'AdapterPath'
        $artifactRootFull = Assert-StandardValidationCanonicalRootPath -Path $ArtifactsRoot -Context 'ArtifactsRoot'
        $trustedToolRootFull = Assert-StandardValidationCanonicalRootPath -Path $TrustedToolRoot -Context 'TrustedToolRoot'
        $trustAnchorRootFull = if ($DevelopmentHarness) {
            $trustedToolRootFull
        }
        else {
            Assert-StandardValidationCanonicalRootPath `
                -Path (Join-Path $script:StandardValidationRepositoryRoot 'docs/standards/trust-anchors') `
                -Context 'immutable validation trust-anchor root'
        }
        if (-not (Test-Path -LiteralPath $originalCandidateRoot -PathType Container)) { throw 'INVALID|CandidateRoot is not a directory.' }
        if (-not (Test-Path -LiteralPath $adapterFull -PathType Leaf)) { throw 'INVALID|AdapterPath is not a file.' }
        if (-not (Test-Path -LiteralPath $trustedToolRootFull -PathType Container)) { throw 'INVALID|TrustedToolRoot is not a directory.' }
        Assert-StandardValidationDistinctRoots -First $originalCandidateRoot -Second $artifactRootFull -Context 'CandidateRoot and ArtifactsRoot'
        Assert-StandardValidationOutsideRoot -Path $trustedToolRootFull -Root $originalCandidateRoot -Context 'TrustedToolRoot'
        Assert-StandardValidationOutsideRoot -Path $trustedToolRootFull -Root $artifactRootFull -Context 'TrustedToolRoot'
        Assert-StandardValidationOutsideRoot -Path $adapterFull -Root $originalCandidateRoot -Context 'AdapterPath'
        Assert-StandardValidationOutsideRoot -Path $adapterFull -Root $artifactRootFull -Context 'AdapterPath'
        Assert-StandardValidationNoReparsePoints -Root $adapterFull -Context 'adapter'
        Assert-StandardValidationNoReparsePoints -Root $trustedToolRootFull -Context 'TrustedToolRoot'
        Assert-StandardValidationOutsideRoot -Path $artifactRootFull -Root (Split-Path -Parent $PSScriptRoot) -Context 'ArtifactsRoot'
        [void](New-Item -ItemType Directory -Path $artifactRootFull -Force)
        Assert-StandardValidationNoReparsePoints -Root $artifactRootFull -Context 'ArtifactsRoot'
        if ([string]::IsNullOrWhiteSpace($OutputPath)) { $OutputPath = Join-Path $artifactRootFull 'standard-validation-evidence.json' }
        $outputFull = Get-StandardValidationFullPath -Path $OutputPath -Context 'OutputPath'
        if (-not (Test-StandardValidationPathWithin -Path $outputFull -Root $artifactRootFull -IncludeRoot)) {
            throw 'INVALID|OutputPath must be under ArtifactsRoot.'
        }
        if (Test-Path -LiteralPath $outputFull -PathType Leaf) {
            throw 'INVALID|OutputPath already exists; evidence is create-only and cannot be overwritten.'
        }
        $outputReservation = New-StandardValidationOutputReservation -Path $outputFull
        $outputReservationStream = $outputReservation.stream
        $outputReservationToken = [string]$outputReservation.token
        if (-not [string]::IsNullOrWhiteSpace($ValidationRunId)) {
            if (-not $DevelopmentHarness) {
                throw 'INVALID|Production validation run IDs are generated by the trusted supervisor and cannot be supplied by the caller.'
            }
            $providedRunId = [guid]::Empty
            if (-not [guid]::TryParseExact($ValidationRunId, 'N', [ref]$providedRunId) -or
                $providedRunId.ToString('N') -cne $ValidationRunId) {
                throw 'INVALID|RunId must be a lowercase 32-character hexadecimal value.'
            }
            $runId = $providedRunId
        }
        $adapterSnapshot = Get-StandardValidationJsonSnapshot -Path $adapterFull -Context 'standard validation adapter'
        $adapter = $adapterSnapshot.value
        $adapterSnapshotSha256 = [string]$adapterSnapshot.sha256
        if (-not $DevelopmentHarness) {
            if ([string]::IsNullOrWhiteSpace($SupervisorLaunchBindingPath)) {
                throw 'INVALID|Production validation requires SupervisorLaunchBindingPath from the trusted supervisor.'
            }
            if ([string]::IsNullOrWhiteSpace($AuthorityRevision) -or [string]::IsNullOrWhiteSpace($AuthorityArchivePath) -or
                [string]::IsNullOrWhiteSpace($AuthoritySnapshotEvidencePath)) {
                throw 'INVALID|Production validation requires AuthorityRevision, AuthorityArchivePath, and AuthoritySnapshotEvidencePath.'
            }
            $launchBinding = Assert-StandardValidationSupervisorLaunchBinding `
                -Path $SupervisorLaunchBindingPath `
                -CandidateRoot $originalCandidateRoot `
                -AdapterPath $adapterFull `
                -AdapterSha256 $adapterSnapshotSha256 `
                -ArtifactsRoot $artifactRootFull `
                -OutputPath $outputFull `
                -TrustedToolRoot $trustedToolRootFull `
                -SourceRepository $SourceRepository `
                -SourceRevision $SourceRevision `
                -BaseRevision $BaseRevision `
                -EventName $EventName `
                -CandidateArchiveSha256 $CandidateArchiveSha256 `
                -AuthorityRevision $AuthorityRevision `
                -TrustAnchorRoot $trustAnchorRootFull `
                -Context 'trusted supervisor launch binding'
            $runId = [guid]::ParseExact([string]$launchBinding.resolutionRunId, 'N')
            $consumption = Consume-StandardValidationSupervisorLaunchBinding `
                -Binding $launchBinding `
                -CandidateRoot $originalCandidateRoot `
                -ArtifactsRoot $artifactRootFull `
                -TrustedToolRoot $trustedToolRootFull `
                -Context 'trusted supervisor launch binding'
            $launchBinding.consumptionPath = [string]$consumption.path
            $launchBinding.consumptionSha256 = [string]$consumption.sha256
            $adapterSha256AfterBinding = Get-StandardValidationFileSha256 -Path $adapterFull -Context 'adapter launch handoff revalidation'
            if ($adapterSha256AfterBinding -cne $adapterSnapshotSha256) {
                throw 'BLOCKED|Adapter changed during the trusted supervisor launch handoff.'
            }
            [void](Register-StandardValidationEvidenceArtifact `
                -Path $launchBinding.path `
                -ExpectedSha256 ([string]$launchBinding.sha256) `
                -Context 'trusted supervisor launch binding')
            $script:StandardValidationLaunchBinding = $launchBinding
        }
        if ($DevelopmentHarness) {
            $authorityBinding = [ordered]@{
                status = 'unverified-development-harness'; verified = $false; repository = $script:StandardValidationAuthorityRepository; revision = $null
                archivePath = $null; archiveUrl = $null; archivePrefix = $null; archiveSha256 = ('0' * 64); snapshotEvidencePath = $null
                snapshotEvidenceSha256 = ('0' * 64); snapshotInventorySha256 = ('0' * 64); selectedFiles = @()
            }
        }
        else {
            $authorityBinding = Assert-StandardValidationAuthoritySnapshot `
                -RepositoryRoot (Split-Path -Parent $PSScriptRoot) `
                -AuthorityRevision $AuthorityRevision `
                -AuthorityArchivePath $AuthorityArchivePath `
                -AuthoritySnapshotEvidencePath $AuthoritySnapshotEvidencePath `
                -TrustAnchorRoot $trustAnchorRootFull `
                -ArtifactsRoot $artifactRootFull `
                -StagingRoot (Join-Path $artifactRootFull 'acquisition/authority-archive') `
                -Context 'authority snapshot'
        }
        $contractResult = Assert-StandardValidationContractFiles `
            -RepositoryRoot (Split-Path -Parent $PSScriptRoot) `
            -DevelopmentHarness $DevelopmentHarness `
            -TrustAnchorRoot $trustAnchorRootFull
        $skillSpectorPolicyStage = @($contractResult.policy.stages | Where-Object { [string]$_.id -ceq 'skillspector-static' })
        if ($skillSpectorPolicyStage.Count -ne 1) { throw 'INVALID|Validation security policy has no unique SkillSpector stage.' }
        $skillSpectorPlatformPolicy = Get-StandardValidationProperty -Object $skillSpectorPolicyStage[0] -Name 'platformUnavailableException'
        $authorityEvidence = $contractResult.authority
        $authorityEvidence.binding = $authorityBinding
        $script:StandardValidationAuthorityEvidence = $authorityEvidence
        if (-not $DevelopmentHarness) {
            $runId = Get-StandardValidationProductionRunId `
                -Adapter $adapter `
                -CandidateRoot $originalCandidateRoot `
                -ArtifactsRoot $artifactRootFull `
                -TrustedToolRoot $trustedToolRootFull `
                -TrustAnchorRoot $trustAnchorRootFull `
                -ExpectedRunId $runId `
                -ExpectedLaunchIssuedAt $launchBinding.issuedAt
        }
        $adapterResult = Assert-StandardValidationAdapter `
            -Adapter $adapter `
            -CandidateRoot $originalCandidateRoot `
            -ArtifactsRoot $artifactRootFull `
            -TrustedToolRoot $trustedToolRootFull `
            -TrustAnchorRoot $trustAnchorRootFull `
            -RunId $runId `
            -DevelopmentHarness $DevelopmentHarness
        try {
            $authorityGateFullPath = Get-StandardValidationFullPath `
                -Path (Join-Path $script:StandardValidationRepositoryRoot ([string]$contractResult.authority.authorityGatePath)) `
                -Context 'canonical authority gate'
            Assert-StandardValidationRegularFile -Path $authorityGateFullPath -Context 'canonical authority gate'
            . $authorityGateFullPath -DefineFunctionsOnly
            [void](Assert-AuthorityConsumerEntryPointContract -RepositoryRoot $originalCandidateRoot -CanonicalValidatorPath $adapterResult.canonicalValidatorPath -Policy $contractResult.policy)
        }
        catch {
            throw "BLOCKED|Consumer entry-point contract failed: $($_.Exception.Message)"
        }
        if ($DevelopmentHarness) {
            $candidateAcquisition = [ordered]@{
                status = 'unverified-development-harness'; verified = $false; sourceRepository = $SourceRepository; sourceRevision = $SourceRevision
                baseRevision = $BaseRevision; eventName = $EventName; archivePath = $null; archiveUrl = $null; archiveSha256 = if ($CandidateArchiveSha256) { $CandidateArchiveSha256 } else { ('0' * 64) }
                archivePrefix = $null; contentSha256 = $null; evidencePath = $null; evidenceSha256 = ('0' * 64)
            }
        }
        else {
            if ([string]::IsNullOrWhiteSpace($CandidateArchivePath) -or [string]::IsNullOrWhiteSpace($CandidateAcquisitionEvidencePath) -or
                [string]::IsNullOrWhiteSpace($CandidateArchiveSha256)) {
                throw 'INVALID|Production validation requires CandidateArchivePath, CandidateAcquisitionEvidencePath, and CandidateArchiveSha256.'
            }
            $candidateAcquisition = Assert-StandardValidationCandidateAcquisition `
                -CandidateRoot $originalCandidateRoot `
                -CandidateArchivePath $CandidateArchivePath `
                -CandidateAcquisitionEvidencePath $CandidateAcquisitionEvidencePath `
                -TrustAnchorRoot $trustAnchorRootFull `
                -ArtifactsRoot $artifactRootFull `
                -StagingRoot (Join-Path $artifactRootFull 'acquisition/candidate-archive') `
                -ExpectedSourceRepository $SourceRepository `
                -ExpectedSourceRevision $SourceRevision `
                -ExpectedBaseRevision $BaseRevision `
                -ExpectedEventName $EventName `
                -CandidateArchiveSha256 $CandidateArchiveSha256 `
                -Context 'candidate acquisition'
        }
        $candidateInventory = Get-StandardValidationInventory -Root $originalCandidateRoot -Context 'candidate'
        $expectedCandidateContentSha256 = Get-StandardValidationInventorySha256 -Inventory $candidateInventory
        if (-not $DevelopmentHarness -and [string]$candidateAcquisition.contentSha256 -cne $expectedCandidateContentSha256) {
            throw 'BLOCKED|Candidate acquisition receipt content identity does not match the candidate root.'
        }
        $candidateArchivePathForChildren = if ($DevelopmentHarness) { $null } else { [string]$candidateAcquisition.archivePath }
        $candidateArchiveSha256ForChildren = if ($DevelopmentHarness) { $null } else { [string]$candidateAcquisition.archiveSha256 }
        $candidateAcquisitionEvidencePathForChildren = if ($DevelopmentHarness) { $null } else { [string]$candidateAcquisition.evidencePath }
        $candidateAcquisitionEvidenceSha256ForChildren = if ($DevelopmentHarness) { $null } else { [string]$candidateAcquisition.evidenceSha256 }
        $expectedAdapterSha256 = $adapterSnapshotSha256
        $candidateId = Get-StandardValidationTextSha256 -Value (
            "$SourceRepository`n$SourceRevision`n$BaseRevision`n$EventName`n$expectedCandidateContentSha256`n$expectedAdapterSha256`n$CandidateArchiveSha256"
        )
        $candidateEvidence = [ordered]@{
            sourceRepository = $SourceRepository
            sourceRevision = $SourceRevision
            baseRevision = $BaseRevision
            eventName = $EventName
            candidateId = $candidateId
            contentSha256 = $expectedCandidateContentSha256
            archiveSha256 = [string]$candidateAcquisition.archiveSha256
            acquisition = $candidateAcquisition
            inventory = $candidateInventory
            activeSkills = @($adapterResult.skills.ids)
        }
        $adapterEvidence = [ordered]@{
            schemaVersion = 1
            sha256 = $expectedAdapterSha256
            mode = $adapterResult.mode
            canonicalValidatorPath = $adapterResult.canonicalValidatorPath
            skillsRoot = $adapterResult.skills.relative
            activeSkills = @($adapterResult.skills.ids)
        }
        $executionKey = Get-StandardValidationTextSha256 -Value "$SourceRepository`n$SourceRevision`n$BaseRevision`n$EventName`n$candidateId"
        $lockDirectory = Join-Path $artifactRootFull 'locks'
        [void](New-Item -ItemType Directory -Path $lockDirectory -Force)
        $lockPath = Join-Path $lockDirectory "$executionKey.lock"
        try {
            $lockParent = Open-StandardValidationDirectory $lockDirectory
            try { $lockStream = Open-PlatformFile -ParentLease $lockParent -Leaf ([IO.Path]::GetFileName($lockPath)) -Access ReadWrite -CreateMode CreateNew }
            finally { $lockParent.Dispose() }
            try {
                $lockBytes = (New-Object Text.UTF8Encoding($false)).GetBytes(([ordered]@{ runId = $runId.ToString(); candidateId = $candidateId; eventName = $EventName } | ConvertTo-Json -Compress) + [Environment]::NewLine)
                $lockStream.WriteNewBytes($lockBytes)
            }
            finally { $lockStream.Dispose() }
            $lockCreated = $true
        }
        catch { throw 'INVALID|A canonical execution already exists for this event and candidate.' }
        $runRoot = Join-Path (Join-Path $artifactRootFull 'runs') $executionKey
        [void](New-Item -ItemType Directory -Path $runRoot -Force)
        # Keep the process-boundary path compact for Windows PowerShell 5.1.
        # The full execution key remains the canonical lock/run identity; the
        # child directory is ephemeral and uses a fresh supervisor-generated
        # N-format GUID so it cannot inherit caller-controlled identity or
        # collide with a stale execution root.
        $childWorkingKey = [guid]::NewGuid().ToString('N')
        $childWorkingRoot = Join-Path (Join-Path $artifactRootFull 'child-work') $childWorkingKey
        $childWorkingRoot = Assert-StandardValidationCanonicalRootPath -Path $childWorkingRoot -Context 'child working root'
        [void](New-Item -ItemType Directory -Path $childWorkingRoot -Force)
        Assert-StandardValidationNoReparsePoints -Root $childWorkingRoot -Context 'child working root'
        $snapshotRoot = Join-Path $runRoot 'candidate-snapshot'
        Copy-StandardValidationSnapshot -Source $originalCandidateRoot -Destination $snapshotRoot
        $snapshotInventory = Get-StandardValidationInventory -Root $snapshotRoot -Context 'candidate snapshot'
        if ((Get-StandardValidationInventorySha256 -Inventory $snapshotInventory) -cne $expectedCandidateContentSha256) {
            throw 'FAILED|Candidate snapshot identity does not match the source candidate.'
        }
        $activeSkillsText = (@($adapterResult.skills.ids | Sort-Object) -join ';')
        $snapshotSkillsRoot = Join-Path $snapshotRoot $adapterResult.skills.relative

        $stage = Get-StandardValidationStage -Stages $stages -Id 'controlled-acquisition'
        Start-StandardValidationStage -Stage $stage
        Complete-StandardValidationStage -Stage $stage -Status passed
        Write-StandardValidationStageReceipt -RunRoot $runRoot -Stage $stage

        $stage = Get-StandardValidationStage -Stages $stages -Id 'integrity-verification'
        Start-StandardValidationStage -Stage $stage
        Assert-StandardValidationCandidateUnchanged -CandidateRoot $originalCandidateRoot -ExpectedContentSha256 $expectedCandidateContentSha256 -AdapterPath $adapterFull -ExpectedAdapterSha256 $expectedAdapterSha256
        Complete-StandardValidationStage -Stage $stage -Status passed
        Write-StandardValidationStageReceipt -RunRoot $runRoot -Stage $stage

        $stage = Get-StandardValidationStage -Stages $stages -Id 'package-validation'
        Start-StandardValidationStage -Stage $stage
        $invocation = Invoke-StandardValidationCommandAndRecord `
            -CommandSpec $adapterResult.commands.packageAdapter `
            -RunRoot $runRoot `
            -ChildWorkingRoot $childWorkingRoot `
            -StageId $stage.id `
            -ToolId 'package-adapter' `
            -CandidateId $candidateId `
            -ExpectedActiveSkills $adapterResult.skills.ids `
            -SnapshotRoot $snapshotRoot `
            -ExpectedSnapshotContentSha256 $expectedCandidateContentSha256 `
            -SkillsRoot $snapshotSkillsRoot `
            -ActiveSkillsText $activeSkillsText `
            -OriginalCandidateRoot $originalCandidateRoot `
            -ExpectedCandidateContentSha256 $expectedCandidateContentSha256 `
            -CandidateArchivePath $candidateArchivePathForChildren `
            -ExpectedCandidateArchiveSha256 $candidateArchiveSha256ForChildren `
            -CandidateAcquisitionEvidencePath $candidateAcquisitionEvidencePathForChildren `
            -ExpectedCandidateAcquisitionEvidenceSha256 $candidateAcquisitionEvidenceSha256ForChildren `
            -AdapterPath $adapterFull `
            -ExpectedAdapterSha256 $expectedAdapterSha256 `
            -TimeoutSeconds $TimeoutSeconds `
            -CancellationPath $CancellationPath `
            -OutputReservationStream $outputReservationStream `
            -OutputReservationPath $outputFull `
            -OutputReservationToken $outputReservationToken
        $stage.events += $invocation.event
        $requiresHumanReview = [bool](Assert-StandardValidationFindings -Envelope $invocation.envelope -Context 'package adapter')
        if (Get-StandardValidationSemanticRequirement -Envelope $invocation.envelope -Context 'package adapter') {
            $analyzerSemanticRequired = $true
            [void]$semanticRequiredSources.Add('package-validation/package-adapter')
        }
        foreach ($skill in @($adapterResult.skills.records)) {
            foreach ($toolName in @('skillValidator', 'skillTools')) {
                $toolId = if ($toolName -ceq 'skillValidator') { 'skill-validator' } else { 'skill-tools' }
                $invocation = Invoke-StandardValidationCommandAndRecord `
                    -CommandSpec $adapterResult.commands[$toolName] `
                    -RunRoot $runRoot `
                    -ChildWorkingRoot $childWorkingRoot `
                    -StageId $stage.id `
                    -ToolId $toolId `
                    -CandidateId $candidateId `
                    -SkillId $skill.id `
                    -SkillInventorySha256 $skill.inventorySha256 `
                    -SnapshotRoot $snapshotRoot `
                    -ExpectedSnapshotContentSha256 $expectedCandidateContentSha256 `
                    -SkillsRoot $snapshotSkillsRoot `
                    -ActiveSkillsText $activeSkillsText `
                    -OriginalCandidateRoot $originalCandidateRoot `
                    -ExpectedCandidateContentSha256 $expectedCandidateContentSha256 `
                    -CandidateArchivePath $candidateArchivePathForChildren `
                    -ExpectedCandidateArchiveSha256 $candidateArchiveSha256ForChildren `
                    -CandidateAcquisitionEvidencePath $candidateAcquisitionEvidencePathForChildren `
                    -ExpectedCandidateAcquisitionEvidenceSha256 $candidateAcquisitionEvidenceSha256ForChildren `
                    -AdapterPath $adapterFull `
                    -ExpectedAdapterSha256 $expectedAdapterSha256 `
                    -TimeoutSeconds $TimeoutSeconds `
                    -CancellationPath $CancellationPath `
                    -OutputReservationStream $outputReservationStream `
                    -OutputReservationPath $outputFull `
                    -OutputReservationToken $outputReservationToken
                $stage.events += $invocation.event
                if ([bool](Assert-StandardValidationFindings -Envelope $invocation.envelope -Context "$toolName/$($skill.id)")) { $requiresHumanReview = $true }
                if (Get-StandardValidationSemanticRequirement -Envelope $invocation.envelope -Context "$toolName/$($skill.id)") {
                    $analyzerSemanticRequired = $true
                    [void]$semanticRequiredSources.Add("package-validation/$toolId/$($skill.id)")
                }
            }
        }
        Complete-StandardValidationStage -Stage $stage -Status passed
        Write-StandardValidationStageReceipt -RunRoot $runRoot -Stage $stage

        $stage = Get-StandardValidationStage -Stages $stages -Id 'skillspector-static'
        Start-StandardValidationStage -Stage $stage
        $invocation = Invoke-StandardValidationCommandAndRecord `
            -CommandSpec $adapterResult.commands.staticAnalyzer `
            -RunRoot $runRoot `
            -ChildWorkingRoot $childWorkingRoot `
            -StageId $stage.id `
            -ToolId 'staticAnalyzer' `
            -CandidateId $candidateId `
            -ExpectedActiveSkills $adapterResult.skills.ids `
            -SnapshotRoot $snapshotRoot `
            -ExpectedSnapshotContentSha256 $expectedCandidateContentSha256 `
            -SkillsRoot $snapshotSkillsRoot `
            -ActiveSkillsText $activeSkillsText `
            -OriginalCandidateRoot $originalCandidateRoot `
            -ExpectedCandidateContentSha256 $expectedCandidateContentSha256 `
            -CandidateArchivePath $candidateArchivePathForChildren `
            -ExpectedCandidateArchiveSha256 $candidateArchiveSha256ForChildren `
            -CandidateAcquisitionEvidencePath $candidateAcquisitionEvidencePathForChildren `
            -ExpectedCandidateAcquisitionEvidenceSha256 $candidateAcquisitionEvidenceSha256ForChildren `
            -AdapterPath $adapterFull `
            -ExpectedAdapterSha256 $expectedAdapterSha256 `
            -TimeoutSeconds $TimeoutSeconds `
            -CancellationPath $CancellationPath `
            -OutputReservationStream $outputReservationStream `
            -OutputReservationPath $outputFull `
            -OutputReservationToken $outputReservationToken `
            -AllowPlatformUnavailable `
            -PlatformUnavailablePolicy $skillSpectorPlatformPolicy `
            -HostPlatform (Get-StandardValidationHostPlatform)
        $stage.events += $invocation.event
        if ([string](Get-StandardValidationProperty -Object $invocation.envelope -Name 'status') -ceq 'platform-unavailable') {
            $stage.platformUnavailableEvidence = Assert-StandardValidationSkillSpectorPlatformUnavailableEvidence `
                -Evidence (Get-StandardValidationProperty -Object $invocation.envelope -Name 'platformUnavailableEvidence') `
                -ProbeContext $invocation.probeContext `
                -Policy $skillSpectorPlatformPolicy `
                -HostPlatform (Get-StandardValidationHostPlatform)
            Complete-StandardValidationStage -Stage $stage -Status 'platform-unavailable' -Reason 'SkillSpector could not execute on this non-Windows platform; measured incompatibility evidence was accepted without scanner PASS or complete coverage.'
        }
        elseif ([string](Get-StandardValidationProperty -Object $invocation.envelope -Name 'scannerIdentity') -ne 'development-fixture-static-analyzer' -and
            [string]::IsNullOrWhiteSpace([string](Get-StandardValidationProperty -Object $invocation.envelope -Name 'scannerIdentity'))) {
            throw 'FAILED|Static evidence is missing scanner identity.'
        }
        if ([string](Get-StandardValidationProperty -Object $invocation.envelope -Name 'status') -cne 'platform-unavailable' -and
            [string](Get-StandardValidationProperty -Object $invocation.envelope -Name 'analyzerCompleteness') -cne 'complete') {
            throw 'FAILED|Static analyzer coverage is incomplete.'
        }
        $staticSkills = Get-StandardValidationProperty -Object $invocation.envelope -Name 'activeSkills'
        if ([string](Get-StandardValidationProperty -Object $invocation.envelope -Name 'status') -cne 'platform-unavailable' -and
            ($staticSkills -isnot [array] -or (@($staticSkills | Sort-Object) -join "`n") -cne (@($adapterResult.skills.ids | Sort-Object) -join "`n"))) {
            throw 'FAILED|Static analyzer did not cover every active Skill.'
        }
        if ([string](Get-StandardValidationProperty -Object $invocation.envelope -Name 'status') -cne 'platform-unavailable') {
            $staticExceptionScannerVersion = ''
            $staticSuppressed = Get-StandardValidationProperty -Object $invocation.envelope -Name 'suppressedFindings'
            if ($staticSuppressed -is [array] -and $staticSuppressed.Count -gt 0) {
                $staticApprovedSources = (Get-StandardValidationJsonSnapshot -Path (Join-Path $script:StandardValidationRepositoryRoot 'docs/standards/skillspector-approved-sources.json') -Context 'SkillSpector approved-source registry').value
                $staticApprovedEntry = @($staticApprovedSources.entries.PSObject.Properties | Where-Object { $_.Name -ceq [string]$staticApprovedSources.active })
                if ($staticApprovedEntry.Count -ne 1) { throw 'BLOCKED|Static analyzer approved scanner version is unavailable.' }
                $staticExceptionScannerVersion = [string]$staticApprovedEntry[0].Value.version
            }
            [void](Assert-StandardValidationStaticExceptions -Envelope $invocation.envelope -SnapshotRoot $snapshotRoot -ActiveSkills @($adapterResult.skills.ids) -ScannerVersion $staticExceptionScannerVersion -Context 'Static analyzer')
            if ([bool](Assert-StandardValidationFindings -Envelope $invocation.envelope -Context 'Static analyzer')) { $requiresHumanReview = $true }
            if (Get-StandardValidationSemanticRequirement -Envelope $invocation.envelope -Context 'Static analyzer') {
                $analyzerSemanticRequired = $true
                [void]$semanticRequiredSources.Add('skillspector-static/staticAnalyzer')
            }
            Complete-StandardValidationStage -Stage $stage -Status passed
        }
        Write-StandardValidationStageReceipt -RunRoot $runRoot -Stage $stage

        $stage = Get-StandardValidationStage -Stages $stages -Id 'repository-tests'
        Start-StandardValidationStage -Stage $stage
        foreach ($test in @($adapterResult.repositoryTests)) {
            $invocation = Invoke-StandardValidationCommandAndRecord `
                -CommandSpec $test.command `
                -RunRoot $runRoot `
                -ChildWorkingRoot $childWorkingRoot `
                -StageId $stage.id `
                -ToolId $test.id `
                -CandidateId $candidateId `
                -SnapshotRoot $snapshotRoot `
                -ExpectedSnapshotContentSha256 $expectedCandidateContentSha256 `
                -SkillsRoot $snapshotSkillsRoot `
                -ActiveSkillsText $activeSkillsText `
                -OriginalCandidateRoot $originalCandidateRoot `
                -ExpectedCandidateContentSha256 $expectedCandidateContentSha256 `
                -CandidateArchivePath $candidateArchivePathForChildren `
                -ExpectedCandidateArchiveSha256 $candidateArchiveSha256ForChildren `
                -CandidateAcquisitionEvidencePath $candidateAcquisitionEvidencePathForChildren `
                -ExpectedCandidateAcquisitionEvidenceSha256 $candidateAcquisitionEvidenceSha256ForChildren `
                -AdapterPath $adapterFull `
                -ExpectedAdapterSha256 $expectedAdapterSha256 `
                -TimeoutSeconds $TimeoutSeconds `
                -CancellationPath $CancellationPath `
                -OutputReservationStream $outputReservationStream `
                -OutputReservationPath $outputFull `
                -OutputReservationToken $outputReservationToken
            $stage.events += $invocation.event
            $typedTestEvidence = Assert-StandardValidationRepositoryTestEnvelope `
                -Envelope $invocation.envelope `
                -Context "repository test '$($test.id)'"
            $repositoryTestEvidence += [pscustomobject][ordered]@{
                toolRole = if ($test.kind -ceq 'pester') { 'pester' } else { 'domain' }
                toolId = [string]$test.id
                eventId = [string]$invocation.event.eventId
                candidateId = [string]$candidateId
                outputSha256 = [string]$invocation.event.outputSha256
                testInventory = @($typedTestEvidence.testInventory)
                testResult = $typedTestEvidence.testResult
                domainAdapterResult = $typedTestEvidence.domainAdapterResult
            }
        }
        if (@($repositoryTestEvidence).Count -eq 0) {
            throw 'FAILED|Repository Tests produced no typed coverage evidence.'
        }
        Complete-StandardValidationStage -Stage $stage -Status passed
        Write-StandardValidationStageReceipt -RunRoot $runRoot -Stage $stage

        $stage = Get-StandardValidationStage -Stages $stages -Id 'conditional-semantic-scan'
        $effectiveSemanticTriggered = [bool]($SemanticTriggered -or $analyzerSemanticRequired)
        $semanticBridgeV2Inputs = @(
            $SemanticConsentRequestPath,
            $SemanticConsentDecisionPath,
            $SemanticPublicKeyPath,
            $SemanticPublicKeyId
        ) | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) }
        $semanticBridgeV2Requested = @($semanticBridgeV2Inputs).Count -gt 0
        $semanticBridgeV2Complete = @($semanticBridgeV2Inputs).Count -eq 4 -and -not [string]::IsNullOrWhiteSpace($SemanticEvidencePath)
        $stage.triggerDecision = [ordered]@{
            callerRequested = [bool]$SemanticTriggered
            analyzerRequired = [bool]$analyzerSemanticRequired
            analyzerSources = @($semanticRequiredSources.ToArray())
            effectiveTriggered = $effectiveSemanticTriggered
        }
        if (-not $effectiveSemanticTriggered) {
            if ($semanticBridgeV2Requested) {
                Start-StandardValidationStage -Stage $stage
                Complete-StandardValidationStage -Stage $stage -Status blocked -Reason 'Semantic bridge v2 inputs were supplied without an effective semantic trigger.'
                Write-StandardValidationStageReceipt -RunRoot $runRoot -Stage $stage
                throw 'BLOCKED|Semantic bridge v2 inputs require an effective semantic trigger.'
            }
            Complete-StandardValidationStage -Stage $stage -Status 'not-applicable' -Reason 'Canonical analyzer envelopes did not require semantic analysis and the caller did not add a trigger.'
        }
        elseif ($semanticBridgeV2Requested -and -not $semanticBridgeV2Complete) {
            Start-StandardValidationStage -Stage $stage
            Complete-StandardValidationStage -Stage $stage -Status blocked -Reason 'Semantic bridge v2 requires consent request, decision, evidence, public key, and expected key identity.'
            Write-StandardValidationStageReceipt -RunRoot $runRoot -Stage $stage
            throw 'BLOCKED|Semantic bridge v2 inputs are incomplete.'
        }
        elseif ($semanticBridgeV2Complete) {
            Start-StandardValidationStage -Stage $stage
            $semanticBridgeResult = Assert-StandardValidationSemanticBridgeV2Evidence `
                -ConsentRequestPath $SemanticConsentRequestPath `
                -ConsentDecisionPath $SemanticConsentDecisionPath `
                -EvidencePath $SemanticEvidencePath `
                -PublicKeyPath $SemanticPublicKeyPath `
                -ExpectedKeyId $SemanticPublicKeyId `
                -CandidateId $candidateId `
                -SourceRepository $SourceRepository `
                -SourceRevision $SourceRevision `
                -BaseRevision $BaseRevision `
                -ExpectedCandidateContentSha256 $expectedCandidateContentSha256 `
                -SnapshotRoot $snapshotRoot `
                -CandidateInventory $candidateInventory `
                -CandidateRoot $originalCandidateRoot `
                -ArtifactsRoot $artifactRootFull `
                -DevelopmentHarness $DevelopmentHarness `
                -CurrentRunId $runId `
                -ReplayLedger $semanticReplayLedger `
                -Context 'semantic v2 evidence'
            $semantic = $semanticBridgeResult.evidence
            $stage.semanticBridgeV2Evidence = [pscustomobject][ordered]@{
                schemaVersion = 2
                artifactType = 'semantic-evidence-v2'
                artifactClassification = 'local-semantic-bridge-v2'
                evidenceSha256 = [string]$semanticBridgeResult.evidenceSha256
                evidencePath = [string]$semanticBridgeResult.evidencePath
                attestationKeyId = [string]$semantic.attestation.keyId
                consentRequestSha256 = [string]$semantic.consent.consentRequestSha256
                consentArtifactSha256 = [string]$semantic.consent.consentArtifactSha256
                findingsSha256 = [string]$semantic.execution.findingsSha256
                verificationMode = 'development-harness-local-simulation-only'
                releaseEligible = $false
            }
            $stage.events += [pscustomobject][ordered]@{ eventId = [guid]::NewGuid().ToString(); stageId = $stage.id; toolId = 'imported-semantic-evidence-v2'; skillId = $null; candidateId = $candidateId; commandSha256 = Get-StandardValidationFileSha256 -Path $semanticBridgeResult.evidencePath -Context 'semantic v2 evidence'; exitCode = 0; status = 'passed'; outputSha256 = Get-StandardValidationFileSha256 -Path $semanticBridgeResult.evidencePath -Context 'semantic v2 evidence'; outputPath = $semanticBridgeResult.evidencePath; cleanedUp = $true }
            $v2FindingProjection = @($semantic.findings | ForEach-Object {
                [pscustomobject][ordered]@{
                    severity = [string]$_.severity
                    fingerprint = [string]$_.fingerprint
                    ruleId = [string]$_.ruleId
                    message = [string]$_.message
                    path = [string]$_.path
                }
            })
            if ([bool](Assert-StandardValidationFindings -Envelope ([pscustomobject][ordered]@{ findings = $v2FindingProjection }) -Context 'semantic v2 evidence')) {
                $requiresHumanReview = $true
            }
            Complete-StandardValidationStage -Stage $stage -Status passed
        }
        elseif (-not $SemanticConsent) {
            Start-StandardValidationStage -Stage $stage
            Complete-StandardValidationStage -Stage $stage -Status blocked -Reason 'Explicit semantic provider, scope, purpose, and consent are required.'
            Write-StandardValidationStageReceipt -RunRoot $runRoot -Stage $stage
            throw 'BLOCKED|Semantic scan was triggered without explicit consent.'
        }
        else {
            Start-StandardValidationStage -Stage $stage
            if ([string]::IsNullOrWhiteSpace($SemanticProvider) -or [string]::IsNullOrWhiteSpace($SemanticPurpose) -or [string]::IsNullOrWhiteSpace($SemanticScope)) {
                Complete-StandardValidationStage -Stage $stage -Status blocked -Reason 'Semantic consent is missing provider, scope, or purpose.'
                Write-StandardValidationStageReceipt -RunRoot $runRoot -Stage $stage
                throw 'BLOCKED|Semantic consent metadata is incomplete.'
            }
            if ([string]::IsNullOrWhiteSpace($SemanticEvidencePath)) {
                Complete-StandardValidationStage -Stage $stage -Status blocked -Reason 'Semantic consent has no candidate-bound evidence file.'
                Write-StandardValidationStageReceipt -RunRoot $runRoot -Stage $stage
                throw 'BLOCKED|Semantic consent requires candidate-bound semantic evidence.'
            }
            $semanticFullPath = Get-StandardValidationFullPath -Path $SemanticEvidencePath -Context 'semantic evidence'
            Assert-StandardValidationOutsideRoot -Path $semanticFullPath -Root $originalCandidateRoot -Context 'semantic evidence'
            Assert-StandardValidationOutsideRoot -Path $semanticFullPath -Root $artifactRootFull -Context 'semantic evidence'
            $semantic = Assert-StandardValidationImportedEvidence `
                -Path $semanticFullPath `
                -ExpectedType 'semantic' `
                -CandidateId $candidateId `
                -TrustAnchorRoot $trustAnchorRootFull `
                -CandidateRoot $originalCandidateRoot `
                -ArtifactsRoot $artifactRootFull `
                -Context 'semantic evidence'
            if ([string]$semantic.provider -cne $SemanticProvider -or [string]$semantic.purpose -cne $SemanticPurpose -or [string]$semantic.scope -cne $SemanticScope) {
                throw 'BLOCKED|Semantic evidence consent metadata does not match the invocation.'
            }
            $stage.semanticEvidence = $semantic
            $stage.events += [pscustomobject][ordered]@{ eventId = [guid]::NewGuid().ToString(); stageId = $stage.id; toolId = 'imported-semantic-evidence'; skillId = $null; candidateId = $candidateId; commandSha256 = Get-StandardValidationFileSha256 -Path $semanticFullPath -Context 'semantic evidence'; exitCode = 0; status = 'passed'; outputSha256 = Get-StandardValidationFileSha256 -Path $semanticFullPath -Context 'semantic evidence'; outputPath = $semanticFullPath; cleanedUp = $true }
            if ([bool](Assert-StandardValidationFindings -Envelope $semantic -Context 'semantic evidence')) { $requiresHumanReview = $true }
            Complete-StandardValidationStage -Stage $stage -Status passed
        }
        Write-StandardValidationStageReceipt -RunRoot $runRoot -Stage $stage

        foreach ($later in @(
            [pscustomobject]@{ id = 'ai-review'; type = 'ai-review'; path = $AiReviewEvidencePath },
            [pscustomobject]@{ id = 'human-approval'; type = 'human-approval'; path = $HumanApprovalEvidencePath },
            [pscustomobject]@{ id = 'publish-or-install'; type = 'publish-install'; path = $PublishInstallEvidencePath },
            [pscustomobject]@{ id = 'post-install-verification'; type = 'post-install'; path = $PostInstallEvidencePath }
        )) {
            $stage = Get-StandardValidationStage -Stages $stages -Id $later.id
            if (-not $CompleteLifecycle) {
                Complete-StandardValidationStage -Stage $stage -Status 'not-applicable' -Reason 'Validation-only run does not perform release lifecycle stages.'
                Write-StandardValidationStageReceipt -RunRoot $runRoot -Stage $stage
                continue
            }
            Start-StandardValidationStage -Stage $stage
            if ([string]::IsNullOrWhiteSpace([string]$later.path)) {
                Complete-StandardValidationStage -Stage $stage -Status blocked -Reason 'Required lifecycle evidence is missing.'
                Write-StandardValidationStageReceipt -RunRoot $runRoot -Stage $stage
                throw "BLOCKED|$($later.id) requires structured candidate-bound evidence."
            }
            $laterEvidencePath = Get-StandardValidationFullPath -Path ([string]$later.path) -Context "$($later.id) evidence"
            Assert-StandardValidationOutsideRoot -Path $laterEvidencePath -Root $originalCandidateRoot -Context "$($later.id) evidence"
            Assert-StandardValidationOutsideRoot -Path $laterEvidencePath -Root $artifactRootFull -Context "$($later.id) evidence"
            $imported = Assert-StandardValidationImportedEvidence `
                -Path $laterEvidencePath `
                -ExpectedType ([string]$later.type) `
                -CandidateId $candidateId `
                -TrustAnchorRoot $trustAnchorRootFull `
                -CandidateRoot $originalCandidateRoot `
                -ArtifactsRoot $artifactRootFull `
                -Context "$($later.id) evidence"
            $stage.events += [pscustomobject][ordered]@{ eventId = [guid]::NewGuid().ToString(); stageId = $stage.id; toolId = "imported-$($later.type)"; skillId = $null; candidateId = $candidateId; commandSha256 = Get-StandardValidationFileSha256 -Path $laterEvidencePath -Context "$($later.id) evidence"; exitCode = 0; status = 'passed'; outputSha256 = Get-StandardValidationFileSha256 -Path $laterEvidencePath -Context "$($later.id) evidence"; outputPath = $laterEvidencePath; cleanedUp = $true }
            if ($later.type -ceq 'ai-review') {
                $stage.aiReviewEvidence = $imported
            }
            if ($later.type -ceq 'ai-review' -and
                [bool](Assert-StandardValidationAiReviewEvidence `
                    -Evidence $imported `
                    -CandidateId $candidateId `
                    -TrustAnchorRoot $trustAnchorRootFull `
                    -Context 'ai-review evidence')) {
                $requiresHumanReview = $true
            }
            Complete-StandardValidationStage -Stage $stage -Status passed
            Write-StandardValidationStageReceipt -RunRoot $runRoot -Stage $stage
        }
        if ($requiresHumanReview -and -not $CompleteLifecycle) {
            throw 'BLOCKED|A medium-severity finding requires human review before release.'
        }
        if ($CompleteLifecycle -and -not $DevelopmentHarness) {
            [void](Assert-StandardValidationReleaseEligibility `
                    -Candidate $candidateEvidence `
                    -Authority $authorityEvidence `
                    -Stages $stages `
                    -DevelopmentHarness $DevelopmentHarness `
                    -LaunchBinding $launchBinding)
            $releaseEligible = $true
        }
        Assert-StandardValidationAuthorityUnchanged -Authority $authorityEvidence
        $state = 'PASS'
        $failureState = $null
        $failureMessage = $null
    }
    catch {
        $rawMessage = [string]$_.Exception.Message
        $separator = $rawMessage.IndexOf('|')
        if ($separator -gt 0) {
            $candidateState = $rawMessage.Substring(0, $separator)
            if ($script:StandardValidationExitCodes.Contains($candidateState)) {
                $failureState = $candidateState
                $failureMessage = $rawMessage.Substring($separator + 1)
            }
            else { $failureState = 'FAILED'; $failureMessage = $rawMessage }
        }
        else { $failureState = 'FAILED'; $failureMessage = $rawMessage }
        $state = $failureState
        $releaseEligible = $false
        $failedStage = @($stages | Where-Object { $_.status -eq 'not-run' -and $null -ne $_.startedAt } | Select-Object -Last 1)
        if ($failedStage.Count -eq 1) {
            $status = if ($failureState -ceq 'BLOCKED') { 'blocked' } elseif ($failureState -ceq 'CANCELLED') { 'cancelled' } else { 'failed' }
            if ($null -ne $script:StandardValidationLastEvent -and
                @($failedStage[0].events | Where-Object { [string]$_.eventId -ceq [string]$script:StandardValidationLastEvent.eventId }).Count -eq 0) {
                $failedStage[0].events += $script:StandardValidationLastEvent
            }
            Complete-StandardValidationStage -Stage $failedStage[0] -Status $status -Reason $failureMessage
        }
        if ($failureState -ceq 'BLOCKED') {
            foreach ($remainingStage in @($stages | Where-Object { $_.status -eq 'not-run' })) {
                Complete-StandardValidationStage -Stage $remainingStage -Status 'not-applicable' -Reason 'A prior required consent, approval, or barrier was blocked.'
            }
        }
        # Review-only supplemental execution is deliberately outside the ten
        # canonical stages. It reuses the resolved adapter commands, process
        # containment, candidate snapshot, receipt, raw event, and cleanup
        # checks. A different Static failure never dispatches candidate tests.
        if ($SourceMergeExceptionReview) {
            $reviewScopeMatches = $DevelopmentHarness -and
                $SourceRepository -ceq 'https://github.com/SyuanTsai/Skill-General.git' -and
                $SourceRevision -ceq '66c466540480306c7f5346338d70d036bddb4930' -and
                $expectedCandidateContentSha256 -cin @(
                    '2bf26172a0b114a50464fea49f1f21a899715d0bc588f3e4e0d68a2e6f8e1b35',
                    'd84e46d1476b8735093d4d8bf5efdeef2066a44ccf743348db4e22adefa5f644') -and
                $failureState -ceq 'FAILED' -and
                $failureMessage -ceq "skillspector-static/staticAnalyzer process status was 'failed'." -and
                $stages[2].status -ceq 'passed' -and $stages[3].status -ceq 'failed' -and
                (Test-StandardValidationPr12IncompleteStaticEvent -Stage $stages[3]) -and
                $stages[4].status -ceq 'not-run' -and
                @($adapterResult.repositoryTests).Count -eq 2 -and
                $adapterResult.repositoryTests[0].id -ceq 'repository-test-general' -and
                $adapterResult.repositoryTests[0].kind -ceq 'general' -and
                $adapterResult.repositoryTests[1].id -ceq 'repository-test-pester' -and
                $adapterResult.repositoryTests[1].kind -ceq 'pester'
            if (-not $reviewScopeMatches) {
                $supplementalReviewFailure = 'exception-review-scope-or-static-failure-invalid'
            }
            else {
                try {
                    foreach ($test in @($adapterResult.repositoryTests)) {
                        $invocation = Invoke-StandardValidationCommandAndRecord `
                            -CommandSpec $test.command -RunRoot $runRoot -ChildWorkingRoot $childWorkingRoot `
                            -StageId 'supplemental-repository-tests' -ToolId $test.id -CandidateId $candidateId `
                            -SnapshotRoot $snapshotRoot -ExpectedSnapshotContentSha256 $expectedCandidateContentSha256 `
                            -SkillsRoot $snapshotSkillsRoot -ActiveSkillsText $activeSkillsText `
                            -OriginalCandidateRoot $originalCandidateRoot -ExpectedCandidateContentSha256 $expectedCandidateContentSha256 `
                            -CandidateArchivePath $candidateArchivePathForChildren -ExpectedCandidateArchiveSha256 $candidateArchiveSha256ForChildren `
                            -CandidateAcquisitionEvidencePath $candidateAcquisitionEvidencePathForChildren `
                            -ExpectedCandidateAcquisitionEvidenceSha256 $candidateAcquisitionEvidenceSha256ForChildren `
                            -AdapterPath $adapterFull -ExpectedAdapterSha256 $expectedAdapterSha256 `
                            -TimeoutSeconds $TimeoutSeconds -CancellationPath $CancellationPath `
                            -OutputReservationStream $outputReservationStream -OutputReservationPath $outputFull `
                            -OutputReservationToken $outputReservationToken
                        $typed = Assert-StandardValidationRepositoryTestEnvelope -Envelope $invocation.envelope -Context "supplemental test '$($test.id)'"
                        $record = [pscustomobject][ordered]@{
                            toolRole = if ($test.kind -ceq 'pester') { 'pester' } else { 'domain' }
                            toolId = [string]$test.id; eventId = [string]$invocation.event.eventId
                            candidateId = [string]$candidateId; outputSha256 = [string]$invocation.event.outputSha256
                            testInventory = @($typed.testInventory); testResult = $typed.testResult
                            domainAdapterResult = $typed.domainAdapterResult
                        }
                        $supplementalReviewEvidence += [pscustomobject][ordered]@{
                            kind = [string]$test.kind; event = $invocation.event; record = $record
                        }
                    }
                    $supplementalReviewObserved = $true
                }
                catch {
                    $supplementalReviewFailure = "exception-supplemental-execution-failed: $($_.Exception.Message)"
                }
            }
        }
    }
    finally {
        try {
            Assert-StandardValidationEvidenceArtifacts
        }
        catch {
            $state = 'FAILED'
            $failureState = 'FAILED'
            $failureMessage = [string]$_.Exception.Message
            $releaseEligible = $false
        }
        $exitCode = [int]$script:StandardValidationExitCodes[$state]
        $finalEvidence = New-StandardValidationCandidateEvidence `
            -RunId $runId `
            -State $state `
            -ExitCode $exitCode `
            -ReleaseEligible $releaseEligible `
            -Candidate $candidateEvidence `
            -Adapter $adapterEvidence `
            -Authority $authorityEvidence `
            -Stages $stages `
            -FailureState $failureState `
            -FailureMessage $failureMessage `
            -ArtifactRoot $artifactRootFull `
            -LockPath $lockPath `
            -DevelopmentHarness $DevelopmentHarness `
            -LaunchBinding $launchBinding
        $sourceConformance = New-StandardValidationSourceConformanceResult `
            -Report $finalEvidence `
            -ExpectedSourceRevision $SourceRevision `
            -RepositoryTestEvidence $repositoryTestEvidence `
            -RepositoryTestDispatches (Get-StandardValidationProperty -Object $adapterResult -Name 'repositoryTests') `
            -Policy (Get-StandardValidationProperty -Object $contractResult -Name 'policy') `
            -HostPlatform (Get-StandardValidationHostPlatform)
        $finalEvidence | Add-Member -NotePropertyName sourceConformance -NotePropertyValue $sourceConformance -Force
        if ($SourceMergeExceptionReview -and $null -ne $candidateEvidence) {
            $policy = $null
            try {
                $reviewEvidenceRoot = Join-Path $script:StandardValidationRepositoryRoot 'docs/standards/evidence/pr12-1adba1e'
                $policy = Get-StandardValidationJson -Path (Join-Path $script:StandardValidationRepositoryRoot 'docs/standards/pr12-source-merge-exception-proposal.json') -Context 'PR12 review policy'
                $scannerReceipt = Get-StandardValidationPr12ReviewScannerReceipt -StaticCommand $adapterResult.commands.staticAnalyzer
                $otherReportPaths = @(
                    'investigate-datadog-logs', 'manage-notion-ai-memory', 'plan-production-change',
                    'review-agent-skills', 'verify-data-access-performance' | ForEach-Object {
                        Join-Path $reviewEvidenceRoot "PR12-1adba1e-archive-official-$_.json"
                    }
                )
                $proposal = New-StandardValidationProposedSourceMergeExceptionDecision `
                    -Report $finalEvidence -Policy $policy -CandidateRoot $originalCandidateRoot `
                    -ExpectedSourceRevision $SourceRevision -PullRequestNumber 12 `
                    -ScannerReportPath (Join-Path $reviewEvidenceRoot 'PR12-1adba1e-archive-official-scan-for-policy.json') `
                    -ExpectedScannerReportSha256 ([string]$policy.scannerReportSha256) `
                    -OtherScannerReportPaths $otherReportPaths -ScannerReceipt $scannerReceipt `
                    -SupplementalEvidence $supplementalReviewEvidence -DevelopmentHarness `
                    -ObservedSupervisorExecution:$supplementalReviewObserved
            }
            catch {
                Write-Warning "PR12 review proposal evaluation failed: $($_.Exception.Message)"
                $proposal = [ordered]@{
                    schemaVersion = 1; contract = 'proposed-source-merge-exception-v1'; status = 'rejected'
                    sourceRepository = [string]$candidateEvidence.sourceRepository
                    sourceRevision = [string]$candidateEvidence.sourceRevision
                    candidateId = [string]$candidateEvidence.candidateId
                    contentSha256 = [string]$candidateEvidence.contentSha256
                    scannerReportSha256 = 'cedae2e75f2b5c68970988d8ba191301f6bbbb39a2c8f4fb49a628e8'
                    otherScannerReportSha256 = @(
                        '70e94442f9a9465da47719458b3e33a091aa6236aed3d02f0b5146b48f0ba8a3',
                        '32aa16a5deff1ec1e023c28bcc1acc92163553044cf29f9b00964c7f8fc9a05e',
                        '194c3f842797ce28b637e69fd1e05dcb3bc9dbdd9b4042fe56153bd954b19df9',
                        'b3b5e8210cbe0f8e09de104b597f6ffeefb403cda396542f4a3b52afd6b58c2f',
                        '3a494d00a496c49d89c9d41e0593a21cbc6128be5da5a2924a61ebf5a095caed'
                    )
                    canonicalState = [string]$finalEvidence.state; canonicalExitCode = [int]$finalEvidence.exitCode
                    sourceConformanceStatus = [string]$sourceConformance.status
                    supplementalStage = 'supplemental-repository-tests'; releaseEligible = $false
                    testFixtureOnly = $false; failureReasons = @('exception-review-decision-error')
                }
            }
            if (-not [string]::IsNullOrWhiteSpace($supplementalReviewFailure)) {
                $proposal.status = 'rejected'
                $proposal.failureReasons = @($proposal.failureReasons) + @($supplementalReviewFailure)
            }
            $finalEvidence | Add-Member -NotePropertyName sourceMergeExceptionProposal -NotePropertyValue $proposal -Force
            if ($ProtectedSourceMergeCheck) {
                try {
                    $technicalEvidence = @{
                        Report = $finalEvidence; Policy = $policy; CandidateRoot = $originalCandidateRoot
                        ExpectedSourceRevision = $SourceRevision; PullRequestNumber = 12
                        ScannerReportPath = (Join-Path $reviewEvidenceRoot 'PR12-1adba1e-archive-official-scan-for-policy.json')
                        ExpectedScannerReportSha256 = [string]$policy.scannerReportSha256
                        OtherScannerReportPaths = $otherReportPaths; ScannerReceipt = $scannerReceipt
                        SupplementalEvidence = $supplementalReviewEvidence
                    }
                    $protectedDecision = New-StandardValidationProtectedSourceMergeDecision `
                        -TechnicalEvidence $technicalEvidence -EventSourceRevision $SourceRevision `
                        -ExpectedCentralRevision $ProtectedCentralRevision `
                        -ExpectedWorkflowRevision $ProtectedWorkflowRevision `
                        -ExpectedArchiveSha256 $ProtectedAuthorityArchiveSha256 `
                        -ObservedSupervisorExecution:$supplementalReviewObserved -ProtectedWorkflowScope
                }
                catch {
                    $protectedDecision = [ordered]@{
                        contract = 'protected-source-merge-decision-v1'; status = 'failed'
                        fixtureRoute = 'rejected'
                        requiredContexts = @('repository-contract', 'skill-validator', 'skill-tools')
                        sourceRevision = $SourceRevision
                        centralRevision = $ProtectedCentralRevision
                        workflowRevision = $ProtectedWorkflowRevision
                        archiveSha256 = $ProtectedAuthorityArchiveSha256
                        releaseEligible = $false
                        failureReasons = @('protected-decision-error')
                    }
                }
                $finalEvidence | Add-Member -NotePropertyName sourceMergeDecision -NotePropertyValue $protectedDecision -Force
            }
        }
        if ($null -ne $outputReservationStream -and -not $finalWritten) {
            try {
                Assert-StandardValidationOutputReservation `
                    -Path $outputFull `
                    -Stream $outputReservationStream `
                    -Token $outputReservationToken `
                    -Context 'Final evidence'
                Write-StandardValidationJsonReserved `
                    -Path $outputFull `
                    -Stream $outputReservationStream `
                    -Token $outputReservationToken `
                    -Value $finalEvidence
                $finalWritten = $true
            }
            catch {
                $state = 'FAILED'
                $failureState = 'FAILED'
                $failureMessage = "Final evidence reservation or write failed: $($_.Exception.Message)"
                $releaseEligible = $false
                $finalEvidence = New-StandardValidationCandidateEvidence `
                    -RunId $runId `
                    -State $state `
                    -ExitCode ([int]$script:StandardValidationExitCodes[$state]) `
                    -ReleaseEligible $false `
                    -Candidate $candidateEvidence `
                    -Adapter $adapterEvidence `
                    -Authority $authorityEvidence `
                    -Stages $stages `
                    -FailureState $failureState `
                    -FailureMessage $failureMessage `
                    -ArtifactRoot $artifactRootFull `
                    -LockPath $lockPath `
                    -DevelopmentHarness $DevelopmentHarness `
                    -LaunchBinding $launchBinding
                $sourceConformance = New-StandardValidationSourceConformanceResult `
                    -Report $finalEvidence `
                    -ExpectedSourceRevision $SourceRevision `
                    -RepositoryTestEvidence $repositoryTestEvidence `
                    -RepositoryTestDispatches (Get-StandardValidationProperty -Object $adapterResult -Name 'repositoryTests')
                $finalEvidence | Add-Member -NotePropertyName sourceConformance -NotePropertyValue $sourceConformance -Force
                try {
                    $outputReservationStream.Dispose()
                    $outputReservationStream = $null
                    if ([System.IO.File]::Exists($outputFull)) {
                        [System.IO.File]::Delete($outputFull)
                    }
                    $replacementReservation = New-StandardValidationOutputReservation -Path $outputFull
                    $outputReservationStream = $replacementReservation.stream
                    $outputReservationToken = [string]$replacementReservation.token
                    Write-StandardValidationJsonReserved `
                        -Path $outputFull `
                        -Stream $outputReservationStream `
                        -Token $outputReservationToken `
                        -Value $finalEvidence
                    $finalWritten = $true
                }
                catch {
                    $finalWritten = $false
                }
            }
        }
        elseif ($null -ne $outputFull -and -not $finalWritten -and -not (Test-Path -LiteralPath $outputFull -PathType Leaf)) {
            # Failures that occur before the reservation can be established may
            # still emit create-only evidence, but never overwrite an existing
            # path owned by a previous execution.
            try {
                [void](Write-StandardValidationJsonCreate -Path $outputFull -Value $finalEvidence)
                $finalWritten = $true
            }
            catch {
                if ($state -eq 'PASS') {
                    $state = 'FAILED'
                    $failureState = 'FAILED'
                    $failureMessage = "Final evidence write failed: $($_.Exception.Message)"
                    $finalEvidence = New-StandardValidationCandidateEvidence `
                        -RunId $runId `
                        -State $state `
                        -ExitCode ([int]$script:StandardValidationExitCodes[$state]) `
                        -ReleaseEligible $false `
                        -Candidate $candidateEvidence `
                        -Adapter $adapterEvidence `
                        -Authority $authorityEvidence `
                        -Stages $stages `
                        -FailureState $failureState `
                        -FailureMessage $failureMessage `
                        -ArtifactRoot $artifactRootFull `
                        -LockPath $lockPath `
                        -DevelopmentHarness $DevelopmentHarness `
                        -LaunchBinding $launchBinding
                    $sourceConformance = New-StandardValidationSourceConformanceResult `
                        -Report $finalEvidence `
                        -ExpectedSourceRevision $SourceRevision `
                        -RepositoryTestEvidence $repositoryTestEvidence `
                        -RepositoryTestDispatches (Get-StandardValidationProperty -Object $adapterResult -Name 'repositoryTests')
                    $finalEvidence | Add-Member -NotePropertyName sourceConformance -NotePropertyValue $sourceConformance -Force
                }
            }
        }
        if ($null -ne $outputReservationStream) {
            $outputReservationStream.Dispose()
            $outputReservationStream = $null
        }
    }
    return $finalEvidence
}

if ($DefineFunctionsOnly) { return }

$result = Invoke-StandardValidationRun `
    -CandidateRoot $CandidateRoot `
    -AdapterPath $AdapterPath `
    -ArtifactsRoot $ArtifactsRoot `
    -OutputPath $OutputPath `
    -SourceRepository $SourceRepository `
    -SourceRevision $SourceRevision `
    -BaseRevision $BaseRevision `
    -EventName $EventName `
    -CandidateArchivePath $CandidateArchivePath `
    -CandidateAcquisitionEvidencePath $CandidateAcquisitionEvidencePath `
    -CandidateArchiveSha256 $CandidateArchiveSha256 `
    -SupervisorLaunchBindingPath $SupervisorLaunchBindingPath `
    -ValidationRunId $RunId `
    -AuthorityRevision $AuthorityRevision `
    -AuthorityArchivePath $AuthorityArchivePath `
    -AuthoritySnapshotEvidencePath $AuthoritySnapshotEvidencePath `
    -TimeoutSeconds $TimeoutSeconds `
    -CancellationPath $CancellationPath `
    -TrustedToolRoot $TrustedToolRoot `
    -AllowDevelopmentContent ([bool]$AllowDevelopmentContent) `
    -SourceValidation ([bool]$SourceValidation) `
    -DevelopmentHarness ([bool]$DevelopmentHarness) `
    -SemanticTriggered ([bool]$SemanticTriggered) `
    -SemanticConsent ([bool]$SemanticConsent) `
    -SemanticProvider $SemanticProvider `
    -SemanticPurpose $SemanticPurpose `
    -SemanticScope $SemanticScope `
    -SemanticEvidencePath $SemanticEvidencePath `
    -SemanticConsentRequestPath $SemanticConsentRequestPath `
    -SemanticConsentDecisionPath $SemanticConsentDecisionPath `
    -SemanticPublicKeyPath $SemanticPublicKeyPath `
    -SemanticPublicKeyId $SemanticPublicKeyId `
    -AiReviewEvidencePath $AiReviewEvidencePath `
    -HumanApprovalEvidencePath $HumanApprovalEvidencePath `
    -PublishInstallEvidencePath $PublishInstallEvidencePath `
    -PostInstallEvidencePath $PostInstallEvidencePath `
    -CompleteLifecycle ([bool]$CompleteLifecycle) `
    -SourceMergeExceptionReview ([bool]$SourceMergeExceptionReview) `
    -ProtectedSourceMergeCheck ([bool]$ProtectedSourceMergeCheck) `
    -ProtectedCentralRevision $ProtectedCentralRevision `
    -ProtectedWorkflowRevision $ProtectedWorkflowRevision `
    -ProtectedAuthorityArchiveSha256 $ProtectedAuthorityArchiveSha256
$result | ConvertTo-Json -Depth 100
exit ([int]$result.exitCode)
