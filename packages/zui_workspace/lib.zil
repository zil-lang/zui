// ZUI Workspace Interactive Components (`zui_workspace`) — JL-03 P0 Workspace Primitives.
// Canonical single-module export (`import zui_workspace;`) per ZIL-MOD-DEDUP invariant.
// 100% OS-agnostic: ZERO Win32/Linux/dlopen/Gallery/JSONL dependencies.
//
// Components:
//   1. `ScrollViewport`: interactive scroll container, vertical/horizontal scrollbar geometry,
//      minimum thumb sizing, pointer-captured thumb dragging outside bounds, track page-jump,
//      `ensure_range_visible`, and dirty/scroll-delta tracking for scroll-blit / paragraph reuse.
//   2. `SplitPaneController`: interactive 2-pane and 3-pane horizontal/vertical split container
//      wrapping `zui_style.compute_split_panes` directly (no duplicate split math), generous
//      divider grab hitboxes, pointer capture outside divider bounds, double-click ratio reset,
//      min/max constraints, resize ratio preservation, and strict post-drag layout/hitbox parity.
//   3. `VirtualListController`: stable-key virtual list viewport wrapping `zui_data.VirtualList`
//      (fixed & variable heights) + `ScrollViewport` with bounded visible-window materialization,
//      stable-key selection/focus/expanded/draft state survival across filter/reorder/scroll,
//      generational row hit handles invalidated on delete, stale source/version async rejection,
//      and incremental `ViewportDiff` (entered / stayed / exited) for zero-reshape smooth scroll.

import zui_abi;
import zui_style;
import zui_data;

pub fn workspace_version() -> u32 {
    return 100u32;
}

fn clone_bytes(src: [u8]^) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    let _ = out.reserve(src.len());
    var i: i64 = 0;
    while i < src.len() {
        out.push(src[i]);
        i += 1;
    }
    return out;
}

fn bytes_eq(a: [u8]^, b: [u8]^) -> bool {
    if a.len() != b.len() {
        return false;
    }
    var i: i64 = 0;
    while i < a.len() {
        if a[i] != b[i] {
            return false;
        }
        i += 1;
    }
    return true;
}

// ============================================================================
// SECTION 1: ScrollViewport — Interactive Scroll Container & Scrollbar Control
// ============================================================================

pub enum ScrollAxis {
    None,
    Vertical,
    Horizontal,
}

impl ScrollAxis {
    pub fn eq(self^, other: ScrollAxis) -> bool {
        let a: i32 = self.* match {
            ScrollAxis.None => 0,
            ScrollAxis.Vertical => 1,
            ScrollAxis.Horizontal => 2,
        };
        let b: i32 = other match {
            ScrollAxis.None => 0,
            ScrollAxis.Vertical => 1,
            ScrollAxis.Horizontal => 2,
        };
        return a == b;
    }

    pub fn is_none(self^) -> bool {
        return self.* match {
            ScrollAxis.None => true,
            _ => false,
        };
    }
}

pub enum ScrollInteraction {
    None,
    Wheel,
    ThumbCaptureStart,
    ThumbDrag,
    ThumbRelease,
    TrackPageUp,
    TrackPageDown,
    Programmatic,
}

impl ScrollInteraction {
    pub fn eq(self^, other: ScrollInteraction) -> bool {
        let a: i32 = self.* match {
            ScrollInteraction.None => 0,
            ScrollInteraction.Wheel => 1,
            ScrollInteraction.ThumbCaptureStart => 2,
            ScrollInteraction.ThumbDrag => 3,
            ScrollInteraction.ThumbRelease => 4,
            ScrollInteraction.TrackPageUp => 5,
            ScrollInteraction.TrackPageDown => 6,
            ScrollInteraction.Programmatic => 7,
        };
        let b: i32 = other match {
            ScrollInteraction.None => 0,
            ScrollInteraction.Wheel => 1,
            ScrollInteraction.ThumbCaptureStart => 2,
            ScrollInteraction.ThumbDrag => 3,
            ScrollInteraction.ThumbRelease => 4,
            ScrollInteraction.TrackPageUp => 5,
            ScrollInteraction.TrackPageDown => 6,
            ScrollInteraction.Programmatic => 7,
        };
        return a == b;
    }
}

pub enum ScrollHoverPart {
    None,
    VerticalTrack,
    VerticalThumb,
    HorizontalTrack,
    HorizontalThumb,
}

impl ScrollHoverPart {
    pub fn eq(self^, other: ScrollHoverPart) -> bool {
        let a: i32 = self.* match {
            ScrollHoverPart.None => 0,
            ScrollHoverPart.VerticalTrack => 1,
            ScrollHoverPart.VerticalThumb => 2,
            ScrollHoverPart.HorizontalTrack => 3,
            ScrollHoverPart.HorizontalThumb => 4,
        };
        let b: i32 = other match {
            ScrollHoverPart.None => 0,
            ScrollHoverPart.VerticalTrack => 1,
            ScrollHoverPart.VerticalThumb => 2,
            ScrollHoverPart.HorizontalTrack => 3,
            ScrollHoverPart.HorizontalThumb => 4,
        };
        return a == b;
    }
}

pub struct ScrollbarMetrics {
    pub visible: bool,
    pub track_rect: zui_abi.RectF,
    pub thumb_rect: zui_abi.RectF,
    pub scrollable_extent: f64,
    pub thumb_travel: f64,
}

impl ScrollbarMetrics {
    pub fn hidden() -> ScrollbarMetrics {
        return ScrollbarMetrics {
            visible: false,
            track_rect: zui_abi.RectF.zero(),
            thumb_rect: zui_abi.RectF.zero(),
            scrollable_extent: 0.0,
            thumb_travel: 0.0,
        };
    }
}

pub struct ScrollStepResult {
    pub consumed: bool,
    pub offset_changed: bool,
    pub repaint_needed: bool,
    pub capturing: bool,
    pub interaction: ScrollInteraction,
    pub scroll_delta_x: f64,
    pub scroll_delta_y: f64,
    pub scroll_x: f64,
    pub scroll_y: f64,
}

pub struct ScrollDirtyState {
    pub offset_changed: bool,
    pub repaint_needed: bool,
    pub scroll_delta_x: f64,
    pub scroll_delta_y: f64,
    pub scroll_rev: u64,
}

pub struct ScrollViewport {
    pub viewport_rect: zui_abi.RectF,
    pub state: zui_style.ScrollState,
    pub scrollbar_thickness: f64,
    pub scrollbar_margin: f64,
    pub min_thumb_px: f64,
    pub wheel_line_px: f64,
    pub page_step_ratio: f64,
    pub hover_part: ScrollHoverPart,
    pub captured_axis: ScrollAxis,
    pub captured_device_id: u64,
    pub captured_pointer_id: u64,
    pub captured_seq_gen: u64,
    pub drag_start_pointer_coord: f64,
    pub drag_start_scroll: f64,
    pub scroll_rev: u64,
    pub pending_delta_x: f64,
    pub pending_delta_y: f64,
    pub dirty_offset_changed: bool,
    pub dirty_repaint_needed: bool,
}

impl ScrollViewport {
    pub fn new(viewport_rect: zui_abi.RectF, content_w: f64, content_h: f64) -> ScrollViewport {
        var st = zui_style.ScrollState.zero();
        st.viewport_w = zui_abi.f64_max(0.0, viewport_rect.w);
        st.viewport_h = zui_abi.f64_max(0.0, viewport_rect.h);
        st.content_w = zui_abi.f64_max(0.0, content_w);
        st.content_h = zui_abi.f64_max(0.0, content_h);
        return ScrollViewport {
            viewport_rect: viewport_rect,
            state: st,
            scrollbar_thickness: 12.0,
            scrollbar_margin: 2.0,
            min_thumb_px: 28.0,
            wheel_line_px: 40.0,
            page_step_ratio: 0.9,
            hover_part: ScrollHoverPart.None,
            captured_axis: ScrollAxis.None,
            captured_device_id: 0u64,
            captured_pointer_id: 0u64,
            captured_seq_gen: 0u64,
            drag_start_pointer_coord: 0.0,
            drag_start_scroll: 0.0,
            scroll_rev: 1u64,
            pending_delta_x: 0.0,
            pending_delta_y: 0.0,
            dirty_offset_changed: false,
            dirty_repaint_needed: false,
        };
    }

    pub fn scroll_x(self^) -> f64 { return self.state.scroll_x; }
    pub fn scroll_y(self^) -> f64 { return self.state.scroll_y; }
    pub fn max_scroll_x(self^) -> f64 { return self.state.max_scroll_x(); }
    pub fn max_scroll_y(self^) -> f64 { return self.state.max_scroll_y(); }
    pub fn viewport_width(self^) -> f64 { return self.state.viewport_w; }
    pub fn viewport_height(self^) -> f64 { return self.state.viewport_h; }
    pub fn content_width(self^) -> f64 { return self.state.content_w; }
    pub fn content_height(self^) -> f64 { return self.state.content_h; }
    pub fn is_capturing(self^) -> bool { return !self.captured_axis.is_none(); }

    pub fn content_to_viewport_y(self^, content_y: f64) -> f64 {
        return self.viewport_rect.y + (content_y - self.state.scroll_y);
    }

    pub fn viewport_to_content_y(self^, viewport_y: f64) -> f64 {
        return (viewport_y - self.viewport_rect.y) + self.state.scroll_y;
    }

    pub fn content_to_viewport_rect(self^, content_rect: zui_abi.RectF) -> zui_abi.RectF {
        let rel = self.state.content_to_viewport_rect(content_rect);
        return zui_abi.RectF.new(
            self.viewport_rect.x + rel.x,
            self.viewport_rect.y + rel.y,
            rel.w,
            rel.h,
        );
    }

    pub fn content_to_gpu_xy(self^, content_x: f64, content_y: f64) -> zui_style.GpuPointF32 {
        return self.state.content_to_gpu_xy(content_x, content_y);
    }

    pub fn has_vertical_overflow(self^) -> bool {
        return self.state.viewport_h > 0.0 && self.state.content_h > self.state.viewport_h + 0.0001;
    }

    pub fn has_horizontal_overflow(self^) -> bool {
        return self.state.viewport_w > 0.0 && self.state.content_w > self.state.viewport_w + 0.0001;
    }

    pub fn vertical_scrollbar(self^) -> ScrollbarMetrics {
        if !self.has_vertical_overflow() || self.viewport_rect.is_empty() {
            return ScrollbarMetrics.hidden();
        }
        let max_y = self.state.max_scroll_y();
        let thick = zui_abi.f64_min(zui_abi.f64_max(2.0, self.scrollbar_thickness), self.viewport_rect.w);
        let margin = zui_abi.f64_max(0.0, self.scrollbar_margin);
        let corner_pad = if self.has_horizontal_overflow() { thick + margin } else { 0.0 };
        let track_x = zui_abi.f64_max(self.viewport_rect.x, self.viewport_rect.right() - thick - margin);
        let track_y = self.viewport_rect.y + margin;
        let track_h = zui_abi.f64_max(0.0, self.viewport_rect.h - 2.0 * margin - corner_pad);
        if track_h <= 0.0 {
            return ScrollbarMetrics.hidden();
        }
        let track = zui_abi.RectF.new(track_x, track_y, thick, track_h);
        let raw_thumb_h = track_h * (self.state.viewport_h / self.state.content_h);
        let min_h = zui_abi.f64_min(zui_abi.f64_max(4.0, self.min_thumb_px), track_h);
        let thumb_h = zui_abi.f64_clamp(raw_thumb_h, min_h, track_h);
        let travel = zui_abi.f64_max(0.0, track_h - thumb_h);
        let ratio = if max_y > 0.0 { zui_abi.f64_clamp(self.state.scroll_y / max_y, 0.0, 1.0) } else { 0.0 };
        let thumb_y = track_y + ratio * travel;
        let thumb = zui_abi.RectF.new(track_x, thumb_y, thick, thumb_h);
        return ScrollbarMetrics {
            visible: true,
            track_rect: track,
            thumb_rect: thumb,
            scrollable_extent: max_y,
            thumb_travel: travel,
        };
    }

    pub fn horizontal_scrollbar(self^) -> ScrollbarMetrics {
        if !self.has_horizontal_overflow() || self.viewport_rect.is_empty() {
            return ScrollbarMetrics.hidden();
        }
        let max_x = self.state.max_scroll_x();
        let thick = zui_abi.f64_min(zui_abi.f64_max(2.0, self.scrollbar_thickness), self.viewport_rect.h);
        let margin = zui_abi.f64_max(0.0, self.scrollbar_margin);
        let corner_pad = if self.has_vertical_overflow() { thick + margin } else { 0.0 };
        let track_x = self.viewport_rect.x + margin;
        let track_y = zui_abi.f64_max(self.viewport_rect.y, self.viewport_rect.bottom() - thick - margin);
        let track_w = zui_abi.f64_max(0.0, self.viewport_rect.w - 2.0 * margin - corner_pad);
        if track_w <= 0.0 {
            return ScrollbarMetrics.hidden();
        }
        let track = zui_abi.RectF.new(track_x, track_y, track_w, thick);
        let raw_thumb_w = track_w * (self.state.viewport_w / self.state.content_w);
        let min_w = zui_abi.f64_min(zui_abi.f64_max(4.0, self.min_thumb_px), track_w);
        let thumb_w = zui_abi.f64_clamp(raw_thumb_w, min_w, track_w);
        let travel = zui_abi.f64_max(0.0, track_w - thumb_w);
        let ratio = if max_x > 0.0 { zui_abi.f64_clamp(self.state.scroll_x / max_x, 0.0, 1.0) } else { 0.0 };
        let thumb_x = track_x + ratio * travel;
        let thumb = zui_abi.RectF.new(thumb_x, track_y, thumb_w, thick);
        return ScrollbarMetrics {
            visible: true,
            track_rect: track,
            thumb_rect: thumb,
            scrollable_extent: max_x,
            thumb_travel: travel,
        };
    }

    pub fn hit_test_scrollbar(self^, pos: zui_abi.PointF) -> ScrollHoverPart {
        let vb = self.vertical_scrollbar();
        if vb.visible {
            if vb.thumb_rect.contains(pos) {
                return ScrollHoverPart.VerticalThumb;
            }
            if vb.track_rect.contains(pos) {
                return ScrollHoverPart.VerticalTrack;
            }
        }
        let hb = self.horizontal_scrollbar();
        if hb.visible {
            if hb.thumb_rect.contains(pos) {
                return ScrollHoverPart.HorizontalThumb;
            }
            if hb.track_rect.contains(pos) {
                return ScrollHoverPart.HorizontalTrack;
            }
        }
        return ScrollHoverPart.None;
    }

    fn apply_clamped_offsets(
        self~,
        target_x: f64,
        target_y: f64,
        consumed: bool,
        interaction: ScrollInteraction,
        force_repaint: bool,
    ) -> ScrollStepResult {
        let old_x = self.state.scroll_x;
        let old_y = self.state.scroll_y;
        self.state.scroll_x = target_x;
        self.state.scroll_y = target_y;
        let clamped_x = self.state.clamped_x();
        let clamped_y = self.state.clamped_y();
        self.state.scroll_x = clamped_x;
        self.state.scroll_y = clamped_y;

        let dx = clamped_x - old_x;
        let dy = clamped_y - old_y;
        let changed = (zui_abi.f64_abs(dx) > 0.0000001) || (zui_abi.f64_abs(dy) > 0.0000001);
        let repaint = changed || force_repaint;
        if changed {
            self.scroll_rev += 1u64;
            self.pending_delta_x = self.pending_delta_x + dx;
            self.pending_delta_y = self.pending_delta_y + dy;
            self.dirty_offset_changed = true;
            self.dirty_repaint_needed = true;
        } else if force_repaint {
            self.dirty_repaint_needed = true;
        }

        return ScrollStepResult {
            consumed: consumed,
            offset_changed: changed,
            repaint_needed: repaint,
            capturing: self.is_capturing(),
            interaction: interaction,
            scroll_delta_x: dx,
            scroll_delta_y: dy,
            scroll_x: clamped_x,
            scroll_y: clamped_y,
        };
    }

    pub fn set_viewport_rect(self~, rect: zui_abi.RectF) -> ScrollStepResult {
        let changed_geom = zui_abi.f64_abs(rect.x - self.viewport_rect.x) > 0.0001
            || zui_abi.f64_abs(rect.y - self.viewport_rect.y) > 0.0001
            || zui_abi.f64_abs(rect.w - self.viewport_rect.w) > 0.0001
            || zui_abi.f64_abs(rect.h - self.viewport_rect.h) > 0.0001;
        self.viewport_rect = rect;
        self.state.viewport_w = zui_abi.f64_max(0.0, rect.w);
        self.state.viewport_h = zui_abi.f64_max(0.0, rect.h);
        return self.apply_clamped_offsets(
            self.state.scroll_x,
            self.state.scroll_y,
            false,
            ScrollInteraction.Programmatic,
            changed_geom,
        );
    }

    pub fn set_content_size(self~, content_w: f64, content_h: f64) -> ScrollStepResult {
        let nw = zui_abi.f64_max(0.0, content_w);
        let nh = zui_abi.f64_max(0.0, content_h);
        let changed_geom = zui_abi.f64_abs(nw - self.state.content_w) > 0.0001
            || zui_abi.f64_abs(nh - self.state.content_h) > 0.0001;
        self.state.content_w = nw;
        self.state.content_h = nh;
        return self.apply_clamped_offsets(
            self.state.scroll_x,
            self.state.scroll_y,
            false,
            ScrollInteraction.Programmatic,
            changed_geom,
        );
    }

    pub fn set_scroll_offset(self~, next_x: f64, next_y: f64) -> ScrollStepResult {
        return self.apply_clamped_offsets(next_x, next_y, false, ScrollInteraction.Programmatic, false);
    }

    pub fn scroll_by(self~, dx: f64, dy: f64) -> ScrollStepResult {
        return self.apply_clamped_offsets(
            self.state.scroll_x + dx,
            self.state.scroll_y + dy,
            false,
            ScrollInteraction.Programmatic,
            false,
        );
    }

    pub fn scroll_to_top(self~) -> ScrollStepResult {
        return self.apply_clamped_offsets(self.state.scroll_x, 0.0, false, ScrollInteraction.Programmatic, false);
    }

    pub fn scroll_to_bottom(self~) -> ScrollStepResult {
        return self.apply_clamped_offsets(
            self.state.scroll_x,
            self.state.max_scroll_y(),
            false,
            ScrollInteraction.Programmatic,
            false,
        );
    }

    pub fn page_up(self~) -> ScrollStepResult {
        let step = zui_abi.f64_max(1.0, self.state.viewport_h * zui_abi.f64_clamp(self.page_step_ratio, 0.1, 1.0));
        return self.apply_clamped_offsets(
            self.state.scroll_x,
            self.state.scroll_y - step,
            true,
            ScrollInteraction.TrackPageUp,
            false,
        );
    }

    pub fn page_down(self~) -> ScrollStepResult {
        let step = zui_abi.f64_max(1.0, self.state.viewport_h * zui_abi.f64_clamp(self.page_step_ratio, 0.1, 1.0));
        return self.apply_clamped_offsets(
            self.state.scroll_x,
            self.state.scroll_y + step,
            true,
            ScrollInteraction.TrackPageDown,
            false,
        );
    }

    // Minimal scroll adjustment to bring vertical range [y, y + h] into view.
    // Does nothing if already completely visible. If item is taller than viewport, aligns top `y`.
    pub fn ensure_range_visible(self~, y: f64, h: f64) -> ScrollStepResult {
        let item_top = zui_abi.f64_max(0.0, y);
        let item_h = zui_abi.f64_max(0.0, h);
        let item_bottom = item_top + item_h;
        let view_top = self.state.scroll_y;
        let view_bottom = self.state.scroll_y + self.state.viewport_h;

        var target_y = view_top;
        if item_top < view_top {
            target_y = item_top;
        } else if item_bottom > view_bottom {
            if item_h >= self.state.viewport_h {
                target_y = item_top;
            } else {
                target_y = item_bottom - self.state.viewport_h;
            }
        }
        return self.apply_clamped_offsets(self.state.scroll_x, target_y, false, ScrollInteraction.Programmatic, false);
    }

    pub fn ensure_x_range_visible(self~, x: f64, w: f64) -> ScrollStepResult {
        let item_left = zui_abi.f64_max(0.0, x);
        let item_w = zui_abi.f64_max(0.0, w);
        let item_right = item_left + item_w;
        let view_left = self.state.scroll_x;
        let view_right = self.state.scroll_x + self.state.viewport_w;

        var target_x = view_left;
        if item_left < view_left {
            target_x = item_left;
        } else if item_right > view_right {
            if item_w >= self.state.viewport_w {
                target_x = item_left;
            } else {
                target_x = item_right - self.state.viewport_w;
            }
        }
        return self.apply_clamped_offsets(target_x, self.state.scroll_y, false, ScrollInteraction.Programmatic, false);
    }

    pub fn on_wheel_delta(self~, delta_x: f64, delta_y: f64) -> ScrollStepResult {
        return self.apply_clamped_offsets(
            self.state.scroll_x + delta_x,
            self.state.scroll_y + delta_y,
            true,
            ScrollInteraction.Wheel,
            false,
        );
    }

    pub fn on_wheel_event(self~, ev: zui_abi.WheelEvent) -> ScrollStepResult {
        if !self.viewport_rect.contains(ev.pos) && !self.is_capturing() {
            return ScrollStepResult {
                consumed: false,
                offset_changed: false,
                repaint_needed: false,
                capturing: self.is_capturing(),
                interaction: ScrollInteraction.None,
                scroll_delta_x: 0.0,
                scroll_delta_y: 0.0,
                scroll_x: self.state.scroll_x,
                scroll_y: self.state.scroll_y,
            };
        }
        let scale_x: f64 = ev.unit match {
            zui_abi.WheelUnit.Pixel => 1.0,
            zui_abi.WheelUnit.Line => self.wheel_line_px,
            zui_abi.WheelUnit.Page => zui_abi.f64_max(1.0, self.state.viewport_w * self.page_step_ratio),
        };
        let scale_y: f64 = ev.unit match {
            zui_abi.WheelUnit.Pixel => 1.0,
            zui_abi.WheelUnit.Line => self.wheel_line_px,
            zui_abi.WheelUnit.Page => zui_abi.f64_max(1.0, self.state.viewport_h * self.page_step_ratio),
        };
        var dx = ev.delta_x * scale_x;
        var dy = ev.delta_y * scale_y;
        // Shift + vertical mouse wheel maps to horizontal scroll when vertical delta is present.
        if ev.modifiers.shift && dx == 0.0 && dy != 0.0 && self.has_horizontal_overflow() {
            dx = dy;
            dy = 0.0;
        }
        return self.on_wheel_delta(dx, dy);
    }

    fn matches_captured_pointer(self^, ev: zui_abi.PointerEvent) -> bool {
        return self.is_capturing()
            && self.captured_device_id == ev.device_id
            && self.captured_pointer_id == ev.pointer_id
            && self.captured_seq_gen == ev.seq_gen;
    }

    pub fn cancel_capture(self~) -> bool {
        if !self.is_capturing() {
            return false;
        }
        self.captured_axis = ScrollAxis.None;
        self.captured_device_id = 0u64;
        self.captured_pointer_id = 0u64;
        self.captured_seq_gen = 0u64;
        self.hover_part = ScrollHoverPart.None;
        self.dirty_repaint_needed = true;
        return true;
    }

    pub fn on_pointer_event(self~, ev: zui_abi.PointerEvent) -> ScrollStepResult {
        // Active thumb drag capture ALWAYS continues receiving moves even when the pointer
        // leaves the scrollbar track or entire viewport, until Up or Cancel for that pointer.
        if self.is_capturing() {
            if !self.matches_captured_pointer(ev) {
                return ScrollStepResult {
                    consumed: false,
                    offset_changed: false,
                    repaint_needed: false,
                    capturing: true,
                    interaction: ScrollInteraction.None,
                    scroll_delta_x: 0.0,
                    scroll_delta_y: 0.0,
                    scroll_x: self.state.scroll_x,
                    scroll_y: self.state.scroll_y,
                };
            }
            let is_end = ev.phase match {
                zui_abi.PointerPhase.Up => true,
                zui_abi.PointerPhase.Cancel => true,
                _ => false,
            };
            if is_end {
                self.captured_axis = ScrollAxis.None;
                self.captured_device_id = 0u64;
                self.captured_pointer_id = 0u64;
                self.captured_seq_gen = 0u64;
                if ev.can_hover {
                    self.hover_part = self.hit_test_scrollbar(ev.pos);
                } else {
                    self.hover_part = ScrollHoverPart.None;
                }
                return self.apply_clamped_offsets(
                    self.state.scroll_x,
                    self.state.scroll_y,
                    true,
                    ScrollInteraction.ThumbRelease,
                    true,
                );
            }

            let is_move = ev.phase match {
                zui_abi.PointerPhase.Move => true,
                _ => false,
            };
            if is_move {
                if self.captured_axis.eq(ScrollAxis.Vertical) {
                    let vb = self.vertical_scrollbar();
                    var next_y = self.drag_start_scroll;
                    if vb.visible && vb.thumb_travel > 0.0 && vb.scrollable_extent > 0.0 {
                        let ptr_delta = ev.pos.y - self.drag_start_pointer_coord;
                        next_y = self.drag_start_scroll + (ptr_delta / vb.thumb_travel) * vb.scrollable_extent;
                    }
                    return self.apply_clamped_offsets(
                        self.state.scroll_x,
                        next_y,
                        true,
                        ScrollInteraction.ThumbDrag,
                        false,
                    );
                } else if self.captured_axis.eq(ScrollAxis.Horizontal) {
                    let hb = self.horizontal_scrollbar();
                    var next_x = self.drag_start_scroll;
                    if hb.visible && hb.thumb_travel > 0.0 && hb.scrollable_extent > 0.0 {
                        let ptr_delta = ev.pos.x - self.drag_start_pointer_coord;
                        next_x = self.drag_start_scroll + (ptr_delta / hb.thumb_travel) * hb.scrollable_extent;
                    }
                    return self.apply_clamped_offsets(
                        next_x,
                        self.state.scroll_y,
                        true,
                        ScrollInteraction.ThumbDrag,
                        false,
                    );
                }
            }
            return ScrollStepResult {
                consumed: true,
                offset_changed: false,
                repaint_needed: false,
                capturing: true,
                interaction: ScrollInteraction.ThumbDrag,
                scroll_delta_x: 0.0,
                scroll_delta_y: 0.0,
                scroll_x: self.state.scroll_x,
                scroll_y: self.state.scroll_y,
            };
        }

        // Not currently captured: handle hover or pointer-down on scrollbar thumb/track.
        let hit = self.hit_test_scrollbar(ev.pos);
        let is_hover_leave = ev.phase match {
            zui_abi.PointerPhase.HoverLeave => true,
            _ => false,
        };
        if is_hover_leave {
            let had_hover = !self.hover_part.eq(ScrollHoverPart.None);
            self.hover_part = ScrollHoverPart.None;
            if had_hover {
                self.dirty_repaint_needed = true;
            }
            return ScrollStepResult {
                consumed: false,
                offset_changed: false,
                repaint_needed: had_hover,
                capturing: false,
                interaction: ScrollInteraction.None,
                scroll_delta_x: 0.0,
                scroll_delta_y: 0.0,
                scroll_x: self.state.scroll_x,
                scroll_y: self.state.scroll_y,
            };
        }

        let is_down = ev.phase match {
            zui_abi.PointerPhase.Down => true,
            _ => false,
        };
        if !is_down {
            let next_hover = if ev.can_hover { hit } else { ScrollHoverPart.None };
            let hover_changed = !self.hover_part.eq(next_hover);
            self.hover_part = next_hover;
            if hover_changed {
                self.dirty_repaint_needed = true;
            }
            return ScrollStepResult {
                consumed: false,
                offset_changed: false,
                repaint_needed: hover_changed,
                capturing: false,
                interaction: ScrollInteraction.None,
                scroll_delta_x: 0.0,
                scroll_delta_y: 0.0,
                scroll_x: self.state.scroll_x,
                scroll_y: self.state.scroll_y,
            };
        }

        // PointerPhase.Down on vertical thumb -> acquire vertical drag capture.
        if hit.eq(ScrollHoverPart.VerticalThumb) {
            self.captured_axis = ScrollAxis.Vertical;
            self.captured_device_id = ev.device_id;
            self.captured_pointer_id = ev.pointer_id;
            self.captured_seq_gen = ev.seq_gen;
            self.drag_start_pointer_coord = ev.pos.y;
            self.drag_start_scroll = self.state.scroll_y;
            if ev.can_hover {
                self.hover_part = ScrollHoverPart.VerticalThumb;
            }
            return self.apply_clamped_offsets(
                self.state.scroll_x,
                self.state.scroll_y,
                true,
                ScrollInteraction.ThumbCaptureStart,
                true,
            );
        }

        // PointerPhase.Down on vertical track -> page-up or page-down.
        if hit.eq(ScrollHoverPart.VerticalTrack) {
            let vb = self.vertical_scrollbar();
            if ev.pos.y < vb.thumb_rect.y {
                return self.page_up();
            }
            return self.page_down();
        }

        // PointerPhase.Down on horizontal thumb -> acquire horizontal drag capture.
        if hit.eq(ScrollHoverPart.HorizontalThumb) {
            self.captured_axis = ScrollAxis.Horizontal;
            self.captured_device_id = ev.device_id;
            self.captured_pointer_id = ev.pointer_id;
            self.captured_seq_gen = ev.seq_gen;
            self.drag_start_pointer_coord = ev.pos.x;
            self.drag_start_scroll = self.state.scroll_x;
            if ev.can_hover {
                self.hover_part = ScrollHoverPart.HorizontalThumb;
            }
            return self.apply_clamped_offsets(
                self.state.scroll_x,
                self.state.scroll_y,
                true,
                ScrollInteraction.ThumbCaptureStart,
                true,
            );
        }

        // PointerPhase.Down on horizontal track -> horizontal page jump.
        if hit.eq(ScrollHoverPart.HorizontalTrack) {
            let hb = self.horizontal_scrollbar();
            let step = zui_abi.f64_max(1.0, self.state.viewport_w * zui_abi.f64_clamp(self.page_step_ratio, 0.1, 1.0));
            if ev.pos.x < hb.thumb_rect.x {
                return self.apply_clamped_offsets(
                    self.state.scroll_x - step,
                    self.state.scroll_y,
                    true,
                    ScrollInteraction.TrackPageUp,
                    false,
                );
            }
            return self.apply_clamped_offsets(
                self.state.scroll_x + step,
                self.state.scroll_y,
                true,
                ScrollInteraction.TrackPageDown,
                false,
            );
        }

        return ScrollStepResult {
            consumed: false,
            offset_changed: false,
            repaint_needed: false,
            capturing: false,
            interaction: ScrollInteraction.None,
            scroll_delta_x: 0.0,
            scroll_delta_y: 0.0,
            scroll_x: self.state.scroll_x,
            scroll_y: self.state.scroll_y,
        };
    }

    pub fn peek_dirty(self^) -> ScrollDirtyState {
        return ScrollDirtyState {
            offset_changed: self.dirty_offset_changed,
            repaint_needed: self.dirty_repaint_needed,
            scroll_delta_x: self.pending_delta_x,
            scroll_delta_y: self.pending_delta_y,
            scroll_rev: self.scroll_rev,
        };
    }

    pub fn take_dirty(self~) -> ScrollDirtyState {
        let out = self.peek_dirty();
        self.pending_delta_x = 0.0;
        self.pending_delta_y = 0.0;
        self.dirty_offset_changed = false;
        self.dirty_repaint_needed = false;
        return out;
    }
}

// ============================================================================
// SECTION 2: SplitPaneController — Interactive 2-Pane / 3-Pane Split Container
// Wraps `zui_style.compute_split_panes` directly (zero duplicated split math).
// ============================================================================

pub struct SplitLayout {
    pub bounds: zui_abi.RectF,
    pub axis: zui_style.SplitAxis,
    pub pane_count: i32,
    pub pane_0: zui_abi.RectF,
    pub pane_1: zui_abi.RectF,
    pub pane_2: zui_abi.RectF,
    pub divider_0: zui_abi.RectF,
    pub divider_1: zui_abi.RectF,
    pub hitbox_0: zui_abi.RectF,
    pub hitbox_1: zui_abi.RectF,
    pub layout_rev: u64,
}

impl SplitLayout {
    pub fn empty(axis: zui_style.SplitAxis, pane_count: i32) -> SplitLayout {
        return SplitLayout {
            bounds: zui_abi.RectF.zero(),
            axis: axis,
            pane_count: pane_count,
            pane_0: zui_abi.RectF.zero(),
            pane_1: zui_abi.RectF.zero(),
            pane_2: zui_abi.RectF.zero(),
            divider_0: zui_abi.RectF.zero(),
            divider_1: zui_abi.RectF.zero(),
            hitbox_0: zui_abi.RectF.zero(),
            hitbox_1: zui_abi.RectF.zero(),
            layout_rev: 0u64,
        };
    }
}

pub struct SplitPointerResult {
    pub consumed: bool,
    pub layout_changed: bool,
    pub capturing: bool,
    pub reset_triggered: bool,
    pub active_divider: i32,
    pub hovered_divider: i32,
}

fn axis_is_horizontal(axis: zui_style.SplitAxis) -> bool {
    return axis match {
        zui_style.SplitAxis.Horizontal => true,
        zui_style.SplitAxis.Vertical => false,
    };
}

fn rect_on_axis(bounds: zui_abi.RectF, axis: zui_style.SplitAxis, offset: f64, extent: f64) -> zui_abi.RectF {
    let ext = zui_abi.f64_max(0.0, extent);
    if axis_is_horizontal(axis) {
        return zui_abi.RectF.new(bounds.x + offset, bounds.y, ext, bounds.h);
    }
    return zui_abi.RectF.new(bounds.x, bounds.y + offset, bounds.w, ext);
}

fn clamped_grab_rect(
    bounds: zui_abi.RectF,
    axis: zui_style.SplitAxis,
    div_start: f64,
    div_extent: f64,
    grab_thickness: f64,
    min_limit: f64,
    max_limit: f64,
) -> zui_abi.RectF {
    let eff_grab = zui_abi.f64_max(div_extent, grab_thickness);
    let center = div_start + div_extent * 0.5;
    let lo = zui_abi.f64_max(min_limit, center - eff_grab * 0.5);
    let hi = zui_abi.f64_min(max_limit, center + eff_grab * 0.5);
    return rect_on_axis(bounds, axis, lo, zui_abi.f64_max(0.0, hi - lo));
}

pub struct SplitPaneController {
    pub axis: zui_style.SplitAxis,
    pub pane_count: i32,
    pub bounds: zui_abi.RectF,
    pub ratio_0: f64,
    pub ratio_1: f64,
    pub default_ratio_0: f64,
    pub default_ratio_1: f64,
    pub divider_thickness: f64,
    pub grab_thickness: f64,
    pub min_0: f64,
    pub min_1: f64,
    pub min_2: f64,
    pub max_0: f64,
    pub has_max_0: bool,
    pub max_1: f64,
    pub has_max_1: bool,
    pub max_2: f64,
    pub has_max_2: bool,
    pub double_click_ns: u64,
    pub last_click_divider: i32,
    pub last_click_ns: u64,
    pub active_divider: i32,
    pub hovered_divider: i32,
    pub captured_device_id: u64,
    pub captured_pointer_id: u64,
    pub captured_seq_gen: u64,
    pub drag_start_coord: f64,
    pub drag_start_ratio_0: f64,
    pub drag_start_ratio_1: f64,
    pub drag_start_pane_2_extent: f64,
    pub layout: SplitLayout,
}

impl SplitPaneController {
    pub fn new_two_pane(
        axis: zui_style.SplitAxis,
        bounds: zui_abi.RectF,
        ratio: f64,
        min_0: f64,
        min_1: f64,
    ) -> SplitPaneController {
        let r0 = zui_abi.f64_clamp(ratio, 0.0, 1.0);
        var ctrl = SplitPaneController {
            axis: axis,
            pane_count: 2,
            bounds: bounds,
            ratio_0: r0,
            ratio_1: 0.5,
            default_ratio_0: r0,
            default_ratio_1: 0.5,
            divider_thickness: 4.0,
            grab_thickness: 12.0,
            min_0: zui_abi.f64_max(0.0, min_0),
            min_1: zui_abi.f64_max(0.0, min_1),
            min_2: 0.0,
            max_0: 0.0,
            has_max_0: false,
            max_1: 0.0,
            has_max_1: false,
            max_2: 0.0,
            has_max_2: false,
            double_click_ns: 400000000u64,
            last_click_divider: -1,
            last_click_ns: 0u64,
            active_divider: -1,
            hovered_divider: -1,
            captured_device_id: 0u64,
            captured_pointer_id: 0u64,
            captured_seq_gen: 0u64,
            drag_start_coord: 0.0,
            drag_start_ratio_0: r0,
            drag_start_ratio_1: 0.5,
            drag_start_pane_2_extent: 0.0,
            layout: SplitLayout.empty(axis, 2),
        };
        ctrl.recompute_layout();
        return ctrl;
    }

    // 3-pane split initialized by `(first_share, second_share)` fractions of total space;
    // the third pane receives `max(0.0, 1.0 - first_share - second_share)`.
    pub fn new_three_pane(
        axis: zui_style.SplitAxis,
        bounds: zui_abi.RectF,
        first_share: f64,
        second_share: f64,
        min_0: f64,
        min_1: f64,
        min_2: f64,
    ) -> SplitPaneController {
        let r0 = zui_abi.f64_clamp(first_share, 0.0, 1.0);
        let rem = zui_abi.f64_max(0.0001, 1.0 - r0);
        let r1 = zui_abi.f64_clamp(second_share / rem, 0.0, 1.0);
        var ctrl = SplitPaneController {
            axis: axis,
            pane_count: 3,
            bounds: bounds,
            ratio_0: r0,
            ratio_1: r1,
            default_ratio_0: r0,
            default_ratio_1: r1,
            divider_thickness: 4.0,
            grab_thickness: 12.0,
            min_0: zui_abi.f64_max(0.0, min_0),
            min_1: zui_abi.f64_max(0.0, min_1),
            min_2: zui_abi.f64_max(0.0, min_2),
            max_0: 0.0,
            has_max_0: false,
            max_1: 0.0,
            has_max_1: false,
            max_2: 0.0,
            has_max_2: false,
            double_click_ns: 400000000u64,
            last_click_divider: -1,
            last_click_ns: 0u64,
            active_divider: -1,
            hovered_divider: -1,
            captured_device_id: 0u64,
            captured_pointer_id: 0u64,
            captured_seq_gen: 0u64,
            drag_start_coord: 0.0,
            drag_start_ratio_0: r0,
            drag_start_ratio_1: r1,
            drag_start_pane_2_extent: 0.0,
            layout: SplitLayout.empty(axis, 3),
        };
        ctrl.recompute_layout();
        return ctrl;
    }

    fn total_extent(self^) -> f64 {
        if axis_is_horizontal(self.axis) {
            return zui_abi.f64_max(0.0, self.bounds.w);
        }
        return zui_abi.f64_max(0.0, self.bounds.h);
    }

    fn pointer_axis_coord(self^, pos: zui_abi.PointF) -> f64 {
        if axis_is_horizontal(self.axis) {
            return pos.x;
        }
        return pos.y;
    }

    fn build_outer_config(self^, ratio: f64, drag_delta: f64) -> zui_style.SplitConfig {
        var cfg = if axis_is_horizontal(self.axis) {
            zui_style.SplitConfig.horizontal(ratio)
        } else {
            zui_style.SplitConfig.vertical(ratio)
        };
        cfg.drag_delta = drag_delta;
        cfg.divider_thickness = zui_abi.f64_max(0.0, self.divider_thickness);
        cfg.first_min = self.min_0;
        cfg.first_max = self.max_0;
        cfg.has_first_max = self.has_max_0;
        if self.pane_count == 2 {
            cfg.second_min = self.min_1;
            cfg.second_max = self.max_1;
            cfg.has_second_max = self.has_max_1;
        } else {
            cfg.second_min = self.min_1 + self.min_2 + cfg.divider_thickness;
            if self.has_max_1 && self.has_max_2 {
                cfg.second_max = self.max_1 + self.max_2 + cfg.divider_thickness;
                cfg.has_second_max = true;
            }
        }
        return cfg;
    }

    fn build_inner_config(self^, ratio: f64, drag_delta: f64) -> zui_style.SplitConfig {
        var cfg = if axis_is_horizontal(self.axis) {
            zui_style.SplitConfig.horizontal(ratio)
        } else {
            zui_style.SplitConfig.vertical(ratio)
        };
        cfg.drag_delta = drag_delta;
        cfg.divider_thickness = zui_abi.f64_max(0.0, self.divider_thickness);
        cfg.first_min = self.min_1;
        cfg.first_max = self.max_1;
        cfg.has_first_max = self.has_max_1;
        cfg.second_min = self.min_2;
        cfg.second_max = self.max_2;
        cfg.has_second_max = self.has_max_2;
        return cfg;
    }

    pub fn recompute_layout(self~) {
        let total = self.total_extent();
        let outer = zui_style.compute_split_panes(total, self.build_outer_config(self.ratio_0, 0.0));
        let next_rev = self.layout.layout_rev + 1u64;

        if self.pane_count == 2 {
            let p0_rect = rect_on_axis(self.bounds, self.axis, 0.0, outer.first_extent);
            let d0_start = outer.first_extent;
            let d0_rect = rect_on_axis(self.bounds, self.axis, d0_start, outer.divider_extent);
            let p1_start = d0_start + outer.divider_extent;
            let p1_rect = rect_on_axis(self.bounds, self.axis, p1_start, outer.second_extent);
            let hb0 = clamped_grab_rect(
                self.bounds,
                self.axis,
                d0_start,
                outer.divider_extent,
                self.grab_thickness,
                0.0,
                total,
            );
            self.layout = SplitLayout {
                bounds: self.bounds,
                axis: self.axis,
                pane_count: 2,
                pane_0: p0_rect,
                pane_1: p1_rect,
                pane_2: zui_abi.RectF.zero(),
                divider_0: d0_rect,
                divider_1: zui_abi.RectF.zero(),
                hitbox_0: hb0,
                hitbox_1: zui_abi.RectF.zero(),
                layout_rev: next_rev,
            };
            return;
        }

        // 3-pane layout: nested `zui_style.compute_split_panes` calls!
        let inner = zui_style.compute_split_panes(outer.second_extent, self.build_inner_config(self.ratio_1, 0.0));
        let p0_rect = rect_on_axis(self.bounds, self.axis, 0.0, outer.first_extent);
        let d0_start = outer.first_extent;
        let d0_rect = rect_on_axis(self.bounds, self.axis, d0_start, outer.divider_extent);
        let p1_start = d0_start + outer.divider_extent;
        let p1_rect = rect_on_axis(self.bounds, self.axis, p1_start, inner.first_extent);
        let d1_start = p1_start + inner.first_extent;
        let d1_rect = rect_on_axis(self.bounds, self.axis, d1_start, inner.divider_extent);
        let p2_start = d1_start + inner.divider_extent;
        let p2_rect = rect_on_axis(self.bounds, self.axis, p2_start, inner.second_extent);

        // Prevent grab hitboxes from overlapping on very narrow containers.
        let d0_center = d0_start + outer.divider_extent * 0.5;
        let d1_center = d1_start + inner.divider_extent * 0.5;
        let mid = (d0_center + d1_center) * 0.5;
        let hb0 = clamped_grab_rect(
            self.bounds,
            self.axis,
            d0_start,
            outer.divider_extent,
            self.grab_thickness,
            0.0,
            mid,
        );
        let hb1 = clamped_grab_rect(
            self.bounds,
            self.axis,
            d1_start,
            inner.divider_extent,
            self.grab_thickness,
            mid,
            total,
        );

        self.layout = SplitLayout {
            bounds: self.bounds,
            axis: self.axis,
            pane_count: 3,
            pane_0: p0_rect,
            pane_1: p1_rect,
            pane_2: p2_rect,
            divider_0: d0_rect,
            divider_1: d1_rect,
            hitbox_0: hb0,
            hitbox_1: hb1,
            layout_rev: next_rev,
        };
    }

    pub fn set_divider_geometry(self~, divider_thickness: f64, grab_thickness: f64) {
        self.divider_thickness = zui_abi.f64_max(0.0, divider_thickness);
        self.grab_thickness = zui_abi.f64_max(self.divider_thickness, grab_thickness);
        self.recompute_layout();
    }

    pub fn set_min_sizes(self~, min_0: f64, min_1: f64, min_2: f64) {
        self.min_0 = zui_abi.f64_max(0.0, min_0);
        self.min_1 = zui_abi.f64_max(0.0, min_1);
        self.min_2 = zui_abi.f64_max(0.0, min_2);
        self.recompute_layout();
    }

    pub fn set_bounds(self~, bounds: zui_abi.RectF) -> bool {
        let changed = zui_abi.f64_abs(bounds.x - self.bounds.x) > 0.0001
            || zui_abi.f64_abs(bounds.y - self.bounds.y) > 0.0001
            || zui_abi.f64_abs(bounds.w - self.bounds.w) > 0.0001
            || zui_abi.f64_abs(bounds.h - self.bounds.h) > 0.0001;
        self.bounds = bounds;
        self.recompute_layout();
        return changed;
    }

    pub fn set_ratios(self~, ratio_0: f64, ratio_1: f64) {
        self.ratio_0 = zui_abi.f64_clamp(ratio_0, 0.0, 1.0);
        self.ratio_1 = zui_abi.f64_clamp(ratio_1, 0.0, 1.0);
        self.recompute_layout();
    }

    pub fn reset_divider(self~, divider_idx: i32) -> bool {
        if divider_idx == 0 {
            let changed = zui_abi.f64_abs(self.ratio_0 - self.default_ratio_0) > 0.000001;
            self.ratio_0 = self.default_ratio_0;
            self.recompute_layout();
            return changed;
        }
        if divider_idx == 1 && self.pane_count == 3 {
            let changed = zui_abi.f64_abs(self.ratio_1 - self.default_ratio_1) > 0.000001;
            self.ratio_1 = self.default_ratio_1;
            self.recompute_layout();
            return changed;
        }
        return false;
    }

    pub fn reset_all(self~) -> bool {
        let changed = zui_abi.f64_abs(self.ratio_0 - self.default_ratio_0) > 0.000001
            || (self.pane_count == 3 && zui_abi.f64_abs(self.ratio_1 - self.default_ratio_1) > 0.000001);
        self.ratio_0 = self.default_ratio_0;
        self.ratio_1 = self.default_ratio_1;
        self.recompute_layout();
        return changed;
    }

    pub fn is_capturing(self^) -> bool {
        return self.active_divider >= 0;
    }

    pub fn hit_test_divider(self^, pos: zui_abi.PointF) -> i32 {
        if self.layout.hitbox_0.contains(pos) {
            return 0;
        }
        if self.pane_count == 3 && self.layout.hitbox_1.contains(pos) {
            return 1;
        }
        return -1;
    }

    pub fn hit_test_pane(self^, pos: zui_abi.PointF) -> i32 {
        if self.layout.pane_0.contains(pos) {
            return 0;
        }
        if self.layout.pane_1.contains(pos) {
            return 1;
        }
        if self.pane_count == 3 && self.layout.pane_2.contains(pos) {
            return 2;
        }
        return -1;
    }

    pub fn layout_snapshot(self^) -> SplitLayout {
        return self.layout;
    }

    pub fn pane_rect(self^, idx: i32) -> zui_abi.RectF {
        if idx == 0 { return self.layout.pane_0; }
        if idx == 1 { return self.layout.pane_1; }
        if idx == 2 && self.pane_count == 3 { return self.layout.pane_2; }
        return zui_abi.RectF.zero();
    }

    pub fn divider_rect(self^, idx: i32) -> zui_abi.RectF {
        if idx == 0 { return self.layout.divider_0; }
        if idx == 1 && self.pane_count == 3 { return self.layout.divider_1; }
        return zui_abi.RectF.zero();
    }

    pub fn divider_hitbox(self^, idx: i32) -> zui_abi.RectF {
        if idx == 0 { return self.layout.hitbox_0; }
        if idx == 1 && self.pane_count == 3 { return self.layout.hitbox_1; }
        return zui_abi.RectF.zero();
    }

    fn matches_captured_pointer(self^, ev: zui_abi.PointerEvent) -> bool {
        return self.active_divider >= 0
            && self.captured_device_id == ev.device_id
            && self.captured_pointer_id == ev.pointer_id
            && self.captured_seq_gen == ev.seq_gen;
    }

    pub fn cancel_capture(self~) -> bool {
        if self.active_divider < 0 {
            return false;
        }
        self.active_divider = -1;
        self.captured_device_id = 0u64;
        self.captured_pointer_id = 0u64;
        self.captured_seq_gen = 0u64;
        self.hovered_divider = -1;
        return true;
    }

    pub fn on_pointer_event(self~, ev: zui_abi.PointerEvent) -> SplitPointerResult {
        // Captured divider drag NEVER loses capture when the pointer leaves the divider
        // or container bounds; only Up or Cancel for the captured pointer ends capture.
        if self.active_divider >= 0 {
            if !self.matches_captured_pointer(ev) {
                return SplitPointerResult {
                    consumed: false,
                    layout_changed: false,
                    capturing: true,
                    reset_triggered: false,
                    active_divider: self.active_divider,
                    hovered_divider: self.hovered_divider,
                };
            }
            let is_end = ev.phase match {
                zui_abi.PointerPhase.Up => true,
                zui_abi.PointerPhase.Cancel => true,
                _ => false,
            };
            if is_end {
                self.active_divider = -1;
                self.captured_device_id = 0u64;
                self.captured_pointer_id = 0u64;
                self.captured_seq_gen = 0u64;
                self.hovered_divider = if ev.can_hover { self.hit_test_divider(ev.pos) } else { -1 };
                return SplitPointerResult {
                    consumed: true,
                    layout_changed: false,
                    capturing: false,
                    reset_triggered: false,
                    active_divider: -1,
                    hovered_divider: self.hovered_divider,
                };
            }

            let is_move = ev.phase match {
                zui_abi.PointerPhase.Move => true,
                _ => false,
            };
            if is_move {
                let delta = self.pointer_axis_coord(ev.pos) - self.drag_start_coord;
                let total = self.total_extent();
                let old_r0 = self.ratio_0;
                let old_r1 = self.ratio_1;

                if self.active_divider == 0 {
                    let outer = zui_style.compute_split_panes(
                        total,
                        self.build_outer_config(self.drag_start_ratio_0, delta),
                    );
                    self.ratio_0 = outer.effective_ratio;
                    if self.pane_count == 3 {
                        // Anchor pane 2's extent while dragging divider 0 so divider 1 stays stable
                        // until pane 1 hits its minimum width (then inner compute_split_panes clamps).
                        let d = zui_abi.f64_max(0.0, self.divider_thickness);
                        let rem_net = zui_abi.f64_max(0.0, outer.second_extent - d);
                        let desired_r1 = if rem_net > 0.0 {
                            zui_abi.f64_clamp((rem_net - self.drag_start_pane_2_extent) / rem_net, 0.0, 1.0)
                        } else {
                            self.drag_start_ratio_1
                        };
                        let inner = zui_style.compute_split_panes(
                            outer.second_extent,
                            self.build_inner_config(desired_r1, 0.0),
                        );
                        self.ratio_1 = inner.effective_ratio;
                    }
                } else if self.active_divider == 1 && self.pane_count == 3 {
                    let outer = zui_style.compute_split_panes(
                        total,
                        self.build_outer_config(self.drag_start_ratio_0, 0.0),
                    );
                    let inner = zui_style.compute_split_panes(
                        outer.second_extent,
                        self.build_inner_config(self.drag_start_ratio_1, delta),
                    );
                    self.ratio_0 = outer.effective_ratio;
                    self.ratio_1 = inner.effective_ratio;
                }

                // Immediately recompute layout & hitboxes so both are strictly consistent after every step!
                self.recompute_layout();
                let changed = zui_abi.f64_abs(self.ratio_0 - old_r0) > 0.0000001
                    || zui_abi.f64_abs(self.ratio_1 - old_r1) > 0.0000001;
                return SplitPointerResult {
                    consumed: true,
                    layout_changed: changed,
                    capturing: true,
                    reset_triggered: false,
                    active_divider: self.active_divider,
                    hovered_divider: self.hovered_divider,
                };
            }

            return SplitPointerResult {
                consumed: true,
                layout_changed: false,
                capturing: true,
                reset_triggered: false,
                active_divider: self.active_divider,
                hovered_divider: self.hovered_divider,
            };
        }

        // Not currently captured.
        let is_hover_leave = ev.phase match {
            zui_abi.PointerPhase.HoverLeave => true,
            _ => false,
        };
        if is_hover_leave {
            self.hovered_divider = -1;
            return SplitPointerResult {
                consumed: false,
                layout_changed: false,
                capturing: false,
                reset_triggered: false,
                active_divider: -1,
                hovered_divider: -1,
            };
        }

        let hit_div = self.hit_test_divider(ev.pos);
        let is_down = ev.phase match {
            zui_abi.PointerPhase.Down => true,
            _ => false,
        };
        if !is_down {
            self.hovered_divider = if ev.can_hover { hit_div } else { -1 };
            return SplitPointerResult {
                consumed: false,
                layout_changed: false,
                capturing: false,
                reset_triggered: false,
                active_divider: -1,
                hovered_divider: self.hovered_divider,
            };
        }

        if hit_div < 0 {
            self.last_click_divider = -1;
            return SplitPointerResult {
                consumed: false,
                layout_changed: false,
                capturing: false,
                reset_triggered: false,
                active_divider: -1,
                hovered_divider: if ev.can_hover { -1 } else { -1 },
            };
        }

        // Check double-click on the same divider to reset its ratio.
        let is_dbl_click = self.last_click_divider == hit_div
            && self.last_click_ns != 0u64
            && ev.timestamp_ns >= self.last_click_ns
            && (ev.timestamp_ns - self.last_click_ns) <= self.double_click_ns;

        if is_dbl_click {
            self.last_click_divider = -1;
            self.last_click_ns = 0u64;
            let changed = self.reset_divider(hit_div);
            self.hovered_divider = if ev.can_hover { self.hit_test_divider(ev.pos) } else { -1 };
            return SplitPointerResult {
                consumed: true,
                layout_changed: changed,
                capturing: false,
                reset_triggered: true,
                active_divider: -1,
                hovered_divider: self.hovered_divider,
            };
        }

        // Single click down on divider: record timestamp for double-click & start pointer capture.
        self.last_click_divider = hit_div;
        self.last_click_ns = ev.timestamp_ns;
        self.active_divider = hit_div;
        self.hovered_divider = if ev.can_hover { hit_div } else { -1 };
        self.captured_device_id = ev.device_id;
        self.captured_pointer_id = ev.pointer_id;
        self.captured_seq_gen = ev.seq_gen;
        self.drag_start_coord = self.pointer_axis_coord(ev.pos);
        self.drag_start_ratio_0 = self.ratio_0;
        self.drag_start_ratio_1 = self.ratio_1;
        self.drag_start_pane_2_extent = if axis_is_horizontal(self.axis) {
            self.layout.pane_2.w
        } else {
            self.layout.pane_2.h
        };

        return SplitPointerResult {
            consumed: true,
            layout_changed: false,
            capturing: true,
            reset_triggered: false,
            active_divider: hit_div,
            hovered_divider: self.hovered_divider,
        };
    }
}

// ============================================================================
// SECTION 3: VirtualListController — Stable-Key Interactive Virtual List
// Wraps `zui_data.VirtualList` + `ScrollViewport` with bounded windowing,
// stable business keys, deletion-safe generational handles, stale source/version
// rejection, and incremental `ViewportDiff` (entered / stayed / exited).
// ============================================================================

pub enum ApplyStatus {
    Applied,
    RejectedStaleSource,
    RejectedStaleVersion,
    RejectedStaleRequest,
}

impl ApplyStatus {
    pub fn eq(self^, other: ApplyStatus) -> bool {
        let a: i32 = self.* match {
            ApplyStatus.Applied => 0,
            ApplyStatus.RejectedStaleSource => 1,
            ApplyStatus.RejectedStaleVersion => 2,
            ApplyStatus.RejectedStaleRequest => 3,
        };
        let b: i32 = other match {
            ApplyStatus.Applied => 0,
            ApplyStatus.RejectedStaleSource => 1,
            ApplyStatus.RejectedStaleVersion => 2,
            ApplyStatus.RejectedStaleRequest => 3,
        };
        return a == b;
    }

    pub fn is_applied(self^) -> bool {
        return self.* match {
            ApplyStatus.Applied => true,
            _ => false,
        };
    }
}

pub enum HitHandleStatus {
    Valid,
    InvalidDeleted,
    InvalidStaleSource,
    InvalidStaleVersion,
    InvalidStaleHandle,
}

impl HitHandleStatus {
    pub fn eq(self^, other: HitHandleStatus) -> bool {
        let a: i32 = self.* match {
            HitHandleStatus.Valid => 0,
            HitHandleStatus.InvalidDeleted => 1,
            HitHandleStatus.InvalidStaleSource => 2,
            HitHandleStatus.InvalidStaleVersion => 3,
            HitHandleStatus.InvalidStaleHandle => 4,
        };
        let b: i32 = other match {
            HitHandleStatus.Valid => 0,
            HitHandleStatus.InvalidDeleted => 1,
            HitHandleStatus.InvalidStaleSource => 2,
            HitHandleStatus.InvalidStaleVersion => 3,
            HitHandleStatus.InvalidStaleHandle => 4,
        };
        return a == b;
    }

    pub fn is_valid(self^) -> bool {
        return self.* match {
            HitHandleStatus.Valid => true,
            _ => false,
        };
    }
}

pub struct AsyncWindowToken {
    pub source_id: u64,
    pub source_version: u64,
    pub order_rev: u64,
    pub request_seq: u64,
}

pub struct WindowRequest {
    pub source_id: u64,
    pub source_version: u64,
    pub order_rev: u64,
    pub visible_start: i64,
    pub visible_end_exclusive: i64,
    pub screen_start: i64,
    pub screen_end_exclusive: i64,
    pub count: i64,
}

pub struct RowHitHandle {
    pub source_id: u64,
    pub source_version: u64,
    pub stable_key: u64,
    pub row_index: i64,
    pub hit_gen: u64,
}

impl RowHitHandle {
    pub fn invalid() -> RowHitHandle {
        return RowHitHandle {
            source_id: 0u64,
            source_version: 0u64,
            stable_key: 0u64,
            row_index: -1,
            hit_gen: 0u64,
        };
    }

    pub fn is_populated(self^) -> bool {
        return self.source_id != 0u64 && self.hit_gen != 0u64 && self.row_index >= 0;
    }
}

pub struct VisibleRowItem {
    pub row_index: i64,
    pub stable_key: u64,
    pub hit_gen: u64,
    pub content_y: f64,
    pub viewport_y: f64,
    pub height: f64,
    pub selected: bool,
    pub focused: bool,
    pub expanded: bool,
    pub has_draft: bool,
    pub draft_rev: u64,
}

pub struct RowTransientState {
    pub stable_key: u64,
    pub expanded: bool,
    pub draft_rev: u64,
    pub draft_tag: u64,
    pub draft_text: Vec<u8>,
}

pub struct DiffEnteredRow {
    pub stable_key: u64,
    pub row_index: i64,
    pub content_y: f64,
    pub viewport_y: f64,
    pub height: f64,
}

pub struct DiffStayedRow {
    pub stable_key: u64,
    pub old_row_index: i64,
    pub new_row_index: i64,
    pub old_viewport_y: f64,
    pub new_viewport_y: f64,
    pub delta_y: f64,
    pub height: f64,
    pub height_changed: bool,
    pub width_changed: bool,
    pub needs_reshape: bool,
}

pub struct DiffExitedRow {
    pub stable_key: u64,
    pub old_row_index: i64,
}

pub struct ViewportDiff {
    pub source_id: u64,
    pub source_version: u64,
    pub width_px: f64,
    pub width_changed: bool,
    pub scroll_delta_y: f64,
    pub entered: Vec<DiffEnteredRow>,
    pub stayed: Vec<DiffStayedRow>,
    pub exited: Vec<DiffExitedRow>,
}

impl ViewportDiff {
    pub fn empty(source_id: u64, source_version: u64, width_px: f64) -> ViewportDiff {
        return ViewportDiff {
            source_id: source_id,
            source_version: source_version,
            width_px: width_px,
            width_changed: false,
            scroll_delta_y: 0.0,
            entered: Vec.new(),
            stayed: Vec.new(),
            exited: Vec.new(),
        };
    }

    pub fn entered_count(self^) -> i64 { return self.entered.len(); }
    pub fn stayed_count(self^) -> i64 { return self.stayed.len(); }
    pub fn exited_count(self^) -> i64 { return self.exited.len(); }

    pub fn reshape_required_count(self^) -> i64 {
        var n = self.entered.len();
        let ss = self.stayed.as_slice();
        var i: i64 = 0;
        while i < ss.len() {
            if ss[i].needs_reshape {
                n += 1;
            }
            i += 1;
        }
        return n;
    }

    pub fn reused_without_reshape_count(self^) -> i64 {
        var n: i64 = 0;
        let ss = self.stayed.as_slice();
        var i: i64 = 0;
        while i < ss.len() {
            if !ss[i].needs_reshape {
                n += 1;
            }
            i += 1;
        }
        return n;
    }

    pub fn contains_entered_key(self^, key: u64) -> bool {
        let es = self.entered.as_slice();
        var i: i64 = 0;
        while i < es.len() {
            if es[i].stable_key == key { return true; }
            i += 1;
        }
        return false;
    }

    pub fn contains_stayed_key(self^, key: u64) -> bool {
        let ss = self.stayed.as_slice();
        var i: i64 = 0;
        while i < ss.len() {
            if ss[i].stable_key == key { return true; }
            i += 1;
        }
        return false;
    }

    pub fn contains_exited_key(self^, key: u64) -> bool {
        let xs = self.exited.as_slice();
        var i: i64 = 0;
        while i < xs.len() {
            if xs[i].stable_key == key { return true; }
            i += 1;
        }
        return false;
    }
}

pub struct WindowApplyResult {
    pub status: ApplyStatus,
    pub materialized_count: i64,
    pub diff: ViewportDiff,
}

pub struct ListPointerResult {
    pub consumed: bool,
    pub scroll_result: ScrollStepResult,
    pub hit_row: Option<RowHitHandle>,
    pub activated_key: Option<u64>,
}

pub struct VirtualListController {
    pub source_id: u64,
    pub source_version: u64,
    pub order_rev: u64,
    pub total_count: i64,
    pub list_slot: u32,
    pub next_request_seq: u64,
    pub latest_request_seq: u64,
    pub next_hit_gen: u64,
    pub last_viewport_width: f64,
    pub last_sync_scroll_y: f64,
    pub has_synced_once: bool,
    pub scroll: ScrollViewport,
    pub vlist: zui_data.VirtualList,
    pub visible_rows: Vec<VisibleRowItem>,
    pub has_selection: bool,
    pub selected_key: u64,
    pub has_focus: bool,
    pub focused_key: u64,
    pub transient_states: Vec<RowTransientState>,
    pub deleted_keys: Vec<u64>,
    pub rejected_stale_source_count: u64,
    pub rejected_stale_version_count: u64,
    pub rejected_stale_request_count: u64,
    pub total_entered_rows: u64,
    pub total_stayed_rows: u64,
    pub total_exited_rows: u64,
}

impl VirtualListController {
    pub fn new_fixed(
        source_id: u64,
        source_version: u64,
        viewport_rect: zui_abi.RectF,
        total_count: i64,
        row_height: f64,
        overscan_rows: i64,
    ) -> VirtualListController {
        let cnt = zui_abi.i64_max(0, total_count);
        let vl = zui_data.VirtualList.new_fixed(row_height, overscan_rows, 16);
        let total_h = vl.total_height_for(cnt);
        let sc = ScrollViewport.new(viewport_rect, viewport_rect.w, total_h);
        return VirtualListController {
            source_id: source_id,
            source_version: source_version,
            order_rev: 1u64,
            total_count: cnt,
            list_slot: 1u32,
            next_request_seq: 1u64,
            latest_request_seq: 0u64,
            next_hit_gen: 1u64,
            last_viewport_width: viewport_rect.w,
            last_sync_scroll_y: 0.0,
            has_synced_once: false,
            scroll: sc,
            vlist: vl,
            visible_rows: Vec.new(),
            has_selection: false,
            selected_key: 0u64,
            has_focus: false,
            focused_key: 0u64,
            transient_states: Vec.new(),
            deleted_keys: Vec.new(),
            rejected_stale_source_count: 0u64,
            rejected_stale_version_count: 0u64,
            rejected_stale_request_count: 0u64,
            total_entered_rows: 0u64,
            total_stayed_rows: 0u64,
            total_exited_rows: 0u64,
        };
    }

    pub fn new_variable(
        source_id: u64,
        source_version: u64,
        viewport_rect: zui_abi.RectF,
        total_count: i64,
        estimated_row_height: f64,
        overscan_rows: i64,
    ) -> VirtualListController {
        let cnt = zui_abi.i64_max(0, total_count);
        let vl = zui_data.VirtualList.new_variable(cnt, estimated_row_height, overscan_rows, 16);
        let total_h = vl.total_height_for(cnt);
        let sc = ScrollViewport.new(viewport_rect, viewport_rect.w, total_h);
        return VirtualListController {
            source_id: source_id,
            source_version: source_version,
            order_rev: 1u64,
            total_count: cnt,
            list_slot: 1u32,
            next_request_seq: 1u64,
            latest_request_seq: 0u64,
            next_hit_gen: 1u64,
            last_viewport_width: viewport_rect.w,
            last_sync_scroll_y: 0.0,
            has_synced_once: false,
            scroll: sc,
            vlist: vl,
            visible_rows: Vec.new(),
            has_selection: false,
            selected_key: 0u64,
            has_focus: false,
            focused_key: 0u64,
            transient_states: Vec.new(),
            deleted_keys: Vec.new(),
            rejected_stale_source_count: 0u64,
            rejected_stale_version_count: 0u64,
            rejected_stale_request_count: 0u64,
            total_entered_rows: 0u64,
            total_stayed_rows: 0u64,
            total_exited_rows: 0u64,
        };
    }

    fn alloc_hit_gen(self~) -> u64 {
        let g = self.next_hit_gen;
        self.next_hit_gen += 1u64;
        return g;
    }

    fn sync_scroll_content_height(self~) {
        let total_h = self.vlist.total_height_for(self.total_count);
        let _ = self.scroll.set_content_size(self.scroll.content_width(), total_h);
    }

    pub fn materialized_count(self^) -> i64 {
        return self.visible_rows.len();
    }

    pub fn total_content_height(self^) -> f64 {
        return self.vlist.total_height_for(self.total_count);
    }

    pub fn row_offset(self^, row_index: i64) -> f64 {
        return self.vlist.row_offset_for(row_index, self.total_count);
    }

    pub fn row_height(self^, row_index: i64) -> f64 {
        return self.vlist.row_height_for(row_index, self.total_count);
    }

    pub fn set_viewport_rect(self~, rect: zui_abi.RectF) -> ScrollStepResult {
        let res = self.scroll.set_viewport_rect(rect);
        return res;
    }

    pub fn set_row_measured_height(self~, row_index: i64, measured_h: f64) -> bool {
        if self.vlist.fixed_mode {
            return false;
        }
        let ok = self.vlist.heights.set_measured(row_index, measured_h);
        if ok {
            self.sync_scroll_content_height();
        }
        return ok;
    }

    // Updates a variable row height while compensating scroll_y if the row lies strictly above the viewport top.
    pub fn set_row_measured_height_anchored(self~, row_index: i64, measured_h: f64) -> bool {
        if self.vlist.fixed_mode || row_index < 0 || row_index >= self.total_count {
            return false;
        }
        let old_top = self.vlist.heights.row_offset(row_index);
        let old_h = self.vlist.heights.row_height(row_index);
        let ok = self.vlist.heights.set_measured(row_index, measured_h);
        if !ok {
            return false;
        }
        let new_h = self.vlist.heights.row_height(row_index);
        let delta_h = new_h - old_h;
        self.sync_scroll_content_height();
        if old_top + old_h <= self.scroll.scroll_y() && zui_abi.f64_abs(delta_h) > 0.0001 {
            let _ = self.scroll.scroll_by(0.0, delta_h);
        }
        return true;
    }

    pub fn ensure_row_visible(self~, row_index: i64) -> ScrollStepResult {
        if row_index < 0 || row_index >= self.total_count {
            return self.scroll.set_scroll_offset(self.scroll.scroll_x(), self.scroll.scroll_y());
        }
        let y = self.vlist.row_offset_for(row_index, self.total_count);
        let h = self.vlist.row_height_for(row_index, self.total_count);
        return self.scroll.ensure_range_visible(y, h);
    }

    // Computes the exact visible + overscan window to materialize/request — O(1) fixed, O(log N) variable.
    // Never materializes off-screen rows even for 200,000+ item sources!
    pub fn compute_window_request(self^) -> WindowRequest {
        let sy = self.scroll.scroll_y();
        let vh = self.scroll.viewport_height();
        let vis = self.vlist.compute_visible_range(sy, vh, self.total_count);
        let scr = self.vlist.compute_screen_range(sy, vh, self.total_count);
        return WindowRequest {
            source_id: self.source_id,
            source_version: self.source_version,
            order_rev: self.order_rev,
            visible_start: vis.start,
            visible_end_exclusive: vis.end_exclusive,
            screen_start: scr.start,
            screen_end_exclusive: scr.end_exclusive,
            count: zui_abi.i64_max(0, vis.end_exclusive - vis.start),
        };
    }

    // Issues a monotonically sequenced async request token bound to the current (source_id, source_version, order_rev).
    pub fn begin_async_request(self~) -> AsyncWindowToken {
        let seq = self.next_request_seq;
        self.next_request_seq += 1u64;
        self.latest_request_seq = seq;
        return AsyncWindowToken {
            source_id: self.source_id,
            source_version: self.source_version,
            order_rev: self.order_rev,
            request_seq: seq,
        };
    }

    // Switch to a brand-new logical data source (e.g. opening another JSONL file).
    // Resets scroll, visible rows, selection, focus, transient drafts, and invalidates all old async results & hit handles.
    pub fn switch_source(self~, new_source_id: u64, new_source_version: u64, new_total_count: i64) {
        self.source_id = new_source_id;
        self.source_version = new_source_version;
        self.order_rev += 1u64;
        self.total_count = zui_abi.i64_max(0, new_total_count);
        if !self.vlist.fixed_mode {
            self.vlist.heights.resize(self.total_count);
            self.vlist.heights.reset_measured_deltas();
        }
        self.visible_rows.truncate(0);
        self.deleted_keys.truncate(0);
        self.transient_states.truncate(0);
        self.has_selection = false;
        self.selected_key = 0u64;
        self.has_focus = false;
        self.focused_key = 0u64;
        self.has_synced_once = false;
        self.last_sync_scroll_y = 0.0;
        let _ = self.scroll.cancel_capture();
        self.sync_scroll_content_height();
        let _ = self.scroll.set_scroll_offset(0.0, 0.0);
        let _ = self.scroll.take_dirty();
    }

    // Bump version on the SAME source (e.g. filter/sort/search change).
    // Preserves stable-key selection, focus, expanded, and draft state while rejecting older async results!
    pub fn bump_source_version(self~, new_source_version: u64, new_total_count: i64) {
        if new_source_version > self.source_version {
            self.source_version = new_source_version;
        } else {
            self.source_version += 1u64;
        }
        self.order_rev += 1u64;
        self.total_count = zui_abi.i64_max(0, new_total_count);
        if !self.vlist.fixed_mode {
            self.vlist.heights.resize(self.total_count);
        }
        self.sync_scroll_content_height();
    }

    // --- Stable-Key Selection, Focus, Expanded & Draft State ---

    fn is_deleted_key_internal(self^, key: u64) -> bool {
        let ds = self.deleted_keys.as_slice();
        var i: i64 = 0;
        while i < ds.len() {
            if ds[i] == key { return true; }
            i += 1;
        }
        return false;
    }

    fn find_transient_index(self^, key: u64) -> i64 {
        let ts = self.transient_states.as_slice();
        var i: i64 = 0;
        while i < ts.len() {
            if ts[i].stable_key == key { return i; }
            i += 1;
        }
        return -1;
    }

    fn refresh_visible_row_flags(self~) {
        var i: i64 = 0;
        while i < self.visible_rows.len() {
            let key = self.visible_rows.as_slice()[i].stable_key;
            let sel = self.has_selection && self.selected_key == key;
            let foc = self.has_focus && self.focused_key == key;
            let tidx = self.find_transient_index(key);
            var exp = false;
            var has_d = false;
            var drev = 0u64;
            if tidx >= 0 {
                let st = self.transient_states.as_slice()[tidx]^;
                exp = st.expanded;
                has_d = st.draft_rev != 0u64 || st.draft_text.len() > 0;
                drev = st.draft_rev;
            }
            let vr = self.visible_rows.as_mut_slice();
            vr[i].selected = sel;
            vr[i].focused = foc;
            vr[i].expanded = exp;
            vr[i].has_draft = has_d;
            vr[i].draft_rev = drev;
            i += 1;
        }
    }

    pub fn select_key(self~, key: u64) -> bool {
        if self.is_deleted_key_internal(key) {
            return false;
        }
        self.has_selection = true;
        self.selected_key = key;
        self.refresh_visible_row_flags();
        return true;
    }

    pub fn clear_selection(self~) {
        self.has_selection = false;
        self.selected_key = 0u64;
        self.refresh_visible_row_flags();
    }

    pub fn selected_key_opt(self^) -> Option<u64> {
        if self.has_selection {
            return Option.<u64>.Some(self.selected_key);
        }
        return Option.<u64>.None();
    }

    pub fn is_selected(self^, key: u64) -> bool {
        return self.has_selection && self.selected_key == key;
    }

    pub fn focus_key(self~, key: u64) -> bool {
        if self.is_deleted_key_internal(key) {
            return false;
        }
        self.has_focus = true;
        self.focused_key = key;
        self.refresh_visible_row_flags();
        return true;
    }

    pub fn clear_focus(self~) {
        self.has_focus = false;
        self.focused_key = 0u64;
        self.refresh_visible_row_flags();
    }

    pub fn focused_key_opt(self^) -> Option<u64> {
        if self.has_focus {
            return Option.<u64>.Some(self.focused_key);
        }
        return Option.<u64>.None();
    }

    pub fn is_focused(self^, key: u64) -> bool {
        return self.has_focus && self.focused_key == key;
    }

    fn ensure_transient_slot(self~, key: u64) -> i64 {
        let existing = self.find_transient_index(key);
        if existing >= 0 {
            return existing;
        }
        let idx = self.transient_states.len();
        self.transient_states.push(RowTransientState {
            stable_key: key,
            expanded: false,
            draft_rev: 0u64,
            draft_tag: 0u64,
            draft_text: Vec.new(),
        });
        return idx;
    }

    pub fn set_expanded(self~, key: u64, expanded: bool) -> bool {
        if self.is_deleted_key_internal(key) {
            return false;
        }
        let idx = self.ensure_transient_slot(key);
        self.transient_states.as_mut_slice()[idx].expanded = expanded;
        self.refresh_visible_row_flags();
        return true;
    }

    pub fn is_expanded(self^, key: u64) -> bool {
        let idx = self.find_transient_index(key);
        if idx < 0 { return false; }
        return self.transient_states.as_slice()[idx].expanded;
    }

    pub fn toggle_expanded(self~, key: u64) -> bool {
        let next = !self.is_expanded(key);
        let _ = self.set_expanded(key, next);
        return next;
    }

    pub fn set_draft(self~, key: u64, draft_rev: u64, draft_tag: u64, draft_text: [u8]^) -> bool {
        if self.is_deleted_key_internal(key) {
            return false;
        }
        let idx = self.ensure_transient_slot(key);
        let ts = self.transient_states.as_mut_slice();
        ts[idx].draft_rev = draft_rev;
        ts[idx].draft_tag = draft_tag;
        ts[idx].draft_text = clone_bytes(draft_text);
        self.refresh_visible_row_flags();
        return true;
    }

    pub fn get_draft_rev(self^, key: u64) -> u64 {
        let idx = self.find_transient_index(key);
        if idx < 0 { return 0u64; }
        return self.transient_states.as_slice()[idx].draft_rev;
    }

    pub fn get_draft_tag(self^, key: u64) -> u64 {
        let idx = self.find_transient_index(key);
        if idx < 0 { return 0u64; }
        return self.transient_states.as_slice()[idx].draft_tag;
    }

    pub fn draft_text_eq(self^, key: u64, expected: [u8]^) -> bool {
        let idx = self.find_transient_index(key);
        if idx < 0 { return expected.len() == 0; }
        return bytes_eq(self.transient_states.as_slice()[idx].draft_text.as_slice(), expected);
    }

    pub fn clear_draft(self~, key: u64) {
        let idx = self.find_transient_index(key);
        if idx < 0 { return; }
        let ts = self.transient_states.as_mut_slice();
        ts[idx].draft_rev = 0u64;
        ts[idx].draft_tag = 0u64;
        ts[idx].draft_text.truncate(0);
        self.refresh_visible_row_flags();
    }

    // --- Deletion Safety & Generational Hit Handles ---

    pub fn delete_key(self~, key: u64) {
        if !self.is_deleted_key_internal(key) {
            self.deleted_keys.push(key);
        }
        if self.has_selection && self.selected_key == key {
            self.has_selection = false;
            self.selected_key = 0u64;
        }
        if self.has_focus && self.focused_key == key {
            self.has_focus = false;
            self.focused_key = 0u64;
        }
        // Remove transient state for deleted key.
        let tidx = self.find_transient_index(key);
        if tidx >= 0 {
            let last = self.transient_states.len() - 1;
            if tidx < last {
                var next_ts: Vec<RowTransientState> = Vec.new();
                var i: i64 = 0;
                while i < self.transient_states.len() {
                    if i != tidx {
                        let st = self.transient_states.as_slice()[i]^;
                        next_ts.push(RowTransientState {
                            stable_key: st.stable_key,
                            expanded: st.expanded,
                            draft_rev: st.draft_rev,
                            draft_tag: st.draft_tag,
                            draft_text: clone_bytes(st.draft_text.as_slice()),
                        });
                    }
                    i += 1;
                }
                self.transient_states = next_ts;
            } else {
                let _ = self.transient_states.pop();
            }
        }
        // Immediately purge deleted row from visible_rows so stale hit/focus handles fail instantly!
        var next_vis: Vec<VisibleRowItem> = Vec.new();
        let vs = self.visible_rows.as_slice();
        var j: i64 = 0;
        while j < vs.len() {
            if vs[j].stable_key != key {
                next_vis.push(vs[j]);
            }
            j += 1;
        }
        self.visible_rows = next_vis;
        self.order_rev += 1u64;
    }

    pub fn is_deleted(self^, key: u64) -> bool {
        return self.is_deleted_key_internal(key);
    }

    pub fn find_visible_row_by_key(self^, key: u64) -> i64 {
        let vs = self.visible_rows.as_slice();
        var i: i64 = 0;
        while i < vs.len() {
            if vs[i].stable_key == key {
                return i;
            }
            i += 1;
        }
        return -1;
    }

    pub fn hit_test_row(self^, pos: zui_abi.PointF) -> Option<RowHitHandle> {
        if !self.scroll.viewport_rect.contains(pos) {
            return Option.<RowHitHandle>.None();
        }
        if !self.scroll.hit_test_scrollbar(pos).eq(ScrollHoverPart.None) {
            return Option.<RowHitHandle>.None();
        }
        let content_y = self.scroll.viewport_to_content_y(pos.y);
        let vs = self.visible_rows.as_slice();
        var i: i64 = 0;
        while i < vs.len() {
            let item = vs[i];
            if content_y >= item.content_y && content_y < item.content_y + item.height {
                return Option.<RowHitHandle>.Some(RowHitHandle {
                    source_id: self.source_id,
                    source_version: self.source_version,
                    stable_key: item.stable_key,
                    row_index: item.row_index,
                    hit_gen: item.hit_gen,
                });
            }
            i += 1;
        }
        return Option.<RowHitHandle>.None();
    }

    pub fn validate_hit_handle(self^, handle: RowHitHandle) -> HitHandleStatus {
        if handle.source_id != self.source_id {
            return HitHandleStatus.InvalidStaleSource;
        }
        if self.is_deleted_key_internal(handle.stable_key) {
            return HitHandleStatus.InvalidDeleted;
        }
        if handle.source_version != self.source_version {
            return HitHandleStatus.InvalidStaleVersion;
        }
        let vidx = self.find_visible_row_by_key(handle.stable_key);
        if vidx < 0 {
            return HitHandleStatus.InvalidStaleHandle;
        }
        let live = self.visible_rows.as_slice()[vidx];
        if live.hit_gen != handle.hit_gen {
            return HitHandleStatus.InvalidStaleHandle;
        }
        return HitHandleStatus.Valid;
    }

    // Validates `handle` against deletion, source switch, version bump, and handle generation.
    // Only selects + focuses the target key when strictly valid; stale handles NEVER activate another row!
    pub fn activate_hit_handle(self~, handle: RowHitHandle) -> HitHandleStatus {
        let status = self.validate_hit_handle(handle);
        if !status.is_valid() {
            return status;
        }
        let _ = self.select_key(handle.stable_key);
        let _ = self.focus_key(handle.stable_key);
        return HitHandleStatus.Valid;
    }

    // --- Incremental Window Materialization & ViewportDiff ---

    fn reconcile_window_internal(
        self~,
        order_rev: u64,
        window_start: i64,
        window_keys: [u64]^,
    ) -> WindowApplyResult {
        self.order_rev = order_rev;
        self.sync_scroll_content_height();

        let sy = self.scroll.scroll_y();
        let cur_w = self.scroll.viewport_width();
        let width_changed = self.has_synced_once && zui_abi.f64_abs(cur_w - self.last_viewport_width) > 0.01;
        let scroll_delta_y = if self.has_synced_once { sy - self.last_sync_scroll_y } else { 0.0 };

        var diff = ViewportDiff.empty(self.source_id, self.source_version, cur_w);
        diff.width_changed = width_changed;
        diff.scroll_delta_y = scroll_delta_y;

        let old_len = self.visible_rows.len();
        var old_matched: Vec<u8> = Vec.new();
        let _ = old_matched.reserve(old_len);
        var oi: i64 = 0;
        while oi < old_len {
            old_matched.push(0u8);
            oi += 1;
        }

        var next_visible: Vec<VisibleRowItem> = Vec.new();
        let _ = next_visible.reserve(window_keys.len());

        var i: i64 = 0;
        while i < window_keys.len() {
            let row_idx = window_start + i;
            let key = window_keys[i];
            if row_idx >= 0 && row_idx < self.total_count && !self.is_deleted_key_internal(key) {
                let cy = self.vlist.row_offset_for(row_idx, self.total_count);
                let rh = self.vlist.row_height_for(row_idx, self.total_count);
                let vy = self.scroll.content_to_viewport_y(cy);

                // Search old visible window (O(W) where W is bounded ~20..40 rows).
                var prev_idx: i64 = -1;
                var k: i64 = 0;
                while k < old_len {
                    if old_matched.as_slice()[k] == 0u8 && self.visible_rows.as_slice()[k].stable_key == key {
                        prev_idx = k;
                        break;
                    }
                    k += 1;
                }

                var hgen = 0u64;
                if prev_idx >= 0 {
                    old_matched.as_mut_slice()[prev_idx] = 1u8;
                    let old_item = self.visible_rows.as_slice()[prev_idx];
                    hgen = old_item.hit_gen;
                    let h_changed = zui_abi.f64_abs(rh - old_item.height) > 0.01;
                    let reshape = width_changed || h_changed;
                    diff.stayed.push(DiffStayedRow {
                        stable_key: key,
                        old_row_index: old_item.row_index,
                        new_row_index: row_idx,
                        old_viewport_y: old_item.viewport_y,
                        new_viewport_y: vy,
                        delta_y: vy - old_item.viewport_y,
                        height: rh,
                        height_changed: h_changed,
                        width_changed: width_changed,
                        needs_reshape: reshape,
                    });
                } else {
                    hgen = self.alloc_hit_gen();
                    diff.entered.push(DiffEnteredRow {
                        stable_key: key,
                        row_index: row_idx,
                        content_y: cy,
                        viewport_y: vy,
                        height: rh,
                    });
                }

                let sel = self.has_selection && self.selected_key == key;
                let foc = self.has_focus && self.focused_key == key;
                let tidx = self.find_transient_index(key);
                var exp = false;
                var has_d = false;
                var drev = 0u64;
                if tidx >= 0 {
                    let st = self.transient_states.as_slice()[tidx]^;
                    exp = st.expanded;
                    has_d = st.draft_rev != 0u64 || st.draft_text.len() > 0;
                    drev = st.draft_rev;
                }

                next_visible.push(VisibleRowItem {
                    row_index: row_idx,
                    stable_key: key,
                    hit_gen: hgen,
                    content_y: cy,
                    viewport_y: vy,
                    height: rh,
                    selected: sel,
                    focused: foc,
                    expanded: exp,
                    has_draft: has_d,
                    draft_rev: drev,
                });
            }
            i += 1;
        }

        // Any unmatched old visible row exited the viewport.
        oi = 0;
        while oi < old_len {
            if old_matched.as_slice()[oi] == 0u8 {
                let old_item = self.visible_rows.as_slice()[oi];
                diff.exited.push(DiffExitedRow {
                    stable_key: old_item.stable_key,
                    old_row_index: old_item.row_index,
                });
            }
            oi += 1;
        }

        self.total_entered_rows += u64(diff.entered.len());
        self.total_stayed_rows += u64(diff.stayed.len());
        self.total_exited_rows += u64(diff.exited.len());

        self.visible_rows = next_visible;
        self.last_viewport_width = cur_w;
        self.last_sync_scroll_y = sy;
        self.has_synced_once = true;

        return WindowApplyResult {
            status: ApplyStatus.Applied,
            materialized_count: self.visible_rows.len(),
            diff: diff,
        };
    }

    // Apply ONLY the visible window's keys `[window_start, window_start + window_keys.len())`.
    // Rejects stale source_id or source_version so old async results NEVER overwrite the active source!
    pub fn apply_window_keys(
        self~,
        source_id: u64,
        source_version: u64,
        order_rev: u64,
        window_start: i64,
        window_keys: [u64]^,
    ) -> WindowApplyResult {
        if source_id != self.source_id {
            self.rejected_stale_source_count += 1u64;
            return WindowApplyResult {
                status: ApplyStatus.RejectedStaleSource,
                materialized_count: self.visible_rows.len(),
                diff: ViewportDiff.empty(self.source_id, self.source_version, self.scroll.viewport_width()),
            };
        }
        if source_version != self.source_version {
            self.rejected_stale_version_count += 1u64;
            return WindowApplyResult {
                status: ApplyStatus.RejectedStaleVersion,
                materialized_count: self.visible_rows.len(),
                diff: ViewportDiff.empty(self.source_id, self.source_version, self.scroll.viewport_width()),
            };
        }
        if order_rev < self.order_rev {
            self.rejected_stale_version_count += 1u64;
            return WindowApplyResult {
                status: ApplyStatus.RejectedStaleVersion,
                materialized_count: self.visible_rows.len(),
                diff: ViewportDiff.empty(self.source_id, self.source_version, self.scroll.viewport_width()),
            };
        }
        return self.reconcile_window_internal(order_rev, window_start, window_keys);
    }

    // Apply a token-guarded async window/filter response (latest-wins + source/version checked).
    pub fn apply_async_window(
        self~,
        token: AsyncWindowToken,
        new_total_count: i64,
        window_start: i64,
        window_keys: [u64]^,
    ) -> WindowApplyResult {
        if token.source_id != self.source_id {
            self.rejected_stale_source_count += 1u64;
            return WindowApplyResult {
                status: ApplyStatus.RejectedStaleSource,
                materialized_count: self.visible_rows.len(),
                diff: ViewportDiff.empty(self.source_id, self.source_version, self.scroll.viewport_width()),
            };
        }
        if token.source_version != self.source_version {
            self.rejected_stale_version_count += 1u64;
            return WindowApplyResult {
                status: ApplyStatus.RejectedStaleVersion,
                materialized_count: self.visible_rows.len(),
                diff: ViewportDiff.empty(self.source_id, self.source_version, self.scroll.viewport_width()),
            };
        }
        if token.request_seq < self.latest_request_seq {
            self.rejected_stale_request_count += 1u64;
            return WindowApplyResult {
                status: ApplyStatus.RejectedStaleRequest,
                materialized_count: self.visible_rows.len(),
                diff: ViewportDiff.empty(self.source_id, self.source_version, self.scroll.viewport_width()),
            };
        }
        self.total_count = zui_abi.i64_max(0, new_total_count);
        if !self.vlist.fixed_mode && self.vlist.heights.len() != self.total_count {
            self.vlist.heights.resize(self.total_count);
        }
        return self.reconcile_window_internal(token.order_rev, window_start, window_keys);
    }

    // Convenience path for in-memory / filtered key arrays: delegates alignment to `zui_data.VirtualList.sync_viewport`
    // and materializes ONLY the visible + overscan slice into `visible_rows` + `ViewportDiff`.
    pub fn sync_all_keys(
        self~,
        source_id: u64,
        source_version: u64,
        order_rev: u64,
        all_keys: [u64]^,
    ) -> WindowApplyResult {
        if source_id != self.source_id {
            self.rejected_stale_source_count += 1u64;
            return WindowApplyResult {
                status: ApplyStatus.RejectedStaleSource,
                materialized_count: self.visible_rows.len(),
                diff: ViewportDiff.empty(self.source_id, self.source_version, self.scroll.viewport_width()),
            };
        }
        if source_version != self.source_version {
            self.rejected_stale_version_count += 1u64;
            return WindowApplyResult {
                status: ApplyStatus.RejectedStaleVersion,
                materialized_count: self.visible_rows.len(),
                diff: ViewportDiff.empty(self.source_id, self.source_version, self.scroll.viewport_width()),
            };
        }
        if order_rev < self.order_rev {
            self.rejected_stale_version_count += 1u64;
            return WindowApplyResult {
                status: ApplyStatus.RejectedStaleVersion,
                materialized_count: self.visible_rows.len(),
                diff: ViewportDiff.empty(self.source_id, self.source_version, self.scroll.viewport_width()),
            };
        }

        self.total_count = all_keys.len();
        if !self.vlist.fixed_mode && self.vlist.heights.len() != self.total_count {
            self.vlist.heights.resize(self.total_count);
        }
        self.sync_scroll_content_height();

        // Keep underlying `zui_data.VirtualList` synchronized for full-list datasets.
        var inst_keys: Vec<zui_abi.InstanceKey> = Vec.new();
        let _ = inst_keys.reserve(all_keys.len());
        var i: i64 = 0;
        while i < all_keys.len() {
            let item = zui_abi.ItemKey.new(self.source_id, self.source_version, all_keys[i], 1u64);
            inst_keys.push(zui_abi.InstanceKey.new(self.list_slot, self.source_version, item, 0u32));
            i += 1;
        }
        let stats = self.vlist.sync_viewport(
            self.scroll.scroll_y(),
            self.scroll.viewport_height(),
            order_rev,
            inst_keys.as_slice(),
        );

        let vis_start = zui_abi.i64_clamp(stats.visible_start, 0, all_keys.len());
        let vis_end = zui_abi.i64_clamp(stats.visible_end_exclusive, vis_start, all_keys.len());
        var win_keys: Vec<u64> = Vec.new();
        let _ = win_keys.reserve(vis_end - vis_start);
        var j = vis_start;
        while j < vis_end {
            win_keys.push(all_keys[j]);
            j += 1;
        }
        return self.reconcile_window_internal(order_rev, vis_start, win_keys.as_slice());
    }

    // --- Scroll & Pointer Event Routing ---

    pub fn on_wheel_delta(self~, delta_x: f64, delta_y: f64) -> ScrollStepResult {
        return self.scroll.on_wheel_delta(delta_x, delta_y);
    }

    pub fn on_wheel_event(self~, ev: zui_abi.WheelEvent) -> ScrollStepResult {
        return self.scroll.on_wheel_event(ev);
    }

    pub fn on_pointer_event(self~, ev: zui_abi.PointerEvent) -> ListPointerResult {
        let sc_res = self.scroll.on_pointer_event(ev);
        if sc_res.consumed {
            return ListPointerResult {
                consumed: true,
                scroll_result: sc_res,
                hit_row: Option.<RowHitHandle>.None(),
                activated_key: Option.<u64>.None(),
            };
        }
        let is_down = ev.phase match {
            zui_abi.PointerPhase.Down => true,
            _ => false,
        };
        if !is_down {
            return ListPointerResult {
                consumed: false,
                scroll_result: sc_res,
                hit_row: Option.<RowHitHandle>.None(),
                activated_key: Option.<u64>.None(),
            };
        }
        let hit = self.hit_test_row(ev.pos);
        return hit match {
            Option.Some(handle) => {
                let st = self.activate_hit_handle(handle);
                if st.is_valid() {
                    return ListPointerResult {
                        consumed: true,
                        scroll_result: sc_res,
                        hit_row: Option.<RowHitHandle>.Some(handle),
                        activated_key: Option.<u64>.Some(handle.stable_key),
                    };
                }
                return ListPointerResult {
                    consumed: false,
                    scroll_result: sc_res,
                    hit_row: Option.<RowHitHandle>.None(),
                    activated_key: Option.<u64>.None(),
                };
            },
            Option.None() => ListPointerResult {
                consumed: false,
                scroll_result: sc_res,
                hit_row: Option.<RowHitHandle>.None(),
                activated_key: Option.<u64>.None(),
            },
        };
    }
}
