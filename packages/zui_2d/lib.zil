// ZUI 2D Package (`zui_2d`):
// Independent ordered replayable DrawList + formal linear-light premultiplied software rasterizer
// (v0.6.2 §0.3, §5.4 + GM Rule #4 fractional-DPI physical-edge snapping).
//
// ZERO dependency on zui_core, zui_controls, or any platform windowing library so games,
// engines, timelines, and headless tools can consume zui_2d directly.
//
// All public types and functions are exported from canonical `lib.zil` (ZIL-MOD-DEDUP).

import zui_abi;
import std.fs as fs;
import std.io as io;
import std.int as std_int;

pub fn package_version() -> u32 {
    return 602u32;
}

// ============================================================================
// Part 1: Ordered Replayable DrawList (v0.6.2 §5.4)
// ============================================================================

pub struct FillRectOp {
    pub rect: zui_abi.RectF,
    pub radii: zui_abi.CornerRadiiF,
    pub color: zui_abi.LinearRgba,
}

pub struct StrokeRectOp {
    pub rect: zui_abi.RectF,
    pub radii: zui_abi.CornerRadiiF,
    pub width: f64,
    pub color: zui_abi.LinearRgba,
}

pub struct GlyphRunOp {
    pub origin: zui_abi.PointF,
    pub glyph_start: i64,
    pub glyph_count: i64,
    pub color: zui_abi.LinearRgba,
}

pub struct LineOp {
    pub p0: zui_abi.PointF,
    pub p1: zui_abi.PointF,
    pub width: f64,
    pub color: zui_abi.LinearRgba,
}

pub struct ImageRectOp {
    pub dst: zui_abi.RectF,
    pub src_uv: zui_abi.RectF,
    pub image_id: u64,
    pub tint: zui_abi.LinearRgba,
}

pub struct ExternalSurfaceOp {
    pub dst: zui_abi.RectF,
    pub surface: zui_abi.SurfaceId,
    pub device: zui_abi.DeviceId,
    pub rev: u64,
    pub premul: bool,
}

pub struct ClipRectOp {
    pub rect: zui_abi.RectF,
    pub radii: zui_abi.CornerRadiiF,
}

pub struct OpacityGroupOp {
    pub bounds: zui_abi.RectF,
    pub opacity: f32,
}

// Backend-private descriptors, barriers, and native handles NEVER enter DrawOp.
pub enum DrawOp {
    FillRect(FillRectOp),
    StrokeRect(StrokeRectOp),
    GlyphRun(GlyphRunOp),
    Line(LineOp),
    ImageRect(ImageRectOp),
    ExternalSurface(ExternalSurfaceOp),
    PushClip(ClipRectOp),
    PopClip,
    PushTransform(zui_abi.Transform2D),
    PopTransform,
    PushOpacityGroup(OpacityGroupOp),
    PopOpacityGroup,
}

// High-throughput primitive descriptor for timeline/chart batch append without widget nodes.
pub struct RectInstance {
    pub rect: zui_abi.RectF,
    pub radii: zui_abi.CornerRadiiF,
    pub color: zui_abi.LinearRgba,
}

impl RectInstance {
    pub fn new(rect: zui_abi.RectF, radii: zui_abi.CornerRadiiF, c: zui_abi.LinearRgba) -> RectInstance {
        return RectInstance { rect: rect, radii: radii, color: c };
    }
    pub fn solid(rect: zui_abi.RectF, c: zui_abi.LinearRgba) -> RectInstance {
        return RectInstance { rect: rect, radii: zui_abi.CornerRadiiF.zero(), color: c };
    }
}

// Reusable draw fragment slice handle recorded inside a DrawList.
pub struct DrawFragment {
    pub id: u64,
    pub rev: u64,
    pub local_bounds: zui_abi.RectF,
    pub op_start: i64,
    pub op_count: i64,
    pub glyph_start: i64,
    pub glyph_count: i64,
}

impl DrawFragment {
    pub fn is_empty(self^) -> bool {
        return self.op_count <= 0;
    }
}

// Standalone reusable draw fragment with local bounds and owned op/glyph slices,
// suitable for static scene caching and replay into multiple DrawLists.
pub struct OwnedDrawFragment {
    pub id: u64,
    pub rev: u64,
    pub local_bounds: zui_abi.RectF,
    pub ops: Vec<DrawOp>,
    pub glyphs: Vec<zui_abi.PlacedGlyph>,
}

impl OwnedDrawFragment {
    pub fn new(id: u64, rev: u64, local_bounds: zui_abi.RectF) -> OwnedDrawFragment {
        return OwnedDrawFragment {
            id: id,
            rev: rev,
            local_bounds: local_bounds,
            ops: Vec.new(),
            glyphs: Vec.new(),
        };
    }

    pub fn op_count(self^) -> i64 {
        return self.ops.len();
    }

    pub fn fill_rect(self~, rect: zui_abi.RectF, radii: zui_abi.CornerRadiiF, c: zui_abi.LinearRgba) {
        self.ops.push(DrawOp.FillRect(FillRectOp { rect: rect, radii: radii, color: c }));
    }

    pub fn stroke_rect(self~, rect: zui_abi.RectF, radii: zui_abi.CornerRadiiF, width: f64, c: zui_abi.LinearRgba) {
        self.ops.push(DrawOp.StrokeRect(StrokeRectOp { rect: rect, radii: radii, width: width, color: c }));
    }

    pub fn line(self~, p0: zui_abi.PointF, p1: zui_abi.PointF, width: f64, c: zui_abi.LinearRgba) {
        self.ops.push(DrawOp.Line(LineOp { p0: p0, p1: p1, width: width, color: c }));
    }

    pub fn push_glyph_run(self~, origin: zui_abi.PointF, glyphs_in: [zui_abi.PlacedGlyph]^, c: zui_abi.LinearRgba) {
        let start = self.glyphs.len();
        var i: i64 = 0;
        while i < glyphs_in.len() {
            self.glyphs.push(glyphs_in[i]);
            i += 1;
        }
        self.ops.push(DrawOp.GlyphRun(GlyphRunOp {
            origin: origin,
            glyph_start: start,
            glyph_count: glyphs_in.len(),
            color: c,
        }));
    }
}

pub struct DrawList {
    pub ops: Vec<DrawOp>,
    pub glyphs: Vec<zui_abi.PlacedGlyph>,
    pub masks: Vec<zui_abi.GlyphMask>,
    pub fragments: Vec<DrawFragment>,
}

fn clone_glyph_mask(src: zui_abi.GlyphMask^) -> zui_abi.GlyphMask {
    var px: Vec<u8> = Vec.new();
    let s = src.pixels.as_slice();
    var i: i64 = 0;
    while i < s.len() {
        px.push(s[i]);
        i += 1;
    }
    return zui_abi.GlyphMask {
        font: src.font,
        glyph_id: src.glyph_id,
        pixel_size_q4: src.pixel_size_q4,
        width: src.width,
        height: src.height,
        bearing_x: src.bearing_x,
        bearing_y: src.bearing_y,
        pixels: px,
    };
}

impl DrawList {
    pub fn new() -> DrawList {
        return DrawList {
            ops: Vec.new(),
            glyphs: Vec.new(),
            masks: Vec.new(),
            fragments: Vec.new(),
        };
    }

    pub fn clear(self~) {
        self.ops.clear();
        self.glyphs.clear();
        self.masks.clear();
        self.fragments.clear();
    }

    pub fn op_count(self^) -> i64 { return self.ops.len(); }
    pub fn glyph_count(self^) -> i64 { return self.glyphs.len(); }
    pub fn mask_count(self^) -> i64 { return self.masks.len(); }
    pub fn fragment_count(self^) -> i64 { return self.fragments.len(); }

    pub fn push_op(self~, op: DrawOp) {
        self.ops.push(op);
    }

    pub fn fill_rect(self~, rect: zui_abi.RectF, radii: zui_abi.CornerRadiiF, c: zui_abi.LinearRgba) {
        self.ops.push(DrawOp.FillRect(FillRectOp { rect: rect, radii: radii, color: c }));
    }

    pub fn stroke_rect(self~, rect: zui_abi.RectF, radii: zui_abi.CornerRadiiF, width: f64, c: zui_abi.LinearRgba) {
        self.ops.push(DrawOp.StrokeRect(StrokeRectOp { rect: rect, radii: radii, width: width, color: c }));
    }

    pub fn push_glyph(self~, glyph: zui_abi.PlacedGlyph) -> i64 {
        let idx = self.glyphs.len();
        self.glyphs.push(glyph);
        return idx;
    }

    pub fn push_mask(self~, mask: zui_abi.GlyphMask) -> i64 {
        let idx = self.masks.len();
        self.masks.push(mask);
        return idx;
    }

    pub fn find_mask_index(self^, font: zui_abi.FontFaceId, glyph_id: u32, pixel_size_q4: u32) -> i64 {
        let ms = self.masks.as_slice();
        var i: i64 = 0;
        while i < ms.len() {
            if zui_abi.glyph_raster_key_eq(
                ms[i].font, ms[i].glyph_id, ms[i].pixel_size_q4,
                font, glyph_id, pixel_size_q4
            ) {
                return i;
            }
            i += 1;
        }
        return -1;
    }

    pub fn append_masks(self~, masks: [zui_abi.GlyphMask]^) {
        var i: i64 = 0;
        while i < masks.len() {
            if self.find_mask_index(masks[i].font, masks[i].glyph_id, masks[i].pixel_size_q4) < 0 {
                self.masks.push(clone_glyph_mask(masks[i]^));
            }
            i += 1;
        }
    }

    pub fn glyph_run(self~, origin: zui_abi.PointF, glyph_start: i64, glyph_count: i64, c: zui_abi.LinearRgba) {
        self.ops.push(DrawOp.GlyphRun(GlyphRunOp {
            origin: origin,
            glyph_start: glyph_start,
            glyph_count: glyph_count,
            color: c,
        }));
    }

    pub fn append_glyph_run(self~, origin: zui_abi.PointF, glyphs_in: [zui_abi.PlacedGlyph]^, c: zui_abi.LinearRgba) {
        let start = self.glyphs.len();
        var i: i64 = 0;
        while i < glyphs_in.len() {
            self.glyphs.push(glyphs_in[i]);
            i += 1;
        }
        self.glyph_run(origin, start, glyphs_in.len(), c);
    }

    pub fn line(self~, p0: zui_abi.PointF, p1: zui_abi.PointF, width: f64, c: zui_abi.LinearRgba) {
        self.ops.push(DrawOp.Line(LineOp { p0: p0, p1: p1, width: width, color: c }));
    }

    pub fn image_rect(self~, dst: zui_abi.RectF, src_uv: zui_abi.RectF, image_id: u64, tint: zui_abi.LinearRgba) {
        self.ops.push(DrawOp.ImageRect(ImageRectOp { dst: dst, src_uv: src_uv, image_id: image_id, tint: tint }));
    }

    pub fn external_surface(
        self~,
        dst: zui_abi.RectF,
        surface: zui_abi.SurfaceId,
        device: zui_abi.DeviceId,
        rev: u64,
        premul: bool
    ) {
        self.ops.push(DrawOp.ExternalSurface(ExternalSurfaceOp {
            dst: dst,
            surface: surface,
            device: device,
            rev: rev,
            premul: premul,
        }));
    }

    pub fn push_clip(self~, rect: zui_abi.RectF, radii: zui_abi.CornerRadiiF) {
        self.ops.push(DrawOp.PushClip(ClipRectOp { rect: rect, radii: radii }));
    }

    pub fn pop_clip(self~) {
        self.ops.push(DrawOp.PopClip);
    }

    pub fn push_transform(self~, transform: zui_abi.Transform2D) {
        self.ops.push(DrawOp.PushTransform(transform));
    }

    pub fn pop_transform(self~) {
        self.ops.push(DrawOp.PopTransform);
    }

    pub fn push_opacity_group(self~, bounds: zui_abi.RectF, opacity: f32) {
        self.ops.push(DrawOp.PushOpacityGroup(OpacityGroupOp {
            bounds: bounds,
            opacity: zui_abi.f32_clamp(opacity, 0.0f32, 1.0f32),
        }));
    }

    pub fn pop_opacity_group(self~) {
        self.ops.push(DrawOp.PopOpacityGroup);
    }

    // High-throughput direct batch append for timeline/chart primitives without widget nodes.
    pub fn append_rect_batch(self~, instances: [RectInstance]^) {
        let count = instances.len();
        if count <= 0 { return; }
        let _ = self.ops.reserve(self.ops.len() + count);
        var i: i64 = 0;
        while i < count {
            let inst = instances[i];
            self.ops.push(DrawOp.FillRect(FillRectOp {
                rect: inst.rect,
                radii: inst.radii,
                color: inst.color,
            }));
            i += 1;
        }
    }

    // Record a reusable fragment boundary within this DrawList.
    pub fn begin_fragment(self~, id: u64, rev: u64, local_bounds: zui_abi.RectF) -> i64 {
        let frag_idx = self.fragments.len();
        self.fragments.push(DrawFragment {
            id: id,
            rev: rev,
            local_bounds: local_bounds,
            op_start: self.ops.len(),
            op_count: 0,
            glyph_start: self.glyphs.len(),
            glyph_count: 0,
        });
        return frag_idx;
    }

    pub fn end_fragment(self~, frag_idx: i64) {
        if frag_idx < 0 || frag_idx >= self.fragments.len() { return; }
        let cur_ops = self.ops.len();
        let cur_glyphs = self.glyphs.len();
        let fs = self.fragments.as_mut_slice();
        fs[frag_idx].op_count = cur_ops - fs[frag_idx].op_start;
        fs[frag_idx].glyph_count = cur_glyphs - fs[frag_idx].glyph_start;
    }

    // Replay a previously recorded fragment slice inside this DrawList at an offset.
    pub fn replay_fragment(self~, frag: DrawFragment, offset: zui_abi.PointF) {
        if frag.op_count <= 0 { return; }
        let needs_tx = offset.x != 0.0 || offset.y != 0.0;
        if needs_tx {
            self.push_transform(zui_abi.Transform2D.translate(offset.x, offset.y));
        }
        var copied: Vec<DrawOp> = Vec.new();
        let ops_slice = self.ops.as_slice();
        let end = zui_abi.i64_min(ops_slice.len(), frag.op_start + frag.op_count);
        var i = frag.op_start;
        while i < end {
            copied.push(ops_slice[i]);
            i += 1;
        }
        let cs = copied.as_slice();
        var j: i64 = 0;
        while j < cs.len() {
            self.ops.push(cs[j]);
            j += 1;
        }
        if needs_tx {
            self.pop_transform();
        }
    }

    // Append an externally owned reusable DrawFragment at an offset, rebasing glyph indices.
    pub fn append_owned_fragment(self~, frag: OwnedDrawFragment^, offset: zui_abi.PointF) {
        let frag_ops = frag.ops.as_slice();
        if frag_ops.len() == 0 { return; }
        let glyph_base = self.glyphs.len();
        let frag_glyphs = frag.glyphs.as_slice();
        var g: i64 = 0;
        while g < frag_glyphs.len() {
            self.glyphs.push(frag_glyphs[g]);
            g += 1;
        }
        let needs_tx = offset.x != 0.0 || offset.y != 0.0;
        if needs_tx {
            self.push_transform(zui_abi.Transform2D.translate(offset.x, offset.y));
        }
        var i: i64 = 0;
        while i < frag_ops.len() {
            let op = frag_ops[i];
            op match {
                DrawOp.GlyphRun(run) => {
                    self.ops.push(DrawOp.GlyphRun(GlyphRunOp {
                        origin: run.origin,
                        glyph_start: run.glyph_start + glyph_base,
                        glyph_count: run.glyph_count,
                        color: run.color,
                    }));
                }
                _ => {
                    self.ops.push(op);
                }
            };
            i += 1;
        }
        if needs_tx {
            self.pop_transform();
        }
    }

    pub fn copy_masks_from(self~, src: DrawList^) {
        let ms = src.masks.as_slice();
        var i: i64 = 0;
        while i < ms.len() {
            self.masks.push(clone_glyph_mask(ms[i]^));
            i += 1;
        }
    }
}

fn has_glyph_demand(
    demands: [zui_abi.GlyphRasterDemand]^,
    font: zui_abi.FontFaceId,
    glyph_id: u32,
    pixel_size_q4: u32
) -> bool {
    var i: i64 = 0;
    while i < demands.len() {
        if zui_abi.glyph_raster_key_eq(
            demands[i].font, demands[i].glyph_id, demands[i].pixel_size_q4,
            font, glyph_id, pixel_size_q4
        ) {
            return true;
        }
        i += 1;
    }
    return false;
}

// Walk `list.ops` maintaining the exact `PushTransform`/`PopTransform` stack and collect
// deduplicated physical-size `(font, glyph_id, pixel_size_q4)` glyph raster demands not yet in `list.masks`.
pub fn collect_glyph_raster_demands(
    list: DrawList^,
    surface_scale: f64
) -> Vec<zui_abi.GlyphRasterDemand> {
    var demands: Vec<zui_abi.GlyphRasterDemand> = Vec.new();
    var tx_stack: Vec<zui_abi.Transform2D> = Vec.new();
    tx_stack.push(zui_abi.Transform2D.identity());

    let ops = list.ops.as_slice();
    let glyphs = list.glyphs.as_slice();
    var i: i64 = 0;
    while i < ops.len() {
        let active_tx = tx_stack.as_slice()[tx_stack.len() - 1];
        let op = ops[i];
        op match {
            DrawOp.PushTransform(t) => {
                tx_stack.push(active_tx.mul(t));
            }
            DrawOp.PopTransform() => {
                if tx_stack.len() > 1 {
                    let _ = tx_stack.pop();
                }
            }
            DrawOp.GlyphRun(gop) => {
                let start = zui_abi.i64_max(0, gop.glyph_start);
                let end = zui_abi.i64_min(glyphs.len(), gop.glyph_start + gop.glyph_count);
                var gi = start;
                while gi < end {
                    let g = glyphs[gi];
                    if g.font.is_valid()
                        && g.codepoint != 32u32
                        && g.codepoint != 9u32
                        && g.codepoint != 10u32
                        && g.codepoint != 13u32
                    {
                        let eff_px = zui_abi.effective_glyph_pixel_size(g.font_size_px, surface_scale, active_tx);
                        let eff_q4 = zui_abi.quantize_glyph_pixel_size_q4(eff_px);
                        if list.find_mask_index(g.font, g.glyph_id, eff_q4) < 0
                            && !has_glyph_demand(demands.as_slice(), g.font, g.glyph_id, eff_q4)
                        {
                            demands.push(zui_abi.GlyphRasterDemand {
                                font: g.font,
                                glyph_id: g.glyph_id,
                                codepoint: g.codepoint,
                                pixel_size_px: eff_px,
                                pixel_size_q4: eff_q4,
                            });
                        }
                    }
                    gi += 1;
                }
            }
            _ => {}
        };
        i += 1;
    }
    return demands;
}

// ============================================================================
// Part 2: Formal Linear-Light Premultiplied Software Rasterizer (v0.6.2 §5.4 + GM #4)
// ============================================================================

struct ClipEntry {
    rect_px: zui_abi.RectI,
    has_radii: bool,
    box_px: zui_abi.RectI,
    radii_px: zui_abi.CornerRadiiF,
}

struct OpacityLayer {
    bounds_px: zui_abi.RectI,
    opacity: f32,
    pixels: Vec<f32>,
}

pub struct SoftwareSurface {
    pub width: i64,
    pub height: i64,
    pub scale: f64,
    pub surface_id: zui_abi.SurfaceId,
    pub env_rev: u64,
    pub credential: zui_abi.FrameCredential,
    pub linear_pixels: Vec<f32>,
}

fn rounded_box_sdf(px: f64, py: f64, box_px: zui_abi.RectI, radii: zui_abi.CornerRadiiF) -> f64 {
    let w = f64(box_px.w);
    let h = f64(box_px.h);
    let cx = f64(box_px.x) + w * 0.5;
    let cy = f64(box_px.y) + h * 0.5;
    let dx = px - cx;
    let dy = py - cy;
    let hx = w * 0.5;
    let hy = h * 0.5;
    let max_r = zui_abi.f64_min(hx, hy);

    var r = 0.0;
    if dx < 0.0 && dy < 0.0 {
        r = radii.tl;
    } else if dx >= 0.0 && dy < 0.0 {
        r = radii.tr;
    } else if dx >= 0.0 && dy >= 0.0 {
        r = radii.br;
    } else {
        r = radii.bl;
    }
    r = zui_abi.f64_clamp(r, 0.0, max_r);

    let qx = zui_abi.f64_abs(dx) - (hx - r);
    let qy = zui_abi.f64_abs(dy) - (hy - r);
    let ox = zui_abi.f64_max(qx, 0.0);
    let oy = zui_abi.f64_max(qy, 0.0);
    let outside = zui_abi.f64_sqrt(ox * ox + oy * oy);
    let inside = zui_abi.f64_min(zui_abi.f64_max(qx, qy), 0.0);
    return outside + inside - r;
}

fn sdf_to_coverage(sd: f64) -> f32 {
    return f32(zui_abi.f64_clamp(0.5 - sd, 0.0, 1.0));
}

fn scale_radii_px(radii: zui_abi.CornerRadiiF, scale: f64) -> zui_abi.CornerRadiiF {
    let s = if scale > 0.0 { scale } else { 1.0 };
    return zui_abi.CornerRadiiF {
        tl: zui_abi.f64_max(0.0, radii.tl * s),
        tr: zui_abi.f64_max(0.0, radii.tr * s),
        br: zui_abi.f64_max(0.0, radii.br * s),
        bl: zui_abi.f64_max(0.0, radii.bl * s),
    };
}

fn point_to_segment_dist(px: f64, py: f64, ax: f64, ay: f64, bx: f64, by: f64) -> f64 {
    let vx = bx - ax;
    let vy = by - ay;
    let wx = px - ax;
    let wy = py - ay;
    let len_sq = vx * vx + vy * vy;
    var t = 0.0;
    if len_sq > 0.0000001 {
        t = zui_abi.f64_clamp((wx * vx + wy * vy) / len_sq, 0.0, 1.0);
    }
    let cx = ax + t * vx;
    let cy = ay + t * vy;
    let dx = px - cx;
    let dy = py - cy;
    return zui_abi.f64_sqrt(dx * dx + dy * dy);
}

fn blend_into_buffer(buf: [f32]~, buf_w: i64, x: i64, y: i64, src: zui_abi.LinearRgba) {
    if src.a <= 0.0f32 && src.r <= 0.0f32 && src.g <= 0.0f32 && src.b <= 0.0f32 {
        return;
    }
    let idx = (y * buf_w + x) * 4;
    let dst = zui_abi.LinearRgba {
        r: buf[idx],
        g: buf[idx + 1],
        b: buf[idx + 2],
        a: buf[idx + 3],
    };
    let out = src.over(dst);
    buf[idx] = out.r;
    buf[idx + 1] = out.g;
    buf[idx + 2] = out.b;
    buf[idx + 3] = out.a;
}

fn eval_clip_coverage(clips: [ClipEntry]^, px: f64, py: f64) -> f32 {
    var cov: f32 = 1.0f32;
    var i: i64 = 0;
    while i < clips.len() {
        let entry = clips[i];
        if entry.has_radii {
            let sd = rounded_box_sdf(px, py, entry.box_px, entry.radii_px);
            cov = cov * sdf_to_coverage(sd);
            if cov <= 0.0001f32 {
                return 0.0f32;
            }
        }
        i += 1;
    }
    return cov;
}

fn has_any_rounded_clip(clips: [ClipEntry]^) -> bool {
    var i: i64 = 0;
    while i < clips.len() {
        if clips[i].has_radii { return true; }
        i += 1;
    }
    return false;
}

fn blend_active_target(
    main_pixels: Vec<f32>~,
    main_w: i64,
    main_h: i64,
    layers: Vec<OpacityLayer>~,
    x: i64,
    y: i64,
    src: zui_abi.LinearRgba
) {
    let n_layers = layers.len();
    if n_layers > 0 {
        let ls = layers.as_mut_slice();
        let top = ls[n_layers - 1]~;
        let lx = x - top.bounds_px.x;
        let ly = y - top.bounds_px.y;
        if lx >= 0 && lx < top.bounds_px.w && ly >= 0 && ly < top.bounds_px.h {
            blend_into_buffer(top.pixels.as_mut_slice(), top.bounds_px.w, lx, ly, src);
        }
    } else {
        if x >= 0 && x < main_w && y >= 0 && y < main_h {
            blend_into_buffer(main_pixels.as_mut_slice(), main_w, x, y, src);
        }
    }
}

fn raster_fill_rect(
    main_pixels: Vec<f32>~,
    main_w: i64,
    main_h: i64,
    scale: f64,
    layers: Vec<OpacityLayer>~,
    clips: [ClipEntry]^,
    active_clip: zui_abi.RectI,
    tx: zui_abi.Transform2D,
    op: FillRectOp
) {
    if op.rect.is_empty() { return; }
    // GM Rule #4: Transform to world space, then snap parent-accumulated edges to physical pixels.
    let world_rect = tx.apply_rect_bounds(op.rect);
    let phys_rect = zui_abi.snap_rect_physical(world_rect, scale);
    let draw_rect = phys_rect.intersect(active_clip);
    if draw_rect.is_empty() { return; }

    let eff_scale = scale * zui_abi.f64_max(zui_abi.f64_abs(tx.m00), zui_abi.f64_abs(tx.m11));
    let radii_px = scale_radii_px(op.radii, eff_scale);
    let is_sharp = radii_px.is_zero();
    let rounded_clip = has_any_rounded_clip(clips);

    var y = draw_rect.y;
    let y_end = draw_rect.bottom();
    let x_start = draw_rect.x;
    let x_end = draw_rect.right();
    while y < y_end {
        var x = x_start;
        while x < x_end {
            var cov: f32 = 1.0f32;
            if !is_sharp {
                let sd = rounded_box_sdf(f64(x) + 0.5, f64(y) + 0.5, phys_rect, radii_px);
                cov = sdf_to_coverage(sd);
            }
            if rounded_clip && cov > 0.0f32 {
                cov = cov * eval_clip_coverage(clips, f64(x) + 0.5, f64(y) + 0.5);
            }
            if cov > 0.0f32 {
                blend_active_target(main_pixels, main_w, main_h, layers, x, y, op.color.scale_alpha(cov));
            }
            x += 1;
        }
        y += 1;
    }
}

fn raster_stroke_rect(
    main_pixels: Vec<f32>~,
    main_w: i64,
    main_h: i64,
    scale: f64,
    layers: Vec<OpacityLayer>~,
    clips: [ClipEntry]^,
    active_clip: zui_abi.RectI,
    tx: zui_abi.Transform2D,
    op: StrokeRectOp
) {
    if op.rect.is_empty() || op.width <= 0.0 { return; }
    let world_rect = tx.apply_rect_bounds(op.rect);
    let phys_rect = zui_abi.snap_rect_physical(world_rect, scale);
    let draw_rect = phys_rect.intersect(active_clip);
    if draw_rect.is_empty() { return; }

    let eff_scale = scale * zui_abi.f64_max(zui_abi.f64_abs(tx.m00), zui_abi.f64_abs(tx.m11));
    let stroke_px = zui_abi.snap_stroke_physical(op.width, eff_scale);
    let sw = f64(stroke_px);
    let radii_px = scale_radii_px(op.radii, eff_scale);
    let is_sharp = radii_px.is_zero();
    let rounded_clip = has_any_rounded_clip(clips);

    var y = draw_rect.y;
    let y_end = draw_rect.bottom();
    let x_start = draw_rect.x;
    let x_end = draw_rect.right();
    while y < y_end {
        var x = x_start;
        while x < x_end {
            var cov: f32 = 0.0f32;
            if is_sharp {
                let on_edge = x < phys_rect.x + stroke_px
                    || x >= phys_rect.right() - stroke_px
                    || y < phys_rect.y + stroke_px
                    || y >= phys_rect.bottom() - stroke_px;
                if on_edge { cov = 1.0f32; }
            } else {
                let sd_outer = rounded_box_sdf(f64(x) + 0.5, f64(y) + 0.5, phys_rect, radii_px);
                let sd_inner = sd_outer + sw;
                let outer_cov = sdf_to_coverage(sd_outer);
                let inner_cov = sdf_to_coverage(sd_inner);
                cov = zui_abi.f32_clamp(outer_cov - inner_cov, 0.0f32, 1.0f32);
            }
            if rounded_clip && cov > 0.0f32 {
                cov = cov * eval_clip_coverage(clips, f64(x) + 0.5, f64(y) + 0.5);
            }
            if cov > 0.0f32 {
                blend_active_target(main_pixels, main_w, main_h, layers, x, y, op.color.scale_alpha(cov));
            }
            x += 1;
        }
        y += 1;
    }
}

fn raster_line(
    main_pixels: Vec<f32>~,
    main_w: i64,
    main_h: i64,
    scale: f64,
    layers: Vec<OpacityLayer>~,
    clips: [ClipEntry]^,
    active_clip: zui_abi.RectI,
    tx: zui_abi.Transform2D,
    op: LineOp
) {
    if op.width <= 0.0 { return; }
    let eff_scale = if scale > 0.0 { scale } else { 1.0 };
    let wp0 = tx.apply_point(op.p0);
    let wp1 = tx.apply_point(op.p1);
    let ax = wp0.x * eff_scale;
    let ay = wp0.y * eff_scale;
    let bx = wp1.x * eff_scale;
    let by = wp1.y * eff_scale;

    let half_w = zui_abi.f64_max(0.5, op.width * eff_scale * 0.5);
    let pad = half_w + 1.5;
    let min_x = i64(zui_abi.f64_floor(zui_abi.f64_min(ax, bx) - pad));
    let min_y = i64(zui_abi.f64_floor(zui_abi.f64_min(ay, by) - pad));
    let max_x = i64(zui_abi.f64_ceil(zui_abi.f64_max(ax, bx) + pad));
    let max_y = i64(zui_abi.f64_ceil(zui_abi.f64_max(ay, by) + pad));
    let bounds = zui_abi.RectI.new(min_x, min_y, max_x - min_x, max_y - min_y).intersect(active_clip);
    if bounds.is_empty() { return; }

    let rounded_clip = has_any_rounded_clip(clips);
    var y = bounds.y;
    let y_end = bounds.bottom();
    while y < y_end {
        var x = bounds.x;
        let x_end = bounds.right();
        while x < x_end {
            let px = f64(x) + 0.5;
            let py = f64(y) + 0.5;
            let dist = point_to_segment_dist(px, py, ax, ay, bx, by);
            var cov = f32(zui_abi.f64_clamp(half_w + 0.5 - dist, 0.0, 1.0));
            if rounded_clip && cov > 0.0f32 {
                cov = cov * eval_clip_coverage(clips, px, py);
            }
            if cov > 0.0f32 {
                blend_active_target(main_pixels, main_w, main_h, layers, x, y, op.color.scale_alpha(cov));
            }
            x += 1;
        }
        y += 1;
    }
}

fn blit_glyph_mask(
    main_pixels: Vec<f32>~,
    main_w: i64,
    main_h: i64,
    layers: Vec<OpacityLayer>~,
    clips: [ClipEntry]^,
    active_clip: zui_abi.RectI,
    dst_x: i64,
    dst_y: i64,
    mask: zui_abi.GlyphMask^,
    c: zui_abi.LinearRgba
) {
    if mask.width <= 0 || mask.height <= 0 { return; }
    let px_slice = mask.pixels.as_slice();
    if px_slice.len() < mask.width * mask.height { return; }
    let rounded_clip = has_any_rounded_clip(clips);

    var my: i64 = 0;
    while my < mask.height {
        let sy = dst_y + my;
        if sy >= active_clip.y && sy < active_clip.bottom() {
            var mx: i64 = 0;
            while mx < mask.width {
                let sx = dst_x + mx;
                if sx >= active_clip.x && sx < active_clip.right() {
                    let alpha_u8 = px_slice[my * mask.width + mx];
                    if alpha_u8 > 0u8 {
                        var cov = f32(f64(alpha_u8) / 255.0);
                        if rounded_clip {
                            cov = cov * eval_clip_coverage(clips, f64(sx) + 0.5, f64(sy) + 0.5);
                        }
                        if cov > 0.0f32 {
                            blend_active_target(main_pixels, main_w, main_h, layers, sx, sy, c.scale_alpha(cov));
                        }
                    }
                }
                mx += 1;
            }
        }
        my += 1;
    }
}

fn find_mask_in_slice(masks: [zui_abi.GlyphMask]^, font: zui_abi.FontFaceId, glyph_id: u32, pixel_size_q4: u32) -> i64 {
    var i: i64 = 0;
    while i < masks.len() {
        if zui_abi.glyph_raster_key_eq(
            masks[i].font, masks[i].glyph_id, masks[i].pixel_size_q4,
            font, glyph_id, pixel_size_q4
        ) {
            return i;
        }
        i += 1;
    }
    return -1;
}

fn raster_glyph_run(
    main_pixels: Vec<f32>~,
    main_w: i64,
    main_h: i64,
    scale: f64,
    layers: Vec<OpacityLayer>~,
    clips: [ClipEntry]^,
    active_clip: zui_abi.RectI,
    tx: zui_abi.Transform2D,
    list: DrawList^,
    extra_masks: [zui_abi.GlyphMask]^,
    op: GlyphRunOp
) {
    if op.glyph_count <= 0 { return; }
    let glyphs = list.glyphs.as_slice();
    let list_masks = list.masks.as_slice();
    let start = zui_abi.i64_max(0, op.glyph_start);
    let end = zui_abi.i64_min(glyphs.len(), op.glyph_start + op.glyph_count);

    var i = start;
    while i < end {
        let g = glyphs[i];
        let world_pt = tx.apply_point(zui_abi.PointF.new(op.origin.x + g.x, op.origin.y + g.y));
        let base_x = zui_abi.snap_edge(world_pt.x, scale);
        let base_y = zui_abi.snap_edge(world_pt.y, scale);
        let eff_px_q4 = zui_abi.effective_glyph_pixel_size_q4(g.font_size_px, scale, tx);

        let idx_local = find_mask_in_slice(list_masks, g.font, g.glyph_id, eff_px_q4);
        if idx_local >= 0 {
            let mask_ref = list_masks[idx_local]^;
            blit_glyph_mask(
                main_pixels, main_w, main_h, layers, clips, active_clip,
                base_x + mask_ref.bearing_x, base_y - mask_ref.bearing_y, mask_ref, op.color
            );
        } else {
            let idx_ext = find_mask_in_slice(extra_masks, g.font, g.glyph_id, eff_px_q4);
            if idx_ext >= 0 {
                let mask_ref = extra_masks[idx_ext]^;
                blit_glyph_mask(
                    main_pixels, main_w, main_h, layers, clips, active_clip,
                    base_x + mask_ref.bearing_x, base_y - mask_ref.bearing_y, mask_ref, op.color
                );
            }
        }
        i += 1;
    }
}

fn raster_external_surface_placeholder(
    main_pixels: Vec<f32>~,
    main_w: i64,
    main_h: i64,
    scale: f64,
    layers: Vec<OpacityLayer>~,
    clips: [ClipEntry]^,
    active_clip: zui_abi.RectI,
    tx: zui_abi.Transform2D,
    op: ExternalSurfaceOp
) {
    if op.dst.is_empty() { return; }
    let world_rect = tx.apply_rect_bounds(op.dst);
    let phys_rect = zui_abi.snap_rect_physical(world_rect, scale);
    let draw_rect = phys_rect.intersect(active_clip);
    if draw_rect.is_empty() { return; }

    let light_tile = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(92u8, 108u8, 132u8));
    let dark_tile = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(44u8, 52u8, 66u8));
    let border_col = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(160u8, 196u8, 255u8));
    let rounded_clip = has_any_rounded_clip(clips);

    var y = draw_rect.y;
    let y_end = draw_rect.bottom();
    while y < y_end {
        var x = draw_rect.x;
        let x_end = draw_rect.right();
        while x < x_end {
            let on_border = x == phys_rect.x || x == phys_rect.right() - 1
                || y == phys_rect.y || y == phys_rect.bottom() - 1;
            let checker = (((x - phys_rect.x) / 8) + ((y - phys_rect.y) / 8)) % 2 == 0;
            var col = if on_border { border_col } else if checker { light_tile } else { dark_tile };
            if rounded_clip {
                let cov = eval_clip_coverage(clips, f64(x) + 0.5, f64(y) + 0.5);
                col = col.scale_alpha(cov);
            }
            blend_active_target(main_pixels, main_w, main_h, layers, x, y, col);
            x += 1;
        }
        y += 1;
    }
}

fn push_ascii_decimal(out: Vec<u8>~, value: i64) {
    let dec = std_int.format_i64(value);
    var i: i64 = 0;
    while i < dec.len {
        out.push(dec.bytes[i]);
        i += 1;
    }
}

impl SoftwareSurface {
    pub fn new(width: i64, height: i64, scale: f64, surface_id: zui_abi.SurfaceId) -> SoftwareSurface {
        let w = zui_abi.i64_max(0, width);
        let h = zui_abi.i64_max(0, height);
        let eff_scale = if scale > 0.0 { scale } else { 1.0 };
        let total = w * h * 4;
        var pixels: Vec<f32> = Vec.new();
        if total > 0 {
            let _ = pixels.reserve(total);
            var i: i64 = 0;
            while i < total {
                pixels.push(0.0f32);
                i += 1;
            }
        }
        return SoftwareSurface {
            width: w,
            height: h,
            scale: eff_scale,
            surface_id: surface_id,
            env_rev: 0u64,
            credential: zui_abi.FrameCredential.none(),
            linear_pixels: pixels,
        };
    }

    pub fn new_for_env(
        width: i64,
        height: i64,
        scale: f64,
        surface_id: zui_abi.SurfaceId,
        env_rev: u64,
    ) -> SoftwareSurface {
        var surf = SoftwareSurface.new(width, height, scale, surface_id);
        surf.env_rev = env_rev;
        return surf;
    }

    pub fn new_with_credential(
        width: i64,
        height: i64,
        scale: f64,
        cred: zui_abi.FrameCredential,
    ) -> SoftwareSurface {
        var surf = SoftwareSurface.new(width, height, scale, cred.surface);
        surf.bind_credential(cred);
        return surf;
    }

    pub fn bind_env_rev(self~, env_rev: u64) {
        self.env_rev = env_rev;
    }

    pub fn bind_credential(self~, cred: zui_abi.FrameCredential) {
        self.credential = cred;
        if cred.valid {
            self.surface_id = cred.surface;
            self.env_rev = cred.env_rev;
            if cred.scale > 0.0 {
                self.scale = cred.scale;
            }
        }
    }

    pub fn clear(self~, c: zui_abi.LinearRgba) {
        let buf = self.linear_pixels.as_mut_slice();
        let count = self.width * self.height;
        var i: i64 = 0;
        while i < count {
            let idx = i * 4;
            buf[idx] = c.r;
            buf[idx + 1] = c.g;
            buf[idx + 2] = c.b;
            buf[idx + 3] = c.a;
            i += 1;
        }
    }

    pub fn get_linear(self^, x: i64, y: i64) -> zui_abi.LinearRgba {
        if x < 0 || x >= self.width || y < 0 || y >= self.height {
            return zui_abi.LinearRgba.transparent();
        }
        let buf = self.linear_pixels.as_slice();
        let idx = (y * self.width + x) * 4;
        return zui_abi.LinearRgba {
            r: buf[idx],
            g: buf[idx + 1],
            b: buf[idx + 2],
            a: buf[idx + 3],
        };
    }

    pub fn set_linear(self~, x: i64, y: i64, c: zui_abi.LinearRgba) {
        if x < 0 || x >= self.width || y < 0 || y >= self.height { return; }
        let buf = self.linear_pixels.as_mut_slice();
        let idx = (y * self.width + x) * 4;
        buf[idx] = c.r;
        buf[idx + 1] = c.g;
        buf[idx + 2] = c.b;
        buf[idx + 3] = c.a;
    }

    pub fn get_srgb8(self^, x: i64, y: i64) -> zui_abi.Srgb8 {
        return self.get_linear(x, y).to_srgb8_straight();
    }

    pub fn rasterize(self~, list: DrawList^) {
        let empty_masks: Vec<zui_abi.GlyphMask> = Vec.new();
        self.rasterize_with_masks(list, empty_masks.as_slice());
    }

    pub fn rasterize_with_masks(self~, list: DrawList^, extra_masks: [zui_abi.GlyphMask]^) {
        if self.width <= 0 || self.height <= 0 { return; }
        let full_bounds = zui_abi.RectI.new(0, 0, self.width, self.height);

        var clip_stack: Vec<ClipEntry> = Vec.new();
        clip_stack.push(ClipEntry {
            rect_px: full_bounds,
            has_radii: false,
            box_px: full_bounds,
            radii_px: zui_abi.CornerRadiiF.zero(),
        });

        var tx_stack: Vec<zui_abi.Transform2D> = Vec.new();
        tx_stack.push(zui_abi.Transform2D.identity());

        var layers: Vec<OpacityLayer> = Vec.new();

        let ops = list.ops.as_slice();
        var i: i64 = 0;
        while i < ops.len() {
            let active_clip = clip_stack.as_slice()[clip_stack.len() - 1].rect_px;
            let active_tx = tx_stack.as_slice()[tx_stack.len() - 1];
            let op = ops[i];

            op match {
                DrawOp.FillRect(fop) => {
                    raster_fill_rect(
                        self.linear_pixels~, self.width, self.height, self.scale,
                        layers~, clip_stack.as_slice(), active_clip, active_tx, fop
                    );
                }
                DrawOp.StrokeRect(sop) => {
                    raster_stroke_rect(
                        self.linear_pixels~, self.width, self.height, self.scale,
                        layers~, clip_stack.as_slice(), active_clip, active_tx, sop
                    );
                }
                DrawOp.GlyphRun(gop) => {
                    raster_glyph_run(
                        self.linear_pixels~, self.width, self.height, self.scale,
                        layers~, clip_stack.as_slice(), active_clip, active_tx, list, extra_masks, gop
                    );
                }
                DrawOp.Line(lop) => {
                    raster_line(
                        self.linear_pixels~, self.width, self.height, self.scale,
                        layers~, clip_stack.as_slice(), active_clip, active_tx, lop
                    );
                }
                DrawOp.ImageRect(iop) => {
                    // Software fallback renders tinted rect into linear surface.
                    raster_fill_rect(
                        self.linear_pixels~, self.width, self.height, self.scale,
                        layers~, clip_stack.as_slice(), active_clip, active_tx,
                        FillRectOp { rect: iop.dst, radii: zui_abi.CornerRadiiF.zero(), color: iop.tint }
                    );
                }
                DrawOp.ExternalSurface(eop) => {
                    raster_external_surface_placeholder(
                        self.linear_pixels~, self.width, self.height, self.scale,
                        layers~, clip_stack.as_slice(), active_clip, active_tx, eop
                    );
                }
                DrawOp.PushClip(cop) => {
                    let world_clip = active_tx.apply_rect_bounds(cop.rect);
                    let phys_clip = zui_abi.snap_rect_physical(world_clip, self.scale);
                    let intersected = active_clip.intersect(phys_clip);
                    let eff_scale = self.scale * zui_abi.f64_max(zui_abi.f64_abs(active_tx.m00), zui_abi.f64_abs(active_tx.m11));
                    let radii_px = scale_radii_px(cop.radii, eff_scale);
                    clip_stack.push(ClipEntry {
                        rect_px: intersected,
                        has_radii: !radii_px.is_zero(),
                        box_px: phys_clip,
                        radii_px: radii_px,
                    });
                }
                DrawOp.PopClip() => {
                    if clip_stack.len() > 1 {
                        let _ = clip_stack.pop();
                    }
                }
                DrawOp.PushTransform(t) => {
                    tx_stack.push(active_tx.mul(t));
                }
                DrawOp.PopTransform() => {
                    if tx_stack.len() > 1 {
                        let _ = tx_stack.pop();
                    }
                }
                DrawOp.PushOpacityGroup(og) => {
                    // v0.6.2 §5.4 Semantic Opacity Isolation Group:
                    // Allocate a transparent offscreen linear buffer for the group's bounds
                    // so children blend at full opacity inside and composite ONCE on pop.
                    var layer_bounds = active_clip;
                    if !og.bounds.is_empty() {
                        let world_b = active_tx.apply_rect_bounds(og.bounds);
                        let phys_b = zui_abi.snap_rect_physical(world_b, self.scale);
                        layer_bounds = phys_b.intersect(active_clip);
                    }
                    let total = layer_bounds.w * layer_bounds.h * 4;
                    var layer_px: Vec<f32> = Vec.new();
                    if total > 0 {
                        let _ = layer_px.reserve(total);
                        var k: i64 = 0;
                        while k < total {
                            layer_px.push(0.0f32);
                            k += 1;
                        }
                    }
                    layers.push(OpacityLayer {
                        bounds_px: layer_bounds,
                        opacity: zui_abi.f32_clamp(og.opacity, 0.0f32, 1.0f32),
                        pixels: layer_px,
                    });
                }
                DrawOp.PopOpacityGroup() => {
                    layers.pop() match {
                        Option.None() => {}
                        Option.Some(layer) => {
                            let lbuf = layer.pixels.as_slice();
                            let lw = layer.bounds_px.w;
                            let lh = layer.bounds_px.h;
                            let op_alpha = layer.opacity;
                            var ly: i64 = 0;
                            while ly < lh {
                                var lx: i64 = 0;
                                while lx < lw {
                                    let idx = (ly * lw + lx) * 4;
                                    let src = zui_abi.LinearRgba {
                                        r: lbuf[idx],
                                        g: lbuf[idx + 1],
                                        b: lbuf[idx + 2],
                                        a: lbuf[idx + 3],
                                    }.scale_alpha(op_alpha);
                                    if src.a > 0.0f32 || src.r > 0.0f32 || src.g > 0.0f32 || src.b > 0.0f32 {
                                        blend_active_target(
                                            self.linear_pixels~, self.width, self.height, layers~,
                                            layer.bounds_px.x + lx, layer.bounds_px.y + ly, src
                                        );
                                    }
                                    lx += 1;
                                }
                                ly += 1;
                            }
                        }
                    };
                }
            };
            i += 1;
        }
    }

    // Export linear premultiplied pixels to straight sRGB8 RGBA bytes (4 bytes/pixel).
    pub fn to_srgb8_rgba(self^) -> Vec<u8> {
        let count = self.width * self.height;
        var out: Vec<u8> = Vec.new();
        if count <= 0 { return out; }
        let _ = out.reserve(count * 4);
        let buf = self.linear_pixels.as_slice();
        var i: i64 = 0;
        while i < count {
            let idx = i * 4;
            let px = zui_abi.LinearRgba {
                r: buf[idx],
                g: buf[idx + 1],
                b: buf[idx + 2],
                a: buf[idx + 3],
            }.to_srgb8_straight();
            out.push(px.r);
            out.push(px.g);
            out.push(px.b);
            out.push(px.a);
            i += 1;
        }
        return out;
    }

    // Export top-down BGRA8 bytes for Win32 StretchDIBits / Wayland WL_SHM_FORMAT_ARGB8888.
    pub fn to_bgra8(self^) -> Vec<u8> {
        let count = self.width * self.height;
        var out: Vec<u8> = Vec.new();
        if count <= 0 { return out; }
        let _ = out.reserve(count * 4);
        let buf = self.linear_pixels.as_slice();
        var i: i64 = 0;
        while i < count {
            let idx = i * 4;
            let px = zui_abi.LinearRgba {
                r: buf[idx],
                g: buf[idx + 1],
                b: buf[idx + 2],
                a: buf[idx + 3],
            }.to_srgb8_straight();
            out.push(px.b);
            out.push(px.g);
            out.push(px.r);
            out.push(px.a);
            i += 1;
        }
        return out;
    }

    // Deterministic 64-bit FNV-1a checksum over surface dimensions and sRGB8 RGBA output.
    pub fn checksum_u64(self^) -> u64 {
        var h: u64 = 14695981039346656037u64;
        h = (h |^ u64(self.width)) *% 1099511628211u64;
        h = (h |^ u64(self.height)) *% 1099511628211u64;
        let rgba = self.to_srgb8_rgba();
        let s = rgba.as_slice();
        var i: i64 = 0;
        while i < s.len() {
            h = (h |^ u64(s[i])) *% 1099511628211u64;
            i += 1;
        }
        return h;
    }

    // Encode surface as binary PPM (P6) bytes for headless tests & replay inspector snapshots.
    pub fn encode_ppm(self^) -> Vec<u8> {
        var bytes: Vec<u8> = Vec.new();
        let _ = bytes.reserve(32 + self.width * self.height * 3);
        // Header: "P6\n<width> <height>\n255\n"
        bytes.push(80u8); // 'P'
        bytes.push(54u8); // '6'
        bytes.push(10u8); // '\n'
        push_ascii_decimal(bytes~, self.width);
        bytes.push(32u8); // ' '
        push_ascii_decimal(bytes~, self.height);
        bytes.push(10u8); // '\n'
        bytes.push(50u8); // '2'
        bytes.push(53u8); // '5'
        bytes.push(53u8); // '5'
        bytes.push(10u8); // '\n'

        let rgba = self.to_srgb8_rgba();
        let s = rgba.as_slice();
        let count = self.width * self.height;
        var i: i64 = 0;
        while i < count {
            let at = i * 4;
            bytes.push(s[at]);
            bytes.push(s[at + 1]);
            bytes.push(s[at + 2]);
            i += 1;
        }
        return bytes;
    }

    // Write inspectable P6 PPM image to disk.
    pub fn write_ppm(self^, path: [u8]^) -> ()!io.Error {
        let ppm = self.encode_ppm();
        return fs.write_bytes(path, ppm.as_slice());
    }
}
