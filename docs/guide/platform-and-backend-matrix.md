# 平台后端能力矩阵、验证状态与稳定边界（v0.6.2）

本文汇总当前仓库（`main@cffa1a4`，共 12 个已落地包、101 项原生单测通过）的跨端能力、真实验证状态、同源 TS 支持清单及 `v0.6.2` 稳定边界声明。所有条目严格区分**已在本机实测验证**、**跨平台协议层验证（待目标真机补测）**与**规划/前置条件**，不做虚假承诺。

---

## 1. 宿主与图形后端能力矩阵

| 目标平台 / 场景 | 对应包 | 图形与呈现路径 | 浮层模式（GM #1） | 剪贴板 / 文件（GM #2） | 文字 / IME / 无障碍 | 当前真实验证状态 |
|---|---|---|---|---|---|---|
| **Linux Headless（无窗软件）** | `zui_host` + `zui_2d` + `zui_text` | `SoftwareSurface` 线性光光栅（sRGB 188、BGRA8/PPM） | `InSurfaceOverlay` | `AsyncServiceHub` 异步凭据 | `UnicodeProvider` + 真实 `libfreetype.so.6` & `libharfbuzz.so.0` 中文整形光栅；`TextSession` + `SemanticsTree` | **已实测通过**（Linux x86_64 真机：`zui_host` 5/5、`zui_2d` 9/9、`zui_text` 11/11，真实系统 CJK 字体实测） |
| **Linux Wayland + Vulkan** | `zui_platform_linux` | `WlShmPresenter`（ARGB8888 软件缓冲）+ `VulkanBackend`（`RenderPlan` 映射 `VkAttachmentDescription`、处理 `VK_ERROR_DEVICE_LOST` / `OUT_OF_DATE_KHR`） | `HostPositionedSubsurface`（`xdg_positioner` 降级） | `WaylandClipboardBridge`（`wl_data_offer` 异步管道，禁同步阻塞读） | `WaylandTextInputBridge`（`zwp_text_input_v3` 中文组字）+ `AtSpiBridge`（AT-SPI 角色/动作路径）+ `wp-fractional-scale-v1`（1/120 精度） | **动态探测与协议已实测**（Linux x86_64 实测 `dlopen` 加载 `libwayland-client.so.0` 与 `libvulkan.so.1`，实测 `vkEnumerateInstanceVersion` 1.3.275，8/8 PASS；**无窗容器内未运行实时 Wayland 合成器会话**，实时窗口显示待桌面 Wayland 会话验证） |
| **Windows Win32 + D3D12** | `zui_platform_win32`（严格隔离叶子包） | `present_software_to_dib`（DIB 软呈现）+ `D3D12Backend`（独立窗口 / 借入通道 `BorrowedPass` / `PrepassAllowed` / `FullFrameGraph`） | `HostPositionedSubsurface`（`resolve_win32_popup` 相对父客户区） | `AsyncServiceHub` 异步回执 | `TsfTextStoreAdapter`（UTF-16 偏移 + `TS_E_NOLOCK`/`TS_E_NOLAYOUT`/`TS_S_ASYNC`）+ `UiaBridge`（UIA ControlType 映射）+ `Win32Dpi`（125%/150%） | **协议层已验证，待 Windows 真机复测**（Linux 上 4/4 协议与边界单测通过；删除 `zui_platform_win32` 不影响其他包构建；真实 Win32 窗口、微软拼音 TSF、UIA 读屏与 D3D12 驱动提交需在 Windows x64 宿主完成） |
| **独立二维时间轴 & 3D/引擎 HUD** | `zui_timeline` | 仅依赖 `zui_2d` 绘制时间轴（`TimelineView.record_draw_list`）；3D HUD 走 `PassAuthority.BorrowedPass`（强制 `Load` 保留 3D 场景，`verify_borrowed_hud_preserves_scene`） | `InSurfaceOverlay` | 无宿主剪贴板依赖 | 按需语义摘要 `TimelineSemanticSummary`；双时钟（`EngineClocks`）+ 合并状态队列（`CoalescingStateQueue`）+ 有序事件队列（`OrderedEventQueue`）+ 世界面板射线拾取（`hit_test_world_panel`） | **已实测通过**（6/6 PASS，涵盖缩放/拾取/键盘导航、BorrowedPass 不清屏校验、世界终端命中与双相机独立投影） |
| **同源 TS 桌面桥** | `zui_ts_bridge` | 经 `zui_style` 编译 ZSS 并同步 `zui_host.SemanticsTree`（纯 ZIL 侧协议核，可选外挂 QuickJS-NG 适配包） | 沿用宿主能力 | `Adapted`（异步票据） | `ExpanderFilter`（`aria-expanded`/`hidden` 同步）、`ControlledSearchInput`（`TextSession` + `edit_seq` 防覆盖）、`PortableSplitter`（按下参考系） | **已实测通过**（7/7 PASS；纯 ZIL 原生二进制零 JS 依赖） |
| **Web / Wasm32（规划与前置）** | 独立演进路径（`zui_gfx` 已含 `TargetBackend.WebGpu` 校验） | `RenderPlan` 与 WGSL 反射元数据共享；浏览器 DOM 仍走原 TS+ZIT+ZSS | `InSurfaceOverlay` | 浏览器手势栈内异步 API | 浏览器 DOM 排版/输入法/无障碍 | **未交付独立包**；受限于 ZIL `wasm32-unknown-unknown` 持续状态、宿主导入与批量输出能力成熟度，当前仅在 `zui_gfx` 保持合法 WebGPU 子集与通道语义对齐 |
| **Apple（macOS / iOS / Metal）** | 独立演进路径（`zui_gfx` 已含 `TargetBackend.Metal` 校验） | `RenderPlan` 通道显式区分 `Load`/`Clear`/`DiscardPrevious` 与 `Store`/`Discard`/`Resolve`，适配移动端分块架构 | macOS `HostPositionedSubsurface`（AppKit）；iOS `InSurfaceOverlay` | 异步剪贴板/文件回执 | 共享 `zui_text` 段落布局 + 平台 IME/NSAccessibility 适配 | **尚未实现平台适配包**；待 macOS/ARM64 工具链与 Apple 宿主真机环境就绪后按同一 `zui_host`/`zui_gfx` 契约接入 |
| **Android（Vulkan / Surface）** | 独立演进路径（`zui_abi` 已验证 2.625x 分数缩放与单次键盘遮挡） | Vulkan 分块渲染（`DiscardPrevious`/`Discard` 降低带宽） | `InSurfaceOverlay` | 异步剪贴板/文件回执 | `LayoutEnv` 停靠/浮动键盘单次扣减 + `zui_host.TextSession`（UTF-16 单元转换） | **尚未实现平台适配包**；共享契约（GM #1/#2/#3/#4、五重生命周期、进程被杀持久化恢复边界）已就绪 |

---

## 2. 同源 ZIT+ZSS TS 桌面支持清单（`zui_ts_bridge` §6.4）

`zui_ts_bridge.portable_support_audit_table()` 与 `lookup_prop_schema()`、`tag_support_level()` 显式公布三档支持级别，绝不对未支持的同步 DOM 几何 API 静默返回旧尺寸：

| 级别 | 含义 | 已声明覆盖项（与源码严格一致） |
|---|---|---|
| **`AsIs`（原样支持）** | 同一 TS 业务源文件零平台分支直接运行 | 标签：`Div`、`Span`、`Button`、`Input`、`Section`；属性：`ClassZss`（1）、`TextContent`（2）、`Disabled`（3）、`Hidden`（4）、`AriaExpanded`（5）、`AriaLabel`（6）、`Value`（7）、`Placeholder`（8）、`ReadOnly`（9）、`TabIndex`（16）；能力：`expander:aria-expanded+hidden`、`input:controlled-edit-seq`、`zss:portable-subset` |
| **`Adapted`（显式改造）** | 桌面采用明确跨端契约替代浏览器专有行为 | 标签：`Splitter`、`Canvas2D`；属性：`SplitRatio`（10）、`SplitMinFirst`（11）、`SplitMaxFirst`（12）、`SplitMinSecond`（13）、`SplitAxisVertical`（14）、`EditSeqAck`（15）；能力：`geom:lastPublishedRect`（附带 `published_rev` 与 `env_rev`）、`splitter:pointer-down-frame`（按下锁定容器/变换参考系，视口 `env_rev` 变更时显式取消或重映射）、`clipboard:async-ticket` |
| **`UnsupportedWebOnly`（仅 Web / 显式拒绝）** | 原子批次 Phase-1 校验阶段直接拒绝并报告精确 `CallSiteDiag { file_id, line, col, reason, prop_code }`，完整保留旧根与旧处理器 | 标签：`WebOnlyIframe`、`WebOnlySvgForeignObject`、`WebOnlyCustomDom`；属性：`DomInnerHtml`（900）、`DomStyleInlineRaw`（901）、`DomGetBoundingClientRectSync`（902）；能力：`dom:sync-forced-layout`（回调中改样式后同步查布局）、`dom:getBoundingClientRect-sync`、`dom:innerHTML`、`css:arbitrary-descendant` |

---

## 3. 图形通道权限与借用规则（`zui_gfx` §6.1）

| `PassAuthority` 级别 | 典型宿主 | 允许的通道操作 | 不可违反约束 |
|---|---|---|---|
| `BorrowedPass` | 3D 引擎同设备 HUD 叠画 | 仅在宿主已开启的渲染通道内录制 UI 批次 | 附件读取必须为 `AttachmentLoadOp.Load`（禁止 `Clear` 或 `DiscardPrevious` 抹掉 3D 场景），禁止通道外新建纹理或独立提交队列 |
| `PrepassAllowed` | 引擎世界终端 / 离屏合成 | 可在主通道前执行受控图集上传与离屏预通道 | 受限于宿主声明的附件格式与资源租期（`ResourceLease`） |
| `FullFrameGraph` | 独立桌面窗口 / 无窗测试 | 完整多通道帧图编排、交换链获取与呈现 | `device_lost` 时失效设备侧租期并保留 CPU 布局/源数据以便重建恢复 |

---

## 4. 版本与稳定边界声明（v0.6.2 最终边界）

### 当前可以依赖的稳定语义
1. **作者表达含义与状态归属**：`zui_core` 单根单写者、事务 `tx`/`batch` 与命令撤销、确定性先撤权后回收。
2. **样式意图与优先级语义**：`zui_style` 局部 `tone` 意图优先、`dis:` 保护普通动态覆写、`clear` 重求值、`p-16` 随 `root_font_px` 缩放。
3. **排版、坐标与四项跨平台守则**：共享 `ParagraphLayout`、GM #1 父相对 `PopupAnchor`（零全局屏幕坐标）、GM #2 手势票据异步服务（禁同步阻塞读剪贴板）、GM #3 可插拔 `UnicodeProvider`、GM #4 分数 DPI 父级累积物理边对齐。
4. **五重独立生命周期与宿主权限**：`RootId` / `HostViewId` / `SurfaceId` / `DeviceId` / `SessionId` 非回绕 `u64` 代际隔离，表面解绑不丢根与已提交编辑；`PassAuthority` 与通道读写语义显式声明。

### 暂不冻结的内部实现细节（允许后续按实测调优替换）
- 内部槽位宽度与紧凑布局（`SlotStore` 内部表结构、缓存表布局）。
- 缓存容量与淘汰阈值（ZSS 解析缓存默认 `256`、字形图集 LRU 阈值、预取预算）。
- 第三方本地库版本与动态链接加载顺序（FreeType / HarfBuzz / Vulkan Loader / 可选 ICU4X）。
- 内部线程数、工作调度器粒度、着色器中间源语言或长期跨语言 C ABI。
