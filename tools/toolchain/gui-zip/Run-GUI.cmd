@echo off
setlocal
set "FONTCONFIG_FILE=%~dp0fonts.conf"
set "FONTCONFIG_PATH=%~dp0"
if defined NICONICO_GUI_PACKAGE_FIXTURE (
    start "" /b /wait "%~dp0NiconicoDesktopV-GUI.exe" --gui-stream --fixture
) else (
    start "" /b /wait "%~dp0NiconicoDesktopV-GUI.exe" --gui-stream
)
exit /b %errorlevel%
