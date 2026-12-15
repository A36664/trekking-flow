@echo off
setlocal
set "SDK=%LOCALAPPDATA%\Android\Sdk"
set "ANDROID_HOME=%SDK%"
set "ANDROID_SDK_ROOT=%SDK%"

echo [1/4] Dang mo cua so may ao Android TrekTest34...
start "" "%SDK%\emulator\emulator.exe" -avd TrekTest34

echo [2/4] Dang cho may ao khoi dong...
"%SDK%\platform-tools\adb.exe" start-server >nul
"%SDK%\platform-tools\adb.exe" -e wait-for-device
:waitboot
set "BOOT="
for /f "delims=" %%i in ('"%SDK%\platform-tools\adb.exe" -e shell getprop sys.boot_completed 2^>nul') do set "BOOT=%%i"
if not "%BOOT%"=="1" (
  timeout /t 2 /nobreak >nul
  goto waitboot
)

echo [3/4] Dang kiem tra / cai dat Trekking Flow APK va GPS Ta Nang...
"%SDK%\platform-tools\adb.exe" -e install -r "%~dp0app\build\app\outputs\flutter-apk\app-x86_64-release.apk"
"%SDK%\platform-tools\adb.exe" -e emu geo fix 108.5142 11.6134 1120 >nul

echo [4/4] Dang mo ung dung Trekking Flow tren may ao...
"%SDK%\platform-tools\adb.exe" -e shell am start -n "vn.trekkingflow.trekking_flow/.MainActivity"
echo Xong! Hay thao tac truc tiep tren cua so may ao Android.
pause
