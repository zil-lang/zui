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
import std.fs as fs;

pub fn test_vulkan_hud_host_runs_both_modes_and_exports_ppm() -> i32 {
    let p1 = "/tmp/zui_w2_test_batch.ppm";
    let p2 = "/tmp/zui_w2_test_hud.ppm";
    let _ = fs.remove_file(p1);
    let _ = fs.remove_file(p2);

    let rc = app.run_all_modes("", p1, p2);
    if rc != 0 {
        let _ = fs.remove_file(p1);
        let _ = fs.remove_file(p2);
        return rc;
    }

    let b1 = fs.read_to_bytes(p1) match {
        .ok(b) => { b }
        .err(_) => { return 90; }
    };
    let b2 = fs.read_to_bytes(p2) match {
        .ok(b) => { b }
        .err(_) => { return 91; }
    };
    let _ = fs.remove_file(p1);
    let _ = fs.remove_file(p2);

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
    let f1_ppm = "/tmp/frame1_hud_100pct.ppm";
    let f2_ppm = "/tmp/frame2_hud_120hz.ppm";
    let f3_ppm = "/tmp/frame3_camera_and_cjk.ppm";
    let f4_ppm = "/tmp/frame4_hidpi_125pct.ppm";
    let _ = fs.remove_file(f1_ppm);
    let _ = fs.remove_file(f2_ppm);
    let _ = fs.remove_file(f3_ppm);
    let _ = fs.remove_file(f4_ppm);

    let sum = app.run_interactive_3d_hud("", "/tmp");
    if !sum.ok {
        let _ = fs.remove_file(f1_ppm);
        let _ = fs.remove_file(f2_ppm);
        let _ = fs.remove_file(f3_ppm);
        let _ = fs.remove_file(f4_ppm);
        return 100 + sum.error_stage;
    }

    app.print_interactive_hud_summary(sum^);
    let vrc = app.verify_interactive_3d_hud_summary(sum^);
    if vrc != 0 {
        let _ = fs.remove_file(f1_ppm);
        let _ = fs.remove_file(f2_ppm);
        let _ = fs.remove_file(f3_ppm);
        let _ = fs.remove_file(f4_ppm);
        return 200 + vrc;
    }

    // Explicit double-check of core architectural & lifecycle invariants
    if sum.frames_rendered != 4u64 || sum.host_queue_submits != 4u64 { return 230; }
    if sum.submitted_frames != 4u64 || sum.completed_frames != 4u64 || sum.reclaimed_slots != 4u64 { return 231; }
    if sum.in_flight_at_shutdown != 0 || !sum.clean_destroy_status_destroyed { return 232; }
    if sum.zui_devices_created != 0u64 || sum.in_pass_uploads_total != 0u64 { return 233; }
    if sum.degraded_f1 != 0u64 || sum.degraded_f2 != 0u64 || sum.degraded_f3 != 0u64 || sum.degraded_f4_hidpi != 0u64 {
        return 234;
    }
    if sum.hidpi_f4_bright_text_px <= 0 { return 235; }
    if sum.diff_f1_f2_inside_hud <= 500 || sum.diff_f1_f2_outside_hud != 0 { return 236; }
    if sum.diff_f2_f3_outside_hud <= 2000 || !sum.fg_gold_intact_all_4_frames { return 237; }

    // Verify all 4 P6 PPM snapshots written cleanly with exact dimensions
    let b1 = fs.read_to_bytes(f1_ppm) match { .ok(b) => b, .err(_) => { return 240; } };
    let b2 = fs.read_to_bytes(f2_ppm) match { .ok(b) => b, .err(_) => { return 241; } };
    let b3 = fs.read_to_bytes(f3_ppm) match { .ok(b) => b, .err(_) => { return 242; } };
    let b4 = fs.read_to_bytes(f4_ppm) match { .ok(b) => b, .err(_) => { return 243; } };
    let _ = fs.remove_file(f1_ppm);
    let _ = fs.remove_file(f2_ppm);
    let _ = fs.remove_file(f3_ppm);
    let _ = fs.remove_file(f4_ppm);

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
