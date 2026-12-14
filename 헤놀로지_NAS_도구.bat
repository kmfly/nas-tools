@echo off
rem version: v1.1.1 (2026-12-14)
rem NAS tool launcher: backup / restore / loader USB (one menu)
rem Opens in Windows Terminal (nicer fonts) if available, otherwise in PowerShell console
set "PS1=%~dp0nas_tool.ps1"
where wt.exe >nul 2>nul
if %errorlevel%==0 (
  powershell -NoProfile -Command "Start-Process wt.exe -Verb RunAs -ArgumentList ('powershell -NoProfile -ExecutionPolicy Bypass -File \"' + $env:PS1 + '\"')"
  if not errorlevel 1 exit /b
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%PS1%"
