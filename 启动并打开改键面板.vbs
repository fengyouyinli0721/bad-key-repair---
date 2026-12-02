Set fso = CreateObject("Scripting.FileSystemObject")
Set sh  = CreateObject("WScript.Shell")
baseDir = fso.GetParentFolderName(WScript.ScriptFullName)
ahkExe  = fso.BuildPath(baseDir, "bin\AutoHotkey64.exe")
script  = fso.BuildPath(baseDir, "SmartKeyRemap.ahk")
sh.CurrentDirectory = baseDir
sh.Run """" & ahkExe & """ """ & script & """ --gui", 0, False
