@echo off
setlocal
cd /d "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0docker\install.ps1" %*
set "exit_code=%ERRORLEVEL%"
endlocal & exit /b %exit_code%
