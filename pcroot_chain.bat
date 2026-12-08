@echo off
rem PMX110 PC-side temporary root injection (KozRoot 98260 chain, 17.0.1.x kernels)
cd /d "%~dp0"
where pwsh >nul 2>nul
if %errorlevel%==0 (
    pwsh -NoProfile -ExecutionPolicy Bypass -File "%~dp0pcroot_chain.ps1" %*
) else (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0pcroot_chain.ps1" %*
)
if "%~1"=="" pause
