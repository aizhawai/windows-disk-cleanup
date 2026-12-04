@echo off
chcp 65001 >nul
setlocal
cd /d "%~dp0"

rem Interactive checkbox cleaner: tick the L1 junk categories you want to clean.
start "" /wait powershell -STA -NoProfile -ExecutionPolicy Bypass -File "%~dp0Clean-GUI.ps1"

if errorlevel 1 (
    echo.
    echo The cleaner exited with an error. Run it directly to see the message:
    echo   powershell -STA -NoProfile -ExecutionPolicy Bypass -File "%~dp0Clean-GUI.ps1"
    pause
)