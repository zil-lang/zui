// Comprehensive Standalone Tests for W5 First Independent Business Consumer (`zui_settings_panel`).
// Verifies W1 declarative controls reuse, zero Inspector dependency, validation rejection rollback,
// strict `dis:` precedence, 20-step zero-reparse drag slider, CmdHistory Save/Undo, DrawList render,
// and scope unmount revocation!

import std.string;
import zui_abi;
import zui_core;
import zui_style;
import zui_controls;
import zui_host;
import zui_2d;
import zui_text;
import lib as sp;

fn bytes_eq(a: [u8]^, b: [u8]^) -> bool {
    if a.len() != b.len() { return false; }
    var i: i64 = 0;
    while i < a.len() {
        if a[i] != b[i] { return false; }
        i += 1;
    }
    return true;
}

fn find_a11y_idx(a11y: zui_host.SemanticsTree^, node_id: u64) -> i64 {
    var i: i64 = 0;
    while i < a11y.nodes.len() {
        if a11y.nodes.as_slice()[i].node_id == node_id {
            return i;
        }
        i += 1;
    }
    return -1;
}

fn click_node_center(wb: sp.SettingsWorkbench~, env: zui_abi.LayoutEnv^, node_id: u64, seq: u64, ts: u64) -> sp.SettingsActionResult {
    let idx = wb.tree.find_index_by_node_id(node_id);
    if idx < 0 { return sp.SettingsActionResult.none(); }
    let r = wb.tree.nodes.as_slice()[idx].rect;
    let pt = zui_abi.PointF.new(r.x + r.w * 0.5, r.y + r.h * 0.5);
    let _ = wb.handle_pointer_event(zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Down, pt, env.rev, seq, ts, 1u32), env);
    return wb.handle_pointer_event(zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Up, pt, env.rev, seq, ts + 20u64, 0u32), env);
}

fn space_key_event(ts: u64) -> zui_abi.KeyEvent {
    return zui_abi.KeyEvent {
        intent: zui_abi.KeyIntent.Space,
        physical_key: 65u32,
        pressed: true,
        repeat: false,
        modifiers: zui_abi.Modifiers.none(),
        timestamp_ns: ts,
    };
}

// Test 1: Expand/collapse group + single-declaration theme toggle (mouse & keyboard) + DrawList parity!
pub fn test_w5_group_expand_theme_toggle_and_draw_list() -> i32 {
    let root_id = zui_abi.RootId.new(50u64, 1u64);
    let env = zui_abi.LayoutEnv.desktop(560.0, 420.0, 1.0, 1u64);
    var wb = sp.SettingsWorkbench.new_with_fonts(root_id, zui_text.FontRegistry.with_default_linux_fonts());

    // Initial render builds DrawList & populates ZSS cache
    let dl_dark = wb.build_draw_list(env^);
    if dl_dark.op_count() < 5 || dl_dark.glyph_count() < 10 { return 1; }
    var surf_dark = zui_2d.SoftwareSurface.new(560, 420, 1.0, zui_abi.SurfaceId.new(1u64, 1u64));
    surf_dark.rasterize(dl_dark^);
    let csum_dark = surf_dark.checksum_u64();
    if csum_dark == 0u64 { return 2; }

    let rebuilds0 = wb.tree_rebuilds;
    let layouts0 = wb.layout_runs;
    let parses0 = wb.styles.zss_parse_count();

    // 1. Toggle theme via MOUSE click -> light theme, 0 rebuilds, 0 layouts, 0 ZSS reparses!
    let r_mouse = click_node_center(wb~, env^, wb.theme_btn_node_id, 1u64, 100u64);
    if !r_mouse.handled || r_mouse.action_id != sp.act_settings_toggle_theme() { return 3; }
    let dl_light = wb.build_draw_list(env^);
    if wb.is_dark_theme() { return 4; }
    if wb.tree_rebuilds != rebuilds0 || wb.layout_runs != layouts0 { return 5; }
    if wb.styles.zss_parse_count() != parses0 || wb.zss_reparses != 0u64 { return 6; }

    let tidx = wb.tree.find_index_by_node_id(wb.theme_btn_node_id);
    if !bytes_eq(wb.tree.nodes.as_slice()[tidx].text.as_slice(), "切换深色") { return 7; }
    if !bytes_eq(wb.tree.nodes.as_slice()[tidx].a11y_name.as_slice(), "切换深色") { return 8; }

    var surf_light = zui_2d.SoftwareSurface.new(560, 420, 1.0, zui_abi.SurfaceId.new(1u64, 1u64));
    surf_light.rasterize(dl_light^);
    if surf_light.checksum_u64() == csum_dark { return 9; }

    // 2. Toggle theme back via KEYBOARD Space -> dark theme, still 0 layouts & 0 ZSS reparses!
    let r_kb = wb.handle_key_event(space_key_event(200u64));
    if !r_kb.handled || r_kb.action_id != sp.act_settings_toggle_theme() { return 10; }
    let _ = wb.build_draw_list(env^);
    if !wb.is_dark_theme() || wb.layout_runs != layouts0 || wb.styles.zss_parse_count() != parses0 { return 11; }
    if !bytes_eq(wb.tree.nodes.as_slice()[tidx].text.as_slice(), "切换浅色") { return 12; }

    // 3. Expand/collapse settings group ("渲染与外观设置")
    let gidx = wb.tree.find_index_by_node_id(wb.group_toggle_node_id);
    let bidx = wb.tree.find_index_by_node_id(wb.group_body_node_id);
    if !wb.is_group_expanded() || wb.tree.nodes.as_slice()[bidx].hidden { return 13; }
    if !bytes_eq(wb.tree.nodes.as_slice()[gidx].text.as_slice(), "▾ 渲染与外观设置") { return 14; }

    let r_col = click_node_center(wb~, env^, wb.group_toggle_node_id, 2u64, 300u64);
    if !r_col.handled || r_col.action_id != sp.act_settings_expand_group() { return 15; }
    let _ = wb.build_draw_list(env^);
    if wb.is_group_expanded() || !wb.tree.nodes.as_slice()[bidx].hidden { return 16; }
    if !bytes_eq(wb.tree.nodes.as_slice()[gidx].text.as_slice(), "▸ 渲染与外观设置") { return 17; }

    // Re-expand via keyboard Space
    let _ = wb.handle_key_event(space_key_event(400u64));
    let _ = wb.build_draw_list(env^);
    if !wb.is_group_expanded() || wb.tree.nodes.as_slice()[bidx].hidden { return 18; }
    if wb.tree_rebuilds != rebuilds0 { return 19; }
    return 0;
}

// Test 2: Controlled switch external validation rejection rollback + strict `dis:` precedence!
pub fn test_w5_controlled_switch_policy_rejection_and_dis_precedence() -> i32 {
    let root_id = zui_abi.RootId.new(51u64, 1u64);
    let env = zui_abi.LayoutEnv.desktop(560.0, 420.0, 1.0, 1u64);
    var wb = sp.SettingsWorkbench.new_with_fonts(root_id, zui_text.FontRegistry.with_default_linux_fonts());
    let _ = wb.build_draw_list(env^);

    let sw_idx = wb.tree.find_index_by_node_id(wb.high_refresh_switch_node_id);
    let theme_idx = wb.tree.find_index_by_node_id(wb.theme_btn_node_id);
    if sw_idx < 0 || theme_idx < 0 { return 1; }

    // 1. Enable power-saver lock -> external validation policy MUST reject turning high-refresh ON!
    wb.set_power_saver_lock(true);
    let _ = wb.build_draw_list(env^);
    let rej = click_node_center(wb~, env^, wb.high_refresh_switch_node_id, 1u64, 100u64);
    if !rej.handled || !rej.rejected_by_policy || wb.validation_rejections != 1u64 { return 2; }
    // Even if local UI tentatively flipped checked = true, sync guarantees rollback on BOTH visual & semantics!
    let _ = wb.tree.set_node_checked(wb.high_refresh_switch_node_id, true);
    let _ = wb.build_draw_list(env^);
    if wb.is_high_refresh_enabled() || wb.tree.nodes.as_slice()[sw_idx].checked { return 3; }
    let sem_sw = find_a11y_idx(wb.a11y_tree^, wb.high_refresh_switch_node_id);
    if sem_sw < 0 || wb.a11y_tree.nodes.as_slice()[sem_sw].flags.checked { return 4; }
    let st_idx = wb.tree.find_index_by_node_id(wb.status_node_id);
    if !bytes_eq(wb.tree.nodes.as_slice()[st_idx].text.as_slice(), "校验拒绝：电源省电锁开启，禁止启用高刷新帧限") {
        return 5;
    }

    // 2. Turn power-saver lock OFF -> keyboard Space toggles controlled switch ON (visual + a11y both true!)
    wb.set_power_saver_lock(false);
    let _ = wb.build_draw_list(env^);
    let _ = wb.focus.focus_node(wb.tree~, wb.high_refresh_switch_node_id);
    let acc = wb.handle_key_event(space_key_event(200u64));
    if !acc.handled || acc.rejected_by_policy { return 6; }
    let _ = wb.build_draw_list(env^);
    if !wb.is_high_refresh_enabled() || !wb.tree.nodes.as_slice()[sw_idx].checked { return 7; }
    let sem_sw2 = find_a11y_idx(wb.a11y_tree^, wb.high_refresh_switch_node_id);
    if sem_sw2 < 0 || !wb.a11y_tree.nodes.as_slice()[sem_sw2].flags.checked { return 8; }

    // 3. Enable Disabled Lock -> explicit `dis:bg-mut` & `dis:tx-mut` override dynamic bg_override AND block activation!
    let r_lock = click_node_center(wb~, env^, wb.disabled_lock_btn_node_id, 2u64, 300u64);
    if !r_lock.handled || !wb.is_disabled_locked() { return 9; }
    wb.tree.nodes.as_mut_slice()[theme_idx].hovered = true;
    let _ = wb.build_draw_list(env^);

    let active_theme = wb.themes.effective_theme(env.high_contrast);
    let rs_theme_dis = wb.tree.nodes.as_slice()[theme_idx].resolved_style;
    if !zui_style.linear_rgba_approx_eq(rs_theme_dis.bg_color, active_theme.muted.default_shade(), 0.001) { return 10; }
    if !zui_style.linear_rgba_approx_eq(rs_theme_dis.text_color, active_theme.muted.default_shade(), 0.001) { return 11; }

    // Disabled blocks mouse AND keyboard activation on both theme button and controlled switch!
    let blocked_click = click_node_center(wb~, env^, wb.theme_btn_node_id, 3u64, 400u64);
    if blocked_click.handled || !wb.is_dark_theme() { return 12; }
    let blocked_sw = click_node_center(wb~, env^, wb.high_refresh_switch_node_id, 4u64, 500u64);
    if blocked_sw.handled || !wb.is_high_refresh_enabled() { return 13; }

    return 0;
}

// Test 3: 20-step continuous drag slider (0 ZSS reparses, 0 tree rebuilds),
// CmdHistory Save/Undo transactions, AND scope unmount revocation (0 updates, 0 invocations)!
pub fn test_w5_continuous_drag_save_undo_and_unmount_cleanup() -> i32 {
    let root_id = zui_abi.RootId.new(52u64, 1u64);
    let env = zui_abi.LayoutEnv.desktop(560.0, 420.0, 1.0, 1u64);
    var wb = sp.SettingsWorkbench.new_with_fonts(root_id, zui_text.FontRegistry.with_default_linux_fonts());
    let _ = wb.build_draw_list(env^);

    let rebuilds0 = wb.tree_rebuilds;
    let parses0 = wb.styles.zss_parse_count();

    // 1. 20-step continuous drag across slider widths: ZERO ZSS re-parses, ZERO tree rebuilds!
    var step: i64 = 1;
    while step <= 20 {
        let target_w = 140.0 + f64(step) * 10.0;
        let rep = wb.drag_scale_to(target_w, env^);
        if rep.bindings_evaluated != 1 || rep.layout_updates != 1 || rep.needs_tree_rebuild || rep.zss_reparses != 0 {
            return 1;
        }
        step += 1;
    }
    if wb.styles.zss_parse_count() != parses0 || wb.zss_reparses != 0u64 { return 2; }
    if wb.tree_rebuilds != rebuilds0 { return 3; }
    let sidx = wb.tree.find_index_by_node_id(wb.slider_bar_node_id);
    if zui_abi.f64_abs(wb.tree.nodes.as_slice()[sidx].resolved_style.width - 340.0) > 0.01 { return 4; }

    // 2. Transactional Save & Undo via zui_core.CmdHistory!
    // Snapshot 1: dark=false, high_refresh=true, width=340 -> Save
    let _ = click_node_center(wb~, env^, wb.theme_btn_node_id, 1u64, 100u64);
    let _ = click_node_center(wb~, env^, wb.high_refresh_switch_node_id, 2u64, 200u64);
    let _ = wb.build_draw_list(env^);
    let r_save1 = click_node_center(wb~, env^, wb.save_btn_node_id, 3u64, 300u64);
    if !r_save1.handled || wb.save_count != 1u64 { return 5; }
    if wb.is_dark_theme() || !wb.is_high_refresh_enabled() { return 6; }

    // Snapshot 2: width=180, dark=true -> Save
    let _ = wb.drag_scale_to(180.0, env^);
    let _ = click_node_center(wb~, env^, wb.theme_btn_node_id, 4u64, 400u64);
    let _ = wb.build_draw_list(env^);
    let r_save2 = click_node_center(wb~, env^, wb.save_btn_node_id, 5u64, 500u64);
    if !r_save2.handled || wb.save_count != 2u64 || !wb.is_dark_theme() { return 7; }

    // Undo -> MUST roll back to Snapshot 1 (dark=false, high_refresh=true, width=340)!
    let r_undo1 = click_node_center(wb~, env^, wb.undo_btn_node_id, 6u64, 600u64);
    if !r_undo1.handled || wb.undo_count != 1u64 { return 8; }
    let _ = wb.build_draw_list(env^);
    if wb.is_dark_theme() || !wb.is_high_refresh_enabled() || zui_abi.f64_abs(wb.slider_width_px() - 340.0) > 0.5 {
        return 9;
    }

    // Undo again -> MUST roll back to initial defaults (dark=true, high_refresh=false, width=200)!
    let r_undo2 = click_node_center(wb~, env^, wb.undo_btn_node_id, 7u64, 700u64);
    if !r_undo2.handled || wb.undo_count != 2u64 { return 10; }
    let _ = wb.build_draw_list(env^);
    if !wb.is_dark_theme() || wb.is_high_refresh_enabled() || zui_abi.f64_abs(wb.slider_width_px() - 200.0) > 0.5 {
        return 11;
    }

    // 3. Unmount scope cleanup: revokes ALL readers & actions (0 updates after signal mutations, 0 invocations)!
    let theme_idx = wb.tree.find_index_by_node_id(wb.theme_btn_node_id);
    let old_theme_binding = wb.tree.nodes.as_slice()[theme_idx].binding;
    let revoked = wb.unmount_panel();
    if revoked <= 0 || !wb.unmounted || wb.tree.binding_subscriptions() != 0 || wb.tree.active_binding_count() != 0 {
        return 12;
    }

    let _ = wb.graph.set_bool(wb.sig_dark_theme, false);
    let _ = wb.graph.set_bool(wb.sig_high_refresh, true);
    let _ = wb.graph.set_f64(wb.sig_slider_width, 280.0);
    let rep_dead = zui_controls.sync_declarative_bindings(
        wb.tree~,
        wb.graph^,
        zui_core.SigHandle.invalid(),
        wb.themes.active_theme()^,
    );
    if rep_dead.bindings_evaluated != 0 || rep_dead.layout_updates != 0 || rep_dead.semantics_updates != 0 {
        return 13;
    }

    let inv_before = wb.action_invocations;
    let stale_act = wb.router.dispatch_control_activation(
        wb.tree^,
        wb.focus^,
        wb.theme_btn_node_id,
        old_theme_binding,
        zui_controls.ActionSource.Pointer,
    );
    let res_stale = wb.apply_dispatched_action(stale_act, 900u64);
    if zui_controls.action_status_is_ok(stale_act.status) || res_stale.handled || wb.action_invocations != inv_before {
        return 14;
    }

    return 0;
}
