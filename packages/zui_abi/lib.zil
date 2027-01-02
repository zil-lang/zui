// ZUI Shared ABI (canonical single-module export for ZIL 0.10 multi-package diamond compatibility).
// Workaround for ZIL driver module deduplication by logical path (crates/zil-driver/src/lib.rs:2369).

// ===== geom.zil =====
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
    pub fn effective_raster_scale(self^) -> f64 {
        let sx = f64_sqrt(self.m00 * self.m00 + self.m10 * self.m10);
        let sy = f64_sqrt(self.m01 * self.m01 + self.m11 * self.m11);
        let s = f64_max(sx, sy);
        return if s > 0.0001 { s } else { 1.0 };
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

// ===== identity.zil =====
// ZUI Shared ABI: Non-wrapping generational identities, five independent lifecycles,
// weak slot handles, revisions, and business/instance keys (v0.6.2 §2.1, §2.4, §3.2, §6.5).

pub fn gen_max() -> u64 { return 18446744073709551614u64; }

// Non-wrapping generation advancement: returns None when exhausted so a retired slot never wraps.
pub fn next_gen(current: u64) -> Option<u64> {
    if current == 0u64 || current >= gen_max() {
        return Option.None();
    }
    return Option.Some(current + 1u64);
}

// Five independent lifecycle identities: Root / HostView / Surface / Device / InputSession.
pub struct RootId {
    pub id: u64,
    pub gen: u64,
}

impl RootId {
    pub fn invalid() -> RootId { return RootId { id: 0u64, gen: 0u64 }; }
    pub fn new(id: u64, gen: u64) -> RootId { return RootId { id: id, gen: gen }; }
    pub fn is_valid(self^) -> bool { return self.id != 0u64 && self.gen != 0u64; }
    pub fn eq(self^, other: RootId) -> bool { return self.id == other.id && self.gen == other.gen; }
}

pub struct HostViewId {
    pub id: u64,
    pub gen: u64,
}

impl HostViewId {
    pub fn invalid() -> HostViewId { return HostViewId { id: 0u64, gen: 0u64 }; }
    pub fn new(id: u64, gen: u64) -> HostViewId { return HostViewId { id: id, gen: gen }; }
    pub fn is_valid(self^) -> bool { return self.id != 0u64 && self.gen != 0u64; }
    pub fn eq(self^, other: HostViewId) -> bool { return self.id == other.id && self.gen == other.gen; }
}

pub struct SurfaceId {
    pub id: u64,
    pub gen: u64,
}

impl SurfaceId {
    pub fn invalid() -> SurfaceId { return SurfaceId { id: 0u64, gen: 0u64 }; }
    pub fn new(id: u64, gen: u64) -> SurfaceId { return SurfaceId { id: id, gen: gen }; }
    pub fn is_valid(self^) -> bool { return self.id != 0u64 && self.gen != 0u64; }
    pub fn eq(self^, other: SurfaceId) -> bool { return self.id == other.id && self.gen == other.gen; }
}

pub struct DeviceId {
    pub id: u64,
    pub gen: u64,
}

impl DeviceId {
    pub fn invalid() -> DeviceId { return DeviceId { id: 0u64, gen: 0u64 }; }
    pub fn new(id: u64, gen: u64) -> DeviceId { return DeviceId { id: id, gen: gen }; }
    pub fn is_valid(self^) -> bool { return self.id != 0u64 && self.gen != 0u64; }
    pub fn eq(self^, other: DeviceId) -> bool { return self.id == other.id && self.gen == other.gen; }
}

pub struct SessionId {
    pub root: RootId,
    pub host_view: HostViewId,
    pub slot: u32,
    pub gen: u64,
}

impl SessionId {
    pub fn invalid() -> SessionId {
        return SessionId { root: RootId.invalid(), host_view: HostViewId.invalid(), slot: 0u32, gen: 0u64 };
    }
    pub fn new(root: RootId, host_view: HostViewId, slot: u32, gen: u64) -> SessionId {
        return SessionId { root: root, host_view: host_view, slot: slot, gen: gen };
    }
    pub fn is_valid(self^) -> bool {
        return self.root.is_valid() && self.gen != 0u64;
    }
    pub fn eq(self^, other: SessionId) -> bool {
        return self.root.eq(other.root)
            && self.host_view.eq(other.host_view)
            && self.slot == other.slot
            && self.gen == other.gen;
    }
}

// Lightweight weak handle identity (v0.6.2 §2.1): distinguishes two gen-1 stores by store_id.
pub struct StoreTag {
    pub store_id: u64,
    pub store_gen: u64,
}

impl StoreTag {
    pub fn invalid() -> StoreTag { return StoreTag { store_id: 0u64, store_gen: 0u64 }; }
    pub fn new(store_id: u64, store_gen: u64) -> StoreTag {
        return StoreTag { store_id: store_id, store_gen: store_gen };
    }
    pub fn is_valid(self^) -> bool { return self.store_id != 0u64 && self.store_gen != 0u64; }
    pub fn eq(self^, other: StoreTag) -> bool {
        return self.store_id == other.store_id && self.store_gen == other.store_gen;
    }
}

pub struct SlotHandle {
    pub store: StoreTag,
    pub slot: u32,
    pub gen: u64,
}

impl SlotHandle {
    pub fn invalid() -> SlotHandle {
        return SlotHandle { store: StoreTag.invalid(), slot: 0u32, gen: 0u64 };
    }
    pub fn new(store: StoreTag, slot: u32, gen: u64) -> SlotHandle {
        return SlotHandle { store: store, slot: slot, gen: gen };
    }
    pub fn is_valid(self^) -> bool { return self.store.is_valid() && self.gen != 0u64; }
    pub fn eq(self^, other: SlotHandle) -> bool {
        return self.store.eq(other.store) && self.slot == other.slot && self.gen == other.gen;
    }
}

// Event & focus liveness identity (v0.6.2 §2.1): root_gen + node_slot/gen + binding_gen.
pub struct BindingId {
    pub root: RootId,
    pub node_slot: u32,
    pub node_gen: u64,
    pub binding_gen: u64,
}

impl BindingId {
    pub fn invalid() -> BindingId {
        return BindingId { root: RootId.invalid(), node_slot: 0u32, node_gen: 0u64, binding_gen: 0u64 };
    }
    pub fn new(root: RootId, node_slot: u32, node_gen: u64, binding_gen: u64) -> BindingId {
        return BindingId { root: root, node_slot: node_slot, node_gen: node_gen, binding_gen: binding_gen };
    }
    pub fn is_valid(self^) -> bool {
        return self.root.is_valid() && self.node_gen != 0u64 && self.binding_gen != 0u64;
    }
    pub fn eq(self^, other: BindingId) -> bool {
        return self.root.eq(other.root)
            && self.node_slot == other.node_slot
            && self.node_gen == other.node_gen
            && self.binding_gen == other.binding_gen;
    }
}

pub struct ActionBindingId {
    pub binding: BindingId,
    pub action_gen: u64,
}

impl ActionBindingId {
    pub fn invalid() -> ActionBindingId {
        return ActionBindingId { binding: BindingId.invalid(), action_gen: 0u64 };
    }
    pub fn new(binding: BindingId, action_gen: u64) -> ActionBindingId {
        return ActionBindingId { binding: binding, action_gen: action_gen };
    }
    pub fn is_valid(self^) -> bool { return self.binding.is_valid() && self.action_gen != 0u64; }
    pub fn eq(self^, other: ActionBindingId) -> bool {
        return self.binding.eq(other.binding) && self.action_gen == other.action_gen;
    }
}

// Separate commit points: ModelRev M, RootProjectionRev R, OutputSeq F (v0.6.2 §2.4).
pub struct ModelRev { pub rev: u64, }
pub struct ProjectionRev { pub rev: u64, pub model_rev: u64, pub local_rev: u64, }
pub struct LayoutRev { pub rev: u64, }
pub struct OutputSeq { pub seq: u64, }

impl ModelRev {
    pub fn zero() -> ModelRev { return ModelRev { rev: 0u64 }; }
    pub fn new(rev: u64) -> ModelRev { return ModelRev { rev: rev }; }
}

impl ProjectionRev {
    pub fn zero() -> ProjectionRev { return ProjectionRev { rev: 0u64, model_rev: 0u64, local_rev: 0u64 }; }
}

// Business & projection instance keys (v0.6.2 §3.2).
pub struct ItemKey {
    pub source_id: u64,
    pub source_gen: u64,
    pub item_id: u64,
    pub item_gen: u64,
}

impl ItemKey {
    pub fn invalid() -> ItemKey {
        return ItemKey { source_id: 0u64, source_gen: 0u64, item_id: 0u64, item_gen: 0u64 };
    }
    pub fn new(source_id: u64, source_gen: u64, item_id: u64, item_gen: u64) -> ItemKey {
        return ItemKey { source_id: source_id, source_gen: source_gen, item_id: item_id, item_gen: item_gen };
    }
    pub fn is_valid(self^) -> bool { return self.source_id != 0u64 && self.item_gen != 0u64; }
    pub fn eq(self^, other: ItemKey) -> bool {
        return self.source_id == other.source_id
            && self.source_gen == other.source_gen
            && self.item_id == other.item_id
            && self.item_gen == other.item_gen;
    }
    pub fn hash_u64(self^) -> u64 {
        var h: u64 = 14695981039346656037u64;
        h = (h |^ self.source_id) *% 1099511628211u64;
        h = (h |^ self.source_gen) *% 1099511628211u64;
        h = (h |^ self.item_id) *% 1099511628211u64;
        h = (h |^ self.item_gen) *% 1099511628211u64;
        return h;
    }
}

pub struct InstanceKey {
    pub list_slot: u32,
    pub projection_id: u64,
    pub item: ItemKey,
    pub occurrence: u32,
}

impl InstanceKey {
    pub fn invalid() -> InstanceKey {
        return InstanceKey {
            list_slot: 0u32,
            projection_id: 0u64,
            item: ItemKey.invalid(),
            occurrence: 0u32,
        };
    }
    pub fn new(list_slot: u32, projection_id: u64, item: ItemKey, occurrence: u32) -> InstanceKey {
        return InstanceKey {
            list_slot: list_slot,
            projection_id: projection_id,
            item: item,
            occurrence: occurrence,
        };
    }
    pub fn is_valid(self^) -> bool {
        return self.item.is_valid();
    }
    pub fn eq(self^, other: InstanceKey) -> bool {
        return self.list_slot == other.list_slot
            && self.projection_id == other.projection_id
            && self.item.eq(other.item)
            && self.occurrence == other.occurrence;
    }
    pub fn hash_u64(self^) -> u64 {
        var h: u64 = self.item.hash_u64();
        h = (h |^ u64(self.list_slot)) *% 1099511628211u64;
        h = (h |^ self.projection_id) *% 1099511628211u64;
        h = (h |^ u64(self.occurrence)) *% 1099511628211u64;
        return h;
    }
}

// ===== color.zil =====
// ZUI Shared ABI: Color spaces (LinearRgba premultiplied, Srgb8, Oklch),
// sRGB transfer function (white at 0.5 coverage over black -> sRGB 188, v0.6.2 §5.4),
// OKLCH -> linear sRGB gamut mapping & WCAG contrast ratio (v0.6.2 §4.2).


pub struct Srgb8 {
    pub r: u8,
    pub g: u8,
    pub b: u8,
    pub a: u8,
}

impl Srgb8 {
    pub fn rgba(r: u8, g: u8, b: u8, a: u8) -> Srgb8 { return Srgb8 { r: r, g: g, b: b, a: a }; }
    pub fn rgb(r: u8, g: u8, b: u8) -> Srgb8 { return Srgb8 { r: r, g: g, b: b, a: 255u8 }; }
    pub fn transparent() -> Srgb8 { return Srgb8 { r: 0u8, g: 0u8, b: 0u8, a: 0u8 }; }
    pub fn eq(self^, other: Srgb8) -> bool {
        return self.r == other.r && self.g == other.g && self.b == other.b && self.a == other.a;
    }
}

// Premultiplied linear-light RGBA used by DrawList, RenderPlan, and software compositing.
pub struct LinearRgba {
    pub r: f32,
    pub g: f32,
    pub b: f32,
    pub a: f32,
}

pub fn srgb_channel_to_linear(c: f64) -> f64 {
    let x = f64_clamp(c, 0.0, 1.0);
    if x <= 0.04045 {
        return x / 12.92;
    }
    return f64_pow((x + 0.055) / 1.055, 2.4);
}

pub fn linear_channel_to_srgb(c: f64) -> f64 {
    let x = f64_clamp(c, 0.0, 1.0);
    if x <= 0.0031308 {
        return x * 12.92;
    }
    return 1.055 * f64_pow(x, 1.0 / 2.4) - 0.055;
}

pub fn srgb_u8_to_linear(v: u8) -> f32 {
    return f32(srgb_channel_to_linear(f64(v) / 255.0));
}

pub fn linear_to_srgb_u8(v: f32) -> u8 {
    let s = linear_channel_to_srgb(f64(v));
    let q = i64(f64_round(s * 255.0));
    return u8(i64_clamp(q, 0, 255));
}

impl LinearRgba {
    pub fn transparent() -> LinearRgba { return LinearRgba { r: 0.0f32, g: 0.0f32, b: 0.0f32, a: 0.0f32 }; }
    pub fn from_straight(r: f32, g: f32, b: f32, a: f32) -> LinearRgba {
        let ca = f32_clamp(a, 0.0f32, 1.0f32);
        return LinearRgba {
            r: f32_clamp(r, 0.0f32, 1.0f32) * ca,
            g: f32_clamp(g, 0.0f32, 1.0f32) * ca,
            b: f32_clamp(b, 0.0f32, 1.0f32) * ca,
            a: ca,
        };
    }
    pub fn from_srgb8_straight(c: Srgb8) -> LinearRgba {
        let a = f32(f64(c.a) / 255.0);
        return LinearRgba.from_straight(
            srgb_u8_to_linear(c.r),
            srgb_u8_to_linear(c.g),
            srgb_u8_to_linear(c.b),
            a,
        );
    }
    pub fn scale_alpha(self^, factor: f32) -> LinearRgba {
        let f = f32_clamp(factor, 0.0f32, 1.0f32);
        return LinearRgba { r: self.r * f, g: self.g * f, b: self.b * f, a: self.a * f };
    }
    // Premultiplied linear source-over: out = src + dst * (1 - src.a)
    pub fn over(self^, dst: LinearRgba) -> LinearRgba {
        let inv = 1.0f32 - self.a;
        return LinearRgba {
            r: self.r + dst.r * inv,
            g: self.g + dst.g * inv,
            b: self.b + dst.b * inv,
            a: self.a + dst.a * inv,
        };
    }
    // Convert premultiplied linear-light back to straight sRGB8 for display output.
    pub fn to_srgb8_straight(self^) -> Srgb8 {
        let a = f32_clamp(self.a, 0.0f32, 1.0f32);
        let out_a = u8(i64_clamp(i64(f64_round(f64(a) * 255.0)), 0, 255));
        if a <= 0.00001f32 {
            return Srgb8.transparent();
        }
        let inv_a = 1.0f32 / a;
        return Srgb8 {
            r: linear_to_srgb_u8(self.r * inv_a),
            g: linear_to_srgb_u8(self.g * inv_a),
            b: linear_to_srgb_u8(self.b * inv_a),
            a: out_a,
        };
    }
    // Relative luminance (BT.709 / WCAG 2.x) on straight linear RGB.
    pub fn luminance(self^) -> f64 {
        if self.a <= 0.00001f32 { return 0.0; }
        let inv = 1.0 / f64(self.a);
        return 0.2126 * f64(self.r) * inv + 0.7152 * f64(self.g) * inv + 0.0722 * f64(self.b) * inv;
    }
}

pub fn contrast_ratio(fg: LinearRgba, bg: LinearRgba) -> f64 {
    let l1 = fg.luminance();
    let l2 = bg.luminance();
    let hi = f64_max(l1, l2);
    let lo = f64_min(l1, l2);
    return (hi + 0.05) / (lo + 0.05);
}

// OKLCH perceptual color space (Björn Ottosson) for ZSS semantic theme ramps (§4.2).
pub struct Oklch {
    pub l: f64,
    pub c: f64,
    pub h_deg: f64,
    pub a: f64,
}

struct LinearRgbUnclamped {
    r: f64,
    g: f64,
    b: f64,
}

fn oklch_to_linear_unclamped(l: f64, c: f64, h_rad: f64) -> LinearRgbUnclamped {
    let a = c * f64_cos(h_rad);
    let b = c * f64_sin(h_rad);

    let l_ = l + 0.3963377774 * a + 0.2158037573 * b;
    let m_ = l - 0.1055613458 * a - 0.0638541728 * b;
    let s_ = l - 0.0894841775 * a - 1.2914855480 * b;

    let ll = l_ * l_ * l_;
    let mm = m_ * m_ * m_;
    let ss = s_ * s_ * s_;

    return LinearRgbUnclamped {
        r: 4.0767416621 * ll - 3.3077115913 * mm + 0.2309699292 * ss,
        g: -1.2684380046 * ll + 2.6097574011 * mm - 0.3413193965 * ss,
        b: -0.0041960863 * ll - 0.7034186147 * mm + 1.7076147010 * ss,
    };
}

fn in_srgb_gamut(rgb: LinearRgbUnclamped) -> bool {
    return rgb.r >= 0.0 && rgb.r <= 1.0 && rgb.g >= 0.0 && rgb.g <= 1.0 && rgb.b >= 0.0 && rgb.b <= 1.0;
}

impl Oklch {
    pub fn new(l: f64, c: f64, h_deg: f64, a: f64) -> Oklch {
        return Oklch {
            l: f64_clamp(l, 0.0, 1.0),
            c: f64_max(0.0, c),
            h_deg: h_deg,
            a: f64_clamp(a, 0.0, 1.0),
        };
    }

    // Gamut-mapped conversion from OKLCH to premultiplied linear sRGB (binary-searches chroma).
    pub fn to_linear_rgba(self^) -> LinearRgba {
        let l = f64_clamp(self.l, 0.0, 1.0);
        if l <= 0.0001 {
            return LinearRgba.from_straight(0.0f32, 0.0f32, 0.0f32, f32(self.a));
        }
        if l >= 0.9999 {
            return LinearRgba.from_straight(1.0f32, 1.0f32, 1.0f32, f32(self.a));
        }
        let h_rad = self.h_deg * 0.017453292519943295;
        let direct = oklch_to_linear_unclamped(l, self.c, h_rad);
        if in_srgb_gamut(direct) {
            return LinearRgba.from_straight(f32(direct.r), f32(direct.g), f32(direct.b), f32(self.a));
        }
        var lo: f64 = 0.0;
        var hi: f64 = self.c;
        var iter: i32 = 0;
        while iter < 16 {
            let mid = (lo + hi) * 0.5;
            let probe = oklch_to_linear_unclamped(l, mid, h_rad);
            if in_srgb_gamut(probe) {
                lo = mid;
            } else {
                hi = mid;
            }
            iter += 1;
        }
        let mapped = oklch_to_linear_unclamped(l, lo, h_rad);
        return LinearRgba.from_straight(
            f32(f64_clamp(mapped.r, 0.0, 1.0)),
            f32(f64_clamp(mapped.g, 0.0, 1.0)),
            f32(f64_clamp(mapped.b, 0.0, 1.0)),
            f32(self.a),
        );
    }
}

// ===== input.zil =====
// ZUI Shared ABI: Platform-normalized pointer, wheel, keyboard intent events,
// and GM Rule #2 user-gesture token & async service liveness ticket (v0.6.2 §2.5, §5.1).


pub enum PointerSource {
    Mouse,
    Touch,
    Pen,
    Unknown,
}

pub enum PointerPhase {
    Down,
    Move,
    Up,
    Cancel,
    HoverEnter,
    HoverLeave,
}

pub struct Modifiers {
    pub shift: bool,
    pub ctrl: bool,
    pub alt: bool,
    pub meta: bool,
}

impl Modifiers {
    pub fn none() -> Modifiers { return Modifiers { shift: false, ctrl: false, alt: false, meta: false }; }
    pub fn new(shift: bool, ctrl: bool, alt: bool, meta: bool) -> Modifiers {
        return Modifiers { shift: shift, ctrl: ctrl, alt: alt, meta: meta };
    }
}

pub struct PointerEvent {
    pub source: PointerSource,
    pub device_id: u64,
    pub pointer_id: u64,
    pub seq_gen: u64,
    pub phase: PointerPhase,
    pub timestamp_ns: u64,
    pub pos: PointF,
    pub env_rev: u64,
    pub button_bits: u32,
    pub modifiers: Modifiers,
    pub can_hover: bool,
    pub pressure: f32,
    pub tilt_x: f32,
    pub tilt_y: f32,
}

impl PointerEvent {
    pub fn mouse(phase: PointerPhase, pos: PointF, env_rev: u64, seq_gen: u64, timestamp_ns: u64, buttons: u32) -> PointerEvent {
        return PointerEvent {
            source: PointerSource.Mouse,
            device_id: 1u64,
            pointer_id: 1u64,
            seq_gen: seq_gen,
            phase: phase,
            timestamp_ns: timestamp_ns,
            pos: pos,
            env_rev: env_rev,
            button_bits: buttons,
            modifiers: Modifiers.none(),
            can_hover: true,
            pressure: if buttons != 0u32 { 0.5f32 } else { 0.0f32 },
            tilt_x: 0.0f32,
            tilt_y: 0.0f32,
        };
    }

    pub fn touch(pointer_id: u64, phase: PointerPhase, pos: PointF, env_rev: u64, seq_gen: u64, timestamp_ns: u64) -> PointerEvent {
        return PointerEvent {
            source: PointerSource.Touch,
            device_id: 2u64,
            pointer_id: pointer_id,
            seq_gen: seq_gen,
            phase: phase,
            timestamp_ns: timestamp_ns,
            pos: pos,
            env_rev: env_rev,
            button_bits: if phase match { PointerPhase.Down => true, PointerPhase.Move => true, _ => false } { 1u32 } else { 0u32 },
            modifiers: Modifiers.none(),
            can_hover: false,
            pressure: 1.0f32,
            tilt_x: 0.0f32,
            tilt_y: 0.0f32,
        };
    }
}

pub enum WheelUnit {
    Pixel,
    Line,
    Page,
}

pub enum WheelPhase {
    Discrete,
    Start,
    Active,
    Inertia,
    End,
}

pub struct WheelEvent {
    pub delta_x: f64,
    pub delta_y: f64,
    pub unit: WheelUnit,
    pub phase: WheelPhase,
    pub pos: PointF,
    pub env_rev: u64,
    pub timestamp_ns: u64,
    pub modifiers: Modifiers,
}

// Platform-mappable keyboard command intents (v0.6.2 §1.2, §5.1).
// Text input NEVER synthesizes a second text stream from KeyEvent.
pub enum KeyIntent {
    None,
    Find,
    Copy,
    Cut,
    Paste,
    SelectAll,
    Undo,
    Redo,
    Confirm,
    Cancel,
    TabNext,
    TabPrev,
    ArrowUp,
    ArrowDown,
    ArrowLeft,
    ArrowRight,
    PageUp,
    PageDown,
    Home,
    End,
    Backspace,
    Delete,
    Space,
}

pub struct KeyEvent {
    pub intent: KeyIntent,
    pub physical_key: u32,
    pub pressed: bool,
    pub repeat: bool,
    pub modifiers: Modifiers,
    pub timestamp_ns: u64,
}

// GM Rule #2: User gesture proof & async liveness ticket for clipboard/DnD/file picker.
// Shared layers MUST initiate these via async requests, never blocking reads.
pub struct GestureToken {
    pub root: RootId,
    pub host_view: HostViewId,
    pub gesture_seq: u64,
    pub timestamp_ns: u64,
    pub active: bool,
}

impl GestureToken {
    pub fn none() -> GestureToken {
        return GestureToken {
            root: RootId.invalid(),
            host_view: HostViewId.invalid(),
            gesture_seq: 0u64,
            timestamp_ns: 0u64,
            active: false,
        };
    }
    pub fn new(root: RootId, host_view: HostViewId, gesture_seq: u64, timestamp_ns: u64) -> GestureToken {
        return GestureToken {
            root: root,
            host_view: host_view,
            gesture_seq: gesture_seq,
            timestamp_ns: timestamp_ns,
            active: root.is_valid() && gesture_seq != 0u64,
        };
    }
    pub fn is_valid(self^) -> bool {
        return self.active && self.root.is_valid() && self.gesture_seq != 0u64;
    }
}

pub struct AsyncReqTicket {
    pub root: RootId,
    pub owner_gen: u64,
    pub slot: u32,
    pub slot_gen: u64,
    pub req_seq: u64,
}

impl AsyncReqTicket {
    pub fn invalid() -> AsyncReqTicket {
        return AsyncReqTicket {
            root: RootId.invalid(),
            owner_gen: 0u64,
            slot: 0u32,
            slot_gen: 0u64,
            req_seq: 0u64,
        };
    }
    pub fn new(root: RootId, owner_gen: u64, slot: u32, slot_gen: u64, req_seq: u64) -> AsyncReqTicket {
        return AsyncReqTicket {
            root: root,
            owner_gen: owner_gen,
            slot: slot,
            slot_gen: slot_gen,
            req_seq: req_seq,
        };
    }
    pub fn is_valid(self^) -> bool {
        return self.root.is_valid() && self.slot_gen != 0u64 && self.req_seq != 0u64;
    }
    pub fn eq(self^, other: AsyncReqTicket) -> bool {
        return self.root.eq(other.root)
            && self.owner_gen == other.owner_gen
            && self.slot == other.slot
            && self.slot_gen == other.slot_gen
            && self.req_seq == other.req_seq;
    }
}

// ===== lifecycle.zil =====
// ZUI Shared ABI: LayoutEnv (single-deduction occlusion, v0.6.2 §4.5),
// GM Rule #1 PopupAnchor (parent-surface relative, zero global screen coords),
// PassAuthority (§6.1), and HostCapabilities negotiation (§0.4).


pub enum TextDirection {
    Ltr,
    Rtl,
}

pub enum ReducedMotion {
    Standard,
    Reduced,
}

pub enum HighContrast {
    Standard,
    Forced,
}

pub enum OcclusionKind {
    SystemBar,
    DockedKeyboard,
    FloatingKeyboard,
    SplitKeyboard,
    Hinge,
    Custom,
}

pub struct OcclusionRect {
    pub rect: RectF,
    pub kind: OcclusionKind,
}

// Immutable per-viewport environment snapshot (v0.6.2 §4.5).
// Consumed safe insets are tracked explicitly so a viewport never deducts the same bar twice.
pub struct LayoutEnv {
    pub viewport: RectF,
    pub scale: f64,
    pub text_scale: f64,
    pub root_font_px: f64,
    pub direction: TextDirection,
    pub reduced_motion: ReducedMotion,
    pub high_contrast: HighContrast,
    pub safe_insets: EdgeInsetsF,
    pub consumed_insets: EdgeInsetsF,
    pub occlusions: Vec<OcclusionRect>,
    pub rev: u64,
}

impl LayoutEnv {
    pub fn desktop(width: f64, height: f64, scale: f64, rev: u64) -> LayoutEnv {
        return LayoutEnv {
            viewport: RectF.new(0.0, 0.0, width, height),
            scale: if scale > 0.0 { scale } else { 1.0 },
            text_scale: 1.0,
            root_font_px: 16.0,
            direction: TextDirection.Ltr,
            reduced_motion: ReducedMotion.Standard,
            high_contrast: HighContrast.Standard,
            safe_insets: EdgeInsetsF.zero(),
            consumed_insets: EdgeInsetsF.zero(),
            occlusions: Vec.new(),
            rev: rev,
        };
    }

    pub fn remaining_safe_insets(self^) -> EdgeInsetsF {
        return self.safe_insets.subtract_clamped(self.consumed_insets);
    }

    // Computes available content rectangle applying remaining safe insets and docked bottom keyboard
    // WITHOUT double-deducting system bar overlap (v0.6.2 §4.5 exact rule:
    // H=800, safe_bottom=34, docked_kbd=300 containing the 34 -> available height = 500).
    pub fn available_content_rect(self^) -> RectF {
        let rem = self.remaining_safe_insets();
        var top = self.viewport.y + rem.top;
        var left = self.viewport.x + rem.left;
        var right = self.viewport.right() - rem.right;
        var bottom = self.viewport.bottom() - rem.bottom;

        var i: i64 = 0;
        let n = self.occlusions.len();
        while i < n {
            let occ = self.occlusions.as_slice()[i];
            occ.kind match {
                OcclusionKind.DockedKeyboard => {
                    // Only shrink bottom to the docked keyboard's top edge if it intrudes further than safe_insets.bottom.
                    if occ.rect.y < bottom && occ.rect.bottom() >= self.viewport.bottom() - 1.0 {
                        bottom = f64_max(top, occ.rect.y);
                    }
                }
                _ => {}
            };
            i += 1;
        }
        return RectF.from_ltrb(left, top, right, bottom);
    }

    pub fn clone_with_consumed(self^, extra: EdgeInsetsF) -> LayoutEnv {
        var copy_occ: Vec<OcclusionRect> = Vec.new();
        var i: i64 = 0;
        let s = self.occlusions.as_slice();
        while i < s.len() {
            copy_occ.push(s[i]);
            i += 1;
        }
        return LayoutEnv {
            viewport: self.viewport,
            scale: self.scale,
            text_scale: self.text_scale,
            root_font_px: self.root_font_px,
            direction: self.direction,
            reduced_motion: self.reduced_motion,
            high_contrast: self.high_contrast,
            safe_insets: self.safe_insets,
            consumed_insets: self.consumed_insets.add(extra),
            occlusions: copy_occ,
            rev: self.rev,
        };
    }

    // Check if an interactive rect (e.g., active text caret) is covered by any floating/split/docked occlusion.
    pub fn is_rect_occluded(self^, target: RectF) -> bool {
        var i: i64 = 0;
        let s = self.occlusions.as_slice();
        while i < s.len() {
            if !target.intersect(s[i].rect).is_empty() {
                return true;
            }
            i += 1;
        }
        return false;
    }
}

// GM Rule #1: Parent-surface-relative PopupAnchor (NEVER screen global coordinates).
pub enum PopupMode {
    InSurfaceOverlay,
    HostPositionedSubsurface,
}

pub enum PopupEdge {
    Bottom,
    Top,
    Left,
    Right,
}

pub enum PopupAlign {
    Start,
    Center,
    End,
}

pub enum PopupFallback {
    Flip,
    Slide,
    Resize,
    FlipThenSlide,
}

pub struct PopupAnchor {
    pub anchor_rect_in_parent: RectF,
    pub preferred_edge: PopupEdge,
    pub align: PopupAlign,
    pub fallback: PopupFallback,
    pub offset_x: f64,
    pub offset_y: f64,
}

impl PopupAnchor {
    pub fn below(anchor_rect: RectF) -> PopupAnchor {
        return PopupAnchor {
            anchor_rect_in_parent: anchor_rect,
            preferred_edge: PopupEdge.Bottom,
            align: PopupAlign.Start,
            fallback: PopupFallback.FlipThenSlide,
            offset_x: 0.0,
            offset_y: 4.0,
        };
    }
}

// GPU recording authority granted by host (v0.6.2 §6.1).
pub enum PassAuthority {
    BorrowedPass,
    PrepassAllowed,
    FullFrameGraph,
}

// Explicit per-host capability advertisement (§0.4).
pub struct HostCapabilities {
    pub has_window: bool,
    pub has_clipboard_async: bool,
    pub has_file_pick_async: bool,
    pub has_dnd_async: bool,
    pub has_ime: bool,
    pub has_a11y: bool,
    pub has_system_fonts: bool,
    pub popup_mode: PopupMode,
    pub pass_authority: PassAuthority,
    pub can_hover_mouse: bool,
    pub supports_touch: bool,
    pub supports_gpu: bool,
}

impl HostCapabilities {
    pub fn headless() -> HostCapabilities {
        return HostCapabilities {
            has_window: false,
            has_clipboard_async: false,
            has_file_pick_async: false,
            has_dnd_async: false,
            has_ime: false,
            has_a11y: true,
            has_system_fonts: true,
            popup_mode: PopupMode.InSurfaceOverlay,
            pass_authority: PassAuthority.FullFrameGraph,
            can_hover_mouse: true,
            supports_touch: true,
            supports_gpu: false,
        };
    }

    pub fn desktop_wayland() -> HostCapabilities {
        return HostCapabilities {
            has_window: true,
            has_clipboard_async: true,
            has_file_pick_async: true,
            has_dnd_async: true,
            has_ime: true,
            has_a11y: true,
            has_system_fonts: true,
            popup_mode: PopupMode.HostPositionedSubsurface,
            pass_authority: PassAuthority.FullFrameGraph,
            can_hover_mouse: true,
            supports_touch: true,
            supports_gpu: true,
        };
    }

    pub fn desktop_win32() -> HostCapabilities {
        return HostCapabilities {
            has_window: true,
            has_clipboard_async: true,
            has_file_pick_async: true,
            has_dnd_async: true,
            has_ime: true,
            has_a11y: true,
            has_system_fonts: true,
            popup_mode: PopupMode.HostPositionedSubsurface,
            pass_authority: PassAuthority.FullFrameGraph,
            can_hover_mouse: true,
            supports_touch: true,
            supports_gpu: true,
        };
    }

    pub fn game_hud_borrowed() -> HostCapabilities {
        return HostCapabilities {
            has_window: false,
            has_clipboard_async: false,
            has_file_pick_async: false,
            has_dnd_async: false,
            has_ime: false,
            has_a11y: true,
            has_system_fonts: false,
            popup_mode: PopupMode.InSurfaceOverlay,
            pass_authority: PassAuthority.BorrowedPass,
            can_hover_mouse: true,
            supports_touch: false,
            supports_gpu: true,
        };
    }
}

// ===== text_types.zil =====
// ZUI Shared ABI: Narrow text/glyph handoff types so `zui_text`, `zui_2d`, and `zui_style`
// remain cleanly decoupled (v0.6.2 §0.3, §4.6, §5.4).


pub struct FontFaceId {
    pub id: u64,
    pub rev: u64,
}

impl FontFaceId {
    pub fn invalid() -> FontFaceId { return FontFaceId { id: 0u64, rev: 0u64 }; }
    pub fn new(id: u64, rev: u64) -> FontFaceId { return FontFaceId { id: id, rev: rev }; }
    pub fn is_valid(self^) -> bool { return self.id != 0u64 && self.rev != 0u64; }
    pub fn eq(self^, other: FontFaceId) -> bool { return self.id == other.id && self.rev == other.rev; }
}

pub enum TextAlign {
    Start,
    Center,
    End,
}

pub enum TextWrap {
    NoWrap,
    WordWrap,
    CharWrap,
}

pub enum FontFamily {
    Ui,
    Mono,
}

pub fn font_family_tag(f: FontFamily) -> u8 {
    f match {
        FontFamily.Ui => { return 0u8; }
        FontFamily.Mono => { return 1u8; }
    };
}

pub fn font_family_eq(a: FontFamily, b: FontFamily) -> bool {
    return font_family_tag(a) == font_family_tag(b);
}

pub struct TextStyle {
    pub font_size: f64,
    pub line_height: f64,
    pub weight: u16,
    pub italic: bool,
    pub align: TextAlign,
    pub wrap: TextWrap,
    pub color: LinearRgba,
    pub font_family: FontFamily,
}

impl TextStyle {
    pub fn default_body() -> TextStyle {
        return TextStyle {
            font_size: 14.0,
            line_height: 20.0,
            weight: 400u16,
            italic: false,
            align: TextAlign.Start,
            wrap: TextWrap.WordWrap,
            color: LinearRgba.from_srgb8_straight(Srgb8.rgb(230u8, 234u8, 240u8)),
            font_family: FontFamily.Ui,
        };
    }

    pub fn with_font_family(self^, family: FontFamily) -> TextStyle {
        return TextStyle {
            font_size: self.font_size,
            line_height: self.line_height,
            weight: self.weight,
            italic: self.italic,
            align: self.align,
            wrap: self.wrap,
            color: self.color,
            font_family: family,
        };
    }

    pub fn mono(size_px: f32) -> TextStyle {
        let sz = if size_px > 1.0f32 { f64(size_px) } else { 14.0 };
        let lh = if sz == 14.0 { 20.0 } else { sz * 1.4 };
        var st = TextStyle.default_body();
        st.font_size = sz;
        st.line_height = lh;
        st.font_family = FontFamily.Mono;
        return st;
    }
}

pub struct TextMetrics {
    pub width: f64,
    pub height: f64,
    pub first_baseline: f64,
    pub line_count: i64,
}

impl TextMetrics {
    pub fn zero() -> TextMetrics {
        return TextMetrics { width: 0.0, height: 0.0, first_baseline: 0.0, line_count: 0 };
    }
}

// Single positioned glyph passed from `zui_text` into `zui_2d` DrawList.
// `glyph_id` is only valid within `font`.
pub struct PlacedGlyph {
    pub font: FontFaceId,
    pub glyph_id: u32,
    pub codepoint: u32,
    pub x: f64,
    pub y: f64,
    pub advance: f64,
    pub byte_start: i64,
    pub byte_end: i64,
    pub font_size_px: f32,
}

// Canonical quantized effective raster pixel size (Q4 fixed-point: 1/16 px, matching `zui_text.GlyphCacheKey`).
// Shared across `zui_abi.GlyphMask`, `zui_text.GlyphCacheKey`, `zui_2d.DrawList`, `zui_gfx.GpuGlyphRequest`,
// and `zui_vulkan_backend.GlyphAtlasCpu` so every layer uses the exact same key equality rule.
pub fn quantize_glyph_pixel_size_q4(pixel_size_px: f64) -> u32 {
    let q = i64_clamp(i64(f64_round(pixel_size_px * 16.0)), 16, 65535);
    return u32(q);
}

pub fn glyph_raster_key_eq(
    font_a: FontFaceId,
    glyph_a: u32,
    px_q4_a: u32,
    font_b: FontFaceId,
    glyph_b: u32,
    px_q4_b: u32
) -> bool {
    return font_a.eq(font_b) && glyph_a == glyph_b && px_q4_a == px_q4_b;
}

// Single-source-of-truth physical glyph raster pixel size (logical_font_size_px * surface_scale * tx_scale).
// Shared by DrawList glyph demand collection (`zui_2d`), software rasterization (`zui_2d`),
// GPU batch preparation (`zui_gfx`), and Vulkan glyph atlas lookups (`zui_vulkan_backend`).
pub fn effective_glyph_pixel_size(logical_font_size_px: f32, surface_scale: f64, tx: Transform2D) -> f64 {
    let s = if surface_scale > 0.0 { surface_scale } else { 1.0 };
    return f64(logical_font_size_px) * s * tx.effective_raster_scale();
}

pub fn effective_glyph_pixel_size_q4(logical_font_size_px: f32, surface_scale: f64, tx: Transform2D) -> u32 {
    return quantize_glyph_pixel_size_q4(effective_glyph_pixel_size(logical_font_size_px, surface_scale, tx));
}

// Physical raster demand extracted from a logical `DrawList` for a specific surface scale & transform stack.
pub struct GlyphRasterDemand {
    pub font: FontFaceId,
    pub glyph_id: u32,
    pub codepoint: u32,
    pub pixel_size_px: f64,
    pub pixel_size_q4: u32,
}

// Rasterized single-channel grayscale coverage bitmap (alpha 0..255) produced by `zui_text`
// and consumed by `zui_2d` software renderer or `zui_gfx` atlas uploader.
pub struct GlyphMask {
    pub font: FontFaceId,
    pub glyph_id: u32,
    pub pixel_size_q4: u32,
    pub width: i64,
    pub height: i64,
    pub bearing_x: i64,
    pub bearing_y: i64,
    pub pixels: Vec<u8>,
}

impl GlyphMask {
    pub fn empty(font: FontFaceId, glyph_id: u32) -> GlyphMask {
        return GlyphMask {
            font: font,
            glyph_id: glyph_id,
            pixel_size_q4: 0u32,
            width: 0,
            height: 0,
            bearing_x: 0,
            bearing_y: 0,
            pixels: Vec.new(),
        };
    }

    pub fn empty_sized(font: FontFaceId, glyph_id: u32, pixel_size_q4: u32) -> GlyphMask {
        return GlyphMask {
            font: font,
            glyph_id: glyph_id,
            pixel_size_q4: pixel_size_q4,
            width: 0,
            height: 0,
            bearing_x: 0,
            bearing_y: 0,
            pixels: Vec.new(),
        };
    }
}

// Prepare-time frame presentation credential (Round 8 UI-3 contract).
// Captured when a frame is prepared so ALL presentation paths (checked and simplified,
// Linux and Win32) carry exact target identity and covered layout/paint dirty revisions,
// and NEVER clear newer dirty work with commit-time latest revisions.
pub struct FrameCredential {
    pub valid: bool,
    pub surface: SurfaceId,
    pub device: DeviceId,
    pub env_rev: u64,
    pub scale: f64,
    pub output_seq: u64,
    pub width_px: i64,
    pub height_px: i64,
    pub covered_layout_rev: u64,
    pub covered_paint_rev: u64,
}

impl FrameCredential {
    pub fn none() -> FrameCredential {
        return FrameCredential {
            valid: false,
            surface: SurfaceId.invalid(),
            device: DeviceId.invalid(),
            env_rev: 0u64,
            scale: 1.0,
            output_seq: 0u64,
            width_px: 0,
            height_px: 0,
            covered_layout_rev: 0u64,
            covered_paint_rev: 0u64,
        };
    }

    pub fn new(
        surface: SurfaceId,
        device: DeviceId,
        env_rev: u64,
        scale: f64,
        output_seq: u64,
        width_px: i64,
        height_px: i64,
        covered_layout_rev: u64,
        covered_paint_rev: u64,
    ) -> FrameCredential {
        return FrameCredential {
            valid: true,
            surface: surface,
            device: device,
            env_rev: env_rev,
            scale: if scale > 0.0 { scale } else { 1.0 },
            output_seq: output_seq,
            width_px: width_px,
            height_px: height_px,
            covered_layout_rev: covered_layout_rev,
            covered_paint_rev: covered_paint_rev,
        };
    }
}

pub fn abi_version() -> u32 { return 602u32; }
