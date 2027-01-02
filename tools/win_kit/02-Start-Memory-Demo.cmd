@echo off
setlocal
chcp 65001 >nul
set "KIT_DIR=%~dp0"
set "APP_EXE=%KIT_DIR%win_starter_app.exe"

if not exist "%APP_EXE%" (
  echo [ZUI] ERROR: 未找到 "%APP_EXE%"。
  echo [ZUI] 请确认已完整解压 zui-windows-x64-desktop-kit.zip，或先运行 03-Build-Run.cmd 从源码构建。
  pause
  exit /b 1
)

echo [ZUI] 正在以显式内存演示模式启动 ZUI 任务工作台（内存事务保存，不写磁盘）...
"%APP_EXE%" %*
set "EXIT_CODE=%ERRORLEVEL%"
if not "%EXIT_CODE%"=="0" (
  echo [ZUI] 应用非正常退出，退出码=%EXIT_CODE%
  pause
)
exit /b %EXIT_CODE%
