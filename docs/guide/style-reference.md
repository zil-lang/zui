# ZSS 样式、主题与浮点约束布局参考（v0.6.2）

本参考严格对应 [`packages/zui_style/lib.zil`](../../packages/zui_style/lib.zil) 与 [`packages/zui_abi/lib.zil`](../../packages/zui_abi/lib.zil) 中的真实实现，覆盖语义色阶、ZSS 词表、配方与优先级规则、单次遮挡扣减、浮层锚点定位及分数 DPI 对齐。

---

## 1. 语义主题与 OKLCH 色阶（`Theme` / `ThemeRegistry`）

### 1.1 语义颜色槽（`ColorSlot`）

| 槽位名（ZSS） | `ColorSlot` 枚举 | 语义职责 |
|---|---|---|
| `ink` | `ColorSlot.Ink` | 主前景文字与高对比度图标 |
| `mut` | `ColorSlot.Mut` | 弱化文字、禁用态背景（`dis:bg-mut`） |
| `line` | `ColorSlot.Line` | 边框与分割线 |
| `back` | `ColorSlot.Back` | 应用 / 画布底色 |
| `fore` | `ColorSlot.Fore` | 抬升表面、卡片与面板背景 |
| `main` | `ColorSlot.Main` | 主强调色 / 默认交互色调 |
| `ok` | `ColorSlot.Ok` | 成功 / 正向状态 |
| `warn` | `ColorSlot.Warn` | 警告 / 注意状态 |
| `err` | `ColorSlot.Err` | 危险 / 错误状态 |
| `tone` | `ColorSlot.Tone` | 局部语义色调槽（默认回退到 `Main`，不污染全局主题） |
| `none` | `ColorSlot.Transparent` | 显式透明值（区别于 `clear`） |

### 1.2 OKLCH 色阶与对比度校验

- 每个槽位为 9 级 `ColorRamp`（色阶 `100..900`），默认态为 `500`（`default_shade()`）、悬停态为 `600`（`hover_shade()`）、按下态为 `700`（`active_shade()`）。
- 通过 `generate_oklch_ramp(seed, is_dark)` 生成并经 `zui_abi.Oklch.to_linear_rgba()` 二分色度映射至 sRGB 线性工作空间；可通过 `generate_oklch_ramp_custom(seed, is_dark, step_fn)` 替换色阶算法。
- 内建主题：`Theme.dark()`、`Theme.light()`、`Theme.high_contrast_dark()`、`Theme.high_contrast_light()`。
- 对比度校验：`Theme.verify_wcag_aa()` 验证主文字 `Ink` 在 `Back` 与 `Fore` 上的 WCAG 2.x 对比度均 `>= 4.5`（高对比度主题 `>= 10.0`）。
- 主题注册与版本：`ThemeRegistry` 支持 `register_theme`、`set_active_by_id`、`set_active_by_name`、`set_high_contrast(zui_abi.HighContrast.Forced)`，每次切换递增 `active_rev()`；`effective_theme(env.high_contrast)` 自动应用平台强制高对比度策略。

---

## 2. ZSS 词表与 `root_font_px` 缩放

所有 `rem` 单位词条按 `root_font_px / 16.0` 换算：**`p-16` 与 `w-16` 在根字号 `16.0` 下为 `16.0` 逻辑单位，在根字号 `20.0` 下为 `20.0` 逻辑单位**。边框宽度 `bw-N` 为逻辑像素，透明度 `op-N` 范围为 `0..100`。

### 2.1 核心词表

| 类别 | 支持词条 | 展开与语义说明 |
|---|---|---|
| 间距（`rem`） | `p-N`、`px-N`、`py-N`、`pt-N`、`pr-N`、`pb-N`、`pl-N`、`gap-N` | 简写先展开为原子属性 `PadTop/Right/Bottom/Left`，便于局部覆盖（如 `Act px-16` 仅覆盖左右内边距，保留 `py-8`） |
| 尺寸（`rem`） | `w-N`、`h-N`、`min-w-N`、`max-w-N`、`min-h-N`、`max-h-N`、`w-full`、`h-full`、`w-auto`、`h-auto` | `w-full`/`h-full` 在无限主轴下受保护，绝不展开为无穷大 |
| 弹性 | `flex-N`（含 `flex-1`、`flex-0`）、`shrink-N`（含 `shrink-0`） | 默认 `flex_grow = 0.0`、`flex_shrink = 1.0` |
| 布局 | `row`、`col`、`items-start/center/end/stretch`、`justify-start/center/end/between`、`clip`、`scroll-x`、`scroll-y`、`trunc` | `clip` 展开为 `OverflowX = Clip` + `OverflowY = Clip` |
| 颜色 | `bg-<slot>[-<shade>]`、`tx-<slot>[-<shade>]`、`bd-<slot>[-<shade>]`、`tone-<slot>` | `<shade>` 为 `100..900`（缺省 `500`）；`bg-none`/`tx-none`/`bd-none` 表示显式透明 |
| 视觉与排版 | `bw-N`、`r-N`、`op-N`、`fs-N`、`lh-N`、`bold`（700）、`semibold`（600）、`normal`（400） | `ResolvedStyle.to_text_style()` 直接生成 `zui_abi.TextStyle` |
| 状态与环境前缀 | `hov:`、`act:`、`foc:`、`dis:`、`dk:`、`hc:` | 支持组合前缀（如 `dk:hov:bg-tone-600`、`hc:bg-main`） |

### 2.2 配方（`gp`）、自定义规则与有界解析缓存

`StyleRegistry.new()` 预置 4 个非递归标准配方：

| 配方名 | 展开定义 |
|---|---|
| `Act` | `tone-main px-12 py-8 r-6 bg-tone tx-ink hov:bg-tone-600 act:bg-tone-700 dis:bg-mut dis:op-50` |
| `Panel` | `p-16 r-8 bg-fore bd-line bw-1` |
| `Ctl` | `px-8 py-6 r-6 bg-back tx-ink bd-line bw-1 foc:bd-main dis:bg-mut dis:op-50` |
| `Event` | `px-8 py-4 row items-center gap-8 hov:bg-fore dis:op-50` |

- `add_rule(name, expansion_tokens)`：验证通过后再替换规则表并递增 `version()`；非法输入不破坏旧定义。
- `define_recipe(name, tokens)`：强制校验**非递归**（拒绝自引用或嵌套引用其他配方），失败返回 `false` 且保持旧定义与版本号不变。
- 有界解析缓存（遵循 ZIL `#318`）：`parse_cached_index(input)` 按 `(hash, input, rules_version)` 运行期解析一次并缓存；默认容量 `256`（可用 `StyleRegistry.with_cache_capacity(n)` 指定），超出时按 FIFO 淘汰；规则表版本变更时自动清空旧缓存。

---

## 3. 意图优先与 `dis:` 覆盖优先级（v0.6.2 §4.2）

`resolve_style(pack, theme, root_font_px, state, overrides)` 严格按属性独立裁决：

1. **先决意图（局部 `tone`）**：先求值局部 `StyleProp.Tone`（缺省 `Main`），仅对当前节点内引用 `tone` 槽的规则生效，不改全局 `Theme`，不泄漏到兄弟或子控件。
   - `Act tone-err`：切换本控件色系为 `Err`，同时保留配方悬停（`Err-600`）与按下（`Err-700`）色阶。
   - `Act bg-err`：调用方基础背景（层 30）高于配方交互（层 20），悬停时**不会**被配方 `hov:bg-tone-600` 覆盖成蓝色；如需自定义悬停色，调用方追加 `hov:bg-err-600`（层 40）。
2. **普通外观优先级阶梯**：
   `配方基础 (10) < 配方交互 (20) < 调用方基础 (30) < 调用方交互 (40) < 普通动态覆写 DynamicVariant.Normal (50)`
   同层内按声明顺序裁决（后声明者胜），与状态激活时间无关；匹配 `dk:` / `hc:` 修饰符在同层获得更高限定权重。
3. **禁用保护与 `clear`**：
   - `state.disabled == true` 时，自动抑制 `hov:` 与 `act:` 反馈。
   - 任何匹配的 `dis:` 声明（调用方 `dis:` 高于配方 `dis:`）会**保护该属性不被普通动态覆写（`DynamicVariant.Normal`）覆盖**。例如悬停时动态置橙的删除按钮一旦禁用，立即呈现配方 `dis:bg-mut` 与 `dis:op-50`。
   - 若确需动态禁用色，必须显式使用 `DynamicVariant.Disabled` 绑定。
   - `DynamicOverrides.clear(prop)` 移除对应动态绑定，随后按最新配方、状态与当前主题重新求值；显式 `bg-none` 是有效值而非清除。
4. **最小失效分类（§4.4）**：`diff_resolved_style(prev, next)` 精确返回 `InvalidationScope.None`、`PaintOnly`（仅颜色/圆角/透明度）、`Layout`（尺寸/间距/字号/排版）或 `Full`。

---

## 4. 浮点约束布局、遮挡与跨端定位

### 4.1 约束与节点类型（`Constraints` / `LayoutTree`）

- `Constraints` 显式区分有界与无界（`has_max_w` / `has_max_h`）。
- 支持 `LayoutKind`：`Row`、`Col`、`Stack`、`Leaf`、`Text`、`Split`、`ScrollViewport`、`VirtualList`、`Popup`。
- **行列弹性算法**：先扣 `gap`，测固定/固有尺寸项，按权重迭代分配正余量并对命中 `min`/`max` 的子项锁定重分配；负余量在非滚动主轴下按 `base * flex_shrink` 收缩至 `min`（`shrink-0` 锁定不收缩）。
- **无限轴保护**：主轴无界时，禁止 `flex-1`、`w-full`/`h-full` 展开为无穷大，自动回退为固有内容测量。
- **分隔条算法（`compute_split_panes`）**：净宽扣除 `divider_thickness` 后计算 `net * ratio + drag_delta`（如净宽 `600`、比例 `0.5`、拖动 `+60` → `360` 与 `240`），再按两侧 `min`/`max` 钳制。
- **高精度滚动（`ScrollState`）**：`content_to_gpu_xy` 在 `f64` 中先减累计滚动偏移 `scroll_x`/`scroll_y`，再转 `f32` 交 GPU，避免超长列表精度丢失。
- **有界两轮局部补排（`layout_tree_with_demands`）**：首轮布局从 `VirtualList` 收集缺行 `ViewportDemand`（含粘性标题扣减、可见与预取区间），通过回调由投影层补齐后在受影响子树执行局部第二轮；收敛、无进展（请求与修订完全相同）或达轮次预算时立即停止。

### 4.2 单次遮挡扣减（`zui_abi.LayoutEnv` §4.5）

- `env.available_content_rect()` 统一计算剩余安全区（`safe_insets - consumed_insets`）与停靠键盘（`OcclusionKind.DockedKeyboard`），绝不双重扣减底部系统栏与键盘重叠部分（如 `H=800`、安全区 `34`、停靠键盘 `300` 含该 `34` → 可用高度恒为 `500`）。
- `env.is_rect_occluded(target)` 用于检测光标等交互矩形是否被浮动/分离键盘或铰链遮挡。

### 4.3 GM #1 父相对浮层定位（`resolve_popup_in_surface`）

- 共享层**严禁使用屏幕全局坐标**；所有浮层通过 `zui_abi.PopupAnchor` 描述相对父表面的锚点矩形、首选边（`Bottom/Top/Left/Right`）、对齐（`Start/Center/End`）与回退策略（`Flip`/`Slide`/`Resize`/`FlipThenSlide`）。
- `resolve_popup_in_surface(anchor, popup_size, env)` 严格在 `env.available_content_rect()` 内完成翻转、滑移或缩放，自动避开安全区与停靠键盘。

### 4.4 GM #4 分数 DPI 物理边缘对齐（`zui_abi.snap_rect_physical`）

- 布局全程保留逻辑 `f64`，绘制阶段调用 `zui_abi.snap_rect_physical(rect, scale)` 对父级累积边坐标分别取整：`x0 = round(x * scale)`、`x1 = round((x + w) * scale)`、`phys_w = x1 - x0`，在 `125%`/`150%`/`262.5%` 缩放下保证相邻矩形零 1px 裂痕或重叠；细线描边通过 `zui_abi.snap_stroke_physical` 保证至少 1 物理像素。
