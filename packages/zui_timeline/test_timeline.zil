// Comprehensive unit tests for packages/zui_timeline (v0.6.2 Goal §3 & Design §3.3, §6.1–6.3).

import std.string;
import zui_abi;
import zui_2d;
import zui_gfx;
import zui_data;
import lib as zui_timeline;

extern "C" fn exit(code: i32);

fn fail(code: i32) -> i32 {
    trust { exit(code); }
    return code;
}

pub fn test_timeline_1000_spans_culling_zoom_pan_pick_nav_and_render() -> i32 {
    let vp = zui_abi.RectF.new(0.0, 0.0, 320.0, 200.0);
    var tv = zui_timeline.TimelineView.new(vp, 6);

    // Populate 1000 dense spans (each 1000us apart, 800us long; every 25th is a diff, every 40th is an error).
    var i: i64 = 0;
    while i < 1000 {
        let key = zui_abi.ItemKey.new(1u64, 1u64, u64(i + 1), 1u64);
        let start_us = i * 1000;
        let end_us = start_us + 800;
        let is_diff = (i > 0) && (i % 25 == 0);
        let is_err = (i > 0) && (i % 40 == 0) && !is_diff;
        let col = if is_diff {
            zui_abi.LinearRgba.from_straight(0.95f32, 0.65f32, 0.12f32, 1.0f32)
        } else if is_err {
            zui_abi.LinearRgba.from_straight(0.90f32, 0.22f32, 0.24f32, 1.0f32)
        } else {
            zui_abi.LinearRgba.from_straight(0.24f32, 0.64f32, 0.95f32, 1.0f32)
        };
        tv.push_item(zui_timeline.TimelineItem.new(key, i, i32(i % 6), start_us, end_us, col, is_diff, is_err));
        i += 1;
    }
    if tv.item_count() != 1000 { return fail(1); }

    // Set initial viewport window to [0, 32000us] (px_per_us = 0.01 -> ~32 spans visible out of 1000!).
    tv.view_start_us = 0.0;
    tv.px_per_us = 0.01;
    tv.focused_index = 0;
    tv.selected_index = 0;
    tv.set_playhead(5000.0);

    var dl = zui_2d.DrawList.new();
    let stats = tv.record_draw_list(dl~);
    if stats.total_items != 1000 { return fail(2); }
    // Coarse culling MUST cull >900 offscreen spans out of 1000!
    if stats.culled_items < 940 || stats.drawn_items <= 20 || stats.drawn_items > 50 { return fail(3); }
    if stats.rect_batch_size < stats.drawn_items { return fail(4); }

    // Real SoftwareSurface rendering + non-zero deterministic checksum distinct from blank surface.
    let sid = zui_abi.SurfaceId.new(1u64, 1u64);
    var blank = zui_2d.SoftwareSurface.new(320, 200, 1.0, sid);
    let blank_sum = blank.checksum_u64();
    var surf = zui_2d.SoftwareSurface.new(320, 200, 1.0, sid);
    surf.rasterize(dl^);
    let rendered_sum = surf.checksum_u64();
    if rendered_sum == 0u64 || rendered_sum == blank_sum { return fail(5); }

    // Anchor-preserving zoom around pointer X = 210.0!
    let anchor_before = tv.x_to_time(210.0);
    tv.zoom_at_x(2.5, 210.0);
    let anchor_after = tv.x_to_time(210.0);
    if zui_abi.f64_abs(anchor_before - anchor_after) > 0.001 { return fail(6); }

    // Pan left/right shifts view_start_us cleanly.
    let start_before_pan = tv.view_start_us;
    tv.pan_px(-50.0);
    if tv.view_start_us <= start_before_pan { return fail(7); }

    // Hit-pick by (x, y) on span #10!
    tv.view_start_us = 0.0;
    tv.px_per_us = 0.01;
    let r10 = tv.item_rect_at(10);
    let picked = tv.pick_at(r10.x + r10.w * 0.5, r10.y + r10.h * 0.5);
    let picked_ok = picked match {
        Option.Some(k) => k.item_id == 11u64,
        Option.None() => false,
    };
    if !picked_ok { return fail(8); }

    // Keyboard navigation: NextDiff from index 0 MUST jump straight to index 25 (first diff)!
    tv.focused_index = 0;
    let next_diff = tv.handle_key_nav(zui_timeline.TimelineKeyNav.NextDiff);
    let diff25_ok = next_diff match {
        Option.Some(k) => k.item_id == 26u64,
        Option.None() => false,
    };
    if !diff25_ok || tv.focused_index != 25 || zui_abi.f64_abs(tv.playhead_us - 25000.0) > 0.001 {
        return fail(9);
    }

    // Second NextDiff jumps to index 50 and auto-centers viewport so it is onscreen!
    let next_diff2 = tv.handle_key_nav(zui_timeline.TimelineKeyNav.NextDiff);
    let diff50_ok = next_diff2 match {
        Option.Some(k) => k.item_id == 51u64,
        Option.None() => false,
    };
    if !diff50_ok || tv.focused_index != 50 { return fail(10); }

    // On-demand semantic summary for focused span #50 has valid Chinese label with "[差异]".
    let sem = tv.focused_semantic_summary();
    if !sem.has_focus || sem.step_index != 50 || !sem.is_diff { return fail(11); }
    if !zui_data.utf8_contains_fold(string.as_bytes(sem.label^), "差异") { return fail(12); }

    // Overlay editor anchor rect for visible focused span #50 returns Some(non-empty RectF).
    let ov_rect = tv.editor_overlay_rect(sem.item_key);
    let ov_ok = ov_rect match {
        Option.Some(r) => !r.is_empty() && r.w >= 120.0 && r.y >= vp.y + tv.ruler_h,
        Option.None() => false,
    };
    if !ov_ok { return fail(13); }
    return 0;
}

pub fn test_timeline_from_chinese_replay_document() -> i32 {
    let doc = zui_data.ReplayDocument.build_chinese_demo(7u64, 1u64, 520);
    let vp = zui_abi.RectF.new(0.0, 0.0, 640.0, 220.0);
    var tv = zui_timeline.TimelineView.from_replay_document(doc^, vp);
    if tv.item_count() != 520 { return fail(1); }

    // NextDiff from index 0 finds step 8 (8 % 17 == 8).
    let d1 = tv.handle_key_nav(zui_timeline.TimelineKeyNav.NextDiff);
    let d1_ok = d1 match {
        Option.Some(k) => k.item_id == 9u64,
        Option.None() => false,
    };
    if !d1_ok || tv.focused_index != 8 { return fail(2); }

    // Pan far past the end -> editor_overlay_rect for step 8 must return None (offscreen).
    tv.view_start_us = 100000000.0;
    let off_key = tv.items.as_slice()[8].item_key;
    let off_res = tv.editor_overlay_rect(off_key);
    let is_none = off_res match {
        Option.None() => true,
        Option.Some(_) => false,
    };
    if !is_none { return fail(3); }
    return 0;
}

pub fn test_borrowed_pass_hud_preserves_3d_scene_background() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);
    let hud_surf = zui_abi.SurfaceId.new(2u64, 1u64);
    let scene_surf = zui_abi.SurfaceId.new(3u64, 1u64);
    let dev = zui_abi.DeviceId.new(1u64, 1u64);
    let vp = zui_abi.RectF.new(0.0, 0.0, 320.0, 180.0);

    var bridge = zui_timeline.EngineUiBridge.new(root, hud_surf, dev, 64, 64);
    bridge.clocks.display_frame_seq = 31u64;

    let cam = zui_timeline.CameraViewport.look_at(
        9u64, 1u64, vp,
        zui_timeline.Vec3F.new(0.0, 2.0, 10.0),
        zui_timeline.Vec3F.new(0.0, 0.0, 0.0),
        1.2,
        scene_surf,
    );
    var markers: Vec<zui_timeline.WorldMarker> = Vec.new();
    markers.push(zui_timeline.WorldMarker {
        entity_id: 1u64,
        pos: zui_timeline.Vec3F.new(0.0, 0.0, 0.0),
        hp_ratio: 0.75f32,
        bar_width: 40.0,
        bar_height: 6.0,
    });

    var dl = zui_2d.DrawList.new();
    let _ = bridge.record_hud_and_world_markers(1u64, cam^, markers.as_slice(), dl~);

    // Prepare with PassAuthority.BorrowedPass via zui_gfx.prepare_frame!
    let frame = bridge.prepare_borrowed_hud(dl^, vp, 1.0);
    if !zui_timeline.verify_borrowed_hud_preserves_scene(frame^) { return fail(1); }
    if frame.output_seq.seq != 31u64 { return fail(2); }
    if frame.batches.len() <= 0 { return fail(3); }

    // Also verify SoftwareSurface HUD overlay preserves pre-rendered 3D scene pixels outside HUD rects!
    var surf = zui_2d.SoftwareSurface.new(320, 180, 1.0, hud_surf);
    let scene_bg = zui_abi.LinearRgba.from_straight(0.15f32, 0.35f32, 0.65f32, 1.0f32);
    surf.clear(scene_bg);
    surf.rasterize(dl^);

    // Pixel at (300, 20) is outside both HUD panels & center health bar -> must preserve 3D scene color!
    let px_bg = surf.get_srgb8(300, 20);
    let expected_bg = scene_bg.to_srgb8_straight();
    if px_bg.r != expected_bg.r || px_bg.g != expected_bg.g || px_bg.b != expected_bg.b { return fail(4); }

    // Pixel at (30, 30) inside HUD status panel must be composited over scene background (different from pure bg)!
    let px_hud = surf.get_srgb8(30, 30);
    if px_hud.r == expected_bg.r && px_hud.g == expected_bg.g && px_hud.b == expected_bg.b { return fail(5); }
    return 0;
}

pub fn test_dual_camera_world_terminal_panel_click_chain_and_feedback_guard() -> i32 {
    // v0.6.2 §6.2 exact scenario:
    // WorldTerminalPanel P7 / H7 sampled by TWO independent viewports C9 & C10 into final frame F31!
    let panel_surf = zui_abi.SurfaceId.new(70u64, 1u64);
    let scene_c9 = zui_abi.SurfaceId.new(90u64, 1u64);
    let scene_c10 = zui_abi.SurfaceId.new(100u64, 1u64);

    var clocks = zui_timeline.EngineClocks.new(180u64, 99000000u64, 31u64); // sim=180 != F31 != P7!
    var panel = zui_timeline.WorldTerminalPanel.new(
        panel_surf,
        7u64, // P7
        7u64, // H7
        zui_timeline.Vec3F.new(0.0, 0.0, 0.0),
        4.0,  // world_width
        3.0,  // world_height
        640.0,
        480.0,
    );

    // Camera C9 (left split viewport [0,0,640,480], looking straight at panel from (0,0,5)).
    let cam_c9 = zui_timeline.CameraViewport.look_at(
        9u64, 1u64,
        zui_abi.RectF.new(0.0, 0.0, 640.0, 480.0),
        zui_timeline.Vec3F.new(0.0, 0.0, 5.0),
        zui_timeline.Vec3F.new(0.0, 0.0, 0.0),
        1.5,
        scene_c9,
    );
    // Camera C10 (right split viewport [640,0,640,480], looking from angled side (2.0, 0.5, 5.0)).
    let cam_c10 = zui_timeline.CameraViewport.look_at(
        10u64, 1u64,
        zui_abi.RectF.new(640.0, 0.0, 640.0, 480.0),
        zui_timeline.Vec3F.new(2.0, 0.5, 5.0),
        zui_timeline.Vec3F.new(0.0, 0.0, 0.0),
        1.5,
        scene_c10,
    );

    // 1. Both C9 & C10 sample the exact same P7/H7 into F31 without forcing panel_rev == sim_step == frame_seq!
    let s9 = zui_timeline.sample_world_panel(panel^, cam_c9^, clocks.display_frame_seq);
    let s10 = zui_timeline.sample_world_panel(panel^, cam_c10^, clocks.display_frame_seq);
    if s9.display_frame_seq != 31u64 || s10.display_frame_seq != 31u64 { return fail(1); }
    if s9.sampled_panel_rev != 7u64 || s9.sampled_hit_rev != 7u64 { return fail(2); }
    if s10.sampled_panel_rev != 7u64 || s10.sampled_hit_rev != 7u64 { return fail(3); }
    if !s9.interactive || !s10.interactive || s9.feedback_detected || s10.feedback_detected { return fail(4); }

    // 2. Click center of C9 (320, 240) -> exact panel center UV=(0.5, 0.5), local=(320, 240), H7!
    let h9 = zui_timeline.hit_test_world_panel(panel^, s9^, cam_c9^, 320.0, 240.0, 0.0, false);
    if !h9.status.eq(zui_timeline.RayHitStatus.HitPanel) || h9.hit_rev != 7u64 || h9.allow_game_fallthrough {
        return fail(5);
    }
    if zui_abi.f64_abs(h9.uv.x - 0.5) > 0.01 || zui_abi.f64_abs(h9.uv.y - 0.5) > 0.01 { return fail(6); }
    if zui_abi.f64_abs(h9.panel_local_pos.x - 320.0) > 2.0 || zui_abi.f64_abs(h9.panel_local_pos.y - 240.0) > 2.0 {
        return fail(7);
    }

    // 3. Click center of C10 (960, 240) -> ALSO hits exact panel center UV=(0.5, 0.5), H7!
    let h10 = zui_timeline.hit_test_world_panel(panel^, s10^, cam_c10^, 960.0, 240.0, 0.0, false);
    if !h10.status.eq(zui_timeline.RayHitStatus.HitPanel) || h10.camera_id != 10u64 || h10.hit_rev != 7u64 || h10.allow_game_fallthrough {
        return fail(8);
    }
    if zui_abi.f64_abs(h10.uv.x - 0.5) > 0.01 || zui_abi.f64_abs(h10.uv.y - 0.5) > 0.01 { return fail(9); }

    // 4. Uncertain ray MUST cancel and NEVER fall through to game!
    let h_unc = zui_timeline.hit_test_world_panel(panel^, s9^, cam_c9^, 320.0, 240.0, 0.0, true);
    if !h_unc.status.eq(zui_timeline.RayHitStatus.RejectedUncertain) || h_unc.allow_game_fallthrough {
        return fail(10);
    }

    // 5. Occluded ray (3D crate at t = 2.0 in front of panel at t = 5.0) -> RejectedOccluded!
    let h_occ = zui_timeline.hit_test_world_panel(panel^, s9^, cam_c9^, 320.0, 240.0, 2.0, false);
    if !h_occ.status.eq(zui_timeline.RayHitStatus.RejectedOccluded) { return fail(11); }

    // 6. Back-facing camera behind panel (eye at z = -5 looking toward +Z) -> RejectedBackFacing!
    let cam_back = zui_timeline.CameraViewport.look_at(
        11u64, 1u64,
        zui_abi.RectF.new(0.0, 0.0, 640.0, 480.0),
        zui_timeline.Vec3F.new(0.0, 0.0, -5.0),
        zui_timeline.Vec3F.new(0.0, 0.0, 0.0),
        1.5,
        scene_c9,
    );
    let s_back = zui_timeline.sample_world_panel(panel^, cam_back^, clocks.display_frame_seq);
    let h_back = zui_timeline.hit_test_world_panel(panel^, s_back^, cam_back^, 320.0, 240.0, 0.0, false);
    if !h_back.status.eq(zui_timeline.RayHitStatus.RejectedBackFacing) { return fail(12); }

    // 7. Self-referential feedback loop detection:
    //    Case A: first frame (no prior completed rev) -> FirstFramePlaceholder, interactive=false, click rejected with NO game fallthrough!
    var fb_panel = zui_timeline.WorldTerminalPanel.new(
        zui_abi.SurfaceId.new(71u64, 1u64),
        1u64, 1u64,
        zui_timeline.Vec3F.new(0.0, 0.0, 0.0),
        4.0, 3.0, 640.0, 480.0,
    );
    fb_panel.prev_completed_rev = 0u64;
    fb_panel.has_completed_frame = false;
    fb_panel.set_displays_scene_surface(scene_c9);

    let s_fb1 = zui_timeline.sample_world_panel(fb_panel^, cam_c9^, 1u64);
    if !s_fb1.feedback_detected || s_fb1.interactive || !s_fb1.sample_mode.eq(zui_timeline.PanelSampleMode.FirstFramePlaceholder) {
        return fail(13);
    }
    let h_fb1 = zui_timeline.hit_test_world_panel(fb_panel^, s_fb1^, cam_c9^, 320.0, 240.0, 0.0, false);
    if !h_fb1.status.eq(zui_timeline.RayHitStatus.RejectedNonInteractive) || h_fb1.allow_game_fallthrough {
        return fail(14);
    }

    //    Case B: after prior frame completed (rev 6 -> commit rev 7) -> samples previous completed rev 6!
    fb_panel.commit_panel_frame(6u64, 6u64);
    fb_panel.commit_panel_frame(7u64, 7u64);
    let s_fb2 = zui_timeline.sample_world_panel(fb_panel^, cam_c9^, 31u64);
    if !s_fb2.feedback_detected || !s_fb2.interactive || s_fb2.sampled_panel_rev != 6u64 {
        return fail(15);
    }
    if !s_fb2.sample_mode.eq(zui_timeline.PanelSampleMode.PreviousCompletedRev) { return fail(16); }
    return 0;
}

pub fn test_three_clocks_bounded_queues_and_500_floating_world_markers() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);
    let hud_surf = zui_abi.SurfaceId.new(2u64, 1u64);
    let scene_surf = zui_abi.SurfaceId.new(3u64, 1u64);
    let dev = zui_abi.DeviceId.new(1u64, 1u64);

    var bridge = zui_timeline.EngineUiBridge.new(root, hud_surf, dev, 3, 3);

    // 1. Three independent clocks advance independently.
    bridge.clocks.advance_sim(4u64);
    bridge.clocks.advance_ui_ns(16666667u64);
    let f = bridge.clocks.advance_display_frame();
    if bridge.clocks.sim_step != 4u64 || bridge.clocks.ui_clock_ns != 16666667u64 || f != 2u64 {
        return fail(1);
    }

    // 2. Bounded coalescing state queue (capacity 3): same entity coalesces, 4th distinct entity hits backpressure!
    let q1 = bridge.state_queue.push_coalesce(zui_timeline.EntityStateUpdate {
        entity_id: 10u64, sim_step: 1u64, world_x: 0.0, world_y: 0.0, world_z: 0.0, hp_ratio: 0.9f32, shield_ratio: 1.0f32, visible: true,
    });
    let q2 = bridge.state_queue.push_coalesce(zui_timeline.EntityStateUpdate {
        entity_id: 10u64, sim_step: 2u64, world_x: 1.0, world_y: 0.0, world_z: 0.0, hp_ratio: 0.5f32, shield_ratio: 0.8f32, visible: true,
    });
    let q3 = bridge.state_queue.push_coalesce(zui_timeline.EntityStateUpdate {
        entity_id: 20u64, sim_step: 2u64, world_x: 2.0, world_y: 0.0, world_z: 0.0, hp_ratio: 1.0f32, shield_ratio: 1.0f32, visible: true,
    });
    let q4 = bridge.state_queue.push_coalesce(zui_timeline.EntityStateUpdate {
        entity_id: 30u64, sim_step: 2u64, world_x: 3.0, world_y: 0.0, world_z: 0.0, hp_ratio: 1.0f32, shield_ratio: 1.0f32, visible: true,
    });
    let q5 = bridge.state_queue.push_coalesce(zui_timeline.EntityStateUpdate {
        entity_id: 40u64, sim_step: 2u64, world_x: 4.0, world_y: 0.0, world_z: 0.0, hp_ratio: 1.0f32, shield_ratio: 1.0f32, visible: true,
    });
    if !q1.eq(zui_timeline.QueuePushStatus.Enqueued) || !q2.eq(zui_timeline.QueuePushStatus.Coalesced) { return fail(2); }
    if !q3.eq(zui_timeline.QueuePushStatus.Enqueued) || !q4.eq(zui_timeline.QueuePushStatus.Enqueued) { return fail(3); }
    if !q5.eq(zui_timeline.QueuePushStatus.RejectedBackpressure) { return fail(4); }
    if bridge.state_queue.len() != 3 || bridge.state_queue.coalesced_count != 1u64 || bridge.state_queue.rejected_count != 1u64 {
        return fail(5);
    }
    let drained_states = bridge.state_queue.drain();
    if drained_states.len() != 3 || drained_states.as_slice()[0].hp_ratio != 0.5f32 { return fail(6); }

    // 3. Bounded ordered non-coalescing event queue (capacity 3): NEVER coalesces identical actor/target hits!
    let e1 = bridge.event_queue.push_ordered(zui_timeline.EngineEventKind.HitDamage, 4u64, 1u64, 10u64, 25);
    let e2 = bridge.event_queue.push_ordered(zui_timeline.EngineEventKind.HitDamage, 4u64, 1u64, 10u64, 30);
    let e3 = bridge.event_queue.push_ordered(zui_timeline.EngineEventKind.TradeCommit, 4u64, 1u64, 2u64, 500);
    let e4 = bridge.event_queue.push_ordered(zui_timeline.EngineEventKind.UndoCommand, 4u64, 1u64, 0u64, 1);
    if !e1.eq(zui_timeline.QueuePushStatus.Enqueued) || !e2.eq(zui_timeline.QueuePushStatus.Enqueued) || !e3.eq(zui_timeline.QueuePushStatus.Enqueued) {
        return fail(7);
    }
    if !e4.eq(zui_timeline.QueuePushStatus.RejectedBackpressure) || bridge.event_queue.rejected_count != 1u64 {
        return fail(8);
    }
    let drained_evs = bridge.event_queue.drain_ordered();
    if drained_evs.len() != 3 || drained_evs.as_slice()[0].seq != 1u64 || drained_evs.as_slice()[1].payload_i64 != 30 || drained_evs.as_slice()[2].seq != 3u64 {
        return fail(9);
    }

    // 4. Batch project 520 floating world health bars (500 in front of camera + 20 behind camera) in ONE append_rect_batch!
    let vp = zui_abi.RectF.new(0.0, 0.0, 1280.0, 720.0);
    var markers: Vec<zui_timeline.WorldMarker> = Vec.new();
    let _ = markers.reserve(520);
    var i: i64 = 0;
    while i < 500 {
        let col_x = f64((i % 25) - 12) * 0.6;
        let row_y = f64((i / 25) - 10) * 0.4;
        markers.push(zui_timeline.WorldMarker {
            entity_id: u64(i + 1),
            pos: zui_timeline.Vec3F.new(col_x, row_y, -15.0),
            hp_ratio: if i % 4 == 0 { 0.25f32 } else { 0.85f32 },
            bar_width: 36.0,
            bar_height: 5.0,
        });
        i += 1;
    }
    // 20 markers behind the camera (z = +25) -> MUST be culled!
    i = 0;
    while i < 20 {
        markers.push(zui_timeline.WorldMarker {
            entity_id: u64(1000 + i),
            pos: zui_timeline.Vec3F.new(0.0, 0.0, 25.0),
            hp_ratio: 1.0f32,
            bar_width: 36.0,
            bar_height: 5.0,
        });
        i += 1;
    }

    let cam1 = zui_timeline.CameraViewport.look_at(
        9u64, 1u64, vp,
        zui_timeline.Vec3F.new(0.0, 0.0, 5.0),
        zui_timeline.Vec3F.new(0.0, 0.0, -15.0),
        1.2,
        scene_surf,
    );
    var dl1 = zui_2d.DrawList.new();
    let st1 = bridge.record_hud_and_world_markers(1u64, cam1^, markers.as_slice(), dl1~);
    if st1.total_markers != 520 || st1.visible_markers < 450 || st1.culled_markers < 20 { return fail(10); }
    if !st1.static_hud_rebuilt || bridge.static_hud_build_count != 1u64 { return fail(11); }
    if st1.emitted_rects != st1.visible_markers * 2 { return fail(12); }

    // Camera-only move (camera_rev = 2, static hud_rev still 1): MUST NOT rebuild static HUD!
    let cam2 = zui_timeline.CameraViewport.look_at(
        9u64, 2u64, vp,
        zui_timeline.Vec3F.new(0.5, 0.2, 5.0),
        zui_timeline.Vec3F.new(0.0, 0.0, -15.0),
        1.2,
        scene_surf,
    );
    var dl2 = zui_2d.DrawList.new();
    let st2 = bridge.record_hud_and_world_markers(1u64, cam2^, markers.as_slice(), dl2~);
    if st2.static_hud_rebuilt || bridge.static_hud_build_count != 1u64 || st2.camera_rev != 2u64 {
        return fail(13);
    }

    // Verify borrowed-pass GPU prepare succeeds for the 500+ marker HUD DrawList!
    let prep = bridge.prepare_borrowed_hud(dl2^, vp, 1.0);
    if !zui_timeline.verify_borrowed_hud_preserves_scene(prep^) { return fail(14); }
    return 0;
}

pub fn test_timeline_keyboard_nav_and_world_panel_edge_cases() -> i32 {
    let vp = zui_abi.RectF.new(0.0, 0.0, 400.0, 180.0);
    var tv = zui_timeline.TimelineView.new(vp, 4);
    var i: i64 = 0;
    while i < 20 {
        let k = zui_abi.ItemKey.new(5u64, 1u64, u64(i + 1), 1u64);
        let is_diff = i == 3 || i == 12;
        tv.push_item(zui_timeline.TimelineItem.new(
            k, i, i32(i % 4), i * 2000, i * 2000 + 1500,
            zui_abi.LinearRgba.from_straight(0.3f32, 0.6f32, 0.9f32, 1.0f32),
            is_diff, false,
        ));
        i += 1;
    }
    tv.px_per_us = 0.01;
    tv.focused_index = 0;

    // NextItem -> 1, PrevItem -> 0, NextDiff -> 3, NextDiff -> 12, PrevDiff -> 3.
    let _ = tv.handle_key_nav(zui_timeline.TimelineKeyNav.NextItem);
    if tv.focused_index != 1 { return fail(1); }
    let _ = tv.handle_key_nav(zui_timeline.TimelineKeyNav.PrevItem);
    if tv.focused_index != 0 { return fail(2); }
    let _ = tv.handle_key_nav(zui_timeline.TimelineKeyNav.NextDiff);
    if tv.focused_index != 3 { return fail(3); }
    let _ = tv.handle_key_nav(zui_timeline.TimelineKeyNav.NextDiff);
    if tv.focused_index != 12 { return fail(4); }
    let _ = tv.handle_key_nav(zui_timeline.TimelineKeyNav.PrevDiff);
    if tv.focused_index != 3 { return fail(5); }

    // ZoomIn / ZoomOut change px_per_us inversely.
    let z0 = tv.px_per_us;
    let _ = tv.handle_key_nav(zui_timeline.TimelineKeyNav.ZoomIn);
    if tv.px_per_us <= z0 { return fail(6); }
    let _ = tv.handle_key_nav(zui_timeline.TimelineKeyNav.ZoomOut);
    if zui_abi.f64_abs(tv.px_per_us - z0) > 0.0001 { return fail(7); }

    // select_at updates selection & playhead.
    tv.view_start_us = 0.0;
    tv.px_per_us = 0.01;
    let r2 = tv.item_rect_at(2);
    let sel = tv.select_at(r2.x + 2.0, r2.y + 2.0);
    let sel_ok = sel match { Option.Some(k) => k.item_id == 3u64, Option.None() => false };
    if !sel_ok || tv.selected_index != 2 { return fail(8); }

    // World panel edge cases: miss outside viewport & miss outside panel allow game fallthrough;
    // parallel grazing ray is RejectedUncertain with allow_game_fallthrough == false!
    let panel = zui_timeline.WorldTerminalPanel.new(
        zui_abi.SurfaceId.new(80u64, 1u64),
        4u64, 4u64,
        zui_timeline.Vec3F.new(0.0, 0.0, 0.0),
        2.0, 2.0, 400.0, 400.0,
    );
    let cam_front = zui_timeline.CameraViewport.look_at(
        9u64, 1u64,
        zui_abi.RectF.new(0.0, 0.0, 640.0, 480.0),
        zui_timeline.Vec3F.new(0.0, 0.0, 10.0),
        zui_timeline.Vec3F.new(0.0, 0.0, 0.0),
        1.5,
        zui_abi.SurfaceId.new(91u64, 1u64),
    );
    let samp = zui_timeline.sample_world_panel(panel^, cam_front^, 31u64);

    // Outside viewport -> MissOutsideViewport + allow_game_fallthrough == true.
    let h_out_vp = zui_timeline.hit_test_world_panel(panel^, samp^, cam_front^, 900.0, 100.0, 0.0, false);
    if !h_out_vp.status.eq(zui_timeline.RayHitStatus.MissOutsideViewport) || !h_out_vp.allow_game_fallthrough {
        return fail(9);
    }

    // Far corner of viewport misses small 2x2 panel at z=10 -> MissOutsidePanel + allow_game_fallthrough == true.
    let h_miss = zui_timeline.hit_test_world_panel(panel^, samp^, cam_front^, 5.0, 5.0, 0.0, false);
    if !h_miss.status.eq(zui_timeline.RayHitStatus.MissOutsidePanel) || !h_miss.allow_game_fallthrough {
        return fail(10);
    }

    // Grazing parallel camera (looking along +X parallel to XY panel plane, dot(dir, normal) == 0) -> RejectedUncertain + NO fallthrough!
    let cam_graze = zui_timeline.CameraViewport.look_at(
        12u64, 1u64,
        zui_abi.RectF.new(0.0, 0.0, 640.0, 480.0),
        zui_timeline.Vec3F.new(-5.0, 0.0, 0.0),
        zui_timeline.Vec3F.new(0.0, 0.0, 0.0),
        1.5,
        zui_abi.SurfaceId.new(92u64, 1u64),
    );
    let samp_g = zui_timeline.sample_world_panel(panel^, cam_graze^, 31u64);
    let h_graze = zui_timeline.hit_test_world_panel(panel^, samp_g^, cam_graze^, 320.0, 240.0, 0.0, false);
    if !h_graze.status.eq(zui_timeline.RayHitStatus.RejectedUncertain) || h_graze.allow_game_fallthrough {
        return fail(11);
    }
    return 0;
}

pub fn test_timeline_ruler_ticks_gutter_and_zero_bottom_clipping() -> i32 {
    // 1. 5-track timeline inside a realistic 148px-tall dock viewport (exact replay_inspector height!)
    let vp5 = zui_abi.RectF.new(8.0, 392.0, 944.0, 148.0);
    var tv5 = zui_timeline.TimelineView.new(vp5, 5);
    tv5.view_start_us = 0.0;
    tv5.px_per_us = 0.01;

    var tr: i32 = 0;
    while tr < 5 {
        let key = zui_abi.ItemKey.new(2u64, 1u64, u64(tr + 1), 1u64);
        tv5.push_item(zui_timeline.TimelineItem.new(
            key,
            i64(tr),
            tr,
            i64(tr) * 5000 + 2000,
            i64(tr) * 5000 + 12000,
            zui_abi.LinearRgba.from_straight(0.86f32, 0.46f32, 0.72f32, 1.0f32),
            tr == 4,
            false,
        ));
        tr += 1;
    }

    // Verify ALL 5 tracks' spans lie strictly inside viewport with ZERO bottom clipping
    // AND start at or right of `viewport.x + left_gutter_w`!
    var i: i64 = 0;
    var prev_label_y = 0.0;
    while i < 5 {
        let r = tv5.item_rect_at(i);
        if r.is_empty() { return fail(1); }
        if r.y < vp5.y + tv5.ruler_height { return fail(2); }
        if r.bottom() > vp5.bottom() - 4.0 { return fail(3); }
        if r.x < vp5.x + tv5.left_gutter_w { return fail(4); }

        // Clicking inside track 4's span MUST pick it cleanly!
        let p = tv5.pick_index_at(r.x + r.w * 0.5, r.y + r.h * 0.5);
        if p != i { return fail(5); }

        // Track label position lies inside left gutter and increases monotonically in Y.
        let lpos = tv5.track_label_pos(i);
        if lpos.x < vp5.x || lpos.x >= vp5.x + tv5.left_gutter_w { return fail(6); }
        if lpos.y < vp5.y + tv5.ruler_height || lpos.y >= vp5.bottom() - 4.0 { return fail(7); }
        if i > 0 && lpos.y <= prev_label_y { return fail(8); }
        prev_label_y = lpos.y;
        i += 1;
    }

    // Clicking in the left gutter MUST NOT pick any span!
    let r0 = tv5.item_rect_at(0);
    if tv5.pick_index_at(vp5.x + 12.0, r0.y + r0.h * 0.5) != -1 { return fail(9); }

    // Ruler ticks MUST be non-empty, monotonically increasing, within [content_left, content_right],
    // and consistent with `x_to_time`.
    let ticks = tv5.compute_ruler_ticks(8);
    let tks = ticks.as_slice();
    if tks.len() < 2 { return fail(10); }
    var ti: i64 = 0;
    while ti < tks.len() {
        let tk = tks[ti];
        if tk.x < vp5.x + tv5.left_gutter_w - 0.01 || tk.x > vp5.right() - 8.0 + 0.01 { return fail(11); }
        let roundtrip_t = tv5.x_to_time(tk.x);
        if zui_abi.f64_abs(roundtrip_t - f64(tk.time_us)) > 2.0 { return fail(12); }
        if ti > 0 {
            if tk.x <= tks[ti - 1].x || tk.time_us <= tks[ti - 1].time_us { return fail(13); }
        }
        ti += 1;
    }

    // 2. Also verify 6-track ReplayDocument timeline inside a compact 110px-tall viewport has ZERO bottom clipping!
    let doc = zui_data.ReplayDocument.build_chinese_demo(9u64, 1u64, 60);
    let vp6 = zui_abi.RectF.new(8.0, 420.0, 944.0, 110.0);
    var tv6 = zui_timeline.TimelineView.from_replay_document(doc^, vp6);
    var j: i64 = 0;
    while j < tv6.item_count() {
        let rj = tv6.item_rect_at(j);
        if rj.bottom() > vp6.bottom() - 4.0 { return fail(14); }
        if rj.y < vp6.y + tv6.ruler_height { return fail(15); }
        j += 1;
    }

    // Record draw list & ensure non-empty rasterization succeeds cleanly.
    var dl = zui_2d.DrawList.new();
    let st = tv6.record_draw_list(dl~);
    if st.drawn_items <= 0 { return fail(16); }

    return 0;
}


