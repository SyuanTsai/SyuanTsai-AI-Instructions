[CmdletBinding()]
param([Parameter(Mandatory)][string]$Tools)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
Import-Module (Join-Path $PSScriptRoot 'RunnerPrerequisites.psm1')
. (Join-Path $PSScriptRoot 'Invoke-RunnerTerminal.ps1')

function Add-RunnerPath([string]$Directory) {
    $env:PATH = $Directory + [IO.Path]::PathSeparator + $env:PATH
    if ($env:GITHUB_PATH) { Add-Content -LiteralPath $env:GITHUB_PATH -Value $Directory -Encoding utf8 }
}

function New-RunnerToolLink([string]$Name, [string]$Target) {
    $directory = Join-Path $env:RUNNER_TEMP "ci-tool-$Name-$([guid]::NewGuid().ToString('N'))"
    [void][IO.Directory]::CreateDirectory($directory)
    $link = Join-Path $directory $Name
    New-Item -ItemType SymbolicLink -Path $link -Target $Target | Out-Null
    $link
}

function Invoke-Checked([string]$Executable, [string[]]$Arguments) {
    $application = Get-Command $Executable -CommandType Application -ErrorAction Stop | Select-Object -First 1
    & $application.Source @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Executable exited with status $LASTEXITCODE." }
}

function Install-LinuxRunnerPackage([string]$Package) {
    if (-not $script:AptUpdated) {
        Invoke-Checked sudo @('-n', 'apt-get', 'update')
        $script:AptUpdated = $true
    }
    Invoke-Checked sudo @('-n', 'apt-get', 'install', '-y', '--reinstall', $Package)
    Invoke-Checked dpkg-query @('-W', '-f=${Package} ${Version}\n', $Package)
}

function Install-MacRunnerRealpath {
    $installed = & brew list --versions coreutils
    $operation = if ($LASTEXITCODE -eq 0 -and $installed) { 'reinstall' } else { 'install' }
    Invoke-Checked brew @($operation, 'coreutils')
    $prefix = Invoke-Checked brew @('--prefix', 'coreutils')
    $realpath = Join-Path $prefix 'libexec/gnubin/realpath'
    if (-not (Test-Path -LiteralPath $realpath -PathType Leaf)) {
        throw 'Homebrew coreutils did not provide realpath.'
    }
    $link = New-RunnerToolLink realpath $realpath
    Add-RunnerPath (Split-Path -Parent $link)
    Invoke-Checked brew @('list', '--versions', 'coreutils')
}

function Install-PinnedChocolateyPackage([string]$Package, [string]$Version) {
    Invoke-Checked choco @('install', $Package, "--version=$Version", '--force', '--yes', '--no-progress')
}

function Install-PinnedBrewFormula([string]$Formula, [string]$Version) {
    $tap = 'ci/runner-prerequisites'
    $previous = $env:HOMEBREW_NO_INSTALL_FROM_API
    $env:HOMEBREW_NO_INSTALL_FROM_API = '1'
    try {
        if ((Invoke-Checked brew @('tap')) -notcontains 'homebrew/core') {
            Invoke-Checked brew @('tap', '--force', 'homebrew/core') | Out-Host
        }
        if ((Invoke-Checked brew @('tap')) -notcontains $tap) {
            Invoke-Checked brew @('tap-new', '--no-git', $tap) | Out-Host
        }
        # Use the historical formula, including its upstream source checksum.
        $formulaRoot = Join-Path (Invoke-Checked brew @('--repository', $tap)) 'Formula'
        $formulaNames = @("$Formula@$Version.rb", "$(($Formula -split '@')[0])@$Version.rb")
        $recipe = Get-ChildItem -LiteralPath $formulaRoot -File -ErrorAction SilentlyContinue |
            Where-Object Name -In $formulaNames | Select-Object -First 1
        if (-not $recipe) {
            Invoke-Checked brew @('extract', "--version=$Version", "homebrew/core/$Formula", $tap) | Out-Host
            $recipe = Get-ChildItem -LiteralPath $formulaRoot -File |
                Where-Object Name -In $formulaNames | Select-Object -First 1
        }
        if (-not $recipe) { throw "Homebrew did not produce the $Formula $Version recipe." }
        $qualified = "$tap/$($recipe.BaseName)"
        $installed = & brew list --versions $qualified
        $operation = if ($LASTEXITCODE -eq 0 -and $installed) { 'reinstall' } else { 'install' }
        Invoke-Checked brew @($operation, $qualified) | Out-Host
        Invoke-Checked brew @('--prefix', $qualified)
    } finally {
        $env:HOMEBREW_NO_INSTALL_FROM_API = $previous
    }
}

function Install-LinuxBuildDependencies([string[]]$Packages) {
    foreach ($package in $Packages) {
        if ((& dpkg-query -W '-f=${db:Status-Status}' $package 2>$null) -cne 'installed') {
            Install-LinuxRunnerPackage $package | Out-Host
        }
    }
}

function Get-PinnedLinuxAsset([string]$Uri, [string]$Destination) {
    Invoke-Checked curl @('--fail', '--silent', '--show-error', '--location', '--retry', '3',
        '--output', $Destination, $Uri) | Out-Host
}

function Install-PinnedLinuxGit([string]$Version, [string]$Root) {
    Install-LinuxBuildDependencies @('build-essential', 'libcurl4-openssl-dev', 'libexpat1-dev', 'zlib1g-dev')
    $archive = Join-Path $Root 'git.tar.gz'
    Get-PinnedLinuxAsset "https://www.kernel.org/pub/software/scm/git/git-$Version.tar.gz" $archive
    Invoke-Checked tar @('-xzf', $archive, '-C', $root) | Out-Host
    $prefix = Join-Path $root 'installed'
    Invoke-Checked make @('-C', (Join-Path $root "git-$Version"), '-j2', "prefix=$prefix",
        'NO_GETTEXT=YesPlease', 'NO_TCLTK=YesPlease', 'install') | Out-Host
    Join-Path $prefix 'bin/git'
}

function Install-PinnedLinuxPython([string]$Version, [string]$Root) {
    Install-LinuxBuildDependencies @('build-essential', 'libbz2-dev', 'libffi-dev', 'liblzma-dev', 'libreadline-dev',
        'libsqlite3-dev', 'libssl-dev', 'uuid-dev', 'zlib1g-dev')
    $archive = Join-Path $Root 'python.tgz'
    Get-PinnedLinuxAsset "https://www.python.org/ftp/python/$Version/Python-$Version.tgz" $archive
    Invoke-Checked tar @('-xzf', $archive, '-C', $Root) | Out-Host
    $source = Join-Path $Root "Python-$Version"
    $prefix = Join-Path $Root 'installed'
    Push-Location -LiteralPath $source
    try {
        Invoke-Checked sh @('./configure', "--prefix=$prefix", 'CFLAGS=-std=gnu11') | Out-Host
        Invoke-Checked make @('-j2', 'install') | Out-Host
    } finally {
        Pop-Location
    }
    Join-Path $prefix 'bin/python3'
}

function Install-PinnedRunnerTool([string]$Name, [string]$Version) {
    if ($IsWindows) {
        switch ($Name) {
            'git' {
                Install-PinnedChocolateyPackage git.install $Version | Out-Host
                Join-Path $env:ProgramFiles 'Git/cmd/git.exe'
            }
            'python' {
                Install-PinnedChocolateyPackage python312 $Version | Out-Host
                Join-Path $env:SystemDrive 'Python312/python.exe'
            }
            'jq' {
                Install-PinnedChocolateyPackage jq $Version | Out-Host
                $choco = Get-Command choco -CommandType Application | Select-Object -First 1
                Join-Path (Split-Path -Parent $choco.Source) 'jq.exe'
            }
        }
    } elseif ($IsLinux) {
        $root = Join-Path $env:RUNNER_TEMP "$Name-$Version-$([guid]::NewGuid().ToString('N'))"
        [void][IO.Directory]::CreateDirectory($root)
        switch ($Name) {
            'git' { Install-PinnedLinuxGit $Version $root }
            'python3' { Install-PinnedLinuxPython $Version $root }
            'jq' {
                $executable = Join-Path $root 'jq'
                Get-PinnedLinuxAsset "https://github.com/jqlang/jq/releases/download/jq-$Version/jq-linux-amd64" $executable
                Invoke-Checked chmod @('u+x', $executable) | Out-Host
                $executable
            }
        }
    } else {
        $formula = if ($Name -eq 'python3') { 'python@3.12' } else { $Name }
        $prefix = Install-PinnedBrewFormula $formula $Version
        @("$prefix/libexec/bin/$Name", "$prefix/bin/$Name") |
            Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
    }
}

function Initialize-PinnedRunnerTool([string]$Name, [version]$Minimum, [version]$Pin, [string]$FallbackCommand) {
    $repair = @{ Selected = $null; Version = $Pin }
    $remediation = if ($FallbackCommand) {
        "Make the verified $FallbackCommand available and allow a $Name symlink in RUNNER_TEMP."
    } else {
        "Provision $Name $Pin using the configured runner package source or place a working $Name on PATH."
    }
    Invoke-RunnerPrerequisite $Name {
        $selected = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $selected) { return }
        $comparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
        if ($repair.Selected -and -not [string]::Equals($selected.Source, $repair.Selected, $comparison)) {
            throw "PATH resolves $Name to '$($selected.Source)', expected '$($repair.Selected)'."
        }
        $version = Get-RunnerNativeToolVersion $Name $selected.Source
        if (-not $version) { return }
        if ($repair.Selected -and $version -ne $repair.Version) {
            throw "Expected $Name $($repair.Version) at '$($selected.Source)', found $version."
        }
        if ($version -ge $Minimum) { "$version from $($selected.Source)" }
    } {
        if ($FallbackCommand) {
            $installed = (Get-Command $FallbackCommand -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
            $repair.Version = Get-RunnerNativeToolVersion $FallbackCommand $installed
            if (-not $repair.Version -or $repair.Version -lt $Minimum) {
                throw "The selected $FallbackCommand can no longer pass its runtime check."
            }
            Write-Host "Using verified $FallbackCommand $($repair.Version) for $Name."
        } else {
            $installed = Install-PinnedRunnerTool $Name $Pin.ToString()
            if (-not $installed -or -not (Test-Path -LiteralPath $installed -PathType Leaf)) {
                throw "The $Name $Pin installation did not provide its expected executable: '$installed'."
            }
        }
        if (-not $IsWindows) {
            # Expose only the repaired command so PATH cannot change the selected PowerShell or other tools.
            $installed = New-RunnerToolLink $Name $installed
        }
        $repair.Selected = $installed
        Add-RunnerPath (Split-Path -Parent $installed)
    } $remediation
}

function Get-ToolVersion([string]$Name, [string[]]$Arguments) {
    $application = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $application) { return }
    $output = @(& $application.Source @Arguments 2>$null)
    if ($LASTEXITCODE -ne 0 -or $output.Count -eq 0) { return }
    $output[0]
}

function Get-PesterManifest([version]$Version) {
    $modules = @(Get-Module -ListAvailable Pester | Where-Object Version -EQ $Version)
    if ($modules.Count -ne 1) { return }
    $item = Get-Item -LiteralPath $modules[0].Path -Force
    if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { return }
    if ((Import-PowerShellDataFile -LiteralPath $item.FullName).ModuleVersion -ne $Version) { return }
    $item.FullName
}

function Initialize-Pester([version]$Version) {
    Invoke-RunnerPrerequisite "Pester $Version" {
        $manifest = Get-PesterManifest $Version
        if ($manifest) {
            $imported = Import-Module -Name $manifest -Force -PassThru
            if ($imported.Version -eq $Version -and $imported.ExportedCommands.ContainsKey('Invoke-Pester')) {
                Remove-Module -ModuleInfo $imported
                "version $Version, Invoke-Pester available"
            }
        }
    } {
        Invoke-RunnerInstallRetry "Pester $Version" {
            if (-not (Get-PSRepository -Name PSGallery -ErrorAction SilentlyContinue)) {
                Register-PSRepository -Default -ErrorAction Stop
            }
            $provider = Get-PackageProvider -Name NuGet -ListAvailable -ErrorAction SilentlyContinue |
                Where-Object { [version]([string]$_.Version) -ge [version]'2.8.5.201' } | Select-Object -First 1
            $provisioned = -not $provider
            if ($provisioned) {
                Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Scope CurrentUser -Force -ForceBootstrap -ErrorAction Stop | Out-Null
                $provider = Get-PackageProvider -Name NuGet -ListAvailable -ErrorAction Stop |
                    Where-Object { [version]([string]$_.Version) -ge [version]'2.8.5.201' } | Select-Object -First 1
                if (-not $provider) { throw 'NuGet provider 2.8.5.201 or later is unavailable after installation.' }
            }
            Write-Host "NuGet provider verified ($($provider.Version)); provisioned=$provisioned"
            Install-Module Pester -RequiredVersion $Version -Repository PSGallery -Scope CurrentUser -Force -SkipPublisherCheck -ErrorAction Stop
            if (-not (Get-PesterManifest $Version)) { throw "The exact Pester $Version manifest is unavailable or ambiguous after installation." }
        }
    } "Check PSGallery and its NuGet provider, or provision one importable Pester $Version module."
    if ($Version -eq [version]'4.10.1' -and $env:GITHUB_ENV) {
        Add-Content -LiteralPath $env:GITHUB_ENV -Value ('SYP_PESTER_MODULE_PATH=' + (Get-PesterManifest $Version)) -Encoding utf8
    }
}

function Get-NativeConsoleState {
    $probe = Join-Path $PSScriptRoot 'Test-Terminal.ps1'
    $result = Invoke-RunnerTerminal -FilePath $probe -TimeoutMilliseconds 30000
    if ($result.ExitCode -eq 0 -and $result.Output.Contains('CI_TERMINAL_READY')) {
        if ($IsWindows) { 'ConPTY input and managed console verified' } else { 'PTY stdin verified' }
    } else {
        Write-Host "Terminal probe exited $($result.ExitCode). $($result.Output)"
    }
}

function Initialize-TestHost {
    $root = Join-Path ([IO.Path]::GetTempPath()) ('runner-preflight-' + [guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($root)
    try {
        Invoke-RunnerPrerequisite 'PowerShell Add-Type' {
            Add-Type -TypeDefinition 'public static class RunnerCompilerProbe { public static int Test() => 42; }'
            if ([RunnerCompilerProbe]::Test() -eq 42) { 'C# compile and load succeeded' }
        } $null 'Provide a full PowerShell runtime with C# compilation enabled.'
        if ($IsWindows) {
            $system32 = Join-Path $env:SystemRoot 'System32'
            $csc = Join-Path $env:SystemRoot 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
            $repairWindowsImage = {
                Invoke-Checked (Join-Path $system32 'dism.exe') @('/Online', '/Cleanup-Image', '/RestoreHealth')
                Invoke-Checked (Join-Path $system32 'sfc.exe') @('/scannow')
            }
            $native = @('subst.exe', 'attrib.exe', 'icacls.exe', 'taskkill.exe', 'findstr.exe')
            foreach ($name in $native) {
                Invoke-RunnerPrerequisite $name {
                    $file = Get-Item -LiteralPath (Join-Path $system32 $name) -ErrorAction SilentlyContinue
                    if ($file -and -not $file.PSIsContainer) { $file.VersionInfo.FileVersion }
                } $repairWindowsImage 'Repair the full Windows runner image with DISM and SFC.'
            }
            $inboxPowerShell = Join-Path $system32 'WindowsPowerShell/v1.0/powershell.exe'
            $versionArguments = @('-NoLogo', '-NoProfile', '-Command', '$PSVersionTable.PSVersion.ToString()')
            Invoke-RunnerPrerequisite 'powershell.exe' {
                $version = Get-ToolVersion powershell.exe $versionArguments
                if ($version -cmatch '^5\.1\.\d+\.\d+$') { $version }
            } {
                try { $inboxVersion = Get-ToolVersion $inboxPowerShell $versionArguments }
                catch { $inboxVersion = $null }
                if ($inboxVersion -cnotmatch '^5\.1\.\d+\.\d+$') { & $repairWindowsImage }
                Add-RunnerPath (Split-Path -Parent $inboxPowerShell)
            } 'Provide working Windows PowerShell 5.1 on PATH or repair the runner image.'
            $file = Join-Path $root 'attribute-probe.txt'
            [IO.File]::WriteAllText($file, 'runner probe')
            Invoke-RunnerPrerequisite 'Windows filesystem commands' {
                Invoke-Checked (Join-Path $system32 'attrib.exe') @('+R', $file)
                try {
                    if (([IO.File]::GetAttributes($file) -band [IO.FileAttributes]::ReadOnly) -eq 0) { return }
                    Invoke-Checked (Join-Path $system32 'icacls.exe') @($file) | Out-Null
                    'attribute mutation and DACL read verified'
                } finally { Invoke-Checked (Join-Path $system32 'attrib.exe') @('-R', $file) }
            } $null 'Use a local writable Windows temp volume with native ACL and file-attribute support.'
            Invoke-RunnerPrerequisite 'Windows SUBST mapping' {
                $subst = Join-Path $system32 'subst.exe'
                foreach ($letter in [char]'Z'..[char]'N') {
                    if (Get-PSDrive -Name $letter -ErrorAction SilentlyContinue) { continue }
                    $drive = "${letter}:"
                    & $subst $drive $root | Out-Null
                    if ($LASTEXITCODE -ne 0) { continue }
                    try {
                        $mapped = "$drive\attribute-probe.txt"
                        if ([IO.File]::ReadAllText($mapped) -cne 'runner probe') { throw "Incorrect file contents through $drive." }
                    } finally {
                        Invoke-Checked $subst @('/D', $drive) | Out-Null
                    }
                    return "mapped $drive, read back fixture and removed mapping"
                }
            } $null 'Free a drive letter from N: through Z: and allow the runner to create SUBST mappings to its local temp volume.'
            [IO.File]::WriteAllText((Join-Path $root 'probe.cs'), 'class Probe { static int Main() { return 0; } }')
            Invoke-RunnerPrerequisite 'csc.exe (.NET Framework x64)' {
                if (Test-Path -LiteralPath $csc -PathType Leaf) {
                    $exe = Join-Path $root 'probe.exe'
                    & $csc /nologo "/out:$exe" (Join-Path $root 'probe.cs') | Out-Host
                    if ($LASTEXITCODE -eq 0) {
                        & $exe
                        if ($LASTEXITCODE -eq 0) { (Get-Item -LiteralPath $csc).VersionInfo.FileVersion }
                    }
                }
            } {
                if (Get-Command Install-WindowsFeature -ErrorAction SilentlyContinue) {
                    $feature = Install-WindowsFeature NET-Framework-45-Core -ErrorAction Stop
                    if (-not $feature.Success) { throw '.NET Framework feature installation failed.' }
                } else {
                    Invoke-Checked (Join-Path $system32 'dism.exe') @('/Online', '/Enable-Feature', '/FeatureName:NetFx4-AdvSrvs', '/All', '/NoRestart')
                }
            } 'Enable or repair .NET Framework 4.x on the x64 Windows runner.'
        } else {
            $packages = [ordered]@{ script = 'bsdutils'; mkfifo = 'coreutils'; realpath = 'coreutils'; tar = 'tar'; gzip = 'gzip'; curl = 'curl'; awk = 'gawk'; sed = 'sed'; find = 'findutils'; id = 'coreutils'; uname = 'coreutils'; mktemp = 'coreutils'; chmod = 'coreutils' }
            if ($IsLinux) {
                $packages['chattr'] = 'e2fsprogs'
                $packages['sha256sum'] = 'coreutils'
                $packages['setfacl'] = 'acl'
                $packages['getfacl'] = 'acl'
            } else {
                $packages['shasum'] = ''
                foreach ($tool in @('script', 'chmod', 'id', 'uname', 'mktemp', 'mkfifo', 'tar', 'gzip', 'curl', 'awk', 'sed', 'find')) { $packages[$tool] = '' }
            }
            foreach ($tool in $packages.Keys) {
                $package = $packages[$tool]
                $repair = if ($IsMacOS -and $tool -eq 'realpath') { { Install-MacRunnerRealpath } }
                elseif ($package) { { Install-LinuxRunnerPackage $package } }
                else {
                    {
                        $directory = '/usr/bin', '/bin' |
                            Where-Object { Test-Path -LiteralPath (Join-Path $_ $tool) -PathType Leaf } | Select-Object -First 1
                        if ($directory) { Add-RunnerPath $directory }
                    }
                }
                Invoke-RunnerPrerequisite $tool {
                    if (Get-Command $tool -CommandType Application -ErrorAction SilentlyContinue) { 'available' }
                } $repair "Provide $tool from the native image or its supported package."
            }
            Invoke-RunnerPrerequisite 'Temporary-volume links and FIFO' {
                $target = Join-Path $root 'target'
                [IO.File]::WriteAllText($target, 'runner probe')
                $hard = New-Item -ItemType HardLink -Path (Join-Path $root 'hard') -Target $target
                $symbolic = New-Item -ItemType SymbolicLink -Path (Join-Path $root 'symbolic') -Target $target
                $fifo = Join-Path $root 'fifo'
                Invoke-Checked mkfifo @($fifo)
                & /bin/sh -c 'test -p "$1"' sh $fifo
                if ($LASTEXITCODE -eq 0 -and [IO.File]::ReadAllText($hard.FullName) -ceq 'runner probe' -and
                    $symbolic.LinkType -ceq 'SymbolicLink' -and [IO.File]::ReadAllText($symbolic.FullName) -ceq 'runner probe') {
                    'hard link, symbolic link and named pipe verified'
                }
            } $null 'Set TMPDIR to a local POSIX volume that supports links and FIFOs.'
            Invoke-RunnerPrerequisite 'Temporary-volume file locks' {
                $probe = @'
import fcntl
import subprocess
import sys

contender = """
import fcntl
import sys
with open(sys.argv[1], "a") as handle:
    try:
        fcntl.flock(handle, fcntl.LOCK_SH | fcntl.LOCK_NB)
    except BlockingIOError:
        sys.exit(23)
"""
command = [sys.executable, "-c", contender, sys.argv[1]]
with open(sys.argv[1], "a") as owner:
    fcntl.flock(owner, fcntl.LOCK_EX | fcntl.LOCK_NB)
    if subprocess.run(command, timeout=10).returncode != 23:
        raise RuntimeError("The competing process did not report lock contention")
subprocess.run(command, timeout=10, check=True)
'@
                Invoke-Checked python3 @('-c', $probe, (Join-Path $root 'lock-probe'))
                'exclusive lock contention and subsequent shared acquisition verified'
            } $null 'Set TMPDIR to a local filesystem that supports flock.'
            Invoke-RunnerPrerequisite 'nobody account' {
                $uid = & id -u nobody 2>$null
                if ($LASTEXITCODE -eq 0 -and $uid -match '^-?\d+$' -and [int64]$uid -ne 0) { 'resolves to an unprivileged UID' }
            } {
                if ($IsLinux) { Invoke-Checked sudo @('-n', 'useradd', '--system', '--no-create-home', '--shell', '/usr/sbin/nologin', 'nobody') }
                else {
                    # The native record reserves UID -2 on macOS.
                    Invoke-Checked sudo @('-n', 'dscl', '.', '-create', '/Users/nobody', 'UniqueID', '-2')
                    Invoke-Checked sudo @('-n', 'dscl', '.', '-create', '/Users/nobody', 'PrimaryGroupID', '-2')
                    Invoke-Checked sudo @('-n', 'dscl', '.', '-create', '/Users/nobody', 'UserShell', '/usr/bin/false')
                    Invoke-Checked sudo @('-n', 'dscl', '.', '-create', '/Users/nobody', 'NFSHomeDirectory', '/var/empty')
                }
            } 'Restore the OS nobody service account.'
            [IO.File]::WriteAllText((Join-Path $root 'probe.c'), 'int main(void) { return 0; }')
            Invoke-RunnerPrerequisite 'Native C compiler' {
                $cc = Get-Command clang,cc -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
                if ($cc) {
                    $exe = Join-Path $root 'probe'
                    & $cc.Source (Join-Path $root 'probe.c') -o $exe 2>$null
                    if ($LASTEXITCODE -eq 0) {
                        & $exe
                        if ($LASTEXITCODE -eq 0) { Get-ToolVersion $cc.Source @('--version') }
                    }
                }
            } {
                if ($IsLinux) { Install-LinuxRunnerPackage 'clang' }
                else {
                    $developerDirectory = Get-ChildItem /Applications -Filter 'Xcode*.app' -Directory |
                        ForEach-Object { Join-Path $_.FullName 'Contents/Developer' } |
                        Where-Object { Test-Path -LiteralPath (Join-Path $_ 'Toolchains/XcodeDefault.xctoolchain/usr/bin/clang') } |
                        Select-Object -First 1
                    if (-not $developerDirectory) { throw 'No installed Xcode toolchain was found.' }
                    Invoke-Checked sudo @('-n', 'xcode-select', '--switch', $developerDirectory)
                }
            } 'Install clang on Linux or provide a working Xcode command-line toolchain on macOS.'
            Invoke-RunnerPrerequisite 'Temporary-volume ACL' {
                Invoke-Checked chmod @('0700', $root)
                if ($IsLinux) {
                    Invoke-Checked setfacl @('-m', 'u:nobody:rwx', $root)
                    try {
                        $acl = Invoke-Checked getfacl @('-cp', $root)
                        if (($acl -match '^user:nobody:rwx$') -and ($acl -match '^mask::rwx$')) { 'POSIX named ACL verified' }
                    } finally { Invoke-Checked setfacl @('-x', 'u:nobody', $root) }
                } else {
                    $ace = 'user:nobody allow add_file,delete_child'
                    Invoke-Checked chmod @('+a', $ace, $root)
                    try {
                        $acl = Invoke-Checked ls @('-lde', $root)
                        if ($acl -match 'user:nobody allow .*add_file,delete_child') { 'extended ACL verified' }
                    } finally { Invoke-Checked chmod @('-a', $ace, $root) }
                }
            } $null 'Set TMPDIR to a local volume with native ACL support and grant the runner ownership of its temp directory.'
        }
        Invoke-RunnerPrerequisite 'Interactive terminal' ${function:Get-NativeConsoleState} $null 'Use a Windows worker with an interactive window station and ConPTY, or a Unix worker with a functional PTY and native script.'
        if ($env:GITHUB_ENV -and $IsWindows) {
            Add-Content -LiteralPath $env:GITHUB_ENV -Value 'SYP_CI_REQUIRE_CONPTY=1' -Encoding utf8
        }
    } finally {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}

$requested = @(($Tools -split ',').Trim())
if (-not $IsWindows -and 'test-host' -in $requested) {
    if ('python' -notin $requested) { $requested += 'python' }
    $requested = @($requested | Where-Object { $_ -ne 'test-host' }) + 'test-host'
}
foreach ($tool in $requested) {
    switch ($tool) {
        'pwsh' {
            Invoke-RunnerPrerequisite 'PowerShell' {
                $version = $PSVersionTable.PSVersion.ToString()
                $actual = [Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
                $homePath = $env:SYP_REQUIRED_PWSH_HOME
                if (-not $homePath -or (Split-Path -Leaf $homePath) -cnotmatch '^pwsh-7\.6\.6\.[a-zA-Z0-9]+$') { return }
                $expected = Join-Path $homePath $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
                $selected = (Get-Command pwsh -CommandType Application | Select-Object -First 1).Source
                $comparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
                if ($version -ceq '7.6.6' -and [string]::Equals((Split-Path -Parent $homePath), $env:RUNNER_TEMP, $comparison) -and
                    [string]::Equals($actual, $expected, $comparison) -and
                    [string]::Equals($selected, $expected, $comparison) -and [string]::Equals($PSHOME, (Split-Path -Parent $expected), $comparison)) {
                    "$version, $([Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture)"
                }
            } $null 'Run the SHA-256-verified PowerShell 7.6.6 setup step first and verify its PATH selection.'
        }
        'git' { Initialize-PinnedRunnerTool git ([version]'2.46') ([version]'2.51.2') }
        'python' {
            if ($IsWindows) {
                Initialize-PinnedRunnerTool python ([version]'3.10') ([version]'3.12.10')
            } else {
                Initialize-PinnedRunnerTool python3 ([version]'3.10') ([version]'3.12.10')
                Initialize-PinnedRunnerTool python ([version]'3.10') ([version]'3.12.10') -FallbackCommand python3
            }
        }
        'jq' { Initialize-PinnedRunnerTool jq ([version]'1.0') ([version]'1.7.1') }
        'node' {
            Invoke-RunnerPrerequisite 'Node.js' {
                $version = Get-ToolVersion node @('--version')
                if ($version -ceq 'v24.21.0') { $version }
            } $null 'Run the pinned setup-node action with Node 24.21.0.'
            Invoke-RunnerPrerequisite npm { Get-ToolVersion npm @('--version') } $null 'Repair the Node 24.21.0 distribution, which supplies npm.'
        }
        'pester' { Initialize-Pester ([version]'4.10.1') }
        'pester5' { Initialize-Pester ([version]'5.9.0') }
        'test-host' { Initialize-TestHost }
        default { throw "Unknown runner prerequisite '$tool'." }
    }
}
