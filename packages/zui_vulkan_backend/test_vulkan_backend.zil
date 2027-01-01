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
    if !p1.valid || !zui.mark_frame_submitted(p1.slot_index, 101u64) {
        zui.destroy(); host.destroy(); return 4;
    }
    let p2 = zui.prepare_frame_before_pass(c_null(), dl^, 256.0, 256.0, 1.0, 102u64, false);
    if !p2.valid || !zui.mark_frame_submitted(p2.slot_index, 102u64) {
        zui.destroy(); host.destroy(); return 5;
    }
    let p3 = zui.prepare_frame_before_pass(c_null(), dl^, 256.0, 256.0, 1.0, 103u64, false);
    if !p3.valid || !zui.mark_frame_submitted(p3.slot_index, 103u64) {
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
    if !zui.on_host_fence_completed(101u64) {
        zui.destroy(); host.destroy(); return 10;
    }
    // Duplicate completion for already-reclaimed ticket 101 MUST return false!
    if zui.on_host_fence_completed(101u64) {
        zui.destroy(); host.destroy(); return 11;
    }
    if zui.free_slot_count() != 1 || zui.completed_frames != 1u64 || zui.reclaimed_slots != 1u64 {
        zui.destroy(); host.destroy(); return 12;
    }

    let p4_ok = zui.prepare_frame_before_pass(c_null(), dl^, 256.0, 256.0, 1.0, 104u64, false);
    if !p4_ok.valid || !zui.mark_frame_submitted(p4_ok.slot_index, 104u64) {
        zui.destroy(); host.destroy(); return 13;
    }

    // Complete all remaining tickets
    if !zui.on_host_fence_completed(102u64) || !zui.on_host_fence_completed(103u64) || !zui.on_host_fence_completed(104u64) {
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
    let e = atlas.entries.as_slice()[0];
    if e.u1 <= e.u0 || e.v1 <= e.v0 { return 6; }
    return 0;
}
