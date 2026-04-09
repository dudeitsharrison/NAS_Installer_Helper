@echo off
REM NAS Installer Helper - launcher
REM Invokes the sibling .ps1. The .ps1 handles its own UAC self-elevation.
set "SCRIPT_DIR=%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_DIR%NAS-Installer-Helper.ps1"
