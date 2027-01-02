// Unit tests for zui_gfx: RenderPlan content rules, WebGPU lowering, PassAuthority,
// visibility culling & order-preserving batching, Device/Surface ticket lifecycle, and WGSL reflection.

import lib as zui_gfx;
import zui_abi;
import zui_2d;

pub fn test_hud_overlay_rejects_discard_previous() -> i32 {
    // v0.6.2 §5.4 counterexample: transparent HUD over existing 3D scene MUST NOT use DiscardPrevious!
    var bad_plan = zui_gfx.RenderPlan.new();
    var desc = zui_gfx.PassDesc.new(
        1u64,
        zui_gfx.PassKind.HudOverlay,
        zui_abi.RectF.new(0.0, 0.0, 1280.0, 720.0),
        zui_abi.RectI.new(0, 0, 1280, 720)
    );
    var bad_att = zui_gfx.AttachmentAccess.preserved_hud_target(10u64, zui_gfx.PixelFormat.Rgba8UnormSrgb);
    bad_att.load_op = zui_gfx.AttachmentLoadOp.DiscardPrevious;
    bad_att.full_coverage_proven = true;
    desc.color_attachments.push(bad_att);
    let _ = bad_plan.add_pass(zui_gfx.RenderPassPlan {
        desc: desc,
        is_borrowed_host_pass: false,
        allows_transient_memory: false,
    });

    bad_plan.validate() match {
        .ok(_) => { return 1; }
        .err(e) => {
            e match {
                zui_gfx.PlanValidationError.DiscardPreviousOnPreservedScene(tid) => {
                    if tid != 10u64 { return 2; }
                }
                _ => { return 3; }
            };
        }
    };

    // Using Load on HUD overlay preserves the 3D scene background and validates cleanly.
    var good_plan = zui_gfx.RenderPlan.new();
    var gdesc = zui_gfx.PassDesc.new(
        2u64,
        zui_gfx.PassKind.HudOverlay,
        zui_abi.RectF.new(0.0, 0.0, 1280.0, 720.0),
        zui_abi.RectI.new(0, 0, 1280, 720)
    );
    gdesc.color_attachments.push(zui_gfx.AttachmentAccess.preserved_hud_target(10u64, zui_gfx.PixelFormat.Rgba8UnormSrgb));
    let _ = good_plan.add_pass(zui_gfx.RenderPassPlan {
        desc: gdesc,
        is_borrowed_host_pass: false,
        allows_transient_memory: false,
    });
    good_plan.validate() match {
        .ok(_) => {}
        .err(_) => { return 4; }
    };
    return 0;
}

pub fn test_tile_gpu_store_discard_rules() -> i32 {
    // Tile-GPU rule: MUST reject StoreOp.Discard when has_subsequent_reader == true.
    var bad_plan = zui_gfx.RenderPlan.new();
    var bdesc = zui_gfx.PassDesc.new(
        1u64,
        zui_gfx.PassKind.WorldPanel,
        zui_abi.RectF.new(0.0, 0.0, 512.0, 512.0),
        zui_abi.RectI.new(0, 0, 512, 512)
    );
    var bad_color = zui_gfx.AttachmentAccess.cleared_color_target(
        20u64, zui_gfx.PixelFormat.Rgba8UnormSrgb, zui_abi.LinearRgba.transparent(), true
    );
    bad_color.store_op = zui_gfx.AttachmentStoreOp.Discard;
    bdesc.color_attachments.push(bad_color);
    let _ = bad_plan.add_pass(zui_gfx.RenderPassPlan {
        desc: bdesc,
        is_borrowed_host_pass: false,
        allows_transient_memory: false,
    });
    bad_plan.validate() match {
        .ok(_) => { return 1; }
        .err(e) => {
            e match {
                zui_gfx.PlanValidationError.DiscardStoreWithSubsequentReader(tid) => {
                    if tid != 20u64 { return 2; }
                }
                _ => { return 3; }
            };
        }
    };

    // Allowed: transient MSAA color source (resolving to target 31, no subsequent reader)
    // paired with transient stencil (no subsequent reader).
    var good_plan = zui_gfx.RenderPlan.new();
    var gdesc = zui_gfx.PassDesc.new(
        2u64,
        zui_gfx.PassKind.MainOpaque,
        zui_abi.RectF.new(0.0, 0.0, 800.0, 600.0),
        zui_abi.RectI.new(0, 0, 800, 600)
    );
    gdesc.color_attachments.push(zui_gfx.AttachmentAccess.transient_msaa_color(
        30u64, 31u64, zui_gfx.PixelFormat.Rgba8UnormSrgb, 4u8, zui_abi.LinearRgba.transparent()
    ));
    gdesc.depth_stencil = Option.<zui_gfx.AttachmentAccess>.Some(zui_gfx.AttachmentAccess.transient_stencil(32u64));
    let _ = good_plan.add_pass(zui_gfx.RenderPassPlan {
        desc: gdesc,
        is_borrowed_host_pass: false,
        allows_transient_memory: false,
    });
    good_plan.validate() match {
        .ok(_) => {}
        .err(_) => { return 4; }
    };

    // Lowering to Vulkan marks transient tile memory allowed.
    let vk_plan = good_plan.lower_for_backend(zui_gfx.TargetBackend.Vulkan);
    if !vk_plan.passes.as_slice()[0].allows_transient_memory { return 5; }

    // Retained depth with has_subsequent_reader == true MUST reject StoreOp.Discard.
    var bad_depth_plan = zui_gfx.RenderPlan.new();
    var ddesc = zui_gfx.PassDesc.new(
        3u64,
        zui_gfx.PassKind.MainOpaque,
        zui_abi.RectF.new(0.0, 0.0, 800.0, 600.0),
        zui_abi.RectI.new(0, 0, 800, 600)
    );
    ddesc.color_attachments.push(zui_gfx.AttachmentAccess.cleared_color_target(
        40u64, zui_gfx.PixelFormat.Rgba8UnormSrgb, zui_abi.LinearRgba.transparent(), true
    ));
    var depth_att = zui_gfx.AttachmentAccess.retained_depth(41u64, zui_gfx.PixelFormat.Depth32Float);
    depth_att.store_op = zui_gfx.AttachmentStoreOp.Discard;
    ddesc.depth_stencil = Option.<zui_gfx.AttachmentAccess>.Some(depth_att);
    let _ = bad_depth_plan.add_pass(zui_gfx.RenderPassPlan {
        desc: ddesc,
        is_borrowed_host_pass: false,
        allows_transient_memory: false,
    });
    bad_depth_plan.validate() match {
        .ok(_) => { return 6; }
        .err(e) => {
            e match {
                zui_gfx.PlanValidationError.DiscardStoreWithSubsequentReader(tid) => {
                    if tid != 41u64 { return 7; }
                }
                _ => { return 8; }
            };
        }
    };
    return 0;
}

pub fn test_webgpu_lowering_maps_discard_previous_to_clear() -> i32 {
    var plan = zui_gfx.RenderPlan.new();
    var desc = zui_gfx.PassDesc.new(
        1u64,
        zui_gfx.PassKind.MainOpaque,
        zui_abi.RectF.new(0.0, 0.0, 640.0, 480.0),
        zui_abi.RectI.new(0, 0, 640, 480)
    );
    desc.color_attachments.push(zui_gfx.AttachmentAccess.full_coverage_overwrite_target(
        50u64, zui_gfx.PixelFormat.Bgra8UnormSrgb, true
    ));
    let _ = plan.add_pass(zui_gfx.RenderPassPlan {
        desc: desc,
        is_borrowed_host_pass: false,
        allows_transient_memory: false,
    });
    plan.validate() match {
        .ok(_) => {}
        .err(_) => { return 1; }
    };

    // Vulkan preserves DiscardPrevious; WebGPU lowers DiscardPrevious -> Clear legally.
    let vk = plan.lower_for_backend(zui_gfx.TargetBackend.Vulkan);
    let vk_load = vk.passes.as_slice()[0].desc.color_attachments.as_slice()[0].load_op;
    if !zui_gfx.load_op_eq(vk_load, zui_gfx.AttachmentLoadOp.DiscardPrevious) { return 2; }

    let wgpu = plan.lower_for_backend(zui_gfx.TargetBackend.WebGpu);
    let wgpu_load = wgpu.passes.as_slice()[0].desc.color_attachments.as_slice()[0].load_op;
    if !zui_gfx.load_op_eq(wgpu_load, zui_gfx.AttachmentLoadOp.Clear) { return 3; }
    wgpu.validate() match {
        .ok(_) => {}
        .err(_) => { return 4; }
    };
    return 0;
}

pub fn test_pass_authority_borrowed_vs_prepass_vs_full_graph() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);
    let surf = zui_abi.SurfaceId.new(1u64, 1u64);
    let dev = zui_abi.DeviceId.new(1u64, 1u64);
    let vp = zui_abi.RectF.new(0.0, 0.0, 800.0, 600.0);

    var dl = zui_2d.DrawList.new();
    let white = zui_abi.LinearRgba.from_straight(1.0f32, 1.0f32, 1.0f32, 1.0f32);
    dl.fill_rect(zui_abi.RectF.new(10.0, 10.0, 100.0, 40.0), zui_abi.CornerRadiiF.zero(), white);

    var dirty_uploads: Vec<zui_gfx.PendingAtlasUpload> = Vec.new();
    dirty_uploads.push(zui_gfx.PendingAtlasUpload {
        page_id: 9u64,
        page_gen: 1u64,
        x: 0,
        y: 0,
        w: 64,
        h: 64,
        format: zui_gfx.PixelFormat.R8Unorm,
        stride: 64,
        byte_len: 4096,
    });
    let no_uploads: Vec<zui_gfx.PendingAtlasUpload> = Vec.new();

    // 1. BorrowedPass with dirty atlas -> MUST refuse and return NeedsUpload (0 passes emitted).
    let borrowed_opts = zui_gfx.PrepareOptions.borrowed_hud(root, surf, dev, vp, 1.0);
    let f_dirty = zui_gfx.prepare_frame(dl^, dirty_uploads.as_slice(), borrowed_opts);
    if !zui_gfx.prepared_status_eq(f_dirty.status, zui_gfx.PreparedStatus.NeedsUpload) { return 1; }
    if f_dirty.passes.pass_count() != 0 { return 2; }

    // 2. BorrowedPass with clean atlas & flat draw list -> Ready with 1 borrowed host pass.
    let f_clean = zui_gfx.prepare_frame(dl^, no_uploads.as_slice(), borrowed_opts);
    if !zui_gfx.prepared_status_eq(f_clean.status, zui_gfx.PreparedStatus.Ready) { return 3; }
    if f_clean.passes.pass_count() != 1 { return 4; }
    if !f_clean.passes.passes.as_slice()[0].is_borrowed_host_pass { return 5; }
    f_clean.passes.validate() match {
        .ok(_) => {}
        .err(_) => { return 6; }
    };

    // 3. FullFrameGraph with dirty atlas + opacity isolation group -> emits AtlasUpload + Isolation + Main + deps!
    var dl_iso = zui_2d.DrawList.new();
    dl_iso.push_opacity_group(zui_abi.RectF.new(0.0, 0.0, 200.0, 200.0), 0.5f32);
    dl_iso.fill_rect(zui_abi.RectF.new(10.0, 10.0, 80.0, 80.0), zui_abi.CornerRadiiF.zero(), white);
    dl_iso.pop_opacity_group();

    // BorrowedPass cannot handle opacity isolation without prepass -> NeedsPrepass!
    let f_iso_borrowed = zui_gfx.prepare_frame(dl_iso^, no_uploads.as_slice(), borrowed_opts);
    if !zui_gfx.prepared_status_eq(f_iso_borrowed.status, zui_gfx.PreparedStatus.NeedsPrepass) { return 7; }

    let full_opts = zui_gfx.PrepareOptions.standalone_window(root, surf, dev, vp, 1.0);
    let f_full = zui_gfx.prepare_frame(dl_iso^, dirty_uploads.as_slice(), full_opts);
    if !zui_gfx.prepared_status_eq(f_full.status, zui_gfx.PreparedStatus.Ready) { return 8; }
    // Expect 3 passes: AtlasUpload (0), OffscreenIsolation (1), MainOpaque (2), with 3 dependency edges!
    if f_full.passes.pass_count() != 3 { return 9; }
    if f_full.passes.dependency_count() != 3 { return 10; }
    f_full.passes.validate() match {
        .ok(_) => {}
        .err(_) => { return 11; }
    };
    return 0;
}

pub fn test_visibility_culling_and_order_preserving_batching() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);
    let surf = zui_abi.SurfaceId.new(1u64, 1u64);
    let dev = zui_abi.DeviceId.new(1u64, 1u64);
    let vp = zui_abi.RectF.new(0.0, 0.0, 200.0, 200.0);

    let opaque_red = zui_abi.LinearRgba.from_straight(1.0f32, 0.0f32, 0.0f32, 1.0f32);
    let opaque_blue = zui_abi.LinearRgba.from_straight(0.0f32, 0.0f32, 1.0f32, 1.0f32);
    let trans_white = zui_abi.LinearRgba.from_straight(1.0f32, 1.0f32, 1.0f32, 0.5f32);

    var dl = zui_2d.DrawList.new();
    // 2 visible consecutive opaque sharp rects -> merge into 1 RectFill batch (instance_count == 2).
    dl.fill_rect(zui_abi.RectF.new(10.0, 10.0, 20.0, 20.0), zui_abi.CornerRadiiF.zero(), opaque_red);
    dl.fill_rect(zui_abi.RectF.new(40.0, 10.0, 20.0, 20.0), zui_abi.CornerRadiiF.zero(), opaque_blue);
    // 1 completely off-viewport rect -> MUST be culled!
    dl.fill_rect(zui_abi.RectF.new(500.0, 500.0, 20.0, 20.0), zui_abi.CornerRadiiF.zero(), opaque_red);
    // Opacity isolation group breaks batching and emits CompositeGroup barrier!
    dl.push_opacity_group(zui_abi.RectF.new(10.0, 50.0, 60.0, 60.0), 0.5f32);
    dl.fill_rect(zui_abi.RectF.new(10.0, 50.0, 40.0, 40.0), zui_abi.CornerRadiiF.zero(), opaque_red);
    dl.pop_opacity_group();
    // Translucent rect after isolation group -> separate batch (cannot merge across isolation or blend mode).
    dl.fill_rect(zui_abi.RectF.new(15.0, 55.0, 30.0, 30.0), zui_abi.CornerRadiiF.zero(), trans_white);

    let no_uploads: Vec<zui_gfx.PendingAtlasUpload> = Vec.new();
    let opts = zui_gfx.PrepareOptions.standalone_window(root, surf, dev, vp, 1.0);
    let frame = zui_gfx.prepare_frame(dl^, no_uploads.as_slice(), opts);

    if frame.culled_ops != 1 { return 1; }
    if frame.total_draw_ops != 5 { return 2; }
    // Expected batches:
    // [0] RectFill (2 merged opaque rects)
    // [1] RectFill (1 rect inside isolation_depth=1)
    // [2] CompositeGroup (isolation barrier)
    // [3] RectFill (1 translucent rect after isolation)
    let bs = frame.batches.as_slice();
    if bs.len() != 4 { return 3; }
    if bs[0].instance_count != 2 { return 4; }
    if bs[1].isolation_depth != 1 { return 5; }
    if !zui_gfx.batch_kind_eq(bs[2].kind, zui_gfx.BatchKind.CompositeGroup) { return 6; }
    if bs[3].is_opaque { return 7; }
    return 0;
}

pub fn test_detach_surface_and_device_lost_ticket_lifecycle() -> i32 {
    let dev = zui_abi.DeviceId.new(1u64, 1u64);
    let root = zui_abi.RootId.new(1u64, 1u64);
    let s1 = zui_abi.SurfaceId.new(10u64, 1u64);
    let s2 = zui_abi.SurfaceId.new(20u64, 1u64);

    var state = zui_gfx.DeviceState.new(dev);
    state.attach_surface(s1);
    state.attach_surface(s2);

    let _ = state.acquire_lease(zui_gfx.ResourceKind.TextureAtlas);
    let _ = state.acquire_lease(zui_gfx.ResourceKind.Pipeline);
    if state.active_lease_count() != 2 { return 1; }

    // Create 2 tickets on s1 (one submitted, one pending) and 1 submitted ticket on s2.
    let t1_sub = state.begin_frame_ticket(root, s1, 1u64, zui_abi.OutputSeq { seq: 1u64 }) match {
        Option.Some(t) => { t.ticket_id }
        Option.None() => { return 2; }
    };
    let t1_pend = state.begin_frame_ticket(root, s1, 1u64, zui_abi.OutputSeq { seq: 2u64 }) match {
        Option.Some(t) => { t.ticket_id }
        Option.None() => { return 3; }
    };
    let t2_sub = state.begin_frame_ticket(root, s2, 1u64, zui_abi.OutputSeq { seq: 1u64 }) match {
        Option.Some(t) => { t.ticket_id }
        Option.None() => { return 4; }
    };
    if !state.submit_ticket(t1_sub) { return 5; }
    if !state.submit_ticket(t2_sub) { return 6; }

    // Detach s1: discards s1's Pending ticket, revokes s1 acquisition, keeps s2 alive!
    let discarded = state.detach_surface(s1);
    if discarded != 1 { return 7; }
    if state.is_surface_attached(s1) { return 8; }
    if !state.is_surface_attached(s2) { return 9; }

    // New frame on detached s1 MUST fail.
    state.begin_frame_ticket(root, s1, 2u64, zui_abi.OutputSeq { seq: 3u64 }) match {
        Option.None() => {}
        Option.Some(_) => { return 10; }
    };
    // Late receipt for already-submitted t1_sub retires work but returns false (no new hits!).
    if state.complete_ticket(t1_sub) { return 11; }
    state.get_ticket(t1_sub) match {
        Option.Some(t) => {
            if !t.is_late_receipt { return 12; }
        }
        Option.None() => { return 13; }
    };
    // t1_pend must be Discarded.
    state.get_ticket(t1_pend) match {
        Option.Some(t) => {
            if !zui_gfx.ticket_state_eq(t.state, zui_gfx.TicketState.Discarded) { return 14; }
        }
        Option.None() => { return 15; }
    };
    // s2 is still alive and can begin a new pending ticket!
    let t2_pend = state.begin_frame_ticket(root, s2, 2u64, zui_abi.OutputSeq { seq: 2u64 }) match {
        Option.Some(t) => { t.ticket_id }
        Option.None() => { return 16; }
    };

    // Device lost: immediately invalidates all 2 leases AND moves t2_sub + t2_pend to DeviceLost
    // WITHOUT waiting for GPU fences!
    let retired = state.on_device_lost(dev);
    if retired != 4 { return 17; }
    if state.alive { return 18; }
    if state.active_lease_count() != 0 { return 19; }
    if state.count_tickets_in_state(zui_gfx.TicketState.DeviceLost) != 2 { return 20; }
    state.get_ticket(t2_pend) match {
        Option.Some(t) => {
            if !zui_gfx.ticket_state_eq(t.state, zui_gfx.TicketState.DeviceLost) { return 21; }
        }
        Option.None() => { return 22; }
    };
    return 0;
}

pub fn test_pipeline_key_and_wgsl_manifest_rejects_swapped_fields() -> i32 {
    // 1. PipelineKey compares and hashes only pipeline-affecting state.
    let k1 = zui_gfx.PipelineKey {
        shader: zui_gfx.ShaderEntry.RectSdf,
        vertex_layout: zui_gfx.VertexLayoutKind.RectInstanceV1,
        color_format: zui_gfx.PixelFormat.Bgra8UnormSrgb,
        depth_stencil_format: Option.<zui_gfx.PixelFormat>.None(),
        blend: zui_gfx.BlendMode.PremulSourceOver,
        sample_count: 1u8,
    };
    let k2 = zui_gfx.PipelineKey {
        shader: zui_gfx.ShaderEntry.RectSdf,
        vertex_layout: zui_gfx.VertexLayoutKind.RectInstanceV1,
        color_format: zui_gfx.PixelFormat.Bgra8UnormSrgb,
        depth_stencil_format: Option.<zui_gfx.PixelFormat>.None(),
        blend: zui_gfx.BlendMode.PremulSourceOver,
        sample_count: 1u8,
    };
    let k3 = zui_gfx.PipelineKey {
        shader: zui_gfx.ShaderEntry.GlyphQuad,
        vertex_layout: zui_gfx.VertexLayoutKind.GlyphInstanceV1,
        color_format: zui_gfx.PixelFormat.Bgra8UnormSrgb,
        depth_stencil_format: Option.<zui_gfx.PixelFormat>.None(),
        blend: zui_gfx.BlendMode.PremulSourceOver,
        sample_count: 4u8,
    };
    if !k1.eq(k2) || k1.hash_u64() != k2.hash_u64() { return 1; }
    if k1.eq(k3) { return 2; }

    // 2. All four built-in WGSL shader manifests validate cleanly against themselves.
    let m_rect = zui_gfx.manifest_rect_sdf();
    let m_glyph = zui_gfx.manifest_glyph_quad();
    let m_img = zui_gfx.manifest_image_quad();
    let m_comp = zui_gfx.manifest_composite_group();
    zui_gfx.verify_manifest_compatibility(m_rect^, m_rect^) match { .ok(_) => {} .err(_) => { return 3; } };
    zui_gfx.verify_manifest_compatibility(m_glyph^, m_glyph^) match { .ok(_) => {} .err(_) => { return 4; } };
    zui_gfx.verify_manifest_compatibility(m_img^, m_img^) match { .ok(_) => {} .err(_) => { return 5; } };
    zui_gfx.verify_manifest_compatibility(m_comp^, m_comp^) match { .ok(_) => {} .err(_) => { return 6; } };

    // 3. v0.6.2 §5.4 counterexample: swapping two SAME-TYPE Vec4F fields (`bounds` <-> `radii`)
    // preserves total stride (64) and field types, yet MUST be rejected by semantic name check!
    var swapped_fields: Vec<zui_gfx.ShaderBindingField> = Vec.new();
    swapped_fields.push(zui_gfx.ShaderBindingField.new(0u32, 0u32, "radii", zui_gfx.WgslFieldType.Vec4F, 0u32, 16u32, 16u32));
    swapped_fields.push(zui_gfx.ShaderBindingField.new(0u32, 1u32, "bounds", zui_gfx.WgslFieldType.Vec4F, 16u32, 16u32, 16u32));
    swapped_fields.push(zui_gfx.ShaderBindingField.new(0u32, 2u32, "color", zui_gfx.WgslFieldType.Vec4F, 32u32, 16u32, 16u32));
    swapped_fields.push(zui_gfx.ShaderBindingField.new(0u32, 3u32, "stroke_width", zui_gfx.WgslFieldType.F32, 48u32, 4u32, 4u32));
    swapped_fields.push(zui_gfx.ShaderBindingField.new(0u32, 4u32, "flags", zui_gfx.WgslFieldType.U32, 52u32, 4u32, 4u32));
    let swapped = zui_gfx.ShaderManifest {
        entry: zui_gfx.ShaderEntry.RectSdf,
        stride: 64u32,
        struct_align: 16u32,
        fields: swapped_fields,
    };
    zui_gfx.verify_manifest_compatibility(m_rect^, swapped^) match {
        .ok(_) => { return 7; }
        .err(e) => {
            e match {
                zui_gfx.ManifestMismatch.FieldSemanticMismatch(idx) => {
                    if idx != 0 { return 8; }
                }
                _ => { return 9; }
            };
        }
    };
    return 0;
}

pub fn test_prepass_incomplete_and_validation_edge_cases() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);
    let surf = zui_abi.SurfaceId.new(1u64, 1u64);
    let dev = zui_abi.DeviceId.new(1u64, 1u64);
    let vp = zui_abi.RectF.new(0.0, 0.0, 640.0, 480.0);

    var dl = zui_2d.DrawList.new();
    let white = zui_abi.LinearRgba.from_straight(1.0f32, 1.0f32, 1.0f32, 1.0f32);
    dl.fill_rect(zui_abi.RectF.new(0.0, 0.0, 100.0, 40.0), zui_abi.CornerRadiiF.zero(), white);

    var uploads: Vec<zui_gfx.PendingAtlasUpload> = Vec.new();
    uploads.push(zui_gfx.PendingAtlasUpload {
        page_id: 7u64,
        page_gen: 1u64,
        x: 0,
        y: 0,
        w: 32,
        h: 32,
        format: zui_gfx.PixelFormat.R8Unorm,
        stride: 32,
        byte_len: 1024,
    });

    // 1. PrepassAllowed splits atlas upload prepass before host-preserved HUD pass + marks IncompleteContent when critical content missing.
    var pre_opts = zui_gfx.PrepareOptions.borrowed_hud(root, surf, dev, vp, 1.0);
    pre_opts.authority = zui_abi.PassAuthority.PrepassAllowed;
    pre_opts.incomplete_critical_content = true;
    let f_pre = zui_gfx.prepare_frame(dl^, uploads.as_slice(), pre_opts);
    if !zui_gfx.prepared_status_eq(f_pre.status, zui_gfx.PreparedStatus.IncompleteContent) { return 1; }
    if !f_pre.incomplete_critical_content { return 2; }
    if f_pre.passes.pass_count() != 2 || f_pre.passes.dependency_count() != 1 { return 3; }
    f_pre.passes.validate() match { .ok(_) => {} .err(_) => { return 4; } };

    // 2. Non-color-renderable target format -> TargetIncompatible.
    var bad_fmt_opts = zui_gfx.PrepareOptions.standalone_window(root, surf, dev, vp, 1.0);
    bad_fmt_opts.target_format = zui_gfx.PixelFormat.Stencil8;
    let no_uploads: Vec<zui_gfx.PendingAtlasUpload> = Vec.new();
    let f_bad = zui_gfx.prepare_frame(dl^, no_uploads.as_slice(), bad_fmt_opts);
    if !zui_gfx.prepared_status_eq(f_bad.status, zui_gfx.PreparedStatus.TargetIncompatible) { return 5; }

    // 3. Borrowed host pass attempting Clear MUST be rejected.
    var bad_borrow = zui_gfx.RenderPlan.new();
    var bdesc = zui_gfx.PassDesc.new(1u64, zui_gfx.PassKind.HudOverlay, vp, zui_abi.RectI.new(0, 0, 640, 480));
    bdesc.color_attachments.push(zui_gfx.AttachmentAccess.cleared_color_target(
        1u64, zui_gfx.PixelFormat.Rgba8UnormSrgb, zui_abi.LinearRgba.transparent(), true
    ));
    let _ = bad_borrow.add_pass(zui_gfx.RenderPassPlan {
        desc: bdesc,
        is_borrowed_host_pass: true,
        allows_transient_memory: false,
    });
    bad_borrow.validate() match {
        .ok(_) => { return 6; }
        .err(e) => {
            e match {
                zui_gfx.PlanValidationError.BorrowedPassMutatesAttachmentOps(_) => {}
                _ => { return 7; }
            };
        }
    };

    // 4. DiscardPrevious without full_coverage_proven MUST be rejected.
    var unproved = zui_gfx.RenderPlan.new();
    var udesc = zui_gfx.PassDesc.new(2u64, zui_gfx.PassKind.MainOpaque, vp, zui_abi.RectI.new(0, 0, 640, 480));
    var uatt = zui_gfx.AttachmentAccess.full_coverage_overwrite_target(2u64, zui_gfx.PixelFormat.Rgba8UnormSrgb, true);
    uatt.full_coverage_proven = false;
    udesc.color_attachments.push(uatt);
    let _ = unproved.add_pass(zui_gfx.RenderPassPlan {
        desc: udesc,
        is_borrowed_host_pass: false,
        allows_transient_memory: false,
    });
    unproved.validate() match {
        .ok(_) => { return 8; }
        .err(e) => {
            e match {
                zui_gfx.PlanValidationError.DiscardPreviousWithoutCoverageProof(_) => {}
                _ => { return 9; }
            };
        }
    };
    return 0;
}

pub fn test_render_plan_generation_and_ticket_enforcement() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);
    let dev1 = zui_abi.DeviceId.new(1u64, 1u64);
    let dev_other = zui_abi.DeviceId.new(1u64, 2u64);
    let s1 = zui_abi.SurfaceId.new(10u64, 1u64);
    let s2 = zui_abi.SurfaceId.new(10u64, 2u64);
    let vp = zui_abi.RectF.new(0.0, 0.0, 800.0, 600.0);

    var dl = zui_2d.DrawList.new();
    let white = zui_abi.LinearRgba.from_straight(1.0f32, 1.0f32, 1.0f32, 1.0f32);
    dl.fill_rect(zui_abi.RectF.new(10.0, 10.0, 100.0, 40.0), zui_abi.CornerRadiiF.zero(), white);
    let no_uploads: Vec<zui_gfx.PendingAtlasUpload> = Vec.new();

    // 1. PrepareOptions.*_with_env propagates env_rev and target IDs into RenderPlan and lowered plans.
    let opts1 = zui_gfx.PrepareOptions.standalone_window_with_env(root, s1, dev1, 2u64, vp, 1.0);
    let f1 = zui_gfx.prepare_frame(dl^, no_uploads.as_slice(), opts1);
    if f1.passes.env_rev != 2u64 || !f1.passes.surface.eq(s1) || !f1.passes.device.eq(dev1) { return 1; }
    let lowered1 = f1.passes.lower_for_backend(zui_gfx.TargetBackend.D3D12);
    if lowered1.env_rev != 2u64 || !lowered1.surface.eq(s1) || !lowered1.device.eq(dev1) { return 2; }

    var state = zui_gfx.DeviceState.new(dev1);
    state.attach_surface(s1);

    // 2. Live plan on attached S1 validates and mints + submits FrameTicket.
    let t1 = state.begin_plan_ticket(f1.passes^, 2u64) match {
        .ok(t) => { t.ticket_id }
        .err(_) => { return 3; }
    };
    if !state.submit_ticket(t1) { return 4; }

    // Create a second pending (unsubmitted) ticket on S1 to prove detach discards pending work.
    let t1_pending = state.begin_plan_ticket(f1.passes^, 2u64) match {
        .ok(t) => { t.ticket_id }
        .err(_) => { return 5; }
    };

    // 3. Detach S1 and attach S2 (gen + 1).
    let discarded = state.detach_surface(s1);
    if discarded != 1 { return 6; }
    state.attach_surface(s2);

    // Pending ticket on S1 must be Discarded and cannot submit.
    if state.submit_ticket(t1_pending) { return 7; }
    state.get_ticket(t1_pending) match {
        Option.Some(t) => {
            if !zui_gfx.ticket_state_eq(t.state, zui_gfx.TicketState.Discarded) { return 8; }
        }
        Option.None() => { return 9; }
    };

    // 4. Stale F1 (prepared for detached S1) MUST be rejected by validate_render_plan & begin_plan_ticket!
    state.validate_render_plan(f1.passes^, 2u64) match {
        .ok(_) => { return 10; }
        .err(e) => {
            e match {
                zui_gfx.PlanValidationError.SurfaceDetached => {}
                _ => { return 11; }
            };
        }
    };
    state.begin_plan_ticket(f1.passes^, 2u64) match {
        .ok(_) => { return 12; }
        .err(e) => {
            e match {
                zui_gfx.PlanValidationError.SurfaceDetached => {}
                _ => { return 13; }
            };
        }
    };

    // 5. Already-submitted t1 retires cleanly via complete_ticket -> false (late receipt, never publishes hits!).
    if state.complete_ticket(t1) { return 14; }
    state.get_ticket(t1) match {
        Option.Some(t) => {
            if !zui_gfx.ticket_state_eq(t.state, zui_gfx.TicketState.Completed) || !t.is_late_receipt {
                return 15;
            }
        }
        Option.None() => { return 16; }
    };

    // 6. Stale env_rev (< min_env_rev) on live S2 MUST be rejected with StaleEnvRev.
    let opts_stale_env = zui_gfx.PrepareOptions.borrowed_hud_with_env(root, s2, dev1, 2u64, vp, 1.0);
    let f_stale_env = zui_gfx.prepare_frame(dl^, no_uploads.as_slice(), opts_stale_env);
    state.begin_plan_ticket(f_stale_env.passes^, 3u64) match {
        .ok(_) => { return 17; }
        .err(e) => {
            e match {
                zui_gfx.PlanValidationError.StaleEnvRev => {}
                _ => { return 18; }
            };
        }
    };

    // 7. Mismatched DeviceId MUST be rejected with DeviceMismatch.
    let opts_wrong_dev = zui_gfx.PrepareOptions.standalone_window_with_env(root, s2, dev_other, 3u64, vp, 1.0);
    let f_wrong_dev = zui_gfx.prepare_frame(dl^, no_uploads.as_slice(), opts_wrong_dev);
    state.validate_render_plan(f_wrong_dev.passes^, 3u64) match {
        .ok(_) => { return 19; }
        .err(e) => {
            e match {
                zui_gfx.PlanValidationError.DeviceMismatch => {}
                _ => { return 20; }
            };
        }
    };

    // 8. After on_device_lost, even a plan matching dev1 + s2 MUST be rejected with DeviceLost.
    let opts2 = zui_gfx.PrepareOptions.standalone_window_with_env(root, s2, dev1, 3u64, vp, 1.0);
    let f2 = zui_gfx.prepare_frame(dl^, no_uploads.as_slice(), opts2);
    let _ = state.on_device_lost(dev1);
    state.begin_plan_ticket(f2.passes^, 3u64) match {
        .ok(_) => { return 21; }
        .err(e) => {
            e match {
                zui_gfx.PlanValidationError.DeviceLost => {}
                _ => { return 22; }
            };
        }
    };
    return 0;
}

pub fn test_bounded_ticket_reclamation_512_frames_and_generation_safety() -> i32 {
    let dev = zui_abi.DeviceId.new(7u64, 1u64);
    let root = zui_abi.RootId.new(1u64, 1u64);
    let surf = zui_abi.SurfaceId.new(42u64, 1u64);

    var state = zui_gfx.DeviceState.new(dev);
    state.attach_surface(surf);

    var ticket_1: u64 = 0u64;
    var ticket_512: u64 = 0u64;
    var seq: u64 = 1u64;
    while seq <= 512u64 {
        let t = state.begin_frame_ticket(root, surf, 1u64, zui_abi.OutputSeq { seq: seq }) match {
            Option.Some(tk) => { tk }
            Option.None() => { return 1; }
        };
        if seq == 1u64 { ticket_1 = t.ticket_id; }
        if seq == 512u64 { ticket_512 = t.ticket_id; }
        if !state.submit_ticket(t.ticket_id) { return 2; }
        if state.in_flight_count() != 1 || state.active_slot_count() != 1 { return 3; }
        if !state.complete_ticket(t.ticket_id) { return 4; }
        seq += 1u64;
    }

    // All 512 sequential frames reclaimed immediately: zero active slots, bounded table & ring!
    if state.in_flight_count() != 0 { return 5; }
    if state.active_slot_count() != 0 { return 6; }
    if state.ticket_table_len() > 4 || state.ticket_table_len() < 1 { return 7; }
    if state.recent_completed_tickets.len() > 16 { return 8; }
    if state.recent_retired.len() > 16 { return 9; }
    if state.total_completed_tickets != 512u64 { return 10; }

    // Duplicate completion of ticket #1 (evicted) and ticket #512 (recent) MUST return false!
    if state.complete_ticket(ticket_1) { return 11; }
    if state.complete_ticket(ticket_512) { return 12; }
    if state.total_completed_tickets != 512u64 { return 13; }

    // Start frame #513 (reusing slot 0 with a fresh slot_gen) and fire stale late completion
    // with ticket #1 -> MUST return false and leave frame #513 completely intact!
    let t513 = state.begin_frame_ticket(root, surf, 1u64, zui_abi.OutputSeq { seq: 513u64 }) match {
        Option.Some(tk) => { tk }
        Option.None() => { return 14; }
    };
    if t513.ticket_id == ticket_1 || t513.slot_gen <= 512u64 { return 15; }
    if !state.submit_ticket(t513.ticket_id) { return 16; }
    if state.complete_ticket(ticket_1) { return 17; }
    if state.in_flight_count() != 1 || state.active_slot_count() != 1 { return 18; }
    if !state.complete_ticket(t513.ticket_id) { return 19; }
    if state.in_flight_count() != 0 || state.active_slot_count() != 0 { return 20; }
    if state.total_completed_tickets != 513u64 { return 21; }

    // Repeated detach: Pending tickets reclaim immediately, while Submitted tickets retain bounded
    // GPU ownership (DetachedPendingComplete) until complete_ticket() retires them as false!
    var d_iter: u64 = 1u64;
    while d_iter <= 32u64 {
        let s_tmp = zui_abi.SurfaceId.new(100u64, d_iter);
        state.attach_surface(s_tmp);
        let td_pend = state.begin_frame_ticket(root, s_tmp, 1u64, zui_abi.OutputSeq { seq: 550u64 + d_iter }) match {
            Option.Some(tk) => { tk.ticket_id }
            Option.None() => { return 22; }
        };
        let _ = td_pend;
        let td = state.begin_frame_ticket(root, s_tmp, 1u64, zui_abi.OutputSeq { seq: 600u64 + d_iter }) match {
            Option.Some(tk) => { tk.ticket_id }
            Option.None() => { return 22; }
        };
        if !state.submit_ticket(td) { return 23; }
        let disc = state.detach_surface(s_tmp);
        if disc != 1 { return 24; }
        if state.active_slot_count() != 1 || state.pending_retire_count() != 1 || state.in_flight_count() != 1 {
            return 24;
        }
        if state.complete_ticket(td) { return 24; }
        if state.active_slot_count() != 0 || state.pending_retire_count() != 0 || state.in_flight_count() != 0 {
            return 24;
        }
        d_iter += 1u64;
    }
    if state.ticket_table_len() > 4 { return 25; }

    // Bounded capacity cap: fill all max_ticket_slots() (64); 65th fails gracefully, completing 1 frees slot!
    let cap = zui_gfx.max_ticket_slots();
    var first_cap_tid: u64 = 0u64;
    var k: i64 = 0;
    while k < cap {
        let tk = state.begin_frame_ticket(root, surf, 1u64, zui_abi.OutputSeq { seq: u64(700 + k) }) match {
            Option.Some(t) => { t.ticket_id }
            Option.None() => { return 26; }
        };
        if !state.submit_ticket(tk) { return 27; }
        if k == 0 { first_cap_tid = tk; }
        k += 1;
    }
    if state.active_slot_count() != cap || state.ticket_table_len() != cap { return 28; }
    state.begin_frame_ticket(root, surf, 1u64, zui_abi.OutputSeq { seq: 999u64 }) match {
        Option.None() => {}
        Option.Some(_) => { return 29; }
    };
    if !state.complete_ticket(first_cap_tid) { return 30; }
    state.begin_frame_ticket(root, surf, 1u64, zui_abi.OutputSeq { seq: 1000u64 }) match {
        Option.Some(_) => {}
        Option.None() => { return 31; }
    };
    if state.ticket_table_len() != cap { return 32; }
    return 0;
}

pub fn test_r6_detached_17_submitted_frames_bounded_ownership_and_backpressure() -> i32 {
    let dev = zui_abi.DeviceId.new(9u64, 1u64);
    let root = zui_abi.RootId.new(1u64, 1u64);
    let s1 = zui_abi.SurfaceId.new(11u64, 1u64);
    let s2 = zui_abi.SurfaceId.new(22u64, 1u64);
    let s3 = zui_abi.SurfaceId.new(33u64, 1u64);

    var state = zui_gfx.DeviceState.new(dev);
    state.attach_surface(s1);

    // 1. GPT-6 Round-5 exact counterexample: submit 17 frames on s1 with none completed yet.
    var tids_17: Vec<u64> = Vec.new();
    var i: i64 = 0;
    while i < 17 {
        let tk = state.begin_frame_ticket(root, s1, 1u64, zui_abi.OutputSeq { seq: u64(i + 1) }) match {
            Option.Some(t) => { t.ticket_id }
            Option.None() => { return 1; }
        };
        if !state.submit_ticket(tk) { return 2; }
        tids_17.push(tk);
        i += 1;
    }
    if state.active_slot_count() != 17 || state.in_flight_count() != 17 || state.pending_retire_count() != 0 {
        return 3;
    }

    // Detach s1 while all 17 submitted frames are still in-flight on GPU.
    // All 17 must transition to DetachedPendingComplete and retain their bounded slots!
    let discarded = state.detach_surface(s1);
    if discarded != 0 { return 4; }
    if state.active_slot_count() != 17 || state.in_flight_count() != 17 || state.pending_retire_count() != 17 {
        return 5;
    }
    if state.count_tickets_in_state(zui_gfx.TicketState.Submitted) != 0 { return 6; }
    if state.count_tickets_in_state(zui_gfx.TicketState.DetachedPendingComplete) != 17 { return 7; }

    // Complete all 17 tickets one by one: ALL 17 must return false (never published),
    // total_completed_tickets MUST increase by 17 (NOT 16!), and retired_late_frames == 17!
    let ts17 = tids_17.as_slice();
    var c: i64 = 0;
    while c < 17 {
        if state.complete_ticket(ts17[c]) { return 8; }
        c += 1;
    }
    if state.total_completed_tickets != 17u64 { return 9; }
    if state.retired_late_frames != 17u64 { return 10; }
    if state.active_slot_count() != 0 || state.in_flight_count() != 0 || state.pending_retire_count() != 0 {
        return 11;
    }
    // 16-entry diagnostic rings stay strictly bounded and freely overwrite older entries.
    if state.recent_completed_tickets.len() != 16 || state.recent_retired.len() != 16 { return 12; }

    // 2. Duplicate replay of ticket #1 (evicted from 16-entry diagnostic ring) and ticket #17 (in ring)
    //    MUST return false and MUST NOT increment total_completed_tickets or retired_late_frames again!
    if state.complete_ticket(ts17[0]) { return 13; }
    if state.complete_ticket(ts17[16]) { return 14; }
    if state.total_completed_tickets != 17u64 || state.retired_late_frames != 17u64 { return 15; }

    // 3. Re-attaching the same SurfaceId while a detached ticket is pending MUST still retire it as false.
    state.attach_surface(s1);
    let t_reattach = state.begin_frame_ticket(root, s1, 2u64, zui_abi.OutputSeq { seq: 100u64 }) match {
        Option.Some(t) => { t.ticket_id }
        Option.None() => { return 16; }
    };
    if !state.submit_ticket(t_reattach) { return 17; }
    let _ = state.detach_surface(s1);
    state.attach_surface(s1);
    if state.complete_ticket(t_reattach) { return 18; }
    if state.total_completed_tickets != 18u64 || state.retired_late_frames != 18u64 { return 19; }
    if state.active_slot_count() != 0 || state.in_flight_count() != 0 { return 20; }

    // 4. Bounded backpressure when 64 uncompleted detached/submitted slots are exhausted:
    //    40 detached-pending slots on s2 + 24 live submitted slots on s3 = 64 (full capacity).
    state.attach_surface(s2);
    var first_s2_tid: u64 = 0u64;
    var j: i64 = 0;
    while j < 40 {
        let tk = state.begin_frame_ticket(root, s2, 3u64, zui_abi.OutputSeq { seq: u64(200 + j) }) match {
            Option.Some(t) => { t.ticket_id }
            Option.None() => { return 21; }
        };
        if !state.submit_ticket(tk) { return 22; }
        if j == 0 { first_s2_tid = tk; }
        j += 1;
    }
    if state.detach_surface(s2) != 0 { return 23; }
    if state.pending_retire_count() != 40 || state.active_slot_count() != 40 { return 24; }

    state.attach_surface(s3);
    var m: i64 = 0;
    while m < 24 {
        let tk = state.begin_frame_ticket(root, s3, 3u64, zui_abi.OutputSeq { seq: u64(300 + m) }) match {
            Option.Some(t) => { t.ticket_id }
            Option.None() => { return 25; }
        };
        if !state.submit_ticket(tk) { return 26; }
        m += 1;
    }
    if state.active_slot_count() != 64 || state.in_flight_count() != 64 || state.pending_retire_count() != 40 {
        return 27;
    }

    // 65th begin_frame_ticket MUST fail gracefully (backpressure!) until a slot completes.
    state.begin_frame_ticket(root, s3, 3u64, zui_abi.OutputSeq { seq: 999u64 }) match {
        Option.None() => {}
        Option.Some(_) => { return 28; }
    };

    // Completing 1 detached slot from s2 returns false, increments counters, and relieves backpressure!
    if state.complete_ticket(first_s2_tid) { return 29; }
    if state.total_completed_tickets != 19u64 || state.retired_late_frames != 19u64 { return 30; }
    if state.active_slot_count() != 63 || state.pending_retire_count() != 39 { return 31; }

    // Now a fresh begin_frame_ticket succeeds and reuses the reclaimed slot!
    state.begin_frame_ticket(root, s3, 3u64, zui_abi.OutputSeq { seq: 1000u64 }) match {
        Option.Some(_) => {}
        Option.None() => { return 32; }
    };
    if state.active_slot_count() != 64 || state.ticket_table_len() != 64 { return 33; }

    // 5. Device loss immediately reclaims all 64 slots (39 DetachedPendingComplete + 24 Submitted + 1 Pending).
    let lost_retired = state.on_device_lost(dev);
    if lost_retired != 64 { return 34; }
    if state.active_slot_count() != 0 || state.in_flight_count() != 0 || state.pending_retire_count() != 0 {
        return 35;
    }
    if state.total_device_lost_tickets != 64u64 { return 36; }
    return 0;
}

pub fn test_gpu_packed_instance_abi_and_manifest_verification() -> i32 {
    // 1. Verify packed layout constants & manifests for RectInstanceV1 and GlyphInstanceV1.
    if zui_gfx.gpu_rect_instance_stride() != 64u32 || zui_gfx.gpu_rect_instance_align() != 16u32 {
        return 1;
    }
    if zui_gfx.gpu_glyph_instance_stride() != 64u32 || zui_gfx.gpu_glyph_instance_align() != 16u32 {
        return 2;
    }
    let m_rect = zui_gfx.manifest_rect_sdf();
    let m_glyph = zui_gfx.manifest_glyph_quad();
    zui_gfx.verify_packed_layout_against_manifest(zui_gfx.VertexLayoutKind.RectInstanceV1, m_rect^) match {
        .ok(_) => {}
        .err(_) => { return 3; }
    };
    zui_gfx.verify_packed_layout_against_manifest(zui_gfx.VertexLayoutKind.GlyphInstanceV1, m_glyph^) match {
        .ok(_) => {}
        .err(_) => { return 4; }
    };

    // Cross-layout mismatch MUST be rejected!
    zui_gfx.verify_packed_layout_against_manifest(zui_gfx.VertexLayoutKind.RectInstanceV1, m_glyph^) match {
        .ok(_) => { return 5; }
        .err(_) => {}
    };

    // Wrong stride (48 instead of 64) MUST be rejected!
    var bad_stride = zui_gfx.manifest_rect_sdf();
    bad_stride.stride = 48u32;
    zui_gfx.verify_packed_layout_against_manifest(zui_gfx.VertexLayoutKind.RectInstanceV1, bad_stride^) match {
        .ok(_) => { return 6; }
        .err(_) => {}
    };

    // 2. Verify exact 64-byte serialization offsets (0, 16, 32, 48, 52) & premultiplied alpha packing for RectInstanceV1.
    let semi_red = zui_abi.LinearRgba.from_straight(1.0f32, 0.25f32, 0.5f32, 0.5f32);
    let rinst = zui_gfx.GpuRectInstanceV1.from_rect(
        zui_abi.RectF.new(12.5, 24.0, 120.0, 60.0),
        zui_abi.CornerRadiiF { tl: 4.0, tr: 6.0, br: 8.0, bl: 10.0 },
        semi_red,
        2.5f32,
        7u32
    );
    var rbytes: Vec<u8> = Vec.new();
    zui_gfx.pack_rect_instance_bytes(rinst, rbytes~);
    if rbytes.len() != 64 { return 7; }
    let rs = rbytes.as_slice();
    // offset 0: bounds (x=12.5, y=24.0, w=120.0, h=60.0)
    if zui_gfx.read_packed_f32_le(rs, 0) != 12.5f32 { return 8; }
    if zui_gfx.read_packed_f32_le(rs, 4) != 24.0f32 { return 9; }
    if zui_gfx.read_packed_f32_le(rs, 8) != 120.0f32 { return 10; }
    if zui_gfx.read_packed_f32_le(rs, 12) != 60.0f32 { return 11; }
    // offset 16: radii (tl=4, tr=6, br=8, bl=10)
    if zui_gfx.read_packed_f32_le(rs, 16) != 4.0f32 { return 12; }
    if zui_gfx.read_packed_f32_le(rs, 20) != 6.0f32 { return 13; }
    if zui_gfx.read_packed_f32_le(rs, 24) != 8.0f32 { return 14; }
    if zui_gfx.read_packed_f32_le(rs, 28) != 10.0f32 { return 15; }
    // offset 32: premultiplied color (0.5, 0.125, 0.25, 0.5)
    if zui_gfx.read_packed_f32_le(rs, 32) != 0.5f32 { return 16; }
    if zui_gfx.read_packed_f32_le(rs, 36) != 0.125f32 { return 17; }
    if zui_gfx.read_packed_f32_le(rs, 40) != 0.25f32 { return 18; }
    if zui_gfx.read_packed_f32_le(rs, 44) != 0.5f32 { return 19; }
    // offset 48: stroke_width (2.5), offset 52: flags (7), offsets 56/60: pad (0)
    if zui_gfx.read_packed_f32_le(rs, 48) != 2.5f32 { return 20; }
    if zui_gfx.read_packed_u32_le(rs, 52) != 7u32 { return 21; }
    if zui_gfx.read_packed_u32_le(rs, 56) != 0u32 || zui_gfx.read_packed_u32_le(rs, 60) != 0u32 { return 22; }

    // 3. Verify exact 64-byte serialization offsets (0, 16, 32, 48, 52, 56..64) for GlyphInstanceV1 + degraded fallback.
    let tint = zui_abi.LinearRgba.from_straight(0.8f32, 1.0f32, 0.4f32, 0.5f32);
    let ginst = zui_gfx.GpuGlyphInstanceV1.new(
        zui_abi.RectF.new(30.0, 40.0, 14.0, 18.0),
        0.125f32, 0.25f32, 0.375f32, 0.5f32,
        tint,
        2u32,
        3u32
    );
    var gbytes: Vec<u8> = Vec.new();
    zui_gfx.pack_glyph_instance_bytes(ginst, gbytes~);
    if gbytes.len() != 64 { return 23; }
    let gs = gbytes.as_slice();
    if zui_gfx.read_packed_f32_le(gs, 0) != 30.0f32 || zui_gfx.read_packed_f32_le(gs, 12) != 18.0f32 { return 24; }
    if zui_gfx.read_packed_f32_le(gs, 16) != 0.125f32 || zui_gfx.read_packed_f32_le(gs, 28) != 0.5f32 { return 25; }
    if zui_gfx.read_packed_f32_le(gs, 32) != 0.4f32 || zui_gfx.read_packed_f32_le(gs, 44) != 0.5f32 { return 26; }
    if zui_gfx.read_packed_u32_le(gs, 48) != 2u32 { return 27; }
    if zui_gfx.read_packed_u32_le(gs, 52) != 3u32 { return 28; }
    if zui_gfx.read_packed_u32_le(gs, 56) != 0u32 || zui_gfx.read_packed_u32_le(gs, 60) != 0u32 { return 29; }

    let fallback = zui_gfx.GpuGlyphInstanceV1.degraded_fallback(zui_abi.RectF.new(10.0, 20.0, 12.0, 16.0), tint);
    if fallback.atlas_page != zui_gfx.gpu_glyph_degraded_atlas_page() || fallback.flags != 1u32 { return 30; }
    return 0;
}

pub fn test_shared_prepare_gpu_batches_clipping_ordering_and_overflow() -> i32 {
    let white = zui_abi.LinearRgba.from_straight(1.0f32, 1.0f32, 1.0f32, 1.0f32);
    let semi = zui_abi.LinearRgba.from_straight(0.9f32, 0.2f32, 0.4f32, 0.5f32);

    // 1. Painter's order, scissor clip splitting/merging, off-screen culling, and transform stack.
    var dl = zui_2d.DrawList.new();
    // Two consecutive rects with same viewport clip -> merge into 1 RectSdf batch (count=2)
    dl.fill_rect(zui_abi.RectF.new(10.0, 10.0, 30.0, 20.0), zui_abi.CornerRadiiF.zero(), white);
    dl.stroke_rect(zui_abi.RectF.new(50.0, 10.0, 30.0, 20.0), zui_abi.CornerRadiiF.zero(), 2.0, semi);
    // One off-screen rect -> culled!
    dl.fill_rect(zui_abi.RectF.new(500.0, 500.0, 20.0, 20.0), zui_abi.CornerRadiiF.zero(), white);
    // Clipped rect -> separate batch with intersected scissor!
    dl.push_clip(zui_abi.RectF.new(20.0, 40.0, 60.0, 50.0), zui_abi.CornerRadiiF.zero());
    dl.fill_rect(zui_abi.RectF.new(0.0, 0.0, 120.0, 120.0), zui_abi.CornerRadiiF.zero(), semi);
    dl.pop_clip();
    // Glyph run in viewport -> separate GlyphQuad batch
    var gs: Vec<zui_abi.PlacedGlyph> = Vec.new();
    gs.push(zui_abi.PlacedGlyph {
        font: zui_abi.FontFaceId.new(1u64, 1u64),
        glyph_id: 90u32,
        codepoint: 90u32, // 'Z'
        x: 0.0,
        y: 0.0,
        advance: 12.0,
        byte_start: 0,
        byte_end: 1,
        font_size_px: 18.0f32,
    });
    dl.append_glyph_run(zui_abi.PointF.new(30.0, 120.0), gs.as_slice(), white);

    let pb = zui_gfx.prepare_gpu_batches_from_draw_list(dl^, 256.0, 256.0, 1.0, 4096u64, 4096u64);
    if !pb.valid || !zui_gfx.gpu_prepare_status_eq(pb.status, zui_gfx.GpuPrepareStatus.Ready) { return 1; }
    if pb.culled_ops != 1 || pb.total_draw_ops != 5 { return 2; }
    if pb.rect_instances.len() != 3 || pb.glyph_requests.len() != 1 { return 3; }
    let bs = pb.batches.as_slice();
    if bs.len() != 3 { return 4; }
    if !zui_gfx.gpu_batch_shader_kind_eq(bs[0].shader, zui_gfx.GpuBatchShaderKind.RectSdf) || bs[0].instance_count != 2u32 {
        return 5;
    }
    if bs[1].clip_px.x != 20 || bs[1].clip_px.y != 40 || bs[1].clip_px.w != 60 || bs[1].clip_px.h != 50 {
        return 6;
    }
    if !zui_gfx.gpu_batch_shader_kind_eq(bs[2].shader, zui_gfx.GpuBatchShaderKind.GlyphQuad) || bs[2].instance_count != 1u32 {
        return 7;
    }

    // 2. Exact 4,096 visible rects passes; 4,097 visible rects fails closed with CapacityExceeded (NO silent truncation!).
    var dl_4096 = zui_2d.DrawList.new();
    var r: i64 = 0;
    while r < 4096 {
        dl_4096.fill_rect(zui_abi.RectF.new(4.0, 4.0, 20.0, 20.0), zui_abi.CornerRadiiF.zero(), semi);
        r += 1;
    }
    let ok_4096 = zui_gfx.prepare_gpu_batches_from_draw_list(dl_4096^, 256.0, 256.0, 1.0, 4096u64, 4096u64);
    if !ok_4096.valid || !zui_gfx.gpu_prepare_status_eq(ok_4096.status, zui_gfx.GpuPrepareStatus.Ready) { return 8; }
    if ok_4096.rect_instances.len() != 4096 || ok_4096.culled_ops != 0 { return 9; }

    dl_4096.fill_rect(zui_abi.RectF.new(4.0, 4.0, 20.0, 20.0), zui_abi.CornerRadiiF.zero(), semi);
    let fail_4097 = zui_gfx.prepare_gpu_batches_from_draw_list(dl_4096^, 256.0, 256.0, 1.0, 4096u64, 4096u64);
    if fail_4097.valid || !zui_gfx.gpu_prepare_status_eq(fail_4097.status, zui_gfx.GpuPrepareStatus.CapacityExceeded) {
        return 10;
    }
    if fail_4097.required_rect_instances != 4097u64 || fail_4097.rect_instances.len() != 0 || fail_4097.batches.len() != 0 {
        return 11;
    }

    // 3. Glyph overflow follows the exact same fail-closed CapacityExceeded principle!
    var dl_glyphs = zui_2d.DrawList.new();
    var many_g: Vec<zui_abi.PlacedGlyph> = Vec.new();
    var gi: i64 = 0;
    while gi < 9 {
        many_g.push(zui_abi.PlacedGlyph {
            font: zui_abi.FontFaceId.new(1u64, 1u64),
            glyph_id: 90u32,
            codepoint: 90u32,
            x: f64(gi) * 10.0,
            y: 0.0,
            advance: 10.0,
            byte_start: gi,
            byte_end: gi + 1,
            font_size_px: 18.0f32,
        });
        gi += 1;
    }
    dl_glyphs.append_glyph_run(zui_abi.PointF.new(10.0, 30.0), many_g.as_slice(), white);
    let fail_g = zui_gfx.prepare_gpu_batches_from_draw_list(dl_glyphs^, 256.0, 256.0, 1.0, 4096u64, 8u64);
    if fail_g.valid || !zui_gfx.gpu_prepare_status_eq(fail_g.status, zui_gfx.GpuPrepareStatus.CapacityExceeded) {
        return 12;
    }
    if fail_g.required_glyph_instances != 9u64 || fail_g.glyph_requests.len() != 0 || fail_g.batches.len() != 0 {
        return 13;
    }

    // 4. Effective raster pixel size (`pixel_size_q4`) propagates accurately across font sizes, DPI scale, and Transform2D.scale!
    if pb.glyph_requests.as_slice()[0].pixel_size_q4 != zui_abi.quantize_glyph_pixel_size_q4(18.0) {
        return 14;
    }
    var dl_scaled = zui_2d.DrawList.new();
    let fid = zui_abi.FontFaceId.new(1u64, 1u64);
    var g18: Vec<zui_abi.PlacedGlyph> = Vec.new();
    g18.push(zui_abi.PlacedGlyph {
        font: fid, glyph_id: 90u32, codepoint: 90u32,
        x: 0.0, y: 0.0, advance: 12.0, byte_start: 0, byte_end: 1, font_size_px: 18.0f32,
    });
    var g48: Vec<zui_abi.PlacedGlyph> = Vec.new();
    g48.push(zui_abi.PlacedGlyph {
        font: fid, glyph_id: 90u32, codepoint: 90u32,
        x: 0.0, y: 0.0, advance: 32.0, byte_start: 0, byte_end: 1, font_size_px: 48.0f32,
    });
    dl_scaled.append_glyph_run(zui_abi.PointF.new(10.0, 40.0), g18.as_slice(), white);
    dl_scaled.append_glyph_run(zui_abi.PointF.new(60.0, 80.0), g48.as_slice(), white);
    dl_scaled.push_transform(zui_abi.Transform2D.scale(2.0, 2.0));
    dl_scaled.append_glyph_run(zui_abi.PointF.new(10.0, 60.0), g18.as_slice(), white);
    dl_scaled.pop_transform();

    let pb_s1 = zui_gfx.prepare_gpu_batches_from_draw_list(dl_scaled^, 256.0, 256.0, 1.0, 4096u64, 4096u64);
    if !pb_s1.valid || pb_s1.glyph_requests.len() != 3 { return 15; }
    let gr1 = pb_s1.glyph_requests.as_slice();
    if gr1[0].pixel_size_q4 != zui_abi.quantize_glyph_pixel_size_q4(18.0) { return 16; }
    if gr1[1].pixel_size_q4 != zui_abi.quantize_glyph_pixel_size_q4(48.0) { return 17; }
    if gr1[2].pixel_size_q4 != zui_abi.quantize_glyph_pixel_size_q4(36.0) { return 18; }

    let pb_s2 = zui_gfx.prepare_gpu_batches_from_draw_list(dl_scaled^, 256.0, 256.0, 1.5, 4096u64, 4096u64);
    if !pb_s2.valid || pb_s2.glyph_requests.len() != 3 { return 19; }
    let gr2 = pb_s2.glyph_requests.as_slice();
    if gr2[0].pixel_size_q4 != zui_abi.quantize_glyph_pixel_size_q4(27.0) { return 20; }
    if gr2[1].pixel_size_q4 != zui_abi.quantize_glyph_pixel_size_q4(72.0) { return 21; }
    if gr2[2].pixel_size_q4 != zui_abi.quantize_glyph_pixel_size_q4(54.0) { return 22; }
    return 0;
}

pub fn test_gpu_instance_align16_direct_memory_identity() -> i32 {
    if !zui_gfx.host_is_little_endian() { return 1; }
    if !zui_gfx.verify_gpu_instance_abi_layout() { return 2; }

    // 1. Verify Vec<GpuRectInstanceV1>: 16B pointer alignment, 64B stride, and 128/128 exact byte identity.
    let c0 = zui_abi.LinearRgba.from_straight(1.0f32, 0.25f32, 0.5f32, 0.5f32);
    let c1 = zui_abi.LinearRgba.from_straight(0.2f32, 0.8f32, 0.4f32, 1.0f32);
    let r0 = zui_gfx.GpuRectInstanceV1.from_rect(
        zui_abi.RectF.new(12.5, 24.25, 120.0, 60.0),
        zui_abi.CornerRadiiF { tl: 4.0, tr: 6.0, br: 8.0, bl: 10.0 },
        c0,
        2.5f32,
        305419896u32
    );
    let r1 = zui_gfx.GpuRectInstanceV1.from_rect(
        zui_abi.RectF.new(99.5, 1.0, 2.0, 3.0),
        zui_abi.CornerRadiiF.zero(),
        c1,
        0.0f32,
        3405691582u32
    );
    var rects: Vec<zui_gfx.GpuRectInstanceV1> = Vec.new();
    rects.push(r0);
    rects.push(r1);

    var ref_rect_bytes: Vec<u8> = Vec.new();
    zui_gfx.pack_rect_instance_bytes(r0, ref_rect_bytes~);
    zui_gfx.pack_rect_instance_bytes(r1, ref_rect_bytes~);
    if ref_rect_bytes.len() != 128 { return 3; }

    let r_sl = rects.as_slice();
    let rr_sl = ref_rect_bytes.as_slice();
    var ra0: u64 = 0u64;
    var ra1: u64 = 0u64;
    trust {
        var rp0 = r_sl[0].^&;
        var rp1 = r_sl[1].^&;
        ra0 = (rp0.^&.cast.<u64>()).*;
        ra1 = (rp1.^&.cast.<u64>()).*;
    }
    if (ra0 & 15u64) != 0u64 || (ra1 & 15u64) != 0u64 { return 4; }
    if (ra1 - ra0) != 64u64 { return 5; }

    var bi: i64 = 0;
    while bi < 128 {
        var mem_b: u8 = 0u8;
        trust {
            let base = (r_sl[0].^&).cast.<u8>();
            mem_b = base.add(usize(bi)).*;
        }
        if mem_b != rr_sl[bi] { return 6; }
        bi += 1;
    }
    // Explicitly verify zero-initialized _pad0/_pad1 bytes at 56..64 and 120..128.
    var pi: i64 = 56;
    while pi < 64 {
        var b0: u8 = 1u8;
        var b1: u8 = 1u8;
        trust {
            let base = (r_sl[0].^&).cast.<u8>();
            b0 = base.add(usize(pi)).*;
            b1 = base.add(usize(64 + pi)).*;
        }
        if b0 != 0u8 || b1 != 0u8 { return 7; }
        pi += 1;
    }

    // 2. Verify Vec<GpuGlyphInstanceV1>: 16B pointer alignment, 64B stride, and 128/128 exact byte identity.
    let g0 = zui_gfx.GpuGlyphInstanceV1.new(
        zui_abi.RectF.new(30.0, 40.0, 14.0, 18.0),
        0.125f32, 0.25f32, 0.375f32, 0.5f32,
        c0,
        2u32,
        3u32
    );
    let g1 = zui_gfx.GpuGlyphInstanceV1.degraded_fallback(
        zui_abi.RectF.new(10.0, 20.0, 12.0, 16.0),
        c1
    );
    var glyphs: Vec<zui_gfx.GpuGlyphInstanceV1> = Vec.new();
    glyphs.push(g0);
    glyphs.push(g1);

    var ref_glyph_bytes: Vec<u8> = Vec.new();
    zui_gfx.pack_glyph_instance_bytes(g0, ref_glyph_bytes~);
    zui_gfx.pack_glyph_instance_bytes(g1, ref_glyph_bytes~);
    if ref_glyph_bytes.len() != 128 { return 8; }

    let g_sl = glyphs.as_slice();
    let rg_sl = ref_glyph_bytes.as_slice();
    var ga0: u64 = 0u64;
    var ga1: u64 = 0u64;
    trust {
        var gp0 = g_sl[0].^&;
        var gp1 = g_sl[1].^&;
        ga0 = (gp0.^&.cast.<u64>()).*;
        ga1 = (gp1.^&.cast.<u64>()).*;
    }
    if (ga0 & 15u64) != 0u64 || (ga1 & 15u64) != 0u64 { return 9; }
    if (ga1 - ga0) != 64u64 { return 10; }

    bi = 0;
    while bi < 128 {
        var mem_b: u8 = 0u8;
        trust {
            let base = (g_sl[0].^&).cast.<u8>();
            mem_b = base.add(usize(bi)).*;
        }
        if mem_b != rg_sl[bi] { return 11; }
        bi += 1;
    }
    pi = 56;
    while pi < 64 {
        var b0: u8 = 1u8;
        var b1: u8 = 1u8;
        trust {
            let base = (g_sl[0].^&).cast.<u8>();
            b0 = base.add(usize(pi)).*;
            b1 = base.add(usize(64 + pi)).*;
        }
        if b0 != 0u8 || b1 != 0u8 { return 12; }
        pi += 1;
    }

    return 0;
}

pub fn test_r22_world_panel_3d_raycast_front_back_and_uv_bounds() -> i32 {
    // Upright panel centered at origin facing +Z, world size 2.4x1.8, logical 560x420
    let panel = zui_gfx.WorldPanel3D.from_yaw(
        zui_gfx.Vec3.new(0.0, 0.0, 0.0),
        0.0,
        2.4,
        1.8,
        560.0,
        420.0,
        false
    );

    // 1. Center front-face hit: ray from (0, 0, 3) toward -Z -> u=0.5, v=0.5, logical=(280, 210), t=3.0
    let ray_center = zui_gfx.Ray3.new(zui_gfx.Vec3.new(0.0, 0.0, 3.0), zui_gfx.Vec3.new(0.0, 0.0, -1.0));
    let hit_c = zui_gfx.ray_intersect_world_panel(ray_center, panel);
    if !hit_c.hit_panel || hit_c.occluded { return 1; }
    if zui_abi.f64_abs(hit_c.panel_t - 3.0) > 1.0e-6 { return 2; }
    if zui_abi.f64_abs(hit_c.uv_x - 0.5) > 1.0e-6 || zui_abi.f64_abs(hit_c.uv_y - 0.5) > 1.0e-6 { return 3; }
    if zui_abi.f64_abs(hit_c.logical_x - 280.0) > 1.0e-4 || zui_abi.f64_abs(hit_c.logical_y - 210.0) > 1.0e-4 { return 4; }

    // 2. Top-left quadrant check (Vulkan top-left UI texture: v=0 at top +Y, v=1 at bottom -Y):
    //    local_x = -0.6 -> u = 0.25 -> lx = 140; local_y = +0.45 -> v = 0.25 -> ly = 105
    let ray_tl = zui_gfx.Ray3.new(zui_gfx.Vec3.new(-0.6, 0.45, 2.5), zui_gfx.Vec3.new(0.0, 0.0, -1.0));
    let hit_tl = zui_gfx.ray_intersect_world_panel(ray_tl, panel);
    if !hit_tl.hit_panel { return 5; }
    if zui_abi.f64_abs(hit_tl.uv_x - 0.25) > 1.0e-6 || zui_abi.f64_abs(hit_tl.uv_y - 0.25) > 1.0e-6 { return 6; }
    if zui_abi.f64_abs(hit_tl.logical_x - 140.0) > 1.0e-4 || zui_abi.f64_abs(hit_tl.logical_y - 105.0) > 1.0e-4 { return 7; }

    // 3. Backface rejection when double_sided == false (ray from behind panel z=-3 toward +Z)
    let ray_back = zui_gfx.Ray3.new(zui_gfx.Vec3.new(0.0, 0.0, -3.0), zui_gfx.Vec3.new(0.0, 0.0, 1.0));
    let hit_back = zui_gfx.ray_intersect_world_panel(ray_back, panel);
    if hit_back.hit_panel || hit_back.occluded { return 8; }

    // 4. Double-sided panel accepts backface ray cleanly
    var panel_ds = panel;
    panel_ds.double_sided = true;
    let hit_ds = zui_gfx.ray_intersect_world_panel(ray_back, panel_ds);
    if !hit_ds.hit_panel || zui_abi.f64_abs(hit_ds.panel_t - 3.0) > 1.0e-6 { return 9; }

    // 5. Out-of-bounds UV miss (outside right edge x=1.35 > 1.2, and above top edge y=1.05 > 0.9)
    let ray_oob_x = zui_gfx.Ray3.new(zui_gfx.Vec3.new(1.35, 0.0, 3.0), zui_gfx.Vec3.new(0.0, 0.0, -1.0));
    let ray_oob_y = zui_gfx.Ray3.new(zui_gfx.Vec3.new(0.0, 1.05, 3.0), zui_gfx.Vec3.new(0.0, 0.0, -1.0));
    if zui_gfx.ray_intersect_world_panel(ray_oob_x, panel).hit_panel { return 10; }
    if zui_gfx.ray_intersect_world_panel(ray_oob_y, panel).hit_panel { return 11; }

    // 6. Panel behind ray origin (t < 0) MUST miss
    let ray_away = zui_gfx.Ray3.new(zui_gfx.Vec3.new(0.0, 0.0, 3.0), zui_gfx.Vec3.new(0.0, 0.0, 1.0));
    if zui_gfx.ray_intersect_world_panel(ray_away, panel_ds).hit_panel { return 12; }

    return 0;
}

pub fn test_r22_world_panel_screen_ray_roundtrip_and_aabb_occlusion() -> i32 {
    let vp_w: f64 = 768.0;
    let vp_h: f64 = 480.0;
    let panel = zui_gfx.WorldPanel3D.from_yaw(
        zui_gfx.Vec3.new(0.0, 0.15, 0.0),
        0.22,
        2.4,
        1.8,
        560.0,
        420.0,
        false
    );

    // Camera 1: Front-ish perspective view
    let proj = zui_gfx.Mat4.perspective_vk(0.7853981633974483, vp_w / vp_h, 0.1, 50.0);
    let view1 = zui_gfx.Mat4.look_at(
        zui_gfx.Vec3.new(0.0, 0.25, 3.15),
        zui_gfx.Vec3.new(0.0, 0.12, 0.0),
        zui_gfx.Vec3.new(0.0, 1.0, 0.0)
    );
    let vp1 = proj.mul(view1);
    let inv_vp1 = vp1.invert() match {
        Option.Some(m) => m,
        Option.None() => { return 1; }
    };

    // 1. Roundtrip accuracy (< 0.5 px, expected < 1e-6 px) across 4 distinct logical points
    let test_lx: [f64; 4] = [60.0, 162.0, 310.0, 495.0];
    let test_ly: [f64; 4] = [40.0, 148.0, 260.0, 375.0];
    var i: i64 = 0;
    while i < 4 {
        let wp = panel.logical_to_world(test_lx[i], test_ly[i]);
        let sp = zui_gfx.project_world_point_to_screen(wp, vp1, vp_w, vp_h);
        if !sp.visible { return 10 + i32(i); }
        let ray = zui_gfx.screen_pixel_to_world_ray(sp.px, sp.py, vp_w, vp_h, inv_vp1);
        let pick = zui_gfx.ray_intersect_world_panel(ray, panel);
        if !pick.hit_panel || pick.occluded { return 20 + i32(i); }
        if zui_abi.f64_abs(pick.logical_x - test_lx[i]) > 0.5
            || zui_abi.f64_abs(pick.logical_y - test_ly[i]) > 0.5
        {
            return 30 + i32(i);
        }
        i += 1;
    }

    // 2. Orbited Camera 2: verify screen pixel moves AND roundtrip remains < 0.5 px accurate!
    let view2 = zui_gfx.Mat4.look_at(
        zui_gfx.Vec3.new(1.15, 0.42, 2.95),
        zui_gfx.Vec3.new(0.0, 0.12, 0.0),
        zui_gfx.Vec3.new(0.0, 1.0, 0.0)
    );
    let vp2 = proj.mul(view2);
    let inv_vp2 = vp2.invert() match {
        Option.Some(m) => m,
        Option.None() => { return 40; }
    };
    let wp_btn = panel.logical_to_world(420.0, 28.0);
    let sp1_btn = zui_gfx.project_world_point_to_screen(wp_btn, vp1, vp_w, vp_h);
    let sp2_btn = zui_gfx.project_world_point_to_screen(wp_btn, vp2, vp_w, vp_h);
    if !sp2_btn.visible { return 41; }
    if zui_abi.f64_abs(sp2_btn.px - sp1_btn.px) + zui_abi.f64_abs(sp2_btn.py - sp1_btn.py) < 15.0 { return 42; }
    let ray2 = zui_gfx.screen_pixel_to_world_ray(sp2_btn.px, sp2_btn.py, vp_w, vp_h, inv_vp2);
    let pick2 = zui_gfx.ray_intersect_world_panel(ray2, panel);
    if !pick2.hit_panel
        || zui_abi.f64_abs(pick2.logical_x - 420.0) > 0.5
        || zui_abi.f64_abs(pick2.logical_y - 28.0) > 0.5
    {
        return 43;
    }

    // 3. AABB Occluder Depth Test:
    //    - Foreground pillar blocking left region (`lx=60, ly=77`): t_occ < t_panel -> MUST block!
    //    - Background wall BEHIND panel (`z in [-2.0, -1.5]`): t_occ > t_panel -> MUST NOT block!
    let fg_pillar = zui_gfx.Aabb3.new(
        zui_gfx.Vec3.new(-0.88, -1.15, 0.85),
        zui_gfx.Vec3.new(-0.46, 1.20, 1.25)
    );
    let bg_wall = zui_gfx.Aabb3.new(
        zui_gfx.Vec3.new(-3.0, -2.0, -2.0),
        zui_gfx.Vec3.new(3.0, 2.0, -1.5)
    );
    var occs: Vec<zui_gfx.Aabb3> = Vec.new();
    occs.push(fg_pillar);
    occs.push(bg_wall);

    // 3a. Occluded left region (lx=60, ly=77) -> blocked by fg_pillar (`occluded=true, hit_panel=false, occluder_t < panel_t`)
    let wp_occ = panel.logical_to_world(60.0, 77.0);
    let sp_occ = zui_gfx.project_world_point_to_screen(wp_occ, vp1, vp_w, vp_h);
    if !sp_occ.visible { return 50; }
    let ray_occ = zui_gfx.screen_pixel_to_world_ray(sp_occ.px, sp_occ.py, vp_w, vp_h, inv_vp1);
    let res_occ = zui_gfx.pick_world_panel_with_occluders(ray_occ, panel, occs.as_slice());
    if res_occ.hit_panel || !res_occ.occluded { return 51; }
    if res_occ.occluder_t <= 0.0 || res_occ.occluder_t >= res_occ.panel_t { return 52; }

    // 3b. Unoccluded right/center region (lx=220, ly=148) -> hits panel even though bg_wall is behind it!
    let wp_clear = panel.logical_to_world(220.0, 148.0);
    let sp_clear = zui_gfx.project_world_point_to_screen(wp_clear, vp1, vp_w, vp_h);
    if !sp_clear.visible { return 53; }
    let ray_clear = zui_gfx.screen_pixel_to_world_ray(sp_clear.px, sp_clear.py, vp_w, vp_h, inv_vp1);
    // Confirm bg_wall actually intersects this ray behind the panel!
    let bg_hit = zui_gfx.ray_intersect_aabb(ray_clear, bg_wall);
    let res_clear = zui_gfx.pick_world_panel_with_occluders(ray_clear, panel, occs.as_slice());
    if !bg_hit.hit || !res_clear.hit_panel || res_clear.occluded { return 54; }
    if bg_hit.t <= res_clear.panel_t { return 55; }
    if zui_abi.f64_abs(res_clear.logical_x - 220.0) > 0.5
        || zui_abi.f64_abs(res_clear.logical_y - 148.0) > 0.5
    {
        return 56;
    }

    return 0;
}


