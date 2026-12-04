@echo off
chcp 65001 >nul
setlocal
cd /d "%~dp0"

echo ============================================================
echo   C: disk cleanup - LOW RISK categories only
echo   Step 1: dry run (nothing is deleted)
echo ============================================================
echo.

powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Clear-Disk.ps1" -Category safe

echo.
echo ============================================================
echo   Close browsers / builds first, then confirm.
echo ============================================================
set /p GO=Type YES and press Enter to DELETE the items above, or just press Enter to cancel:
echo.

if /i "%GO%"=="YES" (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Clear-Disk.ps1" -Category safe -Execute -Force
    echo.
    echo Done. Free space:
    powershell -NoProfile -Command "Get-CimInstance Win32_LogicalDisk -Filter \"DeviceID='C:'\" | ForEach-Object { '{0} GB free of {1} GB' -f [math]::Round($_.FreeSpace/1GB,2), [math]::Round($_.Size/1GB,2) }"
) else (
    echo Cancelled - nothing was deleted.
)

echo.
pause