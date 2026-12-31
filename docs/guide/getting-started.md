# ZUI 快速入门与独立消费者接入指南（v0.6.2）

本文面向使用 `ZIL 0.10` 构建独立应用或局部接入 ZUI 能力的工程开发者。所有包名、依赖关系与公开类型均严格对应仓库中已落地源码（基线 `v0.6.2` + 4 项跨平台工程守则）。

---

## 1. 单向包依赖 DAG

ZUI 采用严格单向依赖的分层架构，消费者可按需只引入所需层次，不必为未使用的子系统付费（例如仅用二维绘制时不引入布局、宿主或脚本桥；纯 ZIL 应用不携带任何 JS 运行时）：

```text
zui_abi (零外部依赖，冻结跨端几何 / 颜色 / 身份 / 输入 / LayoutEnv / PopupAnchor)
  ├── zui_core           (SlotStore、Root/Scope、Sig/Calc/ASig、batch/tx/Cmd、Projection、Scheduler)
  ├── zui_style          (OKLCH 语义主题、ZSS 解析/缓存/优先级、浮点约束布局、Split/Scroll/PopupAnchor)
  ├── zui_text           (UnicodeProvider、FreeType+HarfBuzz 整形光栅、ParagraphLayout、LRU 字形缓存)
  ├── zui_2d             (独立 DrawList、线性光软件光栅器 SoftwareSurface、分数 DPI 边缘对齐)
  │     └── zui_gfx      (RenderPlan 通道读写语义、3 级 PassAuthority、裁剪合批、资源租期、WGSL 反射)
  ├── zui_data           (SliceSource/PagedSource、Fenwick 变高索引、VirtualList、AsyncQuery、ReplayDocument)
  ├── zui_host           (TextSession 双向 IME、SemanticsTree、AsyncServiceHub、HostDriver)
  ├── zui_timeline       (deps: zui_abi, zui_2d, zui_gfx, zui_data — 独立二维时间轴与 3D/引擎 HUD 桥)
  ├── zui_ts_bridge      (deps: zui_abi, zui_style, zui_host — 可选同源 TS 桌面协议桥)
  ├── zui_platform_linux (deps: zui_abi, zui_2d, zui_gfx, zui_host — Linux Wayland/AT-SPI/Vulkan 适配器)
  └── zui_platform_win32 (deps: zui_abi, zui_2d, zui_gfx, zui_host — 严格隔离的 Windows Win32/TSF/UIA/D3D12 叶子包)
```

> **单向隔离硬约束**：删除 `packages/zui_platform_win32` 不得影响任何共享包、Linux 目标或独立消费者工程的编译与测试。

---

## 2. 规范单模块导入规则（Canonical Import）

受当前 `ZIL 0.10` 模块去重按逻辑路径匹配（`ZIL-MOD-DEDUP`）约束，所有 ZUI 库包都将全部公开类型与函数统一导出于包根 `lib.zil`。消费方在任意跨包菱形依赖中都应统一通过包名直接导入，**切勿绕过包根直接导入内部子文件**：

```zil
import zui_abi;
import zui_style;
import zui_2d;
import zui_host;
```

包内单测文件则通过 `import lib as zui_style;`（或对应别名）引用当前包根。

---

## 3. 场景 A：仅独立消费 `zui_2d`（纯二维绘制与软件呈现）

只需要矢量/矩形/字形绘制、线性光混合和软件导出（如工具图表、离屏生成、独立时间轴或自定义引擎面板）时，只需依赖 `zui_abi` 与 `zui_2d`。

### `Zil.toml`

```toml
[package]
root = "main.zil"
tests = ["test_app.zil"]

[dependencies]
zui_abi = { path = "../packages/zui_abi" }
zui_2d = { path = "../packages/zui_2d" }
```

### 最小示例（含分数 DPI 边缘对齐与线性光混合）

```zil
import zui_abi;
import zui_2d;

pub fn render_card_ppm(out_path: [u8]^) -> i32 {
    var list = zui_2d.DrawList.new();
    let bg = zui_abi.Oklch.new(0.18, 0.02, 260.0, 1.0).to_linear_rgba();
    let accent = zui_abi.Oklch.new(0.60, 0.19, 255.0, 1.0).to_linear_rgba();

    list.fill_rect(
        zui_abi.RectF.new(16.0, 16.0, 288.0, 128.0),
        zui_abi.CornerRadiiF.all(8.0),
        bg,
    );
    list.stroke_rect(
        zui_abi.RectF.new(16.0, 16.0, 288.0, 128.0),
        zui_abi.CornerRadiiF.all(8.0),
        1.0,
        accent,
    );

    // 1.5x 分数缩放：内部按父级累积物理边坐标 snap(x) / snap(x + w) 对齐，消除 1px 裂痕
    let sid = zui_abi.SurfaceId.new(1u64, 1u64);
    var surface = zui_2d.SoftwareSurface.new(480, 240, 1.5, sid);
    surface.clear(zui_abi.LinearRgba.from_straight(0.0f32, 0.0f32, 0.0f32, 1.0f32));
    surface.rasterize(list^);

    surface.write_ppm(out_path) match {
        .ok(_) => { return 0; }
        .err(_) => { return 1; }
    };
}
```

---

## 4. 场景 B：接入完整 ZUI 栈（状态 + ZSS 样式 + 布局 + 文字 + 宿主）

构建交互式桌面/嵌入式应用时，按需在 `Zil.toml` 中声明共享层及目标宿主包：

```toml
[package]
root = "main.zil"
tests = ["test_app.zil"]

[dependencies]
zui_abi = { path = "../packages/zui_abi" }
zui_core = { path = "../packages/zui_core" }
zui_style = { path = "../packages/zui_style" }
zui_text = { path = "../packages/zui_text" }
zui_2d = { path = "../packages/zui_2d" }
zui_gfx = { path = "../packages/zui_gfx" }
zui_data = { path = "../packages/zui_data" }
zui_host = { path = "../packages/zui_host" }
# 按目标平台二选一或分别在独立入口包接入：
# zui_platform_linux = { path = "../packages/zui_platform_linux" }
# zui_platform_win32 = { path = "../packages/zui_platform_win32" }
```

### ZSS 样式 + 浮点约束布局最小片段

```zil
import zui_abi;
import zui_style;

pub fn layout_toolbar() -> zui_abi.RectF {
    var reg = zui_style.StyleRegistry.new();
    let theme = zui_style.Theme.dark();
    let ov = zui_style.DynamicOverrides.new();
    let env = zui_abi.LayoutEnv.desktop(800.0, 48.0, 1.25, 1u64);
    let st = zui_style.StyleState.from_env(theme^, env^);

    var tree = zui_style.LayoutTree.new();
    let row_s = reg.resolve_tokens("row gap-8 px-12 items-center bg-fore", theme^, env.root_font_px, st, ov^);
    let btn_s = reg.resolve_tokens("Act tone-err", theme^, env.root_font_px, st, ov^);
    let grow_s = zui_style.ResolvedStyle.defaults(theme^, env.root_font_px);

    let root = tree.add_node(zui_style.LayoutKind.Row, row_s);
    let btn = tree.add_leaf(btn_s, zui_abi.SizeF.new(96.0, 32.0), 22.0);
    let spacer = tree.add_leaf(grow_s, zui_abi.SizeF.new(40.0, 20.0), 16.0);
    tree.append_child(root, btn);
    tree.append_child(root, spacer);

    let _ = zui_style.layout_tree(tree~, root, env^);
    return tree.result_of(btn).rect;
}
```

### 同源 TS 桌面协议桥（可选）

仅当项目需要运行同源 ZIT+ZSS TypeScript 模块时，才在独立桌面入口包中增加 `zui_ts_bridge` 依赖（`packages/zui_ts_bridge`）。纯 ZIL 应用无需引入。

---

## 5. 锁定、核验与测试命令

每个 ZIL 包在首次检查或测试前需先生成 `Zil.lock`（仓库已忽略 `Zil.lock`）：

```sh
# 单个包锁定、静态核验与单元测试
zil lock packages/zui_style
zil check packages/zui_style
zil test packages/zui_style

# 一键运行当前全部 12 个已落地包的完整单元测试（101 项）
for pkg in zui_abi zui_core zui_style zui_text zui_2d zui_gfx zui_data zui_host zui_platform_linux zui_platform_win32 zui_timeline zui_ts_bridge; do
    zil lock "packages/$pkg" && zil test "packages/$pkg"
done
```

### ZIL 0.10 工程避坑提示（详见 `docs/contracts.md`）

- **#311**：不要在域安置结构体中同时存放 `Pool<T>` 与 `Vec<Key<@self.pool>>`，使用 `zui_core.SlotStore<T>`。
- **#315**：定长数组字面量 `[T; N]` 中各元素应已具备具体类型 `T`。
- **#317**：闭包回调（如 `zui_style.layout_tree_with_demands` 的 `fulfill`、`zui_style.generate_oklch_ramp_custom` 的 `step_fn`）作为直接位置参数传入，勿嵌套在泛型配置结构体字面量中。
- **#318**：禁止在 `#(...)` 编译期表达式中解析静态 UTF-8 字符串；使用 `StyleRegistry.parse_cached_index` 运行期解析一次并按规则版本缓存。
