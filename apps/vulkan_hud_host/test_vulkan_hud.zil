// Integration tests for `apps/vulkan_hud_host` runnable binary:
//   1. Existing Mode 1 + Mode 2 live Vulkan 1.3/1.4 batch draw & static 3D HUD PPM export
//   2. Mode 3 (`test_w2_interactive_settings_3d_hud_multi_frame_lavapipe`):
//      Formal multi-frame Interactive 3D Settings Panel HUD on real Lavapipe Vulkan verifying:
//        - 4 frames, 4 submits, 4 completions, 4 lease recycles, 0 in-flight at end, `Destroyed`
//        - Input routing isolation (inside HUD -> SettingsWorkbench 60Hz->120Hz + slider + CJK IME;
//          outside HUD -> 3D host camera yaw/pitch without mutating HUD!)
//        - Real GPU pixel diffs: Frame 1 vs Frame 2 strictly inside HUD (> 500 px, 0 outside),
//          Frame 2 vs Frame 3 3D background shift outside HUD (> 2000 px),
//          3D foreground gold overlay preserved on top of ZUI HUD across all 4 frames
//        - 125% HiDPI Frame 4 resize (960x600) on SAME VkDevice/VkRenderPass/ZuiVulkanRenderer
//          with 0 degraded glyphs & bright Chinese text pixels > 0
//        - `zui_devices_created == 0`, `in_pass_uploads == 0`

import main as app;
import vulkan_host_ctx as vctx;
import zui_abi;
import zui_2d;
import zui_gfx;
import zui_vulkan_backend as zui_vk;
import std.fs as fs;

extern "C" fn mkdtemp(template: u8~&) -> c_handle;
extern "C" fn rmdir(path: u8^&) -> i32;

fn create_unique_temp_dir(prefix: [u8]^) -> Vec<u8> {
    var tmpl: Vec<u8> = Vec.new();
    let _ = tmpl.reserve(prefix.len() + 8);
    var i: i64 = 0;
    while i < prefix.len() {
        tmpl.push(prefix[i]);
        i += 1;
    }
    var x: i32 = 0;
    while x < 6 {
        tmpl.push(88u8); // 'X'
        x += 1;
    }
    tmpl.push(0u8);
    let ptr = trust {
        let s = tmpl.as_mut_slice();
        mkdtemp(s[0].~&)
    };
    if ptr == c_null() {
        return Vec.new();
    }
    let _ = tmpl.pop();
    return tmpl;
}

fn remove_temp_dir(dir: [u8]^) {
    if dir.len() == 0 {
        return;
    }
    var c_dir: Vec<u8> = Vec.new();
    let _ = c_dir.reserve(dir.len() + 1);
    var i: i64 = 0;
    while i < dir.len() {
        c_dir.push(dir[i]);
        i += 1;
    }
    c_dir.push(0u8);
    trust {
        let s = c_dir.as_slice();
        let _ = rmdir(s[0].^&);
    }
}

fn join_test_path(dir: [u8]^, file: [u8]^) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    let _ = out.reserve(dir.len() + 1 + file.len());
    var i: i64 = 0;
    while i < dir.len() {
        out.push(dir[i]);
        i += 1;
    }
    if out.len() > 0 && out.as_slice()[out.len() - 1] != 47u8 {
        out.push(47u8);
    }
    i = 0;
    while i < file.len() {
        out.push(file[i]);
        i += 1;
    }
    return out;
}

pub fn test_vulkan_hud_host_runs_both_modes_and_exports_ppm() -> i32 {
    let tmp_dir = create_unique_temp_dir("/tmp/zui_w2_modes_");
    if tmp_dir.len() == 0 {
        return 89;
    }
    let p1 = join_test_path(tmp_dir.as_slice(), "zui_w2_test_batch.ppm");
    let p2 = join_test_path(tmp_dir.as_slice(), "zui_w2_test_hud.ppm");

    let rc = app.run_all_modes("", p1.as_slice(), p2.as_slice());
    if rc != 0 {
        let _ = fs.remove_file(p1.as_slice());
        let _ = fs.remove_file(p2.as_slice());
        remove_temp_dir(tmp_dir.as_slice());
        return rc;
    }

    let b1 = fs.read_to_bytes(p1.as_slice()) match {
        .ok(b) => { b }
        .err(_) => {
            let _ = fs.remove_file(p1.as_slice());
            let _ = fs.remove_file(p2.as_slice());
            remove_temp_dir(tmp_dir.as_slice());
            return 90;
        }
    };
    let b2 = fs.read_to_bytes(p2.as_slice()) match {
        .ok(b) => { b }
        .err(_) => {
            let _ = fs.remove_file(p1.as_slice());
            let _ = fs.remove_file(p2.as_slice());
            remove_temp_dir(tmp_dir.as_slice());
            return 91;
        }
    };
    let _ = fs.remove_file(p1.as_slice());
    let _ = fs.remove_file(p2.as_slice());
    remove_temp_dir(tmp_dir.as_slice());

    // P6 header + 480 * 320 * 3 = 460800 RGB bytes
    if b1.len() < 460810 || b2.len() < 460810 {
        return 92;
    }
    let s1 = b1.as_slice();
    let s2 = b2.as_slice();
    if s1[0] != 80u8 || s1[1] != 54u8 || s2[0] != 80u8 || s2[1] != 54u8 {
        return 93;
    }
    return 0;
}

pub fn test_w2_interactive_settings_3d_hud_multi_frame_lavapipe() -> i32 {
    let tmp_dir = create_unique_temp_dir("/tmp/zui_w2_hud_");
    if tmp_dir.len() == 0 {
        return 99;
    }
    let f1_ppm = join_test_path(tmp_dir.as_slice(), "frame1_hud_100pct.ppm");
    let f2_ppm = join_test_path(tmp_dir.as_slice(), "frame2_hud_120hz.ppm");
    let f3_ppm = join_test_path(tmp_dir.as_slice(), "frame3_camera_and_cjk.ppm");
    let f4_ppm = join_test_path(tmp_dir.as_slice(), "frame4_hidpi_125pct.ppm");

    let sum = app.run_interactive_3d_hud("", tmp_dir.as_slice());
    if !sum.ok {
        let _ = fs.remove_file(f1_ppm.as_slice());
        let _ = fs.remove_file(f2_ppm.as_slice());
        let _ = fs.remove_file(f3_ppm.as_slice());
        let _ = fs.remove_file(f4_ppm.as_slice());
        remove_temp_dir(tmp_dir.as_slice());
        return 100 + sum.error_stage;
    }

    app.print_interactive_hud_summary(sum^);
    let vrc = app.verify_interactive_3d_hud_summary(sum^);
    if vrc != 0 {
        let _ = fs.remove_file(f1_ppm.as_slice());
        let _ = fs.remove_file(f2_ppm.as_slice());
        let _ = fs.remove_file(f3_ppm.as_slice());
        let _ = fs.remove_file(f4_ppm.as_slice());
        remove_temp_dir(tmp_dir.as_slice());
        return 200 + vrc;
    }

    // Explicit double-check of core architectural & lifecycle invariants
    if sum.frames_rendered != 4u64 || sum.host_queue_submits != 4u64 {
        let _ = fs.remove_file(f1_ppm.as_slice());
        let _ = fs.remove_file(f2_ppm.as_slice());
        let _ = fs.remove_file(f3_ppm.as_slice());
        let _ = fs.remove_file(f4_ppm.as_slice());
        remove_temp_dir(tmp_dir.as_slice());
        return 230;
    }
    if sum.submitted_frames != 4u64 || sum.completed_frames != 4u64 || sum.reclaimed_slots != 4u64 {
        let _ = fs.remove_file(f1_ppm.as_slice());
        let _ = fs.remove_file(f2_ppm.as_slice());
        let _ = fs.remove_file(f3_ppm.as_slice());
        let _ = fs.remove_file(f4_ppm.as_slice());
        remove_temp_dir(tmp_dir.as_slice());
        return 231;
    }
    if sum.in_flight_at_shutdown != 0 || !sum.clean_destroy_status_destroyed {
        let _ = fs.remove_file(f1_ppm.as_slice());
        let _ = fs.remove_file(f2_ppm.as_slice());
        let _ = fs.remove_file(f3_ppm.as_slice());
        let _ = fs.remove_file(f4_ppm.as_slice());
        remove_temp_dir(tmp_dir.as_slice());
        return 232;
    }
    if sum.zui_devices_created != 0u64 || sum.in_pass_uploads_total != 0u64 {
        let _ = fs.remove_file(f1_ppm.as_slice());
        let _ = fs.remove_file(f2_ppm.as_slice());
        let _ = fs.remove_file(f3_ppm.as_slice());
        let _ = fs.remove_file(f4_ppm.as_slice());
        remove_temp_dir(tmp_dir.as_slice());
        return 233;
    }
    if sum.degraded_f1 != 0u64 || sum.degraded_f2 != 0u64 || sum.degraded_f3 != 0u64 || sum.degraded_f4_hidpi != 0u64 {
        let _ = fs.remove_file(f1_ppm.as_slice());
        let _ = fs.remove_file(f2_ppm.as_slice());
        let _ = fs.remove_file(f3_ppm.as_slice());
        let _ = fs.remove_file(f4_ppm.as_slice());
        remove_temp_dir(tmp_dir.as_slice());
        return 234;
    }
    if sum.hidpi_f4_bright_text_px <= 0 {
        let _ = fs.remove_file(f1_ppm.as_slice());
        let _ = fs.remove_file(f2_ppm.as_slice());
        let _ = fs.remove_file(f3_ppm.as_slice());
        let _ = fs.remove_file(f4_ppm.as_slice());
        remove_temp_dir(tmp_dir.as_slice());
        return 235;
    }
    if sum.diff_f1_f2_inside_hud <= 500 || sum.diff_f1_f2_outside_hud != 0 {
        let _ = fs.remove_file(f1_ppm.as_slice());
        let _ = fs.remove_file(f2_ppm.as_slice());
        let _ = fs.remove_file(f3_ppm.as_slice());
        let _ = fs.remove_file(f4_ppm.as_slice());
        remove_temp_dir(tmp_dir.as_slice());
        return 236;
    }
    if sum.diff_f2_f3_outside_hud <= 2000 || !sum.fg_gold_intact_all_4_frames {
        let _ = fs.remove_file(f1_ppm.as_slice());
        let _ = fs.remove_file(f2_ppm.as_slice());
        let _ = fs.remove_file(f3_ppm.as_slice());
        let _ = fs.remove_file(f4_ppm.as_slice());
        remove_temp_dir(tmp_dir.as_slice());
        return 237;
    }

    // Verify all 4 P6 PPM snapshots written cleanly into the per-run temp directory
    let b1 = fs.read_to_bytes(f1_ppm.as_slice()) match {
        .ok(b) => b,
        .err(_) => {
            let _ = fs.remove_file(f1_ppm.as_slice());
            let _ = fs.remove_file(f2_ppm.as_slice());
            let _ = fs.remove_file(f3_ppm.as_slice());
            let _ = fs.remove_file(f4_ppm.as_slice());
            remove_temp_dir(tmp_dir.as_slice());
            return 240;
        }
    };
    let b2 = fs.read_to_bytes(f2_ppm.as_slice()) match {
        .ok(b) => b,
        .err(_) => {
            let _ = fs.remove_file(f1_ppm.as_slice());
            let _ = fs.remove_file(f2_ppm.as_slice());
            let _ = fs.remove_file(f3_ppm.as_slice());
            let _ = fs.remove_file(f4_ppm.as_slice());
            remove_temp_dir(tmp_dir.as_slice());
            return 241;
        }
    };
    let b3 = fs.read_to_bytes(f3_ppm.as_slice()) match {
        .ok(b) => b,
        .err(_) => {
            let _ = fs.remove_file(f1_ppm.as_slice());
            let _ = fs.remove_file(f2_ppm.as_slice());
            let _ = fs.remove_file(f3_ppm.as_slice());
            let _ = fs.remove_file(f4_ppm.as_slice());
            remove_temp_dir(tmp_dir.as_slice());
            return 242;
        }
    };
    let b4 = fs.read_to_bytes(f4_ppm.as_slice()) match {
        .ok(b) => b,
        .err(_) => {
            let _ = fs.remove_file(f1_ppm.as_slice());
            let _ = fs.remove_file(f2_ppm.as_slice());
            let _ = fs.remove_file(f3_ppm.as_slice());
            let _ = fs.remove_file(f4_ppm.as_slice());
            remove_temp_dir(tmp_dir.as_slice());
            return 243;
        }
    };
    let _ = fs.remove_file(f1_ppm.as_slice());
    let _ = fs.remove_file(f2_ppm.as_slice());
    let _ = fs.remove_file(f3_ppm.as_slice());
    let _ = fs.remove_file(f4_ppm.as_slice());
    remove_temp_dir(tmp_dir.as_slice());

    // 768 * 480 * 3 = 1,105,920 bytes; 960 * 600 * 3 = 1,728,000 bytes
    if b1.len() < 1105930 || b2.len() < 1105930 || b3.len() < 1105930 || b4.len() < 1728010 {
        return 244;
    }
    if b1.as_slice()[0] != 80u8 || b1.as_slice()[1] != 54u8
        || b4.as_slice()[0] != 80u8 || b4.as_slice()[1] != 54u8
    {
        return 245;
    }
    return 0;
}

// Regression 1: Repeated pre-submit & vkQueueSubmit failures across > ring capacity (3 slots)
// MUST NEVER leak ZuiVulkanRenderer slots, atlas staging locks, or zui_gfx tickets,
// MUST NOT promote PendingUpload glyphs to GpuCommitted, and MUST allow a subsequent
// normal frame to succeed cleanly.
pub fn test_w2_fault_repeated_submit_failures_no_slot_or_ticket_leak() -> i32 {
    let hud_rect = zui_abi.RectF.new(24.0, 24.0, 480.0, 340.0);
    var session = app.Interactive3DHudSession.create("", 768.0, 480.0, hud_rect);
    if !session.initialized {
        let _ = session.shutdown();
        return 301;
    }

    // Phase A: 2 failed begin_frame_cmd() attempts -> Pending zui_gfx ticket discarded cleanly
    session.host.inject_begin_cmd_rc = vctx.vk_error_out_of_host_memory();
    var b_i: i32 = 0;
    while b_i < 2 {
        let r = session.render_frame();
        if r.ok || r.error_stage != 4 {
            let _ = session.shutdown();
            return 302;
        }
        if !vctx.host_wait_outcome_eq(r.wait_outcome, vctx.HostWaitOutcome.NotSubmitted) {
            let _ = session.shutdown();
            return 303;
        }
        if session.dev_state.active_slot_count() != 0 || session.zui.occupied_slot_count() != 0 {
            let _ = session.shutdown();
            return 304;
        }
        b_i += 1;
    }
    session.host.inject_begin_cmd_rc = 0;

    // Phase B: 6 consecutive vkQueueSubmit failures (> 3-slot upload ring capacity!)
    session.host.inject_submit_rc = vctx.vk_error_out_of_host_memory();
    var s_i: i32 = 0;
    while s_i < 6 {
        let r = session.render_frame();
        if r.ok || r.error_stage != 7 {
            let _ = session.shutdown();
            return 310;
        }
        if !vctx.host_wait_outcome_eq(r.wait_outcome, vctx.HostWaitOutcome.NotSubmitted) {
            let _ = session.shutdown();
            return 311;
        }
        if session.frames_rendered != 0u64 || session.host.host_queue_submits != 0u64 {
            let _ = session.shutdown();
            return 312;
        }
        if session.zui.submitted_frames != 0u64 || session.zui.completed_frames != 0u64 {
            let _ = session.shutdown();
            return 313;
        }
        if session.zui.in_flight_slot_count() != 0 || session.zui.reserved_slot_count() != 0 || session.zui.occupied_slot_count() != 0 {
            let _ = session.shutdown();
            return 314;
        }
        if session.zui.is_atlas_staging_in_flight() {
            let _ = session.shutdown();
            return 315;
        }
        if session.dev_state.active_slot_count() != 0 || session.dev_state.in_flight_count() != 0 || session.dev_state.total_completed_tickets != 0u64 {
            let _ = session.shutdown();
            return 316;
        }
        s_i += 1;
    }
    if session.zui.submit_failed_frames != 6u64 || session.zui.prepass_uploads_count != 6u64 {
        let _ = session.shutdown();
        return 317;
    }
    if session.dev_state.total_discarded_tickets != 8u64 {
        let _ = session.shutdown();
        return 318;
    }

    // Phase C: Clear fault injection -> real normal frame MUST succeed cleanly and commit atlas!
    session.host.inject_submit_rc = 0;
    let ok_rep = session.render_frame();
    if !ok_rep.ok || ok_rep.error_stage != 0 {
        let _ = session.shutdown();
        return 320;
    }
    if !vctx.host_wait_outcome_eq(ok_rep.wait_outcome, vctx.HostWaitOutcome.FenceSignaled) {
        let _ = session.shutdown();
        return 321;
    }
    // Glyphs had been reverted to CpuOnly on submit failures, so this first real frame uploads & commits them
    if ok_rep.prepass_uploads_this_frame != 1u64 || ok_rep.degraded_missing_glyphs != 0u64 || ok_rep.gpu_ready_glyphs == 0u32 {
        let _ = session.shutdown();
        return 322;
    }
    if session.frames_rendered != 1u64 || session.host.host_queue_submits != 1u64 {
        let _ = session.shutdown();
        return 323;
    }
    if session.zui.submitted_frames != 1u64 || session.zui.completed_frames != 1u64 {
        let _ = session.shutdown();
        return 324;
    }
    if session.zui.in_flight_slot_count() != 0 || session.zui.reserved_slot_count() != 0 || session.zui.is_atlas_staging_in_flight() {
        let _ = session.shutdown();
        return 325;
    }
    if session.dev_state.total_completed_tickets != 1u64 || session.dev_state.active_slot_count() != 0 {
        let _ = session.shutdown();
        return 326;
    }

    // Phase D: Second real frame sees glyphs already GpuCommitted (0 prepass uploads)
    let warm_rep = session.render_frame();
    if !warm_rep.ok || warm_rep.prepass_uploads_this_frame != 0u64 || warm_rep.degraded_missing_glyphs != 0u64 {
        let _ = session.shutdown();
        return 327;
    }

    let st = session.shutdown();
    if !zui_vk.renderer_destroy_status_eq(st, zui_vk.RendererDestroyStatus.Destroyed) {
        return 328;
    }
    if !session.zui.destroyed_gpu_resources || !session.host.destroyed_vulkan_handles {
        return 329;
    }
    return 0;
}

// Regression 2: Dual wait failure (vkWaitForFences = VK_TIMEOUT AND vkDeviceWaitIdle = error)
// after a REAL vkQueueSubmit MUST:
//   1. Preserve in-flight lease ownership & unconfirmed ticket (has_unconfirmed_frame == true).
//   2. Block subsequent render_frame() BEFORE issuing a new GFX ticket or calling begin_frame_cmd /
//      vkResetCommandBuffer while the prior submission remains unconfirmed!
//   3. Defer shutdown with BusyInFlightDeferred without freeing ZUI or host handles.
//   4. On recovery shutdown (both fence-signaled & device-idle-confirmed paths), settle BOTH the
//      ZUI lease AND the zui_gfx Submitted ticket so 0 Submitted tickets and 0 active slots remain!
pub fn test_w2_fault_dual_wait_failure_defers_reclaim_and_teardown() -> i32 {
    let hud_rect = zui_abi.RectF.new(24.0, 24.0, 480.0, 340.0);
    var session = app.Interactive3DHudSession.create("", 768.0, 480.0, hud_rect);
    if !session.initialized {
        let _ = session.shutdown();
        return 401;
    }

    session.host.inject_fence_wait_rc = vctx.vk_timeout();
    session.host.inject_device_idle_rc = vctx.vk_error_out_of_host_memory();

    let rep = session.render_frame();
    if rep.ok || rep.error_stage != 8 {
        session.host.inject_fence_wait_rc = 0;
        session.host.inject_device_idle_rc = 0;
        let _ = session.shutdown();
        return 402;
    }
    if !vctx.host_wait_outcome_eq(rep.wait_outcome, vctx.HostWaitOutcome.UnconfirmedWaitFailed) {
        session.host.inject_fence_wait_rc = 0;
        session.host.inject_device_idle_rc = 0;
        let _ = session.shutdown();
        return 403;
    }
    // Real submit happened, wait unconfirmed -> NOT completed, slot stays strictly InFlight, atlas staging stays locked!
    if !session.has_unconfirmed_frame || session.unconfirmed_ticket_id == 0u64 || !session.unconfirmed_lease.is_valid() {
        session.host.inject_fence_wait_rc = 0;
        session.host.inject_device_idle_rc = 0;
        let _ = session.shutdown();
        return 404;
    }
    if session.host.host_queue_submits != 1u64 || session.host.begin_cmd_calls != 1u64 || session.zui.submitted_frames != 1u64 {
        session.host.inject_fence_wait_rc = 0;
        session.host.inject_device_idle_rc = 0;
        let _ = session.shutdown();
        return 405;
    }
    if session.frames_rendered != 0u64 || session.zui.completed_frames != 0u64 || session.zui.reclaimed_slots != 0u64 {
        session.host.inject_fence_wait_rc = 0;
        session.host.inject_device_idle_rc = 0;
        let _ = session.shutdown();
        return 406;
    }
    if session.zui.in_flight_slot_count() != 1 || session.zui.reserved_slot_count() != 0 || !session.zui.is_atlas_staging_in_flight() {
        session.host.inject_fence_wait_rc = 0;
        session.host.inject_device_idle_rc = 0;
        let _ = session.shutdown();
        return 407;
    }
    if session.dev_state.total_completed_tickets != 0u64 || session.dev_state.total_discarded_tickets != 0u64
        || session.dev_state.active_slot_count() != 1
        || session.dev_state.count_tickets_in_state(zui_gfx.TicketState.Submitted) != 1
    {
        session.host.inject_fence_wait_rc = 0;
        session.host.inject_device_idle_rc = 0;
        let _ = session.shutdown();
        return 408;
    }

    // GPT-6 exact repro: while wait fault is STILL active AND inject_begin_cmd_rc = -1,
    // calling render_frame() MUST fail BEFORE issuing any new GFX ticket AND BEFORE entering
    // begin_frame_cmd() (NOT stage 4, 0 discarded tickets, begin_cmd_calls unchanged at 1!).
    session.host.inject_begin_cmd_rc = vctx.vk_error_out_of_host_memory();
    let rep_blocked = session.render_frame();
    session.host.inject_begin_cmd_rc = 0;
    if rep_blocked.ok || rep_blocked.error_stage != 3 {
        session.host.inject_fence_wait_rc = 0;
        session.host.inject_device_idle_rc = 0;
        let _ = session.shutdown();
        return 409;
    }
    if !vctx.host_wait_outcome_eq(rep_blocked.wait_outcome, vctx.HostWaitOutcome.UnconfirmedWaitFailed) {
        session.host.inject_fence_wait_rc = 0;
        session.host.inject_device_idle_rc = 0;
        let _ = session.shutdown();
        return 410;
    }
    if session.host.begin_cmd_calls != 1u64 || session.host.host_queue_submits != 1u64 {
        session.host.inject_fence_wait_rc = 0;
        session.host.inject_device_idle_rc = 0;
        let _ = session.shutdown();
        return 411;
    }
    if session.dev_state.total_discarded_tickets != 0u64 || session.dev_state.active_slot_count() != 1
        || session.dev_state.count_tickets_in_state(zui_gfx.TicketState.Submitted) != 1
        || !session.has_unconfirmed_frame
    {
        session.host.inject_fence_wait_rc = 0;
        session.host.inject_device_idle_rc = 0;
        let _ = session.shutdown();
        return 412;
    }

    // Attempt shutdown while device idle STILL fails -> MUST defer and NOT destroy GPU handles!
    let st_deferred = session.shutdown();
    if !zui_vk.renderer_destroy_status_eq(st_deferred, zui_vk.RendererDestroyStatus.BusyInFlightDeferred) {
        session.host.inject_fence_wait_rc = 0;
        session.host.inject_device_idle_rc = 0;
        let _ = session.shutdown();
        return 413;
    }
    if session.zui.destroyed_gpu_resources || !session.zui.destroy_deferred || !session.zui.destroy_skipped_in_flight {
        session.host.inject_fence_wait_rc = 0;
        session.host.inject_device_idle_rc = 0;
        let _ = session.shutdown();
        return 414;
    }
    if session.host.destroyed_vulkan_handles || !session.host.destroy_skipped_in_flight {
        session.host.inject_fence_wait_rc = 0;
        session.host.inject_device_idle_rc = 0;
        let _ = session.shutdown();
        return 415;
    }
    if !session.has_unconfirmed_frame || session.zui.in_flight_slot_count() != 1 || !session.zui.is_atlas_staging_in_flight()
        || session.dev_state.active_slot_count() != 1
        || session.dev_state.count_tickets_in_state(zui_gfx.TicketState.Submitted) != 1
    {
        session.host.inject_fence_wait_rc = 0;
        session.host.inject_device_idle_rc = 0;
        let _ = session.shutdown();
        return 416;
    }

    // Recovery Case A (shutdown settles): clear wait fault -> second shutdown settles BOTH
    // ZUI lease AND zui_gfx Submitted ticket, leaving 0 active slots and 0 Submitted tickets!
    session.host.inject_fence_wait_rc = 0;
    session.host.inject_device_idle_rc = 0;
    let st_clean = session.shutdown();
    if !zui_vk.renderer_destroy_status_eq(st_clean, zui_vk.RendererDestroyStatus.Destroyed) {
        return 417;
    }
    if !session.zui.destroyed_gpu_resources || !session.host.destroyed_vulkan_handles {
        return 418;
    }
    if session.has_unconfirmed_frame || session.zui.in_flight_slot_count() != 0 || session.zui.is_atlas_staging_in_flight() {
        return 419;
    }
    if session.dev_state.active_slot_count() != 0
        || session.dev_state.count_tickets_in_state(zui_gfx.TicketState.Submitted) != 0
        || session.dev_state.total_completed_tickets != 1u64
        || session.frames_rendered != 1u64
        || session.zui.completed_frames != 1u64
    {
        return 420;
    }

    // Recovery Case A2 (shutdown settles via vkDeviceWaitIdle fallback while fence stays VK_TIMEOUT):
    var s_idle = app.Interactive3DHudSession.create("", 768.0, 480.0, hud_rect);
    if !s_idle.initialized {
        let _ = s_idle.shutdown();
        return 421;
    }
    s_idle.host.inject_fence_wait_rc = vctx.vk_timeout();
    s_idle.host.inject_device_idle_rc = vctx.vk_error_out_of_host_memory();
    let r_i1 = s_idle.render_frame();
    if r_i1.ok || r_i1.error_stage != 8 || !s_idle.has_unconfirmed_frame {
        s_idle.host.inject_fence_wait_rc = 0;
        s_idle.host.inject_device_idle_rc = 0;
        let _ = s_idle.shutdown();
        return 422;
    }
    let st_i_def = s_idle.shutdown();
    if !zui_vk.renderer_destroy_status_eq(st_i_def, zui_vk.RendererDestroyStatus.BusyInFlightDeferred) {
        s_idle.host.inject_fence_wait_rc = 0;
        s_idle.host.inject_device_idle_rc = 0;
        let _ = s_idle.shutdown();
        return 423;
    }
    // Keep fence timed out, allow real vkDeviceWaitIdle to confirm idle -> DestroyedAfterDeviceIdle with 0 Submitted tickets!
    s_idle.host.inject_device_idle_rc = 0;
    let st_i_done = s_idle.shutdown();
    if !zui_vk.renderer_destroy_status_eq(st_i_done, zui_vk.RendererDestroyStatus.DestroyedAfterDeviceIdle) {
        return 424;
    }
    if !s_idle.zui.destroyed_gpu_resources || !s_idle.host.destroyed_vulkan_handles
        || s_idle.has_unconfirmed_frame || s_idle.zui.in_flight_slot_count() != 0
        || s_idle.dev_state.active_slot_count() != 0
        || s_idle.dev_state.count_tickets_in_state(zui_gfx.TicketState.Submitted) != 0
        || s_idle.dev_state.total_completed_tickets != 1u64
    {
        return 425;
    }
    return 0;
}

// Regression 2B (Recovery Case B): After dual wait failure, clearing the wait fault and
// retrying render_frame() MUST settle the prior unconfirmed frame FIRST (completing its ZUI lease
// & GFX ticket and committing its atlas), then cleanly record & complete the new frame!
pub fn test_w2_fault_dual_wait_failure_retry_render_frame_recovery() -> i32 {
    let hud_rect = zui_abi.RectF.new(24.0, 24.0, 480.0, 340.0);
    var session = app.Interactive3DHudSession.create("", 768.0, 480.0, hud_rect);
    if !session.initialized {
        let _ = session.shutdown();
        return 451;
    }

    session.host.inject_fence_wait_rc = vctx.vk_timeout();
    session.host.inject_device_idle_rc = vctx.vk_error_out_of_host_memory();
    let r1 = session.render_frame();
    if r1.ok || r1.error_stage != 8
        || !vctx.host_wait_outcome_eq(r1.wait_outcome, vctx.HostWaitOutcome.UnconfirmedWaitFailed)
        || !session.has_unconfirmed_frame
        || session.host.host_queue_submits != 1u64
        || session.host.begin_cmd_calls != 1u64
        || session.zui.in_flight_slot_count() != 1
        || session.dev_state.active_slot_count() != 1
        || session.dev_state.count_tickets_in_state(zui_gfx.TicketState.Submitted) != 1
    {
        session.host.inject_fence_wait_rc = 0;
        session.host.inject_device_idle_rc = 0;
        let _ = session.shutdown();
        return 452;
    }

    // Clear wait fault -> retry render_frame(): settles frame 1 first, then records & completes frame 2!
    session.host.inject_fence_wait_rc = 0;
    session.host.inject_device_idle_rc = 0;
    let r2 = session.render_frame();
    if !r2.ok || r2.error_stage != 0
        || !vctx.host_wait_outcome_eq(r2.wait_outcome, vctx.HostWaitOutcome.FenceSignaled)
        || r2.frame_index != 2u64
        || r2.prepass_uploads_this_frame != 0u64
        || r2.degraded_missing_glyphs != 0u64
    {
        let _ = session.shutdown();
        return 453;
    }
    if session.has_unconfirmed_frame
        || session.host.host_queue_submits != 2u64
        || session.host.begin_cmd_calls != 2u64
        || session.frames_rendered != 2u64
        || session.zui.submitted_frames != 2u64
        || session.zui.completed_frames != 2u64
        || session.zui.reclaimed_slots != 2u64
        || session.zui.in_flight_slot_count() != 0
        || session.zui.is_atlas_staging_in_flight()
    {
        let _ = session.shutdown();
        return 454;
    }
    if session.dev_state.total_completed_tickets != 2u64
        || session.dev_state.active_slot_count() != 0
        || session.dev_state.count_tickets_in_state(zui_gfx.TicketState.Submitted) != 0
        || session.dev_state.total_discarded_tickets != 0u64
    {
        let _ = session.shutdown();
        return 455;
    }

    let st = session.shutdown();
    if !zui_vk.renderer_destroy_status_eq(st, zui_vk.RendererDestroyStatus.Destroyed) {
        return 456;
    }
    if !session.zui.destroyed_gpu_resources || !session.host.destroyed_vulkan_handles {
        return 457;
    }
    return 0;
}

// Regression 3: VK_ERROR_DEVICE_LOST (-4) during fence wait or fallback idle wait MUST NOT
// call on_host_fence_completed, MUST route shutdown through destroy_on_device_lost(),
// and fallback vkDeviceWaitIdle == VK_SUCCESS after VK_TIMEOUT MUST classify as DeviceIdleConfirmed.
pub fn test_w2_fault_device_lost_and_device_idle_fallback() -> i32 {
    let hud_rect = zui_abi.RectF.new(24.0, 24.0, 480.0, 340.0);

    // Case A: vkWaitForFences returns VK_ERROR_DEVICE_LOST (-4)
    var s1 = app.Interactive3DHudSession.create("", 768.0, 480.0, hud_rect);
    if !s1.initialized {
        let _ = s1.shutdown();
        return 501;
    }
    s1.host.inject_fence_wait_rc = vctx.vk_error_device_lost();
    s1.host.inject_device_idle_rc = vctx.vk_error_device_lost();
    let r1 = s1.render_frame();
    if r1.ok || r1.error_stage != 8 || !vctx.host_wait_outcome_eq(r1.wait_outcome, vctx.HostWaitOutcome.DeviceLost) {
        let _ = s1.shutdown();
        return 502;
    }
    if !s1.host.device_lost || s1.frames_rendered != 0u64 || s1.zui.completed_frames != 0u64 || s1.zui.reclaimed_slots != 0u64 {
        let _ = s1.shutdown();
        return 503;
    }
    if s1.zui.in_flight_slot_count() != 1 || !s1.zui.is_atlas_staging_in_flight() {
        let _ = s1.shutdown();
        return 504;
    }
    if s1.dev_state.alive || s1.dev_state.total_device_lost_tickets != 1u64 || s1.dev_state.total_completed_tickets != 0u64 || s1.dev_state.active_slot_count() != 0 {
        let _ = s1.shutdown();
        return 505;
    }
    let st1 = s1.shutdown();
    if !zui_vk.renderer_destroy_status_eq(st1, zui_vk.RendererDestroyStatus.DestroyedOnDeviceLost) {
        return 506;
    }
    if !s1.zui.device_lost_teardown || !s1.zui.destroyed_gpu_resources || !s1.host.destroyed_vulkan_handles {
        return 507;
    }

    // Case B: vkWaitForFences returns VK_TIMEOUT (2), fallback vkDeviceWaitIdle returns VK_ERROR_DEVICE_LOST (-4)
    var s2 = app.Interactive3DHudSession.create("", 768.0, 480.0, hud_rect);
    if !s2.initialized {
        let _ = s2.shutdown();
        return 511;
    }
    s2.host.inject_fence_wait_rc = vctx.vk_timeout();
    s2.host.inject_device_idle_rc = vctx.vk_error_device_lost();
    let r2 = s2.render_frame();
    if r2.ok || r2.error_stage != 8 || !vctx.host_wait_outcome_eq(r2.wait_outcome, vctx.HostWaitOutcome.DeviceLost) {
        let _ = s2.shutdown();
        return 512;
    }
    if !s2.host.device_lost || s2.zui.completed_frames != 0u64 || s2.zui.in_flight_slot_count() != 1 || !s2.zui.is_atlas_staging_in_flight() {
        let _ = s2.shutdown();
        return 513;
    }
    if s2.dev_state.alive || s2.dev_state.total_device_lost_tickets != 1u64 {
        let _ = s2.shutdown();
        return 514;
    }
    let st2 = s2.shutdown();
    if !zui_vk.renderer_destroy_status_eq(st2, zui_vk.RendererDestroyStatus.DestroyedOnDeviceLost) {
        return 515;
    }
    if !s2.zui.device_lost_teardown || !s2.zui.destroyed_gpu_resources || !s2.host.destroyed_vulkan_handles {
        return 516;
    }

    // Case C: vkWaitForFences returns VK_TIMEOUT (2), real fallback vkDeviceWaitIdle returns VK_SUCCESS (0)
    // -> classified as DeviceIdleConfirmed, safely completes lease & gfx ticket, clean Destroyed shutdown!
    var s3 = app.Interactive3DHudSession.create("", 768.0, 480.0, hud_rect);
    if !s3.initialized {
        let _ = s3.shutdown();
        return 521;
    }
    s3.host.inject_fence_wait_rc = vctx.vk_timeout();
    s3.host.inject_device_idle_rc = 0;
    let r3 = s3.render_frame();
    if !r3.ok || !vctx.host_wait_outcome_eq(r3.wait_outcome, vctx.HostWaitOutcome.DeviceIdleConfirmed) {
        let _ = s3.shutdown();
        return 522;
    }
    if s3.frames_rendered != 1u64 || s3.zui.completed_frames != 1u64 || s3.zui.in_flight_slot_count() != 0 || s3.zui.is_atlas_staging_in_flight() {
        let _ = s3.shutdown();
        return 523;
    }
    if s3.dev_state.total_completed_tickets != 1u64 || s3.dev_state.active_slot_count() != 0 {
        let _ = s3.shutdown();
        return 524;
    }
    let st3 = s3.shutdown();
    if !zui_vk.renderer_destroy_status_eq(st3, zui_vk.RendererDestroyStatus.Destroyed) {
        return 525;
    }
    if !s3.zui.destroyed_gpu_resources || !s3.host.destroyed_vulkan_handles {
        return 526;
    }
    return 0;
}

fn hud_abs_diff_u8(a: u8, b: u8) -> i64 {
    let d = i64(a) - i64(b);
    return if d < 0 { -d } else { d };
}

fn hud_sample_rgba(buf: [u8]^, w: i64, x: i64, y: i64) -> zui_vk.RgbaPixel {
    let at = (y * w + x) * 4;
    if at < 0 || at + 3 >= buf.len() {
        return zui_vk.RgbaPixel { r: 0u8, g: 0u8, b: 0u8, a: 0u8 };
    }
    return zui_vk.RgbaPixel { r: buf[at], g: buf[at + 1], b: buf[at + 2], a: buf[at + 3] };
}

fn hud_pixel_near(p: zui_vk.RgbaPixel, r: u8, g: u8, b: u8, tol: i64) -> bool {
    return hud_abs_diff_u8(p.r, r) <= tol
        && hud_abs_diff_u8(p.g, g) <= tol
        && hud_abs_diff_u8(p.b, b) <= tol;
}

fn hud_ppm_payload_offset(ppm: [u8]^) -> i64 {
    if ppm.len() < 11 || ppm[0] != 80u8 || ppm[1] != 54u8 || ppm[2] != 10u8 {
        return -1;
    }
    var nl: i64 = 0;
    var i: i64 = 0;
    while i < ppm.len() {
        if ppm[i] == 10u8 {
            nl += 1;
            if nl == 3 { return i + 1; }
        }
        i += 1;
    }
    return -1;
}

fn hud_sample_ppm_rgb(ppm: [u8]^, off: i64, w: i64, x: i64, y: i64) -> zui_vk.RgbaPixel {
    if off < 0 {
        return zui_vk.RgbaPixel { r: 0u8, g: 0u8, b: 0u8, a: 0u8 };
    }
    let at = off + (y * w + x) * 3;
    if at < off || at + 2 >= ppm.len() {
        return zui_vk.RgbaPixel { r: 0u8, g: 0u8, b: 0u8, a: 0u8 };
    }
    return zui_vk.RgbaPixel { r: ppm[at], g: ppm[at + 1], b: ppm[at + 2], a: 255u8 };
}

// Round-20 Interactive 3D HUD Color Parity Regression:
// Verifies that real Mode 3 `Interactive3DHudSession` Frame 1 renders into `VK_FORMAT_R8G8B8A8_SRGB`
// with exact SoftwareSurface parity for dark panel background #151B24 (21,27,36) ± 1 at (400,305)
// and slider interior (0,105,205) ± 1 at (90,133), and that display PPM export does NOT double-encode.
pub fn test_w2_r20_interactive_3d_hud_srgb_color_parity() -> i32 {
    let hud_rect = zui_abi.RectF.new(24.0, 24.0, 480.0, 340.0);
    var session = app.Interactive3DHudSession.create("", 768.0, 480.0, hud_rect);
    if !session.initialized {
        let _ = session.shutdown();
        return 601;
    }
    if session.host.color_format != zui_vk.vk_format_r8g8b8a8_srgb()
        || !zui_vk.target_color_encoding_eq(session.host.target_encoding(), zui_vk.TargetColorEncoding.Srgb8)
    {
        let _ = session.shutdown();
        return 602;
    }

    let f1 = session.render_frame();
    if !f1.ok || f1.target_format != zui_vk.vk_format_r8g8b8a8_srgb()
        || !zui_vk.target_color_encoding_eq(f1.target_encoding, zui_vk.TargetColorEncoding.Srgb8)
    {
        let _ = session.shutdown();
        return 603;
    }

    // Build exact reference SoftwareSurface from the SAME SettingsWorkbench DrawList
    let env = session.current_layout_env();
    let dl = session.workbench.build_draw_list(env^);
    var sw = zui_2d.SoftwareSurface.new(768, 480, 1.0, zui_abi.SurfaceId.new(31u64, 1u64));
    sw.clear(zui_abi.LinearRgba.from_straight(0.0f32, 0.0f32, 0.0f32, 1.0f32));
    sw.rasterize(dl^);
    let sw_rgba = sw.to_srgb8_rgba();

    // 1. Dark panel background #151B24 = (21, 27, 36) at (400, 305)
    let sw_bg = hud_sample_rgba(sw_rgba.as_slice(), 768, 400, 305);
    let vk_bg = hud_sample_rgba(f1.rgba_pixels.as_slice(), 768, 400, 305);
    if !hud_pixel_near(sw_bg, 21u8, 27u8, 36u8, 1) {
        let _ = session.shutdown();
        return 604;
    }
    if !hud_pixel_near(vk_bg, 21u8, 27u8, 36u8, 1) {
        let _ = session.shutdown();
        return 605;
    }
    if !hud_pixel_near(vk_bg, sw_bg.r, sw_bg.g, sw_bg.b, 1) {
        let _ = session.shutdown();
        return 606;
    }

    // 2. Slider interior blue (0, 105, 205) at (90, 133)
    let sw_sl = hud_sample_rgba(sw_rgba.as_slice(), 768, 90, 133);
    let vk_sl = hud_sample_rgba(f1.rgba_pixels.as_slice(), 768, 90, 133);
    if !hud_pixel_near(sw_sl, 0u8, 105u8, 205u8, 1) {
        let _ = session.shutdown();
        return 607;
    }
    if !hud_pixel_near(vk_sl, 0u8, 105u8, 205u8, 1) {
        let _ = session.shutdown();
        return 608;
    }
    if !hud_pixel_near(vk_sl, sw_sl.r, sw_sl.g, sw_sl.b, 1) {
        let _ = session.shutdown();
        return 609;
    }

    // 3. Display PPM export on Srgb8 preserves exact (21,27,36) & (0,105,205) with ZERO double-encoding
    let ppm = vctx.encode_display_srgb_ppm(f1.rgba_pixels.as_slice(), f1.phys_width, f1.phys_height, f1.target_encoding);
    let off = hud_ppm_payload_offset(ppm.as_slice());
    if off < 0 {
        let _ = session.shutdown();
        return 610;
    }
    let ppm_bg = hud_sample_ppm_rgb(ppm.as_slice(), off, 768, 400, 305);
    let ppm_sl = hud_sample_ppm_rgb(ppm.as_slice(), off, 768, 90, 133);
    if !hud_pixel_near(ppm_bg, 21u8, 27u8, 36u8, 1) || !hud_pixel_near(ppm_sl, 0u8, 105u8, 205u8, 1) {
        let _ = session.shutdown();
        return 611;
    }

    let st = session.shutdown();
    if !zui_vk.renderer_destroy_status_eq(st, zui_vk.RendererDestroyStatus.Destroyed) {
        return 612;
    }
    return 0;
}

fn hud_bytes_identical(a: [u8]^, b: [u8]^) -> bool {
    if a.len() != b.len() { return false; }
    var i: i64 = 0;
    while i < a.len() {
        if a[i] != b[i] { return false; }
        i += 1;
    }
    return true;
}

fn hud_count_differing_rgba_pixels(a: [u8]^, b: [u8]^, w: i64, h: i64) -> i64 {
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

// Round-21 Interactive 3D HUD BGRA_SRGB (50) Parity & Unsupported Format Rejection Regression:
//   1. Rejects unsupported formats (97 = R16G16B16A16_SFLOAT, 0, 999) in `VulkanHostContext.create_with_format`
//      and `Interactive3DHudSession.create_with_format` BEFORE allocating any Vulkan handles!
//   2. Runs the FULL 4-frame interactive 3D HUD session on `VK_FORMAT_B8G8R8A8_SRGB (50)` and verifies
//      ALL 4 frames pass (`verify_interactive_3d_hud_summary == 0`), including foreground 3D gold marker intact.
//   3. Compares Frame 1 on `VK_FORMAT_B8G8R8A8_SRGB (50)` vs `VK_FORMAT_R8G8B8A8_SRGB (43)`:
//      - `f50.raw_pixels` preserves native BGRA memory order: slider (205,105,0), gold (20,214,255), bg (36,27,21).
//      - `f50.rgba_pixels` produces normalized RGBA: slider (0,105,205), gold (255,214,20), bg (21,27,36)
//        with 0 differing pixels vs RGBA 43!
//      - Exported P6 PPM from BGRA 50 is byte-for-byte identical to RGBA 43!
pub fn test_w2_r21_interactive_3d_hud_bgra_srgb50_parity_and_reject_unsupported_format() -> i32 {
    let hud_rect = zui_abi.RectF.new(24.0, 24.0, 480.0, 340.0);

    // 1. Reject unsupported formats BEFORE allocating ANY Vulkan resources
    var bad97 = vctx.VulkanHostContext.create_with_format(256u32, 256u32, "", 97u32);
    if bad97.ready || bad97.has_any_vulkan_handles() { let _ = bad97.destroy(); return 701; }
    let _ = bad97.destroy();

    var bad0 = vctx.VulkanHostContext.create_with_format(256u32, 256u32, "", 0u32);
    if bad0.ready || bad0.has_any_vulkan_handles() { let _ = bad0.destroy(); return 702; }
    let _ = bad0.destroy();

    var bad999 = vctx.VulkanHostContext.create_with_format(256u32, 256u32, "", 999u32);
    if bad999.ready || bad999.has_any_vulkan_handles() { let _ = bad999.destroy(); return 703; }
    let _ = bad999.destroy();

    var bad_sess = app.Interactive3DHudSession.create_with_format("", 768.0, 480.0, hud_rect, 97u32);
    if bad_sess.initialized || bad_sess.host.ready || bad_sess.host.has_any_vulkan_handles() {
        let _ = bad_sess.shutdown();
        return 704;
    }
    let _ = bad_sess.shutdown();

    // 2. Full 4-frame interactive 3D HUD session on VK_FORMAT_B8G8R8A8_SRGB (50)
    let sum50 = app.run_interactive_3d_hud_with_format("", "", zui_vk.vk_format_b8g8r8a8_srgb());
    if !sum50.ok
        || sum50.target_format != zui_vk.vk_format_b8g8r8a8_srgb()
        || !zui_vk.target_channel_order_eq(sum50.channel_order, zui_vk.TargetChannelOrder.Bgra)
        || !sum50.fg_gold_intact_all_4_frames
        || app.verify_interactive_3d_hud_summary(sum50^) != 0
    {
        return 710;
    }

    // 3. Side-by-side Frame 1 comparison: RGBA_SRGB (43) vs BGRA_SRGB (50)
    var s43 = app.Interactive3DHudSession.create_with_format("", 768.0, 480.0, hud_rect, zui_vk.vk_format_r8g8b8a8_srgb());
    if !s43.initialized { let _ = s43.shutdown(); return 711; }
    let f43 = s43.render_frame();
    if !f43.ok { let _ = s43.shutdown(); return 712; }
    let ppm43 = vctx.encode_display_srgb_ppm_with_order(
        f43.raw_pixels.as_slice(), f43.phys_width, f43.phys_height, f43.target_encoding, f43.channel_order
    );
    let st43 = s43.shutdown();
    if !zui_vk.renderer_destroy_status_eq(st43, zui_vk.RendererDestroyStatus.Destroyed) {
        return 713;
    }

    var s50 = app.Interactive3DHudSession.create_with_format("", 768.0, 480.0, hud_rect, zui_vk.vk_format_b8g8r8a8_srgb());
    if !s50.initialized { let _ = s50.shutdown(); return 714; }
    if s50.host.color_format != 50u32
        || !zui_vk.target_color_encoding_eq(s50.host.color_encoding, zui_vk.TargetColorEncoding.Srgb8)
        || !zui_vk.target_channel_order_eq(s50.host.channel_order, zui_vk.TargetChannelOrder.Bgra)
    {
        let _ = s50.shutdown();
        return 715;
    }
    let f50 = s50.render_frame();
    if !f50.ok
        || f50.target_format != 50u32
        || !zui_vk.target_color_encoding_eq(f50.target_encoding, zui_vk.TargetColorEncoding.Srgb8)
        || !zui_vk.target_channel_order_eq(f50.channel_order, zui_vk.TargetChannelOrder.Bgra)
    {
        let _ = s50.shutdown();
        return 716;
    }

    // Raw BGRA target bytes preserved untouched on 50: slider=(205,105,0), gold=(20,214,255), bg=(36,27,21)
    let raw50_sl = hud_sample_rgba(f50.raw_pixels.as_slice(), 768, 90, 133);
    let raw50_gold = hud_sample_rgba(f50.raw_pixels.as_slice(), 768, 486, 352);
    let raw50_bg = hud_sample_rgba(f50.raw_pixels.as_slice(), 768, 400, 305);
    if !hud_pixel_near(raw50_sl, 205u8, 105u8, 0u8, 1) { let _ = s50.shutdown(); return 717; }
    if !hud_pixel_near(raw50_gold, 20u8, 214u8, 255u8, 12) { let _ = s50.shutdown(); return 718; }
    if !hud_pixel_near(raw50_bg, 36u8, 27u8, 21u8, 1) { let _ = s50.shutdown(); return 719; }

    // Normalized RGBA on 50 MUST be true RGB: slider=(0,105,205), gold=(255,214,20), bg=(21,27,36)
    let rgba50_sl = hud_sample_rgba(f50.rgba_pixels.as_slice(), 768, 90, 133);
    let rgba50_gold = hud_sample_rgba(f50.rgba_pixels.as_slice(), 768, 486, 352);
    let rgba50_bg = hud_sample_rgba(f50.rgba_pixels.as_slice(), 768, 400, 305);
    if !hud_pixel_near(rgba50_sl, 0u8, 105u8, 205u8, 1) { let _ = s50.shutdown(); return 720; }
    if !hud_pixel_near(rgba50_gold, 255u8, 214u8, 20u8, 12) { let _ = s50.shutdown(); return 721; }
    if !hud_pixel_near(rgba50_bg, 21u8, 27u8, 36u8, 1) { let _ = s50.shutdown(); return 722; }

    // Normalized RGBA on BGRA 50 MUST have 0 differing pixels vs RGBA 43!
    if hud_count_differing_rgba_pixels(f50.rgba_pixels.as_slice(), f43.rgba_pixels.as_slice(), 768, 480) != 0 {
        let _ = s50.shutdown();
        return 723;
    }

    // Exported P6 PPM from BGRA 50 MUST be byte-for-byte identical to RGBA 43!
    let ppm50 = vctx.encode_display_srgb_ppm_with_order(
        f50.raw_pixels.as_slice(), f50.phys_width, f50.phys_height, f50.target_encoding, f50.channel_order
    );
    if !hud_bytes_identical(ppm50.as_slice(), ppm43.as_slice()) {
        let _ = s50.shutdown();
        return 724;
    }

    let st50 = s50.shutdown();
    if !zui_vk.renderer_destroy_status_eq(st50, zui_vk.RendererDestroyStatus.Destroyed) {
        return 725;
    }
    return 0;
}

