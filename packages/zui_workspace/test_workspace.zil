// Comprehensive unit tests for packages/zui_workspace (JL-03 P0 Workspace Components):
//   - ScrollViewport (clamping, wheel, thumb capture outside bounds, page jump, ensure_range_visible, 190,311 rows)
//   - SplitPaneController (2-pane & 3-pane horizontal/vertical, compute_split_panes parity, capture, double-click reset, resize)
//   - VirtualListController (200,000-row bounded windowing, stable-key filter/reorder/scroll survival,
//     delete invalidating stale hit handles, stale source/version async rejection, ViewportDiff zero-reshape scroll,
//     variable-height items, and SplitPane + VirtualList integration).

import zui_abi;
import zui_style;
import lib as zui_workspace;

fn approx_eq(a: f64, b: f64, eps: f64) -> bool {
    return zui_abi.f64_abs(a - b) <= eps;
}

fn mouse_ev(phase: zui_abi.PointerPhase, x: f64, y: f64, seq: u64, ts_ns: u64, buttons: u32) -> zui_abi.PointerEvent {
    return zui_abi.PointerEvent.mouse(phase, zui_abi.PointF.new(x, y), 1u64, seq, ts_ns, buttons);
}

fn wheel_ev(dx: f64, dy: f64, unit: zui_abi.WheelUnit, x: f64, y: f64, shift: bool) -> zui_abi.WheelEvent {
    return zui_abi.WheelEvent {
        delta_x: dx,
        delta_y: dy,
        unit: unit,
        phase: zui_abi.WheelPhase.Discrete,
        pos: zui_abi.PointF.new(x, y),
        env_rev: 1u64,
        timestamp_ns: 1000u64,
        modifiers: zui_abi.Modifiers.new(shift, false, false, false),
    };
}

// ============================================================================
// TEST 1: ScrollViewport wheel clamping, dirty delta tracking, track page jump,
//         and thumb drag capture far outside scrollbar & viewport bounds.
// ============================================================================

pub fn test_scroll_viewport_wheel_capture_and_page_jump() -> i32 {
    let vp_rect = zui_abi.RectF.new(100.0, 50.0, 400.0, 600.0);
    var sv = zui_workspace.ScrollViewport.new(vp_rect, 400.0, 2400.0);

    if !approx_eq(sv.max_scroll_y(), 1800.0, 0.001) { return 1; }
    if !approx_eq(sv.scroll_y(), 0.0, 0.001) { return 2; }

    // Wheel outside viewport is NOT consumed.
    let miss_w = sv.on_wheel_event(wheel_ev(0.0, 3.0, zui_abi.WheelUnit.Line, 10.0, 10.0, false));
    if miss_w.consumed || miss_w.offset_changed { return 3; }

    // Wheel inside viewport (Line unit: 3 * 40px = 120px).
    let w1 = sv.on_wheel_event(wheel_ev(0.0, 3.0, zui_abi.WheelUnit.Line, 200.0, 200.0, false));
    if !w1.consumed || !w1.offset_changed || !approx_eq(w1.scroll_delta_y, 120.0, 0.001) || !approx_eq(sv.scroll_y(), 120.0, 0.001) {
        return 4;
    }

    // Dirty tracking reports exact accumulated delta and resets cleanly on take_dirty().
    let d1 = sv.take_dirty();
    if !d1.offset_changed || !d1.repaint_needed || !approx_eq(d1.scroll_delta_y, 120.0, 0.001) {
        return 5;
    }
    let d1_after = sv.peek_dirty();
    if d1_after.offset_changed || d1_after.repaint_needed || !approx_eq(d1_after.scroll_delta_y, 0.0, 0.001) {
        return 6;
    }

    // Wheel clamping at top (0.0) and bottom (1800.0).
    let w_top = sv.on_wheel_delta(0.0, -5000.0);
    if !approx_eq(sv.scroll_y(), 0.0, 0.001) || !approx_eq(w_top.scroll_delta_y, -120.0, 0.001) {
        return 7;
    }
    let w_top_noop = sv.on_wheel_delta(0.0, -50.0);
    if w_top_noop.offset_changed || !approx_eq(w_top_noop.scroll_delta_y, 0.0, 0.001) {
        return 8;
    }
    let w_bot = sv.on_wheel_delta(0.0, 99999.0);
    if !approx_eq(sv.scroll_y(), 1800.0, 0.001) || !w_bot.offset_changed {
        return 9;
    }

    // Scroll back to 0 and test vertical scrollbar metrics & track page jump.
    let _ = sv.scroll_to_top();
    let _ = sv.take_dirty();
    let vb0 = sv.vertical_scrollbar();
    if !vb0.visible || vb0.thumb_travel <= 0.0 { return 10; }

    // Click on vertical track BELOW the thumb -> TrackPageDown (+540px = 600 * 0.9).
    let track_below_pt_x = vb0.track_rect.x + vb0.track_rect.w * 0.5;
    let track_below_pt_y = vb0.thumb_rect.bottom() + 20.0;
    let pg_dn = sv.on_pointer_event(mouse_ev(zui_abi.PointerPhase.Down, track_below_pt_x, track_below_pt_y, 1u64, 2000u64, 1u32));
    if !pg_dn.consumed || !pg_dn.offset_changed || !pg_dn.interaction.eq(zui_workspace.ScrollInteraction.TrackPageDown) {
        return 11;
    }
    if !approx_eq(sv.scroll_y(), 540.0, 0.01) { return 12; }

    // Click on vertical track ABOVE the thumb -> TrackPageUp back to 0.0.
    let vb1 = sv.vertical_scrollbar();
    let track_above_pt_y = vb1.track_rect.y + 4.0;
    let pg_up = sv.on_pointer_event(mouse_ev(zui_abi.PointerPhase.Down, track_below_pt_x, track_above_pt_y, 2u64, 3000u64, 1u32));
    if !pg_up.consumed || !pg_up.interaction.eq(zui_workspace.ScrollInteraction.TrackPageUp) || !approx_eq(sv.scroll_y(), 0.0, 0.01) {
        return 13;
    }

    // Thumb drag with pointer capture: start inside thumb, move FAR outside track & viewport!
    let vb_start = sv.vertical_scrollbar();
    let thumb_cx = vb_start.thumb_rect.x + vb_start.thumb_rect.w * 0.5;
    let thumb_cy = vb_start.thumb_rect.y + vb_start.thumb_rect.h * 0.5;
    let cap_down = sv.on_pointer_event(mouse_ev(zui_abi.PointerPhase.Down, thumb_cx, thumb_cy, 10u64, 4000u64, 1u32));
    if !cap_down.consumed || !cap_down.capturing || !sv.is_capturing() {
        return 14;
    }
    if !cap_down.interaction.eq(zui_workspace.ScrollInteraction.ThumbCaptureStart) {
        return 15;
    }

    // Another pointer (different seq_gen) MUST NOT hijack or release capture!
    let foreign_move = sv.on_pointer_event(mouse_ev(zui_abi.PointerPhase.Move, thumb_cx, thumb_cy + 100.0, 99u64, 4100u64, 1u32));
    if foreign_move.consumed || !sv.is_capturing() || !approx_eq(sv.scroll_y(), 0.0, 0.001) {
        return 16;
    }

    // Drag captured pointer FAR outside scrollbar (x = -1200.0!) by half of thumb_travel -> scroll_y == 900.0!
    let half_travel = vb_start.thumb_travel * 0.5;
    let drag_mid = sv.on_pointer_event(mouse_ev(zui_abi.PointerPhase.Move, -1200.0, thumb_cy + half_travel, 10u64, 4200u64, 1u32));
    if !drag_mid.consumed || !drag_mid.capturing || !sv.is_capturing() || !drag_mid.offset_changed {
        return 17;
    }
    if !approx_eq(sv.scroll_y(), 900.0, 0.5) { return 18; }

    // Drag way past bottom (x = +3500.0, y = +5000.0) -> clamps at 1800.0 AND keeps capture!
    let drag_far = sv.on_pointer_event(mouse_ev(zui_abi.PointerPhase.Move, 3500.0, 5000.0, 10u64, 4300u64, 1u32));
    if !drag_far.consumed || !drag_far.capturing || !sv.is_capturing() || !approx_eq(sv.scroll_y(), 1800.0, 0.01) {
        return 19;
    }

    // Drag back to initial thumb_cy (still far outside x = -500.0) -> exact 0.0 with zero cumulative drift!
    let drag_back = sv.on_pointer_event(mouse_ev(zui_abi.PointerPhase.Move, -500.0, thumb_cy, 10u64, 4400u64, 1u32));
    if !drag_back.consumed || !drag_back.capturing || !approx_eq(sv.scroll_y(), 0.0, 0.01) {
        return 20;
    }

    // Release capture on PointerPhase.Up (even far outside viewport).
    let cap_up = sv.on_pointer_event(mouse_ev(zui_abi.PointerPhase.Up, -500.0, thumb_cy, 10u64, 4500u64, 0u32));
    if !cap_up.consumed || cap_up.capturing || sv.is_capturing() || !cap_up.interaction.eq(zui_workspace.ScrollInteraction.ThumbRelease) {
        return 21;
    }

    // Subsequent move after release must NOT scroll.
    let post_up = sv.on_pointer_event(mouse_ev(zui_abi.PointerPhase.Move, -500.0, thumb_cy + 200.0, 10u64, 4600u64, 0u32));
    if post_up.consumed || post_up.offset_changed || !approx_eq(sv.scroll_y(), 0.0, 0.001) {
        return 22;
    }

    return 0;
}

// ============================================================================
// TEST 2: ScrollViewport ensure_range_visible, zero-height & huge 190,311-row bounds.
// ============================================================================

pub fn test_scroll_viewport_range_visible_zero_and_huge_bounds() -> i32 {
    // 1. Zero-height & empty content bounds (must never divide by zero or show scrollbar).
    var empty_sv = zui_workspace.ScrollViewport.new(zui_abi.RectF.new(0.0, 0.0, 500.0, 400.0), 0.0, 0.0);
    let empty_vb = empty_sv.vertical_scrollbar();
    if empty_vb.visible || !approx_eq(empty_sv.max_scroll_y(), 0.0, 0.001) {
        return 1;
    }
    let _ = empty_sv.on_wheel_delta(0.0, 120.0);
    if !approx_eq(empty_sv.scroll_y(), 0.0, 0.001) { return 2; }

    // 2. ensure_range_visible cases.
    var sv = zui_workspace.ScrollViewport.new(zui_abi.RectF.new(0.0, 0.0, 500.0, 400.0), 500.0, 3000.0);
    let _ = sv.set_scroll_offset(0.0, 500.0);
    // Already fully inside [500, 900]: no scroll!
    let r_in = sv.ensure_range_visible(600.0, 80.0);
    if r_in.offset_changed || !approx_eq(sv.scroll_y(), 500.0, 0.001) { return 3; }

    // Below viewport: [920, 980] -> scrolls minimally to 980 - 400 = 580.
    let r_below = sv.ensure_range_visible(920.0, 60.0);
    if !r_below.offset_changed || !approx_eq(sv.scroll_y(), 580.0, 0.001) || !approx_eq(r_below.scroll_delta_y, 80.0, 0.001) {
        return 4;
    }

    // Above viewport: [220, 260] -> scrolls up to 220.
    let r_above = sv.ensure_range_visible(220.0, 40.0);
    if !r_above.offset_changed || !approx_eq(sv.scroll_y(), 220.0, 0.001) { return 5; }

    // Item taller than viewport (h = 650 > 400) starting at y = 1200 -> aligns top to 1200.
    let r_tall = sv.ensure_range_visible(1200.0, 650.0);
    if !r_tall.offset_changed || !approx_eq(sv.scroll_y(), 1200.0, 0.001) { return 6; }

    // 3. Huge content: 190,311 rows * 32.0px = 6,089,952.0px!
    let huge_h = 190311.0 * 32.0;
    var huge_sv = zui_workspace.ScrollViewport.new(zui_abi.RectF.new(0.0, 0.0, 800.0, 640.0), 800.0, huge_h);
    let vb = huge_sv.vertical_scrollbar();
    if !vb.visible { return 7; }
    // Minimum thumb size strictly respected (28.0px), never collapses to < 1px!
    if vb.thumb_rect.h < 27.99 { return 8; }

    // Drag thumb all the way to bottom across 6M+ logical pixels!
    let cx = vb.thumb_rect.x + vb.thumb_rect.w * 0.5;
    let cy = vb.thumb_rect.y + vb.thumb_rect.h * 0.5;
    let _ = huge_sv.on_pointer_event(mouse_ev(zui_abi.PointerPhase.Down, cx, cy, 1u64, 100u64, 1u32));
    let _ = huge_sv.on_pointer_event(mouse_ev(zui_abi.PointerPhase.Move, cx, cy + vb.thumb_travel, 1u64, 200u64, 1u32));
    let _ = huge_sv.on_pointer_event(mouse_ev(zui_abi.PointerPhase.Up, cx, cy + vb.thumb_travel, 1u64, 300u64, 0u32));
    if !approx_eq(huge_sv.scroll_y(), huge_h - 640.0, 0.01) { return 9; }

    // High-precision f64->f32 GPU coordinate subtraction near row 190,300 avoids f32 cancellation!
    let row_y = 190300.0 * 32.0;
    let gpu_pt = huge_sv.content_to_gpu_xy(12.5, row_y);
    let expected_local_y = row_y - huge_sv.scroll_y();
    if zui_abi.f64_abs(f64(gpu_pt.y) - expected_local_y) > 0.01 { return 10; }

    return 0;
}

// ============================================================================
// TEST 3: SplitPaneController 2-pane horizontal & vertical, rapid capture
//         outside divider, min-width clamping, double-click reset & resize.
// ============================================================================

pub fn test_split_pane_two_pane_capture_clamp_reset_and_resize() -> i32 {
    let bounds = zui_abi.RectF.new(0.0, 0.0, 1004.0, 600.0);
    // divider_thickness default = 4.0 -> net = 1000.0, initial ratio = 0.4 -> 400.0 & 600.0
    var sp = zui_workspace.SplitPaneController.new_two_pane(
        zui_style.SplitAxis.Horizontal,
        bounds,
        0.4,
        150.0,
        200.0,
    );
    sp.set_divider_geometry(4.0, 12.0);

    let l0 = sp.layout_snapshot();
    if !approx_eq(l0.pane_0.w, 400.0, 0.001) || !approx_eq(l0.pane_1.w, 600.0, 0.001) { return 1; }
    if !approx_eq(l0.divider_0.x, 400.0, 0.001) || !approx_eq(l0.divider_0.w, 4.0, 0.001) { return 2; }
    // Generous grab hitbox (12px centered around 402 -> [396, 408]).
    if !approx_eq(l0.hitbox_0.x, 396.0, 0.001) || !approx_eq(l0.hitbox_0.w, 12.0, 0.001) { return 3; }

    // Hit inside generous grab edge (x = 397, outside 4px visual divider [400, 404]!) -> hits divider 0!
    if sp.hit_test_divider(zui_abi.PointF.new(397.0, 300.0)) != 0 { return 4; }

    // Start drag at x = 397.
    let dn = sp.on_pointer_event(mouse_ev(zui_abi.PointerPhase.Down, 397.0, 300.0, 1u64, 1000000000u64, 1u32));
    if !dn.consumed || !dn.capturing || dn.active_divider != 0 { return 5; }

    // Rapid drag right by +150 (with y = -800 FAR outside container!) -> 550 & 450, capture preserved!
    let mv1 = sp.on_pointer_event(mouse_ev(zui_abi.PointerPhase.Move, 547.0, -800.0, 1u64, 1016000000u64, 1u32));
    if !mv1.consumed || !mv1.capturing || !mv1.layout_changed { return 6; }
    let l1 = sp.layout_snapshot();
    if !approx_eq(l1.pane_0.w, 550.0, 0.01) || !approx_eq(l1.pane_1.w, 450.0, 0.01) { return 7; }
    // Strict post-drag layout & hitbox consistency immediately after move:
    // old x = 402 is now inside pane 0 (NOT divider 0), new x = 552 hits divider 0!
    if sp.hit_test_divider(zui_abi.PointF.new(402.0, 300.0)) != -1 { return 8; }
    if sp.hit_test_pane(zui_abi.PointF.new(402.0, 300.0)) != 0 { return 9; }
    if sp.hit_test_divider(zui_abi.PointF.new(552.0, 300.0)) != 0 { return 10; }
    if !approx_eq(l1.hitbox_0.x, 546.0, 0.01) || !approx_eq(l1.divider_0.x, 550.0, 0.01) { return 11; }

    // Drag way past right edge (x = +5000.0) -> clamped so pane_1 >= min_1 (200.0), so pane_0 == 800.0!
    let mv_max = sp.on_pointer_event(mouse_ev(zui_abi.PointerPhase.Move, 5000.0, 2000.0, 1u64, 1032000000u64, 1u32));
    if !mv_max.capturing { return 12; }
    let l_max = sp.layout_snapshot();
    if !approx_eq(l_max.pane_0.w, 800.0, 0.01) || !approx_eq(l_max.pane_1.w, 200.0, 0.01) { return 13; }

    // Drag way past left edge (x = -3000.0) -> clamped so pane_0 >= min_0 (150.0), pane_1 == 850.0!
    let mv_min = sp.on_pointer_event(mouse_ev(zui_abi.PointerPhase.Move, -3000.0, -200.0, 1u64, 1048000000u64, 1u32));
    if !mv_min.capturing { return 14; }
    let l_min = sp.layout_snapshot();
    if !approx_eq(l_min.pane_0.w, 150.0, 0.01) || !approx_eq(l_min.pane_1.w, 850.0, 0.01) { return 15; }

    // Move to 600 (delta = +200 from 397 -> x = 597) and release.
    let _ = sp.on_pointer_event(mouse_ev(zui_abi.PointerPhase.Move, 597.0, 300.0, 1u64, 1064000000u64, 1u32));
    let up = sp.on_pointer_event(mouse_ev(zui_abi.PointerPhase.Up, 597.0, 300.0, 1u64, 1080000000u64, 0u32));
    if up.capturing || sp.is_capturing() { return 16; }
    if !approx_eq(sp.pane_rect(0).w, 600.0, 0.01) { return 17; }

    // Window resize from 1004 -> 2004 (net 2000): ratio 0.6 preserved -> pane_0 == 1200, pane_1 == 800!
    let resized = sp.set_bounds(zui_abi.RectF.new(0.0, 0.0, 2004.0, 800.0));
    if !resized { return 18; }
    if !approx_eq(sp.pane_rect(0).w, 1200.0, 0.01) || !approx_eq(sp.pane_rect(1).w, 800.0, 0.01) { return 19; }
    if sp.hit_test_divider(zui_abi.PointF.new(1202.0, 400.0)) != 0 { return 20; }

    // Double-click divider 0 within 200ms -> resets ratio back to default 0.4 -> pane_0 == 800, pane_1 == 1200!
    let c1_dn = sp.on_pointer_event(mouse_ev(zui_abi.PointerPhase.Down, 1202.0, 400.0, 2u64, 5000000000u64, 1u32));
    if !c1_dn.capturing || c1_dn.reset_triggered { return 21; }
    let _ = sp.on_pointer_event(mouse_ev(zui_abi.PointerPhase.Up, 1202.0, 400.0, 2u64, 5050000000u64, 0u32));
    let c2_dn = sp.on_pointer_event(mouse_ev(zui_abi.PointerPhase.Down, 1202.0, 400.0, 3u64, 5150000000u64, 1u32));
    if !c2_dn.reset_triggered || c2_dn.capturing || !c2_dn.layout_changed { return 22; }
    if !approx_eq(sp.pane_rect(0).w, 800.0, 0.01) || !approx_eq(sp.pane_rect(1).w, 1200.0, 0.01) { return 23; }
    if sp.hit_test_divider(zui_abi.PointF.new(802.0, 400.0)) != 0 { return 24; }

    return 0;
}

// ============================================================================
// TEST 4: SplitPaneController 3-pane layout (left / center / right) + vertical.
// ============================================================================

pub fn test_split_pane_three_pane_and_vertical() -> i32 {
    // 3-pane horizontal: total = 1208 (two 4px dividers -> 1200 net), shares 25% / 50% / 25%
    let bounds = zui_abi.RectF.new(0.0, 0.0, 1208.0, 720.0);
    var sp = zui_workspace.SplitPaneController.new_three_pane(
        zui_style.SplitAxis.Horizontal,
        bounds,
        0.25,
        0.50,
        160.0,
        300.0,
        180.0,
    );
    sp.set_divider_geometry(4.0, 12.0);

    let l0 = sp.layout_snapshot();
    // Exact width conservation: pane_0 + div_0 + pane_1 + div_1 + pane_2 == 1208.0
    let sum0 = l0.pane_0.w + l0.divider_0.w + l0.pane_1.w + l0.divider_1.w + l0.pane_2.w;
    if !approx_eq(sum0, 1208.0, 0.01) { return 1; }
    if !approx_eq(l0.pane_0.right(), l0.divider_0.x, 0.001) { return 2; }
    if !approx_eq(l0.divider_0.right(), l0.pane_1.x, 0.001) { return 3; }
    if !approx_eq(l0.pane_1.right(), l0.divider_1.x, 0.001) { return 4; }
    if !approx_eq(l0.divider_1.right(), l0.pane_2.x, 0.001) { return 5; }

    let orig_p0 = l0.pane_0.w;
    let orig_p2 = l0.pane_2.w;

    // Drag divider 0 right by +80px: pane 0 grows by +80, pane 1 shrinks by -80, pane 2 stays anchored!
    let d0_cx = l0.divider_0.x + 2.0;
    let _ = sp.on_pointer_event(mouse_ev(zui_abi.PointerPhase.Down, d0_cx, 200.0, 1u64, 1000u64, 1u32));
    let _ = sp.on_pointer_event(mouse_ev(zui_abi.PointerPhase.Move, d0_cx + 80.0, -500.0, 1u64, 2000u64, 1u32));
    let _ = sp.on_pointer_event(mouse_ev(zui_abi.PointerPhase.Up, d0_cx + 80.0, -500.0, 1u64, 3000u64, 0u32));

    let l1 = sp.layout_snapshot();
    if !approx_eq(l1.pane_0.w, orig_p0 + 80.0, 0.05) { return 6; }
    if !approx_eq(l1.pane_2.w, orig_p2, 0.05) { return 7; }
    if sp.hit_test_divider(zui_abi.PointF.new(l1.divider_0.x + 2.0, 200.0)) != 0 { return 8; }

    // Drag divider 1 left by -70px: pane 0 stays rock-solid, pane 1 shrinks, pane 2 grows!
    let p0_before_d1 = l1.pane_0.w;
    let p2_before_d1 = l1.pane_2.w;
    let d1_cx = l1.divider_1.x + 2.0;
    let _ = sp.on_pointer_event(mouse_ev(zui_abi.PointerPhase.Down, d1_cx, 200.0, 2u64, 4000u64, 1u32));
    let _ = sp.on_pointer_event(mouse_ev(zui_abi.PointerPhase.Move, d1_cx - 70.0, 9999.0, 2u64, 5000u64, 1u32));
    let _ = sp.on_pointer_event(mouse_ev(zui_abi.PointerPhase.Up, d1_cx - 70.0, 9999.0, 2u64, 6000u64, 0u32));

    let l2 = sp.layout_snapshot();
    if !approx_eq(l2.pane_0.w, p0_before_d1, 0.05) { return 9; }
    if !approx_eq(l2.pane_2.w, p2_before_d1 + 70.0, 0.05) { return 10; }
    if l2.pane_1.w < 299.99 || l2.pane_2.w < 179.99 || l2.pane_0.w < 159.99 { return 11; }

    // Window resize to 1808 preserves ratios and respects all mins & exact conservation!
    let r0_before = sp.ratio_0;
    let r1_before = sp.ratio_1;
    let _ = sp.set_bounds(zui_abi.RectF.new(0.0, 0.0, 1808.0, 900.0));
    let l3 = sp.layout_snapshot();
    let sum3 = l3.pane_0.w + l3.divider_0.w + l3.pane_1.w + l3.divider_1.w + l3.pane_2.w;
    if !approx_eq(sum3, 1808.0, 0.01) { return 12; }
    if !approx_eq(sp.ratio_0, r0_before, 0.0001) || !approx_eq(sp.ratio_1, r1_before, 0.0001) { return 13; }

    // Vertical 2-pane sanity check.
    var vsp = zui_workspace.SplitPaneController.new_two_pane(
        zui_style.SplitAxis.Vertical,
        zui_abi.RectF.new(10.0, 20.0, 500.0, 604.0),
        0.5,
        100.0,
        100.0,
    );
    vsp.set_divider_geometry(4.0, 12.0);
    let vl = vsp.layout_snapshot();
    if !approx_eq(vl.pane_0.h, 300.0, 0.01) || !approx_eq(vl.pane_1.h, 300.0, 0.01) { return 14; }
    if vsp.hit_test_divider(zui_abi.PointF.new(250.0, 322.0)) != 0 { return 15; }

    return 0;
}

// ============================================================================
// TEST 5: VirtualListController 200,000-row bounded window materialization
//         AND ViewportDiff proving small-step continuous scroll shapes only
//         1-2 newly entering rows while reusing ~18 staying rows without reshape!
// ============================================================================

fn build_synthetic_window_keys(start: i64, end_ex: i64, key_offset: u64) -> Vec<u64> {
    var out: Vec<u64> = Vec.new();
    let _ = out.reserve(zui_abi.i64_max(0, end_ex - start));
    var i = start;
    while i < end_ex {
        out.push(key_offset + u64(i));
        i += 1;
    }
    return out;
}

pub fn test_virtual_list_200k_window_and_incremental_diff() -> i32 {
    // 200,000 rows, viewport = 600px tall, row = 30px -> strictly 20 rows on screen, overscan = 0
    // so we verify exact 20 materialized rows & 1-2 entering / 18-19 staying per scroll step!
    let vp = zui_abi.RectF.new(0.0, 0.0, 720.0, 600.0);
    var vlc = zui_workspace.VirtualListController.new_fixed(1u64, 1u64, vp, 200000, 30.0, 0);

    if !approx_eq(vlc.total_content_height(), 6000000.0, 0.01) { return 1; }

    // Initial window request at scroll_y = 0 -> [0, 20) ONLY (never 200,000!).
    let req0 = vlc.compute_window_request();
    if req0.visible_start != 0 || req0.visible_end_exclusive != 20 || req0.count != 20 { return 2; }
    let keys0 = build_synthetic_window_keys(req0.visible_start, req0.visible_end_exclusive, 1000000u64);
    let res0 = vlc.apply_window_keys(1u64, 1u64, 1u64, req0.visible_start, keys0.as_slice());
    if !res0.status.is_applied() || res0.materialized_count != 20 || vlc.materialized_count() != 20 { return 3; }
    if res0.diff.entered_count() != 20 || res0.diff.stayed_count() != 0 || res0.diff.exited_count() != 0 { return 4; }

    // Small scroll step 1: scroll down by 30px (1 row)!
    let _ = vlc.on_wheel_delta(0.0, 30.0);
    let req1 = vlc.compute_window_request();
    if req1.visible_start != 1 || req1.visible_end_exclusive != 21 || req1.count != 20 { return 5; }
    let keys1 = build_synthetic_window_keys(req1.visible_start, req1.visible_end_exclusive, 1000000u64);
    let res1 = vlc.apply_window_keys(1u64, 1u64, 1u64, req1.visible_start, keys1.as_slice());

    // Proof: ONLY 1 row entered (needs shaping), 19 rows stayed with needs_reshape == false & delta_y == -30.0, 1 exited!
    if res1.diff.entered_count() != 1 || res1.diff.stayed_count() != 19 || res1.diff.exited_count() != 1 { return 6; }
    if res1.diff.reshape_required_count() != 1 || res1.diff.reused_without_reshape_count() != 19 { return 7; }
    if !res1.diff.contains_entered_key(1000020u64) || !res1.diff.contains_exited_key(1000000u64) { return 8; }
    if !approx_eq(res1.diff.stayed.as_slice()[0].delta_y, -30.0, 0.001) { return 9; }

    // Small scroll step 2: scroll down by 60px (2 rows)!
    let _ = vlc.on_wheel_delta(0.0, 60.0);
    let req2 = vlc.compute_window_request();
    if req2.visible_start != 3 || req2.visible_end_exclusive != 23 { return 10; }
    let keys2 = build_synthetic_window_keys(req2.visible_start, req2.visible_end_exclusive, 1000000u64);
    let res2 = vlc.apply_window_keys(1u64, 1u64, 1u64, req2.visible_start, keys2.as_slice());

    // Proof: ONLY 2 newly entering rows need shaping; 18 staying rows reuse cached shaped paragraphs!
    if res2.diff.entered_count() != 2 || res2.diff.stayed_count() != 18 || res2.diff.exited_count() != 2 { return 11; }
    if res2.diff.reshape_required_count() != 2 || res2.diff.reused_without_reshape_count() != 18 { return 12; }
    if !approx_eq(res2.diff.stayed.as_slice()[0].delta_y, -60.0, 0.001) { return 13; }

    // Jump deep into 200,000-row dataset (row 150,000): still materializes ONLY 20 rows!
    let _ = vlc.ensure_row_visible(150000);
    let req_deep = vlc.compute_window_request();
    if req_deep.count > 22 || req_deep.visible_start < 149970 { return 14; }
    let keys_deep = build_synthetic_window_keys(req_deep.visible_start, req_deep.visible_end_exclusive, 1000000u64);
    let res_deep = vlc.apply_window_keys(1u64, 1u64, 1u64, req_deep.visible_start, keys_deep.as_slice());
    if res_deep.materialized_count != req_deep.count || vlc.materialized_count() > 22 { return 15; }

    // Viewport width change (e.g. from split pane drag): staying rows now report width_changed + needs_reshape!
    let _ = vlc.set_viewport_rect(zui_abi.RectF.new(0.0, 0.0, 640.0, 600.0));
    let res_w = vlc.apply_window_keys(1u64, 1u64, 1u64, req_deep.visible_start, keys_deep.as_slice());
    if !res_w.diff.width_changed || res_w.diff.stayed_count() != req_deep.count { return 16; }
    if res_w.diff.reshape_required_count() != req_deep.count || res_w.diff.reused_without_reshape_count() != 0 {
        return 17;
    }

    return 0;
}

// ============================================================================
// TEST 6: VirtualListController stable-key state survival across filter,
//         reorder, and scroll-off-and-return!
// ============================================================================

pub fn test_virtual_list_filter_reorder_and_scroll_off_return() -> i32 {
    let vp = zui_abi.RectF.new(0.0, 0.0, 600.0, 150.0); // 5 visible rows @ 30px
    var vlc = zui_workspace.VirtualListController.new_fixed(7u64, 1u64, vp, 100, 30.0, 1);

    // Build initial 100 stable keys: 5000..5099
    var keys_orig: Vec<u64> = Vec.new();
    var i: i64 = 0;
    while i < 100 {
        keys_orig.push(5000u64 + u64(i));
        i += 1;
    }
    let r0 = vlc.sync_all_keys(7u64, 1u64, 1u64, keys_orig.as_slice());
    if !r0.status.is_applied() || vlc.materialized_count() > 8 { return 1; }

    // Select, focus, expand, and attach draft to stable key 5002 (currently display index 2).
    let target_key = 5002u64;
    if !vlc.select_key(target_key) || !vlc.focus_key(target_key) { return 2; }
    if !vlc.set_expanded(target_key, true) { return 3; }
    if !vlc.set_draft(target_key, 9u64, 42u64, "draft-note-5002") { return 4; }

    // 1. Scroll far away so key 5002 leaves the viewport completely.
    let _ = vlc.scroll.set_scroll_offset(0.0, 1800.0);
    let r_off = vlc.sync_all_keys(7u64, 1u64, 1u64, keys_orig.as_slice());
    if !r_off.status.is_applied() || vlc.find_visible_row_by_key(target_key) >= 0 { return 5; }
    // State MUST still be attached to target_key even while offscreen!
    if !vlc.is_selected(target_key) || !vlc.is_focused(target_key) || !vlc.is_expanded(target_key) { return 6; }
    if !vlc.draft_text_eq(target_key, "draft-note-5002") { return 7; }

    // 2. Apply a filter that excludes 5002 temporarily (only keys >= 5050).
    vlc.bump_source_version(2u64, 50);
    var keys_filtered_out: Vec<u64> = Vec.new();
    i = 50;
    while i < 100 {
        keys_filtered_out.push(5000u64 + u64(i));
        i += 1;
    }
    let _ = vlc.scroll.scroll_to_top();
    let r_flt = vlc.sync_all_keys(7u64, 2u64, vlc.order_rev, keys_filtered_out.as_slice());
    if !r_flt.status.is_applied() || vlc.find_visible_row_by_key(target_key) >= 0 { return 8; }
    // Display index 2 now holds key 5052 — it MUST NOT inherit selection/focus/expanded/draft!
    let idx_5052 = vlc.find_visible_row_by_key(5052u64);
    if idx_5052 < 0 { return 9; }
    let row_5052 = vlc.visible_rows.as_slice()[idx_5052];
    if row_5052.selected || row_5052.focused || row_5052.expanded || row_5052.has_draft { return 10; }

    // 3. Reorder + clear filter so key 5002 now appears at display index 0 (NOT index 2!).
    vlc.bump_source_version(3u64, 100);
    var keys_reordered: Vec<u64> = Vec.new();
    keys_reordered.push(5002u64); // moved to display index 0!
    keys_reordered.push(5099u64);
    keys_reordered.push(5050u64); // occupies old display index 2!
    i = 0;
    while i < 100 {
        let k = 5000u64 + u64(i);
        if k != 5002u64 && k != 5099u64 && k != 5050u64 {
            keys_reordered.push(k);
        }
        i += 1;
    }
    let r_re = vlc.sync_all_keys(7u64, 3u64, vlc.order_rev, keys_reordered.as_slice());
    if !r_re.status.is_applied() { return 11; }

    let vidx_target = vlc.find_visible_row_by_key(target_key);
    if vidx_target < 0 { return 12; }
    let item_target = vlc.visible_rows.as_slice()[vidx_target];
    if item_target.row_index != 0 { return 13; }
    if !item_target.selected || !item_target.focused || !item_target.expanded || !item_target.has_draft || item_target.draft_rev != 9u64 {
        return 14;
    }
    if !vlc.draft_text_eq(target_key, "draft-note-5002") || vlc.get_draft_tag(target_key) != 42u64 {
        return 15;
    }

    // Old display index 2 (now key 5050) must have NO state from key 5002!
    let vidx_5050 = vlc.find_visible_row_by_key(5050u64);
    if vidx_5050 < 0 { return 16; }
    let item_5050 = vlc.visible_rows.as_slice()[vidx_5050];
    if item_5050.selected || item_5050.focused || item_5050.expanded || item_5050.has_draft {
        return 17;
    }

    return 0;
}

// ============================================================================
// TEST 7: Deletion safety (stale hit/focus handle invalidation) &
//         Source switch / stale async rejection!
// ============================================================================

pub fn test_virtual_list_delete_safety_and_stale_async_rejection() -> i32 {
    let vp = zui_abi.RectF.new(0.0, 0.0, 500.0, 300.0); // 10 visible rows @ 30px
    var vlc = zui_workspace.VirtualListController.new_fixed(10u64, 1u64, vp, 20, 30.0, 0);

    var keys: Vec<u64> = Vec.new();
    var i: i64 = 0;
    while i < 20 {
        keys.push(9000u64 + u64(i));
        i += 1;
    }
    let _ = vlc.sync_all_keys(10u64, 1u64, 1u64, keys.as_slice());

    // Hit-test row at display index 5 (y = 5 * 30 + 10 = 160) -> stable_key = 9005.
    let hit_opt = vlc.hit_test_row(zui_abi.PointF.new(100.0, 160.0));
    let stale_handle = hit_opt match {
        Option.Some(h) => h,
        Option.None() => { return 1; },
    };
    if stale_handle.stable_key != 9005u64 || stale_handle.row_index != 5 { return 2; }

    // Activate valid handle -> selects & focuses 9005.
    if !vlc.activate_hit_handle(stale_handle).is_valid() { return 3; }
    if !vlc.is_selected(9005u64) || !vlc.is_focused(9005u64) { return 4; }

    // Delete key 9005 -> immediately clears selection/focus & invalidates stale handle!
    vlc.delete_key(9005u64);
    if vlc.is_selected(9005u64) || vlc.is_focused(9005u64) || !vlc.is_deleted(9005u64) { return 5; }

    // Shift remaining rows up so key 9006 now sits at display index 5 (exact same screen coords!).
    var keys_after_del: Vec<u64> = Vec.new();
    i = 0;
    while i < 20 {
        let k = 9000u64 + u64(i);
        if k != 9005u64 { keys_after_del.push(k); }
        i += 1;
    }
    let _ = vlc.sync_all_keys(10u64, 1u64, vlc.order_rev, keys_after_del.as_slice());

    // Stale handle MUST fail with InvalidDeleted and MUST NOT activate 9006!
    let act_stale = vlc.activate_hit_handle(stale_handle);
    if !act_stale.eq(zui_workspace.HitHandleStatus.InvalidDeleted) { return 6; }
    if vlc.is_selected(9006u64) || vlc.is_focused(9006u64) || vlc.has_selection || vlc.has_focus { return 7; }

    // Fresh hit-test at display index 5 now yields key 9006 and activates cleanly.
    let fresh_opt = vlc.hit_test_row(zui_abi.PointF.new(100.0, 160.0));
    let fresh_handle = fresh_opt match {
        Option.Some(h) => h,
        Option.None() => { return 8; },
    };
    if fresh_handle.stable_key != 9006u64 || !vlc.activate_hit_handle(fresh_handle).is_valid() { return 9; }
    if !vlc.is_selected(9006u64) { return 10; }

    // --- Stale async & source switch safety ---
    let tok_src10_v1 = vlc.begin_async_request();

    // Switch to Source 20!
    vlc.switch_source(20u64, 1u64, 50);
    if vlc.has_selection || vlc.has_focus || vlc.materialized_count() != 0 { return 11; }

    // Old handle from Source 10 fails with InvalidStaleSource.
    if !vlc.validate_hit_handle(fresh_handle).eq(zui_workspace.HitHandleStatus.InvalidStaleSource) {
        return 12;
    }

    // Late async response from Source 10 MUST be rejected with RejectedStaleSource!
    let rej_src = vlc.apply_async_window(tok_src10_v1, 19, 0, keys_after_del.as_slice());
    if !rej_src.status.eq(zui_workspace.ApplyStatus.RejectedStaleSource) { return 13; }
    if vlc.rejected_stale_source_count != 1u64 || vlc.materialized_count() != 0 { return 14; }

    // Also direct apply_window_keys from Source 10 rejected.
    let rej_src2 = vlc.apply_window_keys(10u64, 1u64, 1u64, 0, keys_after_del.as_slice());
    if !rej_src2.status.eq(zui_workspace.ApplyStatus.RejectedStaleSource) || vlc.rejected_stale_source_count != 2u64 {
        return 15;
    }

    // On Source 20, issue token at version 1, then bump to version 2 (new filter).
    let tok_src20_v1 = vlc.begin_async_request();
    vlc.bump_source_version(2u64, 30);
    let tok_src20_v2_old = vlc.begin_async_request();
    let tok_src20_v2_new = vlc.begin_async_request();

    let src20_keys = build_synthetic_window_keys(0, 10, 20000u64);
    // Late v1 response rejected with RejectedStaleVersion!
    let rej_ver = vlc.apply_async_window(tok_src20_v1, 50, 0, src20_keys.as_slice());
    if !rej_ver.status.eq(zui_workspace.ApplyStatus.RejectedStaleVersion) { return 16; }

    // Older v2 request rejected with RejectedStaleRequest (latest-wins)!
    let rej_req = vlc.apply_async_window(tok_src20_v2_old, 30, 0, src20_keys.as_slice());
    if !rej_req.status.eq(zui_workspace.ApplyStatus.RejectedStaleRequest) { return 17; }

    // Latest v2 request applies cleanly!
    let ok_v2 = vlc.apply_async_window(tok_src20_v2_new, 30, 0, src20_keys.as_slice());
    if !ok_v2.status.is_applied() || ok_v2.materialized_count != 10 { return 18; }
    if vlc.visible_rows.as_slice()[0].stable_key != 20000u64 { return 19; }

    return 0;
}

// ============================================================================
// TEST 8: Variable-height VirtualListController + SplitPaneController integration.
// ============================================================================

pub fn test_variable_height_and_split_workspace_integration() -> i32 {
    // 3-pane workspace: center pane hosts a variable-height VirtualListController!
    var split = zui_workspace.SplitPaneController.new_three_pane(
        zui_style.SplitAxis.Horizontal,
        zui_abi.RectF.new(0.0, 0.0, 1208.0, 600.0),
        0.20,
        0.55,
        150.0,
        300.0,
        180.0,
    );
    let center_rect = split.pane_rect(1);

    var vlc = zui_workspace.VirtualListController.new_variable(50u64, 1u64, center_rect, 1000, 32.0, 1);
    if !approx_eq(vlc.total_content_height(), 32000.0, 0.01) { return 1; }

    // Measure heterogeneous row heights (expanded JSON rows!).
    if !vlc.set_row_measured_height(2, 128.0) { return 2; }
    if !vlc.set_row_measured_height(3, 64.0) { return 3; }
    // Delta = (128 - 32) + (64 - 32) = +128 -> total height = 32128.0!
    if !approx_eq(vlc.total_content_height(), 32128.0, 0.01) { return 4; }
    if !approx_eq(vlc.row_offset(4), 32.0 + 32.0 + 128.0 + 64.0, 0.01) { return 5; }

    let req0 = vlc.compute_window_request();
    let keys0 = build_synthetic_window_keys(req0.visible_start, req0.visible_end_exclusive, 70000u64);
    let r0 = vlc.apply_window_keys(50u64, 1u64, 1u64, req0.visible_start, keys0.as_slice());
    if !r0.status.is_applied() || r0.materialized_count != req0.count { return 6; }

    // Expand row 2 further (128 -> 192) -> ViewportDiff marks ONLY row 2 as height_changed & needs_reshape!
    if !vlc.set_row_measured_height(2, 192.0) { return 7; }
    let req1 = vlc.compute_window_request();
    let keys1 = build_synthetic_window_keys(req1.visible_start, req1.visible_end_exclusive, 70000u64);
    let r1 = vlc.apply_window_keys(50u64, 1u64, 1u64, req1.visible_start, keys1.as_slice());
    if r1.diff.width_changed { return 8; }
    if r1.diff.reshape_required_count() != 1 { return 9; }

    // Scroll down to row 40 so row 5 (bottom ~384) lies strictly ABOVE viewport top (~904),
    // then expand row 5 from 32 -> 100 with anchor compensation -> scroll_y adjusts by +68!
    let _ = vlc.ensure_row_visible(40);
    let sy_before = vlc.scroll.scroll_y();
    if sy_before <= vlc.row_offset(6) { return 10; }
    if !vlc.set_row_measured_height_anchored(5, 100.0) { return 11; }
    if !approx_eq(vlc.scroll.scroll_y(), sy_before + 68.0, 0.01) { return 12; }

    // Expanding a row INSIDE the viewport (row 40) must NOT jump scroll_y!
    let sy_mid = vlc.scroll.scroll_y();
    if !vlc.set_row_measured_height_anchored(40, 80.0) { return 13; }
    if !approx_eq(vlc.scroll.scroll_y(), sy_mid, 0.01) { return 14; }

    // Drag split divider 0 right by +60px -> center pane narrows -> propagate new rect into VirtualListController!
    let d0_x = split.divider_rect(0).x + 2.0;
    let _ = split.on_pointer_event(mouse_ev(zui_abi.PointerPhase.Down, d0_x, 200.0, 1u64, 1000u64, 1u32));
    let _ = split.on_pointer_event(mouse_ev(zui_abi.PointerPhase.Move, d0_x + 60.0, 200.0, 1u64, 2000u64, 1u32));
    let _ = split.on_pointer_event(mouse_ev(zui_abi.PointerPhase.Up, d0_x + 60.0, 200.0, 1u64, 3000u64, 0u32));

    let new_center = split.pane_rect(1);
    let _ = vlc.set_viewport_rect(new_center);
    let req2 = vlc.compute_window_request();
    let keys2 = build_synthetic_window_keys(req2.visible_start, req2.visible_end_exclusive, 70000u64);
    let r2 = vlc.apply_window_keys(50u64, 1u64, 1u64, req2.visible_start, keys2.as_slice());
    if !r2.diff.width_changed || !approx_eq(r2.diff.width_px, new_center.w, 0.01) { return 15; }

    // Pointer click on an on-screen row inside VirtualListController selects & focuses it via on_pointer_event!
    var click_idx: i64 = -1;
    var ci: i64 = 0;
    while ci < vlc.visible_rows.len() {
        let it = vlc.visible_rows.as_slice()[ci];
        if it.viewport_y >= new_center.y && it.viewport_y + 4.0 < new_center.bottom() {
            click_idx = ci;
            break;
        }
        ci += 1;
    }
    if click_idx < 0 { return 16; }
    let target_item = vlc.visible_rows.as_slice()[click_idx];
    let click_x = new_center.x + 24.0;
    let click_y = target_item.viewport_y + 4.0;
    let ptr_res = vlc.on_pointer_event(mouse_ev(zui_abi.PointerPhase.Down, click_x, click_y, 2u64, 4000u64, 1u32));
    if !ptr_res.consumed || !vlc.is_selected(target_item.stable_key) || !vlc.is_focused(target_item.stable_key) {
        return 17;
    }

    return 0;
}

// ============================================================================
// TEST 9: Touch zero-sticky-hover, PointerPhase.Cancel capture cleanup,
//         and horizontal scrollbar drag capture outside bounds.
// ============================================================================

pub fn test_touch_hover_cancel_capture_and_horizontal_scrollbar() -> i32 {
    let vp = zui_abi.RectF.new(0.0, 0.0, 400.0, 300.0);
    var sv = zui_workspace.ScrollViewport.new(vp, 1600.0, 1200.0);

    // Both scrollbars visible and their tracks do NOT overlap in the bottom-right corner!
    let vb = sv.vertical_scrollbar();
    let hb = sv.horizontal_scrollbar();
    if !vb.visible || !hb.visible { return 1; }
    if !vb.track_rect.intersect(hb.track_rect).is_empty() { return 2; }

    // Horizontal thumb drag with pointer far outside vertically (y = -900.0)!
    let hcx = hb.thumb_rect.x + hb.thumb_rect.w * 0.5;
    let hcy = hb.thumb_rect.y + hb.thumb_rect.h * 0.5;
    let h_dn = sv.on_pointer_event(mouse_ev(zui_abi.PointerPhase.Down, hcx, hcy, 1u64, 100u64, 1u32));
    if !h_dn.capturing || !sv.captured_axis.eq(zui_workspace.ScrollAxis.Horizontal) { return 3; }
    let h_mv = sv.on_pointer_event(mouse_ev(zui_abi.PointerPhase.Move, hcx + hb.thumb_travel * 0.5, -900.0, 1u64, 200u64, 1u32));
    if !h_mv.capturing || !approx_eq(sv.scroll_x(), 600.0, 1.0) { return 4; }

    // PointerPhase.Cancel releases ScrollViewport capture cleanly!
    let h_can = sv.on_pointer_event(mouse_ev(zui_abi.PointerPhase.Cancel, hcx, -900.0, 1u64, 300u64, 0u32));
    if h_can.capturing || sv.is_capturing() { return 5; }

    // Touch move/down/up over thumb NEVER leaves sticky hover!
    let vcx = vb.thumb_rect.x + vb.thumb_rect.w * 0.5;
    let vcy = vb.thumb_rect.y + vb.thumb_rect.h * 0.5;
    let _ = sv.on_pointer_event(zui_abi.PointerEvent.touch(1u64, zui_abi.PointerPhase.Down, zui_abi.PointF.new(vcx, vcy), 1u64, 2u64, 400u64));
    let _ = sv.on_pointer_event(zui_abi.PointerEvent.touch(1u64, zui_abi.PointerPhase.Up, zui_abi.PointF.new(vcx, vcy), 1u64, 2u64, 500u64));
    if !sv.hover_part.eq(zui_workspace.ScrollHoverPart.None) { return 6; }

    // SplitPaneController PointerPhase.Cancel & Touch zero-sticky-hover.
    var sp = zui_workspace.SplitPaneController.new_two_pane(
        zui_style.SplitAxis.Horizontal,
        zui_abi.RectF.new(0.0, 0.0, 604.0, 400.0),
        0.5,
        100.0,
        100.0,
    );
    let d0x = sp.divider_rect(0).x + 2.0;
    let _ = sp.on_pointer_event(zui_abi.PointerEvent.touch(1u64, zui_abi.PointerPhase.Down, zui_abi.PointF.new(d0x, 100.0), 1u64, 3u64, 600u64));
    if !sp.is_capturing() { return 7; }
    let _ = sp.on_pointer_event(zui_abi.PointerEvent.touch(1u64, zui_abi.PointerPhase.Cancel, zui_abi.PointF.new(d0x + 50.0, 100.0), 1u64, 3u64, 700u64));
    if sp.is_capturing() || sp.hovered_divider != -1 { return 8; }

    return 0;
}
