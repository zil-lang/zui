// Protocol & integration tests for zui_platform_win32 (compiled & run natively on Linux;
// real HWND/StretchDIBits/TSF/UIA/D3D12 OS verification requires a Windows x64 host).

import std.string;
import zui_abi;
import zui_text;
import zui_2d;
import zui_gfx;
import zui_host;
import lib as win32;

pub fn test_win32_fractional_dpi_dib_and_popup_overflow() -> i32 {
    // 120 DPI = 1.25x, 144 DPI = 1.5x
    var host = win32.Win32Host.new(1u64, 400.0, 300.0, 120u32);
    if host.dpi.scale_factor() != 1.25 { return 1; }
    host.on_dpi_changed(144u32, 100.0, 50.0);
    if host.dpi.scale_factor() != 1.5 { return 2; }

    // Render with zui_2d and package top-down BGRA DIB packet matching 100x50 @ 1.5x = 150x75 px.
    var dl = zui_2d.DrawList.new();
    dl.fill_rect(
        zui_abi.RectF.new(0.0, 0.0, 100.0, 50.0),
        zui_abi.CornerRadiiF.zero(),
        zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(40u8, 120u8, 220u8)),
    );
    var surf = zui_2d.SoftwareSurface.new(150, 75, 1.5, host.driver.surface);
    surf.rasterize(dl^);
    let pkt = host.present_frame(surf^) match {
        Option.Some(p) => p,
        Option.None() => { return 3; }
    };
    // Top-down DIB must have negative bi_height and valid BGRA byte length (150 * 75 * 4).
    if pkt.header.bi_height != -75 || pkt.bgra_bytes.len() != 45000 { return 3; }
    if !pkt.surface_id.eq(host.driver.surface) || host.frames_presented != 1 { return 6; }

    // GM Rule #1: Parent-relative PopupAnchor converted to monitor screen coords ONLY inside Win32 adapter,
    // flipping above anchor when near bottom of monitor work area.
    let anchor = zui_abi.PopupAnchor.below(zui_abi.RectF.new(10.0, 260.0, 80.0, 24.0));
    let placed = win32.resolve_win32_popup(
        anchor,
        zui_abi.SizeF.new(160.0, 100.0),
        zui_abi.PointF.new(100.0, 700.0),
        zui_abi.RectI.new(0, 0, 1920, 1040),
        1.0,
    );
    if placed.screen_rect_px.bottom() > 1040 { return 4; }
    if placed.screen_rect_px.y >= 960 { return 5; }
    return 0;
}

pub fn test_tsf_lock_utf16_acp_and_surface_detach_nolayout() -> i32 {
    var host = win32.Win32Host.new(1u64, 800.0, 600.0, 120u32);
    let binding = zui_abi.BindingId.new(host.driver.root, 7u32, 1u64, 1u64);
    let sess = host.driver.mint_text_session_id(7u32);
    var ts = zui_host.TextSession.open(sess, binding, "A😀中", 1u64, false);
    ts.update_caret_geometry(zui_abi.RectF.new(20.0, 30.0, 2.0, 18.0), host.driver.env.rev);

    var tsf = win32.TsfTextStoreAdapter.new(sess, zui_abi.PointF.new(100.0, 50.0), 1.25);

    // Without lock -> TS_E_NOLOCK
    if tsf.set_selection_acp(ts~, 0, 3) != win32.ts_e_nolock() { return 1; }

    // Acquire write lock; nested re-entrant lock returns TS_S_ASYNC without re-entering!
    if tsf.request_lock(true, false) != win32.ts_s_ok() { return 2; }
    if tsf.request_lock(true, true) != win32.ts_s_async() { return 3; }

    // UTF-16 ACP offset 3 in "A😀中" selects immediately after emoji (UTF-8 byte 5)!
    if tsf.set_selection_acp(ts~, 3, 4) != win32.ts_s_ok() { return 4; }
    if ts.sel_anchor_byte != 5 || ts.sel_active_byte != 8 { return 5; }

    // Replace "中" (UTF-16 [3..4]) with "国"
    if tsf.set_text_acp(ts~, 3, 4, "国") != win32.ts_s_ok() { return 6; }
    if ts.doc_rev != 2u64 { return 7; }

    // GetTextExt returns valid screen rect while surface attached.
    let ext1 = tsf.get_text_ext(ts^, host.driver.env.rev);
    if ext1.0 != win32.ts_s_ok() || ext1.1.x != 125 { return 8; }

    // Surface detach -> GetTextExt returns TS_E_NOLAYOUT without destroying session!
    host.driver.detach_surface();
    ts.on_surface_detached();
    let ext2 = tsf.get_text_ext(ts^, host.driver.env.rev);
    if ext2.0 != win32.ts_e_nolayout() { return 9; }
    tsf.release_lock();
    return 0;
}

pub fn test_uia_provider_sync_and_stale_binding_rejection() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);
    var tree = zui_host.SemanticsTree.new(root);
    let b1 = zui_abi.BindingId.new(root, 1u32, 1u64, 1u64);
    var f1 = zui_host.SemanticsFlags.default_flags();
    f1.focusable = true; f1.focused = true;
    tree.push_node(zui_host.SemanticsNode.new(
        10u64, b1, zui_host.SemanticsRole.Button, "定位首差", "", f1, zui_host.act_click(), 0u64,
    ));
    let _ = tree.publish_snapshot();

    var uia = win32.UiaBridge.new(root);
    uia.sync_from_semantics(tree^);
    if uia.nodes.len() != 1 || uia.nodes.as_slice()[0].control_type_id != 50000 { return 1; }
    if uia.focus_events_raised != 1 { return 2; }

    // Valid live binding accepted.
    let ok = uia.invoke_node(tree^, 10u64, b1) match {
        zui_host.SemanticsActionOutcome.Accepted => true,
        _ => false,
    };
    if !ok { return 3; }

    // Stale binding_gen rejected.
    let stale_b = zui_abi.BindingId.new(root, 1u32, 1u64, 99u64);
    let rej = uia.invoke_node(tree^, 10u64, stale_b) match {
        zui_host.SemanticsActionOutcome.RejectedRevokedNode => true,
        _ => false,
    };
    if !rej { return 4; }
    return 0;
}

pub fn test_win32_async_clipboard_and_d3d12_borrowed_hud_and_device_removed() -> i32 {
    // GM Rule #2: Win32 clipboard goes through AsyncServiceHub (no blocking read in shared layers).
    var host = win32.Win32Host.new(1u64, 640.0, 480.0, 96u32);
    let tok = host.driver.mint_gesture_token(500u64);
    let wr = host.driver.services.submit_request(
        zui_host.ServiceKind.ClipboardWriteText, tok, 1u64, 1u32, 1u64, "回放差异#42",
    );
    if host.pump_clipboard_requests() != 1 { return 1; }
    let rd = host.driver.services.submit_request(
        zui_host.ServiceKind.ClipboardReadText, tok, 1u64, 1u32, 1u64, "",
    );
    if host.pump_clipboard_requests() != 1 { return 2; }
    host.driver.services.read_fulfilled_bytes(rd.ticket) match {
        Option.Some(s) => { if string.byte_len(s^) != 15 { return 3; } }
        Option.None() => { return 4; }
    };
    let _ = wr;

    // D3D12 RenderPlan attachment lowering: HUD preserves scene (begin=Preserve), MSAA resolves.
    let hud_att = zui_gfx.AttachmentAccess.preserved_hud_target(1u64, zui_gfx.PixelFormat.Bgra8UnormSrgb);
    let lowered = win32.D3D12Backend.lower_attachment(hud_att);
    if lowered.begin_access != win32.d3d12_begin_preserve() { return 5; }
    if lowered.end_access != win32.d3d12_end_preserve() { return 6; }

    // D3D12 Borrowed CommandList HUD recording + DXGI_ERROR_DEVICE_REMOVED ticket retirement.
    var d3d = win32.D3D12Backend.new_borrowed_hud(1u64, host.driver.surface);
    var dl = zui_2d.DrawList.new();
    dl.fill_rect(
        zui_abi.RectF.new(8.0, 8.0, 120.0, 24.0),
        zui_abi.CornerRadiiF.all(4.0),
        zui_abi.LinearRgba.from_straight(0.1f32, 0.2f32, 0.3f32, 0.8f32),
    );
    let opts = zui_gfx.PrepareOptions.borrowed_hud(
        host.driver.root, host.driver.surface, d3d.device_state.device,
        zui_abi.RectF.new(0.0, 0.0, 640.0, 480.0), 1.0,
    );
    let no_uploads: Vec<zui_gfx.PendingAtlasUpload> = Vec.new();
    let prep = zui_gfx.prepare_frame(dl^, no_uploads.as_slice(), opts);
    if !d3d.encode_prepared(prep^) { return 7; }
    if d3d.last_ticket_id == 0u64 { return 10; }

    d3d.on_dxgi_device_removed();
    if d3d.device_removed_count != 1 { return 8; }
    if d3d.device_state.count_tickets_in_state(zui_gfx.TicketState.DeviceLost) != 1 { return 9; }
    return 0;
}

pub fn test_d3d12_surface_rebind_and_device_recovery_rejects_stale_plans() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);
    let s1 = zui_abi.SurfaceId.new(10u64, 1u64);
    let s2 = zui_abi.SurfaceId.new(10u64, 2u64);
    let s3 = zui_abi.SurfaceId.new(10u64, 3u64);
    let vp = zui_abi.RectF.new(0.0, 0.0, 640.0, 480.0);

    var d3d = win32.D3D12Backend.new_standalone(1u64, s1);
    d3d.on_env_changed(2u64);
    let dev1 = d3d.device_state.device;

    var dl = zui_2d.DrawList.new();
    dl.fill_rect(
        zui_abi.RectF.new(16.0, 16.0, 200.0, 80.0),
        zui_abi.CornerRadiiF.zero(),
        zui_abi.LinearRgba.from_straight(0.2f32, 0.5f32, 0.8f32, 1.0f32),
    );
    let no_uploads: Vec<zui_gfx.PendingAtlasUpload> = Vec.new();

    // 1. Prepare frame F1 on surface S1 (env_rev = 2) -> encode_render_plan(F1) succeeds (ticket_1).
    let opts1 = zui_gfx.PrepareOptions.standalone_window_with_env(root, s1, dev1, 2u64, vp, 1.0);
    let f1 = zui_gfx.prepare_frame(dl^, no_uploads.as_slice(), opts1);
    let ticket_1 = d3d.encode_render_plan(f1.passes^) match {
        .ok(enc) => {
            if enc.passes.len() != 1 { return 1; }
            enc.ticket_id
        }
        .err(_) => { return 2; }
    };
    if d3d.last_ticket_id != ticket_1 || d3d.recorded_passes != 1 { return 3; }

    // Begin an unsubmitted pending ticket on S1 so detach_surface proves pending tickets are revoked.
    d3d.device_state.begin_frame_ticket(root, s1, 2u64, zui_abi.OutputSeq { seq: 2u64 }) match {
        Option.Some(_) => {}
        Option.None() => { return 4; }
    };

    // 2. Detach S1 and attach S2 (gen + 1) -> encoding OLD frame F1 on S2 MUST FAIL (rejected_stale_frames == 1)!
    let discarded = d3d.detach_surface(s1);
    if discarded != 1 { return 5; }
    d3d.attach_surface_with_env(s2, 3u64);

    d3d.encode_render_plan(f1.passes^) match {
        .ok(_) => { return 6; }
        .err(e) => {
            e match {
                zui_gfx.PlanValidationError.SurfaceDetached => {}
                _ => { return 7; }
            };
        }
    };
    if d3d.rejected_stale_frames != 1u64 { return 8; }
    if d3d.recorded_passes != 1 { return 9; }

    // 3. Retiring previously submitted ticket_1 after detach succeeds cleanly as late retirement!
    if d3d.complete_submitted_ticket(ticket_1) { return 10; }
    if d3d.retired_late_frames != 1u64 { return 11; }
    d3d.device_state.get_ticket(ticket_1) match {
        Option.Some(t) => {
            if !zui_gfx.ticket_state_eq(t.state, zui_gfx.TicketState.Completed) || !t.is_late_receipt {
                return 12;
            }
        }
        Option.None() => { return 13; }
    };

    // Stale env_rev (2 < min_env_rev 3) on S2 MUST also fail before recording!
    let opts_stale_env = zui_gfx.PrepareOptions.standalone_window_with_env(root, s2, dev1, 2u64, vp, 1.0);
    let f_stale_env = zui_gfx.prepare_frame(dl^, no_uploads.as_slice(), opts_stale_env);
    d3d.encode_render_plan(f_stale_env.passes^) match {
        .ok(_) => { return 14; }
        .err(e) => {
            e match {
                zui_gfx.PlanValidationError.StaleEnvRev => {}
                _ => { return 15; }
            };
        }
    };
    if d3d.rejected_stale_frames != 2u64 { return 16; }

    // 4. Re-preparing fresh frame F2 on S2 (env_rev = 3) -> encode_render_plan(F2) SUCCEEDS!
    let opts2 = zui_gfx.PrepareOptions.standalone_window_with_env(root, s2, dev1, 3u64, vp, 1.0);
    let f2 = zui_gfx.prepare_frame(dl^, no_uploads.as_slice(), opts2);
    let ticket_2 = d3d.encode_render_plan(f2.passes^) match {
        .ok(enc) => { enc.ticket_id }
        .err(_) => { return 17; }
    };
    if d3d.last_ticket_id != ticket_2 || d3d.recorded_passes != 2 { return 18; }

    // 5. After DXGI_ERROR_DEVICE_REMOVED + recovery (new DeviceId), old F2 is REJECTED
    //    and fresh F3 on new DeviceId + SurfaceId SUCCEEDS!
    d3d.on_dxgi_device_removed();
    d3d.encode_render_plan(f2.passes^) match {
        .ok(_) => { return 19; }
        .err(e) => {
            e match {
                zui_gfx.PlanValidationError.DeviceLost => {}
                _ => { return 20; }
            };
        }
    };
    if d3d.rejected_stale_frames != 3u64 { return 21; }

    // Late completion of ticket_2 after device removal retires cleanly as late frame.
    if d3d.complete_submitted_ticket(ticket_2) { return 22; }
    if d3d.retired_late_frames != 2u64 { return 23; }

    // Recover device: mints DeviceId with gen + 1 and attaches new surface S3.
    let dev2 = d3d.recover_device(s3);
    if dev2.gen != dev1.gen + 1u64 { return 24; }

    // Old F2 (prepared for dev1 + s2) MUST be rejected with DeviceMismatch!
    d3d.encode_render_plan(f2.passes^) match {
        .ok(_) => { return 25; }
        .err(e) => {
            e match {
                zui_gfx.PlanValidationError.DeviceMismatch => {}
                _ => { return 26; }
            };
        }
    };
    if d3d.rejected_stale_frames != 4u64 { return 27; }

    // encode_prepared(f1) MUST also fail (no bypass around encode_render_plan).
    if d3d.encode_prepared(f1^) { return 28; }
    if d3d.rejected_stale_frames != 5u64 { return 29; }

    // Fresh frame F3 on recovered dev2 + s3 (env_rev = 4) SUCCEEDS and completes live!
    d3d.on_env_changed(4u64);
    let opts3 = zui_gfx.PrepareOptions.standalone_window_with_env(root, s3, dev2, 4u64, vp, 1.0);
    let f3 = zui_gfx.prepare_frame(dl^, no_uploads.as_slice(), opts3);
    let ticket_3 = d3d.encode_render_plan(f3.passes^) match {
        .ok(enc) => { enc.ticket_id }
        .err(_) => { return 30; }
    };
    if ticket_3 <= ticket_2 || d3d.recorded_passes != 3 { return 31; }
    if !d3d.complete_submitted_ticket(ticket_3) { return 32; }
    if d3d.retired_late_frames != 2u64 { return 33; }
    return 0;
}

pub fn test_d3d12_bounded_512_frame_reclamation_and_stale_completion_safety() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);
    let surf = zui_abi.SurfaceId.new(77u64, 1u64);
    let vp = zui_abi.RectF.new(0.0, 0.0, 800.0, 600.0);

    var d3d = win32.D3D12Backend.new_standalone(9u64, surf);
    d3d.on_env_changed(1u64);
    let dev = d3d.device_state.device;

    var dl = zui_2d.DrawList.new();
    dl.fill_rect(
        zui_abi.RectF.new(10.0, 10.0, 120.0, 48.0),
        zui_abi.CornerRadiiF.zero(),
        zui_abi.LinearRgba.from_straight(0.3f32, 0.6f32, 0.9f32, 1.0f32),
    );
    let no_uploads: Vec<zui_gfx.PendingAtlasUpload> = Vec.new();

    var ticket_1: u64 = 0u64;
    var ticket_512: u64 = 0u64;
    var seq: u64 = 1u64;
    while seq <= 512u64 {
        var opts = zui_gfx.PrepareOptions.standalone_window_with_env(root, surf, dev, 1u64, vp, 1.0);
        opts.output_seq = zui_abi.OutputSeq { seq: seq };
        let prep = zui_gfx.prepare_frame(dl^, no_uploads.as_slice(), opts);
        if !d3d.encode_prepared(prep^) { return 1; }
        let tid = d3d.last_ticket_id;
        if seq == 1u64 { ticket_1 = tid; }
        if seq == 512u64 { ticket_512 = tid; }
        if !d3d.complete_submitted_ticket(tid) { return 2; }
        seq += 1u64;
    }

    // Strictly bounded after 512 sequential frames!
    if d3d.active_slot_count() != 0 || d3d.in_flight_count() != 0 { return 3; }
    if d3d.ticket_table_len() > 4 || d3d.ticket_table_len() < 1 { return 4; }
    if d3d.device_state.recent_completed_tickets.len() > 16 { return 5; }
    if d3d.device_state.total_completed_tickets != 512u64 { return 6; }
    if d3d.retired_late_frames != 0u64 { return 7; }

    // Frame #513 reuses slot 0 with a new generation.
    var opts513 = zui_gfx.PrepareOptions.standalone_window_with_env(root, surf, dev, 1u64, vp, 1.0);
    opts513.output_seq = zui_abi.OutputSeq { seq: 513u64 };
    let prep513 = zui_gfx.prepare_frame(dl^, no_uploads.as_slice(), opts513);
    if !d3d.encode_prepared(prep513^) { return 8; }
    let ticket_513 = d3d.last_ticket_id;
    if ticket_513 <= ticket_512 { return 9; }
    if d3d.active_slot_count() != 1 || d3d.in_flight_count() != 1 { return 10; }

    // Late/duplicate completion of frame #1 MUST return false (retired_late_frames == 1)
    // and MUST NOT disturb in-flight frame #513!
    if d3d.complete_submitted_ticket(ticket_1) { return 11; }
    if d3d.retired_late_frames != 1u64 { return 12; }
    if d3d.active_slot_count() != 1 || d3d.in_flight_count() != 1 { return 13; }

    // Duplicate completion of frame #512 also returns false without touching frame #513.
    if d3d.complete_submitted_ticket(ticket_512) { return 14; }
    if d3d.retired_late_frames != 2u64 { return 15; }
    if d3d.active_slot_count() != 1 || d3d.in_flight_count() != 1 { return 16; }

    // Frame #513 completes live cleanly!
    if !d3d.complete_submitted_ticket(ticket_513) { return 17; }
    if d3d.active_slot_count() != 0 || d3d.in_flight_count() != 0 { return 18; }
    if d3d.ticket_table_len() > 4 { return 19; }
    if d3d.device_state.total_completed_tickets != 513u64 { return 20; }
    return 0;
}

// Round-6 GPT-6 Counterexample:
// Old 64x48 software surface detached and rebound to 96x72 MUST be rejected by BOTH
// `present_frame` and `present_frame_checked` without tagging old pixels as the new surface,
// without incrementing `frames_presented`, and without clearing `dirty_layout`/`dirty_paint`/`pending_wake`.
pub fn test_r6_win32_software_rejects_stale_64x48_after_detach_rebind_96x72() -> i32 {
    var host = win32.Win32Host.new(1u64, 64.0, 48.0, 96u32);
    let old_sid = host.driver.surface;
    let old_env_rev = host.driver.env.rev;

    var dl_old = zui_2d.DrawList.new();
    dl_old.fill_rect(
        zui_abi.RectF.new(0.0, 0.0, 64.0, 48.0),
        zui_abi.CornerRadiiF.zero(),
        zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(220u8, 60u8, 40u8)),
    );
    var old_surf = zui_2d.SoftwareSurface.new(64, 48, 1.0, old_sid);
    old_surf.rasterize(dl_old^);
    let old_cand = host.capture_present_candidate();

    // Detach 64x48 surface and rebind to 96x72 (new surface gen, advanced env_rev, dirty flags all true).
    host.driver.detach_surface();
    let new_sid = host.driver.attach_surface(96.0, 72.0, 1.0);
    if !new_sid.is_valid() || new_sid.eq(old_sid) || host.driver.env.rev <= old_env_rev { return 1; }
    if !host.driver.dirty_layout || !host.driver.dirty_paint || !host.driver.pending_wake { return 2; }

    // 1. Legacy/direct `present_frame(old_surf^)` MUST reject and leave state completely intact!
    host.present_frame(old_surf^) match {
        Option.None() => {}
        Option.Some(_) => { return 3; }
    };
    if host.frames_presented != 0 || host.last_dib_checksum != 0u64 { return 4; }
    if !host.driver.dirty_layout || !host.driver.dirty_paint || !host.driver.pending_wake { return 5; }
    if host.driver.late_present_receipts != 1u64 { return 6; }

    // 2. Checked `present_frame_checked(old_cand, old_surf^)` MUST reject with RejectedStaleSurface!
    let rej_old = host.present_frame_checked(old_cand, old_surf^);
    if !rej_old.0.eq(zui_host.PresentOutcome.RejectedStaleSurface) { return 7; }
    rej_old.1 match {
        Option.None() => {}
        Option.Some(_) => { return 8; }
    };
    if host.frames_presented != 0 || host.last_dib_checksum != 0u64 { return 9; }
    if !host.driver.dirty_layout || !host.driver.dirty_paint || !host.driver.pending_wake { return 10; }
    if host.driver.late_present_receipts != 2u64 { return 11; }

    // 3. Even pairing a fresh 96x72 candidate with the old 64x48 surface MUST reject (no relabeling!).
    let mismatch_cand = host.capture_present_candidate();
    let rej_mismatch = host.present_frame_checked(mismatch_cand, old_surf^);
    if !rej_mismatch.0.eq(zui_host.PresentOutcome.RejectedStaleSurface) { return 12; }
    rej_mismatch.1 match {
        Option.None() => {}
        Option.Some(_) => { return 13; }
    };
    if host.frames_presented != 0 { return 14; }
    if !host.driver.dirty_layout || !host.driver.dirty_paint || !host.driver.pending_wake { return 15; }

    // 4. Render valid 96x72 surface on `new_sid` with fresh PresentCandidate -> MUST ACCEPT and clear dirty flags!
    var dl_new = zui_2d.DrawList.new();
    dl_new.fill_rect(
        zui_abi.RectF.new(0.0, 0.0, 96.0, 72.0),
        zui_abi.CornerRadiiF.zero(),
        zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(40u8, 180u8, 90u8)),
    );
    var new_surf = zui_2d.SoftwareSurface.new(96, 72, 1.0, new_sid);
    new_surf.rasterize(dl_new^);
    let cand_new = host.capture_present_candidate();

    let acc = host.present_frame_checked(cand_new, new_surf^);
    if !acc.0.eq(zui_host.PresentOutcome.Accepted) { return 16; }
    let pkt = acc.1 match {
        Option.Some(p) => p,
        Option.None() => { return 17; }
    };
    if !pkt.surface_id.eq(new_sid)
        || pkt.width != 96
        || pkt.height != 72
        || pkt.header.bi_height != -72
        || pkt.bgra_bytes.len() != 96 * 72 * 4
    {
        return 18;
    }
    if host.frames_presented != 1 || host.last_dib_checksum != pkt.checksum { return 19; }
    if host.driver.dirty_layout || host.driver.dirty_paint || host.driver.pending_wake { return 20; }

    // 5. Late stale candidate arriving AFTER 96x72 is clean MUST reject WITHOUT re-dirtying 96x72!
    let late_rej = host.present_frame_checked(old_cand, old_surf^);
    if !late_rej.0.eq(zui_host.PresentOutcome.RejectedStaleSurface) { return 21; }
    late_rej.1 match {
        Option.None() => {}
        Option.Some(_) => { return 22; }
    };
    if host.frames_presented != 1 { return 23; }
    if host.driver.dirty_layout || host.driver.dirty_paint || host.driver.pending_wake { return 24; }

    // 6. Duplicate/non-monotonic output_seq on active 96x72 target MUST reject without incrementing count!
    let dup_rej = host.present_frame_checked(cand_new, new_surf^);
    if !dup_rej.0.eq(zui_host.PresentOutcome.RejectedStaleEnv) { return 25; }
    dup_rej.1 match {
        Option.None() => {}
        Option.Some(_) => { return 26; }
    };
    if host.frames_presented != 1 { return 27; }
    if host.driver.dirty_layout || host.driver.dirty_paint || host.driver.pending_wake { return 28; }

    // 7. Device lost -> both `present_frame` and `present_frame_checked` reject cleanly!
    host.driver.on_device_lost();
    host.present_frame(new_surf^) match {
        Option.None() => {}
        Option.Some(_) => { return 29; }
    };
    let lost_cand = host.capture_present_candidate();
    let lost_rej = host.present_frame_checked(lost_cand, new_surf^);
    if !lost_rej.0.eq(zui_host.PresentOutcome.RejectedDeviceLost) { return 30; }
    if host.frames_presented != 1 { return 31; }
    return 0;
}

pub fn test_win32_standalone_window_contract_honest_on_non_windows() -> i32 {
    if win32.Win32StandaloneWindowHost.live_window_runtime_available() { return 1; }

    let bad_spec = win32.Win32StandaloneWindowSpec.desktop_default(0.0, 0.0);
    win32.Win32StandaloneWindowHost.try_open(1u64, bad_spec) match {
        .ok(_) => { return 2; }
        .err(e) => {
            e match {
                win32.Win32WindowOpenError.InvalidViewport => {}
                _ => { return 3; }
            };
        }
    };

    let valid_spec = win32.Win32StandaloneWindowSpec.desktop_default(960.0, 540.0);
    win32.Win32StandaloneWindowHost.try_open(1u64, valid_spec) match {
        .ok(_) => { return 4; }
        .err(e) => {
            e match {
                win32.Win32WindowOpenError.UnsupportedNonWindowsHost => {}
                _ => { return 5; }
            };
        }
    };
    return 0;
}

// Round-7 GPT-6 Counterexample (UI-3):
// Same surface 96x72 @ 96 DPI (scale=1.0, env_rev=1) -> on_dpi_changed(192, 48.0, 36.0)
// (48x36 @ 192 DPI, scale=2.0, env_rev=2, physical pixel size STILL 96x72!).
// Verifies:
//   1. `present_frame_checked`, `present_prepared_software_frame`, AND simplified `present_frame`
//      (both with `env_rev=1` AND legacy `env_rev=0`) ALL reject the stale 96 DPI surface without
//      incrementing `frames_presented` or clearing `dirty_layout`/`dirty_paint`/`pending_wake`.
//   2. `package_dib_checked` (immutable self^) packages a valid 192 DPI DIB WITHOUT mutating
//      `frames_presented`, `last_dib_checksum`, or dirty/wake flags.
//   3. ONLY `present_dib_packet` commits presentation and clears dirty/wake flags — and rejects
//      a packaged DIB if DPI changes again between packaging and presentation!
pub fn test_r7_same_physical_size_dpi_change_rejects_stale_frame_and_separates_dib_packaging() -> i32 {
    var host = win32.Win32Host.new(1u64, 96.0, 72.0, 96u32);
    let sid = host.driver.surface;
    if host.driver.env.rev != 1u64 || host.dpi.scale_factor() != 1.0 { return 1; }

    var dl_old = zui_2d.DrawList.new();
    dl_old.fill_rect(
        zui_abi.RectF.new(0.0, 0.0, 96.0, 72.0),
        zui_abi.CornerRadiiF.zero(),
        zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(210u8, 50u8, 40u8)),
    );

    // Prepare 3 representations of the old 96x72 @ 96 DPI frame:
    //   (a) env-tagged SoftwareSurface.new_for_env(..., env_rev=1) + old_cand
    //   (b) legacy untagged SoftwareSurface.new(...) with env_rev==0
    //   (c) prepare-time bound PreparedWin32SoftwareFrame via host.prepare_software_surface
    var old_surf_env = zui_2d.SoftwareSurface.new_for_env(96, 72, 1.0, sid, 1u64);
    old_surf_env.rasterize(dl_old^);
    let old_cand = host.capture_present_candidate();

    var old_surf_zero = zui_2d.SoftwareSurface.new(96, 72, 1.0, sid);
    old_surf_zero.rasterize(dl_old^);
    if old_surf_zero.env_rev != 0u64 { return 2; }

    var prep_old = host.prepare_software_surface(96, 72);
    prep_old.surface.rasterize(dl_old^);
    if prep_old.candidate.env_rev != 1u64 || prep_old.surface.env_rev != 1u64 { return 3; }

    // Switch DPI 96 -> 192 while halving logical viewport 96x72 -> 48x36:
    // physical dimensions stay 96x72, surface_id stays identical, scale becomes 2.0, env_rev becomes 2!
    host.on_dpi_changed(192u32, 48.0, 36.0);
    if !host.driver.surface.eq(sid) || host.driver.env.rev != 2u64 || host.dpi.scale_factor() != 2.0 {
        return 4;
    }
    if !host.driver.dirty_layout || !host.driver.dirty_paint || !host.driver.pending_wake {
        return 5;
    }

    // 1. `present_frame_checked(old_cand, old_surf_env^)` MUST reject!
    let r_chk = host.present_frame_checked(old_cand, old_surf_env^);
    if !r_chk.0.eq(zui_host.PresentOutcome.RejectedStaleEnv) { return 6; }
    r_chk.1 match { Option.None() => {} Option.Some(_) => { return 7; } };
    if host.frames_presented != 0 || host.last_dib_checksum != 0u64 { return 8; }
    if !host.driver.dirty_layout || !host.driver.dirty_paint || !host.driver.pending_wake { return 9; }

    // 2. `present_prepared_software_frame(prep_old^)` MUST reject!
    let r_prep = host.present_prepared_software_frame(prep_old^);
    if !r_prep.0.eq(zui_host.PresentOutcome.RejectedStaleEnv) { return 10; }
    r_prep.1 match { Option.None() => {} Option.Some(_) => { return 11; } };
    if host.frames_presented != 0 || host.last_dib_checksum != 0u64 { return 12; }
    if !host.driver.dirty_layout || !host.driver.dirty_paint || !host.driver.pending_wake { return 13; }

    // 3. Simplified `present_frame(old_surf_env^)` (env_rev=1) MUST reject!
    host.present_frame(old_surf_env^) match {
        Option.None() => {}
        Option.Some(_) => { return 14; }
    };
    if host.frames_presented != 0 || host.last_dib_checksum != 0u64 { return 15; }
    if !host.driver.dirty_layout || !host.driver.dirty_paint || !host.driver.pending_wake { return 16; }

    // 4. Simplified `present_frame(old_surf_zero^)` (env_rev=0!) MUST STILL reject via scale check!
    host.present_frame(old_surf_zero^) match {
        Option.None() => {}
        Option.Some(_) => { return 17; }
    };
    if host.frames_presented != 0 || host.last_dib_checksum != 0u64 { return 18; }
    if !host.driver.dirty_layout || !host.driver.dirty_paint || !host.driver.pending_wake { return 19; }

    // 5. Even pairing a fresh 192 DPI candidate with old 96 DPI surfaces MUST reject in package_dib_checked!
    let fresh_cand = host.capture_present_candidate();
    let pkg_stale_env = host.package_dib_checked(fresh_cand, old_surf_env^);
    if !pkg_stale_env.0.eq(zui_host.PresentOutcome.RejectedStaleEnv) { return 20; }
    pkg_stale_env.1 match { Option.None() => {} Option.Some(_) => { return 21; } };
    let pkg_stale_zero = host.package_dib_checked(fresh_cand, old_surf_zero^);
    if !pkg_stale_zero.0.eq(zui_host.PresentOutcome.RejectedStaleEnv) { return 22; }
    pkg_stale_zero.1 match { Option.None() => {} Option.Some(_) => { return 23; } };
    if host.frames_presented != 0 { return 24; }
    if !host.driver.dirty_layout || !host.driver.dirty_paint || !host.driver.pending_wake { return 25; }

    // 6. Prepare valid 48x36 @ 192 DPI frame -> `package_dib_checked` packages DIB WITHOUT clearing dirty/wake!
    var dl_new = zui_2d.DrawList.new();
    dl_new.fill_rect(
        zui_abi.RectF.new(0.0, 0.0, 48.0, 36.0),
        zui_abi.CornerRadiiF.zero(),
        zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(40u8, 190u8, 90u8)),
    );
    var prep_new = host.prepare_software_surface(96, 72);
    prep_new.surface.rasterize(dl_new^);
    if prep_new.surface.env_rev != 2u64 || prep_new.surface.scale != 2.0 { return 26; }

    let pkg_ok = host.package_dib_checked(prep_new.candidate, prep_new.surface^);
    if !pkg_ok.0.is_accepted() { return 27; }
    let pkt_new = pkg_ok.1 match {
        Option.Some(p) => p,
        Option.None() => { return 28; }
    };
    let expected_csum = pkt_new.checksum;
    if pkt_new.header.bi_height != -72
        || pkt_new.bgra_bytes.len() != 96 * 72 * 4
        || pkt_new.env_rev != 2u64
        || pkt_new.scale != 2.0
    {
        return 29;
    }
    // Pure DIB packaging MUST NOT advance frames_presented, checksum, or clear dirty/wake flags!
    if host.frames_presented != 0 || host.last_dib_checksum != 0u64 { return 30; }
    if !host.driver.dirty_layout || !host.driver.dirty_paint || !host.driver.pending_wake { return 31; }

    // 7. ONLY `present_dib_packet` commits the presentation and clears dirty/wake flags!
    let commit_out = host.present_dib_packet(prep_new.candidate, pkt_new);
    if !commit_out.is_accepted() { return 32; }
    if host.frames_presented != 1 || host.last_dib_checksum != expected_csum { return 33; }
    if host.driver.dirty_layout || host.driver.dirty_paint || host.driver.pending_wake { return 34; }

    // 8. Packaging followed by another same-physical-size DPI change BEFORE presentation MUST reject on commit!
    host.on_dpi_changed(144u32, 64.0, 48.0); // 64x48 @ 1.5x = still 96x72 px, env_rev=3
    var prep_144 = host.prepare_software_surface(96, 72);
    prep_144.surface.rasterize(dl_new^);
    let pkg_144 = host.package_dib_checked(prep_144.candidate, prep_144.surface^);
    if !pkg_144.0.is_accepted() { return 35; }
    let pkt_144 = pkg_144.1 match {
        Option.Some(p) => p,
        Option.None() => { return 36; }
    };
    // DPI shifts again before `present_dib_packet` runs (back to 96x72 @ 1.0x, env_rev=4):
    host.on_dpi_changed(96u32, 96.0, 72.0);
    let stale_commit = host.present_dib_packet(prep_144.candidate, pkt_144);
    if !stale_commit.eq(zui_host.PresentOutcome.RejectedStaleEnv) { return 37; }
    if host.frames_presented != 1 { return 38; }
    if !host.driver.dirty_layout || !host.driver.dirty_paint || !host.driver.pending_wake { return 39; }

    // 9. Fresh prepare-time bound frame for env_rev=4 presents cleanly via `present_prepared_software_frame`!
    var prep_final = host.prepare_software_surface(96, 72);
    prep_final.surface.rasterize(dl_old^);
    let final_res = host.present_prepared_software_frame(prep_final^);
    if !final_res.0.is_accepted() { return 40; }
    final_res.1 match { Option.Some(_) => {} Option.None() => { return 41; } };
    if host.frames_presented != 2 { return 42; }
    if host.driver.dirty_layout || host.driver.dirty_paint || host.driver.pending_wake { return 43; }
    return 0;
}

fn bytes_eq_local(a: [u8]^, b: [u8]^) -> bool {
    if a.len() != b.len() { return false; }
    var i: i64 = 0;
    while i < a.len() {
        if a[i] != b[i] { return false; }
        i += 1;
    }
    return true;
}

// Round-8 GPT-6 Counterexample (UI-3 P1):
// Same surface, same DPI (96 -> 1.0), same non-zero env_rev (1), same physical size (96x72).
// Prepare frame A -> call `host.driver.mark_paint_dirty()` (paint_dirty_rev advances 1 -> 2) ->
// submit A via BOTH simplified `host.present_frame(A.surface^)` AND checked `present_frame_checked`
// AND an uncredentialed surface (`credential.valid == false`) -> assert `host.driver.dirty_paint == true`
// AND `host.driver.pending_wake == true` (NEVER cleared!); then prepare frame B covering new
// `paint_dirty_rev` (2) -> submit B via `host.present_frame(B.surface^)` -> assert
// `dirty_paint == false` AND `pending_wake == false`!
pub fn test_r8_prepared_frame_dirty_coverage_preserves_new_paint_dirty_on_simplified_and_checked() -> i32 {
    var host = win32.Win32Host.new(1u64, 96.0, 72.0, 96u32);
    let sid = host.driver.surface;
    let dev = host.driver.device;
    if host.driver.env.rev != 1u64 || host.dpi.scale_factor() != 1.0 { return 1; }
    if host.driver.layout_dirty_rev != 1u64 || host.driver.paint_dirty_rev != 1u64 { return 2; }

    var dl_a = zui_2d.DrawList.new();
    dl_a.fill_rect(
        zui_abi.RectF.new(0.0, 0.0, 96.0, 72.0),
        zui_abi.CornerRadiiF.zero(),
        zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(180u8, 80u8, 50u8)),
    );

    // Prepare frame A (for simplified `present_frame`) and frame A_chk (for `present_frame_checked`)
    // BEFORE `mark_paint_dirty()` advances paint_dirty_rev!
    var frame_a = host.prepare_software_surface(96, 72);
    frame_a.surface.rasterize(dl_a^);
    if !frame_a.surface.credential.valid
        || !frame_a.surface.credential.surface.eq(sid)
        || !frame_a.surface.credential.device.eq(dev)
        || frame_a.surface.credential.env_rev != 1u64
        || frame_a.surface.credential.scale != 1.0
        || frame_a.surface.credential.output_seq != frame_a.candidate.output_seq
        || frame_a.surface.credential.width_px != 96
        || frame_a.surface.credential.height_px != 72
        || frame_a.surface.credential.covered_layout_rev != 1u64
        || frame_a.surface.credential.covered_paint_rev != 1u64
    {
        return 3;
    }

    var frame_a_chk = host.prepare_software_surface(96, 72);
    frame_a_chk.surface.rasterize(dl_a^);
    if !frame_a_chk.surface.credential.valid
        || frame_a_chk.surface.credential.covered_paint_rev != 1u64
        || frame_a_chk.candidate.output_seq <= frame_a.candidate.output_seq
    {
        return 4;
    }

    // Also prepare an uncredentialed surface (same surface, DPI, env_rev=1, 96x72, credential.valid == false).
    var uncred_surf = zui_2d.SoftwareSurface.new_for_env(96, 72, 1.0, sid, 1u64);
    uncred_surf.rasterize(dl_a^);
    if uncred_surf.credential.valid { return 5; }

    // Advance paint dirty revision on the SAME surface, SAME DPI, SAME non-zero env_rev, SAME size!
    host.driver.mark_paint_dirty();
    if !host.driver.surface.eq(sid)
        || host.driver.env.rev != 1u64
        || host.driver.paint_dirty_rev != 2u64
        || !host.driver.dirty_paint
        || !host.driver.pending_wake
    {
        return 6;
    }

    // 1. Submit A via simplified `host.present_frame(A.surface^)`:
    //    MUST use prepare-time credential (covered_paint_rev=1 < 2), so dirty_paint & pending_wake MUST stay true!
    let pkt_a = host.present_frame(frame_a.surface^) match {
        Option.Some(p) => p,
        Option.None() => { return 7; }
    };
    if pkt_a.candidate.covered_paint_rev != 1u64
        || pkt_a.candidate.output_seq != frame_a.candidate.output_seq
    {
        return 8;
    }
    if host.driver.dirty_layout { return 9; }
    if !host.driver.dirty_paint || !host.driver.pending_wake { return 10; }
    if host.frames_presented != 1 { return 11; }

    // Duplicate submission of A via simplified `present_frame` MUST be rejected (non-monotonic output_seq)!
    host.present_frame(frame_a.surface^) match {
        Option.None() => {}
        Option.Some(_) => { return 12; }
    };
    if host.frames_presented != 1 || !host.driver.dirty_paint || !host.driver.pending_wake { return 13; }

    // 2. Submit A_chk via checked `host.present_frame_checked`:
    //    covered_paint_rev=1 < 2, so dirty_paint & pending_wake MUST STILL remain true!
    let chk_a = host.present_frame_checked(frame_a_chk.candidate, frame_a_chk.surface^);
    if !chk_a.0.is_accepted() { return 14; }
    let pkt_a_chk = chk_a.1 match {
        Option.Some(p) => p,
        Option.None() => { return 15; }
    };
    if pkt_a_chk.candidate.covered_paint_rev != 1u64 { return 16; }
    if !host.driver.dirty_paint || !host.driver.pending_wake { return 17; }
    if host.frames_presented != 2 { return 18; }

    // Forging a newer PresentCandidate (covered_paint_rev=2) onto credentialed A_chk (covered_paint_rev=1) MUST reject!
    let forged_cand = host.capture_present_candidate();
    let forged_res = host.present_frame_checked(forged_cand, frame_a_chk.surface^);
    if !forged_res.0.eq(zui_host.PresentOutcome.RejectedStaleEnv) { return 19; }
    forged_res.1 match { Option.None() => {} Option.Some(_) => { return 20; } };
    if !host.driver.dirty_paint || !host.driver.pending_wake { return 21; }

    // 3. Submit uncredentialed surface via simplified `host.present_frame(uncred_surf^)`:
    //    MUST use covered_layout_rev=0, covered_paint_rev=0 -> MUST NEVER clear dirty_paint / pending_wake!
    let pkt_uncred = host.present_frame(uncred_surf^) match {
        Option.Some(p) => p,
        Option.None() => { return 22; }
    };
    if pkt_uncred.candidate.covered_layout_rev != 0u64
        || pkt_uncred.candidate.covered_paint_rev != 0u64
    {
        return 23;
    }
    if !host.driver.dirty_paint || !host.driver.pending_wake { return 24; }
    if host.frames_presented != 3 { return 25; }

    // Also verify on a fresh host that uncredentialed `present_frame` NEVER clears dirty_layout either!
    var host_uncred = win32.Win32Host.new(2u64, 96.0, 72.0, 96u32);
    var uncred2 = zui_2d.SoftwareSurface.new_for_env(96, 72, 1.0, host_uncred.driver.surface, 1u64);
    uncred2.rasterize(dl_a^);
    host_uncred.present_frame(uncred2^) match {
        Option.Some(p) => {
            if p.candidate.covered_layout_rev != 0u64 || p.candidate.covered_paint_rev != 0u64 {
                return 26;
            }
        }
        Option.None() => { return 27; }
    };
    if !host_uncred.driver.dirty_layout || !host_uncred.driver.dirty_paint || !host_uncred.driver.pending_wake {
        return 28;
    }

    // 4. Prepare frame B covering the new paint_dirty_rev (2) -> submit via simplified `host.present_frame(B.surface^)`:
    //    MUST clear BOTH dirty_paint AND pending_wake!
    var dl_b = zui_2d.DrawList.new();
    dl_b.fill_rect(
        zui_abi.RectF.new(0.0, 0.0, 96.0, 72.0),
        zui_abi.CornerRadiiF.zero(),
        zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(50u8, 190u8, 110u8)),
    );
    var frame_b = host.prepare_software_surface(96, 72);
    frame_b.surface.rasterize(dl_b^);
    if !frame_b.surface.credential.valid || frame_b.surface.credential.covered_paint_rev != 2u64 {
        return 29;
    }
    let pkt_b = host.present_frame(frame_b.surface^) match {
        Option.Some(p) => p,
        Option.None() => { return 30; }
    };
    if pkt_b.candidate.covered_paint_rev != 2u64 || pkt_b.candidate.output_seq != frame_b.candidate.output_seq {
        return 31;
    }
    if host.driver.dirty_layout || host.driver.dirty_paint || host.driver.pending_wake {
        return 32;
    }
    if host.frames_presented != 4 { return 33; }
    return 0;
}

// Round-8 Win32 Host Font Adapter Test (ZERO dlopen/dlsym/dlclose).
pub fn test_r8_win32_font_adapter_discovers_windows_fonts_without_dlopen() -> i32 {
    let specs = win32.discover_win32_system_fonts();
    if specs.len() < 5 { return 1; }

    var has_segoe = false;
    var has_msyh_ttc = false;
    var has_msyh_ttf = false;
    var has_simhei = false;
    var has_consola = false;
    var i: i64 = 0;
    let sl = specs.as_slice();
    while i < sl.len() {
        let p = sl[i].path.as_slice();
        if bytes_eq_local(p, "C:\\Windows\\Fonts\\segoeui.ttf") { has_segoe = true; }
        if bytes_eq_local(p, "C:\\Windows\\Fonts\\msyh.ttc") { has_msyh_ttc = true; }
        if bytes_eq_local(p, "C:\\Windows\\Fonts\\msyh.ttf") { has_msyh_ttf = true; }
        if bytes_eq_local(p, "C:\\Windows\\Fonts\\simhei.ttf") { has_simhei = true; }
        if bytes_eq_local(p, "C:\\Windows\\Fonts\\consola.ttf") { has_consola = true; }
        i += 1;
    }
    if !has_segoe || !has_msyh_ttc || !has_msyh_ttf || !has_simhei || !has_consola {
        return 2;
    }

    var reg = win32.create_win32_font_registry();
    // Native Windows font rasterizer is not injected yet -> has_freetype == false, procedural fallback registered.
    if reg.has_freetype() || reg.has_harfbuzz() { return 3; }
    if reg.face_count() < 1 { return 4; }
    reg.resolve_font_for_codepoint(0x4E2Du32, 400u16, false) match {
        Option.Some(_) => {}
        Option.None() => { return 5; }
    };
    return 0;
}

// Round-8 Win32 Native Window OS-Boundary & Honest Capability Probe Test.
pub fn test_r8_win32_native_window_interface_blit_desc_and_honest_probe() -> i32 {
    let probe = win32.Win32StandaloneWindowHost.probe_runtime_availability();
    if probe.available { return 1; }
    if !probe.status.eq(win32.Win32OsWindowStatus.NotAvailableOnNonWindowsHost) { return 2; }
    if probe.status.is_live() { return 3; }
    if string.byte_len(probe.diagnostic^) == 0 { return 4; }
    if win32.Win32StandaloneWindowHost.live_window_runtime_available() { return 5; }

    let cfg = win32.Win32NativeWindowConfig.desktop_default("ZUI Replay Inspector", 96.0, 72.0);
    if !cfg.is_valid() || !cfg.per_monitor_dpi_v2 { return 6; }

    let st = win32.Win32StandaloneWindowHost.probe_native_window_state(cfg^);
    if st.is_live_hwnd() || st.hwnd != 0u64 || st.hdc != 0u64 { return 7; }
    if !st.status.eq(win32.Win32OsWindowStatus.NotAvailableOnNonWindowsHost) { return 8; }
    if st.client_width_px != 96 || st.client_height_px != 72 { return 9; }

    // try_open_with_config MUST honestly reject on Linux without faking an HWND.
    win32.Win32StandaloneWindowHost.try_open_with_config(1u64, cfg) match {
        .ok(_) => { return 10; }
        .err(e) => {
            e match {
                win32.Win32WindowOpenError.UnsupportedNonWindowsHost => {}
                _ => { return 11; }
            };
        }
    };

    // Package a prepared DIB and verify Win32DibPresentBlitDesc is StretchDIBits-ready!
    var host = win32.Win32Host.new(1u64, 96.0, 72.0, 96u32);
    var dl = zui_2d.DrawList.new();
    dl.fill_rect(
        zui_abi.RectF.new(0.0, 0.0, 96.0, 72.0),
        zui_abi.CornerRadiiF.zero(),
        zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(30u8, 120u8, 210u8)),
    );
    var prep = host.prepare_software_surface(96, 72);
    prep.surface.rasterize(dl^);
    let pkg = host.package_dib_checked(prep.candidate, prep.surface^);
    if !pkg.0.is_accepted() { return 12; }
    let pkt = pkg.1 match {
        Option.Some(p) => p,
        Option.None() => { return 13; }
    };
    let blit = st.prepare_stretch_dibits_blit(pkt^) match {
        Option.Some(d) => d,
        Option.None() => { return 14; }
    };
    if !blit.is_ready_for_stretch_dibits() { return 15; }
    if blit.header.bi_width != 96 || blit.header.bi_height != -72 || blit.bgra_byte_len != 96 * 72 * 4 {
        return 16;
    }
    if blit.candidate.output_seq != prep.candidate.output_seq || blit.checksum != pkt.checksum {
        return 17;
    }
    // Commit via embedded packet candidate (`present_packaged_dib`) succeeds cleanly!
    if !host.present_packaged_dib(pkt).is_accepted() { return 18; }
    if host.frames_presented != 1 || host.driver.dirty_layout || host.driver.dirty_paint || host.driver.pending_wake {
        return 19;
    }
    return 0;
}

// Round-9 GPT-6 UI-3 P1 Counterexamples:
// 1. `A = prepare_software_surface() -> mark_paint_dirty() -> B = prepare_software_surface()`:
//    confirms seqs are 1, 2; `A -> B` both succeed; `B -> A` accepts ONLY B!
// 2. `red A (seq 11) + cand B (seq 12)` rejected at BOTH `package_dib_checked` AND `present_dib_packet`
//    (including forged `present_software_to_dib_with_candidate(A, cand_B)`!), leaving
//    `dirty_paint == true`, `pending_wake == true`, `frames_presented` untouched ->
//    then real blue `B (seq 12)` SUCCEEDS!
pub fn test_r9_win32_seq_reservation_and_pixel_credential_integrity() -> i32 {
    var dl_red = zui_2d.DrawList.new();
    dl_red.fill_rect(
        zui_abi.RectF.new(0.0, 0.0, 96.0, 72.0),
        zui_abi.CornerRadiiF.zero(),
        zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(220u8, 40u8, 40u8)),
    );
    var dl_blue = zui_2d.DrawList.new();
    dl_blue.fill_rect(
        zui_abi.RectF.new(0.0, 0.0, 96.0, 72.0),
        zui_abi.CornerRadiiF.zero(),
        zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(40u8, 90u8, 225u8)),
    );

    // --- Counterexample 1a: A -> B both succeed (seqs 1, 2) ---
    var h1 = win32.Win32Host.new(1u64, 96.0, 72.0, 96u32);
    var a1 = h1.prepare_software_surface(96, 72);
    a1.surface.rasterize(dl_red^);
    h1.driver.mark_paint_dirty();
    var b1 = h1.prepare_software_surface(96, 72);
    b1.surface.rasterize(dl_blue^);

    if a1.candidate.output_seq != 1u64 || a1.surface.credential.output_seq != 1u64 { return 1; }
    if b1.candidate.output_seq != 2u64 || b1.surface.credential.output_seq != 2u64 { return 2; }
    let red_csum = a1.surface.checksum_u64();
    let blue_csum = b1.surface.checksum_u64();
    if red_csum == blue_csum { return 3; }

    let res_a1 = h1.present_frame_checked(a1.candidate, a1.surface^);
    if !res_a1.0.is_accepted() || h1.frames_presented != 1 || h1.last_dib_checksum != red_csum { return 4; }
    if !h1.driver.dirty_paint || !h1.driver.pending_wake { return 5; }

    let res_b1 = h1.present_frame_checked(b1.candidate, b1.surface^);
    if !res_b1.0.is_accepted() || h1.frames_presented != 2 || h1.last_dib_checksum != blue_csum { return 6; }
    if h1.driver.dirty_layout || h1.driver.dirty_paint || h1.driver.pending_wake { return 7; }

    // --- Counterexample 1b: B -> A accepts ONLY B ---
    var h2 = win32.Win32Host.new(2u64, 96.0, 72.0, 96u32);
    var a2 = h2.prepare_software_surface(96, 72);
    a2.surface.rasterize(dl_red^);
    h2.driver.mark_paint_dirty();
    var b2 = h2.prepare_software_surface(96, 72);
    b2.surface.rasterize(dl_blue^);

    if a2.candidate.output_seq != 1u64 || b2.candidate.output_seq != 2u64 { return 8; }
    let res_b2 = h2.present_frame_checked(b2.candidate, b2.surface^);
    if !res_b2.0.is_accepted() || h2.frames_presented != 1 || h2.last_dib_checksum != blue_csum { return 9; }
    if h2.driver.dirty_layout || h2.driver.dirty_paint || h2.driver.pending_wake { return 10; }

    let res_a2 = h2.present_frame_checked(a2.candidate, a2.surface^);
    if !res_a2.0.eq(zui_host.PresentOutcome.RejectedStaleEnv) { return 11; }
    res_a2.1 match { Option.None() => {} Option.Some(_) => { return 12; } };
    if h2.frames_presented != 1 || h2.last_dib_checksum != blue_csum { return 13; }
    if h2.driver.dirty_layout || h2.driver.dirty_paint || h2.driver.pending_wake { return 14; }

    // --- Counterexample 2: red A (seq 11) + cand B (seq 12) rejected at BOTH package_dib_checked AND present_dib_packet ---
    var h3 = win32.Win32Host.new(3u64, 96.0, 72.0, 96u32);
    var k: i64 = 0;
    while k < 10 {
        let _ = h3.allocate_output_seq();
        k += 1;
    }
    var red_a = h3.prepare_software_surface(96, 72);
    red_a.surface.rasterize(dl_red^);
    h3.driver.mark_paint_dirty();
    var blue_b = h3.prepare_software_surface(96, 72);
    blue_b.surface.rasterize(dl_blue^);

    if red_a.candidate.output_seq != 11u64 || red_a.surface.credential.output_seq != 11u64 { return 15; }
    if blue_b.candidate.output_seq != 12u64 || blue_b.surface.credential.output_seq != 12u64 { return 16; }

    // 2a. Reject red A + cand B at `package_dib_checked`
    let bad_pkg = h3.package_dib_checked(blue_b.candidate, red_a.surface^);
    if !bad_pkg.0.eq(zui_host.PresentOutcome.RejectedStaleEnv) { return 17; }
    bad_pkg.1 match { Option.None() => {} Option.Some(_) => { return 18; } };
    if !h3.driver.dirty_paint || !h3.driver.pending_wake || h3.frames_presented != 0 { return 19; }

    // 2b. Reject legitimately packaged red A submitted with cand B at `present_dib_packet`
    let pkg_red = h3.package_dib_checked(red_a.candidate, red_a.surface^);
    if !pkg_red.0.is_accepted() { return 20; }
    let pkt_red = pkg_red.1 match { Option.Some(p) => p, Option.None() => { return 21; } };
    let bad_commit1 = h3.present_dib_packet(blue_b.candidate, pkt_red);
    if !bad_commit1.eq(zui_host.PresentOutcome.RejectedStaleEnv) { return 22; }
    if !h3.driver.dirty_paint || !h3.driver.pending_wake || h3.frames_presented != 0 { return 23; }

    // 2c. Reject forged Win32DibPacket (red A pixels relabeled with cand B via present_software_to_dib_with_candidate)
    let pkt_forged = win32.present_software_to_dib_with_candidate(red_a.surface^, blue_b.candidate);
    let bad_commit2 = h3.present_dib_packet(blue_b.candidate, pkt_forged);
    if !bad_commit2.eq(zui_host.PresentOutcome.RejectedStaleEnv) { return 24; }
    if !h3.driver.dirty_paint || !h3.driver.pending_wake || h3.frames_presented != 0 { return 25; }

    let pkt_forged2 = win32.present_software_to_dib_with_candidate(red_a.surface^, blue_b.candidate);
    let bad_commit3 = h3.present_packaged_dib(pkt_forged2);
    if !bad_commit3.eq(zui_host.PresentOutcome.RejectedStaleEnv) { return 26; }
    if !h3.driver.dirty_paint || !h3.driver.pending_wake || h3.frames_presented != 0 { return 27; }

    // 2d. Also verify same-dirty-rev seq mismatch (NO mark_paint_dirty between frames) is rejected!
    var h4 = win32.Win32Host.new(4u64, 96.0, 72.0, 96u32);
    var s_a = h4.prepare_software_surface(96, 72);
    s_a.surface.rasterize(dl_red^);
    var s_b = h4.prepare_software_surface(96, 72);
    s_b.surface.rasterize(dl_blue^);
    let bad_same_rev = h4.package_dib_checked(s_b.candidate, s_a.surface^);
    if !bad_same_rev.0.eq(zui_host.PresentOutcome.RejectedStaleEnv) { return 28; }

    // 2e. Now real blue B (seq 12) SUCCEEDS cleanly and clears dirty_paint & pending_wake!
    let ok_pkg = h3.package_dib_checked(blue_b.candidate, blue_b.surface^);
    if !ok_pkg.0.is_accepted() { return 29; }
    let pkt_blue = ok_pkg.1 match { Option.Some(p) => p, Option.None() => { return 30; } };
    let ok_commit = h3.present_dib_packet(blue_b.candidate, pkt_blue);
    if !ok_commit.is_accepted() { return 31; }
    if h3.frames_presented != 1 || h3.last_dib_checksum != blue_csum { return 32; }
    if h3.driver.dirty_layout || h3.driver.dirty_paint || h3.driver.pending_wake { return 33; }
    return 0;
}

// Round-9 OS-Agnostic Win32 Message Translator Unit Test.
pub fn test_r9_win32_message_translator() -> i32 {
    // 1. Mouse messages (WM_MOUSEMOVE, WM_LBUTTONDOWN, WM_LBUTTONUP) with fractional DPI (1.5x) & modifiers
    let lp_pos = win32.win32_pack_lparam(150, 90);
    let pe_move = win32.translate_win32_mouse_msg(512, 12, lp_pos, 1.5, 3u64, 10u64, 1000u64) match {
        Option.Some(p) => p,
        Option.None() => { return 1; }
    };
    let move_ok = pe_move.phase match { zui_abi.PointerPhase.Move => true, _ => false };
    if !move_ok || zui_abi.f64_abs(pe_move.pos.x - 100.0) > 0.01 || zui_abi.f64_abs(pe_move.pos.y - 60.0) > 0.01 {
        return 2;
    }
    if !pe_move.modifiers.shift || !pe_move.modifiers.ctrl || pe_move.env_rev != 3u64 || pe_move.seq_gen != 10u64 {
        return 3;
    }

    let pe_down = win32.translate_win32_mouse_msg(513, 1, lp_pos, 1.0, 3u64, 11u64, 1001u64) match {
        Option.Some(p) => p,
        Option.None() => { return 4; }
    };
    let down_ok = pe_down.phase match { zui_abi.PointerPhase.Down => true, _ => false };
    if !down_ok || pe_down.button_bits != 1u32 || pe_down.pos.x != 150.0 || pe_down.pos.y != 90.0 {
        return 5;
    }

    let pe_up = win32.translate_win32_mouse_msg(514, 0, lp_pos, 1.0, 3u64, 12u64, 1002u64) match {
        Option.Some(p) => p,
        Option.None() => { return 6; }
    };
    let up_ok = pe_up.phase match { zui_abi.PointerPhase.Up => true, _ => false };
    if !up_ok || pe_up.button_bits != 0u32 { return 7; }

    // Non-mouse message returns None
    win32.translate_win32_mouse_msg(256, 0, 0, 1.0, 1u64, 1u64, 0u64) match {
        Option.None() => {}
        Option.Some(_) => { return 8; }
    };

    // 2. Mouse wheel (WM_MOUSEWHEEL=522): -120 (65416 << 16) -> scroll down (+60.0), +120 -> scroll up (-60.0)
    let wh_down = win32.translate_win32_wheel_msg(522, 65416 << 16, lp_pos, 1.0, 3u64, 1003u64) match {
        Option.Some(w) => w,
        Option.None() => { return 9; }
    };
    if zui_abi.f64_abs(wh_down.delta_y - 60.0) > 0.01 { return 10; }
    let wh_up = win32.translate_win32_wheel_msg(522, 120 << 16, lp_pos, 1.0, 3u64, 1004u64) match {
        Option.Some(w) => w,
        Option.None() => { return 11; }
    };
    if zui_abi.f64_abs(wh_up.delta_y - (-60.0)) > 0.01 { return 12; }

    // 3. Keyboard navigation & command keys (WM_KEYDOWN=256)
    let none_mod = zui_abi.Modifiers.none();
    let shift_mod = zui_abi.Modifiers.new(true, false, false, false);
    let ctrl_mod = zui_abi.Modifiers.new(false, true, false, false);

    let k_esc = win32.translate_win32_key_msg(256, 27, 0, none_mod, 1u64) match { Option.Some(k) => k, Option.None() => { return 13; } };
    if !(k_esc.key.intent match { zui_abi.KeyIntent.Cancel => true, _ => false }) || !k_esc.key.pressed { return 14; }

    let k_ret = win32.translate_win32_key_msg(256, 13, 0, none_mod, 2u64) match { Option.Some(k) => k, Option.None() => { return 15; } };
    if !(k_ret.key.intent match { zui_abi.KeyIntent.Confirm => true, _ => false }) { return 16; }

    let k_spc = win32.translate_win32_key_msg(256, 32, 0, none_mod, 3u64) match { Option.Some(k) => k, Option.None() => { return 17; } };
    if !(k_spc.key.intent match { zui_abi.KeyIntent.Space => true, _ => false }) { return 18; }

    let k_bk = win32.translate_win32_key_msg(256, 8, 0, none_mod, 4u64) match { Option.Some(k) => k, Option.None() => { return 19; } };
    if !(k_bk.key.intent match { zui_abi.KeyIntent.Backspace => true, _ => false }) { return 20; }

    let k_tab = win32.translate_win32_key_msg(256, 9, 0, none_mod, 5u64) match { Option.Some(k) => k, Option.None() => { return 21; } };
    if !(k_tab.key.intent match { zui_abi.KeyIntent.TabNext => true, _ => false }) { return 22; }

    let k_stab = win32.translate_win32_key_msg(256, 9, 0, shift_mod, 6u64) match { Option.Some(k) => k, Option.None() => { return 23; } };
    if !(k_stab.key.intent match { zui_abi.KeyIntent.TabPrev => true, _ => false }) { return 24; }

    let k_up = win32.translate_win32_key_msg(256, 38, 0, none_mod, 7u64) match { Option.Some(k) => k, Option.None() => { return 25; } };
    if !(k_up.key.intent match { zui_abi.KeyIntent.ArrowUp => true, _ => false }) { return 26; }

    let k_dn = win32.translate_win32_key_msg(256, 40, 0, none_mod, 8u64) match { Option.Some(k) => k, Option.None() => { return 27; } };
    if !(k_dn.key.intent match { zui_abi.KeyIntent.ArrowDown => true, _ => false }) { return 28; }

    let k_lt = win32.translate_win32_key_msg(256, 37, 0, none_mod, 9u64) match { Option.Some(k) => k, Option.None() => { return 29; } };
    if !(k_lt.key.intent match { zui_abi.KeyIntent.ArrowLeft => true, _ => false }) { return 30; }

    let k_rt = win32.translate_win32_key_msg(256, 39, 0, none_mod, 10u64) match { Option.Some(k) => k, Option.None() => { return 31; } };
    if !(k_rt.key.intent match { zui_abi.KeyIntent.ArrowRight => true, _ => false }) { return 32; }

    // Ctrl+F -> KeyIntent.Find; Ctrl+B -> keysym=98 with ctrl=true
    let k_cf = win32.translate_win32_key_msg(256, 70, 0, ctrl_mod, 11u64) match { Option.Some(k) => k, Option.None() => { return 33; } };
    if !(k_cf.key.intent match { zui_abi.KeyIntent.Find => true, _ => false }) || !k_cf.key.modifiers.ctrl { return 34; }

    let k_cb = win32.translate_win32_key_msg(256, 66, 0, ctrl_mod, 12u64) match { Option.Some(k) => k, Option.None() => { return 35; } };
    if k_cb.keysym != 98u64 || !k_cb.key.modifiers.ctrl { return 36; }

    // 4. WM_CHAR=258 -> UTF-8 text (ASCII + Chinese '中' U+4E2D) & control char filtering
    let ch_zh = win32.translate_win32_key_msg(258, 20013, 0, none_mod, 13u64) match { Option.Some(k) => k, Option.None() => { return 37; } };
    if !bytes_eq_local(ch_zh.text_utf8.as_slice(), "中") { return 38; }

    win32.translate_win32_key_msg(258, 13, 0, none_mod, 14u64) match {
        Option.None() => {}
        Option.Some(_) => { return 39; }
    };

    // 5. Window messages (WM_SIZE=5, WM_CLOSE=16, WM_PAINT=15)
    let lp_sz = win32.win32_pack_lparam(960, 540);
    let sz_ok = win32.translate_win32_window_msg(5, 0, lp_sz) match {
        win32.Win32WindowMsg.Resized(w, h) => w == 960 && h == 540,
        _ => false,
    };
    if !sz_ok { return 40; }
    let cl_ok = win32.translate_win32_window_msg(16, 0, 0) match {
        win32.Win32WindowMsg.CloseRequested => true,
        _ => false,
    };
    if !cl_ok { return 41; }
    return 0;
}

// Round-9 Win32 UTF-16LE Encoder Unit Test (ASCII, CJK titles, Unicode paths, surrogate pairs).
pub fn test_r9_win32_utf16_le_encoder() -> i32 {
    // 1. Empty string -> 2-byte NUL
    let empty_w = win32.encode_utf16_le_nul("");
    if empty_w.len() != 2 || empty_w.as_slice()[0] != 0u8 || empty_w.as_slice()[1] != 0u8 { return 1; }

    // 2. Chinese window title: "ZUI 中文回放检查器 v0.6.2" (18 BMP code units + NUL = 38 bytes)
    let title_w = win32.encode_utf16_le_nul("ZUI 中文回放检查器 v0.6.2");
    let ts = title_w.as_slice();
    if ts.len() != 38 { return 2; }
    // 'Z' (0x005A)
    if ts[0] != 90u8 || ts[1] != 0u8 { return 3; }
    // '中' (U+4E2D -> 0x2D, 0x4E at unit index 4 -> byte offset 8)
    if ts[8] != 45u8 || ts[9] != 78u8 { return 4; }
    // '文' (U+6587 -> 0x87, 0x65 at byte offset 10)
    if ts[10] != 135u8 || ts[11] != 101u8 { return 5; }
    // '器' (U+5668 -> 0x68, 0x56 at unit index 10 -> byte offset 20)
    if ts[20] != 104u8 || ts[21] != 86u8 { return 6; }
    // '2' (0x0032 at unit index 17 -> byte offset 34) + NUL (36, 37)
    if ts[34] != 50u8 || ts[35] != 0u8 || ts[36] != 0u8 || ts[37] != 0u8 { return 7; }

    // 3. Unicode Windows file path: "C:\\测试\\回放.zrec" (13 BMP code units + NUL = 28 bytes)
    let path_w = win32.encode_utf16_le_nul("C:\\测试\\回放.zrec");
    let ps = path_w.as_slice();
    if ps.len() != 28 { return 8; }
    // 'C' (0x43, 0x00), ':' (0x3A, 0x00), '\\' (0x5C, 0x00)
    if ps[0] != 67u8 || ps[1] != 0u8 || ps[4] != 92u8 || ps[5] != 0u8 { return 9; }
    // '测' (U+6D4B -> 0x4B, 0x6D at byte offset 6)
    if ps[6] != 75u8 || ps[7] != 109u8 { return 10; }
    if ps[26] != 0u8 || ps[27] != 0u8 { return 11; }

    // 4. Supplementary-plane emoji "😀" (U+1F600 -> 0xD83D, 0xDE00 + NUL = 6 bytes)
    let emoji_w = win32.encode_utf16_le_nul("😀");
    let es = emoji_w.as_slice();
    if es.len() != 6 { return 12; }
    if es[0] != 61u8 || es[1] != 216u8 || es[2] != 0u8 || es[3] != 222u8 || es[4] != 0u8 || es[5] != 0u8 {
        return 13;
    }

    // 5. UTF-16LE -> UTF-8 decode roundtrip for Win32 path APIs (GetCurrentDirectoryW / GetFullPathNameW)
    let dec_path = win32.decode_utf16_le_units(ps, 13);
    let expected_path = "C:\\测试\\回放.zrec";
    if dec_path.len() != expected_path.len() { return 14; }
    var di: i64 = 0;
    while di < expected_path.len() {
        if dec_path.as_slice()[di] != expected_path[di] { return 15; }
        di += 1;
    }
    let dec_emoji = win32.decode_utf16_le_units(es, 2);
    let expected_emoji = "😀";
    if dec_emoji.len() != expected_emoji.len() { return 16; }
    var ei: i64 = 0;
    while ei < expected_emoji.len() {
        if dec_emoji.as_slice()[ei] != expected_emoji[ei] { return 17; }
        ei += 1;
    }
    return 0;
}

pub fn test_w3_tsf_composition_utf16_acp_and_uia_patterns_liveness() -> i32 {
    // 1. TSF UTF-16 ACP GetSelection + Chinese IME composition (preedit -> commit -> cancel)
    var host = win32.Win32Host.new(1u64, 800.0, 600.0, 144u32);
    let binding = zui_abi.BindingId.new(host.driver.root, 3u32, 1u64, 1u64);
    let sid = host.driver.mint_text_session_id(3u32);
    var ts = zui_host.TextSession.open(sid, binding, "A😀中", 1u64, false);
    var tsf = win32.TsfTextStoreAdapter.new(sid, zui_abi.PointF.new(10.0, 20.0), 1.5);

    if tsf.request_lock(true, false) != win32.ts_s_ok() { return 1; }
    // "A" (1 UTF-16) + "😀" (2 UTF-16) + "中" (1 UTF-16) = 4 UTF-16 code units at caret!
    let sel0 = tsf.get_selection_acp(ts^);
    if sel0.0 != win32.ts_s_ok() || sel0.1 != 4 || sel0.2 != 4 { return 2; }

    // Composition preedit "拼音" with UTF-16 cursor 2 (6 UTF-8 bytes) -> doc_rev stays 1!
    if tsf.update_composition(ts~, "拼音", 2) != win32.ts_s_ok() { return 3; }
    if !ts.preedit_active || ts.preedit_cursor_byte != 6 || ts.doc_rev != 1u64 { return 4; }

    // Reject splitting surrogate pair in preedit cursor!
    if tsf.update_composition(ts~, "😀", 1) != win32.ts_e_invalidpos() { return 5; }

    // Commit composition "汉字" -> single doc_rev bump (2), UTF-16 ACP caret becomes 6!
    if tsf.end_composition_commit(ts~, "汉字") != win32.ts_s_ok() { return 6; }
    if ts.preedit_active || ts.doc_rev != 2u64 { return 7; }
    let sel1 = tsf.get_selection_acp(ts^);
    if sel1.0 != win32.ts_s_ok() || sel1.1 != 6 || sel1.2 != 6 { return 8; }

    // Cancel composition -> preedit cleared without bumping doc_rev!
    if tsf.update_composition(ts~, "未提交", 3) != win32.ts_s_ok() { return 9; }
    if tsf.cancel_composition(ts~) != win32.ts_s_ok() { return 10; }
    if ts.preedit_active || ts.doc_rev != 2u64 { return 11; }
    tsf.release_lock();

    // 2. UIA Toggle / Value / Focus patterns + live property snapshot & stale tree rotation
    let root = zui_abi.RootId.new(1u64, 1u64);
    var tree = zui_host.SemanticsTree.new(root);
    let b_chk = zui_abi.BindingId.new(root, 1u32, 1u64, 1u64);
    var f_chk = zui_host.SemanticsFlags.default_flags();
    f_chk.focusable = true;
    f_chk.checked = true;
    var n_chk = zui_host.SemanticsNode.new(
        20u64, b_chk, zui_host.SemanticsRole.Checkbox, "启用加速", "", f_chk,
        zui_host.act_toggle() | zui_host.act_focus(), 0u64
    );
    n_chk.has_bounds = true;
    n_chk.bounds = zui_abi.RectF.new(10.0, 10.0, 100.0, 24.0);
    tree.push_node(n_chk);

    let b_edit = zui_abi.BindingId.new(root, 2u32, 1u64, 1u64);
    var f_edit = zui_host.SemanticsFlags.default_flags();
    f_edit.focusable = true;
    f_edit.focused = true;
    tree.push_node(zui_host.SemanticsNode.new(
        21u64, b_edit, zui_host.SemanticsRole.TextInput, "输入", "abc", f_edit,
        zui_host.act_set_value() | zui_host.act_focus(), 0u64
    ));
    let _ = tree.publish_snapshot();

    var uia = win32.UiaBridge.new(root);
    uia.sync_from_semantics(tree^);
    let tog_ok = uia.toggle_node(tree^, 20u64, b_chk) match { zui_host.SemanticsActionOutcome.Accepted => true, _ => false };
    let val_ok = uia.set_value_node(tree^, 21u64, b_edit) match { zui_host.SemanticsActionOutcome.Accepted => true, _ => false };
    let foc_ok = uia.set_focus_node(tree^, 20u64, b_chk) match { zui_host.SemanticsActionOutcome.Accepted => true, _ => false };
    if !tog_ok || !val_ok || !foc_ok { return 12; }

    let p_chk = uia.query_node_properties(tree^, 20u64) match { Option.Some(p) => p, Option.None() => { return 13; } };
    if !p_chk.is_live || !p_chk.is_enabled || p_chk.is_offscreen || !p_chk.is_checked || !p_chk.has_toggle_pattern {
        return 14;
    }

    // Rotate tree_gen -> UIA properties flip to !is_live / is_offscreen and Toggle returns RejectedStaleTree!
    tree.rotate_generation();
    let p_stale = uia.query_node_properties(tree^, 20u64) match { Option.Some(p) => p, Option.None() => { return 15; } };
    if p_stale.is_live || p_stale.is_enabled || !p_stale.is_offscreen { return 16; }
    let rej_stale = uia.toggle_node(tree^, 20u64, b_chk) match {
        zui_host.SemanticsActionOutcome.RejectedStaleTree => true,
        _ => false,
    };
    if !rej_stale { return 17; }
    return 0;
}

pub fn test_r22_w3_win32_utf16_cjk_ext_b_surrogate_and_lone_surrogates() -> i32 {
    // 1. BMP CJK + supplementary emoji + CJK Extension B (U+20000 '𠀀' = UTF-8 F0 A0 80 80, UTF-16LE D840 DC00)
    let sample = "高刷新渲染剪贴板😀𠀀";
    let wide = win32.encode_utf16_le_nul(sample);
    let ws = wide.as_slice();
    // 8 BMP CJK (8 units) + 😀 (2 units) + 𠀀 (2 units) + NUL (1 unit) = 13 units = 26 bytes!
    if ws.len() != 26 { return 1; }
    // Verify NUL terminator
    if ws[24] != 0u8 || ws[25] != 0u8 { return 2; }
    // Verify U+20000 surrogate pair at unit indices 10..12 (byte offsets 20..24): 0xD840 (0x40, 0xD8), 0xDC00 (0x00, 0xDC)
    if ws[20] != 64u8 || ws[21] != 216u8 || ws[22] != 0u8 || ws[23] != 220u8 { return 3; }

    let rt = win32.decode_utf16_le_nul(ws);
    if !bytes_eq_local(rt.as_slice(), sample) { return 4; }

    // 2. Malformed lone high surrogate (0xD83D) followed by 'A' (0x0041) -> U+FFFD + "A"
    var bad_hi: Vec<u8> = Vec.new();
    bad_hi.push(61u8); bad_hi.push(216u8); // 0xD83D (lone high surrogate)
    bad_hi.push(65u8); bad_hi.push(0u8);   // 'A'
    bad_hi.push(0u8);  bad_hi.push(0u8);   // NUL
    let dec_hi = win32.decode_utf16_le_nul(bad_hi.as_slice());
    // U+FFFD = EF BF BD + 'A' (41)
    let dh = dec_hi.as_slice();
    if dh.len() != 4 || dh[0] != 239u8 || dh[1] != 191u8 || dh[2] != 189u8 || dh[3] != 65u8 { return 5; }

    // 3. Malformed lone low surrogate (0xDE00) + trailing lone high surrogate (0xD800) -> U+FFFD + U+FFFD
    var bad_both: Vec<u8> = Vec.new();
    bad_both.push(0u8); bad_both.push(222u8); // 0xDE00
    bad_both.push(0u8); bad_both.push(216u8); // 0xD800
    bad_both.push(0u8); bad_both.push(0u8);   // NUL
    let dec_both = win32.decode_utf16_le_nul(bad_both.as_slice());
    let db = dec_both.as_slice();
    if db.len() != 6 || db[0] != 239u8 || db[1] != 191u8 || db[2] != 189u8 || db[3] != 239u8 || db[4] != 191u8 || db[5] != 189u8 {
        return 6;
    }

    // 4. CF_UNICODETEXT stops strictly at first NUL even if trailing junk follows in HGLOBAL buffer!
    var with_tail: Vec<u8> = Vec.new();
    with_tail.push(45u8); with_tail.push(78u8); // '中' (U+4E2D)
    with_tail.push(0u8);  with_tail.push(0u8);  // NUL
    with_tail.push(88u8); with_tail.push(0u8);  // trailing 'X' after NUL
    let dec_nul = win32.win32_clipboard_decode_cf_unicodetext(with_tail.as_slice());
    if !bytes_eq_local(dec_nul.as_slice(), "中") { return 7; }
    return 0;
}

pub fn test_r22_w3_win32_wm_char_surrogate_pair_and_vk_shortcuts() -> i32 {
    var acc = win32.Win32CharSurrogateAccumulator.new();
    let none_mod = zui_abi.Modifiers.none();
    let ctrl_mod = zui_abi.Modifiers.new(false, true, false, false);
    let shift_mod = zui_abi.Modifiers.new(true, false, false, false);

    // 1. WM_CHAR high surrogate 0xD83D (55357) stashes and emits None; low surrogate 0xDE00 (56832) emits "😀"!
    win32.translate_win32_key_msg_stateful(acc~, win32.wm_char(), 55357, 0, none_mod, 100u64) match {
        Option.None() => {}
        Option.Some(_) => { return 1; }
    };
    if acc.pending_high_surrogate != 55357u32 { return 2; }

    let emoji_ki = win32.translate_win32_key_msg_stateful(acc~, win32.wm_char(), 56832, 0, none_mod, 101u64) match {
        Option.Some(k) => k,
        Option.None() => { return 3; }
    };
    if !bytes_eq_local(emoji_ki.text_utf8.as_slice(), "😀")
        || emoji_ki.keysym != 128512u64
        || acc.pending_high_surrogate != 0u32
        || acc.assembled_pairs_count != 1u64
    {
        return 4;
    }

    // 2. CJK Extension B (U+20000 '𠀀'): 0xD840 (55360) + 0xDC00 (56320) -> "𠀀"
    win32.translate_win32_key_msg_stateful(acc~, win32.wm_char(), 55360, 0, none_mod, 102u64) match {
        Option.None() => {}
        Option.Some(_) => { return 5; }
    };
    let extb_ki = win32.translate_win32_key_msg_stateful(acc~, win32.wm_char(), 56320, 0, none_mod, 103u64) match {
        Option.Some(k) => k,
        Option.None() => { return 6; }
    };
    if !bytes_eq_local(extb_ki.text_utf8.as_slice(), "𠀀") || acc.assembled_pairs_count != 2u64 { return 7; }

    // 3. Orphan low surrogate (0xDC00) -> emits U+FFFD & counts malformed
    let orph_ki = win32.translate_win32_key_msg_stateful(acc~, win32.wm_char(), 56320, 0, none_mod, 104u64) match {
        Option.Some(k) => k,
        Option.None() => { return 8; }
    };
    let os = orph_ki.text_utf8.as_slice();
    if os.len() != 3 || os[0] != 239u8 || os[1] != 191u8 || os[2] != 189u8 || acc.malformed_surrogates_count != 1u64 {
        return 9;
    }

    // 4. Unpaired high surrogate followed by BMP '中' (0x4E2D = 20013) -> clears stale high & emits "中"
    let _ = win32.translate_win32_key_msg_stateful(acc~, win32.wm_char(), 55357, 0, none_mod, 105u64);
    let zh_ki = win32.translate_win32_key_msg_stateful(acc~, win32.wm_char(), 20013, 0, none_mod, 106u64) match {
        Option.Some(k) => k,
        Option.None() => { return 10; }
    };
    if !bytes_eq_local(zh_ki.text_utf8.as_slice(), "中") || acc.malformed_surrogates_count != 2u64 { return 11; }

    // 5. Verify virtual keys (HOME, END, DELETE, Shift+Tab) & Ctrl+C/V/X/A/Z/Y
    let k_home = win32.translate_win32_key_msg_stateful(acc~, win32.wm_keydown(), 36, 0, none_mod, 107u64) match {
        Option.Some(k) => k, Option.None() => { return 12; }
    };
    if !(k_home.key.intent match { zui_abi.KeyIntent.Home => true, _ => false }) { return 13; }
    let k_end = win32.translate_win32_key_msg_stateful(acc~, win32.wm_keydown(), 35, 0, none_mod, 108u64) match {
        Option.Some(k) => k, Option.None() => { return 14; }
    };
    if !(k_end.key.intent match { zui_abi.KeyIntent.End => true, _ => false }) { return 15; }
    let k_del = win32.translate_win32_key_msg_stateful(acc~, win32.wm_keydown(), 46, 0, none_mod, 109u64) match {
        Option.Some(k) => k, Option.None() => { return 16; }
    };
    if !(k_del.key.intent match { zui_abi.KeyIntent.Delete => true, _ => false }) { return 17; }
    let k_stab = win32.translate_win32_key_msg_stateful(acc~, win32.wm_keydown(), 9, 0, shift_mod, 110u64) match {
        Option.Some(k) => k, Option.None() => { return 18; }
    };
    if !(k_stab.key.intent match { zui_abi.KeyIntent.TabPrev => true, _ => false }) { return 19; }

    let k_cc = win32.translate_win32_key_msg_stateful(acc~, win32.wm_keydown(), 67, 0, ctrl_mod, 111u64) match {
        Option.Some(k) => k, Option.None() => { return 20; }
    };
    if !(k_cc.key.intent match { zui_abi.KeyIntent.Copy => true, _ => false }) { return 21; }
    let k_cv = win32.translate_win32_key_msg_stateful(acc~, win32.wm_keydown(), 86, 0, ctrl_mod, 112u64) match {
        Option.Some(k) => k, Option.None() => { return 22; }
    };
    if !(k_cv.key.intent match { zui_abi.KeyIntent.Paste => true, _ => false }) { return 23; }
    let k_cx = win32.translate_win32_key_msg_stateful(acc~, win32.wm_keydown(), 88, 0, ctrl_mod, 113u64) match {
        Option.Some(k) => k, Option.None() => { return 24; }
    };
    if !(k_cx.key.intent match { zui_abi.KeyIntent.Cut => true, _ => false }) { return 25; }
    let k_ca = win32.translate_win32_key_msg_stateful(acc~, win32.wm_keydown(), 65, 0, ctrl_mod, 114u64) match {
        Option.Some(k) => k, Option.None() => { return 26; }
    };
    if !(k_ca.key.intent match { zui_abi.KeyIntent.SelectAll => true, _ => false }) { return 27; }
    let k_cz = win32.translate_win32_key_msg_stateful(acc~, win32.wm_keydown(), 90, 0, ctrl_mod, 115u64) match {
        Option.Some(k) => k, Option.None() => { return 28; }
    };
    if !(k_cz.key.intent match { zui_abi.KeyIntent.Undo => true, _ => false }) { return 29; }
    return 0;
}

pub fn test_r22_w3_win32_wm_ime_composition_preedit_commit_cancel() -> i32 {
    var host = win32.Win32Host.new(1u64, 960.0, 540.0, 96u32);
    let binding = zui_abi.BindingId.new(host.driver.root, 7u32, 1u64, 1u64);
    let sid = host.driver.mint_text_session_id(7u32);
    var ts = zui_host.TextSession.open(sid, binding, "前", 1u64, false);
    var ime = win32.Win32ImeCompositionState.new();
    var req_seq: u64 = 1u64;

    // 1. WM_IME_STARTCOMPOSITION
    let ev_start = ime.on_start_composition();
    if !ev_start.kind.eq(win32.Win32ImeEventKind.StartComposition) || !ime.composing { return 1; }

    // 2. WM_IME_COMPOSITION(GCS_COMPSTR | GCS_CURSORPOS) with UTF-16LE "拼音" (2 UTF-16 units) -> UpdatePreedit
    let w_pre1 = win32.encode_utf16_le_nul("拼音");
    let ev_pre1 = ime.on_composition_utf16(
        win32.gcs_compstr() | win32.gcs_cursorpos(),
        w_pre1.as_slice(),
        2,
        2,
        "",
        0,
    );
    if !ev_pre1.kind.eq(win32.Win32ImeEventKind.UpdatePreedit)
        || !bytes_eq_local(ev_pre1.preedit_utf8.as_slice(), "拼音")
        || ev_pre1.preedit_cursor_utf8_byte != 6
    {
        return 2;
    }
    let st_pre1 = ime.apply_to_text_session(ts~, sid, req_seq~, ev_pre1^);
    if !(st_pre1 match { zui_host.EditStatus.Accepted => true, _ => false })
        || !ts.preedit_active
        || !bytes_eq_local(ts.preedit_bytes(), "拼音")
        || ts.doc_rev != 1u64
    {
        return 3;
    }

    // 3. Simultaneous GCS_RESULTSTR | GCS_COMPSTR -> CommitAndPreedit ("中文" committed + "输入" preedit!)
    let w_res1 = win32.encode_utf16_le_nul("中文");
    let w_pre2 = win32.encode_utf16_le_nul("输入");
    let ev_both = ime.on_composition_utf16(
        win32.gcs_resultstr() | win32.gcs_compstr() | win32.gcs_cursorpos(),
        w_pre2.as_slice(),
        2,
        1,
        w_res1.as_slice(),
        2,
    );
    if !ev_both.kind.eq(win32.Win32ImeEventKind.CommitAndPreedit)
        || !bytes_eq_local(ev_both.result_utf8.as_slice(), "中文")
        || !bytes_eq_local(ev_both.preedit_utf8.as_slice(), "输入")
        || ev_both.preedit_cursor_utf8_byte != 3
    {
        return 4;
    }
    let st_both = ime.apply_to_text_session(ts~, sid, req_seq~, ev_both^);
    if !(st_both match { zui_host.EditStatus.Accepted => true, _ => false })
        || !bytes_eq_local(ts.committed_bytes(), "前中文")
        || !ts.preedit_active
        || !bytes_eq_local(ts.preedit_bytes(), "输入")
        || ts.doc_rev != 2u64
    {
        return 5;
    }

    // 4. Final GCS_RESULTSTR commit ("法") -> committed text becomes "前中文法", preedit cleared!
    let w_res2 = win32.encode_utf16_le_nul("法");
    let ev_commit = ime.on_composition_utf16(win32.gcs_resultstr(), "", 0, 0, w_res2.as_slice(), 1);
    if !ev_commit.kind.eq(win32.Win32ImeEventKind.CommitResult) { return 6; }
    let _ = ime.apply_to_text_session(ts~, sid, req_seq~, ev_commit^);
    if ts.preedit_active || !bytes_eq_local(ts.committed_bytes(), "前中文法") || ts.doc_rev != 3u64 { return 7; }

    let ev_end_ok = ime.on_end_composition();
    if !ev_end_ok.kind.eq(win32.Win32ImeEventKind.EndComposition) || ime.composing { return 8; }

    // 5. Cancel sequence: preedit "取消中" -> WM_IME_COMPOSITION(lParam=0) cancels cleanly without bumping doc_rev!
    let _ = ime.on_start_composition();
    let w_pre3 = win32.encode_utf16_le_nul("取消中");
    let ev_pre3 = ime.on_composition_utf16(win32.gcs_compstr(), w_pre3.as_slice(), 3, 3, "", 0);
    let _ = ime.apply_to_text_session(ts~, sid, req_seq~, ev_pre3^);
    if !ts.preedit_active { return 9; }

    let ev_cancel1 = ime.on_composition_utf16(0u32, "", 0, 0, "", 0);
    if !ev_cancel1.kind.eq(win32.Win32ImeEventKind.CancelComposition) { return 10; }
    let _ = ime.apply_to_text_session(ts~, sid, req_seq~, ev_cancel1^);
    if ts.preedit_active || !bytes_eq_local(ts.committed_bytes(), "前中文法") || ts.doc_rev != 3u64 { return 11; }

    // 6. Uncommitted preedit ended by WM_IME_ENDCOMPOSITION -> CancelComposition without auto-committing!
    let ev_pre4 = ime.on_composition_utf16(win32.gcs_compstr(), w_pre3.as_slice(), 3, 3, "", 0);
    let _ = ime.apply_to_text_session(ts~, sid, req_seq~, ev_pre4^);
    let ev_cancel2 = ime.on_end_composition();
    if !ev_cancel2.kind.eq(win32.Win32ImeEventKind.CancelComposition) { return 12; }
    let _ = ime.apply_to_text_session(ts~, sid, req_seq~, ev_cancel2^);
    if ts.preedit_active || !bytes_eq_local(ts.committed_bytes(), "前中文法") || ts.doc_rev != 3u64 { return 13; }
    if ime.commits_count != 2u64 || ime.cancels_count != 2u64 { return 14; }
    return 0;
}

pub fn test_r22_w3_win32_wm_dpichanged_and_token_guarded_cf_unicodetext_clipboard() -> i32 {
    // 1. WM_DPICHANGED at 125% (120 DPI), 150% (144 DPI), and 200% (192 DPI)
    var host = win32.Win32Host.new(1u64, 800.0, 600.0, 96u32);
    let rev0 = host.driver.env.rev;

    // 125% (120 DPI): wParam = (120 << 16) | 120, suggested rect = 1000x750 px -> 800x600 logical
    let ev125 = win32.translate_win32_dpi_changed((120 << 16) | 120, 100, 80, 1100, 830);
    if ev125.dpi_x != 120u32 || ev125.dpi_y != 120u32 || zui_abi.f64_abs(ev125.scale - 1.25) > 0.0001 { return 1; }
    if zui_abi.f64_abs(ev125.logical_w - 800.0) > 0.01 || zui_abi.f64_abs(ev125.logical_h - 600.0) > 0.01 { return 2; }
    host.apply_dpi_change_event(ev125);
    if host.dpi.dpi_x != 120u32 || zui_abi.f64_abs(host.driver.env.scale - 1.25) > 0.0001 || host.driver.env.rev <= rev0 {
        return 3;
    }

    // 150% (144 DPI): suggested rect = 1200x900 px -> 800x600 logical
    let ev150 = win32.translate_win32_dpi_changed((144 << 16) | 144, 0, 0, 1200, 900);
    if zui_abi.f64_abs(ev150.scale - 1.5) > 0.0001 || zui_abi.f64_abs(ev150.logical_w - 800.0) > 0.01 { return 4; }
    host.apply_dpi_change_event(ev150);
    if host.dpi.dpi_x != 144u32 || zui_abi.f64_abs(host.driver.env.scale - 1.5) > 0.0001 { return 5; }

    // 200% (192 DPI): suggested rect = 1600x1200 px -> 800x600 logical
    let ev200 = win32.translate_win32_dpi_changed((192 << 16) | 192, 50, 50, 1650, 1250);
    if zui_abi.f64_abs(ev200.scale - 2.0) > 0.0001 || ev200.suggested_rect_px.w != 1600 || ev200.suggested_rect_px.h != 1200 {
        return 6;
    }
    host.apply_dpi_change_event(ev200);
    if host.dpi.dpi_x != 192u32 || zui_abi.f64_abs(host.driver.env.scale - 2.0) > 0.0001 { return 7; }

    // 2. Token-guarded CF_UNICODETEXT clipboard write -> read roundtrip (CJK + emoji surrogate pair)
    let gesture = host.driver.mint_gesture_token(5000u64);
    let w_rcpt = host.request_clipboard_write(gesture, 10u64, 1u32, 1u64, "高刷新渲染剪贴板🚀");
    let w_pend = w_rcpt.status match { zui_host.ServiceStatus.Pending => true, _ => false };
    if !w_pend { return 8; }

    let (w_tkt, wide_bytes) = host.peek_pending_clipboard_write_utf16le() match {
        Option.Some(p) => p,
        Option.None() => { return 9; }
    };
    if !w_tkt.eq(w_rcpt.ticket) || wide_bytes.len() < 20 { return 10; }
    if !host.driver.services.fulfill(w_tkt, "", true) { return 11; }

    // Read with valid gesture -> fulfill from CF_UNICODETEXT UTF-16LE bytes -> exact UTF-8 payload!
    let r_rcpt = host.request_clipboard_read(gesture, 11u64, 2u32, 1u64);
    let r_tkt = host.peek_pending_clipboard_read_ticket() match {
        Option.Some(t) => t,
        Option.None() => { return 12; }
    };
    if !r_tkt.eq(r_rcpt.ticket) { return 13; }
    if !host.fulfill_clipboard_read_utf16le(r_tkt, wide_bytes.as_slice(), true) { return 14; }
    let got = host.driver.services.read_fulfilled_bytes(r_tkt) match {
        Option.Some(s) => s,
        Option.None() => { return 15; }
    };
    if !bytes_eq_local(string.as_bytes(got^), "高刷新渲染剪贴板🚀") { return 16; }

    // 3. No gesture -> DeniedNoGesture!
    let bad_rcpt = host.request_clipboard_read(zui_abi.GestureToken.none(), 12u64, 3u32, 1u64);
    let denied_no_g = bad_rcpt.status match { zui_host.ServiceStatus.DeniedNoGesture => true, _ => false };
    if !denied_no_g { return 17; }

    // 4. Dead-scope revocation: revoke owner_gen=55 BEFORE CF_UNICODETEXT completion -> ZERO delivery!
    let dead_rcpt = host.request_clipboard_read(gesture, 55u64, 4u32, 1u64);
    host.revoke_clipboard_owner(55u64);
    if host.fulfill_clipboard_read_utf16le(dead_rcpt.ticket, wide_bytes.as_slice(), true) { return 18; }
    let dead_st = host.driver.services.poll_status(dead_rcpt.ticket) match {
        zui_host.ServiceStatus.Revoked => true,
        _ => false,
    };
    if !dead_st || host.driver.services.discarded_stale_completions < 1 { return 19; }
    host.driver.services.read_fulfilled_bytes(dead_rcpt.ticket) match {
        Option.None() => {}
        Option.Some(_) => { return 20; }
    };

    // 5. RootId revocation: revoke_clipboard_root BEFORE completion -> ZERO delivery!
    let root_rcpt = host.request_clipboard_read(gesture, 66u64, 5u32, 1u64);
    let root_id = host.driver.root;
    host.revoke_clipboard_root(root_id);
    if host.fulfill_clipboard_read_utf16le(root_rcpt.ticket, wide_bytes.as_slice(), true) { return 21; }
    let root_st = host.driver.services.poll_status(root_rcpt.ticket) match {
        zui_host.ServiceStatus.Revoked => true,
        _ => false,
    };
    if !root_st { return 22; }
    return 0;
}

// Round-24 Finding 1: Non-destructive Win32 clipboard write ordering & handle cleanup FSM test.
// Verifies every single failure point (`invalid_payload`, `alloc_fail`, `lock_fail`, `open_fail`,
// `empty_fail`, `set_data_fail`) AND `success`, proving:
//  - Old clipboard is NEVER emptied before GlobalAlloc/GlobalLock/Copy/GlobalUnlock/OpenClipboard succeed.
//  - EmptyClipboard() return value is checked (`!= 0`).
//  - Every un-transferred HGLOBAL is freed cleanly; on SetClipboardData success, OS owns it (never freed).
pub fn test_r24_win32_clipboard_write_non_destructive_ordering_and_cleanup() -> i32 {
    let initial_utf8 = "KEEP_ME_旧剪贴板";
    let new_utf8 = "NEW_CLIP_剪贴板🚀";
    let new_wide = win32.win32_clipboard_encode_cf_unicodetext(new_utf8);

    // 1. Invalid payloads (empty, odd length, missing NUL) -> rejected before any Win32 call
    var os_inv = win32.Win32ClipboardWriteMockOs.with_initial_utf8(initial_utf8);
    var bad_unterm: Vec<u8> = Vec.new();
    bad_unterm.push(65u8);
    bad_unterm.push(0u8);
    let out_inv = win32.win32_clipboard_write_utf16le_with_mock(os_inv~, bad_unterm.as_slice());
    if !out_inv.eq(win32.Win32ClipboardWriteOutcome.InvalidPayload)
        || os_inv.trace.len() != 0
        || os_inv.clipboard_emptied
        || os_inv.live_handles != 0
        || os_inv.freed_handles != 0
    {
        return 1;
    }

    // 2. GlobalAlloc failure -> old clipboard 100% untouched, Open/Empty NEVER called, 0 live handles
    var os_alloc = win32.Win32ClipboardWriteMockOs.with_initial_utf8(initial_utf8);
    os_alloc.fail_alloc = true;
    let out_alloc = win32.win32_clipboard_write_utf16le_with_mock(os_alloc~, new_wide.as_slice());
    if !out_alloc.eq(win32.Win32ClipboardWriteOutcome.AllocFailed)
        || os_alloc.clipboard_emptied
        || os_alloc.clipboard_open
        || os_alloc.live_handles != 0
        || os_alloc.freed_handles != 0
        || os_alloc.trace.len() != 1
        || !os_alloc.trace.as_slice()[0].eq(win32.Win32ClipboardWriteStep.GlobalAlloc)
    {
        return 2;
    }
    if !bytes_eq_local(win32.decode_utf16_le_nul(os_alloc.clipboard_bytes.as_slice()).as_slice(), initial_utf8) {
        return 3;
    }

    // 3. GlobalLock failure -> GlobalFree(hmem) called, old clipboard 100% untouched, Open/Empty NEVER called
    var os_lock = win32.Win32ClipboardWriteMockOs.with_initial_utf8(initial_utf8);
    os_lock.fail_lock = true;
    let out_lock = win32.win32_clipboard_write_utf16le_with_mock(os_lock~, new_wide.as_slice());
    if !out_lock.eq(win32.Win32ClipboardWriteOutcome.LockFailed)
        || os_lock.clipboard_emptied
        || os_lock.clipboard_open
        || os_lock.live_handles != 0
        || os_lock.freed_handles != 1
        || os_lock.trace.len() != 3
        || !os_lock.trace.as_slice()[0].eq(win32.Win32ClipboardWriteStep.GlobalAlloc)
        || !os_lock.trace.as_slice()[1].eq(win32.Win32ClipboardWriteStep.GlobalLock)
        || !os_lock.trace.as_slice()[2].eq(win32.Win32ClipboardWriteStep.GlobalFree)
    {
        return 4;
    }
    if !bytes_eq_local(win32.decode_utf16_le_nul(os_lock.clipboard_bytes.as_slice()).as_slice(), initial_utf8) {
        return 5;
    }

    // 4. OpenClipboard failure -> GlobalFree(hmem) called, Empty/Close NEVER called, old clipboard untouched
    var os_open = win32.Win32ClipboardWriteMockOs.with_initial_utf8(initial_utf8);
    os_open.fail_open = true;
    let out_open = win32.win32_clipboard_write_utf16le_with_mock(os_open~, new_wide.as_slice());
    if !out_open.eq(win32.Win32ClipboardWriteOutcome.OpenFailed)
        || os_open.clipboard_emptied
        || os_open.clipboard_open
        || os_open.locked
        || os_open.live_handles != 0
        || os_open.freed_handles != 1
        || os_open.trace.len() != 6
        || !os_open.trace.as_slice()[4].eq(win32.Win32ClipboardWriteStep.OpenClipboard)
        || !os_open.trace.as_slice()[5].eq(win32.Win32ClipboardWriteStep.GlobalFree)
    {
        return 6;
    }
    if !bytes_eq_local(win32.decode_utf16_le_nul(os_open.clipboard_bytes.as_slice()).as_slice(), initial_utf8) {
        return 7;
    }

    // 5. EmptyClipboard failure -> return value checked! GlobalFree(hmem) + CloseClipboard(), old clipboard untouched
    var os_empty = win32.Win32ClipboardWriteMockOs.with_initial_utf8(initial_utf8);
    os_empty.fail_empty = true;
    let out_empty = win32.win32_clipboard_write_utf16le_with_mock(os_empty~, new_wide.as_slice());
    if !out_empty.eq(win32.Win32ClipboardWriteOutcome.EmptyFailed)
        || os_empty.clipboard_emptied
        || os_empty.clipboard_open
        || os_empty.live_handles != 0
        || os_empty.freed_handles != 1
        || os_empty.trace.len() != 8
        || !os_empty.trace.as_slice()[5].eq(win32.Win32ClipboardWriteStep.EmptyClipboard)
        || !os_empty.trace.as_slice()[6].eq(win32.Win32ClipboardWriteStep.GlobalFree)
        || !os_empty.trace.as_slice()[7].eq(win32.Win32ClipboardWriteStep.CloseClipboard)
    {
        return 8;
    }
    if !bytes_eq_local(win32.decode_utf16_le_nul(os_empty.clipboard_bytes.as_slice()).as_slice(), initial_utf8) {
        return 9;
    }

    // 6. SetClipboardData failure -> GlobalFree(hmem) + CloseClipboard(), os_owned_handle == 0
    var os_set = win32.Win32ClipboardWriteMockOs.with_initial_utf8(initial_utf8);
    os_set.fail_set_data = true;
    let out_set = win32.win32_clipboard_write_utf16le_with_mock(os_set~, new_wide.as_slice());
    if !out_set.eq(win32.Win32ClipboardWriteOutcome.SetDataFailed)
        || os_set.clipboard_open
        || os_set.live_handles != 0
        || os_set.freed_handles != 1
        || os_set.os_owned_handle != 0u64
        || os_set.trace.len() != 9
        || !os_set.trace.as_slice()[6].eq(win32.Win32ClipboardWriteStep.SetClipboardData)
        || !os_set.trace.as_slice()[7].eq(win32.Win32ClipboardWriteStep.GlobalFree)
        || !os_set.trace.as_slice()[8].eq(win32.Win32ClipboardWriteStep.CloseClipboard)
    {
        return 10;
    }

    // 7. Full success -> exact safe 8-step order, OS owns handle (freed_handles == 0), new payload committed
    var os_ok = win32.Win32ClipboardWriteMockOs.with_initial_utf8(initial_utf8);
    let out_ok = win32.win32_clipboard_write_utf16le_with_mock(os_ok~, new_wide.as_slice());
    if !out_ok.is_ok()
        || os_ok.clipboard_open
        || !os_ok.clipboard_emptied
        || os_ok.locked
        || os_ok.live_handles != 0
        || os_ok.freed_handles != 0
        || os_ok.os_owned_handle == 0u64
        || os_ok.trace.len() != 8
    {
        return 11;
    }
    let tr = os_ok.trace.as_slice();
    if !tr[0].eq(win32.Win32ClipboardWriteStep.GlobalAlloc)
        || !tr[1].eq(win32.Win32ClipboardWriteStep.GlobalLock)
        || !tr[2].eq(win32.Win32ClipboardWriteStep.CopyBytes)
        || !tr[3].eq(win32.Win32ClipboardWriteStep.GlobalUnlock)
        || !tr[4].eq(win32.Win32ClipboardWriteStep.OpenClipboard)
        || !tr[5].eq(win32.Win32ClipboardWriteStep.EmptyClipboard)
        || !tr[6].eq(win32.Win32ClipboardWriteStep.SetClipboardData)
        || !tr[7].eq(win32.Win32ClipboardWriteStep.CloseClipboard)
    {
        return 12;
    }
    if !bytes_eq_local(win32.decode_utf16_le_nul(os_ok.clipboard_bytes.as_slice()).as_slice(), new_utf8) {
        return 13;
    }
    return 0;
}

// Round-24 Finding 2: Checked Win32 CF_UNICODETEXT NUL-termination & cap validation test.
// Proves >2 MiB (or >max_bytes) payloads without an in-bounds 2-byte-aligned UTF-16LE NUL terminator
// are explicitly rejected with PayloadTooLarge instead of silently pasting a truncated prefix.
pub fn test_r24_win32_clipboard_read_checked_nul_and_cap_rejection() -> i32 {
    // 1. Valid in-bounds NUL-terminated UTF-16LE (CJK + emoji) decodes cleanly
    let ok_wide = win32.encode_utf16_le_nul("检查剪贴板😀");
    let r_ok = win32.win32_clipboard_decode_cf_unicodetext_checked(
        ok_wide.as_slice(),
        ok_wide.len(),
        win32.win32_clipboard_max_utf16_bytes(),
    );
    if !r_ok.is_ok() || !bytes_eq_local(r_ok.utf8_bytes.as_slice(), "检查剪贴板😀") {
        return 1;
    }

    // 2. Empty NUL-only string (`[0x00, 0x00]`) decodes cleanly to ""
    var empty_nul: Vec<u8> = Vec.new();
    empty_nul.push(0u8);
    empty_nul.push(0u8);
    let r_empty = win32.win32_clipboard_decode_cf_unicodetext_checked(empty_nul.as_slice(), 2, 64);
    if !r_empty.is_ok() || r_empty.utf8_bytes.len() != 0 {
        return 2;
    }

    // 3. Over-allocated HGLOBAL (`total_global_size > max_bytes`) WITH an in-bounds NUL succeeds cleanly!
    let r_overall = win32.win32_clipboard_decode_cf_unicodetext_checked(
        ok_wide.as_slice(),
        3 * 1024 * 1024,
        win32.win32_clipboard_max_utf16_bytes(),
    );
    if !r_overall.is_ok() || !bytes_eq_local(r_overall.utf8_bytes.as_slice(), "检查剪贴板😀") {
        return 3;
    }

    // 4. Over-cap (`total_global_size > max_bytes`) WITHOUT an in-bounds UTF-16LE NUL -> PayloadTooLarge!
    //    Also places misaligned adjacent `0x00, 0x00` bytes across a 2-byte boundary (0x0041 followed by 0x4200)
    //    to prove ONLY 2-byte-aligned `0x0000` counts as a UTF-16LE NUL terminator!
    var no_nul_64: Vec<u8> = Vec.new();
    var k: i64 = 0;
    while k < 16 {
        no_nul_64.push(65u8); no_nul_64.push(0u8);  // 0x0041 ('A')
        no_nul_64.push(0u8);  no_nul_64.push(66u8); // 0x4200 (misaligned 0x00 adjacent to previous high byte!)
        k += 1;
    }
    let r_big = win32.win32_clipboard_decode_cf_unicodetext_checked(no_nul_64.as_slice(), 4096, 64);
    if r_big.is_ok() || !r_big.err.eq(win32.Win32ClipboardDecodeError.PayloadTooLarge) || r_big.utf8_bytes.len() != 0 {
        return 4;
    }

    // 5. Within-cap (`total_global_size <= max_bytes`) WITHOUT NUL -> UnterminatedUtf16!
    let r_unterm = win32.win32_clipboard_decode_cf_unicodetext_checked(no_nul_64.as_slice(), 64, 64);
    if r_unterm.is_ok() || !r_unterm.err.eq(win32.Win32ClipboardDecodeError.UnterminatedUtf16) {
        return 5;
    }

    // 6. Odd byte length -> OddByteLength!
    var odd_buf: Vec<u8> = Vec.new();
    odd_buf.push(65u8); odd_buf.push(0u8); odd_buf.push(0u8); odd_buf.push(0u8); odd_buf.push(66u8);
    let r_odd = win32.win32_clipboard_decode_cf_unicodetext_checked(odd_buf.as_slice(), 5, 64);
    if r_odd.is_ok() || !r_odd.err.eq(win32.Win32ClipboardDecodeError.OddByteLength) {
        return 6;
    }

    // 7. UTF-8 expansion exceeding 1 MiB cap (350,000 BMP CJK units = 700,002 UTF-16 bytes <= 2 MiB,
    //    but decodes to 1,050,000 UTF-8 bytes > 1 MiB) -> PayloadTooLarge (never silently dropped)!
    var cjk_big: Vec<u8> = Vec.new();
    let _ = cjk_big.reserve(700002);
    var c: i64 = 0;
    while c < 350000 {
        cjk_big.push(45u8); // '中' (U+4E2D) LE low byte
        cjk_big.push(78u8); // '中' (U+4E2D) LE high byte
        c += 1;
    }
    cjk_big.push(0u8);
    cjk_big.push(0u8);
    let r_utf8_cap = win32.win32_clipboard_decode_cf_unicodetext_checked(
        cjk_big.as_slice(),
        cjk_big.len(),
        win32.win32_clipboard_max_utf16_bytes(),
    );
    if r_utf8_cap.is_ok() || !r_utf8_cap.err.eq(win32.Win32ClipboardDecodeError.PayloadTooLarge) {
        return 7;
    }

    // 8. End-to-end Win32Host ticket rejection: pre-seed os_clipboard_utf8, submit read, fail with PayloadTooLarge
    var host = win32.Win32Host.new(1u64, 800.0, 600.0, 96u32);
    let gesture = host.driver.mint_gesture_token(1000u64);
    let rcpt1 = host.request_clipboard_read(gesture, 10u64, 1u32, 1u64);
    let (ok1, err1) = host.fulfill_clipboard_read_utf16le_checked(
        rcpt1.ticket,
        ok_wide.as_slice(),
        ok_wide.len(),
        win32.win32_clipboard_max_utf16_bytes(),
        true,
    );
    if !ok1 || !err1.is_ok() { return 8; }

    let rcpt2 = host.request_clipboard_read(gesture, 10u64, 1u32, 1u64);
    let (ok2, err2) = host.fulfill_clipboard_read_utf16le_checked(
        rcpt2.ticket,
        no_nul_64.as_slice(),
        4096,
        64,
        true,
    );
    if ok2 || !err2.eq(win32.Win32ClipboardDecodeError.PayloadTooLarge) { return 9; }
    if !host.last_clipboard_read_error.eq(win32.Win32ClipboardDecodeError.PayloadTooLarge) { return 10; }
    let st2_denied = host.driver.services.poll_status(rcpt2.ticket) match {
        zui_host.ServiceStatus.DeniedPermission => true,
        _ => false,
    };
    if !st2_denied { return 11; }
    // Ticket must NEVER return a truncated prefix from read_fulfilled_bytes!
    host.driver.services.read_fulfilled_bytes(rcpt2.ticket) match {
        Option.None() => {}
        Option.Some(_) => { return 12; }
    };
    // Previous cached os_clipboard_utf8 must remain untouched!
    if !bytes_eq_local(string.as_bytes(host.os_clipboard_utf8^), "检查剪贴板😀") {
        return 13;
    }
    return 0;
}

// Round-24 Finding 3: Synchronous WndProc IMM32 extraction & ordered immutable QueuedImeEvent queue test.
// Verifies rapid `Start -> Preedit("zhong") -> Commit("中") + Preedit("wen") -> Commit("文") -> End`
// enqueued synchronously BEFORE the main loop drains preserves exact FIFO order with ZERO dropped
// or duplicated characters.
pub fn test_r24_win32_ime_wndproc_sync_extraction_queue_ordering() -> i32 {
    var host = win32.Win32Host.new(1u64, 960.0, 540.0, 96u32);
    let binding = zui_abi.BindingId.new(host.driver.root, 9u32, 1u64, 1u64);
    let sid = host.driver.mint_text_session_id(9u32);
    var ts = zui_host.TextSession.open(sid, binding, "", 1u64, false);
    var queue = win32.Win32ImeEventQueue.new();
    var ime = win32.Win32ImeCompositionState.new();
    var req_seq: u64 = 1u64;

    // --- Burst 1: rapid Start -> Preedit("zhong") -> Commit("中")+Preedit("wen") -> Commit("文") -> End ---
    // ALL extracted synchronously inside WndProc BEFORE the main loop drains a single event!
    queue.enqueue_start();

    let w_zhong = win32.encode_utf16_le_nul("zhong");
    let n1 = queue.enqueue_composition_utf16(
        win32.gcs_compstr() | win32.gcs_cursorpos(),
        w_zhong.as_slice(),
        5,
        5,
        "",
        0,
    );
    if n1 != 1 { return 1; }

    let w_zhong_han = win32.encode_utf16_le_nul("中");
    let w_wen = win32.encode_utf16_le_nul("wen");
    let n2 = queue.enqueue_composition_utf16(
        win32.gcs_resultstr() | win32.gcs_compstr() | win32.gcs_cursorpos(),
        w_wen.as_slice(),
        3,
        3,
        w_zhong_han.as_slice(),
        1,
    );
    if n2 != 2 { return 2; }

    let w_wen_han = win32.encode_utf16_le_nul("文");
    let n3 = queue.enqueue_composition_utf16(
        win32.gcs_resultstr(),
        "",
        0,
        0,
        w_wen_han.as_slice(),
        1,
    );
    if n3 != 1 { return 3; }

    queue.enqueue_end();

    if queue.pending_len() != 6 || queue.total_enqueued != 6u64 { return 4; }

    // Now drain in exact FIFO order and verify every single step!
    // Step 1: Start
    let q0 = queue.pop_front() match { Option.Some(e) => e, Option.None() => { return 5; } };
    if !q0.kind.eq(win32.QueuedImeEventKind.Start) { return 6; }
    let ev0 = ime.on_queued_event(q0);
    if !ev0.kind.eq(win32.Win32ImeEventKind.StartComposition) || !ime.composing { return 7; }

    // Step 2: Preedit("zhong", cursor=5)
    let q1 = queue.pop_front() match { Option.Some(e) => e, Option.None() => { return 8; } };
    if !q1.kind.eq(win32.QueuedImeEventKind.Preedit)
        || !bytes_eq_local(q1.text_utf8.as_slice(), "zhong")
        || q1.cursor_utf16 != 5
        || q1.cursor_utf8_byte != 5
    {
        return 9;
    }
    let ev1 = ime.on_queued_event(q1);
    let _ = ime.apply_to_text_session(ts~, sid, req_seq~, ev1^);
    if !ts.preedit_active || !bytes_eq_local(ts.preedit_bytes(), "zhong") || ts.doc_rev != 1u64 {
        return 10;
    }

    // Step 3: Commit("中") (MUST come strictly BEFORE Preedit("wen")!)
    let q2 = queue.pop_front() match { Option.Some(e) => e, Option.None() => { return 11; } };
    if !q2.kind.eq(win32.QueuedImeEventKind.Commit) || !bytes_eq_local(q2.text_utf8.as_slice(), "中") {
        return 12;
    }
    let ev2 = ime.on_queued_event(q2);
    let _ = ime.apply_to_text_session(ts~, sid, req_seq~, ev2^);
    if ts.preedit_active || !bytes_eq_local(ts.committed_bytes(), "中") || ts.doc_rev != 2u64 {
        return 13;
    }

    // Step 4: Preedit("wen", cursor=3)
    let q3 = queue.pop_front() match { Option.Some(e) => e, Option.None() => { return 14; } };
    if !q3.kind.eq(win32.QueuedImeEventKind.Preedit)
        || !bytes_eq_local(q3.text_utf8.as_slice(), "wen")
        || q3.cursor_utf8_byte != 3
    {
        return 15;
    }
    let ev3 = ime.on_queued_event(q3);
    let _ = ime.apply_to_text_session(ts~, sid, req_seq~, ev3^);
    if !ts.preedit_active || !bytes_eq_local(ts.preedit_bytes(), "wen") || ts.doc_rev != 2u64 {
        return 16;
    }

    // Step 5: Commit("文") -> committed text becomes exact "中文"
    let q4 = queue.pop_front() match { Option.Some(e) => e, Option.None() => { return 17; } };
    if !q4.kind.eq(win32.QueuedImeEventKind.Commit) || !bytes_eq_local(q4.text_utf8.as_slice(), "文") {
        return 18;
    }
    let ev4 = ime.on_queued_event(q4);
    let _ = ime.apply_to_text_session(ts~, sid, req_seq~, ev4^);
    if ts.preedit_active || !bytes_eq_local(ts.committed_bytes(), "中文") || ts.doc_rev != 3u64 {
        return 19;
    }

    // Step 6: End
    let q5 = queue.pop_front() match { Option.Some(e) => e, Option.None() => { return 20; } };
    if !q5.kind.eq(win32.QueuedImeEventKind.End) { return 21; }
    let ev5 = ime.on_queued_event(q5);
    if !ev5.kind.eq(win32.Win32ImeEventKind.EndComposition) || ime.composing || !queue.is_empty() {
        return 22;
    }

    // --- Burst 2: Supplementary surrogate pair commit + GCS_RESULTSTR|GCS_COMPSTR(empty) + cancel on End ---
    queue.enqueue_start();
    let w_sup = win32.encode_utf16_le_nul("😀𠀀");
    // Simultaneous GCS_RESULTSTR | GCS_COMPSTR with 0 comp_units -> enqueues ONLY Commit (no spurious cancel!)
    let n4 = queue.enqueue_composition_utf16(
        win32.gcs_resultstr() | win32.gcs_compstr(),
        "",
        0,
        0,
        w_sup.as_slice(),
        4,
    );
    if n4 != 1 { return 23; }
    // Start a preedit "未提交" and end without committing -> MUST cancel without auto-committing!
    let w_uncom = win32.encode_utf16_le_nul("未提交");
    let n5 = queue.enqueue_composition_utf16(
        win32.gcs_compstr() | win32.gcs_cursorpos(),
        w_uncom.as_slice(),
        3,
        2,
        "",
        0,
    );
    if n5 != 1 { return 24; }
    queue.enqueue_end();

    while !queue.is_empty() {
        queue.pop_front() match {
            Option.Some(ev) => {
                let tr_ev = ime.on_queued_event(ev);
                let _ = ime.apply_to_text_session(ts~, sid, req_seq~, tr_ev^);
            }
            Option.None() => { break; }
        };
    }

    if ts.preedit_active
        || ime.composing
        || !bytes_eq_local(ts.committed_bytes(), "中文😀𠀀")
        || ts.doc_rev != 4u64
        || ime.commits_count != 3u64
        || ime.cancels_count != 1u64
        || queue.total_enqueued != queue.total_drained
    {
        return 25;
    }
    return 0;
}

// Round-25 Finding: Pre-queue over-cap rejection, exact 2-byte UTF-16LE NUL budget roundtrip,
// and honest pre-Empty vs post-Empty error semantics.
pub fn test_r25_win32_clipboard_overcap_prequeue_rejection_and_nul_budget() -> i32 {
    if win32.win32_clipboard_max_utf8_bytes() != 1048576 { return 1; }
    if win32.win32_clipboard_max_utf16_payload_bytes() != 2097152 { return 2; }
    if win32.win32_clipboard_utf16_nul_bytes() != 2 { return 3; }
    if win32.win32_clipboard_max_utf16_bytes() != 2097154 { return 4; }

    let initial_utf8 = "KEEP_ME_旧剪贴板";
    var host = win32.Win32Host.new(1u64, 800.0, 600.0, 96u32);
    let gesture = host.driver.mint_gesture_token(1000u64);

    // Build 1,048,577-byte ASCII payload (1 MiB + 1 byte = exact GPT-6 counterexample).
    var ascii_over: Vec<u8> = Vec.new();
    let _ = ascii_over.reserve(1048577);
    var i: i64 = 0;
    while i < 1048577 {
        ascii_over.push(65u8); // 'A'
        i += 1;
    }

    // 1. Exact GPT-6 counterexample: 1,048,577-byte ASCII via Win32Host.request_clipboard_write
    //    with valid gesture MUST be rejected BEFORE queueing, take_pending returns None,
    //    open_calls == 0, empty_calls == 0, and existing OS clipboard stays 100% untouched!
    var os_keep = win32.Win32ClipboardWriteMockOs.with_initial_utf8(initial_utf8);
    let r_over = host.request_clipboard_write(gesture, 10u64, 1u32, 1u64, ascii_over.as_slice());
    let over_rej = r_over.status match { zui_host.ServiceStatus.PayloadTooLarge => true, _ => false };
    if !over_rej { return 5; }
    if !host.last_clipboard_write_error.eq(win32.Win32ClipboardDecodeError.PayloadTooLarge) { return 6; }
    if host.driver.services.pending_count() != 0 || host.driver.services.entries.len() != 0 { return 7; }
    host.take_pending_clipboard_write_utf16le() match {
        Option.None() => {}
        Option.Some(_) => { return 8; }
    };
    host.peek_pending_clipboard_write_utf16le() match {
        Option.None() => {}
        Option.Some(_) => { return 9; }
    };
    if os_keep.open_calls != 0
        || os_keep.empty_calls != 0
        || os_keep.trace.len() != 0
        || os_keep.clipboard_emptied
        || !bytes_eq_local(win32.decode_utf16_le_nul(os_keep.clipboard_bytes.as_slice()).as_slice(), initial_utf8)
    {
        return 10;
    }

    // 2. Exact-at-limit payload: 1,048,576 ASCII bytes -> 2,097,154 UTF-16LE bytes (2 MiB + 2-byte NUL)
    //    MUST be accepted, written cleanly through Win32ClipboardWriteFsm, AND roundtrip 100% cleanly
    //    through win32_clipboard_decode_cf_unicodetext_checked!
    let exact_limit = ascii_over.as_slice()[0..1048576];
    let r_max = host.request_clipboard_write(gesture, 10u64, 1u32, 1u64, exact_limit);
    let max_pend = r_max.status match { zui_host.ServiceStatus.Pending => true, _ => false };
    if !max_pend || host.driver.services.pending_count() != 1 { return 11; }
    let (max_tkt, max_wide) = host.take_pending_clipboard_write_utf16le() match {
        Option.Some(pair) => pair,
        Option.None() => { return 12; }
    };
    if max_wide.len() != 2097154 { return 13; }
    if max_wide.as_slice()[2097152] != 0u8 || max_wide.as_slice()[2097153] != 0u8 { return 14; }

    var os_max = win32.Win32ClipboardWriteMockOs.with_initial_utf8(initial_utf8);
    let out_max = win32.win32_clipboard_write_utf16le_with_mock(os_max~, max_wide.as_slice());
    if !out_max.is_ok()
        || os_max.open_calls != 1
        || os_max.empty_calls != 1
        || os_max.clipboard_bytes.len() != 2097154
    {
        return 15;
    }
    if !host.driver.services.fulfill(max_tkt, "", true) { return 16; }

    let dec_max = win32.win32_clipboard_decode_cf_unicodetext_checked(
        os_max.clipboard_bytes.as_slice(),
        os_max.clipboard_bytes.len(),
        win32.win32_clipboard_max_utf16_bytes(),
    );
    if !dec_max.is_ok() || dec_max.utf8_bytes.len() != 1048576 { return 17; }
    let dec_max_s = dec_max.utf8_bytes.as_slice();
    if dec_max_s[0] != 65u8 || dec_max_s[524288] != 65u8 || dec_max_s[1048575] != 65u8 { return 18; }

    // 3. Exact-at-limit + 1 byte directly against checked encoder, FSM, AND checked decoder:
    let enc_over = win32.win32_clipboard_encode_cf_unicodetext_checked(ascii_over.as_slice());
    if enc_over.is_ok()
        || !enc_over.err.eq(win32.Win32ClipboardDecodeError.PayloadTooLarge)
        || enc_over.wide_nul.len() != 0
    {
        return 19;
    }
    // Raw 2,097,156-byte UTF-16LE (1,048,577 'A' + NUL = max_utf16_bytes + 2) passed directly to FSM:
    var raw_over_wide: Vec<u8> = Vec.new();
    let _ = raw_over_wide.reserve(2097156);
    var k: i64 = 0;
    while k < 1048577 {
        raw_over_wide.push(65u8);
        raw_over_wide.push(0u8);
        k += 1;
    }
    raw_over_wide.push(0u8);
    raw_over_wide.push(0u8);
    var os_over_fsm = win32.Win32ClipboardWriteMockOs.with_initial_utf8(initial_utf8);
    let out_over_fsm = win32.win32_clipboard_write_utf16le_with_mock(os_over_fsm~, raw_over_wide.as_slice());
    if !out_over_fsm.eq(win32.Win32ClipboardWriteOutcome.PayloadTooLarge)
        || !out_over_fsm.old_clipboard_preserved()
        || os_over_fsm.open_calls != 0
        || os_over_fsm.empty_calls != 0
        || os_over_fsm.trace.len() != 0
        || !bytes_eq_local(win32.decode_utf16_le_nul(os_over_fsm.clipboard_bytes.as_slice()).as_slice(), initial_utf8)
    {
        return 20;
    }
    let dec_over = win32.win32_clipboard_decode_cf_unicodetext_checked(
        raw_over_wide.as_slice()[0..win32.win32_clipboard_max_utf16_bytes()],
        raw_over_wide.len(),
        win32.win32_clipboard_max_utf16_bytes(),
    );
    if dec_over.is_ok() || !dec_over.err.eq(win32.Win32ClipboardDecodeError.PayloadTooLarge) {
        return 21;
    }

    // 4. Normal "A中" (4 UTF-8 bytes -> 6 UTF-16LE bytes [0x41, 0x00, 0x2D, 0x4E, 0x00, 0x00]) -> roundtrips cleanly!
    let r_norm = host.request_clipboard_write(gesture, 10u64, 1u32, 1u64, "A中");
    let norm_pend = r_norm.status match { zui_host.ServiceStatus.Pending => true, _ => false };
    if !norm_pend { return 22; }
    let (norm_tkt, norm_wide) = host.take_pending_clipboard_write_utf16le() match {
        Option.Some(pair) => pair,
        Option.None() => { return 23; }
    };
    if norm_wide.len() != 6 { return 24; }
    let nw = norm_wide.as_slice();
    if nw[0] != 65u8 || nw[1] != 0u8 || nw[2] != 45u8 || nw[3] != 78u8 || nw[4] != 0u8 || nw[5] != 0u8 {
        return 25;
    }
    var os_norm = win32.Win32ClipboardWriteMockOs.with_initial_utf8(initial_utf8);
    let out_norm = win32.win32_clipboard_write_utf16le_with_mock(os_norm~, norm_wide.as_slice());
    if !out_norm.is_ok() || os_norm.open_calls != 1 || os_norm.empty_calls != 1 { return 26; }
    if !host.driver.services.fulfill(norm_tkt, "", true) { return 27; }
    let dec_norm = win32.win32_clipboard_decode_cf_unicodetext_checked(
        os_norm.clipboard_bytes.as_slice(),
        os_norm.clipboard_bytes.len(),
        win32.win32_clipboard_max_utf16_bytes(),
    );
    if !dec_norm.is_ok() || !bytes_eq_local(dec_norm.utf8_bytes.as_slice(), "A中") { return 28; }

    // 5. Intentional empty string "" (0 UTF-8 bytes -> 2 UTF-16LE bytes [0x00, 0x00]) -> accepted & roundtrips to ""!
    let r_empty = host.request_clipboard_write(gesture, 10u64, 1u32, 1u64, "");
    let empty_pend = r_empty.status match { zui_host.ServiceStatus.Pending => true, _ => false };
    if !empty_pend { return 29; }
    let (empty_tkt, empty_wide) = host.take_pending_clipboard_write_utf16le() match {
        Option.Some(pair) => pair,
        Option.None() => { return 30; }
    };
    if empty_wide.len() != 2 || empty_wide.as_slice()[0] != 0u8 || empty_wide.as_slice()[1] != 0u8 {
        return 31;
    }
    var os_empty_str = win32.Win32ClipboardWriteMockOs.with_initial_utf8(initial_utf8);
    let out_empty_str = win32.win32_clipboard_write_utf16le_with_mock(os_empty_str~, empty_wide.as_slice());
    if !out_empty_str.is_ok() || os_empty_str.open_calls != 1 || os_empty_str.empty_calls != 1 {
        return 32;
    }
    if !host.driver.services.fulfill(empty_tkt, "", true) { return 33; }
    let dec_empty = win32.win32_clipboard_decode_cf_unicodetext_checked(
        os_empty_str.clipboard_bytes.as_slice(),
        os_empty_str.clipboard_bytes.len(),
        win32.win32_clipboard_max_utf16_bytes(),
    );
    if !dec_empty.is_ok() || dec_empty.utf8_bytes.len() != 0 { return 34; }

    // 6. Honest pre-Empty vs post-Empty SetClipboardData error distinction:
    let o_inv = win32.Win32ClipboardWriteOutcome.InvalidPayload;
    let o_big = win32.Win32ClipboardWriteOutcome.PayloadTooLarge;
    let o_alloc = win32.Win32ClipboardWriteOutcome.AllocFailed;
    let o_lock = win32.Win32ClipboardWriteOutcome.LockFailed;
    let o_open = win32.Win32ClipboardWriteOutcome.OpenFailed;
    let o_empty = win32.Win32ClipboardWriteOutcome.EmptyFailed;
    let o_set = win32.Win32ClipboardWriteOutcome.SetDataFailed;
    let o_ok = win32.Win32ClipboardWriteOutcome.Success;
    if !o_inv.old_clipboard_preserved()
        || !o_big.old_clipboard_preserved()
        || !o_alloc.old_clipboard_preserved()
        || !o_lock.old_clipboard_preserved()
        || !o_open.old_clipboard_preserved()
        || !o_empty.old_clipboard_preserved()
        || o_set.old_clipboard_preserved()
        || o_ok.old_clipboard_preserved()
    {
        return 35;
    }

    // 7. Defense-in-depth: even if an over-cap PendingServiceReq is manually present in
    //    `host.driver.services.entries`, `take_pending_clipboard_write_utf16le` MUST reject it
    //    with `ServiceStatus.PayloadTooLarge` and return `None` (NEVER emitting `[0x00, 0x00]`)!
    var raw_over_str = string.empty();
    let _ = string.append(raw_over_str~, ascii_over.as_slice(), 2097152);
    let injected_tkt = zui_abi.AsyncReqTicket.new(host.driver.root, 99u64, 1u32, 1u64, 9999u64);
    host.driver.services.entries.push(zui_host.PendingServiceReq {
        ticket: injected_tkt,
        kind: zui_host.ServiceKind.ClipboardWriteText,
        status: zui_host.ServiceStatus.Pending,
        payload: raw_over_str,
    });
    host.take_pending_clipboard_write_utf16le() match {
        Option.None() => {}
        Option.Some(_) => { return 36; }
    };
    let injected_rej = host.driver.services.poll_status(injected_tkt) match {
        zui_host.ServiceStatus.PayloadTooLarge => true,
        _ => false,
    };
    if !injected_rej
        || !host.last_clipboard_write_error.eq(win32.Win32ClipboardDecodeError.PayloadTooLarge)
        || host.driver.services.pending_count() != 0
    {
        return 37;
    }
    return 0;
}
