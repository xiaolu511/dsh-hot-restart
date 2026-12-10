' Double-click to dispatch a validated restart helper without a console.
' Keep ASCII for Windows Script Host.
Option Explicit

Dim fso, sh, svc, col, item, shellPid, exePath, helper, logPath, profileDir
Dim cls, rc, helperPid, port, ok, createdAt
Dim psHelper, psExe, psLine, stateDir, dshHome, ticketPath

Set fso = CreateObject("Scripting.FileSystemObject")
Set sh = CreateObject("WScript.Shell")

' --check: compile-only switch for the test suite. VBScript compiles the whole
' file before executing, so this still catches syntax errors - but it never
' touches DSH. Never syntax-check this tool by simply running it!
If WScript.Arguments.Count > 0 Then
  If LCase("" & WScript.Arguments(0)) = "--check" Then WScript.Quit 0
End If

Set svc = GetObject("winmgmts:\\.\root\cimv2")

Function Alive(pid)
  Dim qq
  Alive = False
  On Error Resume Next
  Set qq = svc.ExecQuery("SELECT ProcessId FROM Win32_Process WHERE ProcessId=" & pid)
  If IsObject(qq) Then
    If qq.Count > 0 Then Alive = True
  End If
  On Error GoTo 0
End Function

helper = fso.BuildPath(fso.GetParentFolderName(fso.GetParentFolderName(WScript.ScriptFullName)), "lib\relaunch.vbs")
If Not fso.FileExists(helper) Then
  MsgBox "Relaunch helper not found:" & vbCrLf & helper, 16, "DSH hot restart"
  WScript.Quit 1
End If

' --- find the desktop shell: any DSH-ish GUI process that is not a child role -
shellPid = 0
exePath = ""
Set col = svc.ExecQuery("SELECT ProcessId, Name, CommandLine, ExecutablePath, CreationDate FROM Win32_Process WHERE Name LIKE '%dsh%' OR Name LIKE '%harness%' OR Name LIKE '%deepseek%'")
For Each item In col
  Dim cmd, nm
  cmd = "" & item.CommandLine
  nm = LCase("" & item.Name)
  If InStr(cmd, "--type=") = 0 _
     And InStr(cmd, "dsh-desktop-host") = 0 _
     And InStr(cmd, "--expose-internals") = 0 _
     And nm <> "node.exe" And nm <> "cmd.exe" And nm <> "powershell.exe" And nm <> "wscript.exe" Then
    If item.ExecutablePath <> "" Then
      shellPid = CLng(item.ProcessId)
      exePath = "" & item.ExecutablePath
      createdAt = "" & item.CreationDate
    End If
  End If
Next

If shellPid = 0 Or exePath = "" Then
  MsgBox "No DSH desktop window found." & vbCrLf & vbCrLf & _
         "If DSH is closed, just start it normally.", 48, "DSH hot restart"
  WScript.Quit 1
End If

profileDir = sh.ExpandEnvironmentStrings("%USERPROFILE%")
dshHome = EnvValue("DSH_HOME")
If dshHome = "" Then dshHome = profileDir & "\.dsh"
stateDir = EnvValue("DSH_HOT_RESTART_HOME")
If stateDir = "" Then stateDir = fso.BuildPath(dshHome, "hot-restart")
stateDir = fso.GetAbsolutePathName(stateDir)
On Error Resume Next
If Not fso.FolderExists(dshHome) Then fso.CreateFolder dshHome
If Not fso.FolderExists(stateDir) Then fso.CreateFolder stateDir
On Error GoTo 0
If Not fso.FolderExists(stateDir) Or createdAt = "" Then
  MsgBox "Unable to prepare the restart state directory or verify the DSH process.", 48, "DSH hot restart"
  WScript.Quit 2
End If
logPath = fso.BuildPath(stateDir, "restart.log")

Function EnvValue(name)
  Dim marker, value
  marker = "%" & name & "%"
  value = sh.ExpandEnvironmentStrings(marker)
  If value = marker Then value = ""
  EnvValue = value
End Function

' --- the web port belongs to the host half, a child of the shell ------------
port = 0
On Error Resume Next
Dim q, c, kidQ
Set q = GetObject("winmgmts:\\.\root\StandardCimv2").ExecQuery("SELECT OwningProcess, LocalPort FROM MSFT_NetTCPConnection WHERE State=2")
For Each c In q
  Set kidQ = svc.ExecQuery("SELECT ProcessId FROM Win32_Process WHERE ProcessId=" & c.OwningProcess & " AND ParentProcessId=" & shellPid)
  If IsObject(kidQ) Then
    If kidQ.Count > 0 Then port = CLng(c.LocalPort)
  End If
Next
On Error GoTo 0

Sub Dispatch(commandLine)
  On Error Resume Next
  Err.Clear
  rc = -1
  helperPid = 0
  Set cls = GetObject("winmgmts:\\.\root\cimv2:Win32_Process")
  ' Create returns a return code and fills ByRef ProcessId (never an object).
  rc = cls.Create(commandLine, sh.ExpandEnvironmentStrings("%SystemRoot%"), Null, helperPid)
  If Err.Number <> 0 Then rc = -1
  On Error GoTo 0
End Sub

Function TryHelper(commandLine, timeoutMs)
  Dim elapsed, pending
  TryHelper = False
  ticketPath = fso.BuildPath(stateDir, "restart-" & fso.GetTempName())
  On Error Resume Next
  Err.Clear
  Set pending = fso.CreateTextFile(ticketPath, False)
  If Err.Number <> 0 Then Exit Function
  pending.Close
  Dispatch Replace(commandLine, "<ticket>", ticketPath)
  If rc = 0 And helperPid > 0 Then
    For elapsed = 0 To timeoutMs Step 150
      If Not Alive(helperPid) Then Exit For
      If fso.FileExists(ticketPath & ".ready") Then
        Err.Clear
        fso.MoveFile ticketPath & ".ready", ticketPath & ".commit"
        TryHelper = Err.Number = 0
        Exit For
      End If
      WScript.Sleep 150
    Next
  End If
  If Not TryHelper Then
    fso.DeleteFile ticketPath
    fso.DeleteFile ticketPath & ".ready"
    fso.DeleteFile ticketPath & ".commit"
  End If
  On Error GoTo 0
End Function

ok = TryHelper("wscript.exe //B """ & helper & """ " & shellPid & " """ & exePath & """ """ & logPath & """ " & port & " ""<ticket>"" """ & createdAt & """", 8000)
If Not ok Then
  psHelper = fso.BuildPath(fso.GetParentFolderName(helper), "relaunch.ps1")
  psExe = sh.ExpandEnvironmentStrings("%SystemRoot%") & "\System32\WindowsPowerShell\v1.0\powershell.exe"
  If fso.FileExists(psHelper) And fso.FileExists(psExe) Then
    psLine = """" & psExe & """ -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & psHelper & """ -ShellPid " & shellPid & " -ExePath """ & exePath & """ -LogPath """ & logPath & """ -Port " & port & " -Ticket ""<ticket>"" -Created """ & createdAt & """"
    ok = TryHelper(psLine, 12000)
  End If
End If
If Not ok Then
  MsgBox "No helper was ready. DSH was left running.", 48, "DSH hot restart"
  WScript.Quit 3
End If
WScript.Quit 0
