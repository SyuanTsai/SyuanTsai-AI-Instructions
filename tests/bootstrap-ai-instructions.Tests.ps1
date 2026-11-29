$script:BootstrapScript = Join-Path $PSScriptRoot '..\scripts\bootstrap-ai-instructions.ps1'
$script:ManifestPath = '.codex\ai-instructions.manifest.json'
$script:TestRepositoryUrl = 'git@example.com:team/bootstrap-test.git'
$script:IsWindowsHost = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT
$script:TestPowerShellExecutable = Join-Path $PSHOME $(if ($PSVersionTable.PSEdition -eq 'Desktop') { 'powershell.exe' } else { if ($script:IsWindowsHost) { 'pwsh.exe' } else { 'pwsh' } })

function Invoke-TestGit {
    param(
        [Parameter(Mandatory = $true)]
        [string] $Repository,

        [Parameter(Mandatory = $true)]
        [string[]] $Arguments
    )

    $output = & git -C $Repository @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "git $($Arguments -join ' ') failed: $($output -join [Environment]::NewLine)"
    }

    return $output
}

function New-TestSource {
    param([Parameter(Mandatory = $true)][string] $Path)

    New-Item -ItemType Directory -Force -Path (Join-Path $Path '.codex\AI-Rules') | Out-Null
    New-Item -ItemType Directory -Force -Path (Join-Path $Path '.github\AI-Rules') | Out-Null
    New-Item -ItemType Directory -Force -Path (Join-Path $Path '.agents\skills') | Out-Null

    Set-TestText -Path (Join-Path $Path '.codex\AGENTS.en.md') -Value '# Codex English Base'
    Set-TestText -Path (Join-Path $Path '.codex\AI-Rules\Testing.en.md') -Value '# Codex English Testing'
    Set-TestText -Path (Join-Path $Path '.github\copilot-instructions.en.md') -Value '# Copilot English Base'
    Set-TestText -Path (Join-Path $Path '.github\AI-Rules\Testing.en.md') -Value '# Copilot English Testing'
    Set-TestText -Path (Join-Path $Path '.agents\skills\.gitkeep') -Value '# Keep the shared skills directory'
}

function Set-TestText {
    param(
        [Parameter(Mandatory = $true)]
        [string] $Path,

        [Parameter(Mandatory = $true)]
        [string] $Value
    )

    $utf8WithoutBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, "$Value`n", $utf8WithoutBom)
}

function New-TestGitWrapper {
    param(
        [Parameter(Mandatory = $true)][string] $Root,
        [Parameter(Mandatory = $true)][string] $ScriptBody
    )

    $scriptPath = Join-Path $Root 'git-wrapper.ps1'
    Set-TestText -Path $scriptPath -Value @"
`$GitArguments = @(`$args)
`$ErrorActionPreference = 'Stop'
$ScriptBody
"@
    if ($script:IsWindowsHost) {
        $wrapperPath = Join-Path $Root 'git-wrapper.cmd'
        Set-TestText -Path $wrapperPath -Value @"
@echo off
"$script:TestPowerShellExecutable" -NoProfile -ExecutionPolicy Bypass -File "$scriptPath" %*
exit /b %errorlevel%
"@
        return $wrapperPath
    }

    $wrapperPath = Join-Path $Root 'git-wrapper'
    Set-TestText -Path $wrapperPath -Value @"
#!/bin/sh
exec "$script:TestPowerShellExecutable" -NoProfile -ExecutionPolicy Bypass -File "$scriptPath" "`$@"
"@
    & chmod -- u+x $wrapperPath
    if ($LASTEXITCODE -ne 0) { throw "chmod failed for test Git wrapper: $wrapperPath" }
    return $wrapperPath
}

function ConvertTo-TestDiagnosticText {
    param([Parameter(Mandatory = $true)][object[]] $Output)

    $text = @($Output | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
    $text = [regex]::Replace($text, '\x1B\[[0-?]*[ -/]*[@-~]', '')
    $text = [regex]::Replace($text, '(?m)\r?\n[ \t]*\|[ \t]*', ' ')
    return [regex]::Replace($text, '\s+', ' ').Trim()
}

function Compress-TestSource {
    param(
        [Parameter(Mandatory = $true)]
        [string] $SourceRoot,

        [Parameter(Mandatory = $true)]
        [string] $ArchivePath
    )

    Remove-Item -LiteralPath $ArchivePath -Force -ErrorAction SilentlyContinue
    Add-Type -AssemblyName System.IO.Compression
    $resolvedSource = [System.IO.Path]::GetFullPath($SourceRoot).TrimEnd([char[]]@('\','/'))
    $stream = [System.IO.File]::Open([System.IO.Path]::GetFullPath($ArchivePath), [System.IO.FileMode]::CreateNew)
    try {
        $archive = New-Object System.IO.Compression.ZipArchive($stream, [System.IO.Compression.ZipArchiveMode]::Create, $false)
        try {
            $rootName = Split-Path -Leaf $resolvedSource
            foreach ($file in @(Get-ChildItem -LiteralPath $resolvedSource -Recurse -Force -File | Sort-Object FullName)) {
                $relativePath = $file.FullName.Substring($resolvedSource.Length).TrimStart([char[]]@('\','/')).Replace('\','/')
                $entry = $archive.CreateEntry("$rootName/$relativePath", [System.IO.Compression.CompressionLevel]::Optimal)
                $sourceStream = [System.IO.File]::OpenRead($file.FullName)
                $output = $entry.Open()
                try { $sourceStream.CopyTo($output) } finally { $output.Dispose(); $sourceStream.Dispose() }
            }
        }
        finally { $archive.Dispose() }
    }
    finally { $stream.Dispose() }
}

function New-TestProvenance {
    param(
        [Parameter(Mandatory = $true)][string] $ArchivePath,
        [Parameter(Mandatory = $true)][string] $Path,
        [string] $InstructionCommit = ('c' * 40)
    )

    Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
    $archive = [System.IO.Compression.ZipFile]::OpenRead($ArchivePath)
    try {
        $skillIds = @(
            $archive.Entries |
                ForEach-Object {
                    if ($_.FullName -cmatch '^[^/]+/\.agents/skills/([^/]+)/SKILL\.md$') { $Matches[1] }
                } |
                Sort-Object -Unique
        )
    }
    finally { $archive.Dispose() }

    $skillSources = @(
        foreach ($skillId in $skillIds) {
            [ordered]@{
                id = $skillId
                sourceId = 'test-skills'
                sourceRepository = 'https://example.com/test-skills.git'
                sourceRef = 'main'
                sourceCommit = ('b' * 40)
                sourceVersion = 'test@bbbbbbbb'
            }
        }
    )
    $provenance = [ordered]@{
        schemaVersion = 1
        catalogId = 'test-catalog'
        lockSha256 = ('a' * 64)
        instruction = [ordered]@{
            sourceId = 'ai-instructions'
            sourceRepository = 'https://example.com/ai-instructions.git'
            sourceRef = $InstructionCommit
            sourceCommit = $InstructionCommit
            sourceVersion = "test@$($InstructionCommit.Substring(0,8))"
        }
        skills = $skillSources
    }
    $json = ($provenance | ConvertTo-Json -Depth 10).Replace("`r`n", "`n") + "`n"
    [System.IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding($false)))
}

function New-TestConfiguration {
    param(
        [Parameter(Mandatory = $true)]
        [string] $Path,

        [string[]] $ExcludedRepositoryUrls = @(),

        [string[]] $ExcludedRepositoryPaths = @()
    )

    $configuration = [ordered]@{
        schemaVersion = 3
        excludedRepositoryUrls = @($ExcludedRepositoryUrls)
        excludedRepositoryPaths = @($ExcludedRepositoryPaths)
    }
    $configurationJson = ($configuration | ConvertTo-Json -Depth 3).Replace("`r`n", "`n") + "`n"
    $utf8WithoutBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $configurationJson, $utf8WithoutBom)
}

function New-TestRepository {
    param(
        [Parameter(Mandatory = $true)]
        [string] $Path,

        [string] $OriginUrl = $script:TestRepositoryUrl
    )

    New-Item -ItemType Directory -Force -Path $Path | Out-Null
    Invoke-TestGit -Repository $Path -Arguments @('init', '--quiet') | Out-Null
    Invoke-TestGit -Repository $Path -Arguments @('config', 'user.name', 'Bootstrap Test') | Out-Null
    Invoke-TestGit -Repository $Path -Arguments @('config', 'user.email', 'bootstrap@example.test') | Out-Null
    Invoke-TestGit -Repository $Path -Arguments @('config', 'core.autocrlf', 'true') | Out-Null
    Invoke-TestGit -Repository $Path -Arguments @('remote', 'add', 'origin', $OriginUrl) | Out-Null
    Set-Content -LiteralPath (Join-Path $Path 'README.md') -Value '# Test Repository'
    Invoke-TestGit -Repository $Path -Arguments @('add', '--', 'README.md') | Out-Null
    Invoke-TestGit -Repository $Path -Arguments @('commit', '--quiet', '-m', 'initial commit') | Out-Null
}

function Invoke-BootstrapScript {
    param(
        [Parameter(Mandatory = $true)]
        [string] $SourceArchivePath,

        [Parameter(Mandatory = $true)]
        [string] $TargetRoot,

        [string] $ConfigurationPath = $script:TestConfigurationPath,

        [string] $WorkingDirectory,

        [string] $UserHome,

        [switch] $UseCurrentRepositoryRoot,

        [string] $InstructionCommit = ('c' * 40)
    )

    New-TestProvenance -ArchivePath $SourceArchivePath -Path $script:TestProvenancePath -InstructionCommit $InstructionCommit
    if ([string]::IsNullOrWhiteSpace($UserHome)) {
        $UserHome = Join-Path (Split-Path -Parent $TargetRoot) 'bootstrap-user'
    }
    $arguments = @(
        '-NoProfile',
        '-ExecutionPolicy', 'Bypass',
        '-File', $script:BootstrapScript,
        '-SourceArchivePath', $SourceArchivePath,
        '-ConfigurationPath', $ConfigurationPath,
        '-ProvenancePath', $script:TestProvenancePath,
        '-UserHome', $UserHome
    )

    if (-not $UseCurrentRepositoryRoot) {
        $arguments += @('-TargetRoot', $TargetRoot)
    }

    if (-not [string]::IsNullOrWhiteSpace($WorkingDirectory)) {
        Push-Location -LiteralPath $WorkingDirectory
    }
    try {
        $output = & $script:TestPowerShellExecutable @arguments 2>&1
    }
    finally {
        if (-not [string]::IsNullOrWhiteSpace($WorkingDirectory)) {
            Pop-Location
        }
    }

    if ($LASTEXITCODE -ne 0) {
        throw "Bootstrap script failed: $($output -join [Environment]::NewLine)"
    }

    return $output
}

function Install-TestHistoricalRepoSkills {
    param([string]$SourceRoot, [string]$TargetRoot)
    $manifestPath = Join-Path $TargetRoot $script:ManifestPath
    $manifest = Get-Content -Raw -LiteralPath $manifestPath | ConvertFrom-Json
    $files = @(Get-ChildItem -LiteralPath (Join-Path $SourceRoot '.agents/skills') -File -Recurse -Force | Where-Object Name -ne '.gitkeep')
    foreach ($file in $files) {
        $relative = $file.FullName.Substring($SourceRoot.Length).TrimStart([char[]]@('\','/')).Replace('\','/')
        $full = Join-Path $TargetRoot $relative
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $full) | Out-Null
        [IO.File]::Copy($file.FullName,$full,$true)
        $manifest.files = @($manifest.files) + [pscustomobject][ordered]@{
            artifactType='skill'; artifactId=$relative.Split('/')[2]; sourceId='test-skills'
            sourceRepository='https://example.com/test-skills.git'; sourceRef='main'; sourceCommit=('b'*40)
            sourceVersion='test@bbbbbbbb'; sourcePath=$relative; targetPath=$relative
            sha256=(Get-FileHash -LiteralPath $full -Algorithm SHA256).Hash.ToLowerInvariant()
        }
    }
    [IO.File]::WriteAllText($manifestPath,($manifest|ConvertTo-Json -Depth 10).Replace("`r`n","`n") + "`n")
    [IO.File]::AppendAllText((Join-Path $TargetRoot '.git/info/exclude'),"`n/.agents/skills/`n")
}

Describe 'bootstrap-ai-instructions platform runtime startup' {
    BeforeEach {
        $archiveRoot = Join-Path $TestDrive 'archive'
        $sourceRoot = Join-Path $archiveRoot 'example-ai-instructions-main'
        $sourceArchive = Join-Path $TestDrive 'source.zip'
        $targetRoot = Join-Path $TestDrive 'target'
        $configurationPath = Join-Path $TestDrive 'sync-config.json'
        $provenancePath = Join-Path $TestDrive 'provenance.json'
        New-TestSource -Path $sourceRoot
        Compress-TestSource -SourceRoot $sourceRoot -ArchivePath $sourceArchive
        New-TestRepository -Path $targetRoot
        New-TestConfiguration -Path $configurationPath
        $script:TestConfigurationPath = $configurationPath
        $script:TestProvenancePath = $provenancePath
    }

    # Scenario: A clean repository runs the production bootstrap with its manifest-imported platform runtime.
    # Purpose: Prove startup accepts the verified RootModule capture and reaches complete instruction publication.
    It 'InterT10_completes_bootstrap_with_the_manifest_imported_platform_runtime' {
        $output = Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot

        ($output -join ' ') | Should Not Match 'closure-invalid'
        Test-Path -LiteralPath (Join-Path $targetRoot 'AGENTS.md') | Should Be $true
        Test-Path -LiteralPath (Join-Path $targetRoot $script:ManifestPath) | Should Be $true
    }
}

Describe 'bootstrap-ai-instructions' {
    BeforeEach {
        $archiveRoot = Join-Path $TestDrive 'archive'
        $sourceRoot = Join-Path $archiveRoot 'SyuanTsai-AI-Instructions-main'
        $sourceArchive = Join-Path $TestDrive 'source.zip'
        $targetRoot = Join-Path $TestDrive 'target'
        $configurationPath = Join-Path $TestDrive 'sync-config.json'
        $provenancePath = Join-Path $TestDrive 'provenance.json'
        Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $archiveRoot, $sourceArchive, $targetRoot, $configurationPath, $provenancePath
        New-TestSource -Path $sourceRoot
        Compress-TestSource -SourceRoot $sourceRoot -ArchivePath $sourceArchive
        New-TestRepository -Path $targetRoot
        New-TestConfiguration -Path $configurationPath
        $script:TestConfigurationPath = $configurationPath
        $script:TestProvenancePath = $provenancePath
        New-TestProvenance -ArchivePath $sourceArchive -Path $provenancePath
    }

    # Scenario: A valid repository has no common Git info directory before its first synchronization.
    # Purpose: Publish info/exclude through the journaled directory anchor on every supported host.
    It 'InterT03a_creates_a_missing_common_Git_info_directory_before_exclude_publication' {
        $commonGitDirectory = (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','--git-common-dir') | Select-Object -First 1).Trim()
        if (-not [IO.Path]::IsPathRooted($commonGitDirectory)) { $commonGitDirectory = Join-Path $targetRoot $commonGitDirectory }
        $infoPath = Join-Path $commonGitDirectory 'info'
        Remove-Item -LiteralPath $infoPath -Recurse -Force

        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot | Out-Null

        Test-Path -LiteralPath (Join-Path $infoPath 'exclude') -PathType Leaf | Should Be $true
        @(Get-ChildItem -Force -LiteralPath (Join-Path $commonGitDirectory '.ai-instructions-txn') -ErrorAction SilentlyContinue).Count | Should Be 0
    }

    # Register only on the native Windows host because this regression exercises the Windows PowerShell 5.1 process.
    if ([Runtime.InteropServices.RuntimeInformation]::IsOSPlatform([Runtime.InteropServices.OSPlatform]::Windows) -and
        $null -ne (Get-Command powershell.exe -ErrorAction SilentlyContinue)) {
        # Scenario: Windows PowerShell 5.1 invokes bootstrap against a clean repository with a valid source archive.
        # Purpose: Refuse the unsupported runtime baseline before changing any worktree, Git metadata, ref, or transaction byte.
        It 'InterT03_windows_powershell_5_1_refuses_before_repository_mutation' {
            $gitDirectory = Join-Path $targetRoot '.git'
            $excludePath = Join-Path $gitDirectory 'info\exclude'
            $headPath = Join-Path $gitDirectory 'HEAD'
            $indexPath = Join-Path $gitDirectory 'index'
            $transactionPath = Join-Path $gitDirectory '.ai-instructions-txn'
            $getFileSnapshot = {
                param([Parameter(Mandatory = $true)][string]$Root)
                return @(
                    Get-ChildItem -LiteralPath $Root -File -Recurse -Force |
                        Where-Object { -not $_.FullName.StartsWith($gitDirectory + [IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase) } |
                        Sort-Object FullName |
                        ForEach-Object {
                            [pscustomobject][ordered]@{
                                path = $_.FullName.Substring($Root.Length).TrimStart([char[]]@('\','/')).Replace('\','/')
                                bytesBase64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes($_.FullName))
                            }
                        }
                )
            }
            $getRefSnapshot = {
                return @(
                    Get-ChildItem -LiteralPath (Join-Path $gitDirectory 'refs') -File -Recurse -Force |
                        Sort-Object FullName |
                        ForEach-Object {
                            [pscustomobject][ordered]@{
                                path = $_.FullName.Substring($gitDirectory.Length).TrimStart([char[]]@('\','/')).Replace('\','/')
                                bytesBase64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes($_.FullName))
                            }
                        }
                )
            }
            $worktreeBefore = ConvertTo-Json -Compress -InputObject @(&$getFileSnapshot $targetRoot)
            $refsBefore = ConvertTo-Json -Compress -InputObject @(&$getRefSnapshot)
            $excludeBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes($excludePath))
            $headBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes($headPath))
            $indexBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes($indexPath))

            $output = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script:BootstrapScript `
                -SourceArchivePath $sourceArchive -TargetRoot $targetRoot -ConfigurationPath $configurationPath `
                -ProvenancePath $script:TestProvenancePath 2>&1

            $LASTEXITCODE | Should Not Be 0
            (ConvertTo-TestDiagnosticText -Output $output) | Should Match 'ai-instructions-refusal-code=runtime-baseline-unavailable'
            (ConvertTo-Json -Compress -InputObject @(&$getFileSnapshot $targetRoot)) | Should Be $worktreeBefore
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($excludePath)) | Should Be $excludeBefore
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($headPath)) | Should Be $headBefore
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($indexPath)) | Should Be $indexBefore
            (ConvertTo-Json -Compress -InputObject @(&$getRefSnapshot)) | Should Be $refsBefore
            Test-Path -LiteralPath $transactionPath | Should Be $false
        }
    }

    # Scenario: A consumer with its own root license receives, updates, and removes source declarations.
    # Purpose: Keep delivery inventoried, byte-exact and idempotent while protecting customized copies and product licenses.
    It 'InterT04_manages_instruction_license_delivery_without_touching_product_licenses' {
        Set-TestText -Path (Join-Path $targetRoot 'LICENSE') -Value 'product license'
        [IO.File]::WriteAllText((Join-Path $sourceRoot 'LICENSE'), "source license`r`n")
        Set-TestText -Path (Join-Path $sourceRoot 'NOTICE') -Value 'source attribution'
        Compress-TestSource -SourceRoot $sourceRoot -ArchivePath $sourceArchive
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot | Out-Null
        $licensePath = Join-Path $targetRoot ".codex/ai-instructions-licenses/$('c'*40)/source/LICENSE"
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($licensePath)) | Should Be ([Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $sourceRoot 'LICENSE'))))
        $manifest = Get-Content -Raw -LiteralPath (Join-Path $targetRoot $script:ManifestPath) | ConvertFrom-Json
        @($manifest.files | Where-Object targetPath -like '*/ai-instructions-licenses/*').Count | Should Be 6
        $receipt = Get-Content -Raw -LiteralPath (Join-Path $targetRoot ".github/ai-instructions-licenses/$('c'*40)/delivery.json") | ConvertFrom-Json
        $receipt.sourceCommit | Should Be ('c' * 40)
        $again = Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot
        ($again -join ' ') | Should Match 'up to date'
        Set-TestText -Path $licensePath -Value 'customized license'
        Set-TestText -Path (Join-Path $sourceRoot 'LICENSE') -Value 'source license v2'
        Remove-Item -LiteralPath (Join-Path $sourceRoot 'NOTICE')
        Compress-TestSource -SourceRoot $sourceRoot -ArchivePath $sourceArchive
        $updated = Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot -InstructionCommit ('d'*40)
        (Get-Content -Raw -LiteralPath $licensePath).Trim() | Should Be 'customized license'
        (Get-Content -Raw -LiteralPath (Join-Path $targetRoot ".github/ai-instructions-licenses/$('d'*40)/source/LICENSE")).Trim() | Should Be 'source license v2'
        Test-Path -LiteralPath (Join-Path $targetRoot ".github/ai-instructions-licenses/$('c'*40)/source/NOTICE") | Should Be $false
        (Get-Content -Raw -LiteralPath (Join-Path $targetRoot 'LICENSE')).Trim() | Should Be 'product license'
        ($updated -join ' ') | Should Match 'customized'
    }

    # Scenario: A removed source rule remains customized while the other instructions advance to a new commit.
    # Purpose: Retain the original grant until the last payload referencing it is retired, without retaining unrelated family grants.
    It 'InterT04_retains_licenses_for_customized_historical_instructions_until_retirement' {
        Set-TestText -Path (Join-Path $sourceRoot 'LICENSE') -Value 'original grant'
        Compress-TestSource -SourceRoot $sourceRoot -ArchivePath $sourceArchive
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot | Out-Null
        $rulePath = Join-Path $targetRoot '.codex/AI-Rules/Testing.en.md'
        Set-TestText -Path $rulePath -Value 'customized historical rule'
        Remove-Item -LiteralPath (Join-Path $sourceRoot '.codex/AI-Rules/Testing.en.md')
        Set-TestText -Path (Join-Path $sourceRoot '.codex/AI-Rules/New.en.md') -Value 'new rule'
        Set-TestText -Path (Join-Path $sourceRoot 'LICENSE') -Value 'new grant'
        Compress-TestSource -SourceRoot $sourceRoot -ArchivePath $sourceArchive
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot -InstructionCommit ('d'*40) | Out-Null
        $originalLicense = Join-Path $targetRoot ".codex/ai-instructions-licenses/$('c'*40)/source/LICENSE"
        (Get-Content -Raw -LiteralPath $originalLicense).Trim() | Should Be 'original grant'
        (Get-Content -Raw -LiteralPath (Join-Path $targetRoot ".codex/ai-instructions-licenses/$('d'*40)/source/LICENSE")).Trim() | Should Be 'new grant'
        Test-Path -LiteralPath (Join-Path $targetRoot ".github/ai-instructions-licenses/$('c'*40)/source/LICENSE") | Should Be $false
        Remove-Item -LiteralPath $rulePath
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot -InstructionCommit ('d'*40) | Out-Null
        Test-Path -LiteralPath $originalLicense | Should Be $false
    }

    # Scenario: A clean product repository receives both instruction families for the first time.
    # Purpose: Materialize the complete local ignored model without changing product history or status.
    It 'InterT05_creates_both_English_instruction_families_without_changing_HEAD_or_status' {
        $headBefore = Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', 'HEAD')
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot

        (Get-Content -Raw (Join-Path $targetRoot 'AGENTS.md')).Trim() | Should Be '# Codex English Base'
        (Get-Content -Raw (Join-Path $targetRoot '.codex\AI-Rules\Testing.en.md')).Trim() | Should Be '# Codex English Testing'
        (Get-Content -Raw (Join-Path $targetRoot '.github\copilot-instructions.md')).Trim() | Should Be '# Copilot English Base'
        Test-Path -LiteralPath (Join-Path $targetRoot 'CLAUDE.md') | Should Be $false
        Test-Path -LiteralPath (Join-Path $targetRoot '.claude') | Should Be $false
        (Get-Content -Raw (Join-Path $targetRoot '.github\AI-Rules\Testing.en.md')).Trim() | Should Be '# Copilot English Testing'
        Test-Path -LiteralPath (Join-Path $targetRoot $script:ManifestPath) | Should Be $true

        $manifest = Get-Content -Raw (Join-Path $targetRoot $script:ManifestPath) | ConvertFrom-Json
        $manifest.schemaVersion | Should Be 2
        $manifest.catalogId | Should Be 'test-catalog'
        $manifest.lockSha256 | Should Be ('a' * 64)
        $manifest.files.Count | Should Be 4

        (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', 'HEAD')) | Should Be $headBefore
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('status', '--porcelain')) -join '') | Should BeNullOrEmpty
        $exclude = Get-Content -Raw -LiteralPath (Join-Path $targetRoot '.git\info\exclude')
        $exclude | Should Match '# BEGIN Codex AI Instructions managed paths'
        $exclude | Should Match '(?m)^/AGENTS\.md$'
        @(Invoke-TestGit -Repository $targetRoot -Arguments @('stash','list','--format=%gs') | Where-Object { $_ -match 'PersonalAgent$' }).Count | Should Be 1
        Test-Path -LiteralPath (Join-Path $targetRoot '.agents\skills\.gitkeep') | Should Be $false
    }

    # Scenario: A repository already ignores broad personal Agent directories and contains an unrelated ignored file.
    # Purpose: Add only exact managed exclusions while preserving project ignore policy and personal content.
    It 'InterT10_preserves_project_ignore_rules_and_unrelated_ignored_files' {
        Set-TestText -Path (Join-Path $targetRoot '.gitignore') -Value ".agents/`n.codex/`n.github/`n/AGENTS.md"
        New-Item -ItemType Directory -Force -Path (Join-Path $targetRoot '.codex') | Out-Null
        Set-TestText -Path (Join-Path $targetRoot '.codex\personal-settings.json') -Value '{ "personal": true }'
        Invoke-TestGit -Repository $targetRoot -Arguments @('add', '--', '.gitignore') | Out-Null
        Invoke-TestGit -Repository $targetRoot -Arguments @('commit', '--quiet', '-m', 'ignore personal agent files') | Out-Null

        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot

        (Invoke-TestGit -Repository $targetRoot -Arguments @('log','-1','--pretty=%s')) | Should Be 'ignore personal agent files'
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('status','--porcelain')) -join '') | Should BeNullOrEmpty
        (Get-Content -Raw -LiteralPath (Join-Path $targetRoot '.gitignore')) | Should Match '(?m)^\.agents/$'
        Test-Path -LiteralPath (Join-Path $targetRoot '.codex\personal-settings.json') | Should Be $true
    }

    # Scenario: The shared Git exclude file contains an incomplete managed marker block.
    # Purpose: Fail closed and roll back target materialization instead of appending a second ambiguous block.
    It 'InterT12_rejects_a_malformed_managed_exclude_block' {
        $excludePath = Join-Path $targetRoot '.git\info\exclude'
        Set-TestText -Path $excludePath -Value "# user rule`n# BEGIN Codex AI Instructions managed paths`n/old-agent.md"
        $excludeBefore = Get-Content -Raw -LiteralPath $excludePath

        try { Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot | Out-Null; $errorMessage = $null }
        catch { $errorMessage = $_.Exception.Message }

        $errorMessage | Should Match 'managed exclude block.*malformed'
        (Get-Content -Raw -LiteralPath $excludePath) | Should Be $excludeBefore
        Test-Path -LiteralPath (Join-Path $targetRoot 'AGENTS.md') | Should Be $false
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('status','--porcelain')) -join '') | Should BeNullOrEmpty
    }

    # Scenario: Planning fails without a refusal code before any durable repository transaction journal exists.
    # Purpose: Keep the original error classification, never claim a rollback that did not happen, and leave no transaction residue.
    It 'InterT171_reports_a_non_durable_planning_failure_without_claiming_rollback' {
        $excludePath = Join-Path $targetRoot '.git\info\exclude'
        Set-TestText -Path $excludePath -Value "# user rule`n# BEGIN Codex AI Instructions managed paths`n/old-agent.md"
        $excludeBytes = [Convert]::ToBase64String([IO.File]::ReadAllBytes($excludePath))
        $transactionRoot = Join-Path $targetRoot '.git\.ai-instructions-txn'

        try { Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot | Out-Null; $errorMessage = $null }
        catch { $errorMessage = $_.Exception.Message }

        $errorMessage | Should Match 'The Codex AI Instructions managed exclude block is malformed'
        $errorMessage | Should Not Match 'ai-instructions-refusal-code=interrupted-install'
        $errorMessage | Should Not Match 'was rolled back'
        $errorMessage | Should Not Match 'recovery kept the committed repository changes'
        @(Get-ChildItem -Force -LiteralPath $transactionRoot -ErrorAction SilentlyContinue).Count | Should Be 0
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($excludePath)) | Should Be $excludeBytes
        Test-Path -LiteralPath (Join-Path $targetRoot 'AGENTS.md') | Should Be $false
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('status','--porcelain')) -join '') | Should BeNullOrEmpty
    }

    # Scenario: The canonical Instructions origin is incomplete and therefore no longer has both source-shape marker files.
    # Purpose: Refuse source-repository fan-out by canonical identity before any personal artifact is materialized.
    It 'InterT13_skips_the_canonical_source_origin_even_when_its_file_shape_is_incomplete' {
        Invoke-TestGit -Repository $targetRoot -Arguments @('remote','set-url','origin','https://github.com/SyuanTsai/SyuanTsai-AI-Instructions.git') | Out-Null

        $output = Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot

        ($output -join [Environment]::NewLine) | Should Match 'shared instruction source'
        Test-Path -LiteralPath (Join-Path $targetRoot 'AGENTS.md') | Should Be $false
        Test-Path -LiteralPath (Join-Path $targetRoot $script:ManifestPath) | Should Be $false
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('status','--porcelain')) -join '') | Should BeNullOrEmpty
    }

    # Scenario: A legacy composed source contains nested text and binary Skill resources.
    # Purpose: Enforce Instructions-only output while USER resource synchronization remains tested in the reconciler suite.
    It 'InterT15_never_projects_shared_Skill_resources_into_a_consumer' {
        # Given
        $skillPath = Join-Path $sourceRoot '.agents/skills/write-project-prompt'
        New-Item -ItemType Directory -Force -Path (Join-Path $skillPath 'assets') | Out-Null
        Set-TestText (Join-Path $skillPath 'SKILL.md') '# Shared Skill'
        [IO.File]::WriteAllBytes((Join-Path $skillPath 'assets/preview.bin'),[byte[]]@(0x80))
        Compress-TestSource $sourceRoot $sourceArchive
        # When
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot | Out-Null
        # Then
        Test-Path (Join-Path $targetRoot '.agents/skills/write-project-prompt') | Should Be $false
        $manifest = Get-Content -Raw (Join-Path $targetRoot $script:ManifestPath) | ConvertFrom-Json
        @($manifest.files | Where-Object artifactType -eq 'skill').Count | Should Be 0
        (Get-Content -Raw (Join-Path $targetRoot 'AGENTS.md')).Trim() | Should Be '# Codex English Base'
    }

    # Scenario: A selected shared Skill contains a Unicode-named resource and a no-op bootstrap revalidates its stored recovery evidence.
    # Purpose: Parse Git tree paths without core.quotePath escaping so valid byte-safe evidence is reused instead of replaced.
    It 'InterT16_reuses_recovery_evidence_for_a_Unicode_Skill_resource' {
        $sourceSkillPath = Join-Path $sourceRoot '.agents\skills\unicode-resource'
        $unicodeFileName = ([string][char]0x8AAA) + ([string][char]0x660E) + '.md'
        New-Item -ItemType Directory -Force -Path (Join-Path $sourceSkillPath 'references') | Out-Null
        Set-TestText -Path (Join-Path $sourceSkillPath 'SKILL.md') -Value "---`nname: unicode-resource`ndescription: Exercise Unicode resource paths.`n---`n`n# Unicode resource"
        Set-TestText -Path (Join-Path (Join-Path $sourceSkillPath 'references') $unicodeFileName) -Value '# Unicode path content'
        Compress-TestSource -SourceRoot $sourceRoot -ArchivePath $sourceArchive

        $firstOutput = Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot
        $secondOutput = Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot

        Test-Path -LiteralPath (Join-Path $targetRoot '.agents/skills/unicode-resource') | Should Be $false
        ($firstOutput -join [Environment]::NewLine) | Should Match 'PersonalAgent recovery evidence updated'
        ($secondOutput -join [Environment]::NewLine) | Should Not Match 'PersonalAgent recovery evidence updated'
        @(Invoke-TestGit -Repository $targetRoot -Arguments @('stash','list','--format=%gs') |
            Where-Object { $_ -match 'PersonalAgent$' }).Count | Should Be 1
    }

    # Scenario: A product Repository tracks a customized Skill at a path also present in the selected shared source.
    # Purpose: Preserve tracked project content, including its shared-name collision, while Instructions update.
    It 'InterT20_preserves_a_tracked_project_Skill' {
        # Given
        $sourceSkillPath = Join-Path $sourceRoot '.agents\skills\existing-skill'
        New-Item -ItemType Directory -Force -Path (Join-Path $sourceSkillPath 'references') | Out-Null
        Set-TestText -Path (Join-Path $sourceSkillPath 'SKILL.md') -Value '# Shared skill'
        Set-TestText -Path (Join-Path $sourceSkillPath 'references\shared.md') -Value '# Shared nested resource'
        Compress-TestSource -SourceRoot $sourceRoot -ArchivePath $sourceArchive

        $targetSkillPath = Join-Path $targetRoot '.agents\skills\existing-skill'
        New-Item -ItemType Directory -Force -Path $targetSkillPath | Out-Null
        Set-TestText -Path (Join-Path $targetSkillPath 'SKILL.md') -Value '# Project skill'
        Invoke-TestGit -Repository $targetRoot -Arguments @('add', '--', '.agents/skills/existing-skill/SKILL.md') | Out-Null
        Invoke-TestGit -Repository $targetRoot -Arguments @('commit', '--quiet', '-m', 'add project skill') | Out-Null

        # When
        $output = Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot

        # Then
        (Get-Content -Raw (Join-Path $targetSkillPath 'SKILL.md')).Trim() | Should Be '# Project skill'
        Test-Path -LiteralPath (Join-Path $targetSkillPath 'references\shared.md') | Should Be $false
        @(Invoke-TestGit -Repository $targetRoot -Arguments @('ls-files','--','.agents/skills/existing-skill/SKILL.md')).Count | Should Be 1
        (Invoke-TestGit -Repository $targetRoot -Arguments @('log','-1','--pretty=%s')) | Should Be 'add project skill'
        ($output -join [Environment]::NewLine) | Should Not Match 'remediation commit created'
    }

    # Scenario: A tracked AGENTS.md is missing from the worktree when bootstrap starts.
    # Purpose: Commit its isolated untracking and restore the latest ignored runtime content.
    It 'InterT21_migrates_a_missing_tracked_AGENTS_path_and_restores_runtime_content' {
        Set-TestText -Path (Join-Path $targetRoot 'AGENTS.md') -Value '# Product-owned Agent'
        Invoke-TestGit -Repository $targetRoot -Arguments @('add','--','AGENTS.md') | Out-Null
        Invoke-TestGit -Repository $targetRoot -Arguments @('commit','--quiet','-m','add product Agent') | Out-Null
        Remove-Item -LiteralPath (Join-Path $targetRoot 'AGENTS.md')

        $output = Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot

        (Get-Content -Raw -LiteralPath (Join-Path $targetRoot 'AGENTS.md')).Trim() | Should Be '# Codex English Base'
        @(Invoke-TestGit -Repository $targetRoot -Arguments @('ls-files','--','AGENTS.md')).Count | Should Be 0
        (Invoke-TestGit -Repository $targetRoot -Arguments @('log','-1','--pretty=%s')) | Should Be 'chore: stop tracking local AI instructions'
        ($output -join [Environment]::NewLine) | Should Match 'Backed up and migrated.*AGENTS\.md'
        $manifest = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $targetRoot $script:ManifestPath) | ConvertFrom-Json
        @($manifest.files | Where-Object { $_.targetPath -eq 'AGENTS.md' }).Count | Should Be 1
    }

    # Scenario: A target folder name resembles a formerly allowlisted local path.
    # Purpose: Prove local path identity can no longer grant stage or commit authority.
    It 'InterT30_never_commits_based_on_a_matching_local_folder_name' {
        $namedTargetRoot = Join-Path $TestDrive 'OwnedProject'
        New-TestRepository -Path $namedTargetRoot -OriginUrl 'git@example.com:someone-else/owned-project.git'
        $commitBefore = Invoke-TestGit -Repository $namedTargetRoot -Arguments @('rev-parse', 'HEAD')

        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $namedTargetRoot

        (Invoke-TestGit -Repository $namedTargetRoot -Arguments @('rev-parse', 'HEAD')) | Should Be $commitBefore
        @(Invoke-TestGit -Repository $namedTargetRoot -Arguments @('stash', 'list', '--format=%gs') |
            Where-Object { $_ -match 'PersonalAgent$' }).Count | Should Be 1
    }

    # Scenario: The current Repository origin is listed in the personal exclusion configuration.
    # Purpose: Leave history, working-tree artifacts, manifest, and recovery evidence untouched.
    It 'InterT35_skips_synchronization_when_the_repository_is_excluded' {
        New-TestConfiguration -Path $configurationPath `
            -ExcludedRepositoryUrls @('https://example.com/team/bootstrap-test.git')
        $commitBefore = Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', 'HEAD')

        $output = Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot

        (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', 'HEAD')) | Should Be $commitBefore
        Test-Path -LiteralPath (Join-Path $targetRoot 'AGENTS.md') | Should Be $false
        Test-Path -LiteralPath (Join-Path $targetRoot $script:ManifestPath) | Should Be $false
        @(Invoke-TestGit -Repository $targetRoot -Arguments @('stash', 'list', '--format=%gs') |
            Where-Object { $_ -match 'PersonalAgent$' }).Count | Should Be 0
        ($output -join [Environment]::NewLine) | Should Match 'repository is excluded'
    }

    # Scenario: Production planning starts below a configured excluded Repository-relative directory.
    # Purpose: Apply path exclusions before materialization or recovery evidence creation.
    It 'InterT40_skips_synchronization_when_the_startup_directory_is_excluded' {
        $planningDirectory = Join-Path $targetRoot 'docs\architecture-planning'
        New-Item -ItemType Directory -Force -Path $planningDirectory | Out-Null
        New-TestConfiguration -Path $configurationPath `
            -ExcludedRepositoryPaths @('docs/architecture-planning')
        $commitBefore = Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', 'HEAD')

        $output = Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot `
            -WorkingDirectory $planningDirectory -UseCurrentRepositoryRoot

        (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', 'HEAD')) | Should Be $commitBefore
        Test-Path -LiteralPath (Join-Path $targetRoot 'AGENTS.md') | Should Be $false
        Test-Path -LiteralPath (Join-Path $targetRoot $script:ManifestPath) | Should Be $false
        @(Invoke-TestGit -Repository $targetRoot -Arguments @('stash', 'list', '--format=%gs') |
            Where-Object { $_ -match 'PersonalAgent$' }).Count | Should Be 0
        ($output -join [Environment]::NewLine) | Should Match 'directory is excluded'
    }

    # Scenario: A Repository tracks AGENTS.md and a non-reserved Codex rule while the GitHub Copilot family is absent.
    # Purpose: Migrate only the reserved base, preserve the out-of-scope rule, and synchronize safe missing artifacts.
    It 'InterT45_migrates_the_reserved_Codex_base_without_touching_an_out_of_scope_rule' {
        Set-Content -LiteralPath (Join-Path $targetRoot 'AGENTS.md') -Value '# Existing Agent'
        New-Item -ItemType Directory -Force -Path (Join-Path $targetRoot '.codex\AI-Rules') | Out-Null
        Set-Content -LiteralPath (Join-Path $targetRoot '.codex\AI-Rules\Testing.en.md') -Value '# Existing Testing'
        Invoke-TestGit -Repository $targetRoot -Arguments @('add', '--', 'AGENTS.md', '.codex/AI-Rules/Testing.en.md') | Out-Null
        Invoke-TestGit -Repository $targetRoot -Arguments @('commit', '--quiet', '-m', 'Chore: add shared AI instructions') | Out-Null
        Set-TestText -Path (Join-Path $sourceRoot '.codex\AI-Rules\CodeReview.en.md') -Value '# Codex English Code Review'
        Compress-TestSource -SourceRoot $sourceRoot -ArchivePath $sourceArchive

        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot

        (Get-Content -Raw (Join-Path $targetRoot 'AGENTS.md')).Trim() | Should Be '# Codex English Base'
        (Get-Content -Raw (Join-Path $targetRoot '.codex\AI-Rules\Testing.en.md')).Trim() | Should Be '# Existing Testing'
        Test-Path -LiteralPath (Join-Path $targetRoot '.codex\AI-Rules\CodeReview.en.md') | Should Be $true
        Test-Path -LiteralPath (Join-Path $targetRoot '.github\copilot-instructions.md') | Should Be $true

        (Invoke-TestGit -Repository $targetRoot -Arguments @('log','-1','--pretty=%s')) | Should Be 'chore: stop tracking local AI instructions'
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('ls-files','--','AGENTS.md')) -join '') | Should BeNullOrEmpty
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('ls-files','--','.codex/AI-Rules/Testing.en.md')) -join '') | Should Be '.codex/AI-Rules/Testing.en.md'
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('status','--porcelain')) -join '') | Should BeNullOrEmpty
    }

    # Scenario: The target Repository contains unrelated staged and unstaged product work before bootstrap.
    # Purpose: Keep user index and working-tree changes intact while materializing ignored personal artifacts.
    It 'InterT50_preserves_unrelated_staged_and_unstaged_changes' {
        Set-Content -LiteralPath (Join-Path $targetRoot 'staged.txt') -Value 'staged change'
        Invoke-TestGit -Repository $targetRoot -Arguments @('add', '--', 'staged.txt') | Out-Null
        Set-Content -LiteralPath (Join-Path $targetRoot 'README.md') -Value '# Unstaged change'

        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot

        $stagedFiles = Invoke-TestGit -Repository $targetRoot -Arguments @('diff', '--cached', '--name-only')
        $stagedFiles.Count | Should Be 1
        ($stagedFiles -contains 'staged.txt') | Should Be $true

        $unstagedFiles = Invoke-TestGit -Repository $targetRoot -Arguments @('diff', '--name-only')
        ($unstagedFiles -contains 'README.md') | Should Be $true

        $committedFiles = Invoke-TestGit -Repository $targetRoot -Arguments @('diff-tree', '--no-commit-id', '--name-only', '-r', 'HEAD')
        ($committedFiles -contains 'staged.txt') | Should Be $false
        ($committedFiles -contains 'README.md') | Should Be $false
    }

    # Scenario: A previously tracked managed file already has an intentional staged index deletion.
    # Purpose: Isolate that deletion in the remediation commit and continue runtime recovery without touching other index entries.
    It 'InterT54_commits_an_existing_managed_staged_deletion_and_continues_sync' {
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot
        $managedPath = Join-Path $targetRoot 'AGENTS.md'
        $managedBytesBefore = [System.IO.File]::ReadAllBytes($managedPath)
        Invoke-TestGit -Repository $targetRoot -Arguments @('add','--force','--','AGENTS.md') | Out-Null
        Invoke-TestGit -Repository $targetRoot -Arguments @('commit','--quiet','-m','temporary tracked managed fixture') | Out-Null
        Invoke-TestGit -Repository $targetRoot -Arguments @('rm','--cached','--quiet','--','AGENTS.md') | Out-Null
        Invoke-TestGit -Repository $targetRoot -Arguments @('stash','clear') | Out-Null

        $output = Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot

        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('diff','--cached','--name-status','--','AGENTS.md')) -join "`n") |
            Should BeNullOrEmpty
        @(Invoke-TestGit -Repository $targetRoot -Arguments @('ls-files','--','AGENTS.md')).Count | Should Be 0
        [Convert]::ToBase64String([System.IO.File]::ReadAllBytes($managedPath)) |
            Should Be ([Convert]::ToBase64String($managedBytesBefore))
        @(Invoke-TestGit -Repository $targetRoot -Arguments @('stash','list','--format=%gs') |
            Where-Object { $_ -match 'PersonalAgent$' }).Count | Should Be 1
        (Invoke-TestGit -Repository $targetRoot -Arguments @('log','-1','--pretty=%s')) | Should Be 'chore: stop tracking local AI instructions'
        ($output -join [Environment]::NewLine) | Should Match 'Backed up and migrated.*AGENTS\.md'
    }

    # Scenario: Another Git process attempts to stage managed-path bytes after bootstrap preflight during recovery evidence creation.
    # Purpose: Hold the native worktree index lock through finalization so the concurrent mutation is rejected and bootstrap rolls back.
    # Windows-only: the fixture injects a concurrent index writer through a cmd.exe/findstr wrapper.
    It 'InterT66_rejects_a_concurrent_staged_blob_during_recovery_evidence_refresh' -Skip:(-not $script:IsWindowsHost) {
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot
        Invoke-TestGit -Repository $targetRoot -Arguments @('stash','clear') | Out-Null
        $wrapperRoot = Join-Path $TestDrive 'concurrent-evidence-index-wrapper'
        New-Item -ItemType Directory -Force -Path $wrapperRoot | Out-Null
        $userBlobFile = Join-Path $wrapperRoot 'user-agent.txt'
        Set-TestText -Path $userBlobFile -Value '# Concurrent staged Agent bytes'
        $realGit = (Get-Command git.exe).Source
        $findString = Join-Path $env:SystemRoot 'System32\findstr.exe'
        $injectedMarker = Join-Path $wrapperRoot 'injected.marker'
        $blockedMarker = Join-Path $wrapperRoot 'blocked.marker'
        $hashPath = Join-Path $wrapperRoot 'blob.txt'
        $gitWrapperPath = Join-Path $wrapperRoot 'git.cmd'
        $gitWrapper = @"
@echo off
echo %* | "$findString" /C:"hash-object -w --no-filters -- AGENTS.md" >nul
if errorlevel 1 goto forward
if exist "$injectedMarker" goto forward
"$realGit" %*
if errorlevel 1 exit /b %errorlevel%
"$realGit" -C "$targetRoot" hash-object -w "$userBlobFile" > "$hashPath"
if errorlevel 1 exit /b 86
set /p userblob=<"$hashPath"
set "GIT_INDEX_FILE="
"$realGit" -C "$targetRoot" update-index --add --cacheinfo 100644,%userblob%,AGENTS.md
if errorlevel 1 (
  type nul > "$blockedMarker"
  exit /b 87
)
type nul > "$injectedMarker"
exit /b 0
:forward
"$realGit" %*
"@
        Set-TestText -Path $gitWrapperPath -Value $gitWrapper
        New-TestProvenance -ArchivePath $sourceArchive -Path $script:TestProvenancePath
        $arguments = @(
            '-NoProfile','-ExecutionPolicy','Bypass','-File',$script:BootstrapScript,
            '-SourceArchivePath',$sourceArchive,
            '-ConfigurationPath',$configurationPath,
            '-ProvenancePath',$script:TestProvenancePath,
            '-TargetRoot',$targetRoot,
            '-GitExecutable',$gitWrapperPath
        )

        $output = & $script:TestPowerShellExecutable @arguments 2>&1
        $exitCode = $LASTEXITCODE

        $exitCode | Should Not Be 0
        Test-Path -LiteralPath $blockedMarker | Should Be $true
        Test-Path -LiteralPath $injectedMarker | Should Be $false
        @(Invoke-TestGit -Repository $targetRoot -Arguments @('diff','--cached','--name-only','--','AGENTS.md')).Count | Should Be 0
        (Get-Content -Raw -LiteralPath (Join-Path $targetRoot 'AGENTS.md')).Trim() | Should Be '# Codex English Base'
        @(Invoke-TestGit -Repository $targetRoot -Arguments @('stash','list','--format=%gs') |
            Where-Object { $_ -match 'PersonalAgent$' }).Count | Should Be 0
    }

    # Scenario: Immutable source instructions advance while existing target bytes still match their manifest hashes.
    # Purpose: Refresh managed bytes without producing a product Repository commit.
    It 'InterT55_updates_unchanged_managed_instructions_when_the_source_advances' {
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot

        Set-TestText -Path (Join-Path $sourceRoot '.codex\AGENTS.en.md') -Value '# Codex English Base v2'
        Set-TestText -Path (Join-Path $sourceRoot '.codex\AI-Rules\Testing.en.md') -Value '# Codex English Testing v2'
        Compress-TestSource -SourceRoot $sourceRoot -ArchivePath $sourceArchive

        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot

        (Get-Content -Raw (Join-Path $targetRoot 'AGENTS.md')).Trim() | Should Be '# Codex English Base v2'
        (Get-Content -Raw (Join-Path $targetRoot '.codex\AI-Rules\Testing.en.md')).Trim() | Should Be '# Codex English Testing v2'
        (Invoke-TestGit -Repository $targetRoot -Arguments @('log', '-1', '--pretty=%s')) | Should Be 'initial commit'
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('status','--porcelain')) -join '') | Should BeNullOrEmpty
    }

    # Scenario: Managed local artifacts exist while the product repository switches between branches.
    # Purpose: Keep one ignored working-tree materialization without branch-specific stash operations.
    It 'InterT60_keeps_one_branch_independent_artifact_set_across_branch_switches' {
        $startingBranch = (@(Invoke-TestGit -Repository $targetRoot -Arguments @('branch','--show-current')) -join '').Trim()
        $headBefore = (@(Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','HEAD')) -join '').Trim()
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot

        Invoke-TestGit -Repository $targetRoot -Arguments @('switch','--quiet','-c','fixture-branch') | Out-Null
        Set-TestText -Path (Join-Path $sourceRoot '.codex\AGENTS.en.md') -Value '# Codex English Base branch-independent'
        Compress-TestSource -SourceRoot $sourceRoot -ArchivePath $sourceArchive
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot
        (Get-Content -Raw -LiteralPath (Join-Path $targetRoot 'AGENTS.md')).Trim() | Should Be '# Codex English Base branch-independent'

        Invoke-TestGit -Repository $targetRoot -Arguments @('switch','--quiet',$startingBranch) | Out-Null
        $output = Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot

        (Get-Content -Raw -LiteralPath (Join-Path $targetRoot 'AGENTS.md')).Trim() | Should Be '# Codex English Base branch-independent'
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','HEAD')) -join '').Trim() | Should Be $headBefore
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('status','--porcelain')) -join '') | Should BeNullOrEmpty
        ($output -join [Environment]::NewLine) | Should Match 'up to date'
    }

    # Scenario: A linked worktree starts without its own local artifact materialization.
    # Purpose: Create the same ignored model without changing either worktree's branch history.
    It 'InterT65_creates_the_same_local_ignored_model_in_a_linked_worktree' {
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot
        $linkedRoot = Join-Path $TestDrive 'linked-worktree'
        Invoke-TestGit -Repository $targetRoot -Arguments @('worktree','add','--quiet','-b','linked-fixture',$linkedRoot) | Out-Null
        try {
            Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $linkedRoot

            (Get-Content -Raw -LiteralPath (Join-Path $linkedRoot 'AGENTS.md')).Trim() | Should Be '# Codex English Base'
            Test-Path -LiteralPath (Join-Path $linkedRoot $script:ManifestPath) | Should Be $true
            (@(Invoke-TestGit -Repository $linkedRoot -Arguments @('status','--porcelain')) -join '') | Should BeNullOrEmpty
            (@(Invoke-TestGit -Repository $targetRoot -Arguments @('status','--porcelain')) -join '') | Should BeNullOrEmpty
            @(Invoke-TestGit -Repository $linkedRoot -Arguments @('stash','list','--format=%gs') | Where-Object { $_ -match 'PersonalAgent$' }).Count | Should Be 2
        }
        finally {
            Invoke-TestGit -Repository $targetRoot -Arguments @('worktree','remove','--force',$linkedRoot) | Out-Null
        }
    }

    # Scenario: One linked worktree has an unmanaged Codex base while another materializes the managed base.
    # Purpose: Keep the shared info/exclude state valid for every live worktree after either worktree bootstraps.
    It 'InterT67_preserves_linked_worktree_exclusions_when_managed_sets_differ' {
        Set-TestText -Path (Join-Path $targetRoot 'AGENTS.md') -Value '# Unmanaged project Agent'
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot
        $linkedRoot = Join-Path $TestDrive 'linked-divergent-worktree'
        Invoke-TestGit -Repository $targetRoot -Arguments @('worktree','add','--quiet','-b','linked-divergent-fixture',$linkedRoot) | Out-Null
        try {
            Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $linkedRoot

            Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot

            (Get-Content -Raw -LiteralPath (Join-Path $targetRoot 'AGENTS.md')).Trim() | Should Be '# Unmanaged project Agent'
            (Get-Content -Raw -LiteralPath (Join-Path $linkedRoot 'AGENTS.md')).Trim() | Should Be '# Codex English Base'
            (@(Invoke-TestGit -Repository $linkedRoot -Arguments @('status','--porcelain')) -join '') | Should BeNullOrEmpty
        }
        finally {
            Invoke-TestGit -Repository $targetRoot -Arguments @('worktree','remove','--force',$linkedRoot) | Out-Null
        }
    }

    # Scenario: A live linked worktree carries a schema-v2 manifest with an unsupported top-level property.
    # Purpose: Refuse schema-invalid ownership evidence before it can influence the shared Git exclude block.
    It 'InterT68_rejects_a_schema_invalid_linked_worktree_manifest' {
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot
        $linkedRoot = Join-Path $TestDrive 'linked-invalid-manifest-worktree'
        Invoke-TestGit -Repository $targetRoot -Arguments @('worktree','add','--quiet','-b','linked-invalid-manifest-fixture',$linkedRoot) | Out-Null
        try {
            Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $linkedRoot
            $linkedManifestPath = Join-Path $linkedRoot $script:ManifestPath
            $linkedManifest = Get-Content -Raw -Encoding UTF8 -LiteralPath $linkedManifestPath | ConvertFrom-Json
            $linkedManifest | Add-Member -NotePropertyName unexpected -NotePropertyValue $true
            Set-TestText -Path $linkedManifestPath -Value (($linkedManifest | ConvertTo-Json -Depth 10).Replace("`r`n","`n").TrimEnd())

            $arguments = @(
                '-NoProfile','-ExecutionPolicy','Bypass','-File',$script:BootstrapScript,
                '-SourceArchivePath',$sourceArchive,'-ConfigurationPath',$configurationPath,
                '-ProvenancePath',$script:TestProvenancePath,'-TargetRoot',$targetRoot
            )
            $output = & $script:TestPowerShellExecutable @arguments 2>&1

            $LASTEXITCODE | Should Not Be 0
            ($output -join [Environment]::NewLine) | Should Match '(?s)linked worktree manifest.*unsupported property.*unexpected'
            (@(Invoke-TestGit -Repository $targetRoot -Arguments @('status','--porcelain')) -join '') | Should BeNullOrEmpty
        }
        finally {
            Invoke-TestGit -Repository $targetRoot -Arguments @('worktree','remove','--force',$linkedRoot) | Out-Null
        }
    }

    # Scenario: A live linked worktree already carries a REPO managed manifest v4.
    # Purpose: Require a projection-aware bootstrap before shared exclusions or managed bytes can change.
    It 'InterT68a_rejects_a_linked_worktree_v4_manifest_before_mutation' {
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot | Out-Null
        $linkedRoot = Join-Path $TestDrive 'linked-v4-manifest-worktree'
        Invoke-TestGit -Repository $targetRoot -Arguments @('worktree','add','--quiet','-b','linked-v4-manifest-fixture',$linkedRoot) | Out-Null
        try {
            Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $linkedRoot | Out-Null
            $linkedManifestPath = Join-Path $linkedRoot $script:ManifestPath
            $linkedManifest = Get-Content -Raw -Encoding UTF8 -LiteralPath $linkedManifestPath | ConvertFrom-Json
            $linkedManifest.schemaVersion = 4
            Set-TestText -Path $linkedManifestPath -Value (($linkedManifest | ConvertTo-Json -Depth 10).Replace("`r`n","`n").TrimEnd())

            $excludePath = Join-Path $targetRoot '.git\info\exclude'
            $manifestBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes($linkedManifestPath))
            $excludeBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes($excludePath))
            $targetAgentBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $targetRoot 'AGENTS.md')))
            $linkedAgentBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $linkedRoot 'AGENTS.md')))

            $arguments = @('-NoProfile','-ExecutionPolicy','Bypass','-File',$script:BootstrapScript,'-SourceArchivePath',$sourceArchive,'-ConfigurationPath',$configurationPath,'-ProvenancePath',$script:TestProvenancePath,'-TargetRoot',$targetRoot)
            $output = & $script:TestPowerShellExecutable @arguments 2>&1

            $LASTEXITCODE | Should Not Be 0
            ($output -join [Environment]::NewLine) | Should Match 'live worktree already contains REPO managed manifest v4.*ai-instructions-refusal-code=downgrade-refused'
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($linkedManifestPath)) | Should Be $manifestBefore
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($excludePath)) | Should Be $excludeBefore
            [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $targetRoot 'AGENTS.md'))) | Should Be $targetAgentBefore
            [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $linkedRoot 'AGENTS.md'))) | Should Be $linkedAgentBefore
        }
        finally {
            Invoke-TestGit -Repository $targetRoot -Arguments @('worktree','remove','--force',$linkedRoot) | Out-Null
        }
    }

    # Scenario: The first worktree inventory succeeds, but the strict inventory under the repository lock fails.
    # Purpose: Fail closed before remediation can change the index, shared exclusions, or managed bytes.
    # Windows-only: the deterministic second-call failure is injected through a cmd.exe/findstr wrapper.
    It 'InterT68d_fails_closed_when_the_locked_worktree_inventory_fails' -Skip:(-not $script:IsWindowsHost) {
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot | Out-Null
        Invoke-TestGit -Repository $targetRoot -Arguments @('add','--force','--','AGENTS.md',$script:ManifestPath.Replace('\','/')) | Out-Null
        Invoke-TestGit -Repository $targetRoot -Arguments @('commit','--quiet','-m','tracked remediation fixture') | Out-Null
        $wrapperRoot = Join-Path $TestDrive 'locked-worktree-list-failure-wrapper'
        New-Item -ItemType Directory -Force -Path $wrapperRoot | Out-Null
        $realGit = (Get-Command git.exe).Source
        $findString = Join-Path $env:SystemRoot 'System32\findstr.exe'
        $firstListMarker = Join-Path $wrapperRoot 'first-list.marker'
        $gitWrapperPath = Join-Path $wrapperRoot 'git.cmd'
        $gitWrapper = @"
@echo off
echo %* | "$findString" /C:"worktree list --porcelain" >nul
if errorlevel 1 goto forward
if exist "$firstListMarker" exit /b 91
type nul > "$firstListMarker"
:forward
"$realGit" %*
"@
        Set-TestText -Path $gitWrapperPath -Value $gitWrapper
        $indexPath = (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','--git-path','index') | Select-Object -First 1).Trim()
        if (-not [IO.Path]::IsPathRooted($indexPath)) { $indexPath = Join-Path $targetRoot $indexPath }
        $excludePath = (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','--git-path','info/exclude') | Select-Object -First 1).Trim()
        if (-not [IO.Path]::IsPathRooted($excludePath)) { $excludePath = Join-Path $targetRoot $excludePath }
        $indexBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes($indexPath))
        $excludeBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes($excludePath))
        $manifestPath = Join-Path $targetRoot $script:ManifestPath
        $manifestBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes($manifestPath))
        $agentBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $targetRoot 'AGENTS.md')))
        $headBefore = (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','HEAD') | Select-Object -First 1).Trim()
        $arguments = @('-NoProfile','-ExecutionPolicy','Bypass','-File',$script:BootstrapScript,'-SourceArchivePath',$sourceArchive,'-ConfigurationPath',$configurationPath,'-ProvenancePath',$script:TestProvenancePath,'-TargetRoot',$targetRoot,'-GitExecutable',$gitWrapperPath)

        $output = & $script:TestPowerShellExecutable @arguments 2>&1

        $LASTEXITCODE | Should Not Be 0
        (ConvertTo-TestDiagnosticText -Output $output) | Should Match 'Cannot determine linked worktree manifests before mutation\.'
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($indexPath)) | Should Be $indexBefore
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($excludePath)) | Should Be $excludeBefore
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($manifestPath)) | Should Be $manifestBefore
        [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $targetRoot 'AGENTS.md'))) | Should Be $agentBefore
        (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','HEAD') | Select-Object -First 1).Trim() | Should Be $headBefore
    }

    # Scenario: Every pre-mutation inventory succeeds, but shared-exclude composition cannot enumerate live worktrees.
    # Purpose: Require the final repository-wide inventory to fail closed and roll back current and linked worktree bytes exactly.
    # Windows-only: the ordered worktree-list failure fixture depends on cmd.exe/findstr markers.
    It 'InterT119_fails_closed_when_shared_exclude_worktree_inventory_fails' -Skip:(-not $script:IsWindowsHost) {
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot | Out-Null
        $linkedRoot = Join-Path $TestDrive 'shared-exclude-list-failure-linked'
        Invoke-TestGit -Repository $targetRoot -Arguments @('worktree','add','--quiet','-b','shared-exclude-list-failure-fixture',$linkedRoot) | Out-Null
        try {
            Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $linkedRoot | Out-Null
            Set-TestText -Path (Join-Path $sourceRoot '.codex/AGENTS.en.md') -Value '# Updated Codex English Base'
            Compress-TestSource -SourceRoot $sourceRoot -ArchivePath $sourceArchive
            New-TestProvenance -ArchivePath $sourceArchive -Path $script:TestProvenancePath -InstructionCommit ('d'*40)

            $wrapperRoot = Join-Path $TestDrive 'shared-exclude-list-failure-wrapper'
            New-Item -ItemType Directory -Force -Path $wrapperRoot | Out-Null
            $realGit = (Get-Command git.exe).Source
            $findString = Join-Path $env:SystemRoot 'System32\findstr.exe'
            $markers = 1..4 | ForEach-Object { Join-Path $wrapperRoot "list-$_.marker" }
            $failureMarker = Join-Path $wrapperRoot 'shared-exclude-list-failed.marker'
            $gitWrapperPath = Join-Path $wrapperRoot 'git.cmd'
            $gitWrapper = @"
@echo off
echo %* | "$findString" /C:"worktree list --porcelain" >nul
if errorlevel 1 goto forward
if not exist "$($markers[0])" (type nul > "$($markers[0])" & goto forward)
if not exist "$($markers[1])" (type nul > "$($markers[1])" & goto forward)
if not exist "$($markers[2])" (type nul > "$($markers[2])" & goto forward)
if not exist "$($markers[3])" (type nul > "$($markers[3])" & goto forward)
type nul > "$failureMarker"
exit /b 91
:forward
"$realGit" %*
exit /b %errorlevel%
"@
            Set-TestText -Path $gitWrapperPath -Value $gitWrapper

            $excludePath = (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','--git-path','info/exclude') | Select-Object -First 1).Trim()
            if (-not [IO.Path]::IsPathRooted($excludePath)) { $excludePath = Join-Path $targetRoot $excludePath }
            $targetManifestPath = Join-Path $targetRoot $script:ManifestPath
            $linkedManifestPath = Join-Path $linkedRoot $script:ManifestPath
            $excludeBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes($excludePath))
            $targetAgentBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $targetRoot 'AGENTS.md')))
            $targetManifestBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes($targetManifestPath))
            $linkedAgentBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $linkedRoot 'AGENTS.md')))
            $linkedManifestBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes($linkedManifestPath))
            $arguments = @('-NoProfile','-ExecutionPolicy','Bypass','-File',$script:BootstrapScript,'-SourceArchivePath',$sourceArchive,'-ConfigurationPath',$configurationPath,'-ProvenancePath',$script:TestProvenancePath,'-TargetRoot',$targetRoot,'-GitExecutable',$gitWrapperPath)

            $output = & $script:TestPowerShellExecutable @arguments 2>&1

            $LASTEXITCODE | Should Not Be 0
            Test-Path -LiteralPath $failureMarker -PathType Leaf | Should Be $true
            (ConvertTo-TestDiagnosticText -Output $output) | Should Match 'Cannot determine linked worktree manifests before mutation\.'
            (ConvertTo-TestDiagnosticText -Output $output) | Should Match 'ai-instructions-refusal-code=closure-invalid'
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($excludePath)) | Should Be $excludeBefore
            [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $targetRoot 'AGENTS.md'))) | Should Be $targetAgentBefore
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($targetManifestPath)) | Should Be $targetManifestBefore
            [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $linkedRoot 'AGENTS.md'))) | Should Be $linkedAgentBefore
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($linkedManifestPath)) | Should Be $linkedManifestBefore
        }
        finally {
            Invoke-TestGit -Repository $targetRoot -Arguments @('worktree','remove','--force',$linkedRoot) | Out-Null
        }
    }

    # Scenario: A linked worktree publishes v4 after the optimistic scan and before the locked scan.
    # Purpose: Recheck projection ownership under the repository lock before remediation can create a commit.
    # Windows-only: the publication race is injected through a cmd.exe/findstr/copy wrapper.
    It 'InterT68e_detects_linked_v4_published_before_the_locked_scan' -Skip:(-not $script:IsWindowsHost) {
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot | Out-Null
        $linkedRoot = Join-Path $TestDrive 'linked-v4-race-worktree'
        Invoke-TestGit -Repository $targetRoot -Arguments @('worktree','add','--quiet','-b','linked-v4-race-fixture',$linkedRoot) | Out-Null
        try {
            Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $linkedRoot | Out-Null
            Invoke-TestGit -Repository $targetRoot -Arguments @('add','--force','--','AGENTS.md',$script:ManifestPath.Replace('\','/')) | Out-Null
            Invoke-TestGit -Repository $targetRoot -Arguments @('commit','--quiet','-m','tracked v4 race fixture') | Out-Null
            $linkedManifestPath = Join-Path $linkedRoot $script:ManifestPath
            $v4ManifestPath = Join-Path $TestDrive 'linked-v4-race.json'
            $v4Manifest = Get-Content -Raw -Encoding UTF8 -LiteralPath $linkedManifestPath | ConvertFrom-Json
            $v4Manifest.schemaVersion = 4
            Set-TestText -Path $v4ManifestPath -Value (($v4Manifest | ConvertTo-Json -Depth 10).Replace("`r`n","`n").TrimEnd())
            $wrapperRoot = Join-Path $TestDrive 'locked-v4-publication-wrapper'
            New-Item -ItemType Directory -Force -Path $wrapperRoot | Out-Null
            $realGit = (Get-Command git.exe).Source
            $findString = Join-Path $env:SystemRoot 'System32\findstr.exe'
            $firstListMarker = Join-Path $wrapperRoot 'first-list.marker'
            $gitWrapperPath = Join-Path $wrapperRoot 'git.cmd'
            $gitWrapper = @"
@echo off
echo %* | "$findString" /C:"worktree list --porcelain" >nul
if errorlevel 1 goto forward
if not exist "$firstListMarker" (
  type nul > "$firstListMarker"
  goto forward
)
copy /y "$v4ManifestPath" "$linkedManifestPath" >nul
if errorlevel 1 exit /b 92
:forward
"$realGit" %*
"@
            Set-TestText -Path $gitWrapperPath -Value $gitWrapper
            $indexPath = (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','--git-path','index') | Select-Object -First 1).Trim()
            if (-not [IO.Path]::IsPathRooted($indexPath)) { $indexPath = Join-Path $targetRoot $indexPath }
            $excludePath = (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','--git-path','info/exclude') | Select-Object -First 1).Trim()
            if (-not [IO.Path]::IsPathRooted($excludePath)) { $excludePath = Join-Path $targetRoot $excludePath }
            $indexBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes($indexPath))
            $excludeBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes($excludePath))
            $agentBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $targetRoot 'AGENTS.md')))
            $headBefore = (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','HEAD') | Select-Object -First 1).Trim()
            $arguments = @('-NoProfile','-ExecutionPolicy','Bypass','-File',$script:BootstrapScript,'-SourceArchivePath',$sourceArchive,'-ConfigurationPath',$configurationPath,'-ProvenancePath',$script:TestProvenancePath,'-TargetRoot',$targetRoot,'-GitExecutable',$gitWrapperPath)

            $output = & $script:TestPowerShellExecutable @arguments 2>&1

            $LASTEXITCODE | Should Not Be 0
            (ConvertTo-TestDiagnosticText -Output $output) | Should Match 'REPO managed manifest schema version 4 requires a projection-aware bootstrap\.'
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($indexPath)) | Should Be $indexBefore
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($excludePath)) | Should Be $excludeBefore
            [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $targetRoot 'AGENTS.md'))) | Should Be $agentBefore
            (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','HEAD') | Select-Object -First 1).Trim() | Should Be $headBefore
        }
        finally {
            Invoke-TestGit -Repository $targetRoot -Arguments @('worktree','remove','--force',$linkedRoot) | Out-Null
        }
    }

    # Scenario: A linked worktree has a syntactically invalid manifest while the current worktree needs tracked-artifact remediation.
    # Purpose: Fail under the repository lock before remediation can change the index, shared excludes, managed bytes, or commit history.
    It 'InterT68f_fails_closed_when_a_linked_worktree_manifest_is_not_valid_json' {
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot | Out-Null
        $linkedRoot = Join-Path $TestDrive 'linked-malformed-manifest-worktree'
        Invoke-TestGit -Repository $targetRoot -Arguments @('worktree','add','--quiet','-b','linked-malformed-manifest-fixture',$linkedRoot) | Out-Null
        try {
            Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $linkedRoot | Out-Null
            $linkedManifestPath = Join-Path $linkedRoot $script:ManifestPath
            Set-TestText -Path $linkedManifestPath -Value '{ malformed json'
            Invoke-TestGit -Repository $targetRoot -Arguments @('add','--force','--','AGENTS.md',$script:ManifestPath.Replace('\','/')) | Out-Null
            Invoke-TestGit -Repository $targetRoot -Arguments @('commit','--quiet','-m','tracked malformed manifest fixture') | Out-Null
            $indexPath = (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','--git-path','index') | Select-Object -First 1).Trim()
            if (-not [IO.Path]::IsPathRooted($indexPath)) { $indexPath = Join-Path $targetRoot $indexPath }
            $excludePath = (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','--git-path','info/exclude') | Select-Object -First 1).Trim()
            if (-not [IO.Path]::IsPathRooted($excludePath)) { $excludePath = Join-Path $targetRoot $excludePath }
            $indexBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes($indexPath))
            $excludeBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes($excludePath))
            $manifestBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $targetRoot $script:ManifestPath)))
            $agentBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $targetRoot 'AGENTS.md')))
            $linkedManifestBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes($linkedManifestPath))
            $headBefore = (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','HEAD') | Select-Object -First 1).Trim()
            $arguments = @('-NoProfile','-ExecutionPolicy','Bypass','-File',$script:BootstrapScript,'-SourceArchivePath',$sourceArchive,'-ConfigurationPath',$configurationPath,'-ProvenancePath',$script:TestProvenancePath,'-TargetRoot',$targetRoot)

            $output = & $script:TestPowerShellExecutable @arguments 2>&1

            $LASTEXITCODE | Should Not Be 0
            (ConvertTo-TestDiagnosticText -Output $output) | Should Match 'Cannot inspect linked worktree manifest before mutation'
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($indexPath)) | Should Be $indexBefore
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($excludePath)) | Should Be $excludeBefore
            [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $targetRoot $script:ManifestPath))) | Should Be $manifestBefore
            [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $targetRoot 'AGENTS.md'))) | Should Be $agentBefore
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($linkedManifestPath)) | Should Be $linkedManifestBefore
            (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','HEAD') | Select-Object -First 1).Trim() | Should Be $headBefore
            @(Invoke-TestGit -Repository $targetRoot -Arguments @('diff','--cached','--name-only')).Count | Should Be 0
        }
        finally {
            Invoke-TestGit -Repository $targetRoot -Arguments @('worktree','remove','--force',$linkedRoot) | Out-Null
        }
    }

    # Scenario: Git reports a linked worktree whose path requires non-ASCII characters without C quoting under -z.
    # Purpose: Inspect the real linked path and reject its v4 manifest before remediation can mutate bytes or history.
    It 'InterT68g_rejects_v4_in_a_non_ascii_linked_worktree_path_before_mutation' {
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot | Out-Null
        $unicodeWorktreeName = ([string][char]0x5DE5) + ([string][char]0x4F5C) + ([string][char]0x6A39) + '-' + ([string][char]0x00FC) + '-bootstrap'
        $linkedRoot = Join-Path $TestDrive $unicodeWorktreeName
        Invoke-TestGit -Repository $targetRoot -Arguments @('worktree','add','--quiet','-b','linked-unicode-v4-fixture',$linkedRoot) | Out-Null
        try {
            Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $linkedRoot | Out-Null
            $linkedManifestPath = Join-Path $linkedRoot $script:ManifestPath
            $linkedManifest = Get-Content -Raw -Encoding UTF8 -LiteralPath $linkedManifestPath | ConvertFrom-Json
            $linkedManifest.schemaVersion = 4
            Set-TestText -Path $linkedManifestPath -Value (($linkedManifest | ConvertTo-Json -Depth 10).Replace("`r`n","`n").TrimEnd())
            Invoke-TestGit -Repository $targetRoot -Arguments @('add','--force','--','AGENTS.md',$script:ManifestPath.Replace('\','/')) | Out-Null
            Invoke-TestGit -Repository $targetRoot -Arguments @('commit','--quiet','-m','tracked unicode worktree fixture') | Out-Null
            $manifestPath = Join-Path $targetRoot $script:ManifestPath
            $excludePath = (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','--git-path','info/exclude') | Select-Object -First 1).Trim()
            if (-not [IO.Path]::IsPathRooted($excludePath)) { $excludePath = Join-Path $targetRoot $excludePath }
            $manifestBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes($manifestPath))
            $excludeBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes($excludePath))
            $linkedManifestBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes($linkedManifestPath))
            $headBefore = (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','HEAD') | Select-Object -First 1).Trim()
            $arguments = @('-NoProfile','-ExecutionPolicy','Bypass','-File',$script:BootstrapScript,'-SourceArchivePath',$sourceArchive,'-ConfigurationPath',$configurationPath,'-ProvenancePath',$script:TestProvenancePath,'-TargetRoot',$targetRoot)

            $output = & $script:TestPowerShellExecutable @arguments 2>&1

            $LASTEXITCODE | Should Not Be 0
            (ConvertTo-TestDiagnosticText -Output $output) | Should Match 'REPO managed manifest schema version 4 requires a projection-aware bootstrap\.'
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($manifestPath)) | Should Be $manifestBefore
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($excludePath)) | Should Be $excludeBefore
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($linkedManifestPath)) | Should Be $linkedManifestBefore
            (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','HEAD') | Select-Object -First 1).Trim() | Should Be $headBefore
        }
        finally {
            Invoke-TestGit -Repository $targetRoot -Arguments @('worktree','remove','--force',$linkedRoot) | Out-Null
        }
    }

    # Scenario: The child PowerShell process decodes native Git output using a non-UTF-8 console encoding.
    # Purpose: Worktree enumeration must preserve a non-ASCII path exactly and restore the caller's encoding.
    It 'InterT68i_decodes_non_ascii_worktree_paths_as_utf8_and_restores_console_output_encoding' {
        $unicodeWorktreeName = ([string][char]0x5DE5) + ([string][char]0x4F5C) + ([string][char]0x6A39) + '-' + ([string][char]0x00FC) + '-encoding'
        $linkedRoot = Join-Path $TestDrive $unicodeWorktreeName
        Invoke-TestGit -Repository $targetRoot -Arguments @('worktree','add','--quiet','-b','linked-unicode-encoding-fixture',$linkedRoot) | Out-Null
        try {
            $bootstrapBase64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($script:BootstrapScript))
            $linkedRootBase64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($linkedRoot))
            $childScript = @'
$bootstrapScript = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('__BOOTSTRAP_SCRIPT__'))
$expectedRoot = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('__LINKED_ROOT__'))
Import-Module (Join-Path (Split-Path -Parent $bootstrapScript) 'skills-catalog-contract.psm1') -Force
$tokens = $null
$parseErrors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile($bootstrapScript,[ref]$tokens,[ref]$parseErrors)
if ($parseErrors.Count -ne 0) { throw 'Bootstrap script did not parse.' }
foreach ($functionName in @('Invoke-Git','Get-ManagedWorktreeRoots')) {
    $definition = @($ast.FindAll({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq $functionName },$true))[0]
    if ($null -eq $definition) { throw "Missing bootstrap helper: $functionName" }
    . ([scriptblock]::Create($definition.Extent.Text))
}
$GitExecutable = (Get-Command git -CommandType Application | Select-Object -First 1).Source
function ConvertTo-NormalizedWorktreePath {
    param([Parameter(Mandatory = $true)][string] $Path)
    $normalizedPath = [System.IO.Path]::GetFullPath($Path)
    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
        $normalizedPath = $normalizedPath.Replace('/','\')
    }
    return $normalizedPath
}
$originalEncoding = [Console]::OutputEncoding
try {
    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
        $nonUtf8Encoding = [Text.Encoding]::GetEncoding('windows-1252')
    }
    else {
        $nonUtf8Encoding = [Text.Encoding]::GetEncoding('ISO-8859-1')
    }
    [Console]::OutputEncoding = $nonUtf8Encoding
    $expectedEncodingCodePage = [Console]::OutputEncoding.CodePage
    $roots = @(Get-ManagedWorktreeRoots -Repository $expectedRoot -Strict)
    $normalizedExpectedRoot = ConvertTo-NormalizedWorktreePath $expectedRoot
    $found = $false
    foreach ($root in $roots) {
        $normalizedRoot = ConvertTo-NormalizedWorktreePath ([string]$root)
        if ([string]::Equals($normalizedRoot,$normalizedExpectedRoot,[StringComparison]::Ordinal)) { $found = $true; break }
    }
    if (-not $found) { throw 'The UTF-8-decoded worktree list did not contain the exact linked worktree path.' }
    if ([Console]::OutputEncoding.CodePage -ne $expectedEncodingCodePage) { throw 'Invoke-Git did not restore Console.OutputEncoding.' }
}
finally {
    [Console]::OutputEncoding = $originalEncoding
}
'@.Replace('__BOOTSTRAP_SCRIPT__',$bootstrapBase64).Replace('__LINKED_ROOT__',$linkedRootBase64)
            $encodedCommand = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($childScript))
            $output = & $script:TestPowerShellExecutable -NoProfile -NonInteractive -EncodedCommand $encodedCommand 2>&1

            $LASTEXITCODE | Should Be 0
            $diagnostic = if ($null -eq $output -or @($output).Count -eq 0) { '' } else { ConvertTo-TestDiagnosticText -Output @($output) }
            $diagnostic | Should BeNullOrEmpty
        }
        finally {
            Invoke-TestGit -Repository $targetRoot -Arguments @('worktree','remove','--force',$linkedRoot) | Out-Null
        }
    }

    # Scenario: Strict linked-manifest inspection reaches an existing manifest but its path safety check fails with I/O.
    # Purpose: Propagate non-reparse inspection errors instead of treating the manifest as absent.
    It 'InterT68h_fails_closed_when_strict_manifest_path_safety_throws_io' {
        $tokens = $null; $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($script:BootstrapScript,[ref]$tokens,[ref]$parseErrors)
        foreach ($functionName in @('Get-ManagedWorktreeRoots','Assert-ManagedPathDoesNotCrossReparsePoint','Assert-NoRepoManagedManifestV4')) {
            $definition = @($ast.FindAll({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq $functionName },$true))[0]
            . ([scriptblock]::Create($definition.Extent.Text))
        }
        $script:manifestRelativePath = $script:ManifestPath
        $fixtureRoot = Join-Path $TestDrive 'strict-bootstrap-io'
        New-Item -ItemType Directory -Force -Path (Join-Path $fixtureRoot '.codex') | Out-Null
        Set-TestText -Path (Join-Path $fixtureRoot $script:ManifestPath) -Value '{}'
        Mock Get-ManagedWorktreeRoots { @($fixtureRoot) }
        Mock Assert-ManagedPathDoesNotCrossReparsePoint { throw [System.IO.IOException]::new('Injected manifest inspection I/O failure.') }
        $message = $null

        try { Assert-NoRepoManagedManifestV4 -Repository $fixtureRoot -Strict }
        catch { $message = $_.Exception.Message }

        if ([string]::IsNullOrWhiteSpace($message)) { throw 'Expected strict linked-manifest inspection to fail.' }
        $message.Contains('Cannot inspect linked worktree manifest before mutation') | Should Be $true
        $message.Contains('Injected manifest inspection I/O failure.') | Should Be $true
    }

    # Scenario: A linked worktree carries v4 while the current worktree has unsafe legacy ownership evidence.
    # Purpose: Detect the projection-aware state before remediation can report or mutate the current worktree.
    It 'InterT68b_reports_linked_v4_before_a_current_legacy_remediation_error' {
        $linkedRoot = Join-Path $TestDrive 'linked-v4-before-remediation-worktree'
        Invoke-TestGit -Repository $targetRoot -Arguments @('worktree','add','--quiet','-b','linked-v4-before-remediation-fixture',$linkedRoot) | Out-Null
        try {
            Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $linkedRoot | Out-Null
            $linkedManifestPath = Join-Path $linkedRoot $script:ManifestPath
            $linkedManifest = Get-Content -Raw -Encoding UTF8 -LiteralPath $linkedManifestPath | ConvertFrom-Json
            $linkedManifest.schemaVersion = 4
            Set-TestText -Path $linkedManifestPath -Value (($linkedManifest | ConvertTo-Json -Depth 10).Replace("`r`n","`n").TrimEnd())

            Set-TestText -Path (Join-Path $targetRoot 'production.txt') -Value 'production bytes'
            $manifestPath = Join-Path $targetRoot $script:ManifestPath
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $manifestPath) | Out-Null
            $unsafeManifest = [ordered]@{
                schemaVersion=1
                sourceRepository='https://example.com/legacy-ai-instructions.git'
                sourceRef='legacy-pin'
                files=@([ordered]@{sourcePath='production.txt';targetPath='production.txt';sha256=('a' * 64)})
            }
            Set-TestText -Path $manifestPath -Value (($unsafeManifest | ConvertTo-Json -Depth 10).Replace("`r`n","`n").TrimEnd())
            Invoke-TestGit -Repository $targetRoot -Arguments @('add','--force','--','production.txt',$script:ManifestPath.Replace('\','/')) | Out-Null
            Invoke-TestGit -Repository $targetRoot -Arguments @('commit','--quiet','-m','unsafe manifest precedence fixture') | Out-Null
            $headBefore = (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','HEAD') | Select-Object -First 1).Trim()

            $arguments = @('-NoProfile','-ExecutionPolicy','Bypass','-File',$script:BootstrapScript,'-SourceArchivePath',$sourceArchive,'-ConfigurationPath',$configurationPath,'-ProvenancePath',$script:TestProvenancePath,'-TargetRoot',$targetRoot)
            $output = & $script:TestPowerShellExecutable @arguments 2>&1

            $LASTEXITCODE | Should Not Be 0
            ($output -join [Environment]::NewLine) | Should Match 'REPO managed manifest schema version 4 requires a projection-aware bootstrap\.'
            ($output -join [Environment]::NewLine) | Should Not Match 'outside the reserved Agent artifact scope'
            (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','HEAD')) | Should Be $headBefore
            (Get-Content -Raw -LiteralPath (Join-Path $targetRoot 'production.txt')).Trim() | Should Be 'production bytes'
        }
        finally {
            Invoke-TestGit -Repository $targetRoot -Arguments @('worktree','remove','--force',$linkedRoot) | Out-Null
        }
    }

    # Scenario: A linked worktree exposes a v4 manifest only through a directory junction.
    # Purpose: Fail under the repository lock before remediation, without reading unsafe manifest bytes.
    # Windows-only: the fixture requires an NTFS directory junction and Windows reparse-point semantics.
    It 'InterT68c_does_not_read_a_reparse_backed_linked_v4_manifest' -Skip:(-not $script:IsWindowsHost) {
        $linkedRoot = Join-Path $TestDrive 'linked-reparse-v4-worktree'
        Invoke-TestGit -Repository $targetRoot -Arguments @('worktree','add','--quiet','-b','linked-reparse-v4-fixture',$linkedRoot) | Out-Null
        try {
            Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $linkedRoot | Out-Null
            $linkedManifestPath = Join-Path $linkedRoot $script:ManifestPath
            $linkedManifest = Get-Content -Raw -Encoding UTF8 -LiteralPath $linkedManifestPath | ConvertFrom-Json
            $linkedManifest.schemaVersion = 4
            $sentinel = 'reparse-backed-linked-v4-manifest-must-not-be-read'
            $sourceRefEntry = @($linkedManifest.files | Where-Object { $null -ne $_.PSObject.Properties['sourceRef'] } | Select-Object -First 1)
            $sourceRefEntry.Count | Should Be 1
            $sourceRefEntry[0].sourceRef = $sentinel
            Set-TestText -Path $linkedManifestPath -Value (($linkedManifest | ConvertTo-Json -Depth 10).Replace("`r`n","`n").TrimEnd())
            $linkedCodexPath = Join-Path $linkedRoot '.codex'
            $externalCodexPath = Join-Path $TestDrive 'linked-reparse-v4-content'
            Move-Item -LiteralPath $linkedCodexPath -Destination $externalCodexPath
            New-Item -ItemType Junction -Path $linkedCodexPath -Target $externalCodexPath | Out-Null

            Set-TestText -Path (Join-Path $targetRoot 'production.txt') -Value 'production bytes'
            $manifestPath = Join-Path $targetRoot $script:ManifestPath
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $manifestPath) | Out-Null
            $unsafeManifest = [ordered]@{
                schemaVersion=1
                sourceRepository='https://example.com/legacy-ai-instructions.git'
                sourceRef='legacy-pin'
                files=@([ordered]@{sourcePath='production.txt';targetPath='production.txt';sha256=('a' * 64)})
            }
            Set-TestText -Path $manifestPath -Value (($unsafeManifest | ConvertTo-Json -Depth 10).Replace("`r`n","`n").TrimEnd())
            Invoke-TestGit -Repository $targetRoot -Arguments @('add','--force','--','production.txt',$script:ManifestPath) | Out-Null
            Invoke-TestGit -Repository $targetRoot -Arguments @('commit','--quiet','-m','reparse detection fixture') | Out-Null
            $indexPath = (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','--git-path','index') | Select-Object -First 1).Trim()
            if (-not [IO.Path]::IsPathRooted($indexPath)) { $indexPath = Join-Path $targetRoot $indexPath }
            $excludePath = (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','--git-path','info/exclude') | Select-Object -First 1).Trim()
            if (-not [IO.Path]::IsPathRooted($excludePath)) { $excludePath = Join-Path $targetRoot $excludePath }
            $indexBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes($indexPath))
            $excludeBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes($excludePath))
            $manifestBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes($manifestPath))
            $agentPath = Join-Path $targetRoot 'AGENTS.md'
            $agentExistedBefore = Test-Path -LiteralPath $agentPath -PathType Leaf
            $agentBefore = if ($agentExistedBefore) { [Convert]::ToBase64String([IO.File]::ReadAllBytes($agentPath)) } else { $null }
            $linkedManifestBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes($linkedManifestPath))
            $headBefore = (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','HEAD') | Select-Object -First 1).Trim()

            $arguments = @('-NoProfile','-ExecutionPolicy','Bypass','-File',$script:BootstrapScript,'-SourceArchivePath',$sourceArchive,'-ConfigurationPath',$configurationPath,'-ProvenancePath',$script:TestProvenancePath,'-TargetRoot',$targetRoot)
            $output = & $script:TestPowerShellExecutable @arguments 2>&1

            $LASTEXITCODE | Should Not Be 0
            $diagnostic = ConvertTo-TestDiagnosticText -Output $output
            $diagnostic | Should Match 'REPO managed manifest v4 detection crosses a reparse point'
            $diagnostic | Should Not Match $sentinel
            $diagnostic | Should Not Match 'outside the reserved Agent artifact scope.*production\.txt'
            $diagnostic | Should Not Match 'REPO managed manifest schema version 4 requires a projection-aware bootstrap\.'
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($indexPath)) | Should Be $indexBefore
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($excludePath)) | Should Be $excludeBefore
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($manifestPath)) | Should Be $manifestBefore
            (Test-Path -LiteralPath $agentPath -PathType Leaf) | Should Be $agentExistedBefore
            if ($agentExistedBefore) { [Convert]::ToBase64String([IO.File]::ReadAllBytes($agentPath)) | Should Be $agentBefore }
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($linkedManifestPath)) | Should Be $linkedManifestBefore
            (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','HEAD') | Select-Object -First 1).Trim() | Should Be $headBefore
            @(Invoke-TestGit -Repository $targetRoot -Arguments @('diff','--cached','--name-only')).Count | Should Be 0
        }
        finally {
            Invoke-TestGit -Repository $targetRoot -Arguments @('worktree','remove','--force',$linkedRoot) | Out-Null
        }
    }

    # Scenario: Git retains a prunable linked worktree record whose local manifest is schema-v4.
    # Purpose: Ignore stale records consistently during optimistic, locked, and shared-exclude scans.
    It 'InterT68h_ignores_a_prunable_linked_worktree_v4_manifest_in_all_bootstrap_scans' {
        $linkedRoot = Join-Path $TestDrive 'prunable-v4-bootstrap-worktree'
        Invoke-TestGit -Repository $targetRoot -Arguments @('worktree','add','--quiet','-b','prunable-v4-bootstrap-fixture',$linkedRoot) | Out-Null
        try {
            Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $linkedRoot | Out-Null
            $linkedManifestPath = Join-Path $linkedRoot $script:ManifestPath
            $linkedManifest = Get-Content -Raw -Encoding UTF8 -LiteralPath $linkedManifestPath | ConvertFrom-Json
            $linkedManifest.schemaVersion = 4
            $linkedManifest.files[0].targetPath = 'stale-prunable-bootstrap-only.md'
            Set-TestText -Path $linkedManifestPath -Value (($linkedManifest | ConvertTo-Json -Depth 10).Replace("`r`n","`n").TrimEnd())
            Remove-Item -LiteralPath (Join-Path $linkedRoot '.git') -Force

            (@(Invoke-TestGit -Repository $targetRoot -Arguments @('worktree','list','--porcelain')) -join "`n") | Should Match 'prunable'
            $output = Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot

            $output | Should Not BeNullOrEmpty
            $excludePath = (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','--git-path','info/exclude') | Select-Object -First 1).Trim()
            if (-not [IO.Path]::IsPathRooted($excludePath)) { $excludePath = Join-Path $targetRoot $excludePath }
            (Get-Content -Raw -LiteralPath $excludePath) | Should Not Match ([regex]::Escape('stale-prunable-bootstrap-only.md'))
        }
        finally {
            Remove-Item -LiteralPath $linkedRoot -Recurse -Force -ErrorAction SilentlyContinue
            Invoke-TestGit -Repository $targetRoot -Arguments @('worktree','prune') | Out-Null
        }
    }

    # Scenario: A prior local artifact set loses its manifest, one managed file, and the managed exclude block.
    # Purpose: Reconstruct only state that immutable bytes can prove without dirtying the repository.
    It 'InterT70_self_heals_a_missing_manifest_file_and_exclude_marker' {
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot
        Remove-Item -LiteralPath (Join-Path $targetRoot 'AGENTS.md') -Force
        Remove-Item -LiteralPath (Join-Path $targetRoot $script:ManifestPath) -Force
        Set-TestText -Path (Join-Path $targetRoot '.git\info\exclude') -Value '# keep personal exclude'

        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot

        (Get-Content -Raw -LiteralPath (Join-Path $targetRoot 'AGENTS.md')).Trim() | Should Be '# Codex English Base'
        $manifest = Get-Content -Raw -LiteralPath (Join-Path $targetRoot $script:ManifestPath) | ConvertFrom-Json
        @($manifest.files).Count | Should Be 4
        $exclude = Get-Content -Raw -LiteralPath (Join-Path $targetRoot '.git\info\exclude')
        $exclude | Should Match '# keep personal exclude'
        $exclude | Should Match '# BEGIN Codex AI Instructions managed paths'
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('status','--porcelain')) -join '') | Should BeNullOrEmpty
    }

    # Scenario: The shared Git exclude path is occupied by an unrelated directory before bootstrap starts.
    # Purpose: Fail before target mutation and preserve the pre-existing filesystem entry instead of deleting it during rollback.
    # Windows-only: this case asserts the Windows guarded mutation-path diagnostic for a directory-backed exclude path.
    It 'InterT71_rejects_an_unsafe_shared_Git_exclude_mutation_path' -Skip:(-not $script:IsWindowsHost) {
        $excludePath = (@(Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','--git-path','info/exclude')) -join '').Trim()
        if (-not [System.IO.Path]::IsPathRooted($excludePath)) { $excludePath = Join-Path $targetRoot $excludePath }
        Remove-Item -LiteralPath $excludePath -Force
        New-Item -ItemType Directory -Path $excludePath | Out-Null

        $arguments = @('-NoProfile','-ExecutionPolicy','Bypass','-File',$script:BootstrapScript,'-SourceArchivePath',$sourceArchive,'-ConfigurationPath',$configurationPath,'-ProvenancePath',$script:TestProvenancePath,'-TargetRoot',$targetRoot)
        $output = & $script:TestPowerShellExecutable @arguments 2>&1

        $LASTEXITCODE | Should Not Be 0
        ($output -join [Environment]::NewLine) | Should Match 'unsafe shared Git exclude mutation path'
        Test-Path -LiteralPath $excludePath -PathType Container | Should Be $true
        Test-Path -LiteralPath (Join-Path $targetRoot 'AGENTS.md') | Should Be $false
        Test-Path -LiteralPath (Join-Path $targetRoot $script:ManifestPath) | Should Be $false
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('status','--porcelain')) -join '') | Should BeNullOrEmpty
    }

    # Scenario: An external process already has the shared exclude file open for writing when bootstrap reaches its exclude update.
    # Purpose: Require one exclusive read-modify-write handle and roll back target bytes instead of losing an external writer's update.
    # Windows-only: denial depends on Windows FileShare enforcement for an already-open exclude handle.
    It 'InterT101_fails_closed_when_the_shared_exclude_write_handle_is_unavailable' -Skip:(-not $script:IsWindowsHost) {
        $excludePath = (@(Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','--git-path','info/exclude')) -join '').Trim()
        if (-not [System.IO.Path]::IsPathRooted($excludePath)) { $excludePath = Join-Path $targetRoot $excludePath }
        $excludeBefore = [System.IO.File]::ReadAllBytes($excludePath)
        $excludeLock = [System.IO.File]::Open($excludePath,[System.IO.FileMode]::Open,[System.IO.FileAccess]::ReadWrite,[System.IO.FileShare]::Read)
        try {
            $arguments = @('-NoProfile','-ExecutionPolicy','Bypass','-File',$script:BootstrapScript,'-SourceArchivePath',$sourceArchive,'-ConfigurationPath',$configurationPath,'-ProvenancePath',$script:TestProvenancePath,'-TargetRoot',$targetRoot)
            $output = & $script:TestPowerShellExecutable @arguments 2>&1
            $exitCode = $LASTEXITCODE
        }
        finally {
            $excludeLock.Dispose()
        }

        $exitCode | Should Not Be 0
        (ConvertTo-TestDiagnosticText -Output $output) | Should Match 'exclusive shared Git exclude mutation handle'
        [Convert]::ToBase64String([System.IO.File]::ReadAllBytes($excludePath)) | Should Be ([Convert]::ToBase64String($excludeBefore))
        Test-Path -LiteralPath (Join-Path $targetRoot 'AGENTS.md') | Should Be $false
        Test-Path -LiteralPath (Join-Path $targetRoot $script:ManifestPath) | Should Be $false
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('status','--porcelain')) -join '') | Should BeNullOrEmpty
    }

    # Scenario: A second bootstrap sees the same immutable source and complete valid materialization.
    # Purpose: Make the current-state path a zero-mutation operation with no Git commit.
    It 'InterT69_keeps_current_managed_instructions_as_a_no_op' {
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot
        $commitBefore = Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', 'HEAD')

        $output = Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot

        (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', 'HEAD')) | Should Be $commitBefore
        ($output -join [Environment]::NewLine) | Should Match 'up to date'
    }

    # Scenario: One manifest-owned file is customized while another unchanged file has a newer immutable source version.
    # Purpose: Preserve customized bytes and continue updating independently provable managed files.
    It 'InterT77_preserves_customized_files_while_updating_other_managed_files' {
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot
        Set-TestText -Path (Join-Path $targetRoot 'AGENTS.md') -Value '# Project-specific Agent'

        Set-TestText -Path (Join-Path $sourceRoot '.codex\AGENTS.en.md') -Value '# Codex English Base v2'
        Set-TestText -Path (Join-Path $sourceRoot '.codex\AI-Rules\Testing.en.md') -Value '# Codex English Testing v2'
        Compress-TestSource -SourceRoot $sourceRoot -ArchivePath $sourceArchive

        $output = Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot

        (Get-Content -Raw (Join-Path $targetRoot 'AGENTS.md')).Trim() | Should Be '# Project-specific Agent'
        (Get-Content -Raw (Join-Path $targetRoot '.codex\AI-Rules\Testing.en.md')).Trim() | Should Be '# Codex English Testing v2'
        ($output -join [Environment]::NewLine) | Should Match 'customized.*AGENTS.md'
    }

    # Scenario: Manifest-owned personal runtime artifacts have been committed into product history.
    # Purpose: Back up, untrack, commit only reserved deletions, and immediately synchronize the latest ignored runtime.
    It 'InterT72_self_heals_manifest_proven_tracked_artifacts' {
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot
        Invoke-TestGit -Repository $targetRoot -Arguments @('add','--force','--','AGENTS.md','.codex/AI-Rules/Testing.en.md','.github/copilot-instructions.md','.github/AI-Rules/Testing.en.md','.codex/ai-instructions.manifest.json') | Out-Null
        Invoke-TestGit -Repository $targetRoot -Arguments @('commit','--quiet','-m','polluted fixture') | Out-Null
        Set-TestText -Path (Join-Path $sourceRoot '.codex\AGENTS.en.md') -Value '# Codex English Base v2'
        Compress-TestSource -SourceRoot $sourceRoot -ArchivePath $sourceArchive

        $output = Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot

        (Get-Content -Raw -LiteralPath (Join-Path $targetRoot 'AGENTS.md')).Trim() | Should Be '# Codex English Base v2'
        @(Invoke-TestGit -Repository $targetRoot -Arguments @('ls-files','--','AGENTS.md','.codex/AI-Rules/Testing.en.md','.github/copilot-instructions.md','.github/AI-Rules/Testing.en.md',$script:ManifestPath)).Count | Should Be 0
        (Invoke-TestGit -Repository $targetRoot -Arguments @('log','-1','--pretty=%s')) | Should Be 'chore: stop tracking local AI instructions'
        $commitChanges = @(Invoke-TestGit -Repository $targetRoot -Arguments @('diff-tree','--no-commit-id','--name-status','-r','HEAD'))
        @($commitChanges | Where-Object { $_ -notmatch '^D\s+(AGENTS\.md|\.codex/AI-Rules/Testing\.en\.md|\.github/copilot-instructions\.md|\.github/AI-Rules/Testing\.en\.md|\.codex/ai-instructions\.manifest\.json)$' }).Count | Should Be 0
        ($output -join [Environment]::NewLine) | Should Match 'Backed up and migrated'
        ($output -join [Environment]::NewLine) | Should Match 'remediation commit created'
    }

    # Scenario: Git tracks a case variant of a reserved managed path on an ignore-case repository.
    # Purpose: Migrate the exact index spelling while restoring the canonical latest runtime path.
    It 'InterT73_self_heals_a_case_variant_tracked_managed_path' {
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot
        Invoke-TestGit -Repository $targetRoot -Arguments @('config','core.ignorecase','true') | Out-Null
        $agentPath = Join-Path $targetRoot 'AGENTS.md'
        $temporaryPath = Join-Path $targetRoot 'agent-case-temporary.md'
        $caseVariantPath = Join-Path $targetRoot 'agents.md'
        Move-Item -LiteralPath $agentPath -Destination $temporaryPath
        Move-Item -LiteralPath $temporaryPath -Destination $caseVariantPath
        Invoke-TestGit -Repository $targetRoot -Arguments @('add','--force','--','agents.md') | Out-Null
        Invoke-TestGit -Repository $targetRoot -Arguments @('commit','--quiet','-m','case-variant pollution fixture') | Out-Null

        $output = Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot

        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('ls-files','--','agents.md')) -join '') | Should BeNullOrEmpty
        (Get-Content -Raw -LiteralPath (Join-Path $targetRoot 'AGENTS.md')).Trim() | Should Be '# Codex English Base'
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('diff-tree','--no-commit-id','--name-status','-r','HEAD')) -join "`n") | Should Match '^D\s+agents\.md$'
        ($output -join [Environment]::NewLine) | Should Match 'Backed up and migrated.*agents\.md'
    }

    # Scenario: A legacy manifest, Copilot Instructions, and the retired custom FELO Skill are tracked together.
    # Purpose: Migrate Instructions and their legacy ownership evidence while protecting tracked Skills.
    It 'InterT110_migrates_tracked_Copilot_legacy_manifest_and_retired_custom_FELO' {
        # Given
        $copilotPath = Join-Path $targetRoot '.github\copilot-instructions.md'
        $legacyManifestPath = Join-Path $targetRoot $script:ManifestPath
        $retiredSkillPath = Join-Path $targetRoot '.agents\skills\search-with-felo'
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $copilotPath),(Split-Path -Parent $legacyManifestPath),$retiredSkillPath | Out-Null
        Set-TestText -Path $copilotPath -Value '# Legacy Copilot Instructions'
        Set-TestText -Path (Join-Path $retiredSkillPath 'SKILL.md') -Value '# Retired custom FELO'
        New-Item -ItemType Directory -Force -Path (Join-Path $retiredSkillPath 'scripts') | Out-Null
        Set-TestText -Path (Join-Path $retiredSkillPath 'scripts\search-with-felo.ps1') -Value 'throw "retired"'
        $legacyManifest = [ordered]@{
            schemaVersion = 1
            sourceRepository = 'https://example.com/legacy-ai-instructions.git'
            sourceRef = 'legacy-pin'
            files = @([ordered]@{
                sourcePath = '.github/copilot-instructions.en.md'
                targetPath = '.github/copilot-instructions.md'
                sha256 = ('a' * 64)
            })
        }
        $legacyJson = ($legacyManifest | ConvertTo-Json -Depth 10).Replace("`r`n","`n") + "`n"
        [System.IO.File]::WriteAllText($legacyManifestPath,$legacyJson,(New-Object System.Text.UTF8Encoding($false)))
        Invoke-TestGit -Repository $targetRoot -Arguments @('add','--force','--','.github/copilot-instructions.md','.agents/skills/search-with-felo/SKILL.md','.agents/skills/search-with-felo/scripts/search-with-felo.ps1',$script:ManifestPath.Replace('\','/')) | Out-Null
        Invoke-TestGit -Repository $targetRoot -Arguments @('commit','--quiet','-m','legacy Agent runtime') | Out-Null

        # When
        $output = Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot

        # Then
        (Get-Content -Raw -LiteralPath $copilotPath).Trim() | Should Be '# Copilot English Base'
        Test-Path -LiteralPath $retiredSkillPath | Should Be $true
        @(Invoke-TestGit -Repository $targetRoot -Arguments @('ls-files','--','.github/copilot-instructions.md',$script:ManifestPath)).Count | Should Be 0
        @(Invoke-TestGit -Repository $targetRoot -Arguments @('ls-files','--','.agents/skills/search-with-felo')).Count | Should Be 2
        (Get-Content -Raw -Encoding UTF8 -LiteralPath $legacyManifestPath | ConvertFrom-Json).schemaVersion | Should Be 2
        ($output -join [Environment]::NewLine) | Should Match 'Backed up and migrated'
    }

    # Scenario: A customized tracked Agent coexists with unrelated staged, unstaged, and untracked product work in a Repository with no remote or identity.
    # Purpose: Preserve every unrelated byte and index entry while using task-scoped commit identity and retaining a recoverable external backup.
    It 'InterT111_preserves_unrelated_work_and_uses_scoped_identity_without_a_remote' {
        # Given
        Set-TestText -Path (Join-Path $targetRoot 'AGENTS.md') -Value '# Tracked Agent v1'
        Invoke-TestGit -Repository $targetRoot -Arguments @('add','--','AGENTS.md') | Out-Null
        Invoke-TestGit -Repository $targetRoot -Arguments @('commit','--quiet','-m','tracked Agent') | Out-Null
        Set-TestText -Path (Join-Path $targetRoot 'AGENTS.md') -Value '# Customized tracked Agent v2'
        Set-TestText -Path (Join-Path $targetRoot 'staged.txt') -Value 'unrelated staged'
        Invoke-TestGit -Repository $targetRoot -Arguments @('add','--','staged.txt') | Out-Null
        Set-TestText -Path (Join-Path $targetRoot 'README.md') -Value '# Unrelated unstaged'
        Set-TestText -Path (Join-Path $targetRoot 'untracked.txt') -Value 'unrelated untracked'
        Invoke-TestGit -Repository $targetRoot -Arguments @('remote','remove','origin') | Out-Null
        & git -C $targetRoot config --unset-all user.name 2>$null
        & git -C $targetRoot config --unset-all user.email 2>$null

        # When
        $output = Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot

        # Then
        (Get-Content -Raw -LiteralPath (Join-Path $targetRoot 'AGENTS.md')).Trim() | Should Be '# Codex English Base'
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('diff','--cached','--name-only')) -join "`n") | Should Be 'staged.txt'
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('diff','--name-only')) -join "`n") | Should Match 'README\.md'
        (Get-Content -Raw -LiteralPath (Join-Path $targetRoot 'untracked.txt')).Trim() | Should Be 'unrelated untracked'
        (Invoke-TestGit -Repository $targetRoot -Arguments @('log','-1','--pretty=%an <%ae>')) | Should Be 'Codex AI Instructions <codex-ai-instructions@example.invalid>'
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('diff-tree','--no-commit-id','--name-status','-r','HEAD')) -join "`n") | Should Be "D`tAGENTS.md"
        $outputText = $output -join [Environment]::NewLine
        $outputText | Should Match 'Backup:\s*(?<Backup>[^\r\n]+)'
        $null = $outputText -match 'Backup:\s*(?<Backup>[^\r\n]+)'
        $backupPath = $Matches['Backup'].Trim()
        Test-Path -LiteralPath $backupPath -PathType Container | Should Be $true
        (Get-Content -Raw -LiteralPath (Join-Path $backupPath 'files\AGENTS.md')).Trim() | Should Be '# Customized tracked Agent v2'
        Test-Path -LiteralPath (Join-Path $backupPath 'metadata.json') -PathType Leaf | Should Be $true
        Test-Path -LiteralPath (Join-Path $backupPath 'index') -PathType Leaf | Should Be $true
        Test-Path -LiteralPath (Join-Path $backupPath 'sha256-inventory.json') -PathType Leaf | Should Be $true
    }

    # Scenario: Bootstrap starts from detached HEAD with a tracked reserved Agent artifact.
    # Purpose: Anchor remediation on a dedicated local branch without changing any remote state.
    It 'InterT112_anchors_detached_HEAD_remediation_on_a_safe_local_branch' {
        # Given
        Set-TestText -Path (Join-Path $targetRoot 'AGENTS.md') -Value '# Detached tracked Agent'
        Invoke-TestGit -Repository $targetRoot -Arguments @('add','--','AGENTS.md') | Out-Null
        Invoke-TestGit -Repository $targetRoot -Arguments @('commit','--quiet','-m','detached fixture') | Out-Null
        $fixtureHead = (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','HEAD') | Select-Object -First 1).Trim()
        Invoke-TestGit -Repository $targetRoot -Arguments @('checkout','--quiet','--detach',$fixtureHead) | Out-Null

        # When
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot | Out-Null

        # Then
        $branch = (Invoke-TestGit -Repository $targetRoot -Arguments @('symbolic-ref','--short','HEAD') | Select-Object -First 1).Trim()
        $branch | Should Match '^codex/ai-instructions-remediation-'
        (Invoke-TestGit -Repository $targetRoot -Arguments @('log','-1','--pretty=%s')) | Should Be 'chore: stop tracking local AI instructions'
        (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','HEAD^')) | Should Be $fixtureHead
    }

    # Scenario: Normal source validation fails after tracked-artifact remediation begins.
    # Purpose: Restore HEAD, branch, index, worktree bytes, and shared exclude bytes from the pre-remediation snapshot.
    It 'InterT113_rolls_back_the_complete_remediation_when_follow_on_sync_fails' {
        # Given
        Set-TestText -Path (Join-Path $targetRoot 'AGENTS.md') -Value '# Rollback Agent'
        Invoke-TestGit -Repository $targetRoot -Arguments @('add','--','AGENTS.md') | Out-Null
        Invoke-TestGit -Repository $targetRoot -Arguments @('commit','--quiet','-m','rollback fixture') | Out-Null
        Set-TestText -Path (Join-Path $targetRoot 'AGENTS.md') -Value '# Rollback customized Agent'
        $headBefore = (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','HEAD') | Select-Object -First 1).Trim()
        $statusBefore = @(Invoke-TestGit -Repository $targetRoot -Arguments @('status','--porcelain=v2','--untracked-files=all')) -join "`n"
        $excludePath = Join-Path $targetRoot '.git\info\exclude'
        $excludeBefore = [System.IO.File]::ReadAllBytes($excludePath)
        $missingArchive = Join-Path $TestDrive 'missing-source.zip'

        # When
        $arguments = @('-NoProfile','-ExecutionPolicy','Bypass','-File',$script:BootstrapScript,'-SourceArchivePath',$missingArchive,'-ConfigurationPath',$configurationPath,'-ProvenancePath',$script:TestProvenancePath,'-TargetRoot',$targetRoot)
        $output = & $script:TestPowerShellExecutable @arguments 2>&1
        $exitCode = $LASTEXITCODE

        # Then
        $exitCode | Should Not Be 0
        ($output -join [Environment]::NewLine) | Should Match 'Source archive does not exist'
        (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','HEAD')) | Should Be $headBefore
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('status','--porcelain=v2','--untracked-files=all')) -join "`n") | Should Be $statusBefore
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('ls-files','--','AGENTS.md')) -join '') | Should Be 'AGENTS.md'
        (Get-Content -Raw -LiteralPath (Join-Path $targetRoot 'AGENTS.md')).Trim() | Should Be '# Rollback customized Agent'
        [Convert]::ToBase64String([System.IO.File]::ReadAllBytes($excludePath)) | Should Be ([Convert]::ToBase64String($excludeBefore))
    }

    # Scenario: A completed remediation is followed by a second bootstrap and an official FELO sentinel exists outside the Repository.
    # Purpose: Keep repeated startup idempotent and prove Repository-scoped retirement never touches official/system Skills.
    It 'InterT114_is_idempotent_and_preserves_official_FELO_outside_the_Repository' {
        # Given
        $retiredPath = Join-Path $targetRoot '.agents\skills\search-with-felo'
        New-Item -ItemType Directory -Force -Path $retiredPath | Out-Null
        Set-TestText -Path (Join-Path $retiredPath 'SKILL.md') -Value '# Retired custom FELO'
        Invoke-TestGit -Repository $targetRoot -Arguments @('add','--','.agents/skills/search-with-felo/SKILL.md') | Out-Null
        Invoke-TestGit -Repository $targetRoot -Arguments @('commit','--quiet','-m','retired FELO fixture') | Out-Null
        $officialPath = Join-Path $TestDrive 'official-system-skills\felo-search\SKILL.md'
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $officialPath) | Out-Null
        Set-TestText -Path $officialPath -Value '# Official FELO sentinel'

        # When
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot | Out-Null
        $headAfterFirst = (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','HEAD') | Select-Object -First 1).Trim()
        $secondOutput = Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot

        # Then
        (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','HEAD')) | Should Be $headAfterFirst
        Test-Path -LiteralPath $retiredPath | Should Be $true
        (Get-Content -Raw -LiteralPath $officialPath).Trim() | Should Be '# Official FELO sentinel'
        ($secondOutput -join [Environment]::NewLine) | Should Match 'up to date'
        ($secondOutput -join [Environment]::NewLine) | Should Not Match 'remediation commit created'
    }

    # Scenario: Two linked worktrees on different branches both inherit a tracked AGENTS.md from their branch history.
    # Purpose: Remediate each branch independently under the shared operation lock without moving or rewriting the other worktree.
    It 'InterT115_remediates_different_worktree_branches_without_cross_branch_damage' {
        # Given
        Set-TestText -Path (Join-Path $targetRoot 'AGENTS.md') -Value '# Shared tracked Agent fixture'
        Invoke-TestGit -Repository $targetRoot -Arguments @('add','--','AGENTS.md') | Out-Null
        Invoke-TestGit -Repository $targetRoot -Arguments @('commit','--quiet','-m','multi-worktree fixture') | Out-Null
        $otherWorktree = Join-Path $TestDrive 'other-remediation-worktree'
        Invoke-TestGit -Repository $targetRoot -Arguments @('worktree','add','--quiet','-b','remediation-other',$otherWorktree,'HEAD') | Out-Null
        $otherHeadBefore = (Invoke-TestGit -Repository $otherWorktree -Arguments @('rev-parse','HEAD') | Select-Object -First 1).Trim()

        try {
            # When
            Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot | Out-Null
            $firstWorktreeHead = (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','HEAD') | Select-Object -First 1).Trim()

            # Then
            (Invoke-TestGit -Repository $otherWorktree -Arguments @('rev-parse','HEAD')) | Should Be $otherHeadBefore
            (@(Invoke-TestGit -Repository $otherWorktree -Arguments @('ls-files','--','AGENTS.md')) -join '') | Should Be 'AGENTS.md'

            # When
            Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $otherWorktree | Out-Null

            # Then
            (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','HEAD')) | Should Be $firstWorktreeHead
            (@(Invoke-TestGit -Repository $otherWorktree -Arguments @('ls-files','--','AGENTS.md')) -join '') | Should BeNullOrEmpty
            (Invoke-TestGit -Repository $otherWorktree -Arguments @('log','-1','--pretty=%s')) | Should Be 'chore: stop tracking local AI instructions'
            (Get-Content -Raw -LiteralPath (Join-Path $otherWorktree 'AGENTS.md')).Trim() | Should Be '# Codex English Base'
        }
        finally {
            Invoke-TestGit -Repository $targetRoot -Arguments @('worktree','remove',$otherWorktree) | Out-Null
        }
    }

    # Scenario: A tracked legacy manifest claims a tracked production file outside every reserved Agent artifact path.
    # Purpose: Fail closed before backup, index, HEAD, exclude, or runtime mutation instead of expanding remediation scope.
    It 'InterT116_rejects_a_tracked_manifest_target_outside_reserved_Agent_paths' {
        # Given
        Set-TestText -Path (Join-Path $targetRoot 'production.txt') -Value 'production bytes'
        $manifestPath = Join-Path $targetRoot $script:ManifestPath
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $manifestPath) | Out-Null
        $unsafeManifest = [ordered]@{
            schemaVersion=1
            sourceRepository='https://example.com/legacy-ai-instructions.git'
            sourceRef='legacy-pin'
            files=@([ordered]@{sourcePath='production.txt';targetPath='production.txt';sha256=('a' * 64)})
        }
        [System.IO.File]::WriteAllText($manifestPath,(($unsafeManifest | ConvertTo-Json -Depth 10) + "`n"),(New-Object System.Text.UTF8Encoding($false)))
        Invoke-TestGit -Repository $targetRoot -Arguments @('add','--force','--','production.txt',$script:ManifestPath.Replace('\','/')) | Out-Null
        Invoke-TestGit -Repository $targetRoot -Arguments @('commit','--quiet','-m','unsafe manifest fixture') | Out-Null
        $headBefore = (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','HEAD') | Select-Object -First 1).Trim()
        $statusBefore = @(Invoke-TestGit -Repository $targetRoot -Arguments @('status','--porcelain=v2','--untracked-files=all')) -join "`n"
        $excludePath = Join-Path $targetRoot '.git\info\exclude'
        $excludeBefore = [System.IO.File]::ReadAllBytes($excludePath)

        # When
        $arguments = @('-NoProfile','-ExecutionPolicy','Bypass','-File',$script:BootstrapScript,'-SourceArchivePath',$sourceArchive,'-ConfigurationPath',$configurationPath,'-ProvenancePath',$script:TestProvenancePath,'-TargetRoot',$targetRoot)
        $output = & $script:TestPowerShellExecutable @arguments 2>&1
        $exitCode = $LASTEXITCODE

        # Then
        $exitCode | Should Not Be 0
        (ConvertTo-TestDiagnosticText -Output $output) | Should Match 'outside the reserved Agent artifact scope.*production\.txt'
        (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','HEAD')) | Should Be $headBefore
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('status','--porcelain=v2','--untracked-files=all')) -join "`n") | Should Be $statusBefore
        (Get-Content -Raw -LiteralPath (Join-Path $targetRoot 'production.txt')).Trim() | Should Be 'production bytes'
        [Convert]::ToBase64String([System.IO.File]::ReadAllBytes($excludePath)) | Should Be ([Convert]::ToBase64String($excludeBefore))
        Test-Path -LiteralPath (Join-Path $targetRoot 'AGENTS.md') | Should Be $false
    }

    # Scenario: A schema-v2 manifest labels the Codex base as a Skill without a matching flat Skill path.
    # Purpose: Reject malformed ownership evidence instead of silently adopting or rewriting it during bootstrap.
    It 'InterT74_rejects_a_schema_invalid_managed_manifest_before_mutation' {
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot
        $manifestPath = Join-Path $targetRoot $script:ManifestPath
        $manifest = Get-Content -Raw -Encoding UTF8 -LiteralPath $manifestPath | ConvertFrom-Json
        $manifest.files[0].artifactType = 'skill'
        $manifestJson = ($manifest | ConvertTo-Json -Depth 10).Replace("`r`n","`n") + "`n"
        [System.IO.File]::WriteAllText($manifestPath,$manifestJson,(New-Object System.Text.UTF8Encoding($false)))
        $agentBefore = Get-Content -Raw -LiteralPath (Join-Path $targetRoot 'AGENTS.md')

        $arguments = @('-NoProfile','-ExecutionPolicy','Bypass','-File',$script:BootstrapScript,'-SourceArchivePath',$sourceArchive,'-ConfigurationPath',$configurationPath,'-ProvenancePath',$script:TestProvenancePath,'-TargetRoot',$targetRoot)
        $output = & $script:TestPowerShellExecutable @arguments 2>&1

        $LASTEXITCODE | Should Not Be 0
        ($output -join [Environment]::NewLine) | Should Match 'Managed Skill.*must preserve the flat'
        (Get-Content -Raw -LiteralPath (Join-Path $targetRoot 'AGENTS.md')) | Should Be $agentBefore
        [string](Get-Content -Raw -Encoding UTF8 -LiteralPath $manifestPath | ConvertFrom-Json).files[0].artifactType | Should Be 'skill'
    }

    # Scenario: The target repository already carries a REPO managed manifest v4.
    # Purpose: Stop the legacy bootstrap before it rewrites ownership, exclusions, or managed content.
    It 'InterT74a_rejects_a_v4_managed_manifest_before_mutation' {
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot | Out-Null
        $manifestPath = Join-Path $targetRoot $script:ManifestPath
        $manifest = Get-Content -Raw -Encoding UTF8 -LiteralPath $manifestPath | ConvertFrom-Json
        $manifest.schemaVersion = 4
        Set-TestText -Path $manifestPath -Value (($manifest | ConvertTo-Json -Depth 10).Replace("`r`n","`n").TrimEnd())
        $excludePath = Join-Path $targetRoot '.git\info\exclude'
        $manifestBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes($manifestPath))
        $excludeBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes($excludePath))
        $agentBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $targetRoot 'AGENTS.md')))

        $arguments = @('-NoProfile','-ExecutionPolicy','Bypass','-File',$script:BootstrapScript,'-SourceArchivePath',$sourceArchive,'-ConfigurationPath',$configurationPath,'-ProvenancePath',$script:TestProvenancePath,'-TargetRoot',$targetRoot)
        $output = & $script:TestPowerShellExecutable @arguments 2>&1

        $LASTEXITCODE | Should Not Be 0
        ($output -join [Environment]::NewLine) | Should Match 'live worktree already contains REPO managed manifest v4.*ai-instructions-refusal-code=downgrade-refused'
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($manifestPath)) | Should Be $manifestBefore
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($excludePath)) | Should Be $excludeBefore
        [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $targetRoot 'AGENTS.md'))) | Should Be $agentBefore
    }

    # Scenario: A prior canonical v3 manifest retains a locally customized Skill while the bootstrap source still uses the legacy archive layout.
    # Purpose: Preserve v3 provenance during reconciliation so the next run can validate and reuse the customized entry.
    It 'InterT117_preserves_a_v3_manifest_when_a_customized_Skill_is_retained' {
        $sourceSkillPath = Join-Path $sourceRoot '.agents\skills\existing-skill'
        New-Item -ItemType Directory -Force -Path (Join-Path $sourceSkillPath 'references') | Out-Null
        Set-TestText -Path (Join-Path $sourceSkillPath 'SKILL.md') -Value '# Shared skill'
        Set-TestText -Path (Join-Path $sourceSkillPath 'references\shared.md') -Value '# Shared reference'
        Compress-TestSource -SourceRoot $sourceRoot -ArchivePath $sourceArchive

        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot | Out-Null
        Install-TestHistoricalRepoSkills -SourceRoot $sourceRoot -TargetRoot $targetRoot
        $manifestPath = Join-Path $targetRoot $script:ManifestPath
        $manifest = Get-Content -Raw -Encoding UTF8 -LiteralPath $manifestPath | ConvertFrom-Json
        $manifest.schemaVersion = 3
        foreach ($entry in @($manifest.files | Where-Object artifactType -eq 'skill')) {
            $entry.sourcePath = ([string]$entry.sourcePath).Replace('.agents/skills/existing-skill/','skills/existing-skill/')
        }
        $manifestJson = ($manifest | ConvertTo-Json -Depth 10).Replace("`r`n","`n") + "`n"
        [System.IO.File]::WriteAllText($manifestPath,$manifestJson,(New-Object System.Text.UTF8Encoding($false)))
        Set-TestText -Path (Join-Path $targetRoot '.agents\skills\existing-skill\SKILL.md') -Value '# Customized skill'

        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot | Out-Null

        $updated = Get-Content -Raw -Encoding UTF8 -LiteralPath $manifestPath | ConvertFrom-Json
        $updated.schemaVersion | Should Be 3
        $skillEntry = @($updated.files | Where-Object targetPath -eq '.agents/skills/existing-skill/SKILL.md')[0]
        $skillEntry.sourcePath | Should Be 'skills/existing-skill/SKILL.md'
        (Get-Content -Raw -LiteralPath (Join-Path $targetRoot '.agents\skills\existing-skill\SKILL.md')).Trim() | Should Be '# Customized skill'

        { Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot | Out-Null } | Should Not Throw
        (Get-Content -Raw -Encoding UTF8 -LiteralPath $manifestPath | ConvertFrom-Json).schemaVersion | Should Be 3
        Test-Path -LiteralPath (Join-Path $targetRoot 'CLAUDE.md') | Should Be $false
        Test-Path -LiteralPath (Join-Path $targetRoot '.claude') | Should Be $false
    }

    # Scenario: A previously materialized read-only rule remains byte-identical when the immutable source removes it.
    # Purpose: Remove obsolete manifest-owned content through the same handle without treating a read-only attribute as byte customization.
    It 'InterT79_removes_an_unchanged_managed_rule_deleted_from_the_source' {
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot

        $sourceRulePath = Join-Path $sourceRoot '.codex\AI-Rules\CodeReview.en.md'
        Set-TestText -Path $sourceRulePath -Value '# Codex English Code Review'
        Compress-TestSource -SourceRoot $sourceRoot -ArchivePath $sourceArchive
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot

        $targetRulePath = Join-Path $targetRoot '.codex\AI-Rules\CodeReview.en.md'
        Test-Path -LiteralPath $targetRulePath | Should Be $true
        (Get-Item -Force -LiteralPath $targetRulePath).IsReadOnly = $true

        Remove-Item -LiteralPath $sourceRulePath
        Compress-TestSource -SourceRoot $sourceRoot -ArchivePath $sourceArchive
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot

        Test-Path -LiteralPath $targetRulePath | Should Be $false
        (Invoke-TestGit -Repository $targetRoot -Arguments @('log','-1','--pretty=%s')) | Should Be 'initial commit'
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('status','--porcelain')) -join '') | Should BeNullOrEmpty
    }

    # Scenario: An exact-hash managed file is read-only when its immutable source bytes change.
    # Purpose: Update through a handle-bound write transaction and restore the caller's read-only attribute afterward.
    It 'InterT104_updates_exact_hash_read_only_managed_bytes_and_restores_the_attribute' {
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot
        $targetAgentPath = Join-Path $targetRoot 'AGENTS.md'
        (Get-Item -Force -LiteralPath $targetAgentPath).IsReadOnly = $true
        Set-TestText -Path (Join-Path $sourceRoot '.codex\AGENTS.en.md') -Value '# Codex English Base v2'
        Compress-TestSource -SourceRoot $sourceRoot -ArchivePath $sourceArchive

        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot

        (Get-Content -Raw -LiteralPath $targetAgentPath).Trim() | Should Be '# Codex English Base v2'
        (Get-Item -Force -LiteralPath $targetAgentPath).IsReadOnly | Should Be $true
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('status','--porcelain')) -join '') | Should BeNullOrEmpty
    }

    # Scenario: A second process tries to write after the atomic delete primitive has verified bytes and still holds its handle.
    # Purpose: Prove the production primitive denies writers until the same handle has received delete disposition.
    # Windows-only: the assertion requires a Windows sharing violation while delete disposition is held on one native handle.
    It 'InterT103_blocks_a_concurrent_writer_inside_the_atomic_managed_file_delete_boundary' -Skip:(-not $script:IsWindowsHost) {
        $definitionRoot = Join-Path $TestDrive 'definition-source'
        New-TestRepository -Path $definitionRoot
        New-Item -ItemType Directory -Force -Path (Join-Path $definitionRoot '.codex'),(Join-Path $definitionRoot '.github') | Out-Null
        Set-TestText -Path (Join-Path $definitionRoot '.codex\AGENTS.en.md') -Value '# Definition source'
        Set-TestText -Path (Join-Path $definitionRoot '.github\copilot-instructions.en.md') -Value '# Definition source'
        $probePath = Join-Path $TestDrive 'atomic-delete-probe.md'
        Set-TestText -Path $probePath -Value '# managed bytes'
        $writerPath = Join-Path $TestDrive 'concurrent-target-writer.ps1'
        $wrapperPath = Join-Path $TestDrive 'atomic-delete-probe.ps1'
        $writerResultPath = Join-Path $TestDrive 'concurrent-target-writer-result.txt'
        Set-TestText -Path $writerPath -Value @'
param([Parameter(Mandatory = $true)][string] $TargetPath)
$ErrorActionPreference = 'Stop'
try {
    [System.IO.File]::WriteAllText($TargetPath,"# concurrent user edit`n",(New-Object System.Text.UTF8Encoding($false)))
    exit 0
}
catch {
    $writerException = $_.Exception
    while ($null -ne $writerException.InnerException) {
        $writerException = $writerException.InnerException
    }
    $win32Error = ([int]$writerException.HResult -band 0xffff)
    if ($writerException -isnot [System.IO.IOException] -or $win32Error -ne 32) {
        [Console]::Error.WriteLine(('writer-error-kind=unexpected;type={0};win32={1}' -f $writerException.GetType().FullName,$win32Error))
        exit 24
    }
    [Console]::Error.WriteLine('writer-error-kind=sharing-violation')
    exit 23
}
'@
        Set-TestText -Path $wrapperPath -Value @'
param(
    [Parameter(Mandatory = $true)][string] $BootstrapScript,
    [Parameter(Mandatory = $true)][string] $SourceArchivePath,
    [Parameter(Mandatory = $true)][string] $ConfigurationPath,
    [Parameter(Mandatory = $true)][string] $ProvenancePath,
    [Parameter(Mandatory = $true)][string] $DefinitionRoot,
    [Parameter(Mandatory = $true)][string] $WriterScript,
    [Parameter(Mandatory = $true)][string] $ProbePath,
    [Parameter(Mandatory = $true)][string] $WriterResultPath,
    [Parameter(Mandatory = $true)][string] $TestPowerShell
)
. $BootstrapScript -SourceArchivePath $SourceArchivePath -ConfigurationPath $ConfigurationPath `
    -ProvenancePath $ProvenancePath -TargetRoot $DefinitionRoot | Out-Null
$expectedBytes = [System.IO.File]::ReadAllBytes($ProbePath)
$stream = Open-TargetMutationAtomicDeleteStream -TargetRoot (Split-Path -Parent $ProbePath) `
    -TargetPath $ProbePath -RelativePath 'atomic-delete-probe.md' `
    -Operation 'Atomic delete test'
try {
    $currentBytes = Read-TargetMutationStreamBytes -Stream $stream
    if (-not (Test-TargetMutationBytesEqual -Left $currentBytes -Right $expectedBytes)) {
        throw 'Atomic delete test fixture changed before the writer probe.'
    }
    $previousErrorActionPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $writerOutput = & $TestPowerShell -NoProfile -ExecutionPolicy Bypass -File $WriterScript -TargetPath $ProbePath 2>&1
        $writerExitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }
    $result = "$writerExitCode`n$($writerOutput -join [Environment]::NewLine)"
    [System.IO.File]::WriteAllText($WriterResultPath,$result,(New-Object System.Text.UTF8Encoding($false)))
    Set-TargetMutationDeleteDisposition -Handle $stream.SafeFileHandle
}
finally {
    $stream.Dispose()
}
'@

        $arguments = @(
            '-NoProfile','-ExecutionPolicy','Bypass','-File',$wrapperPath,
            '-BootstrapScript',(Resolve-Path -LiteralPath $script:BootstrapScript).Path,
            '-SourceArchivePath',$sourceArchive,
            '-ConfigurationPath',$configurationPath,
            '-ProvenancePath',$script:TestProvenancePath,
            '-DefinitionRoot',$definitionRoot,
            '-WriterScript',$writerPath,
            '-ProbePath',$probePath,
            '-WriterResultPath',$writerResultPath,
            '-TestPowerShell',$script:TestPowerShellExecutable
        )
        $output = & $script:TestPowerShellExecutable @arguments 2>&1
        $exitCode = $LASTEXITCODE

        if ($exitCode -ne 0) {
            throw "Atomic delete probe failed with exit code $exitCode`: $($output -join [Environment]::NewLine)"
        }
        Test-Path -LiteralPath $writerResultPath -PathType Leaf | Should Be $true
        (Get-Content -Raw -LiteralPath $writerResultPath) |
            Should Match '(?s)^23\r?\n.*writer-error-kind=sharing-violation'
        Test-Path -LiteralPath $probePath | Should Be $false
    }

    # Scenario: A validated managed parent is replaced by a junction before the native delete handle opens.
    # Purpose: Bind final-path confinement to the actual delete handle so a stale path precheck cannot authorize an outside file.
    # Windows-only: the fixture swaps an NTFS junction at the Windows handle-bound delete boundary.
    It 'InterT105_rejects_a_parent_junction_swap_at_the_handle_bound_delete_boundary' -Skip:(-not $script:IsWindowsHost) {
        $definitionRoot = Join-Path $TestDrive 'junction-definition-source'
        New-TestRepository -Path $definitionRoot
        New-Item -ItemType Directory -Force -Path (Join-Path $definitionRoot '.codex'),(Join-Path $definitionRoot '.github') | Out-Null
        Set-TestText -Path (Join-Path $definitionRoot '.codex\AGENTS.en.md') -Value '# Definition source'
        Set-TestText -Path (Join-Path $definitionRoot '.github\copilot-instructions.en.md') -Value '# Definition source'
        $probeRoot = Join-Path $TestDrive 'handle-bound-root'
        $managedParent = Join-Path $probeRoot 'managed'
        $savedParent = Join-Path $probeRoot 'managed-original'
        $outsideRoot = Join-Path $TestDrive 'handle-bound-outside'
        New-Item -ItemType Directory -Force -Path $managedParent,$outsideRoot | Out-Null
        Set-TestText -Path (Join-Path $managedParent 'victim.md') -Value '# identical managed bytes'
        Set-TestText -Path (Join-Path $outsideRoot 'victim.md') -Value '# identical managed bytes'
        $wrapperPath = Join-Path $TestDrive 'handle-bound-junction-probe.ps1'
        $resultPath = Join-Path $TestDrive 'handle-bound-junction-result.txt'
        Set-TestText -Path $wrapperPath -Value @'
param(
    [Parameter(Mandatory = $true)][string] $BootstrapScript,
    [Parameter(Mandatory = $true)][string] $SourceArchivePath,
    [Parameter(Mandatory = $true)][string] $ConfigurationPath,
    [Parameter(Mandatory = $true)][string] $ProvenancePath,
    [Parameter(Mandatory = $true)][string] $DefinitionRoot,
    [Parameter(Mandatory = $true)][string] $ProbeRoot,
    [Parameter(Mandatory = $true)][string] $ManagedParent,
    [Parameter(Mandatory = $true)][string] $SavedParent,
    [Parameter(Mandatory = $true)][string] $OutsideRoot,
    [Parameter(Mandatory = $true)][string] $ResultPath
)
. $BootstrapScript -SourceArchivePath $SourceArchivePath -ConfigurationPath $ConfigurationPath `
    -ProvenancePath $ProvenancePath -TargetRoot $DefinitionRoot | Out-Null
$targetPath = Join-Path $ManagedParent 'victim.md'
Assert-ManagedPathDoesNotCrossReparsePoint -Root $ProbeRoot -Path $targetPath -Context 'stale path precheck'
Move-Item -LiteralPath $ManagedParent -Destination $SavedParent
New-Item -ItemType Junction -Path $ManagedParent -Target $OutsideRoot | Out-Null
try {
    $stream = Open-TargetMutationAtomicDeleteStream -TargetRoot $ProbeRoot -TargetPath $targetPath `
        -RelativePath 'managed/victim.md' -Operation 'Handle-bound junction probe'
    try { Set-TargetMutationDeleteDisposition -Handle $stream.SafeFileHandle }
    finally { $stream.Dispose() }
    $result = 'unexpectedly-opened-and-deleted'
}
catch {
    $result = $_.Exception.Message
}
[System.IO.File]::WriteAllText($ResultPath,$result,(New-Object System.Text.UTF8Encoding($false)))
'@

        $arguments = @(
            '-NoProfile','-ExecutionPolicy','Bypass','-File',$wrapperPath,
            '-BootstrapScript',(Resolve-Path -LiteralPath $script:BootstrapScript).Path,
            '-SourceArchivePath',$sourceArchive,
            '-ConfigurationPath',$configurationPath,
            '-ProvenancePath',$script:TestProvenancePath,
            '-DefinitionRoot',$definitionRoot,
            '-ProbeRoot',$probeRoot,
            '-ManagedParent',$managedParent,
            '-SavedParent',$savedParent,
            '-OutsideRoot',$outsideRoot,
            '-ResultPath',$resultPath
        )
        $output = & $script:TestPowerShellExecutable @arguments 2>&1
        $exitCode = $LASTEXITCODE

        if ($exitCode -ne 0) {
            throw "Handle-bound junction probe failed with exit code $exitCode`: $($output -join [Environment]::NewLine)"
        }
        (Get-Content -Raw -LiteralPath $resultPath) | Should Match 'resolved outside the expected target-root path'
        Test-Path -LiteralPath (Join-Path $outsideRoot 'victim.md') -PathType Leaf | Should Be $true
        Test-Path -LiteralPath (Join-Path $savedParent 'victim.md') -PathType Leaf | Should Be $true
    }

    # Scenario: A managed path is a hard-link alias of a file outside the target root when bootstrap tries to update it.
    # Purpose: Treat non-exclusive file ownership as ambiguous and preserve every alias before any managed bytes change.
    It 'InterT106_rejects_a_hard_linked_managed_file_before_mutation' {
        $definitionRoot = Join-Path $TestDrive 'hard-link-definition-source'
        New-TestRepository -Path $definitionRoot
        New-Item -ItemType Directory -Force -Path (Join-Path $definitionRoot '.codex'),(Join-Path $definitionRoot '.github') | Out-Null
        Set-TestText -Path (Join-Path $definitionRoot '.codex\AGENTS.en.md') -Value '# Definition source'
        Set-TestText -Path (Join-Path $definitionRoot '.github\copilot-instructions.en.md') -Value '# Definition source'
        $probeRoot = Join-Path $TestDrive 'hard-link-target'
        New-TestRepository -Path $probeRoot
        $managedParent = Join-Path $probeRoot 'managed'
        $outsidePath = Join-Path $TestDrive 'hard-link-outside.md'
        $backupRoot = Join-Path $TestDrive 'hard-link-backup'
        New-Item -ItemType Directory -Force -Path $managedParent | Out-Null
        Set-TestText -Path $outsidePath -Value '# original outside bytes'
        $managedPath = Join-Path $managedParent 'victim.md'
        New-Item -ItemType HardLink -Path $managedPath -Target $outsidePath | Out-Null
        $wrapperPath = Join-Path $TestDrive 'hard-link-mutation-probe.ps1'
        $resultPath = Join-Path $TestDrive 'hard-link-mutation-result.txt'
        Set-TestText -Path $wrapperPath -Value @'
param(
    [Parameter(Mandatory = $true)][string] $BootstrapScript,
    [Parameter(Mandatory = $true)][string] $SourceArchivePath,
    [Parameter(Mandatory = $true)][string] $ConfigurationPath,
    [Parameter(Mandatory = $true)][string] $ProvenancePath,
    [Parameter(Mandatory = $true)][string] $DefinitionRoot,
    [Parameter(Mandatory = $true)][string] $ProbeRoot,
    [Parameter(Mandatory = $true)][string] $BackupRoot,
    [Parameter(Mandatory = $true)][string] $ResultPath
)
. $BootstrapScript -SourceArchivePath $SourceArchivePath -ConfigurationPath $ConfigurationPath `
    -ProvenancePath $ProvenancePath -TargetRoot $DefinitionRoot | Out-Null
$context = New-ProjectPublicationContext -Repository $ProbeRoot
$script:ProjectPublicationContext = $context
try {
    Set-ProjectPublicationFileBytes -RelativePath 'managed/victim.md' `
        -Bytes ((New-Object System.Text.UTF8Encoding($false)).GetBytes('# changed managed bytes'))
    $context.RepositoryIndexLock = Open-RepositoryIndexTransactionLock -Repository $ProbeRoot
    Start-RepositoryInstallTransaction -Context $context
    $result = 'unexpectedly-mutated'
}
catch {
    $result = $_.Exception.Message
    if ($context.Durable) {
        try { Invoke-RepositoryTransactionRollback -Context $context }
        catch { $result += ' | rollback: ' + $_.Exception.Message }
    }
}
finally {
    Close-RepositoryIndexTransactionLock -Lock $context.RepositoryIndexLock
    $script:ProjectPublicationContext = $null
}
[System.IO.File]::WriteAllText($ResultPath,$result,(New-Object System.Text.UTF8Encoding($false)))
'@

        $arguments = @(
            '-NoProfile','-ExecutionPolicy','Bypass','-File',$wrapperPath,
            '-BootstrapScript',(Resolve-Path -LiteralPath $script:BootstrapScript).Path,
            '-SourceArchivePath',$sourceArchive,
            '-ConfigurationPath',$configurationPath,
            '-ProvenancePath',$script:TestProvenancePath,
            '-DefinitionRoot',$definitionRoot,
            '-ProbeRoot',$probeRoot,
            '-BackupRoot',$backupRoot,
            '-ResultPath',$resultPath
        )
        $output = & $script:TestPowerShellExecutable @arguments 2>&1

        $LASTEXITCODE | Should Be 0
        (Get-Content -Raw -LiteralPath $resultPath) | Should Match 'hard link|multiple file-system links|exclusive ownership|regular file with exactly one link'
        (Get-Content -Raw -LiteralPath $outsidePath).Trim() | Should Be '# original outside bytes'
        (Get-Content -Raw -LiteralPath $managedPath).Trim() | Should Be '# original outside bytes'
    }

    # Scenario: A validated parent is replaced by a junction immediately before bootstrap creates a new managed file.
    # Purpose: Bind creation to guarded parent handles so a stale path check cannot create or write outside the target root.
    # Windows-only: the fixture swaps an NTFS junction at the Windows handle-bound create boundary.
    It 'InterT107_rejects_a_parent_junction_swap_at_the_handle_bound_create_boundary' -Skip:(-not $script:IsWindowsHost) {
        $definitionRoot = Join-Path $TestDrive 'create-definition-source'
        New-TestRepository -Path $definitionRoot
        New-Item -ItemType Directory -Force -Path (Join-Path $definitionRoot '.codex'),(Join-Path $definitionRoot '.github') | Out-Null
        Set-TestText -Path (Join-Path $definitionRoot '.codex\AGENTS.en.md') -Value '# Definition source'
        Set-TestText -Path (Join-Path $definitionRoot '.github\copilot-instructions.en.md') -Value '# Definition source'
        $probeRoot = Join-Path $TestDrive 'create-bound-root'
        New-TestRepository -Path $probeRoot
        $managedParent = Join-Path $probeRoot 'managed'
        $savedParent = Join-Path $probeRoot 'managed-original'
        $outsideRoot = Join-Path $TestDrive 'create-bound-outside'
        $backupRoot = Join-Path $TestDrive 'create-bound-backup'
        New-Item -ItemType Directory -Force -Path $managedParent,$outsideRoot | Out-Null
        $wrapperPath = Join-Path $TestDrive 'create-bound-junction-probe.ps1'
        $resultPath = Join-Path $TestDrive 'create-bound-junction-result.txt'
        $hookRuntimeRoot = Join-Path $TestDrive 'create-bound-runtime'
        New-Item -ItemType Directory -Path $hookRuntimeRoot | Out-Null
        Copy-Item -LiteralPath (Split-Path -Parent $script:BootstrapScript) -Destination $hookRuntimeRoot -Recurse
        $hookBootstrapPath = Join-Path $hookRuntimeRoot 'scripts\bootstrap-ai-instructions.ps1'
        $hookBootstrapText = [IO.File]::ReadAllText($hookBootstrapPath)
        $hookMarker = 'Publish-PlatformFile @p|Out-Null'
        $hookIndex = $hookBootstrapText.IndexOf($hookMarker,[StringComparison]::Ordinal)
        if ($hookIndex -lt 0) { throw 'Could not locate the managed-file publication boundary.' }
        $hookInjection = @'
if([string]$leaf-ceq'new.md'){
    try{
        Move-Item -LiteralPath $global:CreateProbeParent -Destination $global:CreateProbeSavedParent
        New-Item -ItemType Junction -Path $global:CreateProbeParent -Target $global:CreateProbeOutside|Out-Null
        $global:CreateProbeInjectionResult='swapped'
    }catch{$global:CreateProbeInjectionResult=$_.Exception.Message}
}
'@ + $hookMarker
        $hookBootstrapText = $hookBootstrapText.Remove($hookIndex,$hookMarker.Length).Insert($hookIndex,$hookInjection)
        [IO.File]::WriteAllText($hookBootstrapPath,$hookBootstrapText,[Text.UTF8Encoding]::new($false))
        Set-TestText -Path $wrapperPath -Value @'
param(
    [Parameter(Mandatory = $true)][string] $BootstrapScript,
    [Parameter(Mandatory = $true)][string] $SourceArchivePath,
    [Parameter(Mandatory = $true)][string] $ConfigurationPath,
    [Parameter(Mandatory = $true)][string] $ProvenancePath,
    [Parameter(Mandatory = $true)][string] $DefinitionRoot,
    [Parameter(Mandatory = $true)][string] $ProbeRoot,
    [Parameter(Mandatory = $true)][string] $ManagedParent,
    [Parameter(Mandatory = $true)][string] $SavedParent,
    [Parameter(Mandatory = $true)][string] $OutsideRoot,
    [Parameter(Mandatory = $true)][string] $BackupRoot,
    [Parameter(Mandatory = $true)][string] $ResultPath
)
. $BootstrapScript -SourceArchivePath $SourceArchivePath -ConfigurationPath $ConfigurationPath `
    -ProvenancePath $ProvenancePath -TargetRoot $DefinitionRoot | Out-Null
$global:CreateProbeParent = $ManagedParent
$global:CreateProbeSavedParent = $SavedParent
$global:CreateProbeOutside = $OutsideRoot
$global:CreateProbeInjectionResult = 'not-attempted'
try {
    $context = New-ProjectPublicationContext -Repository $ProbeRoot
    $script:ProjectPublicationContext = $context
    try {
        Set-ProjectPublicationFileBytes -RelativePath 'managed/new.md' `
            -Bytes ((New-Object System.Text.UTF8Encoding($false)).GetBytes('# managed create'))
        $context.RepositoryIndexLock = Open-RepositoryIndexTransactionLock -Repository $ProbeRoot
        Start-RepositoryInstallTransaction -Context $context
        $productResult = 'success'
    }
    catch {
        $productResult = $_.Exception.Message
        if ($context.Durable) {
            try { Invoke-RepositoryTransactionRollback -Context $context }
            catch { $productResult += ' | rollback: ' + $_.Exception.Message }
        }
    }
    finally {
        Close-RepositoryIndexTransactionLock -Lock $context.RepositoryIndexLock
        $script:ProjectPublicationContext = $null
    }
}
finally {
    $parentIsJunction = $false
    if(Test-Path -LiteralPath $ManagedParent){$parentIsJunction=((Get-Item -Force -LiteralPath $ManagedParent).Attributes-band[IO.FileAttributes]::ReparsePoint)-ne0}
    $result=[pscustomobject][ordered]@{injection=[string]$global:CreateProbeInjectionResult;product=[string]$productResult;parentIsJunction=$parentIsJunction}
    Remove-Variable -Name CreateProbeParent,CreateProbeSavedParent,CreateProbeOutside,CreateProbeInjectionResult -Scope Global -ErrorAction SilentlyContinue
}
[System.IO.File]::WriteAllText($ResultPath,($result|ConvertTo-Json -Compress),(New-Object System.Text.UTF8Encoding($false)))
'@

        $arguments = @(
            '-NoProfile','-ExecutionPolicy','Bypass','-File',$wrapperPath,
            '-BootstrapScript',$hookBootstrapPath,
            '-SourceArchivePath',$sourceArchive,
            '-ConfigurationPath',$configurationPath,
            '-ProvenancePath',$script:TestProvenancePath,
            '-DefinitionRoot',$definitionRoot,
            '-ProbeRoot',$probeRoot,
            '-ManagedParent',$managedParent,
            '-SavedParent',$savedParent,
            '-OutsideRoot',$outsideRoot,
            '-BackupRoot',$backupRoot,
            '-ResultPath',$resultPath
        )
        $output = & $script:TestPowerShellExecutable @arguments 2>&1

        $LASTEXITCODE | Should Be 0
        $result=Get-Content -Raw -LiteralPath $resultPath|ConvertFrom-Json
        [string]$result.injection | Should Match 'swapped|sharing violation|being used by another process|lease'
        if([string]$result.injection-ceq'swapped'){
            [string]$result.product | Should Match 'reparse point|outside the expected target-root path|changed concurrently'
        }else{
            [bool]$result.parentIsJunction | Should Be $false
            [string]$result.product | Should Match '^success$|reparse point|outside the expected target-root path|changed concurrently'
        }
        Test-Path -LiteralPath (Join-Path $outsideRoot 'new.md') | Should Be $false
        Test-Path -LiteralPath (Join-Path $savedParent 'new.md') | Should Be $false
    }

    # Scenario: Another process creates a previously missing parent directory after snapshot but before managed creation.
    # Purpose: Roll back only directories positively created by this transaction and preserve externally owned empty directories.
    It 'InterT108_preserves_an_externally_created_parent_directory_during_rollback' {
        $definitionRoot = Join-Path $TestDrive 'directory-definition-source'
        New-TestRepository -Path $definitionRoot
        New-Item -ItemType Directory -Force -Path (Join-Path $definitionRoot '.codex'),(Join-Path $definitionRoot '.github') | Out-Null
        Set-TestText -Path (Join-Path $definitionRoot '.codex\AGENTS.en.md') -Value '# Definition source'
        Set-TestText -Path (Join-Path $definitionRoot '.github\copilot-instructions.en.md') -Value '# Definition source'
        $probeRoot = Join-Path $TestDrive 'directory-ownership-root'
        $backupRoot = Join-Path $TestDrive 'directory-ownership-backup'
        New-TestRepository -Path $probeRoot
        $wrapperPath = Join-Path $TestDrive 'directory-ownership-probe.ps1'
        $resultPath = Join-Path $TestDrive 'directory-ownership-result.txt'
        Set-TestText -Path $wrapperPath -Value @'
param(
    [Parameter(Mandatory = $true)][string] $BootstrapScript,
    [Parameter(Mandatory = $true)][string] $SourceArchivePath,
    [Parameter(Mandatory = $true)][string] $ConfigurationPath,
    [Parameter(Mandatory = $true)][string] $ProvenancePath,
    [Parameter(Mandatory = $true)][string] $DefinitionRoot,
    [Parameter(Mandatory = $true)][string] $ProbeRoot,
    [Parameter(Mandatory = $true)][string] $BackupRoot,
    [Parameter(Mandatory = $true)][string] $ResultPath
)
. $BootstrapScript -SourceArchivePath $SourceArchivePath -ConfigurationPath $ConfigurationPath `
    -ProvenancePath $ProvenancePath -TargetRoot $DefinitionRoot | Out-Null
$context = New-ProjectPublicationContext -Repository $ProbeRoot
$script:ProjectPublicationContext = $context
Set-ProjectPublicationFileBytes -RelativePath 'managed/new.md' `
    -Bytes ((New-Object System.Text.UTF8Encoding($false)).GetBytes('# transaction bytes'))
$externalDirectory = Join-Path $ProbeRoot 'managed'
New-Item -ItemType Directory -Path $externalDirectory | Out-Null
try {
    $context.RepositoryIndexLock = Open-RepositoryIndexTransactionLock -Repository $ProbeRoot
    Start-RepositoryInstallTransaction -Context $context
    Invoke-RepositoryTransactionRollback -Context $context
}
finally {
    Close-RepositoryIndexTransactionLock -Lock $context.RepositoryIndexLock
    $script:ProjectPublicationContext = $null
}
$result = if (Test-Path -LiteralPath $externalDirectory -PathType Container) { 'preserved' } else { 'removed' }
[System.IO.File]::WriteAllText($ResultPath,$result,(New-Object System.Text.UTF8Encoding($false)))
'@

        $arguments = @(
            '-NoProfile','-ExecutionPolicy','Bypass','-File',$wrapperPath,
            '-BootstrapScript',(Resolve-Path -LiteralPath $script:BootstrapScript).Path,
            '-SourceArchivePath',$sourceArchive,
            '-ConfigurationPath',$configurationPath,
            '-ProvenancePath',$script:TestProvenancePath,
            '-DefinitionRoot',$definitionRoot,
            '-ProbeRoot',$probeRoot,
            '-BackupRoot',$backupRoot,
            '-ResultPath',$resultPath
        )
        $output = & $script:TestPowerShellExecutable @arguments 2>&1

        $LASTEXITCODE | Should Be 0
        (Get-Content -Raw -LiteralPath $resultPath) | Should Be 'preserved'
        Test-Path -LiteralPath (Join-Path $probeRoot 'managed\new.md') | Should Be $false
    }

    # Scenario: Codex fan-out is ineligible, so the managed manifest is the transaction's only reason to create .codex.
    # Purpose: Route manifest-parent creation through the handle-bound transaction and remove it after finalization rollback.
    It 'InterT109_rolls_back_the_transaction_created_manifest_parent_when_Codex_fan_out_is_ineligible' {
        Set-TestText -Path (Join-Path $targetRoot 'AGENTS.md') -Value '# Project-owned Codex instructions'
        $wrapperRoot = Join-Path $TestDrive 'manifest-parent-rollback-wrapper'
        New-Item -ItemType Directory -Force -Path $wrapperRoot | Out-Null
        $realGit = (Get-Command git -CommandType Application | Select-Object -First 1).Source.Replace("'","''")
        $gitWrapperPath = New-TestGitWrapper -Root $wrapperRoot -ScriptBody @"
`$query = `$GitArguments -join ' '
if (`$query -like '*stash list*') { exit 109 }
& '$realGit' @GitArguments
exit `$LASTEXITCODE
"@
        $excludePath = Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','--git-path','info/exclude')
        if (-not [System.IO.Path]::IsPathRooted($excludePath)) { $excludePath = Join-Path $targetRoot $excludePath }
        $excludeBytesBefore = [System.IO.File]::ReadAllBytes($excludePath)
        $headBefore = Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','HEAD')
        $statusBefore = @(Invoke-TestGit -Repository $targetRoot -Arguments @('status','--porcelain','--untracked-files=all')) -join "`n"

        $arguments = @(
            '-NoProfile','-ExecutionPolicy','Bypass','-File',$script:BootstrapScript,
            '-SourceArchivePath',$sourceArchive,
            '-ConfigurationPath',$configurationPath,
            '-ProvenancePath',$script:TestProvenancePath,
            '-TargetRoot',$targetRoot,
            '-GitExecutable',$gitWrapperPath
        )
        $output = & $script:TestPowerShellExecutable @arguments 2>&1
        $exitCode = $LASTEXITCODE

        $exitCode | Should Not Be 0
        ($output -join [Environment]::NewLine) | Should Match 'stash list'
        (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','HEAD')) | Should Be $headBefore
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('status','--porcelain','--untracked-files=all')) -join "`n") | Should Be $statusBefore
        (Get-Content -Raw -LiteralPath (Join-Path $targetRoot 'AGENTS.md')).Trim() | Should Be '# Project-owned Codex instructions'
        Test-Path -LiteralPath (Join-Path $targetRoot '.codex') | Should Be $false
        Test-Path -LiteralPath (Join-Path $targetRoot '.github') | Should Be $false
        Test-Path -LiteralPath (Join-Path $targetRoot $script:ManifestPath) | Should Be $false
        [Convert]::ToBase64String([System.IO.File]::ReadAllBytes($excludePath)) | Should Be ([Convert]::ToBase64String($excludeBytesBefore))
    }

    # Scenario: A formerly managed rule is customized locally before the immutable source removes that rule.
    # Purpose: Preserve both the customized bytes and historical ownership evidence until the user resolves the customization.
    It 'InterT83_preserves_manifest_ownership_for_a_customized_rule_removed_from_source' {
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot
        $sourceRulePath = Join-Path $sourceRoot '.codex\AI-Rules\CodeReview.en.md'
        Set-TestText -Path $sourceRulePath -Value '# Codex English Code Review'
        Compress-TestSource -SourceRoot $sourceRoot -ArchivePath $sourceArchive
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot
        $targetRulePath = Join-Path $targetRoot '.codex\AI-Rules\CodeReview.en.md'
        Set-TestText -Path $targetRulePath -Value '# Project customized Code Review'

        Remove-Item -LiteralPath $sourceRulePath
        Compress-TestSource -SourceRoot $sourceRoot -ArchivePath $sourceArchive
        $output = Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot

        (Get-Content -Raw -LiteralPath $targetRulePath).Trim() | Should Be '# Project customized Code Review'
        $manifest = Get-Content -Raw -LiteralPath (Join-Path $targetRoot $script:ManifestPath) | ConvertFrom-Json
        @($manifest.files | Where-Object { $_.targetPath -ceq '.codex/AI-Rules/CodeReview.en.md' }).Count | Should Be 1
        ($output -join [Environment]::NewLine) | Should Match 'customized or unmanaged'
    }

    # Scenario: A broad Git cleanup removes every ignored managed artifact from an already bootstrapped repository.
    # Purpose: Re-materialize the complete immutable file set and recovery evidence after git clean -fdx.
    It 'InterT84_self_heals_the_complete_materialization_after_git_clean_fdx' {
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot
        $headBefore = (@(Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','HEAD')) -join '').Trim()

        Invoke-TestGit -Repository $targetRoot -Arguments @('clean','-fdx') | Out-Null
        Test-Path -LiteralPath (Join-Path $targetRoot 'AGENTS.md') | Should Be $false
        Test-Path -LiteralPath (Join-Path $targetRoot $script:ManifestPath) | Should Be $false

        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot

        (Get-Content -Raw -LiteralPath (Join-Path $targetRoot 'AGENTS.md')).Trim() | Should Be '# Codex English Base'
        $manifest = Get-Content -Raw -LiteralPath (Join-Path $targetRoot $script:ManifestPath) | ConvertFrom-Json
        @($manifest.files).Count | Should Be 4
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('status','--porcelain')) -join '') | Should BeNullOrEmpty
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','HEAD')) -join '').Trim() | Should Be $headBefore
        @(Invoke-TestGit -Repository $targetRoot -Arguments @('stash','list','--format=%gs') | Where-Object { $_ -match 'PersonalAgent$' }).Count | Should Be 1
    }

    # Scenario: A newly cloned product repository has no branch-independent personal runtime artifacts.
    # Purpose: Materialize the complete ignored artifact set in a fresh clone without changing its branch history or status.
    It 'InterT98_materializes_the_complete_artifact_set_in_a_new_clone' {
        $cloneRoot = Join-Path $TestDrive 'new-clone'
        Invoke-TestGit -Repository $TestDrive -Arguments @('clone','--quiet',$targetRoot,$cloneRoot) | Out-Null
        Invoke-TestGit -Repository $cloneRoot -Arguments @('config','user.name','Bootstrap Clone Test') | Out-Null
        Invoke-TestGit -Repository $cloneRoot -Arguments @('config','user.email','bootstrap-clone@example.test') | Out-Null
        $headBefore = (@(Invoke-TestGit -Repository $cloneRoot -Arguments @('rev-parse','HEAD')) -join '').Trim()

        Test-Path -LiteralPath (Join-Path $cloneRoot 'AGENTS.md') | Should Be $false
        Test-Path -LiteralPath (Join-Path $cloneRoot $script:ManifestPath) | Should Be $false

        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $cloneRoot

        (Get-Content -Raw -LiteralPath (Join-Path $cloneRoot 'AGENTS.md')).Trim() | Should Be '# Codex English Base'
        $manifest = Get-Content -Raw -LiteralPath (Join-Path $cloneRoot $script:ManifestPath) | ConvertFrom-Json
        @($manifest.files).Count | Should Be 4
        (@(Invoke-TestGit -Repository $cloneRoot -Arguments @('rev-parse','HEAD')) -join '').Trim() | Should Be $headBefore
        (@(Invoke-TestGit -Repository $cloneRoot -Arguments @('status','--porcelain')) -join '') | Should BeNullOrEmpty
        @(Invoke-TestGit -Repository $cloneRoot -Arguments @('stash','list','--format=%gs') | Where-Object { $_ -match 'PersonalAgent$' }).Count | Should Be 1
    }

    # Scenario: Git restore, reset --hard, and clean -fd run after branch-independent artifacts are materialized.
    # Purpose: Prove ordinary tracked and untracked cleanup leaves every ignored managed byte and its recovery evidence intact.
    It 'InterT99_preserves_managed_artifacts_across_restore_reset_hard_and_clean_fd' {
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot
        $headBefore = (@(Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','HEAD')) -join '').Trim()
        $manifest = Get-Content -Raw -LiteralPath (Join-Path $targetRoot $script:ManifestPath) | ConvertFrom-Json
        $managedPaths = @(@($manifest.files | ForEach-Object { [string]$_.targetPath }) + '.codex/ai-instructions.manifest.json')
        $hashesBefore = @($managedPaths | Sort-Object | ForEach-Object {
            $path = Join-Path $targetRoot $_.Replace('/','\')
            "$_=$((Get-FileHash -Algorithm SHA256 -LiteralPath $path).Hash)"
        }) -join "`n"

        Set-TestText -Path (Join-Path $targetRoot 'README.md') -Value '# Restore fixture'
        Invoke-TestGit -Repository $targetRoot -Arguments @('restore','--worktree','--','README.md') | Out-Null
        Set-TestText -Path (Join-Path $targetRoot 'README.md') -Value '# Reset fixture'
        Invoke-TestGit -Repository $targetRoot -Arguments @('reset','--hard','HEAD') | Out-Null
        Set-TestText -Path (Join-Path $targetRoot 'ordinary-untracked.txt') -Value 'remove me'
        Invoke-TestGit -Repository $targetRoot -Arguments @('clean','-fd') | Out-Null

        Test-Path -LiteralPath (Join-Path $targetRoot 'ordinary-untracked.txt') | Should Be $false
        $hashesAfter = @($managedPaths | Sort-Object | ForEach-Object {
            $path = Join-Path $targetRoot $_.Replace('/','\')
            "$_=$((Get-FileHash -Algorithm SHA256 -LiteralPath $path).Hash)"
        }) -join "`n"
        $hashesAfter | Should Be $hashesBefore
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','HEAD')) -join '').Trim() | Should Be $headBefore
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('status','--porcelain')) -join '') | Should BeNullOrEmpty
        @(Invoke-TestGit -Repository $targetRoot -Arguments @('stash','list','--format=%gs') | Where-Object { $_ -match 'PersonalAgent$' }).Count | Should Be 1
    }

    # Scenario: Bootstrap runs with no legacy routing configuration present.
    # Purpose: Still materialize branch-independent files and recovery evidence without staging or committing.
    It 'InterT75_syncs_branch_independent_files_without_staging_or_committing' {
        $runtimeConfigurationPath = Join-Path $TestDrive 'missing-config-defaults.json'
        $commitBefore = Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', 'HEAD')

        $output = Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot `
            -ConfigurationPath $runtimeConfigurationPath

        (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', 'HEAD')) | Should Be $commitBefore
        (Get-Content -Raw (Join-Path $targetRoot 'AGENTS.md')).Trim() | Should Be '# Codex English Base'
        Test-Path -LiteralPath (Join-Path $targetRoot $script:ManifestPath) | Should Be $true
        @(Invoke-TestGit -Repository $targetRoot -Arguments @('diff', '--cached', '--name-only')).Count | Should Be 0
        $personalAgentStashes = @(Invoke-TestGit -Repository $targetRoot -Arguments @('stash', 'list', '--format=%H%x09%gs') | Where-Object { $_ -match 'PersonalAgent$' })
        $personalAgentStashes.Count | Should Be 1
        ($output -join [Environment]::NewLine) | Should Match 'without Git commit'
        ($output -join [Environment]::NewLine) | Should Match 'PersonalAgent recovery evidence'
    }

    # Scenario: Broad project ignore rules cover instructions, Skills, and the managed manifest.
    # Purpose: Store only exact manifest-owned paths as byte-safe recovery evidence.
    It 'InterT76_stores_exact_managed_files_as_recovery_evidence' {
        Set-TestText -Path (Join-Path $targetRoot '.gitignore') -Value ".agents/`n.codex/`n.github/`n/AGENTS.md"
        New-Item -ItemType Directory -Force -Path (Join-Path $targetRoot '.codex') | Out-Null
        Set-TestText -Path (Join-Path $targetRoot '.codex\personal-settings.json') -Value '{ "personal": true }'
        Invoke-TestGit -Repository $targetRoot -Arguments @('add', '--', '.gitignore') | Out-Null
        Invoke-TestGit -Repository $targetRoot -Arguments @('commit', '--quiet', '-m', 'ignore personal agent files') | Out-Null
        $commitBefore = Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', 'HEAD')
        $runtimeConfigurationPath = Join-Path $TestDrive 'missing-config-defaults.json'

        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot `
            -ConfigurationPath $runtimeConfigurationPath

        (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', 'HEAD')) | Should Be $commitBefore
        @(Invoke-TestGit -Repository $targetRoot -Arguments @('diff', '--cached', '--name-only')).Count | Should Be 0
        $personalAgentStashes = @(Invoke-TestGit -Repository $targetRoot -Arguments @('stash', 'list', '--format=%H%x09%gs') | Where-Object { $_ -match 'PersonalAgent$' })
        $personalAgentStashes.Count | Should Be 1
        $stashFiles = @(Invoke-TestGit -Repository $targetRoot -Arguments @('stash', 'show', '--name-only', '--include-untracked', 'stash@{0}'))
        ($stashFiles -contains 'AGENTS.md') | Should Be $true
        ($stashFiles -contains '.codex/AI-Rules/Testing.en.md') | Should Be $true
        ($stashFiles -contains '.codex/ai-instructions.manifest.json') | Should Be $true
        ($stashFiles -contains '.github/copilot-instructions.md') | Should Be $true
        ($stashFiles -contains '.github/AI-Rules/Testing.en.md') | Should Be $true
        ($stashFiles -contains '.codex/personal-settings.json') | Should Be $false
        Test-Path -LiteralPath (Join-Path $targetRoot '.codex\personal-settings.json') | Should Be $true
    }

    # Scenario: A non-PersonalAgent stash exists before branch-independent artifacts are synchronized.
    # Purpose: Ensure refreshing PersonalAgent state never deletes unrelated user stashes.
    It 'InterT78_preserves_an_unrelated_stash_when_creating_a_PersonalAgent_stash' {
        # Given
        Set-TestText -Path (Join-Path $targetRoot 'notes.txt') -Value 'committed notes'
        Invoke-TestGit -Repository $targetRoot -Arguments @('add', '--', 'notes.txt') | Out-Null
        Invoke-TestGit -Repository $targetRoot -Arguments @('commit', '--quiet', '-m', 'add notes') | Out-Null
        Set-TestText -Path (Join-Path $targetRoot 'notes.txt') -Value 'personal work in progress'
        Invoke-TestGit -Repository $targetRoot -Arguments @('stash', 'push', '--quiet', '-m', 'ProjectWork', '--', 'notes.txt') | Out-Null
        $unrelatedStashHash = (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', 'stash@{0}') |
            Select-Object -First 1).Trim()
        $runtimeConfigurationPath = Join-Path $TestDrive 'missing-config-defaults.json'

        # When
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot `
            -ConfigurationPath $runtimeConfigurationPath

        # Then
        $stashLines = @(Invoke-TestGit -Repository $targetRoot -Arguments @('stash', 'list', '--format=%H%x09%gs'))
        @($stashLines | Where-Object {
            $_ -match "^$([regex]::Escape($unrelatedStashHash))`t.*ProjectWork$"
        }).Count | Should Be 1
        @($stashLines | Where-Object { $_ -match 'PersonalAgent$' }).Count | Should Be 1
    }

    # Scenario: A user-owned stash happens to use the legacy PersonalAgent subject before synchronization.
    # Purpose: Claim and delete only fingerprinted runtime evidence, never a user stash with an ambiguous legacy name.
    It 'InterT79_preserves_a_user_owned_stash_named_PersonalAgent' {
        # Given
        Set-TestText -Path (Join-Path $targetRoot 'notes.txt') -Value 'committed notes'
        Invoke-TestGit -Repository $targetRoot -Arguments @('add', '--', 'notes.txt') | Out-Null
        Invoke-TestGit -Repository $targetRoot -Arguments @('commit', '--quiet', '-m', 'add notes') | Out-Null
        Set-TestText -Path (Join-Path $targetRoot 'notes.txt') -Value 'user work with a legacy stash name'
        Invoke-TestGit -Repository $targetRoot -Arguments @('stash', 'push', '--quiet', '-m', 'PersonalAgent', '--', 'notes.txt') | Out-Null
        $userStashHash = (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', 'stash@{0}') |
            Select-Object -First 1).Trim()

        # When
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot

        # Then
        $stashLines = @(Invoke-TestGit -Repository $targetRoot -Arguments @('stash', 'list', '--format=%H%x09%gs'))
        @($stashLines | Where-Object { $_ -match "^$([regex]::Escape($userStashHash))`t.*PersonalAgent$" }).Count | Should Be 1
        @($stashLines | Where-Object { $_ -match 'CodexPersonalAgent:[0-9a-f]{64}:[0-9a-f]{64}:PersonalAgent$' }).Count | Should Be 1
    }

    # Scenario: A user stash copies the runtime evidence subject but its tree contains unrelated bytes.
    # Purpose: Validate the stash path/blob inventory before reuse or deletion so a forged subject cannot suppress refresh or lose user work.
    It 'InterT80_preserves_a_spoofed_runtime_subject_and_refreshes_real_evidence' {
        Set-TestText -Path (Join-Path $targetRoot 'notes.txt') -Value 'committed notes'
        Invoke-TestGit -Repository $targetRoot -Arguments @('add','--','notes.txt') | Out-Null
        Invoke-TestGit -Repository $targetRoot -Arguments @('commit','--quiet','-m','add notes') | Out-Null
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot
        $runtimeLine = @(Invoke-TestGit -Repository $targetRoot -Arguments @('stash','list','--format=%gd%x09%H%x09%gs') |
            Where-Object { $_ -match 'CodexPersonalAgent:[0-9a-f]{64}:[0-9a-f]{64}:PersonalAgent$' })[0]
        $runtimeParts = ([string]$runtimeLine).Split(@("`t"),3,[System.StringSplitOptions]::None)
        $runtimeHash = $runtimeParts[1]
        $runtimeMessage = [System.Text.RegularExpressions.Regex]::Match(
            $runtimeParts[2],
            'CodexPersonalAgent:[0-9a-f]{64}:[0-9a-f]{64}:PersonalAgent$'
        ).Value
        Set-TestText -Path (Join-Path $targetRoot 'notes.txt') -Value 'user work with a spoofed runtime subject'
        Invoke-TestGit -Repository $targetRoot -Arguments @('stash','push','--quiet','-m',$runtimeMessage,'--','notes.txt') | Out-Null
        $spoofedHash = (@(Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','stash@{0}')) -join '').Trim()
        $runtimeReference = (@(Invoke-TestGit -Repository $targetRoot -Arguments @('stash','list','--format=%gd%x09%H') |
            Where-Object { $_ -match "`t$([regex]::Escape($runtimeHash))$" })[0] -split "`t")[0]
        Invoke-TestGit -Repository $targetRoot -Arguments @('stash','drop',$runtimeReference) | Out-Null

        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot

        $runtimeEvidence = @(Invoke-TestGit -Repository $targetRoot -Arguments @('stash','list','--format=%H%x09%gs') |
            Where-Object { $_ -match 'CodexPersonalAgent:[0-9a-f]{64}:[0-9a-f]{64}:PersonalAgent$' })
        $runtimeEvidence.Count | Should Be 2
        @($runtimeEvidence | Where-Object { $_ -match "^$([regex]::Escape($spoofedHash))`t" }).Count | Should Be 1
        $realEvidenceLine = @($runtimeEvidence | Where-Object { $_ -notmatch "^$([regex]::Escape($spoofedHash))`t" })[0]
        $realEvidenceHash = ($realEvidenceLine -split "`t")[0]
        $realEvidenceFiles = @(Invoke-TestGit -Repository $targetRoot -Arguments @('stash','show','--name-only','--include-untracked',$realEvidenceHash))
        ($realEvidenceFiles -contains 'AGENTS.md') | Should Be $true
    }

    # Scenario: Another Git process inserts a stash after obsolete PersonalAgent references are enumerated.
    # Purpose: Re-resolve recovery evidence by immutable hash so index drift cannot delete unrelated user work.
    # Windows-only: the stash-reference race is injected through a cmd.exe/findstr wrapper.
    It 'InterT88_preserves_unrelated_stashes_when_cleanup_references_shift' -Skip:(-not $script:IsWindowsHost) {
        # Given
        Set-TestText -Path (Join-Path $targetRoot 'notes.txt') -Value 'committed notes'
        Invoke-TestGit -Repository $targetRoot -Arguments @('add', '--', 'notes.txt') | Out-Null
        Invoke-TestGit -Repository $targetRoot -Arguments @('commit', '--quiet', '-m', 'add notes') | Out-Null
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot

        Set-TestText -Path (Join-Path $targetRoot 'notes.txt') -Value 'personal work in progress'
        Invoke-TestGit -Repository $targetRoot -Arguments @('stash', 'push', '--quiet', '-m', 'ProjectWork', '--', 'notes.txt') | Out-Null
        $unrelatedStashHash = (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', 'stash@{0}') |
            Select-Object -First 1).Trim()

        Set-TestText -Path (Join-Path $sourceRoot '.codex\AGENTS.en.md') -Value '# Codex English Base v2'
        Compress-TestSource -SourceRoot $sourceRoot -ArchivePath $sourceArchive
        New-TestProvenance -ArchivePath $sourceArchive -Path $script:TestProvenancePath

        $wrapperRoot = Join-Path $TestDrive 'stash-index-shift-wrapper'
        New-Item -ItemType Directory -Force -Path $wrapperRoot | Out-Null
        $realGit = (Get-Command git.exe).Source
        $findString = Join-Path $env:SystemRoot 'System32\findstr.exe'
        $firstListMarker = Join-Path $wrapperRoot 'first-list.marker'
        $secondListMarker = Join-Path $wrapperRoot 'second-list.marker'
        $insertionMarker = Join-Path $wrapperRoot 'inserted.marker'
        $gitWrapperPath = Join-Path $wrapperRoot 'git.cmd'
        $gitWrapper = @"
@echo off
echo %* | "$findString" /C:"stash list" >nul
if errorlevel 1 goto forward
if not exist "$firstListMarker" (
  type nul > "$firstListMarker"
  goto forward
)
if not exist "$secondListMarker" (
  type nul > "$secondListMarker"
  goto forward
)
if not exist "$insertionMarker" (
  type nul > "$insertionMarker"
  "$realGit" %*
  if errorlevel 1 exit /b 86
  "$realGit" -C "$targetRoot" stash store -m ConcurrentUser "$unrelatedStashHash"
  if errorlevel 1 exit /b 87
  exit /b 0
)
:forward
"$realGit" %*
"@
        Set-TestText -Path $gitWrapperPath -Value $gitWrapper

        # When
        $arguments = @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script:BootstrapScript,
            '-SourceArchivePath', $sourceArchive,
            '-ConfigurationPath', $configurationPath,
            '-ProvenancePath', $script:TestProvenancePath,
            '-TargetRoot', $targetRoot,
            '-GitExecutable', $gitWrapperPath
        )
        $output = & $script:TestPowerShellExecutable @arguments 2>&1
        $exitCode = $LASTEXITCODE

        # Then
        $exitCode | Should Be 0
        Test-Path -LiteralPath $insertionMarker | Should Be $true
        (Get-Content -Raw -LiteralPath (Join-Path $targetRoot 'AGENTS.md')).Trim() | Should Be '# Codex English Base v2'
        $stashLines = @(Invoke-TestGit -Repository $targetRoot -Arguments @('stash', 'list', '--format=%H%x09%gs'))
        @($stashLines | Where-Object {
            $_ -match "^$([regex]::Escape($unrelatedStashHash))`t.*ProjectWork$"
        }).Count | Should Be 1
        @($stashLines | Where-Object { $_ -match 'ConcurrentUser$' }).Count | Should Be 1
        @($stashLines | Where-Object { $_ -match 'PersonalAgent$' }).Count | Should Be 1
        ($output -join [Environment]::NewLine) | Should Not Match 'cleanup failed'
    }

    # Scenario: Another Git process inserts a stash after the new PersonalAgent evidence commit is stored.
    # Purpose: Identify the new evidence by immutable hash instead of whichever stash later occupies index zero.
    # Windows-only: the stash insertion race is injected through a cmd.exe/findstr wrapper.
    It 'InterT96_identifies_new_recovery_evidence_by_hash_when_the_latest_stash_shifts' -Skip:(-not $script:IsWindowsHost) {
        # Given
        Set-TestText -Path (Join-Path $targetRoot 'notes.txt') -Value 'committed notes'
        Invoke-TestGit -Repository $targetRoot -Arguments @('add', '--', 'notes.txt') | Out-Null
        Invoke-TestGit -Repository $targetRoot -Arguments @('commit', '--quiet', '-m', 'add notes') | Out-Null
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot

        Set-TestText -Path (Join-Path $targetRoot 'notes.txt') -Value 'personal work in progress'
        Invoke-TestGit -Repository $targetRoot -Arguments @('stash', 'push', '--quiet', '-m', 'ProjectWork', '--', 'notes.txt') | Out-Null
        $unrelatedStashHash = (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', 'stash@{0}') |
            Select-Object -First 1).Trim()

        Set-TestText -Path (Join-Path $sourceRoot '.codex\AGENTS.en.md') -Value '# Codex English Base v2'
        Compress-TestSource -SourceRoot $sourceRoot -ArchivePath $sourceArchive
        New-TestProvenance -ArchivePath $sourceArchive -Path $script:TestProvenancePath

        $wrapperRoot = Join-Path $TestDrive 'stash-apply-shift-wrapper'
        New-Item -ItemType Directory -Force -Path $wrapperRoot | Out-Null
        $realGit = (Get-Command git.exe).Source
        $findString = Join-Path $env:SystemRoot 'System32\findstr.exe'
        $storeMarker = Join-Path $wrapperRoot 'store.marker'
        $insertionMarker = Join-Path $wrapperRoot 'inserted.marker'
        $gitWrapperPath = Join-Path $wrapperRoot 'git.cmd'
        $gitWrapper = @"
@echo off
echo %* | "$findString" /C:"update-ref --create-reflog" >nul
if errorlevel 1 goto maybe_insert
echo %* | "$findString" /C:" refs/stash " >nul
if errorlevel 1 goto maybe_insert
"$realGit" %*
if errorlevel 1 exit /b 86
type nul > "$storeMarker"
exit /b 0
:maybe_insert
echo %* | "$findString" /C:"stash list" >nul
if errorlevel 1 goto forward
if not exist "$storeMarker" goto forward
if exist "$insertionMarker" goto forward
type nul > "$insertionMarker"
"$realGit" -C "$targetRoot" stash store -m ConcurrentUser "$unrelatedStashHash"
if errorlevel 1 exit /b 87
:forward
"$realGit" %*
"@
        Set-TestText -Path $gitWrapperPath -Value $gitWrapper

        # When
        $arguments = @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script:BootstrapScript,
            '-SourceArchivePath', $sourceArchive,
            '-ConfigurationPath', $configurationPath,
            '-ProvenancePath', $script:TestProvenancePath,
            '-TargetRoot', $targetRoot,
            '-GitExecutable', $gitWrapperPath
        )
        $output = & $script:TestPowerShellExecutable @arguments 2>&1
        $exitCode = $LASTEXITCODE

        # Then
        $exitCode | Should Be 0
        Test-Path -LiteralPath $insertionMarker | Should Be $true
        (Get-Content -Raw -LiteralPath (Join-Path $targetRoot 'AGENTS.md')).Trim() | Should Be '# Codex English Base v2'
        $stashLines = @(Invoke-TestGit -Repository $targetRoot -Arguments @('stash', 'list', '--format=%H%x09%gs'))
        @($stashLines | Where-Object { $_ -match 'ProjectWork$' }).Count | Should Be 1
        @($stashLines | Where-Object { $_ -match 'ConcurrentUser$' }).Count | Should Be 1
        @($stashLines | Where-Object { $_ -match 'PersonalAgent$' }).Count | Should Be 1
        ($output -join [Environment]::NewLine) | Should Not Match 'evidence.*changed'
    }

    # Scenario: A stash index changes after cleanup identity verification but before Git executes the drop.
    # Purpose: Restore any unexpectedly dropped immutable commit and retain old recovery evidence rather than lose user work.
    # Windows-only: the last-moment stash drift is injected through a cmd.exe/findstr wrapper.
    It 'InterT97_restores_an_unexpected_stash_dropped_during_last_moment_index_drift' -Skip:(-not $script:IsWindowsHost) {
        # Given
        Set-TestText -Path (Join-Path $targetRoot 'notes.txt') -Value 'committed notes'
        Set-TestText -Path (Join-Path $targetRoot 'concurrent.txt') -Value 'committed concurrent notes'
        Invoke-TestGit -Repository $targetRoot -Arguments @('add', '--', 'notes.txt', 'concurrent.txt') | Out-Null
        Invoke-TestGit -Repository $targetRoot -Arguments @('commit', '--quiet', '-m', 'add notes') | Out-Null
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot

        Set-TestText -Path (Join-Path $targetRoot 'notes.txt') -Value 'personal work in progress'
        Invoke-TestGit -Repository $targetRoot -Arguments @('stash', 'push', '--quiet', '-m', 'ProjectWork', '--', 'notes.txt') | Out-Null
        $unrelatedStashHash = (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', 'stash@{0}') |
            Select-Object -First 1).Trim()
        Set-TestText -Path (Join-Path $targetRoot 'concurrent.txt') -Value 'concurrent work in progress'
        $concurrentStashHash = [string](@(
            Invoke-TestGit -Repository $targetRoot -Arguments @('stash', 'create', 'ConcurrentUser') |
                ForEach-Object { [string]$_ } |
                Where-Object { $_ -match '^[0-9a-fA-F]{40}$|^[0-9a-fA-F]{64}$' } |
                Select-Object -First 1
        )[0])
        $concurrentStashHash = $concurrentStashHash.Trim()
        [string]::IsNullOrWhiteSpace($concurrentStashHash) | Should Be $false
        Invoke-TestGit -Repository $targetRoot -Arguments @('restore', '--worktree', '--', 'concurrent.txt') | Out-Null

        Set-TestText -Path (Join-Path $sourceRoot '.codex\AGENTS.en.md') -Value '# Codex English Base v2'
        Compress-TestSource -SourceRoot $sourceRoot -ArchivePath $sourceArchive
        New-TestProvenance -ArchivePath $sourceArchive -Path $script:TestProvenancePath

        $wrapperRoot = Join-Path $TestDrive 'stash-last-moment-shift-wrapper'
        New-Item -ItemType Directory -Force -Path $wrapperRoot | Out-Null
        $realGit = (Get-Command git.exe).Source
        $findString = Join-Path $env:SystemRoot 'System32\findstr.exe'
        $insertionMarker = Join-Path $wrapperRoot 'inserted.marker'
        $gitWrapperPath = Join-Path $wrapperRoot 'git.cmd'
        $gitWrapper = @"
@echo off
echo %* | "$findString" /C:"stash drop" >nul
if errorlevel 1 goto forward
if exist "$insertionMarker" goto forward
type nul > "$insertionMarker"
"$realGit" -C "$targetRoot" stash store -m ConcurrentUser "$concurrentStashHash"
if errorlevel 1 exit /b 87
:forward
"$realGit" %*
"@
        Set-TestText -Path $gitWrapperPath -Value $gitWrapper

        # When
        $arguments = @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script:BootstrapScript,
            '-SourceArchivePath', $sourceArchive,
            '-ConfigurationPath', $configurationPath,
            '-ProvenancePath', $script:TestProvenancePath,
            '-TargetRoot', $targetRoot,
            '-GitExecutable', $gitWrapperPath
        )
        $output = & $script:TestPowerShellExecutable @arguments 2>&1
        $exitCode = $LASTEXITCODE

        # Then
        $exitCode | Should Be 0
        Test-Path -LiteralPath $insertionMarker | Should Be $true
        (Get-Content -Raw -LiteralPath (Join-Path $targetRoot 'AGENTS.md')).Trim() | Should Be '# Codex English Base v2'
        $stashLines = @(Invoke-TestGit -Repository $targetRoot -Arguments @('stash', 'list', '--format=%H%x09%gs'))
        @($stashLines | Where-Object { $_ -match "^$([regex]::Escape($unrelatedStashHash))`t" }).Count | Should Be 1
        @($stashLines | Where-Object { $_ -match "^$([regex]::Escape($concurrentStashHash))`t" }).Count | Should Be 1
        @($stashLines | Where-Object { $_ -match 'ProjectWork$' }).Count | Should Be 1
        @($stashLines | Where-Object { $_ -match 'ConcurrentUser$' }).Count | Should Be 1
        @($stashLines | Where-Object { $_ -match 'PersonalAgent$' }).Count | Should Be 2
        ($output -join [Environment]::NewLine) | Should Match 'concurrent stash index drift.*restored'
    }

    # Scenario: Prior branch-independent materialization exists locally and one managed file is subsequently customized.
    # Purpose: Refresh other provable files without relying on product commits or overwriting local customization.
    It 'InterT81_refreshes_provable_files_while_prior_materialization_remains_uncommitted' {
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot
        $committedHead = Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', 'HEAD')
        $runtimeConfigurationPath = Join-Path $TestDrive 'branch-independent-runtime.json'
        New-TestConfiguration -Path $runtimeConfigurationPath

        Set-TestText -Path (Join-Path $sourceRoot '.codex\AGENTS.en.md') -Value '# Codex English Base v2'
        Compress-TestSource -SourceRoot $sourceRoot -ArchivePath $sourceArchive
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot `
            -ConfigurationPath $runtimeConfigurationPath

        Set-TestText -Path (Join-Path $targetRoot '.codex\AI-Rules\Testing.en.md') -Value '# Project customized Testing'
        Set-TestText -Path (Join-Path $sourceRoot '.codex\AGENTS.en.md') -Value '# Codex English Base v3'
        Compress-TestSource -SourceRoot $sourceRoot -ArchivePath $sourceArchive
        $output = Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot `
            -ConfigurationPath $runtimeConfigurationPath

        (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', 'HEAD')) | Should Be $committedHead
        (Get-Content -Raw (Join-Path $targetRoot 'AGENTS.md')).Trim() | Should Be '# Codex English Base v3'
        (Get-Content -Raw (Join-Path $targetRoot '.codex\AI-Rules\Testing.en.md')).Trim() | Should Be '# Project customized Testing'
        $personalAgentStashes = @(Invoke-TestGit -Repository $targetRoot -Arguments @('stash', 'list', '--format=%H%x09%gs') | Where-Object { $_ -match 'PersonalAgent$' })
        $personalAgentStashes.Count | Should Be 1
        $stashPaths = @(Invoke-TestGit -Repository $targetRoot -Arguments @('stash', 'show', '--name-only', '--include-untracked', 'stash@{0}'))
        ($stashPaths -contains '.codex/AI-Rules/Testing.en.md') | Should Be $false
        (Get-Content -Raw -LiteralPath (Join-Path $targetRoot 'AGENTS.md')) | Should Match '# Codex English Base v3'
        ($output -join [Environment]::NewLine) | Should Match 'without Git commit'
    }

    # Scenario: Current materialization and its branch-neutral PersonalAgent recovery evidence are already complete.
    # Purpose: Reuse the same evidence and avoid rotating stash state on a no-op bootstrap.
    It 'InterT82_reuses_existing_PersonalAgent_evidence_when_no_update_is_needed' {
        $runtimeConfigurationPath = Join-Path $TestDrive 'branch-independent-runtime.json'
        New-TestConfiguration -Path $runtimeConfigurationPath
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot `
            -ConfigurationPath $runtimeConfigurationPath
        $stashBefore = Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', 'stash@{0}')

        $output = Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot `
            -ConfigurationPath $runtimeConfigurationPath

        (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', 'stash@{0}')) | Should Be $stashBefore
        Test-Path -LiteralPath (Join-Path $targetRoot 'AGENTS.md') | Should Be $true
        ($output -join [Environment]::NewLine) | Should Match 'up to date'
    }

    # Scenario: Git is configured to rewrite text files to CRLF for local runtime artifacts.
    # Purpose: Preserve the exact locked bytes of Agent Skill files across PersonalAgent stash push/apply.
    It 'InterT80_preserves_raw_skill_bytes_with_core_autocrlf_enabled' {
        $sourceSkillPath = Join-Path $sourceRoot '.agents\skills\raw-byte-skill'
        New-Item -ItemType Directory -Force -Path (Join-Path $sourceSkillPath 'references') | Out-Null
        Set-TestText -Path (Join-Path $sourceSkillPath 'SKILL.md') -Value @'
---
name: raw-byte-skill
description: Verify raw bytes.
---
'@
        Set-TestText -Path (Join-Path $sourceSkillPath 'references\data.txt') -Value ("first{0}second" -f [char]10)
        Compress-TestSource -SourceRoot $sourceRoot -ArchivePath $sourceArchive
        $runtimeConfigurationPath = Join-Path $TestDrive 'branch-independent-runtime-eol.json'
        New-TestConfiguration -Path $runtimeConfigurationPath

        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot -ConfigurationPath $runtimeConfigurationPath

        Install-TestHistoricalRepoSkills -SourceRoot $sourceRoot -TargetRoot $targetRoot
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot -ConfigurationPath $runtimeConfigurationPath | Out-Null
        $manifest = Get-Content -Raw (Join-Path $targetRoot $script:ManifestPath) | ConvertFrom-Json
        $entry = @($manifest.files | Where-Object { $_.targetPath -eq '.agents/skills/raw-byte-skill/references/data.txt' })[0]
        $targetSkillFile = Join-Path $targetRoot '.agents\skills\raw-byte-skill\references\data.txt'
        (Get-FileHash -LiteralPath $targetSkillFile -Algorithm SHA256).Hash.ToLowerInvariant() | Should Be ([string]$entry.sha256)
        $stashBefore = Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', 'stash@{0}')

        $output = Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot -ConfigurationPath $runtimeConfigurationPath

        (Get-FileHash -LiteralPath $targetSkillFile -Algorithm SHA256).Hash.ToLowerInvariant() | Should Be ([string]$entry.sha256)
        (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', 'stash@{0}')) | Should Be $stashBefore
        ($output -join [Environment]::NewLine) | Should Match 'up to date'
        ($output -join [Environment]::NewLine) | Should Match 'USER.*unavailable'
    }

    # Scenario: A target path is blocked after an earlier managed file has already been copied.
    # Purpose: Roll back every live target mutation when fan-out fails before the manifest is committed.
    It 'InterT85_rolls_back_partial_target_writes_when_fan_out_fails' {
        # Given
        New-Item -ItemType Directory -Force -Path (Join-Path $targetRoot '.github') | Out-Null
        Set-TestText -Path (Join-Path $targetRoot '.github\AI-Rules') -Value '# Existing path blocker'
        Invoke-TestGit -Repository $targetRoot -Arguments @('add', '--', '.github/AI-Rules') | Out-Null
        Invoke-TestGit -Repository $targetRoot -Arguments @('commit', '--quiet', '-m', 'add path blocker') | Out-Null
        $headBefore = Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', 'HEAD')
        $statusBefore = @(Invoke-TestGit -Repository $targetRoot -Arguments @('status', '--porcelain')) -join "`n"

        # When
        $arguments = @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script:BootstrapScript,
            '-SourceArchivePath', $sourceArchive,
            '-ConfigurationPath', $configurationPath,
            '-ProvenancePath', $script:TestProvenancePath,
            '-TargetRoot', $targetRoot
        )
        $output = & $script:TestPowerShellExecutable @arguments 2>&1
        $exitCode = $LASTEXITCODE

        # Then
        $exitCode | Should Not Be 0
        (ConvertTo-TestDiagnosticText -Output $output) | Should Match '(?is)Managed publication staging could not acquire the handle-bound create stream; no external path was changed:\s*\.github/AI-Rules/\.syp214-[0-9a-f]{32}-stage.*A guarded managed directory path is not a directory'
        (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', 'HEAD')) | Should Be $headBefore
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('status', '--porcelain')) -join "`n") | Should Be $statusBefore
        Test-Path -LiteralPath (Join-Path $targetRoot '.codex\AI-Rules\Testing.en.md') | Should Be $false
        Test-Path -LiteralPath (Join-Path $targetRoot $script:ManifestPath) | Should Be $false
        (Get-Content -Raw -LiteralPath (Join-Path $targetRoot '.github\AI-Rules')).Trim() | Should Be '# Existing path blocker'
    }

    # Scenario: Git cannot enumerate existing PersonalAgent evidence after target files, manifest, and exclusions have been written.
    # Purpose: Keep stash discovery inside the target transaction so every live mutation is restored when finalization cannot begin.
    It 'InterT86_rolls_back_target_and_exclusions_when_stash_discovery_fails' {
        # Given
        $wrapperRoot = Join-Path $TestDrive 'stash-list-failure-wrapper'
        New-Item -ItemType Directory -Force -Path $wrapperRoot | Out-Null
        $realGit = (Get-Command git -CommandType Application | Select-Object -First 1).Source.Replace("'","''")
        $excludePath = Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', '--git-path', 'info/exclude')
        if (-not [System.IO.Path]::IsPathRooted($excludePath)) { $excludePath = Join-Path $targetRoot $excludePath }
        $excludeBytesBefore = [System.IO.File]::ReadAllBytes($excludePath)
        $excludeTextBefore = [System.IO.File]::ReadAllText($excludePath)
        $escapedExcludePath = $excludePath.Replace("'","''")
        $gitWrapperPath = New-TestGitWrapper -Root $wrapperRoot -ScriptBody @"
`$query = `$GitArguments -join ' '
if (`$query -like '*stash list*') {
    [IO.File]::AppendAllText('$escapedExcludePath', "/concurrent-user-rule`n")
    exit 86
}
& '$realGit' @GitArguments
exit `$LASTEXITCODE
"@
        $headBefore = Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', 'HEAD')
        $statusBefore = @(Invoke-TestGit -Repository $targetRoot -Arguments @('status', '--porcelain')) -join "`n"

        # When
        $arguments = @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script:BootstrapScript,
            '-SourceArchivePath', $sourceArchive,
            '-ConfigurationPath', $configurationPath,
            '-ProvenancePath', $script:TestProvenancePath,
            '-TargetRoot', $targetRoot,
            '-GitExecutable', $gitWrapperPath
        )
        $output = & $script:TestPowerShellExecutable @arguments 2>&1
        $exitCode = $LASTEXITCODE

        # Then
        $exitCode | Should Not Be 0
        ($output -join [Environment]::NewLine) | Should Match 'stash list'
        (ConvertTo-TestDiagnosticText -Output $output) | Should Match '(?is)Rollback also failed:.*Schema-v2 publication state is ambiguous or changed; current files were preserved for manual recovery:.*info[\\/]exclude.*Recovery files were preserved at:'
        (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', 'HEAD')) | Should Be $headBefore
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('status', '--porcelain')) -join "`n") | Should Be $statusBefore
        Test-Path -LiteralPath (Join-Path $targetRoot 'AGENTS.md') | Should Be $false
        Test-Path -LiteralPath (Join-Path $targetRoot $script:ManifestPath) | Should Be $false
        [Convert]::ToBase64String([System.IO.File]::ReadAllBytes($excludePath)) | Should Not Be ([Convert]::ToBase64String($excludeBytesBefore))
        $excludeAfter = [System.IO.File]::ReadAllText($excludePath)
        $excludeAfter | Should Match '/concurrent-user-rule'
        $excludeAfter | Should Match '# BEGIN Codex AI Instructions managed paths'
        $excludeAfter | Should Match ([regex]::Escape(($excludeTextBefore -split "`r?`n")[0]))
    }

    # Scenario: A managed file target is already occupied by a project-owned directory.
    # Purpose: Reject the collision before Copy-Item writes inside the directory or creates a partial commit.
    It 'InterT87_rejects_a_directory_at_an_exact_managed_file_path_before_mutation' {
        # Given
        New-Item -ItemType Directory -Force -Path (Join-Path $targetRoot 'AGENTS.md') | Out-Null
        Set-TestText -Path (Join-Path $targetRoot 'AGENTS.md\keep.txt') -Value '# Keep directory content'
        Invoke-TestGit -Repository $targetRoot -Arguments @('add', '--', 'AGENTS.md/keep.txt') | Out-Null
        Invoke-TestGit -Repository $targetRoot -Arguments @('commit', '--quiet', '-m', 'add managed path directory blocker') | Out-Null
        $headBefore = Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', 'HEAD')
        $statusBefore = @(Invoke-TestGit -Repository $targetRoot -Arguments @('status', '--porcelain')) -join "`n"

        # When
        $arguments = @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script:BootstrapScript,
            '-SourceArchivePath', $sourceArchive,
            '-ConfigurationPath', $configurationPath,
            '-ProvenancePath', $script:TestProvenancePath,
            '-TargetRoot', $targetRoot
        )
        $output = & $script:TestPowerShellExecutable @arguments 2>&1
        $exitCode = $LASTEXITCODE

        # Then
        $exitCode | Should Not Be 0
        ($output -join [Environment]::NewLine) | Should Match 'AGENTS\.md'
        (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', 'HEAD')) | Should Be $headBefore
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('status', '--porcelain')) -join "`n") | Should Be $statusBefore
        (Get-Content -Raw -LiteralPath (Join-Path $targetRoot 'AGENTS.md\keep.txt')).Trim() | Should Be '# Keep directory content'
        Test-Path -LiteralPath (Join-Path $targetRoot $script:ManifestPath) | Should Be $false
    }

    # Scenario: A managed target ancestor is a junction that resolves outside the target Repository.
    # Purpose: Prevent fan-out from following reparse points and mutating files outside the authorized target.
    # Windows-only: the fixture requires an NTFS directory junction and Windows reparse-point rejection.
    It 'InterT89_rejects_target_reparse_points_before_mutation' -Skip:(-not $script:IsWindowsHost) {
        # Given
        $outsideRoot = Join-Path $TestDrive 'outside-target'
        New-Item -ItemType Directory -Force -Path $outsideRoot | Out-Null
        New-Item -ItemType Junction -Path (Join-Path $targetRoot '.codex') -Target $outsideRoot | Out-Null
        $headBefore = Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', 'HEAD')
        $statusBefore = @(Invoke-TestGit -Repository $targetRoot -Arguments @('status', '--porcelain')) -join "`n"

        # When
        $arguments = @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script:BootstrapScript,
            '-SourceArchivePath', $sourceArchive,
            '-ConfigurationPath', $configurationPath,
            '-ProvenancePath', $script:TestProvenancePath,
            '-TargetRoot', $targetRoot
        )
        $output = & $script:TestPowerShellExecutable @arguments 2>&1
        $exitCode = $LASTEXITCODE

        # Then
        $exitCode | Should Not Be 0
        ($output -join [Environment]::NewLine) | Should Match 'reparse point'
        (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', 'HEAD')) | Should Be $headBefore
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('status', '--porcelain')) -join "`n") | Should Be $statusBefore
        @(Get-ChildItem -LiteralPath $outsideRoot -Force).Count | Should Be 0
    }

    # Scenario: A caller supplies an explicit Git executable while relying on automatic target discovery.
    # Purpose: Route target discovery, safety probes, mutation, and finalization through one consistent executable.
    if ($script:IsWindowsHost) {
    It 'InterT90_routes_every_git_call_through_the_configured_executable' {
        # Given
        New-TestConfiguration -Path $configurationPath
        $wrapperRoot = Join-Path $TestDrive 'configured-git-wrapper'
        New-Item -ItemType Directory -Force -Path $wrapperRoot | Out-Null
        $realGit = (Get-Command git.exe).Source
        $gitInvocationLog = Join-Path $wrapperRoot 'invocations.log'
        $gitWrapperPath = Join-Path $wrapperRoot 'git.cmd'
        $gitWrapper = "@echo off`necho %* >> `"$gitInvocationLog`"`n`"$realGit`" %*"
        Set-TestText -Path $gitWrapperPath -Value $gitWrapper
        $directGitMarker = Join-Path $wrapperRoot 'unconfigured-git.marker'
        $poisonRoot = Join-Path $wrapperRoot 'poison-path'
        New-Item -ItemType Directory -Force -Path $poisonRoot | Out-Null
        Set-TestText -Path (Join-Path $poisonRoot 'git.cmd') -Value "@echo off`ntype nul > `"$directGitMarker`"`nexit /b 97"
        $powerShellExe = $script:TestPowerShellExecutable
        $arguments = @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script:BootstrapScript,
            '-SourceArchivePath', $sourceArchive,
            '-ConfigurationPath', $configurationPath,
            '-ProvenancePath', $script:TestProvenancePath,
            '-GitExecutable', $gitWrapperPath
        )

        # When
        Push-Location $targetRoot
        $previousPath = $env:PATH
        try {
            $env:PATH = $poisonRoot + [IO.Path]::PathSeparator + $previousPath
            $output = & $powerShellExe @arguments 2>&1
            $exitCode = $LASTEXITCODE
        }
        finally {
            $env:PATH = $previousPath
            Pop-Location
        }

        # Then
        $exitCode | Should Be 0
        ($output -join [Environment]::NewLine) | Should Match 'synchronized as local ignored runtime artifacts without Git commit'
        $invocations = Get-Content -Raw -LiteralPath $gitInvocationLog
        $invocations | Should Match 'rev-parse --show-toplevel'
        $invocations | Should Match 'rev-parse --verify HEAD'
        $invocations | Should Match 'commit-tree'
        $invocations | Should Match 'update-ref --create-reflog .* refs/stash '
        $invocations | Should Not Match 'stash store|stash push|stash apply'
        Test-Path -LiteralPath $directGitMarker | Should Be $false
    }
    }

    # Scenario: A repository has a failing pre-commit hook and unrelated staged/unstaged work.
    # Purpose: Prove bootstrap never invokes commit and therefore never depends on repository commit policy.
    It 'InterT91_never_invokes_commit_or_the_repository_pre_commit_hook' {
        # Given
        $hookPath = Join-Path $targetRoot '.git\hooks\pre-commit'
        Set-TestText -Path $hookPath -Value "#!/bin/sh`nexit 1"
        Set-TestText -Path (Join-Path $targetRoot 'unrelated-staged.txt') -Value 'preserve staged content'
        Invoke-TestGit -Repository $targetRoot -Arguments @('add', '--', 'unrelated-staged.txt') | Out-Null
        Set-TestText -Path (Join-Path $targetRoot 'README.md') -Value '# Unrelated unstaged edit'
        $headBefore = Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', 'HEAD')
        $statusBefore = @(Invoke-TestGit -Repository $targetRoot -Arguments @('status', '--porcelain')) -join "`n"

        # When
        $arguments = @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script:BootstrapScript,
            '-SourceArchivePath', $sourceArchive,
            '-ConfigurationPath', $configurationPath,
            '-ProvenancePath', $script:TestProvenancePath,
            '-TargetRoot', $targetRoot
        )
        $output = & $script:TestPowerShellExecutable @arguments 2>&1
        $exitCode = $LASTEXITCODE

        # Then
        $exitCode | Should Be 0
        ($output -join [Environment]::NewLine) | Should Match 'without Git commit'
        ($output -join [Environment]::NewLine) | Should Not Match 'git commit failed'
        (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', 'HEAD')) | Should Be $headBefore
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('status', '--porcelain')) -join "`n") | Should Be $statusBefore
        Test-Path -LiteralPath (Join-Path $targetRoot 'AGENTS.md') | Should Be $true
        Test-Path -LiteralPath (Join-Path $targetRoot $script:ManifestPath) | Should Be $true
    }

    if ($script:IsWindowsHost) {
    # Scenario: A target repository cannot store recovery evidence, without any concurrent metadata drift.
    # Purpose: Preserve main's clean rollback guarantee when stash storage itself is the only failure.
    It 'InterT92_rolls_back_cleanly_when_personal_agent_stash_store_fails_without_metadata_drift' {
        New-TestConfiguration -Path $configurationPath
        $wrapperRoot=Join-Path $TestDrive 'git-clean-stash-failure';New-Item -ItemType Directory -Force -Path $wrapperRoot|Out-Null
        $realGit=(Get-Command git.exe).Source;$findString=Join-Path $env:SystemRoot 'System32\findstr.exe'
        $gitWrapper="@echo off`necho %* | `"$findString`" /C:`"update-ref --create-reflog`" >nul`nif errorlevel 1 goto forward`necho %* | `"$findString`" /C:`" refs/stash `" >nul`nif errorlevel 1 goto forward`nexit /b 86`n:forward`n`"$realGit`" %*`nexit /b %errorlevel%"
        $gitWrapperPath=Join-Path $wrapperRoot 'git.cmd';Set-TestText -Path $gitWrapperPath -Value $gitWrapper
        $headBefore=Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','HEAD')
        $statusBefore=@(Invoke-TestGit -Repository $targetRoot -Arguments @('status','--porcelain'))-join"`n"
        $indexPath=Join-Path $targetRoot '.git\index';$indexBefore=(Get-FileHash -LiteralPath $indexPath -Algorithm SHA256).Hash
        $excludePath=Join-Path $targetRoot '.git\info\exclude';$excludeBefore=[Convert]::ToBase64String([IO.File]::ReadAllBytes($excludePath))

        $arguments=@('-NoProfile','-ExecutionPolicy','Bypass','-File',$script:BootstrapScript,'-SourceArchivePath',$sourceArchive,'-ConfigurationPath',$configurationPath,'-ProvenancePath',$script:TestProvenancePath,'-TargetRoot',$targetRoot,'-GitExecutable',$gitWrapperPath)
        $output=& $script:TestPowerShellExecutable @arguments 2>&1;$exitCode=$LASTEXITCODE

        $exitCode|Should Not Be 0
        (ConvertTo-TestDiagnosticText -Output $output)|Should Match 'update-ref.*refs/stash'
        (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','HEAD'))|Should Be $headBefore
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('status','--porcelain'))-join"`n")|Should Be $statusBefore
        (Get-FileHash -LiteralPath $indexPath -Algorithm SHA256).Hash|Should Be $indexBefore
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($excludePath))|Should Be $excludeBefore
        Test-Path -LiteralPath (Join-Path $targetRoot 'AGENTS.md')|Should Be $false
        Test-Path -LiteralPath (Join-Path $targetRoot $script:ManifestPath)|Should Be $false
        @(Invoke-TestGit -Repository $targetRoot -Arguments @('stash','list','--format=%gs')|Where-Object{$_-match'PersonalAgent$'}).Count|Should Be 0
    }

    # Scenario: A target repository cannot store recovery evidence after an external actor marks a newly created target read-only.
    # Purpose: Preserve the third-state file and journal while reversing every unaffected operation.
    It 'InterT92a_preserves_read_only_drift_when_personal_agent_stash_store_fails' {
        # Given
        New-TestConfiguration -Path $configurationPath
        $wrapperRoot = Join-Path $TestDrive 'git-wrapper'
        New-Item -ItemType Directory -Force -Path $wrapperRoot | Out-Null
        $realGit = (Get-Command git.exe).Source
        $findString = Join-Path $env:SystemRoot 'System32\findstr.exe'
        $attributeExecutable = Join-Path $env:SystemRoot 'System32\attrib.exe'
        $agentPath = Join-Path $targetRoot 'AGENTS.md'
        $powerShellExe = $script:TestPowerShellExecutable
        $manifestPath = Join-Path $targetRoot $script:ManifestPath.Replace('/','\')
        $indexPath = Join-Path $targetRoot '.git\index'
        $excludePath = Join-Path $targetRoot '.git\info\exclude'
        $captureBeforePath = Join-Path $wrapperRoot 'target-before-readonly.json'
        $captureAfterPath = Join-Path $wrapperRoot 'target-after-readonly.json'
        $appliedExcludePath = Join-Path $wrapperRoot 'exclude-after-mutation.bin'
        $captureScriptPath = Join-Path $wrapperRoot 'capture-target-evidence.ps1'
        $bootstrapText = [System.IO.File]::ReadAllText($script:BootstrapScript)
        $prefixEnd = $bootstrapText.IndexOf('$syncStartPath = ', [StringComparison]::Ordinal)
        if ($prefixEnd -lt 0) { throw 'Could not find the bootstrap definition prefix boundary for target evidence.' }
        $bootstrapRoot = Split-Path -Parent $script:BootstrapScript
        $bootstrapRootLiteral = "'" + $bootstrapRoot.Replace("'", "''") + "'"
        $capturePrefix = $bootstrapText.Substring(0, $prefixEnd).Replace('$PSScriptRoot', $bootstrapRootLiteral)
        $captureBody = @'
$evidencePath = [string]$env:SYP214_FILE_EVIDENCE_PATH
if ([string]::IsNullOrWhiteSpace($evidencePath)) { throw 'SYP214 file evidence path was not set.' }
$path = Join-Path $TargetRoot 'AGENTS.md'
$handle = [CodexAiInstructions.NativeFileMutation]::OpenForMetadata($TargetRoot, $path, 'AGENTS.md')
$stream = $null
try {
    $stream = [System.IO.FileStream]::new($handle, [System.IO.FileAccess]::Read)
    $handle = $null
    [byte[]]$bytes = Read-TargetMutationStreamBytes -Stream $stream
    $record = [ordered]@{
        bytesBase64 = [Convert]::ToBase64String($bytes)
        length = [long]$bytes.Length
        sha256 = Get-ByteArraySha256 -Bytes $bytes
        nativeIdentity = [CodexAiInstructions.NativeFileMutation]::GetFileIdentity($stream.SafeFileHandle)
        dacl = Get-FileDaclJournalRecord -Handle $stream.SafeFileHandle
        readOnly = [bool][CodexAiInstructions.NativeFileMutation]::GetReadOnly($stream.SafeFileHandle)
    }
    [System.IO.File]::WriteAllText($evidencePath, (ConvertTo-Json -InputObject $record -Depth 8), [System.Text.UTF8Encoding]::new($false))
}
finally {
    if ($null -ne $stream) { $stream.Dispose() }
    if ($null -ne $handle) { $handle.Dispose() }
}
'@
        [System.IO.File]::WriteAllText($captureScriptPath, $capturePrefix + "`n" + $captureBody, [System.Text.UTF8Encoding]::new($false))
        $gitWrapper = @"
@echo off
echo %* | "$findString" /C:"update-ref --create-reflog" >nul
if errorlevel 1 goto forward
echo %* | "$findString" /C:" refs/stash " >nul
if errorlevel 1 goto forward
copy /b "$excludePath" "$appliedExcludePath" >nul
if errorlevel 1 exit /b 85
set "SYP214_FILE_EVIDENCE_PATH=$captureBeforePath"
"$powerShellExe" -NoProfile -ExecutionPolicy Bypass -File "$captureScriptPath" -TargetRoot "$targetRoot"
if errorlevel 1 exit /b 87
"$attributeExecutable" +R "$agentPath"
if errorlevel 1 exit /b 88
set "SYP214_FILE_EVIDENCE_PATH=$captureAfterPath"
"$powerShellExe" -NoProfile -ExecutionPolicy Bypass -File "$captureScriptPath" -TargetRoot "$targetRoot"
if errorlevel 1 exit /b 89
exit /b 86
:forward
"$realGit" %*
exit /b %errorlevel%
"@
        $gitWrapperPath = Join-Path $wrapperRoot 'git.cmd'
        Set-TestText -Path $gitWrapperPath -Value $gitWrapper
        $headBefore = Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', 'HEAD')
        $statusBefore = @(Invoke-TestGit -Repository $targetRoot -Arguments @('status', '--porcelain')) -join "`n"
        $indexBefore = (Get-FileHash -LiteralPath $indexPath -Algorithm SHA256).Hash.ToLowerInvariant()
        [byte[]]$excludeBytesBefore = [System.IO.File]::ReadAllBytes($excludePath)

        # When
        $arguments = @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script:BootstrapScript,
            '-SourceArchivePath', $sourceArchive,
            '-ConfigurationPath', $configurationPath,
            '-ProvenancePath', $script:TestProvenancePath,
            '-TargetRoot', $targetRoot,
            '-GitExecutable', $gitWrapperPath
        )
        $output = & $powerShellExe @arguments 2>&1
        $exitCode = $LASTEXITCODE

        # Then
        $exitCode | Should Not Be 0
        ($output -join [Environment]::NewLine) | Should Match 'update-ref.*refs/stash'
        (ConvertTo-TestDiagnosticText -Output $output) | Should Match 'ai-instructions-refusal-code=interrupted-install'
        $beforeEvidence = Get-Content -Raw -LiteralPath $captureBeforePath | ConvertFrom-Json
        $afterEvidence = Get-Content -Raw -LiteralPath $captureAfterPath | ConvertFrom-Json
        [byte[]]$beforeBytes = [Convert]::FromBase64String([string]$beforeEvidence.bytesBase64)
        [byte[]]$afterBytes = [Convert]::FromBase64String([string]$afterEvidence.bytesBase64)
        [long]$beforeEvidence.length | Should Be $beforeBytes.Length
        [long]$afterEvidence.length | Should Be $afterBytes.Length
        [long]$afterEvidence.length | Should Be ([long]$beforeEvidence.length)
        [string]$beforeEvidence.sha256 | Should Match '^[0-9a-f]{64}$'
        [string]$afterEvidence.sha256 | Should Be ([string]$beforeEvidence.sha256)
        [string]$beforeEvidence.bytesBase64 | Should Be ([string]$afterEvidence.bytesBase64)
        [string]$beforeEvidence.nativeIdentity | Should Be ([string]$afterEvidence.nativeIdentity)
        $beforeDaclJson = ConvertTo-Json -InputObject $beforeEvidence.dacl -Compress -Depth 8
        $afterDaclJson = ConvertTo-Json -InputObject $afterEvidence.dacl -Compress -Depth 8
        $beforeDaclJson | Should Be $afterDaclJson
        [bool]$beforeEvidence.readOnly | Should Be $false
        [bool]$afterEvidence.readOnly | Should Be $true
        $headAfter = Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', 'HEAD')
        $statusAfter = @(Invoke-TestGit -Repository $targetRoot -Arguments @('status', '--porcelain')) -join "`n"
        $indexAfter = (Get-FileHash -LiteralPath $indexPath -Algorithm SHA256).Hash.ToLowerInvariant()
        [byte[]]$excludeBytesAfter = [System.IO.File]::ReadAllBytes($excludePath)
        [byte[]]$appliedExcludeBytes = [System.IO.File]::ReadAllBytes($appliedExcludePath)
        $personalAgentStashCount = @(Invoke-TestGit -Repository $targetRoot -Arguments @('stash', 'list', '--format=%gs') |
            Where-Object { $_ -match 'PersonalAgent$' }).Count
        $gitDirectory=(@(Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','--absolute-git-dir'))-join'').Trim()
        $transactionRoot=Join-Path $gitDirectory '.ai-instructions-txn'
        $transactions=@(Get-ChildItem -LiteralPath $transactionRoot -Directory -Force -ErrorAction SilentlyContinue)
        $headAfter | Should Be $headBefore
        $statusAfter | Should Match '^\?\? AGENTS\.md$'
        $indexAfter | Should Be $indexBefore
        [Convert]::ToBase64String($appliedExcludeBytes) | Should Not Be ([Convert]::ToBase64String($excludeBytesBefore))
        [Convert]::ToBase64String($excludeBytesAfter) | Should Be ([Convert]::ToBase64String($excludeBytesBefore))
        Test-Path -LiteralPath (Join-Path $targetRoot 'AGENTS.md') | Should Be $true
        (Get-Item -Force -LiteralPath (Join-Path $targetRoot 'AGENTS.md')).IsReadOnly | Should Be $true
        Test-Path -LiteralPath $manifestPath | Should Be $false
        $personalAgentStashCount | Should Be 0
        $transactions.Count | Should Be 1
        Test-Path -LiteralPath (Join-Path $transactions[0].FullName 'journal.json') -PathType Leaf | Should Be $true
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try {
            $beforeBytesHash = [BitConverter]::ToString($sha.ComputeHash($beforeBytes)).Replace('-', '').ToLowerInvariant()
            $afterBytesHash = [BitConverter]::ToString($sha.ComputeHash($afterBytes)).Replace('-', '').ToLowerInvariant()
            $beforeDaclHash = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($beforeDaclJson))).Replace('-', '').ToLowerInvariant()
            $afterDaclHash = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($afterDaclJson))).Replace('-', '').ToLowerInvariant()
        }
        finally { $sha.Dispose() }
        [string]$beforeEvidence.sha256 | Should Be $beforeBytesHash
        [string]$afterEvidence.sha256 | Should Be $afterBytesHash
        $witness = [ordered]@{
            scenario = 'InterT92_external_readonly_rollback'
            file = [ordered]@{
                before = [ordered]@{ nativeIdentity = [string]$beforeEvidence.nativeIdentity; sha256 = [string]$beforeEvidence.sha256; length = [long]$beforeEvidence.length; daclSha256 = $beforeDaclHash; readOnly = [bool]$beforeEvidence.readOnly }
                after = [ordered]@{ nativeIdentity = [string]$afterEvidence.nativeIdentity; sha256 = [string]$afterEvidence.sha256; length = [long]$afterEvidence.length; daclSha256 = $afterDaclHash; readOnly = [bool]$afterEvidence.readOnly }
                sameBytes = ([string]$beforeEvidence.sha256 -ceq [string]$afterEvidence.sha256)
                sameIdentity = ([string]$beforeEvidence.nativeIdentity -ceq [string]$afterEvidence.nativeIdentity)
                sameDacl = ($beforeDaclJson -ceq $afterDaclJson)
            }
            repository = [ordered]@{ headPreserved = ($headAfter -ceq $headBefore); expectedThirdStateStatus = ($statusAfter -match '^\?\? AGENTS\.md$'); indexPreserved = ($indexAfter -ceq $indexBefore); excludePreserved = ([Convert]::ToBase64String($excludeBytesAfter) -ceq [Convert]::ToBase64String($excludeBytesBefore)); targetRetained = (Test-Path -LiteralPath $agentPath); manifestRemoved = (-not (Test-Path -LiteralPath $manifestPath)); journalRetained = ($transactions.Count -eq 1); personalAgentStashCount = $personalAgentStashCount }
            verified = $true
        }
        [Console]::WriteLine('SYP214 readonly rollback witness ' + (ConvertTo-Json -InputObject $witness -Depth 8 -Compress))
    }
    }

    # Scenario: Git reports stash store success but an external process replaces the managed manifest afterward.
    # Purpose: Detect drift, restore unaffected transaction paths, and preserve the external manifest instead of deleting it.
    It 'InterT93_rolls_back_when_stash_store_changes_only_manifest_bytes' {
        New-TestConfiguration -Path $configurationPath
        $wrapperRoot = Join-Path $TestDrive 'git-manifest-tamper-wrapper'
        New-Item -ItemType Directory -Force -Path $wrapperRoot | Out-Null
        $realGit = (Get-Command git -CommandType Application | Select-Object -First 1).Source.Replace("'","''")
        $manifestPath = Join-Path $targetRoot $script:ManifestPath.Replace('/','\')
        $excludePath = Join-Path $targetRoot '.git\info\exclude'
        $excludeBefore = [System.IO.File]::ReadAllBytes($excludePath)
        $escapedManifestPath = $manifestPath.Replace("'","''")
        $gitWrapperPath = New-TestGitWrapper -Root $wrapperRoot -ScriptBody @"
& '$realGit' @GitArguments
if (`$LASTEXITCODE -ne 0) { exit `$LASTEXITCODE }
`$query = ' ' + (`$GitArguments -join ' ') + ' '
if (`$query -like '*update-ref --create-reflog*' -and `$query -like '* refs/stash *') {
    [IO.File]::WriteAllText('$escapedManifestPath', "concurrent-user-manifest-edit`n", [Text.UTF8Encoding]::new(`$false))
}
exit 0
"@
        $headBefore = Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','HEAD')

        $arguments = @(
            '-NoProfile','-ExecutionPolicy','Bypass','-File',$script:BootstrapScript,
            '-SourceArchivePath',$sourceArchive,
            '-ConfigurationPath',$configurationPath,
            '-ProvenancePath',$script:TestProvenancePath,
            '-TargetRoot',$targetRoot,
            '-GitExecutable',$gitWrapperPath
        )
        $output = & $script:TestPowerShellExecutable @arguments 2>&1
        $exitCode = $LASTEXITCODE

        $exitCode | Should Not Be 0
        ($output -join [Environment]::NewLine) | Should Match '(?s)raw bytes.*ai-instructions\.manifest\.json'
        (ConvertTo-TestDiagnosticText -Output $output) | Should Match '(?is)Rollback also failed:.*Target rollback errors:.*\.codex[/\\]ai-instructions\.manifest\.json: Schema-v2 publication state is ambiguous or changed; current files were preserved for manual recovery:.*Recovery files were preserved at:'
        (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','HEAD')) | Should Be $headBefore
        Test-Path -LiteralPath (Join-Path $targetRoot 'AGENTS.md') | Should Be $false
        Test-Path -LiteralPath $manifestPath -PathType Leaf | Should Be $true
        (Get-Content -Raw -LiteralPath $manifestPath).Trim() | Should Be 'concurrent-user-manifest-edit'
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('status','--porcelain','--untracked-files=all')) -join "`n") |
            Should Match '\?\? \.codex/ai-instructions\.manifest\.json'
        [Convert]::ToBase64String([System.IO.File]::ReadAllBytes($excludePath)) | Should Be ([Convert]::ToBase64String($excludeBefore))
        @(Invoke-TestGit -Repository $targetRoot -Arguments @('stash','list','--format=%gs') |
            Where-Object { $_ -match 'PersonalAgent$' }).Count | Should Be 1
    }

    # Scenario: Git reports stash store success but an external process replaces a newly created managed instruction afterward.
    # Purpose: Preserve the external instruction while rolling back the unaffected manifest and shared exclude mutation.
    It 'InterT102_preserves_a_concurrent_managed_file_edit_during_finalization_rollback' {
        New-TestConfiguration -Path $configurationPath
        $wrapperRoot = Join-Path $TestDrive 'git-managed-target-tamper-wrapper'
        New-Item -ItemType Directory -Force -Path $wrapperRoot | Out-Null
        $realGit = (Get-Command git -CommandType Application | Select-Object -First 1).Source.Replace("'","''")
        $agentPath = Join-Path $targetRoot 'AGENTS.md'
        $manifestPath = Join-Path $targetRoot $script:ManifestPath.Replace('/','\')
        $excludePath = Join-Path $targetRoot '.git\info\exclude'
        $excludeBefore = [System.IO.File]::ReadAllBytes($excludePath)
        $escapedAgentPath = $agentPath.Replace("'","''")
        $gitWrapperPath = New-TestGitWrapper -Root $wrapperRoot -ScriptBody @"
& '$realGit' @GitArguments
if (`$LASTEXITCODE -ne 0) { exit `$LASTEXITCODE }
`$query = ' ' + (`$GitArguments -join ' ') + ' '
if (`$query -like '*update-ref --create-reflog*' -and `$query -like '* refs/stash *') {
    [IO.File]::WriteAllText('$escapedAgentPath', "concurrent-user-agent-edit`n", [Text.UTF8Encoding]::new(`$false))
}
exit 0
"@
        $headBefore = Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','HEAD')

        $arguments = @(
            '-NoProfile','-ExecutionPolicy','Bypass','-File',$script:BootstrapScript,
            '-SourceArchivePath',$sourceArchive,
            '-ConfigurationPath',$configurationPath,
            '-ProvenancePath',$script:TestProvenancePath,
            '-TargetRoot',$targetRoot,
            '-GitExecutable',$gitWrapperPath
        )
        $output = & $script:TestPowerShellExecutable @arguments 2>&1
        $exitCode = $LASTEXITCODE

        $exitCode | Should Not Be 0
        ($output -join [Environment]::NewLine) | Should Match '(?s)raw bytes.*AGENTS\.md'
        (ConvertTo-TestDiagnosticText -Output $output) | Should Match '(?is)Rollback also failed:.*Target rollback errors:.*AGENTS\.md: Schema-v2 publication state is ambiguous or changed; current files were preserved for manual recovery:.*Recovery files were preserved at:'
        (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','HEAD')) | Should Be $headBefore
        Test-Path -LiteralPath $agentPath -PathType Leaf | Should Be $true
        (Get-Content -Raw -LiteralPath $agentPath).Trim() | Should Be 'concurrent-user-agent-edit'
        Test-Path -LiteralPath $manifestPath | Should Be $false
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('status','--porcelain','--untracked-files=all')) -join "`n") |
            Should Match '\?\? AGENTS\.md'
        [Convert]::ToBase64String([System.IO.File]::ReadAllBytes($excludePath)) | Should Be ([Convert]::ToBase64String($excludeBefore))
        @(Invoke-TestGit -Repository $targetRoot -Arguments @('stash','list','--format=%gs') |
            Where-Object { $_ -match 'PersonalAgent$' }).Count | Should Be 1
    }

    # Scenario: A caller force-stages the personal managed manifest as an index-only addition.
    # Purpose: Remove the reserved index entry without creating an empty commit, then rebuild a valid ignored manifest.
    It 'InterT94_self_heals_an_index_only_force_staged_manifest' {
        # Given
        Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot
        $manifestPath = Join-Path $targetRoot $script:ManifestPath
        [System.IO.File]::AppendAllText($manifestPath, "`n")
        Invoke-TestGit -Repository $targetRoot -Arguments @('add', '--force', '--', $script:ManifestPath.Replace('\','/')) | Out-Null
        $headBefore = Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', 'HEAD')
        Set-TestText -Path (Join-Path $sourceRoot '.codex\AGENTS.en.md') -Value '# Codex English Base v2'
        Compress-TestSource -SourceRoot $sourceRoot -ArchivePath $sourceArchive

        # When
        $output = Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $targetRoot

        # Then
        (Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse', 'HEAD')) | Should Be $headBefore
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('ls-files','--',$script:ManifestPath)) -join '') | Should BeNullOrEmpty
        (@(Invoke-TestGit -Repository $targetRoot -Arguments @('status', '--porcelain')) -join "`n") | Should BeNullOrEmpty
        (Get-Content -Raw -LiteralPath (Join-Path $targetRoot 'AGENTS.md')).Trim() | Should Be '# Codex English Base v2'
        (Get-Content -Raw -Encoding UTF8 -LiteralPath $manifestPath | ConvertFrom-Json).schemaVersion | Should Be 2
        ($output -join [Environment]::NewLine) | Should Match 'Backed up and migrated.*ai-instructions\.manifest\.json'
        ($output -join [Environment]::NewLine) | Should Match 'index-only remediation required no commit'
    }

    # Scenario: Another worktree holds the repository-wide personal runtime transaction lock.
    # Purpose: Serialize shared stash and info/exclude mutation before any target bytes are changed.
    It 'InterT95_fails_closed_when_the_repository_runtime_lock_is_held' {
        $commonGitDirectory = (@(Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','--git-common-dir')) -join '').Trim()
        if (-not [System.IO.Path]::IsPathRooted($commonGitDirectory)) { $commonGitDirectory = Join-Path $targetRoot $commonGitDirectory }
        $runtimeLockPath = Join-Path ([System.IO.Path]::GetFullPath($commonGitDirectory)) 'codex-ai-instructions.lock'
        $lockStream = [System.IO.File]::Open($runtimeLockPath,[System.IO.FileMode]::OpenOrCreate,[System.IO.FileAccess]::ReadWrite,[System.IO.FileShare]::None)
        try {
            $arguments = @('-NoProfile','-ExecutionPolicy','Bypass','-File',$script:BootstrapScript,'-SourceArchivePath',$sourceArchive,'-ConfigurationPath',$configurationPath,'-ProvenancePath',$script:TestProvenancePath,'-TargetRoot',$targetRoot)
            $output = & $script:TestPowerShellExecutable @arguments 2>&1
            $exitCode = $LASTEXITCODE
        }
        finally {
            $lockStream.Dispose()
        }

        $exitCode | Should Not Be 0
        ($output -join [Environment]::NewLine) | Should Match 'another AI instruction repository operation is already running'
        Test-Path -LiteralPath (Join-Path $targetRoot 'AGENTS.md') | Should Be $false
        Test-Path -LiteralPath (Join-Path $targetRoot $script:ManifestPath) | Should Be $false
    }

    # Scenario: Another Git process already owns the active worktree index lock.
    # Purpose: Stop before index preflight or target mutation instead of racing a product staging operation.
    It 'InterT100_fails_closed_when_the_product_index_lock_is_held' {
        $indexPath = (@(Invoke-TestGit -Repository $targetRoot -Arguments @('rev-parse','--git-path','index')) -join '').Trim()
        if (-not [System.IO.Path]::IsPathRooted($indexPath)) { $indexPath = Join-Path $targetRoot $indexPath }
        $indexLockPath = [System.IO.Path]::GetFullPath($indexPath) + '.lock'
        $indexLockStream = [System.IO.File]::Open($indexLockPath,[System.IO.FileMode]::CreateNew,[System.IO.FileAccess]::ReadWrite,[System.IO.FileShare]::None)
        try {
            $arguments = @('-NoProfile','-ExecutionPolicy','Bypass','-File',$script:BootstrapScript,'-SourceArchivePath',$sourceArchive,'-ConfigurationPath',$configurationPath,'-ProvenancePath',$script:TestProvenancePath,'-TargetRoot',$targetRoot)
            $output = & $script:TestPowerShellExecutable @arguments 2>&1
            $exitCode = $LASTEXITCODE
        }
        finally {
            $indexLockStream.Dispose()
            Remove-Item -LiteralPath $indexLockPath -Force
        }

        $exitCode | Should Not Be 0
        ($output -join [Environment]::NewLine) | Should Match 'Git index is being changed by another process'
        Test-Path -LiteralPath (Join-Path $targetRoot 'AGENTS.md') | Should Be $false
        Test-Path -LiteralPath (Join-Path $targetRoot $script:ManifestPath) | Should Be $false
    }

    # Scenario: The shared Git info directory is replaced with a junction to a location outside the repository metadata.
    # Purpose: Reject an unsafe exclude ancestor before fan-out can write through the junction.
    # Windows-only: the fixture replaces .git/info with an NTFS junction and asserts reparse-point confinement.
    It 'InterT72_rejects_a_reparse_backed_shared_Git_info_directory' -Skip:(-not $script:IsWindowsHost) {
        $gitInfoPath = Join-Path $targetRoot '.git\info'
        $outsideInfoPath = Join-Path $TestDrive 'outside-bootstrap-git-info'
        Move-Item -LiteralPath $gitInfoPath -Destination $outsideInfoPath
        $outsideExcludePath = Join-Path $outsideInfoPath 'exclude'
        $outsideBytesBefore = [System.IO.File]::ReadAllBytes($outsideExcludePath)
        New-Item -ItemType Junction -Path $gitInfoPath -Target $outsideInfoPath | Out-Null

        $arguments = @('-NoProfile','-ExecutionPolicy','Bypass','-File',$script:BootstrapScript,'-SourceArchivePath',$sourceArchive,'-ConfigurationPath',$configurationPath,'-ProvenancePath',$script:TestProvenancePath,'-TargetRoot',$targetRoot)
        $output = & $script:TestPowerShellExecutable @arguments 2>&1

        $LASTEXITCODE | Should Not Be 0
        ($output -join [Environment]::NewLine) | Should Match '(?is)unsafe shared Git exclude mutation path.*non-reparse'
        [System.IO.File]::ReadAllBytes($outsideExcludePath) | Should Be $outsideBytesBefore
        Test-Path -LiteralPath (Join-Path $targetRoot 'AGENTS.md') | Should Be $false
        Test-Path -LiteralPath (Join-Path $targetRoot $script:ManifestPath) | Should Be $false
    }

    # Scenario: The target is a Git work tree without an initial commit.
    # Purpose: Stop before mutation when Git cannot isolate or roll back a generated commit safely.
    It 'InterT04_skips_an_unborn_repository_before_target_mutation' {
        # Given
        $unbornRoot = Join-Path $TestDrive 'unborn-target'
        New-Item -ItemType Directory -Force -Path $unbornRoot | Out-Null
        Invoke-TestGit -Repository $unbornRoot -Arguments @('init', '--quiet') | Out-Null
        Invoke-TestGit -Repository $unbornRoot -Arguments @('remote', 'add', 'origin', $script:TestRepositoryUrl) | Out-Null

        # When
        $output = Invoke-BootstrapScript -SourceArchivePath $sourceArchive -TargetRoot $unbornRoot

        # Then
        ($output -join [Environment]::NewLine) | Should Match 'target repository has no commit'
        Test-Path -LiteralPath (Join-Path $unbornRoot 'AGENTS.md') | Should Be $false
        Test-Path -LiteralPath (Join-Path $unbornRoot $script:ManifestPath) | Should Be $false
        (@(Invoke-TestGit -Repository $unbornRoot -Arguments @('status', '--porcelain')) -join "`n") | Should Be ''
    }
}

Describe 'SYP214 read-only rollback drift preservation' {
    BeforeEach {
        $scenarioRoot = Join-Path $TestDrive ('readonly-rollback-' + [guid]::NewGuid().ToString('N'))
        $probeRoot = Join-Path $scenarioRoot 'consumer'
        New-TestRepository -Path $probeRoot
        $managedParent = Join-Path $probeRoot 'managed'
        New-Item -ItemType Directory -Force -Path $managedParent | Out-Null
        $backupRoot = Join-Path $scenarioRoot 'backup'
        $wrapperPath = Join-Path $scenarioRoot 'rollback-drift-probe.ps1'
        $resultPath = Join-Path $scenarioRoot 'result.json'
    }

    # Scenario: A read-only transaction-created file has concurrent ownership evidence beyond its original publication.
    # Purpose: Refuse to delete drifted bytes or metadata, preserve unknown publication debris, and restore unaffected snapshot paths.
    # Windows-only: every case exercises Windows DACL, read-only attributes, native file identity, or share-bound rollback semantics.
    It 'InterT118_preserves_external_target_evidence_for_<Case>_during_read_only_rollback' -Skip:(-not $script:IsWindowsHost) -TestCases @(
        @{ Case = 'later-bytes' },
        @{ Case = 'replacement-identity' },
        @{ Case = 'dacl-drift' },
        @{ Case = 'stage-and-tombstone' },
        @{ Case = 'parent-replacement' }
    ) {
        param([Parameter(Mandatory = $true)][string] $Case)

        # Given
        $targetPath = Join-Path $managedParent 'new.md'
        $wrapperText = @'
param(
    [Parameter(Mandatory = $true)][string] $BootstrapScript,
    [Parameter(Mandatory = $true)][string] $ProbeRoot,
    [Parameter(Mandatory = $true)][string] $BackupRoot,
    [Parameter(Mandatory = $true)][string] $Case,
    [Parameter(Mandatory = $true)][string] $ResultPath
)
$bootstrapText = [System.IO.File]::ReadAllText($BootstrapScript)
$prefixEnd = $bootstrapText.IndexOf('$targetRootPath = Get-FullPathWithoutTrailingSeparator', [StringComparison]::Ordinal)
if ($prefixEnd -lt 0) { throw 'Could not find the bootstrap definition prefix boundary.' }
$bootstrapRoot = Split-Path -Parent $BootstrapScript
$bootstrapRootLiteral = "'" + $bootstrapRoot.Replace("'", "''") + "'"
$bootstrapPrefix = [scriptblock]::Create($bootstrapText.Substring(0, $prefixEnd).Replace('$PSScriptRoot', $bootstrapRootLiteral))
. $bootstrapPrefix -TargetRoot $ProbeRoot -UserHome $ProbeRoot -GitExecutable 'git' | Out-Null

function Get-ProbeFileEvidence {
    param([string] $Root, [string] $Path, [string] $RelativePath)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    $handle = [CodexAiInstructions.NativeFileMutation]::OpenForMetadata($Root, $Path, $RelativePath)
    $stream = $null
    try {
        $stream = [System.IO.FileStream]::new($handle, [System.IO.FileAccess]::Read)
        $handle = $null
        [byte[]]$bytes = Read-TargetMutationStreamBytes -Stream $stream
        return [pscustomobject][ordered]@{
            bytesBase64 = [Convert]::ToBase64String($bytes)
            sha256 = Get-ByteArraySha256 -Bytes $bytes
            length = [long]$bytes.Length
            identity = [CodexAiInstructions.NativeFileMutation]::GetFileIdentity($stream.SafeFileHandle)
            dacl = Get-FileDaclJournalRecord -Handle $stream.SafeFileHandle
            readOnly = [bool][CodexAiInstructions.NativeFileMutation]::GetReadOnly($stream.SafeFileHandle)
            attributes = [uint32][System.IO.File]::GetAttributes($Path)
        }
    }
    finally {
        if ($null -ne $stream) { $stream.Dispose() }
        if ($null -ne $handle) { $handle.Dispose() }
    }
}

function Set-ProbeFileReadOnly {
    param([string] $Root, [string] $Path, [string] $RelativePath, [bool] $ReadOnly)
    $handle = [CodexAiInstructions.NativeFileMutation]::OpenForMetadata($Root, $Path, $RelativePath)
    try { [CodexAiInstructions.NativeFileMutation]::SetReadOnly($handle, $ReadOnly) }
    finally { $handle.Dispose() }
}

$targetParent = Join-Path $ProbeRoot 'managed'
$targetPath = Join-Path $targetParent 'new.md'
$unaffectedParent = Join-Path $ProbeRoot 'unaffected'
$unaffectedPath = Join-Path $unaffectedParent 'unaffected.md'
$relativePath = 'managed/new.md'
$unaffectedRelativePath = 'unaffected/unaffected.md'
if ($Case -eq 'parent-replacement') {
    $renameProbe = Join-Path $ProbeRoot 'rename-capability'
    $renameProbeMoved = Join-Path $ProbeRoot 'rename-capability-moved'
    New-Item -ItemType Directory -Path $renameProbe | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $renameProbe 'proof.txt'), 'directory move capability')
    Move-Item -LiteralPath $renameProbe -Destination $renameProbeMoved -ErrorAction Stop
    Move-Item -LiteralPath $renameProbeMoved -Destination $renameProbe -ErrorAction Stop
}
$newBytes = (New-Object System.Text.UTF8Encoding($false)).GetBytes('# transaction managed bytes')
$unaffectedOriginalBytes = (New-Object System.Text.UTF8Encoding($false)).GetBytes('# original unaffected bytes' + "`n")
New-Item -ItemType Directory -Force -Path $unaffectedParent | Out-Null
[System.IO.File]::WriteAllBytes($unaffectedPath, $unaffectedOriginalBytes)
$unaffectedOriginalEvidence = Get-ProbeFileEvidence -Root $ProbeRoot -Path $unaffectedPath -RelativePath $unaffectedRelativePath
$unaffectedOriginalDaclJson = ConvertTo-Json -InputObject $unaffectedOriginalEvidence.dacl -Compress -Depth 8
$context = New-ProjectPublicationContext -Repository $ProbeRoot
$script:ProjectPublicationContext = $context
Set-ProjectPublicationFileBytes -RelativePath $relativePath -Bytes $newBytes
Set-ProjectPublicationFileBytes -RelativePath $unaffectedRelativePath `
    -Bytes ((New-Object System.Text.UTF8Encoding($false)).GetBytes('# changed unaffected bytes'))
$context.RepositoryIndexLock = Open-RepositoryIndexTransactionLock -Repository $ProbeRoot
$observedAfterBreakpoint = $null
if ($Case -eq 'parent-replacement') {
    $global:Syp214ObservedAfterRoot = $ProbeRoot
    $global:Syp214ObservedAfterPath = $targetPath
    $global:Syp214ObservedAfterRelativePath = $relativePath
    $global:Syp214ObservedAfterBound = $false
    $observedAfterBreakpoint = Set-PSBreakpoint -Command Get-RepositoryTransactionObservedAfter -Action {
        if (-not $global:Syp214ObservedAfterBound -and (Test-Path -LiteralPath $global:Syp214ObservedAfterPath -PathType Leaf)) {
            $handle = [CodexAiInstructions.NativeFileMutation]::OpenForMetadata(
                $global:Syp214ObservedAfterRoot, $global:Syp214ObservedAfterPath, $global:Syp214ObservedAfterRelativePath)
            try { [CodexAiInstructions.NativeFileMutation]::SetReadOnly($handle, $true) }
            finally { $handle.Dispose() }
            $global:Syp214ObservedAfterBound = $true
        }
    }
}
try { Start-RepositoryInstallTransaction -Context $context }
finally {
    if ($null -ne $observedAfterBreakpoint) { Remove-PSBreakpoint -Breakpoint $observedAfterBreakpoint -ErrorAction SilentlyContinue }
    Remove-Variable -Name Syp214ObservedAfterRoot,Syp214ObservedAfterPath,Syp214ObservedAfterRelativePath,`
        Syp214ObservedAfterBound -Scope Global -ErrorAction SilentlyContinue
}
$targetOperation = @($context.CurrentJournal.operations | Where-Object { [string]$_.target.value -ceq $relativePath })[0]
$appliedEvidence = Get-ProbeFileEvidence -Root $ProbeRoot -Path $targetPath -RelativePath $relativePath
$debris = [ordered]@{}
switch ($Case) {
    'later-bytes' {
        Set-ProbeFileReadOnly -Root $ProbeRoot -Path $targetPath -RelativePath $relativePath -ReadOnly $false
        [System.IO.File]::WriteAllBytes($targetPath, (New-Object System.Text.UTF8Encoding($false)).GetBytes('# external later bytes'))
    }
    'replacement-identity' {
        Set-ProbeFileReadOnly -Root $ProbeRoot -Path $targetPath -RelativePath $relativePath -ReadOnly $false
        $replacementPath = Join-Path $targetParent 'replacement.md'
        [System.IO.File]::WriteAllBytes($replacementPath, $newBytes)
        $replacementHandle = [CodexAiInstructions.NativeFileMutation]::OpenForMetadata(
            $ProbeRoot, $replacementPath, 'managed/replacement.md')
        try {
            $replacementIdentity = [CodexAiInstructions.NativeFileMutation]::GetFileIdentity($replacementHandle)
        }
        finally { $replacementHandle.Dispose() }
        if ([string]$replacementIdentity -ceq [string]$appliedEvidence.identity) {
            throw 'A concurrently existing replacement did not have a distinct native file identity.'
        }
        Remove-Item -LiteralPath $targetPath -Force
        Move-Item -LiteralPath $replacementPath -Destination $targetPath -ErrorAction Stop
    }
    'dacl-drift' {
        $targetAcl = Get-Acl -LiteralPath $targetPath
        $targetAcl.SetAccessRuleProtection(-not [bool]$targetAcl.AreAccessRulesProtected, $true)
        Set-Acl -LiteralPath $targetPath -AclObject $targetAcl
    }
    'stage-and-tombstone' {
        $stagePath = Join-Path $targetParent '.syp214-external-stage'
        $tombstonePath = Join-Path $targetParent '.syp214-external-tomb'
        [System.IO.File]::WriteAllBytes($stagePath, (New-Object System.Text.UTF8Encoding($false)).GetBytes('# unknown stage owner'))
        [System.IO.File]::WriteAllBytes($tombstonePath, (New-Object System.Text.UTF8Encoding($false)).GetBytes('# unknown tombstone owner'))
        $debris.stagePath = $stagePath
        $debris.tombstonePath = $tombstonePath
    }
    'parent-replacement' { }
    default { throw "Unsupported probe case: $Case" }
}
if ($Case -ne 'parent-replacement') {
    Set-ProbeFileReadOnly -Root $ProbeRoot -Path $targetPath -RelativePath $relativePath -ReadOnly $true
}
$before = Get-ProbeFileEvidence -Root $ProbeRoot -Path $targetPath -RelativePath $relativePath
$appliedIdentity = [string]$appliedEvidence.identity
$appliedSha256 = Get-ByteArraySha256 -Bytes $newBytes
$publicationDaclJson = ConvertTo-Json -InputObject $targetOperation.observedAfter.dacl -Compress -Depth 8
$publicationDacl = [CodexAiInstructions.NativeFileMutation]::DaclEquals(
    (ConvertFrom-FileDaclJournalRecord $targetOperation.observedAfter.dacl),
    (ConvertFrom-FileDaclJournalRecord (Get-ProbeFileEvidence -Root $ProbeRoot -Path $targetPath -RelativePath $relativePath).dacl))
$parentIdentityBefore = [CodexAiInstructions.NativeFileMutation]::GetDirectoryIdentity($targetParent)
$debrisBefore = [ordered]@{}
foreach ($debrisName in @('stage','tombstone')) {
    if ($debris.Contains($debrisName + 'Path')) {
        $debrisRelative = 'managed/' + [System.IO.Path]::GetFileName([string]$debris[$debrisName + 'Path'])
        $debrisBefore[$debrisName] = Get-ProbeFileEvidence -Root $ProbeRoot `
            -Path ([string]$debris[$debrisName + 'Path']) -RelativePath $debrisRelative
    }
}

$restoreError = $null
$swapFired = $false
$swapSucceeded = $false
$swapBlocked = $false
$swapError = $null
$breakpoint = $null
if ($Case -eq 'parent-replacement') {
    $savedParent = Join-Path $ProbeRoot 'managed-saved'
    $global:Syp214ReadOnlyParent = $targetParent
    $global:Syp214ReadOnlySavedParent = $savedParent
    $global:Syp214ReadOnlyRoot = $ProbeRoot
    $global:Syp214ReadOnlySwapFired = $false
    $global:Syp214ReadOnlySwapSucceeded = $false
    $global:Syp214ReadOnlySwapError = $null
    $breakpoint = Set-PSBreakpoint -Command Remove-PlatformOwnedFile -Action {
        if (-not $global:Syp214ReadOnlySwapFired) {
            $global:Syp214ReadOnlySwapFired = $true
            $oldPath = Join-Path $global:Syp214ReadOnlyParent 'new.md'
            try {
                $handle = [CodexAiInstructions.NativeFileMutation]::OpenForMetadata(
                    $global:Syp214ReadOnlyRoot, $oldPath, 'managed/new.md')
                try { [CodexAiInstructions.NativeFileMutation]::SetReadOnly($handle, $false) }
                finally { $handle.Dispose() }
                Move-Item -LiteralPath $global:Syp214ReadOnlyParent -Destination $global:Syp214ReadOnlySavedParent -ErrorAction Stop
                New-Item -ItemType Directory -Path $global:Syp214ReadOnlyParent -ErrorAction Stop | Out-Null
                Move-Item -LiteralPath (Join-Path $global:Syp214ReadOnlySavedParent 'new.md') `
                    -Destination (Join-Path $global:Syp214ReadOnlyParent 'new.md') -ErrorAction Stop
                $newPath = Join-Path $global:Syp214ReadOnlyParent 'new.md'
                $handle = [CodexAiInstructions.NativeFileMutation]::OpenForMetadata(
                    $global:Syp214ReadOnlyRoot, $newPath, 'managed/new.md')
                try { [CodexAiInstructions.NativeFileMutation]::SetReadOnly($handle, $true) }
                finally { $handle.Dispose() }
                $global:Syp214ReadOnlySwapSucceeded = $true
            }
            catch { $global:Syp214ReadOnlySwapError = $_.Exception.GetType().FullName }
        }
    }
}
try { Invoke-RepositoryTransactionRollback -Context $context }
catch { $restoreError = $_.Exception.Message }
finally {
    if ($Case -eq 'parent-replacement') {
        $swapFired = [bool]$global:Syp214ReadOnlySwapFired
        $swapSucceeded = [bool]$global:Syp214ReadOnlySwapSucceeded
        $swapBlocked = ($null -ne $global:Syp214ReadOnlySwapError)
        if (-not $swapSucceeded -and (Test-Path -LiteralPath $targetPath -PathType Leaf)) {
            Set-ProbeFileReadOnly -Root $ProbeRoot -Path $targetPath -RelativePath $relativePath -ReadOnly $true
        }
    }
    if ($null -ne $breakpoint) { Remove-PSBreakpoint -Breakpoint $breakpoint -ErrorAction SilentlyContinue }
    Close-RepositoryIndexTransactionLock -Lock $context.RepositoryIndexLock
    $script:ProjectPublicationContext = $null
    Remove-Variable -Name Syp214ReadOnlyParent,Syp214ReadOnlySavedParent,Syp214ReadOnlyRoot,`
        Syp214ReadOnlySwapFired,Syp214ReadOnlySwapSucceeded,Syp214ReadOnlySwapError -Scope Global -ErrorAction SilentlyContinue
}
$after = Get-ProbeFileEvidence -Root $ProbeRoot -Path $targetPath -RelativePath $relativePath
$unaffectedAfter = Get-ProbeFileEvidence -Root $ProbeRoot -Path $unaffectedPath -RelativePath $unaffectedRelativePath
$afterDacl = if ($null -ne $after) { ConvertTo-Json -InputObject $after.dacl -Compress -Depth 8 } else { $null }
$beforeDacl = ConvertTo-Json -InputObject $before.dacl -Compress -Depth 8
$debrisAfter = [ordered]@{}
foreach ($debrisName in @('stage','tombstone')) {
    if ($debris.Contains($debrisName + 'Path')) {
        $debrisRelative = 'managed/' + [System.IO.Path]::GetFileName([string]$debris[$debrisName + 'Path'])
        $debrisAfter[$debrisName] = Get-ProbeFileEvidence -Root $ProbeRoot `
            -Path ([string]$debris[$debrisName + 'Path']) -RelativePath $debrisRelative
    }
}
$parentIdentityAfter = if (Test-Path -LiteralPath $targetParent -PathType Container) {
    [CodexAiInstructions.NativeFileMutation]::GetDirectoryIdentity($targetParent)
} else { $null }
$result = [ordered]@{
    case = $Case
    restoreFailed = ($null -ne $restoreError)
    targetPreserved = ($null -ne $after -and $before.bytesBase64 -ceq $after.bytesBase64 -and
        $before.sha256 -ceq $after.sha256 -and $before.length -eq $after.length -and
        $before.identity -ceq $after.identity -and $beforeDacl -ceq $afterDacl -and
        [bool]$before.readOnly -eq [bool]$after.readOnly -and [uint32]$before.attributes -eq [uint32]$after.attributes)
    targetBefore = $before
    targetAfter = $after
    appliedIdentity = $appliedIdentity
    appliedSha256 = $appliedSha256
    publicationDacl = $publicationDacl
    publicationDaclJson = $publicationDaclJson
    unaffectedRestored = ($null -ne $unaffectedAfter -and
        $unaffectedAfter.bytesBase64 -ceq [Convert]::ToBase64String($unaffectedOriginalBytes) -and
        (ConvertTo-Json -InputObject $unaffectedAfter.dacl -Compress -Depth 8) -ceq $unaffectedOriginalDaclJson -and
        -not [bool]$unaffectedAfter.readOnly)
    unaffectedAfter = $unaffectedAfter
    unaffectedOriginalBytesBase64 = [Convert]::ToBase64String($unaffectedOriginalBytes)
    unaffectedOriginalDaclJson = $unaffectedOriginalDaclJson
    debrisBefore = $debrisBefore
    debrisAfter = $debrisAfter
    parentIdentityBefore = $parentIdentityBefore
    parentIdentityAfter = $parentIdentityAfter
    parentSwapAttempted = ($Case -eq 'parent-replacement' -and $swapFired)
    parentSwapSucceeded = ($Case -eq 'parent-replacement' -and $swapSucceeded)
    parentSwapBlocked = ($Case -eq 'parent-replacement' -and $swapBlocked)
    targetRemoved = ($null -eq $after)
}
[System.IO.File]::WriteAllText($ResultPath, (ConvertTo-Json -InputObject $result -Depth 14), [System.Text.UTF8Encoding]::new($false))
'@
        Set-TestText -Path $wrapperPath -Value $wrapperText
        # When
        $output = & $script:TestPowerShellExecutable -NoProfile -ExecutionPolicy Bypass -File $wrapperPath `
            -BootstrapScript (Resolve-Path -LiteralPath $script:BootstrapScript).Path -ProbeRoot $probeRoot `
            -BackupRoot $backupRoot -Case $Case -ResultPath $resultPath 2>&1
        $exitCode = $LASTEXITCODE

        # Then
        if ($exitCode -ne 0) {
            $childOutput = @($output | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
            if ($childOutput.Length -gt 12000) {
                $omittedCharacterCount = $childOutput.Length - 12000
                $childOutput = "[... $omittedCharacterCount leading characters omitted ...]`n" +
                    $childOutput.Substring($omittedCharacterCount)
            }
            throw "Read-only rollback probe child exited $exitCode for '$Case'. Combined child output:`n$childOutput"
        }
        $exitCode | Should Be 0
        $result = Get-Content -Raw -LiteralPath $resultPath | ConvertFrom-Json
        $result.case | Should Be $Case
        $result.unaffectedRestored | Should Be $true
        if ($Case -eq 'parent-replacement') {
            $result.parentSwapAttempted | Should Be $true
            if ($result.parentSwapSucceeded) {
                $result.restoreFailed | Should Be $true
                $result.targetBefore.bytesBase64 | Should Be $result.targetAfter.bytesBase64
                $result.targetBefore.sha256 | Should Be $result.targetAfter.sha256
                $result.targetBefore.length | Should Be $result.targetAfter.length
                $result.targetBefore.identity | Should Be $result.targetAfter.identity
                (ConvertTo-Json -InputObject $result.targetBefore.dacl -Compress -Depth 8) |
                    Should Be (ConvertTo-Json -InputObject $result.targetAfter.dacl -Compress -Depth 8)
                $result.targetBefore.readOnly | Should Be $result.targetAfter.readOnly
                $result.targetBefore.attributes | Should Be $result.targetAfter.attributes
                $result.targetRemoved | Should Be $false
                $result.parentIdentityAfter | Should Not Be $result.parentIdentityBefore
            }
            else {
                $result.parentSwapBlocked | Should Be $true
                $result.parentIdentityAfter | Should Be $result.parentIdentityBefore
                if ($result.targetRemoved) {
                    $result.restoreFailed | Should Be $false
                }
                else {
                    $result.restoreFailed | Should Be $true
                    $result.targetBefore.bytesBase64 | Should Be $result.targetAfter.bytesBase64
                    $result.targetBefore.sha256 | Should Be $result.targetAfter.sha256
                    $result.targetBefore.length | Should Be $result.targetAfter.length
                    $result.targetBefore.identity | Should Be $result.targetAfter.identity
                    (ConvertTo-Json -InputObject $result.targetBefore.dacl -Compress -Depth 8) |
                        Should Be (ConvertTo-Json -InputObject $result.targetAfter.dacl -Compress -Depth 8)
                    $result.targetBefore.readOnly | Should Be $result.targetAfter.readOnly
                    $result.targetBefore.attributes | Should Be $result.targetAfter.attributes
                }
            }
        }
        else {
            $result.restoreFailed | Should Be $true
            $result.targetBefore.bytesBase64 | Should Be $result.targetAfter.bytesBase64
            $result.targetBefore.sha256 | Should Be $result.targetAfter.sha256
            $result.targetBefore.length | Should Be $result.targetAfter.length
            $result.targetBefore.identity | Should Be $result.targetAfter.identity
            (ConvertTo-Json -InputObject $result.targetBefore.dacl -Compress -Depth 8) |
                Should Be (ConvertTo-Json -InputObject $result.targetAfter.dacl -Compress -Depth 8)
            $result.targetBefore.readOnly | Should Be $result.targetAfter.readOnly
            $result.targetBefore.attributes | Should Be $result.targetAfter.attributes
            $result.targetRemoved | Should Be $false
        }
        $result.unaffectedAfter.bytesBase64 | Should Be $result.unaffectedOriginalBytesBase64
        (ConvertTo-Json -InputObject $result.unaffectedAfter.dacl -Compress -Depth 8) |
            Should Be $result.unaffectedOriginalDaclJson
        if ($Case -eq 'later-bytes') { $result.targetBefore.sha256 | Should Not Be $result.appliedSha256 }
        if ($Case -eq 'replacement-identity') {
            $result.targetBefore.sha256 | Should Be $result.appliedSha256
            $result.targetBefore.identity | Should Not Be $result.appliedIdentity
        }
        if ($Case -eq 'dacl-drift') {
            $result.targetBefore.sha256 | Should Be $result.appliedSha256
            $result.targetBefore.identity | Should Be $result.appliedIdentity
            $result.publicationDacl | Should Be $false
        }
        if ($Case -eq 'stage-and-tombstone') {
            $result.targetBefore.sha256 | Should Be $result.appliedSha256
            $result.targetBefore.identity | Should Be $result.appliedIdentity
            $result.publicationDacl | Should Be $true
            foreach ($debrisName in @('stage','tombstone')) {
                $beforeDebrisItem = $result.debrisBefore.PSObject.Properties[$debrisName].Value
                $afterDebrisItem = $result.debrisAfter.PSObject.Properties[$debrisName].Value
                $afterDebrisItem.bytesBase64 | Should Be $beforeDebrisItem.bytesBase64
                $afterDebrisItem.sha256 | Should Be $beforeDebrisItem.sha256
                $afterDebrisItem.length | Should Be $beforeDebrisItem.length
                $afterDebrisItem.identity | Should Be $beforeDebrisItem.identity
                (ConvertTo-Json -InputObject $afterDebrisItem.dacl -Compress -Depth 8) |
                    Should Be (ConvertTo-Json -InputObject $beforeDebrisItem.dacl -Compress -Depth 8)
                $afterDebrisItem.readOnly | Should Be $beforeDebrisItem.readOnly
                $afterDebrisItem.attributes | Should Be $beforeDebrisItem.attributes
            }
        }
    }
}

Describe 'bootstrap Unix snapshot routing contract' {
    # Scenario: The bootstrap plans only Instructions and therefore has no project Skill mutation.
    # Purpose: Prove on every test host that Unix snapshot capture cannot fall through to Windows-native metadata APIs.
    It 'InterT120_routes_non_Windows_target_and_exclude_snapshots_through_the_platform_runtime' {
        $tokens = $null
        $parseErrors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile(
            (Resolve-Path -LiteralPath $script:BootstrapScript).Path,
            [ref]$tokens,
            [ref]$parseErrors)
        @($parseErrors).Count | Should Be 0

        $functions = @($ast.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.FunctionDefinitionAst]
        }, $true))
        foreach ($functionName in @('New-TargetMutationSnapshot','New-GitInfoExcludeSnapshot')) {
            $function = @($functions | Where-Object Name -CEQ $functionName)
            $function.Count | Should Be 1
            $functionText = [string]$function[0].Extent.Text
            $functionText | Should Match '\[switch\]\s*\$UsePlatformRuntime'
            $functionText | Should Match 'PlatformState'

            $platformBranches = @($function[0].FindAll({
                param($node)
                $node -is [System.Management.Automation.Language.IfStatementAst] -and
                    $node.Clauses.Count -gt 0 -and
                    [string]$node.Clauses[0].Item1.Extent.Text -match '\$UsePlatformRuntime'
            }, $true))
            $platformBranches.Count | Should Be 1
            $platformText = [string]$platformBranches[0].Clauses[0].Item2.Extent.Text
            $platformText | Should Match 'Open-PlatformDirectory'
            $platformText | Should Match 'Get-AiInstructionsInstallFileState'
            $platformText | Should Not Match 'NativeFileMutation'
        }

        foreach ($commandName in @('New-TargetMutationSnapshot','New-GitInfoExcludeSnapshot')) {
            $productionCalls = @($ast.FindAll({
                param($node)
                $node -is [System.Management.Automation.Language.CommandAst] -and
                    [string]$node.GetCommandName() -ceq $commandName
            }, $true))
            $productionCalls.Count | Should Be 1
            [string]$productionCalls[0].Extent.Text | Should Match '-UsePlatformRuntime:\s*\(\s*(?:\(\s*)?-not\s+\$IsWindows\s*\)'
        }
    }

    if (-not $script:IsWindowsHost) {
        BeforeAll {
            $bootstrapText = [IO.File]::ReadAllText($script:BootstrapScript)
            $prefixEnd = $bootstrapText.IndexOf('$syncStartPath = ',[StringComparison]::Ordinal)
            if ($prefixEnd -lt 0) { throw 'Could not find the bootstrap definition prefix boundary.' }
            $bootstrapRoot = Split-Path -Parent $script:BootstrapScript
            $bootstrapRootLiteral = "'" + $bootstrapRoot.Replace("'","''") + "'"
            $prefixText = $bootstrapText.Substring(0,$prefixEnd).Replace('$PSScriptRoot',$bootstrapRootLiteral)
            . ([scriptblock]::Create($prefixText)) -TargetRoot $TestDrive -UserHome $TestDrive -GitExecutable 'git'
            $tokens = $null
            $parseErrors = $null
            $bootstrapAst = [Management.Automation.Language.Parser]::ParseFile(
                $script:BootstrapScript,[ref]$tokens,[ref]$parseErrors)
            if (@($parseErrors).Count -ne 0) { throw 'Bootstrap script did not parse.' }
            $postBoundaryFunctions = @($bootstrapAst.FindAll({
                param($node)
                $node -is [Management.Automation.Language.FunctionDefinitionAst] -and
                    $node.Extent.StartOffset -gt $prefixEnd
            },$false) | Sort-Object { $_.Extent.StartOffset })
            foreach ($definition in $postBoundaryFunctions) {
                . ([scriptblock]::Create($definition.Extent.Text))
            }
        }

        BeforeEach {
            $unixCaseRoot = Join-Path $TestDrive ('unix-case-' + [guid]::NewGuid().ToString('N'))
            $unixRepository = Join-Path $unixCaseRoot 'repository'
            $unixBackupRoot = Join-Path $unixCaseRoot 'backup'
            New-TestRepository -Path $unixRepository
        }

        # Scenario: A regular shared exclude and managed target are captured on a Unix host.
        # Purpose: Retain exact bytes together with Unix identity and mode/uid/gid authority.
        It 'InterT130_captures_regular_Unix_snapshot_bytes_identity_and_permissions' {
            $excludePath = Join-Path $unixRepository '.git/info/exclude'
            [byte[]]$excludeBytes = [Text.UTF8Encoding]::new($false).GetBytes("# unix exclude`n")
            [IO.File]::WriteAllBytes($excludePath,$excludeBytes)
            $targetPath = Join-Path $unixRepository 'AGENTS.md'
            [byte[]]$targetBytes = [Text.UTF8Encoding]::new($false).GetBytes("# unix target`n")
            [IO.File]::WriteAllBytes($targetPath,$targetBytes)

            $exclude = New-GitInfoExcludeSnapshot -Repository $unixRepository -UsePlatformRuntime
            $target = New-TargetMutationSnapshot -TargetRoot $unixRepository -RelativePaths @('AGENTS.md') `
                -BackupRoot $unixBackupRoot -UsePlatformRuntime

            [Convert]::ToBase64String([byte[]]$exclude.Bytes) | Should Be ([Convert]::ToBase64String($excludeBytes))
            [string]$exclude.PlatformState.identity.kind | Should Be 'unix-device-inode'
            [string]$exclude.PlatformState.permissions.kind | Should Be 'unix-mode'
            [string]$exclude.PlatformState.permissions.mode | Should Match '^[0-7]{3}$'
            $exclude.PlatformState.permissions.uid | Should Not BeNullOrEmpty
            $exclude.PlatformState.permissions.gid | Should Not BeNullOrEmpty
            [Convert]::ToBase64String([IO.File]::ReadAllBytes([string]$target.FileStates[0].BackupPath)) |
                Should Be ([Convert]::ToBase64String($targetBytes))
            [string]$target.FileStates[0].PlatformState.identity.kind | Should Be 'unix-device-inode'
            [string]$target.FileStates[0].PlatformState.permissions.kind | Should Be 'unix-mode'
        }

        # Scenario: A valid repository has no common Git info directory.
        # Purpose: Treat the missing exclude as absent without opening a nonexistent parent directory.
        It 'InterT140_returns_an_absent_snapshot_when_the_common_Git_info_directory_is_missing' {
            Remove-Item -LiteralPath (Join-Path $unixRepository '.git/info') -Recurse -Force

            $snapshot = New-GitInfoExcludeSnapshot -Repository $unixRepository -UsePlatformRuntime

            [bool]$snapshot.Existed | Should Be $false
            $snapshot.Bytes | Should BeNullOrEmpty
            [bool]$snapshot.PlatformState.exists | Should Be $false
        }

        # Scenario: A normal Unix bootstrap starts from a repository whose common Git info directory is absent.
        # Purpose: Create info/exclude through the unified transaction and never emit a legacy migration journal.
        It 'InterT150_creates_a_missing_common_Git_info_directory_through_the_unified_transaction' {
            $archiveRoot = Join-Path $unixCaseRoot 'archive'
            $sourceRoot = Join-Path $archiveRoot 'example-ai-instructions-main'
            $sourceArchive = Join-Path $unixCaseRoot 'source.zip'
            $configurationPath = Join-Path $unixCaseRoot 'sync-config.json'
            $provenancePath = Join-Path $unixCaseRoot 'provenance.json'
            $tempRoot = Join-Path $unixCaseRoot 'temp'
            New-TestSource -Path $sourceRoot
            Compress-TestSource -SourceRoot $sourceRoot -ArchivePath $sourceArchive
            New-TestConfiguration -Path $configurationPath
            New-TestProvenance -ArchivePath $sourceArchive -Path $provenancePath
            New-Item -ItemType Directory -Path $tempRoot | Out-Null
            Remove-Item -LiteralPath (Join-Path $unixRepository '.git/info') -Recurse -Force
            $hadTempRoot = Test-Path Env:TMPDIR
            $previousTempRoot = $env:TMPDIR
            $hadFailpoint = Test-Path Env:AI_INSTRUCTIONS_INSTALL_FAILPOINT
            $previousFailpoint = $env:AI_INSTRUCTIONS_INSTALL_FAILPOINT
            try {
                $env:TMPDIR = $tempRoot
                $env:AI_INSTRUCTIONS_INSTALL_FAILPOINT = 'before-committed-journal-write'
                $interruptedOutput = & $script:TestPowerShellExecutable -NoProfile -NonInteractive -File $script:BootstrapScript `
                    -SourceArchivePath $sourceArchive -TargetRoot $unixRepository -ConfigurationPath $configurationPath `
                    -ProvenancePath $provenancePath 2>&1
                $interruptedExitCode = $LASTEXITCODE
                $transactionRoot = Join-Path $unixRepository '.git/.ai-instructions-txn'
                $journals = @(Get-ChildItem -LiteralPath $transactionRoot -Filter 'journal.json' -File -Recurse -Force)
                $journal = Get-Content -Raw -LiteralPath $journals[0].FullName | ConvertFrom-Json
                $anchors = @($journal.operations | Where-Object {
                    [string]$_.kind -ceq 'ensure-directory-anchor' -and
                    [string]$_.role -ceq 'shared-exclude-directory-anchor'
                })

                $interruptedExitCode | Should Not Be 0
                (ConvertTo-TestDiagnosticText -Output @($interruptedOutput)) |
                    Should Match 'AI instructions installer failpoint: before-committed-journal-write'
                $journals.Count | Should Be 1
                $anchors.Count | Should Be 1
                [string]$anchors[0].target.kind | Should Be 'git-shared-exclude-directory'
                [IO.Path]::GetFullPath([string]$anchors[0].target.value) |
                    Should Be ([IO.Path]::GetFullPath((Join-Path $unixRepository '.git/info')))
                [string]$anchors[0].after.permissions.kind | Should Be 'unix-mode'
                @(Get-ChildItem -LiteralPath $tempRoot -Directory -Force).Count | Should BeGreaterThan 0
                @(Get-ChildItem -LiteralPath $tempRoot -Filter 'skill-migration.json' -File -Recurse -Force).Count | Should Be 0

                Remove-Item Env:AI_INSTRUCTIONS_INSTALL_FAILPOINT
                $output = & $script:TestPowerShellExecutable -NoProfile -NonInteractive -File $script:BootstrapScript `
                    -SourceArchivePath $sourceArchive -TargetRoot $unixRepository -ConfigurationPath $configurationPath `
                    -ProvenancePath $provenancePath 2>&1
            }
            finally {
                if ($hadTempRoot) { $env:TMPDIR = $previousTempRoot } else { Remove-Item Env:TMPDIR -ErrorAction SilentlyContinue }
                if ($hadFailpoint) { $env:AI_INSTRUCTIONS_INSTALL_FAILPOINT = $previousFailpoint }
                else { Remove-Item Env:AI_INSTRUCTIONS_INSTALL_FAILPOINT -ErrorAction SilentlyContinue }
            }
            $LASTEXITCODE | Should Be 0
            Test-Path -LiteralPath (Join-Path $unixRepository '.git/info/exclude') -PathType Leaf | Should Be $true
            @(Get-ChildItem -LiteralPath $tempRoot -Filter 'skill-migration.json' -File -Recurse -Force).Count | Should Be 0
            (ConvertTo-TestDiagnosticText -Output @($output)) | Should Not Match 'skill-migration\.json'
        }

        # Scenario: A linked worktree resolves info/exclude through its common Git directory.
        # Purpose: Keep snapshot authority bound to the shared common-dir exclude rather than the worktree .git file.
        It 'InterT160_resolves_a_linked_worktree_snapshot_to_the_common_Git_directory' {
            $linkedRoot = Join-Path $unixCaseRoot 'linked-worktree'
            Invoke-TestGit -Repository $unixRepository -Arguments @('worktree','add','--quiet','-b','unix-linked-fixture',$linkedRoot) | Out-Null
            try {
                $snapshot = New-GitInfoExcludeSnapshot -Repository $linkedRoot -UsePlatformRuntime
                $commonDir = (Invoke-TestGit -Repository $linkedRoot -Arguments @('rev-parse','--git-common-dir') | Select-Object -First 1).Trim()
                if (-not [IO.Path]::IsPathRooted($commonDir)) { $commonDir = Join-Path $linkedRoot $commonDir }
                [IO.Path]::GetFullPath([string]$snapshot.Path) |
                    Should Be ([IO.Path]::GetFullPath((Join-Path $commonDir 'info/exclude')))
            }
            finally { Invoke-TestGit -Repository $unixRepository -Arguments @('worktree','remove','--force',$linkedRoot) | Out-Null }
        }

        # Scenario: The exclude leaf is a symlink to a file or is a dangling symlink.
        # Purpose: Refuse both shapes before any symlink target can supply snapshot bytes.
        It 'InterT170_fails_closed_for_a_<LinkKind>_shared_exclude_symlink' -TestCases @(
            @{LinkKind='file'},
            @{LinkKind='dangling'}
        ) {
            param($LinkKind)
            $excludePath = Join-Path $unixRepository '.git/info/exclude'
            $outside = Join-Path $unixCaseRoot 'outside-exclude'
            Remove-Item -LiteralPath $excludePath -Force
            if ($LinkKind -ceq 'file') { [IO.File]::WriteAllText($outside,"outside`n") }
            New-Item -ItemType SymbolicLink -Path $excludePath -Target $outside | Out-Null
            $message = $null

            try { New-GitInfoExcludeSnapshot -Repository $unixRepository -UsePlatformRuntime | Out-Null }
            catch { $message = $_.Exception.Message }

            $message | Should Match '(?:Shared Git exclude platform snapshot failed closed:|Unsafe shared Git exclude mutation path)'
            $message | Should Match '(?:reparse|non-reparse)'
        }

        # Scenario: The common Git info component is a symlink.
        # Purpose: Refuse parent traversal even when the symlink target is a physical directory.
        It 'InterT180_fails_closed_when_the_common_Git_info_directory_is_a_symlink' {
            $infoPath = Join-Path $unixRepository '.git/info'
            $outsideInfo = Join-Path $unixCaseRoot 'outside-info'
            Remove-Item -LiteralPath $infoPath -Recurse -Force
            New-Item -ItemType Directory -Path $outsideInfo | Out-Null
            New-Item -ItemType SymbolicLink -Path $infoPath -Target $outsideInfo | Out-Null
            $message = $null

            try { New-GitInfoExcludeSnapshot -Repository $unixRepository -UsePlatformRuntime | Out-Null }
            catch { $message = $_.Exception.Message }

            $message | Should Match '(?:Shared Git exclude parent directory snapshot failed closed:|Unsafe shared Git exclude mutation path)'
            $message | Should Match '(?:reparse|non-reparse)'
        }

        # Scenario: A managed target leaf is a symlink to a file or is dangling.
        # Purpose: Refuse target snapshot capture before following either symlink shape.
        It 'InterT190_fails_closed_for_a_<LinkKind>_managed_target_symlink' -TestCases @(
            @{LinkKind='file'},
            @{LinkKind='dangling'}
        ) {
            param($LinkKind)
            $targetPath = Join-Path $unixRepository 'AGENTS.md'
            $outside = Join-Path $unixCaseRoot 'outside-target'
            if ($LinkKind -ceq 'file') { [IO.File]::WriteAllText($outside,"outside`n") }
            New-Item -ItemType SymbolicLink -Path $targetPath -Target $outside | Out-Null
            $message = $null

            try {
                New-TargetMutationSnapshot -TargetRoot $unixRepository -RelativePaths @('AGENTS.md') `
                    -BackupRoot $unixBackupRoot -UsePlatformRuntime | Out-Null
            }
            catch { $message = $_.Exception.Message }

            $message | Should Match 'Managed target (?:path crosses a reparse point|platform rollback snapshot failed closed):'
        }

        # Scenario: Mode, same-inode content or length, same-byte inode replacement, or symlink drift occurs after the no-follow read.
        # Purpose: Re-observation must reject every drift class for both exclude and target snapshots.
        It 'InterT200_fails_closed_for_<Drift>_drift_during_a_<SnapshotKind>_snapshot' -TestCases @(
            @{SnapshotKind='exclude';Drift='mode'},
            @{SnapshotKind='exclude';Drift='content'},
            @{SnapshotKind='exclude';Drift='length'},
            @{SnapshotKind='exclude';Drift='inode'},
            @{SnapshotKind='exclude';Drift='symlink'},
            @{SnapshotKind='target';Drift='mode'},
            @{SnapshotKind='target';Drift='content'},
            @{SnapshotKind='target';Drift='length'},
            @{SnapshotKind='target';Drift='inode'},
            @{SnapshotKind='target';Drift='symlink'}
        ) {
            param($SnapshotKind,$Drift)
            $path = if ($SnapshotKind -ceq 'exclude') { Join-Path $unixRepository '.git/info/exclude' } else { Join-Path $unixRepository 'AGENTS.md' }
            [byte[]]$bytes = [Text.UTF8Encoding]::new($false).GetBytes("stable bytes`n")
            [IO.File]::WriteAllBytes($path,$bytes)
            & chmod 0644 $path
            if ($LASTEXITCODE -ne 0) { throw "chmod fixture setup failed for $path" }
            $realCapture = (Get-Command Get-PlatformMutationFileSnapshot -CommandType Function).ScriptBlock
            $mutation = {
                if ($Drift -ceq 'mode') {
                    & chmod 0600 $path
                    if ($LASTEXITCODE -ne 0) { throw "chmod drift injection failed for $path" }
                }
                elseif ($Drift -ceq 'content') {
                    [byte[]]$changedBytes = [byte[]]$bytes.Clone()
                    $changedBytes[0] = $changedBytes[0] -bxor 1
                    [IO.File]::WriteAllBytes($path,$changedBytes)
                }
                elseif ($Drift -ceq 'length') {
                    [IO.File]::WriteAllBytes($path,[byte[]]($bytes + [byte]0x21))
                }
                elseif ($Drift -ceq 'inode') {
                    $replacement = $path + '.replacement'
                    [IO.File]::WriteAllBytes($replacement,$bytes)
                    & mv -f -- $replacement $path
                    if ($LASTEXITCODE -ne 0) { throw "inode drift injection failed for $path" }
                }
                else {
                    $outside = $path + '.outside'
                    [IO.File]::WriteAllBytes($outside,$bytes)
                    Remove-Item -LiteralPath $path -Force
                    New-Item -ItemType SymbolicLink -Path $path -Target $outside | Out-Null
                }
            }.GetNewClosure()
            $hook = {
                param($ParentLease,$Leaf,$LiteralPath,$PlatformOs)
                $capture = & $realCapture -ParentLease $ParentLease -Leaf $Leaf -LiteralPath $LiteralPath -PlatformOs $PlatformOs
                & $mutation
                return $capture
            }.GetNewClosure()
            Set-Item -LiteralPath Function:\Get-PlatformMutationFileSnapshot -Value $hook
            $message = $null
            try {
                if ($SnapshotKind -ceq 'exclude') {
                    New-GitInfoExcludeSnapshot -Repository $unixRepository -UsePlatformRuntime | Out-Null
                }
                else {
                    New-TargetMutationSnapshot -TargetRoot $unixRepository -RelativePaths @('AGENTS.md') `
                        -BackupRoot $unixBackupRoot -UsePlatformRuntime | Out-Null
                }
            }
            catch { $message = $_.Exception.Message }
            finally { Set-Item -LiteralPath Function:\Get-PlatformMutationFileSnapshot -Value $realCapture }

            if ($SnapshotKind -ceq 'exclude') {
                if ($Drift -ceq 'symlink') {
                    $message | Should Match 'Shared Git exclude platform snapshot failed closed:.*Install recovery observed an external change'
                }
                else {
                    $message | Should Match 'Shared Git exclude changed concurrently during platform snapshot:'
                }
            }
            else {
                $message | Should Match 'Managed target changed while its platform rollback snapshot was captured:'
            }
        }

        # Scenario: A caller explicitly requests the obsolete skill-migration journal on Unix.
        # Purpose: Refuse with a platform-specific message before Windows-only journal parsing or mutation APIs run.
        It 'InterT210_refuses_legacy_skill_migration_recovery_on_Unix' {
            $archiveRoot = Join-Path $unixCaseRoot 'recover-archive'
            $sourceRoot = Join-Path $archiveRoot 'example-ai-instructions-main'
            $sourceArchive = Join-Path $unixCaseRoot 'recover-source.zip'
            $configurationPath = Join-Path $unixCaseRoot 'recover-sync-config.json'
            $provenancePath = Join-Path $unixCaseRoot 'recover-provenance.json'
            New-TestSource -Path $sourceRoot
            Compress-TestSource -SourceRoot $sourceRoot -ArchivePath $sourceArchive
            New-TestConfiguration -Path $configurationPath
            New-TestProvenance -ArchivePath $sourceArchive -Path $provenancePath
            $journalPath = Join-Path $unixCaseRoot 'target-backup/skill-migration.json'

            $output = & $script:TestPowerShellExecutable -NoProfile -NonInteractive -File $script:BootstrapScript `
                -SourceArchivePath $sourceArchive -TargetRoot $unixRepository -ConfigurationPath $configurationPath `
                -ProvenancePath $provenancePath -RecoverSkillMigration $journalPath 2>&1

            $LASTEXITCODE | Should Not Be 0
            (ConvertTo-TestDiagnosticText -Output @($output)) |
                Should Match 'Legacy Skill migration journal recovery is unavailable on Unix; repository recovery uses the unified transaction journal\.'
        }

        # Scenario: A full Unix bootstrap either creates fresh target/exclude files or replaces both in place.
        # Purpose: Journal the permissions publication actually produces while preserving existing mode, uid and gid.
        It 'InterT220_applies_a_full_Unix_bootstrap_with_<PublicationKind>_target_and_exclude_permissions' -TestCases @(
            @{PublicationKind='new'},
            @{PublicationKind='replaced'}
        ) {
            param($PublicationKind)
            $archiveRoot = Join-Path $unixCaseRoot 'apply-archive'
            $sourceRoot = Join-Path $archiveRoot 'example-ai-instructions-main'
            $sourceArchive = Join-Path $unixCaseRoot 'apply-source.zip'
            $configurationPath = Join-Path $unixCaseRoot 'apply-sync-config.json'
            $provenancePath = Join-Path $unixCaseRoot 'apply-provenance.json'
            New-TestSource -Path $sourceRoot
            Compress-TestSource -SourceRoot $sourceRoot -ArchivePath $sourceArchive
            New-TestConfiguration -Path $configurationPath
            New-TestProvenance -ArchivePath $sourceArchive -Path $provenancePath
            $targetPath = Join-Path $unixRepository 'AGENTS.md'
            $infoPath = Join-Path $unixRepository '.git/info'
            $excludePath = Join-Path $infoPath 'exclude'
            $beforeStates = @{}
            if ($PublicationKind -ceq 'new') {
                Remove-Item -LiteralPath $excludePath -Force
                Remove-Item -LiteralPath $infoPath -Force
            }
            else {
                [IO.File]::WriteAllText($targetPath,"# original target`n",[Text.UTF8Encoding]::new($false))
                [IO.File]::WriteAllText($excludePath,"# original exclude`n",[Text.UTF8Encoding]::new($false))
                foreach ($path in @($targetPath,$excludePath)) {
                    & chmod 0640 $path
                    if ($LASTEXITCODE -ne 0) { throw "chmod fixture setup failed for $path" }
                    $parentLease = Open-PlatformDirectory -Root (Split-Path -Parent $path) -RootOnly
                    try {
                        $beforeStates[$path] = Get-AiInstructionsInstallFileState -ParentLease $parentLease `
                            -Leaf (Split-Path -Leaf $path) -LiteralPath $path `
                            -PlatformOs $(if($IsLinux){'linux'}else{'macos'}) -IncludePermissions
                    }
                    finally { $parentLease.Dispose() }
                }
            }

            $output = & $script:TestPowerShellExecutable -NoProfile -NonInteractive -File $script:BootstrapScript `
                -SourceArchivePath $sourceArchive -TargetRoot $unixRepository -ConfigurationPath $configurationPath `
                -ProvenancePath $provenancePath 2>&1

            $LASTEXITCODE | Should Be 0
            (ConvertTo-TestDiagnosticText -Output @($output)) | Should Not Match 'readback differs|interrupted-install'
            foreach ($path in @($targetPath,$excludePath)) {
                $parentLease = Open-PlatformDirectory -Root (Split-Path -Parent $path) -RootOnly
                try {
                    $afterState = Get-AiInstructionsInstallFileState -ParentLease $parentLease `
                        -Leaf (Split-Path -Leaf $path) -LiteralPath $path `
                        -PlatformOs $(if($IsLinux){'linux'}else{'macos'}) -IncludePermissions
                }
                finally { $parentLease.Dispose() }
                [string]$afterState.permissions.kind | Should Be 'unix-mode'
                if ($PublicationKind -ceq 'new') {
                    [Convert]::ToInt32([string]$afterState.permissions.mode,8) | Should Be 384
                }
                else {
                    foreach ($name in @('mode','uid','gid')) {
                        [string]$afterState.permissions.$name | Should Be ([string]$beforeStates[$path].permissions.$name)
                    }
                }
            }
        }

        # Scenario: A write intent captures content, identity and permissions before the Unix mode changes.
        # Purpose: Drive the real planning-to-apply transaction path and refuse before target bytes change.
        It 'InterT230_rejects_Unix_permission_drift_between_snapshot_and_apply' {
            $path = Join-Path $unixRepository 'AGENTS.md'
            [byte[]]$originalBytes = [Text.UTF8Encoding]::new($false).GetBytes("# stable target`n")
            [IO.File]::WriteAllBytes($path,$originalBytes)
            & chmod 0644 $path
            if ($LASTEXITCODE -ne 0) { throw "chmod fixture setup failed for $path" }
            $context = New-ProjectPublicationContext -Repository $unixRepository
            $script:ProjectPublicationContext = $context
            $message = $null
            try {
                Set-ProjectPublicationFileBytes -RelativePath 'AGENTS.md' `
                    -Bytes ([Text.UTF8Encoding]::new($false).GetBytes("# changed target`n"))
                & chmod 0600 $path
                if ($LASTEXITCODE -ne 0) { throw "chmod drift injection failed for $path" }
                $context.RepositoryIndexLock = Open-RepositoryIndexTransactionLock -Repository $unixRepository
                Invoke-RepositoryInstallTransaction -Context $context
            }
            catch { $message = $_.Exception.Message }
            finally {
                Close-RepositoryIndexTransactionLock -Lock $context.RepositoryIndexLock
                if ($null -ne $context.Lease) { $context.Lease.Dispose(); $context.Lease = $null }
                if ($null -ne $context.ContainerLease) { $context.ContainerLease.Dispose(); $context.ContainerLease = $null }
                $script:ProjectPublicationContext = $null
            }

            $message | Should Match 'Repository transaction sequence 1 role instruction target AGENTS\.md is in a third state; evidence was retained for manual inspection and cleanup\.'
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($path)) |
                Should Be ([Convert]::ToBase64String($originalBytes))
        }

        # Scenario: A newly published common Git info anchor keeps its inode but its mode drifts before terminal verification.
        # Purpose: Reject the journaled anchor as a third state instead of committing permission drift.
        It 'InterT240_rejects_permission_drift_on_a_created_shared_exclude_directory_anchor' {
            $infoPath = Join-Path $unixRepository '.git/info'
            $excludePath = Join-Path $infoPath 'exclude'
            Remove-Item -LiteralPath $infoPath -Recurse -Force
            $snapshot = New-GitInfoExcludeSnapshot -Repository $unixRepository -UsePlatformRuntime
            $context = New-ProjectPublicationContext -Repository $unixRepository
            $script:ProjectPublicationContext = $context
            Set-ManagedGitInfoExclude -Repository $unixRepository -ManagedPaths @('AGENTS.md') -Snapshot $snapshot
            $realFailpoint = (Get-Command Invoke-AiInstructionsInstallFailpoint -CommandType Function).ScriptBlock
            $hookState = [pscustomobject]@{ DriftInjected = $false }
            $failpointHook = {
                param([Parameter(Mandatory = $true)][string] $Name)
                if (-not $hookState.DriftInjected -and $Name -cmatch '^after-operation-[1-9][0-9]*-before-journal$' -and
                    (Test-Path -LiteralPath $infoPath -PathType Container) -and
                    -not (Test-Path -LiteralPath $excludePath)) {
                    & chmod 0777 $infoPath
                    if ($LASTEXITCODE -ne 0) { throw "chmod anchor drift injection failed for $infoPath" }
                    $hookState.DriftInjected = $true
                }
                & $realFailpoint -Name $Name
            }.GetNewClosure()
            Set-Item -LiteralPath Function:\Invoke-AiInstructionsInstallFailpoint -Value $failpointHook
            $message = $null
            try {
                $context.RepositoryIndexLock = Open-RepositoryIndexTransactionLock -Repository $unixRepository
                Invoke-RepositoryInstallTransaction -Context $context
            }
            catch { $message = $_.Exception.Message }
            finally {
                Set-Item -LiteralPath Function:\Invoke-AiInstructionsInstallFailpoint -Value $realFailpoint
                Close-RepositoryIndexTransactionLock -Lock $context.RepositoryIndexLock
                if ($null -ne $context.Lease) { $context.Lease.Dispose(); $context.Lease = $null }
                if ($null -ne $context.ContainerLease) { $context.ContainerLease.Dispose(); $context.ContainerLease = $null }
                $script:ProjectPublicationContext = $null
            }

            $hookState.DriftInjected | Should Be $true
            $message | Should Match 'Repository transaction terminal verification failed for sequence [1-9][0-9]*\.'
            Test-Path -LiteralPath $excludePath -PathType Leaf | Should Be $true
        }
    }
}
