@echo off
setlocal EnableExtensions
chcp 65001 >nul
set "KIT_DIR=%~dp0"
set "DATA_DIR=%KIT_DIR%data"
set "DEV_DATA_FILE=%DATA_DIR%\dev-tasks.zdata"
set "DEV_EXE=%DATA_DIR%\win_starter_app_dev.exe"

set "BUILD_SCRIPT="
if exist "%KIT_DIR%tools\build_win_starter.ps1" set "BUILD_SCRIPT=%KIT_DIR%tools\build_win_starter.ps1"
if not defined BUILD_SCRIPT if exist "%KIT_DIR%source\tools\build_win_starter.ps1" set "BUILD_SCRIPT=%KIT_DIR%source\tools\build_win_starter.ps1"
if not defined BUILD_SCRIPT if exist "%KIT_DIR%..\..\tools\build_win_starter.ps1" set "BUILD_SCRIPT=%KIT_DIR%..\..\tools\build_win_starter.ps1"

if not defined BUILD_SCRIPT (
  echo [ZUI] 未找到源码构建脚本 ^(tools\build_win_starter.ps1 或 source\tools\build_win_starter.ps1^)。
  echo [ZUI] 当前离线包仅含预编译可执行文件：
  echo [ZUI]   - 双击 01-Start-Disk.cmd        直接体验磁盘持久化模式
  echo [ZUI]   - 双击 02-Start-Memory-Demo.cmd 直接体验显式内存演示模式
  echo [ZUI] 如需从源码二次开发与构建，请克隆 ZUI 仓库后在仓库目录运行：
  echo [ZUI]   pwsh -File tools\build_win_starter.ps1 -Run
  pause
  exit /b 1
)

for %%I in ("%BUILD_SCRIPT%\..\..") do set "REPO_ROOT=%%~fI"
for %%I in ("%REPO_ROOT%\..") do set "PARENT_ROOT=%%~fI"

set "PS_BIN="
where pwsh >nul 2>nul && set "PS_BIN=pwsh"
if not defined PS_BIN where powershell >nul 2>nul && set "PS_BIN=powershell"
if not defined PS_BIN (
  echo [ZUI] 缺少依赖: 未找到 PowerShell ^(pwsh / powershell^)。
  echo [ZUI] 请安装 PowerShell 7 ^(winget install Microsoft.PowerShell^) 后重试。
  pause
  exit /b 1
)

set "ZIL_BIN="
if defined ZIL if exist "%ZIL%" set "ZIL_BIN=%ZIL%"
if not defined ZIL_BIN (
  for /f "delims=" %%P in ('where zil 2^>nul') do if not defined ZIL_BIN set "ZIL_BIN=%%P"
)
if not defined ZIL_BIN if exist "%PARENT_ROOT%\zil\target\release\zil.exe" set "ZIL_BIN=%PARENT_ROOT%\zil\target\release\zil.exe"

set "VS_PATH="
set "VSWHERE=%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe"
if exist "%VSWHERE%" (
  for /f "usebackq delims=" %%V in (`"%VSWHERE%" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath 2^>nul`) do (
    if not defined VS_PATH set "VS_PATH=%%V"
  )
)

set "CLANG_BIN="
for /f "delims=" %%C in ('where clang 2^>nul') do if not defined CLANG_BIN set "CLANG_BIN=%%C"
if not defined CLANG_BIN if exist "C:\Program Files\LLVM\bin\clang.exe" (
  set "CLANG_BIN=C:\Program Files\LLVM\bin\clang.exe"
  set "PATH=C:\Program Files\LLVM\bin;%PATH%"
)
if not defined CLANG_BIN if defined VS_PATH if exist "%VS_PATH%\VC\Tools\Llvm\x64\bin\clang.exe" (
  set "CLANG_BIN=%VS_PATH%\VC\Tools\Llvm\x64\bin\clang.exe"
  set "PATH=%VS_PATH%\VC\Tools\Llvm\x64\bin;%PATH%"
)

set "MISSING_DEP=0"
if not defined ZIL_BIN (
  echo [ZUI] 缺少依赖: 未找到 ZIL 编译器 ^(zil.exe^)。
  echo [ZUI] 请将 zil.exe 加入 PATH、设置环境变量 ZIL、或将 zil 仓库编译到 "%PARENT_ROOT%\zil\target\release\zil.exe"。
  set "MISSING_DEP=1"
)
if not defined CLANG_BIN (
  echo [ZUI] 缺少依赖: 未找到 Clang / LLVM ^(clang.exe^)。
  echo [ZUI] 请安装 LLVM ^(winget install LLVM.LLVM^) 或勾选 Visual Studio 的 C++ Clang 工具组件。
  set "MISSING_DEP=1"
)
if not defined LIB if not defined VCToolsInstallDir if not defined VS_PATH (
  echo [ZUI] 缺少依赖: 未检测到 Visual Studio C++ Build Tools ^(MSVC SDK^)。
  echo [ZUI] 请安装 Visual Studio Build Tools 并勾选「使用 C++ 的桌面开发」^(MSVC v143 + Windows 10/11 SDK^)。
  set "MISSING_DEP=1"
)

if "%MISSING_DEP%"=="1" (
  echo [ZUI] 请先安装上述缺失依赖后再重新运行 03-Build-Run.cmd。
  pause
  exit /b 1
)

if not defined LIB if defined VS_PATH if exist "%VS_PATH%\VC\Auxiliary\Build\vcvars64.bat" (
  echo [ZUI] 正在初始化 MSVC x64 编译环境...
  call "%VS_PATH%\VC\Auxiliary\Build\vcvars64.bat" >nul
)

if not exist "%DATA_DIR%" mkdir "%DATA_DIR%"

echo [ZUI] 正在从源码构建 win_starter_app ^(Release O2^)...
"%PS_BIN%" -NoProfile -ExecutionPolicy Bypass -File "%BUILD_SCRIPT%" -ZilPath "%ZIL_BIN%" -OutExe "%DEV_EXE%"
set "BUILD_RC=%ERRORLEVEL%"
if not "%BUILD_RC%"=="0" (
  echo [ZUI] 构建失败，退出码=%BUILD_RC%
  pause
  exit /b %BUILD_RC%
)

echo [ZUI] 构建成功，正在以隔离开发数据启动...
echo [ZUI] 开发数据文件: "%DEV_DATA_FILE%"
"%DEV_EXE%" --data-file "%DEV_DATA_FILE%" %*
set "RUN_RC=%ERRORLEVEL%"
if not "%RUN_RC%"=="0" (
  echo [ZUI] 应用非正常退出，退出码=%RUN_RC%
  pause
)
exit /b %RUN_RC%
