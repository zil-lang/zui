// ZUI Native Component Gallery — Batch-1 Catalog & Compiled Mount Helpers
// (`apps/gallery/examples_catalog.zil`).
//
// 100% platform-neutral (ZERO Win32 imports):
//   - Defines stable Batch-1 catalog metadata (IDs 1..=5), Chinese/English search keywords,
//     API/a11y/ZSS docs, dynamic vs initial props boundary notes, Web parity status, exact
//     source file locations, and real ZIL invocation snippets matching the compiled helpers below.
//   - Directly calls `zui_components.SearchField.mount`, `zui_components.SwitchField.mount`,
//     `zui_components.mount_button`, `zui_components.mount_row`, `zui_components.mount_col`,
//     and `zui_components.mount_text` so Gallery demos execute the exact reusable component code.

import zui_abi;
import zui_core;
import zui_style;
import zui_controls;
import zui_components;

// ============================================================================
// 1. Stable Example IDs & Byte Helpers
// ============================================================================

pub fn example_id_search() -> i64 { return 1; }
pub fn example_id_controlled_switch() -> i64 { return 2; }
pub fn example_id_uncontrolled_switch() -> i64 { return 3; }
pub fn example_id_button() -> i64 { return 4; }
pub fn example_id_layout() -> i64 { return 5; }

fn clone_bytes(src: [u8]^) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    let _ = out.reserve(src.len());
    var i: i64 = 0;
    while i < src.len() {
        out.push(src[i]);
        i += 1;
    }
    return out;
}

fn append_bytes(dst: Vec<u8>~, src: [u8]^) {
    var i: i64 = 0;
    while i < src.len() {
        dst.push(src[i]);
        i += 1;
    }
}

fn ascii_lower(b: u8) -> u8 {
    if b >= 65u8 && b <= 90u8 {
        return b + 32u8;
    }
    return b;
}

pub fn bytes_contains_ci(hay: [u8]^, needle: [u8]^) -> bool {
    if needle.len() == 0 {
        return true;
    }
    if hay.len() < needle.len() {
        return false;
    }
    var i: i64 = 0;
    while i + needle.len() <= hay.len() {
        var ok = true;
        var k: i64 = 0;
        while k < needle.len() {
            if ascii_lower(hay[i + k]) != ascii_lower(needle[k]) {
                ok = false;
                break;
            }
            k += 1;
        }
        if ok {
            return true;
        }
        i += 1;
    }
    return false;
}

// Revoke a single primitive demo node and its declarative bindings without harming sibling widgets.
fn revoke_demo_node(tree: zui_controls.ControlTree~, node_id: u64) {
    if node_id == 0u64 { return; }

    var any_deactivated = false;
    let bcount = tree.binder.bindings.len();
    var bi: i64 = 0;
    while bi < bcount {
        if tree.binder.bindings.as_slice()[bi].active
            && tree.binder.bindings.as_slice()[bi].node_id == node_id
        {
            if tree.binder.deactivate_binding(bi) {
                any_deactivated = true;
            }
        }
        bi += 1;
    }
    if any_deactivated {
        tree.binder.prune_inactive_buckets();
    }

    let idx = tree.find_index_by_node_id(node_id);
    if idx >= 0 {
        tree.nodes.as_mut_slice()[idx].hidden = true;
        tree.nodes.as_mut_slice()[idx].disabled = true;
        tree.nodes.as_mut_slice()[idx].mounted = false;
        tree.nodes.as_mut_slice()[idx].hovered = false;
        tree.nodes.as_mut_slice()[idx].pressed = false;
        tree.nodes.as_mut_slice()[idx].focused = false;
        tree.nodes.as_mut_slice()[idx].has_caret = false;
        tree.nodes.as_mut_slice()[idx].action_id = 0u32;
        tree.nodes.as_mut_slice()[idx].binding = zui_abi.BindingId.invalid();
        tree.mark_node_style_dirty(idx);
        tree.layout_dirty = true;
    }
}

// ============================================================================
// 2. Catalog Entry Metadata
// ============================================================================

pub struct ExampleEntry {
    pub id: i64,
    pub category: Vec<u8>,
    pub title: Vec<u8>,
    pub keywords: Vec<u8>,
    pub summary: Vec<u8>,
    pub dynamic_props_note: Vec<u8>,
    pub web_parity_status: Vec<u8>,
    pub source_location: Vec<u8>,
    pub source_snippet: Vec<u8>,
}

impl ExampleEntry {
    pub fn new(
        id: i64,
        category: [u8]^,
        title: [u8]^,
        keywords: [u8]^,
        summary: [u8]^,
        dynamic_props_note: [u8]^,
        web_parity_status: [u8]^,
        source_location: [u8]^,
        source_snippet: [u8]^,
    ) -> ExampleEntry {
        return ExampleEntry {
            id: id,
            category: clone_bytes(category),
            title: clone_bytes(title),
            keywords: clone_bytes(keywords),
            summary: clone_bytes(summary),
            dynamic_props_note: clone_bytes(dynamic_props_note),
            web_parity_status: clone_bytes(web_parity_status),
            source_location: clone_bytes(source_location),
            source_snippet: clone_bytes(source_snippet),
        };
    }

    pub fn matches_query(self^, query: [u8]^) -> bool {
        if query.len() == 0 {
            return true;
        }
        if bytes_contains_ci(self.title.as_slice(), query) { return true; }
        if bytes_contains_ci(self.category.as_slice(), query) { return true; }
        if bytes_contains_ci(self.keywords.as_slice(), query) { return true; }
        if bytes_contains_ci(self.summary.as_slice(), query) { return true; }
        if bytes_contains_ci(self.source_location.as_slice(), query) { return true; }
        return false;
    }

    pub fn format_list_label(self^, is_selected: bool) -> Vec<u8> {
        var out: Vec<u8> = Vec.new();
        if is_selected {
            append_bytes(out~, "▸ [");
        } else {
            append_bytes(out~, "  [");
        }
        append_bytes(out~, self.category.as_slice());
        append_bytes(out~, "] ");
        append_bytes(out~, self.title.as_slice());
        return out;
    }
}

pub fn build_default_catalog() -> Vec<ExampleEntry> {
    var entries: Vec<ExampleEntry> = Vec.new();
    let _ = entries.reserve(5);

    entries.push(ExampleEntry.new(
        example_id_search(),
        "输入",
        "Search 搜索框",
        "search 搜索 输入框 input clear esc ime filter text 文本 清除 筛选",
        "用途: 中英文搜索与 IME 预编辑输入 | 事件: handle_text_input/ime/Esc/×单次清除 | A11y: TextInput 语义值同步 | ZSS: Ctl bd-line foc:bd-main bd-err dis:bg-dis",
        "动态属性: placeholder/disabled/error/size 原地更新; 初始属性: focus_action_id/clear_action_id/show_clear_button",
        "原生可运行 / 同源 TS 见 PR #22+#23",
        "apps/gallery/examples_catalog.zil::mount_example_search",
        "let cfg = zui_components.SearchConfig.new(placeholder, focus_act, clear_act)\n  .with_semantic_name(\"Search Demo\")\n  .with_disabled(disabled).with_error(error).with_size(w, h);\nlet sf = zui_components.SearchField.mount(tree~, graph^, scope, parent, cfg);",
    ));

    entries.push(ExampleEntry.new(
        example_id_controlled_switch(),
        "表单",
        "Controlled Switch 受控开关",
        "controlled switch 受控 开关 toggle boolean accept reject external signal 外部模型 拒绝 允许",
        "用途: 外部 Signal 驱动的受控布尔开关 | 事件: 鼠标/Space 统一 action_id -> request_toggle(allow) | A11y: Switch checked 严格随确认值 | ZSS: bg-fore bd-line foc:bd-main bd-err dis:bg-dis",
        "动态属性: checked_sig/disabled_sig/error/size 即时同步; 初始属性: controlled/action_id",
        "原生可运行 / 同源 TS 见 PR #22+#23",
        "apps/gallery/examples_catalog.zil::mount_example_controlled_switch",
        "let cfg = zui_components.SwitchConfig.controlled(\n  TextSource.constant(\"受控开关（由外部策略确认）\"), checked_sig, toggle_act)\n  .with_disabled(BoolSource.signal(disabled_sig)).with_error(error).with_size(w, h);\nlet sw = zui_components.SwitchField.mount(tree~, graph^, scope, parent, cfg);",
    ));

    entries.push(ExampleEntry.new(
        example_id_uncontrolled_switch(),
        "表单",
        "Uncontrolled Switch 非受控开关",
        "uncontrolled switch 非受控 开关 local toggle boolean 本地状态",
        "用途: 本地自持布尔状态开关 | 事件: 点击或 Space 直接翻转 local_checked 并在重绘/主题切换后保留 | A11y: Switch checked | ZSS: bg-fore bd-line foc:bd-main dis:bg-dis",
        "动态属性: disabled_sig/error/size 原地同步; 初始属性: initial_checked/action_id",
        "原生可运行 / 同源 TS 见 PR #22+#23",
        "apps/gallery/examples_catalog.zil::mount_example_uncontrolled_switch",
        "let cfg = zui_components.SwitchConfig.uncontrolled(\n  TextSource.constant(\"非受控开关（本地自持状态）\"), false, toggle_act)\n  .with_disabled(BoolSource.signal(disabled_sig)).with_error(error).with_size(w, h);\nlet sw = zui_components.SwitchField.mount(tree~, graph^, scope, parent, cfg);",
    ));

    entries.push(ExampleEntry.new(
        example_id_button(),
        "动作",
        "Button 按钮",
        "button 按钮 action click 触发 primary act sec 点击",
        "用途: 标准可聚焦动作按钮 | 事件: PointerUp/Enter/Space 触发 action_id，禁用态拦截 | A11y: Button 名称与禁用态同步 | ZSS: Act/Sec px-10 py-4 r-6 dis:bg-dis",
        "动态属性: disabled_sig/error 样式/size 原地更新; 初始属性: action_id",
        "原生可运行 / 同源 TS 见 PR #22+#23",
        "apps/gallery/examples_catalog.zil::mount_example_button",
        "let btn_id = zui_components.mount_button(\n  tree~, graph^, scope, row_id, TextSource.constant(\"触发主按钮\"),\n  BoolSource.signal(disabled_sig), rule, ZssBinding.static_params(sz), click_act);",
    ));

    entries.push(ExampleEntry.new(
        example_id_layout(),
        "布局",
        "Text & Row/Col 排版",
        "text row col layout 排版 布局 容器 文本",
        "用途: 基础声明式 Row/Col 容器与 Text 语义排版组合 | 事件: 只读排版容器 | A11y: Text 语义文本节点 | ZSS: Panel p-8 gap-6 tx-ink tx-mut bg-fore bd-line",
        "动态属性: 容器宽高随 DPI/窗口尺寸自适应重算; 初始属性: Row/Col 结构",
        "原生可运行 / 同源 TS 见 PR #22+#23",
        "apps/gallery/examples_catalog.zil::mount_example_layout",
        "let col = zui_components.mount_col(tree~, scope, parent, \"col gap-4\", col_sz);\nlet row = zui_components.mount_row(tree~, scope, col, \"row gap-6 items-center\", row_sz);\nlet _ = zui_components.mount_text(tree~, graph^, scope, row, TextSource.constant(\"卡片 A\"), rule, sz);",
    ));

    return entries;
}

pub fn find_entry_index_by_id(entries: [ExampleEntry]^, id: i64) -> i64 {
    var i: i64 = 0;
    while i < entries.len() {
        if entries[i].id == id {
            return i;
        }
        i += 1;
    }
    return -1;
}

// ============================================================================
// 3. Real Compiled Example Mount Helpers (Direct `zui_components` Calls)
// ============================================================================

pub fn mount_example_search(
    tree: zui_controls.ControlTree~,
    graph: zui_core.ReactiveGraph^,
    scope: zui_core.ScopeHandle,
    parent_id: u64,
    placeholder: [u8]^,
    disabled: bool,
    error: bool,
    width: f64,
    height: f64,
    focus_action_id: u32,
    clear_action_id: u32,
) -> zui_components.SearchField {
    let cfg = zui_components.SearchConfig.new(placeholder, focus_action_id, clear_action_id)
        .with_semantic_name("Search Demo")
        .with_disabled(disabled)
        .with_error(error)
        .with_size(width, height);
    return zui_components.SearchField.mount(tree, graph, scope, parent_id, cfg);
}

pub fn mount_example_controlled_switch(
    tree: zui_controls.ControlTree~,
    graph: zui_core.ReactiveGraph^,
    scope: zui_core.ScopeHandle,
    parent_id: u64,
    checked_sig: zui_core.SigHandle,
    disabled_sig: zui_core.SigHandle,
    error: bool,
    width: f64,
    height: f64,
    toggle_action_id: u32,
) -> zui_components.SwitchField {
    let cfg = zui_components.SwitchConfig.controlled(
        zui_controls.TextSource.constant("受控开关（由外部策略确认）"),
        checked_sig,
        toggle_action_id,
    )
        .with_disabled(zui_controls.BoolSource.signal(disabled_sig))
        .with_error(error)
        .with_size(width, height);
    return zui_components.SwitchField.mount(tree, graph, scope, parent_id, cfg);
}

pub fn mount_example_uncontrolled_switch(
    tree: zui_controls.ControlTree~,
    graph: zui_core.ReactiveGraph^,
    scope: zui_core.ScopeHandle,
    parent_id: u64,
    initial_checked: bool,
    disabled_sig: zui_core.SigHandle,
    error: bool,
    width: f64,
    height: f64,
    toggle_action_id: u32,
) -> zui_components.SwitchField {
    let cfg = zui_components.SwitchConfig.uncontrolled(
        zui_controls.TextSource.constant("非受控开关（本地自持状态）"),
        initial_checked,
        toggle_action_id,
    )
        .with_disabled(zui_controls.BoolSource.signal(disabled_sig))
        .with_error(error)
        .with_size(width, height);
    return zui_components.SwitchField.mount(tree, graph, scope, parent_id, cfg);
}

fn button_demo_zss_rule(error: bool) -> [u8]^ {
    if error {
        return "Sec px-10 py-4 r-6 bg-fore tx-ink bd-err bw-2 foc:bd-err dis:bg-dis dis:tx-dis dis:bd-dis fs-13 lh-18 shrink-0";
    }
    return "Act px-10 py-4 r-6 fs-13 lh-18 dis:bg-dis dis:tx-dis shrink-0";
}

pub struct ButtonDemoInstance {
    pub container_node_id: u64,
    pub button_node_id: u64,
    pub badge_node_id: u64,
    pub action_id: u32,
    pub unmounted: bool,
}

impl ButtonDemoInstance {
    pub fn set_error(self^, tree: zui_controls.ControlTree~, error: bool) {
        if self.unmounted { return; }
        let _ = tree.set_node_style_tokens(self.button_node_id, button_demo_zss_rule(error));
    }

    pub fn set_badge_text(self^, tree: zui_controls.ControlTree~, text: [u8]^) {
        if self.unmounted { return; }
        let _ = tree.set_node_text(self.badge_node_id, text);
    }

    pub fn set_size(self^, tree: zui_controls.ControlTree~, width: f64, height: f64) {
        if self.unmounted { return; }
        let total_w = zui_abi.f64_max(120.0, width);
        let btn_h = zui_abi.f64_max(32.0, height);
        let btn_w = zui_abi.f64_min(148.0, zui_abi.f64_floor(total_w * 0.52));
        let badge_w = zui_abi.f64_max(60.0, total_w - btn_w - 8.0);
        let _ = tree.set_node_dynamic_style(self.container_node_id, zui_style.DynamicStyleParams.with_size(total_w, btn_h));
        let _ = tree.set_node_dynamic_style(self.button_node_id, zui_style.DynamicStyleParams.with_size(btn_w, btn_h));
        let _ = tree.set_node_dynamic_style(self.badge_node_id, zui_style.DynamicStyleParams.with_size(badge_w, 24.0));
    }

    pub fn unmount(self~, tree: zui_controls.ControlTree~) {
        if self.unmounted { return; }
        self.unmounted = true;
        revoke_demo_node(tree, self.badge_node_id);
        revoke_demo_node(tree, self.button_node_id);
        revoke_demo_node(tree, self.container_node_id);
    }
}

pub fn mount_example_button(
    tree: zui_controls.ControlTree~,
    graph: zui_core.ReactiveGraph^,
    scope: zui_core.ScopeHandle,
    parent_id: u64,
    disabled_sig: zui_core.SigHandle,
    error: bool,
    width: f64,
    height: f64,
    click_action_id: u32,
) -> ButtonDemoInstance {
    let total_w = zui_abi.f64_max(120.0, width);
    let btn_h = zui_abi.f64_max(32.0, height);
    let btn_w = zui_abi.f64_min(148.0, zui_abi.f64_floor(total_w * 0.52));
    let badge_w = zui_abi.f64_max(60.0, total_w - btn_w - 8.0);

    let row_id = zui_components.mount_row(
        tree,
        scope,
        parent_id,
        "row items-center gap-8 shrink-0",
        zui_style.DynamicStyleParams.with_size(total_w, btn_h),
    );
    let btn_id = zui_components.mount_button(
        tree,
        graph,
        scope,
        row_id,
        zui_controls.TextSource.constant("触发主按钮"),
        zui_controls.BoolSource.signal(disabled_sig),
        button_demo_zss_rule(error),
        zui_controls.ZssBinding.static_params(zui_style.DynamicStyleParams.with_size(btn_w, btn_h)),
        click_action_id,
    );
    let badge_id = zui_components.mount_text(
        tree,
        graph,
        scope,
        row_id,
        zui_controls.TextSource.constant("已点击 0 次"),
        "tx-mut fs-12 lh-16 shrink-0",
        zui_style.DynamicStyleParams.with_size(badge_w, 24.0),
    );
    return ButtonDemoInstance {
        container_node_id: row_id,
        button_node_id: btn_id,
        badge_node_id: badge_id,
        action_id: click_action_id,
        unmounted: false,
    };
}

pub struct LayoutDemoInstance {
    pub container_node_id: u64,
    pub title_node_id: u64,
    pub row_node_id: u64,
    pub card_a_node_id: u64,
    pub card_b_node_id: u64,
    pub unmounted: bool,
}

impl LayoutDemoInstance {
    pub fn set_size(self^, tree: zui_controls.ControlTree~, width: f64, height: f64) {
        if self.unmounted { return; }
        let total_w = zui_abi.f64_max(120.0, width);
        let total_h = zui_abi.f64_max(60.0, height);
        let title_h = 20.0;
        let row_h = zui_abi.f64_clamp(total_h - title_h - 6.0, 28.0, 44.0);
        let card_w = zui_abi.f64_max(48.0, zui_abi.f64_floor((total_w - 6.0) * 0.5));
        let card_b_w = zui_abi.f64_max(48.0, total_w - 6.0 - card_w);

        let _ = tree.set_node_dynamic_style(self.container_node_id, zui_style.DynamicStyleParams.with_size(total_w, total_h));
        let _ = tree.set_node_dynamic_style(self.title_node_id, zui_style.DynamicStyleParams.with_size(total_w, title_h));
        let _ = tree.set_node_dynamic_style(self.row_node_id, zui_style.DynamicStyleParams.with_size(total_w, row_h));
        let _ = tree.set_node_dynamic_style(self.card_a_node_id, zui_style.DynamicStyleParams.with_size(card_w, row_h));
        let _ = tree.set_node_dynamic_style(self.card_b_node_id, zui_style.DynamicStyleParams.with_size(card_b_w, row_h));
    }

    pub fn unmount(self~, tree: zui_controls.ControlTree~) {
        if self.unmounted { return; }
        self.unmounted = true;
        revoke_demo_node(tree, self.card_b_node_id);
        revoke_demo_node(tree, self.card_a_node_id);
        revoke_demo_node(tree, self.row_node_id);
        revoke_demo_node(tree, self.title_node_id);
        revoke_demo_node(tree, self.container_node_id);
    }
}

pub fn mount_example_layout(
    tree: zui_controls.ControlTree~,
    graph: zui_core.ReactiveGraph^,
    scope: zui_core.ScopeHandle,
    parent_id: u64,
    width: f64,
    height: f64,
) -> LayoutDemoInstance {
    let total_w = zui_abi.f64_max(120.0, width);
    let total_h = zui_abi.f64_max(60.0, height);
    let title_h = 20.0;
    let row_h = zui_abi.f64_clamp(total_h - title_h - 6.0, 28.0, 44.0);
    let card_w = zui_abi.f64_max(48.0, zui_abi.f64_floor((total_w - 6.0) * 0.5));
    let card_b_w = zui_abi.f64_max(48.0, total_w - 6.0 - card_w);

    let col_id = zui_components.mount_col(
        tree,
        scope,
        parent_id,
        "col gap-6 shrink-0",
        zui_style.DynamicStyleParams.with_size(total_w, total_h),
    );
    let title_id = zui_components.mount_text(
        tree,
        graph,
        scope,
        col_id,
        zui_controls.TextSource.constant("Text & Row/Col 语义排版示例"),
        "tx-ink fs-13 lh-18 shrink-0",
        zui_style.DynamicStyleParams.with_size(total_w, title_h),
    );
    let row_id = zui_components.mount_row(
        tree,
        scope,
        col_id,
        "row gap-6 items-center shrink-0",
        zui_style.DynamicStyleParams.with_size(total_w, row_h),
    );
    let card_a = zui_components.mount_text(
        tree,
        graph,
        scope,
        row_id,
        zui_controls.TextSource.constant("Row 左列 · tx-ink"),
        "bg-back bd-line bw-1 r-4 px-6 py-4 tx-ink fs-12 lh-16 shrink-0",
        zui_style.DynamicStyleParams.with_size(card_w, row_h),
    );
    let card_b = zui_components.mount_text(
        tree,
        graph,
        scope,
        row_id,
        zui_controls.TextSource.constant("Row 右列 · tx-mut"),
        "bg-back bd-line bw-1 r-4 px-6 py-4 tx-mut fs-12 lh-16 shrink-0",
        zui_style.DynamicStyleParams.with_size(card_b_w, row_h),
    );
    return LayoutDemoInstance {
        container_node_id: col_id,
        title_node_id: title_id,
        row_node_id: row_id,
        card_a_node_id: card_a,
        card_b_node_id: card_b,
        unmounted: false,
    };
}
