Set-StrictMode -Version Latest

if (-not ('CodexAiInstructions.RepositoryRootIdentity' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace CodexAiInstructions
{
    public static class RepositoryRootIdentity
    {
        private const uint FileReadAttributes = 0x00000080;
        private const uint FileShareRead = 0x00000001;
        private const uint FileShareWrite = 0x00000002;
        private const uint OpenExisting = 3;
        private const uint FileFlagBackupSemantics = 0x02000000;
        private const uint FileFlagOpenReparsePoint = 0x00200000;
        private const uint FileAttributeDirectory = 0x00000010;
        private const uint FileAttributeReparsePoint = 0x00000400;

        [StructLayout(LayoutKind.Sequential)]
        private struct ByHandleFileInformation
        {
            internal uint FileAttributes;
            internal System.Runtime.InteropServices.ComTypes.FILETIME CreationTime;
            internal System.Runtime.InteropServices.ComTypes.FILETIME LastAccessTime;
            internal System.Runtime.InteropServices.ComTypes.FILETIME LastWriteTime;
            internal uint VolumeSerialNumber;
            internal uint FileSizeHigh;
            internal uint FileSizeLow;
            internal uint NumberOfLinks;
            internal uint FileIndexHigh;
            internal uint FileIndexLow;
        }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true, EntryPoint = "CreateFileW")]
        private static extern SafeFileHandle CreateFile(
            string fileName, uint desiredAccess, uint shareMode, IntPtr securityAttributes,
            uint creationDisposition, uint flagsAndAttributes, IntPtr templateFile);

        [DllImport("kernel32.dll", SetLastError = true, EntryPoint = "GetFileInformationByHandle")]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool GetInformation(SafeFileHandle handle, out ByHandleFileInformation information);

        // A missing USER directory is a supported Instructions-only state. All other
        // failures are surfaced so callers can fail closed instead of guessing.
        public static string TryGetDirectoryIdentity(string path)
        {
            using (SafeFileHandle handle = CreateFile(
                path, FileReadAttributes, FileShareRead | FileShareWrite, IntPtr.Zero,
                OpenExisting, FileFlagBackupSemantics | FileFlagOpenReparsePoint, IntPtr.Zero))
            {
                if (handle.IsInvalid)
                {
                    int error = Marshal.GetLastWin32Error();
                    if (error == 2 || error == 3) return null;
                    throw new Win32Exception(error, "Unable to establish a physical repository-root identity.");
                }

                ByHandleFileInformation information;
                if (!GetInformation(handle, out information))
                {
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "Unable to inspect a physical repository-root identity.");
                }
                if ((information.FileAttributes & FileAttributeReparsePoint) != 0)
                {
                    throw new InvalidOperationException("A repository or USER root is a reparse point; physical root alias safety cannot be established.");
                }
                if ((information.FileAttributes & FileAttributeDirectory) == 0)
                {
                    throw new InvalidOperationException("A repository or USER root is not a directory; physical root identity cannot be established.");
                }
                return information.VolumeSerialNumber.ToString("x8") + ":" +
                    information.FileIndexHigh.ToString("x8") + information.FileIndexLow.ToString("x8");
            }
        }
    }
}
'@
}

function Get-CanonicalRepositoryRoot {
    param([Parameter(Mandatory=$true)][string]$Path)
    $full = [IO.Path]::GetFullPath($Path)
    $root = [IO.Path]::GetPathRoot($full)
    if ([string]::IsNullOrWhiteSpace($root)) { throw 'Repository root canonical path is unavailable.' }
    if ($full.Length -gt $root.Length) { return $full.TrimEnd([char[]]@('\','/')) }
    return $root
}

$script:RepoSharedSkillsPlatformRuntimeModule = $null

function Resolve-RepoSharedSkillsPlatformRuntimeModule {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][AllowEmptyCollection()][object[]]$ImportedModules,
        [Parameter(Mandatory=$true)][string]$RuntimeRoot
    )

    $modules = @($ImportedModules)
    if ($modules.Count -ne 1 -or $modules[0] -isnot [Management.Automation.PSModuleInfo]) {
        throw 'AI instructions bootstrap platform runtime import did not return exactly one module.'
    }

    $module = $modules[0]
    $expectedRoot = [IO.Path]::GetFullPath($RuntimeRoot).TrimEnd([char[]]@('\','/'))
    $expectedPath = [IO.Path]::GetFullPath((Join-Path $expectedRoot 'platform-runtime.psm1')).TrimEnd([char[]]@('\','/'))
    $actualRoot = [IO.Path]::GetFullPath([string]$module.ModuleBase).TrimEnd([char[]]@('\','/'))
    $actualPath = [IO.Path]::GetFullPath([string]$module.Path).TrimEnd([char[]]@('\','/'))
    $comparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }

    if (-not [string]::Equals($actualRoot,$expectedRoot,$comparison)) {
        throw 'AI instructions bootstrap platform runtime module was not loaded from the verified runtime root.'
    }
    if (-not [string]::Equals($actualPath,$expectedPath,$comparison)) {
        throw 'AI instructions bootstrap platform runtime module path does not match the verified RootModule path.'
    }
    return $module
}

function Set-RepoSharedSkillsPlatformRuntime {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][object]$Module)

    if ($null -eq $Module -or $Module -isnot [Management.Automation.PSModuleInfo]) {
        throw 'Repository Skill migration platform runtime must be a non-null PSModuleInfo.'
    }
    foreach ($commandName in @('Open-PlatformDirectory','Resolve-PlatformPhysicalPath')) {
        if (-not $Module.ExportedCommands.ContainsKey($commandName)) {
            throw "Repository Skill migration platform runtime does not expose '$commandName'."
        }
    }
    $script:RepoSharedSkillsPlatformRuntimeModule = $Module
}

function Get-UnixPhysicalRootIdentity {
    param([Parameter(Mandatory=$true)][string]$CanonicalPath,[Parameter(Mandatory=$true)][string]$RootName)
    if ($null -eq $script:RepoSharedSkillsPlatformRuntimeModule) {
        throw 'Repository and USER physical root identity cannot be verified: the verified platform runtime was not provided; migration fails closed.'
    }
    $runtime = $script:RepoSharedSkillsPlatformRuntimeModule
    $item = $null
    try { $item = Get-Item -Force -LiteralPath $CanonicalPath -ErrorAction Stop }
    catch [Management.Automation.ItemNotFoundException] { return $null }
    catch [IO.DirectoryNotFoundException] { return $null }
    catch {
        throw "$RootName physical root identity cannot be obtained; migration fails closed. $($_.Exception.Message)"
    }
    if (-not $item.PSIsContainer) {
        throw "$RootName physical root is not a directory; migration fails closed."
    }

    $lease = $null
    try {
        # Root-only leases reject symlink components. Resolve every component first so
        # the lease observes the directory a root alias actually targets.
        $physicalPath = & $runtime.ExportedCommands['Resolve-PlatformPhysicalPath'] -Path $CanonicalPath
        $lease = & $runtime.ExportedCommands['Open-PlatformDirectory'] -Root $physicalPath -RootOnly
        return [pscustomobject]@{
            Device = [uint64]$lease.Observation.Device
            Inode = [uint64]$lease.Observation.Inode
        }
    }
    catch {
        throw "$RootName physical root identity cannot be obtained; migration fails closed. $($_.Exception.Message)"
    }
    finally { if ($null -ne $lease) { $lease.Dispose() } }
}

function Assert-RepoAndUserRootsDistinct {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][string]$Repository,[Parameter(Mandatory=$true)][string]$UserHome)

    $repositoryCanonical = Get-CanonicalRepositoryRoot $Repository
    $userCanonical = Get-CanonicalRepositoryRoot $UserHome
    $runningOnWindows = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT
    $pathComparison = if ($runningOnWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
    if ($repositoryCanonical.Equals($userCanonical,$pathComparison)) {
        throw 'Repository and USER roots must be physically distinct; canonical root alias detected.'
    }

    if (-not $runningOnWindows) {
        $repositoryIdentity = Get-UnixPhysicalRootIdentity -CanonicalPath $repositoryCanonical -RootName 'Repository'
        if ($null -eq $repositoryIdentity) { throw 'Repository physical root is missing; migration fails closed.' }
        $userIdentity = Get-UnixPhysicalRootIdentity -CanonicalPath $userCanonical -RootName 'USER'
        if ($null -eq $userIdentity) { return $true }
        if ([uint64]$repositoryIdentity.Device -eq [uint64]$userIdentity.Device -and
            [uint64]$repositoryIdentity.Inode -eq [uint64]$userIdentity.Inode) {
            throw 'Repository and USER roots resolve to the same physical directory; aliased roots are not eligible for Skill migration.'
        }
        return $true
    }
    $repositoryIdentity = [CodexAiInstructions.RepositoryRootIdentity]::TryGetDirectoryIdentity($repositoryCanonical)
    if ($null -eq $repositoryIdentity) { throw 'Repository physical root is missing; migration fails closed.' }
    $userIdentity = [CodexAiInstructions.RepositoryRootIdentity]::TryGetDirectoryIdentity($userCanonical)
    if ($null -eq $userIdentity) { return $true }
    if ($repositoryIdentity -ceq $userIdentity) {
        throw 'Repository and USER roots resolve to the same physical directory; aliased roots are not eligible for Skill migration.'
    }
    return $true
}

function Get-RepoSkillSafePath {
    param([string]$Root, [string]$Relative)
    if ($Relative -cnotmatch '^\.agents/(?:skills/[a-z0-9][a-z0-9-]*/.+|catalog-skills\.manifest\.json)$' -or
        $Relative.Contains('\') -or @($Relative.Split('/') | Where-Object { $_ -in @('','.', '..') -or $_.Contains(':') }).Count) {
        throw 'Unsafe Skill inventory path.'
    }
    $rootPath = [IO.Path]::GetFullPath($Root).TrimEnd([char[]]@('\','/'))
    $full = [IO.Path]::GetFullPath((Join-Path $rootPath $Relative))
    if (-not $full.StartsWith($rootPath + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) { throw 'Skill path escapes its root.' }
    $current = $full
    while ($current.Length -ge $rootPath.Length) {
        if (Test-Path -LiteralPath $current) {
            $item = Get-Item -Force -LiteralPath $current
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Skill inventory crosses a reparse point.' }
        }
        if ($current -ceq $rootPath) { break }
        $current = Split-Path -Parent $current
    }
    return $full
}

function Get-RepoSkillTreeFiles {
    param([string]$Root, [string]$SkillId, [switch]$AllowMissingRoot)
    $prefix = ".agents/skills/$SkillId/"
    $skillRoot = Get-RepoSkillSafePath $Root ($prefix + 'SKILL.md')
    $skillRoot = Split-Path -Parent $skillRoot
    if (-not (Test-Path -LiteralPath $skillRoot -PathType Container -ErrorAction Stop)) {
        if ($AllowMissingRoot -and -not (Test-Path -LiteralPath $skillRoot -ErrorAction Stop)) { return }
        throw 'Skill root is missing or is not a directory.'
    }
    $pending = New-Object 'System.Collections.Generic.Stack[string]'
    $pending.Push($skillRoot)
    $paths = New-Object 'System.Collections.Generic.List[string]'
    $rootPath = [IO.Path]::GetFullPath($Root).TrimEnd([char[]]@('\','/'))
    while ($pending.Count) {
        foreach ($item in @(Get-ChildItem -Force -LiteralPath $pending.Pop() -ErrorAction Stop)) {
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Skill tree contains a reparse point.' }
            if ($item.PSIsContainer) { $pending.Push($item.FullName) }
            else { $paths.Add($item.FullName.Substring($rootPath.Length).TrimStart([char[]]@('\','/')).Replace('\','/')) }
        }
    }
    return @($paths | Sort-Object)
}

function Invoke-RepoSkillGit {
    param([string]$Repository, [string]$GitExecutable, [string[]]$Arguments)
    $previousConsoleOutputEncoding = [Console]::OutputEncoding
    try {
        [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
        $output = & $GitExecutable -C $Repository @Arguments 2>&1
    }
    finally { [Console]::OutputEncoding = $previousConsoleOutputEncoding }
    if ($LASTEXITCODE -ne 0) { throw "Skill migration Git observation failed: $($Arguments[0])" }
    return @($output | ForEach-Object { [string]$_ })
}

function Get-RepoSkillMigrationGitState {
    param([string]$Repository, [string]$GitExecutable)
    $head = (Invoke-RepoSkillGit $Repository $GitExecutable @('rev-parse','HEAD')) -join ''
    $index = (Invoke-RepoSkillGit $Repository $GitExecutable @('rev-parse','--git-path','index')) -join ''
    if (-not [IO.Path]::IsPathRooted($index)) { $index = Join-Path $Repository $index }
    if ((Get-Item -Force -LiteralPath $index).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Git index is a reparse point.' }
    $indexHash = (Get-FileHash -LiteralPath $index -Algorithm SHA256).Hash.ToLowerInvariant()
    $tracked = @()
    foreach ($gitArguments in @(@('ls-files','-z'), @('ls-tree','-rz','--name-only','HEAD'))) {
        $tracked += @(((Invoke-RepoSkillGit $Repository $GitExecutable $gitArguments) -join "`n").Split([char]0) | Where-Object { $_ })
    }
    return [pscustomobject]@{head=$head; indexSha256=$indexHash; tracked=$tracked}
}

function Get-UserSharedSkillObservation {
    param([string]$UserHome, [string]$CatalogId)
    $path = Get-RepoSkillSafePath $UserHome '.agents/catalog-skills.manifest.json'
    $hash = (Get-FileHash -LiteralPath $path -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()
    $manifest = Get-Content -Raw -Encoding UTF8 -LiteralPath $path -ErrorAction Stop | ConvertFrom-Json
    Assert-UserSkillsManagedManifest -Manifest $manifest
    if ([string]$manifest.catalogId -cne $CatalogId) { throw 'USER Catalog identity differs.' }
    if (Test-Path -LiteralPath (Join-Path $UserHome '.agents/update-agent-environment.recovery.json')) { throw 'USER transaction requires recovery.' }
    $transactionRoot = Join-Path $UserHome '.ai-instructions-txn'
    if (Test-Path -LiteralPath $transactionRoot) {
        $transactionRootItem = Get-Item -Force -LiteralPath $transactionRoot
        if (-not $transactionRootItem.PSIsContainer -or ($transactionRootItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw 'USER transaction root is unsafe or requires recovery.'
        }
        if (@(Get-ChildItem -Force -LiteralPath $transactionRoot -ErrorAction Stop).Count -gt 0) { throw 'USER transaction requires recovery.' }
    }
    return [pscustomobject]@{manifest=$manifest; sha256=$hash}
}

function Get-UserSharedSkillEvidence {
    param([string]$UserHome, [object]$Observation, [object]$Source)
    $id = [string]$Source.id
    if ($null -eq $Source.PSObject.Properties['files'] -or @($Source.files).Count -eq 0) { throw 'Trusted immutable source inventory unavailable.' }
    $manifestVersion = [int64]$Observation.manifest.schemaVersion
    $userEntries = @($Observation.manifest.files | Where-Object {
        [string]$_.skillId -ceq $id -and
        ($manifestVersion -ne 3 -or [string]$_.projectionId -ceq 'user-agents')
    })
    $sourcePaths = @($Source.files | ForEach-Object { [string]$_.targetPath } | Sort-Object)
    if ($sourcePaths -cnotcontains ".agents/skills/$id/SKILL.md" -or
        ($sourcePaths -join "`n") -cne ((@($userEntries | ForEach-Object targetPath | Sort-Object)) -join "`n") -or
        ((Get-RepoSkillTreeFiles $UserHome $id) -join "`n") -cne ($sourcePaths -join "`n")) { throw 'USER immutable source inventory is incomplete or contains extra files.' }
    $evidence = @()
    foreach ($entry in $userEntries) {
        if ([string]$entry.sourceId -cne [string]$Source.sourceId -or [string]$entry.sourceRepository -cne [string]$Source.sourceRepository -or
            [string]$entry.sourceCommit -cne [string]$Source.sourceCommit -or [string]$entry.sourceVersion -cne [string]$Source.sourceVersion) { throw 'USER immutable source identity/version differs; repair or update USER explicitly.' }
        $sourceFile = @($Source.files | Where-Object { $_.targetPath -ceq $entry.targetPath })
        $full = Get-RepoSkillSafePath $UserHome $entry.targetPath
        $hash = (Get-FileHash -LiteralPath $full -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()
        if ($sourceFile.Count -ne 1 -or $hash -cne [string]$entry.sha256 -or $hash -cne [string]$sourceFile[0].sha256) { throw 'USER integrity verification failed.' }
        $evidence += [pscustomobject]@{root=$UserHome; path=$entry.targetPath; sha256=$hash}
    }
    return $evidence
}

function Get-UserSharedSkillsReadiness {
    param([string]$UserHome, [string]$CatalogId, [AllowEmptyCollection()][object[]]$TrustedSkills)
    foreach ($source in $TrustedSkills) {
        $reason = $null
        try {
            $observation = Get-UserSharedSkillObservation $UserHome $CatalogId
            Get-UserSharedSkillEvidence $UserHome $observation $source | Out-Null
        }
        catch { $reason = $_.Exception.Message }
        [pscustomobject]@{id=$source.id; ready=($null -eq $reason); reason=$reason}
    }
}

# Historical production Lock rows from the REPO fan-out era. When a release included
# generated licenses, its published digest covers the payload and the exact license files.
# This module is shipped in the verified runtime bundle and is independent of install selection.
$script:RepoSkillRetirements = ConvertFrom-Csv @'
id,replacementId,sourceId,sourceRepository,sourceRef,sourceCommit,sourcePath,contentSha256,publishedInventorySha256
write-copilot-implementation-prompt,write-implementation-prompt,code-collaboration,https://github.com/SyuanTsai/Skill-Code-Collaboration.git,main,2d864e4b0ee0f9e2a0cc00dab29cf2f1cfdae45d,.agents/skills/write-copilot-implementation-prompt,854e39796c46b2ed3adb3ed27ed7fa627e1b506d65c9fa144c0838863dbe326d,
write-copilot-implementation-prompt,write-implementation-prompt,code-collaboration,https://github.com/SyuanTsai/Skill-Code-Collaboration.git,main,0b18e7f02d90e03c3b7b7b3268a5c18a206a761d,skills/write-copilot-implementation-prompt,ba7b5430038b4f385ac21cf527bc7f82faa54f1eeed7c3650814a9e98ed74dee,d929cbfc9c28fc16764e395bda2365fa3730d71f141405c1c2f78e8c54e2c4a4
manage-notion-ai-memory,manage-ai-memory,general,https://github.com/SyuanTsai/Skill-General.git,main,01ac760cff3e0722849e0705c7af44cfe19835ba,.agents/skills/manage-notion-ai-memory,310898f0ca5b8f1d4d79ce87f9a8e58a1454d2fb13ccd2a793317f1aab1e4426,
manage-notion-ai-memory,manage-ai-memory,general,https://github.com/SyuanTsai/Skill-General.git,main,5f7c356171ff4cfec307b68b975511fc50ddb007,skills/manage-notion-ai-memory,bf6aacc278346c4db8148428643e3973649d2a34e59130aa9b4a5fe85e7f04d6,9845ba8742062302e4de9b13553966be8b99dee1ff49029fe3d221c3eedab9d1
manage-notion-ai-memory,manage-ai-memory,general,https://github.com/SyuanTsai/Skill-General.git,main,037a5da6b1e342157597b0fb95b8812a34f03b88,skills/manage-notion-ai-memory,bf6aacc278346c4db8148428643e3973649d2a34e59130aa9b4a5fe85e7f04d6,e8b9210ef5e72f9b6ecefe8e7b5df27d60d5c1bda266bafd741e9835603a4a9d
manage-notion-ai-memory,manage-ai-memory,general,https://github.com/SyuanTsai/Skill-General.git,main,7f8a3c3c8d535b2a0f8892103482bf2e942217c1,skills/manage-notion-ai-memory,aacb1056d1270a1835c4ff82de13721b5d3b17583303a4899c6b12ad8e0e38bd,f8310ef935b9fab7e7522ecc256f0841b4d6fc787c15c1917b02d423dd5a814c
search-with-felo,,general,https://github.com/SyuanTsai/Skill-General.git,main,71a053d81eec6377f04ba0473735003e97094af0,.agents/skills/search-with-felo,20d29c12d69bcbe01c6db3714fd0b6cfa74866941ca5fdfef93cb68aa7dbb6f3,
search-with-felo,,general,https://github.com/SyuanTsai/Skill-General.git,main,7e4e7c076e85966a66a1d0cdcc5fa569182b0bcf,.agents/skills/search-with-felo,20d29c12d69bcbe01c6db3714fd0b6cfa74866941ca5fdfef93cb68aa7dbb6f3,
'@

function Get-VerifiedRepoSkillRetirement {
    param([string]$Id, [object[]]$Entries, [int]$SchemaVersion)

    $records = @($script:RepoSkillRetirements | Where-Object id -CEQ $Id)
    if ($records.Count -eq 0) { return }
    $matching = @($records | Where-Object sourceCommit -CEQ ([string]$Entries[0].sourceCommit))
    if ($matching.Count -ne 1) { throw 'Retired REPO Skill has no unique historical source record.' }

    $record = $matching[0]
    $targetPrefix = ".agents/skills/$Id/"
    $manifestSourcePrefix = if ($SchemaVersion -eq 3) { "skills/$Id/" } else { $targetPrefix }
    $inventory = [System.Collections.Generic.SortedDictionary[string,string]]::new([StringComparer]::Ordinal)
    $expectedVersion = "$($record.sourceRef)@$($record.sourceCommit.Substring(0,8))"
    foreach ($entry in $Entries) {
        $relative = ([string]$entry.targetPath).Substring($targetPrefix.Length)
        if ([string]$entry.artifactType -cne 'skill' -or [string]$entry.artifactId -cne $Id -or
            [string]$entry.sourceId -cne $record.sourceId -or [string]$entry.sourceRepository -cne $record.sourceRepository -or
            [string]$entry.sourceRef -cne $record.sourceRef -or [string]$entry.sourceCommit -cne $record.sourceCommit -or
            [string]$entry.sourceVersion -cne $expectedVersion -or [string]$entry.sourcePath -cne ($manifestSourcePrefix + $relative) -or
            [string]$entry.sha256 -cnotmatch '^[0-9a-f]{64}$') {
            throw 'Retired REPO Skill manifest provenance does not match the historical source.'
        }
        $inventory.Add("$($record.sourcePath)/$relative", [string]$entry.sha256)
    }

    $inventoryText = ($inventory.GetEnumerator() | ForEach-Object { "$($_.Key)`t$($_.Value)`n" }) -join ''
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $digest = ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($inventoryText)))).Replace('-','').ToLowerInvariant() }
    finally { $sha.Dispose() }
    $publishedDigest = if ($record.publishedInventorySha256) { $record.publishedInventorySha256 } else { $record.contentSha256 }
    if ($digest -cne $publishedDigest) { throw 'Retired REPO Skill inventory does not match the historical Lock.' }
    return $record
}

function Get-RepoSharedSkillsMigrationPlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][string]$Repository,
        [Parameter(Mandatory=$true)][object]$Manifest,
        [Parameter(Mandatory=$true)][AllowEmptyCollection()][object[]]$TrustedSkills,
        [Parameter(Mandatory=$true)][string]$UserHome,
        [string]$GitExecutable='git'
    )
    if ($Manifest.schemaVersion -eq 4) {
        throw 'REPO managed manifest schema version 4 requires a projection-aware bootstrap.'
    }
    Assert-RepoAndUserRootsDistinct -Repository $Repository -UserHome $UserHome | Out-Null
    $results = New-Object 'System.Collections.Generic.List[object]'
    $user = $null
    $userError = 'USER installation unavailable; repair USER Skills before migration.'
    $userManifestHash = $null
    try {
        $userObservation = Get-UserSharedSkillObservation $UserHome $Manifest.catalogId
        $user = $userObservation.manifest
        $userManifestHash = $userObservation.sha256
    }
    catch { $user = $null; $userError = "USER installation unavailable; repair USER Skills: $($_.Exception.Message)" }
    $gitState = Get-RepoSkillMigrationGitState $Repository $GitExecutable
    $ids = @($Manifest.files | Where-Object { [string]$_.targetPath -like '.agents/skills/*' } | ForEach-Object { ([string]$_.targetPath).Split('/')[2] } | Sort-Object -Unique)
    foreach ($id in $ids) {
        $prefix = ".agents/skills/$id/"
        $entries = @($Manifest.files | Where-Object { ([string]$_.targetPath).StartsWith($prefix,[StringComparison]::Ordinal) })
        $observations = @()
        $reason = $null
        $userSkillId = $id
        $relinquish = $false
        try {
            if ($Manifest.schemaVersion -notin @(2,3)) { throw 'Historical manifest has no per-file source ownership.' }
            $retirement = Get-VerifiedRepoSkillRetirement -Id $id -Entries $entries -SchemaVersion $Manifest.schemaVersion
            if ($null -ne $retirement) {
                $userSkillId = [string]$retirement.replacementId
            }
            else {
                if ($null -eq $user) { throw $userError }
                $trusted = @($TrustedSkills | Where-Object { [string]$_.id -ceq $id })
                if ($trusted.Count -ne 1 -or $null -eq $trusted[0].PSObject.Properties['files'] -or @($trusted[0].files).Count -eq 0) { throw 'Trusted immutable source inventory unavailable.' }
                $source = $trusted[0]
                $observations += @(Get-UserSharedSkillEvidence $UserHome $userObservation $source)
                foreach ($entry in $entries) {
                    if ([string]$entry.artifactType -cne 'skill' -or [string]$entry.artifactId -cne $id -or
                        [string]$entry.sourceId -cne [string]$source.sourceId -or [string]$entry.sourceRepository -cne [string]$source.sourceRepository) { throw 'REPO shared source ownership is unknown.' }
                }
            }
            if (@($entries | Where-Object { $_.targetPath -ceq ($prefix + 'SKILL.md') }).Count -ne 1 -or
                @($entries | ForEach-Object sourceCommit | Sort-Object -Unique).Count -ne 1 -or
                @($entries | ForEach-Object sourceVersion | Sort-Object -Unique).Count -ne 1) { throw 'REPO Skill ownership is incomplete or mixed.' }
            if (@($gitState.tracked | Where-Object { $_.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase) }).Count) { throw 'Tracked or staged project Skill is protected.' }
            $repoPaths = @(Get-RepoSkillTreeFiles $Repository $id -AllowMissingRoot:($null -ne $retirement))
            $manifestPaths = @($entries | ForEach-Object targetPath | Sort-Object)
            if (($repoPaths -join "`n") -cne ($manifestPaths -join "`n")) {
                if ($null -ne $retirement -and @($repoPaths | Where-Object { $manifestPaths -cnotcontains $_ }).Count -eq 0) {
                    $relinquish = $true
                    throw 'Customized REPO Skill is protected (missing files).'
                }
                throw 'REPO Skill has extra or missing files.'
            }
            foreach ($entry in $entries) {
                $full = Get-RepoSkillSafePath $Repository $entry.targetPath
                $hash = (Get-FileHash -LiteralPath $full -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()
                if ($hash -cne [string]$entry.sha256) {
                    $relinquish = $null -ne $retirement
                    throw 'Customized REPO Skill is protected.'
                }
                & $GitExecutable -C $Repository check-ignore --quiet -- $entry.targetPath
                if ($LASTEXITCODE -ne 0) { throw 'REPO Skill is not ignored and untracked.' }
                $observations += [pscustomobject]@{root=$Repository; path=$entry.targetPath; sha256=$hash}
            }

            if ($null -ne $retirement) {
                if ($null -eq $user) { throw $userError }
                if ($userSkillId) {
                    $replacement = @($TrustedSkills | Where-Object { [string]$_.id -ceq $userSkillId })
                    if ($replacement.Count -ne 1) { throw "Trusted USER replacement inventory unavailable: $userSkillId." }
                    $observations += @(Get-UserSharedSkillEvidence $UserHome $userObservation $replacement[0])
                }
                elseif (@($user.files | Where-Object { [string]$_.skillId -ceq $id }).Count -gt 0) {
                    throw 'Retired Skill is still managed in USER; update USER before migration.'
                }
            }
        }
        catch { $reason = $_.Exception.Message }
        $results.Add([pscustomobject]@{id=$id; removable=($null -eq $reason); relinquish=$relinquish; reason=$reason; entries=$entries
            observations=$observations; userHome=$UserHome; userSkillId=$userSkillId; userManifestSha256=$userManifestHash; gitState=$gitState})
    }
    return @($results.ToArray())
}

function Assert-RepoSharedSkillsMigrationEvidence {
    param([string]$Repository, [object]$Skill, [string[]]$RemovedPaths=@(), [string]$GitExecutable='git')
    Assert-RepoAndUserRootsDistinct -Repository $Repository -UserHome ([string]$Skill.userHome) | Out-Null
    $current = Get-RepoSkillMigrationGitState $Repository $GitExecutable
    if ($current.head -cne $Skill.gitState.head -or $current.indexSha256 -cne $Skill.gitState.indexSha256) { throw 'Skill migration Git state changed concurrently.' }
    $userPath = Get-RepoSkillSafePath $Skill.userHome '.agents/catalog-skills.manifest.json'
    $transactionRoot = Join-Path $Skill.userHome '.ai-instructions-txn'
    $hasTransactionResidue = $false
    if (Test-Path -LiteralPath $transactionRoot) {
        $transactionRootItem = Get-Item -Force -LiteralPath $transactionRoot
        $hasTransactionResidue = -not $transactionRootItem.PSIsContainer -or
            ($transactionRootItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0 -or
            @(Get-ChildItem -Force -LiteralPath $transactionRoot -ErrorAction Stop).Count -gt 0
    }
    if ((Get-FileHash -LiteralPath $userPath -Algorithm SHA256).Hash.ToLowerInvariant() -cne $Skill.userManifestSha256 -or
        (Test-Path -LiteralPath (Join-Path $Skill.userHome '.agents/update-agent-environment.recovery.json')) -or $hasTransactionResidue) { throw 'USER state changed concurrently before Skill migration.' }
    foreach ($observation in $Skill.observations) {
        if ($observation.root -ceq $Repository -and $RemovedPaths -ccontains [string]$observation.path) { continue }
        $full = Get-RepoSkillSafePath $observation.root $observation.path
        if ((Get-FileHash -LiteralPath $full -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant() -cne $observation.sha256) { throw 'Skill migration file changed concurrently.' }
        if ($observation.root -ceq $Repository) {
            & $GitExecutable -C $Repository check-ignore --quiet -- $observation.path
            if ($LASTEXITCODE -ne 0) { throw 'Skill migration ignore state changed concurrently.' }
        }
    }
    $expectedRepoPaths = @($Skill.observations | Where-Object { $_.root -ceq $Repository -and $RemovedPaths -cnotcontains [string]$_.path } | ForEach-Object path | Sort-Object)
    if (((Get-RepoSkillTreeFiles $Repository $Skill.id) -join "`n") -cne ($expectedRepoPaths -join "`n")) { throw 'REPO Skill migration inventory changed concurrently.' }
    if ($Skill.userSkillId) {
        $expectedUserPaths = @($Skill.observations | Where-Object root -CEQ $Skill.userHome | ForEach-Object path | Sort-Object)
        if (((Get-RepoSkillTreeFiles $Skill.userHome $Skill.userSkillId) -join "`n") -cne ($expectedUserPaths -join "`n")) { throw 'USER Skill migration inventory changed concurrently.' }
    }
}

Export-ModuleMember -Function Get-RepoSharedSkillsMigrationPlan, Assert-RepoSharedSkillsMigrationEvidence, Get-RepoSkillMigrationGitState, Get-UserSharedSkillsReadiness, Assert-RepoAndUserRootsDistinct, Resolve-RepoSharedSkillsPlatformRuntimeModule, Set-RepoSharedSkillsPlatformRuntime
