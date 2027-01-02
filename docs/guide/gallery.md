# ZUI 原生组件图库（Component Gallery）使用指南

ZUI 原生组件图库（[`apps/gallery`](../../apps/gallery)）是面向 Windows x64 桌面端的交互式组件演示与验证应用。图库本身就是标准的 ZUI 应用：左侧目录搜索框直接复用可复用组件库 [`packages/zui_components`](../../packages/zui_components) 的 `SearchField`，中间实时舞台直接挂载 `examples_catalog.zil` 中的真实编译示例函数。

---

## 1. 一键构建、运行与实窗冒烟验证（Windows x64）

```powershell
# 1. 编译 Release (O2) 可执行文件 zui_gallery.exe
pwsh -File tools/build_win_gallery.ps1

# 2. 编译并直接启动原生 Windows x64 组件图库窗口
pwsh -File tools/build_win_gallery.ps1 -Run

# 3. 编译并运行实窗 HWND 自动化冒烟测试（导出 PPM 截图并校验全流程）
pwsh -File tools/build_win_gallery.ps1 -Smoke
```

也可直接命令行启动并指定缩放或截图参数：

```powershell
.\zui_gallery.exe --smoke-hwnd --out-ppm gallery_frame.ppm
.\zui_gallery.exe --smoke-hwnd --dpi-test-scale 1.5 --out-ppm gallery_150dpi.ppm
.\zui_gallery.exe --help
```

---

## 2. 界面结构与核心交互流程

1. **顶部栏**：显示应用标题（`ZUI 组件图库 · Gallery`）、浅色/深色主题切换按钮与全局事件遥测（`请求 / 变更 / 拒绝`）。
2. **左侧目录（`zui_components.SearchField` 驱动）**：
   - 输入中英文关键词（如 `"Search"`、`"搜索"`、`"开关"`）实时筛选目录，按 `Esc` 或点击 `×` 恢复全部目录，筛选与清空期间稳定保持当前选中项。
   - 支持鼠标点击或键盘 `↑`/`↓` 切换组件示例；切换时对旧示例调用 `unmount(tree~)` 彻底注销节点与绑定。
3. **中间实时舞台与源码面板**：
   - 托管当前选中组件的实时实例，并展示实时状态（`Search` 的提交值、IME `preedit` 状态、变更/清空计数；`Controlled Switch` 的受控值、策略与接受/拒绝计数；`Button` 的点击计数等）。
   - 展示真实编译期源码定位（`apps/gallery/examples_catalog.zil::mount_example_*`）、对应 ZIL 调用代码、动态/初始属性边界与 Web 对等状态。
4. **右侧属性检查器**：
   - `切换禁用状态` / `切换错误状态`：即时切换当前组件的禁用态与错误态样式。
   - `切换占位文案`：原地动态更新 `Search` 占位文案。
   - `受控策略：允许 / 拒绝`：在 `Controlled Switch` 上演示外部模型接受变更与拒绝回滚（视觉与无障碍语义严格保持已确认值）。
   - `外部直接改值`：调用 `SwitchField.set_external_checked`，演示外部状态更新产生 **0 次**出站切换请求。
   - `恢复默认`：一键重置当前示例的属性与状态。

---

## 3. 代码结构与可复用公开 API

```text
apps/gallery/
  ├── Zil.toml              # 仅依赖 zui_* 核心包 + zui_components + zui_win32_desktop/font（零 inspector/starter 依赖）
  ├── examples_catalog.zil  # 跨平台：Batch-1 目录元数据与真实编译的 mount_example_* 挂载函数
  ├── gallery_page.zil      # 跨平台：完整图库页面、响应式 100%/125%/150% DPI 布局与 Smoke 状态机（0 行 Win32）
  ├── main.zil              # 极薄 Win32 入口：调用 zui_win32_desktop.win32_hwnd_runner 与 zui_win32_font
  └── test_gallery.zil      # 跨平台单元测试（Linux 与 Windows 均可运行）
```

业务应用可直接复用 [`packages/zui_components/lib.zil`](../../packages/zui_components/lib.zil) 提供的公开 API：

- **容器与基础控件**：`mount_row`、`mount_col`、`mount_text`、`mount_button`
- **搜索框**：`SearchConfig`、`SearchField`（`mount`、`handle_text_input`、`handle_ime_preedit`、`handle_ime_commit`、`handle_ime_cancel`、`handle_key_event`、`handle_action`、`clear`、`set_placeholder`、`set_disabled`、`set_error`、`set_size`、`unmount`）
- **开关（受控 / 非受控）**：`SwitchConfig.controlled` / `SwitchConfig.uncontrolled`、`SwitchField`（`mount`、`request_toggle`、`set_external_checked`、`set_error`、`set_size`、`unmount`）

修改 `apps/gallery/examples_catalog.zil` 或 `apps/gallery/gallery_page.zil` 后，即可运行跨平台测试与重编：

```bash
zil lock apps/gallery
zil test apps/gallery --json
```

---

## 4. 能力边界与 Web 对等说明

- **Batch-1 收录范围**：`Search 搜索框`、`Controlled Switch 受控开关`、`Uncontrolled Switch 非受控开关`、`Button 按钮`、`Text & Row/Col 排版`（共 5 项基础与表单组件；其余复杂组件按后续批次持续扩展）。
- **原生渲染与字体**：Windows x64 版本使用原生 `gdi32.dll` 系统字体光栅器（`Segoe UI` / `Microsoft YaHei UI` / `SimSun` / `Consolas`）与软件线性光 2D 光栅化（`StretchDIBits`），零 `dlopen`/`dlsym`/`dlclose`，零第三方 DLL。
- **Web 对等状态**：当前 Gallery 为原生桌面可运行实现；同源 TypeScript / Web 目标复用架构与对等验证见 PR #22 + #23，页面内源码文档栏均已诚实标注当前对等状态。
