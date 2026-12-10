# Launch a detached helper from the terminal. -Check exits before process discovery.
# Keep ASCII for Windows PowerShell 5.1.
param(
  [switch]$Check
)

$ErrorActionPreference = "Continue"

if ($Check) { exit 0 }

$candidates = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
  $_.Name -match 'dsh|harness|deepseek' -and
  $_.Name -notmatch '^(node|cmd|powershell|pwsh|wscript|cscript)\.exe$' -and
  $_.CommandLine -and
  $_.CommandLine -notmatch '--type=' -and
  $_.CommandLine -notmatch 'dsh-desktop-host' -and
  $_.CommandLine -notmatch '--expose-internals' -and
  $_.ExecutablePath
})

if ($candidates.Count -eq 0) {
  Write-Host "[dsh-hot-restart] no DSH desktop window found - if DSH is closed, just start it normally."
  exit 1
}

$shell = $candidates | Select-Object -First 1
Write-Host "[dsh-hot-restart] shell: $($shell.Name) pid $($shell.ProcessId)"

$helper = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\lib\relaunch.vbs'))
if (-not (Test-Path -LiteralPath $helper)) {
  Write-Host "[dsh-hot-restart] helper script missing: $helper"
  exit 2
}

$dshHome = if ($env:DSH_HOME) { $env:DSH_HOME } else { Join-Path $env:USERPROFILE '.dsh' }
$logDir = if ($env:DSH_HOT_RESTART_HOME) { $env:DSH_HOT_RESTART_HOME } else { Join-Path $dshHome 'hot-restart' }
$logDir = [IO.Path]::GetFullPath($logDir)
New-Item -ItemType Directory -Force -Path $logDir -ErrorAction Stop | Out-Null
$log = Join-Path $logDir 'restart.log'
if (-not $shell.CreationDate) {
  Write-Host '[dsh-hot-restart] Could not verify the shell creation time.'
  exit 2
}
$createdAt = [System.Management.ManagementDateTimeConverter]::ToDmtfDateTime($shell.CreationDate)

# The web port belongs to the host half, which is a child of the shell.
$port = 0
try {
  $listen = Get-CimInstance MSFT_NetTCPConnection -Namespace root\StandardCimv2 -ErrorAction SilentlyContinue |
    Where-Object { $_.State -eq 2 }
  foreach ($conn in $listen) {
    $owner = $conn.OwningProcess
    $isChild = Get-CimInstance Win32_Process -Filter ("ProcessId={0} AND ParentProcessId={1}" -f $owner, $shell.ProcessId) -ErrorAction SilentlyContinue
    if ($isChild) { $port = [int]$conn.LocalPort }
  }
} catch { }

function Start-Helper([string]$Executable, [string]$Arguments, [int]$TimeoutSeconds) {
  $ticket = Join-Path $logDir ('restart-' + [guid]::NewGuid())
  $committed = $false
  try {
    [IO.File]::WriteAllText($ticket, '')
    $command = '"{0}" {1}' -f $Executable, $Arguments.Replace('<ticket>', $ticket)
    $created = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = $command } -ErrorAction Stop
    if ($created.ReturnValue -ne 0 -or -not $created.ProcessId) { return $false }

    $deadline = [datetime]::UtcNow.AddSeconds($TimeoutSeconds)
    do {
      if (-not (Get-Process -Id $created.ProcessId -ErrorAction SilentlyContinue)) { return $false }
      if ([IO.File]::Exists("$ticket.ready")) {
        [IO.File]::Move("$ticket.ready", "$ticket.commit")
        $committed = $true
        return $true
      }
      Start-Sleep -Milliseconds 150
    } while ([datetime]::UtcNow -lt $deadline)
  } catch { Write-Host "[dsh-hot-restart] helper dispatch failed: $($_.Exception.Message)" }
  finally {
    if (-not $committed) {
      foreach ($file in @($ticket, "$ticket.ready", "$ticket.commit")) {
        try { [IO.File]::Delete($file) } catch { }
      }
    }
  }
  return $false
}

$launcherExe = Join-Path $env:SystemRoot 'System32\wscript.exe'
$vbsArgs = '//B "{0}" {1} "{2}" "{3}" {4} "<ticket>" "{5}"' -f $helper, $shell.ProcessId, $shell.ExecutablePath, $log, $port, $createdAt
$ok = Start-Helper $launcherExe $vbsArgs 8
if (-not $ok) {
  $psHelper = Join-Path $PSScriptRoot '..\lib\relaunch.ps1'
  if (Test-Path -LiteralPath $psHelper) {
    Write-Host '[dsh-hot-restart] Trying the PowerShell helper.'
    $psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $psArgs = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -ShellPid {1} -ExePath "{2}" -LogPath "{3}" -Port {4} -Ticket "<ticket>" -Created "{5}"' -f $psHelper, $shell.ProcessId, $shell.ExecutablePath, $log, $port, $createdAt
    $ok = Start-Helper $psExe $psArgs 12
  }
}
if (-not $ok) {
  Write-Host '[dsh-hot-restart] No helper was ready. DSH was left running.'
  exit 3
}
Write-Host "[dsh-hot-restart] Restart accepted. Log: $log"
