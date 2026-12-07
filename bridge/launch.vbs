' 无窗口启动看护：wscript 自己不带控制台，Windows Terminal 也就不会弹窗。
Option Explicit
Dim fso, sh, dir, cmd
Set fso = CreateObject("Scripting.FileSystemObject")
Set sh = CreateObject("WScript.Shell")
dir = fso.GetParentFolderName(WScript.ScriptFullName)
cmd = "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & dir & "\MideaHeaterWatch.ps1"""
sh.Run cmd, 0, False
