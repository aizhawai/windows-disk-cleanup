@echo off
chcp 65001 >nul
setlocal
cd /d "%~dp0"

echo ============================================================
echo   C: disk audit  (READ ONLY - nothing is deleted)
echo ============================================================
echo.

powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Scan-Disk.ps1" -Drive C: -OutDir "%~dp0reports"

echo.
echo Opening the report folder ...
start "" "%~dp0reports"
echo.
pause