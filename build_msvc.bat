@echo off
setlocal
set "ROOT=%~dp0"
set "VSBT=C:\Program Files (x86)\Microsoft Visual Studio\2017\BuildTools"
set "WINSDK=10.0.22621.0"
call "%VSBT%\VC\Auxiliary\Build\vcvars64.bat"
set INCLUDE=%INCLUDE%;C:\Program Files (x86)\Windows Kits\10\Include\%WINSDK%\ucrt;C:\Program Files (x86)\Windows Kits\10\Include\%WINSDK%\shared;C:\Program Files (x86)\Windows Kits\10\Include\%WINSDK%\um;C:\Program Files (x86)\Windows Kits\10\Include\%WINSDK%\winrt;C:\Program Files (x86)\Windows Kits\10\Include\%WINSDK%\cppwinrt
set LIB=%LIB%;C:\Program Files (x86)\Windows Kits\10\Lib\%WINSDK%\ucrt\x64;C:\Program Files (x86)\Windows Kits\10\Lib\%WINSDK%\um\x64
if not exist "%ROOT%build" mkdir "%ROOT%build"
pushd "%ROOT%"
rc.exe /nologo /fo "%ROOT%build\admin_unlocker.res" "%ROOT%admin_unlocker_classic.rc"
if errorlevel 1 (
    popd
    exit /b 1
)
cl.exe @"%ROOT%cl.rsp" "/Fo%ROOT%build\\" "/Fe%ROOT%AdminUnlocker.exe" "%ROOT%build\admin_unlocker.res"
if errorlevel 1 (
    popd
    exit /b 1
)
popd
endlocal

