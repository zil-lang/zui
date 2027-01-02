// Native Unit & Integration Tests for shared `zui_inspector_core` (UI-1, UI-2, UI-3).

import std.fs;
import std.string;
import std.task;
import std.time;
import zui_abi;
import zui_2d;
import zui_text;
import zui_host;
import zui_data;
import zui_controls;
import lib as core_mod;

extern "C" fn exit(code: i32);
extern "C" fn openat(dirfd: i32, path: u8^&, flags: i32, mode: u32) -> i32;
extern "C" fn write(fd: i32, buf: u8^&, count: usize) -> i64;
extern "C" fn close(fd: i32) -> i32;
extern "C" fn unlink(path: u8^&) -> i32;
extern "C" fn zil_glibc_errno_exchange(next: i32) -> i32;

fn posix_exclusive_create_file(tmp_path: [u8]^, data: [u8]^) -> i32 {
    if tmp_path.len() == 0 { return 2; }
    var c_path: Vec<u8> = Vec.new();
    var i: i64 = 0;
    while i < tmp_path.len() {
        if tmp_path[i] == 0u8 { return 2; }
        c_path.push(tmp_path[i]);
        i += 1;
    }
    c_path.push(0u8);
    let ps = c_path.as_slice();
    var fd: i32 = -1;
    var err: i32 = 0;
    trust {
        let _ = zil_glibc_errno_exchange(0);
        fd = openat(-100, ps[0].^&, 524481, 384u32);
        if fd < 0 { err = zil_glibc_errno_exchange(0); }
    }
    if fd < 0 {
        if err == 17 { return 1; }
        return 2;
    }
    var off: i64 = 0;
    var ok = true;
    while off < data.len() {
        var chunk: i64 = 0;
        var werr: i32 = 0;
        trust {
            let _ = zil_glibc_errno_exchange(0);
            chunk = write(fd, data[off].^&, usize(data.len() - off));
            if chunk < 0 { werr = zil_glibc_errno_exchange(0); }
        }
        if chunk < 0 {
            if werr == 4 { continue; }
            ok = false;
            break;
        }
        if chunk == 0 { ok = false; break; }
        off += chunk;
    }
    var crc: i32 = 0;
    trust { crc = close(fd); }
    if !ok || crc != 0 {
        trust { let _ = unlink(ps[0].^&); }
        return 2;
    }
    return 0;
}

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
    let b2 = app.render_frame_bundle_with_writer(drv~, "/tmp/zui_core_single_path.ppm", posix_exclusive_create_file);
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
        instance_key: zui_abi.InstanceKey.invalid(),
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

// 4. R4-P0 + P1 Data: Strict MalformedRow rejection, bilateral 1v3 / 3v1 symmetry, and zero-match selection invariant.
pub fn test_r4_p0_malformed_row_and_bilateral_symmetry_and_zero_match() -> i32 {
    let a = zui_data.ReplayDocument.build_chinese_demo(1u64, 1u64, 520);
    let b42 = zui_data.build_chinese_variant_diff_at(2u64, 1u64, 520, 42, false);
    let c108 = zui_data.build_chinese_variant_diff_at(3u64, 1u64, 520, 108, true);
    let _ = zui_data.save_recording_file("/tmp/zui_r4_a.zrec", a^);
    let _ = zui_data.save_recording_file("/tmp/zui_r4_b42.zrec", b42^);
    let _ = zui_data.save_recording_file("/tmp/zui_r4_c108.zrec", c108^);

    // 4a. Append truncated 3-field row `520\t521\t100\n` to copy of A -> MUST fail with MalformedRow!
    var bad_buf = zui_data.encode_recording_v1(a^);
    core_mod.push_bytes(bad_buf~, "520\t521\t100\n");
    let _ = fs.write_bytes("/tmp/zui_r4_a_malformed.zrec", bad_buf.as_slice());

    var drv = make_driver(960.0, 540.0);
    var app = core_mod.InspectorCore.new(drv~);

    let r_bad = app.load_external_pair(drv~, "/tmp/zui_r4_a_malformed.zrec", "/tmp/zui_r4_a.zrec");
    if r_bad.ok || r_bad.error_code != 3 || r_bad.error_line != 523 || r_bad.error_field != 4 {
        return fail(2);
    }
    if !app.has_error || app.diff_report.is_no_diff() { return fail(3); }

    // Valid A+B(#42) -> locate #42 -> swap B to malformed file -> MUST fail and preserve A+B(#42)!
    let r_ok = app.load_external_pair(drv~, "/tmp/zui_r4_a.zrec", "/tmp/zui_r4_b42.zrec");
    if !r_ok.ok || app.diff_report.first_diff_step() != 42 { return fail(4); }
    let _ = app.locate_first_diff(drv~);
    let r_swap_bad = app.swap_recording_b(drv~, "/tmp/zui_r4_a_malformed.zrec");
    if r_swap_bad.ok || !r_swap_bad.preserved_previous || r_swap_bad.error_line != 523 || r_swap_bad.error_field != 4 {
        return fail(5);
    }
    if app.diff_report.first_diff_step() != 42 || app.selected_step != 42 { return fail(6); }

    // 4b. Bilateral 1-event A vs 3-event B AND 3-event A vs 1-event B -> symmetric 2 diffs, 2 visible rows, non-zero keys!
    let d1 = zui_data.ReplayDocument.build_chinese_demo(10u64, 1u64, 1);
    let d3 = zui_data.ReplayDocument.build_chinese_demo(11u64, 1u64, 3);
    let _ = zui_data.save_recording_file("/tmp/zui_r4_1.zrec", d1^);
    let _ = zui_data.save_recording_file("/tmp/zui_r4_3.zrec", d3^);

    let r_1v3 = app.load_external_pair(drv~, "/tmp/zui_r4_1.zrec", "/tmp/zui_r4_3.zrec");
    if !r_1v3.ok || app.diff_report.total_diff_steps != 2 || app.diff_report.first_diff_step() != 1 { return fail(7); }
    app.set_only_diff(true);
    app.run_filter_sync(drv~);
    if app.filtered_indices.len() != 2 || app.filtered_indices.as_slice()[0] != 1 || app.filtered_indices.as_slice()[1] != 2 {
        return fail(8);
    }
    if app.selected_step != 1 || !app.present_key_for_step(1).is_valid() || !app.present_key_for_step(2).is_valid() {
        return fail(9);
    }

    let r_3v1 = app.load_external_pair(drv~, "/tmp/zui_r4_3.zrec", "/tmp/zui_r4_1.zrec");
    if !r_3v1.ok || app.diff_report.total_diff_steps != 2 || app.diff_report.first_diff_step() != 1 { return fail(10); }
    if app.filtered_indices.len() != 2 || app.filtered_indices.as_slice()[0] != 1 || app.filtered_indices.as_slice()[1] != 2 {
        return fail(11);
    }
    if app.selected_step != 1 || !app.present_key_for_step(1).is_valid() || !app.present_key_for_step(2).is_valid() {
        return fail(12);
    }

    // 4c. Zero-match query + locate_first_diff -> selected_step MUST remain -1 (never leak #108 into empty filtered list)!
    app.set_only_diff(false);
    let _ = app.load_external_pair(drv~, "/tmp/zui_r4_a.zrec", "/tmp/zui_r4_c108.zrec");
    app.set_search_query(drv~, "不存在的事件");
    let _ = app.locate_first_diff(drv~);
    if app.filtered_indices.len() != 0 || app.selected_step != -1 { return fail(13); }
    if app.diff_report.first_diff_step() != 108 { return fail(14); }
    return 0;
}

// 5. R4-P0 Focus & Virtual List: Click step 3 -> scroll down 2 rows -> Space activates step 3 (NOT 4!); locate #519 visible!
pub fn test_r4_p0_scroll_preserves_focus_and_last_row_519_visible() -> i32 {
    let a = zui_data.ReplayDocument.build_chinese_demo(1u64, 1u64, 520);
    let b519 = zui_data.build_chinese_variant_diff_at(2u64, 1u64, 520, 519, true);
    let _ = zui_data.save_recording_file("/tmp/zui_r4_focus_a.zrec", a^);
    let _ = zui_data.save_recording_file("/tmp/zui_r4_focus_b519.zrec", b519^);

    var drv = make_driver(960.0, 540.0);
    var app = core_mod.InspectorCore.new(drv~);
    let _ = app.load_external_pair(drv~, "/tmp/zui_r4_focus_a.zrec", "/tmp/zui_r4_focus_b519.zrec");
    let _ = app.render_frame_bundle(drv~, "");

    // 5a. Click row step 3 via real pointer Down/Up
    if app.visible_row_els.len() < 6 || app.visible_row_steps.as_slice()[3] != 3 { return fail(1); }
    let row3_el = app.visible_row_els.as_slice()[3];
    let step3_key = app.present_key_for_step(3);
    let r3_idx = app.tree.find_index_by_node_id(row3_el.node_id);
    if r3_idx < 0 { return fail(2); }
    let r3_rect = app.tree.nodes.as_slice()[r3_idx].rect;
    let r3_pt = zui_abi.PointF.new(r3_rect.x + 40.0, r3_rect.y + r3_rect.h * 0.5);
    let rev1 = drv.env.rev;
    let _ = app.handle_pointer_event(drv~, zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Down, r3_pt, rev1, 10u64, 100u64, 1u32));
    let up3 = app.handle_pointer_event(drv~, zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Up, r3_pt, rev1, 10u64, 120u64, 0u32));
    if !up3.handled || app.selected_step != 3 { return fail(3); }
    if !app.focused_item_key().eq(step3_key) { return fail(4); }

    // 5b. Scroll down 2 rows (56 px): step 3 stays visible & MUST retain focus (same node_id & item_key)!
    let _ = app.scroll_list_by(drv~, 56.0);
    let _ = app.render_frame_bundle(drv~, "");
    if !app.focused_item_key().eq(step3_key) { return fail(5); }
    if app.focused_node_id() != row3_el.node_id { return fail(6); }

    // 5c. Press Space -> MUST activate step 3 (NOT step 4!)
    let space_key = zui_abi.KeyEvent {
        intent: zui_abi.KeyIntent.Space,
        physical_key: 65u32,
        pressed: true,
        repeat: false,
        modifiers: zui_abi.Modifiers.none(),
        timestamp_ns: 200u64,
    };
    let r_sp = app.handle_key_and_text(drv~, space_key, 32u64, " ");
    if !r_sp.handled || app.selected_step != 3 || !app.focused_item_key().eq(step3_key) { return fail(7); }

    // 5d. Locate first diff at last row #519 -> #519 MUST be mounted in visible on-screen rows!
    let _ = app.locate_first_diff(drv~);
    let _ = app.render_frame_bundle(drv~, "");
    if app.selected_step != 519 { return fail(8); }
    var found_519 = false;
    var k: i64 = 0;
    while k < app.visible_row_steps.len() {
        if app.visible_row_steps.as_slice()[k] == 519 {
            found_519 = true;
        }
        k += 1;
    }
    if !found_519 { return fail(9); }
    return 0;
}

// 6. R4-P1 Partial text/semantics update, real ReactiveGraph Calc consumption, and real env_rev propagation.
pub fn test_r4_p1_partial_theme_text_semantics_and_env_rev() -> i32 {
    var drv = make_driver(960.0, 540.0);
    var app = core_mod.InspectorCore.new(drv~);
    let b0 = app.render_frame_bundle(drv~, "");
    if b0.prepared.passes.env_rev != drv.env.rev { return fail(1); }

    let layouts_before = app.layout_runs;
    let rebuilds_before = app.tree_rebuilds;
    let partial_before = app.partial_text_updates;
    let sem_before = app.semantics_updates;

    // 6a. Toggle theme via real pointer click on "切换浅色" -> button text & cached paragraph MUST become "切换深色"
    // with ZERO full layout_runs or tree_rebuilds, and Calc `calc_theme_id` MUST update from 1 -> 2!
    let tidx = app.tree.find_index_by_node_id(app.theme_btn_el.node_id);
    if tidx < 0 { return fail(2); }
    let trect = app.tree.nodes.as_slice()[tidx].rect;
    let tpt = zui_abi.PointF.new(trect.x + trect.w * 0.5, trect.y + trect.h * 0.5);
    let rev1 = drv.env.rev;
    let _ = app.handle_pointer_event(drv~, zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Down, tpt, rev1, 20u64, 100u64, 1u32));
    let _ = app.handle_pointer_event(drv~, zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Up, tpt, rev1, 20u64, 120u64, 0u32));
    let _ = app.render_frame_bundle(drv~, "");

    if app.tree_rebuilds != rebuilds_before || app.layout_runs != layouts_before { return fail(3); }
    if app.partial_text_updates <= partial_before { return fail(4); }
    if app.semantics_updates <= sem_before { return fail(5); }
    let tidx2 = app.tree.find_index_by_node_id(app.theme_btn_el.node_id);
    if !bytes_eq(app.tree.nodes.as_slice()[tidx2].text.as_slice(), "切换深色") { return fail(6); }

    // 6b. Ctrl+F focus shift MUST update semantics independently with ZERO full layout run!
    let layouts_before_find = app.layout_runs;
    let sem_before_find = app.semantics_updates;
    let ctrl_f = zui_abi.KeyEvent {
        intent: zui_abi.KeyIntent.Find,
        physical_key: 41u32,
        pressed: true,
        repeat: false,
        modifiers: zui_abi.Modifiers.new(false, true, false, false),
        timestamp_ns: 300u64,
    };
    let _ = app.handle_key_and_text(drv~, ctrl_f, 102u64, "");
    let _ = app.render_frame_bundle(drv~, "");
    if app.layout_runs != layouts_before_find { return fail(7); }
    if app.semantics_updates <= sem_before_find { return fail(8); }
    if app.a11y_tree.focused_node_id != app.search_el.node_id { return fail(9); }

    // 6c. Viewport resize increments drv.env.rev and propagates into RenderPlan.env_rev!
    app.on_viewport_resized(drv~, 800.0, 500.0);
    let b_res = app.render_frame_bundle(drv~, "");
    if b_res.prepared.passes.env_rev != drv.env.rev || drv.env.rev <= 1u64 { return fail(10); }
    return 0;
}

// 7. R5-P0 Data: Unknown category_id=99 (line 3 field 4) and severity_id=99 (line 3 field 5)
//    MUST fail strictly with MalformedRow (NEVER silently fallback to Input/Info -> NoDiff!).
pub fn test_r5_p0_unknown_category_and_severity_rejected() -> i32 {
    let valid_txt = "ZUI_REPLAY_V1\n# name=baseline\n0\t1\t1000\t0\t0\t12345\t0\t步骤0\t详情0\tbtn_0\n1\t2\t2000\t1\t0\t23456\t0\t步骤1\t详情1\tbtn_1\n";
    let bad_cat = "ZUI_REPLAY_V1\n# name=baseline\n0\t1\t1000\t99\t0\t12345\t0\t步骤0\t详情0\tbtn_0\n1\t2\t2000\t1\t0\t23456\t0\t步骤1\t详情1\tbtn_1\n";
    let bad_sev = "ZUI_REPLAY_V1\n# name=baseline\n0\t1\t1000\t0\t99\t12345\t0\t步骤0\t详情0\tbtn_0\n1\t2\t2000\t1\t0\t23456\t0\t步骤1\t详情1\tbtn_1\n";
    let _ = fs.write_bytes("/tmp/zui_r5_valid.zrec", valid_txt);
    let _ = fs.write_bytes("/tmp/zui_r5_bad_cat.zrec", bad_cat);
    let _ = fs.write_bytes("/tmp/zui_r5_bad_sev.zrec", bad_sev);

    var drv = make_driver(960.0, 540.0);
    var app = core_mod.InspectorCore.new(drv~);

    let r_cat = app.load_external_pair(drv~, "/tmp/zui_r5_bad_cat.zrec", "/tmp/zui_r5_valid.zrec");
    if r_cat.ok || r_cat.error_code != 3 || r_cat.error_line != 3 || r_cat.error_field != 4 {
        return fail(1);
    }
    if !app.has_error || app.diff_report.is_no_diff() { return fail(2); }

    let r_sev = app.load_external_pair(drv~, "/tmp/zui_r5_bad_sev.zrec", "/tmp/zui_r5_valid.zrec");
    if r_sev.ok || r_sev.error_code != 3 || r_sev.error_line != 3 || r_sev.error_field != 5 {
        return fail(3);
    }
    if !app.has_error || app.diff_report.is_no_diff() { return fail(4); }
    return 0;
}

// 8. R5-P0 Duplicate Business Key: Steps #0 and #1 share item_id=1. Clicking row #1 MUST focus,
//    highlight ONLY row #1 (row #0 NOT selected!), set selected_step=1, and show #1 detail!
pub fn test_r5_p0_duplicate_item_key_click_selects_second_instance() -> i32 {
    let dup_txt = "ZUI_REPLAY_V1\n# name=dup_test\n0\t1\t1000\t0\t0\t11111\t0\t首次事件\t首次详情\tbtn_0\n1\t1\t2000\t1\t0\t22222\t0\t二次同名键事件\t二次详情\tbtn_1\n2\t3\t3000\t2\t0\t33333\t0\t三次事件\t三次详情\tbtn_2\n";
    let _ = fs.write_bytes("/tmp/zui_r5_dup.zrec", dup_txt);

    var drv = make_driver(960.0, 540.0);
    var app = core_mod.InspectorCore.new(drv~);
    let r = app.load_single_recording(drv~, "/tmp/zui_r5_dup.zrec");
    if !r.ok || app.doc_a.len() != 3 { return fail(1); }
    let _ = app.render_frame_bundle(drv~, "");
    if app.visible_row_els.len() != 3 || app.visible_row_steps.as_slice()[1] != 1 { return fail(2); }

    let row0_el = app.visible_row_els.as_slice()[0];
    let row1_el = app.visible_row_els.as_slice()[1];
    let inst0 = app.visible_row_instances.as_slice()[0];
    let inst1 = app.visible_row_instances.as_slice()[1];
    if inst0.occurrence != 0u32 || inst1.occurrence != 1u32 { return fail(3); }
    if inst0.eq(inst1) { return fail(4); }

    // Click row 1 (#1) via real pointer Down/Up!
    let r1_idx = app.tree.find_index_by_node_id(row1_el.node_id);
    if r1_idx < 0 { return fail(5); }
    let r1_rect = app.tree.nodes.as_slice()[r1_idx].rect;
    let r1_pt = zui_abi.PointF.new(r1_rect.x + 40.0, r1_rect.y + r1_rect.h * 0.5);
    let rev = drv.env.rev;
    let _ = app.handle_pointer_event(drv~, zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Down, r1_pt, rev, 1u64, 100u64, 1u32));
    let up = app.handle_pointer_event(drv~, zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Up, r1_pt, rev, 1u64, 120u64, 0u32));
    if !up.handled || app.selected_step != 1 { return fail(6); }
    if !app.selected_instance_key.eq(inst1) || !app.focused_instance_key().eq(inst1) { return fail(7); }

    let _ = app.render_frame_bundle(drv~, "");
    let r0_idx2 = app.tree.find_index_by_node_id(row0_el.node_id);
    let r1_idx2 = app.tree.find_index_by_node_id(row1_el.node_id);
    if r0_idx2 < 0 || r1_idx2 < 0 { return fail(8); }
    if app.tree.nodes.as_slice()[r0_idx2].selected { return fail(9); }
    if !app.tree.nodes.as_slice()[r1_idx2].selected { return fail(10); }
    // Verify detail overview line reflects step #1 (not #0!)
    let dsum_idx = app.tree.find_index_by_node_id(app.ov_t1_el.node_id);
    if dsum_idx < 0 { return fail(11); }
    if !zui_data.utf8_contains_fold(app.tree.nodes.as_slice()[dsum_idx].text.as_slice(), "二次同名键事件") {
        return fail(12);
    }
    return 0;
}

// 9. R5-P0 Filter Evicts Focused Row: Click #3 -> Ctrl+F -> type "1" (#3 disappears, #1 selected)
//    -> Esc -> Space MUST focus & activate #1 (NEVER #11 via stale node_id reuse!).
pub fn test_r5_p0_filter_evicts_focused_row_never_rebinds_old_slot_node_id() -> i32 {
    let a = zui_data.ReplayDocument.build_chinese_demo(1u64, 1u64, 520);
    let c108 = zui_data.build_chinese_variant_diff_at(3u64, 1u64, 520, 108, true);
    let _ = zui_data.save_recording_file("/tmp/zui_r5_evict_a.zrec", a^);
    let _ = zui_data.save_recording_file("/tmp/zui_r5_evict_c.zrec", c108^);

    var drv = make_driver(960.0, 540.0);
    var app = core_mod.InspectorCore.new(drv~);
    let _ = app.load_external_pair(drv~, "/tmp/zui_r5_evict_a.zrec", "/tmp/zui_r5_evict_c.zrec");
    let _ = app.render_frame_bundle(drv~, "");

    // Click row #3 via real pointer Down/Up.
    let row3_el = app.visible_row_els.as_slice()[3];
    let r3_idx = app.tree.find_index_by_node_id(row3_el.node_id);
    let r3_rect = app.tree.nodes.as_slice()[r3_idx].rect;
    let r3_pt = zui_abi.PointF.new(r3_rect.x + 40.0, r3_rect.y + r3_rect.h * 0.5);
    let rev1 = drv.env.rev;
    let _ = app.handle_pointer_event(drv~, zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Down, r3_pt, rev1, 1u64, 100u64, 1u32));
    let _ = app.handle_pointer_event(drv~, zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Up, r3_pt, rev1, 1u64, 120u64, 0u32));
    if app.selected_step != 3 || app.focused_node_id() != row3_el.node_id { return fail(1); }

    // Ctrl+F -> type "1" -> #3 is evicted, #1 becomes selected!
    let ctrl_f = zui_abi.KeyEvent {
        intent: zui_abi.KeyIntent.Find,
        physical_key: 41u32,
        pressed: true,
        repeat: false,
        modifiers: zui_abi.Modifiers.new(false, true, false, false),
        timestamp_ns: 200u64,
    };
    let _ = app.handle_key_and_text(drv~, ctrl_f, 102u64, "");
    let plain_key = zui_abi.KeyEvent {
        intent: zui_abi.KeyIntent.None,
        physical_key: 0u32,
        pressed: true,
        repeat: false,
        modifiers: zui_abi.Modifiers.none(),
        timestamp_ns: 300u64,
    };
    let _ = app.handle_key_and_text(drv~, plain_key, 49u64, "1");
    let _ = app.render_frame_bundle(drv~, "");
    if app.selected_step != 1 { return fail(2); }

    // Esc -> restore focus (MUST fall back to selected #1, NEVER stale slot node_id rebound to #11!)
    let esc_key = zui_abi.KeyEvent {
        intent: zui_abi.KeyIntent.Cancel,
        physical_key: 9u32,
        pressed: true,
        repeat: false,
        modifiers: zui_abi.Modifiers.none(),
        timestamp_ns: 400u64,
    };
    let _ = app.handle_key_and_text(drv~, esc_key, 65307u64, "");
    let _ = app.render_frame_bundle(drv~, "");
    let inst1 = app.present_instance_key_for_step(1);
    if !app.focused_instance_key().eq(inst1) { return fail(3); }

    // Space -> MUST activate #1 (NOT #11!)
    let space_key = zui_abi.KeyEvent {
        intent: zui_abi.KeyIntent.Space,
        physical_key: 65u32,
        pressed: true,
        repeat: false,
        modifiers: zui_abi.Modifiers.none(),
        timestamp_ns: 500u64,
    };
    let _ = app.handle_key_and_text(drv~, space_key, 32u64, " ");
    if app.selected_step != 1 || !app.focused_instance_key().eq(inst1) { return fail(4); }
    return 0;
}

// 10. R5-P1 Shrink-Window Active Row Preservation + Respect Off-Screen Scroll + Adaptive Timeline Labels!
pub fn test_r5_p1_shrink_window_preserves_visible_row_respects_scroll_and_thins_labels() -> i32 {
    var drv = make_driver(960.0, 540.0);
    var app = core_mod.InspectorCore.new(drv~);
    let _ = app.locate_first_diff(drv~);
    let _ = app.render_frame_bundle(drv~, "");
    if app.selected_step != 42 { return fail(1); }
    let rebuilds_before = app.tree_rebuilds;

    // 10a. #42 is currently visible at 960x540 -> shrink to 640x400 MUST keep #42 visible,
    //      MUST NOT rebuild ControlTree, and MUST adaptively thin overlapping timeline labels!
    app.on_viewport_resized(drv~, 640.0, 400.0);
    let b_small = app.render_frame_bundle(drv~, "");
    if app.tree_rebuilds != rebuilds_before { return fail(2); }
    var has_42 = false;
    var i: i64 = 0;
    while i < app.visible_row_steps.len() {
        if app.visible_row_steps.as_slice()[i] == 42 {
            has_42 = true;
        }
        i += 1;
    }
    if !has_42 { return fail(3); }
    if b_small.metrics.timeline_labels_drawn >= 6 || b_small.metrics.timeline_labels_drawn < 1 {
        return fail(4);
    }
    let copy_nid = app.copy_loc_el.node_id;
    let copy_b = app.copy_loc_el.binding;
    let copy_idx = app.tree.find_index_by_node_id(copy_nid);
    let diff_chk_idx = app.tree.find_index_by_node_id(app.only_diff_el.node_id);
    if copy_idx < 0 || diff_chk_idx < 0 { return fail(7); }
    if !app.tree.nodes.as_slice()[copy_idx].binding.eq(copy_b) { return fail(8); }
    if !bytes_eq(app.tree.nodes.as_slice()[copy_idx].text.as_slice(), "复制") { return fail(9); }
    if !bytes_eq(app.tree.nodes.as_slice()[diff_chk_idx].text.as_slice(), "仅差异") { return fail(10); }

    // 10b. Restore to 960x540 -> regular labels restore in-place; then scroll far away so #42 is OFF-screen,
    //      then shrink to 640x400 -> MUST respect user scroll (MUST NOT yank back to #42!).
    app.on_viewport_resized(drv~, 960.0, 540.0);
    let _ = app.render_frame_bundle(drv~, "");
    let copy_idx_reg = app.tree.find_index_by_node_id(copy_nid);
    if copy_idx_reg < 0 || !bytes_eq(app.tree.nodes.as_slice()[copy_idx_reg].text.as_slice(), "复制位置") {
        return fail(11);
    }
    let _ = app.scroll_list_by(drv~, -5000.0);
    let _ = app.render_frame_bundle(drv~, "");
    if app.list_scroll_y > 1.0 { return fail(5); }

    app.on_viewport_resized(drv~, 640.0, 400.0);
    let _ = app.render_frame_bundle(drv~, "");
    if app.list_scroll_y > 1.0 { return fail(6); }
    return 0;
}

// 11. R5-P1 Real Detail Calc Gating: scrolling without changing selected step/tab/source/width
//     MUST skip `sync_detail_texts`, while swapping B on the SAME step #42 bumps `sig_source_rev`
//     and updates detail text!
pub fn test_r5_p1_detail_calc_gating_and_same_step_source_swap_invalidation() -> i32 {
    let a = zui_data.ReplayDocument.build_chinese_demo(1u64, 1u64, 520);
    let b42_v1 = zui_data.build_chinese_variant_diff_at(2u64, 1u64, 520, 42, false);
    let b42_v2 = zui_data.build_chinese_variant_diff_at(3u64, 1u64, 520, 42, true);
    let _ = zui_data.save_recording_file("/tmp/zui_r5_calc_a.zrec", a^);
    let _ = zui_data.save_recording_file("/tmp/zui_r5_calc_b1.zrec", b42_v1^);
    let _ = zui_data.save_recording_file("/tmp/zui_r5_calc_b2.zrec", b42_v2^);

    var drv = make_driver(960.0, 540.0);
    var app = core_mod.InspectorCore.new(drv~);
    let _ = app.load_external_pair(drv~, "/tmp/zui_r5_calc_a.zrec", "/tmp/zui_r5_calc_b1.zrec");
    let _ = app.locate_first_diff(drv~);
    let _ = app.render_frame_bundle(drv~, "");
    if app.selected_step != 42 { return fail(1); }

    let upd_before = app.detail_text_updates;
    let skip_before = app.detail_text_skips;

    // Scroll list twice (runs layout/sync_nodes_in_place without changing detail inputs!)
    let _ = app.scroll_list_by(drv~, -60.0);
    let _ = app.render_frame_bundle(drv~, "");
    let _ = app.scroll_list_by(drv~, -60.0);
    let _ = app.render_frame_bundle(drv~, "");
    if app.detail_text_updates != upd_before { return fail(2); }
    if app.detail_text_skips <= skip_before { return fail(3); }

    // Swap B to another recording that ALSO has first diff at step #42 -> sig_source_rev changes,
    // so calc_detail_key MUST invalidate and run `sync_detail_texts`!
    let r_swap = app.swap_recording_b(drv~, "/tmp/zui_r5_calc_b2.zrec");
    if !r_swap.ok || app.selected_step != 42 { return fail(4); }
    let _ = app.render_frame_bundle(drv~, "");
    if app.detail_text_updates <= upd_before { return fail(5); }
    return 0;
}

// 12. R6-P0-1: Swap-B on Overview after clicking #3 -> swapping B to baseline_a (NoDiff) MUST keep
//     selection, list highlight, detail, timeline, focus, and Space activation ALL unified on #3!
//     Also verifies off-screen scroll preservation on ordinary swap-B.
pub fn test_r6_p0_1_swap_b_unifies_selection_highlight_detail_timeline_focus_and_space() -> i32 {
    let a = zui_data.ReplayDocument.build_chinese_demo(1u64, 1u64, 520);
    let b42 = zui_data.build_chinese_variant_diff_at(2u64, 1u64, 520, 42, false);
    let _ = zui_data.save_recording_file("/tmp/zui_r6_p01_a.zrec", a^);
    let _ = zui_data.save_recording_file("/tmp/zui_r6_p01_b42.zrec", b42^);

    var drv = make_driver(960.0, 540.0);
    var app = core_mod.InspectorCore.new(drv~);
    let r0 = app.load_external_pair(drv~, "/tmp/zui_r6_p01_a.zrec", "/tmp/zui_r6_p01_b42.zrec");
    if !r0.ok || app.active_tab != core_mod.tab_key_overview() { return fail(1); }
    let _ = app.render_frame_bundle(drv~, "");

    // Click row #3 via real pointer Down/Up!
    let row3_el = app.visible_row_els.as_slice()[3];
    let r3_idx = app.tree.find_index_by_node_id(row3_el.node_id);
    if r3_idx < 0 { return fail(2); }
    let r3_rect = app.tree.nodes.as_slice()[r3_idx].rect;
    let r3_pt = zui_abi.PointF.new(r3_rect.x + 40.0, r3_rect.y + r3_rect.h * 0.5);
    let rev1 = drv.env.rev;
    let _ = app.handle_pointer_event(drv~, zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Down, r3_pt, rev1, 1u64, 100u64, 1u32));
    let _ = app.handle_pointer_event(drv~, zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Up, r3_pt, rev1, 1u64, 120u64, 0u32));
    let _ = app.render_frame_bundle(drv~, "");
    if app.selected_step != 3 || app.timeline.focused_index != 3 { return fail(3); }
    let old_proj = app.selected_instance_key.projection_id;

    // Ctrl+B -> type baseline_a path -> Enter (A == B, zero diffs!)
    let ctrl_b = zui_abi.KeyEvent {
        intent: zui_abi.KeyIntent.None,
        physical_key: 56u32,
        pressed: true,
        repeat: false,
        modifiers: zui_abi.Modifiers.new(false, true, false, false),
        timestamp_ns: 200u64,
    };
    let _ = app.handle_key_and_text(drv~, ctrl_b, 98u64, "");
    let plain_key = zui_abi.KeyEvent {
        intent: zui_abi.KeyIntent.None,
        physical_key: 0u32,
        pressed: true,
        repeat: false,
        modifiers: zui_abi.Modifiers.none(),
        timestamp_ns: 300u64,
    };
    let _ = app.handle_key_and_text(drv~, plain_key, 0u64, "/tmp/zui_r6_p01_a.zrec");
    let enter_key = zui_abi.KeyEvent {
        intent: zui_abi.KeyIntent.Confirm,
        physical_key: 36u32,
        pressed: true,
        repeat: false,
        modifiers: zui_abi.Modifiers.none(),
        timestamp_ns: 400u64,
    };
    let _ = app.handle_key_and_text(drv~, enter_key, 65293u64, "");
    let _ = app.render_frame_bundle(drv~, "");

    // Verify ALL 6 views agree on #3 with the NEW projection_id!
    if app.selected_step != 3 { return fail(4); }
    if app.selected_instance_key.projection_id == old_proj { return fail(5); }
    if app.timeline.focused_index != 3 || app.timeline.selected_index != 3 { return fail(6); }
    if !app.focused_instance_key().eq(app.selected_instance_key) { return fail(7); }

    // Verify list row #3 is highlighted and row #0 is NOT highlighted!
    let r0_nid = app.visible_row_els.as_slice()[0].node_id;
    let r3_nid = app.visible_row_els.as_slice()[3].node_id;
    let i0 = app.tree.find_index_by_node_id(r0_nid);
    let i3 = app.tree.find_index_by_node_id(r3_nid);
    if i0 < 0 || i3 < 0 { return fail(8); }
    if app.tree.nodes.as_slice()[i0].selected || !app.tree.nodes.as_slice()[i3].selected { return fail(9); }

    // Verify detail overview line shows #3!
    let ov_idx = app.tree.find_index_by_node_id(app.ov_t1_el.node_id);
    if ov_idx < 0 || !zui_data.utf8_contains_fold(app.tree.nodes.as_slice()[ov_idx].text.as_slice(), "#3") {
        return fail(10);
    }

    // Press Space -> MUST keep #3 (NEVER jump to #0!)
    let space_key = zui_abi.KeyEvent {
        intent: zui_abi.KeyIntent.Space,
        physical_key: 65u32,
        pressed: true,
        repeat: false,
        modifiers: zui_abi.Modifiers.none(),
        timestamp_ns: 500u64,
    };
    let _ = app.handle_key_and_text(drv~, space_key, 32u64, " ");
    if app.selected_step != 3 || app.timeline.focused_index != 3 { return fail(11); }

    // Off-screen scroll preservation: scroll far down so #3 is off-screen, then swap B to A again ->
    // selection stays #3 AND list_scroll_y is NOT yanked back to 0!
    let _ = app.scroll_list_by(drv~, 600.0);
    let _ = app.render_frame_bundle(drv~, "");
    let scrolled_y = app.list_scroll_y;
    if scrolled_y < 500.0 { return fail(12); }
    let r_again = app.swap_recording_b(drv~, "/tmp/zui_r6_p01_a.zrec");
    if !r_again.ok || app.selected_step != 3 || app.list_scroll_y < 500.0 { return fail(13); }
    return 0;
}

// 13. R6-P0-2: Zero-collision DetailContentIdentity on exact (delta_src=+1, delta_step=-131072) pair,
//     screen detail text verification on swap-B, and ZUI_PREFS_V1 cross-launch persistence roundtrip!
pub fn test_r6_p0_2_collision_free_detail_identity_and_prefs_persistence() -> i32 {
    // Exact mathematical collision pair from GPT-6 Round-5:
    // Old formula: 1*1048576 + (131072+2)*8 + 2 == 2*1048576 + (0+2)*8 + 2 == 2097170!
    // Exact DetailContentIdentity MUST treat them as strictly distinct!
    let id_before = core_mod.DetailContentIdentity {
        valid: true,
        source_a_gen: 1u64,
        source_b_gen: 2u64,
        source_rev: 1,
        selected_step: 131072,
        selected_instance: zui_abi.InstanceKey.new(1u32, 10u64, zui_abi.ItemKey.new(1u64, 1u64, 131073u64, 1u64), 0u32),
        active_tab: core_mod.tab_key_diff(),
        mode_tag: 2u8,
        total_diff_steps: 1,
        first_diff_step: 131072,
        has_error: false,
    };
    let id_after = core_mod.DetailContentIdentity {
        valid: true,
        source_a_gen: 1u64,
        source_b_gen: 3u64,
        source_rev: 2,
        selected_step: 0,
        selected_instance: zui_abi.InstanceKey.new(1u32, 11u64, zui_abi.ItemKey.new(1u64, 1u64, 1u64, 1u64), 0u32),
        active_tab: core_mod.tab_key_diff(),
        mode_tag: 2u8,
        total_diff_steps: 1,
        first_diff_step: 0,
        has_error: false,
    };
    if id_before.eq(id_after) { return fail(1); }
    if !id_before.eq(id_before) { return fail(2); }

    // Even if we force source_rev +1 and step -131072 on a live InspectorCore with same tab & width,
    // detail panel MUST refresh and display the new first diff step & item_id!
    let a = zui_data.ReplayDocument.build_chinese_demo(1u64, 1u64, 10);
    let b9 = zui_data.build_chinese_variant_diff_at(2u64, 1u64, 10, 9, false);
    let c0 = zui_data.build_chinese_variant_diff_at(3u64, 1u64, 10, 0, false);
    let _ = zui_data.save_recording_file("/tmp/zui_r6_det_a.zrec", a^);
    let _ = zui_data.save_recording_file("/tmp/zui_r6_det_b9.zrec", b9^);
    let _ = zui_data.save_recording_file("/tmp/zui_r6_det_c0.zrec", c0^);

    var drv = make_driver(960.0, 540.0);
    var app = core_mod.InspectorCore.new(drv~);
    let _ = app.load_external_pair(drv~, "/tmp/zui_r6_det_a.zrec", "/tmp/zui_r6_det_b9.zrec");
    app.set_only_diff(true);
    app.run_filter_sync(drv~);
    let _ = app.locate_first_diff(drv~);
    let _ = app.render_frame_bundle(drv~, "");
    // Simulate the exact previously-applied identity at step 131072 with same width & diff tab!
    app.applied_detail_identity.selected_step = 131072;
    app.applied_detail_identity.first_diff_step = 131072;

    let r_sw = app.swap_recording_b(drv~, "/tmp/zui_r6_det_c0.zrec");
    if !r_sw.ok || app.selected_step != 0 { return fail(3); }
    let _ = app.render_frame_bundle(drv~, "");
    let df1_idx = app.tree.find_index_by_node_id(app.df_t1_el.node_id);
    if df1_idx < 0 { return fail(4); }
    let df1_txt = app.tree.nodes.as_slice()[df1_idx].text.as_slice();
    if !zui_data.utf8_contains_fold(df1_txt, "#0") || !zui_data.utf8_contains_fold(df1_txt, "item_id=1") {
        return fail(5);
    }

    // Cross-launch ZUI_PREFS_V1 save/load file roundtrip + invalid file rejection!
    var prefs = core_mod.InspectorPrefs.defaults();
    prefs.split_ratio = 0.62;
    prefs.dark_theme = false;
    prefs.only_diff = true;
    prefs.filter_panel_open = false;
    prefs.active_tab = core_mod.tab_key_diff();
    if !core_mod.save_prefs_file_checked_with("/tmp/zui_r6_prefs.ini", prefs, posix_exclusive_create_file).is_ok() { return fail(6); }
    let loaded = core_mod.load_prefs_file("/tmp/zui_r6_prefs.ini") match {
        Option.Some(p) => p,
        Option.None() => { return fail(7); },
    };
    if zui_abi.f64_abs(loaded.split_ratio - 0.62) > 0.002 || loaded.dark_theme || !loaded.only_diff {
        return fail(8);
    }
    if loaded.filter_panel_open || loaded.active_tab != core_mod.tab_key_diff() { return fail(9); }
    let _ = fs.write_bytes("/tmp/zui_r6_prefs_bad.ini", "NOT_PREFS\n");
    let bad_ok = core_mod.load_prefs_file("/tmp/zui_r6_prefs_bad.ini") match {
        Option.Some(_) => true,
        Option.None() => false,
    };
    if bad_ok { return fail(10); }
    return 0;
}

// 14. R7-P0: Recording & Prefs overwrite protection (disposable copies byte-for-byte unchanged!),
//     ZUI_PREFS_V2 refusal, missing parent dir error, lexical path conflicts, and SoftwareSurface.env_rev binding.
pub fn test_r7_p0_prefs_overwrite_protection_and_path_conflicts() -> i32 {
    // 14a. Disposable ZUI_REPLAY_V1 copy MUST NEVER be overwritten by save_prefs_file_checked_with!
    let rec_bytes = "ZUI_REPLAY_V1\n# name=disposable_copy\n0\t1\t0\t0\t0\t1\t0\t标题\t详情\trow_0\n";
    let rec_copy = "/tmp/zui_r7_disposable_rec_copy.zrec";
    let _ = fs.write_bytes(rec_copy, rec_bytes);
    let lr_rec = core_mod.load_prefs_file_checked(rec_copy);
    if !lr_rec.status.eq(core_mod.PrefsLoadStatus.UnrecognizedFormat) { return fail(1); }
    let sr_rec = core_mod.save_prefs_file_checked_with(rec_copy, core_mod.InspectorPrefs.defaults(), posix_exclusive_create_file);
    if sr_rec.is_ok() || !sr_rec.status.eq(core_mod.PrefsSaveStatus.RefusedOverwriteUnknown) { return fail(2); }
    // Verify original recording bytes are 100% intact byte-for-byte!
    let after_rec = fs.read_to_bytes(rec_copy) match {
        .ok(b) => b,
        .err(_) => { return fail(3); },
    };
    if !bytes_eq(after_rec.as_slice(), rec_bytes) { return fail(4); }

    // 14b. Existing ZUI_PREFS_V2 file MUST be reported as IncompatibleVersion and NEVER downgraded to V1!
    let v2_bytes = "ZUI_PREFS_V2\ndark_theme=0\n";
    let v2_path = "/tmp/zui_r7_prefs_v2_copy.ini";
    let _ = fs.write_bytes(v2_path, v2_bytes);
    let lr_v2 = core_mod.load_prefs_file_checked(v2_path);
    if !lr_v2.status.eq(core_mod.PrefsLoadStatus.IncompatibleVersion) || lr_v2.found_version != 2u32 {
        return fail(5);
    }
    let sr_v2 = core_mod.save_prefs_file_checked_with(v2_path, core_mod.InspectorPrefs.defaults(), posix_exclusive_create_file);
    if sr_v2.is_ok() || !sr_v2.status.eq(core_mod.PrefsSaveStatus.RefusedIncompatibleVersion) {
        return fail(6);
    }
    let after_v2 = fs.read_to_bytes(v2_path) match {
        .ok(b) => b,
        .err(_) => { return fail(7); },
    };
    if !bytes_eq(after_v2.as_slice(), v2_bytes) { return fail(8); }

    // 14c. Missing parent directory MUST fail with WriteTempFailed (NEVER report Saved)!
    let missing_parent = "/tmp/zui_r7_definitely_no_such_dir_999/prefs.ini";
    let lr_miss = core_mod.load_prefs_file_checked(missing_parent);
    if !lr_miss.status.eq(core_mod.PrefsLoadStatus.MissingFile) { return fail(9); }
    let sr_miss = core_mod.save_prefs_file_checked_with(missing_parent, core_mod.InspectorPrefs.defaults(), posix_exclusive_create_file);
    if sr_miss.is_ok() || !sr_miss.status.eq(core_mod.PrefsSaveStatus.WriteTempFailed) { return fail(10); }

    // 14d. Valid brand-new prefs file initializes cleanly and updates atomically!
    let fresh_path = "/tmp/zui_r7_fresh_prefs.ini";
    let _ = fs.remove_file(fresh_path);
    var p1 = core_mod.InspectorPrefs.defaults();
    p1.dark_theme = false;
    let sr_new = core_mod.save_prefs_file_checked_with(fresh_path, p1, posix_exclusive_create_file);
    if !sr_new.is_ok() { return fail(11); }
    let lr_new = core_mod.load_prefs_file_checked(fresh_path);
    if !lr_new.status.eq(core_mod.PrefsLoadStatus.Loaded) || lr_new.prefs.dark_theme { return fail(12); }

    // 14e. Centralized lexical path conflict guard covers equivalent paths (`./`, `..`, `//`) & output pairs!
    let cwd = "/work/proj";
    let c1 = core_mod.check_output_path_conflicts(cwd, "rec/a.zrec", "", "", "./rec/../rec//a.zrec", "");
    if c1.ok { return fail(13); }
    let c2 = core_mod.check_output_path_conflicts(cwd, "rec/a.zrec", "rec/b.zrec", "", "", "/work/proj/rec/b.zrec");
    if c2.ok { return fail(14); }
    let c3 = core_mod.check_output_path_conflicts(cwd, "rec/a.zrec", "rec/b.zrec", "", "/tmp/out.ini", "/tmp/./out.ini");
    if c3.ok { return fail(15); }
    let c_ok = core_mod.check_output_path_conflicts(cwd, "rec/a.zrec", "rec/b.zrec", "", "/tmp/p.ini", "/tmp/s.ppm");
    if !c_ok.ok { return fail(16); }

    // 14f. Interactive swap_recording_b refuses path conflicting with protected --prefs!
    var drv = make_driver(960.0, 540.0);
    var app = core_mod.InspectorCore.new(drv~);
    app.set_protected_output_paths(fresh_path, "");
    let sw_conf = app.swap_recording_b(drv~, fresh_path);
    if sw_conf.ok || sw_conf.error_code != 5 || !sw_conf.preserved_previous { return fail(17); }

    // 14g. SoftwareSurface created by render_frame_bundle carries exact `driver.env.rev` & valid FrameCredential!
    app.on_viewport_resized(drv~, 800.0, 500.0);
    let bun = app.render_frame_bundle(drv~, "");
    if bun.surface.env_rev != drv.env.rev || bun.surface.env_rev < 2u64 { return fail(18); }
    if !bun.surface.credential.valid || bun.surface.credential.covered_paint_rev != drv.paint_dirty_rev {
        return fail(19);
    }
    return 0;
}

// Test 15 (Round 8/9 P0):
// 1. Unconfigured defaults (`save_prefs_file_checked` & `render_frame_bundle` with non-empty PPM)
//    FAIL CLOSED with ExclusiveCreateUnavailable without touching any file!
// 2. Same target + same payload length with different nonces select DISTINCT attempt-0 temp candidates!
// 3. Kernel O_CREAT|O_EXCL skips colliding attempt-0 files untouched AND preserves `view.zui_prefs_tmp` / `shot.zui_ppm_tmp` byte-for-byte!
// 4. Missing parent dir for PPM returns explicit error without touching anything!
pub fn test_r8_p0_exclusive_temp_preserves_preexisting_tmp_and_ppm_error() -> i32 {
    let sentinel_rec = "ZUI_REPLAY_V1\n1\t100\t0\t0\t0\t1\t0\t0\t0\t100\t保护录制\trec/a\t原始只读内容\n";

    // 15a. Fail-closed defaults MUST refuse without an OS exclusive-create backend!
    let uncfg_prefs = "/tmp/zui_r9_uncfg_prefs.ini";
    let uncfg_ppm = "/tmp/zui_r9_uncfg_shot.ppm";
    let _ = fs.remove_file(uncfg_prefs);
    let _ = fs.remove_file(uncfg_ppm);
    let sr_uncfg = core_mod.save_prefs_file_checked(uncfg_prefs, core_mod.InspectorPrefs.defaults());
    if sr_uncfg.is_ok() || !sr_uncfg.status.eq(core_mod.PrefsSaveStatus.ExclusiveCreateUnavailable) { return fail(14); }
    if fs.exists(uncfg_prefs) { return fail(15); }

    var drv = make_driver(320.0, 200.0);
    var app = core_mod.InspectorCore.new(drv~);
    let bun_uncfg = app.render_frame_bundle(drv~, uncfg_ppm);
    if bun_uncfg.metrics.ppm_written || fs.exists(uncfg_ppm) { return fail(16); }
    if string.as_bytes(bun_uncfg.ppm_error^).len() == 0 { return fail(17); }

    // 15b. Two writes with SAME target and SAME payload length under different nonces pick DISTINCT attempt-0 temp names!
    let salt1 = core_mod.compute_exclusive_temp_salt("/tmp/same.ini", "ZUI_PREFS_V1\na=1\n", "prefs", 1u64);
    let salt2 = core_mod.compute_exclusive_temp_salt("/tmp/same.ini", "ZUI_PREFS_V1\na=1\n", "prefs", 2u64);
    let cand1 = core_mod.build_exclusive_temp_candidate("/tmp/same.ini", "prefs", salt1, 0);
    let cand2 = core_mod.build_exclusive_temp_candidate("/tmp/same.ini", "prefs", salt2, 0);
    if bytes_eq(cand1.as_slice(), cand2.as_slice()) { return fail(18); }

    // 15c. Pre-existing `view.zui_prefs_tmp` MUST survive `save_prefs_file_checked_with(view)` byte-for-byte!
    let view_target = "/tmp/zui_r8_view_prefs_target";
    let view_legacy_tmp = "/tmp/zui_r8_view_prefs_target.zui_prefs_tmp";
    let _ = fs.remove_file(view_target);
    let _ = fs.remove_file(view_legacy_tmp);
    let _ = fs.write_bytes(view_legacy_tmp, sentinel_rec);

    var prefs = core_mod.InspectorPrefs.defaults();
    prefs.dark_theme = false;
    let sr = core_mod.save_prefs_file_checked_with_nonce(view_target, prefs, 7u64, posix_exclusive_create_file);
    if !sr.is_ok() { return fail(1); }
    if !fs.exists(view_legacy_tmp) { return fail(2); }
    let after_legacy = fs.read_to_bytes(view_legacy_tmp) match {
        .ok(b) => b,
        .err(_) => { return fail(3); },
    };
    if !bytes_eq(after_legacy.as_slice(), sentinel_rec) { return fail(4); }

    // 15d. Pre-existing `shot.zui_ppm_tmp` MUST survive `render_frame_bundle_with_writer(shot)` byte-for-byte!
    let shot_target = "/tmp/zui_r8_shot_target";
    let shot_legacy_tmp = "/tmp/zui_r8_shot_target.zui_ppm_tmp";
    let _ = fs.remove_file(shot_target);
    let _ = fs.remove_file(shot_legacy_tmp);
    let _ = fs.write_bytes(shot_legacy_tmp, sentinel_rec);

    let bun = app.render_frame_bundle_with_writer(drv~, shot_target, posix_exclusive_create_file);
    if !bun.metrics.ppm_written || bun.metrics.ppm_bytes < 100000 { return fail(5); }
    if !fs.exists(shot_legacy_tmp) { return fail(6); }
    let after_shot_tmp = fs.read_to_bytes(shot_legacy_tmp) match {
        .ok(b) => b,
        .err(_) => { return fail(7); },
    };
    if !bytes_eq(after_shot_tmp.as_slice(), sentinel_rec) { return fail(8); }

    // 15e. Pre-existing file at EXACT attempt-0 candidate path MUST survive untouched while attempt-1 succeeds!
    let coll_target = "/tmp/zui_r8_coll_target";
    let _ = fs.remove_file(coll_target);
    let payload = "ZUI_PREFS_V1\ndark_theme=0\n";
    let salt_coll = core_mod.compute_exclusive_temp_salt(coll_target, payload, "prefs", 42u64);
    let exact_attempt0 = core_mod.build_exclusive_temp_candidate(coll_target, "prefs", salt_coll, 0);
    let _ = fs.remove_file(exact_attempt0.as_slice());
    let _ = fs.write_bytes(exact_attempt0.as_slice(), sentinel_rec);

    let wr_ok = core_mod.write_file_atomic_exclusive_with_nonce(
        coll_target,
        payload,
        "prefs",
        42u64,
        posix_exclusive_create_file,
    );
    if !wr_ok.is_ok() { return fail(9); }
    // Verify attempt-0 colliding file is STILL intact byte-for-byte!
    if !fs.exists(exact_attempt0.as_slice()) { return fail(19); }
    let after_a0 = fs.read_to_bytes(exact_attempt0.as_slice()) match { .ok(b) => b, .err(_) => { return fail(20); } };
    if !bytes_eq(after_a0.as_slice(), sentinel_rec) { return fail(21); }
    let coll_read = fs.read_to_bytes(coll_target) match {
        .ok(b) => b,
        .err(_) => { return fail(10); },
    };
    if !bytes_eq(coll_read.as_slice(), payload) { return fail(11); }

    // 15f. Missing parent dir for PPM MUST fail with non-empty diagnostic and ppm_written == false!
    let bad_ppm = "/tmp/zui_r8_no_such_ppm_dir_xyz/shot.ppm";
    let bun_bad = app.render_frame_bundle_with_writer(drv~, bad_ppm, posix_exclusive_create_file);
    if bun_bad.metrics.ppm_written { return fail(12); }
    if string.as_bytes(bun_bad.ppm_error^).len() == 0 { return fail(13); }

    let _ = fs.remove_file(view_target);
    let _ = fs.remove_file(view_legacy_tmp);
    let _ = fs.remove_file(shot_target);
    let _ = fs.remove_file(shot_legacy_tmp);
    let _ = fs.remove_file(coll_target);
    let _ = fs.remove_file(exact_attempt0.as_slice());
    return 0;
}

fn vec_from_bytes(s: [u8]^) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    core_mod.push_bytes(out~, s);
    return out;
}

// Test 16 (Round 10 P0 · UI-4): Windows & Cross-Platform Output Path Conflict Protection.
// Verifies:
// 1. All 3 exact GPT-6 Round-9 Windows cases via `check_output_path_conflicts` (Auto policy).
// 2. Mixed slash/case/dotdot, drive-root-relative `\work\clip.zrec`, same-drive `C:clip.zrec`,
//    unanchored drive-relative `D:...` fail-closed, `\\?\C:\...`, UNC `\\?\UNC\...`, trailing dot/space.
// 3. Case-sensitive POSIX strictly preserved (`Clip.zrec` != `clip.zrec` on `/tmp/work`).
// 4. OS file/parent identity (`ResolvedPathIdentity`): hard-link `(dev, hi, lo)` conflict,
//    same-parent + case-folded leaf under Windows vs distinct under POSIX, symlinked-parent match,
//    missing-parent non-matching output ALLOW (preserves write-time exit 6!), and indeterminate fail-closed!
pub fn test_ui4_windows_and_posix_path_conflicts_and_os_identity() -> i32 {
    // 16a. Exact 3 GPT-6 Round-9 Windows cases (`Auto` detects Windows paths cleanly on Linux & Windows!)
    if core_mod.check_output_path_conflicts("C:/work", "Clip.zrec", "", "", "", "./Clip.zrec").ok {
        return fail(1);
    }
    if core_mod.check_output_path_conflicts("C:/work", "Clip.zrec", "", "", "", "clip.zrec").ok {
        return fail(2);
    }
    if core_mod.check_output_path_conflicts("C:\\work", "Clip.zrec", "", "", "", "C:\\work\\Clip.zrec").ok {
        return fail(3);
    }

    // 16b. Mixed slash/case/dotdot, drive-relative, extended prefix, UNC, trailing dot/space
    if core_mod.check_output_path_conflicts("C:\\work", "Clip.zrec", "", "", "", "c:/WORK/sub/../CLIP.ZREC").ok {
        return fail(4);
    }
    if core_mod.check_output_path_conflicts("C:\\work", "Clip.zrec", "", "", "", "\\work\\clip.zrec").ok {
        return fail(5);
    }
    if core_mod.check_output_path_conflicts("C:\\work", "Clip.zrec", "", "", "", "C:clip.zrec").ok {
        return fail(6);
    }
    if core_mod.check_output_path_conflicts("C:\\work", "Clip.zrec", "", "", "", "\\\\?\\C:\\work\\Clip.zrec").ok {
        return fail(7);
    }
    if core_mod.check_output_path_conflicts(
        "\\\\server\\share\\work",
        "Clip.zrec",
        "",
        "",
        "",
        "\\\\?\\UNC\\SERVER\\Share\\work\\clip.zrec",
    ).ok {
        return fail(8);
    }
    // Windows trailing dots & spaces alias the same file component
    if core_mod.check_output_path_conflicts("C:\\work", "Clip.zrec", "", "", "", "Clip.zrec.").ok {
        return fail(9);
    }
    if core_mod.check_output_path_conflicts("C:\\work", "Clip.zrec", "", "", "", "clip.zrec   ").ok {
        return fail(10);
    }
    // Unanchored drive-relative `D:foo.zrec` when cwd is on `C:` fails closed against same drive `D:`,
    // while cleanly allowing a different drive `E:`.
    if core_mod.check_output_path_conflicts("C:\\work", "D:\\other\\a.zrec", "", "", "", "D:foo.zrec").ok {
        return fail(11);
    }
    if !core_mod.check_output_path_conflicts("C:\\work", "E:\\other\\a.zrec", "", "", "", "D:foo.zrec").ok {
        return fail(12);
    }
    // Output-vs-output case collision on Windows (`out.prefs` vs `OUT.PREFS`)
    if core_mod.check_output_path_conflicts("C:\\work", "Clip.zrec", "", "", "out.prefs", "OUT.PREFS").ok {
        return fail(13);
    }
    // Distinct Windows filenames MUST be allowed!
    if !core_mod.check_output_path_conflicts("C:\\work", "Clip.zrec", "CandB.zrec", "", "safe.prefs", "safe.ppm").ok {
        return fail(14);
    }

    // 16c. Case-sensitive POSIX MUST remain strictly case-sensitive!
    if !core_mod.check_output_path_conflicts("/tmp/work", "Clip.zrec", "", "", "", "clip.zrec").ok {
        return fail(15);
    }
    if !core_mod.check_output_path_conflicts_with_policy(
        "/tmp/work",
        core_mod.PathMatchPolicy.PosixCaseSensitive,
        "Clip.zrec",
        "",
        "",
        "",
        "clip.zrec",
    ).ok {
        return fail(16);
    }
    if core_mod.check_output_path_conflicts("/tmp/work", "Clip.zrec", "", "", "", "/tmp/work/./Clip.zrec").ok {
        return fail(17);
    }
    // On POSIX, trailing dot is a distinct filename (`Clip.zrec.` != `Clip.zrec`).
    if !core_mod.check_output_path_conflicts("/tmp/work", "Clip.zrec", "", "", "", "Clip.zrec.").ok {
        return fail(18);
    }

    // 16d. Resolved OS file identity tests (`check_output_path_conflicts_resolved`)
    let empty_id = core_mod.ResolvedPathIdentity.empty();

    // Hard link in different directories: lexically distinct, SAME `(dev, hi, lo)` -> REJECT!
    let id_hl_a = core_mod.ResolvedPathIdentity.existing(
        7u64, 0u64, 4242u64,
        7u64, 0u64, 100u64,
        vec_from_bytes("Clip.zrec"),
        vec_from_bytes("/tmp/dir_a/Clip.zrec"),
    );
    let id_hl_ppm = core_mod.ResolvedPathIdentity.existing(
        7u64, 0u64, 4242u64,
        7u64, 0u64, 200u64,
        vec_from_bytes("different_hardlink.ppm"),
        vec_from_bytes("/tmp/dir_b/different_hardlink.ppm"),
    );
    let r_hl = core_mod.check_output_path_conflicts_resolved(
        "/tmp",
        core_mod.PathMatchPolicy.PosixCaseSensitive,
        "/tmp/dir_a/Clip.zrec",
        id_hl_a^,
        "",
        empty_id^,
        "",
        empty_id^,
        "",
        empty_id^,
        "/tmp/dir_b/different_hardlink.ppm",
        id_hl_ppm^,
    );
    if r_hl.ok { return fail(19); }

    // Same parent directory (e.g. via junction/symlink with distinct lexical paths!) + case-folded leaf:
    // Windows policy -> REJECT; POSIX policy -> ALLOW!
    let id_win_a = core_mod.ResolvedPathIdentity.existing(
        99u64, 1u64, 500u64,
        99u64, 1u64, 10u64,
        vec_from_bytes("Clip.zrec"),
        vec_from_bytes("C:\\real\\Clip.zrec"),
    );
    let id_win_ppm_miss = core_mod.ResolvedPathIdentity.missing_with_parent(
        99u64, 1u64, 10u64,
        vec_from_bytes("clip.zrec"),
        vec_from_bytes("C:\\junction\\clip.zrec"),
    );
    let r_win_parent = core_mod.check_output_path_conflicts_resolved(
        "C:\\work",
        core_mod.PathMatchPolicy.WindowsCaseInsensitive,
        "C:\\real\\Clip.zrec",
        id_win_a^,
        "",
        empty_id^,
        "",
        empty_id^,
        "",
        empty_id^,
        "C:\\junction\\clip.zrec",
        id_win_ppm_miss^,
    );
    if r_win_parent.ok { return fail(20); }

    let id_pos_a = core_mod.ResolvedPathIdentity.existing(
        7u64, 0u64, 500u64,
        7u64, 0u64, 10u64,
        vec_from_bytes("Clip.zrec"),
        vec_from_bytes("/tmp/real/Clip.zrec"),
    );
    let id_pos_ppm_diffcase = core_mod.ResolvedPathIdentity.missing_with_parent(
        7u64, 0u64, 10u64,
        vec_from_bytes("clip.zrec"),
        vec_from_bytes("/tmp/symlink_dir/clip.zrec"),
    );
    let r_pos_diffcase = core_mod.check_output_path_conflicts_resolved(
        "/tmp",
        core_mod.PathMatchPolicy.PosixCaseSensitive,
        "/tmp/real/Clip.zrec",
        id_pos_a^,
        "",
        empty_id^,
        "",
        empty_id^,
        "",
        empty_id^,
        "/tmp/symlink_dir/clip.zrec",
        id_pos_ppm_diffcase^,
    );
    if !r_pos_diffcase.ok { return fail(21); }

    // Same parent (via symlinked dir) + EXACT same leaf name under POSIX -> REJECT!
    let id_pos_ppm_samecase = core_mod.ResolvedPathIdentity.missing_with_parent(
        7u64, 0u64, 10u64,
        vec_from_bytes("Clip.zrec"),
        vec_from_bytes("/tmp/symlink_dir/Clip.zrec"),
    );
    let r_pos_samecase = core_mod.check_output_path_conflicts_resolved(
        "/tmp",
        core_mod.PathMatchPolicy.PosixCaseSensitive,
        "/tmp/real/Clip.zrec",
        id_pos_a^,
        "",
        empty_id^,
        "",
        empty_id^,
        "",
        empty_id^,
        "/tmp/symlink_dir/Clip.zrec",
        id_pos_ppm_samecase^,
    );
    if r_pos_samecase.ok { return fail(22); }

    // Missing parent dir for non-matching output (`Unresolvable` all-zero IDs) MUST ALLOW through
    // so exclusive-create writer reports exit code 6 (NEVER false conflict 5)!
    let id_missing_parent_ppm = core_mod.ResolvedPathIdentity.missing_parent(
        vec_from_bytes("shot.ppm"),
        vec_from_bytes("/tmp/zui_r8_definitely_no_parent_dir_xyz/shot.ppm"),
    );
    let r_missing_parent = core_mod.check_output_path_conflicts_resolved(
        "/tmp",
        core_mod.PathMatchPolicy.PosixCaseSensitive,
        "/tmp/real/Clip.zrec",
        id_pos_a^,
        "",
        empty_id^,
        "",
        empty_id^,
        "",
        empty_id^,
        "/tmp/zui_r8_definitely_no_parent_dir_xyz/shot.ppm",
        id_missing_parent_ppm^,
    );
    if !r_missing_parent.ok { return fail(23); }

    // Indeterminate existing/inaccessible file (`unresolvable_indeterminate`) MUST FAIL CLOSED (conflict 5)!
    let id_indet = core_mod.ResolvedPathIdentity.unresolvable_indeterminate(
        vec_from_bytes("/tmp/restricted/output.ppm"),
    );
    let r_indet = core_mod.check_output_path_conflicts_resolved(
        "/tmp",
        core_mod.PathMatchPolicy.PosixCaseSensitive,
        "/tmp/real/Clip.zrec",
        id_pos_a^,
        "",
        empty_id^,
        "",
        empty_id^,
        "",
        empty_id^,
        "/tmp/restricted/output.ppm",
        id_indet^,
    );
    if r_indet.ok { return fail(24); }

    // 16e. Verify `split_parent_and_leaf` across POSIX & Windows roots
    let (p_win, l_win) = core_mod.split_parent_and_leaf("C:\\Clip.zrec", core_mod.PathMatchPolicy.WindowsCaseInsensitive);
    if !bytes_eq(p_win.as_slice(), "C:\\") || !bytes_eq(l_win.as_slice(), "Clip.zrec") { return fail(25); }
    let (p_unc, l_unc) = core_mod.split_parent_and_leaf("\\\\srv\\shr\\Clip.zrec", core_mod.PathMatchPolicy.WindowsCaseInsensitive);
    if !bytes_eq(p_unc.as_slice(), "\\\\srv\\shr") || !bytes_eq(l_unc.as_slice(), "Clip.zrec") { return fail(26); }
    let (p_pos, l_pos) = core_mod.split_parent_and_leaf("/tmp/work/Clip.zrec", core_mod.PathMatchPolicy.PosixCaseSensitive);
    if !bytes_eq(p_pos.as_slice(), "/tmp/work") || !bytes_eq(l_pos.as_slice(), "Clip.zrec") { return fail(27); }
    return 0;
}

fn mock_win32_unicode_leaf_cmp(a: [u8]^, b: [u8]^, policy: core_mod.PathMatchPolicy) -> bool {
    if !policy.is_windows() {
        return bytes_eq(a, b);
    }
    if bytes_eq(a, b) {
        return true;
    }
    if (bytes_eq(a, "Данные.prefs") && bytes_eq(b, "данные.prefs"))
        || (bytes_eq(a, "данные.prefs") && bytes_eq(b, "Данные.prefs"))
    {
        return true;
    }
    if (bytes_eq(a, "Σ.txt") && bytes_eq(b, "σ.txt"))
        || (bytes_eq(a, "σ.txt") && bytes_eq(b, "Σ.txt"))
    {
        return true;
    }
    return false;
}

// Stage 17 (Round 11 P0 · UI-4): Non-ASCII Unicode missing-output protection,
// per-directory case sensitivity policy, and injectable Win32 host comparator.
pub fn test_17_ui4_r11_unicode_non_ascii_dir_policy_and_host_leaf_cmp() -> i32 {
    let empty_id = core_mod.ResolvedPathIdentity.empty();

    let id_cyr_upper = core_mod.ResolvedPathIdentity.missing_with_parent(
        99u64, 1u64, 777u64,
        vec_from_bytes("Данные.prefs"),
        vec_from_bytes("C:\\work\\Данные.prefs"),
    );
    let id_cyr_lower = core_mod.ResolvedPathIdentity.missing_with_parent(
        99u64, 1u64, 777u64,
        vec_from_bytes("данные.prefs"),
        vec_from_bytes("C:\\work\\данные.prefs"),
    );
    let id_cyr_other_ext = core_mod.ResolvedPathIdentity.missing_with_parent(
        99u64, 1u64, 777u64,
        vec_from_bytes("Данные.ppm"),
        vec_from_bytes("C:\\work\\Данные.ppm"),
    );
    let id_cyr_same_len_other = core_mod.ResolvedPathIdentity.missing_with_parent(
        99u64, 1u64, 777u64,
        vec_from_bytes("Другое.prefs"),
        vec_from_bytes("C:\\work\\Другое.prefs"),
    );
    let id_grk_upper = core_mod.ResolvedPathIdentity.missing_with_parent(
        99u64, 1u64, 777u64,
        vec_from_bytes("Σ.txt"),
        vec_from_bytes("C:\\work\\Σ.txt"),
    );
    let id_grk_lower = core_mod.ResolvedPathIdentity.missing_with_parent(
        99u64, 1u64, 777u64,
        vec_from_bytes("σ.txt"),
        vec_from_bytes("C:\\work\\σ.txt"),
    );
    let id_cjk_a = core_mod.ResolvedPathIdentity.missing_with_parent(
        99u64, 1u64, 777u64,
        vec_from_bytes("中文A.txt"),
        vec_from_bytes("C:\\work\\中文A.txt"),
    );
    let id_cjk_b = core_mod.ResolvedPathIdentity.missing_with_parent(
        99u64, 1u64, 777u64,
        vec_from_bytes("中文B.txt"),
        vec_from_bytes("C:\\work\\中文B.txt"),
    );

    // 1. Default shared check under WindowsCaseInsensitive (without OS Unicode table):
    //    `Данные.prefs` vs `данные.prefs` and `Σ.txt` vs `σ.txt` MUST be rejected (fail-closed)!
    let r_cyr_win = core_mod.check_output_path_conflicts_resolved(
        "C:\\work",
        core_mod.PathMatchPolicy.WindowsCaseInsensitive,
        "", empty_id^, "", empty_id^, "", empty_id^,
        "Данные.prefs", id_cyr_upper^,
        "данные.prefs", id_cyr_lower^,
    );
    if r_cyr_win.ok { return fail(1); }

    let r_grk_win = core_mod.check_output_path_conflicts_resolved(
        "C:\\work",
        core_mod.PathMatchPolicy.WindowsCaseInsensitive,
        "", empty_id^, "", empty_id^, "", empty_id^,
        "Σ.txt", id_grk_upper^,
        "σ.txt", id_grk_lower^,
    );
    if r_grk_win.ok { return fail(2); }

    // 2. Provably distinct ASCII skeletons under WindowsCaseInsensitive MUST be allowed!
    let r_cyr_ext = core_mod.check_output_path_conflicts_resolved(
        "C:\\work",
        core_mod.PathMatchPolicy.WindowsCaseInsensitive,
        "", empty_id^, "", empty_id^, "", empty_id^,
        "Данные.prefs", id_cyr_upper^,
        "Данные.ppm", id_cyr_other_ext^,
    );
    if !r_cyr_ext.ok { return fail(3); }

    let r_cjk_ab = core_mod.check_output_path_conflicts_resolved(
        "C:\\work",
        core_mod.PathMatchPolicy.WindowsCaseInsensitive,
        "", empty_id^, "", empty_id^, "", empty_id^,
        "中文A.txt", id_cjk_a^,
        "中文B.txt", id_cjk_b^,
    );
    if !r_cjk_ab.ok { return fail(4); }

    // 3. Under PosixCaseSensitive, `Данные.prefs` vs `данные.prefs` and `Σ.txt` vs `σ.txt` MUST be allowed!
    let r_cyr_pos = core_mod.check_output_path_conflicts_resolved(
        "/tmp/work",
        core_mod.PathMatchPolicy.PosixCaseSensitive,
        "", empty_id^, "", empty_id^, "", empty_id^,
        "Данные.prefs", id_cyr_upper^,
        "данные.prefs", id_cyr_lower^,
    );
    if !r_cyr_pos.ok { return fail(5); }

    let r_grk_pos = core_mod.check_output_path_conflicts_resolved(
        "/tmp/work",
        core_mod.PathMatchPolicy.PosixCaseSensitive,
        "", empty_id^, "", empty_id^, "", empty_id^,
        "Σ.txt", id_grk_upper^,
        "σ.txt", id_grk_lower^,
    );
    if !r_grk_pos.ok { return fail(6); }

    // 4. Per-directory case-sensitive policy (`parent_case_sensitive = 1` on both) under WindowsCaseInsensitive:
    //    distinct-case outputs are allowed, while exact identical names still conflict!
    var id_cs_upper = core_mod.ResolvedPathIdentity.missing_with_parent(
        99u64, 1u64, 888u64,
        vec_from_bytes("Out.prefs"),
        vec_from_bytes("C:\\cs_dir\\Out.prefs"),
    );
    id_cs_upper.set_parent_case_sensitive(1);
    var id_cs_lower = core_mod.ResolvedPathIdentity.missing_with_parent(
        99u64, 1u64, 888u64,
        vec_from_bytes("out.prefs"),
        vec_from_bytes("C:\\cs_dir\\out.prefs"),
    );
    id_cs_lower.set_parent_case_sensitive(1);
    let r_cs_diff = core_mod.check_output_path_conflicts_resolved(
        "C:\\cs_dir",
        core_mod.PathMatchPolicy.WindowsCaseInsensitive,
        "", empty_id^, "", empty_id^, "", empty_id^,
        "Out.prefs", id_cs_upper^,
        "out.prefs", id_cs_lower^,
    );
    if !r_cs_diff.ok { return fail(7); }

    let r_cs_same = core_mod.check_output_path_conflicts_resolved(
        "C:\\cs_dir",
        core_mod.PathMatchPolicy.WindowsCaseInsensitive,
        "", empty_id^, "", empty_id^, "", empty_id^,
        "Out.prefs", id_cs_upper^,
        "Out.prefs", id_cs_upper^,
    );
    if r_cs_same.ok { return fail(8); }

    // 5. Injectable host comparator (simulating Win32 `CompareStringOrdinal`):
    //    `Данные.prefs` vs `данные.prefs` and `Σ.txt` vs `σ.txt` REJECTED,
    //    while same-length distinct Cyrillic `Данные.prefs` vs `Другое.prefs` is ALLOWED!
    let r_host_cyr_eq = core_mod.check_output_path_conflicts_resolved_with_leaf_cmp(
        "C:\\work",
        core_mod.PathMatchPolicy.WindowsCaseInsensitive,
        "", empty_id^, "", empty_id^, "", empty_id^,
        "Данные.prefs", id_cyr_upper^,
        "данные.prefs", id_cyr_lower^,
        mock_win32_unicode_leaf_cmp,
    );
    if r_host_cyr_eq.ok { return fail(9); }

    let r_host_grk_eq = core_mod.check_output_path_conflicts_resolved_with_leaf_cmp(
        "C:\\work",
        core_mod.PathMatchPolicy.WindowsCaseInsensitive,
        "", empty_id^, "", empty_id^, "", empty_id^,
        "Σ.txt", id_grk_upper^,
        "σ.txt", id_grk_lower^,
        mock_win32_unicode_leaf_cmp,
    );
    if r_host_grk_eq.ok { return fail(10); }

    let r_host_cyr_distinct = core_mod.check_output_path_conflicts_resolved_with_leaf_cmp(
        "C:\\work",
        core_mod.PathMatchPolicy.WindowsCaseInsensitive,
        "", empty_id^, "", empty_id^, "", empty_id^,
        "Данные.prefs", id_cyr_upper^,
        "Другое.prefs", id_cyr_same_len_other^,
        mock_win32_unicode_leaf_cmp,
    );
    if !r_host_cyr_distinct.ok { return fail(11); }

    return 0;
}

// 18. UI-4 Round-12: Dangling symlink / reparse point fail-closed semantics vs plain MissingParent.
pub fn test_ui4_r12_dangling_symlink_and_indeterminate_fail_closed() -> i32 {
    let empty_id = core_mod.ResolvedPathIdentity.empty();
    let id_rec = core_mod.ResolvedPathIdentity.existing(
        100u64, 0u64, 9001u64,
        100u64, 0u64, 500u64,
        vec_from_bytes("rec.zrec"),
        vec_from_bytes("/tmp/work/rec.zrec"),
    );
    let id_out = core_mod.ResolvedPathIdentity.missing_with_parent(
        100u64, 0u64, 500u64,
        vec_from_bytes("out"),
        vec_from_bytes("/tmp/work/out"),
    );
    // Dangling symlink `alias -> out` resolved to `(parent=500, leaf="out")`
    let id_alias_to_out = core_mod.ResolvedPathIdentity.missing_with_parent(
        100u64, 0u64, 500u64,
        vec_from_bytes("out"),
        vec_from_bytes("/tmp/work/out"),
    );
    // Unresolvable dangling symlink / reparse point / symlink loop (`indeterminate`, id_lo == 1)
    let id_indet = core_mod.ResolvedPathIdentity.unresolvable_indeterminate(
        vec_from_bytes("/tmp/work/dangling_link"),
    );
    // Plain nonexistent parent (`missing_parent`, id_lo == 0)
    let id_no_parent = core_mod.ResolvedPathIdentity.missing_parent(
        vec_from_bytes("shot.ppm"),
        vec_from_bytes("/tmp/no_such_dir_r12/shot.ppm"),
    );

    // 1. `--prefs alias --ppm out` and reverse `--prefs out --ppm alias` MUST BOTH conflict!
    if core_mod.check_output_path_conflicts_resolved(
        "/tmp/work", core_mod.PathMatchPolicy.PosixCaseSensitive,
        "rec.zrec", id_rec^, "", empty_id^, "", empty_id^,
        "alias", id_alias_to_out^, "out", id_out^,
    ).ok { return fail(1); }

    if core_mod.check_output_path_conflicts_resolved(
        "/tmp/work", core_mod.PathMatchPolicy.PosixCaseSensitive,
        "rec.zrec", id_rec^, "", empty_id^, "", empty_id^,
        "out", id_out^, "alias", id_alias_to_out^,
    ).ok { return fail(2); }

    // 2. Indeterminate output (e.g. Win32 dangling reparse point or Linux symlink loop) MUST fail closed
    //    both when paired with another output AND when passed standalone!
    if core_mod.check_output_path_conflicts_resolved(
        "/tmp/work", core_mod.PathMatchPolicy.PosixCaseSensitive,
        "", empty_id^, "", empty_id^, "", empty_id^,
        "dangling_link", id_indet^, "out", id_out^,
    ).ok { return fail(3); }

    if core_mod.check_output_path_conflicts_resolved(
        "/tmp/work", core_mod.PathMatchPolicy.PosixCaseSensitive,
        "", empty_id^, "", empty_id^, "", empty_id^,
        "out", id_out^, "dangling_link", id_indet^,
    ).ok { return fail(4); }

    if core_mod.check_output_path_conflicts_resolved(
        "C:\\work", core_mod.PathMatchPolicy.WindowsCaseInsensitive,
        "", empty_id^, "", empty_id^, "", empty_id^,
        "", empty_id^, "dangling_link", id_indet^,
    ).ok { return fail(5); }

    if core_mod.check_output_path_conflicts_resolved(
        "C:\\work", core_mod.PathMatchPolicy.WindowsCaseInsensitive,
        "", empty_id^, "", empty_id^, "", empty_id^,
        "dangling_link", id_indet^, "", empty_id^,
    ).ok { return fail(6); }

    // 3. Control: Plain missing parent (`id_lo == 0`) MUST still pass through to exit 6!
    if !core_mod.check_output_path_conflicts_resolved(
        "/tmp/work", core_mod.PathMatchPolicy.PosixCaseSensitive,
        "rec.zrec", id_rec^, "", empty_id^, "", empty_id^,
        "out", id_out^, "/tmp/no_such_dir_r12/shot.ppm", id_no_parent^,
    ).ok { return fail(7); }

    if !core_mod.check_output_path_conflicts_resolved(
        "/tmp/work", core_mod.PathMatchPolicy.PosixCaseSensitive,
        "", empty_id^, "", empty_id^, "", empty_id^,
        "", empty_id^, "/tmp/no_such_dir_r12/shot.ppm", id_no_parent^,
    ).ok { return fail(8); }

    return 0;
}
// Test 19 (W1): Real call-site proof in InspectorCore:
// 1. Theme toggle via mouse AND keyboard flips label + a11y name + theme colors with
//    tree_rebuilds == 0, layout_runs == 0, binding_paint_only_updates >= 1, binding_zss_reparses == 0!
// 2. Compact viewport width + single-file mode updates theme & only_diff labels from single declarations!
// 3. Controlled `only_diff` switch parity across mouse & keyboard Space with visual + semantics sync!
pub fn test_w1_inspector_declarative_theme_and_only_diff_call_sites() -> i32 {
    var drv = make_driver(960.0, 540.0);
    var app = core_mod.InspectorCore.new(drv~);
    let b_init = app.render_frame_bundle(drv~, "");

    // Verify theme button & only_diff switch are declaratively bound (2 active bindings).
    if app.tree.active_binding_count() != 2 { return fail(1); }
    let tidx = app.tree.find_index_by_node_id(app.theme_btn_el.node_id);
    let oidx = app.tree.find_index_by_node_id(app.only_diff_el.node_id);
    if tidx < 0 || oidx < 0 { return fail(2); }
    if !bytes_eq(app.tree.nodes.as_slice()[tidx].text.as_slice(), "切换浅色") { return fail(3); }
    if !bytes_eq(app.tree.nodes.as_slice()[tidx].a11y_name.as_slice(), "切换浅色") { return fail(4); }
    if !bytes_eq(app.tree.nodes.as_slice()[oidx].text.as_slice(), "仅看差异") { return fail(5); }

    let rebuilds0 = app.tree_rebuilds;
    let layouts0 = app.layout_runs;
    let paint_upd0 = app.binding_paint_only_updates;
    let zss_rep0 = app.binding_zss_reparses;
    let parse_cnt0 = app.styles.zss_parse_count();

    // 1. Toggle theme via real MOUSE click -> light theme ("切换深色"), 0 rebuilds, 0 layouts, >= 1 paint_only, 0 ZSS reparses!
    let trect = app.tree.nodes.as_slice()[tidx].rect;
    let tpt = zui_abi.PointF.new(trect.x + trect.w * 0.5, trect.y + trect.h * 0.5);
    let rev1 = drv.env.rev;
    let _ = app.handle_pointer_event(drv~, zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Down, tpt, rev1, 1u64, 100u64, 1u32));
    let up_t = app.handle_pointer_event(drv~, zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Up, tpt, rev1, 1u64, 120u64, 0u32));
    if !up_t.handled || up_t.activated_action_id != core_mod.act_toggle_theme() { return fail(6); }
    let b_light = app.render_frame_bundle(drv~, "");

    if app.dark_theme { return fail(7); }
    if app.tree_rebuilds != rebuilds0 || app.layout_runs != layouts0 { return fail(8); }
    if app.binding_paint_only_updates <= paint_upd0 { return fail(9); }
    if app.binding_zss_reparses != zss_rep0 || app.styles.zss_parse_count() != parse_cnt0 { return fail(10); }
    if !bytes_eq(app.tree.nodes.as_slice()[tidx].text.as_slice(), "切换深色") { return fail(11); }
    if !bytes_eq(app.tree.nodes.as_slice()[tidx].a11y_name.as_slice(), "切换深色") { return fail(12); }
    if b_light.metrics.checksum_u64 == b_init.metrics.checksum_u64 { return fail(13); }

    // 2. Toggle theme BACK via KEYBOARD Space on focused theme button -> dark theme ("切换浅色"), STILL 0 rebuilds, 0 layouts, 0 ZSS reparses!
    let paint_upd1 = app.binding_paint_only_updates;
    let space_key = zui_abi.KeyEvent {
        intent: zui_abi.KeyIntent.Space,
        physical_key: 65u32,
        pressed: true,
        repeat: false,
        modifiers: zui_abi.Modifiers.none(),
        timestamp_ns: 200u64,
    };
    let kb_t = app.handle_key_and_text(drv~, space_key, 32u64, " ");
    if !kb_t.handled || kb_t.activated_action_id != core_mod.act_toggle_theme() { return fail(14); }
    let _ = app.render_frame_bundle(drv~, "");
    if !app.dark_theme { return fail(15); }
    if app.tree_rebuilds != rebuilds0 || app.layout_runs != layouts0 { return fail(16); }
    if app.binding_paint_only_updates <= paint_upd1 { return fail(17); }
    if app.binding_zss_reparses != zss_rep0 || app.styles.zss_parse_count() != parse_cnt0 { return fail(18); }
    if !bytes_eq(app.tree.nodes.as_slice()[tidx].text.as_slice(), "切换浅色") { return fail(19); }
    if !bytes_eq(app.tree.nodes.as_slice()[tidx].a11y_name.as_slice(), "切换浅色") { return fail(20); }

    // 3. Compact viewport toggle updates BOTH theme & only_diff labels from their single declarations!
    app.on_viewport_resized(drv~, 640.0, 400.0);
    let _ = app.render_frame_bundle(drv~, "");
    if !bytes_eq(app.tree.nodes.as_slice()[tidx].text.as_slice(), "浅色") { return fail(21); }
    if !bytes_eq(app.tree.nodes.as_slice()[oidx].text.as_slice(), "仅差异") { return fail(22); }

    // Toggle theme while compact -> "深色", still 0 rebuilds, 0 layouts!
    let layouts_cmp = app.layout_runs;
    let _ = app.focus.focus_node(app.tree~, app.theme_btn_el.node_id);
    let _ = app.handle_key_and_text(drv~, space_key, 32u64, " ");
    let _ = app.render_frame_bundle(drv~, "");
    if app.layout_runs != layouts_cmp || app.tree_rebuilds != rebuilds0 { return fail(23); }
    if !bytes_eq(app.tree.nodes.as_slice()[tidx].text.as_slice(), "深色") { return fail(24); }

    // 4. Controlled `only_diff` switch: keyboard Space & mouse click toggle `sig_only_diff` + visual + semantics!
    let _ = app.focus.focus_node(app.tree~, app.only_diff_el.node_id);
    let kb_od = app.handle_key_and_text(drv~, space_key, 32u64, " ");
    if !kb_od.handled || kb_od.activated_action_id != core_mod.act_toggle_only_diff() { return fail(25); }
    let _ = app.render_frame_bundle(drv~, "");
    if !app.is_only_diff() || !app.tree.nodes.as_slice()[oidx].checked { return fail(26); }

    // Same-batch double-toggle without painting in between: ON -> OFF -> ON!
    let _ = app.handle_key_and_text(drv~, space_key, 32u64, " ");
    if app.is_only_diff() || app.tree.nodes.as_slice()[oidx].checked { return fail(30); }
    let _ = app.handle_key_and_text(drv~, space_key, 32u64, " ");
    if !app.is_only_diff() || !app.tree.nodes.as_slice()[oidx].checked { return fail(31); }

    // Single-file mode updates `only_diff` label to "仅标记" (compact) and "仅看录制标记" (regular)!
    let single_txt = "ZUI_REPLAY_V1\n# name=single_w1\n0\t1\t1000\t0\t0\t11111\t0\t事件0\t详情0\trow_0\n";
    let _ = fs.write_bytes("/tmp/zui_w1_single.zrec", single_txt);
    let r_sf = app.load_single_recording(drv~, "/tmp/zui_w1_single.zrec");
    if !r_sf.ok { return fail(27); }
    let _ = app.render_frame_bundle(drv~, "");
    if !bytes_eq(app.tree.nodes.as_slice()[oidx].text.as_slice(), "仅标记") { return fail(28); }
    app.on_viewport_resized(drv~, 960.0, 540.0);
    let _ = app.render_frame_bundle(drv~, "");
    if !bytes_eq(app.tree.nodes.as_slice()[oidx].text.as_slice(), "仅看录制标记") { return fail(29); }
    let _ = fs.remove_file("/tmp/zui_w1_single.zrec");
    return 0;
}

fn pair_filter_results_equal(a: zui_data.PairFilterResult^, b: zui_data.PairFilterResult^) -> bool {
    if a.rows.len() != b.rows.len() || a.matched_indices.len() != b.matched_indices.len() {
        return false;
    }
    if a.total_scanned != b.total_scanned || a.diff_count != b.diff_count || a.failed_count != b.failed_count {
        return false;
    }
    let ra = a.rows.as_slice();
    let rb = b.rows.as_slice();
    let ma = a.matched_indices.as_slice();
    let mb = b.matched_indices.as_slice();
    var i: i64 = 0;
    while i < ra.len() {
        if ma[i] != mb[i] { return false; }
        if ra[i].step_index != rb[i].step_index
            || ra[i].has_a != rb[i].has_a
            || ra[i].has_b != rb[i].has_b
            || ra[i].is_diff != rb[i].is_diff
            || ra[i].occurrence != rb[i].occurrence
            || !ra[i].item_key.eq(rb[i].item_key)
            || !ra[i].instance_key.eq(rb[i].instance_key)
        {
            return false;
        }
        i += 1;
    }
    return true;
}

fn wait_bg_search_idle<@a>(bus: core_mod.BgSearchBus@a, core: core_mod.InspectorCore~, drv: zui_host.HostDriver~) -> bool {
    let start = time.monotonic_ns();
    while core.search_in_flight {
        let _ = core_mod.poll_bg_search_bus(bus, core, drv);
        if core.search_in_flight {
            if time.monotonic_ns() - start > 3000000000u64 {
                return false;
            }
            task.sleep_ms(1u64);
        }
    }
    return true;
}

fn wait_bg_worker_busy<@a>(bus: core_mod.BgSearchBus@a) -> bool {
    let start = time.monotonic_ns();
    while !bus.is_busy() {
        if time.monotonic_ns() - start > 2000000000u64 {
            return false;
        }
        task.sleep_ms(1u64);
    }
    return true;
}

// 16. G9.11: Small-dataset synchronous fast path (zero worker overhead <= 16384) AND
//     100% element-by-element parity between `filter_replay_pair_bilateral` and `BilateralSearchSnapshot`.
pub fn test_g911_small_dataset_fast_path_and_snapshot_filter_parity() -> i32 {
    if core_mod.default_async_search_threshold() != 16384 {
        return fail(99);
    }
    let doc_a = zui_data.ReplayDocument.build_chinese_demo(1u64, 1u64, 520);
    let doc_b = zui_data.build_chinese_variant_diff_at(2u64, 1u64, 520, 42, false);
    let report = zui_data.compare_recordings(doc_a^, doc_b^);
    let snap = zui_data.build_bilateral_search_snapshot(doc_a^, doc_b^, report^, 1);

    // 16a. Exact parity across Chinese queries, ASCII case-folding, empty query, only_diff, only_failed, only_recorded_flag
    var q_idx: i64 = 0;
    while q_idx < 8 {
        let opts = if q_idx == 0 {
            zui_data.PairFilterOptions.from_bytes("", false, false, false, zui_data.category_mask_all())
        } else if q_idx == 1 {
            zui_data.PairFilterOptions.from_bytes("输", false, false, false, zui_data.category_mask_all())
        } else if q_idx == 2 {
            zui_data.PairFilterOptions.from_bytes("输入法", false, false, false, zui_data.category_mask_all())
        } else if q_idx == 3 {
            zui_data.PairFilterOptions.from_bytes("渲染", false, false, false, zui_data.category_mask_all())
        } else if q_idx == 4 {
            zui_data.PairFilterOptions.from_bytes("IME_INPUT", false, false, false, zui_data.category_mask_all())
        } else if q_idx == 5 {
            zui_data.PairFilterOptions.from_bytes("", true, false, false, zui_data.category_mask_all())
        } else if q_idx == 6 {
            zui_data.PairFilterOptions.from_bytes("", false, false, true, zui_data.category_mask_all())
        } else {
            zui_data.PairFilterOptions.from_bytes("", false, true, false, zui_data.category_mask_all())
        };
        let ref_res = zui_data.filter_replay_pair_bilateral(doc_a^, doc_b^, report^, opts^, 7u64);
        let snap_res = zui_data.filter_search_snapshot_sync(snap^, opts^, 7u64);
        if !pair_filter_results_equal(ref_res^, snap_res^) {
            return fail(1 + i32(q_idx));
        }
        q_idx += 1;
    }

    // 16b. Asymmetric dual-recording parity (len_a=120, len_b=200)
    let asym_a = zui_data.ReplayDocument.build_chinese_demo(1u64, 2u64, 120);
    let asym_b = zui_data.build_chinese_variant_diff_at(2u64, 2u64, 200, 150, true);
    let asym_rep = zui_data.compare_recordings(asym_a^, asym_b^);
    let asym_snap = zui_data.build_bilateral_search_snapshot(asym_a^, asym_b^, asym_rep^, 2);
    let asym_opts = zui_data.PairFilterOptions.from_bytes("候选标题变更", false, false, false, zui_data.category_mask_all());
    let asym_ref = zui_data.filter_replay_pair_bilateral(asym_a^, asym_b^, asym_rep^, asym_opts^, 9u64);
    let asym_got = zui_data.filter_search_snapshot_sync(asym_snap^, asym_opts^, 9u64);
    if !pair_filter_results_equal(asym_ref^, asym_got^) || asym_got.rows.len() != 1 {
        return fail(10);
    }

    // 16c. Small-dataset fast path in Auto mode (520 <= 16384): ZERO async dispatch, ZERO snapshot build!
    var drv = make_driver(960.0, 540.0);
    var app = core_mod.InspectorCore.new(drv~);
    bus_s: {
        let bus = core_mod.BgSearchBus.new()@bus_s;
        w_s: {
            let worker = go@w_s core_mod.bg_search_worker_loop(bus);
            app.attach_bg_search(true);
            core_mod.sync_bg_search_bus(bus, app~);

            app.set_search_query(drv~, "输入法");
            core_mod.sync_bg_search_bus(bus, app~);
            let _ = core_mod.poll_bg_search_bus(bus, app~, drv~);

            if app.search_in_flight || app.async_jobs_submitted != 0u64 {
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(11);
            }
            if app.filtered_indices.len() != 87 {
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(12);
            }

            core_mod.shutdown_bg_search_bus(bus, app~);
            let stats = worker.wait();
            if stats.snapshots_installed != 0i64 || stats.jobs_started != 0i64 {
                return fail(13);
            }
        }
    }
    return 0;
}

// 17. G9.11: Rapid typing burst cancels obsolete queries, publishes ONLY final result,
//     performs zero per-keystroke recording copy, and rejects late stale tickets on UI thread.
pub fn test_g911_bg_search_rapid_typing_burst_cancellation_and_latest_wins() -> i32 {
    var drv = make_driver(960.0, 540.0);
    var app = core_mod.InspectorCore.new(drv~);

    // Compute exact synchronous reference match count for "渲染".
    app.set_search_query(drv~, "渲染");
    let expected_render_matches = app.filtered_indices.len();
    if expected_render_matches <= 0 { return fail(1); }
    app.set_search_query(drv~, "");

    app.set_search_execution_mode(core_mod.SearchExecutionMode.ForceAsync);
    app.bg_test_delay_ms = 12u64;

    bus_s: {
        let bus = core_mod.BgSearchBus.new()@bus_s;
        w_s: {
            let worker = go@w_s core_mod.bg_search_worker_loop(bus);
            app.attach_bg_search(true);
            core_mod.sync_bg_search_bus(bus, app~);

            // Wait until the single initial snapshot is installed on the worker.
            let wait_snap_t0 = time.monotonic_ns();
            while atomic_load_ordered(bus.snapshots_installed^, MemoryOrder.Acquire) < 1i64 {
                if time.monotonic_ns() - wait_snap_t0 > 2000000000u64 {
                    core_mod.shutdown_bg_search_bus(bus, app~);
                    let _ = worker.wait();
                    return fail(2);
                }
                task.sleep_ms(1u64);
            }

            // Fire rapid typing burst: "输" -> "输入" -> "输入法" -> "输入法候选" -> "渲染"
            app.set_search_query(drv~, "输");
            let stale_receipt = zui_data.QueryReceipt {
                root: app.query_coord.root,
                coordinator_id: app.query_coord.coordinator_id,
                query_gen: app.query_coord.current_query_gen,
                req_seq: app.query_coord.latest_req_seq,
            };
            core_mod.sync_bg_search_bus(bus, app~);
            // Wait until the worker actually starts scanning "输" so we prove real in-flight cancellation too!
            if !wait_bg_worker_busy(bus) {
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(3);
            }

            app.set_search_query(drv~, "输入");
            core_mod.sync_bg_search_bus(bus, app~);
            app.set_search_query(drv~, "输入法");
            core_mod.sync_bg_search_bus(bus, app~);
            app.set_search_query(drv~, "输入法候选");
            core_mod.sync_bg_search_bus(bus, app~);
            app.set_search_query(drv~, "渲染");
            core_mod.sync_bg_search_bus(bus, app~);

            if !wait_bg_search_idle(bus, app~, drv~) {
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(4);
            }

            // Final committed result MUST match "渲染" identically!
            if app.filtered_indices.len() != expected_render_matches {
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(5);
            }

            // Inject a late stale BgSearchResult with receipt from "输" -> MUST be rejected on UI thread!
            let late_stale = core_mod.BgSearchResult {
                job_seq: 1i64,
                receipt: stale_receipt,
                source_rev: app.source_rev,
                doc_a_gen: app.doc_a.source_gen,
                doc_b_gen: app.doc_b.source_gen,
                submitted_ns: 0u64,
                completed_ns: 0u64,
                filter_result: zui_data.PairFilterResult {
                    rows: Vec.new(),
                    matched_indices: Vec.new(),
                    result_rev: 99u64,
                    total_scanned: 520,
                    diff_count: 0,
                    failed_count: 0,
                },
            };
            let stale_out = app.apply_bg_search_result(drv~, late_stale);
            if stale_out.eq(zui_data.CompleteOutcome.Accepted)
                || app.async_stale_query_discards != 1u64
                || app.filtered_indices.len() != expected_render_matches
            {
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(6);
            }

            core_mod.shutdown_bg_search_bus(bus, app~);
            let stats = worker.wait();

            // Zero per-keystroke recording copy: exactly 1 snapshot installed for 5 queries!
            if stats.snapshots_installed != 1i64 { return fail(7); }
            if app.async_jobs_submitted != 5u64 { return fail(8); }
            if stats.jobs_cancelled_in_flight + stats.jobs_cancelled_queued < 4i64 { return fail(9); }
            if stats.jobs_completed != 1i64 || app.async_results_accepted != 1u64 { return fail(10); }
        }
    }
    return 0;
}

// 18. G9.11: Swapping recording B OR recording A mid-query aborts in-flight work and strictly
//     rejects any stale result packet against `source_rev` + `doc_a.source_gen` / `doc_b.source_gen`.
pub fn test_g911_bg_search_swap_recording_a_and_b_mid_query_rejects_stale() -> i32 {
    let a1 = zui_data.ReplayDocument.build_chinese_demo(1u64, 1u64, 520);
    let a2 = zui_data.ReplayDocument.build_chinese_demo(1u64, 2u64, 300);
    let b42 = zui_data.build_chinese_variant_diff_at(2u64, 1u64, 520, 42, false);
    let c108 = zui_data.build_chinese_variant_diff_at(3u64, 1u64, 520, 108, true);
    let pa1 = "/tmp/zui_g911_a1.zrec";
    let pa2 = "/tmp/zui_g911_a2.zrec";
    let pb42 = "/tmp/zui_g911_b42.zrec";
    let pc108 = "/tmp/zui_g911_c108.zrec";
    if !zui_data.save_recording_file(pa1, a1^) { return fail(1); }
    if !zui_data.save_recording_file(pa2, a2^) { return fail(2); }
    if !zui_data.save_recording_file(pb42, b42^) { return fail(3); }
    if !zui_data.save_recording_file(pc108, c108^) { return fail(4); }

    var drv = make_driver(960.0, 540.0);
    var app = core_mod.InspectorCore.new(drv~);
    let l1 = app.load_external_pair(drv~, pa1, pc108);
    if !l1.ok || app.diff_report.first_diff_step() != 108 { return fail(5); }

    app.set_search_execution_mode(core_mod.SearchExecutionMode.ForceAsync);
    app.bg_test_delay_ms = 30u64;

    bus_s: {
        let bus = core_mod.BgSearchBus.new()@bus_s;
        w_s: {
            let worker = go@w_s core_mod.bg_search_worker_loop(bus);
            app.attach_bg_search(true);
            core_mod.sync_bg_search_bus(bus, app~);

            let t0 = time.monotonic_ns();
            while atomic_load_ordered(bus.snapshots_installed^, MemoryOrder.Acquire) < 1i64 {
                if time.monotonic_ns() - t0 > 2000000000u64 {
                    core_mod.shutdown_bg_search_bus(bus, app~);
                    let _ = worker.wait();
                    return fail(6);
                }
                task.sleep_ms(1u64);
            }

            // 18a. Start query on (a1, c108), wait until worker is busy, then SWAP recording B -> b42!
            let rev_before_b = app.source_rev;
            let gen_a_before_b = app.doc_a.source_gen;
            let gen_b_before_b = app.doc_b.source_gen;
            app.set_search_query(drv~, "输入法");
            let rec_before_b = zui_data.QueryReceipt {
                root: app.query_coord.root,
                coordinator_id: app.query_coord.coordinator_id,
                query_gen: app.query_coord.current_query_gen,
                req_seq: app.query_coord.latest_req_seq,
            };
            core_mod.sync_bg_search_bus(bus, app~);
            if !wait_bg_worker_busy(bus) {
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(7);
            }

            let sw_b = app.swap_recording_b(drv~, pb42);
            if !sw_b.ok || app.diff_report.first_diff_step() != 42 {
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(8);
            }
            core_mod.sync_bg_search_bus(bus, app~);
            let matches_after_b = app.filtered_indices.len();

            // Inject late packet from pre-swap-B recording -> MUST be rejected against source_rev / doc_b_gen!
            let stale_b_pkt = core_mod.BgSearchResult {
                job_seq: 1i64,
                receipt: rec_before_b,
                source_rev: rev_before_b,
                doc_a_gen: gen_a_before_b,
                doc_b_gen: gen_b_before_b,
                submitted_ns: 0u64,
                completed_ns: 0u64,
                filter_result: zui_data.PairFilterResult {
                    rows: Vec.new(),
                    matched_indices: Vec.new(),
                    result_rev: 10u64,
                    total_scanned: 520,
                    diff_count: 0,
                    failed_count: 0,
                },
            };
            let out_b = app.apply_bg_search_result(drv~, stale_b_pkt);
            if !out_b.eq(zui_data.CompleteOutcome.DiscardedStale)
                || app.async_stale_source_discards != 1u64
                || app.filtered_indices.len() != matches_after_b
            {
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(9);
            }

            // Wait for snapshot #2 to install on worker.
            let t1 = time.monotonic_ns();
            while atomic_load_ordered(bus.snapshots_installed^, MemoryOrder.Acquire) < 2i64 {
                if time.monotonic_ns() - t1 > 2000000000u64 {
                    core_mod.shutdown_bg_search_bus(bus, app~);
                    let _ = worker.wait();
                    return fail(10);
                }
                task.sleep_ms(1u64);
            }

            // 18b. Start query on (a1, b42), wait until worker is busy, then SWAP recording A -> a2!
            let rev_before_a = app.source_rev;
            let gen_a_before_a = app.doc_a.source_gen;
            let gen_b_before_a = app.doc_b.source_gen;
            app.set_search_query(drv~, "渲染");
            let rec_before_a = zui_data.QueryReceipt {
                root: app.query_coord.root,
                coordinator_id: app.query_coord.coordinator_id,
                query_gen: app.query_coord.current_query_gen,
                req_seq: app.query_coord.latest_req_seq,
            };
            core_mod.sync_bg_search_bus(bus, app~);
            if !wait_bg_worker_busy(bus) {
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(11);
            }

            let sw_a = app.load_single_recording(drv~, pa2);
            if !sw_a.ok || app.doc_a.len() != 300 {
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(12);
            }
            core_mod.sync_bg_search_bus(bus, app~);
            let matches_after_a = app.filtered_indices.len();

            // Inject late packet from pre-swap-A recording -> MUST be rejected!
            let stale_a_pkt = core_mod.BgSearchResult {
                job_seq: 2i64,
                receipt: rec_before_a,
                source_rev: rev_before_a,
                doc_a_gen: gen_a_before_a,
                doc_b_gen: gen_b_before_a,
                submitted_ns: 0u64,
                completed_ns: 0u64,
                filter_result: zui_data.PairFilterResult {
                    rows: Vec.new(),
                    matched_indices: Vec.new(),
                    result_rev: 11u64,
                    total_scanned: 520,
                    diff_count: 0,
                    failed_count: 0,
                },
            };
            let out_a = app.apply_bg_search_result(drv~, stale_a_pkt);
            if !out_a.eq(zui_data.CompleteOutcome.DiscardedStale)
                || app.async_stale_source_discards != 2u64
                || app.filtered_indices.len() != matches_after_a
            {
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(13);
            }

            // 18c. Fresh query on new recording A (300 events) succeeds cleanly!
            app.bg_test_delay_ms = 0u64;
            app.set_search_query(drv~, "渲染");
            core_mod.sync_bg_search_bus(bus, app~);
            if !wait_bg_search_idle(bus, app~, drv~) {
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(14);
            }
            let expected_a2 = zui_data.filter_replay_pair_bilateral(
                app.doc_a^,
                app.doc_b^,
                app.diff_report^,
                app.current_pair_filter()^,
                1u64,
            );
            if app.filtered_indices.len() != expected_a2.rows.len() {
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(15);
            }

            core_mod.shutdown_bg_search_bus(bus, app~);
            let stats = worker.wait();
            if stats.snapshots_installed < 3i64 || stats.jobs_cancelled_in_flight < 2i64 {
                return fail(16);
            }
        }
    }

    let _ = fs.remove_file(pa1);
    let _ = fs.remove_file(pa2);
    let _ = fs.remove_file(pb42);
    let _ = fs.remove_file(pc108);
    return 0;
}

// 19. G9.11: Window close mid-query cancels in-flight worker immediately, joins cleanly
//     with zero hang/leak, and rejects any racing result packet after close!
pub fn test_g911_bg_search_window_close_mid_query_clean_shutdown_no_publish() -> i32 {
    var drv = make_driver(960.0, 540.0);
    var app = core_mod.InspectorCore.new(drv~);
    let before_count = app.filtered_indices.len();
    if before_count != 520 { return fail(1); }

    app.set_search_execution_mode(core_mod.SearchExecutionMode.ForceAsync);
    app.bg_test_delay_ms = 250u64;

    bus_s: {
        let bus = core_mod.BgSearchBus.new()@bus_s;
        w_s: {
            let worker = go@w_s core_mod.bg_search_worker_loop(bus);
            app.attach_bg_search(true);
            core_mod.sync_bg_search_bus(bus, app~);

            let t0 = time.monotonic_ns();
            while atomic_load_ordered(bus.snapshots_installed^, MemoryOrder.Acquire) < 1i64 {
                if time.monotonic_ns() - t0 > 2000000000u64 {
                    core_mod.shutdown_bg_search_bus(bus, app~);
                    let _ = worker.wait();
                    return fail(2);
                }
                task.sleep_ms(1u64);
            }

            app.set_search_query(drv~, "渲染");
            let in_flight_receipt = zui_data.QueryReceipt {
                root: app.query_coord.root,
                coordinator_id: app.query_coord.coordinator_id,
                query_gen: app.query_coord.current_query_gen,
                req_seq: app.query_coord.latest_req_seq,
            };
            let rev = app.source_rev;
            let ga = app.doc_a.source_gen;
            let gb = app.doc_b.source_gen;
            core_mod.sync_bg_search_bus(bus, app~);
            if !wait_bg_worker_busy(bus) {
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(3);
            }

            // Trigger window close while worker is mid-query!
            let close_t0 = time.monotonic_ns();
            core_mod.shutdown_bg_search_bus(bus, app~);
            let stats = worker.wait();
            let close_elapsed_ms = (time.monotonic_ns() - close_t0) / 1000000u64;

            // Worker MUST abort promptly (< 100ms, NOT wait out the 250ms delay) and join cleanly!
            if close_elapsed_ms >= 100u64 { return fail(4); }
            if !app.closing || stats.jobs_cancelled_in_flight < 1i64 { return fail(5); }

            // Any racing result packet arriving after close MUST NOT publish!
            let racing_pkt = core_mod.BgSearchResult {
                job_seq: 1i64,
                receipt: in_flight_receipt,
                source_rev: rev,
                doc_a_gen: ga,
                doc_b_gen: gb,
                submitted_ns: 0u64,
                completed_ns: 0u64,
                filter_result: zui_data.PairFilterResult {
                    rows: Vec.new(),
                    matched_indices: Vec.new(),
                    result_rev: 20u64,
                    total_scanned: 520,
                    diff_count: 0,
                    failed_count: 0,
                },
            };
            let out = app.apply_bg_search_result(drv~, racing_pkt);
            if !out.eq(zui_data.CompleteOutcome.DiscardedCancelled)
                || app.async_close_discards != 1u64
                || app.filtered_indices.len() != before_count
            {
                return fail(6);
            }
        }
    }
    return 0;
}

// 20. G9.11 Deterministic Barrier Test 1 (First Input, ForceAsync, Built-in Data, "渲染"):
//     Holds worker at pre-drain barrier while UI pushes InstallSnapshot(1) + RunQuery(1)
//     in one sync, then releases -> MUST complete on first try without any second keystroke!
pub fn test_g911_barrier_first_input_force_async_completes_on_first_try() -> i32 {
    var drv = make_driver(960.0, 540.0);
    var app = core_mod.InspectorCore.new(drv~);

    // Compute exact synchronous reference count for "渲染".
    app.set_search_query(drv~, "渲染");
    let expected_matches = app.filtered_indices.len();
    if expected_matches <= 0 || expected_matches >= 520 { return fail(1); }
    app.set_search_query(drv~, "");
    if app.filtered_indices.len() != 520 { return fail(2); }

    app.set_search_execution_mode(core_mod.SearchExecutionMode.ForceAsync);

    bus_s: {
        let bus = core_mod.BgSearchBus.new()@bus_s;
        bus.arm_test_barrier(1);
        w_s: {
            let worker = go@w_s core_mod.bg_search_worker_loop(bus);
            if !bus.wait_test_barrier_reached(2000u64) {
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(3);
            }

            // While worker is deterministically paused before draining cmd_chan,
            // attach bg search and submit first query "渲染" in one sync!
            app.attach_bg_search(true);
            app.set_search_query(drv~, "渲染");
            core_mod.sync_bg_search_bus(bus, app~);
            if !app.search_in_flight {
                bus.release_test_barrier();
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(4);
            }

            // Release worker -> FIFO cmd_chan guarantees InstallSnapshot(1) precedes RunQuery(1).
            bus.release_test_barrier();
            if !core_mod.wait_bg_search_idle_bounded(bus, app~, drv~, 2000u64) {
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(5);
            }

            if app.search_in_flight || app.filtered_indices.len() != expected_matches {
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(6);
            }

            core_mod.shutdown_bg_search_bus(bus, app~);
            let stats = worker.wait();
            if stats.snapshots_installed != 1i64
                || stats.jobs_started != 1i64
                || stats.jobs_completed != 1i64
                || stats.jobs_cancelled_queued != 0i64
            {
                return fail(7);
            }
        }
    }
    return 0;
}

// 21. G9.11 Deterministic Barrier Test 2 (Swap Recording + Immediate Input + Defense-in-Depth):
//     (a) Worker installs rev=R1 and freezes at post-snapshot barrier while UI swaps recording
//         to rev=R2 and immediately submits query rev=R2 -> releases -> installs R2 and runs
//         query R2 on first try with zero lost query and zero second keystroke!
//     (b) Defense-in-depth: even if RunQuery(R3) arrives in cmd_chan BEFORE InstallSnapshot(R3),
//         worker MUST preserve pending_job intact until InstallSnapshot(R3) arrives, then run it!
pub fn test_g911_barrier_swap_recording_and_immediate_input_zero_lost_query() -> i32 {
    let a1 = zui_data.ReplayDocument.build_chinese_demo(1u64, 1u64, 520);
    let b42 = zui_data.build_chinese_variant_diff_at(2u64, 1u64, 520, 42, false);
    let c108 = zui_data.build_chinese_variant_diff_at(3u64, 1u64, 520, 108, true);
    let pa1 = "/tmp/zui_g911_bar_a1.zrec";
    let pb42 = "/tmp/zui_g911_bar_b42.zrec";
    let pc108 = "/tmp/zui_g911_bar_c108.zrec";
    if !zui_data.save_recording_file(pa1, a1^) { return fail(1); }
    if !zui_data.save_recording_file(pb42, b42^) { return fail(2); }
    if !zui_data.save_recording_file(pc108, c108^) { return fail(3); }

    var drv = make_driver(960.0, 540.0);
    var app = core_mod.InspectorCore.new(drv~);
    let l1 = app.load_external_pair(drv~, pa1, pc108);
    if !l1.ok || app.diff_report.first_diff_step() != 108 { return fail(4); }

    app.set_search_execution_mode(core_mod.SearchExecutionMode.ForceAsync);

    bus_s: {
        let bus = core_mod.BgSearchBus.new()@bus_s;
        bus.arm_test_barrier(2);
        w_s: {
            let worker = go@w_s core_mod.bg_search_worker_loop(bus);
            app.attach_bg_search(true);
            core_mod.sync_bg_search_bus(bus, app~);

            // Worker installs rev=R1 and deterministically parks at barrier holding R1!
            if !bus.wait_test_barrier_reached(2000u64) {
                bus.release_test_barrier();
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(5);
            }

            // While worker holds R1 at barrier, swap B -> b42 (rev=R2) AND immediately type "渲染"!
            let sw = app.swap_recording_b(drv~, pb42);
            if !sw.ok || app.diff_report.first_diff_step() != 42 {
                bus.release_test_barrier();
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(6);
            }
            let expected_r2 = zui_data.filter_replay_pair_bilateral(
                app.doc_a^,
                app.doc_b^,
                app.diff_report^,
                zui_data.PairFilterOptions.from_bytes("渲染", false, false, false, zui_data.category_mask_all())^,
                1u64,
            );
            app.set_search_query(drv~, "渲染");
            core_mod.sync_bg_search_bus(bus, app~);
            if !app.search_in_flight {
                bus.release_test_barrier();
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(7);
            }

            // Release worker -> installs R2 and immediately runs query R2 without losing it!
            bus.release_test_barrier();
            if !core_mod.wait_bg_search_idle_bounded(bus, app~, drv~, 2000u64) {
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(8);
            }
            if app.search_in_flight || app.filtered_indices.len() != expected_r2.rows.len() {
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(9);
            }

            // Part (b) Defense-in-depth: directly inject RunQuery(R3) BEFORE InstallSnapshot(R3)
            // and prove worker keeps pending_job intact until InstallSnapshot(R3) arrives!
            let sw2 = app.swap_recording_b(drv~, pc108);
            if !sw2.ok || app.diff_report.first_diff_step() != 108 {
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(10);
            }
            let rev_r3 = app.source_rev;
            let expected_r3 = zui_data.filter_replay_pair_bilateral(
                app.doc_a^,
                app.doc_b^,
                app.diff_report^,
                zui_data.PairFilterOptions.from_bytes("输入法", false, false, false, zui_data.category_mask_all())^,
                1u64,
            );
            app.set_search_query(drv~, "输入法");
            atomic_store_ordered(bus.latest_source_rev^, rev_r3, MemoryOrder.Release);
            let job_r3 = app.take_pending_bg_job() match {
                Option.Some(j) => j,
                Option.None() => {
                    core_mod.shutdown_bg_search_bus(bus, app~);
                    let _ = worker.wait();
                    return fail(11);
                }
            };
            atomic_store_ordered(bus.latest_job_seq^, job_r3.job_seq, MemoryOrder.Release);
            let _ = bus.cmd_chan.try_send(core_mod.BgSearchCommand.RunQuery(job_r3));
            // Give worker time to wake, observe RunQuery(R3) against older snapshot R2, and park preserving it.
            task.sleep_ms(15u64);
            let mid_stats = bus.stats();
            if mid_stats.jobs_cancelled_queued != 0i64 || mid_stats.jobs_started != 1i64 {
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(12);
            }

            // Now send matching InstallSnapshot(R3) via normal sync -> preserved job R3 runs immediately!
            core_mod.sync_bg_search_bus(bus, app~);
            if !core_mod.wait_bg_search_idle_bounded(bus, app~, drv~, 2000u64) {
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(13);
            }
            if app.search_in_flight || app.filtered_indices.len() != expected_r3.rows.len() {
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(14);
            }

            core_mod.shutdown_bg_search_bus(bus, app~);
            let stats = worker.wait();
            if stats.snapshots_installed != 3i64
                || stats.jobs_started != 2i64
                || stats.jobs_completed != 2i64
                || stats.jobs_cancelled_queued != 0i64
            {
                return fail(15);
            }
        }
    }

    let _ = fs.remove_file(pa1);
    let _ = fs.remove_file(pb42);
    let _ = fs.remove_file(pc108);
    return 0;
}

// 22. G9.11 Deterministic Barrier Test 3 (Close Mid-Flight):
//     Freezes worker deterministically inside active job execution via mid-flight barrier (mode 3),
//     invokes shutdown_bg_search_bus -> MUST abort promptly with zero publish, zero hang, and intact UI!
pub fn test_g911_barrier_close_mid_flight_zero_publish_zero_hang() -> i32 {
    var drv = make_driver(960.0, 540.0);
    var app = core_mod.InspectorCore.new(drv~);
    let before_count = app.filtered_indices.len();
    if before_count != 520 { return fail(1); }

    app.set_search_execution_mode(core_mod.SearchExecutionMode.ForceAsync);

    bus_s: {
        let bus = core_mod.BgSearchBus.new()@bus_s;
        w_s: {
            let worker = go@w_s core_mod.bg_search_worker_loop(bus);
            app.attach_bg_search(true);
            core_mod.sync_bg_search_bus(bus, app~);

            let t0 = time.monotonic_ns();
            while atomic_load_ordered(bus.snapshots_installed^, MemoryOrder.Acquire) < 1i64 {
                if time.monotonic_ns() - t0 > 2000000000u64 {
                    core_mod.shutdown_bg_search_bus(bus, app~);
                    let _ = worker.wait();
                    return fail(2);
                }
                task.sleep_ms(1u64);
            }

            bus.arm_test_barrier(3);
            app.set_search_query(drv~, "渲染");
            core_mod.sync_bg_search_bus(bus, app~);

            if !bus.wait_test_barrier_reached(2000u64) {
                bus.release_test_barrier();
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(3);
            }

            // Close deterministically mid-flight without releasing the barrier!
            let close_t0 = time.monotonic_ns();
            core_mod.shutdown_bg_search_bus(bus, app~);
            let stats = worker.wait();
            let elapsed_ms = (time.monotonic_ns() - close_t0) / 1000000u64;

            if elapsed_ms >= 200u64 { return fail(4); }
            if !app.closing || app.search_in_flight { return fail(5); }
            if stats.jobs_started != 1i64
                || stats.jobs_completed != 0i64
                || stats.jobs_cancelled_in_flight != 1i64
            {
                return fail(6);
            }

            // Zero results published to result_chan and UI rows remain completely untouched!
            let leaked_res = bus.try_recv_result() match {
                Option.Some(_) => true,
                Option.None() => false,
            };
            if leaked_res || app.filtered_indices.len() != before_count {
                return fail(7);
            }
        }
    }
    return 0;
}

// 27. W1 + G9.11 Integration Test:
//     Declarative single-source controlled `only_diff` switch (`sig_only_diff`) composed with
//     `ForceAsync` BgSearchBus worker + mid-flight candidate-B recording swap (`b42` -> `c108`)
//     + keyboard Space toggle:
//     1. Mouse click on declarative controlled `"仅看差异"` switch -> `sig_only_diff == true`,
//        node `checked == true` immediately, `search_in_flight == true`, async result arrives
//        with `filtered_indices.len() == 1` and step `#42` selected.
//     2. Click `"仅看差异"` again while worker parks deterministically at barrier 3 (mid-flight),
//        then swap candidate B -> `c108` -> stale result from old recording/old `only_diff`
//        is strictly discarded, fresh async result on `c108` commits with `filtered_indices.len() == 520`.
//     3. Toggle `"仅看差异"` back ON via keyboard Space -> async search returns 1 match at `#108`
//        with `#108` selected and `only_diff` node `checked == true`; stale ticket from an earlier
//        `only_diff` query is strictly rejected; worker shuts down cleanly with zero hang/leak.
pub fn test_w1_g911_controlled_only_diff_with_async_search_and_swap() -> i32 {
    let a = zui_data.ReplayDocument.build_chinese_demo(1u64, 1u64, 520);
    let b42 = zui_data.build_chinese_variant_diff_at(2u64, 1u64, 520, 42, false);
    let c108 = zui_data.build_chinese_variant_diff_at(3u64, 1u64, 520, 108, true);
    let pa = "/tmp/zui_w1_g911_baseline_a.zrec";
    let pb42 = "/tmp/zui_w1_g911_candidate_b_diff42.zrec";
    let pc108 = "/tmp/zui_w1_g911_candidate_c_diff108.zrec";
    if !zui_data.save_recording_file(pa, a^) { return fail(1); }
    if !zui_data.save_recording_file(pb42, b42^) { return fail(2); }
    if !zui_data.save_recording_file(pc108, c108^) { return fail(3); }

    var drv = make_driver(960.0, 540.0);
    var app = core_mod.InspectorCore.new(drv~);
    let l1 = app.load_external_pair(drv~, pa, pb42);
    if !l1.ok || app.diff_report.first_diff_step() != 42 { return fail(4); }
    let _ = app.render_frame_bundle(drv~, "");

    let oidx = app.tree.find_index_by_node_id(app.only_diff_el.node_id);
    if oidx < 0 { return fail(5); }
    if app.is_only_diff() || app.tree.nodes.as_slice()[oidx].checked || app.filtered_indices.len() != 520 {
        return fail(6);
    }

    app.set_search_execution_mode(core_mod.SearchExecutionMode.ForceAsync);

    bus_s: {
        let bus = core_mod.BgSearchBus.new()@bus_s;
        w_s: {
            let worker = go@w_s core_mod.bg_search_worker_loop(bus);
            app.attach_bg_search(true);
            core_mod.sync_bg_search_bus(bus, app~);

            let t0 = time.monotonic_ns();
            while atomic_load_ordered(bus.snapshots_installed^, MemoryOrder.Acquire) < 1i64 {
                if time.monotonic_ns() - t0 > 2000000000u64 {
                    core_mod.shutdown_bg_search_bus(bus, app~);
                    let _ = worker.wait();
                    return fail(7);
                }
                task.sleep_ms(1u64);
            }

            // 1. Click declarative controlled "仅看差异" switch via handle_pointer_event (Down + Up).
            let orect = app.tree.nodes.as_slice()[oidx].rect;
            let opt = zui_abi.PointF.new(orect.x + orect.w * 0.5, orect.y + orect.h * 0.5);
            let rev1 = drv.env.rev;
            let _ = app.handle_pointer_event(
                drv~,
                zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Down, opt, rev1, 1u64, 1000u64, 1u32),
            );
            let r_up1 = app.handle_pointer_event(
                drv~,
                zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Up, opt, rev1, 1u64, 2000u64, 0u32),
            );
            if !r_up1.handled || r_up1.activated_action_id != core_mod.act_toggle_only_diff() {
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(8);
            }
            if !app.is_only_diff()
                || !app.only_diff
                || !app.tree.nodes.as_slice()[oidx].checked
                || !app.search_in_flight
            {
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(9);
            }

            core_mod.sync_bg_search_bus(bus, app~);
            if !core_mod.wait_bg_search_idle_bounded(bus, app~, drv~, 2000u64) {
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(10);
            }
            if app.search_in_flight
                || app.filtered_indices.len() != 1
                || app.filtered_indices.as_slice()[0] != 42
                || app.selected_step != 42
                || !app.is_only_diff()
                || !app.tree.nodes.as_slice()[oidx].checked
                || app.async_results_accepted != 1u64
            {
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(11);
            }

            // 2. Immediately click "仅看差异" again (OFF) while worker deterministically parks mid-flight
            //    at barrier 3, THEN swap candidate B -> candidate_c_diff108 while async query is in flight!
            bus.arm_test_barrier(3);
            let rev_before_swap = app.source_rev;
            let gen_a_before_swap = app.doc_a.source_gen;
            let gen_b_before_swap = app.doc_b.source_gen;
            let _ = app.handle_pointer_event(
                drv~,
                zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Down, opt, rev1, 1u64, 3000u64, 1u32),
            );
            let r_up2 = app.handle_pointer_event(
                drv~,
                zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Up, opt, rev1, 1u64, 4000u64, 0u32),
            );
            if !r_up2.handled
                || r_up2.activated_action_id != core_mod.act_toggle_only_diff()
                || app.is_only_diff()
                || app.tree.nodes.as_slice()[oidx].checked
                || !app.search_in_flight
            {
                bus.release_test_barrier();
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(12);
            }
            let rec_before_swap = zui_data.QueryReceipt {
                root: app.query_coord.root,
                coordinator_id: app.query_coord.coordinator_id,
                query_gen: app.query_coord.current_query_gen,
                req_seq: app.query_coord.latest_req_seq,
            };

            core_mod.sync_bg_search_bus(bus, app~);
            if !bus.wait_test_barrier_reached(2000u64) {
                bus.release_test_barrier();
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(13);
            }

            // Swap candidate B -> c108 while the previous only_diff query is mid-flight on b42!
            let sw = app.swap_recording_b(drv~, pc108);
            if !sw.ok || app.diff_report.first_diff_step() != 108 {
                bus.release_test_barrier();
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(14);
            }
            // Request a fresh async filter on c108 with only_diff == false and sync bus
            // (bumps latest_source_rev -> immediately aborts mid-flight b42 job and installs c108 snapshot!).
            app.request_filter_update(drv~);
            core_mod.sync_bg_search_bus(bus, app~);

            // Inject late racing result from pre-swap b42 / old only_diff -> MUST be strictly discarded!
            let stale_swap_pkt = core_mod.BgSearchResult {
                job_seq: 2i64,
                receipt: rec_before_swap,
                source_rev: rev_before_swap,
                doc_a_gen: gen_a_before_swap,
                doc_b_gen: gen_b_before_swap,
                submitted_ns: 0u64,
                completed_ns: 0u64,
                filter_result: zui_data.PairFilterResult {
                    rows: Vec.new(),
                    matched_indices: Vec.new(),
                    result_rev: 99u64,
                    total_scanned: 520,
                    diff_count: 1,
                    failed_count: 0,
                },
            };
            let stale_out = app.apply_bg_search_result(drv~, stale_swap_pkt);
            if !stale_out.eq(zui_data.CompleteOutcome.DiscardedStale)
                || app.async_stale_source_discards != 1u64
            {
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(15);
            }

            if !core_mod.wait_bg_search_idle_bounded(bus, app~, drv~, 2000u64) {
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(16);
            }
            if app.search_in_flight
                || app.is_only_diff()
                || app.tree.nodes.as_slice()[oidx].checked
                || app.filtered_indices.len() != 520
                || app.async_results_accepted != 2u64
            {
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(17);
            }

            // 3. Toggle "仅看差异" back ON via keyboard Space -> async search on c108 returns 1 match at #108!
            let rec_c108_off = zui_data.QueryReceipt {
                root: app.query_coord.root,
                coordinator_id: app.query_coord.coordinator_id,
                query_gen: app.query_coord.current_query_gen,
                req_seq: app.query_coord.latest_req_seq,
            };
            let _ = app.focus.focus_node(app.tree~, app.only_diff_el.node_id);
            let space_key = zui_abi.KeyEvent {
                intent: zui_abi.KeyIntent.Space,
                physical_key: 65u32,
                pressed: true,
                repeat: false,
                modifiers: zui_abi.Modifiers.none(),
                timestamp_ns: 5000u64,
            };
            let kb = app.handle_key_and_text(drv~, space_key, 32u64, " ");
            if !kb.handled
                || kb.activated_action_id != core_mod.act_toggle_only_diff()
                || !app.is_only_diff()
                || !app.tree.nodes.as_slice()[oidx].checked
                || !app.search_in_flight
            {
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(18);
            }

            // Also verify Gate 3: a stale result on the SAME c108 source_rev but older only_diff=false ticket
            // is strictly discarded and never clobbers the pending only_diff=true search!
            let stale_toggle_pkt = core_mod.BgSearchResult {
                job_seq: 3i64,
                receipt: rec_c108_off,
                source_rev: app.source_rev,
                doc_a_gen: app.doc_a.source_gen,
                doc_b_gen: app.doc_b.source_gen,
                submitted_ns: 0u64,
                completed_ns: 0u64,
                filter_result: zui_data.PairFilterResult {
                    rows: Vec.new(),
                    matched_indices: Vec.new(),
                    result_rev: 100u64,
                    total_scanned: 520,
                    diff_count: 1,
                    failed_count: 0,
                },
            };
            let stale_toggle_out = app.apply_bg_search_result(drv~, stale_toggle_pkt);
            if !stale_toggle_out.eq(zui_data.CompleteOutcome.DiscardedStale)
                || app.async_stale_query_discards != 1u64
                || !app.search_in_flight
            {
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(19);
            }

            core_mod.sync_bg_search_bus(bus, app~);
            if !core_mod.wait_bg_search_idle_bounded(bus, app~, drv~, 2000u64) {
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(20);
            }
            if app.search_in_flight
                || app.filtered_indices.len() != 1
                || app.filtered_indices.as_slice()[0] != 108
                || app.selected_step != 108
                || !app.is_only_diff()
                || !app.tree.nodes.as_slice()[oidx].checked
                || app.async_results_accepted != 3u64
            {
                core_mod.shutdown_bg_search_bus(bus, app~);
                let _ = worker.wait();
                return fail(21);
            }

            // 4. Clean shutdown of BgSearchBus + worker thread.
            core_mod.shutdown_bg_search_bus(bus, app~);
            let stats = worker.wait();
            if stats.snapshots_installed < 2i64 || stats.jobs_cancelled_in_flight < 1i64 {
                return fail(22);
            }
        }
    }

    let _ = fs.remove_file(pa);
    let _ = fs.remove_file(pb42);
    let _ = fs.remove_file(pc108);
    return 0;
}

// 28. W1 Automatic Incremental Dirty-Signal Sync in InspectorCore:
//     Verifies mutating `sig_dark_theme` or `sig_only_diff` uses `ReactiveGraph`'s automatic dirty log
//     (`used_incremental_dirty_path == true`, `dirty_signals_count == 1`, `bindings_scanned == 1 < total_registered_bindings`),
//     propagates label/checked/theme accurately with 0 full layouts on theme flip, and returns 0 scanned when idle!
pub fn test_w1_inspector_incremental_dirty_signal_sync_theme_and_only_diff() -> i32 {
    var drv = make_driver(960.0, 540.0);
    var app = core_mod.InspectorCore.new(drv~);
    let _ = app.render_frame_bundle(drv~, "");

    let total_bindings = app.tree.active_binding_count();
    if total_bindings < 2 { return fail(1); }

    let tidx = app.tree.find_index_by_node_id(app.theme_btn_el.node_id);
    let oidx = app.tree.find_index_by_node_id(app.only_diff_el.node_id);
    if tidx < 0 || oidx < 0 { return fail(2); }

    let layouts0 = app.layout_runs;

    // 1. Toggle theme via real action -> incremental dirty path scans ONLY 1 binding (< total_bindings)!
    let theme_binding = app.tree.nodes.as_slice()[tidx].binding;
    let act_t = app.router.dispatch_control_activation(
        app.tree^,
        app.focus^,
        app.theme_btn_el.node_id,
        theme_binding,
        zui_controls.ActionSource.Pointer,
    );
    let r_t = app.apply_dispatched_action(drv~, act_t, 100u64);
    if !r_t.handled || app.is_dark_theme() { return fail(3); }
    if !app.last_sync_used_incremental
        || app.last_sync_dirty_signals != 1
        || app.last_sync_buckets_scanned != 1
        || app.last_sync_bindings_scanned != 1
        || app.last_sync_bindings_scanned >= app.last_sync_total_bindings
    {
        return fail(4);
    }
    if !bytes_eq(app.tree.nodes.as_slice()[tidx].text.as_slice(), "切换深色") { return fail(5); }

    // Frame render right after action: graph cursor already caught up -> 0 bindings scanned & 0 extra layouts!
    app.sync_ui_if_needed(drv~);
    if !app.last_sync_used_incremental
        || app.last_sync_dirty_signals != 0
        || app.last_sync_bindings_scanned != 0
        || app.layout_runs != layouts0
    {
        return fail(6);
    }

    // 2. Toggle controlled `only_diff` via real action -> incremental dirty path scans ONLY 1 binding!
    let od_binding = app.tree.nodes.as_slice()[oidx].binding;
    let act_od = app.router.dispatch_control_activation(
        app.tree^,
        app.focus^,
        app.only_diff_el.node_id,
        od_binding,
        zui_controls.ActionSource.Pointer,
    );
    let r_od = app.apply_dispatched_action(drv~, act_od, 200u64);
    if !r_od.handled || !app.is_only_diff() || !app.tree.nodes.as_slice()[oidx].checked { return fail(7); }
    if !app.last_sync_used_incremental
        || app.last_sync_dirty_signals != 1
        || app.last_sync_buckets_scanned != 1
        || app.last_sync_bindings_scanned != 1
        || app.last_sync_bindings_scanned >= app.last_sync_total_bindings
    {
        return fail(8);
    }

    // Flush Step 2's filter layout frame cleanly before Step 3 direct signal mutation.
    app.sync_ui_if_needed(drv~);

    // 3. Direct signal mutation on `sig_dark_theme` (no action wrapper) + `sync_ui_if_needed`:
    //    automatically picked up by `ReactiveGraph`'s dirty log with strictly 1 dirty signal & 1 binding scanned!
    let _ = app.graph.set_bool(app.sig_dark_theme, true);
    app.sync_ui_if_needed(drv~);
    if !app.is_dark_theme()
        || !bytes_eq(app.tree.nodes.as_slice()[tidx].text.as_slice(), "切换浅色")
        || !app.last_sync_used_incremental
        || app.last_sync_dirty_signals != 1
        || app.last_sync_buckets_scanned != 1
        || app.last_sync_bindings_scanned != 1
        || app.last_sync_bindings_scanned >= app.last_sync_total_bindings
    {
        return fail(9);
    }

    // 4. Subsequent idle `sync_ui_if_needed` -> 0 bindings scanned!
    app.sync_ui_if_needed(drv~);
    if !app.last_sync_used_incremental || app.last_sync_bindings_scanned != 0 || app.last_sync_buckets_scanned != 0 {
        return fail(10);
    }
    return 0;
}

fn count_bright_pixels_in_band(
    surf: zui_2d.SoftwareSurface^,
    x0: i64,
    y0: i64,
    x1: i64,
    y1: i64,
) -> i64 {
    let sx0 = zui_abi.i64_clamp(x0, 0, surf.width);
    let sy0 = zui_abi.i64_clamp(y0, 0, surf.height);
    let sx1 = zui_abi.i64_clamp(x1, sx0, surf.width);
    let sy1 = zui_abi.i64_clamp(y1, sy0, surf.height);
    var count: i64 = 0;
    var y = sy0;
    while y < sy1 {
        var x = sx0;
        while x < sx1 {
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

struct InspectorHidpiSample {
    ok: bool,
    top_bright: i64,
    timeline_bright: i64,
    mask_count: i64,
    cache_entries: i64,
}

fn render_inspector_hidpi_sample(scale: f64) -> InspectorHidpiSample {
    var drv = zui_host.HostDriver.new_headless(1u64, 800.0, 480.0, scale);
    var app = core_mod.InspectorCore.new_with_fonts(drv~, zui_text.FontRegistry.with_default_linux_fonts());
    var loaded = app.load_external_pair(
        drv~,
        "examples/recordings/baseline_a.zrec",
        "examples/recordings/candidate_c_diff108.zrec",
    );
    if !loaded.ok {
        loaded = app.load_external_pair(
            drv~,
            "../../examples/recordings/baseline_a.zrec",
            "../../examples/recordings/candidate_c_diff108.zrec",
        );
    }
    if !loaded.ok {
        return InspectorHidpiSample { ok: false, top_bright: 0, timeline_bright: 0, mask_count: 0, cache_entries: 0 };
    }
    let bundle = app.render_frame_bundle(drv~, "");
    let exp_w = zui_abi.snap_edge(800.0, scale);
    let exp_h = zui_abi.snap_edge(480.0, scale);
    if bundle.surface.width != exp_w || bundle.surface.height != exp_h {
        return InspectorHidpiSample { ok: false, top_bright: 0, timeline_bright: 0, mask_count: 0, cache_entries: 0 };
    }

    let top_h = i64(zui_abi.f64_floor(110.0 * scale));
    let top_bright = count_bright_pixels_in_band(bundle.surface^, 0, 0, bundle.surface.width, top_h);

    let tl = app.timeline.viewport;
    let tl_x0 = zui_abi.snap_edge(tl.x, scale);
    let tl_y0 = zui_abi.snap_edge(tl.y, scale);
    let tl_x1 = zui_abi.snap_edge(tl.right(), scale);
    let tl_y1 = zui_abi.snap_edge(tl.bottom(), scale);
    let tl_bright = count_bright_pixels_in_band(bundle.surface^, tl_x0, tl_y0, tl_x1, tl_y1);

    return InspectorHidpiSample {
        ok: true,
        top_bright: top_bright,
        timeline_bright: tl_bright,
        mask_count: bundle.metrics.mask_count,
        cache_entries: app.raster_cache.len(),
    };
}

// 29. (R15 HiDPI Shared Glyph Preparation):
// Reproduces and guards against GPT-6 Round-14 HiDPI missing-text counterexample at 100%/125%/200%:
//   - Bright text pixels (R,G,B > 160) MUST be > 0 in BOTH top header/controls band ([0..floor(110*scale)))
//     AND scaled timeline viewport (ticks + Chinese track labels) at ALL THREE scales (1.0, 1.25, 2.0).
//   - Rendered bright text pixel area MUST grow strictly monotonically with DPI:
//     bright_px(2.0) > bright_px(1.25) > bright_px(1.0) in both bands (proving real physical-size rasterization!).
pub fn test_hidpi_shared_glyph_preparation_100_125_200() -> i32 {
    let s100 = render_inspector_hidpi_sample(1.0);
    if !s100.ok || s100.mask_count <= 0 || s100.cache_entries <= 0 { return fail(1); }
    if s100.top_bright <= 0 || s100.timeline_bright <= 0 { return fail(2); }

    let s125 = render_inspector_hidpi_sample(1.25);
    if !s125.ok || s125.mask_count <= 0 || s125.cache_entries <= 0 { return fail(3); }
    if s125.top_bright <= 0 || s125.timeline_bright <= 0 { return fail(4); }

    let s200 = render_inspector_hidpi_sample(2.0);
    if !s200.ok || s200.mask_count <= 0 || s200.cache_entries <= 0 { return fail(5); }
    if s200.top_bright <= 0 || s200.timeline_bright <= 0 { return fail(6); }

    // Monotonic physical scaling in BOTH top controls AND timeline ticks/Chinese labels!
    if s125.top_bright <= s100.top_bright { return fail(7); }
    if s200.top_bright <= s125.top_bright { return fail(8); }
    if s125.timeline_bright <= s100.timeline_bright { return fail(9); }
    if s200.timeline_bright <= s125.timeline_bright { return fail(10); }
    return 0;
}


