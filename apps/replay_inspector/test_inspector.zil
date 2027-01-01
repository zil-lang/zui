// End-to-End Integration Tests for apps/replay_inspector (v0.6.2 Stages 1–5 + UI-1/UI-2/UI-3).

import std.fs;
import std.string;
import std.task;
import std.time;
import zui_abi;
import zui_core;
import zui_style;
import zui_text;
import zui_2d;
import zui_gfx;
import zui_host;
import zui_data;
import zui_controls;
import zui_timeline;
import zui_devtools;
import zui_inspector_core;
import zui_platform_linux;
import main as inspector;

extern "C" fn exit(code: i32);
extern "C" fn link(oldpath: u8^&, newpath: u8^&) -> i32;
extern "C" fn symlink(target: u8^&, linkpath: u8^&) -> i32;
extern "C" fn mkdir(path: u8^&, mode: u32) -> i32;
extern "C" fn rmdir(path: u8^&) -> i32;
extern "C" fn unlink(path: u8^&) -> i32;
extern "C" fn fork() -> i32;
extern "C" fn _exit(status: i32);
extern "C" fn waitpid(pid: i32, status: i32~&, options: i32) -> i32;
extern "C" fn usleep(usec: u32) -> i32;
extern "C" fn read(fd: i32, buf: u8~&, count: usize) -> i64;

fn fail(code: i32) -> i32 {
    trust { exit(code); }
    return code;
}

fn bytes_eq(a: [u8]^, b: [u8]^) -> bool {
    if a.len() != b.len() { return false; }
    var i: i64 = 0;
    while i < a.len() {
        if a[i] != b[i] { return false; }
        i += 1;
    }
    return true;
}

// Stage 1: Windowless Linux Host + Real CJK Software Render + Single-Path Checksum Parity +
// 1.25x Fractional DPI + Surface Detach/Rebind + Idle Quiescence.
pub fn test_stage1_windowless_host_cjk_render_dpi125_and_surface_rebind() -> i32 {
    var app = inspector.InspectorApp.new(480.0, 270.0, 1.0);
    let _ = app.core.locate_first_diff(app.host.driver~);

    // 1. Render at 480x270 (1.0x) with real Chinese fonts and export PPM via O_CREAT|O_EXCL atomic writer.
    let out1 = app.render_frame("/tmp/zui_replay_inspector_stage1.ppm");
    if out1.width_px != 480 || out1.height_px != 270 { return fail(1); }
    if out1.glyph_count < 40 || out1.mask_count < 15 { return fail(2); }
    if out1.vulkan_passes < 1 || out1.atspi_nodes < 10 { return fail(3); }
    if out1.checksum_u64 == 0u64 || !out1.ppm_written || out1.ppm_bytes < 350000 { return fail(4); }

    // 1b. Single unified render path: render_to_surface("") MUST match render_frame checksum & metrics identically!
    let (_, surf_out) = app.render_to_surface("");
    if surf_out.checksum_u64 != out1.checksum_u64 { return fail(15); }
    if surf_out.vulkan_passes != out1.vulkan_passes || surf_out.glyph_count != out1.glyph_count { return fail(16); }
    if surf_out.ppm_written || surf_out.ppm_bytes != 0 { return fail(17); }
    if surf_out.tree_rebuilds != out1.tree_rebuilds || surf_out.layout_runs != out1.layout_runs { return fail(18); }

    // 2. Idle quiescence: after coverage-checked present receipt, host.driver.step().needs_frame MUST be false!
    let step_idle = app.host.driver.step(100000u64, 16);
    if step_idle.needs_frame { return fail(5); }

    // 3. Fractional DPI 1.25x (wp-fractional-scale-v1 150/120 = 1.25) -> 600x338 physical pixels!
    let sc = app.host.on_fractional_scale_preferred(150u32);
    if sc < 1.249 || sc > 1.251 { return fail(6); }
    let out125 = app.render_frame("");
    if out125.width_px != 600 || out125.height_px != 338 || out125.checksum_u64 == 0u64 { return fail(7); }

    // 4. Preserve Root, Chinese search draft, selection, and TextSession across Surface detach/rebind!
    let root_before = app.host.driver.root;
    let _ = app.core.search_editor.insert_text("回放草稿", 500u64);
    let _ = app.core.select_step(app.host.driver~, 17);
    let sel_key_before = app.core.selected_key;

    app.host.driver.detach_surface();
    app.core.search_editor.session.on_surface_detached();

    if !app.host.driver.root.eq(root_before) { return fail(8); }
    if !bytes_eq(app.core.search_editor.committed_bytes(), "回放草稿") { return fail(9); }
    if !app.core.search_editor.session.active { return fail(10); }
    if app.core.selected_step != 17 || !app.core.selection.is_selected(sel_key_before) { return fail(11); }

    // Reattach surface at 1.0x and re-render cleanly!
    let new_surf = app.host.driver.attach_surface(480.0, 270.0, 1.0);
    if !new_surf.is_valid() { return fail(12); }
    app.vulkan.device_state.attach_surface(new_surf);
    let out_rebind = app.render_frame("");
    if out_rebind.checksum_u64 == 0u64 || out_rebind.glyph_count < 40 { return fail(13); }
    if app.host.driver.step(200000u64, 16).needs_frame { return fail(14); }
    return 0;
}

// Stage 2: Cross-Input Filtering Parity (Mouse, Keyboard, Touch with zero sticky hover, and AT-SPI SemanticsAction)
// with real diff-aware filtering on built-in demo A+B (exact 2 diff rows: [42, 198]).
pub fn test_stage2_cross_input_filtering_parity_and_zero_sticky_hover() -> i32 {
    var app = inspector.InspectorApp.new(960.0, 540.0, 1.0);
    app.sync_ui();
    let initial_count = app.core.filtered_indices.len();
    if initial_count != 520 || app.core.only_diff { return fail(1); }

    let cidx = app.core.tree.find_index_by_node_id(app.core.only_diff_el.node_id);
    if cidx < 0 { return fail(2); }
    let crect = app.core.tree.nodes.as_slice()[cidx].rect;
    let cpt = zui_abi.PointF.new(crect.x + crect.w * 0.5, crect.y + crect.h * 0.5);

    // 1. Mouse click on "仅看差异" -> only_diff becomes true AND returns exact 2 diff rows [42, 198]!
    let rev1 = app.host.driver.env.rev;
    let _ = app.core.handle_pointer_event(
        app.host.driver~,
        zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Down, cpt, rev1, 1u64, 100u64, 1u32),
    );
    let m_up = app.core.handle_pointer_event(
        app.host.driver~,
        zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Up, cpt, rev1, 1u64, 150u64, 0u32),
    );
    let _ = app.core.handle_pointer_event(
        app.host.driver~,
        zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.HoverLeave, cpt, rev1, 0u64, 160u64, 0u32),
    );
    if !m_up.handled || m_up.activated_action_id != inspector.act_toggle_only_diff() { return fail(3); }
    if !app.core.only_diff || app.core.filtered_indices.len() != 2 { return fail(4); }
    let fi_diff = app.core.filtered_indices.as_slice();
    if fi_diff[0] != 42 || fi_diff[1] != 198 { return fail(5); }

    // 2. Keyboard Space on focused "仅看差异" -> only_diff flips back to false!
    app.sync_ui();
    let _ = app.core.focus.focus_node(app.core.tree~, app.core.only_diff_el.node_id);
    let k_space = zui_abi.KeyEvent {
        intent: zui_abi.KeyIntent.Space,
        physical_key: 32u32,
        pressed: true,
        repeat: false,
        modifiers: zui_abi.Modifiers.none(),
        timestamp_ns: 250u64,
    };
    let k_res = app.core.handle_key_and_text(app.host.driver~, k_space, 32u64, "");
    if !k_res.handled || k_res.activated_action_id != inspector.act_toggle_only_diff() { return fail(6); }
    if app.core.only_diff || app.core.filtered_indices.len() != 520 { return fail(7); }

    // 3. Touch tap on "仅看差异" -> only_diff flips to true AND leaves ZERO sticky hover!
    app.sync_ui();
    let cidx3 = app.core.tree.find_index_by_node_id(app.core.only_diff_el.node_id);
    let crect3 = app.core.tree.nodes.as_slice()[cidx3].rect;
    let cpt3 = zui_abi.PointF.new(crect3.x + crect3.w * 0.5, crect3.y + crect3.h * 0.5);
    let rev3 = app.host.driver.env.rev;
    let _ = app.core.handle_pointer_event(
        app.host.driver~,
        zui_abi.PointerEvent.touch(7u64, zui_abi.PointerPhase.Down, cpt3, rev3, 2u64, 300u64),
    );
    let t_up = app.core.handle_pointer_event(
        app.host.driver~,
        zui_abi.PointerEvent.touch(7u64, zui_abi.PointerPhase.Up, cpt3, rev3, 2u64, 350u64),
    );
    if !t_up.handled || t_up.activated_action_id != inspector.act_toggle_only_diff() { return fail(8); }
    if app.core.tree.nodes.as_slice()[cidx3].hovered { return fail(9); } // ZERO sticky hover!
    if !app.core.only_diff || app.core.filtered_indices.len() != 2 { return fail(10); }

    // 4. Linux AT-SPI Bridge + SemanticsAction toggles exact same "仅看差异" control back to false!
    app.sync_ui();
    let atspi_out = app.atspi.dispatch_atspi_action(
        app.core.a11y_tree^,
        app.core.only_diff_el.node_id,
        app.core.only_diff_el.binding,
        zui_platform_linux.AtSpiActionKind.DoAction,
    );
    let atspi_ok = atspi_out match { zui_host.SemanticsActionOutcome.Accepted => true, _ => false };
    if !atspi_ok { return fail(11); }

    let a11y_req = zui_host.SemanticsActionRequest {
        root: app.host.driver.root,
        tree_gen: app.core.a11y_tree.tree_gen,
        node_id: app.core.only_diff_el.node_id,
        binding: app.core.only_diff_el.binding,
        action_bit: zui_host.act_toggle(),
        item_key: zui_abi.ItemKey.invalid(),
    };
    let a_res = app.core.handle_semantics_action(app.host.driver~, a11y_req, 450u64);
    if !a_res.handled || a_res.activated_action_id != inspector.act_toggle_only_diff() { return fail(12); }
    if app.core.only_diff || app.core.filtered_indices.len() != 520 { return fail(13); }
    return 0;
}

// Stage 3: 520-Event Recording, Stale AsyncQuery Discard, Selection Survival on Reorder,
// Split Drag, Timeline Sync & Prefs Persistence.
pub fn test_stage3_520_events_selection_survival_split_drag_async_query_and_timeline() -> i32 {
    var app = inspector.InspectorApp.new(960.0, 540.0, 1.0);
    if app.core.doc_a.len() != 520 || app.core.doc_b.len() != 520 { return fail(1); }

    // 1. Stale AsyncQuery discard: submit #1 ("音频"), then submit #2 ("输入法"); late #1 MUST be discarded!
    let f1 = zui_data.QueryFilter.from_bytes("音频", false, false, zui_data.category_mask_all());
    let f2 = zui_data.QueryFilter.from_bytes("输入法", false, false, zui_data.category_mask_all());
    let r1 = app.core.submit_async_query(f1.clone());
    let r2 = app.core.submit_async_query(f2.clone());

    let o1 = app.core.complete_async_query(app.host.driver~, r1, f1^);
    if !o1.eq(zui_data.CompleteOutcome.DiscardedStale) || app.core.query_coord.stale_discard_count != 1u64 { return fail(2); }
    let o2 = app.core.complete_async_query(app.host.driver~, r2, f2^);
    if !o2.eq(zui_data.CompleteOutcome.Accepted) || app.core.filtered_indices.len() < 80 { return fail(3); }

    // 2. Select an "输入法" event, then reverse order -> KeySel selection follows ItemKey & Timeline stays synced!
    let chosen_step = app.core.filtered_indices.as_slice()[5];
    if !app.core.select_step(app.host.driver~, chosen_step) { return fail(4); }
    let chosen_key = app.core.selected_key;
    if app.core.timeline.focused_index != chosen_step { return fail(5); }

    app.core.reverse_filtered_order(app.host.driver~);
    if !app.core.selection.is_selected(chosen_key) { return fail(6); }
    let n_filt = app.core.filtered_indices.len();
    if app.core.filtered_indices.as_slice()[n_filt - 1 - 5] != chosen_step { return fail(7); }

    // 3. Split pane drag: 600.0 width at ratio 0.5 + drag +60.0px -> exact 360.0 / 240.0!
    app.core.split_ratio = 0.5;
    let panes = app.core.drag_split_pane(app.host.driver~, 600.0, 60.0);
    if zui_abi.f64_abs(panes.first_extent - 360.0) > 0.01 || zui_abi.f64_abs(panes.second_extent - 240.0) > 0.01 {
        return fail(8);
    }

    // 4. Preferences save/restore snapshot roundtrip.
    app.core.set_dark_theme(false);
    app.core.set_only_diff(true);
    app.core.only_failed = false;
    let saved = app.core.save_prefs();

    app.core.split_ratio = 0.3;
    app.core.set_dark_theme(true);
    app.core.set_only_diff(false);
    app.core.restore_prefs(app.host.driver~, saved);
    if zui_abi.f64_abs(app.core.split_ratio - 0.6) > 0.01 || app.core.is_dark_theme() || !app.core.is_only_diff() { return fail(9); }
    return 0;
}

// Stage 4: Chinese zwp_text_input_v3 IME Search + Offline First-Diff Locator + GM #2 Async Clipboard +
// GM #1 Popup + AT-SPI/Keyboard Return + DevTools Redaction.
pub fn test_stage4_chinese_ime_first_diff_atspi_clipboard_popup_and_devtools() -> i32 {
    var app = inspector.InspectorApp.new(960.0, 540.0, 1.0);

    // 1. zwp_text_input_v3 Chinese IME preedit "差异" + Confirm -> single commit, MUST NOT submit enclosing form!
    let submits_before = app.core.form_submit_count;
    let ime_out = app.ime_preedit_and_commit("差异", "差异", 1u32, 1000u64);
    let committed_preedit = ime_out match {
        zui_controls.EditorKeyOutcome.ImePreeditCommitted => true,
        _ => false,
    };
    if !committed_preedit || app.core.form_submit_count != submits_before { return fail(1); }
    if !bytes_eq(app.core.search_editor.committed_bytes(), "差异") { return fail(2); }
    if app.core.filtered_indices.len() < 40 { return fail(3); }

    // 2. Click "定位首差" via ActionRouter -> jumps directly to FirstDiffAt step 42 (read-only comparator)!
    app.sync_ui();
    let loc_act = app.core.router.dispatch_control_activation(
        app.core.tree^,
        app.core.focus^,
        app.core.locate_diff_el.node_id,
        app.core.locate_diff_el.binding,
        zui_controls.ActionSource.Pointer,
    );
    let loc_res = app.core.apply_dispatched_action(app.host.driver~, loc_act, 2000u64);
    app.handle_input_result(loc_res, 2000u64);
    if !loc_res.handled { return fail(4); }
    if app.core.selected_step != 42 || app.core.active_tab != inspector.tab_key_diff() || app.core.timeline.focused_index != 42 {
        return fail(5);
    }

    // 3. "复制位置" via GM #2 WaylandClipboardBridge async write with GestureToken!
    let copy_act = app.core.router.dispatch_control_activation(
        app.core.tree^,
        app.core.focus^,
        app.core.copy_loc_el.node_id,
        app.core.copy_loc_el.binding,
        zui_controls.ActionSource.Keyboard,
    );
    let copy_res = app.core.apply_dispatched_action(app.host.driver~, copy_act, 3000u64);
    app.handle_input_result(copy_res, 3000u64);
    if !copy_res.handled || !copy_res.wants_clipboard_copy { return fail(6); }
    if app.last_clipboard_offer_id == 0u64 { return fail(7); }
    if !bytes_eq(string.as_bytes(app.core.last_copied_location^), "replay://step/42?item_id=43&first_diff=1") {
        return fail(8);
    }
    let copied_copy = zui_data.clone_string_safe(app.core.last_copied_location^);
    if !app.host.clipboard.on_pipe_readable(app.host.driver~, app.last_clipboard_offer_id, string.as_bytes(copied_copy^), true) {
        return fail(9);
    }
    if !zui_platform_linux.data_offer_state_eq(app.host.clipboard.offer_state(app.last_clipboard_offer_id), zui_platform_linux.DataOfferState.Fulfilled) {
        return fail(10);
    }

    // 4. GM #1 Parent-Relative PopupAnchor -> xdg_positioner lowering (ZERO global screen coordinates!).
    let pop_act = app.core.router.dispatch_control_activation(
        app.core.tree^,
        app.core.focus^,
        app.core.popup_btn_el.node_id,
        app.core.popup_btn_el.binding,
        zui_controls.ActionSource.Pointer,
    );
    let pop_res = app.core.apply_dispatched_action(app.host.driver~, pop_act, 4000u64);
    app.handle_input_result(pop_res, 4000u64);
    if !pop_res.handled || !pop_res.wants_popup_open || !app.core.popup_open { return fail(11); }
    if app.last_popup_spec.has_global_coords { return fail(12); }
    if !app.host.on_xdg_popup_configure(77u64, 680, 80, 240, 110) { return fail(13); }

    // 5. AT-SPI + Keyboard Tab navigation works cleanly!
    let out = app.render_frame("");
    if out.atspi_nodes < 10 { return fail(14); }
    let f1 = app.core.focus.move_focus(app.core.tree~, true);
    let f2 = app.core.focus.move_focus(app.core.tree~, true);
    if f1 == 0u64 || f2 == 0u64 || f1 == f2 { return fail(15); }

    // 6. DevTools DiagRecorder redacts sensitive data strictly & InspectIndex picks controls by pixel!
    let _ = app.core.diag.record_input(
        5000u64,
        app.host.driver.root,
        zui_devtools.TraceEventKind.InputText,
        app.core.search_el.node_id,
        "SecretToken999!",
        zui_devtools.SensitivityLevel.Password,
        true,
    );
    if app.core.diag.redacted_count < 1u64 { return fail(16); }
    app.core.diag.latest() match {
        Option.Some(ev) => {
            if !ev.redacted || !bytes_eq(string.as_bytes(ev.summary^), "[REDACTED]") { return fail(17); }
        },
        Option.None() => { return fail(18); }
    };
    let sidx = app.core.tree.find_index_by_node_id(app.core.search_el.node_id);
    let srect = app.core.tree.nodes.as_slice()[sidx].rect;
    let picked = app.core.inspect_index.pick_by_pixel(srect.x + 10.0, srect.y + 10.0);
    let picked_ok = picked match { Option.Some(_) => true, Option.None() => false };
    if !picked_ok { return fail(19); }
    return 0;
}

// ============================================================================
// Stage 5: External `.zrec` A+C -> Keyboard Typing "输入法" -> Click "仅看差异" ->
// Exact 1 Row (#108) -> Locate First Diff -> Esc Focus Return to Visible Row ->
// Swap C to B (#42) -> Swap B to Nonexistent (Preserves Previous #42 & Error Banner)
// ============================================================================

pub fn test_stage5_external_zrec_swap_and_ruler_polish() -> i32 {
    // Write 3 real external Chinese `.zrec` files to /tmp.
    let a = zui_data.ReplayDocument.build_chinese_demo(1u64, 1u64, 520);
    let b42 = zui_data.build_chinese_variant_diff_at(2u64, 1u64, 520, 42, false);
    let c108 = zui_data.build_chinese_variant_diff_at(3u64, 1u64, 520, 108, true);

    if !zui_data.save_recording_file("/tmp/zui_e2e_a.zrec", a^) { return fail(1); }
    if !zui_data.save_recording_file("/tmp/zui_e2e_b42.zrec", b42^) { return fail(2); }
    if !zui_data.save_recording_file("/tmp/zui_e2e_c108.zrec", c108^) { return fail(3); }

    var app = inspector.InspectorApp.new(960.0, 540.0, 1.0);
    let load_ac = app.load_external_recordings("/tmp/zui_e2e_a.zrec", "/tmp/zui_e2e_c108.zrec");
    if !load_ac.ok || app.core.has_error { return fail(4); }
    app.sync_ui();

    // 1. Focus search via real Ctrl+F shortcut and type "输入法" via real keyboard text input!
    let k_find = zui_abi.KeyEvent {
        intent: zui_abi.KeyIntent.Find,
        physical_key: 70u32,
        pressed: true,
        repeat: false,
        modifiers: zui_abi.Modifiers.new(false, true, false, false),
        timestamp_ns: 1000u64,
    };
    let r_find = app.core.handle_key_and_text(app.host.driver~, k_find, 102u64, "");
    if !r_find.handled || !app.core.is_search_focused() { return fail(5); }

    let k_text = zui_abi.KeyEvent {
        intent: zui_abi.KeyIntent.None,
        physical_key: 0u32,
        pressed: true,
        repeat: false,
        modifiers: zui_abi.Modifiers.none(),
        timestamp_ns: 1100u64,
    };
    let r_type = app.core.handle_key_and_text(app.host.driver~, k_text, 0u64, "输入法");
    if !r_type.handled || !bytes_eq(app.core.search_editor.committed_bytes(), "输入法") { return fail(6); }
    if app.core.filtered_indices.len() == 0 || app.core.filtered_indices.len() >= 520 { return fail(7); }

    // 2. Click "仅看差异" via real mouse Down+Up -> exact 1 row (#108)!
    app.sync_ui();
    let cidx = app.core.tree.find_index_by_node_id(app.core.only_diff_el.node_id);
    if cidx < 0 { return fail(8); }
    let crect = app.core.tree.nodes.as_slice()[cidx].rect;
    let cpt = zui_abi.PointF.new(crect.x + crect.w * 0.5, crect.y + crect.h * 0.5);
    let rev5 = app.host.driver.env.rev;
    let _ = app.core.handle_pointer_event(
        app.host.driver~,
        zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Down, cpt, rev5, 1u64, 1200u64, 1u32),
    );
    let r_diff = app.core.handle_pointer_event(
        app.host.driver~,
        zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Up, cpt, rev5, 1u64, 1250u64, 0u32),
    );
    if !r_diff.handled || !app.core.only_diff { return fail(9); }
    if app.core.filtered_indices.len() != 1 || app.core.filtered_indices.as_slice()[0] != 108 { return fail(10); }

    // 3. Locate first diff (#108) -> verify detail, timeline ticks, and unclipped bottom track!
    let d1 = app.core.locate_first_diff(app.host.driver~);
    if d1 != 108 || app.core.selected_step != 108 || app.core.active_tab != inspector.tab_key_diff() { return fail(11); }
    let out1 = app.render_frame("");
    if out1.glyph_count < 150 || out1.checksum_u64 == 0u64 { return fail(12); }

    let ticks = app.core.timeline.compute_ruler_ticks(8);
    if ticks.len() < 2 { return fail(13); }
    let last_track_y = app.core.timeline.track_y(app.core.timeline.track_count - 1);
    let last_track_bottom = last_track_y + app.core.timeline.effective_track_h();
    if last_track_bottom > app.core.timeline.viewport.bottom() - 3.0 { return fail(14); }

    // 4. Esc keyboard return -> switches Diff tab back to Overview AND explicitly restores focus to visible row node_id!
    let k_esc = zui_abi.KeyEvent {
        intent: zui_abi.KeyIntent.Cancel,
        physical_key: 27u32,
        pressed: true,
        repeat: false,
        modifiers: zui_abi.Modifiers.none(),
        timestamp_ns: 1400u64,
    };
    let r_esc = app.core.handle_key_and_text(app.host.driver~, k_esc, 65307u64, "");
    if !r_esc.handled || app.core.active_tab != inspector.tab_key_overview() { return fail(15); }
    if app.core.visible_row_els.len() != 1 { return fail(16); }
    let visible_row_nid = app.core.visible_row_els.as_slice()[0].node_id;
    if visible_row_nid == 0u64 || app.core.focused_node_id() != visible_row_nid { return fail(17); }

    // 5. Swap Recording B from C (#108) to B (#42) -> FirstDiff & exact filtered row MUST move to #42 and framebuffer changes!
    let swap_b = app.replace_candidate_file("/tmp/zui_e2e_b42.zrec");
    if !swap_b.ok || app.core.has_error { return fail(18); }
    let d2 = app.core.locate_first_diff(app.host.driver~);
    if d2 != 42 || app.core.selected_step != 42 { return fail(19); }
    if app.core.filtered_indices.len() != 1 || app.core.filtered_indices.as_slice()[0] != 42 { return fail(20); }
    let out2 = app.render_frame("");
    if out2.checksum_u64 == out1.checksum_u64 { return fail(21); }

    // 6. UI-1 Safe Swap Failure: swap B to nonexistent file -> MUST fail cleanly, set has_error,
    //    set preserved_previous=true, AND keep previous #42 comparison completely intact!
    let swap_bad = app.replace_candidate_file("/tmp/zui_nonexistent_recording_404.zrec");
    if swap_bad.ok || !swap_bad.preserved_previous || swap_bad.error_code != 2 { return fail(22); }
    if !app.core.has_error || string.as_bytes(app.core.error_banner^).len() == 0 { return fail(23); }
    if app.core.diff_report.first_diff_step() != 42 || app.core.selected_step != 42 { return fail(24); }
    if app.core.filtered_indices.len() != 1 || app.core.filtered_indices.as_slice()[0] != 42 { return fail(25); }
    return 0;
}

// Stage 6: Single-Present Receipt Discipline, Monotonic Clock + Real Scheduler Deadlines,
// and VulkanBackend Stale-Surface Frame Rejection (§6.5).
pub fn test_stage6_present_receipt_scheduler_and_vulkan_stale_rejection() -> i32 {
    var app = inspector.InspectorApp.new(960.0, 540.0, 1.0);
    let now0 = zui_platform_linux.monotonic_now_ns();
    if now0 == 0u64 { return fail(1); }

    // 1. Live-window target (`present_via_wl_shm == false`) MUST NOT clear dirty flags prematurely
    //    until explicit `on_present_result(Accepted)` arrives!
    app.core.mark_paint_dirty(app.host.driver~);
    let (_, out_x11) = app.render_surface_for_target("", false);
    if out_x11.checksum_u64 == 0u64 || out_x11.vulkan_passes < 1 { return fail(2); }
    if !app.host.driver.dirty_paint { return fail(3); }

    // Rejected present MUST preserve dirty_paint == true; Accepted clears dirty_paint!
    let _ = app.host.driver.on_present_result(zui_host.PresentOutcome.DeferredBackpressure);
    if !app.host.driver.dirty_paint { return fail(4); }
    let _ = app.host.driver.on_present_result(zui_host.PresentOutcome.Accepted);
    if app.host.driver.dirty_paint { return fail(5); }

    // 2. Real HostDriver scheduler deadline scheduling -> earliest_deadline_ns wakes cleanly when due!
    let due_ns = now0 + 5000000u64;
    let _ = app.host.driver.schedule_wake_at(due_ns);
    let st_before = app.host.driver.step(now0 + 1000000u64, 8);
    if st_before.needs_frame || st_before.earliest_deadline_ns != due_ns { return fail(6); }
    let st_due = app.host.driver.step(due_ns, 8);
    if !st_due.needs_frame { return fail(7); }

    // 3. Vulkan lifecycle: detach old surface -> pre-detach PreparedFrame MUST be rejected as StaleSurface!
    let old_surf = app.host.driver.surface;
    let b_old = app.core.render_frame_bundle(app.host.driver~, "");
    app.host.driver.detach_surface();
    let _ = app.vulkan.device_state.detach_surface(old_surf);
    let new_surf = app.host.driver.attach_surface(960.0, 540.0, 1.0);
    app.vulkan.device_state.attach_surface(new_surf);

    let stale_out = app.vulkan.submit_prepared_frame_outcome(b_old.prepared^);
    let stale_rejected = stale_out match {
        zui_host.PresentOutcome.RejectedStaleSurface => true,
        _ => false,
    };
    if !stale_rejected { return fail(8); }

    let b_fresh = app.core.render_frame_bundle(app.host.driver~, "");
    app.vulkan.on_env_changed(app.host.driver.env.rev);
    let fresh_out = app.vulkan.submit_prepared_frame_outcome(b_fresh.prepared^);
    let fresh_ok = fresh_out match {
        zui_host.PresentOutcome.Accepted => true,
        _ => false,
    };
    if !fresh_ok { return fail(9); }

    // 4. R5-P1 Same-surface configure race: prepare rev N -> resize to rev N+1 -> stale rev N receipt
    //    MUST be rejected without clearing new dirty_layout/dirty_paint/pending_wake!
    let old_env_rev = app.host.driver.env.rev;
    let old_layout_rev = app.host.driver.layout_dirty_rev;
    let old_paint_rev = app.host.driver.paint_dirty_rev;
    let b_pre_resize = app.core.render_frame_bundle(app.host.driver~, "");
    app.core.on_viewport_resized(app.host.driver~, 800.0, 480.0);
    app.vulkan.on_env_changed(app.host.driver.env.rev);
    if !app.host.driver.dirty_layout || !app.host.driver.dirty_paint || !app.host.driver.pending_wake {
        return fail(10);
    }
    let stale_env_out = app.vulkan.submit_prepared_frame_for_driver(app.host.driver~, b_pre_resize.prepared^, old_layout_rev, old_paint_rev);
    let stale_env_ok = stale_env_out match {
        zui_host.PresentOutcome.RejectedStaleEnv => true,
        _ => false,
    };
    if !stale_env_ok { return fail(11); }
    if !app.host.driver.dirty_layout || !app.host.driver.dirty_paint || !app.host.driver.pending_wake {
        return fail(12);
    }
    if app.host.driver.last_presented_env_rev == old_env_rev && app.host.driver.late_present_receipts == 0u64 {
        return fail(13);
    }
    return 0;
}

// Stage 7 (Round 8 P0 + Cross-Platform Font Injection):
// 1. Kernel-atomic O_CREAT|O_EXCL returns EEXIST (1) on pre-existing file without altering a single byte.
// 2. Saving prefs & exporting PPM never clobbers pre-existing `view.zui_prefs_tmp` / `shot.zui_ppm_tmp`.
// 3. Missing parent dir for PPM reports ppm_written == false cleanly.
// 4. Linux InspectorApp uses real FreeType + HarfBuzz fonts injected from `zui_platform_linux`.
pub fn test_r8_linux_exclusive_create_and_ppm_failure_parity() -> i32 {
    let sentinel = "ZUI_REPLAY_V1\n1\t10\t0\t0\t0\t1\t0\t0\t0\t1\t保护只读录制\trec/a\t原始字节\n";

    // 1. Direct kernel O_CREAT|O_EXCL collision test: existing file MUST return 1 (EEXIST) & stay intact!
    let existing = "/tmp/zui_r8_oexcl_existing.tmp";
    let _ = fs.remove_file(existing);
    if inspector.linux_exclusive_create_file(existing, sentinel) != 0 { return fail(1); }
    if inspector.linux_exclusive_create_file(existing, "OVERWRITE_ATTEMPT") != 1 { return fail(2); }
    let read_back = fs.read_to_bytes(existing) match {
        .ok(b) => b,
        .err(_) => { return fail(3); },
    };
    if !bytes_eq(read_back.as_slice(), sentinel) { return fail(4); }

    // 2. `view.zui_prefs_tmp` & `shot.zui_ppm_tmp` survive prefs save & PPM export via linux_exclusive_create_file!
    let view_p = "/tmp/zui_r8_linux_view";
    let view_legacy = "/tmp/zui_r8_linux_view.zui_prefs_tmp";
    let shot_p = "/tmp/zui_r8_linux_shot";
    let shot_legacy = "/tmp/zui_r8_linux_shot.zui_ppm_tmp";
    let _ = fs.remove_file(view_p);
    let _ = fs.remove_file(view_legacy);
    let _ = fs.remove_file(shot_p);
    let _ = fs.remove_file(shot_legacy);
    let _ = fs.write_bytes(view_legacy, sentinel);
    let _ = fs.write_bytes(shot_legacy, sentinel);

    let sr = zui_inspector_core.save_prefs_file_checked_with(
        view_p,
        zui_inspector_core.InspectorPrefs.defaults(),
        inspector.linux_exclusive_create_file,
    );
    if !sr.is_ok() { return fail(5); }
    if !fs.exists(view_legacy) { return fail(6); }
    let vl = fs.read_to_bytes(view_legacy) match { .ok(b) => b, .err(_) => { return fail(7); } };
    if !bytes_eq(vl.as_slice(), sentinel) { return fail(8); }

    var app = inspector.InspectorApp.new(320.0, 200.0, 1.0);
    if !app.core.fonts.has_freetype() || !app.core.fonts.has_harfbuzz() { return fail(9); }

    let out_ok = app.render_frame(shot_p);
    if !out_ok.ppm_written || !fs.exists(shot_legacy) { return fail(10); }
    let sl = fs.read_to_bytes(shot_legacy) match { .ok(b) => b, .err(_) => { return fail(11); } };
    if !bytes_eq(sl.as_slice(), sentinel) { return fail(12); }

    // 3. Missing parent dir for PPM reports ppm_written == false!
    let out_bad = app.render_frame("/tmp/zui_r8_missing_parent_dir_987/shot.ppm");
    if out_bad.ppm_written { return fail(13); }

    let _ = fs.remove_file(existing);
    let _ = fs.remove_file(view_p);
    let _ = fs.remove_file(view_legacy);
    let _ = fs.remove_file(shot_p);
    let _ = fs.remove_file(shot_legacy);
    return 0;
}

// Stage 8 (Round 10 P0 · UI-4): Real Linux stat(2) OS identity conflict detection.
// Verifies:
// 1. Hard link (`link(2)`) -> SAME `(st_dev, st_ino)` -> REJECTED!
// 2. Symlink (`symlink(2)`) -> SAME `(st_dev, st_ino)` -> REJECTED!
// 3. Distinct-case sibling (`Clip.zrec` vs `clip.zrec`) on Linux -> ALLOWED!
// 4. Nonexistent parent dir for `--ppm` -> ALLOWED at conflict guard (passes through to exit code 6)!
pub fn test_ui4_linux_stat_hardlink_symlink_case_sensitivity_and_missing_parent() -> i32 {
    let orig = "/tmp/zui_ui4_Clip.zrec";
    let hlink = "/tmp/zui_ui4_hardlink_out.ppm";
    let slink = "/tmp/zui_ui4_symlink_out.ppm";
    let lower_sib = "/tmp/zui_ui4_clip.zrec";
    let no_parent = "/tmp/zui_ui4_definitely_no_parent_dir_xyz/shot.ppm";

    let _ = fs.remove_file(orig);
    let _ = fs.remove_file(hlink);
    let _ = fs.remove_file(slink);
    let _ = fs.remove_file(lower_sib);
    let _ = fs.write_bytes(orig, "ZUI_REPLAY_V1\n");

    let c_orig = "/tmp/zui_ui4_Clip.zrec\0";
    let c_hlink = "/tmp/zui_ui4_hardlink_out.ppm\0";
    let c_slink = "/tmp/zui_ui4_symlink_out.ppm\0";
    let lrc = trust { link(c_orig[0].^&, c_hlink[0].^&) };
    if lrc != 0 { return fail(1); }
    let src = trust { symlink(c_orig[0].^&, c_slink[0].^&) };
    if src != 0 { return fail(2); }

    let cwd = "/tmp";
    let empty_id = zui_inspector_core.ResolvedPathIdentity.empty();
    let id_orig = inspector.resolve_linux_path_identity(cwd, orig);
    let id_hl = inspector.resolve_linux_path_identity(cwd, hlink);
    let id_sl = inspector.resolve_linux_path_identity(cwd, slink);
    let id_low = inspector.resolve_linux_path_identity(cwd, lower_sib);
    let id_nop = inspector.resolve_linux_path_identity(cwd, no_parent);

    // 1. Hard link MUST be rejected!
    let r_hl = zui_inspector_core.check_output_path_conflicts_resolved(
        cwd,
        zui_inspector_core.PathMatchPolicy.PosixCaseSensitive,
        orig,
        id_orig^,
        "",
        empty_id^,
        "",
        empty_id^,
        "",
        empty_id^,
        hlink,
        id_hl^,
    );
    if r_hl.ok { return fail(3); }

    // 2. Symlink MUST be rejected!
    let r_sl = zui_inspector_core.check_output_path_conflicts_resolved(
        cwd,
        zui_inspector_core.PathMatchPolicy.PosixCaseSensitive,
        orig,
        id_orig^,
        "",
        empty_id^,
        "",
        empty_id^,
        "",
        empty_id^,
        slink,
        id_sl^,
    );
    if r_sl.ok { return fail(4); }

    // 3. Distinct-case sibling on Linux (`zui_ui4_Clip.zrec` vs `zui_ui4_clip.zrec`) MUST be allowed!
    let r_low = zui_inspector_core.check_output_path_conflicts_resolved(
        cwd,
        zui_inspector_core.PathMatchPolicy.PosixCaseSensitive,
        orig,
        id_orig^,
        "",
        empty_id^,
        "",
        empty_id^,
        "",
        empty_id^,
        lower_sib,
        id_low^,
    );
    if !r_low.ok { return fail(5); }

    // 4. Nonexistent parent dir MUST be allowed at conflict check (so write-time error 6 fires)!
    let r_nop = zui_inspector_core.check_output_path_conflicts_resolved(
        cwd,
        zui_inspector_core.PathMatchPolicy.PosixCaseSensitive,
        orig,
        id_orig^,
        "",
        empty_id^,
        "",
        empty_id^,
        "",
        empty_id^,
        no_parent,
        id_nop^,
    );
    if !r_nop.ok { return fail(6); }

    let _ = fs.remove_file(orig);
    let _ = fs.remove_file(hlink);
    let _ = fs.remove_file(slink);
    return 0;
}

// Stage 9 (Round 11 P0 · UI-4): Real Linux symlink + `..` parent resolution on missing outputs.
// Exact GPT-6 counterexample:
//   `real/dir` + symlink `s -> real/dir` + `--prefs real/out --ppm s/../out`
// MUST resolve BOTH parents to `real` (same `(st_dev, st_ino)` & canonical `/.../real/out`)
// and reject as PathConflict (`!ok`), while:
//   - Control 1: `real/Out` vs `s/../out` on case-sensitive Linux -> ALLOWED (`ok`)
//   - Control 2: `out` vs `s/../out` (different parent dirs `<cwd>` vs `<cwd>/real`) -> ALLOWED (`ok`)
//   - Control 3: `/tmp/no_such_dir_ui4_r11/shot.ppm` -> ALLOWED at conflict guard (passes to exit 6)
pub fn test_ui4_r11_linux_symlink_dotdot_missing_outputs_and_controls() -> i32 {
    let base = "/tmp/zui_ui4_r11_sym_dotdot";
    let c_base = "/tmp/zui_ui4_r11_sym_dotdot\0";
    let c_real = "/tmp/zui_ui4_r11_sym_dotdot/real\0";
    let c_real_dir = "/tmp/zui_ui4_r11_sym_dotdot/real/dir\0";
    let c_sym = "/tmp/zui_ui4_r11_sym_dotdot/s\0";
    let c_sym_target = "real/dir\0";

    // Clean any leftovers from a previous run
    let _ = fs.remove_file("/tmp/zui_ui4_r11_sym_dotdot/real/out");
    let _ = fs.remove_file("/tmp/zui_ui4_r11_sym_dotdot/real/Out");
    let _ = fs.remove_file("/tmp/zui_ui4_r11_sym_dotdot/out");
    trust {
        let _ = unlink(c_sym[0].^&);
        let _ = rmdir(c_real_dir[0].^&);
        let _ = rmdir(c_real[0].^&);
        let _ = rmdir(c_base[0].^&);
    }

    let mk1 = trust { mkdir(c_base[0].^&, 493u32) }; // 0o755
    if mk1 != 0 { return fail(1); }
    let mk2 = trust { mkdir(c_real[0].^&, 493u32) };
    if mk2 != 0 { return fail(2); }
    let mk3 = trust { mkdir(c_real_dir[0].^&, 493u32) };
    if mk3 != 0 { return fail(3); }
    let sym_rc = trust { symlink(c_sym_target[0].^&, c_sym[0].^&) };
    if sym_rc != 0 { return fail(4); }

    let empty_id = zui_inspector_core.ResolvedPathIdentity.empty();
    let id_real_out = inspector.resolve_linux_path_identity(base, "real/out");
    let id_sym_dotdot_out = inspector.resolve_linux_path_identity(base, "s/../out");
    let id_real_Out = inspector.resolve_linux_path_identity(base, "real/Out");
    let id_root_out = inspector.resolve_linux_path_identity(base, "out");
    let id_no_parent = inspector.resolve_linux_path_identity(base, "/tmp/no_such_dir_ui4_r11/shot.ppm");

    // Verify OS parent identity of `real/out` and `s/../out` are identical MissingWithParent!
    if !id_real_out.kind.eq(zui_inspector_core.PathIdentityKind.MissingWithParent) { return fail(5); }
    if !id_sym_dotdot_out.kind.eq(zui_inspector_core.PathIdentityKind.MissingWithParent) { return fail(6); }
    if id_real_out.parent_dev_or_vol != id_sym_dotdot_out.parent_dev_or_vol
        || id_real_out.parent_id_lo != id_sym_dotdot_out.parent_id_lo
        || id_real_out.parent_id_lo == 0u64
    {
        return fail(7);
    }
    if !bytes_eq(id_real_out.canonical_path.as_slice(), id_sym_dotdot_out.canonical_path.as_slice()) {
        return fail(8);
    }

    // 1. Exact GPT-6 counterexample: `--prefs real/out --ppm s/../out` MUST conflict!
    let r_conflict = zui_inspector_core.check_output_path_conflicts_resolved(
        base,
        zui_inspector_core.PathMatchPolicy.PosixCaseSensitive,
        "", empty_id^, "", empty_id^, "", empty_id^,
        "real/out", id_real_out^,
        "s/../out", id_sym_dotdot_out^,
    );
    if r_conflict.ok { return fail(9); }

    // 2. Control 1: `--prefs real/Out --ppm s/../out` on case-sensitive Linux MUST be allowed!
    let r_diff_case = zui_inspector_core.check_output_path_conflicts_resolved(
        base,
        zui_inspector_core.PathMatchPolicy.PosixCaseSensitive,
        "", empty_id^, "", empty_id^, "", empty_id^,
        "real/Out", id_real_Out^,
        "s/../out", id_sym_dotdot_out^,
    );
    if !r_diff_case.ok { return fail(10); }

    // 3. Control 2: `--prefs out --ppm s/../out` (different real parent dirs `<base>` vs `<base>/real`) MUST be allowed!
    let r_diff_parent = zui_inspector_core.check_output_path_conflicts_resolved(
        base,
        zui_inspector_core.PathMatchPolicy.PosixCaseSensitive,
        "", empty_id^, "", empty_id^, "", empty_id^,
        "out", id_root_out^,
        "s/../out", id_sym_dotdot_out^,
    );
    if !r_diff_parent.ok { return fail(11); }

    // 4. Control 3: `--ppm /tmp/no_such_dir_ui4_r11/shot.ppm` MUST pass through to exit 6!
    let r_no_parent = zui_inspector_core.check_output_path_conflicts_resolved(
        base,
        zui_inspector_core.PathMatchPolicy.PosixCaseSensitive,
        "", empty_id^, "", empty_id^, "", empty_id^,
        "real/out", id_real_out^,
        "/tmp/no_such_dir_ui4_r11/shot.ppm", id_no_parent^,
    );
    if !r_no_parent.ok { return fail(12); }

    trust {
        let _ = unlink(c_sym[0].^&);
        let _ = rmdir(c_real_dir[0].^&);
        let _ = rmdir(c_real[0].^&);
        let _ = rmdir(c_base[0].^&);
    }
    return 0;
}

// Stage 8c (Round 12 P0 · UI-4): Real Linux dangling symlink collision detection via lstat(2)+readlink(2).
// Verifies exact GPT-6 Round-11 counterexamples + symlink chain/loop/unresolvable + controls:
//   1. `alias -> out` (`out` does not exist):
//      - `--prefs alias --ppm out` -> REJECTED!
//      - `--prefs out --ppm alias` -> REJECTED!
//      - `--prefs alias --ppm alias` -> REJECTED!
//   2. Two dangling symlinks `alias -> out` & `alias2 -> out`, plus chained `alias3 -> alias`:
//      - `--prefs alias --ppm alias2` -> REJECTED!
//      - `--prefs alias3 --ppm out` -> REJECTED!
//   3. Symlink loop `loop_a -> loop_b`, `loop_b -> loop_a` -> indeterminate -> REJECTED!
//   4. Dangling symlink to missing parent `bad_alias -> /tmp/zui_ui4_r12_no_parent_xyz/out` -> indeterminate -> REJECTED!
//   5. Controls:
//      - Plain missing parent `/tmp/zui_ui4_r12_no_parent_xyz/shot.ppm` -> ALLOWED at guard (passes through to exit 6)!
//      - Distinct-case POSIX sibling `--prefs alias --ppm Out` and `--prefs Out.prefs --ppm out.ppm` -> ALLOWED!
pub fn test_ui4_r12_linux_dangling_symlink_collisions_and_controls() -> i32 {
    let base = "/tmp/zui_ui4_r12_dangling";
    let p_alias = "/tmp/zui_ui4_r12_dangling/alias";
    let p_alias2 = "/tmp/zui_ui4_r12_dangling/alias2";
    let p_alias3 = "/tmp/zui_ui4_r12_dangling/alias3";
    let p_loop_a = "/tmp/zui_ui4_r12_dangling/loop_a";
    let p_loop_b = "/tmp/zui_ui4_r12_dangling/loop_b";
    let p_bad_alias = "/tmp/zui_ui4_r12_dangling/bad_alias";

    var c_base: Vec<u8> = Vec.new();
    zui_inspector_core.push_bytes(c_base~, base);
    c_base.push(0u8);
    var c_alias: Vec<u8> = Vec.new();
    zui_inspector_core.push_bytes(c_alias~, p_alias);
    c_alias.push(0u8);
    var c_alias2: Vec<u8> = Vec.new();
    zui_inspector_core.push_bytes(c_alias2~, p_alias2);
    c_alias2.push(0u8);
    var c_alias3: Vec<u8> = Vec.new();
    zui_inspector_core.push_bytes(c_alias3~, p_alias3);
    c_alias3.push(0u8);
    var c_loop_a: Vec<u8> = Vec.new();
    zui_inspector_core.push_bytes(c_loop_a~, p_loop_a);
    c_loop_a.push(0u8);
    var c_loop_b: Vec<u8> = Vec.new();
    zui_inspector_core.push_bytes(c_loop_b~, p_loop_b);
    c_loop_b.push(0u8);
    var c_bad_alias: Vec<u8> = Vec.new();
    zui_inspector_core.push_bytes(c_bad_alias~, p_bad_alias);
    c_bad_alias.push(0u8);

    var c_tgt_out: Vec<u8> = Vec.new();
    zui_inspector_core.push_bytes(c_tgt_out~, "out");
    c_tgt_out.push(0u8);
    var c_tgt_alias: Vec<u8> = Vec.new();
    zui_inspector_core.push_bytes(c_tgt_alias~, "alias");
    c_tgt_alias.push(0u8);
    var c_tgt_loop_a: Vec<u8> = Vec.new();
    zui_inspector_core.push_bytes(c_tgt_loop_a~, "loop_a");
    c_tgt_loop_a.push(0u8);
    var c_tgt_loop_b: Vec<u8> = Vec.new();
    zui_inspector_core.push_bytes(c_tgt_loop_b~, "loop_b");
    c_tgt_loop_b.push(0u8);
    var c_tgt_missing_parent: Vec<u8> = Vec.new();
    zui_inspector_core.push_bytes(c_tgt_missing_parent~, "/tmp/zui_ui4_r12_no_parent_xyz/out");
    c_tgt_missing_parent.push(0u8);

    var rc_s1: i32 = -1;
    var rc_s2: i32 = -1;
    var rc_s3: i32 = -1;
    var rc_la: i32 = -1;
    var rc_lb: i32 = -1;
    var rc_bad: i32 = -1;
    trust {
        let _ = unlink(c_alias[0].^&);
        let _ = unlink(c_alias2[0].^&);
        let _ = unlink(c_alias3[0].^&);
        let _ = unlink(c_loop_a[0].^&);
        let _ = unlink(c_loop_b[0].^&);
        let _ = unlink(c_bad_alias[0].^&);
        let _ = rmdir(c_base[0].^&);
        let _ = mkdir(c_base[0].^&, 493u32);
        rc_s1 = symlink(c_tgt_out[0].^&, c_alias[0].^&);
        rc_s2 = symlink(c_tgt_out[0].^&, c_alias2[0].^&);
        rc_s3 = symlink(c_tgt_alias[0].^&, c_alias3[0].^&);
        rc_la = symlink(c_tgt_loop_b[0].^&, c_loop_a[0].^&);
        rc_lb = symlink(c_tgt_loop_a[0].^&, c_loop_b[0].^&);
        rc_bad = symlink(c_tgt_missing_parent[0].^&, c_bad_alias[0].^&);
    }
    if rc_s1 != 0 || rc_s2 != 0 || rc_s3 != 0 || rc_la != 0 || rc_lb != 0 || rc_bad != 0 {
        return fail(1);
    }

    let empty_id = zui_inspector_core.ResolvedPathIdentity.empty();
    let id_alias = inspector.resolve_linux_path_identity(base, "alias");
    let id_alias2 = inspector.resolve_linux_path_identity(base, "alias2");
    let id_alias3 = inspector.resolve_linux_path_identity(base, "alias3");
    let id_out = inspector.resolve_linux_path_identity(base, "out");
    let id_upper_out = inspector.resolve_linux_path_identity(base, "Out");
    let id_loop_a = inspector.resolve_linux_path_identity(base, "loop_a");
    let id_bad_alias = inspector.resolve_linux_path_identity(base, "bad_alias");
    let id_no_parent = inspector.resolve_linux_path_identity(base, "/tmp/zui_ui4_r12_no_parent_xyz/shot.ppm");
    let id_out_prefs = inspector.resolve_linux_path_identity(base, "Out.prefs");
    let id_out_ppm = inspector.resolve_linux_path_identity(base, "out.ppm");

    // Verify dangling symlink resolved to target `out` in `base`, while loop & bad_alias are indeterminate.
    if !id_alias.kind.eq(zui_inspector_core.PathIdentityKind.MissingWithParent) { return fail(2); }
    if !bytes_eq(id_alias.leaf_name.as_slice(), "out") { return fail(3); }
    if !id_alias3.kind.eq(zui_inspector_core.PathIdentityKind.MissingWithParent) { return fail(4); }
    if !bytes_eq(id_alias3.leaf_name.as_slice(), "out") { return fail(5); }
    if !id_loop_a.kind.eq(zui_inspector_core.PathIdentityKind.Unresolvable) || id_loop_a.id_lo == 0u64 {
        return fail(6);
    }
    if !id_bad_alias.kind.eq(zui_inspector_core.PathIdentityKind.Unresolvable) || id_bad_alias.id_lo == 0u64 {
        return fail(7);
    }
    if !id_no_parent.kind.eq(zui_inspector_core.PathIdentityKind.Unresolvable) || id_no_parent.id_lo != 0u64 {
        return fail(8);
    }

    // 1. Exact GPT-6 Round-11 counterexamples (both directions!) MUST conflict!
    if zui_inspector_core.check_output_path_conflicts_resolved(
        base, zui_inspector_core.PathMatchPolicy.PosixCaseSensitive,
        "", empty_id^, "", empty_id^, "", empty_id^,
        "alias", id_alias^, "out", id_out^,
    ).ok { return fail(9); }

    if zui_inspector_core.check_output_path_conflicts_resolved(
        base, zui_inspector_core.PathMatchPolicy.PosixCaseSensitive,
        "", empty_id^, "", empty_id^, "", empty_id^,
        "out", id_out^, "alias", id_alias^,
    ).ok { return fail(10); }

    if zui_inspector_core.check_output_path_conflicts_resolved(
        base, zui_inspector_core.PathMatchPolicy.PosixCaseSensitive,
        "", empty_id^, "", empty_id^, "", empty_id^,
        "alias", id_alias^, "alias", id_alias^,
    ).ok { return fail(11); }

    // 2. Two dangling symlinks to same target + chained symlink -> MUST conflict!
    if zui_inspector_core.check_output_path_conflicts_resolved(
        base, zui_inspector_core.PathMatchPolicy.PosixCaseSensitive,
        "", empty_id^, "", empty_id^, "", empty_id^,
        "alias", id_alias^, "alias2", id_alias2^,
    ).ok { return fail(12); }

    if zui_inspector_core.check_output_path_conflicts_resolved(
        base, zui_inspector_core.PathMatchPolicy.PosixCaseSensitive,
        "", empty_id^, "", empty_id^, "", empty_id^,
        "alias3", id_alias3^, "out", id_out^,
    ).ok { return fail(13); }

    // 3. Symlink loop & dangling symlink with missing target parent -> MUST fail closed (exit 5)!
    if zui_inspector_core.check_output_path_conflicts_resolved(
        base, zui_inspector_core.PathMatchPolicy.PosixCaseSensitive,
        "", empty_id^, "", empty_id^, "", empty_id^,
        "loop_a", id_loop_a^, "out.ppm", id_out_ppm^,
    ).ok { return fail(14); }

    if zui_inspector_core.check_output_path_conflicts_resolved(
        base, zui_inspector_core.PathMatchPolicy.PosixCaseSensitive,
        "", empty_id^, "", empty_id^, "", empty_id^,
        "", empty_id^, "loop_a", id_loop_a^,
    ).ok { return fail(15); }

    if zui_inspector_core.check_output_path_conflicts_resolved(
        base, zui_inspector_core.PathMatchPolicy.PosixCaseSensitive,
        "", empty_id^, "", empty_id^, "", empty_id^,
        "bad_alias", id_bad_alias^, "out.ppm", id_out_ppm^,
    ).ok { return fail(16); }

    // 4. Controls: missing parent passes through to exit 6; distinct-case POSIX siblings allowed!
    if !zui_inspector_core.check_output_path_conflicts_resolved(
        base, zui_inspector_core.PathMatchPolicy.PosixCaseSensitive,
        "", empty_id^, "", empty_id^, "", empty_id^,
        "Out.prefs", id_out_prefs^, "/tmp/zui_ui4_r12_no_parent_xyz/shot.ppm", id_no_parent^,
    ).ok { return fail(17); }

    if !zui_inspector_core.check_output_path_conflicts_resolved(
        base, zui_inspector_core.PathMatchPolicy.PosixCaseSensitive,
        "", empty_id^, "", empty_id^, "", empty_id^,
        "alias", id_alias^, "Out", id_upper_out^,
    ).ok { return fail(18); }

    if !zui_inspector_core.check_output_path_conflicts_resolved(
        base, zui_inspector_core.PathMatchPolicy.PosixCaseSensitive,
        "", empty_id^, "", empty_id^, "", empty_id^,
        "Out.prefs", id_out_prefs^, "out.ppm", id_out_ppm^,
    ).ok { return fail(19); }

    trust {
        let _ = unlink(c_alias[0].^&);
        let _ = unlink(c_alias2[0].^&);
        let _ = unlink(c_alias3[0].^&);
        let _ = unlink(c_loop_a[0].^&);
        let _ = unlink(c_loop_b[0].^&);
        let _ = unlink(c_bad_alias[0].^&);
        let _ = rmdir(c_base[0].^&);
    }
    return 0;
}

// Stage 11 (G9.11): End-to-End InspectorApp + Real Background Search Worker (Rapid Typing Burst,
// Real FreeType/HarfBuzz Frame Render After Commit, Swap-B Stale Rejection & Clean Shutdown).
pub fn test_g911_inspector_app_bg_search_e2e_burst_and_render() -> i32 {
    var app = inspector.InspectorApp.new(640.0, 400.0, 1.0);
    app.sync_ui();

    // Sync reference count for "输入法"
    app.core.set_search_query(app.host.driver~, "输入法");
    let expected_ime = app.core.filtered_indices.len();
    if expected_ime != 87 { return fail(1); }
    app.core.set_search_query(app.host.driver~, "");

    app.core.set_search_execution_mode(zui_inspector_core.SearchExecutionMode.ForceAsync);
    app.core.bg_test_delay_ms = 10u64;

    bus_s: {
        let bus = zui_inspector_core.BgSearchBus.new()@bus_s;
        w_s: {
            let worker = go@w_s zui_inspector_core.bg_search_worker_loop(bus);
            app.core.attach_bg_search(true);
            zui_inspector_core.sync_bg_search_bus(bus, app.core~);

            let t0 = time.monotonic_ns();
            while atomic_load_ordered(bus.snapshots_installed^, MemoryOrder.Acquire) < 1i64 {
                if time.monotonic_ns() - t0 > 2000000000u64 {
                    zui_inspector_core.shutdown_bg_search_bus(bus, app.core~);
                    let _ = worker.wait();
                    return fail(2);
                }
                task.sleep_ms(1u64);
            }

            // Focus search box via real Ctrl+F and type "输" -> "入" -> "法"
            let ctrl_f = zui_abi.KeyEvent {
                intent: zui_abi.KeyIntent.Find,
                physical_key: 41u32,
                pressed: true,
                repeat: false,
                modifiers: zui_abi.Modifiers.new(false, true, false, false),
                timestamp_ns: 100u64,
            };
            let _ = app.core.handle_key_and_text(app.host.driver~, ctrl_f, 102u64, "");
            if !app.core.is_search_focused() {
                zui_inspector_core.shutdown_bg_search_bus(bus, app.core~);
                let _ = worker.wait();
                return fail(3);
            }

            let plain_key = zui_abi.KeyEvent {
                intent: zui_abi.KeyIntent.None,
                physical_key: 0u32,
                pressed: true,
                repeat: false,
                modifiers: zui_abi.Modifiers.none(),
                timestamp_ns: 200u64,
            };
            let _ = app.core.handle_key_and_text(app.host.driver~, plain_key, 0u64, "输");
            zui_inspector_core.sync_bg_search_bus(bus, app.core~);
            let _ = app.core.handle_key_and_text(app.host.driver~, plain_key, 0u64, "入");
            zui_inspector_core.sync_bg_search_bus(bus, app.core~);
            let _ = app.core.handle_key_and_text(app.host.driver~, plain_key, 0u64, "法");
            zui_inspector_core.sync_bg_search_bus(bus, app.core~);

            // Poll until final query commits
            let t1 = time.monotonic_ns();
            while app.core.search_in_flight {
                let _ = zui_inspector_core.poll_bg_search_bus(bus, app.core~, app.host.driver~);
                if app.core.search_in_flight {
                    if time.monotonic_ns() - t1 > 3000000000u64 {
                        zui_inspector_core.shutdown_bg_search_bus(bus, app.core~);
                        let _ = worker.wait();
                        return fail(4);
                    }
                    task.sleep_ms(1u64);
                }
            }

            if app.core.filtered_indices.len() != expected_ime {
                zui_inspector_core.shutdown_bg_search_bus(bus, app.core~);
                let _ = worker.wait();
                return fail(5);
            }

            // Render real FreeType/HarfBuzz frame after async commit
            let out = app.render_frame("");
            if out.checksum_u64 == 0u64 || out.glyph_count < 40 {
                zui_inspector_core.shutdown_bg_search_bus(bus, app.core~);
                let _ = worker.wait();
                return fail(6);
            }

            zui_inspector_core.shutdown_bg_search_bus(bus, app.core~);
            let stats = worker.wait();
            if stats.snapshots_installed != 1i64 || stats.jobs_completed < 1i64 {
                return fail(7);
            }
        }
    }
    return 0;
}

// Stage 12 (Round 10 UI-5):
// Verify run_live_wayland_window fails closed with exit code 8 when initial frame commit
// fails due to compositor disconnect (EOF) or protocol error (wl_display.error).
pub fn test_r10_wayland_first_frame_failure_returns_exit_8() -> i32 {
    // 1. Compositor disconnects before initial frame commit -> MUST return exit code 8!
    let (c_fd1, s_fd1) = zui_platform_linux.wl_create_unix_socketpair();
    if c_fd1 < 0 || s_fd1 < 0 { return fail(1); }
    zui_platform_linux.wl_close_fd(s_fd1);

    let win1 = zui_platform_linux.WaylandLiveWindow.attach_connected_socket_for_wire_test(
        c_fd1,
        4u32,
        5u32,
        6u32,
        7u32,
        320,
        240,
    );
    var app1 = inspector.InspectorApp.new(320.0, 240.0, 1.0);
    let rc1 = app1.run_live_wayland_window(win1, 0, "", false);
    if rc1 != 8 { return fail(2); }

    // 2. Compositor injects wl_display.error before initial frame commit -> MUST return exit code 8!
    let (c_fd2, s_fd2) = zui_platform_linux.wl_create_unix_socketpair();
    if c_fd2 < 0 || s_fd2 < 0 { return fail(3); }
    var err_pkt: Vec<u8> = Vec.new();
    zui_platform_linux.wl_encode_wire_header(err_pkt~, 1u32, 20u32, 0u32);
    zui_platform_linux.wl_encode_u32_le(err_pkt~, 5u32);
    zui_platform_linux.wl_encode_u32_le(err_pkt~, 1u32);
    zui_platform_linux.wl_encode_u32_le(err_pkt~, 1u32);
    zui_platform_linux.wl_encode_u32_le(err_pkt~, 0u32);
    if !zui_platform_linux.wl_send_wire_packet(s_fd2, err_pkt.as_slice()) {
        zui_platform_linux.wl_close_fd(c_fd2);
        zui_platform_linux.wl_close_fd(s_fd2);
        return fail(4);
    }
    let win2 = zui_platform_linux.WaylandLiveWindow.attach_connected_socket_for_wire_test(
        c_fd2,
        4u32,
        5u32,
        6u32,
        7u32,
        320,
        240,
    );
    var app2 = inspector.InspectorApp.new(320.0, 240.0, 1.0);
    let rc2 = app2.run_live_wayland_window(win2, 0, "", false);
    zui_platform_linux.wl_close_fd(s_fd2);
    if rc2 != 8 { return fail(5); }
    return 0;
}

fn read_exact_bytes(fd: i32, out: [u8]~, count: i64) -> bool {
    var got: i64 = 0;
    while got < count {
        var n: i64 = -1;
        trust {
            n = read(fd, out[got].~&, usize(count - got));
        }
        if n <= 0 {
            return false;
        }
        got += n;
    }
    return true;
}

fn read_u32_le_slice(b: [u8]^, off: i64) -> u32 {
    return u32(b[off])
        | (u32(b[off + 1]) << 8u32)
        | (u32(b[off + 2]) << 16u32)
        | (u32(b[off + 3]) << 24u32);
}

// peer_mode:
//   0 = send delayed async wl_buffer.release (~15ms after frame 2 roundtrip)
//   1 = inject wl_display.error on frame 2 roundtrip and disconnect
//   2 = frame 2 roundtrip succeeds, never send wl_buffer.release (keep socket open until client closes)
fn run_mock_wayland_smoke_peer(server_fd: i32, peer_mode: i32) {
    var hdr: Vec<u8> = Vec.new();
    var h_i: i64 = 0;
    while h_i < 8 {
        hdr.push(0u8);
        h_i += 1;
    }
    var payload: Vec<u8> = Vec.new();
    var i: i64 = 0;
    while i < 256 {
        payload.push(0u8);
        i += 1;
    }
    var sync_count: i32 = 0;
    while true {
        if !read_exact_bytes(server_fd, hdr.as_mut_slice(), 8) {
            break;
        }
        let obj_id = read_u32_le_slice(hdr.as_slice(), 0);
        let word1 = read_u32_le_slice(hdr.as_slice(), 4);
        let msg_size = i64((word1 >> 16u32) & 65535u32);
        let opcode = word1 & 65535u32;
        let payload_len = msg_size - 8;
        if payload_len < 0 || payload_len > 256 {
            break;
        }
        if payload_len > 0 {
            if !read_exact_bytes(server_fd, payload.as_mut_slice(), payload_len) {
                break;
            }
        }
        // wl_display(1).sync(cb_id) -> opcode 0
        if obj_id == 1u32 && opcode == 0u32 && payload_len >= 4 {
            let cb_id = read_u32_le_slice(payload.as_slice(), 0);
            sync_count += 1;
            if sync_count == 2 && peer_mode == 1 {
                // Inject wl_display.error on frame 2 roundtrip and disconnect!
                var err_pkt: Vec<u8> = Vec.new();
                zui_platform_linux.wl_encode_wire_header(err_pkt~, 1u32, 20u32, 0u32);
                zui_platform_linux.wl_encode_u32_le(err_pkt~, 5u32);
                zui_platform_linux.wl_encode_u32_le(err_pkt~, 1u32);
                zui_platform_linux.wl_encode_u32_le(err_pkt~, 1u32);
                zui_platform_linux.wl_encode_u32_le(err_pkt~, 0u32);
                let _ = zui_platform_linux.wl_send_wire_packet(server_fd, err_pkt.as_slice());
                break;
            }
            // Reply wl_callback(cb_id).done(0)
            var done_pkt: Vec<u8> = Vec.new();
            zui_platform_linux.wl_encode_wire_header(done_pkt~, cb_id, 12u32, 0u32);
            zui_platform_linux.wl_encode_u32_le(done_pkt~, 0u32);
            if !zui_platform_linux.wl_send_wire_packet(server_fd, done_pkt.as_slice()) {
                break;
            }
            if sync_count == 2 && peer_mode == 0 {
                // Simulate Weston 14 async wl_buffer.release arriving 15ms AFTER frame 2 roundtrip!
                trust { let _ = usleep(15000u32); }
                var rel_pkt: Vec<u8> = Vec.new();
                // attach_connected_socket_for_wire_test allocates pool=10, buf0=11, buf1=12
                zui_platform_linux.wl_encode_wire_header(rel_pkt~, 11u32, 8u32, 0u32);
                if !zui_platform_linux.wl_send_wire_packet(server_fd, rel_pkt.as_slice()) {
                    break;
                }
            }
        }
    }
    zui_platform_linux.wl_close_fd(server_fd);
}

// Stage 10 (Round 11/12 UI-5 + G9.11):
// 1. In --wayland-smoke, if frame 2 fails (protocol error / disconnect), return exit code 8!
// 2. In --wayland-smoke, when wl_buffer.release arrives asynchronously ~15ms after frame 2 roundtrip,
//    bounded wait captures the release and exits cleanly with exit code 0 without waiting 500ms!
// 3. In --wayland-smoke, when wl_buffer.release never arrives within 500ms (0 releases),
//    unified release wait fails closed with exit code 8!
pub fn test_r11_wayland_smoke_frame2_failure_and_delayed_release() -> i32 {
    // 1. Frame 2 failure -> MUST return exit code 8!
    let (c_fd1, s_fd1) = zui_platform_linux.wl_create_unix_socketpair();
    if c_fd1 < 0 || s_fd1 < 0 { return fail(1); }
    var pid1: i32 = -1;
    trust { pid1 = fork(); }
    if pid1 < 0 {
        zui_platform_linux.wl_close_fd(c_fd1);
        zui_platform_linux.wl_close_fd(s_fd1);
        return fail(2);
    }
    if pid1 == 0 {
        zui_platform_linux.wl_close_fd(c_fd1);
        run_mock_wayland_smoke_peer(s_fd1, 1);
        trust { _exit(0); }
    }
    zui_platform_linux.wl_close_fd(s_fd1);
    let win1 = zui_platform_linux.WaylandLiveWindow.attach_connected_socket_for_wire_test(
        c_fd1, 4u32, 5u32, 6u32, 7u32, 320, 240,
    );
    var app1 = inspector.InspectorApp.new(320.0, 240.0, 1.0);
    let rc1 = app1.run_live_wayland_window(win1, 0, "", true);
    var st1: i32 = 0;
    trust { let _ = waitpid(pid1, st1.~&, 0); }
    if rc1 != 8 { return fail(3); }

    // 2. Delayed async wl_buffer.release (~15ms after frame 2 roundtrip) -> MUST exit 0 immediately (< 450ms)!
    let (c_fd2, s_fd2) = zui_platform_linux.wl_create_unix_socketpair();
    if c_fd2 < 0 || s_fd2 < 0 { return fail(4); }
    var pid2: i32 = -1;
    trust { pid2 = fork(); }
    if pid2 < 0 {
        zui_platform_linux.wl_close_fd(c_fd2);
        zui_platform_linux.wl_close_fd(s_fd2);
        return fail(5);
    }
    if pid2 == 0 {
        zui_platform_linux.wl_close_fd(c_fd2);
        run_mock_wayland_smoke_peer(s_fd2, 0);
        trust { _exit(0); }
    }
    zui_platform_linux.wl_close_fd(s_fd2);
    let win2 = zui_platform_linux.WaylandLiveWindow.attach_connected_socket_for_wire_test(
        c_fd2, 4u32, 5u32, 6u32, 7u32, 320, 240,
    );
    var app2 = inspector.InspectorApp.new(320.0, 240.0, 1.0);
    let t_start = zui_platform_linux.monotonic_now_ns();
    let rc2 = app2.run_live_wayland_window(win2, 0, "", true);
    let t_elapsed = zui_platform_linux.monotonic_now_ns() - t_start;
    var st2: i32 = 0;
    trust { let _ = waitpid(pid2, st2.~&, 0); }
    if rc2 != 0 { return fail(6); }
    // Note: elapsed includes rendering two 320x240 frames + ~15ms wait, should finish well below 450ms!
    if t_elapsed >= 450000000u64 { return fail(7); }

    // 3. Timeout with 0 wl_buffer.release -> MUST fail closed with exit code 8 after bounded 500ms wait!
    let (c_fd3, s_fd3) = zui_platform_linux.wl_create_unix_socketpair();
    if c_fd3 < 0 || s_fd3 < 0 { return fail(8); }
    var pid3: i32 = -1;
    trust { pid3 = fork(); }
    if pid3 < 0 {
        zui_platform_linux.wl_close_fd(c_fd3);
        zui_platform_linux.wl_close_fd(s_fd3);
        return fail(9);
    }
    if pid3 == 0 {
        zui_platform_linux.wl_close_fd(c_fd3);
        run_mock_wayland_smoke_peer(s_fd3, 2);
        trust { _exit(0); }
    }
    zui_platform_linux.wl_close_fd(s_fd3);
    let win3 = zui_platform_linux.WaylandLiveWindow.attach_connected_socket_for_wire_test(
        c_fd3, 4u32, 5u32, 6u32, 7u32, 320, 240,
    );
    var app3 = inspector.InspectorApp.new(320.0, 240.0, 1.0);
    let t_start3 = zui_platform_linux.monotonic_now_ns();
    let rc3 = app3.run_live_wayland_window(win3, 0, "", true);
    let t_elapsed3 = zui_platform_linux.monotonic_now_ns() - t_start3;
    var st3: i32 = 0;
    trust { let _ = waitpid(pid3, st3.~&, 0); }
    if rc3 != 8 { return fail(10); }
    if t_elapsed3 < 450000000u64 { return fail(11); }
    return 0;
}
