# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.4
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $AttemptPath,
    [Parameter(Mandatory)][string] $BaseRoot,
    [Parameter(Mandatory)][string] $CandidateRoot,
    [Parameter(Mandatory)][string] $WorkRoot
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'ConsumerGate.psm1') -Force

$authorityRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
$attempt = Read-GateJson $AttemptPath 'frozen central Lock attempt'
if ($attempt.toolInterface -cne 'consumer-central-lock-v1' -or
    $attempt.consumerRepository -cnotmatch '\A[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+\z') {
    Throw-GateResult INVALID 'Frozen attempt identity is invalid.'
}
$platform = if ($IsWindows) {'windows'} elseif ($IsLinux) {'linux'} elseif ($IsMacOS) {'macos'}
if ((@{windows='windows'; linux='ubuntu'; macos='macos'})[$platform] -cne $attempt.platform) {
    Throw-GateResult INVALID 'Selected check platform is invalid.'
}
foreach ($sha in @($attempt.centralCommit,$attempt.lockSourceCommit,$attempt.baseCommit,$attempt.candidateCommit,$attempt.headCommit)) {
    if ($sha -isnot [string] -or $sha -cnotmatch '\A[0-9a-f]{40}\z') {
        Throw-GateResult INVALID 'Frozen attempt commit is invalid.'
    }
}
if ($attempt.canonicalEvent -cnotin @('pull_request','push','workflow_dispatch')) {
    Throw-GateResult INVALID 'Frozen attempt event is invalid.'
}
$validationEvent = if ($attempt.canonicalEvent -ceq 'pull_request') {'pull_request'} else {'push'}
$binding = [pscustomobject]@{
    runId = [guid]::NewGuid().ToString('N')
    commit = $attempt.centralCommit
    aiiMainTip = $attempt.lockSourceCommit
    baseRevision = $attempt.baseCommit
    candidateRevision = $attempt.candidateCommit
    headRevision = $attempt.headCommit
    triggerEvent = $attempt.event
    canonicalEvent = $validationEvent
}
[void][IO.Directory]::CreateDirectory($WorkRoot)
Initialize-GateGitHooks $WorkRoot -AuthorityRoot $authorityRoot -Phase prepare
$repository = "https://github.com/$($attempt.consumerRepository).git"
$env:CONSUMER_GATE_EVENT_REPOSITORY = $repository
$trustedConfig = Assert-GateConfig $authorityRoot $BaseRoot $repository
$candidateConfig = Assert-GateConfig $authorityRoot $CandidateRoot $repository
$baseChecks = @($trustedConfig.Config.repositoryChecks | Sort-Object id -CaseSensitive | ForEach-Object { "$($_.id)|$($_.kind)|$($_.path)" })
$candidateChecks = @($candidateConfig.Config.repositoryChecks | Sort-Object id -CaseSensitive | ForEach-Object { "$($_.id)|$($_.kind)|$($_.path)" })
if (($baseChecks -join [char]10) -cne ($candidateChecks -join [char]10)) {
    Throw-GateResult INVALID 'Repository check dispatch differs from the protected base.'
}
$protectedInputs = @($authorityRoot, $BaseRoot, $CandidateRoot, $candidateConfig.ManifestEntry,
                     $binding.baseRevision, $binding.candidateRevision, $false)
Assert-GateProtectedFilesWithExceptionShrinkOnly @protectedInputs

$goCommand = Get-Command go -CommandType Application -ErrorAction Stop | Select-Object -First 1
$goVersion = (& $goCommand.Source version) -join [char]10
$stableVersion = [regex]::Match($goVersion, '\Ago version go(?<version>[0-9]+\.[0-9]+\.[0-9]+) [a-z0-9]+/[a-z0-9]+\z')
if ($LASTEXITCODE -ne 0 -or -not $stableVersion.Success) {
    Throw-GateResult INVALID 'A stable Go runtime is required for the Standard resolver.'
}
$env:STANDARD_GO_RUNTIME_VERSION = $stableVersion.Groups['version'].Value

# Use the Standard gate's dependency resolver and receipt validation on a credential-free runner.
[void](Invoke-GateCredentialScopedPreparation $authorityRoot $CandidateRoot $WorkRoot $platform $binding $repository '')
$runtime = Read-GateJson (Join-Path $WorkRoot 'runtime/consumer-runtime-receipt.json') 'consumer runtime receipt'
Invoke-GateValidation $authorityRoot $CandidateRoot $WorkRoot $binding $candidateConfig.Config ([string]$runtime.executablePath)
Write-GateLegReceipt $authorityRoot $CandidateRoot $WorkRoot $binding $platform
