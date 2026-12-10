' ============================================================================
' dsh-hot-restart :: relaunch helper (console-free)
' ----------------------------------------------------------------------------
' Dispatched by the host or standalone launcher with a unique restart ticket.
' The validated helper claims the ticket, waits for the launcher's commit, and
' owns shutdown and relaunch. Keep this file ASCII for Windows Script Host.
' ============================================================================
Option Explicit

Dim shellPid, exePath, logPath, portNo, ticket, created
Dim fso, svc, sh, workDir, waited, ok, rp
Dim phaseStart, portFree
Dim msgFail, oldShell, launchCommand, launchArgs, previousInstances, newPid, newCreated, exitMarker, taskkillExe, listenerBefore, listenerAfter

Set fso = CreateObject("Scripting.FileSystemObject")
Set sh = CreateObject("WScript.Shell")

If WScript.Arguments.Count = 1 Then
  If LCase(WScript.Arguments(0)) = "--check" Then WScript.Quit 0
End If
If WScript.Arguments.Count <> 6 Then
  WScript.Quit 2
End If

shellPid = CLng(WScript.Arguments(0))
exePath = WScript.Arguments(1)
logPath = WScript.Arguments(2)
portNo = CLng(WScript.Arguments(3))
ticket = WScript.Arguments(4)
created = WScript.Arguments(5)
If shellPid <= 0 Or ticket = "" Or created = "" Then WScript.Quit 2
workDir = fso.GetParentFolderName(exePath)
taskkillExe = sh.ExpandEnvironmentStrings("%SystemRoot%") & "\System32\taskkill.exe"

' Built with ChrW so this file stays pure ASCII.
msgFail = "DSH was closed but could not be restarted automatically." & vbCrLf & vbCrLf _
  & ChrW(68) & ChrW(83) & ChrW(72) & ChrW(32) & ChrW(24050) & ChrW(20851) & ChrW(38381) & ChrW(65292) _
  & ChrW(20294) & ChrW(33258) & ChrW(21160) & ChrW(37325) & ChrW(21551) & ChrW(22833) & ChrW(36133) _
  & ChrW(12290) & ChrW(35831) & ChrW(25163) & ChrW(21160) & ChrW(25171) & ChrW(24320) & ChrW(32) _
  & ChrW(68) & ChrW(83) & ChrW(72) & ChrW(12290)

Set svc = GetObject("winmgmts:\\.\root\cimv2")

Sub WriteLog(msg)
  Dim f
  On Error Resume Next
  If logPath = "" Then Exit Sub
  Set f = fso.OpenTextFile(logPath, 8, True)
  f.WriteLine Now & " [relaunch] " & msg
  f.Close
  On Error GoTo 0
End Sub

Function Alive(pid)
  Dim q
  Alive = False
  On Error Resume Next
  Set q = svc.ExecQuery("SELECT ProcessId FROM Win32_Process WHERE ProcessId=" & pid)
  If IsObject(q) Then
    If q.Count > 0 Then Alive = True
  End If
  On Error GoTo 0
End Function

Function QueryProcess(pid)
  Dim q, p
  Set QueryProcess = Nothing
  On Error Resume Next
  Set q = svc.ExecQuery("SELECT * FROM Win32_Process WHERE ProcessId=" & pid)
  If IsObject(q) Then
    For Each p In q
      Set QueryProcess = p
    Next
  End If
  On Error GoTo 0
End Function

Function Identified(p)
  Identified = False
  If p Is Nothing Then Exit Function
  If IsNull(p.ExecutablePath) Or IsNull(p.CreationDate) Then Exit Function
  Identified = StrComp(p.ExecutablePath, exePath, 1) = 0 And p.CreationDate = created
End Function

Function WaitForCommit()
  Dim i, committed
  WaitForCommit = False
  committed = ticket & ".commit"
  On Error Resume Next
  Err.Clear
  fso.MoveFile ticket, ticket & ".ready"
  If Err.Number <> 0 Then Exit Function
  WriteLog "helper ready: shellPid=" & shellPid & " port=" & portNo
  For i = 1 To 120
    If fso.FileExists(committed) Then
      Err.Clear
      fso.DeleteFile committed
      WaitForCommit = Err.Number = 0
      Exit Function
    End If
    If Not fso.FileExists(ticket & ".ready") Then
      ' The launcher renames .ready on commit, so recheck after observing its absence.
      If Not fso.FileExists(committed) Then Exit Function
    End If
    WScript.Sleep 250
  Next
  fso.DeleteFile ticket & ".ready"
  On Error GoTo 0
End Function

' When the relaunch fails there is nobody left to ask for help: DSH is gone and
' the user just sees nothing. So the helper itself starts the self check, which
' writes a report to the Desktop and opens it in Notepad.
Sub RunDiagnostics()
  Dim script, psExe
  On Error Resume Next
  script = fso.BuildPath(fso.GetParentFolderName(fso.GetParentFolderName(WScript.ScriptFullName)), "tools\diagnose.ps1")
  If Not fso.FileExists(script) Then
    WriteLog "diagnostics skipped: " & script & " not found"
    Exit Sub
  End If
  psExe = sh.ExpandEnvironmentStrings("%SystemRoot%") & "\System32\WindowsPowerShell\v1.0\powershell.exe"
  If Not fso.FileExists(psExe) Then
    WriteLog "diagnostics skipped: powershell.exe not found"
    Exit Sub
  End If
  WriteLog "starting diagnostics: " & script
  sh.Run """" & psExe & """ -NoProfile -ExecutionPolicy Bypass -File """ & script & """ -StateDir """ & fso.GetParentFolderName(logPath) & """ -Trigger relaunch-failed", 1, False
  If Err.Number <> 0 Then WriteLog "diagnostics launch failed: " & Err.Number & " " & Err.Description
  On Error GoTo 0
End Sub

' The self check writes the report path into last-report.txt next to our log.
' Wait for it so the message box can name the exact file instead of saying
' "look on your Desktop somewhere".
Function ReportPath(timeoutMs, requestedAt)
  Dim pointer, f, stream, elapsed
  ReportPath = ""
  pointer = fso.BuildPath(fso.GetParentFolderName(logPath), "last-report.txt")
  On Error Resume Next
  For elapsed = 0 To timeoutMs Step 1000
    If fso.FileExists(pointer) Then
      Set f = fso.GetFile(pointer)
      If DateDiff("s", requestedAt, f.DateLastModified) >= 0 Then
        Set stream = CreateObject("ADODB.Stream")
        stream.Type = 2
        stream.Charset = "utf-8"
        stream.Open
        stream.LoadFromFile pointer
        ReportPath = Trim(stream.ReadText(-2))
        stream.Close
      End If
    End If
    If ReportPath <> "" Then Exit Function
    WScript.Sleep 1000
  Next
  On Error GoTo 0
End Function

Sub ReportAndTell()
  Dim requestedAt
  requestedAt = Now
  RunDiagnostics
  rp = ReportPath(60000, requestedAt)
  If rp = "" Then rp = "(report is being written to the Desktop)"
  MsgBox msgFail & vbCrLf & vbCrLf & "Report: " & rp, 48, "dsh-hot-restart"
End Sub

' Ignore Electron child roles and any instance already running before shutdown.
Function ShellInstances(matchArguments)
  Dim q, p, found, command, isShell
  Set found = CreateObject("Scripting.Dictionary")
  On Error Resume Next
  Set q = svc.ExecQuery("SELECT ProcessId, ExecutablePath, CommandLine, CreationDate FROM Win32_Process WHERE Name=" & Chr(34) & fso.GetFileName(exePath) & Chr(34))
  For Each p In q
    If StrComp("" & p.ExecutablePath, exePath, 1) = 0 Then
      command = LCase("" & p.CommandLine)
      isShell = InStr(command, "--type=") = 0 And InStr(command, "dsh-desktop-host") = 0 And InStr(command, "--expose-internals") = 0
      If isShell And matchArguments Then isShell = LTrim(OriginalArguments(Trim("" & p.CommandLine))) = LTrim(launchArgs)
      If isShell Then found.Add CStr(p.ProcessId), p
    End If
  Next
  On Error GoTo 0
  Set ShellInstances = found
End Function

Function PortListeners()
  Set PortListeners = Nothing
  If portNo <= 0 Then Exit Function
  On Error Resume Next
  Set PortListeners = GetObject("winmgmts:\\.\root\StandardCimv2").ExecQuery( _
    "SELECT OwningProcess FROM MSFT_NetTCPConnection WHERE LocalPort=" & portNo & " AND State=2")
  On Error GoTo 0
End Function

Function PortBusy()
  Dim listeners
  PortBusy = False
  Set listeners = PortListeners()
  On Error Resume Next
  If Not listeners Is Nothing Then PortBusy = listeners.Count > 0
  On Error GoTo 0
End Function

Function OwnedListener()
  Dim listeners, listener, process
  Set OwnedListener = Nothing
  Set listeners = PortListeners()
  If listeners Is Nothing Then Exit Function
  On Error Resume Next
  For Each listener In listeners
    Set process = QueryProcess(listener.OwningProcess)
    If Not process Is Nothing Then
      If process.ParentProcessId = shellPid And process.CreationDate <> "" And process.ExecutablePath <> "" Then
        Set OwnedListener = process
        Exit Function
      End If
    End If
  Next
  On Error GoTo 0
End Function

Function SameListener(before, after)
  SameListener = False
  If before Is Nothing Or after Is Nothing Then Exit Function
  SameListener = before.ProcessId = after.ProcessId And before.CreationDate = after.CreationDate _
    And StrComp(before.ExecutablePath, after.ExecutablePath, 1) = 0
End Function

Function ElapsedMs(started)
  Dim seconds
  seconds = CDbl(Timer) - started
  If seconds < 0 Then seconds = seconds + 86400
  ElapsedMs = CLng(seconds * 1000)
End Function

Function WaitForPort(timeoutMs)
  Dim elapsed
  elapsed = CDbl(Timer)
  Do
    WaitForPort = Not PortBusy()
    If WaitForPort Or ElapsedMs(elapsed) >= timeoutMs Then Exit Function
    WScript.Sleep 250
  Loop
End Function

' Environment snapshot from the host: UTF-16LE, one NAME=VALUE per line, sitting next
' to our log file. Loading it is what lets a directly-launched DSH inherit the user's
' real environment (DSH_HOME, proxies, PATH, ...) instead of WmiPrvSE's.
Sub LoadRelaunchEnv()
  Dim envFile, f, line, eq, name, value, loaded
  loaded = 0
  envFile = ticket & ".env"
  On Error Resume Next
  If Not fso.FileExists(envFile) Then
    WriteLog "env snapshot not found: " & envFile
    Exit Sub
  End If
  Set f = fso.OpenTextFile(envFile, 1, False, -1)
  Do While Not f.AtEndOfStream
    line = f.ReadLine
    eq = InStr(line, "=")
    If eq > 1 Then
      name = Left(line, eq - 1)
      value = Mid(line, eq + 1)
      sh.Environment("PROCESS")(name) = value
      loaded = loaded + 1
    End If
  Loop
  f.Close
  fso.DeleteFile envFile
  On Error GoTo 0
  WriteLog "env snapshot loaded: " & loaded & " vars"
End Sub

Function OriginalArguments(command)
  Dim boundary
  If Left(command, 1) = """" Then
    boundary = InStr(2, command, """")
  ElseIf StrComp(Left(command, Len(exePath)), exePath, 1) = 0 Then
    boundary = Len(exePath)
  Else
    boundary = 1
    Do While boundary <= Len(command)
      If Mid(command, boundary, 1) = " " Or Mid(command, boundary, 1) = vbTab Then Exit Do
      boundary = boundary + 1
    Loop
    boundary = boundary - 1
  End If
  OriginalArguments = Mid(command, boundary + 1)
End Function

' Start DSH from this process: no console window (wscript has none) and the
' environment snapshot we loaded is inherited by the child.
Function LaunchDirect()
  Dim cmd
  LaunchDirect = False
  cmd = launchCommand
  ' WScript.Shell.Run expands percent-delimited environment variables.
  If sh.ExpandEnvironmentStrings(cmd) <> cmd Then Exit Function
  WriteLog "launching DSH directly"
  On Error Resume Next
  sh.CurrentDirectory = workDir
  sh.Run cmd, 0, False
  If Err.Number = 0 Then LaunchDirect = True
  If Err.Number <> 0 Then WriteLog "direct launch failed: " & Err.Number & " " & Err.Description
  On Error GoTo 0
End Function

' NOTE about the window (measured 2026-10-13): window-watch2.log said "it comes up by
' itself, visible and foreground" - that was WRONG, an instrument bug: it looked for the
' window through Process.MainWindowHandle, which is 0 for a window that has never been
' shown, so it could only ever see the moment the user's tray click made the window
' visible. window-watch3.log fixed that by enumerating all top-level windows (hidden ones
' included) and shows what really happens:
'
'   13:17:33  direct launch
'   13:17:34  hwnd=722472 HIDDEN class=Chrome_WidgetWin_1   <- window exists, hidden
'   13:17:45  still HIDDEN
'   13:17:56  visible                                        <- only after a tray click
'
' So the shell creates its main window about a second after launch and keeps it hidden.
' ShowMainWindow (below, calling show-window.ps1) shows it right after the launch.

' Show the DSH main window once its page is painted.
' Showing a hidden window needs no foreground rights, so a background process can do it.
' Fire and forget: if it is blocked (antivirus, policy) the restart is unaffected and the
' user can still reach the window through the tray.
Sub ShowMainWindow(targetPid, plannedExit)
  Dim script, psExe, cmd, startup, proc, showPid, rc
  On Error Resume Next
  If plannedExit = "" Then Exit Sub
  script = fso.BuildPath(fso.GetParentFolderName(WScript.ScriptFullName), "show-window.ps1")
  If Not fso.FileExists(script) Then
    WriteLog "show skipped: " & script & " not found"
    Exit Sub
  End If
  psExe = sh.ExpandEnvironmentStrings("%SystemRoot%") & "\System32\WindowsPowerShell\v1.0\powershell.exe"
  cmd = """" & psExe & """ -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & script & """ -TargetPid " & targetPid & " -PlaceholderTitle """ & fso.GetBaseName(exePath) & """"
  cmd = cmd & " -PlannedExitPath """ & plannedExit & """"
  ' Launch through WMI with ShowWindow = 0. Two reasons:
  '   1. a console program started with sh.Run can flash a white console window for a
  '      moment, and the user reads that as a bug (they reported exactly that);
  '   2. a WMI-created process is outside DSH's job, so it survives whatever happens next.
  Set startup = svc.Get("Win32_ProcessStartup").SpawnInstance_()
  startup.ShowWindow = 0
  Set proc = svc.Get("Win32_Process")
  showPid = 0
  rc = proc.Create(cmd, workDir, startup, showPid)
  If Err.Number <> 0 Then
    WriteLog "show dispatch failed: " & Err.Number & " " & Err.Description
  Else
    WriteLog "show window dispatched rc=" & rc & " pid=" & showPid
  End If
  On Error GoTo 0
End Sub

Function LaunchViaWmi()
  Dim cls, rc, newPid, attempt
  LaunchViaWmi = False
  For attempt = 1 To 4
    On Error Resume Next
    Err.Clear
    rc = -1
    newPid = 0
    Set cls = GetObject("winmgmts:\\.\root\cimv2:Win32_Process")
    ' NOTE: Win32_Process.Create returns a uint32 return code and fills the
    ' ByRef ProcessId - it does NOT return an object (assigning it with Set
    ' fails with "Object required", 424).
    rc = cls.Create(launchCommand, workDir, Null, newPid)
    If Err.Number = 0 Then
      WriteLog "create attempt " & attempt & " rc=" & rc & " pid=" & newPid
      If rc = 0 Then
        LaunchViaWmi = True
        On Error GoTo 0
        Exit Function
      End If
    Else
      WriteLog "create attempt " & attempt & " failed: " & Err.Number & " " & Err.Description
    End If
    On Error GoTo 0
    WScript.Sleep 700
  Next
  WriteLog "WMI create gave up after 4 attempts"
End Function

Function WaitForInstance(timeoutMs)
  Dim elapsed, found, key, candidate
  WaitForInstance = 0
  For elapsed = 0 To timeoutMs Step 250
    Set found = ShellInstances(True)
    For Each key In found.Keys
      If Not previousInstances.Exists(key) Then
        Set candidate = found(key)
        newCreated = "" & candidate.CreationDate
        WaitForInstance = candidate.ProcessId
        Exit Function
      End If
    Next
    WScript.Sleep 250
  Next
End Function

Function PlannedExitPath(pid, creation)
  Dim format
  PlannedExitPath = ""
  Set format = New RegExp
  format.Pattern = "^\d{14}\.\d{6}[+-]\d{3}$"
  If pid <= 0 Or Not format.Test(creation) Then Exit Function
  PlannedExitPath = fso.BuildPath(fso.GetParentFolderName(ticket), "planned-exit-" & pid & "-" & creation)
End Function

Sub MarkPlannedExit(marker)
  Dim file
  If marker = "" Then Exit Sub
  On Error Resume Next
  Set file = fso.CreateTextFile(marker, True)
  file.Close
  On Error GoTo 0
End Sub

Sub ClearPlannedExit(marker)
  If marker = "" Then Exit Sub
  On Error Resume Next
  fso.DeleteFile marker
  On Error GoTo 0
End Sub

Function WasRestartedAgain(pid, creation)
  Dim marker
  WasRestartedAgain = False
  marker = PlannedExitPath(pid, creation)
  If marker <> "" Then WasRestartedAgain = fso.FileExists(marker)
End Function

Sub CleanTicketFiles()
  On Error Resume Next
  fso.DeleteFile ticket & ".env"
  fso.DeleteFile ticket & ".vbs"
  On Error GoTo 0
End Sub

WriteLog "helper started: shellPid=" & shellPid & " port=" & portNo & " exe=" & exePath
Set oldShell = QueryProcess(shellPid)
If Not fso.FileExists(exePath) Or Not Identified(oldShell) Then
  WriteLog "ABORT: original shell identity could not be confirmed"
  WScript.Quit 2
End If
If IsNull(oldShell.CommandLine) Then WScript.Quit 2
launchCommand = Trim(oldShell.CommandLine)
If launchCommand = "" Then WScript.Quit 2
launchArgs = OriginalArguments(launchCommand)
launchCommand = """" & exePath & """" & launchArgs
Set previousInstances = ShellInstances(False)
Set listenerBefore = OwnedListener()
If Not WaitForCommit() Then
  WriteLog "ABORT: restart ticket was cancelled or never committed"
  WScript.Quit 5
End If
LoadRelaunchEnv
CleanTicketFiles

' Give the launcher time to flush its response before closing the window.
WScript.Sleep 300
Set oldShell = QueryProcess(shellPid)
If Not Identified(oldShell) Then
  WriteLog "ABORT: original shell changed before shutdown"
  WScript.Quit 7
End If
' Record the validated target before closing it, so an earlier helper can
' tell this deliberate exit from a crash during its startup observation.
exitMarker = PlannedExitPath(shellPid, created)
MarkPlannedExit exitMarker
WriteLog "close requested: shellPid=" & shellPid
phaseStart = CDbl(Timer)
sh.Run """" & taskkillExe & """ /PID " & shellPid, 0, True
waited = 0
Do While Alive(shellPid) And waited < 3000
  WScript.Sleep 250
  waited = waited + 250
Loop
If Alive(shellPid) Then
  Set oldShell = QueryProcess(shellPid)
  If Not Identified(oldShell) Then
    ClearPlannedExit exitMarker
    WriteLog "ABORT: original shell changed before forced shutdown"
    WScript.Quit 7
  End If
  On Error Resume Next
  ok = oldShell.Terminate()
  If Err.Number <> 0 Or ok <> 0 Then WriteLog "forced shutdown failed"
  On Error GoTo 0
  waited = 0
  Do While Alive(shellPid) And waited < 15000
    WScript.Sleep 250
    waited = waited + 250
  Loop
End If
If Alive(shellPid) Then
  ClearPlannedExit exitMarker
  WriteLog "ABORT: shell did not exit"
  MsgBox "DSH did not close. Please exit it from the tray and reopen it.", 48, "dsh-hot-restart"
  WScript.Quit 3
End If

WriteLog "shell exited: shellPid=" & shellPid & " elapsedMs=" & ElapsedMs(phaseStart)
phaseStart = CDbl(Timer)
portFree = WaitForPort(25000)
If Not portFree And Not listenerBefore Is Nothing Then
  Set listenerAfter = OwnedListener()
  If SameListener(listenerBefore, listenerAfter) Then
    On Error Resume Next
    ok = listenerAfter.Terminate()
    WriteLog "residual DSH listener termination returned " & ok
    On Error GoTo 0
    portFree = WaitForPort(10000)
  End If
End If
WriteLog "port free: " & portFree & " elapsedMs=" & ElapsedMs(phaseStart)

newPid = 0
If LaunchDirect() Then newPid = WaitForInstance(20000)
If newPid = 0 Then
  WriteLog "direct launch did not come up; trying WMI"
  If LaunchViaWmi() Then newPid = WaitForInstance(20000)
End If
If newPid = 0 Then
  WriteLog "WMI launch did not come up; trying ShellExecute"
  On Error Resume Next
  CreateObject("Shell.Application").ShellExecute exePath, LTrim(launchArgs), workDir, "open", 1
  On Error GoTo 0
  newPid = WaitForInstance(15000)
End If
If newPid > 0 Then
  ShowMainWindow newPid, PlannedExitPath(newPid, newCreated)
  WScript.Sleep 12000
  If WasRestartedAgain(newPid, newCreated) Then
    WriteLog "instance superseded by a later restart: " & newPid
    WScript.Quit 0
  End If
  Set oldShell = QueryProcess(newPid)
  If Not oldShell Is Nothing Then
    If oldShell.CreationDate = newCreated And StrComp("" & oldShell.ExecutablePath, exePath, 1) = 0 Then
      WriteLog "instance still alive after 12s: " & newPid
      WScript.Quit 0
    End If
  End If
  WriteLog "instance disappeared within 12s of starting"
End If
WriteLog "FAILED: could not start DSH automatically"
ReportAndTell
WScript.Quit 4
