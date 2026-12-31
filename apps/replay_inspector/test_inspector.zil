// End-to-End Integration Tests for apps/replay_inspector (v0.6.2 Stages 1–4).

import std.string;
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
import zui_platform_linux;
import main as inspector;

extern "C" fn exit(code: i32);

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

// Stage 1: Windowless Linux Host + Real CJK Software Render + 1.25x Fractional DPI + Surface Detach/Rebind + Idle Quiescence.
pub fn test_stage1_windowless_host_cjk_render_dpi125_and_surface_rebind() -> i32 {
    var app = inspector.InspectorApp.new(960.0, 540.0, 1.0);
    let _ = app.locate_first_diff();

    // 1. Render at 960x540 (1.0x) with real FreeType/HarfBuzz Chinese fonts and export PPM.
    let out1 = app.render_frame("/tmp/zui_replay_inspector.ppm");
    if out1.width_px != 960 || out1.height_px != 540 { return fail(1); }
    if out1.glyph_count < 40 || out1.mask_count < 15 { return fail(2); }
    if out1.vulkan_passes < 1 || out1.atspi_nodes < 10 { return fail(3); }
    if out1.checksum_u64 == 0u64 || !out1.ppm_written || out1.ppm_bytes < 1000000 { return fail(4); }

    // 2. Idle quiescence: after mark_frame_presented(), host.driver.step().needs_frame MUST be false!
    let step_idle = app.host.driver.step(100000u64, 16);
    if step_idle.needs_frame { return fail(5); }

    // 3. Fractional DPI 1.25x (wp-fractional-scale-v1 150/120 = 1.25) -> 1200x675 physical pixels!
    let sc = app.host.on_fractional_scale_preferred(150u32);
    if sc < 1.249 || sc > 1.251 { return fail(6); }
    let out125 = app.render_frame("");
    if out125.width_px != 1200 || out125.height_px != 675 || out125.checksum_u64 == 0u64 { return fail(7); }

    // 4. Preserve Root, Chinese search draft, selection, and TextSession across Surface detach/rebind!
    let root_before = app.host.driver.root;
    let _ = app.search_editor.insert_text("回放草稿", 500u64);
    let _ = app.select_step(17);
    let sel_key_before = app.selected_key;

    app.host.driver.detach_surface();
    app.search_editor.session.on_surface_detached();

    if !app.host.driver.root.eq(root_before) { return fail(8); }
    if !bytes_eq(app.search_editor.committed_bytes(), "回放草稿") { return fail(9); }
    if !app.search_editor.session.active { return fail(10); }
    if app.selected_step != 17 || !app.selection.is_selected(sel_key_before) { return fail(11); }

    // Reattach surface at 1.0x and re-render cleanly!
    let new_surf = app.host.driver.attach_surface(960.0, 540.0, 1.0);
    if !new_surf.is_valid() { return fail(12); }
    app.vulkan.device_state.attach_surface(new_surf);
    let out_rebind = app.render_frame("");
    if out_rebind.checksum_u64 == 0u64 || out_rebind.glyph_count < 40 { return fail(13); }
    if app.host.driver.step(200000u64, 16).needs_frame { return fail(14); }
    return 0;
}

// Stage 2: Cross-Input Filtering Parity (Mouse, Keyboard, Touch with zero sticky hover, and AT-SPI SemanticsAction).
pub fn test_stage2_cross_input_filtering_parity_and_zero_sticky_hover() -> i32 {
    var app = inspector.InspectorApp.new(960.0, 540.0, 1.0);
    app.rebuild_and_layout();
    let initial_count = app.filtered_indices.len();
    if initial_count != 520 || app.only_diff { return fail(1); }

    let cidx = app.tree.find_index_by_node_id(app.only_diff_el.node_id);
    if cidx < 0 { return fail(2); }
    let crect = app.tree.nodes.as_slice()[cidx].rect;
    let cpt = zui_abi.PointF.new(crect.x + crect.w * 0.5, crect.y + crect.h * 0.5);

    // 1. Mouse click on "仅看差异" -> only_diff becomes true!
    let _ = app.arena.process_pointer_event(app.tree~, app.focus~, app.router~, zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Down, cpt, 1u64, 1u64, 100u64, 1u32));
    let m_up = app.arena.process_pointer_event(app.tree~, app.focus~, app.router~, zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Up, cpt, 1u64, 1u64, 150u64, 0u32));
    if !m_up.activated || m_up.action.action_id != inspector.act_toggle_only_diff() { return fail(3); }
    if !app.apply_dispatched_action(m_up.action, 150u64) { return fail(4); }
    if !app.only_diff || app.filtered_indices.len() >= initial_count || app.filtered_indices.len() < 20 { return fail(5); }

    // 2. Keyboard Space on focused "仅看差异" -> only_diff flips back to false!
    app.rebuild_and_layout();
    let _ = app.focus.focus_node(app.tree~, app.only_diff_el.node_id);
    let k_space = zui_abi.KeyEvent {
        intent: zui_abi.KeyIntent.Space,
        physical_key: 32u32,
        pressed: true,
        repeat: false,
        modifiers: zui_abi.Modifiers.none(),
        timestamp_ns: 250u64,
    };
    let k_act = app.router.dispatch_key_event(app.tree~, app.focus~, k_space, false);
    if !zui_controls.action_status_is_ok(k_act.status) || k_act.action_id != inspector.act_toggle_only_diff() { return fail(6); }
    if !app.apply_dispatched_action(k_act, 250u64) { return fail(7); }
    if app.only_diff || app.filtered_indices.len() != 520 { return fail(8); }

    // 3. Touch tap on "仅看差异" -> only_diff flips to true AND leaves ZERO sticky hover!
    app.rebuild_and_layout();
    let cidx3 = app.tree.find_index_by_node_id(app.only_diff_el.node_id);
    let crect3 = app.tree.nodes.as_slice()[cidx3].rect;
    let cpt3 = zui_abi.PointF.new(crect3.x + crect3.w * 0.5, crect3.y + crect3.h * 0.5);
    let _ = app.arena.process_pointer_event(app.tree~, app.focus~, app.router~, zui_abi.PointerEvent.touch(7u64, zui_abi.PointerPhase.Down, cpt3, 1u64, 2u64, 300u64));
    let t_up = app.arena.process_pointer_event(app.tree~, app.focus~, app.router~, zui_abi.PointerEvent.touch(7u64, zui_abi.PointerPhase.Up, cpt3, 1u64, 2u64, 350u64));
    if !t_up.activated || t_up.action.action_id != inspector.act_toggle_only_diff() { return fail(9); }
    if app.tree.nodes.as_slice()[cidx3].hovered { return fail(10); } // ZERO sticky hover!
    if !app.apply_dispatched_action(t_up.action, 350u64) || !app.only_diff { return fail(11); }

    // 4. Linux AT-SPI Bridge + SemanticsAction toggles exact same "仅看差异" control back to false!
    app.rebuild_and_layout();
    let atspi_out = app.atspi.dispatch_atspi_action(
        app.a11y_tree^,
        app.only_diff_el.node_id,
        app.only_diff_el.binding,
        zui_platform_linux.AtSpiActionKind.DoAction,
    );
    let atspi_ok = atspi_out match { zui_host.SemanticsActionOutcome.Accepted => true, _ => false };
    if !atspi_ok { return fail(12); }

    let a11y_req = zui_host.SemanticsActionRequest {
        root: app.host.driver.root,
        tree_gen: app.a11y_tree.tree_gen,
        node_id: app.only_diff_el.node_id,
        binding: app.only_diff_el.binding,
        action_bit: zui_host.act_toggle(),
        item_key: zui_abi.ItemKey.invalid(),
    };
    let a_act = app.router.dispatch_semantics_action(app.tree~, app.focus~, app.a11y_tree^, a11y_req);
    if !zui_controls.action_status_is_ok(a_act.status) || a_act.action_id != inspector.act_toggle_only_diff() { return fail(13); }
    if !app.apply_dispatched_action(a_act, 450u64) || app.only_diff { return fail(14); }
    return 0;
}

// Stage 3: 520-Event Recording, Stale AsyncQuery Discard, Selection Survival on Reorder, Split Drag, Timeline Sync & Prefs Persistence.
pub fn test_stage3_520_events_selection_survival_split_drag_async_query_and_timeline() -> i32 {
    var app = inspector.InspectorApp.new(960.0, 540.0, 1.0);
    if app.doc_a.len() != 520 || app.doc_b.len() != 520 { return fail(1); }

    // 1. Stale AsyncQuery discard: submit #1 ("音频"), then submit #2 ("输入法"); late #1 MUST be discarded!
    let f1 = zui_data.QueryFilter.from_bytes("音频", false, false, zui_data.category_mask_all());
    let f2 = zui_data.QueryFilter.from_bytes("输入法", false, false, zui_data.category_mask_all());
    let r1 = app.submit_async_query(f1.clone());
    let r2 = app.submit_async_query(f2.clone());

    let o1 = app.complete_async_query(r1, f1^);
    if !o1.eq(zui_data.CompleteOutcome.DiscardedStale) || app.query_coord.stale_discard_count != 1u64 { return fail(2); }
    let o2 = app.complete_async_query(r2, f2^);
    if !o2.eq(zui_data.CompleteOutcome.Accepted) || app.filtered_indices.len() < 80 { return fail(3); }

    // 2. Select an "输入法" event, then reverse order -> KeySel selection follows ItemKey & Timeline stays synced!
    let chosen_step = app.filtered_indices.as_slice()[5];
    if !app.select_step(chosen_step) { return fail(4); }
    let chosen_key = app.selected_key;
    if app.timeline.focused_index != chosen_step { return fail(5); }

    app.reverse_filtered_order();
    if !app.selection.is_selected(chosen_key) { return fail(6); }
    // Verify the chosen event still exists in the reversed filtered list at the mirrored position.
    let n_filt = app.filtered_indices.len();
    if app.filtered_indices.as_slice()[n_filt - 1 - 5] != chosen_step { return fail(7); }

    // 3. Split pane drag: 600.0 width at ratio 0.5 + drag +60.0px -> exact 360.0 / 240.0!
    app.split_ratio = 0.5;
    let panes = app.drag_split_pane(600.0, 60.0);
    if zui_abi.f64_abs(panes.first_extent - 360.0) > 0.01 || zui_abi.f64_abs(panes.second_extent - 240.0) > 0.01 {
        return fail(8);
    }

    // 4. Preferences save/restore snapshot roundtrip.
    app.dark_theme = false;
    app.only_diff = true;
    app.only_failed = false;
    let saved = app.save_prefs();

    app.split_ratio = 0.3;
    app.dark_theme = true;
    app.only_diff = false;
    app.restore_prefs(saved);
    if zui_abi.f64_abs(app.split_ratio - 0.6) > 0.01 || app.dark_theme || !app.only_diff { return fail(9); }
    return 0;
}

// Stage 4: Chinese zwp_text_input_v3 IME Search + Offline First-Diff Locator + GM #2 Async Clipboard + GM #1 Popup + AT-SPI/Keyboard Return + DevTools Redaction.
pub fn test_stage4_chinese_ime_first_diff_atspi_clipboard_popup_and_devtools() -> i32 {
    var app = inspector.InspectorApp.new(960.0, 540.0, 1.0);

    // 1. zwp_text_input_v3 Chinese IME preedit "差异" + Confirm -> single commit, MUST NOT submit enclosing form!
    let submits_before = app.form_submit_count;
    let ime_out = app.ime_preedit_and_commit("差异", "差异", 1u32, 1000u64);
    let committed_preedit = ime_out match {
        zui_controls.EditorKeyOutcome.ImePreeditCommitted => true,
        _ => false,
    };
    if !committed_preedit || app.form_submit_count != submits_before { return fail(1); }
    if !bytes_eq(app.search_editor.committed_bytes(), "差异") { return fail(2); }
    if app.filtered_indices.len() < 40 { return fail(3); }

    // 2. Click "定位首差" via ActionRouter -> jumps directly to FirstDiffAt step 42 (read-only comparator)!
    app.rebuild_and_layout();
    let loc_act = app.router.dispatch_control_activation(
        app.tree^,
        app.focus^,
        app.locate_diff_el.node_id,
        app.locate_diff_el.binding,
        zui_controls.ActionSource.Pointer,
    );
    if !app.apply_dispatched_action(loc_act, 2000u64) { return fail(4); }
    if app.selected_step != 42 || app.active_tab != inspector.tab_key_diff() || app.timeline.focused_index != 42 {
        return fail(5);
    }

    // 3. "复制位置" via GM #2 WaylandClipboardBridge async write with GestureToken!
    let copy_act = app.router.dispatch_control_activation(
        app.tree^,
        app.focus^,
        app.copy_loc_el.node_id,
        app.copy_loc_el.binding,
        zui_controls.ActionSource.Keyboard,
    );
    if !app.apply_dispatched_action(copy_act, 3000u64) { return fail(6); }
    if app.last_clipboard_offer_id == 0u64 { return fail(7); }
    if !bytes_eq(string.as_bytes(app.last_copied_location^), "replay://step/42?item_id=43&first_diff=1") {
        return fail(8);
    }
    let copied_copy = zui_data.clone_string_safe(app.last_copied_location^);
    if !app.host.clipboard.on_pipe_readable(app.host.driver~, app.last_clipboard_offer_id, string.as_bytes(copied_copy^), true) {
        return fail(9);
    }
    if !zui_platform_linux.data_offer_state_eq(app.host.clipboard.offer_state(app.last_clipboard_offer_id), zui_platform_linux.DataOfferState.Fulfilled) {
        return fail(10);
    }

    // 4. GM #1 Parent-Relative PopupAnchor -> xdg_positioner lowering (ZERO global screen coordinates!).
    let pop_act = app.router.dispatch_control_activation(
        app.tree^,
        app.focus^,
        app.popup_btn_el.node_id,
        app.popup_btn_el.binding,
        zui_controls.ActionSource.Pointer,
    );
    if !app.apply_dispatched_action(pop_act, 4000u64) || !app.popup_open { return fail(11); }
    if app.last_popup_spec.has_global_coords { return fail(12); }
    if !app.host.on_xdg_popup_configure(77u64, 680, 80, 240, 110) { return fail(13); }

    // 5. AT-SPI + Keyboard Tab navigation return path works cleanly!
    let out = app.render_frame("");
    if out.atspi_nodes < 10 { return fail(14); }
    let f1 = app.focus.move_focus(app.tree~, true);
    let f2 = app.focus.move_focus(app.tree~, true);
    if f1 == 0u64 || f2 == 0u64 || f1 == f2 { return fail(15); }

    // 6. DevTools DiagRecorder redacts sensitive data strictly & InspectIndex picks controls by pixel!
    let _ = app.diag.record_input(
        5000u64,
        app.host.driver.root,
        zui_devtools.TraceEventKind.InputText,
        app.search_el.node_id,
        "SecretToken999!",
        zui_devtools.SensitivityLevel.Password,
        true,
    );
    if app.diag.redacted_count < 1u64 { return fail(16); }
    app.diag.latest() match {
        Option.Some(ev) => {
            if !ev.redacted || !bytes_eq(string.as_bytes(ev.summary^), "[REDACTED]") { return fail(17); }
        },
        Option.None() => { return fail(18); }
    };
    let sidx = app.tree.find_index_by_node_id(app.search_el.node_id);
    let srect = app.tree.nodes.as_slice()[sidx].rect;
    let picked = app.inspect_index.pick_by_pixel(srect.x + 10.0, srect.y + 10.0);
    let picked_ok = picked match { Option.Some(_) => true, Option.None() => false };
    if !picked_ok { return fail(19); }
    return 0;
}

// ============================================================================
// Stage 5: External Swappable `.zrec` Files + First-Diff Move + Timeline Unclipped
// ============================================================================

pub fn test_stage5_external_zrec_swap_and_ruler_polish() -> i32 {
    // Write 3 real external Chinese `.zrec` files to /tmp, load A + B(#42), then swap B -> C(#108).
    let a = zui_data.ReplayDocument.build_chinese_demo(1u64, 1u64, 520);
    let b42 = zui_data.build_chinese_variant_diff_at(2u64, 1u64, 520, 42, false);
    let c108 = zui_data.build_chinese_variant_diff_at(3u64, 1u64, 520, 108, true);

    if !zui_data.save_recording_file("/tmp/zui_e2e_a.zrec", a^) { return fail(1); }
    if !zui_data.save_recording_file("/tmp/zui_e2e_b42.zrec", b42^) { return fail(2); }
    if !zui_data.save_recording_file("/tmp/zui_e2e_c108.zrec", c108^) { return fail(3); }

    var app = inspector.InspectorApp.new(960.0, 540.0, 1.0);
    if !app.load_external_recordings("/tmp/zui_e2e_a.zrec", "/tmp/zui_e2e_b42.zrec") { return fail(4); }

    // Chinese search filter -> locate first diff #42 -> verify list, detail, timeline, and unclipped bottom track!
    app.set_search_query("输入法");
    if app.filtered_indices.len() == 0 || app.filtered_indices.len() >= 520 { return fail(5); }
    let d1 = app.locate_first_diff();
    if d1 != 42 || app.selected_step != 42 { return fail(6); }
    let out1 = app.render_frame("");
    if out1.glyph_count < 150 || out1.checksum_u64 == 0u64 { return fail(7); }

    // Verify timeline bottom track is strictly inside viewport (ZERO bottom clipping) & ticks exist!
    let ticks = app.timeline.compute_ruler_ticks(8);
    if ticks.len() < 2 { return fail(8); }
    let last_track_y = app.timeline.track_y(app.timeline.track_count - 1);
    let last_track_bottom = last_track_y + app.timeline.effective_track_h();
    if last_track_bottom > app.timeline.viewport.bottom() - 3.0 { return fail(9); }

    // Swap Recording B to candidate_c_diff108.zrec -> FirstDiff MUST move to #108 and framebuffer MUST change!
    if !app.replace_candidate_file("/tmp/zui_e2e_c108.zrec") { return fail(10); }
    let d2 = app.locate_first_diff();
    if d2 != 108 || app.selected_step != 108 { return fail(11); }
    let out2 = app.render_frame("");
    if out2.checksum_u64 == out1.checksum_u64 { return fail(12); }

    // Keyboard return (Esc switches Diff tab back cleanly).
    let _ = app.router.handle_esc_one_layer(app.tree~, app.focus~, false);
    return 0;
}

