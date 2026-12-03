$script:RepositoryRoot = Split-Path -Parent $PSScriptRoot
$script:RoutingModule = Join-Path $script:RepositoryRoot 'scripts\skills-source-routing.psm1'
Import-Module $script:RoutingModule -Force

function Assert-ThrowsMessage {
    param([scriptblock] $Action, [string] $Pattern)
    $thrown = $false
    $message = $null
    try { & $Action } catch { $thrown = $true; $message = $_.Exception.Message }
    $thrown | Should Be $true
    $message | Should Match $Pattern
}

function New-TestSource { param([string]$Id,[string]$Repository); [pscustomobject]@{ id=$Id; repository=$Repository } }
function New-TestLockedSource {
    param([string]$Id,[string]$Repository,[string]$CommitSeed)
    [pscustomobject]@{ id=$Id; repository=$Repository; requestedRef='main'; requestedRefType='branch'; resolvedCommit=($CommitSeed*40).Substring(0,40); resolvedVersion='test'; archiveSha256=($CommitSeed*64).Substring(0,64) }
}
function New-TestSkill {
    param([string]$Id,[string]$SourceId)
    [pscustomobject]@{ id=$Id; source=[pscustomobject]@{sourceId=$SourceId;path=".agents/skills/$Id"}; lifecycle=[pscustomobject]@{status='active'} }
}
function New-TestLockedSkill {
    param([string]$Id,[string]$SourceId,[string]$HashSeed)
    [pscustomobject]@{ id=$Id; sourceId=$SourceId; sourcePath=".agents/skills/$Id"; contentSha256=($HashSeed*64).Substring(0,64) }
}
function New-MultiSourceFixture {
    [pscustomobject]@{
        Catalog=[pscustomobject]@{
            sources=@(
                (New-TestSource 'alpha-source' 'https://example.test/alpha.git'),
                (New-TestSource 'beta-source' 'https://example.test/beta.git'),
                (New-TestSource 'unused-source' 'https://example.test/unused.git'))
            skills=@(
                (New-TestSkill 'skill-alpha' 'alpha-source'),
                (New-TestSkill 'skill-beta' 'beta-source'),
                (New-TestSkill 'skill-unused' 'unused-source'))
        }
        Lock=[pscustomobject]@{
            sources=@(
                (New-TestLockedSource 'alpha-source' 'https://example.test/alpha.git' 'a'),
                (New-TestLockedSource 'beta-source' 'https://example.test/beta.git' 'b'),
                (New-TestLockedSource 'unused-source' 'https://example.test/unused.git' 'c'))
            skills=@(
                (New-TestLockedSkill 'skill-alpha' 'alpha-source' '1'),
                (New-TestLockedSkill 'skill-beta' 'beta-source' '2'),
                (New-TestLockedSkill 'skill-unused' 'unused-source' '3'))
        }
    }
}

Describe 'Skills source routing plan' {
    # Scenario: A gate-verified Catalog/Lock v3 pair reaches the source router.
    # Purpose: Preserve canonical source identity for Instructions-only composition without selecting project projections.
    It 'UnitT05_routes_v3_canonical_sources_for_projection_aware_callers' {
        $catalog = Get-Content -Raw -LiteralPath (Join-Path $script:RepositoryRoot 'catalog\examples\skills-catalog-v3.example.json') | ConvertFrom-Json
        $lock = Get-Content -Raw -LiteralPath (Join-Path $script:RepositoryRoot 'catalog\examples\skills-catalog-lock-v3.example.json') | ConvertFrom-Json
        $plan = Resolve-SkillsSourcePlan -Catalog $catalog -Lock $lock -SkillIds @('work-with-jira')
        @($plan.Skills).Count | Should Be 1
        [string]$plan.Skills[0].sourcePath | Should Be 'skills/work-with-jira'
        [string]$plan.Skills[0].targetPath | Should Be '.agents/skills/work-with-jira'
        [int]$plan.Skills[0].sourceLayoutVersion | Should Be 3
    }

    # Scenario: The same Catalog is paired with an activated v4 bridge of the v3 Lock.
    # Purpose: Preserve source routing and reject an incompatible bridge version.
    It 'UnitT06_routes_v4_bridge_sources_with_the_v3_payload' {
        $catalog = Get-Content -Raw -LiteralPath (Join-Path $script:RepositoryRoot 'catalog/examples/skills-catalog-v3.example.json') | ConvertFrom-Json
        $lock = Get-Content -Raw -LiteralPath (Join-Path $script:RepositoryRoot 'catalog/examples/skills-catalog-lock-v3.example.json') | ConvertFrom-Json
        $expected = Resolve-SkillsSourcePlan -Catalog $catalog -Lock $lock -SkillIds @('work-with-jira')
        $lock.schemaVersion = 4
        $lock | Add-Member -NotePropertyName catalogSchemaVersion -NotePropertyValue 3
        $lock | Add-Member -NotePropertyName consumerCi -NotePropertyValue ([pscustomobject]@{
            activationEpoch = '1'
            repositories = [pscustomobject]@{ '42' = [pscustomobject]@{ centralCommit = ('a' * 40); status = 'eligible' } }
        })
        $actual = Resolve-SkillsSourcePlan -Catalog $catalog -Lock $lock -SkillIds @('work-with-jira')
        ($actual | ConvertTo-Json -Depth 10 -Compress) | Should Be ($expected | ConvertTo-Json -Depth 10 -Compress)
        $lock.catalogSchemaVersion = 2
        Assert-ThrowsMessage { Resolve-SkillsSourcePlan -Catalog $catalog -Lock $lock -SkillIds @('work-with-jira') } 'requires catalogSchemaVersion 3'
    }

    # Scenario: Selected Skills belong to two independent Catalog sources.
    # Purpose: Produce one deterministic plan containing both routed Skills and both required sources.
    It 'UnitT10_routes_selected_skills_to_two_independent_sources' {
        $fixture=New-MultiSourceFixture
        $plan=Resolve-SkillsSourcePlan -Catalog $fixture.Catalog -Lock $fixture.Lock -SkillIds @('skill-beta','skill-alpha')
        @($plan.Sources).Count | Should Be 2
        (@($plan.Sources|Select-Object -ExpandProperty id)-join ',') | Should Be 'alpha-source,beta-source'
        @($plan.Skills).Count | Should Be 2
        (@($plan.Skills|ForEach-Object{"$($_.id):$($_.sourceId)"})-join ',') | Should Be 'skill-alpha:alpha-source,skill-beta:beta-source'
    }
    # Scenario: The Catalog and Lock contain an additional source not referenced by the selected Skills.
    # Purpose: Prune unused sources before retrieval and validation.
    It 'UnitT20_excludes_unused_sources_from_the_acquisition_plan' {
        $fixture=New-MultiSourceFixture
        $plan=Resolve-SkillsSourcePlan -Catalog $fixture.Catalog -Lock $fixture.Lock -SkillIds @('skill-alpha')
        @($plan.Sources).Count | Should Be 1
        @($plan.Sources)[0].id | Should Be 'alpha-source'
    }
    # Scenario: A valid source uses a previously unseen stable source ID.
    # Purpose: Protect data-driven routing from domain-specific source-name branches.
    It 'UnitT30_routes_arbitrary_source_ids_without_domain_specific_logic' {
        $fixture=New-MultiSourceFixture
        $fixture.Catalog.sources[0].id='custom-x'; $fixture.Catalog.skills[0].source.sourceId='custom-x'; $fixture.Lock.sources[0].id='custom-x'; $fixture.Lock.skills[0].sourceId='custom-x'
        $plan=Resolve-SkillsSourcePlan -Catalog $fixture.Catalog -Lock $fixture.Lock -SkillIds @('skill-alpha')
        @($plan.Sources)[0].id | Should Be 'custom-x'
        @($plan.Skills)[0].sourceId | Should Be 'custom-x'
    }
    # Scenario: Selection requests a Skill absent from the Catalog.
    # Purpose: Fail closed instead of producing a partial routing plan.
    It 'UnitT40_rejects_an_unknown_selected_skill' {
        $fixture=New-MultiSourceFixture
        Assert-ThrowsMessage { Resolve-SkillsSourcePlan -Catalog $fixture.Catalog -Lock $fixture.Lock -SkillIds @('missing-skill') } 'does not exist in the Skills Catalog'
    }
    # Scenario: A Catalog Skill references a source absent from the Catalog source collection.
    # Purpose: Prevent routing to an undefined acquisition endpoint.
    It 'UnitT50_rejects_an_unknown_source_id' {
        $fixture=New-MultiSourceFixture; $fixture.Catalog.skills[0].source.sourceId='missing-source'; $fixture.Lock.skills[0].sourceId='missing-source'
        Assert-ThrowsMessage { Resolve-SkillsSourcePlan -Catalog $fixture.Catalog -Lock $fixture.Lock -SkillIds @('skill-alpha') } 'references unknown source'
    }
    # Scenario: The Catalog and immutable Lock disagree about a selected Skill's source.
    # Purpose: Reject routing metadata that is not bound by the validated Lock.
    It 'UnitT60_rejects_catalog_lock_routing_mismatch' {
        $fixture=New-MultiSourceFixture; $fixture.Lock.skills[0].sourceId='beta-source'
        Assert-ThrowsMessage { Resolve-SkillsSourcePlan -Catalog $fixture.Catalog -Lock $fixture.Lock -SkillIds @('skill-alpha') } 'lock source does not match catalog Skill'
    }
    # Scenario: The Lock changes only the casing of a selected Skill's repository path.
    # Purpose: Preserve an exact Catalog-to-Lock binding on case-sensitive source filesystems.
    It 'UnitT62_rejects_case_variant_catalog_lock_skill_paths' {
        $fixture=New-MultiSourceFixture; $fixture.Lock.skills[0].sourcePath='.agents/skills/Skill-Alpha'
        Assert-ThrowsMessage { Resolve-SkillsSourcePlan -Catalog $fixture.Catalog -Lock $fixture.Lock -SkillIds @('skill-alpha') } 'lock source does not match catalog Skill'
    }
    # Scenario: The Lock changes only the casing of a selected source repository URL.
    # Purpose: Require the immutable Lock to preserve the Catalog repository identity exactly.
    It 'UnitT65_rejects_case_variant_catalog_lock_repository_urls' {
        $fixture=New-MultiSourceFixture; $fixture.Lock.sources[0].repository='https://example.test/Alpha.git'
        Assert-ThrowsMessage { Resolve-SkillsSourcePlan -Catalog $fixture.Catalog -Lock $fixture.Lock -SkillIds @('skill-alpha') } 'repository does not match the catalog'
    }
    # Scenario: A selected Skill source path attempts to traverse above its repository root.
    # Purpose: Stop unsafe paths before archive acquisition or target mutation.
    It 'UnitT70_rejects_unsafe_selected_skill_source_paths' {
        $fixture=New-MultiSourceFixture; $fixture.Catalog.skills[0].source.path='../skill-alpha'; $fixture.Lock.skills[0].sourcePath='../skill-alpha'
        Assert-ThrowsMessage { Resolve-SkillsSourcePlan -Catalog $fixture.Catalog -Lock $fixture.Lock -SkillIds @('skill-alpha') } 'Unsafe repository path'
    }
    # Scenario: Selection resolves to no Skills.
    # Purpose: Support instruction-only composition without retrieving any Skill source.
    It 'UnitT80_returns_an_empty_source_plan_when_no_skills_are_selected' {
        $fixture=New-MultiSourceFixture
        $plan=Resolve-SkillsSourcePlan -Catalog $fixture.Catalog -Lock $fixture.Lock -SkillIds @()
        @($plan.Sources).Count | Should Be 0
        @($plan.Skills).Count | Should Be 0
    }

    # Scenario: A version 2 Catalog and Lock use canonical source paths while projecting to the legacy runtime target.
    # Purpose: Carry the explicit source/target mapping through routing and bind both paths to the immutable Lock.
    It 'UnitT90_routes_canonical_source_paths_to_explicit_runtime_targets' {
        $catalog = [pscustomobject]@{
            schemaVersion=2
            sources=@([pscustomobject]@{ id='alpha-source'; repository='https://example.test/alpha.git' })
            skills=@([pscustomobject]@{
                id='skill-alpha'
                source=[pscustomobject]@{ sourceId='alpha-source'; sourcePath='skills/skill-alpha'; targetPath='.agents/skills/skill-alpha' }
                lifecycle=[pscustomobject]@{ status='active' }
            })
        }
        $lock = [pscustomobject]@{
            schemaVersion=2
            sources=@((New-TestLockedSource 'alpha-source' 'https://example.test/alpha.git' 'a'))
            skills=@([pscustomobject]@{
                id='skill-alpha'; sourceId='alpha-source'; sourcePath='skills/skill-alpha'; targetPath='.agents/skills/skill-alpha'; contentSha256=('1' * 64)
            })
        }

        $plan = Resolve-SkillsSourcePlan -Catalog $catalog -Lock $lock -SkillIds @('skill-alpha')
        @($plan.Skills).Count | Should Be 1
        @($plan.Skills)[0].sourcePath | Should Be 'skills/skill-alpha'
        @($plan.Skills)[0].targetPath | Should Be '.agents/skills/skill-alpha'
        @($plan.Skills)[0].sourceLayoutVersion | Should Be 2

        $lock.skills[0].targetPath = '.agents/skills/other-skill'
        Assert-ThrowsMessage { Resolve-SkillsSourcePlan -Catalog $catalog -Lock $lock -SkillIds @('skill-alpha') } 'lock source does not match catalog Skill'

        $catalog.schemaVersion = '2'
        Assert-ThrowsMessage { Resolve-SkillsSourcePlan -Catalog $catalog -Lock $lock -SkillIds @('skill-alpha') } 'schemaVersion must be an integer'
    }
}
