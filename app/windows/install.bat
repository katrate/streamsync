@echo off
setlocal

:: StreamSync Windows setup
:: Installs the app into a user-chosen folder, creates a Start Menu shortcut,
:: and supports uninstall via "install.bat uninstall".

set "APP_NAME=StreamSync"
set "DEFAULT_PRIVACY=User"

set "SCRIPT_DIR=%~dp0"
set "SRC_DIR="

:: Detect source folder. The archive is expected to contain the runner release
:: folder contents directly next to this script.
for %%F in ("%SCRIPT_DIR%*.exe") do (
    if /i not "%%~xF"=="~install.bat" set "HAS_EXE=1"
)
if not defined HAS_EXE (
    echo [StreamSync] This script expects to be extracted next to the StreamSync app files.
    echo            Please extract the downloaded package first, then run install.bat from that folder.
    pause
    exit /b 1
)

set "ARCHIVE_EXE_DIR="
for %%F in ("%SCRIPT_DIR%*.exe") do (
    if /i "%%~nF"=="StreamSync" set "ARCHIVE_EXE_DIR=%%~dpF"
)
if not defined ARCHIVE_EXE_DIR (
    set "ARCHIVE_EXE_DIR=%SCRIPT_DIR%"
)

set "INSTALL_DIR="
set "START_MENU_DIR="
set "MODE=install"

:: Parse arguments
set "ARG_INDEX=1"
:parse_args
if "%~1"=="" goto :done_parse
if /i "%~1"=="uninstall" set "MODE=uninstall"
if /i "%~1"=="--uninstall" set "MODE=uninstall"
if /i "%~1"=="install" set "MODE=install"
if /i "%~1"=="--install" set "MODE=install"
if /i "%~1"=="--dir" (
    set "INSTALL_DIR=%~2"
    set "HAVE_DIR=1"
)
shift
goto :parse_args
:done_parse

if /i "%MODE%"=="uninstall" goto :do_uninstall

if not defined INSTALL_DIR (
    set "PREFIX=%ProgramFiles%"
    net session >nul 2>&1
    if errorlevel 1 set "PREFIX=%LOCALAPPDATA%"
    set "INSTALL_DIR=%PREFIX%\%APP_NAME%"
)

set "INSTALL_DIR=%INSTALL_DIR:\=\\%"
set "INSTALL_DIR_SHORT=%INSTALL_DIR%"

echo.
echo [StreamSync] Setup
echo.
echo Install folder:
echo   %INSTALL_DIR%
echo.

if not exist "%INSTALL_DIR%" (
    echo Creating install folder...
    mkdir "%INSTALL_DIR%" 2>nul
    if errorlevel 1 (
        echo [StreamSync] Could not create install folder.
        pause
        exit /b 1
    )
)

echo Copying app files...
robocopy "%ARCHIVE_EXE_DIR%" "%INSTALL_DIR%" /E /NFL /NDL /NJH /NJS /NC /NS /NP >nul
if errorlevel 1 (
    echo [StreamSync] Failed to copy app files.
    pause
    exit /b 1
)

echo.
echo Creating Start Menu shortcut...
set "START_MENU_DIR=%APPDATA%\Microsoft\Windows\Start Menu\Programs\%APP_NAME%"
if not exist "%START_MENU_DIR%" mkdir "%START_MENU_DIR%" 2>nul

set "LNK=%START_MENU_DIR%\%APP_NAME%.lnk"
powershell -NoProfile -Command ^
    "$WshShell = New-Object -ComObject WScript.Shell; ^
     $Lnk = $WshShell.CreateShortcut('%LNK%'); ^
     $Lnk.TargetPath = '%INSTALL_DIR%\StreamSync.exe'; ^
     $Lnk.WorkingDirectory = '%INSTALL_DIR%'; ^
     $Lnk.Save()" 2>nul

echo.
echo [StreamSync] Installation complete.
echo.
echo Run StreamSync from:
echo   Start Menu -> %APP_NAME%
echo   or
echo   %INSTALL_DIR%\StreamSync.exe
echo.
echo To uninstall later, run install.bat uninstall from this folder.
echo.

pause
exit /b 0

:do_uninstall
echo.
echo [StreamSync] Uninstall
echo.

if not defined INSTALL_DIR (
    set "INSTALL_DIR=%ProgramFiles%\%APP_NAME%"
    net session >nul 2>&1
    if errorlevel 1 set "INSTALL_DIR=%LOCALAPPDATA%\%APP_NAME%"
)

set "INSTALL_DIR=%INSTALL_DIR:\=\\%"

echo Removing install folder:
echo   %INSTALL_DIR%
if exist "%INSTALL_DIR%" (
    rd /S /Q "%INSTALL_DIR%" 2>nul
)

echo Removing Start Menu shortcut...
set "START_MENU_DIR=%APPDATA%\Microsoft\Windows\Start Menu\Programs\%APP_NAME%"
if exist "%START_MENU_DIR%" (
    rd /S /Q "%START_MENU_DIR%" 2>nul
)

echo.
echo [StreamSync] Uninstall complete.
echo.

pause
exit /b 0
