// ZUI Independent 2D Timeline & 3D/Game Engine HUD + World-Panel Integration
// (v0.6.2 Goal §3 & Design §3.3, §6.1–6.3).
//
// Zero dependency on `zui_core` or `zui_controls`!
// Canonical package root: all public types and functions are exported directly from `zui_timeline`
// (see docs/contracts.md ZIL-MOD-DEDUP).

import std.string;
import zui_abi;
import zui_2d;
import zui_gfx;
import zui_data;

pub fn timeline_version() -> u32 {
    return 602u32;
}

// ============================================================================
// 1. INDEPENDENT 2D TIMELINE (`TimelineView`) — Goal §3 & Design §3.3
//    Consumes `zui_2d.DrawList` directly with coarse culling & batch rect append
//    (ZERO per-span widget nodes!).
// ============================================================================

pub struct TimelineItem {
    pub item_key: zui_abi.ItemKey,
    pub step_index: i64,
    pub track: i32,
    pub start_us: i64,
    pub end_us: i64,
    pub color: zui_abi.LinearRgba,
    pub is_diff: bool,
    pub is_error: bool,
}

impl TimelineItem {
    pub fn new(
        item_key: zui_abi.ItemKey,
        step_index: i64,
        track: i32,
        start_us: i64,
        end_us: i64,
        color: zui_abi.LinearRgba,
        is_diff: bool,
        is_error: bool,
    ) -> TimelineItem {
        let clamped_end = zui_abi.i64_max(start_us + 1, end_us);
        return TimelineItem {
            item_key: item_key,
            step_index: step_index,
            track: if track >= 0 { track } else { 0 },
            start_us: start_us,
            end_us: clamped_end,
            color: color,
            is_diff: is_diff,
            is_error: is_error,
        };
    }

    pub fn duration_us(self^) -> i64 {
        return zui_abi.i64_max(1, self.end_us - self.start_us);
    }
}

pub enum TimelineKeyNav {
    NextItem,
    PrevItem,
    NextDiff,
    PrevDiff,
    ZoomIn,
    ZoomOut,
    PanLeft,
    PanRight,
}

pub struct TimelineRenderStats {
    pub total_items: i64,
    pub culled_items: i64,
    pub drawn_items: i64,
    pub track_count: i32,
    pub rect_batch_size: i64,
    pub visible_start_us: i64,
    pub visible_end_us: i64,
}

impl TimelineRenderStats {
    pub fn zero() -> TimelineRenderStats {
        return TimelineRenderStats {
            total_items: 0,
            culled_items: 0,
            drawn_items: 0,
            track_count: 0,
            rect_batch_size: 0,
            visible_start_us: 0,
            visible_end_us: 0,
        };
    }
}

// On-demand semantic summary built lazily for ONLY the currently focused span
// (avoids allocating persistent accessibility nodes for thousands of timeline spans).
pub struct TimelineSemanticSummary {
    pub has_focus: bool,
    pub item_key: zui_abi.ItemKey,
    pub step_index: i64,
    pub track: i32,
    pub start_us: i64,
    pub end_us: i64,
    pub is_diff: bool,
    pub is_error: bool,
    pub label: string.String,
}

struct IndexRange {
    start: i64,
    end_exclusive: i64,
}

fn push_ascii_bytes(buf: Vec<u8>~, src: [u8]^) {
    var i: i64 = 0;
    while i < src.len() {
        buf.push(src[i]);
        i += 1;
    }
}

fn push_i64_text(buf: Vec<u8>~, val: i64) {
    if val == 0 {
        buf.push(48u8);
        return;
    }
    var n = val;
    if n < 0 {
        buf.push(45u8);
        n = -n;
    }
    var digits: Vec<u8> = Vec.new();
    while n > 0 {
        digits.push(48u8 + u8(n % 10));
        n = n / 10;
    }
    var k = digits.len();
    let ds = digits.as_slice();
    while k > 0 {
        k -= 1;
        buf.push(ds[k]);
    }
}

fn category_span_color(cat: zui_data.EventCategory, is_diff: bool, is_error: bool) -> zui_abi.LinearRgba {
    if is_error {
        return zui_abi.LinearRgba.from_straight(0.90f32, 0.22f32, 0.24f32, 0.96f32);
    }
    if is_diff {
        return zui_abi.LinearRgba.from_straight(0.95f32, 0.65f32, 0.12f32, 0.96f32);
    }
    return cat match {
        zui_data.EventCategory.Input => zui_abi.LinearRgba.from_straight(0.24f32, 0.64f32, 0.95f32, 0.92f32),
        zui_data.EventCategory.Layout => zui_abi.LinearRgba.from_straight(0.32f32, 0.78f32, 0.56f32, 0.92f32),
        zui_data.EventCategory.Render => zui_abi.LinearRgba.from_straight(0.62f32, 0.44f32, 0.94f32, 0.92f32),
        zui_data.EventCategory.Network => zui_abi.LinearRgba.from_straight(0.20f32, 0.76f32, 0.80f32, 0.92f32),
        zui_data.EventCategory.Audio => zui_abi.LinearRgba.from_straight(0.86f32, 0.46f32, 0.72f32, 0.92f32),
        zui_data.EventCategory.State => zui_abi.LinearRgba.from_straight(0.54f32, 0.64f32, 0.76f32, 0.92f32),
    };
}

pub struct TimelineTick {
    pub x: f64,
    pub time_us: i64,
}

pub struct TimelineView {
    pub viewport: zui_abi.RectF,
    pub ruler_h: f64,
    pub ruler_height: f64,
    pub left_gutter_w: f64,
    pub right_pad: f64,
    pub bottom_pad: f64,
    pub track_h: f64,
    pub track_gap: f64,
    pub track_count: i32,
    pub view_start_us: f64,
    pub px_per_us: f64,
    pub min_px_per_us: f64,
    pub max_px_per_us: f64,
    pub playhead_us: f64,
    pub items: Vec<TimelineItem>,
    pub max_duration_us: i64,
    pub items_sorted_by_start: bool,
    pub selected_index: i64,
    pub focused_index: i64,
    pub hovered_index: i64,
    pub last_stats: TimelineRenderStats,
}

impl TimelineView {
    pub fn new(viewport: zui_abi.RectF, track_count: i32) -> TimelineView {
        let tc = if track_count > 0 { track_count } else { 6 };
        return TimelineView {
            viewport: viewport,
            ruler_h: 24.0,
            ruler_height: 24.0,
            left_gutter_w: 56.0,
            right_pad: 8.0,
            bottom_pad: 8.0,
            track_h: 24.0,
            track_gap: 4.0,
            track_count: tc,
            view_start_us: 0.0,
            px_per_us: 0.002,
            min_px_per_us: 0.00001,
            max_px_per_us: 2.0,
            playhead_us: 0.0,
            items: Vec.new(),
            max_duration_us: 1,
            items_sorted_by_start: true,
            selected_index: -1,
            focused_index: -1,
            hovered_index: -1,
            last_stats: TimelineRenderStats.zero(),
        };
    }

    pub fn from_replay_document(doc: zui_data.ReplayDocument^, viewport: zui_abi.RectF) -> TimelineView {
        var view = TimelineView.new(viewport, 6);
        let n = doc.events.len();
        let _ = view.items.reserve(n);
        var i: i64 = 0;
        while i < n {
            let ev = doc.events.at(i);
            let is_err = ev.severity.is_failed();
            let dur: i64 = if ev.has_diff { 14000 } else if is_err { 15500 } else { 11000 };
            let col = category_span_color(ev.category, ev.has_diff, is_err);
            let item = TimelineItem.new(
                ev.item_key,
                ev.step_index,
                i32(ev.category.code()),
                ev.timestamp_us,
                ev.timestamp_us + dur,
                col,
                ev.has_diff,
                is_err,
            );
            view.push_item(item);
            i += 1;
        }
        if n > 0 {
            view.focused_index = 0;
            view.selected_index = 0;
            view.playhead_us = f64(view.items.as_slice()[0].start_us);
            // Default zoom shows ~400ms across the track content area so dense 500-1000 span timelines cull aggressively.
            let span_us = 400000.0;
            let w = zui_abi.f64_max(100.0, view.content_width());
            view.px_per_us = zui_abi.f64_clamp(w / span_us, view.min_px_per_us, view.max_px_per_us);
            view.view_start_us = f64(view.items.as_slice()[0].start_us);
        }
        return view;
    }

    pub fn push_item(self~, item: TimelineItem) {
        let n = self.items.len();
        if n > 0 {
            let prev_start = self.items.as_slice()[n - 1].start_us;
            if item.start_us < prev_start {
                self.items_sorted_by_start = false;
            }
        }
        let dur = item.duration_us();
        if dur > self.max_duration_us {
            self.max_duration_us = dur;
        }
        if item.track >= self.track_count {
            self.track_count = item.track + 1;
        }
        self.items.push(item);
    }

    pub fn item_count(self^) -> i64 {
        return self.items.len();
    }

    fn eff_ruler_h(self^) -> f64 {
        if self.ruler_height != 24.0 {
            return zui_abi.f64_max(0.0, self.ruler_height);
        }
        return zui_abi.f64_max(0.0, self.ruler_h);
    }

    pub fn content_left(self^) -> f64 {
        let gutter = zui_abi.f64_min(zui_abi.f64_max(0.0, self.left_gutter_w), zui_abi.f64_max(0.0, self.viewport.w * 0.35));
        return self.viewport.x + gutter;
    }

    pub fn content_right(self^) -> f64 {
        let rpad = zui_abi.f64_max(0.0, self.right_pad);
        return zui_abi.f64_max(self.content_left() + 1.0, self.viewport.right() - rpad);
    }

    pub fn content_width(self^) -> f64 {
        return zui_abi.f64_max(1.0, self.content_right() - self.content_left());
    }

    pub fn effective_track_gap(self^) -> f64 {
        let tc = zui_abi.i64_max(1, i64(self.track_count));
        let rh = self.eff_ruler_h();
        let top_pad = 4.0;
        let bpad = zui_abi.f64_max(4.0, self.bottom_pad);
        let avail = zui_abi.f64_max(0.0, self.viewport.h - rh - top_pad - bpad);
        let max_gap = zui_abi.f64_max(1.0, (avail / f64(tc)) * 0.22);
        return zui_abi.f64_min(self.track_gap, max_gap);
    }

    pub fn effective_track_h(self^) -> f64 {
        let tc = zui_abi.i64_max(1, i64(self.track_count));
        let rh = self.eff_ruler_h();
        let top_pad = 4.0;
        let bpad = zui_abi.f64_max(4.0, self.bottom_pad);
        let avail = zui_abi.f64_max(0.0, self.viewport.h - rh - top_pad - bpad);
        let gap = self.effective_track_gap();
        let total_gaps = f64(tc - 1) * gap;
        let max_h = zui_abi.f64_max(2.0, (avail - total_gaps) / f64(tc));
        return zui_abi.f64_min(self.track_h, max_h);
    }

    pub fn time_to_x(self^, time_us: f64) -> f64 {
        return self.content_left() + (time_us - self.view_start_us) * self.px_per_us;
    }

    pub fn x_to_time(self^, x: f64) -> f64 {
        return self.view_start_us + (x - self.content_left()) / self.px_per_us;
    }

    pub fn track_y(self^, track: i32) -> f64 {
        let rh = self.eff_ruler_h();
        let top_pad = 4.0;
        let th = self.effective_track_h();
        let tg = self.effective_track_gap();
        return self.viewport.y + rh + top_pad + f64(track) * (th + tg);
    }

    // Logical position inside the left gutter for rendering crisp FreeType track lane labels.
    pub fn track_label_pos(self^, track: i64) -> zui_abi.PointF {
        let clamped_t = zui_abi.i64_clamp(track, 0, zui_abi.i64_max(0, i64(self.track_count) - 1));
        let ty = self.track_y(i32(clamped_t));
        let th = self.effective_track_h();
        let ly = ty + zui_abi.f64_max(0.0, (th - 13.0) * 0.5);
        return zui_abi.PointF.new(self.viewport.x + 8.0, ly);
    }

    // Compute monotonically increasing, nice-step ruler ticks within the visible time span.
    pub fn compute_ruler_ticks(self^, max_ticks: i64) -> Vec<TimelineTick> {
        var ticks: Vec<TimelineTick> = Vec.new();
        if self.viewport.is_empty() || self.px_per_us <= 0.0 {
            return ticks;
        }
        let vis_s = self.visible_time_start();
        let vis_e = self.visible_time_end();
        let span = vis_e - vis_s;
        if span <= 0.0 {
            return ticks;
        }

        let target = zui_abi.i64_clamp(max_ticks, 2, 32);
        let raw_step = span / f64(zui_abi.i64_max(1, target - 1));

        // Choose smallest 1-2-5 nice step >= raw_step (in microseconds).
        var step_us: i64 = 1;
        if raw_step <= 1.0 {
            step_us = 1;
        } else {
            var mag: i64 = 1;
            var found = false;
            var iter: i64 = 0;
            while iter < 14 && !found {
                let c1 = mag;
                let c2 = mag * 2;
                let c5 = mag * 5;
                if f64(c1) >= raw_step {
                    step_us = c1;
                    found = true;
                } else if f64(c2) >= raw_step {
                    step_us = c2;
                    found = true;
                } else if f64(c5) >= raw_step {
                    step_us = c5;
                    found = true;
                } else {
                    mag = mag * 10;
                }
                iter += 1;
            }
            if !found {
                step_us = zui_abi.i64_max(1, i64(zui_abi.f64_ceil(raw_step)));
            }
        }

        let cl = self.content_left();
        let cr = self.content_right();
        let first_k = i64(zui_abi.f64_ceil(vis_s / f64(step_us)));
        var t_us = first_k * step_us;
        while f64(t_us) <= vis_e + 0.001 && ticks.len() < target {
            let tx = self.time_to_x(f64(t_us));
            if tx >= cl - 0.5 && tx <= cr + 0.5 {
                ticks.push(TimelineTick {
                    x: zui_abi.f64_clamp(tx, cl, cr),
                    time_us: t_us,
                });
            }
            t_us += step_us;
        }

        // Fallback: if rounding produced fewer than 2 ticks, emit start & end ticks cleanly.
        if ticks.len() == 0 {
            ticks.push(TimelineTick { x: cl, time_us: i64(zui_abi.f64_floor(vis_s)) });
            ticks.push(TimelineTick { x: cr, time_us: i64(zui_abi.f64_ceil(vis_e)) });
        }
        return ticks;
    }

    pub fn visible_time_start(self^) -> f64 {
        return self.view_start_us;
    }

    pub fn visible_time_end(self^) -> f64 {
        return self.view_start_us + self.content_width() / self.px_per_us;
    }

    // Smooth anchor-preserving zoom around `pointer_x`:
    // `x_to_time(pointer_x)` before zoom == `x_to_time(pointer_x)` after zoom!
    pub fn zoom_at_x(self~, factor: f64, pointer_x: f64) {
        if factor <= 0.0 {
            return;
        }
        let anchor_time = self.x_to_time(pointer_x);
        let next_scale = zui_abi.f64_clamp(self.px_per_us * factor, self.min_px_per_us, self.max_px_per_us);
        self.px_per_us = next_scale;
        self.view_start_us = anchor_time - (pointer_x - self.content_left()) / self.px_per_us;
    }

    // Pan horizontally by logical pixels (`delta_x_px > 0` drags content right -> earlier start time).
    pub fn pan_px(self~, delta_x_px: f64) {
        self.view_start_us = self.view_start_us - delta_x_px / self.px_per_us;
    }

    pub fn pan_us(self~, delta_us: f64) {
        self.view_start_us = self.view_start_us + delta_us;
    }

    pub fn set_playhead(self~, time_us: f64) {
        self.playhead_us = time_us;
    }

    pub fn center_on_time(self~, time_us: f64) {
        let half_span = (self.content_width() * 0.5) / self.px_per_us;
        self.view_start_us = time_us - half_span;
    }

    // Logical screen rectangle for item at `idx` (clamped minimum width 2.0px so micro-spans remain pickable).
    pub fn item_rect_at(self^, idx: i64) -> zui_abi.RectF {
        if idx < 0 || idx >= self.items.len() {
            return zui_abi.RectF.zero();
        }
        let it = self.items.as_slice()[idx];
        let x0 = self.time_to_x(f64(it.start_us));
        let x1 = self.time_to_x(f64(it.end_us));
        let w = zui_abi.f64_max(2.0, x1 - x0);
        let y0 = self.track_y(it.track);
        let th = self.effective_track_h();
        return zui_abi.RectF.new(x0, y0, w, th);
    }

    // O(log N) coarse visible index range when items are sorted by start_us; O(N) fallback otherwise.
    fn coarse_visible_bounds(self^) -> IndexRange {
        let n = self.items.len();
        if n <= 0 || self.viewport.is_empty() {
            return IndexRange { start: 0, end_exclusive: 0 };
        }
        if !self.items_sorted_by_start {
            return IndexRange { start: 0, end_exclusive: n };
        }

        let vis_start = self.visible_time_start();
        let vis_end = self.visible_time_end();
        let min_start_f = vis_start - f64(self.max_duration_us) - (2.0 / self.px_per_us);
        let max_start_f = vis_end + (2.0 / self.px_per_us);

        let arr = self.items.as_slice();
        // Lower bound: first index with f64(start_us) >= min_start_f
        var lo: i64 = 0;
        var hi: i64 = n;
        while lo < hi {
            let mid = lo + (hi - lo) / 2;
            if f64(arr[mid].start_us) < min_start_f {
                lo = mid + 1;
            } else {
                hi = mid;
            }
        }
        let first_cand = lo;

        // Upper bound: first index with f64(start_us) > max_start_f
        lo = first_cand;
        hi = n;
        while lo < hi {
            let mid = lo + (hi - lo) / 2;
            if f64(arr[mid].start_us) <= max_start_f {
                lo = mid + 1;
            } else {
                hi = mid;
            }
        }
        return IndexRange { start: first_cand, end_exclusive: lo };
    }

    pub fn pick_index_at(self^, x: f64, y: f64) -> i64 {
        let pt = zui_abi.PointF.new(x, y);
        if !self.viewport.contains(pt) {
            return -1;
        }
        if x < self.content_left() || x > self.content_right() {
            return -1;
        }
        let rh = self.eff_ruler_h();
        let top_pad = 4.0;
        let rel_y = y - (self.viewport.y + rh + top_pad);
        if rel_y < 0.0 {
            return -1;
        }
        let th = self.effective_track_h();
        let tg = self.effective_track_gap();
        let stride = th + tg;
        if stride <= 0.0 {
            return -1;
        }
        let track = i32(zui_abi.f64_floor(rel_y / stride));
        if track < 0 || track >= self.track_count {
            return -1;
        }
        let in_lane_y = rel_y - f64(track) * stride;
        if in_lane_y > th {
            return -1;
        }

        let range = self.coarse_visible_bounds();
        let arr = self.items.as_slice();
        var i = range.end_exclusive;
        while i > range.start {
            i -= 1;
            if arr[i].track == track {
                let r = self.item_rect_at(i);
                if r.contains(pt) {
                    return i;
                }
            }
        }
        return -1;
    }

    // Hit-pick by logical pointer coordinates `(x, y) -> Option<ItemKey>`.
    pub fn pick_at(self^, x: f64, y: f64) -> Option<zui_abi.ItemKey> {
        let idx = self.pick_index_at(x, y);
        if idx < 0 {
            return Option.<zui_abi.ItemKey>.None();
        }
        return Option.<zui_abi.ItemKey>.Some(self.items.as_slice()[idx].item_key);
    }

    pub fn select_at(self~, x: f64, y: f64) -> Option<zui_abi.ItemKey> {
        let idx = self.pick_index_at(x, y);
        if idx < 0 {
            return Option.<zui_abi.ItemKey>.None();
        }
        self.selected_index = idx;
        self.focused_index = idx;
        self.playhead_us = f64(self.items.as_slice()[idx].start_us);
        return Option.<zui_abi.ItemKey>.Some(self.items.as_slice()[idx].item_key);
    }

    fn focus_item_index(self~, idx: i64) -> Option<zui_abi.ItemKey> {
        if idx < 0 || idx >= self.items.len() {
            return Option.<zui_abi.ItemKey>.None();
        }
        self.focused_index = idx;
        self.selected_index = idx;
        let it = self.items.as_slice()[idx];
        self.playhead_us = f64(it.start_us);
        let vis_s = self.visible_time_start();
        let vis_e = self.visible_time_end();
        if f64(it.end_us) < vis_s || f64(it.start_us) > vis_e {
            self.center_on_time(f64(it.start_us));
        }
        return Option.<zui_abi.ItemKey>.Some(it.item_key);
    }

    // Keyboard navigation (`NextItem`, `PrevItem`, `NextDiff`, `PrevDiff`, `ZoomIn`, `ZoomOut`, `PanLeft`, `PanRight`).
    pub fn handle_key_nav(self~, nav: TimelineKeyNav) -> Option<zui_abi.ItemKey> {
        let n = self.items.len();
        return nav match {
            TimelineKeyNav.NextItem => {
                if n <= 0 { return Option.<zui_abi.ItemKey>.None(); }
                let next = zui_abi.i64_clamp(self.focused_index + 1, 0, n - 1);
                return self.focus_item_index(next);
            },
            TimelineKeyNav.PrevItem => {
                if n <= 0 { return Option.<zui_abi.ItemKey>.None(); }
                let prev = if self.focused_index <= 0 { 0 } else { self.focused_index - 1 };
                return self.focus_item_index(prev);
            },
            TimelineKeyNav.NextDiff => {
                if n <= 0 { return Option.<zui_abi.ItemKey>.None(); }
                let arr = self.items.as_slice();
                var i = zui_abi.i64_max(0, self.focused_index + 1);
                while i < n {
                    if arr[i].is_diff {
                        return self.focus_item_index(i);
                    }
                    i += 1;
                }
                return Option.<zui_abi.ItemKey>.None();
            },
            TimelineKeyNav.PrevDiff => {
                if n <= 0 { return Option.<zui_abi.ItemKey>.None(); }
                let arr = self.items.as_slice();
                var i = if self.focused_index < 0 { n - 1 } else { self.focused_index - 1 };
                while i >= 0 {
                    if arr[i].is_diff {
                        return self.focus_item_index(i);
                    }
                    i -= 1;
                }
                return Option.<zui_abi.ItemKey>.None();
            },
            TimelineKeyNav.ZoomIn => {
                self.zoom_at_x(1.5, self.content_left() + self.content_width() * 0.5);
                if self.focused_index >= 0 && self.focused_index < n {
                    return Option.<zui_abi.ItemKey>.Some(self.items.as_slice()[self.focused_index].item_key);
                }
                return Option.<zui_abi.ItemKey>.None();
            },
            TimelineKeyNav.ZoomOut => {
                self.zoom_at_x(1.0 / 1.5, self.content_left() + self.content_width() * 0.5);
                if self.focused_index >= 0 && self.focused_index < n {
                    return Option.<zui_abi.ItemKey>.Some(self.items.as_slice()[self.focused_index].item_key);
                }
                return Option.<zui_abi.ItemKey>.None();
            },
            TimelineKeyNav.PanLeft => {
                self.pan_px(self.content_width() * 0.2);
                return Option.<zui_abi.ItemKey>.None();
            },
            TimelineKeyNav.PanRight => {
                self.pan_px(-(self.content_width() * 0.2));
                return Option.<zui_abi.ItemKey>.None();
            },
        };
    }

    // Build on-demand semantic summary for the focused span only (no per-span a11y tree!).
    pub fn focused_semantic_summary(self^) -> TimelineSemanticSummary {
        if self.focused_index < 0 || self.focused_index >= self.items.len() {
            return TimelineSemanticSummary {
                has_focus: false,
                item_key: zui_abi.ItemKey.invalid(),
                step_index: -1,
                track: -1,
                start_us: 0,
                end_us: 0,
                is_diff: false,
                is_error: false,
                label: string.empty(),
            };
        }
        let it = self.items.as_slice()[self.focused_index];
        var buf: Vec<u8> = Vec.new();
        push_ascii_bytes(buf~, "时间轴片段 #");
        push_i64_text(buf~, it.step_index);
        push_ascii_bytes(buf~, " 轨道=");
        push_i64_text(buf~, i64(it.track));
        if it.is_diff {
            push_ascii_bytes(buf~, " [差异]");
        } else if it.is_error {
            push_ascii_bytes(buf~, " [错误]");
        }
        return TimelineSemanticSummary {
            has_focus: true,
            item_key: it.item_key,
            step_index: it.step_index,
            track: it.track,
            start_us: it.start_us,
            end_us: it.end_us,
            is_diff: it.is_diff,
            is_error: it.is_error,
            label: zui_data.string_from_bytes_lossless(buf.as_slice()),
        };
    }

    // Returns clipped logical overlay rect so a real TextInput can mount temporarily when editing a span.
    pub fn editor_overlay_rect(self^, key: zui_abi.ItemKey) -> Option<zui_abi.RectF> {
        let arr = self.items.as_slice();
        var i: i64 = 0;
        var found: i64 = -1;
        while i < arr.len() {
            if arr[i].item_key.eq(key) {
                found = i;
                break;
            }
            i += 1;
        }
        if found < 0 {
            return Option.<zui_abi.RectF>.None();
        }
        let rh = self.eff_ruler_h();
        let cl = self.content_left();
        let cw = self.content_width();
        let track_area = zui_abi.RectF.new(
            cl,
            self.viewport.y + rh,
            cw,
            zui_abi.f64_max(0.0, self.viewport.h - rh),
        );
        let raw = self.item_rect_at(found);
        let clipped = raw.intersect(track_area);
        if clipped.is_empty() {
            return Option.<zui_abi.RectF>.None();
        }
        // Ensure overlay editor has comfortable minimum width within the content area.
        let editor_w = zui_abi.f64_min(track_area.right() - clipped.x, zui_abi.f64_max(clipped.w, 120.0));
        return Option.<zui_abi.RectF>.Some(zui_abi.RectF.new(clipped.x, clipped.y, editor_w, clipped.h));
    }

    // Record timeline directly into `zui_2d.DrawList` using coarse culling + single `append_rect_batch`.
    pub fn record_draw_list(self~, list: zui_2d.DrawList~) -> TimelineRenderStats {
        var stats = TimelineRenderStats.zero();
        stats.total_items = self.items.len();
        stats.track_count = self.track_count;
        stats.visible_start_us = i64(zui_abi.f64_floor(self.visible_time_start()));
        stats.visible_end_us = i64(zui_abi.f64_ceil(self.visible_time_end()));

        if self.viewport.is_empty() {
            self.last_stats = stats;
            return stats;
        }

        let rh = self.eff_ruler_h();
        let cl = self.content_left();
        let cr = self.content_right();
        let cw = self.content_width();
        let th = self.effective_track_h();
        let bpad = zui_abi.f64_max(4.0, self.bottom_pad);

        // 1. Background, left track-label gutter, & top ruler bar.
        let bg_color = zui_abi.LinearRgba.from_straight(0.10f32, 0.12f32, 0.16f32, 1.0f32);
        let gutter_color = zui_abi.LinearRgba.from_straight(0.12f32, 0.14f32, 0.19f32, 1.0f32);
        let ruler_color = zui_abi.LinearRgba.from_straight(0.15f32, 0.18f32, 0.23f32, 1.0f32);
        let lane_alt = zui_abi.LinearRgba.from_straight(0.13f32, 0.15f32, 0.20f32, 1.0f32);
        let divider_color = zui_abi.LinearRgba.from_straight(0.26f32, 0.30f32, 0.38f32, 1.0f32);
        let major_tick_color = zui_abi.LinearRgba.from_straight(0.58f32, 0.64f32, 0.74f32, 0.95f32);
        let minor_tick_color = zui_abi.LinearRgba.from_straight(0.38f32, 0.43f32, 0.52f32, 0.85f32);
        let grid_color = zui_abi.LinearRgba.from_straight(0.22f32, 0.26f32, 0.33f32, 0.55f32);

        list.push_clip(self.viewport, zui_abi.CornerRadiiF.zero());
        list.fill_rect(self.viewport, zui_abi.CornerRadiiF.zero(), bg_color);

        // Left gutter column for track labels.
        let gutter_w = cl - self.viewport.x;
        if gutter_w > 0.5 {
            list.fill_rect(
                zui_abi.RectF.new(self.viewport.x, self.viewport.y + rh, gutter_w, zui_abi.f64_max(0.0, self.viewport.h - rh)),
                zui_abi.CornerRadiiF.zero(),
                gutter_color,
            );
        }

        // Top time ruler header bar.
        list.fill_rect(
            zui_abi.RectF.new(self.viewport.x, self.viewport.y, self.viewport.w, rh),
            zui_abi.CornerRadiiF.zero(),
            ruler_color,
        );

        // Alternating track lanes (using clamped `effective_track_h` so ALL tracks fit with zero bottom clipping).
        var t: i32 = 0;
        while t < self.track_count {
            let ly = self.track_y(t);
            if ly + th <= self.viewport.bottom() && (t % 2 == 1) {
                list.fill_rect(
                    zui_abi.RectF.new(cl, ly, cw, th),
                    zui_abi.CornerRadiiF.zero(),
                    lane_alt,
                );
            }
            t += 1;
        }

        // Crisp ruler divider & gutter separator.
        list.line(
            zui_abi.PointF.new(self.viewport.x, self.viewport.y + rh),
            zui_abi.PointF.new(self.viewport.right(), self.viewport.y + rh),
            1.0,
            divider_color,
        );
        if gutter_w > 0.5 {
            list.line(
                zui_abi.PointF.new(cl, self.viewport.y),
                zui_abi.PointF.new(cl, self.viewport.bottom()),
                1.0,
                divider_color,
            );
        }

        // Major & minor vertical ruler ticks + subtle vertical track grid lines.
        let ticks = self.compute_ruler_ticks(8);
        let tks = ticks.as_slice();
        var ti: i64 = 0;
        while ti < tks.len() {
            let tx = tks[ti].x;
            // Major tick inside ruler header.
            list.line(
                zui_abi.PointF.new(tx, self.viewport.y + zui_abi.f64_max(0.0, rh - 8.0)),
                zui_abi.PointF.new(tx, self.viewport.y + rh),
                1.0,
                major_tick_color,
            );
            // Subtle vertical grid line through track area.
            list.line(
                zui_abi.PointF.new(tx, self.viewport.y + rh + 1.0),
                zui_abi.PointF.new(tx, self.viewport.bottom() - bpad * 0.5),
                1.0,
                grid_color,
            );
            // Minor midpoint tick inside ruler bar between consecutive major ticks.
            if ti + 1 < tks.len() {
                let mx = (tx + tks[ti + 1].x) * 0.5;
                if mx > cl && mx < cr {
                    list.line(
                        zui_abi.PointF.new(mx, self.viewport.y + zui_abi.f64_max(0.0, rh - 4.0)),
                        zui_abi.PointF.new(mx, self.viewport.y + rh),
                        1.0,
                        minor_tick_color,
                    );
                }
            }
            ti += 1;
        }

        // 2. Coarse visible-range culling + single `append_rect_batch`!
        let track_area = zui_abi.RectF.new(
            cl,
            self.viewport.y + rh,
            cw,
            zui_abi.f64_max(0.0, self.viewport.h - rh),
        );
        list.push_clip(track_area, zui_abi.CornerRadiiF.zero());

        let range = self.coarse_visible_bounds();
        let arr = self.items.as_slice();
        var batch: Vec<zui_2d.RectInstance> = Vec.new();
        let est_vis = zui_abi.i64_max(0, range.end_exclusive - range.start);
        let _ = batch.reserve(est_vis);

        let radii = zui_abi.CornerRadiiF.all(2.0);
        let vis_l = track_area.x;
        let vis_r = track_area.right();
        let vis_b = track_area.bottom();
        let diff_accent = zui_abi.LinearRgba.from_straight(1.0f32, 0.92f32, 0.35f32, 1.0f32);

        var drawn: i64 = 0;
        var i = range.start;
        while i < range.end_exclusive {
            let it = arr[i];
            let x0 = self.time_to_x(f64(it.start_us));
            let x1 = self.time_to_x(f64(it.end_us));
            let w = zui_abi.f64_max(2.0, x1 - x0);
            let y0 = self.track_y(it.track);

            if x0 + w >= vis_l && x0 <= vis_r && y0 < vis_b && y0 + th > track_area.y {
                let rect = zui_abi.RectF.new(x0, y0, w, th);
                batch.push(zui_2d.RectInstance.new(rect, radii, it.color));
                if it.is_diff {
                    // Top diff marker bar inside the same rect batch.
                    let bar_h = zui_abi.f64_min(3.0, th * 0.25);
                    batch.push(zui_2d.RectInstance.solid(
                        zui_abi.RectF.new(x0, y0, w, bar_h),
                        diff_accent,
                    ));
                }
                drawn += 1;
            }
            i += 1;
        }

        stats.drawn_items = drawn;
        stats.culled_items = stats.total_items - drawn;
        stats.rect_batch_size = batch.len();

        // Direct batch append to DrawList (zero widget tree!).
        list.append_rect_batch(batch.as_slice());

        // 3. Focused / selected outline.
        if self.focused_index >= 0 && self.focused_index < self.items.len() {
            let frect = self.item_rect_at(self.focused_index);
            if !frect.intersect(track_area).is_empty() {
                let focus_col = zui_abi.LinearRgba.from_straight(1.0f32, 1.0f32, 1.0f32, 1.0f32);
                list.stroke_rect(frect, radii, 2.0, focus_col);
            }
        }

        list.pop_clip();

        // 4. Playhead vertical cursor across ruler + tracks (strictly inside track content bounds).
        let px = self.time_to_x(self.playhead_us);
        if px >= cl && px <= cr {
            let playhead_col = zui_abi.LinearRgba.from_straight(0.98f32, 0.30f32, 0.32f32, 1.0f32);
            list.fill_rect(
                zui_abi.RectF.new(px - 3.0, self.viewport.y + zui_abi.f64_max(0.0, rh - 6.0), 6.0, 6.0),
                zui_abi.CornerRadiiF.all(1.0),
                playhead_col,
            );
            list.line(
                zui_abi.PointF.new(px, self.viewport.y + rh),
                zui_abi.PointF.new(px, self.viewport.bottom() - bpad * 0.5),
                2.0,
                playhead_col,
            );
        }

        // Subtle outer border around timeline viewport.
        list.stroke_rect(self.viewport, zui_abi.CornerRadiiF.zero(), 1.0, divider_color);

        list.pop_clip();
        self.last_stats = stats;
        return stats;
    }
}

// ============================================================================
// 2. 3D & GAME ENGINE BRIDGE (`EngineUiBridge`) — v0.6.2 §6.1–6.3
//    - Three Clocks & Two Bounded Message Classes (§6.3)
//    - Borrowed-Pass HUD Recording preserving 3D scene background (§6.1)
//    - World-Space Panel, Dual-Camera Sampling, Ray->UV Hit Chain & Feedback Guard (§6.2)
//    - Batch Floating World Markers (500+ health bars in one append_rect_batch)
// ============================================================================

// --- §6.3 Three Independent Clocks ---
pub struct EngineClocks {
    pub sim_step: u64,
    pub ui_clock_ns: u64,
    pub display_frame_seq: u64,
}

impl EngineClocks {
    pub fn new(sim_step: u64, ui_clock_ns: u64, display_frame_seq: u64) -> EngineClocks {
        return EngineClocks {
            sim_step: sim_step,
            ui_clock_ns: ui_clock_ns,
            display_frame_seq: display_frame_seq,
        };
    }

    pub fn advance_sim(self~, steps: u64) {
        self.sim_step += steps;
    }

    pub fn advance_ui_ns(self~, delta_ns: u64) {
        self.ui_clock_ns += delta_ns;
    }

    pub fn advance_display_frame(self~) -> u64 {
        self.display_frame_seq += 1u64;
        return self.display_frame_seq;
    }
}

// --- §6.3 Two Message Classes: Bounded Coalescing State Queue vs Bounded Ordered Non-Coalescing Event Queue ---
pub enum QueuePushStatus {
    Enqueued,
    Coalesced,
    RejectedBackpressure,
}

impl QueuePushStatus {
    pub fn eq(self^, other: QueuePushStatus) -> bool {
        let a: i32 = self.* match {
            QueuePushStatus.Enqueued => 0,
            QueuePushStatus.Coalesced => 1,
            QueuePushStatus.RejectedBackpressure => 2,
        };
        let b: i32 = other match {
            QueuePushStatus.Enqueued => 0,
            QueuePushStatus.Coalesced => 1,
            QueuePushStatus.RejectedBackpressure => 2,
        };
        return a == b;
    }
}

pub struct EntityStateUpdate {
    pub entity_id: u64,
    pub sim_step: u64,
    pub world_x: f64,
    pub world_y: f64,
    pub world_z: f64,
    pub hp_ratio: f32,
    pub shield_ratio: f32,
    pub visible: bool,
}

pub struct CoalescingStateQueue {
    pub max_entries: i64,
    pub entries: Vec<EntityStateUpdate>,
    pub coalesced_count: u64,
    pub rejected_count: u64,
}

impl CoalescingStateQueue {
    pub fn with_capacity(max_entries: i64) -> CoalescingStateQueue {
        let cap = zui_abi.i64_max(1, max_entries);
        var entries: Vec<EntityStateUpdate> = Vec.new();
        let _ = entries.reserve(cap);
        return CoalescingStateQueue {
            max_entries: cap,
            entries: entries,
            coalesced_count: 0u64,
            rejected_count: 0u64,
        };
    }

    pub fn len(self^) -> i64 {
        return self.entries.len();
    }

    // Latest-wins per `entity_id` with bounded capacity backpressure.
    pub fn push_coalesce(self~, upd: EntityStateUpdate) -> QueuePushStatus {
        let es = self.entries.as_mut_slice();
        var i: i64 = 0;
        while i < es.len() {
            if es[i].entity_id == upd.entity_id {
                es[i] = upd;
                self.coalesced_count += 1u64;
                return QueuePushStatus.Coalesced;
            }
            i += 1;
        }
        if self.entries.len() >= self.max_entries {
            self.rejected_count += 1u64;
            return QueuePushStatus.RejectedBackpressure;
        }
        self.entries.push(upd);
        return QueuePushStatus.Enqueued;
    }

    pub fn drain(self~) -> Vec<EntityStateUpdate> {
        var out: Vec<EntityStateUpdate> = Vec.new();
        let es = self.entries.as_slice();
        let _ = out.reserve(es.len());
        var i: i64 = 0;
        while i < es.len() {
            out.push(es[i]);
            i += 1;
        }
        self.entries.truncate(0);
        return out;
    }
}

pub enum EngineEventKind {
    HitDamage,
    TradeCommit,
    UndoCommand,
    WorldPanelAction,
    Custom,
}

pub struct EngineDiscreteEvent {
    pub seq: u64,
    pub kind: EngineEventKind,
    pub sim_step: u64,
    pub actor_id: u64,
    pub target_id: u64,
    pub payload_i64: i64,
}

pub struct OrderedEventQueue {
    pub max_capacity: i64,
    pub next_seq: u64,
    pub events: Vec<EngineDiscreteEvent>,
    pub rejected_count: u64,
}

impl OrderedEventQueue {
    pub fn with_capacity(max_capacity: i64) -> OrderedEventQueue {
        let cap = zui_abi.i64_max(1, max_capacity);
        var evs: Vec<EngineDiscreteEvent> = Vec.new();
        let _ = evs.reserve(cap);
        return OrderedEventQueue {
            max_capacity: cap,
            next_seq: 1u64,
            events: evs,
            rejected_count: 0u64,
        };
    }

    pub fn len(self^) -> i64 {
        return self.events.len();
    }

    // Strictly ordered, NEVER coalesces; returns explicit `RejectedBackpressure` when full!
    pub fn push_ordered(
        self~,
        kind: EngineEventKind,
        sim_step: u64,
        actor_id: u64,
        target_id: u64,
        payload_i64: i64,
    ) -> QueuePushStatus {
        if self.events.len() >= self.max_capacity {
            self.rejected_count += 1u64;
            return QueuePushStatus.RejectedBackpressure;
        }
        let seq = self.next_seq;
        self.next_seq += 1u64;
        self.events.push(EngineDiscreteEvent {
            seq: seq,
            kind: kind,
            sim_step: sim_step,
            actor_id: actor_id,
            target_id: target_id,
            payload_i64: payload_i64,
        });
        return QueuePushStatus.Enqueued;
    }

    pub fn drain_ordered(self~) -> Vec<EngineDiscreteEvent> {
        var out: Vec<EngineDiscreteEvent> = Vec.new();
        let es = self.events.as_slice();
        let _ = out.reserve(es.len());
        var i: i64 = 0;
        while i < es.len() {
            out.push(es[i]);
            i += 1;
        }
        self.events.truncate(0);
        return out;
    }
}

// --- §6.2 3D Math, CameraViewport, WorldTerminalPanel & Dual-Camera Hit Chain ---

pub struct Vec3F {
    pub x: f64,
    pub y: f64,
    pub z: f64,
}

impl Vec3F {
    pub fn new(x: f64, y: f64, z: f64) -> Vec3F {
        return Vec3F { x: x, y: y, z: z };
    }
    pub fn sub(self^, rhs: Vec3F) -> Vec3F {
        return Vec3F { x: self.x - rhs.x, y: self.y - rhs.y, z: self.z - rhs.z };
    }
    pub fn add(self^, rhs: Vec3F) -> Vec3F {
        return Vec3F { x: self.x + rhs.x, y: self.y + rhs.y, z: self.z + rhs.z };
    }
    pub fn scale(self^, s: f64) -> Vec3F {
        return Vec3F { x: self.x * s, y: self.y * s, z: self.z * s };
    }
    pub fn dot(self^, rhs: Vec3F) -> f64 {
        return self.x * rhs.x + self.y * rhs.y + self.z * rhs.z;
    }
    pub fn cross(self^, rhs: Vec3F) -> Vec3F {
        return Vec3F {
            x: self.y * rhs.z - self.z * rhs.y,
            y: self.z * rhs.x - self.x * rhs.z,
            z: self.x * rhs.y - self.y * rhs.x,
        };
    }
    pub fn length(self^) -> f64 {
        return zui_abi.f64_sqrt(self.x * self.x + self.y * self.y + self.z * self.z);
    }
    pub fn normalize(self^) -> Vec3F {
        let len = self.length();
        if len <= 0.0000001 {
            return Vec3F { x: 0.0, y: 0.0, z: 0.0 };
        }
        return Vec3F { x: self.x / len, y: self.y / len, z: self.z / len };
    }
}

pub struct CameraViewport {
    pub camera_id: u64,
    pub camera_rev: u64,
    pub viewport_rect: zui_abi.RectF,
    pub eye: Vec3F,
    pub forward: Vec3F,
    pub right: Vec3F,
    pub up: Vec3F,
    pub focal_length: f64,
    pub scene_surface: zui_abi.SurfaceId,
}

impl CameraViewport {
    pub fn look_at(
        camera_id: u64,
        camera_rev: u64,
        viewport_rect: zui_abi.RectF,
        eye: Vec3F,
        target: Vec3F,
        focal_length: f64,
        scene_surface: zui_abi.SurfaceId,
    ) -> CameraViewport {
        let fwd = target.sub(eye).normalize();
        let world_up = Vec3F.new(0.0, 1.0, 0.0);
        let r = fwd.cross(world_up).normalize();
        let u = r.cross(fwd).normalize();
        let fl = if focal_length > 0.05 { focal_length } else { 1.0 };
        return CameraViewport {
            camera_id: camera_id,
            camera_rev: camera_rev,
            viewport_rect: viewport_rect,
            eye: eye,
            forward: fwd,
            right: r,
            up: u,
            focal_length: fl,
            scene_surface: scene_surface,
        };
    }

    // Build a normalized world-space ray from screen coordinates `(screen_x, screen_y)` inside `viewport_rect`.
    pub fn screen_to_ray_dir(self^, screen_x: f64, screen_y: f64) -> Vec3F {
        let w = zui_abi.f64_max(1.0, self.viewport_rect.w);
        let h = zui_abi.f64_max(1.0, self.viewport_rect.h);
        let aspect = w / h;
        let ndc_x = ((screen_x - self.viewport_rect.x) / w) * 2.0 - 1.0;
        let ndc_y = 1.0 - ((screen_y - self.viewport_rect.y) / h) * 2.0;
        let dir = self.forward.scale(self.focal_length)
            .add(self.right.scale(ndc_x * aspect))
            .add(self.up.scale(ndc_y));
        return dir.normalize();
    }

    // Project a 3D world point into 2D viewport logical coordinates (returns valid=false if behind camera).
    pub fn project_world_point(self^, pt: Vec3F) -> ProjectedPoint {
        let rel = pt.sub(self.eye);
        let depth = rel.dot(self.forward);
        if depth <= 0.1 {
            return ProjectedPoint { valid: false, x: 0.0, y: 0.0, depth: depth };
        }
        let w = zui_abi.f64_max(1.0, self.viewport_rect.w);
        let h = zui_abi.f64_max(1.0, self.viewport_rect.h);
        let aspect = w / h;
        let rx = rel.dot(self.right);
        let uy = rel.dot(self.up);
        let ndc_x = (rx * self.focal_length) / (depth * aspect);
        let ndc_y = (uy * self.focal_length) / depth;
        if ndc_x < -1.2 || ndc_x > 1.2 || ndc_y < -1.2 || ndc_y > 1.2 {
            return ProjectedPoint { valid: false, x: 0.0, y: 0.0, depth: depth };
        }
        let sx = self.viewport_rect.x + (ndc_x * 0.5 + 0.5) * w;
        let sy = self.viewport_rect.y + (0.5 - ndc_y * 0.5) * h;
        return ProjectedPoint { valid: true, x: sx, y: sy, depth: depth };
    }
}

pub struct ProjectedPoint {
    pub valid: bool,
    pub x: f64,
    pub y: f64,
    pub depth: f64,
}

// World-space interactive UI terminal panel (v0.6.2 §6.2: e.g. P7/H7 sampled by C9 & C10 into F31).
pub struct WorldTerminalPanel {
    pub panel_surface: zui_abi.SurfaceId,
    pub panel_rev: u64,
    pub hit_rev: u64,
    pub prev_completed_rev: u64,
    pub has_completed_frame: bool,
    pub center: Vec3F,
    pub axis_u: Vec3F,       // unit vector along panel +U (left->right)
    pub axis_v: Vec3F,       // unit vector along panel +V (top->bottom)
    pub normal: Vec3F,       // front-facing normal
    pub world_width: f64,
    pub world_height: f64,
    pub logical_width: f64,
    pub logical_height: f64,
    pub uv_bounds: zui_abi.RectF,
    pub displays_scene_surface: zui_abi.SurfaceId, // non-invalid if panel displays a 3D scene camera feed
}

impl WorldTerminalPanel {
    pub fn new(
        panel_surface: zui_abi.SurfaceId,
        panel_rev: u64,
        hit_rev: u64,
        center: Vec3F,
        world_width: f64,
        world_height: f64,
        logical_width: f64,
        logical_height: f64,
    ) -> WorldTerminalPanel {
        // Default panel in XY plane facing +Z toward cameras at z > center.z.
        return WorldTerminalPanel {
            panel_surface: panel_surface,
            panel_rev: panel_rev,
            hit_rev: hit_rev,
            prev_completed_rev: if panel_rev > 1u64 { panel_rev - 1u64 } else { 0u64 },
            has_completed_frame: panel_rev > 0u64,
            center: center,
            axis_u: Vec3F.new(1.0, 0.0, 0.0),
            axis_v: Vec3F.new(0.0, -1.0, 0.0),
            normal: Vec3F.new(0.0, 0.0, 1.0),
            world_width: zui_abi.f64_max(0.01, world_width),
            world_height: zui_abi.f64_max(0.01, world_height),
            logical_width: zui_abi.f64_max(1.0, logical_width),
            logical_height: zui_abi.f64_max(1.0, logical_height),
            uv_bounds: zui_abi.RectF.new(0.0, 0.0, 1.0, 1.0),
            displays_scene_surface: zui_abi.SurfaceId.invalid(),
        };
    }

    pub fn set_displays_scene_surface(self~, scene_surface: zui_abi.SurfaceId) {
        self.displays_scene_surface = scene_surface;
    }

    pub fn commit_panel_frame(self~, next_panel_rev: u64, next_hit_rev: u64) {
        if self.has_completed_frame && self.panel_rev > 0u64 {
            self.prev_completed_rev = self.panel_rev;
        }
        self.panel_rev = next_panel_rev;
        self.hit_rev = next_hit_rev;
        self.has_completed_frame = next_panel_rev > 0u64;
    }
}

pub enum PanelSampleMode {
    LiveCurrentRev,
    PreviousCompletedRev,
    FirstFramePlaceholder,
}

impl PanelSampleMode {
    pub fn eq(self^, other: PanelSampleMode) -> bool {
        let a: i32 = self.* match {
            PanelSampleMode.LiveCurrentRev => 0,
            PanelSampleMode.PreviousCompletedRev => 1,
            PanelSampleMode.FirstFramePlaceholder => 2,
        };
        let b: i32 = other match {
            PanelSampleMode.LiveCurrentRev => 0,
            PanelSampleMode.PreviousCompletedRev => 1,
            PanelSampleMode.FirstFramePlaceholder => 2,
        };
        return a == b;
    }
}

pub struct WorldPanelSample {
    pub display_frame_seq: u64,
    pub camera_id: u64,
    pub panel_surface: zui_abi.SurfaceId,
    pub sampled_panel_rev: u64,
    pub sampled_hit_rev: u64,
    pub sample_mode: PanelSampleMode,
    pub interactive: bool,
    pub feedback_detected: bool,
}

// Sample a WorldTerminalPanel for a given camera viewport inside `display_frame_seq` (e.g. F31).
// - Allows C9 and C10 to sample the exact same P7/H7 without requiring panel_rev == sim_step == display_frame_seq.
// - Detects self-referential feedback loops (panel displaying scene containing itself):
//   samples `prev_completed_rev` if available, or falls back to a non-interactive placeholder on first frame!
pub fn sample_world_panel(
    panel: WorldTerminalPanel^,
    camera: CameraViewport^,
    display_frame_seq: u64,
) -> WorldPanelSample {
    let feedback = panel.displays_scene_surface.is_valid()
        && (panel.displays_scene_surface.eq(camera.scene_surface)
            || panel.displays_scene_surface.eq(panel.panel_surface));

    if feedback {
        if !panel.has_completed_frame || panel.prev_completed_rev == 0u64 {
            return WorldPanelSample {
                display_frame_seq: display_frame_seq,
                camera_id: camera.camera_id,
                panel_surface: panel.panel_surface,
                sampled_panel_rev: 0u64,
                sampled_hit_rev: 0u64,
                sample_mode: PanelSampleMode.FirstFramePlaceholder,
                interactive: false,
                feedback_detected: true,
            };
        }
        return WorldPanelSample {
            display_frame_seq: display_frame_seq,
            camera_id: camera.camera_id,
            panel_surface: panel.panel_surface,
            sampled_panel_rev: panel.prev_completed_rev,
            sampled_hit_rev: panel.prev_completed_rev,
            sample_mode: PanelSampleMode.PreviousCompletedRev,
            interactive: true,
            feedback_detected: true,
        };
    }

    return WorldPanelSample {
        display_frame_seq: display_frame_seq,
        camera_id: camera.camera_id,
        panel_surface: panel.panel_surface,
        sampled_panel_rev: panel.panel_rev,
        sampled_hit_rev: panel.hit_rev,
        sample_mode: PanelSampleMode.LiveCurrentRev,
        interactive: panel.has_completed_frame,
        feedback_detected: false,
    };
}

pub enum RayHitStatus {
    HitPanel,
    MissOutsideViewport,
    MissOutsidePanel,
    RejectedBackFacing,
    RejectedOccluded,
    RejectedUncertain,
    RejectedNonInteractive,
}

impl RayHitStatus {
    pub fn eq(self^, other: RayHitStatus) -> bool {
        let a: i32 = self.* match {
            RayHitStatus.HitPanel => 0,
            RayHitStatus.MissOutsideViewport => 1,
            RayHitStatus.MissOutsidePanel => 2,
            RayHitStatus.RejectedBackFacing => 3,
            RayHitStatus.RejectedOccluded => 4,
            RayHitStatus.RejectedUncertain => 5,
            RayHitStatus.RejectedNonInteractive => 6,
        };
        let b: i32 = other match {
            RayHitStatus.HitPanel => 0,
            RayHitStatus.MissOutsideViewport => 1,
            RayHitStatus.MissOutsidePanel => 2,
            RayHitStatus.RejectedBackFacing => 3,
            RayHitStatus.RejectedOccluded => 4,
            RayHitStatus.RejectedUncertain => 5,
            RayHitStatus.RejectedNonInteractive => 6,
        };
        return a == b;
    }
}

pub struct WorldPanelHitResult {
    pub status: RayHitStatus,
    pub camera_id: u64,
    pub panel_surface: zui_abi.SurfaceId,
    pub hit_rev: u64,
    pub uv: zui_abi.PointF,
    pub panel_local_pos: zui_abi.PointF,
    pub ray_t: f64,
    pub allow_game_fallthrough: bool,
}

// Full §6.2 ray/viewport -> UV -> panel hit-test chain:
// - Rejects non-interactive placeholder samples (feedback first frame) with NO game fallthrough.
// - Rejects uncertain rays (`ray_uncertain == true` or grazing angle `|denom| < 0.001`) with NO game fallthrough!
// - Rejects back-facing panels (`dot(ray_dir, panel.normal) >= 0.0`).
// - Rejects occluded panels (`scene_depth_t > 0.0 && scene_depth_t < ray_t`).
// - Maps valid hits into panel UV and local UI coordinates `(x, y)` tagged with `sample.sampled_hit_rev`.
pub fn hit_test_world_panel(
    panel: WorldTerminalPanel^,
    sample: WorldPanelSample^,
    camera: CameraViewport^,
    screen_x: f64,
    screen_y: f64,
    scene_depth_t: f64, // <= 0.0 means no occluder in front
    ray_uncertain: bool,
) -> WorldPanelHitResult {
    let pt = zui_abi.PointF.new(screen_x, screen_y);
    if !camera.viewport_rect.contains(pt) {
        return WorldPanelHitResult {
            status: RayHitStatus.MissOutsideViewport,
            camera_id: camera.camera_id,
            panel_surface: panel.panel_surface,
            hit_rev: sample.sampled_hit_rev,
            uv: zui_abi.PointF.zero(),
            panel_local_pos: zui_abi.PointF.zero(),
            ray_t: 0.0,
            allow_game_fallthrough: true,
        };
    }

    if ray_uncertain {
        // v0.6.2 §6.2 hard rule: uncertain ray MUST cancel and NEVER fall through to game!
        return WorldPanelHitResult {
            status: RayHitStatus.RejectedUncertain,
            camera_id: camera.camera_id,
            panel_surface: panel.panel_surface,
            hit_rev: sample.sampled_hit_rev,
            uv: zui_abi.PointF.zero(),
            panel_local_pos: zui_abi.PointF.zero(),
            ray_t: 0.0,
            allow_game_fallthrough: false,
        };
    }

    if !sample.interactive {
        return WorldPanelHitResult {
            status: RayHitStatus.RejectedNonInteractive,
            camera_id: camera.camera_id,
            panel_surface: panel.panel_surface,
            hit_rev: sample.sampled_hit_rev,
            uv: zui_abi.PointF.zero(),
            panel_local_pos: zui_abi.PointF.zero(),
            ray_t: 0.0,
            allow_game_fallthrough: false,
        };
    }

    let dir = camera.screen_to_ray_dir(screen_x, screen_y);
    let denom = dir.dot(panel.normal);

    // Near-parallel grazing ray is geometrically uncertain -> reject without game fallthrough!
    if zui_abi.f64_abs(denom) < 0.001 {
        return WorldPanelHitResult {
            status: RayHitStatus.RejectedUncertain,
            camera_id: camera.camera_id,
            panel_surface: panel.panel_surface,
            hit_rev: sample.sampled_hit_rev,
            uv: zui_abi.PointF.zero(),
            panel_local_pos: zui_abi.PointF.zero(),
            ray_t: 0.0,
            allow_game_fallthrough: false,
        };
    }

    // Back-facing: ray travels in the same half-space as front normal (`denom > 0.0`).
    if denom > 0.0 {
        return WorldPanelHitResult {
            status: RayHitStatus.RejectedBackFacing,
            camera_id: camera.camera_id,
            panel_surface: panel.panel_surface,
            hit_rev: sample.sampled_hit_rev,
            uv: zui_abi.PointF.zero(),
            panel_local_pos: zui_abi.PointF.zero(),
            ray_t: 0.0,
            allow_game_fallthrough: true,
        };
    }

    let t = panel.center.sub(camera.eye).dot(panel.normal) / denom;
    if t <= 0.0 {
        return WorldPanelHitResult {
            status: RayHitStatus.MissOutsidePanel,
            camera_id: camera.camera_id,
            panel_surface: panel.panel_surface,
            hit_rev: sample.sampled_hit_rev,
            uv: zui_abi.PointF.zero(),
            panel_local_pos: zui_abi.PointF.zero(),
            ray_t: t,
            allow_game_fallthrough: true,
        };
    }

    let hit_world = camera.eye.add(dir.scale(t));
    let rel = hit_world.sub(panel.center);
    let u_raw = rel.dot(panel.axis_u) / panel.world_width + 0.5;
    let v_raw = rel.dot(panel.axis_v) / panel.world_height + 0.5;

    if u_raw < 0.0 || u_raw > 1.0 || v_raw < 0.0 || v_raw > 1.0 {
        return WorldPanelHitResult {
            status: RayHitStatus.MissOutsidePanel,
            camera_id: camera.camera_id,
            panel_surface: panel.panel_surface,
            hit_rev: sample.sampled_hit_rev,
            uv: zui_abi.PointF.new(u_raw, v_raw),
            panel_local_pos: zui_abi.PointF.zero(),
            ray_t: t,
            allow_game_fallthrough: true,
        };
    }

    // Check scene occlusion in front of the panel.
    if scene_depth_t > 0.0 && scene_depth_t < t - 0.0001 {
        return WorldPanelHitResult {
            status: RayHitStatus.RejectedOccluded,
            camera_id: camera.camera_id,
            panel_surface: panel.panel_surface,
            hit_rev: sample.sampled_hit_rev,
            uv: zui_abi.PointF.new(u_raw, v_raw),
            panel_local_pos: zui_abi.PointF.zero(),
            ray_t: t,
            allow_game_fallthrough: true,
        };
    }

    // Map into panel UV bounds & logical UI coordinates.
    let u = panel.uv_bounds.x + u_raw * panel.uv_bounds.w;
    let v = panel.uv_bounds.y + v_raw * panel.uv_bounds.h;
    let local_x = u * panel.logical_width;
    let local_y = v * panel.logical_height;

    return WorldPanelHitResult {
        status: RayHitStatus.HitPanel,
        camera_id: camera.camera_id,
        panel_surface: panel.panel_surface,
        hit_rev: sample.sampled_hit_rev,
        uv: zui_abi.PointF.new(u, v),
        panel_local_pos: zui_abi.PointF.new(local_x, local_y),
        ray_t: t,
        allow_game_fallthrough: false,
    };
}

// --- Batch Floating World Markers (500+ health bars in one DrawList.append_rect_batch) ---

pub struct WorldMarker {
    pub entity_id: u64,
    pub pos: Vec3F,
    pub hp_ratio: f32,
    pub bar_width: f64,
    pub bar_height: f64,
}

pub struct MarkerBatchStats {
    pub total_markers: i64,
    pub visible_markers: i64,
    pub culled_markers: i64,
    pub emitted_rects: i64,
    pub static_hud_rebuilt: bool,
    pub camera_rev: u64,
}

// --- EngineUiBridge: Cohesive 3D/Game Engine Integration Facade (§6.1–6.3) ---

pub struct EngineUiBridge {
    pub root: zui_abi.RootId,
    pub hud_surface: zui_abi.SurfaceId,
    pub device: zui_abi.DeviceId,
    pub clocks: EngineClocks,
    pub state_queue: CoalescingStateQueue,
    pub event_queue: OrderedEventQueue,
    pub static_hud: zui_2d.OwnedDrawFragment,
    pub static_hud_rev: u64,
    pub static_hud_build_count: u64,
    pub last_camera_rev: u64,
}

impl EngineUiBridge {
    pub fn new(
        root: zui_abi.RootId,
        hud_surface: zui_abi.SurfaceId,
        device: zui_abi.DeviceId,
        state_queue_cap: i64,
        event_queue_cap: i64,
    ) -> EngineUiBridge {
        return EngineUiBridge {
            root: root,
            hud_surface: hud_surface,
            device: device,
            clocks: EngineClocks.new(0u64, 0u64, 1u64),
            state_queue: CoalescingStateQueue.with_capacity(state_queue_cap),
            event_queue: OrderedEventQueue.with_capacity(event_queue_cap),
            static_hud: zui_2d.OwnedDrawFragment.new(1u64, 0u64, zui_abi.RectF.zero()),
            static_hud_rev: 0u64,
            static_hud_build_count: 0u64,
            last_camera_rev: 0u64,
        };
    }

    // Build/update static HUD fragment ONLY when `hud_rev` changes (camera-only updates never rebuild static HUD!).
    pub fn ensure_static_hud(self~, hud_rev: u64, viewport: zui_abi.RectF) -> bool {
        if hud_rev == self.static_hud_rev && self.static_hud.op_count() > 0 {
            return false;
        }
        var frag = zui_2d.OwnedDrawFragment.new(1u64, hud_rev, viewport);
        let panel_bg = zui_abi.LinearRgba.from_straight(0.08f32, 0.10f32, 0.14f32, 0.78f32);
        let accent = zui_abi.LinearRgba.from_straight(0.22f32, 0.76f32, 0.92f32, 0.95f32);
        // Top-left status cluster + bottom-center reticle/bar frame.
        frag.fill_rect(zui_abi.RectF.new(16.0, 16.0, 220.0, 44.0), zui_abi.CornerRadiiF.all(6.0), panel_bg);
        frag.stroke_rect(zui_abi.RectF.new(16.0, 16.0, 220.0, 44.0), zui_abi.CornerRadiiF.all(6.0), 1.5, accent);
        frag.fill_rect(
            zui_abi.RectF.new(viewport.w * 0.5 - 120.0, viewport.h - 40.0, 240.0, 24.0),
            zui_abi.CornerRadiiF.all(4.0),
            panel_bg,
        );
        self.static_hud = frag;
        self.static_hud_rev = hud_rev;
        self.static_hud_build_count += 1u64;
        return true;
    }

    // Record static HUD (replayed from cached OwnedDrawFragment) + 500+ floating world health bars
    // projected through `camera` in a SINGLE `DrawList.append_rect_batch` call!
    pub fn record_hud_and_world_markers(
        self~,
        hud_rev: u64,
        camera: CameraViewport^,
        markers: [WorldMarker]^,
        list: zui_2d.DrawList~,
    ) -> MarkerBatchStats {
        let rebuilt = self.ensure_static_hud(hud_rev, camera.viewport_rect);

        // Project visible world markers into ONE contiguous rect instance batch.
        var batch: Vec<zui_2d.RectInstance> = Vec.new();
        let _ = batch.reserve(markers.len() * 2);

        let bg_col = zui_abi.LinearRgba.from_straight(0.08f32, 0.08f32, 0.10f32, 0.85f32);
        let hp_hi = zui_abi.LinearRgba.from_straight(0.18f32, 0.84f32, 0.42f32, 0.96f32);
        let hp_lo = zui_abi.LinearRgba.from_straight(0.92f32, 0.24f32, 0.22f32, 0.96f32);
        let zero_r = zui_abi.CornerRadiiF.zero();

        var visible: i64 = 0;
        var i: i64 = 0;
        while i < markers.len() {
            let m = markers[i];
            let proj = camera.project_world_point(m.pos);
            if proj.valid {
                let bx = proj.x - m.bar_width * 0.5;
                let by = proj.y - m.bar_height * 0.5;
                let ratio = zui_abi.f32_clamp(m.hp_ratio, 0.0f32, 1.0f32);
                let fill_w = zui_abi.f64_max(0.0, (m.bar_width - 2.0) * f64(ratio));
                let fill_col = if ratio > 0.35f32 { hp_hi } else { hp_lo };
                batch.push(zui_2d.RectInstance.new(zui_abi.RectF.new(bx, by, m.bar_width, m.bar_height), zero_r, bg_col));
                if fill_w > 0.0 {
                    batch.push(zui_2d.RectInstance.new(
                        zui_abi.RectF.new(bx + 1.0, by + 1.0, fill_w, zui_abi.f64_max(1.0, m.bar_height - 2.0)),
                        zero_r,
                        fill_col,
                    ));
                }
                visible += 1;
            }
            i += 1;
        }

        // Single batch submit for all projected world health bars!
        list.append_rect_batch(batch.as_slice());

        // Replay cached static HUD overlay on top (zero rebuild on camera-only changes!).
        list.append_owned_fragment(self.static_hud^, zui_abi.PointF.zero());
        self.last_camera_rev = camera.camera_rev;

        return MarkerBatchStats {
            total_markers: markers.len(),
            visible_markers: visible,
            culled_markers: markers.len() - visible,
            emitted_rects: batch.len(),
            static_hud_rebuilt: rebuilt,
            camera_rev: camera.camera_rev,
        };
    }

    // Borrowed-Pass HUD preparation (v0.6.2 §6.1): preserves 3D scene background (LoadOp.Load, NEVER DiscardPrevious!).
    pub fn prepare_borrowed_hud(
        self^,
        list: zui_2d.DrawList^,
        viewport: zui_abi.RectF,
        scale: f64,
    ) -> zui_gfx.PreparedFrame {
        var opts = zui_gfx.PrepareOptions.borrowed_hud(self.root, self.hud_surface, self.device, viewport, scale);
        opts.output_seq = zui_abi.OutputSeq { seq: self.clocks.display_frame_seq };
        let empty_uploads: Vec<zui_gfx.PendingAtlasUpload> = Vec.new();
        return zui_gfx.prepare_frame(list, empty_uploads.as_slice(), opts);
    }
}

// Verify that a prepared borrowed-pass HUD frame strictly preserves the 3D scene background (v0.6.2 §6.1).
pub fn verify_borrowed_hud_preserves_scene(frame: zui_gfx.PreparedFrame^) -> bool {
    if !zui_gfx.prepared_status_eq(frame.status, zui_gfx.PreparedStatus.Ready) {
        return false;
    }
    let is_borrowed_auth = frame.authority match {
        zui_abi.PassAuthority.BorrowedPass => true,
        _ => false,
    };
    if !is_borrowed_auth {
        return false;
    }
    let passes = frame.passes.passes.as_slice();
    if passes.len() != 1 {
        return false;
    }
    let pass = passes[0]^;
    if !pass.is_borrowed_host_pass {
        return false;
    }
    let atts = pass.desc.color_attachments.as_slice();
    if atts.len() == 0 {
        return false;
    }
    var i: i64 = 0;
    while i < atts.len() {
        let att = atts[i];
        if !zui_gfx.load_op_eq(att.load_op, zui_gfx.AttachmentLoadOp.Load) {
            return false;
        }
        if !att.preserves_prior_scene {
            return false;
        }
        i += 1;
    }
    return true;
}
