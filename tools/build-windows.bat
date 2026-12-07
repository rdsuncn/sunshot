@echo off
REM ===========================================================================
REM Sunshot - portable Windows release build.
REM
REM Uses the Flutter tool for pub get + assemble, then drives CMake/Ninja
REM directly with an explicit MSVC environment. This avoids Flutter 3.29's
REM Visual Studio auto-detection picking the wrong generator on machines that
REM have several VS versions installed (e.g. VS2026 alongside VS2019/2022).
REM
REM Usage:
REM   set FLUTTER_ROOT=D:\path\to\flutter
REM   tools\build-windows.bat
REM
REM Output: build\windows\manual\runner\sunshot.exe  (+ DLLs and data\)
REM ===========================================================================
setlocal EnableExtensions EnableDelayedExpansion

pushd "%~dp0.."
set "ROOT=%CD%"
popd

if not defined FLUTTER_ROOT goto :no_flutter_root
set "DART=%FLUTTER_ROOT%\bin\cache\dart-sdk\bin\dart.exe"
set "TOOLS=%FLUTTER_ROOT%\bin\cache\flutter_tools.snapshot"
set "FLUTTER_ALREADY_LOCKED=true"
set "FLUTTER_SUPPRESS_ANALYTICS=true"

REM Puro-managed SDKs expose dart.exe but keep flutter_tools.snapshot outside
REM bin\cache. Fall back to `puro flutter` when the plain snapshot is absent.
set "USE_PURO="
if exist "%TOOLS%" goto :flutter_ready
set "PURO=%USERPROFILE%\.puro\bin\puro.exe"
if not exist "%PURO%" goto :no_flutter_tools
set "USE_PURO=1"

:flutter_ready

REM ---- locate a Visual Studio instance that really has the C++ toolset ----
set "PF86=%ProgramFiles(x86)%"
set "VSWHERE=%PF86%\Microsoft Visual Studio\Installer\vswhere.exe"
if not exist "%VSWHERE%" goto :no_vswhere

REM A path containing "(x86)" inside FOR /F backquotes breaks cmd parsing,
REM so write the result to a temp file first.
"%VSWHERE%" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath > "%TEMP%\sunshot_vs_path.txt"
set "VSROOT="
for /f "usebackq delims=" %%i in ("%TEMP%\sunshot_vs_path.txt") do set "VSROOT=%%i"
if not defined VSROOT goto :no_vs

set "VCTOOLS="
for /d %%d in ("%VSROOT%\VC\Tools\MSVC\*") do set "VCTOOLS=%%~fd"
if not defined VCTOOLS goto :no_msvc

set "SDK=%PF86%\Windows Kits\10"
set "SDKVER="
for /d %%d in ("%SDK%\Include\*") do set "SDKVER=%%~nxd"
if not defined SDKVER goto :no_sdk

set "CMAKE_EXE=%VSROOT%\Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe"
set "NINJA_EXE=%VSROOT%\Common7\IDE\CommonExtensions\Microsoft\CMake\Ninja\ninja.exe"
if not exist "%CMAKE_EXE%" goto :no_cmake

REM ---- explicit MSVC environment (no vcvars / registry dependency) ----
set "PATH=%VCTOOLS%\bin\Hostx64\x64;%SDK%\bin\%SDKVER%\x64;%VSROOT%\Common7\IDE;%PATH%"
set "INCLUDE=%VCTOOLS%\include;%SDK%\Include\%SDKVER%\ucrt;%SDK%\Include\%SDKVER%\shared;%SDK%\Include\%SDKVER%\um;%SDK%\Include\%SDKVER%\winrt"
set "LIB=%VCTOOLS%\lib\x64;%SDK%\Lib\%SDKVER%\ucrt\x64;%SDK%\Lib\%SDKVER%\um\x64"
set "LIBPATH=%VCTOOLS%\lib\x64;%SDK%\Lib\%SDKVER%\um\x64"

set "BUILD=%ROOT%\build\windows\manual"
pushd "%ROOT%"

echo [1/6] Resolving Dart dependencies...
if defined USE_PURO (
  "%PURO%" --no-update-check --dir "%ROOT%" flutter pub get
) else (
  "%DART%" "%TOOLS%" --no-version-check --suppress-analytics pub get
)
if errorlevel 1 goto :failed

echo [2/6] Assembling Flutter AOT bundle and engine artifacts...
REM Puro's Flutter 3.29 cache cannot tree-shake icons reliably; keep all icons
REM there. Plain SDKs still use the smaller tree-shaken bundle.
if defined USE_PURO (
  "%PURO%" --no-update-check --dir "%ROOT%" flutter assemble --output=build -dTargetPlatform=windows-x64 -dTrackWidgetCreation=true -dBuildMode=release "-dTargetFile=lib/main.dart" "-dTreeShakeIcons=false" "-dDartObfuscation=false" release_bundle_windows-x64_assets
) else (
  "%DART%" "%TOOLS%" --no-version-check --suppress-analytics assemble --output=build -dTargetPlatform=windows-x64 -dTrackWidgetCreation=true -dBuildMode=release "-dTargetFile=lib/main.dart" "-dTreeShakeIcons=true" "-dDartObfuscation=false" release_bundle_windows-x64_assets
)
if errorlevel 1 goto :failed

echo [3/6] Configuring CMake (Ninja)...
if exist "%BUILD%\CMakeCache.txt" del /q "%BUILD%\CMakeCache.txt"
if exist "%BUILD%\CMakeFiles" rmdir /s /q "%BUILD%\CMakeFiles"
"%CMAKE_EXE%" -S windows -B "%BUILD%" -G Ninja -DCMAKE_BUILD_TYPE=Release -DFLUTTER_TARGET_PLATFORM=windows-x64 -DCMAKE_MAKE_PROGRAM="%NINJA_EXE%" -DCMAKE_C_COMPILER=cl -DCMAKE_CXX_COMPILER=cl
if errorlevel 1 goto :failed

echo [4/6] Compiling C++ runner + Rust backend...
"%CMAKE_EXE%" --build "%BUILD%"
if errorlevel 1 goto :failed

echo [5/6] Installing the Flutter AOT bundle next to the exe...
REM flutter_assemble writes build\windows\app.so, but the Ninja "install"
REM target can be skipped when only Dart sources changed, leaving a stale
REM data\app.so in the delivery folder (the exe silently runs old code).
REM An explicit install is idempotent and guarantees the shipped AOT matches
REM the sources.
"%CMAKE_EXE%" --install "%BUILD%" --config Release
if errorlevel 1 goto :failed

echo [6/6] Done.
echo        %BUILD%\runner\sunshot.exe
popd
endlocal
exit /b 0

:no_flutter_root
echo [ERROR] FLUTTER_ROOT is not set. Example: set FLUTTER_ROOT=D:\flutter
exit /b 1
:no_dart
echo [ERROR] Dart SDK not found under FLUTTER_ROOT.
exit /b 1
:no_flutter_tools
echo [ERROR] flutter_tools.snapshot not found and Puro CLI is unavailable.
exit /b 1
:no_vswhere
echo [ERROR] vswhere.exe not found. Install Visual Studio with "Desktop development with C++".
exit /b 1
:no_vs
echo [ERROR] No Visual Studio with the VC++ toolset was found.
exit /b 1
:no_msvc
echo [ERROR] MSVC tools not found under the selected Visual Studio.
exit /b 1
:no_sdk
echo [ERROR] Windows 10 SDK headers were not found.
exit /b 1
:no_cmake
echo [ERROR] cmake.exe not found in the selected Visual Studio.
exit /b 1
:failed
echo [FAILED] Build aborted.
popd
endlocal
exit /b 1
