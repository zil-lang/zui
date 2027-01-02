// Live Vulkan 1.3 Lavapipe Tests for `apps/vulkan_world_panel_host`:
//   1. End-to-end 5-frame World-Space 3D UI Panel reusing `SettingsWorkbench`
//      (Pass 1 sampleable sRGB UI texture -> Pass 2 3D perspective quad + D32_SFLOAT depth test
//       + foreground copper occluder pillar + occluded click rejection + unoccluded 120Hz toggle
//       + orbited camera rendered FIRST -> raycast light-theme click + clean Destroyed teardown).
//   2. Explicit backface & miss raycast rejection + multi-click occlusion isolation on live session.
//   3. Strict VisibleFramePickSnapshot regression test reproducing GPT-6's exact counterexample:
//      pre-first-frame rejection, unrendered camera target x=0.0->0.45 stale click NOT toggling
//      theme_btn, followed by rendering x=0.45 and cleanly toggling theme_btn on the visible frame.

import main as app;
import zui_abi;
import zui_gfx;
import zui_settings_panel as sp;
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

    // 1. Render initial frame to initialize layout, glyph atlas, and visible pick snapshot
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

    // 3. Move camera BEHIND the single-sided 3D panel (`z = -3.0` looking at panel center)
    //    AND render that backface frame first so `last_visible_pick` reflects the behind-panel view!
    //    Projecting the switch center from behind MUST be rejected by front-face culling!
    sess.set_camera(zui_gfx.Vec3.new(0.0, 0.15, -3.0), zui_gfx.Vec3.new(0.0, 0.15, 0.0));
    let f2 = sess.render_frame();
    if !f2.ok { let _ = sess.shutdown(); return 10; }
    let hr_rect = sess.node_rect(sess.workbench.high_refresh_switch_node_id);
    let sp_back = sess.project_panel_logical_to_screen(
        hr_rect.x + hr_rect.w * 0.5, hr_rect.y + hr_rect.h * 0.5
    );
    if !sp_back.visible { let _ = sess.shutdown(); return 5; }
    let back_res = sess.dispatch_screen_click(sp_back.px, sp_back.py);
    if back_res.snapshot_frame_seq != 2u64 {
        let _ = sess.shutdown();
        return 11;
    }
    if back_res.pick.hit_panel || back_res.dispatched_to_panel || sess.workbench.is_high_refresh_enabled() {
        let _ = sess.shutdown();
        return 6;
    }

    let in_flight = sess.zui.in_flight_slot_count();
    let st = sess.shutdown();
    if !zui_vk.renderer_destroy_status_eq(st, zui_vk.RendererDestroyStatus.Destroyed) {
        return 7;
    }
    if in_flight != 0 || sess.zui.submitted_frames != 2u64 || sess.zui.completed_frames != 2u64 || sess.zui.reclaimed_slots != 2u64 {
        return 8;
    }
    if sess.zui.zui_devices_created != 0u64 || sess.zui.zui_queues_submitted != 0u64 {
        return 9;
    }
    return 0;
}

// Regression test reproducing GPT-6 Round-23's exact visible-frame picking counterexample:
//   1. Before any frame is rendered (`!last_visible_pick.valid`), clicks MUST be rejected cleanly.
//   2. Render visible frame with camera target `x = 0.0` (matching Frame 3).
//   3. Mutate pending camera to `eye = (1.15, 0.42, 2.95), target = (0.45, 0.12, 0.0)` WITHOUT rendering.
//      Project `theme_btn` center under the unrendered `x = 0.45` camera (`~(279, 86)`) and click:
//      MUST pick strictly against the rendered `x = 0.0` snapshot (where `~(279, 86)` unprojects to
//      `~(150, 30)`, strictly outside `theme_btn`!) and MUST NOT toggle the theme!
//   4. Render the `x = 0.45` camera frame (`last_visible_pick` updates to `frame_seq == 2`), then click
//      the exact same `~(279, 86)` screen pixel: MUST hit `theme_btn` and cleanly toggle light theme!
//   5. Render post-click light-theme frame & verify all GPU lifecycle invariants!
pub fn test_r24_world_panel_visible_frame_pick_snapshot_strict() -> i32 {
    var sess = app.WorldPanel3DSession.create("shaders/compiled");
    if !sess.initialized {
        let _ = sess.shutdown();
        return 1;
    }

    let theme_rect = sess.node_rect(sess.workbench.theme_btn_node_id);
    let th_cx = theme_rect.x + theme_rect.w * 0.5;
    let th_cy = theme_rect.y + theme_rect.h * 0.5;

    // 0. Before ANY frame has been rendered/presented: visible snapshot MUST be invalid and reject clicks!
    if sess.last_visible_pick.valid || sess.last_visible_pick.frame_seq != 0u64 {
        let _ = sess.shutdown();
        return 2;
    }
    let sp_before_first = sess.project_panel_logical_to_screen(th_cx, th_cy);
    if sp_before_first.visible {
        let _ = sess.shutdown();
        return 3;
    }
    let sp_init_pending = sess.project_pending_panel_logical_to_screen(th_cx, th_cy);
    if !sp_init_pending.visible {
        let _ = sess.shutdown();
        return 4;
    }
    let pre_click = sess.dispatch_screen_click(sp_init_pending.px, sp_init_pending.py);
    if pre_click.snapshot_frame_seq != 0u64
        || pre_click.pick.hit_panel
        || pre_click.pick.occluded
        || pre_click.dispatched_to_panel
        || !sess.workbench.is_dark_theme()
        || sess.panel_clicks_dispatched != 0u64 {
        let _ = sess.shutdown();
        return 5;
    }

    // 1. Render Frame 1 with camera target `x = 0.0` (exact Frame 3 camera)
    let f1 = sess.render_frame();
    if !f1.ok {
        let _ = sess.shutdown();
        return 6;
    }
    if !sess.last_visible_pick.valid
        || sess.last_visible_pick.frame_seq != 1u64
        || zui_abi.f64_abs(sess.last_visible_pick.camera_target.x) > 1.0e-9 {
        let _ = sess.shutdown();
        return 7;
    }
    let sp_vis_f1 = sess.project_panel_logical_to_screen(th_cx, th_cy);
    if !sp_vis_f1.visible {
        let _ = sess.shutdown();
        return 8;
    }

    // 2. Move pending camera target to `x = 0.45` WITHOUT rendering yet (GPT-6 counterexample!)
    sess.set_camera(zui_gfx.Vec3.new(1.15, 0.42, 2.95), zui_gfx.Vec3.new(0.45, 0.12, 0.0));
    // Snapshot MUST remain pinned to Frame 1 (`x = 0.0`) until `render_frame()` runs!
    if sess.last_visible_pick.frame_seq != 1u64
        || zui_abi.f64_abs(sess.last_visible_pick.camera_target.x) > 1.0e-9 {
        let _ = sess.shutdown();
        return 9;
    }
    let sp_unrendered = sess.project_pending_panel_logical_to_screen(th_cx, th_cy);
    if !sp_unrendered.visible {
        let _ = sess.shutdown();
        return 10;
    }
    // Verify GPT-6's exact projected screen coordinates (~(279.6, 86.8)) shifted away from Frame 1 (~(362.9, 89.4))
    if sp_unrendered.px < 274.0 || sp_unrendered.px > 285.0
        || sp_unrendered.py < 82.0 || sp_unrendered.py > 92.0
        || zui_abi.f64_abs(sp_unrendered.px - sp_vis_f1.px) < 60.0 {
        let _ = sess.shutdown();
        return 11;
    }

    // Click the unrendered `x = 0.45` theme button screen center BEFORE rendering!
    // MUST raycast against Frame 1's visible `x = 0.0` snapshot, landing at `~(150, 30)` strictly
    // outside `theme_rect` (inside `group_toggle`, NOT `theme_btn`!), and MUST NOT toggle the theme!
    let stale_click = sess.dispatch_screen_click(sp_unrendered.px, sp_unrendered.py);
    if stale_click.snapshot_frame_seq != 1u64 {
        let _ = sess.shutdown();
        return 12;
    }
    if !stale_click.pick.hit_panel || stale_click.pick.occluded {
        let _ = sess.shutdown();
        return 13;
    }
    if stale_click.pick.logical_x >= theme_rect.x {
        let _ = sess.shutdown();
        return 14;
    }
    if stale_click.action.action_id == sp.act_settings_toggle_theme()
        || stale_click.action.action_id != sp.act_settings_expand_group()
        || !sess.workbench.is_dark_theme() {
        let _ = sess.shutdown();
        return 15;
    }

    // 3. NOW render the `x = 0.45` camera frame so the new perspective is actually presented!
    let f2 = sess.render_frame();
    if !f2.ok || f2.degraded_missing_glyphs != 0u64 {
        let _ = sess.shutdown();
        return 16;
    }
    if !sess.last_visible_pick.valid
        || sess.last_visible_pick.frame_seq != 2u64
        || zui_abi.f64_abs(sess.last_visible_pick.camera_target.x - 0.45) > 1.0e-9 {
        let _ = sess.shutdown();
        return 17;
    }
    let sp_vis_f2 = sess.project_panel_logical_to_screen(th_cx, th_cy);
    if !sp_vis_f2.visible
        || zui_abi.f64_abs(sp_vis_f2.px - sp_unrendered.px) > 1.0e-6
        || zui_abi.f64_abs(sp_vis_f2.py - sp_unrendered.py) > 1.0e-6 {
        let _ = sess.shutdown();
        return 18;
    }

    // Click that EXACT newly visible button center `~(279.6, 86.8)` -> MUST hit `theme_btn` & toggle light theme!
    let live_click = sess.dispatch_screen_click(sp_unrendered.px, sp_unrendered.py);
    if live_click.snapshot_frame_seq != 2u64
        || !live_click.pick.hit_panel
        || live_click.pick.occluded
        || !live_click.dispatched_to_panel {
        let _ = sess.shutdown();
        return 19;
    }
    let roundtrip_err = zui_abi.f64_abs(live_click.pick.logical_x - th_cx)
        + zui_abi.f64_abs(live_click.pick.logical_y - th_cy);
    if roundtrip_err > 0.5
        || !live_click.action.handled
        || live_click.action.action_id != sp.act_settings_toggle_theme()
        || sess.workbench.is_dark_theme() {
        let _ = sess.shutdown();
        return 20;
    }

    // 4. Render post-click frame verifying the toggled light theme renders cleanly on GPU
    let f3 = sess.render_frame();
    if !f3.ok || f3.degraded_missing_glyphs != 0u64 {
        let _ = sess.shutdown();
        return 21;
    }
    if sess.last_visible_pick.frame_seq != 3u64 {
        let _ = sess.shutdown();
        return 22;
    }

    // 5. Verify all GPU lifecycle invariants before & after Destroyed teardown
    let in_flight = sess.zui.in_flight_slot_count();
    let submitted = sess.zui.submitted_frames;
    let completed = sess.zui.completed_frames;
    let reclaimed = sess.zui.reclaimed_slots;
    let host_submits = sess.host.host_queue_submits;
    let gfx_done = sess.dev_state.total_completed_tickets;
    let gfx_active = sess.dev_state.active_slot_count();
    let zui_devs = sess.zui.zui_devices_created;
    let zui_subs = sess.zui.zui_queues_submitted;
    let zui_ends = sess.zui.zui_render_passes_ended;
    let in_pass_ups = sess.zui.in_pass_uploads_count;

    let st = sess.shutdown();
    if !zui_vk.renderer_destroy_status_eq(st, zui_vk.RendererDestroyStatus.Destroyed) {
        return 23;
    }
    if !sess.zui.destroyed_gpu_resources || !sess.host.destroyed_vulkan_handles || sess.last_visible_pick.valid {
        return 24;
    }
    if submitted != 3u64 || completed != 3u64 || reclaimed != 3u64 || host_submits != 3u64 || gfx_done != 3u64 {
        return 25;
    }
    if in_flight != 0 || gfx_active != 0 {
        return 26;
    }
    if zui_devs != 0u64 || zui_subs != 0u64 || zui_ends != 0u64 || in_pass_ups != 0u64 {
        return 27;
    }
    return 0;
}
