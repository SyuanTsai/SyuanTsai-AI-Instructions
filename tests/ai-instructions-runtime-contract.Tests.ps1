$script:RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$script:RuntimeContractModule = Join-Path $script:RepositoryRoot 'scripts\ai-instructions-runtime-contract.psm1'
$script:CanonicalRepository = 'https://github.com/SyuanTsai/SyuanTsai-AI-Instructions.git'

function New-TestConfigurationDocument {
    param([Parameter(Mandatory = $true)][int] $SchemaVersion)

    switch ($SchemaVersion) {
        1 {
            return [pscustomobject]@{
                schemaVersion = 1
                autoCommitRepositoryUrls = @('https://example.com/team/obsolete.git')
                excludedRepositoryUrls = @('https://example.org/team/excluded.git')
                excludedRepositoryPaths = @('docs/planning')
            }
        }
        2 {
            return [pscustomobject]@{
                schemaVersion = 2
                autoCommitRepositoryUrls = @('ssh://git@example.com/team/obsolete.git')
                excludedRepositoryUrls = @('ssh://git@example.org/team/excluded.git')
                excludedRepositoryPaths = @('design/review')
            }
        }
        3 {
            return [pscustomobject]@{
                schemaVersion = 3
                autoCommitRepositoryUrls = @('git@example.com:team/obsolete.git')
                excludedRepositoryUrls = @('git@example.org:team/excluded.git')
                excludedRepositoryPaths = @('architecture/drafts')
                catalog = [pscustomobject]@{
                    repository = $script:CanonicalRepository
                    ref = ('a' * 40)
                    profiles = @('observability')
                    includeSkills = @('work-with-jira')
                    excludeSkills = @('search-with-felo')
                }
            }
        }
        4 {
            return [pscustomobject]@{
                schemaVersion = 4
                excludedRepositoryUrls = @('https://example.org/team/excluded.git')
                excludedRepositoryPaths = @('docs/planning')
                catalog = [pscustomobject]@{
                    repository = $script:CanonicalRepository
                    ref = ('b' * 40)
                    profiles = @('core')
                    includeSkills = @('work-with-jira')
                    excludeSkills = @()
                }
                updates = [pscustomobject]@{
                    mode = 'auto-install-approved'
                    channel = 'github-release'
                    ref = 'latest'
                    minimumCheckIntervalMinutes = 60
                }
            }
        }
        5 {
            $configuration = New-TestConfigurationDocument -SchemaVersion 4
            $configuration.schemaVersion = 5
            $configuration | Add-Member -NotePropertyName projections -NotePropertyValue ([pscustomobject]@{
                user = @('user-agents','user-claude')
                project = @('project-agents')
            })
            return $configuration
        }
    }
}

function Get-RuntimeContractError {
    param([Parameter(Mandatory = $true)][scriptblock] $Action)
    try { & $Action; return $null }
    catch { return $_.Exception.Message }
}

function Copy-TestCanonicalRuntimeText {
    param([Parameter(Mandatory = $true)][string] $Source,[Parameter(Mandatory = $true)][string] $Destination)
    $utf8 = New-Object System.Text.UTF8Encoding($false,$true)
    $bytes = [IO.File]::ReadAllBytes($Source)
    [IO.File]::WriteAllBytes($Destination,$utf8.GetBytes($utf8.GetString($bytes).Replace("`r`n","`n")))
}

function Get-TestCanonicalTextSha256 {
    param([Parameter(Mandatory = $true)][string] $Path)
    $utf8 = New-Object System.Text.UTF8Encoding($false,$true)
    $bytes = [IO.File]::ReadAllBytes($Path)
    $canonicalBytes = $utf8.GetBytes($utf8.GetString($bytes).Replace("`r`n","`n"))
    $sha256 = [Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha256.ComputeHash($canonicalBytes))).Replace('-','').ToLowerInvariant() }
    finally { $sha256.Dispose() }
}

function Get-TestOrdinalRuntimeInventorySha256 {
    param([Parameter(Mandatory = $true)][object[]] $Inventory)
    $hashByPath = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
    $paths = [string[]]@($Inventory | ForEach-Object {
        $hashByPath.Add([string]$_.path,[string]$_.sha256)
        [string]$_.path
    })
    [Array]::Sort($paths,[StringComparer]::Ordinal)
    $payload = (($paths | ForEach-Object { "$_`t$($hashByPath[$_])`n" }) -join '')
    $sha256 = [Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha256.ComputeHash(([Text.UTF8Encoding]::new($false)).GetBytes($payload)))).Replace('-','').ToLowerInvariant() }
    finally { $sha256.Dispose() }
}

function Set-TestTextOccurrence {
    param(
        [Parameter(Mandatory = $true)][string] $Path,
        [Parameter(Mandatory = $true)][string] $OldValue,
        [Parameter(Mandatory = $true)][string] $NewValue
    )
    $text = [IO.File]::ReadAllText($Path)
    $index = $text.IndexOf($OldValue,[StringComparison]::Ordinal)
    if ($index -lt 0) { throw "Test fixture text was not found: $OldValue" }
    $updated = $text.Substring(0,$index) + $NewValue + $text.Substring($index + $OldValue.Length)
    [IO.File]::WriteAllText($Path,$updated,[Text.UTF8Encoding]::new($false))
}

function New-TestRuntimeV3Fixture {
    param([Parameter(Mandatory = $true)][string] $Path)
    New-Item -ItemType Directory -Force -Path $Path,(Join-Path $Path 'catalog') | Out-Null
    $manifest = Import-PowerShellDataFile -LiteralPath (Join-Path $script:RepositoryRoot 'scripts\platform-runtime.psd1')
    foreach ($relativePath in @($manifest.FileList)) {
        $destination = Join-Path $Path $relativePath
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $destination) | Out-Null
        Copy-TestCanonicalRuntimeText -Source (Join-Path $script:RepositoryRoot "scripts\$relativePath") -Destination $destination
    }
    Copy-TestCanonicalRuntimeText `
        -Source (Join-Path $script:RepositoryRoot 'catalog\examples\skills-catalog-v3.example.json') `
        -Destination (Join-Path $Path 'catalog\skills-catalog.json')
    [IO.File]::WriteAllBytes(
        (Join-Path $Path 'bootstrap-section.md'),
        [IO.File]::ReadAllBytes((Join-Path $script:RepositoryRoot 'instructions\common\bootstrap-section.md'))
    )
    $bundle = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'catalog\examples\runtime-bundle-v3.example.json') | ConvertFrom-Json
    $fixture = [pscustomobject]@{ Root=$Path; Bundle=$bundle }
    Update-TestRuntimeV3Inventory -Fixture $fixture
    $bundle.platformRuntime.manifestSha256 = Get-TestCanonicalTextSha256 -Path (Join-Path $Path 'platform-runtime.psd1')
    return $fixture
}

function Update-TestRuntimeV3Inventory {
    param([Parameter(Mandatory = $true)][object] $Fixture)
    $Fixture.Bundle.inventory = @(Get-AiInstructionsRuntimeInventory -RuntimeRoot $Fixture.Root)
    $Fixture.Bundle.inventorySha256 = Get-AiInstructionsRuntimeInventorySha256V3 -Inventory $Fixture.Bundle.inventory
}

function Update-TestRuntimeV3ProjectionContract {
    param([Parameter(Mandatory = $true)][object] $Fixture)
    $catalogPath = Join-Path $Fixture.Root 'catalog\skills-catalog.json'
    $catalog = Get-Content -Raw -Encoding UTF8 -LiteralPath $catalogPath | ConvertFrom-Json
    $catalogModule = Import-Module (Join-Path $script:RepositoryRoot 'scripts\skills-catalog-contract.psm1') -PassThru -Scope Local
    $Fixture.Bundle.projectionContractSha256 = & $catalogModule.ExportedCommands['Get-SkillsCatalogProjectionContractSha256'] -Projections $catalog.projections
}

function Invoke-TestRuntimeV3OrdinalChild {
    param(
        [Parameter(Mandatory = $true)][string] $Executable,
        [Parameter(Mandatory = $true)][string] $ScriptPath,
        [Parameter(Mandatory = $true)][string] $ModulePath,
        [Parameter(Mandatory = $true)][string] $InventoryPath
    )

    $outputPath = Join-Path $TestDrive ('runtime-v3-ordinal-stdout-' + [Guid]::NewGuid().ToString('N') + '.txt')
    $errorPath = Join-Path $TestDrive ('runtime-v3-ordinal-stderr-' + [Guid]::NewGuid().ToString('N') + '.txt')
    $arguments = @('-NoProfile','-NonInteractive')
    if ([IO.Path]::GetFileNameWithoutExtension($Executable) -ieq 'powershell') {
        $arguments += @('-ExecutionPolicy','Bypass')
    }
    $arguments += @('-File',$ScriptPath,$ModulePath,$InventoryPath)
    $process = Start-Process -FilePath $Executable `
        -ArgumentList $arguments `
        -PassThru -Wait -NoNewWindow -RedirectStandardOutput $outputPath -RedirectStandardError $errorPath
    return [pscustomobject]@{
        ExitCode = $process.ExitCode
        StdOut = [IO.File]::ReadAllText($outputPath)
        StdErr = [IO.File]::ReadAllText($errorPath)
    }
}

function Get-TestInstallJournalV1 {
    $path = Join-Path $script:RepositoryRoot 'catalog\examples\ai-instructions-install-journal-v1.example.json'
    $journal = ConvertFrom-AiInstructionsInstallJournalV1Json -Json (Get-Content -Raw -Encoding UTF8 -LiteralPath $path)
    $journal.operations = @($journal.operations | Select-Object -First 2)
    return $journal
}

function Convert-TestInstallIdentityToUnixWriterShape {
    param([AllowNull()][object] $Identity)
    if ($null -eq $Identity) { return $null }

    $deviceHex = ([string] $Identity.device) -replace '^0[xX]',''
    $fileIdHex = ([string] $Identity.fileId).Replace(':','')
    return [pscustomobject][ordered]@{
        kind='unix-device-inode'
        device=[string][uint64][Convert]::ToUInt64($deviceHex,16)
        fileId=[string][uint64][Convert]::ToUInt64($fileIdHex,16)
    }
}

function New-TestLargeUserReconcilerJournalJson {
    $examplePath = Join-Path $script:RepositoryRoot 'catalog\examples\ai-instructions-user-reconciler-journal-v1.example.json'
    $convertParameters = @{ InputObject=(Get-Content -Raw -Encoding UTF8 -LiteralPath $examplePath) }
    if ((Get-Command ConvertFrom-Json).Parameters.ContainsKey('DateKind')) { $convertParameters.DateKind = 'String' }
    $journal = ConvertFrom-Json @convertParameters
    $manifestOperation = $journal.operations[0]
    $operations = New-Object System.Collections.Generic.List[object]
    $pathPadding = @(('x' * 124),('y' * 124),('z' * 124)) -join '/'
    for ($index = 1; $index -le 220; $index++) {
        $convertParameters.InputObject = $manifestOperation | ConvertTo-Json -Depth 20
        $operation = ConvertFrom-Json @convertParameters
        $operation.sequence = $index
        $operation.targetRelativePath = ".agents/skills/performance-fixture-$('{0:D3}' -f $index)/references/$pathPadding/payload.json"
        $operation.stageLeaf = "file-$index.stage"
        $operations.Add($operation)
    }
    $manifestOperation.sequence = 221
    $manifestOperation.stageLeaf = 'file-221.stage'
    $operations.Add($manifestOperation)
    $journal.operations = $operations.ToArray()
    return ($journal | ConvertTo-Json -Depth 20)
}

function Get-TestLinuxInstallJournalV1 {
    $journal = Get-TestInstallJournalV1
    $journal.platform.os = 'linux'
    $journal.lock.primitive = 'flock'
    foreach ($operation in $journal.operations) {
        foreach ($state in @($operation.original,$operation.applied)) {
            if ($null -ne $state.identity) { $state.identity = Convert-TestInstallIdentityToUnixWriterShape -Identity $state.identity }
        }
        if ($null -ne $operation.backupIdentity) { $operation.backupIdentity = Convert-TestInstallIdentityToUnixWriterShape -Identity $operation.backupIdentity }
    }
    $journal.operations[0].permissions = [pscustomobject][ordered]@{ kind='unix-mode'; mode=[string]'0644'; uid=[uint64]1000; gid=[uint64]1000 }
    return (ConvertFrom-AiInstructionsInstallJournalV1Json -Json ($journal | ConvertTo-Json -Depth 20))
}

function Convert-TestInstallJournalToHostPlatform {
    param([Parameter(Mandatory = $true)][object] $Journal)
    if ($IsWindows) { return $Journal }

    $Journal.platform.os = if ($IsMacOS) { 'macos' } else { 'linux' }
    $Journal.lock.primitive = 'flock'
    foreach ($operation in $Journal.operations) {
        foreach ($state in @($operation.original,$operation.applied)) {
            if ($null -ne $state.identity) { $state.identity = Convert-TestInstallIdentityToUnixWriterShape -Identity $state.identity }
        }
        if ($null -ne $operation.backupIdentity) { $operation.backupIdentity = Convert-TestInstallIdentityToUnixWriterShape -Identity $operation.backupIdentity }
        if ($null -ne $operation.permissions) {
            $operation.permissions = [pscustomobject][ordered]@{ kind='unix-mode'; mode=[string]'0644'; uid=[uint64]1000; gid=[uint64]1000 }
        }
    }
    return (ConvertFrom-AiInstructionsInstallJournalV1Json -Json ($Journal | ConvertTo-Json -Depth 20))
}

function Get-TestInstallJournalV2 {
    param([string] $Owner = 'repo-bootstrap')
    $root = [IO.Path]::GetFullPath((Join-Path $TestDrive 'repo-v2'))
    $git = Join-Path $root '.git'
    $identity = [pscustomobject][ordered]@{kind='windows-file-id';device='00000001';fileId='00000002'}
    $permissions = [pscustomobject][ordered]@{kind='windows-sddl';sddl='D:PAI(A;;FA;;;SY)';readOnly=$false}
    $absent = [pscustomobject][ordered]@{exists=$false;sha256=$null;length=$null;identity=$null;permissions=$null}
    $present = [pscustomobject][ordered]@{exists=$true;sha256=('a'*64);length=3;identity=$identity;permissions=$permissions}
    return [pscustomobject][ordered]@{
        schemaVersion=2;kind='ai-instructions-install-transaction';transactionId=('a'*32);createdAtUtc='2026-11-12T00:00:00.0000000Z'
        owner=[pscustomobject][ordered]@{component=$Owner;processId=1;processStartIdentity='fixture-process'}
        platform=[pscustomobject][ordered]@{os='windows';architecture='x64'}
        lock=[pscustomobject][ordered]@{primitive='windows-fileshare';leaf='bootstrap-ai-instructions.lock'}
        generation=[pscustomobject][ordered]@{previousBundleSha256=$null;candidateBundleSha256=('b'*64)}
        scope=[pscustomobject][ordered]@{
            kind='repository';repositoryRoot=$root;repositoryRootIdentity=$identity;commonGitDirectory=$git;gitDirectory=$git
            indexPath=(Join-Path $git 'index');indexLockContentSha256=('9'*64);objectFormat='sha1';externalBackup=$null
        }
        retainedManifestPaths=@()
        phase='prepared'
        operations=@([pscustomobject][ordered]@{
            sequence=1;kind='create-file';role='instruction';method='stage-rename'
            target=[pscustomobject][ordered]@{kind='repository-relative';value='AGENTS.md'}
            before=$absent;after=$present;observedAfter=$null;displacedMetadata=$null;displacedAfterMetadata=$null;stageLeaf='operation-1.stage';backupLeaf=$null;quarantineLeaf=$null;state='pending'
        })
    }
}

function New-TestInstallObservation {
    param(
        [Parameter(Mandatory = $true)][object] $Operation,
        [Parameter(Mandatory = $true)][object] $State,
        [AllowNull()][object] $Backup,
        [object] $Permissions = $Operation.permissions
    )
    if ([bool]$State.exists -and $null -eq $Permissions) {
        $Permissions = if ([string]$State.identity.kind -ceq 'windows-file-id') {
            [pscustomobject]@{ kind='windows-sddl'; sddl='D:PAI(A;;FA;;;SY)'; readOnly=$false }
        }
        else { [pscustomobject]@{ kind='unix-mode'; mode='0644'; uid=1000; gid=1000 } }
    }
    $observedPermissions = if ($null -eq $Permissions) { $null }
        elseif ([string]$Permissions.kind -ceq 'windows-sddl') { [pscustomobject]@{ kind=$Permissions.kind; sddl=$Permissions.sddl; readOnly=$Permissions.readOnly } }
        else { [pscustomobject]@{ kind=$Permissions.kind; mode=$Permissions.mode; uid=$Permissions.uid; gid=$Permissions.gid } }
    $isDirectory = $Operation.kind -in @('swap-directory','create-directory')
    if (-not $PSBoundParameters.ContainsKey('Backup')) {
        $Backup = if ([bool]$Operation.original.exists) {
            if ($isDirectory) { [pscustomobject]@{ exists=$true; identity=$Operation.backupIdentity; inventorySha256=$Operation.original.inventorySha256; entryCount=$Operation.original.entryCount } }
            else { [pscustomobject]@{ exists=$true; sha256=$Operation.original.sha256; length=$Operation.original.length; identity=$Operation.backupIdentity } }
        }
        else { $null }
    }
    $copyIdentity = {
        param([AllowNull()][object] $Identity)
        if ($null -eq $Identity) { $null }
        else {
            [pscustomobject]@{
                kind = $Identity.kind
                device = $Identity.device
                fileId = $Identity.fileId
            }
        }
    }
    $observedIdentity = & $copyIdentity $State.identity
    $observedBackup = if ($null -eq $Backup) { $null }
        elseif ($isDirectory) { [pscustomobject]@{ exists=$Backup.exists; identity=& $copyIdentity $Backup.identity; inventorySha256=$Backup.inventorySha256; entryCount=$Backup.entryCount } }
        else { [pscustomobject]@{ exists=$Backup.exists; sha256=$Backup.sha256; length=$Backup.length; identity=& $copyIdentity $Backup.identity } }
    if ($isDirectory) {
        return [pscustomobject]@{
            exists=[bool]$State.exists; identity=$observedIdentity; inventorySha256=$State.inventorySha256; entryCount=$State.entryCount
            permissions=if ([bool]$State.exists) { $observedPermissions } else { $null }; backup=$observedBackup
        }
    }
    return [pscustomobject]@{ exists=[bool]$State.exists; sha256=$State.sha256; length=$State.length; identity=$observedIdentity; permissions=if ([bool]$State.exists) { $observedPermissions } else { $null }; backup=$observedBackup }
}

function Convert-TestOperationToSwapDirectory {
    param([Parameter(Mandatory = $true)][object] $Operation)
    $originalIdentity = $Operation.original.identity
    $appliedIdentity = $Operation.applied.identity
    $Operation.kind = 'swap-directory'
    $Operation.quarantineLeaf = 'swap-directory.quarantine'
    $Operation.original = [pscustomobject]@{ exists=$true; identity=$originalIdentity; inventorySha256=('a' * 64); entryCount=2 }
    $Operation.backupIdentity = $originalIdentity
    $Operation.applied = [pscustomobject]@{ exists=$true; identity=$appliedIdentity; inventorySha256=('b' * 64); entryCount=3 }
    return $Operation
}

function Get-TestPendingRemoveInstallJournalV1 {
    $journal = Get-TestInstallJournalV1
    $journal.operations = @($journal.operations[0])
    $journal.operations[0].kind = 'remove-file'
    $journal.operations[0].method = 'tombstone-rename'
    $journal.operations[0].stageLeaf = $null
    $journal.operations[0].backupIdentity = $journal.operations[0].original.identity
    $journal.operations[0].applied.exists = $false
    $journal.operations[0].applied.sha256 = $null
    $journal.operations[0].applied.length = $null
    $journal.operations[0].applied.identity = $null
    $journal.operations[0].state = 'pending'
    return (ConvertFrom-AiInstructionsInstallJournalV1Json -Json ($journal | ConvertTo-Json -Depth 20))
}

function Get-TestSwapDirectoryInstallJournalV1 {
    $path = Join-Path $script:RepositoryRoot 'catalog\examples\ai-instructions-install-journal-v1.example.json'
    $journal = ConvertFrom-AiInstructionsInstallJournalV1Json -Json (Get-Content -Raw -Encoding UTF8 -LiteralPath $path)
    $operation = $journal.operations[3]
    $operation.sequence = 1
    $journal.operations = @($operation)
    return (ConvertFrom-AiInstructionsInstallJournalV1Json -Json ($journal | ConvertTo-Json -Depth 20))
}

function Get-TestCreateDirectoryInstallJournalV1 {
    $journal = Get-TestSwapDirectoryInstallJournalV1
    $operation = $journal.operations[0]
    $operation.kind = 'create-directory'
    $operation.backupLeaf = $null
    $operation.original = [pscustomobject]@{ exists=$false; identity=$null; inventorySha256=$null; entryCount=$null }
    $operation.backupIdentity = $null
    $operation.permissions = $null
    $operation.state = 'pending'
    return (ConvertFrom-AiInstructionsInstallJournalV1Json -Json ($journal | ConvertTo-Json -Depth 20))
}

Describe 'AI instructions runtime contracts' {
    BeforeAll {
        Import-Module $script:RuntimeContractModule -Force
    }

    # Scenario: The stable updater snapshots the runtime contract without its v3-only Catalog validator.
    # Purpose: Keep module loading plus v2 bundle and v4 sync validation independent from the Catalog contract.
    It 'UnitT02_imports_an_isolated_runtime_contract_for_v2_and_v4_validation' {
        $isolatedRoot = Join-Path $TestDrive 'isolated-runtime-contract'
        $runtimeRoot = Join-Path $isolatedRoot 'runtime'
        New-Item -ItemType Directory -Force -Path $isolatedRoot,$runtimeRoot | Out-Null
        $isolatedModulePath = Join-Path $isolatedRoot 'ai-instructions-runtime-contract.psm1'
        Copy-Item -LiteralPath $script:RuntimeContractModule -Destination $isolatedModulePath
        Copy-Item -LiteralPath (Join-Path $script:RepositoryRoot 'scripts\WindowsDacl.psm1') -Destination $isolatedRoot
        [IO.File]::WriteAllText((Join-Path $runtimeRoot 'bootstrap.ps1'),"Write-Output 'ok'`n")

        $isolatedModule = Import-Module $isolatedModulePath -PassThru -Scope Local -Force
        try {
            $configuration = & $isolatedModule.ExportedCommands['ConvertTo-AiInstructionsSyncConfigurationV4'] `
                -CatalogRepository $script:CanonicalRepository `
                -CatalogRef ('2' * 40)
            $bundle = & $isolatedModule.ExportedCommands['New-AiInstructionsRuntimeBundleV2'] `
                -RuntimeRoot $runtimeRoot `
                -Repository $script:CanonicalRepository `
                -Commit ('2' * 40) `
                -Acquisition git-checkout

            { & $isolatedModule.ExportedCommands['Assert-AiInstructionsSyncConfigurationV4'] -Configuration $configuration } | Should Not Throw
            { & $isolatedModule.ExportedCommands['Assert-AiInstructionsRuntimeBundleV2'] -Bundle $bundle -Configuration $configuration -RuntimeRoot $runtimeRoot } | Should Not Throw
        }
        finally { Remove-Module -ModuleInfo $isolatedModule -Force }
    }

    # Scenario: A supported personal configuration is installed by the current runtime.
    # Purpose: Preserve exclusions and selections while removing obsolete auto-commit authority.
    It 'UnitT10_migrates_schema_v<schemaVersion>_to_v4_without_auto_commit' -TestCases @(
        @{ schemaVersion = 1 },
        @{ schemaVersion = 2 },
        @{ schemaVersion = 3 },
        @{ schemaVersion = 4 }
    ) {
            param($schemaVersion)
            $existing = New-TestConfigurationDocument -SchemaVersion $schemaVersion

            $migrated = ConvertTo-AiInstructionsSyncConfigurationV4 `
                -ExistingConfiguration $existing `
                -CatalogRepository $script:CanonicalRepository `
                -CatalogRef ('c' * 40)

            $migrated.schemaVersion | Should Be 4
            ($migrated.PSObject.Properties.Name -contains 'autoCommitRepositoryUrls') | Should Be $false
            @($migrated.excludedRepositoryUrls).Count | Should Be 1
            @($migrated.excludedRepositoryPaths).Count | Should Be 1
            [string]$migrated.catalog.ref | Should Be ('c' * 40)
            if ($schemaVersion -ge 3) {
                @($migrated.catalog.includeSkills) | Should Be @('work-with-jira')
            }
            if ($schemaVersion -eq 4) {
                $migrated.updates.mode | Should Be 'auto-install-approved'
                $migrated.updates.channel | Should Be 'github-release'
                $migrated.updates.ref | Should Be 'latest'
                $migrated.updates.minimumCheckIntervalMinutes | Should Be 60
            }
            else {
                $migrated.updates.mode | Should Be 'notify-only'
                $migrated.updates.channel | Should Be 'protected-branch'
                $migrated.updates.ref | Should Be 'main'
                $migrated.updates.minimumCheckIntervalMinutes | Should Be 1440
            }
    }

    # Scenario: A previously valid v4 configuration used an equivalent canonical HTTPS URL without the .git suffix.
    # Purpose: Keep v4-to-v4 installation idempotent while writing the one strict canonical representation.
    It 'UnitT12_normalizes_a_legacy_v4_canonical_repository_alias' {
        $existing = New-TestConfigurationDocument -SchemaVersion 4
        $existing.catalog.repository = 'https://github.com/SyuanTsai/SyuanTsai-AI-Instructions'

        $migrated = ConvertTo-AiInstructionsSyncConfigurationV4 `
            -ExistingConfiguration $existing `
            -CatalogRepository $script:CanonicalRepository `
            -CatalogRef ('4' * 40)

        $migrated.catalog.repository | Should Be $script:CanonicalRepository
        { Assert-AiInstructionsSyncConfigurationV4 -Configuration $migrated } | Should Not Throw
    }

    # Scenario: A legacy v4 configuration repeats a Skill already selected by one of its active profiles.
    # Purpose: Remove the redundant hard-selection marker during installation while preserving unrelated explicit includes.
    It 'UnitT15_normalizes_profile_and_includeSkills_overlap_with_the_Catalog' {
        $existing = New-TestConfigurationDocument -SchemaVersion 4
        $existing.catalog.profiles = @('atlassian')
        $existing.catalog.includeSkills = @('work-with-jira','plan-production-change')
        $catalog = [pscustomobject]@{
            profiles = @(
                [pscustomobject]@{ id='atlassian'; default=$false; includes=@('work-with-jira'); excludes=@() }
            )
            skills = @(
                [pscustomobject]@{ id='work-with-jira'; lifecycle=[pscustomobject]@{ status='active'; aliases=@() } },
                [pscustomobject]@{ id='plan-production-change'; lifecycle=[pscustomobject]@{ status='active'; aliases=@() } }
            )
        }

        $migrated = ConvertTo-AiInstructionsSyncConfigurationV4 `
            -ExistingConfiguration $existing `
            -CatalogRepository $script:CanonicalRepository `
            -CatalogRef ('5' * 40) `
            -Catalog $catalog

        @($migrated.catalog.profiles) | Should Be @('atlassian')
        @($migrated.catalog.includeSkills) | Should Be @('plan-production-change')
    }

    # Scenario: A staged runtime is represented by bundle schema v2 and an exact file inventory.
    # Purpose: Make launcher validation cover every runtime byte rather than repository identity alone.
    It 'UnitT50_validates_runtime_bundle_v2_identity_and_complete_inventory' {
        $runtimeRoot = Join-Path $TestDrive 'runtime'
        New-Item -ItemType Directory -Force -Path (Join-Path $runtimeRoot 'catalog') | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $runtimeRoot 'launcher.ps1'), "Write-Output 'ok'`n")
        [System.IO.File]::WriteAllText((Join-Path $runtimeRoot 'catalog\skills-catalog.json'), "{}`n")
        $configuration = ConvertTo-AiInstructionsSyncConfigurationV4 `
            -CatalogRepository $script:CanonicalRepository `
            -CatalogRef ('d' * 40)
        $bundle = New-AiInstructionsRuntimeBundleV2 `
            -RuntimeRoot $runtimeRoot `
            -Repository $script:CanonicalRepository `
            -Commit ('d' * 40) `
            -Acquisition git-checkout

        { Assert-AiInstructionsRuntimeBundleV2 -Bundle $bundle -Configuration $configuration -RuntimeRoot $runtimeRoot } |
            Should Not Throw
        $bundle.schemaVersion | Should Be 2
        $bundle.inventorySha256 | Should Match '^[0-9a-f]{64}$'
        @($bundle.inventory).Count | Should Be 2
    }

    # Scenario: The checked-in configuration and runtime-bundle examples are used as executable parser inputs.
    # Purpose: Keep documented example hashes aligned with the exact runtime fixture they describe.
    It 'UnitT55_validates_checked_in_configuration_and_runtime_bundle_examples' {
        $configuration = Get-Content -Raw -Encoding UTF8 -LiteralPath `
            (Join-Path $script:RepositoryRoot 'catalog\examples\ai-instructions-sync-v4.example.json') | ConvertFrom-Json
        $bundle = Get-Content -Raw -Encoding UTF8 -LiteralPath `
            (Join-Path $script:RepositoryRoot 'catalog\examples\runtime-bundle-v2.example.json') | ConvertFrom-Json
        $runtimeRoot = Join-Path $TestDrive 'runtime-example'
        New-Item -ItemType Directory -Force -Path $runtimeRoot | Out-Null
        $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText(
            (Join-Path $runtimeRoot 'bootstrap-ai-instructions.ps1'),
            "Write-Output 'example'`n",
            $utf8NoBom)
        [System.IO.File]::WriteAllBytes(
            (Join-Path $runtimeRoot 'bootstrap-section.md'),
            [System.IO.File]::ReadAllBytes((Join-Path $script:RepositoryRoot 'instructions\common\bootstrap-section.md')))

        { Assert-AiInstructionsSyncConfigurationV4 -Configuration $configuration } | Should Not Throw
        { Assert-AiInstructionsRuntimeBundleV2 -Bundle $bundle -Configuration $configuration -RuntimeRoot $runtimeRoot } |
            Should Not Throw
    }

    # Scenario: An installed runtime file is changed after installation.
    # Purpose: Fail closed before launching a bundle whose executable inventory drifted.
    It 'UnitT60_rejects_runtime_file_hash_drift' {
        $runtimeRoot = Join-Path $TestDrive 'runtime-drift'
        New-Item -ItemType Directory -Force -Path $runtimeRoot | Out-Null
        $runtimeFile = Join-Path $runtimeRoot 'bootstrap.ps1'
        [System.IO.File]::WriteAllText($runtimeFile, "Write-Output 'v1'`n")
        $configuration = ConvertTo-AiInstructionsSyncConfigurationV4 -CatalogRepository $script:CanonicalRepository -CatalogRef ('e' * 40)
        $bundle = New-AiInstructionsRuntimeBundleV2 -RuntimeRoot $runtimeRoot -Repository $script:CanonicalRepository -Commit ('e' * 40) -Acquisition git-checkout
        [System.IO.File]::WriteAllText($runtimeFile, "Write-Output 'tampered'`n")

        $errorMessage = Get-RuntimeContractError {
            Assert-AiInstructionsRuntimeBundleV2 -Bundle $bundle -Configuration $configuration -RuntimeRoot $runtimeRoot
        }
        $errorMessage | Should Match 'inventory'
    }

    # Scenario: An unlisted file appears inside the active runtime directory.
    # Purpose: Reject incomplete inventories that could hide executable runtime content.
    It 'UnitT70_rejects_an_unlisted_runtime_file' {
        $runtimeRoot = Join-Path $TestDrive 'runtime-extra'
        New-Item -ItemType Directory -Force -Path $runtimeRoot | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $runtimeRoot 'bootstrap.ps1'), "Write-Output 'ok'`n")
        $configuration = ConvertTo-AiInstructionsSyncConfigurationV4 -CatalogRepository $script:CanonicalRepository -CatalogRef ('f' * 40)
        $bundle = New-AiInstructionsRuntimeBundleV2 -RuntimeRoot $runtimeRoot -Repository $script:CanonicalRepository -Commit ('f' * 40) -Acquisition git-checkout
        [System.IO.File]::WriteAllText((Join-Path $runtimeRoot 'unexpected.ps1'), "Write-Output 'unexpected'`n")

        $errorMessage = Get-RuntimeContractError {
            Assert-AiInstructionsRuntimeBundleV2 -Bundle $bundle -Configuration $configuration -RuntimeRoot $runtimeRoot
        }
        $errorMessage | Should Match 'inventory'
    }

    # Scenario: A codeload-acquired bundle omits its immutable archive digest.
    # Purpose: Keep the downloaded source archive auditable and fail closed on incomplete provenance.
    It 'UnitT80_requires_archive_sha_for_github_codeload_bundles' {
        $runtimeRoot = Join-Path $TestDrive 'runtime-codeload'
        New-Item -ItemType Directory -Force -Path $runtimeRoot | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $runtimeRoot 'bootstrap.ps1'), "Write-Output 'ok'`n")

        $errorMessage = Get-RuntimeContractError {
            New-AiInstructionsRuntimeBundleV2 -RuntimeRoot $runtimeRoot -Repository $script:CanonicalRepository -Commit ('1' * 40) -Acquisition github-codeload
        }
        $errorMessage | Should Match 'archiveSha256'
    }

    # Scenario: The persisted receipt schema, example, and executable parser define one outcome vocabulary.
    # Purpose: Keep the non-persisted rate-limit workflow response out of the receipt contract.
    It 'UnitT85_keeps_persisted_update_receipt_outcomes_in_schema_parser_sync' {
        $schemaPath = Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-update-receipt-v1.schema.json'
        $examplePath = Join-Path $script:RepositoryRoot 'catalog\examples\ai-instructions-update-receipt-v1.example.json'
        $schema = Get-Content -Raw -Encoding UTF8 -LiteralPath $schemaPath | ConvertFrom-Json
        $example = Get-Content -Raw -Encoding UTF8 -LiteralPath $examplePath | ConvertFrom-Json
        $persistedOutcomes = @('current','available','installed','offline','stale','drift','failed')

        (@($schema.properties.outcome.enum) -join "`n") | Should Be ($persistedOutcomes -join "`n")
        { Assert-AiInstructionsUpdateReceiptV1 -Receipt $example } | Should Not Throw
        $example.outcome = 'rate-limit'
        (Get-RuntimeContractError { Assert-AiInstructionsUpdateReceiptV1 -Receipt $example }) |
            Should Match 'Unsupported.*rate-limit'
    }

    # Scenario: Standard JSON Schema tooling validates receipt channel/ref and outcome-dependent commit/hash requirements.
    # Purpose: Keep the portable schema from accepting combinations that the executable receipt parser rejects.
    It 'UnitT87_encodes_update_receipt_cross_field_requirements_in_the_JSON_schema' {
        $schemaPath = Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-update-receipt-v1.schema.json'
        $schema = Get-Content -Raw -Encoding UTF8 -LiteralPath $schemaPath | ConvertFrom-Json
        $rules = @($schema.allOf)

        $protectedBranchRule = @($rules | Where-Object { [string]$_.if.properties.channel.const -ceq 'protected-branch' })
        $githubReleaseRule = @($rules | Where-Object { [string]$_.if.properties.channel.const -ceq 'github-release' })
        $currentRule = @($rules | Where-Object { [string]$_.if.properties.outcome.const -ceq 'current' })
        $candidateRule = @($rules | Where-Object { (@($_.if.properties.outcome.enum) -join ',') -ceq 'available,installed,stale,drift' })
        $archiveRule = @($rules | Where-Object { (@($_.if.properties.outcome.enum) -join ',') -ceq 'installed,drift' })

        $protectedBranchRule.Count | Should Be 1
        [string]$protectedBranchRule[0].then.properties.ref.const | Should Be 'main'
        $githubReleaseRule.Count | Should Be 1
        [string]$githubReleaseRule[0].then.properties.ref.const | Should Be 'latest'
        $currentRule.Count | Should Be 1
        [string]$currentRule[0].then.properties.candidateCommit.type | Should Be 'null'
        $candidateRule.Count | Should Be 1
        [string]$candidateRule[0].then.properties.candidateCommit.'$ref' | Should Be '#/$defs/commit'
        $archiveRule.Count | Should Be 1
        [string]$archiveRule[0].then.properties.archiveSha256.'$ref' | Should Be '#/$defs/hash'

        $currentReceipt = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'catalog\examples\ai-instructions-update-receipt-v1.example.json') | ConvertFrom-Json
        $currentReceipt.outcome = 'current'
        $currentReceipt.candidateCommit = $null
        $currentReceipt.message = 'The installed runtime is current.'
        { Assert-AiInstructionsUpdateReceiptV1 -Receipt $currentReceipt } | Should Not Throw
        $currentReceipt.candidateCommit = $currentReceipt.currentCommit
        (Get-RuntimeContractError { Assert-AiInstructionsUpdateReceiptV1 -Receipt $currentReceipt }) | Should Match 'current.*candidateCommit'
    }

    # Scenario: Portable configuration and runtime-bundle schemas describe the single canonical source accepted by runtime validation.
    # Purpose: Prevent schema-only consumers from approving a repository that executable validation must reject.
    It 'UnitT88_keeps_canonical_repository_identity_in_schema_and_runtime_parser_sync' {
        $configurationSchema = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-sync-v4.schema.json') | ConvertFrom-Json
        $configurationSchemaV5 = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-sync-v5.schema.json') | ConvertFrom-Json
        $bundleSchema = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'catalog\schemas\runtime-bundle-v2.schema.json') | ConvertFrom-Json
        $bundleSchemaV3 = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'catalog\schemas\runtime-bundle-v3.schema.json') | ConvertFrom-Json

        [string]$configurationSchema.properties.catalog.properties.repository.const | Should Be $script:CanonicalRepository
        [string]$configurationSchemaV5.properties.catalog.properties.repository.const | Should Be $script:CanonicalRepository
        [string]$bundleSchema.properties.repository.const | Should Be $script:CanonicalRepository
        [string]$bundleSchemaV3.properties.repository.const | Should Be $script:CanonicalRepository

        $configuration = New-TestConfigurationDocument -SchemaVersion 4
        $configuration.catalog.repository = 'https://github.com/example/other-ai-instructions.git'
        (Get-RuntimeContractError { Assert-AiInstructionsSyncConfigurationV4 -Configuration $configuration }) |
            Should Match 'canonical repository'
    }

    # Scenario: A schema-v4 configuration carries JSON values whose types do not match the portable schema.
    # Purpose: Reject malformed current configuration instead of coercing it during an idempotent v4 migration.
    It 'UnitT89_rejects_schema_invalid_v4_configuration_types' {
        $configuration = New-TestConfigurationDocument -SchemaVersion 4
        $configuration.updates.minimumCheckIntervalMinutes = '60'

        (Get-RuntimeContractError {
            ConvertTo-AiInstructionsSyncConfigurationV4 `
                -ExistingConfiguration $configuration `
                -CatalogRepository $script:CanonicalRepository `
                -CatalogRef ('c' * 40)
        }) | Should Match 'minimumCheckIntervalMinutes must be an integer'

        $configuration = New-TestConfigurationDocument -SchemaVersion 4
        $configuration.excludedRepositoryPaths = 'docs/planning'
        (Get-RuntimeContractError { Assert-AiInstructionsSyncConfigurationV4 -Configuration $configuration }) |
            Should Match 'excludedRepositoryPaths must be an array'

        $configuration = New-TestConfigurationDocument -SchemaVersion 5
        $configuration.projections.user = 'user-agents'
        (Get-RuntimeContractError { Assert-AiInstructionsSyncConfigurationV5 -Configuration $configuration }) |
            Should Match 'projections.user must be an array'
    }

    # Scenario: A schema-v4 update interval exceeds the Int32 range used by idempotent configuration migration.
    # Purpose: Keep the portable schema and executable validator aligned so every accepted v4 document can be migrated.
    It 'UnitT90_rejects_update_intervals_that_cannot_survive_v4_migration' {
        $configurationSchema = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-sync-v4.schema.json') | ConvertFrom-Json
        [long]$configurationSchema.properties.updates.properties.minimumCheckIntervalMinutes.maximum |
            Should Be ([long][int]::MaxValue)

        $configuration = New-TestConfigurationDocument -SchemaVersion 4
        $configuration.updates.minimumCheckIntervalMinutes = [long][int]::MaxValue + 1

        (Get-RuntimeContractError { Assert-AiInstructionsSyncConfigurationV4 -Configuration $configuration }) |
            Should Match 'at most 2147483647'
        (Get-RuntimeContractError {
            ConvertTo-AiInstructionsSyncConfigurationV4 `
                -ExistingConfiguration $configuration `
                -CatalogRepository $script:CanonicalRepository `
                -CatalogRef ('c' * 40)
        }) | Should Match 'at most 2147483647'
    }

    # Scenario: A persisted git-checkout runtime bundle uses an empty string where the schema permits only null or SHA-256.
    # Purpose: Keep executable bundle validation aligned with the portable nullability contract.
    It 'UnitT91_rejects_schema_invalid_runtime_bundle_nullability' {
        $runtimeRoot = Join-Path $TestDrive 'runtime-empty-archive-hash'
        New-Item -ItemType Directory -Force -Path $runtimeRoot | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $runtimeRoot 'bootstrap.ps1'), "Write-Output 'ok'`n")
        $configuration = ConvertTo-AiInstructionsSyncConfigurationV4 -CatalogRepository $script:CanonicalRepository -CatalogRef ('9' * 40)
        $bundle = New-AiInstructionsRuntimeBundleV2 -RuntimeRoot $runtimeRoot -Repository $script:CanonicalRepository -Commit ('9' * 40) -Acquisition git-checkout
        $bundle.archiveSha256 = ''

        (Get-RuntimeContractError {
            Assert-AiInstructionsRuntimeBundleV2 -Bundle $bundle -Configuration $configuration -RuntimeRoot $runtimeRoot
        }) | Should Match 'archiveSha256 is invalid'

        $runtimeV3Root = Join-Path $TestDrive 'runtime-v3-empty-archive-hash'
        New-Item -ItemType Directory -Force -Path $runtimeV3Root | Out-Null
        $configurationV5 = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'catalog\examples\ai-instructions-sync-v5.example.json') | ConvertFrom-Json
        $bundleV3 = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'catalog\examples\runtime-bundle-v3.example.json') | ConvertFrom-Json
        $bundleV3.archiveSha256 = ''
        (Get-RuntimeContractError {
            Assert-AiInstructionsRuntimeBundleV3 -Bundle $bundleV3 -Configuration $configurationV5 -RuntimeRoot $runtimeV3Root
        }) | Should Match 'archiveSha256 is required'
    }

    # Scenario: A receipt uses a date-only value that JSON Schema date-time consumers reject.
    # Purpose: Enforce the same RFC 3339 date-time shape in the executable parser.
    It 'UnitT92_rejects_non_date_time_receipt_values' {
        $receipt = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'catalog\examples\ai-instructions-update-receipt-v1.example.json') | ConvertFrom-Json
        $receipt.checkedAtUtc = '2026-08-23'

        (Get-RuntimeContractError { Assert-AiInstructionsUpdateReceiptV1 -Receipt $receipt }) |
            Should Match 'ISO 8601 date-time'

        $receipt.checkedAtUtc = '2026-08-23t00:00:00z'
        { Assert-AiInstructionsUpdateReceiptV1 -Receipt $receipt } | Should Not Throw

        $utcValue = [datetime]::SpecifyKind([datetime]'2026-08-23T04:00:00', [DateTimeKind]::Utc)
        (ConvertTo-AiInstructionsUtcDateTime -Value $utcValue -Context 'test timestamp').ToString('o') |
            Should Be '2026-08-23T04:00:00.0000000Z'
        $unspecifiedValue = [datetime]::SpecifyKind([datetime]'2026-08-23T04:00:00', [DateTimeKind]::Unspecified)
        (Get-RuntimeContractError { ConvertTo-AiInstructionsUtcDateTime -Value $unspecifiedValue -Context 'test timestamp' }) |
            Should Match 'explicit UTC or numeric offset'
        (ConvertTo-AiInstructionsUtcDateTime -Value '2026-08-23T12:00:00+08:00' -Context 'test timestamp').ToString('o') |
            Should Be '2026-08-23T04:00:00.0000000Z'
    }

    # Scenario: JSON documents use a one-element array where the portable schemas require a scalar string.
    # Purpose: Prevent PowerShell string coercion from accepting documents rejected by JSON Schema consumers.
    It 'UnitT93_rejects_singleton_arrays_in_scalar_string_fields' {
        $configuration = New-TestConfigurationDocument -SchemaVersion 4
        $configuration.catalog.repository = @($script:CanonicalRepository)
        (Get-RuntimeContractError { Assert-AiInstructionsSyncConfigurationV4 -Configuration $configuration }) |
            Should Match 'catalog.repository must be a string'

        $configuration = New-TestConfigurationDocument -SchemaVersion 4
        $configuration.excludedRepositoryPaths = @([int]7)
        (Get-RuntimeContractError { Assert-AiInstructionsSyncConfigurationV4 -Configuration $configuration }) |
            Should Match 'excludedRepositoryPaths must contain only non-empty strings'

        $runtimeRoot = Join-Path $TestDrive 'runtime-singleton-array'
        New-Item -ItemType Directory -Force -Path $runtimeRoot | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $runtimeRoot 'bootstrap.ps1'), "Write-Output 'ok'`n")
        $configuration = ConvertTo-AiInstructionsSyncConfigurationV4 -CatalogRepository $script:CanonicalRepository -CatalogRef ('8' * 40)
        $bundle = New-AiInstructionsRuntimeBundleV2 -RuntimeRoot $runtimeRoot -Repository $script:CanonicalRepository -Commit ('8' * 40) -Acquisition git-checkout
        $bundle.commit = @(('8' * 40))
        (Get-RuntimeContractError {
            Assert-AiInstructionsRuntimeBundleV2 -Bundle $bundle -Configuration $configuration -RuntimeRoot $runtimeRoot
        }) | Should Match 'commit must be a string'

        $receipt = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'catalog\examples\ai-instructions-update-receipt-v1.example.json') | ConvertFrom-Json
        $receipt.outcome = @('current')
        (Get-RuntimeContractError { Assert-AiInstructionsUpdateReceiptV1 -Receipt $receipt }) |
            Should Match 'outcome must be a string'
    }

    # Scenario: A caller supplies a filesystem root as a normalized directory path or as Codex Home.
    # Purpose: Preserve repository roots correctly while preventing installer/updater writes directly under a volume root.
    It 'UnitT94_preserves_filesystem_roots_and_can_reject_them_for_Codex_Home' {
        $fileSystemRoot = [System.IO.Path]::GetPathRoot($TestDrive)

        (Get-AiInstructionsFullDirectoryPath -Path $fileSystemRoot) | Should Be $fileSystemRoot
        (Get-RuntimeContractError {
            Get-AiInstructionsFullDirectoryPath -Path $fileSystemRoot -RejectFileSystemRoot -Context 'Codex Home'
        }) | Should Match 'Codex Home.*filesystem root'
    }

    # Scenario: Recursive cleanup is asked to remove a nested or reparse-backed path instead of its exact transaction root.
    # Purpose: Constrain destructive cleanup to one immediate, non-reparse child with the expected generated prefix.
    It 'UnitT95_accepts_only_safe_immediate_transaction_cleanup_directories' {
        $parent = Join-Path $TestDrive 'cleanup-parent'
        $safeRoot = Join-Path $parent '.ai-instructions-update-safe'
        $nestedRoot = Join-Path $safeRoot 'nested'
        New-Item -ItemType Directory -Force -Path $nestedRoot | Out-Null

        (Assert-AiInstructionsSafeChildDirectory -Parent $parent -Path $safeRoot -LeafPrefix '.ai-instructions-update-') |
            Should Be ([System.IO.Path]::GetFullPath($safeRoot))
        (Get-RuntimeContractError {
            Assert-AiInstructionsSafeChildDirectory -Parent $parent -Path $nestedRoot -LeafPrefix '.ai-instructions-update-'
        }) | Should Match 'immediate child'
    }

    # Scenario: Stable updater/runtime paths are replaced with the wrong filesystem type or a junction.
    # Purpose: Keep later reads, writes, and inventory traversal inside the installed Codex Home boundary.
    It 'UnitT96_rejects_unsafe_stable_mutation_and_runtime_paths' {
        $parent = Join-Path $TestDrive 'stable-paths'
        $outside = Join-Path $TestDrive 'outside-runtime'
        $junction = Join-Path $parent 'runtime-junction'
        $wrongFilePath = Join-Path $parent 'receipt.json'
        New-Item -ItemType Directory -Force -Path $parent,$outside,$wrongFilePath | Out-Null
        if ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT) {
            New-Item -ItemType Junction -Path $junction -Target $outside | Out-Null
        }
        else {
            New-Item -ItemType SymbolicLink -Path $junction -Target $outside | Out-Null
        }

        (Get-RuntimeContractError {
            Assert-AiInstructionsMutationPath -Path $wrongFilePath -ExpectedType File -Context 'receipt'
        }) | Should Match 'non-reparse file'
        (Get-RuntimeContractError {
            Get-AiInstructionsRuntimeInventory -RuntimeRoot $junction
        }) | Should Match "^AI instructions runtime root '.+' must be a non-reparse directory\.$"
    }

    # Scenario: The reader receives the checked-in v5 sync configuration and migrates every legacy version safely.
    # Purpose: Add projection-aware reading without changing the v4 writer path.
    It 'UnitT97_validates_v5_and_migrates_v1_through_v4_with_default_projections' {
        $example = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'catalog\examples\ai-instructions-sync-v5.example.json') | ConvertFrom-Json
        { Assert-AiInstructionsSyncConfigurationV5 -Configuration $example } | Should Not Throw
        @($example.projections.user) | Should Be @('user-agents','user-claude')
        @($example.projections.project).Count | Should Be 0
        foreach ($version in 1..4) {
            $migrated = ConvertTo-AiInstructionsSyncConfigurationV5 -ExistingConfiguration (New-TestConfigurationDocument -SchemaVersion $version) -CatalogRepository $script:CanonicalRepository -CatalogRef ('c' * 40)
            $migrated.schemaVersion | Should Be 5
            @($migrated.projections.user) | Should Be @('user-agents','user-claude')
            @($migrated.projections.project).Count | Should Be 0
            [string]$migrated.catalog.ref | Should Be ('c' * 40)
        }
        $example.excludedRepositoryUrls = @('https://example.com/preserved.git')
        $example.excludedRepositoryPaths = @('preserved/path')
        $example.updates.mode = 'auto-install-approved'
        $example.updates.minimumCheckIntervalMinutes = 60
        $example.projections.project = @('project-agents')
        $advanced = ConvertTo-AiInstructionsSyncConfigurationV5 -ExistingConfiguration $example -CatalogRepository $script:CanonicalRepository -CatalogRef ('d' * 40)
        [object]::ReferenceEquals($advanced,$example) | Should Be $false
        [string]$advanced.catalog.ref | Should Be ('d' * 40)
        @($advanced.excludedRepositoryUrls) | Should Be @('https://example.com/preserved.git')
        @($advanced.excludedRepositoryPaths) | Should Be @('preserved/path')
        [string]$advanced.updates.mode | Should Be 'auto-install-approved'
        [int]$advanced.updates.minimumCheckIntervalMinutes | Should Be 60
        @($advanced.projections.user) | Should Be @('user-agents','user-claude')
        @($advanced.projections.project) | Should Be @('project-agents')
        (Get-RuntimeContractError { ConvertTo-AiInstructionsSyncConfigurationV4 -ExistingConfiguration $example -CatalogRepository $script:CanonicalRepository -CatalogRef ('d' * 40) }) |
            Should Be 'AI Instructions sync configuration schema version 5 requires a projection-aware installer.'
    }

    # Scenario: Projection selections are malformed, cross scoped, duplicated, or extended unexpectedly.
    # Purpose: Keep v5 projection selection bound to the P6a fixed projection contract.
    It 'UnitT98_rejects_invalid_v5_projection_selections_and_unknown_properties' {
        $path = Join-Path $script:RepositoryRoot 'catalog\examples\ai-instructions-sync-v5.example.json'
        $cases = @(
            @{ Mutate={ param($x) $x.projections.user=@('user-claude') }; Pattern='must include' },
            @{ Mutate={ param($x) $x.projections.user=@('user-agents','project-agents') }; Pattern='wrong-scope' },
            @{ Mutate={ param($x) $x.projections.project=@('user-claude') }; Pattern='wrong-scope' },
            @{ Mutate={ param($x) $x.projections.user=@('user-agents','user-agents') }; Pattern='duplicate' },
            @{ Mutate={ param($x) $x.projections.project=@('project-unknown') }; Pattern='unknown' },
            @{ Mutate={ param($x) $x | Add-Member -NotePropertyName unexpected -NotePropertyValue $true }; Pattern='unsupported property' }
        )
        foreach ($case in $cases) {
            $configuration = Get-Content -Raw -Encoding UTF8 -LiteralPath $path | ConvertFrom-Json
            & $case.Mutate $configuration
            (Get-RuntimeContractError { Assert-AiInstructionsSyncConfigurationV5 -Configuration $configuration }) | Should Match $case.Pattern
        }
    }

    # Scenario: The checked-in v3 bundle describes the complete platform runtime and installed Catalog fixture.
    # Purpose: Exercise closure, platform, capability, projection, fingerprint, and inventory bindings independently of sync v4/v5 rollout.
    It 'UnitT99_validates_the_runtime_bundle_v3_example' {
        $example = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'catalog\examples\runtime-bundle-v3.example.json') | ConvertFrom-Json
        (Get-AiInstructionsRuntimeInventorySha256V3 -Inventory $example.inventory) | Should Be $example.inventorySha256
        $fixture = New-TestRuntimeV3Fixture -Path (Join-Path $TestDrive 'runtime-v3-example')
        $actualInventory = @(Get-AiInstructionsRuntimeInventory -RuntimeRoot $fixture.Root)
        (Get-AiInstructionsRuntimeInventorySha256V3 -Inventory $actualInventory) | Should Be $fixture.Bundle.inventorySha256
        $configurationV5 = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'catalog\examples\ai-instructions-sync-v5.example.json') | ConvertFrom-Json
        $configurationV4 = New-TestConfigurationDocument -SchemaVersion 4
        $configurationV4.catalog.ref = $fixture.Bundle.commit
        { Assert-AiInstructionsRuntimeBundleV3 -Bundle $fixture.Bundle -Configuration $configurationV4 -RuntimeRoot $fixture.Root } | Should Not Throw
        { Assert-AiInstructionsRuntimeBundleV3 -Bundle $fixture.Bundle -Configuration $configurationV5 -RuntimeRoot $fixture.Root } | Should Not Throw
    }

    # Scenario: The checked-in v3 example is compared directly with the current manifest and canonical repository files, then one copied per-file hash is changed.
    # Purpose: H7 prevents fixture regeneration from hiding a stale per-file hash, manifestSha256, or inventorySha256 in the checked-in example.
    It 'UnitT99a_binds_every_checked_in_runtime_bundle_v3_example_hash_to_the_actual_files' {
        $examplePath = Join-Path $script:RepositoryRoot 'catalog\examples\runtime-bundle-v3.example.json'
        $manifestPath = Join-Path $script:RepositoryRoot 'scripts\platform-runtime.psd1'
        $catalogPath = Join-Path $script:RepositoryRoot 'catalog\skills-catalog.json'
        $manifest = Import-PowerShellDataFile -LiteralPath $manifestPath
        $example = Get-Content -Raw -Encoding UTF8 -LiteralPath $examplePath | ConvertFrom-Json
        $expectedPaths = @('catalog/skills-catalog.json') + @($manifest.FileList | ForEach-Object { [string]$_ })

        $assertDirectAnchors = {
            param($Bundle)
            $actualPaths = [string[]]@($Bundle.inventory | ForEach-Object { [string]$_.path })
            [Array]::Sort($actualPaths,[StringComparer]::Ordinal)
            $sortedExpected = [string[]]@($expectedPaths)
            [Array]::Sort($sortedExpected,[StringComparer]::Ordinal)
            if (($actualPaths -join "`n") -cne ($sortedExpected -join "`n")) { throw 'The checked-in v3 example inventory paths differ from the manifest closure.' }
            foreach ($entry in @($Bundle.inventory)) {
                $actualPath = if ([string]$entry.path -ceq 'catalog/skills-catalog.json') {
                    $catalogPath
                } else {
                    Join-Path $script:RepositoryRoot ('scripts/' + [string]$entry.path)
                }
                $actualHash = Get-TestCanonicalTextSha256 -Path $actualPath
                if ([string]$entry.sha256 -cne $actualHash) { throw "The checked-in v3 example hash is stale for '$([string]$entry.path)'." }
            }
            $manifestHash = Get-TestCanonicalTextSha256 -Path $manifestPath
            if ([string]$Bundle.platformRuntime.manifestSha256 -cne $manifestHash) { throw 'The checked-in v3 example manifestSha256 is stale.' }
            if ([string]$Bundle.inventorySha256 -cne (Get-TestOrdinalRuntimeInventorySha256 -Inventory @($Bundle.inventory))) { throw 'The checked-in v3 example inventorySha256 is stale.' }
        }

        { & $assertDirectAnchors $example } | Should Not Throw
        $negative = $example | ConvertTo-Json -Depth 20 | ConvertFrom-Json
        $negative.inventory[0].sha256 = '0' * 64
        { & $assertDirectAnchors $negative } | Should Throw
    }

    # Scenario: The runtime-contract module has a fixed expected platform runtime API surface.
    # Purpose: Keep the runtime bundle validator's API allowlist synchronized with the checked-in manifest.
    It 'UnitT103_keeps_expected_platform_runtime_exports_in_sync_with_the_manifest' {
        $contractModule = Import-Module -Name $script:RuntimeContractModule -PassThru -Force
        $expectedFunctions = & $contractModule { @($script:ExpectedPlatformRuntimeFunctionsToExport) }
        $manifest = Import-PowerShellDataFile -LiteralPath (Join-Path $script:RepositoryRoot 'scripts\platform-runtime.psd1')

        @($expectedFunctions) | Should Be @($manifest.FunctionsToExport)
    }

    # Scenario: Platform metadata, capability declarations, and required runtime inventory are malformed.
    # Purpose: Fail closed on every v3-only contract boundary.
    It 'UnitT86_rejects_invalid_runtime_bundle_v3_fields' {
        $fixture = New-TestRuntimeV3Fixture -Path (Join-Path $TestDrive 'runtime-v3-negative')
        $configuration = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'catalog\examples\ai-instructions-sync-v5.example.json') | ConvertFrom-Json
        $cases = @(
            @{ Mutate={param($x)$x.platform.os='bsd'}; Pattern='platform.os' },
            @{ Mutate={param($x)$x.platform.architecture='riscv64'}; Pattern='platform.architecture' },
            @{ Mutate={param($x)$x.requiredCapabilities=@('unknown')}; Pattern='unknown required capability' },
            @{ Mutate={param($x)$x.requiredCapabilities=@('lock','lock')}; Pattern='duplicate required capability' },
            @{ Mutate={param($x)$x.platformRuntime.apiVersion='1'}; Pattern='apiVersion' },
            @{ Mutate={param($x)$x.inventorySha256=('0' * 64)}; Pattern='digest' },
            @{ Mutate={param($x)$x | Add-Member -NotePropertyName unexpected -NotePropertyValue $true}; Pattern='unsupported property' }
        )
        foreach ($case in $cases) {
            $bundle = $fixture.Bundle | ConvertTo-Json -Depth 20 | ConvertFrom-Json
            & $case.Mutate $bundle
            if ($case.Pattern -cne 'digest') { $bundle.inventorySha256 = Get-AiInstructionsRuntimeInventorySha256V3 -Inventory $bundle.inventory }
            (Get-RuntimeContractError { Assert-AiInstructionsRuntimeBundleV3 -Bundle $bundle -Configuration $configuration -RuntimeRoot $fixture.Root }) | Should Match $case.Pattern
        }
    }

    # Scenario: Installed platform closure, Catalog projections, manifest trust pin, or source fingerprint drifts from the v3 bundle.
    # Purpose: Bind every executable runtime dependency and the selected projection contract before use.
    It 'UnitT87_rejects_runtime_bundle_v3_closure_and_projection_drift' {
        $configuration = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'catalog\examples\ai-instructions-sync-v5.example.json') | ConvertFrom-Json
        $missingFixture = New-TestRuntimeV3Fixture -Path (Join-Path $TestDrive 'runtime-v3-missing-closure')
        Remove-Item -LiteralPath (Join-Path $missingFixture.Root 'platform\Linux.psm1')
        Update-TestRuntimeV3Inventory -Fixture $missingFixture
        (Get-RuntimeContractError { Assert-AiInstructionsRuntimeBundleV3 -Bundle $missingFixture.Bundle -Configuration $configuration -RuntimeRoot $missingFixture.Root }) |
            Should Match 'implementation directory contains missing or extra files'

        $hashFixture = New-TestRuntimeV3Fixture -Path (Join-Path $TestDrive 'runtime-v3-closure-hash')
        @($hashFixture.Bundle.inventory | Where-Object path -eq 'platform/Linux.psm1')[0].sha256 = '0' * 64
        $hashFixture.Bundle.inventorySha256 = Get-AiInstructionsRuntimeInventorySha256V3 -Inventory $hashFixture.Bundle.inventory
        (Get-RuntimeContractError { Assert-AiInstructionsRuntimeBundleV3 -Bundle $hashFixture.Bundle -Configuration $configuration -RuntimeRoot $hashFixture.Root }) |
            Should Match 'inventory'

        $manifestFixture = New-TestRuntimeV3Fixture -Path (Join-Path $TestDrive 'runtime-v3-manifest-hash')
        $manifestFixture.Bundle.platformRuntime.manifestSha256 = '0' * 64
        (Get-RuntimeContractError { Assert-AiInstructionsRuntimeBundleV3 -Bundle $manifestFixture.Bundle -Configuration $configuration -RuntimeRoot $manifestFixture.Root }) |
            Should Match 'manifestSha256'

        $fileListFixture = New-TestRuntimeV3Fixture -Path (Join-Path $TestDrive 'runtime-v3-manifest-file-list')
        $fileListManifestPath = Join-Path $fileListFixture.Root 'platform-runtime.psd1'
        Set-TestTextOccurrence -Path $fileListManifestPath -OldValue "        'platform/Linux.psm1',`n" -NewValue "        `n"
        Update-TestRuntimeV3Inventory -Fixture $fileListFixture
        $fileListFixture.Bundle.platformRuntime.manifestSha256 = Get-TestCanonicalTextSha256 -Path $fileListManifestPath
        (Get-RuntimeContractError { Assert-AiInstructionsRuntimeBundleV3 -Bundle $fileListFixture.Bundle -Configuration $configuration -RuntimeRoot $fileListFixture.Root }) |
            Should Match 'FileList differs'

        $manifestInventoryFixture = New-TestRuntimeV3Fixture -Path (Join-Path $TestDrive 'runtime-v3-manifest-inventory-hash')
        $manifestInventoryPath = Join-Path $manifestInventoryFixture.Root 'platform-runtime.psd1'
        $manifestInventory = Import-PowerShellDataFile -LiteralPath $manifestInventoryPath
        $windowsAdapterEntries = @($manifestInventory.PrivateData.PlatformRuntime.Inventory | Where-Object { [string]$_.Path -ceq 'platform/Windows.psm1' })
        $windowsAdapterEntries.Count | Should Be 1
        Set-TestTextOccurrence `
            -Path $manifestInventoryPath `
            -OldValue ("Sha256 = '" + [string]$windowsAdapterEntries[0].Sha256 + "'") `
            -NewValue ("Sha256 = '" + ('0' * 64) + "'")
        Update-TestRuntimeV3Inventory -Fixture $manifestInventoryFixture
        $manifestInventoryFixture.Bundle.platformRuntime.manifestSha256 = Get-TestCanonicalTextSha256 -Path $manifestInventoryPath
        (Get-RuntimeContractError { Assert-AiInstructionsRuntimeBundleV3 -Bundle $manifestInventoryFixture.Bundle -Configuration $configuration -RuntimeRoot $manifestInventoryFixture.Root }) |
            Should Match 'manifest inventory hash mismatch'

        $manifestApiFixture = New-TestRuntimeV3Fixture -Path (Join-Path $TestDrive 'runtime-v3-manifest-api-version')
        $manifestApiPath = Join-Path $manifestApiFixture.Root 'platform-runtime.psd1'
        Set-TestTextOccurrence -Path $manifestApiPath -OldValue "ApiVersion = '1.0'" -NewValue "ApiVersion = '2.0'"
        Update-TestRuntimeV3Inventory -Fixture $manifestApiFixture
        $manifestApiFixture.Bundle.platformRuntime.manifestSha256 = Get-TestCanonicalTextSha256 -Path $manifestApiPath
        (Get-RuntimeContractError { Assert-AiInstructionsRuntimeBundleV3 -Bundle $manifestApiFixture.Bundle -Configuration $configuration -RuntimeRoot $manifestApiFixture.Root }) |
            Should Match 'ApiVersion does not match'

        $nestedManifestFixture = New-TestRuntimeV3Fixture -Path (Join-Path $TestDrive 'runtime-v3-nested-manifest')
        $nestedManifestDirectory = Join-Path $nestedManifestFixture.Root 'nested'
        New-Item -ItemType Directory -Path $nestedManifestDirectory | Out-Null
        Move-Item -LiteralPath (Join-Path $nestedManifestFixture.Root 'platform-runtime.psd1') -Destination (Join-Path $nestedManifestDirectory 'platform-runtime.psd1')
        Update-TestRuntimeV3Inventory -Fixture $nestedManifestFixture
        (Get-RuntimeContractError { Assert-AiInstructionsRuntimeBundleV3 -Bundle $nestedManifestFixture.Bundle -Configuration $configuration -RuntimeRoot $nestedManifestFixture.Root }) |
            Should Match 'at the runtime root'

        $nestedCatalogFixture = New-TestRuntimeV3Fixture -Path (Join-Path $TestDrive 'runtime-v3-nested-catalog')
        $nestedCatalogDirectory = Join-Path $nestedCatalogFixture.Root 'nested\catalog'
        New-Item -ItemType Directory -Path $nestedCatalogDirectory -Force | Out-Null
        Move-Item -LiteralPath (Join-Path $nestedCatalogFixture.Root 'catalog\skills-catalog.json') -Destination (Join-Path $nestedCatalogDirectory 'skills-catalog.json')
        Update-TestRuntimeV3Inventory -Fixture $nestedCatalogFixture
        (Get-RuntimeContractError { Assert-AiInstructionsRuntimeBundleV3 -Bundle $nestedCatalogFixture.Bundle -Configuration $configuration -RuntimeRoot $nestedCatalogFixture.Root }) |
            Should Match 'fixed Catalog path'

        $catalogV2Fixture = New-TestRuntimeV3Fixture -Path (Join-Path $TestDrive 'runtime-v3-catalog-v2')
        $catalogPath = Join-Path $catalogV2Fixture.Root 'catalog\skills-catalog.json'
        $catalog = Get-Content -Raw -Encoding UTF8 -LiteralPath $catalogPath | ConvertFrom-Json
        $catalog.schemaVersion = 2
        [IO.File]::WriteAllText($catalogPath,($catalog | ConvertTo-Json -Depth 20),[Text.UTF8Encoding]::new($false))
        Update-TestRuntimeV3Inventory -Fixture $catalogV2Fixture
        (Get-RuntimeContractError { Assert-AiInstructionsRuntimeBundleV3 -Bundle $catalogV2Fixture.Bundle -Configuration $configuration -RuntimeRoot $catalogV2Fixture.Root }) |
            Should Match 'Catalog must use schemaVersion 3'

        $catalogProjectionFixture = New-TestRuntimeV3Fixture -Path (Join-Path $TestDrive 'runtime-v3-catalog-projection')
        $catalogProjectionPath = Join-Path $catalogProjectionFixture.Root 'catalog\skills-catalog.json'
        $catalogProjection = Get-Content -Raw -Encoding UTF8 -LiteralPath $catalogProjectionPath | ConvertFrom-Json
        $catalogProjection.projections = @($catalogProjection.projections | Where-Object id -ne 'project-agents')
        [IO.File]::WriteAllText($catalogProjectionPath,($catalogProjection | ConvertTo-Json -Depth 20),[Text.UTF8Encoding]::new($false))
        Update-TestRuntimeV3Inventory -Fixture $catalogProjectionFixture
        (Get-RuntimeContractError { Assert-AiInstructionsRuntimeBundleV3 -Bundle $catalogProjectionFixture.Bundle -Configuration $configuration -RuntimeRoot $catalogProjectionFixture.Root }) |
            Should Match 'projectionContractSha256'

        $catalogMissingSkillsFixture = New-TestRuntimeV3Fixture -Path (Join-Path $TestDrive 'runtime-v3-catalog-missing-skills')
        $catalogMissingSkillsPath = Join-Path $catalogMissingSkillsFixture.Root 'catalog\skills-catalog.json'
        $catalogMissingSkills = Get-Content -Raw -Encoding UTF8 -LiteralPath $catalogMissingSkillsPath | ConvertFrom-Json
        $catalogMissingSkills.PSObject.Properties.Remove('skills')
        [IO.File]::WriteAllText($catalogMissingSkillsPath,($catalogMissingSkills | ConvertTo-Json -Depth 20),[Text.UTF8Encoding]::new($false))
        Update-TestRuntimeV3Inventory -Fixture $catalogMissingSkillsFixture
        (Get-RuntimeContractError { Assert-AiInstructionsRuntimeBundleV3 -Bundle $catalogMissingSkillsFixture.Bundle -Configuration $configuration -RuntimeRoot $catalogMissingSkillsFixture.Root }) |
            Should Match "missing required property 'skills'"

        $catalogUnknownPropertyFixture = New-TestRuntimeV3Fixture -Path (Join-Path $TestDrive 'runtime-v3-catalog-unknown-property')
        $catalogUnknownPropertyPath = Join-Path $catalogUnknownPropertyFixture.Root 'catalog\skills-catalog.json'
        $catalogUnknownProperty = Get-Content -Raw -Encoding UTF8 -LiteralPath $catalogUnknownPropertyPath | ConvertFrom-Json
        $catalogUnknownProperty | Add-Member -NotePropertyName unexpected -NotePropertyValue $true
        [IO.File]::WriteAllText($catalogUnknownPropertyPath,($catalogUnknownProperty | ConvertTo-Json -Depth 20),[Text.UTF8Encoding]::new($false))
        Update-TestRuntimeV3Inventory -Fixture $catalogUnknownPropertyFixture
        (Get-RuntimeContractError { Assert-AiInstructionsRuntimeBundleV3 -Bundle $catalogUnknownPropertyFixture.Bundle -Configuration $configuration -RuntimeRoot $catalogUnknownPropertyFixture.Root }) |
            Should Match "unsupported property 'unexpected'"

        $projectionFixture = New-TestRuntimeV3Fixture -Path (Join-Path $TestDrive 'runtime-v3-projection')
        $projectionFixture.Bundle.projectionContractSha256 = '0' * 64
        (Get-RuntimeContractError { Assert-AiInstructionsRuntimeBundleV3 -Bundle $projectionFixture.Bundle -Configuration $configuration -RuntimeRoot $projectionFixture.Root }) |
            Should Match 'projectionContractSha256'

        $fingerprintFixture = New-TestRuntimeV3Fixture -Path (Join-Path $TestDrive 'runtime-v3-fingerprint')
        $fingerprintFixture.Bundle.platformRuntime.sourceFingerprint = '0' * 64
        (Get-RuntimeContractError { Assert-AiInstructionsRuntimeBundleV3 -Bundle $fingerprintFixture.Bundle -Configuration $configuration -RuntimeRoot $fingerprintFixture.Root }) |
            Should Match 'sourceFingerprint'
    }

    # Scenario: Inventory paths sort differently under culture-sensitive or case-insensitive comparers.
    # Purpose: Keep the v3 digest stable across PowerShell editions, operating systems, and process cultures.
    It 'UnitT100_computes_runtime_bundle_v3_inventory_digest_with_ordinal_path_order' {
        $inventory = @('B','a','a-b','a_b','aB','ab','ä') | ForEach-Object {
            [pscustomobject]@{ path=$_; sha256=(('{0:x2}' -f ([int][char]$_[0])) * 32).Substring(0,64) }
        }
        $expected = Get-TestOrdinalRuntimeInventorySha256 -Inventory $inventory
        $actual = Get-AiInstructionsRuntimeInventorySha256V3 -Inventory $inventory
        $actual | Should Be $expected

        $inventoryPath = Join-Path $TestDrive 'runtime-v3-ordinal-inventory.json'
        $childScriptPath = Join-Path $TestDrive 'runtime-v3-ordinal-child.ps1'
        [IO.File]::WriteAllText($inventoryPath,($inventory | ConvertTo-Json -Depth 5),[Text.UTF8Encoding]::new($false))
        $childScript = @'
param([string] $ModulePath,[string] $InventoryPath)
$ErrorActionPreference = 'Stop'
Import-Module -Name $ModulePath -Force -ErrorAction Stop
$inventory = Get-Content -Raw -Encoding UTF8 -LiteralPath $InventoryPath | ConvertFrom-Json
Get-AiInstructionsRuntimeInventorySha256V3 -Inventory $inventory
'@
        [IO.File]::WriteAllText($childScriptPath,$childScript,[Text.UTF8Encoding]::new($false))

        $isWindowsPlatform = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT
        $comparisonDigests = @()
        if ($isWindowsPlatform -and $null -ne (Get-Command powershell.exe -ErrorAction SilentlyContinue)) {
            $comparisonResult = Invoke-TestRuntimeV3OrdinalChild -Executable 'powershell.exe' -ScriptPath $childScriptPath -ModulePath $script:RuntimeContractModule -InventoryPath $inventoryPath
            $comparisonResult.ExitCode | Should Be 0
            $comparisonResult.StdErr | Should Be ''
            $comparisonResult.StdOut.Trim() | Should Match '^[0-9a-f]{64}$'
            $comparisonResult.StdOut.Trim() | Should Be $actual
            $comparisonDigests += $comparisonResult.StdOut.Trim()
        }
        elseif (-not $isWindowsPlatform -and $null -ne (Get-Command pwsh -ErrorAction SilentlyContinue)) {
            $originalLang = $env:LANG
            $originalLcAll = $env:LC_ALL
            try {
                foreach ($locale in @('C','en_US.UTF-8')) {
                    $env:LANG = $locale
                    $env:LC_ALL = $locale
                    $comparisonResult = Invoke-TestRuntimeV3OrdinalChild -Executable 'pwsh' -ScriptPath $childScriptPath -ModulePath $script:RuntimeContractModule -InventoryPath $inventoryPath
                    $comparisonResult.ExitCode | Should Be 0
                    $comparisonResult.StdErr | Should Be ''
                    $comparisonResult.StdOut.Trim() | Should Match '^[0-9a-f]{64}$'
                    $comparisonResult.StdOut.Trim() | Should Be $actual
                    $comparisonDigests += $comparisonResult.StdOut.Trim()
                }
            }
            finally {
                $env:LANG = $originalLang
                $env:LC_ALL = $originalLcAll
            }
        }
        else {
            $originalCulture = [Threading.Thread]::CurrentThread.CurrentCulture
            try {
                foreach ($culture in @([Globalization.CultureInfo]::GetCultureInfo('tr-TR'),[Globalization.CultureInfo]::GetCultureInfo('zh-TW'),[Globalization.CultureInfo]::InvariantCulture)) {
                    [Threading.Thread]::CurrentThread.CurrentCulture = $culture
                    $comparisonDigests += Get-AiInstructionsRuntimeInventorySha256V3 -Inventory $inventory
                }
            }
            finally { [Threading.Thread]::CurrentThread.CurrentCulture = $originalCulture }
        }
        foreach ($digest in $comparisonDigests) { [string]$digest | Should Be $actual }
    }

    # Scenario: A v3 inventory path contains a digest record delimiter control character.
    # Purpose: Keep JSON Schema and executable validation from accepting ambiguous digest input.
    It 'UnitT101_rejects_runtime_bundle_v3_inventory_control_characters' {
        $fixture = New-TestRuntimeV3Fixture -Path (Join-Path $TestDrive 'runtime-v3-control-character')
        $configuration = New-TestConfigurationDocument -SchemaVersion 4
        $configuration.catalog.ref = $fixture.Bundle.commit
        $schemaPath = Join-Path $script:RepositoryRoot 'catalog\schemas\runtime-bundle-v3.schema.json'

        foreach ($controlCharacter in @("`t","`n","`r")) {
            $bundle = $fixture.Bundle | ConvertTo-Json -Depth 20 | ConvertFrom-Json
            $bundle.inventory[0].path = 'control' + $controlCharacter + 'path'
            $bundle.inventorySha256 = Get-TestOrdinalRuntimeInventorySha256 -Inventory $bundle.inventory

            (Get-RuntimeContractError { Get-AiInstructionsRuntimeInventorySha256V3 -Inventory $bundle.inventory }) |
                Should Match 'control character'
            (Test-Json -Json ($bundle | ConvertTo-Json -Depth 20) -SchemaFile $schemaPath -ErrorAction SilentlyContinue) | Should Be $false
            (Get-RuntimeContractError {
                Assert-AiInstructionsRuntimeBundleV3 -Bundle $bundle -Configuration $configuration -RuntimeRoot $fixture.Root
            }) | Should Match 'control character'
        }
    }

    # Scenario: A platform runtime manifest adds an unused import-time load hook.
    # Purpose: Reject paths that Import-Module could otherwise load outside the authenticated closure.
    It 'UnitT102_rejects_platform_runtime_manifest_loading_fields' {
        $configuration = New-TestConfigurationDocument -SchemaVersion 4
        $cases = @(
            @{ Field = 'ScriptsToProcess'; Value = "@('../evil.ps1')" },
            @{ Field = 'RequiredAssemblies'; Value = "@('C:\x.dll')" }
        )
        foreach ($case in $cases) {
            $fixture = New-TestRuntimeV3Fixture -Path (Join-Path $TestDrive ('runtime-v3-load-field-' + $case.Field))
            $configuration.catalog.ref = $fixture.Bundle.commit
            $manifestPath = Join-Path $fixture.Root 'platform-runtime.psd1'
            $manifestText = [IO.File]::ReadAllText($manifestPath)
            $closingIndex = $manifestText.LastIndexOf("`n}",[StringComparison]::Ordinal)
            if ($closingIndex -lt 0) { throw 'Test fixture manifest has no closing hashtable delimiter.' }
            $manifestText = $manifestText.Insert($closingIndex,"`n    " + $case.Field + ' = ' + $case.Value)
            [IO.File]::WriteAllText($manifestPath,$manifestText,[Text.UTF8Encoding]::new($false))
            Update-TestRuntimeV3Inventory -Fixture $fixture
            $fixture.Bundle.platformRuntime.manifestSha256 = Get-TestCanonicalTextSha256 -Path $manifestPath

            (Get-RuntimeContractError {
                Assert-AiInstructionsRuntimeBundleV3 -Bundle $fixture.Bundle -Configuration $configuration -RuntimeRoot $fixture.Root
            }) | Should Match 'loading field'
        }
    }

    # Scenario: A platform runtime manifest changes its declared module API surface.
    # Purpose: Bind the authenticated manifest to the exact runtime entry point and exported functions.
    It 'UnitT104_rejects_platform_runtime_manifest_api_drift' {
        $cases = @(
            @{ Name = 'root-module'; OldValue = "RootModule = 'platform-runtime.psm1'"; NewValue = "RootModule = 'renamed-runtime.psm1'"; Pattern = 'RootModule' },
            @{ Name = 'function-export'; OldValue = "        'Get-PlatformCapabilities',`n"; NewValue = "        `n"; Pattern = 'FunctionsToExport' }
        )
        foreach ($case in $cases) {
            $fixture = New-TestRuntimeV3Fixture -Path (Join-Path $TestDrive ('runtime-v3-api-' + $case.Name))
            $configuration = New-TestConfigurationDocument -SchemaVersion 4
            $configuration.catalog.ref = $fixture.Bundle.commit
            $manifestPath = Join-Path $fixture.Root 'platform-runtime.psd1'
            Set-TestTextOccurrence -Path $manifestPath -OldValue $case.OldValue -NewValue $case.NewValue
            Update-TestRuntimeV3Inventory -Fixture $fixture
            $fixture.Bundle.platformRuntime.manifestSha256 = Get-TestCanonicalTextSha256 -Path $manifestPath

            (Get-RuntimeContractError {
                Assert-AiInstructionsRuntimeBundleV3 -Bundle $fixture.Bundle -Configuration $configuration -RuntimeRoot $fixture.Root
            }) | Should Match $case.Pattern
        }
    }

    # Scenario: A complete installed v3/v5 runtime predates two additive platform runtime exports in the candidate validator.
    # Purpose: Permit an authenticated historical API subset only when the caller explicitly selects the existing-runtime compatibility gate.
    It 'UnitT104a_accepts_an_authenticated_historical_platform_runtime_api_subset_only_for_existing_runtime_validation' {
        $fixture = New-TestRuntimeV3Fixture -Path (Join-Path $TestDrive 'runtime-v3-historical-api-subset')
        $configuration = New-TestConfigurationDocument -SchemaVersion 5
        $configuration.catalog.ref = $fixture.Bundle.commit
        $manifestPath = Join-Path $fixture.Root 'platform-runtime.psd1'
        foreach ($functionName in @('Confirm-PlatformDirectoryDurability','Assert-PlatformPowerShellRuntime')) {
            Set-TestTextOccurrence -Path $manifestPath -OldValue ("        '$functionName',`n") -NewValue "        `n"
        }
        Update-TestRuntimeV3Inventory -Fixture $fixture
        $fixture.Bundle.platformRuntime.manifestSha256 = Get-TestCanonicalTextSha256 -Path $manifestPath

        { Assert-AiInstructionsRuntimeBundleV3 -Bundle $fixture.Bundle -Configuration $configuration -RuntimeRoot $fixture.Root -AllowHistoricalPlatformRuntimeApi | Out-Null } |
            Should Not Throw
        (Get-RuntimeContractError {
            Assert-AiInstructionsRuntimeBundleV3 -Bundle $fixture.Bundle -Configuration $configuration -RuntimeRoot $fixture.Root
        }) | Should Match 'FunctionsToExport'
    }

    # Scenario: An existing-runtime compatibility gate sees an unknown, duplicate, or non-string platform export.
    # Purpose: Keep the historical API exception fail closed for every shape except a unique string subset of the candidate API.
    It 'UnitT104b_rejects_invalid_historical_platform_runtime_api_subsets' {
        $cases = @(
            @{ Name='unknown'; OldValue="        'Get-PlatformCapabilities',`n"; NewValue="        'Invoke-UnknownPlatformApi',`n" },
            @{ Name='duplicate'; OldValue="        'Get-PlatformCapabilities',`n"; NewValue="        'Get-PlatformCapabilities',`n        'Get-PlatformCapabilities',`n" },
            @{ Name='non-string'; OldValue="        'Get-PlatformCapabilities',`n"; NewValue="        42,`n" }
        )
        foreach ($case in $cases) {
            $fixture = New-TestRuntimeV3Fixture -Path (Join-Path $TestDrive ('runtime-v3-historical-api-' + $case.Name))
            $configuration = New-TestConfigurationDocument -SchemaVersion 5
            $configuration.catalog.ref = $fixture.Bundle.commit
            $manifestPath = Join-Path $fixture.Root 'platform-runtime.psd1'
            Set-TestTextOccurrence -Path $manifestPath -OldValue $case.OldValue -NewValue $case.NewValue
            Update-TestRuntimeV3Inventory -Fixture $fixture
            $fixture.Bundle.platformRuntime.manifestSha256 = Get-TestCanonicalTextSha256 -Path $manifestPath

            (Get-RuntimeContractError {
                Assert-AiInstructionsRuntimeBundleV3 -Bundle $fixture.Bundle -Configuration $configuration -RuntimeRoot $fixture.Root -AllowHistoricalPlatformRuntimeApi
            }) | Should Match 'FunctionsToExport'
        }
    }

    # Scenario: A v5 selection names a known projection absent from the installed Catalog.
    # Purpose: Prevent projection-aware installation from accepting a selection its authenticated Catalog cannot provide.
    It 'UnitT105_rejects_v5_projection_not_declared_by_the_installed_catalog' {
        $fixture = New-TestRuntimeV3Fixture -Path (Join-Path $TestDrive 'runtime-v3-v5-undeclared-projection')
        $configuration = New-TestConfigurationDocument -SchemaVersion 5
        $configuration.catalog.ref = $fixture.Bundle.commit
        $catalogPath = Join-Path $fixture.Root 'catalog\skills-catalog.json'
        $catalog = Get-Content -Raw -Encoding UTF8 -LiteralPath $catalogPath | ConvertFrom-Json
        $catalog.projections = @($catalog.projections | Where-Object { $_.id -ceq 'user-agents' })
        [IO.File]::WriteAllText($catalogPath,($catalog | ConvertTo-Json -Depth 20),[Text.UTF8Encoding]::new($false))
        Update-TestRuntimeV3Inventory -Fixture $fixture
        Update-TestRuntimeV3ProjectionContract -Fixture $fixture

        (Get-RuntimeContractError {
            Assert-AiInstructionsRuntimeBundleV3 -Bundle $fixture.Bundle -Configuration $configuration -RuntimeRoot $fixture.Root
        }) | Should Match "user-claude.*not declared by the installed catalog"
    }

    # Scenario: The checked-in durable install journal is consumed by both executable and portable validators.
    # Purpose: Keep the v1 example, reader, and JSON Schema on one contract before a writer is connected.
    It 'UnitT106_validates_the_install_journal_v1_example_with_reader_and_schema' {
        if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'UnitT106 requires PowerShell 7 because Test-Json is unavailable in Windows PowerShell 5.1.' }
        $examplePath = Join-Path $script:RepositoryRoot 'catalog\examples\ai-instructions-install-journal-v1.example.json'
        $schemaPath = Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-install-journal-v1.schema.json'
        $json = Get-Content -Raw -Encoding UTF8 -LiteralPath $examplePath

        { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json | Out-Null } | Should Not Throw
        (Test-Json -Json $json -SchemaFile $schemaPath) | Should Be $true
    }

    # Scenario: Individually malformed journal fields are presented to the executable and portable contracts.
    # Purpose: Keep all JSON-Schema-expressible v1 invariants aligned with the exact reader.
    It 'UnitT107_rejects_schema_invalid_install_journal_fields_in_both_validators' {
        if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'UnitT107 requires PowerShell 7 because Test-Json is unavailable in Windows PowerShell 5.1.' }
        $schemaPath = Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-install-journal-v1.schema.json'
        $cases = @(
            @{ Name='unknown-version'; Change={ param($j) $j.schemaVersion=2 }; Pattern='schema version' },
            @{ Name='extra-property'; Change={ param($j) $j | Add-Member -NotePropertyName unexpected -NotePropertyValue $true }; Pattern='unsupported property' },
            @{ Name='missing-property'; Change={ param($j) $j.PSObject.Properties.Remove('kind') }; Pattern="missing 'kind'" },
            @{ Name='parent-segment'; Change={ param($j) $j.operations[1].targetRelativePath='runtime/../outside' }; Pattern='targetRelativePath' },
            @{ Name='backslash'; Change={ param($j) $j.operations[1].targetRelativePath='runtime\\outside' }; Pattern='targetRelativePath' },
            @{ Name='absolute'; Change={ param($j) $j.operations[1].targetRelativePath='/runtime/outside' }; Pattern='targetRelativePath' },
            @{ Name='control'; Change={ param($j) $j.operations[1].targetRelativePath="runtime/$([char]1)outside" }; Pattern='targetRelativePath' },
            @{ Name='absent-with-hash'; Change={ param($j) $j.operations[1].original.sha256='6' * 64 }; Pattern='must be null' },
            @{ Name='create-original-exists'; Change={ param($j) $j.operations[1].original.exists=$true; $j.operations[1].original.sha256='6' * 64; $j.operations[1].original.length=1; $j.operations[1].original.identity=$j.operations[0].original.identity; $j.operations[1].backupLeaf='created.backup'; $j.operations[1].permissions=$j.operations[0].permissions }; Pattern='create-file' },
            @{ Name='missing-backup'; Change={ param($j) $j.operations[0].backupLeaf=$null }; Pattern='backupLeaf' },
            @{ Name='committed-pending'; Change={ param($j) $j.phase='committed'; $j.operations[0].state='pending'; $j.operations[1].state='applied' }; Pattern='committed' }
        )
        foreach ($case in $cases) {
            $journal = Get-TestInstallJournalV1
            & $case.Change $journal
            (Get-RuntimeContractError { Assert-AiInstructionsInstallJournalV1 -Journal $journal }) | Should Match $case.Pattern
            $json = $journal | ConvertTo-Json -Depth 20
            (Test-Json -Json $json -SchemaFile $schemaPath -ErrorAction SilentlyContinue) | Should Be $false
        }
    }

    # Scenario: Array-wide invariants and terminal state consistency reach the executable reader.
    # Purpose: Make it fail closed on sequence gaps, portable-normalized duplicate paths, and phase/state drift.
    It 'UnitT108_rejects_install_journal_cross_operation_and_phase_inconsistency' {
        $journal = Get-TestInstallJournalV1
        $journal.operations[1].sequence = 3
        (Get-RuntimeContractError { Assert-AiInstructionsInstallJournalV1 -Journal $journal }) | Should Match 'continuous sequence'

        $journal = Get-TestInstallJournalV1
        $journal.operations[1].targetRelativePath = $journal.operations[0].targetRelativePath
        (Get-RuntimeContractError { Assert-AiInstructionsInstallJournalV1 -Journal $journal }) | Should Match 'duplicates'

        $journal = Get-TestInstallJournalV1
        $journal.phase = 'committed'
        $journal.operations[0].state = 'pending'
        $journal.operations[1].state = 'applied'
        (Get-RuntimeContractError { Assert-AiInstructionsInstallJournalV1 -Journal $journal }) | Should Match 'sequence 1.state.*committed'
    }

    # Scenario: An ambiguous JSON object repeats a key that ConvertFrom-Json could otherwise collapse.
    # Purpose: Reject duplicate keys before object conversion and exact-property validation.
    It 'UnitT109_rejects_duplicate_install_journal_json_keys' {
        $json = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'catalog\examples\ai-instructions-install-journal-v1.example.json')
        $json = $json.Replace('"schemaVersion": 1,','"schemaVersion": 1, "schemaVersion": 1,')
        (Get-RuntimeContractError { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json }) | Should Match 'duplicate key.*schemaVersion'
    }

    # Scenario: A completed or fully applied transaction is observed after process restart.
    # Purpose: Distinguish terminal no-op, terminal drift refusal, and the sole commit case.
    It 'UnitT110_decides_none_refuse_and_commit_for_terminal_install_journals' {
        $journal = Get-TestInstallJournalV1
        $journal.phase = 'committed'
        foreach ($operation in $journal.operations) { $operation.state = 'applied' }
        $observations = @{
            1 = New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].applied
            2 = New-TestInstallObservation -Operation $journal.operations[1] -State $journal.operations[1].applied
        }
        $decision = Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $observations
        $decision.action | Should Be 'none'

        $observations[2] = New-TestInstallObservation -Operation $journal.operations[1] -State $journal.operations[1].original
        $decision = Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $observations
        $decision.action | Should Be 'refuse'

        $journal.phase = 'applied'
        $observations[2] = New-TestInstallObservation -Operation $journal.operations[1] -State $journal.operations[1].applied
        $decision = Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $observations
        $decision.action | Should Be 'commit'
        (@($decision.operations.action) -join ',') | Should Be 'keep,keep'
    }

    # Scenario: An interrupted applying phase contains one applied replacement and one untouched create operation.
    # Purpose: Roll back only the applied state and never roll forward pending work.
    It 'UnitT111_rolls_back_mixed_original_and_applied_observations' {
        $journal = Get-TestInstallJournalV1
        $observations = @{
            1 = New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].applied
            2 = New-TestInstallObservation -Operation $journal.operations[1] -State $journal.operations[1].original
        }
        $decision = Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $observations
        $decision.action | Should Be 'roll-back'
        $decision.operations[0].action | Should Be 'restore-original'
        $decision.operations[1].action | Should Be 'none'

        $observations[1] = New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].original
        $observations[2] = New-TestInstallObservation -Operation $journal.operations[1] -State $journal.operations[1].applied
        $decision = Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $observations
        $decision.action | Should Be 'roll-back'
        $decision.operations[1].action | Should Be 'remove-applied'
    }

    # Scenario: Recovery lacks a required backup or sees content matching neither recorded state.
    # Purpose: Preserve external changes and refuse rollback without the evidence needed to restore ownership.
    It 'UnitT112_refuses_install_recovery_without_backup_or_after_external_change' {
        $journal = Get-TestInstallJournalV1
        $observations = @{
            1 = New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].applied -Backup $null
            2 = New-TestInstallObservation -Operation $journal.operations[1] -State $journal.operations[1].original
        }
        $decision = Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $observations
        $decision.action | Should Be 'refuse'
        ($decision.reasons -join ' ') | Should Match 'sequence 1.*backup'

        $observations[1] = New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].applied
        $observations[1].sha256 = '9' * 64
        $decision = Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $observations
        $decision.action | Should Be 'refuse'
        ($decision.reasons -join ' ') | Should Match 'sequence 1.*external change'
        (@($decision.operations.action) -join ',') | Should Be 'keep,keep'
    }

    # Scenario: Observation keys omit or add an operation sequence.
    # Purpose: Require one observation for every journal operation before making a recovery decision.
    It 'UnitT113_rejects_missing_and_extra_install_recovery_observations' {
        $journal = Get-TestInstallJournalV1
        $missing = @{ 1 = New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].original }
        (Get-RuntimeContractError { Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $missing }) | Should Match 'one-to-one'

        $extra = @{
            1 = New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].original
            2 = New-TestInstallObservation -Operation $journal.operations[1] -State $journal.operations[1].original
            3 = New-TestInstallObservation -Operation $journal.operations[1] -State $journal.operations[1].original
        }
        (Get-RuntimeContractError { Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $extra }) | Should Match 'one-to-one'
    }

    # Scenario: A caller creates a v1 journal without supplying an identifier.
    # Purpose: Return an ordered, fully validated contract object with a generated transaction ID.
    It 'UnitT114_constructs_and_validates_an_install_journal_v1' {
        $source = Get-TestInstallJournalV1
        $journal = New-AiInstructionsInstallJournalV1 `
            -CreatedAtUtc $source.createdAtUtc `
            -OwnerComponent $source.owner.component `
            -OwnerProcessId $source.owner.processId `
            -OwnerProcessStartIdentity $source.owner.processStartIdentity `
            -PlatformOs $source.platform.os `
            -PlatformArchitecture $source.platform.architecture `
            -LockPrimitive $source.lock.primitive `
            -LockLeaf $source.lock.leaf `
            -CandidateBundleSha256 $source.generation.candidateBundleSha256 `
            -Phase $source.phase `
            -Operations $source.operations
        $journal.transactionId | Should Match '^[0-9a-f]{32}$'
        $journal.generation.previousBundleSha256 | Should Be $null
        $journal.operations[0].backupIdentity.fileId | Should Be '0000ABCD:00001233'
        $journal.operations[1].backupIdentity | Should Be $null
        (@($journal.PSObject.Properties.Name) -join ',') | Should Be 'schemaVersion,kind,transactionId,createdAtUtc,owner,platform,lock,generation,phase,operations'
    }

    # Scenario: PowerShell 7.5 would normally coerce an ISO 8601 JSON value to DateTime.
    # Purpose: Keep the durable journal reader's timestamp contract byte-for-value string based on every supported PowerShell.
    It 'UnitT115_preserves_install_journal_created_at_as_a_string' {
        $json = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'catalog\examples\ai-instructions-install-journal-v1.example.json')
        $journal = ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json
        ($journal.createdAtUtc -is [string]) | Should Be $true
        $journal.createdAtUtc | Should Be '2026-11-05T01:02:03.0000000Z'
    }

    # Scenario: A deleted target is recreated with the recorded bytes but a different file identity.
    # Purpose: Preserve the external replacement instead of treating it as transaction-owned applied state.
    It 'UnitT116_refuses_same_bytes_with_a_different_file_identity' {
        $journal = Get-TestInstallJournalV1
        $observations = @{
            1 = New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].applied
            2 = New-TestInstallObservation -Operation $journal.operations[1] -State $journal.operations[1].original
        }
        $observations[1].identity = [pscustomobject]@{
            kind = $observations[1].identity.kind
            device = $observations[1].identity.device
            fileId = '0000ABCD:99999999'
        }

        $decision = Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $observations
        $decision.action | Should Be 'refuse'
        ($decision.reasons -join ' ') | Should Match 'sequence 1.*external change'
    }

    # Scenario: D7 pending work omits the identity of the already staged publication object.
    # Purpose: Reject a first journal that lacks the durable identity preserved by stage rename.
    It 'UnitT117_rejects_pending_stage_rename_without_applied_identity' {
        if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'UnitT117 requires PowerShell 7 because Test-Json is unavailable in Windows PowerShell 5.1.' }
        $schemaPath = Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-install-journal-v1.schema.json'
        $journal = Get-TestInstallJournalV1
        $journal.operations[1].state = 'pending'
        $journal.operations[1].applied.identity = $null
        $json = $journal | ConvertTo-Json -Depth 20

        (Get-RuntimeContractError { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json }) | Should Match 'sequence 2.applied.identity.*must not be null'
        (Test-Json -Json $json -SchemaFile $schemaPath -ErrorAction SilentlyContinue) | Should Be $false
    }

    # Scenario: Recovery can read bytes but cannot obtain the live file ID.
    # Purpose: Fail closed before making any ownership decision about an existing target.
    It 'UnitT118_rejects_an_existing_observation_without_identity' {
        $journal = Get-TestInstallJournalV1
        $observations = @{
            1 = New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].applied
            2 = New-TestInstallObservation -Operation $journal.operations[1] -State $journal.operations[1].original
        }
        $observations[1].identity = $null
        (Get-RuntimeContractError { Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $observations }) | Should Match 'sequence 1.identity.*must not be null'
    }

    # Scenario: File-state identities violate presence, publication-state, or platform invariants one at a time.
    # Purpose: Keep executable and portable identity contracts aligned.
    It 'UnitT119_rejects_invalid_install_journal_file_state_identities' {
        if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'UnitT119 requires PowerShell 7 because Test-Json is unavailable in Windows PowerShell 5.1.' }
        $schemaPath = Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-install-journal-v1.schema.json'
        $cases = @(
            @{ Change={ param($j) $j.operations[0].original.identity=$null }; Pattern='original.identity.*must not be null' },
            @{ Change={ param($j) $j.operations[1].applied.identity=$null }; Pattern='applied.identity.*must not be null' },
            @{ Change={ param($j) $j.operations[0].original.identity.kind='unix-device-inode' }; Pattern='original.identity.kind.*journal platform' }
        )
        foreach ($case in $cases) {
            $journal = Get-TestInstallJournalV1
            & $case.Change $journal
            (Get-RuntimeContractError { Assert-AiInstructionsInstallJournalV1 -Journal $journal }) | Should Match $case.Pattern
            $json = $journal | ConvertTo-Json -Depth 20
            (Test-Json -Json $json -SchemaFile $schemaPath -ErrorAction SilentlyContinue) | Should Be $false
        }
    }

    # Scenario: Portable journal names can alias on Windows or after Unicode normalization.
    # Purpose: Reject ambiguous target and temporary names on every platform while keeping schema/reader duties explicit.
    It 'UnitT120_rejects_portable_path_aliases_and_windows_unsafe_names' {
        if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'UnitT120 requires PowerShell 7 because Test-Json is unavailable in Windows PowerShell 5.1.' }
        $schemaPath = Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-install-journal-v1.schema.json'
        $combiningAcute = [char]0x0301
        $precomposedEAcute = [char]0x00e9
        $cases = @(
            @{ Change={ param($j) $j.operations[0].targetRelativePath='runtime/File'; $j.operations[1].targetRelativePath='runtime/file' }; Pattern='duplicates another target path'; SchemaInvalid=$false },
            @{ Change={ param($j) $j.operations[1].targetRelativePath='runtime/file:stream' }; Pattern='targetRelativePath'; SchemaInvalid=$true },
            @{ Change={ param($j) $j.operations[1].targetRelativePath='runtime/nul.txt' }; Pattern='reserved device name'; SchemaInvalid=$false },
            @{ Change={ param($j) $j.operations[1].targetRelativePath='runtime/file.' }; Pattern='targetRelativePath'; SchemaInvalid=$true },
            @{ Change={ param($j) $j.operations[1].targetRelativePath='runtime/file ' }; Pattern='targetRelativePath'; SchemaInvalid=$true },
            @{ Change={ param($j) $j.operations[1].stageLeaf=$j.operations[0].backupLeaf.ToUpperInvariant() }; Pattern='stageLeaf and backupLeaf.*unique'; SchemaInvalid=$false },
            @{ Change={ param($j) $j.operations[0].targetRelativePath="runtime/caf$precomposedEAcute"; $j.operations[1].targetRelativePath="runtime/cafe$combiningAcute" }; Pattern='duplicates another target path'; SchemaInvalid=$false }
        )
        foreach ($case in $cases) {
            $journal = Get-TestInstallJournalV1
            & $case.Change $journal
            (Get-RuntimeContractError { Assert-AiInstructionsInstallJournalV1 -Journal $journal }) | Should Match $case.Pattern
            if ($case.SchemaInvalid) {
                $json = $journal | ConvertTo-Json -Depth 20
                (Test-Json -Json $json -SchemaFile $schemaPath -ErrorAction SilentlyContinue) | Should Be $false
            }
        }
    }

    # Scenario: A one-operation journal has exactly one keyed observation after restart.
    # Purpose: Preserve array shape when PowerShell collapses a single observation property to a scalar.
    It 'UnitT121_decides_recovery_for_a_single_operation_and_single_observation' {
        $journal = Get-TestInstallJournalV1
        $journal.operations = @($journal.operations[0])
        $observations = @{
            1 = New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].applied
        }

        { Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $observations | Out-Null } | Should Not Throw
        $decision = Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $observations
        @($decision.operations).Count | Should Be 1
    }

    # Scenario: A journal uses the lock primitive implemented by a different platform runtime.
    # Purpose: Keep platform-runtime capability evidence, the constructor parameter, reader, and portable schema on the same names and OS binding.
    It 'UnitT122_rejects_install_journal_lock_primitives_for_the_wrong_platform' {
        if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'UnitT122 requires PowerShell 7 because Test-Json is unavailable in Windows PowerShell 5.1.' }
        $schemaPath = Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-install-journal-v1.schema.json'
        $validateSet = (Get-Command New-AiInstructionsInstallJournalV1).Parameters['LockPrimitive'].Attributes |
            Where-Object { $_ -is [Management.Automation.ValidateSetAttribute] }
        (@($validateSet.ValidValues) -join ',') | Should Be 'windows-fileshare,flock'
        $cases = @(
            @{ Journal=(Get-TestInstallJournalV1); Primitive='flock'; Expected='windows-fileshare' },
            @{ Journal=(Get-TestLinuxInstallJournalV1); Primitive='windows-fileshare'; Expected='flock' }
        )
        foreach ($case in $cases) {
            $case.Journal.lock.primitive = $case.Primitive
            $json = $case.Journal | ConvertTo-Json -Depth 20
            (Get-RuntimeContractError { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json }) | Should Match "lock.primitive must be $($case.Expected)"
            (Test-Json -Json $json -SchemaFile $schemaPath -ErrorAction SilentlyContinue) | Should Be $false
        }
    }

    # Scenario: A lock filename is valid on one host but unsafe or ambiguous on Windows.
    # Purpose: Apply the same portable leaf contract to lock, stage, and backup names without adding lock to temporary-name uniqueness.
    It 'UnitT123_rejects_nonportable_install_journal_lock_leaves' {
        if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'UnitT123 requires PowerShell 7 because Test-Json is unavailable in Windows PowerShell 5.1.' }
        $schemaPath = Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-install-journal-v1.schema.json'
        $cases = @(
            @{ Leaf='NUL'; Pattern='reserved device name'; SchemaValid=$true },
            @{ Leaf='a:b'; Pattern='portable single filename'; SchemaValid=$false },
            @{ Leaf='lock.'; Pattern='portable single filename'; SchemaValid=$false }
        )
        foreach ($case in $cases) {
            $journal = Get-TestInstallJournalV1
            $journal.lock.leaf = $case.Leaf
            $json = $journal | ConvertTo-Json -Depth 20
            (Get-RuntimeContractError { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json }) | Should Match $case.Pattern
            (Test-Json -Json $json -SchemaFile $schemaPath -ErrorAction SilentlyContinue) | Should Be $case.SchemaValid
        }
    }

    # Scenario: A permissions snapshot is valid in shape but cannot be restored by the journal platform adapter.
    # Purpose: Reject cross-platform permission kinds in both the strict reader and JSON Schema.
    It 'UnitT124_rejects_install_journal_permission_kinds_for_the_wrong_platform' {
        if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'UnitT124 requires PowerShell 7 because Test-Json is unavailable in Windows PowerShell 5.1.' }
        $schemaPath = Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-install-journal-v1.schema.json'
        $windowsJournal = Get-TestInstallJournalV1
        $windowsJournal.operations[0].permissions = [pscustomobject]@{ kind='unix-mode'; mode='0644'; uid=1000; gid=1000 }
        $linuxJournal = Get-TestLinuxInstallJournalV1
        $linuxJournal.operations[0].permissions = [pscustomobject]@{ kind='windows-sddl'; sddl='D:PAI(A;;FA;;;SY)'; readOnly=$false }
        $cases = @(
            @{ Journal=$windowsJournal; Expected='windows-sddl' },
            @{ Journal=$linuxJournal; Expected='unix-mode' }
        )
        foreach ($case in $cases) {
            $json = $case.Journal | ConvertTo-Json -Depth 20
            (Get-RuntimeContractError { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json }) | Should Match "permissions.kind must be $($case.Expected)"
            (Test-Json -Json $json -SchemaFile $schemaPath -ErrorAction SilentlyContinue) | Should Be $false
        }
    }

    # Scenario: Windows superscript-digit device aliases appear in a target segment or temporary leaf.
    # Purpose: Treat the documented COM/LPT aliases as reserved on every journal platform without embedding non-ASCII source characters.
    It 'UnitT125_rejects_superscript_windows_device_aliases_in_journal_names' {
        if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'UnitT125 requires PowerShell 7 because Test-Json is unavailable in Windows PowerShell 5.1.' }
        $schemaPath = Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-install-journal-v1.schema.json'
        $superscriptOne = [char]0x00B9
        $superscriptTwo = [char]0x00B2
        $cases = @(
            @{ Change={ param($j) $j.operations[1].targetRelativePath="runtime/COM$superscriptOne.txt" }; Pattern='targetRelativePath contains a Windows reserved device name' },
            @{ Change={ param($j) $j.operations[1].stageLeaf="LPT$superscriptTwo.stage" }; Pattern='stageLeaf must not use a Windows reserved device name' }
        )
        foreach ($case in $cases) {
            $journal = Get-TestInstallJournalV1
            & $case.Change $journal
            $json = $journal | ConvertTo-Json -Depth 20
            (Get-RuntimeContractError { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json }) | Should Match $case.Pattern
            (Test-Json -Json $json -SchemaFile $schemaPath -ErrorAction SilentlyContinue) | Should Be $true
        }
    }

    # Scenario: A write operation can restore original content but omits its original permissions snapshot.
    # Purpose: Refuse rollback evidence that cannot prove restoration of the original access policy.
    It 'UnitT126_rejects_write_file_without_original_permissions' {
        if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'UnitT126 requires PowerShell 7 because Test-Json is unavailable in Windows PowerShell 5.1.' }
        $schemaPath = Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-install-journal-v1.schema.json'
        $journal = Get-TestInstallJournalV1
        $journal.operations[0].permissions = $null
        $json = $journal | ConvertTo-Json -Depth 20

        (Get-RuntimeContractError { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json }) | Should Match 'sequence 1.permissions.*must not be null'
        (Test-Json -Json $json -SchemaFile $schemaPath -ErrorAction SilentlyContinue) | Should Be $false
    }

    # Scenario: A remove operation preserves a backup but omits its original permissions snapshot.
    # Purpose: Require access-policy evidence for every operation whose original target existed.
    It 'UnitT127_rejects_remove_file_without_original_permissions' {
        if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'UnitT127 requires PowerShell 7 because Test-Json is unavailable in Windows PowerShell 5.1.' }
        $schemaPath = Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-install-journal-v1.schema.json'
        $journal = Get-TestInstallJournalV1
        $journal.operations[0].kind = 'remove-file'
        $journal.operations[0].method = 'tombstone-rename'
        $journal.operations[0].stageLeaf = $null
        $journal.operations[0].backupIdentity = $journal.operations[0].original.identity
        $journal.operations[0].applied.exists = $false
        $journal.operations[0].applied.sha256 = $null
        $journal.operations[0].applied.length = $null
        $journal.operations[0].applied.identity = $null
        $journal.operations[0].permissions = $null
        $json = $journal | ConvertTo-Json -Depth 20

        (Get-RuntimeContractError { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json }) | Should Match 'sequence 1.permissions.*must not be null'
        (Test-Json -Json $json -SchemaFile $schemaPath -ErrorAction SilentlyContinue) | Should Be $false
    }

    # Scenario: A create operation has no original filesystem object or access policy to restore.
    # Purpose: Preserve null permissions as a valid representation for create-file operations.
    It 'UnitT128_accepts_create_file_without_original_permissions' {
        if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'UnitT128 requires PowerShell 7 because Test-Json is unavailable in Windows PowerShell 5.1.' }
        $schemaPath = Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-install-journal-v1.schema.json'
        $journal = Get-TestInstallJournalV1
        $json = $journal | ConvertTo-Json -Depth 20

        { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json | Out-Null } | Should Not Throw
        (Test-Json -Json $json -SchemaFile $schemaPath -ErrorAction SilentlyContinue) | Should Be $true
    }

    # Scenario: A Windows write operation claims the removed in-place publication method.
    # Purpose: Keep journal v1 publication atomic on every platform by rejecting methods outside the closed enum.
    It 'UnitT129_rejects_windows_in_place_write_as_an_unknown_method' {
        if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'UnitT129 requires PowerShell 7 because Test-Json is unavailable in Windows PowerShell 5.1.' }
        $schemaPath = Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-install-journal-v1.schema.json'
        $journal = Get-TestInstallJournalV1
        $journal.operations[0].method = 'in-place'
        $journal.operations[0].stageLeaf = $null
        $json = $journal | ConvertTo-Json -Depth 20

        (Get-RuntimeContractError { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json }) | Should Match 'sequence 1.method is invalid'
        (Test-Json -Json $json -SchemaFile $schemaPath -ErrorAction SilentlyContinue) | Should Be $false
    }

    # Scenario: A stage-rename write operation omits its stage object after publication.
    # Purpose: Keep stage reopening, verification, and cleanup possible in every operation state.
    It 'UnitT130_rejects_stage_rename_write_without_stage_leaf' {
        if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'UnitT130 requires PowerShell 7 because Test-Json is unavailable in Windows PowerShell 5.1.' }
        $schemaPath = Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-install-journal-v1.schema.json'
        $journal = Get-TestInstallJournalV1
        $journal.operations[0].stageLeaf = $null
        $json = $journal | ConvertTo-Json -Depth 20

        (Get-RuntimeContractError { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json }) | Should Match 'sequence 1.stageLeaf.*method is stage-rename'
        (Test-Json -Json $json -SchemaFile $schemaPath -ErrorAction SilentlyContinue) | Should Be $false
    }

    # Scenario: A create operation claims the removal-only tombstone-rename method.
    # Purpose: Require create publication to use stage-and-rename with durable stage evidence.
    It 'UnitT131_rejects_tombstone_rename_for_create_file' {
        if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'UnitT131 requires PowerShell 7 because Test-Json is unavailable in Windows PowerShell 5.1.' }
        $schemaPath = Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-install-journal-v1.schema.json'
        $journal = Get-TestInstallJournalV1
        $journal.operations[1].method = 'tombstone-rename'
        $journal.operations[1].stageLeaf = $null
        $json = $journal | ConvertTo-Json -Depth 20

        (Get-RuntimeContractError { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json }) | Should Match 'sequence 2.method.*stage-rename for create-file'
        (Test-Json -Json $json -SchemaFile $schemaPath -ErrorAction SilentlyContinue) | Should Be $false
    }

    # Scenario: A directory swap claims the removal-only tombstone-rename method.
    # Purpose: Require directory replacement to retain its stage-and-rename recovery evidence.
    It 'UnitT132_rejects_tombstone_rename_for_swap_directory' {
        if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'UnitT132 requires PowerShell 7 because Test-Json is unavailable in Windows PowerShell 5.1.' }
        $schemaPath = Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-install-journal-v1.schema.json'
        $journal = Get-TestInstallJournalV1
        $journal.operations[0].kind = 'swap-directory'
        $journal.operations[0].method = 'tombstone-rename'
        $journal.operations[0].stageLeaf = $null
        $json = $journal | ConvertTo-Json -Depth 20

        (Get-RuntimeContractError { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json }) | Should Match 'sequence 1.method.*stage-rename for swap-directory'
        (Test-Json -Json $json -SchemaFile $schemaPath -ErrorAction SilentlyContinue) | Should Be $false
    }

    # Scenario: A file removal claims a stage-and-rename publication method.
    # Purpose: Bind remove-file recovery to a same-identity tombstone rename plus backup restoration.
    It 'UnitT133_rejects_stage_rename_remove_file' {
        if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'UnitT133 requires PowerShell 7 because Test-Json is unavailable in Windows PowerShell 5.1.' }
        $schemaPath = Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-install-journal-v1.schema.json'
        $journal = Get-TestInstallJournalV1
        $journal.operations[0].kind = 'remove-file'
        $journal.operations[0].applied.exists = $false
        $journal.operations[0].applied.sha256 = $null
        $journal.operations[0].applied.length = $null
        $journal.operations[0].applied.identity = $null
        $json = $journal | ConvertTo-Json -Depth 20

        (Get-RuntimeContractError { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json }) | Should Match 'sequence 1.method.*tombstone-rename for remove-file'
        (Test-Json -Json $json -SchemaFile $schemaPath -ErrorAction SilentlyContinue) | Should Be $false
    }

    # Scenario: A tombstone removal claims that a distinct stage object was published.
    # Purpose: Keep removal state aligned with a method that never creates a stage object.
    It 'UnitT134_rejects_staged_state_for_tombstone_rename_method' {
        if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'UnitT134 requires PowerShell 7 because Test-Json is unavailable in Windows PowerShell 5.1.' }
        $schemaPath = Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-install-journal-v1.schema.json'
        $journal = Get-TestInstallJournalV1
        $journal.operations[0].kind = 'remove-file'
        $journal.operations[0].method = 'tombstone-rename'
        $journal.operations[0].stageLeaf = $null
        $journal.operations[0].backupIdentity = $journal.operations[0].original.identity
        $journal.operations[0].state = 'staged'
        $journal.operations[0].applied.exists = $false
        $journal.operations[0].applied.sha256 = $null
        $journal.operations[0].applied.length = $null
        $journal.operations[0].applied.identity = $null
        $json = $journal | ConvertTo-Json -Depth 20

        (Get-RuntimeContractError { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json }) | Should Match 'sequence 1.method tombstone-rename.*state staged'
        (Test-Json -Json $json -SchemaFile $schemaPath -ErrorAction SilentlyContinue) | Should Be $false
    }

    # Scenario: An operation omits the publication method entirely.
    # Purpose: Refuse ambiguous recovery records in the reader, constructor validator, and schema.
    It 'UnitT135_rejects_install_journal_operation_without_method' {
        if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'UnitT135 requires PowerShell 7 because Test-Json is unavailable in Windows PowerShell 5.1.' }
        $schemaPath = Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-install-journal-v1.schema.json'
        $journal = Get-TestInstallJournalV1
        $journal.operations[0].PSObject.Properties.Remove('method')
        $json = $journal | ConvertTo-Json -Depth 20

        (Get-RuntimeContractError { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json }) | Should Match "sequence 1 is missing 'method'"
        (Test-Json -Json $json -SchemaFile $schemaPath -ErrorAction SilentlyContinue) | Should Be $false
    }

    # Scenario: Every platform-runtime reserved alias is used in a target segment or journal leaf.
    # Purpose: Keep target, stage, backup, and lock checks aligned with the Windows native runtime.
    It 'UnitT136_rejects_platform_runtime_reserved_names_in_all_journal_name_positions' {
        if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'UnitT136 requires PowerShell 7 because Test-Json is unavailable in Windows PowerShell 5.1.' }
        $superscriptOne = [char]0x00B9
        $superscriptThree = [char]0x00B3
        $cases = @(
            @{ Name='CON'; Change={ param($j,$n) $j.operations[0].targetRelativePath="runtime/$n" } },
            @{ Name='prn.txt'; Change={ param($j,$n) $j.operations[0].stageLeaf=$n } },
            @{ Name='AUX'; Change={ param($j,$n) $j.operations[0].backupLeaf=$n } },
            @{ Name='nul'; Change={ param($j,$n) $j.lock.leaf=$n } },
            @{ Name='CONIN$'; Change={ param($j,$n) $j.operations[0].targetRelativePath="runtime/$n" } },
            @{ Name='conout$.log'; Change={ param($j,$n) $j.operations[0].stageLeaf=$n } },
            @{ Name='COM0'; Change={ param($j,$n) $j.operations[0].backupLeaf=$n } },
            @{ Name='COM9'; Change={ param($j,$n) $j.lock.leaf=$n } },
            @{ Name='LPT0'; Change={ param($j,$n) $j.operations[0].targetRelativePath="runtime/$n" } },
            @{ Name="COM$superscriptOne"; Change={ param($j,$n) $j.operations[0].stageLeaf=$n } },
            @{ Name="LPT$superscriptThree.x"; Change={ param($j,$n) $j.operations[0].backupLeaf=$n } }
        )
        foreach ($case in $cases) {
            $journal = Get-TestInstallJournalV1
            & $case.Change $journal $case.Name
            (Get-RuntimeContractError { Assert-AiInstructionsInstallJournalV1 -Journal $journal }) | Should Match 'reserved device name'
        }
    }

    # Scenario: Similar-looking ordinary names are used as target path segments.
    # Purpose: Avoid broadening the native reserved-name set beyond exact aliases.
    It 'UnitT137_accepts_nonreserved_platform_runtime_name_neighbours' {
        foreach ($name in @('CONX','COM10','LPT','console')) {
            $journal = Get-TestInstallJournalV1
            $journal.operations[0].targetRelativePath = "runtime/$name"
            { Assert-AiInstructionsInstallJournalV1 -Journal $journal | Out-Null } | Should Not Throw
        }
    }

    # Scenario: Two distinct journal documents arrive through one PowerShell pipeline.
    # Purpose: Parse, validate, and emit every pipeline record in input order.
    It 'UnitT138_parses_each_install_journal_pipeline_input_in_order' {
        $first = Get-TestInstallJournalV1
        $second = Get-TestInstallJournalV1
        $first.transactionId = '11111111111111111111111111111111'
        $second.transactionId = '22222222222222222222222222222222'
        $json = @(
            ($first | ConvertTo-Json -Depth 20)
            ($second | ConvertTo-Json -Depth 20)
        )

        $result = @($json | ConvertFrom-AiInstructionsInstallJournalV1Json)
        $result.Count | Should Be 2
        (@($result.transactionId) -join ',') | Should Be '11111111111111111111111111111111,22222222222222222222222222222222'
    }

    # Scenario: The second journal document in a pipeline omits its method.
    # Purpose: Ensure per-record validation cannot silently retain only the last or first input.
    It 'UnitT139_throws_when_the_second_install_journal_pipeline_input_is_invalid' {
        $first = Get-TestInstallJournalV1
        $second = Get-TestInstallJournalV1
        $second.operations[0].PSObject.Properties.Remove('method')
        $json = @(
            ($first | ConvertTo-Json -Depth 20)
            ($second | ConvertTo-Json -Depth 20)
        )

        (Get-RuntimeContractError { $json | ConvertFrom-AiInstructionsInstallJournalV1Json | Out-Null }) | Should Match "sequence 1 is missing 'method'"
    }

    # Scenario: Rollback restored original bytes and identity but crashed before restoring the original access policy.
    # Purpose: Resume the incomplete rollback by restoring permissions instead of treating the operation as complete.
    It 'UnitT140_restores_permissions_when_rolling_back_original_content_with_permission_drift' {
        $journal = Get-TestInstallJournalV1
        $journal.phase = 'rolling-back'
        $observations = @{
            1 = New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].original
            2 = New-TestInstallObservation -Operation $journal.operations[1] -State $journal.operations[1].original
        }
        $observations[1].permissions.readOnly = -not $observations[1].permissions.readOnly

        $decision = Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $observations

        $decision.action | Should Be 'roll-back'
        $decision.operations[0].action | Should Be 'restore-permissions'
        $decision.operations[1].action | Should Be 'none'
    }

    if (-not $IsWindows) {
    # Scenario: Unix rollback restored original content and identity, but mode, uid, or gid differs from the prepared permission snapshot.
    # Purpose: Resume the incomplete rollback for every Unix permission field instead of treating the operation as complete.
    It 'UnitT140a_restores_permissions_when_rolling_back_original_content_with_unix_<Field>_drift' -TestCases @(
        @{ Field='mode'; Value='0600' },
        @{ Field='uid'; Value=[int64]1001 },
        @{ Field='gid'; Value=[int64]1002 }
    ) {
        param([string] $Field,$Value)
        $journal = Convert-TestInstallJournalToHostPlatform -Journal (Get-TestInstallJournalV1)
        $journal.phase = 'rolling-back'
        $observations = @{
            1 = New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].original
            2 = New-TestInstallObservation -Operation $journal.operations[1] -State $journal.operations[1].original
        }
        $observations[1].permissions.$Field = $Value

        $decision = Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $observations

        $decision.action | Should Be 'roll-back'
        $decision.operations[0].action | Should Be 'restore-permissions'
        $decision.operations[1].action | Should Be 'none'
    }
    }

    # Scenario: A rolled-back journal has original content everywhere but one access policy still differs.
    # Purpose: Refuse to accept a terminal rollback whose permissions restoration is incomplete.
    It 'UnitT141_refuses_rolled_back_state_with_permission_drift' {
        $journal = Get-TestInstallJournalV1
        $journal.phase = 'rolled-back'
        foreach ($operation in $journal.operations) { $operation.state = 'rolled-back' }
        $observations = @{
            1 = New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].original
            2 = New-TestInstallObservation -Operation $journal.operations[1] -State $journal.operations[1].original
        }
        $observations[1].permissions.readOnly = -not $observations[1].permissions.readOnly

        $decision = Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $observations

        $decision.action | Should Be 'refuse'
        ($decision.reasons -join ' ') | Should Match 'sequence 1.*permissions'
        (@($decision.operations.action) -join ',') | Should Be 'keep,keep'
    }

    if (-not $IsWindows) {
    # Scenario: A terminal Unix rollback has original content everywhere, but mode, uid, or gid still differs from the prepared snapshot.
    # Purpose: Refuse every incomplete Unix permission restoration rather than accepting the rolled-back journal.
    It 'UnitT141a_refuses_rolled_back_state_with_unix_<Field>_drift' -TestCases @(
        @{ Field='mode'; Value='0600' },
        @{ Field='uid'; Value=[int64]1001 },
        @{ Field='gid'; Value=[int64]1002 }
    ) {
        param([string] $Field,$Value)
        $journal = Convert-TestInstallJournalToHostPlatform -Journal (Get-TestInstallJournalV1)
        $journal.phase = 'rolled-back'
        foreach ($operation in $journal.operations) { $operation.state = 'rolled-back' }
        $observations = @{
            1 = New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].original
            2 = New-TestInstallObservation -Operation $journal.operations[1] -State $journal.operations[1].original
        }
        $observations[1].permissions.$Field = $Value

        $decision = Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $observations

        $decision.action | Should Be 'refuse'
        ($decision.reasons -join ' ') | Should Match 'sequence 1.*permissions'
        (@($decision.operations.action) -join ',') | Should Be 'keep,keep'
    }
    }

    # Scenario: A rolled-back journal has original content, identity, and required permissions everywhere.
    # Purpose: Preserve the terminal no-op decision when rollback is fully complete.
    It 'UnitT142_accepts_fully_matching_rolled_back_state' {
        $journal = Convert-TestInstallJournalToHostPlatform -Journal (Get-TestInstallJournalV1)
        $journal.phase = 'rolled-back'
        foreach ($operation in $journal.operations) { $operation.state = 'rolled-back' }
        $observations = @{
            1 = New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].original
            2 = New-TestInstallObservation -Operation $journal.operations[1] -State $journal.operations[1].original
        }

        $decision = Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $observations

        $decision.action | Should Be 'none'
        @($decision.reasons).Count | Should Be 0
    }

    # Scenario: Recovery can observe existing content and identity but cannot read its permissions.
    # Purpose: Fail closed before making a recovery decision without access-policy evidence.
    It 'UnitT143_rejects_an_existing_observation_without_permissions' {
        $journal = Get-TestInstallJournalV1
        $observations = @{
            1 = New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].original
            2 = New-TestInstallObservation -Operation $journal.operations[1] -State $journal.operations[1].original
        }
        $observations[1].permissions = $null

        (Get-RuntimeContractError { Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $observations }) | Should Match 'sequence 1.permissions must not be null'
    }

    # Scenario: A Windows recovery observation reports the Unix permissions shape.
    # Purpose: Bind observed permissions to the journal platform before comparison.
    It 'UnitT144_rejects_observation_permissions_for_the_wrong_platform' {
        $journal = Get-TestInstallJournalV1
        $observations = @{
            1 = New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].original
            2 = New-TestInstallObservation -Operation $journal.operations[1] -State $journal.operations[1].original
        }
        $observations[1].permissions = [pscustomobject]@{ kind='unix-mode'; mode='0644'; uid=1000; gid=1000 }

        (Get-RuntimeContractError { Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $observations }) | Should Match 'sequence 1.permissions.kind must be windows-sddl'
    }

    # Scenario: Unix recovery observes the same mode without the journal's optional leading zero.
    # Purpose: Compare Unix modes by normalized integer value while retaining uid and gid checks.
    It 'UnitT145_treats_unix_modes_with_optional_leading_zero_as_equal' {
        $journal = Get-TestLinuxInstallJournalV1
        $journal.phase = 'rolling-back'
        $journal.operations = @($journal.operations[0])
        $observations = @{
            1 = New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].original
        }
        $observations[1].permissions.mode = '644'

        $decision = Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $observations

        $decision.action | Should Be 'roll-back'
        $decision.operations[0].action | Should Be 'none'
    }

    # Scenario: An applied create-file has observable permissions but no original permissions snapshot.
    # Purpose: Keep create rollback based on its absent original and avoid comparing unrecorded applied permissions.
    It 'UnitT146_does_not_compare_permissions_for_create_file_recovery' {
        $journal = Get-TestInstallJournalV1
        $observations = @{
            1 = New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].original
            2 = New-TestInstallObservation -Operation $journal.operations[1] -State $journal.operations[1].applied
        }
        $observations[2].permissions.readOnly = $true

        $decision = Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $observations

        $journal.operations[1].permissions | Should Be $null
        $decision.action | Should Be 'roll-back'
        $decision.operations[1].action | Should Be 'remove-applied'
    }

    # Scenario: Applying remove-file already renamed the target to its tombstone, so the absent target has null permissions.
    # Purpose: Roll back from the applied state without dereferencing permissions on a nonexistent target.
    It 'UnitT147_restores_removed_file_without_comparing_absent_target_permissions' {
        $journal = Get-TestInstallJournalV1
        $journal.operations = @($journal.operations[0])
        $journal.operations[0].kind = 'remove-file'
        $journal.operations[0].method = 'tombstone-rename'
        $journal.operations[0].stageLeaf = $null
        $journal.operations[0].backupIdentity = $journal.operations[0].original.identity
        $journal.operations[0].state = 'applied'
        $journal.operations[0].applied.exists = $false
        $journal.operations[0].applied.sha256 = $null
        $journal.operations[0].applied.length = $null
        $journal.operations[0].applied.identity = $null
        $journal = ConvertFrom-AiInstructionsInstallJournalV1Json -Json ($journal | ConvertTo-Json -Depth 20)
        $observations = @{
            1 = New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].applied
        }

        $decision = Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $observations

        $observations[1].permissions | Should Be $null
        $decision.action | Should Be 'roll-back'
        $decision.operations[0].action | Should Be 'restore-original'
    }

    # Scenario: A rolled-back remove-file has restored original content, identity, and permissions.
    # Purpose: Accept the terminal rollback only after the restored target and its access policy both match.
    It 'UnitT148_accepts_rolled_back_remove_file_with_matching_permissions' {
        $journal = Convert-TestInstallJournalToHostPlatform -Journal (Get-TestInstallJournalV1)
        $journal.phase = 'rolled-back'
        $journal.operations = @($journal.operations[0])
        $journal.operations[0].kind = 'remove-file'
        $journal.operations[0].method = 'tombstone-rename'
        $journal.operations[0].stageLeaf = $null
        $journal.operations[0].backupIdentity = $journal.operations[0].original.identity
        $journal.operations[0].state = 'rolled-back'
        $journal.operations[0].applied.exists = $false
        $journal.operations[0].applied.sha256 = $null
        $journal.operations[0].applied.length = $null
        $journal.operations[0].applied.identity = $null
        $journal = ConvertFrom-AiInstructionsInstallJournalV1Json -Json ($journal | ConvertTo-Json -Depth 20)
        $observations = @{
            1 = New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].original
        }

        $decision = Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $observations

        $decision.action | Should Be 'none'
        @($decision.reasons).Count | Should Be 0
        $decision.operations[0].action | Should Be 'keep'
    }

    # Scenario: Permission comparison receives incomplete evidence from either side.
    # Purpose: Keep the low-level matcher fail-closed and null-safe under strict mode.
    It 'UnitT149_returns_false_when_permission_comparison_has_a_null_side' {
        $runtimeModule = Get-Module | Where-Object { $_.Path -eq $script:RuntimeContractModule } | Select-Object -First 1
        $permissions = [pscustomobject]@{ kind='windows-sddl'; sddl='D:PAI(A;;FA;;;SY)'; readOnly=$false }
        $observation = [pscustomobject]@{ permissions=$permissions }

        (& $runtimeModule { param($Value) Test-AiInstructionsInstallJournalPermissionsMatch -Observation $null -Permissions $Value } $permissions) | Should Be $false
        (& $runtimeModule { param($Value) Test-AiInstructionsInstallJournalPermissionsMatch -Observation $Value -Permissions $null } $observation) | Should Be $false
        (& $runtimeModule { param($Value,$Expected) Test-AiInstructionsInstallJournalPermissionsMatch -Observation $Value -Permissions $Expected } ([pscustomobject]@{ permissions=$null }) $permissions) | Should Be $false
    }

    # Scenario: A remove-file rollback renames its same-identity tombstone back into place.
    # Purpose: Accept the restored tombstone identity without weakening byte or permission checks.
    It 'UnitT150_accepts_restored_remove_file_with_tombstone_identity' {
        $journal = Convert-TestInstallJournalToHostPlatform -Journal (Get-TestInstallJournalV1)
        $journal.operations = @($journal.operations[0])
        $journal.operations[0].kind = 'remove-file'
        $journal.operations[0].method = 'tombstone-rename'
        $journal.operations[0].stageLeaf = $null
        $journal.operations[0].backupIdentity = $journal.operations[0].original.identity
        $journal.operations[0].state = 'rolled-back'
        $journal.operations[0].applied.exists = $false
        $journal.operations[0].applied.sha256 = $null
        $journal.operations[0].applied.length = $null
        $journal.operations[0].applied.identity = $null
        $journal.phase = 'rolled-back'
        $journal = ConvertFrom-AiInstructionsInstallJournalV1Json -Json ($journal | ConvertTo-Json -Depth 20)
        $observations = @{
            1 = New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].original
        }
        $observations[1].identity = [pscustomobject]@{
            kind = $journal.operations[0].backupIdentity.kind
            device = $journal.operations[0].backupIdentity.device
            fileId = $journal.operations[0].backupIdentity.fileId
        }

        $terminalDecision = Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $observations
        $terminalDecision.action | Should Be 'none'
        $terminalDecision.operations[0].action | Should Be 'keep'

        $journal.phase = 'rolling-back'
        $rollingDecision = Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $observations
        $rollingDecision.action | Should Be 'roll-back'
        $rollingDecision.operations[0].action | Should Be 'none'
    }

    # Scenario: Restored bytes match the original, but the live identity matches neither the original nor its independent backup.
    # Purpose: Preserve external-change refusal while permitting only the two explicitly recorded identities.
    It 'UnitT151_refuses_restored_bytes_with_an_unrecorded_identity' {
        $journal = Get-TestInstallJournalV1
        $journal.operations = @($journal.operations[0])
        $journal.operations[0].kind = 'remove-file'
        $journal.operations[0].method = 'tombstone-rename'
        $journal.operations[0].stageLeaf = $null
        $journal.operations[0].backupIdentity = $journal.operations[0].original.identity
        $journal.operations[0].state = 'rolled-back'
        $journal.operations[0].applied.exists = $false
        $journal.operations[0].applied.sha256 = $null
        $journal.operations[0].applied.length = $null
        $journal.operations[0].applied.identity = $null
        $journal.phase = 'rolled-back'
        $journal = ConvertFrom-AiInstructionsInstallJournalV1Json -Json ($journal | ConvertTo-Json -Depth 20)
        $observations = @{
            1 = New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].original
        }
        $observations[1].identity = [pscustomobject]@{
            kind = 'windows-file-id'
            device = '0x1A2B'
            fileId = '0000ABCD:99999999'
        }

        $decision = Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $observations
        $decision.action | Should Be 'refuse'
        ($decision.reasons -join ' ') | Should Match 'expected terminal state'
    }

    # Scenario: An applied operation claims an original backup exists but omits the identity recorded when that backup was created.
    # Purpose: Refuse incomplete durable ownership evidence in the strict JSON reader.
    It 'UnitT152_rejects_applied_operation_without_backup_identity' {
        if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'UnitT152 requires PowerShell 7 because Test-Json is unavailable in Windows PowerShell 5.1.' }
        $schemaPath = Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-install-journal-v1.schema.json'
        $journal = Get-TestInstallJournalV1
        $journal.operations[0].backupIdentity = $null
        $json = $journal | ConvertTo-Json -Depth 20

        (Get-RuntimeContractError { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json }) | Should Match 'sequence 1.backupIdentity.*must not be null'
        (Test-Json -Json $json -SchemaFile $schemaPath -ErrorAction SilentlyContinue) | Should Be $false

        $journal = Get-TestInstallJournalV1
        $journal.operations[0].state = 'pending'
        $journal.operations[0].backupIdentity = $null
        $json = $journal | ConvertTo-Json -Depth 20
        (Get-RuntimeContractError { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json }) | Should Match 'sequence 1.backupIdentity.*must not be null'
        (Test-Json -Json $json -SchemaFile $schemaPath -ErrorAction SilentlyContinue) | Should Be $false
    }

    # Scenario: A Windows journal supplies owner, group, or SACL sections that the platform permission setter cannot restore.
    # Purpose: Keep the strict reader and schema limited to the same DACL-only SDDL accepted by the Windows runtime.
    It 'UnitT153_rejects_non_dacl_windows_sddl_and_accepts_dacl_only' {
        if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'UnitT153 requires PowerShell 7 because Test-Json is unavailable in Windows PowerShell 5.1.' }
        $schemaPath = Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-install-journal-v1.schema.json'
        $invalidSddl = @(
            'D:PAI(A;;FA;;;SY)O:SY'
            'D:PAI(A;;FA;;;SY)G:SY'
            'D:PAI(A;;FA;;;SY)S:PAI(AU;SA;FA;;;SY)'
        )
        foreach ($sddl in $invalidSddl) {
            $journal = Get-TestInstallJournalV1
            $journal.operations[0].permissions.sddl = $sddl
            $json = $journal | ConvertTo-Json -Depth 20
            (Get-RuntimeContractError { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json }) | Should Match 'permissions.sddl.*only a DACL'
            (Test-Json -Json $json -SchemaFile $schemaPath -ErrorAction SilentlyContinue) | Should Be $false
        }

        $journal = Get-TestInstallJournalV1
        $journal.operations[0].permissions.sddl = 'D:PAI(A;;FA;;;SY)'
        $json = $journal | ConvertTo-Json -Depth 20
        { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json | Out-Null } | Should Not Throw
        (Test-Json -Json $json -SchemaFile $schemaPath -ErrorAction SilentlyContinue) | Should Be $true
    }

    # Scenario: A pending remove-file target is absent but no tombstone backup can be observed.
    # Purpose: Refuse an external deletion instead of treating target absence alone as proof that removal was applied.
    It 'UnitT154_refuses_pending_remove_when_target_and_backup_are_absent' {
        $journal = Get-TestPendingRemoveInstallJournalV1
        $observations = @{
            1 = New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].applied -Backup $null
        }

        $decision = Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $observations

        $decision.action | Should Be 'refuse'
        ($decision.reasons -join ' ') | Should Match 'sequence 1.*external change'
        $decision.operations[0].action | Should Be 'keep'
    }

    # Scenario: A committed remove-file has already cleaned up its tombstone, while an applied transaction has not committed yet.
    # Purpose: Treat committed target absence as terminal completion, but keep requiring tombstone proof during recovery.
    It 'UnitT161_distinguishes_committed_remove_cleanup_from_uncommitted_recovery' {
        $committedJournal = Get-TestPendingRemoveInstallJournalV1
        $committedJournal.phase = 'committed'
        $committedJournal.operations[0].state = 'applied'
        $committedObservation = New-TestInstallObservation -Operation $committedJournal.operations[0] -State $committedJournal.operations[0].applied -Backup $null

        $committedDecision = Get-AiInstructionsInstallRecoveryDecision -Journal $committedJournal -Observations @{ 1 = $committedObservation }

        $committedDecision.action | Should Be 'none'

        $appliedJournal = Get-TestPendingRemoveInstallJournalV1
        $appliedJournal.phase = 'applied'
        $appliedJournal.operations[0].state = 'applied'
        $appliedObservation = New-TestInstallObservation -Operation $appliedJournal.operations[0] -State $appliedJournal.operations[0].applied -Backup $null

        $appliedDecision = Get-AiInstructionsInstallRecoveryDecision -Journal $appliedJournal -Observations @{ 1 = $appliedObservation }

        $appliedDecision.action | Should Be 'refuse'
    }

    # Scenario: Transaction objects use a private namespace, while targets try both spellings of its reserved first segment.
    # Purpose: Permit a stage leaf equal to a target basename only because structural isolation prevents aliasing.
    It 'UnitT162_reserves_the_transaction_directory_and_accepts_an_isolated_matching_stage_leaf' {
        if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'UnitT162 requires PowerShell 7 because Test-Json is unavailable in Windows PowerShell 5.1.' }
        $schemaPath = Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-install-journal-v1.schema.json'
        foreach ($reservedTarget in @('.ai-instructions-txn/x','.AI-Instructions-TXN/x')) {
            $journal = Get-TestInstallJournalV1
            $journal.operations[0].targetRelativePath = $reservedTarget
            $json = $journal | ConvertTo-Json -Depth 20

            (Get-RuntimeContractError { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json }) | Should Match 'targetRelativePath.*reserved .ai-instructions-txn'
            (Test-Json -Json $json -SchemaFile $schemaPath -ErrorAction SilentlyContinue) | Should Be $false
        }

        $journal = Get-TestInstallJournalV1
        $journal.operations[0].targetRelativePath = 'runtime/runtime-bundle.json'
        $journal.operations[0].stageLeaf = 'runtime-bundle.json'
        $json = $journal | ConvertTo-Json -Depth 20

        { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json | Out-Null } | Should Not Throw
        (Test-Json -Json $json -SchemaFile $schemaPath) | Should Be $true
    }

    # Scenario: Commit finished, the remove target is absent, and its tombstone still has the recorded bytes and identity.
    # Purpose: Permit idempotent cleanup only while the residual tombstone remains the original transaction object.
    It 'UnitT163_accepts_a_matching_committed_remove_tombstone' {
        $journal = Get-TestPendingRemoveInstallJournalV1
        $journal.phase = 'committed'
        $journal.operations[0].state = 'applied'
        $journal = ConvertFrom-AiInstructionsInstallJournalV1Json -Json ($journal | ConvertTo-Json -Depth 20)
        $observation = New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].applied

        $decision = Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations @{ 1 = $observation }

        $decision.action | Should Be 'none'
        @($decision.reasons).Count | Should Be 0
    }

    # Scenario: Commit finished, the remove target is absent, but the remaining tombstone bytes were replaced.
    # Purpose: Preserve the foreign tombstone instead of authorizing commit cleanup by target absence alone.
    It 'UnitT164_refuses_a_committed_remove_tombstone_with_a_different_hash' {
        $journal = Get-TestPendingRemoveInstallJournalV1
        $journal.phase = 'committed'
        $journal.operations[0].state = 'applied'
        $journal = ConvertFrom-AiInstructionsInstallJournalV1Json -Json ($journal | ConvertTo-Json -Depth 20)
        $observation = New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].applied
        $observation.backup.sha256 = '9' * 64

        $decision = Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations @{ 1 = $observation }

        $decision.action | Should Be 'refuse'
        ($decision.reasons -join ' ') | Should Match 'sequence 1 tombstone'
    }

    # Scenario: Commit finished, the remove target is absent, but the remaining tombstone has a new file identity.
    # Purpose: Refuse cleanup of independently recreated bytes even when their hash and length match the original.
    It 'UnitT165_refuses_a_committed_remove_tombstone_with_a_different_identity' {
        $journal = Get-TestPendingRemoveInstallJournalV1
        $journal.phase = 'committed'
        $journal.operations[0].state = 'applied'
        $journal = ConvertFrom-AiInstructionsInstallJournalV1Json -Json ($journal | ConvertTo-Json -Depth 20)
        $observation = New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].applied
        $observation.backup.identity = [pscustomobject]@{
            kind = 'windows-file-id'
            device = '0x1A2B'
            fileId = '0000ABCD:99999999'
        }

        $decision = Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations @{ 1 = $observation }

        $decision.action | Should Be 'refuse'
        ($decision.reasons -join ' ') | Should Match 'sequence 1 tombstone'
    }

    # Scenario: A pending remove-file target is absent and its same-identity tombstone matches the original bytes.
    # Purpose: Use the tombstone as durable proof that the remove was applied and can be rolled back safely.
    It 'UnitT155_restores_pending_remove_when_the_tombstone_is_available' {
        $journal = Get-TestPendingRemoveInstallJournalV1
        $observations = @{
            1 = New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].applied
        }

        $decision = Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $observations

        $decision.action | Should Be 'roll-back'
        $decision.operations[0].action | Should Be 'restore-original'
    }

    # Scenario: A remove tombstone has the original bytes but an identity different from backupIdentity.
    # Purpose: Reject a replaced or independently recreated backup as ownership evidence.
    It 'UnitT156_refuses_remove_when_tombstone_identity_does_not_match' {
        $journal = Get-TestPendingRemoveInstallJournalV1
        $observation = New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].applied
        $observation.backup.identity = [pscustomobject]@{
            kind = 'windows-file-id'
            device = '0x1A2B'
            fileId = '0000ABCD:99999999'
        }

        $decision = Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations @{ 1 = $observation }

        $decision.action | Should Be 'refuse'
        ($decision.reasons -join ' ') | Should Match 'sequence 1.*backup'
    }

    # Scenario: A remove tombstone has the recorded identity but bytes different from the original.
    # Purpose: Require both ownership and content integrity before restoring a tombstone.
    It 'UnitT157_refuses_remove_when_tombstone_hash_does_not_match' {
        $journal = Get-TestPendingRemoveInstallJournalV1
        $observation = New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].applied
        $observation.backup.sha256 = '9' * 64

        $decision = Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations @{ 1 = $observation }

        $decision.action | Should Be 'refuse'
        ($decision.reasons -join ' ') | Should Match 'sequence 1.*backup'
    }

    # Scenario: A pending remove-file omits backupIdentity or records an identity different from its original object.
    # Purpose: Bind every remove tombstone to the identity preserved by rename before recovery uses it as ownership proof.
    It 'UnitT158_rejects_remove_without_the_original_backup_identity' {
        if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'UnitT158 requires PowerShell 7 because Test-Json is unavailable in Windows PowerShell 5.1.' }
        $schemaPath = Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-install-journal-v1.schema.json'
        $journal = Get-TestPendingRemoveInstallJournalV1
        $journal.operations[0].backupIdentity = $null
        $json = $journal | ConvertTo-Json -Depth 20

        (Get-RuntimeContractError { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json }) | Should Match 'sequence 1.backupIdentity.*must not be null'
        (Test-Json -Json $json -SchemaFile $schemaPath -ErrorAction SilentlyContinue) | Should Be $false

        $journal = Get-TestPendingRemoveInstallJournalV1
        $journal.operations[0].backupIdentity = [pscustomobject]@{
            kind = 'windows-file-id'
            device = '0x1A2B'
            fileId = '0000ABCD:99999999'
        }
        $json = $journal | ConvertTo-Json -Depth 20

        (Get-RuntimeContractError { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json }) | Should Match 'sequence 1.backupIdentity.*original.identity'
        (Test-Json -Json $json -SchemaFile $schemaPath -ErrorAction SilentlyContinue) | Should Be $true
    }

    # Scenario: JSON integer syntax is represented as Double after conversion, while fractional and string values are also supplied.
    # Purpose: Match draft 2020-12 integer semantics without accepting fractional or string coercion.
    It 'UnitT159_accepts_integral_numeric_representation_and_rejects_nonintegers' {
        if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'UnitT159 requires PowerShell 7 because Test-Json is unavailable in Windows PowerShell 5.1.' }
        $schemaPath = Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-install-journal-v1.schema.json'
        $examplePath = Join-Path $script:RepositoryRoot 'catalog\examples\ai-instructions-install-journal-v1.example.json'
        $source = Get-Content -Raw -Encoding UTF8 -LiteralPath $examplePath

        $integralJson = $source.Replace('"processId": 4242','"processId": 4242.0')
        $journal = ConvertFrom-AiInstructionsInstallJournalV1Json -Json $integralJson
        $journal.owner.processId | Should Be 4242
        (Test-Json -Json $integralJson -SchemaFile $schemaPath -ErrorAction SilentlyContinue) | Should Be $true

        $fractionalJson = $source.Replace('"processId": 4242','"processId": 4242.5')
        (Get-RuntimeContractError { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $fractionalJson }) | Should Match 'owner.processId.*integer'
        (Test-Json -Json $fractionalJson -SchemaFile $schemaPath -ErrorAction SilentlyContinue) | Should Be $false

        $stringJson = $source.Replace('"processId": 4242','"processId": "4242"')
        (Get-RuntimeContractError { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $stringJson }) | Should Match 'owner.processId.*integer'
        (Test-Json -Json $stringJson -SchemaFile $schemaPath -ErrorAction SilentlyContinue) | Should Be $false
    }

    # Scenario: Floating-point values that round to zero when coerced to Decimal are supplied as journal integers.
    # Purpose: Validate integer semantics against the original floating-point value before any narrowing conversion.
    It 'UnitT166_rejects_fractional_subnormal_lengths_without_decimal_rounding' {
        if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'UnitT166 requires PowerShell 7 because Test-Json is unavailable in Windows PowerShell 5.1.' }
        foreach ($value in @('1e-29','0.5','1E-300')) {
            $source = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'catalog\examples\ai-instructions-install-journal-v1.example.json')
            $json = $source.Replace('"length": 512','"length": ' + $value)
            (Get-RuntimeContractError { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json }) | Should Match 'length.*integer'
        }

        $source = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'catalog\examples\ai-instructions-install-journal-v1.example.json')
        $json = $source.Replace('"length": 512','"length": 4242.0')
        { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json | Out-Null } | Should Not Throw
    }

    # Scenario: An applied or committed write-file retains a backup that no longer proves the original bytes and identity.
    # Purpose: Refuse terminal cleanup when a residual backup was replaced, while allowing a matching or absent backup.
    It 'UnitT167_validates_residual_write_file_backups_before_terminal_decision' {
        $appliedJournal = Get-TestInstallJournalV1
        $appliedJournal.phase = 'applied'
        foreach ($operation in $appliedJournal.operations) { $operation.state = 'applied' }
        $appliedJournal = ConvertFrom-AiInstructionsInstallJournalV1Json -Json ($appliedJournal | ConvertTo-Json -Depth 20)
        $observations = @{}
        foreach ($operation in $appliedJournal.operations) { $observations[[int64]$operation.sequence] = New-TestInstallObservation -Operation $operation -State $operation.applied }
        $observations[[int64]1].backup.sha256 = '9' * 64
        $decision = Get-AiInstructionsInstallRecoveryDecision -Journal $appliedJournal -Observations $observations
        $decision.action | Should Be 'refuse'
        ($decision.reasons -join ' ') | Should Match 'sequence 1 backup'

        $observations[[int64]1] = New-TestInstallObservation -Operation $appliedJournal.operations[0] -State $appliedJournal.operations[0].applied
        $decision = Get-AiInstructionsInstallRecoveryDecision -Journal $appliedJournal -Observations $observations
        $decision.action | Should Be 'commit'

        $committedJournal = Get-TestInstallJournalV1
        $committedJournal.phase = 'committed'
        foreach ($operation in $committedJournal.operations) { $operation.state = 'applied' }
        $committedJournal = ConvertFrom-AiInstructionsInstallJournalV1Json -Json ($committedJournal | ConvertTo-Json -Depth 20)
        $observations = @{}
        foreach ($operation in $committedJournal.operations) { $observations[[int64]$operation.sequence] = New-TestInstallObservation -Operation $operation -State $operation.applied }
        $observations[[int64]1].backup.identity.fileId = '0000ABCD:99999999'
        $decision = Get-AiInstructionsInstallRecoveryDecision -Journal $committedJournal -Observations $observations
        $decision.action | Should Be 'refuse'
        ($decision.reasons -join ' ') | Should Match 'sequence 1 backup'

        $observations[[int64]1].backup = $null
        $decision = Get-AiInstructionsInstallRecoveryDecision -Journal $committedJournal -Observations $observations
        $decision.action | Should Be 'none'
    }

    # Scenario: Rollback restored every target but left a write-file backup with different bytes.
    # Purpose: Require valid residual backup evidence before accepting the rolled-back terminal state.
    It 'UnitT168_refuses_rolled_back_state_with_a_mismatched_residual_backup' {
        $journal = Get-TestInstallJournalV1
        $journal.phase = 'rolled-back'
        foreach ($operation in $journal.operations) { $operation.state = 'rolled-back' }
        $journal = ConvertFrom-AiInstructionsInstallJournalV1Json -Json ($journal | ConvertTo-Json -Depth 20)
        $observations = @{}
        foreach ($operation in $journal.operations) {
            $observations[[int64]$operation.sequence] = New-TestInstallObservation -Operation $operation -State $operation.original
        }
        $observations[[int64]1].backup.sha256 = '9' * 64

        $decision = Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $observations

        $decision.action | Should Be 'refuse'
        ($decision.reasons -join ' ') | Should Match 'sequence 1.*backup'
        @($decision.reasons).Count | Should BeGreaterThan 0
    }

    # Scenario: Rollback restored every target and all transaction backups were already cleaned up.
    # Purpose: Keep the fully completed rolled-back terminal state an empty-reason no-op.
    It 'UnitT169_accepts_rolled_back_state_with_null_backups' {
        $journal = Convert-TestInstallJournalToHostPlatform -Journal (Get-TestInstallJournalV1)
        $journal.phase = 'rolled-back'
        foreach ($operation in $journal.operations) { $operation.state = 'rolled-back' }
        $journal = ConvertFrom-AiInstructionsInstallJournalV1Json -Json ($journal | ConvertTo-Json -Depth 20)
        $observations = @{}
        foreach ($operation in $journal.operations) {
            $observations[[int64]$operation.sequence] = New-TestInstallObservation -Operation $operation -State $operation.original -Backup $null
        }

        $decision = Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $observations

        $decision.action | Should Be 'none'
        @($decision.reasons).Count | Should Be 0
    }

    # Scenario: A create-file journal records a backup leaf even though no original object exists.
    # Purpose: Keep the strict reader and JSON Schema aligned on the absence of create backups.
    It 'UnitT170_rejects_create_file_with_a_backup_leaf' {
        if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'UnitT170 requires PowerShell 7 because Test-Json is unavailable in Windows PowerShell 5.1.' }
        $schemaPath = Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-install-journal-v1.schema.json'
        $journal = Get-TestInstallJournalV1
        $journal.operations[1].backupLeaf = 'created.backup'
        $json = $journal | ConvertTo-Json -Depth 20

        (Get-RuntimeContractError { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json }) | Should Match 'sequence 2.backupLeaf.*create-file'
        (Test-Json -Json $json -SchemaFile $schemaPath -ErrorAction SilentlyContinue) | Should Be $false
    }

    # Scenario: Recovery observes a backup object for create-file despite the journal having no original.
    # Purpose: Refuse the inconsistent backup evidence instead of accepting or removing the created target.
    It 'UnitT171_refuses_create_file_with_a_nonnull_observed_backup' {
        $journal = Get-TestInstallJournalV1
        $journal = ConvertFrom-AiInstructionsInstallJournalV1Json -Json ($journal | ConvertTo-Json -Depth 20)
        $observations = @{}
        foreach ($operation in $journal.operations) {
            $observations[[int64]$operation.sequence] = New-TestInstallObservation -Operation $operation -State $operation.original
        }
        $backup = New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].original
        $observations[[int64]2].backup = [pscustomobject]@{
            exists = $backup.exists
            sha256 = $backup.sha256
            length = $backup.length
            identity = [pscustomobject]@{
                kind = $backup.identity.kind
                device = $backup.identity.device
                fileId = $backup.identity.fileId
            }
        }

        $decision = Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $observations

        $decision.action | Should Be 'refuse'
        ($decision.reasons -join ' ') | Should Match 'sequence 2.*backup'
        @($decision.reasons).Count | Should BeGreaterThan 0
    }

    # Scenario: Applying recovery sees original target content but a residual write-file backup has different bytes.
    # Purpose: Validate every observed backup before selecting even a no-op rollback action.
    It 'UnitT172_refuses_applying_original_state_with_a_mismatched_residual_backup' {
        $journal = Get-TestInstallJournalV1
        $journal = ConvertFrom-AiInstructionsInstallJournalV1Json -Json ($journal | ConvertTo-Json -Depth 20)
        $observations = @{}
        foreach ($operation in $journal.operations) {
            $observations[[int64]$operation.sequence] = New-TestInstallObservation -Operation $operation -State $operation.original
        }
        $observations[[int64]1].backup.sha256 = '9' * 64

        $decision = Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $observations

        $decision.action | Should Be 'refuse'
        ($decision.reasons -join ' ') | Should Match 'sequence 1.*backup'
        (@($decision.operations.action) -join ',') | Should Be 'keep,keep'
    }

    # Scenario: Rolling back restored original target content but not permissions, while the residual backup identity was replaced.
    # Purpose: Refuse before selecting restore-permissions when backup ownership evidence is invalid.
    It 'UnitT173_refuses_rolling_back_permission_drift_with_a_mismatched_backup_identity' {
        $journal = Get-TestInstallJournalV1
        $journal.phase = 'rolling-back'
        $journal = ConvertFrom-AiInstructionsInstallJournalV1Json -Json ($journal | ConvertTo-Json -Depth 20)
        $observations = @{}
        foreach ($operation in $journal.operations) {
            $observations[[int64]$operation.sequence] = New-TestInstallObservation -Operation $operation -State $operation.original
        }
        $observations[[int64]1].permissions.readOnly = -not $observations[[int64]1].permissions.readOnly
        $observations[[int64]1].backup.identity.fileId = '0000ABCD:99999999'

        $decision = Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $observations

        $decision.action | Should Be 'refuse'
        ($decision.reasons -join ' ') | Should Match 'sequence 1.*backup'
        (@($decision.operations.action) -join ',') | Should Be 'keep,keep'
    }

    # Scenario: Applying recovery sees every target in its original state and no residual backup remains.
    # Purpose: Preserve the safe no-op rollback decision when the global backup precondition succeeds.
    It 'UnitT174_rolls_back_with_none_when_original_state_has_no_residual_backup' {
        $journal = Convert-TestInstallJournalToHostPlatform -Journal (Get-TestInstallJournalV1)
        $journal = ConvertFrom-AiInstructionsInstallJournalV1Json -Json ($journal | ConvertTo-Json -Depth 20)
        $observations = @{}
        foreach ($operation in $journal.operations) {
            $observations[[int64]$operation.sequence] = New-TestInstallObservation -Operation $operation -State $operation.original -Backup $null
        }

        $decision = Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $observations

        $decision.action | Should Be 'roll-back'
        (@($decision.operations.action) -join ',') | Should Be 'none,none'
    }

    # Scenario: An operation target is an ancestor or descendant of another operation target after portable normalization.
    # Purpose: Reject journals whose operations would record contradictory state for the same directory tree.
    It 'UnitT175_rejects_operation_ancestor_or_descendant_target_<Case>' -TestCases @(
        @{ Case='swap-parent'; SwapPath='runtime'; OtherPath='runtime/marker'; Reverse=$false },
        @{ Case='swap-child'; SwapPath='runtime/dir'; OtherPath='runtime'; Reverse=$true },
        @{ Case='case-insensitive'; SwapPath='Runtime'; OtherPath='runtime/x'; Reverse=$false }
    ) {
        param($Case,$SwapPath,$OtherPath,$Reverse)
        $journal = Get-TestInstallJournalV1
        if ($Reverse) {
            $swapSource = ConvertFrom-AiInstructionsInstallJournalV1Json -Json ($journal | ConvertTo-Json -Depth 20)
            $swapOperation = $swapSource.operations[0]
            $swapOperation.sequence = 2
            Convert-TestOperationToSwapDirectory -Operation $swapOperation | Out-Null
            $swapOperation.targetRelativePath = $SwapPath
            $swapOperation.stageLeaf = 'swap-directory.stage'
            $swapOperation.backupLeaf = 'swap-directory.backup'
            $journal.operations[0].targetRelativePath = $OtherPath
            $journal.operations = @($journal.operations[0],$swapOperation)
        }
        else {
            Convert-TestOperationToSwapDirectory -Operation $journal.operations[0] | Out-Null
            $journal.operations[0].targetRelativePath = $SwapPath
            $journal.operations[1].targetRelativePath = $OtherPath
        }
        $json = $journal | ConvertTo-Json -Depth 20

        (Get-RuntimeContractError { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json }) | Should Match 'sequence 2.*sequence 1.*ancestor or descendant'
    }

    # Scenario: A swap-directory target and another operation only share a textual prefix, not a normalized path segment.
    # Purpose: Accept sibling namespaces such as runtime and runtime2.
    It 'UnitT176_accepts_swap_directory_with_a_non_descendant_textual_prefix' {
        $journal = Get-TestInstallJournalV1
        Convert-TestOperationToSwapDirectory -Operation $journal.operations[0] | Out-Null
        $journal.operations[0].targetRelativePath = 'runtime'
        $journal.operations[1].targetRelativePath = 'runtime2/x'
        $json = $journal | ConvertTo-Json -Depth 20

        { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json | Out-Null } | Should Not Throw
    }

    # Scenario: A lock leaf aliases the transaction namespace or a root-level publication target.
    # Purpose: Keep the lock inode outside every namespace that transaction publication can replace.
    It 'UnitT177_rejects_reserved_or_root_target_lock_leaf_and_accepts_nested_target' {
        if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'UnitT177 requires PowerShell 7 because Test-Json is unavailable in Windows PowerShell 5.1.' }
        $schemaPath = Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-install-journal-v1.schema.json'
        foreach ($reservedLeaf in @('.ai-instructions-txn','.AI-INSTRUCTIONS-TXN')) {
            $journal = Get-TestInstallJournalV1
            $journal.lock.leaf = $reservedLeaf
            $json = $journal | ConvertTo-Json -Depth 20

            (Get-RuntimeContractError { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json }) | Should Match 'lock.*reserved .ai-instructions-txn'
            (Test-Json -Json $json -SchemaFile $schemaPath -ErrorAction SilentlyContinue) | Should Be $false
        }

        $journal = Get-TestInstallJournalV1
        $journal.lock.leaf = 'install.lock'
        $journal.operations[0].targetRelativePath = 'install.lock'
        $json = $journal | ConvertTo-Json -Depth 20
        (Get-RuntimeContractError { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json }) | Should Match 'sequence 1.*lock'
        (Test-Json -Json $json -SchemaFile $schemaPath) | Should Be $true

        $journal = Get-TestInstallJournalV1
        $journal.lock.leaf = 'install.lock'
        $journal.operations[0].targetRelativePath = 'sub/install.lock'
        $json = $journal | ConvertTo-Json -Depth 20
        { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json | Out-Null } | Should Not Throw
        (Test-Json -Json $json -SchemaFile $schemaPath) | Should Be $true
    }

    # Scenario: File operations target a parent and child path, or two sibling paths.
    # Purpose: Apply the publishable namespace rule to every operation kind without rejecting siblings.
    It 'UnitT178_rejects_file_operation_ancestor_target_and_accepts_siblings' {
        $journal = Get-TestInstallJournalV1
        $journal.operations[0].targetRelativePath = 'runtime'
        $journal.operations[1].targetRelativePath = 'runtime/marker'
        $json = $journal | ConvertTo-Json -Depth 20
        (Get-RuntimeContractError { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json }) | Should Match 'sequence 2.*sequence 1.*ancestor or descendant'

        $journal = Get-TestInstallJournalV1
        $journal.operations[0].targetRelativePath = 'a/b'
        $journal.operations[1].targetRelativePath = 'a/c'
        $json = $journal | ConvertTo-Json -Depth 20
        { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json | Out-Null } | Should Not Throw
    }

    # Scenario: A target segment reaches the schema maxLength with supplementary-plane characters, then exceeds it by one scalar.
    # Purpose: Keep the reader's Unicode scalar count aligned with JSON Schema instead of UTF-16 code units.
    It 'UnitT179_counts_target_length_in_unicode_scalars' {
        if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'UnitT179 requires PowerShell 7 because Test-Json is unavailable in Windows PowerShell 5.1.' }
        $schemaPath = Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-install-journal-v1.schema.json'
        $supplementaryCharacter = [char]::ConvertFromUtf32(0x1F600)

        $journal = Get-TestInstallJournalV1
        $journal.operations[0].targetRelativePath = $supplementaryCharacter * 512
        $json = $journal | ConvertTo-Json -Depth 20
        { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json | Out-Null } | Should Not Throw
        (Test-Json -Json $json -SchemaFile $schemaPath) | Should Be $true

        $journal = Get-TestInstallJournalV1
        $journal.operations[0].targetRelativePath = $supplementaryCharacter * 513
        $json = $journal | ConvertTo-Json -Depth 20
        (Get-RuntimeContractError { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json }) | Should Match 'targetRelativePath'
        (Test-Json -Json $json -SchemaFile $schemaPath -ErrorAction SilentlyContinue) | Should Be $false
    }

    # Scenario: JSON decodes an isolated high surrogate into a lock leaf.
    # Purpose: Reject invalid Unicode strings before normalization or filesystem use.
    It 'UnitT180_rejects_unpaired_surrogate_in_lock_leaf' {
        $examplePath = Join-Path $script:RepositoryRoot 'catalog\examples\ai-instructions-install-journal-v1.example.json'
        $json = (Get-Content -Raw -Encoding UTF8 -LiteralPath $examplePath).Replace('"leaf": "install.lock"','"leaf": "\uD800"')

        (Get-RuntimeContractError { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json }) | Should Match 'unpaired Unicode surrogate'
    }

    # Scenario: The process ID reaches and then exceeds the reader's Int64 upper bound.
    # Purpose: Keep the journal schema's integer range aligned with the reader.
    It 'UnitT181_aligns_process_id_int64_upper_bound_between_reader_and_schema' {
        if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'UnitT181 requires PowerShell 7 because Test-Json is unavailable in Windows PowerShell 5.1.' }
        $examplePath = Join-Path $script:RepositoryRoot 'catalog\examples\ai-instructions-install-journal-v1.example.json'
        $schemaPath = Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-install-journal-v1.schema.json'
        $source = Get-Content -Raw -Encoding UTF8 -LiteralPath $examplePath

        $acceptedJson = $source.Replace('"processId": 4242', '"processId": 9223372036854775807')
        { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $acceptedJson | Out-Null } | Should Not Throw
        (Test-Json -Json $acceptedJson -SchemaFile $schemaPath) | Should Be $true

        $rejectedJson = $source.Replace('"processId": 4242', '"processId": 9223372036854775808')
        (Get-RuntimeContractError { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $rejectedJson }) | Should Match 'owner.processId'
        (Test-Json -Json $rejectedJson -SchemaFile $schemaPath -ErrorAction SilentlyContinue) | Should Be $false
    }

    # Scenario: A journal uses Unicode whitespace at the end of a lock leaf or target path, plus whitespace-only values.
    # Purpose: Keep the reader and schema aligned with PlatformPaths.Leaf whitespace rejection.
    It 'UnitT160_rejects_unicode_whitespace_only_leaf_and_target_segment' {
        if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'UnitT160 requires PowerShell 7 because Test-Json is unavailable in Windows PowerShell 5.1.' }
        $schemaPath = Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-install-journal-v1.schema.json'
        $cases = @(
            @{ Change={ param($j) $j.lock.leaf=[string][char]0x00A0 }; Pattern='lock.leaf' },
            @{ Change={ param($j) $j.operations[0].targetRelativePath="runtime/$([char]0x3000)" }; Pattern='targetRelativePath' },
            @{ Change={ param($j) $j.lock.leaf="lock$([char]0x00A0)" }; Pattern='lock.leaf' },
            @{ Change={ param($j) $j.operations[0].targetRelativePath="runtime$([char]0x3000)" }; Pattern='targetRelativePath' }
        )
        foreach ($case in $cases) {
            $journal = Get-TestInstallJournalV1
            & $case.Change $journal
            $json = $journal | ConvertTo-Json -Depth 20

            (Get-RuntimeContractError { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json }) | Should Match $case.Pattern
            (Test-Json -Json $json -SchemaFile $schemaPath -ErrorAction SilentlyContinue) | Should Be $false
        }
    }

    # Scenario: D1 directory states cover present, absent, malformed, and helper-generated inventories.
    # Purpose: Keep the executable reader and JSON Schema aligned on the directory-specific exact shape.
    It 'UnitT182_validates_directory_state_shape_and_inventory_helper' {
        if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'UnitT182 requires PowerShell 7 because Test-Json is unavailable in Windows PowerShell 5.1.' }
        $schemaPath = Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-install-journal-v1.schema.json'
        $journal = Get-TestSwapDirectoryInstallJournalV1
        $json = $journal | ConvertTo-Json -Depth 20
        { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json | Out-Null } | Should Not Throw
        (Test-Json -Json $json -SchemaFile $schemaPath) | Should Be $true

        $inventory = @([pscustomobject]@{ path='a.txt'; sha256=('1' * 64); length=1 })
        $state = Get-AiInstructionsInstallJournalDirectoryState -Inventory $inventory -Identity $journal.operations[0].original.identity
        $state.inventorySha256 | Should Be (Get-AiInstructionsRuntimeInventorySha256V3 -Inventory $inventory)
        $state.entryCount | Should Be 1
        (Get-AiInstructionsInstallJournalDirectoryState -Inventory @() -Identity $journal.operations[0].original.identity).entryCount | Should Be 0

        $cases = @(
            { param($j) $j.operations[0].original | Add-Member -NotePropertyName sha256 -NotePropertyValue ('1' * 64) -Force },
            { param($j) $j.operations[0].original.inventorySha256='ABC' },
            { param($j) $j.operations[0].original.entryCount=1.5 },
            { param($j) $j.operations[0].original=[pscustomobject]@{ exists=$false; identity=$null; inventorySha256=('1' * 64); entryCount=$null } }
        )
        foreach ($change in $cases) {
            $invalid = Get-TestSwapDirectoryInstallJournalV1
            & $change $invalid
            $invalidJson = $invalid | ConvertTo-Json -Depth 20
            { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $invalidJson | Out-Null } | Should Throw
            (Test-Json -Json $invalidJson -SchemaFile $schemaPath -ErrorAction SilentlyContinue) | Should Be $false
        }
        $fileJournal=Get-TestInstallJournalV1
        $fileJournal.operations[0].original=[pscustomobject]@{exists=$true;identity=$fileJournal.operations[0].original.identity;inventorySha256=('1' * 64);entryCount=1}
        $fileJson=$fileJournal|ConvertTo-Json -Depth 20
        { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $fileJson | Out-Null } | Should Throw
        (Test-Json -Json $fileJson -SchemaFile $schemaPath -ErrorAction SilentlyContinue) | Should Be $false
    }

    # Scenario: D1 swap-directory recovery observes original, applied, and foreign directory states.
    # Purpose: Select none, commit, rollback, or refusal using inventory, entry count, and identity evidence.
    It 'UnitT183_decides_all_swap_directory_recovery_outcomes' {
        $journal = Convert-TestInstallJournalToHostPlatform -Journal (Get-TestSwapDirectoryInstallJournalV1)
        $noneDecision = Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations @{ 1=(New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].original -Backup $null) }
        $noneDecision.action | Should Be 'roll-back'
        $noneDecision.operations[0].action | Should Be 'none'
        $terminal=Convert-TestInstallJournalToHostPlatform -Journal (Get-TestSwapDirectoryInstallJournalV1); $terminal.phase='rolled-back'; $terminal.operations[0].state='rolled-back'
        (Get-AiInstructionsInstallRecoveryDecision -Journal $terminal -Observations @{1=(New-TestInstallObservation -Operation $terminal.operations[0] -State $terminal.operations[0].original -Backup $null)}).action | Should Be 'none'

        $journal.phase = 'applied'; $journal.operations[0].state = 'applied'
        $appliedObservation = New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].applied
        (Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations @{ 1=$appliedObservation }).action | Should Be 'commit'

        $journal.phase = 'applying'; $journal.operations[0].state = 'staged'
        (Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations @{ 1=$appliedObservation }).operations[0].action | Should Be 'restore-original'
        $appliedObservation.identity.fileId = '0000ABCD:99999999'
        (Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations @{ 1=$appliedObservation }).action | Should Be 'refuse'
        $appliedObservation = New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].applied
        $appliedObservation.backup.inventorySha256 = '9' * 64
        (Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations @{ 1=$appliedObservation }).action | Should Be 'refuse'
    }

    # Scenario: D1 create-directory records an absent original and a staged directory publication.
    # Purpose: Enforce fresh-install invariants, quarantine ownership, path isolation, and recovery decisions.
    It 'UnitT184_validates_and_recovers_create_directory' {
        $journal = Get-TestCreateDirectoryInstallJournalV1
        { Assert-AiInstructionsInstallJournalV1 -Journal $journal | Out-Null } | Should Not Throw
        $applied = New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].applied -Backup $null
        (Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations @{ 1=$applied }).operations[0].action | Should Be 'remove-applied'
        $absent = New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].original -Backup $null
        (Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations @{ 1=$absent }).operations[0].action | Should Be 'none'
        $applied.inventorySha256 = '9' * 64
        # P7d2-b fix3: a pending create with a foreign target and no backup preserves that target and retains its stage evidence.
        $foreignDecision=Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations @{ 1=$applied }
        $foreignDecision.action | Should Be 'roll-back'
        $foreignDecision.operations[0].action | Should Be 'none'

        $invalidChanges = @(
            { param($j) $j.operations[0].original.exists=$true }, { param($j) $j.operations[0].backupLeaf='bad.backup' },
            { param($j) $j.operations[0].permissions=[pscustomobject]@{kind='windows-sddl';sddl='D:PAI(A;;FA;;;SY)';readOnly=$false} },
            { param($j) $j.operations[0].method='tombstone-rename' }, { param($j) $j.operations[0].quarantineLeaf=$null },
            { param($j) $j.operations[0].quarantineLeaf=$j.operations[0].stageLeaf }
        )
        foreach ($change in $invalidChanges) { $invalid=Get-TestCreateDirectoryInstallJournalV1; & $change $invalid; { Assert-AiInstructionsInstallJournalV1 -Journal $invalid | Out-Null } | Should Throw }
        $fileJournal=Get-TestInstallJournalV1; $fileJournal.operations[0].quarantineLeaf='file.quarantine'; { Assert-AiInstructionsInstallJournalV1 -Journal $fileJournal | Out-Null } | Should Throw
        $journal=Get-TestCreateDirectoryInstallJournalV1; $other=(Get-TestInstallJournalV1).operations[0]; $other.sequence=2; $other.targetRelativePath=$journal.operations[0].targetRelativePath + '/file'; $journal.operations=@($journal.operations[0],$other); { Assert-AiInstructionsInstallJournalV1 -Journal $journal | Out-Null } | Should Throw
    }

    # Scenario: D7 first-journal identity evidence is absent or disagrees with the original rename identity.
    # Purpose: Reject pending records before recovery can rely on incomplete durable ownership evidence.
    It 'UnitT185_enforces_initial_identity_evidence' {
        if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'UnitT185 requires PowerShell 7 because Test-Json is unavailable in Windows PowerShell 5.1.' }
        $schemaPath = Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-install-journal-v1.schema.json'
        $journal=Get-TestInstallJournalV1; $journal.operations[0].state='pending'; $journal.operations[0].backupIdentity=$null; $json=$journal|ConvertTo-Json -Depth 20
        { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json | Out-Null } | Should Throw
        (Test-Json -Json $json -SchemaFile $schemaPath -ErrorAction SilentlyContinue) | Should Be $false
        $journal=Get-TestInstallJournalV1; $journal.operations[0].backupIdentity.fileId='0000ABCD:99999999'
        (Get-RuntimeContractError { Assert-AiInstructionsInstallJournalV1 -Journal $journal }) | Should Match 'must equal original.identity'
    }

    # Scenario: D9 journal-store leaves and transaction-directory identity are checked before use.
    # Purpose: Reserve journal.* and bind parsed journals to their containing transaction directory.
    It 'UnitT186_reserves_journal_store_leaves_and_expected_transaction_id' {
        $leaves=Get-AiInstructionsInstallJournalStoreLeaves
        "$($leaves.directory)|$($leaves.journal)|$($leaves.stage)|$($leaves.previous)" | Should Be '.ai-instructions-txn|journal.json|journal.stage|journal.prev'
        foreach($leaf in @('journal.json','Journal.Prev','JOURNAL')) {
            $journal=Get-TestInstallJournalV1; $journal.operations[0].stageLeaf=$leaf; { Assert-AiInstructionsInstallJournalV1 -Journal $journal | Out-Null } | Should Throw
            $journal=Get-TestInstallJournalV1; $journal.operations[0].backupLeaf=$leaf; { Assert-AiInstructionsInstallJournalV1 -Journal $journal | Out-Null } | Should Throw
        }
        $journal=Get-TestInstallJournalV1; $json=$journal|ConvertTo-Json -Depth 20
        { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json -ExpectedTransactionId $journal.transactionId | Out-Null } | Should Not Throw
        { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json -ExpectedTransactionId ('f' * 32) | Out-Null } | Should Throw
    }

    # Scenario: D9 journal publication advances phase and operation state without changing immutable content.
    # Purpose: Accept only monotonic store transitions and reject metadata or operation rewrites.
    It 'UnitT187_validates_journal_store_transitions' {
        $previous=Get-TestInstallJournalV1; $previous.phase='prepared'; $previous.operations[0].state='pending'; $previous.operations[1].state='pending'
        $next=ConvertFrom-AiInstructionsInstallJournalV1Json -Json ($previous|ConvertTo-Json -Depth 20); $next.phase='applying'; $next.operations[0].state='staged'
        { Assert-AiInstructionsInstallJournalStoreTransition -Previous $previous -Next $next | Out-Null } | Should Not Throw
        $bad=ConvertFrom-AiInstructionsInstallJournalV1Json -Json ($next|ConvertTo-Json -Depth 20); $bad.owner.processId=999; { Assert-AiInstructionsInstallJournalStoreTransition -Previous $next -Next $bad | Out-Null } | Should Throw
        $bad=ConvertFrom-AiInstructionsInstallJournalV1Json -Json ($next|ConvertTo-Json -Depth 20); $bad.operations[0].targetRelativePath='changed'; { Assert-AiInstructionsInstallJournalStoreTransition -Previous $next -Next $bad | Out-Null } | Should Throw
        $bad=ConvertFrom-AiInstructionsInstallJournalV1Json -Json ($next|ConvertTo-Json -Depth 20); $bad.phase='prepared'; { Assert-AiInstructionsInstallJournalStoreTransition -Previous $next -Next $bad | Out-Null } | Should Throw
        $bad=ConvertFrom-AiInstructionsInstallJournalV1Json -Json ($next|ConvertTo-Json -Depth 20); $bad.operations[0].state='pending'; { Assert-AiInstructionsInstallJournalStoreTransition -Previous $next -Next $bad | Out-Null } | Should Throw
    }

    # Scenario: The generic JSON writer is pointed below the private journal store with mixed case.
    # Purpose: Reject the target before creating any directory or file.
    It 'UnitT188_rejects_generic_json_writes_to_the_journal_store' {
        $root=Join-Path $TestDrive 'writer-root'; $path=Join-Path $root '.AI-Instructions-TXN\x\journal.json'
        { Write-AiInstructionsJsonFile -Path $path -Document @{ value=1 } } | Should Throw
        (Test-Path -LiteralPath $root) | Should Be $false
    }

    # Scenario: D3 classifies valid, orphaned, invalid-name, previous-only, and malformed transaction entries.
    # Purpose: Keep full recovery classification, launcher residue mapping, and component disposition closed and deterministic.
    It 'UnitT189_classifies_transaction_residue_and_disposition' {
        $journal=Get-TestInstallJournalV1; $json=$journal|ConvertTo-Json -Depth 20; $name=$journal.transactionId
        $cases=@(
            @{ Name=$name; Entry='directory'; JKind='file'; Json=$json; PKind=$null; PJson=$null; Expected='valid-journal' },
            @{ Name=$name; Entry='directory'; JKind=$null; Json=$null; PKind='file'; PJson=$json; Expected='valid-journal' },
            @{ Name=$name; Entry='directory'; JKind=$null; Json=$null; PKind=$null; PJson=$null; Expected='orphan-without-journal' },
            @{ Name=$name.ToUpperInvariant(); Entry='directory'; JKind='file'; Json=$json; PKind=$null; PJson=$null; Expected='invalid-name' },
            @{ Name=$name; Entry='reparse-point'; JKind='file'; Json=$json; PKind=$null; PJson=$null; Expected='invalid-name' },
            @{ Name=$name; Entry='file'; JKind='file'; Json=$json; PKind=$null; PJson=$null; Expected='invalid-name' },
            @{ Name=$name; Entry='directory'; JKind='reparse-point'; Json=$null; PKind=$null; PJson=$null; Expected='malformed-journal' },
            @{ Name=$name; Entry='directory'; JKind='file'; Json='{'; PKind='file'; PJson=$json; Expected='malformed-journal' },
            @{ Name=('f' * 32); Entry='directory'; JKind='file'; Json=$json; PKind=$null; PJson=$null; Expected='malformed-journal' }
        )
        foreach($case in $cases) {
            $result=Get-AiInstructionsInstallTransactionClassification -Name $case.Name -EntryKind $case.Entry -JournalEntryKind $case.JKind -JournalJson $case.Json -PreviousJournalEntryKind $case.PKind -PreviousJournalJson $case.PJson
            $result.classification | Should Be $case.Expected
            $minimal=Get-AiInstructionsInstallTransactionResidueKind -Name $case.Name -EntryKind $case.Entry -JournalEntryKind $case.JKind -PreviousJournalEntryKind $case.PKind
            $mapped=if($case.Expected -eq 'invalid-name'){'invalid-name'}elseif($case.Expected -eq 'orphan-without-journal'){'orphan-without-journal'}else{'journal-present'}
            $minimal | Should Be $mapped
        }
        (Get-AiInstructionsInstallTransactionDisposition valid-journal installer).action | Should Be 'recover'
        (Get-AiInstructionsInstallTransactionDisposition orphan-without-journal installer).action | Should Be 'purge-orphan'
        foreach($classification in @('malformed-journal','invalid-name','journal-present')) { (Get-AiInstructionsInstallTransactionDisposition $classification installer).refusalCode | Should Be 'interrupted-install' }
        foreach($component in @('launcher','updater')) { foreach($classification in @('valid-journal','orphan-without-journal','malformed-journal','invalid-name','journal-present')) { (Get-AiInstructionsInstallTransactionDisposition $classification $component).refusalCode | Should Be 'interrupted-install' } }
    }

    if ($env:OS -eq 'Windows_NT' -and $null -ne (Get-Command powershell.exe -ErrorAction SilentlyContinue)) {
        # Scenario: The stable launcher embeds the minimal D3 classifier in native Windows PowerShell 5.1.
        # Purpose: Prove the function body has no module dependency or PowerShell 7-only syntax.
        It 'UnitT190_runs_the_minimal_residue_classifier_in_windows_powershell_5_1' {
            $tokens=$null; $errors=$null; $ast=[Management.Automation.Language.Parser]::ParseFile($script:RuntimeContractModule,[ref]$tokens,[ref]$errors)
            $functionAst=@($ast.FindAll({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Get-AiInstructionsInstallTransactionResidueKind'},$true))[0]
            $scriptPath=Join-Path $TestDrive 'residue-5.1.ps1'
            [IO.File]::WriteAllText($scriptPath,$functionAst.Extent.Text + "`nGet-AiInstructionsInstallTransactionResidueKind -Name $('a' * 32) -EntryKind directory -JournalEntryKind file -PreviousJournalEntryKind `$null",[Text.UTF8Encoding]::new($false))
            $result=& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $scriptPath
            $LASTEXITCODE | Should Be 0
            ($result -join '').Trim() | Should Be 'journal-present'
        }
    }

    # Scenario: D8 converts strict refusal, cleanup, commit, and reverse rollback decisions into primitive-only plans.
    # Purpose: Keep target mutation authority explicit and sequence rollback operations from last to first.
    It 'UnitT191_builds_strict_recovery_plans' {
        $journal=Get-TestInstallJournalV1
        $refuse=[pscustomobject]@{action='refuse';reasons=@('x');operations=@($journal.operations|ForEach-Object{[pscustomobject]@{sequence=$_.sequence;action='keep'}})}
        $plan=Get-AiInstructionsInstallRecoveryPlan $journal $refuse; $plan.mutatesTargets|Should Be $false; @($plan.steps).Count|Should Be 0
        $committedJournal=ConvertFrom-AiInstructionsInstallJournalV1Json -Json ($journal|ConvertTo-Json -Depth 20)
        $committedJournal.phase='committed'; foreach($operation in $committedJournal.operations) { $operation.state='applied' }
        $none=[pscustomobject]@{action='none';reasons=@();operations=@($committedJournal.operations|ForEach-Object{[pscustomobject]@{sequence=$_.sequence;action='keep'}})}
        $nonePlan=Get-AiInstructionsInstallRecoveryPlan $committedJournal $none
        $nonePlan.steps[0].step | Should Be 'cleanup-transaction'; $nonePlan.steps[0].primitive | Should Be 'Remove-PlatformOwnedDirectoryTree'
        $appliedJournal=ConvertFrom-AiInstructionsInstallJournalV1Json -Json ($journal|ConvertTo-Json -Depth 20)
        $appliedJournal.phase='applied'; foreach($operation in $appliedJournal.operations) { $operation.state='applied' }
        $commit=[pscustomobject]@{action='commit';reasons=@();operations=@($appliedJournal.operations|ForEach-Object{[pscustomobject]@{sequence=$_.sequence;action='keep'}})}
        $commitPlan=Get-AiInstructionsInstallRecoveryPlan $appliedJournal $commit; $commitPlan.steps[0].phase|Should Be 'committed'; @($commitPlan.steps|Where-Object step -eq 'cleanup-artifact').Count|Should BeGreaterThan 0
        @($commitPlan.steps|Where-Object step -eq 'cleanup-transaction')[0].primitive | Should Be 'Remove-PlatformOwnedDirectoryTree'
        $rollback=[pscustomobject]@{action='roll-back';reasons=@();operations=@([pscustomobject]@{sequence=1;action='restore-original'},[pscustomobject]@{sequence=2;action='remove-applied'})}
        $rollbackPlan=Get-AiInstructionsInstallRecoveryPlan $journal $rollback; $rollbackPlan.mutatesTargets|Should Be $true; (@($rollbackPlan.steps|Where-Object step -eq 'operation').sequence -join ',')|Should Be '2,1,1'
        (@($rollbackPlan.steps|Where-Object step -eq 'operation').primitive -join ',')|Should Be 'Remove-PlatformOwnedFile,Publish-PlatformFile,Set-PlatformPermissions'
        $directoryJournal=Get-TestSwapDirectoryInstallJournalV1
        $directoryRollback=[pscustomobject]@{action='roll-back';reasons=@();operations=@([pscustomobject]@{sequence=1;action='restore-original'})}
        $directoryStep=@((Get-AiInstructionsInstallRecoveryPlan $directoryJournal $directoryRollback).steps|Where-Object step -eq 'operation')[0]
        $directoryStep.primitive|Should Be 'Move-PlatformOwnedDirectory'; $directoryStep.quarantineLeaf|Should Be $directoryJournal.operations[0].quarantineLeaf
        $createDirectory=Get-TestCreateDirectoryInstallJournalV1
        $createRollback=[pscustomobject]@{action='roll-back';reasons=@();operations=@([pscustomobject]@{sequence=1;action='remove-applied'})}
        @((Get-AiInstructionsInstallRecoveryPlan $createDirectory $createRollback).steps|Where-Object step -eq 'operation')[0].primitive|Should Be 'Move-PlatformOwnedDirectory'
        foreach($bad in @(
            [pscustomobject]@{action='commit';reasons=@();operations=@([pscustomobject]@{action='keep'},[pscustomobject]@{sequence=2;action='keep'})},
            [pscustomobject]@{action='commit';reasons=@();operations=@([pscustomobject]@{sequence=1;action='none'},[pscustomobject]@{sequence=2;action='keep'})},
            [pscustomobject]@{action='roll-back';reasons=@();operations=@([pscustomobject]@{sequence=1;action='keep'},[pscustomobject]@{sequence=2;action='none'})},
            [pscustomobject]@{action='unknown';reasons=@();operations=@()}
        )) { { Get-AiInstructionsInstallRecoveryPlan $journal $bad | Out-Null } | Should Throw }
    }

    # Scenario: D16 refusal codes travel as typed exceptions, error records, inner exceptions, and stderr strings.
    # Purpose: Preserve the closed refusal vocabulary across in-process and cross-process boundaries.
    It 'UnitT192_round_trips_typed_refusal_codes' {
        $expected=@('capability-unavailable','platform-mismatch','downgrade-refused','mixed-generation','unsupported-version','closure-invalid','interrupted-install','projection-runtime-unavailable','runtime-baseline-unavailable')
        (@(Get-AiInstructionsRefusalCodes)-join ',') | Should Be ($expected-join ',')
        $exception=New-AiInstructionsRefusalException -Code interrupted-install -Message 'Stopped'
        $exception.GetType().FullName | Should Be 'SyuanTsai.AiInstructions.AiInstructionsRefusalException'
        $exception.Code | Should Be 'interrupted-install'
        $exception.Message | Should Match '\[ai-instructions-refusal-code=interrupted-install\]$'
        (Get-AiInstructionsRefusalCode $exception) | Should Be 'interrupted-install'
        try { throw $exception } catch { (Get-AiInstructionsRefusalCode $_) | Should Be 'interrupted-install' }
        $outer=[InvalidOperationException]::new('outer',$exception); (Get-AiInstructionsRefusalCode $outer) | Should Be 'interrupted-install'
        (Get-AiInstructionsRefusalCode 'failure [ai-instructions-refusal-code=closure-invalid]') | Should Be 'closure-invalid'
        (Get-AiInstructionsRefusalCode 'failure [ai-instructions-refusal-code=unknown]') | Should BeNullOrEmpty
        { New-AiInstructionsRefusalException -Code unknown -Message x | Out-Null } | Should Throw
    }

    # Scenario: P7d1 adds a closed set of public pure helpers to the runtime contract module.
    # Purpose: Prevent a later export-list edit from silently hiding an implemented contract API.
    It 'UnitT193_exports_all_p7d1_contract_helpers' {
        $expected=@('Get-AiInstructionsInstallJournalDirectoryState','Get-AiInstructionsInstallJournalStoreLeaves','Assert-AiInstructionsInstallJournalStoreTransition','Get-AiInstructionsInstallTransactionClassification','Get-AiInstructionsInstallTransactionResidueKind','Get-AiInstructionsInstallTransactionDisposition','Get-AiInstructionsInstallRecoveryPlan','Get-AiInstructionsRefusalCodes','New-AiInstructionsRefusalException','Get-AiInstructionsRefusalCode')
        $commands=@((Get-Command -Module ai-instructions-runtime-contract).Name)
        foreach($name in $expected) { $commands -contains $name | Should Be $true }
    }

    # Scenario: Both journal.json and journal.prev exist while classifying an interrupted transaction directory.
    # Purpose: Accept only a valid previous journal followed by a valid monotonic store transition to the current journal.
    It 'UnitT194_validates_previous_to_current_journal_store_transition' {
        $previous=Get-TestInstallJournalV1
        $previous.phase='prepared'
        foreach($operation in $previous.operations) { $operation.state='pending' }
        $current=ConvertFrom-AiInstructionsInstallJournalV1Json -Json ($previous|ConvertTo-Json -Depth 20)
        $current.phase='applying'
        $current.operations[0].state='applied'
        $name=$current.transactionId
        $currentJson=$current|ConvertTo-Json -Depth 20
        $previousJson=$previous|ConvertTo-Json -Depth 20

        $valid=Get-AiInstructionsInstallTransactionClassification -Name $name -EntryKind directory -JournalEntryKind file -JournalJson $currentJson -PreviousJournalEntryKind file -PreviousJournalJson $previousJson
        $valid.classification | Should Be 'valid-journal'
        $valid.journalLeaf | Should Be 'journal.json'

        $cases=@(
            @{ Kind='directory'; Json=$previousJson; Current=$currentJson; Reason='previous journal' },
            @{ Kind='file'; Json='{'; Current=$currentJson; Reason='previous journal' },
            @{ Kind='file'; Json=((ConvertFrom-Json $previousJson)|ForEach-Object{$_.transactionId='f'*32;$_}|ConvertTo-Json -Depth 20); Current=$currentJson; Reason='previous journal' },
            @{ Kind='file'; Json=$previousJson; Current=((ConvertFrom-Json $currentJson)|ForEach-Object{$_.operations[0].targetRelativePath='changed';$_}|ConvertTo-Json -Depth 20); Reason='transition' },
            @{ Kind='file'; Json=$currentJson; Current=$previousJson; Reason='transition' }
        )
        foreach($case in $cases) {
            $result=Get-AiInstructionsInstallTransactionClassification -Name $name -EntryKind directory -JournalEntryKind file -JournalJson $case.Current -PreviousJournalEntryKind $case.Kind -PreviousJournalJson $case.Json
            $result.classification | Should Be 'malformed-journal'
            $result.reason | Should Match $case.Reason
        }
    }

    # Scenario: Rollback resumes from an applying journal with applied and pending operations, including an already-restored applied operation.
    # Purpose: Persist each rolled-back operation state before the terminal phase and keep every journal-store transition valid.
    It 'UnitT195_persists_rollback_operation_states_before_terminal_phase' {
        $journal=Get-TestInstallJournalV1
        $journal.phase='applying'
        $journal.operations[0].state='applied'
        $journal.operations[1].state='pending'
        $decision=[pscustomobject]@{action='roll-back';reasons=@();operations=@(
            [pscustomobject]@{sequence=1;action='restore-original'},
            [pscustomobject]@{sequence=2;action='none'}
        )}
        $plan=Get-AiInstructionsInstallRecoveryPlan -Journal $journal -Decision $decision
        (@($plan.steps|ForEach-Object{"$($_.step):$($_.sequence):$($_.action):$($_.state):$($_.phase)"}) -join '|') | Should Match 'operation:1:restore-original::\|operation:1:restore-permissions::\|write-operation-state:1::rolled-back:'
        @($plan.steps|Where-Object step -eq 'cleanup-transaction')[0].primitive | Should Be 'Remove-PlatformOwnedDirectoryTree'

        $working=ConvertFrom-AiInstructionsInstallJournalV1Json -Json ($journal|ConvertTo-Json -Depth 20)
        foreach($step in @($plan.steps|Where-Object { $_.step -in @('write-phase','write-operation-state') })) {
            $next=ConvertFrom-AiInstructionsInstallJournalV1Json -Json ($working|ConvertTo-Json -Depth 20)
            if($step.step -eq 'write-phase') { $next.phase=$step.phase }
            else { @($next.operations|Where-Object sequence -eq $step.sequence)[0].state=$step.state }
            { Assert-AiInstructionsInstallJournalStoreTransition -Previous $working -Next $next | Out-Null } | Should Not Throw
            $working=$next
        }
        $working.phase | Should Be 'rolled-back'
        { ConvertFrom-AiInstructionsInstallJournalV1Json -Json ($working|ConvertTo-Json -Depth 20) | Out-Null } | Should Not Throw

        $alreadyRestored=Get-TestInstallJournalV1
        $alreadyRestored.phase='applying'
        foreach($operation in $alreadyRestored.operations) { $operation.state='applied' }
        $noneDecision=[pscustomobject]@{action='roll-back';reasons=@();operations=@($alreadyRestored.operations|ForEach-Object{[pscustomobject]@{sequence=$_.sequence;action='none'}})}
        $stateSteps=@((Get-AiInstructionsInstallRecoveryPlan -Journal $alreadyRestored -Decision $noneDecision).steps|Where-Object step -eq 'write-operation-state')
        ($stateSteps.sequence -join ',') | Should Be '2,1'
        ($stateSteps.state -join ',') | Should Be 'rolled-back,rolled-back'
    }

    # Scenario: A directory link aliases either a transaction journal directory or an ordinary directory.
    # Purpose: Reject physical journal-store aliases before mutation while preserving supported writes through ordinary links.
    It 'UnitT196_resolves_directory_links_before_generic_json_writes' {
        $root=Join-Path $TestDrive 'writer-link-root'
        $transactionDirectory=Join-Path (Join-Path $root '.ai-instructions-txn') '0123456789abcdef0123456789abcdef'
        $ordinaryDirectory=Join-Path $root 'ordinary-target'
        $journalAlias=Join-Path $root 'journal-alias'
        $ordinaryAlias=Join-Path $root 'ordinary-alias'
        New-Item -ItemType Directory -Force -Path $transactionDirectory,$ordinaryDirectory | Out-Null
        $linkType=if($env:OS -eq 'Windows_NT'){'Junction'}else{'SymbolicLink'}
        New-Item -ItemType $linkType -Path $journalAlias -Target $transactionDirectory | Out-Null
        New-Item -ItemType $linkType -Path $ordinaryAlias -Target $ordinaryDirectory | Out-Null

        { Write-AiInstructionsJsonFile -Path (Join-Path $journalAlias 'journal.json') -Document @{ value=1 } } | Should Throw
        @(Get-ChildItem -Force -LiteralPath $transactionDirectory).Count | Should Be 0

        $ordinaryPath=Join-Path $ordinaryAlias 'document.json'
        { Write-AiInstructionsJsonFile -Path $ordinaryPath -Document @{ value=2 } } | Should Not Throw
        (Get-Content -Raw -LiteralPath (Join-Path $ordinaryDirectory 'document.json') | ConvertFrom-Json).value | Should Be 2
    }

    # Scenario: Text contains an obsolete refusal marker before the authoritative marker appended at the end.
    # Purpose: Parse only the last marker and never fall back when that final code is outside the closed vocabulary.
    It 'UnitT197_uses_the_last_refusal_marker_in_text' {
        (Get-AiInstructionsRefusalCode 'old [ai-instructions-refusal-code=closure-invalid] final [ai-instructions-refusal-code=interrupted-install]') | Should Be 'interrupted-install'
        (Get-AiInstructionsRefusalCode 'old [ai-instructions-refusal-code=closure-invalid] final [ai-instructions-refusal-code=unknown]') | Should BeNullOrEmpty
    }

    # Scenario: Equivalent journals serialize immutable objects and nested operation fields in different property orders.
    # Purpose: Compare JSON values recursively by meaning while still rejecting an immutable nested value change.
    It 'UnitT198_compares_store_transition_fields_by_json_semantics' {
        $previous=Get-TestInstallJournalV1
        $next=ConvertFrom-AiInstructionsInstallJournalV1Json -Json ($previous|ConvertTo-Json -Depth 20)
        $next.owner=[pscustomobject][ordered]@{ processStartIdentity=$next.owner.processStartIdentity; processId=[decimal]$next.owner.processId; component=$next.owner.component }
        $operation=$next.operations[0]
        $operation.original=[pscustomobject][ordered]@{
            identity=[pscustomobject][ordered]@{ fileId=$operation.original.identity.fileId; device=$operation.original.identity.device; kind=$operation.original.identity.kind }
            length=[decimal]$operation.original.length
            sha256=$operation.original.sha256
            exists=$operation.original.exists
        }
        $next.operations[0]=[pscustomobject][ordered]@{
            state=$operation.state; applied=$operation.applied; permissions=$operation.permissions; backupIdentity=$operation.backupIdentity
            original=$operation.original; quarantineLeaf=$operation.quarantineLeaf; backupLeaf=$operation.backupLeaf; stageLeaf=$operation.stageLeaf
            targetRelativePath=$operation.targetRelativePath; method=$operation.method; kind=$operation.kind; sequence=$operation.sequence
        }

        { Assert-AiInstructionsInstallJournalStoreTransition -Previous $previous -Next $next | Out-Null } | Should Not Throw
        $next.operations[0].original.identity.fileId='changed'
        { Assert-AiInstructionsInstallJournalStoreTransition -Previous $previous -Next $next | Out-Null } | Should Throw
    }

    # Scenario: A write-file stage rename crashes after moving the original to backup, leaving the target absent during applying or applied.
    # Purpose: Restore a valid original backup, preserve an unpublished external state when backup evidence is absent/invalid, and still refuse terminal drift.
    It 'UnitT199_restores_target_absent_write_file_only_from_a_valid_backup' {
        foreach($phase in @('applying','applied')) {
            $journal=Get-TestInstallJournalV1
            $journal.operations=@($journal.operations[0])
            $journal.phase=$phase
            $journal.operations[0].state=if($phase -eq 'applied'){'applied'}else{'staged'}
            $absent=[pscustomobject]@{exists=$false;sha256=$null;length=$null;identity=$null}
            $observation=New-TestInstallObservation -Operation $journal.operations[0] -State $absent

            $decision=Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations @{1=$observation}
            $decision.action | Should Be 'roll-back'
            $decision.operations[0].action | Should Be 'restore-original'
        }

        $journal=Get-TestInstallJournalV1
        $journal.operations=@($journal.operations[0])
        $journal.phase='applying'
        $journal.operations[0].state='staged'
        $absent=[pscustomobject]@{exists=$false;sha256=$null;length=$null;identity=$null}
        $observation=New-TestInstallObservation -Operation $journal.operations[0] -State $absent -Backup $null
        # P7d2-b fix3: an unpublished staged operation with no original backup does not own the target state and retains artifacts instead of refusing the whole rollback.
        $decision=Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations @{1=$observation}
        $decision.action | Should Be 'roll-back'
        $decision.operations[0].action | Should Be 'none'

        $observation=New-TestInstallObservation -Operation $journal.operations[0] -State $absent
        $observation.backup.sha256='9' * 64
        $decision=Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations @{1=$observation}
        $decision.action | Should Be 'roll-back'
        $decision.operations[0].action | Should Be 'none'

        $observation=New-TestInstallObservation -Operation $journal.operations[0] -State $absent
        $observation.backup.identity.fileId='0000ABCD:99999999'
        $decision=Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations @{1=$observation}
        $decision.action | Should Be 'roll-back'
        $decision.operations[0].action | Should Be 'none'

        $journal.phase='rolled-back'
        $journal.operations[0].state='rolled-back'
        $observation=New-TestInstallObservation -Operation $journal.operations[0] -State $absent
        (Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations @{1=$observation}).action | Should Be 'refuse'
    }

    # Scenario: A swap-directory stage rename crashes after moving the original to backup, leaving the target absent during applying or applied.
    # Purpose: Restore a valid original directory, preserve an unpublished external state when backup evidence is absent/invalid, and still refuse terminal drift.
    It 'UnitT200_restores_target_absent_swap_directory_only_from_a_valid_backup' {
        foreach($phase in @('applying','applied')) {
            $journal=Get-TestSwapDirectoryInstallJournalV1
            $journal.phase=$phase
            $journal.operations[0].state=if($phase -eq 'applied'){'applied'}else{'staged'}
            $absent=[pscustomobject]@{exists=$false;identity=$null;inventorySha256=$null;entryCount=$null}
            $observation=New-TestInstallObservation -Operation $journal.operations[0] -State $absent

            $decision=Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations @{1=$observation}
            $decision.action | Should Be 'roll-back'
            $decision.operations[0].action | Should Be 'restore-original'
        }

        $journal=Get-TestSwapDirectoryInstallJournalV1
        $journal.phase='applying'
        $journal.operations[0].state='staged'
        $absent=[pscustomobject]@{exists=$false;identity=$null;inventorySha256=$null;entryCount=$null}
        $observation=New-TestInstallObservation -Operation $journal.operations[0] -State $absent -Backup $null
        # P7d2-b fix3: the staged directory was not published, so absent/invalid backup evidence retains artifacts without touching the target.
        $decision=Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations @{1=$observation}
        $decision.action | Should Be 'roll-back'
        $decision.operations[0].action | Should Be 'none'

        $observation=New-TestInstallObservation -Operation $journal.operations[0] -State $absent
        $observation.backup.inventorySha256='9' * 64
        $decision=Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations @{1=$observation}
        $decision.action | Should Be 'roll-back'
        $decision.operations[0].action | Should Be 'none'

        $observation=New-TestInstallObservation -Operation $journal.operations[0] -State $absent
        $observation.backup.identity.fileId='0000ABCD:99999999'
        $decision=Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations @{1=$observation}
        $decision.action | Should Be 'roll-back'
        $decision.operations[0].action | Should Be 'none'

        $journal.phase='rolled-back'
        $journal.operations[0].state='rolled-back'
        $observation=New-TestInstallObservation -Operation $journal.operations[0] -State $absent
        (Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations @{1=$observation}).action | Should Be 'refuse'
    }

    # Scenario: Text contains an earlier valid refusal marker and a final marker with an invalid, empty, or differently cased payload.
    # Purpose: Use only the final marker payload and reject every payload that is not an ordinal match for the closed refusal vocabulary.
    It 'UnitT201_rejects_invalid_final_refusal_marker_payloads' {
        $invalidCases=@(
            'old [ai-instructions-refusal-code=closure-invalid] final [ai-instructions-refusal-code=unknown_2]',
            'old [ai-instructions-refusal-code=closure-invalid] final [ai-instructions-refusal-code=]',
            'old [ai-instructions-refusal-code=closure-invalid] final [ai-instructions-refusal-code=Interrupted-Install]'
        )
        foreach($text in $invalidCases) { (Get-AiInstructionsRefusalCode $text) | Should BeNullOrEmpty }
        (Get-AiInstructionsRefusalCode 'old [ai-instructions-refusal-code=closure-invalid] final [ai-instructions-refusal-code=interrupted-install]') | Should Be 'interrupted-install'
    }

    # Scenario: A recovery plan receives operation actions or a decision action that is incompatible with the validated journal.
    # Purpose: Reject impossible action/journal pairs before producing steps while preserving plans from the recovery decision helper.
    It 'UnitT202_rejects_recovery_actions_incompatible_with_the_journal' {
        $writeFileJournal=Get-TestInstallJournalV1
        $writeFileJournal.operations=@($writeFileJournal.operations[0])
        $createDirectoryJournal=Get-TestCreateDirectoryInstallJournalV1
        $createFileJournal=Get-TestInstallJournalV1
        $createFileJournal.operations=@($createFileJournal.operations[1])
        $createFileJournal.operations[0].sequence=1
        $createFileJournal.operations[0].permissions=$writeFileJournal.operations[0].permissions
        $nullPermissionsJournal=Get-TestCreateDirectoryInstallJournalV1

        $committedJournal=Get-TestInstallJournalV1
        $committedJournal.phase='committed'
        foreach($operation in $committedJournal.operations) { $operation.state='applied' }
        $applyingJournal=Get-TestInstallJournalV1

        $cases=@(
            @{ Journal=$writeFileJournal; DecisionAction='roll-back'; OperationActions=@('remove-applied') },
            @{ Journal=$createDirectoryJournal; DecisionAction='roll-back'; OperationActions=@('restore-original') },
            @{ Journal=$createFileJournal; DecisionAction='roll-back'; OperationActions=@('restore-permissions') },
            @{ Journal=$nullPermissionsJournal; DecisionAction='roll-back'; OperationActions=@('restore-permissions') },
            @{ Journal=$committedJournal; DecisionAction='roll-back'; OperationActions=@('restore-original','remove-applied') },
            @{ Journal=$applyingJournal; DecisionAction='commit'; OperationActions=@('keep','keep') },
            @{ Journal=$applyingJournal; DecisionAction='none'; OperationActions=@('keep','keep') }
        )
        foreach($case in $cases) {
            $operations=@()
            for($index=0;$index -lt @($case.Journal.operations).Count;$index++) {
                $operations += [pscustomobject]@{sequence=$case.Journal.operations[$index].sequence;action=$case.OperationActions[$index]}
            }
            $decision=[pscustomobject]@{action=$case.DecisionAction;reasons=@();operations=$operations}
            { Get-AiInstructionsInstallRecoveryPlan -Journal $case.Journal -Decision $decision | Out-Null } | Should Throw
        }

        $journal=Get-TestInstallJournalV1
        $observations=@{
            1=New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].applied
            2=New-TestInstallObservation -Operation $journal.operations[1] -State $journal.operations[1].original
        }
        $decision=Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $observations
        { Get-AiInstructionsInstallRecoveryPlan -Journal $journal -Decision $decision | Out-Null } | Should Not Throw
    }

    # Scenario: A write-file or swap-directory rollback restores an original backup whose recorded permissions may have drifted.
    # Purpose: Restore the original permission snapshot after publishing or moving the backup and before persisting rolled-back operation state.
    It 'UnitT203_restores_original_permissions_before_persisting_rolled_back_state' {
        $cases=@(
            @{ Journal=Get-TestInstallJournalV1; Primitive='Publish-PlatformFile' },
            @{ Journal=Get-TestSwapDirectoryInstallJournalV1; Primitive='Move-PlatformOwnedDirectory' }
        )
        $cases[0].Journal.operations=@($cases[0].Journal.operations[0])

        foreach($case in $cases) {
            $journal=$case.Journal
            $decision=[pscustomobject]@{action='roll-back';reasons=@();operations=@(
                [pscustomobject]@{sequence=1;action='restore-original'}
            )}

            $plan=Get-AiInstructionsInstallRecoveryPlan -Journal $journal -Decision $decision
            $steps=@($plan.steps)

            $steps.Count | Should Be 6
            $steps[1].step | Should Be 'operation'
            $steps[1].action | Should Be 'restore-original'
            $steps[1].primitive | Should Be $case.Primitive
            $steps[2].step | Should Be 'operation'
            $steps[2].sequence | Should Be 1
            $steps[2].action | Should Be 'restore-permissions'
            $steps[2].kind | Should Be $journal.operations[0].kind
            $steps[2].targetRelativePath | Should Be $journal.operations[0].targetRelativePath
            $steps[2].primitive | Should Be 'Set-PlatformPermissions'
            $steps[2].snapshot | Should Be $journal.operations[0].permissions
            $steps[3].step | Should Be 'write-operation-state'
            $steps[3].sequence | Should Be 1
            $steps[3].state | Should Be 'rolled-back'
        }
    }

    # Register only on the native host; ACE payload and DACL protection semantics are intrinsically Windows-only.
    if ($IsWindows) {
    # Scenario: A Windows rollback journal records AI while readback clears only AI, then separate observations change an ACE or P.
    # Purpose: Ignore the informational AI control bit but keep ACE sequence/flags/mask/SID and DACL protection authoritative.
    It 'UnitT204_ignores_AI_only_and_rejects_ACE_or_protection_drift_in_recovery' {
        $expectedSddl='D:PAI(A;ID;FR;;;BU)(A;;FA;;;SY)'
        $observedWithoutAi='D:P(A;ID;FR;;;BU)(A;;FA;;;SY)'

        $journal=Get-TestInstallJournalV1
        $journal.phase='rolling-back'
        $journal.operations=@($journal.operations[0])
        $journal.operations[0].permissions.sddl=$expectedSddl
        $observations=@{1=New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].original}
        $observations[1].permissions.sddl=$observedWithoutAi
        $matching=Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $observations
        $matching.action | Should Be 'roll-back'
        $matching.operations[0].action | Should Be 'none'

        foreach($differentSddl in @(
            'D:P(A;ID;FW;;;BU)(A;;FA;;;SY)',
            'D:(A;ID;FR;;;BU)(A;;FA;;;SY)'
        )) {
            $journal=Get-TestInstallJournalV1
            $journal.phase='rolling-back'
            $journal.operations=@($journal.operations[0])
            $journal.operations[0].permissions.sddl=$expectedSddl
            $observations=@{1=New-TestInstallObservation -Operation $journal.operations[0] -State $journal.operations[0].original}
            $observations[1].permissions.sddl=$differentSddl
            $different=Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $observations
            $different.action | Should Be 'roll-back'
            $different.operations[0].action | Should Be 'restore-permissions'
        }
    }

    # Scenario: DACL policies differ only in generic spelling or AI, or differ in ACE application data, object GUIDs, and order.
    # Purpose: Compare each normalized ACE's complete binary payload while keeping the D1 AI exception and generic file-right mapping.
    It 'UnitT205_compares_the_complete_normalized_ACE_binary_payload' {
        $daclModule=Import-Module (Join-Path $script:RepositoryRoot 'scripts\WindowsDacl.psm1') -PassThru -Scope Local -Force
        $compare=$daclModule.ExportedCommands['Test-WindowsDaclEquivalent']
        $conditionalFinance='D:(XA;;FR;;;WD;(@User.Department == "Finance"))'
        $conditionalLegal='D:(XA;;FR;;;WD;(@User.Department == "Legal"))'
        $objectFinance='D:(ZA;;FR;00112233-4455-6677-8899-aabbccddeeff;;WD;(@User.Department == "Finance"))'
        $objectPartner='D:(ZA;;FR;00112233-4455-6677-8899-aabbccddeeff;;WD;(@User.Department == "Partner"))'

        (& $compare -FirstSddl $conditionalFinance -SecondSddl $conditionalLegal) | Should Be $false
        (& $compare -FirstSddl 'D:(OA;;FR;00112233-4455-6677-8899-aabbccddeeff;;WD)' -SecondSddl 'D:(OA;;FR;11112233-4455-6677-8899-aabbccddeeff;;WD)') | Should Be $false
        (& $compare -FirstSddl $objectFinance -SecondSddl $objectPartner) | Should Be $false
        (& $compare -FirstSddl $objectFinance -SecondSddl $objectFinance) | Should Be $true
        (& $compare -FirstSddl 'D:(A;;GR;;;WD)' -SecondSddl 'D:(A;;FR;;;WD)') | Should Be $true
        (& $compare -FirstSddl 'D:AI(A;;FR;;;WD)' -SecondSddl 'D:(A;;FR;;;WD)') | Should Be $true
        (& $compare -FirstSddl 'D:(A;;FR;;;WD)(A;;FA;;;SY)' -SecondSddl 'D:(A;;FA;;;SY)(A;;FR;;;WD)') | Should Be $false
    }
    }

    # Scenario: A runtime bundle declares directory-publication as a target-host requirement.
    # Purpose: Keep the strict runtime reader synchronized with the schema capability enum.
    It 'UnitT206_accepts_directory_publication_as_a_known_runtime_capability' {
        $fixture=New-TestRuntimeV3Fixture -Path (Join-Path $TestDrive 'runtime-v3-directory-publication')
        $configuration=Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'catalog\examples\ai-instructions-sync-v5.example.json')|ConvertFrom-Json
        $fixture.Bundle.requiredCapabilities=@('directory-lease','file-lease','file-identity','lock','publication','owned-file-removal','permissions','directory-publication')
        {Assert-AiInstructionsRuntimeBundleV3 -Bundle $fixture.Bundle -Configuration $configuration -RuntimeRoot $fixture.Root}|Should Not Throw
        $schema=Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'catalog\schemas\runtime-bundle-v3.schema.json')|ConvertFrom-Json
        @($schema.properties.requiredCapabilities.items.enum)|Should Contain 'directory-publication'
    }

    # Scenario: A create-file operation records the permissions already applied and verified on its stage file.
    # Purpose: Accept a legal non-null snapshot while preserving null as the other valid create-file form.
    It 'UnitT207_accepts_create_file_with_a_non_null_permission_snapshot' {
        if($PSVersionTable.PSVersion.Major -lt 7){throw 'UnitT207 requires PowerShell 7 because Test-Json is unavailable in Windows PowerShell 5.1.'}
        $journal=Get-TestInstallJournalV1
        $journal.operations[1].permissions=$journal.operations[0].permissions
        $json=$journal|ConvertTo-Json -Depth 20
        $schemaPath=Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-install-journal-v1.schema.json'
        {ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json|Out-Null}|Should Not Throw
        (Test-Json -Json $json -SchemaFile $schemaPath -ErrorAction SilentlyContinue)|Should Be $true
    }

    # Scenario: USER projection coordinator persists an install journal v1 under USER home.
    # Purpose: Add the component without a schema bump and bind its historical global USER lock basename.
    It 'UnitT209_accepts_user_reconciler_with_the_fixed_USER_lock_leaf' {
        $journal=Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'catalog\examples\ai-instructions-user-reconciler-journal-v1.example.json')|ConvertFrom-Json -DateKind String
        $parsed=ConvertFrom-AiInstructionsInstallJournalV1Json -Json ($journal|ConvertTo-Json -Depth 20)
        $parsed.owner.component | Should Be 'user-reconciler'
        $parsed.lock.leaf | Should Be 'update-agent-environment.lock'
    }

    # Scenario: A USER reconciler journal names another lock or omits the previous manifest digest.
    # Purpose: Keep lock-parent derivation and F2 generation evidence closed under journal v1.
    It 'UnitT210_rejects_user_reconciler_lock_or_previous_manifest_digest_drift' {
        $journal=Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'catalog\examples\ai-instructions-user-reconciler-journal-v1.example.json')|ConvertFrom-Json -DateKind String
        $journal.lock.leaf='another.lock'
        { Assert-AiInstructionsInstallJournalV1 $journal | Out-Null } | Should Throw
        $journal.lock.leaf='update-agent-environment.lock'
        $journal.generation.previousBundleSha256=$null
        { Assert-AiInstructionsInstallJournalV1 $journal | Out-Null } | Should Throw
    }

    # Scenario: Recovery evaluates a USER reconciler journal using the same exact-state decision contract.
    # Purpose: Prove the additive component does not fork D8 recovery semantics.
    It 'UnitT211_uses_the_existing_recovery_decision_for_user_reconciler' {
        $journal=Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'catalog\examples\ai-instructions-user-reconciler-journal-v1.example.json')|ConvertFrom-Json -DateKind String
        $journal.phase='applied'
        foreach($operation in $journal.operations){$operation.state='applied'}
        $observations=@{}
        foreach($operation in $journal.operations){$observations[[string]$operation.sequence]=New-TestInstallObservation -Operation $operation -State $operation.applied}
        $decision=Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations $observations
        $decision.action | Should Be 'commit'
    }

    # Scenario: The stable launcher has already scoped USER recovery to USER home and holds the install read lease.
    # Purpose: Permit only user-reconciler valid journals and orphans while keeping other components fail closed.
    It 'UnitT212_scopes_transaction_disposition_for_user_reconciler' {
        (Get-AiInstructionsInstallTransactionDisposition -Classification valid-journal -Component user-reconciler).action | Should Be 'recover'
        (Get-AiInstructionsInstallTransactionDisposition -Classification orphan-without-journal -Component user-reconciler).action | Should Be 'purge-orphan'
        (Get-AiInstructionsInstallTransactionDisposition -Classification malformed-journal -Component user-reconciler).refusalCode | Should Be 'interrupted-install'
    }

    # Scenario: The additive journal example represents the USER projection coordinator.
    # Purpose: Keep its fixed lock leaf and manifest-byte generation digests executable-reader compatible.
    It 'UnitT213_accepts_the_user_reconciler_install_journal_example' {
        $path = Join-Path $script:RepositoryRoot 'catalog\examples\ai-instructions-user-reconciler-journal-v1.example.json'
        $journal = Get-Content -Raw -Encoding UTF8 -LiteralPath $path | ConvertFrom-Json -DateKind String
        { Assert-AiInstructionsInstallJournalV1 -Journal $journal } | Should Not Throw
        $journal.owner.component | Should Be 'user-reconciler'
        $journal.lock.leaf | Should Be 'update-agent-environment.lock'
        $journal.generation.previousBundleSha256 | Should Be ('0' * 64)
    }

    # Scenario: A retained USER reconciler journal names targets outside the fixed USER Skill projection roots or their exact missing ancestors.
    # Purpose: Keep recovery authority scoped to projection content and the one managed manifest before any filesystem observation or mutation.
    It 'UnitT214_scopes_user_reconciler_operations_to_projection_roots_and_exact_ancestors' {
        if($PSVersionTable.PSVersion.Major -lt 7){throw 'UnitT214 requires PowerShell 7 because Test-Json is unavailable in Windows PowerShell 5.1.'}
        $examplePath=Join-Path $script:RepositoryRoot 'catalog\examples\ai-instructions-user-reconciler-journal-v1.example.json'
        $schemaPath=Join-Path $script:RepositoryRoot 'catalog\schemas\ai-instructions-install-journal-v1.schema.json'
        function New-ScopedUserJournal([string]$Kind,[string]$Target){
            $journal=Get-Content -Raw -Encoding UTF8 -LiteralPath $examplePath|ConvertFrom-Json -DateKind String
            $manifest=$journal.operations[0];$manifest.sequence=2
            $operation=if($Kind-ceq'create-directory'){
                [pscustomobject][ordered]@{sequence=1;kind='create-directory';method='stage-rename';targetRelativePath=$Target;stageLeaf='scope.stage';backupLeaf=$null;quarantineLeaf='scope.quarantine';original=[pscustomobject][ordered]@{exists=$false;identity=$null;inventorySha256=$null;entryCount=$null};backupIdentity=$null;applied=[pscustomobject][ordered]@{exists=$true;identity=$manifest.applied.identity;inventorySha256=('2'*64);entryCount=0};permissions=$null;state='staged'}
            }else{
                [pscustomobject][ordered]@{sequence=1;kind=$Kind;method='stage-rename';targetRelativePath=$Target;stageLeaf='scope.stage';backupLeaf=$null;quarantineLeaf=$null;original=[pscustomobject][ordered]@{exists=$false;sha256=$null;length=$null;identity=$null};backupIdentity=$null;applied=[pscustomobject][ordered]@{exists=$true;sha256=('2'*64);length=1;identity=$manifest.applied.identity};permissions=$null;state='staged'}
            }
            $journal.operations=@($operation,$manifest)
            return $journal
        }
        try{
            foreach($target in @('Documents','.agents/other','.claude/settings.json')){
                $json=(New-ScopedUserJournal 'create-file' $target)|ConvertTo-Json -Depth 20
                (Get-RuntimeContractError {ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json|Out-Null})|Should Match 'outside the USER Skill projection roots'
                (Test-Json -Json $json -SchemaFile $schemaPath -ErrorAction SilentlyContinue)|Should Be $false
            }
            foreach($target in @('.agents/skills/alpha/SKILL.md','.claude/skills/alpha/SKILL.md','.copilot/skills/alpha/SKILL.md','.claude/CLAUDE.md')){
                $json=(New-ScopedUserJournal 'create-file' $target)|ConvertTo-Json -Depth 20
                {ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json|Out-Null}|Should Not Throw
                (Test-Json -Json $json -SchemaFile $schemaPath -ErrorAction SilentlyContinue)|Should Be $true
            }
            foreach($target in @('.agents','.agents/skills','.claude','.claude/skills','.copilot','.copilot/skills','.agents/skills/alpha')){
                $json=(New-ScopedUserJournal 'create-directory' $target)|ConvertTo-Json -Depth 20
                {ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json|Out-Null}|Should Not Throw
                (Test-Json -Json $json -SchemaFile $schemaPath -ErrorAction SilentlyContinue)|Should Be $true
            }
            $swap=New-ScopedUserJournal 'create-directory' '.agents/skills/alpha';$swap.operations[0].kind='swap-directory';$swapJson=$swap|ConvertTo-Json -Depth 20
            (Get-RuntimeContractError {ConvertFrom-AiInstructionsInstallJournalV1Json -Json $swapJson|Out-Null})|Should Match 'swap-directory is not allowed'
            (Test-Json -Json $swapJson -SchemaFile $schemaPath -ErrorAction SilentlyContinue)|Should Be $false
        }finally{Remove-Item Function:New-ScopedUserJournal -ErrorAction SilentlyContinue}
    }

    # Scenario: Pending, staged, rolled-back, and applied file/directory operations observe original, applied, or externally replaced targets with absent, mismatched, or valid backups.
    # Purpose: Apply the recovery truth table without overwriting concurrent writers, while making every retained transaction artifact explicit in the recovery plan.
    It 'UnitT208_applies_the_external_change_recovery_truth_table_and_marks_retained_artifacts' {
        $externalState = {
            param([Parameter(Mandatory = $true)][object] $Operation)
            if([string]$Operation.kind -in @('swap-directory','create-directory')){
                return [pscustomobject]@{
                    exists=$true
                    identity=[pscustomobject]@{kind=$Operation.applied.identity.kind;device=$Operation.applied.identity.device;fileId='0000ABCD:77777777'}
                    inventorySha256=('e' * 64)
                    entryCount=17
                }
            }
            return [pscustomobject]@{
                exists=$true
                sha256=('e' * 64)
                length=17
                identity=[pscustomobject]@{kind=$Operation.applied.identity.kind;device=$Operation.applied.identity.device;fileId='0000ABCD:77777777'}
            }
        }
        $singleOperationJournal = {
            param([Parameter(Mandatory = $true)][ValidateSet('write-file','create-file','swap-directory','create-directory')][string] $Kind,[Parameter(Mandatory = $true)][string] $State)
            $journal = switch($Kind){
                'write-file' { Convert-TestInstallJournalToHostPlatform -Journal (Get-TestInstallJournalV1) }
                'create-file' { Convert-TestInstallJournalToHostPlatform -Journal (Get-TestInstallJournalV1) }
                'swap-directory' { Convert-TestInstallJournalToHostPlatform -Journal (Get-TestSwapDirectoryInstallJournalV1) }
                'create-directory' { Convert-TestInstallJournalToHostPlatform -Journal (Get-TestCreateDirectoryInstallJournalV1) }
            }
            if($Kind -in @('write-file','create-file')){
                $operationIndex=if($Kind -ceq 'create-file'){1}else{0}
                $journal.operations=@($journal.operations[$operationIndex])
                $journal.operations[0].sequence=1
            }
            $journal.phase=if($State -ceq 'rolled-back'){'rolling-back'}else{'applying'}
            $journal.operations[0].state=$State
            return (ConvertFrom-AiInstructionsInstallJournalV1Json -Json ($journal|ConvertTo-Json -Depth 20))
        }

        foreach($kind in @('write-file','swap-directory')){
            foreach($state in @('pending','rolled-back')){
                $journal=& $singleOperationJournal $kind $state
                $operation=$journal.operations[0]

                $originalObservation=New-TestInstallObservation -Operation $operation -State $operation.original -Backup $null
                $originalDecision=Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations @{1=$originalObservation}
                $originalDecision.action|Should Be 'roll-back'
                $originalDecision.operations[0].action|Should Be 'none'
                @((Get-AiInstructionsInstallRecoveryPlan -Journal $journal -Decision $originalDecision).retainedArtifacts).Count|Should Be 0

                $appliedObservation=New-TestInstallObservation -Operation $operation -State $operation.applied
                $appliedDecision=Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations @{1=$appliedObservation}
                $appliedDecision.action|Should Be 'roll-back'
                $appliedDecision.operations[0].action|Should Be 'restore-original'

                $external=& $externalState $operation
                $missingBackupObservation=New-TestInstallObservation -Operation $operation -State $external -Backup $null
                $missingBackupDecision=Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations @{1=$missingBackupObservation}
                $missingBackupDecision.action|Should Be 'roll-back'
                $missingBackupDecision.operations[0].action|Should Be 'none'
                $missingBackupPlan=Get-AiInstructionsInstallRecoveryPlan -Journal $journal -Decision $missingBackupDecision
                # InterT67 compatibility: no original backup was displaced, so the reproducible candidate stage does not block terminal cleanup.
                @($missingBackupPlan.retainedArtifacts).Count|Should Be 0
                @($missingBackupPlan.steps|Where-Object step -eq 'cleanup-transaction').Count|Should Be 1

                $mismatchedBackupObservation=New-TestInstallObservation -Operation $operation -State $external
                if($kind -ceq 'swap-directory'){$mismatchedBackupObservation.backup.inventorySha256='9' * 64}
                else{$mismatchedBackupObservation.backup.sha256='9' * 64}
                $mismatchedBackupDecision=Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations @{1=$mismatchedBackupObservation}
                $mismatchedBackupDecision.action|Should Be 'roll-back'
                $mismatchedBackupDecision.operations[0].action|Should Be 'none'
                $mismatchedBackupPlan=Get-AiInstructionsInstallRecoveryPlan -Journal $journal -Decision $mismatchedBackupDecision
                @($mismatchedBackupPlan.retainedArtifacts[0].leaves)|Should Contain ([string]$operation.backupLeaf)
                @($mismatchedBackupPlan.steps|Where-Object step -eq 'cleanup-transaction').Count|Should Be 0

                $validBackupObservation=New-TestInstallObservation -Operation $operation -State $external
                $validBackupDecision=Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations @{1=$validBackupObservation}
                $validBackupDecision.action|Should Be 'refuse'
                $validBackupDecision.operations[0].action|Should Be 'keep'
                @((Get-AiInstructionsInstallRecoveryPlan -Journal $journal -Decision $validBackupDecision).steps).Count|Should Be 0
            }

            $journal=& $singleOperationJournal $kind 'applied'
            $operation=$journal.operations[0]
            $decision=Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations @{1=(New-TestInstallObservation -Operation $operation -State $operation.applied)}
            $decision.action|Should Be 'roll-back'
            $decision.operations[0].action|Should Be 'restore-original'

            $journal=& $singleOperationJournal $kind 'staged'
            $operation=$journal.operations[0]
            $decision=Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations @{1=(New-TestInstallObservation -Operation $operation -State (& $externalState $operation) -Backup $null)}
            $decision.action|Should Be 'roll-back'
            $decision.operations[0].action|Should Be 'none'
        }

        foreach($kind in @('create-file','create-directory')){
            foreach($state in @('pending','rolled-back','applied')){
                $journal=& $singleOperationJournal $kind $state
                $operation=$journal.operations[0]
                $appliedDecision=Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations @{1=(New-TestInstallObservation -Operation $operation -State $operation.applied -Backup $null)}
                $appliedDecision.action|Should Be 'roll-back'
                $appliedDecision.operations[0].action|Should Be 'remove-applied'
            }
            foreach($state in @('pending','rolled-back')){
                $journal=& $singleOperationJournal $kind $state
                $operation=$journal.operations[0]
                $externalObservation=New-TestInstallObservation -Operation $operation -State (& $externalState $operation) -Backup $null
                $decision=Get-AiInstructionsInstallRecoveryDecision -Journal $journal -Observations @{1=$externalObservation}
                $decision.action|Should Be 'roll-back'
                $decision.operations[0].action|Should Be 'none'
                $plan=Get-AiInstructionsInstallRecoveryPlan -Journal $journal -Decision $decision
                @($plan.retainedArtifacts).Count|Should Be 0
                @($plan.steps|Where-Object step -eq 'cleanup-transaction').Count|Should Be 1
            }
        }
    }

    # Scenario: The Windows PowerShell 5.1 launcher embeds the transaction residue classifier without importing runtime code.
    # Purpose: Keep the trusted launcher copy token-identical to the runtime contract body as the classifier evolves.
    It 'UnitT209_keeps_the_launcher_residue_classifier_body_identical_to_the_contract' {
        $launcherPath=Join-Path $script:RepositoryRoot 'scripts\bootstrap-ai-instructions-installed.ps1'
        $tokens=$null;$errors=$null
        $contractAst=[Management.Automation.Language.Parser]::ParseFile($script:RuntimeContractModule,[ref]$tokens,[ref]$errors)
        @($errors).Count|Should Be 0
        $tokens=$null;$errors=$null
        $launcherAst=[Management.Automation.Language.Parser]::ParseFile($launcherPath,[ref]$tokens,[ref]$errors)
        @($errors).Count|Should Be 0
        $contractFunction=@($contractAst.FindAll({param($node)$node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq 'Get-AiInstructionsInstallTransactionResidueKind'},$true))[0]
        $launcherFunction=@($launcherAst.FindAll({param($node)$node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq 'Get-LauncherInstallTransactionResidueKind'},$true))[0]
        $contractFunction|Should Not BeNullOrEmpty
        $launcherFunction|Should Not BeNullOrEmpty
        $launcherFunction.Body.Extent.Text|Should Be $contractFunction.Body.Extent.Text
    }

    # Scenario: Writer selection covers fresh, legacy, preserved projection, unavailable production, downgrade, capability, and platform cases.
    # Purpose: Keep D4, D5, D11, D14, and D16 in one pure selector truth table without a production capability override.
    It 'UnitT215_selects_the_writer_schema_from_the_complete_gate_truth_table' -TestCases @(
        @{Name='fresh-auto';Writer='Auto';Bundle=$null;Config=$null;Catalog=2;Available=$false;Receipt='available';Expected='v2v4';Code=$null},
        @{Name='legacy-auto';Writer='Auto';Bundle=2;Config=4;Catalog=2;Available=$false;Receipt='available';Expected='v2v4';Code=$null},
        @{Name='fresh-auto-ready';Writer='Auto';Bundle=$null;Config=$null;Catalog=3;Available=$true;Receipt='available';Expected='v2v4';Code=$null},
        @{Name='legacy-auto-ready';Writer='Auto';Bundle=2;Config=4;Catalog=3;Available=$true;Receipt='available';Expected='v2v4';Code=$null},
        @{Name='production-opt-in';Writer='V3V5';Bundle=$null;Config=$null;Catalog=2;Available=$false;Receipt='available';Expected=$null;Code='projection-runtime-unavailable'},
        @{Name='fixture-opt-in';Writer='V3V5';Bundle=$null;Config=$null;Catalog=3;Available=$true;Receipt='available';Expected='v3v5';Code=$null},
        @{Name='auto-preserve';Writer='Auto';Bundle=3;Config=5;Catalog=3;Available=$true;Receipt='available';Expected='v3v5';Code=$null},
        @{Name='explicit-downgrade';Writer='V2V4';Bundle=3;Config=5;Catalog=3;Available=$true;Receipt='available';Expected=$null;Code='downgrade-refused'},
        @{Name='capability-loss';Writer='Auto';Bundle=3;Config=5;Catalog=3;Available=$true;Receipt='unavailable';Expected=$null;Code='capability-unavailable'},
        @{Name='platform-drift';Writer='Auto';Bundle=3;Config=5;Catalog=3;Available=$true;Receipt='mismatch';Expected=$null;Code='platform-mismatch'},
        @{Name='mixed-new-bundle';Writer='Auto';Bundle=3;Config=4;Catalog=3;Available=$true;Receipt='available';Expected=$null;Code='mixed-generation'},
        @{Name='explicit-downgrade-v3-v4';Writer='V2V4';Bundle=3;Config=4;Catalog=3;Available=$true;Receipt='available';Expected=$null;Code='downgrade-refused'},
        @{Name='explicit-downgrade-v2-v5';Writer='V2V4';Bundle=2;Config=5;Catalog=3;Available=$true;Receipt='available';Expected=$null;Code='downgrade-refused'},
        @{Name='unknown-bundle';Writer='Auto';Bundle=9;Config=4;Catalog=3;Available=$true;Receipt='available';Expected=$null;Code='unsupported-version'}
    ) {
        param($Name,$Writer,$Bundle,$Config,$Catalog,$Available,$Receipt,$Expected,$Code)
        $capabilities=@('directory-lease','file-lease','file-identity','lock','publication','owned-file-removal','permissions','directory-publication')|ForEach-Object{
            [pscustomobject]@{name=$_;status=$(if($Receipt-ceq'unavailable'-and$_-ceq'permissions'){'unavailable'}else{'available'})}
        }
        $receiptObject=[pscustomobject]@{os='windows';architecture=$(if($Receipt-ceq'mismatch'){'arm64'}else{'x64'});capabilities=@($capabilities)}
        $caught=$null;$actual=$null
        try{$actual=Select-AiInstructionsInstallWriterSchema -WriterSchema $Writer -CatalogSchemaVersion $Catalog -InstalledBundleSchemaVersion $Bundle -InstalledConfigurationSchemaVersion $Config -CapabilityReceipt $receiptObject -ExpectedPlatformOs windows -ExpectedPlatformArchitecture x64 -ProjectionRuntimeAvailable:$Available}
        catch{$caught=$_}
        if($null-ne$Code){(Get-AiInstructionsRefusalCode $caught)|Should Be $Code}
        else{$caught|Should BeNullOrEmpty;$actual|Should Be $Expected}
    }

    # Scenario: A new v3 writer builds an ordinal bundle from a Catalog v3 runtime fixture and a real-shaped capability receipt.
    # Purpose: Prove the generated bundle carries all eight minimum capabilities and passes the strict v3 reader with config v5.
    It 'UnitT216_builds_a_runtime_bundle_v3_that_passes_the_strict_reader' {
        $fixture=New-TestRuntimeV3Fixture -Path (Join-Path $TestDrive 'runtime-v3-writer')
        $configuration=Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'catalog/examples/ai-instructions-sync-v5.example.json')|ConvertFrom-Json
        $capabilityNames=@('directory-lease','file-lease','file-identity','lock','publication','owned-file-removal','permissions','directory-publication')
        $receipt=[pscustomobject]@{os='windows';architecture='x64';capabilities=@($capabilityNames|ForEach-Object{[pscustomobject]@{name=$_;status='available'}})}
        $bundle=New-AiInstructionsRuntimeBundleV3 -RuntimeRoot $fixture.Root -Repository $script:CanonicalRepository -Commit ([string]$configuration.catalog.ref) -Acquisition git-checkout -CapabilityReceipt $receipt
        {Assert-AiInstructionsRuntimeBundleV3 -Bundle $bundle -Configuration $configuration -RuntimeRoot $fixture.Root|Out-Null}|Should Not Throw
        @($bundle.requiredCapabilities)|Should Be $capabilityNames
        $bundle.inventorySha256|Should Be (Get-AiInstructionsRuntimeInventorySha256V3 -Inventory $bundle.inventory)
    }

    # Scenario: One side of the installed generation pair is absent while both-absent remains a fresh install.
    # Purpose: Preserve the D11 distinction between a fresh state and a partially missing mixed generation.
    It 'UnitT217_classifies_partially_missing_pairs_as_mixed_generation' {
        (Get-AiInstructionsRuntimeGeneration -BundleSchemaVersion $null -ConfigurationSchemaVersion $null -BundleExists:$false -ConfigurationExists:$false -AllowAbsent)|Should Be none
        foreach($pair in @(@{Bundle=2;Config=$null;BundleExists=$true;ConfigurationExists=$false},@{Bundle=$null;Config=4;BundleExists=$false;ConfigurationExists=$true})){
            $caught=$null;try{Get-AiInstructionsRuntimeGeneration -BundleSchemaVersion $pair.Bundle -ConfigurationSchemaVersion $pair.Config -BundleExists:$pair.BundleExists -ConfigurationExists:$pair.ConfigurationExists -AllowAbsent|Out-Null}catch{$caught=$_}
            (Get-AiInstructionsRefusalCode $caught)|Should Be mixed-generation
        }
        foreach($pair in @(
            @{Bundle=$null;Config=$null;BundleExists=$true;ConfigurationExists=$true},
            @{Bundle=$null;Config=4;BundleExists=$true;ConfigurationExists=$true},
            @{Bundle=2;Config=$null;BundleExists=$true;ConfigurationExists=$true},
            @{Bundle=99;Config=4;BundleExists=$true;ConfigurationExists=$true}
        )){
            $caught=$null
            try{Get-AiInstructionsRuntimeGeneration -BundleSchemaVersion $pair.Bundle -ConfigurationSchemaVersion $pair.Config -BundleExists:$pair.BundleExists -ConfigurationExists:$pair.ConfigurationExists -AllowAbsent|Out-Null}catch{$caught=$_}
            (Get-AiInstructionsRefusalCode $caught)|Should Be unsupported-version
        }
    }

    # Scenario: The stable launcher's PowerShell 5.1-compatible inline generation reader receives the same complete version pairs as the shared contract.
    # Purpose: Keep the minimal no-import reader equivalent to the authoritative D11 matrix for accepted, mixed, and unsupported pairs.
    It 'UnitT218_keeps_the_launcher_generation_matrix_equivalent_to_the_runtime_contract' {
        $launcherPath=Join-Path $script:RepositoryRoot 'scripts/bootstrap-ai-instructions-installed.ps1'
        $tokens=$null;$errors=$null
        $launcherAst=[Management.Automation.Language.Parser]::ParseFile($launcherPath,[ref]$tokens,[ref]$errors)
        @($errors).Count|Should Be 0
        $functionNames=@('Test-TrustedProperty','Get-TrustedRuntimeGeneration')
        $definitions=@($functionNames|ForEach-Object{
            $name=$_
            @($launcherAst.FindAll({param($node)$node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq $name},$true))[0].Extent.Text
        })
        $cases=@(
            @{Bundle=[pscustomobject]@{schemaVersion=2};Config=[pscustomobject]@{schemaVersion=4};BundleExists=$true;ConfigExists=$true;Expected='v2v4';Code=$null},
            @{Bundle=[pscustomobject]@{schemaVersion=3};Config=[pscustomobject]@{schemaVersion=5};BundleExists=$true;ConfigExists=$true;Expected='v3v5';Code=$null},
            @{Bundle=[pscustomobject]@{schemaVersion=2};Config=[pscustomobject]@{schemaVersion=5};BundleExists=$true;ConfigExists=$true;Expected=$null;Code='mixed-generation'},
            @{Bundle=[pscustomobject]@{schemaVersion=3};Config=[pscustomobject]@{schemaVersion=4};BundleExists=$true;ConfigExists=$true;Expected=$null;Code='mixed-generation'},
            @{Bundle=[pscustomobject]@{schemaVersion=9};Config=[pscustomobject]@{schemaVersion=4};BundleExists=$true;ConfigExists=$true;Expected=$null;Code='unsupported-version'},
            @{Bundle=[pscustomobject]@{schemaVersion=2};Config=[pscustomobject]@{schemaVersion=9};BundleExists=$true;ConfigExists=$true;Expected=$null;Code='unsupported-version'},
            @{Bundle=$null;Config=[pscustomobject]@{schemaVersion=4};BundleExists=$false;ConfigExists=$true;Expected=$null;Code='mixed-generation'},
            @{Bundle=[pscustomobject]@{schemaVersion=2};Config=$null;BundleExists=$true;ConfigExists=$false;Expected=$null;Code='mixed-generation'},
            @{Bundle=[pscustomobject]@{};Config=[pscustomobject]@{};BundleExists=$true;ConfigExists=$true;Expected=$null;Code='unsupported-version'},
            @{Bundle=[pscustomobject]@{};Config=[pscustomobject]@{schemaVersion=4};BundleExists=$true;ConfigExists=$true;Expected=$null;Code='unsupported-version'}
        )
        & {
            param($Definitions,$Cases)
            foreach($definition in $Definitions){Invoke-Expression $definition}
            foreach($case in $Cases){
                $contractValue=$null;$contractError=$null;$launcherValue=$null;$launcherError=$null
                $bundleVersion=if($null -ne $case.Bundle -and $null -ne $case.Bundle.PSObject.Properties['schemaVersion']){$case.Bundle.schemaVersion}else{$null}
                $configVersion=if($null -ne $case.Config -and $null -ne $case.Config.PSObject.Properties['schemaVersion']){$case.Config.schemaVersion}else{$null}
                try{$contractValue=Get-AiInstructionsRuntimeGeneration -BundleSchemaVersion $bundleVersion -ConfigurationSchemaVersion $configVersion -BundleExists:$case.BundleExists -ConfigurationExists:$case.ConfigExists}catch{$contractError=$_}
                try{$launcherValue=Get-TrustedRuntimeGeneration -Bundle $case.Bundle -Configuration $case.Config -BundleExists:$case.BundleExists -ConfigurationExists:$case.ConfigExists}catch{$launcherError=$_}
                if($null-ne$case.Code){
                    (Get-AiInstructionsRefusalCode $contractError)|Should Be $case.Code
                    (Get-AiInstructionsRefusalCode $launcherError)|Should Be $case.Code
                }
                else{
                    $contractError|Should BeNullOrEmpty;$launcherError|Should BeNullOrEmpty
                    $contractValue|Should Be $case.Expected;$launcherValue|Should Be $case.Expected
                }
            }
        } $definitions $cases
    }

    # Scenario: A repository bootstrap creates the first install-journal family v2 document with one exact terminal file operation.
    # Purpose: Version the repository scope and operation contract without relaxing install journal v1.
    It 'UnitT219_accepts_exact_repo_bootstrap_install_journal_v2' {
        $journal=Get-TestInstallJournalV2
        {Assert-AiInstructionsInstallJournalV2 -Journal $journal|Out-Null}|Should Not Throw
        $parsed=ConvertFrom-AiInstructionsInstallJournalJson -Json ($journal|ConvertTo-Json -Depth 20) -ExpectedOwnerComponent repo-bootstrap
        $parsed.schemaVersion|Should Be 2
        $parsed.operations[0].role|Should Be instruction
        $journal.operations[0]|Add-Member -NotePropertyName unexpected -NotePropertyValue $true
        (Get-RuntimeContractError {Assert-AiInstructionsInstallJournalV2 -Journal $journal|Out-Null})|Should Match 'unsupported property'
    }

    # Scenario: The common Git info directory is absent and the repository transaction must create it before info/exclude.
    # Purpose: Bind the external directory anchor to the exact common-dir info path while keeping the exclude file a distinct target.
    It 'UnitT219a_accepts_only_the_bound_shared_exclude_directory_anchor' {
        $journal=Get-TestInstallJournalV2
        $identity=$journal.scope.repositoryRootIdentity
        $permissions=$journal.operations[0].after.permissions
        $journal.operations=@(
            [pscustomobject][ordered]@{
                sequence=1;kind='ensure-directory-anchor';role='shared-exclude-directory-anchor';method='directory-rename'
                target=[pscustomobject][ordered]@{kind='git-shared-exclude-directory';value=(Join-Path $journal.scope.commonGitDirectory 'info')}
                before=[pscustomobject][ordered]@{exists=$false;identity=$null;permissions=$null}
                after=[pscustomobject][ordered]@{exists=$true;identity=$identity;permissions=$permissions}
                observedAfter=$null;displacedMetadata=$null;displacedAfterMetadata=$null;stageLeaf='operation-1.directory';backupLeaf=$null;quarantineLeaf=$null;state='pending'
            },
            [pscustomobject][ordered]@{
                sequence=2;kind='create-file';role='shared-exclude';method='stage-rename'
                target=[pscustomobject][ordered]@{kind='git-shared-exclude';value=(Join-Path $journal.scope.commonGitDirectory 'info/exclude')}
                before=[pscustomobject][ordered]@{exists=$false;sha256=$null;length=$null;identity=$null;permissions=$null}
                after=$journal.operations[0].after;observedAfter=$null;displacedMetadata=$null;displacedAfterMetadata=$null;stageLeaf='operation-2.stage';backupLeaf=$null;quarantineLeaf=$null;state='pending'
            }
        )

        {Assert-AiInstructionsInstallJournalV2 -Journal $journal|Out-Null}|Should Not Throw
        $journal.operations[0].target.value=Join-Path $journal.scope.commonGitDirectory 'objects'
        (Get-RuntimeContractError {Assert-AiInstructionsInstallJournalV2 -Journal $journal|Out-Null}) |
            Should Match 'not the scope shared exclude directory'
    }

    # Scenario: Every known install-journal owner is paired with the wrong schema version or reader component.
    # Purpose: Fail closed on cross-family owner/version combinations, including old readers encountering repository v2 evidence.
    It 'UnitT220_refuses_all_install_journal_owner_version_cross_pairings' {
        $v2=Get-TestInstallJournalV2
        foreach($owner in @('installer','updater','launcher-recovery','user-reconciler')){
            $copy=Get-TestInstallJournalV2 -Owner $owner
            (Get-RuntimeContractError {ConvertFrom-AiInstructionsInstallJournalJson -Json ($copy|ConvertTo-Json -Depth 20)|Out-Null})|Should Match 'owner/version pairing'
        }
        $v1=Get-TestInstallJournalV1
        $v1.owner.component='repo-bootstrap'
        (Get-RuntimeContractError {ConvertFrom-AiInstructionsInstallJournalJson -Json ($v1|ConvertTo-Json -Depth 20)|Out-Null})|Should Match 'owner/version pairing'
        (Get-RuntimeContractError {ConvertFrom-AiInstructionsInstallJournalJson -Json ($v2|ConvertTo-Json -Depth 20) -ExpectedOwnerComponent launcher-recovery|Out-Null})|Should Match 'owner.component must be launcher-recovery'
        (Get-RuntimeContractError {ConvertFrom-AiInstructionsInstallJournalV1Json -Json ($v2|ConvertTo-Json -Depth 20)|Out-Null})|Should Match 'unsupported property|schema version'
    }

    # Scenario: The generic parser reads the checked-in v1 fixture and the existing v1 constructor emits the same ordered JSON bytes as before schema v2 support.
    # Purpose: Prove USER, installer, updater, and launcher-recovery remain v1 writers with byte-stable output.
    It 'UnitT221_preserves_install_journal_v1_parser_and_writer_bytes' {
        $fixturePath=Join-Path $script:RepositoryRoot 'catalog/examples/ai-instructions-install-journal-v1.example.json'
        $fixtureJson=Get-Content -Raw -Encoding UTF8 -LiteralPath $fixturePath
        $parsed=ConvertFrom-AiInstructionsInstallJournalJson -Json $fixtureJson
        $parsed.schemaVersion|Should Be 1
        $source=Get-TestInstallJournalV1
        $constructed=New-AiInstructionsInstallJournalV1 -TransactionId $source.transactionId -CreatedAtUtc $source.createdAtUtc `
            -OwnerComponent $source.owner.component -OwnerProcessId $source.owner.processId -OwnerProcessStartIdentity $source.owner.processStartIdentity `
            -PlatformOs $source.platform.os -PlatformArchitecture $source.platform.architecture -LockPrimitive $source.lock.primitive -LockLeaf $source.lock.leaf `
            -PreviousBundleSha256 $source.generation.previousBundleSha256 -CandidateBundleSha256 $source.generation.candidateBundleSha256 `
            -Phase $source.phase -Operations $source.operations
        $expected=($source|ConvertTo-Json -Depth 20 -Compress)
        ($constructed|ConvertTo-Json -Depth 20 -Compress)|Should BeExactly $expected
        @($constructed.PSObject.Properties.Name) -join ','|Should BeExactly 'schemaVersion,kind,transactionId,createdAtUtc,owner,platform,lock,generation,phase,operations'
        [byte[]]$fixtureBytes=[IO.File]::ReadAllBytes($fixturePath)
        [byte[]]$writerBytes=[Text.UTF8Encoding]::new($false).GetBytes((($parsed|ConvertTo-Json -Depth 30).Replace("`r`n","`n"))+"`n")
        [Convert]::ToBase64String($writerBytes)|Should BeExactly ([Convert]::ToBase64String($fixtureBytes))
        $sha=[Security.Cryptography.SHA256]::Create();try{$writerSha=([BitConverter]::ToString($sha.ComputeHash($writerBytes))).Replace('-','').ToLowerInvariant()}finally{$sha.Dispose()}
        $writerSha|Should BeExactly '2363ee74875af2fd6c125782024e0f2d68aa2287338eab199df497fe0201c0eb'
    }

    # Scenario: Repository journal operations repeat a target, use a mismatched object id, or escape the bound Git scope.
    # Purpose: Reject ambiguous terminal plans and scope/object-format confusion before any repository mutation.
    It 'UnitT222_rejects_invalid_repo_journal_terminal_targets_scope_and_object_format' {
        $duplicate=Get-TestInstallJournalV2
        $copy=ConvertFrom-Json ($duplicate.operations[0]|ConvertTo-Json -Depth 20)
        $copy.sequence=2
        $duplicate.operations=@($duplicate.operations[0],$copy)
        (Get-RuntimeContractError {Assert-AiInstructionsInstallJournalV2 $duplicate|Out-Null})|Should Match 'duplicates another terminal operation target'

        $ref=Get-TestInstallJournalV2
        $ref.operations[0]=[pscustomobject][ordered]@{
            sequence=1;kind='update-git-ref';role='git-ref';method='update-ref';target=[pscustomobject][ordered]@{kind='git-ref';value='refs/heads/main'}
            before=[pscustomobject][ordered]@{exists=$true;objectId=('a'*40)};after=[pscustomobject][ordered]@{exists=$true;objectId=('b'*64)}
            observedAfter=$null;displacedMetadata=$null;displacedAfterMetadata=$null;stageLeaf=$null;backupLeaf=$null;quarantineLeaf=$null;state='pending'
        }
        (Get-RuntimeContractError {Assert-AiInstructionsInstallJournalV2 $ref|Out-Null})|Should Match 'objectFormat sha1'

        $scope=Get-TestInstallJournalV2
        $scope.operations[0].target=[pscustomobject][ordered]@{kind='git-index';value=(Join-Path $TestDrive 'elsewhere.index')}
        $scope.operations[0].kind='replace-git-index';$scope.operations[0].role='git-index';$scope.operations[0].method='index-lock-rename'
        (Get-RuntimeContractError {Assert-AiInstructionsInstallJournalV2 $scope|Out-Null})|Should Match 'not the scope index'
    }

    # Scenario: A prepared repository transaction pre-registers PersonalAgent evidence with an unbound after.objectId, then binds it once after stash store.
    # Purpose: Keep the operation list immutable after prepared and permit exactly one late-bound field while rejecting append, rebinding, and all other authority drift.
    It 'UnitT223_enforces_pre_registered_PersonalAgent_evidence_single_binding' {
        $prepared=Get-TestInstallJournalV2
        $prepared.operations=@($prepared.operations)+@([pscustomobject][ordered]@{
            sequence=2;kind='store-git-stash-evidence';role='personal-agent-evidence';method='stash-store'
            target=[pscustomobject][ordered]@{kind='git-stash-evidence';value='refs/stash'}
            before=[pscustomobject][ordered]@{exists=$false;objectId=$null}
            after=[pscustomobject][ordered]@{exists=$true;objectId=$null}
            observedAfter=$null;displacedMetadata=$null;displacedAfterMetadata=$null;stageLeaf=$null;backupLeaf=$null;quarantineLeaf=$null;state='pending'
        })
        {Assert-AiInstructionsInstallJournalV2 $prepared|Out-Null}|Should Not Throw

        $cloneParameters=@{InputObject=($prepared|ConvertTo-Json -Depth 30)}
        if((Get-Command ConvertFrom-Json).Parameters.ContainsKey('DateKind')){$cloneParameters.DateKind='String'}
        $applying=ConvertFrom-Json @cloneParameters
        $applying.phase='applying';$applying.operations[0].observedAfter=[pscustomobject][ordered]@{dacl=[pscustomobject][ordered]@{isNull=$true;isProtected=$false;aclBase64=$null};readOnly=$false};$applying.operations[0].state='applied'
        {Assert-AiInstructionsInstallJournalV2 $applying|Out-Null}|Should Not Throw

        $cloneParameters.InputObject=($applying|ConvertTo-Json -Depth 30)
        $bound=ConvertFrom-Json @cloneParameters
        $bound.operations[1].after.objectId=('c'*40);$bound.operations[1].state='applied'
        {Assert-AiInstructionsInstallJournalV2 $bound|Out-Null}|Should Not Throw
        {Assert-AiInstructionsInstallJournalStoreTransition -Previous $applying -Next $bound|Out-Null}|Should Not Throw

        $withoutEvidence=ConvertFrom-Json @cloneParameters
        $withoutEvidence.operations=@($withoutEvidence.operations|Select-Object -First 1)
        (Get-RuntimeContractError {Assert-AiInstructionsInstallJournalStoreTransition -Previous $withoutEvidence -Next $applying|Out-Null})|Should Match 'operations count'

        $cloneParameters.InputObject=($bound|ConvertTo-Json -Depth 30)
        $rebound=ConvertFrom-Json @cloneParameters;$rebound.operations[1].after.objectId=('d'*40)
        (Get-RuntimeContractError {Assert-AiInstructionsInstallJournalStoreTransition -Previous $bound -Next $rebound|Out-Null})|Should Match 'after.objectId|fields other than state'

        $tampered=ConvertFrom-Json @cloneParameters;$tampered.operations[1].before.objectId=('d'*40);$tampered.operations[1].before.exists=$true
        (Get-RuntimeContractError {Assert-AiInstructionsInstallJournalStoreTransition -Previous $bound -Next $tampered|Out-Null})|Should Match 'fields other than state'
    }

    # Scenario: The same immutable-field tamper matrix is presented to the full parser transition and to the trusted cached transition, including caller-owned operations reused by reference.
    # Purpose: Prove the trusted optimization rejects every authority drift that the complete parser rejects, without relying on a deliberately incomplete fixture.
    It 'UnitT224_rejects_the_same_repo_v2_tamper_matrix_in_trusted_and_full_transitions' {
        $transactionModulePath=Join-Path $script:RepositoryRoot 'scripts/ai-instructions-install-transaction.psm1'
        $transactionModule=Import-Module $transactionModulePath -Force -PassThru
        $clone={param($value)$parameters=@{InputObject=($value|ConvertTo-Json -Depth 30)};if((Get-Command ConvertFrom-Json).Parameters.ContainsKey('DateKind')){$parameters.DateKind='String'};ConvertFrom-Json @parameters}
        $newBaseline={
            $journal=Get-TestInstallJournalV2
            $journal.phase='applying'
            $journal.operations=@($journal.operations)+@([pscustomobject][ordered]@{
                sequence=2;kind='store-git-stash-evidence';role='personal-agent-evidence';method='stash-store'
                target=[pscustomobject][ordered]@{kind='git-stash-evidence';value='refs/stash'}
                before=[pscustomobject][ordered]@{exists=$false;objectId=$null}
                after=[pscustomobject][ordered]@{exists=$true;objectId=$null}
                observedAfter=$null;displacedMetadata=$null;displacedAfterMetadata=$null;stageLeaf=$null;backupLeaf=$null;quarantineLeaf=$null;state='pending'
            })
            Assert-AiInstructionsInstallJournalV2 $journal|Out-Null
            return $journal
        }
        $toWriteFile={param($j)$o=$j.operations[0];$o.kind='write-file';$o.before=(&$clone $o.after);$o.backupLeaf='operation-1.backup';$o.displacedMetadata=(&$clone $o.before.permissions)}
        $toRemoveFile={param($j)$o=$j.operations[0];$o.kind='remove-file';$o.method='tombstone-rename';$o.before=(&$clone $o.after);$o.after=[pscustomobject][ordered]@{exists=$false;sha256=$null;length=$null;identity=$null;permissions=$null};$o.stageLeaf=$null;$o.backupLeaf='operation-1.backup';$o.displacedMetadata=(&$clone $o.before.permissions)}
        $bindApplied={param($j)$o=$j.operations[0];if([string]$o.kind-cne'remove-file'){$o.observedAfter=[pscustomobject][ordered]@{dacl=[pscustomobject][ordered]@{isNull=$true;isProtected=$false;aclBase64=$null};readOnly=$false}};$o.displacedAfterMetadata=[pscustomobject][ordered]@{kind='windows-sddl';sddl='D:(A;ID;FA;;;SY)';readOnly=$false};$o.state='applied'}
        $samples=@(
            [pscustomobject]@{Name='top.schemaVersion';Mutate={param($n)$n.schemaVersion=3}},
            [pscustomobject]@{Name='top.kind';Mutate={param($n)$n.kind='tampered'}},
            [pscustomobject]@{Name='top.transactionId';Mutate={param($n)$n.transactionId=('f'*32)}},
            [pscustomobject]@{Name='top.createdAtUtc';Mutate={param($n)$n.createdAtUtc='2026-11-13T00:00:00.0000000Z'}},
            [pscustomobject]@{Name='top.owner';Mutate={param($n)$n.owner.processId=2}},
            [pscustomobject]@{Name='top.platform';Mutate={param($n)$n.platform.architecture='arm64'}},
            [pscustomobject]@{Name='top.lock';Mutate={param($n)$n.lock.leaf='other.lock'}},
            [pscustomobject]@{Name='top.generation';Mutate={param($n)$n.generation.candidateBundleSha256=('f'*64)}},
            [pscustomobject]@{Name='top.scope';Mutate={param($n)$n.scope.repositoryRoot=([IO.Path]::GetFullPath((Join-Path $TestDrive 'other-repo')))}},
            [pscustomobject]@{Name='top.retainedManifestPaths.added';Mutate={param($n)$n.retainedManifestPaths=@([pscustomobject][ordered]@{targetPath='CLAUDE.md';sha256=('d'*64);length=3;identity=[pscustomobject][ordered]@{kind='windows-file-id';device='00000001';fileId='00000003'}})}},
            [pscustomobject]@{Name='top.retainedManifestPaths.removed';Prepare={param($p)$p.retainedManifestPaths=@([pscustomobject][ordered]@{targetPath='CLAUDE.md';sha256=('d'*64);length=3;identity=[pscustomobject][ordered]@{kind='windows-file-id';device='00000001';fileId='00000003'}})};Mutate={param($n)$n.retainedManifestPaths=@()}},
            [pscustomobject]@{Name='top.retainedManifestPaths.sha';Prepare={param($p)$p.retainedManifestPaths=@([pscustomobject][ordered]@{targetPath='CLAUDE.md';sha256=('d'*64);length=3;identity=[pscustomobject][ordered]@{kind='windows-file-id';device='00000001';fileId='00000003'}})};Mutate={param($n)$n.retainedManifestPaths[0].sha256=('e'*64)}},
            [pscustomobject]@{Name='top.retainedManifestPaths.length';Prepare={param($p)$p.retainedManifestPaths=@([pscustomobject][ordered]@{targetPath='CLAUDE.md';sha256=('d'*64);length=3;identity=[pscustomobject][ordered]@{kind='windows-file-id';device='00000001';fileId='00000003'}})};Mutate={param($n)$n.retainedManifestPaths[0].length=4}},
            [pscustomobject]@{Name='top.retainedManifestPaths.identity';Prepare={param($p)$p.retainedManifestPaths=@([pscustomobject][ordered]@{targetPath='CLAUDE.md';sha256=('d'*64);length=3;identity=[pscustomobject][ordered]@{kind='windows-file-id';device='00000001';fileId='00000003'}})};Mutate={param($n)$n.retainedManifestPaths[0].identity.fileId='00000004'}},
            [pscustomobject]@{Name='top.phase';Mutate={param($n)$n.phase='prepared'}},
            [pscustomobject]@{Name='top.phase.non-string';Mutate={param($n)$n.phase=[Text.StringBuilder]::new('applying')}},
            [pscustomobject]@{Name='operation.sequence';Mutate={param($n)$n.operations[0].sequence=9}},
            [pscustomobject]@{Name='operation.kind';Mutate={param($n)$n.operations[0].kind='write-file'}},
            [pscustomobject]@{Name='operation.role';Mutate={param($n)$n.operations[0].role='changed-role'}},
            [pscustomobject]@{Name='operation.method';Mutate={param($n)$n.operations[0].method='tombstone-rename'}},
            [pscustomobject]@{Name='operation.target';Mutate={param($n)$n.operations[0].target.value='CLAUDE.md'}},
            [pscustomobject]@{Name='operation.before';Mutate={param($n)$n.operations[0].before.exists=$true}},
            [pscustomobject]@{Name='operation.after';Mutate={param($n)$n.operations[0].after.sha256=('e'*64)}},
            [pscustomobject]@{Name='operation.observedAfter';Prepare={param($p)$p.operations[0].observedAfter=[pscustomobject][ordered]@{dacl=[pscustomobject][ordered]@{isNull=$true;isProtected=$false;aclBase64=$null};readOnly=$false};$p.operations[0].state='applied'};Mutate={param($n)$n.operations[0].observedAfter.readOnly=$true}},
            [pscustomobject]@{Name='operation.displacedMetadata';Mutate={param($n)$n.operations[0].displacedMetadata=[pscustomobject][ordered]@{kind='windows-sddl';sddl='D:';readOnly=$false}}},
            [pscustomobject]@{Name='operation.displacedMetadata.write-file';Prepare={param($p)&$toWriteFile $p};Mutate={param($n)$n.operations[0].displacedMetadata.sddl='D:(A;;FA;;;WD)'}},
            [pscustomobject]@{Name='operation.displacedMetadata.remove-file';Prepare={param($p)&$toRemoveFile $p};Mutate={param($n)$n.operations[0].displacedMetadata.readOnly=$true}},
            [pscustomobject]@{Name='operation.displacedMetadata.applied-write-file';Prepare={param($p)&$toWriteFile $p;&$bindApplied $p};Mutate={param($n)$n.operations[0].displacedMetadata.sddl='D:(A;ID;FA;;;SY)'}},
            [pscustomobject]@{Name='operation.displacedAfterMetadata.rebound';Prepare={param($p)&$toWriteFile $p;&$bindApplied $p};Mutate={param($n)$n.operations[0].displacedAfterMetadata.sddl='D:'}},
            [pscustomobject]@{Name='operation.displacedAfterMetadata.cleared';Prepare={param($p)&$toRemoveFile $p;&$bindApplied $p};Mutate={param($n)$n.operations[0].displacedAfterMetadata=$null}},
            [pscustomobject]@{Name='operation.displacedAfterMetadata.while-pending';Prepare={param($p)&$toWriteFile $p};Mutate={param($n)$n.operations[0].displacedAfterMetadata=[pscustomobject][ordered]@{kind='windows-sddl';sddl='D:(A;ID;FA;;;SY)';readOnly=$false}}},
            [pscustomobject]@{Name='operation.displacedAfterMetadata.create-file';Mutate={param($n)&$bindApplied $n}},
            [pscustomobject]@{Name='operation.observedAfter.invalid-shape';Mutate={param($n)$n.operations[0].observedAfter=[pscustomobject][ordered]@{dacl=[pscustomobject][ordered]@{isNull=$false;isProtected=$false;aclBase64='invalid'};readOnly=$false};$n.operations[0].state='applied'}},
            [pscustomobject]@{Name='operation.displacedAfterMetadata.invalid-shape';Prepare={param($p)&$toWriteFile $p};Mutate={param($n)$n.operations[0].observedAfter=[pscustomobject][ordered]@{dacl=[pscustomobject][ordered]@{isNull=$true;isProtected=$false;aclBase64=$null};readOnly=$false};$n.operations[0].displacedAfterMetadata=[pscustomobject][ordered]@{kind='windows-sddl';sddl='invalid';readOnly=$false};$n.operations[0].state='applied'}},
            [pscustomobject]@{Name='operation.stageLeaf';Mutate={param($n)$n.operations[0].stageLeaf='changed.stage'}},
            [pscustomobject]@{Name='operation.backupLeaf';Mutate={param($n)$n.operations[0].backupLeaf='changed.backup'}},
            [pscustomobject]@{Name='operation.quarantineLeaf';Mutate={param($n)$n.operations[0].quarantineLeaf='changed.quarantine'}},
            [pscustomobject]@{Name='operation.state';Mutate={param($n)$n.operations[0].state='invalid'}},
            [pscustomobject]@{Name='operation.state.non-string';Mutate={param($n)$n.operations[0].state=[Text.StringBuilder]::new('pending')}},
            [pscustomobject]@{Name='operations.two-state-transitions';Prepare={param($p)$copy=&$clone $p.operations[0];$copy.sequence=3;$copy.target.value='COPILOT.md';$copy.stageLeaf='operation-3.stage';$p.operations=@($p.operations)+@($copy)};Mutate={param($n)$n.operations[0].observedAfter=[pscustomobject][ordered]@{dacl=[pscustomobject][ordered]@{isNull=$true;isProtected=$false;aclBase64=$null};readOnly=$false};$n.operations[0].state='applied';$n.operations[2].observedAfter=[pscustomobject][ordered]@{dacl=[pscustomobject][ordered]@{isNull=$true;isProtected=$false;aclBase64=$null};readOnly=$false};$n.operations[2].state='applied'}},
            [pscustomobject]@{Name='operations.two-metadata-bindings';Prepare={param($p)&$toWriteFile $p;$copy=&$clone $p.operations[0];$copy.sequence=3;$copy.target.value='COPILOT.md';$copy.stageLeaf='operation-3.stage';$copy.backupLeaf='operation-3.backup';$p.operations=@($p.operations)+@($copy)};Mutate={param($n)&$bindApplied $n;$n.operations[2].observedAfter=[pscustomobject][ordered]@{dacl=[pscustomobject][ordered]@{isNull=$true;isProtected=$false;aclBase64=$null};readOnly=$false};$n.operations[2].displacedAfterMetadata=[pscustomobject][ordered]@{kind='windows-sddl';sddl='D:(A;ID;FA;;;SY)';readOnly=$false};$n.operations[2].state='applied'}},
            [pscustomobject]@{Name='operations.state-and-binding-on-different-operations';Prepare={param($p)&$toWriteFile $p;$copy=&$clone $p.operations[0];$copy.sequence=3;$copy.target.value='COPILOT.md';$copy.stageLeaf='operation-3.stage';$copy.backupLeaf='operation-3.backup';$p.operations=@($p.operations)+@($copy)};Mutate={param($n)$n.operations[0].state='applied';$n.operations[0].observedAfter=[pscustomobject][ordered]@{dacl=[pscustomobject][ordered]@{isNull=$true;isProtected=$false;aclBase64=$null};readOnly=$false};$n.operations[0].displacedAfterMetadata=[pscustomobject][ordered]@{kind='windows-sddl';sddl='D:(A;ID;FA;;;SY)';readOnly=$false};$n.operations[2].displacedAfterMetadata=[pscustomobject][ordered]@{kind='windows-sddl';sddl='D:(A;ID;FA;;;SY)';readOnly=$false}}},
            [pscustomobject]@{Name='operation.deleted';Mutate={param($n)$n.operations=@($n.operations|Select-Object -First 1)}},
            [pscustomobject]@{Name='operation.added';Mutate={param($n)$copy=&$clone $n.operations[0];$copy.sequence=3;$copy.target.value='COPILOT.md';$copy.stageLeaf='operation-3.stage';$n.operations=@($n.operations)+@($copy)}},
            [pscustomobject]@{Name='operation.reordered';Mutate={param($n)$n.operations=@($n.operations[1],$n.operations[0])}},
            [pscustomobject]@{Name='evidence.invalid-object-id';Mutate={param($n)$n.operations[1].after.objectId='invalid';$n.operations[1].state='applied'}},
            [pscustomobject]@{Name='evidence.rebound';Prepare={param($p)$p.operations[1].after.objectId=('c'*40);$p.operations[1].state='applied'};Mutate={param($n)$n.operations[1].after.objectId=('d'*40)}},
            [pscustomobject]@{Name='evidence.bound-to-wrong-operation';Mutate={param($n)$n.operations[0].after|Add-Member -NotePropertyName objectId -NotePropertyValue ('c'*40);$n.operations[0].state='applied'}}
        )
        $acceptedByTrusted=New-Object System.Collections.Generic.List[string]
        $acceptedByFull=New-Object System.Collections.Generic.List[string]
        try{
            foreach($sample in $samples){
                $previous=&$newBaseline
                if($null-ne$sample.PSObject.Properties['Prepare']){&$sample.Prepare $previous}
                Assert-AiInstructionsInstallJournalV2 $previous|Out-Null
                $trustedPrevious=&$clone $previous
                $issuedPrevious=&$clone $previous
                $next=[pscustomobject][ordered]@{}
                foreach($property in @($issuedPrevious.PSObject.Properties)){$next|Add-Member -NotePropertyName $property.Name -NotePropertyValue $property.Value}
                &$sample.Mutate $next
                try{&$transactionModule {param($left,$right,$identity)Assert-InstallJournalV2TrustedTransition -Previous $left -Next $right -PreviousIdentityJournal $identity|Out-Null} $trustedPrevious $next $issuedPrevious;$acceptedByTrusted.Add($sample.Name)}catch{}
                try{Assert-AiInstructionsInstallJournalStoreTransition -Previous $previous -Next $next|Out-Null;$acceptedByFull.Add($sample.Name)}catch{}
            }
            @($acceptedByTrusted)|Should BeNullOrEmpty
            @($acceptedByFull)|Should BeNullOrEmpty
        }finally{Remove-Module $transactionModule -Force}
    }

    # Scenario: A displacing write-file or remove-file operation becomes applied and binds its displaced-after metadata in that same generation.
    # Purpose: Accept exactly that one binding in both trusted and full transitions while rejecting an applied displacing operation without the binding.
    It 'UnitT226_binds_displacedAfterMetadata_only_with_the_applied_state_in_trusted_and_full_transitions' {
        $transactionModulePath=Join-Path $script:RepositoryRoot 'scripts/ai-instructions-install-transaction.psm1'
        $transactionModule=Import-Module $transactionModulePath -Force -PassThru
        $clone={param($value)$parameters=@{InputObject=($value|ConvertTo-Json -Depth 30)};if((Get-Command ConvertFrom-Json).Parameters.ContainsKey('DateKind')){$parameters.DateKind='String'};ConvertFrom-Json @parameters}
        $displacedAfter=[pscustomobject][ordered]@{kind='windows-sddl';sddl='D:(A;ID;FA;;;SY)';readOnly=$false}
        $observedAfter=[pscustomobject][ordered]@{dacl=[pscustomobject][ordered]@{isNull=$true;isProtected=$false;aclBase64=$null};readOnly=$false}
        $newPending={
            param([ValidateSet('write-file','remove-file')][string]$Kind)
            $journal=Get-TestInstallJournalV2;$journal.phase='applying';$o=$journal.operations[0]
            $o.kind=$Kind;$o.before=(&$clone $o.after);$o.backupLeaf='operation-1.backup';$o.displacedMetadata=(&$clone $o.before.permissions)
            if($Kind-ceq'remove-file'){$o.method='tombstone-rename';$o.after=[pscustomobject][ordered]@{exists=$false;sha256=$null;length=$null;identity=$null;permissions=$null};$o.stageLeaf=$null}
            Assert-AiInstructionsInstallJournalV2 $journal|Out-Null
            return $journal
        }
        try{
            foreach($kind in @('write-file','remove-file')){
                $previous=&$newPending $kind
                $bound=&$clone $previous;$bound.operations[0].state='applied';$bound.operations[0].displacedAfterMetadata=(&$clone $displacedAfter)
                if($kind-ceq'write-file'){$bound.operations[0].observedAfter=(&$clone $observedAfter)}
                {Assert-AiInstructionsInstallJournalStoreTransition -Previous $previous -Next $bound|Out-Null}|Should Not Throw
                {&$transactionModule {param($left,$right)Assert-InstallJournalV2TrustedTransition -Previous $left -Next $right|Out-Null} (&$clone $previous) $bound}|Should Not Throw

                $unbound=&$clone $previous;$unbound.operations[0].state='applied'
                if($kind-ceq'write-file'){$unbound.operations[0].observedAfter=(&$clone $observedAfter)}
                (Get-RuntimeContractError {Assert-AiInstructionsInstallJournalV2 $unbound|Out-Null})|Should Match 'displacedAfterMetadata must not be null'
                {Assert-AiInstructionsInstallJournalStoreTransition -Previous $previous -Next $unbound|Out-Null}|Should Throw
                {&$transactionModule {param($left,$right)Assert-InstallJournalV2TrustedTransition -Previous $left -Next $right|Out-Null} (&$clone $previous) $unbound}|Should Throw
            }
        }finally{Remove-Module $transactionModule -Force}
    }

    # Scenario: A transaction that reuses PersonalAgent evidence records refs/stash as an existing before=after update-git-ref CAS operation.
    # Purpose: Permit only the closed compare-only shape used to revalidate reuse decisions and reject target or object-ID drift.
    It 'UnitT225_accepts_only_the_closed_PersonalAgent_evidence_reuse_CAS_shape' {
        $journal=Get-TestInstallJournalV2
        $journal.operations=@($journal.operations)+@([pscustomobject][ordered]@{
            sequence=2;kind='update-git-ref';role='personal-agent-evidence-cas';method='update-ref'
            target=[pscustomobject][ordered]@{kind='git-ref';value='refs/stash'}
            before=[pscustomobject][ordered]@{exists=$true;objectId=('c'*40)}
            after=[pscustomobject][ordered]@{exists=$true;objectId=('c'*40)}
            observedAfter=$null;displacedMetadata=$null;displacedAfterMetadata=$null;stageLeaf=$null;backupLeaf=$null;quarantineLeaf=$null;state='pending'
        })
        {Assert-AiInstructionsInstallJournalV2 $journal|Out-Null}|Should Not Throw
        $clone={param($value)$parameters=@{InputObject=($value|ConvertTo-Json -Depth 30)};if((Get-Command ConvertFrom-Json).Parameters.ContainsKey('DateKind')){$parameters.DateKind='String'};ConvertFrom-Json @parameters}
        $wrongTarget=&$clone $journal;$wrongTarget.operations[1].target.value='refs/heads/main'
        (Get-RuntimeContractError {Assert-AiInstructionsInstallJournalV2 $wrongTarget|Out-Null})|Should Match 'PersonalAgent evidence CAS'
        $differentAfter=&$clone $journal;$differentAfter.operations[1].after.objectId=('d'*40)
        (Get-RuntimeContractError {Assert-AiInstructionsInstallJournalV2 $differentAfter|Out-Null})|Should Match 'PersonalAgent evidence CAS'
        $absent=&$clone $journal;$absent.operations[1].before.exists=$false;$absent.operations[1].before.objectId=$null
        (Get-RuntimeContractError {Assert-AiInstructionsInstallJournalV2 $absent|Out-Null})|Should Match 'PersonalAgent evidence CAS'
    }

    # Scenario: Consumer bootstrap coordinates legacy USER Skill retirement on Windows and Unix.
    # Purpose: Keep the Windows handle path unchanged while routing Unix through the verified platform flock primitive.
    It 'UnitT226a_routes_the_USER_migration_lock_through_the_platform_runtime_only_on_Unix' {
        $bootstrapPath=Join-Path $script:RepositoryRoot 'scripts/bootstrap-ai-instructions.ps1'
        $tokens=$null;$errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile($bootstrapPath,[ref]$tokens,[ref]$errors);@($errors).Count|Should Be 0
        $definition=@($ast.FindAll({param($node)$node-is[Management.Automation.Language.FunctionDefinitionAst]-and$node.Name-ceq'Open-UserSkillMigrationLock'},$true))[0].Extent.Text
        $definition|Should Match 'if\s*\(\s*-not\s+\$IsWindows\s*\)'
        $definition|Should Match "(?s)ExportedCommands\['Open-PlatformDirectory'\].*RelativePath\s+'\.agents'"
        $definition|Should Match "(?s)ExportedCommands\['Enter-PlatformLock'\].*update-agent-environment\.lock.*Mode\s+Exclusive.*TimeSpan\]::Zero"
        $definition|Should Match 'NativeFileMutation\]::OpenExclusiveUserUpdateLock'
        $definition.IndexOf("ExportedCommands['Enter-PlatformLock']",[StringComparison]::Ordinal)|Should BeLessThan $definition.IndexOf('NativeFileMutation]::OpenExclusiveUserUpdateLock',[StringComparison]::Ordinal)
    }

    # Scenario: Detached HEAD publication runs with a simulated pre-2.46 Git, then with HEAD changed to a different symbolic ref after the old detached OID was observed.
    # Purpose: Add the version seam and prove the atomic symref CAS preserves an external HEAD change while returning the required typed refusals.
    It 'UnitT227_requires_Git_2_46_and_preserves_HEAD_when_detached_to_symbolic_CAS_loses' {
        $bootstrapPath=Join-Path $script:RepositoryRoot 'scripts/bootstrap-ai-instructions.ps1'
        $tokens=$null;$errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile($bootstrapPath,[ref]$tokens,[ref]$errors);@($errors).Count|Should Be 0
        $definitions=@('Invoke-Git','Get-GitExitCode','Get-RepositoryGitVersion','Get-RepositoryHeadQueryState','Get-RepositoryHeadState','Set-RepositoryDetachedHeadSymbolicCompareAndSwap')|ForEach-Object{$name=$_;@($ast.FindAll({param($node)$node-is[Management.Automation.Language.FunctionDefinitionAst]-and$node.Name-ceq$name},$true))[0].Extent.Text}
        $gitExecutable=(Get-Command git -ErrorAction Stop).Source
        $versionRepo=Join-Path $TestDrive 'head-version';New-Item -ItemType Directory -Path $versionRepo|Out-Null;& git -C $versionRepo init -q;& git -C $versionRepo config user.name test;& git -C $versionRepo config user.email test@example.test;[IO.File]::WriteAllText((Join-Path $versionRepo 'a'),'a');& git -C $versionRepo add a;& git -C $versionRepo commit -qm initial;$versionOid=(@(& git -C $versionRepo rev-parse HEAD)|Select-Object -First 1).Trim();& git -C $versionRepo checkout -q --detach $versionOid
        $versionCode=& {param($defs,$git,$repo,$oid)$GitExecutable=$git;foreach($definition in $defs){Invoke-Expression $definition};function Get-RepositoryGitVersion{param([string]$Repository);return [version]'2.45.0'};try{Set-RepositoryDetachedHeadSymbolicCompareAndSwap -Repository $repo -ExpectedObjectId $oid -NewReference 'refs/heads/remediation';$null}catch{Get-AiInstructionsRefusalCode $_}} $definitions $gitExecutable $versionRepo $versionOid
        $versionCode|Should Be capability-unavailable
        @(& git -C $versionRepo symbolic-ref -q HEAD)|Should BeNullOrEmpty

        $raceRepo=Join-Path $TestDrive 'head-race';New-Item -ItemType Directory -Path $raceRepo|Out-Null;& git -C $raceRepo init -q;& git -C $raceRepo config user.name test;& git -C $raceRepo config user.email test@example.test;[IO.File]::WriteAllText((Join-Path $raceRepo 'a'),'a');& git -C $raceRepo add a;& git -C $raceRepo commit -qm initial;$observed=(@(& git -C $raceRepo rev-parse HEAD)|Select-Object -First 1).Trim();[IO.File]::AppendAllText((Join-Path $raceRepo 'a'),'b');& git -C $raceRepo add a;& git -C $raceRepo commit -qm external;$external=(@(& git -C $raceRepo rev-parse HEAD)|Select-Object -First 1).Trim();& git -C $raceRepo branch external $external;& git -C $raceRepo symbolic-ref HEAD refs/heads/external
        $raceResult=& {param($defs,$git,$repo,$oid)$GitExecutable=$git;foreach($definition in $defs){Invoke-Expression $definition};try{Set-RepositoryDetachedHeadSymbolicCompareAndSwap -Repository $repo -ExpectedObjectId $oid -NewReference 'refs/heads/remediation';$null}catch{[pscustomobject]@{Code=(Get-AiInstructionsRefusalCode $_);Message=$_.Exception.Message}}} $definitions $gitExecutable $raceRepo $observed
        $raceResult.Code|Should Be interrupted-install
        $raceResult.Message|Should Match 'atomic symbolic-ref CAS refused'
        (@(& git -C $raceRepo symbolic-ref HEAD)|Select-Object -First 1).Trim()|Should BeExactly 'refs/heads/external'
    }

    # Scenario: Detached HEAD symref CAS fails for a non-race Git write error while HEAD remains detached at the observed object ID.
    # Purpose: Report the update-ref --stdin write failure without claiming that HEAD changed or that an external state was preserved.
    It 'UnitT227a_reports_detached_HEAD_symref_CAS_write_failure_when_HEAD_is_unchanged' {
        $bootstrapPath=Join-Path $script:RepositoryRoot 'scripts/bootstrap-ai-instructions.ps1'
        $tokens=$null;$errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile($bootstrapPath,[ref]$tokens,[ref]$errors);@($errors).Count|Should Be 0
        $definitions=@('Get-RepositoryGitVersion','Get-RepositoryHeadQueryState','Get-RepositoryHeadState','Set-RepositoryDetachedHeadSymbolicCompareAndSwap')|ForEach-Object{$name=$_;@($ast.FindAll({param($node)$node-is[Management.Automation.Language.FunctionDefinitionAst]-and$node.Name-ceq$name},$true))[0].Extent.Text}
        $expectedOid='a'*40
        $result=& {param($defs,$oid)foreach($definition in $defs){Invoke-Expression $definition};function Get-GitExitCode{param([string]$Repository,[string[]]$Arguments);if($Arguments[0]-ceq'symbolic-ref'){return 1};if($Arguments[0]-ceq'rev-parse'){return 0};throw "Unexpected exit-code probe: $($Arguments-join' ')"};function Invoke-Git{param([string]$Repository,[string[]]$Arguments,[string[]]$StandardInputLines);if($Arguments[0]-ceq'--version'){return 'git version 2.55.0'};if($Arguments[0]-ceq'update-ref'){throw 'injected update-ref stdin write failure'};if($Arguments[0]-ceq'rev-parse'){return $oid};throw "Unexpected git call: $($Arguments-join' ')"};try{Set-RepositoryDetachedHeadSymbolicCompareAndSwap -Repository 'fixture' -ExpectedObjectId $oid -NewReference 'refs/heads/remediation';$null}catch{[pscustomobject]@{Code=(Get-AiInstructionsRefusalCode $_);Message=$_.Exception.Message}}} $definitions $expectedOid
        $result.Code|Should Be interrupted-install
        $result.Message|Should Match 'git update-ref --stdin.*write failed'
        $result.Message|Should Match 'injected update-ref stdin write failure'
        $result.Message|Should Not Match 'HEAD changed after observation'
        $result.Message|Should Not Match 'external HEAD state was preserved'
    }

    # Scenario: Journal HEAD observation receives a symbolic-ref exit code other than Git's documented detached result.
    # Purpose: Preserve the Git diagnostic and prevent an I/O, permission, or repository error from being reported as detached HEAD.
    It 'UnitT227b_rejects_journal_HEAD_symbolic_ref_git_errors_instead_of_returning_detached' {
        $bootstrapPath=Join-Path $script:RepositoryRoot 'scripts/bootstrap-ai-instructions.ps1'
        $tokens=$null;$errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile($bootstrapPath,[ref]$tokens,[ref]$errors);@($errors).Count|Should Be 0
        $definitions=@('Get-RepositoryHeadQueryState','Get-RepositoryTransactionHeadState')|ForEach-Object{$name=$_;@($ast.FindAll({param($node)$node-is[Management.Automation.Language.FunctionDefinitionAst]-and$node.Name-ceq$name},$true))[0].Extent.Text}
        $headPath=Join-Path $TestDrive 'symbolic-error-HEAD';[IO.File]::WriteAllText($headPath,'ref: refs/heads/main')
        $journal=[pscustomobject]@{scope=[pscustomobject]@{repositoryRoot='fixture';gitDirectory=$TestDrive}}
        $result=& {param($defs,$value,$path)foreach($definition in $defs){Invoke-Expression $definition};function Get-ByteArraySha256{param([byte[]]$Bytes);return 'raw'};function Get-GitExitCode{param([string]$Repository,[string[]]$Arguments);return 128};function Invoke-Git{param([string]$Repository,[string[]]$Arguments);throw 'injected symbolic-ref read failure'};$value.scope.gitDirectory=Split-Path -Parent $path;Move-Item -LiteralPath $path -Destination (Join-Path $value.scope.gitDirectory 'HEAD');try{[pscustomobject]@{State=(Get-RepositoryTransactionHeadState $value);Message=$null}}catch{[pscustomobject]@{State=$null;Message=$_.Exception.Message}}} $definitions $journal $headPath
        $result.State|Should BeNullOrEmpty
        $result.Message|Should Match 'injected symbolic-ref read failure'
    }

    # Scenario: Journal HEAD observation resolves a symbolic ref, but rev-parse fails with a Git error rather than the documented missing-object result.
    # Purpose: Preserve the Git diagnostic and prevent an operational failure from being reported as an unborn symbolic HEAD.
    It 'UnitT227c_rejects_journal_HEAD_rev_parse_git_errors_instead_of_returning_unborn' {
        $bootstrapPath=Join-Path $script:RepositoryRoot 'scripts/bootstrap-ai-instructions.ps1'
        $tokens=$null;$errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile($bootstrapPath,[ref]$tokens,[ref]$errors);@($errors).Count|Should Be 0
        $definitions=@('Get-RepositoryHeadQueryState','Get-RepositoryTransactionHeadState')|ForEach-Object{$name=$_;@($ast.FindAll({param($node)$node-is[Management.Automation.Language.FunctionDefinitionAst]-and$node.Name-ceq$name},$true))[0].Extent.Text}
        $headDirectory=Join-Path $TestDrive 'rev-parse-error';New-Item -ItemType Directory -Path $headDirectory|Out-Null;[IO.File]::WriteAllText((Join-Path $headDirectory 'HEAD'),'ref: refs/heads/main')
        $journal=[pscustomobject]@{scope=[pscustomobject]@{repositoryRoot='fixture';gitDirectory=$headDirectory}}
        $result=& {param($defs,$value)foreach($definition in $defs){Invoke-Expression $definition};function Get-ByteArraySha256{param([byte[]]$Bytes);return 'raw'};function Get-GitExitCode{param([string]$Repository,[string[]]$Arguments);if($Arguments[0]-ceq'symbolic-ref'){return 0};return 128};function Invoke-Git{param([string]$Repository,[string[]]$Arguments);if($Arguments[0]-ceq'symbolic-ref'){return 'refs/heads/main'};throw 'injected rev-parse read failure'};try{[pscustomobject]@{State=(Get-RepositoryTransactionHeadState $value);Message=$null}}catch{[pscustomobject]@{State=$null;Message=$_.Exception.Message}}} $definitions $journal
        $result.State|Should BeNullOrEmpty
        $result.Message|Should Match 'injected rev-parse read failure'
    }

    # Scenario: Journal HEAD observation receives the three valid symbolic, detached, and unborn Git result combinations.
    # Purpose: Keep the established journal state shape and values byte-compatible while hardening only Git error handling.
    It 'UnitT227d_preserves_journal_HEAD_symbolic_detached_and_unborn_states' {
        $bootstrapPath=Join-Path $script:RepositoryRoot 'scripts/bootstrap-ai-instructions.ps1'
        $tokens=$null;$errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile($bootstrapPath,[ref]$tokens,[ref]$errors);@($errors).Count|Should Be 0
        $definitions=@('Get-RepositoryHeadQueryState','Get-RepositoryTransactionHeadState')|ForEach-Object{$name=$_;@($ast.FindAll({param($node)$node-is[Management.Automation.Language.FunctionDefinitionAst]-and$node.Name-ceq$name},$true))[0].Extent.Text}
        $headDirectory=Join-Path $TestDrive 'valid-head-states';New-Item -ItemType Directory -Path $headDirectory|Out-Null;[IO.File]::WriteAllText((Join-Path $headDirectory 'HEAD'),'fixture')
        $journal=[pscustomobject]@{scope=[pscustomobject]@{repositoryRoot='fixture';gitDirectory=$headDirectory}}
        $states=@('symbolic','detached','unborn')|ForEach-Object{& {param($defs,$value,$scenario)foreach($definition in $defs){Invoke-Expression $definition};function Get-ByteArraySha256{param([byte[]]$Bytes);return 'raw'};function Get-GitExitCode{param([string]$Repository,[string[]]$Arguments);if($Arguments[0]-ceq'symbolic-ref'){return $(if($scenario-ceq'detached'){1}else{0})};return $(if($scenario-ceq'unborn'){1}else{0})};function Invoke-Git{param([string]$Repository,[string[]]$Arguments);if($Arguments[0]-ceq'symbolic-ref'){return 'refs/heads/main'};if($Arguments[0]-ceq'rev-parse'){return ('a'*40)};throw "Unexpected git call: $($Arguments-join' ')"};Get-RepositoryTransactionHeadState $value} $definitions $journal $_}
        @($states).Count|Should Be 3
        $states[0].mode|Should BeExactly 'symbolic';$states[0].reference|Should BeExactly 'refs/heads/main';$states[0].objectId|Should BeExactly ('a'*40);$states[0].rawSha256|Should BeExactly 'raw'
        $states[1].mode|Should BeExactly 'detached';$states[1].reference|Should BeNullOrEmpty;$states[1].objectId|Should BeExactly ('a'*40);$states[1].rawSha256|Should BeExactly 'raw'
        $states[2].mode|Should BeExactly 'unborn';$states[2].reference|Should BeExactly 'refs/heads/main';$states[2].objectId|Should BeNullOrEmpty;$states[2].rawSha256|Should BeExactly 'raw'
    }

    # Scenario: refs/stash changes from the prepared before OID to an external OID immediately before evidence publication.
    # Purpose: Verify the evidence helper uses update-ref expected-old CAS, preserves the external ref, and returns interrupted-install.
    It 'UnitT228_preserves_external_refs_stash_when_evidence_CAS_loses' {
        $bootstrapPath=Join-Path $script:RepositoryRoot 'scripts/bootstrap-ai-instructions.ps1'
        $tokens=$null;$errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile($bootstrapPath,[ref]$tokens,[ref]$errors);@($errors).Count|Should Be 0
        $definitions=@('Invoke-Git','Get-RepositoryGitRefState','Get-RepositoryStashRefState','Invoke-RepositoryStashRefCompareAndSwap')|ForEach-Object{$name=$_;@($ast.FindAll({param($node)$node-is[Management.Automation.Language.FunctionDefinitionAst]-and$node.Name-ceq$name},$true))[0].Extent.Text}
        $repo=Join-Path $TestDrive 'stash-cas';New-Item -ItemType Directory -Path $repo|Out-Null;& git -C $repo init -q;& git -C $repo config user.name test;& git -C $repo config user.email test@example.test
        $oids=New-Object System.Collections.Generic.List[string];foreach($value in @('a','b','c')){[IO.File]::AppendAllText((Join-Path $repo 'a'),$value);& git -C $repo add a;& git -C $repo commit -qm $value;$oids.Add((@(& git -C $repo rev-parse HEAD)|Select-Object -First 1).Trim())}
        & git -C $repo update-ref refs/stash ([string]$oids[0]);$expected=[pscustomobject][ordered]@{exists=$true;objectId=[string]$oids[0]};& git -C $repo update-ref refs/stash ([string]$oids[1]) ([string]$oids[0])
        $gitExecutable=(Get-Command git -ErrorAction Stop).Source
        $result=& {param($defs,$git,$root,$before,$newOid)$GitExecutable=$git;foreach($definition in $defs){Invoke-Expression $definition};try{Invoke-RepositoryStashRefCompareAndSwap -Repository $root -Expected $before -NewObjectId $newOid -ReflogMessage evidence;$null}catch{[pscustomobject]@{Code=(Get-AiInstructionsRefusalCode $_);Message=$_.Exception.Message}}} $definitions $gitExecutable $repo $expected ([string]$oids[2])
        $result.Code|Should Be interrupted-install
        $result.Message|Should Match 'changed after the prepared decision'
        (@(& git -C $repo rev-parse refs/stash)|Select-Object -First 1).Trim()|Should BeExactly ([string]$oids[1])
    }

    # Scenario: refs/stash exists at the prepared OID, but both update-ref and its failure readback encounter Git errors.
    # Purpose: Preserve both Git diagnostics and classify the result as a write failure instead of a prepared-decision race.
    It 'UnitT228a_reports_refs_stash_write_failure_when_failure_readback_also_fails' {
        $bootstrapPath=Join-Path $script:RepositoryRoot 'scripts/bootstrap-ai-instructions.ps1'
        $tokens=$null;$errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile($bootstrapPath,[ref]$tokens,[ref]$errors);@($errors).Count|Should Be 0
        $definitions=@('Get-RepositoryGitRefState','Get-RepositoryStashRefState','Invoke-RepositoryStashRefCompareAndSwap')|ForEach-Object{$name=$_;@($ast.FindAll({param($node)$node-is[Management.Automation.Language.FunctionDefinitionAst]-and$node.Name-ceq$name},$true))[0].Extent.Text}
        $expected=[pscustomobject][ordered]@{exists=$true;objectId=('a'*40)}
        $result=& {param($defs,$before)foreach($definition in $defs){Invoke-Expression $definition};function Invoke-Git{param([string]$Repository,[string[]]$Arguments,[string[]]$StandardInputLines);if($Arguments[0]-ceq'rev-parse'){return 'sha1'};if($Arguments[0]-ceq'update-ref'){throw 'injected refs/stash update failure'};if($Arguments[0]-ceq'for-each-ref'){throw 'injected refs/stash readback failure'};throw "Unexpected git call: $($Arguments-join' ')"};try{Invoke-RepositoryStashRefCompareAndSwap -Repository 'fixture' -Expected $before -NewObjectId ('b'*40) -ReflogMessage evidence;$null}catch{[pscustomobject]@{Code=(Get-AiInstructionsRefusalCode $_);Message=$_.Exception.Message}}} $definitions $expected
        $result.Code|Should Be interrupted-install
        $result.Message|Should Match 'git update-ref refs/stash write failed'
        $result.Message|Should Match 'injected refs/stash update failure'
        $result.Message|Should Match 'injected refs/stash readback failure'
        $result.Message|Should Not Match 'changed after the prepared decision'
    }

    # Scenario: A prepared repo-v2 journal contains one retained manifest path and advances through every legal phase and operation generation via the production copy helper.
    # Purpose: Preserve retainedManifestPaths as an immutable array in every generation, accept the complete legal sequence in trusted and full parsers, and reject retained authority tampering.
    It 'UnitT229_preserves_nonempty_retained_manifest_authority_through_the_complete_legal_sequence' {
        $bootstrapPath=Join-Path $script:RepositoryRoot 'scripts/bootstrap-ai-instructions.ps1'
        $tokens=$null;$errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile($bootstrapPath,[ref]$tokens,[ref]$errors);@($errors).Count|Should Be 0
        $copyDefinition=@($ast.FindAll({param($node)$node-is[Management.Automation.Language.FunctionDefinitionAst]-and$node.Name-ceq'Copy-RepositoryInstallJournal'},$true))[0].Extent.Text
        Invoke-Expression $copyDefinition
        $transactionModule=Import-Module (Join-Path $script:RepositoryRoot 'scripts/ai-instructions-install-transaction.psm1') -Force -PassThru
        $clone={param($value)$parameters=@{InputObject=($value|ConvertTo-Json -Depth 30)};if((Get-Command ConvertFrom-Json).Parameters.ContainsKey('DateKind')){$parameters.DateKind='String'};ConvertFrom-Json @parameters}
        $assertTransition={
            param($previous,$next)
            $next.retainedManifestPaths-is[System.Array]|Should Be $true
            @($next.retainedManifestPaths).Count|Should Be 1
            {Assert-AiInstructionsInstallJournalV2 $next|Out-Null}|Should Not Throw
            {Assert-AiInstructionsInstallJournalStoreTransition -Previous $previous -Next $next|Out-Null}|Should Not Throw
            {&$transactionModule {param($left,$right)Assert-InstallJournalV2TrustedTransition -Previous $left -Next $right|Out-Null} $previous $next}|Should Not Throw
        }
        try{
            $prepared=Get-TestInstallJournalV2
            $prepared.retainedManifestPaths=[object[]]@([pscustomobject][ordered]@{targetPath='CLAUDE.md';sha256=('d'*64);length=[int64]3;identity=[pscustomobject][ordered]@{kind='windows-file-id';device='00000001';fileId='00000003'}})
            {Assert-AiInstructionsInstallJournalV2 $prepared|Out-Null}|Should Not Throw

            $applying=Copy-RepositoryInstallJournal -Journal $prepared -Phase applying
            &$assertTransition $prepared $applying
            $observedAfter=[pscustomobject][ordered]@{dacl=[pscustomobject][ordered]@{isNull=$true;isProtected=$false;aclBase64=$null};readOnly=$false}
            $operationApplied=Copy-RepositoryInstallJournal -Journal $applying -Sequence 1 -ObservedAfter $observedAfter
            &$assertTransition $applying $operationApplied
            $applied=Copy-RepositoryInstallJournal -Journal $operationApplied -Phase applied
            &$assertTransition $operationApplied $applied
            $committed=Copy-RepositoryInstallJournal -Journal $applied -Phase committed
            &$assertTransition $applied $committed

            $tampered=&$clone $committed;$tampered.retainedManifestPaths[0].sha256=('e'*64)
            {Assert-AiInstructionsInstallJournalStoreTransition -Previous $committed -Next $tampered|Out-Null}|Should Throw
            {&$transactionModule {param($left,$right)Assert-InstallJournalV2TrustedTransition -Previous $left -Next $right|Out-Null} $committed $tampered}|Should Throw
        }finally{Remove-Module $transactionModule -Force}
    }

    # Scenario: Bootstrap queries remote/config/tracked/diff state and Git returns an operational error rather than a documented negative result.
    # Purpose: Require each remaining exit-code consumer to preserve the Git diagnostic while retaining its documented negative-code contract.
    It 'UnitT230_hardens_all_remaining_bootstrap_Git_exit_code_consumers' {
        $bootstrapPath=Join-Path $script:RepositoryRoot 'scripts/bootstrap-ai-instructions.ps1'
        $tokens=$null;$errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile($bootstrapPath,[ref]$tokens,[ref]$errors);@($errors).Count|Should Be 0
        $getDefinition={param($name)@($ast.FindAll({param($node)$node-is[Management.Automation.Language.FunctionDefinitionAst]-and$node.Name-ceq$name},$true))[0].Extent.Text}
        $queryDefinition=&$getDefinition 'Get-GitQueryResult'
        $staticExpectations=@(
            @{Name='Test-IsCanonicalInstructionSourceRepository';Pattern="remote','get-url','origin'.*-NegativeExitCodes @\(2\)"},
            @{Name='Get-GitPathComparer';Pattern="core\.ignorecase'.*-NegativeExitCodes @\(1\)"},
            @{Name='Get-ClaudeProjectOwnedWorktreeRoots';Pattern="ls-files','--error-unmatch'.*-NegativeExitCodes @\(1\)"}
        )
        foreach($expectation in $staticExpectations){(& $getDefinition $expectation.Name)|Should Match $expectation.Pattern}
        foreach($command in @(
            @('remote','get-url','origin'),@('config','--bool','--get','core.ignorecase'),@('ls-files','--error-unmatch','--','CLAUDE.md')
        )){
            $message=& {param($definition,$arguments)Invoke-Expression $definition;function Get-GitExitCode{param([string]$Repository,[string[]]$Arguments);128};function Invoke-Git{param([string]$Repository,[string[]]$Arguments);throw "injected git error: $($Arguments-join' ')"};try{Get-GitQueryResult -Repository fixture -Arguments $arguments -NegativeExitCodes @(1,2)|Out-Null;$null}catch{$_.Exception.Message}} $queryDefinition $command
            $message|Should Match 'injected git error'
        }
        foreach($functionName in @('Test-GitPathHasChanges','Test-GitPathHasStagedChanges')){
            $definition=&$getDefinition $functionName
            $message=& {param($text,$name)Invoke-Expression $text;function Get-GitExitCode{param([string]$Repository,[string[]]$Arguments);128};function Invoke-Git{param([string]$Repository,[string[]]$Arguments);throw "injected diff error: $($Arguments-join' ')"};try{& $name -Repository fixture -Path managed.md|Out-Null;$null}catch{$_.Exception.Message}} $definition $functionName
            $message|Should Match 'injected diff error'
        }
    }

    # Scenario: diff --quiet initially reports an operational Git error, but the diagnostic rerun succeeds.
    # Purpose: The successful rerun must not turn the original failed inspection into a false "no changes" result.
    It 'UnitT230a_rejects_managed_path_diff_errors_when_diagnostic_rerun_succeeds' {
        $bootstrapPath=Join-Path $script:RepositoryRoot 'scripts/bootstrap-ai-instructions.ps1'
        $tokens=$null;$errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile($bootstrapPath,[ref]$tokens,[ref]$errors);@($errors).Count|Should Be 0
        $getDefinition={param($name)@($ast.FindAll({param($node)$node-is[Management.Automation.Language.FunctionDefinitionAst]-and$node.Name-ceq$name},$true))[0].Extent.Text}
        foreach($functionName in @('Test-GitPathHasChanges','Test-GitPathHasStagedChanges')){
            $definition=&$getDefinition $functionName
            $message=& {param($text,$name)Invoke-Expression $text;function Get-GitExitCode{param([string]$Repository,[string[]]$Arguments);128};function Invoke-Git{param([string]$Repository,[string[]]$Arguments);return @()};try{& $name -Repository fixture -Path managed.md|Out-Null;$null}catch{$_.Exception.Message}} $definition $functionName
            $message|Should Match 'Unable to inspect'
            $message|Should Match '128'
        }
    }

    # Scenario: diff --quiet reports a negative Windows NTSTATUS exit code for either managed-path inspection route.
    # Purpose: Treat every exit code other than the documented 0 or 1 result as an operational failure.
    It 'UnitT230b_rejects_negative_managed_path_diff_exit_codes' {
        $bootstrapPath=Join-Path $script:RepositoryRoot 'scripts/bootstrap-ai-instructions.ps1'
        $tokens=$null;$errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile($bootstrapPath,[ref]$tokens,[ref]$errors);@($errors).Count|Should Be 0
        $getDefinition={param($name)@($ast.FindAll({param($node)$node-is[Management.Automation.Language.FunctionDefinitionAst]-and$node.Name-ceq$name},$true))[0].Extent.Text}
        $negativeExitCode=-1073741510
        foreach($case in @(
            @{Name='Test-GitPathHasChanges';WorkingTreeExitCode=$negativeExitCode;IndexExitCode=0},
            @{Name='Test-GitPathHasChanges';WorkingTreeExitCode=0;IndexExitCode=$negativeExitCode},
            @{Name='Test-GitPathHasStagedChanges';WorkingTreeExitCode=0;IndexExitCode=$negativeExitCode}
        )){
            $definition=&$getDefinition $case.Name
            $message=& {
                param($text,$name,$workingTreeExitCode,$indexExitCode)
                Invoke-Expression $text
                function Get-GitExitCode {
                    param([string]$Repository,[string[]]$Arguments)
                    if($Arguments -contains '--cached'){return $indexExitCode}
                    return $workingTreeExitCode
                }
                function Invoke-Git { param([string]$Repository,[string[]]$Arguments);return @() }
                try{& $name -Repository fixture -Path managed.md|Out-Null;$null}catch{$_.Exception.Message}
            } $definition $case.Name $case.WorkingTreeExitCode $case.IndexExitCode
            $message|Should Match 'Unable to inspect'
            $message|Should Match ([regex]::Escape([string]$negativeExitCode))
        }
    }

    # Scenario: Bootstrap starts in an unborn repository or receives an operational rev-parse error while checking the initial HEAD.
    # Purpose: Preserve the existing unborn skip message, but fail with Git stderr instead of misreporting an operational error as no commit.
    It 'InterT231_distinguishes_unborn_HEAD_from_initial_HEAD_query_errors' {
        $bootstrapPath=Join-Path $script:RepositoryRoot 'scripts/bootstrap-ai-instructions.ps1'
        $repository=Join-Path $TestDrive 'bootstrap-head-query';New-Item -ItemType Directory -Force -Path $repository|Out-Null;& git -C $repository init --quiet
        $userHome=Join-Path $TestDrive 'isolated-user';New-Item -ItemType Directory -Force -Path $userHome|Out-Null
        $configuration=Join-Path $TestDrive 'missing-configuration.json'
        $unbornOutput=@(& pwsh -NoProfile -File $bootstrapPath -TargetRoot $repository -UserHome $userHome -ConfigurationPath $configuration -RuntimeRoot (Join-Path $script:RepositoryRoot 'scripts') 2>&1)
        $LASTEXITCODE|Should Be 0
        ($unbornOutput-join[Environment]::NewLine)|Should Match 'target repository has no commit'

        $realGit=(Get-Command git -ErrorAction Stop).Source
        if($IsWindows){
        $shim=Join-Path $TestDrive 'bootstrap-head-error.cmd'
        $batchRepository=$repository.Replace('%','%%')
        $batchRealGit=$realGit.Replace('%','%%')
        $shimText=@"
@echo off
setlocal
if "%~1"=="-C" if "%~2"=="$batchRepository" if "%~3"=="rev-parse" if "%~4"=="--verify" if "%~5"=="--quiet" if "%~6"=="HEAD" if "%7"=="" (
  1>&2 echo injected initial HEAD query failure
  exit /b 128
)
"$batchRealGit" %*
exit /b %errorlevel%
"@
        [IO.File]::WriteAllText($shim,$shimText,[Text.Encoding]::ASCII)
        }else{
            $shim=Join-Path $TestDrive 'bootstrap-head-error'
            $apostrophe=[string][char]39
            $doubleQuote=[string][char]34
            $escapedApostrophe=$apostrophe+$doubleQuote+$apostrophe+$doubleQuote+$apostrophe
            $quotedRepository=$apostrophe+$repository.Replace($apostrophe,$escapedApostrophe)+$apostrophe
            $quotedRealGit=$apostrophe+$realGit.Replace($apostrophe,$escapedApostrophe)+$apostrophe
            $shimText=@'
#!/bin/sh
if [ "$#" -eq 6 ] &&
   [ "$1" = "-C" ] &&
   [ "$2" = __REPOSITORY__ ] &&
   [ "$3" = "rev-parse" ] &&
   [ "$4" = "--verify" ] &&
   [ "$5" = "--quiet" ] &&
   [ "$6" = "HEAD" ]; then
  echo "injected initial HEAD query failure" >&2
  exit 128
fi
exec __REAL_GIT__ "$@"
'@
            $shimText=$shimText.Replace('__REPOSITORY__',$quotedRepository).Replace('__REAL_GIT__',$quotedRealGit)
            [IO.File]::WriteAllText($shim,$shimText,[Text.UTF8Encoding]::new($false))
            [IO.File]::SetUnixFileMode($shim,[IO.UnixFileMode]448)
        }
        $errorOutput=@(& pwsh -NoProfile -File $bootstrapPath -TargetRoot $repository -UserHome $userHome -ConfigurationPath $configuration -RuntimeRoot (Join-Path $script:RepositoryRoot 'scripts') -GitExecutable $shim 2>&1)
        $LASTEXITCODE|Should Not Be 0
        $normalizedErrorOutput=((($errorOutput-join[Environment]::NewLine)-replace '\x1b\[[0-9;?]*[ -/]*[@-~]','')-replace '\x1b','')-replace '(?m)^\s*\|\s?',' ' -replace '\s+',' '
        $normalizedErrorOutput|Should Match 'injected initial HEAD query failure'
        $normalizedErrorOutput|Should Not Match 'target repository has no commit'
    }

    # Scenario: Existing UTF-8 USER instructions vary encoding details and place headings around CommonMark HTML blocks, containers, fences, or indented code.
    # Purpose: Recognize only document-level managed/H2 headings and preserve every byte outside that boundary while installing canonical authority bytes.
    It 'UnitT232_merges_the_bootstrap_section_without_normalizing_personal_bytes' -TestCases @(
        @{Name='empty';Existing=[byte[]]@();Prefix=[byte[]]@();Suffix=[byte[]]@()},
        @{Name='bom-only';Existing=[byte[]]@(0xEF,0xBB,0xBF);Prefix=[byte[]]@(0xEF,0xBB,0xBF);Suffix=[byte[]]@()},
        @{Name='append-lf';Existing=[Text.UTF8Encoding]::new($false).GetBytes("personal  `n");Prefix=[Text.UTF8Encoding]::new($false).GetBytes("personal  `n`n");Suffix=[byte[]]@()},
        @{Name='append-crlf';Existing=[Text.UTF8Encoding]::new($false).GetBytes("personal`r`n");Prefix=[Text.UTF8Encoding]::new($false).GetBytes("personal`r`n`r`n");Suffix=[byte[]]@()},
        @{Name='append-lf-no-final-newline';Existing=[Text.UTF8Encoding]::new($false).GetBytes("personal`nlast");Prefix=[Text.UTF8Encoding]::new($false).GetBytes("personal`nlast`n`n");Suffix=[byte[]]@()},
        @{Name='append-crlf-no-final-newline';Existing=[Text.UTF8Encoding]::new($false).GetBytes("personal`r`nlast");Prefix=[Text.UTF8Encoding]::new($false).GetBytes("personal`r`nlast`r`n`r`n");Suffix=[byte[]]@()},
        @{Name='append-mixed-no-final-newline';Existing=[Text.UTF8Encoding]::new($false).GetBytes("one`ntwo`r`nlast");Prefix=[Text.UTF8Encoding]::new($false).GetBytes("one`ntwo`r`nlast`r`n`r`n");Suffix=[byte[]]@()},
        @{Name='append-multiple-lf';Existing=[Text.UTF8Encoding]::new($false).GetBytes("personal`n`n`n");Prefix=[Text.UTF8Encoding]::new($false).GetBytes("personal`n`n`n");Suffix=[byte[]]@()},
        @{Name='append-multiple';Existing=[Text.UTF8Encoding]::new($false).GetBytes("personal`r`n`r`n");Prefix=[Text.UTF8Encoding]::new($false).GetBytes("personal`r`n`r`n");Suffix=[byte[]]@()},
        @{Name='replace-mixed';Existing=[Text.UTF8Encoding]::new($false).GetBytes("before`r`n## Repository Instructions Bootstrap`nold  `n`n## Tail`r`nkeep  `r`n");Prefix=[Text.UTF8Encoding]::new($false).GetBytes("before`r`n");Suffix=[Text.UTF8Encoding]::new($false).GetBytes("## Tail`r`nkeep  `r`n")},
        @{Name='replace-lf-multiple-blank-lines';Existing=[Text.UTF8Encoding]::new($false).GetBytes("before`n## Repository Instructions Bootstrap`nold`n`n`n## Tail`nkeep`n");Prefix=[Text.UTF8Encoding]::new($false).GetBytes("before`n");Suffix=[Text.UTF8Encoding]::new($false).GetBytes("## Tail`nkeep`n")},
        @{Name='replace-crlf-multiple-blank-lines';Existing=[Text.UTF8Encoding]::new($false).GetBytes("before`r`n## Repository Instructions Bootstrap`r`nold`r`n`r`n`r`n## Tail`r`nkeep`r`n");Prefix=[Text.UTF8Encoding]::new($false).GetBytes("before`r`n");Suffix=[Text.UTF8Encoding]::new($false).GetBytes("## Tail`r`nkeep`r`n")},
        @{Name='replace-one-space-H2';Existing=[Text.UTF8Encoding]::new($false).GetBytes("## Repository Instructions Bootstrap`nold`n ## Tail`nkeep  `n");Prefix=[byte[]]@();Suffix=[Text.UTF8Encoding]::new($false).GetBytes(" ## Tail`nkeep  `n")},
        @{Name='replace-two-space-H2';Existing=[Text.UTF8Encoding]::new($false).GetBytes("## Repository Instructions Bootstrap`r`nold`r`n  ## Tail`r`nkeep  `r`n");Prefix=[byte[]]@();Suffix=[Text.UTF8Encoding]::new($false).GetBytes("  ## Tail`r`nkeep  `r`n")},
        @{Name='replace-three-space-H2';Existing=[Text.UTF8Encoding]::new($false).GetBytes("## Repository Instructions Bootstrap`nold`n   ## Tail`nkeep`n");Prefix=[byte[]]@();Suffix=[Text.UTF8Encoding]::new($false).GetBytes("   ## Tail`nkeep`n")},
        @{Name='ignore-four-space-H2';Existing=[Text.UTF8Encoding]::new($false).GetBytes("## Repository Instructions Bootstrap`nold`n    ## Code`nnot a boundary`n## Tail`nkeep`n");Prefix=[byte[]]@();Suffix=[Text.UTF8Encoding]::new($false).GetBytes("## Tail`nkeep`n")},
        @{Name='ignore-tab-indented-H2';Existing=[Text.UTF8Encoding]::new($false).GetBytes("## Repository Instructions Bootstrap`nold`n`t## Code`nnot a boundary`n## Tail`nkeep`n");Prefix=[byte[]]@();Suffix=[Text.UTF8Encoding]::new($false).GetBytes("## Tail`nkeep`n")},
        @{Name='ignore-H3';Existing=[Text.UTF8Encoding]::new($false).GetBytes("## Repository Instructions Bootstrap`nold`n### Child`nnot a boundary`n## Tail`nkeep`n");Prefix=[byte[]]@();Suffix=[Text.UTF8Encoding]::new($false).GetBytes("## Tail`nkeep`n")},
        @{Name='ignore-fenced-H2';Existing=[Text.UTF8Encoding]::new($false).GetBytes("## Repository Instructions Bootstrap`nold`n~~~text`n## fenced heading`n~~~~`n  ## Tail`nkeep`n");Prefix=[byte[]]@();Suffix=[Text.UTF8Encoding]::new($false).GetBytes("  ## Tail`nkeep`n")},
        @{Name='append-only-backtick-fenced-managed-heading';Existing=[Text.UTF8Encoding]::new($false).GetBytes((@('# Personal','```md','## Repository Instructions Bootstrap','example','```')-join"`n")+"`n");Prefix=[Text.UTF8Encoding]::new($false).GetBytes((@('# Personal','```md','## Repository Instructions Bootstrap','example','```','')-join"`n")+"`n");Suffix=[byte[]]@()},
        @{Name='append-only-tilde-fenced-managed-heading';Existing=[Text.UTF8Encoding]::new($false).GetBytes("# Personal`n~~~md`n## Repository Instructions Bootstrap`nexample`n~~~~`n");Prefix=[Text.UTF8Encoding]::new($false).GetBytes("# Personal`n~~~md`n## Repository Instructions Bootstrap`nexample`n~~~~`n`n");Suffix=[byte[]]@()},
        @{Name='replace-real-section-after-fenced-example';Existing=[Text.UTF8Encoding]::new($false).GetBytes((@('```md','## Repository Instructions Bootstrap','example','``` ','## Repository Instructions Bootstrap','old','## Tail','keep')-join"`n")+"`n");Prefix=[Text.UTF8Encoding]::new($false).GetBytes((@('```md','## Repository Instructions Bootstrap','example','``` ')-join"`n")+"`n");Suffix=[Text.UTF8Encoding]::new($false).GetBytes("## Tail`nkeep`n")},
        @{Name='replace-before-multiline-setext-H2';Existing=[Text.UTF8Encoding]::new($false).GetBytes("## Repository Instructions Bootstrap`r`n- old`r`n`r`nPersonal notes`r`ncontinued title`r`n-------------`r`nKEEP  `r`n");Prefix=[byte[]]@();Separator=[Text.UTF8Encoding]::new($false).GetBytes("`r`n");Suffix=[Text.UTF8Encoding]::new($false).GetBytes("Personal notes`r`ncontinued title`r`n-------------`r`nKEEP  `r`n")},
        @{Name='ignore-blank-then-thematic-break';Existing=[Text.UTF8Encoding]::new($false).GetBytes("## Repository Instructions Bootstrap`nold`n`n---`nmanaged body continues`n");Prefix=[byte[]]@();Suffix=[byte[]]@()},
        @{Name='thematic-star-spaced-before-one-space-H2';Existing=[Text.UTF8Encoding]::new($false).GetBytes("## Repository Instructions Bootstrap`nold`n`n* * *`n ## Tail`nkeep`n");Prefix=[byte[]]@();Suffix=[Text.UTF8Encoding]::new($false).GetBytes(" ## Tail`nkeep`n")},
        @{Name='thematic-star-spaced-before-two-space-H2';Existing=[Text.UTF8Encoding]::new($false).GetBytes("## Repository Instructions Bootstrap`nold`n`n* * *`n  ## Tail`nkeep`n");Prefix=[byte[]]@();Suffix=[Text.UTF8Encoding]::new($false).GetBytes("  ## Tail`nkeep`n")},
        @{Name='thematic-star-spaced-before-three-space-H2';Existing=[Text.UTF8Encoding]::new($false).GetBytes("## Repository Instructions Bootstrap`nold`n`n* * *`n   ## Tail`nkeep`n");Prefix=[byte[]]@();Suffix=[Text.UTF8Encoding]::new($false).GetBytes("   ## Tail`nkeep`n")},
        @{Name='thematic-dash-spaced-before-one-space-H2';Existing=[Text.UTF8Encoding]::new($false).GetBytes("## Repository Instructions Bootstrap`nold`n`n- - -`n ## Tail`nkeep`n");Prefix=[byte[]]@();Suffix=[Text.UTF8Encoding]::new($false).GetBytes(" ## Tail`nkeep`n")},
        @{Name='thematic-dash-spaced-before-two-space-H2';Existing=[Text.UTF8Encoding]::new($false).GetBytes("## Repository Instructions Bootstrap`nold`n`n- - -`n  ## Tail`nkeep`n");Prefix=[byte[]]@();Suffix=[Text.UTF8Encoding]::new($false).GetBytes("  ## Tail`nkeep`n")},
        @{Name='thematic-dash-spaced-before-three-space-H2';Existing=[Text.UTF8Encoding]::new($false).GetBytes("## Repository Instructions Bootstrap`nold`n`n- - -`n   ## Tail`nkeep`n");Prefix=[byte[]]@();Suffix=[Text.UTF8Encoding]::new($false).GetBytes("   ## Tail`nkeep`n")},
        @{Name='thematic-underscore-spaced-before-one-space-H2';Existing=[Text.UTF8Encoding]::new($false).GetBytes("## Repository Instructions Bootstrap`nold`n`n_ _ _`n ## Tail`nkeep`n");Prefix=[byte[]]@();Suffix=[Text.UTF8Encoding]::new($false).GetBytes(" ## Tail`nkeep`n")},
        @{Name='thematic-underscore-spaced-before-two-space-H2';Existing=[Text.UTF8Encoding]::new($false).GetBytes("## Repository Instructions Bootstrap`nold`n`n_ _ _`n  ## Tail`nkeep`n");Prefix=[byte[]]@();Suffix=[Text.UTF8Encoding]::new($false).GetBytes("  ## Tail`nkeep`n")},
        @{Name='thematic-underscore-spaced-before-three-space-H2';Existing=[Text.UTF8Encoding]::new($false).GetBytes("## Repository Instructions Bootstrap`nold`n`n_ _ _`n   ## Tail`nkeep`n");Prefix=[byte[]]@();Suffix=[Text.UTF8Encoding]::new($false).GetBytes("   ## Tail`nkeep`n")},
        @{Name='thematic-star-compact-before-one-space-H2';Existing=[Text.UTF8Encoding]::new($false).GetBytes("## Repository Instructions Bootstrap`nold`n`n***`n ## Tail`nkeep`n");Prefix=[byte[]]@();Suffix=[Text.UTF8Encoding]::new($false).GetBytes(" ## Tail`nkeep`n")},
        @{Name='thematic-star-compact-before-two-space-H2';Existing=[Text.UTF8Encoding]::new($false).GetBytes("## Repository Instructions Bootstrap`nold`n`n***`n  ## Tail`nkeep`n");Prefix=[byte[]]@();Suffix=[Text.UTF8Encoding]::new($false).GetBytes("  ## Tail`nkeep`n")},
        @{Name='thematic-star-compact-before-three-space-H2';Existing=[Text.UTF8Encoding]::new($false).GetBytes("## Repository Instructions Bootstrap`nold`n`n***`n   ## Tail`nkeep`n");Prefix=[byte[]]@();Suffix=[Text.UTF8Encoding]::new($false).GetBytes("   ## Tail`nkeep`n")},
        @{Name='thematic-dash-compact-before-one-space-H2';Existing=[Text.UTF8Encoding]::new($false).GetBytes("## Repository Instructions Bootstrap`nold`n`n---`n ## Tail`nkeep`n");Prefix=[byte[]]@();Suffix=[Text.UTF8Encoding]::new($false).GetBytes(" ## Tail`nkeep`n")},
        @{Name='thematic-dash-compact-before-two-space-H2';Existing=[Text.UTF8Encoding]::new($false).GetBytes("## Repository Instructions Bootstrap`nold`n`n---`n  ## Tail`nkeep`n");Prefix=[byte[]]@();Suffix=[Text.UTF8Encoding]::new($false).GetBytes("  ## Tail`nkeep`n")},
        @{Name='thematic-dash-compact-before-three-space-H2';Existing=[Text.UTF8Encoding]::new($false).GetBytes("## Repository Instructions Bootstrap`nold`n`n---`n   ## Tail`nkeep`n");Prefix=[byte[]]@();Suffix=[Text.UTF8Encoding]::new($false).GetBytes("   ## Tail`nkeep`n")},
        @{Name='thematic-break-inside-list-stays-in-container';Existing=[Text.UTF8Encoding]::new($false).GetBytes("## Repository Instructions Bootstrap`nold`n- list item`n  * * *`n  ## Hidden list H2`n  keep`n## Tail`nkeep`n");Prefix=[byte[]]@();Suffix=[Text.UTF8Encoding]::new($false).GetBytes("## Tail`nkeep`n")},
        @{Name='ignore-fenced-ATX-and-Setext';Existing=[Text.UTF8Encoding]::new($false).GetBytes((@('## Repository Instructions Bootstrap','old','```md','Fenced title','---','## Fenced ATX','``` ','Personal tail','---','KEEP')-join"`n")+"`n");Prefix=[byte[]]@();Separator=[Text.UTF8Encoding]::new($false).GetBytes("`n");Suffix=[Text.UTF8Encoding]::new($false).GetBytes("Personal tail`n---`nKEEP`n")},
        @{Name='ignore-indented-code-managed-heading';Existing=[Text.UTF8Encoding]::new($false).GetBytes("## Repository Instructions Bootstrap`nold`n`n    ## Repository Instructions Bootstrap`n    example`n## Tail`nkeep`n");Prefix=[byte[]]@();Suffix=[Text.UTF8Encoding]::new($false).GetBytes("## Tail`nkeep`n")},
        @{Name='html-type-1-script';Existing=[Text.UTF8Encoding]::new($false).GetBytes("<script type=`"text/plain`">`n## Repository Instructions Bootstrap`n## Hidden H2`n</script>`n## Repository Instructions Bootstrap`nold`n## Tail`nkeep`n");Prefix=[Text.UTF8Encoding]::new($false).GetBytes("<script type=`"text/plain`">`n## Repository Instructions Bootstrap`n## Hidden H2`n</script>`n");Suffix=[Text.UTF8Encoding]::new($false).GetBytes("## Tail`nkeep`n")},
        @{Name='html-type-2-comment';Existing=[Text.UTF8Encoding]::new($false).GetBytes("<!--`n## Repository Instructions Bootstrap`n## Hidden H2`n-->`n## Repository Instructions Bootstrap`nold`n## Tail`nkeep`n");Prefix=[Text.UTF8Encoding]::new($false).GetBytes("<!--`n## Repository Instructions Bootstrap`n## Hidden H2`n-->`n");Suffix=[Text.UTF8Encoding]::new($false).GetBytes("## Tail`nkeep`n")},
        @{Name='html-type-3-processing-instruction';Existing=[Text.UTF8Encoding]::new($false).GetBytes("<?fixture`n## Repository Instructions Bootstrap`n## Hidden H2`n?>`n## Repository Instructions Bootstrap`nold`n## Tail`nkeep`n");Prefix=[Text.UTF8Encoding]::new($false).GetBytes("<?fixture`n## Repository Instructions Bootstrap`n## Hidden H2`n?>`n");Suffix=[Text.UTF8Encoding]::new($false).GetBytes("## Tail`nkeep`n")},
        @{Name='html-type-4-declaration';Existing=[Text.UTF8Encoding]::new($false).GetBytes("<!FIXTURE`n## Repository Instructions Bootstrap`n## Hidden H2`n>`n## Repository Instructions Bootstrap`nold`n## Tail`nkeep`n");Prefix=[Text.UTF8Encoding]::new($false).GetBytes("<!FIXTURE`n## Repository Instructions Bootstrap`n## Hidden H2`n>`n");Suffix=[Text.UTF8Encoding]::new($false).GetBytes("## Tail`nkeep`n")},
        @{Name='html-type-5-cdata';Existing=[Text.UTF8Encoding]::new($false).GetBytes("<![CDATA[`n## Repository Instructions Bootstrap`n## Hidden H2`n]]>`n## Repository Instructions Bootstrap`nold`n## Tail`nkeep`n");Prefix=[Text.UTF8Encoding]::new($false).GetBytes("<![CDATA[`n## Repository Instructions Bootstrap`n## Hidden H2`n]]>`n");Suffix=[Text.UTF8Encoding]::new($false).GetBytes("## Tail`nkeep`n")},
        @{Name='html-type-6-block-tag';Existing=[Text.UTF8Encoding]::new($false).GetBytes("<div>`n## Repository Instructions Bootstrap`n## Hidden H2`n</div>`n`n## Repository Instructions Bootstrap`nold`n## Tail`nkeep`n");Prefix=[Text.UTF8Encoding]::new($false).GetBytes("<div>`n## Repository Instructions Bootstrap`n## Hidden H2`n</div>`n`n");Suffix=[Text.UTF8Encoding]::new($false).GetBytes("## Tail`nkeep`n")},
        @{Name='html-type-7-complete-tag';Existing=[Text.UTF8Encoding]::new($false).GetBytes("<fixture data-kind='example'>`n## Repository Instructions Bootstrap`n## Hidden H2`n</fixture>`n`n## Repository Instructions Bootstrap`nold`n## Tail`nkeep`n");Prefix=[Text.UTF8Encoding]::new($false).GetBytes("<fixture data-kind='example'>`n## Repository Instructions Bootstrap`n## Hidden H2`n</fixture>`n`n");Suffix=[Text.UTF8Encoding]::new($false).GetBytes("## Tail`nkeep`n")},
        @{Name='html-type-7-does-not-interrupt-paragraph';Existing=[Text.UTF8Encoding]::new($false).GetBytes("personal paragraph`n<fixture>`n## Repository Instructions Bootstrap`nold`n## Tail`nkeep`n");Prefix=[Text.UTF8Encoding]::new($false).GetBytes("personal paragraph`n<fixture>`n");Suffix=[Text.UTF8Encoding]::new($false).GetBytes("## Tail`nkeep`n")},
        @{Name='list-fenced-and-indented-examples';Existing=[Text.UTF8Encoding]::new($false).GetBytes("- ~~~md`n  ## Repository Instructions Bootstrap`n  ## Hidden H2`n  ~~~~`n- indented example`n`n      ## Repository Instructions Bootstrap`n      ## Hidden H2`n## Repository Instructions Bootstrap`nold`n## Tail`nkeep`n");Prefix=[Text.UTF8Encoding]::new($false).GetBytes("- ~~~md`n  ## Repository Instructions Bootstrap`n  ## Hidden H2`n  ~~~~`n- indented example`n`n      ## Repository Instructions Bootstrap`n      ## Hidden H2`n");Suffix=[Text.UTF8Encoding]::new($false).GetBytes("## Tail`nkeep`n")},
        @{Name='blockquote-fenced-and-indented-examples';Existing=[Text.UTF8Encoding]::new($false).GetBytes("> ~~~md`n> ## Repository Instructions Bootstrap`n> ## Hidden H2`n> ~~~~`n>     ## Repository Instructions Bootstrap`n>     ## Hidden H2`n## Repository Instructions Bootstrap`nold`n## Tail`nkeep`n");Prefix=[Text.UTF8Encoding]::new($false).GetBytes("> ~~~md`n> ## Repository Instructions Bootstrap`n> ## Hidden H2`n> ~~~~`n>     ## Repository Instructions Bootstrap`n>     ## Hidden H2`n");Suffix=[Text.UTF8Encoding]::new($false).GetBytes("## Tail`nkeep`n")},
        @{Name='container-H2-is-not-top-level-boundary';Existing=[Text.UTF8Encoding]::new($false).GetBytes("## Repository Instructions Bootstrap`nold`n- ## List H2`n  keep`n> ## Quote H2`n> keep`n## Tail`nkeep`n");Prefix=[byte[]]@();Suffix=[Text.UTF8Encoding]::new($false).GetBytes("## Tail`nkeep`n")},
        @{Name='container-lazy-continuation-and-Setext';Existing=[Text.UTF8Encoding]::new($false).GetBytes("- list paragraph`nlazy continuation`n  ---`n> quote paragraph`nlazy continuation`n> ---`n## Repository Instructions Bootstrap`nold`n## Tail`nkeep`n");Prefix=[Text.UTF8Encoding]::new($false).GetBytes("- list paragraph`nlazy continuation`n  ---`n> quote paragraph`nlazy continuation`n> ---`n");Suffix=[Text.UTF8Encoding]::new($false).GetBytes("## Tail`nkeep`n")},
        @{Name='nested-container-fenced-example';Existing=[Text.UTF8Encoding]::new($false).GetBytes("> - ~~~md`n>   ## Repository Instructions Bootstrap`n>   ## Hidden H2`n>   ~~~~`n## Repository Instructions Bootstrap`nold`n## Tail`nkeep`n");Prefix=[Text.UTF8Encoding]::new($false).GetBytes("> - ~~~md`n>   ## Repository Instructions Bootstrap`n>   ## Hidden H2`n>   ~~~~`n");Suffix=[Text.UTF8Encoding]::new($false).GetBytes("## Tail`nkeep`n")}
    ) {
        param($Name,$Existing,$Prefix,$Separator=[byte[]]@(),$Suffix)
        [byte[]]$section=[IO.File]::ReadAllBytes((Join-Path $script:RepositoryRoot 'instructions/common/bootstrap-section.md'))
        [byte[]]$actual=Get-InstallerBootstrapSectionContent -ExistingBytes ([byte[]]$Existing) -SectionBytes $section
        [byte[]]$expected=[byte[]]@(([byte[]]$Prefix)+$section+([byte[]]$Separator)+([byte[]]$Suffix))
        [Convert]::ToBase64String($actual)|Should Be ([Convert]::ToBase64String($expected))
    }

    # Scenario: An LF or CRLF managed section is followed by a Setext H2 whose separating blank line belongs to the replaced range.
    # Purpose: Restore one existing-style blank line before the Setext suffix and keep the exact bytes stable on a second merge.
    It 'UnitT232b_separates_a_Setext_H2_suffix_and_is_exact_byte_idempotent' -TestCases @(
        @{Name='LF';Newline="`n"},
        @{Name='CRLF';Newline="`r`n"}
    ) {
        param($Name,$Newline)
        $utf8=[Text.UTF8Encoding]::new($false)
        [byte[]]$section=[IO.File]::ReadAllBytes((Join-Path $script:RepositoryRoot 'instructions/common/bootstrap-section.md'))
        [byte[]]$suffix=$utf8.GetBytes("Personal notes${Newline}--------------${Newline}KEEP  ${Newline}")
        [byte[]]$existing=$utf8.GetBytes("## Repository Instructions Bootstrap${Newline}- old${Newline}${Newline}Personal notes${Newline}--------------${Newline}KEEP  ${Newline}")
        [byte[]]$expected=[byte[]]@($section+$utf8.GetBytes($Newline)+$suffix)

        [byte[]]$first=Get-InstallerBootstrapSectionContent -ExistingBytes $existing -SectionBytes $section
        [byte[]]$second=Get-InstallerBootstrapSectionContent -ExistingBytes $first -SectionBytes $section

        [Convert]::ToBase64String($first)|Should Be ([Convert]::ToBase64String($expected))
        [Convert]::ToBase64String($second)|Should Be ([Convert]::ToBase64String($expected))
    }

    # Scenario: Managed instructions bytes have invalid encoding, duplicate or ambiguous headings, bare CR, or an unclosed explicit-marker block.
    # Purpose: Fail closed with actionable encoding or boundary remediation before either installer or coordinator can plan a mutation.
    It 'UnitT233_rejects_ambiguous_or_non_UTF8_managed_instruction_bytes' -TestCases @(
        @{Name='invalid UTF-8';Bytes=[byte[]]@(0xC3,0x28);Message='valid UTF-8'},
        @{Name='UTF-16 LE';Bytes=[byte[]]@(0xFF,0xFE,0x41,0x00);Message='UTF-16'},
        @{Name='UTF-32 BE';Bytes=[byte[]]@(0x00,0x00,0xFE,0xFF);Message='UTF-32'},
        @{Name='UTF-16 LE without BOM';Bytes=[Text.Encoding]::Unicode.GetBytes('ASCII');Message='NUL bytes'},
        @{Name='UTF-16 BE without BOM';Bytes=[Text.Encoding]::BigEndianUnicode.GetBytes('ASCII');Message='NUL bytes'},
        @{Name='UTF-32 LE without BOM';Bytes=[Text.Encoding]::UTF32.GetBytes('ASCII');Message='NUL bytes'},
        @{Name='UTF-32 BE without BOM';Bytes=[Text.UTF32Encoding]::new($true,$false).GetBytes('ASCII');Message='NUL bytes'},
        @{Name='duplicate BOM';Bytes=[byte[]]@(0xEF,0xBB,0xBF,0xEF,0xBB,0xBF);Message='more than one UTF-8 BOM'},
        @{Name='duplicate heading';Bytes=[Text.UTF8Encoding]::new($false).GetBytes("## Repository Instructions Bootstrap`nold`n## Repository Instructions Bootstrap`nold`n");Message='duplicate'},
        @{Name='ambiguous heading';Bytes=[Text.UTF8Encoding]::new($false).GetBytes(" ## Repository Instructions Bootstrap`nold`n");Message='ambiguous'},
        @{Name='bare CR';Bytes=[Text.UTF8Encoding]::new($false).GetBytes("personal`rold");Message='bare CR'},
        @{Name='unclosed fenced code';Bytes=[Text.UTF8Encoding]::new($false).GetBytes("## Repository Instructions Bootstrap`nold`n~~~`n## fenced heading`n");Message='unclosed fenced code block'},
        @{Name='unclosed fence before any real section';Bytes=[Text.UTF8Encoding]::new($false).GetBytes((@('```md','## Repository Instructions Bootstrap','example')-join"`n")+"`n");Message='unclosed fenced code block'},
        @{Name='unclosed HTML type 1';Bytes=[Text.UTF8Encoding]::new($false).GetBytes("<script>`n## Repository Instructions Bootstrap`nexample`n");Message='unclosed CommonMark HTML block type 1'},
        @{Name='unclosed HTML type 2';Bytes=[Text.UTF8Encoding]::new($false).GetBytes("<!--`n## Repository Instructions Bootstrap`nexample`n");Message='unclosed CommonMark HTML block type 2'},
        @{Name='ambiguous Setext paragraph after list';Bytes=[Text.UTF8Encoding]::new($false).GetBytes("## Repository Instructions Bootstrap`nold`n- list item`ncontinued paragraph`n---`nKEEP`n");Message='Setext H2 paragraph boundary'}
    ) {
        param($Name,$Bytes,$Message)
        [byte[]]$section=[IO.File]::ReadAllBytes((Join-Path $script:RepositoryRoot 'instructions/common/bootstrap-section.md'))
        (Get-RuntimeContractError {Get-InstallerBootstrapSectionContent -ExistingBytes ([byte[]]$Bytes) -SectionBytes $section|Out-Null})|Should Match ([regex]::Escape($Message))
    }

    # Scenario: A v3 bundle omits the dedicated authority file or moves it below a nested directory.
    # Purpose: Bind the coordinator to exactly one root-level bootstrap-section.md and forbid inline or path fallback.
    It 'UnitT234_requires_one_root_bootstrap_section_in_runtime_bundle_v3' {
        $fixture=New-TestRuntimeV3Fixture -Path (Join-Path $TestDrive 'runtime-v3-bootstrap-section')
        $configuration=New-TestConfigurationDocument -SchemaVersion 5
        $configuration.catalog.ref=[string]$fixture.Bundle.commit
        Update-TestRuntimeV3ProjectionContract -Fixture $fixture
        {Assert-AiInstructionsRuntimeBundleV3 -Bundle $fixture.Bundle -Configuration $configuration -RuntimeRoot $fixture.Root|Out-Null}|Should Not Throw
        Remove-Item -LiteralPath (Join-Path $fixture.Root 'bootstrap-section.md') -Force
        Update-TestRuntimeV3Inventory -Fixture $fixture
        (Get-RuntimeContractError {Assert-AiInstructionsRuntimeBundleV3 -Bundle $fixture.Bundle -Configuration $configuration -RuntimeRoot $fixture.Root|Out-Null})|Should Match 'bootstrap-section.md'
    }

    # Scenario: The verified bootstrap template is rendered for Windows and for a Unix receipt whose physical pwsh path contains spaces and an apostrophe.
    # Purpose: Preserve today's Windows bytes while producing a POSIX-shell-parseable absolute pwsh invocation without consulting PATH.
    It 'UnitT234a_renders_the_verified_bootstrap_template_for_Windows_and_Unix' {
        $utf8=[Text.UTF8Encoding]::new($false,$true)
        [byte[]]$template=[IO.File]::ReadAllBytes((Join-Path $script:RepositoryRoot 'instructions/common/bootstrap-section.md'))
        $templateText=$utf8.GetString($template)
        $windowsInvocation='$codexHome = if (-not [string]::IsNullOrWhiteSpace($env:CODEX_HOME)) { $env:CODEX_HOME } else { Join-Path $HOME ''.codex'' }; & (Join-Path $codexHome ''hooks\bootstrap-ai-instructions.ps1'')'
        $windowsPath='C:\Program Files\PowerShell\7\pwsh.exe'
        $windowsReceipt=[pscustomobject]@{os='windows';runtime=[pscustomobject]@{powerShellExecutablePath=$windowsPath};capabilities=@([pscustomobject]@{name='powershell-runtime';status='available';evidence=@("Physical pwsh identity and version probe passed: $windowsPath")})}
        [byte[]]$windows=Get-AiInstructionsBootstrapSectionBytes -TemplateBytes $template -CapabilityReceipt $windowsReceipt
        $utf8.GetString($windows)|Should Be $templateText.Replace('{{AI_INSTRUCTIONS_PWSH_INVOCATION}}',$windowsInvocation)

        $unixPath="/opt/pwsh versions/owner's/pwsh"
        $unixReceipt=[pscustomobject]@{os='linux';runtime=[pscustomobject]@{powerShellExecutablePath=$unixPath};capabilities=@([pscustomobject]@{name='powershell-runtime';status='available';evidence=@("Physical pwsh identity and version probe passed: $unixPath")})}
        $shadowDirectory=Join-Path $TestDrive 'path-shadow';New-Item -ItemType Directory -Force -Path $shadowDirectory|Out-Null
        [IO.File]::WriteAllText((Join-Path $shadowDirectory 'pwsh'),"#!/bin/sh`nexit 99`n",[Text.UTF8Encoding]::new($false))
        $oldPath=$env:PATH
        try {
            $env:PATH=$shadowDirectory
            [byte[]]$unix=Get-AiInstructionsBootstrapSectionBytes -TemplateBytes $template -CapabilityReceipt $unixReceipt
        }
        finally{$env:PATH=$oldPath}
        $unixText=$utf8.GetString($unix)
        $escapedApostrophe="'"+'"'+"'"+'"'+"'"
        $expectedUnix="'/opt/pwsh versions/owner"+$escapedApostrophe+"s/pwsh' -NoProfile -NonInteractive -File "+'"$codexHome/hooks/bootstrap-ai-instructions.ps1"'
        $unixText|Should Match ([regex]::Escape($expectedUnix))
        $unixText|Should Not Match ([regex]::Escape((Join-Path $shadowDirectory 'pwsh')))
        $command=[regex]::Match($unixText,'(?m)^- .*?`(?<command>[^`]+)`').Groups['command'].Value
        $sh=(Get-Command sh -CommandType Application -ErrorAction Stop|Select-Object -First 1).Source
        & $sh -n -c $command
        $LASTEXITCODE|Should Be 0
    }

    # Scenario: The renderer sees invalid complete {{...}} template tokens or an unsupported platform/path receipt.
    # Purpose: Fail closed before desired-state or installer bytes can be planned from an ambiguous authority; an unclosed {{ is not a token boundary.
    It 'UnitT234b_rejects_malformed_bootstrap_templates_and_unverified_Unix_paths' -TestCases @(
        @{Name='no placeholder';Template="## Repository Instructions Bootstrap`n`n- missing`n";Os='windows';Path='C:\pwsh.exe';Status='available';Code='projection-runtime-unavailable'},
        @{Name='two placeholders';Template="## Repository Instructions Bootstrap`n`n- {{AI_INSTRUCTIONS_PWSH_INVOCATION}} {{AI_INSTRUCTIONS_PWSH_INVOCATION}}`n";Os='windows';Path='C:\pwsh.exe';Status='available';Code='projection-runtime-unavailable'},
        @{Name='unknown placeholder';Template="## Repository Instructions Bootstrap`n`n- {{AI_INSTRUCTIONS_UNKNOWN_PLACEHOLDER}}`n";Os='windows';Path='C:\pwsh.exe';Status='available';Code='projection-runtime-unavailable'},
        @{Name='valid plus lower-case unknown';Template="## Repository Instructions Bootstrap`n`n- {{AI_INSTRUCTIONS_PWSH_INVOCATION}} {{unexpected_placeholder}}`n";Os='windows';Path='C:\pwsh.exe';Status='available';Code='projection-runtime-unavailable'},
        @{Name='valid plus spaced unknown';Template="## Repository Instructions Bootstrap`n`n- {{AI_INSTRUCTIONS_PWSH_INVOCATION}} {{ AI_X }}`n";Os='windows';Path='C:\pwsh.exe';Status='available';Code='projection-runtime-unavailable'},
        @{Name='relative Unix path';Template="## Repository Instructions Bootstrap`n`n- {{AI_INSTRUCTIONS_PWSH_INVOCATION}}`n";Os='linux';Path='shadow/pwsh';Status='available';Code='capability-unavailable'},
        @{Name='Unix path differs from physical verification evidence';Template="## Repository Instructions Bootstrap`n`n- {{AI_INSTRUCTIONS_PWSH_INVOCATION}}`n";Os='linux';Path='/tmp/path-shadow/pwsh';EvidencePath='/opt/verified/pwsh';Status='available';Code='capability-unavailable'},
        @{Name='unverified Unix receipt path';Template="## Repository Instructions Bootstrap`n`n- {{AI_INSTRUCTIONS_PWSH_INVOCATION}}`n";Os='linux';Path='/tmp/path-shadow/pwsh';Status='unavailable';Code='capability-unavailable'},
        @{Name='Unix path contains Markdown backtick';Template="## Repository Instructions Bootstrap`n`n- {{AI_INSTRUCTIONS_PWSH_INVOCATION}}`n";Os='linux';Path='/opt/pw`sh/pwsh';Status='available';Code='capability-unavailable'}
    ) {
        param($Name,$Template,$Os,$Path,$Status,$EvidencePath,$Code)
        if([string]::IsNullOrWhiteSpace([string]$EvidencePath)){$EvidencePath=$Path}
        $receipt=[pscustomobject]@{os=$Os;runtime=[pscustomobject]@{powerShellExecutablePath=$Path};capabilities=@([pscustomobject]@{name='powershell-runtime';status=$Status;evidence=@("Physical pwsh identity and version probe passed: $EvidencePath")})}
        [byte[]]$bytes=[Text.UTF8Encoding]::new($false).GetBytes($Template)
        $refusalError=Get-RuntimeContractError {Get-AiInstructionsBootstrapSectionBytes -TemplateBytes $bytes -CapabilityReceipt $receipt|Out-Null}
        $refusalError|Should Match 'bootstrap|placeholder|absolute|capability|verify'
        $refusalError|Should Match "ai-instructions-refusal-code=$Code"
    }

    # Scenario: The verified Unix pwsh receipt changes to a different canonical physical path.
    # Purpose: Produce one deterministic desired-byte update and remain byte-identical for repeated use of the same receipt.
    It 'UnitT234c_updates_bootstrap_bytes_only_when_the_verified_Unix_pwsh_path_changes' {
        [byte[]]$template=[IO.File]::ReadAllBytes((Join-Path $script:RepositoryRoot 'instructions/common/bootstrap-section.md'))
        $firstPath='/Applications/PowerShell 7/pwsh';$nextPath='/Applications/PowerShell 8/pwsh'
        $firstReceipt=[pscustomobject]@{os='macos';runtime=[pscustomobject]@{powerShellExecutablePath=$firstPath};capabilities=@([pscustomobject]@{name='powershell-runtime';status='available';evidence=@("Physical pwsh identity and version probe passed: $firstPath")})}
        $nextReceipt=[pscustomobject]@{os='macos';runtime=[pscustomobject]@{powerShellExecutablePath=$nextPath};capabilities=@([pscustomobject]@{name='powershell-runtime';status='available';evidence=@("Physical pwsh identity and version probe passed: $nextPath")})}
        [byte[]]$first=Get-AiInstructionsBootstrapSectionBytes -TemplateBytes $template -CapabilityReceipt $firstReceipt
        [byte[]]$same=Get-AiInstructionsBootstrapSectionBytes -TemplateBytes $template -CapabilityReceipt $firstReceipt
        [byte[]]$next=Get-AiInstructionsBootstrapSectionBytes -TemplateBytes $template -CapabilityReceipt $nextReceipt

        [Convert]::ToBase64String($same)|Should Be ([Convert]::ToBase64String($first))
        [Convert]::ToBase64String($next)|Should Not Be ([Convert]::ToBase64String($first))
    }

    # Scenario: Config v5 is created, carried forward, replaced, and cleared with capability evidence while omission remains byte-compatible.
    # Purpose: Persist deterministic evidence only in v5 and reject duplicate tuples before configuration bytes are written.
    It 'UnitT235_persists_normalizes_replaces_and_clears_v5_capability_evidence' {
        $configured=@(
            [pscustomobject]@{kind='environment';id='jira-cloud-api';state='configured'},
            [pscustomobject]@{kind='connector';id='datadog';state='configured'}
        )
        $created=ConvertTo-AiInstructionsSyncConfigurationV5 -ExistingConfiguration $null -CatalogRepository $script:CanonicalRepository -CatalogRef ('a'*40) -CapabilityEvidence $configured
        @($created.capabilityEvidence|ForEach-Object{"$($_.kind):$($_.id):$($_.state)"})|Should Be @('connector:datadog:configured','environment:jira-cloud-api:configured')
        {Assert-AiInstructionsSyncConfigurationV5 -Configuration $created}|Should Not Throw

        $carried=ConvertTo-AiInstructionsSyncConfigurationV5 -ExistingConfiguration $created -CatalogRepository $script:CanonicalRepository -CatalogRef ('b'*40)
        @($carried.capabilityEvidence|ForEach-Object{"$($_.kind):$($_.id):$($_.state)"})|Should Be @('connector:datadog:configured','environment:jira-cloud-api:configured')
        $replaced=ConvertTo-AiInstructionsSyncConfigurationV5 -ExistingConfiguration $carried -CatalogRepository $script:CanonicalRepository -CatalogRef ('c'*40) -CapabilityEvidence @([pscustomobject]@{kind='connector';id='datadog';state='absent'})
        @($replaced.capabilityEvidence|ForEach-Object{"$($_.kind):$($_.id):$($_.state)"})|Should Be @('connector:datadog:absent')
        $cleared=ConvertTo-AiInstructionsSyncConfigurationV5 -ExistingConfiguration $replaced -CatalogRepository $script:CanonicalRepository -CatalogRef ('d'*40) -CapabilityEvidence @()
        $cleared.PSObject.Properties.Name|Should Not Contain 'capabilityEvidence'

        $withoutEvidence=ConvertTo-AiInstructionsSyncConfigurationV5 -ExistingConfiguration $null -CatalogRepository $script:CanonicalRepository -CatalogRef ('e'*40)
        $withoutEvidence.PSObject.Properties.Name|Should Not Contain 'capabilityEvidence'
        $duplicate=@([pscustomobject]@{kind='connector';id='datadog';state='configured'},[pscustomobject]@{kind='connector';id='datadog';state='absent'})
        (Get-RuntimeContractError {ConvertTo-AiInstructionsSyncConfigurationV5 -ExistingConfiguration $null -CatalogRepository $script:CanonicalRepository -CatalogRef ('f'*40) -CapabilityEvidence $duplicate})|Should Match 'duplicate'
    }

    # Scenario: The install-journal tokenizer implementation is inspected without executing a timing-sensitive benchmark.
    # Purpose: Prevent reintroducing Regex.Match overloads whose start-at argument makes token scanning quadratic on PowerShell 7.7.
    It 'UnitT236_uses_only_single_argument_regex_Match_calls_in_the_install_journal_tokenizer' {
        $parseTokens = $null
        $parseErrors = $null
        $moduleAst = [Management.Automation.Language.Parser]::ParseFile($script:RuntimeContractModule,[ref]$parseTokens,[ref]$parseErrors)
        @($parseErrors).Count | Should Be 0
        $functionAst = $moduleAst.Find({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and
                $node.Name -ceq 'Assert-AiInstructionsInstallJournalUnambiguousJson'
        },$true)
        $functionAst | Should Not BeNullOrEmpty
        $startAtCalls = @($functionAst.Body.FindAll({
            param($node)
            $node -is [Management.Automation.Language.InvokeMemberExpressionAst] -and
                [string]$node.Member.Value -ceq 'Match' -and
                @($node.Arguments).Count -ge 2
        },$true))
        $startAtCalls.Count | Should Be 0
    }

    # Scenario: A valid USER reconciler journal contains more than 200 operations and at least 250 KiB of JSON.
    # Purpose: Keep full v1 conversion usable on runtimes where repeated Regex.Match(input,startat) rescans the entire input.
    It 'UnitT237_converts_a_large_user_reconciler_journal_within_the_regression_budget' {
        $json = New-TestLargeUserReconcilerJournalJson
        ([Text.UTF8Encoding]::new($false).GetByteCount($json)) | Should BeGreaterThan 255999
        $stopwatch = [Diagnostics.Stopwatch]::StartNew()
        $journal = ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json
        $stopwatch.Stop()
        @($journal.operations).Count | Should BeGreaterThan 200
        $stopwatch.Elapsed.TotalSeconds | Should BeLessThan 15
    }

    # Scenario: A legal USER reconciler journal is followed only by JSON whitespace.
    # Purpose: Preserve the tokenizer contract that permits whitespace after the root value.
    It 'UnitT238_accepts_install_journal_trailing_whitespace' {
        $json = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'catalog\examples\ai-instructions-user-reconciler-journal-v1.example.json')
        { ConvertFrom-AiInstructionsInstallJournalV1Json -Json ($json + " `t`r`n") | Out-Null } | Should Not Throw
    }

    # Scenario: A non-JSON character is inserted between two otherwise adjacent root-object tokens.
    # Purpose: Preserve contiguous token scanning and reject content that cannot belong to the journal JSON grammar.
    It 'UnitT239_rejects_an_invalid_character_between_install_journal_tokens' {
        $json = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'catalog\examples\ai-instructions-user-reconciler-journal-v1.example.json')
        $json = $json.Replace('"schemaVersion": 1,','"schemaVersion": 1,@')
        { ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json | Out-Null } | Should Throw
    }

    # Scenario: A valid journal string contains an escaped reverse solidus, an escaped quote, and a surrogate pair.
    # Purpose: Preserve valid JSON escape and supplementary-plane Unicode handling while linearizing token traversal.
    It 'UnitT240_accepts_escaped_content_and_a_paired_surrogate_in_an_install_journal_string' {
        $json = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $script:RepositoryRoot 'catalog\examples\ai-instructions-user-reconciler-journal-v1.example.json')
        $json = $json.Replace('"processStartIdentity": "2026-11-06T01:02:00.0000000Z"','"processStartIdentity": "fixture\\path\"quoted\"-\uD83D\uDE80"')
        $journal = ConvertFrom-AiInstructionsInstallJournalV1Json -Json $json
        $journal.owner.processStartIdentity | Should BeExactly ('fixture\path"quoted"-' + [char]::ConvertFromUtf32(0x1F680))
    }
}

Describe 'SYP-522 install journal path indexing' {
    # Scenario: The v1 validator indexes every previously accepted target by its normalized path prefixes.
    # Purpose: Keep ancestor and descendant collision detection linear in total path segments instead of comparing every operation pair.
    It 'UnitT241_indexes_journal_path_prefixes_without_a_pairwise_operation_loop' {
        $parseTokens = $null
        $parseErrors = $null
        $moduleAst = [Management.Automation.Language.Parser]::ParseFile($script:RuntimeContractModule,[ref]$parseTokens,[ref]$parseErrors)
        @($parseErrors).Count | Should Be 0
        $functionAst = $moduleAst.Find({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and
                $node.Name -ceq 'Assert-AiInstructionsInstallJournalV1'
        },$true)
        $functionAst | Should Not BeNullOrEmpty
        $functionText = [string]$functionAst.Extent.Text
        $functionText | Should Match 'pathInfoByKey'
        $functionText | Should Match 'descendantSequenceByAncestor'
        $functionText | Should Not Match 'foreach\s*\(\s*\$otherPath\s+in\s+\$validatedOperationPaths\s*\)'
    }
}
