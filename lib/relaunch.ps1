# The launcher commits a validated helper through a unique ticket. The helper
# then shuts down the original shell and relaunches its captured command line.
# Keep ASCII for Windows PowerShell 5.1.
param(
  [Parameter(Mandatory = $true)][int]$ShellPid,
  [Parameter(Mandatory = $true)][string]$ExePath,
  [string]$LogPath = "",
  [int]$Port = 0,
  [Parameter(Mandatory = $true)][string]$Ticket,
  [Parameter(Mandatory = $true)][string]$Created
)

function Write-Log([string]$Message) {
  if ($LogPath) {
    $line = "{0} [relaunch] {1}" -f (Get-Date).ToString("o"), $Message
    try { Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8 -ErrorAction Stop } catch { }
  }
}

function Find-OriginalShell {
  try {
    $process = Get-CimInstance Win32_Process -Filter "ProcessId=$ShellPid" -ErrorAction Stop
    if ($process -and ($process.ExecutablePath -eq $ExePath)) {
      $creation = [System.Management.ManagementDateTimeConverter]::ToDmtfDateTime($process.CreationDate)
      if ($creation -eq $Created) { return $process }
    }
  } catch { Write-Log "shell identity lookup failed: $($_.Exception.Message)" }
}

function Get-PlannedExitPath([int]$ProcessId, [string]$Creation) {
  if ($ProcessId -gt 0 -and $Creation -match '^\d{14}\.\d{6}[+-]\d{3}$') {
    Join-Path (Split-Path -Parent $Ticket) "planned-exit-$ProcessId-$Creation"
  }
}

function Clear-PlannedExit([string]$Marker) {
  if ($Marker) {
    try { [IO.File]::Delete($Marker) } catch { }
  }
}

function Wait-Commit {
  $ready = "$Ticket.ready"
  $commit = "$Ticket.commit"
  try { [IO.File]::Move($Ticket, $ready) } catch { return $false }
  Write-Log "helper ready: shellPid=$ShellPid port=$Port"
  $deadline = [datetime]::UtcNow.AddSeconds(30)
  while ([datetime]::UtcNow -lt $deadline) {
    if ([IO.File]::Exists($commit)) {
      try { [IO.File]::Delete($commit); return $true } catch { return $false }
    }
    if (-not [IO.File]::Exists($ready) -and -not [IO.File]::Exists($commit)) { return $false }
    Start-Sleep -Milliseconds 150
  }
  try { [IO.File]::Delete($ready) } catch { }
  return $false
}

function Wait-Gone([int]$ProcessId, [int]$TimeoutSeconds) {
  $deadline = [datetime]::UtcNow.AddSeconds($TimeoutSeconds)
  do {
    if (-not (Get-Process -Id $ProcessId -ErrorAction SilentlyContinue)) { return $true }
    Start-Sleep -Milliseconds 200
  } while ([datetime]::UtcNow -lt $deadline)
  return $false
}

function Wait-PortFree([int]$TimeoutSeconds) {
  if ($Port -le 0) { return $true }
  $deadline = [datetime]::UtcNow.AddSeconds($TimeoutSeconds)
  do {
    if (-not (Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue)) { return $true }
    Start-Sleep -Milliseconds 250
  } while ([datetime]::UtcNow -lt $deadline)
  return $false
}

function Find-OwnedListener {
  if ($Port -le 0) { return }
  $listeners = Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue
  foreach ($listener in $listeners) {
    $process = Get-CimInstance Win32_Process -Filter "ProcessId=$($listener.OwningProcess)" -ErrorAction SilentlyContinue
    if ($process -and $process.ParentProcessId -eq $ShellPid -and $process.ExecutablePath -and $process.CreationDate) {
      return $process
    }
  }
}

function Test-SameListener($Before, $After) {
  return $Before -and $After -and $Before.ProcessId -eq $After.ProcessId -and
    $Before.CreationDate -eq $After.CreationDate -and $Before.ExecutablePath -eq $After.ExecutablePath
}

function Import-RelaunchEnvironment {
  $envFile = "$Ticket.env"
  if ([IO.File]::Exists($envFile)) {
    foreach ($line in (Get-Content -LiteralPath $envFile -Encoding Unicode)) {
      $pair = $line.Split('=', 2)
      if ($pair.Length -eq 2) { [Environment]::SetEnvironmentVariable($pair[0], $pair[1], 'Process') }
    }
    try { [IO.File]::Delete($envFile) } catch { }
  }
}

function Wait-Shell([int]$ProcessId) {
  if ($ProcessId -le 0) { return $false }
  $deadline = [datetime]::UtcNow.AddSeconds(20)
  do {
    $process = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
    if (-not $process) { return $false }
    if ($process.Path -eq $ExePath) { return $true }
    Start-Sleep -Milliseconds 250
  } while ([datetime]::UtcNow -lt $deadline)
  return $false
}

function Show-Shell([int]$TargetPid, [string]$PlannedExitPath) {
  if (-not $PlannedExitPath) { return }
  $script = Join-Path $PSScriptRoot 'show-window.ps1'
  $psExe = Join-Path $PSHOME 'powershell.exe'
  $title = [IO.Path]::GetFileNameWithoutExtension($ExePath)
  try {
    Start-Process -FilePath $psExe -WindowStyle Hidden -ArgumentList (
      '-NoProfile -ExecutionPolicy Bypass -File "{0}" -TargetPid {1} -PlaceholderTitle "{2}" -PlannedExitPath "{3}"' -f $script, $TargetPid, $title, $PlannedExitPath
    )
  } catch { Write-Log "window helper failed: $($_.Exception.Message)" }
}

$shell = Find-OriginalShell
if (-not (Test-Path -LiteralPath $ExePath -PathType Leaf) -or -not $shell -or -not $shell.CommandLine) {
  Write-Log "ABORT: original shell identity or command line could not be confirmed"
  exit 2
}
$commandLine = $shell.CommandLine.Trim()
# The command line starts with the original executable. Preserve its argument
# tail as a raw Windows command line so quotes and whitespace survive.
$exactPath = [regex]::Escape($ExePath)
$arguments = $commandLine -replace ('^(?:"[^"]*"|{0}(?=\s|$)|\S+)\s*' -f $exactPath), ''
$commandLine = ('"{0}" {1}' -f $ExePath, $arguments).TrimEnd()
$listenerBefore = Find-OwnedListener
if (-not (Wait-Commit)) {
  Write-Log "ABORT: restart ticket was cancelled or never committed"
  exit 5
}

try { Import-RelaunchEnvironment } catch { Write-Log "environment restore failed: $($_.Exception.Message)" }
Start-Sleep -Milliseconds 300
$shell = Find-OriginalShell
if (-not $shell) {
  Write-Log "ABORT: original shell changed before shutdown"
  exit 7
}
# An earlier helper may still be observing this process during a new restart.
$exitMarker = Get-PlannedExitPath $ShellPid $Created
if ($exitMarker) {
  try { [IO.File]::WriteAllText($exitMarker, '') } catch { Write-Log "could not record planned exit: $($_.Exception.Message)" }
}
$taskkill = Join-Path $env:SystemRoot 'System32\taskkill.exe'
Write-Log "close requested: shellPid=$ShellPid"
$phaseTimer = [Diagnostics.Stopwatch]::StartNew()
try { & $taskkill /PID $ShellPid 2>&1 | Out-Null } catch { Write-Log "graceful shutdown failed: $($_.Exception.Message)" }
if (-not (Wait-Gone $ShellPid 3)) {
  $shell = Find-OriginalShell
  if (-not $shell) {
    Clear-PlannedExit $exitMarker
    Write-Log "ABORT: original shell changed before forced shutdown"
    exit 7
  }
  try {
    $status = Invoke-CimMethod -InputObject $shell -MethodName Terminate -ErrorAction Stop
    Write-Log "forced shutdown returned $($status.ReturnValue)"
  } catch { Write-Log "forced shutdown failed: $($_.Exception.Message)" }
  if (-not (Wait-Gone $ShellPid 15)) {
    Clear-PlannedExit $exitMarker
    Write-Log "ABORT: shell did not exit"
    try { (New-Object -ComObject WScript.Shell).Popup("DSH did not close. Please exit it from the tray and reopen it.", 0, "dsh-hot-restart", 48) } catch { }
    exit 3
  }
}

# Only clean up the shell's original listener if its process identity still matches.
Write-Log "shell exited: shellPid=$ShellPid elapsedMs=$($phaseTimer.ElapsedMilliseconds)"
$phaseTimer.Restart()
$portFree = Wait-PortFree 25
if (-not $portFree -and $listenerBefore) {
  $listenerAfter = Find-OwnedListener
  if (Test-SameListener $listenerBefore $listenerAfter) {
    try {
      $status = Invoke-CimMethod -InputObject $listenerAfter -MethodName Terminate -ErrorAction Stop
      Write-Log "residual DSH listener termination returned $($status.ReturnValue)"
    } catch { Write-Log "residual DSH listener cleanup failed: $($_.Exception.Message)" }
    $portFree = Wait-PortFree 10
  }
}
Write-Log "port free: $portFree elapsedMs=$($phaseTimer.ElapsedMilliseconds)"

$newPid = 0
$workDir = Split-Path -Parent $ExePath
try {
  $startInfo = New-Object System.Diagnostics.ProcessStartInfo
  $startInfo.FileName = $ExePath
  $startInfo.Arguments = $arguments
  $startInfo.WorkingDirectory = $workDir
  $startInfo.UseShellExecute = $false
  $startInfo.CreateNoWindow = $true
  $newPid = [System.Diagnostics.Process]::Start($startInfo).Id
} catch { Write-Log "direct launch failed: $($_.Exception.Message)" }

if (-not (Wait-Shell $newPid)) {
  $newPid = 0
  try {
    $result = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{
      CommandLine = $commandLine
      CurrentDirectory = $workDir
    } -ErrorAction Stop
    if ($result.ReturnValue -eq 0) { $newPid = [int]$result.ProcessId }
  } catch { Write-Log "WMI launch failed: $($_.Exception.Message)" }
}
if (Wait-Shell $newPid) {
  $newShell = Get-Process -Id $newPid -ErrorAction SilentlyContinue
  $newStartedAt = if ($newShell) { $newShell.StartTime }
  $observed = Get-CimInstance Win32_Process -Filter "ProcessId=$newPid" -ErrorAction SilentlyContinue
  $newCreation = if ($observed -and $observed.CreationDate) {
    [System.Management.ManagementDateTimeConverter]::ToDmtfDateTime($observed.CreationDate)
  }
  $successorMarker = Get-PlannedExitPath $newPid $newCreation
  Show-Shell $newPid $successorMarker
  Start-Sleep -Seconds 12
  if ($successorMarker -and [IO.File]::Exists($successorMarker)) {
    Write-Log "instance superseded by a later restart: $newPid"
    exit 0
  }
  $current = Get-Process -Id $newPid -ErrorAction SilentlyContinue
  if ($current -and $current.Path -eq $ExePath -and $current.StartTime -eq $newStartedAt) {
    Write-Log "instance still alive after 12s: $newPid"
    exit 0
  }
}

Write-Log 'FAILED: could not start DSH automatically'
try {
  $diagnose = Join-Path $PSScriptRoot '..\tools\diagnose.ps1'
  $stateArg = if ($LogPath) { ' -StateDir "{0}"' -f (Split-Path -Parent $LogPath) } else { '' }
  Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -WindowStyle Hidden -ArgumentList (
    ('-NoProfile -ExecutionPolicy Bypass -File "{0}" -Trigger relaunch-failed' -f $diagnose) + $stateArg
  )
  (New-Object -ComObject WScript.Shell).Popup("DSH was closed but could not be restarted automatically. Please start DSH manually.", 0, "dsh-hot-restart", 48)
} catch { }
exit 4
