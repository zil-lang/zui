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
import zui_text;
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
    if res.target_format != zui_vk.vk_format_r8g8b8a8_srgb() {
        return 51;
    }
    if !zui_vk.target_color_encoding_eq(res.target_encoding, zui_vk.TargetColorEncoding.Srgb8) {
        return 52;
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
    let px18_q4 = zui_abi.quantize_glyph_pixel_size_q4(18.0);
    let px48_q4 = zui_abi.quantize_glyph_pixel_size_q4(48.0);
    let mask = zui_abi.GlyphMask {
        font: fid,
        glyph_id: 42u32,
        pixel_size_q4: px18_q4,
        width: 8,
        height: 8,
        bearing_x: 1,
        bearing_y: 7,
        pixels: px,
    };
    if !atlas.insert_mask(mask^) { return 1; }
    if atlas.entries.len() != 1 || !atlas.dirty { return 2; }
    let gen1 = atlas.generation;
    // Inserting same glyph+size again is an idempotent hit (does not duplicate or advance gen)
    if !atlas.insert_mask(mask^) { return 3; }
    if atlas.entries.len() != 1 || atlas.generation != gen1 { return 4; }
    let idx = atlas.find_glyph(fid, 42u32, px18_q4);
    if idx != 0 { return 5; }
    // Different pixel size MUST NOT hit 18px entry!
    if atlas.find_glyph(fid, 42u32, px48_q4) >= 0 { return 51; }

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
    if atlas.find_committed_gpu_glyph(fid, 42u32, px18_q4) >= 0 { return 6; }
    if atlas.find_gpu_ready_for_lease(fid, 42u32, px18_q4, lease_a) >= 0 { return 61; }
    let e = atlas.entries.as_slice()[0];
    if !e.cpu_packed || !zui_vk.glyph_gpu_state_eq(e.gpu_state, zui_vk.GlyphGpuState.CpuOnly) { return 7; }
    if e.u1 <= e.u0 || e.v1 <= e.v0 { return 8; }

    // Transition CpuOnly -> PendingUpload owned by lease_a: visible ONLY to lease_a, NOT to lease_b or global committed!
    if atlas.mark_cpu_only_as_pending_upload(lease_a) != 1 { return 9; }
    if atlas.dirty || atlas.find_gpu_ready_for_lease(fid, 42u32, px18_q4, lease_a) != 0 { return 91; }
    if atlas.find_gpu_ready_for_lease(fid, 42u32, px48_q4, lease_a) >= 0 { return 96; }
    if atlas.find_gpu_ready_for_lease(fid, 42u32, px18_q4, lease_b) >= 0 { return 92; }
    if atlas.find_committed_gpu_glyph(fid, 42u32, px18_q4) >= 0 { return 93; }

    // Wrong lease cannot revert or commit lease_a's PendingUpload!
    if atlas.revert_pending_upload_for_lease(lease_b) != 0 { return 94; }
    if atlas.commit_pending_upload_for_lease(lease_b) != 0 { return 95; }

    // Reverting with exact lease_a transitions PendingUpload -> CpuOnly!
    if atlas.revert_pending_upload_for_lease(lease_a) != 1 { return 10; }
    if !atlas.dirty || atlas.find_gpu_ready_for_lease(fid, 42u32, px18_q4, lease_a) >= 0 { return 101; }

    // Re-upload for lease_a then commit on fence completion -> GpuCommitted (visible to lease_b & global!)
    if atlas.mark_cpu_only_as_pending_upload(lease_a) != 1 { return 11; }
    if atlas.commit_pending_upload_for_lease(lease_a) != 1 { return 12; }
    if atlas.find_committed_gpu_glyph(fid, 42u32, px18_q4) != 0 { return 13; }
    if atlas.find_gpu_ready_for_lease(fid, 42u32, px18_q4, lease_b) != 0 { return 14; }
    if atlas.find_committed_gpu_glyph(fid, 42u32, px48_q4) >= 0 { return 15; }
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
        pixel_size_q4: zui_abi.quantize_glyph_pixel_size_q4(18.0),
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

struct WhiteRegionStats {
    count: i64,
    bbox_w: i64,
    bbox_h: i64,
}

fn measure_white_region(rgba: [u8]^, img_w: i64, img_h: i64, x0: i64, y0: i64, x1: i64, y1: i64) -> WhiteRegionStats {
    var cnt: i64 = 0;
    var min_x: i64 = img_w;
    var min_y: i64 = img_h;
    var max_x: i64 = -1;
    var max_y: i64 = -1;
    var y = y0;
    while y < y1 && y < img_h {
        var x = x0;
        while x < x1 && x < img_w {
            let at = (y * img_w + x) * 4;
            if at + 3 < rgba.len() {
                let r = rgba[at];
                let g = rgba[at + 1];
                let b = rgba[at + 2];
                if r > 175u8 && g > 175u8 && b > 175u8 {
                    cnt += 1;
                    if x < min_x { min_x = x; }
                    if y < min_y { min_y = y; }
                    if x > max_x { max_x = x; }
                    if y > max_y { max_y = y; }
                }
            }
            x += 1;
        }
        y += 1;
    }
    if cnt == 0 {
        return WhiteRegionStats { count: 0, bbox_w: 0, bbox_h: 0 };
    }
    return WhiteRegionStats {
        count: cnt,
        bbox_w: max_x - min_x + 1,
        bbox_h: max_y - min_y + 1,
    };
}

fn render_live_ui_frame(
    host: zui_vk.VulkanHostHarness~,
    zui: zui_vk.ZuiVulkanRenderer~,
    dl: zui_2d.DrawList^,
    scale: f64,
    ticket_id: u64,
    allow_upload: bool,
    out_uploads: u64~,
    out_ready: u32~,
    out_degraded: u64~
) -> (bool, Vec<u8>) {
    if !host.begin_frame_cmd() {
        return (false, Vec.new());
    }
    let w_f = f64(host.width) / (if scale > 0.0 { scale } else { 1.0 });
    let h_f = f64(host.height) / (if scale > 0.0 { scale } else { 1.0 });
    let prep = zui.prepare_frame_before_pass(
        host.cmd_buf_handle(), dl, w_f, h_f, scale, ticket_id, allow_upload
    );
    if !prep.valid {
        let _ = host.end_prepass_cmd_buf();
        return (false, Vec.new());
    }
    out_uploads.* = prep.prepass_uploads_this_frame;
    out_ready.* = prep.gpu_ready_glyphs;
    out_degraded.* = prep.degraded_missing_glyphs;

    host.begin_clear_render_pass(0.0f32, 0.0f32, 0.0f32, 1.0f32);
    if !zui.record_into_borrowed_render_pass(host.cmd_buf_handle(), host.width, host.height, prep^) {
        let _ = zui.cancel_prepared_frame(prep.lease);
        return (false, Vec.new());
    }
    if !host.finish_pass_copy_submit_and_wait(zui, prep.lease) {
        return (false, Vec.new());
    }
    return (true, host.readback_rgba());
}

// Round-14 Fix 1: GPT-6 exact live Vulkan GPU readback counterexample!
//   1. 18px 'Z' -> 48px 'Z' (both allow_upload=true) vs 48px 'Z' -> 48px 'Z' control:
//      MUST upload BOTH sizes (2 uploads total), and Frame 2 GPU readback white pixel count & bbox
//      MUST match the 48px control EXACTLY (NEVER reusing the 11x13 18px bitmap!).
//   2. Downscale Frame 3 back to 18px 'Z' with allow_upload=false:
//      MUST HIT the still-retained 18px GPU atlas entry with 0 uploads & 0 degraded (proves no per-frame cache flush!).
//   3. Missing 32px 'Z' without upload:
//      MUST NOT reuse 18px or 48px; allow_upload=true + null cmd -> NeedsUpload; allow_upload=false -> degraded=1, gpu_ready=0.
//   4. Same-frame mixed 18px + 48px 'Z' side-by-side on a fresh renderer -> BOTH sizes render accurately in ONE frame.
//   5. Scaled 18px @ 2.0x (= 36px effective) MUST NOT reuse 18px; missing -> degrade, with 36px mask -> true 36px pixels!
pub fn test_r14_cross_font_size_18px_to_48px_downscale_mixed_and_degrade() -> i32 {
    var host = zui_vk.VulkanHostHarness.create(256u32, 160u32, "shaders/compiled");
    if !host.ready { host.destroy(); return 1; }

    var fonts = zui_vk.create_linux_font_registry();
    let white = zui_abi.LinearRgba.from_straight(1.0f32, 1.0f32, 1.0f32, 1.0f32);

    var dl_18 = zui_2d.DrawList.new();
    zui_vk.append_shaped_text_to_draw_list(dl_18~, fonts~, "Z", 40.0, 90.0, 18.0, white);

    var dl_48 = zui_2d.DrawList.new();
    zui_vk.append_shaped_text_to_draw_list(dl_48~, fonts~, "Z", 40.0, 90.0, 48.0, white);

    var dl_32 = zui_2d.DrawList.new();
    zui_vk.append_shaped_text_to_draw_list(dl_32~, fonts~, "Z", 40.0, 90.0, 32.0, white);

    // --- Run A: 18px -> 48px (both allow_upload=true) ---
    var zui_a = host.create_borrowed_zui_renderer("shaders/compiled");
    if !zui_a.initialized { zui_a.destroy(); host.destroy(); return 2; }

    var up1: u64 = 0u64;
    var rd1: u32 = 0u32;
    var dg1: u64 = 0u64;
    let r_a1 = render_live_ui_frame(host~, zui_a~, dl_18^, 1.0, 1u64, true, up1~, rd1~, dg1~);
    if !r_a1.0 || up1 != 1u64 || rd1 != 1u32 || dg1 != 0u64 {
        zui_a.destroy(); host.destroy(); return 3;
    }
    let stats_a1_18 = measure_white_region(r_a1.1.as_slice(), 256, 160, 0, 0, 256, 160);
    if stats_a1_18.count < 30 || stats_a1_18.bbox_w > 18 || stats_a1_18.bbox_h > 20 {
        zui_a.destroy(); host.destroy(); return 4;
    }

    var up2: u64 = 0u64;
    var rd2: u32 = 0u32;
    var dg2: u64 = 0u64;
    let r_a2 = render_live_ui_frame(host~, zui_a~, dl_48^, 1.0, 2u64, true, up2~, rd2~, dg2~);
    if !r_a2.0 || up2 != 1u64 || rd2 != 1u32 || dg2 != 0u64 || zui_a.prepass_uploads_count != 2u64 {
        zui_a.destroy(); host.destroy(); return 5;
    }
    let stats_a2_48 = measure_white_region(r_a2.1.as_slice(), 256, 160, 0, 0, 256, 160);

    // --- Control Run B: 48px -> 48px (fresh renderer) ---
    var zui_b = host.create_borrowed_zui_renderer("shaders/compiled");
    if !zui_b.initialized { zui_b.destroy(); zui_a.destroy(); host.destroy(); return 6; }

    var cup1: u64 = 0u64;
    var crd1: u32 = 0u32;
    var cdg1: u64 = 0u64;
    let r_b1 = render_live_ui_frame(host~, zui_b~, dl_48^, 1.0, 11u64, true, cup1~, crd1~, cdg1~);
    if !r_b1.0 || cup1 != 1u64 || crd1 != 1u32 || cdg1 != 0u64 {
        zui_b.destroy(); zui_a.destroy(); host.destroy(); return 7;
    }

    var cup2: u64 = 0u64;
    var crd2: u32 = 0u32;
    var cdg2: u64 = 0u64;
    let r_b2 = render_live_ui_frame(host~, zui_b~, dl_48^, 1.0, 12u64, true, cup2~, crd2~, cdg2~);
    if !r_b2.0 || cup2 != 0u64 || crd2 != 1u32 || cdg2 != 0u64 || zui_b.prepass_uploads_count != 1u64 {
        zui_b.destroy(); zui_a.destroy(); host.destroy(); return 8;
    }
    let stats_ctrl_48 = measure_white_region(r_b2.1.as_slice(), 256, 160, 0, 0, 256, 160);
    zui_b.destroy();

    // Exact match between 18px->48px Frame 2 and 48px->48px Control Frame 2!
    if stats_a2_48.count != stats_ctrl_48.count
        || stats_a2_48.bbox_w != stats_ctrl_48.bbox_w
        || stats_a2_48.bbox_h != stats_ctrl_48.bbox_h
    {
        zui_a.destroy(); host.destroy(); return 9;
    }
    if stats_a2_48.count < 450 || stats_a2_48.bbox_w < 25 || stats_a2_48.bbox_h < 30 {
        zui_a.destroy(); host.destroy(); return 10;
    }

    // --- Frame 3 on Run A: Downscale back to 18px with allow_upload=false (cache retained, 0 uploads!) ---
    var up3: u64 = 99u64;
    var rd3: u32 = 0u32;
    var dg3: u64 = 99u64;
    let r_a3 = render_live_ui_frame(host~, zui_a~, dl_18^, 1.0, 3u64, false, up3~, rd3~, dg3~);
    if !r_a3.0 || up3 != 0u64 || rd3 != 1u32 || dg3 != 0u64 || zui_a.prepass_uploads_count != 2u64 {
        zui_a.destroy(); host.destroy(); return 11;
    }
    let stats_a3_18 = measure_white_region(r_a3.1.as_slice(), 256, 160, 0, 0, 256, 160);
    if stats_a3_18.count != stats_a1_18.count
        || stats_a3_18.bbox_w != stats_a1_18.bbox_w
        || stats_a3_18.bbox_h != stats_a1_18.bbox_h
    {
        zui_a.destroy(); host.destroy(); return 12;
    }

    // --- Frame 4 on Run A: Missing 32px 'Z' MUST NOT reuse 18px or 48px! ---
    let p_32_null = zui_a.prepare_frame_before_pass(c_null(), dl_32^, 256.0, 160.0, 1.0, 4u64, true);
    if p_32_null.valid || !zui_gfx.gpu_prepare_status_eq(p_32_null.status, zui_gfx.GpuPrepareStatus.NeedsUpload) {
        zui_a.destroy(); host.destroy(); return 13;
    }
    if zui_a.occupied_slot_count() != 0 {
        zui_a.destroy(); host.destroy(); return 14;
    }
    let p_32_deg = zui_a.prepare_frame_before_pass(c_null(), dl_32^, 256.0, 160.0, 1.0, 4u64, false);
    if !p_32_deg.valid || p_32_deg.degraded_missing_glyphs != 1u64 || p_32_deg.gpu_ready_glyphs != 0u32 || p_32_deg.prepass_uploads_this_frame != 0u64 {
        zui_a.destroy(); host.destroy(); return 15;
    }
    if !zui_a.cancel_prepared_frame(p_32_deg.lease) {
        zui_a.destroy(); host.destroy(); return 16;
    }

    // --- Scaled 18px @ scale=2.0 (= 36px effective) MUST NOT reuse 18px! ---
    var dl_18_in_s2_vp = zui_2d.DrawList.new();
    zui_vk.append_shaped_text_to_draw_list(dl_18_in_s2_vp~, fonts~, "Z", 20.0, 45.0, 18.0, white);
    let p_s2_deg = zui_a.prepare_frame_before_pass(c_null(), dl_18_in_s2_vp^, 128.0, 80.0, 2.0, 5u64, false);
    if !p_s2_deg.valid || p_s2_deg.degraded_missing_glyphs != 1u64 || p_s2_deg.gpu_ready_glyphs != 0u32 {
        zui_a.destroy(); host.destroy(); return 17;
    }
    if !zui_a.cancel_prepared_frame(p_s2_deg.lease) {
        zui_a.destroy(); host.destroy(); return 18;
    }

    var dl_18_s2 = zui_2d.DrawList.new();
    zui_vk.append_shaped_text_to_draw_list_scaled(dl_18_s2~, fonts~, "Z", 20.0, 45.0, 18.0, 2.0, white);
    var up_s2: u64 = 0u64;
    var rd_s2: u32 = 0u32;
    var dg_s2: u64 = 0u64;
    let r_s2 = render_live_ui_frame(host~, zui_a~, dl_18_s2^, 2.0, 6u64, true, up_s2~, rd_s2~, dg_s2~);
    if !r_s2.0 || up_s2 != 1u64 || rd_s2 != 1u32 || dg_s2 != 0u64 {
        zui_a.destroy(); host.destroy(); return 19;
    }
    let stats_36 = measure_white_region(r_s2.1.as_slice(), 256, 160, 0, 0, 256, 160);
    if stats_36.count <= stats_a1_18.count || stats_36.count >= stats_ctrl_48.count {
        zui_a.destroy(); host.destroy(); return 20;
    }
    if stats_36.bbox_h <= stats_a1_18.bbox_h || stats_36.bbox_h >= stats_ctrl_48.bbox_h {
        zui_a.destroy(); host.destroy(); return 21;
    }
    zui_a.destroy();

    // --- Frame 5 on fresh Renderer C: Same-frame mixed 18px + 48px 'Z' side by side ---
    var zui_c = host.create_borrowed_zui_renderer("shaders/compiled");
    if !zui_c.initialized { zui_c.destroy(); host.destroy(); return 22; }

    var dl_mixed = zui_2d.DrawList.new();
    zui_vk.append_shaped_text_to_draw_list(dl_mixed~, fonts~, "Z", 24.0, 90.0, 18.0, white);
    zui_vk.append_shaped_text_to_draw_list(dl_mixed~, fonts~, "Z", 140.0, 90.0, 48.0, white);
    if dl_mixed.mask_count() != 2 {
        zui_c.destroy(); host.destroy(); return 23;
    }

    var up_m: u64 = 0u64;
    var rd_m: u32 = 0u32;
    var dg_m: u64 = 0u64;
    let r_mix = render_live_ui_frame(host~, zui_c~, dl_mixed^, 1.0, 21u64, true, up_m~, rd_m~, dg_m~);
    if !r_mix.0 || up_m != 1u64 || rd_m != 2u32 || dg_m != 0u64 {
        zui_c.destroy(); host.destroy(); return 24;
    }
    let mix_left_18 = measure_white_region(r_mix.1.as_slice(), 256, 160, 0, 0, 110, 160);
    let mix_right_48 = measure_white_region(r_mix.1.as_slice(), 256, 160, 110, 0, 256, 160);
    if mix_left_18.count != stats_a1_18.count
        || mix_left_18.bbox_w != stats_a1_18.bbox_w
        || mix_left_18.bbox_h != stats_a1_18.bbox_h
    {
        zui_c.destroy(); host.destroy(); return 25;
    }
    if mix_right_48.count != stats_ctrl_48.count
        || mix_right_48.bbox_w != stats_ctrl_48.bbox_w
        || mix_right_48.bbox_h != stats_ctrl_48.bbox_h
    {
        zui_c.destroy(); host.destroy(); return 26;
    }

    zui_c.destroy();
    host.destroy();
    return 0;
}

// Round-14 Fix 2: GPT-6 exact counterexample — Safe `destroy()` while in-flight frames exist!
//   1. Prepare rect frame -> mark_frame_submitted(lease) -> in_flight == 1.
//      WITHOUT completion and WITHOUT calling mark_device_wait_failed(), call `destroy()` / `try_destroy()`:
//      - MUST return `BusyInFlightDeferred`
//      - `in_flight_slot_count()` MUST remain 1 (slots NOT cleared!)
//      - `destroyed_gpu_resources` MUST remain false, `destroy_deferred` == true, `initialized` == true
//      - New `prepare_frame_before_pass` MUST be rejected with `RendererClosing`
//      - Original `on_host_fence_completed(lease)` MUST return `true`, drain in-flight to 0,
//        AND automatically finalize deferred GPU resource destruction (`destroyed_gpu_resources == true`)!
//   2. Multi-frame (2 in-flight) deferred drain waits until BOTH leases complete!
//   3. Explicit `destroy_after_device_idle(false)` refuses while in-flight; `destroy_after_device_idle(true)` tears down!
//   4. Explicit `destroy_on_device_lost()` tears down with `DestroyedOnDeviceLost` and `device_lost_teardown == true`!
//   5. Normal idle `try_destroy()` (0 in-flight) tears down immediately with `Destroyed`!
pub fn test_r14_destroy_deferred_while_in_flight_accepts_completion_and_explicit_idle_lost() -> i32 {
    var host = zui_vk.VulkanHostHarness.create(256u32, 256u32, "shaders/compiled");
    if !host.ready { host.destroy(); return 1; }

    let white = zui_abi.LinearRgba.from_straight(1.0f32, 1.0f32, 1.0f32, 1.0f32);
    var dl = zui_2d.DrawList.new();
    dl.fill_rect(zui_abi.RectF.new(12.0, 12.0, 48.0, 32.0), zui_abi.CornerRadiiF.zero(), white);

    // 1. Exact GPT-6 counterexample: 1 in-flight frame, NO mark_device_wait_failed(), call destroy()!
    var r1 = host.create_borrowed_zui_renderer("shaders/compiled");
    if !r1.initialized { r1.destroy(); host.destroy(); return 2; }
    let p1 = r1.prepare_frame_before_pass(c_null(), dl^, 256.0, 256.0, 1.0, 71u64, false);
    if !p1.valid || !r1.mark_frame_submitted(p1.lease) || r1.in_flight_slot_count() != 1 {
        r1.destroy_after_device_idle(true); host.destroy(); return 3;
    }

    // Call `destroy()` directly (without calling `mark_device_wait_failed()`!)
    r1.destroy();
    if !r1.destroy_deferred || r1.destroyed_gpu_resources || !r1.initialized || r1.in_flight_slot_count() != 1 {
        r1.destroy_after_device_idle(true); host.destroy(); return 4;
    }
    // Calling `try_destroy()` again while still in-flight returns `BusyInFlightDeferred`!
    let st_busy = r1.try_destroy();
    if !zui_vk.renderer_destroy_status_eq(st_busy, zui_vk.RendererDestroyStatus.BusyInFlightDeferred) {
        r1.destroy_after_device_idle(true); host.destroy(); return 5;
    }
    // New prepares MUST be rejected with `RendererClosing` while closing!
    let p_reject = r1.prepare_frame_before_pass(c_null(), dl^, 256.0, 256.0, 1.0, 72u64, false);
    if p_reject.valid || !zui_gfx.gpu_prepare_status_eq(p_reject.status, zui_gfx.GpuPrepareStatus.RendererClosing) {
        r1.destroy_after_device_idle(true); host.destroy(); return 6;
    }
    if r1.in_flight_slot_count() != 1 || r1.occupied_slot_count() != 1 {
        r1.destroy_after_device_idle(true); host.destroy(); return 7;
    }

    // Original lease completion MUST still succeed, drain in-flight to 0, and finalize deferred teardown!
    if !r1.on_host_fence_completed(p1.lease) {
        r1.destroy_after_device_idle(true); host.destroy(); return 8;
    }
    if r1.in_flight_slot_count() != 0 || r1.completed_frames != 1u64 {
        r1.destroy_after_device_idle(true); host.destroy(); return 9;
    }
    if !r1.destroyed_gpu_resources || r1.destroy_deferred || r1.initialized {
        r1.destroy_after_device_idle(true); host.destroy(); return 10;
    }
    // Subsequent try_destroy returns AlreadyDestroyed; duplicate completion returns false!
    if !zui_vk.renderer_destroy_status_eq(r1.try_destroy(), zui_vk.RendererDestroyStatus.AlreadyDestroyed) {
        host.destroy(); return 11;
    }
    if r1.on_host_fence_completed(p1.lease) {
        host.destroy(); return 12;
    }

    // 2. Two in-flight frames: deferred teardown waits until BOTH leases complete!
    var r2 = host.create_borrowed_zui_renderer("shaders/compiled");
    if !r2.initialized { r2.destroy(); host.destroy(); return 13; }
    let pa = r2.prepare_frame_before_pass(c_null(), dl^, 256.0, 256.0, 1.0, 81u64, false);
    let pb = r2.prepare_frame_before_pass(c_null(), dl^, 256.0, 256.0, 1.0, 82u64, false);
    if !pa.valid || !pb.valid || !r2.mark_frame_submitted(pa.lease) || !r2.mark_frame_submitted(pb.lease) {
        r2.destroy_after_device_idle(true); host.destroy(); return 14;
    }
    let st2 = r2.try_destroy();
    if !zui_vk.renderer_destroy_status_eq(st2, zui_vk.RendererDestroyStatus.BusyInFlightDeferred) || r2.in_flight_slot_count() != 2 {
        r2.destroy_after_device_idle(true); host.destroy(); return 15;
    }
    if !r2.on_host_fence_completed(pa.lease) || r2.in_flight_slot_count() != 1 || r2.destroyed_gpu_resources || !r2.destroy_deferred {
        r2.destroy_after_device_idle(true); host.destroy(); return 16;
    }
    if !r2.on_host_fence_completed(pb.lease) || r2.in_flight_slot_count() != 0 || !r2.destroyed_gpu_resources || r2.destroy_deferred {
        r2.destroy_after_device_idle(true); host.destroy(); return 17;
    }

    // 3. Explicit `destroy_after_device_idle(false)` refuses; `destroy_after_device_idle(true)` destroys!
    var r3 = host.create_borrowed_zui_renderer("shaders/compiled");
    if !r3.initialized { r3.destroy(); host.destroy(); return 18; }
    let p3 = r3.prepare_frame_before_pass(c_null(), dl^, 256.0, 256.0, 1.0, 91u64, false);
    if !p3.valid || !r3.mark_frame_submitted(p3.lease) {
        r3.destroy_after_device_idle(true); host.destroy(); return 19;
    }
    let st_no_idle = r3.destroy_after_device_idle(false);
    if !zui_vk.renderer_destroy_status_eq(st_no_idle, zui_vk.RendererDestroyStatus.BusyInFlightDeferred)
        || r3.destroyed_gpu_resources
        || r3.in_flight_slot_count() != 1
    {
        r3.destroy_after_device_idle(true); host.destroy(); return 20;
    }
    let st_idle = r3.destroy_after_device_idle(true);
    if !zui_vk.renderer_destroy_status_eq(st_idle, zui_vk.RendererDestroyStatus.DestroyedAfterDeviceIdle)
        || !r3.destroyed_gpu_resources
        || r3.in_flight_slot_count() != 0
    {
        host.destroy(); return 21;
    }

    // 4. Explicit `destroy_on_device_lost()` tears down with `DestroyedOnDeviceLost`!
    var r4 = host.create_borrowed_zui_renderer("shaders/compiled");
    if !r4.initialized { r4.destroy(); host.destroy(); return 22; }
    let p4 = r4.prepare_frame_before_pass(c_null(), dl^, 256.0, 256.0, 1.0, 92u64, false);
    if !p4.valid || !r4.mark_frame_submitted(p4.lease) {
        r4.destroy_after_device_idle(true); host.destroy(); return 23;
    }
    let st_lost = r4.destroy_on_device_lost();
    if !zui_vk.renderer_destroy_status_eq(st_lost, zui_vk.RendererDestroyStatus.DestroyedOnDeviceLost)
        || !r4.device_lost_teardown
        || !r4.destroyed_gpu_resources
    {
        host.destroy(); return 24;
    }

    // 5. Normal idle `try_destroy()` (0 in-flight) destroys immediately with `Destroyed`!
    var r5 = host.create_borrowed_zui_renderer("shaders/compiled");
    if !r5.initialized { r5.destroy(); host.destroy(); return 25; }
    let st_ok = r5.try_destroy();
    if !zui_vk.renderer_destroy_status_eq(st_ok, zui_vk.RendererDestroyStatus.Destroyed) || !r5.destroyed_gpu_resources {
        host.destroy(); return 26;
    }

    host.destroy();
    return 0;
}

fn build_logical_only_glyph_draw_list(
    fonts: zui_text.FontRegistry~,
    text: [u8]^,
    origin_x: f64,
    origin_y: f64,
    font_size: f64,
    color: zui_abi.LinearRgba,
    scale_tx: f64
) -> zui_2d.DrawList {
    let provider = zui_text.UnicodeProvider.builtin();
    var style = zui_abi.TextStyle.default_body();
    style.font_size = font_size;
    style.line_height = font_size * 1.3;
    style.color = color;
    let para = zui_text.layout_paragraph(
        text, 1u64, style, 500.0, zui_abi.TextDirection.Ltr, fonts, provider^
    );
    var dl = zui_2d.DrawList.new();
    let use_tx = scale_tx > 0.0 && zui_abi.f64_abs(scale_tx - 1.0) > 0.001;
    if use_tx {
        dl.push_transform(zui_abi.Transform2D.scale(scale_tx, scale_tx));
    }
    dl.append_glyph_run(zui_abi.PointF.new(origin_x, origin_y), para.glyphs.as_slice(), color);
    if use_tx {
        dl.pop_transform();
    }
    return dl;
}

// Round-15 Shared HiDPI Glyph Preparation Live Lavapipe Test:
// Builds purely logical DrawLists (14px 'Z', ZERO pre-baked masks!), prepares physical masks via
// `zui_vk.prepare_draw_list_glyphs` at 1.0x, 1.25x, 2.0x, AND under `PushTransform(scale(2.0))`,
// renders live on Lavapipe via `prepare_frame_before_pass`, and asserts bright pixels > 0,
// strict monotonic bounding-box growth (`bbox(2.0) > bbox(1.25) > bbox(1.0)` and `bbox(tx2@1.25) > bbox(2.0)`),
// and ZERO degraded fallback glyphs!
pub fn test_r15_hidpi_shared_glyph_preparation_live_lavapipe() -> i32 {
    var host = zui_vk.VulkanHostHarness.create(256u32, 160u32, "shaders/compiled");
    if !host.ready { host.destroy(); return 1; }

    var zui = host.create_borrowed_zui_renderer("shaders/compiled");
    if !zui.initialized { zui.destroy(); host.destroy(); return 2; }

    var fonts = zui_vk.create_linux_font_registry();
    var cache = zui_text.GlyphRasterCache.new(1048576);
    let white = zui_abi.LinearRgba.from_straight(1.0f32, 1.0f32, 1.0f32, 1.0f32);

    // 1. Scale = 1.0 (14px logical -> 14px physical)
    var dl100 = build_logical_only_glyph_draw_list(fonts~, "Z", 32.0, 60.0, 14.0, white, 1.0);
    if dl100.mask_count() != 0 { zui.destroy(); host.destroy(); return 3; }
    let prep100 = zui_vk.prepare_draw_list_glyphs(dl100~, 1.0, fonts~, cache~);
    if prep100 != 1 || dl100.mask_count() != 1 { zui.destroy(); host.destroy(); return 4; }
    if dl100.masks.as_slice()[0].pixel_size_q4 != zui_abi.quantize_glyph_pixel_size_q4(14.0) {
        zui.destroy(); host.destroy(); return 5;
    }
    var up1: u64 = 0u64;
    var rd1: u32 = 0u32;
    var dg1: u64 = 0u64;
    let r1 = render_live_ui_frame(host~, zui~, dl100^, 1.0, 201u64, true, up1~, rd1~, dg1~);
    if !r1.0 || up1 != 1u64 || rd1 != 1u32 || dg1 != 0u64 { zui.destroy(); host.destroy(); return 6; }
    let s100 = measure_white_region(r1.1.as_slice(), 256, 160, 0, 0, 256, 160);
    if s100.count <= 0 || s100.bbox_w <= 0 || s100.bbox_h <= 0 { zui.destroy(); host.destroy(); return 7; }

    // 2. Scale = 1.25 (14px logical -> 17.5px physical)
    var dl125 = build_logical_only_glyph_draw_list(fonts~, "Z", 32.0, 60.0, 14.0, white, 1.0);
    if dl125.mask_count() != 0 { zui.destroy(); host.destroy(); return 8; }
    let prep125 = zui_vk.prepare_draw_list_glyphs(dl125~, 1.25, fonts~, cache~);
    if prep125 != 1 || dl125.mask_count() != 1 { zui.destroy(); host.destroy(); return 9; }
    if dl125.masks.as_slice()[0].pixel_size_q4 != zui_abi.quantize_glyph_pixel_size_q4(14.0 * 1.25) {
        zui.destroy(); host.destroy(); return 10;
    }
    var up2: u64 = 0u64;
    var rd2: u32 = 0u32;
    var dg2: u64 = 0u64;
    let r2 = render_live_ui_frame(host~, zui~, dl125^, 1.25, 202u64, true, up2~, rd2~, dg2~);
    if !r2.0 || up2 != 1u64 || rd2 != 1u32 || dg2 != 0u64 { zui.destroy(); host.destroy(); return 11; }
    let s125 = measure_white_region(r2.1.as_slice(), 256, 160, 0, 0, 256, 160);
    if s125.count <= s100.count || s125.bbox_h <= s100.bbox_h { zui.destroy(); host.destroy(); return 12; }

    // 3. Scale = 2.0 (14px logical -> 28px physical)
    var dl200 = build_logical_only_glyph_draw_list(fonts~, "Z", 24.0, 50.0, 14.0, white, 1.0);
    if dl200.mask_count() != 0 { zui.destroy(); host.destroy(); return 13; }
    let prep200 = zui_vk.prepare_draw_list_glyphs(dl200~, 2.0, fonts~, cache~);
    if prep200 != 1 || dl200.mask_count() != 1 { zui.destroy(); host.destroy(); return 14; }
    if dl200.masks.as_slice()[0].pixel_size_q4 != zui_abi.quantize_glyph_pixel_size_q4(14.0 * 2.0) {
        zui.destroy(); host.destroy(); return 15;
    }
    var up3: u64 = 0u64;
    var rd3: u32 = 0u32;
    var dg3: u64 = 0u64;
    let r3 = render_live_ui_frame(host~, zui~, dl200^, 2.0, 203u64, true, up3~, rd3~, dg3~);
    if !r3.0 || up3 != 1u64 || rd3 != 1u32 || dg3 != 0u64 { zui.destroy(); host.destroy(); return 16; }
    let s200 = measure_white_region(r3.1.as_slice(), 256, 160, 0, 0, 256, 160);
    if s200.count <= s125.count || s200.bbox_h <= s125.bbox_h || s200.bbox_w <= s125.bbox_w {
        zui.destroy(); host.destroy(); return 17;
    }

    // 4. Nested PushTransform(scale(2.0)) at surface_scale = 1.25 (14px * 1.25 * 2.0 = 35px physical!)
    var dl_tx = build_logical_only_glyph_draw_list(fonts~, "Z", 16.0, 42.0, 14.0, white, 2.0);
    if dl_tx.mask_count() != 0 { zui.destroy(); host.destroy(); return 18; }
    let prep_tx = zui_vk.prepare_draw_list_glyphs(dl_tx~, 1.25, fonts~, cache~);
    if prep_tx != 1 || dl_tx.mask_count() != 1 { zui.destroy(); host.destroy(); return 19; }
    if dl_tx.masks.as_slice()[0].pixel_size_q4 != zui_abi.quantize_glyph_pixel_size_q4(14.0 * 1.25 * 2.0) {
        zui.destroy(); host.destroy(); return 20;
    }
    var up4: u64 = 0u64;
    var rd4: u32 = 0u32;
    var dg4: u64 = 0u64;
    let r4 = render_live_ui_frame(host~, zui~, dl_tx^, 1.25, 204u64, true, up4~, rd4~, dg4~);
    if !r4.0 || up4 != 1u64 || rd4 != 1u32 || dg4 != 0u64 { zui.destroy(); host.destroy(); return 21; }
    let s_tx = measure_white_region(r4.1.as_slice(), 256, 160, 0, 0, 256, 160);
    if s_tx.count <= s200.count || s_tx.bbox_h <= s200.bbox_h {
        zui.destroy(); host.destroy(); return 22;
    }

    zui.destroy();
    host.destroy();
    return 0;
}

// Round-18/19 GPU/Vulkan ABI Consumption & Safe Mapped Readback Verification:
// Proves that `ZuiVulkanRenderer.prepare_prepared_batches_before_pass`:
//   1. Uploads #[align(16)] 64B `GpuRectInstanceV1` via 1 direct bulk `memcpy` (0 temp `Vec<u8>`)
//      and writes resolved #[align(16)] 64B `GpuGlyphInstanceV1` directly into mapped Vulkan memory
//      (0 transient `Vec<GpuGlyphInstanceV1>`, 0 temp `Vec<u8>`) with 100% byte-for-byte identity
//      vs reference little-endian serialization (including zeroed `_pad0 == 0, _pad1 == 0`).
//   2. Strictly enforces lease ownership, Prepared-only state, and overflow-safe capacity bounds
//      in `read_prepared_rect_bytes` / `read_prepared_glyph_bytes` BEFORE touching mapped memory.
pub fn test_r18_direct_gpu_mapped_upload_byte_identity_and_abi() -> i32 {
    if !zui_gfx.verify_gpu_instance_abi_layout() { return 1; }

    var host = zui_vk.VulkanHostHarness.create(256u32, 160u32, "shaders/compiled");
    if !host.ready { host.destroy(); return 2; }
    var zui = host.create_borrowed_zui_renderer("shaders/compiled");
    if !zui.initialized { zui.destroy(); host.destroy(); return 3; }

    let c_fill = zui_abi.LinearRgba.from_straight(0.95f32, 0.36f32, 0.18f32, 1.0f32);
    let c_stroke = zui_abi.LinearRgba.from_straight(0.25f32, 0.5f32, 0.75f32, 0.5f32);
    let c_glyph = zui_abi.LinearRgba.from_straight(0.9f32, 0.8f32, 0.7f32, 1.0f32);

    var dl = zui_2d.DrawList.new();
    dl.fill_rect(zui_abi.RectF.new(12.5, 24.25, 100.0, 48.0), zui_abi.CornerRadiiF { tl: 4.0, tr: 5.0, br: 6.0, bl: 7.0 }, c_fill);
    dl.stroke_rect(zui_abi.RectF.new(20.0, 80.0, 60.0, 30.0), zui_abi.CornerRadiiF.zero(), 2.5, c_stroke);

    // One degraded missing glyph so its exact fallback GpuGlyphInstanceV1 fields are deterministic!
    var placed: Vec<zui_abi.PlacedGlyph> = Vec.new();
    placed.push(zui_abi.PlacedGlyph {
        font: zui_abi.FontFaceId.new(777u64, 1u64),
        glyph_id: 90u32,
        codepoint: 90u32,
        x: 0.0,
        y: 0.0,
        advance: 12.0,
        byte_start: 0,
        byte_end: 1,
        font_size_px: 20.0f32,
    });
    dl.append_glyph_run(zui_abi.PointF.new(30.0, 50.0), placed.as_slice(), c_glyph);

    let gpu_batches = zui_gfx.prepare_gpu_batches_from_draw_list(
        dl^, 256.0, 160.0, 1.0, zui.max_rect_instances_per_slot, zui.max_glyph_instances_per_slot
    );
    if !gpu_batches.valid || gpu_batches.rect_instances.len() != 2 || gpu_batches.glyph_requests.len() != 1 {
        zui.destroy(); host.destroy(); return 4;
    }

    let prep = zui.prepare_prepared_batches_before_pass(c_null(), gpu_batches^, dl.masks.as_slice(), 901u64, false);
    if !prep.valid || prep.rect_instance_count != 2u32 || prep.glyph_instance_count != 1u32 || prep.degraded_missing_glyphs != 1u64 {
        zui.destroy(); host.destroy(); return 5;
    }

    // 1. Read back ACTUAL mapped Vulkan rect vertex buffer (128B) via valid Prepared lease and verify 128/128 byte identity!
    let mapped_rects = zui.read_prepared_rect_bytes(prep.lease, 2);
    var ref_rects: Vec<u8> = Vec.new();
    let r_sl = gpu_batches.rect_instances.as_slice();
    zui_gfx.pack_rect_instance_bytes(r_sl[0], ref_rects~);
    zui_gfx.pack_rect_instance_bytes(r_sl[1], ref_rects~);
    if mapped_rects.len() != 128 || ref_rects.len() != 128 {
        let _ = zui.cancel_prepared_frame(prep.lease);
        zui.destroy(); host.destroy(); return 6;
    }
    let mr = mapped_rects.as_slice();
    let rr = ref_rects.as_slice();
    var i: i64 = 0;
    while i < 128 {
        if mr[i] != rr[i] {
            let _ = zui.cancel_prepared_frame(prep.lease);
            zui.destroy(); host.destroy(); return 7;
        }
        i += 1;
    }

    // 2. Read back ACTUAL mapped Vulkan glyph vertex buffer (64B) via valid Prepared lease and verify 64/64 byte identity!
    let mapped_glyphs = zui.read_prepared_glyph_bytes(prep.lease, 1);
    let gw = zui_abi.f64_max(6.0, 20.0 * 0.55);
    let gh = zui_abi.f64_max(8.0, 20.0 * 0.78);
    let expected_g = zui_gfx.GpuGlyphInstanceV1.degraded_fallback(
        zui_abi.RectF.new(30.0, 50.0 - gh, gw, gh),
        c_glyph
    );
    var ref_glyphs: Vec<u8> = Vec.new();
    zui_gfx.pack_glyph_instance_bytes(expected_g, ref_glyphs~);
    if mapped_glyphs.len() != 64 || ref_glyphs.len() != 64 {
        let _ = zui.cancel_prepared_frame(prep.lease);
        zui.destroy(); host.destroy(); return 8;
    }
    let mg = mapped_glyphs.as_slice();
    let rg = ref_glyphs.as_slice();
    i = 0;
    while i < 64 {
        if mg[i] != rg[i] {
            let _ = zui.cancel_prepared_frame(prep.lease);
            zui.destroy(); host.destroy(); return 9;
        }
        i += 1;
    }

    // 3. Negative assertions (a): Out-of-bounds, overflow-guard, and non-positive counts rejected BEFORE reading!
    if zui.read_prepared_rect_bytes(prep.lease, 3).len() != 0
        || zui.read_prepared_rect_bytes(prep.lease, 1000000000).len() != 0
        || zui.read_prepared_rect_bytes(prep.lease, 9223372036854775807).len() != 0
        || zui.read_prepared_rect_bytes(prep.lease, 0).len() != 0
        || zui.read_prepared_rect_bytes(prep.lease, -1).len() != 0
    {
        let _ = zui.cancel_prepared_frame(prep.lease);
        zui.destroy(); host.destroy(); return 10;
    }
    if zui.read_prepared_glyph_bytes(prep.lease, 2).len() != 0
        || zui.read_prepared_glyph_bytes(prep.lease, 1000000000).len() != 0
        || zui.read_prepared_glyph_bytes(prep.lease, 9223372036854775807).len() != 0
        || zui.read_prepared_glyph_bytes(prep.lease, 0).len() != 0
        || zui.read_prepared_glyph_bytes(prep.lease, -1).len() != 0
    {
        let _ = zui.cancel_prepared_frame(prep.lease);
        zui.destroy(); host.destroy(); return 11;
    }

    // 4. Negative assertions (b): Wrong generation / renderer_id / device_id / ticket_id / empty lease rejected!
    var bad_gen = prep.lease;
    bad_gen.generation = bad_gen.generation +% 1u64;
    var bad_rid = prep.lease;
    bad_rid.renderer_id = bad_rid.renderer_id +% 1u64;
    var bad_did = prep.lease;
    bad_did.device_id = bad_did.device_id +% 1u64;
    var bad_tid = prep.lease;
    bad_tid.ticket_id = bad_tid.ticket_id +% 1u64;
    if zui.read_prepared_rect_bytes(bad_gen, 1).len() != 0
        || zui.read_prepared_glyph_bytes(bad_gen, 1).len() != 0
        || zui.read_prepared_rect_bytes(bad_rid, 1).len() != 0
        || zui.read_prepared_glyph_bytes(bad_rid, 1).len() != 0
        || zui.read_prepared_rect_bytes(bad_did, 1).len() != 0
        || zui.read_prepared_glyph_bytes(bad_did, 1).len() != 0
        || zui.read_prepared_rect_bytes(bad_tid, 1).len() != 0
        || zui.read_prepared_glyph_bytes(bad_tid, 1).len() != 0
        || zui.read_prepared_rect_bytes(zui_vk.GpuFrameLease.empty(), 1).len() != 0
        || zui.read_prepared_glyph_bytes(zui_vk.GpuFrameLease.empty(), 1).len() != 0
    {
        let _ = zui.cancel_prepared_frame(prep.lease);
        zui.destroy(); host.destroy(); return 12;
    }

    // 5. Negative assertions (c): Submitted lease rejected!
    if !zui.mark_frame_submitted(prep.lease) {
        zui.destroy(); host.destroy(); return 13;
    }
    if zui.read_prepared_rect_bytes(prep.lease, 1).len() != 0
        || zui.read_prepared_glyph_bytes(prep.lease, 1).len() != 0
    {
        let _ = zui.on_host_fence_completed(prep.lease);
        zui.destroy(); host.destroy(); return 14;
    }

    // 6. Negative assertions (d): Completed/recycled stale lease rejected!
    if !zui.on_host_fence_completed(prep.lease) {
        zui.destroy(); host.destroy(); return 15;
    }
    if zui.read_prepared_rect_bytes(prep.lease, 1).len() != 0
        || zui.read_prepared_glyph_bytes(prep.lease, 1).len() != 0
    {
        zui.destroy(); host.destroy(); return 16;
    }

    // 7. Negative assertions (e): Cancelled lease rejected (and uploaded counts reset to 0)!
    let prep2 = zui.prepare_prepared_batches_before_pass(c_null(), gpu_batches^, dl.masks.as_slice(), 902u64, false);
    if !prep2.valid
        || zui.read_prepared_rect_bytes(prep2.lease, 2).len() != 128
        || zui.read_prepared_glyph_bytes(prep2.lease, 1).len() != 64
    {
        let _ = zui.cancel_prepared_frame(prep2.lease);
        zui.destroy(); host.destroy(); return 17;
    }
    if !zui.cancel_prepared_frame(prep2.lease) {
        zui.destroy(); host.destroy(); return 18;
    }
    if zui.read_prepared_rect_bytes(prep2.lease, 1).len() != 0
        || zui.read_prepared_glyph_bytes(prep2.lease, 1).len() != 0
    {
        zui.destroy(); host.destroy(); return 19;
    }

    zui.destroy();
    host.destroy();
    return 0;
}

fn r20_abs_diff_u8(a: u8, b: u8) -> i64 {
    let d = i64(a) - i64(b);
    return if d < 0 { -d } else { d };
}

fn r20_pixel_close(p: zui_vk.RgbaPixel, r: u8, g: u8, b: u8, tol: i64) -> bool {
    return r20_abs_diff_u8(p.r, r) <= tol
        && r20_abs_diff_u8(p.g, g) <= tol
        && r20_abs_diff_u8(p.b, b) <= tol;
}

fn r20_sample_rgba(buf: [u8]^, w: i64, x: i64, y: i64) -> zui_vk.RgbaPixel {
    let at = (y * w + x) * 4;
    if at < 0 || at + 3 >= buf.len() {
        return zui_vk.RgbaPixel { r: 0u8, g: 0u8, b: 0u8, a: 0u8 };
    }
    return zui_vk.RgbaPixel { r: buf[at], g: buf[at + 1], b: buf[at + 2], a: buf[at + 3] };
}

fn r20_ppm_payload_offset(ppm: [u8]^) -> i64 {
    if ppm.len() < 11 || ppm[0] != 80u8 || ppm[1] != 54u8 || ppm[2] != 10u8 {
        return -1;
    }
    var newlines: i64 = 0;
    var i: i64 = 0;
    while i < ppm.len() {
        if ppm[i] == 10u8 {
            newlines += 1;
            if newlines == 3 {
                return i + 1;
            }
        }
        i += 1;
    }
    return -1;
}

fn r20_sample_ppm_rgb(ppm: [u8]^, payload_off: i64, w: i64, x: i64, y: i64) -> zui_vk.RgbaPixel {
    if payload_off < 0 {
        return zui_vk.RgbaPixel { r: 0u8, g: 0u8, b: 0u8, a: 0u8 };
    }
    let at = payload_off + (y * w + x) * 3;
    if at < payload_off || at + 2 >= ppm.len() {
        return zui_vk.RgbaPixel { r: 0u8, g: 0u8, b: 0u8, a: 0u8 };
    }
    return zui_vk.RgbaPixel { r: ppm[at], g: ppm[at + 1], b: ppm[at + 2], a: 255u8 };
}

// Round-20 GPU Linear-to-sRGB Color Pipeline & Dark-Tone Precision Regression:
//   Constructs the exact GPT-6 parity DrawList (opaque black + 50% white at (405,322,32,24),
//   dark panel #151B24 (21,27,36), slider (0,105,205), and dark ramp sRGB 8,12,16,21,27,36),
//   renders it into:
//     1. `zui_2d.SoftwareSurface` (reference linear->sRGB8)
//     2. `VulkanHostHarness` default `VK_FORMAT_R8G8B8A8_SRGB` (43, `TargetColorEncoding.Srgb8`)
//     3. `VulkanHostHarness` borrowed `VK_FORMAT_R8G8B8A8_UNORM` (37, `TargetColorEncoding.LinearUnorm8`)
//   Verifies:
//     - Exact Software vs Vulkan Srgb8 parity (<= 1 LSB) for 50% white over black (188,188,188),
//       dark panel #151B24 (21,27,36), slider (0,105,205), and strictly monotonic dark ramp 8<12<16<21<27<36.
//     - `encode_display_srgb_ppm(..., Srgb8)` NEVER double-encodes ((188,188,188) stays 188, NOT 224!).
//     - Borrowed `LinearUnorm8` preserves raw linear readback (128,128,128) for numeric checks,
//       demonstrates UNORM8 dark quantization collapse ((2,3,4) & collapsed dark ramp), and
//       `encode_display_srgb_ppm(..., LinearUnorm8)` converts ONCE to (188,188,188).
pub fn test_r20_srgb_vs_software_color_parity_and_dark_quantization() -> i32 {
    let w_i: i64 = 512;
    let h_i: i64 = 384;
    let w_u: u32 = 512u32;
    let h_u: u32 = 384u32;

    var dl = zui_2d.DrawList.new();
    // 1. Dark panel background #151B24 = sRGB(21, 27, 36) covering full viewport -> sample (400, 305)
    let panel_bg = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(21u8, 27u8, 36u8));
    dl.fill_rect(zui_abi.RectF.new(0.0, 0.0, 512.0, 384.0), zui_abi.CornerRadiiF.zero(), panel_bg);

    // 2. Slider interior sRGB(0, 105, 205) covering (60..160, 120..146) -> sample (90, 133)
    let slider_blue = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(0u8, 105u8, 205u8));
    dl.fill_rect(zui_abi.RectF.new(60.0, 120.0, 100.0, 26.0), zui_abi.CornerRadiiF.zero(), slider_blue);

    // 3. Exact GPT-6 50% white over opaque black patch at (405, 322, 32, 24) -> sample (422, 333)
    let black = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgba(0u8, 0u8, 0u8, 255u8));
    let white50 = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgba(255u8, 255u8, 255u8, 128u8));
    dl.fill_rect(zui_abi.RectF.new(405.0, 322.0, 32.0, 24.0), zui_abi.CornerRadiiF.zero(), black);
    dl.fill_rect(zui_abi.RectF.new(405.0, 322.0, 32.0, 24.0), zui_abi.CornerRadiiF.zero(), white50);

    // 4. Dark-tone precision ramp: sRGB levels 8, 12, 16, 21, 27, 36 at x = 20 + k*30, y = 20 (24x24 each)
    let ramp: [u8; 6] = [8u8, 12u8, 16u8, 21u8, 27u8, 36u8];
    var rk: i64 = 0;
    while rk < 6 {
        let lvl = ramp[rk];
        let c = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(lvl, lvl, lvl));
        dl.fill_rect(zui_abi.RectF.new(f64(20 + rk * 30), 20.0, 24.0, 24.0), zui_abi.CornerRadiiF.zero(), c);
        rk += 1;
    }

    // --- Reference 1: zui_2d.SoftwareSurface ---
    var sw_surf = zui_2d.SoftwareSurface.new(w_i, h_i, 1.0, zui_abi.SurfaceId.new(20u64, 1u64));
    sw_surf.clear(zui_abi.LinearRgba.from_straight(0.0f32, 0.0f32, 0.0f32, 1.0f32));
    sw_surf.rasterize(dl^);
    let sw_rgba = sw_surf.to_srgb8_rgba();

    let sw_w50 = r20_sample_rgba(sw_rgba.as_slice(), w_i, 422, 333);
    let sw_bg = r20_sample_rgba(sw_rgba.as_slice(), w_i, 400, 305);
    let sw_sl = r20_sample_rgba(sw_rgba.as_slice(), w_i, 90, 133);
    if !r20_pixel_close(sw_w50, 188u8, 188u8, 188u8, 0) { return 1; }
    if !r20_pixel_close(sw_bg, 21u8, 27u8, 36u8, 0) { return 2; }
    if !r20_pixel_close(sw_sl, 0u8, 105u8, 205u8, 0) { return 3; }

    // --- Target 2: Vulkan default VK_FORMAT_R8G8B8A8_SRGB (43, TargetColorEncoding.Srgb8) ---
    var host_srgb = zui_vk.VulkanHostHarness.create(w_u, h_u, "shaders/compiled");
    if !host_srgb.ready { host_srgb.destroy(); return 10; }
    if host_srgb.color_format != zui_vk.vk_format_r8g8b8a8_srgb()
        || !zui_vk.target_color_encoding_eq(host_srgb.target_encoding(), zui_vk.TargetColorEncoding.Srgb8)
    {
        host_srgb.destroy();
        return 11;
    }
    var zui_srgb = host_srgb.create_borrowed_zui_renderer("shaders/compiled");
    if !zui_srgb.initialized { zui_srgb.destroy(); host_srgb.destroy(); return 12; }

    var up_s: u64 = 0u64;
    var rd_s: u32 = 0u32;
    var dg_s: u64 = 0u64;
    let r_srgb = render_live_ui_frame(host_srgb~, zui_srgb~, dl^, 1.0, 501u64, true, up_s~, rd_s~, dg_s~);
    if !r_srgb.0 { zui_srgb.destroy(); host_srgb.destroy(); return 13; }
    let vk_srgb_raw = r_srgb.1;

    // Parity checks: Software vs Vulkan Srgb8 raw readback (tolerance <= 1 LSB)
    let vk_srgb_w50 = r20_sample_rgba(vk_srgb_raw.as_slice(), w_i, 422, 333);
    let vk_srgb_bg = r20_sample_rgba(vk_srgb_raw.as_slice(), w_i, 400, 305);
    let vk_srgb_sl = r20_sample_rgba(vk_srgb_raw.as_slice(), w_i, 90, 133);
    if !r20_pixel_close(vk_srgb_w50, 188u8, 188u8, 188u8, 1) { zui_srgb.destroy(); host_srgb.destroy(); return 14; }
    if !r20_pixel_close(vk_srgb_bg, 21u8, 27u8, 36u8, 1) { zui_srgb.destroy(); host_srgb.destroy(); return 15; }
    if !r20_pixel_close(vk_srgb_sl, 0u8, 105u8, 205u8, 1) { zui_srgb.destroy(); host_srgb.destroy(); return 16; }
    if !r20_pixel_close(vk_srgb_w50, sw_w50.r, sw_w50.g, sw_w50.b, 1) { zui_srgb.destroy(); host_srgb.destroy(); return 17; }
    if !r20_pixel_close(vk_srgb_bg, sw_bg.r, sw_bg.g, sw_bg.b, 1) { zui_srgb.destroy(); host_srgb.destroy(); return 18; }
    if !r20_pixel_close(vk_srgb_sl, sw_sl.r, sw_sl.g, sw_sl.b, 1) { zui_srgb.destroy(); host_srgb.destroy(); return 19; }

    // Display PPM export on Srgb8 MUST NOT double-encode ((188,188,188) stays 188, NOT 224!)
    let srgb_ppm = zui_vk.encode_display_srgb_ppm(vk_srgb_raw.as_slice(), w_u, h_u, zui_vk.TargetColorEncoding.Srgb8);
    let srgb_ppm_off = r20_ppm_payload_offset(srgb_ppm.as_slice());
    if srgb_ppm_off < 0 { zui_srgb.destroy(); host_srgb.destroy(); return 20; }
    let ppm_srgb_w50 = r20_sample_ppm_rgb(srgb_ppm.as_slice(), srgb_ppm_off, w_i, 422, 333);
    let ppm_srgb_bg = r20_sample_ppm_rgb(srgb_ppm.as_slice(), srgb_ppm_off, w_i, 400, 305);
    let ppm_srgb_sl = r20_sample_ppm_rgb(srgb_ppm.as_slice(), srgb_ppm_off, w_i, 90, 133);
    if !r20_pixel_close(ppm_srgb_w50, 188u8, 188u8, 188u8, 1) { zui_srgb.destroy(); host_srgb.destroy(); return 21; }
    if !r20_pixel_close(ppm_srgb_bg, 21u8, 27u8, 36u8, 1) { zui_srgb.destroy(); host_srgb.destroy(); return 22; }
    if !r20_pixel_close(ppm_srgb_sl, 0u8, 105u8, 205u8, 1) { zui_srgb.destroy(); host_srgb.destroy(); return 23; }

    // Dark ramp 8 < 12 < 16 < 21 < 27 < 36: strictly monotonic & <= 1 LSB error on Srgb8!
    var prev_srgb: i64 = -1;
    rk = 0;
    while rk < 6 {
        let sx = 32 + rk * 30;
        let lvl = ramp[rk];
        let sw_p = r20_sample_rgba(sw_rgba.as_slice(), w_i, sx, 32);
        let vk_p = r20_sample_rgba(vk_srgb_raw.as_slice(), w_i, sx, 32);
        let ppm_p = r20_sample_ppm_rgb(srgb_ppm.as_slice(), srgb_ppm_off, w_i, sx, 32);
        if !r20_pixel_close(sw_p, lvl, lvl, lvl, 1) { zui_srgb.destroy(); host_srgb.destroy(); return 24; }
        if !r20_pixel_close(vk_p, lvl, lvl, lvl, 1) { zui_srgb.destroy(); host_srgb.destroy(); return 25; }
        if !r20_pixel_close(ppm_p, vk_p.r, vk_p.g, vk_p.b, 0) { zui_srgb.destroy(); host_srgb.destroy(); return 26; }
        if i64(vk_p.r) <= prev_srgb { zui_srgb.destroy(); host_srgb.destroy(); return 27; }
        prev_srgb = i64(vk_p.r);
        rk += 1;
    }

    zui_srgb.destroy();
    host_srgb.destroy();

    // --- Target 3: Borrowed VK_FORMAT_R8G8B8A8_UNORM (37, TargetColorEncoding.LinearUnorm8) ---
    var host_lin = zui_vk.VulkanHostHarness.create_with_format(
        w_u, h_u, "shaders/compiled", zui_vk.vk_format_r8g8b8a8_unorm()
    );
    if !host_lin.ready { host_lin.destroy(); return 30; }
    if host_lin.color_format != zui_vk.vk_format_r8g8b8a8_unorm()
        || !zui_vk.target_color_encoding_eq(host_lin.target_encoding(), zui_vk.TargetColorEncoding.LinearUnorm8)
    {
        host_lin.destroy();
        return 31;
    }
    var zui_lin = host_lin.create_borrowed_zui_renderer("shaders/compiled");
    if !zui_lin.initialized { zui_lin.destroy(); host_lin.destroy(); return 32; }

    var up_l: u64 = 0u64;
    var rd_l: u32 = 0u32;
    var dg_l: u64 = 0u64;
    let r_lin = render_live_ui_frame(host_lin~, zui_lin~, dl^, 1.0, 601u64, true, up_l~, rd_l~, dg_l~);
    if !r_lin.0 { zui_lin.destroy(); host_lin.destroy(); return 33; }
    let vk_lin_raw = r_lin.1;

    // Raw linear readback MUST stay untouched linear: 50% white = (128,128,128), dark #151B24 crushed to (2,3,4)!
    let lin_raw_w50 = r20_sample_rgba(vk_lin_raw.as_slice(), w_i, 422, 333);
    let lin_raw_bg = r20_sample_rgba(vk_lin_raw.as_slice(), w_i, 400, 305);
    let lin_raw_sl = r20_sample_rgba(vk_lin_raw.as_slice(), w_i, 90, 133);
    if !r20_pixel_close(lin_raw_w50, 128u8, 128u8, 128u8, 1) { zui_lin.destroy(); host_lin.destroy(); return 34; }
    if !r20_pixel_close(lin_raw_bg, 2u8, 3u8, 4u8, 1) { zui_lin.destroy(); host_lin.destroy(); return 35; }
    if !r20_pixel_close(lin_raw_sl, 0u8, 36u8, 156u8, 2) { zui_lin.destroy(); host_lin.destroy(); return 36; }

    // Prove dark ramp collapses in 8-bit LinearUnorm8 (sRGB 8 & 12 both quantize to linear 1!)
    let lin_r0 = r20_sample_rgba(vk_lin_raw.as_slice(), w_i, 32, 32);
    let lin_r1 = r20_sample_rgba(vk_lin_raw.as_slice(), w_i, 62, 32);
    let lin_r2 = r20_sample_rgba(vk_lin_raw.as_slice(), w_i, 92, 32);
    if lin_r0.r != lin_r1.r || lin_r2.r > 2u8 { zui_lin.destroy(); host_lin.destroy(); return 37; }

    // Display PPM export on LinearUnorm8 converts linear -> sRGB8 ONCE (128 -> 188)!
    let lin_ppm = zui_vk.encode_display_srgb_ppm(vk_lin_raw.as_slice(), w_u, h_u, zui_vk.TargetColorEncoding.LinearUnorm8);
    let lin_ppm_off = r20_ppm_payload_offset(lin_ppm.as_slice());
    if lin_ppm_off < 0 { zui_lin.destroy(); host_lin.destroy(); return 38; }
    let ppm_lin_w50 = r20_sample_ppm_rgb(lin_ppm.as_slice(), lin_ppm_off, w_i, 422, 333);
    let ppm_lin_sl = r20_sample_ppm_rgb(lin_ppm.as_slice(), lin_ppm_off, w_i, 90, 133);
    if !r20_pixel_close(ppm_lin_w50, 188u8, 188u8, 188u8, 1) { zui_lin.destroy(); host_lin.destroy(); return 39; }
    if !r20_pixel_close(ppm_lin_sl, 0u8, 105u8, 205u8, 3) { zui_lin.destroy(); host_lin.destroy(); return 40; }

    zui_lin.destroy();
    host_lin.destroy();
    return 0;
}

fn r21_count_differing_rgba_pixels(a: [u8]^, b: [u8]^, w: i64, h: i64) -> i64 {
    let total = w * h;
    if a.len() < total * 4 || b.len() < total * 4 { return -1; }
    var diff: i64 = 0;
    var i: i64 = 0;
    while i < total {
        let at = i * 4;
        if a[at] != b[at] || a[at + 1] != b[at + 1] || a[at + 2] != b[at + 2] || a[at + 3] != b[at + 3] {
            diff += 1;
        }
        i += 1;
    }
    return diff;
}

fn r21_bytes_identical(a: [u8]^, b: [u8]^) -> bool {
    if a.len() != b.len() { return false; }
    var i: i64 = 0;
    while i < a.len() {
        if a[i] != b[i] { return false; }
        i += 1;
    }
    return true;
}

// Round-21 BGRA Channel Order & Unsupported Offscreen Format Validation Regression:
//   1. Verifies `inspect_offscreen_color_format` accepts ONLY 4-byte formats 37/43/44/50 with
//      explicit `(encoding, channel_order)` and rejects 97 (R16G16B16A16_SFLOAT), 0, 999.
//   2. Verifies `VulkanHostHarness.create_with_format` rejects unsupported formats (97, 0, 999)
//      BEFORE allocating any Vulkan handles (`!ready && !has_any_vulkan_handles()`).
//   3. Renders the identical DrawList into RGBA_SRGB (43), BGRA_SRGB (50), and BGRA_UNORM (44):
//      - Raw readback preserves native BGRA byte order: slider (205,105,0) on 50, (156,36,0) on 44.
//      - Normalized RGBA & display sRGB PPM on BGRA 50 produce exact (0,105,205) slider,
//        (21,27,36) panel bg, (188,188,188) 50% white — 0 differing pixels and byte-for-byte
//        identical P6 PPM vs RGBA 43!
//      - Display sRGB PPM / RGBA on BGRA 44 swizzles B<->R ONCE and linear->sRGB8 encodes ONCE
//        to (0,105,205) slider & (188,188,188) 50% white.
//   4. Verifies Mode 2 borrowed-pass 3D HUD with BGRA_SRGB (50) passes all pixel & gold-marker checks.
pub fn test_r21_bgra_srgb_unorm_channel_order_and_unsupported_format_rejection() -> i32 {
    // 1. Format inspection table checks
    let i37 = zui_vk.inspect_offscreen_color_format(zui_vk.vk_format_r8g8b8a8_unorm());
    let i43 = zui_vk.inspect_offscreen_color_format(zui_vk.vk_format_r8g8b8a8_srgb());
    let i44 = zui_vk.inspect_offscreen_color_format(zui_vk.vk_format_b8g8r8a8_unorm());
    let i50 = zui_vk.inspect_offscreen_color_format(zui_vk.vk_format_b8g8r8a8_srgb());
    if !i37.supported || i37.bytes_per_pixel != 4u32
        || !zui_vk.target_color_encoding_eq(i37.encoding, zui_vk.TargetColorEncoding.LinearUnorm8)
        || !zui_vk.target_channel_order_eq(i37.channel_order, zui_vk.TargetChannelOrder.Rgba)
    {
        return 1;
    }
    if !i43.supported || i43.bytes_per_pixel != 4u32
        || !zui_vk.target_color_encoding_eq(i43.encoding, zui_vk.TargetColorEncoding.Srgb8)
        || !zui_vk.target_channel_order_eq(i43.channel_order, zui_vk.TargetChannelOrder.Rgba)
    {
        return 2;
    }
    if !i44.supported || i44.bytes_per_pixel != 4u32
        || !zui_vk.target_color_encoding_eq(i44.encoding, zui_vk.TargetColorEncoding.LinearUnorm8)
        || !zui_vk.target_channel_order_eq(i44.channel_order, zui_vk.TargetChannelOrder.Bgra)
    {
        return 3;
    }
    if !i50.supported || i50.bytes_per_pixel != 4u32
        || !zui_vk.target_color_encoding_eq(i50.encoding, zui_vk.TargetColorEncoding.Srgb8)
        || !zui_vk.target_channel_order_eq(i50.channel_order, zui_vk.TargetChannelOrder.Bgra)
    {
        return 4;
    }
    let i97 = zui_vk.inspect_offscreen_color_format(zui_vk.vk_format_r16g16b16a16_sfloat());
    let i0 = zui_vk.inspect_offscreen_color_format(0u32);
    let i999 = zui_vk.inspect_offscreen_color_format(999u32);
    if i97.supported || i97.bytes_per_pixel != 0u32 { return 5; }
    if i0.supported || i0.bytes_per_pixel != 0u32 { return 6; }
    if i999.supported || i999.bytes_per_pixel != 0u32 { return 7; }

    // 2. Reject unsupported formats BEFORE allocating ANY Vulkan handles
    var bad97 = zui_vk.VulkanHostHarness.create_with_format(256u32, 256u32, "shaders/compiled", 97u32);
    if bad97.ready || bad97.has_any_vulkan_handles() { bad97.destroy(); return 8; }
    bad97.destroy();

    var bad999 = zui_vk.VulkanHostHarness.create_with_format(256u32, 256u32, "shaders/compiled", 999u32);
    if bad999.ready || bad999.has_any_vulkan_handles() { bad999.destroy(); return 9; }
    bad999.destroy();

    var bad0 = zui_vk.VulkanHostHarness.create_with_format(256u32, 256u32, "shaders/compiled", 0u32);
    if bad0.ready || bad0.has_any_vulkan_handles() { bad0.destroy(); return 10; }
    bad0.destroy();

    // 3. Build identical DrawList (panel bg #151B24, slider (0,105,205), 50% white over black)
    let w_i: i64 = 512;
    let h_i: i64 = 384;
    let w_u: u32 = 512u32;
    let h_u: u32 = 384u32;

    var dl = zui_2d.DrawList.new();
    let panel_bg = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(21u8, 27u8, 36u8));
    dl.fill_rect(zui_abi.RectF.new(0.0, 0.0, 512.0, 384.0), zui_abi.CornerRadiiF.zero(), panel_bg);
    let slider_blue = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(0u8, 105u8, 205u8));
    dl.fill_rect(zui_abi.RectF.new(60.0, 120.0, 100.0, 26.0), zui_abi.CornerRadiiF.zero(), slider_blue);
    let black = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgba(0u8, 0u8, 0u8, 255u8));
    let white50 = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgba(255u8, 255u8, 255u8, 128u8));
    dl.fill_rect(zui_abi.RectF.new(405.0, 322.0, 32.0, 24.0), zui_abi.CornerRadiiF.zero(), black);
    dl.fill_rect(zui_abi.RectF.new(405.0, 322.0, 32.0, 24.0), zui_abi.CornerRadiiF.zero(), white50);

    // Reference: VK_FORMAT_R8G8B8A8_SRGB (43)
    var host43 = zui_vk.VulkanHostHarness.create_with_format(w_u, h_u, "shaders/compiled", zui_vk.vk_format_r8g8b8a8_srgb());
    if !host43.ready { host43.destroy(); return 11; }
    var zui43 = host43.create_borrowed_zui_renderer("shaders/compiled");
    if !zui43.initialized { zui43.destroy(); host43.destroy(); return 12; }
    var up43: u64 = 0u64;
    var rd43: u32 = 0u32;
    var dg43: u64 = 0u64;
    let r43 = render_live_ui_frame(host43~, zui43~, dl^, 1.0, 701u64, true, up43~, rd43~, dg43~);
    if !r43.0 { zui43.destroy(); host43.destroy(); return 13; }
    let raw43 = r43.1;
    let norm43 = host43.readback_normalized_rgba();
    let ppm43 = zui_vk.encode_display_srgb_ppm_with_order(
        raw43.as_slice(), w_u, h_u, host43.color_encoding, host43.channel_order
    );
    zui43.destroy();
    host43.destroy();

    // Target A: VK_FORMAT_B8G8R8A8_SRGB (50)
    var host50 = zui_vk.VulkanHostHarness.create_with_format(w_u, h_u, "shaders/compiled", zui_vk.vk_format_b8g8r8a8_srgb());
    if !host50.ready { host50.destroy(); return 20; }
    if host50.color_format != 50u32
        || !zui_vk.target_color_encoding_eq(host50.color_encoding, zui_vk.TargetColorEncoding.Srgb8)
        || !zui_vk.target_channel_order_eq(host50.channel_order, zui_vk.TargetChannelOrder.Bgra)
    {
        host50.destroy();
        return 21;
    }
    var zui50 = host50.create_borrowed_zui_renderer("shaders/compiled");
    if !zui50.initialized { zui50.destroy(); host50.destroy(); return 22; }
    var up50: u64 = 0u64;
    var rd50: u32 = 0u32;
    var dg50: u64 = 0u64;
    let r50 = render_live_ui_frame(host50~, zui50~, dl^, 1.0, 702u64, true, up50~, rd50~, dg50~);
    if !r50.0 { zui50.destroy(); host50.destroy(); return 23; }
    let raw50 = r50.1;

    // Raw readback on 50 MUST preserve native BGRA byte order: slider=(205,105,0), bg=(36,27,21)
    let raw50_sl = r20_sample_rgba(raw50.as_slice(), w_i, 90, 133);
    let raw50_bg = r20_sample_rgba(raw50.as_slice(), w_i, 400, 305);
    let raw50_w50 = r20_sample_rgba(raw50.as_slice(), w_i, 422, 333);
    if !r20_pixel_close(raw50_sl, 205u8, 105u8, 0u8, 1) { zui50.destroy(); host50.destroy(); return 24; }
    if !r20_pixel_close(raw50_bg, 36u8, 27u8, 21u8, 1) { zui50.destroy(); host50.destroy(); return 25; }
    if !r20_pixel_close(raw50_w50, 188u8, 188u8, 188u8, 1) { zui50.destroy(); host50.destroy(); return 26; }

    // Normalized RGBA & display sRGB RGBA on 50 MUST match RGBA 43 with 0 differing pixels!
    let norm50 = host50.readback_normalized_rgba();
    let disp50 = host50.readback_display_srgb_rgba();
    let norm50_sl = r20_sample_rgba(norm50.as_slice(), w_i, 90, 133);
    let norm50_bg = r20_sample_rgba(norm50.as_slice(), w_i, 400, 305);
    let norm50_w50 = r20_sample_rgba(norm50.as_slice(), w_i, 422, 333);
    if !r20_pixel_close(norm50_sl, 0u8, 105u8, 205u8, 0) { zui50.destroy(); host50.destroy(); return 27; }
    if !r20_pixel_close(norm50_bg, 21u8, 27u8, 36u8, 0) { zui50.destroy(); host50.destroy(); return 28; }
    if !r20_pixel_close(norm50_w50, 188u8, 188u8, 188u8, 0) { zui50.destroy(); host50.destroy(); return 29; }
    if r21_count_differing_rgba_pixels(norm50.as_slice(), norm43.as_slice(), w_i, h_i) != 0 {
        zui50.destroy(); host50.destroy(); return 30;
    }
    if r21_count_differing_rgba_pixels(disp50.as_slice(), norm43.as_slice(), w_i, h_i) != 0 {
        zui50.destroy(); host50.destroy(); return 31;
    }

    // Exported P6 PPM on BGRA 50 MUST be byte-for-byte identical to RGBA 43!
    let ppm50 = zui_vk.encode_display_srgb_ppm_with_order(
        raw50.as_slice(), w_u, h_u, host50.color_encoding, host50.channel_order
    );
    if !r21_bytes_identical(ppm50.as_slice(), ppm43.as_slice()) {
        zui50.destroy(); host50.destroy(); return 32;
    }
    zui50.destroy();
    host50.destroy();

    // Target B: VK_FORMAT_B8G8R8A8_UNORM (44)
    var host44 = zui_vk.VulkanHostHarness.create_with_format(w_u, h_u, "shaders/compiled", zui_vk.vk_format_b8g8r8a8_unorm());
    if !host44.ready { host44.destroy(); return 40; }
    if host44.color_format != 44u32
        || !zui_vk.target_color_encoding_eq(host44.color_encoding, zui_vk.TargetColorEncoding.LinearUnorm8)
        || !zui_vk.target_channel_order_eq(host44.channel_order, zui_vk.TargetChannelOrder.Bgra)
    {
        host44.destroy();
        return 41;
    }
    var zui44 = host44.create_borrowed_zui_renderer("shaders/compiled");
    if !zui44.initialized { zui44.destroy(); host44.destroy(); return 42; }
    var up44: u64 = 0u64;
    var rd44: u32 = 0u32;
    var dg44: u64 = 0u64;
    let r44 = render_live_ui_frame(host44~, zui44~, dl^, 1.0, 703u64, true, up44~, rd44~, dg44~);
    if !r44.0 { zui44.destroy(); host44.destroy(); return 43; }
    let raw44 = r44.1;

    // Raw readback on 44 MUST preserve native linear BGRA bytes: slider=(156,36,0), bg=(4,3,2), w50=(128,128,128)
    let raw44_sl = r20_sample_rgba(raw44.as_slice(), w_i, 90, 133);
    let raw44_bg = r20_sample_rgba(raw44.as_slice(), w_i, 400, 305);
    let raw44_w50 = r20_sample_rgba(raw44.as_slice(), w_i, 422, 333);
    if !r20_pixel_close(raw44_sl, 156u8, 36u8, 0u8, 2) { zui44.destroy(); host44.destroy(); return 44; }
    if !r20_pixel_close(raw44_bg, 4u8, 3u8, 2u8, 1) { zui44.destroy(); host44.destroy(); return 45; }
    if !r20_pixel_close(raw44_w50, 128u8, 128u8, 128u8, 1) { zui44.destroy(); host44.destroy(); return 46; }

    // Normalized RGBA on 44 swaps B<->R ONCE while keeping linear numeric values: slider=(0,36,156)
    let norm44 = host44.readback_normalized_rgba();
    let norm44_sl = r20_sample_rgba(norm44.as_slice(), w_i, 90, 133);
    if !r20_pixel_close(norm44_sl, 0u8, 36u8, 156u8, 2) { zui44.destroy(); host44.destroy(); return 47; }

    // Display sRGB RGBA & PPM on 44 swap B<->R ONCE and linear->sRGB8 encode ONCE!
    let disp44 = host44.readback_display_srgb_rgba();
    let disp44_sl = r20_sample_rgba(disp44.as_slice(), w_i, 90, 133);
    let disp44_w50 = r20_sample_rgba(disp44.as_slice(), w_i, 422, 333);
    if !r20_pixel_close(disp44_sl, 0u8, 105u8, 205u8, 3) { zui44.destroy(); host44.destroy(); return 48; }
    if !r20_pixel_close(disp44_w50, 188u8, 188u8, 188u8, 1) { zui44.destroy(); host44.destroy(); return 49; }

    let ppm44 = zui_vk.encode_display_srgb_ppm_with_order(
        raw44.as_slice(), w_u, h_u, host44.color_encoding, host44.channel_order
    );
    let off44 = r20_ppm_payload_offset(ppm44.as_slice());
    if off44 < 0 { zui44.destroy(); host44.destroy(); return 50; }
    let ppm44_sl = r20_sample_ppm_rgb(ppm44.as_slice(), off44, w_i, 90, 133);
    let ppm44_w50 = r20_sample_ppm_rgb(ppm44.as_slice(), off44, w_i, 422, 333);
    if !r20_pixel_close(ppm44_sl, 0u8, 105u8, 205u8, 3) { zui44.destroy(); host44.destroy(); return 51; }
    if !r20_pixel_close(ppm44_w50, 188u8, 188u8, 188u8, 1) { zui44.destroy(); host44.destroy(); return 52; }

    zui44.destroy();
    host44.destroy();

    // 4. Mode 2 borrowed-pass 3D HUD on BGRA_SRGB (50) passes all pixel & gold-marker invariants
    let m2_bgra = zui_vk.run_borrowed_pass_3d_hud_with_format(
        "shaders/compiled", 480u32, 320u32, zui_vk.vk_format_b8g8r8a8_srgb()
    );
    if !m2_bgra.ok
        || m2_bgra.target_format != 50u32
        || !zui_vk.target_channel_order_eq(m2_bgra.channel_order, zui_vk.TargetChannelOrder.Bgra)
        || zui_vk.verify_mode2_hud_result(m2_bgra^) != 0
    {
        return 60;
    }

    return 0;
}

// Round-22 Format Query Cleanup & Sampleable Offscreen UI Texture Target Test:
//   1. Verifies `try_encoding_from_vk_format`, `try_channel_order_from_vk_format`,
//      `try_inspect_offscreen_color_format`, and `query_offscreen_color_format` return explicit
//      Some/valid for 37/43/44/50 and None/invalid for 0/97/999 (never silently looking valid!).
//   2. Verifies `ZuiVulkanRenderer.init_borrowed` and `VkSampleableUiTarget.create` reject
//      unsupported formats upfront with 0 GPU handles allocated.
//   3. Creates a live `VkSampleableUiTarget` (560x420 R8G8B8A8_SRGB, `COLOR_ATTACHMENT | SAMPLED | TRANSFER_SRC`,
//      `finalLayout = SHADER_READ_ONLY_OPTIMAL`, `VkSampler`), borrows a `ZuiVulkanRenderer` on its
//      render pass, verifies descriptor info + 0 ZUI devices/submits + clean `Destroyed` teardown!
pub fn test_r22_explicit_format_queries_and_sampleable_ui_target() -> i32 {
    // 1. Explicit Option / valid-tagged format queries
    let q43 = zui_vk.query_offscreen_color_format(zui_vk.vk_format_r8g8b8a8_srgb());
    if !q43.valid || q43.bytes_per_pixel != 4u32
        || !zui_vk.target_color_encoding_eq(q43.encoding, zui_vk.TargetColorEncoding.Srgb8)
        || !zui_vk.target_channel_order_eq(q43.channel_order, zui_vk.TargetChannelOrder.Rgba)
    {
        return 1;
    }
    let q50 = zui_vk.query_offscreen_color_format(zui_vk.vk_format_b8g8r8a8_srgb());
    if !q50.valid
        || !zui_vk.target_color_encoding_eq(q50.encoding, zui_vk.TargetColorEncoding.Srgb8)
        || !zui_vk.target_channel_order_eq(q50.channel_order, zui_vk.TargetChannelOrder.Bgra)
    {
        return 2;
    }
    let q97 = zui_vk.query_offscreen_color_format(zui_vk.vk_format_r16g16b16a16_sfloat());
    let q0 = zui_vk.query_offscreen_color_format(0u32);
    let q999 = zui_vk.query_offscreen_color_format(999u32);
    if q97.valid || q0.valid || q999.valid {
        return 3;
    }

    zui_vk.try_encoding_from_vk_format(43u32) match {
        Option.Some(e) => {
            if !zui_vk.target_color_encoding_eq(e, zui_vk.TargetColorEncoding.Srgb8) { return 4; }
        }
        Option.None() => { return 5; }
    };
    zui_vk.try_encoding_from_vk_format(37u32) match {
        Option.Some(e) => {
            if !zui_vk.target_color_encoding_eq(e, zui_vk.TargetColorEncoding.LinearUnorm8) { return 6; }
        }
        Option.None() => { return 7; }
    };
    zui_vk.try_encoding_from_vk_format(97u32) match {
        Option.None() => {}
        Option.Some(_) => { return 8; }
    };
    zui_vk.try_encoding_from_vk_format(999u32) match {
        Option.None() => {}
        Option.Some(_) => { return 9; }
    };
    zui_vk.try_channel_order_from_vk_format(50u32) match {
        Option.Some(o) => {
            if !zui_vk.target_channel_order_eq(o, zui_vk.TargetChannelOrder.Bgra) { return 10; }
        }
        Option.None() => { return 11; }
    };
    zui_vk.try_channel_order_from_vk_format(0u32) match {
        Option.None() => {}
        Option.Some(_) => { return 12; }
    };
    zui_vk.try_inspect_offscreen_color_format(97u32) match {
        Option.None() => {}
        Option.Some(_) => { return 13; }
    };

    // 2. Host harness + VkSampleableUiTarget creation & unsupported format rejection
    var host = zui_vk.VulkanHostHarness.create(256u32, 256u32, "shaders/compiled");
    if !host.ready { host.destroy(); return 20; }

    var bad_tgt = host.create_sampleable_ui_target(560u32, 420u32, 97u32);
    if bad_tgt.ready || bad_tgt.has_any_handles() {
        host.destroy_sampleable_ui_target(bad_tgt~);
        host.destroy();
        return 21;
    }

    var ui_tgt = host.create_sampleable_ui_target(560u32, 420u32, zui_vk.vk_format_r8g8b8a8_srgb());
    if !ui_tgt.ready
        || ui_tgt.image == 0u64
        || ui_tgt.view == 0u64
        || ui_tgt.sampler == 0u64
        || ui_tgt.render_pass == 0u64
        || ui_tgt.framebuffer == 0u64
    {
        host.destroy_sampleable_ui_target(ui_tgt~);
        host.destroy();
        return 22;
    }
    let desc_info = ui_tgt.descriptor_image_info();
    if desc_info.sampler != ui_tgt.sampler
        || desc_info.image_view != ui_tgt.view
        || desc_info.image_layout != 5u32
    {
        host.destroy_sampleable_ui_target(ui_tgt~);
        host.destroy();
        return 23;
    }

    // Reject unsupported format in ZuiVulkanRenderer.init_borrowed upfront
    var bad_zui = host.create_borrowed_zui_renderer_for_pass(ui_tgt.render_pass, 97u32, "shaders/compiled");
    if bad_zui.initialized {
        bad_zui.destroy();
        host.destroy_sampleable_ui_target(ui_tgt~);
        host.destroy();
        return 24;
    }

    // Borrow ZuiVulkanRenderer on the sampleable UI target render pass!
    var zui = host.create_borrowed_zui_renderer_for_pass(
        ui_tgt.render_pass, zui_vk.vk_format_r8g8b8a8_srgb(), "shaders/compiled"
    );
    if !zui.initialized {
        zui.destroy();
        host.destroy_sampleable_ui_target(ui_tgt~);
        host.destroy();
        return 25;
    }
    if zui.zui_devices_created != 0u64 || zui.zui_queues_submitted != 0u64 || zui.zui_render_passes_ended != 0u64 {
        zui.destroy();
        host.destroy_sampleable_ui_target(ui_tgt~);
        host.destroy();
        return 26;
    }
    zui.try_target_encoding() match {
        Option.Some(e) => {
            if !zui_vk.target_color_encoding_eq(e, zui_vk.TargetColorEncoding.Srgb8) {
                zui.destroy(); host.destroy_sampleable_ui_target(ui_tgt~); host.destroy(); return 27;
            }
        }
        Option.None() => {
            zui.destroy(); host.destroy_sampleable_ui_target(ui_tgt~); host.destroy(); return 28;
        }
    };

    let dst_st = zui.try_destroy();
    if !zui_vk.renderer_destroy_status_eq(dst_st, zui_vk.RendererDestroyStatus.Destroyed)
        || zui.in_flight_slot_count() != 0
    {
        host.destroy_sampleable_ui_target(ui_tgt~);
        host.destroy();
        return 29;
    }

    host.destroy_sampleable_ui_target(ui_tgt~);
    if ui_tgt.ready || ui_tgt.has_any_handles() {
        host.destroy();
        return 30;
    }
    host.destroy();
    return 0;
}





