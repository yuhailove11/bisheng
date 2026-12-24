@echo off
setlocal
cd /d "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0my_package.ps1" %*
set "exit_code=%ERRORLEVEL%"
endlocal & exit /b %exit_code%
