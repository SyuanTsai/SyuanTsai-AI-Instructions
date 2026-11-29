$script:InstallScript = Join-Path $PSScriptRoot '..\scripts\install-ai-instructions-bootstrap.ps1'
$script:InstalledBootstrapScript = Join-Path $PSScriptRoot '..\scripts\bootstrap-ai-instructions-installed.ps1'
$script:TestPowerShellExecutable = (Get-Process -Id $PID).Path
Import-Module (Join-Path $PSScriptRoot '..\scripts\ai-instructions-runtime-contract.psm1') -Force

function New-InstallerSourceArchive {
    param(
        [Parameter(Mandatory = $true)][string] $SourceRoot,
        [Parameter(Mandatory = $true)][string] $ArchivePath,
        [switch] $Unrelated
    )

    Add-Type -AssemblyName System.IO.Compression -ErrorAction Stop
    Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
    $parent = Split-Path -Parent $ArchivePath
    New-Item -ItemType Directory -Force -Path $parent | Out-Null
    $stream = [System.IO.File]::Open($ArchivePath,[System.IO.FileMode]::Create,[System.IO.FileAccess]::Write,[System.IO.FileShare]::None)
    try {
        $archive = New-Object System.IO.Compression.ZipArchive($stream,[System.IO.Compression.ZipArchiveMode]::Create,$false)
        try {
            if ($Unrelated) {
                $entry = $archive.CreateEntry('unrelated-root/README.md')
                $entry.LastWriteTime=[DateTimeOffset]::new(2000,1,1,0,0,0,[TimeSpan]::Zero)
                $writer = New-Object System.IO.StreamWriter($entry.Open(),(New-Object System.Text.UTF8Encoding($false)))
                try { $writer.Write("# Unrelated archive fixture`n") }
                finally { $writer.Dispose() }
            }
            else {
                $sourceRootPath = [System.IO.Path]::GetFullPath($SourceRoot).TrimEnd([char[]]@('\','/'))
                $sourceFiles = @(Get-ChildItem -LiteralPath (Join-Path $sourceRootPath 'scripts'),(Join-Path $sourceRootPath 'catalog') -Recurse -File)
                $authorityPath=Join-Path $sourceRootPath 'instructions/common/bootstrap-section.md'
                if(Test-Path -LiteralPath $authorityPath -PathType Leaf){$sourceFiles += @(Get-Item -LiteralPath $authorityPath)}
                $sourceFiles += @(Get-ChildItem -LiteralPath $sourceRootPath -File | Where-Object { $_.Name -in @('LICENSE','NOTICE','LICENSE-SCOPE.md','PROVENANCE.md','THIRD_PARTY_NOTICES.md','licensing-scope.json') })
                foreach ($file in @($sourceFiles | Sort-Object FullName)) {
                    $relativePath = if($file.FullName.StartsWith($sourceRootPath + [IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)){$file.FullName.Substring($sourceRootPath.Length).TrimStart([char[]]@('\','/')).Replace('\','/')}else{'instructions/common/bootstrap-section.md'}
                    $entry = $archive.CreateEntry("candidate-root/$relativePath")
                    $entry.LastWriteTime=[DateTimeOffset]::new(2000,1,1,0,0,0,[TimeSpan]::Zero)
                    $sourceStream = [System.IO.File]::OpenRead($file.FullName)
                    $output = $entry.Open()
                    try { $sourceStream.CopyTo($output) }
                    finally { $output.Dispose(); $sourceStream.Dispose() }
                }
            }
        }
        finally { $archive.Dispose() }
    }
    finally { $stream.Dispose() }

    return (Get-FileHash -LiteralPath $ArchivePath -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Initialize-InstallerIsolatedProcessEnvironment {
    param([Parameter(Mandatory = $true)][string] $IsolatedHome)

    $userProfile=$IsolatedHome+'-process-environment'
    $roamingData=Join-Path $userProfile 'AppData\Roaming'
    $localData=Join-Path $userProfile 'AppData\Local'
    $xdgConfig=Join-Path $userProfile 'xdg\config'
    $xdgData=Join-Path $userProfile 'xdg\data'
    $xdgCache=Join-Path $userProfile 'xdg\cache'
    New-Item -ItemType Directory -Force -Path $IsolatedHome,$roamingData,$localData,$xdgConfig,$xdgData,$xdgCache|Out-Null
    return [pscustomobject]@{
        Home=$IsolatedHome
        UserProfile=$userProfile
        AppData=$roamingData
        LocalAppData=$localData
        XdgConfig=$xdgConfig
        XdgData=$xdgData
        XdgCache=$xdgCache
    }
}

function Invoke-InstallScript {
    param(
        [Parameter(Mandatory = $true)][string] $RepositoryRoot,
        [Parameter(Mandatory = $true)][string] $CodexHome,
        [string[]] $ExcludedRepositoryUrls = @(),
        [string[]] $ExcludedRepositoryPaths = @(),
        [string] $IsolatedUserHome,
        [ValidateSet('Auto','V2V4','V3V5')][string] $WriterSchema='Auto',
        [AllowNull()][string] $CapabilityEvidence,
        [switch] $ClearCapabilityEvidence,
        [AllowNull()][string] $CapabilityEvidenceEnvironment
    )

    $sourceCommit = (@(& git -C $RepositoryRoot rev-parse HEAD) -join '').Trim()
    $archivePath = Join-Path (Split-Path -Parent $CodexHome) ((Split-Path -Leaf $CodexHome) + '-source.zip')
    $archiveSha256 = New-InstallerSourceArchive -SourceRoot $RepositoryRoot -ArchivePath $archivePath
    $arguments = @(
        '-NoProfile','-ExecutionPolicy','Bypass','-File',$script:InstallScript,
        '-RepositoryRoot',$RepositoryRoot,'-CodexHome',$CodexHome,
        '-Acquisition','github-codeload',
        '-SourceRepository','https://github.com/SyuanTsai/SyuanTsai-AI-Instructions.git',
        '-SourceCommit',$sourceCommit,
        '-ArchiveSha256',$archiveSha256,
        '-SourceArchivePath',$archivePath,
        '-WriterSchema',$WriterSchema
    )
    if($PSBoundParameters.ContainsKey('CapabilityEvidence')){$arguments+=@('-CapabilityEvidence',$CapabilityEvidence)}
    if($ClearCapabilityEvidence){$arguments+='-ClearCapabilityEvidence'}
    if ($ExcludedRepositoryUrls.Count -gt 0) {
        $arguments += '-ExcludedRepositoryUrls'
        foreach ($repositoryUrl in $ExcludedRepositoryUrls) { $arguments += $repositoryUrl }
    }
    if ($ExcludedRepositoryPaths.Count -gt 0) {
        $arguments += '-ExcludedRepositoryPaths'
        foreach ($repositoryPath in $ExcludedRepositoryPaths) { $arguments += $repositoryPath }
    }

    if([string]::IsNullOrWhiteSpace($IsolatedUserHome)){
        $output = & $script:TestPowerShellExecutable @arguments 2>&1
        $exitCode=$LASTEXITCODE
    }
    else{
        $isolatedEnvironment=Initialize-InstallerIsolatedProcessEnvironment -IsolatedHome $IsolatedUserHome
        $start=[Diagnostics.ProcessStartInfo]::new($script:TestPowerShellExecutable)
        $start.UseShellExecute=$false;$start.CreateNoWindow=$true;$start.RedirectStandardInput=$true;$start.RedirectStandardOutput=$true;$start.RedirectStandardError=$true
        foreach($argument in @('-NonInteractive')+$arguments){[void]$start.ArgumentList.Add([string]$argument)}
        $start.Environment['HOME']=$isolatedEnvironment.Home;$start.Environment['USERPROFILE']=$isolatedEnvironment.UserProfile;$start.Environment['CODEX_HOME']=$CodexHome
        $start.Environment['APPDATA']=$isolatedEnvironment.AppData;$start.Environment['LOCALAPPDATA']=$isolatedEnvironment.LocalAppData
        $start.Environment['XDG_CONFIG_HOME']=$isolatedEnvironment.XdgConfig;$start.Environment['XDG_DATA_HOME']=$isolatedEnvironment.XdgData;$start.Environment['XDG_CACHE_HOME']=$isolatedEnvironment.XdgCache
        [void]$start.Environment.Remove('AI_INSTRUCTIONS_CAPABILITY_EVIDENCE')
        if($PSBoundParameters.ContainsKey('CapabilityEvidenceEnvironment')){$start.Environment['AI_INSTRUCTIONS_CAPABILITY_EVIDENCE']=$CapabilityEvidenceEnvironment}
        $process=[Diagnostics.Process]::new();$process.StartInfo=$start
        try{
            if(-not$process.Start()){throw 'Failed to start isolated installer child process.'}
            $process.StandardInput.Close();$stdoutTask=$process.StandardOutput.ReadToEndAsync();$stderrTask=$process.StandardError.ReadToEndAsync();$process.WaitForExit()
            $output=@($stdoutTask.GetAwaiter().GetResult(),$stderrTask.GetAwaiter().GetResult())|Where-Object{-not[string]::IsNullOrEmpty($_)}
            $exitCode=$process.ExitCode
        }finally{$process.Dispose()}
    }
    if ($exitCode -ne 0) {
        throw "Install script failed: $($output -join [Environment]::NewLine)"
    }
    return $output
}

function Invoke-InstallExpectFailure {
    param(
        [string]$RepositoryRoot,
        [string]$CodexHome,
        [switch]$GitCheckout,
        [switch]$InvalidArchiveHash,
        [switch]$UnrelatedArchive,
        [string]$ExpectedCurrentCommit,
        [string]$ExpectedUpdateMode,
        [string]$ExpectedUpdateChannel,
        [string]$ExpectedUpdateRef
    )
    $arguments = @('-NoProfile','-ExecutionPolicy','Bypass','-File',$script:InstallScript,'-RepositoryRoot',$RepositoryRoot,'-CodexHome',$CodexHome)
    if (-not $GitCheckout) {
        $sourceCommit = (@(& git -C $RepositoryRoot rev-parse HEAD) -join '').Trim()
        $archivePath = Join-Path (Split-Path -Parent $CodexHome) ((Split-Path -Leaf $CodexHome) + '-source.zip')
        $archiveSha256 = New-InstallerSourceArchive -SourceRoot $RepositoryRoot -ArchivePath $archivePath -Unrelated:$UnrelatedArchive
        if ($InvalidArchiveHash) { $archiveSha256 = ('0' * 64) }
        $arguments += @(
            '-Acquisition','github-codeload',
            '-SourceRepository','https://github.com/SyuanTsai/SyuanTsai-AI-Instructions.git',
            '-SourceCommit',$sourceCommit,
            '-ArchiveSha256',$archiveSha256,
            '-SourceArchivePath',$archivePath
        )
    }
    if (-not [string]::IsNullOrWhiteSpace($ExpectedCurrentCommit)) { $arguments += @('-ExpectedCurrentCommit',$ExpectedCurrentCommit) }
    if (-not [string]::IsNullOrWhiteSpace($ExpectedUpdateMode)) { $arguments += @('-ExpectedUpdateMode',$ExpectedUpdateMode) }
    if (-not [string]::IsNullOrWhiteSpace($ExpectedUpdateChannel)) { $arguments += @('-ExpectedUpdateChannel',$ExpectedUpdateChannel) }
    if (-not [string]::IsNullOrWhiteSpace($ExpectedUpdateRef)) { $arguments += @('-ExpectedUpdateRef',$ExpectedUpdateRef) }
    $output = & $script:TestPowerShellExecutable @arguments 2>&1
    return [pscustomobject]@{ ExitCode=$LASTEXITCODE; Output=($output -join [Environment]::NewLine) }
}

function Set-TestText {
    param([Parameter(Mandatory = $true)][string] $Path,[Parameter(Mandatory = $true)][string] $Value)
    $parent = Split-Path -Parent $Path
    if (-not [string]::IsNullOrWhiteSpace($parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
    [System.IO.File]::WriteAllText($Path, $Value, (New-Object System.Text.UTF8Encoding($false)))
}

function Set-TestJson {
    param([string]$Path,[object]$Document)
    Set-TestText -Path $Path -Value (($Document | ConvertTo-Json -Depth 20).Replace("`r`n","`n") + "`n")
}

function Set-TestInstalledHistoricalPlatformRuntimeApi {
    param(
        [Parameter(Mandatory=$true)][string]$CodexHome,
        [AllowNull()][string]$HistoricalCommit
    )
    $runtimeRoot=Join-Path $CodexHome 'hooks\ai-instructions-runtime'
    $manifestPath=Join-Path $runtimeRoot 'platform-runtime.psd1'
    $manifestText=[IO.File]::ReadAllText($manifestPath)
    foreach($functionName in @('Confirm-PlatformDirectoryDurability','Assert-PlatformPowerShellRuntime')){
        $line="        '$functionName',`n"
        if(-not$manifestText.Contains($line)){throw "Installed platform runtime test fixture is missing '$functionName'."}
        $manifestText=$manifestText.Replace($line,'')
    }
    [IO.File]::WriteAllText($manifestPath,$manifestText,[Text.UTF8Encoding]::new($false))

    $bundlePath=Join-Path $runtimeRoot 'runtime-bundle.json'
    $configurationPath=Join-Path $CodexHome 'ai-instructions-sync.json'
    $bundle=Get-Content -Raw -Encoding UTF8 -LiteralPath $bundlePath|ConvertFrom-Json
    $configuration=Get-Content -Raw -Encoding UTF8 -LiteralPath $configurationPath|ConvertFrom-Json
    if(-not[string]::IsNullOrWhiteSpace($HistoricalCommit)){
        $bundle.commit=$HistoricalCommit
        $configuration.catalog.ref=$HistoricalCommit
    }
    $bundle.inventory=@(Get-AiInstructionsRuntimeInventory -RuntimeRoot $runtimeRoot)
    $bundle.inventorySha256=Get-AiInstructionsRuntimeInventorySha256V3 -Inventory $bundle.inventory
    $bundle.platformRuntime.manifestSha256=Get-AiInstructionsFileSha256 -Path $manifestPath
    Set-TestJson -Path $bundlePath -Document $bundle
    Set-TestJson -Path $configurationPath -Document $configuration
}

function Copy-TestInstallerBootstrapAuthority {
    param([Parameter(Mandatory=$true)][string]$SourceRoot,[Parameter(Mandatory=$true)][string]$DestinationRoot)
    $destination=Join-Path $DestinationRoot 'instructions\common\bootstrap-section.md'
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $destination)|Out-Null
    Copy-Item -LiteralPath (Join-Path $SourceRoot 'instructions\common\bootstrap-section.md') -Destination $destination -Force
}

function Get-TestRenderedBootstrapSectionBytes {
    param([Parameter(Mandatory=$true)][string]$RepositoryRoot)

    $os=if([Runtime.InteropServices.RuntimeInformation]::IsOSPlatform([Runtime.InteropServices.OSPlatform]::Windows)){'windows'}elseif([Runtime.InteropServices.RuntimeInformation]::IsOSPlatform([Runtime.InteropServices.OSPlatform]::OSX)){'macos'}else{'linux'}
    $powerShellPath=[IO.Path]::GetFullPath((Join-Path $PSHOME $(if($os-ceq'windows'){'pwsh.exe'}else{'pwsh'})))
    $receipt=[pscustomobject]@{
        os=$os
        runtime=[pscustomobject]@{powerShellExecutablePath=$powerShellPath}
        capabilities=@([pscustomobject]@{
            name='powershell-runtime'
            status='available'
            evidence=@("Physical pwsh identity and version probe passed: $powerShellPath")
        })
    }
    [byte[]]$bytes=Get-AiInstructionsBootstrapSectionBytes `
        -TemplateBytes ([IO.File]::ReadAllBytes((Join-Path $RepositoryRoot 'instructions/common/bootstrap-section.md'))) `
        -CapabilityReceipt $receipt
    return ,$bytes
}

function Invoke-TestAgentEnvironmentEntryWithExclusiveLockProbe {
    param(
        [Parameter(Mandatory=$true)][string]$EntryPath,
        [Parameter(Mandatory=$true)][string]$CodexHome,
        [Parameter(Mandatory=$true)][string]$UserHome,
        [Parameter(Mandatory=$true)][string]$InstallLockPath
    )
    $powershell=[PowerShell]::Create()
    try {
        [void]$powershell.AddCommand($EntryPath).AddParameter('CodexHome',$CodexHome).AddParameter('UserHome',$UserHome).AddParameter('Apply').AddParameter('OutputFormat','Json')
        $entryOutput=@($powershell.Invoke()|ForEach-Object{[string]$_})
        $entryHadErrors=$powershell.HadErrors
        $powershell.Commands.Clear()
        $escapedInstallLockPath=$InstallLockPath.Replace("'","''")
        [void]$powershell.AddScript(@"
`$exclusive=`$null
try {
    `$exclusive=[IO.File]::Open('$escapedInstallLockPath',[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
    'exclusive-acquired'
}
finally { if (`$null-ne`$exclusive) { `$exclusive.Dispose() } }
"@)
        $exclusiveOutput=@($powershell.Invoke()|ForEach-Object{[string]$_})
        return [pscustomobject]@{EntryOutput=$entryOutput;EntryHadErrors=$entryHadErrors;ExclusiveOutput=$exclusiveOutput;ProbeHadErrors=$powershell.HadErrors}
    }
    finally{$powershell.Dispose()}
}

function Remove-TestAnsiControlSequence {
    param([AllowEmptyString()][string]$Text)
    $textWithoutAnsi = $Text -replace '\x1b\[[0-?]*[ -/]*[@-~]',''
    $textWithoutAnsi = $textWithoutAnsi -replace '\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)',''
    return ($textWithoutAnsi -replace '\x1b','')
}

function ConvertTo-TestComparableText {
    param([AllowEmptyString()][string]$Text)
    return ((Remove-TestAnsiControlSequence $Text) -replace '\s','')
}

function ConvertTo-TestNormalizedDiagnosticText {
    param([AllowEmptyString()][string]$Text)
    return ((Remove-TestAnsiControlSequence $Text) -replace '\s+',' ').Trim()
}

function New-InstallerFailpointCandidate {
    param([Parameter(Mandatory = $true)][string]$SourceRoot,[Parameter(Mandatory = $true)][string]$DestinationRoot)
    New-Item -ItemType Directory -Force -Path $DestinationRoot|Out-Null
    Copy-Item -LiteralPath (Join-Path $SourceRoot 'scripts'),(Join-Path $SourceRoot 'catalog') -Destination $DestinationRoot -Recurse
    Copy-TestInstallerBootstrapAuthority -SourceRoot $SourceRoot -DestinationRoot $DestinationRoot
    foreach($leaf in @('LICENSE','NOTICE','LICENSE-SCOPE.md','PROVENANCE.md','THIRD_PARTY_NOTICES.md','licensing-scope.json')){
        Copy-Item -LiteralPath (Join-Path $SourceRoot $leaf) -Destination (Join-Path $DestinationRoot $leaf)
    }
    foreach($relative in @('bootstrap-ai-instructions-installed.ps1','update-ai-instructions.ps1','update-agent-environment.ps1','cleanup-ai-instructions-pollution.ps1','safe-zip.psm1')){
        [IO.File]::AppendAllText((Join-Path $DestinationRoot "scripts\$relative"),"`n# failpoint candidate: $relative`n",[Text.UTF8Encoding]::new($false))
    }
}

function Get-InstallerStateSnapshot {
    param([Parameter(Mandatory = $true)][string]$RepositoryRoot,[Parameter(Mandatory = $true)][string]$CodexHome)
    Import-Module (Join-Path $RepositoryRoot 'scripts\platform-runtime.psd1') -Force
    Import-Module (Join-Path $RepositoryRoot 'scripts\ai-instructions-install-transaction.psm1') -Force
    $missingFile=[pscustomobject][ordered]@{exists=$false;sha256=$null;length=$null;identity=$null;permissions=$null}
    $missingDirectory=[pscustomobject][ordered]@{exists=$false;identity=$null;inventorySha256=$null;entryCount=$null;permissions=$null}
    $states=[ordered]@{}
    foreach($leaf in @('bootstrap-ai-instructions.ps1','update-ai-instructions.ps1','update-agent-environment.ps1','cleanup-ai-instructions-pollution.ps1')){$states["hooks/$leaf"]=$missingFile}
    $states['hooks/ai-instructions-runtime']=$missingDirectory
    foreach($leaf in @('ai-instructions-sync.json','AGENTS.md','hooks.json')){$states[$leaf]=$missingFile}
    if(-not(Test-Path -LiteralPath $CodexHome -PathType Container)){return ($states|ConvertTo-Json -Depth 20 -Compress)}
    $root=Open-PlatformDirectory -Root $CodexHome -RootOnly
    $hooks=$null
    try{
        foreach($leaf in @('ai-instructions-sync.json','AGENTS.md','hooks.json')){
            $states[$leaf]=Get-AiInstructionsInstallFileState -ParentLease $root -Leaf $leaf -LiteralPath (Join-Path $CodexHome $leaf) -PlatformOs windows
        }
        if(Test-Path -LiteralPath (Join-Path $CodexHome 'hooks') -PathType Container){
            $hooks=Open-PlatformDirectory -Root $CodexHome -RelativePath hooks
            foreach($leaf in @('bootstrap-ai-instructions.ps1','update-ai-instructions.ps1','update-agent-environment.ps1','cleanup-ai-instructions-pollution.ps1')){
                $states["hooks/$leaf"]=Get-AiInstructionsInstallFileState -ParentLease $hooks -Leaf $leaf -LiteralPath (Join-Path $CodexHome "hooks\$leaf") -PlatformOs windows
            }
            $states['hooks/ai-instructions-runtime']=Get-AiInstructionsInstallDirectoryState -ParentLease $hooks -Leaf ai-instructions-runtime -LiteralPath (Join-Path $CodexHome 'hooks\ai-instructions-runtime')
        }
    }
    finally{if($null-ne$hooks){$hooks.Dispose()};$root.Dispose()}
    return ($states|ConvertTo-Json -Depth 20 -Compress)
}

function Get-InstallerFullTreeSnapshot {
    param(
        [Parameter(Mandatory=$true)][string]$Root,
        [string[]]$ExcludedRelativePathPatterns=@()
    )
    if(-not(Test-Path -LiteralPath $Root)){return '<root-absent>'}
    $rootPath=[IO.Path]::GetFullPath($Root).TrimEnd([char[]]@('\','/'))
    $entries=New-Object System.Collections.Generic.List[string]
    foreach($item in @((Get-Item -Force -LiteralPath $rootPath)) + @(Get-ChildItem -Force -LiteralPath $rootPath -Recurse)){
        $relative=if($item.FullName-ceq$rootPath){'.'}else{$item.FullName.Substring($rootPath.Length).TrimStart([char[]]@('\','/')).Replace('\','/')}
        $excluded=$false
        foreach($pattern in $ExcludedRelativePathPatterns){if($relative-cmatch$pattern){$excluded=$true;break}}
        if($excluded){continue}
        $kind=if(($item.Attributes-band[IO.FileAttributes]::ReparsePoint)-ne0){'reparse'}elseif($item.PSIsContainer){'directory'}else{'file'}
        $hash=if($kind-ceq'file'){(Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256).Hash.ToLowerInvariant()}else{'-'}
        $entries.Add("$relative`t$kind`t$([int64]$item.Attributes)`t$hash")
    }
    $values=$entries.ToArray();[Array]::Sort($values,[StringComparer]::Ordinal)
    return ($values-join"`n")
}

function Get-InstallerAppliedSnapshotFromTransaction {
    param([Parameter(Mandatory = $true)][string]$CodexHome,[Parameter(Mandatory = $true)][string]$OriginalSnapshot)
    $store=Join-Path $CodexHome '.ai-instructions-txn'
    $transactions=@(Get-ChildItem -LiteralPath $store -Directory -Force -ErrorAction SilentlyContinue)
    if($transactions.Count-ne1){return $null}
    $journal=$null
    foreach($leaf in @('journal.json','journal.prev','journal.stage')){
        $path=Join-Path $transactions[0].FullName $leaf
        if(-not(Test-Path -LiteralPath $path -PathType Leaf)){continue}
        try{$journal=ConvertFrom-AiInstructionsInstallJournalV1Json -Json (Get-Content -Raw -Encoding UTF8 -LiteralPath $path) -ExpectedTransactionId $transactions[0].Name;break}catch{}
    }
    if($null-eq$journal){return $null}
    $snapshot=$OriginalSnapshot|ConvertFrom-Json
    foreach($operation in @($journal.operations)){
        $key=[string]$operation.targetRelativePath
        if([string]$operation.kind -in @('swap-directory','create-directory')){
            $value=[pscustomobject][ordered]@{exists=[bool]$operation.applied.exists;identity=$operation.applied.identity;inventorySha256=$operation.applied.inventorySha256;entryCount=$operation.applied.entryCount;permissions=$null}
        }
        else{
            $value=[pscustomobject][ordered]@{exists=[bool]$operation.applied.exists;sha256=$operation.applied.sha256;length=$operation.applied.length;identity=$operation.applied.identity;permissions=$null}
        }
        $snapshot.PSObject.Properties[$key].Value=$value
    }
    return ($snapshot|ConvertTo-Json -Depth 20 -Compress)
}

function Get-InstallerTransactionRecoveryState {
    param([Parameter(Mandatory = $true)][string]$RepositoryRoot,[Parameter(Mandatory = $true)][string]$CodexHome)
    $store=Join-Path $CodexHome '.ai-instructions-txn'
    $transactions=@(Get-ChildItem -LiteralPath $store -Force -ErrorAction SilentlyContinue)
    if($transactions.Count-eq0){return [pscustomobject]@{RecoveryAction='no-transaction';JournalPhase=$null;Journal=$null;TransactionPath=$null}}
    if($transactions.Count-ne1){throw "Expected one installer transaction, found $($transactions.Count)."}
    $entry=$transactions[0]
    $entryKind=if($entry.PSIsContainer -and ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) -eq 0){'directory'}else{'other'}
    $readJournalEntry={param($Leaf)
        $path=Join-Path $entry.FullName $Leaf
        if(-not(Test-Path -LiteralPath $path)){return [pscustomobject]@{Kind=$null;Json=$null}}
        $item=Get-Item -Force -LiteralPath $path
        if($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0){return [pscustomobject]@{Kind='other';Json=$null}}
        return [pscustomobject]@{Kind='file';Json=(Get-Content -Raw -Encoding UTF8 -LiteralPath $path)}
    }
    $journal=&$readJournalEntry 'journal.json'
    $previous=&$readJournalEntry 'journal.prev'
    $classification=Get-AiInstructionsInstallTransactionClassification -Name $entry.Name -EntryKind $entryKind -JournalEntryKind $journal.Kind -JournalJson $journal.Json -PreviousJournalEntryKind $previous.Kind -PreviousJournalJson $previous.Json
    $disposition=Get-AiInstructionsInstallTransactionDisposition -Classification ([string]$classification.classification) -Component installer
    if([string]$disposition.action-cne'recover'){
        return [pscustomobject]@{RecoveryAction=[string]$disposition.action;JournalPhase=$null;Journal=$classification.journal;TransactionPath=$entry.FullName}
    }
    Import-Module (Join-Path $RepositoryRoot 'scripts\platform-runtime.psd1') -Force
    Import-Module (Join-Path $RepositoryRoot 'scripts\ai-instructions-install-transaction.psm1') -Force
    $transactionLease=Open-PlatformDirectory -Root $CodexHome -RelativePath ('.ai-instructions-txn/'+$entry.Name)
    try{
        $observations=Get-AiInstructionsInstallRecoveryObservations -Journal $classification.journal -CodexHome $CodexHome -TransactionLease $transactionLease -TransactionPath $entry.FullName
        $decision=Get-AiInstructionsInstallRecoveryDecision -Journal $classification.journal -Observations $observations
        return [pscustomobject]@{RecoveryAction=[string]$decision.action;JournalPhase=[string]$classification.journal.phase;Journal=$classification.journal;TransactionPath=$entry.FullName}
    }
    finally{$transactionLease.Dispose()}
}

function Invoke-InstallerRecoveryMutationProbe {
    param(
        [Parameter(Mandatory = $true)][string]$InstallerScript,
        [Parameter(Mandatory = $true)][string]$RepositoryRoot,
        [Parameter(Mandatory = $true)][string]$CodexHome,
        [Parameter(Mandatory = $true)][string]$SourceCommit,
        [Parameter(Mandatory = $true)][string]$ArchiveSha256,
        [Parameter(Mandatory = $true)][string]$ArchivePath,
        [Parameter(Mandatory = $true)][string]$MutationPath,
        [Parameter(Mandatory = $true)][string]$ExternalText,
        [Parameter(Mandatory = $true)][bool]$ExternalReadOnly,
        [Parameter(Mandatory = $true)][string]$ProbeRoot
    )
    $wrapperPath=Join-Path $ProbeRoot ('recovery-mutation-'+[Guid]::NewGuid().ToString('N')+'.ps1')
    $resultPath=Join-Path $ProbeRoot ('recovery-mutation-'+[Guid]::NewGuid().ToString('N')+'.txt')
    Set-TestText -Path $wrapperPath -Value @'
param(
    [Parameter(Mandatory = $true)][string]$InstallerScript,
    [Parameter(Mandatory = $true)][string]$RepositoryRoot,
    [Parameter(Mandatory = $true)][string]$CodexHome,
    [Parameter(Mandatory = $true)][string]$SourceCommit,
    [Parameter(Mandatory = $true)][string]$ArchiveSha256,
    [Parameter(Mandatory = $true)][string]$ArchivePath,
    [Parameter(Mandatory = $true)][string]$MutationPath,
    [Parameter(Mandatory = $true)][string]$ExternalText,
    [Parameter(Mandatory = $true)][int]$ExternalReadOnlyFlag,
    [Parameter(Mandatory = $true)][string]$ResultPath
)
$recoveryLine=@(
    Select-String -LiteralPath $InstallerScript -Pattern '^\s*Invoke-AiInstructionsInstallRecoveryPlan -Journal \$record\.Classification\.journal' |
        Select-Object -First 1 -ExpandProperty LineNumber
)
if($recoveryLine.Count-ne1){throw 'Could not locate the installer recovery mutation boundary.'}
$global:RecoveryMutationPath=$MutationPath
$global:RecoveryMutationText=$ExternalText
$global:RecoveryMutationReadOnly=($ExternalReadOnlyFlag-ne0)
$breakpoint=Set-PSBreakpoint -Script $InstallerScript -Line $recoveryLine[0] -Action {
    if(Test-Path -LiteralPath $global:RecoveryMutationPath -PathType Leaf){
        (Get-Item -Force -LiteralPath $global:RecoveryMutationPath).IsReadOnly=$false
        [IO.File]::Delete($global:RecoveryMutationPath)
    }
    [IO.File]::WriteAllText($global:RecoveryMutationPath,$global:RecoveryMutationText,[Text.UTF8Encoding]::new($false))
    (Get-Item -Force -LiteralPath $global:RecoveryMutationPath).IsReadOnly=$global:RecoveryMutationReadOnly
}

try{
    try{
        & $InstallerScript -RepositoryRoot $RepositoryRoot -CodexHome $CodexHome `
            -Acquisition github-codeload -SourceRepository 'https://github.com/SyuanTsai/SyuanTsai-AI-Instructions.git' `
            -SourceCommit $SourceCommit -ArchiveSha256 $ArchiveSha256 -SourceArchivePath $ArchivePath|Out-Null
        $exitCode=0;$message='';$inner=''
    }
    catch{
        $exitCode=1;$message=$_.Exception.Message
        $inner=if($null-ne$_.Exception.InnerException){$_.Exception.InnerException.Message}else{''}
    }
}
finally{
    Remove-PSBreakpoint -Breakpoint $breakpoint -ErrorAction SilentlyContinue
    Remove-Variable RecoveryMutationPath,RecoveryMutationText,RecoveryMutationReadOnly -Scope Global -ErrorAction SilentlyContinue
}
[IO.File]::WriteAllText($ResultPath,(@($exitCode,$message,$inner)-join"`n"),[Text.UTF8Encoding]::new($false))
'@
    $arguments=@(
        '-NoProfile','-ExecutionPolicy','Bypass','-File',$wrapperPath,
        '-InstallerScript',$InstallerScript,'-RepositoryRoot',$RepositoryRoot,'-CodexHome',$CodexHome,
        '-SourceCommit',$SourceCommit,'-ArchiveSha256',$ArchiveSha256,'-ArchivePath',$ArchivePath,
        '-MutationPath',$MutationPath,'-ExternalText',$ExternalText,
        '-ExternalReadOnlyFlag',$(if($ExternalReadOnly){'1'}else{'0'}),'-ResultPath',$resultPath
    )
    $output=& $script:TestPowerShellExecutable @arguments 2>&1
    if($LASTEXITCODE-ne0){throw "Recovery mutation probe failed: $($output-join[Environment]::NewLine)"}
    return Get-Content -Raw -LiteralPath $resultPath
}
