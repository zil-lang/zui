// Real native Vulkan 1.3 tests for `zui_vulkan_backend`:
//   1. Mode 1: Standalone device GPU batch drawing (scissor clip, premul alpha blend,
//      prepared FreeType/raster glyph atlas, missing-glyph degradation, cold vs steady caching)
//   2. Mode 2: Same-device 3D host borrowed-pass HUD (3D scene -> ZUI HUD -> foreground 3D
//      marker in ONE VkRenderPass & ONE vkQueueSubmit, 0 ZUI devices/submits/pass-ends)
//   3. Ring-slot ticket lifecycle separation (submitted vs completed vs reclaimed + backpressure)
//   4. Atlas shelf-packing & strict borrowed-pass missing-glyph degradation

import lib as zui_vk;
import zui_abi;
import zui_2d;
import zui_gfx;

pub fn test_vulkan_mode1_standalone_batch_draw_gpu_pixels() -> i32 {
    let res = zui_vk.run_standalone_batch_draw("shaders/compiled", 480u32, 320u32);
    if !res.ok {
        return 100 + res.error_stage;
    }
    let v = zui_vk.verify_mode1_batch_result(res^);
    if v != 0 {
        return v;
    }
    if res.adapter.device_name.len() == 0 {
        return 50;
    }
    if res.target_format != zui_vk.vk_format_r8g8b8a8_unorm() {
        return 51;
    }
    return 0;
}

pub fn test_vulkan_mode2_same_device_3d_host_borrowed_pass_hud() -> i32 {
    let res = zui_vk.run_borrowed_pass_3d_hud("shaders/compiled", 480u32, 320u32);
    if !res.ok {
        return 100 + res.error_stage;
    }
    let v = zui_vk.verify_mode2_hud_result(res^);
    if v != 0 {
        return v;
    }
    // Verify single-host-submit-per-frame & zero ZUI device/submit/pass-end authority violations
    if res.host_queue_submits != 2u64 { return 60; }
    if res.zui_devices_created != 0u64 { return 61; }
    if res.zui_queues_submitted != 0u64 { return 62; }
    if res.zui_render_passes_ended != 0u64 { return 63; }
    if res.in_pass_uploads != 0u64 { return 64; }
    return 0;
}

pub fn test_vulkan_ring_slot_backpressure_and_ticket_reclamation() -> i32 {
    var host = zui_vk.VulkanHostHarness.create(256u32, 256u32, "shaders/compiled");
    if !host.ready {
        host.destroy();
        return 1;
    }
    var zui = host.create_borrowed_zui_renderer("shaders/compiled");
    if !zui.initialized {
        zui.destroy();
        host.destroy();
        return 2;
    }
    if zui.free_slot_count() != 3 || zui.in_flight_slot_count() != 0 {
        zui.destroy();
        host.destroy();
        return 3;
    }

    var dl = zui_2d.DrawList.new();
    let white = zui_abi.LinearRgba.from_straight(1.0f32, 1.0f32, 1.0f32, 1.0f32);
    dl.fill_rect(zui_abi.RectF.new(10.0, 10.0, 40.0, 40.0), zui_abi.CornerRadiiF.zero(), white);

    // Prepare & submit 3 frames without completing fences -> fills all 3 triple-buffered ring slots!
    let p1 = zui.prepare_frame_before_pass(c_null(), dl^, 256.0, 256.0, 1.0, 101u64, false);
    if !p1.valid || !zui.mark_frame_submitted(p1.lease) {
        zui.destroy(); host.destroy(); return 4;
    }
    let p2 = zui.prepare_frame_before_pass(c_null(), dl^, 256.0, 256.0, 1.0, 102u64, false);
    if !p2.valid || !zui.mark_frame_submitted(p2.lease) {
        zui.destroy(); host.destroy(); return 5;
    }
    let p3 = zui.prepare_frame_before_pass(c_null(), dl^, 256.0, 256.0, 1.0, 103u64, false);
    if !p3.valid || !zui.mark_frame_submitted(p3.lease) {
        zui.destroy(); host.destroy(); return 6;
    }
    if zui.free_slot_count() != 0 || zui.in_flight_slot_count() != 3 {
        zui.destroy(); host.destroy(); return 7;
    }
    if zui.submitted_frames != 3u64 || zui.completed_frames != 0u64 || zui.reclaimed_slots != 0u64 {
        zui.destroy(); host.destroy(); return 8;
    }

    // 4th prepare MUST fail gracefully (backpressure: NEVER overwrite an in-flight GPU buffer!)
    let p4_blocked = zui.prepare_frame_before_pass(c_null(), dl^, 256.0, 256.0, 1.0, 104u64, false);
    if p4_blocked.valid {
        zui.destroy(); host.destroy(); return 9;
    }

    // Host fence completes for ticket 101 -> reclaims slot, unblocks ticket 104!
    if !zui.on_host_fence_completed(p1.lease) {
        zui.destroy(); host.destroy(); return 10;
    }
    // Duplicate completion for already-reclaimed lease MUST return false!
    if zui.on_host_fence_completed(p1.lease) {
        zui.destroy(); host.destroy(); return 11;
    }
    if zui.free_slot_count() != 1 || zui.completed_frames != 1u64 || zui.reclaimed_slots != 1u64 {
        zui.destroy(); host.destroy(); return 12;
    }

    let p4_ok = zui.prepare_frame_before_pass(c_null(), dl^, 256.0, 256.0, 1.0, 104u64, false);
    if !p4_ok.valid || !zui.mark_frame_submitted(p4_ok.lease) {
        zui.destroy(); host.destroy(); return 13;
    }

    // Complete all remaining tickets using their exact leases
    if !zui.on_host_fence_completed(p2.lease) || !zui.on_host_fence_completed(p3.lease) || !zui.on_host_fence_completed(p4_ok.lease) {
        zui.destroy(); host.destroy(); return 14;
    }
    if zui.submitted_frames != 4u64 || zui.completed_frames != 4u64 || zui.reclaimed_slots != 4u64 || zui.free_slot_count() != 3 {
        zui.destroy(); host.destroy(); return 15;
    }

    zui.destroy();
    host.destroy();
    return 0;
}

pub fn test_vulkan_atlas_packer_and_degraded_missing_glyph() -> i32 {
    var atlas = zui_vk.GlyphAtlasCpu.new(128, 128);
    let fid = zui_abi.FontFaceId.new(1u64, 1u64);
    var px: Vec<u8> = Vec.new();
    var i: i64 = 0;
    while i < 64 {
        px.push(255u8);
        i += 1;
    }
    let mask = zui_abi.GlyphMask {
        font: fid,
        glyph_id: 42u32,
        width: 8,
        height: 8,
        bearing_x: 1,
        bearing_y: 7,
        pixels: px,
    };
    if !atlas.insert_mask(mask^) { return 1; }
    if atlas.entries.len() != 1 || !atlas.dirty { return 2; }
    let gen1 = atlas.generation;
    // Inserting same glyph again is an idempotent hit (does not duplicate or advance gen)
    if !atlas.insert_mask(mask^) { return 3; }
    if atlas.entries.len() != 1 || atlas.generation != gen1 { return 4; }
    let idx = atlas.find_glyph(fid, 42u32);
    if idx != 0 { return 5; }

    let lease_a = zui_vk.GpuFrameLease {
        renderer_id: 10u64,
        device_id: 100u64,
        ticket_id: 7u64,
        generation: 1u64,
        slot_index: 0,
    };
    let lease_b = zui_vk.GpuFrameLease {
        renderer_id: 10u64,
        device_id: 100u64,
        ticket_id: 8u64,
        generation: 2u64,
        slot_index: 1,
    };

    // CPU packing (`CpuOnly`) MUST NOT claim GPU readiness for ANY lease!
    if atlas.find_committed_gpu_glyph(fid, 42u32) >= 0 { return 6; }
    if atlas.find_gpu_ready_for_lease(fid, 42u32, lease_a) >= 0 { return 61; }
    let e = atlas.entries.as_slice()[0];
    if !e.cpu_packed || !zui_vk.glyph_gpu_state_eq(e.gpu_state, zui_vk.GlyphGpuState.CpuOnly) { return 7; }
    if e.u1 <= e.u0 || e.v1 <= e.v0 { return 8; }

    // Transition CpuOnly -> PendingUpload owned by lease_a: visible ONLY to lease_a, NOT to lease_b or global committed!
    if atlas.mark_cpu_only_as_pending_upload(lease_a) != 1 { return 9; }
    if atlas.dirty || atlas.find_gpu_ready_for_lease(fid, 42u32, lease_a) != 0 { return 91; }
    if atlas.find_gpu_ready_for_lease(fid, 42u32, lease_b) >= 0 { return 92; }
    if atlas.find_committed_gpu_glyph(fid, 42u32) >= 0 { return 93; }

    // Wrong lease cannot revert or commit lease_a's PendingUpload!
    if atlas.revert_pending_upload_for_lease(lease_b) != 0 { return 94; }
    if atlas.commit_pending_upload_for_lease(lease_b) != 0 { return 95; }

    // Reverting with exact lease_a transitions PendingUpload -> CpuOnly!
    if atlas.revert_pending_upload_for_lease(lease_a) != 1 { return 10; }
    if !atlas.dirty || atlas.find_gpu_ready_for_lease(fid, 42u32, lease_a) >= 0 { return 101; }

    // Re-upload for lease_a then commit on fence completion -> GpuCommitted (visible to lease_b & global!)
    if atlas.mark_cpu_only_as_pending_upload(lease_a) != 1 { return 11; }
    if atlas.commit_pending_upload_for_lease(lease_a) != 1 { return 12; }
    if atlas.find_committed_gpu_glyph(fid, 42u32) != 0 { return 13; }
    if atlas.find_gpu_ready_for_lease(fid, 42u32, lease_b) != 0 { return 14; }
    return 0;
}

fn make_test_mask(font: zui_abi.FontFaceId, glyph_id: u32) -> zui_abi.GlyphMask {
    var px: Vec<u8> = Vec.new();
    var i: i64 = 0;
    while i < 64 {
        px.push(255u8);
        i += 1;
    }
    return zui_abi.GlyphMask {
        font: font,
        glyph_id: glyph_id,
        width: 8,
        height: 8,
        bearing_x: 1,
        bearing_y: 12,
        pixels: px,
    };
}

// Round-12 Fix 1: GPT-6 exact counterexample — 4,097 visible semi-transparent rects MUST NOT
// silently truncate to 4,096 while reporting valid; MUST fail closed with CapacityExceeded & 0 slots!
// Glyphs follow the exact same fail-closed principle.
pub fn test_r12_instance_overflow_rects_and_glyphs_fail_closed_zero_slots() -> i32 {
    var host = zui_vk.VulkanHostHarness.create(256u32, 256u32, "shaders/compiled");
    if !host.ready { host.destroy(); return 1; }
    var zui = host.create_borrowed_zui_renderer("shaders/compiled");
    if !zui.initialized { zui.destroy(); host.destroy(); return 2; }

    let semi = zui_abi.LinearRgba.from_straight(0.9f32, 0.2f32, 0.4f32, 0.5f32);

    // 1. Exact 4,097 visible semi-transparent rects -> CapacityExceeded, valid=false, 0 slots occupied!
    var dl_4097 = zui_2d.DrawList.new();
    var r: i64 = 0;
    while r < 4097 {
        dl_4097.fill_rect(zui_abi.RectF.new(8.0, 8.0, 32.0, 24.0), zui_abi.CornerRadiiF.zero(), semi);
        r += 1;
    }
    let p_over = zui.prepare_frame_before_pass(c_null(), dl_4097^, 256.0, 256.0, 1.0, 301u64, false);
    if p_over.valid || !zui_gfx.gpu_prepare_status_eq(p_over.status, zui_gfx.GpuPrepareStatus.CapacityExceeded) {
        zui.destroy(); host.destroy(); return 3;
    }
    if p_over.rect_instance_count != 0u32 || p_over.slot_index != -1 {
        zui.destroy(); host.destroy(); return 4;
    }
    if zui.occupied_slot_count() != 0 || zui.free_slot_count() != 3 {
        zui.destroy(); host.destroy(); return 5;
    }

    // 2. Exact 4,096 visible rects succeeds with 4,096 instances (boundary check), then cancels cleanly.
    var dl_4096 = zui_2d.DrawList.new();
    r = 0;
    while r < 4096 {
        dl_4096.fill_rect(zui_abi.RectF.new(8.0, 8.0, 32.0, 24.0), zui_abi.CornerRadiiF.zero(), semi);
        r += 1;
    }
    let p_exact = zui.prepare_frame_before_pass(c_null(), dl_4096^, 256.0, 256.0, 1.0, 302u64, false);
    if !p_exact.valid || !zui_gfx.gpu_prepare_status_eq(p_exact.status, zui_gfx.GpuPrepareStatus.Ready) {
        zui.destroy(); host.destroy(); return 6;
    }
    if p_exact.rect_instance_count != 4096u32 || p_exact.culled_ops != 0 || zui.occupied_slot_count() != 1 {
        zui.destroy(); host.destroy(); return 7;
    }
    if !zui.cancel_prepared_frame(p_exact.lease) || zui.occupied_slot_count() != 0 || zui.free_slot_count() != 3 {
        zui.destroy(); host.destroy(); return 8;
    }

    // 3. 4,097 visible glyphs -> CapacityExceeded BEFORE occupying any slot!
    var dl_g_over = zui_2d.DrawList.new();
    var placed: Vec<zui_abi.PlacedGlyph> = Vec.new();
    let fid = zui_abi.FontFaceId.new(1u64, 1u64);
    var gi: i64 = 0;
    while gi < 4097 {
        placed.push(zui_abi.PlacedGlyph {
            font: fid,
            glyph_id: 90u32,
            codepoint: 90u32, // 'Z'
            x: 0.0,
            y: 0.0,
            advance: 10.0,
            byte_start: 0,
            byte_end: 1,
            font_size_px: 18.0f32,
        });
        gi += 1;
    }
    dl_g_over.append_glyph_run(zui_abi.PointF.new(16.0, 40.0), placed.as_slice(), semi);
    let p_g_over = zui.prepare_frame_before_pass(c_null(), dl_g_over^, 256.0, 256.0, 1.0, 303u64, false);
    if p_g_over.valid || !zui_gfx.gpu_prepare_status_eq(p_g_over.status, zui_gfx.GpuPrepareStatus.CapacityExceeded) {
        zui.destroy(); host.destroy(); return 9;
    }
    if p_g_over.glyph_instance_count != 0u32 || zui.occupied_slot_count() != 0 || zui.free_slot_count() != 3 {
        zui.destroy(); host.destroy(); return 10;
    }

    zui.destroy();
    host.destroy();
    return 0;
}

// Round-12 Fix 2: GPT-6 exact counterexample — Cold atlas + 18px 'Z' glyph + allow_upload=true +
// prepass_cmd==null MUST return NeedsUpload (valid=false, gpu_ready_glyphs=0, uploads=0, 0 slots!),
// while allow_upload=false (borrowed-pass degrade mode) emits visible fallback (degraded=1, gpu_ready=0).
pub fn test_r12_cold_atlas_null_prepass_needs_upload_and_borrowed_degrade() -> i32 {
    var host = zui_vk.VulkanHostHarness.create(256u32, 256u32, "shaders/compiled");
    if !host.ready { host.destroy(); return 1; }
    var zui = host.create_borrowed_zui_renderer("shaders/compiled");
    if !zui.initialized { zui.destroy(); host.destroy(); return 2; }

    let fid = zui_abi.FontFaceId.new(7u64, 1u64);
    let white = zui_abi.LinearRgba.from_straight(1.0f32, 1.0f32, 1.0f32, 1.0f32);
    var dl = zui_2d.DrawList.new();
    let _ = dl.push_mask(make_test_mask(fid, 90u32));
    var placed: Vec<zui_abi.PlacedGlyph> = Vec.new();
    placed.push(zui_abi.PlacedGlyph {
        font: fid,
        glyph_id: 90u32,
        codepoint: 90u32, // 'Z'
        x: 0.0,
        y: 0.0,
        advance: 12.0,
        byte_start: 0,
        byte_end: 1,
        font_size_px: 18.0f32,
    });
    dl.append_glyph_run(zui_abi.PointF.new(24.0, 48.0), placed.as_slice(), white);

    // 1. Cold atlas + allow_upload=true + prepass_cmd==null -> NeedsUpload (NEVER valid=true with 1 glyph!)
    let p_null = zui.prepare_frame_before_pass(c_null(), dl^, 256.0, 256.0, 1.0, 401u64, true);
    if p_null.valid || !zui_gfx.gpu_prepare_status_eq(p_null.status, zui_gfx.GpuPrepareStatus.NeedsUpload) {
        zui.destroy(); host.destroy(); return 3;
    }
    if p_null.glyph_instance_count != 0u32 || p_null.gpu_ready_glyphs != 0u32
        || p_null.prepass_uploads_this_frame != 0u64 || p_null.degraded_missing_glyphs != 0u64
    {
        zui.destroy(); host.destroy(); return 4;
    }
    if zui.occupied_slot_count() != 0 || zui.free_slot_count() != 3 || zui.prepass_uploads_count != 0u64 {
        zui.destroy(); host.destroy(); return 5;
    }

    // 2. Cold atlas + allow_upload=false (borrowed-pass degrade mode) -> visible fallback box!
    let p_deg = zui.prepare_frame_before_pass(c_null(), dl^, 256.0, 256.0, 1.0, 402u64, false);
    if !p_deg.valid || !zui_gfx.gpu_prepare_status_eq(p_deg.status, zui_gfx.GpuPrepareStatus.Ready) {
        zui.destroy(); host.destroy(); return 6;
    }
    if p_deg.degraded_missing_glyphs != 1u64 || p_deg.gpu_ready_glyphs != 0u32 || p_deg.prepass_uploads_this_frame != 0u64 {
        zui.destroy(); host.destroy(); return 7;
    }
    if !zui.cancel_prepared_frame(p_deg.lease) || zui.occupied_slot_count() != 0 {
        zui.destroy(); host.destroy(); return 8;
    }

    // 3. Real non-null prepass command buffer uploads 'Z' and marks it GPU-ready; cancelling reverts readiness!
    let cmd = host.begin_prepass_cmd_buf();
    if cmd == c_null() { zui.destroy(); host.destroy(); return 9; }
    let p_up = zui.prepare_frame_before_pass(cmd, dl^, 256.0, 256.0, 1.0, 403u64, true);
    let _ = host.end_prepass_cmd_buf();
    if !p_up.valid || p_up.prepass_uploads_this_frame != 1u64
        || p_up.gpu_ready_glyphs != 1u32 || p_up.degraded_missing_glyphs != 0u64
        || !zui.is_atlas_staging_in_flight()
    {
        zui.destroy(); host.destroy(); return 10;
    }
    // Cancel before submit -> releases staging lock AND reverts 'Z' GPU readiness!
    if !zui.cancel_prepared_frame(p_up.lease) || zui.is_atlas_staging_in_flight() || zui.occupied_slot_count() != 0 {
        zui.destroy(); host.destroy(); return 11;
    }
    // Because the upload was cancelled and never executed on GPU, allow_upload=true + null cmd MUST still return NeedsUpload!
    let p_after_cancel = zui.prepare_frame_before_pass(c_null(), dl^, 256.0, 256.0, 1.0, 404u64, true);
    if p_after_cancel.valid || !zui_gfx.gpu_prepare_status_eq(p_after_cancel.status, zui_gfx.GpuPrepareStatus.NeedsUpload) {
        zui.destroy(); host.destroy(); return 12;
    }

    zui.destroy();
    host.destroy();
    return 0;
}

// Round-12 Fix 3: GPT-6 exact counterexamples — duplicate ticket 2 occupancy rejected BEFORE slot reservation,
// exact (device_id, ticket_id, generation, slot_index) lease verification, cancel_prepared_frame &
// on_submit_failed slot/staging release, and shared atlas staging in-flight concurrency lock!
pub fn test_r12_duplicate_ticket_exact_lease_cancel_submit_fail_and_staging_lock() -> i32 {
    var host = zui_vk.VulkanHostHarness.create(256u32, 256u32, "shaders/compiled");
    if !host.ready { host.destroy(); return 1; }
    var zui = host.create_borrowed_zui_renderer("shaders/compiled");
    if !zui.initialized { zui.destroy(); host.destroy(); return 2; }

    let white = zui_abi.LinearRgba.from_straight(1.0f32, 1.0f32, 1.0f32, 1.0f32);
    var dl_rect = zui_2d.DrawList.new();
    dl_rect.fill_rect(zui_abi.RectF.new(10.0, 10.0, 40.0, 40.0), zui_abi.CornerRadiiF.zero(), white);

    // 1. Duplicate ticket 2 prepared twice -> 2nd prepare rejected with DuplicateActiveTicket & 0 extra slots!
    let p2_first = zui.prepare_frame_before_pass(c_null(), dl_rect^, 256.0, 256.0, 1.0, 2u64, false);
    if !p2_first.valid || !p2_first.lease.is_valid() || zui.occupied_slot_count() != 1 || zui.free_slot_count() != 2 {
        zui.destroy(); host.destroy(); return 3;
    }
    let p2_dup = zui.prepare_frame_before_pass(c_null(), dl_rect^, 256.0, 256.0, 1.0, 2u64, false);
    if p2_dup.valid || !zui_gfx.gpu_prepare_status_eq(p2_dup.status, zui_gfx.GpuPrepareStatus.DuplicateActiveTicket) {
        zui.destroy(); host.destroy(); return 4;
    }
    if zui.occupied_slot_count() != 1 || zui.reserved_slot_count() != 1 || zui.free_slot_count() != 2 {
        zui.destroy(); host.destroy(); return 5;
    }

    // 2. Exact lease validation rejects wrong renderer_id / wrong device_id / wrong generation / wrong slot_index.
    var bad_rid = p2_first.lease;
    bad_rid.renderer_id = bad_rid.renderer_id +% 1u64;
    var bad_dev = p2_first.lease;
    bad_dev.device_id = bad_dev.device_id +% 1u64;
    var bad_gen = p2_first.lease;
    bad_gen.generation = bad_gen.generation +% 99u64;
    var bad_slot = p2_first.lease;
    bad_slot.slot_index = (bad_slot.slot_index + 1) % 3;
    if zui.cancel_prepared_frame(bad_rid)
        || zui.cancel_prepared_frame(bad_dev)
        || zui.cancel_prepared_frame(bad_gen)
        || zui.cancel_prepared_frame(bad_slot)
    {
        zui.destroy(); host.destroy(); return 6;
    }
    if zui.mark_frame_submitted(bad_gen) || zui.mark_frame_submitted(bad_rid) {
        zui.destroy(); host.destroy(); return 7;
    }

    // Submit with exact lease, verify duplicate ticket 2 STILL rejected while InFlight, then complete cleanly!
    if !zui.mark_frame_submitted(p2_first.lease) || zui.in_flight_slot_count() != 1 {
        zui.destroy(); host.destroy(); return 8;
    }
    let p2_dup_inflight = zui.prepare_frame_before_pass(c_null(), dl_rect^, 256.0, 256.0, 1.0, 2u64, false);
    if p2_dup_inflight.valid || !zui_gfx.gpu_prepare_status_eq(p2_dup_inflight.status, zui_gfx.GpuPrepareStatus.DuplicateActiveTicket) {
        zui.destroy(); host.destroy(); return 9;
    }
    // Cannot cancel an already-submitted InFlight lease!
    if zui.cancel_prepared_frame(p2_first.lease) {
        zui.destroy(); host.destroy(); return 10;
    }
    if !zui.on_host_fence_completed(p2_first.lease) || zui.occupied_slot_count() != 0 || zui.free_slot_count() != 3 {
        zui.destroy(); host.destroy(); return 11;
    }
    // Stale duplicate completion with old lease MUST fail!
    if zui.on_host_fence_completed(p2_first.lease) {
        zui.destroy(); host.destroy(); return 12;
    }

    // 3. `on_submit_failed(lease)` releases reserved slot AND atlas staging lock!
    let fid = zui_abi.FontFaceId.new(5u64, 1u64);
    var dl_g1 = zui_2d.DrawList.new();
    let _ = dl_g1.push_mask(make_test_mask(fid, 65u32)); // 'A'
    var g1_arr: Vec<zui_abi.PlacedGlyph> = Vec.new();
    g1_arr.push(zui_abi.PlacedGlyph {
        font: fid, glyph_id: 65u32, codepoint: 65u32,
        x: 0.0, y: 0.0, advance: 12.0, byte_start: 0, byte_end: 1, font_size_px: 18.0f32,
    });
    dl_g1.append_glyph_run(zui_abi.PointF.new(20.0, 40.0), g1_arr.as_slice(), white);

    let cmd1 = host.begin_prepass_cmd_buf();
    if cmd1 == c_null() { zui.destroy(); host.destroy(); return 13; }
    let p_sf = zui.prepare_frame_before_pass(cmd1, dl_g1^, 256.0, 256.0, 1.0, 501u64, true);
    let _ = host.end_prepass_cmd_buf();
    if !p_sf.valid || !zui.is_atlas_staging_in_flight() {
        zui.destroy(); host.destroy(); return 14;
    }
    if !zui.on_submit_failed(p_sf.lease) || zui.is_atlas_staging_in_flight() || zui.occupied_slot_count() != 0 {
        zui.destroy(); host.destroy(); return 15;
    }

    // 4. Shared atlas staging in-flight concurrency lock:
    //    Frame A (ticket 502) uploads glyph 'A' and goes InFlight -> staging is locked.
    //    Frame B (ticket 503) requesting a NEW glyph 'B' upload MUST fail with StagingBusy & 0 extra slots!
    let cmd2 = host.begin_prepass_cmd_buf();
    if cmd2 == c_null() { zui.destroy(); host.destroy(); return 16; }
    let p_a = zui.prepare_frame_before_pass(cmd2, dl_g1^, 256.0, 256.0, 1.0, 502u64, true);
    let _ = host.end_prepass_cmd_buf();
    if !p_a.valid || !zui.mark_frame_submitted(p_a.lease) || !zui.is_atlas_staging_in_flight() {
        zui.destroy(); host.destroy(); return 17;
    }

    var dl_g2 = zui_2d.DrawList.new();
    let _ = dl_g2.push_mask(make_test_mask(fid, 66u32)); // 'B'
    var g2_arr: Vec<zui_abi.PlacedGlyph> = Vec.new();
    g2_arr.push(zui_abi.PlacedGlyph {
        font: fid, glyph_id: 66u32, codepoint: 66u32,
        x: 0.0, y: 0.0, advance: 12.0, byte_start: 0, byte_end: 1, font_size_px: 18.0f32,
    });
    dl_g2.append_glyph_run(zui_abi.PointF.new(40.0, 40.0), g2_arr.as_slice(), white);

    let cmd3 = host.begin_prepass_cmd_buf();
    if cmd3 == c_null() { zui.destroy(); host.destroy(); return 18; }
    let p_b_busy = zui.prepare_frame_before_pass(cmd3, dl_g2^, 256.0, 256.0, 1.0, 503u64, true);
    let _ = host.end_prepass_cmd_buf();
    if p_b_busy.valid || !zui_gfx.gpu_prepare_status_eq(p_b_busy.status, zui_gfx.GpuPrepareStatus.StagingBusy) {
        zui.destroy(); host.destroy(); return 19;
    }
    if zui.occupied_slot_count() != 1 || zui.free_slot_count() != 2 {
        zui.destroy(); host.destroy(); return 20;
    }

    // Wait-failure recovery helper calls vkDeviceWaitIdle and safely reclaims Frame A + unlocks staging!
    if !host.handle_wait_for_fences_failure(zui~, p_a.lease) {
        zui.destroy(); host.destroy(); return 21;
    }
    if zui.is_atlas_staging_in_flight() || zui.occupied_slot_count() != 0 {
        zui.destroy(); host.destroy(); return 22;
    }

    // Now Frame B (ticket 503) uploading glyph 'B' succeeds cleanly!
    let cmd4 = host.begin_prepass_cmd_buf();
    if cmd4 == c_null() { zui.destroy(); host.destroy(); return 23; }
    let p_b_ok = zui.prepare_frame_before_pass(cmd4, dl_g2^, 256.0, 256.0, 1.0, 503u64, true);
    let _ = host.end_prepass_cmd_buf();
    if !p_b_ok.valid || p_b_ok.prepass_uploads_this_frame != 1u64 || p_b_ok.gpu_ready_glyphs != 1u32 {
        zui.destroy(); host.destroy(); return 24;
    }
    if !zui.cancel_prepared_frame(p_b_ok.lease) || zui.occupied_slot_count() != 0 {
        zui.destroy(); host.destroy(); return 25;
    }

    zui.destroy();
    host.destroy();
    return 0;
}

// Round-13 Fix 1: GPT-6 exact counterexample — Multiple renderers on the SAME VkDevice!
// Renderer A and Renderer B both prepare ticket 42 -> same device_id, slot_index=0, generation=1,
// BUT distinct monotonic renderer_id! Renderer B MUST reject lease_from_A across all APIs, keep A intact,
// succeed on lease_from_B, and destroying + recreating Renderer C gets a strictly new renderer_id!
pub fn test_r13_cross_renderer_lease_isolation_and_recreate() -> i32 {
    var host = zui_vk.VulkanHostHarness.create(256u32, 256u32, "shaders/compiled");
    if !host.ready { host.destroy(); return 1; }

    var r_a = host.create_borrowed_zui_renderer("shaders/compiled");
    var r_b = host.create_borrowed_zui_renderer("shaders/compiled");
    if !r_a.initialized || !r_b.initialized {
        r_a.destroy(); r_b.destroy(); host.destroy(); return 2;
    }
    // Same VkDevice, strictly distinct monotonic renderer_ids!
    if r_a.device_id != r_b.device_id || r_a.renderer_id == 0u64 || r_b.renderer_id == 0u64 || r_a.renderer_id == r_b.renderer_id {
        r_a.destroy(); r_b.destroy(); host.destroy(); return 3;
    }

    let white = zui_abi.LinearRgba.from_straight(1.0f32, 1.0f32, 1.0f32, 1.0f32);
    var dl = zui_2d.DrawList.new();
    dl.fill_rect(zui_abi.RectF.new(12.0, 12.0, 48.0, 32.0), zui_abi.CornerRadiiF.zero(), white);

    // Both Renderer A and Renderer B prepare ticket 42 -> identical (device_id, ticket_id=42, slot=0, gen=1)
    let p_a = r_a.prepare_frame_before_pass(c_null(), dl^, 256.0, 256.0, 1.0, 42u64, false);
    let p_b = r_b.prepare_frame_before_pass(c_null(), dl^, 256.0, 256.0, 1.0, 42u64, false);
    if !p_a.valid || !p_b.valid {
        r_a.destroy(); r_b.destroy(); host.destroy(); return 4;
    }
    if p_a.lease.device_id != p_b.lease.device_id
        || p_a.lease.slot_index != p_b.lease.slot_index
        || p_a.lease.generation != p_b.lease.generation
        || p_a.lease.ticket_id != p_b.lease.ticket_id
        || p_a.lease.renderer_id == p_b.lease.renderer_id
    {
        r_a.destroy(); r_b.destroy(); host.destroy(); return 5;
    }

    // Renderer B calling cancel / submit_failed / mark_frame_submitted / record with lease_from_A MUST FAIL!
    if r_b.cancel_prepared_frame(p_a.lease)
        || r_b.on_submit_failed(p_a.lease)
        || r_b.mark_frame_submitted(p_a.lease)
        || r_b.on_host_fence_completed(p_a.lease)
    {
        r_a.destroy(); r_b.destroy(); host.destroy(); return 6;
    }
    let cmd = host.begin_prepass_cmd_buf();
    if cmd == c_null() { r_a.destroy(); r_b.destroy(); host.destroy(); return 7; }
    if r_b.record_into_borrowed_render_pass(cmd, 256u32, 256u32, p_a^) {
        let _ = host.end_prepass_cmd_buf();
        r_a.destroy(); r_b.destroy(); host.destroy(); return 8;
    }
    let _ = host.end_prepass_cmd_buf();

    // Renderer A and Renderer B slots BOTH remain intact; Renderer B cancelling its OWN lease_from_B SUCCEEDS!
    if r_a.reserved_slot_count() != 1 || r_b.reserved_slot_count() != 1 {
        r_a.destroy(); r_b.destroy(); host.destroy(); return 9;
    }
    if !r_b.cancel_prepared_frame(p_b.lease) || r_b.occupied_slot_count() != 0 {
        r_a.destroy(); r_b.destroy(); host.destroy(); return 10;
    }
    // Renderer A submits & completes its own lease; Renderer B cannot complete A's in-flight lease!
    if !r_a.mark_frame_submitted(p_a.lease) || r_a.in_flight_slot_count() != 1 {
        r_a.destroy(); r_b.destroy(); host.destroy(); return 11;
    }
    if r_b.on_host_fence_completed(p_a.lease) {
        r_a.destroy(); r_b.destroy(); host.destroy(); return 12;
    }
    if !r_a.on_host_fence_completed(p_a.lease) || r_a.occupied_slot_count() != 0 {
        r_a.destroy(); r_b.destroy(); host.destroy(); return 13;
    }

    let rid_a = r_a.renderer_id;
    let rid_b = r_b.renderer_id;
    r_a.destroy();
    r_b.destroy();

    // Destroy + recreate Renderer C on the SAME host/VkDevice -> strictly new renderer_id!
    var r_c = host.create_borrowed_zui_renderer("shaders/compiled");
    if !r_c.initialized || r_c.renderer_id == rid_a || r_c.renderer_id == rid_b || r_c.renderer_id <= rid_b {
        r_c.destroy(); host.destroy(); return 14;
    }
    let p_c = r_c.prepare_frame_before_pass(c_null(), dl^, 256.0, 256.0, 1.0, 42u64, false);
    if !p_c.valid {
        r_c.destroy(); host.destroy(); return 15;
    }
    // Old leases from destroyed Renderer A and Renderer B MUST be rejected by Renderer C!
    if r_c.cancel_prepared_frame(p_a.lease)
        || r_c.cancel_prepared_frame(p_b.lease)
        || r_c.mark_frame_submitted(p_a.lease)
        || r_c.mark_frame_submitted(p_b.lease)
    {
        r_c.destroy(); host.destroy(); return 16;
    }
    if !r_c.cancel_prepared_frame(p_c.lease) || r_c.occupied_slot_count() != 0 {
        r_c.destroy(); host.destroy(); return 17;
    }

    r_c.destroy();
    host.destroy();
    return 0;
}

// Round-13 Fix 2: GPT-6 exact counterexample — Reused ticket 23 rejects stale lease completion & submit!
// Complete ticket 23 (`lease_old`), reuse ticket 23 (`lease_new`, in-flight) -> stale `lease_old` MUST fail
// on both `on_host_fence_completed` and `mark_frame_submitted`, keeping `lease_new` in-flight until completed
// with its exact `lease_new`! (No bare ticket_id shortcut exists anywhere in the API.)
pub fn test_r13_reused_ticket_rejects_stale_lease_completion_and_submit() -> i32 {
    var host = zui_vk.VulkanHostHarness.create(256u32, 256u32, "shaders/compiled");
    if !host.ready { host.destroy(); return 1; }
    var zui = host.create_borrowed_zui_renderer("shaders/compiled");
    if !zui.initialized { zui.destroy(); host.destroy(); return 2; }

    let white = zui_abi.LinearRgba.from_straight(1.0f32, 1.0f32, 1.0f32, 1.0f32);
    var dl = zui_2d.DrawList.new();
    dl.fill_rect(zui_abi.RectF.new(10.0, 10.0, 40.0, 40.0), zui_abi.CornerRadiiF.zero(), white);

    // 1. First lifecycle of ticket 23 -> submit & complete cleanly
    let p_old = zui.prepare_frame_before_pass(c_null(), dl^, 256.0, 256.0, 1.0, 23u64, false);
    if !p_old.valid || !zui.mark_frame_submitted(p_old.lease) || !zui.on_host_fence_completed(p_old.lease) {
        zui.destroy(); host.destroy(); return 3;
    }
    if zui.in_flight_slot_count() != 0 || zui.completed_frames != 1u64 {
        zui.destroy(); host.destroy(); return 4;
    }

    // 2. Reuse ticket 23 -> same slot_index (0), strictly higher generation!
    let p_new = zui.prepare_frame_before_pass(c_null(), dl^, 256.0, 256.0, 1.0, 23u64, false);
    if !p_new.valid || p_new.lease.slot_index != p_old.lease.slot_index || p_new.lease.generation <= p_old.lease.generation {
        zui.destroy(); host.destroy(); return 5;
    }

    // While p_new is Reserved: stale p_old.lease MUST fail on submit, cancel, submit_failed, and complete!
    if zui.mark_frame_submitted(p_old.lease)
        || zui.cancel_prepared_frame(p_old.lease)
        || zui.on_submit_failed(p_old.lease)
        || zui.on_host_fence_completed(p_old.lease)
    {
        zui.destroy(); host.destroy(); return 6;
    }
    if zui.reserved_slot_count() != 1 || zui.in_flight_slot_count() != 0 {
        zui.destroy(); host.destroy(); return 7;
    }

    // Submit p_new with its exact lease -> InFlight == 1
    if !zui.mark_frame_submitted(p_new.lease) || zui.in_flight_slot_count() != 1 {
        zui.destroy(); host.destroy(); return 8;
    }

    // While p_new is InFlight: stale p_old.lease MUST fail on BOTH on_host_fence_completed AND mark_frame_submitted!
    if zui.on_host_fence_completed(p_old.lease) || zui.mark_frame_submitted(p_old.lease) {
        zui.destroy(); host.destroy(); return 9;
    }
    if zui.in_flight_slot_count() != 1 || zui.completed_frames != 1u64 {
        zui.destroy(); host.destroy(); return 10;
    }

    // Completing with exact p_new.lease SUCCEEDS!
    if !zui.on_host_fence_completed(p_new.lease) || zui.in_flight_slot_count() != 0 || zui.free_slot_count() != 3 || zui.completed_frames != 2u64 {
        zui.destroy(); host.destroy(); return 11;
    }

    zui.destroy();
    host.destroy();
    return 0;
}

// Round-13 Fix 3: GPT-6 exact counterexample — Three-state cross-frame atlas readiness isolation!
// Frame A (ticket 7) records 18px 'Z' pre-pass upload WITHOUT submitting -> 'Z' is PendingUpload (owned by A).
// Frame B (ticket 8, allow_upload=false) MUST NOT see 'Z' as gpu_ready -> degrades (gpu_ready=0, degraded=1, uploads=0)!
// Frame B2 (ticket 9, allow_upload=true) MUST return StagingBusy (valid=false, 0 extra slots)!
// Cancelling Frame A reverts 'Z' -> CpuOnly & unlocks staging without breaking Frame B!
// Only AFTER Frame C (ticket 10) uploads, submits, AND completes fence (`on_host_fence_completed`) does 'Z'
// transition to `GpuCommitted`, letting Frame D (ticket 11, allow_upload=false) draw gpu_ready=1, degraded=0!
pub fn test_r13_unsubmitted_prepass_upload_isolated_until_fence_commit() -> i32 {
    var host = zui_vk.VulkanHostHarness.create(256u32, 256u32, "shaders/compiled");
    if !host.ready { host.destroy(); return 1; }
    var zui = host.create_borrowed_zui_renderer("shaders/compiled");
    if !zui.initialized { zui.destroy(); host.destroy(); return 2; }

    let fid = zui_abi.FontFaceId.new(9u64, 1u64);
    let white = zui_abi.LinearRgba.from_straight(1.0f32, 1.0f32, 1.0f32, 1.0f32);
    var dl = zui_2d.DrawList.new();
    let _ = dl.push_mask(make_test_mask(fid, 90u32)); // 18px 'Z'
    var placed: Vec<zui_abi.PlacedGlyph> = Vec.new();
    placed.push(zui_abi.PlacedGlyph {
        font: fid,
        glyph_id: 90u32,
        codepoint: 90u32, // 'Z'
        x: 0.0,
        y: 0.0,
        advance: 12.0,
        byte_start: 0,
        byte_end: 1,
        font_size_px: 18.0f32,
    });
    dl.append_glyph_run(zui_abi.PointF.new(24.0, 48.0), placed.as_slice(), white);

    // 1. Frame A (ticket 7) records pre-pass upload for 18px 'Z' and ends recording WITHOUT submitting!
    let cmd_a = host.begin_prepass_cmd_buf();
    if cmd_a == c_null() { zui.destroy(); host.destroy(); return 3; }
    let p_a = zui.prepare_frame_before_pass(cmd_a, dl^, 256.0, 256.0, 1.0, 7u64, true);
    let _ = host.end_prepass_cmd_buf();
    if !p_a.valid || p_a.prepass_uploads_this_frame != 1u64 || p_a.gpu_ready_glyphs != 1u32 || p_a.degraded_missing_glyphs != 0u64 {
        zui.destroy(); host.destroy(); return 4;
    }
    if !zui.is_atlas_staging_in_flight() || zui.occupied_slot_count() != 1 {
        zui.destroy(); host.destroy(); return 5;
    }

    // 2. Frame B (ticket 8, allow_upload=false, no pre-pass) MUST NOT see Frame A's uncommitted 'Z' as ready!
    let p_b = zui.prepare_frame_before_pass(c_null(), dl^, 256.0, 256.0, 1.0, 8u64, false);
    if !p_b.valid || p_b.gpu_ready_glyphs != 0u32 || p_b.degraded_missing_glyphs != 1u64 || p_b.prepass_uploads_this_frame != 0u64 {
        zui.destroy(); host.destroy(); return 6;
    }
    if zui.occupied_slot_count() != 2 {
        zui.destroy(); host.destroy(); return 7;
    }

    // 3. Frame B2 (ticket 9, allow_upload=true, with pre-pass) MUST return StagingBusy & occupy 0 extra slots!
    let cmd_b2 = host.begin_prepass_cmd_buf();
    if cmd_b2 == c_null() { zui.destroy(); host.destroy(); return 8; }
    let p_b2 = zui.prepare_frame_before_pass(cmd_b2, dl^, 256.0, 256.0, 1.0, 9u64, true);
    let _ = host.end_prepass_cmd_buf();
    if p_b2.valid || !zui_gfx.gpu_prepare_status_eq(p_b2.status, zui_gfx.GpuPrepareStatus.StagingBusy) {
        zui.destroy(); host.destroy(); return 9;
    }
    if zui.occupied_slot_count() != 2 {
        zui.destroy(); host.destroy(); return 10;
    }

    // Also verify allow_upload=true + null prepass_cmd returns NeedsUpload & 0 extra slots!
    let p_b3 = zui.prepare_frame_before_pass(c_null(), dl^, 256.0, 256.0, 1.0, 9u64, true);
    if p_b3.valid || !zui_gfx.gpu_prepare_status_eq(p_b3.status, zui_gfx.GpuPrepareStatus.NeedsUpload) || zui.occupied_slot_count() != 2 {
        zui.destroy(); host.destroy(); return 11;
    }

    // 4. Cancel Frame A -> 'Z' reverts PendingUpload -> CpuOnly & staging unlocks; Frame B never depended on A!
    if !zui.cancel_prepared_frame(p_a.lease) || zui.is_atlas_staging_in_flight() || zui.occupied_slot_count() != 1 {
        zui.destroy(); host.destroy(); return 12;
    }
    if !zui.cancel_prepared_frame(p_b.lease) || zui.occupied_slot_count() != 0 {
        zui.destroy(); host.destroy(); return 13;
    }

    // 5. Frame C (ticket 10) records pre-pass upload, submits, and completes fence -> 'Z' becomes GpuCommitted!
    let cmd_c = host.begin_prepass_cmd_buf();
    if cmd_c == c_null() { zui.destroy(); host.destroy(); return 14; }
    let p_c = zui.prepare_frame_before_pass(cmd_c, dl^, 256.0, 256.0, 1.0, 10u64, true);
    let _ = host.end_prepass_cmd_buf();
    if !p_c.valid || p_c.prepass_uploads_this_frame != 1u64 || p_c.gpu_ready_glyphs != 1u32 || p_c.degraded_missing_glyphs != 0u64 {
        zui.destroy(); host.destroy(); return 15;
    }
    if !zui.mark_frame_submitted(p_c.lease) || !zui.is_atlas_staging_in_flight() {
        zui.destroy(); host.destroy(); return 16;
    }

    // Even while Frame C is InFlight (fence NOT yet completed), another allow_upload=false frame STILL degrades!
    let p_mid = zui.prepare_frame_before_pass(c_null(), dl^, 256.0, 256.0, 1.0, 11u64, false);
    if !p_mid.valid || p_mid.gpu_ready_glyphs != 0u32 || p_mid.degraded_missing_glyphs != 1u64 || p_mid.prepass_uploads_this_frame != 0u64 {
        zui.destroy(); host.destroy(); return 17;
    }
    if !zui.cancel_prepared_frame(p_mid.lease) {
        zui.destroy(); host.destroy(); return 18;
    }

    // Now complete Frame C's fence -> promotes 'Z' to GpuCommitted & unlocks staging!
    if !zui.on_host_fence_completed(p_c.lease) || zui.is_atlas_staging_in_flight() || zui.occupied_slot_count() != 0 {
        zui.destroy(); host.destroy(); return 19;
    }

    // 6. Frame D (ticket 11, allow_upload=false, no pre-pass) NOW sees 'Z' as GpuCommitted!
    let p_d = zui.prepare_frame_before_pass(c_null(), dl^, 256.0, 256.0, 1.0, 11u64, false);
    if !p_d.valid || p_d.gpu_ready_glyphs != 1u32 || p_d.degraded_missing_glyphs != 0u64 || p_d.prepass_uploads_this_frame != 0u64 {
        zui.destroy(); host.destroy(); return 20;
    }
    if !zui.cancel_prepared_frame(p_d.lease) || zui.occupied_slot_count() != 0 {
        zui.destroy(); host.destroy(); return 21;
    }

    zui.destroy();
    host.destroy();
    return 0;
}


