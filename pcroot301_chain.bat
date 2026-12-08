@echo off
rem PMX110 PC-side temporary root injection (KozRoot301 chain, 17.0.2.301 kernel)
cd /d "%~dp0"
where pwsh >nul 2>nul
if %errorlevel%==0 (
    pwsh -NoProfile -ExecutionPolicy Bypass -File "%~dp0pcroot301_chain.ps1" %*
) else (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0pcroot301_chain.ps1" %*
)
if "%~1"=="" pause
