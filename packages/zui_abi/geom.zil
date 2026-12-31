// ZUI Shared ABI: Floating-point logical geometry & fractional-DPI physical edge snapping.
// Enforces GM Rule #4: logical floating-point layout with parent-accumulated physical-edge snapping.

extern "C" fn floor(x: f64) -> f64;
extern "C" fn ceil(x: f64) -> f64;
extern "C" fn round(x: f64) -> f64;
extern "C" fn sqrt(x: f64) -> f64;
extern "C" fn cbrt(x: f64) -> f64;
extern "C" fn fabs(x: f64) -> f64;
extern "C" fn pow(x: f64, y: f64) -> f64;
extern "C" fn sin(x: f64) -> f64;
extern "C" fn cos(x: f64) -> f64;
extern "C" fn atan2(y: f64, x: f64) -> f64;

pub fn f64_floor(x: f64) -> f64 { trust { return floor(x); } }
pub fn f64_ceil(x: f64) -> f64 { trust { return ceil(x); } }
pub fn f64_round(x: f64) -> f64 { trust { return round(x); } }
pub fn f64_sqrt(x: f64) -> f64 { trust { return sqrt(x); } }
pub fn f64_cbrt(x: f64) -> f64 { trust { return cbrt(x); } }
pub fn f64_abs(x: f64) -> f64 { trust { return fabs(x); } }
pub fn f64_pow(x: f64, y: f64) -> f64 { trust { return pow(x, y); } }
pub fn f64_sin(x: f64) -> f64 { trust { return sin(x); } }
pub fn f64_cos(x: f64) -> f64 { trust { return cos(x); } }
pub fn f64_atan2(y: f64, x: f64) -> f64 { trust { return atan2(y, x); } }

pub fn f64_min(a: f64, b: f64) -> f64 { if a < b { return a; } else { return b; } }
pub fn f64_max(a: f64, b: f64) -> f64 { if a > b { return a; } else { return b; } }
pub fn f64_clamp(v: f64, lo: f64, hi: f64) -> f64 {
    if v < lo { return lo; }
    if v > hi { return hi; }
    return v;
}

pub fn f32_min(a: f32, b: f32) -> f32 { if a < b { return a; } else { return b; } }
pub fn f32_max(a: f32, b: f32) -> f32 { if a > b { return a; } else { return b; } }
pub fn f32_clamp(v: f32, lo: f32, hi: f32) -> f32 {
    if v < lo { return lo; }
    if v > hi { return hi; }
    return v;
}

pub fn i64_min(a: i64, b: i64) -> i64 { if a < b { return a; } else { return b; } }
pub fn i64_max(a: i64, b: i64) -> i64 { if a > b { return a; } else { return b; } }
pub fn i64_clamp(v: i64, lo: i64, hi: i64) -> i64 {
    if v < lo { return lo; }
    if v > hi { return hi; }
    return v;
}

pub struct PointF {
    pub x: f64,
    pub y: f64,
}

impl PointF {
    pub fn zero() -> PointF { return PointF { x: 0.0, y: 0.0 }; }
    pub fn new(x: f64, y: f64) -> PointF { return PointF { x: x, y: y }; }
    pub fn offset(self^, dx: f64, dy: f64) -> PointF {
        return PointF { x: self.x + dx, y: self.y + dy };
    }
    pub fn dist_sq(self^, other: PointF) -> f64 {
        let dx = self.x - other.x;
        let dy = self.y - other.y;
        return dx * dx + dy * dy;
    }
}

pub struct SizeF {
    pub w: f64,
    pub h: f64,
}

impl SizeF {
    pub fn zero() -> SizeF { return SizeF { w: 0.0, h: 0.0 }; }
    pub fn new(w: f64, h: f64) -> SizeF { return SizeF { w: f64_max(0.0, w), h: f64_max(0.0, h) }; }
    pub fn is_empty(self^) -> bool { return self.w <= 0.0 || self.h <= 0.0; }
}

pub struct EdgeInsetsF {
    pub top: f64,
    pub right: f64,
    pub bottom: f64,
    pub left: f64,
}

impl EdgeInsetsF {
    pub fn zero() -> EdgeInsetsF { return EdgeInsetsF { top: 0.0, right: 0.0, bottom: 0.0, left: 0.0 }; }
    pub fn all(v: f64) -> EdgeInsetsF { return EdgeInsetsF { top: v, right: v, bottom: v, left: v }; }
    pub fn symmetric(h: f64, v: f64) -> EdgeInsetsF { return EdgeInsetsF { top: v, right: h, bottom: v, left: h }; }
    pub fn new(top: f64, right: f64, bottom: f64, left: f64) -> EdgeInsetsF {
        return EdgeInsetsF { top: top, right: right, bottom: bottom, left: left };
    }
    pub fn horizontal(self^) -> f64 { return self.left + self.right; }
    pub fn vertical(self^) -> f64 { return self.top + self.bottom; }
    pub fn add(self^, other: EdgeInsetsF) -> EdgeInsetsF {
        return EdgeInsetsF {
            top: self.top + other.top,
            right: self.right + other.right,
            bottom: self.bottom + other.bottom,
            left: self.left + other.left,
        };
    }
    pub fn subtract_clamped(self^, consumed: EdgeInsetsF) -> EdgeInsetsF {
        return EdgeInsetsF {
            top: f64_max(0.0, self.top - consumed.top),
            right: f64_max(0.0, self.right - consumed.right),
            bottom: f64_max(0.0, self.bottom - consumed.bottom),
            left: f64_max(0.0, self.left - consumed.left),
        };
    }
}

pub struct CornerRadiiF {
    pub tl: f64,
    pub tr: f64,
    pub br: f64,
    pub bl: f64,
}

impl CornerRadiiF {
    pub fn zero() -> CornerRadiiF { return CornerRadiiF { tl: 0.0, tr: 0.0, br: 0.0, bl: 0.0 }; }
    pub fn all(r: f64) -> CornerRadiiF {
        let v = f64_max(0.0, r);
        return CornerRadiiF { tl: v, tr: v, br: v, bl: v };
    }
    pub fn is_zero(self^) -> bool {
        return self.tl <= 0.0 && self.tr <= 0.0 && self.br <= 0.0 && self.bl <= 0.0;
    }
}

pub struct RectF {
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
}

impl RectF {
    pub fn zero() -> RectF { return RectF { x: 0.0, y: 0.0, w: 0.0, h: 0.0 }; }
    pub fn new(x: f64, y: f64, w: f64, h: f64) -> RectF {
        return RectF { x: x, y: y, w: f64_max(0.0, w), h: f64_max(0.0, h) };
    }
    pub fn from_ltrb(l: f64, t: f64, r: f64, b: f64) -> RectF {
        return RectF { x: l, y: t, w: f64_max(0.0, r - l), h: f64_max(0.0, b - t) };
    }
    pub fn right(self^) -> f64 { return self.x + self.w; }
    pub fn bottom(self^) -> f64 { return self.y + self.h; }
    pub fn is_empty(self^) -> bool { return self.w <= 0.0 || self.h <= 0.0; }
    pub fn contains(self^, pt: PointF) -> bool {
        return pt.x >= self.x && pt.x < self.x + self.w && pt.y >= self.y && pt.y < self.y + self.h;
    }
    pub fn translate(self^, dx: f64, dy: f64) -> RectF {
        return RectF { x: self.x + dx, y: self.y + dy, w: self.w, h: self.h };
    }
    pub fn inset(self^, ins: EdgeInsetsF) -> RectF {
        let nx = self.x + ins.left;
        let ny = self.y + ins.top;
        let nw = f64_max(0.0, self.w - ins.left - ins.right);
        let nh = f64_max(0.0, self.h - ins.top - ins.bottom);
        return RectF { x: nx, y: ny, w: nw, h: nh };
    }
    pub fn intersect(self^, other: RectF) -> RectF {
        let l = f64_max(self.x, other.x);
        let t = f64_max(self.y, other.y);
        let r = f64_min(self.x + self.w, other.x + other.w);
        let b = f64_min(self.y + self.h, other.y + other.h);
        if r <= l || b <= t {
            return RectF.zero();
        }
        return RectF { x: l, y: t, w: r - l, h: b - t };
    }
    pub fn union_rect(self^, other: RectF) -> RectF {
        if self.is_empty() { return other; }
        if other.is_empty() { return RectF { x: self.x, y: self.y, w: self.w, h: self.h }; }
        let l = f64_min(self.x, other.x);
        let t = f64_min(self.y, other.y);
        let r = f64_max(self.x + self.w, other.x + other.w);
        let b = f64_max(self.y + self.h, other.y + other.h);
        return RectF { x: l, y: t, w: r - l, h: b - t };
    }
}

pub struct RectI {
    pub x: i64,
    pub y: i64,
    pub w: i64,
    pub h: i64,
}

impl RectI {
    pub fn zero() -> RectI { return RectI { x: 0, y: 0, w: 0, h: 0 }; }
    pub fn new(x: i64, y: i64, w: i64, h: i64) -> RectI {
        return RectI { x: x, y: y, w: i64_max(0, w), h: i64_max(0, h) };
    }
    pub fn right(self^) -> i64 { return self.x + self.w; }
    pub fn bottom(self^) -> i64 { return self.y + self.h; }
    pub fn is_empty(self^) -> bool { return self.w <= 0 || self.h <= 0; }
    pub fn intersect(self^, other: RectI) -> RectI {
        let l = i64_max(self.x, other.x);
        let t = i64_max(self.y, other.y);
        let r = i64_min(self.x + self.w, other.x + other.w);
        let b = i64_min(self.y + self.h, other.y + other.h);
        if r <= l || b <= t { return RectI.zero(); }
        return RectI { x: l, y: t, w: r - l, h: b - t };
    }
}

pub struct Transform2D {
    pub m00: f64,
    pub m01: f64,
    pub m10: f64,
    pub m11: f64,
    pub tx: f64,
    pub ty: f64,
}

impl Transform2D {
    pub fn identity() -> Transform2D {
        return Transform2D { m00: 1.0, m01: 0.0, m10: 0.0, m11: 1.0, tx: 0.0, ty: 0.0 };
    }
    pub fn translate(dx: f64, dy: f64) -> Transform2D {
        return Transform2D { m00: 1.0, m01: 0.0, m10: 0.0, m11: 1.0, tx: dx, ty: dy };
    }
    pub fn scale(sx: f64, sy: f64) -> Transform2D {
        return Transform2D { m00: sx, m01: 0.0, m10: 0.0, m11: sy, tx: 0.0, ty: 0.0 };
    }
    pub fn mul(self^, rhs: Transform2D) -> Transform2D {
        return Transform2D {
            m00: self.m00 * rhs.m00 + self.m01 * rhs.m10,
            m01: self.m00 * rhs.m01 + self.m01 * rhs.m11,
            m10: self.m10 * rhs.m00 + self.m11 * rhs.m10,
            m11: self.m10 * rhs.m01 + self.m11 * rhs.m11,
            tx: self.m00 * rhs.tx + self.m01 * rhs.ty + self.tx,
            ty: self.m10 * rhs.tx + self.m11 * rhs.ty + self.ty,
        };
    }
    pub fn apply_point(self^, pt: PointF) -> PointF {
        return PointF {
            x: self.m00 * pt.x + self.m01 * pt.y + self.tx,
            y: self.m10 * pt.x + self.m11 * pt.y + self.ty,
        };
    }
    pub fn apply_rect_bounds(self^, rect: RectF) -> RectF {
        let p0 = self.apply_point(PointF.new(rect.x, rect.y));
        let p1 = self.apply_point(PointF.new(rect.x + rect.w, rect.y));
        let p2 = self.apply_point(PointF.new(rect.x, rect.y + rect.h));
        let p3 = self.apply_point(PointF.new(rect.x + rect.w, rect.y + rect.h));
        let min_x = f64_min(f64_min(p0.x, p1.x), f64_min(p2.x, p3.x));
        let max_x = f64_max(f64_max(p0.x, p1.x), f64_max(p2.x, p3.x));
        let min_y = f64_min(f64_min(p0.y, p1.y), f64_min(p2.y, p3.y));
        let max_y = f64_max(f64_max(p0.y, p1.y), f64_max(p2.y, p3.y));
        return RectF.from_ltrb(min_x, min_y, max_x, max_y);
    }
    pub fn is_translation_only(self^) -> bool {
        return self.m00 == 1.0 && self.m01 == 0.0 && self.m10 == 0.0 && self.m11 == 1.0;
    }
}

// GM Rule #4: Fractional-DPI parent-accumulated physical edge snapping.
// Adjacent boxes [x, x+w] and [x+w, x+w+w2] share the exact same snapped edge `snap_edge(x+w, scale)`,
// preventing 1-physical-pixel hairline seams at 125%, 150%, 262.5% DPI.
pub fn snap_edge(logical_coord: f64, scale: f64) -> i64 {
    let eff_scale = if scale > 0.0 { scale } else { 1.0 };
    return i64(f64_round(logical_coord * eff_scale));
}

pub fn snap_rect_physical(rect: RectF, scale: f64) -> RectI {
    if rect.is_empty() {
        return RectI.zero();
    }
    let x0 = snap_edge(rect.x, scale);
    let y0 = snap_edge(rect.y, scale);
    let x1 = snap_edge(rect.x + rect.w, scale);
    let y1 = snap_edge(rect.y + rect.h, scale);
    return RectI.new(x0, y0, x1 - x0, y1 - y0);
}

pub fn snap_stroke_physical(logical_thickness: f64, scale: f64) -> i64 {
    if logical_thickness <= 0.0 {
        return 0;
    }
    let eff_scale = if scale > 0.0 { scale } else { 1.0 };
    let px = i64(f64_round(logical_thickness * eff_scale));
    return i64_max(1, px);
}
