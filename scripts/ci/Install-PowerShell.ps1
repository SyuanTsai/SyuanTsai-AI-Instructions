# Bootstrap using Windows PowerShell, which is part of the Windows runner image.
$ErrorActionPreference = 'Stop'
if ($env:RUNNER_ARCH -ne 'X64') { throw 'Provide a Windows x64 runner for the verified PowerShell 7.6.6 archive.' }

$version = '7.6.6'
$asset = "PowerShell-$version-win-x64.zip"
$hash = '02FE458BE20493FBDF43F61EA20610B811EE6C738AB1676C61B9CFCD1A33C860'
$cache = Join-Path $env:RUNNER_TEMP 'pwsh-cache'
$archive = Join-Path $cache $asset
$downloaded = $false
$existing = Get-Command pwsh -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
$existingVersion = 'missing'
if ($existing) {
    try {
        $existingVersion = & $existing.Source --version 2>$null
        if ($LASTEXITCODE -ne 0 -or -not $existingVersion) { $existingVersion = 'existing runtime unusable' }
    } catch {
        $existingVersion = 'existing runtime unusable'
    }
}
Write-Host "Image PowerShell: $existingVersion. Selecting the SHA-256-pinned runtime."

if (Test-Path -LiteralPath $archive) {
    $item = Get-Item -LiteralPath $archive -Force
    if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'PowerShell cache must contain a regular archive. Clear the runner PowerShell archive cache.'
    }
    if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -cne $hash) {
        Remove-Item -LiteralPath $archive -Force
    }
}
if (-not (Test-Path -LiteralPath $archive -PathType Leaf)) {
    [void][IO.Directory]::CreateDirectory($cache)
    $download = "$archive.download"
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $ProgressPreference = 'SilentlyContinue'
        Invoke-WebRequest -UseBasicParsing -Uri "https://github.com/PowerShell/PowerShell/releases/download/v$version/$asset" -OutFile $download
        if ((Get-FileHash -LiteralPath $download -Algorithm SHA256).Hash -cne $hash) { throw 'PowerShell 7.6.6 ZIP SHA-256 mismatch.' }
        Move-Item -LiteralPath $download -Destination $archive
        $downloaded = $true
    } catch {
        throw "PowerShell 7.6.6 provisioning failed. Restore the verified ZIP cache or allow downloads from GitHub Releases. $($_.Exception.Message)"
    } finally {
        if (Test-Path -LiteralPath $download) { Remove-Item -LiteralPath $download -Force }
    }
}
# Always extract the verified archive into a fresh directory, including on repeated action calls.
$install = Join-Path $env:RUNNER_TEMP ("pwsh-$version." + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $install -ErrorAction Stop | Out-Null
Expand-Archive -LiteralPath $archive -DestinationPath $install
$runtime = Join-Path $install 'pwsh.exe'
if (-not (Test-Path -LiteralPath $runtime -PathType Leaf)) { throw 'Provide the verified PowerShell 7.6.6 ZIP containing pwsh.exe.' }
$observed = & $runtime -NoLogo -NoProfile -Command '$PSVersionTable.PSVersion.ToString()'
if ($LASTEXITCODE -ne 0 -or $observed -cne $version) { throw "PowerShell 7.6.6 verification failed ($observed). Check the portable runtime and Windows x64 image." }
[IO.File]::AppendAllText($env:GITHUB_PATH, "$install`n")
[IO.File]::AppendAllText($env:GITHUB_ENV, "SYP_REQUIRED_PWSH_VERSION=$version`nSYP_REQUIRED_PWSH_SHA256=$hash`nSYP_REQUIRED_PWSH_HOME=$install`n")
Write-Host "PowerShell $version verified and provisioned from the pinned archive; downloaded=$downloaded"
