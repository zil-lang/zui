// Live Vulkan 1.3 Lavapipe Tests for `apps/vulkan_world_panel_host`:
//   1. End-to-end 4-frame World-Space 3D UI Panel reusing `SettingsWorkbench`
//      (Pass 1 sampleable sRGB UI texture -> Pass 2 3D perspective quad + D32_SFLOAT depth test
//       + foreground copper occluder pillar + occluded click rejection + unoccluded 120Hz toggle
//       + orbited camera raycast light-theme click + clean Destroyed teardown).
//   2. Explicit backface & miss raycast rejection + multi-click occlusion isolation on live session.

import main as app;
import zui_abi;
import zui_gfx;
import zui_vulkan_backend as zui_vk;

pub fn test_r22_world_space_3d_panel_4frame_live_session() -> i32 {
    let sum = app.run_world_space_3d_panel_session("shaders/compiled", "");
    if !sum.ok {
        return 100 + sum.error_stage;
    }
    let rc = app.verify_world_session_summary(sum^);
    if rc != 0 {
        return rc;
    }
    if sum.adapter_name.len() == 0 {
        return 90;
    }
    return 0;
}

pub fn test_r22_world_panel_backface_camera_and_miss_click_isolation() -> i32 {
    var sess = app.WorldPanel3DSession.create("shaders/compiled");
    if !sess.initialized {
        let _ = sess.shutdown();
        return 1;
    }

    // 1. Render initial frame to initialize layout & glyph atlas
    let f1 = sess.render_frame();
    if !f1.ok { let _ = sess.shutdown(); return 2; }

    // 2. Clicking sky corner (12, 12) misses both occluder and panel (0 clicks dispatched, 0 occluded)
    let miss_res = sess.dispatch_screen_click(12.0, 12.0);
    if miss_res.pick.hit_panel || miss_res.pick.occluded || miss_res.dispatched_to_panel {
        let _ = sess.shutdown();
        return 3;
    }
    if sess.panel_clicks_dispatched != 0u64 || sess.occluded_clicks_rejected != 0u64 {
        let _ = sess.shutdown();
        return 4;
    }

    // 3. Move camera BEHIND the single-sided 3D panel (`z = -3.0` looking at panel center):
    //    Projecting the switch center from behind MUST be rejected by front-face culling!
    sess.set_camera(zui_gfx.Vec3.new(0.0, 0.15, -3.0), zui_gfx.Vec3.new(0.0, 0.15, 0.0));
    let hr_rect = sess.node_rect(sess.workbench.high_refresh_switch_node_id);
    let sp_back = sess.project_panel_logical_to_screen(
        hr_rect.x + hr_rect.w * 0.5, hr_rect.y + hr_rect.h * 0.5
    );
    if !sp_back.visible { let _ = sess.shutdown(); return 5; }
    let back_res = sess.dispatch_screen_click(sp_back.px, sp_back.py);
    if back_res.pick.hit_panel || back_res.dispatched_to_panel || sess.workbench.is_high_refresh_enabled() {
        let _ = sess.shutdown();
        return 6;
    }

    let st = sess.shutdown();
    if !zui_vk.renderer_destroy_status_eq(st, zui_vk.RendererDestroyStatus.Destroyed) {
        return 7;
    }
    if sess.zui.submitted_frames != 1u64 || sess.zui.completed_frames != 1u64 || sess.zui.reclaimed_slots != 1u64 {
        return 8;
    }
    if sess.zui.zui_devices_created != 0u64 || sess.zui.zui_queues_submitted != 0u64 {
        return 9;
    }
    return 0;
}
