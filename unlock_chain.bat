@echo off
setlocal
cd /d "%~dp0"
where pwsh >nul 2>nul
if %errorlevel%==0 (
    pwsh -NoProfile -ExecutionPolicy Bypass -File "%~dp0unlock_chain.ps1" %*
) else (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0unlock_chain.ps1" %*
)
echo.
echo Exit code: %errorlevel%
if "%~1"=="" pause