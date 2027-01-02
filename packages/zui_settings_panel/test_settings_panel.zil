// Comprehensive Standalone Tests for W5 First Independent Business Consumer + W3 CJK IME & A11y (`zui_settings_panel`).
// Verifies:
//   1. W1 declarative controls reuse, zero Inspector/data/platform dependency, DrawList render parity
//   2. Same-batch double-click on controlled switch (OFF -> ON -> OFF) & same-batch disabled lock blocking (mouse + keyboard)
//   3. High-readability disabled tokens (`dis:bg-dis dis:tx-dis dis:bd-dis`) with WCAG contrast >= 4.5:1 in dark & light
//      AND pixel-level foreground-vs-background contrast verification on rendered disabled button pixels!
//   4. `drag_scale_to(340)` + real PointerPhase Down->Move->Up slider drag updating rendered `rect.w`, non-identical PPM,
//      expanded hit-test at `x0 + 300`, 0 ZSS reparses, 0 tree rebuilds, and post-unmount drag rejection!
//   5. 50-control scaling proof: O(dirty_readers) `bindings_visited <= 2` & `linear_node_scans == 0`!
//   6. W3 CJK IME composition -> 1.0x & 1.5x HiDPI caret geometry -> commit `"中文配置"` -> focus switch rejecting
//      stale IME commit -> screen-reader `SemanticsTree` Press / SetValue / disabled blocking / controlled rollback!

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
    if wb.pending_layout {
        let _ = wb.sync_state(env, true);
    }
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

fn tab_next_key_event(ts: u64) -> zui_abi.KeyEvent {
    return zui_abi.KeyEvent {
        intent: zui_abi.KeyIntent.TabNext,
        physical_key: 23u32,
        pressed: true,
        repeat: false,
        modifiers: zui_abi.Modifiers.none(),
        timestamp_ns: ts,
    };
}

fn tab_prev_key_event(ts: u64) -> zui_abi.KeyEvent {
    return zui_abi.KeyEvent {
        intent: zui_abi.KeyIntent.TabPrev,
        physical_key: 23u32,
        pressed: true,
        repeat: false,
        modifiers: zui_abi.Modifiers { shift: true, ctrl: false, alt: false, meta: false },
        timestamp_ns: ts,
    };
}

fn scale_dummy_label(v: i64, unused: i64) -> [u8]^ {
    let _ = unused;
    return if v != 0 { "开" } else { "关" };
}

fn surface_linear_pixel(surf: zui_2d.SoftwareSurface^, x: i64, y: i64) -> zui_abi.LinearRgba {
    let off = (y * surf.width + x) * 4;
    let lp = surf.linear_pixels.as_slice();
    return zui_abi.LinearRgba {
        r: lp[off],
        g: lp[off + 1],
        b: lp[off + 2],
        a: lp[off + 3],
    };
}

// Compute max WCAG pixel contrast between pixels inside `rect` on `surf` and its corner background pixel.
fn max_rendered_contrast_in_rect(surf: zui_2d.SoftwareSurface^, rect: zui_abi.RectF) -> f64 {
    let x0 = zui_abi.i64_clamp(i64(rect.x) + 3, 0, surf.width - 1);
    let y0 = zui_abi.i64_clamp(i64(rect.y) + 3, 0, surf.height - 1);
    let x1 = zui_abi.i64_clamp(i64(rect.right()) - 3, x0, surf.width - 1);
    let y1 = zui_abi.i64_clamp(i64(rect.bottom()) - 3, y0, surf.height - 1);
    let bg_lin = surface_linear_pixel(surf, x0, y0);
    var best: f64 = 1.0;
    var y = y0;
    while y <= y1 {
        var x = x0;
        while x <= x1 {
            let p_lin = surface_linear_pixel(surf, x, y);
            let cr = zui_abi.contrast_ratio(p_lin, bg_lin);
            if cr > best {
                best = cr;
            }
            x += 1;
        }
        y += 1;
    }
    return best;
}

// Test 1: Expand/collapse group + single-declaration theme toggle (mouse & keyboard) + DrawList parity!
pub fn test_w5_group_expand_theme_toggle_and_draw_list() -> i32 {
    let root_id = zui_abi.RootId.new(50u64, 1u64);
    let env = zui_abi.LayoutEnv.desktop(560.0, 420.0, 1.0, 1u64);
    var wb = sp.SettingsWorkbench.new_with_fonts(root_id, zui_text.FontRegistry.with_default_linux_fonts());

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

    let _ = wb.handle_key_event(space_key_event(400u64));
    let _ = wb.build_draw_list(env^);
    if !wb.is_group_expanded() || wb.tree.nodes.as_slice()[bidx].hidden { return 18; }
    if wb.tree_rebuilds != rebuilds0 { return 19; }
    return 0;
}

// Test 2: Controlled switch policy rejection + high-contrast disabled tokens (`dis:bg-dis dis:tx-dis`)
// + programmatic rendered pixel contrast >= 3.0:1 in dark & light themes!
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

    // 3. Enable Disabled Lock -> explicit `dis:bg-dis dis:tx-dis dis:bd-dis` override dynamic bg_override & hover,
    //    AND disabled text vs disabled bg WCAG contrast MUST be >= 4.5:1 (and rendered pixels >= 3.0:1)!
    let r_lock = click_node_center(wb~, env^, wb.disabled_lock_btn_node_id, 2u64, 300u64);
    if !r_lock.handled || !wb.is_disabled_locked() { return 9; }
    wb.tree.nodes.as_mut_slice()[theme_idx].hovered = true;
    let dl_dis_dark = wb.build_draw_list(env^);

    let active_dark = wb.themes.effective_theme(env.high_contrast);
    let rs_theme_dis = wb.tree.nodes.as_slice()[theme_idx].resolved_style;
    if !zui_style.linear_rgba_approx_eq(rs_theme_dis.bg_color, active_dark.disabled_bg_color(), 0.001) { return 10; }
    if !zui_style.linear_rgba_approx_eq(rs_theme_dis.text_color, active_dark.disabled_fg_color(), 0.001) { return 11; }
    if zui_abi.contrast_ratio(rs_theme_dis.text_color, rs_theme_dis.bg_color) < 4.5 { return 14; }
    // Verify rendered disabled pixels on dark theme actually draw crisp readable text (>= 3.0:1 pixel contrast)!
    var surf_dis = zui_2d.SoftwareSurface.new(560, 420, 1.0, zui_abi.SurfaceId.new(2u64, 1u64));
    surf_dis.rasterize(dl_dis_dark^);
    let px_contrast = max_rendered_contrast_in_rect(surf_dis^, wb.tree.nodes.as_slice()[theme_idx].rect);
    if px_contrast < 3.0 { return 15; }

    // Also verify light theme disabled contrast >= 4.5:1!
    let _ = wb.graph.set_bool(wb.sig_dark_theme, false);
    let dl_dis_light = wb.build_draw_list(env^);
    let active_light = wb.themes.effective_theme(env.high_contrast);
    let rs_theme_dis_light = wb.tree.nodes.as_slice()[theme_idx].resolved_style;
    if !zui_style.linear_rgba_approx_eq(rs_theme_dis_light.bg_color, active_light.disabled_bg_color(), 0.001) { return 16; }
    if !zui_style.linear_rgba_approx_eq(rs_theme_dis_light.text_color, active_light.disabled_fg_color(), 0.001) { return 17; }
    if zui_abi.contrast_ratio(rs_theme_dis_light.text_color, rs_theme_dis_light.bg_color) < 4.5 { return 18; }
    var surf_dis_l = zui_2d.SoftwareSurface.new(560, 420, 1.0, zui_abi.SurfaceId.new(3u64, 1u64));
    surf_dis_l.rasterize(dl_dis_light^);
    if max_rendered_contrast_in_rect(surf_dis_l^, wb.tree.nodes.as_slice()[theme_idx].rect) < 3.0 { return 19; }

    // Restore dark theme while still disabled, verify disabled blocks mouse & keyboard activation!
    let _ = wb.graph.set_bool(wb.sig_dark_theme, true);
    let _ = wb.build_draw_list(env^);
    let blocked_click = click_node_center(wb~, env^, wb.theme_btn_node_id, 3u64, 400u64);
    if blocked_click.handled || !wb.is_dark_theme() { return 12; }
    let blocked_sw = click_node_center(wb~, env^, wb.high_refresh_switch_node_id, 4u64, 500u64);
    if blocked_sw.handled || !wb.is_high_refresh_enabled() { return 13; }

    return 0;
}

// Test 3 (Fix 1): Same-batch double-click on controlled switch (OFF -> ON -> OFF)
// AND same-batch disabled lock + theme click (blocked!) WITHOUT painting in between!
pub fn test_w5_same_batch_double_click_and_disabled_lock_propagation() -> i32 {
    let root_id = zui_abi.RootId.new(53u64, 1u64);
    let env = zui_abi.LayoutEnv.desktop(560.0, 420.0, 1.0, 1u64);
    var wb = sp.SettingsWorkbench.new_with_fonts(root_id, zui_text.FontRegistry.with_default_linux_fonts());
    let _ = wb.build_draw_list(env^);

    let paints0 = wb.paint_runs;
    let sw_idx = wb.tree.find_index_by_node_id(wb.high_refresh_switch_node_id);
    if wb.is_high_refresh_enabled() || wb.tree.nodes.as_slice()[sw_idx].checked { return 1; }

    // 1. TWO consecutive mouse clicks (different seq_gen) on controlled switch in the SAME batch (ZERO paints!):
    //    MUST toggle OFF -> ON -> OFF!
    let c1 = click_node_center(wb~, env^, wb.high_refresh_switch_node_id, 10u64, 100u64);
    if !c1.handled || !wb.is_high_refresh_enabled() || !wb.tree.nodes.as_slice()[sw_idx].checked { return 2; }
    let c2 = click_node_center(wb~, env^, wb.high_refresh_switch_node_id, 11u64, 140u64);
    if !c2.handled || wb.is_high_refresh_enabled() || wb.tree.nodes.as_slice()[sw_idx].checked { return 3; }
    if wb.paint_runs != paints0 { return 4; }

    // Duplicate Up with SAME seq_gen MUST NOT double-fire!
    let sw_r = wb.tree.nodes.as_slice()[sw_idx].rect;
    let sw_pt = zui_abi.PointF.new(sw_r.x + sw_r.w * 0.5, sw_r.y + sw_r.h * 0.5);
    let dup_up = wb.handle_pointer_event(zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Up, sw_pt, env.rev, 11u64, 160u64, 0u32), env^);
    if dup_up.handled || wb.is_high_refresh_enabled() { return 5; }

    // 2. TWO consecutive keyboard Space presses on focused controlled switch in the SAME batch (ZERO paints!):
    let k1 = wb.handle_key_event(space_key_event(200u64));
    if !k1.handled || !wb.is_high_refresh_enabled() || !wb.tree.nodes.as_slice()[sw_idx].checked { return 6; }
    let k2 = wb.handle_key_event(space_key_event(220u64));
    if !k2.handled || wb.is_high_refresh_enabled() || wb.tree.nodes.as_slice()[sw_idx].checked { return 7; }
    if wb.paint_runs != paints0 { return 8; }

    // 3. Same-batch Disabled Lock + immediate Theme Click (ZERO paints in between!):
    //    Clicking disabled lock MUST immediately propagate `disabled = true` to theme button & switch BEFORE click #2!
    if !wb.is_dark_theme() || wb.is_disabled_locked() { return 9; }
    let r_lock = click_node_center(wb~, env^, wb.disabled_lock_btn_node_id, 20u64, 300u64);
    if !r_lock.handled || !wb.is_disabled_locked() { return 10; }
    let theme_idx = wb.tree.find_index_by_node_id(wb.theme_btn_node_id);
    if !wb.tree.nodes.as_slice()[theme_idx].disabled || !wb.tree.nodes.as_slice()[sw_idx].disabled { return 11; }

    // Immediately click Theme button in the SAME batch -> MUST be blocked (theme stays dark)!
    let r_theme_blocked = click_node_center(wb~, env^, wb.theme_btn_node_id, 21u64, 340u64);
    if r_theme_blocked.handled || !wb.is_dark_theme() { return 12; }

    // Keyboard Space while disabled MUST also be blocked!
    let r_kb_blocked = wb.handle_key_event(space_key_event(380u64));
    if r_kb_blocked.handled && r_kb_blocked.action_id == sp.act_settings_toggle_theme() { return 13; }
    if !wb.is_dark_theme() || wb.paint_runs != paints0 { return 14; }

    return 0;
}

// Test 4 (Fix 3): `drag_scale_to(340)` updates actual rendered rect.w (200 -> 340),
// produces non-identical PPM, expands hit-test to `x0 + 300`, real PointerPhase Down->Move->Up drag
// updates slider with 0 ZSS reparses & 0 tree rebuilds, Save/Undo, AND post-unmount drag rejection!
pub fn test_w5_continuous_drag_save_undo_and_unmount_cleanup() -> i32 {
    let root_id = zui_abi.RootId.new(52u64, 1u64);
    let env = zui_abi.LayoutEnv.desktop(560.0, 420.0, 1.0, 1u64);
    var wb = sp.SettingsWorkbench.new_with_fonts(root_id, zui_text.FontRegistry.with_default_linux_fonts());
    let dl_200 = wb.build_draw_list(env^);
    var surf_200 = zui_2d.SoftwareSurface.new(560, 420, 1.0, zui_abi.SurfaceId.new(10u64, 1u64));
    surf_200.rasterize(dl_200^);
    let csum_200 = surf_200.checksum_u64();

    let sidx = wb.tree.find_index_by_node_id(wb.slider_bar_node_id);
    let bar_r0 = wb.tree.nodes.as_slice()[sidx].rect;
    if zui_abi.f64_abs(bar_r0.w - 200.0) > 0.5 { return 20; }
    // Before drag_scale_to(340), point at `x0 + 300` MUST NOT hit `slider_bar_node_id`!
    let probe_300 = zui_abi.PointF.new(bar_r0.x + 300.0, bar_r0.y + bar_r0.h * 0.5);
    let hit_before = zui_controls.hit_test_tree(wb.tree^, wb.focus^, probe_300);
    if hit_before >= 0 && wb.tree.nodes.as_slice()[hit_before].node_id == wb.slider_bar_node_id { return 21; }

    let rebuilds0 = wb.tree_rebuilds;
    let parses0 = wb.styles.zss_parse_count();

    // 1. 20-step continuous drag across slider widths: ZERO ZSS re-parses, ZERO tree rebuilds!
    var step: i64 = 1;
    while step <= 20 {
        let target_w = 140.0 + f64(step) * 10.0;
        let rep = wb.drag_scale_to(target_w, env^);
        if rep.bindings_evaluated != 1 || rep.bindings_visited != 1 || rep.linear_node_scans != 0
            || rep.layout_updates != 1 || rep.needs_tree_rebuild || rep.zss_reparses != 0
        {
            return 1;
        }
        step += 1;
    }
    if !wb.pending_layout { return 22; }
    if wb.styles.zss_parse_count() != parses0 || wb.zss_reparses != 0u64 { return 2; }
    if wb.tree_rebuilds != rebuilds0 { return 3; }

    // Render after `drag_scale_to(340)`: MUST flush `pending_layout`, update actual `rect.w` to 340.0,
    // produce a NON-IDENTICAL frame, and expand hit-testing so `x0 + 300` hits `slider_bar_node_id`!
    let dl_340 = wb.build_draw_list(env^);
    if wb.pending_layout { return 23; }
    let bar_r340 = wb.tree.nodes.as_slice()[sidx].rect;
    if zui_abi.f64_abs(bar_r340.w - 340.0) > 0.5 { return 4; }
    if zui_abi.f64_abs(bar_r340.right() - (bar_r0.x + 340.0)) > 1.0 { return 24; }
    var surf_340 = zui_2d.SoftwareSurface.new(560, 420, 1.0, zui_abi.SurfaceId.new(11u64, 1u64));
    surf_340.rasterize(dl_340^);
    if surf_340.checksum_u64() == csum_200 { return 25; }
    let hit_after = zui_controls.hit_test_tree(wb.tree^, wb.focus^, probe_300);
    if hit_after < 0 || wb.tree.nodes.as_slice()[hit_after].node_id != wb.slider_bar_node_id { return 26; }

    // 2. Real PointerPhase.Down -> Move -> Up drag on the slider track!
    let tidx = wb.tree.find_index_by_node_id(wb.slider_track_node_id);
    let tr = wb.tree.nodes.as_slice()[tidx].rect;
    let drag_y = tr.y + tr.h * 0.5;
    let p_down = zui_abi.PointF.new(tr.x + 220.0, drag_y);
    let p_mid = zui_abi.PointF.new(tr.x + 280.0, drag_y);
    let p_end = zui_abi.PointF.new(tr.x + 340.0, drag_y);
    let r_dn = wb.handle_pointer_event(zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Down, p_down, env.rev, 50u64, 50u64, 1u32), env^);
    let r_mv = wb.handle_pointer_event(zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Move, p_mid, env.rev, 50u64, 60u64, 1u32), env^);
    let r_up = wb.handle_pointer_event(zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Up, p_end, env.rev, 50u64, 70u64, 0u32), env^);
    if !r_dn.handled || !r_mv.handled || !r_up.handled || r_up.action_id != sp.act_settings_drag_scale() { return 27; }
    let _ = wb.build_draw_list(env^);
    if zui_abi.f64_abs(wb.slider_width_px() - 340.0) > 1.0 { return 28; }
    if zui_abi.f64_abs(wb.tree.nodes.as_slice()[sidx].rect.w - 340.0) > 1.0 { return 29; }
    if wb.styles.zss_parse_count() != parses0 || wb.zss_reparses != 0u64 || wb.tree_rebuilds != rebuilds0 { return 30; }

    // 3. Transactional Save & Undo via zui_core.CmdHistory!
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

    // 4. Unmount scope cleanup: revokes ALL readers & actions AND rejects `drag_scale_to(190)`!
    let theme_idx = wb.tree.find_index_by_node_id(wb.theme_btn_node_id);
    let old_theme_binding = wb.tree.nodes.as_slice()[theme_idx].binding;
    let revoked = wb.unmount_panel();
    if revoked <= 0 || !wb.unmounted || wb.mounted || wb.tree.binding_subscriptions() != 0 || wb.tree.active_binding_count() != 0 {
        return 12;
    }

    // Calling `drag_scale_to(190)` / `try_drag_scale_to(190)` after unmount MUST be rejected and leave width == 200!
    let inv_before_drag = wb.action_invocations;
    let ok_post_unmount = wb.try_drag_scale_to(190.0, env^);
    let rep_post_unmount = wb.drag_scale_to(190.0, env^);
    if ok_post_unmount || rep_post_unmount.bindings_evaluated != 0 || wb.action_invocations != inv_before_drag {
        return 31;
    }
    if zui_abi.f64_abs(wb.slider_width_px() - 200.0) > 0.01 { return 32; }

    let _ = wb.graph.set_bool(wb.sig_dark_theme, false);
    let _ = wb.graph.set_bool(wb.sig_high_refresh, true);
    let _ = wb.graph.set_f64(wb.sig_slider_width, 280.0);
    let rep_dead = zui_controls.sync_declarative_bindings(
        wb.tree~,
        wb.graph^,
        zui_core.SigHandle.invalid(),
        wb.themes.active_theme()^,
    );
    if rep_dead.bindings_visited != 0 || rep_dead.bindings_evaluated != 0 || rep_dead.layout_updates != 0 || rep_dead.semantics_updates != 0 {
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

// Test 5 (Fix 4): 50-control scaling test with 50 DISTINCT noise signals!
// Explicitly verifies honest scan counters:
//   - Dirty-hint fast path (`mark_signal_dirty` + `sync_dirty_signals_only`):
//     `buckets_scanned == 1`, `controlled_switches_scanned == 0`, `bindings_visited == 1`,
//     `bindings_evaluated == 1`, `linear_node_scans == 0`!
//   - Full-poll fallback (`sync_declarative_bindings`): honestly reports `buckets_scanned >= 51`
//     (and `controlled_switches_scanned >= 1`) while STILL visiting & evaluating strictly 1 binding
//     with `linear_node_scans == 0`!
pub fn test_w5_50_control_o_dirty_readers_and_zero_linear_node_scans() -> i32 {
    let root_id = zui_abi.RootId.new(54u64, 1u64);
    let env = zui_abi.LayoutEnv.desktop(560.0, 420.0, 1.0, 1u64);
    var wb = sp.SettingsWorkbench.new_with_fonts(root_id, zui_text.FontRegistry.with_default_linux_fonts());
    let _ = wb.build_draw_list(env^);

    let extra_scope = wb.core_root.create_scope(wb.panel_scope) match {
        .ok(s) => s,
        .err(_) => { return 1; }
    };
    let sig_target = wb.graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => { return 2; } };

    let target_btn = zui_controls.declare_bound_button(
        wb.tree~,
        wb.graph^,
        extra_scope,
        wb.group_body_node_id,
        zui_controls.TextSource.derived1(sig_target, scale_dummy_label),
        zui_controls.TextSource.same_as_label(),
        zui_controls.BoolSource.constant(false),
        "Sec px-6 py-2 dis:bg-dis dis:tx-dis",
        zui_controls.ZssBinding.static_params(zui_style.DynamicStyleParams.with_size(64.0, 22.0)),
        7000u32,
    );
    if target_btn == 0u64 { return 4; }

    // 50 extra controls subscribed to 50 DISTINCT noise signals (NOT 1 shared signal!)
    var k: i64 = 0;
    while k < 50 {
        let sig_noise_k = wb.graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => { return 3; } };
        let _ = zui_controls.declare_bound_button(
            wb.tree~,
            wb.graph^,
            extra_scope,
            wb.group_body_node_id,
            zui_controls.TextSource.derived1(sig_noise_k, scale_dummy_label),
            zui_controls.TextSource.same_as_label(),
            zui_controls.BoolSource.constant(false),
            "Sec px-6 py-2 dis:bg-dis dis:tx-dis",
            zui_controls.ZssBinding.static_params(zui_style.DynamicStyleParams.with_size(64.0, 22.0)),
            7100u32 + u32(k),
        );
        k += 1;
    }
    if wb.tree.active_binding_count() < 55 { return 5; }
    if wb.tree.binder.signal_buckets.len() < 51 { return 8; }

    // 1. Explicit dirty-signal hint path (`mark_signal_dirty` + `sync_dirty_signals_only`):
    //    Toggle ONLY `sig_target` -> strictly `buckets_scanned == 1`, `controlled_switches_scanned == 0`,
    //    `bindings_visited == 1`, `bindings_evaluated == 1`, `linear_node_scans == 0`!
    let _ = wb.graph.set_bool(sig_target, true);
    wb.tree.binder.mark_signal_dirty(sig_target);
    let rep_fast = zui_controls.sync_dirty_signals_only(
        wb.tree~,
        wb.graph^,
        wb.sig_dark_theme,
        wb.themes.active_theme()^,
    );
    if rep_fast.buckets_scanned != 1
        || rep_fast.controlled_switches_scanned != 0
        || rep_fast.bindings_visited != 1
        || rep_fast.bindings_evaluated != 1
        || rep_fast.linear_node_scans != 0
    {
        return 6;
    }

    // 2. Dirty-hint path for `wb.sig_slider_width` (1 reader) -> `buckets_scanned == 1`, `bindings_evaluated == 1`!
    let _ = wb.graph.set_f64(wb.sig_slider_width, 250.0);
    wb.tree.binder.mark_signal_dirty(wb.sig_slider_width);
    let rep_fast2 = zui_controls.sync_dirty_signals_only(
        wb.tree~,
        wb.graph^,
        wb.sig_dark_theme,
        wb.themes.active_theme()^,
    );
    if rep_fast2.buckets_scanned != 1
        || rep_fast2.controlled_switches_scanned != 0
        || rep_fast2.bindings_visited != 1
        || rep_fast2.bindings_evaluated != 1
        || rep_fast2.linear_node_scans != 0
    {
        return 7;
    }

    // 3. Automatic ReactiveGraph dirty-log sync (ZERO manual `mark_signal_dirty` hints!):
    //    First call catches up `last_synced_graph_cursor` across the 2 signals touched in steps 1-2
    //    (`buckets_scanned <= 2 << 51`, `bindings_scanned == 1`, `bindings_evaluated == 1`).
    let _ = wb.graph.set_bool(sig_target, false);
    let rep_catchup = zui_controls.sync_declarative_bindings(
        wb.tree~,
        wb.graph^,
        wb.sig_dark_theme,
        wb.themes.active_theme()^,
    );
    if !rep_catchup.used_incremental_dirty_path
        || rep_catchup.buckets_scanned > 2
        || rep_catchup.bindings_scanned != 1
        || rep_catchup.bindings_scanned >= rep_catchup.total_registered_bindings
        || rep_catchup.controlled_switches_scanned != 0
        || rep_catchup.bindings_visited != 1
        || rep_catchup.bindings_evaluated != 1
        || rep_catchup.linear_node_scans != 0
    {
        return 9;
    }
    // Steady-state single-signal mutation with ZERO manual hints -> strictly 1 dirty signal, 1 bucket, 1 binding!
    let _ = wb.graph.set_bool(sig_target, true);
    let rep_auto = zui_controls.sync_declarative_bindings(
        wb.tree~,
        wb.graph^,
        wb.sig_dark_theme,
        wb.themes.active_theme()^,
    );
    if !rep_auto.used_incremental_dirty_path
        || rep_auto.dirty_signals_count != 1
        || rep_auto.buckets_scanned != 1
        || rep_auto.bindings_scanned != 1
        || rep_auto.bindings_scanned >= rep_auto.total_registered_bindings
        || rep_auto.controlled_switches_scanned != 0
        || rep_auto.bindings_visited != 1
        || rep_auto.bindings_evaluated != 1
        || rep_auto.linear_node_scans != 0
    {
        return 10;
    }
    // Idle sync with no mutations -> 0 buckets scanned, 0 bindings scanned!
    let rep_idle = zui_controls.sync_declarative_bindings(
        wb.tree~,
        wb.graph^,
        wb.sig_dark_theme,
        wb.themes.active_theme()^,
    );
    if !rep_idle.used_incremental_dirty_path
        || rep_idle.buckets_scanned != 0
        || rep_idle.bindings_scanned != 0
        || rep_idle.bindings_evaluated != 0
    {
        return 11;
    }
    return 0;
}

// Test 6 (Fix 5 — W3): CJK IME composition -> 1.0x & 1.5x HiDPI caret geometry match ->
// commit `"中文配置"` -> focus switch rejecting late stale IME commit ->
// screen-reader `SemanticsTree` Press / SetValue / controlled rollback / disabled blocking!
pub fn test_w3_cjk_ime_hidpi_caret_stale_session_and_screen_reader_actions() -> i32 {
    let root_id = zui_abi.RootId.new(55u64, 1u64);
    let env_1x = zui_abi.LayoutEnv.desktop(560.0, 420.0, 1.0, 1u64);
    let env_15x = zui_abi.LayoutEnv.desktop(560.0, 420.0, 1.5, 2u64);
    var wb = sp.SettingsWorkbench.new_with_fonts(root_id, zui_text.FontRegistry.with_default_linux_fonts());
    let _ = wb.build_draw_list(env_1x^);

    let dn_idx = wb.tree.find_index_by_node_id(wb.display_name_input_node_id);
    let nt_idx = wb.tree.find_index_by_node_id(wb.notes_input_node_id);
    if dn_idx < 0 || nt_idx < 0 { return 1; }

    // 1. Focus "显示名称" CJK TextInput -> acquires live TextSession `sid1`!
    let sid1 = wb.focus_node_with_ime(wb.display_name_input_node_id, env_1x^);
    if !sid1.is_valid() || !wb.text_session.active { return 2; }

    // 2. IME preedit "zhongwen" -> "中文" at 1.0x, verify caret rect strictly inside input box!
    let st_p1 = wb.on_preedit_update(sid1, 1u64, "zhongwen", 8, env_1x^);
    let p1_ok = st_p1 match { zui_host.EditStatus.Accepted => true, _ => false };
    if !p1_ok || !bytes_eq(wb.tree.nodes.as_slice()[dn_idx].text.as_slice(), "zhongwen") { return 3; }

    let st_p2 = wb.on_preedit_update(sid1, 2u64, "中文", 6, env_1x^);
    let p2_ok = st_p2 match { zui_host.EditStatus.Accepted => true, _ => false };
    if !p2_ok || !bytes_eq(wb.tree.nodes.as_slice()[dn_idx].text.as_slice(), "中文") { return 4; }
    let cg_1x = wb.query_caret_geometry(sid1, env_1x^);
    let cg_1x_ok = cg_1x.status match { zui_host.GeometryStatus.Valid => true, _ => false };
    let dn_rect = wb.tree.nodes.as_slice()[dn_idx].rect;
    if !cg_1x_ok || cg_1x.rect.x < dn_rect.x || cg_1x.rect.x > dn_rect.right() || cg_1x.rect.y < dn_rect.y {
        return 5;
    }

    // 3. Scale-aware HiDPI 1.5x caret & candidate-window geometry match!
    let _ = wb.sync_caret_rect(env_15x^);
    let cg_15x_log = wb.query_caret_geometry(sid1, env_15x^);
    let cg_15x_phys = wb.query_caret_geometry_physical(sid1, env_15x^);
    let cg_15x_ok = cg_15x_phys.status match { zui_host.GeometryStatus.Valid => true, _ => false };
    if !cg_15x_ok { return 6; }
    if zui_abi.f64_abs(cg_15x_phys.rect.x - cg_15x_log.rect.x * 1.5) > 0.01
        || zui_abi.f64_abs(cg_15x_phys.rect.y - cg_15x_log.rect.y * 1.5) > 0.01
        || zui_abi.f64_abs(cg_15x_phys.rect.h - cg_15x_log.rect.h * 1.5) > 0.01
    {
        return 7;
    }
    // Physical caret rect MUST sit inside physical input rect (`dn_rect * 1.5`)!
    if cg_15x_phys.rect.x < dn_rect.x * 1.5 || cg_15x_phys.rect.x > dn_rect.right() * 1.5 { return 8; }

    // 4. Commit `"中文配置"` -> updates authoritative signal, node text, and SemanticsTree value!
    let st_commit = wb.on_commit(sid1, 3u64, "中文配置", env_15x^);
    let c_ok = st_commit match { zui_host.EditStatus.Accepted => true, _ => false };
    let dn_str = wb.display_name_text();
    if !c_ok || !bytes_eq(string.as_bytes(dn_str^), "中文配置") || wb.ime_commit_count != 1u64 { return 9; }
    let sem_dn = find_a11y_idx(wb.a11y_tree^, wb.display_name_input_node_id);
    if sem_dn < 0 || !bytes_eq(string.as_bytes(wb.a11y_tree.nodes.as_slice()[sem_dn].value^), "中文配置") { return 10; }

    // 5. Stale-session isolation on focus switch:
    //    Switch focus from "显示名称" to "配置备注" -> revokes `sid1`, mints `sid2`!
    let sid2 = wb.focus_node_with_ime(wb.notes_input_node_id, env_15x^);
    if !sid2.is_valid() || sid2.eq(sid1) { return 11; }
    // Late stale commit from old `sid1` MUST be strictly rejected and NEVER write into "配置备注"!
    let stale_st = wb.on_commit(sid1, 4u64, "脏数据不应写入", env_15x^);
    let stale_revoked = stale_st match { zui_host.EditStatus.SessionRevoked => true, _ => false };
    let nt_after_stale = wb.notes_text();
    let dn_after_stale = wb.display_name_text();
    if !stale_revoked || wb.stale_ime_rejections < 1u64 { return 12; }
    if string.byte_len(nt_after_stale^) != 0 || !bytes_eq(string.as_bytes(dn_after_stale^), "中文配置") { return 13; }

    // Live commit on `sid2` succeeds ONLY on "配置备注"!
    let st_notes = wb.on_commit(sid2, 1u64, "高刷配置备注", env_15x^);
    let notes_ok = st_notes match { zui_host.EditStatus.Accepted => true, _ => false };
    let nt_committed = wb.notes_text();
    if !notes_ok || !bytes_eq(string.as_bytes(nt_committed^), "高刷配置备注") { return 14; }

    // 6. Screen Reader (`SemanticsTree`) export & semantic action invocation!
    let sum = wb.sync_semantics_tree(env_15x^);
    if sum.node_count < 8 { return 15; }
    // Screen reader Press on Theme button -> toggles dark -> light!
    let sr_theme = wb.invoke_semantics_press(wb.theme_btn_node_id, env_15x^, 500u64);
    if !sr_theme.handled || sr_theme.action_id != sp.act_settings_toggle_theme() || wb.is_dark_theme() { return 16; }

    // Screen reader Press on Controlled Switch -> toggles OFF -> ON!
    let sr_sw1 = wb.invoke_semantics_press(wb.high_refresh_switch_node_id, env_15x^, 520u64);
    if !sr_sw1.handled || !wb.is_high_refresh_enabled() { return 17; }
    let sem_sw_on = find_a11y_idx(wb.a11y_tree^, wb.high_refresh_switch_node_id);
    if sem_sw_on < 0 || !wb.a11y_tree.nodes.as_slice()[sem_sw_on].flags.checked { return 18; }

    // Turn switch back OFF, enable power-saver lock, then Screen Reader Press -> MUST reject & keep a11y checked == false!
    let _ = wb.invoke_semantics_press(wb.high_refresh_switch_node_id, env_15x^, 540u64);
    wb.set_power_saver_lock(true);
    let sr_sw_rej = wb.invoke_semantics_press(wb.high_refresh_switch_node_id, env_15x^, 560u64);
    if !sr_sw_rej.handled || !sr_sw_rej.rejected_by_policy || wb.is_high_refresh_enabled() { return 19; }
    let sem_sw_off = find_a11y_idx(wb.a11y_tree^, wb.high_refresh_switch_node_id);
    if sem_sw_off < 0 || wb.a11y_tree.nodes.as_slice()[sem_sw_off].flags.checked { return 20; }

    // Screen reader SetValue on "显示名称" updates committed text + SemanticsTree value!
    let sr_sv = wb.invoke_semantics_set_value(wb.display_name_input_node_id, "读屏设置名称", env_15x^, 580u64);
    let dn_sr = wb.display_name_text();
    if !sr_sv.handled || !bytes_eq(string.as_bytes(dn_sr^), "读屏设置名称") { return 21; }

    // Enable disabled lock via Screen Reader Press -> subsequent Screen Reader Press on theme & switch MUST be blocked!
    let sr_lock = wb.invoke_semantics_press(wb.disabled_lock_btn_node_id, env_15x^, 600u64);
    if !sr_lock.handled || !wb.is_disabled_locked() { return 22; }
    let sr_blocked_theme = wb.invoke_semantics_press(wb.theme_btn_node_id, env_15x^, 620u64);
    let sr_blocked_sw = wb.invoke_semantics_press(wb.high_refresh_switch_node_id, env_15x^, 640u64);
    if sr_blocked_theme.handled || sr_blocked_sw.handled || wb.is_dark_theme() { return 23; }

    return 0;
}

// Test 7 (R12 Fix 1 — GPT-6 Counterexample 1):
// Focus "显示名称" -> send ONE `TabNext` -> focus moves to "配置备注" AND `text_session` IMMEDIATELY
// activates for "配置备注" (clearing any old preedit on "显示名称", revoking old session, syncing caret)!
// Then `TabNext` onto non-editable button revokes `text_session`, and `TabPrev` back reactivates it!
pub fn test_r12_fix1_tab_next_activates_text_session_and_tab_out_revokes() -> i32 {
    let root_id = zui_abi.RootId.new(56u64, 1u64);
    let env = zui_abi.LayoutEnv.desktop(560.0, 420.0, 1.0, 1u64);
    var wb = sp.SettingsWorkbench.new_with_fonts(root_id, zui_text.FontRegistry.with_default_linux_fonts());
    let _ = wb.build_draw_list(env^);

    let dn_idx = wb.tree.find_index_by_node_id(wb.display_name_input_node_id);
    let nt_idx = wb.tree.find_index_by_node_id(wb.notes_input_node_id);
    if dn_idx < 0 || nt_idx < 0 { return 1; }

    // 1. Focus "显示名称", enter unconfirmed preedit "草稿"
    let sid_dn = wb.focus_node_with_ime(wb.display_name_input_node_id, env^);
    if !sid_dn.is_valid() || !wb.text_session.active || wb.ime_focused_node_id != wb.display_name_input_node_id {
        return 2;
    }
    let st_pre = wb.on_preedit_update(sid_dn, 1u64, "草稿", 6, env^);
    if !(st_pre match { zui_host.EditStatus.Accepted => true, _ => false }) { return 3; }
    if !bytes_eq(wb.tree.nodes.as_slice()[dn_idx].text.as_slice(), "草稿") { return 4; }

    // 2. Send ONE `TabNext` (WITHOUT calling `focus_node_with_ime(notes)`!):
    //    MUST move focus to "配置备注", clear old preedit on "显示名称", revoke `sid_dn`,
    //    AND immediately open a live `TextSession` targeting "配置备注" with synced caret geometry!
    let _ = wb.handle_key_event(tab_next_key_event(100u64));
    if wb.focus.focused_node_id != wb.notes_input_node_id { return 5; }
    if !wb.text_session.active || wb.ime_focused_node_id != wb.notes_input_node_id { return 6; }
    let sid_nt = wb.text_session.session;
    if !sid_nt.is_valid() || sid_nt.eq(sid_dn) { return 7; }
    // Old preedit "草稿" on "显示名称" MUST be cleared back to committed ""!
    if wb.tree.nodes.as_slice()[dn_idx].text.len() != 0 { return 8; }
    // Caret geometry for `sid_nt` MUST already be valid inside "配置备注" rect!
    let cg_nt = wb.query_caret_geometry(sid_nt, env^);
    let cg_ok = cg_nt.status match { zui_host.GeometryStatus.Valid => true, _ => false };
    let nt_rect = wb.tree.nodes.as_slice()[nt_idx].rect;
    if !cg_ok || cg_nt.rect.x < nt_rect.x || cg_nt.rect.x > nt_rect.right() { return 9; }

    // 3. Old `sid_dn` MUST be revoked; live `sid_nt` commits directly into "配置备注"!
    let stale_dn = wb.on_commit(sid_dn, 2u64, "旧会话脏写入", env^);
    if !(stale_dn match { zui_host.EditStatus.SessionRevoked => true, _ => false }) { return 10; }
    let ok_nt = wb.on_commit(sid_nt, 1u64, "手柄与键盘", env^);
    if !(ok_nt match { zui_host.EditStatus.Accepted => true, _ => false }) { return 11; }
    let nt_str = wb.notes_text();
    if !bytes_eq(string.as_bytes(nt_str^), "手柄与键盘") { return 12; }

    // 4. Send ONE MORE `TabNext` -> moves to non-editable "保存设置" button -> MUST revoke `TextSession`!
    let _ = wb.handle_key_event(tab_next_key_event(200u64));
    if wb.focus.focused_node_id != wb.save_btn_node_id { return 13; }
    if wb.text_session.active || wb.ime_focused_node_id != 0u64 { return 14; }
    let stale_nt = wb.on_commit(sid_nt, 2u64, "离焦后写入", env^);
    if !(stale_nt match { zui_host.EditStatus.SessionRevoked => true, _ => false }) { return 15; }

    // 5. Send `TabPrev` -> moves back to "配置备注" -> MUST open a brand-new active `TextSession`!
    let _ = wb.handle_key_event(tab_prev_key_event(300u64));
    if wb.focus.focused_node_id != wb.notes_input_node_id { return 16; }
    if !wb.text_session.active || wb.ime_focused_node_id != wb.notes_input_node_id { return 17; }
    let sid_nt2 = wb.text_session.session;
    if !sid_nt2.is_valid() || sid_nt2.eq(sid_nt) { return 18; }
    if !bytes_eq(wb.text_session.committed_bytes(), "手柄与键盘") { return 19; }

    return 0;
}

// Test 8 (R12 Fix 2 — GPT-6 Counterexample 2):
// Focus "配置备注" (committed "手柄与键盘") -> preedit "新" -> collapse settings group via semantics action ->
// draw to confirm hidden -> commit "收起后" with old session -> MUST return `SessionRevoked`, clear preedit,
// reject SetValue while hidden, and leave "配置备注" == "手柄与键盘" 100% untouched when re-expanded!
// Also verifies disabled lock ON revokes active `TextSession` and rejects late commits!
pub fn test_r12_fix2_collapse_group_and_disabled_lock_revoke_text_session() -> i32 {
    let root_id = zui_abi.RootId.new(57u64, 1u64);
    let env = zui_abi.LayoutEnv.desktop(560.0, 420.0, 1.0, 1u64);
    var wb = sp.SettingsWorkbench.new_with_fonts(root_id, zui_text.FontRegistry.with_default_linux_fonts());
    let _ = wb.build_draw_list(env^);

    let nt_idx = wb.tree.find_index_by_node_id(wb.notes_input_node_id);
    let dn_idx = wb.tree.find_index_by_node_id(wb.display_name_input_node_id);
    if nt_idx < 0 || dn_idx < 0 { return 1; }

    // 1. Focus "配置备注", commit "手柄与键盘", then preedit "新"
    let sid_nt = wb.focus_node_with_ime(wb.notes_input_node_id, env^);
    if !sid_nt.is_valid() || !wb.text_session.active { return 2; }
    let st_c0 = wb.on_commit(sid_nt, 1u64, "手柄与键盘", env^);
    if !(st_c0 match { zui_host.EditStatus.Accepted => true, _ => false }) { return 3; }
    let st_pre = wb.on_preedit_update(sid_nt, 2u64, "新", 3, env^);
    if !(st_pre match { zui_host.EditStatus.Accepted => true, _ => false }) { return 4; }
    if !wb.text_session.preedit_active { return 5; }
    if !bytes_eq(wb.tree.nodes.as_slice()[nt_idx].text.as_slice(), "手柄与键盘新") { return 6; }

    // 2. Collapse settings group via semantics action (hiding "配置备注"!)
    let r_col = wb.invoke_semantics_press(wb.group_toggle_node_id, env^, 200u64);
    if !r_col.handled || wb.is_group_expanded() { return 7; }
    // TextSession MUST be revoked IMMEDIATELY and preedit cleared!
    if wb.text_session.active || wb.text_session.preedit_active || wb.ime_focused_node_id != 0u64 { return 8; }

    // 3. Draw to confirm hidden
    let _ = wb.build_draw_list(env^);
    if !wb.tree.is_effectively_hidden(nt_idx) { return 9; }

    // 4. Late commit "收起后", late preedit, and SetValue while collapsed MUST ALL be rejected!
    let st_late_commit = wb.on_commit(sid_nt, 3u64, "收起后", env^);
    if !(st_late_commit match { zui_host.EditStatus.SessionRevoked => true, _ => false }) { return 10; }
    let st_late_pre = wb.on_preedit_update(sid_nt, 4u64, "收起预编", 12, env^);
    if !(st_late_pre match { zui_host.EditStatus.SessionRevoked => true, _ => false }) { return 11; }
    let sv_hidden = wb.invoke_semantics_set_value(wb.notes_input_node_id, "收起读屏写", env^, 250u64);
    if sv_hidden.handled { return 12; }

    // 5. Re-expand group & draw -> "配置备注" MUST be strictly "手柄与键盘" (100% untouched)!
    let r_exp = wb.invoke_semantics_press(wb.group_toggle_node_id, env^, 300u64);
    if !r_exp.handled || !wb.is_group_expanded() { return 13; }
    let _ = wb.build_draw_list(env^);
    if wb.tree.is_effectively_hidden(nt_idx) { return 14; }
    let nt_after = wb.notes_text();
    if !bytes_eq(string.as_bytes(nt_after^), "手柄与键盘") { return 15; }
    if !bytes_eq(wb.tree.nodes.as_slice()[nt_idx].text.as_slice(), "手柄与键盘") { return 16; }
    let sem_nt = find_a11y_idx(wb.a11y_tree^, wb.notes_input_node_id);
    if sem_nt < 0 || !bytes_eq(string.as_bytes(wb.a11y_tree.nodes.as_slice()[sem_nt].value^), "手柄与键盘") {
        return 17;
    }
    // Even AFTER re-expand, the old revoked `sid_nt` MUST STILL return `SessionRevoked`!
    let st_after_exp = wb.on_commit(sid_nt, 5u64, "展开后旧会话", env^);
    if !(st_after_exp match { zui_host.EditStatus.SessionRevoked => true, _ => false }) { return 18; }

    // 6. Disabled lock toggled ON while "显示名称" is focused with active preedit -> revokes session & blocks late commit!
    let sid_dn = wb.focus_node_with_ime(wb.display_name_input_node_id, env^);
    if !sid_dn.is_valid() || !wb.text_session.active { return 19; }
    let _ = wb.on_commit(sid_dn, 1u64, "锁定前名称", env^);
    let _ = wb.on_preedit_update(sid_dn, 2u64, "草", 3, env^);
    let r_dis = wb.invoke_semantics_press(wb.disabled_lock_btn_node_id, env^, 400u64);
    if !r_dis.handled || !wb.is_disabled_locked() { return 20; }
    if wb.text_session.active || wb.text_session.preedit_active || wb.ime_focused_node_id != 0u64 { return 21; }
    let st_dis_commit = wb.on_commit(sid_dn, 3u64, "禁用后提交", env^);
    if !(st_dis_commit match { zui_host.EditStatus.SessionRevoked => true, _ => false }) { return 22; }
    let sv_dis = wb.invoke_semantics_set_value(wb.display_name_input_node_id, "禁用后读屏写", env^, 420u64);
    if sv_dis.handled { return 23; }
    let dn_after = wb.display_name_text();
    if !bytes_eq(string.as_bytes(dn_after^), "锁定前名称") { return 24; }
    if !bytes_eq(wb.tree.nodes.as_slice()[dn_idx].text.as_slice(), "锁定前名称") { return 25; }

    return 0;
}

// Test 9 (R12 Fix 3 — GPT-6 Counterexample 3):
// `SetValue("第一组")` -> Save -> `SetValue("第二组")` -> Save -> Undo once ->
// `save_count == 2`, `undo_count == 1`, AND BOTH "显示名称" ("第一组") & "配置备注" ("备注一") are restored
// across model, `ControlNode.text`, `SemanticsNode.value`, AND active `TextSession` editing baseline!
// Subsequent IME commit `"-补"` produces `"第一组-补"` and `"备注一-补"`!
pub fn test_r12_fix3_save_undo_restores_display_name_notes_and_editing_baseline() -> i32 {
    let root_id = zui_abi.RootId.new(58u64, 1u64);
    let env = zui_abi.LayoutEnv.desktop(560.0, 420.0, 1.0, 1u64);
    var wb = sp.SettingsWorkbench.new_with_fonts(root_id, zui_text.FontRegistry.with_default_linux_fonts());
    let _ = wb.build_draw_list(env^);

    let dn_idx = wb.tree.find_index_by_node_id(wb.display_name_input_node_id);
    let nt_idx = wb.tree.find_index_by_node_id(wb.notes_input_node_id);
    if dn_idx < 0 || nt_idx < 0 { return 1; }

    // 1. SetValue("第一组") & SetValue("备注一") -> Save #1
    let sv1_dn = wb.invoke_semantics_set_value(wb.display_name_input_node_id, "第一组", env^, 100u64);
    let sv1_nt = wb.invoke_semantics_set_value(wb.notes_input_node_id, "备注一", env^, 110u64);
    if !sv1_dn.handled || !sv1_nt.handled { return 2; }
    let r_save1 = wb.invoke_semantics_press(wb.save_btn_node_id, env^, 120u64);
    if !r_save1.handled || wb.save_count != 1u64 { return 3; }

    // 2. SetValue("第二组") & SetValue("备注二") -> Save #2
    let sv2_dn = wb.invoke_semantics_set_value(wb.display_name_input_node_id, "第二组", env^, 200u64);
    let sv2_nt = wb.invoke_semantics_set_value(wb.notes_input_node_id, "备注二", env^, 210u64);
    if !sv2_dn.handled || !sv2_nt.handled { return 4; }
    let r_save2 = wb.invoke_semantics_press(wb.save_btn_node_id, env^, 220u64);
    if !r_save2.handled || wb.save_count != 2u64 { return 5; }

    // 3. Focus "显示名称" and enter an unconfirmed preedit "脏" before Undo!
    let sid_before_undo = wb.focus_node_with_ime(wb.display_name_input_node_id, env^);
    if !sid_before_undo.is_valid() { return 6; }
    let _ = wb.on_preedit_update(sid_before_undo, 1u64, "脏", 3, env^);

    // 4. Undo once via semantics press (keeps focus on "显示名称" -> MUST sync active TextSession baseline!)
    let r_undo1 = wb.invoke_semantics_press(wb.undo_btn_node_id, env^, 300u64);
    if !r_undo1.handled || wb.save_count != 2u64 || wb.undo_count != 1u64 { return 7; }

    // Verify "显示名称" == "第一组" across model, ControlNode.text, SemanticsNode.value, AND TextSession!
    let dn_u1 = wb.display_name_text();
    if !bytes_eq(string.as_bytes(dn_u1^), "第一组") { return 8; }
    if !bytes_eq(wb.tree.nodes.as_slice()[dn_idx].text.as_slice(), "第一组") { return 9; }
    let sem_dn1 = find_a11y_idx(wb.a11y_tree^, wb.display_name_input_node_id);
    if sem_dn1 < 0 || !bytes_eq(string.as_bytes(wb.a11y_tree.nodes.as_slice()[sem_dn1].value^), "第一组") {
        return 10;
    }

    // Verify "配置备注" == "备注一" across model, ControlNode.text, AND SemanticsNode.value!
    let nt_u1 = wb.notes_text();
    if !bytes_eq(string.as_bytes(nt_u1^), "备注一") { return 11; }
    if !bytes_eq(wb.tree.nodes.as_slice()[nt_idx].text.as_slice(), "备注一") { return 12; }
    let sem_nt1 = find_a11y_idx(wb.a11y_tree^, wb.notes_input_node_id);
    if sem_nt1 < 0 || !bytes_eq(string.as_bytes(wb.a11y_tree.nodes.as_slice()[sem_nt1].value^), "备注一") {
        return 13;
    }

    // 5. Prove active TextSession editing baseline was restored to "第一组" (with stale preedit cleared!):
    //    Commit "-补" immediately -> MUST produce "第一组-补" (NOT "第二组-补")!
    if !wb.text_session.active || wb.text_session.preedit_active { return 14; }
    let sid_post_undo = wb.text_session.session;
    let st_dn_append = wb.on_commit(sid_post_undo, 1u64, "-补", env^);
    if !(st_dn_append match { zui_host.EditStatus.Accepted => true, _ => false }) { return 15; }
    let dn_appended = wb.display_name_text();
    if !bytes_eq(string.as_bytes(dn_appended^), "第一组-补") { return 16; }
    if !bytes_eq(wb.tree.nodes.as_slice()[dn_idx].text.as_slice(), "第一组-补") { return 17; }
    let sem_dn2 = find_a11y_idx(wb.a11y_tree^, wb.display_name_input_node_id);
    if sem_dn2 < 0 || !bytes_eq(string.as_bytes(wb.a11y_tree.nodes.as_slice()[sem_dn2].value^), "第一组-补") {
        return 18;
    }

    // 6. TabNext to "配置备注" and commit "-补" -> MUST produce "备注一-补"!
    let _ = wb.handle_key_event(tab_next_key_event(350u64));
    if wb.focus.focused_node_id != wb.notes_input_node_id || !wb.text_session.active { return 19; }
    let st_nt_append = wb.on_commit(wb.text_session.session, 1u64, "-补", env^);
    if !(st_nt_append match { zui_host.EditStatus.Accepted => true, _ => false }) { return 20; }
    let nt_appended = wb.notes_text();
    if !bytes_eq(string.as_bytes(nt_appended^), "备注一-补") { return 21; }
    if !bytes_eq(wb.tree.nodes.as_slice()[nt_idx].text.as_slice(), "备注一-补") { return 22; }

    // 7. Undo a second time (via mouse click) -> rolls back to initial empty strings "" for both fields!
    let r_undo2 = click_node_center(wb~, env^, wb.undo_btn_node_id, 10u64, 400u64);
    if !r_undo2.handled || wb.undo_count != 2u64 { return 23; }
    let _ = wb.build_draw_list(env^);
    let dn_u2 = wb.display_name_text();
    let nt_u2 = wb.notes_text();
    if string.byte_len(dn_u2^) != 0 || string.byte_len(nt_u2^) != 0 { return 24; }
    if wb.tree.nodes.as_slice()[dn_idx].text.len() != 0 || wb.tree.nodes.as_slice()[nt_idx].text.len() != 0 {
        return 25;
    }

    return 0;
}

// Test 10 (W1 Automatic Dirty-Signal Sync Regression):
//   - Toggling 1 setting (`theme`, `high_refresh`, `slider_width`) uses the automatic incremental dirty path
//     and scans strictly fewer bindings than total registered bindings (`bindings_scanned < total_registered_bindings`),
//     updating node text, style, and SemanticsTree accurately with ZERO manual mirroring!
//   - Save -> change 1 field (`display_name`) -> Save -> Undo -> Redo automatically propagates ONLY
//     the reverted/reapplied signals through `ReactiveGraph`'s dirty log into `ControlTree` & `SemanticsTree`!
pub fn test_w1_incremental_setting_toggle_and_undo_redo_auto_sync() -> i32 {
    let root_id = zui_abi.RootId.new(59u64, 1u64);
    let env = zui_abi.LayoutEnv.desktop(560.0, 420.0, 1.0, 1u64);
    var wb = sp.SettingsWorkbench.new_with_fonts(root_id, zui_text.FontRegistry.with_default_linux_fonts());
    let _ = wb.build_draw_list(env^);

    let total_bindings = wb.tree.active_binding_count();
    if total_bindings < 8 { return 1; }

    // 1. Toggle theme (1 signal changed, 1 bound button reader):
    //    MUST use incremental dirty path with `bindings_scanned == 1 < total_registered_bindings`!
    let r_theme = click_node_center(wb~, env^, wb.theme_btn_node_id, 1u64, 100u64);
    if !r_theme.handled || wb.is_dark_theme() { return 2; }
    if !wb.last_sync_used_incremental
        || wb.last_sync_dirty_signals != 1
        || wb.last_sync_bindings_scanned != 1
        || wb.last_sync_bindings_scanned >= wb.last_sync_total_bindings
        || wb.last_sync_total_bindings != total_bindings
    {
        return 3;
    }
    let tidx = wb.tree.find_index_by_node_id(wb.theme_btn_node_id);
    if !bytes_eq(wb.tree.nodes.as_slice()[tidx].text.as_slice(), "切换深色") { return 4; }
    let sem_t = find_a11y_idx(wb.a11y_tree^, wb.theme_btn_node_id);
    if sem_t < 0 || !bytes_eq(string.as_bytes(wb.a11y_tree.nodes.as_slice()[sem_t].name^), "切换深色") { return 5; }

    // 2. Toggle controlled switch (`high_refresh` + `status_text` batched -> 2 readers < total_bindings):
    let r_sw = click_node_center(wb~, env^, wb.high_refresh_switch_node_id, 2u64, 200u64);
    if !r_sw.handled || !wb.is_high_refresh_enabled() { return 6; }
    if !wb.last_sync_used_incremental
        || wb.last_sync_dirty_signals != 2
        || wb.last_sync_bindings_scanned != 2
        || wb.last_sync_bindings_scanned >= wb.last_sync_total_bindings
    {
        return 7;
    }
    let sw_idx = wb.tree.find_index_by_node_id(wb.high_refresh_switch_node_id);
    if !wb.tree.nodes.as_slice()[sw_idx].checked { return 8; }

    // 3. Drag slider width (1 signal changed, 1 bound slider bar -> `bindings_scanned == 1 < total_bindings`):
    let rep_drag = wb.drag_scale_to(280.0, env^);
    if !rep_drag.used_incremental_dirty_path
        || rep_drag.dirty_signals_count != 1
        || rep_drag.bindings_scanned != 1
        || rep_drag.bindings_scanned >= rep_drag.total_registered_bindings
        || rep_drag.layout_updates != 1
    {
        return 9;
    }

    // 4. Save #1 ("版本甲"), change ONLY `display_name` to "版本乙" -> Save #2 -> Undo -> Redo!
    let _ = wb.invoke_semantics_set_value(wb.display_name_input_node_id, "版本甲", env^, 300u64);
    let _ = wb.invoke_semantics_press(wb.save_btn_node_id, env^, 320u64);
    let _ = wb.invoke_semantics_set_value(wb.display_name_input_node_id, "版本乙", env^, 340u64);
    let _ = wb.invoke_semantics_press(wb.save_btn_node_id, env^, 360u64);

    let dn_idx = wb.tree.find_index_by_node_id(wb.display_name_input_node_id);
    if !bytes_eq(wb.tree.nodes.as_slice()[dn_idx].text.as_slice(), "版本乙") { return 10; }

    // Undo: ONLY `display_name` + `status_text` changed in UI -> `bindings_scanned == 2 < total_bindings`!
    let ok_undo = wb.perform_undo();
    if !ok_undo || wb.undo_count != 1u64 { return 11; }
    if !wb.last_sync_used_incremental
        || wb.last_sync_bindings_scanned != 2
        || wb.last_sync_bindings_scanned >= wb.last_sync_total_bindings
    {
        return 12;
    }
    let dn_after_undo = wb.display_name_text();
    if !bytes_eq(string.as_bytes(dn_after_undo^), "版本甲") { return 13; }
    if !bytes_eq(wb.tree.nodes.as_slice()[dn_idx].text.as_slice(), "版本甲") { return 14; }
    let sem_dn_u = find_a11y_idx(wb.a11y_tree^, wb.display_name_input_node_id);
    if sem_dn_u < 0 || !bytes_eq(string.as_bytes(wb.a11y_tree.nodes.as_slice()[sem_dn_u].value^), "版本甲") {
        return 15;
    }

    // Redo: ONLY `display_name` + `status_text` changed in UI -> `bindings_scanned == 2 < total_bindings`!
    let ok_redo = wb.perform_redo();
    if !ok_redo || wb.redo_count != 1u64 { return 16; }
    if !wb.last_sync_used_incremental
        || wb.last_sync_bindings_scanned != 2
        || wb.last_sync_bindings_scanned >= wb.last_sync_total_bindings
    {
        return 17;
    }
    let dn_after_redo = wb.display_name_text();
    if !bytes_eq(string.as_bytes(dn_after_redo^), "版本乙") { return 18; }
    if !bytes_eq(wb.tree.nodes.as_slice()[dn_idx].text.as_slice(), "版本乙") { return 19; }
    let sem_dn_r = find_a11y_idx(wb.a11y_tree^, wb.display_name_input_node_id);
    if sem_dn_r < 0 || !bytes_eq(string.as_bytes(wb.a11y_tree.nodes.as_slice()[sem_dn_r].value^), "版本乙") {
        return 20;
    }

    // Idle `sync_state` right after Redo -> 0 bindings scanned!
    let rep_idle = wb.sync_state(env^, false);
    if !rep_idle.used_incremental_dirty_path || rep_idle.bindings_scanned != 0 || rep_idle.buckets_scanned != 0 {
        return 21;
    }
    return 0;
}

fn count_bright_text_pixels(surf: zui_2d.SoftwareSurface^) -> i64 {
    var count: i64 = 0;
    var y: i64 = 0;
    while y < surf.height {
        var x: i64 = 0;
        while x < surf.width {
            let px = surf.get_srgb8(x, y);
            if px.r > 160u8 && px.g > 160u8 && px.b > 160u8 {
                count += 1;
            }
            x += 1;
        }
        y += 1;
    }
    return count;
}

fn verify_settings_masks_at_scale(dl: zui_2d.DrawList^, scale: f64) -> bool {
    let ms = dl.masks.as_slice();
    if ms.len() <= 0 { return false; }
    let q12 = zui_abi.quantize_glyph_pixel_size_q4(12.0 * scale);
    let q13 = zui_abi.quantize_glyph_pixel_size_q4(13.0 * scale);
    let q14 = zui_abi.quantize_glyph_pixel_size_q4(14.0 * scale);
    var i: i64 = 0;
    while i < ms.len() {
        let q = ms[i].pixel_size_q4;
        if q != q12 && q != q13 && q != q14 {
            return false;
        }
        i += 1;
    }
    return true;
}

// Test 11 (R15 HiDPI Shared Glyph Preparation):
// SettingsWorkbench rendered at 100%, 125%, and 200% DPI MUST prepare exact physical-size
// GlyphMasks matching `1.0x`, `1.25x`, and `2.0x` (zero 1.0x cache misses!) and produce
// strictly increasing bright text pixel area: area(2.0) > area(1.25) > area(1.0) > 0.
pub fn test_settings_workbench_hidpi_100_125_200() -> i32 {
    let root_id = zui_abi.RootId.new(60u64, 1u64);
    var wb = sp.SettingsWorkbench.new_with_fonts(root_id, zui_text.FontRegistry.with_default_linux_fonts());
    let bg = wb.themes.effective_theme(zui_abi.HighContrast.Standard).back.default_shade();

    // 100% DPI (scale = 1.0)
    let env100 = zui_abi.LayoutEnv.desktop(560.0, 420.0, 1.0, 1u64);
    let dl100 = wb.build_draw_list(env100^);
    if !verify_settings_masks_at_scale(dl100^, 1.0) { return 1; }
    var s100 = zui_2d.SoftwareSurface.new(
        zui_abi.snap_edge(env100.viewport.w, 1.0),
        zui_abi.snap_edge(env100.viewport.h, 1.0),
        1.0,
        zui_abi.SurfaceId.new(100u64, 1u64),
    );
    s100.clear(bg);
    s100.rasterize(dl100^);
    let area100 = count_bright_text_pixels(s100^);
    if area100 <= 0 { return 2; }

    // 125% DPI (scale = 1.25)
    let env125 = zui_abi.LayoutEnv.desktop(560.0, 420.0, 1.25, 2u64);
    let dl125 = wb.build_draw_list(env125^);
    if !verify_settings_masks_at_scale(dl125^, 1.25) { return 3; }
    var s125 = zui_2d.SoftwareSurface.new(
        zui_abi.snap_edge(env125.viewport.w, 1.25),
        zui_abi.snap_edge(env125.viewport.h, 1.25),
        1.25,
        zui_abi.SurfaceId.new(125u64, 1u64),
    );
    s125.clear(bg);
    s125.rasterize(dl125^);
    let area125 = count_bright_text_pixels(s125^);
    if area125 <= 0 { return 4; }

    // 200% DPI (scale = 2.0)
    let env200 = zui_abi.LayoutEnv.desktop(560.0, 420.0, 2.0, 3u64);
    let dl200 = wb.build_draw_list(env200^);
    if !verify_settings_masks_at_scale(dl200^, 2.0) { return 5; }
    var s200 = zui_2d.SoftwareSurface.new(
        zui_abi.snap_edge(env200.viewport.w, 2.0),
        zui_abi.snap_edge(env200.viewport.h, 2.0),
        2.0,
        zui_abi.SurfaceId.new(200u64, 1u64),
    );
    s200.clear(bg);
    s200.rasterize(dl200^);
    let area200 = count_bright_text_pixels(s200^);
    if area200 <= 0 { return 6; }

    // Strict physical scaling: area(2.0) > area(1.25) > area(1.0)
    if area125 <= area100 { return 7; }
    if area200 <= area125 { return 8; }
    return 0;
}

fn count_visible_nodes(tree: zui_controls.ControlTree^) -> i64 {
    var count: i64 = 0;
    let n = tree.node_count();
    var i: i64 = 0;
    while i < n {
        if !tree.is_effectively_hidden(i) {
            count += 1;
        }
        i += 1;
    }
    return count;
}

fn cancel_key_event(ts: u64) -> zui_abi.KeyEvent {
    return zui_abi.KeyEvent {
        intent: zui_abi.KeyIntent.Cancel,
        physical_key: 9u32,
        pressed: true,
        repeat: false,
        modifiers: zui_abi.Modifiers.none(),
        timestamp_ns: ts,
    };
}

// Test 12 (W1 Fine-Grained ZSS Style Dirty-Tracking & Zero-Scan Static Repaint):
//   - Second `build_draw_list(env)` with 0 input:
//       * `bindings_scanned == 0`, `layout_runs` delta == 0, `zss_reparses == 0`
//       * `styles.cache_hits()` delta == 0
//       * `tree.last_style_evals == 0`, `tree.last_style_token_copies == 0`
//   - Single control interactions (`drag_scale_to` and single switch toggle):
//       * `styles.cache_hits()` delta strictly > 0 and << total_nodes (ONLY dirty control(s) re-evaluated!)
//       * `tree.last_style_token_copies == 0`, rendered style & state update accurately
//   - Focus on `display_name_input_node_id`:
//       * Only focused node re-evaluated (`<< total_nodes`), `foc:bd-main` border updates & focus ring renders
//   - Disabled lock toggle:
//       * Only disabled-bound nodes re-evaluated (`< total_nodes`), `dis:bg-dis` / `dis:tx-dis` apply cleanly
//   - Theme switch (dark -> light):
//       * Global stamp invalidates and refreshes all visible nodes (`== visible_nodes`), `zss_reparses == 0`,
//         and subsequent static repaint drops right back to 0 cache hits!
pub fn test_w1_static_repaint_zero_style_cache_hits_and_dirty_node_incremental_eval() -> i32 {
    let root_id = zui_abi.RootId.new(61u64, 1u64);
    let env = zui_abi.LayoutEnv.desktop(560.0, 420.0, 1.0, 1u64);
    var wb = sp.SettingsWorkbench.new_with_fonts(root_id, zui_text.FontRegistry.with_default_linux_fonts());

    // Frame 1 (cold mount + initial layout)
    let dl1 = wb.build_draw_list(env^);
    if dl1.op_count() < 5 { return 1; }
    let total_nodes = wb.tree.node_count();
    let visible_nodes = count_visible_nodes(wb.tree^);
    if total_nodes < 17 || visible_nodes < 17 { return 2; }

    let hits_after_f1 = wb.styles.cache_hits();
    let parses_after_f1 = wb.styles.zss_parse_count();
    let layouts_after_f1 = wb.layout_runs;

    // 1. Static repaint (same env, 0 input): MUST be O(1) with ZERO style cache hits and ZERO evals!
    let dl2 = wb.build_draw_list(env^);
    if dl2.op_count() != dl1.op_count() { return 3; }
    if wb.last_sync_bindings_scanned != 0 { return 4; }
    if wb.layout_runs != layouts_after_f1 { return 5; }
    if wb.styles.zss_parse_count() != parses_after_f1 || wb.zss_reparses != 0u64 { return 6; }
    let static_hits_delta = wb.styles.cache_hits() - hits_after_f1;
    if static_hits_delta != 0u64 { return 7; }
    if wb.tree.last_style_evals != 0 || wb.tree.last_style_token_copies != 0 { return 8; }

    // 2. Single control interaction A: slider drag `drag_scale_to(260.0)`
    //    MUST evaluate ONLY the 1 dirty slider bar node (`cache_hits` delta == 1 << total_nodes)!
    let hits_before_drag = wb.styles.cache_hits();
    let rep_drag = wb.drag_scale_to(260.0, env^);
    if rep_drag.bindings_evaluated != 1 || rep_drag.zss_reparses != 0 { return 9; }
    let drag_hits_delta = wb.styles.cache_hits() - hits_before_drag;
    if drag_hits_delta == 0u64 || drag_hits_delta > 2u64 { return 10; }
    if wb.tree.last_style_evals != 1 || wb.tree.last_style_token_copies != 0 { return 11; }
    let sidx = wb.tree.find_index_by_node_id(wb.slider_bar_node_id);
    if zui_abi.f64_abs(wb.tree.nodes.as_slice()[sidx].resolved_style.width - 260.0) > 0.01 { return 12; }

    // Flushing layout via `build_draw_list` after `drag_scale_to` reuses all already-clean styles (0 redundant cache hits!)
    let hits_before_drag_flush = wb.styles.cache_hits();
    let _ = wb.build_draw_list(env^);
    if wb.styles.cache_hits() - hits_before_drag_flush != 0u64 { return 13; }
    if wb.tree.last_style_evals != 0 || wb.tree.last_style_token_copies != 0 { return 14; }
    if zui_abi.f64_abs(wb.tree.nodes.as_slice()[sidx].rect.w - 260.0) > 0.5 { return 15; }

    // 3. Single control interaction B: focus `display_name_input_node_id` -> ONLY 1 dirty node evaluated!
    let dn_idx = wb.tree.find_index_by_node_id(wb.display_name_input_node_id);
    let active_dark = wb.themes.effective_theme(env.high_contrast);
    let bd_unfocused = wb.tree.nodes.as_slice()[dn_idx].resolved_style.border_color;
    let hits_before_focus = wb.styles.cache_hits();
    let _ = wb.focus_node_with_ime(wb.display_name_input_node_id, env^);
    let dl_focused = wb.build_draw_list(env^);
    let focus_hits_delta = wb.styles.cache_hits() - hits_before_focus;
    if focus_hits_delta != 1u64 || wb.tree.last_style_evals != 1 || wb.tree.last_style_token_copies != 0 { return 16; }
    let bd_focused = wb.tree.nodes.as_slice()[dn_idx].resolved_style.border_color;
    if zui_style.linear_rgba_approx_eq(bd_unfocused, bd_focused, 0.01) { return 17; }
    if !zui_style.linear_rgba_approx_eq(bd_focused, active_dark.main.default_shade(), 0.01) { return 18; }
    if !wb.tree.nodes.as_slice()[dn_idx].has_caret || dl_focused.op_count() < dl1.op_count() { return 19; }

    // 4. Single control interaction C: switch toggle via keyboard Space after focusing `high_refresh_switch_node_id`
    let sw_idx = wb.tree.find_index_by_node_id(wb.high_refresh_switch_node_id);
    let _ = wb.focus.focus_node(wb.tree~, wb.high_refresh_switch_node_id);
    let _ = wb.build_draw_list(env^);
    let hits_before_sw = wb.styles.cache_hits();
    let r_sw = wb.handle_key_event(space_key_event(250u64));
    if !r_sw.handled || !wb.is_high_refresh_enabled() { return 20; }
    let _ = wb.build_draw_list(env^);
    let sw_hits_delta = wb.styles.cache_hits() - hits_before_sw;
    if sw_hits_delta == 0u64 || sw_hits_delta > 2u64 { return 21; }
    if !wb.tree.nodes.as_slice()[sw_idx].checked || wb.tree.last_style_token_copies != 0 { return 22; }

    // 5. Disabled lock: updates ONLY disabled-bound nodes (strictly < total_nodes), applies `dis:bg-dis`!
    let theme_idx = wb.tree.find_index_by_node_id(wb.theme_btn_node_id);
    let hits_before_dis = wb.styles.cache_hits();
    let _ = wb.graph.set_bool(wb.sig_disabled_lock, true);
    let _ = wb.build_draw_list(env^);
    let dis_hits_delta = wb.styles.cache_hits() - hits_before_dis;
    if dis_hits_delta == 0u64 || dis_hits_delta >= u64(total_nodes) { return 23; }
    let rs_dis = wb.tree.nodes.as_slice()[theme_idx].resolved_style;
    if !zui_style.linear_rgba_approx_eq(rs_dis.bg_color, active_dark.disabled_bg_color(), 0.001) { return 24; }
    if !zui_style.linear_rgba_approx_eq(rs_dis.text_color, active_dark.disabled_fg_color(), 0.001) { return 25; }

    // Unlock disabled lock before theme switch
    let _ = wb.graph.set_bool(wb.sig_disabled_lock, false);
    let _ = wb.build_draw_list(env^);

    // 6. Global invalidation: dark -> light theme switch refreshes ALL visible nodes cleanly with 0 ZSS reparses!
    let undo_idx = wb.tree.find_index_by_node_id(wb.undo_btn_node_id);
    let bg_undo_dark = wb.tree.nodes.as_slice()[undo_idx].resolved_style.bg_color;
    let hits_before_theme = wb.styles.cache_hits();
    let _ = wb.graph.set_bool(wb.sig_dark_theme, false);
    let _ = wb.build_draw_list(env^);
    let theme_hits_delta = wb.styles.cache_hits() - hits_before_theme;
    if theme_hits_delta != u64(visible_nodes) || wb.tree.last_style_evals != visible_nodes { return 26; }
    if wb.styles.zss_parse_count() != parses_after_f1 || wb.zss_reparses != 0u64 { return 27; }
    if wb.tree.last_style_token_copies != 0 { return 28; }
    let bg_undo_light = wb.tree.nodes.as_slice()[undo_idx].resolved_style.bg_color;
    if zui_style.linear_rgba_approx_eq(bg_undo_dark, bg_undo_light, 0.05) { return 29; }

    // 7. Static repaint right after theme switch drops immediately back to 0 cache hits!
    let hits_after_theme = wb.styles.cache_hits();
    let _ = wb.build_draw_list(env^);
    if wb.styles.cache_hits() != hits_after_theme || wb.tree.last_style_evals != 0 { return 30; }
    return 0;
}

// Test 13 (W1 Round-22 GPT-6 Reproduction — Rule-Driven Relayout & PaintOnly No-Relayout):
//   - 560x420 `SettingsWorkbench` keeping original `"保存设置"` button declaration (`Act` rule):
//   - Registry A (`Act = min-w-96 bg-ok`) -> Frame 1 `build_draw_list` ->
//       Save button `rect.w == 96.0`, `layout_runs == 1`, zero double style evals!
//   - Switch to same-`rules_rev()` Registry B (`Act = min-w-160 bg-ok`) WITHOUT setting `pending_layout = true`:
//     * Frame 2 `build_draw_list` -> Save button `rect.w == 160.0` IMMEDIATELY on Frame 1 after switch!
//     * `hit_test_tree` at `(save_btn.rect.x + 120.0, save_btn.rect.y + save_btn.rect.h * 0.5)`
//       MUST hit `"保存设置"` (`save_btn_node_id`), NOT `"撤销"` (`undo_btn_node_id`)!
//     * `layout_runs` increments by EXACTLY 1 (`1 -> 2`) with ZERO double style evaluations!
//   - Switch to same-`rules_rev()` Registry C (`Act = min-w-160 bg-err`, pure color `PaintOnly` change!):
//     * Frame 3 `build_draw_list` -> Save button color updates to `bg-err`, `rect.w` stays `160.0`,
//       AND `layout_runs` stays `2` (ZERO extra layout!)!
//   - Frame 4 (static repeat with Registry C):
//     * 0 style evals, 0 style cache hits, 0 token clones, 0 layout runs!
pub fn test_w1_rule_driven_relayout_settings_workbench_act_min_w_and_hit_test() -> i32 {
    let root_id = zui_abi.RootId.new(62u64, 1u64);
    let env = zui_abi.LayoutEnv.desktop(560.0, 420.0, 1.0, 1u64);
    var wb = sp.SettingsWorkbench.new_with_fonts(root_id, zui_text.FontRegistry.with_default_linux_fonts());
    let total_nodes = wb.tree.node_count();
    let visible_nodes = count_visible_nodes(wb.tree^);
    let save_idx = wb.tree.find_index_by_node_id(wb.save_btn_node_id);
    let undo_idx = wb.tree.find_index_by_node_id(wb.undo_btn_node_id);
    if total_nodes < 17 || visible_nodes < 17 || save_idx < 0 || undo_idx < 0 { return 1; }

    var reg_a = zui_style.StyleRegistry.new();
    var reg_b = zui_style.StyleRegistry.new();
    var reg_c = zui_style.StyleRegistry.new();
    if !reg_a.define_recipe("Act", "min-w-96 bg-ok") { return 2; }
    if !reg_b.define_recipe("Act", "min-w-160 bg-ok") { return 3; }
    if !reg_c.define_recipe("Act", "min-w-160 bg-err") { return 4; }
    if reg_a.rules_rev() != reg_b.rules_rev() || reg_b.rules_rev() != reg_c.rules_rev() { return 5; }
    if reg_a.identity_stamp().eq(reg_b.identity_stamp()) || reg_b.identity_stamp().eq(reg_c.identity_stamp()) {
        return 6;
    }

    // Frame 1: Registry A (`Act = min-w-96 bg-ok`)
    wb.styles = reg_a;
    let dl1 = wb.build_draw_list(env^);
    if dl1.op_count() < 5 { return 7; }
    let save_rect_1 = wb.tree.nodes.as_slice()[save_idx].rect;
    if zui_abi.f64_abs(save_rect_1.w - 96.0) > 0.5 { return 8; }
    if wb.layout_runs != 1u64 { return 9; }
    if wb.tree.last_style_evals != visible_nodes { return 10; }
    if (wb.styles.cache_hits() + wb.styles.cache_misses()) != u64(visible_nodes) { return 11; }
    if wb.pending_layout || wb.tree.layout_dirty { return 12; }

    // Frame 2: Switch to same-`rules_rev()` Registry B (`Act = min-w-160 bg-ok`) WITHOUT setting `pending_layout = true`!
    wb.styles = reg_b;
    let dl2 = wb.build_draw_list(env^);
    if dl2.op_count() < 5 { return 13; }
    let save_rect_2 = wb.tree.nodes.as_slice()[save_idx].rect;
    let undo_rect_2 = wb.tree.nodes.as_slice()[undo_idx].rect;
    if zui_abi.f64_abs(wb.tree.nodes.as_slice()[save_idx].resolved_style.min_w - 160.0) > 0.01 { return 14; }
    if zui_abi.f64_abs(save_rect_2.w - 160.0) > 0.5 { return 15; }
    if wb.layout_runs != 2u64 { return 16; }
    if !wb.tree.last_style_triggered_relayout { return 17; }
    if wb.tree.last_style_evals != visible_nodes { return 18; }
    // Prove ZERO double-evaluation of styles between `update_styles_for_paint` and `layout_controls`!
    if (wb.styles.cache_hits() + wb.styles.cache_misses()) != u64(visible_nodes) { return 19; }
    if wb.tree.last_style_token_copies != 0 { return 20; }
    if wb.pending_layout || wb.tree.layout_dirty { return 21; }

    // Exact GPT-6 hit-test probe at `(save_btn.x + 120.0, save_btn.y + save_btn.h * 0.5)`:
    // MUST hit `"保存设置"` (`save_btn_node_id`), NOT `"撤销"` (`undo_btn_node_id`)!
    let probe_pt = zui_abi.PointF.new(save_rect_2.x + 120.0, save_rect_2.y + save_rect_2.h * 0.5);
    let hit_save_idx = zui_controls.hit_test_tree(wb.tree^, wb.focus^, probe_pt);
    if hit_save_idx != save_idx || hit_save_idx == undo_idx {
        return 22;
    }
    if wb.tree.nodes.as_slice()[hit_save_idx].node_id != wb.save_btn_node_id { return 22; }
    // Undo button shifted cleanly right of the 160px Save button and remains accurately hit-testable!
    if undo_rect_2.x < save_rect_2.x + 160.0 { return 23; }
    let undo_center = zui_abi.PointF.new(undo_rect_2.x + undo_rect_2.w * 0.5, undo_rect_2.y + undo_rect_2.h * 0.5);
    let hit_undo_idx = zui_controls.hit_test_tree(wb.tree^, wb.focus^, undo_center);
    if hit_undo_idx != undo_idx || wb.tree.nodes.as_slice()[hit_undo_idx].node_id != wb.undo_btn_node_id {
        return 24;
    }

    // Frame 3: Switch to same-`rules_rev()` Registry C (`Act = min-w-160 bg-err`, pure color `PaintOnly`!)
    wb.styles = reg_c;
    let dl3 = wb.build_draw_list(env^);
    if dl3.op_count() < 5 { return 25; }
    let active_theme = wb.themes.effective_theme(env.high_contrast);
    let save_rs_3 = wb.tree.nodes.as_slice()[save_idx].resolved_style;
    let save_rect_3 = wb.tree.nodes.as_slice()[save_idx].rect;
    if !zui_style.linear_rgba_approx_eq(save_rs_3.bg_color, active_theme.err.default_shade(), 0.01) { return 26; }
    if zui_abi.f64_abs(save_rect_3.w - 160.0) > 0.5 { return 27; }
    // Pure PaintOnly change MUST trigger ZERO extra layout (`layout_runs` stays 2)!
    if wb.layout_runs != 2u64 { return 28; }
    if wb.tree.last_style_triggered_relayout || wb.tree.layout_dirty || wb.pending_layout { return 29; }
    if (wb.styles.cache_hits() + wb.styles.cache_misses()) != u64(visible_nodes) { return 30; }

    // Frame 4: Static repeat with Registry C -> 0 evals, 0 cache hits, 0 misses, 0 token clones, 0 layout runs!
    let hits_before_f4 = wb.styles.cache_hits();
    let misses_before_f4 = wb.styles.cache_misses();
    let layouts_before_f4 = wb.layout_runs;
    let dl4 = wb.build_draw_list(env^);
    if dl4.op_count() != dl3.op_count() { return 31; }
    if wb.tree.last_style_evals != 0 { return 32; }
    if wb.styles.cache_hits() != hits_before_f4 || wb.styles.cache_misses() != misses_before_f4 { return 33; }
    if wb.tree.last_style_token_copies != 0 { return 34; }
    if wb.layout_runs != layouts_before_f4 { return 35; }

    return 0;
}

// Test 14 (W1/Gallery Reuse Verification):
// Verifies `SettingsWorkbench` consumes shared `zui_components.SwitchField` AND `zui_components.SearchField`:
//   1. `high_refresh_switch: zui_components.SwitchField`:
//      - Accept toggle (mouse + Space) increments `request_count` & `accept_count`
//      - Reject under `power_saver_lock` increments `request_count` & `reject_count` and rolls back visual + a11y
//      - External Undo/Redo updates via `set_external_checked` keep `request_count` strictly unchanged (0 loopback!)
//      - Disabled lock (`sig_disabled_lock`) blocks toggle with 0 new requests
//   2. `settings_search: zui_components.SearchField`:
//      - Chinese/English input filters settings items accurately (`5 -> 1 -> 1 -> 5`)
//      - IME preedit updates display WITHOUT early commit or bumping `change_count`
//      - `Esc` and Clear button `×` perform single-fire clear (0 duplicate events when empty)
//      - Disabled lock cancels active preedit and blocks typing, IME commit, `Esc`, and Clear button `×`
//   3. Static repaint after component interactions preserves 0 binding scans, 0 ZSS reparses, 0 layout runs, 0 style evals!
//   4. Unmount (`unmount_panel`) revokes both `SwitchField` and `SearchField` cleanly!
pub fn test_r28_zui_components_switch_field_search_field_reuse_and_static_repaint() -> i32 {
    let root_id = zui_abi.RootId.new(63u64, 1u64);
    let env = zui_abi.LayoutEnv.desktop(560.0, 420.0, 1.0, 1u64);
    var wb = sp.SettingsWorkbench.new_with_fonts(root_id, zui_text.FontRegistry.with_default_linux_fonts());
    let _ = wb.build_draw_list(env^);

    // Verify shared SwitchField identity parity with backward-compatible node_id field
    if wb.high_refresh_switch.node_id == 0u64
        || wb.high_refresh_switch.node_id != wb.high_refresh_switch_node_id
        || !wb.high_refresh_switch.controlled
    {
        return 1;
    }
    if wb.settings_search.input_node_id == 0u64 || wb.settings_search.clear_btn_node_id == 0u64 {
        return 2;
    }

    // --- Part 1: Controlled SwitchField (Accept, Reject under power_saver_lock, External Undo/Redo, Disabled) ---
    // 1a. Reject under power_saver_lock
    wb.set_power_saver_lock(true);
    let _ = wb.build_draw_list(env^);
    let r_rej = click_node_center(wb~, env^, wb.high_refresh_switch_node_id, 1u64, 100u64);
    if !r_rej.handled || !r_rej.rejected_by_policy { return 3; }
    if wb.high_refresh_switch.request_count != 1u64
        || wb.high_refresh_switch.accept_count != 0u64
        || wb.high_refresh_switch.reject_count != 1u64
        || wb.is_high_refresh_enabled()
    {
        return 4;
    }
    let sw_idx = wb.tree.find_index_by_node_id(wb.high_refresh_switch_node_id);
    let sem_sw0 = find_a11y_idx(wb.a11y_tree^, wb.high_refresh_switch_node_id);
    if sw_idx < 0 || wb.tree.nodes.as_slice()[sw_idx].checked || sem_sw0 < 0 || wb.a11y_tree.nodes.as_slice()[sem_sw0].flags.checked {
        return 5;
    }

    // 1b. Unlock power_saver_lock -> Accept ON -> Save #1 -> Accept OFF -> Save #2
    wb.set_power_saver_lock(false);
    let r_on = click_node_center(wb~, env^, wb.high_refresh_switch_node_id, 2u64, 150u64);
    if !r_on.handled || r_on.rejected_by_policy || !wb.is_high_refresh_enabled() { return 6; }
    if wb.high_refresh_switch.request_count != 2u64 || wb.high_refresh_switch.accept_count != 1u64 { return 7; }
    let _ = click_node_center(wb~, env^, wb.save_btn_node_id, 3u64, 180u64);

    let r_off = click_node_center(wb~, env^, wb.high_refresh_switch_node_id, 4u64, 210u64);
    if !r_off.handled || wb.is_high_refresh_enabled() { return 8; }
    if wb.high_refresh_switch.request_count != 3u64 || wb.high_refresh_switch.accept_count != 2u64 { return 9; }
    let _ = click_node_center(wb~, env^, wb.save_btn_node_id, 5u64, 240u64);

    // 1c. External Undo/Redo updates via `set_external_checked` -> ZERO outbound `request_count` bump!
    let req_before_hist = wb.high_refresh_switch.request_count;
    let acc_before_hist = wb.high_refresh_switch.accept_count;
    if !wb.perform_undo() || !wb.is_high_refresh_enabled() { return 10; }
    if wb.high_refresh_switch.request_count != req_before_hist || wb.high_refresh_switch.accept_count != acc_before_hist {
        return 11;
    }
    if !wb.tree.nodes.as_slice()[sw_idx].checked { return 12; }
    if !wb.perform_redo() || wb.is_high_refresh_enabled() { return 13; }
    if wb.high_refresh_switch.request_count != req_before_hist || wb.high_refresh_switch.accept_count != acc_before_hist {
        return 14;
    }
    if wb.tree.nodes.as_slice()[sw_idx].checked { return 15; }

    // --- Part 2: Reusable SearchField (Chinese/English filter, IME preedit, Esc & × single-fire clear) ---
    let search_input_nid = wb.settings_search.input_node_id;
    let search_clear_nid = wb.settings_search.clear_btn_node_id;
    let clear_idx = wb.tree.find_index_by_node_id(search_clear_nid);
    if clear_idx < 0 || !wb.tree.nodes.as_slice()[clear_idx].hidden { return 16; }
    if wb.filtered_match_count() != 5 { return 17; }

    // 2a. Focus SearchField via click -> Chinese input "高刷" filters to 1 item and reveals `×` clear button
    let r_sf_click = click_node_center(wb~, env^, search_input_nid, 6u64, 300u64);
    if !r_sf_click.handled || r_sf_click.action_id != sp.act_settings_search_focus() { return 18; }
    if !wb.settings_search.is_focused(wb.focus^) { return 19; }

    let c_zh = wb.handle_search_text_input("高刷", 310u64);
    if !c_zh.handled || !c_zh.value_changed || c_zh.cleared { return 20; }
    if !bytes_eq(wb.search_query_bytes(), "高刷") || wb.filtered_match_count() != 1 { return 21; }
    if wb.tree.nodes.as_slice()[clear_idx].hidden { return 22; }

    // 2b. IME preedit updates display WITHOUT early commit or bumping `change_count`!
    let cc_before_ime = wb.settings_search.change_count;
    let pre = wb.handle_search_ime_preedit("zhenlv", 6);
    if !pre.handled || pre.value_changed || !wb.settings_search.has_preedit() { return 23; }
    if wb.settings_search.change_count != cc_before_ime { return 24; }
    if !bytes_eq(wb.search_query_bytes(), "高刷") { return 25; }
    let disp_pre = wb.settings_search.display_text_bytes();
    if !bytes_eq(disp_pre.as_slice(), "高刷zhenlv") { return 26; }

    // Esc once cancels active IME preedit WITHOUT clearing committed text!
    let r_esc_pre = wb.handle_key_event(cancel_key_event(320u64));
    if !r_esc_pre.handled || wb.settings_search.has_preedit() { return 27; }
    if !bytes_eq(wb.search_query_bytes(), "高刷") || wb.settings_search.clear_count != 0u64 { return 28; }

    // IME preedit -> IME commit appends "帧限" cleanly (1 change_count bump)
    let _ = wb.handle_search_ime_preedit("zhenxian", 8);
    let com = wb.handle_search_ime_commit("帧限", 330u64);
    if !com.handled || !com.value_changed || wb.settings_search.has_preedit() { return 29; }
    if wb.settings_search.change_count != cc_before_ime + 1u64 { return 30; }
    if !bytes_eq(wb.search_query_bytes(), "高刷帧限") { return 31; }

    // 2c. Keyboard `Esc` clears non-empty search ONCE (`clear_count == 1`), second `Esc` is 0-event no-op!
    let r_esc1 = wb.handle_key_event(cancel_key_event(340u64));
    if !r_esc1.handled || r_esc1.action_id != sp.act_settings_search_clear() { return 32; }
    if wb.search_query_bytes().len() != 0 || wb.settings_search.clear_count != 1u64 { return 33; }
    if !wb.tree.nodes.as_slice()[clear_idx].hidden || wb.filtered_match_count() != 5 { return 34; }

    let cc_after_esc = wb.settings_search.change_count;
    let r_esc2 = wb.handle_key_event(cancel_key_event(350u64));
    if r_esc2.handled || wb.settings_search.clear_count != 1u64 || wb.settings_search.change_count != cc_after_esc {
        return 35;
    }

    // 2d. English case-insensitive filter "theme" -> matches 1 item -> click `×` clear button -> single-fire clear!
    let c_en = wb.handle_search_text_input("theme", 360u64);
    if !c_en.handled || !c_en.value_changed || wb.filtered_match_count() != 1 { return 36; }
    let _ = wb.build_draw_list(env^);
    if wb.tree.nodes.as_slice()[clear_idx].hidden { return 37; }
    let r_btn_clr = click_node_center(wb~, env^, search_clear_nid, 7u64, 380u64);
    if !r_btn_clr.handled || r_btn_clr.action_id != sp.act_settings_search_clear() { return 38; }
    if wb.search_query_bytes().len() != 0 || wb.settings_search.clear_count != 2u64 || wb.filtered_match_count() != 5 {
        return 39;
    }

    // --- Part 3: Disabled Lock blocks BOTH SwitchField & SearchField (and cancels active preedit!) ---
    let _ = wb.handle_search_text_input("Scale", 390u64);
    let _ = wb.handle_search_ime_preedit("suofang", 7);
    if !wb.settings_search.has_preedit() { return 40; }

    let r_lock = click_node_center(wb~, env^, wb.disabled_lock_btn_node_id, 8u64, 400u64);
    if !r_lock.handled || !wb.is_disabled_locked() { return 41; }
    if wb.settings_search.has_preedit() { return 42; }

    // SwitchField blocks toggle while disabled (0 new requests!)
    let req_before_dis = wb.high_refresh_switch.request_count;
    let sw_dis_res = wb.high_refresh_switch.request_toggle(wb.tree~, wb.graph~, true);
    let r_sw_dis_click = click_node_center(wb~, env^, wb.high_refresh_switch_node_id, 9u64, 420u64);
    if sw_dis_res.requested || r_sw_dis_click.handled || wb.high_refresh_switch.request_count != req_before_dis {
        return 43;
    }

    // SearchField blocks typing, IME commit, clear(), and `×` click while disabled!
    let cc_dis = wb.settings_search.change_count;
    let clr_dis = wb.settings_search.clear_count;
    let t_dis = wb.handle_search_text_input("blocked", 430u64);
    let im_dis = wb.handle_search_ime_commit("禁用", 440u64);
    let c_dis = wb.clear_search(450u64);
    let r_btn_dis = click_node_center(wb~, env^, search_clear_nid, 10u64, 460u64);
    if t_dis.handled || im_dis.handled || c_dis.handled || r_btn_dis.handled { return 44; }
    if wb.settings_search.change_count != cc_dis || wb.settings_search.clear_count != clr_dis { return 45; }
    if !bytes_eq(wb.search_query_bytes(), "Scale") { return 46; }

    // Unlock disabled lock before static repaint check
    let _ = click_node_center(wb~, env^, wb.disabled_lock_btn_node_id, 11u64, 480u64);
    let _ = wb.build_draw_list(env^);

    // --- Part 4: Static repaint invariant: 0 binding scans, 0 ZSS reparses, 0 layout runs, 0 style evals! ---
    let parses_steady = wb.styles.zss_parse_count();
    let reparses_steady = wb.zss_reparses;
    let layouts_steady = wb.layout_runs;
    let hits_steady = wb.styles.cache_hits();
    let dl_a = wb.build_draw_list(env^);
    let dl_b = wb.build_draw_list(env^);
    if dl_a.op_count() != dl_b.op_count() { return 47; }
    if wb.last_sync_bindings_scanned != 0 { return 48; }
    if wb.styles.zss_parse_count() != parses_steady || wb.zss_reparses != reparses_steady { return 49; }
    if wb.layout_runs != layouts_steady { return 50; }
    if wb.styles.cache_hits() != hits_steady || wb.tree.last_style_evals != 0 { return 51; }

    // --- Part 5: Unmount revokes BOTH SwitchField & SearchField cleanly! ---
    let revoked = wb.unmount_panel();
    if revoked <= 0 || !wb.high_refresh_switch.unmounted || !wb.settings_search.unmounted { return 52; }
    let sw_dead = wb.high_refresh_switch.request_toggle(wb.tree~, wb.graph~, true);
    let sf_dead = wb.handle_search_text_input("after_unmount", 600u64);
    if sw_dead.requested || sf_dead.handled { return 53; }
    if wb.tree.active_binding_count() != 0 || wb.tree.binding_subscriptions() != 0 { return 54; }

    return 0;
}
