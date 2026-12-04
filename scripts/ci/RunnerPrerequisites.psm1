function Invoke-RunnerPrerequisite {
    param([string]$Name, [scriptblock]$Probe, [scriptblock]$Repair, [string]$Remediation)

    $probeFailure = ''
    try { $state = & $Probe } catch {
        $state = $null
        $probeFailure = $_.Exception.Message
    }
    $repaired = $false
    if (-not $state -and $Repair) {
        Write-Host "$Name missing or unusable; provisioning."
        try { & $Repair | Out-Host } catch {
            throw "$Name provisioning failed. $Remediation $($_.Exception.Message)"
        }
        $repaired = $true
        try { $state = & $Probe } catch { throw "$Name verification failed after provisioning. $Remediation $($_.Exception.Message)" }
    }
    if (-not $state) { throw "$Name is missing or unusable after preflight. $Remediation $probeFailure" }
    Write-Host "$Name verified ($state); provisioned=$repaired"
}

function Invoke-RunnerInstallRetry {
    param([string]$Name, [scriptblock]$Install, [scriptblock]$Delay = { param($Seconds) Start-Sleep -Seconds $Seconds })

    foreach ($attempt in 1..4) {
        try { & $Install; return } catch {
            if ($attempt -eq 4) { throw }
            $seconds = 2 * [Math]::Pow(2, $attempt - 1)
            Write-Host "$Name installation attempt $attempt failed; retrying in ${seconds}s."
            & $Delay $seconds
        }
    }
}

function Test-RunnerGitHttps([string]$Executable) {
    $start = [Diagnostics.ProcessStartInfo]::new($Executable)
    $start.UseShellExecute = $false
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    foreach ($argument in @('remote-https', 'origin', 'https://example.test/')) {
        $start.ArgumentList.Add($argument)
    }

    $process = [Diagnostics.Process]::Start($start)
    try {
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        # The helper protocol requires LF even on Windows. A blank command ends the
        # handshake without asking the helper to connect to the remote.
        $process.StandardInput.Write("capabilities`n`n")
        $process.StandardInput.Close()
        if (-not $process.WaitForExit(10000)) {
            $process.Kill($true)
            return $false
        }
        $capabilities = $stdout.GetAwaiter().GetResult() -split '\r?\n'
        [void]$stderr.GetAwaiter().GetResult()
        $process.ExitCode -eq 0 -and 'fetch' -cin $capabilities -and 'push' -cin $capabilities
    } finally {
        $process.Dispose()
    }
}

function Test-RunnerGitRepository([string]$Executable) {
    $parent = if ($env:RUNNER_TEMP) { $env:RUNNER_TEMP } else { [IO.Path]::GetTempPath() }
    $root = Join-Path $parent ('git-probe-' + [guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($root)
    try {
        & $Executable -C $root init --quiet --template= 2>$null | Out-Null
        if ($LASTEXITCODE -ne 0) { return $false }
        $fixture = Join-Path $root 'probe.txt'
        [IO.File]::WriteAllText($fixture, 'runner probe')
        $blob = & $Executable -C $root hash-object -w -- $fixture 2>$null
        if ($LASTEXITCODE -ne 0 -or -not $blob) { return $false }
        $contents = & $Executable -C $root cat-file blob $blob 2>$null
        $LASTEXITCODE -eq 0 -and 'runner probe' -ceq $contents
    } finally {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}

function Get-RunnerNativeToolVersion([string]$Name, [string]$Executable) {
    $output = @(& $Executable --version 2>$null)
    if ($LASTEXITCODE -ne 0 -or $output.Count -ne 1) { return }
    $pattern = switch ($Name) {
        'git' { '^git version (\d+\.\d+\.\d+)(?:\.windows\.\d+| \(Apple Git-\d+(?:\.\d+)*\))?$' }
        'jq' { '^jq-(\d+\.\d+(?:\.\d+)?)$' }
        default { '^Python (\d+\.\d+\.\d+)$' }
    }
    if ($output[0] -cnotmatch $pattern) { return }
    $version = [version]$Matches[1]
    switch ($Name) {
        'git' {
            if (-not (Test-RunnerGitRepository $Executable) -or -not (Test-RunnerGitHttps $Executable)) { return }
        }
        'jq' {
            $result = @('{"counts":[19,23]}' | & $Executable -er '.counts | add' 2>$null)
            if ($LASTEXITCODE -ne 0 -or $result.Count -ne 1 -or $result[0] -cne '42') { return }
        }
        { $_ -in 'python', 'python3' } {
            $result = @(& $Executable -I -B -c 'import ast, hashlib, json, pathlib, subprocess; print(ast.literal_eval(json.dumps(42)))' 2>$null)
            if ($LASTEXITCODE -ne 0 -or $result.Count -ne 1 -or $result[0] -cne '42') { return }
        }
    }
    $version
}

Export-ModuleMember -Function Invoke-RunnerPrerequisite, Invoke-RunnerInstallRetry, Get-RunnerNativeToolVersion
