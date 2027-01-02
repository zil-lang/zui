// ZUI Standalone Settings Workbench Panel (`zui_settings_panel`) — Workstreams W5 + W3.
// Independent business consumer of W1 Declarative ZIT/ZSS Controls & Reactive Bindings:
//   - ZERO dependency on `zui_inspector_core`, `zui_data`, or any platform crate.
//   - 100% safe, OS-agnostic, Win64-clean ZIL.
//   - Directly renders to `zui_2d.DrawList` for consumption by standalone windows or 3D HUD hosts (W2).
//   - Includes W3 real editable CJK TextInput backed by `zui_host.TextSession` (IME preedit, HiDPI caret
//     geometry, stale-session revocation on focus switch) and live `zui_host.SemanticsTree` screen-reader actions.

import std.string;
import zui_abi;
import zui_core;
import zui_style;
import zui_controls;
import zui_components;
import zui_host;
import zui_2d;
import zui_text;

pub fn settings_panel_version() -> u32 {
    return 110u32;
}

// ============================================================================
// Reused Business Action IDs (Single Action Shared by Mouse, Keyboard & A11y)
// ============================================================================

pub fn act_settings_toggle_theme() -> u32 { return 5101u32; }
pub fn act_settings_toggle_controlled_opt() -> u32 { return 5102u32; }
pub fn act_settings_toggle_disabled_lock() -> u32 { return 5103u32; }
pub fn act_settings_expand_group() -> u32 { return 5104u32; }
pub fn act_settings_save() -> u32 { return 5105u32; }
pub fn act_settings_undo() -> u32 { return 5106u32; }
pub fn act_settings_drag_scale() -> u32 { return 5107u32; }
pub fn act_settings_toggle_power_lock() -> u32 { return 5108u32; }
pub fn act_settings_edit_display_name() -> u32 { return 5109u32; }
pub fn act_settings_edit_notes() -> u32 { return 5110u32; }
pub fn act_settings_redo() -> u32 { return 5111u32; }
pub fn act_settings_search_focus() -> u32 { return 5112u32; }
pub fn act_settings_search_clear() -> u32 { return 5113u32; }

fn ascii_lower_byte(b: u8) -> u8 {
    if b >= 65u8 && b <= 90u8 {
        return b + 32u8;
    }
    return b;
}

fn bytes_contains_ci(haystack: [u8]^, needle: [u8]^) -> bool {
    if needle.len() == 0 { return true; }
    if needle.len() > haystack.len() { return false; }
    let max_start = haystack.len() - needle.len();
    var i: i64 = 0;
    while i <= max_start {
        var matched = true;
        var j: i64 = 0;
        while j < needle.len() {
            if ascii_lower_byte(haystack[i + j]) != ascii_lower_byte(needle[j]) {
                matched = false;
                break;
            }
            j += 1;
        }
        if matched { return true; }
        i += 1;
    }
    return false;
}

// ============================================================================
// Single-Source Declarative Label Resolvers (Declared ONCE!)
// ============================================================================

fn resolve_settings_theme_label(dark_i: i64, compact_i: i64) -> [u8]^ {
    if compact_i != 0 {
        return if dark_i != 0 { "浅色" } else { "深色" };
    }
    return if dark_i != 0 { "切换浅色" } else { "切换深色" };
}

fn resolve_group_header_label(expanded_i: i64, unused: i64) -> [u8]^ {
    let _ = unused;
    return if expanded_i != 0 { "▾ 渲染与外观设置" } else { "▸ 渲染与外观设置" };
}

fn resolve_disabled_lock_label(locked_i: i64, unused: i64) -> [u8]^ {
    let _ = unused;
    return if locked_i != 0 { "解除禁用锁" } else { "开启禁用锁" };
}

fn resolve_power_lock_label(locked_i: i64, unused: i64) -> [u8]^ {
    let _ = unused;
    return if locked_i != 0 { "电源省电锁: 开" } else { "电源省电锁: 关" };
}

fn resolve_high_refresh_label(enabled_i: i64, power_lock_i: i64) -> [u8]^ {
    if power_lock_i != 0 {
        return "启用高刷新帧限（省电锁受限）";
    }
    return if enabled_i != 0 { "启用高刷新帧限（120Hz）" } else { "启用高刷新帧限（60Hz）" };
}

fn str_from_bytes(src: [u8]^) -> string.String {
    return zui_core.str_from_bytes_safe(src);
}

fn clone_layout_env(env: zui_abi.LayoutEnv^) -> zui_abi.LayoutEnv {
    var occs: Vec<zui_abi.OcclusionRect> = Vec.new();
    let src = env.occlusions.as_slice();
    var i: i64 = 0;
    while i < src.len() {
        occs.push(src[i]);
        i += 1;
    }
    return zui_abi.LayoutEnv {
        viewport: env.viewport,
        scale: env.scale,
        text_scale: env.text_scale,
        root_font_px: env.root_font_px,
        direction: env.direction,
        reduced_motion: env.reduced_motion,
        high_contrast: env.high_contrast,
        safe_insets: env.safe_insets,
        consumed_insets: env.consumed_insets,
        occlusions: occs,
        rev: env.rev,
    };
}

fn edit_status_is_accepted(st: zui_host.EditStatus) -> bool {
    st match {
        zui_host.EditStatus.Accepted => { return true; }
        _ => { return false; }
    };
}

fn compose_preedit_display(sess: zui_host.TextSession^) -> Vec<u8> {
    let committed = sess.committed_bytes();
    var out: Vec<u8> = Vec.new();
    if !sess.preedit_active {
        var i: i64 = 0;
        while i < committed.len() {
            out.push(committed[i]);
            i += 1;
        }
        return out;
    }
    let lo = zui_abi.i64_clamp(sess.preedit_replace_start, 0, committed.len());
    let hi = zui_abi.i64_clamp(sess.preedit_replace_end, lo, committed.len());
    let pre = sess.preedit_bytes();
    var i: i64 = 0;
    while i < lo {
        out.push(committed[i]);
        i += 1;
    }
    var j: i64 = 0;
    while j < pre.len() {
        out.push(pre[j]);
        j += 1;
    }
    i = hi;
    while i < committed.len() {
        out.push(committed[i]);
        i += 1;
    }
    return out;
}

pub struct SettingsActionResult {
    pub handled: bool,
    pub rejected_by_policy: bool,
    pub action_id: u32,
    pub needs_redraw: bool,
}

impl SettingsActionResult {
    pub fn none() -> SettingsActionResult {
        return SettingsActionResult {
            handled: false,
            rejected_by_policy: false,
            action_id: 0u32,
            needs_redraw: false,
        };
    }
}

pub struct SettingsWorkbench {
    pub root_id: zui_abi.RootId,
    pub core_root: zui_core.Root,
    pub panel_scope: zui_core.ScopeHandle,
    pub graph: zui_core.ReactiveGraph,
    pub history: zui_core.CmdHistory,

    // Single-source-of-truth reactive signals
    pub sig_dark_theme: zui_core.SigHandle,
    pub sig_compact_mode: zui_core.SigHandle,
    pub sig_high_refresh: zui_core.SigHandle,
    pub sig_disabled_lock: zui_core.SigHandle,
    pub sig_power_saver_lock: zui_core.SigHandle,
    pub sig_group_expanded: zui_core.SigHandle,
    pub sig_slider_width: zui_core.SigHandle,
    pub sig_theme_bg_rgba: zui_core.SigHandle,
    pub sig_status_text: zui_core.SigHandle,
    pub sig_display_name: zui_core.SigHandle,
    pub sig_notes_text: zui_core.SigHandle,

    // Committed saved-settings signals (transactional Save / Undo via zui_core.CmdHistory — all 5 fields!)
    pub sig_saved_dark_theme: zui_core.SigHandle,
    pub sig_saved_high_refresh: zui_core.SigHandle,
    pub sig_saved_slider_width_i64: zui_core.SigHandle,
    pub sig_saved_display_name: zui_core.SigHandle,
    pub sig_saved_notes_text: zui_core.SigHandle,

    // Controls, Style, Theme, Text, Semantics & Input
    pub tree: zui_controls.ControlTree,
    pub focus: zui_controls.FocusManager,
    pub router: zui_controls.ActionRouter,
    pub arena: zui_controls.GestureArena,
    pub styles: zui_style.StyleRegistry,
    pub themes: zui_style.ThemeRegistry,
    pub fonts: zui_text.FontRegistry,
    pub unicode: zui_text.UnicodeProvider,
    pub raster_cache: zui_text.GlyphRasterCache,
    pub a11y_tree: zui_host.SemanticsTree,

    // W3 CJK TextSession & IME state
    pub text_session: zui_host.TextSession,
    pub ime_focused_node_id: u64,
    pub next_session_gen: u64,
    pub ime_commit_count: u64,
    pub stale_ime_rejections: u64,
    pub last_env: zui_abi.LayoutEnv,

    // Real slider pointer drag capture state
    pub slider_dragging: bool,
    pub slider_drag_key: zui_controls.PointerKey,
    pub slider_drag_origin_x: f64,

    // Reusable `zui_components` widgets (shared with `apps/gallery`)
    pub high_refresh_switch: zui_components.SwitchField,
    pub settings_search: zui_components.SearchField,

    // Node IDs (for test/host inspection & action routing — ZERO manual label patching!)
    pub root_node_id: u64,
    pub group_body_node_id: u64,
    pub group_toggle_node_id: u64,
    pub theme_btn_node_id: u64,
    pub high_refresh_switch_node_id: u64,
    pub disabled_lock_btn_node_id: u64,
    pub power_lock_btn_node_id: u64,
    pub slider_track_node_id: u64,
    pub slider_bar_node_id: u64,
    pub display_name_input_node_id: u64,
    pub notes_input_node_id: u64,
    pub save_btn_node_id: u64,
    pub undo_btn_node_id: u64,
    pub status_node_id: u64,

    // Persistent dirty / layout / text-relayout queues & real cost counters
    pub tree_rebuilds: u64,
    pub layout_runs: u64,
    pub paint_runs: u64,
    pub zss_reparses: u64,
    pub save_count: u64,
    pub undo_count: u64,
    pub redo_count: u64,
    pub validation_rejections: u64,
    pub action_invocations: u64,
    pub last_sync_bindings_scanned: i64,
    pub last_sync_dirty_signals: i64,
    pub last_sync_total_bindings: i64,
    pub last_sync_buckets_scanned: i64,
    pub last_sync_used_incremental: bool,
    pub pending_layout: bool,
    pub dirty_paint: bool,
    pub pending_text_relayout_ids: Vec<u64>,
    pub mounted: bool,
    pub unmounted: bool,
}

pub struct SettingsSnapshot {
    pub dark_theme: bool,
    pub high_refresh: bool,
    pub slider_width: f64,
    pub display_name: Vec<u8>,
    pub notes: Vec<u8>,
}

impl SettingsWorkbench {
    pub fn new(root_id: zui_abi.RootId) -> SettingsWorkbench {
        return SettingsWorkbench.new_with_fonts(root_id, zui_text.FontRegistry.with_procedural_fallback());
    }

    pub fn new_with_fonts(root_id: zui_abi.RootId, fonts: zui_text.FontRegistry) -> SettingsWorkbench {
        var core_root = zui_core.Root.new(root_id.id, root_id.gen);
        let panel_scope = core_root.create_scope(core_root.root_scope()) match {
            .ok(s) => s,
            .err(_) => core_root.root_scope(),
        };

        var graph = zui_core.ReactiveGraph.new(501u64);
        let sig_dark_theme = graph.create_sig_bool(true) match { .ok(h) => h, .err(_) => zui_core.SigHandle.invalid() };
        let sig_compact_mode = graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => zui_core.SigHandle.invalid() };
        let sig_high_refresh = graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => zui_core.SigHandle.invalid() };
        let sig_disabled_lock = graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => zui_core.SigHandle.invalid() };
        let sig_power_saver_lock = graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => zui_core.SigHandle.invalid() };
        let sig_group_expanded = graph.create_sig_bool(true) match { .ok(h) => h, .err(_) => zui_core.SigHandle.invalid() };
        let sig_slider_width = graph.create_sig_f64(200.0) match { .ok(h) => h, .err(_) => zui_core.SigHandle.invalid() };
        let sig_theme_bg_rgba = graph.create_sig_i64(zui_controls.pack_srgb8_i64(52u8, 128u8, 224u8, 255u8)) match {
            .ok(h) => h,
            .err(_) => zui_core.SigHandle.invalid(),
        };
        let sig_status_text = graph.create_sig_str(str_from_bytes("设置已就绪（W5 独立工作台）")) match {
            .ok(h) => h,
            .err(_) => zui_core.SigHandle.invalid(),
        };
        let sig_display_name = graph.create_sig_str(str_from_bytes("")) match {
            .ok(h) => h,
            .err(_) => zui_core.SigHandle.invalid(),
        };
        let sig_notes_text = graph.create_sig_str(str_from_bytes("")) match {
            .ok(h) => h,
            .err(_) => zui_core.SigHandle.invalid(),
        };

        let sig_saved_dark_theme = graph.create_sig_bool(true) match { .ok(h) => h, .err(_) => zui_core.SigHandle.invalid() };
        let sig_saved_high_refresh = graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => zui_core.SigHandle.invalid() };
        let sig_saved_slider_width_i64 = graph.create_sig_i64(200) match { .ok(h) => h, .err(_) => zui_core.SigHandle.invalid() };
        let sig_saved_display_name = graph.create_sig_str(str_from_bytes("")) match { .ok(h) => h, .err(_) => zui_core.SigHandle.invalid() };
        let sig_saved_notes_text = graph.create_sig_str(str_from_bytes("")) match { .ok(h) => h, .err(_) => zui_core.SigHandle.invalid() };

        // Build clean structural skeleton with UiBuilder, then mount declarative controls & `zui_components` ONCE!
        var u = zui_controls.UiBuilder.begin(root_id, 1u64);
        let empty_kids: Vec<zui_controls.El> = Vec.new();
        let header_row = u.row("gap-8 items-center", empty_kids.as_slice());
        let lock_row = u.row("gap-8 items-center", empty_kids.as_slice());
        let slider_track_raw = u.row("bg-back bd-line bw-1 r-4 items-center", empty_kids.as_slice());
        let slider_track = u.with_dynamic_style(slider_track_raw, zui_style.DynamicStyleParams.with_size(360.0, 26.0));
        let group_body = u.col2("Panel p-10 gap-8", lock_row, slider_track);
        let footer_row = u.row("gap-8 items-center", empty_kids.as_slice());
        let root_el = u.col3("Panel p-12 gap-8", header_row, group_body, footer_row);
        var tree = u.finish_build(root_el) match {
            .ok(t) => t,
            .err(_) => zui_controls.ControlTree.empty(root_id),
        };

        // 1. Expand/collapse group button ("渲染与外观设置") via `zui_components.mount_button`
        let group_toggle_id = zui_components.mount_button(
            tree~,
            graph^,
            panel_scope,
            header_row.node_id,
            zui_controls.TextSource.derived1(sig_group_expanded, resolve_group_header_label),
            zui_controls.BoolSource.constant(false),
            "Sec px-10 py-6 fs-13 lh-18 dis:bg-dis dis:tx-dis dis:bd-dis",
            zui_controls.ZssBinding.static_params(zui_style.DynamicStyleParams.with_size(180.0, 32.0)),
            act_settings_expand_group(),
        );
        let _ = tree.set_node_expanded(group_toggle_id, true);

        // 2. Theme toggle button declared ONCE via `zui_components.mount_button`:
        //    Includes dynamic bg color override AND dedicated high-contrast `dis:bg-dis dis:tx-dis dis:bd-dis`
        //    so disabled text remains crisp & readable (>= 4.5:1 contrast) while strictly overriding dynamic bg/hover/active!
        var theme_zss = zui_controls.ZssBinding.static_params(zui_style.DynamicStyleParams.with_size(104.0, 32.0));
        theme_zss.bg_rgba_sig = sig_theme_bg_rgba;
        let theme_btn_id = zui_components.mount_button(
            tree~,
            graph^,
            panel_scope,
            header_row.node_id,
            zui_controls.TextSource.derived2(sig_dark_theme, sig_compact_mode, resolve_settings_theme_label),
            zui_controls.BoolSource.signal(sig_disabled_lock),
            "Sec px-8 py-4 fs-13 lh-18 hov:bg-main dis:bg-dis dis:tx-dis dis:bd-dis",
            theme_zss,
            act_settings_toggle_theme(),
        );

        // 2b. Shared reusable Search filter (`zui_components.SearchField`) mounted in `header_row`:
        //     Preserves exact header height (32px) so `group_body`, slider, and `footer_row` coordinates
        //     and `apps/vulkan_hud_host` 480x340 HUD layout remain 100% unchanged!
        let search_cfg = zui_components.SearchConfig.new(
            "筛选设置项...",
            act_settings_search_focus(),
            act_settings_search_clear(),
        )
            .with_semantic_name("筛选设置项")
            .with_disabled_sig(sig_disabled_lock)
            .with_size(150.0, 32.0);
        let settings_search = zui_components.SearchField.mount(
            tree~,
            graph^,
            panel_scope,
            header_row.node_id,
            search_cfg,
        );

        // 3. Controlled switch ("启用高刷新帧限") migrated to `zui_components.SwitchField`!
        //    `SwitchField` owns disabled guard, controlled target calculation, policy rejection
        //    visual/semantic restoration, and request/accept/reject accounting.
        let hr_cfg = zui_components.SwitchConfig.controlled(
            zui_controls.TextSource.derived2(sig_high_refresh, sig_power_saver_lock, resolve_high_refresh_label),
            sig_high_refresh,
            act_settings_toggle_controlled_opt(),
        )
            .with_disabled(zui_controls.BoolSource.signal(sig_disabled_lock))
            .with_zss_rule("px-6 py-4 r-4 fs-13 lh-18 dis:bg-dis dis:tx-dis dis:bd-dis")
            .with_size(280.0, 28.0);
        let high_refresh_switch = zui_components.SwitchField.mount(
            tree~,
            graph^,
            panel_scope,
            group_body.node_id,
            hr_cfg,
        );
        let high_refresh_id = high_refresh_switch.node_id;

        // 4. Policy lock & Disabled lock controls inside `lock_row`
        let disabled_lock_id = zui_components.mount_button(
            tree~,
            graph^,
            panel_scope,
            lock_row.node_id,
            zui_controls.TextSource.derived1(sig_disabled_lock, resolve_disabled_lock_label),
            zui_controls.BoolSource.constant(false),
            "Sec px-8 py-4 fs-13 lh-18 dis:bg-dis dis:tx-dis dis:bd-dis",
            zui_controls.ZssBinding.static_params(zui_style.DynamicStyleParams.with_size(120.0, 30.0)),
            act_settings_toggle_disabled_lock(),
        );
        let power_lock_id = zui_components.mount_button(
            tree~,
            graph^,
            panel_scope,
            lock_row.node_id,
            zui_controls.TextSource.derived1(sig_power_saver_lock, resolve_power_lock_label),
            zui_controls.BoolSource.constant(false),
            "Sec px-8 py-4 fs-13 lh-18 dis:bg-dis dis:tx-dis dis:bd-dis",
            zui_controls.ZssBinding.static_params(zui_style.DynamicStyleParams.with_size(144.0, 30.0)),
            act_settings_toggle_power_lock(),
        );

        // 5. Continuous drag slider bar ("UI 缩放/面板宽度") mounted inside `slider_track`:
        //    ONE static ZSS rule + reactive `sig_slider_width` -> ZERO ZSS re-parse during drag!
        let slider_bar_id = zui_controls.declare_bound_text(
            tree~,
            graph^,
            panel_scope,
            slider_track.node_id,
            zui_controls.TextSource.constant("UI 缩放/面板宽度"),
            "bg-main dk:tx-ink tx-back px-8 py-4 r-4 fs-12 lh-16",
            zui_controls.ZssBinding.with_size_sigs(
                zui_style.DynamicStyleParams.with_size(200.0, 24.0),
                sig_slider_width,
                zui_core.SigHandle.invalid(),
            ),
        );

        // 6. W3 Real Editable CJK Text Fields ("显示名称" + "配置备注") backed by `zui_host.TextSession`!
        let display_name_id = zui_controls.declare_bound_text_input(
            tree~,
            graph^,
            panel_scope,
            group_body.node_id,
            zui_controls.TextSource.from_str_sig(sig_display_name),
            zui_controls.TextSource.constant("显示名称"),
            "输入显示名称（支持中文IME）",
            zui_controls.BoolSource.signal(sig_disabled_lock),
            "Ctl px-8 py-4 fs-13 lh-18 dis:bg-dis dis:tx-dis dis:bd-dis",
            zui_controls.ZssBinding.static_params(zui_style.DynamicStyleParams.with_size(280.0, 30.0)),
            act_settings_edit_display_name(),
        );
        let notes_id = zui_controls.declare_bound_text_input(
            tree~,
            graph^,
            panel_scope,
            group_body.node_id,
            zui_controls.TextSource.from_str_sig(sig_notes_text),
            zui_controls.TextSource.constant("配置备注"),
            "输入配置备注",
            zui_controls.BoolSource.signal(sig_disabled_lock),
            "Ctl px-8 py-4 fs-13 lh-18 dis:bg-dis dis:tx-dis dis:bd-dis",
            zui_controls.ZssBinding.static_params(zui_style.DynamicStyleParams.with_size(280.0, 28.0)),
            act_settings_edit_notes(),
        );

        // 7. Save & Undo buttons + Status text via `zui_components.mount_button` / `mount_text`
        let save_btn_id = zui_components.mount_button(
            tree~,
            graph^,
            panel_scope,
            footer_row.node_id,
            zui_controls.TextSource.constant("保存设置"),
            zui_controls.BoolSource.constant(false),
            "Act px-10 py-6 fs-13 lh-18 dis:bg-dis dis:tx-dis dis:bd-dis",
            zui_controls.ZssBinding.static_params(zui_style.DynamicStyleParams.with_size(96.0, 32.0)),
            act_settings_save(),
        );
        let undo_btn_id = zui_components.mount_button(
            tree~,
            graph^,
            panel_scope,
            footer_row.node_id,
            zui_controls.TextSource.constant("撤销"),
            zui_controls.BoolSource.constant(false),
            "Sec px-10 py-6 fs-13 lh-18 dis:bg-dis dis:tx-dis dis:bd-dis",
            zui_controls.ZssBinding.static_params(zui_style.DynamicStyleParams.with_size(76.0, 32.0)),
            act_settings_undo(),
        );
        let status_id = zui_components.mount_text(
            tree~,
            graph^,
            panel_scope,
            footer_row.node_id,
            zui_controls.TextSource.from_str_sig(sig_status_text),
            "tx-mut fs-12 lh-16",
            zui_style.DynamicStyleParams.with_size(260.0, 24.0),
        );

        let inactive_sess = zui_host.TextSession.open(
            zui_abi.SessionId.invalid(),
            zui_abi.BindingId.invalid(),
            "",
            1u64,
            false,
        );

        return SettingsWorkbench {
            root_id: root_id,
            core_root: core_root,
            panel_scope: panel_scope,
            graph: graph,
            history: zui_core.CmdHistory.new(0u64, 64),
            sig_dark_theme: sig_dark_theme,
            sig_compact_mode: sig_compact_mode,
            sig_high_refresh: sig_high_refresh,
            sig_disabled_lock: sig_disabled_lock,
            sig_power_saver_lock: sig_power_saver_lock,
            sig_group_expanded: sig_group_expanded,
            sig_slider_width: sig_slider_width,
            sig_theme_bg_rgba: sig_theme_bg_rgba,
            sig_status_text: sig_status_text,
            sig_display_name: sig_display_name,
            sig_notes_text: sig_notes_text,
            sig_saved_dark_theme: sig_saved_dark_theme,
            sig_saved_high_refresh: sig_saved_high_refresh,
            sig_saved_slider_width_i64: sig_saved_slider_width_i64,
            sig_saved_display_name: sig_saved_display_name,
            sig_saved_notes_text: sig_saved_notes_text,
            tree: tree,
            focus: zui_controls.FocusManager.new(),
            router: zui_controls.ActionRouter.new(),
            arena: zui_controls.GestureArena.new(),
            styles: zui_style.StyleRegistry.new(),
            themes: zui_style.ThemeRegistry.new(),
            fonts: fonts,
            unicode: zui_text.UnicodeProvider.builtin(),
            raster_cache: zui_text.GlyphRasterCache.new(1048576),
            a11y_tree: zui_host.SemanticsTree.new(root_id),
            text_session: inactive_sess,
            ime_focused_node_id: 0u64,
            next_session_gen: 1u64,
            ime_commit_count: 0u64,
            stale_ime_rejections: 0u64,
            last_env: zui_abi.LayoutEnv.desktop(560.0, 420.0, 1.0, 1u64),
            slider_dragging: false,
            slider_drag_key: zui_controls.PointerKey { device_id: 0u64, pointer_id: 0u64, seq_gen: 0u64 },
            slider_drag_origin_x: 0.0,
            high_refresh_switch: high_refresh_switch,
            settings_search: settings_search,
            root_node_id: root_el.node_id,
            group_body_node_id: group_body.node_id,
            group_toggle_node_id: group_toggle_id,
            theme_btn_node_id: theme_btn_id,
            high_refresh_switch_node_id: high_refresh_id,
            disabled_lock_btn_node_id: disabled_lock_id,
            power_lock_btn_node_id: power_lock_id,
            slider_track_node_id: slider_track.node_id,
            slider_bar_node_id: slider_bar_id,
            display_name_input_node_id: display_name_id,
            notes_input_node_id: notes_id,
            save_btn_node_id: save_btn_id,
            undo_btn_node_id: undo_btn_id,
            status_node_id: status_id,
            tree_rebuilds: 1u64,
            layout_runs: 0u64,
            paint_runs: 0u64,
            zss_reparses: 0u64,
            save_count: 0u64,
            undo_count: 0u64,
            redo_count: 0u64,
            validation_rejections: 0u64,
            action_invocations: 0u64,
            last_sync_bindings_scanned: 0,
            last_sync_dirty_signals: 0,
            last_sync_total_bindings: 0,
            last_sync_buckets_scanned: 0,
            last_sync_used_incremental: false,
            pending_layout: true,
            dirty_paint: true,
            pending_text_relayout_ids: Vec.new(),
            mounted: true,
            unmounted: false,
        };
    }

    pub fn is_dark_theme(self^) -> bool {
        return self.graph.get_bool(self.sig_dark_theme) match { .ok(v) => v, .err(_) => true };
    }

    pub fn is_high_refresh_enabled(self^) -> bool {
        return self.high_refresh_switch.is_checked(self.graph^);
    }

    pub fn is_disabled_locked(self^) -> bool {
        return self.graph.get_bool(self.sig_disabled_lock) match { .ok(v) => v, .err(_) => false };
    }

    pub fn is_group_expanded(self^) -> bool {
        return self.graph.get_bool(self.sig_group_expanded) match { .ok(v) => v, .err(_) => true };
    }

    pub fn slider_width_px(self^) -> f64 {
        return self.graph.get_f64(self.sig_slider_width) match { .ok(v) => v, .err(_) => 200.0 };
    }

    pub fn display_name_text(self^) -> string.String {
        return self.graph.get_str(self.sig_display_name) match {
            .ok(s) => s,
            .err(_) => str_from_bytes(""),
        };
    }

    pub fn notes_text(self^) -> string.String {
        return self.graph.get_str(self.sig_notes_text) match {
            .ok(s) => s,
            .err(_) => str_from_bytes(""),
        };
    }

    pub fn search_query_bytes(self^) -> [u8]^ {
        return self.settings_search.value_bytes();
    }

    pub fn matches_search_filter(self^, item_label: [u8]^) -> bool {
        return bytes_contains_ci(item_label, self.settings_search.value_bytes());
    }

    pub fn filtered_match_count(self^) -> i64 {
        var count: i64 = 0;
        if self.matches_search_filter("切换深色/浅色 Theme") { count += 1; }
        if self.matches_search_filter("启用高刷新帧限 120Hz 60Hz Refresh") { count += 1; }
        if self.matches_search_filter("UI 缩放/面板宽度 Slider Scale") { count += 1; }
        if self.matches_search_filter("显示名称 Display Name") { count += 1; }
        if self.matches_search_filter("配置备注 Notes") { count += 1; }
        return count;
    }

    fn on_search_query_changed(self~, cleared: bool) {
        let msg = if cleared || self.settings_search.value_bytes().len() == 0 {
            "已清空设置筛选"
        } else {
            "已按关键字筛选设置项"
        };
        let _ = self.graph.set_str(self.sig_status_text, str_from_bytes(msg));
    }

    fn finish_search_change(self~, sc: zui_components.SearchChange) -> zui_components.SearchChange {
        if !sc.handled {
            return sc;
        }
        if sc.value_changed {
            self.on_search_query_changed(sc.cleared);
            self.sync_bindings_after_action();
        }
        if self.tree.layout_dirty {
            self.pending_layout = true;
        }
        if sc.needs_redraw {
            self.dirty_paint = true;
        }
        let _ = zui_controls.sync_semantics_live(self.tree^, self.a11y_tree~);
        return sc;
    }

    pub fn handle_search_text_input(self~, utf8_bytes: [u8]^, ts_ns: u64) -> zui_components.SearchChange {
        if !self.mounted || self.unmounted {
            return zui_components.SearchChange.ignored();
        }
        let sc = self.settings_search.handle_text_input(self.tree~, utf8_bytes, ts_ns);
        return self.finish_search_change(sc);
    }

    pub fn handle_search_ime_preedit(self~, preedit_utf8: [u8]^, cursor_byte: i64) -> zui_components.SearchChange {
        if !self.mounted || self.unmounted {
            return zui_components.SearchChange.ignored();
        }
        let sc = self.settings_search.handle_ime_preedit(self.tree~, preedit_utf8, cursor_byte);
        return self.finish_search_change(sc);
    }

    pub fn handle_search_ime_commit(self~, commit_utf8: [u8]^, ts_ns: u64) -> zui_components.SearchChange {
        if !self.mounted || self.unmounted {
            return zui_components.SearchChange.ignored();
        }
        let sc = self.settings_search.handle_ime_commit(self.tree~, commit_utf8, ts_ns);
        return self.finish_search_change(sc);
    }

    pub fn handle_search_ime_cancel(self~) -> zui_components.SearchChange {
        if !self.mounted || self.unmounted {
            return zui_components.SearchChange.ignored();
        }
        let sc = self.settings_search.handle_ime_cancel(self.tree~);
        return self.finish_search_change(sc);
    }

    pub fn clear_search(self~, ts_ns: u64) -> zui_components.SearchChange {
        if !self.mounted || self.unmounted {
            return zui_components.SearchChange.ignored();
        }
        let sc = self.settings_search.clear(self.tree~, ts_ns);
        return self.finish_search_change(sc);
    }

    fn is_text_input_node(self^, node_id: u64) -> bool {
        return node_id == self.display_name_input_node_id || node_id == self.notes_input_node_id;
    }

    fn signal_for_text_input(self^, node_id: u64) -> zui_core.SigHandle {
        if node_id == self.display_name_input_node_id { return self.sig_display_name; }
        if node_id == self.notes_input_node_id { return self.sig_notes_text; }
        return zui_core.SigHandle.invalid();
    }

    fn record_sync_report(self~, rep: zui_controls.BindingSyncReport^) {
        self.last_sync_bindings_scanned = rep.bindings_scanned;
        self.last_sync_dirty_signals = rep.dirty_signals_count;
        self.last_sync_total_bindings = rep.total_registered_bindings;
        self.last_sync_buckets_scanned = rep.buckets_scanned;
        self.last_sync_used_incremental = rep.used_incremental_dirty_path;
    }

    fn ensure_layout_ready(self~, env: zui_abi.LayoutEnv^) {
        if self.pending_layout || self.tree.layout_dirty || !self.tree.style_registry_stamp_matches(self.styles^) {
            let _ = self.sync_state(env, true);
        }
    }

    // Lightweight post-action incremental sync (runs IMMEDIATELY after any state-mutating action,
    // BEFORE the next event in the same input batch, WITHOUT forcing a full paint or tree rebuild!).
    fn sync_bindings_after_action(self~) {
        if !self.mounted || self.unmounted { return; }
        let want_tid: u64 = if self.is_dark_theme() { 1u64 } else { 2u64 };
        let _ = self.themes.set_active_by_id(want_tid);
        let active_theme = self.themes.effective_theme(zui_abi.HighContrast.Standard);

        let rep = zui_controls.sync_bindings_post_action(
            self.tree~,
            self.focus~,
            self.graph^,
            self.sig_dark_theme,
            active_theme^,
            self.a11y_tree~,
        );
        self.record_sync_report(rep^);
        let tc = rep.text_changed_node_ids.as_slice();
        var ti: i64 = 0;
        while ti < tc.len() {
            self.tree.queue_text_relayout(tc[ti]);
            ti += 1;
        }
        if rep.layout_updates > 0 || rep.needs_layout {
            self.tree.mark_layout_dirty();
        }
        self.pending_layout = self.tree.layout_dirty;
        if rep.needs_paint || rep.paint_only_updates > 0 {
            self.dirty_paint = true;
        }
    }

    pub fn set_power_saver_lock(self~, locked: bool) {
        if !self.mounted || self.unmounted { return; }
        let _ = self.graph.set_bool(self.sig_power_saver_lock, locked);
        self.dirty_paint = true;
        self.sync_bindings_after_action();
    }

    // Continuous drag update on slider bar: mutates ONLY typed f64 signal (`sig_slider_width`),
    // preserves `pending_layout = true` until flushed before DrawList / hit-test,
    // ZERO ZSS string concatenation, ZERO ZSS re-parse, ZERO tree rebuild!
    // Strictly rejected after `unmount_panel()`!
    pub fn drag_scale_to(self~, width_px: f64, env: zui_abi.LayoutEnv^) -> zui_controls.BindingSyncReport {
        if !self.mounted || self.unmounted {
            return zui_controls.BindingSyncReport.empty();
        }
        let clamped = zui_abi.f64_clamp(width_px, 120.0, 360.0);
        let prev_w = self.slider_width_px();
        let _ = self.graph.set_f64(self.sig_slider_width, clamped);
        self.action_invocations += 1u64;
        let rep = self.sync_state(env, false);
        if rep.layout_updates > 0 || rep.needs_layout || zui_abi.f64_abs(clamped - prev_w) > 1.0e-6 {
            self.tree.mark_layout_dirty();
        }
        self.pending_layout = self.tree.layout_dirty;
        return rep;
    }

    pub fn try_drag_scale_to(self~, width_px: f64, env: zui_abi.LayoutEnv^) -> bool {
        if !self.mounted || self.unmounted {
            return false;
        }
        let _ = self.drag_scale_to(width_px, env);
        return true;
    }

    // ========================================================================
    // W3 CJK Editable Field (`zui_host.TextSession`) + HiDPI Caret Geometry
    // ========================================================================

    pub fn is_editable_field_active(self^, node_id: u64) -> bool {
        if !self.mounted || self.unmounted || !self.is_text_input_node(node_id) {
            return false;
        }
        if !self.is_group_expanded() || self.is_disabled_locked() {
            return false;
        }
        let idx = self.tree.find_index_by_node_id(node_id);
        if idx < 0 {
            return false;
        }
        let n = self.tree.nodes.as_slice()[idx]^;
        if !n.mounted || n.hidden || n.disabled {
            return false;
        }
        if self.tree.is_effectively_hidden(idx) || self.tree.is_effectively_disabled(idx) {
            return false;
        }
        return true;
    }

    pub fn capture_snapshot(self^) -> SettingsSnapshot {
        let dn = self.display_name_text();
        let nt = self.notes_text();
        let dn_bytes = string.as_bytes(dn^);
        let nt_bytes = string.as_bytes(nt^);
        var dn_vec: Vec<u8> = Vec.new();
        var i: i64 = 0;
        while i < dn_bytes.len() {
            dn_vec.push(dn_bytes[i]);
            i += 1;
        }
        var nt_vec: Vec<u8> = Vec.new();
        var j: i64 = 0;
        while j < nt_bytes.len() {
            nt_vec.push(nt_bytes[j]);
            j += 1;
        }
        return SettingsSnapshot {
            dark_theme: self.is_dark_theme(),
            high_refresh: self.is_high_refresh_enabled(),
            slider_width: self.slider_width_px(),
            display_name: dn_vec,
            notes: nt_vec,
        };
    }

    fn open_ime_session_for_node(self~, node_id: u64, env: zui_abi.LayoutEnv^) -> zui_abi.SessionId {
        self.last_env = clone_layout_env(env);
        if !self.is_editable_field_active(node_id) {
            return zui_abi.SessionId.invalid();
        }
        let idx = self.tree.find_index_by_node_id(node_id);
        if idx < 0 {
            return zui_abi.SessionId.invalid();
        }
        let binding = self.tree.nodes.as_slice()[idx].binding;
        let sig = self.signal_for_text_input(node_id);
        let cur_str = self.graph.get_str(sig) match {
            .ok(s) => s,
            .err(_) => str_from_bytes(""),
        };
        let gen = self.next_session_gen;
        self.next_session_gen += 1u64;
        let slot_u32: u32 = if node_id == self.display_name_input_node_id { 1u32 } else { 2u32 };
        let sid = zui_abi.SessionId.new(self.root_id, zui_abi.HostViewId.new(1u64, 1u64), slot_u32, gen);
        self.text_session = zui_host.TextSession.open(
            sid,
            binding,
            string.as_bytes(cur_str^),
            1u64,
            false,
        );
        self.ime_focused_node_id = node_id;
        let _ = self.sync_caret_rect(env);
        return sid;
    }

    fn revoke_active_ime_session(self~) {
        if self.ime_focused_node_id != 0u64 {
            // Restore committed text display (drop unconfirmed preedit on focus leave / hide / disable!)
            let old_nid = self.ime_focused_node_id;
            let sig = self.signal_for_text_input(old_nid);
            let committed = self.graph.get_str(sig) match {
                .ok(s) => s,
                .err(_) => str_from_bytes(""),
            };
            let _ = self.tree.set_node_text(old_nid, string.as_bytes(committed^));
            let clen = string.byte_len(committed^);
            self.tree.set_node_selection(old_nid, clen, clen);
            self.tree.queue_text_relayout(old_nid);
        }
        self.text_session.revoke();
        self.text_session.preedit = string.empty();
        self.text_session.preedit_active = false;
        self.text_session.preedit_cursor_byte = 0;
        self.next_session_gen += 1u64;
        self.ime_focused_node_id = 0u64;
    }

    // Centralized post-action / post-focus calibration:
    // Invoked after EVERY pointer event, keyboard event (including TabNext/TabPrev),
    // semantics action, and state-mutating action so `focus` and `text_session` NEVER diverge!
    fn reconcile_focus_and_text_session_with_env(self~, env: zui_abi.LayoutEnv^) {
        self.last_env = clone_layout_env(env);
        if !self.mounted || self.unmounted {
            if self.ime_focused_node_id != 0u64 || self.text_session.active {
                self.revoke_active_ime_session();
            }
            if self.focus.focused_node_id != 0u64 {
                self.focus.clear_focus(self.tree~);
            }
            let _ = zui_controls.sync_semantics_live(self.tree^, self.a11y_tree~);
            return;
        }

        var changed = false;
        // 1. Drop focus if the currently focused node became hidden, disabled, or unmounted.
        if self.focus.focused_node_id != 0u64 {
            let fidx = self.tree.find_index_by_node_id(self.focus.focused_node_id);
            if fidx < 0 || !self.focus.can_focus(self.tree^, fidx) {
                self.focus.clear_focus(self.tree~);
                changed = true;
            }
        }

        // 2. Align `text_session` strictly with whether `focused_node_id` is an eligible editable field!
        let focused_nid = self.focus.focused_node_id;
        if self.is_editable_field_active(focused_nid) {
            if !self.text_session.active || self.ime_focused_node_id != focused_nid {
                if self.ime_focused_node_id != 0u64 || self.text_session.active {
                    self.revoke_active_ime_session();
                }
                let _ = self.open_ime_session_for_node(focused_nid, env);
                changed = true;
            }
        } else {
            if self.ime_focused_node_id != 0u64 || self.text_session.active {
                self.revoke_active_ime_session();
                changed = true;
            }
        }

        // 3. Cancel any active IME preedit on `settings_search` if focus moved away or disabled lock engaged.
        if (!self.settings_search.is_focused(self.focus^) || self.is_disabled_locked())
            && self.settings_search.has_preedit()
        {
            self.settings_search.on_focus_lost(self.tree~);
            changed = true;
        }

        if changed {
            self.dirty_paint = true;
            let _ = zui_controls.sync_semantics_live(self.tree^, self.a11y_tree~);
        }
    }

    pub fn reconcile_focus_and_text_session(self~) {
        let env_copy = clone_layout_env(self.last_env^);
        self.reconcile_focus_and_text_session_with_env(env_copy^);
    }

    pub fn focus_node_with_ime(self~, node_id: u64, env: zui_abi.LayoutEnv^) -> zui_abi.SessionId {
        self.last_env = clone_layout_env(env);
        if !self.mounted || self.unmounted {
            return zui_abi.SessionId.invalid();
        }
        self.ensure_layout_ready(env);
        let ok = self.focus.focus_node(self.tree~, node_id);
        self.reconcile_focus_and_text_session_with_env(env);
        let _ = zui_controls.sync_semantics_live(self.tree^, self.a11y_tree~);
        if !ok {
            return zui_abi.SessionId.invalid();
        }
        self.dirty_paint = true;
        if self.text_session.active && self.ime_focused_node_id == node_id {
            return self.text_session.session;
        }
        return zui_abi.SessionId.invalid();
    }

    // Recompute logical caret rect for the focused editable field and publish it to `text_session`
    // tagged with `env.rev` (matches physical layout/hit rect when scaled by `env.scale` at 1.0x & 1.5x!).
    pub fn sync_caret_rect(self~, env: zui_abi.LayoutEnv^) -> zui_abi.RectF {
        self.last_env = clone_layout_env(env);
        if !self.mounted || self.unmounted || self.ime_focused_node_id == 0u64
            || !self.is_editable_field_active(self.ime_focused_node_id)
        {
            return zui_abi.RectF.zero();
        }
        self.ensure_layout_ready(env);
        let nid = self.ime_focused_node_id;
        let _ = zui_controls.relayout_node_paragraph(self.tree~, nid, env, self.fonts~, self.unicode^);
        let idx = self.tree.find_index_by_node_id(nid);
        if idx < 0 {
            return zui_abi.RectF.zero();
        }
        var cr = self.tree.nodes.as_slice()[idx].caret_rect;
        if !self.tree.nodes.as_slice()[idx].has_caret || cr.is_empty() {
            let nr = self.tree.nodes.as_slice()[idx].rect;
            let rs = self.tree.nodes.as_slice()[idx].resolved_style;
            cr = zui_abi.RectF.new(
                nr.x + rs.padding.left + rs.border_width,
                nr.y + rs.padding.top + rs.border_width,
                2.0,
                zui_abi.f64_max(14.0, rs.line_height),
            );
            self.tree.nodes.as_mut_slice()[idx].caret_rect = cr;
            self.tree.nodes.as_mut_slice()[idx].has_caret = true;
        }
        self.text_session.update_caret_geometry(cr, env.rev);
        return cr;
    }

    pub fn query_caret_geometry(self^, caller: zui_abi.SessionId, env: zui_abi.LayoutEnv^) -> zui_host.CaretGeometryResult {
        return self.text_session.query_caret_geometry(caller, env.rev);
    }

    pub fn query_caret_geometry_physical(self^, caller: zui_abi.SessionId, env: zui_abi.LayoutEnv^) -> zui_host.CaretGeometryResult {
        var res = self.text_session.query_caret_geometry(caller, env.rev);
        let is_valid = res.status match { zui_host.GeometryStatus.Valid => true, _ => false };
        if is_valid {
            let sc = if env.scale > 0.0 { env.scale } else { 1.0 };
            res.rect = zui_abi.RectF.new(
                res.rect.x * sc,
                res.rect.y * sc,
                res.rect.w * sc,
                res.rect.h * sc,
            );
        }
        return res;
    }

    pub fn on_preedit_update(
        self~,
        caller: zui_abi.SessionId,
        req_seq: u64,
        preedit_utf8: [u8]^,
        cursor_byte: i64,
        env: zui_abi.LayoutEnv^,
    ) -> zui_host.EditStatus {
        self.last_env = clone_layout_env(env);
        // Defense-in-depth: target editable field MUST be mounted, visible/expanded, enabled, and have an active session!
        if !self.mounted || self.unmounted
            || !self.text_session.active
            || !self.is_editable_field_active(self.ime_focused_node_id)
        {
            if self.ime_focused_node_id != 0u64 || self.text_session.active {
                self.revoke_active_ime_session();
                let _ = zui_controls.sync_semantics_live(self.tree^, self.a11y_tree~);
            }
            self.stale_ime_rejections += 1u64;
            return zui_host.EditStatus.SessionRevoked;
        }
        let st = self.text_session.set_preedit(caller, self.text_session.doc_rev, req_seq, preedit_utf8, cursor_byte);
        if !edit_status_is_accepted(st) {
            self.stale_ime_rejections += 1u64;
            return st;
        }
        let nid = self.ime_focused_node_id;
        if nid != 0u64 {
            let disp = compose_preedit_display(self.text_session^);
            let _ = self.tree.set_node_text(nid, disp.as_slice());
            let caret_b = self.text_session.preedit_replace_start + self.text_session.preedit_cursor_byte;
            self.tree.set_node_selection(nid, caret_b, caret_b);
            let _ = self.sync_caret_rect(env);
            let _ = zui_controls.sync_semantics_live(self.tree^, self.a11y_tree~);
            self.dirty_paint = true;
        }
        return st;
    }

    pub fn on_commit(
        self~,
        caller: zui_abi.SessionId,
        req_seq: u64,
        committed_utf8: [u8]^,
        env: zui_abi.LayoutEnv^,
    ) -> zui_host.EditStatus {
        self.last_env = clone_layout_env(env);
        // Defense-in-depth: reject late/stale commits whenever hidden, collapsed, disabled, unmounted, or revoked!
        if !self.mounted || self.unmounted
            || !self.text_session.active
            || !self.is_editable_field_active(self.ime_focused_node_id)
        {
            if self.ime_focused_node_id != 0u64 || self.text_session.active {
                self.revoke_active_ime_session();
                let _ = zui_controls.sync_semantics_live(self.tree^, self.a11y_tree~);
            }
            self.stale_ime_rejections += 1u64;
            return zui_host.EditStatus.SessionRevoked;
        }
        let st = self.text_session.commit_preedit(caller, self.text_session.doc_rev, req_seq, committed_utf8);
        if !edit_status_is_accepted(st) {
            self.stale_ime_rejections += 1u64;
            return st;
        }
        let nid = self.ime_focused_node_id;
        let sig = self.signal_for_text_input(nid);
        if sig.is_valid() {
            let committed_copy = str_from_bytes(self.text_session.committed_bytes());
            let sig_changed = self.graph.set_str(sig, committed_copy) match { .ok(b) => b, .err(_) => false };
            self.ime_commit_count += 1u64;
            if sig_changed {
                // Automatic dirty-signal sync updates node text, selection, and live SemanticsTree!
                self.sync_bindings_after_action();
            } else {
                // Empty commit canceling preedit without changing committed signal value
                let _ = self.tree.set_node_text(nid, self.text_session.committed_bytes());
                let _ = zui_controls.sync_semantics_live(self.tree^, self.a11y_tree~);
            }
            self.tree.set_node_selection(nid, self.text_session.sel_anchor_byte, self.text_session.sel_active_byte);
            let _ = self.sync_caret_rect(env);
            self.dirty_paint = true;
        }
        return st;
    }

    // Commit ALL 5 settings fields (`dark_theme`, `high_refresh`, `slider_width`, `display_name`, `notes`)
    // via `zui_core.CmdHistory` atomic transaction!
    fn commit_save_tx(self~, timestamp_ns: u64) -> bool {
        let cur_dark = self.is_dark_theme();
        let cur_hr = self.is_high_refresh_enabled();
        let cur_w = i64(zui_abi.f64_round(self.slider_width_px()));
        let cur_dn = self.display_name_text();
        let cur_notes = self.notes_text();

        let prev_dark = self.graph.get_sig_val(self.sig_saved_dark_theme) match {
            .ok(v) => v,
            .err(_) => zui_core.SigVal.Bool(true),
        };
        let prev_hr = self.graph.get_sig_val(self.sig_saved_high_refresh) match {
            .ok(v) => v,
            .err(_) => zui_core.SigVal.Bool(false),
        };
        let prev_w = self.graph.get_sig_val(self.sig_saved_slider_width_i64) match {
            .ok(v) => v,
            .err(_) => zui_core.SigVal.I64(200),
        };
        let prev_dn = self.graph.get_sig_val(self.sig_saved_display_name) match {
            .ok(v) => v,
            .err(_) => zui_core.SigVal.Str(str_from_bytes("")),
        };
        let prev_notes = self.graph.get_sig_val(self.sig_saved_notes_text) match {
            .ok(v) => v,
            .err(_) => zui_core.SigVal.Str(str_from_bytes("")),
        };

        var deltas: Vec<zui_core.CmdDelta> = Vec.new();
        deltas.push(zui_core.CmdDelta {
            sig: self.sig_saved_dark_theme,
            before: prev_dark,
            after: zui_core.SigVal.Bool(cur_dark),
        });
        deltas.push(zui_core.CmdDelta {
            sig: self.sig_saved_high_refresh,
            before: prev_hr,
            after: zui_core.SigVal.Bool(cur_hr),
        });
        deltas.push(zui_core.CmdDelta {
            sig: self.sig_saved_slider_width_i64,
            before: prev_w,
            after: zui_core.SigVal.I64(cur_w),
        });
        deltas.push(zui_core.CmdDelta {
            sig: self.sig_saved_display_name,
            before: prev_dn,
            after: zui_core.SigVal.Str(cur_dn),
        });
        deltas.push(zui_core.CmdDelta {
            sig: self.sig_saved_notes_text,
            before: prev_notes,
            after: zui_core.SigVal.Str(cur_notes),
        });

        self.history.execute_deltas(self.graph~, deltas, 0u64, timestamp_ns) match {
            .ok(_) => {
                self.save_count += 1u64;
                let _ = self.graph.set_str(self.sig_status_text, str_from_bytes("设置已通过事务保存"));
                self.dirty_paint = true;
                return true;
            }
            .err(_) => { return false; }
        };
    }

    // Shared coalesced snapshot application for Undo / Redo:
    // Writes all 5 fields + status inside a single `ReactiveGraph` batch (equality cutoff emits ONLY
    // signals that actually changed!) and lets `sync_bindings_after_action` automatically mirror
    // `ControlTree` text/selection/checked/style + `SemanticsTree` with ZERO manual node mirroring!
    fn apply_saved_signals_from_history(self~, status_msg: [u8]^) {
        let prev_ime_node = self.ime_focused_node_id;
        let had_ime = prev_ime_node != 0u64 || self.text_session.active;
        if had_ime && self.text_session.preedit_active {
            // Clear any unconfirmed preedit display even if the restored committed text equals prior committed value.
            self.revoke_active_ime_session();
        }

        let saved_dark = self.graph.get_bool(self.sig_saved_dark_theme) match { .ok(v) => v, .err(_) => true };
        let saved_hr = self.graph.get_bool(self.sig_saved_high_refresh) match { .ok(v) => v, .err(_) => false };
        let saved_w = self.graph.get_i64(self.sig_saved_slider_width_i64) match { .ok(v) => v, .err(_) => 200 };
        let saved_dn = self.graph.get_str(self.sig_saved_display_name) match {
            .ok(s) => s,
            .err(_) => str_from_bytes(""),
        };
        let saved_notes = self.graph.get_str(self.sig_saved_notes_text) match {
            .ok(s) => s,
            .err(_) => str_from_bytes(""),
        };

        let _ = self.graph.begin_batch();
        let _ = self.graph.set_bool(self.sig_dark_theme, saved_dark);
        self.high_refresh_switch.set_external_checked(self.graph~, saved_hr);
        let _ = self.graph.set_f64(self.sig_slider_width, f64(saved_w));
        let _ = self.graph.set_str(self.sig_display_name, saved_dn);
        let _ = self.graph.set_str(self.sig_notes_text, saved_notes);
        let _ = self.graph.set_str(self.sig_status_text, str_from_bytes(status_msg));
        let _ = self.graph.end_batch();

        // Single canonical automatic dirty-signal sync updates ONLY reverted bindings (0 manual node writes!).
        self.sync_bindings_after_action();

        // Reset any active TextSession editing baseline to the restored text.
        if had_ime {
            if prev_ime_node != 0u64 && self.is_editable_field_active(prev_ime_node) {
                let env_copy = clone_layout_env(self.last_env^);
                let _ = self.open_ime_session_for_node(prev_ime_node, env_copy^);
            } else {
                self.revoke_active_ime_session();
            }
        }
        self.dirty_paint = true;
    }

    // Atomically restore ALL 5 fields via `zui_core.CmdHistory.undo` and automatic dirty-signal sync!
    pub fn perform_undo(self~) -> bool {
        self.history.undo(self.graph~) match {
            .ok(_) => {
                self.undo_count += 1u64;
                self.apply_saved_signals_from_history("已撤销至上一事务快照");
                return true;
            }
            .err(_) => {
                let _ = self.graph.set_str(self.sig_status_text, str_from_bytes("无可撤销的设置记录"));
                self.sync_bindings_after_action();
                self.dirty_paint = true;
                return false;
            }
        };
    }

    // Atomically reapply ALL 5 fields via `zui_core.CmdHistory.redo` and automatic dirty-signal sync!
    pub fn perform_redo(self~) -> bool {
        self.history.redo(self.graph~) match {
            .ok(_) => {
                self.redo_count += 1u64;
                self.apply_saved_signals_from_history("已重做至下一事务快照");
                return true;
            }
            .err(_) => {
                let _ = self.graph.set_str(self.sig_status_text, str_from_bytes("无可重做的设置记录"));
                self.sync_bindings_after_action();
                self.dirty_paint = true;
                return false;
            }
        };
    }

    // Unified business action dispatcher shared by mouse, keyboard, and a11y!
    // Coalesces each action's signal mutations in `ReactiveGraph` and executes ONE canonical
    // automatic dirty-signal sync + focus/IME reconciliation BEFORE returning!
    pub fn apply_dispatched_action(
        self~,
        act: zui_controls.DispatchedAction,
        timestamp_ns: u64,
    ) -> SettingsActionResult {
        var res = SettingsActionResult.none();
        if !self.mounted || self.unmounted || !zui_controls.action_status_is_ok(act.status) {
            return res;
        }
        res.handled = true;
        res.action_id = act.action_id;
        self.action_invocations += 1u64;
        var already_synced = false;

        if act.action_id == act_settings_toggle_theme() {
            let next_dark = !self.is_dark_theme();
            let _ = self.graph.set_bool(self.sig_dark_theme, next_dark);
        } else if act.action_id == act_settings_toggle_controlled_opt() {
            let power_locked = self.graph.get_bool(self.sig_power_saver_lock) match { .ok(v) => v, .err(_) => false };
            let _ = self.graph.begin_batch();
            let sw_res = self.high_refresh_switch.request_toggle(self.tree~, self.graph~, !power_locked);
            if !sw_res.requested {
                let _ = self.graph.end_batch();
                res.handled = false;
                return res;
            }
            if sw_res.rejected {
                self.validation_rejections += 1u64;
                let _ = self.graph.set_str(
                    self.sig_status_text,
                    str_from_bytes("校验拒绝：电源省电锁开启，禁止启用高刷新帧限"),
                );
                res.rejected_by_policy = true;
            } else if sw_res.accepted {
                let msg = if sw_res.current_checked { "已启用高刷新帧限" } else { "已恢复标准刷新率" };
                let _ = self.graph.set_str(self.sig_status_text, str_from_bytes(msg));
            }
            let _ = self.graph.end_batch();
        } else if act.action_id == act_settings_toggle_disabled_lock() {
            let next_lock = !self.is_disabled_locked();
            let msg = if next_lock { "已开启禁用锁（dis: 样式生效）" } else { "已解除禁用锁" };
            let _ = self.graph.begin_batch();
            let _ = self.graph.set_bool(self.sig_disabled_lock, next_lock);
            let _ = self.graph.set_str(self.sig_status_text, str_from_bytes(msg));
            let _ = self.graph.end_batch();
        } else if act.action_id == act_settings_toggle_power_lock() {
            let cur = self.graph.get_bool(self.sig_power_saver_lock) match { .ok(v) => v, .err(_) => false };
            let _ = self.graph.set_bool(self.sig_power_saver_lock, !cur);
        } else if act.action_id == act_settings_expand_group() {
            let next_exp = !self.is_group_expanded();
            let _ = self.graph.set_bool(self.sig_group_expanded, next_exp);
            let _ = self.tree.set_node_expanded(self.group_toggle_node_id, next_exp);
            let _ = self.tree.set_node_hidden(self.group_body_node_id, !next_exp);
            self.pending_layout = self.tree.layout_dirty;
        } else if act.action_id == act_settings_save() {
            let _ = self.commit_save_tx(timestamp_ns);
        } else if act.action_id == act_settings_undo() {
            let _ = self.perform_undo();
            already_synced = true;
        } else if act.action_id == act_settings_redo() {
            let _ = self.perform_redo();
            already_synced = true;
        } else if act.action_id == act_settings_search_focus()
            || act.action_id == act_settings_search_clear()
        {
            let sc = self.settings_search.handle_action(self.tree~, act.action_id, timestamp_ns);
            if !sc.handled {
                res.handled = false;
                return res;
            }
            if sc.value_changed {
                self.on_search_query_changed(sc.cleared);
            }
            if self.tree.layout_dirty {
                self.pending_layout = true;
            }
        } else {
            res.handled = false;
            return res;
        }

        self.dirty_paint = true;
        if !already_synced {
            self.sync_bindings_after_action();
        }
        self.reconcile_focus_and_text_session();
        res.needs_redraw = true;
        return res;
    }

    pub fn handle_pointer_event(self~, pe: zui_abi.PointerEvent, env: zui_abi.LayoutEnv^) -> SettingsActionResult {
        self.last_env = clone_layout_env(env);
        if !self.mounted || self.unmounted { return SettingsActionResult.none(); }
        self.ensure_layout_ready(env);

        // Genuine PointerPhase.Down -> Move -> Up drag handling on the slider track/bar!
        let pkey = zui_controls.PointerKey.from_event(pe);
        let is_down = pe.phase match { zui_abi.PointerPhase.Down => true, _ => false };
        let is_move = pe.phase match { zui_abi.PointerPhase.Move => true, _ => false };
        let is_up = pe.phase match { zui_abi.PointerPhase.Up => true, _ => false };
        let is_cancel = pe.phase match { zui_abi.PointerPhase.Cancel => true, _ => false };

        if is_down {
            let hit = zui_controls.hit_test_tree(self.tree^, self.focus^, pe.pos);
            if hit >= 0 {
                let hnid = self.tree.nodes.as_slice()[hit].node_id;
                if (hnid == self.slider_track_node_id || hnid == self.slider_bar_node_id)
                    && !self.tree.is_effectively_disabled(hit)
                {
                    let tidx = self.tree.find_index_by_node_id(self.slider_track_node_id);
                    let origin_x = if tidx >= 0 {
                        self.tree.nodes.as_slice()[tidx].rect.x
                    } else {
                        self.tree.nodes.as_slice()[hit].rect.x
                    };
                    self.slider_dragging = true;
                    self.slider_drag_key = pkey;
                    self.slider_drag_origin_x = origin_x;
                    let target_w = pe.pos.x - origin_x;
                    let _ = self.drag_scale_to(target_w, env);
                    self.reconcile_focus_and_text_session_with_env(env);
                    return SettingsActionResult {
                        handled: true,
                        rejected_by_policy: false,
                        action_id: act_settings_drag_scale(),
                        needs_redraw: true,
                    };
                }
            }
        }
        if is_move && self.slider_dragging && self.slider_drag_key.eq(pkey) {
            let target_w = pe.pos.x - self.slider_drag_origin_x;
            let _ = self.drag_scale_to(target_w, env);
            self.reconcile_focus_and_text_session_with_env(env);
            return SettingsActionResult {
                handled: true,
                rejected_by_policy: false,
                action_id: act_settings_drag_scale(),
                needs_redraw: true,
            };
        }
        if (is_up || is_cancel) && self.slider_dragging && self.slider_drag_key.eq(pkey) {
            self.slider_dragging = false;
            if is_up {
                let target_w = pe.pos.x - self.slider_drag_origin_x;
                let _ = self.drag_scale_to(target_w, env);
            }
            self.reconcile_focus_and_text_session_with_env(env);
            return SettingsActionResult {
                handled: true,
                rejected_by_policy: false,
                action_id: act_settings_drag_scale(),
                needs_redraw: true,
            };
        }

        let pout = self.arena.process_pointer_event(self.tree~, self.focus~, self.router~, pe);
        var res = SettingsActionResult.none();
        if pout.activated {
            res = self.apply_dispatched_action(pout.action, pe.timestamp_ns);
        }
        self.reconcile_focus_and_text_session_with_env(env);
        return res;
    }

    pub fn handle_key_event(self~, ke: zui_abi.KeyEvent) -> SettingsActionResult {
        if !self.mounted || self.unmounted { return SettingsActionResult.none(); }
        let is_tab = ke.intent match {
            zui_abi.KeyIntent.TabNext => true,
            zui_abi.KeyIntent.TabPrev => true,
            _ => false,
        };
        if !is_tab && self.settings_search.is_focused(self.focus^) {
            let sc_raw = self.settings_search.handle_key_event(self.tree~, self.unicode^, ke);
            let sc = self.finish_search_change(sc_raw);
            if sc.handled {
                return SettingsActionResult {
                    handled: true,
                    rejected_by_policy: false,
                    action_id: if sc.cleared { act_settings_search_clear() } else { act_settings_search_focus() },
                    needs_redraw: sc.needs_redraw,
                };
            }
            return SettingsActionResult.none();
        }
        let prev_focus = self.focus.focused_node_id;
        let has_preedit = (self.text_session.active && self.text_session.preedit_active)
            || self.settings_search.has_preedit();
        let act = self.router.dispatch_key_event(self.tree~, self.focus~, ke, has_preedit);
        var res = self.apply_dispatched_action(act, ke.timestamp_ns);
        self.reconcile_focus_and_text_session();
        if self.focus.focused_node_id != prev_focus {
            self.dirty_paint = true;
            let _ = zui_controls.sync_semantics_live(self.tree^, self.a11y_tree~);
            if !res.handled {
                res.handled = true;
                res.needs_redraw = true;
            }
        }
        return res;
    }

    // ========================================================================
    // W3 Screen Reader (`zui_host.SemanticsTree`) Export & Action Invocation
    // ========================================================================

    pub fn sync_semantics_tree(self~, env: zui_abi.LayoutEnv^) -> zui_host.SemanticsUpdateSummary {
        self.last_env = clone_layout_env(env);
        self.ensure_layout_ready(env);
        return zui_controls.sync_semantics_live(self.tree^, self.a11y_tree~);
    }

    pub fn invoke_semantics_action(
        self~,
        req: zui_host.SemanticsActionRequest,
        set_value_utf8: [u8]^,
        env: zui_abi.LayoutEnv^,
        timestamp_ns: u64,
    ) -> SettingsActionResult {
        self.last_env = clone_layout_env(env);
        if !self.mounted || self.unmounted {
            return SettingsActionResult.none();
        }
        self.ensure_layout_ready(env);
        let act = self.router.dispatch_semantics_action(self.tree~, self.focus~, self.a11y_tree^, req);
        if !zui_controls.action_status_is_ok(act.status) {
            self.reconcile_focus_and_text_session_with_env(env);
            return SettingsActionResult.none();
        }
        if (req.action_bit & zui_host.act_set_value()) != 0u32 && self.is_text_input_node(req.node_id) {
            // Defense-in-depth: reject SetValue whenever editable field is hidden, collapsed, disabled, or unmounted!
            if !self.is_editable_field_active(req.node_id) {
                self.reconcile_focus_and_text_session_with_env(env);
                return SettingsActionResult.none();
            }
            let sig = self.signal_for_text_input(req.node_id);
            if sig.is_valid() {
                let _ = self.graph.set_str(sig, str_from_bytes(set_value_utf8));
                self.action_invocations += 1u64;
                self.dirty_paint = true;
                self.sync_bindings_after_action();
                if self.ime_focused_node_id == req.node_id && self.text_session.active {
                    let _ = self.open_ime_session_for_node(req.node_id, env);
                }
                self.reconcile_focus_and_text_session_with_env(env);
                return SettingsActionResult {
                    handled: true,
                    rejected_by_policy: false,
                    action_id: act.action_id,
                    needs_redraw: true,
                };
            }
        }
        let res = self.apply_dispatched_action(act, timestamp_ns);
        self.reconcile_focus_and_text_session_with_env(env);
        return res;
    }

    pub fn invoke_semantics_press(
        self~,
        node_id: u64,
        env: zui_abi.LayoutEnv^,
        timestamp_ns: u64,
    ) -> SettingsActionResult {
        self.last_env = clone_layout_env(env);
        if !self.mounted || self.unmounted {
            return SettingsActionResult.none();
        }
        self.ensure_layout_ready(env);
        let s_nodes = self.a11y_tree.nodes.as_slice();
        var i: i64 = 0;
        while i < s_nodes.len() {
            if s_nodes[i].node_id == node_id {
                let bit = if (s_nodes[i].action_mask & zui_host.act_toggle()) != 0u32 {
                    zui_host.act_toggle()
                } else {
                    zui_host.act_click()
                };
                let req = zui_host.SemanticsActionRequest {
                    root: self.a11y_tree.root,
                    tree_gen: self.a11y_tree.tree_gen,
                    node_id: s_nodes[i].node_id,
                    binding: s_nodes[i].binding,
                    action_bit: bit,
                    item_key: s_nodes[i].item_key,
                };
                return self.invoke_semantics_action(req, "", env, timestamp_ns);
            }
            i += 1;
        }
        self.reconcile_focus_and_text_session_with_env(env);
        return SettingsActionResult.none();
    }

    pub fn invoke_semantics_set_value(
        self~,
        node_id: u64,
        value_utf8: [u8]^,
        env: zui_abi.LayoutEnv^,
        timestamp_ns: u64,
    ) -> SettingsActionResult {
        self.last_env = clone_layout_env(env);
        if !self.mounted || self.unmounted {
            return SettingsActionResult.none();
        }
        self.ensure_layout_ready(env);
        if !self.is_editable_field_active(node_id) {
            self.reconcile_focus_and_text_session_with_env(env);
            return SettingsActionResult.none();
        }
        let s_nodes = self.a11y_tree.nodes.as_slice();
        var i: i64 = 0;
        while i < s_nodes.len() {
            if s_nodes[i].node_id == node_id {
                let req = zui_host.SemanticsActionRequest {
                    root: self.a11y_tree.root,
                    tree_gen: self.a11y_tree.tree_gen,
                    node_id: s_nodes[i].node_id,
                    binding: s_nodes[i].binding,
                    action_bit: zui_host.act_set_value(),
                    item_key: s_nodes[i].item_key,
                };
                return self.invoke_semantics_action(req, value_utf8, env, timestamp_ns);
            }
            i += 1;
        }
        self.reconcile_focus_and_text_session_with_env(env);
        return SettingsActionResult.none();
    }

    // Sync declarative bindings, fine-grained ZSS styles, persistent `layout_dirty` flush, and live semantics
    // with O(1) zero-scan static repaint and ZERO ZSS re-parse on cached rules!
    pub fn sync_state(self~, env: zui_abi.LayoutEnv^, allow_full_layout: bool) -> zui_controls.BindingSyncReport {
        self.last_env = clone_layout_env(env);
        let want_tid: u64 = if self.is_dark_theme() { 1u64 } else { 2u64 };
        let _ = self.themes.set_active_by_id(want_tid);
        let active_theme = self.themes.effective_theme(env.high_contrast);

        let parses_before = self.styles.zss_parse_count();
        var rep = zui_controls.sync_declarative_bindings(
            self.tree~,
            self.graph^,
            self.sig_dark_theme,
            active_theme^,
        );
        self.record_sync_report(rep^);
        if self.pending_layout || rep.layout_updates > 0 || rep.needs_layout {
            self.tree.mark_layout_dirty();
        }
        self.pending_layout = self.tree.layout_dirty;

        // Revoke any active IME session if an external mutation hid/disabled the focused field!
        if (self.ime_focused_node_id != 0u64 || self.text_session.active)
            && !self.is_editable_field_active(self.ime_focused_node_id)
        {
            self.revoke_active_ime_session();
            if self.focus.focused_node_id != 0u64 {
                let fidx = self.tree.find_index_by_node_id(self.focus.focused_node_id);
                if fidx < 0 || !self.focus.can_focus(self.tree^, fidx) {
                    self.focus.clear_focus(self.tree~);
                }
            }
        }

        if allow_full_layout {
            let prep = zui_controls.prepare_styles_and_layout_for_paint(
                self.tree~,
                env,
                self.styles~,
                active_theme^,
                self.fonts~,
                self.unicode^,
            );
            if prep.did_layout {
                let _ = zui_controls.sync_semantics(self.tree^, self.a11y_tree~);
                self.pending_text_relayout_ids.clear();
                self.layout_runs += 1u64;
                self.pending_layout = self.tree.layout_dirty;
                self.dirty_paint = true;
                if self.ime_focused_node_id != 0u64 && self.is_editable_field_active(self.ime_focused_node_id) {
                    let _ = self.sync_caret_rect(env);
                }
            } else {
                let _ = self.tree.flush_pending_text_relayouts(
                    rep.text_changed_node_ids.as_slice(),
                    env,
                    self.fonts~,
                    self.unicode^,
                );
                self.pending_text_relayout_ids.clear();
                self.pending_layout = self.tree.layout_dirty;
                if rep.semantics_updates > 0 || rep.needs_layout {
                    let _ = zui_controls.sync_semantics_live(self.tree^, self.a11y_tree~);
                }
            }
        } else {
            zui_controls.update_styles_for_paint(self.tree~, env, self.styles~, active_theme^);
            self.pending_layout = self.tree.layout_dirty;
            let _ = self.tree.flush_pending_text_relayouts(
                rep.text_changed_node_ids.as_slice(),
                env,
                self.fonts~,
                self.unicode^,
            );
            self.pending_text_relayout_ids.clear();
            if rep.semantics_updates > 0 || rep.needs_layout {
                let _ = zui_controls.sync_semantics_live(self.tree^, self.a11y_tree~);
            }
        }

        let delta_parses = self.styles.zss_parse_count() - parses_before;
        if self.layout_runs > 0u64 && !self.pending_layout {
            rep.zss_reparses = i64(delta_parses);
            if self.paint_runs > 0u64 {
                self.zss_reparses += delta_parses;
            }
        }
        return rep;
    }

    // Render standalone Settings Workbench Panel into `zui_2d.DrawList` (consumable by W2 3D HUD or window hosts!).
    pub fn build_draw_list(self~, env: zui_abi.LayoutEnv^) -> zui_2d.DrawList {
        let _ = self.sync_state(env, true);
        let active_theme = self.themes.effective_theme(env.high_contrast);
        let bg_col = active_theme.back.default_shade();

        var dl = zui_2d.DrawList.new();
        dl.fill_rect(env.viewport, zui_abi.CornerRadiiF.zero(), bg_col);
        if self.mounted && !self.unmounted {
            zui_controls.paint_controls_logical(
                self.tree^,
                self.styles^,
                active_theme^,
                dl~,
            );
            let _ = zui_controls.prepare_draw_list_glyphs(
                dl~,
                env.scale,
                self.fonts~,
                self.raster_cache~,
            );
        }
        self.paint_runs += 1u64;
        self.dirty_paint = false;
        return dl;
    }

    // Unmount panel scope: revokes all bindings, actions, slider drag, and IME session cleanly
    // (`0` updates & `0` invocations afterwards!).
    pub fn unmount_panel(self~) -> i64 {
        if self.unmounted || !self.mounted { return 0; }
        self.slider_dragging = false;
        self.revoke_active_ime_session();
        self.high_refresh_switch.unmount(self.tree~);
        self.settings_search.unmount(self.tree~);
        let revoked = zui_controls.unmount_scope(self.tree~, self.panel_scope);
        let _ = self.core_root.revoke_scope(self.panel_scope);
        self.focus.clear_focus(self.tree~);
        let _ = zui_controls.sync_semantics_live(self.tree^, self.a11y_tree~);
        self.mounted = false;
        self.unmounted = true;
        return revoked;
    }
}
