// Verification test suite for `apps/inspector_win32` (Windows Dual-Host Consumer of Chinese Replay Inspector).

import std.string;
import zui_abi;
import zui_style;
import zui_text;
import zui_2d;
import zui_gfx;
import zui_host;
import zui_data;
import zui_controls;
import zui_timeline;
import zui_platform_win32 as win32;
import main as app;

// Test 1: Full end-to-end Win32 dual-host verification summary passes every invariant.
pub fn test_win32_dual_host_full_pipeline() -> i32 {
    let s = app.run_win32_dual_host_verification();
    if s.error_code != 0 { return s.error_code; }
    if s.event_count != 520 { return 101; }
    if s.first_diff_step != 11 { return 102; }
    if s.diff_filter_matches <= 0 { return 103; }
    if s.dib_125_checksum == 0u64 || s.dib_150_checksum == 0u64 { return 104; }
    if s.dib_150_bi_height >= 0 { return 105; }
    if !s.tsf_nolayout_verified { return 106; }
    if s.uia_node_count < 8 || !s.uia_invoke_accepted || !s.uia_stale_rejected { return 107; }
    if !s.popup_flipped_inside_work_area { return 108; }
    if !s.async_clipboard_roundtrip_ok { return 109; }
    if s.d3d12_standalone_passes <= 0 || s.d3d12_borrowed_hud_passes <= 0 || !s.d3d12_device_removed_recovered {
        return 110;
    }
    if s.glyph_count < 20 || s.mask_count < 10 { return 111; }
    return 0;
}

// Test 2: Per-Monitor V2 DPI 125% -> 150% DIB top-down BGRA parity & checksum match with zui_2d.
pub fn test_win32_dpi_transition_and_dib_packet() -> i32 {
    let doc = zui_data.ReplayDocument.build_chinese_demo(1u64, 1u64, 60);
    var host = win32.Win32Host.new(1u64, 960.0, 540.0, 120u32);
    if host.dpi.scale_factor() != 1.25 { return 1; }

    var built = app.build_inspector_ui(host.driver.root, 1u64, doc^, "差异", true, 2, false) match {
        .ok(b) => b,
        .err(_) => { return 2; }
    };

    var styles = zui_style.StyleRegistry.new();
    let theme = zui_style.Theme.dark();
    var fonts = zui_text.FontRegistry.with_default_linux_fonts();
    let provider = zui_text.UnicodeProvider.builtin();
    var cache = zui_text.GlyphRasterCache.new(1048576);

    zui_controls.layout_controls(built.tree~, host.driver.env^, styles~, theme^, fonts~, provider^);
    var dl1 = zui_2d.DrawList.new();
    zui_controls.paint_controls(built.tree^, styles^, theme^, fonts~, cache~, dl1~);
    var s1 = zui_2d.SoftwareSurface.new(320, 180, 1.25, host.driver.surface);
    s1.rasterize(dl1^);
    let p1 = host.present_frame(s1^);
    if p1.header.bi_height != -180 || p1.checksum != s1.checksum_u64() { return 3; }

    // Transition to 150% DPI (144)
    host.on_dpi_changed(144u32, 960.0, 540.0);
    if host.dpi.scale_factor() != 1.5 { return 4; }
    zui_controls.layout_controls(built.tree~, host.driver.env^, styles~, theme^, fonts~, provider^);
    var dl2 = zui_2d.DrawList.new();
    zui_controls.paint_controls(built.tree^, styles^, theme^, fonts~, cache~, dl2~);
    var s2 = zui_2d.SoftwareSurface.new(360, 204, 1.5, host.driver.surface);
    s2.rasterize(dl2^);
    let p2 = host.present_frame(s2^);
    if p2.header.bi_height != -204 || p2.bgra_bytes.len() != 360 * 204 * 4 { return 5; }
    if host.frames_presented != 2 { return 6; }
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

// Test 4: UIA sync from `zui_controls.sync_semantics`, "定位首差" invoke, and stale BindingId rejection.
pub fn test_uia_sync_jump_first_diff_and_stale_rejection() -> i32 {
    let doc = zui_data.ReplayDocument.build_chinese_demo(1u64, 1u64, 30);
    let root = zui_abi.RootId.new(3u64, 1u64);
    var built = app.build_inspector_ui(root, 1u64, doc^, "", false, 0, false) match {
        .ok(b) => b,
        .err(_) => { return 1; }
    };
    var focus = zui_controls.FocusManager.new();
    let _ = focus.focus_node(built.tree~, built.jump_btn_el.node_id);

    var a11y = zui_host.SemanticsTree.new(root);
    let _ = zui_controls.sync_semantics(built.tree^, a11y~);

    var uia = win32.UiaBridge.new(root);
    uia.sync_from_semantics(a11y^);
    if uia.focus_events_raised != 1 { return 2; }

    let acc = uia.invoke_node(a11y^, built.jump_btn_el.node_id, built.jump_btn_el.binding) match {
        zui_host.SemanticsActionOutcome.Accepted => true,
        _ => false,
    };
    if !acc { return 3; }

    // Rebind button -> old BindingId MUST be rejected after re-sync!
    let old_b = built.jump_btn_el.binding;
    let _ = built.tree.rebind_node(built.jump_btn_el.node_id);
    let _ = zui_controls.sync_semantics(built.tree^, a11y~);
    uia.sync_from_semantics(a11y^);

    let rej = uia.invoke_node(a11y^, built.jump_btn_el.node_id, old_b) match {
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
    let _ = host.driver.services.submit_request(zui_host.ServiceKind.ClipboardWriteText, tok, 1u64, 2u32, 1u64, "step#11");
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
