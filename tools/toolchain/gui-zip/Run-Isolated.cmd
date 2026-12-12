@echo off
setlocal
if not defined LOCALAPPDATA exit /b 1
set "FONTCONFIG_FILE=%~dp0fonts.conf"
set "FONTCONFIG_PATH=%~dp0"
set "NICONICO_FIXTURE_LIBRARY_DIR=%LOCALAPPDATA%\NiconicoDesktopV-GUI-Trial"
start "" /b /wait "%~dp0NiconicoDesktopV-GUI.exe" --gui-stream --fixture
exit /b %errorlevel%
