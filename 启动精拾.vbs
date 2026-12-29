Option Explicit
Dim shell, files, folder, python, script
Set files = CreateObject("Scripting.FileSystemObject")
Set shell = CreateObject("WScript.Shell")
folder = files.GetParentFolderName(WScript.ScriptFullName)
python = files.BuildPath(folder, ".venv\Scripts\pythonw.exe")
script = files.BuildPath(folder, "app.py")
If Not files.FileExists(python) Then
  MsgBox "Run setup.ps1 first to install the project dependencies.", 48, "Jingshi"
  WScript.Quit 1
End If
shell.CurrentDirectory = folder
shell.Run """" & python & """ """ & script & """", 0, False
