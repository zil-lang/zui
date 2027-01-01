// Verification test suite for `apps/inspector_win32` (Windows Dual-Host Consumer of shared `zui_inspector_core`).

import std.string;
import zui_abi;
import zui_2d;
import zui_gfx;
import zui_host;
import zui_data;
import zui_controls;
import zui_timeline;
import zui_inspector_core;
import zui_platform_win32 as win32;
import main as app;

// Test 1: Full end-to-end Win32 dual-host verification summary passes every invariant on shared `zui_inspector_core`.
pub fn test_win32_dual_host_full_pipeline() -> i32 {
    let s = app.run_win32_dual_host_verification();
    if s.error_code != 0 { return s.error_code; }
    if s.event_count != 520 { return 101; }
    if s.first_diff_step != 42 { return 102; }
    if s.selected_step != 42 { return 112; }
    if s.tree_rebuilds != 1u64 { return 113; }
    if s.diff_filter_matches <= 0 { return 103; }
    if s.dib_125_checksum == 0u64 || s.dib_150_checksum == 0u64 { return 104; }
    if s.dib_150_bi_height >= 0 { return 105; }
    if !s.sw_stale_frame_rejected { return 114; }
    if !s.tsf_nolayout_verified { return 106; }
    if s.uia_node_count < 8 || !s.uia_invoke_accepted || !s.uia_stale_rejected { return 107; }
    if !s.popup_flipped_inside_work_area { return 108; }
    if !s.async_clipboard_roundtrip_ok { return 109; }
    if s.d3d12_standalone_passes <= 0
        || s.d3d12_borrowed_hud_passes <= 0
        || !s.d3d12_stale_pre_detach_rejected
        || !s.d3d12_late_ticket_retired
        || !s.d3d12_device_removed_recovered {
        return 110;
    }
    if s.glyph_count < 20 || s.mask_count < 10 { return 111; }
    return 0;
}

// Test 2: Per-Monitor V2 DPI 125% -> 150% DIB top-down BGRA parity & persistent tree (1 rebuild) on `InspectorCore`.
pub fn test_win32_dpi_transition_and_dib_packet() -> i32 {
    var host = win32.Win32Host.new(1u64, 480.0, 280.0, 120u32);
    if host.dpi.scale_factor() != 1.25 { return 1; }

    var core = zui_inspector_core.InspectorCore.new(host.driver~);
    core.set_search_query(host.driver~, "差异");

    let c1 = host.capture_present_candidate();
    let b1 = core.render_frame_bundle(host.driver~, "");
    let r1 = host.present_frame_checked(c1, b1.surface^);
    if !r1.0.is_accepted() { return 2; }
    let p1 = r1.1 match {
        Option.Some(p) => p,
        Option.None() => { return 2; }
    };
    if p1.header.bi_height != (0 - i32(b1.surface.height)) || p1.checksum != b1.metrics.checksum_u64 || p1.checksum == 0u64 {
        return 3;
    }

    // Transition to 150% DPI (144) — persistent ControlTree MUST NOT rebuild!
    host.on_dpi_changed(144u32, 480.0, 280.0);
    if host.dpi.scale_factor() != 1.5 { return 4; }
    core.mark_layout_dirty(host.driver~);
    // Stale 125% surface MUST be rejected after WM_DPICHANGED to 150%!
    host.present_frame(b1.surface^) match {
        Option.None() => {}
        Option.Some(_) => { return 8; }
    };
    if host.frames_presented != 1 { return 9; }

    let b2 = core.render_frame_bundle(host.driver~, "");
    let p2 = host.present_frame(b2.surface^) match {
        Option.Some(p) => p,
        Option.None() => { return 5; }
    };
    if p2.header.bi_height != (0 - i32(b2.surface.height))
        || p2.checksum != b2.metrics.checksum_u64
        || p2.bgra_bytes.len() != b2.surface.width * b2.surface.height * 4 {
        return 5;
    }
    if host.frames_presented != 2 { return 6; }
    if core.tree_rebuilds != 1u64 { return 7; }
    return 0;
}

// Test 3: TSF UTF-16 ACP Chinese IME lock, surrogate-safe offset, and TS_E_NOLAYOUT preserving query.
pub fn test_tsf_chinese_ime_and_surface_detach_preservation() -> i32 {
    var host = win32.Win32Host.new(2u64, 960.0, 540.0, 144u32);
    let binding = zui_abi.BindingId.new(host.driver.root, 3u32, 1u64, 1u64);
    let sid = host.driver.mint_text_session_id(3u32);
    // Test surrogate pair + Chinese: "A😀中" -> UTF-16 [0..1]='A', [1..3]='😀', [3..4]='中'
    var ts = zui_host.TextSession.open(sid, binding, "A😀中", 1u64, false);
    ts.update_caret_geometry(zui_abi.RectF.new(40.0, 16.0, 1.5, 18.0), host.driver.env.rev);
    var tsf = win32.TsfTextStoreAdapter.new(sid, zui_abi.PointF.new(200.0, 100.0), 1.5);

    if tsf.request_lock(true, false) != win32.ts_s_ok() { return 1; }
    // Replace '中' (UTF-16 ACP [3..4]) with "差异"
    if tsf.set_text_acp(ts~, 3, 4, "差异") != win32.ts_s_ok() { return 2; }
    // Select "差异" (UTF-16 ACP [3..5] -> UTF-8 bytes [5..11])
    if tsf.set_selection_acp(ts~, 3, 5) != win32.ts_s_ok() { return 3; }
    if ts.sel_anchor_byte != 5 || ts.sel_active_byte != 11 { return 4; }

    // Surface detach -> TS_E_NOLAYOUT while committed text & selection survive intact!
    host.driver.detach_surface();
    ts.on_surface_detached();
    let ext = tsf.get_text_ext(ts^, host.driver.env.rev);
    if ext.0 != win32.ts_e_nolayout() { return 5; }
    if ts.committed_bytes().len() != 11 || ts.sel_anchor_byte != 5 || ts.sel_active_byte != 11 { return 6; }
    tsf.release_lock();
    return 0;
}

// Test 4: UIA sync from shared `core.a11y_tree`, "定位首差" invoke (step 42, action 1005), and stale BindingId rejection.
pub fn test_uia_sync_jump_first_diff_and_stale_rejection() -> i32 {
    var host = win32.Win32Host.new(3u64, 480.0, 280.0, 120u32);
    var core = zui_inspector_core.InspectorCore.new(host.driver~);

    let _ = core.focus.focus_node(core.tree~, core.locate_diff_el.node_id);
    let _ = zui_controls.sync_semantics(core.tree^, core.a11y_tree~);

    var uia = win32.UiaBridge.new(host.driver.root);
    uia.sync_from_semantics(core.a11y_tree^);
    if uia.focus_events_raised != 1 { return 2; }

    let acc = uia.invoke_node(core.a11y_tree^, core.locate_diff_el.node_id, core.locate_diff_el.binding) match {
        zui_host.SemanticsActionOutcome.Accepted => true,
        _ => false,
    };
    if !acc { return 3; }

    let req = zui_host.SemanticsActionRequest {
        root: host.driver.root,
        tree_gen: core.a11y_tree.tree_gen,
        node_id: core.locate_diff_el.node_id,
        binding: core.locate_diff_el.binding,
        action_bit: zui_host.act_click(),
        item_key: zui_abi.ItemKey.invalid(),
    };
    let res = core.handle_semantics_action(host.driver~, req, 500u64);
    if !res.handled || res.activated_action_id != 1005u32 || core.selected_step != 42 { return 5; }

    // Rebind button -> old BindingId MUST be rejected after re-sync!
    let old_b = core.locate_diff_el.binding;
    let _ = core.tree.rebind_node(core.locate_diff_el.node_id);
    let _ = zui_controls.sync_semantics(core.tree^, core.a11y_tree~);
    uia.sync_from_semantics(core.a11y_tree^);

    let rej = uia.invoke_node(core.a11y_tree^, core.locate_diff_el.node_id, old_b) match {
        zui_host.SemanticsActionOutcome.RejectedRevokedNode => true,
        _ => false,
    };
    if !rej { return 4; }
    return 0;
}

// Test 5: GM #1 Win32 popup flip/slide, GM #2 async "复制位置" clipboard pump, and D3D12 dual-mode + device removed.
pub fn test_win32_popup_clipboard_and_d3d12_dual_mode() -> i32 {
    var host = win32.Win32Host.new(4u64, 960.0, 540.0, 144u32);

    // GM #1 popup near monitor bottom-right flips above anchor & slides inside work area
    let anchor = zui_abi.PopupAnchor.below(zui_abi.RectF.new(820.0, 480.0, 110.0, 32.0));
    let placed = win32.resolve_win32_popup(
        anchor,
        zui_abi.SizeF.new(260.0, 140.0),
        zui_abi.PointF.new(600.0, 320.0),
        zui_abi.RectI.new(0, 0, 1920, 1040),
        1.5,
    );
    if placed.screen_rect_px.bottom() > 1040 || placed.screen_rect_px.right() > 1920 { return 1; }

    // GM #2 async clipboard write + read
    let tok = host.driver.mint_gesture_token(77u64);
    let _ = host.driver.services.submit_request(zui_host.ServiceKind.ClipboardWriteText, tok, 1u64, 2u32, 1u64, "step#42");
    if host.pump_clipboard_requests() != 1 { return 2; }
    let rd = host.driver.services.submit_request(zui_host.ServiceKind.ClipboardReadText, tok, 1u64, 2u32, 1u64, "");
    if host.pump_clipboard_requests() != 1 { return 3; }
    let got_clip = host.driver.services.read_fulfilled_bytes(rd.ticket) match {
        Option.Some(s) => string.byte_len(s^) == 7,
        Option.None() => false,
    };
    if !got_clip { return 4; }

    // D3D12 Borrowed CommandList HUD with TimelineView + DXGI_ERROR_DEVICE_REMOVED
    let doc = zui_data.ReplayDocument.build_chinese_demo(1u64, 1u64, 40);
    var tl = zui_timeline.TimelineView.from_replay_document(doc^, zui_abi.RectF.new(0.0, 0.0, 960.0, 140.0));
    var hud_dl = zui_2d.DrawList.new();
    let _ = tl.record_draw_list(hud_dl~);
    let no_up: Vec<zui_gfx.PendingAtlasUpload> = Vec.new();

    var d3d = win32.D3D12Backend.new_borrowed_hud(10u64, host.driver.surface);
    let opts = zui_gfx.PrepareOptions.borrowed_hud(
        host.driver.root,
        host.driver.surface,
        d3d.device_state.device,
        zui_abi.RectF.new(0.0, 0.0, 960.0, 540.0),
        1.5,
    );
    let prep = zui_gfx.prepare_frame(hud_dl^, no_up.as_slice(), opts);
    if !zui_timeline.verify_borrowed_hud_preserves_scene(prep^) { return 5; }
    if !d3d.encode_prepared(prep^) { return 6; }

    d3d.on_dxgi_device_removed();
    if d3d.device_removed_count != 1 || d3d.root_signature_bound { return 7; }
    return 0;
}

// Test 6: Canonical Action ID parity between `apps/inspector_win32` and shared `zui_inspector_core`.
pub fn test_shared_action_id_parity_with_inspector_core() -> i32 {
    if app.act_search_submit() != 1001u32 || app.act_search_submit() != zui_inspector_core.act_search_submit() {
        return 1;
    }
    if app.act_toggle_only_diff() != 1003u32 || app.act_toggle_only_diff() != zui_inspector_core.act_toggle_only_diff() {
        return 2;
    }
    if app.act_locate_first_diff() != 1005u32 || app.act_locate_first_diff() != zui_inspector_core.act_locate_first_diff() {
        return 3;
    }
    if app.act_jump_first_diff() != 1005u32 || app.act_jump_first_diff() != zui_inspector_core.act_locate_first_diff() {
        return 4;
    }
    if app.act_copy_location() != 1006u32 || app.act_copy_location() != zui_inspector_core.act_copy_location() {
        return 5;
    }
    if app.act_select_event() != 1009u32 || app.act_select_event() != zui_inspector_core.act_select_event() {
        return 6;
    }
    return 0;
}

// Test 7: Standalone Win32 window entrypoint (`--live-window`) is cleanly separated from `--verify-protocol`.
pub fn test_win32_standalone_window_entry_separated_from_protocol_verification() -> i32 {
    // 1. `--b` without `--a` is rejected explicitly with error code 4.
    if app.run_win32_standalone_window(640.0, 360.0, "", "candidate.zrec") != 4 {
        return 1;
    }
    // 2. Invalid viewport dimensions (< 64x48) are rejected with error code 3.
    if app.run_win32_standalone_window(32.0, 24.0, "", "") != 3 {
        return 2;
    }
    // 3. Honest live-window runtime availability contract on non-Windows Linux hosts.
    let probe = win32.Win32StandaloneWindowHost.probe_runtime_availability();
    if probe.available || !probe.status.eq(win32.Win32OsWindowStatus.NotAvailableOnNonWindowsHost) {
        return 3;
    }
    if win32.Win32StandaloneWindowHost.live_window_runtime_available() {
        return 3;
    }
    let win_fonts = win32.create_win32_font_registry();
    if win_fonts.face_count() < 1 {
        return 10;
    }
    let bad_spec = win32.Win32StandaloneWindowSpec.desktop_default(32.0, 24.0);
    if bad_spec.is_valid() { return 4; }
    let ok_spec = win32.Win32StandaloneWindowSpec.desktop_default(640.0, 360.0);
    if !ok_spec.is_valid() { return 5; }
    win32.Win32StandaloneWindowHost.try_open(1u64, ok_spec) match {
        .ok(_) => { return 6; }
        .err(e) => {
            e match {
                win32.Win32WindowOpenError.UnsupportedNonWindowsHost => {}
                _ => { return 7; }
            };
        }
    };
    // 4. Valid standalone window request on non-Windows Linux prints honest diagnostic and returns clean 0
    //    without faking a live HWND or running the heavy protocol verification suite (covered by Test 1).
    if app.run_win32_standalone_window(480.0, 280.0, "", "") != 0 {
        return 8;
    }
    // 5. Nonexistent `--a` recording path fails explicitly without falling back to protocol verification.
    if app.run_win32_standalone_window(480.0, 280.0, "/nonexistent/zui_win32_missing_a.zrec", "") == 0 {
        return 9;
    }
    return 0;
}


