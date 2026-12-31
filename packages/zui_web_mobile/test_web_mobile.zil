// Comprehensive unit tests for zui_web_mobile (Web/Wasm32+WebGPU, Apple macOS/iOS+Metal, Android).
import lib as zui_wm;
import zui_abi;
import zui_2d;
import zui_gfx;
import zui_host;
import std.string;

fn bytes_equal(a: [u8]^, b: [u8]^) -> bool {
    if a.len() != b.len() { return false; }
    var i: i64 = 0;
    while i < a.len() {
        if a[i] != b[i] { return false; }
        i += 1;
    }
    return true;
}

fn f64_near(a: f64, b: f64, eps: f64) -> bool {
    let d = if a >= b { a - b } else { b - a };
    return d <= eps;
}

// ---- Test 1: WebGPU lowering (DiscardPrevious -> Clear) & WGSL manifest binding map ----

pub fn test_webgpu_lowering_and_wgsl_bindings() -> i32 {
    let gpu = zui_wm.WebGpuBackend.new();

    var plan = zui_gfx.RenderPlan.new();
    var p0_desc = zui_gfx.PassDesc.new(
        1u64,
        zui_gfx.PassKind.MainOpaque,
        zui_abi.RectF.new(0.0, 0.0, 1280.0, 720.0),
        zui_abi.RectI.new(0, 0, 1280, 720),
    );
    p0_desc.color_attachments.push(zui_gfx.AttachmentAccess.full_coverage_overwrite_target(
        10u64,
        zui_gfx.PixelFormat.Bgra8UnormSrgb,
        true,
    ));
    let idx0 = plan.add_pass(zui_gfx.RenderPassPlan {
        desc: p0_desc,
        is_borrowed_host_pass: false,
        allows_transient_memory: false,
    });

    var p1_desc = zui_gfx.PassDesc.new(
        2u64,
        zui_gfx.PassKind.HudOverlay,
        zui_abi.RectF.new(0.0, 0.0, 1280.0, 720.0),
        zui_abi.RectI.new(0, 0, 1280, 720),
    );
    p1_desc.color_attachments.push(zui_gfx.AttachmentAccess.preserved_hud_target(
        10u64,
        zui_gfx.PixelFormat.Bgra8UnormSrgb,
    ));
    let idx1 = plan.add_pass(zui_gfx.RenderPassPlan {
        desc: p1_desc,
        is_borrowed_host_pass: false,
        allows_transient_memory: false,
    });
    plan.add_dependency(idx0, idx1, 10u64, 0u32);

    let lowered = gpu.lower_plan(plan^) match {
        .ok(lp) => lp,
        .err(_) => { return 1; }
    };
    if lowered.discard_previous_lowered_count != 1 { return 2; }
    if lowered.passes.len() != 2 { return 3; }

    // Pass 0 MUST have lowered DiscardPrevious -> WebGpuLoadOp.Clear!
    let c0 = lowered.passes.at(0).color_attachments.at(0).*;
    if !zui_wm.webgpu_load_op_eq(c0.load_op, zui_wm.WebGpuLoadOp.Clear) { return 4; }
    if !zui_wm.webgpu_store_op_eq(c0.store_op, zui_wm.WebGpuStoreOp.Store) { return 5; }

    // Pass 1 HUD overlay MUST preserve Load & Store!
    let c1 = lowered.passes.at(1).color_attachments.at(0).*;
    if !zui_wm.webgpu_load_op_eq(c1.load_op, zui_wm.WebGpuLoadOp.Load) { return 6; }
    if !zui_wm.webgpu_store_op_eq(c1.store_op, zui_wm.WebGpuStoreOp.Store) { return 7; }

    // All 4 core WGSL manifests mapped!
    if lowered.bindings.len() != 4 { return 8; }
    if lowered.bindings.at(0).stride != 64u32 || lowered.bindings.at(0).entries.len() != 5 { return 9; }

    // Invalid plan (DiscardPrevious on HUD overlay preserving prior scene) MUST fail!
    var bad_plan = zui_gfx.RenderPlan.new();
    var bad_desc = zui_gfx.PassDesc.new(
        99u64,
        zui_gfx.PassKind.HudOverlay,
        zui_abi.RectF.new(0.0, 0.0, 100.0, 100.0),
        zui_abi.RectI.new(0, 0, 100, 100),
    );
    bad_desc.color_attachments.push(zui_gfx.AttachmentAccess.full_coverage_overwrite_target(
        10u64,
        zui_gfx.PixelFormat.Bgra8UnormSrgb,
        true,
    ));
    let _ = bad_plan.add_pass(zui_gfx.RenderPassPlan {
        desc: bad_desc,
        is_borrowed_host_pass: false,
        allows_transient_memory: false,
    });
    gpu.lower_plan(bad_plan^) match {
        .ok(_) => { return 10; }
        .err(e) => {
            e match {
                zui_wm.WebGpuError.PlanInvalid => {}
                _ => { return 11; }
            };
        }
    };
    return 0;
}

// ---- Test 2: Wasm32 bytes-v1 64 KiB 16-byte-aligned DrawList round-trip ----

pub fn test_wasm_bytes_v1_drawlist_roundtrip() -> i32 {
    var list = zui_2d.DrawList.new();
    let red = zui_abi.LinearRgba.from_straight(1.0f32, 0.25f32, 0.0f32, 0.5f32);
    list.fill_rect(zui_abi.RectF.new(10.5, 20.25, 100.0, 48.0), zui_abi.CornerRadiiF.all(6.0), red);
    list.stroke_rect(zui_abi.RectF.new(12.0, 22.0, 96.0, 44.0), zui_abi.CornerRadiiF.zero(), 1.5, red);
    list.push_op(zui_2d.DrawOp.PushClip(zui_2d.ClipRectOp {
        rect: zui_abi.RectF.new(0.0, 0.0, 320.0, 240.0),
        radii: zui_abi.CornerRadiiF.zero(),
    }));
    let g_idx = list.push_glyph(zui_abi.PlacedGlyph {
        font: zui_abi.FontFaceId.new(3u64, 2u64),
        glyph_id: 42u32,
        codepoint: 20013u32, // '中'
        x: 16.0,
        y: 32.0,
        advance: 14.5,
        byte_start: 0,
        byte_end: 3,
        font_size_px: 16.0f32,
    });
    list.push_op(zui_2d.DrawOp.GlyphRun(zui_2d.GlyphRunOp {
        origin: zui_abi.PointF.new(10.0, 24.0),
        glyph_start: g_idx,
        glyph_count: 1,
        color: red,
    }));
    list.push_op(zui_2d.DrawOp.PopClip);
    list.push_op(zui_2d.DrawOp.PushOpacityGroup(zui_2d.OpacityGroupOp {
        bounds: zui_abi.RectF.new(0.0, 0.0, 200.0, 100.0),
        opacity: 0.75f32,
    }));
    list.push_op(zui_2d.DrawOp.PopOpacityGroup);

    var win = zui_wm.WasmBytesV1Window.new(0);
    let nbytes = win.encode_draw_list(list^) match {
        .ok(n) => n,
        .err(_) => { return 1; }
    };
    if nbytes <= 32 || nbytes > zui_wm.wasm_bytes_v1_window_size() { return 2; }
    if !win.is_16byte_aligned() { return 3; }

    let decoded = win.decode_draw_list() match {
        .ok(d) => d,
        .err(_) => { return 4; }
    };
    if decoded.op_count() != list.op_count() || decoded.glyph_count() != 1 { return 5; }

    // Verify first op FillRect round-trip accuracy.
    decoded.ops.at(0) match {
        zui_2d.DrawOp.FillRect(op)^ => {
            if !f64_near(op.rect.x, 10.5, 0.001) || !f64_near(op.rect.y, 20.25, 0.001) { return 6; }
            if !f64_near(op.radii.tl, 6.0, 0.001) { return 7; }
        }
        _ => { return 8; }
    };
    let dg = decoded.glyphs.at(0).*;
    if dg.glyph_id != 42u32 || dg.codepoint != 20013u32 || !f64_near(dg.advance, 14.5, 0.001) {
        return 9;
    }

    // Mutate one payload byte -> checksum MUST catch corruption!
    var corrupted: Vec<u8> = Vec.new();
    let orig = win.packet_bytes();
    var ci: i64 = 0;
    while ci < orig.len() {
        corrupted.push(orig[ci]);
        ci += 1;
    }
    let old_b = corrupted.as_slice()[32];
    corrupted.as_mut_slice()[32] = old_b |^ 255u8;
    zui_wm.decode_wasm_bytes_v1_packet(corrupted.as_slice()) match {
        .ok(_) => { return 10; }
        .err(e) => {
            e match {
                zui_wm.WasmPacketError.ChecksumMismatch => {}
                _ => { return 11; }
            };
        }
    };
    return 0;
}

// ---- Test 3: WebHost gesture-gated clipboard, InSurfaceOverlay popup, single-authority A11y DOM ----

pub fn test_web_host_clipboard_popup_and_single_authority_a11y() -> i32 {
    var host = zui_wm.WebHost.new(1u64, 1024.0, 768.0, 2.0);

    // Clipboard read WITHOUT valid user gesture MUST be rejected (GM Rule #2).
    let denied = host.request_clipboard_read(zui_abi.GestureToken.none(), 1u64, 0u32, 1u64);
    denied.status match {
        zui_host.ServiceStatus.DeniedNoGesture => {}
        _ => { return 1; }
    };

    // Clipboard read WITH valid gesture enters Pending, then resolves asynchronously.
    let gesture = host.driver.mint_gesture_token(1000u64);
    let rec = host.request_clipboard_read(gesture, 1u64, 0u32, 1u64);
    rec.status match {
        zui_host.ServiceStatus.Pending => {}
        _ => { return 2; }
    };
    let ok = host.deliver_clipboard_completion(rec.ticket, "粘贴内容", true);
    if !ok { return 3; }
    host.driver.services.read_fulfilled_bytes(rec.ticket) match {
        Option.Some(s) => {
            if !bytes_equal(string.as_bytes(s^), "粘贴内容") { return 4; }
        }
        Option.None() => { return 5; }
    };

    // Single-surface popup (InSurfaceOverlay, parent-relative, flips above bottom edge).
    host.driver.caps.popup_mode match {
        zui_abi.PopupMode.InSurfaceOverlay => {}
        _ => { return 6; }
    };
    let bid = zui_abi.BindingId.new(host.driver.root, 0u32, 1u64, 1u64);
    let anchor = zui_abi.PopupAnchor.below(zui_abi.RectF.new(950.0, 720.0, 60.0, 30.0));
    let popped = host.open_popup(1u64, bid, anchor, zui_abi.SizeF.new(180.0, 120.0));
    // Must flip above anchor (y < 720) and slide inside right edge (right <= 1024).
    if popped.y >= 720.0 || popped.right() > 1024.0 { return 7; }

    // Accessible DOM mirror enforces single authority (canvas aria-hidden=true, no duplicate node, <=1 focus).
    var f1 = zui_host.SemanticsFlags.default_flags();
    f1.focusable = true;
    f1.focused = true;
    let n1 = zui_host.SemanticsNode.new(10u64, bid, zui_host.SemanticsRole.Button, "提交", "", f1, zui_host.act_click(), 0u64);
    var f2 = zui_host.SemanticsFlags.default_flags();
    f2.password = true;
    let n2 = zui_host.SemanticsNode.new(20u64, bid, zui_host.SemanticsRole.TextInput, "密码", "secret", f2, zui_host.act_set_value(), 0u64);
    host.driver.a11y.push_node(n1);
    host.driver.a11y.push_node(n2);
    let _ = host.driver.a11y.publish_snapshot();

    let count = host.sync_accessible_dom();
    if count != 2 { return 8; }
    if !host.a11y_dom.canvas_aria_hidden || !host.a11y_dom.verify_single_authority() { return 9; }
    // Password value must be scrubbed in mirror DOM!
    if string.byte_len(host.a11y_dom.nodes.at(1).value^) != 0 { return 10; }
    return 0;
}

// ---- Test 4: Metal MTLLoadAction / MTLStoreAction / Memoryless lowering ----

pub fn test_metal_lowering_hud_and_transient_msaa_memoryless() -> i32 {
    let metal = zui_wm.MetalBackend.new();

    // HUD overlay target (Load + Store) -> Load(1), Store(1), Private(2).
    let hud_att = zui_gfx.AttachmentAccess.preserved_hud_target(1u64, zui_gfx.PixelFormat.Bgra8UnormSrgb);
    let m_hud = metal.lower_attachment(hud_att);
    if zui_wm.mtl_load_action_code(m_hud.load_action) != 1u32 { return 1; }
    if zui_wm.mtl_store_action_code(m_hud.store_action) != 1u32 { return 2; }
    if zui_wm.mtl_storage_mode_code(m_hud.storage_mode) != 2u32 { return 3; }

    // Full-coverage DiscardPrevious + Store -> DontCare(0), Store(1), Private(2).
    let ov_att = zui_gfx.AttachmentAccess.full_coverage_overwrite_target(2u64, zui_gfx.PixelFormat.Bgra8UnormSrgb, true);
    let m_ov = metal.lower_attachment(ov_att);
    if zui_wm.mtl_load_action_code(m_ov.load_action) != 0u32 { return 4; }
    if zui_wm.mtl_store_action_code(m_ov.store_action) != 1u32 { return 5; }

    // Transient 4x MSAA color resolving to target 10 -> Clear(2), MultisampleResolve(2), Memoryless(3)!
    let msaa_att = zui_gfx.AttachmentAccess.transient_msaa_color(
        11u64,
        10u64,
        zui_gfx.PixelFormat.Bgra8UnormSrgb,
        4u8,
        zui_abi.LinearRgba.transparent(),
    );
    let m_msaa = metal.lower_attachment(msaa_att);
    if zui_wm.mtl_load_action_code(m_msaa.load_action) != 2u32 { return 6; }
    if zui_wm.mtl_store_action_code(m_msaa.store_action) != 2u32 { return 7; }
    if zui_wm.mtl_storage_mode_code(m_msaa.storage_mode) != 3u32 { return 8; }

    // Transient stencil -> Clear(2), DontCare(0), Memoryless(3)!
    let st_att = zui_gfx.AttachmentAccess.transient_stencil(12u64);
    let m_st = metal.lower_attachment(st_att);
    if zui_wm.mtl_load_action_code(m_st.load_action) != 2u32 { return 9; }
    if zui_wm.mtl_store_action_code(m_st.store_action) != 0u32 { return 10; }
    if zui_wm.mtl_storage_mode_code(m_st.storage_mode) != 3u32 { return 11; }

    // Lower full plan with MSAA + transient stencil -> allows_memoryless_tile == true.
    var plan = zui_gfx.RenderPlan.new();
    var pdesc = zui_gfx.PassDesc.new(
        1u64,
        zui_gfx.PassKind.MainOpaque,
        zui_abi.RectF.new(0.0, 0.0, 800.0, 600.0),
        zui_abi.RectI.new(0, 0, 800, 600),
    );
    pdesc.color_attachments.push(msaa_att);
    pdesc.depth_stencil = Option.<zui_gfx.AttachmentAccess>.Some(st_att);
    let _ = plan.add_pass(zui_gfx.RenderPassPlan {
        desc: pdesc,
        is_borrowed_host_pass: false,
        allows_transient_memory: false,
    });
    let mpasses = metal.lower_plan(plan^) match {
        .ok(ps) => ps,
        .err(_) => { return 12; }
    };
    if mpasses.len() != 1 || !mpasses.at(0).allows_memoryless_tile { return 13; }
    return 0;
}

// ---- Test 5: Apple iOS floating keyboard occlusion vs caret reveal + Dynamic Type + Popup modes ----

pub fn test_apple_ios_floating_keyboard_dynamic_type_and_popups() -> i32 {
    var ios = zui_wm.AppleHost.new_ios(2u64, 400.0, 800.0, 3.0, 44.0, 34.0);
    let base_avail = ios.driver.env.available_content_rect();
    if !f64_near(base_avail.h, 722.0, 0.01) { return 1; }

    // Floating keyboard MUST NOT shrink whole layout tree, yet MUST reveal covered caret!
    ios.set_keyboard_occlusion(
        zui_abi.RectF.new(40.0, 520.0, 320.0, 220.0),
        zui_abi.OcclusionKind.FloatingKeyboard,
    );
    let caret = zui_abi.RectF.new(100.0, 580.0, 2.0, 24.0);
    let reveal = ios.compute_caret_reveal(caret, 12.0);
    if reveal.viewport_shrunk { return 2; }
    if !f64_near(reveal.available_content_rect.h, 722.0, 0.01) { return 3; }
    if !reveal.caret_occluded { return 4; }
    // Needed lift = (580 + 24 + 12) - 520 = 96.0
    if !f64_near(reveal.scroll_delta_y, 96.0, 0.01) { return 5; }

    // Caret above floating keyboard is NOT occluded (scroll_delta_y == 0).
    let high_caret = zui_abi.RectF.new(100.0, 200.0, 2.0, 24.0);
    let reveal2 = ios.compute_caret_reveal(high_caret, 12.0);
    if reveal2.caret_occluded || !f64_near(reveal2.scroll_delta_y, 0.0, 0.001) { return 6; }

    // Dynamic Type updates LayoutEnv.text_scale and bumps env.rev.
    let rev_before = ios.driver.env.rev;
    ios.set_dynamic_type_scale(1.35);
    if !f64_near(ios.driver.env.text_scale, 1.35, 0.001) || ios.driver.env.rev <= rev_before {
        return 7;
    }

    // Popup mode: iOS -> InSurfaceOverlay, macOS AppKit -> HostPositionedSubsurface (both parent-relative).
    let bid_ios = zui_abi.BindingId.new(ios.driver.root, 0u32, 1u64, 1u64);
    let ios_pop = ios.lower_popup(1u64, bid_ios, zui_abi.PopupAnchor.below(zui_abi.RectF.new(20.0, 100.0, 80.0, 32.0)), zui_abi.SizeF.new(160.0, 80.0));
    ios_pop.mode match {
        zui_abi.PopupMode.InSurfaceOverlay => {}
        _ => { return 8; }
    };

    var mac = zui_wm.AppleHost.new_macos(3u64, 1440.0, 900.0, 2.0);
    let bid_mac = zui_abi.BindingId.new(mac.driver.root, 0u32, 1u64, 1u64);
    let mac_pop = mac.lower_popup(1u64, bid_mac, zui_abi.PopupAnchor.below(zui_abi.RectF.new(20.0, 100.0, 80.0, 32.0)), zui_abi.SizeF.new(160.0, 80.0));
    mac_pop.mode match {
        zui_abi.PopupMode.HostPositionedSubsurface => {}
        _ => { return 9; }
    };
    return 0;
}

// ---- Test 6: Apple UITextInput / NSTextInputClient marked-text UTF-16 bridge ----

pub fn test_apple_marked_text_utf16_bridge() -> i32 {
    var mac = zui_wm.AppleHost.new_macos(4u64, 1280.0, 800.0, 2.0);
    let sid = mac.driver.mint_text_session_id(0u32);
    let bid = zui_abi.BindingId.new(mac.driver.root, 0u32, 1u64, 1u64);
    var session = zui_host.TextSession.open(sid, bid, "A", 1u64, false);

    // Marked text "nihao" (UTF-16 cursor at 5) updates preedit WITHOUT advancing doc_rev!
    let st1 = mac.set_marked_text_utf16(session~, sid, "nihao", 5);
    st1 match { zui_host.EditStatus.Accepted => {}, _ => { return 1; } };
    if !session.preedit_active || session.doc_rev != 1u64 { return 2; }
    if !bytes_equal(session.preedit_bytes(), "nihao") { return 3; }

    // Commit Chinese text via insertText -> single doc_rev bump, preedit cleared.
    let st2 = mac.insert_text_utf16(session~, sid, "你好");
    st2 match { zui_host.EditStatus.Accepted => {}, _ => { return 4; } };
    if session.preedit_active || session.doc_rev != 2u64 { return 5; }
    if !bytes_equal(session.committed_bytes(), "A你好") { return 6; }

    // UTF-16 selection [1, 3) covers "你好" (bytes [1, 7) in UTF-8!).
    let st3 = mac.set_selected_range_utf16(session~, sid, 1, 3);
    st3 match { zui_host.EditStatus.Accepted => {}, _ => { return 7; } };
    if session.sel_anchor_byte != 1 || session.sel_active_byte != 7 { return 8; }
    return 0;
}

// ---- Test 7: Android SurfaceHolder synchronous surfaceDestroyed deadline ----

pub fn test_android_surface_holder_sync_destroy() -> i32 {
    var android = zui_wm.AndroidHost.new(5u64, 412.0, 915.0, 2.625);
    let old_surf = android.driver.surface;

    if !android.begin_surface_render() { return 1; }
    let _ = android.on_motion_touch(1u64, 0, zui_abi.PointerPhase.Down, zui_abi.PointF.new(50.0, 50.0), 100u64);

    // surfaceDestroyed MUST stop all surface access BEFORE returning while preserving Root!
    let receipt = android.on_surface_destroyed_sync();
    if !receipt.surface_stopped_before_return || receipt.surface_attached_after { return 2; }
    if receipt.in_flight_renders_aborted != 1 || receipt.active_pointers_cancelled != 1 { return 3; }
    if !receipt.root_preserved || !receipt.old_surface.eq(old_surf) { return 4; }
    if android.active_touch_count() != 0 { return 5; }

    // Rendering MUST be rejected while surface is detached!
    if android.begin_surface_render() { return 6; }

    // Re-attach creates a new SurfaceId generation while keeping the same Root.
    let new_surf = android.on_surface_created(412.0, 915.0, 2.625);
    if new_surf.eq(old_surf) || !android.begin_surface_render() { return 7; }
    android.end_surface_render();
    return 0;
}

// ---- Test 8: Android InputConnection nested batch edit & UTF-16 deleteSurroundingText ----

pub fn test_android_input_connection_nested_batch_chinese() -> i32 {
    var android = zui_wm.AndroidHost.new(6u64, 412.0, 915.0, 2.625);
    let sid = android.driver.mint_text_session_id(1u32);
    let bid = zui_abi.BindingId.new(android.driver.root, 1u32, 1u64, 1u64);
    var session = zui_host.TextSession.open(sid, bid, "", 1u64, false);

    // Nested beginBatchEdit (depth 2): inner endBatchEdit returns false, outer returns true!
    android.ic_begin_batch_edit(session~, sid) match { zui_host.EditStatus.Accepted => {}, _ => { return 1; } };
    android.ic_begin_batch_edit(session~, sid) match { zui_host.EditStatus.Accepted => {}, _ => { return 2; } };

    android.ic_set_composing_text_utf16(session~, sid, "zhongguo", 8) match { zui_host.EditStatus.Accepted => {}, _ => { return 3; } };
    android.ic_commit_text_utf16(session~, sid, "中国") match { zui_host.EditStatus.Accepted => {}, _ => { return 4; } };

    let inner_flushed = android.ic_end_batch_edit(session~, sid);
    if inner_flushed { return 5; }
    let outer_flushed = android.ic_end_batch_edit(session~, sid);
    if !outer_flushed { return 6; }
    if !bytes_equal(session.committed_bytes(), "中国") || session.doc_rev != 2u64 { return 7; }

    // deleteSurroundingText(1, 0) deletes 1 UTF-16 code unit ('国', 3 UTF-8 bytes), leaving "中"!
    android.ic_delete_surrounding_text_utf16(session~, sid, 1, 0) match {
        zui_host.EditStatus.Accepted => {}
        _ => { return 8; }
    };
    if !bytes_equal(session.committed_bytes(), "中") || session.doc_rev != 3u64 { return 9; }
    return 0;
}

// ---- Test 9: Android multi-touch by pointerId (NOT actionIndex) & 2.625x DPI snapping ----

pub fn test_android_multitouch_pointer_id_and_2625_dpi() -> i32 {
    var android = zui_wm.AndroidHost.new(7u64, 412.0, 915.0, 2.625);

    // Pointer 10 (actionIndex=0) and Pointer 20 (actionIndex=1) both touch down.
    let e1 = android.on_motion_touch(10u64, 0, zui_abi.PointerPhase.Down, zui_abi.PointF.new(10.0, 10.0), 100u64);
    let e2 = android.on_motion_touch(20u64, 1, zui_abi.PointerPhase.Down, zui_abi.PointF.new(100.0, 200.0), 110u64);
    e1 match { Option.Some(_) => {}, Option.None() => { return 1; } };
    e2 match { Option.Some(_) => {}, Option.None() => { return 2; } };
    if android.active_touch_count() != 2 { return 3; }

    // Pointer 10 lifts -> Android shifts Pointer 20's actionIndex from 1 to 0!
    let _ = android.on_motion_touch(10u64, 0, zui_abi.PointerPhase.Up, zui_abi.PointF.new(10.0, 10.0), 120u64);
    if android.active_touch_count() != 1 { return 4; }

    // Pointer 20 moves with new actionIndex=0 -> MUST still track pointerId=20 with down_pos=(100,200)!
    let mv = android.on_motion_touch(20u64, 0, zui_abi.PointerPhase.Move, zui_abi.PointF.new(130.0, 240.0), 130u64);
    mv match {
        Option.Some(ev) => { if ev.pointer_id != 20u64 { return 5; } }
        Option.None() => { return 6; }
    };
    android.find_touch_by_pointer_id(20u64) match {
        Option.Some(t) => {
            if !f64_near(t.down_pos.x, 100.0, 0.001) || !f64_near(t.pos.x, 130.0, 0.001) || t.last_action_index != 0 {
                return 7;
            }
        }
        Option.None() => { return 8; }
    };

    // GM Rule #4: Android 2.625x (420dpi) fractional physical-edge snapping -> ZERO hairline gaps!
    let a = android.snap_logical_rect(zui_abi.RectF.new(0.0, 0.0, 33.3, 19.7));
    let b = android.snap_logical_rect(zui_abi.RectF.new(33.3, 0.0, 33.3, 19.7));
    let c = android.snap_logical_rect(zui_abi.RectF.new(66.6, 0.0, 33.4, 19.7));
    if a.right() != b.x || b.right() != c.x || a.h != b.h || b.h != c.h { return 9; }
    return 0;
}

// ---- Test 10: Android Process-Kill Recovery (excludes passwords, mints fresh IDs, virtual A11y) ----

pub fn test_android_process_kill_recovery_and_virtual_a11y() -> i32 {
    var old_host = zui_wm.AndroidHost.new(8u64, 412.0, 915.0, 2.625);
    let old_root = old_host.driver.root;
    let old_surf = old_host.driver.surface;
    let old_sid = old_host.driver.mint_text_session_id(0u32);
    let old_bid = zui_abi.BindingId.new(old_root, 0u32, 1u64, 1u64);

    // 1. Password session MUST be strictly excluded from recovery snapshot!
    let pw_session = zui_host.TextSession.open(old_sid, old_bid, "TopSecret99!", 4u64, true);
    let anchor_key = zui_abi.ItemKey.new(1u64, 1u64, 42u64, 3u64);
    let pw_snap = zui_wm.capture_recovery_snapshot(pw_session^, 4u64, anchor_key, 128.5);
    if string.byte_len(pw_snap.committed_doc^) != 0 || pw_snap.excluded_password_fields != 1 {
        return 1;
    }

    // 2. Normal document snapshot serializes & deserializes cleanly across OS process kill!
    let doc_session = zui_host.TextSession.open(old_sid, old_bid, "会议记录", 7u64, false);
    let snap = zui_wm.capture_recovery_snapshot(doc_session^, 7u64, anchor_key, 128.5);
    let wire = zui_wm.encode_recovery_snapshot(snap^);
    let decoded = zui_wm.decode_recovery_snapshot(wire.as_slice()) match {
        .ok(s) => s,
        .err(_) => { return 2; }
    };
    if !bytes_equal(string.as_bytes(decoded.committed_doc^), "会议记录") { return 3; }
    if decoded.draft_rev != 7u64 || !decoded.scroll_anchor_item.eq(anchor_key) || !f64_near(decoded.scroll_anchor_offset, 128.5, 0.001) {
        return 4;
    }

    // 3. Restore onto freshly minted RootId / SurfaceId / SessionId!
    var restored = zui_wm.restore_android_after_process_kill(decoded^, 8u64, 2u64, 412.0, 915.0, 2.625, 0u32);
    if restored.host.driver.root.eq(old_root) { return 5; }
    if restored.host.driver.surface.eq(old_surf) { return 6; }
    if restored.session.session.eq(old_sid) { return 7; }
    if !bytes_equal(restored.session.committed_bytes(), "会议记录") { return 8; }
    if restored.restored_draft_rev != 7u64 || !restored.restored_scroll_item.eq(anchor_key) { return 9; }

    // 4. Virtual A11y projection & action dispatch on restored host.
    let new_bid = zui_abi.BindingId.new(restored.host.driver.root, 2u32, 1u64, 1u64);
    let btn_flags = zui_host.SemanticsFlags.default_flags();
    let btn = zui_host.SemanticsNode.new(100u64, new_bid, zui_host.SemanticsRole.Button, "保存", "", btn_flags, zui_host.act_click(), 0u64);
    restored.host.driver.a11y.push_node(btn);
    let _ = restored.host.driver.a11y.publish_snapshot();
    if restored.host.sync_virtual_a11y() != 1 { return 10; }
    restored.host.perform_virtual_a11y_action(1, zui_host.act_click()) match {
        zui_host.SemanticsActionOutcome.Accepted => {}
        _ => { return 11; }
    };
    return 0;
}
