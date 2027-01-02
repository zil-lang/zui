# Windows x64 2D 桌面应用快速上手指南

本指南面向希望在 **Windows x64** 上直接体验或二次开发 ZUI 2D 桌面应用的开发者：无需了解 Win32 `WndProc` / `WNDCLASSEXW` / 消息循环细节，业务代码完全与平台解耦。

---

## 1. 零开发环境直接体验（下载预编译 `.zip`）

每次 GitHub Actions `Windows x64` 工作流运行后都会自动产出离线包 **`zui-windows-x64-desktop-kit`**（`.zip`），可在任意干净的 Windows 10/11 x64 机器上直接运行，**无需安装 Visual Studio、LLVM 或 ZIL**：

1. 在仓库 Actions 页面打开最新一次 `ZUI Cross-Platform CI` 运行，下载 Artifact **`zui-windows-x64-desktop-kit`**。
2. 解压 `zui-windows-x64-desktop-kit.zip`（支持含空格和中文字符的目录路径），内含：
   - `01-Start-Disk.cmd` — **推荐入口**：以原子磁盘持久化模式启动（`--data-file "%~dp0data\tasks.zdata"`，自动创建 `data\` 目录，关闭重启后完整恢复）。
   - `02-Start-Memory-Demo.cmd` — 显式内存演示模式启动（仅内存事务保存，不写磁盘）。
   - `03-Build-Run.cmd` — 源码构建并运行入口（检查 `zil.exe` / `clang` / MSVC Build Tools 缺失依赖，构建后以隔离的 `data\dev-tasks.zdata` 启动）。
   - `win_starter_app.exe` — 独立 2D 任务工作台 Starter 应用（工具栏 + 实时筛选列表 + 详情表单 + 复核确认弹层 + 未保存更改关闭保护弹层）。
   - `inspector_win32_live.exe` — ZUI 回放对比检查器桌面版。
   - `samples/` — 真实 `.zrec` 回放示例数据。
   - `README-WINDOWS.txt` — 离线运行说明与当前能力边界。
   - `MANIFEST.json` — Git SHA、ZIL 编译器提交号、文件大小与 SHA-256 校验值。
3. **直接双击 `01-Start-Disk.cmd`**（磁盘持久化）或 **`02-Start-Memory-Demo.cmd`**（内存演示）即可启动 `1024x680` HiDPI 桌面窗口；也可在终端运行自动化实窗验证并导出截图：

```powershell
.\win_starter_app.exe --data-file .\data\tasks.zdata
.\win_starter_app.exe --smoke-hwnd --out-ppm starter_frame.ppm
.\win_starter_app.exe --smoke-hwnd --dpi-test-scale 1.5 --out-ppm starter_150dpi.ppm
```

---

## 2. 架构分层：业务代码 0 行 Win32

ZUI 将 Win32 窗口宿主封装为可复用库 [`packages/zui_win32_desktop`](../../packages/zui_win32_desktop)，让业务应用彻底告别复制粘贴 Win32 样板代码：

```text
packages/zui_win32_desktop/
  ├── lib.zil                # 跨平台共享层（Linux/Windows 均可单测，0 个 Win32 extern）：
  │                          #   DesktopWindowConfig / DesktopInputEvent (含 ImePreedit/ImeCommit/ImeCancel)
  │                          #   BGRA32 top-down DIB 打包、DPI 坐标换算、UTF-16 解码与光标映射、Smoke 脚本驱动
  ├── win32_hwnd_runner.zil  # Win32 HWND 宿主（RegisterClassExW / CreateWindowExW / WndProc /
  │                          #   WM_DPICHANGED SetWindowPos / 同步 WM_IME_COMPOSITION + CFS_POINT 动态 imm32 /
  │                          #   StretchDIBits / GetDpiForWindow / WaitMessage）
  └── test_win32_desktop.zil # 跨平台单测

apps/win_starter_app/
  ├── app_page.zil           # 业务开发者唯一需要修改的 UI 与状态文件（0 行 Win32 / 0 行 WndProc！）
  ├── main.zil               # 极薄入口：解析 CLI 参数（含 --data-file）并调用 zui_win32_desktop.win32_hwnd_runner
  └── test_starter_app.zil   # 跨平台业务单测（在 Linux 与 Windows 上均可运行）
```

> **依赖纯净度**：`apps/win_starter_app` 与 `packages/zui_win32_desktop` **不依赖** `zui_inspector_core`，**不使用**任何 `dlopen`/`dlsym`/`dlclose`，无需额外链接 `imm32.lib`（运行时通过 `LoadLibraryA("imm32.dll")` + `GetProcAddress` 动态解析），仅链接标准 Windows 系统库 `user32.lib`、`gdi32.lib`、`kernel32.lib`。

---

## 3. 单命令从源码构建（PowerShell）

### 前置依赖

- Windows 10/11 x64
- 已编译好的 `zil.exe`（位于 `PATH`、`..\zil\target\release\zil.exe` 或通过 `-ZilPath` 指定）
- Visual Studio C++ Build Tools（MSVC SDK）+ Clang / `lld-link`

### 一键构建与运行

```powershell
# 1. 一键编译 Release (O2) 可执行文件（打印首次编译耗时与 SHA-256）
pwsh -File tools/build_win_starter.ps1

# 2. 编译并立即启动桌面窗口
pwsh -File tools/build_win_starter.ps1 -Run

# 3. 编译并运行实窗 HWND 自动化冒烟测试（含 PPM 帧导出校验）
pwsh -File tools/build_win_starter.ps1 -Smoke

# 4. 测量首次编译 vs 单行 UI 标题修改后的增量重编耗时，并实跑新产物断言新标题生效（支持非 git 源码压缩包，SHA-256 精确恢复源码）
pwsh -File tools/build_win_starter.ps1 -MeasureIncremental
```

---

## 4. 如何基于 Starter 开发自己的界面

只需编辑 [`apps/win_starter_app/app_page.zil`](../../apps/win_starter_app/app_page.zil)：

- **工具栏（100% / 125% / 150% DPI 自适应零裁切）**：应用标题（`app_title_text()` 单行常量）、中英文实时搜索框、深色/浅色 OKLCH 主题切换、`+ 新建任务`、`打开确认弹层`。
- **可筛选 / 可选列表（150% DPI 智能省略号截断）**：支持点击选中、`↑`/`↓` 方向键导航与列表区域内鼠标滚轮切换；100%/125% DPI 完整展示标题，150% 窄列宽下按 UTF-8 字符边界干净截断为 `...`（右侧详情面板始终展示完整标题）；重复点击当前已选中项严格不丢草稿。
- **详情表单（按 `(task_id, field)` 隔离撤销 + 可选原子落盘）**：
  - 支持真实光标、Backspace、同步 Win32 中文 IME 有序 FIFO 队列（动态缓冲、无 1024B 截断、切焦点自动取消未提交 preedit、候选窗 `CFS_POINT` 跟随）与本地 `Ctrl+Z` 编辑撤销（严格隔离在当前任务当前输入框内，绝不串行或误删其他任务草稿）。
  - 显式点击「撤销」按钮（或在非输入焦点下按 `Ctrl+Z`）回退业务保存快照，若目标任务存在更新的未保存草稿则主动保护草稿不覆盖。
  - 默认不写磁盘（明确提示「当前为内存事务保存，未写磁盘」）；传入 `--data-file <path>` 后自动启用 `ZUI_STARTER_DATA_V1` 独占临时文件 + 原子替换落盘与重启恢复（单文件上限 4096 条任务；原文件损坏或读取失败时严格拒绝覆盖原件，保护用户数据零破坏）。
- **复核确认弹层 & 未保存更改关闭保护**：
  - 点击「打开确认弹层」打开复核弹层，明确说明确认后**仅更新当前任务的「已复核」标记，不会自动保存未提交的编辑草稿**；按 `Esc` 或点击取消关闭弹层并将焦点归还触发按钮。
  - 当存在当前行未保存草稿、活动中文 IME 预编辑、其他行挂起草稿或未保存的新建任务时，点击窗口关闭按钮（`WM_CLOSE`）将弹出**「未保存更改提醒」**弹层：可选择**「保存并关闭」**（原子落盘失败或损坏文件受保护时自动回滚并阻止关闭）、**「放弃并关闭」**或**「取消（返回编辑）」**（按 `Esc` 同样取消，精确恢复原输入框焦点、光标/选区与全部未保存草稿）。

修改后即可直接运行跨平台单元测试（Linux / Windows 均支持）：

```bash
zil lock apps/win_starter_app
zil test apps/win_starter_app --json
```

---

## 5. 当前能力边界说明（诚实基线）

- **字体光栅化**：`win_starter_app.exe` 已直接接入原生 Windows `gdi32.dll` 系统字体光栅器（`zui_win32_font`：`Segoe UI` / `Microsoft YaHei UI` / `Microsoft YaHei` / `SimSun` / `Consolas`，零第三方 DLL、零 `dlopen`），内存模式与 `--data-file` 磁盘模式统一启用清晰抗锯齿中英文字形。（`inspector_win32_live.exe` 字体升级在后续集成 PR 中统一推进。）
- **持久化方式**：不传 `--data-file` 时保持内存事务保存（不写磁盘）；传入 `--data-file <path>` 时采用独占临时文件 + 原子重命名落盘并附带 64-bit 校验和，支持重开后完整恢复中文标题/备注/完成态/优先级（最多 4096 条任务，损坏文件加载失败后严格拒绝覆写原件）。
- **渲染路径**：软件线性光 2D 光栅化 + Top-Down 32-bit BGRA `StretchDIBits`，兼容所有 Windows x64 显卡、虚拟机与远程桌面环境，空闲时通过 `WaitMessage()` 保持 0% CPU 占用。

