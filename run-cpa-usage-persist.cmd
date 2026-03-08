@echo off
setlocal

REM Usage:
REM - Double-click to start the usage persist script.
REM - Bypass ExecutionPolicy without changing system settings.
REM - Enable guards by default:
REM   - cpa guard: auto-restart cli-proxy-api.exe when it exits.
REM   - ccs guard: auto-restart cc switch when it exits.
REM - All args are forwarded to scripts\cpa-usage-persist.ps1
REM - Example takeover mode: run-cpa-usage-persist.cmd -Takeover

cd /d "%~dp0"

REM PowerShell 7 (pwsh) is required because the script contains UTF-8 Chinese text
REM and the current script set is verified against pwsh.
where pwsh.exe >nul 2>nul
if %ERRORLEVEL%==0 (
  pwsh.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\cpa-usage-persist.ps1" -EnableCpaGuard -EnableCcsGuard %*
) else (
  echo [ERROR] Missing PowerShell 7: pwsh.exe
  echo [HINT] Please install PowerShell 7 first, then rerun this file.
  echo [HINT] Download: https://aka.ms/powershell-release?tag=stable
  exit /b 1
)
