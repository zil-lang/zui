// ZUI Windows Dual-Host Consumer: Chinese Replay Inspector on `zui_platform_win32` (v0.6.2).
// Consumes the EXACT SAME shared `zui_inspector_core` package (state, canonical Action IDs,
// persistent ControlTree, KeySel, TimelineView, and single-path `render_frame_bundle`) as Linux,
// running cleanly through `zui_platform_win32`:
//   - Per-Monitor V2 fractional DPI (125% -> 150%) + Top-Down 32-bit BGRA DIB Presenter
//   - Persistent ControlTree verification (zero unnecessary rebuild across DPI changes)
//   - TSF (`TsfTextStoreAdapter`) UTF-16 ACP Chinese IME + `TS_E_NOLAYOUT` on surface detach
//   - UIA (`UiaBridge`) syncing from `core.a11y_tree` + `"定位首差"` invoke & stale rejection
//   - GM Rule #1 `resolve_win32_popup` monitor work-area flip/slide from `core.popup_el`
//   - GM Rule #2 `Win32Host.pump_clipboard_requests()` async `"复制位置"` round-trip
//   - D3D12Backend Independent SwapChain (`b150.prepared`) + Borrowed CommandList HUD (`core.timeline`) + `DXGI_ERROR_DEVICE_REMOVED` recovery
//
// NOTE: Executing on Linux verifies full protocol/layout/shaping/DIB/D3D12-plan parity.
// Live HWND creation, StretchDIBits, OS-TSF, OS-UIA, and real D3D12 GPU submission require a Windows x64 host.

import std.io;
import std.string;
import zui_abi;
import zui_2d;
import zui_gfx;
import zui_host;
import zui_timeline;
import zui_inspector_core;
import zui_platform_win32 as win32;

// Canonical Action IDs re-exported directly from shared `zui_inspector_core` (identical to Linux).
pub fn act_search_submit() -> u32 { return zui_inspector_core.act_search_submit(); }
pub fn act_toggle_only_diff() -> u32 { return zui_inspector_core.act_toggle_only_diff(); }
pub fn act_locate_first_diff() -> u32 { return zui_inspector_core.act_locate_first_diff(); }
pub fn act_jump_first_diff() -> u32 { return zui_inspector_core.act_locate_first_diff(); }
pub fn act_copy_location() -> u32 { return zui_inspector_core.act_copy_location(); }
pub fn act_select_event() -> u32 { return zui_inspector_core.act_select_event(); }

pub struct VerificationSummary {
    pub event_count: i64,
    pub first_diff_step: i64,
    pub selected_step: i64,
    pub diff_filter_matches: i64,
    pub dib_125_checksum: u64,
    pub dib_150_checksum: u64,
    pub dib_150_bi_height: i32,
    pub tree_rebuilds: u64,
    pub tsf_nolayout_verified: bool,
    pub uia_node_count: i64,
    pub uia_invoke_accepted: bool,
    pub uia_stale_rejected: bool,
    pub popup_flipped_inside_work_area: bool,
    pub async_clipboard_roundtrip_ok: bool,
    pub d3d12_standalone_passes: i64,
    pub d3d12_borrowed_hud_passes: i64,
    pub d3d12_stale_pre_detach_rejected: bool,
    pub d3d12_late_ticket_retired: bool,
    pub d3d12_device_removed_recovered: bool,
    pub glyph_count: i64,
    pub mask_count: i64,
    pub error_code: i32,
}

fn empty_summary(code: i32) -> VerificationSummary {
    return VerificationSummary {
        event_count: 0,
        first_diff_step: -1,
        selected_step: -1,
        diff_filter_matches: 0,
        dib_125_checksum: 0u64,
        dib_150_checksum: 0u64,
        dib_150_bi_height: 0,
        tree_rebuilds: 0u64,
        tsf_nolayout_verified: false,
        uia_node_count: 0,
        uia_invoke_accepted: false,
        uia_stale_rejected: false,
        popup_flipped_inside_work_area: false,
        async_clipboard_roundtrip_ok: false,
        d3d12_standalone_passes: 0,
        d3d12_borrowed_hud_passes: 0,
        d3d12_stale_pre_detach_rejected: false,
        d3d12_late_ticket_retired: false,
        d3d12_device_removed_recovered: false,
        glyph_count: 0,
        mask_count: 0,
        error_code: code,
    };
}

fn bytes_equal(a: [u8]^, b: [u8]^) -> bool {
    if a.len() != b.len() { return false; }
    var i: i64 = 0;
    while i < a.len() {
        if a[i] != b[i] { return false; }
        i += 1;
    }
    return true;
}

// End-to-end verification of the shared Chinese Replay Inspector (`zui_inspector_core`) on `zui_platform_win32`.
pub fn run_win32_dual_host_verification() -> VerificationSummary {
    // 1. Initialize Win32Host at 125% Per-Monitor V2 DPI (120 DPI) on 960x540 logical viewport
    var host = win32.Win32Host.new(1u64, 960.0, 540.0, 120u32);
    if host.dpi.scale_factor() != 1.25 {
        return empty_summary(2);
    }

    // 2. Instantiate shared cross-platform InspectorCore (520 Chinese demo events, offline first diff @ step 42)
    var core = zui_inspector_core.InspectorCore.new(host.driver~);
    let first_diff = core.diff_report.first_diff_step();
    if core.doc_a.len() != 520 || first_diff != 42 {
        return empty_summary(1);
    }

    // 3. Render @ 125% DPI via single-path `render_frame_bundle` -> Top-Down 32-bit BGRA Win32 DIB
    let b125 = core.render_frame_bundle(host.driver~, "");
    let dib_125 = host.present_frame(b125.surface^);
    if dib_125.header.bi_height != (0 - i32(b125.surface.height))
        || dib_125.checksum != b125.surface.checksum_u64()
        || dib_125.checksum == 0u64
        || dib_125.bgra_bytes.len() != b125.surface.width * b125.surface.height * 4 {
        return empty_summary(4);
    }

    // 4. Dynamic WM_DPICHANGED: 125% (120 DPI) -> 150% (144 DPI) with ZERO ControlTree rebuild!
    host.on_dpi_changed(144u32, 960.0, 540.0);
    if host.dpi.scale_factor() != 1.5 {
        return empty_summary(5);
    }
    core.mark_layout_dirty(host.driver~);
    let b150 = core.render_frame_bundle(host.driver~, "");
    let glyph_cnt = b150.metrics.glyph_count;
    let mask_cnt = b150.metrics.mask_count;
    let dib_150 = host.present_frame(b150.surface^);
    if dib_150.header.bi_height != (0 - i32(b150.surface.height))
        || dib_150.checksum != b150.surface.checksum_u64()
        || dib_150.checksum == 0u64
        || dib_150.bgra_bytes.len() != b150.surface.width * b150.surface.height * 4 {
        return empty_summary(6);
    }
    if core.tree_rebuilds != 1u64 {
        return empty_summary(27);
    }
    if b150.prepared.passes.env_rev != host.driver.env.rev {
        return empty_summary(29);
    }

    // 4b. Bind D3D12 Standalone SwapChain on the live 150% surface BEFORE detach and submit `b150`!
    let surf_before_detach = host.driver.surface;
    var d3d_standalone = win32.D3D12Backend.new_standalone(host.driver.device.id, surf_before_detach);
    d3d_standalone.on_env_changed(host.driver.env.rev);
    if b150.prepared.passes.pass_count() <= 0 || !d3d_standalone.encode_prepared(b150.prepared^) {
        return empty_summary(22);
    }
    let ticket_150 = d3d_standalone.last_ticket_id;
    if ticket_150 == 0u64 {
        return empty_summary(30);
    }

    // 5. TSF (`TsfTextStoreAdapter`) UTF-16 ACP Chinese IME lock + "差异" edit + TS_E_NOLAYOUT on surface detach
    let sess_id = host.driver.mint_text_session_id(core.search_el.slot);
    var ts = zui_host.TextSession.open(sess_id, core.search_el.binding, "搜索", 1u64, false);
    ts.update_caret_geometry(zui_abi.RectF.new(28.0, 44.0, 1.5, 18.0), host.driver.env.rev);
    var tsf = win32.TsfTextStoreAdapter.new(sess_id, zui_abi.PointF.new(120.0, 80.0), host.dpi.scale_factor());

    // Without lock -> TS_E_NOLOCK
    if tsf.set_text_acp(ts~, 0, 2, "差异") != win32.ts_e_nolock() { return empty_summary(7); }
    // Acquire write lock; nested re-entrant lock returns TS_S_ASYNC
    if tsf.request_lock(true, false) != win32.ts_s_ok() { return empty_summary(8); }
    if tsf.request_lock(true, true) != win32.ts_s_async() { return empty_summary(9); }
    // Replace UTF-16 ACP [0..2] ("搜索") with "差异"
    if tsf.set_text_acp(ts~, 0, 2, "差异") != win32.ts_s_ok() { return empty_summary(10); }
    if !bytes_equal(ts.committed_bytes(), "差异") { return empty_summary(11); }
    // Set selection to cover full "差异" (UTF-16 [0..2] -> UTF-8 [0..6])
    if tsf.set_selection_acp(ts~, 0, 2) != win32.ts_s_ok() { return empty_summary(12); }
    if ts.sel_anchor_byte != 0 || ts.sel_active_byte != 6 { return empty_summary(13); }

    let ext_before = tsf.get_text_ext(ts^, host.driver.env.rev);
    if ext_before.0 != win32.ts_s_ok() { return empty_summary(14); }

    // Detach surface -> GetTextExt returns TS_E_NOLAYOUT while preserving committed "差异" & selection!
    // Also detach old surface on D3D12Backend (v0.6.2 §6.5).
    host.driver.detach_surface();
    let _ = d3d_standalone.detach_surface(surf_before_detach);
    ts.on_surface_detached();
    let ext_detached = tsf.get_text_ext(ts^, host.driver.env.rev);
    let nolayout_ok = ext_detached.0 == win32.ts_e_nolayout()
        && bytes_equal(ts.committed_bytes(), "差异")
        && ts.sel_anchor_byte == 0
        && ts.sel_active_byte == 6;
    tsf.release_lock();
    if !nolayout_ok { return empty_summary(15); }

    // Re-attach NEW surface generation and apply committed query "差异" to shared InspectorCore
    let new_surf = host.driver.attach_surface(960.0, 540.0, host.dpi.scale_factor());
    if !new_surf.is_valid() || new_surf.eq(surf_before_detach) { return empty_summary(31); }
    d3d_standalone.attach_surface_with_env(new_surf, host.driver.env.rev);
    core.set_search_query(host.driver~, ts.committed_bytes());
    let diff_matches = core.filtered_indices.len();
    if diff_matches <= 0 { return empty_summary(16); }

    // 6. UIA (`UiaBridge`) syncing from `core.a11y_tree^` + "定位首差" invoke (1005) + stale rejection
    core.sync_ui_if_needed(host.driver~);
    var uia = win32.UiaBridge.new(host.driver.root);
    uia.sync_from_semantics(core.a11y_tree^);
    if uia.nodes.len() < 8 { return empty_summary(17); }

    let uia_ok = uia.invoke_node(core.a11y_tree^, core.locate_diff_el.node_id, core.locate_diff_el.binding) match {
        zui_host.SemanticsActionOutcome.Accepted => true,
        _ => false,
    };
    let stale_binding = zui_abi.BindingId.new(
        host.driver.root,
        core.locate_diff_el.slot,
        core.locate_diff_el.binding.node_gen,
        999u64,
    );
    let uia_stale_rej = uia.invoke_node(core.a11y_tree^, core.locate_diff_el.node_id, stale_binding) match {
        zui_host.SemanticsActionOutcome.RejectedRevokedNode => true,
        _ => false,
    };
    if !uia_ok || !uia_stale_rej { return empty_summary(18); }

    // Route verified UIA invocation directly through shared `core.handle_semantics_action`
    let req_jump = zui_host.SemanticsActionRequest {
        root: host.driver.root,
        tree_gen: core.a11y_tree.tree_gen,
        node_id: core.locate_diff_el.node_id,
        binding: core.locate_diff_el.binding,
        action_bit: zui_host.act_click(),
        item_key: zui_abi.ItemKey.invalid(),
    };
    let jump_res = core.handle_semantics_action(host.driver~, req_jump, 1000u64);
    if !jump_res.handled || jump_res.activated_action_id != act_locate_first_diff() || core.selected_step != 42 {
        return empty_summary(19);
    }

    // Verify stale binding is also rejected when dispatched through `core.handle_semantics_action`
    let req_stale = zui_host.SemanticsActionRequest {
        root: host.driver.root,
        tree_gen: core.a11y_tree.tree_gen,
        node_id: core.locate_diff_el.node_id,
        binding: stale_binding,
        action_bit: zui_host.act_click(),
        item_key: zui_abi.ItemKey.invalid(),
    };
    let stale_res = core.handle_semantics_action(host.driver~, req_stale, 1001u64);
    if stale_res.handled {
        return empty_summary(28);
    }

    // 7. GM Rule #1: Win32 monitor work-area parent-relative popup flip/slide using `core.popup_el`
    let pop_idx = core.tree.find_index_by_node_id(core.popup_el.node_id);
    if pop_idx < 0 { return empty_summary(20); }
    let pop_anchor = core.tree.nodes.as_slice()[pop_idx].popup_anchor;
    let monitor_work = zui_abi.RectI.new(0, 0, 1920, 1040);
    // Parent window placed near monitor bottom-right so at 1.5x scale the below-anchor popup
    // overflows monitor bottom (flips above anchor!) and overflows monitor right (slides left!).
    let parent_origin = zui_abi.PointF.new(650.0, 860.0);
    let anchor_px_x = parent_origin.x + pop_anchor.anchor_rect_in_parent.x * host.dpi.scale_factor();
    let anchor_px_y = parent_origin.y + pop_anchor.anchor_rect_in_parent.y * host.dpi.scale_factor();
    let placed = win32.resolve_win32_popup(
        pop_anchor,
        zui_abi.SizeF.new(240.0, 120.0),
        parent_origin,
        monitor_work,
        host.dpi.scale_factor(),
    );
    let popup_ok = placed.screen_rect_px.bottom() <= monitor_work.bottom()
        && placed.screen_rect_px.right() <= monitor_work.right()
        && placed.screen_rect_px.x >= monitor_work.x
        && placed.screen_rect_px.y >= monitor_work.y
        && placed.screen_rect_px.bottom() <= i64(zui_abi.f64_round(anchor_px_y))
        && placed.screen_rect_px.x < i64(zui_abi.f64_round(anchor_px_x));
    if !popup_ok { return empty_summary(20); }

    // 8. GM Rule #2: Async "复制位置" clipboard copy + read via `Win32Host.pump_clipboard_requests()`
    let tok = host.driver.mint_gesture_token(1000u64);
    let loc_str = core.format_selected_location();
    let loc_payload = string.as_bytes(loc_str^);
    if loc_payload.len() == 0 { return empty_summary(21); }
    let wr = host.driver.services.submit_request(
        zui_host.ServiceKind.ClipboardWriteText,
        tok,
        core.copy_loc_el.binding.node_gen,
        core.copy_loc_el.slot,
        core.copy_loc_el.binding.binding_gen,
        loc_payload,
    );
    let pumped_w = host.pump_clipboard_requests();
    let rd = host.driver.services.submit_request(
        zui_host.ServiceKind.ClipboardReadText,
        tok,
        core.copy_loc_el.binding.node_gen,
        core.copy_loc_el.slot,
        core.copy_loc_el.binding.binding_gen,
        "",
    );
    let pumped_r = host.pump_clipboard_requests();
    let _ = wr;
    var clip_ok = false;
    if pumped_w == 1 && pumped_r == 1 {
        host.driver.services.read_fulfilled_bytes(rd.ticket) match {
            Option.Some(s) => { clip_ok = bytes_equal(string.as_bytes(s^), loc_payload); }
            Option.None() => { clip_ok = false; }
        };
    }
    if !clip_ok { return empty_summary(21); }

    // 9. D3D12Backend strict §6.5 Frame/Surface/Device lifecycle verification:
    let vp = host.driver.env.viewport;
    let no_uploads: Vec<zui_gfx.PendingAtlasUpload> = Vec.new();

    // 9a. OLD pre-detach `b150.prepared` MUST BE REJECTED on the new re-attached surface!
    let stale_accepted = d3d_standalone.encode_prepared(b150.prepared^);
    let stale_rejected_ok = !stale_accepted && d3d_standalone.rejected_stale_frames >= 1u64;
    if !stale_rejected_ok {
        return empty_summary(32);
    }

    // Retire previously submitted pre-detach `ticket_150` -> MUST return false & count as retired_late_frames!
    let late_live = d3d_standalone.complete_submitted_ticket(ticket_150);
    let late_retired_ok = !late_live && d3d_standalone.retired_late_frames >= 1u64;
    if !late_retired_ok {
        return empty_summary(33);
    }

    // Re-prepare a fresh post-rebind frame on `new_surf` & current `host.driver.env.rev` -> MUST SUCCEED!
    let b_rebound = core.render_frame_bundle(host.driver~, "");
    if !b_rebound.prepared.surface.eq(new_surf)
        || b_rebound.prepared.env_rev != host.driver.env.rev
        || !d3d_standalone.encode_prepared(b_rebound.prepared^)
        || !d3d_standalone.complete_submitted_ticket(d3d_standalone.last_ticket_id) {
        return empty_summary(34);
    }

    // 9b. Borrowed CommandList HUD D3D12 encoding from `core.timeline` (MUST preserve host 3D scene!)
    var hud_dl = zui_2d.DrawList.new();
    let _ = core.timeline.record_draw_list(hud_dl~);
    var d3d_hud = win32.D3D12Backend.new_borrowed_hud(2u64, new_surf);
    d3d_hud.on_env_changed(host.driver.env.rev);
    let opts_hud = zui_gfx.PrepareOptions.borrowed_hud_with_env(
        host.driver.root,
        new_surf,
        d3d_hud.device_state.device,
        host.driver.env.rev,
        vp,
        host.dpi.scale_factor(),
    );
    let prep_hud = zui_gfx.prepare_frame(hud_dl^, no_uploads.as_slice(), opts_hud);
    if !zui_timeline.verify_borrowed_hud_preserves_scene(prep_hud^) {
        return empty_summary(23);
    }
    if !d3d_hud.encode_prepared(prep_hud^) || d3d_hud.recorded_passes <= 0 {
        return empty_summary(24);
    }

    // Verify D3D12 attachment lowering preserves HUD load/store ops
    let hud_att = zui_gfx.AttachmentAccess.preserved_hud_target(1u64, zui_gfx.PixelFormat.Bgra8UnormSrgb);
    let lowered = win32.D3D12Backend.lower_attachment(hud_att);
    if lowered.begin_access != win32.d3d12_begin_preserve() || lowered.end_access != win32.d3d12_end_preserve() {
        return empty_summary(25);
    }

    // 9c. DXGI_ERROR_DEVICE_REMOVED -> reject old frame, recover onto gen+1 DeviceId, re-prepare & succeed!
    let prev_dev_gen = d3d_hud.device_state.device.gen;
    d3d_hud.on_dxgi_device_removed();
    let lost_rejects_old = !d3d_hud.encode_prepared(prep_hud^);
    let lost_ok = d3d_hud.device_removed_count == 1 && !d3d_hud.root_signature_bound && lost_rejects_old;
    let rec_dev = d3d_hud.recover_device(new_surf);
    let rec_rejects_old = !d3d_hud.encode_prepared(prep_hud^);
    let opts_rec = zui_gfx.PrepareOptions.borrowed_hud_with_env(
        host.driver.root,
        new_surf,
        rec_dev,
        host.driver.env.rev,
        vp,
        host.dpi.scale_factor(),
    );
    let prep_rec = zui_gfx.prepare_frame(hud_dl^, no_uploads.as_slice(), opts_rec);
    let rec_ok = lost_ok
        && rec_dev.gen == prev_dev_gen + 1u64
        && rec_rejects_old
        && d3d_hud.encode_prepared(prep_rec^)
        && d3d_hud.complete_submitted_ticket(d3d_hud.last_ticket_id);
    if !rec_ok { return empty_summary(26); }

    return VerificationSummary {
        event_count: core.doc_a.len(),
        first_diff_step: first_diff,
        selected_step: core.selected_step,
        diff_filter_matches: diff_matches,
        dib_125_checksum: dib_125.checksum,
        dib_150_checksum: dib_150.checksum,
        dib_150_bi_height: dib_150.header.bi_height,
        tree_rebuilds: core.tree_rebuilds,
        tsf_nolayout_verified: nolayout_ok,
        uia_node_count: uia.nodes.len(),
        uia_invoke_accepted: uia_ok,
        uia_stale_rejected: uia_stale_rej,
        popup_flipped_inside_work_area: popup_ok,
        async_clipboard_roundtrip_ok: clip_ok,
        d3d12_standalone_passes: d3d_standalone.recorded_passes,
        d3d12_borrowed_hud_passes: d3d_hud.recorded_passes,
        d3d12_stale_pre_detach_rejected: stale_rejected_ok,
        d3d12_late_ticket_retired: late_retired_ok,
        d3d12_device_removed_recovered: rec_ok,
        glyph_count: glyph_cnt,
        mask_count: mask_cnt,
        error_code: 0,
    };
}

fn print_kv_i64(label: [u8]^, val: i64) {
    let _ = io.print(label);
    let _ = io.println_i64(val);
}

pub fn main() -> i32 {
    let s = run_win32_dual_host_verification();
    if s.error_code != 0 {
        print_kv_i64("inspector_win32 FAILED with error_code=", i64(s.error_code));
        return s.error_code;
    }

    let _ = io.println("=== ZUI Chinese Replay Inspector · Win32 Dual-Host Verification (Shared zui_inspector_core, v0.6.2) ===");
    print_kv_i64("  Replay events loaded (shared demo)       : ", s.event_count);
    print_kv_i64("  First diff step located (定位首差)        : ", s.first_diff_step);
    print_kv_i64("  Selected step after UIA invoke           : ", s.selected_step);
    print_kv_i64("  Filtered matches for TSF query '差异'     : ", s.diff_filter_matches);
    print_kv_i64("  Persistent ControlTree rebuild count     : ", i64(s.tree_rebuilds));
    print_kv_i64("  Rendered Chinese/Latin glyphs / masks    : ", s.glyph_count);
    print_kv_i64("  Top-Down BGRA DIB bi_height @ 150% DPI   : ", i64(s.dib_150_bi_height));
    print_kv_i64("  UIA provider nodes synced                : ", s.uia_node_count);
    print_kv_i64("  D3D12 Standalone SwapChain passes        : ", s.d3d12_standalone_passes);
    print_kv_i64("  D3D12 Borrowed CommandList HUD passes    : ", s.d3d12_borrowed_hud_passes);
    let _ = io.println("  D3D12 Stale pre-detach frame rejected    : PASS");
    let _ = io.println("  D3D12 Late pre-detach ticket retired     : PASS");
    let _ = io.println("  TSF UTF-16 ACP IME + TS_E_NOLAYOUT       : PASS");
    let _ = io.println("  UIA '定位首差' invoke + stale rejection  : PASS");
    let _ = io.println("  GM #1 Win32 work-area popup flip/slide   : PASS");
    let _ = io.println("  GM #2 Async '复制位置' clipboard pump    : PASS");
    let _ = io.println("  D3D12 DXGI_ERROR_DEVICE_REMOVED recovery : PASS");
    let _ = io.println("");
    let _ = io.println("NOTE: Linux execution verifies full Win32 protocol, layout, FreeType/HarfBuzz CJK shaping,");
    let _ = io.println("      top-down BGRA DIB packaging, TSF/UIA adapters, and D3D12 RenderPlan lowering parity.");
    let _ = io.println("      Live HWND, StretchDIBits, OS-TSF, OS-UIA, and D3D12 GPU submission require a real Windows x64 host.");
    return 0;
}
