# SPDX-License-Identifier: Apache-2.0

Describe 'Catalog v3 and Lock v4 bridge' {
    BeforeAll {
        $script:root = Split-Path -Parent $PSScriptRoot
        Import-Module (Join-Path $script:root 'scripts/skills-catalog-contract.psm1') -Force
        $script:catalog = Join-Path $script:root 'catalog/examples/skills-catalog-v3.example.json'
        $script:example = Join-Path $script:root 'catalog/examples/skills-catalog-lock-v4.example.json'
        $script:configurationExample = Join-Path $script:root 'catalog/examples/ai-instructions-sync-v4.example.json'

        function Write-BridgeCase([string]$LockText, [byte[]]$CatalogBytes) {
            $catalogPath = Join-Path $TestDrive 'catalog.json'
            $lockPath = Join-Path $TestDrive 'lock.json'
            $manifestPath = Join-Path $TestDrive 'manifest.json'
            $configurationPath = Join-Path $TestDrive 'configuration.json'
            if ($null -eq $CatalogBytes) { $CatalogBytes = [IO.File]::ReadAllBytes($script:catalog) }
            [IO.File]::WriteAllBytes($catalogPath, $CatalogBytes)
            $catalogDigest = (Get-FileHash $catalogPath).Hash.ToLowerInvariant()
            $LockText = $LockText -replace '("catalogSha256"\s*:\s*")[a-f0-9]{64}', ('${1}' + $catalogDigest)
            [IO.File]::WriteAllText($lockPath, $LockText)
            $lockDigest = (Get-FileHash $lockPath).Hash.ToLowerInvariant()
            $manifest = Get-Content -Raw (Join-Path $script:root 'catalog/examples/managed-manifest-v3.example.json') | ConvertFrom-Json
            $manifest.catalogId = (Get-Content -Raw $script:catalog | ConvertFrom-Json).catalogId
            $manifest.lockSha256 = $lockDigest
            [IO.File]::WriteAllText($manifestPath, ($manifest | ConvertTo-Json -Depth 40))
            $configuration = Get-Content -Raw $script:configurationExample | ConvertFrom-Json
            $configuration.catalog.excludeSkills = @()
            [IO.File]::WriteAllText($configurationPath, ($configuration | ConvertTo-Json -Depth 40))
            $userManifest = Get-Content -Raw (Join-Path $script:root 'catalog/examples/user-skills-managed-manifest-v3.example.json') | ConvertFrom-Json
            $userManifest.lockSha256 = $lockDigest
            return @{
                catalogPath = $catalogPath
                lockPath = $lockPath
                manifestPath = $manifestPath
                configurationPath = $configurationPath
                userManifest = $userManifest
            }
        }
    }

    # Scenario: A v4 Lock binds the unchanged example Catalog and a raw-byte manifest.
    # Purpose: Exercise the three public document and binding entrypoints.
    It 'InterT10_accepts_a_unique_v4_lock_with_a_trailing_document_newline' {
        $case = Write-BridgeCase ((Get-Content -Raw $script:example) + [char]10)
        (Test-SkillsCatalogLockDocument -LockPath $case.lockPath -CatalogPath $case.catalogPath).schemaVersion | Should -Be 4
        Test-SkillsCatalogContract -LockPath $case.lockPath -CatalogPath $case.catalogPath -ManifestPath $case.manifestPath -ConfigurationPath $case.configurationPath | Out-Null
        $manifest = $case.userManifest
        Assert-UserSkillsManagedManifestBinding -Manifest $manifest -CatalogBytes ([IO.File]::ReadAllBytes($case.catalogPath)) -LockBytes ([IO.File]::ReadAllBytes($case.lockPath)) -ExpectedCatalogRepository $manifest.catalogRepository -ExpectedCatalogCommit $manifest.catalogCommit
    }

    # Scenario: A singleton JSON array wraps an otherwise valid v4 Lock.
    # Purpose: Reject a non-object root at every public entrypoint before PowerShell can unwrap it.
    It 'UnitT15_rejects_a_singleton_array_lock_at_all_entrypoints' {
        $sample = Get-Content -Raw $script:example
        $case = Write-BridgeCase ("`r`n [" + $sample + ']')
        $manifest = $case.userManifest
        ({ Test-SkillsCatalogLockDocument -LockPath $case.lockPath -CatalogPath $case.catalogPath } | Should -Throw -PassThru).Exception.Message |
            Should -BeLike '*root must be an object*'
        ({ Test-SkillsCatalogContract -LockPath $case.lockPath -CatalogPath $case.catalogPath -ManifestPath $case.manifestPath -ConfigurationPath $case.configurationPath } | Should -Throw -PassThru).Exception.Message |
            Should -BeLike '*root must be an object*'
        ({ Assert-UserSkillsManagedManifestBinding -Manifest $manifest -CatalogBytes ([IO.File]::ReadAllBytes($case.catalogPath)) -LockBytes ([IO.File]::ReadAllBytes($case.lockPath)) -ExpectedCatalogRepository $manifest.catalogRepository -ExpectedCatalogCommit $manifest.catalogCommit } | Should -Throw -PassThru).Exception.Message |
            Should -BeLike '*root must be an object*'
    }

    # Scenario: Opposite duplicate status orders and duplicate repository IDs have valid raw hashes.
    # Purpose: Reject ambiguous input at every public entrypoint before object conversion.
    It 'UnitT20_rejects_duplicate_keys_at_all_entrypoints' {
        $sample = Get-Content -Raw $script:example
        foreach ($text in @(
            $sample.Replace('"consumerCi":', '"consumerCi":{},"consumerCi":'),
            $sample.Replace('"eligible"', '"quarantined","status":"eligible"'),
            $sample.Replace('"quarantined"', '"eligible","status":"quarantined"'),
            ($sample -replace '("[1-9][0-9]*")\s*:\s*\{', '$1:{},$1:{')
        )) {
            $case = Write-BridgeCase $text
            $manifest = $case.userManifest
            ({ Test-SkillsCatalogLockDocument -LockPath $case.lockPath -CatalogPath $case.catalogPath } | Should -Throw -PassThru).Exception.Message |
                Should -BeLike '*Duplicate property*'
            ({ Test-SkillsCatalogContract -LockPath $case.lockPath -CatalogPath $case.catalogPath -ManifestPath $case.manifestPath -ConfigurationPath $case.configurationPath } | Should -Throw -PassThru).Exception.Message |
                Should -BeLike '*Duplicate property*'
            ({ Assert-UserSkillsManagedManifestBinding -Manifest $manifest -CatalogBytes ([IO.File]::ReadAllBytes($case.catalogPath)) -LockBytes ([IO.File]::ReadAllBytes($case.lockPath)) -ExpectedCatalogRepository $manifest.catalogRepository -ExpectedCatalogCommit $manifest.catalogCommit } | Should -Throw -PassThru).Exception.Message |
                Should -BeLike '*Duplicate property*'
        }
    }

    # Scenario: Selected or unselected repository has a malformed SHA string.
    # Purpose: Require a whole-string SHA match for every row.
    It 'UnitT30_rejects_a_commit_with_<Shape>_in_any_row' -TestCases @(
        @{ Shape = 'trailing_LF'; Suffix = '\n' }
        @{ Shape = 'trailing_CRLF'; Suffix = '\r\n' }
        @{ Shape = 'trailing_space'; Suffix = ' ' }
        @{ Shape = 'uppercase_hex'; Replacement = ('A' * 40) }
        @{ Shape = '39_characters'; Replacement = ('a' * 39) }
        @{ Shape = '41_characters'; Replacement = ('a' * 41) }
    ) {
        param($Shape, $Suffix, $Replacement)
        $sample = Get-Content -Raw $script:example
        $rows = [regex]::Matches($sample, '"centralCommit"\s*:\s*"([a-f0-9]{40})"')
        $rows.Count | Should -Be 2
        foreach ($row in $rows) {
            $sha = $row.Groups[1]
            $invalid = if ($null -eq $Replacement) { $sha.Value + $Suffix } else { $Replacement }
            $case = Write-BridgeCase ($sample.Remove($sha.Index, $sha.Length).Insert($sha.Index, $invalid))
            ({ Test-SkillsCatalogLockDocument -LockPath $case.lockPath -CatalogPath $case.catalogPath } | Should -Throw -PassThru).Exception.Message |
                Should -BeLike '*40-character*' -Because "row $($row.Index) has $Shape"
        }
    }

    # Scenario: The Catalog hash matches bytes with empty platforms or malformed UTF-8.
    # Purpose: Validate the Catalog contents independently of the integrity hash.
    It 'UnitT40_rejects_invalid_catalog_content_and_encoding' {
        $catalog = Get-Content -Raw $script:catalog | ConvertFrom-Json
        $catalog.skills[0].compatibility.platforms = @()
        $raw = [Text.Encoding]::UTF8.GetBytes(($catalog | ConvertTo-Json -Depth 40))
        $sample = Get-Content -Raw $script:example
        $case = Write-BridgeCase $sample $raw
        ({ Test-SkillsCatalogLockDocument -LockPath $case.lockPath -CatalogPath $case.catalogPath } | Should -Throw -PassThru).Exception.Message |
            Should -BeLike '*platforms*'
        $case = Write-BridgeCase $sample ([byte[]](0xff,0x7b,0x7d))
        ({ Test-SkillsCatalogLockDocument -LockPath $case.lockPath -CatalogPath $case.catalogPath } | Should -Throw -PassThru).Exception.Message |
            Should -BeLike '*UTF-8*'
    }

    # Scenario: The Catalog and Lock bind matching source URLs with normalized empty repository names.
    # Purpose: Reject these URLs across the same entrypoints the Python bridge serves.
    It 'UnitT45_rejects_sources_that_normalize_to_a_missing_repository' {
        $catalog = Get-Content -Raw $script:catalog | ConvertFrom-Json
        $sample = Get-Content -Raw $script:example
        $original = $catalog.sources[0].repository
        foreach ($name in @('.', '..', '.git')) {
            $url = "https://github.com/example/$name/"
            $catalog.sources[0].repository = $url
            $raw = [Text.Encoding]::UTF8.GetBytes(($catalog | ConvertTo-Json -Depth 40))
            $case = Write-BridgeCase ($sample.Replace($original, $url)) $raw
            $manifest = $case.userManifest
            ({ Test-SkillsCatalogLockDocument -LockPath $case.lockPath -CatalogPath $case.catalogPath } | Should -Throw -PassThru).Exception.Message |
                Should -BeLike '*owner/repository*'
            ({ Test-SkillsCatalogContract -LockPath $case.lockPath -CatalogPath $case.catalogPath -ManifestPath $case.manifestPath -ConfigurationPath $case.configurationPath } | Should -Throw -PassThru).Exception.Message |
                Should -BeLike '*owner/repository*'
            ({ Assert-UserSkillsManagedManifestBinding -Manifest $manifest -CatalogBytes ([IO.File]::ReadAllBytes($case.catalogPath)) -LockBytes ([IO.File]::ReadAllBytes($case.lockPath)) -ExpectedCatalogRepository $manifest.catalogRepository -ExpectedCatalogCommit $manifest.catalogCommit } | Should -Throw -PassThru).Exception.Message |
                Should -BeLike '*owner/repository*'
        }
    }

    # Scenario: The legacy payload serializer is invoked against an existing v4 document.
    # Purpose: Keep the v4 bytes intact and require the protected scope-plan entrypoint.
    It 'UnitT50_refuses_to_overwrite_a_v4_lock_using_the_legacy_generator' {
        $case = Write-BridgeCase (Get-Content -Raw $script:example)
        $hash = (Get-FileHash $case.lockPath).Hash
        ({ & (Join-Path $script:root 'scripts/Build-SkillsCatalogPayload.ps1') -OutputPath $case.lockPath -Check } | Should -Throw -PassThru).Exception.Message |
            Should -BeLike '*protected consumer scope-plan generator*'
        (Get-FileHash $case.lockPath).Hash | Should -Be $hash
    }
}
