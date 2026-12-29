@echo off
setlocal
set "COOP_GAME_DIR=%~dp0"
if "%COOP_GAME_DIR:~-1%"=="\" set "COOP_GAME_DIR=%COOP_GAME_DIR:~0,-1%"
powershell -NoProfile -ExecutionPolicy Bypass -File "%COOP_GAME_DIR%\CoopMod\install_helper.ps1" -Mode uninstall
set "EC=%ERRORLEVEL%"
if not "%COOP_NO_PAUSE%"=="1" pause
exit /b %EC%
