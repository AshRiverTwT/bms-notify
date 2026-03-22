Set shell = CreateObject("WScript.Shell")
shell.Run "powershell.exe -WindowStyle Hidden -ExecutionPolicy Bypass -File ""D:\kodeks\watch-bookmyshow.ps1"" -ConfigPath ""D:\kodeks\bms.config.json""", 0, False
Set shell = Nothing
