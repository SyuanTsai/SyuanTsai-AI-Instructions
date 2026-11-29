Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$script:CanonicalRepository = 'https://github.com/SyuanTsai/SyuanTsai-AI-Instructions.git'
$script:RuntimeContractModule = Join-Path $PSScriptRoot 'ai-instructions-runtime-contract.psm1'
$script:PlatformRuntimeManifest = Join-Path $PSScriptRoot 'platform-runtime.psd1'
Import-Module $script:RuntimeContractModule
# The updater runs from a private snapshot that the stable launcher verified while
# holding the install lease. Importing that snapshot supplies the lock primitive;
# live bundle/configuration validation and capability probing still occur only
# after this workflow acquires the target install lease.
Import-Module $script:PlatformRuntimeManifest -Force -ErrorAction Stop

function Assert-AiInstructionsUpdaterRuntimeBaseline {
    if ($PSVersionTable.PSEdition -cne 'Core' -or $PSVersionTable.PSVersion.Major -lt 7 -or [Environment]::Version.Major -lt 8) {
        throw (New-AiInstructionsRefusalException -Code runtime-baseline-unavailable -Message 'AI instructions updater mutation requires pwsh 7 on .NET 8 or newer.')
    }
}

function Get-AiInstructionsUpdaterEntryKind {
    param([Parameter(Mandatory = $true)][string] $LiteralPath)
    $parentPath = Split-Path -Parent $LiteralPath
    $leaf = Split-Path -Leaf $LiteralPath
    $item = @(Get-ChildItem -Force -LiteralPath $parentPath | Where-Object { $_.Name -eq $leaf } | Select-Object -First 1)
    if ($item.Count -eq 0) { return $null }
    $item = $item[0]
    if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { return 'reparse' }
    if ($item.PSIsContainer) { return 'directory' }
    return 'file'
}

function Get-AiInstructionsUpdaterJournalEntry {
    param([Parameter(Mandatory = $true)][string] $LiteralPath)
    $kind = Get-AiInstructionsUpdaterEntryKind -LiteralPath $LiteralPath
    $json = if ($kind -ceq 'file') {
        try { Get-Content -Raw -Encoding UTF8 -LiteralPath $LiteralPath }
        catch { $null }
    } else { $null }
    return [pscustomobject]@{ Kind=$kind; Json=$json }
}

function Get-AiInstructionsUpdaterInterruptedInstallResidue {
    param([Parameter(Mandatory = $true)][string] $CodexHome)
    $residue = New-Object System.Collections.Generic.List[string]
    $transactionRoot = Join-Path $CodexHome '.ai-instructions-txn'
    $transactionRootKind = Get-AiInstructionsUpdaterEntryKind -LiteralPath $transactionRoot
    if ($null -ne $transactionRootKind) {
        $rootKind = $transactionRootKind
        if ($rootKind -cne 'directory') { $residue.Add("$transactionRoot [invalid-name; entry=$rootKind]") }
        else {
            foreach ($entry in @(Get-ChildItem -Force -LiteralPath $transactionRoot)) {
                $entryKind = Get-AiInstructionsUpdaterEntryKind -LiteralPath $entry.FullName
                $journal = if ($entryKind -ceq 'directory') { Get-AiInstructionsUpdaterJournalEntry -LiteralPath (Join-Path $entry.FullName 'journal.json') } else { [pscustomobject]@{Kind=$null;Json=$null} }
                $previous = if ($entryKind -ceq 'directory') { Get-AiInstructionsUpdaterJournalEntry -LiteralPath (Join-Path $entry.FullName 'journal.prev') } else { [pscustomobject]@{Kind=$null;Json=$null} }
                $classification = Get-AiInstructionsInstallTransactionClassification -Name $entry.Name -EntryKind $entryKind -JournalEntryKind $journal.Kind -JournalJson $journal.Json -PreviousJournalEntryKind $previous.Kind -PreviousJournalJson $previous.Json
                $disposition = Get-AiInstructionsInstallTransactionDisposition -Classification ([string]$classification.classification) -Component updater
                $residue.Add("$($entry.FullName) [$($classification.classification); action=$($disposition.action)]")
            }
        }
    }
    foreach ($entry in @(Get-ChildItem -Force -LiteralPath $CodexHome | Where-Object { $_.Name -like '.ai-instructions-install-*' -or $_.Name -like '.ai-instructions-backup-*' })) {
        $residue.Add("$($entry.FullName) [legacy]")
    }
    return $residue.ToArray()
}

function Get-AiInstructionsUpdaterInterruptedInstallPresence {
    param([Parameter(Mandatory = $true)][string] $CodexHome)
    $residue = New-Object System.Collections.Generic.List[string]
    $transactionRoot = Join-Path $CodexHome '.ai-instructions-txn'
    $rootKind = Get-AiInstructionsUpdaterEntryKind -LiteralPath $transactionRoot
    if ($null -ne $rootKind) {
        if ($rootKind -cne 'directory') { $residue.Add("$transactionRoot [$rootKind]") }
        else {
            foreach ($entry in @(Get-ChildItem -Force -LiteralPath $transactionRoot)) {
                $residue.Add($entry.FullName)
            }
        }
    }
    foreach ($entry in @(Get-ChildItem -Force -LiteralPath $CodexHome | Where-Object { $_.Name -like '.ai-instructions-install-*' -or $_.Name -like '.ai-instructions-backup-*' })) {
        $residue.Add("$($entry.FullName) [legacy]")
    }
    return $residue.ToArray()
}

function Assert-NoAiInstructionsUpdaterInterruptedInstallPresence {
    param([Parameter(Mandatory = $true)][string] $CodexHome)
    $residue = @(Get-AiInstructionsUpdaterInterruptedInstallPresence -CodexHome $CodexHome)
    if ($residue.Count -eq 0) { return }
    throw (New-AiInstructionsRefusalException -Code interrupted-install -Message ('Interrupted install residue requires the installer to complete recovery with pwsh 7: ' + ($residue -join '; ')))
}

function Assert-NoAiInstructionsUpdaterInterruptedInstallResidue {
    param([Parameter(Mandatory = $true)][string] $CodexHome)
    try { $residue = @(Get-AiInstructionsUpdaterInterruptedInstallResidue -CodexHome $CodexHome) }
    catch {
        $presence = @(Get-AiInstructionsUpdaterInterruptedInstallPresence -CodexHome $CodexHome)
        if ($presence.Count -gt 0) {
            throw (New-AiInstructionsRefusalException -Code interrupted-install -Message ('Interrupted install residue could not be fully classified and requires the installer to complete recovery with pwsh 7: ' + ($presence -join '; ')) -InnerException $_.Exception)
        }
        throw
    }
    if ($residue.Count -eq 0) { return }
    throw (New-AiInstructionsRefusalException -Code interrupted-install -Message ('Interrupted install residue requires the installer to complete recovery with pwsh 7: ' + ($residue -join '; ')))
}

function Assert-AiInstructionsUpdaterPlatformCapabilities {
    param([Parameter(Mandatory = $true)] $Receipt)
    $missing = @(@('lock','directory-lease') | Where-Object {
        $name = $_
        @($Receipt.capabilities | Where-Object { [string]$_.name -ceq $name -and [string]$_.status -ceq 'available' }).Count -ne 1
    })
    if ($missing.Count -gt 0) {
        throw (New-AiInstructionsRefusalException -Code capability-unavailable -Message ('Required updater platform capabilities are unavailable: ' + ($missing -join ', ')))
    }
}

function Assert-AiInstructionsUpdaterRuntimeGate {
    param(
        [Parameter(Mandatory = $true)][object] $Bundle,
        [Parameter(Mandatory = $true)][object] $Configuration,
        [Parameter(Mandatory = $true)][string] $RuntimeRoot
    )
    $bundleVersion = if ($null -ne $Bundle.PSObject.Properties['schemaVersion']) { $Bundle.schemaVersion } else { $null }
    $configurationVersion = if ($null -ne $Configuration.PSObject.Properties['schemaVersion']) { $Configuration.schemaVersion } else { $null }
    $generation = Get-AiInstructionsRuntimeGeneration -BundleSchemaVersion $bundleVersion -ConfigurationSchemaVersion $configurationVersion -BundleExists:$true -ConfigurationExists:$true
    try {
        if ($generation -ceq 'v3v5') {
            Assert-AiInstructionsRuntimeBundleV3 -Bundle $Bundle -Configuration $Configuration -RuntimeRoot $RuntimeRoot | Out-Null
        }
        else { Assert-AiInstructionsRuntimeBundleV2 -Bundle $Bundle -Configuration $Configuration -RuntimeRoot $RuntimeRoot | Out-Null }
    }
    catch {
        if ($null -ne (Get-AiInstructionsRefusalCode $_)) { throw }
        throw (New-AiInstructionsRefusalException -Code closure-invalid -Message "Installed updater runtime closure is invalid: $($_.Exception.Message)" -InnerException $_.Exception)
    }
    if ($null -eq (Get-Command Assert-PlatformRuntimeInventory -ErrorAction SilentlyContinue) -or
        $null -eq (Get-Command Get-PlatformCapabilities -ErrorAction SilentlyContinue)) {
        throw (New-AiInstructionsRefusalException -Code closure-invalid -Message 'Verified updater platform runtime commands are unavailable from the launcher-verified snapshot.')
    }
    try { Assert-PlatformRuntimeInventory -Root $PSScriptRoot -ManifestPath $script:PlatformRuntimeManifest | Out-Null }
    catch { throw (New-AiInstructionsRefusalException -Code closure-invalid -Message "Updater platform runtime inventory verification failed: $($_.Exception.Message)" -InnerException $_.Exception) }
    try {
        $receipt = if ($generation -ceq 'v3v5') {
            Get-PlatformCapabilities -Required ([string[]]@($Bundle.requiredCapabilities))
        }
        else { Get-PlatformCapabilities -Required @() }
    }
    catch { throw (New-AiInstructionsRefusalException -Code capability-unavailable -Message "Updater platform capabilities are unavailable: $($_.Exception.Message)" -InnerException $_.Exception) }
    Assert-AiInstructionsUpdaterPlatformCapabilities -Receipt $receipt
    if ($generation -ceq 'v3v5') {
        Assert-AiInstructionsRuntimeGate -Bundle $Bundle -Configuration $Configuration -RuntimeRoot $RuntimeRoot -CapabilityReceipt $receipt | Out-Null
    }
    return [pscustomobject][ordered]@{ Generation=$generation; CapabilityReceipt=$receipt }
}

function Test-AiInstructionsTransientHttpStatusCode {
    param([Parameter(Mandatory = $true)][int] $StatusCode)
    return $StatusCode -in @(408,429,500,502,503,504)
}

function Get-AiInstructionsHttpHeaderValue {
    param([AllowNull()][object] $Response,[Parameter(Mandatory = $true)][string] $Name)

    if ($null -eq $Response -or $null -eq $Response.PSObject.Properties['Headers']) { return $null }
    try {
        $headers = $Response.Headers
        if ($null -ne $headers.PSObject.Methods['GetValues']) {
            return (@($headers.GetValues($Name)) -join ',')
        }
        return [string]$headers[$Name]
    }
    catch { return $null }
}

function Test-AiInstructionsTransientNetworkError {
    param([Parameter(Mandatory = $true)][System.Exception] $Exception)

    $current = $Exception
    while ($null -ne $current) {
        if ($current -is [System.Net.Sockets.SocketException]) { return $true }
        if ($current -is [System.Net.WebException]) {
            if ($null -ne $current.Response -and $null -ne $current.Response.PSObject.Properties['StatusCode']) {
                $statusCode = [int]$current.Response.StatusCode
                if (Test-AiInstructionsTransientHttpStatusCode -StatusCode $statusCode) { return $true }
                if ($statusCode -eq 403) {
                    $rateLimitRemaining = Get-AiInstructionsHttpHeaderValue -Response $current.Response -Name 'X-RateLimit-Remaining'
                    $retryAfter = Get-AiInstructionsHttpHeaderValue -Response $current.Response -Name 'Retry-After'
                    if ([string]$current.Message -match '(?i)rate[\s-]*limit|too many requests' -or
                        $rateLimitRemaining -ceq '0' -or -not [string]::IsNullOrWhiteSpace($retryAfter)) {
                        return $true
                    }
                }
                return $false
            }
            if ($current.Status -in @(
                [System.Net.WebExceptionStatus]::ConnectFailure,
                [System.Net.WebExceptionStatus]::ConnectionClosed,
                [System.Net.WebExceptionStatus]::KeepAliveFailure,
                [System.Net.WebExceptionStatus]::NameResolutionFailure,
                [System.Net.WebExceptionStatus]::PipelineFailure,
                [System.Net.WebExceptionStatus]::ProxyNameResolutionFailure,
                [System.Net.WebExceptionStatus]::ReceiveFailure,
                [System.Net.WebExceptionStatus]::RequestCanceled,
                [System.Net.WebExceptionStatus]::SendFailure,
                [System.Net.WebExceptionStatus]::Timeout
            )) { return $true }
        }
        if ($current.GetType().FullName -in @('System.Net.Http.HttpRequestException','Microsoft.PowerShell.Commands.HttpResponseException')) {
            $response = if ($null -ne $current.PSObject.Properties['Response']) { $current.Response } else { $null }
            $statusCodeProperty = $current.PSObject.Properties['StatusCode']
            if (($null -eq $statusCodeProperty -or $null -eq $statusCodeProperty.Value) -and
                $null -ne $response -and $null -ne $response.PSObject.Properties['StatusCode']) {
                $statusCodeProperty = $response.PSObject.Properties['StatusCode']
            }
            if ($null -ne $statusCodeProperty -and $null -ne $statusCodeProperty.Value) {
                $statusCode = [int]$statusCodeProperty.Value
                if (Test-AiInstructionsTransientHttpStatusCode -StatusCode $statusCode) { return $true }
                if ($statusCode -eq 403) {
                    $rateLimitRemaining = Get-AiInstructionsHttpHeaderValue -Response $response -Name 'X-RateLimit-Remaining'
                    $retryAfter = Get-AiInstructionsHttpHeaderValue -Response $response -Name 'Retry-After'
                    return [string]$current.Message -match '(?i)rate[\s-]*limit|too many requests' -or
                        $rateLimitRemaining -ceq '0' -or -not [string]::IsNullOrWhiteSpace($retryAfter)
                }
                return $false
            }
            if ($current.GetType().FullName -eq 'System.Net.Http.HttpRequestException') { return $true }
        }
        if ([string]$current.Message -match '(?i)network|offline|socket|name resolution|connect(?:ion)?|timed?\s*out|temporarily unavailable|rate[\s-]*limit|too many requests') { return $true }
        $current = $current.InnerException
    }
    return $false
}

function Test-AiInstructionsCandidateAccessPolicyError {
    param([Parameter(Mandatory = $true)][System.Exception] $Exception)

    # Only typed HTTP responses from read-only candidate resolution qualify.
    # Message text (including integrity/compatibility refusals) is not HTTP evidence.
    $current = $Exception
    while ($null -ne $current) {
        if ($current.GetType().FullName -in @('System.Net.Http.HttpRequestException','Microsoft.PowerShell.Commands.HttpResponseException')) {
            $status = $current.PSObject.Properties['StatusCode']
            if (($null -eq $status -or $null -eq $status.Value) -and $null -ne $current.PSObject.Properties['Response'] -and $null -ne $current.Response) {
                $status = $current.Response.PSObject.Properties['StatusCode']
            }
            if ($null -ne $status -and $null -ne $status.Value -and
                ($status.Value -is [System.Net.HttpStatusCode] -or $status.Value -is [int]) -and
                [int]$status.Value -in @(401,403,407)) { return $true }
        }
        $current = $current.InnerException
    }
    return $false
}

function Get-AiInstructionsUpdateDisposition {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('current','available','installed','offline','stale','rate-limit','drift','failed','concurrent')]
        [string] $Outcome,
        [Parameter(Mandatory = $true)][string] $Message
    )

    $classification = switch ($Outcome) {
        'current' { 'current' }
        'available' { 'notification' }
        'installed' { 'installation' }
        'offline' { 'transient-network' }
        'rate-limit' { 'throttled' }
        'stale' { 'integrity' }
        'drift' { 'integrity' }
        'concurrent' { 'concurrency' }
        default {
            if ($Message -match '(?i)access(?: to the path.*?)? is denied|permission denied|unauthorizedaccess|operation not permitted') { 'sandbox' }
            elseif ($Message -match '(?i)incompatible|capability evidence') { 'compatibility' }
            elseif ($Message -match '(?i)hash|sha-?256|inventory|bundle|archive|tamper|drift|mismatch|immutable pin') { 'integrity' }
            elseif ($Message -match '(?i)configuration|schemaVersion|unknown (?:profile|Skill)|update policy|unsupported property') { 'configuration' }
            else { 'operational' }
        }
    }
    $installationState = switch ($Outcome) {
        'installed' { 'installed' }
        'current' { 'current' }
        default { 'not-installed' }
    }
    return [pscustomobject][ordered]@{
        classification = $classification
        installationState = $installationState
        retryable = [bool]($classification -ceq 'sandbox')
    }
}

function Get-AiInstructionsRepositoryCoordinates {
    param([Parameter(Mandatory = $true)][string] $Repository)

    Assert-AiInstructionsCanonicalRepository -Repository $Repository
    $uri = [System.Uri]$Repository
    $parts = @($uri.AbsolutePath.Trim('/').Split('/'))
    if ($parts.Count -ne 2) { throw "Canonical AI-Instructions repository does not identify owner/repository: $Repository" }
    $repositoryName = $parts[1]
    if ($repositoryName.EndsWith('.git', [System.StringComparison]::OrdinalIgnoreCase)) {
        $repositoryName = $repositoryName.Substring(0, $repositoryName.Length - 4)
    }
    return [pscustomobject]@{ Owner=$parts[0]; Repository=$repositoryName }
}

function Get-AiInstructionsRemoteCandidate {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][object] $Request)

    $coordinates = Get-AiInstructionsRepositoryCoordinates -Repository ([string]$Request.Repository)
    $owner = [System.Uri]::EscapeDataString([string]$coordinates.Owner)
    $repository = [System.Uri]::EscapeDataString([string]$coordinates.Repository)
    $headers = @{ 'User-Agent'='Codex-AI-Instructions-Updater'; 'Accept'='application/vnd.github+json' }
    $ref = [string]$Request.Ref
    if ([string]$Request.Channel -ceq 'github-release') {
        $releaseUri = "https://api.github.com/repos/$owner/$repository/releases/latest"
        $release = Invoke-RestMethod -UseBasicParsing -Uri $releaseUri -Headers $headers -Method Get
        if ($null -eq $release -or $release.tag_name -isnot [string] -or [string]::IsNullOrWhiteSpace([string]$release.tag_name)) {
            throw 'The canonical GitHub latest release does not expose a tag_name.'
        }
        $ref = [string]$release.tag_name
    }
    $escapedRef = [System.Uri]::EscapeDataString($ref)
    $commitUri = "https://api.github.com/repos/$owner/$repository/commits/$escapedRef"
    $commit = Invoke-RestMethod -UseBasicParsing -Uri $commitUri -Headers $headers -Method Get
    if ($null -eq $commit -or $commit.sha -isnot [string]) {
        throw 'The canonical GitHub candidate did not expose a scalar commit SHA.'
    }
    $sha = [string]$commit.sha
    if ($sha -cnotmatch '^[0-9a-f]{40}$') { throw 'The canonical GitHub candidate did not resolve to a full lowercase commit SHA.' }
    $currentCommit = [string]$Request.CurrentCommit
    if ($currentCommit -cnotmatch '^[0-9a-f]{40}$') { throw 'The installed runtime does not expose a valid immutable commit for lineage validation.' }
    $relation = 'identical'
    if ($sha -cne $currentCommit) {
        $escapedCurrent = [System.Uri]::EscapeDataString($currentCommit)
        $escapedCandidate = [System.Uri]::EscapeDataString($sha)
        $compareUri = "https://api.github.com/repos/$owner/$repository/compare/$escapedCurrent...$escapedCandidate"
        $comparison = Invoke-RestMethod -UseBasicParsing -Uri $compareUri -Headers $headers -Method Get
        if ($null -eq $comparison -or $comparison.status -isnot [string]) {
            throw 'The canonical GitHub comparison did not expose a scalar commit relation.'
        }
        $relation = [string]$comparison.status
        if ($relation -cnotin @('ahead','behind','diverged')) {
            throw "The canonical GitHub candidate returned an unsupported commit relation '$relation'."
        }
    }
    return [pscustomobject][ordered]@{ Commit=$sha; Relation=$relation }
}

function ConvertTo-AiInstructionsResolvedCandidate {
    param(
        [Parameter(Mandatory = $true)][AllowNull()][object] $Value,
        [Parameter(Mandatory = $true)][string] $CurrentCommit
    )

    if ($Value -is [string]) {
        $commit = [string]$Value
        $relation = if ($commit -ceq $CurrentCommit) { 'identical' } else { 'ahead' }
    }
    else {
        if ($null -eq $Value -or $null -eq $Value.PSObject.Properties['Commit'] -or $null -eq $Value.PSObject.Properties['Relation']) {
            throw 'AI instructions candidate resolver returned an invalid result.'
        }
        if ($Value.Commit -isnot [string] -or $Value.Relation -isnot [string]) {
            throw 'AI instructions candidate resolver must return scalar string Commit and Relation values.'
        }
        $commit = [string]$Value.Commit
        $relation = [string]$Value.Relation
    }
    if ($commit -cnotmatch '^[0-9a-f]{40}$') { throw 'AI instructions update candidate must be a full lowercase 40-character commit SHA.' }
    if ($relation -cnotin @('identical','ahead','behind','diverged')) { throw "Unsupported AI instructions candidate relation '$relation'." }
    if (($commit -ceq $CurrentCommit) -ne ($relation -ceq 'identical')) {
        throw 'AI instructions candidate commit and lineage relation are inconsistent.'
    }
    return [pscustomobject][ordered]@{ Commit=$commit; Relation=$relation }
}

function Test-AiInstructionsPowerShellFiles {
    param([Parameter(Mandatory = $true)][string] $SourceRoot)

    foreach ($scriptPath in @(Get-ChildItem -LiteralPath $SourceRoot -Recurse -File | Where-Object { $_.Extension -in @('.ps1','.psm1') })) {
        $tokens = $null
        $errors = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($scriptPath.FullName, [ref]$tokens, [ref]$errors)
        if (@($errors).Count -gt 0) {
            throw "Candidate contains a PowerShell parse error in '$($scriptPath.FullName)': $(@($errors)[0].Message)"
        }
    }
}

function Get-AiInstructionsCandidatePackage {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][object] $Request)

    Assert-AiInstructionsUpdaterRuntimeBaseline
    $coordinates = Get-AiInstructionsRepositoryCoordinates -Repository ([string]$Request.Repository)
    $owner = [System.Uri]::EscapeDataString([string]$coordinates.Owner)
    $repository = [System.Uri]::EscapeDataString([string]$coordinates.Repository)
    $commit = [string]$Request.CandidateCommit
    if ($commit -cnotmatch '^[0-9a-f]{40}$') { throw 'Candidate package commit must be a full lowercase commit SHA.' }
    $workingRoot = Join-Path ([System.IO.Path]::GetFullPath($Request.CodexHome)) ('.ai-instructions-update-' + [Guid]::NewGuid().ToString('N'))
    $archivePath = Join-Path $workingRoot 'candidate.zip'
    $extractRoot = Join-Path $workingRoot 'source'
    New-Item -ItemType Directory -Force -Path $workingRoot,$extractRoot | Out-Null
    try {
        $archiveUri = "https://codeload.github.com/$owner/$repository/zip/$commit"
        [System.Net.ServicePointManager]::SecurityProtocol =
            [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -UseBasicParsing -Uri $archiveUri -Headers @{ 'User-Agent'='Codex-AI-Instructions-Updater' } -OutFile $archivePath
        Import-Module (Join-Path $PSScriptRoot 'safe-zip.psm1') -Force
        $archiveStream = [System.IO.File]::Open(
            $archivePath,
            [System.IO.FileMode]::Open,
            [System.IO.FileAccess]::Read,
            [System.IO.FileShare]::None
        )
        try {
            $sha = [System.Security.Cryptography.SHA256]::Create()
            try { $archiveSha256 = ([System.BitConverter]::ToString($sha.ComputeHash($archiveStream))).Replace('-','').ToLowerInvariant() }
            finally { $sha.Dispose() }
            $archiveStream.Position = 0
            $sourceRoot = Expand-SafeZipRepository -ArchiveStream $archiveStream -DestinationRoot $extractRoot
        }
        finally { $archiveStream.Dispose() }
        foreach ($relativePath in @(
            'scripts\install-ai-instructions-bootstrap.ps1',
            'scripts\ai-instructions-install-transaction.psm1',
            'scripts\installer-safe-mutation.psm1',
            'scripts\platform-runtime.psd1',
            'scripts\platform-runtime.psm1',
            'scripts\platform\PlatformNative.cs',
            'scripts\platform\UnixNative.cs',
            'scripts\platform\WindowsNative.cs',
            'scripts\platform\WindowsInstallerMutation.cs',
            'scripts\platform\OwnedProcess.cs',
            'scripts\platform\UnixProcess.cs',
            'scripts\platform\WindowsProcess.cs',
            'scripts\platform\Unix.psm1',
            'scripts\platform\RuntimePreparation.psm1',
            'scripts\platform\Windows.psm1',
            'scripts\platform\Linux.psm1',
            'scripts\platform\MacOS.psm1',
            'scripts\Resolve-StandardValidationTool.ps1',
            'scripts\bootstrap-ai-instructions-installed.ps1',
            'scripts\ai-instructions-runtime-contract.psm1',
            'scripts\skills-catalog-contract.psm1',
            'scripts\WindowsDacl.psm1',
            'scripts\ai-instructions-updater.psm1',
            'scripts\update-ai-instructions.ps1',
            'scripts\agent-environment-reconciler.psm1',
            'scripts\update-agent-environment.ps1',
            'catalog\skills-catalog.json',
            'catalog\skills-catalog-lock.json'
        )) {
            $candidatePath = Join-Path $sourceRoot $relativePath.Replace('\',[IO.Path]::DirectorySeparatorChar)
            if (-not (Test-Path -LiteralPath $candidatePath -PathType Leaf)) {
                throw "Candidate runtime source is incomplete: $relativePath"
            }
        }
        Test-AiInstructionsPowerShellFiles -SourceRoot $sourceRoot
        Import-Module (Join-Path (Join-Path $sourceRoot 'scripts') 'skills-catalog-contract.psm1') -Force
        Test-SkillsCatalogLockDocument `
            -LockPath (Join-Path (Join-Path $sourceRoot 'catalog') 'skills-catalog-lock.json') `
            -CatalogPath (Join-Path (Join-Path $sourceRoot 'catalog') 'skills-catalog.json') | Out-Null
        return [pscustomobject][ordered]@{
            SourceRoot = $sourceRoot
            ArchivePath = $archivePath
            ArchiveSha256 = $archiveSha256
            CleanupRoot = $workingRoot
        }
    }
    catch {
        if (Test-Path -LiteralPath $workingRoot) {
            $safeWorkingRoot = Assert-AiInstructionsSafeChildDirectory -Parent ([string]$Request.CodexHome) -Path $workingRoot -LeafPrefix '.ai-instructions-update-'
            Remove-Item -LiteralPath $safeWorkingRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
        throw
    }
}

function Resolve-AiInstructionsCandidatePowerShellPath {
    [CmdletBinding()]
    param(
        [Alias('PSHome')][Parameter(Mandatory = $true)][string] $PowerShellHome,
        [Alias('IsWindows')][Parameter(Mandatory = $true)][bool] $UseWindowsExecutable
    )

    if ([string]::IsNullOrWhiteSpace($PowerShellHome)) { throw 'Candidate installer PSHOME cannot be empty.' }
    $resolvedPSHome = [IO.Path]::GetFullPath($PowerShellHome)
    $executableName = if ($UseWindowsExecutable) { 'pwsh.exe' } else { 'pwsh' }
    $powerShellPath = [IO.Path]::GetFullPath((Join-Path $resolvedPSHome $executableName))
    $rootWithSeparator = $resolvedPSHome.TrimEnd([char[]]@([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)) + [IO.Path]::DirectorySeparatorChar
    if (-not $powerShellPath.StartsWith($rootWithSeparator, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Candidate installer PowerShell executable must be located under PSHOME.'
    }
    if (-not [IO.File]::Exists($powerShellPath)) {
        throw "Candidate installer PowerShell executable was not found: $powerShellPath"
    }
    $fileInfo = [IO.FileInfo]::new($powerShellPath)
    if (($fileInfo.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw "Candidate installer PowerShell executable must be a regular file: $powerShellPath"
    }
    return $powerShellPath
}

function Install-AiInstructionsCandidatePackage {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][object] $Request)

    Assert-AiInstructionsUpdaterRuntimeBaseline
    $installerPath = Join-Path (Join-Path ([string]$Request.Package.SourceRoot) 'scripts') 'install-ai-instructions-bootstrap.ps1'
    $powerShellPath = Resolve-AiInstructionsCandidatePowerShellPath -PowerShellHome $PSHOME -UseWindowsExecutable ([bool]$IsWindows)
    $arguments = @(
        '-NoProfile','-NonInteractive','-File',$installerPath,
        '-RepositoryRoot',([string]$Request.Package.SourceRoot),
        '-CodexHome',([string]$Request.CodexHome),
        '-SourceRepository',([string]$Request.Repository),
        '-SourceCommit',([string]$Request.CandidateCommit),
        '-Acquisition','github-codeload',
        '-ArchiveSha256',([string]$Request.Package.ArchiveSha256),
        '-SourceArchivePath',([string]$Request.Package.ArchivePath),
        '-ExpectedCurrentCommit',([string]$Request.CurrentCommit),
        '-ExpectedUpdateMode',([string]$Request.Mode),
        '-ExpectedUpdateChannel',([string]$Request.Channel),
        '-ExpectedUpdateRef',([string]$Request.Ref),
        '-ExpectedCurrentGeneration',([string]$Request.ExpectedCurrentGeneration),
        '-WriterSchema','Auto'
    )
    $startInfo = [Diagnostics.ProcessStartInfo]::new()
    $startInfo.FileName = $powerShellPath
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.Environment.Remove('PSModulePath') | Out-Null
    foreach ($argument in $arguments) { $startInfo.ArgumentList.Add([string]$argument) }

    $process = [Diagnostics.Process]::new()
    $process.StartInfo = $startInfo
    try {
        if (-not $process.Start()) { throw 'Candidate installer pwsh subprocess could not be started.' }
        $standardOutputTask = $process.StandardOutput.ReadToEndAsync()
        $standardErrorTask = $process.StandardError.ReadToEndAsync()
        $process.WaitForExit()
        $standardOutput = $standardOutputTask.GetAwaiter().GetResult()
        $standardError = $standardErrorTask.GetAwaiter().GetResult()
        $exitCode = $process.ExitCode
    }
    finally { $process.Dispose() }

    if (-not [string]::IsNullOrEmpty($standardOutput)) { Write-Output $standardOutput }
    if (-not [string]::IsNullOrEmpty($standardError)) { Write-Error -Message $standardError -ErrorAction Continue }
    if ($exitCode -ne 0) {
        $refusalMatches = [regex]::Matches($standardError,'\[ai-instructions-refusal-code=[A-Za-z0-9-]+\]')
        $refusalSuffix = if ($refusalMatches.Count -gt 0) { ' ' + $refusalMatches[$refusalMatches.Count - 1].Value } else { '' }
        throw "Candidate installer pwsh subprocess exited with exit code $exitCode.$refusalSuffix"
    }
}

function New-AiInstructionsUpdateResult {
    param(
        [Parameter(Mandatory = $true)][datetime] $CheckedAtUtc,
        [Parameter(Mandatory = $true)][object] $Configuration,
        [Parameter(Mandatory = $true)][string] $CurrentCommit,
        [AllowNull()][string] $CandidateCommit,
        [Parameter(Mandatory = $true)][string] $Outcome,
        [AllowNull()][string] $ArchiveSha256,
        [Parameter(Mandatory = $true)][string] $Message
    )

    return [pscustomobject][ordered]@{
        schemaVersion = 1
        checkedAtUtc = $CheckedAtUtc.ToUniversalTime().ToString('o')
        mode = [string]$Configuration.updates.mode
        channel = [string]$Configuration.updates.channel
        ref = [string]$Configuration.updates.ref
        currentCommit = $CurrentCommit
        candidateCommit = if ([string]::IsNullOrWhiteSpace($CandidateCommit)) { $null } else { $CandidateCommit }
        outcome = $Outcome
        archiveSha256 = if ([string]::IsNullOrWhiteSpace($ArchiveSha256)) { $null } else { $ArchiveSha256 }
        message = $Message
    }
}

function Write-AiInstructionsUpdateReceipt {
    param([Parameter(Mandatory = $true)][string] $Path,[Parameter(Mandatory = $true)][object] $Result)
    Assert-AiInstructionsUpdaterRuntimeBaseline
    Assert-NoAiInstructionsUpdaterInterruptedInstallPresence -CodexHome (Split-Path -Parent $Path)
    Assert-AiInstructionsUpdateReceiptV1 -Receipt $Result | Out-Null
    Assert-AiInstructionsMutationPath -Path $Path -ExpectedType File -Context 'AI instructions update receipt' | Out-Null
    Write-AiInstructionsJsonFile -Path $Path -Document $Result
}

function Invoke-AiInstructionsUpdateWorkflow {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string] $CodexHome,
        [switch] $ForceCheck,
        [switch] $InstallApproved,
        [AllowNull()][datetime] $NowUtc,
        [scriptblock] $ResolveCandidate,
        [scriptblock] $AcquireCandidate,
        [scriptblock] $InstallCandidate
    )

    Assert-AiInstructionsUpdaterRuntimeBaseline
    $codexHomePath = Get-AiInstructionsFullDirectoryPath -Path $CodexHome -RejectFileSystemRoot -Context 'Codex Home'
    $runtimeRoot = Join-Path (Join-Path $codexHomePath 'hooks') 'ai-instructions-runtime'
    $configurationPath = Join-Path $codexHomePath 'ai-instructions-sync.json'
    $bundlePath = Join-Path $runtimeRoot 'runtime-bundle.json'
    $receiptPath = Join-Path $codexHomePath 'ai-instructions-update-receipt.json'
    $lockPath = Join-Path $codexHomePath 'ai-instructions-update.lock'
    $hookRoot = Join-Path $codexHomePath 'hooks'
    if ($null -eq $NowUtc -or $NowUtc -eq [datetime]::MinValue) { $NowUtc = (Get-Date).ToUniversalTime() }
    else { $NowUtc = $NowUtc.ToUniversalTime() }
    if ($null -eq $ResolveCandidate) { $ResolveCandidate = { param($request) Get-AiInstructionsRemoteCandidate -Request $request } }
    if ($null -eq $AcquireCandidate) { $AcquireCandidate = { param($request) Get-AiInstructionsCandidatePackage -Request $request } }
    if ($null -eq $InstallCandidate) { $InstallCandidate = { param($request) Install-AiInstructionsCandidatePackage -Request $request } }

    $rootLease = Open-PlatformDirectory -Root $codexHomePath -RootOnly
    $lockStream = $null
    $installStateLockStream = $null
    try {
        try {
            $installStateLockStream = Enter-PlatformLock -ParentLease $rootLease -Leaf 'ai-instructions-install.lock' -Mode Exclusive -Timeout ([TimeSpan]::Zero)
        }
        catch {
            $cause = $_.Exception
            while ($null -ne $cause.InnerException) { $cause = $cause.InnerException }
            if ($cause -isnot [System.TimeoutException]) { throw }
            return [pscustomobject][ordered]@{ outcome='concurrent'; message='Another AI instructions installer is already running.' }
        }
        Assert-AiInstructionsMutationPath -Path $codexHomePath -ExpectedType Directory -Context 'Codex Home' | Out-Null
        Assert-AiInstructionsMutationPath -Path $hookRoot -ExpectedType Directory -Context 'Codex Home hooks directory' | Out-Null
        Assert-AiInstructionsMutationPath -Path $runtimeRoot -ExpectedType Directory -Context 'Installed AI instructions runtime directory' | Out-Null
        foreach ($stableFilePath in @($configurationPath,$bundlePath,$receiptPath,$lockPath,(Join-Path $codexHomePath 'ai-instructions-install.lock'))) {
            Assert-AiInstructionsMutationPath -Path $stableFilePath -ExpectedType File -Context 'AI instructions stable file' | Out-Null
        }
        Assert-NoAiInstructionsUpdaterInterruptedInstallResidue -CodexHome $codexHomePath
        try {
            $configuration = Get-Content -Raw -Encoding UTF8 -LiteralPath $configurationPath | ConvertFrom-Json
            $bundle = Get-Content -Raw -Encoding UTF8 -LiteralPath $bundlePath | ConvertFrom-Json
        }
        catch { throw "Installed AI instruction update state is invalid: $($_.Exception.Message)" }
        $lockedGate = Assert-AiInstructionsUpdaterRuntimeGate -Bundle $bundle -Configuration $configuration -RuntimeRoot $runtimeRoot
        try {
            $lockStream = Enter-PlatformLock -ParentLease $rootLease -Leaf 'ai-instructions-update.lock' -Mode Exclusive -Timeout ([TimeSpan]::Zero)
        }
        catch {
            $cause = $_.Exception
            while ($null -ne $cause.InnerException) { $cause = $cause.InnerException }
            if ($cause -isnot [System.TimeoutException]) { throw }
            return [pscustomobject][ordered]@{ outcome='concurrent'; message='Another AI instructions updater is already running.' }
        }

        if (Test-Path -LiteralPath $receiptPath -PathType Leaf) {
            try {
                $previousReceipt = Get-Content -Raw -Encoding UTF8 -LiteralPath $receiptPath | ConvertFrom-Json
                Assert-AiInstructionsUpdateReceiptV1 -Receipt $previousReceipt | Out-Null
                $checkedAt = ConvertTo-AiInstructionsUtcDateTime `
                    -Value $previousReceipt.checkedAtUtc `
                    -Context 'AI instructions update receipt checkedAtUtc'
                if ($checkedAt -gt $NowUtc.AddMinutes(5)) { throw 'AI instructions update receipt checkedAtUtc is implausibly in the future.' }
                if ([string]$previousReceipt.mode -cne [string]$configuration.updates.mode -or
                    [string]$previousReceipt.channel -cne [string]$configuration.updates.channel -or
                    [string]$previousReceipt.ref -cne [string]$configuration.updates.ref) {
                    throw 'AI instructions update receipt policy does not match the active configuration.'
                }
                $receiptMatchesActiveRuntime = [string]$previousReceipt.currentCommit -ceq [string]$bundle.commit
                if ([string]$previousReceipt.outcome -ceq 'installed' -and
                    [string]$previousReceipt.candidateCommit -ceq [string]$bundle.commit) {
                    $receiptMatchesActiveRuntime = $true
                }
                if (-not $receiptMatchesActiveRuntime) { throw 'AI instructions update receipt does not describe the active runtime.' }
                if (-not $ForceCheck) {
                    $minimumInterval = [timespan]::FromMinutes([int]$configuration.updates.minimumCheckIntervalMinutes)
                    if ($NowUtc -lt $checkedAt.Add($minimumInterval)) {
                        return [pscustomobject][ordered]@{ outcome='rate-limit'; message='The minimum update check interval has not elapsed.' }
                    }
                }
            }
            catch {
                $receiptError = $_
                $quarantinePath = Join-Path $codexHomePath ('ai-instructions-update-receipt.invalid-' + $NowUtc.ToString('yyyyMMddHHmmssfffffff') + '-' + [Guid]::NewGuid().ToString('N') + '.json')
                try { Move-Item -LiteralPath $receiptPath -Destination $quarantinePath }
                catch { Write-Warning "Malformed update receipt could not be quarantined and will be replaced after this check: $receiptPath" }
                Write-Warning "Malformed update receipt was ignored so the verified installed runtime can self-heal: $($receiptError.Exception.Message)"
            }
        }

        $request = [pscustomobject][ordered]@{
            CodexHome = $codexHomePath
            Repository = [string]$bundle.repository
            CurrentCommit = [string]$bundle.commit
            Mode = [string]$configuration.updates.mode
            Channel = [string]$configuration.updates.channel
            Ref = [string]$configuration.updates.ref
        }
        try {
            $resolvedCandidate = ConvertTo-AiInstructionsResolvedCandidate -Value (& $ResolveCandidate $request) -CurrentCommit ([string]$bundle.commit)
        }
        catch {
            # Keep the existing transient/rate-limit decision first. Access policy
            # is offline only here; acquire, re-resolution and install still fail.
            $resolveOutcome = if ((Test-AiInstructionsTransientNetworkError -Exception $_.Exception) -or
                (Test-AiInstructionsCandidateAccessPolicyError -Exception $_.Exception)) { 'offline' } else { 'failed' }
            $result = New-AiInstructionsUpdateResult -CheckedAtUtc $NowUtc -Configuration $configuration -CurrentCommit ([string]$bundle.commit) -CandidateCommit $null -Outcome $resolveOutcome -ArchiveSha256 $null -Message $_.Exception.Message
            Write-AiInstructionsUpdateReceipt -Path $receiptPath -Result $result
            return $result
        }
        $candidateCommit = [string]$resolvedCandidate.Commit
        if ($candidateCommit -ceq [string]$bundle.commit) {
            $result = New-AiInstructionsUpdateResult -CheckedAtUtc $NowUtc -Configuration $configuration -CurrentCommit ([string]$bundle.commit) -CandidateCommit $null -Outcome 'current' -ArchiveSha256 $null -Message 'The installed runtime is current.'
            Write-AiInstructionsUpdateReceipt -Path $receiptPath -Result $result
            return $result
        }
        if ([string]$resolvedCandidate.Relation -cne 'ahead') {
            $result = New-AiInstructionsUpdateResult -CheckedAtUtc $NowUtc -Configuration $configuration -CurrentCommit ([string]$bundle.commit) -CandidateCommit $candidateCommit -Outcome 'stale' -ArchiveSha256 $null -Message "The canonical candidate is $($resolvedCandidate.Relation) relative to the installed runtime; downgrade or divergent installation was refused."
            Write-AiInstructionsUpdateReceipt -Path $receiptPath -Result $result
            return $result
        }
        if (-not $InstallApproved -and [string]$configuration.updates.mode -ceq 'notify-only') {
            $result = New-AiInstructionsUpdateResult -CheckedAtUtc $NowUtc -Configuration $configuration -CurrentCommit ([string]$bundle.commit) -CandidateCommit $candidateCommit -Outcome 'available' -ArchiveSha256 $null -Message 'A verified canonical candidate is available; notify-only mode did not install it.'
            Write-AiInstructionsUpdateReceipt -Path $receiptPath -Result $result
            return $result
        }

        $package = $null
        try {
            $request | Add-Member -NotePropertyName CandidateCommit -NotePropertyValue $candidateCommit
            $package = & $AcquireCandidate $request
            if ($null -eq $package -or $null -eq $package.PSObject.Properties['ArchiveSha256'] -or
                $package.ArchiveSha256 -isnot [string] -or [string]$package.ArchiveSha256 -cnotmatch '^[0-9a-f]{64}$') {
                throw 'Candidate package did not provide a valid archiveSha256.'
            }
            $resolvedAfterAcquisition = ConvertTo-AiInstructionsResolvedCandidate -Value (& $ResolveCandidate $request) -CurrentCommit ([string]$bundle.commit)
            $candidateAfterAcquisition = [string]$resolvedAfterAcquisition.Commit
            if ($candidateAfterAcquisition -cne $candidateCommit -or [string]$resolvedAfterAcquisition.Relation -cne 'ahead') {
                $result = New-AiInstructionsUpdateResult -CheckedAtUtc $NowUtc -Configuration $configuration -CurrentCommit ([string]$bundle.commit) -CandidateCommit $candidateCommit -Outcome 'drift' -ArchiveSha256 ([string]$package.ArchiveSha256) -Message "Candidate drifted to $candidateAfterAcquisition before installation."
                Write-AiInstructionsUpdateReceipt -Path $receiptPath -Result $result
                return $result
            }
            $installRequest = [pscustomobject][ordered]@{
                CodexHome = $codexHomePath
                Repository = [string]$bundle.repository
                CurrentCommit = [string]$bundle.commit
                CandidateCommit = $candidateCommit
                Mode = [string]$configuration.updates.mode
                Channel = [string]$configuration.updates.channel
                Ref = [string]$configuration.updates.ref
                ExpectedCurrentGeneration = [string]$lockedGate.Generation
                Package = $package
            }
            $installStateLockStream.Dispose()
            $installStateLockStream = $null
            # The installer reports progress on stdout; keep the workflow's result stream structured.
            & $InstallCandidate $installRequest | Out-Null
            try {
                $installStateLockStream = Enter-PlatformLock -ParentLease $rootLease -Leaf 'ai-instructions-install.lock' -Mode Exclusive -Timeout ([TimeSpan]::Zero)
            }
            catch {
                $cause = $_.Exception
                while ($null -ne $cause.InnerException) { $cause = $cause.InnerException }
                if ($cause -isnot [System.TimeoutException]) { throw }
                throw 'The active runtime could not be verified because another AI instructions installer is running.'
            }
            Assert-NoAiInstructionsUpdaterInterruptedInstallResidue -CodexHome $codexHomePath
            try {
                try {
                    $activeConfiguration = Get-Content -Raw -Encoding UTF8 -LiteralPath $configurationPath | ConvertFrom-Json
                    $activeBundle = Get-Content -Raw -Encoding UTF8 -LiteralPath $bundlePath | ConvertFrom-Json
                }
                catch { throw "The active runtime could not be verified after installation: $($_.Exception.Message)" }
                $activeGate = Assert-AiInstructionsUpdaterRuntimeGate -Bundle $activeBundle -Configuration $activeConfiguration -RuntimeRoot $runtimeRoot
                if ([string]$lockedGate.Generation -ceq 'v3v5' -and [string]$activeGate.Generation -cne 'v3v5') {
                    throw (New-AiInstructionsRefusalException -Code downgrade-refused -Message 'Updater candidate installation downgraded an active v3/v5 runtime.')
                }
                if ([string]$activeBundle.repository -cne [string]$bundle.repository -or [string]$activeBundle.commit -cne $candidateCommit) {
                    throw 'The active runtime does not match the selected canonical candidate after installation.'
                }
                if ([string]$activeConfiguration.updates.mode -cne [string]$configuration.updates.mode -or
                    [string]$activeConfiguration.updates.channel -cne [string]$configuration.updates.channel -or
                    [string]$activeConfiguration.updates.ref -cne [string]$configuration.updates.ref) {
                    throw 'The active runtime update policy changed during installation.'
                }
                $result = New-AiInstructionsUpdateResult -CheckedAtUtc $NowUtc -Configuration $activeConfiguration -CurrentCommit ([string]$bundle.commit) -CandidateCommit $candidateCommit -Outcome 'installed' -ArchiveSha256 ([string]$package.ArchiveSha256) -Message 'The canonical candidate was installed and verified as the active runtime.'
                Write-AiInstructionsUpdateReceipt -Path $receiptPath -Result $result
                return $result
            }
            finally {
                if ($null -ne $installStateLockStream) {
                    $installStateLockStream.Dispose()
                    $installStateLockStream = $null
                }
            }
        }
        catch {
            if ((Get-AiInstructionsRefusalCode $_) -ceq 'interrupted-install') { throw }
            if ($null -eq $installStateLockStream) {
                try {
                    $installStateLockStream = Enter-PlatformLock -ParentLease $rootLease -Leaf 'ai-instructions-install.lock' -Mode Exclusive -Timeout ([TimeSpan]::Zero)
                }
                catch {
                    $cause = $_.Exception
                    while ($null -ne $cause.InnerException) { $cause = $cause.InnerException }
                    if ($cause -isnot [System.TimeoutException]) { throw }
                    return [pscustomobject][ordered]@{ outcome='concurrent'; message='Another AI instructions installer changed or is changing the active runtime.' }
                }

                try {
                    Assert-NoAiInstructionsUpdaterInterruptedInstallResidue -CodexHome $codexHomePath
                    $activeConfigurationAfterFailure = Get-Content -Raw -Encoding UTF8 -LiteralPath $configurationPath | ConvertFrom-Json
                    $activeBundleAfterFailure = Get-Content -Raw -Encoding UTF8 -LiteralPath $bundlePath | ConvertFrom-Json
                    $activeFailureGate = Assert-AiInstructionsUpdaterRuntimeGate -Bundle $activeBundleAfterFailure -Configuration $activeConfigurationAfterFailure -RuntimeRoot $runtimeRoot
                    if ([string]$lockedGate.Generation -ceq 'v3v5' -and [string]$activeFailureGate.Generation -cne 'v3v5') {
                        throw (New-AiInstructionsRefusalException -Code downgrade-refused -Message 'Failed candidate installation left a downgraded active runtime.')
                    }
                }
                catch {
                    if ((Get-AiInstructionsRefusalCode $_) -ceq 'interrupted-install') { throw }
                    return [pscustomobject][ordered]@{ outcome='failed'; message="The active runtime could not be verified after candidate installation failed: $($_.Exception.Message)" }
                }
                if ([string]$activeBundleAfterFailure.repository -cne [string]$bundle.repository -or
                    [string]$activeBundleAfterFailure.commit -cne [string]$bundle.commit -or
                    [string]$activeConfigurationAfterFailure.updates.mode -cne [string]$configuration.updates.mode -or
                    [string]$activeConfigurationAfterFailure.updates.channel -cne [string]$configuration.updates.channel -or
                    [string]$activeConfigurationAfterFailure.updates.ref -cne [string]$configuration.updates.ref) {
                    return [pscustomobject][ordered]@{ outcome='concurrent'; message='Another AI instructions installer changed the active runtime before the failed update could be recorded.' }
                }
            }
            $installOutcome = if (Test-AiInstructionsTransientNetworkError -Exception $_.Exception) { 'offline' } else { 'failed' }
            $verifiedArchiveSha256 = $null
            if ($null -ne $package -and
                $null -ne $package.PSObject.Properties['ArchiveSha256'] -and
                $package.ArchiveSha256 -is [string] -and
                [string]$package.ArchiveSha256 -cmatch '^[0-9a-f]{64}$') {
                $verifiedArchiveSha256 = [string]$package.ArchiveSha256
            }
            $result = New-AiInstructionsUpdateResult -CheckedAtUtc $NowUtc -Configuration $configuration -CurrentCommit ([string]$bundle.commit) -CandidateCommit $candidateCommit -Outcome $installOutcome -ArchiveSha256 $verifiedArchiveSha256 -Message $_.Exception.Message
            Write-AiInstructionsUpdateReceipt -Path $receiptPath -Result $result
            return $result
        }
        finally {
            if ($null -ne $package -and $null -ne $package.PSObject.Properties['CleanupRoot'] -and
                -not [string]::IsNullOrWhiteSpace([string]$package.CleanupRoot) -and (Test-Path -LiteralPath ([string]$package.CleanupRoot))) {
                $cleanupRoot = Assert-AiInstructionsSafeChildDirectory -Parent $codexHomePath -Path ([string]$package.CleanupRoot) -LeafPrefix '.ai-instructions-update-'
                Remove-Item -LiteralPath $cleanupRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
    finally {
        if ($null -ne $installStateLockStream) { $installStateLockStream.Dispose() }
        if ($null -ne $lockStream) { $lockStream.Dispose() }
        $rootLease.Dispose()
    }
}

Export-ModuleMember -Function @(
    'Get-AiInstructionsUpdateDisposition',
    'Get-AiInstructionsCandidatePackage',
    'Get-AiInstructionsRemoteCandidate',
    'Install-AiInstructionsCandidatePackage',
    'Invoke-AiInstructionsUpdateWorkflow'
)
