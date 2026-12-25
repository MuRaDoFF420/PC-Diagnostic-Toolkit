@echo off
chcp 65001 >nul
setlocal EnableExtensions DisableDelayedExpansion

title PC Diagnostic Toolkit - MuRaDoFF_420
color 0F

set "TOOLKIT_DIR=%~dp0"
if "%TOOLKIT_DIR:~-1%"=="\" set "TOOLKIT_DIR=%TOOLKIT_DIR:~0,-1%"
set "PS_SCRIPT=%TOOLKIT_DIR%\Diagnostic.ps1"
set "PS_EXE=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"

if not exist "%PS_SCRIPT%" goto :MissingPs
if not "%~1"=="" goto :CheckArgs
rem The window handles UAC and sensor discovery. No terminal menu on double-click.
start "" "%PS_EXE%" -NoLogo -NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File "%PS_SCRIPT%" -Gui
exit /b %errorlevel%

:CheckArgs
if "%~1"=="" goto :CheckAdmin
if /I "%~1"=="-NoElevate" goto :RunScript
if /I "%~1"=="-CreateShortcut" goto :RunScript
if /I "%~1"=="-Gui" goto :RunScript
shift /1
goto :CheckArgs

:CheckAdmin
rem SHIFT does not change %%*. Checking the token also works with the Server service disabled.
"%PS_EXE%" -NoLogo -NoProfile -Command "if (([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { exit 0 } else { exit 1 }"
if %errorlevel% equ 0 goto :RunScript

echo [*] Administrator icazesi teleb olunur... UAC penceresi acilir.
set "TARGET_CMD=%~f0"
set "TARGET_DIR=%~dp0"
set "TARGET_ARGS=%*"
"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -Command "try { if ([string]::IsNullOrWhiteSpace($env:TARGET_ARGS)) { Start-Process -FilePath $env:TARGET_CMD -WorkingDirectory $env:TARGET_DIR -Verb RunAs -ErrorAction Stop } else { Start-Process -FilePath $env:TARGET_CMD -ArgumentList $env:TARGET_ARGS -WorkingDirectory $env:TARGET_DIR -Verb RunAs -ErrorAction Stop } } catch { exit 1 }"
if %errorlevel% equ 0 exit /b 0

color 0E
echo.
echo [XEBERDARLIQ] Administrator icazesi verilmedi.
echo Bezi sensor, SMART, batareya ve WHEA/BSOD melumatlari mehdud ola biler.
echo.
choice /C DC /N /M "Mehdud rejimde davam etmek ucun [D], cixmaq ucun [C] basin: "
if errorlevel 2 exit /b 1

:RunScript
pushd "%~dp0" >nul 2>&1 || exit /b 1
"%PS_EXE%" -NoLogo -NoProfile -STA -ExecutionPolicy Bypass -File "%PS_SCRIPT%" %*
set "PS_EXIT=%errorlevel%"
popd >nul 2>&1

exit /b %PS_EXIT%

:MissingPs
color 0C
echo [XETA] Diagnostic.ps1 tapilmadi: "%PS_SCRIPT%"
echo Layihe fayllarinin tam oldugundan emin olun.
pause
exit /b 1
