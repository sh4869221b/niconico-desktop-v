@echo off
setlocal
set "FONTCONFIG_FILE=%~dp0fonts.conf"
set "FONTCONFIG_PATH=%~dp0"
if defined NICONICO_GUI_PACKAGE_FIXTURE (
    "%~dp0NiconicoDesktopV-GUI.exe" --gui-stream --fixture
) else (
    "%~dp0NiconicoDesktopV-GUI.exe" --gui-stream
)
