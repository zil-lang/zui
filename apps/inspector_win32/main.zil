// ZUI Windows Dual-Host Consumer: Chinese Replay Inspector on `zui_platform_win32` (v0.6.2).
// Demonstrates the exact same shared `zui_controls` / `zui_style` / `zui_text` / `zui_2d` /
// `zui_data` / `zui_timeline` / `zui_gfx` inspector running cleanly through `zui_platform_win32`:
//   - Per-Monitor V2 fractional DPI (125% -> 150%) + Top-Down 32-bit BGRA DIB Presenter
//   - TSF (`TsfTextStoreAdapter`) UTF-16 ACP Chinese IME + `TS_E_NOLAYOUT` on surface detach
//   - UIA (`UiaBridge`) syncing from `zui_controls.sync_semantics` + `"定位首差"` invoke & stale rejection
//   - GM Rule #1 `resolve_win32_popup` monitor work-area flip/slide
//   - GM Rule #2 `Win32Host.pump_clipboard_requests()` async `"复制位置"` round-trip
//   - D3D12Backend Independent SwapChain + Borrowed CommandList HUD + `DXGI_ERROR_DEVICE_REMOVED` recovery
//
// NOTE: Executing on Linux verifies full protocol/layout/shaping/DIB/D3D12-plan parity.
// Live HWND creation, StretchDIBits, OS-TSF, OS-UIA, and real D3D12 GPU submission require a Windows x64 host.

import std.io;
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
import zui_platform_win32 as win32;

pub fn act_search() -> u32 { return 1000u32; }
pub fn act_jump_first_diff() -> u32 { return 1001u32; }
pub fn act_copy_location() -> u32 { return 1002u32; }
pub fn act_toggle_only_diff() -> u32 { return 1003u32; }
pub fn act_select_event() -> u32 { return 1004u32; }

pub struct BuiltInspector {
    pub tree: zui_controls.ControlTree,
    pub search_el: zui_controls.El,
    pub jump_btn_el: zui_controls.El,
    pub copy_btn_el: zui_controls.El,
    pub only_diff_chk_el: zui_controls.El,
    pub detail_popup_el: zui_controls.El,
}

// Mount the shared Chinese Replay Inspector UI using plain ZIL `zui_controls.UiBuilder`.
pub fn build_inspector_ui(
    root: zui_abi.RootId,
    round: u64,
    doc: zui_data.ReplayDocument^,
    query_utf8: [u8]^,
    only_diff: bool,
    selected_step: i64,
    popup_open: bool,
) -> BuiltInspector!zui_controls.BuildError {
    var u = zui_controls.UiBuilder.begin(root, round);

    let title = u.txt("w:420 h:26", "ZUI 中文事件回放检查器 · Win32 双宿主");
    let search_raw = u.inp("w:260 h:32", query_utf8, "搜索事件（支持中文 IME）", act_search());
    let search_el = u.name(search_raw, "搜索事件输入框");

    let jump_raw = u.btn("w:110 h:32", "定位首差", act_jump_first_diff());
    let jump_btn_el = u.name(jump_raw, "定位首差");

    let copy_raw = u.btn("w:110 h:32", "复制位置", act_copy_location());
    let copy_btn_el = u.name(copy_raw, "复制位置");

    let chk_raw = u.check("w:130 h:32", "仅显示差异", only_diff, act_toggle_only_diff());
    let only_diff_chk_el = u.name(chk_raw, "仅显示差异");

    let toolbar = u.row4("gap:8", search_el, jump_btn_el, copy_btn_el, only_diff_chk_el);

    // Mount top visible replay event rows from `ReplayDocument`
    var row_els: Vec<zui_controls.El> = Vec.new();
    let max_rows = zui_abi.i64_min(doc.len(), 6);
    var i: i64 = 0;
    while i < max_rows {
        let ev = doc.events.at(i);
        let row_title = string.as_bytes(ev.title^);
        let row_el = u.list_item(
            "w:360 h:26",
            ev.item_key,
            i == selected_step,
            row_title,
            act_select_event(),
        );
        row_els.push(row_el);
        i += 1;
    }
    let event_list = u.col("p:6 gap:4", row_els.as_slice());

    // Right-hand detail pane showing selected event metadata
    let sel_idx = zui_abi.i64_clamp(selected_step, 0, zui_abi.i64_max(0, doc.len() - 1));
    let detail_title = if doc.len() > 0 {
        string.as_bytes(doc.events.at(sel_idx).title^)
    } else {
        "无事件"
    };
    let detail_body = if doc.len() > 0 {
        string.as_bytes(doc.events.at(sel_idx).detail^)
    } else {
        ""
    };
    let d_hdr = u.txt("w:300 h:24", detail_title);
    let d_txt = u.txt("w:300 h:48", detail_body);
    let detail_pane = u.col2("p:8 gap:6", d_hdr, d_txt);

    let main_split = u.split("gap:6", 0.55, 220.0, 200.0, event_list, detail_pane);

    // GM Rule #1 parent-surface-relative detail popup
    let pop_txt = u.txt("w:200 h:24", "事件详情浮层 · 差异快照");
    let pop_anchor = zui_abi.PopupAnchor.below(zui_abi.RectF.new(680.0, 440.0, 110.0, 32.0));
    let detail_popup_el = u.popup("w:240 h:90", jump_btn_el.node_id, pop_anchor, false, pop_txt);
    let pop_slot = u.show(popup_open, detail_popup_el);

    let body_col = u.col3("p:10 gap:8", title, toolbar, main_split);
    let root_el = u.stack2("", body_col, pop_slot);

    let tree = u.finish_build(root_el)!;
    return BuiltInspector {
        tree: tree,
        search_el: search_el,
        jump_btn_el: jump_btn_el,
        copy_btn_el: copy_btn_el,
        only_diff_chk_el: only_diff_chk_el,
        detail_popup_el: detail_popup_el,
    };
}

pub fn build_comparison_pair(count: i64) -> (zui_data.ReplayDocument, zui_data.ReplayDocument) {
    let doc_a = zui_data.ReplayDocument.build_chinese_demo(1u64, 1u64, count);
    var doc_b = doc_a.clone();
    // Introduce a deterministic state hash divergence at step 11 so "定位首差" locates step 11!
    if doc_b.len() > 11 {
        let prev_hash = doc_b.events.as_slice()[11].state_hash;
        doc_b.events.as_mut_slice()[11].state_hash = prev_hash |^ 0x5Au64;
        doc_b.events.as_mut_slice()[11].has_diff = true;
    }
    return (doc_a, doc_b);
}

pub struct VerificationSummary {
    pub event_count: i64,
    pub first_diff_step: i64,
    pub diff_filter_matches: i64,
    pub dib_125_checksum: u64,
    pub dib_150_checksum: u64,
    pub dib_150_bi_height: i32,
    pub tsf_nolayout_verified: bool,
    pub uia_node_count: i64,
    pub uia_invoke_accepted: bool,
    pub uia_stale_rejected: bool,
    pub popup_flipped_inside_work_area: bool,
    pub async_clipboard_roundtrip_ok: bool,
    pub d3d12_standalone_passes: i64,
    pub d3d12_borrowed_hud_passes: i64,
    pub d3d12_device_removed_recovered: bool,
    pub glyph_count: i64,
    pub mask_count: i64,
    pub error_code: i32,
}

fn empty_summary(code: i32) -> VerificationSummary {
    return VerificationSummary {
        event_count: 0,
        first_diff_step: -1,
        diff_filter_matches: 0,
        dib_125_checksum: 0u64,
        dib_150_checksum: 0u64,
        dib_150_bi_height: 0,
        tsf_nolayout_verified: false,
        uia_node_count: 0,
        uia_invoke_accepted: false,
        uia_stale_rejected: false,
        popup_flipped_inside_work_area: false,
        async_clipboard_roundtrip_ok: false,
        d3d12_standalone_passes: 0,
        d3d12_borrowed_hud_passes: 0,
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

// End-to-end verification of the Chinese Replay Inspector running on `zui_platform_win32`.
pub fn run_win32_dual_host_verification() -> VerificationSummary {
    // 1. Build 520-event Chinese replay dataset + comparison recording
    let pair = build_comparison_pair(520);
    let doc = pair.0;
    let doc_b = pair.1;
    let diff_report = zui_data.compare_recordings(doc^, doc_b^);
    let first_diff = diff_report.first_diff_step();
    if doc.len() != 520 || first_diff != 11 {
        return empty_summary(1);
    }

    // 2. Initialize Win32Host at 125% Per-Monitor V2 DPI (120 DPI) on 960x540 logical viewport
    var host = win32.Win32Host.new(1u64, 960.0, 540.0, 120u32);
    if host.dpi.scale_factor() != 1.25 {
        return empty_summary(2);
    }

    // 3. Build shared Chinese Replay Inspector UI with `zui_controls.UiBuilder`
    var built = build_inspector_ui(host.driver.root, 1u64, doc^, "事件", false, 0, true) match {
        .ok(b) => b,
        .err(_) => { return empty_summary(3); }
    };

    var focus = zui_controls.FocusManager.new();
    let _ = focus.focus_node(built.tree~, built.search_el.node_id);

    var styles = zui_style.StyleRegistry.new();
    let theme = zui_style.Theme.dark();
    var fonts = zui_text.FontRegistry.with_default_linux_fonts();
    let provider = zui_text.UnicodeProvider.builtin();
    var raster_cache = zui_text.GlyphRasterCache.new(2097152);

    // 4. Layout + Paint + SoftwareSurface -> Top-Down 32-bit BGRA Win32 DIB @ 125% DPI
    zui_controls.layout_controls(built.tree~, host.driver.env^, styles~, theme^, fonts~, provider^);
    var dl_125 = zui_2d.DrawList.new();
    zui_controls.paint_controls(built.tree^, styles^, theme^, fonts~, raster_cache~, dl_125~);

    var surf_125 = zui_2d.SoftwareSurface.new(480, 270, host.dpi.scale_factor(), host.driver.surface);
    let bg = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(18u8, 20u8, 24u8));
    surf_125.clear(bg);
    surf_125.rasterize(dl_125^);
    let dib_125 = host.present_frame(surf_125^);
    if dib_125.header.bi_height != -270 || dib_125.checksum != surf_125.checksum_u64() || dib_125.checksum == 0u64 {
        return empty_summary(4);
    }

    // 5. Dynamic WM_DPICHANGED: 125% (120 DPI) -> 150% (144 DPI)
    host.on_dpi_changed(144u32, 960.0, 540.0);
    if host.dpi.scale_factor() != 1.5 {
        return empty_summary(5);
    }
    zui_controls.layout_controls(built.tree~, host.driver.env^, styles~, theme^, fonts~, provider^);
    var dl_150 = zui_2d.DrawList.new();
    zui_controls.paint_controls(built.tree^, styles^, theme^, fonts~, raster_cache~, dl_150~);
    let glyph_cnt = dl_150.glyph_count();
    let mask_cnt = dl_150.mask_count();

    var surf_150 = zui_2d.SoftwareSurface.new(540, 304, host.dpi.scale_factor(), host.driver.surface);
    surf_150.clear(bg);
    surf_150.rasterize(dl_150^);
    let dib_150 = host.present_frame(surf_150^);
    if dib_150.header.bi_height != -304 || dib_150.checksum != surf_150.checksum_u64() || dib_150.bgra_bytes.len() != 540 * 304 * 4 {
        return empty_summary(6);
    }

    // 6. TSF (`TsfTextStoreAdapter`) UTF-16 ACP Chinese IME lock + "差异" edit + TS_E_NOLAYOUT on surface detach
    let sess_id = host.driver.mint_text_session_id(built.search_el.slot);
    var ts = zui_host.TextSession.open(sess_id, built.search_el.binding, "搜索", 1u64, false);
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
    host.driver.detach_surface();
    ts.on_surface_detached();
    let ext_detached = tsf.get_text_ext(ts^, host.driver.env.rev);
    let nolayout_ok = ext_detached.0 == win32.ts_e_nolayout()
        && bytes_equal(ts.committed_bytes(), "差异")
        && ts.sel_anchor_byte == 0
        && ts.sel_active_byte == 6;
    tsf.release_lock();
    if !nolayout_ok { return empty_summary(15); }

    // Re-attach surface cleanly
    let _ = host.driver.attach_surface(960.0, 540.0, host.dpi.scale_factor());

    // Filter ReplayDocument using the TSF-committed Chinese query "差异"
    var qf = zui_data.QueryFilter.empty();
    qf.query_text = zui_data.string_from_bytes_lossless(ts.committed_bytes());
    let filt = zui_data.filter_replay_document(doc^, qf^, 2u64);
    if filt.matched_indices.len() == 0 { return empty_summary(16); }

    // 7. UIA (`UiaBridge`) sync from `zui_controls.sync_semantics` + "定位首差" invoke + stale rejection
    var a11y = zui_host.SemanticsTree.new(host.driver.root);
    let _ = zui_controls.sync_semantics(built.tree^, a11y~);
    var uia = win32.UiaBridge.new(host.driver.root);
    uia.sync_from_semantics(a11y^);
    if uia.nodes.len() < 8 { return empty_summary(17); }

    let uia_ok = uia.invoke_node(a11y^, built.jump_btn_el.node_id, built.jump_btn_el.binding) match {
        zui_host.SemanticsActionOutcome.Accepted => true,
        _ => false,
    };
    let stale_binding = zui_abi.BindingId.new(host.driver.root, built.jump_btn_el.slot, built.jump_btn_el.binding.node_gen, 999u64);
    let uia_stale_rej = uia.invoke_node(a11y^, built.jump_btn_el.node_id, stale_binding) match {
        zui_host.SemanticsActionOutcome.RejectedRevokedNode => true,
        _ => false,
    };
    if !uia_ok || !uia_stale_rej { return empty_summary(18); }

    // Route verified UIA invocation through shared ActionRouter
    var router = zui_controls.ActionRouter.new();
    let req_jump = zui_host.SemanticsActionRequest {
        root: host.driver.root,
        tree_gen: a11y.tree_gen,
        node_id: built.jump_btn_el.node_id,
        binding: built.jump_btn_el.binding,
        action_bit: zui_host.act_click(),
        item_key: zui_abi.ItemKey.invalid(),
    };
    let jump_act = router.dispatch_semantics_action(built.tree~, focus~, a11y^, req_jump);
    if !zui_controls.action_status_is_ok(jump_act.status) || jump_act.action_id != act_jump_first_diff() {
        return empty_summary(19);
    }

    // 8. GM Rule #1: Win32 monitor work-area parent-relative popup flip/slide
    let pop_idx = built.tree.find_index_by_node_id(built.detail_popup_el.node_id);
    let pop_anchor = built.tree.nodes.as_slice()[pop_idx].popup_anchor;
    let monitor_work = zui_abi.RectI.new(0, 0, 1920, 1040);
    // Parent window origin at (650, 200) px -> at 1.5x scale, anchor is at (1670, 860) px near bottom-right:
    // below-anchor overflows 1040 (flips above!) and width 360px overflows 1920 (slides left!).
    let placed = win32.resolve_win32_popup(
        pop_anchor,
        zui_abi.SizeF.new(240.0, 120.0),
        zui_abi.PointF.new(650.0, 200.0),
        monitor_work,
        host.dpi.scale_factor(),
    );
    let popup_ok = placed.screen_rect_px.bottom() <= monitor_work.bottom()
        && placed.screen_rect_px.right() <= monitor_work.right()
        && placed.screen_rect_px.x >= monitor_work.x
        && placed.screen_rect_px.y >= monitor_work.y
        && placed.screen_rect_px.bottom() <= 860; // flipped above anchor!
    if !popup_ok { return empty_summary(20); }

    // 9. GM Rule #2: Async "复制位置" clipboard copy + read via `Win32Host.pump_clipboard_requests()`
    let tok = host.driver.mint_gesture_token(1000u64);
    let loc_payload = "定位首差:step#11@183337us";
    let wr = host.driver.services.submit_request(
        zui_host.ServiceKind.ClipboardWriteText,
        tok,
        built.copy_btn_el.binding.node_gen,
        built.copy_btn_el.slot,
        built.copy_btn_el.binding.binding_gen,
        loc_payload,
    );
    let pumped_w = host.pump_clipboard_requests();
    let rd = host.driver.services.submit_request(
        zui_host.ServiceKind.ClipboardReadText,
        tok,
        built.copy_btn_el.binding.node_gen,
        built.copy_btn_el.slot,
        built.copy_btn_el.binding.binding_gen,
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

    // 10. D3D12Backend: Independent SwapChain + Borrowed CommandList HUD (`zui_timeline` + `zui_gfx`) + DXGI Device Removed
    let vp = zui_abi.RectF.new(0.0, 0.0, 960.0, 540.0);
    var tl = zui_timeline.TimelineView.from_replay_document(doc^, zui_abi.RectF.new(0.0, 380.0, 960.0, 140.0));
    var hud_dl = zui_2d.DrawList.new();
    let _ = tl.record_draw_list(hud_dl~);

    let no_uploads: Vec<zui_gfx.PendingAtlasUpload> = Vec.new();

    // 10a. Standalone SwapChain D3D12 encoding
    var d3d_standalone = win32.D3D12Backend.new_standalone(1u64, host.driver.surface);
    let opts_sa = zui_gfx.PrepareOptions.standalone_window(
        host.driver.root,
        host.driver.surface,
        d3d_standalone.device_state.device,
        vp,
        host.dpi.scale_factor(),
    );
    let prep_sa = zui_gfx.prepare_frame(dl_150^, no_uploads.as_slice(), opts_sa);
    if !d3d_standalone.encode_prepared(prep_sa^) || d3d_standalone.recorded_passes <= 0 {
        return empty_summary(22);
    }

    // 10b. Borrowed CommandList HUD D3D12 encoding (MUST preserve underlying host 3D scene!)
    var d3d_hud = win32.D3D12Backend.new_borrowed_hud(2u64, host.driver.surface);
    let opts_hud = zui_gfx.PrepareOptions.borrowed_hud(
        host.driver.root,
        host.driver.surface,
        d3d_hud.device_state.device,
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

    // 10c. DXGI_ERROR_DEVICE_REMOVED retirement & clean recovery onto new device generation!
    d3d_hud.on_dxgi_device_removed();
    let lost_ok = d3d_hud.device_removed_count == 1 && !d3d_hud.root_signature_bound;
    var d3d_recovered = win32.D3D12Backend.new_borrowed_hud(3u64, host.driver.surface);
    let opts_rec = zui_gfx.PrepareOptions.borrowed_hud(
        host.driver.root,
        host.driver.surface,
        d3d_recovered.device_state.device,
        vp,
        host.dpi.scale_factor(),
    );
    let prep_rec = zui_gfx.prepare_frame(hud_dl^, no_uploads.as_slice(), opts_rec);
    let rec_ok = lost_ok && d3d_recovered.encode_prepared(prep_rec^);
    if !rec_ok { return empty_summary(26); }

    return VerificationSummary {
        event_count: doc.len(),
        first_diff_step: first_diff,
        diff_filter_matches: filt.matched_indices.len(),
        dib_125_checksum: dib_125.checksum,
        dib_150_checksum: dib_150.checksum,
        dib_150_bi_height: dib_150.header.bi_height,
        tsf_nolayout_verified: nolayout_ok,
        uia_node_count: uia.nodes.len(),
        uia_invoke_accepted: uia_ok,
        uia_stale_rejected: uia_stale_rej,
        popup_flipped_inside_work_area: popup_ok,
        async_clipboard_roundtrip_ok: clip_ok,
        d3d12_standalone_passes: d3d_standalone.recorded_passes,
        d3d12_borrowed_hud_passes: d3d_hud.recorded_passes,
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

    let _ = io.println("=== ZUI Chinese Replay Inspector · Win32 Dual-Host Verification (v0.6.2) ===");
    print_kv_i64("  Replay events loaded (Chinese demo)      : ", s.event_count);
    print_kv_i64("  First diff step located (定位首差)        : ", s.first_diff_step);
    print_kv_i64("  Filtered matches for TSF query '差异'     : ", s.diff_filter_matches);
    print_kv_i64("  Rendered Chinese/Latin glyphs / masks    : ", s.glyph_count);
    print_kv_i64("  Top-Down BGRA DIB bi_height @ 150% DPI   : ", i64(s.dib_150_bi_height));
    print_kv_i64("  UIA provider nodes synced                : ", s.uia_node_count);
    print_kv_i64("  D3D12 Standalone SwapChain passes        : ", s.d3d12_standalone_passes);
    print_kv_i64("  D3D12 Borrowed CommandList HUD passes    : ", s.d3d12_borrowed_hud_passes);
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
