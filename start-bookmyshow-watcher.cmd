@echo off
setlocal
cd /d "%~dp0"
powershell.exe -ExecutionPolicy Bypass -File "%~dp0watch-bookmyshow.ps1" -ConfigPath "%~dp0bms.config.json"
