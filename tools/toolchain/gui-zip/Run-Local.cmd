@echo off
setlocal
set "FONTCONFIG_FILE=%~dp0fonts.conf"
set "FONTCONFIG_PATH=%~dp0"
start "" /b /wait "%~dp0NiconicoDesktopV-GUI.exe" --local-video
exit /b %errorlevel%
