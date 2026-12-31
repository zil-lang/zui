// Protocol & integration tests for zui_platform_win32 (compiled & run natively on Linux;
// real HWND/StretchDIBits/TSF/UIA/D3D12 OS verification requires a Windows x64 host).

import std.string;
import zui_abi;
import zui_2d;
import zui_gfx;
import zui_host;
import lib as win32;

pub fn test_win32_fractional_dpi_dib_and_popup_overflow() -> i32 {
    // 120 DPI = 1.25x, 144 DPI = 1.5x
    var host = win32.Win32Host.new(1u64, 400.0, 300.0, 120u32);
    if host.dpi.scale_factor() != 1.25 { return 1; }
    host.on_dpi_changed(144u32, 400.0, 300.0);
    if host.dpi.scale_factor() != 1.5 { return 2; }

    // Render with zui_2d and package top-down BGRA DIB packet.
    var dl = zui_2d.DrawList.new();
    dl.fill_rect(
        zui_abi.RectF.new(0.0, 0.0, 100.0, 50.0),
        zui_abi.CornerRadiiF.zero(),
        zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(40u8, 120u8, 220u8)),
    );
    var surf = zui_2d.SoftwareSurface.new(150, 75, 1.5, host.driver.surface);
    surf.rasterize(dl^);
    let pkt = host.present_frame(surf^);
    // Top-down DIB must have negative bi_height and valid BGRA byte length (150 * 75 * 4).
    if pkt.header.bi_height != -75 || pkt.bgra_bytes.len() != 45000 { return 3; }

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

    d3d.device_state.begin_frame_ticket(
        host.driver.root, host.driver.surface, 1u64, zui_abi.OutputSeq { seq: 1u64 },
    ) match {
        Option.Some(tkt) => { let _ = d3d.device_state.submit_ticket(tkt.ticket_id); }
        Option.None() => { return 10; }
    };
    d3d.on_dxgi_device_removed();
    if d3d.device_removed_count != 1 { return 8; }
    if d3d.device_state.count_tickets_in_state(zui_gfx.TicketState.DeviceLost) != 1 { return 9; }
    return 0;
}
