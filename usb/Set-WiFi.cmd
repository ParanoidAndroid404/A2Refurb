@echo off
REM Opens the A2Refurb Wi-Fi setup window. Saves A2Guest.xml next to this file (old one is backed up).
start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "%~dp0Set-WiFi.ps1"
