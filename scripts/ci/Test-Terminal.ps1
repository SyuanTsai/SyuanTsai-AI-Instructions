$ErrorActionPreference = 'Stop'
Add-Type -Path (Join-Path $PSScriptRoot 'TerminalInput.cs')
if ($IsWindows) { [RunnerCI.TerminalInput]::BindWindowsInput() }

$native = [RunnerCI.TerminalInput]::HasTerminalInput()
$redirected = [Console]::IsInputRedirected
$interactive = [Environment]::UserInteractive
Write-Host "NativeTerminal=$native InputRedirected=$redirected UserInteractive=$interactive"
if (-not $native -or $redirected -or -not $interactive) { exit 1 }
Write-Host 'CI_TERMINAL_READY'
