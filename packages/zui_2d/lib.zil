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

    pub fn image_rect(self~, dst: zui_abi.RectF, src_uv: zui_abi.RectF, image_id: u64, tint: zui_abi.LinearRgba) {
        self.ops.push(DrawOp.ImageRect(ImageRectOp { dst: dst, src_uv: src_uv, image_id: image_id, tint: tint }));
    }

    pub fn image_rect_id(self~, dst: zui_abi.RectF, src_uv: zui_abi.RectF, image: ImageId, tint: zui_abi.LinearRgba) {
        self.image_rect(dst, src_uv, image.id, tint);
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

    pub fn image_rect_id(self~, dst: zui_abi.RectF, src_uv: zui_abi.RectF, image: ImageId, tint: zui_abi.LinearRgba) {
        self.image_rect(dst, src_uv, image.id, tint);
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
// Part 1.5: Pure-ZIL RGBA ImageStore, BMP/PPM Decoders & SDF Anti-Aliased Icons
// ============================================================================

pub struct ImageId {
    pub id: u64,
    pub rev: u64,
}

impl ImageId {
    pub fn invalid() -> ImageId { return ImageId { id: 0u64, rev: 0u64 }; }
    pub fn new(id: u64, rev: u64) -> ImageId { return ImageId { id: id, rev: rev }; }
    pub fn is_valid(self^) -> bool { return self.id != 0u64 && self.rev != 0u64; }
    pub fn eq(self^, other: ImageId) -> bool { return self.id == other.id && self.rev == other.rev; }
    pub fn raw_id(self^) -> u64 { return self.id; }
}

pub enum ImageFilter {
    Nearest,
    Bilinear,
}

// Tightly packed 4 bytes/px [R, G, B, A] sRGB8 color + straight alpha (0..255).
pub struct SoftwareImage {
    pub id: ImageId,
    pub width: i64,
    pub height: i64,
    pub filter: ImageFilter,
    pub rgba_srgb: Vec<u8>,
}

impl SoftwareImage {
    pub fn is_valid(self^) -> bool {
        return self.id.is_valid()
            && self.width > 0
            && self.height > 0
            && self.rgba_srgb.len() >= self.width * self.height * 4;
    }

    pub fn get_srgb8(self^, x: i64, y: i64) -> zui_abi.Srgb8 {
        if x < 0 || x >= self.width || y < 0 || y >= self.height {
            return zui_abi.Srgb8.transparent();
        }
        let s = self.rgba_srgb.as_slice();
        let idx = (y * self.width + x) * 4;
        if idx + 3 >= s.len() {
            return zui_abi.Srgb8.transparent();
        }
        return zui_abi.Srgb8.rgba(s[idx], s[idx + 1], s[idx + 2], s[idx + 3]);
    }
}

fn read_u16_le_at(buf: [u8]^, off: i64) -> u16 {
    let b0 = buf[off]:>u16;
    let b1 = buf[off + 1]:>u16;
    return b0 | (b1 << 8u16);
}

fn read_u32_le_at(buf: [u8]^, off: i64) -> u32 {
    let b0 = buf[off]:>u32;
    let b1 = buf[off + 1]:>u32;
    let b2 = buf[off + 2]:>u32;
    let b3 = buf[off + 3]:>u32;
    return b0 | (b1 << 8u32) | (b2 << 16u32) | (b3 << 24u32);
}

fn read_i32_le_at(buf: [u8]^, off: i64) -> i32 {
    let u = read_u32_le_at(buf, off);
    if u <= 2147483647u32 {
        return u:>i32;
    }
    let neg: i64 = (u:>i64) - 4294967296i64;
    return neg:>i32;
}

fn extract_bmp_masked_channel(px: u32, mask: u32, fallback: u8) -> u8 {
    if mask == 0u32 {
        return fallback;
    }
    var shift: u32 = 0u32;
    while shift < 32u32 && (((mask >> shift) & 1u32) == 0u32) {
        shift += 1u32;
    }
    let shifted_mask = mask >> shift;
    let val = (px & mask) >> shift;
    if shifted_mask == 255u32 {
        return val:>u8;
    }
    if shifted_mask == 0u32 {
        return fallback;
    }
    let scaled = ((val:>u64) * 255u64 + ((shifted_mask:>u64) / 2u64)) / (shifted_mask:>u64);
    return zui_abi.i64_clamp(scaled:>i64, 0, 255):>u8;
}

struct PpmCursor {
    pos: i64,
}

impl PpmCursor {
    fn skip_ws_and_comments(self~, data: [u8]^) {
        while self.pos < data.len() {
            let b = data[self.pos];
            if b == 32u8 || b == 9u8 || b == 10u8 || b == 13u8 {
                self.pos += 1;
            } else if b == 35u8 {
                self.pos += 1;
                while self.pos < data.len() && data[self.pos] != 10u8 {
                    self.pos += 1;
                }
            } else {
                break;
            }
        }
    }

    fn read_decimal_i64(self~, data: [u8]^) -> i64 {
        self.skip_ws_and_comments(data);
        if self.pos >= data.len() { return -1; }
        let first = data[self.pos];
        if first < 48u8 || first > 57u8 { return -1; }
        var val: i64 = 0;
        while self.pos < data.len() {
            let b = data[self.pos];
            if b < 48u8 || b > 57u8 { break; }
            if val > 1000000 { return -1; }
            val = val * 10 + i64(b - 48u8);
            self.pos += 1;
        }
        return val;
    }
}

fn rounded_box_sdf_f(px: f64, py: f64, cx: f64, cy: f64, hx: f64, hy: f64, r: f64) -> f64 {
    let max_r = zui_abi.f64_min(hx, hy);
    let cr = zui_abi.f64_clamp(r, 0.0, max_r);
    let qx = zui_abi.f64_abs(px - cx) - (hx - cr);
    let qy = zui_abi.f64_abs(py - cy) - (hy - cr);
    let ox = zui_abi.f64_max(qx, 0.0);
    let oy = zui_abi.f64_max(qy, 0.0);
    let outside = zui_abi.f64_sqrt(ox * ox + oy * oy);
    let inside = zui_abi.f64_min(zui_abi.f64_max(qx, qy), 0.0);
    return outside + inside - cr;
}

pub struct ImageStore {
    pub images: Vec<SoftwareImage>,
    pub next_id: u64,
    pub next_rev: u64,
}

impl ImageStore {
    pub fn new() -> ImageStore {
        return ImageStore {
            images: Vec.new(),
            next_id: 1u64,
            next_rev: 1u64,
        };
    }

    pub fn count(self^) -> i64 {
        return self.images.len();
    }

    pub fn find(self^, id: ImageId) -> i64 {
        if !id.is_valid() { return -1; }
        let s = self.images.as_slice();
        var i: i64 = 0;
        while i < s.len() {
            if s[i].id.eq(id) {
                return i;
            }
            i += 1;
        }
        return -1;
    }

    pub fn find_by_raw_id(self^, raw_id: u64) -> i64 {
        if raw_id == 0u64 { return -1; }
        let s = self.images.as_slice();
        var i: i64 = 0;
        while i < s.len() {
            if s[i].id.id == raw_id {
                return i;
            }
            i += 1;
        }
        return -1;
    }

    pub fn set_filter(self~, id: ImageId, filter: ImageFilter) -> bool {
        let idx = self.find(id);
        if idx < 0 { return false; }
        self.images.as_mut_slice()[idx].filter = filter;
        return true;
    }

    pub fn remove(self~, id: ImageId) -> bool {
        let idx = self.find(id);
        if idx < 0 { return false; }
        var suffix: Vec<SoftwareImage> = Vec.new();
        while self.images.len() > idx + 1 {
            self.images.pop() match {
                Option.Some(item) => { suffix.push(item); }
                Option.None() => { break; }
            };
        }
        let _ = self.images.pop();
        while suffix.len() > 0 {
            suffix.pop() match {
                Option.Some(item) => { self.images.push(item); }
                Option.None() => { break; }
            };
        }
        return true;
    }

    pub fn register_rgba(self~, width: i64, height: i64, rgba_srgb: [u8]^) -> ImageId {
        if width <= 0 || height <= 0 || width > 16384 || height > 16384 {
            return ImageId.invalid();
        }
        let need = width * height * 4;
        if rgba_srgb.len() < need {
            return ImageId.invalid();
        }
        var buf: Vec<u8> = Vec.new();
        let _ = buf.reserve(need);
        var i: i64 = 0;
        while i < need {
            buf.push(rgba_srgb[i]);
            i += 1;
        }
        let img_id = ImageId.new(self.next_id, self.next_rev);
        self.next_id += 1u64;
        self.next_rev += 1u64;
        self.images.push(SoftwareImage {
            id: img_id,
            width: width,
            height: height,
            filter: ImageFilter.Bilinear,
            rgba_srgb: buf,
        });
        return img_id;
    }

    // Pure-ZIL uncompressed 32-bit BMP (standard BI_RGB BGRX opaque; real alpha ONLY when the
    // header specifies a non-zero alpha bitmask via BI_BITFIELDS/BI_ALPHABITFIELDS or
    // BITMAPV4HEADER/BITMAPV5HEADER) & 24-bit BGR BMP decoder.
    pub fn register_bmp_rgba32(self~, bmp_bytes: [u8]^) -> ImageId {
        return self.register_bmp_internal(bmp_bytes, false);
    }

    // Dedicated explicit 32-bit BGRA-with-alpha BMP decoder for non-standard BI_RGB 32-bit files
    // intentionally carrying straight alpha in byte 3.
    pub fn register_bmp_bgra32_alpha(self~, bmp_bytes: [u8]^) -> ImageId {
        return self.register_bmp_internal(bmp_bytes, true);
    }

    fn register_bmp_internal(self~, bmp_bytes: [u8]^, trust_bi_rgb_alpha: bool) -> ImageId {
        if bmp_bytes.len() < 54 {
            return ImageId.invalid();
        }
        // Signature "BM"
        if bmp_bytes[0] != 66u8 || bmp_bytes[1] != 77u8 {
            return ImageId.invalid();
        }
        let pixel_offset = read_u32_le_at(bmp_bytes, 10):>i64;
        let dib_size = read_u32_le_at(bmp_bytes, 14):>i64;
        if dib_size < 40 || pixel_offset < 14 + dib_size || pixel_offset >= bmp_bytes.len() {
            return ImageId.invalid();
        }
        let raw_w = read_i32_le_at(bmp_bytes, 18);
        let raw_h = read_i32_le_at(bmp_bytes, 22);
        let width: i64 = i64(raw_w);
        let top_down = raw_h < 0;
        let height: i64 = if top_down { -i64(raw_h) } else { i64(raw_h) };
        if width <= 0 || height <= 0 || width > 16384 || height > 16384 {
            return ImageId.invalid();
        }
        let planes = read_u16_le_at(bmp_bytes, 26);
        let bpp = read_u16_le_at(bmp_bytes, 28);
        let compression = read_u32_le_at(bmp_bytes, 30);
        if planes != 1u16 {
            return ImageId.invalid();
        }
        if bpp != 24u16 && bpp != 32u16 {
            return ImageId.invalid();
        }
        let is_bitfields = compression == 3u32 || compression == 6u32;
        if compression != 0u32 && !(is_bitfields && bpp == 32u16) {
            return ImageId.invalid();
        }

        var mask_r: u32 = 0x00FF0000u32;
        var mask_g: u32 = 0x0000FF00u32;
        var mask_b: u32 = 0x000000FFu32;
        var mask_a: u32 = 0u32;
        var use_bitmasks: bool = false;
        var use_bi_rgb_byte3_alpha: bool = false;

        if bpp == 32u16 {
            if is_bitfields {
                if pixel_offset < 66 || bmp_bytes.len() < 66 {
                    return ImageId.invalid();
                }
                if compression == 6u32 && (pixel_offset < 70 || bmp_bytes.len() < 70) {
                    return ImageId.invalid();
                }
                mask_r = read_u32_le_at(bmp_bytes, 54);
                mask_g = read_u32_le_at(bmp_bytes, 58);
                mask_b = read_u32_le_at(bmp_bytes, 62);
                if (compression == 6u32 || dib_size >= 56) && pixel_offset >= 70 && bmp_bytes.len() >= 70 {
                    mask_a = read_u32_le_at(bmp_bytes, 66);
                } else {
                    mask_a = 0u32;
                }
                use_bitmasks = true;
            } else {
                // compression == 0u32 (BI_RGB):
                // Standard 40-byte BITMAPINFOHEADER stores BGRX (byte 3 is reserved, NOT alpha).
                // Real alpha is preserved ONLY when:
                //   1. BITMAPV4HEADER / BITMAPV5HEADER (dib_size >= 108) specifies a non-zero
                //      alpha bitmask (bV4AlphaMask at offset 66), OR
                //   2. Caller explicitly invoked register_bmp_bgra32_alpha (trust_bi_rgb_alpha == true).
                if dib_size >= 108 {
                    let v4_mask_a = read_u32_le_at(bmp_bytes, 66);
                    if v4_mask_a != 0u32 {
                        mask_a = v4_mask_a;
                        use_bitmasks = true;
                    } else if trust_bi_rgb_alpha {
                        use_bi_rgb_byte3_alpha = true;
                    }
                } else if trust_bi_rgb_alpha {
                    use_bi_rgb_byte3_alpha = true;
                }
            }
        }

        let row_bytes = if bpp == 24u16 {
            ((width * 3 + 3) / 4) * 4
        } else {
            width * 4
        };
        if pixel_offset + row_bytes * height > bmp_bytes.len() {
            return ImageId.invalid();
        }

        var rgba: Vec<u8> = Vec.new();
        let _ = rgba.reserve(width * height * 4);
        var dst_y: i64 = 0;
        while dst_y < height {
            let src_y = if top_down { dst_y } else { height - 1 - dst_y };
            let row_off = pixel_offset + src_y * row_bytes;
            var x: i64 = 0;
            while x < width {
                if bpp == 24u16 {
                    let p = row_off + x * 3;
                    rgba.push(bmp_bytes[p + 2]); // R
                    rgba.push(bmp_bytes[p + 1]); // G
                    rgba.push(bmp_bytes[p]);     // B
                    rgba.push(255u8);            // A
                } else if use_bitmasks {
                    let px = read_u32_le_at(bmp_bytes, row_off + x * 4);
                    rgba.push(extract_bmp_masked_channel(px, mask_r, 0u8));
                    rgba.push(extract_bmp_masked_channel(px, mask_g, 0u8));
                    rgba.push(extract_bmp_masked_channel(px, mask_b, 0u8));
                    rgba.push(extract_bmp_masked_channel(px, mask_a, 255u8));
                } else {
                    let p = row_off + x * 4;
                    rgba.push(bmp_bytes[p + 2]); // R
                    rgba.push(bmp_bytes[p + 1]); // G
                    rgba.push(bmp_bytes[p]);     // B
                    if use_bi_rgb_byte3_alpha {
                        rgba.push(bmp_bytes[p + 3]); // Explicit BGRA straight alpha
                    } else {
                        rgba.push(255u8);            // Standard BGRX opaque
                    }
                }
                x += 1;
            }
            dst_y += 1;
        }
        return self.register_rgba(width, height, rgba.as_slice());
    }

    // Pure-ZIL binary PPM (P6) decoder (full opacity alpha = 255).
    pub fn register_ppm_p6(self~, ppm_bytes: [u8]^) -> ImageId {
        if ppm_bytes.len() < 11 {
            return ImageId.invalid();
        }
        if ppm_bytes[0] != 80u8 || ppm_bytes[1] != 54u8 {
            return ImageId.invalid();
        }
        let sep = ppm_bytes[2];
        if sep != 32u8 && sep != 9u8 && sep != 10u8 && sep != 13u8 && sep != 35u8 {
            return ImageId.invalid();
        }
        var cur = PpmCursor { pos: 2 };
        let width = cur.read_decimal_i64(ppm_bytes);
        let height = cur.read_decimal_i64(ppm_bytes);
        let maxval = cur.read_decimal_i64(ppm_bytes);
        if width <= 0 || height <= 0 || width > 16384 || height > 16384 || maxval <= 0 || maxval > 255 {
            return ImageId.invalid();
        }
        // PPM P6 spec: exactly ONE whitespace byte separates maxval from raw RGB pixels.
        if cur.pos >= ppm_bytes.len() {
            return ImageId.invalid();
        }
        let ws = ppm_bytes[cur.pos];
        if ws != 32u8 && ws != 9u8 && ws != 10u8 && ws != 13u8 {
            return ImageId.invalid();
        }
        cur.pos += 1;

        let px_count = width * height;
        if ppm_bytes.len() - cur.pos < px_count * 3 {
            return ImageId.invalid();
        }

        var rgba: Vec<u8> = Vec.new();
        let _ = rgba.reserve(px_count * 4);
        var i: i64 = 0;
        while i < px_count {
            let at = cur.pos + i * 3;
            if maxval == 255 {
                rgba.push(ppm_bytes[at]);
                rgba.push(ppm_bytes[at + 1]);
                rgba.push(ppm_bytes[at + 2]);
            } else {
                let r = (i64(ppm_bytes[at]) * 255 + maxval / 2) / maxval;
                let g = (i64(ppm_bytes[at + 1]) * 255 + maxval / 2) / maxval;
                let b = (i64(ppm_bytes[at + 2]) * 255 + maxval / 2) / maxval;
                rgba.push(u8(zui_abi.i64_clamp(r, 0, 255)));
                rgba.push(u8(zui_abi.i64_clamp(g, 0, 255)));
                rgba.push(u8(zui_abi.i64_clamp(b, 0, 255)));
            }
            rgba.push(255u8);
            i += 1;
        }
        return self.register_rgba(width, height, rgba.as_slice());
    }

    // Pure-ZIL SDF anti-aliased RGBA icon badge generator with smooth alpha edges (0..255).
    // kind: 0 = checkmark badge, 1 = gear/settings ring, 2 = search magnifier, 3 = folder/document.
    pub fn register_antialiased_icon_badge(
        self~,
        size: i64,
        accent_r: u8,
        accent_g: u8,
        accent_b: u8,
        kind: u32
    ) -> ImageId {
        if size < 4 || size > 1024 {
            return ImageId.invalid();
        }
        let s = f64(size);
        let cx = s * 0.5;
        let cy = s * 0.5;
        let margin = zui_abi.f64_max(1.0, s * 0.08);
        let half = s * 0.5 - margin;
        let corner_r = half * 0.42;

        let ar = zui_abi.srgb_u8_to_linear(accent_r);
        let ag = zui_abi.srgb_u8_to_linear(accent_g);
        let ab = zui_abi.srgb_u8_to_linear(accent_b);

        var rgba: Vec<u8> = Vec.new();
        let _ = rgba.reserve(size * size * 4);

        var y: i64 = 0;
        while y < size {
            let py = f64(y) + 0.5;
            var x: i64 = 0;
            while x < size {
                let px = f64(x) + 0.5;
                let sd_badge = rounded_box_sdf_f(px, py, cx, cy, half, half, corner_r);
                let badge_cov = zui_abi.f64_clamp(0.5 - sd_badge, 0.0, 1.0);
                if badge_cov <= 0.0001 {
                    rgba.push(0u8);
                    rgba.push(0u8);
                    rgba.push(0u8);
                    rgba.push(0u8);
                } else {
                    var glyph_cov: f64 = 0.0;
                    if kind == 0u32 {
                        // Checkmark
                        let ax = cx - 0.44 * half;
                        let ay = cy + 0.02 * half;
                        let bx = cx - 0.12 * half;
                        let by = cy + 0.34 * half;
                        let ex = cx + 0.46 * half;
                        let ey = cy - 0.32 * half;
                        let d1 = point_to_segment_dist(px, py, ax, ay, bx, by);
                        let d2 = point_to_segment_dist(px, py, bx, by, ex, ey);
                        let sr = zui_abi.f64_max(0.85, half * 0.13);
                        glyph_cov = zui_abi.f64_clamp(0.5 - (zui_abi.f64_min(d1, d2) - sr), 0.0, 1.0);
                    } else if kind == 1u32 {
                        // Gear / settings ring + 8 radial teeth
                        let dx = px - cx;
                        let dy = py - cy;
                        let dist_c = zui_abi.f64_sqrt(dx * dx + dy * dy);
                        let ring_sr = zui_abi.f64_max(0.8, half * 0.10);
                        var d_best = zui_abi.f64_abs(dist_c - 0.34 * half) - ring_sr;
                        let tooth_sr = zui_abi.f64_max(0.7, half * 0.09);
                        var t: i64 = 0;
                        while t < 8 {
                            let ang = f64(t) * 0.7853981633974483;
                            let ca = zui_abi.f64_cos(ang);
                            let sa = zui_abi.f64_sin(ang);
                            let dt = point_to_segment_dist(
                                px, py,
                                cx + ca * 0.36 * half, cy + sa * 0.36 * half,
                                cx + ca * 0.56 * half, cy + sa * 0.56 * half
                            ) - tooth_sr;
                            d_best = zui_abi.f64_min(d_best, dt);
                            t += 1;
                        }
                        glyph_cov = zui_abi.f64_clamp(0.5 - d_best, 0.0, 1.0);
                    } else if kind == 2u32 {
                        // Search magnifier (lens ring + diagonal handle)
                        let lcx = cx - 0.12 * half;
                        let lcy = cy - 0.12 * half;
                        let dx = px - lcx;
                        let dy = py - lcy;
                        let dist_l = zui_abi.f64_sqrt(dx * dx + dy * dy);
                        let d_lens = zui_abi.f64_abs(dist_l - 0.30 * half) - zui_abi.f64_max(0.8, half * 0.095);
                        let d_handle = point_to_segment_dist(
                            px, py,
                            cx + 0.10 * half, cy + 0.10 * half,
                            cx + 0.48 * half, cy + 0.48 * half
                        ) - zui_abi.f64_max(0.85, half * 0.105);
                        glyph_cov = zui_abi.f64_clamp(0.5 - zui_abi.f64_min(d_lens, d_handle), 0.0, 1.0);
                    } else {
                        // Folder / document icon
                        let d_body = rounded_box_sdf_f(px, py, cx, cy + 0.08 * half, 0.46 * half, 0.32 * half, 0.09 * half);
                        let d_tab = rounded_box_sdf_f(px, py, cx - 0.21 * half, cy - 0.28 * half, 0.24 * half, 0.12 * half, 0.07 * half);
                        glyph_cov = zui_abi.f64_clamp(0.5 - zui_abi.f64_min(d_body, d_tab), 0.0, 1.0);
                    }

                    let g = f32(glyph_cov);
                    let lr = ar + (1.0f32 - ar) * g;
                    let lg = ag + (1.0f32 - ag) * g;
                    let lb = ab + (1.0f32 - ab) * g;
                    let out_a = u8(zui_abi.i64_clamp(i64(zui_abi.f64_round(badge_cov * 255.0)), 0, 255));
                    rgba.push(zui_abi.linear_to_srgb_u8(lr));
                    rgba.push(zui_abi.linear_to_srgb_u8(lg));
                    rgba.push(zui_abi.linear_to_srgb_u8(lb));
                    rgba.push(out_a);
                }
                x += 1;
            }
            y += 1;
        }
        return self.register_rgba(size, size, rgba.as_slice());
    }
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

fn build_srgb_lut() -> Vec<f32> {
    var lut: Vec<f32> = Vec.new();
    let _ = lut.reserve(256);
    var i: i64 = 0;
    while i < 256 {
        lut.push(zui_abi.srgb_u8_to_linear(u8(i)));
        i += 1;
    }
    return lut;
}

fn sample_texel_linear_premul(rgba: [u8]^, img_w: i64, ix: i64, iy: i64, srgb_lut: [f32]^) -> zui_abi.LinearRgba {
    let off = (iy * img_w + ix) * 4;
    let a_u8 = rgba[off + 3];
    if a_u8 == 0u8 {
        return zui_abi.LinearRgba.transparent();
    }
    let r = srgb_lut[i64(rgba[off])];
    let g = srgb_lut[i64(rgba[off + 1])];
    let b = srgb_lut[i64(rgba[off + 2])];
    if a_u8 == 255u8 {
        return zui_abi.LinearRgba { r: r, g: g, b: b, a: 1.0f32 };
    }
    let a = f32(f64(a_u8) / 255.0);
    return zui_abi.LinearRgba { r: r * a, g: g * a, b: b * a, a: a };
}

fn resolve_image_src_rect(src_uv: zui_abi.RectF, img_w: i64, img_h: i64) -> zui_abi.RectF {
    let fw = f64(img_w);
    let fh = f64(img_h);
    if src_uv.w <= 0.0 || src_uv.h <= 0.0 {
        return zui_abi.RectF.new(0.0, 0.0, fw, fh);
    }
    // Normalized UV coordinates in [0, 1] x [0, 1] map to image texel bounds.
    if src_uv.x >= 0.0 && src_uv.y >= 0.0 && src_uv.right() <= 1.0001 && src_uv.bottom() <= 1.0001 {
        let sx0 = zui_abi.f64_clamp(src_uv.x * fw, 0.0, fw);
        let sy0 = zui_abi.f64_clamp(src_uv.y * fh, 0.0, fh);
        let sx1 = zui_abi.f64_clamp((src_uv.x + src_uv.w) * fw, sx0, fw);
        let sy1 = zui_abi.f64_clamp((src_uv.y + src_uv.h) * fh, sy0, fh);
        return zui_abi.RectF.new(sx0, sy0, sx1 - sx0, sy1 - sy0);
    }
    // Pixel-space sub-rectangle coordinates clamped to image dimensions.
    let sx0 = zui_abi.f64_clamp(src_uv.x, 0.0, fw);
    let sy0 = zui_abi.f64_clamp(src_uv.y, 0.0, fh);
    let sx1 = zui_abi.f64_clamp(src_uv.x + src_uv.w, sx0, fw);
    let sy1 = zui_abi.f64_clamp(src_uv.y + src_uv.h, sy0, fh);
    return zui_abi.RectF.new(sx0, sy0, sx1 - sx0, sy1 - sy0);
}

fn raster_image_rect(
    main_pixels: Vec<f32>~,
    main_w: i64,
    main_h: i64,
    scale: f64,
    layers: Vec<OpacityLayer>~,
    clips: [ClipEntry]^,
    active_clip: zui_abi.RectI,
    tx: zui_abi.Transform2D,
    img: SoftwareImage^,
    srgb_lut: [f32]^,
    op: ImageRectOp
) {
    if op.dst.is_empty() || !img.is_valid() { return; }
    let world_rect = tx.apply_rect_bounds(op.dst);
    let phys_rect = zui_abi.snap_rect_physical(world_rect, scale);
    let draw_rect = phys_rect.intersect(active_clip);
    if draw_rect.is_empty() { return; }

    let src_px = resolve_image_src_rect(op.src_uv, img.width, img.height);
    if src_px.is_empty() { return; }

    let rgba = img.rgba_srgb.as_slice();
    let img_w = img.width;
    let img_h = img.height;
    let min_ix = zui_abi.i64_clamp(i64(zui_abi.f64_floor(src_px.x)), 0, img_w - 1);
    let max_ix = zui_abi.i64_clamp(i64(zui_abi.f64_ceil(src_px.x + src_px.w)) - 1, min_ix, img_w - 1);
    let min_iy = zui_abi.i64_clamp(i64(zui_abi.f64_floor(src_px.y)), 0, img_h - 1);
    let max_iy = zui_abi.i64_clamp(i64(zui_abi.f64_ceil(src_px.y + src_px.h)) - 1, min_iy, img_h - 1);

    let rounded_clip = has_any_rounded_clip(clips);
    let use_nearest = img.filter match {
        ImageFilter.Nearest => true,
        ImageFilter.Bilinear => false,
    };
    let axis_aligned = tx.m01 == 0.0 && tx.m10 == 0.0;
    let eff_scale = if scale > 0.0 { scale } else { 1.0 };
    let det = tx.m00 * tx.m11 - tx.m01 * tx.m10;
    if !axis_aligned && zui_abi.f64_abs(det) < 0.000000001 {
        return;
    }

    let phys_x0 = f64(phys_rect.x);
    let phys_y0 = f64(phys_rect.y);
    let inv_phys_w = 1.0 / f64(phys_rect.w);
    let inv_phys_h = 1.0 / f64(phys_rect.h);
    let flip_x = tx.m00 < 0.0;
    let flip_y = tx.m11 < 0.0;

    var y = draw_rect.y;
    let y_end = draw_rect.bottom();
    let x_start = draw_rect.x;
    let x_end = draw_rect.right();
    while y < y_end {
        let py = f64(y) + 0.5;
        var x = x_start;
        while x < x_end {
            let px = f64(x) + 0.5;
            var nx: f64 = 0.0;
            var ny: f64 = 0.0;
            var inside = true;
            if axis_aligned {
                nx = (px - phys_x0) * inv_phys_w;
                ny = (py - phys_y0) * inv_phys_h;
                if flip_x { nx = 1.0 - nx; }
                if flip_y { ny = 1.0 - ny; }
            } else {
                let wx = px / eff_scale - tx.tx;
                let wy = py / eff_scale - tx.ty;
                let lx = (tx.m11 * wx - tx.m01 * wy) / det;
                let ly = (-tx.m10 * wx + tx.m00 * wy) / det;
                if lx < op.dst.x || lx >= op.dst.x + op.dst.w || ly < op.dst.y || ly >= op.dst.y + op.dst.h {
                    inside = false;
                } else {
                    nx = (lx - op.dst.x) / op.dst.w;
                    ny = (ly - op.dst.y) / op.dst.h;
                }
            }

            if inside {
                var sampled = zui_abi.LinearRgba.transparent();
                if use_nearest {
                    let ix = zui_abi.i64_clamp(i64(zui_abi.f64_floor(src_px.x + nx * src_px.w)), min_ix, max_ix);
                    let iy = zui_abi.i64_clamp(i64(zui_abi.f64_floor(src_px.y + ny * src_px.h)), min_iy, max_iy);
                    sampled = sample_texel_linear_premul(rgba, img_w, ix, iy, srgb_lut);
                } else {
                    // Bilinear interpolation in premultiplied linear light (zero dark fringing on alpha edges).
                    let src_x = zui_abi.f64_clamp(src_px.x + nx * src_px.w - 0.5, f64(min_ix), f64(max_ix));
                    let src_y = zui_abi.f64_clamp(src_px.y + ny * src_px.h - 0.5, f64(min_iy), f64(max_iy));
                    let ix0 = i64(zui_abi.f64_floor(src_x));
                    let iy0 = i64(zui_abi.f64_floor(src_y));
                    let ix1 = zui_abi.i64_min(ix0 + 1, max_ix);
                    let iy1 = zui_abi.i64_min(iy0 + 1, max_iy);
                    let fx = f32(src_x - f64(ix0));
                    let fy = f32(src_y - f64(iy0));

                    let t00 = sample_texel_linear_premul(rgba, img_w, ix0, iy0, srgb_lut);
                    let t10 = sample_texel_linear_premul(rgba, img_w, ix1, iy0, srgb_lut);
                    let t01 = sample_texel_linear_premul(rgba, img_w, ix0, iy1, srgb_lut);
                    let t11 = sample_texel_linear_premul(rgba, img_w, ix1, iy1, srgb_lut);

                    let one_fx = 1.0f32 - fx;
                    let one_fy = 1.0f32 - fy;
                    let w00 = one_fx * one_fy;
                    let w10 = fx * one_fy;
                    let w01 = one_fx * fy;
                    let w11 = fx * fy;
                    sampled = zui_abi.LinearRgba {
                        r: t00.r * w00 + t10.r * w10 + t01.r * w01 + t11.r * w11,
                        g: t00.g * w00 + t10.g * w10 + t01.g * w01 + t11.g * w11,
                        b: t00.b * w00 + t10.b * w10 + t01.b * w01 + t11.b * w11,
                        a: t00.a * w00 + t10.a * w10 + t01.a * w01 + t11.a * w11,
                    };
                }

                // Both `sampled` and `op.tint` are premultiplied linear RGBA:
                // (tr*ta) * (kr*ka) = (tr*kr) * (ta*ka).
                var col = zui_abi.LinearRgba {
                    r: sampled.r * op.tint.r,
                    g: sampled.g * op.tint.g,
                    b: sampled.b * op.tint.b,
                    a: sampled.a * op.tint.a,
                };
                if rounded_clip && (col.a > 0.0f32 || col.r > 0.0f32 || col.g > 0.0f32 || col.b > 0.0f32) {
                    let cov = eval_clip_coverage(clips, px, py);
                    col = col.scale_alpha(cov);
                }
                if col.a > 0.0f32 || col.r > 0.0f32 || col.g > 0.0f32 || col.b > 0.0f32 {
                    blend_active_target(main_pixels, main_w, main_h, layers, x, y, col);
                }
            }
            x += 1;
        }
        y += 1;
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
        let empty_images = ImageStore.new();
        self.rasterize_with_masks_and_images(list, empty_masks.as_slice(), empty_images^);
    }

    pub fn rasterize_with_masks(self~, list: DrawList^, extra_masks: [zui_abi.GlyphMask]^) {
        let empty_images = ImageStore.new();
        self.rasterize_with_masks_and_images(list, extra_masks, empty_images^);
    }

    pub fn rasterize_with_images(self~, list: DrawList^, images: ImageStore^) {
        let empty_masks: Vec<zui_abi.GlyphMask> = Vec.new();
        self.rasterize_with_masks_and_images(list, empty_masks.as_slice(), images);
    }

    pub fn render(self~, list: DrawList^, extra_masks: [zui_abi.GlyphMask]^) {
        self.rasterize_with_masks(list, extra_masks);
    }

    pub fn render_with_images(self~, list: DrawList^, extra_masks: [zui_abi.GlyphMask]^, images: ImageStore^) {
        self.rasterize_with_masks_and_images(list, extra_masks, images);
    }

    pub fn rasterize_with_masks_and_images(
        self~,
        list: DrawList^,
        extra_masks: [zui_abi.GlyphMask]^,
        images: ImageStore^
    ) {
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
        var srgb_lut: Vec<f32> = Vec.new();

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
                    let img_idx = images.find_by_raw_id(iop.image_id);
                    if img_idx >= 0 {
                        if srgb_lut.len() == 0 {
                            srgb_lut = build_srgb_lut();
                        }
                        let img_ref = images.images.as_slice()[img_idx]^;
                        raster_image_rect(
                            self.linear_pixels~, self.width, self.height, self.scale,
                            layers~, clip_stack.as_slice(), active_clip, active_tx,
                            img_ref, srgb_lut.as_slice(), iop
                        );
                    } else {
                        // Graceful software fallback renders tinted rect when image is absent.
                        raster_fill_rect(
                            self.linear_pixels~, self.width, self.height, self.scale,
                            layers~, clip_stack.as_slice(), active_clip, active_tx,
                            FillRectOp { rect: iop.dst, radii: zui_abi.CornerRadiiF.zero(), color: iop.tint }
                        );
                    }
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
