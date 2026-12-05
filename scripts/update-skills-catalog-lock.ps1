[CmdletBinding()]
param(
    [string] $CatalogPath,
    [string] $SourcePinsPath,
    [string] $OutputPath,
    [string] $BaseLockPath,
    [hashtable] $SourceArchivePaths = @{},
    [switch] $Check,
    [string] $CandidateCommit,
    [switch] $WorkflowCheck,
    [switch] $CheckWorkingTree,
    [string] $BridgeRepositoryPath,
    [string] $BridgePython = 'python',
    [switch] $SmokeCheck
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$scriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$repositoryRoot = Split-Path -Parent $scriptRoot

if (!$BridgeRepositoryPath) { $BridgeRepositoryPath = $repositoryRoot }
$explicitCatalog = [bool]$CatalogPath
$explicitOutput = [bool]$OutputPath
if (!$CatalogPath) { $CatalogPath = Join-Path $BridgeRepositoryPath 'catalog/skills-catalog.json' }
if (!$OutputPath) { $OutputPath = Join-Path $BridgeRepositoryPath 'catalog/skills-catalog-lock.json' }

# Explicit archives can prepare a legacy Lock. The protected check still validates committed data separately.
if ($SourceArchivePaths.Count -gt 0 -and !($Check -or $WorkflowCheck -or $SmokeCheck -or $CheckWorkingTree -or $CandidateCommit -or $BaseLockPath)) {
    if (!$SourcePinsPath) { $SourcePinsPath = Join-Path $BridgeRepositoryPath 'catalog/skills-catalog.sources.json' }
    & (Join-Path $scriptRoot 'Build-SkillsCatalogPayload.ps1') -CatalogPath $CatalogPath `
        -SourcePinsPath $SourcePinsPath -OutputPath $OutputPath -SourceArchivePaths $SourceArchivePaths
    return
}

$shellPath = [Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
$bridgeArguments = @($BridgeRepositoryPath, $CatalogPath, $OutputPath, '--powershell', $shellPath)
$inputs = [ordered]@{
    'candidate-commit' = $CandidateCommit
    'base-lock' = $BaseLockPath
    'source-pins' = $SourcePinsPath
}
foreach ($entry in $inputs.GetEnumerator()) {
    if ($entry.Value) { $bridgeArguments += @("--$($entry.Key)", $entry.Value) }
}
if ($SourceArchivePaths.Count -gt 0) { $bridgeArguments += '--source-archive' }
if ($explicitCatalog) { $bridgeArguments += '--explicit-catalog' }
if ($explicitOutput) { $bridgeArguments += '--explicit-output-path' }
if ($WorkflowCheck) { $bridgeArguments += '--workflow-check' }
if ($SmokeCheck) { $bridgeArguments += '--smoke-check' }
if ($Check) { $bridgeArguments += '--check' }
if ($CheckWorkingTree) { $bridgeArguments += '--check-working-tree' }

$python = $null
$PSNativeCommandUseErrorActionPreference = $false
foreach ($application in (Get-Command $BridgePython -CommandType Application -All -ErrorAction SilentlyContinue)) {
    try {
        & $application.Source -I -S -c 'import sys; sys.exit(0 if sys.version_info >= (3, 12) else 1)' 2>$null | Out-Null
        $supported = $LASTEXITCODE -eq 0
    } catch [System.Management.Automation.ApplicationFailedException] {
        $supported = $false
    }
    if ($supported) {
        $python = $application
        break
    }
}
if (!$python) { throw 'Skills Catalog protected checks require Python 3.12 or later.' }

$messages = & $python.Source -B -I (Join-Path $scriptRoot 'skills-catalog-lock-bridge.py') @bridgeArguments 2>&1
$bridgeExitCode = $LASTEXITCODE
$errors = @()
foreach ($message in $messages) {
    if ($message -is [System.Management.Automation.ErrorRecord]) {
        [Console]::Error.WriteLine([string]$message)
        $errors += [string]$message
    } else {
        $message
    }
}
if ($bridgeExitCode -ne 0) {
    if ($errors.Count -gt 0) { throw $errors[-1] }
    throw "Skills Catalog bridge failed (exit $bridgeExitCode)."
}
