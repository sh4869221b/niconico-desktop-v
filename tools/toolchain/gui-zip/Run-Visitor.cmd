@echo off
setlocal
if not "%~1"=="" exit /b 1
"%~dp0Start-Visitor.exe"
exit /b %errorlevel%
