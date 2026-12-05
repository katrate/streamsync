@echo off
setlocal

set "APP_NAME=StreamSync"
set "SCRIPT_DIR=%~dp0"

:: The installer sits next to StreamSync.exe in the extracted package.
if not exist "%SCRIPT_DIR%StreamSync.exe" (
    echo [StreamSync] Put this install.bat in the same folder as StreamSync.exe, then run it again.
    echo.
    pause
    exit /b 1
)

set "MODE=install"
if /i "%~1"=="uninstall" set "MODE=uninstall"
if /i "%~1"=="--uninstall" set "MODE=uninstall"

if /i "%MODE%"=="uninstall" goto :uninstall

:: Default install location: Program Files when elevated, otherwise LocalAppData.
set "INSTALL_DIR=%ProgramFiles%\%APP_NAME%"
net session >nul 2>&1
if errorlevel 1 set "INSTALL_DIR=%LOCALAPPDATA%\%APP_NAME%"
if not "%~2"=="" set "INSTALL_DIR=%~2"

echo.
echo  StreamSync Setup
echo  ---------------
echo  Install folder:
echo    %INSTALL_DIR%
echo.

if not exist "%INSTALL_DIR%" (
    mkdir "%INSTALL_DIR%" 2>nul
    if errorlevel 1 (
        echo [StreamSync] Could not create the install folder.
        pause
        exit /b 1
    )
)

echo  Copying files...
robocopy "%SCRIPT_DIR%" "%INSTALL_DIR%" /E /NFL /NDL /NJH /NJS /NC /NS /NP >nul
if errorlevel 8 (
    echo [StreamSync] Failed to copy files.
    pause
    exit /b 1
)

echo  Creating Start Menu shortcut...
set "START_MENU_DIR=%APPDATA%\Microsoft\Windows\Start Menu\Programs\%APP_NAME%"
if not exist "%START_MENU_DIR%" mkdir "%START_MENU_DIR%" 2>nul
powershell -NoProfile -Command "$s=(New-Object -ComObject WScript.Shell).CreateShortcut('%START_MENU_DIR%\%APP_NAME%.lnk'); $s.TargetPath='%INSTALL_DIR%\StreamSync.exe'; $s.WorkingDirectory='%INSTALL_DIR%'; $s.Save()" >nul 2>&1

echo.
echo  Done. Launch StreamSync from the Start Menu,
echo  or run: "%INSTALL_DIR%\StreamSync.exe"
echo.
echo  To uninstall, run: install.bat uninstall
echo.
pause
exit /b 0

:uninstall
set "INSTALL_DIR=%ProgramFiles%\%APP_NAME%"
net session >nul 2>&1
if errorlevel 1 set "INSTALL_DIR=%LOCALAPPDATA%\%APP_NAME%"
if not "%~2"=="" set "INSTALL_DIR=%~2"

echo.
echo  Removing %INSTALL_DIR% ...
if exist "%INSTALL_DIR%" rd /S /Q "%INSTALL_DIR%" 2>nul

set "START_MENU_DIR=%APPDATA%\Microsoft\Windows\Start Menu\Programs\%APP_NAME%"
if exist "%START_MENU_DIR%" rd /S /Q "%START_MENU_DIR%" 2>nul

echo  Uninstalled.
echo.
pause
exit /b 0
