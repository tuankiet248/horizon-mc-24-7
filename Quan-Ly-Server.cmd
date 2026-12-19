@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Quan-Ly-Server.ps1"
if errorlevel 1 pause
