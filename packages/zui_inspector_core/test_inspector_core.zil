// Native Unit & Integration Tests for shared `zui_inspector_core` (UI-1, UI-2, UI-3).

import std.fs;
import std.string;
import zui_abi;
import zui_host;
import zui_data;
import zui_controls;
import lib as core_mod;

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

fn make_driver(w: f64, h: f64) -> zui_host.HostDriver {
    return zui_host.HostDriver.new_headless(1u64, w, h, 1.0);
}

// 1. UI-1: Trusted loading (missing A/B, empty V1, V2 incompatible, single-file mode, swap-B preserves previous valid pair).
pub fn test_ui1_trusted_loading_empty_v1_single_file_and_safe_swap_preserve() -> i32 {
    let a = zui_data.ReplayDocument.build_chinese_demo(1u64, 1u64, 520);
    let b42 = zui_data.build_chinese_variant_diff_at(2u64, 1u64, 520, 42, false);
    let c108 = zui_data.build_chinese_variant_diff_at(3u64, 1u64, 520, 108, true);

    if !zui_data.save_recording_file("/tmp/zui_core_a.zrec", a^) { return fail(1); }
    if !zui_data.save_recording_file("/tmp/zui_core_b42.zrec", b42^) { return fail(2); }
    if !zui_data.save_recording_file("/tmp/zui_core_c108.zrec", c108^) { return fail(3); }
    let _ = fs.write_bytes("/tmp/zui_core_empty_v1.zrec", "ZUI_REPLAY_V1\n");
    let _ = fs.write_bytes("/tmp/zui_core_v2.zrec", "ZUI_REPLAY_V2\n");

    var drv = make_driver(960.0, 540.0);
    var app = core_mod.InspectorCore.new(drv~);

    // 1a. Missing A -> ok == false, error_code == 2, has_error == true, render DOES NOT crash!
    let r_miss_a = app.load_external_pair(drv~, "/tmp/zui_core_definitely_missing_a.zrec", "/tmp/zui_core_b42.zrec");
    if r_miss_a.ok || r_miss_a.error_code != 2 || !app.has_error || app.doc_a.len() != 0 { return fail(4); }
    let b_miss_a = app.render_frame_bundle(drv~, "");
    if b_miss_a.metrics.checksum_u64 == 0u64 { return fail(5); }

    // 1b. Header-only empty V1 -> ok == true, doc_a.len() == 0, selected_step == -1, render DOES NOT crash!
    let r_empty = app.load_external_pair(drv~, "/tmp/zui_core_empty_v1.zrec", "/tmp/zui_core_empty_v1.zrec");
    if !r_empty.ok || app.has_error || app.doc_a.len() != 0 || app.selected_step != -1 { return fail(6); }
    let b_empty = app.render_frame_bundle(drv~, "");
    if b_empty.metrics.checksum_u64 == 0u64 { return fail(7); }

    // 1c. B is V2 incompatible -> ok == false, error_code == 3, has_error == true (NEVER reported as NoDiff!).
    let r_v2 = app.load_external_pair(drv~, "/tmp/zui_core_a.zrec", "/tmp/zui_core_v2.zrec");
    if r_v2.ok || r_v2.error_code != 3 || !app.has_error || app.diff_report.is_no_diff() { return fail(8); }

    // 1d. Explicit SingleFile mode (only --a): NEVER falls back to built-in demo diffs!
    let r_single = app.load_single_recording(drv~, "/tmp/zui_core_c108.zrec");
    if !r_single.ok || !app.mode.is_single_file() || app.doc_a.len() != 520 || app.diff_report.total_diff_steps != 0 { return fail(9); }

    // 1e. Load valid A + C -> swap C to B -> swap B to missing (MUST preserve A + B(#42) and show error!).
    let r_ac = app.load_external_pair(drv~, "/tmp/zui_core_a.zrec", "/tmp/zui_core_c108.zrec");
    if !r_ac.ok || app.diff_report.first_diff_step() != 108 || app.diff_report.total_diff_steps != 1 { return fail(10); }

    let r_swap_b = app.swap_recording_b(drv~, "/tmp/zui_core_b42.zrec");
    if !r_swap_b.ok || app.has_error || app.diff_report.first_diff_step() != 42 || app.selected_step != 42 { return fail(11); }

    let r_swap_bad = app.swap_recording_b(drv~, "/tmp/zui_core_nonexistent_b.zrec");
    if r_swap_bad.ok || !r_swap_bad.preserved_previous || !app.has_error { return fail(12); }
    // Previous valid A+B(#42) MUST remain completely intact and usable!
    if app.diff_report.first_diff_step() != 42 || app.selected_step != 42 || app.doc_b.len() != 520 { return fail(13); }
    return 0;
}

// 2. UI-1 + UI-2: Canonical E2E flow via real keyboard typing ("输入法"), real click ("仅看差异"), Esc focus return, and Swap-B!
pub fn test_ui2_canonical_e2e_typing_click_diff_filter_focus_return_and_swap() -> i32 {
    let a = zui_data.ReplayDocument.build_chinese_demo(1u64, 1u64, 520);
    let b42 = zui_data.build_chinese_variant_diff_at(2u64, 1u64, 520, 42, false);
    let c108 = zui_data.build_chinese_variant_diff_at(3u64, 1u64, 520, 108, true);
    let _ = zui_data.save_recording_file("/tmp/zui_core_e2e_a.zrec", a^);
    let _ = zui_data.save_recording_file("/tmp/zui_core_e2e_b42.zrec", b42^);
    let _ = zui_data.save_recording_file("/tmp/zui_core_e2e_c108.zrec", c108^);

    var drv = make_driver(960.0, 540.0);
    var app = core_mod.InspectorCore.new(drv~);
    let _ = app.load_external_pair(drv~, "/tmp/zui_core_e2e_a.zrec", "/tmp/zui_core_e2e_c108.zrec");
    let _ = app.render_frame_bundle(drv~, "");

    // 2a. Ctrl+F focuses search box via unified ActionRouter!
    let ctrl_f = zui_abi.KeyEvent {
        intent: zui_abi.KeyIntent.Find,
        physical_key: 41u32,
        pressed: true,
        repeat: false,
        modifiers: zui_abi.Modifiers.new(false, true, false, false),
        timestamp_ns: 100u64,
    };
    let r_find = app.handle_key_and_text(drv~, ctrl_f, 102u64, "");
    if !r_find.handled || !app.is_search_focused() { return fail(1); }

    // 2b. Type "输入法" character by character through real Key+Text pipeline!
    let plain_key = zui_abi.KeyEvent {
        intent: zui_abi.KeyIntent.None,
        physical_key: 0u32,
        pressed: true,
        repeat: false,
        modifiers: zui_abi.Modifiers.none(),
        timestamp_ns: 200u64,
    };
    let _ = app.handle_key_and_text(drv~, plain_key, 0x01008f93u64, "输");
    let _ = app.handle_key_and_text(drv~, plain_key, 0x01005165u64, "入");
    let _ = app.handle_key_and_text(drv~, plain_key, 0x01006cd5u64, "法");
    if !bytes_eq(app.search_editor.committed_bytes(), "输入法") { return fail(2); }
    if app.filtered_indices.len() != 87 { return fail(3); }

    // 2c. Click "仅看差异" checkbox with real pointer Down/Up sharing exact same seq_gen -> EXACTLY 1 row (#108)!
    let _ = app.render_frame_bundle(drv~, "");
    let cidx = app.tree.find_index_by_node_id(app.only_diff_el.node_id);
    if cidx < 0 { return fail(4); }
    let crect = app.tree.nodes.as_slice()[cidx].rect;
    let cpt = zui_abi.PointF.new(crect.x + crect.w * 0.5, crect.y + crect.h * 0.5);
    let rev1 = drv.env.rev;
    let _ = app.handle_pointer_event(drv~, zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Down, cpt, rev1, 1u64, 300u64, 1u32));
    let up_res = app.handle_pointer_event(drv~, zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Up, cpt, rev1, 1u64, 320u64, 0u32));
    if !up_res.handled || up_res.activated_action_id != core_mod.act_toggle_only_diff() { return fail(5); }
    if !app.only_diff || app.filtered_indices.len() != 1 || app.filtered_indices.as_slice()[0] != 108 { return fail(6); }
    if app.selected_step != 108 || app.timeline.focused_index != 108 { return fail(7); }

    // 2d. Click "定位首差" -> Diff tab active, focus lands on visible row #108; press Esc -> returns to Overview & verified list row focus!
    let lidx = app.tree.find_index_by_node_id(app.locate_diff_el.node_id);
    let lrect = app.tree.nodes.as_slice()[lidx].rect;
    let lpt = zui_abi.PointF.new(lrect.x + lrect.w * 0.5, lrect.y + lrect.h * 0.5);
    let rev2 = drv.env.rev;
    let _ = app.handle_pointer_event(drv~, zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Down, lpt, rev2, 2u64, 400u64, 1u32));
    let loc_up = app.handle_pointer_event(drv~, zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Up, lpt, rev2, 2u64, 420u64, 0u32));
    if !loc_up.handled || app.active_tab != core_mod.tab_key_diff() || app.selected_step != 108 { return fail(8); }

    let esc_key = zui_abi.KeyEvent {
        intent: zui_abi.KeyIntent.Cancel,
        physical_key: 9u32,
        pressed: true,
        repeat: false,
        modifiers: zui_abi.Modifiers.none(),
        timestamp_ns: 500u64,
    };
    let r_esc = app.handle_key_and_text(drv~, esc_key, 65307u64, "");
    if !r_esc.handled || app.active_tab != core_mod.tab_key_overview() { return fail(9); }
    if app.visible_row_els.len() != 1 || app.focused_node_id() != app.visible_row_els.as_slice()[0].node_id { return fail(10); }

    // 2e. Open Swap-B bar via Ctrl+B, type path to B(#42), press Enter -> syncs #42 across list, detail, and timeline!
    let ctrl_b = zui_abi.KeyEvent {
        intent: zui_abi.KeyIntent.None,
        physical_key: 56u32,
        pressed: true,
        repeat: false,
        modifiers: zui_abi.Modifiers.new(false, true, false, false),
        timestamp_ns: 600u64,
    };
    let _ = app.handle_key_and_text(drv~, ctrl_b, 98u64, "");
    if !app.swap_bar_open || !app.is_swap_input_focused() { return fail(11); }
    let _ = app.handle_key_and_text(drv~, plain_key, 0u64, "/tmp/zui_core_e2e_b42.zrec");
    let enter_key = zui_abi.KeyEvent {
        intent: zui_abi.KeyIntent.Confirm,
        physical_key: 36u32,
        pressed: true,
        repeat: false,
        modifiers: zui_abi.Modifiers.none(),
        timestamp_ns: 700u64,
    };
    let _ = app.handle_key_and_text(drv~, enter_key, 65293u64, "");
    if app.swap_bar_open || app.has_error { return fail(12); }
    if app.filtered_indices.len() != 1 || app.filtered_indices.as_slice()[0] != 42 { return fail(13); }
    if app.selected_step != 42 || app.timeline.focused_index != 42 { return fail(14); }
    return 0;
}

// 3. UI-3: Persistent ControlTree (no rebuild on paint/theme/filter), single render path parity, and 640x400 non-overlapping layout!
pub fn test_ui3_persistent_tree_incremental_paint_and_640x400_responsive_layout() -> i32 {
    var drv = make_driver(960.0, 540.0);
    var app = core_mod.InspectorCore.new(drv~);

    let b1 = app.render_frame_bundle(drv~, "");
    let b2 = app.render_frame_bundle(drv~, "/tmp/zui_core_single_path.ppm");
    // Exact same render path -> identical framebuffer checksum between live surface and PPM export!
    if b1.metrics.checksum_u64 == 0u64 || b1.metrics.checksum_u64 != b2.metrics.checksum_u64 { return fail(1); }
    if !b2.metrics.ppm_written || b2.metrics.render_passes < 1 { return fail(2); }

    let rebuilds_after_init = app.tree_rebuilds;
    let layouts_after_init = app.layout_runs;
    if rebuilds_after_init != 1u64 { return fail(3); }

    // Theme toggle MUST NOT rebuild ControlTree OR re-run full LayoutTree!
    let t_act = zui_controls.DispatchedAction {
        status: zui_controls.ActionStatus.Dispatched,
        source: zui_controls.ActionSource.Pointer,
        action_id: core_mod.act_toggle_theme(),
        node_id: app.theme_btn_el.node_id,
        binding: app.theme_btn_el.binding,
        item_key: zui_abi.ItemKey.invalid(),
        seen_bool: false,
        desired_bool: false,
        optimistic_op_seq: 0u64,
        payload_tag: 0u32,
    };
    let _ = app.apply_dispatched_action(drv~, t_act, 100u64);
    let b_light = app.render_frame_bundle(drv~, "");
    if app.tree_rebuilds != rebuilds_after_init { return fail(4); }
    if app.layout_runs != layouts_after_init { return fail(5); }
    if b_light.metrics.checksum_u64 == b1.metrics.checksum_u64 { return fail(6); }

    // Verify 960x540 dynamic visible rows > 8 (no hardcoded 8-row cap!)
    if app.visible_row_els.len() <= 8 { return fail(7); }

    // Resize to 640x400: split pane bottom MUST stay strictly above timeline top (zero overlap!)
    app.on_viewport_resized(drv~, 640.0, 400.0);
    let b_small = app.render_frame_bundle(drv~, "");
    if b_small.metrics.width_px != 640 || b_small.metrics.height_px != 400 { return fail(8); }
    let sidx = app.tree.find_index_by_node_id(app.split_el.node_id);
    if sidx < 0 { return fail(9); }
    let srect = app.tree.nodes.as_slice()[sidx].rect;
    if srect.bottom() > app.timeline.viewport.y + 0.5 { return fail(10); }
    if app.visible_row_els.len() >= 8 || app.visible_row_els.len() < 3 { return fail(11); }
    return 0;
}
