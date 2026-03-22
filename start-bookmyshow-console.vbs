Set shell = CreateObject("WScript.Shell")
shell.Run "powershell.exe -STA -ExecutionPolicy Bypass -File ""D:\kodeks\watch-bookmyshow-console.ps1"" -ConfigPath ""D:\kodeks\bms.config.json""", 1, False
Set shell = Nothing
