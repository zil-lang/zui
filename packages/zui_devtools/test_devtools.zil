// Unit tests for zui_devtools: bounded DiagRecorder + password redaction,
// pixel/ItemKey InspectIndex, and structured cross-platform capability matrix invariants.

import lib as devtools;
import zui_abi;
import zui_style;
import zui_2d;
import zui_gfx;
import zui_host;
import std.string as string;

fn bytes_eq(a: [u8]^, b: [u8]^) -> bool {
    if a.len() != b.len() { return false; }
    var i: i64 = 0;
    while i < a.len() {
        if a[i] != b[i] { return false; }
        i += 1;
    }
    return true;
}

pub fn test_diag_recorder_bounded_ring_rollover_and_opt_in() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);

    // 1. Disabled recorder has zero stored entries (zero-cost opt-in).
    var off = devtools.DiagRecorder.disabled();
    let s0 = off.record_input(100u64, root, devtools.TraceEventKind.InputKey, 1u64, "a", devtools.SensitivityLevel.Public, false);
    if s0 != 0u64 || off.len() != 0 || off.total_recorded != 0u64 { return 1; }

    // 2. Bounded ring buffer with max_entries == 3; push 5 events -> keeps latest 3 in chronological order!
    var rec = devtools.DiagRecorder.new(3, true);
    let _ = rec.record_invalidation(10u64, root, 1u64, zui_abi.ItemKey.invalid(), zui_style.InvalidationScope.PaintOnly, 0, "e1");
    let _ = rec.record_invalidation(20u64, root, 2u64, zui_abi.ItemKey.invalid(), zui_style.InvalidationScope.Layout, 2, "e2");
    let _ = rec.record_invalidation(30u64, root, 3u64, zui_abi.ItemKey.invalid(), zui_style.InvalidationScope.Full, 3, "e3");
    let _ = rec.record_invalidation(40u64, root, 4u64, zui_abi.ItemKey.invalid(), zui_style.InvalidationScope.PaintOnly, 0, "e4");
    let _ = rec.record_invalidation(50u64, root, 5u64, zui_abi.ItemKey.invalid(), zui_style.InvalidationScope.Layout, 1, "e5");

    if rec.len() != 3 { return 2; }
    if rec.total_recorded != 5u64 { return 3; }
    if rec.dropped_overwritten != 2u64 { return 4; }

    let ordered = rec.oldest_to_newest();
    let os = ordered.as_slice();
    if os.len() != 3 { return 5; }
    if os[0].seq != 3u64 || os[1].seq != 4u64 || os[2].seq != 5u64 { return 6; }
    if !bytes_eq(string.as_bytes(os[0].summary^), "e3") { return 7; }
    if !bytes_eq(string.as_bytes(os[2].summary^), "e5") { return 8; }
    return 0;
}

pub fn test_diag_recorder_strict_password_and_confidential_redaction() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);
    var rec = devtools.DiagRecorder.new(8, true);

    // 1. Direct password input MUST be redacted before entering ring buffer.
    let _ = rec.record_input(
        100u64, root, devtools.TraceEventKind.InputText, 10u64,
        "SuperSecretPassword123!", devtools.SensitivityLevel.Password, true
    );
    // 2. Confidential action payload MUST also be redacted.
    let _ = rec.record_action(
        200u64, root, 11u64, zui_abi.ItemKey.invalid(),
        "token=sk_live_999", devtools.SensitivityLevel.Confidential
    );
    // 3. Password TextSession auto-redacts even if caller passes raw text!
    let sid = zui_abi.SessionId.new(root, zui_abi.HostViewId.new(1u64, 1u64), 1u32, 1u64);
    let bid = zui_abi.BindingId.new(root, 1u32, 1u64, 1u64);
    let pw_sess = zui_host.TextSession.open(sid, bid, "", 1u64, true);
    let _ = rec.record_text_session_edit(300u64, pw_sess^, "MyBankPin9999");

    // 4. Normal public edit is NOT redacted.
    let pub_sess = zui_host.TextSession.open(sid, bid, "", 1u64, false);
    let _ = rec.record_text_session_edit(400u64, pub_sess^, "public note");

    if rec.redacted_count != 3u64 { return 1; }
    let items = rec.oldest_to_newest();
    let is = items.as_slice();
    if is.len() != 4 { return 2; }
    if !is[0].redacted || !bytes_eq(string.as_bytes(is[0].summary^), "[REDACTED]") { return 3; }
    if !is[1].redacted || !bytes_eq(string.as_bytes(is[1].summary^), "[REDACTED]") { return 4; }
    if !is[2].redacted || !bytes_eq(string.as_bytes(is[2].summary^), "[REDACTED]") { return 5; }
    if is[3].redacted || !bytes_eq(string.as_bytes(is[3].summary^), "public note") { return 6; }

    // 5. Record PreparedFrame batch & culling metrics.
    var dl = zui_2d.DrawList.new();
    let white = zui_abi.LinearRgba.from_straight(1.0f32, 1.0f32, 1.0f32, 1.0f32);
    dl.fill_rect(zui_abi.RectF.new(0.0, 0.0, 40.0, 40.0), zui_abi.CornerRadiiF.zero(), white);
    dl.fill_rect(zui_abi.RectF.new(500.0, 500.0, 40.0, 40.0), zui_abi.CornerRadiiF.zero(), white);
    let no_uploads: Vec<zui_gfx.PendingAtlasUpload> = Vec.new();
    let opts = zui_gfx.PrepareOptions.standalone_window(
        root, zui_abi.SurfaceId.new(1u64, 1u64), zui_abi.DeviceId.new(1u64, 1u64),
        zui_abi.RectF.new(0.0, 0.0, 200.0, 200.0), 1.0
    );
    let frame = zui_gfx.prepare_frame(dl^, no_uploads.as_slice(), opts);
    let _ = rec.record_prepared_frame(500u64, frame^);
    rec.latest() match {
        Option.None() => { return 7; }
        Option.Some(e) => {
            if e.batch_count != 1 || e.culled_ops != 1 || e.output_seq.seq != 1u64 { return 8; }
        }
    };
    return 0;
}

pub fn test_inspect_index_pixel_reverse_paint_order_and_item_key() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);
    let out_seq = zui_abi.OutputSeq { seq: 17u64 };
    var idx = devtools.InspectIndex.new(root, out_seq);

    let key_panel = zui_abi.ItemKey.new(1u64, 1u64, 100u64, 1u64);
    let key_row42 = zui_abi.ItemKey.new(1u64, 1u64, 42u64, 3u64);
    let key_hidden = zui_abi.ItemKey.new(1u64, 1u64, 99u64, 1u64);

    // Paint order 0: background panel [0,0,400,300]
    idx.register_node(
        1u64, key_panel, zui_abi.RectF.new(0.0, 0.0, 400.0, 300.0),
        10u32, 24u32, "panel.surface", 2, zui_style.InvalidationScope.PaintOnly,
        false, out_seq, 0, "none", false
    );
    // Paint order 1: foreground row 42 overlapping [20,40,200,36]
    idx.register_node(
        42u64, key_row42, zui_abi.RectF.new(20.0, 40.0, 200.0, 36.0),
        12u32, 188u32, "row.selected.danger", 5, zui_style.InvalidationScope.Layout,
        true, out_seq, 3, "commit_status_failed", false
    );
    // Paint order 2: hidden overlay covering same rect -> MUST be skipped by pick_by_pixel!
    idx.register_node(
        99u64, key_hidden, zui_abi.RectF.new(20.0, 40.0, 200.0, 36.0),
        12u32, 210u32, "tooltip.hidden", 1, zui_style.InvalidationScope.None,
        false, out_seq, 4, "none", true
    );

    // Pixel (50, 50) hits row 42 (topmost visible in reverse paint order), NOT background panel or hidden overlay.
    let picked = idx.pick_by_pixel(50.0, 50.0) match {
        Option.Some(s) => { s }
        Option.None() => { return 1; }
    };
    if picked.node_id != 42u64 || picked.source_file_id != 12u32 || picked.source_line != 188u32 { return 2; }
    if !bytes_eq(string.as_bytes(picked.matched_recipe^), "row.selected.danger") { return 3; }
    if picked.batch_index != 3 || picked.dep_count != 5 || !picked.layout_propagated { return 4; }
    if picked.visible_output_seq.seq != 17u64 { return 5; }

    // Pixel (300, 200) hits background panel.
    let bg = idx.pick_by_pixel(300.0, 200.0) match {
        Option.Some(s) => { s }
        Option.None() => { return 6; }
    };
    if bg.node_id != 1u64 || bg.layout_propagated { return 7; }

    // Lookup by business ItemKey returns exact declaration site, recipe, and batch.
    let by_key = idx.find_by_item_key(key_row42) match {
        Option.Some(s) => { s }
        Option.None() => { return 8; }
    };
    if by_key.node_id != 42u64 || by_key.source_line != 188u32 || by_key.batch_index != 3 { return 9; }
    if idx.count_layout_propagated() != 1 { return 10; }
    return 0;
}

pub fn test_capability_matrix_invariants_and_honesty() -> i32 {
    let matrix = devtools.build_capability_matrix();
    let ms = matrix.as_slice();
    if devtools.validate_capability_matrix(ms) != 0 { return 1; }

    // Verify specific rows & explicit missing capability honesty.
    let idx_wl = devtools.find_capability_row(ms, devtools.TargetPlatform.LinuxWaylandVulkan);
    if idx_wl < 0 { return 2; }
    let wl = ms[idx_wl]^;
    if !devtools.verification_status_eq(wl.verification, devtools.VerificationStatus.NativeVerified) { return 3; }
    if !devtools.feature_support_eq(wl.ime_support, devtools.FeatureSupport.Supported) { return 4; }

    let idx_win = devtools.find_capability_row(ms, devtools.TargetPlatform.WindowsWin32D3D12);
    if idx_win < 0 { return 5; }
    let win = ms[idx_win]^;
    if !devtools.verification_status_eq(win.verification, devtools.VerificationStatus.ContractOnly) { return 6; }
    // ContractOnly host MUST NOT falsely claim NativeVerified IME/A11y Supported.
    if devtools.feature_support_eq(win.ime_support, devtools.FeatureSupport.Supported) { return 7; }

    let idx_hud = devtools.find_capability_row(ms, devtools.TargetPlatform.GameHudBorrowedPass);
    if idx_hud < 0 { return 8; }
    let hud = ms[idx_hud]^;
    let is_borrowed = hud.caps.pass_authority match { zui_abi.PassAuthority.BorrowedPass => { true } _ => { false } };
    let is_overlay = hud.caps.popup_mode match { zui_abi.PopupMode.InSurfaceOverlay => { true } _ => { false } };
    if !is_borrowed || !is_overlay { return 9; }
    if !devtools.feature_support_eq(hud.ime_support, devtools.FeatureSupport.Unsupported) { return 10; }

    // Verify dishonesty detector rejects a row claiming IME Supported when caps.has_ime == false!
    var dishonest = devtools.PlatformCapabilityRow {
        platform: devtools.TargetPlatform.LinuxHeadless,
        name: string.empty(),
        category: devtools.SurfaceCategory.HeadlessConsumer,
        verification: devtools.VerificationStatus.NativeVerified,
        caps: zui_abi.HostCapabilities.headless(),
        gpu_backend: string.empty(),
        ime_support: devtools.FeatureSupport.Supported,
        a11y_support: devtools.FeatureSupport.Supported,
        same_source_ts: devtools.FeatureSupport.Unsupported,
        unsupported_notes: string.empty(),
    };
    if dishonest.claims_supported_honestly() { return 11; }
    return 0;
}

pub fn test_inspect_explanation_and_all_eight_platform_rows() -> i32 {
    // 1. Verify InspectSnapshot explanation & find_by_node_id + invalid key miss.
    let root = zui_abi.RootId.new(2u64, 1u64);
    var idx = devtools.InspectIndex.new(root, zui_abi.OutputSeq { seq: 9u64 });
    let key = zui_abi.ItemKey.new(3u64, 1u64, 77u64, 1u64);
    idx.register_node(
        77u64, key, zui_abi.RectF.new(10.0, 10.0, 80.0, 24.0),
        4u32, 91u32, "badge.warn", 3, zui_style.InvalidationScope.PaintOnly,
        false, zui_abi.OutputSeq { seq: 9u64 }, 2, "set_status", false
    );
    idx.find_by_item_key(zui_abi.ItemKey.invalid()) match {
        Option.None() => {}
        Option.Some(_) => { return 1; }
    };
    let snap = idx.find_by_node_id(77u64) match {
        Option.Some(s) => { s }
        Option.None() => { return 2; }
    };
    if !bytes_eq(
        string.as_bytes(snap.explanation^),
        "recipe=badge.warn invalidation=paint-only layout_propagated=false deps=3 batch=2 out_seq=9"
    ) {
        return 3;
    }

    // 2. Verify all 8 platform targets exist and mobile/web targets advertise InSurfaceOverlay.
    let matrix = devtools.build_capability_matrix();
    let ms = matrix.as_slice();
    let i_head = devtools.find_capability_row(ms, devtools.TargetPlatform.LinuxHeadless);
    let i_mac = devtools.find_capability_row(ms, devtools.TargetPlatform.AppleMacOsMetal);
    let i_ios = devtools.find_capability_row(ms, devtools.TargetPlatform.AppleIosMetal);
    let i_and = devtools.find_capability_row(ms, devtools.TargetPlatform.AndroidVulkan);
    let i_web = devtools.find_capability_row(ms, devtools.TargetPlatform.WebCanvasWebGpu);
    if i_head < 0 || i_mac < 0 || i_ios < 0 || i_and < 0 || i_web < 0 { return 4; }

    let mac_sub = ms[i_mac].caps.popup_mode match { zui_abi.PopupMode.HostPositionedSubsurface => { true } _ => { false } };
    if !mac_sub || !ms[i_mac].caps.has_clipboard_async { return 5; }
    let ios_ov = ms[i_ios].caps.popup_mode match { zui_abi.PopupMode.InSurfaceOverlay => { true } _ => { false } };
    let and_ov = ms[i_and].caps.popup_mode match { zui_abi.PopupMode.InSurfaceOverlay => { true } _ => { false } };
    let web_ov = ms[i_web].caps.popup_mode match { zui_abi.PopupMode.InSurfaceOverlay => { true } _ => { false } };
    if !ios_ov || !and_ov || !web_ov { return 6; }
    if ms[i_web].caps.has_system_fonts { return 7; }
    return 0;
}

