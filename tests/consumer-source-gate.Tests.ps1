$script:ConsumerSourceFixtureSetup = {
        $script:RepositoryRoot = Split-Path -Parent $PSScriptRoot
        $script:GateModule = Join-Path $script:RepositoryRoot 'scripts/consumer/ConsumerGate.psm1'
        Import-Module $script:GateModule -Force
        $script:GitHooksRoot = Join-Path $TestDrive 'gate-hooks-root'
        [void][IO.Directory]::CreateDirectory($script:GitHooksRoot)
        Initialize-GateGitHooks $script:GitHooksRoot
        function Restore-GateFixtureModule {
            Import-Module $script:GateModule -Force
            Initialize-GateGitHooks $script:GitHooksRoot
        }
        function Restore-ClosureFixtureModule {
            Import-Module (Join-Path $script:RepositoryRoot 'scripts/consumer/ConsumerManifestClosure.psm1') -Force
        }
        function Write-FixtureJson([string]$Path,$Value) { [IO.File]::WriteAllText($Path,($Value | ConvertTo-Json -Depth 30),(New-Object `
            Text.UTF8Encoding($false))) }
        function Invoke-SourceFixtureGit([string]$Root,[string[]]$Arguments){$output=@(& git -c core.autocrlf=false -C $Root @Arguments 2>&1)
        if($LASTEXITCODE-ne0){throw "fixture git failed: $($output-join' ')"}
        $output}
        function Get-SourceFixtureGitScalar([string]$Root,[string[]]$Arguments){([string](@(Invoke-SourceFixtureGit $Root $Arguments)[0])).Trim()}
        function Invoke-SourceFixtureGitWithInputBytes([string]$Root,[string[]]$Arguments,[byte[]]$InputBytes) {
            $start=[Diagnostics.ProcessStartInfo]::new()
            $start.FileName=(Get-Command git -CommandType Application -ErrorAction Stop|Select-Object -First 1).Source
            $start.UseShellExecute=$false;$start.RedirectStandardInput=$true;$start.RedirectStandardOutput=$true
            $start.RedirectStandardError=$true
            foreach($argument in @('-c','core.autocrlf=false','-C',$Root)+$Arguments){[void]$start.ArgumentList.Add($argument)}
            $process=[Diagnostics.Process]::new();$process.StartInfo=$start
            try{
                [void]$process.Start()
                $stdout=$process.StandardOutput.ReadToEndAsync();$stderr=$process.StandardError.ReadToEndAsync()
                $process.StandardInput.BaseStream.Write($InputBytes,0,$InputBytes.Length);$process.StandardInput.Close()
                $process.WaitForExit();$output=$stdout.GetAwaiter().GetResult();$errorText=$stderr.GetAwaiter().GetResult()
                if($process.ExitCode-ne0){throw "fixture git failed: $errorText"}
                $output.Trim()
            }finally{$process.Dispose()}
        }
        function Invoke-SourceFixtureGitBytes([string]$Root,[string[]]$Arguments) {
            $start=[Diagnostics.ProcessStartInfo]::new()
            $start.FileName=(Get-Command git -CommandType Application -ErrorAction Stop|Select-Object -First 1).Source
            $start.UseShellExecute=$false;$start.RedirectStandardOutput=$true;$start.RedirectStandardError=$true
            foreach($argument in @('-C',$Root)+$Arguments){[void]$start.ArgumentList.Add($argument)}
            $process=[Diagnostics.Process]::new();$process.StartInfo=$start;$memory=[IO.MemoryStream]::new()
            try{
                [void]$process.Start();$copy=$process.StandardOutput.BaseStream.CopyToAsync($memory);$errorRead=$process.StandardError.ReadToEndAsync()
                $process.WaitForExit();$null=$copy.GetAwaiter().GetResult();$errorText=$errorRead.GetAwaiter().GetResult()
                if($process.ExitCode-ne0){throw "fixture git failed: $errorText"}
                Write-Output -NoEnumerate ([byte[]]$memory.ToArray())
            }finally{$memory.Dispose();$process.Dispose()}
        }
        function New-WindowsGitOwnedProcessShim([string]$Root,[ValidateSet('credential','hang')][string]$Mode,
            [string]$ObservationPath,[string]$ShimPidPath,[string]$DescendantPidPath) {
            $csc=Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
            if(-not(Test-Path -LiteralPath $csc -PathType Leaf)){throw "Required Windows .NET Framework compiler is missing: $csc"}
            [void][IO.Directory]::CreateDirectory($Root)
            $shim=Join-Path $Root 'git.exe'
            $source=Join-Path $script:RepositoryRoot 'tests/fixtures/windows-git-owned-process-shim.cs'
            $compilerOutput=@(& $csc /nologo /target:exe "/out:$shim" $source 2>&1)
            if($LASTEXITCODE-ne0-or-not(Test-Path -LiteralPath $shim -PathType Leaf)){
                throw "Windows Git owned-process shim compilation failed: $($compilerOutput-join' ')"
            }
            [IO.File]::WriteAllText((Join-Path $Root 'mode.txt'),$Mode,[Text.UTF8Encoding]::new($false))
            if($Mode-ceq'credential'){
                $realGit=(Get-Command git -CommandType Application -ErrorAction Stop|Select-Object -First 1).Source
                [IO.File]::WriteAllText((Join-Path $Root 'real-git-path.txt'),$realGit,[Text.UTF8Encoding]::new($false))
                [IO.File]::WriteAllText((Join-Path $Root 'observation-path.txt'),$ObservationPath,[Text.UTF8Encoding]::new($false))
            }else{
                [IO.File]::WriteAllText((Join-Path $Root 'shim-pid-path.txt'),$ShimPidPath,[Text.UTF8Encoding]::new($false))
                [IO.File]::WriteAllText((Join-Path $Root 'descendant-pid-path.txt'),$DescendantPidPath,[Text.UTF8Encoding]::new($false))
            }
            $Root
        }
        function New-GitCredentialPresenceShim([string]$Root,[string]$ObservationPath) {
            [void][IO.Directory]::CreateDirectory($Root)
            $realGit=(Get-Command git -CommandType Application -ErrorAction Stop|Select-Object -First 1).Source
            if($IsWindows){
                return New-WindowsGitOwnedProcessShim $Root credential $ObservationPath $null $null
            }else{
                $path=Join-Path $Root 'git';$log=$ObservationPath.Replace('"','\"');$git=$realGit.Replace('"','\"')
                $text="#!/bin/sh`ns=0; g=0; h=0`n[ -n `"`${STANDARD_VALIDATION_GITHUB_API_TOKEN+x}`" ] && s=1`n[ -n `"`${GITHUB_TOKEN+x}`" ] && g=1`n[ -n `"`${GH_TOKEN+x}`" ] && h=1`nprintf '%s,%s,%s\n' `"`$s`" `"`$g`" `"`$h`" >> `"$log`"`nexec `"$git`" `"`$@`"`n"
            }
            [IO.File]::WriteAllText($path,$text,[Text.UTF8Encoding]::new($false))
            if(-not$IsWindows){[IO.File]::SetUnixFileMode($path,[IO.UnixFileMode]::UserRead-bor[IO.UnixFileMode]::UserWrite-bor[IO.UnixFileMode]::UserExecute)}
            $Root
        }
        function Copy-FixtureValue($Value){$Value|ConvertTo-Json -Depth 30|ConvertFrom-Json}
        function Set-FixturePendingPrerequisites($Manifest,[string]$RepositoryId='skill-darktide-translate') {
            $entry=@($Manifest.repositories|Where-Object{$_.id-eq$RepositoryId})[0]
            $entry.status='pending-prerequisites'
            $entry|Add-Member -Force prerequisites @([pscustomobject]@{
                    id='fixture-prerequisite'
                    path=[string]$entry.files[0].path
                    requirement='Fixture prerequisite remains incomplete.'
                })
            $entry
        }
        $script:ExceptionFixtureConfigRoot = Join-Path $script:RepositoryRoot 'tests/fixtures/syp500'
        function New-ExceptionFixtureRepository([string]$Name,[switch]$WithoutExceptionSet) {
            $root=Join-Path $TestDrive $Name
            [void][IO.Directory]::CreateDirectory($root)
            [void](Invoke-SourceFixtureGit $root @('init','-q','-b','main'))
            [void](Invoke-SourceFixtureGit $root @('config','user.name','Fixture'))
            [void](Invoke-SourceFixtureGit $root @('config','user.email','fixture@example.test'))
            if($WithoutExceptionSet){
                [IO.File]::WriteAllText((Join-Path $root 'README.md'),'fixture',[Text.UTF8Encoding]::new($false))
            }else{
                Copy-Item -LiteralPath $script:ExceptionFixtureConfigRoot -Destination (Join-Path $root 'config') -Recurse
                $registry=Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $root 'config/skillspector-exceptions.json')|ConvertFrom-Json
                foreach($exception in @($registry.exceptions)){
                    $path=Join-Path $root "skills/$($exception.skillId)/$($exception.file)"
                    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $path))
                    if(-not(Test-Path -LiteralPath $path)){[IO.File]::WriteAllText($path,"fixture: $($exception.file)",[Text.UTF8Encoding]::new($false))}
                }
            }
            [void](Invoke-SourceFixtureGit $root @('add','.'))
            [void](Invoke-SourceFixtureGit $root @('commit','-q','-m','base'))
            [pscustomobject]@{Root=$root;Base=Get-SourceFixtureGitScalar $root @('rev-parse','HEAD')}
        }
        function Save-ExceptionFixtureCandidate([string]$Root,[string]$Message) {
            [void](Invoke-SourceFixtureGit $Root @('add','-A'))
            [void](Invoke-SourceFixtureGit $Root @('commit','-q','-m',$Message))
            Get-SourceFixtureGitScalar $Root @('rev-parse','HEAD')
        }
        function New-ExceptionFixtureRawPathCandidate([string]$Root,[string]$Base,[byte[]]$PathBytes,[string]$Message) {
            $blob=Get-SourceFixtureGitScalar $Root @('rev-parse','HEAD:config/skillspector-exceptions.json')
            $indexInput=[Collections.Generic.List[byte]]::new()
            $indexInput.AddRange([Text.Encoding]::ASCII.GetBytes("100644 $blob`t"))
            $indexInput.AddRange($PathBytes);$indexInput.Add(0)
            [void](Invoke-SourceFixtureGitWithInputBytes $Root @('update-index','--add','-z','--index-info') $indexInput.ToArray())
            $tree=Get-SourceFixtureGitScalar $Root @('write-tree')
            Get-SourceFixtureGitScalar $Root @('commit-tree',$tree,'-p',$Base,'-m',$Message)
        }
        function Get-ExceptionFixtureRegistry([string]$Root) {
            Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $Root 'config/skillspector-exceptions.json')|ConvertFrom-Json
        }
        function Set-ExceptionFixtureRegistry([string]$Root,$Registry) {
            # Candidate JSON is intentionally reformatted: semantic comparison must ignore object/array presentation and member order.
            Write-FixtureJson (Join-Path $Root 'config/skillspector-exceptions.json') $Registry
        }
        function Get-ExceptionFixtureBaseline([string]$Root,[string]$SkillId='review-bitbucket-pull-request') {
            Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $Root "config/skillspector-exceptions/$SkillId.baseline.json")|ConvertFrom-Json
        }
        function Set-ExceptionFixtureBaseline([string]$Root,$Baseline,[string]$SkillId='review-bitbucket-pull-request') {
            Write-FixtureJson (Join-Path $Root "config/skillspector-exceptions/$SkillId.baseline.json") $Baseline
        }
        function New-ScannerTransitionFixture {
            param(
                [string]$Name,
                [string]$OldVersion='2.13.4',
                [string]$OldWheel='c5e7f290897c65018013a6e37022fabdd2ba1aeeb4994b65df2de8b0d536bea0',
                [string]$NewVersion='2.13.6',
                [string]$NewWheel='e7b46c55e726405b2a068d375d1ee8e799e15d86f3fc05f84feb5ba962198b15',
                [scriptblock]$BaseMutation,
                [scriptblock]$Mutation
            )
            $fixture=New-ExceptionFixtureRepository $Name
            if($null-ne$BaseMutation){
                $baseRegistry=Get-ExceptionFixtureRegistry $fixture.Root
                $baseBaseline=Get-ExceptionFixtureBaseline $fixture.Root
                & $BaseMutation $baseRegistry $baseBaseline $fixture.Root
                Set-ExceptionFixtureRegistry $fixture.Root $baseRegistry
                Set-ExceptionFixtureBaseline $fixture.Root $baseBaseline
                $fixture.Base=Save-ExceptionFixtureCandidate $fixture.Root 'establish scanner transition base mutation'
            }
            if($OldVersion-cne'2.13.4'-or$OldWheel-cne'c5e7f290897c65018013a6e37022fabdd2ba1aeeb4994b65df2de8b0d536bea0'){
                $oldRegistry=Get-ExceptionFixtureRegistry $fixture.Root
                $oldRegistry.scanner.version=$OldVersion;$oldRegistry.scanner.wheelSha256=$OldWheel
                Set-ExceptionFixtureRegistry $fixture.Root $oldRegistry
                foreach($file in @(Get-ChildItem -LiteralPath (Join-Path $fixture.Root 'config/skillspector-exceptions') -Filter '*.baseline.json')){
                    $oldBaseline=Get-Content -Raw -Encoding UTF8 -LiteralPath $file.FullName|ConvertFrom-Json
                    $oldBaseline.scanner_version=$OldVersion;Write-FixtureJson $file.FullName $oldBaseline
                }
                $fixture.Base=Save-ExceptionFixtureCandidate $fixture.Root 'establish retained scanner base'
            }
            $registry=Get-ExceptionFixtureRegistry $fixture.Root
            $registry.scanner.version=$NewVersion;$registry.scanner.wheelSha256=$NewWheel
            $registry.baselines=@($registry.baselines|Where-Object skillId -ceq 'review-bitbucket-pull-request')
            $registry.exceptions=@($registry.exceptions|Where-Object skillId -ceq 'review-bitbucket-pull-request')
            $baseline=Get-ExceptionFixtureBaseline $fixture.Root
            $baseline.scanner_version=$NewVersion
            $newHashes=@(
                'sha256:cd03ffaa57a764f8a960ca4af6dc774b56f8374b008a9e116be86274b81bcb13',
                'sha256:9cd21ec5e6c12ebcfd4e4c5161fccfbfe197a8c56f81aa6ce872ba2d21f61d03',
                'sha256:07daccad20dd2bc1d865c5d7657d9242d4866c66017c25256139f14163c97806'
            )
            for($index=0;$index-lt$baseline.fingerprints.Count;$index++){
                $oldHash=[string]$baseline.fingerprints[$index].hash;$newHash=$newHashes[$index]
                $exception=@($registry.exceptions|Where-Object fingerprint -ceq $oldHash)
                if($exception.Count-ne1){throw "Transition fixture fingerprint '$oldHash' has no unique exception."}
                $baseline.fingerprints[$index].hash=$newHash;$exception[0].fingerprint=$newHash
            }
            if($null-ne$Mutation){& $Mutation $registry $baseline $fixture.Root}
            Set-ExceptionFixtureRegistry $fixture.Root $registry
            Set-ExceptionFixtureBaseline $fixture.Root $baseline
            Get-ChildItem -LiteralPath (Join-Path $fixture.Root 'config/skillspector-exceptions') -Filter '*.baseline.json'|Where-Object Name -cne `
                'review-bitbucket-pull-request.baseline.json'|Remove-Item -Force
            [pscustomobject]@{Root=$fixture.Root;Base=$fixture.Base;Candidate=Save-ExceptionFixtureCandidate $fixture.Root 'scanner transition candidate'}
        }
        function Get-ScannerTransitionSuppressedFindings($Fixture) {
            @(Get-GateCandidateTransitionExpectations $Fixture.Root $Fixture.Candidate|ForEach-Object{
                [pscustomobject]@{skillId=$_.skillId;ruleId=$_.ruleId;severity='medium';file=$_.file;line=[long]$_.startLine;suppressionReason=$_.reason}
            })
        }
        function Get-ScannerTransitionOutputHash([string]$Stdout,[string]$Stderr) {
            $sha=[Security.Cryptography.SHA256]::Create()
            try{
                $bytes=[Text.UTF8Encoding]::new($false).GetBytes($Stdout+"`n---stderr---`n"+$Stderr)
                ([BitConverter]::ToString($sha.ComputeHash($bytes))-replace'-','').ToLowerInvariant()
            }finally{$sha.Dispose()}
        }
        function New-ScannerTransitionEvidenceFixture($Fixture,[object[]]$Suppressed,[string]$Status='passed') {
            $artifacts=Join-Path $TestDrive ('transition-evidence-'+[guid]::NewGuid().ToString('N'))
            [void][IO.Directory]::CreateDirectory($artifacts)
            $eventId=[guid]::NewGuid().ToString();$stageId='skillspector-static';$candidateId='candidate-fixture'
            $eventPath=Join-Path $artifacts "event-$eventId.json"
            $envelope=if($Status-ceq'platform-unavailable'){
                [ordered]@{schemaVersion=1;status='platform-unavailable';decision='PLATFORM_UNAVAILABLE'}
            }else{[ordered]@{suppressedFindings=@($Suppressed)}}
            $stdout=$envelope|ConvertTo-Json -Depth 20 -Compress;$stderr=''
            $process=[ordered]@{startedAt='2026-11-20T00:00:00Z';endedAt='2026-11-20T00:00:01Z'
                exitCode=if($Status-ceq'platform-unavailable'){1}else{0};status=$Status;stdout=$stdout;stderr=$stderr
                cleanedUp=$true;processOwnership=$null}
            Write-FixtureJson $eventPath ([ordered]@{schemaVersion=1;eventId=$eventId;stageId=$stageId;toolId='static-analyzer'
                skillId=$null;candidateId=$candidateId;process=$process;stdout=$stdout;stderr=$stderr})
            $report=[pscustomobject]@{sourceValidation=[pscustomobject]@{events=@([pscustomobject]@{
                eventId=$eventId;stageId=$stageId;toolId='static-analyzer';skillId=$null;candidateId=$candidateId
                commandSha256=('a'*64);exitCode=$process.exitCode;status=$Status
                outputPath=$eventPath;outputSha256=Get-ScannerTransitionOutputHash $stdout $stderr;cleanedUp=$true;processOwnership=$null
            })}}
            [pscustomobject]@{Artifacts=$artifacts;EventPath=$eventPath;Report=$report}
        }
        function Assert-ScannerTransitionEvidenceFixture($Fixture,[object[]]$Suppressed,[string]$Status='passed') {
            $evidence=New-ScannerTransitionEvidenceFixture $Fixture $Suppressed $Status
            Assert-GateExceptionScannerTransitionEvidence $script:RepositoryRoot $Fixture.Root $Fixture.Base $Fixture.Candidate `
                $evidence.Report $evidence.Artifacts
        }
        function Replace-ExceptionFixtureRegistryText([string]$Root,[string]$Pattern,[string]$Replacement) {
            $path=Join-Path $Root 'config/skillspector-exceptions.json'
            $text=[IO.File]::ReadAllText($path,[Text.Encoding]::UTF8)
            $updated=[regex]::new($Pattern).Replace($text,$Replacement,1)
            if($updated-ceq$text){throw "Fixture registry pattern was not found: $Pattern"}
            [IO.File]::WriteAllText($path,$updated,[Text.UTF8Encoding]::new($false))
        }
        function Move-ExceptionFixtureIndexPath([string]$Root,[string]$Source,[string]$Destination) {
            $oid=Get-SourceFixtureGitScalar $Root @('rev-parse',"HEAD:$Source")
            [void](Invoke-SourceFixtureGit $Root @('update-index','--force-remove','--',$Source))
            [void](Invoke-SourceFixtureGit $Root @('update-index','--add','--cacheinfo',"100644,$oid,$Destination"))
            [void](Invoke-SourceFixtureGit $Root @('commit','-q','-m','case-only rename'))
            Get-SourceFixtureGitScalar $Root @('rev-parse','HEAD')
        }
        function Assert-ExactObjectShape($Value,[string[]]$Properties){
            (@($Value.PSObject.Properties.Name)-join',')|Should Be ($Properties-join',')
        }
        function Get-SourceFixtureFailure([scriptblock]$Action){try{& $Action
        return $null}catch{return [string]$_.Exception.Message}}
        function New-SourceFixtureLease([string]$Name) {
            $boundary=if(-not[string]::IsNullOrWhiteSpace($env:RUNNER_TEMP)){
                [IO.Path]::GetFullPath($env:RUNNER_TEMP)
            }else{[IO.Path]::GetFullPath([IO.Path]::GetTempPath())}
            $safeName=$Name-replace'[^A-Za-z0-9-]','-'
            $root=Join-Path $boundary ("p11-s-$safeName-"+[guid]::NewGuid().ToString('N').Substring(0,8))
            if(Test-Path -LiteralPath $root){throw 'Source-gate fixture lease already exists.'}
            [void][IO.Directory]::CreateDirectory($root)
            [pscustomobject]@{Root=$root;Boundary=$boundary}
        }
        function Remove-SourceFixtureLease($Lease) {
            if($null-eq$Lease-or-not(Test-Path -LiteralPath $Lease.Root)){return}
            $root=[IO.Path]::GetFullPath([string]$Lease.Root)
            $boundary=[IO.Path]::GetFullPath([string]$Lease.Boundary).TrimEnd(
                [IO.Path]::DirectorySeparatorChar,[IO.Path]::AltDirectorySeparatorChar)+[IO.Path]::DirectorySeparatorChar
            if(-not$root.StartsWith($boundary,[StringComparison]::OrdinalIgnoreCase)){
                throw 'Source-gate fixture lease escaped its cleanup boundary.'
            }
            Remove-Item -LiteralPath $root -Recurse -Force
        }
        function Copy-GatePlatformRuntimeFixture([string]$AuthorityRoot) {
            $sourceRoot=Join-Path $script:RepositoryRoot 'scripts'
            $manifestPath=Join-Path $sourceRoot 'platform-runtime.psd1'
            $manifest=Import-PowerShellDataFile $manifestPath
            foreach($relative in @('platform-runtime.psd1')+@($manifest.FileList)|Select-Object -Unique){
                $source=Join-Path $sourceRoot $relative
                $destination=Join-Path (Join-Path $AuthorityRoot 'scripts') $relative
                [void][IO.Directory]::CreateDirectory((Split-Path -Parent $destination))
                Copy-Item -LiteralPath $source -Destination $destination
            }
        }
        function New-MinimalConsumerFixture([string]$Root,$Entry,[string]$SkillId){
            [void][IO.Directory]::CreateDirectory($Root)
            [void](Invoke-SourceFixtureGit $Root @('init','-q','-b','main'))
            [void](Invoke-SourceFixtureGit $Root @('config','user.name','Fixture'))
            [void](Invoke-SourceFixtureGit $Root @('config','user.email','fixture@example.test'))
            foreach($path in @("skills/$SkillId/SKILL.md",'config/consumer-gate.json')+@($Entry.requiredRepositoryChecks|Where-Object kind -eq `
                general|ForEach-Object path)){[void][IO.Directory]::CreateDirectory((Split-Path -Parent (Join-Path $Root $path)))}
            [IO.File]::WriteAllText((Join-Path $Root "skills/$SkillId/SKILL.md"),'---`nname: fixture`ndescription: fixture`n---`n')
            foreach ($check in @($Entry.requiredRepositoryChecks | Where-Object kind -eq general)) {
                [IO.File]::WriteAllText(
                    (Join-Path $Root ([string]$check.path)),
                    'param([string]$RepositoryRoot)`n'
                )
            }
            $config=[ordered]@{schemaVersion=1
            repositoryId=[string]$Entry.id
            sourceRepository=[string]$Entry.repository
            activeSkills=@($SkillId)
            repositoryChecks=@($Entry.requiredRepositoryChecks)}
            Write-FixtureJson (Join-Path $Root 'config/consumer-gate.json') $config
            [void](Invoke-SourceFixtureGit $Root @('add','.'))
            [void](Invoke-SourceFixtureGit $Root @('commit','-q','-m','fixture'))
            $config
        }

        function New-F3ObservationRoot([string]$Purpose){
            $directory=New-Item -ItemType Directory -Path (Join-Path $TestDrive ('syp827-'+[guid]::NewGuid().ToString('N'))) -ErrorAction Stop
            $root=[IO.Path]::GetFullPath($directory.FullName)
            [ordered]@{instanceId=[IO.Path]::GetFileName($root);purpose=$Purpose;localRoot=$root}|ConvertTo-Json|Set-Content (Join-Path $root 'observation-instance.json')
            $root
        }
        function Export-F3Observation([string]$LocalRoot){
            if([string]::IsNullOrWhiteSpace($env:SYP827_FIX2_EVIDENCE_ROOT)){return}
            $testRoot=[IO.Path]::GetFullPath([string]$TestDrive).TrimEnd('/','\')+[IO.Path]::DirectorySeparatorChar
            $source=[IO.Path]::GetFullPath($LocalRoot)
            $comparison=if($IsWindows){[StringComparison]::OrdinalIgnoreCase}else{[StringComparison]::Ordinal}
            if(-not$source.StartsWith($testRoot,$comparison)){throw 'Observation export must belong to the current TestDrive.'}
            $external=[IO.Path]::GetFullPath($env:SYP827_FIX2_EVIDENCE_ROOT);[void][IO.Directory]::CreateDirectory($external)
            $destination=Join-Path $external ([IO.Path]::GetFileName($source))
            if(Test-Path -LiteralPath $destination){throw 'Observation export instance already exists.'}
            Copy-Item -LiteralPath $source -Destination $destination -Recurse
        }
        # Shared local fixture execution lets InterT57 create both sides in its own lifetime.
        function Invoke-F3PesterFixture {

        param($scenario,[string]$ObservationRoot)
        $fixtureRoot=New-F3ObservationRoot 'pester-work'
        $observationGroupRoot=if($ObservationRoot){[IO.Path]::GetFullPath($ObservationRoot)}else{New-F3ObservationRoot 'pester-observations'}
        $parameterizedObservationRoot=Join-Path $observationGroupRoot $scenario
        if($scenario-like'parameterized-*'){[void][IO.Directory]::CreateDirectory($parameterizedObservationRoot)}
        $fixturePesterVersion=if($scenario-eq'success-630'-or$scenario-like'parameterized-*630'){'6.3.0'}else{'6.2.0'}
        $coreRunId = '1234567890abcdef1234567890abcdef'
        if ($scenario -in @('success-runner','cleanup-budget')) {
            Remove-Variable StandardValidationPlatformBinding -Scope Script -ErrorAction SilentlyContinue
            . (Join-Path $script:RepositoryRoot 'scripts/Invoke-StandardValidation.ps1') `
                -CandidateRoot $TestDrive -AdapterPath 'unused' -ArtifactsRoot $TestDrive `
                -SourceRepository 'https://example.test/consumer-check.git' -SourceRevision ('a'*40) -BaseRevision ('b'*40) -DefineFunctionsOnly
            Initialize-StandardValidationPlatformRuntime
        }
        $workRoot = Join-Path $fixtureRoot 'work'
        $candidate = Join-Path $workRoot "$coreRunId/candidate"
        $runtime = Join-Path $workRoot 'runtime/consumer'
        $installRoot = Join-Path $workRoot 'runtime/installed/pester'
        $sourceTools = Join-Path $workRoot 'source-tools'
        foreach ($directory in @($candidate,$runtime,$installRoot,$sourceTools,(Join-Path $candidate 'config'),(Join-Path $candidate 'tests'))) {
            [void][IO.Directory]::CreateDirectory($directory)
        }
        Copy-Item (Join-Path $script:RepositoryRoot 'scripts/consumer/Invoke-ConsumerRepositoryCheck.ps1') `
            (Join-Path $runtime 'Invoke-ConsumerRepositoryCheck.ps1')
        Write-FixtureJson (Join-Path $candidate 'config/consumer-gate.json') ([ordered]@{
                repositoryChecks=@([ordered]@{ id='pester'
                 kind='pester'
                 path='tests' })
                activeSkills=@('fixture')
            })
        [IO.File]::WriteAllText(
            (Join-Path $candidate 'tests/Fixture.Tests.ps1'),
            "Describe 'fixture' { It 'passes' { 1 | Should -Be 1 } }`n",
            [Text.UTF8Encoding]::new($false)
        )
        $parameterized=$scenario-like'parameterized-*'
        if($parameterized){
            # Given: identical UTF-8/LF source, independent row expectations and real source extents for both versions.
            $parameterizedSource=@'
Describe 'parent <group>' -ForEach @(@{group='G'}) {
    It 'row <group> <value>' -ForEach @(@{value='X'},@{value='Y'}) { if($group-cne'G'-or$value-cnotin@('X','Y')){throw 'row data differs'} }
    It 'inherits <group>' { if($group-cne'G'){throw 'parent data missing'} }
    It 'same' { if($group-cne'G'){throw 'first offset data differs'} }
    It 'same' { if($group-cne'G'){throw 'second offset data differs'} }
}
'@+"`n"
            [IO.File]::WriteAllText((Join-Path $candidate 'tests/Fixture.Tests.ps1'),$parameterizedSource,[Text.UTF8Encoding]::new($false))
            $tokens=$null;$errors=$null;$fixtureAst=[Management.Automation.Language.Parser]::ParseFile((Join-Path $candidate 'tests/Fixture.Tests.ps1'),[ref]$tokens,[ref]$errors)
            $caseBlocks=@($fixtureAst.EndBlock.Statements[0].PipelineElements[0].CommandElements[-1].ScriptBlock.EndBlock.Statements|ForEach-Object{$_.PipelineElements[0].CommandElements[-1].ScriptBlock})
            $parameterizedExpected=@(foreach($row in @(@{i=0;name='parent G.row G X'},@{i=0;name='parent G.row G Y'},@{i=1;name='parent G.inherits G'},@{i=2;name='parent G.same'},@{i=3;name='parent G.same'})){
                $offset=$caseBlocks[$row.i].Extent.StartOffset
                $tuple=ConvertTo-Json -InputObject ([object[]]@('FIXTURE.TESTS.PS1',$offset,$row.name)) -Compress -Depth 3
                [ordered]@{identity=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($tuple));sourceFile='Fixture.Tests.ps1';sourceStartOffset=$offset;sourceStartLine=$caseBlocks[$row.i].Extent.StartLineNumber;expandedPath=$row.name;result='Passed';identityError=$null}
            })
        }
        if ($scenario -in @('partial','failed')) {
            [IO.File]::WriteAllText(
                (Join-Path $candidate 'tests/Unreported.Tests.ps1'),
                "Describe 'unreported' { It 'passes' { 1 | Should -Be 1 } }`n",
                [Text.UTF8Encoding]::new($false)
            )
        }
        if ($scenario -in @('exclusive','cleanup-budget')) {
            [void][IO.Directory]::CreateDirectory((Join-Path $workRoot 'worker-markers'))
            [IO.File]::WriteAllText((Join-Path $candidate 'tests/A.Tests.ps1'), ('#' * 1200))
            $middle = if ($scenario -eq 'exclusive') { "#PeStEr:No-PaRaLlEl`n" } else { '' }
            [IO.File]::WriteAllText((Join-Path $candidate 'tests/B.Tests.ps1'), $middle + ('#' * 800))
        }
        if ($scenario -eq 'real-hidden') {
            [IO.File]::SetAttributes((Join-Path $candidate 'tests/Fixture.Tests.ps1'),[IO.FileAttributes]::Hidden)
        }
        if ($scenario -eq 'real-cross-file-discovery') {
            [IO.File]::WriteAllText((Join-Path $candidate 'tests/A.Tests.ps1'), @'
$env:SYP730_FIXTURE_DISCOVERY_STATE = [string]$PID
Describe 'source' { It 'passes' { 1 | Should -Be 1 } }
'@)
            [IO.File]::AppendAllText((Join-Path $candidate 'tests/Fixture.Tests.ps1'), @'
if ($env:SYP730_FIXTURE_DISCOVERY_STATE) {
    Describe 'dependent' { It 'is visible only in full discovery' { 1 | Should -Be 1 } }
}
'@)
        }
        if ($scenario -eq 'real-data-driven') {
            [IO.File]::WriteAllText((Join-Path $candidate 'tests/Fixture.Tests.ps1'), @'
Describe 'parent <group>' -ForEach @(@{group='G'}) {
    It 'case <group> <value>' -ForEach @(@{value='X'},@{value='Y'}) { 1 | Should -Be 1 }
    It 'inherits <group> <_.group>' { 1 | Should -Be 1 }
}
'@)
        }
        if ($scenario -eq 'parallel') {
            $hiddenDirectory = Join-Path $candidate 'tests/.hidden'
            [void][IO.Directory]::CreateDirectory($hiddenDirectory)
            foreach ($name in @('.hidden/Example.Tests.ps1','B.Tests.ps1','Foo.tests.ps1','D.Tests.ps1','e.Tests.ps1')) {
                [IO.File]::WriteAllText((Join-Path $candidate "tests/$name"), "# $name`n")
            }
            if ($IsWindows) {
                [IO.File]::SetAttributes($hiddenDirectory,[IO.FileAttributes]::Hidden)
                [IO.File]::SetAttributes((Join-Path $candidate 'tests/e.Tests.ps1'),[IO.FileAttributes]::Hidden)
            }
            [IO.File]::AppendAllText((Join-Path $candidate 'tests/B.Tests.ps1'), ('#' * 500))
            [IO.File]::AppendAllText((Join-Path $candidate 'tests/D.Tests.ps1'), ('#' * 300))
            [void][IO.Directory]::CreateDirectory((Join-Path $workRoot 'worker-markers'))
        }
        if ($scenario -in @('duplicate-discovery','duplicate-execution','different-identities',
                'missing-discovered-file','deadline-at-completion','deadline-after-loop','hard-linked-result','inherited-pipe','cleanup-budget')) {
            $trustedCopy = Join-Path $runtime 'Invoke-ConsumerRepositoryCheck.ps1'
            $sourceText = [IO.File]::ReadAllText($trustedCopy)
            $injection = switch ($scenario) {
                'duplicate-discovery' { '$workerResult.discoveryCases[1] = $workerResult.discoveryCases[0]' }
                'duplicate-execution' { '$workerResult.executionCases[1] = $workerResult.executionCases[0]' }
                'different-identities' {
                    '$workerResult.executionCases[1] = $workerResult.executionCases[1].PSObject.Copy(); ' +
                    '$workerResult.executionCases[1].expandedPath = ''fixture/other''; ' +
                    '$workerResult.executionCases[1].identity = Get-ConsumerPesterIdentity $File $workerResult.executionCases[1].sourceStartOffset ''fixture/other'''
                }
                'missing-discovered-file' { '[void]$discoveredFiles.Remove($testFiles[0])' }
                'deadline-at-completion' { '$Deadline = [DateTimeOffset]::MinValue' }
                'deadline-after-loop' { '$Deadline = [DateTimeOffset]::MinValue' }
                'hard-linked-result' { '$null = New-Item -ItemType HardLink -Path (Join-Path $workRoot ''linked-result.json'') -Target $ResultPath' }
                'inherited-pipe' { '[Console]::Error.WriteLine("fixture-cleanup-attempt parent-exited=$($worker.process.HasExited)")' }
                # 三個實際 worker 逾時，讓擷取工作維持待處理，重現管線未及關閉的等待成本。
                'cleanup-budget' { '$worker.stdout.pending = [Threading.Tasks.TaskCompletionSource[int]]::new().Task' }
            }
            $anchor = switch ($scenario) {
                'missing-discovered-file' { 'if (' + "`n" + '        $workerResultCount -ne $testFiles.Count -or' }
                'deadline-at-completion' { '[Console]::Error.Write($worker.stderr.text.ToString())' }
                'deadline-after-loop' { 'if (-not $endsWithNewline) { [Console]::Out.WriteLine() }' }
                'hard-linked-result' { 'try { $stream.Write($bytes); $stream.Flush($true) } finally { $stream.Dispose() }' }
                'inherited-pipe' { '$worker.process.Kill($true)' }
                'cleanup-budget' { 'Start-ConsumerPesterWorker $worker $powerShell $scriptPath' }
                default { 'Assert-ConsumerPesterWorkerDirectory ([IO.Path]::GetDirectoryName($ResultPath)) $runRoot' + "`n" + '    $bytes =' }
            }
            $sourceText = $sourceText.Replace("`r`n","`n")
            if (-not $sourceText.Contains($anchor)) { throw "找不到測試注入位置：$scenario" }
            $replacement = if ($scenario -in @('deadline-at-completion','deadline-after-loop','hard-linked-result','cleanup-budget')) {
                "$anchor`n    $injection"
            } else { "$injection`n    $anchor" }
            [IO.File]::WriteAllText($trustedCopy,$sourceText.Replace($anchor,$replacement))
        }
        $module = @'
function New-PesterConfiguration {
    [pscustomobject]@{
        Run = [pscustomobject]@{ Path=$null; PassThru=$false; RepoRoot=$null; SkipRun=$false }
        Output = [pscustomobject]@{ Verbosity=$null }
        TestRegistry = [pscustomobject]@{ Enabled=$true }
    }
}
function Invoke-Pester {
    param($Configuration)
    if (-not $Configuration.Run.PassThru -or $Configuration.Output.Verbosity -cne 'None' -or
        $Configuration.TestRegistry.Enabled -or $Configuration.Run.RepoRoot -cne (Get-Location).Path) {
        throw 'Unexpected Pester configuration.'
    }
    $scenario = [string]$env:STANDARD_VALIDATION_FIXTURE_PESTER_SCENARIO
    $path = [WildcardPattern]::Unescape($Configuration.Run.Path)
    if ($Configuration.Run.SkipRun) {
        if ($path -cne (Join-Path $Configuration.Run.RepoRoot 'tests')) { throw 'Expected complete tests tree.' }
        if ($scenario -eq 'baseline-error') { throw 'fixture discovery failed' }
        $files = @(Get-ChildItem -LiteralPath $path -Force -Recurse -File | Where-Object Name -ILike '*.Tests.ps1')
        if ($scenario -eq 'baseline-file-drift') { $files = @() }
        $tests = @(foreach ($entry in $files) {
            $block = (Get-Command $entry.FullName -CommandType ExternalScript).ScriptBlock
            $paths = switch ($scenario) {
                'baseline-drift' { 'fixture/baseline-only'; ('x' * 300) }
                { $_ -in @('duplicate-discovery','duplicate-execution','different-identities') } { 'fixture/passes'; 'fixture/second' }
                'failed' { if ($entry.Name -ceq 'Fixture.Tests.ps1') { 'fixture/failed-case' } else { 'fixture/passes' } }
                default { 'fixture/passes' }
            }
            foreach ($expanded in $paths) {
                [pscustomobject]@{ ScriptBlock=$block; ExpandedPath=$expanded; Result='NotRun'; Executed=$false }
            }
        })
        return [pscustomobject]@{
            Result='NotRun'; Tests=$tests; TotalCount=$tests.Count; FailedCount=0; FailedBlocksCount=0; FailedContainersCount=0
            Containers=@($files | ForEach-Object { [pscustomobject]@{ Name=$_.FullName } })
        }
    }
    $file = Get-Item -LiteralPath $path -Force
    if ($file.PSIsContainer) { throw 'Expected one test file per worker.' }
    $block = (Get-Command $file.FullName -CommandType ExternalScript).ScriptBlock
    if ($scenario -eq 'parallel') {
        if ($env:FIXTURE_PARALLEL_TOKEN -or $env:FIXTURE_PARALLEL_SECRET -or $env:FIXTURE_PARALLEL_PASSWORD -or
            $env:FIXTURE_PARALLEL_PRIVATE_KEY) { throw 'Worker inherited a credential variable.' }
        if ((git config --get maintenance.auto) -cne 'false' -or (git config --get gc.autoDetach) -cne 'false') {
            throw 'Worker did not inherit git configuration.'
        }
        $start = [Diagnostics.Stopwatch]::GetTimestamp()
        $markerRoot = Join-Path (Get-Location).Path '../../worker-markers'
        [IO.File]::WriteAllText((Join-Path $markerRoot "$PID.started"),'')
        $barrier = [Diagnostics.Stopwatch]::StartNew()
        while ([IO.Directory]::GetFiles($markerRoot,'*.started').Length -lt 3) {
            if ($barrier.Elapsed.TotalSeconds -ge 15) { throw '未有三個 worker 同時在途。' }
            Start-Sleep -Milliseconds 20
        }
        $end = [Diagnostics.Stopwatch]::GetTimestamp()
        $relative = [IO.Path]::GetRelativePath((Join-Path $Configuration.Run.RepoRoot 'tests'),$file.FullName).Replace('\','/')
        [Console]::Out.WriteLine("$relative|$PID|$start|$end")
        [Console]::Error.WriteLine("fixture-stderr $relative")
    }
    if ($scenario -eq 'exclusive') {
        $markerRoot = Join-Path (Get-Location).Path '../../worker-markers'
        $start = [Diagnostics.Stopwatch]::GetTimestamp()
        [IO.File]::WriteAllText((Join-Path $markerRoot "$($file.Name).started"),'')
        if ($file.Name -ceq 'A.Tests.ps1') {
            # 等待其他 worker 嘗試起跑，讓少了獨佔限制的版本穩定暴露重疊。
            $barrier = [Diagnostics.Stopwatch]::StartNew()
            while ([IO.Directory]::GetFiles($markerRoot,'*.started').Length -lt 2 -and $barrier.Elapsed.TotalSeconds -lt 3) {
                Start-Sleep -Milliseconds 20
            }
        }
        Start-Sleep -Milliseconds 300
        $end = [Diagnostics.Stopwatch]::GetTimestamp()
        [Console]::Out.WriteLine("$($file.Name)|$PID|$start|$end")
    }
    if ($scenario -eq 'missing-result') { [Environment]::Exit(0) }
    if ($scenario -eq 'nonzero') { [Environment]::Exit(17) }
    if ($scenario -eq 'timeout') { Start-Sleep -Seconds 30 }
    if ($scenario -eq 'cleanup-budget') {
        $markerRoot = Join-Path (Get-Location).Path '../../worker-markers'
        [IO.File]::WriteAllText((Join-Path $markerRoot "$($file.Name).started"),'')
        Start-Sleep -Seconds 30
    }
    if ($scenario -eq 'inherited-pipe') {
        $childStart = [Diagnostics.ProcessStartInfo]::new((Get-Process -Id $PID).Path)
        $childStart.UseShellExecute = $false
        $childStart.CreateNoWindow = $true
        $childStart.RedirectStandardInput = $true
        foreach ($argument in @('-NoProfile','-NonInteractive','-Command',
                '[Console]::Out.WriteLine(''descendant-holds-pipe''); Start-Sleep -Seconds 20')) {
            $childStart.ArgumentList.Add($argument)
        }
        $child = [Diagnostics.Process]::Start($childStart)
        try { $child.StandardInput.Dispose() } finally { $child.Dispose() }
        # 讓直接子行程先退出，只留下持有輸出管線的後代。
        [Environment]::Exit(0)
    }
    if ($scenario -eq 'output-quota') { [Console]::Out.Write('x' * (1MB + 1)) }
    if ($scenario -eq 'snapshot-changed') { [IO.File]::AppendAllText($file.FullName, "`n# changed") }
    if ($scenario -eq 'closure-changed') { [IO.File]::AppendAllText((Join-Path $PSScriptRoot 'lib/helper.ps1'), '# changed') }
    if ($scenario -eq 'failed' -and $file.Name -cne 'Fixture.Tests.ps1') { $scenario = 'passing-file' }
    $resultName = switch ($scenario) {
        'skipped' { 'Skipped' }
        'notrun' { 'NotRun' }
        'failed' { 'Failed' }
        default { 'Passed' }
    }
    $executed = $scenario -ne 'notrun'
    $expandedPath = if ($scenario -eq 'failed') { 'fixture/failed-case' } else { 'fixture/passes' }
    $test = [pscustomobject]@{ ScriptBlock=$block; ExpandedPath=$expandedPath; Result=$resultName; Executed=$executed }
    $tests = @(switch ($scenario) {
        { $_ -in @('duplicate-discovery','duplicate-execution','different-identities') } {
            $test
            [pscustomobject]@{ ScriptBlock=$block; ExpandedPath='fixture/second'; Result='Passed'; Executed=$true }
        }
        'empty' {}
        'partial' { if ($file.Name -cne 'Unreported.Tests.ps1') { $test } }
        default { $test }
    })
    $total = $tests.Count
    $containers = switch ($scenario) {
        'wrong-container' { [pscustomobject]@{ Name=(Join-Path $file.DirectoryName 'Other.Tests.ps1') } }
        'partial' { if ($file.Name -cne 'Unreported.Tests.ps1') { [pscustomobject]@{ Name=$file.FullName } } }
        default { [pscustomobject]@{ Name=$file.FullName } }
    }
    [pscustomobject]@{
        Result = if ($scenario -in @('skipped','notrun','empty','failed')) { 'Failed' } else { 'Passed' }
        Tests = $tests
        Containers = @($containers | Where-Object { $null -ne $_ })
        TotalCount = if ($scenario -eq 'malformed-result') { [string]$total } else { $total }
        PassedCount = if ($resultName -eq 'Passed') { $total } else { 0 }
        FailedCount = if ($resultName -eq 'Failed') { $total } else { 0 }
        SkippedCount = if ($resultName -eq 'Skipped') { $total } else { 0 }
        InconclusiveCount = 0
        NotRunCount = if ($resultName -eq 'NotRun') { $total } else { 0 }
        FailedBlocksCount = 0
        FailedContainersCount = 0
    }
}
Export-ModuleMember -Function New-PesterConfiguration,Invoke-Pester
'@
        if($parameterized){
            # Lazy Pester API model only. The coordinator and per-file worker source stay unmodified.
            $module=@'
Add-Type @"
namespace Pester {
 public class Block { public bool IsRoot; public object Data; public string Name; public string ExpandedPath; public Block Parent; public object ScriptBlock; }
 public class Test { public string Name; public string ExpandedPath; public object Data; public Block Block; public object ScriptBlock; public string Result; public bool Executed; }
}
"@
$script:ScriptBlockSessionStateInternalProperty=[scriptblock].GetProperty('SessionStateInternal',[Reflection.BindingFlags]'Instance,NonPublic')
function Add-DataToContext($Destination,$Data){
 if(-not$Destination.ContainsKey('_')){$Destination['_']=$Data}
 if($Data-is[Collections.IDictionary]){foreach($pair in $Data.GetEnumerator()){if(-not$Destination.ContainsKey($pair.Key)){$Destination[$pair.Key]=$pair.Value}}}
}
function Format-NicelyForTemplate($Value){[string]$Value}
function Write-FixtureApiObservation($Api){
 $out=$env:STANDARD_VALIDATION_FIXTURE_PESTER_OBSERVATION_ROOT
 [void][IO.Directory]::CreateDirectory($out)
 @{pid=$PID;api=$Api;workerFile=$env:STANDARD_VALIDATION_PESTER_WORKER_FILE;synthetic=$true}|ConvertTo-Json -Compress|Add-Content (Join-Path $out ("api-$PID.jsonl"))
}
function Expand-NameForSkippedTest($Name,$Data,$FormatNicelyForTemplate){
 Write-FixtureApiObservation 'Expand-NameForSkippedTest'
 $Name.Replace('<group>',[string]$group).Replace('<value>',[string]$value)
}
function Expand-NameFromData($Name,$Data,$SessionStateInternal,$FormatNicelyForTemplate){
 Write-FixtureApiObservation 'Expand-NameFromData'
 if($null-eq$SessionStateInternal){throw 'Missing original fixture session state.'}
 $sb=[scriptblock]::Create('"'+$Name.Replace('<group>','$group').Replace('<value>','$value')+'"')
 $script:ScriptBlockSessionStateInternalProperty.SetValue($sb,$SessionStateInternal)
 $context=@{};Add-DataToContext $context $Data;$vars=[Collections.Generic.List[Management.Automation.PSVariable]]::new()
 foreach($pair in $context.GetEnumerator()){$vars.Add([Management.Automation.PSVariable]::new($pair.Key,$pair.Value))}
 [string]$sb.InvokeWithContext($null,$vars)[0]
}
function New-PesterConfiguration {
 [pscustomobject]@{Run=[pscustomobject]@{Path=$null;PassThru=$false;RepoRoot=$null;SkipRun=$false};Output=[pscustomobject]@{Verbosity=$null};TestRegistry=[pscustomobject]@{Enabled=$true}}
}
function Invoke-Pester($Configuration){
 $path=[WildcardPattern]::Unescape($Configuration.Run.Path);$discovery=[bool]$Configuration.Run.SkipRun
 $files=if($discovery){@(Get-ChildItem $path -File -Recurse -Filter '*.Tests.ps1')}else{@(Get-Item $path)}
 $tests=@(foreach($file in $files){
  $block=(Get-Command $file.FullName -CommandType ExternalScript).ScriptBlock
  $script:ScriptBlockSessionStateInternalProperty.SetValue($block,$script:ScriptBlockSessionStateInternalProperty.GetValue(${function:Invoke-Pester},$null))
  $describe=$block.Ast.EndBlock.Statements[0].PipelineElements[0]
  $parent=[Pester.Block]::new();$parent.Name='parent <group>';$parent.ExpandedPath='parent <group>';$parent.Data=@{group='G'};$parent.ScriptBlock=$block
  $commands=@($describe.CommandElements[-1].ScriptBlock.EndBlock.Statements|ForEach-Object{$_.PipelineElements[0]})
  # Worker expected names are explicit fixture data, never obtained from coordinator expansion.
  foreach($row in @(@{i=0;value='X';name='parent G.row G X'},@{i=0;value='Y';name='parent G.row G Y'},@{i=1;name='parent G.inherits G'},@{i=2;name='parent G.same'},@{i=3;name='parent G.same'})){
   $test=[Pester.Test]::new();$test.Name=$commands[$row.i].CommandElements[1].Value;$test.Data=if($row.ContainsKey('value')){@{value=$row.value}}else{@{}}
   $test.Block=$parent;$test.ScriptBlock=$commands[$row.i].CommandElements[-1].ScriptBlock.GetScriptBlock()
   $script:ScriptBlockSessionStateInternalProperty.SetValue($test.ScriptBlock,$script:ScriptBlockSessionStateInternalProperty.GetValue($block,$null))
   $test.ExpandedPath=if($discovery){'parent <group>.'+$test.Name}else{$row.name};$test.Result=if($discovery){'NotRun'}else{'Passed'};$test.Executed=-not$discovery
   if(-not$discovery){
    $context=@{};Add-DataToContext $context $test.Data;Add-DataToContext $context $parent.Data
    $vars=[Collections.Generic.List[Management.Automation.PSVariable]]::new()
    foreach($pair in $context.GetEnumerator()){$vars.Add([Management.Automation.PSVariable]::new($pair.Key,$pair.Value))}
    [void]$test.ScriptBlock.InvokeWithContext($null,$vars)
   }
   $test
   if($env:STANDARD_VALIDATION_FIXTURE_PESTER_SCENARIO-like'parameterized-duplicate-*'-and$row.i-eq0-and$row.value-eq'X'){$test}
  }
 })
 $out=$env:STANDARD_VALIDATION_FIXTURE_PESTER_OBSERVATION_ROOT
 [void][IO.Directory]::CreateDirectory($out)
 @{pid=$PID;discovery=$discovery;workerFile=$env:STANDARD_VALIDATION_PESTER_WORKER_FILE;paths=@($files|ForEach-Object{[IO.Path]::GetRelativePath($Configuration.Run.RepoRoot,$_.FullName).Replace('\','/')});rawNames=@($tests.ExpandedPath);count=$tests.Count;executedBodies=$(if($discovery){0}else{$tests.Count})}|ConvertTo-Json -Compress|Add-Content (Join-Path $out ("invoke-$PID.jsonl"))
 [pscustomobject]@{Result=if($discovery){'NotRun'}else{'Passed'};Tests=$tests;Containers=@($files|ForEach-Object{[pscustomobject]@{Name=$_.FullName}});TotalCount=$tests.Count;PassedCount=if($discovery){0}else{$tests.Count};FailedCount=0;SkippedCount=0;InconclusiveCount=0;NotRunCount=if($discovery){$tests.Count}else{0};FailedBlocksCount=0;FailedContainersCount=0}
}
Export-ModuleMember -Function New-PesterConfiguration,Invoke-Pester
'@
        }
        $modulePath = Join-Path $installRoot 'Pester.psm1'
        $manifestPath = Join-Path $installRoot 'Pester.psd1'
        if ($scenario -like 'real-*') {
            $realManifest = Get-Item -LiteralPath $env:SYP730_PESTER_620_MANIFEST
            $manifestData = Import-PowerShellDataFile -LiteralPath $realManifest.FullName
            if ($realManifest.Name -cne 'Pester.psd1' -or [string]$manifestData.ModuleVersion -cne '6.2.0') {
                throw '整合測試需要真實的 Pester 6.2.0 模組。'
            }
            Get-ChildItem -LiteralPath $realManifest.DirectoryName -Force | Copy-Item -Destination $installRoot -Recurse
        } else {
            [IO.File]::WriteAllText($modulePath,$module,[Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText(
                $manifestPath,
                "@{ RootModule='Pester.psm1'; ModuleVersion='$fixturePesterVersion'; FunctionsToExport=@('New-PesterConfiguration','Invoke-Pester') }",
                [Text.UTF8Encoding]::new($false)
            )
            foreach ($relative in @('bin/runner.ps1','lib/helper.ps1','en-US/about.txt','Dependencies/dependency.ps1')) {
                $path = Join-Path $installRoot $relative
                [void][IO.Directory]::CreateDirectory((Split-Path -Parent $path))
                [IO.File]::WriteAllText($path,"fixture $relative`n",[Text.UTF8Encoding]::new($false))
            }
        }
        $closure = Get-ChildItem -LiteralPath $installRoot -Force -Recurse -File | ForEach-Object {
            [ordered]@{ path=[IO.Path]::GetRelativePath($installRoot,$_.FullName).Replace('\','/')
             sha256=(Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant() }
        }
        $ordinalClosure=[Collections.Generic.SortedDictionary[string,object]]::new([StringComparer]::Ordinal)
        foreach($entry in $closure){$ordinalClosure.Add([string]$entry.path,$entry)}
        $closureText = (@($ordinalClosure.Values | ForEach-Object { "$($_.path)`t$($_.sha256)`n" }) -join '')
        $closureSha = [Convert]::ToHexString(
            [Security.Cryptography.SHA256]::HashData([Text.UTF8Encoding]::new($false).GetBytes($closureText))
        ).ToLowerInvariant()
        $manifestSha = (Get-FileHash $manifestPath -Algorithm SHA256).Hash.ToLowerInvariant()
        $receiptPath = Join-Path $sourceTools 'receipt-pester.json'
        $receiptClosure=if($scenario-eq'duplicatepath'){@($closure)+@($closure[0])}else{@($closure)}
        Write-FixtureJson $receiptPath ([ordered]@{
                toolName='pester'
                 resolvedVersion=$fixturePesterVersion
                identityKind='approved-payload-and-installed-closure'
                 frozenForRun=$true
                installRoot=$installRoot
                 modulePath=$manifestPath
                 executableSha256=$manifestSha
                dependencyClosure=$receiptClosure
                 dependencyClosureSha256=$closureSha
                 installedClosureSha256=$closureSha
            })
        $receiptSha = (Get-FileHash $receiptPath -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($scenario -eq 'tampered') {
            [IO.File]::AppendAllText($modulePath, "`n# tampered", [Text.UTF8Encoding]::new($false))
        }
        $oldScenario = $env:STANDARD_VALIDATION_FIXTURE_PESTER_SCENARIO
        $oldRunId = $env:STANDARD_VALIDATION_CORE_RUN_ID
        $oldCheckId = $env:STANDARD_VALIDATION_CORE_CHECK_ID
        $oldSkills = $env:STANDARD_VALIDATION_CORE_SKILLS
        $oldDeadline = $env:STANDARD_VALIDATION_CORE_PESTER_DEADLINE_UTC
        $hadObservationRoot=Test-Path Env:STANDARD_VALIDATION_FIXTURE_PESTER_OBSERVATION_ROOT
        $oldObservationRoot=[Environment]::GetEnvironmentVariable('STANDARD_VALIDATION_FIXTURE_PESTER_OBSERVATION_ROOT','Process')
        $fixtureCredentialNames = @('FIXTURE_PARALLEL_TOKEN','FIXTURE_PARALLEL_SECRET','FIXTURE_PARALLEL_PASSWORD','FIXTURE_PARALLEL_PRIVATE_KEY')
        $oldFixtureCredentials = @{}
        try {
            foreach ($name in $fixtureCredentialNames) {
                $oldFixtureCredentials[$name] = [Environment]::GetEnvironmentVariable($name)
                [Environment]::SetEnvironmentVariable($name,'fixture-value')
            }
            if($parameterized){[Environment]::SetEnvironmentVariable('STANDARD_VALIDATION_FIXTURE_PESTER_OBSERVATION_ROOT',$parameterizedObservationRoot,'Process')}
            $env:STANDARD_VALIDATION_FIXTURE_PESTER_SCENARIO = $scenario
            $env:STANDARD_VALIDATION_CORE_RUN_ID = $coreRunId
            $env:STANDARD_VALIDATION_CORE_CHECK_ID = 'fixture-pester'
            $env:STANDARD_VALIDATION_CORE_SKILLS = 'fixture'
            if ($scenario -eq 'timeout') {
                $env:STANDARD_VALIDATION_CORE_PESTER_DEADLINE_UTC = [DateTimeOffset]::UtcNow.AddSeconds(4).ToString('o')
            }
            if ($scenario -eq 'inherited-pipe') {
                $inheritedPipeTimer = [Diagnostics.Stopwatch]::StartNew()
                $env:STANDARD_VALIDATION_CORE_PESTER_DEADLINE_UTC = [DateTimeOffset]::UtcNow.AddSeconds(6).ToString('o')
            }
            Push-Location $candidate
            try {
                $trustedCheck=Join-Path $runtime 'Invoke-ConsumerRepositoryCheck.ps1'
                $checkTokens=@('-Mode','pester','-PesterReceiptSha256',$receiptSha,'-PesterManifestSha256',$manifestSha,
                    '-PesterVersion',$fixturePesterVersion)
                if ($scenario -in @('success-runner','cleanup-budget')) {
                    $processTimeout = if ($scenario -eq 'cleanup-budget') { 10 } else { 60 }
                    $checkEnvironment = @{
                        STANDARD_VALIDATION_CORE_RUN_ID=$coreRunId
                        STANDARD_VALIDATION_CORE_CHECK_ID='fixture-pester'
                        STANDARD_VALIDATION_CORE_SKILLS='fixture'
                    }
                    if ($scenario -eq 'cleanup-budget') {
                        $checkEnvironment.STANDARD_VALIDATION_CORE_PESTER_DEADLINE_UTC = [DateTimeOffset]::UtcNow.AddSeconds(9).ToString('o')
                        $checkEnvironment.STANDARD_VALIDATION_FIXTURE_PESTER_SCENARIO = $scenario
                    }
                    $processResult=Invoke-StandardValidationProcess -Command $trustedCheck -Arguments $checkTokens `
                        -WorkingDirectory $candidate -TimeoutSeconds $processTimeout -Environment $checkEnvironment
                    $output=@($processResult.stdout,$processResult.stderr)
                    $exitCode=[int]$processResult.exitCode
                }else{
                    $output=@(& (Get-Process -Id $PID).Path -NoProfile -NonInteractive -File $trustedCheck @checkTokens 2>&1)
                    $exitCode = $LASTEXITCODE
                }
                if ($scenario -eq 'inherited-pipe') { $inheritedPipeTimer.Stop() }
            }
            finally { Pop-Location }
        }
        finally {
            $env:STANDARD_VALIDATION_FIXTURE_PESTER_SCENARIO = $oldScenario
            $env:STANDARD_VALIDATION_CORE_RUN_ID = $oldRunId
            $env:STANDARD_VALIDATION_CORE_CHECK_ID = $oldCheckId
            $env:STANDARD_VALIDATION_CORE_SKILLS = $oldSkills
            $env:STANDARD_VALIDATION_CORE_PESTER_DEADLINE_UTC = $oldDeadline
            if($hadObservationRoot){[Environment]::SetEnvironmentVariable('STANDARD_VALIDATION_FIXTURE_PESTER_OBSERVATION_ROOT',$oldObservationRoot,'Process')}
            else{Remove-Item -LiteralPath Env:STANDARD_VALIDATION_FIXTURE_PESTER_OBSERVATION_ROOT -ErrorAction SilentlyContinue}
            foreach ($name in $fixtureCredentialNames) { [Environment]::SetEnvironmentVariable($name,$oldFixtureCredentials[$name]) }
        }
        if($parameterized){
            $out=$parameterizedObservationRoot;[void][IO.Directory]::CreateDirectory($out)
            [IO.File]::WriteAllText((Join-Path $out 'coordinator.output.raw'),($output-join[Environment]::NewLine),[Text.UTF8Encoding]::new($false))
            [ordered]@{exit=$exitCode;version=$fixturePesterVersion;realPackageExecuted=$false;checkSha256=(Get-FileHash (Join-Path $runtime 'Invoke-ConsumerRepositoryCheck.ps1') -Algorithm SHA256).Hash;productionCheckSha256=(Get-FileHash (Join-Path $script:RepositoryRoot 'scripts/consumer/Invoke-ConsumerRepositoryCheck.ps1') -Algorithm SHA256).Hash;sourceSha256=(Get-FileHash (Join-Path $candidate 'tests/Fixture.Tests.ps1') -Algorithm SHA256).Hash;expected=$parameterizedExpected}|ConvertTo-Json -Depth 12|Set-Content (Join-Path $out 'result.json')
            $casePath=Join-Path $workRoot "$coreRunId/repository-pester-case-inventory-v1.json"
            if(Test-Path $casePath){Copy-Item $casePath (Join-Path $out 'ledger.json')}
            if($scenario-like'parameterized-duplicate-*'){
                $exitCode|Should Not Be 0
                ($output-join"`n")|Should Match 'Duplicate case identity in full discovery'
            }else{
                if($exitCode-ne0){throw ($output-join"`n")}
                $ledger=Get-Content -Raw $casePath|ConvertFrom-Json
                $ledger.complete|Should Be $true;$ledger.caseDiscoveryCount|Should Be 5;$ledger.caseExecutionCount|Should Be 5
                ($ledger.executionCases|ConvertTo-Json -Depth 12 -Compress)|Should BeExactly ($parameterizedExpected|ConvertTo-Json -Depth 12 -Compress)
                $ledger.reportedCounts.Passed|Should Be 5
                foreach($field in @('Failed','Skipped','Inconclusive','NotRun')){$ledger.reportedCounts.$field|Should Be 0}
                foreach($field in @('testFileInventory','containerFileInventory','discoveredCaseFileInventory')){($ledger.$field-join'|')|Should BeExactly 'Fixture.Tests.ps1'}
            }
        }
        elseif ($scenario -eq 'parallel') {
            if ($exitCode -ne 0) { throw ($output -join "`n") }
            $ledger = Get-Content -Raw (Join-Path $workRoot "$coreRunId/repository-pester-case-inventory-v1.json") | ConvertFrom-Json
            $files = @('.hidden/Example.Tests.ps1','B.Tests.ps1','D.Tests.ps1','Fixture.Tests.ps1','Foo.tests.ps1','e.Tests.ps1')
            $ledger.complete | Should -Be $true
            ($ledger.testFileInventory -join '|') | Should -BeExactly ($files -join '|')
            ($ledger.containerFileInventory -join '|') | Should -BeExactly ($files -join '|')
            ($ledger.discoveredCaseFileInventory -join '|') | Should -BeExactly ($files -join '|')
            $expectedIdentities = foreach ($file in $files) {
                $testPath = Join-Path $candidate "tests/$file"
                $extent = (Get-Command $testPath -CommandType ExternalScript).ScriptBlock.Ast.Extent
                $tuple = ConvertTo-Json -InputObject @($file.ToUpperInvariant(),$extent.StartOffset,'fixture/passes') -Compress
                [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($tuple))
            }
            $ledger.caseDiscoveryCount | Should -Be 6
            $ledger.caseExecutionCount | Should -Be 6
            $ledger.reportedCounts.Passed | Should -Be 6
            ($ledger.discoveryCases.identity -join '|') | Should -BeExactly ($expectedIdentities -join '|')
            ($ledger.executionCases.identity -join '|') | Should -BeExactly ($expectedIdentities -join '|')
            $workerLines = @($output | Where-Object { [string]$_ -match '^.+\.Tests\.ps1\|\d+\|\d+\|\d+$' })
            $workerLines.Count | Should -Be 6
            @($workerLines | ForEach-Object { ($_ -split '\|')[1] } | Sort-Object -Unique).Count | Should -Be 6
            $events = foreach ($line in $workerLines) {
                $parts = $line -split '\|'
                [pscustomobject]@{ Time=[long]$parts[2]; Delta=1; File=$parts[0] }
                [pscustomobject]@{ Time=[long]$parts[3]; Delta=-1; File=$parts[0] }
            }
            $running = 0
            $peak = 0
            foreach ($workerEvent in ($events | Sort-Object Time,Delta)) {
                $running += $workerEvent.Delta
                $peak = [Math]::Max($peak,$running)
            }
            $peak | Should -Be ([Math]::Min(3,$files.Count))
            $initialFiles = @($events | Where-Object Delta -eq 1 | Sort-Object Time | Select-Object -First 3 -ExpandProperty File)
            $initialFiles | Should -Contain 'B.Tests.ps1'
            $initialFiles | Should -Contain 'Fixture.Tests.ps1'
            $initialFiles | Should -Contain 'D.Tests.ps1'
            foreach ($file in $files) { ($output -join "`n") | Should -Match ([regex]::Escape("fixture-stderr $file")) }
            ($output -join "`n") | Should -Match '"passed":6'
        }
        elseif ($scenario -eq 'real-data-driven') {
            if ($exitCode -ne 0) { throw ($output -join "`n") }
            $ledger = Get-Content -Raw (Join-Path $workRoot "$coreRunId/repository-pester-case-inventory-v1.json") | ConvertFrom-Json
            $ledger.complete | Should -Be $true
            $ledger.caseExecutionCount | Should -Be 3
            $ledger.executionCases.expandedPath | Should -Contain 'parent G.case G X'
            $ledger.executionCases.expandedPath | Should -Contain 'parent G.case G Y'
            $ledger.executionCases.expandedPath | Should -Contain 'parent G.inherits G G'
        }
        elseif ($scenario -eq 'exclusive') {
            if ($exitCode -ne 0) { throw ($output -join "`n") }
            $workerLines = @($output | Where-Object { [string]$_ -match '^.+\.Tests\.ps1\|\d+\|\d+\|\d+$' })
            $workerLines.Count | Should -Be 3
            $intervals = @{}
            foreach ($line in $workerLines) {
                $parts = $line -split '\|'
                $intervals[$parts[0]] = @{ start = [long]$parts[2]; end = [long]$parts[3] }
            }
            ($intervals['A.Tests.ps1'].end -le $intervals['B.Tests.ps1'].start) | Should -Be $true
            ($intervals['B.Tests.ps1'].end -le $intervals['Fixture.Tests.ps1'].start) | Should -Be $true
        }
        elseif ($scenario -like 'success-*') {
            if($exitCode-ne0){throw "Scenario $scenario expected exit code 0, got $exitCode. output=$($output-join[Environment]::NewLine)"}
            $exitCode | Should -Be 0
            ($output -join "`n") | Should -Match '"passed":1'
            (Get-Content -Raw (Join-Path $workRoot "$coreRunId/repository-pester-case-inventory-v1.json") | `
                    ConvertFrom-Json).complete | Should -Be $true

            $trustedPath=Join-Path $script:RepositoryRoot 'scripts/consumer/Invoke-ConsumerRepositoryCheck.ps1'
            $trustedText=Get-Content -Raw -LiteralPath $trustedPath
            $tokens=$null;$errors=$null
            $trustedAst=[Management.Automation.Language.Parser]::ParseInput($trustedText,[ref]$tokens,[ref]$errors)
            @($errors).Count|Should -Be 0
            $closureFunction=@($trustedAst.FindAll({param($node)$node-is[Management.Automation.Language.FunctionDefinitionAst]-and
                        $node.Name-ceq'Assert-PesterClosure'},$true))[0]
            $orderedAssignment=@($closureFunction.Body.FindAll({param($node)
                        $node-is[Management.Automation.Language.AssignmentStatementAst]-and
                        $node.Left.Extent.Text-ceq'$ordered'},$true))
            @($orderedAssignment).Count|Should -Be 1
            $replacement='$ordered=@($entries|Sort-Object -Property path)'
            $mutantText=$trustedText.Remove($orderedAssignment[0].Extent.StartOffset,
                $orderedAssignment[0].Extent.EndOffset-$orderedAssignment[0].Extent.StartOffset).Insert(
                $orderedAssignment[0].Extent.StartOffset,$replacement)
            [IO.File]::WriteAllText((Join-Path $runtime 'Invoke-ConsumerRepositoryCheck.ps1'),$mutantText,
                [Text.UTF8Encoding]::new($false))
            Remove-Item -LiteralPath (Join-Path $workRoot "$coreRunId/repository-pester-case-inventory-v1.json")
            try {
                $env:STANDARD_VALIDATION_FIXTURE_PESTER_SCENARIO = $scenario
                $env:STANDARD_VALIDATION_CORE_RUN_ID = $coreRunId
                $env:STANDARD_VALIDATION_CORE_CHECK_ID = 'fixture-pester'
                $env:STANDARD_VALIDATION_CORE_SKILLS = 'fixture'
                Push-Location $candidate
                try {
                    $mutantOutput=@(& (Get-Process -Id $PID).Path -NoProfile -NonInteractive -File `
                            (Join-Path $runtime 'Invoke-ConsumerRepositoryCheck.ps1') -Mode pester `
                            -PesterReceiptSha256 $receiptSha -PesterManifestSha256 $manifestSha `
                            -PesterVersion $fixturePesterVersion 2>&1)
                    $mutantExitCode=$LASTEXITCODE
                }finally{Pop-Location}
            }finally{
                $env:STANDARD_VALIDATION_FIXTURE_PESTER_SCENARIO = $oldScenario
                $env:STANDARD_VALIDATION_CORE_RUN_ID = $oldRunId
                $env:STANDARD_VALIDATION_CORE_CHECK_ID = $oldCheckId
                $env:STANDARD_VALIDATION_CORE_SKILLS = $oldSkills
            }
            $mutantExitCode|Should -Be 1
            ($mutantOutput-join"`n")|Should -Match 'Verified Pester closure identity changed'
        }
        else {
            if ($scenario -eq 'cleanup-budget' -and $exitCode -ne 1) {
                throw "清理預算測試未正常結束。status=$($processResult.status) exitCode=$exitCode output=$($output -join ' ')"
            }
            $exitCode | Should -Be 1
            $outputText = $output -join "`n"
            $outputText | Should -Not -Match 'Cannot overwrite variable'
            $outputText | Should -Not -Match '無法覆寫變數'
            if ($scenario -in @('notrun','empty')) {
                $outputText | Should -Not -Match 'cannot be found on this object|找不到.*屬性'
                $ledgerPath = Join-Path $workRoot "$coreRunId/repository-pester-case-inventory-v1.json"
                Test-Path -LiteralPath $ledgerPath -PathType Leaf | Should -Be $true
                $ledger = Get-Content -Raw -LiteralPath $ledgerPath | ConvertFrom-Json
                $ledger.complete | Should -Be $false
                $ledger.caseExecutionCount | Should -Be 0
                $ledger.caseDiscoveryCount | Should -Be ([int]($scenario -eq 'notrun'))
            }
            if ($scenario -in @('skipped','notrun','empty','failed')) {
                $outputText | Should -Match ([regex]::Escape('Pester did not report a complete unskipped pass.'))
            }
            if ($scenario -in @('partial','wrong-container')) {
                $outputText | Should -Match ([regex]::Escape('Pester case, container, or test-file identity is incomplete.'))
            }
            if ($scenario -eq 'failed') {
                $outputText | Should -Match ([regex]::Escape('fixture/failed-case'))
            }
            if ($scenario -notin @('tampered','duplicatepath')) {
                $ledger = Get-Content -Raw (Join-Path $workRoot "$coreRunId/repository-pester-case-inventory-v1.json") | ConvertFrom-Json
                $ledger.terminalStatus | Should -BeExactly 'failed'
                $ledger.complete | Should -Be $false
            }
            if ($scenario -eq 'missing-result') { $outputText | Should -Match 'Pester worker result.*missing or invalid' }
            if ($scenario -eq 'malformed-result') { $outputText | Should -Match 'Worker result count is invalid: TotalCount' }
            if ($scenario -eq 'nonzero') { $outputText | Should -Match 'Pester worker.*exit code 17' }
            if ($scenario -eq 'timeout') { $outputText | Should -Match 'Pester workers exceeded the repository-pester deadline' }
            if ($scenario -eq 'cleanup-budget') {
                @(Get-ChildItem -LiteralPath (Join-Path $workRoot 'worker-markers')).Count | Should -Be 3
                $processResult.status | Should -BeExactly 'failed'
                $ledger.errors | Should -Contain 'Pester workers exceeded the repository-pester deadline.'
                @($ledger.errors | Where-Object { $_ -match '^Pester worker output pipes did not close' }).Count | Should -Be 3
            }
            if ($scenario -eq 'baseline-drift') {
                $ledger.caseExecutionCount | Should -Be 1
                ($ledger.errors -join "`n") | Should -Match 'missing=2.*fixture/baseline-only.*extra=1.*fixture/passes'
                ($ledger.errors -join "`n") | Should -Not -Match ('x' * 200)
            }
            if ($scenario -eq 'baseline-error') { ($ledger.errors -join "`n") | Should -Match 'baseline.*fixture discovery failed' }
            if ($scenario -eq 'baseline-file-drift') { ($ledger.errors -join "`n") | Should -Match 'baseline.*file inventory' }
            if ($scenario -eq 'real-hidden') {
                ($ledger.errors -join "`n") | Should -Match "Pester worker 'Fixture.Tests.ps1' failed with exit code [1-9]"
                $ledger.testFileInventory | Should -Contain 'Fixture.Tests.ps1'
                $outputText | Should -Not -Match 'Pester worker test path is invalid'
            }
            if ($scenario -eq 'real-cross-file-discovery') {
                $ledger.caseExecutionCount | Should -Be 2
                ($ledger.errors -join "`n") | Should -Match 'missing=1.*dependent.is visible only in full discovery.*extra=0'
            }
            if ($scenario -eq 'inherited-pipe') {
                $outputText | Should -Match 'descendant-holds-pipe'
                $outputText | Should -Match 'fixture-cleanup-attempt parent-exited=True'
                $ledger.errors | Should -Contain 'Pester workers exceeded the repository-pester deadline.'
                $inheritedPipeTimer.Elapsed.TotalSeconds | Should -BeLessThan 18
                $ledger.caseExecutionCount | Should -Be 0
            }
            if ($scenario -in @('deadline-at-completion','deadline-after-loop')) {
                $ledger.errors | Should -Contain 'Pester workers exceeded the repository-pester deadline.'
                $ledger.caseExecutionCount | Should -Be ([int]($scenario -eq 'deadline-after-loop'))
            }
            if ($scenario -eq 'output-quota') { $outputText | Should -Match 'Pester worker output quota exceeded' }
            if ($scenario -eq 'hard-linked-result') { $outputText | Should -Match 'Worker result must be a regular file' }
            $expectedIdentityError = switch ($scenario) {
                'duplicate-discovery' { 'Pester discovery case identity contains duplicates.' }
                'duplicate-execution' { 'Pester execution case identity contains duplicates.' }
                'different-identities' { 'Pester discovery and execution case identities differ.' }
                'missing-discovered-file' { 'Pester discovered case file inventory is incomplete.' }
            }
            if ($expectedIdentityError) {
                if ($scenario -eq 'duplicate-discovery') {
                    $ledger.errors.Count | Should -Be 2
                    $ledger.errors[0] | Should -BeExactly $expectedIdentityError
                    $ledger.errors[1] | Should -Match 'missing=1.*fixture/second.*extra=0.*duplicate entries=1'
                } else {
                    ($ledger.errors -join '|') | Should -BeExactly $expectedIdentityError
                }
            }
            if ($scenario -eq 'snapshot-changed') { $outputText | Should -Match 'candidate snapshot' }
            if ($scenario -eq 'closure-changed') { $outputText | Should -Match 'Verified Pester closure bytes changed' }
        }

        if($parameterized-and-not$ObservationRoot){Export-F3Observation $observationGroupRoot}
        }
}

Describe 'Authority-owned consumer source gate' {
    BeforeAll { . $script:ConsumerSourceFixtureSetup }

    Context 'Bound legacy and Lock protected snapshots' {
        BeforeAll {
            function New-CompatibilitySnapshotFixture([string]$Name,[string]$Generation='legacy',
                [string]$RepositoryId='skill-darktide-translate',[switch]$InvalidBaseConfig,[switch]$ProtectedBaseVariant,[switch]$PartialBaseLock,
                [string]$BaseControllerDrift='',[switch]$BaseMaintenanceWorkflow) {
                $parent=Join-Path $TestDrive $Name
                $candidate=Join-Path $parent 'candidate'
                $base=Join-Path $parent 'base'
                $entry=Get-GateManifestEntry $script:RepositoryRoot $RepositoryId
                $config=New-MinimalConsumerFixture $candidate $entry 'fixture-compatibility'
                [void][IO.Directory]::CreateDirectory((Join-Path $candidate '.github/workflows'))
                if($Generation-ceq'legacy'){
                    # Published immutable bytes are test data, never an attestation or an executed bootstrap.
                    $bootstrap=Invoke-SourceFixtureGitBytes $script:RepositoryRoot @('cat-file','blob','e80870b957630da49be493b5f3f3fe71e76cb40a')
                    [IO.File]::WriteAllBytes((Join-Path $candidate 'scripts/Invoke-PinnedAuthority.ps1'),$bootstrap)
                    $workflow=Invoke-SourceFixtureGitBytes $script:RepositoryRoot @('cat-file','blob','bc1afe594b56f3b5596f506ac8837210f6e7d4c8')
                    [IO.File]::WriteAllBytes((Join-Path $candidate '.github/workflows/consumer-gate.yml'),$workflow)
                    Write-FixtureJson (Join-Path $candidate 'config/authority-pin.json') ([ordered]@{schemaVersion=1;repository='https://github.com/SyuanTsai/SyuanTsai-AI-Instructions.git';commit=('a'*40)})
                }elseif($Generation-ceq'lock'){
                    Copy-Item (Join-Path $script:RepositoryRoot 'consumer/bootstrap/central_lock.py') (Join-Path $candidate 'scripts/central_lock.py')
                    Copy-Item (Join-Path $script:RepositoryRoot 'consumer/workflows/central-lock.yml') (Join-Path $candidate '.github/workflows/central-lock.yml')
                    # Synthetic binding bytes only: this fixture does not assert reader admission, C04 or App approval.
                    Write-FixtureJson (Join-Path $candidate 'config/central-lock-binding.json') ([ordered]@{fixture='non-production'})
                    if($ProtectedBaseVariant){[IO.File]::AppendAllText((Join-Path $candidate 'scripts/central_lock.py'),"`n# non-production protected-base fixture`n")}
                    if($PartialBaseLock){Remove-Item -LiteralPath (Join-Path $candidate 'scripts/central_lock.py')}
                }
                if($BaseMaintenanceWorkflow){
                    # Immutable object bytes; data only, no workflow or reader execution.
                    foreach($pair in @(@('scripts/central_lock.py','consumer/bootstrap/central_lock.py'),@('.github/workflows/central-lock.yml','consumer/workflows/central-lock.yml'))){
                        [IO.File]::WriteAllBytes((Join-Path $candidate $pair[0]),(Invoke-SourceFixtureGitBytes $script:RepositoryRoot @('cat-file','blob',('48d4bb0cfee507d3fbe8213c950b1247a14838e1:'+$pair[1]))))
                    }
                    [IO.File]::WriteAllText((Join-Path $candidate '.github/workflows/maintenance.yml'),"name: synthetic-maintenance`non: workflow_dispatch`njobs:`n  local:`n    runs-on: ubuntu-latest`n    steps:`n      - run: echo synthetic`n",[Text.UTF8Encoding]::new($false))
                }

                if($InvalidBaseConfig){
                    $invalid=Copy-FixtureValue $config;$invalid.sourceRepository='https://example.test/other.git'
                    Write-FixtureJson (Join-Path $candidate 'config/consumer-gate.json') $invalid
                }
                if($BaseControllerDrift){
                    $controllerPath=if($BaseControllerDrift-ceq'bootstrap'){'scripts/Invoke-PinnedAuthority.ps1'}else{'.github/workflows/consumer-gate.yml'}
                    $controllerBytes=[IO.File]::ReadAllBytes((Join-Path $candidate $controllerPath))
                    [IO.File]::AppendAllText((Join-Path $candidate $controllerPath),"`n# changed base fixture`n")
                }
                $revision=Save-ExceptionFixtureCandidate $candidate 'establish non-production snapshot'
                Copy-Item -LiteralPath $candidate -Destination $base -Recurse
                $candidateRevision=$revision
                if($InvalidBaseConfig-or$PartialBaseLock-or$BaseControllerDrift){
                    if($InvalidBaseConfig){Write-FixtureJson (Join-Path $candidate 'config/consumer-gate.json') $config}
                    if($PartialBaseLock){Copy-Item (Join-Path $script:RepositoryRoot 'consumer/bootstrap/central_lock.py') (Join-Path $candidate 'scripts/central_lock.py')}
                    if($BaseControllerDrift){[IO.File]::WriteAllBytes((Join-Path $candidate $controllerPath),$controllerBytes)}
                    $candidateRevision=Save-ExceptionFixtureCandidate $candidate 'valid candidate from a changed base fixture'
                }
                [pscustomobject]@{Base=$base;Candidate=$candidate;BaseRevision=$revision;CandidateRevision=$candidateRevision;Entry=$entry;Repository=[string]$entry.repository}
            }
            function Invoke-CompatibilitySnapshotCheck($Fixture,[bool]$Legacy=$true,[string]$TriggerEvent='pull_request_target') {
                Assert-GateProtectedFilesWithExceptionShrinkOnly $script:RepositoryRoot $Fixture.Base $Fixture.Candidate $Fixture.Entry `
                    $Fixture.BaseRevision $Fixture.CandidateRevision $false $Legacy $Fixture.Repository $TriggerEvent
            }
            $script:F2Authority=$null;$script:F2HostShim=$null
            function Get-F2Authority {
                if($script:F2Authority){return $script:F2Authority}
                $authority=Join-Path $TestDrive 'f2-authority-synthetic'
                [void][IO.Directory]::CreateDirectory($authority)
                Copy-Item (Join-Path $script:RepositoryRoot 'scripts') $authority -Recurse
                Copy-Item (Join-Path $script:RepositoryRoot 'consumer') $authority -Recurse
                [void][IO.Directory]::CreateDirectory((Join-Path $authority 'docs'))
                Copy-Item (Join-Path $script:RepositoryRoot 'docs/standards') (Join-Path $authority 'docs') -Recurse
                [void](Invoke-SourceFixtureGit $authority @('init','-q','-b','main','--template='))
                [void](Invoke-SourceFixtureGit $authority @('config','user.name','Synthetic fixture'))
                [void](Invoke-SourceFixtureGit $authority @('config','user.email','fixture@example.test'))
                [void](Invoke-SourceFixtureGit $authority @('add','.'))
                [void](Invoke-SourceFixtureGit $authority @('commit','-q','-m','synthetic authority source snapshot'))
                $script:F2Authority=$authority
                return $authority
            }
            function Get-F2HostShim {
                if($script:F2HostShim){return $script:F2HostShim}
                $bin=Join-Path $TestDrive 'f2-owned-host';[void][IO.Directory]::CreateDirectory($bin)
                $hostPath=(Get-Process -Id $PID).Path
                if($IsWindows){
                    $code=@'
using System; using System.Diagnostics; using System.Text;
class F2OwnedHost {
 static string Quote(string s) { var b=new StringBuilder("\"");int n=0;foreach(char c in s){if(c=='\\'){n++;continue;}if(c=='"'){b.Append('\\',n*2+1);b.Append(c);n=0;continue;}b.Append('\\',n);n=0;b.Append(c);}b.Append('\\',n*2);b.Append('"');return b.ToString(); }
 static int Main(string[] args) {
  if(System.IO.Path.GetFileNameWithoutExtension(Process.GetCurrentProcess().MainModule.FileName).Equals("go",StringComparison.OrdinalIgnoreCase)){Console.WriteLine("go version go1.26.0 windows/amd64");return 0;}
  var s=new ProcessStartInfo(@"__HOST__");s.UseShellExecute=false;s.CreateNoWindow=true;s.RedirectStandardOutput=true;s.RedirectStandardError=true;var b=new StringBuilder();foreach(string a in args){if(b.Length>0)b.Append(' ');b.Append(Quote(a));}s.Arguments=b.ToString();using(var p=Process.Start(s)){var o=p.StandardOutput.ReadToEndAsync();var e=p.StandardError.ReadToEndAsync();p.WaitForExit();Console.Out.Write(o.Result);Console.Error.Write(e.Result);return p.ExitCode;}
 }
}
'@
                    $code=$code.Replace('__HOST__',$hostPath.Replace('"','""'))
                    $cs=Join-Path $bin 'host.cs';[IO.File]::WriteAllText($cs,$code,[Text.UTF8Encoding]::new($false))
                    $shim=Join-Path $bin 'pwsh.exe'
                    & (Join-Path $env:WINDIR 'Microsoft.NET/Framework64/v4.0.30319/csc.exe') /nologo /target:exe ('/out:'+$shim) $cs
                    if($LASTEXITCODE-ne0){throw 'Owned host shim compilation failed.'}
                    Copy-Item $shim (Join-Path $bin 'go.exe')
                }else{
                    $shim=Join-Path $bin 'pwsh';[IO.File]::WriteAllText($shim,"#!/bin/sh`nexec '"+$hostPath.Replace("'","'\''")+"' `"`$@`"`n",[Text.UTF8Encoding]::new($false))
                    [IO.File]::WriteAllText((Join-Path $bin 'go'),"#!/bin/sh`necho 'go version go1.26.0 linux/amd64'`n",[Text.UTF8Encoding]::new($false))
                    foreach($p in @($shim,(Join-Path $bin 'go'))){[IO.File]::SetUnixFileMode($p,[IO.UnixFileMode]'UserRead,UserWrite,UserExecute')}
                }
                $script:F2HostShim=$shim;return $shim
            }
            function New-F2EntryProbe([string]$Entry,[string]$Condition,[string]$NameSuffix=""){
                $authority=Get-F2Authority;$shim=Get-F2HostShim
                $kind=if($Entry-eq'legacy'){'legacy'}else{'lock'}
                $f=New-CompatibilitySnapshotFixture ('f2-'+$Entry+'-'+$Condition+$NameSuffix) $kind -ProtectedBaseVariant:($Condition-eq'valid-base') -BaseMaintenanceWorkflow:($Condition-eq'cleanup')
                [void][IO.Directory]::CreateDirectory((Join-Path $f.Candidate 'tests'))
                [IO.File]::WriteAllText((Join-Path $f.Candidate 'tests/Fixture.Tests.ps1'),'# synthetic lazy inventory data only',[Text.UTF8Encoding]::new($false))
                Save-CompatibilitySnapshot $f
                $prior=$f.CandidateRevision;$expected=''
                switch($Condition){
                    'cleanup' {Remove-Item (Join-Path $f.Candidate '.github/workflows/maintenance.yml')}
                    'bootstrap' {[IO.File]::AppendAllText((Join-Path $f.Candidate 'scripts/Invoke-PinnedAuthority.ps1'),"`n# normal controller change`n");$expected='not the reviewed configuration'}
                    'workflow' { $p=if($Entry-eq'legacy'){'.github/workflows/consumer-gate.yml'}else{'.github/workflows/central-lock.yml'};[IO.File]::AppendAllText((Join-Path $f.Candidate $p),"`n# normal workflow change`n");$expected=if($Entry-eq'legacy'){'not the reviewed configuration'}else{'Protected Lock file differs'}}
                    'mixed' {[IO.File]::WriteAllText((Join-Path $f.Candidate 'scripts/central_lock.py'),'# synthetic partial adoption');$expected='entrypoint generation'}
                    'config' {$c=Get-Content -Raw (Join-Path $f.Candidate 'config/consumer-gate.json')|ConvertFrom-Json;$c.repositoryChecks=@();Write-FixtureJson (Join-Path $f.Candidate 'config/consumer-gate.json') $c;$expected='(?i)(consumer.*config|schema|Required repository check)'}
                    'dispatch' {$c=Get-Content -Raw (Join-Path $f.Candidate 'config/consumer-gate.json')|ConvertFrom-Json;$c.repositoryChecks+=@([pscustomobject]@{id='fixture-extra';kind='general';path='scripts/extra-check.ps1'});[IO.File]::WriteAllText((Join-Path $f.Candidate 'scripts/extra-check.ps1'),'exit 0',[Text.UTF8Encoding]::new($false));Write-FixtureJson (Join-Path $f.Candidate 'config/consumer-gate.json') $c;$expected='Repository check dispatch differs from the protected base'}
                    'reader' {Remove-Item (Join-Path $f.Candidate 'scripts/central_lock.py');$expected='entrypoint generation'}
                    'binding' {[IO.File]::AppendAllText((Join-Path $f.Candidate 'config/central-lock-binding.json'),' ');$expected='changed the protected central Lock binding'}
                    'extra-workflow' {[IO.File]::WriteAllText((Join-Path $f.Candidate '.github/workflows/ordinary-extra.yml'),'name: synthetic-extra',[Text.UTF8Encoding]::new($false));$expected='Unexpected protected workflow'}
                    'candidate-binding' {$c=Get-Content -Raw (Join-Path $f.Candidate 'config/consumer-gate.json')|ConvertFrom-Json;$c.activeSkills+=@('another-owned-skill');[void][IO.Directory]::CreateDirectory((Join-Path $f.Candidate 'skills/another-owned-skill'));[IO.File]::WriteAllText((Join-Path $f.Candidate 'skills/another-owned-skill/SKILL.md'),'synthetic',[Text.UTF8Encoding]::new($false));Write-FixtureJson (Join-Path $f.Candidate 'config/consumer-gate.json') $c;$expected='Protected checkout differs from tree: config/consumer-gate.json'}
                }
                if($Condition-notin@('valid','valid-template','valid-base','receipt','closure','other-run')){Save-CompatibilitySnapshot $f}
                $boundCandidate=if($Condition-eq'candidate-binding'){$prior}else{$f.CandidateRevision}
                $parent=Split-Path -Parent $f.Candidate;$work=Join-Path $parent 'work';[void][IO.Directory]::CreateDirectory($work)
                $resolver=Join-Path $parent 'resolver.ps1';[IO.File]::WriteAllText($resolver,(@(
'param($PolicyPath,$ToolName,[switch]$Install,$InstallRoot,$ExpectedGoRuntimeVersion,$RunId,$OutputPath,$AcquisitionTimeoutSeconds)'
'$ErrorActionPreference=''Stop'''
'$authority=[IO.Path]::GetFullPath((Join-Path (Split-Path -Parent $PolicyPath) ''../..''))'
'$policy=Get-Content -Raw $PolicyPath|ConvertFrom-Json'
'if($ToolName-eq''pester''){'
'    # A self-authored lazy module is test data, never the approved downloaded package.'
'    $version=[string]$policy.tools.pester.approvedPayload.version'
'    if($version-cne''6.3.0''){throw ''This current-policy fixture requires exact 6.3.0.''}'
'    $payload=Join-Path $PSScriptRoot (''payload/Pester/''+$version)'
'    [void][IO.Directory]::CreateDirectory($payload)'
'    [IO.File]::WriteAllText((Join-Path $payload ''Pester.psd1''),"@{ModuleVersion=''$version'';RootModule=''Pester.psm1'';FunctionsToExport=@(''New-PesterConfiguration'',''Invoke-Pester'')}",[Text.UTF8Encoding]::new($false))'
'    $module=@'''
'function New-PesterConfiguration {'
' [pscustomobject]@{Run=[pscustomobject]@{Path=$null;PassThru=$false;RepoRoot=$null;SkipRun=$false};Output=[pscustomobject]@{Verbosity=$null};TestRegistry=[pscustomobject]@{Enabled=$true}}'
'}'
'function Invoke-Pester($Configuration){'
' $path=[WildcardPattern]::Unescape([string]$Configuration.Run.Path)'
' $files=if(Test-Path $path -PathType Container){@(Get-ChildItem $path -File -Recurse -Filter ''*.Tests.ps1'')}else{@(Get-Item $path)}'
' $discovery=[bool]$Configuration.Run.SkipRun'
' $tests=@(foreach($file in $files){[pscustomobject]@{ScriptBlock=(Get-Command $file.FullName -CommandType ExternalScript).ScriptBlock;ExpandedPath=''fixture.case'';Result=$(if($discovery){''NotRun''}else{''Passed''});Executed=(-not$discovery)}})'
' [pscustomobject]@{Result=$(if($discovery){''NotRun''}else{''Passed''});Tests=$tests;Containers=@($files|ForEach-Object{[pscustomobject]@{Name=$_.FullName}});TotalCount=$tests.Count;PassedCount=$(if($discovery){0}else{$tests.Count});FailedCount=0;SkippedCount=0;InconclusiveCount=0;NotRunCount=$(if($discovery){$tests.Count}else{0});FailedBlocksCount=0;FailedContainersCount=0}'
'}'
'''@'
'    [IO.File]::WriteAllText((Join-Path $payload ''Pester.psm1''),$module,[Text.UTF8Encoding]::new($false))'
'    [IO.File]::WriteAllText((Join-Path $payload ''PSGetModuleInfo.xml''),''<synthetic-fixture />'',[Text.UTF8Encoding]::new($false))'
'    $f2Inputs=@{ToolName=$ToolName;InstallRoot=$InstallRoot;RunId=$RunId;OutputPath=$OutputPath;PolicyPath=$PolicyPath}'
'    . (Join-Path $authority ''scripts/Resolve-StandardValidationTool.ps1'') -PolicyPath $PolicyPath -ValidatePolicyOnly|Out-Null'
'    foreach($pair in $f2Inputs.GetEnumerator()){Set-Variable -Name $pair.Key -Value $pair.Value}'
'    $version=''6.3.0'''
'    $fixtureApproval=@{version=$version;sha256=Get-ApprovedPesterPayloadSha256 (Get-DirectoryClosureIdentity (Join-Path $PSScriptRoot ''payload'')) $version}'
'    function Get-PSRepository {[CmdletBinding()]param($Name)[pscustomobject]@{SourceLocation=''https://www.powershellgallery.com/api/v2''}}'
'    function Find-Module {[CmdletBinding()]param($Name,$Repository)[pscustomobject]@{Version=$version}}'
'    function Save-Module {[CmdletBinding()]param($Name,$Repository,$RequiredVersion,$Path,[switch]$Force)Copy-Item (Join-Path $PSScriptRoot ''payload/Pester'') $Path -Recurse}'
'    $receipt=Resolve-Pester $true ''https://www.powershellgallery.com/api/v2'' $fixtureApproval $InstallRoot'
'    $receipt[''toolName'']=''pester'';$receipt[''frozenForRun'']=$true;$receipt[''resolutionRunId'']=$RunId'
'    $receipt|ConvertTo-Json -Depth 14|Set-Content $OutputPath'
'    @{synthetic=$true;runId=$RunId;policyPath=$PolicyPath;policySha256=(Get-FileHash $PolicyPath -Algorithm SHA256).Hash.ToLowerInvariant();officialApproval=$policy.tools.pester.approvedPayload;fixtureApproval=$fixtureApproval;receiptSha256=(Get-FileHash $OutputPath -Algorithm SHA256).Hash.ToLowerInvariant();realPackageExecuted=$false}|ConvertTo-Json -Depth 7|Set-Content (Join-Path (Split-Path -Parent $OutputPath) ''fixture-resolver-observation.json'')'
'}else{'
'    [void][IO.Directory]::CreateDirectory($InstallRoot)'
'    $file=Join-Path $InstallRoot ($ToolName+''.fixture-data'')'
'    [IO.File]::WriteAllText($file,''synthetic, never executed'',[Text.UTF8Encoding]::new($false))'
'    $hash=(Get-FileHash $file -Algorithm SHA256).Hash.ToLowerInvariant()'
'    @{toolName=$ToolName;resolvedVersion=''1.0.0'';executablePath=$file;executableSha256=$hash;modulePath=$file;nodePath=$file;nodeSha256=$hash;entryPointPath=$file;entryPointSha256=$hash}|ConvertTo-Json|Set-Content $OutputPath'
'}'
)-join"`n"),[Text.UTF8Encoding]::new($false))
                $child=Join-Path $parent 'entry-child.ps1';[IO.File]::WriteAllText($child,(@(
'param($Entry,$Module,$Authority,$Base,$Candidate,$Work,$InputPath,$Resolver,$Shim,$EntryKind,$Repository)'
'$ErrorActionPreference=''Stop'''
'Import-Module $Module -Force'
'$global:F2Module=$Module;$global:F2Shim=$Shim'
'$env:CONSUMER_GATE_RESOLVER_SCRIPT_PATH=$Resolver'
'$env:CONSUMER_GATE_EVENT_REPOSITORY=$Repository'
'$env:PATH=(Split-Path -Parent $Shim)+[IO.Path]::PathSeparator+$env:PATH'
'$loaded=Get-Module ConsumerGate'
'& $loaded {'
' function script:Install-GatePowerShell($AuthorityRoot,$WorkRoot,$Platform,$Token){'
'  $directory=Join-Path $WorkRoot ''runtime/fixture-host'';[void][IO.Directory]::CreateDirectory($directory)'
'  $path=Join-Path $directory $(if($IsWindows){''pwsh.exe''}else{''pwsh''})'
'  [IO.File]::Copy($global:F2Shim,$path,$false)'
'  if(-not$IsWindows){[IO.File]::SetUnixFileMode($path,[IO.UnixFileMode]''UserRead,UserWrite,UserExecute'')}'
'  [pscustomobject]@{executablePath=$path;executableSha256=(Get-FileHash $path -Algorithm SHA256).Hash.ToLowerInvariant();version=$PSVersionTable.PSVersion.ToString();archiveSha256=(''0''*64)}'
' }'
' function script:Invoke-GateValidation($AuthorityRoot,$CandidateRoot,$WorkRoot,$Binding,$Config,$PowerShell){'
'  $Binding|ConvertTo-Json -Depth 6|Set-Content (Join-Path $WorkRoot ''fixture-entry-binding.json'')'
'  throw ''SYNTHETIC_PREPARATION_OBSERVED'''
' }'
'}'
'function global:Import-Module {'
' [CmdletBinding()]param([Parameter(Position=0)]$Name,[switch]$Force,[switch]$PassThru,[string]$Scope,[switch]$Global,[switch]$DisableNameChecking)'
' if([IO.Path]::GetFileName([string]$Name)-ieq''ConsumerGate.psm1''){return}'
' $forward=@{}+$PSBoundParameters;[void]$forward.Remove(''Scope'');$forward[''Global'']=$true'
' Microsoft.PowerShell.Core\Import-Module @forward'
'}'
'function global:Invoke-GateValidation($AuthorityRoot,$CandidateRoot,$WorkRoot,$Binding,$Config,$PowerShell){'
' $Binding|ConvertTo-Json -Depth 6|Set-Content (Join-Path $WorkRoot ''fixture-entry-binding.json'')'
' throw ''SYNTHETIC_PREPARATION_OBSERVED'''
'}'
'try{'
' if($EntryKind-eq''legacy''){'
'  & $Entry -Interface consumer-gate-v1 -Phase prepare -AuthorityBindingPath $InputPath -BaseRoot $Base -CandidateRoot $Candidate -WorkRoot $Work -Platform $(if($IsWindows){''windows''}elseif($IsLinux){''linux''}else{''macos''})'
'  exit $LASTEXITCODE'
' }else{'
'  & $Entry -AttemptPath $InputPath -BaseRoot $Base -CandidateRoot $Candidate -WorkRoot $Work'
' }'
'}catch{'
' if($_.Exception.Message-ceq''SYNTHETIC_PREPARATION_OBSERVED''){[Console]::Out.WriteLine(''Synthetic stop after real preparation; no validation or success leg.'');exit 0}'
' [Console]::Error.WriteLine($_.Exception.Message);exit 1'
'}'
)-join"`n"),[Text.UTF8Encoding]::new($false))
                $revision=Get-SourceFixtureGitScalar $authority @('rev-parse','HEAD')
                $binding=[ordered]@{runId=[guid]::NewGuid().ToString('N');commit=$revision;aiiMainTip=$revision;baseRevision=$f.BaseRevision;candidateRevision=$boundCandidate;headRevision=$boundCandidate;triggerEvent='push';canonicalEvent='push'}
                $entryInput=if($Entry-eq'legacy'){$binding}else{[ordered]@{consumerRepositoryId=1;centralRepositoryId=100;consumerRepository='SyuanTsai/Skill-Darktide-Translate';centralOrigin='https://example.test/synthetic-authority.git';publisherAppId=300;event='push';canonicalEvent='push';attempt='1';centralCommit=$revision;selectedCentralCommit=$revision;lockSourceCommit=$revision;toolInterface='consumer-central-lock-v1';platform=$(if($IsWindows){'windows'}elseif($IsLinux){'ubuntu'}else{'macos'});baseCommit=$f.BaseRevision;candidateCommit=$boundCandidate;headCommit=$boundCandidate;toolTree=Get-SourceFixtureGitScalar $authority @('rev-parse','HEAD^{tree}');toolPaths=@('scripts','docs/standards','consumer/central-lock-check.py');toolSha256=(Get-FileHash (Join-Path $authority 'consumer/central-lock-check.py') -Algorithm SHA256).Hash.ToLowerInvariant();toolArchiveSha256=('a'*64);lockRevision=('b'*64);lockSchemaVersion=4;activationEpoch=1;admissionSha256=('c'*64);admissionReaderSha256=('d'*64);controls=@{synthetic='not-production-admission'}}}
                $inputPath=Join-Path $parent 'input.json';Write-FixtureJson $inputPath $entryInput
                $out=New-F3ObservationRoot ('entry-'+$Entry+'-'+$Condition+$NameSuffix)
                [ordered]@{at=[DateTimeOffset]::UtcNow.ToString('o');synthetic=$true;entry=$Entry;condition=$Condition;authorityRevision=$revision;baseRevision=$f.BaseRevision;actualCandidate=$f.CandidateRevision;boundCandidate=$boundCandidate;input=$entryInput;authorityEntrySha256=(Get-FileHash (Join-Path $authority ('scripts/consumer/'+$(if($Entry-eq'legacy'){'Invoke-ConsumerSourceGate.ps1'}else{'Invoke-CentralLockCheck.ps1'}))) -Algorithm SHA256).Hash;moduleSha256=(Get-FileHash (Join-Path $authority 'scripts/consumer/ConsumerGate.psm1') -Algorithm SHA256).Hash;realPackageExecuted=$false;scope='real entry/config/snapshot/preparation/setup/resolver with owned acquisition/runtime and lazy package; validation/leg stopped'}|ConvertTo-Json -Depth 9|Set-Content (Join-Path $out 'fixture-before-entry.json')
                [pscustomobject]@{entry=$Entry;condition=$Condition;fixture=$f;authority=$authority;work=$work;inputPath=$inputPath;child=$child;resolver=$resolver;shim=$shim;binding=$binding;out=$out;expectedError=$expected}
            }
            function Invoke-F2EntryProbe($Probe){
                function Invoke-F2Process($Executable,[string[]]$Arguments,$Directory,$Environment){
                    $start=[Diagnostics.ProcessStartInfo]::new();$start.FileName=$Executable;$start.WorkingDirectory=$Directory
                    $start.UseShellExecute=$false;$start.CreateNoWindow=$true;$start.RedirectStandardOutput=$true;$start.RedirectStandardError=$true
                    foreach($arg in $Arguments){[void]$start.ArgumentList.Add($arg)}
                    foreach($key in $Environment.Keys){$start.Environment[$key]=[string]$Environment[$key]}
                    $p=[Diagnostics.Process]::new();$p.StartInfo=$start
                    try{[void]$p.Start();$stdout=$p.StandardOutput.ReadToEndAsync();$stderr=$p.StandardError.ReadToEndAsync();$p.WaitForExit();[pscustomobject]@{exit=$p.ExitCode;stdout=$stdout.Result;stderr=$stderr.Result;command=@($Executable)+$Arguments}}
                    finally{$p.Dispose()}
                }
                $entryPath=Join-Path $Probe.authority ('scripts/consumer/'+$(if($Probe.entry-eq'legacy'){'Invoke-ConsumerSourceGate.ps1'}else{'Invoke-CentralLockCheck.ps1'}))
                $entryArguments=@('-NoProfile','-NonInteractive','-File',$Probe.child,'-Entry',$entryPath,'-Module',(Join-Path $Probe.authority 'scripts/consumer/ConsumerGate.psm1'),'-Authority',$Probe.authority,'-Base',$Probe.fixture.Base,'-Candidate',$Probe.fixture.Candidate,'-Work',$Probe.work,'-InputPath',$Probe.inputPath,'-Resolver',$Probe.resolver,'-Shim',$Probe.shim,'-EntryKind',$Probe.entry,'-Repository',$Probe.fixture.Repository)
                $entry=Invoke-F2Process (Get-Process -Id $PID).Path $entryArguments (Split-Path -Parent $Probe.work) @{}
                $entry|ConvertTo-Json -Depth 6|Set-Content (Join-Path $Probe.out 'entry-result.json')
                [IO.File]::WriteAllText((Join-Path $Probe.out 'entry.stdout.raw'),$entry.stdout,[Text.UTF8Encoding]::new($false));[IO.File]::WriteAllText((Join-Path $Probe.out 'entry.stderr.raw'),$entry.stderr,[Text.UTF8Encoding]::new($false))
                $prepared=Test-Path (Join-Path $Probe.work 'source-tools.json') -PathType Leaf
                if($prepared){
                    Copy-Item (Join-Path $Probe.work 'source-tools.json') (Join-Path $Probe.out 'prepared-source-tools.json')
                    Copy-Item (Join-Path $Probe.work 'runtime/consumer-runtime-receipt.json') (Join-Path $Probe.out 'prepared-runtime-receipt.json')
                    Copy-Item (Join-Path $Probe.work 'source-tools/fixture-resolver-observation.json') (Join-Path $Probe.out 'prepared-resolver-observation.json')
                }
                $check=[pscustomobject]@{exit=$null;stderr='not reached';stdout=''};$version=$null;$success=$false
                if($entry.exit-eq0-and$prepared){
                    $setup=Read-GateJson (Join-Path $Probe.work 'source-tools.json') 'synthetic setup';$version=$setup.pesterVersion
                    $binding=if($Probe.entry-eq'lock'){Read-GateJson (Join-Path $Probe.work 'fixture-entry-binding.json') 'synthetic entry binding'}else{[pscustomobject]$Probe.binding}
                    $runtime=Read-GateJson (Join-Path $Probe.work 'runtime/consumer-runtime-receipt.json') 'synthetic runtime'
                    $adapterPath=Join-Path $Probe.work 'probe-adapter.json'
                    $config=Get-Content -Raw (Join-Path $Probe.fixture.Candidate 'config/consumer-gate.json')|ConvertFrom-Json
                    New-GateAdapter $adapterPath $config $setup $runtime.executablePath
                    $adapter=Read-GateJson $adapterPath 'synthetic adapter'
                    Assert-GateAdapterExecutableBindings @($adapter.checks) $setup $runtime.executablePath
                    $runRoot=Join-Path $Probe.work $binding.runId;$candidate=Join-Path $runRoot 'candidate'
                    [IO.Compression.ZipFile]::ExtractToDirectory((Join-Path $Probe.work 'source-tools/candidate.zip'),$candidate)
                    $receiptPath=Join-Path $Probe.work 'source-tools/receipt-pester.json'
                    $receipt=Read-GateJson $receiptPath 'synthetic Pester receipt'
                    if($Probe.condition-eq'closure'){[IO.File]::AppendAllText((Join-Path $receipt.installRoot 'Pester/6.3.0/Pester.psm1'),' changed')}
                    if($Probe.condition-eq'receipt'){[IO.File]::AppendAllText($receiptPath,' ')}
                    if($Probe.condition-eq'other-run'){
                        $otherProbe=New-F2EntryProbe $Probe.entry 'valid' '-other-run'
                        $otherResult=Invoke-F2EntryProbe $otherProbe
                        if($otherResult.entryExit-ne0-or-not$otherResult.prepared){throw 'Other normal run did not prepare.'}
                        $otherReceipt=Join-Path $otherProbe.work 'source-tools/receipt-pester.json'
                        Copy-Item $otherReceipt $receiptPath -Force
                        [ordered]@{synthetic=$true;currentBinding=$binding;otherBinding=$otherProbe.binding;otherObservation=$otherProbe.out;transferredReceiptSha256=(Get-FileHash $otherReceipt -Algorithm SHA256).Hash}|ConvertTo-Json -Depth 8|Set-Content (Join-Path $Probe.out 'other-run-transfer.json')
                    }
                    $pesterCheck=@($adapter.checks|Where-Object id -eq 'repository-pester')[0]
                    $check=Invoke-F2Process $pesterCheck.executable @($pesterCheck.arguments) $candidate @{STANDARD_VALIDATION_CORE_RUN_ID=$binding.runId;STANDARD_VALIDATION_CORE_CHECK_ID='repository-pester';STANDARD_VALIDATION_CORE_SKILLS=($config.activeSkills-join';')}
                    $check|ConvertTo-Json -Depth 6|Set-Content (Join-Path $Probe.out 'check-result.json')
                    $ledgerPath=Join-Path $runRoot 'repository-pester-case-inventory-v1.json'
                    if(Test-Path $ledgerPath){$ledger=Read-GateJson $ledgerPath 'synthetic ledger';$success=$ledger.complete-eq$true-and$ledger.terminalStatus-eq'complete';Copy-Item $ledgerPath (Join-Path $Probe.out 'case-ledger.json')}
                    Copy-Item (Join-Path $Probe.work 'source-tools.json') (Join-Path $Probe.out 'source-tools.json')
                    Copy-Item $receiptPath (Join-Path $Probe.out 'receipt-pester.json')
                    Copy-Item (Join-Path $Probe.work 'source-tools/fixture-resolver-observation.json') (Join-Path $Probe.out 'resolver-observation.json')
                    $binding|ConvertTo-Json -Depth 6|Set-Content (Join-Path $Probe.out 'entry-binding.json')
                }
                $leg=@(Get-ChildItem (Join-Path $Probe.work 'receipts') -Filter 'leg-*.json' -ErrorAction SilentlyContinue).Count-gt0
                $result=[pscustomobject]@{entryExit=$entry.exit;entryError=$entry.stderr;prepared=$prepared;resolvedVersion=$version;checkExit=$check.exit;checkError=$check.stderr;successLedger=$success;successLeg=$leg;synthetic=$true;realPackageExecuted=$false}
                $result|ConvertTo-Json -Depth 6|Set-Content (Join-Path $Probe.out 'result.json')
                [IO.File]::WriteAllText((Join-Path $Probe.out 'check.stdout.raw'),$check.stdout,[Text.UTF8Encoding]::new($false));[IO.File]::WriteAllText((Join-Path $Probe.out 'check.stderr.raw'),$check.stderr,[Text.UTF8Encoding]::new($false))
                Export-F3Observation $Probe.out
                $result
            }
            function Invoke-F3UpperBindingProbe([string]$Entry,[string]$Field){
                $probe=New-F2EntryProbe $Entry 'valid' ('-upper-'+$Field)
                $out=New-F3ObservationRoot ('upper-'+$Entry+'-'+$Field)
                $runner=Join-Path (Split-Path -Parent $probe.work) 'upper-fixture-runner.ps1'
                # Reuse the existing repository-owned local report fixture only at the external runner boundary.
                # Never replace Validate, Finalize, the real report assertion or ledger assertion.
                $runnerText=@'
param($CandidateRoot,$AdapterPath,$ArtifactsRoot,$OutputPath,$SourceRepository,$SourceRevision,$BaseRevision,$EventName,$RunId,$AuthorityRevision,$TrustedToolRoot,[switch]$SourceValidation,$TimeoutSeconds)
$ErrorActionPreference='Stop'
$TestDrive=Split-Path -Parent $ArtifactsRoot
$fixturePath=Join-Path $env:F3_REPOSITORY_ROOT 'tests/Initialize-SourceGateFixture.ps1'
$fixture=[IO.File]::ReadAllText($fixturePath)
$fixture=$fixture.Replace('$script:SourceGateTestRoot = $PSScriptRoot',('$script:SourceGateTestRoot = '+"'"+(Join-Path $env:F3_REPOSITORY_ROOT 'tests').Replace("'","''")+"'"))
$fixture=$fixture.Replace('$root = Join-Path $script:SourceGateFixtureRoot ([guid]::NewGuid().ToString(''N'').Substring(0, 8))','$root = $ArtifactsRoot')
$fixture=$fixture.Replace("Join-Path `$root 'result.json'",'$OutputPath')
$fixture=$fixture.Replace("'a' * 40",'$SourceRevision').Replace("'b' * 40",'$BaseRevision').Replace("'e' * 40",'$AuthorityRevision')
# A normal other-run fixture retains its own run throughout all internal receipts and ledger.
# Candidate/authority negatives choose an existing immutable revision; all output remains local and fails the real entry guard.
$fixture=$fixture.Replace("eventName='pull_request'",'eventName=$EventName')
if($env:F3_FIELD-ne'run'){$fixture=$fixture.Replace("'c' * 32",'$RunId')}
if($env:F3_FIELD-eq'candidate'){$SourceRevision=$env:F3_OTHER_REVISION}
if($env:F3_FIELD-eq'authority'){$AuthorityRevision=$env:F3_OTHER_REVISION}
$saved=@{};foreach($name in @('ArtifactsRoot','OutputPath','SourceRevision','BaseRevision','AuthorityRevision','RunId','EventName')){$saved[$name]=Get-Variable $name -ValueOnly}
. ([scriptblock]::Create($fixture))
foreach($pair in $saved.GetEnumerator()){Set-Variable $pair.Key $pair.Value}
$report=New-SourceGateFixture
Write-SourceGateFixtureJson $OutputPath $report
@{synthetic=$true;condition=$env:F3_FIELD;realPackageExecuted=$false;runId=$RunId;candidateRevision=$env:F3_BOUND_CANDIDATE;authorityRevision=$env:F3_BOUND_AUTHORITY;reportRunId=$report.runId;reportCandidate=$report.candidate.sourceRevision;reportAuthority=$report.authority.revision;scope='existing local fixture output only; no leg or aggregate generated'}|ConvertTo-Json|Set-Content (Join-Path $ArtifactsRoot 'upper-fixture-observation.json')
'@
                [IO.File]::WriteAllText($runner,$runnerText,[Text.UTF8Encoding]::new($false))
                $childText=[IO.File]::ReadAllText($probe.child)
                $tokens=$null;$errors=$null;$ast=[Management.Automation.Language.Parser]::ParseInput($childText,[ref]$tokens,[ref]$errors)
                $stubs=@($ast.FindAll({param($n)$n-is[Management.Automation.Language.FunctionDefinitionAst]-and$n.Name-in@('script:Invoke-GateValidation','global:Invoke-GateValidation')},$true))
                if($stubs.Count-ne2){throw 'Expected exactly the two old preparation-only validation seams.'}
                foreach($stub in @($stubs|Sort-Object {$_.Extent.StartOffset} -Descending)){$childText=$childText.Remove($stub.Extent.StartOffset,$stub.Extent.EndOffset-$stub.Extent.StartOffset)}
                $boundary=@'
& $loaded {
 $script:F3OriginalRuntime=${function:Import-GatePlatformRuntime}
 function script:Import-GatePlatformRuntime($AuthorityRoot){
  $module=& $script:F3OriginalRuntime $AuthorityRoot
  $commands=@{};foreach($pair in $module.ExportedCommands.GetEnumerator()){$commands[$pair.Key]=$pair.Value}
  $original=$commands['Invoke-PlatformPreparationCommand']
  $commands['Invoke-PlatformPreparationCommand']={
   param($Command,$Arguments,$Environment,$WorkingDirectory,$TimeoutMilliseconds)
   $forward=@{}+$PSBoundParameters
   if(@($Arguments|Where-Object{[IO.Path]::GetFileName([string]$_)-ceq'Invoke-StandardValidation.ps1'}).Count){
    $argsCopy=@($Arguments);$fileIndex=[array]::IndexOf($argsCopy,'-File')+1;$argsCopy[$fileIndex]=$env:F3_RUNNER
    $forward.Arguments=$argsCopy
    # Input observations come from the actual unchanged Invoke-GateValidation argv.
    $env:F3_BOUND_CANDIDATE=$Arguments[[array]::IndexOf($Arguments,'-SourceRevision')+1]
    $env:F3_BOUND_AUTHORITY=$Arguments[[array]::IndexOf($Arguments,'-AuthorityRevision')+1]
    foreach($name in @('F3_REPOSITORY_ROOT','F3_FIELD','F3_OTHER_REVISION','F3_BOUND_CANDIDATE','F3_BOUND_AUTHORITY')){$Environment[$name]=[Environment]::GetEnvironmentVariable($name)}
   }
   & $original @forward
  }.GetNewClosure()
  [pscustomobject]@{ExportedCommands=$commands}
 }
}
'@
                $childText=$childText.Replace('function global:Import-Module {',$boundary+"`nfunction global:Import-Module {")
                $childText=$childText.Replace('-Phase prepare -AuthorityBindingPath','-Phase $env:F3_PHASE -AuthorityBindingPath')
                [IO.File]::WriteAllText($probe.child,$childText,[Text.UTF8Encoding]::new($false))
                $entryPath=Join-Path $probe.authority ('scripts/consumer/'+$(if($Entry-eq'legacy'){'Invoke-ConsumerSourceGate.ps1'}else{'Invoke-CentralLockCheck.ps1'}))
                $arguments=@('-NoProfile','-NonInteractive','-File',$probe.child,'-Entry',$entryPath,'-Module',(Join-Path $probe.authority 'scripts/consumer/ConsumerGate.psm1'),'-Authority',$probe.authority,'-Base',$probe.fixture.Base,'-Candidate',$probe.fixture.Candidate,'-Work',$probe.work,'-InputPath',$probe.inputPath,'-Resolver',$probe.resolver,'-Shim',$probe.shim,'-EntryKind',$Entry,'-Repository',$probe.fixture.Repository)
                $results=@();$phases=if($Entry-eq'legacy'){@('prepare','validate','finalize')}else{@('driver')}
                foreach($phase in $phases){
                    $start=[Diagnostics.ProcessStartInfo]::new((Get-Process -Id $PID).Path);$start.WorkingDirectory=Split-Path -Parent $probe.work
                    $start.UseShellExecute=$false;$start.CreateNoWindow=$true;$start.RedirectStandardOutput=$true;$start.RedirectStandardError=$true
                    foreach($arg in $arguments){[void]$start.ArgumentList.Add($arg)}
                    $start.Environment['F3_RUNNER']=$runner;$start.Environment['F3_REPOSITORY_ROOT']=$script:RepositoryRoot;$start.Environment['F3_FIELD']=$Field;$start.Environment['F3_PHASE']=$phase
                    $start.Environment['F3_OTHER_REVISION']=Get-SourceFixtureGitScalar $script:RepositoryRoot @('rev-parse','HEAD')
                    $process=[Diagnostics.Process]::new();$process.StartInfo=$start
                    try{[void]$process.Start();$stdout=$process.StandardOutput.ReadToEndAsync();$stderr=$process.StandardError.ReadToEndAsync();$process.WaitForExit();$value=[ordered]@{phase=$phase;exit=$process.ExitCode;stdout=$stdout.Result;stderr=$stderr.Result;command=@($start.FileName)+$arguments}}
                    finally{$process.Dispose()}
                    [IO.File]::WriteAllText((Join-Path $out ($phase+'.stdout.raw')),$value.stdout,[Text.UTF8Encoding]::new($false));[IO.File]::WriteAllText((Join-Path $out ($phase+'.stderr.raw')),$value.stderr,[Text.UTF8Encoding]::new($false))
                    $results+=,$value
                    if($value.exit-ne0){break}
                }
                $observationPath=Join-Path $probe.work 'validation-artifacts/upper-fixture-observation.json'
                $observation=if(Test-Path $observationPath){Read-GateJson $observationPath 'local upper binding observation'}else{$null}
                $successLeg=@(Get-ChildItem (Join-Path $probe.work 'receipts') -Filter 'leg-*.json' -ErrorAction SilentlyContinue).Count-gt0
                $aggregate=@(Get-ChildItem $probe.work -Recurse -File -Filter '*aggregate*.json' -ErrorAction SilentlyContinue).Count-gt0
                $result=[ordered]@{entry=$Entry;field=$Field;phases=$results;observation=$observation;successLeg=$successLeg;aggregate=$aggregate;productionModuleSha256=(Get-FileHash (Join-Path $script:RepositoryRoot 'scripts/consumer/ConsumerGate.psm1') -Algorithm SHA256).Hash;fixtureModuleSha256=(Get-FileHash (Join-Path $probe.authority 'scripts/consumer/ConsumerGate.psm1') -Algorithm SHA256).Hash;scope='real entry/Validate/Finalize and report/ledger assertions; only external runner/acquisition/runtime seams; no transferable leg/aggregate saved'}
                $result|ConvertTo-Json -Depth 15|Set-Content (Join-Path $out 'rejection.json')
                Export-F3Observation $probe.out
                Export-F3Observation $out
                [pscustomobject]$result
            }
            function Save-CompatibilitySnapshot($Fixture) {
                $Fixture.CandidateRevision=Save-ExceptionFixtureCandidate $Fixture.Candidate 'change one fixture condition'
            }
        }

        # Scenario: Both bound snapshots preserve the reviewed legacy controller and a normal candidate repin.
        # Purpose: The historical entry supports PR and protected push without demanding Lock adoption.
        It 'InterT10_accepts_bound_legacy_repin_for_<triggerEvent>' -TestCases @(@{triggerEvent='pull_request_target'},@{triggerEvent='push'}) {
            param($triggerEvent)
            # Given
            $fixture=New-CompatibilitySnapshotFixture ('legacy-repin-'+$triggerEvent)
            $pin=Get-Content -Raw (Join-Path $fixture.Candidate 'config/authority-pin.json')|ConvertFrom-Json
            $pin.commit='b'*40
            Write-FixtureJson (Join-Path $fixture.Candidate 'config/authority-pin.json') $pin
            Save-CompatibilitySnapshot $fixture
            # When / Then
            {Invoke-CompatibilitySnapshotCheck $fixture $true $triggerEvent}|Should Not Throw
        }

        # Scenario: A complete synthetic Lock snapshot uses the central template or identical protected-base bytes.
        # Purpose: Retain both existing Lock matching rules without creating formal admission evidence.
        It 'InterT20_accepts_complete_Lock_<mode>' -TestCases @(@{mode='template'},@{mode='protected-base'}) {
            param($mode)
            # Given
            $fixture=New-CompatibilitySnapshotFixture ('lock-'+$mode) 'lock' -ProtectedBaseVariant:($mode-ceq'protected-base')
            # When / Then
            {Invoke-CompatibilitySnapshotCheck $fixture $false}|Should Not Throw
        }

        # Scenario: A protected Lock base contains an ordinary workflow which the candidate removes.
        # Purpose: Characterize official candidate-only policy and preserve its accepted cleanup behavior.
        It 'InterT21_preserves_official_Lock_workflow_cleanup_acceptance' {
            # Given: All files and synthetic Git histories belong to this test; no workflow is executed.
            $fixture=New-CompatibilitySnapshotFixture 'workflow-cleanup' 'lock' -BaseMaintenanceWorkflow
            Remove-Item -LiteralPath (Join-Path $fixture.Candidate '.github/workflows/maintenance.yml')
            Save-CompatibilitySnapshot $fixture
            $baseConfig=Assert-GateConfig $script:RepositoryRoot $fixture.Base $fixture.Repository
            $candidateConfig=Assert-GateConfig $script:RepositoryRoot $fixture.Candidate $fixture.Repository
            ($baseConfig.Config.repositoryChecks|ConvertTo-Json -Compress)|Should BeExactly ($candidateConfig.Config.repositoryChecks|ConvertTo-Json -Compress)
            foreach($endpoint in @(@{root=$fixture.Base;revision=$fixture.BaseRevision},@{root=$fixture.Candidate;revision=$fixture.CandidateRevision})){
                $snapshot=Get-GateProtectedSnapshot $endpoint.root $endpoint.revision
                foreach($path in @('scripts/central_lock.py','.github/workflows/central-lock.yml','config/central-lock-binding.json')){$snapshot[$path]|Should Not BeNullOrEmpty}
                $snapshot['scripts/Invoke-PinnedAuthority.ps1']|Should BeNullOrEmpty
                $snapshot['config/authority-pin.json']|Should BeNullOrEmpty
            }
            $root=if($env:SYP827_FIX1_EVIDENCE_ROOT){$env:SYP827_FIX1_EVIDENCE_ROOT}else{Join-Path $TestDrive 'fix1-observations'}
            $out=Join-Path $root 'workflow-cleanup';[void][IO.Directory]::CreateDirectory($out)
            $official=Join-Path $out 'OfficialConsumerGate.psm1'
            $officialRef='ef0726612d9945405b35add192909d167e1d848c:scripts/consumer/ConsumerGate.psm1'
            [IO.File]::WriteAllBytes($official,(Invoke-SourceFixtureGitBytes $script:RepositoryRoot @('cat-file','blob',$officialRef)))
            $child=Join-Path $out 'check-protected-files.ps1'
            [IO.File]::WriteAllText($child,@'
param($Module,$Authority,$Base,$Candidate,$BaseRevision,$CandidateRevision,$Repository,$Hooks)
$ErrorActionPreference='Stop'
try {
    Import-Module $Module -Force
    [void][IO.Directory]::CreateDirectory($Hooks)
    Initialize-GateGitHooks $Hooks -AuthorityRoot $Authority
    $entry=Get-GateManifestEntry $Authority 'skill-darktide-translate'
    Assert-GateProtectedFilesWithExceptionShrinkOnly $Authority $Base $Candidate $entry $BaseRevision $CandidateRevision $false
    [Console]::Out.WriteLine('Accepted normal protected-base Lock cleanup.')
    exit 0
} catch { [Console]::Error.WriteLine($_.Exception.Message); exit 1 }
'@,[Text.UTF8Encoding]::new($false))
            Copy-Item -LiteralPath $fixture.Base -Destination (Join-Path $out 'base-snapshot') -Recurse
            Copy-Item -LiteralPath $fixture.Candidate -Destination (Join-Path $out 'candidate-snapshot') -Recurse
            [ordered]@{at=[DateTimeOffset]::UtcNow.ToString('o');synthetic=$true;scope='protected-file wrapper characterization, not admission or actual Lock entry';officialRef=$officialRef;baseRevision=$fixture.BaseRevision;candidateRevision=$fixture.CandidateRevision;repository=$fixture.Repository;configAndDispatchPreflight=$true;physicalSnapshots='copied before either protected-file execution';files=@(Get-ChildItem -LiteralPath $out -File -Recurse|ForEach-Object{@{path=[IO.Path]::GetRelativePath($out,$_.FullName);sha256=(Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant()}})}|ConvertTo-Json -Depth 8|Set-Content (Join-Path $out 'fixture-before-execution.json')
            $runs=@()
            foreach($variant in @(@{name='official';module=$official},@{name='candidate';module=$script:GateModule})){
                $start=[Diagnostics.ProcessStartInfo]::new();$start.FileName=(Get-Process -Id $PID).Path
                $start.UseShellExecute=$false;$start.RedirectStandardOutput=$true;$start.RedirectStandardError=$true
                foreach($arg in @('-NoProfile','-NonInteractive','-File',$child,'-Module',$variant.module,'-Authority',$script:RepositoryRoot,'-Base',$fixture.Base,'-Candidate',$fixture.Candidate,'-BaseRevision',$fixture.BaseRevision,'-CandidateRevision',$fixture.CandidateRevision,'-Repository',$fixture.Repository,'-Hooks',(Join-Path $out ($variant.name+'-hooks')))){[void]$start.ArgumentList.Add($arg)}
                $process=[Diagnostics.Process]::new();$process.StartInfo=$start
                try{[void]$process.Start();$stdout=$process.StandardOutput.ReadToEndAsync();$stderr=$process.StandardError.ReadToEndAsync();$process.WaitForExit();$result=[ordered]@{name=$variant.name;exit=$process.ExitCode;command=@($start.ArgumentList);stdout=$stdout.Result;stderr=$stderr.Result}}
                finally{$process.Dispose()}
                [IO.File]::WriteAllText((Join-Path $out ($variant.name+'.stdout.raw')),$result.stdout,[Text.UTF8Encoding]::new($false))
                [IO.File]::WriteAllText((Join-Path $out ($variant.name+'.stderr.raw')),$result.stderr,[Text.UTF8Encoding]::new($false))
                $runs+=$result
            }
            $runs|ConvertTo-Json -Depth 8|Set-Content (Join-Path $out 'runs.json')
            # When / Then: official accepted policy remains the control; the fixed candidate must accept too.
            if($runs[0].exit-ne0){throw "Official characterization failed: $($runs[0].stderr)"}
            if($runs[1].exit-ne0){throw "Candidate rejected official normal cleanup: $($runs[1].stderr)"}
            $runs[1].exit|Should Be 0
        }

        # Scenario: One legacy prerequisite or trusted event is changed at a time.
        # Purpose: Candidate configuration alone cannot grant compatibility and no rejected snapshot reaches tools.
        It 'InterT30_rejects_legacy_<condition>' -TestCases @(
            @{condition='entry-is-Lock'},@{condition='event'},@{condition='event-repository'},
            @{condition='bootstrap'},@{condition='workflow'},@{condition='deleted-workflow'},
            @{condition='extra-workflow'},@{condition='missing-pin'},@{condition='config'},
            @{condition='base-config'},@{condition='partial-Lock'},@{condition='snapshot-drift'},@{condition='invalid-revision'},@{condition='other-manifest-repository'},
            @{condition='base-bootstrap'},@{condition='base-workflow'},@{condition='tracked-checkout-drift'}
        ) {
            param($condition)
            # Given
            $repositoryId=if($condition-ceq'other-manifest-repository'){'skill-general'}else{'skill-darktide-translate'}
            $baseDrift=if($condition-ceq'base-bootstrap'){'bootstrap'}elseif($condition-ceq'base-workflow'){'workflow'}else{''}
            $fixture=New-CompatibilitySnapshotFixture ('legacy-reject-'+$condition) 'legacy' $repositoryId -InvalidBaseConfig:($condition-ceq'base-config') -BaseControllerDrift $baseDrift
            $legacy=$true;$triggerEvent='pull_request_target';$commit=$true
            switch($condition){
                'entry-is-Lock' {$legacy=$false;$commit=$false}
                'event' {$triggerEvent='workflow_dispatch';$commit=$false}
                'event-repository' {$fixture.Repository='https://example.test/other.git';$commit=$false}
                'bootstrap' {[IO.File]::AppendAllText((Join-Path $fixture.Candidate 'scripts/Invoke-PinnedAuthority.ps1'),"`n# changed`n")}
                'workflow' {[IO.File]::AppendAllText((Join-Path $fixture.Candidate '.github/workflows/consumer-gate.yml'),"`n# changed`n")}
                'deleted-workflow' {Remove-Item -LiteralPath (Join-Path $fixture.Candidate '.github/workflows/consumer-gate.yml')}
                'extra-workflow' {[IO.File]::WriteAllText((Join-Path $fixture.Candidate '.github/workflows/extra.yml'),'fixture')}
                'missing-pin' {Remove-Item -LiteralPath (Join-Path $fixture.Candidate 'config/authority-pin.json')}
                'config' {$config=Get-Content -Raw (Join-Path $fixture.Candidate 'config/consumer-gate.json')|ConvertFrom-Json;$config.repositoryChecks=@();Write-FixtureJson (Join-Path $fixture.Candidate 'config/consumer-gate.json') $config}
                'base-config' {$commit=$false}
                'other-manifest-repository' {$commit=$false}
                'base-bootstrap' {$commit=$false}
                'base-workflow' {$commit=$false}
                'tracked-checkout-drift' {$pin=Get-Content -Raw (Join-Path $fixture.Candidate 'config/authority-pin.json')|ConvertFrom-Json;$pin.commit='b'*40;Write-FixtureJson (Join-Path $fixture.Candidate 'config/authority-pin.json') $pin;$commit=$false}
                'partial-Lock' {[IO.File]::WriteAllText((Join-Path $fixture.Candidate 'scripts/central_lock.py'),'# fixture')}
                'snapshot-drift' {[IO.File]::WriteAllText((Join-Path $fixture.Candidate 'scripts/central_lock.py'),'# untracked fixture');$commit=$false}
                'invalid-revision' {$fixture.CandidateRevision='not-a-revision';$commit=$false}
            }
            if($commit){Save-CompatibilitySnapshot $fixture}
            # When / Then
            {Invoke-CompatibilitySnapshotCheck $fixture $legacy $triggerEvent}|Should Throw
        }

        # Scenario: The actual historical Prepare CLI selects a complete bound legacy snapshot.
        # Purpose: Its lazy preparation seam reaches the existing resolver only after all snapshot/closure checks.
        It 'InterT32_routes_actual_Prepare_to_the_lazy_resolver_for_<triggerEvent>' -TestCases @(@{triggerEvent='pull_request_target'},@{triggerEvent='push'}) {
            param($triggerEvent)
            # Given: This child observes dispatch only; its synthetic resolver receipt is not a formal tool receipt.
            $fixture=New-CompatibilitySnapshotFixture ('prepare-routing-'+$triggerEvent)
            $parent=Split-Path -Parent $fixture.Candidate
            $bindingPath=Join-Path $parent 'binding.json'
            Write-FixtureJson $bindingPath ([ordered]@{runId=[guid]::NewGuid().ToString('N');commit=('c'*40);aiiMainTip=('d'*40);baseRevision=$fixture.BaseRevision;candidateRevision=$fixture.CandidateRevision;headRevision=$fixture.CandidateRevision;triggerEvent=$triggerEvent})
            $child=Join-Path $parent 'invoke-prepare-fixture.ps1'
            # A labelled synthetic 6.3.0 variant retains the existing fixture's own payload digest.
            $resolver=Join-Path $parent 'synthetic-630-resolver.ps1'
            $resolverText=Get-Content -Raw (Join-Path $script:RepositoryRoot 'tests/fixtures/consumer-gate-resolver-fixture.ps1')
            [IO.File]::WriteAllText($resolver,$resolverText.Replace("{'6.2.0'}","{'6.3.0'}"),[Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText($child,@'
param($Entry,$Module,$Base,$Candidate,$Work,$Binding,$Resolver,$HostExecutable,$Platform)
$ErrorActionPreference='Stop'
Import-Module $Module -Force
$global:FixtureModule=$Module
$global:FixtureResolver=$Resolver
$global:FixtureHost=$HostExecutable
# Preserve the already imported module so the child can observe the exported preparation boundary.
# All other imports and all protected-file / closure functions remain production implementations.
function global:Import-Module {
    [CmdletBinding()]
    param([Parameter(Position=0)]$Name,[switch]$Force,[switch]$PassThru,[string]$Scope,[switch]$Global,[switch]$DisableNameChecking)
    if([string]$Name-ceq$global:FixtureModule){return}
    $forward=@{}+$PSBoundParameters
    [void]$forward.Remove('Scope');$forward['Global']=$true
    Microsoft.PowerShell.Core\Import-Module @forward
}
function global:Invoke-GateCredentialScopedPreparation($AuthorityRoot,$CandidateRoot,$WorkRoot,$Platform,$Binding,$EventRepository,$Token) {
    $env:CONSUMER_GATE_RESOLVER_SCRIPT_PATH=$global:FixtureResolver
    [void][IO.Directory]::CreateDirectory((Join-Path $WorkRoot 'fixture-tools'))
    $receipt=Invoke-GateResolver $global:FixtureHost $AuthorityRoot (Join-Path $WorkRoot 'fixture-tools') 'pester' $Binding.runId (Join-Path $WorkRoot 'fixture-resolver-observation.json') '' ''
    if($receipt.resolvedVersion-cne'6.3.0'-or$receipt.executableSha256-cne(Get-FileHash -LiteralPath $receipt.executablePath -Algorithm SHA256).Hash.ToLowerInvariant()){
        throw 'The labelled synthetic resolver fixture identity changed.'
    }
}
& $Entry -Interface consumer-gate-v1 -Phase prepare -AuthorityBindingPath $Binding -BaseRoot $Base -CandidateRoot $Candidate -WorkRoot $Work -Platform $Platform
exit $LASTEXITCODE
'@
            ,[Text.UTF8Encoding]::new($false))
            $work=Join-Path $parent 'work'
            [void][IO.Directory]::CreateDirectory($work)
            $old=$env:CONSUMER_GATE_EVENT_REPOSITORY
            $hostExecutable=Join-Path $PSHOME $(if($IsWindows){'pwsh.exe'}else{'pwsh'})
            $platform=if($IsWindows){'windows'}elseif($IsLinux){'linux'}else{'macos'}
            try{
                $env:CONSUMER_GATE_EVENT_REPOSITORY=$fixture.Repository
                # When
                $output=@(& $hostExecutable -NoProfile -NonInteractive -File $child `
                    -Entry (Join-Path $script:RepositoryRoot 'scripts/consumer/Invoke-ConsumerSourceGate.ps1') -Module $script:GateModule `
                    -Base $fixture.Base -Candidate $fixture.Candidate -Work $work -Binding $bindingPath `
                    -Resolver $resolver -HostExecutable $hostExecutable -Platform $platform 2>&1)
                $exitCode=$LASTEXITCODE
            }finally{$env:CONSUMER_GATE_EVENT_REPOSITORY=$old}
            # Then
            if($exitCode-ne0){throw "Actual Prepare exit=$exitCode : $($output-join' ')"}
            Test-Path -LiteralPath (Join-Path $work 'fixture-resolver-observation.json')|Should Be $true
            Test-Path -LiteralPath (Join-Path $work 'consumer-leg-receipt.json')|Should Be $false
        }

        # Scenario: Real legacy Prepare and Lock driver use valid synthetic snapshots or one normal rejected condition.
        # Purpose: Retain actual preparation/setup/resolver and separately validate the bound receipt using the real check.
        It 'InterT33_checks_actual_<entry>_entry_<condition>' -TestCases @(
            @{entry='legacy';condition='valid'},@{entry='lock';condition='valid-template'},@{entry='lock';condition='valid-base'},@{entry='lock';condition='cleanup'},
            @{entry='legacy';condition='bootstrap'},@{entry='legacy';condition='workflow'},@{entry='legacy';condition='mixed'},@{entry='legacy';condition='config'},
            @{entry='lock';condition='dispatch'},@{entry='lock';condition='reader'},@{entry='lock';condition='binding'},@{entry='lock';condition='workflow'},@{entry='lock';condition='extra-workflow'},
            @{entry='legacy';condition='candidate-binding'},@{entry='lock';condition='candidate-binding'},
            @{entry='legacy';condition='receipt'},@{entry='lock';condition='receipt'},@{entry='legacy';condition='closure'},@{entry='lock';condition='closure'},@{entry='legacy';condition='other-run'},@{entry='lock';condition='other-run'}
        ) {
            param($entry,$condition)
            # Given: acquisition and external execution are synthetic; identity/config/snapshot/setup/closure functions are real.
            $probe=New-F2EntryProbe $entry $condition
            $result=Invoke-F2EntryProbe $probe
            # When / Then: no success leg is ever emitted by this preparation-only harness.
            $result.successLeg|Should Be $false
            $early=$condition-cin@('bootstrap','workflow','mixed','config','dispatch','reader','binding','extra-workflow','candidate-binding')
            if($condition-eq'workflow'-and$entry-eq'lock'){$early=$true}
            if($early){
                $result.entryExit|Should Not Be 0
                $result.prepared|Should Be $false
                $result.entryError|Should Match $probe.expectedError
            }else{
                if($result.entryExit-ne0-or-not$result.prepared){throw "Actual $entry prepare failed: $($result.entryError)"}
                $result.resolvedVersion|Should Be '6.3.0'
                if($condition-cin@('receipt','closure','other-run')){
                    $result.checkExit|Should Be 1
                    $result.checkError|Should Match $(if($condition-eq'closure'){'Verified Pester closure bytes changed'}else{'Verified Pester receipt changed'})
                    $result.successLedger|Should Be $false
                }else{
                    if($result.checkExit-ne0){throw "Bound repository check failed: $($result.checkError)"}
                    $result.successLedger|Should Be $true
                }
            }
        }

        # Scenario: Each real entry rejects one local report binding mismatch at its original upper guard.
        # Purpose: Preserve full Validate/Finalize assertions without a validation or report-assertion stub.
        It 'InterT34_rejects_actual_<entry>_upper_<field>_binding' -TestCases @(
            @{entry='legacy';field='run'},@{entry='legacy';field='candidate'},@{entry='legacy';field='authority'},
            @{entry='lock';field='run'},@{entry='lock';field='candidate'},@{entry='lock';field='authority'}
        ){
            param($entry,$field)
            # Given / When: normal existing local fixture data, never formal App or release evidence.
            $result=Invoke-F3UpperBindingProbe $entry $field
            # Then: real upper binding rejection and no successful downstream publication artifact.
            $result.productionModuleSha256|Should BeExactly $result.fixtureModuleSha256
            $result.successLeg|Should Be $false;$result.aggregate|Should Be $false
            $result.phases[-1].exit|Should Not Be 0
            if($entry-eq'legacy'){($result.phases.phase-join'|')|Should BeExactly 'prepare|validate|finalize';$result.phases[0].exit|Should Be 0;$result.phases[1].exit|Should Be 0}
            $result.observation|Should Not BeNullOrEmpty
            $o=$result.observation
            if($field-eq'run'){
                $o.reportRunId|Should Not Be $o.runId
                $o.reportCandidate|Should BeExactly $o.candidateRevision;$o.reportAuthority|Should BeExactly $o.authorityRevision
                $result.phases[-1].stderr|Should Match 'Source Pester case inventory ledger binding or counts are invalid'
            }else{
                $o.reportRunId|Should BeExactly $o.runId
                if($field-eq'candidate'){$o.reportCandidate|Should Not Be $o.candidateRevision;$o.reportAuthority|Should BeExactly $o.authorityRevision}
                else{$o.reportCandidate|Should BeExactly $o.candidateRevision;$o.reportAuthority|Should Not Be $o.authorityRevision}
                $result.phases[-1].stderr|Should Match 'Source report lacks an exact passing Core binding'
            }
        }

        # Scenario: Git tree and checkout disagree, or one protected path has noncanonical spelling/type.
        # Purpose: Absence is established by successful Git queries and physical inspection of both endpoints.
        It 'InterT35_rejects_noncanonical_<condition>' -TestCases @(
            @{condition='case'},@{condition='directory'},@{condition='tree-only'},
            @{condition='worktree-only'},@{condition='base-case'},@{condition='base-directory'}
        ) {
            param($condition)
            # Given
            $fixture=New-CompatibilitySnapshotFixture ('noncanonical-'+$condition)
            $root=if($condition.StartsWith('base-')){$fixture.Base}else{$fixture.Candidate}
            $path=Join-Path $root 'scripts/central_lock.py'
            if($condition.EndsWith('case')){[IO.File]::WriteAllText((Join-Path $root 'scripts/Central_Lock.py'),'# fixture')}
            elseif($condition.EndsWith('directory')){[void][IO.Directory]::CreateDirectory($path);[IO.File]::WriteAllText((Join-Path $path 'fixture.txt'),'fixture')}
            else{[IO.File]::WriteAllText($path,'# fixture')}
            if($condition-cne'worktree-only'){
                if($root-cne$fixture.Base){Save-CompatibilitySnapshot $fixture}
            }
            if($condition-ceq'tree-only'){Remove-Item -LiteralPath $path}
            # When / Then
            {Invoke-CompatibilitySnapshotCheck $fixture}|Should Throw
        }

        # Scenario: A canonical missing Lock path is replaced by a live or dangling directory link.
        # Purpose: Physical absence cannot be inferred from Test-Path when either endpoint contains a link.
        It 'InterT36_rejects_<state>_links_in_<endpoint>' -TestCases @(
            @{state='live';endpoint='candidate'},@{state='dangling';endpoint='candidate'},
            @{state='live';endpoint='base'},@{state='dangling';endpoint='base'}
        ) {
            param($state,$endpoint)
            # Given: Every link and target is inside this test's owned TestDrive fixture.
            $fixture=New-CompatibilitySnapshotFixture ("link-$state-$endpoint")
            $root=if($endpoint-ceq'base'){$fixture.Base}else{$fixture.Candidate}
            $target=Join-Path (Split-Path -Parent $fixture.Candidate) 'empty-link-target'
            [void][IO.Directory]::CreateDirectory($target)
            $link=Join-Path $root 'scripts/central_lock.py'
            $type=if($IsWindows){'Junction'}else{'SymbolicLink'}
            [void](New-Item -ItemType $type -Path $link -Target $target -ErrorAction Stop)
            if($state-ceq'dangling'){[IO.Directory]::Delete($target,$false)}
            # When / Then
            {Invoke-CompatibilitySnapshotCheck $fixture}|Should Throw 'invalid type'
        }

        # Scenario: Historical conversion or a failed authoritative Git read cannot select compatibility.
        # Purpose: Failure remains closed before preparation rather than becoming an absence signal.
        It 'UnitT37_rejects_transition_and_failed_Git_reads' {
            # Given
            $fixture=New-CompatibilitySnapshotFixture 'transition-and-git-failure'
            # When / Then
            {Assert-GateProtectedFilesWithExceptionShrinkOnly $script:RepositoryRoot $fixture.Base $fixture.Candidate $fixture.Entry $fixture.BaseRevision $fixture.CandidateRevision $true $true $fixture.Repository 'push'}|Should Throw 'Historical conversion'
            Mock Invoke-GateGitBytes {throw 'INVALID|fixture Git query failed'} -ModuleName ConsumerGate
            {Invoke-CompatibilitySnapshotCheck $fixture}|Should Throw 'fixture Git query failed'
        }

        # Scenario: One bound endpoint has completed adoption while the other still has its complete legacy set.
        # Purpose: Neither entrypoint may infer fallback from the other generation, in either direction.
        It 'InterT38_rejects_mixed_<baseGeneration>_base_on_<legacyEntry>_entry' -TestCases @(
            @{baseGeneration='legacy';legacyEntry=$true},@{baseGeneration='legacy';legacyEntry=$false},
            @{baseGeneration='lock';legacyEntry=$true},@{baseGeneration='lock';legacyEntry=$false}
        ) {
            param($baseGeneration,$legacyEntry)
            # Given
            $fixture=New-CompatibilitySnapshotFixture ("mixed-$baseGeneration-$legacyEntry") $baseGeneration
            $other=New-CompatibilitySnapshotFixture ("mixed-donor-$baseGeneration-$legacyEntry") $(if($baseGeneration-ceq'lock'){'legacy'}else{'lock'})
            foreach($path in @('scripts/central_lock.py','.github/workflows/central-lock.yml','config/central-lock-binding.json',
                    'scripts/Invoke-PinnedAuthority.ps1','config/authority-pin.json','.github/workflows/consumer-gate.yml')){
                $target=Join-Path $fixture.Candidate $path
                if(Test-Path -LiteralPath $target){Remove-Item -LiteralPath $target}
                $source=Join-Path $other.Candidate $path
                if(Test-Path -LiteralPath $source){Copy-Item -LiteralPath $source -Destination $target}
            }
            Save-CompatibilitySnapshot $fixture
            # When / Then
            {Invoke-CompatibilitySnapshotCheck $fixture $legacyEntry}|Should Throw 'entrypoint generation'
        }

        # Scenario: A Lock endpoint sees an incomplete, mixed or changed snapshot.
        # Purpose: No fallback is possible for Lock callers and completed adoption removes old controller files.
        It 'InterT40_rejects_Lock_<condition>' -TestCases @(
            @{condition='reader-missing'},@{condition='workflow-missing'},@{condition='binding-missing'},
            @{condition='binding-changed'},@{condition='reader-changed'},@{condition='workflow-changed'},
            @{condition='old-pin'},@{condition='old-bootstrap'},@{condition='base-partial'},@{condition='both-absent'}
        ) {
            param($condition)
            # Given
            $fixture=New-CompatibilitySnapshotFixture ('lock-reject-'+$condition) 'lock' -PartialBaseLock:($condition-ceq'base-partial')
            switch($condition){
                'reader-missing' {Remove-Item -LiteralPath (Join-Path $fixture.Candidate 'scripts/central_lock.py')}
                'workflow-missing' {Remove-Item -LiteralPath (Join-Path $fixture.Candidate '.github/workflows/central-lock.yml')}
                'binding-missing' {Remove-Item -LiteralPath (Join-Path $fixture.Candidate 'config/central-lock-binding.json')}
                'binding-changed' {[IO.File]::AppendAllText((Join-Path $fixture.Candidate 'config/central-lock-binding.json'),' ')}
                'reader-changed' {[IO.File]::AppendAllText((Join-Path $fixture.Candidate 'scripts/central_lock.py'),"`n# changed`n")}
                'workflow-changed' {[IO.File]::AppendAllText((Join-Path $fixture.Candidate '.github/workflows/central-lock.yml'),"`n# changed`n")}
                'old-pin' {[IO.File]::WriteAllText((Join-Path $fixture.Candidate 'config/authority-pin.json'),'{}')}
                'old-bootstrap' {[IO.File]::WriteAllText((Join-Path $fixture.Candidate 'scripts/Invoke-PinnedAuthority.ps1'),'# fixture')}
                'base-partial' {}
                'both-absent' {foreach($path in @('scripts/central_lock.py','.github/workflows/central-lock.yml','config/central-lock-binding.json')){Remove-Item -LiteralPath (Join-Path $fixture.Candidate $path)};Save-CompatibilitySnapshot $fixture;$fixture.Base=$fixture.Candidate;$fixture.BaseRevision=$fixture.CandidateRevision}
            }
            if($condition-cin@('base-partial','both-absent')){$fixture.CandidateRevision=Get-SourceFixtureGitScalar $fixture.Candidate @('rev-parse','HEAD')}else{Save-CompatibilitySnapshot $fixture}
            # When / Then
            {Invoke-CompatibilitySnapshotCheck $fixture $false}|Should Throw
        }
    }

    BeforeEach {
        Restore-GateFixtureModule
    }

    # Scenario: The legacy manifest is consumed as the exact five-repository conversion contract.
    # Purpose: Keep all five ready migrations and the refreshed Darktide inventory explicit.
    It 'UnitT10_binds_five_unique_ready_legacy_inventories_and_the_refreshed_darktide_tree' {
        $manifestText = Get-Content -Raw -Encoding UTF8 (Join-Path $script:RepositoryRoot 'consumer/legacy-migration.json')
        $schemaText = Get-Content -Raw -Encoding UTF8 (Join-Path $script:RepositoryRoot 'consumer/schemas/consumer-legacy-migration-v1.schema.json')
        Test-Json -Json $manifestText -Schema $schemaText | Should Be $true
        $manifest = $manifestText | ConvertFrom-Json
        @($manifest.repositories).Count | Should Be 5
        @($manifest.repositories.id | Select-Object -Unique).Count | Should Be 5
        (@($manifest.repositories.id)-join"`n") | Should Be (@(
                'skill-general','skill-atlassian-ecosystem','skill-code-collaboration','skill-knowledge-content','skill-darktide-translate'
            )-join"`n")
        @($manifest.repositories | Where-Object status -eq ready).Count | Should Be 5
        $darktide = @($manifest.repositories | Where-Object id -eq skill-darktide-translate)[0]
        $darktide.status | Should Be ready
        $darktide.inventoryCommit | Should Be '44c9fef7e36c36ecab0011ba35c799ddc79a3927'
        $darktide.inventoryTree | Should Be '648234d5fed2d75817b67663ecc4483b33bac30e'
        $null -ne $darktide.PSObject.Properties['prerequisites'] | Should Be $false
        $darktide.additionalScope | Should Be @('skills/auto-update-darktide-mod/scripts/')
        $expectedFileRows=@(
            '.github/workflows/standard-v1-candidate-windows.yml|delete||','config/standard-v1.json|delete||',
            'scripts/Get-SourcePin.ps1|delete||','scripts/Install-LatestPowerShell.ps1|delete||',
            'scripts/Invoke-PrePushValidation.ps1|delete||','scripts/New-SkillSourcePin.ps1|retain||',
            'scripts/PowerShellRelease.psm1|delete||',
            'scripts/Test-CleanRepositoryHead.ps1|retain||','scripts/Test-DarktideRepository.ps1|retain||',
            'scripts/Test-Repository.ps1|split||scripts/Test-DarktideRepository.ps1',
            'scripts/Validate.ps1|delete||',
            'skills/auto-update-darktide-mod/scripts/Apply-LocalizationWorkset.ps1|retain||',
            'skills/auto-update-darktide-mod/scripts/Expand-Schema14Reference.ps1|retain||',
            'skills/auto-update-darktide-mod/scripts/Finalize-LocalizationWorksetEvidence.ps1|retain||',
            'skills/auto-update-darktide-mod/scripts/Finalize-ModUpdateMerge.ps1|retain||',
            'skills/auto-update-darktide-mod/scripts/Invoke-ModUpdateQueue.ps1|retain||',
            'skills/auto-update-darktide-mod/scripts/LuaLocalizationScanner.psm1|retain||',
            'skills/auto-update-darktide-mod/scripts/mod-update.ps1|retain||',
            'skills/auto-update-darktide-mod/scripts/New-LocalizationWorkset.ps1|retain||',
            'skills/auto-update-darktide-mod/scripts/PathSafety.psm1|retain||',
            'skills/auto-update-darktide-mod/scripts/Receive-NexusMainFile.ps1|retain||',
            'skills/auto-update-darktide-mod/scripts/SharedCoordinationLock.psm1|retain||',
            'skills/auto-update-darktide-mod/scripts/Test-LocalizationWorksetReceipt.ps1|retain||',
            'skills/auto-update-darktide-mod/scripts/Test-ModUpdateCandidate.ps1|retain||',
            'skills/auto-update-darktide-mod/scripts/Test-ReferenceIntegrity.ps1|retain||',
            'skills/auto-update-darktide-mod/scripts/Test-SourceReceipt.ps1|retain||',
            'tests/AtomicValidationOutput.Tests.ps1|update-tests|delete|','tests/BootstrapTransition.Tests.ps1|update-tests|delete|',
            'tests/CanonicalValidation.Tests.ps1|update-tests|delete|','tests/InstalledClosureOrdering.Tests.ps1|retain||',
            'tests/Invoke-Tests.ps1|retain||','tests/LocalizationWorkset.Tests.ps1|retain||',
            'tests/ModUpdateAutomation.Tests.ps1|retain||','tests/PathSafetyAst.Tests.ps1|update-tests|rewrite|',
            'tests/RepositoryContract.Tests.ps1|retain||','tests/RepositoryValidation.Tests.ps1|retain||',
            'tests/Schema15Coordination.Tests.ps1|retain||','tests/Schema15SourceAcquisition.Tests.ps1|retain||',
            'tests/SkillContract.Tests.ps1|retain||','tests/SkillSourcePinGenerator.Tests.ps1|retain||',
            'tests/SkillSpectorOutput.Tests.ps1|retain||',
            'tests/SourcePin.Tests.ps1|update-tests|delete|','tests/StandardV1Conformance.Tests.ps1|update-tests|delete|',
            'tests/support/ProcessEnvironment.psm1|retain||','tests/Test-DarktideRepository.Tests.ps1|retain||',
            'tests/Test-Repository.Tests.ps1|update-tests|delete|','tests/TestSupport.ps1|retain||',
            'tests/TestSupportLayout.Tests.ps1|retain||','tests/ValidationTransition.Tests.ps1|update-tests|delete|'
        )
        $actualFileRows=@($darktide.files|ForEach-Object{
                $outcome=if($null-ne$_.PSObject.Properties['expectedOutcome']){[string]$_.expectedOutcome}else{''}
                $target=if($null-ne$_.PSObject.Properties['target']){[string]$_.target}else{''}
                "$($_.path)|$($_.disposition)|$outcome|$target"
            })
        @($actualFileRows).Count | Should Be 49
        (@($actualFileRows)-join"`n") | Should Be (@($expectedFileRows)-join"`n")
        $expectedChecks=@(
            'repository-darktide|general|scripts/Test-DarktideRepository.ps1','repository-pester|pester|tests'
        )
        (@($darktide.requiredRepositoryChecks|ForEach-Object{"$($_.id)|$($_.kind)|$($_.path)"})-join"`n") |
            Should Be (@($expectedChecks)-join"`n")
        $fileCountOracle=[ordered]@{
            'skill-general'=46;'skill-atlassian-ecosystem'=100;'skill-code-collaboration'=23
            'skill-knowledge-content'=17;'skill-darktide-translate'=49
        }
        foreach ($entry in $manifest.repositories) {
            $entry.inventoryCommit | Should Match '^[0-9a-f]{40}$'
             $entry.inventoryTree | Should Match '^[0-9a-f]{40}$'
            @($entry.files).Count | Should Be $fileCountOracle[[string]$entry.id]
            @($entry.files.path | Select-Object -Unique).Count | Should Be (@($entry.files).Count)
            @($entry.requiredRepositoryChecks.id | Select-Object -Unique).Count | Should Be (@($entry.requiredRepositoryChecks).Count)
            @($entry.requiredRepositoryChecks.path | Select-Object -Unique).Count | Should Be (@($entry.requiredRepositoryChecks).Count)
        }
    }

    # Scenario: Distinct JSON objects reuse an ID or path projection that JSON Schema cannot express as unique.
    # Purpose: Format validation stays in schema while the gate enforces projected uniqueness and membership.
    It 'UnitT12_layers_schema_format_validation_and_runtime_projection_uniqueness' {
        $manifestPath = Join-Path $script:RepositoryRoot 'consumer/legacy-migration.json'
        $schema = Get-Content -Raw -Encoding UTF8 (
            Join-Path $script:RepositoryRoot 'consumer/schemas/consumer-legacy-migration-v1.schema.json'
        )
        $manifest = Get-Content -Raw -Encoding UTF8 $manifestPath | ConvertFrom-Json -Depth 100
        $entry = @($manifest.repositories | Where-Object id -eq 'skill-general')[0]
        $duplicate = Copy-FixtureValue $entry.requiredRepositoryChecks[0]
        $duplicate.path = 'scripts/ProjectionCollision.ps1'
        $entry.requiredRepositoryChecks = @($entry.requiredRepositoryChecks) + @($duplicate)
        $json = $manifest | ConvertTo-Json -Depth 100
        Test-Json -Json $json -Schema $schema | Should Be $true

        $authority = Join-Path $TestDrive 'projection-authority'
        [void][IO.Directory]::CreateDirectory((Join-Path $authority 'consumer'))
        [IO.File]::WriteAllText(
            (Join-Path $authority 'consumer/legacy-migration.json'),
            $json,
            [Text.UTF8Encoding]::new($false)
        )
        { Get-GateManifestEntry $authority 'skill-general' } | Should Throw 'unique and valid'
    }

    # Scenario: Every frozen section 7.2 schema and cross-field rule is mutated independently.
    # Purpose: Invalid status, scope, prerequisite, exemption, check, and outcome shapes fail at their owning validation layer.
    It 'UnitT14_rejects_the_complete_legacy_manifest_negative_matrix' {
        $manifestPath=Join-Path $script:RepositoryRoot 'consumer/legacy-migration.json'
        $schema=Get-Content -Raw -Encoding UTF8 (Join-Path $script:RepositoryRoot 'consumer/schemas/consumer-legacy-migration-v1.schema.json')
        $base=Get-Content -Raw -Encoding UTF8 $manifestPath|ConvertFrom-Json -Depth 100
        foreach($allowedPath in @('tests/Legacy fixture.Tests.ps1','tests/傳統測試.Tests.ps1')){
            $positive=Copy-FixtureValue $base
            $positiveEntry=@($positive.repositories|Where-Object{$_.id-eq'skill-general'})[0]
            $positiveEntry.files[0].path=$allowedPath
            (Test-Json -Json ($positive|ConvertTo-Json -Depth 100) -Schema $schema)|Should Be $true
            $positiveAuthority=Join-Path $TestDrive ('path-positive-'+[Convert]::ToHexString([Text.Encoding]::UTF8.GetBytes($allowedPath)))
            [void][IO.Directory]::CreateDirectory((Join-Path $positiveAuthority 'consumer'))
            Write-FixtureJson (Join-Path $positiveAuthority 'consumer/legacy-migration.json') $positive
            {Get-GateManifestEntry $positiveAuthority 'skill-general'}|Should Not Throw
        }
        $schemaCases=@(
            @{Id='ready-prerequisites';Apply={param($m)$e=@($m.repositories|Where-Object{$_.id-eq'skill-general'})[0];$e|Add-Member prerequisites @([pscustomobject]@{id='x';path=$e.files[0].path;requirement='x'})}},
            @{Id='pending-missing-prerequisites';Apply={param($m)(@($m.repositories|Where-Object{$_.id-eq'skill-darktide-translate'})[0]).status='pending-prerequisites'}},
            @{Id='pending-empty-prerequisites';Apply={param($m)$e=@($m.repositories|Where-Object{$_.id-eq'skill-darktide-translate'})[0];$e.status='pending-prerequisites';$e|Add-Member prerequisites @()}},
            @{Id='retired-deferred-status';Apply={param($m)(@($m.repositories|Where-Object{$_.id-eq'skill-darktide-translate'})[0]).status='deferred'}},
            @{Id='prerequisite-glob';Apply={param($m)$e=Set-FixturePendingPrerequisites $m;$e.prerequisites[0].path='tests/*.ps1'}},
            @{Id='scope-glob';Apply={param($m)(@($m.repositories|Where-Object{$_.id-eq'skill-darktide-translate'})[0]).additionalScope=@('skills/*/')}},
            @{Id='scope-dot';Apply={param($m)(@($m.repositories|Where-Object{$_.id-eq'skill-darktide-translate'})[0]).additionalScope=@('skills/./scripts/')}},
            @{Id='scope-dotdot';Apply={param($m)(@($m.repositories|Where-Object{$_.id-eq'skill-darktide-translate'})[0]).additionalScope=@('skills/x/../scripts/')}},
            @{Id='scope-backslash';Apply={param($m)(@($m.repositories|Where-Object{$_.id-eq'skill-darktide-translate'})[0]).additionalScope=@('skills\x\')}},
            @{Id='scope-no-trailing-slash';Apply={param($m)(@($m.repositories|Where-Object{$_.id-eq'skill-darktide-translate'})[0]).additionalScope=@('skills/x')}},
            @{Id='outcome-missing';Apply={param($m)$f=@(@($m.repositories|Where-Object{$_.id-eq'skill-general'})[0].files|Where-Object{$_.disposition-eq'update-tests'})[0];$f.PSObject.Properties.Remove('expectedOutcome')}},
            @{Id='outcome-invalid';Apply={param($m)$f=@(@($m.repositories|Where-Object{$_.id-eq'skill-general'})[0].files|Where-Object{$_.disposition-eq'update-tests'})[0];$f.expectedOutcome='keep'}},
            @{Id='outcome-on-retain';Apply={param($m)$f=@(@($m.repositories|Where-Object{$_.id-eq'skill-general'})[0].files|Where-Object{$_.disposition-eq'retain'})[0];$f|Add-Member expectedOutcome rewrite}}
        )
        $exemptionMutations=@(
            @{Id='missing-file';Apply={param($x)$x.PSObject.Properties.Remove('file')}},
            @{Id='missing-blob';Apply={param($x)$x.PSObject.Properties.Remove('blobOid')}},
            @{Id='missing-line';Apply={param($x)$x.PSObject.Properties.Remove('line')}},
            @{Id='missing-column';Apply={param($x)$x.PSObject.Properties.Remove('column')}},
            @{Id='missing-ordinal';Apply={param($x)$x.PSObject.Properties.Remove('occurrenceOrdinal')}},
            @{Id='missing-target';Apply={param($x)$x.PSObject.Properties.Remove('targetPath')}},
            @{Id='missing-reason';Apply={param($x)$x.PSObject.Properties.Remove('reason')}},
            @{Id='extra-field';Apply={param($x)$x|Add-Member extra blocked}},
            @{Id='blob-short';Apply={param($x)$x.blobOid='f'*39}},
            @{Id='blob-uppercase';Apply={param($x)$x.blobOid='F'*40}},
            @{Id='file-glob';Apply={param($x)$x.file='tests/*.ps1'}},
            @{Id='target-dotdot';Apply={param($x)$x.targetPath='tests/../legacy.ps1'}},
            @{Id='line-zero';Apply={param($x)$x.line=0}},@{Id='line-negative';Apply={param($x)$x.line=-1}},
            @{Id='line-double';Apply={param($x)$x.line=[double]1.5}},@{Id='line-string';Apply={param($x)$x.line='1'}},
            @{Id='line-bool';Apply={param($x)$x.line=$true}},
            @{Id='column-zero';Apply={param($x)$x.column=0}},@{Id='column-negative';Apply={param($x)$x.column=-1}},
            @{Id='column-double';Apply={param($x)$x.column=[double]1.5}},@{Id='column-string';Apply={param($x)$x.column='1'}},
            @{Id='column-bool';Apply={param($x)$x.column=$true}},
            @{Id='ordinal-zero';Apply={param($x)$x.occurrenceOrdinal=0}},
            @{Id='ordinal-negative';Apply={param($x)$x.occurrenceOrdinal=-1}},
            @{Id='ordinal-double';Apply={param($x)$x.occurrenceOrdinal=[double]1.5}},
            @{Id='ordinal-string';Apply={param($x)$x.occurrenceOrdinal='1'}},
            @{Id='ordinal-bool';Apply={param($x)$x.occurrenceOrdinal=$true}},
            @{Id='reason-empty';Apply={param($x)$x.reason=''}},@{Id='reason-null';Apply={param($x)$x.reason=$null}}
        )
        foreach($mutation in $exemptionMutations){
            $schemaCases+=@{Id="exemption-$($mutation.Id)";Apply={param($m)
                    $entry=@($m.repositories|Where-Object{$_.id-eq'skill-general'})[0]
                    $retain=@($entry.files|Where-Object{$_.disposition-eq'retain'})[0]
                    $legacy=@($entry.files|Where-Object{$_.disposition-in@('delete','split','update-tests')})[0]
                    $item=[pscustomobject]@{file=$retain.path;blobOid=('a'*40);line=1;column=1;occurrenceOrdinal=1;targetPath=$legacy.path;reason='fixture'}
                    & $mutation.Apply $item
                    $entry|Add-Member literalReferenceExemptions @($item)
                }.GetNewClosure()}
        }
        @($schemaCases).Count | Should Be 42
        foreach($case in $schemaCases){
            $candidate=Copy-FixtureValue $base
            & $case.Apply $candidate
            (Test-Json -Json ($candidate|ConvertTo-Json -Depth 100) -Schema $schema -ErrorAction SilentlyContinue) | Should Be $false
        }

        $semanticCases=@(
            @{Id='duplicate-prerequisite-id';RepositoryId='skill-darktide-translate';Apply={param($m)$e=Set-FixturePendingPrerequisites $m;$x=Copy-FixtureValue $e.prerequisites[0];$x.path=$e.files[1].path;$e.prerequisites=@($e.prerequisites)+@($x)}},
            @{Id='prerequisite-path-not-in-files';RepositoryId='skill-darktide-translate';Apply={param($m)$e=Set-FixturePendingPrerequisites $m;$e.prerequisites[0].path='tests/not-listed.ps1'}},
            @{Id='duplicate-required-check-path';RepositoryId='skill-general';Apply={param($m)$e=@($m.repositories|Where-Object{$_.id-eq'skill-general'})[0];$x=Copy-FixtureValue $e.requiredRepositoryChecks[0];$x.id='different-id';$e.requiredRepositoryChecks=@($e.requiredRepositoryChecks)+@($x)}},
            @{Id='scope-overlaps-basic-scope';RepositoryId='skill-darktide-translate';Apply={param($m)(@($m.repositories|Where-Object{$_.id-eq'skill-darktide-translate'})[0]).additionalScope=@('scripts/additional/')}},
            @{Id='exemption-file-not-listed';RepositoryId='skill-general';Exemption='file-missing'},
            @{Id='exemption-file-not-retain';RepositoryId='skill-general';Exemption='file-delete'},
            @{Id='exemption-target-not-legacy';RepositoryId='skill-general';Exemption='target-retain'},
            @{Id='exemption-duplicate-tuple';RepositoryId='skill-general';Exemption='duplicate'}
        )
        @($semanticCases).Count | Should Be 8
        foreach($case in $semanticCases){
            $candidate=Copy-FixtureValue $base
            if($null-ne$case.Apply){& $case.Apply $candidate}else{
                $entry=@($candidate.repositories|Where-Object{$_.id-eq$case.RepositoryId})[0]
                $retain=@($entry.files|Where-Object{$_.disposition-eq'retain'})[0]
                $legacy=@($entry.files|Where-Object{$_.disposition-in@('delete','split','update-tests')})[0]
                $item=[pscustomobject]@{file=$retain.path;blobOid=('a'*40);line=1;column=1;occurrenceOrdinal=1;targetPath=$legacy.path;reason='fixture'}
                if($case.Exemption-eq'file-missing'){$item.file='tests/not-listed.ps1'}
                if($case.Exemption-eq'file-delete'){$item.file=$legacy.path}
                if($case.Exemption-eq'target-retain'){$item.targetPath=$retain.path}
                $entry|Add-Member literalReferenceExemptions $(if($case.Exemption-eq'duplicate'){@($item,(Copy-FixtureValue $item))}else{@($item)})
            }
            $authority=Join-Path $TestDrive ("semantic-"+$case.Id)
            [void][IO.Directory]::CreateDirectory((Join-Path $authority 'consumer'))
            Write-FixtureJson (Join-Path $authority 'consumer/legacy-migration.json') $candidate
            {Get-GateManifestEntry $authority $case.RepositoryId}|Should Throw
        }
    }

    # Scenario: The migration manifest preserves portable Darktide regressions while removing authority-owned copies.
    # Purpose: General history, legacy-only tests, the split target, and the pathname-ledger rewrite stay explicit.
    It 'UnitT20_records_the_required_delete_split_and_history_decisions' {
        $manifest = Get-Content -Raw -Encoding UTF8 (Join-Path $script:RepositoryRoot 'consumer/legacy-migration.json') | ConvertFrom-Json
        $text = $manifest | ConvertTo-Json -Depth 30
        $requiredPaths = @(
            'PR12', 'tests/validate-catalog.ps1', 'scripts/Test-CodeCollaborationCatalog.ps1',
            'scripts/Validate.ps1', 'scripts/Get-SourcePin.ps1', 'scripts/Test-Repository.ps1'
        )
        foreach ($required in $requiredPaths) {
            $text | Should Match ([regex]::Escape($required) -replace '\\\.','\.')
        }
        $general = @($manifest.repositories | Where-Object id -eq 'skill-general')[0]
        $driver = @($general.files | Where-Object path -eq 'scripts/Validate.ps1')[0]
        $driver.disposition | Should Be 'delete'
        $driver.reason | Should Match 'historical evidence remains in Git and central authority records'
        $darktide = @($manifest.repositories | Where-Object id -eq 'skill-darktide-translate')[0]
        foreach ($path in @(
                'tests/LocalizationWorkset.Tests.ps1','tests/ModUpdateAutomation.Tests.ps1',
                'tests/Schema15Coordination.Tests.ps1','tests/Schema15SourceAcquisition.Tests.ps1',
                'tests/SkillContract.Tests.ps1','tests/TestSupport.ps1'
            )) {
            $record = @($darktide.files | Where-Object path -eq $path)[0]
            $record.disposition | Should Be 'retain'
            $null -ne $record.PSObject.Properties['expectedOutcome'] | Should Be $false
            $record.reason | Should Match 'Portable|portable'
        }
        $pathSafety = @($darktide.files | Where-Object path -eq 'tests/PathSafetyAst.Tests.ps1')[0]
        $pathSafety.disposition | Should Be 'update-tests'
        $pathSafety.expectedOutcome | Should Be 'rewrite'
        $pathSafety.reason | Should Match 'literal entries for legacy files'
        foreach ($path in @(
                'tests/AtomicValidationOutput.Tests.ps1','tests/BootstrapTransition.Tests.ps1',
                'tests/CanonicalValidation.Tests.ps1','tests/SourcePin.Tests.ps1',
                'tests/StandardV1Conformance.Tests.ps1','tests/Test-Repository.Tests.ps1',
                'tests/ValidationTransition.Tests.ps1'
            )) {
            $record = @($darktide.files | Where-Object path -eq $path)[0]
            $record.disposition | Should Be 'update-tests'
            $record.expectedOutcome | Should Be 'delete'
        }
        $null -ne $darktide.PSObject.Properties['prerequisites'] | Should Be $false
    }

    # Scenario: Synthetic retained files use the supported PowerShell folds, unsafe parameter forms, aliases, and text encodings.
    # Purpose: The closure scanner behavior is proven from Git blobs without copying any consumer repository content.
    It 'InterT22_executes_manifest_closure_golden_vectors' {
        Import-Module (Join-Path $script:RepositoryRoot 'scripts/consumer/ConsumerManifestClosure.psm1') -Force
        $root = Join-Path $TestDrive 'closure-golden'
        [void][IO.Directory]::CreateDirectory((Join-Path $root 'scripts'))
        [void][IO.Directory]::CreateDirectory((Join-Path $root 'docs'))
        [void](Invoke-SourceFixtureGit $root @('init','-q','-b','main'))
        [void](Invoke-SourceFixtureGit $root @('config','user.name','Fixture'))
        [void](Invoke-SourceFixtureGit $root @('config','user.email','fixture@example.test'))
        $legacy = Join-Path $root 'scripts/Legacy.ps1'
        [IO.File]::WriteAllText($legacy, 'param()', [Text.UTF8Encoding]::new($false))
        $powershell = @'
. 'scripts/sub/../Legacy.ps1'
$binary = 'scripts','Legacy.ps1' -join '/'
$unary = -join ('scripts/','Legacy.ps1')
$array = @('scripts','Legacy.ps1') -join '/'
$format = 'scripts/{0}.{1}' -f 'Legacy','ps1'
'scripts/Legacy.ps1' + ';' + ('scripts/' + 'Legacy.ps1')
Copy-Item -Path ([string]$source) -Destination 'scripts/Legacy.ps1'
Copy-Item -Lit $source -Destination 'scripts/Legacy.ps1'
Write-Output 'scripts/Legacy.ps1'
'@
        [IO.File]::WriteAllText(
            (Join-Path $root 'scripts/Retained.ps1'),
            $powershell,
            [Text.UTF8Encoding]::new($false)
        )
        $dynamicCommands = @(
            'Get-Content $dynamic','Test-Path $dynamic','Get-Item $dynamic','Get-ChildItem $dynamic',
            'Resolve-Path $dynamic','Set-Content -Path $dynamic -Value x','Out-File -FilePath $dynamic',
            'Import-PowerShellDataFile $dynamic','Copy-Item $dynamic','Move-Item $dynamic','Import-Module $dynamic',
            'gc $dynamic','cat $dynamic','type $dynamic','gi $dynamic','ls $dynamic','dir $dynamic','gci $dynamic',
            'cp $dynamic','copy $dynamic','mv $dynamic','move $dynamic','ipmo $dynamic',
            '. $dynamic','& $dynamic','[IO.File]::ReadAllText($dynamic)',
            '[IO.Directory]::GetFiles($dynamic)',
            '[System.Management.Automation.Language.Parser]::ParseFile($dynamic,[ref]$null,[ref]$null)'
        )
        [IO.File]::WriteAllText(
            (Join-Path $root 'scripts/dynamic.ps1'),
            ($dynamicCommands -join "`n") + "`n",
            [Text.UTF8Encoding]::new($false)
        )
        [IO.File]::WriteAllText(
            (Join-Path $root 'scripts/reference.py'),
            "path = 'scripts/Legacy.ps1'`n",
            [Text.UTF8Encoding]::new($false)
        )
        [IO.File]::WriteAllText(
            (Join-Path $root 'docs/history.md'),
            "Historical scripts/Legacy.ps1 reference.`n",
            [Text.UTF8Encoding]::new($false)
        )
        [IO.File]::WriteAllBytes(
            (Join-Path $root 'scripts/utf16.ps1'),
            [Text.Encoding]::Unicode.GetPreamble() + [Text.Encoding]::Unicode.GetBytes(". 'scripts/Legacy.ps1'`n")
        )
        [IO.File]::WriteAllBytes((Join-Path $root 'scripts/payload.bin'), [byte[]](0,255,0,254,1,2,3))
        [void](Invoke-SourceFixtureGit $root @('add','.'))
        [void](Invoke-SourceFixtureGit $root @('commit','-q','-m','closure golden'))
        $commit = Get-SourceFixtureGitScalar $root @('rev-parse','HEAD')
        $tree = Get-SourceFixtureGitScalar $root @('rev-parse','HEAD^{tree}')
        $files = @(
            [ordered]@{ path='scripts/Legacy.ps1'
             disposition='delete'
             reason='fixture legacy' },
            [ordered]@{ path='scripts/Retained.ps1'
             disposition='retain'
             reason='fixture retained' },
            [ordered]@{ path='scripts/dynamic.ps1'
             disposition='retain'
             reason='fixture dynamic consumers' },
            [ordered]@{ path='scripts/reference.py'
             disposition='retain'
             reason='fixture retained' },
            [ordered]@{ path='docs/history.md'
             disposition='retain'
             reason='fixture retained' },
            [ordered]@{ path='scripts/utf16.ps1'
             disposition='retain'
             reason='fixture retained' },
            [ordered]@{ path='scripts/payload.bin'
             disposition='retain'
             reason='fixture retained' }
        )
        $retainedOid = Get-SourceFixtureGitScalar $root @('rev-parse','HEAD:scripts/Retained.ps1')
        $lines = $powershell -split "`n"
        $exemptions = @(
            [ordered]@{
                file='scripts/Retained.ps1';blobOid=$retainedOid;line=7
                column=$lines[6].IndexOf('scripts/Legacy.ps1')+1;occurrenceOrdinal=1
                targetPath='scripts/Legacy.ps1';reason='Blocked by cast source operand.'
            },
            [ordered]@{
                file='scripts/Retained.ps1';blobOid=$retainedOid;line=8
                column=$lines[7].IndexOf('scripts/Legacy.ps1')+1;occurrenceOrdinal=1
                targetPath='scripts/Legacy.ps1';reason='Blocked by abbreviated parameter.'
            },
            [ordered]@{
                file='scripts/Retained.ps1';blobOid=$retainedOid;line=9
                column=$lines[8].IndexOf('scripts/Legacy.ps1')+1;occurrenceOrdinal=1
                targetPath='scripts/Legacy.ps1';reason='Message-only literal.'
            }
        )
        $manifest = [ordered]@{ schemaVersion=1
         repositories=@([ordered]@{
                    id='fixture'
                     repository='https://example.test/fixture.git'
                     status='ready'
                    inventoryCommit=$commit
                     inventoryTree=$tree
                     requiredRepositoryChecks=@()
                     files=$files
                      literalReferenceExemptions=$exemptions
                }) }
        $manifestPath = Join-Path $TestDrive 'closure-golden.json'
        Write-FixtureJson $manifestPath $manifest
        $result = Get-ConsumerManifestClosure -RepositoryRoot $root -Commit $commit -Stage inventory `
            -Manifest $manifestPath -RepositoryId fixture -AuthorityRoot $script:RepositoryRoot
        $result.result | Should Be FAILED
        $result.counts.scannedFiles | Should Be 6
        $result.counts.legacyReference | Should Be 11
        $result.counts.parseError | Should Be 0
        $result.counts.templateIntegrity | Should Be 0
        $result.counts.splitSourcePresent | Should Be 0
        $result.counts.updateTestsOutcome | Should Be 0
        $result.counts.staleExemption | Should Be 2
        $result.counts.exemptedReference | Should Be 1
        $result.counts.dynamicReference | Should Be 29
        $result.counts.documentationReference | Should Be 1
        $result.counts.binary | Should Be 1
        @($result.violations | Where-Object file -eq 'scripts/reference.py').Count | Should Be 1
        @($result.violations | Where-Object file -eq 'scripts/utf16.ps1').Count | Should Be 1
        @($result.violations | Where-Object {
                $_.file -eq 'scripts/reference.py' -and $_.kind -eq 'legacy-reference' -and
                $_.line -eq 1 -and $_.column -eq 9 -and $_.occurrenceOrdinal -eq 1
            }).Count | Should Be 1
        @($result.violations | Where-Object {
                $_.file -eq 'scripts/utf16.ps1' -and $_.kind -eq 'legacy-reference' -and
                $_.line -eq 1 -and $_.column -eq 4 -and $_.occurrenceOrdinal -eq 1
            }).Count | Should Be 1
        @($result.violations | Where-Object {
                $_.kind -eq 'stale-exemption' -and $_.file -eq 'scripts/Retained.ps1' -and
                $_.line -eq 7 -and $_.column -eq ($lines[6].IndexOf('scripts/Legacy.ps1') + 1) -and
                $_.occurrenceOrdinal -eq 1 -and $_.targetPath -eq 'scripts/Legacy.ps1'
            }).Count | Should Be 1
        @($result.violations | Where-Object {
                $_.kind -eq 'stale-exemption' -and $_.file -eq 'scripts/Retained.ps1' -and
                $_.line -eq 8 -and $_.column -eq ($lines[7].IndexOf('scripts/Legacy.ps1') + 1) -and
                $_.occurrenceOrdinal -eq 1 -and $_.targetPath -eq 'scripts/Legacy.ps1'
            }).Count | Should Be 1
        $forms = @($result.violations | Where-Object {
                $_.file -eq 'scripts/Retained.ps1' -and $_.kind -eq 'legacy-reference'
            })
        @($forms).Count | Should Be 9
        @($forms | Where-Object { $_.line -eq 1 -and $_.column -eq 4 -and $_.occurrenceOrdinal -eq 1 }).Count | Should Be 1
        @($forms | Where-Object { $_.line -eq 2 -and $_.column -eq 11 -and $_.occurrenceOrdinal -eq 1 }).Count | Should Be 1
        @($forms | Where-Object { $_.line -eq 3 -and $_.column -eq 10 -and $_.occurrenceOrdinal -eq 1 }).Count | Should Be 1
        @($forms | Where-Object { $_.line -eq 4 -and $_.column -eq 10 -and $_.occurrenceOrdinal -eq 1 }).Count | Should Be 1
        @($forms | Where-Object { $_.line -eq 5 -and $_.column -eq 11 -and $_.occurrenceOrdinal -eq 1 }).Count | Should Be 1
        @($forms | Where-Object { $_.line -eq 6 -and $_.column -eq 2 -and $_.occurrenceOrdinal -eq 1 }).Count | Should Be 1
        @($forms | Where-Object { $_.line -eq 6 -and $_.column -eq 1 -and $_.occurrenceOrdinal -eq 2 }).Count | Should Be 1
        @($forms | Where-Object { $_.line -in @(7,8) -and $_.kind -eq 'legacy-reference' }).Count | Should Be 2
        for ($index = 0; $index -lt $dynamicCommands.Count; $index++) {
            $expectedLine = $index + 1
            $expectedColumn = $dynamicCommands[$index].IndexOf('$dynamic') + 1
            @($result.advisories | Where-Object {
                    $_.kind -eq 'dynamic-reference' -and $_.file -eq 'scripts/dynamic.ps1' -and
                    $_.line -eq $expectedLine -and $_.column -eq $expectedColumn -and
                    $_.reference -eq '$dynamic' -and $null -eq $_.targetPath
                }).Count | Should Be 1
        }
        @($result.advisories | Where-Object {
                $_.kind -eq 'dynamic-reference' -and $_.file -eq 'scripts/Retained.ps1' -and
                $_.line -eq 7 -and $_.column -eq 17 -and $_.reference -eq '([string]$source)'
            }).Count | Should Be 1
        @($result.advisories | Where-Object {
                $_.kind -eq 'documentation-reference' -and $_.file -eq 'docs/history.md' -and
                $_.line -eq 1 -and $_.column -eq 12 -and $_.targetPath -eq 'scripts/Legacy.ps1'
            }).Count | Should Be 1
        @($result.advisories | Where-Object {
                $_.kind -eq 'binary' -and $_.file -eq 'scripts/payload.bin' -and
                $null -eq $_.line -and $null -eq $_.column -and $null -eq $_.reference -and $null -eq $_.targetPath
            }).Count | Should Be 1
    }

    # Scenario: Every closure violation and advisory constructor is discovered from production AST and matched to a frozen property shape.
    # Purpose: Field deletion, rename, or an unknown field changes the machine-readable union contract immediately.
    It 'UnitT64_closes_every_manifest_union_property_shape' {
        $expected=[ordered]@{
            'legacy-reference'=@('kind','file','line','column','occurrenceOrdinal','reference','targetPath','targetDisposition')
            'parse-error'=@('kind','file','line','column','message')
            'template-integrity'=@('kind','file','expectedSha256','actualSha256')
            'split-source-present'=@('kind','file')
            'update-tests-outcome'=@('kind','file','expectedOutcome','actual')
            'stale-exemption'=@('kind','file','blobOid','line','column','occurrenceOrdinal','targetPath')
            'dynamic-reference'=@('kind','file','line','column','reference','targetPath')
            'documentation-reference'=@('kind','file','line','column','reference','targetPath')
            'binary'=@('kind','file','line','column','reference','targetPath')
        }
        $moduleText=Get-Content -Raw -LiteralPath (Join-Path $script:RepositoryRoot 'scripts/consumer/ConsumerManifestClosure.psm1')
        $tokens=$null;$errors=$null
        $ast=[Management.Automation.Language.Parser]::ParseInput($moduleText,[ref]$tokens,[ref]$errors)
        @($errors).Count|Should Be 0
        $actual=[ordered]@{}
        foreach($table in @($ast.FindAll({param($node)$node-is[Management.Automation.Language.HashtableAst]},$true))){
            $pairs=@($table.KeyValuePairs)
            $kindPair=@($pairs|Where-Object{[string]$_.Item1.SafeGetValue()-ceq'kind'})
            if($kindPair.Count-ne1){continue}
            $kind=[string]$kindPair[0].Item2.SafeGetValue()
            if($expected.Keys-cnotcontains$kind){continue}
            $properties=@($pairs|ForEach-Object{[string]$_.Item1.SafeGetValue()})
            if($actual.Contains($kind)){(@($actual[$kind])-join',')|Should Be ($properties-join',')}else{$actual[$kind]=$properties}
        }
        (@($actual.Keys|Sort-Object)-join"`n")|Should Be (@($expected.Keys|Sort-Object)-join"`n")
        foreach($kind in $expected.Keys){
            (@($actual[$kind])-join',')|Should Be (@($expected[$kind])-join',')
            foreach($property in $expected[$kind]){
                (@($actual[$kind]|Where-Object{$_-cne$property})-join',')|Should Not Be (@($expected[$kind])-join',')
            }
            (@($actual[$kind])+@('unknown')-join',')|Should Not Be (@($expected[$kind])-join',')
        }
    }

    # Scenario: Each cmdlet and alias row is independently removed from an external copy of the path-consumer tables.
    # Purpose: Every table row has a golden vector that fails when that exact production mapping is deleted.
    It 'InterT24_detects_each_path_consumer_table_deletion_mutation' {
        $consumerOracle = [ordered]@{
            'Get-Content'=@('Path','LiteralPath','FilePath');'Test-Path'=@('Path','LiteralPath','FilePath')
            'Get-Item'=@('Path','LiteralPath','FilePath');'Get-ChildItem'=@('Path','LiteralPath','FilePath')
            'Resolve-Path'=@('Path','LiteralPath','FilePath');'Set-Content'=@('Path','LiteralPath','FilePath')
            'Out-File'=@('Path','LiteralPath','FilePath');'Import-PowerShellDataFile'=@('Path','LiteralPath','FilePath')
            'Copy-Item'=@('Path','LiteralPath','Destination');'Move-Item'=@('Path','LiteralPath','Destination')
            'Import-Module'=@('Name')
        }
        $aliasOracle = [ordered]@{
            gc='Get-Content';cat='Get-Content';type='Get-Content';gi='Get-Item';ls='Get-ChildItem';dir='Get-ChildItem'
            gci='Get-ChildItem';cp='Copy-Item';copy='Copy-Item';mv='Move-Item';move='Move-Item';ipmo='Import-Module'
        }
        $cases = @(
            @{Kind='consumer';Name='Get-Content';Command='Get-Content $dynamic'},
            @{Kind='consumer';Name='Test-Path';Command='Test-Path $dynamic'},
            @{Kind='consumer';Name='Get-Item';Command='Get-Item $dynamic'},
            @{Kind='consumer';Name='Get-ChildItem';Command='Get-ChildItem $dynamic'},
            @{Kind='consumer';Name='Resolve-Path';Command='Resolve-Path $dynamic'},
            @{Kind='consumer';Name='Set-Content';Command='Set-Content -Path $dynamic -Value x'},
            @{Kind='consumer';Name='Out-File';Command='Out-File -FilePath $dynamic'},
            @{Kind='consumer';Name='Import-PowerShellDataFile';Command='Import-PowerShellDataFile $dynamic'},
            @{Kind='consumer';Name='Copy-Item';Command='Copy-Item $dynamic'},
            @{Kind='consumer';Name='Move-Item';Command='Move-Item $dynamic'},
            @{Kind='consumer';Name='Import-Module';Command='Import-Module $dynamic'},
            @{Kind='alias';Name='gc';Command='gc $dynamic'},
            @{Kind='alias';Name='cat';Command='cat $dynamic'},
            @{Kind='alias';Name='type';Command='type $dynamic'},
            @{Kind='alias';Name='gi';Command='gi $dynamic'},
            @{Kind='alias';Name='ls';Command='ls $dynamic'},
            @{Kind='alias';Name='dir';Command='dir $dynamic'},
            @{Kind='alias';Name='gci';Command='gci $dynamic'},
            @{Kind='alias';Name='cp';Command='cp $dynamic'},
            @{Kind='alias';Name='copy';Command='copy $dynamic'},
            @{Kind='alias';Name='mv';Command='mv $dynamic'},
            @{Kind='alias';Name='move';Command='move $dynamic'},
            @{Kind='alias';Name='ipmo';Command='ipmo $dynamic'}
        )
        $modulePath = Join-Path $script:RepositoryRoot 'scripts/consumer/ConsumerManifestClosure.psm1'
        $moduleText = Get-Content -Raw -Encoding UTF8 $modulePath
        $tokens=$null;$parseErrors=$null
        $moduleAst=[Management.Automation.Language.Parser]::ParseFile($modulePath,[ref]$tokens,[ref]$parseErrors)
        @($parseErrors).Count | Should Be 0
        $tableAssignments=@($moduleAst.FindAll({param($node)$node-is[Management.Automation.Language.AssignmentStatementAst]},$true)|
            Where-Object{$_.Left.Extent.Text -in @('$script:ClosureAliases','$script:ClosurePathConsumers')})
        @($tableAssignments).Count | Should Be 2
        $productionTables=@{}
        foreach($assignment in $tableAssignments){
            $table=$assignment.Right.Expression
            $table -is [Management.Automation.Language.HashtableAst] | Should Be $true
            $rows=[ordered]@{}
            foreach($pair in $table.KeyValuePairs){
                $key=[string]$pair.Item1.SafeGetValue()
                $value=$pair.Item2.SafeGetValue()
                $rows[$key]=if($value-is[array]){@($value|ForEach-Object{[string]$_})}else{[string]$value}
            }
            $productionTables[$assignment.Left.Extent.Text]=[pscustomobject]@{Rows=$rows;Ast=$table}
        }
        (@($productionTables['$script:ClosureAliases'].Rows.Keys)-join"`n") | Should Be (@($aliasOracle.Keys)-join"`n")
        (@($productionTables['$script:ClosurePathConsumers'].Rows.Keys)-join"`n") | Should Be (@($consumerOracle.Keys)-join"`n")
        foreach($key in $aliasOracle.Keys){$productionTables['$script:ClosureAliases'].Rows[$key] | Should Be $aliasOracle[$key]}
        foreach($key in $consumerOracle.Keys){
            (@($productionTables['$script:ClosurePathConsumers'].Rows[$key])-join"`n") | Should Be (@($consumerOracle[$key])-join"`n")
        }
        foreach ($case in $cases) {
            $root = Join-Path $TestDrive ("mapping-" + $case.Name)
            [void][IO.Directory]::CreateDirectory((Join-Path $root 'scripts'))
            [void](Invoke-SourceFixtureGit $root @('init','-q','-b','main'))
            [void](Invoke-SourceFixtureGit $root @('config','user.name','Fixture'))
            [void](Invoke-SourceFixtureGit $root @('config','user.email','fixture@example.test'))
            [IO.File]::WriteAllText((Join-Path $root 'scripts/Legacy.ps1'),'param()',[Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText((Join-Path $root 'scripts/Dynamic.ps1'),$case.Command,[Text.UTF8Encoding]::new($false))
            [void](Invoke-SourceFixtureGit $root @('add','.'))
            [void](Invoke-SourceFixtureGit $root @('commit','-q','-m','mapping fixture'))
            $commit = Get-SourceFixtureGitScalar $root @('rev-parse','HEAD')
            $tree = Get-SourceFixtureGitScalar $root @('rev-parse','HEAD^{tree}')
            $manifestPath = Join-Path $TestDrive ("mapping-" + $case.Name + '.json')
            Write-FixtureJson $manifestPath ([ordered]@{schemaVersion=1;repositories=@([ordered]@{
                            id='mapping';repository='https://example.test/mapping.git';status='ready'
                            inventoryCommit=$commit;inventoryTree=$tree;requiredRepositoryChecks=@()
                            files=@(
                                [ordered]@{path='scripts/Legacy.ps1';disposition='delete';reason='legacy'},
                                [ordered]@{path='scripts/Dynamic.ps1';disposition='retain';reason='dynamic'}
                            )
                        })})
            $parameters = @{
                RepositoryRoot=$root;Commit=$commit;Stage='inventory';Manifest=$manifestPath
                RepositoryId='mapping';AuthorityRoot=$script:RepositoryRoot
            }
            $production = Get-ConsumerManifestClosure @parameters
            $production.counts.dynamicReference | Should Be 1

            $tableName=if($case.Kind-eq'alias'){'$script:ClosureAliases'}else{'$script:ClosurePathConsumers'}
            $tableAst=$productionTables[$tableName].Ast
            $pair=@($tableAst.KeyValuePairs|Where-Object{[string]$_.Item1.SafeGetValue()-ceq[string]$case.Name})
            @($pair).Count | Should Be 1
            $startOffset=$pair[0].Item1.Extent.StartOffset
            $endOffset=$pair[0].Item2.Extent.EndOffset
            $mutatedText = $moduleText.Remove($startOffset,$endOffset-$startOffset)
            $mutatedText | Should Not Be $moduleText
            $mutantPath = Join-Path $TestDrive ("ConsumerManifestClosure-mutant-" + $case.Name + '.psm1')
            [IO.File]::WriteAllText($mutantPath, $mutatedText, [Text.UTF8Encoding]::new($false))
            $mutantModule = Import-Module $mutantPath -Force -PassThru
            try {
                $mutant = Get-ConsumerManifestClosure @parameters
                $mutant.counts.dynamicReference | Should Be 0
                $mutant.counts.dynamicReference | Should Not Be $production.counts.dynamicReference
            }
            finally {
                Remove-Module $mutantModule -Force
                Restore-ClosureFixtureModule
            }
        }
    }

    # Scenario: Folded occurrences appear before, between, and after a raw occurrence of the same legacy target.
    # Purpose: Raw/folded pairing follows source provenance so ordinals and occurrence-scoped exemptions stay stable.
    It 'InterT26_pairs_folded_and_raw_occurrences_by_source_provenance' {
        Import-Module (Join-Path $script:RepositoryRoot 'scripts/consumer/ConsumerManifestClosure.psm1') -Force
        $root=Join-Path $TestDrive 'folded-provenance'
        [void][IO.Directory]::CreateDirectory((Join-Path $root 'scripts'))
        [void](Invoke-SourceFixtureGit $root @('init','-q','-b','main'))
        [void](Invoke-SourceFixtureGit $root @('config','user.name','Fixture'))
        [void](Invoke-SourceFixtureGit $root @('config','user.email','fixture@example.test'))
        $foldedFirst="('scripts/' + 'Legacy.ps1') + ';' + 'scripts/Legacy.ps1'"
        $interleaved="('scripts/' + 'Legacy.ps1') + ';' + 'scripts/Legacy.ps1' + ';' + ('scripts/' + 'Legacy.ps1')"
        [IO.File]::WriteAllText((Join-Path $root 'scripts/Legacy.ps1'),'param()',[Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $root 'scripts/FoldedFirst.ps1'),$foldedFirst,[Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $root 'scripts/Exempted.ps1'),$interleaved,[Text.UTF8Encoding]::new($false))
        [void](Invoke-SourceFixtureGit $root @('add','.'))
        [void](Invoke-SourceFixtureGit $root @('commit','-q','-m','fold provenance'))
        $commit=Get-SourceFixtureGitScalar $root @('rev-parse','HEAD')
        $tree=Get-SourceFixtureGitScalar $root @('rev-parse','HEAD^{tree}')
        $exemptedOid=Get-SourceFixtureGitScalar $root @('rev-parse','HEAD:scripts/Exempted.ps1')
        $manifest=[ordered]@{schemaVersion=1;repositories=@([ordered]@{
                    id='folded';repository='https://example.test/folded.git';status='ready'
                    inventoryCommit=$commit;inventoryTree=$tree;requiredRepositoryChecks=@()
                    files=@(
                        [ordered]@{path='scripts/Legacy.ps1';disposition='delete';reason='legacy'},
                        [ordered]@{path='scripts/FoldedFirst.ps1';disposition='retain';reason='pairing'},
                        [ordered]@{path='scripts/Exempted.ps1';disposition='retain';reason='exemptions'}
                    )
                    literalReferenceExemptions=@(
                        [ordered]@{file='scripts/Exempted.ps1';blobOid=$exemptedOid;line=1;column=1;occurrenceOrdinal=1
                            targetPath='scripts/Legacy.ps1';reason='fixture folded occurrence one'},
                        [ordered]@{file='scripts/Exempted.ps1';blobOid=$exemptedOid;line=1;column=1;occurrenceOrdinal=3
                            targetPath='scripts/Legacy.ps1';reason='fixture folded occurrence three'},
                        [ordered]@{file='scripts/Exempted.ps1';blobOid=$exemptedOid;line=1
                            column=($interleaved.IndexOf('scripts/Legacy.ps1')+1);occurrenceOrdinal=1
                            targetPath='scripts/Legacy.ps1';reason='fixture raw occurrence'}
                    )
                })}
        $manifestPath=Join-Path $TestDrive 'folded-provenance.json'
        Write-FixtureJson $manifestPath $manifest
        $result=Get-ConsumerManifestClosure -RepositoryRoot $root -Commit $commit -Stage inventory -Manifest $manifestPath `
            -RepositoryId folded -AuthorityRoot $script:RepositoryRoot
        $result.result | Should Be FAILED
        $result.counts.scannedFiles | Should Be 2
        $result.counts.legacyReference | Should Be 2
        $result.counts.exemptedReference | Should Be 3
        $result.counts.staleExemption | Should Be 0
        $violations=@($result.violations|Where-Object kind -eq 'legacy-reference')
        @($violations).Count | Should Be 2
        @($violations|Where-Object{
                $_.file-eq'scripts/FoldedFirst.ps1'-and$_.line-eq1-and$_.column-eq1-and$_.occurrenceOrdinal-eq1
            }).Count | Should Be 1
        @($violations|Where-Object{
                $_.file-eq'scripts/FoldedFirst.ps1'-and$_.line-eq1-and
                $_.column-eq($foldedFirst.IndexOf('scripts/Legacy.ps1')+1)-and$_.occurrenceOrdinal-eq1
            }).Count | Should Be 1
    }

    # Scenario: Every supported folding operator appears before, after, and around raw occurrences of the same target.
    # Purpose: Unary/binary join, format, expandable strings, Join-Path, Combine, and casts preserve per-character provenance.
    It 'InterT27_preserves_provenance_for_every_supported_fold_operator' {
        Import-Module (Join-Path $script:RepositoryRoot 'scripts/consumer/ConsumerManifestClosure.psm1') -Force
        $root=Join-Path $TestDrive 'folded-operator-provenance'
        [void][IO.Directory]::CreateDirectory((Join-Path $root 'scripts'))
        [void](Invoke-SourceFixtureGit $root @('init','-q','-b','main'))
        [void](Invoke-SourceFixtureGit $root @('config','user.name','Fixture'))
        [void](Invoke-SourceFixtureGit $root @('config','user.email','fixture@example.test'))
        [IO.File]::WriteAllText((Join-Path $root 'scripts/Legacy.ps1'),'param()',[Text.UTF8Encoding]::new($false))
        $operators=[ordered]@{
            unary="(-join @('scripts/','Legacy.ps1'))"
            binary="(@('scripts/','Legacy.ps1') -join '')"
            format="('scripts/{0}' -f 'Legacy.ps1')"
            expandable='"scripts/Legacy.ps1$tail"'
            joinpath="(Join-Path 'scripts' 'Legacy.ps1')"
            combine="[IO.Path]::Combine('scripts','Legacy.ps1')"
            cast="[string]('scripts/'+'Legacy.ps1')"
        }
        foreach($pair in $operators.GetEnumerator()){
            $folded=[string]$pair.Value
            $rows=@(
                "$folded + ';' + 'scripts/Legacy.ps1'",
                "'scripts/Legacy.ps1' + ';' + $folded",
                "$folded + ';' + 'scripts/Legacy.ps1' + ';' + $folded"
            )
            [IO.File]::WriteAllText((Join-Path $root "scripts/$($pair.Key).ps1"),($rows-join"`n")+"`n",[Text.UTF8Encoding]::new($false))
        }
        [void](Invoke-SourceFixtureGit $root @('add','.'))
        [void](Invoke-SourceFixtureGit $root @('commit','-q','-m','all fold provenance'))
        $commit=Get-SourceFixtureGitScalar $root @('rev-parse','HEAD')
        $tree=Get-SourceFixtureGitScalar $root @('rev-parse','HEAD^{tree}')
        $files=@([ordered]@{path='scripts/Legacy.ps1';disposition='delete';reason='legacy'})
        foreach($name in $operators.Keys){$files+=@([ordered]@{path="scripts/$name.ps1";disposition='retain';reason='operator provenance'})}
        $manifestPath=Join-Path $TestDrive 'folded-operator-provenance.json'
        Write-FixtureJson $manifestPath ([ordered]@{schemaVersion=1;repositories=@([ordered]@{
                        id='operators';repository='https://example.test/operators.git';status='ready';inventoryCommit=$commit
                        inventoryTree=$tree;requiredRepositoryChecks=@();files=$files})})
        $result=Get-ConsumerManifestClosure -RepositoryRoot $root -Commit $commit -Stage inventory -Manifest $manifestPath `
            -RepositoryId operators -AuthorityRoot $script:RepositoryRoot
        $result.result|Should Be FAILED
        foreach($name in $operators.Keys){
            $rows=@($result.violations|Where-Object{$_.kind-eq'legacy-reference'-and$_.file-ceq"scripts/$name.ps1"})
            @($rows).Count|Should Be 7
            (@($rows|Group-Object line|Sort-Object Name|ForEach-Object Count)-join',')|Should Be '2,2,3'
        }
        $result.counts.legacyReference|Should Be 49
    }

    # Scenario: Every frozen section 5.6 reference, boundary, exemption, classification, and advisory family has an independent row.
    # Purpose: The closure contract is protected by an exact table-driven oracle rather than an aggregate non-empty assertion.
    It 'InterT28_executes_the_complete_section_5_6_golden_vector_matrix' {
        Import-Module (Join-Path $script:RepositoryRoot 'scripts/consumer/ConsumerManifestClosure.psm1') -Force
        $root=Join-Path $TestDrive 'closure-complete-matrix'
        foreach($directory in @('scripts','config','docs')){[void][IO.Directory]::CreateDirectory((Join-Path $root $directory))}
        [void](Invoke-SourceFixtureGit $root @('init','-q','-b','main'))
        [void](Invoke-SourceFixtureGit $root @('config','user.name','Fixture'))
        [void](Invoke-SourceFixtureGit $root @('config','user.email','fixture@example.test'))
        [IO.File]::WriteAllText((Join-Path $root 'scripts/Legacy.ps1'),'param()',[Text.UTF8Encoding]::new($false))
        $lines=@(
            "Import-Module 'scripts/Legacy.ps1'",
            "& 'scripts/Legacy.ps1'",
            "Get-Content 'scripts/Legacy.ps1'",
            "Test-Path 'scripts/Legacy.ps1'",
            "'scripts/Legacy.ps1' | Should -Exist",
            ". 'scripts\Legacy.ps1'",
            ". './scripts/Legacy.ps1'",
            ". 'SCRIPTS/legacy.PS1'",
            "if(`$false){. 'scripts/Legacy.ps1'}",
            "[IO.Path]::Combine(`$root,'scripts','Legacy.ps1')",
            "foreach(`$item in `$items){Copy-Item `$item 'scripts/Legacy.ps1'}",
            "Assert-True (`$value -match [regex]::Escape('scripts/Legacy.ps1'))",
            "Copy-Item @params -Destination 'scripts/Legacy.ps1'",
            "Invoke-Expression (`$code + ' scripts/Legacy.ps1')",
            "cp `$dynamic 'scripts/Legacy.ps1'",
            "Copy-Item 'scripts/Legacy.ps1' -Destination 'scripts/Legacy.ps1'",
            "& git show HEAD:scripts/Legacy.ps1",
            "Write-Output 'scripts/Legacy.ps1'",
            "'scripts/'+'Legacy.ps1'+';'+'scripts/'+'Legacy.ps1'",
            "'scripts/Legacy.ps1.bak';'myscripts/Legacy.ps1'",
            "`$partial='scripts/'",
            "Join-Path `$root 'scripts' 'Legacy.ps1'",
            "Copy-Item -LiteralPath (Join-Path `$root 'Other.ps1') -Destination 'scripts/Legacy.ps1'",
            'Get-Content $dynamic',
            "Copy-Item -LiteralPath ([string]'fixture.bin') -Destination 'scripts/Legacy.ps1'"
        )
        [IO.File]::WriteAllText((Join-Path $root 'scripts/Matrix.ps1'),($lines-join"`n")+"`n",[Text.UTF8Encoding]::new($false))
        $textFiles=[ordered]@{
            'scripts/check.cs'='var p = "scripts/Legacy.ps1";'
            'scripts/check.lua'='local p = "scripts/Legacy.ps1"'
            'scripts/runner'='scripts/Legacy.ps1'
            'config/check.json'='{"path":"scripts/Legacy.ps1","backup":"scripts/Legacy.ps1.bak"}'
            'config/check.yml'="path: scripts/Legacy.ps1`nbackup: scripts/Legacy.ps1.bak"
            'config/check.yaml'="path: scripts/Legacy.ps1`nbackup: scripts/Legacy.ps1.bak"
            'config/check.toml'="path = `"scripts/Legacy.ps1`"`nbackup = `"scripts/Legacy.ps1.bak`""
            'config/check.ini'="path=scripts/Legacy.ps1`nbackup=scripts/Legacy.ps1.bak"
            'config/check.xml'='<root><path>scripts/Legacy.ps1</path><backup>scripts/Legacy.ps1.bak</backup></root>'
            'docs/history.md'='Historical scripts/Legacy.ps1 only.'
        }
        foreach($pair in $textFiles.GetEnumerator()){
            [IO.File]::WriteAllText((Join-Path $root $pair.Key),[string]$pair.Value,[Text.UTF8Encoding]::new($false))
        }
        [IO.File]::WriteAllBytes((Join-Path $root 'scripts/payload.bin'),[byte[]](0,255,0,254,1,2,3))
        [void](Invoke-SourceFixtureGit $root @('add','.'))
        [void](Invoke-SourceFixtureGit $root @('commit','-q','-m','complete closure matrix'))
        $commit=Get-SourceFixtureGitScalar $root @('rev-parse','HEAD')
        $tree=Get-SourceFixtureGitScalar $root @('rev-parse','HEAD^{tree}')
        $oid=Get-SourceFixtureGitScalar $root @('rev-parse','HEAD:scripts/Matrix.ps1')
        $exemptionRows=@(
            @{Line=13;Column=$lines[12].IndexOf('scripts/Legacy.ps1')+1;Ordinal=1;Reason='splat fail-closed'},
            @{Line=14;Column=$lines[13].IndexOf('scripts/Legacy.ps1')+1;Ordinal=1;Reason='iex fail-closed'},
            @{Line=15;Column=$lines[14].IndexOf('scripts/Legacy.ps1')+1;Ordinal=1;Reason='alias fail-closed'},
            @{Line=16;Column=$lines[15].LastIndexOf('scripts/Legacy.ps1')+1;Ordinal=1;Reason='same-line destination'},
            @{Line=17;Column=$lines[16].IndexOf('scripts/Legacy.ps1')+1;Ordinal=1;Reason='external command argument'},
            @{Line=18;Column=$lines[17].IndexOf('scripts/Legacy.ps1')+1;Ordinal=1;Reason='message-only literal'},
            @{Line=19;Column=1;Ordinal=1;Reason='first folded fixture'},
            @{Line=19;Column=1;Ordinal=2;Reason='second folded fixture'},
            @{Line=23;Column=$lines[22].IndexOf('scripts/Legacy.ps1')+1;Ordinal=1;Reason='partial source fail-closed'}
            @{Line=25;Column=$lines[24].IndexOf('scripts/Legacy.ps1')+1;Ordinal=1;Reason='cast constant source remains certain'}
        )
        $exemptions=@($exemptionRows|ForEach-Object{[ordered]@{file='scripts/Matrix.ps1';blobOid=$oid
                    line=$_.Line;column=$_.Column;occurrenceOrdinal=$_.Ordinal;targetPath='scripts/Legacy.ps1';reason=$_.Reason}})
        $exemptions+=@(
            [ordered]@{file='scripts/Matrix.ps1';blobOid=('f'*40);line=1
                column=$lines[0].IndexOf('scripts/Legacy.ps1')+1;occurrenceOrdinal=1;targetPath='scripts/Legacy.ps1';reason='blob drift fixture'},
            [ordered]@{file='scripts/Matrix.ps1';blobOid=$oid;line=99
                column=$lines[1].IndexOf('scripts/Legacy.ps1')+1;occurrenceOrdinal=1;targetPath='scripts/Legacy.ps1';reason='line drift fixture'}
        )
        $files=@([ordered]@{path='scripts/Legacy.ps1';disposition='delete';reason='legacy'})
        foreach($path in @('scripts/Matrix.ps1')+@($textFiles.Keys)+@('scripts/payload.bin')){
            $files+=@([ordered]@{path=$path;disposition='retain';reason='matrix'})
        }
        $manifestPath=Join-Path $TestDrive 'closure-complete-matrix.json'
        Write-FixtureJson $manifestPath ([ordered]@{schemaVersion=1;repositories=@([ordered]@{
                        id='matrix';repository='https://example.test/matrix.git';status='ready';inventoryCommit=$commit
                        inventoryTree=$tree;requiredRepositoryChecks=@();files=$files;literalReferenceExemptions=$exemptions})})
        $result=Get-ConsumerManifestClosure -RepositoryRoot $root -Commit $commit -Stage inventory `
            -Manifest $manifestPath -RepositoryId matrix -AuthorityRoot $script:RepositoryRoot
        $result.result|Should Be 'FAILED'
        $result.counts.scannedFiles|Should Be 12
        $result.counts.legacyReference|Should Be 26
        if($result.counts.exemptedReference-ne7){
            $details=[ordered]@{counts=$result.counts;violations=@($result.violations);advisories=@($result.advisories)}|ConvertTo-Json -Depth 20 -Compress
            throw "Complete matrix exemption oracle mismatch: $details"
        }
        $result.counts.exemptedReference|Should Be 7
        $result.counts.staleExemption|Should Be 5
        $result.counts.dynamicReference|Should Be 4
        $result.counts.documentationReference|Should Be 1
        $result.counts.binary|Should Be 1
        $expectedPowerShell=@(
            1,2,3,4,5,6,7,8,9,10,11,12,13,15,16,22,23
        )
        $actualPowerShell=@($result.violations|Where-Object{$_.kind-eq'legacy-reference'-and$_.file-eq'scripts/Matrix.ps1'})
        @($actualPowerShell).Count|Should Be 17
        ((@($actualPowerShell.line)|Sort-Object)-join',')|Should Be (($expectedPowerShell|Sort-Object)-join',')
        foreach($violation in $actualPowerShell){
            Assert-ExactObjectShape $violation @('kind','file','line','column','occurrenceOrdinal','reference','targetPath','targetDisposition')
            $violation.targetPath|Should Be 'scripts/Legacy.ps1'
            $violation.occurrenceOrdinal|Should Be 1
            $expectedColumn=if($violation.line-in@(10,22)){1}else{$lines[$violation.line-1].IndexOf('scripts',[StringComparison]::OrdinalIgnoreCase)+1}
            $violation.column|Should Be $expectedColumn
        }
        $expectedTextFiles=@('scripts/check.cs','scripts/check.lua','scripts/runner','config/check.json','config/check.yml',
            'config/check.yaml','config/check.toml','config/check.ini','config/check.xml')
        (@($result.violations|Where-Object kind -eq 'legacy-reference').file|Where-Object{$_-ne'scripts/Matrix.ps1'}|Sort-Object)-join"`n"|Should Be `
            (($expectedTextFiles|Sort-Object)-join"`n")
        $dynamic=@($result.advisories|Where-Object{$_.kind-eq'dynamic-reference'-and$_.file-eq'scripts/Matrix.ps1'})
        (@($dynamic.line)-join',')|Should Be '11,15,23,24'
        foreach($row in $dynamic){
            Assert-ExactObjectShape $row @('kind','file','line','column','reference','targetPath')
            $needle=if($row.line-eq11){'$item'}elseif($row.line-in@(15,24)){'$dynamic'}else{'(Join-Path'}
            $expectedDynamicColumn=if($row.line-eq11){$lines[$row.line-1].LastIndexOf($needle)+1}else{
                $lines[$row.line-1].IndexOf($needle)+1}
            $row.column|Should Be $expectedDynamicColumn
        }
        $documentation=@($result.advisories|Where-Object{$_.kind-eq'documentation-reference'-and$_.file-eq'docs/history.md'})
        @($documentation).Count|Should Be 1
        Assert-ExactObjectShape $documentation[0] @('kind','file','line','column','reference','targetPath')
        $binary=@($result.advisories|Where-Object{$_.kind-eq'binary'-and$_.file-eq'scripts/payload.bin'})
        @($binary).Count|Should Be 1
        Assert-ExactObjectShape $binary[0] @('kind','file','line','column','reference','targetPath')

        $closureModulePath=Join-Path $script:RepositoryRoot 'scripts/consumer/ConsumerManifestClosure.psm1'
        $closureText=Get-Content -Raw -LiteralPath $closureModulePath
        $closureTokens=$null;$closureErrors=$null
        $closureAst=[Management.Automation.Language.Parser]::ParseInput($closureText,[ref]$closureTokens,[ref]$closureErrors)
        @($closureErrors).Count|Should Be 0
        $valueFunction=@($closureAst.FindAll({param($node)$node-is[Management.Automation.Language.FunctionDefinitionAst]-and
                    $node.Name-ceq'ConvertTo-ClosureFoldedValue'},$true))[0]
        $castBranch=@($valueFunction.Body.FindAll({param($node)$node-is[Management.Automation.Language.IfStatementAst]-and
                    $node.Extent.Text.Contains('ConvertExpressionAst',[StringComparison]::Ordinal)},$true))
        @($castBranch).Count|Should Be 1
        $mutantText=$closureText.Remove($castBranch[0].Extent.StartOffset,$castBranch[0].Extent.EndOffset-$castBranch[0].Extent.StartOffset)
        $mutantPath=Join-Path $TestDrive 'ConsumerManifestClosure-mutant-cast.psm1'
        [IO.File]::WriteAllText($mutantPath,$mutantText,[Text.UTF8Encoding]::new($false))
        $mutantModule=Import-Module $mutantPath -Force -PassThru
        try{
            $mutantResult=Get-ConsumerManifestClosure -RepositoryRoot $root -Commit $commit -Stage inventory `
                -Manifest $manifestPath -RepositoryId matrix -AuthorityRoot $script:RepositoryRoot
            $mutantResult.counts.exemptedReference|Should Be 6
            $mutantResult.counts.legacyReference|Should Be 27
            @($mutantResult.violations|Where-Object{$_.kind-eq'legacy-reference'-and$_.file-eq'scripts/Matrix.ps1'-and$_.line-eq25}).Count|Should Be 1
        }finally{Remove-Module $mutantModule -Force;Restore-ClosureFixtureModule}
    }

    # Scenario: Conversion rewrites split and update targets, modifies an exempted blob, and deletes another exempted file.
    # Purpose: Candidate content is rescanned, modified blobs lose exemptions, and removed files do not create stale exemptions.
    It 'InterT29_rechecks_conversion_targets_and_exemption_blob_identity' {
        Import-Module (Join-Path $script:RepositoryRoot 'scripts/consumer/ConsumerManifestClosure.psm1') -Force
        $root=Join-Path $TestDrive 'closure-conversion-reference-matrix'
        foreach($directory in @('scripts','tests')){[void][IO.Directory]::CreateDirectory((Join-Path $root $directory))}
        [void](Invoke-SourceFixtureGit $root @('init','-q','-b','main'))
        [void](Invoke-SourceFixtureGit $root @('config','user.name','Fixture'))
        [void](Invoke-SourceFixtureGit $root @('config','user.email','fixture@example.test'))
        [IO.File]::WriteAllText((Join-Path $root 'scripts/Legacy.ps1'),'param()',[Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $root 'scripts/Split.ps1'),'param()',[Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $root 'tests/Rewrite.Tests.ps1'),'Describe fixture {}',[Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $root 'scripts/Exempt.ps1'),"Write-Output 'scripts/Legacy.ps1'`n",[Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $root 'scripts/Deleted.ps1'),"Write-Output 'scripts/Legacy.ps1'`n",[Text.UTF8Encoding]::new($false))
        [void](Invoke-SourceFixtureGit $root @('add','.'))
        [void](Invoke-SourceFixtureGit $root @('commit','-q','-m','conversion inventory'))
        $inventoryCommit=Get-SourceFixtureGitScalar $root @('rev-parse','HEAD')
        $inventoryTree=Get-SourceFixtureGitScalar $root @('rev-parse','HEAD^{tree}')
        $exemptions=@()
        foreach($file in @('scripts/Exempt.ps1','scripts/Deleted.ps1')){
            $exemptions+=@([ordered]@{file=$file;blobOid=Get-SourceFixtureGitScalar $root @('rev-parse',"HEAD:$file")
                    line=1;column=15;occurrenceOrdinal=1;targetPath='scripts/Legacy.ps1';reason='message fixture'})
        }
        $manifestPath=Join-Path $TestDrive 'closure-conversion-reference-matrix.json'
        Write-FixtureJson $manifestPath ([ordered]@{schemaVersion=1;repositories=@([ordered]@{
                        id='conversion-matrix';repository='https://example.test/conversion.git';status='ready'
                        inventoryCommit=$inventoryCommit;inventoryTree=$inventoryTree;requiredRepositoryChecks=@()
                        files=@(
                            [ordered]@{path='scripts/Legacy.ps1';disposition='delete';reason='legacy'},
                            [ordered]@{path='scripts/Split.ps1';disposition='split';target='scripts/New.ps1';reason='split'},
                            [ordered]@{path='tests/Rewrite.Tests.ps1';disposition='update-tests';expectedOutcome='rewrite';reason='rewrite'},
                            [ordered]@{path='scripts/Exempt.ps1';disposition='retain';reason='exemption'},
                            [ordered]@{path='scripts/Deleted.ps1';disposition='retain';reason='deleted exemption'})
                        literalReferenceExemptions=$exemptions})})
        Remove-Item (Join-Path $root 'scripts/Legacy.ps1'),(Join-Path $root 'scripts/Split.ps1'),(Join-Path $root 'scripts/Deleted.ps1')
        [IO.File]::WriteAllText((Join-Path $root 'scripts/New.ps1'),". 'scripts/Legacy.ps1'`n",[Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $root 'tests/Rewrite.Tests.ps1'),". 'scripts/Legacy.ps1'`n",[Text.UTF8Encoding]::new($false))
        [IO.File]::AppendAllText((Join-Path $root 'scripts/Exempt.ps1'),'# changed',[Text.UTF8Encoding]::new($false))
        [void](Invoke-SourceFixtureGit $root @('add','-A'))
        [void](Invoke-SourceFixtureGit $root @('commit','-q','-m','conversion candidate'))
        $candidateCommit=Get-SourceFixtureGitScalar $root @('rev-parse','HEAD')
        $result=Get-ConsumerManifestClosure -RepositoryRoot $root -Commit $candidateCommit -Stage conversion `
            -InventoryCommit $inventoryCommit -Manifest $manifestPath -RepositoryId conversion-matrix `
            -AuthorityRoot $script:RepositoryRoot
        $result.result|Should Be 'FAILED'
        $result.counts.legacyReference|Should Be 3
        $result.counts.staleExemption|Should Be 0
        $result.counts.splitSourcePresent|Should Be 0
        $result.counts.updateTestsOutcome|Should Be 0
        (@($result.violations|Where-Object kind -eq 'legacy-reference').file|Sort-Object)-join"`n"|Should Be `
            ((@('scripts/Exempt.ps1','scripts/New.ps1','tests/Rewrite.Tests.ps1')|Sort-Object)-join"`n")
    }


    # Scenario: Consumer config has the exact public fields and a safe repository-check declaration.
    # Purpose: Reject extension fields, unsafe general paths, and an omitted complete Pester check at schema/runtime boundaries.
    It 'UnitT35_rejects_invalid_consumer_config_shapes' {
        $schema=Get-Content -Raw -Encoding UTF8 (Join-Path $script:RepositoryRoot 'consumer/schemas/consumer-gate-config-v1.schema.json')
        $valid=[ordered]@{schemaVersion=1
        repositoryId='skill-general'
        sourceRepository='https://github.com/example/skill.git'
        activeSkills=@('general')
        repositoryChecks=@([ordered]@{id='repository-general'
        kind='general'
        path='scripts/Test-Repository.ps1'},[ordered]@{id='repository-pester'
        kind='pester'
        path='tests'})}
        Test-Json -Json ($valid|ConvertTo-Json -Depth 10) -Schema $schema|Should Be $true
        $invalid=Copy-FixtureValue $valid
        $invalid|Add-Member -NotePropertyName extra -NotePropertyValue $true
        Test-Json -Json ($invalid|ConvertTo-Json -Depth 10) -Schema $schema -ErrorAction SilentlyContinue|Should Be $false
        $invalid=Copy-FixtureValue $valid
        $invalid.repositoryChecks=@([pscustomobject]@{id='repository-general'
        kind='general'
        path='../outside.ps1'})
        Test-Json -Json ($invalid|ConvertTo-Json -Depth 10) -Schema $schema -ErrorAction SilentlyContinue|Should Be $false
        foreach ($path in @('scripts/../evil.ps1','tests/../config/evil.ps1','scripts\evil.ps1')) {
            $invalid = Copy-FixtureValue $valid
            $invalid.repositoryChecks[0].path = $path
            Test-Json -Json ($invalid | ConvertTo-Json -Depth 10) -Schema $schema -ErrorAction SilentlyContinue | Should Be $false
        }
    }

    # Scenario: Each ready legacy repository declares a minimal tracked Skill and every exact required repository check.
    # Purpose: Conversion fixtures prove the manifest can drive valid configs while missing or duplicate required checks fail closed.
    It 'UnitT37_accepts_all_five_ready_manifest_configs_and_rejects_required_check_drift' {
        $manifest=Get-Content -Raw -Encoding UTF8 (Join-Path $script:RepositoryRoot 'consumer/legacy-migration.json')|ConvertFrom-Json
        foreach($entry in @($manifest.repositories|Where-Object status -eq ready)){
            $root=Join-Path $TestDrive ("ready-"+[string]$entry.id)
            $skillId='fixture-'+([string]$entry.id-replace'^skill-','')
            $config=New-MinimalConsumerFixture $root $entry $skillId
            $validated=Assert-GateConfig $script:RepositoryRoot $root ([string]$entry.repository)
            @($validated.ActiveSkills)|Should Be @($skillId)
            $config.repositoryChecks=@($config.repositoryChecks|Select-Object -Skip 1)
            Write-FixtureJson (Join-Path $root 'config/consumer-gate.json') $config
            {Assert-GateConfig $script:RepositoryRoot $root ([string]$entry.repository)}|Should Throw
        }
    }

    # Scenario: A declared general check is untracked, is a Tests file, or points at a legacy delete disposition.
    # Purpose: Repository-specific execution remains limited to tracked regular non-test scripts that migration permits.
    It 'UnitT41_rejects_unsafe_general_repository_check_paths_at_runtime' {
        $manifest=Get-Content -Raw -Encoding UTF8 (Join-Path $script:RepositoryRoot 'consumer/legacy-migration.json')|ConvertFrom-Json
        $entry=@($manifest.repositories|Where-Object id -eq 'skill-general')[0]
        $root=Join-Path $TestDrive 'general-path-rules'
        $config=New-MinimalConsumerFixture $root $entry 'fixture-general'
        $untracked=Join-Path $root 'scripts/Untracked.ps1'
        [IO.File]::WriteAllText($untracked,'param()',[Text.UTF8Encoding]::new($false))
        $config.repositoryChecks=@($config.repositoryChecks)+@([pscustomobject]@{id='untracked'
        kind='general'
        path='scripts/Untracked.ps1'})
        Write-FixtureJson (Join-Path $root 'config/consumer-gate.json') $config
        (Get-SourceFixtureFailure {
                Assert-GateConfig $script:RepositoryRoot $root ([string]$entry.repository)
            }) | Should Match 'not a canonical tracked file'
        $config.repositoryChecks=@($config.repositoryChecks|Where-Object id -ne 'untracked')+@([pscustomobject]@{id='test-script'
        kind='general'
        path='tests/Unsafe.Tests.ps1'})
        Write-FixtureJson (Join-Path $root 'config/consumer-gate.json') $config
        (Get-SourceFixtureFailure {Assert-GateConfig $script:RepositoryRoot $root ([string]$entry.repository)})|Should Match 'path is invalid'
        $deletedPath='scripts/Validate.ps1'
        [IO.File]::WriteAllText((Join-Path $root $deletedPath),'param()',[Text.UTF8Encoding]::new($false))
        [void](Invoke-SourceFixtureGit $root @('add',$deletedPath))
        $config.repositoryChecks=@($config.repositoryChecks|Where-Object id -ne 'test-script')+@([pscustomobject]@{id='deleted-reader'
        kind='general'
        path=$deletedPath})
        Write-FixtureJson (Join-Path $root 'config/consumer-gate.json') $config
        (Get-SourceFixtureFailure {Assert-GateConfig $script:RepositoryRoot $root ([string]$entry.repository)})|Should Match 'deleted legacy path'
        foreach ($path in @('scripts/../evil.ps1','tests/../config/evil.ps1','scripts\evil.ps1')) {
            $config.repositoryChecks = @($config.repositoryChecks | Where-Object id -ne 'deleted-reader') + @(
                [pscustomobject]@{ id='unsafe-path'
                 kind='general'
                 path=$path }
            )
            Write-FixtureJson (Join-Path $root 'config/consumer-gate.json') $config
            (Get-SourceFixtureFailure {
                    Assert-GateConfig $script:RepositoryRoot $root ([string]$entry.repository)
                }) | Should Match 'path is invalid'
        }
    }

    # Scenario: Gate Git isolation is asked to reuse an existing path or a redirected WorkRoot.
    # Purpose: Candidate-controlled hooks cannot be planted before the gate invokes Git.
    It 'UnitT43_creates_gate_hooks_only_in_a_new_empty_physical_workroot_directory' {
        $root = Join-Path $TestDrive 'gate-hook-hardening'
        [void][IO.Directory]::CreateDirectory($root)
        $name = 'git-hooks-' + ('d' * 32)
        $created = New-GateGitHooksDirectory $root $name
        @(Get-ChildItem -LiteralPath $created -Force).Count | Should Be 0
        { New-GateGitHooksDirectory $root $name } | Should Throw 'already exists'

    }

    if ($IsWindows) {
        # Scenario: A Windows gate WorkRoot is redirected through a Junction ancestor.
        # Purpose: Register the Windows-only reparse fixture only on Windows.
        It 'UnitT33_rejects_a_windows_junction_gate_workroot_ancestor' {
            $physical = Join-Path $TestDrive 'gate-hook-physical'
            $junction = Join-Path $TestDrive 'gate-hook-junction'
            [void][IO.Directory]::CreateDirectory($physical)
            [void](New-Item -ItemType Junction -Path $junction -Target $physical)
            { New-GateGitHooksDirectory $junction ('git-hooks-' + ('e' * 32)) } | Should Throw 'physical directory'
        }
    }
    else {
        # Scenario: A Unix gate WorkRoot is redirected through a symbolic-link ancestor.
        # Purpose: Exercise the Unix link-redirection fixture without registering a Windows-only item.
        It 'UnitT34_rejects_a_unix_symbolic_link_gate_workroot_ancestor' {
            $physical = Join-Path $TestDrive 'gate-hook-physical'
            $symbolicLink = Join-Path $TestDrive 'gate-hook-symbolic-link'
            [void][IO.Directory]::CreateDirectory($physical)
            [void](New-Item -ItemType SymbolicLink -Path $symbolicLink -Target $physical)
            { New-GateGitHooksDirectory $symbolicLink ('git-hooks-' + ('e' * 32)) } | Should Throw 'physical directory'
        }
    }

    # Scenario: Transition inventory is exact, then its commit, tree, or deferred state changes.
    # Purpose: A stale or deferred migration must stop before any disposition is reused.
    It 'UnitT38_requires_the_exact_transition_commit_and_tree' {
        $root=Join-Path $TestDrive 'transition-base'
        [void][IO.Directory]::CreateDirectory((Join-Path $root 'scripts'))
        [void](Invoke-SourceFixtureGit $root @('init','-q','-b','main'))
        [void](Invoke-SourceFixtureGit $root @('config','user.name','Fixture'))
        [void](Invoke-SourceFixtureGit $root @('config','user.email','fixture@example.test'))
        [IO.File]::WriteAllText((Join-Path $root 'scripts/file.txt'),'fixture')
        [void](Invoke-SourceFixtureGit $root @('add','.'))
        [void](Invoke-SourceFixtureGit $root @('commit','-q','-m','fixture'))
        $commit=Get-SourceFixtureGitScalar $root @('rev-parse','HEAD')
        $tree=Get-SourceFixtureGitScalar $root @('rev-parse','HEAD^{tree}')
        $entry=[pscustomobject]@{status='ready'
        inventoryCommit=$commit
        inventoryTree=$tree
        files=@([pscustomobject]@{path='scripts/file.txt'})}
        Assert-GateTransitionInventory $root $entry $commit $true
        $entry.inventoryTree='f'*40
        {Assert-GateTransitionInventory $root $entry $commit $true}|Should Throw
        $entry.inventoryTree=$tree
        $entry.status='pending-prerequisites'
        {Assert-GateTransitionInventory $root $entry $commit $true}|Should Throw
        $entry.status='ready'
        $entry.files=@($entry.files)+@([pscustomobject]@{path='scripts/extra.txt'})
        {Assert-GateTransitionInventory $root $entry $commit $true}|Should Throw 'inventory tree scope'
        $entry.files=@()
        {Assert-GateTransitionInventory $root $entry $commit $true}|Should Throw 'inventory tree scope'
    }

    # Scenario: A transition conversion runs the complete manifest closure through an injected invoker that returns one non-enumerated byte array.
    # Purpose: Preserve the gate-to-closure byte contract instead of wrapping the byte array in an object array before conversion.
    It 'UnitT39a_runs_transition_manifest_closure_through_the_byte_invoker' {
        $root=Join-Path $TestDrive 'closure-byte-invoker-transition'
        [void][IO.Directory]::CreateDirectory((Join-Path $root 'scripts'))
        [void][IO.Directory]::CreateDirectory((Join-Path $root 'docs'))
        [void](Invoke-SourceFixtureGit $root @('init','-q','-b','main'))
        [void](Invoke-SourceFixtureGit $root @('config','user.name','Fixture'))
        [void](Invoke-SourceFixtureGit $root @('config','user.email','fixture@example.test'))
        [IO.File]::WriteAllText((Join-Path $root 'scripts/Legacy.ps1'),'param()',[Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $root 'README.md'),'fixture',[Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllBytes((Join-Path $root 'docs/empty.md'),[byte[]]::new(0))
        [void](Invoke-SourceFixtureGit $root @('add','.'))
        [void](Invoke-SourceFixtureGit $root @('commit','-q','-m','inventory'))
        $inventoryCommit=Get-SourceFixtureGitScalar $root @('rev-parse','HEAD')
        $inventoryTree=Get-SourceFixtureGitScalar $root @('rev-parse','HEAD^{tree}')
        Remove-Item -LiteralPath (Join-Path $root 'scripts/Legacy.ps1')
        [void](Invoke-SourceFixtureGit $root @('add','-A'))
        [void](Invoke-SourceFixtureGit $root @('commit','-q','-m','conversion'))
        $conversionCommit=Get-SourceFixtureGitScalar $root @('rev-parse','HEAD')
        $manifestPath=Join-Path $TestDrive 'closure-byte-invoker-transition.json'
        Write-FixtureJson $manifestPath ([ordered]@{schemaVersion=1;repositories=@([ordered]@{
                        id='fixture';repository='https://example.test/fixture.git';status='ready'
                        inventoryCommit=$inventoryCommit;inventoryTree=$inventoryTree;requiredRepositoryChecks=@()
                        files=@([ordered]@{path='scripts/Legacy.ps1';disposition='delete';reason='fixture migration'})
                    })})
        $invocations=[Collections.Generic.List[string]]::new()
        $gitBytesCommand=Get-Command Invoke-SourceFixtureGitBytes
        $invoker={param([string]$RepositoryRoot,[string[]]$Arguments,[int[]]$AllowedExitCodes)
            $invocations.Add(($Arguments-join' '))|Out-Null
            & $gitBytesCommand $RepositoryRoot $Arguments
        }.GetNewClosure()
        $result=Get-ConsumerManifestClosure -RepositoryRoot $root -Commit $conversionCommit -Stage conversion `
            -InventoryCommit $inventoryCommit -Manifest $manifestPath -RepositoryId fixture `
            -AuthorityRoot $script:RepositoryRoot -GitByteInvoker $invoker
        $result.result|Should Be 'PASS'
        $invocations.Count|Should BeGreaterThan 0
    }

    # Scenario: A retained 2.13.4 exception set is reduced to three records while every scanner-bound field is re-pinned to active 2.13.6.
    # Purpose: Allow the exact human-approved scanner transition without weakening shrink-only semantics.
    It 'UnitT65_accepts_the_approved_SkillSpector_scanner_transition' {
        $fixture=New-ScannerTransitionFixture 'scanner-transition-valid'
        Assert-GateExceptionSetShrinkOnly $fixture.Root $fixture.Base $fixture.Candidate $script:RepositoryRoot
    }

    # Scenario: A scanner-transition candidate adds a fourth exception.
    # Purpose: Keep transition approval shrink-only and reject additions even when scanner identities are valid.
    It 'UnitT66_blocks_an_added_exception_during_scanner_transition' {
        $fixture=New-ScannerTransitionFixture 'scanner-transition-add' -Mutation {
            param($registry,$baseline,$root)
            $added=Copy-FixtureValue $registry.exceptions[0];$added.exceptionId='added-exception';$added.file='added.ps1'
            $registry.exceptions=@($registry.exceptions)+@($added)
        }
        (Get-SourceFixtureFailure {Assert-GateExceptionSetShrinkOnly $fixture.Root $fixture.Base $fixture.Candidate $script:RepositoryRoot})|Should Match '^BLOCKED\|'
    }

    # Scenario: A retained exception moves to another source line during scanner transition.
    # Purpose: Permit only fingerprint replacement and preserve the exact reviewed location.
    It 'UnitT67_blocks_exception_location_drift_during_scanner_transition' {
        $fixture=New-ScannerTransitionFixture 'scanner-transition-line' -Mutation {param($registry,$baseline,$root) $registry.exceptions[0].startLine++}
        (Get-SourceFixtureFailure {Assert-GateExceptionSetShrinkOnly $fixture.Root $fixture.Base $fixture.Candidate $script:RepositoryRoot})|Should Match '^BLOCKED\|.*fingerprint'
    }

    # Scenario: A retained baseline changes its human-approved reason during scanner transition.
    # Purpose: Keep all non-hash fingerprint fields immutable.
    It 'UnitT68_blocks_baseline_reason_drift_during_scanner_transition' {
        $fixture=New-ScannerTransitionFixture 'scanner-transition-reason' -Mutation {param($registry,$baseline,$root) $baseline.fingerprints[0].reason='changed reason'}
        (Get-SourceFixtureFailure {Assert-GateExceptionSetShrinkOnly $fixture.Root $fixture.Base $fixture.Candidate $script:RepositoryRoot})|Should Match '^BLOCKED\|.*hash'
    }

    # Scenario: The registry scanner source changes together with an otherwise valid version transition.
    # Purpose: Restrict scanner object changes to version and wheelSha256.
    It 'UnitT69_blocks_scanner_source_drift_during_scanner_transition' {
        $fixture=New-ScannerTransitionFixture 'scanner-transition-source' -Mutation {param($registry,$baseline,$root) $registry.scanner.source='changed-source'}
        (Get-SourceFixtureFailure {Assert-GateExceptionSetShrinkOnly $fixture.Root $fixture.Base $fixture.Candidate $script:RepositoryRoot})|Should Match '^BLOCKED\|.*source'
    }

    # Scenario: A candidate targets reviewed but non-active 2.13.0.
    # Purpose: Allow transitions only to the executing authority's active scanner entry.
    It 'UnitT70_blocks_a_scanner_transition_to_a_non_active_version' {
        $fixture=New-ScannerTransitionFixture 'scanner-transition-non-active' -NewVersion '2.13.0' `
            -NewWheel '41e097b4127c0aa0732ad31cc909f8aee0b907d97816c866a55b8e782a6ca6dc'
        (Get-SourceFixtureFailure {Assert-GateExceptionSetShrinkOnly $fixture.Root $fixture.Base $fixture.Candidate $script:RepositoryRoot})|Should Match '^BLOCKED\|'
    }

    # Scenario: The candidate version is active but its wheel digest is not the active approved digest.
    # Purpose: Bind transition permission to the exact reviewed scanner artifact.
    It 'UnitT71_blocks_an_active_scanner_transition_with_the_wrong_wheel' {
        $fixture=New-ScannerTransitionFixture 'scanner-transition-new-wheel' -NewWheel ('f'*64)
        (Get-SourceFixtureFailure {Assert-GateExceptionSetShrinkOnly $fixture.Root $fixture.Base $fixture.Candidate $script:RepositoryRoot})|Should Match '^BLOCKED\|'
    }

    # Scenario: The base registry names a scanner version absent from approved-sources.
    # Purpose: Require the old side of a transition to be a retained reviewed entry.
    It 'UnitT72_blocks_a_scanner_transition_from_an_unknown_old_version' {
        $fixture=New-ScannerTransitionFixture 'scanner-transition-old-unknown' -OldVersion '9.9.9' -OldWheel ('e'*64)
        (Get-SourceFixtureFailure {Assert-GateExceptionSetShrinkOnly $fixture.Root $fixture.Base $fixture.Candidate $script:RepositoryRoot})|Should Match '^BLOCKED\|'
    }

    # Scenario: Fingerprints change while scanner.version remains 2.13.4.
    # Purpose: Preserve the original shrink-only rule outside a real scanner transition.
    It 'UnitT73_blocks_fingerprint_changes_without_a_scanner_version_transition' {
        $fixture=New-ScannerTransitionFixture 'scanner-transition-same-version' -NewVersion '2.13.4' `
            -NewWheel 'c5e7f290897c65018013a6e37022fabdd2ba1aeeb4994b65df2de8b0d536bea0'
        (Get-SourceFixtureFailure {Assert-GateExceptionSetShrinkOnly $fixture.Root $fixture.Base $fixture.Candidate $script:RepositoryRoot})|Should Match '^BLOCKED\|.*modified'
    }

    # Scenario: A candidate baseline declares a scanner_version different from the registry transition target.
    # Purpose: Keep every retained baseline bound to the exact active scanner version.
    It 'UnitT74_blocks_baseline_scanner_version_drift_during_transition' {
        $fixture=New-ScannerTransitionFixture 'scanner-transition-baseline-version' -Mutation {param($registry,$baseline,$root) $baseline.scanner_version='2.13.5'}
        (Get-SourceFixtureFailure {Assert-GateExceptionSetShrinkOnly $fixture.Root $fixture.Base $fixture.Candidate $script:RepositoryRoot})|Should Match '^BLOCKED\|.*scanner_version'
    }

    # Scenario: A candidate exception fingerprint differs from its otherwise retained baseline hash.
    # Purpose: Preserve the registry-to-baseline one-to-one pairing after re-pinning.
    It 'UnitT75_blocks_exception_and_baseline_fingerprint_mismatch' {
        $fixture=New-ScannerTransitionFixture 'scanner-transition-pairing' -Mutation {param($registry,$baseline,$root) $registry.exceptions[0].fingerprint='sha256:'+('f'*64)}
        (Get-SourceFixtureFailure {Assert-GateExceptionSetShrinkOnly $fixture.Root $fixture.Base $fixture.Candidate $script:RepositoryRoot})|Should Match '^BLOCKED\|.*exactly one'
    }

    # Scenario: Legacy callers invoke the three-argument shrink-only function for a version-changing candidate.
    # Purpose: Keep old call behavior fail-closed when no authority can approve the transition.
    It 'UnitT76_keeps_the_legacy_three_argument_gate_fail_closed' {
        $fixture=New-ScannerTransitionFixture 'scanner-transition-no-authority'
        (Get-SourceFixtureFailure {Assert-GateExceptionSetShrinkOnly $fixture.Root $fixture.Base $fixture.Candidate})|Should Match '^BLOCKED\|'
    }

    # Scenario: All three candidate fingerprints are reported once with their exact approved severity, reason and source line.
    # Purpose: Re-derive transition expectations from Git trees and accept complete run-bound evidence with matching severity.
    It 'UnitT77_accepts_three_of_three_run_bound_transition_suppressions_with_matching_severity' {
        $fixture=New-ScannerTransitionFixture 'scanner-transition-evidence-valid'
        $suppressed=Get-ScannerTransitionSuppressedFindings $fixture
        $suppressed.Count|Should Be 3
        Assert-ScannerTransitionEvidenceFixture $fixture $suppressed
    }

    # Scenario: The authority report outputSha256 differs from the hash recomputed from raw stdout and stderr.
    # Purpose: Bind transition evidence to the central output-hash contract rather than the raw event file digest.
    It 'UnitT78_blocks_a_transition_output_hash_mismatch' {
        $fixture=New-ScannerTransitionFixture 'scanner-transition-evidence-output-hash'
        $evidence=New-ScannerTransitionEvidenceFixture $fixture (Get-ScannerTransitionSuppressedFindings $fixture)
        $evidence.Report.sourceValidation.events[0].outputSha256='f'*64
        (Get-SourceFixtureFailure {Assert-GateExceptionScannerTransitionEvidence $script:RepositoryRoot $fixture.Root $fixture.Base `
            $fixture.Candidate $evidence.Report $evidence.Artifacts})|Should Match '^BLOCKED\|.*output hash'
    }

    # Scenario: A policy-validated non-Windows leg reports platform-unavailable and therefore has no suppressedFindings.
    # Purpose: Preserve the approved platform-unavailable path while Windows still supplies scanner suppression evidence.
    It 'UnitT79_accepts_platform_unavailable_transition_evidence_without_suppressions' {
        $fixture=New-ScannerTransitionFixture 'scanner-transition-evidence-platform-unavailable'
        Assert-ScannerTransitionEvidenceFixture $fixture @() 'platform-unavailable'
    }

    # Scenario: The run-bound scanner envelope omits one of three candidate fingerprints.
    # Purpose: Reject any transitioned fingerprint that was not actually produced and used in this run.
    It 'UnitT80_blocks_an_unused_transition_fingerprint' {
        $fixture=New-ScannerTransitionFixture 'scanner-transition-evidence-unused'
        $suppressed=@(Get-ScannerTransitionSuppressedFindings $fixture|Select-Object -First 2)
        (Get-SourceFixtureFailure {Assert-ScannerTransitionEvidenceFixture $fixture $suppressed})|Should Match '^BLOCKED\|.*every candidate baseline fingerprint'
    }

    # Scenario: A run-bound suppressed finding reports a line different from the paired exception startLine.
    # Purpose: Bind new fingerprints to the exact reviewed source location rather than only rule, file, and reason.
    It 'UnitT81_blocks_transition_suppression_line_mismatch' {
        $fixture=New-ScannerTransitionFixture 'scanner-transition-evidence-line'
        $suppressed=Get-ScannerTransitionSuppressedFindings $fixture;$suppressed[0].line++
        (Get-SourceFixtureFailure {Assert-ScannerTransitionEvidenceFixture $fixture $suppressed})|Should Match '^BLOCKED\|.*line'
    }

    # Scenario: The raw event file is modified after its initial digest is captured but before the final comparison.
    # Purpose: Detect a TOCTOU mutation independently from the stdout/stderr output hash.
    It 'UnitT82_blocks_a_raw_event_changed_during_final_comparison' {
        $fixture=New-ScannerTransitionFixture 'scanner-transition-evidence-toctou'
        $evidence=New-ScannerTransitionEvidenceFixture $fixture (Get-ScannerTransitionSuppressedFindings $fixture)
        $global:ScannerTransitionHashCalls=0
        Mock Get-GateSha256 {
            $hashCallCounter=Get-Variable ScannerTransitionHashCalls -Scope Global -ErrorAction SilentlyContinue
            if($null-ne$hashCallCounter){
                $hashCallCounter.Value=[int]$hashCallCounter.Value+1
                if($hashCallCounter.Value-eq2){[IO.File]::AppendAllText($Path," ",[Text.UTF8Encoding]::new($false))}
            }
            (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
        } -ModuleName ConsumerGate
        try{
            (Get-SourceFixtureFailure {Assert-GateExceptionScannerTransitionEvidence $script:RepositoryRoot $fixture.Root $fixture.Base `
                $fixture.Candidate $evidence.Report $evidence.Artifacts})|Should Match '^BLOCKED\|.*changed during final comparison'
        }finally{Remove-Variable ScannerTransitionHashCalls -Scope Global -ErrorAction SilentlyContinue}
    }

    # Scenario: Scanner version, wheel, exception fingerprints, and baseline hashes change while every referenced Skill file stays unchanged.
    # Purpose: Accept the approved scanner transition only when immutable base and candidate trees bind every exception to the same blob.
    It 'UnitT83_accepts_a_transition_with_unchanged_referenced_files' {
        $fixture=New-ScannerTransitionFixture 'scanner-transition-references-unchanged'
        Assert-GateExceptionSetShrinkOnly $fixture.Root $fixture.Base $fixture.Candidate $script:RepositoryRoot
    }

    # Scenario: A scanner transition also changes one byte in a file referenced by a retained exception.
    # Purpose: Prevent a regenerated fingerprint from hiding changed Skill content in the scanner-version transition.
    It 'UnitT84_blocks_a_transition_that_changes_a_referenced_file' {
        $fixture=New-ScannerTransitionFixture 'scanner-transition-reference-changed' -Mutation {
            param($registry,$baseline,$root)
            [IO.File]::AppendAllText((Join-Path $root 'skills/review-bitbucket-pull-request/scripts/Invoke-BitbucketReviewActions.ps1'),'x',`
                [Text.UTF8Encoding]::new($false))
        }
        (Get-SourceFixtureFailure {Assert-GateExceptionSetShrinkOnly $fixture.Root $fixture.Base $fixture.Candidate $script:RepositoryRoot})|`
            Should Match '^BLOCKED\|.*skills/review-bitbucket-pull-request/scripts/Invoke-BitbucketReviewActions\.ps1'
    }

    # Scenario: A scanner transition deletes a file referenced by a retained exception from the candidate tree.
    # Purpose: Require every transition exception target to remain a regular blob in both immutable revisions.
    It 'UnitT85_blocks_a_transition_that_deletes_a_referenced_file' {
        $fixture=New-ScannerTransitionFixture 'scanner-transition-reference-deleted' -Mutation {
            param($registry,$baseline,$root)
            Remove-Item -LiteralPath (Join-Path $root 'skills/review-bitbucket-pull-request/references/bitbucket-cloud-api.md') -Force
        }
        (Get-SourceFixtureFailure {Assert-GateExceptionSetShrinkOnly $fixture.Root $fixture.Base $fixture.Candidate $script:RepositoryRoot})|`
            Should Match '^BLOCKED\|.*skills/review-bitbucket-pull-request/references/bitbucket-cloud-api\.md'
    }

    # Scenario: A retained exception uses a parent-directory segment in both the base and transitioned candidate registries.
    # Purpose: Reject an exception target that could escape skills/<skillId>/ even when all other transition fields are valid.
    It 'UnitT86_blocks_a_transition_with_an_unsafe_exception_file' {
        $fixture=New-ScannerTransitionFixture 'scanner-transition-reference-unsafe' -BaseMutation {
            param($registry,$baseline,$root)
            $exception=@($registry.exceptions|Where-Object skillId -ceq 'review-bitbucket-pull-request')[0]
            $oldFile=[string]$exception.file;$exception.file='../escape.ps1'
            @($baseline.fingerprints|Where-Object file -ceq $oldFile)[0].file='../escape.ps1'
        }
        (Get-SourceFixtureFailure {Assert-GateExceptionSetShrinkOnly $fixture.Root $fixture.Base $fixture.Candidate $script:RepositoryRoot})|`
            Should Match '^BLOCKED\|.*unsafe referenced file'
    }

    # Scenario: A referenced Skill file changes while scanner.version and all exception metadata remain unchanged.
    # Purpose: Keep non-transition shrink-only behavior unchanged by the transition-only blob identity rule.
    It 'UnitT87_preserves_non_transition_behavior_for_referenced_file_changes' {
        $fixture=New-ExceptionFixtureRepository 'scanner-non-transition-reference-changed'
        [IO.File]::AppendAllText((Join-Path $fixture.Root 'skills/review-bitbucket-pull-request/SKILL.md'),'x',`
            [Text.UTF8Encoding]::new($false))
        $candidate=Save-ExceptionFixtureCandidate $fixture.Root 'change referenced file without scanner transition'
        Assert-GateExceptionSetShrinkOnly $fixture.Root $fixture.Base $candidate $script:RepositoryRoot
    }

    # Scenario: A transitioned finding has the same identity and location as its approved exception but reports a higher severity.
    # Purpose: Prevent a LOW approval from suppressing a MEDIUM finding after only its fingerprint and hash are re-pinned.
    It 'UnitT88_blocks_transition_suppression_severity_mismatch' {
        $fixture=New-ScannerTransitionFixture 'scanner-transition-evidence-severity' -BaseMutation {
            param($registry,$baseline,$root)
            @($registry.exceptions|Where-Object skillId -ceq 'review-bitbucket-pull-request')[0].severity='LOW'
        }
        $suppressed=Get-ScannerTransitionSuppressedFindings $fixture
        (Get-SourceFixtureFailure {Assert-ScannerTransitionEvidenceFixture $fixture $suppressed})|Should Match '^BLOCKED\|.*severity'
    }

    # Scenario: Three valid legs were fetched at different official-main tips and one stable binding is then changed.
    # Purpose: Aggregate tolerates normal main advancement while keeping authority, candidate, and event identity closed.
    It 'UnitT40_rejects_missing_duplicate_nonpass_and_mismatched_leg_bindings' {
        $binding = [pscustomobject]@{runId='1234567890abcdef1234567890abcdef'
        candidateRevision=('a'*40)
        headRevision=('b'*40)
        baseRevision=('c'*40)
        commit=('d'*40)
        aiiMainTip=('e'*40)
        triggerEvent='pull_request_target'
        canonicalEvent='pull_request'}
        $work = Join-Path $TestDrive 'aggregate'
         $receipts = Join-Path $work 'receipts'
         [void][IO.Directory]::CreateDirectory($receipts)
        $inventory=[ordered]@{sha256=('1'*64)
        caseDiscoveryCount=2
        caseExecutionCount=2
        testFileInventory=@('tests/a.Tests.ps1')
        containerFileInventory=@('tests/a.Tests.ps1')
        discoveredCaseFileInventory=@('tests/a.Tests.ps1')}
        $tips=@{windows=('1'*40);linux=('2'*40);macos=('3'*40)}
        foreach ($platform in @('windows','linux','macos')) { Write-FixtureJson (Join-Path $receipts "leg-$platform.json") ([ordered]@{schemaVersion=1
        report='consumer-gate-leg-receipt-v1'
        result='PASS'
        platform=$platform
        runId=$binding.runId
        candidateRevision=$binding.candidateRevision
        headRevision=$binding.headRevision
        baseRevision=$binding.baseRevision
        authorityCommit=$binding.commit
        aiiMainTip=$tips[$platform]
        interface='consumer-gate-v1'
        triggerEvent=$binding.triggerEvent
        canonicalEvent=$binding.canonicalEvent
        platformTestInventory=$inventory
        evidenceSha256=('f'*64)}) }
        Invoke-GateAggregate $work $binding
        Remove-Item -LiteralPath (Join-Path $work 'aggregate-receipt.json')
        $changed = Get-Content -Raw (Join-Path $receipts 'leg-linux.json') | ConvertFrom-Json
         $changed.canonicalEvent='push'
         Write-FixtureJson (Join-Path $receipts 'leg-linux.json') $changed
        { Invoke-GateAggregate $work $binding } | Should Throw
        $changed.canonicalEvent='pull_request'
         $changed.result='FAILED'
         Write-FixtureJson (Join-Path $receipts 'leg-linux.json') $changed
        { Invoke-GateAggregate $work $binding } | Should Throw
        $changed.result='PASS'
        $changed.candidateRevision='9'*40
        Write-FixtureJson (Join-Path $receipts 'leg-linux.json') $changed
        { Invoke-GateAggregate $work $binding } | Should Throw
        $changed.candidateRevision=$binding.candidateRevision
        $changed.triggerEvent='push'
        Write-FixtureJson (Join-Path $receipts 'leg-linux.json') $changed
        { Invoke-GateAggregate $work $binding } | Should Throw
        $changed.triggerEvent=$binding.triggerEvent
        $changed.authorityCommit='8'*40
        Write-FixtureJson (Join-Path $receipts 'leg-linux.json') $changed
        { Invoke-GateAggregate $work $binding } | Should Throw 'authorityCommit'
        $changed.authorityCommit=$binding.commit
        $changed.aiiMainTip='invalid-tip'
        Write-FixtureJson (Join-Path $receipts 'leg-linux.json') $changed
        { Invoke-GateAggregate $work $binding } | Should Throw
        $changed.aiiMainTip=$tips.linux
        Write-FixtureJson (Join-Path $receipts 'leg-linux.json') $changed
        $mac=Get-Content -Raw (Join-Path $receipts 'leg-macos.json')|ConvertFrom-Json
        $mac.platform='linux'
        Write-FixtureJson (Join-Path $receipts 'leg-macos.json') $mac
        { Invoke-GateAggregate $work $binding } | Should Throw
        Remove-Item -LiteralPath (Join-Path $receipts 'leg-macos.json')
         { Invoke-GateAggregate $work $binding } | Should Throw
    }

    # Scenario: A platform reports zero, partial, or duplicate Pester case identity inventories.
    # Purpose: Leg receipts cannot claim PASS unless complete discovery and execution identity agree.
    It 'UnitT42_rejects_incomplete_or_ambiguous_platform_test_inventory' {
        $valid=[pscustomobject]@{sha256=('1'*64)
        caseDiscoveryCount=2
        caseExecutionCount=2
        testFileInventory=@('tests/a.Tests.ps1')
        containerFileInventory=@('tests/a.Tests.ps1')
        discoveredCaseFileInventory=@('tests/a.Tests.ps1')}
        Assert-GatePlatformTestInventory $valid
        $invalid=Copy-FixtureValue $valid
        $invalid.caseExecutionCount=1
        (Get-SourceFixtureFailure {Assert-GatePlatformTestInventory $invalid})|Should Match 'counts are invalid'
        $invalid=Copy-FixtureValue $valid
        $invalid.testFileInventory=@('tests/a.Tests.ps1','tests/a.Tests.ps1')
        (Get-SourceFixtureFailure {Assert-GatePlatformTestInventory $invalid})|Should Match 'testFileInventory'
        $invalid=Copy-FixtureValue $valid
        $invalid.caseDiscoveryCount=0
        $invalid.caseExecutionCount=0
        (Get-SourceFixtureFailure {Assert-GatePlatformTestInventory $invalid})|Should Match 'counts are invalid'
        foreach($value in @('2',[double]2,$true)){
            $invalid=Copy-FixtureValue $valid
            $invalid.caseDiscoveryCount=$value
            $invalid.caseExecutionCount=$value
            (Get-SourceFixtureFailure {Assert-GatePlatformTestInventory $invalid})|Should Match 'counts are invalid'
        }
        foreach($value in @([int]::MaxValue,[long]::MaxValue)){
            $boundary=Copy-FixtureValue $valid
            $boundary.caseDiscoveryCount=$value
            $boundary.caseExecutionCount=$value
            Assert-GatePlatformTestInventory $boundary
        }
        $gateAst=(Get-Module ConsumerGate).ExportedFunctions['Write-GateLegReceipt'].ScriptBlock.Ast
        @($gateAst.FindAll({param($node)$node-is[Management.Automation.Language.ConvertExpressionAst]-and
                    $node.Type.TypeName.FullName-eq'int'},$true)).Count | Should Be 0
        @($gateAst.FindAll({param($node)$node-is[Management.Automation.Language.ConvertExpressionAst]-and
                    $node.Type.TypeName.FullName-eq'long'},$true)).Count | Should Be 2
        $ledgerKeys=@('schemaVersion','report','coreRunId','candidateSnapshotIdentity','candidateSnapshotSha256','pesterModule',
            'runPath','runScope','testFileInventory','containerFileInventory','discoveredCaseFileInventory','caseDiscoveryCount',
            'caseExecutionCount','containerCount','failedBlockCount','failedContainerCount','terminalStatus','reportedCounts',
            'shardIdentity','shardCaseIdentities','shardUnion','discoveryCases','executionCases','complete','errors')|Sort-Object
        foreach($source in @(
                @{Path=(Join-Path $script:RepositoryRoot 'scripts/consumer/Invoke-ConsumerRepositoryCheck.ps1');Variable='ledger'},
                @{Path=(Join-Path $script:RepositoryRoot 'tests/fixtures/consumer-gate-validation-runner-fixture.ps1');Variable='caseInventory'}
            )){
            $tokens=$null;$errors=$null
            $ast=[Management.Automation.Language.Parser]::ParseFile($source.Path,[ref]$tokens,[ref]$errors)
            @($errors).Count|Should Be 0
            $assignment=@($ast.FindAll({param($node)$node-is[Management.Automation.Language.AssignmentStatementAst]-and
                        $node.Left.Extent.Text-ceq("`$"+$source.Variable)},$true))
            @($assignment).Count|Should Be 1
            $hashtable=$assignment[0].Right.Expression.Child
            $hashtable|Should BeOfType ([Management.Automation.Language.HashtableAst])
            @($hashtable.KeyValuePairs|ForEach-Object{$_.Item1.Extent.Text.Trim([char[]]@("'",'"'))}|Sort-Object)|Should Be $ledgerKeys
        }
    }

    # Scenario: Two required general checks run in order even when the first child calls exit, and the second child can fail.
    # Purpose: A candidate check cannot terminate the trusted wrapper before every required general check has executed.
    It 'UnitT44_runs_each_general_check_in_an_independent_verified_powershell_process' {
        $candidate=Join-Path $TestDrive 'general-check-processes'
        [void][IO.Directory]::CreateDirectory((Join-Path $candidate 'config'))
        [void][IO.Directory]::CreateDirectory((Join-Path $candidate 'scripts'))
        $marker=Join-Path $candidate 'second-check-ran.txt'
        [IO.File]::WriteAllText((Join-Path $candidate 'scripts/first.ps1'),"exit 0`n",[Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $candidate 'scripts/second.ps1'),
            "[IO.File]::WriteAllText('$($marker.Replace("'","''"))','ran'); exit 0`n",[Text.UTF8Encoding]::new($false))
        Write-FixtureJson (Join-Path $candidate 'config/consumer-gate.json') ([ordered]@{
                schemaVersion=1;repositoryId='fixture';sourceRepository='https://example.test/fixture.git'
                activeSkills=@('fixture');repositoryChecks=@(
                    [ordered]@{id='first';kind='general';path='scripts/first.ps1'},
                    [ordered]@{id='second';kind='general';path='scripts/second.ps1'}
                )
            })
        $trusted=Join-Path $script:RepositoryRoot 'scripts/consumer/Invoke-ConsumerRepositoryCheck.ps1'
        function Invoke-GeneralFixture {
            $start=[Diagnostics.ProcessStartInfo]::new()
            $start.FileName=(Get-Process -Id $PID).Path
            $start.WorkingDirectory=$candidate
            $start.UseShellExecute=$false
            $start.RedirectStandardOutput=$true
            $start.RedirectStandardError=$true
            foreach($argument in @('-NoProfile','-NonInteractive','-File',$trusted,'-Mode','general')){[void]$start.ArgumentList.Add($argument)}
            $start.Environment['STANDARD_VALIDATION_CORE_RUN_ID']='fixture-run'
            $start.Environment['STANDARD_VALIDATION_CORE_CHECK_ID']='repository-general'
            $start.Environment['STANDARD_VALIDATION_CORE_SKILLS']='fixture'
            $process=[Diagnostics.Process]::new()
            try{$process.StartInfo=$start;[void]$process.Start();$stdout=$process.StandardOutput.ReadToEndAsync();$stderr=$process.StandardError.ReadToEndAsync()
                $process.WaitForExit();[pscustomobject]@{ExitCode=$process.ExitCode;Output=$stdout.Result;Error=$stderr.Result}}
            finally{$process.Dispose()}
        }
        $success=Invoke-GeneralFixture
        $success.ExitCode | Should Be 0
        (Test-Path -LiteralPath $marker -PathType Leaf) | Should Be $true
        Remove-Item -LiteralPath $marker
        [IO.File]::WriteAllText((Join-Path $candidate 'scripts/second.ps1'),"exit 7`n",[Text.UTF8Encoding]::new($false))
        $failure=Invoke-GeneralFixture
        $failure.ExitCode | Should Be 1
        $failure.Error | Should Match 'failed with exit code 7'
    }

    # Scenario: A Linux repository check creates and commits a fixture repository through the production owned-process boundary.
    # Purpose: Git automatic maintenance must not detach an unattributed adopted child after the check exits.
    # Register only on the native host; keep this file's Core CI skip count at zero.
    if($IsLinux){
        It 'InterT45_disables_detached_git_maintenance_in_the_owned_repository_check' {
            $candidate=Join-Path $TestDrive 'git-maintenance-check'
            foreach($directory in @((Join-Path $candidate 'config'),(Join-Path $candidate 'scripts'))){
                [void][IO.Directory]::CreateDirectory($directory)
            }
            $check=@'
param([string]$RepositoryRoot)
$ErrorActionPreference='Stop'
$fixture=Join-Path $RepositoryRoot 'fixture-repo'
& git init -q -b main $fixture
& git -C $fixture config user.name Fixture
& git -C $fixture config user.email fixture@example.test
& git -C $fixture config maintenance.auto true
& git -C $fixture config maintenance.autoDetach true
& git -C $fixture config gc.autoDetach true
$effectiveMaintenanceAuto=& git -C $fixture config --get maintenance.auto
if($LASTEXITCODE-ne0-or$effectiveMaintenanceAuto-cne'false'){throw 'Effective maintenance.auto must be false.'}
$effectiveGcAutoDetach=& git -C $fixture config --get gc.autoDetach
if($LASTEXITCODE-ne0-or$effectiveGcAutoDetach-cne'false'){throw 'Effective gc.autoDetach must be false.'}
[IO.File]::WriteAllText((Join-Path $fixture 'README.md'),'fixture',[Text.UTF8Encoding]::new($false))
& git -C $fixture add README.md
& git -C $fixture commit -q -m fixture
if($LASTEXITCODE-ne0){throw 'Fixture git commit failed.'}
'@
            [IO.File]::WriteAllText((Join-Path $candidate 'scripts/check.ps1'),$check,[Text.UTF8Encoding]::new($false))
            Write-FixtureJson (Join-Path $candidate 'config/consumer-gate.json') ([ordered]@{
                    schemaVersion=1;repositoryId='fixture';sourceRepository='https://example.test/fixture.git'
                    activeSkills=@('fixture');repositoryChecks=@([ordered]@{id='general';kind='general';path='scripts/check.ps1'})
                })
            $runner=Join-Path $script:RepositoryRoot 'scripts/Invoke-StandardValidation.ps1'
            . $runner -CandidateRoot $candidate -AdapterPath (Join-Path $candidate 'unused-adapter.json') `
                -ArtifactsRoot (Join-Path $candidate 'unused-artifacts') -SourceRepository 'https://example.test/fixture.git' `
                -SourceRevision ('a'*40) -BaseRevision ('b'*40) -DefineFunctionsOnly
            $result=Invoke-StandardValidationProcess `
                -Command (Join-Path $script:RepositoryRoot 'scripts/consumer/Invoke-ConsumerRepositoryCheck.ps1') `
                -Arguments @('-Mode','general') -WorkingDirectory $candidate -TimeoutSeconds 30 -Environment @{
                    STANDARD_VALIDATION_CORE_RUN_ID='fixture-run'
                    STANDARD_VALIDATION_CORE_CHECK_ID='repository-general'
                    STANDARD_VALIDATION_CORE_SKILLS='fixture'
                }
            $result.exitCode | Should Be 0
            $result.cleanedUp | Should Be $true
            (@($result.processOwnership.cleanup.Uncertainty)-join"`n") | Should Not Match 'unattributed-adopted-child'
        }
    }

    # Scenario: The trusted repository check is invoked by pwsh -File with valid and malformed native parameter tokens.
    # Purpose: Use the normal non-positional parameter binder and fail closed on unknown, duplicate, positional, or invalid values.
    It 'UnitT45_binds_repository_check_parameters_with_the_native_file_contract' {
        $candidate=Join-Path $TestDrive 'repository-check-arguments'
        [void][IO.Directory]::CreateDirectory((Join-Path $candidate 'config'))
        [void][IO.Directory]::CreateDirectory((Join-Path $candidate 'scripts'))
        [IO.File]::WriteAllText((Join-Path $candidate 'scripts/check.ps1'),"exit 0`n",[Text.UTF8Encoding]::new($false))
        Write-FixtureJson (Join-Path $candidate 'config/consumer-gate.json') ([ordered]@{
                schemaVersion=1;repositoryId='fixture';sourceRepository='https://example.test/fixture.git'
                activeSkills=@('fixture');repositoryChecks=@([ordered]@{id='general';kind='general';path='scripts/check.ps1'})
            })
        $trusted=Join-Path $script:RepositoryRoot 'scripts/consumer/Invoke-ConsumerRepositoryCheck.ps1'
        function Invoke-ArgumentFixture([string[]]$Tokens) {
            $start=[Diagnostics.ProcessStartInfo]::new()
            $start.FileName=(Get-Process -Id $PID).Path
            $start.WorkingDirectory=$candidate
            $start.UseShellExecute=$false
            $start.RedirectStandardOutput=$true
            $start.RedirectStandardError=$true
            foreach($argument in @('-NoProfile','-NonInteractive','-File',$trusted)+$Tokens){[void]$start.ArgumentList.Add($argument)}
            $start.Environment['STANDARD_VALIDATION_CORE_RUN_ID']='fixture-run'
            $start.Environment['STANDARD_VALIDATION_CORE_CHECK_ID']='repository-general'
            $start.Environment['STANDARD_VALIDATION_CORE_SKILLS']='fixture'
            $process=[Diagnostics.Process]::new()
            try{$process.StartInfo=$start;[void]$process.Start();$stdout=$process.StandardOutput.ReadToEndAsync();$stderr=$process.StandardError.ReadToEndAsync()
                $process.WaitForExit();[pscustomobject]@{ExitCode=$process.ExitCode;Output=$stdout.Result;Error=$stderr.Result}}
            finally{$process.Dispose()}
        }
        $validHash='a'*64
        $cases=@(
            [pscustomobject]@{Name='general';Tokens=@('-Mode','general');Exit=0},
            [pscustomobject]@{Name='case-insensitive';Tokens=@('-mOdE','GENERAL');Exit=0},
            [pscustomobject]@{Name='general-with-pester-values';Tokens=@('-Mode','general','-PesterReceiptSha256',$validHash,
                    '-PesterManifestSha256',$validHash,'-PesterVersion','6.2.0');Exit=0},
            [pscustomobject]@{Name='unknown';Tokens=@('-Unknown','value','-Mode','general');Exit=1},
            [pscustomobject]@{Name='duplicate';Tokens=@('-Mode','general','-Mode','general');Exit=1},
            [pscustomobject]@{Name='missing-value';Tokens=@('-Mode');Exit=1},
            [pscustomobject]@{Name='position';Tokens=@('general');Exit=1},
            [pscustomobject]@{Name='missing-mode';Tokens=@('-PesterVersion','6.2.0');Exit=1},
            [pscustomobject]@{Name='invalid-mode';Tokens=@('-Mode','other');Exit=1},
            [pscustomobject]@{Name='unbound-worker';Tokens=@('-Mode','pester-file','-PesterReceiptSha256',$validHash,
                    '-PesterManifestSha256',$validHash,'-PesterVersion','6.2.0');Exit=1},
            [pscustomobject]@{Name='invalid-receipt-hash';Tokens=@('-Mode','general','-PesterReceiptSha256',('A'*64));Exit=1},
            [pscustomobject]@{Name='invalid-manifest-hash';Tokens=@('-Mode','general','-PesterManifestSha256','abc');Exit=1},
            [pscustomobject]@{Name='invalid-version';Tokens=@('-Mode','general','-PesterVersion','6.2');Exit=1},
            [pscustomobject]@{Name='pester-missing-receipt';Tokens=@('-Mode','pester','-PesterManifestSha256',$validHash,'-PesterVersion','6.2.0');Exit=1},
            [pscustomobject]@{Name='pester-missing-manifest';Tokens=@('-Mode','pester','-PesterReceiptSha256',$validHash,'-PesterVersion','6.2.0');Exit=1},
            [pscustomobject]@{Name='pester-missing-version';Tokens=@('-Mode','pester','-PesterReceiptSha256',$validHash,'-PesterManifestSha256',$validHash);Exit=1}
        )
        foreach($case in $cases){
            $result=Invoke-ArgumentFixture $case.Tokens
            if($result.ExitCode-ne$case.Exit){throw "$($case.Name) expected $($case.Exit), got $($result.ExitCode): $($result.Error)"}
            $result.ExitCode|Should Be $case.Exit
            if($case.Name-ceq'unbound-worker'){$result.Error|Should Match 'Pester worker is not bound by its coordinator'}
        }
        $source=Get-Content -Raw -Encoding UTF8 $trusted;$tokens=$null;$errors=$null
        $ast=[Management.Automation.Language.Parser]::ParseInput($source,[ref]$tokens,[ref]$errors)
        @($errors).Count|Should Be 0
        $ast.ParamBlock|Should Not BeNullOrEmpty
        $ast.ParamBlock.Attributes.Extent.Text|Should Match 'CmdletBinding\(PositionalBinding=\$false\)'
        @($ast.ParamBlock.Parameters|ForEach-Object{$_.Name.VariablePath.UserPath})|Should Be @('Mode','PesterReceiptSha256','PesterManifestSha256','PesterVersion')
        @($ast.ScriptRequirements.RequiredModules).Count|Should Be 0
    }

    # Scenario: A normal general check binds the same optional Pester hashes with historical and policy-approved versions.
    # Purpose: Diagnose the native version gate without importing or executing any Pester payload or altering validation.
    It 'InterT45_allows_policy_version_<version>_through_native_binding' -TestCases @(@{version='6.2.0'},@{version='6.3.0'},@{version='6.3.1';expected=1},@{version='6.3';expected=1},@{version='v6.3.0';expected=1},@{version='empty';expected=1;emptyVersion=$true}) {
        param($version,$expected=0,$emptyVersion=$false)
        # Given: Mode=general officially accepts well-formed optional Pester bindings and never loads a module.
        $candidate=Join-Path $TestDrive ('normal-binding-'+$version)
        [void][IO.Directory]::CreateDirectory((Join-Path $candidate 'config'))
        [void][IO.Directory]::CreateDirectory((Join-Path $candidate 'scripts'))
        [IO.File]::WriteAllText((Join-Path $candidate 'scripts/check.ps1'),"exit 0`n",[Text.UTF8Encoding]::new($false))
        Write-FixtureJson (Join-Path $candidate 'config/consumer-gate.json') ([ordered]@{schemaVersion=1;repositoryId='fixture';sourceRepository='https://example.test/fixture.git';activeSkills=@('fixture');repositoryChecks=@(@{id='general';kind='general';path='scripts/check.ps1'})})
        $receiptHash=(Get-FileHash (Join-Path $candidate 'config/consumer-gate.json') -Algorithm SHA256).Hash.ToLowerInvariant()
        $manifestHash=(Get-FileHash (Join-Path $candidate 'scripts/check.ps1') -Algorithm SHA256).Hash.ToLowerInvariant()
        $root=if($env:SYP827_FIX1_EVIDENCE_ROOT){$env:SYP827_FIX1_EVIDENCE_ROOT}else{Join-Path $TestDrive 'fix1-observations'}
        $out=Join-Path $root ('native-binding-'+$version);[void][IO.Directory]::CreateDirectory($out)
        Copy-Item -LiteralPath $candidate -Destination (Join-Path $out 'candidate-before-execution') -Recurse
        $start=[Diagnostics.ProcessStartInfo]::new();$start.FileName=(Get-Process -Id $PID).Path
        $start.WorkingDirectory=$candidate;$start.UseShellExecute=$false;$start.RedirectStandardOutput=$true;$start.RedirectStandardError=$true
        foreach($arg in @('-NoProfile','-NonInteractive','-File',(Join-Path $script:RepositoryRoot 'scripts/consumer/Invoke-ConsumerRepositoryCheck.ps1'),'-Mode','general','-PesterReceiptSha256',$receiptHash,'-PesterManifestSha256',$manifestHash,'-PesterVersion',$(if($emptyVersion){''}else{$version}))){[void]$start.ArgumentList.Add($arg)}
        $start.Environment['STANDARD_VALIDATION_CORE_RUN_ID']='fixture-run'
        $start.Environment['STANDARD_VALIDATION_CORE_CHECK_ID']='repository-general'
        $start.Environment['STANDARD_VALIDATION_CORE_SKILLS']='fixture'
        [ordered]@{at=[DateTimeOffset]::UtcNow.ToString('o');synthetic=$true;version=$version;command=@($start.ArgumentList);scope='normal general/native binding; no receipt verification or Pester module execution';receiptHash=$receiptHash;manifestHash=$manifestHash}|ConvertTo-Json -Depth 5|Set-Content (Join-Path $out 'fixture-before-execution.json')
        $process=[Diagnostics.Process]::new();$process.StartInfo=$start
        try{[void]$process.Start();$stdout=$process.StandardOutput.ReadToEndAsync();$stderr=$process.StandardError.ReadToEndAsync();$process.WaitForExit();$result=[ordered]@{exit=$process.ExitCode;stdout=$stdout.Result;stderr=$stderr.Result}}
        finally{$process.Dispose()}
        $result|ConvertTo-Json -Depth 4|Set-Content (Join-Path $out 'result.json')
        [IO.File]::WriteAllText((Join-Path $out 'stdout.raw'),$result.stdout,[Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $out 'stderr.raw'),$result.stderr,[Text.UTF8Encoding]::new($false))
        # When / Then: this is a version-gate diagnostic, not proof of either protected entry or closure validation.
        if($expected-eq1){$result.exit|Should Be 1;$result.stderr|Should Match 'Repository check PesterVersion';return}
        if($result.exit-ne0){throw "Normal native binding version $version expected exit 0, got $($result.exit): $($result.stderr)"}
        $result.exit|Should Be 0
    }

    # Scenario: Exact 6.2/6.3 module interfaces expand the same ordinary, parent and child data names.
    # Purpose: Preserve case identity and fail closed without running either real Pester package.
    It 'UnitT47_expands_exact_discovery_<version>_<condition>' -TestCases @(
        @{version='6.2.0';condition='plain'},@{version='6.3.0';condition='plain'},
        @{version='6.2.0';condition='parent-child'},@{version='6.3.0';condition='parent-child'},
        @{version='6.2.0';condition='same-name-distinct-offset'},@{version='6.3.0';condition='same-name-distinct-offset'},
        @{version='6.2.0';condition='child-priority'},@{version='6.3.0';condition='child-priority'},
        @{version='6.2.0';condition='child-parent'},@{version='6.3.0';condition='child-parent'},
        @{version='6.2.0';condition='multi-row'},@{version='6.3.0';condition='multi-row'},
        @{version='6.2.0';condition='missing-key'},@{version='6.3.0';condition='missing-key'},
        @{version='6.2.0';condition='null-data'},@{version='6.3.0';condition='null-data'},
        @{version='6.2.0';condition='module-mismatch'},@{version='6.3.0';condition='module-mismatch'},
        @{version='6.2.0';condition='missing-api'},@{version='6.3.0';condition='missing-api'}
    ) {
        param($version,$condition)
        # Given: This child owns the synthetic API model. It is not a downloaded Pester module.
        $parent=Join-Path $TestDrive ('discovery-'+$version+'-'+$condition)
        $module=Join-Path $parent 'Pester';[void][IO.Directory]::CreateDirectory($module)
        $child=Join-Path $parent 'probe.ps1'
        [IO.File]::WriteAllText($child,@'
param($Check,$ModuleRoot,$Version,$Condition,$Output)
$ErrorActionPreference='Stop'
Add-Type @"
namespace Pester {
 public class Block { public bool IsRoot; public object Data; public string GroupId; public string Name; public string ExpandedPath; public Block Parent; public object ScriptBlock; }
 public class Test { public string Result="NotRun"; public object Data; public string GroupId; public string Name; public string ExpandedPath; public Block Block; public object ScriptBlock; }
}
"@
$tokens=$null;$errors=$null
$ast=[Management.Automation.Language.Parser]::ParseFile($Check,[ref]$tokens,[ref]$errors)
$fn=@($ast.EndBlock.Statements|Where-Object{$_-is[Management.Automation.Language.FunctionDefinitionAst]-and$_.Name-cin@('Get-ConsumerPesterDiscoveryExpandedPath','Get-ConsumerPesterIdentity','New-ConsumerPesterCase')})
. ([scriptblock]::Create(($fn.Extent.Text-join"`n")))
$script:PesterVersion=$Version
$moduleText=@"
`$script:ScriptBlockSessionStateInternalProperty=[scriptblock].GetProperty('SessionStateInternal',[Reflection.BindingFlags]'Instance,NonPublic')
function Add-DataToContext(`$Destination,`$Data){
 if(-not`$Destination.ContainsKey('_')){`$Destination['_']=`$Data}
 if(`$Data-is[Collections.IDictionary]){foreach(`$pair in `$Data.GetEnumerator()){if(-not`$Destination.ContainsKey(`$pair.Key)){`$Destination[`$pair.Key]=`$pair.Value}}}
}
function Format-NicelyForTemplate(`$Value){[string]`$Value}
"@
$api=if($Version-eq'6.2.0'){
@"
function Expand-NameForSkippedTest(`$Name,`$Data,`$FormatNicelyForTemplate){
 if(`$Name-like'*<value>*'-and`$null-eq(Get-Variable value -ErrorAction SilentlyContinue)){return `$Name}; `$Name.Replace('<group>',[string]`$group).Replace('<value>',[string]`$value)
}
"@
}else{
@"
function Expand-NameFromData(`$Name,`$Data,`$SessionStateInternal,`$FormatNicelyForTemplate){
 if(`$null-eq`$SessionStateInternal){throw 'Synthetic API did not receive the original session state.'}
 # Own fixed normal-name model: the 6.3 API runs expansion in the supplied test session state.
 `$text=`$Name.Replace('<group>','`$group').Replace('<value>','`$value')
 if(`$Name-like'*<absent>*'){return `$Name}
 `$sb=[scriptblock]::Create('"'+`$text+'"')
 `$script:ScriptBlockSessionStateInternalProperty.SetValue(`$sb,`$SessionStateInternal)
 `$context=@{};Add-DataToContext `$context `$Data
 `$vars=[Collections.Generic.List[Management.Automation.PSVariable]]::new()
 foreach(`$pair in `$context.GetEnumerator()){`$vars.Add([Management.Automation.PSVariable]::new(`$pair.Key,`$pair.Value))}
 [string]`$sb.InvokeWithContext(`$null,`$vars)[0]
}
"@
}
if($Condition-ne'missing-api'){$moduleText+=$api}
[IO.File]::WriteAllText((Join-Path $ModuleRoot 'Pester.psm1'),$moduleText,[Text.UTF8Encoding]::new($false))
$loadedVersion=if($Condition-eq'module-mismatch'){if($Version-eq'6.2.0'){'6.3.0'}else{'6.2.0'}}else{$Version}
[IO.File]::WriteAllText((Join-Path $ModuleRoot 'Pester.psd1'),"@{ModuleVersion='$loadedVersion';RootModule='Pester.psm1';FunctionsToExport=@()}",[Text.UTF8Encoding]::new($false))
$pester=Import-Module (Join-Path $ModuleRoot 'Pester.psd1') -Force -PassThru
$block=[Pester.Block]::new();$block.IsRoot=$false;$block.Name='parent <group>';$block.ExpandedPath='parent <group>';$block.Data=@{group='G'};$block.ScriptBlock={param($group)}
$test=[Pester.Test]::new();$test.Block=$block;$test.Name='child <value>';$test.ExpandedPath='parent <group>.child <value>';$test.Data=@{value='X'};$test.ScriptBlock={param($value)}
if($Condition-eq'child-parent'){$test.Name='child <group> <value>';$test.ExpandedPath='parent <group>.child <group> <value>'}
if($Condition-eq'child-priority'){$test.Name='child <group> <value>';$test.ExpandedPath='parent <group>.child <group> <value>';$test.Data.group='C'}
if($Condition-eq'plain'){$test.ExpandedPath='parent G.child X'}
if($Condition-eq'missing-key'){$test.Name='child <absent>';$test.ExpandedPath='parent <group>.child <absent>'}
if($Condition-eq'null-data'){$test.Data=$null}
[void][IO.Directory]::CreateDirectory((Join-Path $ModuleRoot 'tests'))
$caseFile=Join-Path $ModuleRoot 'tests/Fixture.Tests.ps1'
[IO.File]::WriteAllText($caseFile,"{ }`n{ }`n",[Text.UTF8Encoding]::new($false))
$fixtureBlocks=@(& $caseFile);$test.ScriptBlock=$fixtureBlocks[0]
$block.ScriptBlock=$test.ScriptBlock
$rows=@();$executionRows=@();$errorText=$null
try{
 $rowIndex=0
 foreach($value in $(if($Condition-eq'multi-row'){@('X','Y')}elseif($Condition-eq'same-name-distinct-offset'){@('X','X')}else{@('X')})){
  if($Condition-eq'same-name-distinct-offset'){$test.ScriptBlock=$fixtureBlocks[$rowIndex]}
  $rowIndex++
  if($null-ne$test.Data){$test.Data.value=$value}
  $expanded=Get-ConsumerPesterDiscoveryExpandedPath $test $pester
  $discoveredCase=New-ConsumerPesterCase $test (Join-Path $ModuleRoot 'tests') @('Fixture.Tests.ps1') $expanded
  $test.Result='Passed'
  $executedCase=New-ConsumerPesterCase $test (Join-Path $ModuleRoot 'tests') @('Fixture.Tests.ps1') $expanded
  $test.Result='NotRun'
  foreach($field in @('identity','sourceFile','sourceStartOffset','sourceStartLine','expandedPath')){
   if($discoveredCase.$field-cne$executedCase.$field){throw 'Discovery/execution model identity changed.'}
  }
  if($discoveredCase.result-cne'NotRun'-or$executedCase.result-cne'Passed'){throw 'Case classification changed.'}
  $rows+=$discoveredCase;$executionRows+=$executedCase
 }
}catch{$errorText=$_.Exception.Message}
@{version=$Version;loadedVersion=$loadedVersion;condition=$Condition;rows=$rows;executionRows=$executionRows;error=$errorText;synthetic=$true;realPackageExecuted=$false}|ConvertTo-Json -Depth 8|Set-Content $Output
if($Condition-cin@('missing-key','null-data','module-mismatch','missing-api')){
 if(-not$errorText){throw 'Expected precise discovery rejection, but no error was produced.'}
 $category=if($Condition-eq'module-mismatch'){'(?i)(Pester.*version|module.*version)'}elseif($Condition-eq'missing-api'){'(?i)(discovery|expand|not recognized)'}else{'(?i)(unresolved|missing.*data)'}
 if($errorText-notmatch$category){throw "Wrong discovery rejection: $errorText"}
}else{
 if($errorText){throw $errorText}
 $expected=if($Condition-eq'multi-row'){@('parent G.child X','parent G.child Y')}elseif($Condition-eq'same-name-distinct-offset'){@('parent G.child X','parent G.child X')}else{@('parent G.child X')}
 if($Condition-eq'child-priority'){$expected=@('parent G.child C X')}
 if($Condition-eq'child-parent'){$expected=@('parent G.child G X')}
 if($Condition-eq'same-name-distinct-offset'-and(@($rows.identity|Select-Object -Unique).Count-ne2)){throw 'Different source offsets must retain distinct identities.'}
 foreach($row in $rows){
  if($row.sourceFile-cne'Fixture.Tests.ps1'-or$row.result-cne'NotRun'){throw 'Case source/classification changed.'}
  $tuple=ConvertTo-Json -InputObject ([object[]]@('FIXTURE.TESTS.PS1',[int]$row.sourceStartOffset,[string]$row.expandedPath)) -Compress
  if($row.identity-cne[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($tuple))){throw 'Case identity formula changed.'}
 }
 if(($rows.expandedPath-join'|')-cne($expected-join'|')){throw "Expanded names differ: $($rows.expandedPath-join'|')"}
}
'@,[Text.UTF8Encoding]::new($false))
        $out=if($env:SYP827_FIX2_EVIDENCE_ROOT){Join-Path $env:SYP827_FIX2_EVIDENCE_ROOT ('discovery-'+$version+'-'+$condition+'.json')}else{Join-Path $parent 'observation.json'}
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $out))
        $output=@(& (Get-Process -Id $PID).Path -NoProfile -NonInteractive -File $child -Check (Join-Path $script:RepositoryRoot 'scripts/consumer/Invoke-ConsumerRepositoryCheck.ps1') -ModuleRoot $module -Version $version -Condition $condition -Output $out 2>&1)
        # When / Then: case names and identity use the unchanged formula; synthetic output is not formal equivalence.
        if($LASTEXITCODE-ne0){throw ($output-join"`n")}
    }

    # Scenario: A lazy module's manifest version disagrees with the exact setup-bound version.
    # Purpose: Reject before configuration or invocation and name the actual bound version in diagnostics.
    It 'UnitT48_rejects_loaded_module_mismatch_for_<version>' -TestCases @(@{version='6.2.0'},@{version='6.3.0'}) {
        param($version)
        $parent=Join-Path $TestDrive ('loaded-version-'+$version);$module=Join-Path $parent 'Pester'
        [void][IO.Directory]::CreateDirectory($module)
        $other=if($version-eq'6.2.0'){'6.3.0'}else{'6.2.0'}
        [IO.File]::WriteAllText((Join-Path $module 'Pester.psd1'),"@{ModuleVersion='$other';RootModule='Pester.psm1';FunctionsToExport=@('New-PesterConfiguration','Invoke-Pester')}",[Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $module 'Pester.psm1'),"function New-PesterConfiguration {throw 'UNEXPECTED_CONFIGURATION'}; function Invoke-Pester {throw 'UNEXPECTED_INVOCATION'}",[Text.UTF8Encoding]::new($false))
        $child=Join-Path $parent 'check.ps1'
        [IO.File]::WriteAllText($child,@'
param($Source,$Manifest,$Version)
$ErrorActionPreference='Stop'
$t=$null;$e=$null;$ast=[Management.Automation.Language.Parser]::ParseFile($Source,[ref]$t,[ref]$e)
$fn=@($ast.EndBlock.Statements|Where-Object{$_-is[Management.Automation.Language.FunctionDefinitionAst]-and$_.Name-ceq'Invoke-VerifiedConsumerPester'})[0]
. ([scriptblock]::Create($fn.Extent.Text))
$script:PesterVersion=$Version
try{Invoke-VerifiedConsumerPester 'unused' $Manifest;throw 'Expected version rejection'}catch{
 [Console]::Out.WriteLine($_.Exception.Message)
 if($_.Exception.Message-cne("Verified runtime did not load Pester $Version.")){exit 1}
}
'@,[Text.UTF8Encoding]::new($false))
        $output=@(& (Get-Process -Id $PID).Path -NoProfile -NonInteractive -File $child -Source (Join-Path $script:RepositoryRoot 'scripts/consumer/Invoke-ConsumerRepositoryCheck.ps1') -Manifest (Join-Path $module 'Pester.psd1') -Version $version 2>&1)
        if($LASTEXITCODE-ne0){throw ($output-join"`n")}
    }

    # Scenario: Adapter validation sees the frozen pwsh runtime, trusted -File script, another script, and mismatched hashes.
    # Purpose: Close the consumer adapter to one exact pwsh -File repository-check command and its two frozen identities.
    It 'UnitT46_allows_only_the_setup_bound_trusted_pwsh_file_check' {
        $root=Join-Path $TestDrive 'adapter-ps1-closure'
        $trustedRoot=Join-Path $root 'runtime'
        $trustedDirectory=Join-Path $trustedRoot 'trusted'
        [void][IO.Directory]::CreateDirectory($trustedDirectory)
        $trusted=Join-Path $trustedDirectory 'Invoke-ConsumerRepositoryCheck.ps1'
        $other=Join-Path $trustedDirectory 'Other.ps1'
        $powerShell=Join-Path $trustedRoot $(if($IsWindows){'pwsh.exe'}else{'pwsh'})
        [IO.File]::WriteAllText($trusted,'exit 0',[Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText($other,'exit 0',[Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText($powerShell,'fixture pwsh',[Text.UTF8Encoding]::new($false))
        $hash=(Get-FileHash $trusted -Algorithm SHA256).Hash.ToLowerInvariant()
        $powerShellHash=(Get-FileHash $powerShell -Algorithm SHA256).Hash.ToLowerInvariant()
        $setupPath=Join-Path $root 'source-tools.json'
        Write-FixtureJson $setupPath ([ordered]@{trustedRoot=$trustedRoot;repositoryCheck=$trusted;pesterReceiptSha256=('a'*64)
                pesterManifestSha256=('b'*64);pesterVersion='6.2.0';sourceValidation=[ordered]@{
                    frozenFiles=@([ordered]@{path=$trusted;sha256=$hash},[ordered]@{path=$powerShell;sha256=$powerShellHash})}})
        $gateSetup=Read-GateJson $setupPath 'adapter setup fixture'
        $valid=@(
            [pscustomobject]@{id='repository-general';kind='general';executable=$powerShell;executableSha256=$powerShellHash
                arguments=@('-NoProfile','-NonInteractive','-File',$trusted,'-Mode','general')},
            [pscustomobject]@{id='repository-pester';kind='pester';executable=$powerShell;executableSha256=$powerShellHash
                arguments=@('-NoProfile','-NonInteractive','-File',$trusted,'-Mode','pester','-PesterReceiptSha256',('a'*64),
                    '-PesterManifestSha256',('b'*64),'-PesterVersion','6.2.0')}
        )
        {Assert-GateAdapterExecutableBindings -Checks @($valid) -Setup $gateSetup -PowerShell $powerShell}|Should Not Throw
        $wrongPath=Copy-FixtureValue $valid;$wrongPath[0].arguments[3]=$other
        {Assert-GateAdapterExecutableBindings -Checks @($wrongPath) -Setup $gateSetup -PowerShell $powerShell}|Should Throw 'trusted pwsh -File'
        $wrongHash=Copy-FixtureValue $valid;$wrongHash[0].executableSha256=('0'*64)
        {Assert-GateAdapterExecutableBindings -Checks @($wrongHash) -Setup $gateSetup -PowerShell $powerShell}|Should Throw 'trusted pwsh -File'
        $missingFrozenFiles=Copy-FixtureValue $gateSetup
        $missingFrozenFiles.sourceValidation.PSObject.Properties.Remove('frozenFiles')
        {Assert-GateAdapterExecutableBindings -Checks @($valid) -Setup $missingFrozenFiles -PowerShell $powerShell}|Should Throw 'frozenFiles array'
        $duplicateSetup=Copy-FixtureValue $gateSetup
        $duplicateSetup.sourceValidation.frozenFiles=@($duplicateSetup.sourceValidation.frozenFiles)+@(
            [pscustomobject]@{path=$trusted;sha256=('0'*64)})
        {Assert-GateAdapterExecutableBindings -Checks @($valid) -Setup $duplicateSetup -PowerShell $powerShell}|Should Throw 'exactly once'
    }

    if($IsWindows){
        # Scenario: The resolver runs in its deny-by-default environment on a native Windows host.
        # Purpose: Preserve the Windows system roots required by PowerShellGet without inheriting the full parent environment.
        It 'UnitT47_preserves_required_windows_resolver_environment_roots' {
            $root=Join-Path $TestDrive 'resolver-windows-environment'
            $authority=Join-Path $root 'authority';$install=Join-Path $root 'install';$source=Join-Path $root 'source-tools'
            foreach($directory in @($authority,$install,$source,(Join-Path $authority 'docs/standards'))){[void][IO.Directory]::CreateDirectory($directory)}
            Copy-GatePlatformRuntimeFixture $authority
            [IO.File]::WriteAllText((Join-Path $authority 'docs/standards/validation-toolchain.json'),'{}',[Text.UTF8Encoding]::new($false))
            $resolver=Join-Path $root 'resolver.ps1'
            [IO.File]::WriteAllText($resolver,@'
param([string]$PolicyPath,[string]$ToolName,[switch]$Install,[string]$InstallRoot,[string]$ExpectedGoRuntimeVersion,[string]$RunId,[string]$OutputPath,
    [int]$AcquisitionTimeoutSeconds)
$names=@('ProgramFiles','ProgramFiles(x86)','ProgramW6432','ProgramData','LOCALAPPDATA','APPDATA')
$values=[ordered]@{};foreach($name in $names){$values[$name]=[Environment]::GetEnvironmentVariable($name,'Process')}
[IO.File]::WriteAllText($OutputPath,($values|ConvertTo-Json),[Text.UTF8Encoding]::new($false))
'@,[Text.UTF8Encoding]::new($false))
            $old=$env:CONSUMER_GATE_RESOLVER_SCRIPT_PATH;$env:CONSUMER_GATE_RESOLVER_SCRIPT_PATH=$resolver
            Import-Module $script:GateModule -Force
            try{$result=Invoke-GateResolver (Get-Process -Id $PID).Path $authority $install pester ('a'*32) (Join-Path $source 'receipt-pester.json') latest ''}
            finally{$env:CONSUMER_GATE_RESOLVER_SCRIPT_PATH=$old;Restore-GateFixtureModule}
            foreach($name in @('ProgramFiles','ProgramFiles(x86)','ProgramW6432','ProgramData','LOCALAPPDATA','APPDATA')){
                $parent=[Environment]::GetEnvironmentVariable($name,'Process')
                if($null-ne$parent){[string]$result.$name|Should Be $parent}
            }
        }
    }

    # Scenario: Resolver and validator children fail after writing useful stderr, including one credential sentinel.
    # Purpose: Persist bounded UTF-8 diagnostics, redact credentials before create-only writes, and still fail closed.
    It 'UnitT48_preserves_redacted_resolver_and_validator_failure_diagnostics' {
        $root=Join-Path $TestDrive 'process-diagnostics'
        $authority=Join-Path $root 'authority';$install=Join-Path $root 'install';$source=Join-Path $root 'source-tools'
        foreach($directory in @($authority,$install,$source,(Join-Path $authority 'docs/standards'),(Join-Path $authority 'scripts'))){[void][IO.Directory]::CreateDirectory($directory)}
        Copy-GatePlatformRuntimeFixture $authority
        Import-Module $script:GateModule -Force
        [IO.File]::WriteAllText((Join-Path $authority 'docs/standards/validation-toolchain.json'),'{}',[Text.UTF8Encoding]::new($false))
        $resolver=Join-Path $root 'resolver-failure.ps1'
        [IO.File]::WriteAllText($resolver,"[Console]::Out.Write('resolver out'); [Console]::Error.Write('resolver diagnostic'); exit 7",[Text.UTF8Encoding]::new($false))
        $old=$env:CONSUMER_GATE_RESOLVER_SCRIPT_PATH;$env:CONSUMER_GATE_RESOLVER_SCRIPT_PATH=$resolver
        try{{Invoke-GateResolver (Get-Process -Id $PID).Path $authority $install pester ('a'*32) (Join-Path $source 'receipt-pester.json') latest ''}|Should Throw 'Resolver failed'}
        finally{$env:CONSUMER_GATE_RESOLVER_SCRIPT_PATH=$old}
        (Get-Content -Raw (Join-Path $source 'diagnostics/resolver-pester.stderr.txt'))|Should Match 'resolver diagnostic'

        $sentinel='resolver-secret-sentinel'
        $sentinelResolver=Join-Path $root 'resolver-sentinel.ps1'
        [IO.File]::WriteAllText($sentinelResolver,"[Console]::Error.Write(`$env:STANDARD_VALIDATION_GITHUB_API_TOKEN); exit 8",[Text.UTF8Encoding]::new($false))
        $sentinelSource=Join-Path $root 'sentinel-source';[void][IO.Directory]::CreateDirectory($sentinelSource)
        $env:CONSUMER_GATE_RESOLVER_SCRIPT_PATH=$sentinelResolver
        try{{Invoke-GateResolver (Get-Process -Id $PID).Path $authority $install pester ('b'*32) (Join-Path $sentinelSource 'receipt-pester.json') latest $sentinel}|Should Throw 'credential sentinel'}
        finally{$env:CONSUMER_GATE_RESOLVER_SCRIPT_PATH=$old}
        $redacted=Get-Content -Raw (Join-Path $sentinelSource 'diagnostics/resolver-pester.stderr.txt')
        $redacted|Should Match '\[REDACTED\]';$redacted|Should Not Match ([regex]::Escape($sentinel))
        {Assert-GateCredentialAbsent $root $sentinel}|Should Not Throw

        $validatorRoot=Join-Path $root 'validator';$trustedRoot=Join-Path $validatorRoot 'runtime';$trustedDirectory=Join-Path $trustedRoot 'trusted'
        $candidate=Join-Path $validatorRoot 'candidate';$work=Join-Path $validatorRoot 'work'
        foreach($directory in @($trustedDirectory,$candidate,$work,(Join-Path $work 'validation-artifacts'))){[void][IO.Directory]::CreateDirectory($directory)}
        $check=Join-Path $trustedDirectory 'Invoke-ConsumerRepositoryCheck.ps1';[IO.File]::WriteAllText($check,'exit 0',[Text.UTF8Encoding]::new($false))
        $checkHash=(Get-FileHash $check -Algorithm SHA256).Hash.ToLowerInvariant()
        $validatorPowerShell=Join-Path $trustedRoot $(if($IsWindows){'pwsh.exe'}else{'pwsh'})
        [IO.File]::WriteAllText($validatorPowerShell,'fixture pwsh',[Text.UTF8Encoding]::new($false))
        $validatorPowerShellHash=(Get-FileHash $validatorPowerShell -Algorithm SHA256).Hash.ToLowerInvariant()
        $setup=[ordered]@{trustedRoot=$trustedRoot;repositoryCheck=$check;pesterReceiptSha256=('a'*64);pesterManifestSha256=('b'*64);pesterVersion='6.2.0'
            sourceValidation=[ordered]@{frozenFiles=@([ordered]@{path=$check;sha256=$checkHash},
                    [ordered]@{path=$validatorPowerShell;sha256=$validatorPowerShellHash})}}
        Write-FixtureJson (Join-Path $work 'source-tools.json') $setup
        $runner=Join-Path $authority 'scripts/Invoke-StandardValidation.ps1'
        [IO.File]::WriteAllText($runner,"[Console]::Out.Write('validator out'); [Console]::Error.Write('validator diagnostic'); exit 9",[Text.UTF8Encoding]::new($false))
        $binding=[pscustomobject]@{candidateRevision=('c'*40);baseRevision=('d'*40);canonicalEvent='pull_request';runId=('e'*32);commit=('f'*40)}
        $config=[pscustomobject]@{sourceRepository='https://example.test/fixture.git';activeSkills=@('fixture')}
        try{
            Mock Import-GatePlatformRuntime {[pscustomobject]@{ExportedCommands=@{
                        'Invoke-PlatformPreparationCommand'={
                            [pscustomobject]@{stdout='validator out';stderr='validator diagnostic';exitCode=9}
                        }
                    }}} -ModuleName ConsumerGate
            {Invoke-GateValidation $authority $candidate $work $binding $config $validatorPowerShell}|Should Throw 'Validator failed'
            (Get-Content -Raw (Join-Path $work 'validation-artifacts/validator.stderr.txt'))|Should Match 'validator diagnostic'
        }finally{Restore-GateFixtureModule}
    }

    # Scenario: The resolver fixture starts a long-lived descendant and exceeds a test-shortened owned-process deadline.
    # Purpose: Resolver timeout arguments, diagnostics, fail-closed state, and complete descendant cleanup remain authority-owned.
    It 'UnitT49_bounds_resolver_and_validator_deadlines_and_cleans_the_resolver_tree' {
        $moduleText=Get-Content -Raw -Encoding UTF8 $script:GateModule
        $tokens=$null;$parseErrors=$null
        $moduleAst=[Management.Automation.Language.Parser]::ParseInput($moduleText,[ref]$tokens,[ref]$parseErrors)
        @($parseErrors).Count|Should Be 0
        $resolverAst=@($moduleAst.FindAll({param($node)$node-is[Management.Automation.Language.FunctionDefinitionAst]-and
                    $node.Name-ceq'Invoke-GateResolver'},$true))[0]
        $validatorAst=@($moduleAst.FindAll({param($node)$node-is[Management.Automation.Language.FunctionDefinitionAst]-and
                    $node.Name-ceq'Invoke-GateValidation'},$true))[0]
        $gitCaptureAst=@($moduleAst.FindAll({param($node)$node-is[Management.Automation.Language.FunctionDefinitionAst]-and
                    $node.Name-ceq'Invoke-GateOwnedGitCapture'},$true))[0]
        $gitBytesAst=@($moduleAst.FindAll({param($node)$node-is[Management.Automation.Language.FunctionDefinitionAst]-and
                    $node.Name-ceq'Invoke-GateGitBytes'},$true))[0]
        $resolverAst.Extent.Text|Should Match ([regex]::Escape("'-AcquisitionTimeoutSeconds',([string]`$budget.resolverAcquisitionSeconds)"))
        $validatorAst.Extent.Text|Should Match ([regex]::Escape("'-TimeoutSeconds',([string]`$budget.validatorSeconds)"))
        $resolverAst.Extent.Text|Should Match 'Invoke-PlatformPreparationCommand'
        $validatorAst.Extent.Text|Should Match 'Invoke-PlatformPreparationCommand'
        $moduleText|Should Match 'Start-PlatformOwnedProcess'
        $moduleText|Should Match 'Stop-PlatformOwnedProcess'
        $moduleText|Should Not Match '\[Diagnostics\.Process(?:StartInfo)?\]'
        $moduleText|Should Not Match '\.WaitForExit\s*\('
        $moduleText|Should Match "ExportedCommands\['Start-PlatformOwnedProcess'\]"
        $moduleText|Should Match "ExportedCommands\['Stop-PlatformOwnedProcess'\]"
        $moduleText|Should Match "ExportedCommands\['Resolve-PlatformPhysicalPath'\]"
        $gitBytesAst.Extent.Text|Should Match 'Invoke-GateOwnedGitCapture[\s\S]+-ByteExact'
        $closureText=Get-Content -Raw -Encoding UTF8 (Join-Path $script:RepositoryRoot 'scripts/consumer/ConsumerManifestClosure.psm1')
        $closureText|Should Match "ExportedCommands\['Start-PlatformOwnedProcess'\]"
        $closureText|Should Match "ExportedCommands\['Stop-PlatformOwnedProcess'\]"
        $closureText|Should Match "ExportedCommands\['Resolve-PlatformPhysicalPath'\]"
        $closureText|Should Not Match '\[Diagnostics\.Process(?:StartInfo)?\]'
        $closureText|Should Not Match '\.WaitForExit\s*\('
        $moduleText|Should Match 'GitByteInvoker=\{[\s\S]+Invoke-GateGitBytes'
        $gitCaptureAst.Extent.Text|Should Match '-ExecutablePath\s+\$git'
        $gitCaptureAst.Extent.Text|Should Match "CaptureProfile\s*=\s*'raw-stdout'"
        $gitCaptureAst.Extent.Text|Should Not Match 'Invoke-GateGitByteCapture|Get-Process\s+-Id\s+\$PID|\.bytes'
        $closureTokens=$null;$closureErrors=$null
        $closureAst=[Management.Automation.Language.Parser]::ParseInput($closureText,[ref]$closureTokens,[ref]$closureErrors)
        @($closureErrors).Count|Should Be 0
        $closureCaptureAst=@($closureAst.FindAll({param($node)$node-is[Management.Automation.Language.FunctionDefinitionAst]-and
                    $node.Name-ceq'Invoke-ClosureOwnedGitBytes'},$true))[0]
        $closureCaptureAst.Extent.Text|Should Match '-ExecutablePath\s+\$git'
        $closureCaptureAst.Extent.Text|Should Match '-CaptureProfile\s+raw-stdout'
        $closureCaptureAst.Extent.Text|Should Not Match 'Invoke-GateGitByteCapture|Get-Process\s+-Id\s+\$PID|\.bytes'

        $root=Join-Path $TestDrive 'resolver-owned-timeout'
        $authority=Join-Path $root 'authority';$install=Join-Path $root 'install';$source=Join-Path $root 'source-tools'
        foreach($directory in @($authority,$install,$source,(Join-Path $authority 'docs/standards'))){[void][IO.Directory]::CreateDirectory($directory)}
        Copy-GatePlatformRuntimeFixture $authority
        [IO.File]::WriteAllText((Join-Path $authority 'docs/standards/validation-toolchain.json'),'{}',[Text.UTF8Encoding]::new($false))
        $childPidPath=Join-Path $root 'descendant.pid'
        $childScript=Join-Path $root 'resolver-descendant.ps1'
        [IO.File]::WriteAllText($childScript,@'
param([string]$PidPath)
[IO.File]::WriteAllText($PidPath,[string]$PID,[Text.UTF8Encoding]::new($false))
Start-Sleep -Seconds 30
'@,[Text.UTF8Encoding]::new($false))
        $resolver=Join-Path $root 'resolver-timeout.ps1'
        $escapedChild=$childScript.Replace("'","''");$escapedPid=$childPidPath.Replace("'","''")
        [IO.File]::WriteAllText($resolver,@"
param([string]`$PolicyPath,[string]`$ToolName,[switch]`$Install,[string]`$InstallRoot,[string]`$ExpectedGoRuntimeVersion,
    [string]`$RunId,[string]`$OutputPath,[int]`$AcquisitionTimeoutSeconds)
`$start=[Diagnostics.ProcessStartInfo]::new()
`$start.FileName=(Get-Process -Id `$PID).Path
`$start.UseShellExecute=`$false
`$start.CreateNoWindow=`$true
`$start.WindowStyle=[Diagnostics.ProcessWindowStyle]::Hidden
foreach(`$argument in @('-NoProfile','-NonInteractive','-File','$escapedChild','$escapedPid')){[void]`$start.ArgumentList.Add(`$argument)}
`$child=[Diagnostics.Process]::Start(`$start)
[Console]::Out.Write('resolver fixture started')
Start-Sleep -Seconds 30
"@,[Text.UTF8Encoding]::new($false))
        $oldResolver=$env:CONSUMER_GATE_RESOLVER_SCRIPT_PATH
        $oldTimeout=$env:CONSUMER_GATE_TEST_RESOLVER_TIMEOUT_SECONDS
        try{
            $env:CONSUMER_GATE_RESOLVER_SCRIPT_PATH=$null
            $env:CONSUMER_GATE_TEST_RESOLVER_TIMEOUT_SECONDS='1'
            {Get-GateDeadlineBudget}|Should Throw 'requires the resolver fixture seam'
            $env:CONSUMER_GATE_RESOLVER_SCRIPT_PATH=$resolver
            $env:CONSUMER_GATE_TEST_RESOLVER_TIMEOUT_SECONDS='301'
            {Get-GateDeadlineBudget}|Should Throw 'override is invalid'
        }finally{
            $env:CONSUMER_GATE_RESOLVER_SCRIPT_PATH=$oldResolver
            $env:CONSUMER_GATE_TEST_RESOLVER_TIMEOUT_SECONDS=$oldTimeout
        }
        $env:CONSUMER_GATE_RESOLVER_SCRIPT_PATH=$resolver
        $env:CONSUMER_GATE_TEST_RESOLVER_TIMEOUT_SECONDS='2'
        Import-Module $script:GateModule -Force
        try{
            $failure=Get-SourceFixtureFailure {Invoke-GateResolver (Get-Process -Id $PID).Path $authority $install pester `
                ('a'*32) (Join-Path $source 'receipt-pester.json') latest ''}
            $failure|Should Match '^FAILED\|Resolver owned process failed.*deadline'
            Test-Path -LiteralPath (Join-Path $source 'diagnostics/resolver-pester.stdout.txt') -PathType Leaf|Should Be $true
            Test-Path -LiteralPath (Join-Path $source 'diagnostics/resolver-pester.stderr.txt') -PathType Leaf|Should Be $true
            (Get-Content -Raw (Join-Path $source 'diagnostics/resolver-pester.stderr.txt'))|Should Match 'deadline'
            Test-Path -LiteralPath $childPidPath -PathType Leaf|Should Be $true
            $childPid=[int]([IO.File]::ReadAllText($childPidPath))
            (Get-Process -Id $childPid -ErrorAction SilentlyContinue)|Should BeNullOrEmpty
        }finally{
            $env:CONSUMER_GATE_RESOLVER_SCRIPT_PATH=$oldResolver
            $env:CONSUMER_GATE_TEST_RESOLVER_TIMEOUT_SECONDS=$oldTimeout
            Restore-GateFixtureModule
        }
    }

    # Scenario: A Git blob contains bytes that are not valid UTF-8 and is read through the production byte capture path.
    # Purpose: Byte-oriented Git output must never be replacement-decoded or otherwise changed by text capture.
    It 'UnitT49a_preserves_invalid_UTF8_blob_bytes_exactly' {
        $root=Join-Path $TestDrive 'git-byte-exact-blob'
        [void][IO.Directory]::CreateDirectory($root)
        [void](Invoke-SourceFixtureGit $root @('init','-q','-b','main'))
        $expected=[byte[]]@(0x00,0x41,0xff,0x80,0xfe,0x0a)
        $oid=Invoke-SourceFixtureGitWithInputBytes $root @('hash-object','-w','--stdin') $expected
        [byte[]]$actual=Invoke-GateGitBytes $root @('cat-file','blob',$oid)
        [Convert]::ToBase64String($actual)|Should BeExactly ([Convert]::ToBase64String($expected))
    }

    # Scenario: Standalone manifest closure launches a Git shim that exceeds a shortened command deadline.
    # Purpose: Non-gate closure callers must fail closed through the same bounded owned-process boundary.
    It 'UnitT49b_bounds_standalone_closure_Git_deadline' {
        $root=Join-Path $TestDrive 'closure-owned-timeout'
        $shimRoot=Join-Path $root 'shim'
        [void][IO.Directory]::CreateDirectory($shimRoot)
        $childPidPath=Join-Path $root 'child.pid'
        $shimPidPath=Join-Path $root 'shim.pid'
        if($IsWindows){
            [void](New-WindowsGitOwnedProcessShim $shimRoot hang $null $shimPidPath $childPidPath)
        }else{
            $childScript=Join-Path $root 'child.ps1'
            [IO.File]::WriteAllText($childScript,"param([string]`$PidPath)`n[IO.File]::WriteAllText(`$PidPath,[string]`$PID,[Text.UTF8Encoding]::new(`$false))`nStart-Sleep -Seconds 30`n",[Text.UTF8Encoding]::new($false))
            $shell=(Get-Process -Id $PID).Path
            $shim=Join-Path $shimRoot 'git'
            $text="#!/bin/sh`n`"$shell`" -NoProfile -NonInteractive -File `"$childScript`" `"$childPidPath`"`n"
            [IO.File]::WriteAllText($shim,$text,[Text.UTF8Encoding]::new($false))
            [IO.File]::SetUnixFileMode($shim,[IO.UnixFileMode]::UserRead-bor[IO.UnixFileMode]::UserWrite-bor[IO.UnixFileMode]::UserExecute)
        }
        $manifest=Join-Path $root 'manifest.json'
        Write-FixtureJson $manifest ([ordered]@{repositories=@([ordered]@{id='fixture';inventoryTree=('b'*40);files=@()})})
        $oldPath=$env:PATH
        try{
            $env:PATH=$shimRoot+[IO.Path]::PathSeparator+$oldPath
            $failure=Get-SourceFixtureFailure {Get-ConsumerManifestClosure -RepositoryRoot $root -Commit ('a'*40) `
                -Stage inventory -Manifest $manifest -RepositoryId fixture -AuthorityRoot $script:RepositoryRoot `
                -GitCommandTimeoutSeconds 1 -GitReserveSeconds 2}
            $failure|Should Match 'Manifest closure Git command exceeded its bounded deadline'
            Test-Path -LiteralPath $childPidPath -PathType Leaf|Should Be $true
            if($IsWindows){
                $childPid=[int]([IO.File]::ReadAllText($childPidPath))
                (Get-Process -Id $childPid -ErrorAction SilentlyContinue)|Should BeNullOrEmpty
                Test-Path -LiteralPath $shimPidPath -PathType Leaf|Should Be $true
                $shimPid=[int]([IO.File]::ReadAllText($shimPidPath))
                (Get-Process -Id $shimPid -ErrorAction SilentlyContinue)|Should BeNullOrEmpty
            }
        }finally{
            $env:PATH=$oldPath
            foreach($pidPath in @($childPidPath,$shimPidPath)){
                if(Test-Path -LiteralPath $pidPath -PathType Leaf){
                    $ownedPid=[int]([IO.File]::ReadAllText($pidPath))
                    Get-Process -Id $ownedPid -ErrorAction SilentlyContinue|Stop-Process -Force -ErrorAction SilentlyContinue
                }
            }
        }
    }

    # Scenario: Every consumer owned-process seam reports an unknown exit status after the child has otherwise completed.
    # Purpose: A null or non-integral exit status must never be coerced to zero or accepted as a successful resolver, validator, Git, byte-Git, or standalone closure result.
    It 'UnitT49c_rejects_unknown_owned_process_exit_statuses' {
        $previousLastExitCode=$global:LASTEXITCODE
        $previousConsoleOut=[Console]::Out
        $previousConsoleError=[Console]::Error
        $consoleOut=[IO.StringWriter]::new()
        $consoleError=[IO.StringWriter]::new()
        $root=Join-Path $TestDrive 'unknown-owned-process-exit'
        $authority=Join-Path $root 'authority';$install=Join-Path $root 'install';$source=Join-Path $root 'source'
        foreach($directory in @($authority,$install,$source,(Join-Path $authority 'docs/standards'),(Join-Path $authority 'scripts'))){
            [void][IO.Directory]::CreateDirectory($directory)
        }
        Copy-GatePlatformRuntimeFixture $authority
        [IO.File]::WriteAllText((Join-Path $authority 'docs/standards/validation-toolchain.json'),'{}',[Text.UTF8Encoding]::new($false))
        $resolver=Join-Path $root 'resolver.ps1';[IO.File]::WriteAllText($resolver,'exit 0',[Text.UTF8Encoding]::new($false))
        $oldResolver=$env:CONSUMER_GATE_RESOLVER_SCRIPT_PATH
        Restore-GateFixtureModule
        $gateModule=(Get-Command Invoke-GateResolver -CommandType Function -ErrorAction Stop).Module
        if($gateModule.Name-cne'ConsumerGate'){throw 'The active resolver command is not owned by ConsumerGate.'}
        $previousGatePlatformRuntimeModule=$gateModule.SessionState.PSVariable.GetValue('GatePlatformRuntimeModule')
        $previousGatePlatformRuntimeAuthorityRoot=$gateModule.SessionState.PSVariable.GetValue('GatePlatformRuntimeAuthorityRoot')
        $previousGateGitHooksPath=$gateModule.SessionState.PSVariable.GetValue('GateGitHooksPath')
        $fakeRuntime=New-Module -Name ("ConsumerGateUnknownExitRuntime_{0}" -f [guid]::NewGuid().ToString('N')) -ScriptBlock {
            function Invoke-PlatformPreparationCommand {
                param($Command,$Arguments,$Environment,$WorkingDirectory,$TimeoutMilliseconds,$PreparationReceipt)
                [pscustomobject]@{stdout='';stderr='';exitCode=$null;processOwnership=$null}
            }
            Export-ModuleMember -Function Invoke-PlatformPreparationCommand
        }
        $closureModule=$null;$previousClosureGitRuntime=$null
        try{
            $env:CONSUMER_GATE_RESOLVER_SCRIPT_PATH=$resolver
            $gateModule.SessionState.PSVariable.Set('GatePlatformRuntimeModule',$fakeRuntime)
            $gateModule.SessionState.PSVariable.Set('GatePlatformRuntimeAuthorityRoot',[IO.Path]::GetFullPath($authority))
            [Console]::SetOut($consoleOut)
            [Console]::SetError($consoleError)
            {Invoke-GateResolver (Get-Process -Id $PID).Path $authority $install pester ('a'*32) `
                    (Join-Path $source 'receipt-pester.json') latest ''}|Should Throw 'Resolver exit status is unknown.'

            $candidate=Join-Path $root 'candidate';$work=Join-Path $root 'work';$trustedRoot=Join-Path $root 'trusted-runtime'
            $trustedDirectory=Join-Path $trustedRoot 'trusted'
            foreach($directory in @($candidate,$work,$trustedDirectory,(Join-Path $work 'validation-artifacts'))){[void][IO.Directory]::CreateDirectory($directory)}
            $check=Join-Path $trustedDirectory 'Invoke-ConsumerRepositoryCheck.ps1';[IO.File]::WriteAllText($check,'exit 0',[Text.UTF8Encoding]::new($false))
            $checkHash=(Get-FileHash $check -Algorithm SHA256).Hash.ToLowerInvariant()
            $validatorPowerShell=Join-Path $trustedRoot $(if($IsWindows){'pwsh.exe'}else{'pwsh'})
            [IO.File]::WriteAllText($validatorPowerShell,'fixture pwsh',[Text.UTF8Encoding]::new($false))
            $validatorPowerShellHash=(Get-FileHash $validatorPowerShell -Algorithm SHA256).Hash.ToLowerInvariant()
            Write-FixtureJson (Join-Path $work 'source-tools.json') ([ordered]@{trustedRoot=$trustedRoot;repositoryCheck=$check
                    pesterReceiptSha256=('b'*64);pesterManifestSha256=('c'*64);pesterVersion='6.2.0'
                    sourceValidation=[ordered]@{frozenFiles=@([ordered]@{path=$check;sha256=$checkHash},
                            [ordered]@{path=$validatorPowerShell;sha256=$validatorPowerShellHash})}})
            [IO.File]::WriteAllText((Join-Path $authority 'scripts/Invoke-StandardValidation.ps1'),'exit 0',[Text.UTF8Encoding]::new($false))
            $binding=[pscustomobject]@{candidateRevision=('d'*40);baseRevision=('e'*40);canonicalEvent='pull_request';runId=('f'*32);commit=('1'*40)}
            $config=[pscustomobject]@{sourceRepository='https://example.test/fixture.git';activeSkills=@('fixture')}
            {Invoke-GateValidation $authority $candidate $work $binding $config $validatorPowerShell}|Should Throw 'Validator exit status is unknown.'

        Mock Invoke-GateOwnedGitCapture {[pscustomobject]@{ExitCode=$null;StdoutBytes=[byte[]]::new(0);StderrBytes=[byte[]]::new(0)}} -ModuleName ConsumerGate
        InModuleScope ConsumerGate {$script:GateGitHooksPath='fixture'}
        {Invoke-GateGit $script:RepositoryRoot @('rev-parse','HEAD')}|Should Throw 'git exit status is unknown.'
        {Invoke-GateGitBytes $script:RepositoryRoot @('rev-parse','HEAD')}|Should Throw 'git exit status is unknown.'

        $closureModule=Import-Module (Join-Path $script:RepositoryRoot 'scripts/consumer/ConsumerManifestClosure.psm1') -Force -PassThru
        $previousClosureGitRuntime=$closureModule.SessionState.PSVariable.GetValue('ClosureGitRuntime')
        Mock Invoke-ClosureOwnedGitBytes {[pscustomobject]@{ExitCode=$null;Bytes=[byte[]]::new(0);Error=''}} -ModuleName ConsumerManifestClosure
        InModuleScope ConsumerManifestClosure {
            $script:ClosureGitRuntime=[pscustomobject]@{}
            {Invoke-ClosureGitBytes -RepositoryRoot $TestDrive -Arguments @('rev-parse','HEAD')}|Should Throw 'git exit status is unknown.'
        }

        }finally{
            [Console]::SetOut($previousConsoleOut)
            [Console]::SetError($previousConsoleError)
            $consoleOut.Dispose()
            $consoleError.Dispose()
            $env:CONSUMER_GATE_RESOLVER_SCRIPT_PATH=$oldResolver
            $gateModule.SessionState.PSVariable.Set('GatePlatformRuntimeModule',$previousGatePlatformRuntimeModule)
            $gateModule.SessionState.PSVariable.Set('GatePlatformRuntimeAuthorityRoot',$previousGatePlatformRuntimeAuthorityRoot)
            $gateModule.SessionState.PSVariable.Set('GateGitHooksPath',$previousGateGitHooksPath)
            if($null-ne$closureModule){$closureModule.SessionState.PSVariable.Set('ClosureGitRuntime',$previousClosureGitRuntime)}
            if($null-ne$fakeRuntime){Remove-Module -ModuleInfo $fakeRuntime -Force -ErrorAction SilentlyContinue}
            $global:LASTEXITCODE=$previousLastExitCode
        }
    }

    # Scenario: Runtime and tool boundaries record events in prepare, then the production final report assertion records the final event.
    # Purpose: Execute control flow and prove a failed source-report prerequisite cannot record a later successful step.
    It 'UnitT50_preserves_runtime_tool_and_source_report_ordering' {
        $authority=Join-Path $TestDrive 'source-report-order-authority'
        $work=Join-Path $TestDrive 'source-report-order-work'
        $candidate=Join-Path $TestDrive 'source-report-order-candidate'
        [void][IO.Directory]::CreateDirectory((Join-Path $authority 'scripts'))
        [void][IO.Directory]::CreateDirectory((Join-Path $authority 'docs/standards'))
        [void][IO.Directory]::CreateDirectory((Join-Path $work 'validation-artifacts'))
        [void][IO.Directory]::CreateDirectory($candidate)
        $runner=@'
param([switch]$DefineFunctionsOnly,[string]$CandidateRoot,[string]$AdapterPath,[string]$ArtifactsRoot,[string]$OutputPath,
    [string]$SourceRepository,[string]$SourceRevision,[string]$BaseRevision)
function Assert-StandardCoreSourceCheckReport { param($Report,$ExpectedSourceRevision,$ExpectedBaseRevision,
    $ExpectedAuthorityRevision,$ExpectedEventName,$ArtifactsRoot,$OutputPath,$ProcessExitCode,$ValidationSecurityPolicy) }
if($DefineFunctionsOnly){return}
'@
        [IO.File]::WriteAllText((Join-Path $authority 'scripts/Invoke-StandardValidation.ps1'),$runner,[Text.UTF8Encoding]::new($false))
        Write-FixtureJson (Join-Path $authority 'docs/standards/validation-security-gate.json') ([ordered]@{
                stages=@([ordered]@{id='skillspector-static';platformUnavailableException=[ordered]@{allowed=$false}})
            })
        $evidence=Join-Path $work 'validation-artifacts/consumer-core-evidence.json'
        [IO.File]::WriteAllText($evidence,'{}',[Text.UTF8Encoding]::new($false))
        $binding=[pscustomobject]@{candidateRevision=('a'*40);baseRevision=('b'*40);commit=('c'*40);canonicalEvent='pull_request'}
        $eventLog=Join-Path $work 'events.log'
        $env:CONSUMER_GATE_EVENT_LOG_PATH=$eventLog
        $env:CONSUMER_GATE_EVENT_REPOSITORY='https://example.test/fixture.git'
        try{
            Mock Assert-GateExceptionScannerTransitionEvidence {} -ModuleName ConsumerGate
            Assert-GateFinalSourceReport $authority $candidate $work $binding ([pscustomobject]@{}) $evidence
            @(Get-Content -LiteralPath $eventLog) | Should Be @('source-report-asserted')
            Remove-Item -LiteralPath $eventLog
            Write-FixtureJson (Join-Path $authority 'docs/standards/validation-security-gate.json') ([ordered]@{stages=@()})
            {Assert-GateFinalSourceReport $authority $candidate $work $binding ([pscustomobject]@{}) $evidence}|Should Throw
            (Test-Path -LiteralPath $eventLog) | Should Be $false
        }finally{
            Remove-Item Env:CONSUMER_GATE_EVENT_LOG_PATH,Env:CONSUMER_GATE_EVENT_REPOSITORY -ErrorAction SilentlyContinue
        }
        $repositoryCheck=Get-Content -Raw -Encoding UTF8 (Join-Path $script:RepositoryRoot 'scripts/consumer/Invoke-ConsumerRepositoryCheck.ps1')
        foreach ($name in @(
                'STANDARD_VALIDATION_CORE_RUN_ID',
                'STANDARD_VALIDATION_CORE_CHECK_ID',
                'STANDARD_VALIDATION_CORE_SKILLS'
            )) {
            $repositoryCheck | Should Match $name
        }
        $repositoryCheck|Should Not Match 'STANDARD_VALIDATION_CANDIDATE_ROOT|STANDARD_VALIDATION_ACTIVE_SKILLS'
        $requiredPesterBindings = @(
            'Assert-PesterClosure', 'receipt-pester.json', 'dependencyClosureSha256',
            'installedClosureSha256', 'PesterReceiptSha256', 'standard-core-pester-case-inventory-v1',
            'complete-unfiltered-tests-tree', 'candidateSnapshotSha256', 'shardCaseIdentities'
        )
        foreach ($required in $requiredPesterBindings) {
            $repositoryCheck | Should Match ([regex]::Escape($required))
        }
    }

    # Scenario: The migrated repository-check wrapper is inspected for full discovery and stable case identity evidence.
    # Purpose: Preserve the KC Pester integrity contract without keeping a consumer-local runtime implementation.
    It 'UnitT55_binds_complete_pester_discovery_and_case_identity' {
        $repositoryCheck=Get-Content -Raw -Encoding UTF8 (Join-Path $script:RepositoryRoot 'scripts/consumer/Invoke-ConsumerRepositoryCheck.ps1')
        $requiredDiscoveryBindings = @(
            'New-PesterConfiguration',
            'Get-ChildItem -LiteralPath $testRoot -Force -Recurse -File',
            "-ilike '*.Tests.ps1'",
            '$configuration.Run.Path = $testPath', 'caseDiscoveryCount', 'caseExecutionCount',
            'containerFileInventory', 'discoveredCaseFileInventory',
            'Pester did not report a complete unskipped pass',
            'Pester case, container, or test-file identity is incomplete',
            'candidateSnapshotSha256', 'complete-unfiltered-tests-tree'
        )
        foreach ($required in $requiredDiscoveryBindings) {
            $repositoryCheck | Should Match ([regex]::Escape($required))
        }
        $repositoryCheck|Should Match 'SetEquals'
        $repositoryCheck | Should Match 'identitySet\.Count'
    }

    # Windows 的實際模組由本機整合測試提供，既有 Pester 4 回歸不需額外下載。
    $realPesterCases = if ($IsWindows -and $env:SYP730_PESTER_620_MANIFEST) {
        @{ scenario = 'real-hidden' }
        @{ scenario = 'real-cross-file-discovery' }
        @{ scenario = 'real-data-driven' }
    }

    # Scenario: 以完整探索與逐檔執行驗證正常、獨佔、不一致及逾時的案例清冊。
    # Purpose: 驗證所有 worker 通過仍須比對基準，並在不完整或逾時後保留失敗清冊。
    It 'InterT56_executes_verified_pester_closure_and_complete_discovery_<scenario>' -TestCases @(
        @{ scenario = 'success-file' }
        @{ scenario = 'success-630' }
        @{ scenario = 'parameterized-620' }
        @{ scenario = 'parameterized-630' }
        @{ scenario = 'parameterized-duplicate-620' }
        @{ scenario = 'parameterized-duplicate-630' }
        @{ scenario = 'success-runner' }
        @{ scenario = 'parallel' }
        @{ scenario = 'exclusive' }
        @{ scenario = 'baseline-drift' }
        @{ scenario = 'baseline-error' }
        @{ scenario = 'baseline-file-drift' }
        @{ scenario = 'tampered' }
        @{ scenario = 'duplicatepath' }
        @{ scenario = 'partial' }
        @{ scenario = 'duplicate-discovery' }
        @{ scenario = 'duplicate-execution' }
        @{ scenario = 'different-identities' }
        @{ scenario = 'missing-discovered-file' }
        @{ scenario = 'skipped' }
        @{ scenario = 'notrun' }
        @{ scenario = 'empty' }
        @{ scenario = 'failed' }
        @{ scenario = 'missing-result' }
        @{ scenario = 'malformed-result' }
        @{ scenario = 'wrong-container' }
        @{ scenario = 'nonzero' }
        @{ scenario = 'timeout' }
        @{ scenario = 'inherited-pipe' }
        @{ scenario = 'cleanup-budget' }
        @{ scenario = 'deadline-at-completion' }
        @{ scenario = 'deadline-after-loop' }
        @{ scenario = 'output-quota' }
        @{ scenario = 'hard-linked-result' }
        @{ scenario = 'snapshot-changed' }
        @{ scenario = 'closure-changed' }
        $realPesterCases
    ) {
        param($scenario)
        Invoke-F3PesterFixture $scenario
    }

    # Scenario: Equal local parameterized inputs traverse each exact-version coordinator and worker.
    # Purpose: Compare unmodified case fields, ordering, classifications, inventories and their ordered-data hash.


}

# Native Pester tag selection keeps InterT57 independently runnable without rewriting the source load path.
Describe 'Authority-owned consumer source gate' -Tag 'SYP827-parameterized-pair' {
    BeforeAll { . $script:ConsumerSourceFixtureSetup }
    BeforeEach {
        Restore-GateFixtureModule
    }
    It 'InterT57_pairs_parameterized_coordinator_worker_inventories_across_versions' {
        # Given / When: This case creates both real subprocess ledgers under its own fresh local fixture root.
        $pairRoot=New-F3ObservationRoot 'parameterized-pair'
        Invoke-F3PesterFixture 'parameterized-620' -ObservationRoot $pairRoot
        Invoke-F3PesterFixture 'parameterized-630' -ObservationRoot $pairRoot
        $a=Join-Path $pairRoot 'parameterized-620';$b=Join-Path $pairRoot 'parameterized-630'
        $left=Get-Content -Raw (Join-Path $a 'ledger.json')|ConvertFrom-Json;$right=Get-Content -Raw (Join-Path $b 'ledger.json')|ConvertFrom-Json
        $inputA=Get-Content -Raw (Join-Path $a 'result.json')|ConvertFrom-Json;$inputB=Get-Content -Raw (Join-Path $b 'result.json')|ConvertFrom-Json
        # Then: no normalization of case data or classifications; run/module/closure metadata is retained separately.
        $inputA.sourceSha256|Should BeExactly $inputB.sourceSha256
        foreach($fixtureResult in @($inputA,$inputB)){$fixtureResult.checkSha256|Should BeExactly $fixtureResult.productionCheckSha256}
        $fields=@('discoveryCases','executionCases','testFileInventory','containerFileInventory','discoveredCaseFileInventory','caseDiscoveryCount','caseExecutionCount','containerCount','failedBlockCount','failedContainerCount','terminalStatus','reportedCounts','shardCaseIdentities','shardUnion','complete','errors','candidateSnapshotSha256')
        foreach($field in $fields){(ConvertTo-Json -InputObject $left.$field -Depth 20 -Compress)|Should BeExactly (ConvertTo-Json -InputObject $right.$field -Depth 20 -Compress)}
        $ordered=ConvertTo-Json -InputObject $left.executionCases -Depth 20 -Compress
        $caseHash=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($ordered))).ToLowerInvariant()
        $observations=@()
        foreach($version in @('620','630')){
            $folder=Join-Path $pairRoot ('parameterized-'+$version)
            $apis=@(Get-ChildItem $folder -Filter 'api-*.jsonl'|Get-Content|ForEach-Object{$_|ConvertFrom-Json})
            @($apis|Where-Object api -cne $(if($version-eq'620'){'Expand-NameForSkippedTest'}else{'Expand-NameFromData'})).Count|Should Be 0
            @($apis).Count|Should BeGreaterThan 0
            $calls=@(Get-ChildItem $folder -Filter 'invoke-*.jsonl'|Get-Content|ForEach-Object{$_|ConvertFrom-Json})
            @($calls|Where-Object discovery).Count|Should Be 1
            @($calls|Where-Object{-not$_.discovery-and($_.paths-join'|')-ceq'tests/Fixture.Tests.ps1'}).Count|Should Be 1
            @($calls.pid|Select-Object -Unique).Count|Should Be 2
            @($calls|Where-Object{-not$_.discovery})[0].executedBodies|Should Be 5
            $observations+=@{version=$version;api=$apis;calls=$calls}
        }
        [ordered]@{synthetic=$true;formalEquivalence=$false;orderedExecutionCasesSha256=$caseHash;comparedFields=$fields;observations=$observations}|ConvertTo-Json -Depth 20|Set-Content (Join-Path $pairRoot 'parameterized-pair.json')
        Export-F3Observation $pairRoot
    }
}


Describe 'Authority-owned consumer source gate' -Tag 'SYP827-fix5' {
    BeforeAll {
        . $script:ConsumerSourceFixtureSetup
        function Get-F5CanonicalEquality([string]$Site) {
            # Extract only the real final comparison; operands below stay ordinary in-memory text.
            $source=Get-Content -LiteralPath $script:GateModule -Raw
            $old,$new=switch($Site){
                'physical' {@('$items[0].Name-cne$name','[string]::Equals($items[0].Name,$name,[StringComparison]::Ordinal)')}
                'tree' {@('$path-cne$protected','[string]::Equals($path,$protected,[StringComparison]::Ordinal)')}
                'content' {@('$expected.Replace("`r`n","`n")-cne$actual.Replace("`r`n","`n")','[string]::Equals($expected.Replace("`r`n","`n"),$actual.Replace("`r`n","`n"),[StringComparison]::Ordinal)')}
                default {throw 'Unknown comparison site.'}
            }
            if($source.Contains($new,[StringComparison]::Ordinal)){$expression=$new;$negate=$false}
            elseif($source.Contains($old,[StringComparison]::Ordinal)){$expression=$old;$negate=$true}
            else{throw "Actual comparison site not found: $Site"}
            switch($Site){
                'physical' {$expression=$expression.Replace('$items[0].Name','$left').Replace('$name','$right')}
                'tree' {$expression=$expression.Replace('$path','$left').Replace('$protected','$right')}
                'content' {$expression=$expression.Replace('$expected','$left').Replace('$actual','$right')}
            }
            [pscustomobject]@{Expression=[scriptblock]::Create($expression);Negate=$negate}
        }
        function Test-F5Equality($Comparison,[string]$Left,[string]$Right) {
            $value=& $Comparison.Expression
            if($Comparison.Negate){return -not$value}
            [bool]$value
        }
    }

    # Scenario: Ordinary prose is compared at each actual canonical acceptance expression.
    # Purpose: Require code-point equality without constructing paths, receipts or gate inputs.
    It 'UnitT58_canonical_ordinal_<site>_<condition>' -TestCases @(
        @{site='physical';condition='same'},@{site='physical';condition='case'},@{site='physical';condition='composition'},
        @{site='tree';condition='same'},@{site='tree';condition='case'},@{site='tree';condition='composition'},
        @{site='content';condition='same'},@{site='content';condition='case'},@{site='content';condition='composition'}
    ) {
        param($site,$condition)
        # Given: Normal text only; Unicode variants never enter the filesystem or version interface.
        $left='Summer reading';$right=$left;$expected=$true
        if($condition-eq'case'){$right='summer reading';$expected=$false}
        if($condition-eq'composition'){$left="Caf$([char]0x00e9) reading";$right="Cafe$([char]0x0301) reading";$expected=$false}
        $comparison=Get-F5CanonicalEquality $site
        # When / Then: Evaluate the real final comparison, with only operands substituted in memory.
        (Test-F5Equality $comparison $left $right)|Should Be $expected
    }

    # Scenario: Only the established CRLF-to-LF exception applies to ordinary content.
    # Purpose: Preserve matching lines while rejecting the existing lone-CR precondition.
    It 'UnitT59_preserves_content_newline_<condition>' -TestCases @(
        @{condition='crlf-lf'},@{condition='lf-lf'},@{condition='lone-cr'}
    ) {
        param($condition)
        # Given: No checkout or protected filename is created by this semantic unit.
        $left="First line`nSecond line`n";$right=$left;$expected=$true
        if($condition-eq'crlf-lf'){$right=$left.Replace("`n","`r`n")}
        if($condition-eq'lone-cr'){$right="First line`rSecond line`n";$expected=$false}
        $comparison=Get-F5CanonicalEquality content
        # When / Then: The original lone-CR guard remains present and precedes final equality.
        $source=Get-Content -LiteralPath $script:GateModule -Raw
        $source.Contains('$expected-match''\r(?!\n)''-or$actual-match''\r(?!\n)''-or',[StringComparison]::Ordinal)|Should Be $true
        $accepted=($left-notmatch'\r(?!\n)'-and$right-notmatch'\r(?!\n)'-and(Test-F5Equality $comparison $left $right))
        $accepted|Should Be $expected
    }

    # Scenario: The five existing version-binding sites must use explicit Ordinal equality.
    # Purpose: White-box comparison contracts; these are static assertions, not receipt/entry proof.
    It 'UnitT60_version_ordinal_contract_<site>' -TestCases @(
        @{site='receipt';fragments=@('[string]::Equals([string]$receipt.resolvedVersion,$Version,[StringComparison]::Ordinal)')},
        @{site='loaded';fragments=@('[string]::Equals([string]$loadedPester.Version,$PesterVersion,[StringComparison]::Ordinal)')},
        @{site='discovery';fragments=@('[string]::Equals($PesterVersion,''6.2.0'',[StringComparison]::Ordinal)','[string]::Equals($PesterVersion,''6.3.0'',[StringComparison]::Ordinal)','[string]::Equals([string]$PesterModule.Version,$PesterVersion,[StringComparison]::Ordinal)')},
        @{site='api';fragments=@('[string]::Equals($PesterVersion,''6.3.0'',[StringComparison]::Ordinal)')},
        @{site='parameter';fragments=@('[string]::Equals($PesterVersion,''6.2.0'',[StringComparison]::Ordinal)','[string]::Equals($PesterVersion,''6.3.0'',[StringComparison]::Ordinal)')}
    ) {
        param($site,$fragments)
        # Given: Parse the real script; limit the assertion to the specified function or binder.
        $tokens=$null;$errors=$null
        $ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $script:RepositoryRoot 'scripts/consumer/Invoke-ConsumerRepositoryCheck.ps1'),[ref]$tokens,[ref]$errors)
        @($errors).Count|Should Be 0
        $functionName=switch($site){'receipt'{'Assert-PesterClosure'}'loaded'{'Invoke-VerifiedConsumerPester'}'discovery'{'Get-ConsumerPesterDiscoveryExpandedPath'}'api'{'Get-ConsumerPesterDiscoveryExpandedPath'}}
        $text=if($site-eq'parameter'){$ast.Extent.Text.Substring($ast.Extent.Text.IndexOf("if (`$PSBoundParameters.ContainsKey('PesterVersion')"))}else{
            @($ast.FindAll({param($node)$node-is[Management.Automation.Language.FunctionDefinitionAst]-and$node.Name-ceq$functionName},$true))[0].Extent.Text
        }
        if($site-cin@('discovery','api')){
            $functionAst=@($ast.FindAll({param($node)$node-is[Management.Automation.Language.FunctionDefinitionAst]-and$node.Name-ceq$functionName},$true))[0]
            $conditions=@($functionAst.FindAll({param($node)$node-is[Management.Automation.Language.IfStatementAst]-and$node.Clauses[0].Item1.Extent.Text.Contains("'6.3.0'",[StringComparison]::Ordinal)},$true))
            $selected=if($site-eq'discovery'){$conditions[0]}else{$conditions[-1]}
            $text=$selected.Clauses[0].Item1.Extent.Text
        }
        # When / Then: Exact version comparison must state Ordinal at every scoped call site.
        foreach($fragment in $fragments){$text.Contains($fragment,[StringComparison]::Ordinal)|Should Be $true}
    }

    # Scenario: Ordinary legal versions remain exact; unsupported, absent or other legal versions differ.
    # Purpose: ASCII characterization only; the static contracts above supply version-gate Red.
    It 'UnitT61_exact_version_characterization_<label>' -TestCases @(
        @{label='620';left='6.2.0';right='6.2.0';expected=$true},
        @{label='630';left='6.3.0';right='6.3.0';expected=$true},
        @{label='other';left='6.4.0';right='6.2.0';expected=$false},
        @{label='missing';left='';right='6.2.0';expected=$false},
        @{label='620-630';left='6.2.0';right='6.3.0';expected=$false},
        @{label='630-620';left='6.3.0';right='6.2.0';expected=$false},
        @{label='missing-630';left='';right='6.3.0';expected=$false}
    ) {
        param($label,$left,$right,$expected)
        # Given / When / Then: Normal versions exercise the shared equality semantics in memory.
        [string]::Equals($left,$right,[StringComparison]::Ordinal)|Should Be $expected
        (-not($left-cne$right))|Should Be $expected
    }
}
