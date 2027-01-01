// ZUI Standalone Settings Workbench Panel (`zui_settings_panel`) — Workstream W5.
// Independent business consumer of W1 Declarative ZIT/ZSS Controls & Reactive Bindings:
//   - ZERO dependency on `zui_inspector_core`, `zui_data`, or any platform crate.
//   - 100% safe, OS-agnostic, Win64-clean ZIL.
//   - Directly renders to `zui_2d.DrawList` for consumption by standalone windows or 3D HUD hosts (W2).

import std.string;
import zui_abi;
import zui_core;
import zui_style;
import zui_controls;
import zui_host;
import zui_2d;
import zui_text;

pub fn settings_panel_version() -> u32 {
    return 100u32;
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

    // Committed saved-settings signals (transactional Save / Undo via zui_core.CmdHistory!)
    pub sig_saved_dark_theme: zui_core.SigHandle,
    pub sig_saved_high_refresh: zui_core.SigHandle,
    pub sig_saved_slider_width_i64: zui_core.SigHandle,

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

    // Node IDs (for test/host inspection & action routing — ZERO manual label patching!)
    pub root_node_id: u64,
    pub group_body_node_id: u64,
    pub group_toggle_node_id: u64,
    pub theme_btn_node_id: u64,
    pub high_refresh_switch_node_id: u64,
    pub disabled_lock_btn_node_id: u64,
    pub power_lock_btn_node_id: u64,
    pub slider_bar_node_id: u64,
    pub save_btn_node_id: u64,
    pub undo_btn_node_id: u64,
    pub status_node_id: u64,

    // Real cost & validation counters
    pub tree_rebuilds: u64,
    pub layout_runs: u64,
    pub paint_runs: u64,
    pub zss_reparses: u64,
    pub save_count: u64,
    pub undo_count: u64,
    pub validation_rejections: u64,
    pub action_invocations: u64,
    pub dirty_layout: bool,
    pub dirty_paint: bool,
    pub unmounted: bool,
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

        let sig_saved_dark_theme = graph.create_sig_bool(true) match { .ok(h) => h, .err(_) => zui_core.SigHandle.invalid() };
        let sig_saved_high_refresh = graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => zui_core.SigHandle.invalid() };
        let sig_saved_slider_width_i64 = graph.create_sig_i64(200) match { .ok(h) => h, .err(_) => zui_core.SigHandle.invalid() };

        // Build clean structural skeleton with UiBuilder, then mount declarative W1 controls ONCE!
        var u = zui_controls.UiBuilder.begin(root_id, 1u64);
        let empty_kids: Vec<zui_controls.El> = Vec.new();
        let header_row = u.row("gap-8 items-center", empty_kids.as_slice());
        let group_body = u.col("Panel p-10 gap-8", empty_kids.as_slice());
        let footer_row = u.row("gap-8 items-center", empty_kids.as_slice());
        let root_el = u.col3("Panel p-12 gap-8", header_row, group_body, footer_row);
        var tree = u.finish_build(root_el) match {
            .ok(t) => t,
            .err(_) => zui_controls.ControlTree.empty(root_id),
        };

        // 1. Expand/collapse group button ("渲染与外观设置")
        let group_toggle_id = zui_controls.declare_bound_button(
            tree~,
            graph^,
            panel_scope,
            header_row.node_id,
            zui_controls.TextSource.derived1(sig_group_expanded, resolve_group_header_label),
            zui_controls.TextSource.same_as_label(),
            zui_controls.BoolSource.constant(false),
            "Sec px-10 py-6 fs-13 lh-18",
            zui_controls.ZssBinding.static_params(zui_style.DynamicStyleParams.with_size(180.0, 32.0)),
            act_settings_expand_group(),
        );
        let _ = tree.set_node_expanded(group_toggle_id, true);

        // 2. Theme toggle button declared ONCE via `declare_bound_button` (same W1 pattern as Inspector!)
        //    Includes dynamic bg color override AND explicit `dis:bg-mut dis:tx-mut` so disabled lock proves `dis:` precedence!
        var theme_zss = zui_controls.ZssBinding.static_params(zui_style.DynamicStyleParams.with_size(104.0, 32.0));
        theme_zss.bg_rgba_sig = sig_theme_bg_rgba;
        let theme_btn_id = zui_controls.declare_bound_button(
            tree~,
            graph^,
            panel_scope,
            header_row.node_id,
            zui_controls.TextSource.derived2(sig_dark_theme, sig_compact_mode, resolve_settings_theme_label),
            zui_controls.TextSource.same_as_label(),
            zui_controls.BoolSource.signal(sig_disabled_lock),
            "Sec px-8 py-4 fs-13 lh-18 hov:bg-main dis:bg-mut dis:tx-mut dis:op-50",
            theme_zss,
            act_settings_toggle_theme(),
        );

        // 3. Controlled switch ("启用高刷新帧限") declared ONCE via `declare_controlled_switch`!
        let high_refresh_id = zui_controls.declare_controlled_switch(
            tree~,
            graph^,
            panel_scope,
            group_body.node_id,
            zui_controls.TextSource.derived2(sig_high_refresh, sig_power_saver_lock, resolve_high_refresh_label),
            zui_controls.TextSource.same_as_label(),
            zui_controls.ControlledValue.controlled(sig_high_refresh, act_settings_toggle_controlled_opt()),
            zui_controls.BoolSource.signal(sig_disabled_lock),
            "px-6 py-4 fs-13 lh-18 dis:bg-mut dis:tx-mut",
            zui_controls.ZssBinding.static_params(zui_style.DynamicStyleParams.with_size(260.0, 28.0)),
        );

        // 4. Policy lock & Disabled lock controls
        let disabled_lock_id = zui_controls.declare_bound_button(
            tree~,
            graph^,
            panel_scope,
            group_body.node_id,
            zui_controls.TextSource.derived1(sig_disabled_lock, resolve_disabled_lock_label),
            zui_controls.TextSource.same_as_label(),
            zui_controls.BoolSource.constant(false),
            "Sec px-8 py-4 fs-13 lh-18",
            zui_controls.ZssBinding.static_params(zui_style.DynamicStyleParams.with_size(120.0, 30.0)),
            act_settings_toggle_disabled_lock(),
        );
        let power_lock_id = zui_controls.declare_bound_button(
            tree~,
            graph^,
            panel_scope,
            group_body.node_id,
            zui_controls.TextSource.derived1(sig_power_saver_lock, resolve_power_lock_label),
            zui_controls.TextSource.same_as_label(),
            zui_controls.BoolSource.constant(false),
            "Sec px-8 py-4 fs-13 lh-18",
            zui_controls.ZssBinding.static_params(zui_style.DynamicStyleParams.with_size(144.0, 30.0)),
            act_settings_toggle_power_lock(),
        );

        // 5. Continuous drag slider bar ("UI 缩放/面板宽度"):
        //    ONE static ZSS rule + reactive `sig_slider_width` -> ZERO ZSS re-parse during drag!
        let slider_bar_id = zui_controls.declare_bound_text(
            tree~,
            graph^,
            panel_scope,
            group_body.node_id,
            zui_controls.TextSource.constant("UI 缩放/面板宽度"),
            "bg-main tx-back px-8 py-4 r-4 fs-12 lh-16",
            zui_controls.ZssBinding.with_size_sigs(
                zui_style.DynamicStyleParams.with_size(200.0, 26.0),
                sig_slider_width,
                zui_core.SigHandle.invalid(),
            ),
        );

        // 6. Save & Undo buttons (static fast path: constant text, constant disabled, constant style!)
        let save_btn_id = zui_controls.declare_bound_button(
            tree~,
            graph^,
            panel_scope,
            footer_row.node_id,
            zui_controls.TextSource.constant("保存设置"),
            zui_controls.TextSource.same_as_label(),
            zui_controls.BoolSource.constant(false),
            "Act px-10 py-6 fs-13 lh-18",
            zui_controls.ZssBinding.static_params(zui_style.DynamicStyleParams.with_size(96.0, 32.0)),
            act_settings_save(),
        );
        let undo_btn_id = zui_controls.declare_bound_button(
            tree~,
            graph^,
            panel_scope,
            footer_row.node_id,
            zui_controls.TextSource.constant("撤销"),
            zui_controls.TextSource.same_as_label(),
            zui_controls.BoolSource.constant(false),
            "Sec px-10 py-6 fs-13 lh-18",
            zui_controls.ZssBinding.static_params(zui_style.DynamicStyleParams.with_size(76.0, 32.0)),
            act_settings_undo(),
        );
        let status_id = zui_controls.declare_bound_text(
            tree~,
            graph^,
            panel_scope,
            footer_row.node_id,
            zui_controls.TextSource.from_str_sig(sig_status_text),
            "tx-mut fs-12 lh-16",
            zui_controls.ZssBinding.static_params(zui_style.DynamicStyleParams.with_size(260.0, 24.0)),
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
            sig_saved_dark_theme: sig_saved_dark_theme,
            sig_saved_high_refresh: sig_saved_high_refresh,
            sig_saved_slider_width_i64: sig_saved_slider_width_i64,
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
            root_node_id: root_el.node_id,
            group_body_node_id: group_body.node_id,
            group_toggle_node_id: group_toggle_id,
            theme_btn_node_id: theme_btn_id,
            high_refresh_switch_node_id: high_refresh_id,
            disabled_lock_btn_node_id: disabled_lock_id,
            power_lock_btn_node_id: power_lock_id,
            slider_bar_node_id: slider_bar_id,
            save_btn_node_id: save_btn_id,
            undo_btn_node_id: undo_btn_id,
            status_node_id: status_id,
            tree_rebuilds: 1u64,
            layout_runs: 0u64,
            paint_runs: 0u64,
            zss_reparses: 0u64,
            save_count: 0u64,
            undo_count: 0u64,
            validation_rejections: 0u64,
            action_invocations: 0u64,
            dirty_layout: true,
            dirty_paint: true,
            unmounted: false,
        };
    }

    pub fn is_dark_theme(self^) -> bool {
        return self.graph.get_bool(self.sig_dark_theme) match { .ok(v) => v, .err(_) => true };
    }

    pub fn is_high_refresh_enabled(self^) -> bool {
        return self.graph.get_bool(self.sig_high_refresh) match { .ok(v) => v, .err(_) => false };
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

    pub fn set_power_saver_lock(self~, locked: bool) {
        let _ = self.graph.set_bool(self.sig_power_saver_lock, locked);
        self.dirty_paint = true;
    }

    // Continuous drag update on slider bar: mutates ONLY typed f64 signal (`sig_slider_width`),
    // ZERO ZSS string concatenation, ZERO ZSS re-parse, ZERO tree rebuild!
    pub fn drag_scale_to(self~, width_px: f64, env: zui_abi.LayoutEnv^) -> zui_controls.BindingSyncReport {
        let clamped = zui_abi.f64_clamp(width_px, 120.0, 360.0);
        let _ = self.graph.set_f64(self.sig_slider_width, clamped);
        self.action_invocations += 1u64;
        return self.sync_state(env, false);
    }

    // Commit current settings via `zui_core.CmdHistory` atomic transaction!
    fn commit_save_tx(self~, timestamp_ns: u64) -> bool {
        let cur_dark = self.is_dark_theme();
        let cur_hr = self.is_high_refresh_enabled();
        let cur_w = i64(zui_abi.f64_round(self.slider_width_px()));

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

    fn perform_undo(self~) -> bool {
        self.history.undo(self.graph~) match {
            .ok(_) => {
                let saved_dark = self.graph.get_bool(self.sig_saved_dark_theme) match { .ok(v) => v, .err(_) => true };
                let saved_hr = self.graph.get_bool(self.sig_saved_high_refresh) match { .ok(v) => v, .err(_) => false };
                let saved_w = self.graph.get_i64(self.sig_saved_slider_width_i64) match { .ok(v) => v, .err(_) => 200 };
                let _ = self.graph.set_bool(self.sig_dark_theme, saved_dark);
                let _ = self.graph.set_bool(self.sig_high_refresh, saved_hr);
                let _ = self.graph.set_f64(self.sig_slider_width, f64(saved_w));
                let _ = self.graph.set_str(self.sig_status_text, str_from_bytes("已撤销至上一事务快照"));
                self.undo_count += 1u64;
                self.dirty_paint = true;
                return true;
            }
            .err(_) => {
                let _ = self.graph.set_str(self.sig_status_text, str_from_bytes("无可撤销的设置记录"));
                self.dirty_paint = true;
                return false;
            }
        };
    }

    // Unified business action dispatcher shared by mouse, keyboard, and a11y!
    pub fn apply_dispatched_action(
        self~,
        act: zui_controls.DispatchedAction,
        timestamp_ns: u64,
    ) -> SettingsActionResult {
        var res = SettingsActionResult.none();
        if self.unmounted || !zui_controls.action_status_is_ok(act.status) {
            return res;
        }
        res.handled = true;
        res.action_id = act.action_id;
        self.action_invocations += 1u64;

        if act.action_id == act_settings_toggle_theme() {
            let next_dark = !self.is_dark_theme();
            let _ = self.graph.set_bool(self.sig_dark_theme, next_dark);
            self.dirty_paint = true;
            res.needs_redraw = true;
            return res;
        }
        if act.action_id == act_settings_toggle_controlled_opt() {
            let power_locked = self.graph.get_bool(self.sig_power_saver_lock) match { .ok(v) => v, .err(_) => false };
            if power_locked && act.desired_bool {
                // External validation policy REJECTS enabling high refresh under power-saver lock!
                // Leave `sig_high_refresh` unchanged -> `sync_declarative_bindings` rolls back both visual & a11y checked!
                self.validation_rejections += 1u64;
                let _ = self.graph.set_str(
                    self.sig_status_text,
                    str_from_bytes("校验拒绝：电源省电锁开启，禁止启用高刷新帧限"),
                );
                self.dirty_paint = true;
                res.rejected_by_policy = true;
                res.needs_redraw = true;
                return res;
            }
            let _ = self.graph.set_bool(self.sig_high_refresh, act.desired_bool);
            let msg = if act.desired_bool { "已启用高刷新帧限" } else { "已恢复标准刷新率" };
            let _ = self.graph.set_str(self.sig_status_text, str_from_bytes(msg));
            self.dirty_paint = true;
            res.needs_redraw = true;
            return res;
        }
        if act.action_id == act_settings_toggle_disabled_lock() {
            let next_lock = !self.is_disabled_locked();
            let _ = self.graph.set_bool(self.sig_disabled_lock, next_lock);
            let msg = if next_lock { "已开启禁用锁（dis: 样式生效）" } else { "已解除禁用锁" };
            let _ = self.graph.set_str(self.sig_status_text, str_from_bytes(msg));
            self.dirty_paint = true;
            res.needs_redraw = true;
            return res;
        }
        if act.action_id == act_settings_toggle_power_lock() {
            let cur = self.graph.get_bool(self.sig_power_saver_lock) match { .ok(v) => v, .err(_) => false };
            let _ = self.graph.set_bool(self.sig_power_saver_lock, !cur);
            self.dirty_paint = true;
            res.needs_redraw = true;
            return res;
        }
        if act.action_id == act_settings_expand_group() {
            let next_exp = !self.is_group_expanded();
            let _ = self.graph.set_bool(self.sig_group_expanded, next_exp);
            let _ = self.tree.set_node_expanded(self.group_toggle_node_id, next_exp);
            let _ = self.tree.set_node_hidden(self.group_body_node_id, !next_exp);
            self.dirty_layout = true;
            self.dirty_paint = true;
            res.needs_redraw = true;
            return res;
        }
        if act.action_id == act_settings_save() {
            let _ = self.commit_save_tx(timestamp_ns);
            res.needs_redraw = true;
            return res;
        }
        if act.action_id == act_settings_undo() {
            let _ = self.perform_undo();
            res.needs_redraw = true;
            return res;
        }
        res.handled = false;
        return res;
    }

    pub fn handle_pointer_event(self~, pe: zui_abi.PointerEvent, env: zui_abi.LayoutEnv^) -> SettingsActionResult {
        if self.unmounted { return SettingsActionResult.none(); }
        if self.dirty_layout {
            let _ = self.sync_state(env, true);
        }
        let pout = self.arena.process_pointer_event(self.tree~, self.focus~, self.router~, pe);
        if pout.activated {
            return self.apply_dispatched_action(pout.action, pe.timestamp_ns);
        }
        return SettingsActionResult.none();
    }

    pub fn handle_key_event(self~, ke: zui_abi.KeyEvent) -> SettingsActionResult {
        if self.unmounted { return SettingsActionResult.none(); }
        let act = self.router.dispatch_key_event(self.tree~, self.focus~, ke, false);
        return self.apply_dispatched_action(act, ke.timestamp_ns);
    }

    // Sync declarative bindings, styles, optional layout, and live semantics with zero ZSS re-parse on cached rules!
    pub fn sync_state(self~, env: zui_abi.LayoutEnv^, allow_full_layout: bool) -> zui_controls.BindingSyncReport {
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

        if self.dirty_layout && allow_full_layout {
            zui_controls.layout_controls(self.tree~, env, self.styles~, active_theme^, self.fonts~, self.unicode^);
            let _ = zui_controls.sync_semantics(self.tree^, self.a11y_tree~);
            self.layout_runs += 1u64;
            self.dirty_layout = false;
            self.dirty_paint = true;
        } else {
            zui_controls.update_styles_for_paint(self.tree~, env, self.styles~, active_theme^);
            let tc = rep.text_changed_node_ids.as_slice();
            var ti: i64 = 0;
            while ti < tc.len() {
                let _ = zui_controls.relayout_node_paragraph(self.tree~, tc[ti], env, self.fonts~, self.unicode^);
                ti += 1;
            }
            if rep.semantics_updates > 0 || rep.needs_layout {
                let _ = zui_controls.sync_semantics_live(self.tree^, self.a11y_tree~);
            }
            if rep.needs_layout && allow_full_layout {
                zui_controls.layout_controls(self.tree~, env, self.styles~, active_theme^, self.fonts~, self.unicode^);
                let _ = zui_controls.sync_semantics(self.tree^, self.a11y_tree~);
                self.layout_runs += 1u64;
            }
        }

        let delta_parses = self.styles.zss_parse_count() - parses_before;
        if self.layout_runs > 0u64 && !self.dirty_layout {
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
        if !self.unmounted {
            zui_controls.paint_controls(
                self.tree^,
                self.styles^,
                active_theme^,
                self.fonts~,
                self.raster_cache~,
                dl~,
            );
        }
        self.paint_runs += 1u64;
        self.dirty_paint = false;
        return dl;
    }

    // Unmount panel scope: revokes all bindings & actions cleanly (`0` updates & `0` invocations afterwards!).
    pub fn unmount_panel(self~) -> i64 {
        if self.unmounted { return 0; }
        let revoked = zui_controls.unmount_scope(self.tree~, self.panel_scope);
        let _ = self.core_root.revoke_scope(self.panel_scope);
        self.focus.clear_focus(self.tree~);
        let _ = zui_controls.sync_semantics_live(self.tree^, self.a11y_tree~);
        self.unmounted = true;
        return revoked;
    }
}
