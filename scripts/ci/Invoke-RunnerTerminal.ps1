function Invoke-RunnerTerminal {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string[]]$ArgumentList = @(),
        [string]$WorkingDirectory = (Get-Location).ProviderPath,
        [uint32]$TimeoutMilliseconds = 180000,
        [switch]$UseCurrentUserAsDefaultOwner
    )

    $pwsh = [Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
    $arguments = @('-NoProfile', '-File', $FilePath) + $ArgumentList
    if ($IsWindows) {
        if (-not ('RunnerCI.ConPtyLauncher' -as [type])) {
            Add-Type -Path (Join-Path $PSScriptRoot 'ConPtyLauncher.cs') -ErrorAction Stop
        }
        $bridge = Join-Path ([IO.Path]::GetTempPath()) ('conpty-bridge-' + [guid]::NewGuid().ToString('N') + '.exe')
        try {
            $csc = Join-Path $env:SystemRoot 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
            & $csc /nologo /target:exe "/out:$bridge" (Join-Path $PSScriptRoot 'ConPtyBridge.cs') | Out-Host
            if ($LASTEXITCODE -ne 0 -or -not [IO.File]::Exists($bridge)) {
                throw 'Building the ConPTY bridge failed. Check .NET Framework csc.exe and the runner temp directory.'
            }
            $command = [RunnerCI.ConPtyLauncher]::BuildCommandLine($pwsh, $arguments)
            $bridgeArguments = @($pwsh, $command)
            if ($UseCurrentUserAsDefaultOwner) {
                $bridgeArguments += '--use-current-user-as-default-owner'
            }
            return [RunnerCI.ConPtyLauncher]::Run($bridge, $bridgeArguments, $WorkingDirectory, $TimeoutMilliseconds)
        } finally {
            if ([IO.File]::Exists($bridge)) { Remove-Item -LiteralPath $bridge -Force }
        }
    }

    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = (Get-Command script -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
    $info.WorkingDirectory = $WorkingDirectory
    $info.UseShellExecute = $false
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    if ($IsLinux) {
        $quote = { param($value) "'" + $value.Replace("'", "'`"'`"'") + "'" }
        $command = (@($pwsh) + $arguments | ForEach-Object { & $quote $_ }) -join ' '
        $terminalArguments = @('-qec', $command, '/dev/null')
    } else {
        $terminalArguments = @('-q', '/dev/null', $pwsh) + $arguments
    }
    foreach ($value in $terminalArguments) { $info.ArgumentList.Add($value) }

    $process = [Diagnostics.Process]::Start($info)
    try {
        $process.StandardInput.Close()
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit([int]$TimeoutMilliseconds)) {
            $process.Kill($true)
            throw "PTY worker timed out after ${TimeoutMilliseconds}ms."
        }
        if (-not [Threading.Tasks.Task]::WaitAll(@($stdout, $stderr), 5000)) {
            throw 'PTY worker output failed to close.'
        }
        [pscustomobject]@{ ExitCode = $process.ExitCode; Output = $stdout.Result; ErrorOutput = $stderr.Result }
    } finally { $process.Dispose() }
}
